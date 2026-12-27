package local.sysadmintool.tools

import android.content.Context
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.sysadmintool.core.LanAgent
import local.sysadmintool.core.LanAgents
import local.sysadmintool.core.LanPeer
import local.sysadmintool.core.LanPhase
import local.sysadmintool.core.LanResult
import local.sysadmintool.core.LanSpeed
import local.sysadmintool.core.LanSpeedClient
import local.sysadmintool.core.LanSpeedException
import local.sysadmintool.core.LanSpeedServer
import local.sysadmintool.core.Prefs
import local.sysadmintool.core.RChart
import local.sysadmintool.core.RMetric
import local.sysadmintool.core.RSeries
import local.sysadmintool.core.RTone
import local.sysadmintool.core.Report
import local.sysadmintool.core.cell
import local.sysadmintool.core.fmt
import local.sysadmintool.core.latencyTone
import local.sysadmintool.core.msText
import local.sysadmintool.ui.ChoiceRow
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.HostField
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.RunButton
import local.sysadmintool.ui.SectionCard
import local.sysadmintool.ui.StatCard
import local.sysadmintool.ui.StatRow
import java.util.concurrent.CancellationException

class LanSpeedState(private val ctx: Context, private val scope: CoroutineScope) {
    private val prefs = Prefs(ctx)
    val agents = LanAgents.get(ctx).also { it.start() }
    var host by mutableStateOf(prefs.string("lanspeed.host").orEmpty())
    var code by mutableStateOf(prefs.string("lanspeed.code").orEmpty()); private set
    fun changeCode(v: String) { code = v; prefs.setString("lanspeed.code", v) }
    var seconds by mutableStateOf(10)
    var running by mutableStateOf(false); private set
    var searching by mutableStateOf(false); private set
    var peers by mutableStateOf<List<LanPeer>>(emptyList()); private set
    var status by mutableStateOf(""); private set
    var failed by mutableStateOf(false); private set
    var result by mutableStateOf<LanResult?>(null); private set
    // Приём не запоминается: после перезапуска программы он выключен.
    var receiving by mutableStateOf(false); private set
    var receiveText by mutableStateOf(""); private set
    var receiveFailed by mutableStateOf(false); private set
    private var target = ""
    private var client: LanSpeedClient? = null
    private var server: LanSpeedServer? = null
    private var watch: Job? = null

    fun search() {
        if (searching || running) return
        searching = true; failed = false; status = "Ищу устройства с включённым приёмом…"
        scope.launch {
            val p = withContext(Dispatchers.IO) { try { LanSpeed.discover() } catch (_: java.io.IOException) { emptyList() } }
            searching = false; peers = p
            if (running) return@launch
            status = if (p.isEmpty()) "Никого не нашёл. Включите приём на втором устройстве или введите его адрес вручную" else "Выберите устройство и начните замер"
            if (p.size == 1) choose(p[0])
        }
    }

    fun choose(p: LanPeer) {
        host = if (p.port == LanSpeed.PORT) p.ip else "${p.ip}:${p.port}"
        agents.find(host)?.let { changeCode(it.code) }
    }

    /** Новый агент: берём то, что уже введено для замера. */
    fun draft(): LanAgent {
        val h = host.trim()
        if (h.isEmpty() || agents.find(h) != null) return LanAgent(code = code)
        val name = if (target == h) result?.name else peers.firstOrNull { it.ip == h || "${it.ip}:${it.port}" == h }?.name
        return LanAgent(name = name.orEmpty(), host = h, code = code)
    }

    fun start() {
        if (running) return
        if (agents.busy) { failed = true; status = "Идёт замер агентов, подождите"; return }
        val a = LanAgents.split(host) ?: run { failed = true; status = "Найдите устройство или введите его адрес"; return }
        target = host.trim(); prefs.setString("lanspeed.host", target)
        val ms = seconds * 1000; val key = code
        agents.manual = true; running = true; failed = false; result = LanResult(); status = "Подключаюсь к $target…"
        scope.launch {
            val c = withContext(Dispatchers.IO) { LanSpeedClient(ctx, key) }
            client = c
            if (!running) return@launch
            try {
                val r = withContext(Dispatchers.IO) { c.run(a.first, a.second, ms) { r -> scope.launch { if (client === c) show(r) } } }
                client = null; result = r; status = "Готово: ${r.title}"
            } catch (_: CancellationException) { status = "Остановлено"
            } catch (e: LanSpeedException) { failed = true; status = e.message ?: ""
            } catch (_: java.io.IOException) { failed = true; status = "Соединение прервалось" }
            client = null; running = false; agents.manual = false
        }
    }

    private fun show(r: LanResult) {
        result = r
        status = r.title + " · " + when (r.phase) { LanPhase.PING -> "измеряю задержку"; LanPhase.DOWN -> "измеряю приём"; else -> "измеряю передачу" }
    }

    fun stop() { val c = client ?: return; scope.launch(Dispatchers.IO) { c.cancel() } }

    fun receive(on: Boolean) {
        watch?.cancel(); server?.let { s -> Thread { s.stop() }.start() }; server = null
        receiving = false; receiveText = ""; receiveFailed = false
        if (!on) return
        receiving = true
        watch = scope.launch {
            val s = LanSpeedServer(ctx)
            try { withContext(Dispatchers.IO) { s.start() } } catch (e: LanSpeedException) { receiving = false; receiveFailed = true; receiveText = e.message ?: ""; return@launch }
            server = s
            var own = ""; var n = 0
            while (true) {
                if (n++ % 10 == 0) own = withContext(Dispatchers.IO) { LanSpeed.ownAddresses().take(3).joinToString(", ") }
                val st = s.snapshot()
                receiveText = if (st.peer.isNotEmpty()) "Идёт замер с «${st.peer}» (${st.ip})" + (st.rate?.let { ": ${SpeedTestState.fmtSpeed(it)} Мбит/с" } ?: "")
                else if (LanSpeed.now() - st.lastUsed > 1_800_000) { receive(false); receiveText = "Приём выключен: полчаса не было замеров"; return@launch }
                else if (own.isEmpty()) "Жду. Адрес в локальной сети не найден"
                else "Жду. Адрес этого устройства: $own" + if (st.tests > 0) " · замеров: ${st.tests}" else ""
                delay(500)
            }
        }
    }

    /** Программа закрывается. */
    fun close() { agents.manual = false; client?.let { c -> Thread { c.cancel() }.start() }; receive(false) }

    fun report(): Report {
        val x = result
        if (x?.down == null) return if (agents.agents.isEmpty()) Report.EMPTY else Report("Скорость до агентов").also { agentsTable(it) }
        val r = Report("Этот телефон ↔ ${x.title}, $target")
        r.metrics(RMetric("Приём", "${SpeedTestState.fmtSpeed(x.down)} Мбит/с", RTone.ACCENT, "оттуда сюда"), RMetric("Передача", "${SpeedTestState.fmtSpeed(x.up)} Мбит/с", RTone.ACCENT, "отсюда туда"),
            RMetric("Задержка", msText(x.ping), latencyTone(x.ping), "джиттер ${msText(x.jitter)}"), RMetric("Под нагрузкой", msText(x.loaded), latencyTone(x.loaded)),
            RMetric("Передано", "${(x.bytes / 1e6).fmt(0)} МБ"))
        r.notes(LanSpeed.notes(x))
        val n = maxOf(x.downSeries.size, x.upSeries.size)
        if (n > 1) r.chart(RChart("Скорость во время замера", "Мбит/с", listOf(
            RSeries("Приём", x.downSeries + List(n - x.downSeries.size) { null }, RTone.ACCENT),
            RSeries("Передача", x.upSeries + List(n - x.upSeries.size) { null }, RTone.GOOD))))
        if (agents.agents.isNotEmpty()) { r.heading("Агенты"); agentsTable(r) }
        return r
    }

    private fun agentsTable(r: Report) {
        fun f(v: Double?) = v?.let { SpeedTestState.fmtSpeed(it) } ?: "—"
        r.table(listOf("Компьютер", "Адрес", ">Приём, Мбит/с", ">Передача, Мбит/с", ">Обычно", "Последний замер"), agents.agents.map { a ->
            val p = agents.last(a); val b = LanAgents.usual(agents.history[a.id].orEmpty(), a.baseFrom); val tone = if (p?.low == true) RTone.WARN else RTone.PLAIN
            listOf(cell(a.title), cell(a.host, mono = true), cell(f(p?.down), tone), cell(f(p?.up), tone), cell(b?.let { "${f(it.first)} / ${f(it.second)}" } ?: "—"),
                if (p == null) cell("нет", RTone.MUTED) else if (p.error != null) cell(p.error, RTone.BAD) else cell(lanTime(p.time) + if (p.low) ", ниже обычной" else "", tone))
        })
    }
}

@Composable
fun LanSpeedScreen(s: LanSpeedState) {
    val view = LocalView.current
    // С погасшим экраном телефон усыпляет Wi-Fi, и замер обрывается.
    val awake = s.receiving || s.running || s.agents.busy
    DisposableEffect(awake) { view.keepScreenOn = awake; onDispose { view.keepScreenOn = false } }
    val muted = MaterialTheme.colorScheme.onSurfaceVariant; val small = MaterialTheme.typography.bodySmall
    val r = s.result
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        SectionCard {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Принимать замеры на этом устройстве", Modifier.weight(1f))
                Switch(s.receiving, { s.receive(it) })
            }
            if (s.receiveText.isNotEmpty()) Text(s.receiveText, style = small, color = if (s.receiveFailed) MaterialTheme.colorScheme.error else muted)
        }
        LanAgentsCard(s)
        HostField(s.host, { s.host = it }, "Адрес второго устройства", Modifier.fillMaxWidth()) { s.start() }
        HostField(s.code, { s.changeCode(it) }, "Код агента (если он установлен)", Modifier.fillMaxWidth()) { s.start() }
        ChoiceRow("Длительность", listOf(5, 10, 20).map { it to "$it с" }, s.seconds) { s.seconds = it }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            RunButton(s.running, { s.start() }, { s.stop() }, "Начать замер")
            OutlinedButton({ s.search() }, enabled = !s.searching && !s.running) { Text("Найти") }
        }
        if (s.status.isNotEmpty()) Text(s.status, style = small, color = if (s.failed) MaterialTheme.colorScheme.error else muted)
        s.peers.take(8).forEach { p ->
            OutlinedButton({ s.choose(p) }, Modifier.fillMaxWidth(), enabled = !s.running) { Text("${p.name} · ${p.ip}" + if (p.system.endsWith("агент")) " · агент" else "", maxLines = 1, overflow = TextOverflow.Ellipsis) }
        }
        StatRow {
            Big("Приём", if (s.running && r?.phase == LanPhase.DOWN) r.live else r?.down, DownColor, Modifier.weight(1f))
            Big("Передача", if (s.running && r?.phase == LanPhase.UP) r.live else r?.up, UpColor, Modifier.weight(1f))
        }
        StatRow {
            StatCard("Задержка", msText(r?.ping), Modifier.weight(1f))
            StatCard("Джиттер", msText(r?.jitter), Modifier.weight(1f))
        }
        StatRow {
            StatCard("Под нагрузкой", msText(r?.loaded), Modifier.weight(1f))
            StatCard("Передано", r?.let { "${(it.bytes / 1e6).fmt(0)} МБ" } ?: "—", Modifier.weight(1f))
        }
        if (r?.phase == LanPhase.DONE) LanSpeed.notes(r).forEach { (t, text) ->
            Text(text, style = MaterialTheme.typography.bodyMedium, color = when (t) { RTone.GOOD -> Green; RTone.WARN -> Orange; RTone.BAD -> Red; else -> Color.Unspecified })
        }
        SectionCard("Скорость во время замера, Мбит/с") {
            SpeedChart(r?.downSeries ?: emptyList(), r?.upSeries ?: emptyList(), Modifier.fillMaxWidth().height(140.dp))
            Row {
                Text("● приём  ", color = DownColor, style = MaterialTheme.typography.labelSmall)
                Text("● передача", color = UpColor, style = MaterialTheme.typography.labelSmall)
            }
        }
        Text("Откройте этот инструмент на обоих устройствах (macOS, Windows или Android) и на одном включите приём, а на другом нажмите «Найти». На компьютер, где программа не нужна, можно поставить агента: он ждёт замеров всегда и пускает по коду. Приём доступен только из локальной сети, полученные данные сразу выбрасываются. Не сворачивайте программу во время замера. Порт ${LanSpeed.PORT}, TCP и UDP.",
            style = small, color = muted)
    }
}
