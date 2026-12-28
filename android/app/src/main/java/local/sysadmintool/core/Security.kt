package local.sysadmintool.core

import android.content.Context
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket

/** Замечание проверки безопасности. Уровни: 2 — опасно, 1 — внимание, 0 — к сведению. */
/** key — постоянное имя: по нему сравнивают с прошлой проверкой и скрывают. «c:» — настройки, остальное — сеть. */
data class SecurityFinding(val level: Int, val title: String, val detail: String, val advice: String, val key: String = "")

/** Правила общие для трёх систем: Resources/security/security.json. */
class SecurityRules(json: String) {
    class Hit(val level: Int, val title: String, val advice: String)
    class Port(val port: Int, val level: Int?, val title: String, val advice: String, val send: String?, val expect: Regex?, val hit: Hit?)
    class Web(val ports: List<Int>, val level: Int, val title: String, val advice: String)
    class Snmp(val community: String, val level: Int, val title: String, val advice: String)
    class Rule(val id: String, val kinds: Set<String>, val level: Int, val title: String, val advice: String, val find: Regex?, val only: Regex?, val unless: Regex?)
    class Detect(val kind: String, val find: Regex)

    private val o = JSONObject(json)
    private fun JSONArray.items() = (0 until length()).map { getJSONObject(it) }
    private fun JSONObject.str(k: String): String? = if (has(k)) getString(k) else null
    private fun rx(s: String) = Regex(s, RegexOption.IGNORE_CASE)

    val ports = o.getJSONArray("ports").items().map { p ->
        Port(p.getInt("port"), if (p.has("level")) p.getInt("level") else null, p.getString("title"), p.getString("advice"), p.str("send"), p.str("expect")?.let { Regex(it) },
            p.optJSONObject("hit")?.let { Hit(it.getInt("level"), it.getString("title"), it.getString("advice")) })
    }
    val web = o.getJSONObject("web").let { w -> Web(w.getJSONArray("ports").let { a -> (0 until a.length()).map { a.getInt(it) } }, w.getInt("level"), w.getString("title"), w.getString("advice")) }
    val snmp = o.getJSONArray("snmp").items().map { Snmp(it.getString("community"), it.getInt("level"), it.getString("title"), it.getString("advice")) }
    val rules = o.getJSONArray("rules").items().map { r ->
        Rule(r.getString("id"), r.getJSONArray("kinds").let { a -> (0 until a.length()).map { a.getString(it) }.toSet() }, r.getInt("level"), r.getString("title"), r.getString("advice"),
            r.str("find")?.let(::rx), r.str("only")?.let(::rx), r.str("unless")?.let(::rx))
    }
    val detect = o.getJSONArray("detect").items().map { Detect(it.getString("kind"), rx(it.getString("find"))) }
    val mask = rx(o.getString("mask"))

    companion object {
        private var shared: SecurityRules? = null
        /** Читает файл: вызывать не из главного потока. */
        @Synchronized fun get(ctx: Context): SecurityRules = shared ?: SecurityRules(ctx.assets.open("security.json").bufferedReader().use { it.readText() }).also { shared = it }
    }
}

/** Проверка сохранённых настроек. К устройствам не подключается. */
object SecurityConfig {
    class Line(val n: Int, val text: String)
    private val inline = Regex("^(/[a-z0-9 -]+?) ((add|set) .*)$", RegexOption.IGNORE_CASE)

    /** Настройки в виде плоских строк «раздел | команда» с номерами строк исходного текста. */
    fun flatten(kind: String, text: String): List<Line> {
        val src = text.split('\n').map { it.removeSuffix("\r") }; val out = ArrayList<Line>()
        when (kind) {
            "mikrotik" -> {
                var path = ""; var i = 0
                while (i < src.size) {
                    val n = i + 1; var l = src[i++]
                    while (l.endsWith('\\') && i < src.size) l = l.dropLast(1) + src[i++].trimStart(' ')
                    l = l.trim()
                    val m = inline.find(l)
                    when {
                        l.isEmpty() -> {}
                        l[0] == '#' -> out += Line(n, l)
                        l[0] == '/' -> if (m != null) out += Line(n, m.groupValues[1] + " | " + m.groupValues[2]) else path = l
                        else -> out += Line(n, "$path | $l")
                    }
                }
            }
            "cisco", "huawei" -> {
                val stack = ArrayList<Pair<Int, String>>()
                src.forEachIndexed { i, l ->
                    val t = l.trim()
                    if (t.isEmpty()) return@forEachIndexed
                    if (t[0] == '!' || t == "#") { stack.clear(); return@forEachIndexed }
                    val d = l.takeWhile { it == ' ' }.length
                    while (stack.isNotEmpty() && stack.last().first >= d) stack.removeAt(stack.size - 1)
                    stack += d to t
                    out += Line(i + 1, stack.joinToString(" | ") { it.second })
                }
            }
            "fortigate" -> {
                val stack = ArrayList<String>()
                src.forEachIndexed { i, l ->
                    val t = l.trim()
                    when {
                        t.isEmpty() || t[0] == '#' -> {}
                        t == "next" -> if (stack.lastOrNull()?.startsWith("edit ") == true) stack.removeAt(stack.size - 1)
                        t == "end" -> while (stack.isNotEmpty()) if (stack.removeAt(stack.size - 1).startsWith("config ")) break
                        else -> {
                            out += Line(i + 1, (stack + t).joinToString(" | "))
                            if (t.startsWith("config ") || t.startsWith("edit ")) stack += t
                        }
                    }
                }
            }
            "openwrt" -> {
                var pkg = ""; var n = 0; var section: StringBuilder? = null
                fun flush() { section?.let { out += Line(n, it.toString()) }; section = null }
                src.forEachIndexed { i, l ->
                    val t = l.trim()
                    when {
                        t.isEmpty() || t[0] == '#' -> {}
                        t.startsWith("package ") -> { flush(); pkg = t.drop(8).trim() }
                        t.startsWith("config ") -> { flush(); n = i + 1; section = StringBuilder("$pkg | $t |") }
                        else -> section?.append(' ')?.append(t)
                    }
                }
                flush()
            }
            else -> src.forEachIndexed { i, l -> if (l.isNotBlank()) out += Line(i + 1, l.trim()) }
        }
        return out
    }

    /** Тип устройства по тексту настроек: для «своей команды». */
    fun detect(text: String, rules: SecurityRules): String? {
        val l = text.split('\n').map { it.removeSuffix("\r") }
        return rules.detect.firstOrNull { d -> l.any { d.find.containsMatchIn(it) } }?.kind
    }

    fun check(kind: String, text: String, rules: SecurityRules): List<SecurityFinding> {
        val lines = flatten(kind, text)
        fun has(r: Regex) = lines.any { r.containsMatchIn(it.text) }
        return rules.rules.filter { kind in it.kinds }.mapNotNull { r ->
            if (r.only != null && !has(r.only) || r.unless != null && has(r.unless)) return@mapNotNull null
            var detail = "такой защиты в настройках нет"
            if (r.find != null) {
                val hits = lines.filter { r.find.containsMatchIn(it.text) }
                if (hits.isEmpty()) return@mapNotNull null
                // Пароли и ключи не показываем: отчёт могут переслать.
                detail = hits.take(3).joinToString("\n") { h -> val s = rules.mask.replace(h.text, "$1 •••"); "строка ${h.n}: " + if (s.length > 160) s.take(160) + "…" else s } +
                    if (hits.size > 3) "\nи ещё строк: ${hits.size - 3}" else ""
            }
            SecurityFinding(r.level, r.title, detail, r.advice, "c:${r.id}")
        }
    }
}

/** Проверка одного устройства сети. Пароли не подбираются, настройки не меняются. */
object SecurityProbe {
    private fun open(host: String, port: Int): Boolean = try { Socket().use { it.connect(InetSocketAddress(host, port), 1000) }; true } catch (_: Exception) { false }

    /** Подключиться, отправить строку и прочитать ответ. Байты — в Latin-1, чтобы проверять их выражениями. */
    private fun talk(host: String, port: Int, send: String?, timeout: Int = 2000, enough: (String) -> Boolean = { false }): String {
        val got = ByteArrayOutputStream(); val until = System.nanoTime() + timeout * 1_000_000L
        fun text() = got.toString("ISO-8859-1")
        try {
            Socket().use { s ->
                s.connect(InetSocketAddress(host, port), timeout)
                if (send != null) { s.getOutputStream().write(send.toByteArray(Charsets.ISO_8859_1)); s.getOutputStream().flush() }
                val buf = ByteArray(16384)
                while (got.size() < 65536) {
                    val left = (until - System.nanoTime()) / 1_000_000
                    if (left <= 0) break
                    s.soTimeout = left.toInt()
                    val n = s.getInputStream().read(buf)
                    if (n < 0) break
                    got.write(buf, 0, n)
                    if (enough(text())) break
                }
            }
        } catch (_: Exception) {}   // таймаут или обрыв: разбираем то, что успело прийти
        return text()
    }

    private val auth = Regex("^WWW-Authenticate: *(Basic|Digest)", setOf(RegexOption.IGNORE_CASE, RegexOption.MULTILINE))
    private val form = Regex("<input[^>]*type=[\"']?password", RegexOption.IGNORE_CASE)
    private val location = Regex("^Location: *([^\\r\\n]+)", setOf(RegexOption.IGNORE_CASE, RegexOption.MULTILINE))

    /** Есть ли по http:// страница, которая спрашивает пароль. Перенаправление на https — это хорошо. */
    private fun login(host: String, port: Int): Boolean {
        var path = "/"
        repeat(3) {
            val r = talk(host, port, "GET $path HTTP/1.0\r\nHost: $host\r\nUser-Agent: SysAdminTool\r\nConnection: close\r\n\r\n", 3000)
            if (!r.startsWith("HTTP/")) return false
            if (Regex("^HTTP/\\S+ 401").containsMatchIn(r) && auth.containsMatchIn(r) || form.containsMatchIn(r)) return true
            if (!Regex("^HTTP/\\S+ 30[12378]").containsMatchIn(r)) return false
            path = redirect(location.find(r)?.groupValues?.get(1)?.trim() ?: return false, host, port) ?: return false
        }
        return false
    }

    /** Путь на том же устройстве и порту или null, если уводят на https или другой адрес. */
    fun redirect(to: String, host: String, port: Int): String? {
        if (to.startsWith("http://", ignoreCase = true)) {
            val rest = to.drop(7); val at = rest.substringBefore('/')
            if (at != "$host:$port" && !(at == host && port == 80)) return null
            return "/" + rest.substringAfter('/', "")
        }
        if ("://" in to || to.startsWith("//")) return null
        return if (to.startsWith('/')) to else "/$to"
    }

    fun snmp(host: String, community: String, port: Int = 161): String? {
        for (v2 in listOf(true, false)) {
            // Любой ответ, даже пустой, значит, что строка подошла.
            try { SnmpClient(InetAddress.getByName(host), port, community, v2, 800, 2).use { return it.get("1.3.6.1.2.1.1.1.0")?.text ?: "" } } catch (_: SnmpException) {}
        }
        return null
    }

    suspend fun check(host: String, p: SecurityRules.Port): SecurityFinding? = withContext(Dispatchers.IO) {
        if (!open(host, p.port)) return@withContext null
        val at = "порт ${p.port}"
        if (p.expect != null && p.hit != null && p.expect.containsMatchIn(talk(host, p.port, p.send) { p.expect.containsMatchIn(it) })) SecurityFinding(p.hit.level, p.hit.title, at, p.hit.advice, "p:${p.port}!")
        else p.level?.let { SecurityFinding(it, p.title, at, p.advice, "p:${p.port}") }
    }

    suspend fun check(host: String, w: SecurityRules.Web, port: Int): SecurityFinding? = withContext(Dispatchers.IO) {
        if (open(host, port) && login(host, port)) SecurityFinding(w.level, w.title, "http://$host" + if (port == 80) "" else ":$port", w.advice, "w:$port") else null
    }

    suspend fun check(host: String, s: SecurityRules.Snmp): SecurityFinding? = withContext(Dispatchers.IO) {
        val first = snmp(host, s.community)?.lineSequence()?.first() ?: return@withContext null
        SecurityFinding(s.level, s.title, "порт 161" + if (first.isNotEmpty()) ", ответ: ${first.take(80)}" else "", s.advice, "s:${s.community}")
    }
}
