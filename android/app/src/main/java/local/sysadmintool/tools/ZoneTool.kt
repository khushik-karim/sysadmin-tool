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
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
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
import local.sysadmintool.core.RMetric
import local.sysadmintool.core.RTone
import local.sysadmintool.core.Report
import local.sysadmintool.core.Validator
import local.sysadmintool.core.cell
import local.sysadmintool.core.fmt
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.HostField
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.RunButton
import local.sysadmintool.ui.SectionCard
import local.sysadmintool.ui.StatCard
import local.sysadmintool.ui.StatRow
import java.text.SimpleDateFormat
import java.util.Locale

enum class ZoneSection(val title: String, val hint: String) {
    DELEGATION("Делегирование", "NS у регистратора и в зоне"),
    SERVERS("Серверы имён", "ответы каждого сервера"),
    SOA("SOA", "серийный номер и таймеры"),
    SECURITY("Безопасность", "AXFR, рекурсия, DNSSEC, CAA"),
}

data class ZoneCheck(val section: ZoneSection, val level: Level, val title: String, val detail: String = "")

class ZoneServer(val ns: String, val ip: String) {
    var responded = false
    var authoritative = false
    var openRecursion = false
    var status = ""
    var serial: Long? = null
    var ms: Long? = null
    var nsSet: Set<String> = emptySet()
    var axfr = 0
}

private class SoaData(val mname: String, val rname: String, val serial: Long, val refresh: Long, val retry: Long, val expire: Long, val minimum: Long) {
    /** hostmaster.example.com → hostmaster@example.com. */
    val email get() = rname.indexOf('.').let { i -> if (i > 0) rname.substring(0, i).replace("\\", "") + "@" + rname.substring(i + 1) else rname }

    companion object {
        fun parse(data: String): SoaData? {
            val p = data.split(' ').filter { it.isNotEmpty() }
            if (p.size < 7) return null
            val n = p.drop(2).take(5).map { it.toLongOrNull() ?: return null }
            return SoaData(dot(p[0]), dot(p[1]), n[0], n[1], n[2], n[3], n[4])
        }
    }
}

private fun dot(s: String) = s.trim().trimEnd('.').lowercase()

/** 10000 → «2 ч 46 мин»: две старшие ненулевые единицы. */
private fun dur(s: Long): String {
    val parts = listOf(s / 86400 to "дн.", s % 86400 / 3600 to "ч", s % 3600 / 60 to "мин", s % 60 to "с")
        .filter { it.first > 0 }.take(2).map { "${it.first} ${it.second}" }
    return if (parts.isEmpty()) "0 с" else parts.joinToString(" ")
}

class ZoneState(private val ctx: Context, private val scope: CoroutineScope) {
    var domain by mutableStateOf("example.com")
    val checks = mutableStateListOf<ZoneCheck>()
    val servers = mutableStateListOf<ZoneServer>()
    var running by mutableStateOf(false)
    var status by mutableStateOf("")
    var zone by mutableStateOf("")
    private var job: Job? = null

    fun start() {
        var d = domain.trim().lowercase().substringAfterLast('@')
        if (d.startsWith("http://") || d.startsWith("https://")) d = d.substringAfter("://").substringBefore('/').substringBefore(':')
        d = d.trim('.')
        val host = Validator.host(d)
        if (host == null || !host.contains('.') || Validator.isIPv4(host) || Validator.isIPv6(host)) {
            status = "Введите домен, например example.com"; return
        }
        val resolver = NetInfo.active(ctx)?.dns?.firstOrNull { Validator.isIPv4(it) } ?: "8.8.8.8"
        job?.cancel()
        checks.clear(); servers.clear()
        zone = host
        running = true
        status = "Проверяю зону $host…"
        val t0 = System.currentTimeMillis()
        job = scope.launch {
            val (c, s) = withContext(Dispatchers.IO) { run(host, resolver) { t -> launch(Dispatchers.Main) { status = t } } }
            checks.addAll(c); servers.addAll(s)
            status = "$host: проверено за ${((System.currentTimeMillis() - t0) / 1000.0).fmt()} с"
            running = false
        }
    }

    fun stop() { job?.cancel(); running = false; status = "Остановлено" }

    fun level(s: ZoneSection): Level? = checks.filter { it.section == s }.maxOfOrNull { it.level }

    private suspend fun run(zone: String, resolver: String, progress: (String) -> Unit): Pair<List<ZoneCheck>, List<ZoneServer>> = coroutineScope {
        val o = mutableListOf<ZoneCheck>()
        fun records(name: String, type: String) = DnsClient.ask(name, type, resolver, timeoutMs = 3000)?.answers?.filter { it.type == type }?.map { it.data } ?: emptyList()

        // 1. SOA и NS через обычный резолвер
        val soaR = DnsClient.ask(zone, "SOA", resolver, timeoutMs = 3000)
        if (soaR?.status == "NXDOMAIN") return@coroutineScope listOf(ZoneCheck(ZoneSection.DELEGATION, Level.FAIL, "Домен $zone не существует (NXDOMAIN)")) to emptyList()
        val nsR = DnsClient.ask(zone, "NS", resolver, timeoutMs = 3000)
        val nsNames = nsR?.answers.orEmpty().filter { it.type == "NS" && dot(it.name) == zone }.map { dot(it.data) }.distinct().sorted()
        if (nsNames.isEmpty()) {
            if (soaR == null) return@coroutineScope listOf(ZoneCheck(ZoneSection.DELEGATION, Level.FAIL, "DNS-резолвер не отвечает", "Проверьте подключение к интернету.")) to emptyList()
            val apex = (soaR.authority + soaR.answers).firstOrNull { it.type == "SOA" }?.let { dot(it.name) }
            if (apex != null && apex != zone)
                return@coroutineScope listOf(ZoneCheck(ZoneSection.DELEGATION, Level.INFO, "$zone — не отдельная зона, а имя внутри зоны $apex", "Проверьте зону $apex.")) to emptyList()
            return@coroutineScope listOf(ZoneCheck(ZoneSection.DELEGATION, Level.FAIL, "У зоны нет NS-записей")) to emptyList()
        }

        // 2. Адреса серверов имён
        progress("Ищу адреса ${nsNames.size} серверов имён…")
        val addrs = nsNames.map { ns -> async { Triple(ns, records(ns, "A"), records(ns, "AAAA")) } }.awaitAll()
        val v4 = addrs.associate { it.first to it.second }
        val v6 = addrs.associate { it.first to it.third }

        // 3. Делегирование у родительской зоны
        progress("Спрашиваю родительскую зону…")
        var parent: String? = null
        var delegation = emptyList<String>()
        val labels = zone.split('.').toMutableList()
        while (labels.size > 1) {
            labels.removeAt(0)
            val cand = labels.joinToString(".")
            val pns = records(cand, "NS").map { dot(it) }
            if (pns.isEmpty()) continue
            parent = cand
            for (p in pns.take(3)) {
                val ip = records(p, "A").firstOrNull() ?: continue
                val r = DnsClient.ask(zone, "NS", ip, recursive = false)
                val set = (r?.authority.orEmpty() + r?.answers.orEmpty()).filter { it.type == "NS" && dot(it.name) == zone }.map { dot(it.data) }.distinct().sorted()
                if (set.isNotEmpty()) { delegation = set; break }
            }
            break
        }

        // 4. Каждый сервер имён по IPv4
        progress("Опрашиваю серверы имён…")
        val probeName = if (zone.endsWith("example.com")) "www.wikipedia.org" else "www.example.com"
        val servers = nsNames.flatMap { ns -> v4[ns].orEmpty().map { ZoneServer(ns, it) } }
        servers.map { s ->
            async {
                val soa = DnsClient.ask(zone, "SOA", s.ip, recursive = false)
                s.responded = soa != null
                s.status = soa?.status ?: "нет ответа"
                s.ms = soa?.ms
                s.authoritative = soa != null && soa.aa && soa.status == "NOERROR"
                s.serial = soa?.answers?.firstOrNull { it.type == "SOA" }?.let { SoaData.parse(it.data)?.serial }
                if (soa != null) {
                    s.nsSet = DnsClient.ask(zone, "NS", s.ip, recursive = false)?.answers.orEmpty().filter { it.type == "NS" }.map { dot(it.data) }.toSet()
                    s.axfr = DnsClient.axfr(zone, s.ip)
                    val rec = DnsClient.ask(probeName, "A", s.ip, recursive = true)
                    s.openRecursion = rec != null && rec.ra && rec.status == "NOERROR" && rec.answers.any { it.type == "A" }
                }
            }
        }.awaitAll()
        val sorted = servers.sortedWith(compareBy({ it.ns }, { it.ip }))

        // 5. DNSSEC и CAA
        progress("Проверяю DNSSEC и CAA…")
        val ds = records(zone, "DS")
        val keys = records(zone, "DNSKEY")
        val caa = records(zone, "CAA")
        val ad = DnsClient.ask(zone, "SOA", "1.1.1.1", dnssec = true, timeoutMs = 3000)

        // ---- Делегирование
        val allV4 = nsNames.flatMap { v4[it].orEmpty() }
        val detail = nsNames.joinToString("\n") { ns ->
            val a = v4[ns].orEmpty() + v6[ns].orEmpty()
            if (a.isEmpty()) "$ns — адреса нет" else "$ns  ${a.joinToString(", ")}"
        }
        o += if (nsNames.size >= 2) ZoneCheck(ZoneSection.DELEGATION, Level.OK, "Серверов имён: ${nsNames.size}", detail)
        else ZoneCheck(ZoneSection.DELEGATION, Level.WARN, "Только один сервер имён", "$detail\nПри его сбое домен перестанет открываться. Нужно не меньше двух.")
        val noAddr = nsNames.filter { v4[it].isNullOrEmpty() && v6[it].isNullOrEmpty() }
        if (noAddr.isNotEmpty()) o += ZoneCheck(ZoneSection.DELEGATION, Level.FAIL, "У серверов нет адреса: ${noAddr.joinToString()}",
            "Имя сервера имён не разрешается в IP — через него зону не найти.")
        if (parent != null) {
            o += when {
                delegation.isEmpty() -> ZoneCheck(ZoneSection.DELEGATION, Level.INFO, "Не удалось получить делегирование из зоны $parent")
                delegation.toSet() == nsNames.toSet() -> ZoneCheck(ZoneSection.DELEGATION, Level.OK, "Делегирование в зоне $parent совпадает с NS зоны")
                else -> {
                    val lines = mutableListOf<String>()
                    (delegation - nsNames.toSet()).takeIf { it.isNotEmpty() }?.let { lines += "Только у регистратора: " + it.joinToString() }
                    (nsNames - delegation.toSet()).takeIf { it.isNotEmpty() }?.let { lines += "Только в зоне: " + it.joinToString() }
                    ZoneCheck(ZoneSection.DELEGATION, Level.WARN, "NS у регистратора и в зоне различаются",
                        lines.joinToString("\n") + "\nИсправьте список NS у регистратора или в зоне, чтобы они совпадали.")
                }
            }
        }
        val nets = allV4.map { it.split('.').take(3).joinToString(".") }.toSet()
        if (allV4.size >= 2) o += if (nets.size >= 2) ZoneCheck(ZoneSection.DELEGATION, Level.OK, "Серверы в разных сетях: ${nets.size} подсетей /24")
        else ZoneCheck(ZoneSection.DELEGATION, Level.WARN, "Все серверы имён в одной сети /24", "Сбой этой сети отключит все серверы сразу. Лучше разнести их по разным сетям.")
        val with6 = nsNames.count { !v6[it].isNullOrEmpty() }
        o += if (with6 > 0) ZoneCheck(ZoneSection.DELEGATION, Level.OK, "IPv6: $with6 из ${nsNames.size} серверов")
        else ZoneCheck(ZoneSection.DELEGATION, Level.INFO, "У серверов имён нет IPv6-адресов")

        // ---- Серверы имён
        if (sorted.isEmpty()) o += ZoneCheck(ZoneSection.SERVERS, Level.FAIL, "Нет серверов имён с IPv4-адресом для проверки")
        val silent = sorted.filter { !it.responded }
        if (silent.isNotEmpty()) o += ZoneCheck(ZoneSection.SERVERS, Level.FAIL, "Не отвечают: ${silent.size} из ${sorted.size}", silent.joinToString("\n") { "${it.ns} (${it.ip})" })
        val lame = sorted.filter { it.responded && !it.authoritative }
        if (lame.isNotEmpty()) o += ZoneCheck(ZoneSection.SERVERS, Level.FAIL, "Не обслуживают зону (lame delegation): ${lame.size}",
            lame.joinToString("\n") { "${it.ns} (${it.ip}) — ${it.status}" } + "\nСервер указан в NS, но не отвечает за зону авторитетно.")
        val good = sorted.filter { it.authoritative }
        if (good.isNotEmpty() && lame.isEmpty() && silent.isEmpty()) o += ZoneCheck(ZoneSection.SERVERS, Level.OK, "Все ${good.size} адресов серверов отвечают авторитетно")
        val serials = good.mapNotNull { it.serial }.toSet()
        if (serials.size == 1) o += ZoneCheck(ZoneSection.SERVERS, Level.OK, "Серийный номер SOA одинаковый на всех серверах: ${serials.first()}")
        else if (serials.size > 1) o += ZoneCheck(ZoneSection.SERVERS, Level.WARN, "Серийные номера SOA различаются",
            good.joinToString("\n") { "${it.ns} (${it.ip}): ${it.serial ?: "—"}" } + "\nВторичные серверы не получили последние изменения зоны.")
        val nsSets = good.map { it.nsSet.sorted().joinToString(" ") }.filter { it.isNotEmpty() }.toSet()
        if (nsSets.size > 1 || (nsSets.size == 1 && nsSets.first() != nsNames.joinToString(" ")))
            o += ZoneCheck(ZoneSection.SERVERS, Level.WARN, "Серверы отдают разные списки NS", good.joinToString("\n") { "${it.ns}: ${it.nsSet.sorted().joinToString()}" })
        val times = good.mapNotNull { it.ms }
        if (times.isNotEmpty()) {
            val lo = times.min(); val hi = times.max()
            o += if (hi > 400) ZoneCheck(ZoneSection.SERVERS, Level.WARN, "Медленный ответ: до $hi мс",
                good.filter { (it.ms ?: 0) > 400 }.joinToString("\n") { "${it.ns} (${it.ip}): ${it.ms} мс" })
            else ZoneCheck(ZoneSection.SERVERS, Level.OK, "Время ответа: ${if (lo == hi) "$lo" else "$lo–$hi"} мс")
        }

        // ---- SOA
        val soa = soaR?.answers?.firstOrNull { it.type == "SOA" }?.let { SoaData.parse(it.data) }
        if (soa != null) {
            o += ZoneCheck(ZoneSection.SOA, Level.INFO, "Первичный сервер: ${soa.mname}", "Ответственный: ${soa.email}\nСерийный номер: ${soa.serial}")
            if (soa.mname !in nsNames) o += ZoneCheck(ZoneSection.SOA, Level.INFO, "Первичный сервер из SOA не указан в NS",
                "Так бывает при скрытом мастер-сервере; если это не так, проверьте поле MNAME.")
            val str = soa.serial.toString()
            val date = if (str.length == 10) try {
                SimpleDateFormat("yyyyMMdd", Locale.US).apply { isLenient = false }.parse(str.take(8))
            } catch (e: Exception) { null } else null
            o += if (date != null && date.time < System.currentTimeMillis() + 2 * 86_400_000L) ZoneCheck(ZoneSection.SOA, Level.OK, "Серийный номер в формате ГГГГММДДnn")
            else ZoneCheck(ZoneSection.SOA, Level.INFO, "Серийный номер не в формате даты", "Это допустимо: важно только, чтобы номер рос при каждом изменении зоны.")
            val issues = mutableListOf<String>()
            if (soa.refresh !in 1200..86400) issues += "Refresh ${dur(soa.refresh)}: рекомендуется от 20 мин до 1 дн."
            if (soa.retry >= soa.refresh) issues += "Retry ${dur(soa.retry)} должен быть меньше Refresh"
            if (soa.expire < 604800) issues += "Expire ${dur(soa.expire)}: меньше недели — вторичные серверы быстро перестанут отвечать при сбое первичного"
            if (soa.minimum !in 300..86400) issues += "Minimum (TTL отрицательных ответов) ${dur(soa.minimum)}: рекомендуется от 5 мин до 1 дн."
            val values = "Refresh ${dur(soa.refresh)} · Retry ${dur(soa.retry)} · Expire ${dur(soa.expire)} · Minimum ${dur(soa.minimum)}"
            o += if (issues.isEmpty()) ZoneCheck(ZoneSection.SOA, Level.OK, "Таймеры SOA в рекомендуемых пределах", values)
            else ZoneCheck(ZoneSection.SOA, Level.WARN, "Таймеры SOA вне рекомендаций", values + "\n" + issues.joinToString("\n"))
        } else o += ZoneCheck(ZoneSection.SOA, Level.FAIL, "Не удалось получить запись SOA")

        // ---- Безопасность
        val open = sorted.filter { it.axfr > 0 }
        if (open.isNotEmpty()) o += ZoneCheck(ZoneSection.SECURITY, Level.FAIL, "Передача зоны (AXFR) открыта",
            open.joinToString("\n") { "${it.ns} (${it.ip}): отдал ${it.axfr} записей" } +
                "\nЛюбой может скачать все записи зоны, включая внутренние имена. Разрешите AXFR только вторичным серверам.")
        else if (good.isNotEmpty()) o += ZoneCheck(ZoneSection.SECURITY, Level.OK, "Передача зоны (AXFR) закрыта на всех серверах")
        val recursive = sorted.filter { it.openRecursion }
        if (recursive.isNotEmpty()) o += ZoneCheck(ZoneSection.SECURITY, Level.WARN, "Открытая рекурсия на серверах имён",
            recursive.joinToString("\n") { "${it.ns} (${it.ip})" } + "\nАвторитетный сервер отвечает на чужие запросы — его могут использовать для DDoS-атак с усилением.")
        else if (good.isNotEmpty()) o += ZoneCheck(ZoneSection.SECURITY, Level.OK, "Серверы не выполняют рекурсию для посторонних")
        o += when {
            ds.isNotEmpty() && ad?.ad == true -> ZoneCheck(ZoneSection.SECURITY, Level.OK, "DNSSEC включён, подпись проверяется", "DS у регистратора: ${ds.size} · ключей DNSKEY: ${keys.size}")
            ds.isNotEmpty() && ad?.status == "SERVFAIL" -> ZoneCheck(ZoneSection.SECURITY, Level.FAIL, "DNSSEC настроен с ошибкой: подпись не проходит проверку",
                "Проверяющие резолверы (Cloudflare, Google) не откроют домен. Сверьте DS у регистратора с ключами зоны.")
            ds.isNotEmpty() && ad == null -> ZoneCheck(ZoneSection.SECURITY, Level.INFO, "DNSSEC: DS опубликована, проверить подпись не удалось", "Резолвер 1.1.1.1 недоступен из этой сети.")
            ds.isNotEmpty() -> ZoneCheck(ZoneSection.SECURITY, Level.WARN, "DNSSEC: DS опубликована, но подпись не подтверждена")
            keys.isNotEmpty() -> ZoneCheck(ZoneSection.SECURITY, Level.WARN, "Зона подписана, но DS у регистратора нет",
                "Ключи DNSKEY есть, но цепочка доверия не замкнута: добавьте DS-запись у регистратора.")
            else -> ZoneCheck(ZoneSection.SECURITY, Level.INFO, "Зона не подписана DNSSEC",
                "DNSSEC защищает от подмены DNS-ответов. Включить его можно у DNS-хостинга и регистратора.")
        }
        val caaLines = caa.filter { it.contains("issue") || it.contains("iodef") }
        o += if (caaLines.isEmpty()) ZoneCheck(ZoneSection.SECURITY, Level.INFO, "CAA-записей нет",
            "Сертификат для домена может выпустить любой центр сертификации. CAA ограничивает их список.")
        else ZoneCheck(ZoneSection.SECURITY, Level.OK, "CAA: разрешённые центры сертификации", caaLines.joinToString("\n"))
        o to sorted
    }

    fun report(): Report {
        if (checks.isEmpty()) return Report.EMPTY
        val r = Report("Зона $zone")
        fun tone(l: Level) = when (l) { Level.OK -> RTone.GOOD; Level.INFO -> RTone.ACCENT; Level.WARN -> RTone.WARN; Level.FAIL -> RTone.BAD }
        val fails = checks.count { it.level == Level.FAIL }; val warns = checks.count { it.level == Level.WARN }
        r.metrics(RMetric("Серверов имён", "${servers.map { it.ns }.distinct().size}"), RMetric("В порядке", "${checks.count { it.level == Level.OK }}", RTone.GOOD),
            RMetric("Предупреждений", "$warns", if (warns > 0) RTone.WARN else RTone.MUTED), RMetric("Ошибок", "$fails", if (fails > 0) RTone.BAD else RTone.MUTED))
        r.text(status)
        if (servers.isNotEmpty()) {
            r.heading("Серверы имён")
            r.table(listOf("Сервер", "IP", "Ответ", "Авторитетный", "Серийный", "AXFR"), servers.map { s ->
                listOf(cell(s.ns), cell(s.ip, mono = true), if (s.responded) cell(s.ms?.let { "$it мс" } ?: "—") else cell("нет", RTone.BAD),
                    if (s.authoritative) cell("да", RTone.GOOD) else cell(if (s.responded) s.status else "—", RTone.BAD),
                    cell(s.serial?.toString() ?: "—", mono = true), if (s.axfr > 0) cell("открыт", RTone.BAD) else cell("закрыт", RTone.GOOD))
            })
        }
        for (sec in ZoneSection.entries) {
            val items = checks.filter { it.section == sec }
            if (items.isEmpty()) continue
            r.heading(sec.title, sec.hint)
            r.notes(items.map { tone(it.level) to (it.title + if (it.detail.isEmpty()) "" else "\n" + it.detail) })
        }
        return r
    }
}

@Composable
fun ZoneScreen(s: ZoneState) {
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            HostField(s.domain, { s.domain = it }, "Домен", Modifier.weight(1f)) { s.start() }
            RunButton(s.running, { s.start() }, { s.stop() }, "Проверить")
        }
        if (s.running) LinearProgressIndicator(Modifier.fillMaxWidth())
        if (s.status.isNotEmpty()) Text(s.status, style = MaterialTheme.typography.bodySmall)
        listOf(listOf(ZoneSection.DELEGATION, ZoneSection.SERVERS), listOf(ZoneSection.SOA, ZoneSection.SECURITY)).forEach { row ->
            StatRow {
                row.forEach { sec ->
                    val l = s.level(sec)
                    StatCard(sec.title, l?.word ?: "—", Modifier.weight(1f), l?.color ?: Color.Unspecified)
                }
            }
        }
        if (s.servers.isNotEmpty()) SectionCard("Серверы имён") {
            s.servers.forEach { sv ->
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(vertical = 3.dp)) {
                    Column(Modifier.weight(1f)) {
                        Text(sv.ns, style = MaterialTheme.typography.bodyMedium)
                        Text(
                            listOfNotNull(sv.ip, sv.ms?.let { "$it мс" }, sv.serial?.let { "SOA $it" }).joinToString("  ·  "),
                            fontFamily = Mono, fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Text(
                        if (!sv.responded) "нет ответа" else if (!sv.authoritative) sv.status else if (sv.axfr > 0) "AXFR открыт" else "AA",
                        color = if (sv.authoritative && sv.axfr == 0) Green else Red, style = MaterialTheme.typography.labelMedium,
                    )
                }
            }
        }
        ZoneSection.entries.forEach { sec ->
            val items = s.checks.filter { it.section == sec }
            if (items.isNotEmpty()) SectionCard("${sec.title} — ${sec.hint}") {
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
        Text(
            "Запросы идут напрямую к серверам имён зоны. Передача зоны (AXFR) только запрашивается: если сервер её отдаёт, записи не сохраняются.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}
