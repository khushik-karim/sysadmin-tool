package local.sysadmintool.core

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.sysadmintool.tools.MonOutage
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Сообщения о падениях и восстановлениях через собственного бота пользователя.
 * Недоставленное хранится и отправляется, когда появится связь: интернет часто падает вместе с узлами.
 */
class Telegram(ctx: Context, private val scope: CoroutineScope, private val quiet: () -> Boolean) {
    data class Chat(val id: String, val title: String)
    /** urgent — не ждать конца тихих часов; after — не раньше этого времени: часы из правила узла (0 — сразу). */
    private class Item(val text: String, val date: Long, val urgent: Boolean = false, val after: Long = 0) {
        fun ready(now: Long, quiet: Boolean) = after <= now && (!quiet || urgent)
        fun expired(now: Long) = now - maxOf(date, after) > 24 * 3600_000L
    }
    private class Failure(val text: String, val retryAfter: Double? = null, val newChat: String? = null)

    private val prefs = Prefs(ctx)
    var on by mutableStateOf(prefs.bool("telegram.on")); private set
    var token by mutableStateOf(prefs.string("telegram.token") ?: ""); private set
    var chat by mutableStateOf(prefs.string("telegram.chat") ?: ""); private set
    var status by mutableStateOf<String?>(null); private set
    var failed by mutableStateOf(false); private set
    var busy by mutableStateOf(false); private set
    var found by mutableStateOf<List<Chat>>(emptyList())

    fun changeOn(v: Boolean) { on = v; prefs.setBool("telegram.on", v); restart() }
    fun changeToken(v: String) { token = v.trim(); prefs.setString("telegram.token", token); restart() }
    fun changeChat(v: String) { chat = v.trim(); prefs.setString("telegram.chat", chat); restart() }

    // Токен попадает в адрес запроса, поэтому лишних символов в нём быть не должно.
    private val tokenOk get() = token.matches(Regex("[0-9]{3,20}:[A-Za-z0-9_-]{20,100}"))
    private val chatOk get() = chat.matches(Regex("-?[0-9]{1,20}|@[A-Za-z0-9_]{4,40}"))

    private val queue = ArrayList(prefs.objects("telegram.queue").orEmpty().map { Item(it.optString("text"), it.optLong("date"), it.optBoolean("urgent"), it.optLong("after")) })
    private var worker: Job? = null
    /** Отправлять пока нечего: ждём нужных часов. */
    private var idle = false

    // ---------- Тексты ----------

    private fun time(t: Long) = SimpleDateFormat("dd.MM HH:mm", Locale.ROOT).format(Date(t))

    fun down(o: MonOutage, group: String?, behind: Int, rule: AlertRule) =
        send(head("🔴 Недоступен", o, group) + "\nПричина: ${o.reason}\nНачало: ${time(o.start)}" + if (behind > 0) "\nЗа ним недоступны ещё узлы: $behind" else "", rule)

    fun up(o: MonOutage, group: String?, rule: AlertRule) =
        send(head("🟢 Снова доступен", o, group) + "\nНе работал: ${o.durationText} (${time(o.start)} – ${time(o.end ?: System.currentTimeMillis())})", rule)

    /** Готовый текст: скорость LAN до агента упала или восстановилась. */
    fun note(text: String, rule: AlertRule? = null) = send(text, rule)

    private fun head(title: String, o: MonOutage, group: String?) =
        "$title: ${o.label}" + (o.comment?.let { "\nКомментарий: $it" } ?: "") + (group?.let { "\nГруппа: $it" } ?: "")

    // ---------- Очередь ----------

    private fun send(text: String, rule: AlertRule? = null) {
        if (rule != null && !rule.channel.toTelegram) return
        if (!on || !tokenOk || !chatOk) return
        queue.add(Item(text.take(3400), System.currentTimeMillis(), rule?.always == true, rule?.nextOpen() ?: 0))
        saveQueue()
        // Очередь могла ждать конца тихих часов, а это сообщение не ждёт.
        if (rule?.always == true && idle) { worker?.cancel(); worker = null }
        resume()
    }

    private fun saveQueue() = prefs.setObjects("telegram.queue", queue.map { JSONObject().put("text", it.text).put("date", it.date).put("urgent", it.urgent).put("after", it.after) })

    /** Настройки изменились: повторить сразу, а не после долгой паузы. */
    private fun restart() {
        worker?.cancel()
        worker = null
        if (!on && queue.isNotEmpty()) { queue.clear(); saveQueue() }
        resume()
    }

    fun resume() {
        if (worker != null || !on || !tokenOk || !chatOk || queue.isEmpty()) return
        worker = scope.launch { deliver() }
    }

    private suspend fun CoroutineScope.deliver() {
        // Небольшая пауза собирает падения одной проверки в одно сообщение.
        var wait = 3.0
        var backoff = 15.0
        idle = false
        while (queue.isNotEmpty()) {
            delay((wait * 1000).toLong())
            val now = System.currentTimeMillis()
            queue.removeAll { it.expired(now) }
            while (queue.size > 200) queue.removeAt(0)
            if (queue.isEmpty()) break
            val pick = ArrayList<Item>()
            var length = 0
            val silent = quiet()
            for (q in queue) {
                if (!q.ready(now, silent)) continue
                length += q.text.length + 2
                if (pick.isNotEmpty() && length > 3500) break
                pick += q
            }
            idle = pick.isEmpty()
            if (idle) { wait = 30.0; continue }
            val (_, f) = call("sendMessage", JSONObject().put("chat_id", chat).put("text", pick.joinToString("\n\n") { it.text })
                .put("link_preview_options", JSONObject().put("is_disabled", true)))
            if (!isActive) return
            if (f == null) {
                queue.removeAll(pick.toSet())
                saveQueue()
                show("Последнее сообщение доставлено в ${time(System.currentTimeMillis())}", false)
                wait = 1.5
                backoff = 15.0
            } else {
                show("${f.text}. Ждут отправки: ${queue.size}", true)
                if (f.newChat != null) { saveQueue(); changeChat(f.newChat); return }
                wait = f.retryAfter ?: backoff
                backoff = minOf(backoff * 2, 300.0)
            }
        }
        saveQueue()
        worker = null
    }

    private fun show(s: String?, bad: Boolean) { status = s; failed = bad }

    // ---------- Настройка ----------

    fun test() {
        if (!tokenOk) return show(BAD_TOKEN, true)
        if (!chatOk) return show("Укажите чат: нажмите «Найти чат» или введите его номер", true)
        busy = true
        scope.launch {
            val (_, f) = call("sendMessage", JSONObject().put("chat_id", chat).put("text", "✅ SysAdmin Tool: сообщения о падении узлов будут приходить сюда."))
            busy = false
            when {
                f == null -> show("Проверочное сообщение отправлено", false)
                f.newChat != null -> { changeChat(f.newChat); show("Номер группы изменился и обновлён. Повторите проверку", true) }
                else -> show(f.text, true)
            }
        }
    }

    /** Чаты, из которых боту недавно писали. */
    fun findChats() {
        if (!tokenOk) return show(BAD_TOKEN, true)
        busy = true
        found = emptyList()
        scope.launch {
            val (result, f) = call("getUpdates", JSONObject().put("timeout", 0))
            busy = false
            if (f != null) return@launch show(f.text, true)
            val a = result as? JSONArray ?: JSONArray()
            val list = ArrayList<Chat>()
            for (i in a.length() - 1 downTo 0) for (k in listOf("message", "edited_message", "channel_post", "my_chat_member")) {
                val c = a.optJSONObject(i)?.optJSONObject(k)?.optJSONObject("chat") ?: continue
                val id = c.optLong("id").toString()
                val name = listOf(c.optString("first_name"), c.optString("last_name")).filter { it.isNotEmpty() }.joinToString(" ")
                val title = c.optString("title").ifEmpty { name }.ifEmpty { c.optString("username") }.ifEmpty { id }
                if (list.none { it.id == id }) list.add(Chat(id, title))
            }
            when (list.size) {
                0 -> show("Боту ещё никто не писал. Отправьте ему любое сообщение (в группе — /start) и повторите", true)
                1 -> { changeChat(list[0].id); show("Найден чат: ${list[0].title}", false) }
                else -> { found = list; show("Найдено чатов: ${list.size}. Выберите нужный", false) }
            }
        }
    }

    // ---------- Запрос ----------

    /** В текст ошибки не попадает адрес запроса: в нём токен. */
    private suspend fun call(method: String, body: JSONObject): Pair<Any?, Failure?> = withContext(Dispatchers.IO) {
        try {
            val c = URL("${prefs.string("telegram.api") ?: "https://api.telegram.org"}/bot$token/$method").openConnection() as HttpURLConnection
            try {
                c.connectTimeout = 20_000; c.readTimeout = 20_000
                c.requestMethod = "POST"; c.doOutput = true
                c.setRequestProperty("Content-Type", "application/json; charset=utf-8")
                c.outputStream.use { it.write(body.toString().toByteArray()) }
                val code = c.responseCode
                val text = (if (code < 400) c.inputStream else c.errorStream)?.use { it.readBytes().decodeToString() } ?: ""
                val j = try { JSONObject(text) } catch (_: Exception) { null }
                if (code == 200 && j?.optBoolean("ok") == true) return@withContext j.opt("result") to null
                val p = j?.optJSONObject("parameters")
                null to Failure(when (code) {
                    401, 404 -> "Telegram не принял токен"
                    403 -> "Бот не может писать в этот чат: он заблокирован, удалён или ему ещё не писали"
                    409 -> "Сообщения бота уже читает другая программа. Введите номер чата вручную"
                    429 -> "Telegram просит подождать"
                    400 -> "Telegram не нашёл такой чат или отклонил сообщение"
                    else -> "Telegram ответил ошибкой $code"
                }, p?.takeIf { it.has("retry_after") }?.optDouble("retry_after"), p?.takeIf { it.has("migrate_to_chat_id") }?.optLong("migrate_to_chat_id")?.toString())
            } finally { c.disconnect() }
        } catch (_: java.io.IOException) { null to Failure("Нет связи с Telegram") }
    }

    private companion object { const val BAD_TOKEN = "Токен выглядит так: 123456789:ABC… Его выдаёт @BotFather" }
}
