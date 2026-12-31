package local.sysadmintool.tools

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.sysadmintool.core.Backup
import local.sysadmintool.core.rememberNotificationRequest
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.SectionCard
import java.io.IOException
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.CancellationException

/** Резервная копия: узлы, имена устройств, сертификаты и WoL одним файлом для всех версий. */
class BackupState(
    private val ctx: Context, private val scope: CoroutineScope,
    private val monitor: MonitorState, private val lan: LanState, private val certs: CertsState, private val wol: WolState,
    private val plan: local.sysadmintool.core.IPPlan, private val agents: local.sysadmintool.core.LanAgents,
) {
    enum class Section(val title: String) {
        NODES("Узлы мониторинга"), DEVICES("Устройства сети"), CERTS("Сроки сертификатов"), WAKE("Wake-on-LAN"),
        PLAN("План IP-адресов"), AGENTS("Агенты «Скорости LAN»"), SETTINGS("Настройки мониторинга")
    }

    var file by mutableStateOf<Backup?>(null); private set
    var fileName by mutableStateOf(""); private set
    var picked by mutableStateOf(emptySet<Section>())
    var results by mutableStateOf(emptyList<Pair<Section, String>>()); private set
    var saved by mutableStateOf<Pair<String, Boolean>?>(null); private set
    var error by mutableStateOf<String?>(null); private set

    /** Сохранять коды доступа агентов. Не запоминается: каждый раз это решают заново. */
    var withCodes by mutableStateOf(false)
    val hasAgents get() = agents.agents.isNotEmpty()

    fun collect() = Backup(monitor.backupRows(), lan.backupDevices(), certs.targets.toList(),
        wol.devices.map { Backup.Wake(it.name, it.mac, it.target, it.port) },
        Backup.Settings(monitor.interval.toInt(), monitor.notify, monitor.quiet, monitor.quietFrom, monitor.quietTo, certs.notify),
        monitor.rules.toMap(), plan.entries.values.toList(), plan.pools.toList(), agents.agents.map { Backup.Agent(it.host, it.name, it.auto, it.code.takeIf { c -> withCodes && c.isNotEmpty() }) })

    fun summary(b: Backup, s: Section): String = when (s) {
        Section.NODES -> (b.rules.size + b.nodes.count { it.rule != null }).let { "${b.nodes.size}" + if (it > 0) ", правил уведомлений $it" else "" }
        Section.PLAN -> b.plan.count { it.reserved }.let { "${b.plan.size}" + if (it > 0) ", закреплено $it" else "" }
        Section.AGENTS -> if (b.agents.isEmpty()) "0" else "${b.agents.size}" + if (b.agents.any { it.code != null }) ", с кодами" else ", без кодов"
        Section.DEVICES -> b.devices.count { it.label != null || it.note != null || it.kind != null }.let { "${b.devices.size}" + if (it > 0) ", подписано $it" else "" }
        Section.CERTS -> "${b.certs.size}"
        Section.WAKE -> "${b.wake.size}"
        Section.SETTINGS -> if (b.settings.isEmpty) "нет" else "есть"
    }

    fun has(b: Backup, s: Section) = when (s) {
        Section.NODES -> b.nodes.isNotEmpty() || b.nodeErrors.isNotEmpty() || b.rules.isNotEmpty()
        Section.PLAN -> b.plan.isNotEmpty() || b.pools.isNotEmpty()
        Section.AGENTS -> b.agents.isNotEmpty()
        Section.DEVICES -> b.devices.isNotEmpty()
        Section.CERTS -> b.certs.isNotEmpty()
        Section.WAKE -> b.wake.isNotEmpty()
        Section.SETTINGS -> !b.settings.isEmpty
    }

    private fun name(uri: Uri): String = try {
        ctx.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { if (it.moveToFirst()) it.getString(0) else null }
    } catch (e: Exception) { null } ?: "Файл"

    fun save(uri: Uri) {
        val version = try { ctx.packageManager.getPackageInfo(ctx.packageName, 0).versionName } catch (e: Exception) { null }
        val b = collect()
        scope.launch {
            saved = try {
                withContext(Dispatchers.IO) {
                    val data = b.write("Android ${version.orEmpty()}".trim())
                    (ctx.contentResolver.openOutputStream(uri, "wt") ?: throw IOException("файл недоступен")).use { it.write(data) }
                    "Сохранено: ${name(uri)}" to true
                }
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) { "Не удалось сохранить файл: ${e.message}" to false }
        }
    }

    fun load(uri: Uri) {
        cancel()
        results = emptyList()
        scope.launch {
            try {
                val (n, b) = withContext(Dispatchers.IO) {
                    val out = java.io.ByteArrayOutputStream()
                    (ctx.contentResolver.openInputStream(uri) ?: throw IOException("файл недоступен")).use { st ->
                        val buf = ByteArray(65536)
                        while (out.size() <= Backup.MAX_BYTES) { val k = st.read(buf); if (k < 0) break; out.write(buf, 0, k) }
                    }
                    name(uri) to Backup.read(out.toByteArray())
                }
                fileName = n
                picked = Section.entries.filter { has(b, it) }.toSet()
                file = b
            } catch (e: CancellationException) { throw e }
            catch (e: Backup.BadFile) { error = e.message }
            catch (e: Exception) { error = "Не удалось прочитать файл: ${e.message}" }
        }
    }

    fun cancel() { file = null; picked = emptySet(); error = null }

    /** true — в файле включены уведомления, а здесь они выключены: нужно разрешение системы. */
    fun restore(): Boolean {
        val b = file ?: return false
        var ask = false
        val out = Section.entries.filter { it in picked }.map { s ->
            s to when (s) {
                Section.NODES -> (if (b.nodes.isEmpty() && b.nodeErrors.isEmpty()) "Правила применены" else monitor.restore(b)).also { monitor.mergeRules(b.rules) }
                Section.PLAN -> plan.merge(b.plan, b.pools)
                Section.AGENTS -> agents.merge(b.agents)
                Section.DEVICES -> lan.merge(b.devices)
                Section.CERTS -> certs.merge(b.certs)
                Section.WAKE -> wol.merge(b.wake)
                Section.SETTINGS -> {
                    val x = b.settings
                    x.interval?.let { monitor.changeInterval(it.toLong()) }
                    x.quiet?.let { monitor.changeQuiet(it) }
                    x.quietFrom?.let { monitor.changeQuietFrom(it) }
                    x.quietTo?.let { monitor.changeQuietTo(it) }
                    if (x.notify == false) monitor.changeNotify(false)
                    if (x.certsNotify == false) certs.changeNotify(false)
                    wantMonitor = x.notify == true
                    wantCerts = x.certsNotify == true
                    ask = wantMonitor || wantCerts
                    "Применены"
                }
            }
        }
        cancel()
        results = out
        return ask
    }

    private var wantMonitor = false
    private var wantCerts = false
    fun notificationsAnswered(granted: Boolean) {
        if (wantMonitor) monitor.changeNotify(granted)
        if (wantCerts) certs.changeNotify(granted)
        wantMonitor = false; wantCerts = false
    }
}

@Composable
fun BackupScreen(s: BackupState) {
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    val small = MaterialTheme.typography.bodySmall
    val save = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")) { if (it != null) s.save(it) }
    val open = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { if (it != null) s.load(it) }
    val askNotify = rememberNotificationRequest { s.notificationsAnswered(it) }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        SectionCard("Сохранить") {
            val now = s.collect()
            BackupState.Section.entries.forEach { x ->
                Row(Modifier.fillMaxWidth()) { Text(x.title, Modifier.weight(1f)); Text(s.summary(now, x), color = muted) }
            }
            if (s.hasAgents) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Checkbox(s.withCodes, { s.withCodes = it }); Text("Сохранить и коды доступа агентов", Modifier.weight(1f))
                }
                if (s.withCodes) Text("Коды лягут в файл открытым текстом: кто его прочитает, сможет запускать замеры на ваших компьютерах.", color = Orange, style = small)
            }
            Button({ save.launch("SysAdmin Tool ${SimpleDateFormat("yyyy-MM-dd", Locale.ROOT).format(Date())}.json") }) { Text("Сохранить в файл") }
            s.saved?.let { (text, ok) -> Text(text, color = if (ok) Green else Red, style = small) }
        }
        SectionCard("Восстановить") {
            val b = s.file
            if (b == null) {
                // Некоторые хранилища не знают тип JSON, поэтому показываем все файлы.
                OutlinedButton({ open.launch(arrayOf("*/*")) }) { Text("Выбрать файл") }
                s.error?.let { Text(it, color = Red) }
                s.results.forEach { (x, text) ->
                    Column {
                        Text(x.title, color = Green, fontWeight = FontWeight.SemiBold)
                        Text(text, color = muted, style = small)
                    }
                }
            } else {
                Text(s.fileName, fontWeight = FontWeight.SemiBold)
                val info = listOfNotNull(b.created?.let { "Создан " + SimpleDateFormat("dd.MM.yyyy HH:mm", Locale.ROOT).format(Date(it)) }, b.source.ifEmpty { null })
                if (info.isNotEmpty()) Text(info.joinToString(", "), color = muted, style = small)
                val found = BackupState.Section.entries.filter { s.has(b, it) }
                if (found.isEmpty()) Text("В файле нет ни одной записи.")
                found.forEach { x ->
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(x in s.picked, { v -> s.picked = if (v) s.picked + x else s.picked - x })
                        Text(x.title, Modifier.weight(1f))
                        Text(s.summary(b, x), color = muted)
                    }
                }
                if (b.skipped > 0) Text("Записей с ошибками: ${b.skipped}, они будут пропущены.", color = Orange, style = small)
                Text("Ничего не удаляется: новое добавится, а у того, что уже есть, обновятся имена, комментарии и группы из файла.", color = muted, style = small)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button({ if (s.restore()) askNotify() }, enabled = s.picked.isNotEmpty()) { Text("Восстановить") }
                    OutlinedButton({ s.cancel() }) { Text("Отмена") }
                }
            }
        }
        Text(
            "Файл подходит для Android, macOS, Windows, iPhone и iPad. Токен Telegram в него не попадает: на новом устройстве введите его заново. Коды агентов попадают, только если отметить это при сохранении. " +
                "Журнал падений и история проверок тоже остаются здесь. В файле есть адреса и имена устройств вашей сети, храните его как рабочий документ.",
            color = muted, style = small,
        )
        if (android.os.Build.VERSION.SDK_INT >= 29)
            Text("Android не показывает приложениям MAC-адреса, поэтому имена устройств здесь привязаны к IP. В версии для компьютера восстановятся только устройства с известным MAC.", color = muted, style = small)
    }
}
