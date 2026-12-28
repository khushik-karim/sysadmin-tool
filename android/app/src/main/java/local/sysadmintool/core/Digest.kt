package local.sysadmintool.core

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import local.sysadmintool.tools.CertsState
import local.sysadmintool.tools.MonitorState
import local.sysadmintool.tools.digestText
import java.util.Calendar

/** Сводка в Telegram: раз в день или в неделю одно сообщение о том, что было и что скоро истечёт. */
class Digest private constructor(private val ctx: Context, private val scope: CoroutineScope) {
    private val prefs = Prefs(ctx)
    private var loop: Job? = null

    /** 0 — выключена, 1 — каждый день, 7 — по понедельникам. */
    var mode by mutableIntStateOf(prefs.long("digest.mode").toInt().takeIf { m -> MODES.any { it.first == m } } ?: 0); private set
    /** Минуты от начала суток. */
    var minute by mutableIntStateOf(prefs.long("digest.minute", 9 * 60).toInt().coerceIn(0, 1439)); private set

    fun changeMode(m: Int) { mode = m; prefs.setLong("digest.mode", m.toLong()); skip() }
    fun changeMinute(m: Int) { minute = m; prefs.setLong("digest.minute", m.toLong()); skip() }

    /** Настройку изменили: уже прошедшее сегодня время не считается пропущенным. */
    private fun skip() = prefs.setLong("digest.last", System.currentTimeMillis())

    /** Идёт, пока живо приложение или служба мониторинга. */
    fun start() {
        if (loop != null) return
        loop = scope.launch {
            while (true) {
                delay(30_000)
                val tg = MonitorState.get(ctx).telegram; val now = System.currentTimeMillis()
                if (!tg.on || !due(mode, minute, prefs.long("digest.last"), now)) continue
                skip()
                CertsState.get(ctx).retryUnknown()
                tg.note(text(now))
            }
        }
    }

    fun sendNow() = MonitorState.get(ctx).telegram.note(text(System.currentTimeMillis()))

    fun text(now: Long): String {
        val days = if (mode == 7) 7 else 1
        val start = now - days * 86_400_000L
        val out = arrayListOf("📋 Сводка за ${if (days == 7) "неделю" else "сутки"}")
        MonitorState.get(ctx).digestText(start, now)?.let { out += it }
        val snmp = SnmpWatch.get(ctx).devices.filter { it.on }.flatMap { d -> d.active.values.sorted().map { "${d.title}: $it" } }
        if (snmp.isNotEmpty()) out += "🟠 SNMP, выше порога:" + list(snmp)
        val fresh = LanWatch.get(ctx).found.filter { it.first >= start }.map { it.second }
        if (fresh.isNotEmpty()) out += "🔵 Новых устройств: ${fresh.size}" + list(fresh)
        val configs = ConfigWatch.get(ctx).digest(start)
        if (configs.isNotEmpty()) out += "🟣 Конфигурации:" + list(configs)
        val certs = CertsState.get(ctx).expiring()
        if (certs.isNotEmpty()) out += "⏳ Скоро истекает:" + list(certs, 8)
        val unknown = CertsState.get(ctx).unknown.map { it.label }
        if (unknown.isNotEmpty()) out += "⚪️ Не удалось проверить сертификат:" + list(unknown)
        if (out.size == 1) out += "Следить пока не за чем: добавьте узлы в мониторинг."
        else if (snmp.isEmpty() && fresh.isEmpty() && configs.isEmpty() && certs.isEmpty() && unknown.isEmpty()) out += "Новых устройств и истекающих сертификатов нет."
        return out.joinToString("\n\n")
    }

    companion object {
        val MODES = listOf(0 to "нет", 1 to "каждый день", 7 to "по понедельникам")
        fun list(l: List<String>, max: Int = 5) = l.take(max).joinToString("") { "\n• $it" } + if (l.size > max) "\n• и ещё: ${l.size - max}" else ""

        /** Последний назначенный момент не позже now. */
        private fun scheduled(mode: Int, minute: Int, now: Long): Long? {
            if (mode > 0) for (back in 0..7) {
                val c = Calendar.getInstance().apply {
                    timeInMillis = now; add(Calendar.DAY_OF_MONTH, -back)
                    set(Calendar.HOUR_OF_DAY, minute / 60); set(Calendar.MINUTE, minute % 60); set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0)
                }
                if (c.timeInMillis <= now && (mode == 1 || c.get(Calendar.DAY_OF_WEEK) == Calendar.MONDAY)) return c.timeInMillis
            }
            return null
        }

        /** Пора ли отправить. Если телефон был выключен, сводка приходит позже, но не через полсуток. */
        fun due(mode: Int, minute: Int, last: Long, now: Long): Boolean {
            val t = scheduled(mode, minute, now) ?: return false
            return last < t && now - t < 12 * 3600_000L
        }

        @android.annotation.SuppressLint("StaticFieldLeak")   // хранится только контекст приложения
        private var instance: Digest? = null
        fun get(ctx: Context): Digest = instance ?: Digest(ctx.applicationContext, CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)).also { instance = it }
    }
}
