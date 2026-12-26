package local.sysadmintool.tools

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.wifi.WifiManager
import android.os.Build
import android.provider.Settings
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.RemoveCircleOutline
import androidx.compose.material.icons.filled.Error
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import local.sysadmintool.core.DnsClient
import local.sysadmintool.core.IcmpPinger
import local.sysadmintool.core.Inet
import local.sysadmintool.core.RTone
import local.sysadmintool.core.Report
import local.sysadmintool.core.cell
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.SectionCard
import java.net.ConnectException
import java.net.HttpURLConnection
import java.net.Inet4Address
import java.net.Inet6Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.ProxySelector
import java.net.Socket
import java.net.URI
import java.net.URL
import java.security.cert.CertificateException
import javax.net.ssl.SSLPeerUnverifiedException

/** «Не работает интернет»: одна кнопка, цепочка проверок и причина с советами. */
class InetState(private val ctx: Context, private val scope: CoroutineScope) {
    var facts by mutableStateOf<Inet.Facts?>(null); private set
    var running by mutableStateOf(false); private set
    private var job: Job? = null

    // Адреса разных компаний: недоступность одной ещё не значит, что интернета нет.
    private val hosts = listOf("1.1.1.1", "8.8.8.8", "9.9.9.9", "77.88.8.8")
    private val names = listOf("cloudflare.com", "google.com")
    // Страницы с заранее известным ответом: чужой ответ — признак страницы входа.
    private val plain = listOf("http://captive.apple.com/hotspot-detect.html" to "Success", "http://www.msftconnecttest.com/connecttest.txt" to "Microsoft Connect Test", "http://connectivitycheck.gstatic.com/generate_204" to "")
    private val sites = listOf("https://www.google.com/generate_204", "https://www.cloudflare.com/cdn-cgi/trace", "https://ya.ru/")

    fun start() {
        if (running) return
        running = true; facts = null
        job = scope.launch {
            try {
                val (first, dns) = withContext(Dispatchers.IO) { link() }
                facts = first
                if (!first.done) coroutineScope {
                    launch {
                        val r = if (first.gateway.isEmpty()) null else ping(first.gateway)
                        // Роутер может не отвечать на ping: тогда годится любой ответ по TCP, даже отказ.
                        val alive = r != null && (r.first != null || each(listOf(80, 443, 53)) { tcp(first.gateway, it, true) }.any { it })
                        facts = facts?.copy(gwDone = true, gwAlive = alive, gwMs = r?.first, gwLoss = r?.second ?: 0.0)
                    }
                    launch {
                        val open = async { each(hosts) { tcp(it, 443, false) } }
                        val best = hosts.take(3).map { async { ping(it) } }.awaitAll().filter { it.first != null }.minWithOrNull(compareBy({ it.second }, { it.first }))
                        val ok = open.await()
                        facts = facts?.copy(netDone = true, netOk = hosts.filterIndexed { i, _ -> ok[i] }, netMs = best?.first, netLoss = best?.second)
                    }
                    launch {
                        val pub = async { each(hosts.take(2)) { dnsQuery(it) } }
                        val sys = async { resolves() }
                        val own = each(dns) { dnsQuery(it) }
                        val p = pub.await().any { it != null }; val s = sys.await()
                        facts = facts?.copy(dnsDone = true, dns = dns.mapIndexed { i, d -> Inet.DnsAnswer(d, own[i]) }, resolve = s, pub = p)
                    }
                    launch {
                        val sys = async { site(false) }; val direct = async { site(true) }
                        val r = web(plain, Triple(false, "", null)) { plainCheck(it.first, it.second) }
                        val s = sys.await(); val d = direct.await()
                        facts = facts?.copy(webDone = true, clean = r.any { it.first }, portal = r.firstOrNull { it.second.isNotEmpty() }?.second ?: "", sys = s, direct = d,
                            // Дату берём ближайшую к нашей: иногда страница приходит из кэша со старой датой.
                            skew = r.mapNotNull { it.third }.minByOrNull { kotlin.math.abs(it) })
                    }
                }
            } finally { if (job == null || job?.isCancelled != true) running = false }
        }
    }

    fun stop() { job?.cancel(); running = false; facts = null }

    private suspend fun <I, T> each(items: List<I>, work: (I) -> T): List<T> = withContext(Dispatchers.IO) { items.map { async { work(it) } }.awaitAll() }

    /** Запросы к сайтам: у сайта бывает несколько адресов, и таймаут действует на каждый, поэтому общий срок — 7 секунд. */
    private suspend fun <I, T> web(items: List<I>, late: T, work: (I) -> T): List<T> {
        val r = items.map { i -> CompletableDeferred<T>().also { d -> Thread { d.complete(work(i)) }.start() } }
        withTimeoutOrNull(7000) { r.awaitAll() }
        return r.map { if (it.isCompleted) it.await() else late }
    }

    @Suppress("DEPRECATION")
    private fun link(): Pair<Inet.Facts, List<String>> {
        val cm = ctx.getSystemService(ConnectivityManager::class.java)
        val wm = ctx.applicationContext.getSystemService(WifiManager::class.java)
        val active = cm.activeNetwork
        fun has(n: android.net.Network?, t: Int) = n != null && cm.getNetworkCapabilities(n)?.hasTransport(t) == true
        val vpn = has(active, NetworkCapabilities.TRANSPORT_VPN)
        // Под VPN лежит обычная сеть: адрес, роутер и сигнал берём у неё.
        val net = if (active != null && !vpn) active else cm.allNetworks.filter { n ->
            cm.getNetworkCapabilities(n)?.let { it.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) && !it.hasTransport(NetworkCapabilities.TRANSPORT_VPN) } == true
        }.minByOrNull { if (has(it, NetworkCapabilities.TRANSPORT_CELLULAR)) 1 else 0 }
        val lp = net?.let { cm.getLinkProperties(it) }
            ?: return Inet.Facts(airplane = Settings.Global.getInt(ctx.contentResolver, Settings.Global.AIRPLANE_MODE_ON, 0) == 1, wifiOff = wm?.isWifiEnabled == false) to emptyList()
        val wifi = has(net, NetworkCapabilities.TRANSPORT_WIFI); val cell = has(net, NetworkCapabilities.TRANSPORT_CELLULAR)
        val use = active?.let { cm.getLinkProperties(it) } ?: lp
        val proxy = cm.defaultProxy
        return Inet.Facts(
            link = true, wifi = wifi, cell = cell, vpn = vpn,
            name = if (wifi) "Wi-Fi" else if (cell) "Мобильная сеть" else if (has(net, NetworkCapabilities.TRANSPORT_ETHERNET)) "Ethernet" else lp.interfaceName ?: "сеть",
            ip = lp.linkAddresses.firstOrNull { it.address is Inet4Address }?.address?.hostAddress ?: "",
            v6 = lp.linkAddresses.any { (it.address as? Inet6Address)?.hostAddress?.first()?.let { c -> c == '2' || c == '3' } == true },
            gateway = lp.routes.firstOrNull { it.isDefaultRoute && it.gateway is Inet4Address && it.gateway?.isAnyLocalAddress == false }?.gateway?.hostAddress ?: "",
            proxy = proxy?.let { if (it.pacFileUrl.toString().isNotEmpty()) "автонастройка" else "${it.host}:${it.port}" } ?: "",
            privateDns = if (Build.VERSION.SDK_INT >= 28) use.privateDnsServerName ?: "" else "",
            rssi = if (wifi) wm?.connectionInfo?.rssi?.takeIf { it in -120..-1 } else null,
        ) to use.dnsServers.filterIsInstance<Inet4Address>().mapNotNull { it.hostAddress }.take(4)
    }

    /** 10 запросов; если первые 4 без ответа, дальше не ждём. (медиана, потери %) */
    private suspend fun ping(ip: String): Pair<Double?, Double> = withContext(Dispatchers.IO) {
        val ok = mutableListOf<Double>(); var n = 0
        try {
            IcmpPinger(InetAddress.getByName(ip)).use { p ->
                while (n < 10 && !(n == 4 && ok.isEmpty())) {
                    try { p.ping(n + 1, 800)?.let { ok += it } } catch (_: android.system.ErrnoException) {}
                    n++; delay(120)
                }
            }
        } catch (_: java.io.IOException) {} catch (_: android.system.ErrnoException) {}
        if (ok.isEmpty()) null to 100.0 else ok.sorted()[ok.size / 2] to (n - ok.size) * 100.0 / n
    }

    private fun tcp(ip: String, port: Int, refusedOk: Boolean): Boolean = try {
        Socket().use { it.connect(InetSocketAddress(ip, port), 3000) }; true
    } catch (e: ConnectException) { refusedOk && e.message?.contains("ECONNREFUSED") == true } catch (e: Exception) { false }

    /** Время ответа сервера DNS в мс; две попытки по 2 с. Ошибка вместо адреса ответом не считается. */
    private fun dnsQuery(server: String): Double? = names.firstNotNullOfOrNull { n ->
        try {
            val t = System.nanoTime(); val r = DnsClient.query(n, "A", server, 2000)
            if (r.status == "NOERROR" && r.records.isNotEmpty()) (System.nanoTime() - t) / 1e6 else null
        } catch (e: Exception) { null }
    }

    /** Находит ли имена сама система; запрос не прервать, поэтому ждём не дольше 5 секунд. */
    private suspend fun resolves(): Boolean {
        val done = CompletableDeferred<Boolean>(); val left = java.util.concurrent.atomic.AtomicInteger(names.size)
        names.forEach { n ->
            Thread {
                val ok = try { InetAddress.getAllByName(n).isNotEmpty() } catch (e: Exception) { false }
                if (left.decrementAndGet() == 0 || ok) done.complete(ok)
            }.start()
        }
        return withTimeoutOrNull(5000) { done.await() } ?: false
    }

    /** (ответ ожидаемый, чья страница вместо него, на сколько секунд спешат часы) */
    private fun plainCheck(url: String, want: String): Triple<Boolean, String, Double?> = try {
        val c = URL(url).openConnection(Proxy.NO_PROXY) as HttpURLConnection
        c.connectTimeout = 6000; c.readTimeout = 6000; c.instanceFollowRedirects = false; c.useCaches = false
        try {
            val code = c.responseCode
            val skew = c.date.takeIf { it > 0 }?.let { (System.currentTimeMillis() - it) / 1000.0 }
            val body = if (code == 200) c.inputStream.use { s -> val b = ByteArray(65536); var n = 0; while (n < b.size) { val k = s.read(b, n, b.size - n); if (k < 0) break; n += k }; String(b, 0, n) } else ""
            when {
                if (want.isEmpty()) code == 204 else code == 200 && want in body -> Triple(true, "", skew)
                code >= 400 && code != 511 -> Triple(false, "", skew)
                else -> Triple(false, c.getHeaderField("Location")?.let { android.net.Uri.parse(it).host } ?: "с адресом ${c.url.host}", skew)
            }
        } finally { c.disconnect() }
    } catch (e: Exception) { Triple(false, "", null) }

    private suspend fun site(direct: Boolean): Inet.Site {
        val r = web(sites, Inet.Site.FAIL) { u ->
            try {
                // Прокси указываем явно: сам Android при сбое прокси молча пошёл бы напрямую, а браузер — нет.
                val via = if (direct) Proxy.NO_PROXY else ProxySelector.getDefault()?.select(URI(u))?.firstOrNull() ?: Proxy.NO_PROXY
                val c = URL(u).openConnection(via) as HttpURLConnection
                c.connectTimeout = 6000; c.readTimeout = 6000; c.instanceFollowRedirects = false; c.useCaches = false
                try { if (c.responseCode in 100..599) Inet.Site.OK else Inet.Site.FAIL } finally { c.disconnect() }
            } catch (e: Exception) {
                if (generateSequence<Throwable>(e) { it.cause }.take(6).any { it is CertificateException || it is SSLPeerUnverifiedException }) Inet.Site.CERT else Inet.Site.FAIL
            }
        }
        return r.min()
    }

    fun report(): Report {
        val f = facts ?: return Report.EMPTY
        val v = Inet.verdict(f) ?: return Report.EMPTY
        val r = Report(v.title)
        r.notes(listOf(tone(v.st) to v.text))
        r.heading("Что проверено"); r.pairs(Inet.steps(f).map { it.title to cell(it.text, tone(it.st)) })
        r.heading(adviceTitle(v)); r.table(listOf("№", "Действие"), v.advice.mapIndexed { i, a -> listOf(cell("${i + 1}"), cell(a)) })
        return r
    }

    companion object {
        fun tone(s: Inet.St) = when (s) { Inet.St.OK -> RTone.GOOD; Inet.St.WARN -> RTone.WARN; Inet.St.BAD -> RTone.BAD; else -> RTone.MUTED }
        fun adviceTitle(v: Inet.Verdict) = if (v.st == Inet.St.OK) "Если проблема осталась" else "Что сделать"
    }
}

@Composable
private fun color(s: Inet.St): Color = when (s) { Inet.St.OK -> Green; Inet.St.WARN -> Orange; Inet.St.BAD -> Red; else -> MaterialTheme.colorScheme.onSurfaceVariant }

@Composable
private fun StepIcon(s: Inet.St, size: Int) {
    if (s == Inet.St.WAIT) CircularProgressIndicator(Modifier.size(size.dp), strokeWidth = 2.dp)
    else Icon(when (s) { Inet.St.OK -> Icons.Filled.CheckCircle; Inet.St.WARN -> Icons.Filled.Warning; Inet.St.BAD -> Icons.Filled.Error; else -> Icons.Filled.RemoveCircleOutline }, null, Modifier.size(size.dp), color(s))
}

@Composable
fun InetScreen(s: InetState) {
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Button({ if (s.running) s.stop() else s.start() }) { Text(if (s.running) "Стоп" else "Найти причину") }
            if (s.running) Text("До 10 секунд…", color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        s.facts?.let { f ->
            Inet.verdict(f)?.let { v ->
                Surface(Modifier.fillMaxWidth(), RoundedCornerShape(12.dp), color(v.st).copy(alpha = 0.1f), border = BorderStroke(1.dp, color(v.st).copy(alpha = 0.5f))) {
                    Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            StepIcon(v.st, 26)
                            Text(v.title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold, color = color(v.st))
                        }
                        Text(v.text)
                        Text(InetState.adviceTitle(v), fontWeight = FontWeight.SemiBold)
                        v.advice.forEachIndexed { i, a -> Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) { Text("${i + 1}.", color = MaterialTheme.colorScheme.onSurfaceVariant); Text(a) } }
                    }
                }
            }
            SectionCard("Что проверено") {
                Inet.steps(f).forEach { st ->
                    Row(Modifier.padding(vertical = 4.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        StepIcon(st.st, 18)
                        Text(st.title, Modifier.width(116.dp), style = MaterialTheme.typography.bodyMedium)
                        Text(st.text, style = MaterialTheme.typography.bodyMedium, color = if (st.st == Inet.St.BAD || st.st == Inet.St.WARN) color(st.st) else MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
        }
        Text("Программа обращается к серверам Cloudflare, Google, Quad9, Яндекса, Apple и Microsoft и ничего не меняет в настройках.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}
