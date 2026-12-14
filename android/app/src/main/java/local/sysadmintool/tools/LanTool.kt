package local.sysadmintool.tools

import android.content.Context
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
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
import local.sysadmintool.core.IPv4
import local.sysadmintool.core.NetInfo
import local.sysadmintool.core.fmt
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.RunButton
import local.sysadmintool.ui.SectionCard
import java.io.File
import java.net.ConnectException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketTimeoutException

data class LanHost(
    val ip: String,
    val ipNum: Long,
    val ms: Double?,
    val via: String,
    val name: String? = null,
    val mac: String? = null,
    val openPorts: List<Int> = emptyList(),
    val tag: String? = null,
)

/**
 * Android 10+ не даёт приложениям читать таблицу ARP (/proc/net/arp, ip neigh), поэтому
 * узлы ищем активно: TCP-пробы на типовые порты (ответ RST «connection refused» тоже
 * значит, что узел жив) и ping. MAC виден только на старых версиях Android.
 */
class LanState(private val ctx: Context, private val scope: CoroutineScope) {
    var subnet by mutableStateOf("")
    var selfIp by mutableStateOf<String?>(null)
    var gateway by mutableStateOf<String?>(null)
    var running by mutableStateOf(false)
    var done by mutableIntStateOf(0)
    var total by mutableIntStateOf(0)
    var status by mutableStateOf("")
    val hosts = mutableStateListOf<LanHost>()
    private var job: Job? = null

    private val ownIps by lazy { NetInfo.interfaces().flatMap { i -> i.ipv4.map { it.address } }.toSet() }

    private val probePorts = listOf(80, 443, 22, 445, 139, 62078, 8080, 554, 5000, 7000, 9100, 3389)

    fun detect() {
        val a = NetInfo.active(ctx)
        gateway = a?.gateway
        selfIp = a?.ipv4?.address
        val v4 = a?.ipv4
        if (v4 == null) { status = "Нет IPv4-подключения"; return }
        val v = IPv4.parse(v4.address) ?: return
        // Слишком большие сети режем до /22 вокруг своего адреса (1022 узла)
        val p = maxOf(v4.prefix, 22)
        subnet = "${IPv4.str(v and IPv4.mask(p))}/$p"
        status = "Сеть ${a.transport}: ${subnet}" + if (v4.prefix < 22) " (из /${v4.prefix}, ограничено до /22)" else ""
    }

    fun start() {
        if (subnet.isEmpty()) detect()
        val parts = subnet.split('/')
        val base = IPv4.parse(parts[0]) ?: return
        val p = parts.getOrNull(1)?.toIntOrNull() ?: return
        val first = base + 1
        val last = (base or (IPv4.mask(p).inv() and 0xFFFFFFFFL)) - 1
        if (last < first) return
        hosts.clear(); done = 0; total = (last - first + 1).toInt(); running = true
        val t0 = System.currentTimeMillis()
        job = scope.launch {
            val sem = Semaphore(96)
            val jobs = (first..last).map { n ->
                launch(Dispatchers.IO) {
                    sem.withPermit {
                        val ip = IPv4.str(n)
                        val h = probe(ip, n)
                        withContext(Dispatchers.Main) {
                            done++
                            if (h != null) { hosts += h; hosts.sortBy { it.ipNum } }
                        }
                    }
                }
            }
            jobs.forEach { it.join() }
            // Дополняем MAC из ARP (работает только на Android ≤ 9) и именами из обратного DNS
            val arp = withContext(Dispatchers.IO) { readArp() }
            val named = hosts.map { h ->
                launch(Dispatchers.IO) {
                    val name = try {
                        InetAddress.getByName(h.ip).canonicalHostName.takeIf { it != h.ip }
                    } catch (e: Exception) { null }
                    withContext(Dispatchers.Main) {
                        val i = hosts.indexOfFirst { it.ip == h.ip }
                        if (i >= 0) hosts[i] = hosts[i].copy(name = name, mac = arp[h.ip])
                    }
                }
            }
            named.forEach { it.join() }
            status = "Найдено ${hosts.size} устройств за ${((System.currentTimeMillis() - t0) / 1000.0).fmt()} с в $subnet"
            running = false
        }
    }

    fun stop() { job?.cancel(); running = false; status = "Остановлено: проверено $done из $total" }

    private suspend fun probe(ip: String, n: Long): LanHost? {
        if (ip == selfIp || ip in ownIps) return LanHost(ip, n, 0.0, "self", tag = "это устройство")
        val tag = if (ip == gateway) "шлюз" else null
        val open = mutableListOf<Int>()
        var alive: Pair<Double, String>? = null
        for (port in probePorts.take(6)) {
            val t = System.nanoTime()
            try {
                Socket().use { it.connect(InetSocketAddress(ip, port), 350) }
                open += port
                if (alive == null) alive = (System.nanoTime() - t) / 1e6 to "tcp/$port"
            } catch (e: ConnectException) {
                // RST: порт закрыт, но узел ответил → он в сети
                if (alive == null && (e.message?.contains("ECONNREFUSED") == true || e.message?.contains("refused") == true)) {
                    alive = (System.nanoTime() - t) / 1e6 to "tcp rst"
                }
            } catch (_: SocketTimeoutException) {
            } catch (_: Exception) {
            }
            if (alive != null && open.isNotEmpty()) break
        }
        if (alive == null) {
            try {
                local.sysadmintool.core.IcmpPinger(InetAddress.getByName(ip)).use { p ->
                    p.ping(1, 800)?.let { alive = it to "icmp" }
                }
            } catch (_: Exception) {}
        }
        val a = alive ?: return null
        return LanHost(ip, n, a.first, a.second, openPorts = open, tag = tag)
    }

    private fun readArp(): Map<String, String> = try {
        File("/proc/net/arp").readLines().drop(1).mapNotNull { l ->
            val f = l.trim().split(Regex("\\s+"))
            if (f.size >= 4 && f[3] != "00:00:00:00:00:00") f[0] to f[3] else null
        }.toMap()
    } catch (e: Exception) { emptyMap() }
}

@Composable
fun LanScreen(s: LanState) {
    LaunchedEffect(Unit) { if (s.subnet.isEmpty()) s.detect() }
    Column(Modifier.fillMaxSize().padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(s.subnet.ifEmpty { "—" }, fontFamily = Mono, style = MaterialTheme.typography.titleMedium)
                Text(
                    "Шлюз: ${s.gateway ?: "—"}   Я: ${s.selfIp ?: "—"}",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            RunButton(s.running, { s.start() }, { s.stop() }, "Скан")
        }
        if (s.total > 0) LinearProgressIndicator(progress = { s.done.toFloat() / s.total }, modifier = Modifier.fillMaxWidth())
        if (s.status.isNotEmpty()) Text(s.status, style = MaterialTheme.typography.bodySmall)

        SectionCard(modifier = Modifier.weight(1f, fill = false)) {
            LazyColumn {
                items(s.hosts, key = { it.ip }) { h ->
                    Column(Modifier.padding(vertical = 6.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text("● ", color = Green)
                            Text(h.ip, fontFamily = Mono, modifier = Modifier.weight(1f))
                            h.tag?.let { Text(it, color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.labelMedium) }
                            Text(
                                if (h.via == "self") "" else "  ${h.ms?.fmt(0) ?: "?"} мс",
                                fontFamily = Mono, style = MaterialTheme.typography.bodySmall,
                            )
                        }
                        val extra = listOfNotNull(
                            h.name,
                            h.mac?.let { m -> local.sysadmintool.core.Oui.describe(m).let { v -> if (v.isEmpty()) m else "$m ($v)" } },
                            h.openPorts.takeIf { it.isNotEmpty() }?.joinToString(prefix = "порты: ") { p -> "$p" + (Ports.common[p]?.let { " $it" } ?: "") },
                        )
                        if (extra.isNotEmpty()) Text(
                            extra.joinToString("  ·  "), style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(start = 18.dp),
                        )
                    }
                    HorizontalDivider()
                }
            }
            if (s.hosts.isEmpty()) Text(
                if (s.running) "Поиск…" else "Нажмите «Скан», чтобы найти устройства в сети",
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Text(
            "Android 10+ не даёт приложениям видеть MAC-адреса соседей; устройства без открытых портов, не отвечающие на ping, могут не найтись.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}
