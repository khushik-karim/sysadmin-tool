package local.sysadmintool.tools

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.MoreVert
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
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import local.sysadmintool.core.SnmpV3
import local.sysadmintool.core.SnmpWatch
import local.sysadmintool.core.SnmpWatched
import local.sysadmintool.core.rememberNotificationRequest
import local.sysadmintool.ui.ChoiceRow
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.HostField
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.SectionCard

/** «Слежение по порогам» в инструменте SNMP. */
@Composable
fun SnmpWatchCard(s: SnmpState) {
    val w = s.watch
    var editing by remember { mutableStateOf<SnmpWatched?>(null) }
    var removing by remember { mutableStateOf<SnmpWatched?>(null) }
    val ask = rememberNotificationRequest { }
    val muted = MaterialTheme.colorScheme.onSurfaceVariant; val small = MaterialTheme.typography.bodySmall
    SectionCard("Слежение по порогам") {
        if (w.devices.isEmpty()) Text("Добавьте роутер или коммутатор, и программа сообщит, если порт перегружен, растут ошибки, устройство перегрелось или перестало отвечать", style = small, color = muted)
        w.devices.forEach { d -> WatchRow(w, d, { editing = d }, { removing = d }); HorizontalDivider() }
        OutlinedButton({ editing = s.watchDraft() }) { Text("Добавить") }
        if (w.devices.isNotEmpty()) {
            ChoiceRow("Опрос", SnmpWatch.SCHEDULES.map { it to "$it мин" }, w.every) { w.changeEvery(it) }
            Text("Опрос идёт, пока программа открыта или включён «Мониторинг» с работой в фоне; по мобильной сети — только через VPN. О превышении сообщаем после двух проверок подряд, вторая — через минуту. В тихие часы уведомлений нет. Список, community и пароли SNMPv3 хранятся только на этом телефоне.", style = small, color = muted)
        }
    }
    editing?.let { d -> WatchEditor(w, d) { saved -> editing = null; if (saved) ask() } }
    removing?.let { d ->
        AlertDialog({ removing = null }, title = { Text("Удалить «${d.title}» из слежения?") },
            confirmButton = { TextButton({ w.remove(d); removing = null }) { Text("Удалить", color = MaterialTheme.colorScheme.error) } },
            dismissButton = { TextButton({ removing = null }) { Text("Отмена") } })
    }
}

@Composable
private fun WatchRow(w: SnmpWatch, d: SnmpWatched, edit: () -> Unit, remove: () -> Unit) {
    val s = w.states[d.id]; val muted = MaterialTheme.colorScheme.onSurfaceVariant; val small = MaterialTheme.typography.bodySmall
    var menu by remember { mutableStateOf(false) }
    val color = when {
        !d.on -> muted
        SnmpWatch.SILENT in d.active || s?.error != null -> Red
        d.active.isNotEmpty() -> Orange
        s?.at != null -> Green
        else -> muted
    }
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Box(Modifier.size(9.dp).background(color, CircleShape))
        Column(Modifier.weight(1f)) {
            Text(d.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (d.name.isNotEmpty()) Text(d.host, style = small, color = muted)
            when {
                !d.on -> Text("не следим", style = small, color = muted)
                d.id in w.busy -> Text("опрашиваю…", style = small, color = muted)
                w.offline -> Text("жду локальную сеть или VPN", style = small, color = muted)
                s?.error != null -> Text(s.error, style = small, color = Red)
                else -> Text((s ?: SnmpWatch.State()).summary, style = small, color = muted)
            }
            d.active.filterKeys { it != SnmpWatch.SILENT }.toSortedMap().values.forEach { Text(it, style = small, color = Orange) }
        }
        Box {
            IconButton({ menu = true }) { Icon(Icons.Filled.MoreVert, "Ещё") }
            DropdownMenu(menu, { menu = false }) {
                DropdownMenuItem({ Text("Опросить сейчас") }, { menu = false; w.checkNow(d) }, enabled = d.id !in w.busy)
                DropdownMenuItem({ Text("Изменить") }, { menu = false; edit() })
                DropdownMenuItem({ Text("Удалить") }, { menu = false; remove() })
            }
        }
    }
}

@Composable
private fun WatchEditor(w: SnmpWatch, device: SnmpWatched, close: (Boolean) -> Unit) {
    var d by remember { mutableStateOf(device) }
    var error by remember { mutableStateOf<String?>(null) }
    fun ok() { error = w.save(d); if (error == null) close(true) }
    @Composable
    fun Limit(label: String, v: Int, set: (Int) -> Unit) {
        // Пустое поле — это 0, «не следить».
        OutlinedTextField(if (v == 0) "" else "$v", { t -> set(t.filter(Char::isDigit).take(7).toIntOrNull() ?: 0) }, Modifier.fillMaxWidth(), label = { Text(label) }, placeholder = { Text("не следить") },
            singleLine = true, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number))
    }
    AlertDialog({ close(false) }, title = { Text("Устройство") }, text = {
        Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedTextField(d.name, { d = d.copy(name = it) }, Modifier.fillMaxWidth(), label = { Text("Имя") }, singleLine = true)
            HostField(d.host, { d = d.copy(host = it) }, "Адрес", Modifier.fillMaxWidth()) { ok() }
            ChoiceRow("Версия", listOf(3 to "v3", 2 to "v2c", 1 to "v1"), if (d.v3 != null) 3 else if (d.v2) 2 else 1) { d = if (it == 3) d.copy(v3 = d.v3 ?: SnmpV3()) else d.copy(v3 = null, v2 = it == 2) }
            val a = d.v3
            if (a == null) HostField(d.community, { d = d.copy(community = it) }, "Community", Modifier.fillMaxWidth()) { ok() }
            else {
                HostField(a.user, { d = d.copy(v3 = a.copy(user = it)) }, "Пользователь", Modifier.fillMaxWidth()) { ok() }
                SnmpV3Fields(a) { d = d.copy(v3 = it) }
            }
            Row(verticalAlignment = Alignment.CenterVertically) { Text("Следить", Modifier.weight(1f)); Switch(d.on, { d = d.copy(on = it) }) }
            Limit("Загрузка порта, %", d.load) { d = d.copy(load = it) }
            Limit("Ошибок на порту за час", d.errors) { d = d.copy(errors = it) }
            Limit("Температура, °C", d.temp) { d = d.copy(temp = it) }
            Limit("Процессор, %", d.cpu) { d = d.copy(cpu = it) }
            OutlinedTextField(d.skip, { d = d.copy(skip = it) }, Modifier.fillMaxWidth(), label = { Text("Кроме портов") }, placeholder = { Text("ether5, wlan1") }, singleLine = true)
            Text("Сообщим, когда значение дойдёт до порога. На быстрых портах старых устройств без 64-битных счётчиков загрузку измерить нельзя.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        }
    }, confirmButton = { TextButton({ ok() }) { Text("Сохранить") } }, dismissButton = { TextButton({ close(false) }) { Text("Отмена") } })
}
