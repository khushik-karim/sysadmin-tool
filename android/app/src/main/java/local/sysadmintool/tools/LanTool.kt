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
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.ui.text.font.FontWeight
import local.sysadmintool.core.DeviceKind
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.TextButton
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.History
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.Color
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
import local.sysadmintool.core.DeviceMenu
import local.sysadmintool.core.LanWatch
import local.sysadmintool.core.Prefs
import local.sysadmintool.core.rememberNotificationRequest
import local.sysadmintool.ui.ChoiceRow
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import local.sysadmintool.core.Backup
import local.sysadmintool.ui.Orange
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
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
) {
    /** Ключ истории: MAC, если он известен (Android ≤ 9), иначе IP-адрес. */
    val historyKey get() = mac?.lowercase() ?: ip
}

/** Устройство, которое уже встречалось в сети. */
data class KnownDevice(
    val key: String, val ip: String, val mac: String?, val name: String?, val first: Long, val last: Long,
    /** Своё имя, заметка и тип, заданные вручную (хранятся только на этом устройстве). */
    val label: String? = null, val note: String? = null, val kind: String? = null,
) {
    val display get() = label ?: name
}

/**
 * Android 10+ не даёт приложениям читать таблицу ARP (/proc/net/arp, ip neigh), поэтому
 * узлы ищем активно: TCP-пробы на типовые порты (ответ RST «connection refused» тоже
 * значит, что узел жив) и ping. MAC виден только на старых версиях Android.
 */
class LanState private constructor(private val ctx: Context, private val scope: CoroutineScope) {
    companion object {
        /** Одно на программу: историю пополняет и поиск новых устройств в фоне. */
        @android.annotation.SuppressLint("StaticFieldLeak")   // хранится только контекст приложения
        private var instance: LanState? = null
        fun get(ctx: Context): LanState = instance ?: LanState(ctx.applicationContext, CoroutineScope(kotlinx.coroutines.SupervisorJob() + Dispatchers.Main.immediate)).also { instance = it }
    }

    var subnet by mutableStateOf("")
    var selfIp by mutableStateOf<String?>(null)
    var gateway by mutableStateOf<String?>(null)
    var running by mutableStateOf(false)
    var done by mutableIntStateOf(0)
    var total by mutableIntStateOf(0)
    var status by mutableStateOf("")
    val hosts = mutableStateListOf<LanHost>()
    private var job: Job? = null
    private val prefs = Prefs(ctx)
    val history = mutableStateMapOf<String, KnownDevice>().apply {
        prefs.objects("lan.history")?.forEach { o ->
            val k = KnownDevice(o.getString("key"), o.getString("ip"), o.optString("mac").ifEmpty { null },
                o.optString("name").ifEmpty { null }, o.getLong("first"), o.getLong("last"),
                o.optString("label").ifEmpty { null }, o.optString("note").ifEmpty { null }, o.optString("kind").ifEmpty { null })
            put(k.key, k)
        }
    }
    /** Новые устройства в этом запуске приложения. */
    val newKeys = mutableStateListOf<String>()
    var showHistory by mutableStateOf(false)
    val watch get() = LanWatch.get(ctx)

    fun isNew(h: LanHost) = h.historyKey in newKeys

    private fun saveHistory() = prefs.setObjects("lan.history", history.values.map {
        JSONObject().put("key", it.key).put("ip", it.ip).put("mac", it.mac ?: "").put("name", it.name ?: "")
            .put("first", it.first).put("last", it.last)
            .put("label", it.label ?: "").put("note", it.note ?: "").put("kind", it.kind ?: "")
    })

    /** Устройство, которое сейчас редактируется (окно «Имя, заметка и тип»). */
    var editing by mutableStateOf<KnownDevice?>(null)

    fun label(key: String) = history[key]?.label
    fun note(key: String) = history[key]?.note

    /** Открывает редактор; запись в истории создаётся, если её ещё нет. */
    fun edit(h: LanHost) {
        val now = System.currentTimeMillis()
        editing = history[h.historyKey] ?: KnownDevice(h.historyKey, h.ip, h.mac, h.name, now, now)
    }

    fun edit(d: KnownDevice) { editing = d }

    fun saveInfo(d: KnownDevice, label: String, note: String, kind: DeviceKind?) {
        val cur = history[d.key] ?: d
        history[d.key] = cur.copy(
            label = label.trim().take(80).ifEmpty { null }, note = note.trim().take(500).ifEmpty { null }, kind = kind?.key,
        )
        saveHistory()
        editing = null
    }

    /** Первое сканирование только наполняет историю; дальше незнакомые устройства помечаются «Новое». */
    private fun remember() {
        val firstRun = history.isEmpty()
        val now = System.currentTimeMillis()
        for (h in hosts) {
            if (h.via == "self") continue
            val k = h.historyKey
            val old = history[k]
            val name = h.name ?: h.tag?.takeIf { it != "шлюз" }
            history[k] = old?.copy(ip = h.ip, mac = h.mac ?: old.mac, name = name ?: old.name, last = now)
                ?: KnownDevice(k, h.ip, h.mac, name, now, now).also { if (!firstRun && k !in newKeys) newKeys += k }
        }
        saveHistory()
    }

    fun backupDevices() = history.values.map {
        Backup.Device(Backup.mac(it.mac).orEmpty(), it.ip, it.name.orEmpty(), it.label, it.note, it.kind, it.first, it.last)
    }

    /** Устройства из резервной копии. Android 10+ не показывает MAC, поэтому там узнаём их по IP. */
    fun merge(list: List<Backup.Device>): String {
        val byIp = android.os.Build.VERSION.SDK_INT >= 29
        var added = 0; var updated = 0; var same = 0; var lost = 0
        val seen = HashSet<String>()
        for (d in list) {
            val key = (if (byIp) d.ip else d.mac.ifEmpty { d.ip }).ifEmpty { null }
            // Один IP мог принадлежать разным устройствам: в файле первым идёт последнее из них.
            if (key == null || !seen.add(key)) { lost++; continue }
            val old = history[key]
            if (old == null) {
                history[key] = KnownDevice(key, d.ip.ifEmpty { d.mac }, d.mac.ifEmpty { null }, d.name.ifEmpty { null }, d.first, d.last, d.label, d.note, d.kind)
                added++
            } else {
                val k = old.copy(mac = old.mac ?: d.mac.ifEmpty { null }, label = d.label ?: old.label, note = d.note ?: old.note, kind = d.kind ?: old.kind)
                if (k == old) same++ else { history[key] = k; updated++ }
            }
        }
        saveHistory()
        return Backup.summary(added, updated, same, lost)
    }

    fun forget(key: String) { history.remove(key); newKeys.remove(key); saveHistory() }
    fun clearHistory() { history.clear(); newKeys.clear(); saveHistory() }

    fun report(): Report {
        if (hosts.isEmpty()) return Report.EMPTY
        val r = Report("Подсеть $subnet")
        val newCount = hosts.count { isNew(it) }
        r.metrics(RMetric("Устройств", "${hosts.size}"), RMetric("Новых", "$newCount", if (newCount > 0) RTone.WARN else RTone.MUTED),
            RMetric("Известно за всё время", "${history.size}"))
        r.text(status)
        val ms = hosts.map { it.ms }
        if (ms.count { it != null } > 1) r.chart(RChart("Время отклика", "мс", listOf(RSeries("", ms)), hosts.map { it.ip.substringAfterLast('.') }, bars = hosts.size <= 40))
        val withNotes = hosts.any { note(it.historyKey) != null }
        r.table(listOf("IP", "Имя", "MAC", ">Отклик", "Открытые порты", "Отметка") + if (withNotes) listOf("Заметка") else emptyList(), hosts.map { h ->
            listOf(cell(h.ip, mono = true), cell(listOfNotNull(h.tag, label(h.historyKey) ?: h.name).joinToString("\n")), cell(h.mac ?: "—", mono = true),
                cell(msText(h.ms), latencyTone(h.ms)), cell(h.openPorts.joinToString(", ")), cell(if (isNew(h)) "новое" else "", if (isNew(h)) RTone.WARN else RTone.PLAIN)) +
                if (withNotes) listOf(cell(note(h.historyKey) ?: "", RTone.MUTED)) else emptyList()
        })
        return r
    }

    private var ownIps = emptySet<String>()

    /** Проверка сети в фоне: экран не меняется, своё устройство не возвращается. */
    suspend fun sweep(first: Long, last: Long, self: String): List<LanHost> = kotlinx.coroutines.coroutineScope {
        ownIps = NetInfo.interfaces().flatMap { i -> i.ipv4.map { it.address } }.toSet()
        val sem = Semaphore(64)
        val found = (first..last).map { n -> async(Dispatchers.IO) { sem.withPermit { IPv4.str(n).takeIf { it != self }?.let { probe(it, n) } } } }.awaitAll().filterNotNull().filter { it.via != "self" }
        val arp = withContext(Dispatchers.IO) { readArp() }
        found.map { h -> async(Dispatchers.IO) { h.copy(name = reverse(h.ip), mac = arp[h.ip]) } }.awaitAll()
    }

    private fun reverse(ip: String): String? = try { InetAddress.getByName(ip).canonicalHostName.takeIf { it != ip } } catch (_: Exception) { null }

    /** Устройства, найденные в фоне: обновляет историю и возвращает незнакомые. mark — отметить их «Новое». */
    fun absorb(list: List<LanHost>, mark: Boolean): List<KnownDevice> {
        local.sysadmintool.core.IPPlan.get(ctx).observe(list.map { local.sysadmintool.core.IPPlan.Seen(it.ip, it.mac, it.name) })
        val now = System.currentTimeMillis(); val fresh = ArrayList<KnownDevice>()
        // Без MAC знакомое устройство с новым IP узнаём по имени в DNS.
        val names = history.values.mapNotNull { it.name?.lowercase() }.toSet()
        for (h in list) {
            val k = h.historyKey; val old = history[k]
            if (old != null) { history[k] = old.copy(ip = h.ip, mac = h.mac ?: old.mac, name = h.name ?: old.name, last = now); continue }
            val d = KnownDevice(k, h.ip, h.mac, h.name, now, now)
            history[k] = d
            if (h.mac == null && h.name?.lowercase() in names) continue
            fresh += d
            if (mark && k !in newKeys) newKeys += k
        }
        saveHistory()
        return fresh
    }

    private val probePorts = listOf(80, 443, 22, 445, 139, 62078, 8080, 554, 5000, 7000, 9100, 3389)

    fun detect() {
        val a = NetInfo.active(ctx)
        ownIps = NetInfo.interfaces().flatMap { i -> i.ipv4.map { it.address } }.toSet()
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
                    val name = reverse(h.ip)
                    withContext(Dispatchers.Main) {
                        val i = hosts.indexOfFirst { it.ip == h.ip }
                        if (i >= 0) hosts[i] = hosts[i].copy(name = name, mac = arp[h.ip])
                    }
                }
            }
            named.forEach { it.join() }
            remember()
            local.sysadmintool.core.IPPlan.get(ctx).observe(hosts.map { local.sysadmintool.core.IPPlan.Seen(it.ip, it.mac, it.name) })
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
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(s.status, style = MaterialTheme.typography.bodySmall, modifier = Modifier.weight(1f))
            if (s.newKeys.isNotEmpty()) Text("новых: ${s.newKeys.size}  ", color = Orange, style = MaterialTheme.typography.labelMedium)
            TextButton(onClick = { s.showHistory = true }) {
                Icon(Icons.Filled.History, null); Text(" История (${s.history.size})")
            }
        }
        val watch = s.watch; val ask = rememberNotificationRequest { }
        ChoiceRow("О новых", LanWatch.SCHEDULES.map { it to LanWatch.title(it) }, watch.every) { watch.change(it); if (it > 0) ask() }
        if (watch.every > 0) {
            Text(watch.status, style = MaterialTheme.typography.bodySmall, color = if (watch.elsewhere) Orange else MaterialTheme.colorScheme.onSurfaceVariant)
            if (watch.elsewhere) TextButton({ watch.follow() }) { Text("Следить за этой сетью") }
            else Text("Проверяем сеть, пока программа открыта или включён «Мониторинг» с работой в фоне", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (s.showHistory) LanHistoryDialog(s)
        s.editing?.let { DeviceInfoDialog(s, it) }

        SectionCard(modifier = Modifier.weight(1f, fill = false)) {
            LazyColumn {
                items(s.hosts, key = { it.ip }) { h ->
                    var menu by remember { mutableStateOf(false) }
                    Box {
                    val label = s.label(h.historyKey)
                    val note = s.note(h.historyKey)
                    DeviceMenu(menu, { menu = false }, h.ip, h.mac, label ?: h.name, onEdit = if (h.via == "self") null else ({ s.edit(h) }))
                    Column(Modifier.fillMaxWidth().clickable { menu = true }.padding(vertical = 6.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text("● ", color = Green)
                            Text(h.ip, fontFamily = Mono)
                            Text(label?.let { "  $it" } ?: "", fontWeight = FontWeight.Medium, maxLines = 1, modifier = Modifier.weight(1f))
                            if (s.isNew(h)) Text("Новое  ", color = Orange, style = MaterialTheme.typography.labelMedium)
                            h.tag?.let { Text(it, color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.labelMedium) }
                            Text(
                                if (h.via == "self") "" else "  ${h.ms?.fmt(0) ?: "?"} мс",
                                fontFamily = Mono, style = MaterialTheme.typography.bodySmall,
                            )
                        }
                        val extra = listOfNotNull(
                            h.name,
                            note?.let { "📝 $it" },
                            h.mac?.let { m -> local.sysadmintool.core.Oui.describe(m).let { v -> if (v.isEmpty()) m else "$m ($v)" } },
                            h.openPorts.takeIf { it.isNotEmpty() }?.joinToString(prefix = "порты: ") { p -> "$p" + (Ports.common[p]?.let { " $it" } ?: "") },
                        )
                        if (extra.isNotEmpty()) Text(
                            extra.joinToString("  ·  "), style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(start = 18.dp),
                        )
                    }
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
            "Нажмите на устройство — своё имя, тип, заметка и действия. Android 10+ не даёт приложениям видеть MAC-адреса соседей, поэтому история ведётся по IP; устройства без открытых портов, не отвечающие на ping, могут не найтись.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@Composable
private fun LanHistoryDialog(s: LanState) {
    val df = remember { SimpleDateFormat("d MMM HH:mm", Locale("ru")) }
    var confirm by remember { mutableStateOf(false) }
    val online = s.hosts.map { it.historyKey }.toSet()
    AlertDialog(
        onDismissRequest = { s.showHistory = false },
        title = { Text("История устройств (${s.history.size})") },
        // нажатие на устройство — своё имя, тип и заметка
        text = {
            LazyColumn(Modifier.heightIn(max = 460.dp)) {
                items(s.history.values.sortedByDescending { it.last }, key = { it.key }) { d ->
                    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.clickable { s.edit(d) }.padding(vertical = 4.dp)) {
                        Text("● ", color = if (d.key in online) Green else Color.Gray)
                        Column(Modifier.weight(1f)) {
                            Text(d.display ?: d.ip, style = MaterialTheme.typography.bodyMedium, fontWeight = if (d.label != null) FontWeight.Medium else null)
                            d.note?.let { Text("📝 $it", style = MaterialTheme.typography.bodySmall, maxLines = 2) }
                            Text(
                                listOfNotNull(
                                    listOfNotNull(d.ip.takeIf { d.display != null }, d.mac).joinToString(" · ").ifEmpty { null },
                                    "впервые ${df.format(Date(d.first))}, последний раз ${df.format(Date(d.last))}",
                                ).joinToString("\n"),
                                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        IconButton(onClick = { s.forget(d.key) }) { Icon(Icons.Filled.Delete, "Забыть", tint = Color.Gray) }
                    }
                    HorizontalDivider()
                }
                if (s.history.isEmpty()) item { Text("История пуста: она начнётся после первого сканирования.") }
            }
        },
        confirmButton = { TextButton(onClick = { s.showHistory = false }) { Text("Готово") } },
        dismissButton = {
            if (confirm) TextButton(onClick = { s.clearHistory(); confirm = false }) { Text("Точно очистить?", color = Orange) }
            else TextButton(onClick = { confirm = true }, enabled = s.history.isNotEmpty()) { Text("Очистить") }
        },
    )
}

/** Своё имя, тип и заметка устройства. */
@Composable
fun DeviceInfoDialog(s: LanState, d: KnownDevice) {
    var label by remember(d.key) { mutableStateOf(d.label ?: "") }
    var note by remember(d.key) { mutableStateOf(d.note ?: "") }
    var kind by remember(d.key) { mutableStateOf(DeviceKind.parse(d.kind)) }
    var kindMenu by remember { mutableStateOf(false) }
    AlertDialog(
        onDismissRequest = { s.editing = null },
        title = { Text("Устройство") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    listOfNotNull(
                        "IP: ${d.ip}", d.mac?.let { "MAC: $it" },
                        d.mac?.let { local.sysadmintool.core.Oui.describe(it) }?.takeIf { it.isNotEmpty() }?.let { "Производитель: $it" },
                        d.name?.let { "Имя в сети: $it" },
                    ).joinToString("\n"),
                    style = MaterialTheme.typography.bodySmall, fontFamily = Mono,
                )
                OutlinedTextField(label, { label = it.take(80) }, singleLine = true, label = { Text("Своё имя") },
                    placeholder = { Text("например, Принтер бухгалтерии") }, modifier = Modifier.fillMaxWidth())
                Box {
                    OutlinedButton(onClick = { kindMenu = true }, modifier = Modifier.fillMaxWidth()) {
                        Text("Тип: " + (kind?.single ?: "определять автоматически"))
                    }
                    DropdownMenu(kindMenu, { kindMenu = false }) {
                        DropdownMenuItem(text = { Text("Определять автоматически") }, onClick = { kind = null; kindMenu = false })
                        DeviceKind.entries.forEach { k ->
                            DropdownMenuItem(text = { Text(k.single) }, leadingIcon = { Icon(k.icon, null) }, onClick = { kind = k; kindMenu = false })
                        }
                    }
                }
                OutlinedTextField(note, { note = it.take(500) }, label = { Text("Заметка") }, minLines = 2, maxLines = 5,
                    placeholder = { Text("где стоит, кто отвечает, инвентарный номер…") }, modifier = Modifier.fillMaxWidth())
                Text("Имя, тип и заметка видны в сканере LAN, на карте сети и в отчётах. Хранятся только на этом устройстве.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        },
        confirmButton = { TextButton(onClick = { s.saveInfo(d, label, note, kind) }) { Text("Сохранить") } },
        dismissButton = { TextButton(onClick = { s.editing = null }) { Text("Отмена") } },
    )
}
