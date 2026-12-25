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
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material3.AlertDialog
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

data class MonTarget(val id: String, val kind: Kind, val address: String, val port: Int = 0, val comment: String? = null) {
    enum class Kind(val title: String) { PING("Ping"), TCP("TCP-порт"), HTTP("HTTP(S)") }
    val label get() = if (kind == Kind.TCP) "$address:$port" else address
    /** Адрес с комментарием — для уведомлений. */
    val fullLabel get() = comment?.let { "$label ($it)" } ?: label

    companion object {
        const val MAX_COMMENT = 200
        fun clean(s: String): String? = s.replace(Regex("\\s+"), " ").trim().take(MAX_COMMENT).ifEmpty { null }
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
        addAll(prefs.objects("monitor.targets")?.map { MonTarget(it.getString("id"), MonTarget.Kind.valueOf(it.getString("kind")), it.getString("address"), it.optInt("port"), MonTarget.clean(it.optString("comment"))) }
            ?: listOf(
                MonTarget(UUID.randomUUID().toString(), MonTarget.Kind.PING, "8.8.8.8"),
                MonTarget(UUID.randomUUID().toString(), MonTarget.Kind.HTTP, "https://www.google.com"),
                MonTarget(UUID.randomUUID().toString(), MonTarget.Kind.TCP, "github.com", 22),
            ))
    }
    val status = mutableStateMapOf<String, MonStatus>()
    var running by mutableStateOf(false)
    var interval by mutableLongStateOf(prefs.long("monitor.interval", 30))
        private set
    var notify by mutableStateOf(prefs.bool("monitor.notify"))
        private set
    var newKind by mutableStateOf(MonTarget.Kind.PING)
    var newAddress by mutableStateOf("")
    var newPort by mutableStateOf("443")
    var newComment by mutableStateOf("")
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
        JSONObject().put("id", it.id).put("kind", it.kind.name).put("address", it.address).put("port", it.port).put("comment", it.comment)
    })

    fun add() {
        val a = newAddress.trim()
        if (a.isEmpty()) return
        if (newKind != MonTarget.Kind.HTTP && Validator.host(a) == null) { error = "Некорректный адрес: $a"; return }
        val port = newPort.toIntOrNull() ?: 0
        if (newKind == MonTarget.Kind.TCP && port !in 1..65535) { error = "Порт от 1 до 65535"; return }
        error = null
        val t = MonTarget(UUID.randomUUID().toString(), newKind, a, if (newKind == MonTarget.Kind.TCP) port else 0, MonTarget.clean(newComment))
        targets += t; save(); newAddress = ""; newComment = ""
        if (running) scope.launch { probe(t) }
    }

    fun setComment(id: String, text: String) {
        val i = targets.indexOfFirst { it.id == id }
        if (i >= 0) { targets[i] = targets[i].copy(comment = MonTarget.clean(text)); save() }
        editing = null
    }

    fun remove(t: MonTarget) { targets.removeAll { it.id == t.id }; status.remove(t.id); save() }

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
        val t = targets.firstOrNull { it.id == target.id } ?: return
        var s = status[t.id] ?: MonStatus()
        val now = System.currentTimeMillis()
        s = s.copy(checks = s.checks + 1, history = (s.history + ms).takeLast(40), lastMs = ms, lastError = err)
        if (ms != null) {
            s = s.copy(successes = s.successes + 1, failStreak = 0)
            if (s.up != true) {
                if (s.alertedDown && notify) Notifier.send(ctx, "mon-${t.id}", "Снова доступен: ${t.fullLabel}", "Был недоступен ${duration(now - s.since)}")
                s = s.copy(up = true, since = now, alertedDown = false)
            }
        } else {
            s = s.copy(failStreak = s.failStreak + 1)
            if (s.up == null || (s.up == true && s.failStreak >= FAIL_THRESHOLD)) s = s.copy(up = false, since = now)
            if (s.up == false && !s.alertedDown && s.failStreak >= FAIL_THRESHOLD) {
                s = s.copy(alertedDown = true)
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
        r.table(listOfNotNull("Узел", if (withComments) "Комментарий" else null, "Тип", "Состояние", ">Отклик", ">Доступность", ">Проверок", "В состоянии"), targets.map { t ->
            val s = status[t.id]
            val (state, tone) = when (s?.up) { true -> "доступен" to RTone.GOOD; false -> "недоступен" to RTone.BAD; null -> "не проверен" to RTone.MUTED }
            listOfNotNull(cell(t.label, mono = true), if (withComments) cell(t.comment ?: "") else null, cell(t.kind.title), cell(state, tone), cell(s?.lastMs?.let { "${it.fmt()} мс" } ?: s?.lastError ?: "—"),
                cell(s?.uptime?.let { "${it.fmt()} %" } ?: "—", if ((s?.uptime ?: 100.0) < 99) RTone.WARN else RTone.PLAIN),
                cell(s?.checks?.toString() ?: "—"), cell(s?.let { duration(System.currentTimeMillis() - it.since) } ?: "—"))
        })
        targets.forEach { t ->
            val h = status[t.id]?.history ?: return@forEach
            if (h.size > 1) r.chart(RChart(t.fullLabel, "мс", listOf(RSeries("", h)), marks = h.indices.filter { h[it] == null }))
        }
        return r
    }

    companion object {
        const val FAIL_THRESHOLD = 2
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
    s.editing?.let { MonitorCommentDialog(s, it) }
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
        OutlinedTextField(
            s.newComment, { s.newComment = it.take(MonTarget.MAX_COMMENT) }, label = { Text("Комментарий (необязательно)") },
            singleLine = true, modifier = Modifier.fillMaxWidth(),
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done), keyboardActions = KeyboardActions(onDone = { s.add() }),
        )
        s.error?.let { Text(it, color = Red) }
        Row(verticalAlignment = Alignment.CenterVertically) {
            RunButton(s.running, { s.start() }, { s.stop() }, "Мониторинг")
            Text("  Уведомления", Modifier.weight(1f), textAlign = androidx.compose.ui.text.style.TextAlign.End)
            Switch(s.notify, { v -> if (v) askNotify() else s.changeNotify(false) }, Modifier.padding(start = 8.dp))
        }
        ChoiceRow("Интервал", listOf(10L to "10 с", 30L to "30 с", 60L to "1 мин", 300L to "5 мин"), s.interval) { s.changeInterval(it) }
        StatRow {
            StatCard("Узлов", "${s.targets.size}", Modifier.weight(1f))
            StatCard("Доступны", "${s.upCount}", Modifier.weight(1f), Green)
            StatCard("Недоступны", "${s.downCount}", Modifier.weight(1f), if (s.downCount > 0) Red else Color.Unspecified)
        }
        SectionCard {
            s.targets.forEach { t ->
                val st = s.status[t.id]
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(vertical = 4.dp)) {
                    Box(Modifier.size(10.dp).background(when (st?.up) { true -> Green; false -> Red; null -> Color.Gray }, CircleShape))
                    Column(Modifier.weight(1f).clickable(onClickLabel = "Комментарий") { s.editing = t }.padding(start = 10.dp)) {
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
        }
        Text(
            "Нажмите на узел, чтобы добавить или изменить комментарий. Мониторинг работает, пока приложение запущено; в фоне Android может приостанавливать проверки для экономии батареи. Узел считается упавшим после ${MonitorState.FAIL_THRESHOLD} неудачных проверок подряд.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@Composable
private fun MonitorCommentDialog(s: MonitorState, t: MonTarget) {
    var text by remember(t.id) { mutableStateOf(t.comment ?: "") }
    AlertDialog(
        onDismissRequest = { s.editing = null },
        title = { Text("Комментарий к узлу") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("${t.label} · ${t.kind.title}", style = MaterialTheme.typography.bodySmall, fontFamily = Mono)
                OutlinedTextField(text, { text = it.take(MonTarget.MAX_COMMENT) }, label = { Text("Комментарий") }, maxLines = 4,
                    placeholder = { Text("например, сервер 1С, отвечает Иванов") }, modifier = Modifier.fillMaxWidth())
                Text("Виден в списке, в уведомлениях и в отчётах. Пустое поле убирает комментарий.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        },
        confirmButton = { TextButton(onClick = { s.setComment(t.id, text) }) { Text("Сохранить") } },
        dismissButton = { TextButton(onClick = { s.editing = null }) { Text("Отмена") } },
    )
}
