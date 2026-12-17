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
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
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
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import local.sysadmintool.core.DeviceMenu
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.RunButton
import local.sysadmintool.ui.SectionCard
import local.sysadmintool.ui.StatCard
import local.sysadmintool.ui.StatRow
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.Inet4Address
import java.net.SocketTimeoutException
import java.net.URL
import kotlin.coroutines.resume

data class FoundService(
    val source: String,     // Bonjour / UPnP
    val name: String,
    val type: String,
    val host: String = "",
    val ip: String = "",
    val port: Int = 0,
    val details: String = "",
) {
    val id get() = "$source|$type|$name|$ip"
    val typeTitle get() = if (source == "UPnP") "UPnP-устройство" else ServiceNames.title(type)
    val webScheme get() = when {
        type.startsWith("_https.") -> "https"
        type.startsWith("_http.") || source == "UPnP" -> "http"
        else -> null
    }
}

object ServiceNames {
    val seeds = listOf(
        "_http._tcp", "_https._tcp", "_ssh._tcp", "_smb._tcp", "_afpovertcp._tcp", "_ipp._tcp", "_ipps._tcp",
        "_printer._tcp", "_pdl-datastream._tcp", "_uscan._tcp", "_airplay._tcp", "_raop._tcp", "_googlecast._tcp",
        "_spotify-connect._tcp", "_hap._tcp", "_companion-link._tcp", "_workstation._tcp", "_rfb._tcp", "_adisk._tcp",
        "_matter._tcp", "_mqtt._tcp", "_home-assistant._tcp", "_hue._tcp", "_sonos._tcp", "_esphomelib._tcp",
        "_amzn-wplay._tcp", "_androidtvremote2._tcp", "_device-info._tcp", "_ftp._tcp", "_webdav._tcp",
    )

    private val names = mapOf(
        "_http" to "Веб (HTTP)", "_https" to "Веб (HTTPS)", "_ssh" to "SSH", "_sftp-ssh" to "SFTP", "_smb" to "Общие файлы (SMB)",
        "_afpovertcp" to "Общие файлы (AFP)", "_ipp" to "Принтер (IPP)", "_ipps" to "Принтер (IPPS)", "_printer" to "Принтер (LPD)",
        "_pdl-datastream" to "Принтер (RAW 9100)", "_uscan" to "Сканер (eSCL)", "_scanner" to "Сканер",
        "_airplay" to "AirPlay", "_raop" to "AirPlay-аудио", "_googlecast" to "Chromecast / Google Cast",
        "_spotify-connect" to "Spotify Connect", "_hap" to "HomeKit", "_homekit" to "HomeKit", "_companion-link" to "Устройство Apple",
        "_device-info" to "Сведения об устройстве", "_workstation" to "Компьютер", "_rfb" to "Экран (VNC)",
        "_adisk" to "Time Machine", "_nfs" to "NFS", "_ftp" to "FTP", "_webdav" to "WebDAV", "_daap" to "Медиатека iTunes",
        "_matter" to "Matter", "_meshcop" to "Thread", "_mqtt" to "MQTT", "_home-assistant" to "Home Assistant",
        "_hue" to "Philips Hue", "_sonos" to "Sonos", "_esphomelib" to "ESPHome", "_amzn-wplay" to "Amazon Fire TV",
        "_androidtvremote2" to "Android TV", "_sleep-proxy" to "Bonjour Sleep Proxy", "_rdlink" to "Удалённый рабочий стол",
    )

    fun title(type: String): String {
        val key = type.trimStart('.').substringBefore('.')
        return names[key] ?: key.removePrefix("_")
    }
}

/** UPnP: M-SEARCH на 239.255.255.250:1900 и описание устройства по LOCATION (только с того же частного IP). */
object Ssdp {
    data class Reply(val ip: String, val headers: Map<String, String>)

    fun search(ctx: Context, ms: Long = 3500): List<Reply> {
        val wifi = ctx.applicationContext.getSystemService(WifiManager::class.java)
        val lock = wifi?.createMulticastLock("ssdp")?.apply { setReferenceCounted(false); acquire() }
        val out = mutableListOf<Reply>()
        try {
            DatagramSocket().use { sock ->
                sock.soTimeout = 300
                val msg = ("M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: ssdp:all\r\n" +
                    "USER-AGENT: Android UPnP/1.1 SysAdminTool/1.2\r\n\r\n").toByteArray()
                val dst = InetAddress.getByName("239.255.255.250")
                val end = System.currentTimeMillis() + ms
                sock.send(DatagramPacket(msg, msg.size, dst, 1900))
                var resent = false
                val buf = ByteArray(4096)
                while (System.currentTimeMillis() < end) {
                    if (!resent && System.currentTimeMillis() > end - ms / 2) { sock.send(DatagramPacket(msg, msg.size, dst, 1900)); resent = true }
                    val p = DatagramPacket(buf, buf.size)
                    try { sock.receive(p) } catch (e: SocketTimeoutException) { continue }
                    val headers = String(p.data, 0, p.length).split("\r\n").drop(1).mapNotNull { l ->
                        val c = l.indexOf(':'); if (c <= 0) null else l.substring(0, c).trim().uppercase() to l.substring(c + 1).trim()
                    }.toMap()
                    out += Reply(p.address.hostAddress ?: "", headers)
                }
            }
        } catch (_: Exception) {
        } finally {
            lock?.release()
        }
        return out
    }

    private fun isPrivate(ip: String): Boolean {
        val o = ip.split('.').mapNotNull { it.toIntOrNull() }
        if (o.size != 4) return false
        return o[0] == 10 || (o[0] == 172 && o[1] in 16..31) || (o[0] == 192 && o[1] == 168) || (o[0] == 169 && o[1] == 254)
    }

    fun describe(location: String, ip: String): Triple<String, String, Int>? = try {
        val u = URL(location)
        if (u.host != ip || !isPrivate(ip) || u.protocol !in listOf("http", "https")) null else {
            val c = u.openConnection() as HttpURLConnection
            c.connectTimeout = 3000; c.readTimeout = 3000
            val xml = c.inputStream.use { String(it.readNBytes(512_000)) }
            c.disconnect()
            fun tag(t: String) = Regex("<$t>([^<]*)</$t>").find(xml)?.groupValues?.get(1)?.trim().orEmpty()
            val type = tag("deviceType").split(':').dropLast(1).lastOrNull().orEmpty()
            val parts = listOf(tag("manufacturer"), tag("modelName"), tag("modelNumber")).filter { it.isNotEmpty() }.joinToString(" ")
            Triple(tag("friendlyName"), listOf(type, parts).filter { it.isNotEmpty() }.joinToString(" · "), if (u.port > 0) u.port else u.defaultPort)
        }
    } catch (e: Exception) { null }
}

class DiscoveryState(private val ctx: Context, private val scope: CoroutineScope) {
    val services = mutableStateListOf<FoundService>()
    var running by mutableStateOf(false)
    var status by mutableStateOf("")
    private var job: Job? = null
    private val nsd by lazy { ctx.getSystemService(NsdManager::class.java) }
    private val listeners = mutableListOf<NsdManager.DiscoveryListener>()
    private val browsed = mutableSetOf<String>()
    private val toResolve = Channel<NsdServiceInfo>(Channel.UNLIMITED)

    val deviceCount get() = services.map { it.ip.ifEmpty { it.host } }.toSet().size

    fun start() {
        if (running) return
        services.clear(); browsed.clear(); running = true
        status = "Поиск через Bonjour (mDNS) и UPnP…"
        job = scope.launch {
            val lock = ctx.applicationContext.getSystemService(WifiManager::class.java)?.createMulticastLock("mdns")
                ?.apply { setReferenceCounted(false); acquire() }
            try {
                browse("_services._dns-sd._udp")
                ServiceNames.seeds.forEach { browse(it) }
                // Резолв по одному: до Android 14 NsdManager не умеет несколько одновременно.
                val resolver = launch {
                    for (info in toResolve) resolve(info)?.let { add(it) }
                }
                launch(Dispatchers.IO) {
                    val replies = Ssdp.search(ctx)
                    replies.groupBy { it.headers["LOCATION"] ?: it.ip }.forEach { (loc, list) ->
                        val r = list.first()
                        val info = Ssdp.describe(loc, r.ip)
                        val server = r.headers["SERVER"].orEmpty()
                        val s = FoundService(
                            "UPnP", info?.first?.ifEmpty { null } ?: server.ifEmpty { "UPnP-устройство" }, "UPnP", "", r.ip,
                            info?.third ?: 0, info?.second?.ifEmpty { null } ?: server,
                        )
                        withContext(Dispatchers.Main) { add(s) }
                    }
                }
                delay(9000)
                resolver.cancel()
            } finally {
                stopBrowsing()
                lock?.release()
                running = false
                status = if (services.isEmpty()) "Ничего не найдено. Устройства ищутся только в той же сети Wi-Fi."
                else "Найдено сервисов: ${services.size} на $deviceCount устройствах"
            }
        }
    }

    fun stop() { job?.cancel() }

    private fun add(s: FoundService) {
        val i = services.indexOfFirst { it.id == s.id }
        if (i >= 0) services[i] = s else services += s
        services.sortWith(compareBy<FoundService> { ipNum(it.ip) }.thenBy { it.typeTitle })
        if (running) status = "Найдено сервисов: ${services.size}…"
    }

    private fun ipNum(ip: String) = ip.split('.').mapNotNull { it.toLongOrNull() }.takeIf { it.size == 4 }
        ?.fold(0L) { a, b -> a * 256 + b } ?: Long.MAX_VALUE

    private fun browse(type: String) {
        if (!browsed.add(type)) return
        val l = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(t: String) {}
            override fun onDiscoveryStopped(t: String) {}
            override fun onStartDiscoveryFailed(t: String, e: Int) {}
            override fun onStopDiscoveryFailed(t: String, e: Int) {}
            override fun onServiceLost(info: NsdServiceInfo) {}
            override fun onServiceFound(info: NsdServiceInfo) {
                if (type == "_services._dns-sd._udp") {
                    // Перечисление типов: name = "_http", type = "_tcp.local."
                    val proto = info.serviceType.trim('.').substringBefore('.')
                    if (info.serviceName.startsWith("_") && proto.startsWith("_")) {
                        scope.launch { browse("${info.serviceName}.$proto") }
                    }
                } else toResolve.trySend(info)
            }
        }
        try {
            nsd.discoverServices(type, NsdManager.PROTOCOL_DNS_SD, l)
            listeners += l
        } catch (_: Exception) {}
    }

    private fun stopBrowsing() {
        listeners.forEach { try { nsd.stopServiceDiscovery(it) } catch (_: Exception) {} }
        listeners.clear()
        while (toResolve.tryReceive().isSuccess) { /* очистить очередь */ }
    }

    @Suppress("DEPRECATION")
    private suspend fun resolve(info: NsdServiceInfo): FoundService? = withTimeoutOrNull(4000) {
        suspendCancellableCoroutine { cont ->
            try {
                nsd.resolveService(info, object : NsdManager.ResolveListener {
                    override fun onResolveFailed(i: NsdServiceInfo, e: Int) { if (cont.isActive) cont.resume(null) }
                    override fun onServiceResolved(i: NsdServiceInfo) = try {
                        val addr = if (Build.VERSION.SDK_INT >= 34) i.hostAddresses.firstOrNull { it is Inet4Address } ?: i.hostAddresses.firstOrNull() else i.host
                        // attributes — ArrayMap: копировать его entrySet нельзя (UnsupportedOperationException), только перебирать.
                        val pairs = mutableListOf<Pair<String, ByteArray?>>()
                        for (e in i.attributes) pairs += e.key to e.value
                        val txt = pairs.sortedBy { it.first }.take(8).joinToString("  ") { (k, v) ->
                            val s = v?.let { String(it).take(40) }.orEmpty(); if (s.isEmpty()) k else "$k=$s"
                        }
                        val type = i.serviceType.trim('.').removeSuffix(".local").let { if (it.startsWith("_")) it else "_$it" } + "."
                        val res = FoundService("Bonjour", i.serviceName, type, addr?.hostName?.takeIf { it != addr.hostAddress }.orEmpty(),
                            addr?.hostAddress.orEmpty(), i.port, txt)
                        if (cont.isActive) cont.resume(res) else Unit
                    } catch (e: Exception) {
                        if (cont.isActive) cont.resume(null) else Unit
                    }
                })
            } catch (e: Exception) { if (cont.isActive) cont.resume(null) }
        }
    }

    fun report(): Report {
        if (services.isEmpty()) return Report.EMPTY
        val r = Report("Bonjour и UPnP")
        val groups = services.groupBy { it.ip.ifEmpty { it.host } }
        r.metrics(RMetric("Устройств", "${groups.size}"), RMetric("Сервисов", "${services.size}"))
        r.text(status)
        val rows = mutableListOf<List<RCell>>()
        groups.forEach { (key, list) ->
            val host = list.firstOrNull { it.host.isNotEmpty() }?.host ?: ""
            list.sortedBy { it.typeTitle }.forEachIndexed { i, s ->
                rows += listOf(cell(if (i == 0) key + (if (host.isEmpty() || host == key) "" else "\n$host") else "", mono = true), cell(s.typeTitle, RTone.ACCENT),
                    cell(s.name), cell(if (s.port > 0) "${s.port}" else "—"), cell(s.source, RTone.MUTED), cell(s.details))
            }
        }
        r.table(listOf("Устройство", "Сервис", "Имя", ">Порт", "Источник", "Подробности"), rows)
        return r
    }
}

@Composable
fun DiscoveryScreen(s: DiscoveryState) {
    Column(Modifier.fillMaxSize().padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            RunButton(s.running, { s.start() }, { s.stop() }, "Найти сервисы")
            Text(s.status, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(start = 12.dp))
        }
        if (s.running) LinearProgressIndicator(Modifier.fillMaxWidth())
        StatRow {
            StatCard("Сервисов", "${s.services.size}", Modifier.weight(1f))
            StatCard("Устройств", "${s.deviceCount}", Modifier.weight(1f))
        }
        SectionCard(modifier = Modifier.weight(1f, fill = false)) {
            LazyColumn {
                items(s.services, key = { it.id }) { svc ->
                    var menu by remember { mutableStateOf(false) }
                    Box {
                        if (svc.ip.isNotEmpty()) DeviceMenu(menu, { menu = false }, svc.ip, name = svc.host.ifEmpty { svc.name }, port = svc.port, scheme = svc.webScheme)
                        Column(Modifier.fillMaxWidth().clickable(enabled = svc.ip.isNotEmpty()) { menu = true }.padding(vertical = 6.dp)) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text(svc.name, modifier = Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium, maxLines = 1)
                                Text(svc.typeTitle, color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.labelMedium)
                            }
                            Text(
                                listOf(if (svc.port > 0) "${svc.ip}:${svc.port}" else svc.ip, svc.host).filter { it.isNotEmpty() }.joinToString("  ·  "),
                                fontFamily = Mono, style = MaterialTheme.typography.bodySmall,
                            )
                            if (svc.details.isNotEmpty()) Text(
                                svc.details, style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2,
                            )
                        }
                    }
                    HorizontalDivider()
                }
            }
            if (s.services.isEmpty()) Text(
                if (s.running) "Поиск…" else "Нажмите «Найти сервисы»: принтеры, Chromecast, AirPlay, NAS, умный дом",
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Text(
            "Нажмите на сервис — действия. Поиск идёт около 9 секунд и видит только устройства в той же сети Wi-Fi.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}
