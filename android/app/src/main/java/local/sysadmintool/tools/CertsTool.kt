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
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.sysadmintool.core.Notifier
import local.sysadmintool.core.Prefs
import local.sysadmintool.core.Validator
import local.sysadmintool.core.rememberNotificationRequest
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.HostField
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.SectionCard
import local.sysadmintool.ui.StatCard
import local.sysadmintool.ui.StatRow
import java.net.ConnectException
import java.net.InetSocketAddress
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.security.KeyStore
import java.security.cert.CertificateExpiredException
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SNIHostName
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocket
import javax.net.ssl.TrustManagerFactory
import javax.net.ssl.X509TrustManager
import kotlin.math.floor

data class CertTarget(val host: String, val port: Int = 443) {
    val id get() = "$host:$port"
    val label get() = if (port == 443) host else id
}

data class CertCheck(
    val notAfter: Date? = null,
    val issuer: String = "",
    val tls: String = "",
    val trusted: Boolean = false,
    val trustError: String? = null,
    val error: String? = null,
) {
    val daysLeft: Int? get() = notAfter?.let { floor((it.time - System.currentTimeMillis()) / 86_400_000.0).toInt() }
}

object CertFetcher {
    private val defaultTm: X509TrustManager by lazy {
        TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm())
            .apply { init(null as KeyStore?) }.trustManagers.filterIsInstance<X509TrustManager>().first()
    }

    /**
     * TLS-рукопожатие: цепочку забираем даже у недействительного сертификата,
     * а результат штатной проверки (доверие + имя хоста) записываем отдельно.
     * Соединение сразу закрывается, данные не передаются.
     */
    fun fetch(t: CertTarget, timeoutMs: Int = 8000): CertCheck {
        var chain: Array<X509Certificate>? = null
        var trustErr: String? = null
        val capture = object : X509TrustManager {
            override fun checkClientTrusted(c: Array<X509Certificate>, a: String) = defaultTm.checkClientTrusted(c, a)
            override fun checkServerTrusted(c: Array<X509Certificate>, a: String) {
                chain = c
                try { defaultTm.checkServerTrusted(c, a) } catch (e: CertificateException) { trustErr = translate(e) }
            }
            override fun getAcceptedIssuers(): Array<X509Certificate> = defaultTm.acceptedIssuers
        }
        return try {
            val ctx = SSLContext.getInstance("TLS").apply { init(null, arrayOf(capture), null) }
            (ctx.socketFactory.createSocket() as SSLSocket).use { s ->
                s.sslParameters = s.sslParameters.apply { serverNames = listOf(SNIHostName(t.host)) }
                s.soTimeout = timeoutMs
                s.connect(InetSocketAddress(t.host, t.port), timeoutMs)
                s.startHandshake()
                if (trustErr == null && !HttpsURLConnection.getDefaultHostnameVerifier().verify(t.host, s.session)) {
                    trustErr = "имя сервера не совпадает с сертификатом"
                }
                val leaf = chain?.firstOrNull() ?: return CertCheck(error = "Сервер не прислал сертификат")
                CertCheck(leaf.notAfter, cn(leaf.issuerX500Principal.name), s.session.protocol.replace("TLSv", "TLS "), trustErr == null, trustErr)
            }
        } catch (e: Exception) {
            val leaf = chain?.firstOrNull()
            if (leaf != null) CertCheck(leaf.notAfter, cn(leaf.issuerX500Principal.name), "", false, trustErr ?: translate(e))
            else CertCheck(error = translate(e))
        }
    }

    private fun cn(dn: String) = Regex("CN=([^,]+)").find(dn)?.groupValues?.get(1)
        ?: Regex("O=([^,]+)").find(dn)?.groupValues?.get(1) ?: dn

    fun translate(e: Throwable): String {
        var c: Throwable? = e
        while (c != null) {
            when (c) {
                is CertificateExpiredException -> return "срок действия истёк"
                is UnknownHostException -> return "имя не найдено в DNS"
                is SocketTimeoutException -> return "нет ответа"
                is ConnectException -> return "соединение отклонено: порт закрыт"
            }
            val m = c.message.orEmpty()
            if ("Trust anchor" in m || "self signed" in m.lowercase()) return "не доверенный: самоподписанный или неизвестный издатель"
            if ("expired" in m.lowercase()) return "срок действия истёк"
            c = c.cause
        }
        return e.message ?: e.javaClass.simpleName
    }
}

class CertsState(private val ctx: Context, private val scope: CoroutineScope) {
    private val prefs = Prefs(ctx)
    val targets = mutableStateListOf<CertTarget>().apply {
        addAll(prefs.objects("certs.targets")?.map { CertTarget(it.getString("host"), it.optInt("port", 443)) }
            ?: listOf(CertTarget("github.com"), CertTarget("wikipedia.org"), CertTarget("expired.badssl.com")))
    }
    val results = mutableStateMapOf<String, CertCheck>()
    var newHost by mutableStateOf("")
    var running by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)
    var notify by mutableStateOf(prefs.bool("certs.notify"))
        private set

    private val thresholds = listOf(30, 14, 7, 1, 0)

    init {
        // Проверка при запуске и затем раз в 12 часов, пока приложение работает.
        scope.launch {
            while (true) {
                if (System.currentTimeMillis() - prefs.long("certs.lastAuto") > 12 * 3600_000L && targets.isNotEmpty()) {
                    prefs.setLong("certs.lastAuto", System.currentTimeMillis())
                    check(targets.toList())
                }
                delay(600_000)
            }
        }
    }

    fun changeNotify(v: Boolean) { notify = v; prefs.setBool("certs.notify", v) }

    val sorted get() = targets.sortedWith(compareBy<CertTarget> { results[it.id]?.daysLeft ?: Int.MAX_VALUE }.thenBy { it.label })
    val expiringSoon get() = results.values.count { (it.daysLeft ?: 999) <= 30 }
    val problems get() = results.values.count { it.error != null || !it.trusted }

    private fun save() = prefs.setObjects("certs.targets", targets.map { org.json.JSONObject().put("host", it.host).put("port", it.port) })

    fun add() {
        var raw = newHost.trim().lowercase().substringAfter("://").substringBefore('/')
        var port = 443
        if (raw.count { it == ':' } == 1) { raw.substringAfter(':').toIntOrNull()?.let { port = it }; raw = raw.substringBefore(':') }
        val h = Validator.host(raw)
        if (h.isNullOrEmpty() || port !in 1..65535) { error = "Некорректное имя: $newHost"; return }
        error = null
        val t = CertTarget(h, port)
        newHost = ""
        if (t in targets) return
        targets += t; save()
        scope.launch { check(listOf(t)) }
    }

    /** Сайты из резервной копии; если список ещё не меняли, примеры из него не нужны. */
    fun merge(list: List<CertTarget>): String {
        if (list.isNotEmpty() && prefs.string("certs.targets") == null) { targets.clear(); results.clear() }
        val new = list.filter { it !in targets }
        targets += new; save()
        if (new.isNotEmpty()) scope.launch { check(new) }
        return local.sysadmintool.core.Backup.summary(new.size, 0, list.size - new.size)
    }

    fun remove(t: CertTarget) { targets.remove(t); results.remove(t.id); save() }

    fun checkAll() { scope.launch { check(targets.toList()) } }

    private suspend fun check(list: List<CertTarget>) {
        running = true
        list.map { t -> scope.async(Dispatchers.IO) { t to CertFetcher.fetch(t) } }.awaitAll().forEach { (t, r) -> results[t.id] = r }
        running = false
        if (notify) notifyIfNeeded()
    }

    private fun notifyIfNeeded() {
        val done = prefs.objects("certs.notified")?.associate { it.getString("id") to it.getInt("t") }?.toMutableMap() ?: mutableMapOf()
        for (t in targets) {
            val days = results[t.id]?.daysLeft ?: continue
            val th = thresholds.lastOrNull { days <= it }
            if (th == null) { done.remove(t.id); continue }
            if ((done[t.id] ?: Int.MAX_VALUE) <= th) continue
            done[t.id] = th
            val body = when { days < 0 -> "Сертификат истёк ${-days} дн. назад"; days == 0 -> "Сертификат истекает сегодня"; else -> "Сертификат истекает через $days дн." }
            Notifier.send(ctx, "cert-${t.id}", "SSL: ${t.label}", body)
        }
        prefs.setObjects("certs.notified", done.map { (k, v) -> org.json.JSONObject().put("id", k).put("t", v) })
    }

    fun report(): Report {
        if (targets.isEmpty()) return Report.EMPTY
        val f = SimpleDateFormat("d MMM yyyy", Locale("ru"))
        val r = Report("Сайтов: ${targets.size}")
        r.metrics(RMetric("Проверено", "${results.size} из ${targets.size}"), RMetric("Истекают за 30 дней", "$expiringSoon", if (expiringSoon > 0) RTone.WARN else RTone.GOOD),
            RMetric("С ошибками", "$problems", if (problems > 0) RTone.BAD else RTone.GOOD))
        r.table(listOf("Сайт", ">Осталось", "Действует до", "Кем выдан", "TLS", "Доверие"), sorted.map { t ->
            val c = results[t.id]
            when {
                c == null -> listOf(cell(t.label), cell("не проверен", RTone.MUTED), cell(""), cell(""), cell(""), cell(""))
                c.error != null -> listOf(cell(t.label), cell("ошибка", RTone.BAD), cell(c.error), cell(""), cell(""), cell(""))
                else -> {
                    val d = c.daysLeft
                    val tone = if (d == null) RTone.MUTED else if (d < 8) RTone.BAD else if (d < 31) RTone.WARN else RTone.GOOD
                    listOf(cell(t.label, mono = true), cell(d?.let(::daysText) ?: "?", tone), cell(c.notAfter?.let(f::format) ?: "?"), cell(c.issuer), cell(c.tls),
                        cell(if (c.trusted) "да" else "нет: ${c.trustError ?: ""}", if (c.trusted) RTone.GOOD else RTone.BAD))
                }
            }
        })
        return r
    }

    companion object {
        fun daysText(d: Int) = when { d < 0 -> "истёк ${-d} дн. назад"; d == 0 -> "сегодня"; else -> "$d дн." }
        fun color(c: CertCheck?): Color {
            val d = c?.takeIf { it.error == null }?.daysLeft ?: return Color.Gray
            return when { d < 8 -> Red; d < 15 -> Orange; d < 31 -> Color(0xFFFFD60A); else -> Green }
        }
    }
}

@Composable
fun CertsScreen(s: CertsState) {
    val askNotify = rememberNotificationRequest { granted -> s.changeNotify(granted) }
    LaunchedEffect(Unit) { if (s.results.isEmpty() && s.targets.isNotEmpty() && !s.running) s.checkAll() }
    val df = SimpleDateFormat("d MMM yyyy", Locale("ru"))
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            HostField(s.newHost, { s.newHost = it }, "домен или домен:порт", Modifier.weight(1f)) { s.add() }
            OutlinedButton(onClick = { s.add() }, modifier = Modifier.padding(start = 8.dp)) { Text("Добавить") }
        }
        s.error?.let { Text(it, color = Red) }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("Уведомлять за 30, 14, 7 и 1 день", Modifier.weight(1f))
            Switch(s.notify, { v -> if (v) askNotify() else s.changeNotify(false) })
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Button(onClick = { s.checkAll() }, enabled = !s.running && s.targets.isNotEmpty()) { Icon(Icons.Filled.Refresh, null); Text(" Проверить все") }
        }
        if (s.running) LinearProgressIndicator(Modifier.fillMaxWidth())
        StatRow {
            StatCard("В списке", "${s.targets.size}", Modifier.weight(1f))
            StatCard("≤ 30 дней", "${s.expiringSoon}", Modifier.weight(1f), if (s.expiringSoon > 0) Orange else Green)
            StatCard("Проблемы", "${s.problems}", Modifier.weight(1f), if (s.problems > 0) Red else Green)
        }
        SectionCard {
            s.sorted.forEach { t ->
                val r = s.results[t.id]
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(vertical = 4.dp)) {
                    Column(Modifier.weight(1f)) {
                        Text(t.label, fontFamily = Mono, style = MaterialTheme.typography.bodyMedium)
                        val sub = when {
                            r == null -> "не проверен"
                            r.error != null -> r.error
                            else -> listOfNotNull(r.notAfter?.let { "до ${df.format(it)}" }, r.issuer.takeIf { it.isNotEmpty() }, r.tls.takeIf { it.isNotEmpty() }).joinToString(" · ")
                        }
                        Text(sub, style = MaterialTheme.typography.bodySmall, color = if (r?.error != null) Red else MaterialTheme.colorScheme.onSurfaceVariant)
                        if (r != null && r.error == null && !r.trusted) Text("⚠ ${r.trustError}", style = MaterialTheme.typography.bodySmall, color = Orange)
                    }
                    Text(
                        if (r?.error != null) "ошибка" else r?.daysLeft?.let(CertsState::daysText) ?: "—",
                        color = CertsState.color(r), style = MaterialTheme.typography.titleSmall,
                    )
                    IconButton(onClick = { s.remove(t) }) { Icon(Icons.Filled.Delete, "Убрать", tint = Color.Gray) }
                }
                HorizontalDivider()
            }
        }
        Text(
            "Список проверяется при запуске приложения и раз в 12 часов, пока оно работает. Порт можно указать для любых TLS-сервисов (IMAPS 993, SMTPS 465); STARTTLS не поддерживается.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}
