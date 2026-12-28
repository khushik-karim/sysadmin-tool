package local.sysadmintool.core

import org.json.JSONException
import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.IDN
import java.net.URL
import java.util.Calendar
import java.util.TimeZone
import kotlin.math.abs
import kotlin.math.floor

/** Срок регистрации домена: официальный RDAP реестра, а если его нет — Whois. */
object DomainExpiry {
    data class Info(val until: Long? = null, val error: String? = null, val checked: Long = System.currentTimeMillis()) {
        val daysLeft: Int? get() = until?.let { floor((it - System.currentTimeMillis()) / 86_400_000.0).toInt() }
        /** Реестры ограничивают частоту запросов: срок спрашиваем раз в сутки, после ошибки — через 6 часов. */
        val stale get() = abs(System.currentTimeMillis() - checked) > (if (error == null) 24 else 6) * 3600_000L
    }

    const val MISSING = "домен не зарегистрирован"

    /** Зоны второго уровня, в которых домены регистрируют на третьем: example.co.uk, example.com.tj. */
    private val second = setOf("co", "com", "net", "org", "gov", "edu", "ac", "or", "ne", "go", "gob", "mil", "nom", "ltd", "plc", "sch", "msk", "spb")
    private val local = setOf("local", "lan", "internal", "home", "corp", "localdomain", "localhost", "test", "example", "invalid", "arpa")

    /** mail.example.com → example.com; null — адрес или имя внутри своей сети. */
    fun registered(host: String): String? {
        val h = try { IDN.toASCII(host.removeSuffix(".")).lowercase() } catch (_: IllegalArgumentException) { return null }
        val p = h.split('.')
        if (p.size < 2 || "" in p || p.last() in local || p.last().all { it in '0'..'9' } || !h.matches(Regex("[a-z0-9.-]+"))) return null
        val n = if (p.last().length == 2 && p[p.size - 2] in second) 3 else 2
        return p.takeLast(n).joinToString(".").takeIf { p.size >= n && !it.startsWith("-") }
    }

    @Volatile private var servers: Map<String, String>? = null

    private fun get(url: String): Pair<Int, String> {
        val c = URL(url).openConnection() as HttpURLConnection
        try {
            c.connectTimeout = 15_000; c.readTimeout = 15_000
            c.setRequestProperty("Accept", "application/rdap+json, application/json"); c.setRequestProperty("User-Agent", "SysAdminTool")
            val code = c.responseCode
            return code to if (code == 200) c.inputStream.bufferedReader().readText() else ""
        } finally { c.disconnect() }
    }

    /** Адреса RDAP по зонам из официального списка IANA. */
    fun bootstrap(json: String): Map<String, String>? = try {
        val out = HashMap<String, String>(); val a = JSONObject(json).getJSONArray("services")
        for (i in 0 until a.length()) {
            val zones = a.getJSONArray(i).getJSONArray(0); val urls = a.getJSONArray(i).getJSONArray(1)
            val u = (0 until urls.length()).map(urls::getString).firstOrNull { it.startsWith("https://") } ?: continue
            for (k in 0 until zones.length()) out[zones.getString(k)] = u.trimEnd('/') + "/"
        }
        out
    } catch (_: JSONException) { null }

    /** Вызывать не из главного потока. */
    fun fetch(domain: String): Info {
        val tld = domain.substringAfterLast('.')
        try {
            if (servers == null) servers = bootstrap(get("https://data.iana.org/rdap/dns.json").second)
            servers?.get(tld)?.let { base ->
                val (code, text) = get("${base}domain/$domain")
                if (code == 404) return Info(error = MISSING)
                if (code == 200) rdap(text)?.let { return Info(it) }
            }
        } catch (_: IOException) {}
        val text = WhoisClient.query(domain)
        whois(text)?.let { return Info(it) }
        // Ответ есть, а срока нет: так отвечают, например, .de и .tj.
        return Info(error = if ("Ошибка запроса" in text) "реестр .$tld не ответил" else "реестр .$tld не сообщает срок")
    }

    fun rdap(json: String): Long? = try {
        val a = JSONObject(json).optJSONArray("events")
        (0 until (a?.length() ?: 0)).map { a!!.getJSONObject(it) }.firstOrNull { it.optString("eventAction") == "expiration" }?.optString("eventDate")?.let(::date)
    } catch (_: JSONException) { null }

    private val line = Regex("^[ \\t]*(?:Registry Expiry Date|Registrar Registration Expiration Date|paid-till|Expiry Date|Expiration Date|Expiration Time|Expire Date|Expires On|Expires|Expire|Renewal Date|Valid Until)[ \\t]*\\.*[ \\t]*:[ \\t]*(\\S.*)$",
        setOf(RegexOption.MULTILINE, RegexOption.IGNORE_CASE))

    fun whois(text: String): Long? = line.findAll(text.replace("\r", "")).firstNotNullOfOrNull { date(it.groupValues[1]) }

    private val months = listOf("jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec")

    /** Дата в начале строки: 2027-08-13…, 2027.08.13, 20270813, 13.08.2027, 13-Aug-2027. Время отбрасываем: счёт идёт в днях. */
    fun date(s: String): Long? {
        fun g(p: String) = Regex("^$p", RegexOption.IGNORE_CASE).find(s)?.groupValues?.drop(1)
        val (y, m, d) = g("([0-9]{4})[-./]?([0-9]{2})[-./]?([0-9]{2})(?![0-9])")?.map(String::toInt)
            ?: g("([0-9]{1,2})[-./]([0-9]{1,2})[-./]([0-9]{4})")?.reversed()?.map(String::toInt)
            ?: g("([0-9]{1,2})[- ]([a-z]{3})[a-z]*[- ]([0-9]{4})")?.let { listOf(it[2].toInt(), months.indexOf(it[1].lowercase()) + 1, it[0].toInt()) } ?: return null
        if (y !in 1990..2200 || m !in 1..12 || d !in 1..31) return null
        return Calendar.getInstance(TimeZone.getTimeZone("UTC")).apply { clear(); set(y, m - 1, d) }.timeInMillis
    }
}
