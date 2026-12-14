package local.sysadmintool.core

import android.content.Context
import android.content.Intent
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.pdf.PdfDocument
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

// Текстовые отчёты инструментов для экспорта (поделиться, TXT, PDF).
// Пустая строка — отчёта пока нет.

private fun ms(v: Double?) = v?.let { "${it.fmt()} мс" } ?: "—"

fun PingState.report(): String {
    if (samples.isEmpty()) return ""
    val v = values
    val loss = (samples.size - received) * 100.0 / samples.size
    return "Ping $host\nОтправлено ${samples.size}, получено $received, потери ${loss.fmt()}%\n" +
        "Задержка: мин ${ms(v.minOrNull())}, средн ${ms(v.takeIf { it.isNotEmpty() }?.average())}, макс ${ms(v.maxOrNull())}\n\n$output"
}

fun TraceState.report(): String {
    if (hops.isEmpty()) return ""
    return "Traceroute $host\n$status\n\n" + hops.joinToString("\n") { h ->
        "${h.ttl.toString().padStart(2)}  ${(h.ip ?: "*").padEnd(16)} ${ms(h.ms).padEnd(10)} ${h.name.orEmpty()}"
    } + "\n"
}

fun WhoisState.report() = if (output.isBlank()) "" else "Whois $query\n\n$output"

fun MtrState.report(): String {
    if (hops.isEmpty()) return ""
    return "MTR $host\n$status\n\n № Узел                              Потери  Отпр  Посл    Сред    Лучш    Худш\n" +
        hops.joinToString("\n") { h ->
            "${h.ttl.toString().padStart(2)} ${(h.name ?: h.ip ?: "???").take(34).padEnd(34)} ${(h.loss.fmt(1) + "%").padStart(6)} ${h.sent.toString().padStart(5)}" +
                listOf(h.last, h.avg, h.best, h.worst).joinToString("") { (it?.fmt(1) ?: "—").padStart(8) }
        } + "\n"
}

fun PortScanState.report(): String {
    if (total == 0) return ""
    return "Сканирование портов $host\n$status\n\n" + open.sortedBy { it.port }.joinToString("\n") {
        "${it.port.toString().padEnd(7)}открыт  ${(it.ms.toString() + " мс").padEnd(9)}${local.sysadmintool.tools.Ports.common[it.port].orEmpty()}"
    } + "\n"
}

fun DnsState.report(): String {
    val r = result
    if (r == null && compare.isEmpty()) return ""
    return buildString {
        append("DNS: $name $type\n")
        r?.let {
            append("Сервер ${it.server}, статус ${it.status}, ${it.timeMs} мс\n\n")
            it.records.forEach { x -> append("${x.name.padEnd(32)} ${x.ttl.toString().padEnd(7)} ${x.type.padEnd(7)} ${x.data}\n") }
        }
        if (compare.isNotEmpty()) {
            append("\nСравнение резолверов:\n")
            compare.forEach { c -> append("${c.label.padEnd(18)} ${c.ip.padEnd(16)} ${(c.ms?.let { "$it мс" } ?: "—").padEnd(8)} ${c.answer}\n") }
        }
    }
}

fun HttpState.report(): String {
    val r = result ?: return error?.let { "HTTP $method $url\n\nОшибка: $it\n" } ?: ""
    val f = SimpleDateFormat("d MMM yyyy", Locale("ru"))
    return buildString {
        append("HTTP $method $url\n\nОтвет: ${r.code} ${r.message}\nИтоговый URL: ${r.finalUrl}\n")
        r.ip?.let { append("Адрес сервера: $it\n") }
        r.tlsVersion?.let { append("TLS: $it${r.cipher?.let { c -> ", $c" } ?: ""}\n") }
        append("Размер: ${r.bytes} байт\n")
        if (r.redirects.isNotEmpty()) append("\nПеренаправления:\n" + r.redirects.joinToString("\n") { "  → $it" } + "\n")
        append("\nТайминги: DNS ${ms(r.dnsMs)}, соединение ${ms(r.connectMs)}, TLS ${ms(r.tlsMs)}, первый байт ${ms(r.ttfbMs)}, всего ${ms(r.totalMs)}\n")
        if (r.certs.isNotEmpty()) {
            append("\nСертификаты:\n")
            r.certs.forEach { c -> append("  ${c.subject} — выдан ${c.issuer}, до ${f.format(c.notAfter)}\n") }
        }
        if (r.headers.isNotEmpty()) append("\nЗаголовки:\n" + r.headers.joinToString("\n") { "  ${it.first}: ${it.second}" } + "\n")
    }
}

fun MailState.report(): String {
    if (checks.isEmpty()) return ""
    return buildString {
        append("Проверка почты: $domain\n$status\n")
        checks.groupBy { it.section }.forEach { (sec, list) ->
            append("\n${sec.title}\n")
            list.forEach { c ->
                append("  [${c.level.word}] ${c.title}\n")
                if (c.detail.isNotEmpty()) append("      ${c.detail.replace("\n", "\n      ")}\n")
            }
        }
    }
}

fun OverviewState.report(): String {
    val a = active ?: return ""
    return buildString {
        append("Обзор сети\n\nПодключение: ${a.transport}${a.iface?.let { " ($it)" } ?: ""}\n")
        a.ipv4?.let { append("IPv4: ${it.address}/${it.prefix}\n") }
        append("Шлюз: ${a.gateway ?: "—"}\nDNS: ${a.dns.joinToString().ifEmpty { "—" }}\n")
        a.domains?.let { append("Домены поиска: $it\n") }
        append("Внешний IPv4: $public4\nВнешний IPv6: $public6\n\nИнтерфейсы:\n")
        ifaces.forEach { i ->
            append("  ${i.name}: ${if (i.isUp) "включён" else "выключен"}${i.mac?.let { ", MAC $it" } ?: ""}\n")
            i.ipv4.forEach { append("    IPv4 ${it.address}/${it.prefix}\n") }
            i.ipv6.forEach { append("    IPv6 $it\n") }
        }
    }
}

fun WifiState.report(): String {
    if (!connected && networks.isEmpty()) return ""
    return buildString {
        append("Wi-Fi\n\n")
        if (connected) append("Подключение: ${ssid ?: "(имя скрыто)"}, $rssi дБм, $freq МГц, $linkSpeed Мбит/с\n")
        if (networks.isNotEmpty()) {
            append("\nСети вокруг (${networks.size}):\n")
            networks.sortedByDescending { it.rssi }.forEach { n ->
                append("  ${n.ssid.ifEmpty { "(скрытая)" }.take(26).padEnd(26)} ${"${n.rssi} дБм".padEnd(9)} ${"кан. ${n.channel}".padEnd(9)} ${n.band.padEnd(8)} ${"${n.widthMhz} МГц".padEnd(8)} ${n.security}\n")
            }
        }
    }
}

fun WolState.report(): String = if (devices.isEmpty()) "" else
    "Wake-on-LAN: сохранённые устройства\n\n" + devices.joinToString("\n") { "${it.name.padEnd(24)} ${it.mac.padEnd(18)} ${it.target}:${it.port}" } + "\n"

object ReportExport {
    fun document(title: String, body: String): String {
        val d = SimpleDateFormat("d MMMM yyyy, HH:mm", Locale("ru")).format(Date())
        return "SysAdmin Tool — $title\n$d\n${"─".repeat(48)}\n\n${body.trim()}\n"
    }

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

    /** PDF A4: моноширинный текст 8 pt с переносом длинных строк и разбивкой на страницы. */
    fun writePdf(ctx: Context, uri: Uri, text: String) = write(ctx) {
        val doc = PdfDocument()
        val paint = Paint().apply { typeface = Typeface.MONOSPACE; textSize = 8f; isAntiAlias = true; color = android.graphics.Color.BLACK }
        val w = 595; val h = 842; val margin = 36f; val lineH = 10.5f
        val maxChars = ((w - 2 * margin) / paint.measureText("M")).toInt()
        val lines = text.lines().flatMap { l -> if (l.isEmpty()) listOf("") else l.chunked(maxChars) }
        val perPage = ((h - 2 * margin) / lineH).toInt()
        lines.chunked(perPage).forEachIndexed { n, chunk ->
            val page = doc.startPage(PdfDocument.PageInfo.Builder(w, h, n + 1).create())
            chunk.forEachIndexed { i, l -> page.canvas.drawText(l, margin, margin + (i + 1) * lineH, paint) }
            doc.finishPage(page)
        }
        ctx.contentResolver.openOutputStream(uri)?.use { doc.writeTo(it) }
        doc.close()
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
