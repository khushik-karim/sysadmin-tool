package local.sysadmintool.core

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.sysadmintool.tools.MonitorState
import org.json.JSONObject
import java.net.Inet4Address
import java.net.InetAddress
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID

/** Один опрос устройства для слежения. Блокирует поток: вызывать не из главного и по одному. */
class SnmpProbe(private val host: String, private val port: Int, private val community: String, private val v2: Boolean, private val v3: SnmpV3? = null) {
    class Port(val name: String, val up: Boolean, val load: Double?, val errors: Long)
    class Reading(val name: String = "", val cpu: Double? = null, val sensors: List<SnmpSensor> = emptyList(), val ports: List<Port> = emptyList(), val time: Long = System.currentTimeMillis())

    private var client: SnmpClient? = null
    private var dev: SnmpDevice? = null
    private var ports = emptyList<SnmpPort>()
    private var base: Long? = null
    private var agent: Double? = null
    private var agentAt = 0L

    fun round(): Reading {
        try {
            val d = dev ?: run {
                val a = try { InetAddress.getAllByName(host).let { l -> l.find { it is Inet4Address } ?: l.first() } } catch (_: Exception) { throw SnmpException("Не удалось найти адрес узла $host") }
                SnmpDevice(SnmpClient(a, port, community, v2, v3 = v3).also { client = it }).also { dev = it }
            }
            if (ports.isEmpty()) ports = d.ports()
            val k = d.counters(); val t = d.readAt; val info = d.info(); val read = System.nanoTime() / 1_000_000
            if (k.keys.any { i -> ports.none { it.id == i } }) {
                val known = ports.associateBy { it.id }
                ports = d.ports().map { known[it.id] ?: it }
            }
            val was = base; val sec = if (was == null) 0.0 else (t - was) / 1000.0
            val reset = was != null && SnmpMath.rebooted(agent, info.agentUptime, (read - agentAt) / 1000.0)
            val sensors = d.sensors()
            val out = ArrayList<Port>()
            ports = ports.map { p ->
                val v = k[p.id] ?: return@map p.copy(oper = 0, inRate = null, outRate = null)
                var q = p.copy(admin = v.admin, oper = v.oper)
                q = if (was == null || (q.last.octIn == null && q.last.errIn == null)) q.copy(last = v.c)
                    else SnmpMath.apply(q, v.c, sec, reset, System.currentTimeMillis()).copy(history = emptyList())
                if (wraps(q.last.wide, q.speed, sec)) q = q.copy(inRate = null, outRate = null)
                out += Port(q.name, q.up, q.load, q.newErrors - p.newErrors)
                q
            }
            base = t; agent = info.agentUptime; agentAt = read
            return Reading(info.name, info.cpu, sensors, out)
        } catch (e: Exception) { close(); throw e }
    }

    fun close() { client?.close(); client = null; dev = null }

    companion object {
        /** 32-битный счётчик быстрого порта между опросами успевает переполниться: скорости по нему верить нельзя. */
        fun wraps(wide: Boolean, speed: Double, sec: Double) = !wide && speed / 8 * sec > 4_294_967_295.0
    }
}

data class SnmpWatched(
    val id: String = UUID.randomUUID().toString(), val name: String = "", val host: String = "", val community: String = "public", val v2: Boolean = true, val on: Boolean = true,
    /** Пороги; 0 — не следить. */
    val load: Int = 80, val errors: Int = 100, val temp: Int = 70, val cpu: Int = 90,
    /** Порты, за которыми не следим, через запятую. */
    val skip: String = "",
    /** О чём уже сообщили: ключ → текст. */
    val active: Map<String, String> = emptyMap(),
    /** Есть — опрос по SNMPv3. */
    val v3: SnmpV3? = null,
) {
    val title get() = name.ifEmpty { host }
    val skipped get() = skip.lowercase().split(',', ';', '\n').map { it.trim() }.filter { it.isNotEmpty() }.toSet()
}

/**
 * Слежение за устройствами по SNMP: загрузка портов, ошибки, температура, процессор.
 * При включённом мониторинге в фоне работает и без экрана. Список с community хранится только на этом телефоне и в резервную копию не попадает.
 */
class SnmpWatch private constructor(private val ctx: Context, private val scope: CoroutineScope) {
    data class State(val at: Long? = null, val error: String? = null, val port: Pair<String, Double>? = null, val temp: Double? = null, val cpu: Double? = null,
        /** Нагрузка появляется со второго опроса. */
        val measured: Boolean = false) {
        val summary: String get() {
            val t = at ?: return "ещё не опрошено"
            return listOfNotNull(port?.let { "${it.first} ${it.second.fmt(0)} %" } ?: if (measured) null else "нагрузка появится после второго опроса",
                temp?.let { "${it.fmt(0)} °C" }, cpu?.let { "процессор ${it.fmt(0)} %" }, SimpleDateFormat("HH:mm", Locale.ROOT).format(Date(t))).joinToString(" · ")
        }
    }

    /** Показатель, который сравнивают с порогом. value null — сейчас неизвестен. */
    class Value(val key: String, val label: String, val value: Double?, val limit: Double, val unit: String)
    data class Change(val key: String, val up: Boolean, val text: String)

    private val prefs = Prefs(ctx)
    val devices = mutableStateListOf<SnmpWatched>().apply {
        prefs.objects("snmpwatch.list")?.forEach { o ->
            val a = o.optJSONObject("active")
            add(SnmpWatched(o.getString("id"), o.optString("name"), o.getString("host"), o.optString("community"), o.optBoolean("v2", true), o.optBoolean("on", true),
                o.optInt("load", 80), o.optInt("errors", 100), o.optInt("temp", 70), o.optInt("cpu", 90), o.optString("skip"),
                a?.keys()?.asSequence()?.associateWith { a.getString(it) } ?: emptyMap(), o.optJSONObject("v3")?.let { SnmpV3.of(it) }))
        }
    }
    val states = mutableStateMapOf<String, State>()
    val busy = mutableStateListOf<String>()
    /** Раз в сколько минут опрашивать. */
    var every by mutableIntStateOf(prefs.long("snmpwatch.every").toInt().takeIf { it in SCHEDULES } ?: 5); private set
    private val probes = HashMap<String, SnmpProbe>()
    private val strikes = HashMap<String, MutableMap<String, Int>>()
    private val next = HashMap<String, Long>()
    /** Ошибки портов за последний час. */
    private val errors = HashMap<String, List<Triple<Long, String, Long>>>()
    private var loop: Job? = null
    /** Опрос ждёт: нет локальной сети и VPN. */
    var offline by mutableStateOf(false); private set

    fun changeEvery(m: Int) { every = m; prefs.setLong("snmpwatch.every", m.toLong()); next.clear() }
    fun find(host: String) = devices.firstOrNull { it.host == host }

    /** Текст ошибки или null. */
    fun save(device: SnmpWatched): String? {
        var d = device.copy(name = LanSpeed.clean(device.name), host = device.host.trim(), community = device.community.ifEmpty { "public" }, skip = device.skip.take(500), v3 = device.v3?.let { it.copy(user = it.user.trim()) })
        d.v3?.problem?.let { return it }
        if (split(d.host) == null) return "Проверьте адрес: например, 192.168.1.1"
        if (devices.any { it.host == d.host && it.id != d.id }) return "Устройство с таким адресом уже есть в списке"
        if (d.load !in 0..100 || d.cpu !in 0..100 || d.temp !in 0..150 || d.errors !in 0..1_000_000) return "Проверьте пороги: проценты от 0 до 100, температура до 150 °C"
        val i = devices.indexOfFirst { it.id == d.id }
        if (i >= 0) {
            // Устройство с другим адресом — уже не то, о котором сообщали.
            d = d.copy(active = if (devices[i].host == d.host && d.on) devices[i].active else emptyMap())
            devices[i] = d
        } else devices += d
        forget(d.id); store()
        return null
    }

    fun remove(d: SnmpWatched) { devices.removeAll { it.id == d.id }; states.remove(d.id); forget(d.id); store() }

    private fun forget(id: String) { probes.remove(id); strikes.remove(id); next.remove(id); errors.remove(id) }

    private fun store() = prefs.setObjects("snmpwatch.list", devices.map {
        JSONObject().put("id", it.id).put("name", it.name).put("host", it.host).put("community", it.community).put("v2", it.v2).put("on", it.on)
            .put("load", it.load).put("errors", it.errors).put("temp", it.temp).put("cpu", it.cpu).put("skip", it.skip).put("active", JSONObject(it.active)).put("v3", it.v3?.json())
    })

    private fun apply(id: String, changes: List<Change>, drop: Set<String> = emptySet()) {
        val i = devices.indexOfFirst { it.id == id }
        if (i < 0 || (changes.isEmpty() && drop.isEmpty())) return
        val d = devices[i]
        devices[i] = d.copy(active = d.active - drop - changes.filter { !it.up }.map { it.key }.toSet() + changes.filter { it.up }.associate { it.key to it.text })
        store()
        for ((up, icon, head) in listOf(Triple(true, "🟠", "Порог превышен: "), Triple(false, "🟢", "Снова в норме: "))) {
            val l = changes.filter { it.up == up }.map { it.text }
            if (l.isEmpty()) continue
            val body = l.take(10).joinToString("\n") + if (l.size > 10) "\nи ещё: ${l.size - 10}" else ""
            Notifier.send(ctx, "snmp-$id-$up", head + d.title, body)
            MonitorState.get(ctx).telegram.note("$icon $head${d.title}\n$body")
        }
    }

    fun checkNow(d: SnmpWatched) { scope.launch { check(d) } }

    suspend fun check(d: SnmpWatched) {
        val (h, port) = split(d.host) ?: return
        if (d.id in busy) return
        busy += d.id
        try {
            val p = probes.getOrPut(d.id) { SnmpProbe(h, port, d.community, d.v2, d.v3) }
            var error: String? = null
            val r = withContext(Dispatchers.IO) {
                try { p.round() } catch (e: CancellationException) { throw e } catch (e: Exception) { error = if (e is SnmpException) e.message else "Ошибка опроса: ${e.message}"; null }
            }
            // Пока шёл опрос, устройство могли изменить или удалить.
            val cur = devices.firstOrNull { it.id == d.id }
            if (cur == null || probes[d.id] !== p) { withContext(Dispatchers.IO) { p.close() }; return }
            val s = states[d.id] ?: State(); val mark = strikes.getOrPut(d.id) { HashMap() }
            val quiet = MonitorState.get(ctx).quietNow
            if (r == null) {
                states[d.id] = s.copy(error = error ?: "Нет ответа")
                if (!quiet && SILENT !in cur.active) {
                    val n = (mark[SILENT] ?: 0) + 1; mark[SILENT] = n
                    if (n >= NEEDED) { mark.remove(SILENT); apply(d.id, listOf(Change(SILENT, true, "Не отвечает по SNMP"))) }
                }
            } else {
                val skip = cur.skipped
                val top = r.ports.filter { it.up && it.load != null && it.name.lowercase() !in skip }.maxByOrNull { it.load!! }
                states[d.id] = State(r.time, null, top?.let { it.name to it.load!! }, r.sensors.maxOfOrNull { it.value }, r.cpu, s.measured || (s.at != null && s.error == null))
                val log = errors[d.id].orEmpty().filter { r.time - it.first < 3_600_000 } + r.ports.filter { it.errors > 0 }.map { Triple(r.time, it.name, it.errors) }
                errors[d.id] = log
                if (!quiet) {
                    mark.remove(SILENT)
                    val v = values(cur, r, log.groupBy { it.second }.mapValues { e -> e.value.sumOf { it.third } })
                    val changes = (if (SILENT in cur.active) listOf(Change(SILENT, false, "Отвечает по SNMP")) else emptyList()) + evaluate(v, cur.active, mark)
                    // Порог выключили, порт исчез или попал в исключения: превышение больше не наше.
                    apply(d.id, changes, cur.active.keys - v.map { it.key }.toSet() - SILENT)
                }
            }
            // Подозрение перепроверяем через минуту, не дожидаясь расписания.
            next[d.id] = clock() + if (mark.isEmpty()) every * 60_000L else 60_000L
        } finally { busy -= d.id }
    }

    /** Идёт, пока живо приложение или служба мониторинга. */
    fun start() {
        if (loop != null) return
        loop = scope.launch {
            while (true) {
                val due = devices.filter { it.on && clock() >= (next[it.id] ?: 0) }
                offline = !localNetwork(ctx)
                if (!offline) due.forEach { d -> launch { check(d) } }
                delay(10_000)
            }
        }
    }

    companion object {
        /** Без сети виноваты не устройства. По мобильной сети без VPN до них тоже не достучаться. */
        fun localNetwork(ctx: Context): Boolean {
            val cm = ctx.getSystemService(ConnectivityManager::class.java)
            val c = cm.getNetworkCapabilities(cm.activeNetwork ?: return false) ?: return false
            return !c.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) || c.hasTransport(NetworkCapabilities.TRANSPORT_VPN)
        }

        val SCHEDULES = listOf(1, 5, 15)
        const val NEEDED = 2
        const val SILENT = "silent"

        @android.annotation.SuppressLint("StaticFieldLeak")   // хранится только контекст приложения
        private var instance: SnmpWatch? = null
        fun get(ctx: Context): SnmpWatch = instance ?: SnmpWatch(ctx.applicationContext, CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)).also { instance = it }

        private fun clock() = android.os.SystemClock.elapsedRealtime()

        /** «адрес» или «адрес:порт». */
        fun split(s: String): Pair<String, Int>? {
            val t = s.trim()
            // Одно двоеточие — порт, несколько — адрес IPv6.
            if (t.count { it == ':' } != 1) return Validator.host(t)?.let { it to 161 }
            val h = Validator.host(t.substringBefore(':')) ?: return null
            return t.substringAfter(':').toIntOrNull()?.takeIf { it in 1..65535 }?.let { h to it }
        }

        fun values(d: SnmpWatched, r: SnmpProbe.Reading, hour: Map<String, Long>): List<Value> {
            val skip = d.skipped; val out = java.util.TreeMap<String, Value>()
            // Одинаковые имена портов и датчиков: берём худший.
            fun add(v: Value) { val o = out[v.key]; if (o == null || (o.value ?: -1.0) < (v.value ?: -1.0)) out[v.key] = v }
            for (p in r.ports) {
                if (p.name.lowercase() in skip) continue
                if (d.load > 0) add(Value("load/" + p.name, "Порт ${p.name}: загрузка", if (p.up) p.load else 0.0, d.load.toDouble(), " %"))
                if (d.errors > 0) add(Value("err/" + p.name, "Порт ${p.name}: ошибок за час", (hour[p.name] ?: 0).toDouble(), d.errors.toDouble(), ""))
            }
            if (d.temp > 0) r.sensors.forEach { add(Value("temp/" + it.name, "Температура, ${it.name}", it.value, d.temp.toDouble(), " °C")) }
            if (d.cpu > 0 && r.cpu != null) add(Value("cpu", "Процессор", r.cpu, d.cpu.toDouble(), " %"))
            return out.values.toList()
        }

        /** Превышение — две проверки подряд, чтобы не сообщать о коротком всплеске; возврат — ниже 90 % порога. */
        fun evaluate(values: List<Value>, active: Map<String, String>, strikes: MutableMap<String, Int>): List<Change> {
            val out = ArrayList<Change>()
            for (v in values) {
                val x = v.value ?: continue
                val text = "${v.label} ${x.fmt(0)}${v.unit}"
                if (v.key in active) { if (x < v.limit * 0.9) { out += Change(v.key, false, text); strikes.remove(v.key) } }
                else if (x >= v.limit) {
                    val n = (strikes[v.key] ?: 0) + 1; strikes[v.key] = n
                    if (n >= NEEDED) { out += Change(v.key, true, "$text (порог ${v.limit.fmt(0)}${v.unit})"); strikes.remove(v.key) }
                } else strikes.remove(v.key)
            }
            strikes.keys.retainAll(values.map { it.key }.toSet())
            return out
        }
    }
}
