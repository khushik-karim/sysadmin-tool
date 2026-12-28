package local.sysadmintool.tools

import android.content.Context
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.OutlinedButton
import androidx.compose.runtime.remember
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.sysadmintool.core.Prefs
import local.sysadmintool.core.RChart
import local.sysadmintool.core.RMetric
import local.sysadmintool.core.RSeries
import local.sysadmintool.core.RTone
import local.sysadmintool.core.Report
import local.sysadmintool.core.SnmpClient
import local.sysadmintool.core.SnmpDevice
import local.sysadmintool.core.SnmpException
import local.sysadmintool.core.SnmpInfo
import local.sysadmintool.core.SnmpMath
import local.sysadmintool.core.SnmpPoint
import local.sysadmintool.core.SnmpPort
import local.sysadmintool.core.SnmpSensor
import local.sysadmintool.core.SnmpAuth
import local.sysadmintool.core.SnmpPriv
import local.sysadmintool.core.SnmpV3
import local.sysadmintool.core.SnmpWatch
import local.sysadmintool.core.SnmpWatched
import local.sysadmintool.core.Validator
import local.sysadmintool.core.cell
import local.sysadmintool.core.fmt
import local.sysadmintool.ui.ChoiceRow
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.HostField
import local.sysadmintool.ui.KV
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.RunButton
import local.sysadmintool.ui.SectionCard
import local.sysadmintool.ui.StatCard
import local.sysadmintool.ui.StatRow
import java.net.Inet4Address
import java.net.InetAddress
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.max

/** Опрос роутера, коммутатора или сервера по SNMP: нагрузка портов, ошибки, время работы, температура. */
class SnmpState(ctx: Context, private val scope: CoroutineScope) {
    private val prefs = Prefs(ctx)
    var host by mutableStateOf(prefs.string("snmp.host").orEmpty())
    /** Работает как пароль, поэтому на диск не сохраняется. */
    var community by mutableStateOf("public")
    /** 1, 2 (v2c) или 3. */
    var version by mutableStateOf(prefs.long("snmp.version", if (prefs.bool("snmp.v2", true)) 2 else 1).toInt())
    /** Пароли на диск не сохраняются, как и community. */
    var v3 by mutableStateOf(SnmpV3(prefs.string("snmp.v3.user").orEmpty(), SnmpV3.auth(prefs.string("snmp.v3.auth")), priv = SnmpV3.priv(prefs.string("snmp.v3.priv"))))
    var interval by mutableStateOf(prefs.long("snmp.interval", 10).toInt())
        private set
    var onlyUp by mutableStateOf(true)
    var selected by mutableStateOf<Long?>(null)

    var running by mutableStateOf(false)
        private set
    var status by mutableStateOf("")
        private set
    var failed by mutableStateOf(false)
        private set
    var info by mutableStateOf<SnmpInfo?>(null)
        private set
    var ports by mutableStateOf<List<SnmpPort>>(emptyList())
        private set
    var sensors by mutableStateOf<List<SnmpSensor>>(emptyList())
        private set
    var target by mutableStateOf("")
        private set
    private var job: Job? = null
    private var client: SnmpClient? = null

    val shown get() = if (onlyUp) ports.filter { it.up } else ports
    val chosen get() = ports.find { it.id == selected }
    val newErrors get() = ports.sumOf { it.newErrors }
    val hottest get() = sensors.maxByOrNull { it.value }

    fun changeInterval(v: Int) { interval = v; prefs.setLong("snmp.interval", v.toLong()) }

    val watch = SnmpWatch.get(ctx).also { it.start() }

    /** Новое устройство для слежения: то, что введено для опроса. */
    fun watchDraft(): SnmpWatched {
        val h = host.trim()
        return if (h.isEmpty() || watch.find(h) != null) SnmpWatched() else SnmpWatched(name = if (target == h) info?.name.orEmpty() else "", host = h, community = community, v2 = version != 1, v3 = v3.takeIf { version == 3 })
    }

    fun stop() {
        if (!running) return
        job?.cancel(); client?.close()
        running = false
        if (status.isNotEmpty()) status += " · остановлено"
    }

    fun start() {
        stop()
        val (h, port) = SnmpWatch.split(host) ?: run { failed = true; status = "Введите адрес устройства, например 192.168.1.1"; return }
        val comm = community.ifEmpty { "public" }; val ver = version != 1
        v3 = v3.copy(user = v3.user.trim())
        val access = v3.takeIf { version == 3 }
        access?.problem?.let { failed = true; status = it; return }
        target = host.trim()
        prefs.setString("snmp.host", target); prefs.setLong("snmp.version", version.toLong())
        access?.let { prefs.setString("snmp.v3.user", it.user); prefs.setString("snmp.v3.auth", it.auth.id); prefs.setString("snmp.v3.priv", it.priv.id) }
        info = null; ports = emptyList(); sensors = emptyList(); selected = null
        running = true; failed = false
        status = "Подключаюсь к $target…"
        job = scope.launch {
            try { run(h, port, comm, ver, access) }
            catch (e: CancellationException) { throw e }
            catch (e: Exception) { failed = true; running = false; status = if (e is SnmpException) e.message!! else "Ошибка опроса: ${e.message}" }
        }
    }

    private suspend fun run(h: String, port: Int, comm: String, ver: Boolean, access: SnmpV3?) = kotlinx.coroutines.coroutineScope {
        suspend fun <T> work(f: () -> T): T = withContext(Dispatchers.IO) { f() }.also { ensureActive() }
        val addr = work { try { InetAddress.getAllByName(h).let { l -> l.find { it is Inet4Address } ?: l.first() } } catch (e: Exception) { throw SnmpException("Не удалось найти адрес узла $h") } }
        val c = work { SnmpClient(addr, port, comm, ver, v3 = access) }
        client = c
        try {
            val dev = SnmpDevice(c)
            info = work { dev.info() }
            status = "Читаю список портов…"
            var list = work { dev.ports() }
            var prev = 0L; var sensorsAt = 0L; var agent = info?.agentUptime; var first = true
            fun now() = System.nanoTime() / 1_000_000
            var agentAt = now()
            while (true) {
                try {
                    val round = now()
                    val k = work { dev.counters() }
                    val t = dev.readAt
                    if (!first) info = work { dev.info() }
                    val u = info?.agentUptime; val read = now()
                    val reset = !first && SnmpMath.rebooted(agent, u, (read - agentAt) / 1000.0)
                    if (!first && k.keys.any { i -> list.none { it.id == i } }) {
                        val known = list.associateBy { it.id }
                        list = work { dev.ports() }.map { known[it.id] ?: it }
                    }
                    val sec = (t - prev) / 1000.0
                    // Некоторые агенты обновляют счётчики раз в 15 секунд: одинаковые показания не считаем нулевой скоростью.
                    val same = !first && !reset && sec < 60 && list.all { p -> k[p.id]?.let { it.c.octIn == p.last.octIn && it.c.octOut == p.last.octOut } ?: true }
                    val clock = System.currentTimeMillis()
                    list = list.map { p ->
                        val v = k[p.id] ?: return@map p.copy(oper = 0, inRate = null, outRate = null)
                        val q = p.copy(admin = v.admin, oper = v.oper)
                        if (first) q.copy(last = v.c) else if (same) q else SnmpMath.apply(q, v.c, sec, reset, clock)
                    }
                    if (!same) prev = t
                    if (!first) { agent = u; agentAt = read }
                    ports = list
                    if (sensorsAt == 0L || t - sensorsAt >= 30_000) { sensors = work { dev.sensors() }; sensorsAt = t }
                    if (!first && selected == null) selected = list.maxByOrNull { max(it.inRate ?: -1.0, it.outRate ?: -1.0) }?.id
                    failed = false
                    status = "Обновлено в ${clockText(clock)}" + if (first) " · скорость появится через несколько секунд" else if (reset) " · устройство перезагружалось" else ""
                    val wait = if (first) 3000 else max(1000, interval * 1000L - (now() - round))
                    first = false
                    delay(wait)
                } catch (e: SnmpException) {
                    if (first) throw e
                    // Устройство пропало: ждём его, показания остаются на экране.
                    val clock = System.currentTimeMillis()
                    list = list.map { it.copy(inRate = null, outRate = null).point(SnmpPoint(clock, null, null)) }
                    ports = list; failed = true
                    status = "Нет ответа с ${clockText(clock)}, пробую снова"
                    delay(interval * 1000L)
                }
            }
        } finally { c.close() }
    }

    // Отчёт

    private fun notes(): List<Pair<RTone, String>> = buildList {
        val bad = ports.filter { it.newErrors > 0 }.sortedByDescending { it.newErrors }
        if (bad.isNotEmpty()) add(RTone.BAD to "За время наблюдения прибавились ошибки: " + bad.take(8).joinToString(", ") { "${it.name} +${it.newErrors}" } +
            (if (bad.size > 8) " и ещё портов: ${bad.size - 8}" else "") + ". Частые причины: кабель, разъём, несовпадение дуплекса.")
        ports.forEach { p -> p.load?.takeIf { it >= 80 }?.let { add(RTone.WARN to "Порт ${p.name} загружен на ${it.fmt(0)} %.") } }
        hottest?.takeIf { it.value >= 60 }?.let { add((if (it.value >= 75) RTone.BAD else RTone.WARN) to "${it.name}: ${it.value.fmt(0)} °C, проверьте охлаждение.") }
        info?.cpu?.takeIf { it >= 80 }?.let { add(RTone.WARN to "Процессор загружен на ${it.fmt(0)} %.") }
        if (isEmpty() && ports.any { it.inRate != null }) add(RTone.GOOD to "Новых ошибок нет, порты не перегружены.")
    }.take(12)

    fun report(): Report {
        val i = info ?: return Report.EMPTY
        val r = Report("Устройство $target" + if (i.name.isNotEmpty()) ", ${i.name}" else "")
        r.metrics(RMetric("Время работы", SnmpMath.uptime(i.uptime)), RMetric("Активных портов", "${ports.count { it.up }} из ${ports.size}"),
            RMetric("Температура", hottest?.let { "${it.value.fmt(0)} °C" } ?: "—", heatTone(hottest?.value), hottest?.name),
            RMetric("Процессор", i.cpu?.let { "${it.fmt(0)} %" } ?: "—", loadTone(i.cpu)),
            RMetric("Новых ошибок", "$newErrors", if (newErrors > 0) RTone.BAD else RTone.GOOD))
        r.notes(notes())
        chosen?.takeIf { it.history.size > 1 }?.let { p ->
            val (d, u) = scale(p)
            r.chart(RChart("Нагрузка порта ${p.name}", u, listOf(RSeries("Входящий", p.history.map { it.i?.div(d) }), RSeries("Исходящий", p.history.map { it.o?.div(d) }, RTone.WARN)),
                p.history.map { clockText(it.time) }))
        }
        r.heading("Порты")
        r.table(listOf("Порт", "Описание", "Состояние", ">Скорость", ">Входящий", ">Исходящий", ">Загрузка", ">Ошибки", ">Отброшено"), shown.map { p ->
            listOf(cell(p.name, mono = true), cell(p.alias), cell(p.state, if (p.up) RTone.GOOD else RTone.MUTED), cell(if (p.speed > 0) SnmpMath.rate(p.speed) else "—"),
                cell(SnmpMath.rate(p.inRate)), cell(SnmpMath.rate(p.outRate)), cell(p.load?.let { "${it.fmt()} %" } ?: "—", loadTone(p.load)),
                cell(count(p.errors, p.newErrors), if (p.newErrors > 0) RTone.BAD else RTone.PLAIN), cell(count(p.drops, p.newDrops), if (p.newDrops > 0) RTone.WARN else RTone.PLAIN))
        })
        if (sensors.isNotEmpty()) {
            r.heading("Температура")
            r.table(listOf("Датчик", ">Температура"), sensors.map { listOf(cell(it.name), cell("${it.value.fmt()} °C", heatTone(it.value))) })
        }
        r.heading("Устройство")
        r.pairs(listOf("Имя" to i.name, "Описание" to i.descr, "Расположение" to i.location, "Контакт" to i.contact).filter { it.second.isNotEmpty() }.map { it.first to cell(it.second) })
        return r
    }

    companion object {
        fun clockText(t: Long): String = SimpleDateFormat("HH:mm:ss", Locale.ROOT).format(Date(t))
        fun loadTone(v: Double?) = if (v == null) RTone.MUTED else if (v < 70) RTone.GOOD else if (v < 90) RTone.WARN else RTone.BAD
        fun heatTone(v: Double?) = if (v == null) RTone.MUTED else if (v < 60) RTone.GOOD else if (v < 75) RTone.WARN else RTone.BAD
        fun count(total: ULong?, new: Long) = total?.let { "$it" + if (new > 0) " (+$new)" else "" } ?: "—"
        fun scale(p: SnmpPort) = SnmpMath.unit(p.history.maxOfOrNull { max(it.i ?: 0.0, it.o ?: 0.0) } ?: 0.0)
        fun color(t: RTone) = when (t) { RTone.GOOD -> Green; RTone.WARN -> Orange; RTone.BAD -> Red; else -> Color.Unspecified }
    }
}

@Composable
fun SnmpScreen(s: SnmpState) {
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                HostField(s.host, { s.host = it }, "Адрес устройства", Modifier.fillMaxWidth()) { s.start() }
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (s.version == 3) HostField(s.v3.user, { s.v3 = s.v3.copy(user = it) }, "Пользователь", Modifier.weight(1f)) { s.start() }
                    else OutlinedTextField(s.community, { s.community = it }, label = { Text("Community") }, singleLine = true, modifier = Modifier.weight(1f),
                        textStyle = MaterialTheme.typography.bodyMedium.copy(fontFamily = Mono))
                    RunButton(s.running, { s.start() }, { s.stop() })
                }
                if (s.version == 3) SnmpV3Fields(s.v3) { s.v3 = it }
                ChoiceRow("Версия", listOf(3 to "v3", 2 to "v2c", 1 to "v1"), s.version) { s.version = it }
                ChoiceRow("Интервал", listOf(5, 10, 30, 60).map { it to "$it с" }, s.interval) { s.changeInterval(it) }
                if (s.status.isNotEmpty()) Text(s.status, style = MaterialTheme.typography.bodySmall, color = if (s.failed) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        item { SnmpWatchCard(s) }
        val i = s.info
        if (i == null) {
            item {
                SectionCard("Опрос по SNMP") {
                    Text("Введите адрес устройства и его community, а для SNMPv3 — пользователя и пароли. SNMP нужно заранее включить в настройках устройства и разрешить чтение. Поддерживаются версии v1, v2c и v3; программа только читает и ничего не меняет.",
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            return@LazyColumn
        }
        item {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                StatRow {
                    StatCard("Устройство", i.name.ifEmpty { s.target }, Modifier.weight(1f))
                    StatCard("Время работы", SnmpMath.uptime(i.uptime), Modifier.weight(1f))
                }
                StatRow {
                    StatCard("Активные порты", "${s.ports.count { it.up }} из ${s.ports.size}", Modifier.weight(1f))
                    StatCard("Новые ошибки", "${s.newErrors}", Modifier.weight(1f), if (s.newErrors > 0) Red else Green)
                }
                StatRow {
                    StatCard("Температура", s.hottest?.let { "${it.value.fmt(0)} °C" } ?: "—", Modifier.weight(1f), SnmpState.color(SnmpState.heatTone(s.hottest?.value)))
                    StatCard("Процессор", i.cpu?.let { "${it.fmt(0)} %" } ?: "—", Modifier.weight(1f), SnmpState.color(SnmpState.loadTone(i.cpu)))
                }
            }
        }
        s.chosen?.let { p -> item { PortChart(p) } }
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Только активные порты", Modifier.weight(1f))
                Switch(s.onlyUp, { s.onlyUp = it })
            }
        }
        items(s.shown, key = { it.id }) { p -> PortRow(p, p.id == s.selected) { s.selected = p.id } }
        if (s.sensors.isNotEmpty()) item {
            SectionCard("Температура") { s.sensors.forEach { KV(it.name, "${it.value.fmt()} °C", keyWidth = 200) } }
        }
        if (i.descr.isNotEmpty() || i.location.isNotEmpty()) item {
            SectionCard("Устройство") {
                if (i.descr.isNotEmpty()) KV("Описание", i.descr, mono = false)
                if (i.location.isNotEmpty()) KV("Расположение", i.location, mono = false)
                if (i.contact.isNotEmpty()) KV("Контакт", i.contact, mono = false)
            }
        }
    }
}

@Composable
private fun PortRow(p: SnmpPort, selected: Boolean, onClick: () -> Unit) {
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    Column(Modifier.fillMaxWidth().clickable(onClick = onClick), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Box(Modifier.size(9.dp).background(if (p.up) Green else if (p.admin == 2) Color.Gray else Red, CircleShape))
            Text(p.name, fontFamily = Mono, fontWeight = FontWeight.SemiBold, color = if (selected) MaterialTheme.colorScheme.primary else Color.Unspecified)
            Text(p.alias, Modifier.weight(1f), color = muted, style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(if (p.up) (if (p.speed > 0) SnmpMath.rate(p.speed) else "") else p.state, color = muted, style = MaterialTheme.typography.bodySmall)
        }
        if (p.up) {
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Text("↓ ${SnmpMath.rate(p.inRate)}", Modifier.weight(1f), style = MaterialTheme.typography.bodySmall)
                Text("↑ ${SnmpMath.rate(p.outRate)}", Modifier.weight(1f), style = MaterialTheme.typography.bodySmall)
                Text(p.load?.let { "${it.fmt()} %" } ?: "—", style = MaterialTheme.typography.bodySmall, color = SnmpState.color(SnmpState.loadTone(p.load)))
            }
            LinearProgressIndicator({ ((p.load ?: 0.0) / 100).toFloat() }, Modifier.fillMaxWidth().height(4.dp), color = if (p.load == null) Color.Gray else SnmpState.color(SnmpState.loadTone(p.load)),
                trackColor = MaterialTheme.colorScheme.surfaceContainerHigh, drawStopIndicator = {})
        }
        Text("Ошибки: ${SnmpState.count(p.errors, p.newErrors)} · отброшено: ${SnmpState.count(p.drops, p.newDrops)}", style = MaterialTheme.typography.labelSmall,
            color = if (p.newErrors > 0) Red else if (p.newDrops > 0) Orange else muted)
        HorizontalDivider(Modifier.padding(top = 4.dp))
    }
}

@Composable
private fun PortChart(p: SnmpPort) {
    val (d, unit) = SnmpState.scale(p)
    val blue = MaterialTheme.colorScheme.primary
    val grid = MaterialTheme.colorScheme.outlineVariant
    val pts = p.history.takeLast(120)
    val top = max(1e-3, pts.maxOfOrNull { max(it.i ?: 0.0, it.o ?: 0.0) }?.div(d) ?: 1.0) * 1.15
    SectionCard("Порт ${p.name}, $unit") {
        Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            for ((c, t) in listOf(blue to "Входящий ${SnmpMath.rate(p.inRate)}", Orange to "Исходящий ${SnmpMath.rate(p.outRate)}"))
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                    Box(Modifier.size(8.dp).background(c, CircleShape)); Text(t, style = MaterialTheme.typography.labelSmall)
                }
        }
        Row {
            Column(Modifier.height(120.dp), verticalArrangement = Arrangement.SpaceBetween) {
                for (v in listOf(top, top / 2, 0.0)) Text(v.fmt(if (v >= 10 || v == 0.0) 0 else 1), style = MaterialTheme.typography.labelSmall)
            }
            Canvas(Modifier.fillMaxWidth().height(120.dp).padding(start = 6.dp)) {
                for (k in 0..2) drawLine(grid, Offset(0f, size.height * k / 2), Offset(size.width, size.height * k / 2), 1f)
                val dx = if (pts.size > 1) size.width / (pts.size - 1) else 0f
                for ((c, get) in listOf<Pair<Color, (SnmpPoint) -> Double?>>(blue to { it.i }, Orange to { it.o })) {
                    val path = Path(); var on = false
                    pts.forEachIndexed { n, s ->
                        val v = get(s)
                        if (v == null) { on = false; return@forEachIndexed }
                        val y = (size.height * (1 - v / d / top)).toFloat()
                        if (on) path.lineTo(n * dx, y) else { path.moveTo(n * dx, y); on = true }
                        if (pts.size < 40) drawCircle(c, 3f, Offset(n * dx, y))
                    }
                    drawPath(path, c, style = Stroke(width = 4f))
                }
            }
        }
    }
}

/** Проверка и шифрование SNMPv3. */
@Composable
fun SnmpV3Fields(a: SnmpV3, change: (SnmpV3) -> Unit) {
    @Composable
    fun Pick(label: String, now: String, options: List<Pair<String, SnmpV3>>) {
        var open by remember { mutableStateOf(false) }
        Box {
            OutlinedButton({ open = true }, Modifier.fillMaxWidth()) { Text("$label: $now") }
            DropdownMenu(open, { open = false }) { options.forEach { (t, v) -> DropdownMenuItem({ Text(t) }, { open = false; change(v) }) } }
        }
    }
    @Composable
    fun Pass(label: String, v: String, set: (String) -> Unit) = OutlinedTextField(v, set, Modifier.fillMaxWidth(), label = { Text(label) }, singleLine = true,
        visualTransformation = PasswordVisualTransformation(), keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password))
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Pick("Проверка", a.auth.title, SnmpAuth.entries.map { it.title to a.copy(auth = it) })
        if (a.auth != SnmpAuth.NONE) {
            Pass("Пароль проверки", a.authPass) { change(a.copy(authPass = it)) }
            Pick("Шифрование", a.priv.title, SnmpPriv.entries.map { it.title to a.copy(priv = it) })
            if (a.priv != SnmpPriv.NONE) Pass("Пароль шифрования", a.privPass) { change(a.copy(privPass = it)) }
        }
    }
}
