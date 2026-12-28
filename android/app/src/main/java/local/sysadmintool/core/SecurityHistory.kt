package local.sysadmintool.core

import org.json.JSONObject

/** Что нашли в прошлый раз и какие замечания пользователь скрыл. Хранится только на этом телефоне. */
object SecurityHistory {
    class Item(val level: Int, val title: String)
    /** mac отличает устройство от чужого с тем же адресом: телефон бывает в разных сетях. */
    class Side(val at: Long, val items: Map<String, Item>, val mac: String = "")
    /** Сеть и настройки запоминаются отдельно: их можно проверять по одному. */
    class Host(val name: String = "", val net: Side? = null, val configs: Side? = null)

    data class Ignored(val host: String, val key: String, val title: String, val reason: String, val date: Long, val mac: String = "") {
        fun hides(h: String, m: String, k: String) = h == host && k == key && (isConfig(k) || same(m, mac))
        fun json(): JSONObject = JSONObject().put("host", host).put("key", key).put("title", title).put("reason", reason).put("date", date).put("mac", mac)
    }

    class Fixed(val host: String, val name: String, val title: String, val level: Int, val key: String) {
        val full get() = if (name.isEmpty()) host else "$name ($host)"
        val how get() = when {
            isConfig(key) -> "в новой копии настроек этого нет"
            key.startsWith("s:") -> "эта строка больше не подходит"
            key.startsWith("w:") -> "страница входа по http больше не открывается"
            key.endsWith("!") -> "без пароля больше не отвечает"
            else -> "служба больше не отвечает"
        }
    }

    class Found(val host: String, val name: String, val mac: String, val findings: List<SecurityFinding>)

    /** Сравнение с прошлой проверкой. Устройства, которых сейчас нет в сети, сюда не попадают. */
    class Diff(val since: Long, val fixed: List<Fixed>, val fresh: Set<String>, val same: Int) { val summary get() = "Исправлено: ${fixed.size} · Новых: ${fresh.size} · Осталось: $same" }

    fun id(host: String, key: String) = "$host $key"
    fun isConfig(key: String) = key.startsWith("c:")
    private fun same(a: String, b: String) = a.isEmpty() || b.isEmpty() || a == b

    /** Сравнить и запомнить в hosts. net и configs — адреса, проверенные сейчас до конца. null — раньше их не проверяли. */
    fun update(hosts: MutableMap<String, Host>, found: List<Found>, net: Set<String>, configs: Set<String>, ignored: Set<String>, now: Long): Diff? {
        var since = 0L; var same = 0; var compared = false; val fixed = ArrayList<Fixed>(); val fresh = LinkedHashSet<String>()
        for (d in found) {
            val was = hosts[d.host] ?: Host(); val name = d.name.ifEmpty { was.name }
            fun side(config: Boolean): Side? {
                val old = if (config) was.configs else was.net
                if (d.host !in if (config) configs else net) return old
                val cur = d.findings.filter { isConfig(it.key) == config }.associateBy { it.key }
                if (old != null && (config || same(old.mac, d.mac))) {
                    compared = true; since = maxOf(since, old.at)
                    // «Порт открыт» и «открыт без пароля» («!») — одна служба: ухудшение не «исправлено», улучшение не «новое».
                    old.items.filter { it.key !in cur && it.key + "!" !in cur }.entries.sortedWith(compareByDescending<Map.Entry<String, Item>> { it.value.level }.thenBy { it.key })
                        .mapTo(fixed) { Fixed(d.host, name, it.value.title, it.value.level, it.key) }
                    for (k in cur.keys) if (id(d.host, k) !in ignored) { if (k in old.items || "$k!" in old.items) same++ else fresh += id(d.host, k) }
                }
                return Side(now, cur.mapValues { Item(it.value.level, it.value.title) }, if (config) "" else d.mac)
            }
            val c = side(true); hosts[d.host] = Host(name, side(false), c)
        }
        // Год не виденные устройства забываем.
        hosts.values.removeAll { maxOf(it.net?.at ?: 0, it.configs?.at ?: 0) < now - 365 * 86_400_000L }
        return if (compared) Diff(since, fixed, fresh, same) else null
    }

    fun loadIgnored(p: Prefs) = p.objects("security.ignored").orEmpty().map { Ignored(it.optString("host"), it.optString("key"), it.optString("title"), it.optString("reason"), it.optLong("date"), it.optString("mac")) }
    fun saveIgnored(p: Prefs, l: List<Ignored>) = p.setObjects("security.ignored", l.map { it.json() })

    fun load(p: Prefs): MutableMap<String, Host> {
        fun side(o: JSONObject?) = o?.let { s ->
            val items = s.optJSONObject("items") ?: JSONObject()
            Side(s.optLong("at"), items.keys().asSequence().associateWith { k -> items.getJSONObject(k).let { Item(it.optInt("level"), it.optString("title")) } }, s.optString("mac"))
        }
        return p.objects("security.last").orEmpty().associateTo(LinkedHashMap()) { it.optString("host") to Host(it.optString("name"), side(it.optJSONObject("net")), side(it.optJSONObject("configs"))) }
    }

    fun save(p: Prefs, hosts: Map<String, Host>) {
        fun json(s: Side?): JSONObject? = s?.let { x ->
            JSONObject().put("at", x.at).put("mac", x.mac).put("items", JSONObject().apply { x.items.forEach { (k, v) -> put(k, JSONObject().put("level", v.level).put("title", v.title)) } })
        }
        p.setObjects("security.last", hosts.map { (h, v) -> JSONObject().put("host", h).put("name", v.name).put("net", json(v.net)).put("configs", json(v.configs)) })
    }
}
