package local.sysadmintool.core

/** Поиск по настройкам и сравнение двух устройств. Строка помнит раздел, в котором стоит. */
object ConfigSearch {
    data class Entry(val n: Int, val section: String, val text: String)
    class Compared(val lines: List<ConfigText.Line>, val same: Int, val onlyA: Int, val onlyB: Int)

    /** Тип по настройкам устройства; для «своей команды» — по тексту. */
    fun kind(kind: String, text: String, rules: SecurityRules): String = if (kind == "custom") SecurityConfig.detect(text, rules) ?: "" else kind

    fun entries(kind: String, text: String): List<Entry> {
        val src = text.split('\n').map { it.trim() }
        if (kind == "openwrt") {
            val out = ArrayList<Entry>(); var pkg = ""; var block = ""
            src.forEachIndexed { i, t ->
                when {
                    t.isEmpty() -> {}
                    t.startsWith("package ") -> { pkg = t.drop(8); block = ""; out += Entry(i + 1, "", t) }
                    t.startsWith("config ") -> { block = t; out += Entry(i + 1, pkg, t) }
                    else -> out += Entry(i + 1, if (block.isEmpty()) pkg else "$pkg | $block", t)
                }
            }
            return out
        }
        return SecurityConfig.flatten(kind, text).map { l ->
            when (kind) {
                "mikrotik" -> { val p = if (l.text.startsWith("#")) -1 else l.text.indexOf(" | "); if (p < 0) Entry(l.n, "", l.text) else Entry(l.n, l.text.take(p), l.text.drop(p + 3)) }
                "cisco", "huawei", "fortigate" -> { val t = src[l.n - 1]; Entry(l.n, if (l.text.length > t.length + 3) l.text.dropLast(t.length + 3) else "", t) }
                else -> Entry(l.n, "", l.text)
            }
        }
    }

    /** word — целиком: 192.168.1.1 не находит 192.168.1.10. */
    fun find(query: String, word: Boolean, list: List<Entry>): List<Entry> {
        val q = query.trim()
        if (q.isEmpty()) return emptyList()
        fun part(c: Char?) = c != null && (c.isLetterOrDigit() || c == '_')
        return list.filter { e ->
            var i = e.text.indexOf(q, ignoreCase = true)
            while (i >= 0) { if (!word || !part(e.text.getOrNull(i - 1)) && !part(e.text.getOrNull(i + q.length))) return@filter true; i = e.text.indexOf(q, i + 1, ignoreCase = true) }
            false
        }
    }

    /** Чем отличаются два устройства: порядок строк не важен, строки собраны по разделам. */
    fun compare(first: List<Entry>, second: List<Entry>): Compared {
        fun useful(l: List<Entry>) = l.filter { !it.text.startsWith("#") && !ConfigText.isVolatile(it.text) }
        fun rest(l: List<Entry>, other: List<Entry>): List<Entry> {
            val left = other.groupingBy { it.section to it.text }.eachCount().toMutableMap()
            return l.filter { e -> val k = e.section to e.text; val n = left[k] ?: 0; if (n > 0) left[k] = n - 1; n == 0 }
        }
        val a = useful(first); val b = useful(second); val x = rest(a, b); val y = rest(b, a)
        val gx = x.groupBy { it.section }; val gy = y.groupBy { it.section }; val lines = ArrayList<ConfigText.Line>()
        for (s in (x + y).map { it.section }.distinct()) {
            lines += ConfigText.Line(ConfigText.Kind.GAP, s.ifEmpty { "общие строки" })
            gx[s]?.mapTo(lines) { ConfigText.Line(ConfigText.Kind.DEL, it.text) }
            gy[s]?.mapTo(lines) { ConfigText.Line(ConfigText.Kind.ADD, it.text) }
        }
        return Compared(lines, a.size - x.size, x.size, y.size)
    }
}
