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
import android.content.Context
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Error
import androidx.compose.material.icons.automirrored.filled.Help
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import local.sysadmintool.core.DnsClient
import local.sysadmintool.core.NetInfo
import local.sysadmintool.core.Validator
import local.sysadmintool.core.fmt
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.HostField
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.RunButton
import local.sysadmintool.ui.SectionCard
import local.sysadmintool.ui.StatCard
import local.sysadmintool.ui.StatRow

data class BlZone(val name: String, val zone: String)

object Dnsbl {
    /** Те же списки, что в macOS-версии; проверены на тестовой записи 127.0.0.2. */
    val ipLists = listOf(
        BlZone("Spamhaus ZEN", "zen.spamhaus.org"), BlZone("SpamCop", "bl.spamcop.net"),
        BlZone("Barracuda", "b.barracudacentral.org"), BlZone("UCEPROTECT L1", "dnsbl-1.uceprotect.net"),
        BlZone("PSBL", "psbl.surriel.com"), BlZone("Mailspike", "bl.mailspike.net"),
        BlZone("SpamRATS", "all.spamrats.com"), BlZone("Blocklist.de", "bl.blocklist.de"),
        BlZone("DroneBL", "dnsbl.dronebl.org"), BlZone("GBUdb", "truncate.gbudb.net"),
        BlZone("JustSpam", "dnsbl.justspam.org"), BlZone("s5h.net", "all.s5h.net"),
        BlZone("0spam", "bl.0spam.org"), BlZone("SPFBL", "dnsbl.spfbl.net"), BlZone("NordSpam", "bl.nordspam.com"),
    )
    val domainLists = listOf(
        BlZone("Spamhaus DBL", "dbl.spamhaus.org"), BlZone("SURBL", "multi.surbl.org"), BlZone("NordSpam DBL", "dbl.nordspam.com"),
    )

    /** Порядок важен: по нему сортируются строки (худшее сверху). */
    enum class State { CLEAN, INFO, REFUSED, ERROR, LISTED }

    fun interpret(zone: String, codes: List<String>): Pair<State, String> {
        if (codes.isEmpty()) return State.CLEAN to "не найден"
        if (codes.any { it.startsWith("127.255.255.") } || (zone == "dbl.spamhaus.org" && "127.0.1.255" in codes))
            return State.REFUSED to "сервис отклонил запрос: он не отвечает публичным DNS-серверам или превышен лимит"
        if (zone == "multi.surbl.org" && codes == listOf("127.0.0.1")) return State.REFUSED to "сервис отклонил запрос с этого DNS-сервера"
        if (zone == "zen.spamhaus.org") {
            val parts = codes.mapNotNull { c ->
                when (c) {
                    "127.0.0.2" -> "SBL — источник спама" to State.LISTED
                    "127.0.0.3" -> "CSS — рассылка спама" to State.LISTED
                    "127.0.0.4", "127.0.0.5", "127.0.0.6", "127.0.0.7" -> "XBL — заражённый узел или прокси" to State.LISTED
                    "127.0.0.9" -> "DROP — сеть злоумышленников" to State.LISTED
                    "127.0.0.10", "127.0.0.11" -> "PBL — адрес из диапазона, откуда почту отправлять не должны (обычно домашний или динамический)" to State.INFO
                    else -> null
                }
            }
            if (parts.isNotEmpty()) return parts.maxOf { it.second } to parts.map { it.first }.toSortedSet().joinToString("; ")
        }
        if (!codes.all { it.startsWith("127.") }) return State.ERROR to "непонятный ответ: ${codes.joinToString()}"
        return State.LISTED to "в списке (${codes.joinToString()})"
    }

    fun reversed(ip: String) = ip.split('.').reversed().joinToString(".")
}

data class BlResult(val list: BlZone, val state: Dnsbl.State, val detail: String, val reason: String = "")
data class BlTarget(val value: String, val origin: String, val results: List<BlResult>) {
    val listed get() = results.count { it.state == Dnsbl.State.LISTED }
}

class DnsblState(private val ctx: Context, private val scope: CoroutineScope) {
    var input by mutableStateOf("gmail.com")
    val targets = mutableStateListOf<BlTarget>()
    var running by mutableStateOf(false)
    var status by mutableStateOf("")
    var done by mutableIntStateOf(0)
    var total by mutableIntStateOf(0)
    private var job: Job? = null

    val listed get() = targets.sumOf { it.listed }
    val refused get() = targets.sumOf { t -> t.results.count { it.state == Dnsbl.State.REFUSED } }

    fun start() {
        var q = Validator.host(input.trim()) ?: input.trim()
        q = q.substringAfterLast('@').lowercase().trim('.')
        if (q.isEmpty() || q.contains(' ')) { status = "Введите домен или IPv4-адрес"; return }
        if (Validator.isIPv6(q)) { status = "IPv6 почти не поддерживается спам-списками: проверьте IPv4-адрес сервера"; return }
        val server = NetInfo.active(ctx)?.dns?.firstOrNull { Validator.isIPv4(it) } ?: "8.8.8.8"
        targets.clear(); running = true; done = 0; total = 0
        status = "Определяю адреса…"
        val t0 = System.currentTimeMillis()
        job = scope.launch {
            fun a(name: String) = try { DnsClient.query(name, "A", server, 3000).records.filter { it.type == "A" }.map { it.data } } catch (e: Exception) { emptyList() }
            fun txt(name: String) = try { DnsClient.query(name, "TXT", server, 3000).records.filter { it.type == "TXT" }.map { it.data.removeSurrounding("\"").split("\" \"").joinToString("") } } catch (e: Exception) { emptyList() }

            val list = withContext(Dispatchers.IO) {
                val out = mutableListOf<Pair<String, String>>()
                if (Validator.isIPv4(q)) out += q to "адрес" else {
                    out += q to "домен"
                    val seen = mutableSetOf<String>()
                    a(q).take(2).forEach { if (seen.add(it)) out += it to "A-запись $q" }
                    val mx = try {
                        DnsClient.query(q, "MX", server, 3000).records.filter { it.type == "MX" }
                            .mapNotNull { it.data.split(' ').getOrNull(1)?.trimEnd('.') }.filter { it.isNotEmpty() }
                    } catch (e: Exception) { emptyList() }
                    mx.take(4).forEach { h -> a(h).take(1).forEach { if (seen.add(it)) out += it to "MX $h" } }
                    if (out.size == 1 && mx.isEmpty()) {
                        val st = try { DnsClient.query(q, "SOA", server, 3000).status } catch (e: Exception) { "" }
                        if (st == "NXDOMAIN") return@withContext null
                    }
                }
                out
            }
            if (list == null) { status = "Домен $q не найден в DNS"; running = false; return@launch }
            list.forEach { (v, o) ->
                val zones = if (Validator.isIPv4(v)) Dnsbl.ipLists else Dnsbl.domainLists
                targets += BlTarget(v, o, zones.map { BlResult(it, Dnsbl.State.INFO, "…") })
            }
            total = targets.sumOf { it.results.size }
            status = "Проверяю ${targets.size} адресов по спискам…"
            val sem = Semaphore(16)
            targets.toList().forEachIndexed { ti, t ->
                val results = t.results.map { r ->
                    async(Dispatchers.IO) {
                        sem.withPermit {
                            val name = (if (Validator.isIPv4(t.value)) Dnsbl.reversed(t.value) else t.value) + "." + r.list.zone
                            val (st, detail) = Dnsbl.interpret(r.list.zone, a(name))
                            val reason = if (st == Dnsbl.State.LISTED) txt(name).firstOrNull() ?: "" else ""
                            withContext(Dispatchers.Main) { done++ }
                            BlResult(r.list, st, detail, reason)
                        }
                    }
                }.awaitAll()
                targets[ti] = t.copy(results = results.sortedWith(compareByDescending<BlResult> { it.state }.thenBy { it.list.name }))
            }
            status = "$q: проверено за ${((System.currentTimeMillis() - t0) / 1000.0).fmt()} с через $server"
            running = false
        }
    }

    fun stop() { job?.cancel(); running = false }

    fun report(): Report {
        if (targets.isEmpty()) return Report.EMPTY
        val r = Report("Проверка: $input")
        val listed = targets.sumOf { it.listed }
        r.metrics(RMetric("Адресов проверено", "${targets.size}"), RMetric("Попаданий в списки", "$listed", if (listed > 0) RTone.BAD else RTone.GOOD))
        if (status.isNotBlank()) r.notes(listOf((if (listed > 0) RTone.BAD else RTone.GOOD) to status))
        targets.forEach { t ->
            r.heading("${t.value} — ${t.origin}", if (t.listed > 0) "В списках: ${t.listed}" else "Ни в одном списке")
            r.table(listOf("Список", "Зона", "Результат", "Подробности"), t.results.map { x ->
                val (word, tone) = when (x.state) {
                    Dnsbl.State.LISTED -> "в списке" to RTone.BAD; Dnsbl.State.CLEAN -> "чисто" to RTone.GOOD
                    Dnsbl.State.INFO -> "инфо" to RTone.ACCENT; Dnsbl.State.REFUSED -> "отказ" to RTone.WARN; Dnsbl.State.ERROR -> "ошибка" to RTone.WARN
                }
                listOf(cell(x.list.name), cell(x.list.zone, RTone.MUTED, true), cell(word, tone), cell(x.detail + if (x.reason.isNotEmpty()) " — ${x.reason}" else ""))
            })
        }
        return r
    }
}

@Composable
fun DnsblScreen(s: DnsblState) {
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            HostField(s.input, { s.input = it }, "Домен, адрес почты или IPv4", Modifier.weight(1f)) { s.start() }
            Column(Modifier.padding(start = 8.dp)) { RunButton(s.running, { s.start() }, { s.stop() }, "Проверить") }
        }
        if (s.status.isNotEmpty()) Text(s.status, style = MaterialTheme.typography.bodySmall)
        if (s.running && s.total > 0) LinearProgressIndicator(progress = { s.done.toFloat() / s.total }, modifier = Modifier.fillMaxWidth())
        if (s.targets.isNotEmpty()) {
            StatRow {
                StatCard("Попаданий", "${s.listed}", Modifier.weight(1f), if (s.listed > 0) Red else Green)
                StatCard("Отказали", "${s.refused}", Modifier.weight(1f), if (s.refused > 0) Orange else Color.Unspecified)
                StatCard("Списков", "${Dnsbl.ipLists.size}+${Dnsbl.domainLists.size}", Modifier.weight(1f))
            }
            s.targets.forEach { t ->
                SectionCard {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(t.value, fontFamily = Mono, style = MaterialTheme.typography.titleSmall)
                            Text(t.origin, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        if (!s.running) Text(if (t.listed > 0) "в ${t.listed} списках" else "чисто", color = if (t.listed > 0) Red else Green)
                    }
                    t.results.forEach { r -> BlRow(r) }
                }
            }
            Text(
                "Некоторые списки (например Spamhaus) не отвечают на запросы через публичные DNS-серверы. Тогда они отмечены как «отказ», а не как чистые.",
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

@Composable
private fun BlRow(r: BlResult) {
    val (icon, color) = when (r.state) {
        Dnsbl.State.CLEAN -> Icons.Filled.CheckCircle to Green
        Dnsbl.State.INFO -> Icons.Filled.Info to Color(0xFF4DA3FF)
        Dnsbl.State.REFUSED -> Icons.AutoMirrored.Filled.Help to Orange
        Dnsbl.State.ERROR -> Icons.Filled.Warning to Orange
        Dnsbl.State.LISTED -> Icons.Filled.Error to Red
    }
    Row(Modifier.padding(vertical = 2.dp)) {
        Icon(icon, null, tint = color, modifier = Modifier.size(18.dp).padding(top = 2.dp))
        Column(Modifier.padding(start = 8.dp)) {
            Text(r.list.name, style = MaterialTheme.typography.bodyMedium)
            if (r.state != Dnsbl.State.CLEAN) Text(r.detail, style = MaterialTheme.typography.bodySmall)
            if (r.reason.isNotEmpty()) Text(r.reason, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}
