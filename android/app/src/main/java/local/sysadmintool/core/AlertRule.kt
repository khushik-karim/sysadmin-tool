package local.sysadmintool.core

import org.json.JSONObject
import java.util.Calendar
import java.util.Locale

/** Правило уведомлений: своё у узла, иначе у его группы, иначе общее. */
data class AlertRule(
    /** Сколько неудач подряд считать падением. */
    val fails: Int = 2,
    /** Предупреждать, если отклик дольше стольких мс; 0 — не следить. */
    val slow: Int = 0,
    /** Сообщать только в эти часы, минуты от начала суток; null — всегда. */
    val from: Int? = null, val to: Int? = null,
    val weekdays: Boolean = false,
    val channel: Channel = Channel.ALL,
    /** Сообщать и в тихие часы. */
    val always: Boolean = false,
) {
    enum class Channel(val key: String, val title: String) {
        ALL("all", "программа и Telegram"), DEVICE("device", "только программа"), TELEGRAM("telegram", "только Telegram"), NONE("none", "никуда, только в журнал");
        val toDevice get() = this == ALL || this == DEVICE
        val toTelegram get() = this == ALL || this == TELEGRAM
    }

    val hours: Pair<Int, Int>? get() = if (from != null && to != null && from != to) from to to else null

    /** Можно ли сообщать в этот день недели (1 — понедельник) и минуту суток. */
    fun open(day: Int, minute: Int): Boolean {
        if (weekdays && day > 5) return false
        val (f, t) = hours ?: return true
        return if (f <= t) minute in f until t else minute >= f || minute < t
    }

    /** Сейчас сообщать нельзя: не те часы или тихие часы. */
    fun silent(quiet: Boolean, now: Long = System.currentTimeMillis()): Boolean {
        val (d, m) = moment(now)
        return !open(d, m) || (quiet && !always)
    }

    /** Через сколько минут правило снова разрешит сообщения; 0 — уже разрешает. */
    fun wait(day: Int, minute: Int): Int {
        var d = day; var m = minute
        for (k in 0 until 8 * 1440) {
            if (open(d, m)) return k
            if (++m == 1440) { m = 0; d = d % 7 + 1 }
        }
        return 0
    }

    fun nextOpen(now: Long = System.currentTimeMillis()): Long? {
        val (d, m) = moment(now)
        return wait(d, m).takeIf { it > 0 }?.let { now + it * 60_000L }
    }

    /** «после 3 неудач, отклик дольше 200 мс, 08:00–20:00 по будням, только Telegram». */
    val summary: String get() = listOfNotNull(
        if (fails == 1) "после первой неудачи" else "после $fails неудач",
        if (slow > 0) "отклик дольше $slow мс" else null,
        hours?.let { "${time(it.first)}–${time(it.second)}" + if (weekdays) " по будням" else "" } ?: if (weekdays) "по будням" else null,
        if (channel != Channel.ALL) channel.title else null,
        if (always) "и в тихие часы" else null,
    ).joinToString(", ")

    fun json(): JSONObject = JSONObject().put("fails", fails).put("channel", channel.key).also { o ->
        if (slow > 0) o.put("slow", slow)
        hours?.let { o.put("from", it.first).put("to", it.second) }
        if (weekdays) o.put("weekdays", true)
        if (always) o.put("always", true)
    }

    companion object {
        val FAIL_CHOICES = listOf(1, 2, 3, 5, 10)
        const val MAX_SLOW = 60_000
        /** Столько медленных ответов подряд — предупреждение, столько же нормальных — отбой. */
        const val SLOW_STREAK = 3

        fun time(m: Int) = "%02d:%02d".format(Locale.ROOT, m / 60, m % 60)

        fun moment(now: Long): Pair<Int, Int> {
            val c = Calendar.getInstance().apply { timeInMillis = now }
            return (c.get(Calendar.DAY_OF_WEEK) + 5) % 7 + 1 to c.get(Calendar.HOUR_OF_DAY) * 60 + c.get(Calendar.MINUTE)
        }

        /** Негодные значения заменяются обычными. */
        fun parse(any: Any?): AlertRule? {
            val o = any as? JSONObject ?: return null
            fun int(k: String, r: IntRange) = (o.opt(k) as? Number)?.toDouble()?.takeIf { it == Math.rint(it) && it >= r.first && it <= r.last }?.toInt()
            val f = int("from", 0..1439); val t = int("to", 0..1439); val ok = f != null && t != null && f != t
            return AlertRule(int("fails", 1..100) ?: 2, int("slow", 1..MAX_SLOW) ?: 0, f.takeIf { ok }, t.takeIf { ok }, o.opt("weekdays") == true,
                Channel.entries.firstOrNull { it.key == o.opt("channel") } ?: Channel.ALL, o.opt("always") == true)
        }
    }
}
