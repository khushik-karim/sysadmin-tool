package local.sysadmintool.tools

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.sysadmintool.core.fmt
import local.sysadmintool.ui.ChoiceRow
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.HostField
import local.sysadmintool.ui.KV
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.RunButton
import local.sysadmintool.ui.SectionCard
import local.sysadmintool.ui.StatCard
import local.sysadmintool.ui.StatRow
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URL
import java.security.MessageDigest
import java.security.cert.X509Certificate
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.TimeUnit
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory

data class CertInfo(
    val subject: String, val issuer: String, val notBefore: Date, val notAfter: Date,
    val sans: List<String>, val sha256: String, val keyInfo: String, val sigAlg: String,
)

data class HttpResult(
    val finalUrl: String,
    val code: Int,
    val message: String,
    val headers: List<Pair<String, String>>,
    val redirects: List<String>,
    val dnsMs: Double, val connectMs: Double, val tlsMs: Double?, val ttfbMs: Double, val totalMs: Double,
    val bytes: Long,
    val ip: String?,
    val tlsVersion: String?, val cipher: String?,
    val certs: List<CertInfo>,
)

class HttpState(private val scope: CoroutineScope) {
    var url by mutableStateOf("https://www.apple.com")
    var method by mutableStateOf("GET")
    var follow by mutableStateOf(true)
    var running by mutableStateOf(false)
    var result by mutableStateOf<HttpResult?>(null)
    var error by mutableStateOf<String?>(null)
    private var job: Job? = null

    fun start() {
        var u = url.trim()
        if (u.isEmpty()) return
        if (!u.contains("://")) u = "https://$u"
        error = null; running = true
        job = scope.launch {
            try {
                result = withContext(Dispatchers.IO) { probe(u) }
            } catch (e: Exception) {
                result = null
                error = "${e.javaClass.simpleName}: ${e.message}"
            }
            running = false
        }
    }

    fun stop() { job?.cancel(); running = false }

    private fun ms(t0: Long, t1: Long) = (t1 - t0) / 1e6

    private fun probe(start: String): HttpResult {
        val redirects = mutableListOf<String>()
        var current = start
        repeat(10) {
            val u = URL(current)
            val port = if (u.port > 0) u.port else u.defaultPort
            val https = u.protocol == "https"

            // Отдельно меряем DNS, TCP и TLS: HttpURLConnection не отдаёт такие тайминги.
            val tDns0 = System.nanoTime()
            val addr = InetAddress.getByName(u.host)
            val tDns1 = System.nanoTime()
            val sock = Socket()
            sock.connect(InetSocketAddress(addr, port), 8000)
            val tTcp = System.nanoTime()
            var tlsMs: Double? = null
            var tlsVersion: String? = null
            var cipher: String? = null
            var certs = emptyList<CertInfo>()
            if (https) {
                val ssl = (SSLSocketFactory.getDefault() as SSLSocketFactory).createSocket(sock, u.host, port, true) as SSLSocket
                val p = ssl.sslParameters
                p.serverNames = listOf(javax.net.ssl.SNIHostName(u.host))
                ssl.sslParameters = p
                ssl.startHandshake()
                tlsMs = ms(tTcp, System.nanoTime())
                tlsVersion = ssl.session.protocol
                cipher = ssl.session.cipherSuite
                certs = ssl.session.peerCertificates.filterIsInstance<X509Certificate>().map(::certInfo)
                ssl.close()
            } else sock.close()

            // Сам запрос — штатным клиентом (проверка сертификата, chunked, gzip и т.д.)
            val t0 = System.nanoTime()
            val c = u.openConnection() as java.net.HttpURLConnection
            c.instanceFollowRedirects = false
            c.requestMethod = method
            c.connectTimeout = 8000; c.readTimeout = 10000
            c.setRequestProperty("User-Agent", "SysAdminTool/1.0 (Android)")
            val code = c.responseCode
            val tFirst = System.nanoTime()
            var bytes = 0L
            if (method != "HEAD") {
                try {
                    (if (code >= 400) c.errorStream else c.inputStream)?.use { ins ->
                        val buf = ByteArray(16384)
                        while (true) { val n = ins.read(buf); if (n < 0) break; bytes += n }
                    }
                } catch (_: Exception) {}
            }
            val tEnd = System.nanoTime()
            val headers = c.headerFields.filterKeys { it != null }.flatMap { (k, v) -> v.map { k!! to it } }
                .sortedBy { it.first.lowercase() }
            val location = c.getHeaderField("Location")
            c.disconnect()

            if (follow && code in 300..399 && location != null) {
                redirects += "$code → $location"
                current = URL(u, location).toString()
                return@repeat
            }
            return HttpResult(
                finalUrl = current, code = code, message = reason(code), headers = headers, redirects = redirects,
                dnsMs = ms(tDns0, tDns1), connectMs = ms(tDns1, tTcp), tlsMs = tlsMs,
                ttfbMs = ms(t0, tFirst), totalMs = ms(tDns0, tEnd), bytes = bytes,
                ip = addr.hostAddress, tlsVersion = tlsVersion, cipher = cipher, certs = certs,
            )
        }
        error("Слишком много перенаправлений")
    }

    private fun certInfo(c: X509Certificate): CertInfo {
        val sans = try {
            c.subjectAlternativeNames?.filter { it[0] == 2 || it[0] == 7 }?.map { it[1].toString() } ?: emptyList()
        } catch (e: Exception) { emptyList() }
        val sha = MessageDigest.getInstance("SHA-256").digest(c.encoded).joinToString(":") { "%02X".format(it) }
        val pk = c.publicKey
        val keyInfo = when (pk) {
            is java.security.interfaces.RSAPublicKey -> "RSA ${pk.modulus.bitLength()} бит"
            is java.security.interfaces.ECPublicKey -> "EC ${pk.params.curve.field.fieldSize} бит"
            else -> pk.algorithm
        }
        return CertInfo(
            cn(c.subjectX500Principal.name), cn(c.issuerX500Principal.name),
            c.notBefore, c.notAfter, sans, sha, keyInfo, c.sigAlgName,
        )
    }

    private fun cn(dn: String) = Regex("CN=([^,]+)").find(dn)?.groupValues?.get(1)
        ?: Regex("O=([^,]+)").find(dn)?.groupValues?.get(1) ?: dn

    companion object {
        fun reason(code: Int) = when (code) {
            200 -> "OK"; 201 -> "Created"; 204 -> "No Content"; 206 -> "Partial Content"
            301 -> "Moved Permanently"; 302 -> "Found"; 303 -> "See Other"; 304 -> "Not Modified"
            307 -> "Temporary Redirect"; 308 -> "Permanent Redirect"
            400 -> "Bad Request"; 401 -> "Unauthorized"; 403 -> "Forbidden"; 404 -> "Not Found"
            405 -> "Method Not Allowed"; 408 -> "Request Timeout"; 429 -> "Too Many Requests"
            500 -> "Internal Server Error"; 502 -> "Bad Gateway"; 503 -> "Service Unavailable"; 504 -> "Gateway Timeout"
            else -> ""
        }
    }
}

@Composable
fun HttpScreen(s: HttpState) {
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            HostField(s.url, { s.url = it }, "URL", Modifier.weight(1f)) { s.start() }
            RunButton(s.running, { s.start() }, { s.stop() }, "Проверить")
        }
        ChoiceRow("Метод", listOf("GET" to "GET", "HEAD" to "HEAD"), s.method) { s.method = it }
        ChoiceRow("Редиректы", listOf(true to "Следовать", false to "Не следовать"), s.follow) { s.follow = it }
        s.error?.let { Text(it, color = MaterialTheme.colorScheme.error) }

        val r = s.result ?: return@Column
        val codeColor = when (r.code) { in 200..299 -> Green; in 300..399 -> Orange; else -> Red }
        StatRow {
            StatCard("Статус", "${r.code} ${r.message}".trim(), Modifier.weight(1.4f), codeColor)
            StatCard("Всего", "${r.totalMs.fmt(0)} мс", Modifier.weight(1f))
            StatCard("Размер", humanBytes(r.bytes), Modifier.weight(1f))
        }
        SectionCard("Тайминги") {
            TimingBar("DNS", r.dnsMs, r.totalMs)
            TimingBar("TCP", r.connectMs, r.totalMs)
            r.tlsMs?.let { TimingBar("TLS", it, r.totalMs) }
            TimingBar("Ответ", r.ttfbMs, r.totalMs)
            KV("IP сервера", r.ip ?: "—")
            KV("URL", r.finalUrl)
        }
        if (r.redirects.isNotEmpty()) SectionCard("Перенаправления") {
            r.redirects.forEach { Text(it, fontFamily = Mono, fontSize = 12.sp) }
        }
        if (r.tlsVersion != null) SectionCard("TLS") {
            KV("Протокол", r.tlsVersion)
            KV("Шифр", r.cipher ?: "—")
            val leaf = r.certs.firstOrNull()
            if (leaf != null) {
                val days = TimeUnit.MILLISECONDS.toDays(leaf.notAfter.time - System.currentTimeMillis())
                KV("Истекает через", "$days дн.", mono = false)
            }
        }
        r.certs.forEachIndexed { i, c ->
            val df = SimpleDateFormat("dd.MM.yyyy", Locale.US)
            SectionCard(if (i == 0) "Сертификат сервера" else "Промежуточный #$i") {
                KV("Кому", c.subject)
                KV("Кем выдан", c.issuer)
                KV("Действует", "${df.format(c.notBefore)} – ${df.format(c.notAfter)}")
                KV("Ключ", c.keyInfo)
                KV("Подпись", c.sigAlg)
                if (c.sans.isNotEmpty()) KV("SAN", c.sans.take(12).joinToString("\n") + if (c.sans.size > 12) "\n… ещё ${c.sans.size - 12}" else "")
                KV("SHA-256", c.sha256.chunked(24).joinToString("\n"))
            }
        }
        SectionCard("Заголовки ответа") {
            r.headers.forEach { (k, v) ->
                HorizontalDivider()
                SelectionContainer {
                    Row {
                        Text(k, fontFamily = Mono, fontSize = 12.sp, color = MaterialTheme.colorScheme.primary, modifier = Modifier.width(130.dp))
                        Text(v, fontFamily = Mono, fontSize = 12.sp)
                    }
                }
            }
        }
    }
}

@Composable
private fun TimingBar(label: String, v: Double, total: Double) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(label, modifier = Modifier.width(60.dp), fontSize = 13.sp)
        androidx.compose.material3.LinearProgressIndicator(
            progress = { (v / total).toFloat().coerceIn(0.01f, 1f) },
            modifier = Modifier.weight(1f).padding(horizontal = 8.dp),
        )
        Text("${v.fmt(0)} мс", fontFamily = Mono, fontSize = 12.sp, modifier = Modifier.width(64.dp))
    }
}

fun humanBytes(b: Long): String = when {
    b < 1024 -> "$b Б"
    b < 1024 * 1024 -> "${(b / 1024.0).fmt()} КБ"
    else -> "${(b / 1048576.0).fmt()} МБ"
}
