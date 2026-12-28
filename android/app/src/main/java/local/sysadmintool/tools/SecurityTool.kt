package local.sysadmintool.tools

import android.app.Application
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Done
import androidx.compose.material.icons.filled.Error
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import local.sysadmintool.core.ConfigKind
import local.sysadmintool.core.ConfigWatch
import local.sysadmintool.core.IPv4
import local.sysadmintool.core.NetInfo
import local.sysadmintool.core.Prefs
import local.sysadmintool.core.RMetric
import local.sysadmintool.core.RTone
import local.sysadmintool.core.Report
import local.sysadmintool.core.SecurityConfig
import local.sysadmintool.core.SecurityFinding
import local.sysadmintool.core.SecurityHistory
import local.sysadmintool.core.SecurityProbe
import local.sysadmintool.core.SecurityRules
import local.sysadmintool.core.cell
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.RunButton
import local.sysadmintool.ui.SectionCard
import local.sysadmintool.ui.StatCard
import local.sysadmintool.ui.StatRow
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** Проверка безопасности: опасные службы у устройств сети и ошибки в сохранённых настройках. */
class SecurityState(private val app: Application, private val scope: CoroutineScope, private val lan: LanState, private val configs: ConfigWatch) {
    data class Device(val host: String, val name: String = "", val findings: List<SecurityFinding> = emptyList(), val mac: String = "") {
        val worst get() = findings.maxOfOrNull { it.level } ?: -1
        val order get() = IPv4.parse(host) ?: Long.MAX_VALUE
        val title get() = name.ifEmpty { host }
        val full get() = if (name.isEmpty()) host else "$name ($host)"
    }

    private val prefs = Prefs(app)
    var checkNet by mutableStateOf(!prefs.bool("security.nonet"))
        private set
    var checkConfigs by mutableStateOf(!prefs.bool("security.noconfigs"))
        private set
    val devices = mutableStateListOf<Device>()
    val notes = mutableStateListOf<String>()
    var running by mutableStateOf(false)
    var progress by mutableFloatStateOf(0f)
    var status by mutableStateOf("")
    var finished by mutableStateOf<Long?>(null)
    private var job: Job? = null
    var diff by mutableStateOf<SecurityHistory.Diff?>(null)
    val ignored = mutableStateListOf<SecurityHistory.Ignored>().apply { addAll(SecurityHistory.loadIgnored(prefs)) }
    /** Проверенное до конца в этот раз: только об этом можно сказать «исправлено». */
    private val doneNet = HashSet<String>()
    private val doneConfigs = HashSet<String>()

    private fun rule(d: Device, key: String) = ignored.firstOrNull { it.hides(d.host, d.mac, key) }
    /** Устройства без скрытых замечаний. */
    private val visible get() = devices.map { d -> d.copy(findings = d.findings.filter { rule(d, it.key) == null }) }
    /** Скрытые, которые нашлись и в этот раз. */
    val muted get() = devices.flatMap { d -> d.findings.mapNotNull { f -> rule(d, f.key)?.let { d to it } } }
    fun isNew(d: Device, f: SecurityFinding) = diff?.fresh?.contains(SecurityHistory.id(d.host, f.key)) == true

    fun ignore(d: Device, f: SecurityFinding, reason: String) {
        ignored.removeAll { it.hides(d.host, d.mac, f.key) }
        ignored += SecurityHistory.Ignored(d.host, f.key, f.title, reason.trim().take(200), System.currentTimeMillis(), d.mac)
        SecurityHistory.saveIgnored(prefs, ignored)
    }

    fun restore(i: SecurityHistory.Ignored) { ignored.remove(i); SecurityHistory.saveIgnored(prefs, ignored) }

    /** Сравнить с прошлой проверкой и запомнить эту. */
    private fun remember() {
        val hosts = SecurityHistory.load(prefs)
        val hidden = devices.flatMap { d -> d.findings.filter { rule(d, it.key) != null }.map { SecurityHistory.id(d.host, it.key) } }.toSet()
        diff = SecurityHistory.update(hosts, devices.map { SecurityHistory.Found(it.host, it.name, it.mac, it.findings) }, doneNet, doneConfigs, hidden, System.currentTimeMillis())
        SecurityHistory.save(prefs, hosts)
    }

    fun toggleNet() { checkNet = !checkNet; prefs.setBool("security.nonet", !checkNet) }
    fun toggleConfigs() { checkConfigs = !checkConfigs; prefs.setBool("security.noconfigs", !checkConfigs) }

    /** Сначала самые опасные, внутри — по адресу. */
    val sorted get() = visible.filter { it.findings.isNotEmpty() }.sortedWith(compareByDescending<Device> { it.worst }.thenBy { it.order })
    val clean get() = visible.filter { it.findings.isEmpty() }.sortedBy { it.order }
    fun count(level: Int) = visible.sumOf { d -> d.findings.count { it.level == level } }
    val verdict get() = if (count(2) > 0) "Есть опасные проблемы: начните с них" to 2 else if (count(1) > 0) "Опасного не найдено, но есть что исправить" to 1 else "Серьёзных проблем не найдено" to 0

    private fun add(host: String, name: String? = null, f: List<SecurityFinding> = emptyList()) {
        val i = devices.indexOfFirst { it.host == host }; val old = if (i >= 0) devices[i] else Device(host)
        val d = old.copy(name = name?.takeIf { it.isNotEmpty() } ?: old.name, findings = (old.findings + f).sortedByDescending { it.level })
        if (i >= 0) devices[i] = d else devices += d
    }

    fun start() {
        if (running) return
        running = true; progress = 0f; devices.clear(); notes.clear(); doneNet.clear(); doneConfigs.clear(); diff = null; finished = null; status = "Готовлю правила…"
        job = scope.launch {
            try {
                val rules = withContext(Dispatchers.IO) { SecurityRules.get(app) }
                if (checkConfigs) configs(rules)
                if (checkNet) network(rules)
                finished = System.currentTimeMillis(); remember()
                status = if (devices.isEmpty()) "" else "Проверено устройств: ${devices.size}"
            } finally { running = false }
        }
    }

    fun stop() { job?.cancel(); status = "Остановлено: показано то, что успели проверить" }

    private suspend fun configs(rules: SecurityRules) {
        status = "Проверяю копии конфигураций…"
        var empty = 0
        for (d in configs.devices.toList()) {
            val v = configs.versions[d.id]?.firstOrNull() ?: run { empty++; null } ?: continue
            val found = withContext(Dispatchers.Default) {
                val text = configs.text(v)
                (if (d.kind == ConfigKind.CUSTOM) SecurityConfig.detect(text, rules) else d.kind.id)?.let { SecurityConfig.check(it, text, rules) }
            }
            if (found == null) { notes += "${d.title}: по настройкам не удалось понять тип устройства, правила не применялись"; continue }
            doneConfigs += d.host
            add(d.host, d.name, found.map { it.copy(detail = "Копия от ${time(v.date)}, ${it.detail}") })
        }
        if (configs.devices.isEmpty()) notes += "Копий конфигураций пока нет. Добавьте роутеры и коммутаторы в «Копии конфигураций», и программа проверит их настройки"
        else if (empty > 0) notes += "Устройств без снятых настроек: $empty. Снимите их в «Копиях конфигураций»"
    }

    private suspend fun network(rules: SecurityRules) {
        status = "Ищу устройства в сети…"
        val a = NetInfo.active(app); val v4 = a?.ipv4; val ip = v4?.let { IPv4.parse(it.address) }
        if (a == null || v4 == null || ip == null || v4.prefix > 30 || a.transport !in listOf("Wi-Fi", "Ethernet")) { notes += "Нет подключения к локальной сети: устройства не проверялись"; return }
        val p = maxOf(v4.prefix, 22); val base = ip and IPv4.mask(p); val subnet = "${IPv4.str(base)}/$p"
        if (v4.prefix < 22) notes += "Сеть больше /22, проверена часть вокруг вашего адреса: $subnet"
        val hosts = lan.sweep(base + 1, (base or (IPv4.mask(p).inv() and 0xFFFFFFFFL)) - 1, v4.address)
        if (hosts.isEmpty()) { notes += "В сети $subnet другие устройства не найдены"; return }
        hosts.forEach { h -> add(h.ip, if (devices.any { it.host == h.ip && it.name.isNotEmpty() }) null else lan.label(h.historyKey) ?: h.name) }
        val macs = hosts.associate { it.ip to it.mac?.lowercase().orEmpty() }
        for (i in devices.indices) macs[devices[i].host]?.let { devices[i] = devices[i].copy(mac = it) }
        status = "Проверяю устройства: ${hosts.size}, сеть $subnet…"
        probe(hosts.map { it.ip }, rules)
        hosts.mapTo(doneNet) { it.ip }
    }

    suspend fun probe(hosts: List<String>, rules: SecurityRules) {
        // Порты одного устройства не идут подряд: так его не перегрузить.
        val jobs = ArrayList<Pair<String, suspend () -> SecurityFinding?>>()
        for (p in rules.ports) for (h in hosts) jobs += h to { SecurityProbe.check(h, p) }
        for (p in rules.web.ports) for (h in hosts) jobs += h to { SecurityProbe.check(h, rules.web, p) }
        for (s in rules.snmp) for (h in hosts) jobs += h to { SecurityProbe.check(h, s) }
        val sem = Semaphore(64); var done = 0
        coroutineScope {
            for ((h, run) in jobs) launch {
                val f = sem.withPermit { run() }
                progress = ++done / jobs.size.toFloat()
                if (f != null) add(h, null, listOf(f))
            }
        }
    }

    fun report(): Report {
        if (devices.isEmpty()) return Report.EMPTY
        val r = Report(finished?.let { "Проверено ${time(it)}" } ?: "Проверка не закончена")
        r.metrics(RMetric("Опасно", "${count(2)}", if (count(2) > 0) RTone.BAD else RTone.GOOD), RMetric("Внимание", "${count(1)}", if (count(1) > 0) RTone.WARN else RTone.GOOD),
            RMetric("К сведению", "${count(0)}", RTone.MUTED), RMetric("Устройств", "${devices.size}"))
        r.notes(listOf((if (verdict.second == 2) RTone.BAD else if (verdict.second == 1) RTone.WARN else RTone.GOOD) to verdict.first) + notes.map { RTone.ACCENT to it })
        diff?.let { x ->
            r.heading("С прошлой проверки", time(x.since)); r.text(x.summary)
            if (x.fixed.isNotEmpty()) r.table(listOf("Исправлено", "Устройство", "Почему так считаем"), x.fixed.map { listOf(cell(it.title, RTone.GOOD), cell(it.full), cell(it.how)) })
        }
        for (d in sorted) {
            r.heading(d.title, d.host.takeIf { d.name.isNotEmpty() })
            r.table(listOf("Уровень", "Замечание", "Где", "Что сделать"), d.findings.map { f ->
                listOf(cell(LEVELS[f.level], if (f.level == 2) RTone.BAD else if (f.level == 1) RTone.WARN else RTone.MUTED), cell(f.title + if (isNew(d, f)) " (новое)" else ""), cell(f.detail), cell(f.advice))
            })
        }
        if (clean.isNotEmpty()) { r.heading("Без замечаний"); r.text(clean.joinToString(", ") { it.full }) }
        if (muted.isNotEmpty()) {
            r.heading("Скрытые замечания")
            r.table(listOf("Замечание", "Устройство", "Причина", "Скрыто"), muted.map { (d, i) -> listOf(cell(i.title), cell(d.full), cell(i.reason.ifEmpty { "не указана" }), cell(time(i.date))) })
        }
        return r
    }

    companion object {
        val LEVELS = listOf("К сведению", "Внимание", "Опасно")
        fun time(ms: Long): String = SimpleDateFormat("dd.MM.yyyy HH:mm", Locale.ROOT).format(Date(ms))
    }
}

@Composable
fun SecurityScreen(s: SecurityState) {
    val muted = MaterialTheme.colorScheme.onSurfaceVariant; val small = MaterialTheme.typography.bodySmall
    var hiding by remember { mutableStateOf<Pair<SecurityState.Device, SecurityFinding>?>(null) }
    var reason by remember { mutableStateOf("") }
    var showMuted by remember { mutableStateOf(false) }
    hiding?.let { (d, f) ->
        AlertDialog({ hiding = null }, title = { Text("Скрыть «${f.title}»?") }, text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text("Для устройства ${d.title} это замечание больше не будет считаться проблемой. Вернуть его можно внизу списка.")
                OutlinedTextField(reason, { reason = it }, Modifier.fillMaxWidth(), label = { Text("Причина, необязательно") })
            }
        }, confirmButton = { TextButton({ s.ignore(d, f, reason); hiding = null }) { Text("Скрыть") } }, dismissButton = { TextButton({ hiding = null }) { Text("Отмена") } })
    }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            FilterChip(s.checkNet, { s.toggleNet() }, { Text("Устройства сети") }, enabled = !s.running, leadingIcon = if (s.checkNet) ({ Icon(Icons.Filled.Done, null, Modifier.size(18.dp)) }) else null)
            FilterChip(s.checkConfigs, { s.toggleConfigs() }, { Text("Копии конфигураций") }, enabled = !s.running, leadingIcon = if (s.checkConfigs) ({ Icon(Icons.Filled.Done, null, Modifier.size(18.dp)) }) else null)
        }
        if (s.running || s.checkNet || s.checkConfigs) RunButton(s.running, { s.start() }, { s.stop() }, "Проверить")
        if (s.running) LinearProgressIndicator(progress = { s.progress }, modifier = Modifier.fillMaxWidth())
        if (s.status.isNotEmpty()) Text(s.status, style = small)
        s.notes.forEach { Text(it, style = small, color = muted) }
        if (s.devices.isEmpty()) SectionCard(if (s.running) "Идёт проверка" else if (s.finished == null) "Проверка ещё не запускалась" else "Проверять было нечего") {
            Text("Программа найдёт в вашей сети Telnet, базы и службы без пароля, стандартные строки SNMP, страницы входа без шифрования, а в снятых настройках роутеров — опасные параметры.", color = muted)
        } else {
            StatRow {
                StatCard("Опасно", "${s.count(2)}", Modifier.weight(1f), if (s.count(2) > 0) Red else Green)
                StatCard("Внимание", "${s.count(1)}", Modifier.weight(1f), if (s.count(1) > 0) Orange else Green)
            }
            StatRow {
                StatCard("К сведению", "${s.count(0)}", Modifier.weight(1f))
                StatCard("Устройств", "${s.devices.size}", Modifier.weight(1f))
            }
            if (!s.running) Text(s.verdict.first, style = MaterialTheme.typography.titleMedium, color = listOf(Green, Orange, Red)[s.verdict.second])
            s.diff?.let { x ->
                SectionCard("С прошлой проверки") {
                    Text(SecurityState.time(x.since), style = small, color = muted)
                    Text(x.summary)
                    x.fixed.forEach { f ->
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.Top) {
                            Icon(Icons.Filled.CheckCircle, "Исправлено", Modifier.size(20.dp), tint = Green)
                            Column { Text(f.title); Text("${f.name.ifEmpty { f.host }} · ${f.how}", style = small, color = muted) }
                        }
                    }
                }
            }
            s.sorted.forEach { d ->
                SectionCard(d.title) {
                    if (d.name.isNotEmpty()) Text(d.host, style = small, color = muted, fontFamily = Mono)
                    d.findings.forEach { f ->
                        HorizontalDivider()
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.Top) {
                            Icon(listOf(Icons.Filled.Info, Icons.Filled.Warning, Icons.Filled.Error)[f.level], SecurityState.LEVELS[f.level], Modifier.size(20.dp), tint = listOf(muted, Orange, Red)[f.level])
                            // Вес самого SelectionContainer строка не учитывает, и кнопке не остаётся места.
                            Box(Modifier.weight(1f)) { SelectionContainer {
                                Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                    if (s.isNew(d, f)) Text("новое", style = small, color = MaterialTheme.colorScheme.primary)
                                    Text(f.title, fontWeight = FontWeight.Medium)
                                    Text(f.detail, style = small, color = muted, fontFamily = Mono)
                                    Text(f.advice, style = MaterialTheme.typography.bodyMedium)
                                }
                            } }
                            IconButton({ reason = ""; hiding = d to f }, enabled = !s.running) { Icon(Icons.Filled.VisibilityOff, "Скрыть замечание", Modifier.size(20.dp), tint = muted) }
                        }
                    }
                }
            }
            if (!s.running && s.clean.isNotEmpty()) SectionCard("Без замечаний: ${s.clean.size}") { Text(s.clean.joinToString("\n") { it.full }, style = small, color = muted) }
            if (s.muted.isNotEmpty()) SectionCard("Скрытые замечания: ${s.muted.size}") {
                if (showMuted) s.muted.forEach { (d, i) ->
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) { Text(i.title); Text(d.title + if (i.reason.isEmpty()) "" else " · ${i.reason}", style = small, color = muted) }
                        TextButton({ s.restore(i) }) { Text("Вернуть") }
                    }
                }
                TextButton({ showMuted = !showMuted }) { Text(if (showMuted) "Свернуть" else "Показать") }
            }
        }
        Text("Проверяйте только свою сеть. Пароли не подбираются и настройки не меняются: программа лишь смотрит, какие службы отвечают, и пробует стандартные строки SNMP. Этот телефон не проверяется. Итог последней проверки хранится только на этом телефоне, чтобы показать, что изменилось.", style = small, color = muted)
    }
}
