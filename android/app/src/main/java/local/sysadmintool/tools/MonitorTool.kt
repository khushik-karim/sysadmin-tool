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
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.History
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
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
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
import local.sysadmintool.core.MonitorList
import local.sysadmintool.core.Notifier
import local.sysadmintool.core.Prefs
import local.sysadmintool.core.Shell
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

data class MonTarget(val id: String, val kind: Kind, val address: String, val port: Int = 0, val comment: String? = null, val group: String? = null) {
    enum class Kind(val title: String) { PING("Ping"), TCP("TCP-порт"), HTTP("HTTP(S)") }
    val label get() = if (kind == Kind.TCP) "$address:$port" else address
    /** Проверяется ли тот же самый адрес (комментарий не важен). */
    fun sameEndpoint(o: MonTarget) = kind == o.kind && address == o.address && port == o.port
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

class MonitorState(private val ctx: Context, private val scope: CoroutineScope) {
    private val prefs = Prefs(ctx)
    val targets = mutableStateListOf<MonTarget>().apply {
        addAll(prefs.objects("monitor.targets")?.map { MonTarget(it.getString("id"), MonTarget.Kind.valueOf(it.getString("kind")), it.getString("address"), it.optInt("port"), MonTarget.clean(it.optString("comment")), MonTarget.cleanGroup(it.optString("group"))) }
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
    var error by mutableStateOf<String?>(null)
    var lastRound by mutableStateOf<Long?>(null)
    private var job: Job? = null

    val upCount get() = targets.count { status[it.id]?.up == true }
    val downCount get() = targets.count { status[it.id]?.up == false }

    init { if (prefs.bool("monitor.running")) start() }

    fun changeInterval(v: Long) { interval = v; prefs.setLong("monitor.interval", v) }
    fun changeNotify(v: Boolean) { notify = v; prefs.setBool("monitor.notify", v) }

    private fun save() = prefs.setObjects("monitor.targets", targets.map {
        JSONObject().put("id", it.id).put("kind", it.kind.name).put("address", it.address).put("port", it.port).put("comment", it.comment).put("group", it.group)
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
        val ups = items.map { status[it.id]?.up }
        return if (ups.all { it == null }) "узлов: ${items.size}" else "доступны ${ups.count { it == true }} из ${items.size}"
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
        p.rows.forEach { r ->
            val g = r.group?.let { canonicalGroup(it) }
            val i = targets.indexOfFirst { it.kind == r.kind && it.port == r.port && it.address.equals(r.address, ignoreCase = true) }
            if (i >= 0) {
                val t = targets[i].copy(comment = r.comment ?: targets[i].comment, group = g ?: targets[i].group)
                if (t == targets[i]) same++ else { targets[i] = t; updated++ }
            } else {
                val t = MonTarget(UUID.randomUUID().toString(), r.kind, r.address, r.port, r.comment, g)
                targets += t; added += t
            }
        }
        save()
        if (running) added.forEach { t -> scope.launch { probe(t) } }
        return MonitorList.summary(added.size, updated, same, p.errors)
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
        val data = MonitorList.export(sections.flatMap { it.second }.map { MonitorList.Row(it.kind, it.address, it.port, it.comment, it.group) })
        scope.launch {
            notice = try {
                withContext(Dispatchers.IO) { (ctx.contentResolver.openOutputStream(uri, "wt") ?: throw java.io.IOException("файл недоступен")).use { it.write(data) } }
                "Список сохранён."
            } catch (e: java.util.concurrent.CancellationException) { throw e }
            catch (e: Exception) { "Не удалось сохранить файл: ${e.message}" }
        }
    }

    /** Изменить узел. Возвращает текст ошибки. При смене адреса статистика начинается заново. */
    fun update(id: String, kind: MonTarget.Kind, address: String, port: Int, comment: String, group: String): String? {
        val a = address.trim()
        problem(kind, a, port)?.let { return it }
        editing = null
        val i = targets.indexOfFirst { it.id == id }
        if (i < 0) return null
        val old = targets[i]
        val t = old.copy(kind = kind, address = a, port = if (kind == MonTarget.Kind.TCP) port else 0, comment = MonTarget.clean(comment), group = canonicalGroup(group))
        targets[i] = t; save()
        if (!t.sameEndpoint(old)) {
            status.remove(id)
            closeOutage(id, MonOutage.Mark.STOPPED)
            if (running) scope.launch { probe(t) }
        }
        return null
    }

    private fun saveLog() = prefs.setObjects("monitor.log", outages.map {
        JSONObject().put("target", it.target).put("label", it.label).put("comment", it.comment).put("reason", it.reason)
            .put("start", it.start).put("end", it.end).put("mark", it.mark.name)
    })

    private fun openOutage(t: MonTarget, since: Long, reason: String) {
        // Запись могла остаться с прошлого запуска: узел всё это время лежал.
        if (outages.any { it.target == t.id && it.end == null }) return
        outages += MonOutage(t.id, t.label, t.comment, reason, since)
        while (outages.size > MAX_OUTAGES) outages.removeAt(0)
        saveLog()
    }

    private fun closeOutage(id: String, mark: MonOutage.Mark) {
        val i = outages.indexOfLast { it.target == id && it.end == null }
        if (i < 0) return
        outages[i] = outages[i].copy(end = System.currentTimeMillis(), mark = mark)
        saveLog()
    }

    /** Незавершённые падения остаются. */
    fun clearLog() { outages.removeAll { it.end != null }; saveLog() }

    fun remove(t: MonTarget) { targets.removeAll { it.id == t.id }; status.remove(t.id); closeOutage(t.id, MonOutage.Mark.STOPPED); save() }

    fun start() {
        if (running) return
        running = true; prefs.setBool("monitor.running", true)
        job = scope.launch {
            while (isActive) {
                targets.toList().map { t -> async { probe(t) } }.awaitAll()
                lastRound = System.currentTimeMillis()
                delay(interval * 1000)
            }
        }
    }

    fun stop() { job?.cancel(); running = false; prefs.setBool("monitor.running", false) }

    private suspend fun probe(target: MonTarget) {
        val (ms, err) = scope.async(Dispatchers.IO) { MonProbe.check(target) }.await()
        // Узел могли убрать или изменить комментарий, пока шла проверка.
        val t = targets.firstOrNull { it.id == target.id && it.sameEndpoint(target) } ?: return
        var s = status[t.id] ?: MonStatus()
        val now = System.currentTimeMillis()
        // Был ли перерыв в проверках (перезапуск, пауза, сон телефона).
        val gap = s.lastCheck?.let { now - it > interval * 2000 + 60_000 } ?: true
        s = s.copy(lastCheck = now, checks = s.checks + 1, history = (s.history + ms).takeLast(40), lastMs = ms, lastError = err)
        if (ms != null) {
            s = s.copy(successes = s.successes + 1, failStreak = 0)
            closeOutage(t.id, if (gap) MonOutage.Mark.APPROX else MonOutage.Mark.NONE)
            if (s.up != true) {
                if (s.alertedDown && notify) Notifier.send(ctx, "mon-${t.id}", "Снова доступен: ${t.fullLabel}", "Был недоступен ${duration(now - s.since)}")
                s = s.copy(up = true, since = now, alertedDown = false)
            }
        } else {
            s = s.copy(failStreak = s.failStreak + 1, failSince = if (s.failStreak == 0) now else s.failSince)
            if (s.up == null || (s.up == true && s.failStreak >= FAIL_THRESHOLD)) s = s.copy(up = false, since = now)
            if (s.up == false && !s.alertedDown && s.failStreak >= FAIL_THRESHOLD) {
                s = s.copy(alertedDown = true)
                openOutage(t, s.failSince, err ?: "нет ответа")
                if (notify) Notifier.send(ctx, "mon-${t.id}", "Недоступен: ${t.fullLabel}", err ?: "нет ответа")
            }
        }
        status[t.id] = s
    }

    fun report(): Report {
        if (targets.isEmpty()) return Report.EMPTY
        val r = Report("Интервал проверки $interval с")
        r.metrics(RMetric("Узлов", "${targets.size}"), RMetric("Доступны", "$upCount", RTone.GOOD), RMetric("Недоступны", "$downCount", if (downCount > 0) RTone.BAD else RTone.MUTED))
        val withComments = targets.any { it.comment != null }
        val withGroups = hasGroups
        r.table(listOfNotNull(if (withGroups) "Группа" else null, "Узел", if (withComments) "Комментарий" else null, "Тип", "Состояние", ">Отклик", ">Доступность", ">Проверок", "В состоянии"), (if (withGroups) sections.flatMap { it.second } else targets.toList()).map { t ->
            val s = status[t.id]
            val (state, tone) = when (s?.up) { true -> "доступен" to RTone.GOOD; false -> "недоступен" to RTone.BAD; null -> "не проверен" to RTone.MUTED }
            listOfNotNull(if (withGroups) cell(t.group ?: "—") else null, cell(t.label, mono = true), if (withComments) cell(t.comment ?: "") else null, cell(t.kind.title), cell(state, tone), cell(s?.lastMs?.let { "${it.fmt()} мс" } ?: s?.lastError ?: "—"),
                cell(s?.uptime?.let { "${it.fmt()} %" } ?: "—", if ((s?.uptime ?: 100.0) < 99) RTone.WARN else RTone.PLAIN),
                cell(s?.checks?.toString() ?: "—"), cell(s?.let { duration(System.currentTimeMillis() - it.since) } ?: "—"))
        })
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
        /** Текст ошибки или null, если узел можно проверять. */
        fun problem(kind: MonTarget.Kind, address: String, port: Int): String? = when {
            address.isEmpty() -> "Введите адрес"
            if (kind == MonTarget.Kind.HTTP) address.any { it.isWhitespace() } else Validator.host(address) == null -> "Некорректный адрес: $address"
            kind == MonTarget.Kind.TCP && port !in 1..65535 -> "Порт от 1 до 65535"
            else -> null
        }

        const val FAIL_THRESHOLD = 2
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
    if (s.showLog) MonitorLogDialog(s)
    s.notice?.let { n ->
        AlertDialog(onDismissRequest = { s.notice = null }, title = { Text("Список узлов") }, text = { Text(n) },
            confirmButton = { TextButton(onClick = { s.notice = null }) { Text("OK") } })
    }
    var listMenu by remember { mutableStateOf(false) }
    val openList = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri -> if (uri != null) s.importList(uri) }
    val saveList = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("text/csv")) { uri -> if (uri != null) s.exportList(uri) }
    val askNotify = rememberNotificationRequest { s.changeNotify(it) }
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
            Text("  Уведомления", Modifier.weight(1f), textAlign = androidx.compose.ui.text.style.TextAlign.End)
            Switch(s.notify, { v -> if (v) askNotify() else s.changeNotify(false) }, Modifier.padding(start = 8.dp))
        }
        ChoiceRow("Интервал", listOf(10L to "10 с", 30L to "30 с", 60L to "1 мин", 300L to "5 мин"), s.interval) { s.changeInterval(it) }
        Row {
            TextButton(onClick = { s.showLog = true }) {
                Icon(Icons.Filled.History, null); Text(" Журнал падений (${s.outages.size})")
            }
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
        sections.forEach { (group, items) -> SectionCard(if (s.hasGroups) "${group ?: "Без группы"} · ${s.groupSummary(items)}" else null) {
            items.forEach { t ->
                val st = s.status[t.id]
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(vertical = 4.dp)) {
                    Box(Modifier.size(10.dp).background(when (st?.up) { true -> Green; false -> Red; null -> Color.Gray }, CircleShape))
                    Column(Modifier.weight(1f).clickable(onClickLabel = "Изменить") { s.editing = t }.padding(start = 10.dp)) {
                        Text(t.label, fontFamily = Mono, style = MaterialTheme.typography.bodyMedium)
                        t.comment?.let { Text(it, style = MaterialTheme.typography.bodyMedium) }
                        val sub = listOfNotNull(
                            t.kind.title,
                            st?.lastMs?.let { "${it.fmt()} мс" } ?: st?.lastError,
                            st?.uptime?.let { "доступность ${it.fmt()}%" },
                            st?.takeIf { it.up != null }?.let { MonitorState.duration(System.currentTimeMillis() - it.since) },
                        ).joinToString(" · ")
                        Text(sub, style = MaterialTheme.typography.bodySmall,
                            color = if (st?.up == false) Red else MaterialTheme.colorScheme.onSurfaceVariant)
                        if (!st?.history.isNullOrEmpty()) HistoryBars(st!!.history, Modifier.fillMaxWidth().height(14.dp).padding(top = 3.dp))
                    }
                    IconButton(onClick = { s.remove(t) }) { Icon(Icons.Filled.Delete, "Убрать", tint = Color.Gray) }
                }
                HorizontalDivider()
            }
        } }
        Text(
            "Нажмите на узел, чтобы изменить адрес, комментарий или группу. Мониторинг работает, пока приложение запущено; в фоне Android может приостанавливать проверки для экономии батареи. Узел считается упавшим после ${MonitorState.FAIL_THRESHOLD} неудачных проверок подряд.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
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
    var error by remember(t.id) { mutableStateOf<String?>(null) }
    fun apply() { error = s.update(t.id, kind, address, port.toIntOrNull() ?: 0, comment, group) }
    AlertDialog(
        onDismissRequest = { s.editing = null },
        title = { Text("Узел") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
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
                error?.let { Text(it, color = Red) }
                Text("Комментарий виден в списке, в уведомлениях и в отчётах. При смене адреса, порта или типа статистика узла начинается заново.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        },
        confirmButton = { TextButton(onClick = { apply() }) { Text("Сохранить") } },
        dismissButton = { TextButton(onClick = { s.editing = null }) { Text("Отмена") } },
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
                            "Падение записывается после ${MonitorState.FAIL_THRESHOLD} неудачных проверок подряд. «Не более» — узел поднялся, пока мониторинг не работал.",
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
