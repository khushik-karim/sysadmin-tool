package local.sysadmintool.tools

import local.sysadmintool.core.RChart
import local.sysadmintool.core.RMetric
import local.sysadmintool.core.RSeries
import local.sysadmintool.core.RTone
import local.sysadmintool.core.RCell
import local.sysadmintool.core.Report
import local.sysadmintool.core.cell
import local.sysadmintool.core.msText
import local.sysadmintool.core.lossTone
import local.sysadmintool.core.latencyTone
import local.sysadmintool.core.signalTone
import android.content.Context
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.List
import androidx.compose.material.icons.filled.DateRange
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.Notifications
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.sysadmintool.core.AlertRule
import local.sysadmintool.core.MonitorHistory
import local.sysadmintool.core.MonitorList
import local.sysadmintool.core.MonitorService
import local.sysadmintool.core.Notifier
import local.sysadmintool.core.Prefs
import local.sysadmintool.core.Shell
import local.sysadmintool.core.Telegram
import local.sysadmintool.core.Validator
import local.sysadmintool.core.fmt
import local.sysadmintool.core.rememberNotificationRequest
import local.sysadmintool.ui.ChoiceRow
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.HostField
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.RunButton
import local.sysadmintool.ui.SectionCard
import local.sysadmintool.ui.StatCard
import local.sysadmintool.ui.StatRow
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URL
import java.util.UUID

data class MonTarget(val id: String, val kind: Kind, val address: String, val port: Int = 0, val comment: String? = null, val group: String? = null,
    /** До какого времени узел не проверять (0 — проверять, MAX_VALUE — пока не возобновят). */
    val pausedUntil: Long = 0,
    /** Узел, через который виден этот (роутер филиала). Пока тот лежит, об этом не сообщаем. */
    val parent: String? = null,
    /** Своё правило уведомлений (null — как у группы или общее). */
    val rule: AlertRule? = null) {
    val paused get() = pausedUntil > System.currentTimeMillis()
    val pauseText: String get() {
        if (pausedUntil == Long.MAX_VALUE) return "без срока"
        val today = android.text.format.DateUtils.isToday(pausedUntil)
        return "до " + java.text.SimpleDateFormat(if (today) "HH:mm" else "dd.MM HH:mm", java.util.Locale.ROOT).format(java.util.Date(pausedUntil))
    }
    enum class Kind(val title: String) { PING("Ping"), TCP("TCP-порт"), HTTP("HTTP(S)") }
    val label get() = if (kind == Kind.TCP) "$address:$port" else address
    /** Проверяется ли тот же самый адрес (комментарий не важен). */
    fun sameEndpoint(o: MonTarget) = kind == o.kind && address == o.address && port == o.port
    /** Комментарий, а без него адрес: «Роутер офиса». */
    val shortName get() = comment ?: label
    /** Адрес с комментарием — для уведомлений. */
    val fullLabel get() = comment?.let { "$label ($it)" } ?: label

    companion object {
        const val MAX_COMMENT = 200
        const val MAX_GROUP = 60
        fun cleanGroup(s: String): String? = clean(s)?.take(MAX_GROUP)?.trim()
        fun clean(s: String): String? = s.replace(Regex("\\s+"), " ").trim().take(MAX_COMMENT).ifEmpty { null }
    }
}

/** Запись журнала: одно падение узла. */
data class MonOutage(
    val target: String, val label: String, val comment: String?, val reason: String,
    val start: Long, val end: Long? = null, val mark: Mark = Mark.NONE,
) {
    /** APPROX — поднялся, пока его не проверяли; STOPPED — узел убрали или сменили ему адрес. */
    enum class Mark { NONE, APPROX, STOPPED }
    val durationText: String get() {
        val d = MonitorState.duration(((end ?: System.currentTimeMillis()) - start).coerceAtLeast(0))
        return if (mark == Mark.APPROX) "не более $d" else d
    }
    val endText get() = when {
        end == null -> "ещё недоступен"
        mark == Mark.STOPPED -> "наблюдение прекращено"
        else -> date(end)
    }
    companion object {
        fun date(ms: Long): String = java.text.SimpleDateFormat("dd.MM.yy HH:mm", java.util.Locale.ROOT).format(java.util.Date(ms))
    }
}

data class MonStatus(
    val up: Boolean? = null,
    val lastMs: Double? = null,
    val lastError: String? = null,
    val history: List<Double?> = emptyList(),
    val checks: Int = 0,
    val successes: Int = 0,
    val failStreak: Int = 0,
    val since: Long = System.currentTimeMillis(),
    val alertedDown: Boolean = false,
    val failSince: Long = 0,
    val lastCheck: Long? = null,
    /** Недоступен из-за этого узла. */
    val cause: String? = null,
    /** Лежал вместе с узлом, от которого зависит; когда тот поднялся. */
    val held: Boolean = false,
    val freeSince: Long? = null,
    /** Медленных и нормальных ответов подряд; о медленном отклике уже сообщили. */
    val slowRun: Int = 0, val okRun: Int = 0, val slowAlerted: Boolean = false,
) {
    val uptime: Double? get() = if (checks > 0) successes * 100.0 / checks else null
}

object MonProbe {
    /** Время ответа в мс или текст ошибки. */
    suspend fun check(t: MonTarget): Pair<Double?, String?> = when (t.kind) {
        MonTarget.Kind.PING -> {
            val v6 = Validator.isIPv6(t.address)
            val t0 = System.nanoTime()
            val r = Shell.run(if (v6) "/system/bin/ping6" else "/system/bin/ping", "-c", "1", "-W", "3", t.address)
            val wall = (System.nanoTime() - t0) / 1e6
            // Некоторые сети (и эмулятор) портят метку времени в ответе — тогда берём время запуска ping.
            val ms = Regex("time[=<]([\\d.]+) ?ms").find(r.output)?.groupValues?.get(1)?.toDoubleOrNull()
                ?.let { if (it > wall + 50) wall else it }
            when {
                ms != null -> ms to null
                "unknown host" in r.output.lowercase() -> null to "имя не найдено"
                else -> null to "нет ответа"
            }
        }
        MonTarget.Kind.TCP -> try {
            val t0 = System.nanoTime()
            Socket().use { it.connect(InetSocketAddress(t.address, t.port), 3000) }
            (System.nanoTime() - t0) / 1e6 to null
        } catch (e: java.net.ConnectException) { null to "порт закрыт" }
        catch (e: java.net.UnknownHostException) { null to "имя не найдено" }
        catch (e: Exception) { null to "нет ответа" }
        MonTarget.Kind.HTTP -> try {
            val url = if ("://" in t.address) t.address else "https://${t.address}"
            val t0 = System.nanoTime()
            val c = URL(url).openConnection() as HttpURLConnection
            c.connectTimeout = 8000; c.readTimeout = 10000
            c.setRequestProperty("User-Agent", "SysAdminTool/1.2 monitor (Android)")
            val code = c.responseCode
            if (code >= 400) {
                c.disconnect()
                null to "HTTP $code"
            } else {
                c.inputStream.use { it.readBytes() }
                c.disconnect()
                (System.nanoTime() - t0) / 1e6 to null
            }
        } catch (e: java.io.IOException) {
            null to (Regex("HTTP (\\d+)").find(e.message.orEmpty())?.value ?: e.javaClass.simpleName.removeSuffix("Exception").ifEmpty { "ошибка" })
        } catch (e: Exception) { null to (e.message ?: "ошибка") }
    }
}

class MonitorState private constructor(private val ctx: Context, private val scope: CoroutineScope) {
    private val prefs = Prefs(ctx)
    val targets = mutableStateListOf<MonTarget>().apply {
        addAll(prefs.objects("monitor.targets")?.map { MonTarget(it.getString("id"), MonTarget.Kind.valueOf(it.getString("kind")), it.getString("address"), it.optInt("port"), MonTarget.clean(it.optString("comment")), MonTarget.cleanGroup(it.optString("group")), it.optLong("paused"), it.optString("parent").ifEmpty { null }, AlertRule.parse(it.opt("rule"))) }
            ?: listOf(
                MonTarget(UUID.randomUUID().toString(), MonTarget.Kind.PING, "8.8.8.8"),
                MonTarget(UUID.randomUUID().toString(), MonTarget.Kind.HTTP, "https://www.google.com"),
                MonTarget(UUID.randomUUID().toString(), MonTarget.Kind.TCP, "github.com", 22),
            ))
    }
    val status = mutableStateMapOf<String, MonStatus>()
    /** Журнал падений, новые записи в конце. */
    val outages = mutableStateListOf<MonOutage>().apply {
        prefs.objects("monitor.log")?.forEach { o ->
            add(MonOutage(o.optString("target"), o.optString("label"), MonTarget.clean(o.optString("comment")), o.optString("reason"),
                o.optLong("start"), if (o.has("end")) o.optLong("end") else null,
                MonOutage.Mark.entries.firstOrNull { it.name == o.optString("mark") } ?: MonOutage.Mark.NONE))
        }
    }
    var showLog by mutableStateOf(false)
    var showMonth by mutableStateOf(false)
    var running by mutableStateOf(false)
    var interval by mutableLongStateOf(prefs.long("monitor.interval", 30))
        private set
    var notify by mutableStateOf(prefs.bool("monitor.notify"))
        private set
    var newKind by mutableStateOf(MonTarget.Kind.PING)
    var newAddress by mutableStateOf("")
    var newPort by mutableStateOf("443")
    var newComment by mutableStateOf("")
    var newGroup by mutableStateOf("")
    /** Сообщение после загрузки или сохранения списка. */
    var notice by mutableStateOf<String?>(null)
    var editing by mutableStateOf<MonTarget?>(null)
    var historyOf by mutableStateOf<MonTarget?>(null)
    val history = MonitorHistory(ctx)
    var error by mutableStateOf<String?>(null)
    var lastRound by mutableStateOf<Long?>(null)
    private var job: Job? = null

    val upCount get() = targets.count { status[it.id]?.up == true }
    val downCount get() = targets.count { status[it.id]?.up == false }

    val telegram = Telegram(ctx, scope) { quietNow }.also { it.resume() }

    /** Проверять и при закрытом приложении (постоянная служба). */
    var background by mutableStateOf(prefs.bool("monitor.background"))
        private set
    var showSettings by mutableStateOf(false)

    fun changeBackground(v: Boolean) {
        background = v; prefs.setBool("monitor.background", v)
        if (v && running) MonitorService.start(ctx)
    }

    /** Состояние одной строкой — для уведомления службы. */
    val summary: String get() = when {
        !running -> "Мониторинг остановлен"
        targets.isEmpty() -> "Нет узлов для проверки"
        noNetwork -> "Нет сети, проверки на паузе"
        targets.all { it.paused } -> "Все узлы на паузе"
        else -> targets.count { it.paused }.let { p ->
            "Доступны $upCount из ${targets.size - p}" + (if (p > 0) ", на паузе $p" else "") + (if (quietNow) ". Тихие часы" else "")
        }
    }

    // ---------- Тихие часы: каждый день, можно через полночь; время — в минутах от начала суток ----------

    var quiet by mutableStateOf(prefs.bool("monitor.quiet")); private set
    var quietFrom by mutableStateOf(prefs.long("monitor.quiet.from", 23 * 60).toInt()); private set
    var quietTo by mutableStateOf(prefs.long("monitor.quiet.to", 7 * 60).toInt()); private set
    fun changeQuiet(v: Boolean) { quiet = v; prefs.setBool("monitor.quiet", v) }
    fun changeQuietFrom(v: Int) { quietFrom = v; prefs.setLong("monitor.quiet.from", v.toLong()) }
    fun changeQuietTo(v: Int) { quietTo = v; prefs.setLong("monitor.quiet.to", v.toLong()) }
    val quietNow: Boolean get() {
        if (!quiet) return false
        val c = java.util.Calendar.getInstance()
        val m = c.get(java.util.Calendar.HOUR_OF_DAY) * 60 + c.get(java.util.Calendar.MINUTE)
        return if (quietFrom <= quietTo) m in quietFrom until quietTo else m >= quietFrom || m < quietTo
    }

    // ---------- Правила уведомлений ----------

    /** Правила групп; пустое имя — общее правило. */
    val rules = mutableStateMapOf<String, AlertRule>().apply { prefs.objects("monitor.rules")?.forEach { o -> AlertRule.parse(o.opt("rule"))?.let { put(o.optString("group"), it) } } }
    var showRules by mutableStateOf(false)

    fun rule(t: MonTarget) = t.rule ?: ruleOf(t.group)
    /** Правило для узлов группы без своих. */
    fun ruleOf(group: String?) = group?.let { rules[it] } ?: rules[""] ?: AlertRule()

    /** null — убрать правило группы. Пустое имя — общее правило. */
    fun setRule(group: String, r: AlertRule?) { if (r == null) rules.remove(group) else rules[group] = r; saveRules() }

    /** Правила групп из резервной копии. */
    fun mergeRules(list: Map<String, AlertRule>) {
        list.forEach { (g, r) -> rules[canonicalGroup(g).orEmpty()] = r }
        if (list.isNotEmpty()) saveRules()
    }

    private fun saveRules() = prefs.setObjects("monitor.rules", rules.map { (g, r) -> JSONObject().put("group", g).put("rule", r.json()) })

    // ---------- Зависимости ----------

    private fun find(id: String?) = id?.let { i -> targets.firstOrNull { it.id == i } }
    fun parentOf(t: MonTarget) = find(t.parent)
    fun causeOf(t: MonTarget) = find(status[t.id]?.cause)

    /** Узлы, через которые виден этот: ближайший первым. */
    private fun ancestors(t: MonTarget): List<MonTarget> {
        val out = ArrayList<MonTarget>()
        val seen = hashSetOf(t.id)
        var p = find(t.parent)
        while (p != null && seen.add(p.id)) { out += p; p = find(p.parent) }
        return out
    }

    fun depends(t: MonTarget, id: String) = ancestors(t).any { it.id == id }

    /** Самый дальний узел в цепочке, который сейчас не отвечает. Узлы на паузе не проверяются, поэтому пропускаем их. */
    private fun rootCause(t: MonTarget): MonTarget? {
        var cause: MonTarget? = null
        for (a in ancestors(t)) {
            if (a.paused) continue
            if ((status[a.id]?.failStreak ?: 0) == 0) break
            cause = a
        }
        return cause
    }

    /** От каких узлов может зависеть этот (без него самого и тех, кто зависит от него). */
    fun possibleParents(t: MonTarget) = targets.filter { it.id != t.id && !depends(it, t.id) }

    /** Остальные узлы группы, кроме тех, от которых зависит сам узел. */
    fun groupMates(id: String, group: String): List<MonTarget> {
        val g = canonicalGroup(group) ?: return emptyList()
        val node = find(id) ?: return emptyList()
        return targets.filter { it.id != id && it.group == g && !depends(node, it.id) }
    }
    fun groupDepends(id: String, group: String) = groupMates(id, group).let { m -> m.isNotEmpty() && m.all { depends(it, id) } }

    /** Привязать к узлу всю его группу или отвязать. Уже заданные зависимости не трогаем. */
    private fun bindGroup(id: String, on: Boolean) {
        val g = find(id)?.group ?: return
        groupMates(id, g).forEach { m ->
            val i = targets.indexOfFirst { it.id == m.id }
            if (!on) { if (m.parent == id) targets[i] = m.copy(parent = null) }
            else if (m.parent == null) targets[i] = m.copy(parent = id)
        }
    }

    // ---------- Пауза ----------

    /** Минуты; null — пока не возобновят. */
    fun pause(items: List<MonTarget>, minutes: Int?) {
        val until = minutes?.let { System.currentTimeMillis() + it * 60_000L } ?: Long.MAX_VALUE
        items.forEach { item ->
            val i = targets.indexOfFirst { it.id == item.id }
            if (i < 0) return@forEach
            targets[i] = targets[i].copy(pausedUntil = until)
            status[item.id]?.let { status[item.id] = it.copy(up = null, lastMs = null, lastError = null, failStreak = 0, alertedDown = false, cause = null, held = false, freeSince = null, slowRun = 0, okRun = 0, slowAlerted = false) }
            closeOutage(item.id, MonOutage.Mark.STOPPED)
        }
        save()
    }

    fun resume(items: List<MonTarget>) {
        items.forEach { item ->
            val i = targets.indexOfFirst { it.id == item.id }
            if (i < 0 || targets[i].pausedUntil == 0L) return@forEach
            val t = targets[i].copy(pausedUntil = 0)
            targets[i] = t
            if (running) scope.launch { probe(t) }
        }
        save()
    }

    /** Возобновить после перезапуска, если мониторинг был включён. */
    fun resumeIfNeeded() { if (prefs.bool("monitor.running")) start() }

    /** Остановить проверки вместе с приложением: при следующем запуске они продолжатся. */
    fun suspendChecks() { job?.cancel(); running = false; history.flushAll() }

    /** Телефон без сети (самолёт, лифт): узлы не виноваты, падения не записываем. */
    var noNetwork by mutableStateOf(false)
        private set
    private fun offline() = ctx.getSystemService(android.net.ConnectivityManager::class.java).activeNetwork == null

    fun changeInterval(v: Long) { interval = v; prefs.setLong("monitor.interval", v) }
    fun changeNotify(v: Boolean) { notify = v; prefs.setBool("monitor.notify", v) }

    private fun save() = prefs.setObjects("monitor.targets", targets.map {
        JSONObject().put("id", it.id).put("kind", it.kind.name).put("address", it.address).put("port", it.port).put("comment", it.comment).put("group", it.group).put("paused", it.pausedUntil).put("parent", it.parent).put("rule", it.rule?.json())
    })

    fun add() {
        val a = newAddress.trim()
        if (a.isEmpty()) return
        val port = newPort.toIntOrNull() ?: 0
        error = problem(newKind, a, port)
        if (error != null) return
        val t = MonTarget(UUID.randomUUID().toString(), newKind, a, if (newKind == MonTarget.Kind.TCP) port else 0, MonTarget.clean(newComment), canonicalGroup(newGroup))
        targets += t; save(); newAddress = ""; newComment = ""
        if (running) scope.launch { probe(t) }
    }

    // ---------- Группы ----------

    val hasGroups get() = targets.any { it.group != null }
    val groups: List<String> get() = targets.mapNotNull { it.group }.distinct()
        .sortedWith { a, b -> java.text.Collator.getInstance(java.util.Locale.forLanguageTag("ru")).compare(a, b) }

    /** Группы по алфавиту, узлы без группы — в конце. */
    val sections: List<Pair<String?, List<MonTarget>>> get() {
        val by = targets.groupBy { it.group }
        return groups.map { it to by.getValue(it) } + listOfNotNull(by[null]?.let { null to it })
    }

    fun groupSummary(items: List<MonTarget>): String {
        val ups = items.filter { !it.paused }.map { status[it.id]?.up }
        if (ups.isEmpty()) return "на паузе"
        return (if (ups.all { it == null }) "узлов: ${items.size}" else "доступны ${ups.count { it == true }} из ${ups.size}") +
            (if (ups.size < items.size) ", на паузе ${items.size - ups.size}" else "")
    }

    /** «камеры» и «Камеры» — одна группа: берём уже принятое написание. */
    private fun canonicalGroup(s: String): String? {
        val g = MonTarget.cleanGroup(s) ?: return null
        return targets.firstNotNullOfOrNull { t -> t.group?.takeIf { it.equals(g, ignoreCase = true) } } ?: g
    }

    // ---------- Импорт и экспорт списка ----------

    /** Добавляет новые узлы; у тех, что уже есть, обновляет комментарий и группу, если они заданы в файле. */
    private fun merge(p: MonitorList.Parsed): String {
        val added = ArrayList<MonTarget>()
        var updated = 0
        var same = 0
        var lost = 0
        val ids = ArrayList<String>()
        val untouched = HashSet<String>()
        p.rows.forEach { r ->
            val g = r.group?.let { canonicalGroup(it) }
            val i = targets.indexOfFirst { it.kind == r.kind && it.port == r.port && it.address.equals(r.address, ignoreCase = true) }
            if (i >= 0) {
                val t = targets[i].copy(comment = r.comment ?: targets[i].comment, group = g ?: targets[i].group, rule = r.rule ?: targets[i].rule)
                ids += t.id
                if (t == targets[i]) { same++; untouched += t.id } else { targets[i] = t; updated++ }
            } else {
                val t = MonTarget(UUID.randomUUID().toString(), r.kind, r.address, r.port, r.comment, g, if (r.paused) Long.MAX_VALUE else 0, rule = r.rule)
                targets += t; added += t; ids += t.id
            }
        }
        // Зависимости — когда все узлы уже в списке.
        p.rows.zip(ids).forEach { (r, id) ->
            if (r.parent == null) return@forEach
            val i = targets.indexOfFirst { it.id == id }
            val up = targets.filter { it.label.equals(r.parent, ignoreCase = true) }.minByOrNull { it.kind }
            if (up == null) { lost++; return@forEach }
            if (up.id == id || targets[i].parent == up.id || depends(up, id)) return@forEach
            targets[i] = targets[i].copy(parent = up.id)
            if (untouched.remove(id)) { same--; updated++ }
        }
        save()
        if (running) added.filter { !it.paused }.forEach { t -> scope.launch { probe(t) } }
        return MonitorList.summary(added.size, updated, same, lost, p.errors)
    }

    fun backupRows() = sections.flatMap { it.second }.map {
        MonitorList.Row(it.kind, it.address, it.port, it.comment, it.group, parentOf(it)?.label, it.pausedUntil == Long.MAX_VALUE, it.rule)
    }

    /** Узлы из резервной копии; если список ещё не меняли, примеры из него не нужны. */
    fun restore(b: local.sysadmintool.core.Backup): String {
        if (b.nodes.isNotEmpty() && !running && prefs.string("monitor.targets") == null) targets.clear()
        return merge(MonitorList.Parsed(b.nodes, b.nodeErrors))
    }

    fun importList(uri: android.net.Uri) {
        scope.launch {
            notice = try {
                val parsed = withContext(Dispatchers.IO) {
                    val out = java.io.ByteArrayOutputStream()
                    (ctx.contentResolver.openInputStream(uri) ?: throw java.io.IOException("файл недоступен")).use { st ->
                        val buf = ByteArray(65536)
                        while (out.size() <= MonitorList.MAX_BYTES) { val n = st.read(buf); if (n < 0) break; out.write(buf, 0, n) }
                    }
                    MonitorList.parse(out.toByteArray())
                }
                merge(parsed)
            } catch (e: java.util.concurrent.CancellationException) { throw e }
            catch (e: Exception) { "Не удалось прочитать файл: ${e.message}" }
        }
    }

    fun exportList(uri: android.net.Uri) {
        val data = MonitorList.export(sections.flatMap { it.second }.map { MonitorList.Row(it.kind, it.address, it.port, it.comment, it.group, parentOf(it)?.label) })
        scope.launch {
            notice = try {
                withContext(Dispatchers.IO) { (ctx.contentResolver.openOutputStream(uri, "wt") ?: throw java.io.IOException("файл недоступен")).use { it.write(data) } }
                "Список сохранён."
            } catch (e: java.util.concurrent.CancellationException) { throw e }
            catch (e: Exception) { "Не удалось сохранить файл: ${e.message}" }
        }
    }

    /** Изменить узел. Возвращает текст ошибки. При смене адреса статистика начинается заново. */
    fun update(id: String, kind: MonTarget.Kind, address: String, port: Int, comment: String, group: String, parent: String?, wholeGroup: Boolean?, rule: AlertRule?): String? {
        val a = address.trim()
        problem(kind, a, port)?.let { return it }
        editing = null
        val i = targets.indexOfFirst { it.id == id }
        if (i < 0) return null
        val old = targets[i]
        val t = old.copy(kind = kind, address = a, port = if (kind == MonTarget.Kind.TCP) port else 0, comment = MonTarget.clean(comment), group = canonicalGroup(group),
            parent = parent?.takeIf { p -> possibleParents(old).any { it.id == p } }, rule = rule)
        targets[i] = t
        if (wholeGroup != null) bindGroup(id, wholeGroup)
        save()
        if (!t.sameEndpoint(old)) {
            status.remove(id)
            closeOutage(id, MonOutage.Mark.STOPPED)
            history.remove(id)
            if (running) scope.launch { probe(t) }
        }
        return null
    }

    private fun saveLog() = prefs.setObjects("monitor.log", outages.map {
        JSONObject().put("target", it.target).put("label", it.label).put("comment", it.comment).put("reason", it.reason)
            .put("start", it.start).put("end", it.end).put("mark", it.mark.name)
    })

    private fun openOutage(t: MonTarget, since: Long, reason: String, behind: Int) {
        // Запись могла остаться с прошлого запуска: узел всё это время лежал.
        if (outages.any { it.target == t.id && it.end == null }) return
        outages += MonOutage(t.id, t.label, t.comment, reason, since)
        telegram.down(outages.last(), t.group, behind, rule(t))
        while (outages.size > MAX_OUTAGES) outages.removeAt(0)
        saveLog()
    }

    private fun closeOutage(id: String, mark: MonOutage.Mark) {
        val i = outages.indexOfLast { it.target == id && it.end == null }
        if (i < 0) return
        outages[i] = outages[i].copy(end = System.currentTimeMillis(), mark = mark)
        if (mark != MonOutage.Mark.STOPPED) targets.firstOrNull { it.id == id }?.let { telegram.up(outages[i], it.group, rule(it)) }
        saveLog()
    }

    /** Незавершённые падения остаются. */
    fun clearLog() { outages.removeAll { it.end != null }; saveLog() }

    fun remove(t: MonTarget) {
        val up = find(t.id)?.parent
        targets.indices.forEach { if (targets[it].parent == t.id) targets[it] = targets[it].copy(parent = up) }
        targets.removeAll { it.id == t.id }; status.remove(t.id); closeOutage(t.id, MonOutage.Mark.STOPPED); history.remove(t.id); save()
    }

    fun start() {
        if (running) return
        running = true; prefs.setBool("monitor.running", true)
        if (background) MonitorService.start(ctx)
        job = scope.launch {
            while (isActive) {
                noNetwork = offline()
                if (!noNetwork) {
                    targets.toList().map { t -> async { probe(t) } }.awaitAll()
                    settle()
                    lastRound = System.currentTimeMillis()
                }
                // без сети ждём недолго, чтобы продолжить сразу после её возвращения
                delay((if (noNetwork) minOf(interval, 10L) else interval) * 1000)
            }
        }
    }

    fun stop() { job?.cancel(); running = false; history.flushAll(); prefs.setBool("monitor.running", false) }

    private suspend fun probe(target: MonTarget) {
        if (target.paused) return
        val (ms, err) = scope.async(Dispatchers.IO) { MonProbe.check(target) }.await()
        // Узел могли убрать или изменить комментарий, пока шла проверка.
        val t = targets.firstOrNull { it.id == target.id && it.sameEndpoint(target) && !it.paused } ?: return
        if (ms == null && offline()) return   // сеть пропала во время проверки
        history.record(t.id, ms)
        var s = status[t.id] ?: MonStatus()
        val rule = rule(t)
        val now = System.currentTimeMillis()
        // Был ли перерыв в проверках (перезапуск, пауза, сон телефона).
        val gap = s.lastCheck?.let { now - it > interval * 2000 + 60_000 } ?: true
        s = s.copy(lastCheck = now, checks = s.checks + 1, history = (s.history + ms).takeLast(40), lastMs = ms, lastError = err)
        s = if (ms != null && rule.slow > 0 && ms > rule.slow) s.copy(slowRun = s.slowRun + 1, okRun = 0) else s.copy(slowRun = 0, okRun = if (ms == null) 0 else s.okRun + 1)
        if (ms != null) {
            s = s.copy(successes = s.successes + 1, failStreak = 0, cause = null, held = false, freeSince = null)
            closeOutage(t.id, if (gap) MonOutage.Mark.APPROX else MonOutage.Mark.NONE)
            if (s.up != true) {
                if (s.alertedDown && notify && rule.channel.toDevice && !rule.silent(quietNow)) Notifier.send(ctx, "mon-${t.id}", "Снова доступен: ${t.fullLabel}", "Был недоступен ${duration(now - s.since)}")
                s = s.copy(up = true, since = now, alertedDown = false)
            }
        } else {
            s = s.copy(failStreak = s.failStreak + 1, failSince = if (s.failStreak == 0) now else s.failSince)
            if (s.up == null || (s.up == true && s.failStreak >= rule.fails)) s = s.copy(up = false, since = now)
        }
        status[t.id] = s
    }

    /** После каждого круга проверок: о каких падениях сообщить. Ждём весь круг, чтобы знать, жив ли узел, от которого зависит упавший. */
    private fun settle() {
        val now = System.currentTimeMillis()
        targets.filter { !it.paused }.forEach { checkSlow(it) }
        targets.filter { !it.paused }.forEach { t ->
            val rule = rule(t)
            var s = status[t.id] ?: return@forEach
            if (s.up != false || s.alertedDown) return@forEach
            val c = rootCause(t)
            if (c != null) {
                status[t.id] = s.copy(cause = c.id, held = s.held || status[c.id]?.up == false, freeSince = null)
                return@forEach
            }
            s = s.copy(cause = null)
            if (s.held) {
                val since = s.freeSince ?: now
                s = if (now - since < GRACE_MS) s.copy(freeSince = since) else s.copy(held = false)
            }
            // В тихие часы ждём: если узел не поднимется до их конца, падение запишется тогда, с настоящим началом.
            if (!s.held && s.failStreak >= rule.fails && !rule.silent(quietNow)) {
                s = s.copy(alertedDown = true, slowAlerted = false)
                val reason = s.lastError ?: "нет ответа"
                val behind = targets.count { x -> !x.paused && status[x.id]?.let { it.failStreak > 0 && !it.alertedDown } == true && depends(x, t.id) }
                openOutage(t, s.failSince, reason, behind)
                if (notify && rule.channel.toDevice) Notifier.send(ctx, "mon-${t.id}", "Недоступен: ${t.fullLabel}", reason + if (behind > 0) ". За ним недоступны ещё узлы: $behind" else "")
            }
            status[t.id] = s
        }
    }

    /** Узел отвечает, но долго: сообщаем один раз и ещё раз, когда отклик вернулся в норму. */
    private fun checkSlow(t: MonTarget) {
        val s = status[t.id]?.takeIf { it.up == true } ?: return
        val r = rule(t)
        if (s.slowAlerted && r.slow == 0) { status[t.id] = s.copy(slowAlerted = false); return }
        val start = !s.slowAlerted && r.slow > 0 && s.slowRun >= AlertRule.SLOW_STREAK
        if (!start && !(s.slowAlerted && s.okRun >= AlertRule.SLOW_STREAK) || r.silent(quietNow)) return
        status[t.id] = s.copy(slowAlerted = start)
        val title = (if (start) "Медленно отвечает: " else "Отклик снова в норме: ") + t.fullLabel
        val body = "${(s.lastMs ?: 0.0).fmt(0)} мс, порог ${r.slow} мс"
        if (notify && r.channel.toDevice) Notifier.send(ctx, "slow-${t.id}", title, body)
        telegram.note((if (start) "🟠 " else "🟢 ") + title + "\n" + body, r)
    }

    fun report(): Report {
        if (targets.isEmpty()) return Report.EMPTY
        val r = Report("Интервал проверки $interval с")
        r.metrics(RMetric("Узлов", "${targets.size}"), RMetric("Доступны", "$upCount", RTone.GOOD), RMetric("Недоступны", "$downCount", if (downCount > 0) RTone.BAD else RTone.MUTED))
        val withComments = targets.any { it.comment != null }
        val withGroups = hasGroups
        r.table(listOfNotNull(if (withGroups) "Группа" else null, "Узел", if (withComments) "Комментарий" else null, "Тип", "Состояние", ">Отклик", ">Доступность", ">Проверок", "В состоянии"), (if (withGroups) sections.flatMap { it.second } else targets.toList()).map { t ->
            val s = status[t.id]
            val (state, tone) = if (t.paused) "на паузе" to RTone.MUTED else when (s?.up) { true -> "доступен" to RTone.GOOD; false -> causeOf(t)?.let { "недоступен из-за «${it.shortName}»" to RTone.WARN } ?: ("недоступен" to RTone.BAD); null -> "не проверен" to RTone.MUTED }
            listOfNotNull(if (withGroups) cell(t.group ?: "—") else null, cell(t.label, mono = true), if (withComments) cell(t.comment ?: "") else null, cell(t.kind.title), cell(state, tone), cell(s?.lastMs?.let { "${it.fmt()} мс" } ?: s?.lastError ?: "—"),
                cell(s?.uptime?.let { "${it.fmt()} %" } ?: "—", if ((s?.uptime ?: 100.0) < 99) RTone.WARN else RTone.PLAIN),
                cell(s?.checks?.toString() ?: "—"), cell(s?.let { duration(System.currentTimeMillis() - it.since) } ?: "—"))
        })
        val past = targets.map { t -> t to listOf(1, 7, 30).map { history.total(t.id, it * 86400) } }.filter { it.second[2].total > 0 }
        if (past.isNotEmpty()) {
            r.heading("Доступность за период", null)
            r.table(listOf("Узел", "Комментарий", ">Сутки", ">7 дней", ">30 дней", ">Средний отклик"), past.map { (t, p) ->
                listOf(cell(t.label, mono = true), cell(t.comment ?: "")) + p.map { cell(MonitorHistory.percent(it.share), if ((it.share ?: 1.0) < 0.99) RTone.WARN else RTone.PLAIN) } + cell(p[2].avg?.let { "${it.fmt()} мс" } ?: "—")
            })
        }
        if (outages.isNotEmpty()) {
            r.heading("Журнал падений", if (outages.size > 50) "последние 50 из ${outages.size}" else null)
            r.table(listOf("Узел", "Комментарий", "Причина", "Начало", "Конец", "Длительность"), outages.takeLast(50).reversed().map { o ->
                listOf(cell(o.label, mono = true), cell(o.comment ?: ""), cell(o.reason), cell(MonOutage.date(o.start)),
                    cell(o.endText, if (o.end == null) RTone.BAD else RTone.PLAIN), cell(o.durationText))
            })
        }
        targets.forEach { t ->
            val h = status[t.id]?.history ?: return@forEach
            if (h.size > 1) r.chart(RChart(t.fullLabel, "мс", listOf(RSeries("", h)), marks = h.indices.filter { h[it] == null }))
        }
        return r
    }

    companion object {
        @android.annotation.SuppressLint("StaticFieldLeak")   // хранится только контекст приложения
        private var instance: MonitorState? = null
        fun get(ctx: Context): MonitorState = instance
            ?: MonitorState(ctx.applicationContext, CoroutineScope(kotlinx.coroutines.SupervisorJob() + Dispatchers.Main.immediate)).also { instance = it }

        /** Текст ошибки или null, если узел можно проверять. */
        fun problem(kind: MonTarget.Kind, address: String, port: Int): String? = when {
            address.isEmpty() -> "Введите адрес"
            if (kind == MonTarget.Kind.HTTP) address.any { it.isWhitespace() } else Validator.host(address) == null -> "Некорректный адрес: $address"
            kind == MonTarget.Kind.TCP && port !in 1..65535 -> "Порт от 1 до 65535"
            else -> null
        }

        /** Сколько ждать зависимые узлы после восстановления главного: им нужно время загрузиться. */
        const val GRACE_MS = 120_000L
        const val MAX_OUTAGES = 500
        fun duration(ms: Long): String {
            val s = ms / 1000
            return when {
                s < 60 -> "$s с"; s < 3600 -> "${s / 60} мин"
                s < 86400 -> "${s / 3600} ч ${s % 3600 / 60} мин"; else -> "${s / 86400} дн ${s % 86400 / 3600} ч"
            }
        }
    }
}

@Composable
fun MonitorScreen(s: MonitorState) {
    s.editing?.let { MonitorEditDialog(s, it) }
    s.historyOf?.let { MonitorHistoryDialog(s, it) }
    if (s.showLog) MonitorLogDialog(s)
    if (s.showMonth) MonthReportDialog(s)
    if (s.showSettings) MonitorSettingsDialog(s)
    if (s.showRules) AlertRulesDialog(s)
    s.notice?.let { n ->
        AlertDialog(onDismissRequest = { s.notice = null }, title = { Text("Список узлов") }, text = { Text(n) },
            confirmButton = { TextButton(onClick = { s.notice = null }) { Text("OK") } })
    }
    var listMenu by remember { mutableStateOf(false) }
    val openList = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri -> if (uri != null) s.importList(uri) }
    val saveList = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("text/csv")) { uri -> if (uri != null) s.exportList(uri) }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        ChoiceRow("Тип", MonTarget.Kind.entries.map { it to it.title }, s.newKind) { s.newKind = it }
        Row(verticalAlignment = Alignment.CenterVertically) {
            HostField(s.newAddress, { s.newAddress = it }, if (s.newKind == MonTarget.Kind.HTTP) "https://example.com" else "Адрес или имя", Modifier.weight(1f)) { s.add() }
            if (s.newKind == MonTarget.Kind.TCP) OutlinedTextField(
                s.newPort, { s.newPort = it.filter(Char::isDigit).take(5) }, label = { Text("Порт") }, singleLine = true,
                modifier = Modifier.width(84.dp).padding(start = 6.dp), keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
            )
            OutlinedButton(onClick = { s.add() }, modifier = Modifier.padding(start = 6.dp)) { Text("+") }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            OutlinedTextField(
                s.newComment, { s.newComment = it.take(MonTarget.MAX_COMMENT) }, label = { Text("Комментарий", maxLines = 1) },
                singleLine = true, modifier = Modifier.weight(1.4f),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done), keyboardActions = KeyboardActions(onDone = { s.add() }),
            )
            OutlinedTextField(
                s.newGroup, { s.newGroup = it.take(MonTarget.MAX_GROUP) }, label = { Text("Группа", maxLines = 1) },
                singleLine = true, modifier = Modifier.weight(1f),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done), keyboardActions = KeyboardActions(onDone = { s.add() }),
            )
        }
        s.error?.let { Text(it, color = Red) }
        Row(verticalAlignment = Alignment.CenterVertically) {
            RunButton(s.running, { s.start() }, { s.stop() }, "Мониторинг")
            if (s.running && s.quietNow) Text("  Тихие часы", style = MaterialTheme.typography.bodySmall)
            Spacer(Modifier.weight(1f))
            TextButton(onClick = { s.showSettings = true }) { Icon(Icons.Filled.Settings, null); Text(" Настройки") }
        }
        TextButton(onClick = { s.showRules = true }) { Icon(Icons.Filled.Notifications, null); Text(" Правила уведомлений") }
        ChoiceRow("Интервал", listOf(10L to "10 с", 30L to "30 с", 60L to "1 мин", 300L to "5 мин"), s.interval) { s.changeInterval(it) }
        Row {
            TextButton(onClick = { s.showLog = true }) {
                Icon(Icons.Filled.History, null); Text(" Журнал (${s.outages.size})")
            }
            TextButton(onClick = { s.showMonth = true }) { Icon(Icons.Filled.DateRange, null); Text(" Отчёт") }
            Box {
                TextButton(onClick = { listMenu = true }) { Icon(Icons.AutoMirrored.Filled.List, null); Text(" Список") }
                DropdownMenu(listMenu, { listMenu = false }) {
                    DropdownMenuItem(text = { Text("Импорт из файла…") }, onClick = { listMenu = false; openList.launch(arrayOf("text/*", "application/csv", "application/vnd.ms-excel", "application/octet-stream")) })
                    DropdownMenuItem(text = { Text("Экспорт в файл…") }, enabled = s.targets.isNotEmpty(), onClick = { listMenu = false; saveList.launch("Узлы мониторинга.csv") })
                }
            }
        }
        StatRow {
            StatCard("Узлов", "${s.targets.size}", Modifier.weight(1f))
            StatCard("Доступны", "${s.upCount}", Modifier.weight(1f), Green)
            StatCard("Недоступны", "${s.downCount}", Modifier.weight(1f), if (s.downCount > 0) Red else Color.Unspecified)
        }
        val sections = if (s.hasGroups) s.sections else listOf(null to s.targets.toList())
        sections.forEach { (group, items) -> SectionCard {
            if (s.hasGroups) Row(verticalAlignment = Alignment.CenterVertically) {
                Text("${group ?: "Без группы"} · ${s.groupSummary(items)}", Modifier.weight(1f), style = MaterialTheme.typography.titleSmall)
                PauseButton(s, items)
            }
            items.forEach { t ->
                val st = s.status[t.id]
                val cause = s.causeOf(t)
                val parent = s.parentOf(t)
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(vertical = 4.dp)) {
                    Box(Modifier.size(10.dp).background(when (st?.up) { true -> Green; false -> if (cause != null) Orange else Red; null -> Color.Gray }, CircleShape))
                    Column(Modifier.weight(1f).clickable(onClickLabel = "Изменить") { s.editing = t }.padding(start = 10.dp)) {
                        Text(t.label, fontFamily = Mono, style = MaterialTheme.typography.bodyMedium)
                        t.comment?.let { Text(it, style = MaterialTheme.typography.bodyMedium) }
                        val sub = if (t.paused) "${t.kind.title} · пауза ${t.pauseText}" else listOfNotNull(
                            t.kind.title,
                            st?.lastMs?.let { "${it.fmt()} мс" } ?: cause?.let { "нет связи из-за «${it.shortName}»" } ?: st?.lastError,
                            st?.uptime?.let { "доступность ${it.fmt()}%" },
                            st?.takeIf { it.up != null }?.let { MonitorState.duration(System.currentTimeMillis() - it.since) },
                        ).joinToString(" · ")
                        val slow = !t.paused && st?.lastMs != null && s.rule(t).let { it.slow > 0 && st.lastMs > it.slow }
                        Text(sub + if (slow) " · медленно" else "", style = MaterialTheme.typography.bodySmall,
                            color = if (slow || cause != null) Orange else if (st?.up == false) Red else MaterialTheme.colorScheme.onSurfaceVariant)
                        if (parent != null && cause == null) Text("за «${parent.shortName}»", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        if (!st?.history.isNullOrEmpty()) HistoryBars(st!!.history, Modifier.clickable(onClickLabel = "История за 30 дней") { s.historyOf = t }.padding(vertical = 8.dp).fillMaxWidth().height(14.dp).padding(top = 3.dp))
                    }
                    PauseButton(s, listOf(t))
                    IconButton(onClick = { s.remove(t) }) { Icon(Icons.Filled.Delete, "Убрать", tint = Color.Gray) }
                }
                HorizontalDivider()
            }
        } }
        Text(
            "Нажмите на узел, чтобы увидеть историю за 30 дней или изменить адрес, комментарий и группу. ${if (s.background) "Мониторинг работает и при закрытом приложении." else "Мониторинг работает, пока приложение открыто. Чтобы он шёл и при закрытом, включите «Работать в фоне» в настройках."} Сколько неудач подряд считать падением, задаётся в «Правилах» (сейчас ${s.ruleOf(null).fails}).",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

/** Уведомления и работа в фоне. */
@Composable
private fun MonitorSettingsDialog(s: MonitorState) {
    val ctx = androidx.compose.ui.platform.LocalContext.current
    val askNotify = rememberNotificationRequest { s.changeNotify(it) }
    // Уведомление службы тоже требует разрешения; без него служба работает, но её не видно.
    val askBackground = rememberNotificationRequest { _ -> s.changeBackground(true) }
    var unrestricted by remember { mutableStateOf(MonitorService.batteryUnrestricted(ctx)) }
    androidx.lifecycle.compose.LifecycleResumeEffect(Unit) {
        unrestricted = MonitorService.batteryUnrestricted(ctx)
        onPauseOrDispose { }
    }
    @Composable
    fun Line(title: String, hint: String, value: Boolean, change: (Boolean) -> Unit) = Row(verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f).padding(end = 12.dp)) {
            Text(title, style = MaterialTheme.typography.bodyLarge)
            Text(hint, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Switch(value, change)
    }
    AlertDialog(
        onDismissRequest = { s.showSettings = false },
        title = { Text("Настройки мониторинга") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                Line("Уведомления", "Сообщать, когда узел упал и когда поднялся.", s.notify) { v -> if (v) askNotify() else s.changeNotify(false) }
                Line("Тихие часы", "Проверки идут, но без тревог и записей в журнале: удобно для ночных перезагрузок. Если узел не поднялся к концу тихих часов, падение запишется с настоящим временем начала. Сообщения в Telegram подождут до конца тихих часов.", s.quiet) { s.changeQuiet(it) }
                if (s.quiet) Row(verticalAlignment = Alignment.CenterVertically) {
                    @Composable
                    fun Time(label: String, m: Int, set: (Int) -> Unit) {
                        Text(label)
                        TextButton(onClick = {
                            android.app.TimePickerDialog(ctx, { _, h, min -> set(h * 60 + min) }, m / 60, m % 60, true).show()
                        }) { Text("%02d:%02d".format(java.util.Locale.ROOT, m / 60, m % 60)) }
                    }
                    Time("С", s.quietFrom) { s.changeQuietFrom(it) }
                    Time("до", s.quietTo) { s.changeQuietTo(it) }
                }
                Line("Работать в фоне", "Проверки идут и при закрытом приложении, и после перезагрузки телефона. В шторке будет постоянное уведомление. Расход батареи вырастет: чем больше интервал, тем он меньше.", s.background) { v ->
                    if (v) askBackground() else s.changeBackground(false)
                }
                if (s.background && !unrestricted) {
                    Text("Android экономит батарею и при погашенном экране может откладывать проверки. Чтобы они шли по расписанию, снимите ограничение.",
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    OutlinedButton(onClick = { MonitorService.askBattery(ctx) }) { Text("Снять ограничение") }
                }
                Line("Сообщать в Telegram", "Падения и восстановления пришлёт ваш бот. В Telegram уходят адреса, комментарии и группы узлов.", s.telegram.on) { s.telegram.changeOn(it) }
                if (s.telegram.on) TelegramFields(s.telegram)
            }
        },
        confirmButton = { TextButton(onClick = { s.showSettings = false }) { Text("Готово") } },
    )
}

/** Пауза для узла или всей группы; если на паузе все — кнопка возобновляет. */
@Composable
private fun PauseButton(s: MonitorState, items: List<MonTarget>) {
    if (items.all { it.paused }) {
        IconButton(onClick = { s.resume(items) }) { Icon(Icons.Filled.PlayArrow, if (items.size == 1) "Возобновить" else "Возобновить группу", tint = MaterialTheme.colorScheme.primary) }
        return
    }
    var open by remember { mutableStateOf(false) }
    Box {
        IconButton(onClick = { open = true }) { Icon(Icons.Filled.Pause, if (items.size == 1) "Приостановить" else "Приостановить группу", tint = Color.Gray) }
        DropdownMenu(open, { open = false }) {
            listOf("30 минут" to 30, "1 час" to 60, "4 часа" to 240, "24 часа" to 1440, "Пока не возобновлю" to null).forEach { (name, minutes) ->
                DropdownMenuItem(text = { Text(name) }, onClick = { open = false; s.pause(items, minutes) })
            }
            if (items.any { it.paused }) DropdownMenuItem(text = { Text("Возобновить все") }, onClick = { open = false; s.resume(items) })
        }
    }
}

/** Токен, чат и проверка отправки. */
@Composable
private fun TelegramFields(tg: Telegram) {
    Text("Создайте бота у @BotFather и вставьте его токен. Затем напишите боту любое сообщение и нажмите «Найти чат».", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    OutlinedTextField(
        tg.token, { tg.changeToken(it) }, label = { Text("Токен бота") }, singleLine = true, modifier = Modifier.fillMaxWidth(),
        visualTransformation = PasswordVisualTransformation(), keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
    )
    OutlinedTextField(
        tg.chat, { tg.changeChat(it) }, label = { Text("Чат: номер или @канал") }, singleLine = true, modifier = Modifier.fillMaxWidth(),
        keyboardOptions = KeyboardOptions(autoCorrectEnabled = false),
    )
    tg.found.forEach { c -> TextButton(onClick = { tg.changeChat(c.id); tg.found = emptyList() }) { Text(c.title) } }
    Column {
        OutlinedButton(onClick = { tg.findChats() }, enabled = !tg.busy) { Text("Найти чат") }
        OutlinedButton(onClick = { tg.test() }, enabled = !tg.busy) { Text("Отправить проверку") }
    }
    tg.status?.let { Text(it, style = MaterialTheme.typography.bodyMedium, color = if (tg.failed) Orange else Green) }
    val ctx = LocalContext.current; val digest = local.sysadmintool.core.Digest.get(ctx)
    ChoiceRow("Сводка", local.sysadmintool.core.Digest.MODES, digest.mode) { digest.changeMode(it) }
    if (digest.mode > 0) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("Присылать в")
            TextButton(onClick = { android.app.TimePickerDialog(ctx, { _, h, m -> digest.changeMinute(h * 60 + m) }, digest.minute / 60, digest.minute % 60, true).show() }) {
                Text("%02d:%02d".format(java.util.Locale.ROOT, digest.minute / 60, digest.minute % 60))
            }
        }
        OutlinedButton(onClick = { digest.sendNow() }) { Text("Прислать сейчас") }
        Text("Одно сообщение: доступность, падения, новые устройства, сертификаты и домены, которые скоро закончатся.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** Правка узла: тип, адрес, порт и комментарий. */
@Composable
private fun MonitorEditDialog(s: MonitorState, t: MonTarget) {
    var kind by remember(t.id) { mutableStateOf(t.kind) }
    var address by remember(t.id) { mutableStateOf(t.address) }
    var port by remember(t.id) { mutableStateOf(if (t.port > 0) t.port.toString() else "443") }
    var comment by remember(t.id) { mutableStateOf(t.comment ?: "") }
    var group by remember(t.id) { mutableStateOf(t.group ?: "") }
    var parent by remember(t.id) { mutableStateOf(s.parentOf(t)?.id) }
    var parentMenu by remember { mutableStateOf(false) }
    val wasWhole = remember(t.id) { s.groupDepends(t.id, t.group ?: "") }
    var wholeGroup by remember(t.id) { mutableStateOf(wasWhole) }
    var ownRule by remember(t.id) { mutableStateOf(t.rule != null) }
    var rule by remember(t.id) { mutableStateOf(s.rule(t)) }
    var error by remember(t.id) { mutableStateOf<String?>(null) }
    fun apply() { error = s.update(t.id, kind, address, port.toIntOrNull() ?: 0, comment, group, parent, wholeGroup.takeIf { it != wasWhole }, rule.takeIf { ownRule }) }
    AlertDialog(
        onDismissRequest = { s.editing = null },
        title = { Text("Узел") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(onClick = { s.editing = null; s.historyOf = t }) { Text("История за 30 дней") }
                ChoiceRow("Тип", MonTarget.Kind.entries.map { it to it.title }, kind) { kind = it }
                HostField(address, { address = it }, if (kind == MonTarget.Kind.HTTP) "https://example.com" else "Адрес или имя", Modifier.fillMaxWidth()) { apply() }
                if (kind == MonTarget.Kind.TCP) OutlinedTextField(
                    port, { port = it.filter(Char::isDigit).take(5) }, label = { Text("Порт") }, singleLine = true,
                    modifier = Modifier.width(110.dp), keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                )
                OutlinedTextField(comment, { comment = it.take(MonTarget.MAX_COMMENT) }, label = { Text("Комментарий") }, maxLines = 4,
                    placeholder = { Text("например, сервер 1С, отвечает Иванов") }, modifier = Modifier.fillMaxWidth())
                OutlinedTextField(group, { group = it.take(MonTarget.MAX_GROUP) }, label = { Text("Группа") }, singleLine = true,
                    placeholder = { Text("например, Камеры") }, modifier = Modifier.fillMaxWidth())
                if (s.hasGroups) ChoiceRow("", s.groups.map { it to it } + ("" to "Без группы"), group) { group = it }
                Box {
                    val name = s.targets.firstOrNull { it.id == parent }?.fullLabel ?: "ни от кого"
                    OutlinedButton(onClick = { parentMenu = true }, modifier = Modifier.fillMaxWidth()) { Text("Зависит от: $name") }
                    DropdownMenu(parentMenu, { parentMenu = false }) {
                        DropdownMenuItem(text = { Text("Ни от кого") }, onClick = { parentMenu = false; parent = null })
                        s.possibleParents(t).forEach { p -> DropdownMenuItem(text = { Text(p.fullLabel) }, onClick = { parentMenu = false; parent = p.id }) }
                    }
                }
                if (s.groupMates(t.id, group).isNotEmpty()) Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Вся группа зависит от этого узла", Modifier.weight(1f).padding(end = 8.dp))
                    Switch(wholeGroup, { wholeGroup = it })
                }
                Text("Если узел виден через другой, например камеры через роутер филиала, укажите его в «Зависит от»: когда роутер упадёт, придёт одно уведомление, а не по одному на каждую камеру.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Row(verticalAlignment = Alignment.CenterVertically) { Text("Своё правило уведомлений", Modifier.weight(1f)); Switch(ownRule, { ownRule = it }) }
                if (ownRule) AlertRuleFields(rule) { rule = it }
                else MonTarget.cleanGroup(group).let { g ->
                    Text("Сейчас как у ${if (g != null && g in s.rules) "группы" else "всех"}: ${s.ruleOf(g).summary}.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                error?.let { Text(it, color = Red) }
                Text("Комментарий виден в списке, в уведомлениях и в отчётах. При смене адреса, порта или типа статистика узла начинается заново.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        },
        confirmButton = { TextButton(onClick = { apply() }) { Text("Сохранить") } },
        dismissButton = { TextButton(onClick = { s.editing = null }) { Text("Отмена") } },
    )
}

/** Поля одного правила. */
@Composable
private fun AlertRuleFields(r: AlertRule, change: (AlertRule) -> Unit) {
    val ctx = LocalContext.current
    @Composable
    fun Line(title: String, value: Boolean, set: (Boolean) -> Unit) = Row(verticalAlignment = Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f).padding(end = 8.dp)); Switch(value, set)
    }
    ChoiceRow("Неудач", (AlertRule.FAIL_CHOICES + r.fails).distinct().sorted().map { it to "$it" }, r.fails) { change(r.copy(fails = it)) }
    Line("Предупреждать о долгом отклике", r.slow > 0) { change(r.copy(slow = if (it) 200 else 0)) }
    if (r.slow > 0) {
        var text by remember { mutableStateOf("${r.slow}") }
        OutlinedTextField(text, { v -> text = v.filter(Char::isDigit).take(5); text.toIntOrNull()?.let { change(r.copy(slow = it.coerceIn(1, AlertRule.MAX_SLOW))) } },
            label = { Text("Дольше, мс") }, singleLine = true, modifier = Modifier.width(140.dp), keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number))
    }
    Line("Только в эти часы", r.from != null) { change(if (it) r.copy(from = 480, to = 1200) else r.copy(from = null, to = null)) }
    if (r.from != null && r.to != null) Row(verticalAlignment = Alignment.CenterVertically) {
        @Composable
        fun Time(label: String, m: Int, set: (Int) -> Unit) {
            Text(label)
            TextButton(onClick = { android.app.TimePickerDialog(ctx, { _, h, min -> set(h * 60 + min) }, m / 60, m % 60, true).show() }) { Text(AlertRule.time(m)) }
        }
        Time("С", r.from) { change(r.copy(from = it)) }
        Time("до", r.to) { change(r.copy(to = it)) }
    }
    Line("Только по будням", r.weekdays) { change(r.copy(weekdays = it)) }
    Line("Сообщать и в тихие часы", r.always) { change(r.copy(always = it)) }
    var menu by remember { mutableStateOf(false) }
    Box {
        OutlinedButton(onClick = { menu = true }, modifier = Modifier.fillMaxWidth()) { Text("Куда: ${r.channel.title}") }
        DropdownMenu(menu, { menu = false }) { AlertRule.Channel.entries.forEach { c -> DropdownMenuItem(text = { Text(c.title) }, onClick = { menu = false; change(r.copy(channel = c)) }) } }
    }
}

/** Правила уведомлений: общее и для каждой группы. */
@Composable
private fun AlertRulesDialog(s: MonitorState) {
    var group by remember { mutableStateOf("") }
    val small = MaterialTheme.typography.bodySmall; val muted = MaterialTheme.colorScheme.onSurfaceVariant
    AlertDialog(
        onDismissRequest = { s.showRules = false },
        title = { Text("Правила уведомлений") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (s.hasGroups) ChoiceRow("Для кого", listOf("" to "Все узлы") + s.groups.map { it to it }, group) { group = it }
                val own = group.isEmpty() || group in s.rules
                if (group.isNotEmpty()) Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Своё правило для группы", Modifier.weight(1f)); Switch(own, { s.setRule(group, if (it) s.ruleOf(null) else null) })
                }
                if (own) androidx.compose.runtime.key(group) { AlertRuleFields(s.ruleOf(group)) { s.setRule(group, it) } }
                else Text("Как у всех: ${s.ruleOf(null).summary}.", color = muted)
                val special = s.targets.filter { it.rule != null }
                if (special.isNotEmpty()) Text("Со своим правилом: " + special.joinToString(", ") { it.shortName }, style = small, color = muted)
                Text("Важнее всего правило узла (нажмите на узел в списке), затем группы, затем общее. Если узел упал не в свои часы и не поднялся, сообщение придёт, когда они начнутся, а в журнале будет настоящее время падения. О медленном отклике сообщаем после ${AlertRule.SLOW_STREAK} таких ответов подряд.", style = small, color = muted)
                if (!s.notify) Text("Уведомления программы сейчас выключены: включите их в «Настройках» мониторинга.", style = small, color = Orange)
            }
        },
        confirmButton = { TextButton(onClick = { s.showRules = false }) { Text("Готово") } },
    )
}

@Composable
private fun MonitorLogDialog(s: MonitorState) {
    var confirm by remember { mutableStateOf(false) }
    AlertDialog(
        onDismissRequest = { s.showLog = false },
        title = { Text("Журнал падений (${s.outages.size})") },
        text = {
            LazyColumn(Modifier.heightIn(max = 460.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                items(s.outages.reversed()) { o ->
                    Column(Modifier.fillMaxWidth()) {
                        Text(o.label, fontFamily = Mono, style = MaterialTheme.typography.bodyMedium)
                        o.comment?.let { Text(it, style = MaterialTheme.typography.bodyMedium) }
                        Text("${MonOutage.date(o.start)} → ${o.endText}", style = MaterialTheme.typography.bodySmall,
                            color = if (o.end == null) Red else MaterialTheme.colorScheme.onSurfaceVariant)
                        Text("${o.durationText} · ${o.reason}", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        HorizontalDivider(Modifier.padding(top = 6.dp))
                    }
                }
                item {
                    Text(
                        (if (s.outages.isEmpty()) "Падений не было. " else "") +
                            "Падение записывается после нескольких неудачных проверок подряд (сколько — в «Правилах»). «Не более» — узел поднялся, пока мониторинг не работал.",
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        },
        confirmButton = { TextButton(onClick = { s.showLog = false }) { Text("Готово") } },
        dismissButton = {
            if (confirm) TextButton(onClick = { s.clearLog(); confirm = false }) { Text("Точно очистить?", color = Orange) }
            else TextButton(onClick = { confirm = true }, enabled = s.outages.any { it.end != null }) { Text("Очистить") }
        },
    )
}
