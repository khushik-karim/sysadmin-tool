package local.sysadmintool.core

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import local.sysadmintool.tools.KnownDevice
import local.sysadmintool.tools.LanState
import local.sysadmintool.tools.MonitorState
import org.json.JSONArray
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Поиск новых устройств по расписанию. При включённом мониторинге в фоне работает и без экрана.
 * Привязан к одной сети (адрес роутера и подсеть: MAC роутера Android не показывает), в чужой сети новым было бы всё подряд.
 */
class LanWatch private constructor(private val ctx: Context, private val scope: CoroutineScope) {
    private val prefs = Prefs(ctx)
    private val lan get() = LanState.get(ctx)

    /** Раз в сколько минут искать; 0 — не искать. */
    var every by mutableIntStateOf(prefs.long("lanwatch.every").toInt().takeIf { it in SCHEDULES } ?: 0); private set
    var status by mutableStateOf(""); private set
    /** Сейчас телефон в другой сети. */
    var elsewhere by mutableStateOf(false); private set
    var busy by mutableStateOf(false); private set
    private var net: String get() = prefs.string("lanwatch.net").orEmpty(); set(v) = prefs.setString("lanwatch.net", v)
    /** Первая проверка только запоминает устройства. */
    private var learned: Boolean get() = prefs.bool("lanwatch.learned"); set(v) = prefs.setBool("lanwatch.learned", v)
    /** Найденное в тихие часы ждёт их конца. */
    private var waiting: List<String>
        get() = try { JSONArray(prefs.string("lanwatch.waiting") ?: "[]").let { a -> List(a.length()) { a.getString(it) } } } catch (_: org.json.JSONException) { emptyList() }
        set(v) = prefs.setString("lanwatch.waiting", JSONArray(v).toString())
    /** Найденное за последние 8 дней: для сводки. */
    val found: List<Pair<Long, String>> get() = prefs.objects("lanwatch.found").orEmpty().map { it.optLong("date") to it.optString("text") }
    private fun remember(l: List<String>) {
        val now = System.currentTimeMillis()
        prefs.setObjects("lanwatch.found", (found.filter { it.first > now - 8 * 86_400_000L } + l.map { now to it }).takeLast(500).map { org.json.JSONObject().put("date", it.first).put("text", it.second) })
    }
    private var next = 0L
    private var loop: Job? = null

    fun change(m: Int) {
        val was = every
        every = m; prefs.setLong("lanwatch.every", m.toLong())
        if (m == 0) { status = ""; elsewhere = false } else if (was == 0) follow() else next = clock() + m * 60_000L
    }

    /** Следить за сетью, в которой телефон сейчас. */
    fun follow() { net = ""; learned = false; elsewhere = false; scope.launch { scan() } }

    suspend fun scan() {
        if (every == 0 || busy || lan.running) return
        busy = true
        try {
            next = clock() + every * 60_000L
            val a = NetInfo.active(ctx); val v4 = a?.ipv4; val ip = v4?.let { IPv4.parse(it.address) }; val gw = a?.gateway
            if (a == null || v4 == null || ip == null || gw == null || a.transport !in listOf("Wi-Fi", "Ethernet")) {
                status = "Нет подключения к локальной сети"; next = clock() + 60_000; return
            }
            val p = maxOf(v4.prefix, 22); val base = ip and IPv4.mask(p); val subnet = "${IPv4.str(base)}/$p"
            val id = "$gw $subnet"
            if (net.isNotEmpty() && net != id) { elsewhere = true; status = "Сейчас другая сеть, жду возвращения в ${net.substringAfter(' ')}"; return }
            elsewhere = false; net = id
            status = "Проверяю $subnet…"
            val list = lan.sweep(base + 1, (base or (IPv4.mask(p).inv() and 0xFFFFFFFFL)) - 1, v4.address)
            // За время проверки слежение могли выключить.
            if (every == 0 || net != id) return
            val fresh = lan.absorb(list, learned)
            val time = SimpleDateFormat("HH:mm", Locale.ROOT).format(Date())
            status = "$subnet · проверено в $time, " + if (!learned) "запомнено устройств: ${list.size}" else if (fresh.isEmpty()) "новых нет" else "новых: ${fresh.size}"
            if (learned && fresh.isNotEmpty()) { val l = fresh.map { line(it) }; waiting = waiting + l; remember(l) }
            learned = true
            announce()
        } finally { busy = false }
    }

    private fun announce() {
        val w = waiting
        if (w.isEmpty() || MonitorState.get(ctx).quietNow) return
        val title = if (w.size == 1) "Новое устройство в сети" else "Новых устройств в сети: ${w.size}"
        val body = w.take(8).joinToString("\n") + if (w.size > 8) "\nи ещё: ${w.size - 8}" else ""
        Notifier.send(ctx, "lanwatch", title, body)
        MonitorState.get(ctx).telegram.note("🔵 $title\n$body")
        waiting = emptyList()
    }

    /** Идёт, пока живо приложение или служба мониторинга. */
    fun start() {
        if (loop != null) return
        loop = scope.launch {
            while (true) {
                announce()
                if (every > 0 && clock() >= next) scan()
                delay(20_000)
            }
        }
    }

    companion object {
        val SCHEDULES = listOf(0, 15, 60, 360)
        fun title(m: Int) = when { m == 0 -> "нет"; m < 60 -> "$m мин"; else -> "${m / 60} ч" }
        fun line(d: KnownDevice) = listOf(d.ip, d.mac?.let { Oui.describe(it) }, d.name, d.mac).filter { !it.isNullOrEmpty() }.joinToString(" · ")
        private fun clock() = android.os.SystemClock.elapsedRealtime()

        @android.annotation.SuppressLint("StaticFieldLeak")   // хранится только контекст приложения
        private var instance: LanWatch? = null
        fun get(ctx: Context): LanWatch = instance ?: LanWatch(ctx.applicationContext, CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)).also { instance = it }
    }
}
