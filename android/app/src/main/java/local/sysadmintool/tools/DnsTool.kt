package local.sysadmintool.tools

import android.content.Context
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.FilledTonalButton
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
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.sysadmintool.core.DnsClient
import local.sysadmintool.core.NetInfo
import local.sysadmintool.core.Validator
import local.sysadmintool.ui.ChoiceRow
import local.sysadmintool.ui.HostField
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.RunButton
import local.sysadmintool.ui.SectionCard
import local.sysadmintool.ui.latencyColor

class DnsState(private val ctx: Context, private val scope: CoroutineScope) {
    var name by mutableStateOf("apple.com")
    var type by mutableStateOf("A")
    var server by mutableStateOf("system")
    var running by mutableStateOf(false)
    var result by mutableStateOf<DnsClient.Response?>(null)
    var error by mutableStateOf<String?>(null)

    data class Cmp(val label: String, val ip: String, val ms: Long?, val answer: String)
    val compare = mutableStateListOf<Cmp>()
    var comparing by mutableStateOf(false)

    val resolvers = listOf(
        "Google" to "8.8.8.8",
        "Cloudflare" to "1.1.1.1",
        "Quad9" to "9.9.9.9",
        "OpenDNS" to "208.67.222.222",
        "AdGuard" to "94.140.14.14",
        "Яндекс" to "77.88.8.8",
    )

    private fun systemDns(): String? = NetInfo.active(ctx)?.dns?.firstOrNull { Validator.isIPv4(it) }
        ?: NetInfo.active(ctx)?.dns?.firstOrNull()

    fun lookup() {
        val n = Validator.host(name) ?: run { error = "Некорректное имя"; return }
        val srv = if (server == "system") systemDns() ?: "8.8.8.8" else server
        error = null; running = true
        scope.launch {
            try {
                result = withContext(Dispatchers.IO) { DnsClient.query(n, type, srv) }
            } catch (e: Exception) {
                result = null
                error = "Нет ответа от $srv: ${e.message ?: e.javaClass.simpleName}"
            }
            running = false
        }
    }

    fun compareAll() {
        val n = Validator.host(name) ?: run { error = "Некорректное имя"; return }
        comparing = true
        compare.clear()
        val list = buildList {
            systemDns()?.let { add("Системный" to it) }
            addAll(resolvers)
        }
        scope.launch {
            val res = list.map { (label, ip) ->
                async(Dispatchers.IO) {
                    try {
                        val r = DnsClient.query(n, type, ip, 2500)
                        val ans = r.records.filter { it.type == type || type == "ANY" }.map { it.data }
                            .ifEmpty { listOf(r.status) }.sorted().joinToString("\n")
                        Cmp(label, ip, r.timeMs, ans)
                    } catch (e: Exception) {
                        Cmp(label, ip, null, "таймаут")
                    }
                }
            }.awaitAll()
            compare.addAll(res.sortedBy { it.ms ?: Long.MAX_VALUE })
            comparing = false
        }
    }
}

@Composable
fun DnsScreen(s: DnsState) {
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            HostField(s.name, { s.name = it }, "Домен или IP (для PTR)", Modifier.weight(1f)) { s.lookup() }
            RunButton(s.running, { s.lookup() }, {}, "Найти")
        }
        ChoiceRow("Тип", DnsClient.types.map { it to it }, s.type) { s.type = it }
        ChoiceRow("Сервер", listOf("system" to "Системный") + s.resolvers.map { it.second to it.first }, s.server) { s.server = it }
        s.error?.let { Text(it, color = MaterialTheme.colorScheme.error) }

        s.result?.let { r ->
            SectionCard {
                Row {
                    Text(
                        r.status, fontFamily = Mono,
                        color = if (r.status == "NOERROR") local.sysadmintool.ui.Green else Red,
                        modifier = Modifier.weight(1f),
                    )
                    Text("${r.timeMs} мс · ${r.server}", style = MaterialTheme.typography.bodySmall)
                }
                if (r.records.isEmpty()) Text("Записей нет", color = MaterialTheme.colorScheme.onSurfaceVariant)
                r.records.forEach { rec ->
                    HorizontalDivider()
                    Row(verticalAlignment = Alignment.Top) {
                        Text(rec.type, fontFamily = Mono, color = MaterialTheme.colorScheme.primary, modifier = Modifier.width(64.dp), fontSize = 13.sp)
                        Column(Modifier.weight(1f)) {
                            SelectionContainer { Text(rec.data, fontFamily = Mono, fontSize = 13.sp) }
                            Text("${rec.name}  ·  TTL ${rec.ttl}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
        }

        SectionCard("Сравнение резолверов") {
            FilledTonalButton(onClick = { s.compareAll() }, enabled = !s.comparing) {
                Text(if (s.comparing) "Опрос…" else "Сравнить (${s.type})")
            }
            s.compare.forEach { c ->
                HorizontalDivider()
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Top) {
                    Column(Modifier.width(110.dp)) {
                        Text(c.label)
                        Text(c.ip, fontFamily = Mono, fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    Text(c.answer, fontFamily = Mono, fontSize = 12.sp, modifier = Modifier.weight(1f))
                    Text(c.ms?.let { "$it мс" } ?: "—", color = latencyColor(c.ms?.toDouble()), fontFamily = Mono, fontSize = 13.sp)
                }
            }
            if (s.compare.isNotEmpty()) {
                val distinct = s.compare.filter { it.ms != null }.map { it.answer }.distinct().size
                if (distinct > 1) Text(
                    "Резолверы вернули разные ответы ($distinct вариантов) — нормально для CDN, подозрительно для обычного сайта.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}
