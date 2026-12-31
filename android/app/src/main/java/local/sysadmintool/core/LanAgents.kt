package local.sysadmintool.core

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.sysadmintool.tools.MonitorState
import local.sysadmintool.tools.SpeedTestState
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID
import java.util.concurrent.CancellationException

data class LanAgent(
    val id: String = UUID.randomUUID().toString(), val name: String = "", val host: String = "", val code: String = "",
    /** Мерить по расписанию. */
    val auto: Boolean = true,
    /** Скорость сейчас ниже обычной, об этом уже сообщили. */
    val low: Boolean = false,
    /** Обычная скорость считается по замерам не раньше этого времени, мс. */
    val baseFrom: Long = 0,
) { val title get() = name.ifEmpty { host } }

/** Один замер. error — не удался, low — ниже обычного, в расчёт обычной скорости не идёт. */
data class LanPoint(val time: Long, val down: Double? = null, val up: Double? = null, val ping: Double? = null, val error: String? = null, val low: Boolean = false)

/**
 * Компьютеры с агентом «Скорость LAN»: список, замеры по расписанию и их история. Одно на всё приложение:
 * при включённом мониторинге в фоне расписание работает и без экрана.
 * Коды и история хранятся на этом телефоне; в резервную копию коды попадают, только если об этом попросить.
 */
class LanAgents private constructor(private val ctx: Context, private val scope: CoroutineScope) {
    private val prefs = Prefs(ctx)
    private val file = File(ctx.filesDir, "lanagents.json")
    private val disk = Dispatchers.IO.limitedParallelism(1)

    val agents = mutableStateListOf<LanAgent>().apply {
        addAll(prefs.objects("lanagents.list").orEmpty().map {
            LanAgent(it.getString("id"), it.optString("name"), it.getString("host"), it.optString("code"), it.optBoolean("auto", true), it.optBoolean("low"), it.optLong("baseFrom"))
        })
    }
    val history = mutableStateMapOf<String, List<LanPoint>>().apply { putAll(load()) }
    /** Пустая строка — на связи, иначе почему не выйдет измерить: нет связи, неверный код. */
    val problems = mutableStateMapOf<String, String>()
    var current by mutableStateOf<String?>(null); private set
    var live by mutableStateOf<Double?>(null); private set
    var busy by mutableStateOf(false); private set
    /** Раз в сколько часов мерить; 0 — не мерить. */
    var every by mutableStateOf(prefs.long("lanagents.every").toInt().takeIf { it in SCHEDULES } ?: 0); private set
    /** Идёт обычный замер из «Скорости LAN»: два замера сразу испортили бы друг друга. */
    var manual by mutableStateOf(false)
    private var client: LanSpeedClient? = null
    private var stopped = false
    private var loop: Job? = null

    fun changeEvery(h: Int) {
        if (h > 0 && every == 0) prefs.setLong("lanagents.lastRun", now())
        every = h; prefs.setLong("lanagents.every", h.toLong())
    }

    // ---------- Список ----------

    fun last(a: LanAgent) = history[a.id]?.lastOrNull()
    fun find(host: String) = agents.firstOrNull { it.host == host }

    /** Текст ошибки или null. */
    fun save(agent: LanAgent): String? {
        val a = agent.copy(name = LanSpeed.clean(agent.name), host = agent.host.trim(), code = agent.code.trim())
        if (split(a.host) == null) return "Проверьте адрес: например, 192.168.1.20"
        if (LanCode.clean(a.code).length < 8) return "Введите код, который показал агент при установке"
        if (agents.any { it.host == a.host && it.id != a.id }) return "Агент с таким адресом уже есть в списке"
        val i = agents.indexOfFirst { it.id == a.id }
        if (i >= 0) agents[i] = a else agents += a
        store(); checkLinks(listOf(a))
        return null
    }

    /** Агенты из резервной копии. Без кода агент добавляется, но мерить не сможет, пока код не введут. */
    fun merge(list: List<Backup.Agent>): String {
        var added = 0; var updated = 0; var same = 0; var bare = 0
        val touched = ArrayList<LanAgent>()
        for (n in list) {
            val old = find(n.host)
            val a = (old ?: LanAgent(host = n.host, auto = n.auto)).let { it.copy(name = n.name.ifEmpty { it.name }, code = n.code ?: it.code) }
            if (a.code.isEmpty()) bare++
            if (a == old) { same++; continue }
            val i = agents.indexOfFirst { it.id == a.id }
            if (i >= 0) { agents[i] = a; updated++ } else { agents += a; added++ }
            touched += a
        }
        store(); checkLinks(touched)
        return Backup.summary(added, updated, same) + if (bare > 0) ", введите код: $bare" else ""
    }

    fun remove(a: LanAgent) {
        agents.removeAll { it.id == a.id }; history.remove(a.id); problems.remove(a.id)
        store(); storeHistory()
    }

    /** Новая скорость теперь обычная: например, компьютер перевели с кабеля на Wi-Fi. */
    fun acceptAsNormal(a: LanAgent) {
        val i = agents.indexOfFirst { it.id == a.id }; if (i < 0) return
        val from = lowStart(history[a.id].orEmpty()) ?: now()
        agents[i] = agents[i].copy(low = false, baseFrom = from)
        history[a.id] = history[a.id].orEmpty().map { if (it.time >= from) it.copy(low = false) else it }
        store(); storeHistory()
    }

    private fun store() = prefs.setObjects("lanagents.list", agents.map {
        JSONObject().put("id", it.id).put("name", it.name).put("host", it.host).put("code", it.code).put("auto", it.auto).put("low", it.low).put("baseFrom", it.baseFrom)
    })

    private fun storeHistory() {
        val copy = history.toMap()
        scope.launch(disk) {
            val o = JSONObject()
            copy.forEach { (id, l) -> o.put(id, JSONArray(l.map { p -> JSONObject().put("t", p.time).putOpt("d", p.down).putOpt("u", p.up).putOpt("p", p.ping).putOpt("e", p.error).apply { if (p.low) put("l", true) } })) }
            try { val t = File(file.path + ".tmp"); t.writeText(o.toString()); t.renameTo(file) } catch (_: java.io.IOException) {}
        }
    }

    private fun load(): Map<String, List<LanPoint>> = try {
        val o = JSONObject(file.readText())
        o.keys().asSequence().associateWith { id ->
            val a = o.getJSONArray(id)
            List(a.length()) { i ->
                val p = a.getJSONObject(i); fun num(k: String) = if (p.has(k)) p.getDouble(k) else null
                LanPoint(p.getLong("t"), num("d"), num("u"), num("p"), if (p.has("e")) p.getString("e") else null, p.optBoolean("l"))
            }
        }
    } catch (_: java.io.IOException) { emptyMap() } catch (_: org.json.JSONException) { emptyMap() }

    // ---------- Связь и замеры ----------

    fun checkLinks(list: List<LanAgent> = agents.toList()) {
        // Во время замера агент ответил бы «занят».
        if (busy) return
        scope.launch {
            coroutineScope {
                list.mapNotNull { a -> split(a.host)?.let { (h, p) -> async(Dispatchers.IO) {
                    a.id to if (a.code.isEmpty()) NEED_CODE else try { LanSpeedClient(ctx, a.code).probe(h, p); "" } catch (e: LanSpeedException) { problem(e.message) } catch (_: java.io.IOException) { "Соединение прервалось" }
                } } }.awaitAll()
            }.forEach { (id, e) -> if (agents.any { it.id == id }) problems[id] = e }
        }
    }

    fun stop() { stopped = true; val c = client ?: return; scope.launch(Dispatchers.IO) { c.cancel() } }

    fun measureNow(list: List<LanAgent>) { scope.launch { measure(list) } }

    private suspend fun measure(list: List<LanAgent>, retryBusy: Boolean = false) {
        if (busy || manual || list.isEmpty()) return
        busy = true; stopped = false
        try {
            for (a in list) {
                if (stopped) break
                if (a.code.isEmpty() || agents.none { it.id == a.id }) continue
                current = a.id; live = null
                var p = one(a)
                // Другой компьютер мог мерить в то же время.
                var tries = 0
                while (retryBusy && tries++ < 3 && p?.error?.contains("занято") == true && !stopped) { delay(15_000); p = one(a) }
                // Скорость могло занять копирование файла, поэтому низкий результат перепроверяем.
                val d = p?.down; val u = p?.up; val b = usual(history[a.id].orEmpty(), a.baseFrom)
                if (p != null && d != null && u != null && b != null && !a.low && isLow(d, u, b, false) && !stopped) {
                    live = null
                    val y = one(a)
                    if (y?.down != null && y.up != null) p = p.copy(down = maxOf(d, y.down), up = maxOf(u, y.up), ping = y.ping)
                }
                if (p != null && !stopped) record(p, a.id)
            }
        } finally { busy = false; current = null; live = null; client = null; storeHistory(); checkLinks(agents.filter { problems[it.id] == null }) }
    }

    private suspend fun one(a: LanAgent): LanPoint? {
        val (h, port) = split(a.host) ?: return null
        val t = now()
        val c = withContext(Dispatchers.IO) { LanSpeedClient(ctx, a.code) }
        if (stopped) return null
        client = c
        return try {
            val r = withContext(Dispatchers.IO) { c.run(h, port, SECONDS * 1000) { r -> scope.launch { if (client === c) live = r.live } } }
            LanPoint(t, r.down, r.up, r.ping)
        } catch (_: CancellationException) { null
        } catch (e: LanSpeedException) { LanPoint(t, error = e.message ?: "Ошибка")
        } catch (_: java.io.IOException) { LanPoint(t, error = "Соединение прервалось") }
    }

    private fun record(point: LanPoint, id: String) {
        val i = agents.indexOfFirst { it.id == id }; if (i < 0) return
        var p = point; val h = history[id].orEmpty(); val a = agents[i]
        problems[id] = problem(p.error)
        val b = usual(h, a.baseFrom); val d = p.down; val u = p.up
        if (b != null && d != null && u != null) {
            p = p.copy(low = isLow(d, u, b, a.low))
            if (p.low != a.low) {
                agents[i] = a.copy(low = p.low); store()
                val f = SpeedTestState::fmtSpeed
                val title = (if (p.low) "Скорость LAN упала: " else "Скорость LAN восстановилась: ") + a.title
                val body = "Приём ${f(d)}, передача ${f(u)} Мбит/с. Обычно ${f(b.first)} и ${f(b.second)}"
                Notifier.send(ctx, "lan-$id", title, body)
                MonitorState.get(ctx).telegram.note((if (p.low) "🟠 " else "🟢 ") + title + "\n" + body)
            }
        }
        val oldest = now() - KEEP_DAYS * 86_400_000L
        history[id] = (h + p).filter { it.time >= oldest }.takeLast(MAX_POINTS)
    }

    /** По мобильной сети (через VPN) расписание не мерит: один замер — это сотни мегабайт. */
    private fun cellular() = ctx.getSystemService(ConnectivityManager::class.java).let { it.getNetworkCapabilities(it.activeNetwork) }?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true

    /** Расписание: идёт, пока живо приложение или служба мониторинга. */
    fun start() {
        if (loop != null) return
        loop = scope.launch {
            while (true) {
                val list = agents.filter { it.auto && it.code.isNotEmpty() }
                if (every > 0 && list.isNotEmpty() && !busy && !manual && now() - prefs.long("lanagents.lastRun") >= every * 3_600_000L && !cellular()) {
                    prefs.setLong("lanagents.lastRun", now())
                    measure(list, retryBusy = true)
                }
                delay(60_000)
            }
        }
    }

    companion object {
        val SCHEDULES = listOf(0, 1, 6, 24)
        const val NEED_CODE = "Нужен код доступа: меню «Ещё», «Изменить»"
        const val SECONDS = 5; const val MAX_POINTS = 1000; const val KEEP_DAYS = 90

        @android.annotation.SuppressLint("StaticFieldLeak")   // хранится только контекст приложения
        private var instance: LanAgents? = null
        fun get(ctx: Context): LanAgents = instance ?: LanAgents(ctx.applicationContext, CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)).also { instance = it }

        private fun now() = System.currentTimeMillis()

        /** Занятый другим замером агент на связи. */
        fun problem(error: String?) = if (error == null || error.contains("занято")) "" else error

        /** «адрес» или «адрес:порт». */
        fun split(s: String): Pair<String, Int>? {
            val p = s.trim().split(":")
            if (p.size > 2) return null
            val h = Validator.host(p[0]) ?: return null
            return h to if (p.size == 1) LanSpeed.PORT else (p[1].toIntOrNull()?.takeIf { it in 1..65535 } ?: return null)
        }

        /** Медиана последних двадцати удачных замеров; пока их меньше трёх, сравнивать не с чем. */
        fun usual(points: List<LanPoint>, from: Long): Pair<Double, Double>? {
            val ok = points.filter { !it.low && it.time >= from && it.down != null && it.up != null }.takeLast(20)
            if (ok.size < 3) return null
            return LanSpeed.median(ok.map { it.down!! })!! to LanSpeed.median(ok.map { it.up!! })!!
        }

        /** Упала: меньше половины обычной в любую сторону. Вернулась: не меньше 70 % в обе. */
        fun isLow(down: Double, up: Double, usual: Pair<Double, Double>, wasLow: Boolean): Boolean {
            val k = if (wasLow) 0.7 else 0.5
            return down < usual.first * k || up < usual.second * k
        }

        /** Начало последней полосы низких замеров. */
        fun lowStart(points: List<LanPoint>) = points.filter { it.error == null }.takeLastWhile { it.low }.firstOrNull()?.time
    }
}
