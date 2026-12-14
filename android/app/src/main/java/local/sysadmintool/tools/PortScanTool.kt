package local.sysadmintool.tools

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import local.sysadmintool.core.Validator
import local.sysadmintool.ui.ChoiceRow
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.HostField
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.RunButton
import local.sysadmintool.ui.SectionCard
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket

object Ports {
    val common = mapOf(
        20 to "FTP-data", 21 to "FTP", 22 to "SSH", 23 to "Telnet", 25 to "SMTP", 53 to "DNS", 67 to "DHCP",
        80 to "HTTP", 110 to "POP3", 111 to "RPC", 123 to "NTP", 135 to "MS-RPC", 139 to "NetBIOS", 143 to "IMAP",
        161 to "SNMP", 389 to "LDAP", 443 to "HTTPS", 445 to "SMB", 465 to "SMTPS", 514 to "Syslog",
        548 to "AFP", 554 to "RTSP", 587 to "Submission", 631 to "IPP", 636 to "LDAPS", 873 to "rsync",
        993 to "IMAPS", 995 to "POP3S", 1080 to "SOCKS", 1194 to "OpenVPN", 1433 to "MSSQL", 1521 to "Oracle",
        1723 to "PPTP", 1883 to "MQTT", 2049 to "NFS", 2375 to "Docker", 3000 to "Dev", 3128 to "Squid",
        3306 to "MySQL", 3389 to "RDP", 5000 to "UPnP/Dev", 5060 to "SIP", 5222 to "XMPP", 5432 to "PostgreSQL",
        5900 to "VNC", 5985 to "WinRM", 6379 to "Redis", 6443 to "Kubernetes", 7000 to "AirPlay",
        8000 to "HTTP-alt", 8080 to "HTTP-proxy", 8443 to "HTTPS-alt", 8888 to "HTTP-alt", 9000 to "Dev",
        9090 to "Prometheus", 9100 to "Printer", 9200 to "Elasticsearch", 10000 to "Webmin", 27017 to "MongoDB",
    )

    /** «22,80,8000-8010» → список портов. */
    fun parseList(s: String): List<Int>? {
        val out = sortedSetOf<Int>()
        for (part in s.split(',', ' ').map { it.trim() }.filter { it.isNotEmpty() }) {
            if (part.contains('-')) {
                val (a, b) = part.split('-', limit = 2).map { it.trim().toIntOrNull() ?: return null }
                if (a !in 1..65535 || b !in 1..65535 || a > b) return null
                out.addAll(a..b)
            } else {
                out += part.toIntOrNull()?.takeIf { it in 1..65535 } ?: return null
            }
        }
        return out.toList().takeIf { it.isNotEmpty() }
    }
}

class PortScanState(private val scope: CoroutineScope) {
    enum class Mode { COMMON, RANGE, LIST }

    var host by mutableStateOf("scanme.nmap.org")
    var mode by mutableStateOf(Mode.COMMON)
    var from by mutableStateOf("1")
    var to by mutableStateOf("1024")
    var list by mutableStateOf("22,80,443,8000-8100")
    var timeout by mutableIntStateOf(800)
    var running by mutableStateOf(false)
    var done by mutableIntStateOf(0)
    var total by mutableIntStateOf(0)
    var status by mutableStateOf("")
    data class Open(val port: Int, val ms: Long)
    val open = mutableStateListOf<Open>()
    private var job: Job? = null

    fun start() {
        val h = Validator.host(host) ?: run { status = "Некорректный адрес"; return }
        val ports = when (mode) {
            Mode.COMMON -> Ports.common.keys.sorted()
            Mode.RANGE -> {
                val a = from.toIntOrNull(); val b = to.toIntOrNull()
                if (a == null || b == null || a !in 1..65535 || b !in 1..65535 || a > b) { status = "Некорректный диапазон"; return }
                (a..b).toList()
            }
            Mode.LIST -> Ports.parseList(list) ?: run { status = "Некорректный список портов"; return }
        }
        open.clear(); done = 0; total = ports.size; running = true
        status = "Разрешение имени…"
        job = scope.launch {
            val addr = withContext(Dispatchers.IO) { try { InetAddress.getByName(h) } catch (e: Exception) { null } }
            if (addr == null) { status = "Не удалось разрешить $h"; running = false; return@launch }
            status = "Сканирование ${addr.hostAddress}…"
            val sem = Semaphore(64)
            val t0 = System.currentTimeMillis()
            val jobs = ports.map { p ->
                launch(Dispatchers.IO) {
                    sem.withPermit {
                        val s0 = System.nanoTime()
                        val ok = try {
                            Socket().use { it.connect(InetSocketAddress(addr, p), timeout); true }
                        } catch (e: Exception) { false }
                        val ms = (System.nanoTime() - s0) / 1_000_000
                        withContext(Dispatchers.Main) {
                            done++
                            if (ok) { open += Open(p, ms); open.sortBy { it.port } }
                        }
                    }
                }
            }
            jobs.forEach { it.join() }
            status = "Готово за ${(System.currentTimeMillis() - t0) / 1000.0} с: открыто ${open.size} из $total (${addr.hostAddress})"
            running = false
        }
    }

    fun stop() { job?.cancel(); running = false; status = "Остановлено: проверено $done из $total" }
}

@Composable
fun PortScanScreen(s: PortScanState) {
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            HostField(s.host, { s.host = it }, "Хост или IP", Modifier.weight(1f)) { s.start() }
            RunButton(s.running, { s.start() }, { s.stop() }, "Скан")
        }
        ChoiceRow(
            "Порты",
            listOf(PortScanState.Mode.COMMON to "Популярные (${Ports.common.size})", PortScanState.Mode.RANGE to "Диапазон", PortScanState.Mode.LIST to "Список"),
            s.mode,
        ) { s.mode = it }
        when (s.mode) {
            PortScanState.Mode.RANGE -> Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(s.from, { s.from = it.filter(Char::isDigit) }, label = { Text("С") }, singleLine = true, modifier = Modifier.weight(1f))
                OutlinedTextField(s.to, { s.to = it.filter(Char::isDigit) }, label = { Text("По") }, singleLine = true, modifier = Modifier.weight(1f))
            }
            PortScanState.Mode.LIST -> OutlinedTextField(s.list, { s.list = it }, label = { Text("Например: 22,80,443,8000-8100") }, singleLine = true, modifier = Modifier.fillMaxWidth())
            else -> {}
        }
        ChoiceRow("Таймаут", listOf(300 to "0.3 с", 800 to "0.8 с", 2000 to "2 с"), s.timeout) { s.timeout = it }

        if (s.total > 0) {
            LinearProgressIndicator(progress = { s.done.toFloat() / s.total }, modifier = Modifier.fillMaxWidth())
        }
        if (s.status.isNotEmpty()) Text(s.status, style = MaterialTheme.typography.bodySmall)

        SectionCard("Открытые порты") {
            if (s.open.isEmpty()) Text(if (s.running) "Пока не найдено" else "—", color = MaterialTheme.colorScheme.onSurfaceVariant)
            s.open.forEach { o ->
                HorizontalDivider()
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("● ", color = Green)
                    Text(o.port.toString(), fontFamily = Mono, modifier = Modifier.width(70.dp))
                    Text(Ports.common[o.port] ?: "", modifier = Modifier.weight(1f))
                    Text("${o.ms} мс", fontFamily = Mono, style = MaterialTheme.typography.bodySmall)
                }
            }
        }
        Text(
            "Сканируйте только свои узлы или узлы, на сканирование которых у вас есть разрешение. scanme.nmap.org специально предоставлен для проверок.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}
