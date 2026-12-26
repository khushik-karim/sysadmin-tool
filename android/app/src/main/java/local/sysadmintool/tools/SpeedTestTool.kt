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
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.sysadmintool.core.fmt
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.RunButton
import local.sysadmintool.ui.SectionCard
import local.sysadmintool.ui.StatCard
import local.sysadmintool.ui.StatRow
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt
import kotlin.random.Random

internal val DownColor = Color(0xFF4DA3FF)
internal val UpColor = Color(0xFFBF5AF2)

class SpeedTestState(private val scope: CoroutineScope) {
    enum class Phase(val title: String) { IDLE("Готов к запуску"), LATENCY("Задержка…"), DOWNLOAD("Скачивание…"), UPLOAD("Отдача…"), DONE("Готово") }

    var phase by mutableStateOf(Phase.IDLE)
    var download by mutableStateOf<Double?>(null)
    var upload by mutableStateOf<Double?>(null)
    var live by mutableStateOf<Double?>(null)
    var ping by mutableStateOf<Double?>(null)
    var jitter by mutableStateOf<Double?>(null)
    var loadedPing by mutableStateOf<Double?>(null)
    var colo by mutableStateOf("")
    var usedMB by mutableDoubleStateOf(0.0)
    var error by mutableStateOf<String?>(null)
    var finishedAt by mutableStateOf<Long?>(null)
    val downSeries = mutableStateListOf<Double>()
    val upSeries = mutableStateListOf<Double>()
    private var job: Job? = null

    val running get() = phase != Phase.IDLE && phase != Phase.DONE

    companion object {
        const val BASE = "https://speed.cloudflare.com"
        const val STREAMS = 4
        const val DOWN_MS = 10_000L
        const val UP_MS = 8_000L

        fun median(a: List<Double>) = a.sorted().let { s -> if (s.size % 2 == 1) s[s.size / 2] else (s[s.size / 2 - 1] + s[s.size / 2]) / 2 }
        fun fmtSpeed(v: Double?) = v?.let { if (it >= 100) it.fmt(0) else it.fmt(1) } ?: "—"
    }

    fun start() {
        if (running) return
        download = null; upload = null; live = null; ping = null; jitter = null; loadedPing = null
        downSeries.clear(); upSeries.clear(); usedMB = 0.0; error = null; colo = ""
        job = scope.launch {
            try {
                latency()
                if (error != null) { phase = Phase.IDLE; return@launch }
                download = transfer(false)
                upload = transfer(true)
            } finally {
                live = null; phase = Phase.DONE; finishedAt = System.currentTimeMillis()
            }
        }
    }

    fun stop() { job?.cancel() }

    /** «Пустой» запрос: время ответа минус обработка на сервере (Server-Timing) ≈ сетевая задержка. */
    private fun probe(): Pair<Double, String>? = try {
        val c = URL("$BASE/__down?bytes=0").openConnection() as HttpURLConnection
        c.connectTimeout = 5000; c.readTimeout = 5000
        c.setRequestProperty("User-Agent", "SysAdminTool speedtest (Android)")
        val t0 = System.nanoTime()
        val code = c.responseCode
        val ms = (System.nanoTime() - t0) / 1e6
        c.inputStream.use { it.readBytes() }
        val server = (c.getHeaderField("Server-Timing") ?: "").let { h -> Regex("dur=([\\d.]+)").findAll(h).sumOf { it.groupValues[1].toDouble() } }
        val ray = c.getHeaderField("cf-ray") ?: ""
        if (code == 200) maxOf(0.1, ms - server) to ray.substringAfterLast('-', "") else null
    } catch (e: Exception) { null }

    private suspend fun latency() {
        phase = Phase.LATENCY
        val first = withContext(Dispatchers.IO) { probe() } ?: run { error = "Сервер теста (speed.cloudflare.com) недоступен"; return }
        colo = first.second
        val samples = mutableListOf<Double>()
        repeat(15) { withContext(Dispatchers.IO) { probe() }?.let { samples += it.first } }
        if (samples.isEmpty()) return
        ping = median(samples)
        jitter = samples.zipWithNext { a, b -> abs(a - b) }.average()
    }

    /** Несколько параллельных потоков фиксированное время; итог — без первой секунды разгона. */
    private suspend fun transfer(up: Boolean): Double? = kotlinx.coroutines.coroutineScope {
        phase = if (up) Phase.UPLOAD else Phase.DOWNLOAD
        val bytes = AtomicLong()
        val duration = if (up) UP_MS else DOWN_MS
        val start = System.currentTimeMillis()
        val deadline = start + duration
        val payload = if (up) Random.nextBytes(1 shl 20) else ByteArray(0)
        val baseMB = usedMB

        val workers = List(STREAMS) {
            launch(Dispatchers.IO) {
                while (isActive && System.currentTimeMillis() < deadline) {
                    try {
                        val c = URL(if (up) "$BASE/__up" else "$BASE/__down?bytes=25000000").openConnection() as HttpURLConnection
                        c.connectTimeout = 8000; c.readTimeout = 8000
                        c.setRequestProperty("User-Agent", "SysAdminTool speedtest (Android)")
                        if (up) {
                            val size = 8 * payload.size
                            c.requestMethod = "POST"; c.doOutput = true
                            c.setFixedLengthStreamingMode(size)
                            c.setRequestProperty("Content-Type", "application/octet-stream")
                            c.outputStream.use { out ->
                                var sent = 0
                                while (sent < size && isActive && System.currentTimeMillis() < deadline) {
                                    out.write(payload); sent += payload.size; bytes.addAndGet(payload.size.toLong())
                                }
                                if (sent < size) { c.disconnect(); return@use }
                            }
                            if (System.currentTimeMillis() < deadline) c.responseCode
                        } else {
                            c.inputStream.use { ins ->
                                val buf = ByteArray(64 * 1024)
                                while (isActive && System.currentTimeMillis() < deadline) {
                                    val n = ins.read(buf); if (n < 0) break
                                    bytes.addAndGet(n.toLong())
                                }
                            }
                        }
                        c.disconnect()
                    } catch (e: Exception) {
                        if (System.currentTimeMillis() >= deadline) break
                        delay(200)
                    }
                }
            }
        }
        val pinger = if (up) null else async(Dispatchers.IO) {
            val out = mutableListOf<Double>()
            while (isActive && System.currentTimeMillis() < deadline) { probe()?.let { out += it.first }; delay(400) }
            out
        }

        val marks = mutableListOf(start to 0L)
        var warm: Pair<Long, Long>? = null
        while (System.currentTimeMillis() < deadline) {
            delay(250)
            val now = System.currentTimeMillis(); val b = bytes.get()
            marks += now to b
            if (warm == null && now - start >= 1000) warm = now to b
            marks.lastOrNull { now - it.first >= 1000 }?.let { ref ->
                val mbps = (b - ref.second) * 8.0 / ((now - ref.first) / 1000.0) / 1e6
                live = mbps
                if (up) upSeries += mbps else downSeries += mbps
            }
            usedMB = baseMB + b / 1e6
        }
        workers.forEach { it.cancel() }
        pinger?.await()?.takeIf { it.isNotEmpty() }?.let { loadedPing = median(it) }
        val end = System.currentTimeMillis(); val total = bytes.get()
        usedMB = baseMB + total / 1e6
        live = null
        val w = warm
        if (w == null || end - w.first < 500 || total <= w.second) {
            if (total > 0) total * 8.0 / ((end - start) / 1000.0) / 1e6 else null
        } else (total - w.second) * 8.0 / ((end - w.first) / 1000.0) / 1e6
    }

    fun report(): Report {
        if (download == null && ping == null) return Report.EMPTY
        val r = Report("Cloudflare, узел ${colo.ifEmpty { "?" }}")
        fun tone(v: Double?) = if (v == null) RTone.MUTED else if (v >= 50) RTone.GOOD else if (v >= 10) RTone.WARN else RTone.BAD
        r.metrics(RMetric("Скачивание", "${fmtSpeed(download)} Мбит/с", tone(download)), RMetric("Отдача", "${fmtSpeed(upload)} Мбит/с", tone(upload)),
            RMetric("Задержка", msText(ping), latencyTone(ping), "джиттер ${msText(jitter)}"), RMetric("Под нагрузкой", msText(loadedPing), latencyTone(loadedPing)),
            RMetric("Передано", "${usedMB.fmt(0)} МБ"))
        val n = max(downSeries.size, upSeries.size)
        if (n > 1) r.chart(RChart("Скорость во время теста", "Мбит/с", listOf(
            RSeries("Скачивание", downSeries.toList() + List(n - downSeries.size) { null }, RTone.ACCENT),
            RSeries("Отдача", upSeries.toList() + List(n - upSeries.size) { null }, RTone.GOOD))))
        val p = ping; val l = loadedPing
        if (p != null && l != null && l - p > 100) r.notes(listOf(RTone.WARN to "Под нагрузкой задержка выросла на ${(l - p).roundToInt()} мс — признак переполненных буферов (bufferbloat). Помогает SQM/QoS на роутере."))
        return r
    }
}

@Composable
fun SpeedTestScreen(s: SpeedTestState) {
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            RunButton(s.running, { s.start() }, { s.stop() }, "Начать тест")
            Column(Modifier.padding(start = 12.dp)) {
                Text(s.phase.title, style = MaterialTheme.typography.bodyMedium)
                if (s.colo.isNotEmpty()) Text("Узел Cloudflare: ${s.colo}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        s.error?.let { Text(it, color = Red) }
        StatRow {
            Big("Скачивание", if (s.phase == SpeedTestState.Phase.DOWNLOAD) s.live else s.download, DownColor, Modifier.weight(1f))
            Big("Отдача", if (s.phase == SpeedTestState.Phase.UPLOAD) s.live else s.upload, UpColor, Modifier.weight(1f))
        }
        StatRow {
            StatCard("Задержка", s.ping?.let { "${it.fmt()} мс" } ?: "—", Modifier.weight(1f))
            StatCard("Джиттер", s.jitter?.let { "${it.fmt()} мс" } ?: "—", Modifier.weight(1f))
        }
        StatRow {
            val diff = (s.loadedPing ?: 0.0) - (s.ping ?: 0.0)
            StatCard("Под нагрузкой", s.loadedPing?.let { "${it.fmt()} мс" } ?: "—", Modifier.weight(1f),
                if (s.loadedPing == null) Color.Unspecified else if (diff > 50) Red else if (diff > 30) Orange else Green)
            StatCard("Передано", "${s.usedMB.fmt(0)} МБ", Modifier.weight(1f))
        }
        SectionCard("Скорость во время теста, Мбит/с") {
            SpeedChart(s.downSeries, s.upSeries, Modifier.fillMaxWidth().height(140.dp))
            Row {
                Text("● скачивание  ", color = DownColor, style = MaterialTheme.typography.labelSmall)
                Text("● отдача", color = UpColor, style = MaterialTheme.typography.labelSmall)
            }
        }
        Text(
            "Тест передаёт много данных: на мобильном интернете это расходует трафик. Рост задержки под нагрузкой больше чем на 30–50 мс — признак переполненных буферов роутера (bufferbloat). IP-адрес, который возвращает сервер, приложение не показывает.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@Composable
internal fun Big(title: String, v: Double?, color: Color, modifier: Modifier) {
    SectionCard(modifier = modifier) {
        Text(title, color = color, style = MaterialTheme.typography.labelLarge)
        Row(verticalAlignment = Alignment.Bottom) {
            Text(SpeedTestState.fmtSpeed(v), fontSize = 32.sp, fontWeight = FontWeight.SemiBold)
            Text(" Мбит/с", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(bottom = 5.dp))
        }
    }
}

@Composable
internal fun SpeedChart(down: List<Double>, up: List<Double>, modifier: Modifier) {
    Canvas(modifier) {
        val peak = maxOf(1.0, (down + up).maxOrNull() ?: 1.0) * 1.1
        val n = maxOf(down.size, up.size, 30)
        for (i in 0..4) {
            val y = size.height * i / 4
            drawLine(Color.Gray.copy(alpha = 0.2f), Offset(0f, y), Offset(size.width, y))
        }
        fun line(v: List<Double>, c: Color) {
            if (v.size < 2) return
            val p = Path()
            v.forEachIndexed { i, x ->
                val pt = Offset(size.width * i / (n - 1), (size.height * (1 - x / peak)).toFloat())
                if (i == 0) p.moveTo(pt.x, pt.y) else p.lineTo(pt.x, pt.y)
            }
            drawPath(p, c, style = Stroke(width = 4f))
        }
        line(down, DownColor); line(up, UpColor)
    }
}
