package local.sysadmintool.core

import java.io.ByteArrayOutputStream
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.PortUnreachableException
import java.net.SocketTimeoutException
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

// SNMP v1, v2c и v3 без сторонних библиотек: только чтение (GET, GETNEXT, GETBULK).

/** damaged — повреждённый пакет: его пропускают и ждут следующий. */
class SnmpException(message: String, val damaged: Boolean = false) : Exception(message) {
    companion object {
        fun noAnswer() = SnmpException("Устройство не ответило по SNMP. Проверьте, что SNMP на нём включён, community и версия указаны верно, а опрос с этого адреса разрешён: при неверной community устройства обычно молчат.")
        fun refused() = SnmpException("На устройстве не работает SNMP: порт закрыт")
        fun bad() = SnmpException("Устройство прислало непонятный ответ", true)
    }
}

/** Значение объекта: число, байты или other — такого объекта нет. */
class SnmpValue private constructor(private val kind: Kind, private val n: Long = 0, private val raw: ByteArray? = null) {
    private enum class Kind { INT, UINT, BYTES, OTHER }

    val number: Double? get() = when (kind) { Kind.INT -> n.toDouble(); Kind.UINT -> n.toULong().toDouble(); else -> null }
    val counter: ULong? get() = when (kind) { Kind.UINT -> n.toULong(); Kind.INT -> if (n >= 0) n.toULong() else null; else -> null }
    val text: String?
        get() {
            val b = raw?.takeWhile { it != 0.toByte() }?.toByteArray() ?: return null
            val s = try {
                Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(b)).toString()
            } catch (e: java.nio.charset.CharacterCodingException) { String(b, Charsets.ISO_8859_1) }
            return s.map { if (it.isISOControl()) ' ' else it }.joinToString("").split(' ').filter { it.isNotEmpty() }.joinToString(" ").take(300).ifEmpty { null }
        }

    companion object {
        fun int(v: Long) = SnmpValue(Kind.INT, v)
        fun uint(v: Long) = SnmpValue(Kind.UINT, v)
        fun bytes(b: ByteArray) = SnmpValue(Kind.BYTES, raw = b)
        val other = SnmpValue(Kind.OTHER)
    }
}

typealias SnmpOid = List<Long>

/** Кодирование BER. */
object Ber {
    fun tlv(tag: Int, body: ByteArray): ByteArray {
        val n = body.size
        val head = when {
            n < 128 -> byteArrayOf(tag.toByte(), n.toByte())
            n < 256 -> byteArrayOf(tag.toByte(), 0x81.toByte(), n.toByte())
            else -> byteArrayOf(tag.toByte(), 0x82.toByte(), (n shr 8).toByte(), n.toByte())
        }
        return head + body
    }

    fun int(v: Int) = tlv(2, java.math.BigInteger.valueOf(v.toLong()).toByteArray())

    fun oid(o: SnmpOid): ByteArray {
        val out = ByteArrayOutputStream()
        for (v in listOf(o[0] * 40 + o[1]) + o.drop(2)) {
            val part = ArrayDeque(listOf((v and 127).toInt()))
            var r = v shr 7
            while (r > 0) { part.addFirst((r and 127).toInt() or 128); r = r shr 7 }
            part.forEach { out.write(it) }
        }
        return tlv(6, out.toByteArray())
    }

    class Reader(private val d: ByteArray, private var i: Int = 0, private val end: Int = d.size) {
        val more get() = i < end
        val position get() = i
        val bytes: ByteArray get() = d.copyOfRange(i, end)
        private fun u(k: Int) = d[k].toInt() and 255

        /** Тег и содержимое; указатель переходит за элемент. */
        fun next(): Pair<Int, Reader> {
            if (i + 2 > end) throw SnmpException.bad()
            val tag = u(i); var n = u(i + 1).toLong(); i += 2
            if (n >= 128) {
                val k = (n and 127).toInt()
                if (k !in 1..4 || i + k > end) throw SnmpException.bad()
                n = 0
                for (j in 0 until k) n = n shl 8 or u(i + j).toLong()
                i += k
            }
            if (n > end - i) throw SnmpException.bad()
            return (tag to Reader(d, i, i + n.toInt())).also { i += n.toInt() }
        }

        fun expect(tag: Int): Reader = next().let { if (it.first == tag) it.second else throw SnmpException.bad() }

        /** Целое со знаком; для беззнаковых 64-битных — те же 8 байт. */
        val signed: Long
            get() {
                var v = if (more && u(i) >= 128) -1L else 0L
                for (k in max(i, end - 8) until end) v = v shl 8 or u(k).toLong()
                return v
            }
        val unsigned: Long
            get() { var v = 0L; for (k in max(i, end - 8) until end) v = v shl 8 or u(k).toLong(); return v }

        fun oid(): SnmpOid {
            val out = ArrayList<Long>(); var v = 0L
            for (k in i until end) {
                v = v shl 7 or (u(k) and 127).toLong()
                if (v > 0xFFFFFFFFL) throw SnmpException.bad()
                if (u(k) < 128) { out += v; v = 0 }
            }
            val f = out.firstOrNull() ?: throw SnmpException.bad()
            val a = min(f / 40, 2)
            return listOf(a, f - a * 40) + out.drop(1)
        }
    }
}

/** Один опрашиваемый узел. Методы блокируют поток: вызывать из IO и по одному. */
class SnmpClient(host: InetAddress, port: Int, community: String, v2: Boolean, private val timeoutMs: Int = TIMEOUT_MS, private val tries: Int = TRIES, v3: SnmpV3? = null) : AutoCloseable {
    class Row(val oid: SnmpOid, val value: SnmpValue)

    /** Групповые запросы есть в v2c и v3. */
    val v2 = v2 || v3 != null
    private val usm = v3?.let { SnmpUsm(it) }
    private val s = DatagramSocket()
    private val comm = community.toByteArray()
    private val buf = ByteArray(65536)
    private var id = (1..0x3ffffffe).random()
    @Volatile private var stopped = false

    init {
        // connect: система пропустит ответы только с этого адреса.
        try { s.connect(host, port) } catch (e: Exception) { s.close(); throw SnmpException.noAnswer() }
    }

    override fun close() { stopped = true; s.close() }
    private fun check() { if (stopped) throw kotlinx.coroutines.CancellationException("stop") }

    // Запросы

    private fun request(pdu: Int, oids: List<SnmpOid>, maxRep: Int = 0): Pair<Int, List<Row>> {
        id = id % 0x3fffffff + 1
        val binds = oids.map { Ber.tlv(0x30, Ber.oid(it) + byteArrayOf(5, 0)) }.fold(ByteArray(0)) { a, b -> a + b }
        // для GETBULK это non-repeaters и max-repetitions
        val body = Ber.int(id) + Ber.int(0) + Ber.int(maxRep) + Ber.tlv(0x30, binds)
        val data = Ber.tlv(pdu, body)
        fun message() = usm?.seal(data, id) ?: Ber.tlv(0x30, Ber.int(if (v2) 1 else 0) + Ber.tlv(4, comm) + data)
        var refused = false; var fixes = 0
        repeat(tries) { n ->
            check()
            if (n > 0 && usm != null && usm.ambiguous) usm.flip()
            val msg = message()
            try { s.send(DatagramPacket(msg, msg.size)) }
            catch (e: PortUnreachableException) { refused = true; Thread.sleep(200); return@repeat }
            catch (e: java.io.IOException) { check(); Thread.sleep(200); return@repeat }
            var until = System.nanoTime() / 1_000_000 + timeoutMs
            while (true) {
                val left = until - System.nanoTime() / 1_000_000
                if (left <= 0) break
                check()
                val p = DatagramPacket(buf, buf.size)
                try { s.soTimeout = left.toInt(); s.receive(p) }
                catch (e: SocketTimeoutException) { break }
                catch (e: PortUnreachableException) { refused = true; break }
                catch (e: java.io.IOException) { check(); continue }
                refused = false
                // Чужой, опоздавший или повреждённый пакет пропускаем.
                val d = buf.copyOf(p.length)
                val o = try { if (usm == null) SnmpUsm.Opened(pdu(d)) else usm.open(d, id) } catch (e: SnmpException) { if (e.damaged) continue else throw e }
                if (o.again) {
                    // Узел сообщил свой номер или часы: повторяем запрос уже с ними.
                    if (++fixes > 5) throw SnmpException("Не удалось согласовать время с устройством по SNMPv3")
                    val again = message()
                    try { s.send(DatagramPacket(again, again.size)) } catch (e: java.io.IOException) { check(); break }
                    until = System.nanoTime() / 1_000_000 + timeoutMs
                    continue
                }
                val r = try { decode(o.pdu ?: continue) } catch (e: SnmpException) { null }
                if (r != null && r.first == id.toLong()) return r.second to r.third
            }
        }
        check()
        throw if (refused) SnmpException.refused() else usm?.silence() ?: SnmpException.noAnswer()
    }

    /** Отдельные значения; чего нет на устройстве, то null. */
    fun get(oids: List<SnmpOid>): List<SnmpValue?> =
        // v1 отклоняет весь запрос, если нет хотя бы одного объекта.
        oids.chunked(if (v2) 16 else 1).flatMap { part ->
            val (err, rows) = request(0xA0, part)
            part.map { o -> if (err == 0) rows.find { it.oid == o }?.value?.takeIf { it !== SnmpValue.other } else null }
        }

    fun get(oid: String) = get(listOf(parse(oid)))[0]

    /** Столбец таблицы: остаток OID (номер строки) и значение. */
    fun walk(base: String, limit: Int = 4096): List<Row> {
        val root = parse(base); var cur = root; val out = ArrayList<Row>(); var rep = 20
        while (out.size < limit) {
            val (err, rows) = if (v2) request(0xA5, listOf(cur), rep) else request(0xA1, listOf(cur))
            if (err == 1 && v2 && rep > 1) { rep /= 2; continue }   // ответ не поместился в пакет
            if (err == 2) break                                     // v1: дальше ничего нет
            if (err != 0) throw SnmpException(if (err == 16) "Пользователю SNMPv3 не разрешено чтение: проверьте его права на устройстве" else "Устройство отклонило запрос, код $err")
            if (rows.isEmpty()) break
            for (row in rows) {
                if (row.value === SnmpValue.other) return out
                // Номера обязаны расти, иначе неисправный агент завёл бы нас в бесконечный цикл.
                if (row.oid.size <= root.size || row.oid.subList(0, root.size) != root || compare(row.oid, cur) <= 0) return out
                cur = row.oid
                out += Row(row.oid.drop(root.size), row.value)
            }
        }
        return out
    }

    companion object {
        private const val TIMEOUT_MS = 2000
        private const val TRIES = 3

        fun parse(s: String): SnmpOid = s.split('.').filter { it.isNotEmpty() }.map { it.toLong() }

        private fun compare(a: SnmpOid, b: SnmpOid): Int {
            for (i in 0 until min(a.size, b.size)) if (a[i] != b[i]) return a[i].compareTo(b[i])
            return a.size - b.size
        }

        private fun pdu(d: ByteArray): Ber.Reader {
            val m = Ber.Reader(d).expect(0x30)
            m.expect(2); m.expect(4)
            return m.expect(0xA2)
        }

        private fun decode(p: Ber.Reader): Triple<Long, Int, List<Row>> {
            val id = p.expect(2).signed; val err = p.expect(2).signed.toInt()
            p.expect(2)
            val list = p.expect(0x30); val rows = ArrayList<Row>()
            while (list.more) {
                val b = list.expect(0x30)
                val oid = b.expect(6).oid()
                val (tag, v) = b.next()
                rows += Row(oid, when (tag) {
                    2 -> SnmpValue.int(v.signed)
                    0x41, 0x42, 0x43, 0x46, 0x47 -> SnmpValue.uint(v.unsigned)
                    4 -> SnmpValue.bytes(v.bytes)
                    6 -> SnmpValue.bytes(ByteArray(0))
                    else -> SnmpValue.other   // нет такого объекта или конец таблицы
                })
            }
            return Triple(id, err, rows)
        }
    }
}

// Данные устройства

class SnmpInfo(
    val name: String, val descr: String, val location: String, val contact: String,
    val uptime: Double?,
    /** Время работы самого агента: по нему видно перезагрузку. */
    val agentUptime: Double?,
    val cpu: Double?,
)

data class SnmpSensor(val name: String, val value: Double)

data class SnmpCounters(
    val octIn: ULong? = null, val octOut: ULong? = null, val errIn: ULong? = null, val errOut: ULong? = null,
    val dropIn: ULong? = null, val dropOut: ULong? = null,
    /** Счётчики трафика 64-битные (32-битный на гигабите переполняется за 34 секунды). */
    val wide: Boolean = false,
)

data class SnmpPoint(val time: Long, val i: Double?, val o: Double?)

/** Порт неизменяемый: каждый опрос даёт новую копию, и экран видит изменения. */
data class SnmpPort(
    val id: Long, val name: String, val alias: String,
    /** бит/с, 0 — неизвестна. */
    val speed: Double,
    val admin: Int = 1, val oper: Int = 0, val last: SnmpCounters = SnmpCounters(),
    val inRate: Double? = null, val outRate: Double? = null,
    /** Прибавка с начала наблюдения. */
    val newErrors: Long = 0, val newDrops: Long = 0,
    val history: List<SnmpPoint> = emptyList(),
) {
    val up get() = oper == 1
    val state get() = if (admin == 2) "выключен" else if (up) "активен" else "нет связи"
    val errors get() = sum(last.errIn, last.errOut)
    val drops get() = sum(last.dropIn, last.dropOut)
    val load: Double? get() = if (speed > 0 && inRate != null && outRate != null) min(100.0, max(inRate, outRate) / speed * 100) else null
    private fun sum(a: ULong?, b: ULong?) = if (a == null && b == null) null else (a ?: 0uL) + (b ?: 0uL)

    fun point(p: SnmpPoint) = copy(history = (history + p).takeLast(SnmpMath.KEEP))
}

object SnmpMath {
    const val KEEP = 360

    /** Прибавка счётчика с учётом переполнения; null — счётчик сброшен или его нет. */
    fun delta(a: ULong?, b: ULong?, wide: Boolean): ULong? {
        if (a == null || b == null) return null
        if (b >= a) return b - a
        return if (wide || a > 0xFFFFFFFFuL) null else b + 0x100000000uL - a
    }

    /** Перезагрузка: время агента разошлось с часами. Простого «стало меньше» мало: за время обрыва оно может обогнать прежнее. Раз в 497 дней счётчик переполняется, это не перезагрузка. */
    fun rebooted(was: Double?, now: Double?, sec: Double): Boolean {
        val d = (now ?: return false) - (was ?: return false)
        return kotlin.math.abs((if (d < -40_000_000) d + 42_949_672.96 else d) - sec) > max(10.0, sec * 0.1)
    }

    /** Новые показания порта через sec секунд после прошлых; reset — устройство перезагружалось. */
    fun apply(p: SnmpPort, c: SnmpCounters, sec: Double, reset: Boolean, now: Long): SnmpPort {
        fun rate(a: ULong?, b: ULong?): Double? {
            if (reset || sec <= 0 || c.wide != p.last.wide) return null
            val r = (delta(a, b, c.wide) ?: return null).toDouble() * 8 / sec
            // Быстрее самого порта не бывает: это сброс счётчика, а не трафик.
            return if (p.speed > 0 && r > p.speed * 1.5) null else r
        }
        // Ошибки не растут на миллиарды за опрос: такой скачок — тоже сброс.
        fun add(a: ULong?, b: ULong?): Long = if (reset) 0 else delta(a, b, false)?.takeIf { it < 0x80000000uL }?.toLong() ?: 0
        val i = rate(p.last.octIn, c.octIn); val o = rate(p.last.octOut, c.octOut)
        return p.copy(last = c, inRate = i, outRate = o,
            newErrors = p.newErrors + add(p.last.errIn, c.errIn) + add(p.last.errOut, c.errOut),
            newDrops = p.newDrops + add(p.last.dropIn, c.dropIn) + add(p.last.dropOut, c.dropOut)).point(SnmpPoint(now, i, o))
    }

    fun rate(v: Double?): String {
        if (v == null) return "—"
        val (d, u) = unit(v)
        val x = v / d
        return "${x.fmt(if (x >= 100 || x == Math.rint(x)) 0 else 1)} $u"
    }

    fun unit(v: Double): Pair<Double, String> = when {
        v >= 0.9995e9 -> 1e9 to "Гбит/с"; v >= 0.9995e6 -> 1e6 to "Мбит/с"; v >= 0.9995e3 -> 1e3 to "Кбит/с"; else -> 1.0 to "бит/с"
    }

    fun uptime(s: Double?): String {
        val m = (s ?: return "—").toLong() / 60
        return if (m >= 1440) "${m / 1440} д ${m % 1440 / 60} ч" else if (m >= 60) "${m / 60} ч ${m % 60} мин" else if (m > 0) "$m мин" else "${s.toLong()} с"
    }
}

/** Чтение устройства: сведения, порты, датчики. */
class SnmpDevice(private val c: SnmpClient) {
    fun info(): SnmpInfo {
        val sys = "1.3.6.1.2.1.1."
        val v = c.get((listOf("1.0", "3.0", "4.0", "5.0", "6.0").map { sys + it } + listOf("1.3.6.1.2.1.25.1.1.0", "1.3.6.1.6.3.10.2.1.3.0")).map { SnmpClient.parse(it) })
        val agent = v[1]?.number?.div(100)
        return SnmpInfo(v[3]?.text.orEmpty(), v[0]?.text.orEmpty(), v[4]?.text.orEmpty(), v[2]?.text.orEmpty(),
            // sysUpTime обнуляется каждые 497 дней, поэтому берём самое большое из известных значений.
            listOfNotNull(agent, v[5]?.number?.div(100), v[6]?.number).maxOrNull(), agent, cpu())
    }

    private var cpuBases = listOf("1.3.6.1.2.1.25.3.3.1.2", "1.3.6.1.4.1.9.9.109.1.1.1.1.7")
    private fun cpu(): Double? {
        for (b in cpuBases) {
            val v = c.walk(b, 512).mapNotNull { it.value.number }
            if (v.isNotEmpty()) { cpuBases = listOf(b); return v.average() }
        }
        cpuBases = emptyList()
        return null
    }

    private fun column(oid: String): Map<Long, SnmpValue> = c.walk(oid).filter { it.oid.size == 1 }.associate { it.oid[0] to it.value }

    private val t = "1.3.6.1.2.1.2.2.1."
    private val x = "1.3.6.1.2.1.31.1.1.1."

    fun ports(): List<SnmpPort> {
        val descr = column(t + "2"); val type = column(t + "3"); val speed = column(t + "5")
        val name = column(x + "1"); val high = column(x + "15"); val alias = column(x + "18")
        return (descr.keys + type.keys + name.keys).sorted().map { i ->
            val d = descr[i]?.text
            val n = name[i]?.text ?: d ?: "Порт $i"
            val h = high[i]?.number ?: 0.0
            SnmpPort(i, n, alias[i]?.text ?: d?.takeIf { it != n }.orEmpty(), if (h > 0) h * 1e6 else speed[i]?.number ?: 0.0)
        }
    }

    class Reading(val admin: Int, val oper: Int, val c: SnmpCounters)

    /** Когда получены счётчики: после потерянных пакетов это заметно позже начала опроса. */
    @Volatile var readAt = 0L
        private set

    /** Состояние и счётчики всех портов за один проход. */
    fun counters(): Map<Long, Reading> {
        // Счётчики трафика первыми: по ним считается скорость.
        val hin = column(x + "6"); readAt = System.nanoTime() / 1_000_000; val hout = column(x + "10")
        val oper = column(t + "8"); val admin = column(t + "7")
        val narrow = hin.isEmpty() || hout.isEmpty() || oper.keys.any { it !in hin || it !in hout }
        val lin = if (narrow) column(t + "10") else emptyMap()
        if (hin.isEmpty()) readAt = System.nanoTime() / 1_000_000
        val lout = if (narrow) column(t + "16") else emptyMap()
        val ei = column(t + "14"); val eo = column(t + "20"); val di = column(t + "13"); val dout = column(t + "19")
        return (oper.keys + hin.keys + lin.keys).associateWith { i ->
            val a = hin[i]?.counter; val b = hout[i]?.counter; val wide = a != null && b != null
            Reading(admin[i]?.number?.toInt() ?: 1, oper[i]?.number?.toInt() ?: 0,
                SnmpCounters(if (wide) a else lin[i]?.counter, if (wide) b else lout[i]?.counter, ei[i]?.counter, eo[i]?.counter, di[i]?.counter, dout[i]?.counter, wide))
        }
    }

    // Температура

    private var sources: List<() -> List<SnmpSensor>>? = null

    fun sensors(): List<SnmpSensor> {
        val all = sources ?: listOf(
            { entity("1.3.6.1.2.1.99.1.1.1.") },
            { entity("1.3.6.1.4.1.9.9.91.1.1.1.1.") },
            { table("1.3.6.1.4.1.9.9.13.1.3.1.2", "1.3.6.1.4.1.9.9.13.1.3.1.3", 1.0) },
            { table("1.3.6.1.4.1.14988.1.1.3.100.1.2", "1.3.6.1.4.1.14988.1.1.3.100.1.3", 1.0, "1.3.6.1.4.1.14988.1.1.3.100.1.4") },
            { single("1.3.6.1.4.1.14988.1.1.3.10.0", "Плата", 10.0) + single("1.3.6.1.4.1.14988.1.1.3.11.0", "Процессор", 10.0) },
            { table("1.3.6.1.4.1.2636.3.1.13.1.5", "1.3.6.1.4.1.2636.3.1.13.1.7", 1.0) },
            { single("1.3.6.1.4.1.6574.1.2.0", "Система", 1.0) + table("1.3.6.1.4.1.6574.2.1.1.2", "1.3.6.1.4.1.6574.2.1.1.6", 1.0) },
            { table("1.3.6.1.4.1.2021.13.16.2.1.2", "1.3.6.1.4.1.2021.13.16.2.1.3", 1000.0) },
        )
        val used = ArrayList<() -> List<SnmpSensor>>(); val out = ArrayList<SnmpSensor>()
        for (s in all) {
            val r = s()
            if (r.isEmpty()) continue
            used += s
            // Один и тот же датчик бывает и в общей таблице, и в таблице производителя.
            out += r.filter { n -> out.none { it.name == n.name } }
        }
        if (sources == null) sources = used
        return out
    }

    private fun plausible(v: Double) = v > -60 && v < 250 && v != 0.0

    private fun single(oid: String, name: String, div: Double): List<SnmpSensor> =
        listOfNotNull(c.get(oid)?.number?.div(div)?.takeIf { plausible(it) }?.let { SnmpSensor(name, it) })

    private fun table(names: String, values: String, div: Double, unit: String? = null): List<SnmpSensor> {
        val v = c.walk(values, 512)
        if (v.isEmpty()) return emptyList()
        val n = c.walk(names, 512).associate { it.oid to it.value.text }
        val u = unit?.let { c.walk(it, 512).associate { r -> r.oid to r.value.number } }
        return v.mapNotNull { r ->
            val x = r.value.number?.div(div)
            if ((u != null && u[r.oid] != 1.0) || x == null || !plausible(x)) null
            else SnmpSensor(n[r.oid] ?: "Датчик ${r.oid.joinToString(".")}", x)
        }
    }

    /** ENTITY-SENSOR-MIB: тип 8 — градусы Цельсия, множитель и число знаков заданы отдельно. */
    private fun entity(base: String): List<SnmpSensor> = c.walk(base + "1").filter { it.value.number == 8.0 }.take(64).mapNotNull { r ->
        val v = c.get(listOf(2, 3, 4, 5).map { SnmpClient.parse("$base$it") + r.oid } + listOf(7, 2).map { SnmpClient.parse("1.3.6.1.2.1.47.1.1.1.1.$it") + r.oid })
        val raw = v[2]?.number
        if (raw == null || (v[3]?.number ?: 1.0) != 1.0) return@mapNotNull null
        val x = raw * 10.0.pow(3 * ((v[0]?.number ?: 9.0) - 9) - (v[1]?.number ?: 0.0))
        if (plausible(x)) SnmpSensor(v[4]?.text ?: v[5]?.text ?: "Датчик ${r.oid.joinToString(".")}", x) else null
    }
}
