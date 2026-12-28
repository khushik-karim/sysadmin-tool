package local.sysadmintool.core

/** Разбор и сравнение настроек сетевого оборудования. */
object ConfigText {
    /** Перевод строк, управляющие последовательности терминала и пробелы в конце строк — не настройки. */
    fun clean(s: String): String {
        val l = s.replace("\r\n", "\n").replace("\r", "").replace(Regex("\u001B\\[[0-9;?]*[A-Za-z]"), "").split('\n').map { it.trimEnd(' ', '\t', '\u0000') }
        val a = l.indexOfFirst { it.isNotEmpty() }
        return if (a < 0) "" else l.subList(a, l.indexOfLast { it.isNotEmpty() } + 1).joinToString("\n") + "\n"
    }

    /** Строки, которые меняются сами: время выгрузки, размер, поправка часов. */
    private val volatile = Regex("^(# .* by RouterOS|Building configuration|Current configuration ?:|! Last configuration change at|! NVRAM config last updated|!Time:|ntp clock-period|## Last commit:|#conf_file_ver=)", RegexOption.IGNORE_CASE)

    fun lines(s: String): List<String> = s.removeSuffix("\n").split('\n').filter { !isVolatile(it) }
    fun isVolatile(s: String) = volatile.containsMatchIn(s)

    private val refusal = Regex("^\\s*(% ?(invalid|unknown|incomplete|ambiguous|authorization|unrecognized)|bad command|syntax error|expected |error:|unknown action|command fail|.*(command )?not found$|.*permission denied)", RegexOption.IGNORE_CASE)
    private val pager = Regex("^-+ ?\\(?more.*-+$", RegexOption.IGNORE_CASE)

    /** Вместо настроек пришёл отказ: такую копию сохранять нельзя. */
    fun problem(text: String, custom: Boolean): String? {
        val l = text.split('\n').map { it.trim() }.filter { it.isNotEmpty() }
        if (l.isEmpty()) return "устройство ничего не ответило"
        l.take(3).firstOrNull { refusal.containsMatchIn(it) }?.let { return "устройство отказало: ${it.take(120)}" }
        // Постраничный вывод обрывается на первой странице.
        if (l.any { pager.matches(it) }) return "устройство выводит настройки постранично: отключите это для пользователя"
        return if (!custom && l.size < 3) "ответ не похож на настройки: ${l[0].take(120)}" else null
    }

    /** Cisco и Huawei рвут связь сразу после вывода. Копия цела, если дошла последняя строка. */
    fun finished(text: String) = text.trimEnd().substringAfterLast('\n').trim() in listOf("end", "return")

    enum class Kind { SAME, ADD, DEL, GAP }
    data class Line(val kind: Kind, val text: String)

    /** Построчное сравнение: наибольшая общая подпоследовательность. */
    fun diff(a: List<String>, b: List<String>): List<Line> {
        var p = 0; while (p < a.size && p < b.size && a[p] == b[p]) p++
        var q = 0; while (q < a.size - p && q < b.size - p && a[a.size - 1 - q] == b[b.size - 1 - q]) q++
        val x = a.subList(p, a.size - q); val y = b.subList(p, b.size - q); val n = x.size; val m = y.size
        val out = ArrayList<Line>(); a.take(p).mapTo(out) { Line(Kind.SAME, it) }
        if (n > 0 && m > 0 && n.toLong() * m <= 4_000_000) {
            val w = m + 1; val t = IntArray((n + 1) * w)
            for (i in n - 1 downTo 0) for (j in m - 1 downTo 0) t[i * w + j] = if (x[i] == y[j]) t[(i + 1) * w + j + 1] + 1 else maxOf(t[(i + 1) * w + j], t[i * w + j + 1])
            var i = 0; var j = 0
            while (i < n || j < m) when {
                i < n && j < m && x[i] == y[j] -> { out += Line(Kind.SAME, x[i]); i++; j++ }
                i < n && (j == m || t[(i + 1) * w + j] >= t[i * w + j + 1]) -> out += Line(Kind.DEL, x[i++])
                else -> out += Line(Kind.ADD, y[j++])
            }
        } else { x.mapTo(out) { Line(Kind.DEL, it) }; y.mapTo(out) { Line(Kind.ADD, it) } }
        a.takeLast(q).mapTo(out) { Line(Kind.SAME, it) }
        return out
    }

    /** Изменения и по 3 строки вокруг, остальное свёрнуто. */
    fun hunks(d: List<Line>, around: Int = 3): List<Line> {
        val keep = BooleanArray(d.size)
        d.forEachIndexed { i, l -> if (l.kind != Kind.SAME) for (k in maxOf(0, i - around)..minOf(d.size - 1, i + around)) keep[k] = true }
        val out = ArrayList<Line>(); var skipped = 0
        fun gap() { if (skipped > 0) out += Line(Kind.GAP, "… без изменений строк: $skipped"); skipped = 0 }
        d.forEachIndexed { i, l -> if (keep[i]) { gap(); out += l } else skipped++ }
        if (out.isNotEmpty()) gap()
        return out
    }

    fun counts(d: List<Line>) = d.count { it.kind == Kind.ADD } to d.count { it.kind == Kind.DEL }
}
