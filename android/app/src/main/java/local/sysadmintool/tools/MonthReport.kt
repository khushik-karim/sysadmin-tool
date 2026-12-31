package local.sysadmintool.tools

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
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
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import local.sysadmintool.ExportAction
import local.sysadmintool.core.MonitorHistory
import local.sysadmintool.core.RChart
import local.sysadmintool.core.RMetric
import local.sysadmintool.core.RSeries
import local.sysadmintool.core.RTone
import local.sysadmintool.core.Report
import local.sysadmintool.core.cell
import local.sysadmintool.core.fmt
import local.sysadmintool.core.msText
import local.sysadmintool.ui.ChoiceRow
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.SectionCard
import local.sysadmintool.ui.StatCard
import local.sysadmintool.ui.StatRow
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

/** Период отчёта: последние 30 дней, текущий или прошлый месяц. Время в мс. */
class ReportPeriod(val title: String, val start: Long, val end: Long) {
    val dates: String get() = SimpleDateFormat("dd.MM.yyyy", Locale.ROOT).let { "${it.format(Date(start))} – ${it.format(Date(end - 1000))}" }

    /** Начала календарных дней периода. */
    val days: List<Long> by lazy {
        val c = midnight(start); val out = ArrayList<Long>()
        while (c.timeInMillis < end && out.size < 40) { out += c.timeInMillis; c.add(Calendar.DAY_OF_MONTH, 1) }
        out
    }

    companion object {
        private fun midnight(ms: Long) = Calendar.getInstance().apply {
            timeInMillis = ms
            listOf(Calendar.HOUR_OF_DAY, Calendar.MINUTE, Calendar.SECOND, Calendar.MILLISECOND).forEach { set(it, 0) }
        }

        private fun name(ms: Long) = SimpleDateFormat("LLLL yyyy", Locale.forLanguageTag("ru")).format(Date(ms)).replaceFirstChar { it.uppercase() }

        fun all(now: Long): List<ReportPeriod> {
            val d30 = midnight(now).apply { add(Calendar.DAY_OF_MONTH, -29) }.timeInMillis
            val m = midnight(now).apply { set(Calendar.DAY_OF_MONTH, 1) }
            val month = m.timeInMillis
            val prev = m.apply { add(Calendar.MONTH, -1) }.timeInMillis
            return listOf(ReportPeriod("30 дней", d30, now), ReportPeriod(name(month), month, now), ReportPeriod(name(prev), prev, month))
        }
    }
}

/** Итоги узла за период. down и longest — мс, watched — какую долю периода узел проверяли. */
class NodeMonth(val target: MonTarget, val sum: MonitorHistory.Bucket, val days: List<MonitorHistory.Bucket>, val falls: Int, val down: Long, val longest: Long, val watched: Double)

/** Часть падения внутри периода, мс. */
fun ReportPeriod.overlap(o: MonOutage, now: Long): Long = (minOf(o.end ?: now, end) - maxOf(o.start, start)).coerceAtLeast(0)

/** Средняя доступность: у каждого узла равный вес, сколько бы раз его ни проверяли. */
private fun average(l: List<Double?>): Double? = l.filterNotNull().takeIf { it.isNotEmpty() }?.average()
private fun tone(s: Double?) = when { s == null -> RTone.MUTED; s >= 0.999 -> RTone.GOOD; s >= 0.95 -> RTone.WARN; else -> RTone.BAD }
private fun span(ms: Long) = if (ms > 0) MonitorState.duration(ms) else "—"

fun MonitorState.months(p: ReportPeriod, now: Long): List<NodeMonth> {
    val days = p.days.map { it / 1000 }
    return (if (hasGroups) sections.flatMap { it.second } else targets.toList()).map { t ->
        val sum = MonitorHistory.Bucket(p.start / 1000); val by = days.map { MonitorHistory.Bucket(it) }
        val list = history.range(t.id, p.start / 1000, p.end / 1000)
        var i = 0
        for (b in list) {
            sum.add(b)
            while (i + 1 < days.size && days[i + 1] <= b.start) i++
            by.getOrNull(i)?.add(b)
        }
        val falls = outages.filter { it.target == t.id && it.start < p.end && (it.end ?: now) > p.start }.map { p.overlap(it, now) }
        NodeMonth(t, sum, by, falls.size, falls.sum(), falls.maxOrNull() ?: 0,
            minOf(1.0, list.size * MonitorHistory.SLOT * 1000.0 / maxOf(1L, minOf(p.end, now) - p.start)))
    }
}

/** Часть сводки о мониторинге; null — узлов нет. */
fun MonitorState.digestText(start: Long, now: Long): String? {
    if (targets.isEmpty()) return null
    val all = months(ReportPeriod("", start, now), now); val seen = all.filter { it.sum.total > 0 }
    var s = "Мониторинг: узлов ${targets.size}" + if (running) "" else ", сейчас остановлен"
    average(seen.map { it.sum.share })?.let { s += ", доступность ${MonitorHistory.percent(it)}" }
    val bad = all.filter { it.falls > 0 }.sortedByDescending { it.down }
    if (bad.isNotEmpty()) s += "\n🔴 Падений: ${bad.sumOf { it.falls }}" + local.sysadmintool.core.Digest.list(bad.map { "${it.target.fullLabel}: ${it.falls}, простой ${MonitorState.duration(it.down)}" })
    else if (seen.isNotEmpty()) s += "\n✅ Падений не было"
    val down = targets.filter { status[it.id]?.up == false }.map { it.fullLabel }
    if (running && down.isNotEmpty()) s += "\nСейчас недоступны:" + local.sysadmintool.core.Digest.list(down)
    return s
}

/** Отчёт о доступности за месяц: доступность — доля удачных проверок, падения и простой — по журналу. */
fun MonitorState.monthReport(p: ReportPeriod, now: Long): Report {
    val all = months(p, now); val list = all.filter { it.sum.total > 0 }
    if (list.isEmpty()) return Report.EMPTY
    val r = Report("${p.title}, ${p.dates}")
    val avg = average(list.map { it.sum.share }); val falls = list.sumOf { it.falls }; val down = list.sumOf { it.down }
    r.metrics(RMetric("Средняя доступность", MonitorHistory.percent(avg), tone(avg)), RMetric("Узлов", "${list.size}", note = "без падений: ${list.count { it.falls == 0 }}"),
        RMetric("Падений", "$falls", if (falls > 0) RTone.WARN else RTone.GOOD), RMetric("Суммарный простой", span(down), if (down > 0) RTone.WARN else RTone.GOOD, "по всем узлам"))
    r.notes(buildList {
        if (falls == 0) add(RTone.GOOD to "За период не было ни одного падения.")
        list.filter { it.down > 0 }.maxByOrNull { it.down }?.let { add(RTone.BAD to "Дольше всех не работал ${it.target.fullLabel}: ${span(it.down)}, падений: ${it.falls}.") }
        val part = list.count { it.watched < 0.9 }
        if (part > 0) add(RTone.WARN to "Узлов, которые проверялись меньше 90 % времени: $part. Для них доступность посчитана только за время проверок.")
        if (all.size > list.size) add(RTone.MUTED to "Без проверок за период, в отчёт не вошли узлы: ${all.size - list.size}.")
        if (outages.size >= MonitorState.MAX_OUTAGES && outages[0].start > p.start)
            add(RTone.WARN to "Журнал хранит последние ${MonitorState.MAX_OUTAGES} падений. Падения до ${MonOutage.date(outages[0].start)} в отчёт не вошли.")
    })
    val day = SimpleDateFormat("dd.MM", Locale.ROOT); val labels = p.days.map { day.format(Date(it)) }
    r.chart(RChart("Средняя доступность по дням", "%", listOf(RSeries("", labels.indices.map { i -> average(list.map { it.days[i].share })?.times(100) })), labels, zero = false))
    if (hasGroups) {
        r.heading("Группы")
        r.table(listOf("Группа", ">Узлов", ">Доступность", ">Падений", ">Простой"), list.groupBy { it.target.group }.map { (g, l) ->
            val a = average(l.map { it.sum.share })
            listOf(cell(g ?: "Без группы"), cell("${l.size}"), cell(MonitorHistory.percent(a), tone(a)), cell("${l.sumOf { it.falls }}"), cell(span(l.sumOf { it.down })))
        })
    }
    r.heading("Узлы")
    r.table(listOf("Узел", "Комментарий", ">Доступность", ">Падений", ">Простой", ">Самое долгое", ">Средний отклик", ">Проверялся"), list.map { n ->
        listOf(cell(n.target.label, mono = true), cell(n.target.comment ?: ""), cell(MonitorHistory.percent(n.sum.share), tone(n.sum.share)), cell("${n.falls}"),
            cell(span(n.down)), cell(span(n.longest)), cell(msText(n.sum.avg)), cell("${(n.watched * 100).fmt(0)} %", if (n.watched < 0.9) RTone.WARN else RTone.PLAIN))
    })
    val ids = list.map { it.target.id }.toSet()
    val longest = outages.filter { it.target in ids && p.overlap(it, now) > 0 }.sortedByDescending { p.overlap(it, now) }
    if (longest.isNotEmpty()) {
        r.heading("Самые долгие падения", if (longest.size > 20) "20 из ${longest.size}" else null)
        r.table(listOf("Узел", "Комментарий", "Причина", "Начало", "Конец", ">Длительность"), longest.take(20).map { o ->
            listOf(cell(o.label, mono = true), cell(o.comment ?: ""), cell(o.reason), cell(MonOutage.date(o.start)), cell(o.endText, if (o.end == null) RTone.BAD else RTone.PLAIN), cell(o.durationText))
        })
    }
    val worst = list.filter { (it.sum.share ?: 1.0) < 0.999 }.sortedBy { it.sum.share }.take(6)
    if (worst.isNotEmpty()) r.heading("Наименее доступные узлы, по дням")
    worst.forEach { n -> r.chart(RChart(n.target.fullLabel, "%", listOf(RSeries("", n.days.map { d -> d.share?.times(100) })), labels, zero = false)) }
    r.text("Доступность — доля удачных проверок. Паузы и время, когда мониторинг не работал, не учитываются. Падение записывается после нескольких неудачных проверок подряд (сколько — задано в правилах уведомлений).")
    return r
}

@Composable
internal fun MonthReportDialog(s: MonitorState) {
    val now = remember { System.currentTimeMillis() }
    val periods = remember { ReportPeriod.all(now) }
    var pick by remember { mutableIntStateOf(0) }
    val p = periods[pick]
    val list = remember(pick) { s.months(p, now).filter { it.sum.total > 0 } }
    val muted = MaterialTheme.colorScheme.onSurfaceVariant; val small = MaterialTheme.typography.bodySmall
    fun color(v: Double?) = when (tone(v)) { RTone.GOOD -> Green; RTone.WARN -> Orange; RTone.BAD -> Red; else -> Color.Unspecified }
    Dialog({ s.showMonth = false }, DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            Column(Modifier.safeDrawingPadding().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text("Отчёт о доступности", style = MaterialTheme.typography.titleLarge)
                        Text(p.dates, style = MaterialTheme.typography.bodyMedium, color = muted)
                    }
                    ExportAction("Доступность за месяц") { s.monthReport(p, now) }
                    IconButton({ s.showMonth = false }) { Icon(Icons.Filled.Close, "Закрыть") }
                }
                ChoiceRow("", periods.indices.map { it to periods[it].title }, pick) { pick = it }
                val avg = average(list.map { it.sum.share })
                StatRow {
                    StatCard("Доступность", MonitorHistory.percent(avg), Modifier.weight(1f), color(avg))
                    StatCard("Узлов", "${list.size}", Modifier.weight(1f))
                }
                StatRow {
                    StatCard("Падений", "${list.sumOf { it.falls }}", Modifier.weight(1f))
                    StatCard("Суммарный простой", span(list.sumOf { it.down }), Modifier.weight(1f))
                }
                SectionCard("Узлы") {
                    if (list.isEmpty()) Text("За этот период проверок не было", color = muted)
                    list.forEachIndexed { i, n ->
                        if (i > 0) HorizontalDivider()
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f)) {
                                Text(n.target.label, fontFamily = Mono)
                                n.target.comment?.let { Text(it, style = small, color = muted) }
                                Text(if (n.falls > 0) "падений: ${n.falls}, простой ${span(n.down)}" else "без падений", style = small, color = muted)
                                if (n.watched < 0.9) Text("проверялся ${(n.watched * 100).fmt(0)} % времени", style = small, color = Orange)
                            }
                            Text(MonitorHistory.percent(n.sum.share), color = color(n.sum.share))
                        }
                    }
                }
                Text("Кнопка сверху сохраняет отчёт в PDF с графиками, таблицами по группам и узлам и списком самых долгих падений.", style = small, color = muted)
            }
        }
    }
}
