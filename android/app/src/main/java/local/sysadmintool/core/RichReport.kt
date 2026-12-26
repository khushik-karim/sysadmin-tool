package local.sysadmintool.core

import android.util.Base64
import java.util.Locale
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt

// Отчёт инструмента: итоги-карточки, таблицы, графики и выводы.
// Из одного отчёта получаются текст (поделиться, TXT), HTML и PDF (через печать).

enum class RTone { PLAIN, GOOD, WARN, BAD, ACCENT, MUTED;
    val css get() = name.lowercase()
}

data class RCell(val text: String, val tone: RTone = RTone.PLAIN, val mono: Boolean = false)

fun cell(text: String, tone: RTone = RTone.PLAIN, mono: Boolean = false) = RCell(text, tone, mono)

data class RMetric(val label: String, val value: String, val tone: RTone = RTone.PLAIN, val note: String? = null)

data class RSeries(val name: String, val values: List<Double?>, val tone: RTone = RTone.ACCENT)

data class RChart(
    val title: String,
    val unit: String = "",
    val series: List<RSeries>,
    /** Подписи по оси X (по одной на точку); показываются выборочно. */
    val xLabels: List<String> = emptyList(),
    /** Отрезки индексов, выделенные оранжевым (эпизоды). */
    val bands: List<IntRange> = emptyList(),
    /** Индексы, отмеченные красной линией (потери). */
    val marks: List<Int> = emptyList(),
    val bars: Boolean = false,
    /** Ось Y от нуля (для неотрицательных величин). */
    val zero: Boolean = true,
    val caption: String? = null,
)

sealed class RBlock {
    data class Heading(val title: String, val caption: String?) : RBlock()
    data class Metrics(val items: List<RMetric>) : RBlock()
    /** Колонка с «>» в начале названия выравнивается вправо. */
    data class Table(val cols: List<String>, val rows: List<List<RCell>>) : RBlock()
    data class Chart(val chart: RChart) : RBlock()
    data class Notes(val items: List<Pair<RTone, String>>) : RBlock()
    data class Text(val text: String) : RBlock()
    data class Pre(val text: String) : RBlock()
    data class Pairs(val items: List<Pair<String, RCell>>) : RBlock()
    data class Image(val png: ByteArray, val caption: String?) : RBlock()
}

class Report(val subtitle: String = "") {
    val blocks = mutableListOf<RBlock>()
    val isEmpty get() = blocks.isEmpty()

    fun heading(t: String, caption: String? = null) { blocks += RBlock.Heading(t, caption) }
    fun metrics(vararg m: RMetric) = metrics(m.toList())
    fun metrics(m: List<RMetric>) { if (m.isNotEmpty()) blocks += RBlock.Metrics(m) }
    fun table(cols: List<String>, rows: List<List<RCell>>) { if (rows.isNotEmpty()) blocks += RBlock.Table(cols, rows) }
    fun chart(c: RChart) { if (c.series.any { s -> s.values.any { it != null } }) blocks += RBlock.Chart(c) }
    fun notes(n: List<Pair<RTone, String>>) { if (n.isNotEmpty()) blocks += RBlock.Notes(n) }
    fun text(s: String) { if (s.isNotBlank()) blocks += RBlock.Text(s) }
    fun pre(s: String) { if (s.isNotBlank()) blocks += RBlock.Pre(s.trim()) }
    fun pairs(p: List<Pair<String, RCell>>) { if (p.isNotEmpty()) blocks += RBlock.Pairs(p) }
    fun image(png: ByteArray, caption: String? = null) { blocks += RBlock.Image(png, caption) }

    companion object { val EMPTY get() = Report() }
}

fun rnum(v: Double): String =
    if (abs(v) >= 100 || v == v.roundToInt().toDouble()) String.format(Locale.US, "%.0f", v) else String.format(Locale.US, "%.1f", v)

fun msText(v: Double?) = v?.let { String.format(Locale.US, "%.1f мс", it) } ?: "—"

/** Цвет для процента потерь: до 1 % — норма, до 5 % — заметно, больше — плохо. */
fun lossTone(v: Double) = if (v < 1) RTone.GOOD else if (v < 5) RTone.WARN else RTone.BAD

/** Цвет для задержки: до 50 мс — хорошо, до 150 мс — терпимо. */
fun latencyTone(v: Double?) = when {
    v == null -> RTone.MUTED
    v < 50 -> RTone.GOOD
    v < 150 -> RTone.WARN
    else -> RTone.BAD
}

fun signalTone(rssi: Int) = if (rssi >= -60) RTone.GOOD else if (rssi >= -70) RTone.WARN else RTone.BAD

// MARK: Текст

object ReportText {
    fun render(title: String, date: String, r: Report): String = buildString {
        append("SysAdmin Tool — $title\n")
        if (r.subtitle.isNotEmpty()) append(r.subtitle + "\n")
        append(date + "\n" + "─".repeat(48) + "\n")
        if (r.isEmpty) { append("\nНет данных: сначала запустите проверку.\n"); return@buildString }
        for (b in r.blocks) {
            append("\n")
            when (b) {
                is RBlock.Heading -> { append(b.title.uppercase() + "\n"); b.caption?.let { append(it + "\n") } }
                is RBlock.Metrics -> {
                    val w = b.items.maxOf { it.label.length }
                    b.items.forEach { append("${it.label}:".padEnd(w + 2) + it.value + (it.note?.let { n -> " ($n)" } ?: "") + "\n") }
                }
                is RBlock.Table -> append(table(b.cols, b.rows))
                is RBlock.Chart -> {
                    val c = b.chart
                    append("График «${c.title}»")
                    for (s in c.series) {
                        val v = s.values.filterNotNull()
                        if (v.isEmpty()) continue
                        append("\n  " + (if (s.name.isEmpty()) "" else "${s.name}: ") +
                            "точек: ${v.size}, мин ${rnum(v.min())}, средн ${rnum(v.average())}, макс ${rnum(v.max())}" + (if (c.unit.isEmpty()) "" else " ${c.unit}"))
                    }
                    append("\n")
                }
                is RBlock.Notes -> b.items.forEach { (t, s) -> append(mark(t) + " " + s.replace("\n", "\n  ") + "\n") }
                is RBlock.Text -> append(b.text + "\n")
                is RBlock.Pre -> append(b.text + "\n")
                is RBlock.Pairs -> {
                    val w = b.items.maxOf { it.first.length }
                    b.items.forEach { (k, v) -> append("$k:".padEnd(w + 2) + v.text + "\n") }
                }
                is RBlock.Image -> append("[Изображение${b.caption?.let { ": $it" } ?: ""}]\n")
            }
        }
    }

    fun mark(t: RTone) = when (t) { RTone.GOOD -> "✓"; RTone.WARN -> "!"; RTone.BAD -> "✗"; else -> "•" }

    fun table(cols: List<String>, rows: List<List<RCell>>): String {
        val titles = cols.map { it.removePrefix(">") }
        val right = cols.map { it.startsWith(">") }
        val w = titles.map { it.length }.toMutableList()
        rows.forEach { r -> r.forEachIndexed { i, c -> if (i < w.size) w[i] = max(w[i], min(c.text.length, 60)) } }
        fun line(cells: List<String>) = cells.mapIndexed { i, s ->
            when {
                right.getOrElse(i) { false } -> s.padStart(w[i])
                i == cells.size - 1 -> s
                else -> s.padEnd(w[i])
            }
        }.joinToString("  ").trimEnd() + "\n"
        return line(titles) + w.joinToString("  ") { "─".repeat(it) } + "\n" +
            rows.joinToString("") { r -> line(r.map { it.text.replace("\n", " ") }) }
    }
}

// MARK: HTML

object ReportHtml {
    fun esc(s: String) = s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;")

    fun render(title: String, date: String, version: String, r: Report): String {
        val b = StringBuilder()
        if (r.isEmpty) b.append("<p class=\"empty\">Нет данных: сначала запустите проверку.</p>")
        var pending = "" // заголовок держим на одной странице со следующим блоком
        for (block in r.blocks) {
            if (block is RBlock.Heading) {
                b.append(pending)
                pending = "<h2>${esc(block.title)}</h2>" + (block.caption?.let { "<p class=\"cap\">${esc(it)}</p>" } ?: "")
                continue
            }
            val wrap = pending.isNotEmpty()
            if (wrap) { b.append("<div class=\"keep\">").append(pending); pending = "" }
            when (block) {
                is RBlock.Metrics -> b.append("<div class=\"tiles\">" + block.items.joinToString("") { x ->
                    "<div class=\"tile\"><div class=\"tl\">${esc(x.label)}</div><div class=\"tv ${x.tone.css}\">${esc(x.value)}</div>" +
                        (x.note?.let { "<div class=\"tn\">${esc(it)}</div>" } ?: "") + "</div>"
                } + "</div>")
                is RBlock.Table -> {
                    val right = block.cols.map { it.startsWith(">") }
                    b.append("<table><thead><tr>" + block.cols.mapIndexed { i, c ->
                        "<th${if (right[i]) " class=\"r\"" else ""}>${esc(c.removePrefix(">"))}</th>"
                    }.joinToString("") + "</tr></thead><tbody>")
                    for (row in block.rows) {
                        b.append("<tr>" + row.mapIndexed { i, c ->
                            val cls = mutableListOf<String>()
                            if (right.getOrElse(i) { false }) cls += "r"
                            if (c.tone != RTone.PLAIN) cls += c.tone.css
                            if (c.mono) cls += if (c.text.length <= 24) "m nb" else "m"   // короткий адрес не переносим
                            if (c.text.split(Regex("\\s+")).all { it.length <= 12 }) cls += "w"   // обычные слова не рвём
                            val attr = if (cls.isEmpty()) "" else " class=\"${cls.joinToString(" ")}\""
                            val text = esc(c.text).replace("\n", "<br>")
                            val pill = c.tone == RTone.GOOD || c.tone == RTone.WARN || c.tone == RTone.BAD
                            "<td$attr>${if (pill) "<span class=\"pill\">$text</span>" else text}</td>"
                        }.joinToString("") + "</tr>")
                    }
                    b.append("</tbody></table>")
                }
                is RBlock.Chart -> b.append(chart(block.chart))
                is RBlock.Notes -> b.append("<div class=\"notes\">" + block.items.joinToString("") { (t, s) ->
                    "<div class=\"note ${t.css}\"><span class=\"ic\">${icon(t)}</span><span>${noteText(s)}</span></div>"
                } + "</div>")
                is RBlock.Text -> b.append("<p>${esc(block.text).replace("\n", "<br>")}</p>")
                is RBlock.Pre -> b.append("<pre>${esc(block.text)}</pre>")
                is RBlock.Pairs -> b.append("<dl>" + block.items.joinToString("") { (k, v) ->
                    "<dt>${esc(k)}</dt><dd class=\"${v.tone.css}${if (v.mono) " m" else ""}\">${esc(v.text)}</dd>"
                } + "</dl>")
                is RBlock.Image -> b.append("<figure class=\"img\"><img alt=\"\" src=\"data:image/png;base64,${Base64.encodeToString(block.png, Base64.NO_WRAP)}\">" +
                    (block.caption?.let { "<p class=\"cap\">${esc(it)}</p>" } ?: "") + "</figure>")
                is RBlock.Heading -> {}
            }
            if (wrap) b.append("</div>")
        }
        b.append(pending)
        return "<!DOCTYPE html><html lang=\"ru\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">" +
            "<title>${esc(title)} — SysAdmin Tool</title><style>$CSS</style></head><body><main>" +
            "<header><div class=\"brand\"><span class=\"logo\">⌘</span>SysAdmin Tool</div><h1>${esc(title)}</h1>" +
            (if (r.subtitle.isEmpty()) "" else "<div class=\"sub\">${esc(r.subtitle)}</div>") +
            "<div class=\"date\">${esc(date)}</div></header>$b<footer>SysAdmin Tool ${esc(version)} · ${esc(date)}</footer></main></body></html>"
    }

    /** Первая строка — заголовок, остальные — пояснение мелким шрифтом. */
    fun noteText(s: String): String {
        val i = s.indexOf('\n')
        if (i < 0) return esc(s)
        return "<b>${esc(s.substring(0, i))}</b><small>${esc(s.substring(i + 1)).replace("\n", "<br>")}</small>"
    }

    fun icon(t: RTone) = when (t) { RTone.GOOD -> "✓"; RTone.WARN -> "!"; RTone.BAD -> "✕"; else -> "i" }

    fun color(t: RTone) = when (t) {
        RTone.ACCENT -> "#2563eb"; RTone.GOOD -> "#16a34a"; RTone.WARN -> "#d97706"
        RTone.BAD -> "#dc2626"; RTone.MUTED -> "#94a3b8"; RTone.PLAIN -> "#7c3aed"
    }

    private fun niceStep(range: Double): Double {
        if (range <= 0) return 1.0
        val raw = range / 4
        val mag = 10.0.pow(floor(log10(raw)))
        val f = raw / mag
        return (if (f <= 1) 1.0 else if (f <= 2) 2.0 else if (f <= 2.5) 2.5 else if (f <= 5) 5.0 else 10.0) * mag
    }

    private fun f(v: Double) = String.format(Locale.US, "%.1f", v)

    fun chart(c: RChart): String {
        val n = c.series.maxOf { it.values.size }
        val all = c.series.flatMap { it.values.filterNotNull() }
        if (n == 0 || all.isEmpty()) return ""
        var lo = all.min(); var hi = all.max()
        if (c.zero && lo >= 0) lo = 0.0
        if (c.bars && hi <= 0) hi = 0.0
        if (hi == lo) hi = lo + 1
        val step = niceStep(hi - lo)
        lo = floor(lo / step) * step
        hi = ceil(hi / step) * step
        val W = 720.0; val H = 210.0; val pl = 46.0; val pr = 10.0; val pt = 10.0; val pb = 26.0
        val w = W - pl - pr; val h = H - pt - pb
        fun x(i: Double) = if (c.bars) pl + (i + 0.5) * w / n else pl + (if (n > 1) i * w / (n - 1) else w / 2)
        fun y(v: Double) = pt + h - (v - lo) / (hi - lo) * h
        val slot = if (c.bars) w / n else if (n > 1) w / (n - 1) else w
        val s = StringBuilder("<svg viewBox=\"0 0 ${W.toInt()} ${H.toInt()}\" role=\"img\">")
        var v = lo
        while (v <= hi + step / 2) {
            val yy = y(v)
            s.append("<line x1=\"${f(pl)}\" x2=\"${f(W - pr)}\" y1=\"${f(yy)}\" y2=\"${f(yy)}\" class=\"grid\"/>")
            s.append("<text x=\"${f(pl - 6)}\" y=\"${f(yy + 3.5)}\" class=\"ya\">${rnum(v)}</text>")
            v += step
        }
        for (band in c.bands) {
            val x0 = max(pl, x(band.first.toDouble()) - slot / 2); val x1 = min(W - pr, x(band.last.toDouble()) + slot / 2)
            s.append("<rect x=\"${f(x0)}\" y=\"${f(pt)}\" width=\"${f(max(2.0, x1 - x0))}\" height=\"${f(h)}\" class=\"band\"/>")
        }
        for (m in c.marks) s.append("<line x1=\"${f(x(m.toDouble()))}\" x2=\"${f(x(m.toDouble()))}\" y1=\"${f(pt)}\" y2=\"${f(pt + h)}\" class=\"mark\"/>")
        val k = c.series.size.toDouble()
        c.series.forEachIndexed { si, sr ->
            val col = color(sr.tone)
            if (c.bars) {
                val bw = slot * 0.72 / k
                sr.values.forEachIndexed { i, value ->
                    if (value == null) return@forEachIndexed
                    val x0 = x(i.toDouble()) - slot * 0.36 + si * bw
                    val base = y(max(lo, min(0.0, hi))); val top = y(value)
                    s.append("<rect x=\"${f(x0)}\" y=\"${f(min(base, top))}\" width=\"${f(max(1.0, bw - 1))}\" height=\"${f(max(1.0, abs(base - top)))}\" rx=\"2\" fill=\"$col\"><title>${esc(c.xLabels.getOrElse(i) { "${i + 1}" })}: ${rnum(value)} ${esc(c.unit)}</title></rect>")
                }
            } else {
                val seg = mutableListOf<Pair<Double, Double>>()
                fun flush() {
                    if (seg.size > 1) s.append("<polyline points=\"${seg.joinToString(" ") { "${f(it.first)},${f(it.second)}" }}\" fill=\"none\" stroke=\"$col\" stroke-width=\"1.8\" stroke-linejoin=\"round\"/>")
                    else if (seg.size == 1) s.append("<circle cx=\"${f(seg[0].first)}\" cy=\"${f(seg[0].second)}\" r=\"2.5\" fill=\"$col\"/>")
                    seg.clear()
                }
                sr.values.forEachIndexed { i, value -> if (value != null) seg += x(i.toDouble()) to y(value) else flush() }
                flush()
                if (n <= 40) sr.values.forEachIndexed { i, value ->
                    if (value != null) s.append("<circle cx=\"${f(x(i.toDouble()))}\" cy=\"${f(y(value))}\" r=\"2.6\" fill=\"$col\"><title>${esc(c.xLabels.getOrElse(i) { "${i + 1}" })}: ${rnum(value)} ${esc(c.unit)}</title></circle>")
                }
            }
        }
        if (c.xLabels.isNotEmpty()) {
            val showAll = n <= (if (c.bars) 16 else 12)
            val idx = if (showAll) (0 until n).toList() else (0..5).map { (it * (n - 1) / 5.0).roundToInt() }.distinct()
            for (i in idx) {
                if (i >= c.xLabels.size) continue
                val anchor = if (c.bars) "middle" else if (i == 0) "start" else if (i == n - 1) "end" else "middle"
                s.append("<text x=\"${f(x(i.toDouble()))}\" y=\"${f(H - 8)}\" class=\"xa\" text-anchor=\"$anchor\">${esc(c.xLabels[i])}</text>")
            }
        }
        s.append("</svg>")
        var legend = ""
        if (c.series.size > 1 || c.series.first().name.isNotEmpty()) {
            legend = "<div class=\"legend\">" + c.series.joinToString("") { "<span><i style=\"background:${color(it.tone)}\"></i>${esc(it.name)}</span>" }
            if (c.bands.isNotEmpty()) legend += "<span><i class=\"lb\"></i>эпизоды помех</span>"
            if (c.marks.isNotEmpty()) legend += "<span><i class=\"lm\"></i>потери</span>"
            legend += "</div>"
        }
        return "<figure class=\"chart\"><figcaption>${esc(c.title)}${if (c.unit.isEmpty()) "" else "<span>, ${esc(c.unit)}</span>"}</figcaption>$legend$s" +
            (c.caption?.let { "<p class=\"cap\">${esc(it)}</p>" } ?: "") + "</figure>"
    }

    const val CSS = """
:root{--fg:#0f172a;--mut:#64748b;--line:#e2e8f0;--bg:#f8fafc;--card:#fff;--soft:#f1f5f9;--acc:#2563eb}
@media screen and (prefers-color-scheme:dark){:root{--fg:#e2e8f0;--mut:#94a3b8;--line:#334155;--bg:#0b1220;--card:#111a2e;--soft:#16213a}}
*{box-sizing:border-box}html{-webkit-print-color-adjust:exact;print-color-adjust:exact}
body{margin:0;background:var(--bg);color:var(--fg);font:13px/1.45 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,"Helvetica Neue",Arial,sans-serif}
main{max-width:880px;margin:0 auto;padding:28px 28px 20px}
header{background:linear-gradient(135deg,#1d4ed8,#2563eb 55%,#0ea5e9);color:#fff;border-radius:14px;padding:18px 22px 16px;margin-bottom:18px}
.brand{font-size:11px;letter-spacing:.08em;text-transform:uppercase;opacity:.85;display:flex;align-items:center;gap:7px}
.logo{display:inline-grid;place-items:center;width:18px;height:18px;border-radius:5px;background:rgba(255,255,255,.22);font-size:11px}
h1{margin:6px 0 2px;font-size:24px;line-height:1.2}.sub{font-size:14px;opacity:.95;word-break:break-word}.date{font-size:12px;opacity:.8;margin-top:6px}
h2{font-size:15px;margin:22px 0 8px;padding-bottom:5px;border-bottom:2px solid var(--line)}
.cap{color:var(--mut);font-size:12px;margin:-2px 0 8px}
.tiles{display:grid;grid-template-columns:repeat(auto-fill,minmax(150px,1fr));gap:8px;margin:10px 0}
.tile{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:9px 12px;break-inside:avoid}
.tl{font-size:10.5px;text-transform:uppercase;letter-spacing:.04em;color:var(--mut)}
.tv{font-size:18px;font-weight:650;margin-top:2px;word-break:break-word}.tn{font-size:11px;color:var(--mut)}
.good{color:#16a34a}.warn{color:#d97706}.bad{color:#dc2626}.accent{color:var(--acc)}.muted{color:var(--mut)}
table{width:100%;border-collapse:separate;border-spacing:0;background:var(--card);border:1px solid var(--line);border-radius:10px;overflow:hidden;margin:8px 0 12px;font-size:12px}
thead{display:table-header-group}th{background:var(--soft);text-align:left;font-weight:600;color:var(--mut);font-size:11px;text-transform:uppercase;letter-spacing:.03em;padding:7px 9px;border-bottom:1px solid var(--line)}
td{padding:6px 9px;border-bottom:1px solid var(--line);vertical-align:top;word-break:break-word}tr:last-child td{border-bottom:0}
tbody tr:nth-child(even) td{background:var(--soft)}tr{break-inside:avoid;page-break-inside:avoid}
.r{text-align:right;font-variant-numeric:tabular-nums;white-space:nowrap}.nb{white-space:nowrap}.w{word-break:normal}.m{font-family:ui-monospace,Menlo,Consolas,monospace;font-size:11.5px}
td.good .pill,td.warn .pill,td.bad .pill{display:inline-block;padding:1px 8px;border-radius:999px;font-weight:600;font-size:11px}
td.good .pill{background:#dcfce7}td.warn .pill{background:#fef3c7}td.bad .pill{background:#fee2e2}
@media screen and (prefers-color-scheme:dark){td.good .pill{background:#14532d}td.warn .pill{background:#713f12}td.bad .pill{background:#7f1d1d}.good,td.good{color:#4ade80}.bad,td.bad{color:#f87171}.warn,td.warn{color:#fbbf24}}
.chart{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:10px 12px 6px;margin:10px 0;break-inside:avoid;page-break-inside:avoid}
figure{margin-left:0;margin-right:0}figcaption{font-weight:600;font-size:12.5px}figcaption span{font-weight:400;color:var(--mut)}
svg{width:100%;height:auto;display:block;margin-top:4px;overflow:visible}
.grid{stroke:var(--line);stroke-width:1}.ya,.xa{fill:var(--mut);font-size:10px}.ya{text-anchor:end}
.band{fill:#f59e0b;opacity:.2}.mark{stroke:#dc2626;stroke-width:1.4;opacity:.75}
.legend{display:flex;flex-wrap:wrap;gap:12px;font-size:11px;color:var(--mut);margin-top:3px}.legend i{display:inline-block;width:10px;height:10px;border-radius:3px;margin-right:5px;vertical-align:-1px}
.legend .lb{background:#f59e0b;opacity:.45}.legend .lm{background:#dc2626;width:3px}
.notes{display:grid;gap:6px;margin:8px 0}
.note{display:flex;gap:9px;align-items:flex-start;background:var(--card);border:1px solid var(--line);border-left:4px solid var(--mut);border-radius:8px;padding:8px 11px;break-inside:avoid}
.note .ic{flex:none;display:inline-grid;place-items:center;width:18px;height:18px;border-radius:50%;color:#fff;background:var(--mut);font-size:11px;font-weight:700}
.note.good{border-left-color:#16a34a;color:inherit}.note.good .ic{background:#16a34a}.note.warn{border-left-color:#d97706;color:inherit}.note.warn .ic{background:#d97706}
.note.bad{border-left-color:#dc2626;color:inherit}.note.bad .ic{background:#dc2626}.note.accent{border-left-color:#2563eb;color:inherit}.note.accent .ic{background:#2563eb}
.note small{display:block;color:var(--mut);font-size:11.5px;margin-top:2px;white-space:pre-wrap}
.img{margin:10px 0;break-inside:avoid}.img img{width:100%;border-radius:10px;border:1px solid var(--line);display:block}
pre{background:var(--soft);border:1px solid var(--line);border-radius:10px;padding:10px 12px;font:11px/1.45 ui-monospace,Menlo,Consolas,monospace;white-space:pre-wrap;word-break:break-all}
dl{display:grid;grid-template-columns:max-content 1fr;gap:5px 16px;background:var(--card);border:1px solid var(--line);border-radius:10px;padding:10px 14px;margin:8px 0}
dt{color:var(--mut)}dd{margin:0;font-weight:500;word-break:break-word}
p{margin:6px 0}.empty{color:var(--mut);font-size:15px;text-align:center;padding:40px 0}
footer{margin-top:22px;padding-top:8px;border-top:1px solid var(--line);color:var(--mut);font-size:11px;text-align:center}
.keep{break-inside:avoid;page-break-inside:avoid}
@page{size:A4;margin:12mm 11mm}
@media print{body{background:#fff}main{max-width:none;padding:0 3px}}
@media (max-width:600px){main{padding:14px}.tiles{grid-template-columns:repeat(2,1fr)}table{font-size:11px}td,th{padding:5px 6px}}
"""
}
