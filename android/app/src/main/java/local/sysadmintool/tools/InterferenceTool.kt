package local.sysadmintool.tools

import local.sysadmintool.core.RChart
import local.sysadmintool.core.RMetric
import local.sysadmintool.core.RSeries
import local.sysadmintool.core.RTone
import local.sysadmintool.core.RCell
import local.sysadmintool.core.Report
import local.sysadmintool.core.cell
import local.sysadmintool.core.msText
import local.sysadmintool.core.lossTone
import local.sysadmintool.core.latencyTone
import local.sysadmintool.core.signalTone
import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.wifi.WifiManager
import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.Button
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.sysadmintool.core.IcmpPinger
import local.sysadmintool.core.NetInfo
import local.sysadmintool.core.fmt
import local.sysadmintool.ui.ChoiceRow
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.RunButton
import local.sysadmintool.ui.SectionCard
import local.sysadmintool.ui.StatCard
import local.sysadmintool.ui.StatRow
import java.net.InetAddress
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

// Помехи Wi-Fi: соседние сети на том же и перекрывающихся каналах плюс наблюдение во времени
// (провалы сигнала, скачки задержки и потери до роутера). Уровень шума Android не сообщает.

enum class AirKind(val title: String) { CO("Тот же канал"), ADJ("Перекрытие") }

class Interferer(val net: WifiNet, val kind: AirKind, val overlap: Double, val impact: Double, val mine: Boolean)

class AirAnalysis(
    val band: String, val channel: Int, val width: Int,
    val interferers: List<Interferer>, val score: Double, val recommended: Pair<Int, Double>?,
) {
    val coCount get() = interferers.count { it.kind == AirKind.CO }
    val adjCount get() = interferers.count { it.kind == AirKind.ADJ }
    val level get() = AirMath.level(score)
}

object AirMath {
    /** Занятая полоса в МГц с учётом ширины канала. */
    fun span(band: String, ch: Int, width: Int): Pair<Double, Double> {
        val w = max(20, width).toDouble()
        return when (band) {
            "2.4 ГГц" -> {
                val c = if (ch == 14) 2484.0 else 2407.0 + 5 * ch
                if (width >= 40) { if (ch <= 7) (c - 11) to (c + 31) else (c - 31) to (c + 11) } else (c - 11) to (c + 11)
            }
            else -> {
                val is6 = band == "6 ГГц"
                val f0 = if (is6) 5950.0 else 5000.0
                if (width <= 20) { val c = f0 + 5 * ch; (c - 10) to (c + 10) } else {
                    val base = if (is6) 1 else if (ch <= 144) 36 else 149
                    val n = max(1, width / 20) * 4
                    val start = base + max(0, ch - base) / n * n
                    val lo = f0 + 5 * start - 10
                    lo to (lo + w)
                }
            }
        }
    }

    private fun overlap(a: Pair<Double, Double>, b: Pair<Double, Double>) =
        max(0.0, min(a.second, b.second) - max(a.first, b.first))

    fun impact(n: WifiNet, band: String, ch: Int, width: Int): Triple<AirKind, Double, Double>? {
        if (n.band != band || n.channel <= 0) return null
        val mine = span(band, ch, width)
        val ov = overlap(mine, span(band, n.channel, n.widthMhz))
        if (ov <= 0.5) return null
        val frac = min(1.0, ov / (mine.second - mine.first))
        if (n.channel == ch) {
            val i = ((n.rssi + 90) / 30.0).coerceIn(0.0, 1.0)
            return if (i > 0) Triple(AirKind.CO, frac, i) else null
        }
        val i = frac * ((n.rssi + 85) / 25.0).coerceIn(0.0, 1.0)
        return if (i > 0.02) Triple(AirKind.ADJ, frac, i) else null
    }

    fun score(nets: List<WifiNet>, band: String, ch: Int, width: Int) =
        nets.sumOf { impact(it, band, ch, width)?.third ?: 0.0 }

    fun level(s: Double) = when {
        s < 0.6 -> "Низкие" to Green
        s < 1.8 -> "Умеренные" to Orange
        else -> "Высокие" to Red
    }

    fun candidates(band: String, width: Int): List<Int> = when (band) {
        "2.4 ГГц" -> listOf(1, 6, 11)
        "5 ГГц" -> when {
            width <= 20 -> listOf(36, 40, 44, 48, 149, 153, 157, 161, 165)
            width <= 40 -> listOf(36, 44, 149, 157)
            width <= 80 -> listOf(36, 149)
            else -> listOf(36)
        }
        else -> emptyList()
    }

    fun analyze(band: String, ch: Int, width: Int, bssid: String?, ssid: String?, nets: List<WifiNet>): AirAnalysis {
        val others = nets.filter { bssid == null || !it.bssid.equals(bssid, true) }
        val list = others.mapNotNull { n ->
            impact(n, band, ch, width)?.let { (k, f, i) -> Interferer(n, k, f, i, ssid != null && n.ssid == ssid) }
        }.sortedByDescending { it.impact }
        val total = list.sumOf { it.impact }
        val best = candidates(band, width).map { it to score(others, band, it, width) }.minByOrNull { it.second }
        val rec = best?.takeIf { it.first != ch && it.second < total - 0.3 }
        return AirAnalysis(band, ch, width, list, total, rec)
    }
}

class AirSample(val sec: Int, val rssi: Int?, val ping: Double?, val lost: Boolean, val down: Boolean = false)

class AirEpisode(val id: Int, var start: Int, var end: Int) {
    var loss = 0; var spikes = 0; var drops = 0; var down = 0
    var maxPing: Double? = null; var minRssi: Int? = null
    val duration get() = end - start + 1
    val kinds get() = buildList {
        if (down > 0) add("нет связи $down"); if (loss > 0) add("потери $loss"); if (spikes > 0) add("скачки ping $spikes"); if (drops > 0) add("провал сигнала $drops")
    }.joinToString(", ")
}

class AirWatchStats(
    val count: Int = 0, val lossPct: Double? = null, val median: Double? = null, val p95: Double? = null,
    val jitter: Double? = null, val episodes: List<AirEpisode> = emptyList(), val disturbedPct: Double = 0.0,
    val findings: List<Pair<String, Color>> = emptyList(),
) {
    companion object {
        private fun median(v: List<Double>): Double? {
            if (v.isEmpty()) return null
            val s = v.sorted(); val m = s.size / 2
            return if (s.size % 2 == 1) s[m] else (s[m - 1] + s[m]) / 2
        }

        fun compute(samples: List<AirSample>, band: String, pingAvailable: Boolean, neighbors: AirAnalysis?): AirWatchStats {
            if (samples.isEmpty()) return AirWatchStats()
            val pings = samples.mapNotNull { it.ping }
            val lossPct = if (pingAvailable) 100.0 * samples.count { it.lost } / samples.size else null
            val med = if (pingAvailable) median(pings) else null
            val p95 = if (pingAvailable && pings.isNotEmpty()) pings.sorted()[min(pings.size - 1, (pings.size * 0.95).toInt())] else null
            val jitter = if (pings.size > 1) pings.zipWithNext { a, b -> abs(b - a) }.average() else null
            val medRssi = median(samples.mapNotNull { it.rssi?.toDouble() })
            val enough = samples.size >= 10

            val eps = mutableListOf<AirEpisode>()
            for (s in samples) {
                val spike = enough && s.ping != null && med != null && s.ping > max(med * 3, med + 15)
                val drop = enough && s.rssi != null && medRssi != null && s.rssi < medRssi - 8
                if (!(s.lost || spike || drop || s.down)) continue
                if (eps.isEmpty() || s.sec - eps.last().end > 3) eps += AirEpisode(eps.size, s.sec, s.sec)
                val e = eps.last()
                e.end = s.sec
                if (s.lost) e.loss++; if (spike) e.spikes++; if (drop) e.drops++; if (s.down) e.down++
                s.ping?.let { e.maxPing = max(e.maxPing ?: 0.0, it) }
                s.rssi?.let { e.minRssi = min(e.minRssi ?: 0, it) }
            }
            val disturbed = 100.0 * eps.sumOf { it.duration } / samples.size

            val f = mutableListOf<Pair<String, Color>>()
            val drops = eps.sumOf { it.drops }; val down = eps.sumOf { it.down }
            if (!enough) f += "Идёт сбор данных: выводы появятся через 10 секунд." to Color.Gray
            else {
                if (eps.isEmpty() && (lossPct ?: 0.0) < 1) f += "Эфир спокойный: за время наблюдения не было провалов сигнала, скачков задержки и потерь." to Green
                if (down > 0) f += "Телефон терял подключение к Wi-Fi на $down с: роутер перезагружался, сеть отключала устройство или связь пропадала из-за слабого сигнала." to Red
                if (drops > 0) f += "Сигнал проседал на 8 dB и больше ($drops с): препятствие между вами и роутером, движение людей, перемещение телефона или роутер снижал мощность." to Orange
                val quietEps = eps.filter { it.loss + it.spikes > 0 && it.drops == 0 && it.down == 0 }
                val quiet = quietEps.sumOf { it.duration }
                if (quiet > 0) {
                    val ql = quietEps.sumOf { it.loss }; val qs = quietEps.sumOf { it.spikes }
                    val what = if (ql > 0 && qs > 0) "Задержка подскакивала и пакеты терялись" else if (ql > 0) "Пакеты терялись" else "Задержка подскакивала"
                    var t = "$what при ровном сигнале ($quiet с): эфир занят другими устройствами и соседними сетями, работает источник помех не из Wi-Fi (микроволновка, Bluetooth, радионяня) или перегружен сам роутер."
                    if (band == "2.4 ГГц") t += " В 2,4 ГГц так часто мешает микроволновка — проверьте, совпадают ли всплески с её работой."
                    if (neighbors != null && neighbors.coCount + neighbors.adjCount > 0) t += " Рядом ${neighbors.coCount + neighbors.adjCount} сет. на вашем и соседних каналах."
                    f += t to Orange
                }
                if ((lossPct ?: 0.0) >= 2) f += "Потери до роутера ${lossPct!!.fmt(1)} %: звонки и игры будут прерываться. Норма — меньше 1 %." to Red
                if ((jitter ?: 0.0) > 10 && med != null && p95 != null && p95 - med > 10) f += "Большой разброс задержки (джиттер ${jitter!!.fmt(1)} мс) — признак борьбы за эфир." to Orange
            }
            return AirWatchStats(samples.size, lossPct, med, p95, jitter, eps, disturbed, f)
        }

        fun clock(sec: Int) = "%d:%02d".format(sec / 60, sec % 60)
    }
}

class InterferenceState(private val ctx: Context, private val scope: CoroutineScope) {
    private val wm = ctx.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager

    var connected by mutableStateOf(false)
    var ssid by mutableStateOf<String?>(null)
    var bssid by mutableStateOf<String?>(null)
    var rssi by mutableIntStateOf(0)
    var freq by mutableIntStateOf(0)
    val networks = mutableStateListOf<WifiNet>()
    var lastScan by mutableStateOf("")
    var scanNote by mutableStateOf<String?>(null)

    var minutes by mutableIntStateOf(5)
    val samples = mutableStateListOf<AirSample>()
    var watching by mutableStateOf(false)
    var pingAvailable by mutableStateOf(false)
    var stats by mutableStateOf(AirWatchStats())
    private var live: Job? = null
    private var watchJob: Job? = null

    fun hasPermission() =
        ContextCompat.checkSelfPermission(ctx, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED

    val band get() = when { freq >= 5925 -> "6 ГГц"; freq >= 4900 -> "5 ГГц"; else -> "2.4 ГГц" }
    val channel get() = WifiUtil.channel(freq)
    /** Ширину канала Android сообщает только в результатах сканирования: ищем там свою точку доступа. */
    val width get() = networks.firstOrNull { bssid != null && it.bssid.equals(bssid, true) }?.widthMhz ?: 20

    val analysis: AirAnalysis?
        get() = if (connected && channel > 0) AirMath.analyze(band, channel, width, bssid, ssid, networks) else null

    @Suppress("DEPRECATION")
    @SuppressLint("MissingPermission")
    fun readConnection() {
        val info = wm.connectionInfo
        connected = NetInfo.active(ctx)?.transport == "Wi-Fi" && info != null && (info.frequency) > 0
        ssid = info?.ssid?.trim('"')?.takeIf { it != "<unknown ssid>" }
        bssid = info?.bssid?.takeIf { it != "02:00:00:00:00:00" }
        rssi = info?.rssi ?: 0
        freq = info?.frequency ?: 0
    }

    fun startLive() {
        if (live?.isActive == true) return
        live = scope.launch { while (isActive) { readConnection(); delay(2000) } }
    }

    fun stopLive() { if (!watching) live?.cancel() }

    @Suppress("DEPRECATION")
    fun requestScan() {
        val ok = wm.startScan()
        scanNote = if (ok) null else "Android разрешает 4 сканирования за 2 минуты — показаны последние результаты."
        loadResults()
    }

    @SuppressLint("MissingPermission")
    fun loadResults() {
        if (!hasPermission()) return
        val list = wm.scanResults.map { sr ->
            @Suppress("DEPRECATION")
            val name = if (Build.VERSION.SDK_INT >= 33) sr.wifiSsid?.toString()?.trim('"') ?: "" else sr.SSID
            WifiNet(
                ssid = name.ifEmpty { "<скрытая>" }, bssid = sr.BSSID ?: "", rssi = sr.level, freq = sr.frequency,
                channel = WifiUtil.channel(sr.frequency), widthMhz = WifiUtil.width(sr),
                security = WifiUtil.security(sr.capabilities ?: ""), standard = WifiUtil.standard(sr),
            )
        }
        networks.clear(); networks.addAll(list)
        lastScan = java.text.SimpleDateFormat("HH:mm:ss", java.util.Locale.US).format(java.util.Date())
        restat()
    }

    val receiver = object : android.content.BroadcastReceiver() {
        override fun onReceive(c: Context?, i: android.content.Intent?) { loadResults() }
    }

    fun startWatch() {
        if (watching) return
        readConnection()
        if (!connected) { scanNote = "Нет подключения к Wi-Fi"; return }
        samples.clear()
        stats = AirWatchStats()
        watching = true
        startLive()
        val total = minutes * 60
        watchJob = scope.launch {
            val gw = NetInfo.active(ctx)?.gateway
            val pinger = withContext(Dispatchers.IO) {
                try { gw?.let { IcmpPinger(InetAddress.getByName(it)) } } catch (_: Exception) { null }
            }
            pingAvailable = pinger != null
            val t0 = System.currentTimeMillis()
            try {
                var k = 0
                while (isActive && k < total) {
                    val rtt = withContext(Dispatchers.IO) { try { pinger?.ping(k + 1, 900) } catch (_: Exception) { null } }
                    readConnection()
                    samples += AirSample(k, if (connected) rssi else null, rtt, pinger != null && rtt == null, !connected)
                    restat()
                    k++
                    val wait = t0 + k * 1000L - System.currentTimeMillis()
                    if (wait > 0) delay(wait)
                }
            } finally {
                withContext(kotlinx.coroutines.NonCancellable + Dispatchers.IO) { try { pinger?.close() } catch (_: Exception) {} }
                watching = false
            }
        }
    }

    fun stopWatch() { watchJob?.cancel() }

    private fun restat() { stats = AirWatchStats.compute(samples.toList(), band, pingAvailable, analysis) }

    fun report(): Report {
        if (!connected) return Report.EMPTY
        val r = Report("Сеть ${ssid ?: "скрыто"} · канал $channel ($band, $width МГц)")
        fun tone(c: Color) = when (c) { Green -> RTone.GOOD; Red -> RTone.BAD; Orange -> RTone.WARN; else -> RTone.MUTED }
        val m = mutableListOf(RMetric("Сигнал", "$rssi dBm", signalTone(rssi)))
        analysis?.let { a ->
            m += RMetric("Помехи от соседей", a.level.first, tone(a.level.second), "оценка ${a.score.fmt(2)}")
            m += RMetric("Соседних сетей", "${a.coCount + a.adjCount}", note = "на канале ${a.coCount}, с перекрытием ${a.adjCount}")
        }
        r.metrics(m)
        analysis?.let { a ->
            r.heading("Соседние сети, которые мешают")
            r.notes(listOf(a.recommended?.let { RTone.WARN to "Свободнее канал ${it.first}: оценка помех ${it.second.fmt(2)} против ${a.score.fmt(2)} сейчас." }
                ?: (RTone.GOOD to "Текущий канал — один из лучших в этом диапазоне.")))
            if (a.interferers.isNotEmpty()) {
                r.chart(RChart("Влияние соседних сетей", "%", listOf(RSeries("", a.interferers.map { (it.impact * 100).roundToInt().toDouble() }, RTone.WARN)),
                    a.interferers.map { it.net.ssid.ifEmpty { "скрытая" }.take(12) }, bars = true))
                r.table(listOf("Сеть", "BSSID", ">Канал", ">Ширина", ">Сигнал", "Тип", ">Влияние"), a.interferers.map { i ->
                    listOf(cell(i.net.ssid.ifEmpty { "(скрытая)" } + if (i.mine) " (ваша)" else "", if (i.mine) RTone.ACCENT else RTone.PLAIN),
                        cell(i.net.bssid, mono = true), cell("${i.net.channel}"), cell("${i.net.widthMhz} МГц"),
                        cell("${i.net.rssi} dBm", signalTone(i.net.rssi)), cell(i.kind.title),
                        cell("${(i.impact * 100).roundToInt()} %", if (i.impact >= 0.5) RTone.BAD else if (i.impact >= 0.2) RTone.WARN else RTone.PLAIN))
                })
            }
        }
        val s = stats
        if (s.count > 0) {
            r.heading("Наблюдение за эфиром", "${AirWatchStats.clock(s.count)} · каждую секунду")
            r.metrics(RMetric("Потери", s.lossPct?.let { "${it.fmt(1)} %" } ?: "—", lossTone(s.lossPct ?: 0.0)),
                RMetric("Ping медиана", msText(s.median), latencyTone(s.median), "95 %: ${msText(s.p95)}"),
                RMetric("Джиттер", msText(s.jitter), if ((s.jitter ?: 0.0) > 10) RTone.WARN else RTone.PLAIN),
                RMetric("Эпизодов помех", "${s.episodes.size}", if (s.episodes.isEmpty()) RTone.GOOD else RTone.WARN, "${s.disturbedPct.fmt(0)} % времени"))
            val bands = s.episodes.map { it.start..it.end }
            val labels = samples.map { AirWatchStats.clock(it.sec) }
            r.chart(RChart("Ping до роутера", "мс", listOf(RSeries("Ping", samples.map { it.ping })), labels, bands, samples.filter { it.lost }.map { it.sec }))
            r.chart(RChart("Сигнал", "dBm", listOf(RSeries("Сигнал", samples.map { it.rssi?.toDouble() }, RTone.GOOD)), labels, bands, zero = false))
            r.notes(s.findings.map { tone(it.second) to it.first })
            if (s.episodes.isNotEmpty()) {
                r.heading("Эпизоды")
                r.table(listOf("Время", ">Длит.", "Что было", ">Ping до", ">Сигнал до"), s.episodes.map { e ->
                    listOf(cell("${AirWatchStats.clock(e.start)}–${AirWatchStats.clock(e.end + 1)}", mono = true), cell("${e.duration} с"),
                        cell(e.kinds, RTone.WARN), cell(e.maxPing?.let { "${it.roundToInt()} мс" } ?: "—"), cell(e.minRssi?.let { "$it dBm" } ?: "—"))
                })
            }
        }
        return r
    }
}

@Composable
fun InterferenceScreen(s: InterferenceState) {
    val ctx = LocalContext.current
    var granted by remember { mutableStateOf(s.hasPermission()) }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { r ->
        granted = r[Manifest.permission.ACCESS_FINE_LOCATION] == true
        if (granted) s.requestScan()
    }
    DisposableEffect(granted) {
        s.startLive()
        if (granted) {
            ContextCompat.registerReceiver(ctx, s.receiver, IntentFilter(WifiManager.SCAN_RESULTS_AVAILABLE_ACTION), ContextCompat.RECEIVER_NOT_EXPORTED)
            if (s.lastScan.isEmpty()) s.requestScan() else s.loadResults()
        }
        onDispose {
            s.stopLive()
            if (granted) try { ctx.unregisterReceiver(s.receiver) } catch (_: Exception) {}
        }
    }

    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        val a = s.analysis
        if (!s.connected) SectionCard { Text("Нет подключения к Wi-Fi", color = MaterialTheme.colorScheme.onSurfaceVariant) }
        else {
            StatRow {
                StatCard("Канал", "${s.channel} · ${s.width} МГц", Modifier.weight(1f))
                StatCard("Сигнал", "${s.rssi} dBm", Modifier.weight(1f), WifiUtil.quality(s.rssi).second)
                StatCard("Помехи", a?.level?.first ?: "—", Modifier.weight(1f), a?.level?.second ?: Color.Unspecified)
            }
        }

        if (!granted) SectionCard("Нужен доступ к геолокации") {
            Text(
                "Список соседних сетей Android отдаёт только приложениям с доступом к точной геолокации. Координаты приложение не запрашивает и никуда не отправляет. Наблюдение за эфиром работает и без доступа.",
                style = MaterialTheme.typography.bodySmall,
            )
            Button(onClick = {
                val perms = buildList {
                    add(Manifest.permission.ACCESS_FINE_LOCATION); add(Manifest.permission.ACCESS_COARSE_LOCATION)
                    if (Build.VERSION.SDK_INT >= 33) add(Manifest.permission.NEARBY_WIFI_DEVICES)
                }
                launcher.launch(perms.toTypedArray())
            }) { Text("Разрешить") }
        } else SectionCard {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Соседние сети, которые мешают", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                FilledTonalButton(onClick = { s.requestScan() }) { Icon(Icons.Filled.Refresh, null); Text(" Скан") }
            }
            if (s.lastScan.isNotEmpty()) Text("Скан: ${s.lastScan}", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            s.scanNote?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            if (a != null) {
                Text("На том же канале: ${a.coCount} · с перекрытием: ${a.adjCount}", style = MaterialTheme.typography.bodyMedium)
                a.recommended?.let { Text("Свободнее канал ${it.first} (помехи ${it.second.fmt(2)} против ${a.score.fmt(2)}). Канал меняется в настройках роутера.", color = Green, style = MaterialTheme.typography.bodyMedium) }
                    ?: if (s.lastScan.isNotEmpty()) Text("Текущий канал — один из лучших", color = Green, style = MaterialTheme.typography.bodyMedium) else Unit
                if (a.interferers.isEmpty()) Text("На вашем канале и соседних нет других сетей.", color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
                a.interferers.take(25).forEach { i ->
                    HorizontalDivider()
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(i.net.ssid + if (i.mine) "  · ваша" else "", style = MaterialTheme.typography.bodyMedium, maxLines = 1)
                            Text("к. ${i.net.channel} · ${i.net.widthMhz} МГц · ${i.net.rssi} dBm · ${i.kind.title}",
                                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        Column(Modifier.width(72.dp), horizontalAlignment = Alignment.End) {
                            Text("${(i.impact * 100).roundToInt()} %", fontFamily = Mono, style = MaterialTheme.typography.bodySmall)
                            LinearProgressIndicator(
                                progress = { i.impact.toFloat() }, modifier = Modifier.fillMaxWidth(),
                                color = if (i.impact > 0.66) Red else if (i.impact > 0.33) Orange else Color(0xFFF5C542),
                            )
                        }
                    }
                }
                Text(
                    if (a.band == "2.4 ГГц") "В 2,4 ГГц не перекрываются только каналы 1, 6 и 11. Сети на промежуточных каналах мешают сильнее, чем на том же: роутер не может распознать их передачу и принимает её за шум."
                    else "Сети на том же канале делят с вашей эфир по очереди. Сети, чья широкая полоса накрывает ваш канал, мешают частично.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }

        SectionCard("Наблюдение за эфиром") {
            ChoiceRow("Длительность", listOf(1 to "1 мин", 2 to "2 мин", 5 to "5 мин", 10 to "10 мин", 30 to "30 мин"), s.minutes) {
                if (!s.watching) s.minutes = it
            }
            RunButton(s.watching, { s.startWatch() }, { s.stopWatch() }, "Наблюдать")
            val st = s.stats
            if (s.samples.isEmpty() && !s.watching) {
                Text(
                    "Каждую секунду записываются сигнал и ping до роутера. Оставьте телефон на месте: всплески будут отмечены на графике. Чтобы проверить подозрительный прибор, включите его во время наблюдения.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            } else {
                StatRow {
                    StatCard("Прошло", "${AirWatchStats.clock(st.count)} / ${s.minutes}:00", Modifier.weight(1f))
                    StatCard("Потери", st.lossPct?.let { "${it.fmt(1)} %" } ?: "—", Modifier.weight(1f),
                        if ((st.lossPct ?: 0.0) >= 2) Red else if ((st.lossPct ?: 0.0) > 0) Orange else Green)
                    StatCard("Эпизоды", "${st.episodes.size}", Modifier.weight(1f), if (st.episodes.isEmpty()) Green else Orange)
                }
                StatRow {
                    StatCard("Ping медиана", st.median?.let { "${it.fmt(1)} мс" } ?: "—", Modifier.weight(1f))
                    StatCard("95 %", st.p95?.let { "${it.fmt(1)} мс" } ?: "—", Modifier.weight(1f))
                    StatCard("Джиттер", st.jitter?.let { "${it.fmt(1)} мс" } ?: "—", Modifier.weight(1f),
                        if ((st.jitter ?: 0.0) > 10) Orange else Color.Unspecified)
                }
                if (!s.pingAvailable && s.samples.isNotEmpty()) Text("Шлюз не найден — записывается только сигнал.", color = Orange, style = MaterialTheme.typography.bodySmall)
                val n = max(60, s.samples.size)
                Text("Ping до роутера, мс · красное — потери", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                AirChart(s.samples.map { it.ping }, s.samples.map { it.lost }, st.episodes, n, Color(0xFF4DA3FF))
                Text("Сигнал, dBm", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                AirChart(s.samples.map { it.rssi?.toDouble() }, emptyList(), st.episodes, n, Green)
                st.findings.forEach { (t, c) -> Text("• $t", color = c, style = MaterialTheme.typography.bodySmall) }
                if (st.episodes.isNotEmpty()) {
                    Text("Эпизоды", style = MaterialTheme.typography.titleSmall)
                    st.episodes.takeLast(20).reversed().forEach { e ->
                        Text(
                            "${AirWatchStats.clock(e.start)}–${AirWatchStats.clock(e.end + 1)} · ${e.duration} с · ${e.kinds}" +
                                (e.maxPing?.let { " · ping до ${it.fmt(0)} мс" } ?: ""),
                            style = MaterialTheme.typography.bodySmall,
                        )
                    }
                }
            }
        }
    }
}

/** Линия значений по секундам, оранжевые полосы — эпизоды помех, красные линии — потери. */
@Composable
private fun AirChart(values: List<Double?>, lost: List<Boolean>, episodes: List<AirEpisode>, n: Int, color: Color) {
    val grid = MaterialTheme.colorScheme.outlineVariant
    Canvas(Modifier.fillMaxWidth().height(110.dp)) {
        val w = size.width; val h = size.height
        val xs = { i: Double -> (i / max(1, n - 1)) * w }
        val ok = values.filterNotNull()
        for (k in 0..3) { val y = h * k / 3; drawLine(grid, Offset(0f, y), Offset(w, y), 1f) }
        for (e in episodes) {
            val x0 = xs(e.start - 0.5).toFloat().coerceAtLeast(0f); val x1 = xs(e.end + 0.5).toFloat()
            drawRect(Orange.copy(alpha = 0.18f), Offset(x0, 0f), Size(max(2f, x1 - x0), h))
        }
        lost.forEachIndexed { i, l -> if (l) { val x = xs(i.toDouble()).toFloat(); drawLine(Red.copy(alpha = 0.7f), Offset(x, 0f), Offset(x, h), 3f) } }
        if (ok.isEmpty()) return@Canvas
        val lo = ok.min(); val hi = ok.max()
        val pad = max(1.0, (hi - lo) * 0.15)
        val ylo = lo - pad; val yhi = hi + pad
        val path = Path(); var started = false
        values.forEachIndexed { i, v ->
            if (v == null) { started = false; return@forEachIndexed }
            val x = xs(i.toDouble()).toFloat(); val y = (h - (v - ylo) / (yhi - ylo) * h).toFloat()
            if (!started) { path.moveTo(x, y); started = true } else path.lineTo(x, y)
        }
        drawPath(path, color, style = Stroke(width = 4f))
    }
}
