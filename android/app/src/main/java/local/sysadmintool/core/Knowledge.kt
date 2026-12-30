package local.sysadmintool.core

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

/** База знаний по стандартам сети. Статьи общие для трёх систем: Resources/knowledge/knowledge.json. */
class Knowledge(json: String) {
    /** Часть статьи: рисунок, заголовок, текст, важное, список или таблица. */
    class Block(val pic: String?, val alt: String?, val h: String?, val text: String?, val note: String?, val list: List<String>, val head: List<String>, val rows: List<List<String>>)
    class Article(val id: String, val title: String, val summary: String, val tags: String, val refs: List<String>, val blocks: List<Block>)
    class Section(val title: String, val articles: List<Article>)
    /** Найденная статья и место в ней. */
    class Hit(val article: Article, val place: String)

    val sections: List<Section> = JSONObject(json).getJSONArray("sections").objects().map { s ->
        Section(s.getString("title"), s.getJSONArray("articles").objects().map { a ->
            Article(a.getString("id"), a.getString("title"), a.getString("summary"), a.getString("tags"), a.getJSONArray("refs").strings(), a.getJSONArray("blocks").objects().map { b ->
                fun text(k: String) = if (b.has(k)) b.getString(k) else null
                val rows = b.optJSONArray("rows")
                Block(text("pic"), text("alt"), text("h"), text("text"), text("note"), b.optJSONArray("list")?.strings().orEmpty(), b.optJSONArray("head")?.strings().orEmpty(),
                    if (rows == null) emptyList() else (0 until rows.length()).map { rows.getJSONArray(it).strings() })
            })
        })
    }
    val articles get() = sections.flatMap { it.articles }

    /** Сначала совпадения в названии, затем в одной строке, затем в ключевых словах и во всей статье. */
    fun find(q: String): List<Hit> {
        val w = words(q); if (w.isEmpty()) return emptyList()
        return articles.mapNotNull { a ->
            val parts = a.blocks.flatMap { b -> listOfNotNull(b.h, b.text, b.note) + b.list + b.rows.map { it.joinToString(" · ") } }
            val place = parts.firstOrNull { has(it, w) }
            val rank = if (has(a.title, w)) 0 else if (place != null) 1 else if (has(a.tags + " " + a.summary, w)) 2
                else if (has((listOf(a.title, a.tags, a.summary) + parts + a.refs + a.blocks.flatMap { it.head }).joinToString("\n"), w)) 3 else return@mapNotNull null
            rank to Hit(a, place ?: a.summary)
        }.sortedBy { it.first }.map { it.second }
    }

    companion object {
        @Volatile private var shared: Knowledge? = null
        @Synchronized fun get(ctx: Context): Knowledge = shared ?: Knowledge(ctx.assets.open("knowledge.json").bufferedReader().use { it.readText() }).also { shared = it }

        /** Рисунок к статье: есть светлый и тёмный. */
        fun picture(ctx: Context, name: String, dark: Boolean): ByteArray? =
            runCatching { ctx.assets.open("pics/$name${if (dark) "-dark" else ""}.png").use { it.readBytes() } }.getOrNull()

        private fun JSONArray.objects() = (0 until length()).map { getJSONObject(it) }
        private fun JSONArray.strings() = (0 until length()).map { getString(it) }

        private fun fold(s: String) = s.lowercase().replace('ё', 'е')
        fun words(q: String) = fold(q).split(Regex("\\s+")).filter { it.isNotEmpty() }

        /** Все слова есть в тексте. Число ищется целиком: 22 не найдёт 220. */
        fun has(text: String, words: List<String>): Boolean {
            val t = fold(text)
            return words.all { w ->
                if (!w.all { it in '0'..'9' }) return@all w in t
                var i = t.indexOf(w)
                while (i >= 0) {
                    if ((i == 0 || !t[i - 1].isDigit()) && (i + w.length == t.length || !t[i + w.length].isDigit())) return@all true
                    i = t.indexOf(w, i + 1)
                }
                false
            }
        }

        /** Ссылка на текст RFC; у остальных источников открытых страниц нет. */
        fun link(ref: String): String? = if (ref.startsWith("RFC ")) ref.drop(4).toIntOrNull()?.let { "https://www.rfc-editor.org/rfc/rfc$it" } else null

        /** Ширина столбцов по длине текста. Если не помещаются, таблицу можно прокрутить вбок. */
        fun widths(b: Block, total: Float, char: Float, cap: Int): List<Float> {
            val pad = 22f
            val word = b.head.indices.map { i -> (b.rows.map { it[i] } + b.head[i]).flatMap { it.split(' ') }.maxOf { it.length } }
            val full = b.head.indices.map { i -> (b.rows.map { it[i] } + b.head[i]).maxOf { it.length } }
            val want = full.indices.map { maxOf(minOf(full[it], cap), word[it]) * char + pad }
            val free = total - want.sum()
            if (free >= 0) {
                val need = full.indices.map { maxOf(0f, full[it] * char + pad - want[it]) }
                val all = need.sum()
                return want.indices.map { if (all == 0f) want[it] + (if (it == want.lastIndex) free else 0f) else want[it] + need[it] / all * free }
            }
            // Сначала пробуем сжать до самых длинных слов: так таблица чаще видна целиком.
            val least = word.map { it * char + pad }
            if (least.sum() > total) return want
            val extra = want.indices.map { want[it] - least[it] }
            return want.indices.map { least[it] + extra[it] / extra.sum() * (total - least.sum()) }
        }
    }
}
