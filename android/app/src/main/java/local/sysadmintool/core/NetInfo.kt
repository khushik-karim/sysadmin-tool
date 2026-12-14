package local.sysadmintool.core

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.NetworkCapabilities
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.net.Inet4Address
import java.net.Inet6Address
import java.net.NetworkInterface
import java.net.URL

data class IfAddr4(val address: String, val prefix: Int)

data class NetIface(
    val name: String,
    val isUp: Boolean,
    val isLoopback: Boolean,
    val mac: String?,
    val ipv4: List<IfAddr4>,
    val ipv6: List<String>,
)

data class ActiveNetwork(
    val iface: String?,
    val transport: String,
    val gateway: String?,
    val dns: List<String>,
    val domains: String?,
    val ipv4: IfAddr4?,
)

object NetInfo {
    fun interfaces(): List<NetIface> = try {
        NetworkInterface.getNetworkInterfaces().toList().map { ni ->
            val v4 = ni.interfaceAddresses.filter { it.address is Inet4Address }
                .map { IfAddr4(it.address.hostAddress ?: "", it.networkPrefixLength.toInt()) }
            val v6 = ni.inetAddresses.toList().filterIsInstance<Inet6Address>()
                .map { it.hostAddress ?: "" }
            // С Android 10 реальный MAC недоступен приложениям — getHardwareAddress вернёт null
            val mac = try { ni.hardwareAddress?.joinToString(":") { String.format("%02x", it) } } catch (e: Exception) { null }
            NetIface(ni.name, ni.isUp, ni.isLoopback, mac, v4, v6)
        }.sortedWith(compareBy({ !it.isUp }, { it.isLoopback }, { it.name }))
    } catch (e: Exception) {
        emptyList()
    }

    fun active(ctx: Context): ActiveNetwork? {
        val cm = ctx.getSystemService(ConnectivityManager::class.java) ?: return null
        val net = cm.activeNetwork ?: return null
        val lp: LinkProperties = cm.getLinkProperties(net) ?: return null
        val caps = cm.getNetworkCapabilities(net)
        val transport = when {
            caps == null -> "?"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "Wi-Fi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "Мобильная сеть"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "Ethernet"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> "VPN"
            else -> "Другая"
        }
        val gw = lp.routes.firstOrNull { it.isDefaultRoute && it.gateway is Inet4Address }?.gateway?.hostAddress
            ?: lp.routes.firstOrNull { it.isDefaultRoute }?.gateway?.hostAddress
        val v4 = lp.linkAddresses.firstOrNull { it.address is Inet4Address }
            ?.let { IfAddr4(it.address.hostAddress ?: "", it.prefixLength) }
        return ActiveNetwork(
            iface = lp.interfaceName,
            transport = transport,
            gateway = gw,
            dns = lp.dnsServers.mapNotNull { it.hostAddress },
            domains = lp.domains,
            ipv4 = v4,
        )
    }

    suspend fun publicIP(v6: Boolean): String = withContext(Dispatchers.IO) {
        try {
            val c = URL(if (v6) "https://api64.ipify.org" else "https://api.ipify.org").openConnection()
            c.connectTimeout = 6000; c.readTimeout = 6000
            c.getInputStream().bufferedReader().readText().trim()
        } catch (e: Exception) {
            "недоступно"
        }
    }

    fun uptime(): String {
        val s = android.os.SystemClock.elapsedRealtime() / 1000
        val d = s / 86400; val h = s % 86400 / 3600; val m = s % 3600 / 60
        return if (d > 0) "$d д $h ч $m мин" else "$h ч $m мин"
    }
}
