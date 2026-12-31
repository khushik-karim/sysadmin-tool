package local.sysadmintool.core

import local.sysadmintool.tools.CertTarget
import local.sysadmintool.tools.MonTarget
import local.sysadmintool.tools.MonitorState
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener

/**
 * Резервная копия настроек: один файл JSON для macOS, Windows и Android.
 * Токен Telegram, журнал падений и история проверок в файл не попадают.
 */
class Backup(
    val nodes: List<MonitorList.Row>, val devices: List<Device>, val certs: List<CertTarget>, val wake: List<Wake>, val settings: Settings,
    /** Правила уведомлений групп; пустое имя — общее. */
    val rules: Map<String, AlertRule> = emptyMap(), val plan: List<IPPlan.Entry> = emptyList(), val pools: List<IPPlan.Pool> = emptyList(), val agents: List<Agent> = emptyList(),
    // Заполняется при чтении
    val nodeErrors: List<String> = emptyList(), val skipped: Int = 0, val created: Long? = null, val source: String = "",
) {
    /** mac — в нижнем регистре через двоеточие; пусто — неизвестен (Android 10+ его не показывает). */
    data class Device(val mac: String, val ip: String, val name: String, val label: String?, val note: String?, val kind: String?, val first: Long, val last: Long)
    data class Wake(val name: String, val mac: String, val target: String, val port: Int)
    data class Settings(val interval: Int? = null, val notify: Boolean? = null, val quiet: Boolean? = null, val quietFrom: Int? = null,
                        val quietTo: Int? = null, val certsNotify: Boolean? = null) {
        val isEmpty get() = this == Settings()
    }
    /** Агент «Скорости LAN»; code — только если пользователь попросил сохранить коды. */
    data class Agent(val host: String, val name: String, val auto: Boolean, val code: String?)
    class BadFile(message: String) : Exception(message)

    val isEmpty get() = nodes.isEmpty() && devices.isEmpty() && certs.isEmpty() && wake.isEmpty() && settings.isEmpty && rules.isEmpty() && plan.isEmpty() && pools.isEmpty() && agents.isEmpty()

    fun write(source: String): ByteArray {
        fun item(vararg pairs: Pair<String, Any?>) = JSONObject().also { o -> pairs.forEach { (k, v) -> if (v != null && v != "") o.put(k, v) } }
        fun <T> list(items: List<T>, f: (T) -> JSONObject) = JSONArray(items.take(MAX_ITEMS).map(f))
        return JSONObject()
            .put("format", FORMAT).put("version", VERSION).put("source", source).put("created", System.currentTimeMillis() / 1000)
            .put("nodes", list(nodes) { item("kind" to it.kind.name.lowercase(), "address" to it.address, "port" to it.port.takeIf { p -> p > 0 },
                "comment" to it.comment, "group" to it.group, "parent" to it.parent, "paused" to if (it.paused) true else null, "rule" to it.rule?.json()) })
            .put("devices", list(devices.sortedByDescending { it.last }) { item("mac" to it.mac, "ip" to it.ip, "name" to it.name, "label" to it.label,
                "note" to it.note, "kind" to it.kind, "first" to it.first / 1000, "last" to it.last / 1000) })
            .put("certs", list(certs) { item("host" to it.host, "port" to it.port) })
            .put("wol", list(wake) { item("name" to it.name, "mac" to it.mac, "target" to it.target, "port" to it.port) })
            .put("settings", item("interval" to settings.interval, "notify" to settings.notify, "quiet" to settings.quiet,
                "quietFrom" to settings.quietFrom, "quietTo" to settings.quietTo, "certsNotify" to settings.certsNotify))
            .put("rules", JSONArray(rules.toSortedMap().map { (g, r) -> JSONObject().put("group", g).put("rule", r.json()) }))
            .put("ipplan", list(plan.sortedByDescending { it.last ?: Long.MAX_VALUE }) { item("ip" to it.ip, "reserved" to if (it.reserved) true else null, "name" to it.name, "note" to it.note,
                "owner" to it.owner, "mac" to it.mac, "host" to it.host, "last" to it.last?.let { t -> t / 1000 }) })
            .put("dhcp", JSONArray(pools.map { JSONObject().put("subnet", it.subnet).put("from", it.from).put("to", it.to) }))
            .put("agents", list(agents) { item("host" to it.host, "name" to it.name, "auto" to it.auto, "code" to it.code) })
            .toString(2).toByteArray()
    }

    companion object {
        const val FORMAT = "sysadmin-tool-backup"
        const val VERSION = 1
        const val MAX_BYTES = 10_000_000
        const val MAX_ITEMS = 10_000
        private val INTERVALS = listOf(10, 30, 60, 300)

        /** Файл могли поправить руками или повредить: каждую запись проверяем, негодные пропускаем. */
        fun read(data: ByteArray): Backup {
            if (data.size > MAX_BYTES) throw BadFile("Файл слишком большой для резервной копии.")
            val notBackup = BadFile("Это не файл резервной копии SysAdmin Tool.")
            val root = try { JSONTokener(String(data).removePrefix("\uFEFF")).nextValue() as? JSONObject }
                catch (e: org.json.JSONException) { null }
                catch (e: StackOverflowError) { null }
            val version = root?.let { int(it, "version") }
            if (root == null || str(root, "format") != FORMAT || version == null || version < 1) throw notBackup
            if (version > VERSION) throw BadFile("Файл сделан в более новой версии программы. Обновите SysAdmin Tool и повторите.")

            var skipped = 0
            fun items(key: String): List<JSONObject> {
                val list = root.opt(key) as? JSONArray ?: return emptyList()
                val good = (0 until minOf(list.length(), MAX_ITEMS)).mapNotNull { list.opt(it) as? JSONObject }
                skipped += list.length() - good.size
                return good
            }

            val nodes = ArrayList<MonitorList.Row>()
            val errors = ArrayList<String>()
            for (o in items("nodes")) {
                val address = str(o, "address").orEmpty().trim()
                val kind = when (str(o, "kind")) { "ping" -> MonTarget.Kind.PING; "tcp" -> MonTarget.Kind.TCP; "http" -> MonTarget.Kind.HTTP; else -> null }
                if (kind == null) { errors += "${address.take(60)}: неизвестный тип"; continue }
                val port = if (kind == MonTarget.Kind.TCP) int(o, "port") ?: 0 else 0
                if (address.length > 2000) { errors += "${address.take(60)}…: слишком длинный адрес"; continue }
                val problem = MonitorState.problem(kind, address, port)
                if (problem != null) { errors += "${address.take(60)}: $problem"; continue }
                nodes += MonitorList.Row(kind, if (kind == MonTarget.Kind.HTTP) address else Validator.host(address) ?: address, port, line(str(o, "comment"), 200),
                    line(str(o, "group"), 60), line(str(o, "parent"), 2100), bool(o, "paused") ?: false, AlertRule.parse(o.opt("rule")))
            }

            val now = System.currentTimeMillis()
            val seen = HashSet<String>()
            val devices = ArrayList<Device>()
            for (o in items("devices")) {
                val mac = mac(str(o, "mac"))
                val ip = str(o, "ip")?.takeIf { Validator.isIPv4(it) || Validator.isIPv6(it) }
                val key = mac ?: ip
                if (key == null) { skipped++; continue }
                if (!seen.add(key)) continue
                val last = date(o, "last") ?: now
                devices += Device(mac.orEmpty(), ip.orEmpty(), line(str(o, "name"), 200).orEmpty(), line(str(o, "label"), 80), text(str(o, "note"), 500),
                    str(o, "kind")?.takeIf { k -> DeviceKind.entries.any { it.key == k } }, minOf(date(o, "first") ?: last, last), last)
            }

            val certs = LinkedHashSet<CertTarget>()
            for (o in items("certs")) {
                val h = Validator.host(str(o, "host").orEmpty().lowercase())
                val p = port(o, 443)
                if (h.isNullOrEmpty() || p == null) skipped++ else certs += CertTarget(h, p)
            }

            seen.clear()
            val wake = ArrayList<Wake>()
            for (o in items("wol")) {
                val mac = mac(str(o, "mac"))
                val target = Validator.host(str(o, "target") ?: "255.255.255.255")
                val p = port(o, 9)
                if (mac == null || target.isNullOrEmpty() || p == null) { skipped++; continue }
                if (seen.add(mac)) wake += Wake(line(str(o, "name"), 200) ?: mac, mac, target, p)
            }

            val settings = (root.opt("settings") as? JSONObject)?.let { s ->
                fun minute(k: String) = int(s, k)?.takeIf { it in 0 until 1440 }
                Settings(int(s, "interval")?.takeIf { it in INTERVALS }, bool(s, "notify"), bool(s, "quiet"), minute("quietFrom"), minute("quietTo"), bool(s, "certsNotify"))
            } ?: Settings()
            val rules = LinkedHashMap<String, AlertRule>()
            for (o in items("rules")) {
                val r = AlertRule.parse(o.opt("rule"))
                if (r == null) skipped++ else rules[line(str(o, "group"), 60).orEmpty()] = r
            }

            seen.clear()
            val plan = ArrayList<IPPlan.Entry>()
            for (o in items("ipplan")) {
                val ip = str(o, "ip")?.takeIf { a -> Validator.isIPv4(a) && a.split(".").none { it.length > 1 && it.startsWith("0") } }
                if (ip == null) { skipped++; continue }
                if (!seen.add(ip)) continue
                val e = IPPlan.Entry(ip, bool(o, "reserved") ?: false, line(str(o, "name"), 80), text(str(o, "note"), 500), mac(str(o, "owner")), mac(str(o, "mac")), line(str(o, "host"), 200), date(o, "last"))
                if (e.isEmpty) skipped++ else plan += e
            }

            val pools = LinkedHashMap<String, IPPlan.Pool>()
            for (o in items("dhcp")) {
                val p = IPPlan.checkedPool(str(o, "subnet").orEmpty(), str(o, "from").orEmpty(), str(o, "to").orEmpty())
                if (p == null) skipped++ else pools[p.subnet] = p
            }

            seen.clear()
            val agents = ArrayList<Agent>()
            for (o in items("agents")) {
                val host = str(o, "host").orEmpty().trim()
                if (host.length > 300 || LanAgents.split(host) == null) { skipped++; continue }
                val code = str(o, "code")?.trim()?.takeIf { it.length <= 100 && LanCode.clean(it).length >= 8 }
                if (seen.add(host)) agents += Agent(host, LanSpeed.clean(str(o, "name").orEmpty()), bool(o, "auto") ?: true, code)
            }
            return Backup(nodes, devices, certs.toList(), wake, settings, rules, plan, pools.values.toList(), agents, errors, skipped, date(root, "created"), line(str(root, "source"), 60).orEmpty())
        }

        private fun str(o: JSONObject, k: String) = o.opt(k) as? String
        private fun bool(o: JSONObject, k: String) = o.opt(k) as? Boolean
        private fun int(o: JSONObject, k: String): Int? = (o.opt(k) as? Number)?.toDouble()?.takeIf { Math.abs(it) < 1e9 && it == Math.rint(it) }?.toInt()
        private fun port(o: JSONObject, def: Int): Int? = if (!o.has("port")) def else int(o, "port")?.takeIf { it in 1..65535 }
        /** Секунды с 1970 года → мс; даты из будущего и до 2000 года отбрасываем. */
        private fun date(o: JSONObject, k: String): Long? =
            (o.opt(k) as? Number)?.toDouble()?.takeIf { it >= 946_684_800 && it <= System.currentTimeMillis() / 1000 + 86400 }?.let { it.toLong() * 1000 }

        fun mac(s: String?): String? {
            val p = s.orEmpty().lowercase().replace('-', ':').split(':')
            if (p.size != 6 || !p.all { x -> x.length in 1..2 && x.all { it in '0'..'9' || it in 'a'..'f' } }) return null
            return p.joinToString(":") { it.padStart(2, '0') }.takeIf { it != "00:00:00:00:00:00" }
        }

        private fun line(s: String?, max: Int) = text(s?.replace(Regex("\\s+"), " "), max)
        /** Заметка может быть в несколько строк. */
        private fun text(s: String?, max: Int): String? = s.orEmpty().trim().take(max).let { if (it.lastOrNull()?.isHighSurrogate() == true) it.dropLast(1) else it }.trim().ifEmpty { null }

        /** «Добавлено: 3, обновлено: 1, без изменений: 5». */
        fun summary(added: Int, updated: Int, same: Int, noAddress: Int = 0): String = listOfNotNull(
            "Добавлено: $added", "обновлено: $updated".takeIf { updated > 0 }, "без изменений: $same".takeIf { same > 0 },
            "пропущено (нет IP или он повторяется): $noAddress".takeIf { noAddress > 0 },
        ).joinToString(", ")
    }
}
