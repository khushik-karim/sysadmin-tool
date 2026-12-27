package local.sysadmintool.core

import android.content.Context
import android.net.wifi.WifiManager
import android.os.Build
import android.provider.Settings
import java.io.DataInputStream
import java.io.IOException
import java.io.InputStream
import java.net.BindException
import java.net.ConnectException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import java.nio.ByteBuffer
import java.util.Collections
import java.util.concurrent.CancellationException
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlin.concurrent.thread
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.random.Random

data class LanPeer(val ip: String, val port: Int, val system: String, val name: String)
enum class LanPhase { PING, DOWN, UP, DONE }
class LanSpeedException(text: String) : Exception(text)

data class LanResult(
    val phase: LanPhase = LanPhase.PING, val system: String = "", val name: String = "",
    val ping: Double? = null, val jitter: Double? = null, val loaded: Double? = null,
    val down: Double? = null, val up: Double? = null, val live: Double? = null,
    val downSeries: List<Double> = emptyList(), val upSeries: List<Double> = emptyList(), val bytes: Long = 0,
) { val title get() = if (system.isEmpty()) name else "$name ($system)" }

/**
 * Скорость между двумя устройствами с этой программой. Обмен одинаков на macOS, Windows и Android:
 * TCP 47813, первая строка «SATLAN1 ОПЕРАЦИЯ сеанс мс имя», ответ «OK система|имя» или «BUSY».
 * PING — эхо по байту; DOWN — данные отсюда заданное время; UP — данные сюда, обратно каждые 250 мс
 * идут отметки (мс и байты, по 8 байт). Скорость всегда считает получатель: у отправителя её завышают буферы.
 * Если у принимающей стороны задан код (агент), до «OK» она пишет «AUTH случайная_строка», а в ответ ждёт подпись
 * HMAC-SHA256 этой строки и запроса: сам код по сети не идёт. Неверная подпись — «DENIED».
 * Поиск: UDP на том же порту, «SATLAN1?» → «SATLAN1!порт|система|имя».
 */
object LanSpeed {
    const val PORT = 47813
    const val STREAMS = 4
    const val CHUNK = 128 * 1024
    const val WARMUP = 1500

    fun deviceName(ctx: Context): String =
        clean(Settings.Global.getString(ctx.contentResolver, Settings.Global.DEVICE_NAME)?.takeIf { it.isNotBlank() } ?: Build.MODEL ?: "Android")

    /** Имя пришло из сети: одна строка, без управляющих символов и не длиннее 60 знаков. */
    fun clean(s: String) = s.map {
        if (it == '|' || it.category in setOf(CharCategory.CONTROL, CharCategory.FORMAT, CharCategory.LINE_SEPARATOR, CharCategory.PARAGRAPH_SEPARATOR)) ' ' else it
    }.joinToString("").trim().take(60)

    fun allowed(a: InetAddress?): Boolean {
        val b = (a as? Inet4Address)?.address ?: return false
        // 100.64/10 — адреса Tailscale и подобных сетей.
        return a.isLoopbackAddress || a.isSiteLocalAddress || a.isLinkLocalAddress || (b[0].toInt() == 100 && (b[1].toInt() and 0xC0) == 0x40)
    }

    private fun nets() = NetInfo.interfaces().filter { it.isUp && !it.isLoopback }.flatMap { it.ipv4 }

    fun ownAddresses() = nets().map { it.address }.filter { allowed(InetAddress.getByName(it)) && !it.startsWith("169.254.") }

    fun median(a: List<Double>): Double? {
        val s = a.sorted()
        return if (s.isEmpty()) null else if (s.size % 2 == 1) s[s.size / 2] else (s[s.size / 2 - 1] + s[s.size / 2]) / 2
    }

    fun now() = System.nanoTime() / 1e6
    fun noise() = Random.nextBytes(CHUNK)

    fun notes(r: LanResult): List<Pair<RTone, String>> {
        val d = r.down ?: return emptyList(); val u = r.up ?: return emptyList()
        val lo = min(d, u); val hi = max(d, u)
        return buildList {
            add(when {
                hi < 100 && lo > 80 -> RTone.WARN to "Скорость упёрлась в 100 Мбит/с. Обычно это порт на 100 Мбит/с или кабель, в котором работают не все 4 пары: проверьте кабель и порты на пути."
                lo >= 900 -> RTone.GOOD to if (hi > 1000) "Сеть работает быстрее гигабита." else "Полная скорость гигабитной сети."
                hi < 50 -> RTone.BAD to "Для локальной сети это медленно. По Wi-Fi подойдите ближе к роутеру и перейдите на 5 ГГц, по кабелю проверьте порт и сам кабель."
                else -> RTone.PLAIN to "Для Wi-Fi это обычная скорость. По гигабитному кабелю ожидайте около 940 Мбит/с."
            })
            if (hi > lo * 2 && hi - lo > 20) add(RTone.WARN to "В одну сторону заметно быстрее, чем в другую. По Wi-Fi так бывает из-за слабого передатчика или помех, по кабелю — из-за ошибок на порту.")
            val rise = (r.loaded ?: 0.0) - (r.ping ?: 0.0)
            if (r.ping != null && r.loaded != null && rise > 50) add(RTone.WARN to "Под нагрузкой задержка выросла на ${rise.roundToInt()} мс: во время больших копирований звонки и удалённый рабочий стол будут подтормаживать.")
        }
    }

    /** Поиск устройств с включённым приёмом: широковещательный запрос во все подсети. */
    fun discover(port: Int = PORT): List<LanPeer> {
        val nets = nets(); val own = nets.map { it.address }.toSet()
        val targets = mutableSetOf<InetAddress>(InetAddress.getByName("255.255.255.255"))
        for (n in nets) {
            val a = InetAddress.getByName(n.address)
            if (!allowed(a) || n.prefix !in 1..31) continue
            targets += InetAddress.getByAddress(ByteBuffer.allocate(4).putInt(ByteBuffer.wrap(a.address).int or (-1 ushr n.prefix)).array())
        }
        val found = linkedMapOf<String, LanPeer>()
        DatagramSocket().use { s ->
            s.broadcast = true; s.soTimeout = 100
            val ask = "SATLAN1?".toByteArray(); val buf = ByteArray(512); val t0 = now(); var sent = 0
            while (now() - t0 < 1800) {
                if (sent < 3 && now() - t0 >= sent * 400) {
                    sent++
                    for (t in targets) try { s.send(DatagramPacket(ask, ask.size, t, port)) } catch (_: IOException) {}
                }
                val p = DatagramPacket(buf, buf.size)
                try { s.receive(p) } catch (_: SocketTimeoutException) { continue } catch (_: IOException) { continue }
                val text = String(p.data, 0, p.length); val ip = p.address.hostAddress ?: continue
                if (!text.startsWith("SATLAN1!") || ip in own || !allowed(p.address)) continue
                val f = text.drop(8).split("|", limit = 3)
                val q = f[0].toIntOrNull()?.takeIf { it in 1..65535 } ?: continue
                if (f.size == 3) found["$ip:$q"] = LanPeer(ip, q, clean(f[1]), clean(f[2]))
            }
        }
        return found.values.sortedBy { it.name.lowercase() }
    }

    /** Строка до \n побайтно: дальше в этом же потоке идут данные. */
    fun line(i: InputStream): String? {
        val o = java.io.ByteArrayOutputStream()
        while (o.size() < 400) { val b = i.read(); if (b < 0) return null; if (b == 10) return o.toString("UTF-8"); o.write(b) }
        return null
    }

    fun quietly(f: () -> Unit) { try { f() } catch (_: IOException) {} }
}

/**
 * Принимающая сторона. Работает только пока её включил пользователь, пускает только адреса локальной сети,
 * одновременно ведёт один замер, полученное сразу выбрасывает.
 */
class LanSpeedServer(ctx: Context) {
    data class State(val peer: String, val ip: String, val rate: Double?, val tests: Int, val lastUsed: Double)

    private val name = LanSpeed.deviceName(ctx)
    private val noise = LanSpeed.noise()
    @Volatile private var stopped = false
    private val open: MutableSet<Socket> = Collections.synchronizedSet(HashSet())
    private var tcp: ServerSocket? = null
    private var udp: DatagramSocket? = null
    private val bytes = AtomicLong()
    private var session = ""; private var peer = ""; private var ip = ""; private var op = ""
    private var active = 0; private var tests = 0; private var used = LanSpeed.now()
    private var seenAt = LanSpeed.now(); private var seenBytes = 0L
    // Без этой блокировки Wi-Fi телефона отбрасывает широковещательные запросы поиска.
    private val lock = ctx.applicationContext.getSystemService(WifiManager::class.java)?.createMulticastLock("lanspeed")?.apply { setReferenceCounted(false) }

    /** Что происходит сейчас; скорость — с прошлого вызова. */
    @Synchronized fun snapshot(): State {
        val b = bytes.get(); val t = LanSpeed.now()
        val rate = if (active > 0 && op != "PING" && t > seenAt) (b - seenBytes) * 8 / (t - seenAt) / 1000 else null
        seenAt = t; seenBytes = b
        return State(if (active > 0) peer else "", ip, rate, tests, used)
    }

    fun start(port: Int = LanSpeed.PORT) {
        val t = ServerSocket(); val u: DatagramSocket
        try {
            t.reuseAddress = true; t.bind(InetSocketAddress(port), 16); u = DatagramSocket(port)
        } catch (e: IOException) {
            LanSpeed.quietly { t.close() }
            throw LanSpeedException(if (e is BindException) "Порт $port уже занят другой программой" else "Не удалось открыть порт $port")
        }
        tcp = t; udp = u
        try { lock?.acquire() } catch (_: Exception) {}
        thread(isDaemon = true) {
            while (!stopped) {
                val s = try { t.accept() } catch (_: IOException) { if (!stopped) Thread.sleep(20); continue }
                if (!LanSpeed.allowed(s.inetAddress)) { LanSpeed.quietly { s.close() }; continue }
                open += s
                thread(isDaemon = true) { try { serve(s) } catch (_: IOException) {} finally { LanSpeed.quietly { s.close() }; open -= s } }
                if (stopped) LanSpeed.quietly { s.close() }
            }
        }
        thread(isDaemon = true) {
            val reply = "SATLAN1!$port|Android|$name".toByteArray(); val buf = ByteArray(64)
            while (!stopped) try {
                val p = DatagramPacket(buf, buf.size); u.receive(p)
                if (String(p.data, 0, p.length) == "SATLAN1?" && LanSpeed.allowed(p.address)) u.send(DatagramPacket(reply, reply.size, p.address, p.port))
            } catch (_: IOException) { if (!stopped) Thread.sleep(20) }
        }
    }

    fun stop() {
        stopped = true
        LanSpeed.quietly { tcp?.close() }; udp?.close()
        synchronized(open) { open.toList() }.forEach { LanSpeed.quietly { it.close() } }
        try { lock?.release() } catch (_: Exception) {}
    }

    private fun serve(s: Socket) {
        s.tcpNoDelay = true; s.soTimeout = 5000
        val i = s.getInputStream(); val o = s.getOutputStream()
        val p = LanSpeed.line(i)?.split(" ", limit = 5) ?: return
        val ms = p.getOrNull(3)?.toIntOrNull()
        if (p.size != 5 || p[0] != "SATLAN1" || p[1] !in setOf("PING", "DOWN", "UP") || ms == null || ms !in 0..30_000) return
        val ok = synchronized(this) {
            (active == 0 || (session == p[2] && active < 12)).also {
                if (it) {
                    if (session != p[2]) tests++
                    session = p[2]; active++; ip = s.inetAddress.hostAddress ?: ""; peer = LanSpeed.clean(p[4]); used = LanSpeed.now()
                    if (p[1] != "PING" || active == 1) op = p[1]
                }
            }
        }
        if (!ok) { o.write("BUSY\n".toByteArray()); return }
        try {
            o.write("OK Android|$name\n".toByteArray())
            val t0 = LanSpeed.now()
            when (p[1]) {
                "PING" -> {
                    // Весь замер держит это соединение: тишина дольше 10 с значит, что второй стороны уже нет.
                    s.soTimeout = 10_000
                    while (!stopped) { val b = i.read(); if (b < 0) break; o.write(b) }
                }
                "DOWN" -> {
                    // Запись может зависнуть, если вторая сторона пропала: тогда соединение закрывает сторож.
                    val done = java.util.concurrent.CountDownLatch(1)
                    thread(isDaemon = true) { if (!done.await(ms + 5000L, java.util.concurrent.TimeUnit.MILLISECONDS)) LanSpeed.quietly { s.close() } }
                    try {
                        while (!stopped && LanSpeed.now() - t0 < ms) { o.write(noise); bytes.addAndGet(noise.size.toLong()) }
                        s.shutdownOutput(); s.soTimeout = 3000
                        while (i.read() >= 0) Unit
                    } finally { done.countDown() }
                }
                else -> {
                    val b = ByteArray(LanSpeed.CHUNK); var total = 0L; var next = 250.0
                    fun mark() = o.write(ByteBuffer.allocate(16).putLong((LanSpeed.now() - t0).toLong()).putLong(total).array())
                    while (!stopped && LanSpeed.now() - t0 < ms + 10_000) {
                        s.soTimeout = max(1, (next - (LanSpeed.now() - t0)).toInt())
                        val n = try { i.read(b) } catch (_: SocketTimeoutException) { 0 }
                        if (n < 0) break
                        total += n; bytes.addAndGet(n.toLong())
                        val t = LanSpeed.now() - t0
                        if (t >= next) { next = t + 250; mark() }
                    }
                    mark()
                }
            }
        } finally { synchronized(this) { active--; used = LanSpeed.now() } }
    }
}

/** Код доступа агента: 10 знаков. Регистр, пробелы и дефисы не важны. */
object LanCode {
    fun clean(s: String) = s.uppercase(java.util.Locale.ROOT).filter { it in 'A'..'Z' || it in '0'..'9' }
    fun sign(code: String, nonce: String, op: String, session: String, ms: Int): String {
        val m = javax.crypto.Mac.getInstance("HmacSHA256")
        m.init(javax.crypto.spec.SecretKeySpec(clean(code).toByteArray(), "HmacSHA256"))
        return m.doFinal("SATLAN1|$nonce|$op|$session|$ms".toByteArray()).joinToString("") { "%02x".format(java.util.Locale.ROOT, it) }
    }
}

/** Сторона, которая запускает замер. */
class LanSpeedClient(ctx: Context, code: String = "") {
    private val code = LanCode.clean(code)
    private val name = LanSpeed.deviceName(ctx)
    private val session = Random.nextLong(1, Long.MAX_VALUE).toString(36)
    private val open: MutableSet<Socket> = Collections.synchronizedSet(HashSet())
    @Volatile private var cancelled = false
    @Volatile private var error: String? = null
    private lateinit var addr: InetSocketAddress

    fun cancel() { cancelled = true; closeAll() }
    private fun closeAll() = synchronized(open) { open.toList() }.forEach { LanSpeed.quietly { it.close() } }
    private fun check() { if (cancelled) throw CancellationException() }

    private fun connect(): Socket {
        check()
        val s = Socket(); open += s
        try {
            s.connect(addr, 4000); s.tcpNoDelay = true; s.soTimeout = 5000
            return s
        } catch (e: IOException) {
            LanSpeed.quietly { s.close() }; check()
            throw LanSpeedException(when {
                e is SocketTimeoutException -> "Устройство не отвечает. Проверьте адрес, включён ли на нём приём и не мешает ли брандмауэр"
                e is ConnectException && e.message?.contains("ECONNREFUSED") == true -> "На этом устройстве приём не включён. Откройте на нём «Скорость LAN» и включите приём"
                else -> "Нет связи с устройством. Проверьте, что оба устройства в одной сети"
            })
        }
    }

    private fun hello(s: Socket, op: String, ms: Int): Pair<String, String> {
        fun ask(line: String) = try { s.getOutputStream().write("$line\n".toByteArray()); LanSpeed.line(s.getInputStream()) } catch (_: IOException) { null }
        var r = ask("SATLAN1 $op $session $ms $name")
        check()
        if (r?.startsWith("AUTH ") == true) {
            if (code.isEmpty()) throw LanSpeedException("Устройство защищено кодом. Введите код доступа, который показал агент при установке")
            r = ask(LanCode.sign(code, r.drop(5), op, session, ms)); check()
            if (r == null) throw LanSpeedException("Соединение прервалось при проверке кода")
        }
        if (r == "DENIED") throw LanSpeedException("Неверный код доступа. Проверьте код, который показал агент при установке")
        if (r == null) throw LanSpeedException("Ответила не наша программа, или соединение оборвалось")
        if (r == "BUSY") throw LanSpeedException("Устройство занято другим замером, повторите чуть позже")
        if (!r.startsWith("OK ")) throw LanSpeedException("По этому адресу отвечает другая программа")
        val p = r.drop(3).split("|", limit = 2)
        return LanSpeed.clean(p[0]) to LanSpeed.clean(p.getOrElse(1) { "" })
    }

    private fun echo(s: Socket): Double? = try {
        val t = LanSpeed.now(); s.getOutputStream().write(1)
        if (s.getInputStream().read() < 0) null else LanSpeed.now() - t
    } catch (_: IOException) { null }

    private fun resolve(host: String, port: Int) {
        val ip = try { InetAddress.getAllByName(host).firstOrNull { it is Inet4Address } } catch (_: IOException) { null } ?: throw LanSpeedException("Не удалось найти адрес «$host»")
        addr = InetSocketAddress(ip, port)
    }

    /** Отвечает ли устройство и подходит ли код, без самого замера. */
    fun probe(host: String, port: Int) {
        resolve(host, port)
        try { hello(connect(), "PING", 0) } finally { closeAll() }
    }

    /** Весь замер; вызывать не из главного потока. */
    fun run(host: String, port: Int, ms: Int, update: (LanResult) -> Unit): LanResult {
        resolve(host, port)
        val load = Collections.synchronizedList(ArrayList<Double>())
        fun loaded() = LanSpeed.median(synchronized(load) { load.toList() })
        @Suppress("JoinDeclarationAndAssignment") var probing: Thread? = null
        val finished = AtomicInteger()
        try {
            val probe = connect(); val (sys, nm) = hello(probe, "PING", 0)
            var r = LanResult(system = sys, name = nm); update(r)
            val idle = List(20) { check(); val t = echo(probe); check(); Thread.sleep(40); t ?: throw LanSpeedException("Соединение прервалось") }
            r = r.copy(ping = LanSpeed.median(idle), jitter = idle.zipWithNext { a, b -> abs(a - b) }.average())
            // Задержка под нагрузкой — тем же соединением, пока идут оба замера.
            probing = thread(isDaemon = true) { while (finished.get() == 0 && !cancelled) { load += echo(probe) ?: break; Thread.sleep(200) } }
            r = r.copy(phase = LanPhase.DOWN); update(r)
            r = download(ms, r, update).copy(phase = LanPhase.UP, live = null, loaded = loaded()); update(r)
            r = upload(ms, r, update)
            return r.copy(phase = LanPhase.DONE, live = null, loaded = loaded())
        } finally { finished.set(1); closeAll(); probing?.join() }
    }

    private fun check(running: Boolean) {
        check()
        error?.let { throw LanSpeedException(it) }
        if (!running) throw LanSpeedException("Соединение прервалось во время замера")
    }

    private fun download(ms: Int, start: LanResult, update: (LanResult) -> Unit): LanResult {
        val socks = List(LanSpeed.STREAMS) { connect() }
        val total = AtomicLong(); val done = AtomicInteger()
        val threads = socks.map { s ->
            thread(isDaemon = true) {
                try {
                    hello(s, "DOWN", ms)
                    val b = ByteArray(LanSpeed.CHUNK); val i = s.getInputStream()
                    while (true) { val n = i.read(b); if (n < 0) break; total.addAndGet(n.toLong()) }
                } catch (e: LanSpeedException) { if (error == null) error = e.message } catch (_: IOException) {} catch (_: CancellationException) {} finally { done.incrementAndGet() }
            }
        }
        var r = start
        try {
            val t0 = LanSpeed.now(); var lastT = 0.0; var lastB = 0.0; val series = mutableListOf(0.0 to 0.0)
            while (true) {
                Thread.sleep(250)
                val t = LanSpeed.now() - t0; val b = total.get().toDouble()
                if (t >= ms) break
                check(done.get() < LanSpeed.STREAMS)
                val rate = (b - lastB) * 8 / (t - lastT) / 1000
                lastT = t; lastB = b
                series += t to b
                r = r.copy(live = rate, downSeries = r.downSeries + rate, bytes = start.bytes + b.toLong(),
                    down = average(listOf(series)))
                update(r)
            }
        } finally { socks.forEach { LanSpeed.quietly { it.close() } }; threads.forEach { it.join() } }
        if ((r.down ?: 0.0) <= 0) throw LanSpeedException("Данные не дошли: проверьте связь между устройствами")
        return r
    }

    private fun upload(ms: Int, start: LanResult, update: (LanResult) -> Unit): LanResult {
        val socks = List(LanSpeed.STREAMS) { connect() }
        val marks = List(LanSpeed.STREAMS) { Collections.synchronizedList(mutableListOf(0.0 to 0.0)) }
        val done = AtomicInteger(); val noise = LanSpeed.noise()
        val threads = socks.mapIndexed { k, s ->
            thread(isDaemon = true) {
                try {
                    hello(s, "UP", ms)
                    s.soTimeout = 0
                    thread(isDaemon = true) {
                        try { val i = DataInputStream(s.getInputStream()); while (true) { val a = i.readLong(); marks[k].add(a.toDouble() to i.readLong().toDouble()) } } catch (_: IOException) {}
                    }
                    val t0 = LanSpeed.now(); val o = s.getOutputStream()
                    while (!cancelled && LanSpeed.now() - t0 < ms) o.write(noise)
                    s.shutdownOutput()
                } catch (e: LanSpeedException) { if (error == null) error = e.message } catch (_: IOException) {} catch (_: CancellationException) {} finally { done.incrementAndGet() }
            }
        }
        var r = start
        try {
            val t0 = LanSpeed.now()
            while (true) {
                Thread.sleep(250)
                val t = LanSpeed.now() - t0
                if (t >= ms + 250) break
                check(done.get() < LanSpeed.STREAMS || t > ms * 0.95)
                val all = marks.map { m -> synchronized(m) { m.toList() } }
                if (all.any { it.size < 2 }) continue
                val rate = all.sumOf { m -> val a = m[m.size - 2]; val b = m.last(); if (b.first > a.first) (b.second - a.second) * 8 / (b.first - a.first) / 1000 else 0.0 }
                r = r.copy(live = rate, upSeries = r.upSeries + rate, bytes = start.bytes + all.sumOf { it.last().second }.toLong(), up = average(all) ?: r.up)
                update(r)
            }
        } finally { socks.forEach { LanSpeed.quietly { it.close() } }; threads.forEach { it.join() } }
        if ((r.up ?: 0.0) <= 0) throw LanSpeedException("Данные не дошли: проверьте связь между устройствами")
        return r
    }

    /** Средняя после разгона, по часам получателя. Разгон отсчитывается от первых данных: сразу после подключения они идут рывками. */
    private fun average(all: List<List<Pair<Double, Double>>>): Double? {
        var sum = 0.0
        for (m in all) {
            val s = m.firstOrNull { it.second > 0 } ?: return null; val b = m.last()
            if (b.first <= s.first) return null
            // Пока разгон не кончился, показываем то, что есть.
            val a = m.firstOrNull { it.first >= s.first + LanSpeed.WARMUP }?.takeIf { b.first - it.first >= 500 } ?: s
            sum += (b.second - a.second) * 8 / (b.first - a.first) / 1000
        }
        return sum
    }
}
