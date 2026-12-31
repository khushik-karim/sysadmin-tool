package local.sysadmintool.tools

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.PlayArrow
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
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import local.sysadmintool.core.LanAgent
import local.sysadmintool.core.LanAgents
import local.sysadmintool.core.LanPoint
import local.sysadmintool.core.rememberNotificationRequest
import local.sysadmintool.ui.ChoiceRow
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.HostField
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.SectionCard
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

private fun speed(v: Double?) = v?.let { SpeedTestState.fmtSpeed(it) } ?: "—"
internal fun lanTime(ms: Long): String {
    val day = SimpleDateFormat("dd.MM.yy", Locale.ROOT)
    return SimpleDateFormat(if (day.format(Date(ms)) == day.format(Date())) "HH:mm" else "dd.MM.yy HH:mm", Locale.ROOT).format(Date(ms))
}

/** Список агентов в «Скорости LAN». */
@Composable
fun LanAgentsCard(s: LanSpeedState) {
    val store = s.agents
    var editing by remember { mutableStateOf<LanAgent?>(null) }
    var details by remember { mutableStateOf<LanAgent?>(null) }
    var removing by remember { mutableStateOf<LanAgent?>(null) }
    val ask = rememberNotificationRequest { }
    val muted = MaterialTheme.colorScheme.onSurfaceVariant; val small = MaterialTheme.typography.bodySmall
    LaunchedEffect(Unit) { store.checkLinks() }

    SectionCard("Агенты") {
        if (store.agents.isEmpty()) Text("Добавьте компьютеры с агентом, чтобы мерить скорость до них одной кнопкой или по расписанию", style = small, color = muted)
        store.agents.forEach { a ->
            AgentRow(s, a, { editing = a }, { details = a }, { removing = a })
            HorizontalDivider()
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            if (store.busy) OutlinedButton({ store.stop() }) { Text("Стоп") }
            else if (store.agents.isNotEmpty()) OutlinedButton({ store.measureNow(store.agents.toList()) }, enabled = !s.running) { Text("Измерить все") }
            OutlinedButton({ editing = s.draft() }) { Text("Добавить") }
        }
        if (store.agents.isNotEmpty()) {
            ChoiceRow("По расписанию", LanAgents.SCHEDULES.map { it to when (it) { 0 -> "нет"; 24 -> "сутки"; else -> "$it ч" } }, store.every) { store.changeEvery(it); if (it > 0) ask() }
            if (store.every > 0) Text("Замеры идут, пока программа открыта или включён «Мониторинг» с работой в фоне. По мобильной сети расписание не мерит.", style = small, color = muted)
        }
    }

    editing?.let { a -> AgentEditor(store, a) { editing = null } }
    details?.let { a -> AgentHistory(store, a) { details = null } }
    removing?.let { a ->
        AlertDialog({ removing = null }, title = { Text("Удалить «${a.title}»?") }, text = { Text("Удалится и история замеров. Сам агент на том компьютере останется.") },
            confirmButton = { TextButton({ store.remove(a); removing = null }) { Text("Удалить", color = MaterialTheme.colorScheme.error) } },
            dismissButton = { TextButton({ removing = null }) { Text("Отмена") } })
    }
}

@Composable
private fun AgentRow(s: LanSpeedState, a: LanAgent, edit: () -> Unit, history: () -> Unit, remove: () -> Unit) {
    val store = s.agents; val p = store.last(a); val problem = store.problems[a.id]; val now = store.current == a.id
    val muted = MaterialTheme.colorScheme.onSurfaceVariant; val small = MaterialTheme.typography.bodySmall
    var menu by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Box(Modifier.size(9.dp).background(if (problem == null) muted else if (problem.isEmpty()) Green else Red, CircleShape))
        Column(Modifier.weight(1f)) {
            Text(a.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (a.name.isNotEmpty()) Text(a.host, style = small, color = muted)
            when {
                now -> Text(store.live?.let { "${speed(it)} Мбит/с" } ?: "подключаюсь…", style = small, color = muted)
                !problem.isNullOrEmpty() -> Text(problem, style = small, color = Red)
                p == null -> Text("замеров нет", style = small, color = muted)
                p.error != null -> Text("${lanTime(p.time)} · ${p.error}", style = small, color = Red)
                else -> {
                    Text("↓ ${speed(p.down)}  ↑ ${speed(p.up)} Мбит/с · ${lanTime(p.time)}", style = small, color = if (p.low) Orange else Color.Unspecified)
                    if (p.low) LanAgents.usual(store.history[a.id].orEmpty(), a.baseFrom)?.let { Text("обычно ↓ ${speed(it.first)}  ↑ ${speed(it.second)}", style = small, color = Orange) }
                }
            }
        }
        IconButton({ store.measureNow(listOf(a)) }, enabled = !store.busy && !s.running && a.code.isNotEmpty()) { Icon(Icons.Filled.PlayArrow, "Измерить ${a.title}") }
        Box {
            IconButton({ menu = true }, enabled = !now) { Icon(Icons.Filled.MoreVert, "Ещё") }
            DropdownMenu(menu, { menu = false }) {
                DropdownMenuItem({ Text("История") }, { menu = false; history() }, enabled = p != null)
                DropdownMenuItem({ Text("Изменить") }, { menu = false; edit() })
                if (a.low) DropdownMenuItem({ Text("Считать эту скорость обычной") }, { menu = false; store.acceptAsNormal(a) })
                DropdownMenuItem({ Text("Удалить") }, { menu = false; remove() })
            }
        }
    }
}

@Composable
private fun AgentEditor(store: LanAgents, agent: LanAgent, close: () -> Unit) {
    var a by remember { mutableStateOf(agent) }
    var error by remember { mutableStateOf<String?>(null) }
    fun ok() { error = store.save(a); if (error == null) close() }
    AlertDialog(close, title = { Text("Агент") }, text = {
        Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedTextField(a.name, { a = a.copy(name = it) }, Modifier.fillMaxWidth(), label = { Text("Имя") }, singleLine = true)
            HostField(a.host, { a = a.copy(host = it) }, "Адрес", Modifier.fillMaxWidth()) { ok() }
            HostField(a.code, { a = a.copy(code = it) }, "Код доступа", Modifier.fillMaxWidth()) { ok() }
            Row(verticalAlignment = Alignment.CenterVertically) { Text("Мерить по расписанию", Modifier.weight(1f)); Switch(a.auto, { a = a.copy(auto = it) }) }
            error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        }
    }, confirmButton = { TextButton({ ok() }) { Text("Сохранить") } }, dismissButton = { TextButton(close) { Text("Отмена") } })
}

@Composable
private fun AgentHistory(store: LanAgents, a: LanAgent, close: () -> Unit) {
    val all: List<LanPoint> = store.history[a.id].orEmpty(); val ok = all.filter { it.error == null }.takeLast(200)
    val small = MaterialTheme.typography.bodySmall; val muted = MaterialTheme.colorScheme.onSurfaceVariant
    AlertDialog(close, title = { Text(a.title) }, text = {
        Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(LanAgents.usual(all, a.baseFrom)?.let { "Обычная скорость: приём ${speed(it.first)}, передача ${speed(it.second)} Мбит/с" } ?: "Обычная скорость станет известна после трёх удачных замеров", style = small, color = muted)
            SpeedChart(ok.mapNotNull { it.down }, ok.mapNotNull { it.up }, Modifier.fillMaxWidth().height(130.dp))
            Row {
                Text("● приём  ", color = DownColor, style = MaterialTheme.typography.labelSmall)
                Text("● передача", color = UpColor, style = MaterialTheme.typography.labelSmall)
            }
            all.takeLast(100).asReversed().forEach { p ->
                Row(Modifier.fillMaxWidth().padding(vertical = 2.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text(lanTime(p.time), style = small, color = muted)
                    Text(p.error ?: "↓ ${speed(p.down)}  ↑ ${speed(p.up)}", style = small, color = if (p.error != null) Red else if (p.low) Orange else Color.Unspecified)
                }
            }
        }
    }, confirmButton = { TextButton(close) { Text("Готово") } })
}
