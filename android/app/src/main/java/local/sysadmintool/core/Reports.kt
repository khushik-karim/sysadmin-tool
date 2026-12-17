package local.sysadmintool.core

import android.content.Context
import android.content.Intent
import android.print.PrintAttributes
import android.print.PrintManager
import android.webkit.WebView
import android.webkit.WebViewClient
import android.net.Uri
import android.widget.Toast
import local.sysadmintool.tools.DnsState
import local.sysadmintool.tools.HttpState
import local.sysadmintool.tools.MailState
import local.sysadmintool.tools.MtrState
import local.sysadmintool.tools.OverviewState
import local.sysadmintool.tools.PingState
import local.sysadmintool.tools.PortScanState
import local.sysadmintool.tools.TraceState
import local.sysadmintool.tools.WhoisState
import local.sysadmintool.tools.WifiState
import local.sysadmintool.tools.WolState
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

// Отчёты инструментов для экспорта: итоги, таблицы, графики и выводы.
// Пустой отчёт — инструмент ещё не запускали.


fun PingState.report(): Report {
    if (samples.isEmpty()) return Report.EMPTY
    val v = values
    val loss = (samples.size - received) * 100.0 / samples.size
    val avg = v.takeIf { it.isNotEmpty() }?.average()
    val jitter = if (v.size > 1) v.zipWithNext { a, b -> kotlin.math.abs(b - a) }.average() else null
    val r = Report("Узел $host")
    r.metrics(RMetric("Отправлено", "${samples.size}"), RMetric("Получено", "$received"), RMetric("Потери", "${loss.fmt()} %", lossTone(loss)),
        RMetric("Средняя задержка", msText(avg), latencyTone(avg), "мин ${msText(v.minOrNull())} · макс ${msText(v.maxOrNull())}"),
        RMetric("Джиттер", msText(jitter), if ((jitter ?: 0.0) > 30) RTone.WARN else RTone.PLAIN))
    r.chart(RChart("Задержка по запросам", "мс", listOf(RSeries("", samples.toList())), samples.indices.map { "#${it + 1}" },
        marks = samples.indices.filter { samples[it] == null }, caption = if (samples.any { it == null }) "Красные линии — потерянные пакеты." else null))
    r.notes(buildList {
        when {
            received == 0 -> add(RTone.BAD to "Узел не ответил ни на один запрос.")
            loss >= 5 -> add(RTone.BAD to "Высокие потери — соединение нестабильно.")
            loss > 0 -> add(RTone.WARN to "Были единичные потери пакетов.")
            else -> add(RTone.GOOD to "Все пакеты дошли.")
        }
        if ((jitter ?: 0.0) > 30) add(RTone.WARN to "Большой разброс задержки — возможны проблемы со звонками и играми.")
    })
    r.heading("Вывод команды")
    r.pre(output)
    return r
}

fun TraceState.report(): Report {
    if (hops.isEmpty()) return Report.EMPTY
    val r = Report("До $host")
    val last = hops.lastOrNull()?.ms
    r.metrics(RMetric("Хопов", "${hops.size}"), RMetric("Задержка до цели", msText(last), latencyTone(last)))
    r.text(status)
    r.chart(RChart("Задержка по хопам", "мс", listOf(RSeries("", hops.map { it.ms })), hops.map { "${it.ttl}" }, bars = true))
    r.table(listOf("№", "Узел", "Имя", ">Задержка"), hops.map { h ->
        listOf(cell("${h.ttl}"), cell(h.ip ?: "*", if (h.ip == null) RTone.MUTED else RTone.PLAIN, true), cell(h.name.orEmpty()), cell(msText(h.ms), latencyTone(h.ms)))
    })
    return r
}

fun WhoisState.report(): Report {
    if (output.isBlank()) return Report.EMPTY
    val r = Report("Запрос: $query")
    val keys = setOf("domain name", "registrar", "creation date", "registry expiry date", "expiry date", "paid-till",
        "name server", "nserver", "org", "orgname", "netname", "country", "cidr", "inetnum", "origin")
    val seen = mutableSetOf<String>()
    val pairs = output.lines().mapNotNull { line ->
        val c = line.indexOf(':'); if (c <= 0) return@mapNotNull null
        val k = line.substring(0, c).trim(); val v = line.substring(c + 1).trim()
        if (v.isEmpty() || k.lowercase() !in keys || !seen.add(k.lowercase() + v)) null else k to cell(v)
    }.take(16)
    if (pairs.isNotEmpty()) { r.heading("Главное"); r.pairs(pairs) }
    r.heading("Полный ответ")
    r.pre(output)
    return r
}

fun MtrState.report(): Report {
    if (hops.isEmpty()) return Report.EMPTY
    val r = Report("До $host")
    val last = hops.last()
    val worst = hops.maxByOrNull { it.loss }
    r.metrics(RMetric("Хопов", "${hops.size}"), RMetric("Задержка до цели", msText(last.avg), latencyTone(last.avg)),
        RMetric("Потери у цели", "${last.loss.fmt(1)} %", lossTone(last.loss)),
        RMetric("Худший участок", worst?.let { "${it.loss.fmt(0)} %" } ?: "—", lossTone(worst?.loss ?: 0.0), worst?.let { "хоп ${it.ttl}" }))
    r.text(status)
    r.chart(RChart("Задержка по хопам", "мс", listOf(RSeries("Средняя", hops.map { it.avg }), RSeries("Худшая", hops.map { it.worst }, RTone.WARN)),
        hops.map { "${it.ttl}" }, bars = true))
    if (hops.any { it.loss > 0 }) r.chart(RChart("Потери по хопам", "%", listOf(RSeries("", hops.map { it.loss }, RTone.BAD)), hops.map { "${it.ttl}" }, bars = true,
        caption = "Потери только на промежуточном узле при нормальной цели обычно не страшны: роутеры отвечают на ping с низким приоритетом."))
    fun f(v: Double?) = cell(v?.fmt(1) ?: "—")
    r.table(listOf("№", "Узел", ">Потери", ">Отпр", ">Посл", ">Сред", ">Лучш", ">Худш", ">Ст.откл"), hops.map { h ->
        listOf(cell("${h.ttl}"), cell((h.ip ?: "???") + (h.name?.let { "\n$it" } ?: ""), if (h.ip == null) RTone.MUTED else RTone.PLAIN, true),
            cell("${h.loss.fmt(1)} %", if (h.loss > 0) lossTone(h.loss) else RTone.PLAIN), cell("${h.sent}"), f(h.last),
            cell(h.avg?.fmt(1) ?: "—", latencyTone(h.avg)), f(h.best), f(h.worst), f(h.stdev))
    })
    return r
}

fun PortScanState.report(): Report {
    if (total == 0) return Report.EMPTY
    val r = Report("Узел $host")
    r.metrics(RMetric("Проверено", "$done из $total"), RMetric("Открыто", "${open.size}", if (open.isNotEmpty()) RTone.ACCENT else RTone.MUTED))
    r.text(status)
    r.table(listOf("Порт", "Состояние", ">Отклик", "Служба"), open.sortedBy { it.port }.map {
        listOf(cell("${it.port}", mono = true), cell("открыт", RTone.GOOD), cell("${it.ms} мс"), cell(local.sysadmintool.tools.Ports.common[it.port].orEmpty()))
    })
    return r
}

fun DnsState.report(): Report {
    val res = result
    if (res == null && compare.isEmpty()) return Report.EMPTY
    val r = Report("$name · $type")
    res?.let {
        r.metrics(RMetric("Статус", it.status, if (it.status == "NOERROR") RTone.GOOD else RTone.BAD), RMetric("Время ответа", "${it.timeMs} мс", latencyTone(it.timeMs.toDouble())),
            RMetric("Записей", "${it.records.size}"), RMetric("Сервер", it.server))
        if (it.records.isNotEmpty()) {
            r.heading("Записи")
            r.table(listOf("Имя", ">TTL", "Тип", "Значение"), it.records.map { x -> listOf(cell(x.name, mono = true), cell("${x.ttl}"), cell(x.type, RTone.ACCENT), cell(x.data, mono = true)) })
        }
    }
    if (compare.isNotEmpty()) {
        r.heading("Сравнение резолверов")
        r.chart(RChart("Время ответа", "мс", listOf(RSeries("", compare.map { it.ms?.toDouble() })), compare.map { it.label }, bars = true))
        r.table(listOf("Резолвер", "Адрес", ">Время", "Ответ"), compare.map { c ->
            listOf(cell(c.label), cell(c.ip, mono = true), cell(c.ms?.let { "$it мс" } ?: "—", latencyTone(c.ms?.toDouble())), cell(c.answer, mono = true))
        })
    }
    return r
}

fun HttpState.report(): Report {
    val res = result
    if (res == null) {
        val e = error ?: return Report.EMPTY
        return Report("$method $url").apply { notes(listOf(RTone.BAD to "Ошибка: $e")) }
    }
    val f = SimpleDateFormat("d MMM yyyy", Locale("ru"))
    val r = Report("$method $url")
    r.metrics(listOfNotNull(
        RMetric("Ответ", "${res.code} ${res.message}", if (res.code < 300) RTone.GOOD else if (res.code < 400) RTone.ACCENT else RTone.BAD),
        RMetric("Время", "${res.totalMs.fmt(0)} мс", if (res.totalMs < 500) RTone.GOOD else if (res.totalMs < 1500) RTone.WARN else RTone.BAD),
        RMetric("Размер", "${res.bytes} байт"),
        res.tlsVersion?.let { RMetric("TLS", it, note = res.cipher) },
    ))
    r.pairs(listOfNotNull("Итоговый URL" to cell(res.finalUrl, mono = true), res.ip?.let { "Адрес сервера" to cell(it, mono = true) }))
    val t = listOfNotNull("DNS" to res.dnsMs, "Соединение" to res.connectMs, res.tlsMs?.let { "TLS" to it }, "Первый байт" to res.ttfbMs, "Всего" to res.totalMs)
    r.heading("Тайминги")
    r.chart(RChart("Этапы запроса", "мс", listOf(RSeries("", t.map { it.second })), t.map { it.first }, bars = true))
    r.table(listOf("Этап", ">Время"), t.map { listOf(cell(it.first), cell(msText(it.second))) })
    if (res.redirects.isNotEmpty()) {
        r.heading("Перенаправления")
        r.table(listOf("№", "Адрес"), res.redirects.mapIndexed { i, u -> listOf(cell("${i + 1}"), cell(u, mono = true)) })
    }
    if (res.certs.isNotEmpty()) {
        r.heading("Цепочка сертификатов")
        r.table(listOf("Кому выдан", "Кем выдан", "Действует до", ">Осталось"), res.certs.map { c ->
            val d = ((c.notAfter.time - System.currentTimeMillis()) / 86_400_000L).toInt()
            listOf(cell(c.subject), cell(c.issuer), cell(f.format(c.notAfter)), cell("$d дн.", if (d < 0) RTone.BAD else if (d < 14) RTone.WARN else RTone.GOOD))
        })
    }
    if (res.headers.isNotEmpty()) {
        r.heading("Заголовки ответа")
        r.table(listOf("Заголовок", "Значение"), res.headers.map { listOf(cell(it.first, RTone.ACCENT, true), cell(it.second, mono = true)) })
    }
    return r
}

fun MailState.report(): Report {
    if (checks.isEmpty()) return Report.EMPTY
    val r = Report("Домен $domain")
    fun tone(l: local.sysadmintool.tools.Level) = when (l) {
        local.sysadmintool.tools.Level.OK -> RTone.GOOD; local.sysadmintool.tools.Level.INFO -> RTone.ACCENT
        local.sysadmintool.tools.Level.WARN -> RTone.WARN; local.sysadmintool.tools.Level.FAIL -> RTone.BAD
    }
    val fails = checks.count { it.level == local.sysadmintool.tools.Level.FAIL }
    val warns = checks.count { it.level == local.sysadmintool.tools.Level.WARN }
    r.metrics(RMetric("Проверок", "${checks.size}"), RMetric("В порядке", "${checks.count { it.level == local.sysadmintool.tools.Level.OK }}", RTone.GOOD),
        RMetric("Предупреждений", "$warns", if (warns > 0) RTone.WARN else RTone.MUTED), RMetric("Ошибок", "$fails", if (fails > 0) RTone.BAD else RTone.MUTED))
    r.text(status)
    checks.groupBy { it.section }.forEach { (sec, list) ->
        r.heading(sec.title, sec.hint)
        r.notes(list.map { tone(it.level) to (it.title + if (it.detail.isNotEmpty()) "\n" + it.detail else "") })
    }
    return r
}

fun OverviewState.report(): Report {
    val a = active ?: return Report.EMPTY
    val r = Report("${a.transport}${a.iface?.let { " ($it)" } ?: ""}")
    r.metrics(RMetric("IPv4", a.ipv4?.let { "${it.address}/${it.prefix}" } ?: "—", RTone.ACCENT), RMetric("Шлюз", a.gateway ?: "—"),
        RMetric("Внешний IPv4", public4), RMetric("Внешний IPv6", public6))
    r.pairs(listOfNotNull("DNS-серверы" to cell(a.dns.joinToString().ifEmpty { "—" }, mono = true), a.domains?.let { "Домены поиска" to cell(it) }))
    r.heading("Интерфейсы")
    r.table(listOf("Интерфейс", "Состояние", "MAC", "IPv4", "IPv6"), ifaces.map { i ->
        listOf(cell(i.name), cell(if (i.isUp) "включён" else "выключен", if (i.isUp) RTone.GOOD else RTone.MUTED), cell(i.mac ?: "—", mono = true),
            cell(i.ipv4.joinToString("\n") { "${it.address}/${it.prefix}" }, mono = true), cell(i.ipv6.joinToString("\n"), mono = true))
    })
    return r
}

fun WifiState.report(): Report {
    if (!connected && networks.isEmpty()) return Report.EMPTY
    val r = Report(if (connected) "Сеть ${ssid ?: "(имя скрыто)"}" else "")
    if (connected) r.metrics(RMetric("Сигнал", "$rssi dBm", signalTone(rssi)), RMetric("Частота", "$freq МГц", note = "канал ${local.sysadmintool.tools.WifiUtil.channel(freq)}"),
        RMetric("Скорость", "$linkSpeed Мбит/с"))
    if (history.size > 1) r.chart(RChart("Сигнал", "dBm", listOf(RSeries("", history.map { it.toDouble() }, RTone.GOOD)), zero = false))
    if (networks.isNotEmpty()) {
        r.heading("Сети вокруг", "Найдено: ${networks.size}")
        val chans = networks.map { it.channel }.distinct().sorted()
        r.chart(RChart("Сетей на канале", "шт.", listOf(RSeries("", chans.map { ch -> networks.count { it.channel == ch }.toDouble() })), chans.map { "$it" }, bars = true))
        r.table(listOf("Сеть", "BSSID", ">Сигнал", ">Канал", "Диапазон", ">Ширина", "Защита"), networks.sortedByDescending { it.rssi }.map { n ->
            val mine = bssid != null && n.bssid.equals(bssid, true)
            listOf(cell(n.ssid.ifEmpty { "(скрытая)" } + if (mine) " ●" else "", if (mine) RTone.ACCENT else RTone.PLAIN), cell(n.bssid, mono = true),
                cell("${n.rssi} dBm", signalTone(n.rssi)), cell("${n.channel}"), cell(n.band), cell("${n.widthMhz} МГц"), cell(n.security))
        })
    }
    return r
}

fun WolState.report(): Report {
    if (devices.isEmpty()) return Report.EMPTY
    val r = Report("Сохранённые устройства")
    r.table(listOf("Имя", "MAC", "Адрес", ">Порт"), devices.map { listOf(cell(it.name), cell(it.mac, mono = true), cell(it.target, mono = true), cell("${it.port}")) })
    return r
}

object ReportExport {
    private val dateFormat get() = SimpleDateFormat("d MMMM yyyy, HH:mm", Locale("ru"))

    fun version(ctx: Context): String = try {
        ctx.packageManager.getPackageInfo(ctx.packageName, 0).versionName ?: ""
    } catch (e: Exception) { "" }

    fun text(title: String, r: Report) = ReportText.render(title, dateFormat.format(Date()), r)

    fun html(ctx: Context, title: String, r: Report) = ReportHtml.render(title, dateFormat.format(Date()), version(ctx), r)

    fun fileName(title: String, ext: String): String {
        val d = SimpleDateFormat("yyyy-MM-dd_HHmm", Locale.US).format(Date())
        return "${title.replace(Regex("[^\\p{L}\\p{N}]+"), "_").trim('_')}_$d.$ext"
    }

    fun share(ctx: Context, title: String, text: String) {
        val i = Intent(Intent.ACTION_SEND).setType("text/plain")
            .putExtra(Intent.EXTRA_SUBJECT, "SysAdmin Tool — $title")
            .putExtra(Intent.EXTRA_TEXT, text)
        ctx.startActivity(Intent.createChooser(i, "Поделиться отчётом"))
    }

    fun writeText(ctx: Context, uri: Uri, text: String) = write(ctx) {
        ctx.contentResolver.openOutputStream(uri)?.use { it.write(text.toByteArray()) }
    }

    private var printing: WebView? = null

    /** PDF через системную печать: в окне печати есть «Сохранить как PDF» и предпросмотр страниц. */
    fun print(ctx: Context, title: String, html: String) {
        val web = WebView(ctx)
        printing = web
        web.webViewClient = object : WebViewClient() {
            override fun onPageFinished(view: WebView, url: String?) {
                val pm = ctx.getSystemService(Context.PRINT_SERVICE) as PrintManager
                val name = fileName(title, "pdf").removeSuffix(".pdf")
                pm.print(name, view.createPrintDocumentAdapter(name),
                    PrintAttributes.Builder().setMediaSize(PrintAttributes.MediaSize.ISO_A4).build())
                printing = null
            }
        }
        web.loadDataWithBaseURL(null, html, "text/html", "utf-8", null)
    }

    private fun write(ctx: Context, block: () -> Unit) {
        try {
            block()
            Toast.makeText(ctx, "Отчёт сохранён", Toast.LENGTH_SHORT).show()
        } catch (e: Exception) {
            Toast.makeText(ctx, "Не удалось сохранить: ${e.message}", Toast.LENGTH_LONG).show()
        }
    }
}
