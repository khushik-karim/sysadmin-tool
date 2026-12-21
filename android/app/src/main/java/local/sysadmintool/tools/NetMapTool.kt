package local.sysadmintool.tools

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Public
import androidx.compose.material3.Checkbox
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import local.sysadmintool.core.DeviceClassifier
import local.sysadmintool.core.DeviceKind
import local.sysadmintool.core.DeviceMenu
import local.sysadmintool.core.IPv4
import local.sysadmintool.core.Oui
import local.sysadmintool.core.RChart
import local.sysadmintool.core.RMetric
import local.sysadmintool.core.RSeries
import local.sysadmintool.core.RTone
import local.sysadmintool.core.Report
import local.sysadmintool.core.cell
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.RunButton
import local.sysadmintool.ui.StatCard
import local.sysadmintool.ui.StatRow
import java.net.InetSocketAddress
import java.net.Socket

/** Устройство на карте сети. */
data class MapDevice(
    val key: String, val ip: String, val mac: String?, val name: String, val vendor: String,
    val kind: DeviceKind, val reason: String, val online: Boolean, val isNew: Boolean, val note: String?,
    val host: LanHost?, val known: KnownDevice?,
)

/** Карта сети: Интернет → роутер → устройства по типам. Устройства берутся из сканера LAN. */
class NetMapState(val lan: LanState, private val scope: CoroutineScope) {
    val ports = mutableStateMapOf<String, Set<Int>>()
    var running by mutableStateOf(false)
    var status by mutableStateOf("Нажмите «Скан»: найдём устройства и разложим их по типам")
    var showOffline by mutableStateOf(false)
    private var job: Job? = null

    fun start() {
        job?.cancel()
        running = true
        status = "Сканирую сеть…"
        job = scope.launch {
            if (!lan.running) lan.start()
            while (lan.running) delay(300)
            val ips = lan.hosts.filter { it.via != "self" }.map { it.ip }
            status = "Проверяю порты у ${ips.size} устройств…"
            val found = mutableMapOf<String, MutableSet<Int>>()
            withContext(Dispatchers.IO) {
                val sem = Semaphore(48)
                ips.flatMap { ip -> DeviceClassifier.probePorts.map { ip to it } }.map { (ip, port) ->
                    launch {
                        sem.withPermit {
                            val ok = try { Socket().use { it.connect(InetSocketAddress(ip, port), 700) }; true } catch (e: Exception) { false }
                            if (ok) synchronized(found) { found.getOrPut(ip) { mutableSetOf() } += port }
                        }
                    }
                }.forEach { it.join() }
            }
            ips.forEach { ip -> ports[ip] = found[ip].orEmpty() + (lan.hosts.firstOrNull { it.ip == ip }?.openPorts.orEmpty()) }
            status = "Устройств в сети: ${lan.hosts.size}"
            running = false
        }
    }

    fun stop() { job?.cancel(); lan.stop(); running = false; status = "Остановлено" }

    fun devices(): List<MapDevice> {
        val out = mutableListOf<MapDevice>()
        val seen = mutableSetOf<String>()
        for (h in lan.hosts) {
            val key = h.historyKey
            seen += key
            val known = lan.history[key]
            val isGw = h.ip == lan.gateway
            var (kind, reason) = DeviceClassifier.classify(DeviceClassifier.Input(
                h.mac, h.mac?.let { Oui.vendor(it) } ?: "", h.name ?: "", isGw, h.via == "self", ports[h.ip] ?: h.openPorts.toSet()))
            DeviceKind.parse(known?.kind)?.takeIf { !isGw }?.let { kind = it; reason = "задан вручную" }
            out += MapDevice(key, h.ip, h.mac, known?.label ?: h.name ?: h.tag?.takeIf { h.via == "self" } ?: "", Oui.describe(h.mac),
                kind, reason, true, lan.isNew(h), known?.note, h, known)
        }
        if (showOffline) for (d in lan.history.values) {
            if (d.key in seen) continue
            var (kind, reason) = DeviceClassifier.classify(DeviceClassifier.Input(d.mac, d.mac?.let { Oui.vendor(it) } ?: "", d.name ?: ""))
            DeviceKind.parse(d.kind)?.let { kind = it; reason = "задан вручную" }
            if (kind == DeviceKind.ROUTER) kind = DeviceKind.NETWORK
            out += MapDevice(d.key, d.ip, d.mac, d.display ?: "", Oui.describe(d.mac), kind, reason, false, false, d.note, null, d)
        }
        return out.sortedBy { IPv4.parse(it.ip) ?: Long.MAX_VALUE }
    }

    fun report(): Report {
        val all = devices()
        if (all.isEmpty()) return Report.EMPTY
        val r = Report("Подсеть ${lan.subnet}")
        val online = all.filter { it.online }
        val typed = online.count { it.kind != DeviceKind.OTHER }
        val nNew = online.count { it.isNew }
        r.metrics(RMetric("Устройств в сети", "${online.size}"),
            RMetric("Тип определён", "$typed из ${online.size}", if (typed == online.size) RTone.GOOD else RTone.PLAIN),
            RMetric("Новых", "$nNew", if (nNew > 0) RTone.WARN else RTone.MUTED), RMetric("Шлюз", lan.gateway ?: "—"))
        val order = listOf(DeviceKind.ROUTER) + DeviceKind.groupOrder
        val counts = order.map { k -> k to online.count { it.kind == k } }.filter { it.second > 0 }
        if (counts.size > 1) r.chart(RChart("Устройства по типам", "шт.", listOf(RSeries("", counts.map { it.second.toDouble() })),
            counts.map { it.first.title.take(14) }, bars = true))
        for (k in order) {
            val items = all.filter { it.kind == k }
            if (items.isEmpty()) continue
            r.heading(k.title, "${items.size} шт.")
            r.table(listOf("Имя", "IP", "MAC", "Производитель", "Почему этот тип", "Состояние"), items.map { d ->
                listOf(cell(d.name.ifEmpty { "—" }), cell(d.ip, mono = true), cell(d.mac ?: "—", mono = true), cell(d.vendor), cell(d.reason, RTone.MUTED),
                    if (d.online) cell(if (d.isNew) "в сети, новое" else "в сети", if (d.isNew) RTone.WARN else RTone.GOOD) else cell("не в сети", RTone.MUTED))
            })
        }
        return r
    }
}

@Composable
fun NetMapScreen(s: NetMapState) {
    val all = s.devices()
    val online = all.filter { it.online }
    val line = MaterialTheme.colorScheme.outlineVariant
    s.lan.editing?.let { DeviceInfoDialog(s.lan, it) }
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Row(Modifier.weight(1f).clickable { s.showOffline = !s.showOffline }, verticalAlignment = Alignment.CenterVertically) {
                Checkbox(s.showOffline, { s.showOffline = it })
                Text("Показывать не в сети", style = MaterialTheme.typography.bodyMedium)
            }
            RunButton(s.running, { s.start() }, { s.stop() }, "Скан")
        }
        if (s.running) LinearProgressIndicator(Modifier.fillMaxWidth())
        Text(s.status, style = MaterialTheme.typography.bodySmall)
        StatRow {
            StatCard("В сети", if (online.isEmpty()) "—" else "${online.size}", Modifier.weight(1f))
            StatCard("Тип определён", if (online.isEmpty()) "—" else "${online.count { it.kind != DeviceKind.OTHER }} из ${online.size}", Modifier.weight(1f))
        }
        StatRow {
            val n = online.count { it.isNew }
            StatCard("Новых", if (online.isEmpty()) "—" else "$n", Modifier.weight(1f), if (n > 0) Orange else Color.Unspecified)
            StatCard("Не в сети (известные)", "${s.lan.history.keys.count { k -> s.lan.hosts.none { it.historyKey == k } }}", Modifier.weight(1f))
        }
        if (all.isEmpty()) return@Column

        val router = online.firstOrNull { it.kind == DeviceKind.ROUTER }
        // Ствол дерева слева: Интернет → роутер → группы
        Column(Modifier.drawBehind {
            val x = 20.dp.toPx()
            drawLine(line, Offset(x, 30.dp.toPx()), Offset(x, size.height - 30.dp.toPx()), strokeWidth = 2.dp.toPx())
        }, verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Node(Icons.Filled.Public, "Интернет", "внешняя сеть", null, s)
            Node(DeviceKind.ROUTER.icon, router?.name?.ifEmpty { null } ?: "Роутер",
                router?.let { listOf(it.ip, it.vendor).filter { v -> v.isNotEmpty() }.joinToString(" · ") } ?: (s.lan.gateway ?: "шлюз не найден"), router, s)
            for (k in DeviceKind.groupOrder) {
                val items = all.filter { it.kind == k }
                if (items.isEmpty()) continue
                Row {
                    Box(Modifier.width(36.dp).height(26.dp).drawBehind {
                        drawLine(line, Offset(20.dp.toPx(), size.height), Offset(size.width, size.height), strokeWidth = 2.dp.toPx())
                    })
                    Group(k, items, s, Modifier.weight(1f))
                }
            }
        }
        Text(
            "Тип определяется по шлюзу, имени в сети, производителю (по MAC, если Android его показывает) и открытым портам. " +
                "Нажмите на устройство, чтобы задать имя и тип вручную.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@Composable
private fun Node(icon: ImageVector, title: String, sub: String, d: MapDevice?, s: NetMapState) {
    var menu by remember { mutableStateOf(false) }
    Box {
        if (d != null) DeviceMenu(menu, { menu = false }, d.ip, d.mac, d.name, onEdit = editAction(d, s))
        Row(
            Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.surfaceVariant, RoundedCornerShape(12.dp))
                .clickable(enabled = d != null) { menu = true }.padding(10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(Modifier.size(28.dp).background(MaterialTheme.colorScheme.primary, RoundedCornerShape(8.dp)), contentAlignment = Alignment.Center) {
                Icon(icon, null, tint = MaterialTheme.colorScheme.onPrimary, modifier = Modifier.size(18.dp))
            }
            Spacer(Modifier.width(10.dp))
            Column {
                Text(title, fontWeight = FontWeight.SemiBold)
                Text(sub, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

private fun editAction(d: MapDevice, s: NetMapState): (() -> Unit)? = when {
    d.host?.via == "self" -> null
    d.host != null -> ({ s.lan.edit(d.host) })
    d.known != null -> ({ s.lan.edit(d.known) })
    else -> null
}

@Composable
private fun Group(k: DeviceKind, items: List<MapDevice>, s: NetMapState, modifier: Modifier) {
    Column(modifier.background(MaterialTheme.colorScheme.surfaceVariant, RoundedCornerShape(12.dp)).padding(10.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(k.icon, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(18.dp))
            Text("  ${k.title}", fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
            Text("${items.size}", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        items.forEach { d ->
            var menu by remember { mutableStateOf(false) }
            Box {
                DeviceMenu(menu, { menu = false }, d.ip, d.mac, d.name, onEdit = editAction(d, s))
                Row(Modifier.fillMaxWidth().clickable { menu = true }.padding(vertical = 5.dp), verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.size(8.dp).background(if (d.online) Green else Color.Gray, CircleShape))
                    Column(Modifier.padding(start = 8.dp).weight(1f)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(d.name.ifEmpty { d.vendor.ifEmpty { "Без имени" } }, maxLines = 1, modifier = Modifier.weight(1f, fill = false))
                            if (d.isNew) Text("  Новое", color = Orange, style = MaterialTheme.typography.labelMedium)
                        }
                        Text(d.ip + if (d.reason == "задан вручную" || d.reason == d.name) "" else "  · ${d.reason}", fontFamily = Mono,
                            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
                        d.note?.let { Text("📝 $it", style = MaterialTheme.typography.bodySmall, maxLines = 2) }
                    }
                }
            }
        }
    }
}
