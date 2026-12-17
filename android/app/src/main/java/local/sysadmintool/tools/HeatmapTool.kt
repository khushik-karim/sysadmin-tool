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
import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Paint
import android.graphics.Typeface
import android.net.Uri
import android.net.wifi.WifiManager
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.GridOn
import androidx.compose.material.icons.filled.Image
import androidx.compose.material.icons.filled.Save
import androidx.compose.material.icons.automirrored.filled.Undo
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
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
import local.sysadmintool.core.IcmpPinger
import local.sysadmintool.core.NetInfo
import local.sysadmintool.core.Prefs
import local.sysadmintool.core.fmt
import local.sysadmintool.ui.SectionCard
import local.sysadmintool.ui.StatCard
import local.sysadmintool.ui.StatRow
import local.sysadmintool.ui.ChoiceRow
import org.json.JSONObject
import java.io.File
import java.net.InetAddress
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

// Тепловая карта Wi-Fi: план помещения (картинка или сетка), точки замера и
// интерполяция между ними. Координаты точек — доли ширины и высоты плана (0…1).

data class HeatPoint(
    val x: Double, val y: Double, val rssi: Int, val pingMs: Double?, val loss: Double?,
    val ssid: String?, val bssid: String?, val channel: Int, val time: Long = System.currentTimeMillis(),
) {
    fun json(): JSONObject = JSONObject().apply {
        put("x", x); put("y", y); put("rssi", rssi); put("ch", channel); put("t", time)
        pingMs?.let { put("ping", it) }; loss?.let { put("loss", it) }
        ssid?.let { put("ssid", it) }; bssid?.let { put("bssid", it) }
    }

    companion object {
        fun from(o: JSONObject) = HeatPoint(
            o.getDouble("x"), o.getDouble("y"), o.getInt("rssi"),
            if (o.has("ping")) o.getDouble("ping") else null, if (o.has("loss")) o.getDouble("loss") else null,
            o.optString("ssid").ifEmpty { null }, o.optString("bssid").ifEmpty { null }, o.optInt("ch"), o.optLong("t"),
        )
    }
}

/** На Android уровень шума недоступен, поэтому показателей два: сигнал и задержка до роутера. */
enum class HeatMetric(val title: String, val unit: String, val legend: Pair<String, String>) {
    RSSI("Сигнал", "dBm", "−90 dBm" to "−30 dBm"),
    PING("Задержка", "мс", "100 мс" to "2 мс");

    fun value(p: HeatPoint): Double? = if (this == RSSI) p.rssi.toDouble() else p.pingMs

    /** 0 — плохо (красный), 1 — хорошо (зелёный). */
    fun quality(v: Double) = (if (this == RSSI) (v + 90) / 60 else 1 - (v - 2) / 98).coerceIn(0.0, 1.0)

    fun label(v: Double) = if (this == RSSI) "${v.roundToInt()}" else if (v < 10) v.fmt(1) else "${v.roundToInt()}"
}

object HeatColors {
    private val stops = listOf(
        0.0 to floatArrayOf(0.86f, 0.15f, 0.15f),
        0.35 to floatArrayOf(0.96f, 0.55f, 0.10f),
        0.6 to floatArrayOf(0.95f, 0.85f, 0.15f),
        1.0 to floatArrayOf(0.20f, 0.78f, 0.35f),
    )

    fun rgb(t: Double): FloatArray {
        for (i in 1 until stops.size) if (t <= stops[i].first) {
            val (a, ca) = stops[i - 1]; val (b, cb) = stops[i]
            val k = ((t - a) / (b - a)).toFloat()
            return FloatArray(3) { ca[it] + (cb[it] - ca[it]) * k }
        }
        return stops.last().second
    }

    fun color(t: Double) = rgb(t).let { Color(it[0], it[1], it[2]) }

    /** Обратно взвешенные расстояния; дальше ~40 % плана от ближайшей точки карта прозрачна. */
    fun render(points: List<HeatPoint>, metric: HeatMetric, aspect: Double): Bitmap? {
        val pts = points.mapNotNull { p -> metric.value(p)?.let { Triple(p.x, p.y, metric.quality(it)) } }
        if (pts.isEmpty()) return null
        val w = 160; val h = max(20, (160 / max(0.2, aspect)).toInt())
        val inner = 0.22; val outer = 0.38   // полная заливка / граница затухания
        val px = IntArray(w * h)
        for (j in 0 until h) {
            val y = (j + 0.5) / h
            for (i in 0 until w) {
                val x = (i + 0.5) / w
                var num = 0.0; var den = 0.0; var nearest = Double.MAX_VALUE; var exact: Double? = null
                for ((x0, y0, q) in pts) {
                    val dx = (x - x0) * aspect; val dy = y - y0
                    val d2 = dx * dx + dy * dy
                    nearest = min(nearest, d2)
                    if (d2 < 1e-9) { exact = q; break }
                    val wgt = 1 / (d2 * sqrt(d2))
                    num += wgt * q; den += wgt
                }
                val q = exact ?: (num / den)
                val d = sqrt(nearest) / max(1.0, aspect)
                val alpha = if (d < inner) 1.0 else max(0.0, 1 - (d - inner) / (outer - inner))
                val c = rgb(q)
                val a = (0.62 * alpha * 255).toInt()
                px[j * w + i] = (a shl 24) or ((c[0] * 255).toInt() shl 16) or ((c[1] * 255).toInt() shl 8) or (c[2] * 255).toInt()
            }
        }
        return Bitmap.createBitmap(px, w, h, Bitmap.Config.ARGB_8888)
    }
}

class HeatmapState(private val ctx: Context, private val scope: CoroutineScope) {
    private val wm = ctx.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
    private val prefs = Prefs(ctx)
    private val planFile = File(ctx.filesDir, "heatmap-plan.png")

    val points = mutableStateListOf<HeatPoint>()
    var metric by mutableStateOf(HeatMetric.RSSI)
        private set
    var plan by mutableStateOf<Bitmap?>(null)
    var overlay by mutableStateOf<ImageBitmap?>(null)
    var measuring by mutableStateOf<Offset?>(null)
    var status by mutableStateOf<String?>(null)
    var liveRssi by mutableStateOf<Int?>(null)
    var liveSsid by mutableStateOf<String?>(null)
    private var live: Job? = null

    init {
        prefs.objects("heatmap.points")?.forEach { runCatching { points += HeatPoint.from(it) } }
        if (planFile.exists()) plan = BitmapFactory.decodeFile(planFile.path)
        rerender()
    }

    val aspect: Double get() = plan?.let { it.width.toDouble() / it.height } ?: (4.0 / 3.0)

    fun rerender() { overlay = HeatColors.render(points, metric, aspect)?.asImageBitmap() }

    private fun changed() {
        prefs.setObjects("heatmap.points", points.map { it.json() })
        rerender()
    }

    fun selectMetric(m: HeatMetric) { metric = m; rerender() }

    /** Картинку уменьшаем до 2048 px по большей стороне и храним копию в PNG. */
    fun loadPlan(uri: Uri, keepPoints: Boolean) {
        scope.launch {
            val bmp = withContext(Dispatchers.IO) {
                runCatching {
                    val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    ctx.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, opts) }
                    var sample = 1
                    while (max(opts.outWidth, opts.outHeight) / sample > 2048) sample *= 2
                    val b = ctx.contentResolver.openInputStream(uri)?.use {
                        BitmapFactory.decodeStream(it, null, BitmapFactory.Options().apply { inSampleSize = sample })
                    }
                    b?.also { planFile.outputStream().use { o -> it.compress(Bitmap.CompressFormat.PNG, 100, o) } }
                }.getOrNull()
            }
            if (bmp == null) { Toast.makeText(ctx, "Не удалось открыть картинку", Toast.LENGTH_SHORT).show(); return@launch }
            if (!keepPoints) points.clear()
            plan = bmp
            changed()
        }
    }

    fun clearPlan() { planFile.delete(); plan = null; rerender() }

    fun startLive() {
        if (live?.isActive == true) return
        live = scope.launch {
            while (isActive) {
                val (r, s) = read()
                liveRssi = r; liveSsid = s
                delay(1000)
            }
        }
    }

    fun stopLive() { live?.cancel() }

    @Suppress("DEPRECATION")
    @SuppressLint("MissingPermission")
    private fun read(): Pair<Int?, String?> {
        if (NetInfo.active(ctx)?.transport != "Wi-Fi") return null to null
        val info = wm.connectionInfo ?: return null to null
        val r = info.rssi.takeIf { it in -126..-1 }
        return r to info.ssid?.trim('"')?.takeIf { it != "<unknown ssid>" }
    }

    /** Замер в точке: 5 отсчётов сигнала за 2 секунды и 4 ping до шлюза параллельно. */
    @Suppress("DEPRECATION")
    @SuppressLint("MissingPermission")
    fun measure(x: Double, y: Double) {
        if (measuring != null) return
        if (read().first == null) { status = "Нет подключения к Wi-Fi: замер невозможен"; return }
        measuring = Offset(x.toFloat(), y.toFloat())
        status = "Замер…"
        scope.launch {
            val ping = async(Dispatchers.IO) { pingGateway() }
            val samples = mutableListOf<Int>()
            repeat(5) { k ->
                read().first?.let { samples += it }
                if (k < 4) delay(450)
            }
            val (ms, loss) = ping.await()
            measuring = null
            if (samples.isEmpty()) { status = "Связь пропала во время замера"; return@launch }
            val info = wm.connectionInfo
            val avg = samples.average().roundToInt()
            points += HeatPoint(
                x, y, avg, ms, loss,
                ssid = info?.ssid?.trim('"')?.takeIf { it != "<unknown ssid>" },
                bssid = info?.bssid?.takeIf { it != "02:00:00:00:00:00" },
                channel = WifiUtil.channel(info?.frequency ?: 0),
            )
            changed()
            status = "Точка ${points.size}: $avg dBm" + (ms?.let { ", ping ${it.fmt(1)} мс" } ?: "")
        }
    }

    private fun pingGateway(): Pair<Double?, Double?> {
        val gw = NetInfo.active(ctx)?.gateway ?: return null to null
        return try {
            IcmpPinger(InetAddress.getByName(gw)).use { p ->
                val res = (1..4).map { seq -> p.ping(seq, 1000).also { Thread.sleep(150) } }
                val ok = res.filterNotNull()
                (if (ok.isEmpty()) null else ok.average()) to (100.0 * (res.size - ok.size) / res.size)
            }
        } catch (e: Exception) { null to null }
    }

    fun remove(i: Int) { if (i in points.indices) { points.removeAt(i); status = null; changed() } }
    fun undo() { if (points.isNotEmpty()) { points.removeAt(points.lastIndex); status = null; changed() } }
    fun clear() { points.clear(); status = null; changed() }

    fun report(): Report {
        if (points.isEmpty()) return Report.EMPTY
        val f = SimpleDateFormat("HH:mm:ss", Locale.US)
        val r = Report("Точек замера: ${points.size}")
        val rs = points.map { it.rssi }
        val weak = rs.count { it < -70 }
        val pings = points.mapNotNull { it.pingMs }.sorted()
        val avg = rs.average().roundToInt()
        r.metrics(RMetric("Лучший сигнал", "${rs.max()} dBm", signalTone(rs.max())), RMetric("Средний", "$avg dBm", signalTone(avg)),
            RMetric("Худший", "${rs.min()} dBm", signalTone(rs.min())), RMetric("Слабых точек", "$weak", if (weak > 0) RTone.WARN else RTone.GOOD, "сигнал < −70 dBm"),
            RMetric("Ping медиана", if (pings.isEmpty()) "—" else msText(pings[pings.size / 2])))
        renderPng()?.let { r.image(it, "Карта: ${metric.title.lowercase()}.") }
        r.chart(RChart("Сигнал по точкам", "dBm", listOf(RSeries("", rs.map { it.toDouble() }, RTone.GOOD)), points.indices.map { "${it + 1}" },
            bars = points.size <= 40, zero = false))
        if (weak > 0) r.notes(listOf(RTone.WARN to "В $weak точк${if (weak == 1) "е" else "ах"} сигнал слабее −70 dBm: там возможны обрывы видео и звонков. Поможет перенос роутера ближе к центру или mesh-точка."))
        r.table(listOf("№", ">Сигнал", ">Ping", ">Потери", ">Канал", "BSSID", "Время"), points.mapIndexed { k, p ->
            listOf(cell("${k + 1}"), cell("${p.rssi} dBm", signalTone(p.rssi)), cell(p.pingMs?.let { "${it.fmt(1)} мс" } ?: "—"),
                cell(p.loss?.let { "${it.roundToInt()} %" } ?: "—", if ((p.loss ?: 0.0) > 0) RTone.WARN else RTone.PLAIN),
                cell("${p.channel}"), cell(p.bssid ?: "—", mono = true), cell(f.format(Date(p.time))))
        })
        return r
    }

    /** Картинка: план, тепловой слой, точки со значениями и шкала. */
    fun renderBitmap(): Bitmap {
            val w = 1600
            val mapH = (w / aspect).toInt()
            val bmp = Bitmap.createBitmap(w, mapH + 70, Bitmap.Config.ARGB_8888)
            val c = android.graphics.Canvas(bmp)
            c.drawColor(0xFF101418.toInt())
            val dst = android.graphics.Rect(0, 0, w, mapH)
            val filter = Paint().apply { isFilterBitmap = true }
            val plan = plan
            if (plan != null) c.drawBitmap(plan, null, dst, filter) else {
                c.drawRect(dst, Paint().apply { color = 0xFF1B2026.toInt() })
                val grid = Paint().apply { color = 0x33FFFFFF; strokeWidth = 1f }
                val step = w / 24f
                var gx = 0f; while (gx <= w) { c.drawLine(gx, 0f, gx, mapH.toFloat(), grid); gx += step }
                var gy = 0f; while (gy <= mapH) { c.drawLine(0f, gy, w.toFloat(), gy, grid); gy += step }
            }
            HeatColors.render(points, metric, aspect)?.let { c.drawBitmap(it, null, dst, filter) }
            val dot = Paint().apply { isAntiAlias = true }
            val ring = Paint().apply { isAntiAlias = true; style = Paint.Style.STROKE; strokeWidth = 4f; color = android.graphics.Color.WHITE }
            val text = Paint().apply { isAntiAlias = true; textSize = 26f; color = android.graphics.Color.WHITE; typeface = Typeface.DEFAULT_BOLD; textAlign = Paint.Align.CENTER }
            val tag = Paint().apply { isAntiAlias = true; color = 0x99000000.toInt() }
            for (p in points) {
                val v = metric.value(p)
                val cx = (p.x * w).toFloat(); val cy = (p.y * mapH).toFloat()
                dot.color = v?.let { HeatColors.rgb(metric.quality(it)) }
                    ?.let { android.graphics.Color.rgb((it[0] * 255).toInt(), (it[1] * 255).toInt(), (it[2] * 255).toInt()) }
                    ?: android.graphics.Color.GRAY
                c.drawCircle(cx, cy, 11f, dot); c.drawCircle(cx, cy, 11f, ring)
                val label = v?.let(metric::label) ?: "—"
                val tw = text.measureText(label)
                c.drawRoundRect(cx - tw / 2 - 8, cy + 16, cx + tw / 2 + 8, cy + 50, 16f, 16f, tag)
                c.drawText(label, cx, cy + 42, text)
            }
            val legendY = mapH + 30f
            val small = Paint().apply { isAntiAlias = true; textSize = 24f; color = 0xFFB0B8C0.toInt() }
            c.drawText(metric.legend.first, 24f, legendY + 8, small)
            val gx0 = 24f + small.measureText(metric.legend.first) + 16
            val bar = Paint()
            for (k in 0 until 400) {
                val rgb = HeatColors.rgb(k / 399.0)
                bar.color = android.graphics.Color.rgb((rgb[0] * 255).toInt(), (rgb[1] * 255).toInt(), (rgb[2] * 255).toInt())
                c.drawRect(gx0 + k, legendY - 6, gx0 + k + 1, legendY + 6, bar)
            }
            c.drawText(metric.legend.second, gx0 + 416, legendY + 8, small)
            return bmp
    }

    /** PNG для вложения в отчёт. */
    fun renderPng(): ByteArray? = try {
        val out = java.io.ByteArrayOutputStream()
        val b = renderBitmap()
        Bitmap.createScaledBitmap(b, 1000, (1000.0 * b.height / b.width).toInt(), true).compress(Bitmap.CompressFormat.PNG, 100, out)
        out.toByteArray()
    } catch (e: Exception) { null }

    /** PNG для сохранения: план, тепловой слой, точки со значениями и шкала. */
    fun writePng(uri: Uri) {
        try {
            val bmp = renderBitmap()
            ctx.contentResolver.openOutputStream(uri)?.use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
            Toast.makeText(ctx, "Картинка сохранена", Toast.LENGTH_SHORT).show()
        } catch (e: Exception) {
            Toast.makeText(ctx, "Не удалось сохранить: ${e.message}", Toast.LENGTH_LONG).show()
        }
    }
}

@Composable
fun HeatmapScreen(s: HeatmapState) {
    val ctx = LocalContext.current
    var askKeep by remember { mutableStateOf<Uri?>(null) }
    var confirmClear by remember { mutableStateOf(false) }
    var deleteIdx by remember { mutableStateOf<Int?>(null) }
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        if (uri != null) { if (s.points.isEmpty()) s.loadPlan(uri, false) else askKeep = uri }
    }
    val savePng = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("image/png")) { uri ->
        if (uri != null) s.writePng(uri)
    }

    DisposableEffect(Unit) {
        s.startLive()
        onDispose { s.stopLive() }
    }

    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically) {
            FilledTonalButton(onClick = { pick.launch("image/*") }) { Icon(Icons.Filled.Image, null); Text(" План") }
            if (s.plan != null) IconButton(onClick = { s.clearPlan() }) { Icon(Icons.Filled.GridOn, "Сетка вместо плана") }
            IconButton(onClick = { s.undo() }, enabled = s.points.isNotEmpty()) { Icon(Icons.AutoMirrored.Filled.Undo, "Отменить точку") }
            IconButton(onClick = { confirmClear = true }, enabled = s.points.isNotEmpty()) { Icon(Icons.Filled.Delete, "Очистить") }
            IconButton(onClick = { savePng.launch(local.sysadmintool.core.ReportExport.fileName("Тепловая карта Wi-Fi", "png")) },
                enabled = s.points.isNotEmpty()) { Icon(Icons.Filled.Save, "Сохранить картинку") }
        }
        ChoiceRow("Показатель", HeatMetric.entries.map { it to it.title }, s.metric) { s.selectMetric(it) }

        StatRow {
            val r = s.liveRssi
            StatCard("Сейчас", r?.let { "$it dBm" } ?: "нет связи", Modifier.weight(1f),
                color = r?.let { WifiUtil.quality(it).second } ?: Color.Unspecified)
            StatCard("Точек", "${s.points.size}", Modifier.weight(1f))
            val weak = s.points.count { it.rssi < -70 }
            StatCard("Слабый (< −70)", "$weak", Modifier.weight(1f), color = if (weak > 0) local.sysadmintool.ui.Orange else local.sysadmintool.ui.Green)
        }
        val vals = s.points.mapNotNull { s.metric.value(it) }
        if (vals.isNotEmpty()) Text(
            "${s.metric.title}: мин ${s.metric.label(vals.min())}, средн ${s.metric.label(vals.average())}, макс ${s.metric.label(vals.max())} ${s.metric.unit}" +
                (s.liveSsid?.let { " · сеть $it" } ?: ""),
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )

        HeatCanvas(s) { deleteIdx = it }

        Legend(s.metric)
        Text(
            s.status ?: "Нажмите на план там, где стоите: замер займёт 2–3 секунды. Долгое нажатие на точку — удалить её.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        if (s.liveSsid == null && s.liveRssi != null) SectionCard {
            Text("Имя сети и BSSID Android показывает только с доступом к геолокации: его можно дать в «Wi-Fi анализаторе». Сигнал измеряется и без него.",
                style = MaterialTheme.typography.bodySmall)
        }
    }

    askKeep?.let { uri ->
        AlertDialog(
            onDismissRequest = { askKeep = null },
            title = { Text("Удалить точки замеров?") },
            text = { Text("Точки привязаны к старому плану и на новом окажутся не на своих местах.") },
            confirmButton = { TextButton(onClick = { s.loadPlan(uri, false); askKeep = null }) { Text("Удалить точки") } },
            dismissButton = { TextButton(onClick = { s.loadPlan(uri, true); askKeep = null }) { Text("Оставить") } },
        )
    }
    if (confirmClear) AlertDialog(
        onDismissRequest = { confirmClear = false },
        title = { Text("Удалить все точки?") },
        text = { Text("Будет удалено точек: ${s.points.size}.") },
        confirmButton = { TextButton(onClick = { s.clear(); confirmClear = false }) { Text("Удалить") } },
        dismissButton = { TextButton(onClick = { confirmClear = false }) { Text("Отмена") } },
    )
    deleteIdx?.let { i ->
        AlertDialog(
            onDismissRequest = { deleteIdx = null },
            title = { Text("Удалить точку ${i + 1}?") },
            text = { s.points.getOrNull(i)?.let { p -> Text("${p.rssi} dBm" + (p.pingMs?.let { ", ping ${it.fmt(1)} мс" } ?: "")) } },
            confirmButton = { TextButton(onClick = { s.remove(i); deleteIdx = null }) { Text("Удалить") } },
            dismissButton = { TextButton(onClick = { deleteIdx = null }) { Text("Отмена") } },
        )
    }
}

@Composable
private fun HeatCanvas(s: HeatmapState, onLongPress: (Int) -> Unit) {
    val measurer = rememberTextMeasurer()
    val density = LocalDensity.current
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val w = maxWidth
        val h = w / s.aspect.toFloat()
        Box(
            Modifier.width(w).height(h).clip(RoundedCornerShape(10.dp))
                .border(1.dp, MaterialTheme.colorScheme.outlineVariant, RoundedCornerShape(10.dp))
                .background(Color(0xFF1B2026))
                .pointerInput(s.points.size, w) {
                    val wp = size.width.toFloat(); val hp = size.height.toFloat()
                    detectTapGestures(
                        onTap = { o -> s.measure((o.x / wp).toDouble().coerceIn(0.0, 1.0), (o.y / hp).toDouble().coerceIn(0.0, 1.0)) },
                        onLongPress = { o ->
                            val limit = with(density) { 28.dp.toPx() }
                            val near = s.points.withIndex().minByOrNull { (_, p) ->
                                val dx = p.x * wp - o.x; val dy = p.y * hp - o.y; dx * dx + dy * dy
                            }
                            if (near != null) {
                                val dx = near.value.x * wp - o.x; val dy = near.value.y * hp - o.y
                                if (dx * dx + dy * dy <= limit * limit) onLongPress(near.index)
                            }
                        },
                    )
                },
        ) {
            s.plan?.let { Image(it.asImageBitmap(), "План помещения", Modifier.fillMaxSize(), contentScale = ContentScale.FillBounds) }
            Canvas(Modifier.fillMaxSize()) {
                if (s.plan == null) {
                    val step = size.width / 24
                    var x = 0f; while (x <= size.width) { drawLine(Color.White.copy(alpha = 0.08f), Offset(x, 0f), Offset(x, size.height)); x += step }
                    var y = 0f; while (y <= size.height) { drawLine(Color.White.copy(alpha = 0.08f), Offset(0f, y), Offset(size.width, y)); y += step }
                }
                s.overlay?.let {
                    drawImage(it, dstSize = IntSize(size.width.toInt(), size.height.toInt()), filterQuality = FilterQuality.High)
                }
                val style = TextStyle(color = Color.White, fontSize = 10.sp, fontWeight = FontWeight.SemiBold)
                s.points.forEach { p ->
                    val v = s.metric.value(p)
                    val c = Offset((p.x * size.width).toFloat(), (p.y * size.height).toFloat())
                    drawCircle(v?.let { HeatColors.color(s.metric.quality(it)) } ?: Color.Gray, 6.dp.toPx(), c)
                    drawCircle(Color.White, 6.dp.toPx(), c, style = Stroke(2.dp.toPx()))
                    val t = measurer.measure(v?.let(s.metric::label) ?: "—", style)
                    val tl = Offset(c.x - t.size.width / 2f, c.y + 8.dp.toPx())
                    drawRoundRect(Color.Black.copy(alpha = 0.6f), Offset(tl.x - 4.dp.toPx(), tl.y - 1.dp.toPx()),
                        androidx.compose.ui.geometry.Size(t.size.width + 8.dp.toPx(), t.size.height + 2.dp.toPx()),
                        androidx.compose.ui.geometry.CornerRadius(8.dp.toPx()))
                    drawText(t, topLeft = tl)
                }
            }
            s.measuring?.let { m ->
                val px = with(density) { (m.x * w.toPx()).toInt() - 14.dp.roundToPx() }
                val py = with(density) { (m.y * h.toPx()).toInt() - 14.dp.roundToPx() }
                CircularProgressIndicator(Modifier.offset { IntOffset(px, py) }.size(28.dp), strokeWidth = 3.dp)
            }
        }
    }
}

@Composable
private fun Legend(m: HeatMetric) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(m.legend.first, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Box(
            Modifier.width(180.dp).height(8.dp).clip(RoundedCornerShape(4.dp))
                .background(Brush.horizontalGradient((0..10).map { HeatColors.color(it / 10.0) }))
        )
        Text(m.legend.second, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}
