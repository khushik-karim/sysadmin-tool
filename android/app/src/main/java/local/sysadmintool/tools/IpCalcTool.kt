package local.sysadmintool.tools

import local.sysadmintool.core.RMetric
import local.sysadmintool.core.RTone
import local.sysadmintool.core.Report
import local.sysadmintool.core.cell
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import local.sysadmintool.core.IPv4
import local.sysadmintool.core.IPv4Result
import local.sysadmintool.core.IPv6
import local.sysadmintool.ui.ChoiceRow
import local.sysadmintool.ui.HostField
import local.sysadmintool.ui.KV
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.SectionCard

class IpCalcState {
    var input by mutableStateOf("192.168.1.10/24")
    var splitPrefix by mutableStateOf(26)
}

private sealed interface Parsed {
    data class V4(val r: IPv4Result) : Parsed
    data class V6(val addr: ByteArray, val prefix: Int) : Parsed
    data class Err(val msg: String) : Parsed
}

private fun parse(raw: String): Parsed {
    val s = raw.trim()
    if (s.isEmpty()) return Parsed.Err("Введите адрес, например 10.0.0.1/24 или 2001:db8::1/64")
    // Поддерживаем «IP/префикс», «IP маска» и «IP/маска»
    val parts = s.split('/', ' ').filter { it.isNotEmpty() }
    val ip = parts[0]
    val pfxRaw = parts.getOrNull(1)
    if (ip.contains(':')) {
        val b = IPv6.parse(ip) ?: return Parsed.Err("Некорректный IPv6-адрес")
        val p = pfxRaw?.toIntOrNull() ?: 64
        if (p !in 0..128) return Parsed.Err("Префикс IPv6: 0–128")
        return Parsed.V6(b, p)
    }
    val v = IPv4.parse(ip) ?: return Parsed.Err("Некорректный IPv4-адрес")
    val p = when {
        pfxRaw == null -> 24
        pfxRaw.contains('.') -> IPv4.prefixFromMask(pfxRaw) ?: return Parsed.Err("Некорректная маска")
        else -> pfxRaw.toIntOrNull()?.takeIf { it in 0..32 } ?: return Parsed.Err("Префикс IPv4: 0–32")
    }
    return Parsed.V4(IPv4Result(v, p))
}

@Composable
fun IpCalcScreen(s: IpCalcState) {
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        HostField(s.input, { s.input = it }, "Адрес / префикс или маска", Modifier.padding(0.dp))
        ChoiceRow(
            "Примеры",
            listOf("192.168.1.10/24", "10.0.0.0 255.255.252.0", "172.16.5.4/20", "2001:db8:abcd::1/48", "fe80::1/64").map { it to it.substringBefore(' ').substringBefore('/') },
            "",
        ) { s.input = it }

        when (val p = parse(s.input)) {
            is Parsed.Err -> Text(p.msg, color = MaterialTheme.colorScheme.error)
            is Parsed.V4 -> V4View(p.r, s)
            is Parsed.V6 -> V6View(p.addr, p.prefix)
        }
    }
}

@Composable
private fun V4View(r: IPv4Result, s: IpCalcState) {
    SectionCard("Сеть IPv4") {
        KV("Адрес", IPv4.str(r.address))
        KV("Сеть", "${IPv4.str(r.network)}/${r.prefix}")
        KV("Маска", IPv4.str(r.mask))
        KV("Wildcard", IPv4.str(r.wildcard))
        KV("Broadcast", if (r.prefix >= 31) "—" else IPv4.str(r.broadcast))
        KV("Диапазон", "${IPv4.str(r.firstHost)} –\n${IPv4.str(r.lastHost)}")
        KV("Хостов", "%,d".format(r.hosts).replace(',', ' '))
        KV("Класс", IPv4.klass(r.address), mono = false)
        KV("Тип", IPv4.kind(r.address), mono = false)
        KV("PTR-зона", r.reverseZone)
        KV("Hex", "0x%08X".format(r.address))
    }
    SectionCard("Двоичное представление") {
        Column(Modifier.horizontalScroll(rememberScrollState())) {
            BinaryLine("Адрес", r.address, r.prefix)
            BinaryLine("Маска", r.mask, r.prefix)
            BinaryLine("Сеть", r.network, r.prefix)
        }
        Text("Синим — сетевая часть, серым — узловая.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }

    SectionCard("Разбиение на подсети") {
        val minP = r.prefix
        if (minP >= 32) {
            Text("Сеть /32 разбить нельзя")
            return@SectionCard
        }
        val target = s.splitPrefix.coerceIn(minP + 1, 32)
        Text("Новый префикс: /$target")
        Slider(
            value = target.toFloat(),
            onValueChange = { s.splitPrefix = it.toInt() },
            valueRange = (minP + 1).toFloat()..32f,
            steps = maxOf(0, 32 - minP - 2),
        )
        val count = 1L shl (target - minP)
        val step = 1L shl (32 - target)
        val hosts = IPv4Result(r.network, target).hosts
        Text("$count подсетей по $hosts хостов", style = MaterialTheme.typography.bodySmall)
        val shown = minOf(count, 64L)
        for (i in 0 until shown) {
            val net = r.network + i * step
            val sub = IPv4Result(net, target)
            Text(
                "${IPv4.str(net)}/$target   ${IPv4.str(sub.firstHost)} – ${IPv4.str(sub.lastHost)}",
                fontFamily = Mono, fontSize = 12.sp,
            )
        }
        if (count > shown) Text("… и ещё ${count - shown}", style = MaterialTheme.typography.bodySmall)
    }
}

@Composable
private fun BinaryLine(label: String, v: Long, prefix: Int) {
    val bits = IPv4.binary(v)
    val blue = MaterialTheme.colorScheme.primary
    val text = buildAnnotatedString {
        withStyle(SpanStyle(color = Color.Gray)) { append(label.padEnd(6) + " ") }
        var bitIdx = 0
        for (c in bits) {
            if (c == '.') { append('.'); continue }
            withStyle(SpanStyle(color = if (bitIdx < prefix) blue else Color.Gray)) { append(c) }
            bitIdx++
        }
    }
    Text(text, fontFamily = Mono, fontSize = 12.sp, softWrap = false)
}

@Composable
private fun V6View(b: ByteArray, prefix: Int) {
    val net = IPv6.apply(b, prefix, false)
    val last = IPv6.apply(b, prefix, true)
    SectionCard("Сеть IPv6") {
        KV("Сжатый", IPv6.compressed(b))
        KV("Полный", IPv6.expanded(b).chunked(20).joinToString("\n"))
        KV("Сеть", "${IPv6.compressed(net)}/$prefix")
        KV("Первый", IPv6.compressed(net))
        KV("Последний", IPv6.compressed(last))
        KV("Адресов", IPv6.count(prefix))
        KV("Подсетей /64", when {
            prefix > 64 -> "—"
            prefix == 64 -> "1"
            64 - prefix < 63 -> "${1L shl (64 - prefix)}"
            else -> "2^${64 - prefix}"
        })
        KV("Тип", IPv6.kind(b), mono = false)
    }
}

fun IpCalcState.report(): Report = when (val p = parse(input)) {
    is Parsed.V4 -> {
        val r = p.r
        Report(input).apply {
            metrics(RMetric("Сеть", "${IPv4.str(r.network)}/${r.prefix}", RTone.ACCENT), RMetric("Хостов", "${r.hosts}"), RMetric("Тип", IPv4.kind(r.address)))
            pairs(listOf(
                "Адрес" to cell(IPv4.str(r.address), mono = true),
                "Маска" to cell("${IPv4.str(r.mask)} (/${r.prefix})", mono = true),
                "Wildcard" to cell(IPv4.str(r.wildcard), mono = true),
                "Broadcast" to cell(if (r.prefix >= 31) "—" else IPv4.str(r.broadcast), mono = true),
                "Диапазон узлов" to cell("${IPv4.str(r.firstHost)} – ${IPv4.str(r.lastHost)}", mono = true),
                "PTR-зона" to cell(r.reverseZone, mono = true),
            ))
        }
    }
    is Parsed.V6 -> Report(input).apply { pairs(listOf("Адрес" to cell("${IPv6.compressed(p.addr)}/${p.prefix}", mono = true))) }
    else -> Report.EMPTY
}
