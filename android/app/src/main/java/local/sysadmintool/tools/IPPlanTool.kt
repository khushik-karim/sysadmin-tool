package local.sysadmintool.tools

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.LinearProgressIndicator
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import local.sysadmintool.core.DeviceMenu
import local.sysadmintool.core.IPPlan
import local.sysadmintool.core.IPv4
import local.sysadmintool.core.Oui
import local.sysadmintool.core.Report
import local.sysadmintool.ui.ChoiceRow
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.HostField
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.RunButton
import local.sysadmintool.ui.StatCard
import local.sysadmintool.ui.StatRow

private val Blue = Color(0xFF0A84FF)
private val Purple = Color(0xFFBF5AF2)
private fun color(s: IPPlan.State) = when (s) {
    IPPlan.State.ONLINE -> Green
    IPPlan.State.OFFLINE -> Blue
    IPPlan.State.STALE -> Orange
    IPPlan.State.RESERVED -> Purple
    else -> Color.Gray
}

private fun rows(plan: IPPlan, lan: LanState, n: IPPlan.Net) =
    plan.rows(n, lan.hosts.map { it.ip }.toSet()) { e -> e.mac?.let { lan.label(it) } ?: lan.label(e.ip) }

fun ipPlanReport(plan: IPPlan, lan: LanState): Report {
    val n = IPPlan.parse(plan.subnet)
    return if (n == null || plan.entries.isEmpty()) Report.EMPTY else plan.report(n, rows(plan, lan, n))
}

@Composable
fun IPPlanScreen(lan: LanState) {
    val plan = IPPlan.get(LocalContext.current)
    LaunchedEffect(Unit) { if (plan.subnet.isEmpty()) { if (lan.subnet.isEmpty()) lan.detect(); plan.changeSubnet(lan.subnet) } }
    val net = IPPlan.parse(plan.subnet)
    val all = if (net == null) emptyList() else rows(plan, lan, net)
    var editing by remember { mutableStateOf<IPPlan.Row?>(null) }
    var pool by remember { mutableStateOf(false) }
    val muted = MaterialTheme.colorScheme.onSurfaceVariant; val small = MaterialTheme.typography.bodySmall
    fun scan() { if (net != null) { lan.subnet = net.key; lan.start() } }
    val shown = all.filter { it.passes(plan.filter) }

    LazyVerticalGrid(GridCells.Adaptive(46.dp), Modifier.fillMaxSize().padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(5.dp), horizontalArrangement = Arrangement.spacedBy(5.dp)) {
        item(span = { GridItemSpan(maxLineSpan) }) {
            Column(Modifier.padding(top = 16.dp, bottom = 6.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    HostField(plan.subnet, { plan.changeSubnet(it) }, "Подсеть", Modifier.weight(1f)) { scan() }
                    RunButton(lan.running, { scan() }, { lan.stop() }, "Скан")
                }
                if (net == null && plan.subnet.isNotEmpty()) Text("Подсеть от /22 до /30, например 192.168.1.0/24", color = Red, style = small)
                if (lan.running && lan.total > 0) LinearProgressIndicator({ lan.done.toFloat() / lan.total }, Modifier.fillMaxWidth())
                if (net != null) {
                    StatRow {
                        StatCard("Заняты", "${all.count { it.state.busy }}", Modifier.weight(1f))
                        StatCard("Свободны", "${all.count { it.state == IPPlan.State.FREE }}", Modifier.weight(1f), Green)
                        StatCard("В резерве", "${all.count { it.reserved }}", Modifier.weight(1f), Purple)
                    }
                    ChoiceRow("Показать", IPPlan.Filter.entries.map { it to it.title }, plan.filter) { plan.filter = it }
                    val free = if (plan.entries.isEmpty()) null else IPPlan.firstFree(all)
                    if (free != null) OutlinedButton({ editing = free }) { Text("Первый свободный: ${free.ip}") }
                    TextButton({ pool = true }) { Text(plan.pool(net)?.let { "DHCP: ${IPv4.str(it.first)} – ${IPv4.str(it.last)}" } ?: "Указать диапазон DHCP…") }
                    Legend()
                    if (shown.isEmpty()) Text("Таких адресов нет", color = muted)
                }
            }
        }
        shown.groupBy { it.address shr 8 }.let { blocks -> blocks.forEach { (block, list) ->
            if (blocks.size > 1) item(span = { GridItemSpan(maxLineSpan) }) { Text("${IPv4.str(block shl 8)}/24", fontFamily = Mono, color = muted, style = small) }
            items(list, key = { it.address }) { Cell(it) { editing = it } }
        } }
        item(span = { GridItemSpan(maxLineSpan) }) {
            Text("Программа запоминает, кто отвечал, при каждом сканировании здесь и в сканере LAN. «Давно молчит» — не отвечал больше ${IPPlan.STALE_DAYS} дней. «Свободен» — ещё ни разу не отвечал: выключенное устройство, которое программа не видела, сюда тоже попадёт. Некоторые устройства не отвечают на проверку, их адреса лучше закрепить.",
                Modifier.padding(vertical = 12.dp), style = small, color = muted)
        }
    }
    editing?.let { x -> AddressDialog(plan, x) { editing = null } }
    if (pool && net != null) PoolDialog(plan, net) { pool = false }
}

@Composable
private fun Legend() {
    val small = MaterialTheme.typography.labelSmall; val muted = MaterialTheme.colorScheme.onSurfaceVariant
    @OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
    androidx.compose.foundation.layout.FlowRow(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        IPPlan.State.entries.filter { it != IPPlan.State.SERVICE }.forEach { s ->
            Text("■ ${s.title}", style = small, color = if (s == IPPlan.State.FREE) muted else color(s))
        }
        Text("🔒 закреплён", style = small, color = muted)
        Text("▢ рамка: DHCP", style = small, color = muted)
    }
}

@Composable
private fun Cell(x: IPPlan.Row, open: () -> Unit) {
    val service = x.state == IPPlan.State.SERVICE; val free = x.state == IPPlan.State.FREE; val shape = RoundedCornerShape(6.dp)
    val hint = listOfNotNull("${x.ip}: ${x.state.title}", x.name.ifEmpty { null }, if (x.reserved) "адрес закреплён" else null, if (x.conflict) "отвечает другое устройство" else null, if (x.dhcp) "из диапазона DHCP" else null).joinToString(", ")
    var m = Modifier.fillMaxWidth().height(40.dp).clip(shape).background(color(x.state).copy(alpha = if (service) 0.04f else if (free) 0.14f else 0.4f))
    if (x.conflict) m = m.border(2.dp, Red, shape) else if (x.dhcp) m = m.border(1.dp, MaterialTheme.colorScheme.outline, shape)
    Box(m.clickable(enabled = !service, onClick = open).semantics { contentDescription = hint }, contentAlignment = Alignment.Center) {
        Text("${x.address and 255}", fontFamily = Mono, fontSize = 13.sp, fontWeight = if (x.state.busy) FontWeight.SemiBold else null,
            color = if (free || service) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.onSurface)
        if (x.reserved) Text("🔒", Modifier.align(Alignment.TopEnd), fontSize = 8.sp)
    }
}

/** Один адрес: закрепить, подписать, забыть. */
@Composable
private fun AddressDialog(plan: IPPlan, x: IPPlan.Row, close: () -> Unit) {
    val e = x.entry
    // Свободный адрес открывают, чтобы закрепить.
    var reserved by remember { mutableStateOf(e?.reserved ?: true) }
    var name by remember { mutableStateOf(e?.name.orEmpty()) }
    var note by remember { mutableStateOf(e?.note.orEmpty()) }
    var owner by remember { mutableStateOf(e?.owner ?: if (e?.reserved == true) "" else e?.mac.orEmpty()) }
    var error by remember { mutableStateOf<String?>(null) }
    var menu by remember { mutableStateOf(false) }
    val small = MaterialTheme.typography.bodySmall; val muted = MaterialTheme.colorScheme.onSurfaceVariant
    AlertDialog(close, title = { Text(x.ip, fontFamily = Mono) }, text = {
        Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(listOfNotNull(x.state.title, e?.last?.let { "последний ответ ${IPPlan.date(it)}" }, e?.host?.let { "имя в сети: $it" },
                e?.mac?.let { m -> "MAC: $m" + Oui.describe(m).let { if (it.isEmpty()) "" else " ($it)" } }).joinToString("\n"), style = small, color = muted)
            if (x.conflict) Text("Адрес закреплён за ${e?.owner}, а отвечает другое устройство.", color = Red, style = small)
            Box {
                OutlinedButton({ menu = true }) { Text("Действия") }
                DeviceMenu(menu, { menu = false }, x.ip, e?.mac, x.name.ifEmpty { null })
            }
            Row(verticalAlignment = Alignment.CenterVertically) { Text("Закрепить адрес", Modifier.weight(1f)); Switch(reserved, { reserved = it }) }
            OutlinedTextField(name, { name = it.take(80) }, Modifier.fillMaxWidth(), singleLine = true, label = { Text("Имя") }, placeholder = { Text("например, Принтер бухгалтерии") })
            if (reserved) HostField(owner, { owner = it }, "За MAC (необязательно)", Modifier.fillMaxWidth())
            OutlinedTextField(note, { note = it.take(500) }, Modifier.fillMaxWidth(), label = { Text("Заметка") }, maxLines = 5, placeholder = { Text("где стоит, кто отвечает…") })
            if (reserved && x.dhcp) Text("Адрес внутри диапазона DHCP: роутер может выдать его другому устройству. Закрепите его и в настройках роутера.", color = Orange, style = small)
            Text("Это пометка в плане, настройки роутера она не меняет.", style = small, color = muted)
            error?.let { Text(it, color = Red) }
            if (e != null) TextButton({ plan.forget(x.ip); close() }) { Text("Забыть адрес", color = MaterialTheme.colorScheme.error) }
        }
    }, confirmButton = { TextButton({ error = plan.save(x.ip, reserved, name, note, owner); if (error == null) close() }) { Text("Сохранить") } },
        dismissButton = { TextButton(close) { Text("Отмена") } })
}

@Composable
private fun PoolDialog(plan: IPPlan, n: IPPlan.Net, close: () -> Unit) {
    val p = plan.pool(n)
    var from by remember { mutableStateOf(p?.let { IPv4.str(it.first) }.orEmpty()) }
    var to by remember { mutableStateOf(p?.let { IPv4.str(it.last) }.orEmpty()) }
    var error by remember { mutableStateOf<String?>(null) }
    fun ok() { error = plan.setPool(n, from, to); if (error == null) close() }
    AlertDialog(close, title = { Text("Диапазон DHCP") }, text = {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            HostField(from, { from = it }, "Первый адрес", Modifier.fillMaxWidth()) { ok() }
            HostField(to, { to = it }, "Последний адрес", Modifier.fillMaxWidth()) { ok() }
            Text("Эти адреса роутер раздаёт сам, поэтому как свободные мы их не предлагаем. Пустые поля убирают диапазон.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            error?.let { Text(it, color = Red) }
        }
    }, confirmButton = { TextButton({ ok() }) { Text("Сохранить") } }, dismissButton = { TextButton(close) { Text("Отмена") } })
}
