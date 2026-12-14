package local.sysadmintool.tools

import android.content.Context
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Error
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.sysadmintool.core.DnsClient
import local.sysadmintool.core.NetInfo
import local.sysadmintool.core.Validator
import local.sysadmintool.core.fmt
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.HostField
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.RunButton
import local.sysadmintool.ui.SectionCard
import local.sysadmintool.ui.StatCard
import local.sysadmintool.ui.StatRow
import java.util.Base64

enum class Level(val icon: ImageVector, val color: Color, val word: String) {
    OK(Icons.Filled.CheckCircle, Green, "в порядке"),
    INFO(Icons.Filled.Info, Color(0xFF4DA3FF), "в порядке"),
    WARN(Icons.Filled.Warning, Orange, "есть замечания"),
    FAIL(Icons.Filled.Error, Red, "проблема"),
}

enum class MailSection(val title: String, val hint: String) {
    MX("MX", "серверы"),
    SPF("SPF", "отправители"),
    DKIM("DKIM", "подпись"),
    DMARC("DMARC", "политика"),
    EXTRA("Дополнительно", "MTA-STS, TLS-RPT, BIMI"),
}

data class MailCheck(val section: MailSection, val level: Level, val title: String, val detail: String = "")

/** DNS-запросы проверки почты через встроенный клиент (UDP/TCP 53). */
private class MailDns(private val server: String) {
    fun records(name: String, type: String): List<DnsClient.Record> = repeatQuery {
        DnsClient.query(name, type, server, 3000).records.filter { it.type == type }
    }

    fun status(name: String): String = repeatQuery { DnsClient.query(name, "SOA", server, 3000).status }

    private fun <T> repeatQuery(block: () -> T): T = try { block() } catch (e: Exception) { block() }

    /** TXT из нескольких строк в кавычках склеивается в одну запись. */
    fun txt(name: String): List<String> = try {
        records(name, "TXT").map { it.data.removeSurrounding("\"").split("\" \"").joinToString("") }
    } catch (e: Exception) { emptyList() }

    fun ipv4(name: String) = try { records(name, "A").map { it.data } } catch (e: Exception) { emptyList() }
    fun ipv6(name: String) = try { records(name, "AAAA").map { it.data } } catch (e: Exception) { emptyList() }
    fun ptr(ip: String) = try { records(ip, "PTR").firstOrNull()?.data?.trimEnd('.') } catch (e: Exception) { null }
    fun mx(name: String) = try { records(name, "MX").map { it.data } } catch (e: Exception) { emptyList() }
}

private object MailAnalyzer {
    val dkimSelectors = listOf(
        "default", "google", "selector1", "selector2", "k1", "k2", "k3", "s1", "s2", "dkim", "mail",
        "smtp", "mx", "sig1", "key1", "dk", "zoho", "yandex", "mailru", "protonmail", "fm1", "fm2",
        "mandrill", "sendgrid", "smtpapi", "everlytickey1", "mxvault", "pm", "cm", "20230601", "20221208",
    )

    suspend fun mx(dns: MailDns, domain: String): List<MailCheck> = coroutineScope {
        val mx = dns.mx(domain).mapNotNull { l ->
            val p = l.split(' ')
            if (p.size == 2) p[0].toIntOrNull()?.let { it to p[1].trimEnd('.') } else null
        }.sortedBy { it.first }
        if (mx.size == 1 && mx[0].second.isEmpty()) {
            return@coroutineScope listOf(MailCheck(MailSection.MX, Level.INFO, "Null MX: домен явно не принимает почту (RFC 7505)"))
        }
        if (mx.isEmpty()) {
            val a = dns.ipv4(domain)
            return@coroutineScope if (a.isEmpty()) {
                listOf(MailCheck(MailSection.MX, Level.FAIL, "Нет MX-записей: почта на этот домен не доставляется"))
            } else {
                listOf(MailCheck(MailSection.MX, Level.WARN, "Нет MX-записей",
                    "Почту будут доставлять на A-запись домена (${a.joinToString()}). Лучше явно указать MX."))
            }
        }
        val out = mutableListOf(MailCheck(MailSection.MX, Level.OK, "Почтовых серверов: ${mx.size}",
            mx.joinToString("\n") { "${it.first} ${it.second}" }))
        val hosts = mx.take(6)
        out += hosts.map { (_, h) -> async(Dispatchers.IO) { mxHost(dns, h) } }.awaitAll()
        if (mx.size > hosts.size) out += MailCheck(MailSection.MX, Level.INFO, "Проверены первые ${hosts.size} из ${mx.size} серверов")
        out
    }

    private fun mxHost(dns: MailDns, host: String): MailCheck {
        if (Validator.isIPv4(host) || Validator.isIPv6(host)) {
            return MailCheck(MailSection.MX, Level.FAIL, "$host: в MX указан IP-адрес", "По RFC 5321 в MX должно быть имя хоста, а не адрес.")
        }
        val a = dns.ipv4(host)
        val aaaa = dns.ipv6(host)
        val ip = a.firstOrNull()
            ?: return if (aaaa.isEmpty()) MailCheck(MailSection.MX, Level.FAIL, "$host не разрешается в IP-адрес")
            else MailCheck(MailSection.MX, Level.OK, host, "IPv6: ${aaaa.joinToString()}")
        val addrs = (a + aaaa).joinToString()
        val ptr = dns.ptr(ip) ?: return MailCheck(MailSection.MX, Level.WARN, "$host: у $ip нет PTR-записи",
            "Адреса: $addrs\nБез обратной записи часть серверов отклоняет почту от этого узла.")
        val forward = dns.ipv4(ptr)
        return if (ip in forward) MailCheck(MailSection.MX, Level.OK, host, "Адреса: $addrs\nPTR $ip → $ptr ✓")
        else MailCheck(MailSection.MX, Level.INFO, "$host: PTR не совпадает с прямой записью",
            "Адреса: $addrs\nPTR $ip → $ptr, но $ptr → ${forward.joinToString().ifEmpty { "нет адреса" }}")
    }

    private fun spfRecords(dns: MailDns, domain: String) =
        dns.txt(domain).filter { it.lowercase() == "v=spf1" || it.lowercase().startsWith("v=spf1 ") }

    fun spf(dns: MailDns, domain: String): List<MailCheck> {
        val recs = spfRecords(dns, domain)
        val rec = recs.firstOrNull() ?: return listOf(MailCheck(MailSection.SPF, Level.FAIL, "SPF не настроен",
            "Любой сервер может отправлять письма от имени домена. Пример: v=spf1 mx -all"))
        if (recs.size > 1) return listOf(MailCheck(MailSection.SPF, Level.FAIL, "Несколько SPF-записей (${recs.size})",
            "По RFC 7208 это ошибка: получатели считают SPF недействительным.\n" + recs.joinToString("\n")))
        val out = mutableListOf(MailCheck(MailSection.SPF, Level.OK, "Запись SPF найдена", rec))
        val terms = rec.split(' ').drop(1).filter { it.isNotBlank() }.map { it.lowercase() }
        val all = terms.firstOrNull { it in setOf("all", "+all", "-all", "~all", "?all") }
        when (all) {
            "-all" -> out += MailCheck(MailSection.SPF, Level.OK, "Строгая политика -all: остальные серверы отклоняются")
            "~all" -> out += MailCheck(MailSection.SPF, Level.OK, "Мягкая политика ~all: письма с других серверов помечаются (softfail)")
            "?all" -> out += MailCheck(MailSection.SPF, Level.WARN, "?all — нейтральная политика", "SPF фактически не защищает: используйте ~all или -all.")
            "all", "+all" -> out += MailCheck(MailSection.SPF, Level.FAIL, "+all разрешает отправку с любого сервера", "Замените на ~all или -all.")
            else -> if (terms.none { it.startsWith("redirect=") }) out += MailCheck(MailSection.SPF, Level.WARN,
                "Нет завершающего механизма all", "Без него политика для остальных серверов нейтральная. Добавьте ~all или -all.")
        }
        if (terms.any { it.trimStart('+', '-', '~', '?').startsWith("ptr") }) {
            out += MailCheck(MailSection.SPF, Level.WARN, "Механизм ptr устарел", "RFC 7208 не рекомендует ptr: он медленный и ненадёжный.")
        }
        val problems = mutableListOf<String>()
        val lookups = countLookups(dns, domain, rec, 0, mutableSetOf(), problems)
        out += if (lookups > 10) MailCheck(MailSection.SPF, Level.FAIL, "DNS-запросов: $lookups из 10 допустимых",
            "При превышении лимита SPF считается недействительным (permerror). Сократите число include.")
        else MailCheck(MailSection.SPF, if (lookups >= 9) Level.WARN else Level.OK, "DNS-запросов при проверке: $lookups из 10",
            if (lookups >= 9) "Лимит почти исчерпан: новый include может сломать SPF." else "")
        problems.forEach { out += MailCheck(MailSection.SPF, Level.WARN, it) }
        return out
    }

    /** Механизмы, требующие DNS-запроса (RFC 7208, §4.6.4), с учётом вложенных include. */
    private fun countLookups(dns: MailDns, domain: String, record: String, depth: Int,
                             visited: MutableSet<String>, problems: MutableList<String>): Int {
        if (depth >= 10 || !visited.add(domain.lowercase())) return 0
        var count = 0
        for (raw in record.split(' ').drop(1)) {
            val t = raw.lowercase().trimStart('+', '-', '~', '?')
            var nested: String? = null
            when {
                t.startsWith("include:") -> { count++; nested = t.removePrefix("include:") }
                t.startsWith("redirect=") -> { count++; nested = t.removePrefix("redirect=") }
                t == "a" || t.startsWith("a:") || t.startsWith("a/") || t == "mx" || t.startsWith("mx:") || t.startsWith("mx/")
                    || t == "ptr" || t.startsWith("ptr:") || t.startsWith("exists:") -> count++
            }
            val target = nested ?: continue
            if (target.contains('%') || count > 20) continue
            val sub = spfRecords(dns, target).firstOrNull()
            if (sub != null) count += countLookups(dns, target, sub, depth + 1, visited, problems)
            else problems += "$t: у $target нет SPF-записи"
        }
        return count
    }

    private fun tags(rec: String): Map<String, String> = rec.split(';').mapNotNull { part ->
        val kv = part.split('=', limit = 2).map { it.trim() }
        when {
            kv.size == 2 -> kv[0].lowercase() to kv[1]
            kv.size == 1 && kv[0].lowercase() == "p" -> "p" to ""
            else -> null
        }
    }.toMap()

    fun dmarc(dns: MailDns, domain: String): List<MailCheck> {
        val recs = dns.txt("_dmarc.$domain").filter { it.lowercase().startsWith("v=dmarc1") }
        val rec = recs.firstOrNull() ?: return listOf(MailCheck(MailSection.DMARC, Level.FAIL, "DMARC не настроен",
            "Получатели не знают, что делать с поддельными письмами. Начните с: v=DMARC1; p=none; rua=mailto:dmarc@$domain"))
        if (recs.size > 1) return listOf(MailCheck(MailSection.DMARC, Level.FAIL, "Несколько DMARC-записей",
            "Получатели проигнорируют DMARC.\n" + recs.joinToString("\n")))
        val t = tags(rec)
        val out = mutableListOf(MailCheck(MailSection.DMARC, Level.OK, "Запись DMARC найдена", rec))
        out += when (t["p"]?.lowercase()) {
            "reject" -> MailCheck(MailSection.DMARC, Level.OK, "p=reject: поддельные письма отклоняются")
            "quarantine" -> MailCheck(MailSection.DMARC, Level.OK, "p=quarantine: поддельные письма попадают в спам")
            "none" -> MailCheck(MailSection.DMARC, Level.WARN, "p=none: только мониторинг",
                "Поддельные письма доставляются как обычно. После анализа отчётов переходите на quarantine или reject.")
            else -> MailCheck(MailSection.DMARC, Level.FAIL, "Нет корректного тега p", "Тег p обязателен: none, quarantine или reject.")
        }
        t["pct"]?.toIntOrNull()?.takeIf { it < 100 }?.let {
            out += MailCheck(MailSection.DMARC, Level.WARN, "pct=$it: политика применяется только к $it% писем")
        }
        t["sp"]?.let { out += MailCheck(MailSection.DMARC, if (it.lowercase() == "none") Level.WARN else Level.INFO, "Для поддоменов: sp=$it") }
        out += t["rua"]?.let { MailCheck(MailSection.DMARC, Level.OK, "Сводные отчёты приходят", it) }
            ?: MailCheck(MailSection.DMARC, Level.INFO, "Нет rua: сводные отчёты не собираются",
                "Без отчётов не видно, кто отправляет почту от имени домена.")
        return out
    }

    suspend fun dkim(dns: MailDns, domain: String, extra: String?): List<MailCheck> = coroutineScope {
        val selectors = if (extra.isNullOrEmpty()) dkimSelectors else listOf(extra) + (dkimSelectors - extra)
        val found = selectors.map { s ->
            async(Dispatchers.IO) { s to dns.txt("$s._domainkey.$domain").firstOrNull { it.contains("p=") } }
        }.awaitAll().filter { it.second != null }
        if (found.isEmpty()) {
            return@coroutineScope listOf(
                if (!extra.isNullOrEmpty()) MailCheck(MailSection.DKIM, Level.FAIL, "DKIM не найден для селектора «$extra»",
                    "Нет записи $extra._domainkey.$domain, а среди ${selectors.size - 1} распространённых селекторов тоже ничего нет.")
                else MailCheck(MailSection.DKIM, Level.WARN, "DKIM не найден среди ${selectors.size} распространённых селекторов",
                    "Селектор может быть другим: он указан в заголовке DKIM-Signature письма (параметр s=). Введите его в поле «Селектор DKIM».")
            )
        }
        val out = found.map { (sel, rec) ->
            val (level, text) = describeKey(rec!!)
            MailCheck(MailSection.DKIM, level, "Селектор «$sel»: $text", if (rec.length > 140) rec.take(140) + "…" else rec)
        }.toMutableList()
        // Пустой ключ у многих селекторов сразу — это запись *._domainkey: домен явно отказался от DKIM.
        val revoked = out.filter { it.level == Level.INFO }
        if (revoked.size > 3) {
            out.removeAll { it.level == Level.INFO }
            out += MailCheck(MailSection.DKIM, Level.INFO, "Пустые ключи у ${revoked.size} селекторов",
                "Похоже на запись *._domainkey с p=: домен явно отключил DKIM-подписи.")
        }
        if (out.all { it.level == Level.INFO }) {
            out.add(0, MailCheck(MailSection.DKIM, Level.WARN, "Найдены только отозванные ключи",
                "Действующий селектор может быть другим: он указан в заголовке DKIM-Signature письма (параметр s=)."))
        }
        out
    }

    private fun describeKey(rec: String): Pair<Level, String> {
        val t = tags(rec).mapValues { it.value.replace(" ", "") }
        val p = t["p"].orEmpty()
        if (p.isEmpty()) return Level.INFO to "ключ отозван (пустой p=) — обычно это старый ключ после ротации"
        if (t["k"]?.lowercase() == "ed25519") return Level.OK to "ключ Ed25519"
        val bytes = try { Base64.getDecoder().decode(p).size } catch (e: Exception) { p.length * 3 / 4 }
        // Размер SubjectPublicKeyInfo: ~162 байта для RSA-1024, ~294 для 2048, ~550 для 4096.
        val bits = when { bytes < 140 -> 512; bytes < 200 -> 1024; bytes < 420 -> 2048; else -> 4096 }
        return if (bits <= 1024) Level.WARN to "ключ RSA $bits бит — рекомендуется 2048" else Level.OK to "ключ RSA $bits бит"
    }

    fun extras(dns: MailDns, domain: String): List<MailCheck> {
        val out = mutableListOf<MailCheck>()
        out += dns.txt("_mta-sts.$domain").firstOrNull { it.lowercase().startsWith("v=stsv1") }
            ?.let { MailCheck(MailSection.EXTRA, Level.OK, "MTA-STS включён", it) }
            ?: MailCheck(MailSection.EXTRA, Level.INFO, "MTA-STS не настроен", "Защищает входящую почту от перехвата через отключение TLS.")
        out += dns.txt("_smtp._tls.$domain").firstOrNull { it.lowercase().startsWith("v=tlsrptv1") }
            ?.let { MailCheck(MailSection.EXTRA, Level.OK, "TLS-RPT: отчёты о проблемах TLS включены", it) }
            ?: MailCheck(MailSection.EXTRA, Level.INFO, "TLS-RPT не настроен")
        dns.txt("default._bimi.$domain").firstOrNull { it.lowercase().startsWith("v=bimi1") }
            ?.let { out += MailCheck(MailSection.EXTRA, Level.OK, "BIMI: логотип в почтовых клиентах", it) }
        return out
    }
}

class MailState(private val ctx: Context, private val scope: CoroutineScope) {
    var domain by mutableStateOf("gmail.com")
    var selector by mutableStateOf("")
    val checks = mutableStateListOf<MailCheck>()
    var running by mutableStateOf(false)
    var status by mutableStateOf("")
    private var job: Job? = null

    fun start() {
        var d = domain.trim().lowercase()
        d = d.substringAfterLast('@')
        val host = Validator.host(d)
        if (host == null || !host.contains('.') || Validator.isIPv4(host) || Validator.isIPv6(host)) {
            status = "Введите домен, например example.com"; return
        }
        val sel = selector.trim().lowercase()
        if (sel.isNotEmpty() && !sel.all { it.isLetterOrDigit() || it in "-_." }) { status = "Некорректный селектор DKIM"; return }
        val server = NetInfo.active(ctx)?.dns?.firstOrNull { Validator.isIPv4(it) } ?: NetInfo.active(ctx)?.dns?.firstOrNull() ?: "8.8.8.8"
        job?.cancel()
        checks.clear()
        running = true
        status = "Проверяю $host…"
        val t0 = System.currentTimeMillis()
        job = scope.launch {
            val dns = MailDns(server)
            val result = withContext(Dispatchers.IO) {
                coroutineScope {
                    val mx = async { MailAnalyzer.mx(dns, host) }
                    val spf = async { MailAnalyzer.spf(dns, host) }
                    val dkim = async { MailAnalyzer.dkim(dns, host, sel.ifEmpty { null }) }
                    val dmarc = async { MailAnalyzer.dmarc(dns, host) }
                    val extra = async { MailAnalyzer.extras(dns, host) }
                    mx.await() + spf.await() + dkim.await() + dmarc.await() + extra.await()
                }
            }
            checks.addAll(result)
            val nx = withContext(Dispatchers.IO) { try { dns.status(host) } catch (e: Exception) { "" } } == "NXDOMAIN"
            status = if (nx) "Домен $host не найден в DNS (NXDOMAIN)"
            else "$host: проверено за ${((System.currentTimeMillis() - t0) / 1000.0).fmt()} с через $server"
            running = false
        }
    }

    fun stop() { job?.cancel(); running = false; status = "Остановлено" }

    fun level(s: MailSection): Level? = checks.filter { it.section == s }.maxOfOrNull { it.level }
}

@Composable
fun MailScreen(s: MailState) {
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            HostField(s.domain, { s.domain = it }, "Домен или адрес почты", Modifier.weight(1f)) { s.start() }
            RunButton(s.running, { s.start() }, { s.stop() }, "Проверить")
        }
        OutlinedTextField(
            value = s.selector, onValueChange = { s.selector = it }, singleLine = true,
            label = { Text("Селектор DKIM (необязательно)") },
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, autoCorrectEnabled = false),
            modifier = Modifier.fillMaxWidth(),
        )
        if (s.running) LinearProgressIndicator(Modifier.fillMaxWidth())
        if (s.status.isNotEmpty()) Text(s.status, style = MaterialTheme.typography.bodySmall)

        listOf(listOf(MailSection.MX, MailSection.SPF), listOf(MailSection.DKIM, MailSection.DMARC)).forEach { row ->
            StatRow {
                row.forEach { sec ->
                    val l = s.level(sec)
                    StatCard("${sec.title} · ${sec.hint}", l?.word ?: "—", Modifier.weight(1f), l?.color ?: Color.Unspecified)
                }
            }
        }

        MailSection.entries.forEach { sec ->
            val items = s.checks.filter { it.section == sec }
            if (items.isNotEmpty()) SectionCard(sec.title) {
                items.forEach { c ->
                    Row(verticalAlignment = Alignment.Top) {
                        Icon(c.level.icon, null, tint = c.level.color, modifier = Modifier.padding(top = 2.dp, end = 8.dp).size(18.dp))
                        SelectionContainer {
                            Column {
                                Text(c.title, style = MaterialTheme.typography.bodyMedium)
                                if (c.detail.isNotEmpty()) Text(
                                    c.detail, fontFamily = Mono, fontSize = 11.sp, lineHeight = 14.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}
