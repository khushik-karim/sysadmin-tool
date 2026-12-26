package local.sysadmintool.tools

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.os.Build
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import local.sysadmintool.core.RTone
import local.sysadmintool.core.Report
import local.sysadmintool.core.cell
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.KV
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.SectionCard
import java.net.Inet4Address

/**
 * Сервер DHCP, который выдал адрес этому телефону. Опросить все серверы сети Android не даёт:
 * ответы приходят на порт 68, а порты ниже 1024 программам закрыты.
 */
class DhcpState(private val ctx: Context) {
    data class Info(val server: String, val ip: String, val prefix: Int, val gateway: String, val dns: List<String>, val domain: String, val lease: Int)

    var info by mutableStateOf<Info?>(null); private set
    var error by mutableStateOf(""); private set

    @Suppress("DEPRECATION")
    fun refresh() {
        info = null; error = ""
        val cm = ctx.getSystemService(ConnectivityManager::class.java)
        // При включённом VPN активной считается его сеть, поэтому ищем саму Wi-Fi или кабель.
        val net = cm.allNetworks.firstOrNull { n ->
            cm.getNetworkCapabilities(n)?.let { !it.hasTransport(NetworkCapabilities.TRANSPORT_VPN) && (it.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || it.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) } == true
        }
        val lp = net?.let { cm.getLinkProperties(it) } ?: run { error = "Телефон не подключён к Wi-Fi или кабелю. В мобильной сети адрес выдаёт оператор."; return }
        val a = lp.linkAddresses.firstOrNull { it.address is Inet4Address }
        val wifi = cm.getNetworkCapabilities(net)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
        val d = if (wifi) ctx.applicationContext.getSystemService(WifiManager::class.java)?.dhcpInfo else null
        val server = (if (Build.VERSION.SDK_INT >= 30) lp.dhcpServerAddress?.hostAddress else null)
            ?: d?.serverAddress?.takeIf { it != 0 }?.let { v -> (0..3).joinToString(".") { "${v shr (8 * it) and 255}" } } ?: ""
        info = Info(server, a?.address?.hostAddress ?: "", a?.prefixLength ?: 0,
            lp.routes.firstOrNull { it.isDefaultRoute && it.gateway is Inet4Address }?.gateway?.hostAddress ?: "",
            lp.dnsServers.mapNotNull { it.hostAddress }, lp.domains ?: "", d?.leaseDuration ?: 0)
    }

    fun rows(i: Info) = listOf("Сервер DHCP" to i.server, "Адрес телефона" to if (i.ip.isEmpty()) "" else "${i.ip}/${i.prefix}", "Шлюз" to i.gateway, "DNS" to i.dns.joinToString(", "),
        "Аренда" to leaseText(i.lease), "Домен" to i.domain).filter { it.second.isNotEmpty() }

    fun notes(i: Info): List<Pair<RTone, String>> = buildList {
        when {
            i.server.isEmpty() -> add(RTone.WARN to "Сервер DHCP не указан: скорее всего, адрес задан в телефоне вручную.")
            i.gateway.isEmpty() -> add(RTone.WARN to "Сервер ${i.server} не сообщил шлюз, выхода в интернет не будет.")
            i.server == i.gateway -> add(RTone.GOOD to "Адрес выдал сам роутер, ${i.server}. Так и должно быть в домашней сети.")
            else -> add(RTone.PLAIN to "Адрес выдал ${i.server}, а шлюз — ${i.gateway}. В офисной сети с отдельным сервером это нормально. В домашней проверьте, что это за устройство: возможно, в сети второй роутер.")
        }
        if (i.server.isNotEmpty() && i.lease in 1..599) add(RTone.WARN to "Очень короткая аренда (${leaseText(i.lease)}): при перебоях роутера телефон быстро потеряет адрес.")
    }

    fun report(): Report {
        val i = info ?: return Report.EMPTY
        val r = Report("Сервер, выдавший адрес телефону")
        r.notes(notes(i) + (RTone.PLAIN to LIMIT)); r.pairs(rows(i).map { it.first to cell(it.second) })
        return r
    }

    companion object {
        const val LIMIT = "Android не разрешает программам опросить все серверы DHCP в сети, поэтому лишний сервер отсюда не виден. Для полной проверки откройте этот инструмент на компьютере с macOS или Windows в той же сети."

        fun leaseText(s: Int): String {
            if (s == 0) return ""
            if (s < 0) return "бессрочно"
            return listOf(s / 86400 to "д", s % 86400 / 3600 to "ч", s % 3600 / 60 to "мин").filter { it.first > 0 }.joinToString(" ") { "${it.first} ${it.second}" }.ifEmpty { "$s с" }
        }
    }
}

@Composable
fun DhcpScreen(s: DhcpState) {
    LaunchedEffect(Unit) { s.refresh() }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Button({ s.refresh() }) { Text("Обновить") }
        if (s.error.isNotEmpty()) Text(s.error, color = Orange)
        s.info?.let { i ->
            s.notes(i).forEach { (t, text) -> Text(text, color = when (t) { RTone.GOOD -> Green; RTone.WARN -> Orange; RTone.BAD -> Red; else -> Color.Unspecified }) }
            SectionCard("Кто выдал адрес") { s.rows(i).forEach { KV(it.first, it.second) } }
        }
        Text(DhcpState.LIMIT, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}
