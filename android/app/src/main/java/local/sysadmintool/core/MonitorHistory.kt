package local.sysadmintool.core

import android.content.Context
import java.io.File
import java.io.IOException
import java.util.Locale
import java.util.TimeZone

/**
 * История проверок за 70 дней (отчёту нужен весь прошлый месяц): по каждому узлу суммы за каждые 10 минут. Работает в главном потоке.
 * Файл узла только дописывается; строки одной десятиминутки при чтении складываются, поэтому сбой ничего не портит.
 * Строка: номер_десятиминутки удачно неудачно сумма_мс макс_мс
 */
class MonitorHistory(ctx: Context) {
    class Bucket(val start: Long, val seconds: Int = SLOT, var ok: Int = 0, var fail: Int = 0, var sum: Double = 0.0, var max: Double = 0.0) {
        val total get() = ok + fail
        val avg: Double? get() = if (ok > 0) sum / ok else null
        val share: Double? get() = if (total > 0) ok.toDouble() / total else null
        fun add(b: Bucket) { ok += b.ok; fail += b.fail; sum += b.sum; max = maxOf(max, b.max) }
    }

    private val dir = File(ctx.filesDir, "history")
    private val data = HashMap<String, MutableList<Bucket>>()
    private val pending = HashMap<String, Pair<Bucket, Long>>()
    private fun file(id: String) = File(dir, id.filter { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' || it == '-' } + ".txt")
    private fun now() = System.currentTimeMillis() / 1000

    fun record(id: String, ms: Double?) {
        val now = now()
        val start = now / SLOT * SLOT
        fun one() = if (ms != null) Bucket(start, ok = 1, sum = ms, max = ms) else Bucket(start, fail = 1)
        val list = load(id)
        val last = list.lastOrNull()
        if (last != null && last.start >= start) last.add(one()) else list += one()
        if (pending[id]?.let { it.first.start != start } == true) flush(id)
        val p = pending[id]?.also { it.first.add(one()) } ?: (one() to now).also { pending[id] = it }
        if (now - p.second >= 120) flush(id)
    }

    fun flushAll() = pending.keys.toList().forEach { flush(it) }

    private fun flush(id: String) {
        val b = pending.remove(id)?.first ?: return
        try { dir.mkdirs(); file(id).appendText(line(b)) } catch (_: IOException) {}
    }

    private fun line(b: Bucket) = String.format(Locale.ROOT, "%d %d %d %.1f %.1f\n", b.start / SLOT, b.ok, b.fail, b.sum, b.max)

    private fun load(id: String): MutableList<Bucket> = data.getOrPut(id) {
        val by = java.util.TreeMap<Long, Bucket>()
        var lines = 0
        val now = now() / SLOT
        try {
            val f = file(id)
            if (f.exists()) f.forEachLine { l ->
                lines++
                val p = l.split(' ')
                if (p.size != 5) return@forEachLine
                val s = p[0].toLongOrNull() ?: return@forEachLine
                val ok = p[1].toIntOrNull() ?: return@forEachLine
                val fail = p[2].toIntOrNull() ?: return@forEachLine
                val sum = p[3].toDoubleOrNull() ?: return@forEachLine
                val max = p[4].toDoubleOrNull() ?: return@forEachLine
                if (s < now - KEEP_DAYS * 86400L / SLOT || s > now || ok < 0 || fail < 0 || !sum.isFinite() || !max.isFinite()) return@forEachLine
                val b = Bucket(s * SLOT, SLOT, ok, fail, sum, max)
                by[s]?.add(b) ?: run { by[s] = b }
            }
            // Старое и лишние строки убираем, чтобы файл не рос.
            if (lines > by.size * 3 / 2 + 50) {
                val tmp = File(dir, f.name + ".tmp")
                tmp.writeText(by.values.joinToString("") { line(it) })
                tmp.renameTo(f)
            }
        } catch (_: IOException) {}
        by.values.toMutableList()
    }

    fun remove(id: String) { data.remove(id); pending.remove(id); file(id).delete() }

    /** Сумма за последние секунды. */
    fun total(id: String, seconds: Int): Bucket {
        val r = Bucket(now() - seconds, seconds)
        load(id).forEach { if (it.start > r.start) r.add(it) }
        return r
    }

    /** Десятиминутки с from до to (секунды Unix), по порядку. */
    fun range(id: String, from: Long, to: Long): List<Bucket> = load(id).filter { it.start in from until to && it.total > 0 }

    /** Отрезки подряд по [seconds], последний включает текущий момент; пустые — без проверок. */
    fun series(id: String, seconds: Int, count: Int): List<Bucket> {
        val shift = TimeZone.getDefault().getOffset(System.currentTimeMillis()) / 1000L
        val begin = ((now() + shift) / seconds + 1) * seconds - shift - seconds.toLong() * count
        val r = List(count) { Bucket(begin + it.toLong() * seconds, seconds) }
        load(id).forEach { b -> if (b.start >= begin) r.getOrNull(((b.start - begin) / seconds).toInt())?.add(b) }
        return r
    }

    companion object {
        const val SLOT = 600
        private const val KEEP_DAYS = 70
        /** 99,996 % не должно выглядеть как 100 %. */
        fun percent(share: Double?) = when { share == null -> "—"; share >= 1 -> "100%"; else -> "${(Math.floor(share * 10000) / 100).fmt(2)}%" }
    }
}
