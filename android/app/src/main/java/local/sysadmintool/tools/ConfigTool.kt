package local.sysadmintool.tools

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.net.Uri
import android.os.PersistableBundle
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.sysadmintool.core.ConfigDevice
import local.sysadmintool.core.ConfigKind
import local.sysadmintool.core.ConfigSearch
import local.sysadmintool.core.ConfigText
import local.sysadmintool.core.ConfigWatch
import local.sysadmintool.core.RTone
import local.sysadmintool.core.Report
import local.sysadmintool.core.SecurityRules
import local.sysadmintool.core.cell
import local.sysadmintool.core.rememberNotificationRequest
import local.sysadmintool.ui.ChoiceRow
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.HostField
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.SectionCard
import java.io.IOException
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

private class Hit(val device: ConfigDevice, val entry: ConfigSearch.Entry)
private const val MAX_HITS = 300

private fun time(ms: Long) = SimpleDateFormat("dd.MM.yyyy HH:mm", Locale.ROOT).format(Date(ms))

/** Копии конфигураций: список устройств, а по нажатию — версии и что изменилось. */
@Composable
fun ConfigScreen(w: ConfigWatch) {
    var open by rememberSaveable { mutableStateOf<String?>(null) }
    var editing by remember { mutableStateOf<ConfigDevice?>(null) }
    var removing by remember { mutableStateOf<ConfigDevice?>(null) }
    var query by rememberSaveable { mutableStateOf("") }
    var word by rememberSaveable { mutableStateOf(false) }
    /** Строка, которую открыли из поиска. */
    var line by rememberSaveable { mutableStateOf(0) }
    val ctx = LocalContext.current
    val hits by produceState<List<Hit>?>(null, query, word, w.versions.toMap()) {
        value = null
        if (query.isBlank()) return@produceState
        delay(250)
        val list = w.devices.mapNotNull { d -> w.versions[d.id]?.firstOrNull()?.let { d to it } }; val q = query
        value = withContext(Dispatchers.IO) {
            val rules = SecurityRules.get(ctx)
            list.flatMap { (d, v) -> val t = w.text(v); ConfigSearch.find(q, word, ConfigSearch.entries(ConfigSearch.kind(d.kind.id, t, rules), t)).map { Hit(d, it) } }
        }
    }
    val ask = rememberNotificationRequest { }
    val muted = MaterialTheme.colorScheme.onSurfaceVariant; val small = MaterialTheme.typography.bodySmall
    val shown = w.devices.firstOrNull { it.id == open }
    if (shown != null) {
        BackHandler { open = null }
        History(w, shown, line) { open = null }
    } else Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        if (w.versions.values.any { it.isNotEmpty() }) SectionCard("Поиск по всем настройкам") {
            OutlinedTextField(query, { query = it }, Modifier.fillMaxWidth(), label = { Text("Адрес, VLAN, пользователь…") }, singleLine = true,
                trailingIcon = if (query.isEmpty()) null else ({ IconButton({ query = "" }) { Icon(Icons.Filled.Close, "Очистить") } }))
            Row(Modifier.fillMaxWidth().clickable { word = !word }, verticalAlignment = Alignment.CenterVertically) { Checkbox(word, { word = it }); Text("Слово целиком: 192.168.1.1 не найдёт 192.168.1.10", style = small) }
            hits?.let { l ->
                Text(if (l.isEmpty()) "Ничего не найдено" else "Найдено строк: ${l.size}, устройств: ${l.distinctBy { it.device.id }.size}" + if (l.size > MAX_HITS) ", показаны первые $MAX_HITS" else "", style = small, color = muted)
                l.take(MAX_HITS).groupBy { it.device.id }.values.forEach { g ->
                    HorizontalDivider()
                    Text(g[0].device.title, style = MaterialTheme.typography.titleSmall)
                    g.forEach { h ->
                        Column(Modifier.fillMaxWidth().clickable { line = h.entry.n; open = h.device.id }.padding(vertical = 4.dp)) {
                            Text("строка ${h.entry.n}" + if (h.entry.section.isEmpty()) "" else " · ${h.entry.section}", style = small, color = muted, maxLines = 2, overflow = TextOverflow.Ellipsis)
                            Text(h.entry.text, fontFamily = Mono, fontSize = 12.sp, maxLines = 3, overflow = TextOverflow.Ellipsis)
                        }
                    }
                }
            }
        }
        SectionCard("Устройства") {
            if (w.devices.isEmpty()) Text("Добавьте роутер или коммутатор с включённым SSH: программа заберёт его настройки, сохранит версии и покажет, что изменилось. Лучше завести на нём отдельного пользователя только с правом чтения.", style = small, color = muted)
            w.devices.forEach { d -> DeviceRow(w, d, { line = 0; open = d.id }, { editing = d }, { removing = d }); HorizontalDivider() }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton({ editing = ConfigDevice() }) { Text("Добавить") }
                if (w.devices.isNotEmpty()) Button({ w.checkAll() }, enabled = w.busy.isEmpty()) { Text("Снять все") }
            }
            if (w.devices.isNotEmpty()) {
                ChoiceRow("Снимать", ConfigWatch.SCHEDULES.map { it to ConfigWatch.title(it) }, w.every) { w.changeEvery(it); if (it > 0) ask() }
                if (w.every > 0) Text("По расписанию — пока программа открыта или включён «Мониторинг» с работой в фоне; по мобильной сети — только через VPN.", style = small, color = muted)
            }
        }
        Text("Копии и пароли хранятся только в закрытой папке программы на этом телефоне и в «Резервную копию» не входят. При удалении программы они пропадут: важные копии сохраняйте в файл.", style = small, color = muted)
    }
    editing?.let { d -> Editor(w, d) { id -> editing = null; if (id != null) w.checkNow(id) } }
    removing?.let { d ->
        AlertDialog({ removing = null }, title = { Text("Удалить «${d.title}» и все копии его настроек?") }, text = { Text("Сохранённых версий: ${w.versions[d.id]?.size ?: 0}. Вернуть их будет нельзя.") },
            confirmButton = { TextButton({ w.remove(d); removing = null }) { Text("Удалить", color = MaterialTheme.colorScheme.error) } },
            dismissButton = { TextButton({ removing = null }) { Text("Отмена") } })
    }
}

@Composable
private fun DeviceRow(w: ConfigWatch, d: ConfigDevice, open: () -> Unit, edit: () -> Unit, remove: () -> Unit) {
    val muted = MaterialTheme.colorScheme.onSurfaceVariant; val small = MaterialTheme.typography.bodySmall; val l = w.versions[d.id].orEmpty()
    var menu by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().clickable(onClick = open), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Box(Modifier.size(9.dp).background(if (d.error != null) Orange else if (d.checked > 0) Green else muted, CircleShape))
        Column(Modifier.weight(1f)) {
            Text(d.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text((if (d.name.isNotEmpty()) "${d.host} · " else "") + d.kind.title, style = small, color = muted)
            when {
                d.id in w.busy -> Text("снимаю…", style = small, color = muted)
                d.error != null -> Text(d.error, style = small, color = Orange)
                d.checked > 0 -> Text("проверено ${time(d.checked)}", style = small, color = Green)
                else -> Text("ещё не снималось", style = small, color = muted)
            }
            if (l.isNotEmpty()) Text("версий: ${l.size}, последняя ${time(l[0].date)}", style = small, color = muted)
            if (d.error == ConfigWatch.KEY_CHANGED && d.id !in w.busy) {
                Text("Если устройство не меняли и не сбрасывали, за его адресом может быть чужое.", style = small, color = muted)
                TextButton({ w.trustNew(d.id) }) { Text("Доверять новому") }
            }
        }
        Box {
            IconButton({ menu = true }) { Icon(Icons.Filled.MoreVert, "Ещё") }
            DropdownMenu(menu, { menu = false }) {
                DropdownMenuItem({ Text("Снять сейчас") }, { menu = false; w.checkNow(d.id) }, enabled = d.id !in w.busy)
                DropdownMenuItem({ Text("Изменить") }, { menu = false; edit() })
                DropdownMenuItem({ Text("Удалить") }, { menu = false; remove() })
            }
        }
    }
}

@Composable
private fun History(w: ConfigWatch, d: ConfigDevice, line: Int, back: () -> Unit) {
    val ctx = LocalContext.current; val scope = rememberCoroutineScope()
    val list = w.versions[d.id].orEmpty()
    var picked by remember(d.id) { mutableStateOf<ConfigWatch.Version?>(null) }
    val v = picked?.takeIf { it in list } ?: list.firstOrNull()
    /** 0 — изменения, 1 — целиком, 2 — сравнение с другим устройством. */
    var mode by rememberSaveable { mutableStateOf(if (line > 0) 1 else 0) }
    val whole = mode == 1
    val partners = w.devices.filter { it.id != d.id && it.kind == d.kind && !w.versions[it.id].isNullOrEmpty() }
    var otherId by rememberSaveable { mutableStateOf<String?>(null) }
    val other = partners.firstOrNull { it.id == otherId }; val otherVersion = other?.let { w.versions[it.id]?.firstOrNull() }
    var others by remember { mutableStateOf(false) }
    var menu by remember { mutableStateOf(false) }
    var note by remember { mutableStateOf<String?>(null) }
    val old = v?.let { w.previous(d.id, it) }
    var compared by remember { mutableStateOf("") }
    val scroll = rememberLazyListState()
    val lines by produceState(emptyList<ConfigText.Line>(), v, old, mode, otherVersion) {
        value = withContext(Dispatchers.IO) {
            when {
                v == null -> emptyList()
                mode == 2 -> if (otherVersion == null) emptyList() else {
                    val a = w.text(v); val b = w.text(otherVersion); val k = ConfigSearch.kind(d.kind.id, a, SecurityRules.get(ctx))
                    val r = ConfigSearch.compare(ConfigSearch.entries(k, a), ConfigSearch.entries(k, b))
                    compared = if (r.lines.isEmpty()) "Настройки одинаковые" else "Одинаково: ${r.same} · − только здесь: ${r.onlyA} · + только у «${other.title}»: ${r.onlyB}"
                    r.lines
                }
                whole -> w.text(v).removeSuffix("\n").split('\n').map { ConfigText.Line(ConfigText.Kind.SAME, it) }
                old != null -> ConfigText.hunks(ConfigText.diff(ConfigText.lines(w.text(old)), ConfigText.lines(w.text(v))))
                else -> emptyList()
            }
        }
    }
    LaunchedEffect(lines, line) { if (line > 0 && whole && v == list.firstOrNull() && line <= lines.size) scroll.scrollToItem(maxOf(0, line - 4)) }
    val save = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("text/plain")) { uri ->
        if (uri != null && v != null) scope.launch {
            note = withContext(Dispatchers.IO) { try { ctx.contentResolver.openOutputStream(uri, "wt")!!.use { it.write(w.text(v).toByteArray()) }; "Сохранено" } catch (e: IOException) { "Не удалось сохранить: ${e.message}" } }
        }
    }
    Column(Modifier.fillMaxSize().padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            IconButton(back) { Icon(Icons.AutoMirrored.Filled.ArrowBack, if (line > 0) "К результатам" else "К списку устройств") }
            Text(d.title, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (v == null) { Text("Копий пока нет", color = MaterialTheme.colorScheme.onSurfaceVariant); return@Column }
        Box {
            OutlinedButton({ menu = true }) { Text("Версия от ${time(v.date)}") }
            DropdownMenu(menu, { menu = false }) { list.forEach { x -> DropdownMenuItem({ Text(time(x.date)) }, { picked = x; menu = false; note = null }) } }
        }
        ChoiceRow("", listOf(0 to "Изменения", 1 to "Целиком", 2 to "С другим"), mode) { mode = it; note = null }
        if (mode == 2 && partners.isNotEmpty()) Box {
            OutlinedButton({ others = true }) { Text(other?.title ?: "Выберите устройство") }
            DropdownMenu(others, { others = false }) { partners.forEach { p -> DropdownMenuItem({ Text(p.title) }, { otherId = p.id; others = false }) } }
        }
        val (add, del) = ConfigText.counts(lines)
        Text(note ?: if (mode == 2) (if (partners.isEmpty()) "Нужно второе устройство того же типа со снятой копией" else if (other == null) "" else compared) else if (whole) "Строк: ${lines.size}" else if (old == null) "Первая копия, сравнивать не с чем" else "Добавлено: $add, убрано: $del", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        LazyColumn(Modifier.weight(1f).fillMaxWidth().background(MaterialTheme.colorScheme.surfaceContainer, MaterialTheme.shapes.small).horizontalScroll(rememberScrollState()).padding(8.dp), scroll) {
            itemsIndexed(lines) { i, l ->
                Text(when (l.kind) { ConfigText.Kind.ADD -> "+ "; ConfigText.Kind.DEL -> "− "; ConfigText.Kind.GAP -> ""; else -> "  " } + l.text, fontFamily = Mono, fontSize = 12.sp, softWrap = false,
                    modifier = if (whole && i + 1 == line && v == list.firstOrNull()) Modifier.background(MaterialTheme.colorScheme.primaryContainer) else Modifier,
                    color = when (l.kind) { ConfigText.Kind.ADD -> Green; ConfigText.Kind.DEL -> Red; ConfigText.Kind.GAP -> MaterialTheme.colorScheme.onSurfaceVariant; else -> MaterialTheme.colorScheme.onSurface })
            }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton({ copy(ctx, w.text(v)); note = "Скопировано" }) { Text("Скопировать") }
            OutlinedButton({ save.launch("${d.title.replace('/', '-')} ${v.file.name}") }) { Text("Сохранить") }
        }
    }
}

/** В настройках бывают пароли: Android не должен показывать их во всплывающем окошке буфера. */
private fun copy(ctx: Context, text: String) {
    val clip = ClipData.newPlainText("Настройки", text)
    clip.description.extras = PersistableBundle().apply { putBoolean(if (android.os.Build.VERSION.SDK_INT >= 33) ClipDescription.EXTRA_IS_SENSITIVE else "android.content.extra.IS_SENSITIVE", true) }
    try { ctx.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip) } catch (_: RuntimeException) {}   // слишком большой текст
}

@Composable
private fun Editor(w: ConfigWatch, device: ConfigDevice, close: (String?) -> Unit) {
    val ctx = LocalContext.current
    var d by remember { mutableStateOf(device) }
    var port by remember { mutableStateOf("${device.port}") }
    var byKey by remember { mutableStateOf(device.key.isNotEmpty()) }
    var kinds by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri: Uri? ->
        if (uri != null) {
            val text = try { ctx.contentResolver.openInputStream(uri)?.use { s -> val b = ByteArray(65_536); var n = 0; while (n < b.size) { val r = s.read(b, n, b.size - n); if (r < 0) break; n += r }; String(b, 0, n) } } catch (_: IOException) { null }
            if (text != null && "PRIVATE KEY" in text) { d = d.copy(key = text); error = null } else error = "Это не закрытый ключ SSH"
        }
    }
    fun ok() {
        if (byKey && d.key.isEmpty()) { error = "Выберите файл ключа"; return }
        val x = d.copy(port = port.toIntOrNull() ?: 0, key = if (byKey) d.key else "")
        error = w.save(x); if (error == null) close(x.id)
    }
    AlertDialog({ close(null) }, title = { Text(if (device.host.isEmpty()) "Новое устройство" else device.title) }, text = {
        Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedTextField(d.name, { d = d.copy(name = it) }, Modifier.fillMaxWidth(), label = { Text("Название, необязательно") }, singleLine = true)
            HostField(d.host, { d = d.copy(host = it) }, "Адрес", Modifier.fillMaxWidth()) { ok() }
            OutlinedTextField(port, { port = it.filter(Char::isDigit).take(5) }, Modifier.fillMaxWidth(), label = { Text("Порт SSH") }, singleLine = true, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number))
            Box {
                OutlinedButton({ kinds = true }, Modifier.fillMaxWidth()) { Text("Тип: ${d.kind.title}") }
                DropdownMenu(kinds, { kinds = false }) { ConfigKind.entries.forEach { k -> DropdownMenuItem({ Text(k.title) }, { d = d.copy(kind = k); kinds = false }) } }
            }
            if (d.kind == ConfigKind.CUSTOM) HostField(d.command, { d = d.copy(command = it) }, "Команда, которая выводит настройки", Modifier.fillMaxWidth()) { ok() }
            else Text(d.kind.command, fontFamily = Mono, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            HostField(d.user, { d = d.copy(user = it) }, "Пользователь", Modifier.fillMaxWidth()) { ok() }
            ChoiceRow("Вход", listOf(false to "по паролю", true to "по ключу"), byKey) { byKey = it }
            if (byKey) OutlinedButton({ pick.launch(arrayOf("*/*")) }, Modifier.fillMaxWidth()) { Text(if (d.key.isEmpty()) "Выбрать файл ключа" else "Ключ выбран, заменить") }
            OutlinedTextField(d.password, { d = d.copy(password = it) }, Modifier.fillMaxWidth(), label = { Text(if (byKey) "Пароль ключа, если есть" else "Пароль") }, singleLine = true,
                visualTransformation = PasswordVisualTransformation(), keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password))
            Text("Программа только читает настройки. Заведите на устройстве отдельного пользователя с правом чтения: тогда сохранённый пароль не даст ничего изменить.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        }
    }, confirmButton = { TextButton({ ok() }) { Text("Сохранить и снять") } }, dismissButton = { TextButton({ close(null) }) { Text("Отмена") } })
}

fun ConfigWatch.report(): Report {
    if (devices.isEmpty()) return Report.EMPTY
    val r = Report("Устройств: ${devices.size}")
    r.table(listOf("Устройство", "Адрес", "Тип", "Последнее изменение", ">Версий", "Состояние"), devices.map { d ->
        val l = versions[d.id].orEmpty()
        listOf(cell(d.title), cell(d.host, mono = true), cell(d.kind.title), cell(l.firstOrNull()?.let { time(it.date) } ?: "—"), cell("${l.size}"),
            if (d.error != null) cell(d.error, RTone.WARN) else if (d.checked > 0) cell("проверено ${time(d.checked)}", RTone.GOOD) else cell("не снималось", RTone.MUTED))
    })
    return r
}
