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
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.sysadmintool.core.DnsClient
import local.sysadmintool.core.Validator
import local.sysadmintool.core.fmt
import local.sysadmintool.ui.ChoiceRow
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.HostField
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.RunButton
import local.sysadmintool.ui.SectionCard

data class PublicResolver(val name: String, val ip: String, val country: String, val flag: String)

/** Те же серверы, что в macOS-версии; страна — по оператору (anycast отвечает из ближайшего узла). */
val publicResolvers = listOf(
    PublicResolver("Google", "8.8.8.8", "США", "🇺🇸"),
    PublicResolver("Cloudflare", "1.1.1.1", "США", "🇺🇸"),
    PublicResolver("Quad9", "9.9.9.9", "Швейцария", "🇨🇭"),
    PublicResolver("OpenDNS", "208.67.222.222", "США", "🇺🇸"),
    PublicResolver("Level3 / Lumen", "4.2.2.1", "США", "🇺🇸"),
    PublicResolver("UltraDNS", "156.154.70.1", "США", "🇺🇸"),
    PublicResolver("Verisign", "64.6.64.6", "США", "🇺🇸"),
    PublicResolver("Comodo", "8.26.56.26", "США", "🇺🇸"),
    PublicResolver("Hurricane Electric", "74.82.42.42", "США", "🇺🇸"),
    PublicResolver("CleanBrowsing", "185.228.168.9", "США", "🇺🇸"),
    PublicResolver("Control D", "76.76.2.0", "Канада", "🇨🇦"),
    PublicResolver("UOL", "200.221.11.100", "Бразилия", "🇧🇷"),
    PublicResolver("AdGuard", "94.140.14.14", "Кипр", "🇨🇾"),
    PublicResolver("DNS.Watch", "84.200.69.80", "Германия", "🇩🇪"),
    PublicResolver("SafeDNS", "195.46.39.39", "Европа", "🇪🇺"),
    PublicResolver("Яндекс", "77.88.8.8", "Россия", "🇷🇺"),
    PublicResolver("KT", "168.126.63.1", "Южная Корея", "🇰🇷"),
    PublicResolver("Quad101", "101.101.101.101", "Тайвань", "🇹🇼"),
    PublicResolver("AliDNS", "223.5.5.5", "Китай", "🇨🇳"),
    PublicResolver("DNSPod (Tencent)", "119.29.29.29", "Китай", "🇨🇳"),
    PublicResolver("Baidu", "180.76.76.76", "Китай", "🇨🇳"),
)

data class PropRow(
    val resolver: PublicResolver,
    val answers: List<String> = emptyList(),
    val ttl: Long? = null,
    val ms: Long? = null,
    val status: String = "…",
    val done: Boolean = false,
) {
    val ok get() = status == "NOERROR"
    val key get() = if (answers.isEmpty()) "∅ $status" else answers.sorted().joinToString("\n")
}

class PropagationState(private val scope: CoroutineScope) {
    var name by mutableStateOf("example.com")
    var type by mutableStateOf("A")
    val rows = mutableStateListOf<PropRow>()
    var running by mutableStateOf(false)
    var status by mutableStateOf("")
    private var job: Job? = null

    val types = listOf("A", "AAAA", "CNAME", "MX", "NS", "TXT", "SOA", "CAA")

    val groups: List<Pair<String, Int>>
        get() = rows.filter { it.done && it.ok }.groupingBy { it.key }.eachCount().toList().sortedByDescending { it.second }

    fun groupIndex(r: PropRow): Int? = if (!r.ok) null else groups.indexOfFirst { it.first == r.key }.takeIf { it >= 0 }

    fun start() {
        val n = Validator.host(name) ?: run { status = "Некорректное имя"; return }
        rows.clear(); rows += publicResolvers.map { PropRow(it) }
        running = true; status = ""
        val t = type
        val t0 = System.currentTimeMillis()
        job = scope.launch {
            val jobs = publicResolvers.mapIndexed { i, r ->
                launch(Dispatchers.IO) {
                    val row = try {
                        val resp = try { DnsClient.query(n, t, r.ip, 3000) } catch (e: Exception) { DnsClient.query(n, t, r.ip, 3000) }
                        val typed = resp.records.filter { it.type == t }
                        val recs = typed.ifEmpty { resp.records }
                        PropRow(r, recs.map { if (it.type == t) it.data else "${it.type} ${it.data}" }, recs.minOfOrNull { it.ttl }, resp.timeMs, resp.status, true)
                    } catch (e: Exception) {
                        PropRow(r, status = "нет ответа", done = true)
                    }
                    withContext(Dispatchers.Main) { rows[i] = row }
                }
            }
            jobs.forEach { it.join() }
            val g = groups
            status = "$n $t: ответили ${rows.count { it.ok }} из ${rows.size} за ${((System.currentTimeMillis() - t0) / 1000.0).fmt()} с · " +
                if (g.size <= 1) "ответ везде одинаковый" else "вариантов ответа: ${g.size}, основной у ${g.first().second}"
            running = false
        }
    }

    fun stop() { job?.cancel(); running = false }

    fun report(): Report {
        if (rows.isEmpty()) return Report.EMPTY
        val r = Report("$name · $type")
        val done = rows.filter { it.done }
        val agree = groups.firstOrNull()?.second ?: 0
        r.metrics(RMetric("Серверов", "${rows.size}"), RMetric("Ответили", "${done.count { it.ok }}"),
            RMetric("Вариантов ответа", "${groups.size}", if (groups.size > 1) RTone.WARN else RTone.GOOD),
            RMetric("С большинством", "$agree из ${done.size}", if (agree == done.size) RTone.GOOD else RTone.WARN))
        r.text(status)
        if (groups.isNotEmpty()) {
            r.heading("Варианты ответа")
            r.table(listOf("Вариант", ">Серверов", "Ответ"), groups.mapIndexed { i, (k, c) -> listOf(cell("${i + 1}", if (i == 0) RTone.GOOD else RTone.WARN), cell("$c"), cell(k, mono = true)) })
        }
        r.heading("По серверам")
        r.table(listOf("Сервер", "Адрес", "Страна", "Ответ", ">TTL", ">Время"), rows.map { x ->
            val gi = groupIndex(x)
            listOf(cell(x.resolver.name), cell(x.resolver.ip, mono = true), cell(x.resolver.country),
                cell(gi?.let { "вариант ${it + 1}" } ?: x.status, if (gi == 0) RTone.GOOD else if (x.ok) RTone.WARN else RTone.BAD),
                cell(x.ttl?.toString() ?: "—"), cell(x.ms?.let { "$it мс" } ?: "—"))
        })
        return r
    }
}

private val palette = listOf(Green, Orange, Color(0xFFBF5AF2), Color(0xFFFF6482), Color(0xFF64D2FF), Color(0xFFFFD60A))

@Composable
private fun Dot(c: Color) = Box(Modifier.size(9.dp).background(c, CircleShape))

@Composable
fun PropagationScreen(s: PropagationState) {
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            HostField(s.name, { s.name = it }, "Домен", Modifier.weight(1f)) { s.start() }
            Column(Modifier.padding(start = 8.dp)) { RunButton(s.running, { s.start() }, { s.stop() }, "Проверить") }
        }
        ChoiceRow("Тип", s.types.map { it to it }, s.type) { s.type = it }
        if (s.status.isNotEmpty()) Text(s.status, style = MaterialTheme.typography.bodySmall)
        val groups = s.groups
        if (groups.size > 1) SectionCard("Варианты ответа") {
            groups.forEachIndexed { i, (k, c) ->
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Dot(palette[i % palette.size])
                    Text("  ${i + 1}: $c серв. — ", style = MaterialTheme.typography.bodySmall)
                    Text(k.replace("\n", ", "), fontFamily = Mono, fontSize = 12.sp, maxLines = 2)
                }
            }
        }
        if (s.rows.isNotEmpty()) SectionCard {
            s.rows.forEach { r ->
                Row(Modifier.padding(vertical = 4.dp), verticalAlignment = Alignment.Top) {
                    Text(r.resolver.flag, modifier = Modifier.padding(end = 8.dp))
                    Column(Modifier.weight(1f)) {
                        Text(r.resolver.name, style = MaterialTheme.typography.bodyMedium)
                        Text("${r.resolver.ip} · ${r.resolver.country}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        when {
                            !r.done -> Text("…", color = MaterialTheme.colorScheme.onSurfaceVariant)
                            r.answers.isEmpty() -> Text(if (r.ok) "нет записей" else r.status, color = if (r.ok) MaterialTheme.colorScheme.onSurfaceVariant else Red, style = MaterialTheme.typography.bodySmall)
                            else -> SelectionContainer { Text(r.answers.joinToString("\n"), fontFamily = Mono, fontSize = 12.sp) }
                        }
                    }
                    Column(horizontalAlignment = Alignment.End) {
                        s.groupIndex(r)?.takeIf { groups.size > 1 }?.let { Dot(palette[it % palette.size]) }
                        r.ttl?.let { Text("TTL $it", style = MaterialTheme.typography.labelSmall) }
                        r.ms?.let { Text("$it мс", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                    }
                }
                HorizontalDivider()
            }
        }
        Text(
            "Страна указана по оператору: крупные сервисы работают через anycast и отвечают из ближайшего узла. Разные ответы сразу после смены записи — нормально, пока не истёк TTL.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}
