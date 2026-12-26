package local.sysadmintool.tools

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import local.sysadmintool.core.MonitorHistory
import local.sysadmintool.core.fmt
import local.sysadmintool.ui.ChoiceRow
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.SectionCard
import local.sysadmintool.ui.StatCard
import local.sysadmintool.ui.StatRow
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** Отрезок графика и число отрезков; строка таблицы (час или день) и число строк. */
private enum class Period(val title: String, val step: Int, val count: Int, val row: Int, val rows: Int) {
    DAY("Сутки", 600, 144, 3600, 24), WEEK("Неделя", 3600, 168, 86400, 7), MONTH("Месяц", 6 * 3600, 120, 86400, 30)
}

private fun text(sec: Long, format: String) = SimpleDateFormat(format, Locale.forLanguageTag("ru")).format(Date(sec * 1000))

private fun shareColor(s: Double?) = when { s == null -> Color.Gray.copy(alpha = 0.25f); s >= 0.999 -> Green; s >= 0.95 -> Orange; else -> Red }

/** История узла: доступность за сутки, неделю и месяц, график отклика, таблица по часам или дням. */
@Composable
internal fun MonitorHistoryDialog(s: MonitorState, t: MonTarget) {
    var period by remember { mutableStateOf(Period.DAY) }
    val h = s.history
    val tick = s.lastRound   // после каждой проверки данные обновляются
    val sums = remember(tick, t.id) { listOf(1, 7, 30).map { h.total(t.id, it * 86400) } }
    val chart = remember(tick, t.id, period) { h.series(t.id, period.step, period.count) }
    val rows = remember(tick, t.id, period) { h.series(t.id, period.row, period.rows).filter { it.total > 0 }.reversed() }
    Dialog(onDismissRequest = { s.historyOf = null }, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            Column(Modifier.safeDrawingPadding().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text("История узла", style = MaterialTheme.typography.titleLarge)
                        Text(t.label, fontFamily = Mono, style = MaterialTheme.typography.bodyMedium)
                        t.comment?.let { Text(it, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                    }
                    IconButton(onClick = { s.historyOf = null }) { Icon(Icons.Filled.Close, "Закрыть") }
                }
                Text("Доступность", style = MaterialTheme.typography.titleSmall)
                StatRow {
                    StatCard("Сутки", MonitorHistory.percent(sums[0].share), Modifier.weight(1f))
                    StatCard("7 дней", MonitorHistory.percent(sums[1].share), Modifier.weight(1f))
                    StatCard("30 дней", MonitorHistory.percent(sums[2].share), Modifier.weight(1f))
                }
                ChoiceRow("", Period.entries.map { it to it.title }, period) { period = it }
                SectionCard("Средний отклик, мс") { HistoryChart(chart, period != Period.DAY) }
                SectionCard(if (period == Period.DAY) "По часам" else "По дням") {
                    if (rows.isEmpty()) Text("За этот период проверок не было", color = MaterialTheme.colorScheme.onSurfaceVariant)
                    else {
                        @Composable
                        fun Line(a: String, share: String, ms: String, max: String, falls: String, dot: Color?) = Row(Modifier.fillMaxWidth().padding(vertical = 3.dp), verticalAlignment = Alignment.CenterVertically) {
                            val st = if (dot == null) MaterialTheme.typography.labelSmall else MaterialTheme.typography.bodySmall
                            Text(a, Modifier.weight(1.1f), style = st)
                            Box(Modifier.size(8.dp).background(dot ?: Color.Transparent, CircleShape))
                            Text(share, Modifier.weight(1.2f).padding(start = 6.dp), style = st)
                            listOf(ms, max, falls).forEach { Text(it, Modifier.weight(1f), style = st, textAlign = TextAlign.End, maxLines = 1) }
                        }
                        Line(if (period == Period.DAY) "Час" else "День", "Доступность", "Средний", "Наиб.", "Падений", null)
                        rows.forEach { b ->
                            HorizontalDivider()
                            val falls = s.outages.count { it.target == t.id && it.start / 1000 >= b.start && it.start / 1000 < b.start + b.seconds }
                            Line(text(b.start, if (period == Period.DAY) "HH:mm" else "dd.MM, EE"), MonitorHistory.percent(b.share), b.avg?.fmt() ?: "—",
                                if (b.ok > 0) b.max.fmt() else "—", if (falls > 0) "$falls" else "—", shareColor(b.share))
                        }
                    }
                }
                Text("Доступность — доля удачных проверок. Время на паузе и когда мониторинг не работал не учитывается.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

/** Линия среднего отклика, под ней полоса доступности; при касании — подробности отрезка. */
@Composable
private fun HistoryChart(b: List<MonitorHistory.Bucket>, daily: Boolean) {
    var picked by remember(b.size) { mutableStateOf<Int?>(null) }
    val measurer = rememberTextMeasurer()
    val line = MaterialTheme.colorScheme.primary
    val ink = MaterialTheme.colorScheme.onSurfaceVariant
    val info = picked?.let { b.getOrNull(it) }
    Text(
        when {
            info == null -> "Коснитесь графика, чтобы увидеть подробности"
            info.total == 0 -> "${text(info.start, "dd.MM HH:mm")}: проверок не было"
            else -> "${text(info.start, "dd.MM HH:mm")} – ${text(info.start + info.seconds, "HH:mm")}: ${info.avg?.let { "${it.fmt()} мс" } ?: "нет ответа"}, доступность ${MonitorHistory.percent(info.share)}"
        }, style = MaterialTheme.typography.bodySmall, color = ink, fontWeight = if (info != null) FontWeight.SemiBold else null, minLines = 2,
    )
    Canvas(Modifier.fillMaxWidth().height(190.dp)
        .pointerInput(b.size) { detectTapGestures { p -> picked = pick(p.x, size.width.toFloat(), 40.dp.toPx(), b.size) } }
        .pointerInput(b.size) { detectHorizontalDragGestures { c, _ -> picked = pick(c.position.x, size.width.toFloat(), 40.dp.toPx(), b.size) } }
    ) {
        val left = 40.dp.toPx(); val top = 6.dp.toPx()
        val plot = size.height - top - 38.dp.toPx()
        val step = (size.width - left) / maxOf(1, b.size)
        val peak = niceCeil(maxOf(1.0, b.maxOfOrNull { it.avg ?: 0.0 } ?: 1.0))
        val style = TextStyle(color = ink, fontSize = 10.sp)
        for (i in 0..4) {
            val y = top + plot * i / 4
            drawLine(ink.copy(alpha = 0.2f), Offset(left, y), Offset(size.width, y), 1f)
            val l = measurer.measure(java.text.DecimalFormat("0.##", java.text.DecimalFormatSymbols(Locale.US)).format(peak * (4 - i) / 4), style)
            drawText(l, topLeft = Offset(left - 6.dp.toPx() - l.size.width, y - l.size.height / 2))
        }
        var prev: Offset? = null
        b.forEachIndexed { i, x ->
            drawRect(shareColor(x.share), Offset(left + step * i, top + plot + 7.dp.toPx()), Size(maxOf(1f, step - if (step > 6) 1.5f else 0f), 8.dp.toPx()))
            val a = x.avg
            if (a == null) { prev = null; return@forEachIndexed }
            val p = Offset(left + step * (i + 0.5f), (top + plot * (1 - a / peak)).toFloat())
            val q = prev
            if (q != null) drawLine(line, q, p, 2.dp.toPx(), StrokeCap.Round)
            else if (b.getOrNull(i + 1)?.avg == null) drawCircle(line, 2.dp.toPx(), p)
            prev = p
        }
        for (k in 0..4) {
            val i = minOf(b.size - 1, b.size * k / 4)
            if (i < 0) break
            val l = measurer.measure(text(b[i].start, if (daily) "dd.MM" else "HH:mm"), style)
            val x = when (k) { 0 -> left; 4 -> size.width - l.size.width; else -> left + step * i - l.size.width / 2 }
            drawText(l, topLeft = Offset(x, size.height - l.size.height))
        }
        picked?.let { val x = left + step * (it + 0.5f); drawLine(Color.White.copy(alpha = 0.6f), Offset(x, top), Offset(x, top + plot + 15.dp.toPx()), 1.dp.toPx()) }
    }
}

private fun pick(x: Float, width: Float, left: Float, n: Int): Int? = if (x < left || n == 0) null else ((x - left) / ((width - left) / n)).toInt().coerceIn(0, n - 1)

private fun niceCeil(v: Double): Double {
    val e = Math.pow(10.0, Math.floor(Math.log10(v)))
    return listOf(1.0, 2.0, 2.5, 5.0, 10.0).map { it * e }.first { it >= v * 0.9999999 }
}
