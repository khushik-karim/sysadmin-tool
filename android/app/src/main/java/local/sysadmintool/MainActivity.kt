package local.sysadmintool

import android.app.Application
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.ArrowForward
import androidx.compose.material.icons.filled.Calculate
import androidx.compose.material.icons.filled.Cast
import androidx.compose.material.icons.filled.Speed
import androidx.compose.material.icons.filled.EventAvailable
import androidx.compose.material.icons.filled.NotificationsActive
import androidx.compose.material.icons.filled.Block
import androidx.compose.material.icons.filled.Public
import androidx.compose.material.icons.filled.SwapHoriz
import androidx.compose.material.icons.filled.Devices
import androidx.compose.material.icons.filled.MarkEmailRead
import androidx.compose.material.icons.filled.Timeline
import androidx.compose.material.icons.filled.Hub
import androidx.compose.material.icons.filled.Language
import androidx.compose.material.icons.filled.MonitorHeart
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.PowerSettingsNew
import androidx.compose.material.icons.filled.Route
import androidx.compose.material.icons.filled.Security
import androidx.compose.material.icons.filled.SettingsEthernet
import androidx.compose.material.icons.filled.Wifi
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext
import local.sysadmintool.core.ReportExport
import local.sysadmintool.core.report
import local.sysadmintool.tools.report
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.launch
import androidx.lifecycle.viewmodel.compose.viewModel
import local.sysadmintool.tools.DnsScreen
import local.sysadmintool.tools.DiscoveryScreen
import local.sysadmintool.tools.DiscoveryState
import local.sysadmintool.tools.SpeedTestScreen
import local.sysadmintool.tools.SpeedTestState
import local.sysadmintool.tools.CertsScreen
import local.sysadmintool.tools.CertsState
import local.sysadmintool.tools.MonitorScreen
import local.sysadmintool.tools.MonitorState
import local.sysadmintool.tools.DnsblScreen
import local.sysadmintool.tools.DnsblState
import local.sysadmintool.tools.PropagationScreen
import local.sysadmintool.tools.PropagationState
import local.sysadmintool.tools.ConvertersScreen
import local.sysadmintool.tools.ConvertersState
import local.sysadmintool.tools.DnsState
import local.sysadmintool.tools.HttpScreen
import local.sysadmintool.tools.HttpState
import local.sysadmintool.tools.IpCalcScreen
import local.sysadmintool.tools.IpCalcState
import local.sysadmintool.tools.LanScreen
import local.sysadmintool.tools.LanState
import local.sysadmintool.tools.MailScreen
import local.sysadmintool.tools.MailState
import local.sysadmintool.tools.MtrScreen
import local.sysadmintool.tools.MtrState
import local.sysadmintool.tools.OverviewScreen
import local.sysadmintool.tools.OverviewState
import local.sysadmintool.tools.PingScreen
import local.sysadmintool.tools.PingState
import local.sysadmintool.tools.PortScanScreen
import local.sysadmintool.tools.PortScanState
import local.sysadmintool.tools.TraceScreen
import local.sysadmintool.tools.TraceState
import local.sysadmintool.tools.WhoisScreen
import local.sysadmintool.tools.WhoisState
import local.sysadmintool.tools.WifiScreen
import local.sysadmintool.tools.WifiState
import local.sysadmintool.tools.WolScreen
import local.sysadmintool.tools.WolState

enum class Tool(val title: String, val subtitle: String, val icon: ImageVector, val section: String) {
    OVERVIEW("Обзор сети", "Интерфейсы, шлюз, DNS, внешний IP", Icons.Filled.Hub, "Сеть"),
    WIFI("Wi-Fi анализатор", "Сигнал, сети вокруг, загрузка каналов", Icons.Filled.Wifi, "Сеть"),
    LAN("Сканер LAN", "Устройства в локальной сети", Icons.Filled.Devices, "Сеть"),
    DISCOVERY("Сервисы в сети", "Принтеры, Chromecast, AirPlay, NAS: Bonjour и UPnP", Icons.Filled.Cast, "Сеть"),
    PING("Ping", "Задержка, потери, джиттер", Icons.Filled.MonitorHeart, "Диагностика"),
    TRACE("Traceroute", "Маршрут до узла по хопам", Icons.Filled.Route, "Диагностика"),
    MTR("MTR", "Потери и задержка на каждом участке маршрута", Icons.Filled.Timeline, "Диагностика"),
    SPEEDTEST("Тест скорости", "Скачивание, отдача и задержка через Cloudflare", Icons.Filled.Speed, "Диагностика"),
    MONITOR("Мониторинг", "Доступность узлов по расписанию с уведомлениями", Icons.Filled.NotificationsActive, "Диагностика"),
    PORTS("Сканер портов", "TCP connect-сканирование", Icons.Filled.SettingsEthernet, "Диагностика"),
    DNS("DNS Lookup", "Записи DNS и сравнение резолверов", Icons.Filled.Language, "DNS и веб"),
    WHOIS("Whois", "Данные о домене, IP или AS", Icons.Filled.Person, "DNS и веб"),
    PROPAGATION("Распространение DNS", "Запись у 21 DNS-сервера в разных странах", Icons.Filled.Public, "DNS и веб"),
    HTTP("HTTP / SSL", "Ответ, заголовки, тайминги, сертификаты", Icons.Filled.Security, "DNS и веб"),
    CERTS("Сроки сертификатов", "Окончание SSL-сертификатов, предупреждения", Icons.Filled.EventAvailable, "DNS и веб"),
    MAIL("Проверка почты", "MX, SPF, DKIM, DMARC домена", Icons.Filled.MarkEmailRead, "DNS и веб"),
    DNSBL("Спам-списки", "Почтовый сервер или домен в чёрных списках", Icons.Filled.Block, "DNS и веб"),
    IPCALC("IP калькулятор", "Подсети IPv4 / IPv6", Icons.Filled.Calculate, "Утилиты"),
    WOL("Wake-on-LAN", "Включение компьютеров по сети", Icons.Filled.PowerSettingsNew, "Утилиты"),
    CONVERTERS("Конвертеры", "Base64, хэши, JWT, время, пароли, UUID", Icons.Filled.SwapHoriz, "Утилиты"),
}

/** Состояния инструментов живут в ViewModel: ping и сканы не прерываются при навигации и повороте. */
class AppViewModel(app: Application) : AndroidViewModel(app) {
    val overview = OverviewState(app, viewModelScope)
    val wifi = WifiState(app, viewModelScope)
    val lan = LanState(app, viewModelScope)
    val ping = PingState(viewModelScope)
    val trace = TraceState(viewModelScope)
    val mtr = MtrState(viewModelScope)
    val ports = PortScanState(viewModelScope)
    val dns = DnsState(app, viewModelScope)
    val whois = WhoisState(viewModelScope)
    val http = HttpState(viewModelScope)
    val mail = MailState(app, viewModelScope)
    val ipcalc = IpCalcState()
    val wol = WolState(app)
    val discovery = DiscoveryState(app, viewModelScope)
    val speedtest = SpeedTestState(viewModelScope)
    val certs = CertsState(app, viewModelScope)
    val monitor = MonitorState(app, viewModelScope)
    val dnsbl = DnsblState(app, viewModelScope)
    val propagation = PropagationState(viewModelScope)
    val converters = ConvertersState(app, viewModelScope)

    init {
        // База производителей по MAC (~40 тыс. записей) загружается в фоне.
        viewModelScope.launch(kotlinx.coroutines.Dispatchers.IO) { local.sysadmintool.core.Oui.load(app) }
    }

    override fun onCleared() {
        ping.stop()
        mtr.stop()
        // мониторинг остановится вместе с viewModelScope; флаг «включён» сохраняется для следующего запуска
        wifi.stopMonitoring()
    }
}

private val AppColors = darkColorScheme(
    primary = Color(0xFF4DA3FF),
    onPrimary = Color(0xFF00213F),
    primaryContainer = Color(0xFF0D4A85),
    secondary = Color(0xFF8AB4F8),
    background = Color(0xFF101418),
    surface = Color(0xFF101418),
    surfaceContainer = Color(0xFF1B2026),
    surfaceContainerHigh = Color(0xFF242A31),
)

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            MaterialTheme(colorScheme = AppColors) { App() }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun App(vm: AppViewModel = viewModel()) {
    var current by rememberSaveable { mutableStateOf<String?>(null) }
    val tool = current?.let { Tool.valueOf(it) }
    BackHandler(enabled = tool != null) { current = null }

    // Действия из меню устройства: подставить адрес в инструмент и открыть его.
    val req = local.sysadmintool.core.ToolRouter.request
    LaunchedEffect(req) {
        val r = req ?: return@LaunchedEffect
        local.sysadmintool.core.ToolRouter.request = null
        when (r.action) {
            local.sysadmintool.core.ToolRouter.Action.PING -> {
                vm.ping.stop(); vm.ping.host = r.host; vm.ping.start(); current = Tool.PING.name
            }
            local.sysadmintool.core.ToolRouter.Action.MTR -> {
                vm.mtr.stop(); vm.mtr.host = r.host; vm.mtr.start(); current = Tool.MTR.name
            }
            local.sysadmintool.core.ToolRouter.Action.PORTSCAN -> {
                if (vm.ports.running) vm.ports.stop()
                vm.ports.host = r.host
                if (r.port > 0) { vm.ports.mode = local.sysadmintool.tools.PortScanState.Mode.LIST; vm.ports.list = r.port.toString() }
                vm.ports.start(); current = Tool.PORTS.name
            }
            local.sysadmintool.core.ToolRouter.Action.WAKE -> {
                vm.wol.mac = r.mac
                if (r.name.isNotEmpty()) vm.wol.name = r.name
                current = Tool.WOL.name
                vm.wol.send(vm.wol.current())
            }
            local.sysadmintool.core.ToolRouter.Action.MONITOR -> {
                vm.monitor.newKind = local.sysadmintool.tools.MonTarget.Kind.PING
                vm.monitor.newAddress = r.host
                vm.monitor.add(); current = Tool.MONITOR.name
            }
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(tool?.title ?: "SysAdmin Tool", fontWeight = FontWeight.SemiBold) },
                navigationIcon = {
                    if (tool != null) IconButton(onClick = { current = null }) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, "Назад")
                    }
                },
                actions = { tool?.let { t -> reportFor(vm, t)?.let { ExportAction(t.title, it) } } },
            )
        },
    ) { padding ->
        Box(Modifier.padding(padding).fillMaxSize()) {
            when (tool) {
                null -> Home { current = it.name }
                Tool.OVERVIEW -> OverviewScreen(vm.overview)
                Tool.WIFI -> WifiScreen(vm.wifi)
                Tool.LAN -> LanScreen(vm.lan)
                Tool.PING -> PingScreen(vm.ping)
                Tool.TRACE -> TraceScreen(vm.trace)
                Tool.MTR -> MtrScreen(vm.mtr)
                Tool.PORTS -> PortScanScreen(vm.ports)
                Tool.DNS -> DnsScreen(vm.dns)
                Tool.WHOIS -> WhoisScreen(vm.whois)
                Tool.HTTP -> HttpScreen(vm.http)
                Tool.MAIL -> MailScreen(vm.mail)
                Tool.IPCALC -> IpCalcScreen(vm.ipcalc)
                Tool.WOL -> WolScreen(vm.wol)
                Tool.DISCOVERY -> DiscoveryScreen(vm.discovery)
                Tool.SPEEDTEST -> SpeedTestScreen(vm.speedtest)
                Tool.CERTS -> CertsScreen(vm.certs)
                Tool.MONITOR -> MonitorScreen(vm.monitor)
                Tool.DNSBL -> DnsblScreen(vm.dnsbl)
                Tool.PROPAGATION -> PropagationScreen(vm.propagation)
                Tool.CONVERTERS -> ConvertersScreen(vm.converters)
            }
        }
    }
}

@Composable
private fun Home(open: (Tool) -> Unit) {
    val sections = Tool.entries.groupBy { it.section }
    LazyColumn(
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        sections.forEach { (section, tools) ->
            item {
                Text(
                    section, style = MaterialTheme.typography.labelLarge,
                    color = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.padding(top = 8.dp, start = 4.dp),
                )
            }
            items(tools) { t -> ToolRow(t) { open(t) } }
        }
    }
}

@Composable
private fun ToolRow(t: Tool, onClick: () -> Unit) {
    Card(
        modifier = Modifier.fillMaxWidth().clickable(onClick = onClick),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainer),
        shape = RoundedCornerShape(14.dp),
    ) {
        Row(Modifier.padding(14.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(
                Modifier.size(40.dp).padding(0.dp),
                contentAlignment = Alignment.Center,
            ) {
                Card(
                    colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.primaryContainer),
                    shape = RoundedCornerShape(10.dp),
                ) {
                    Icon(t.icon, null, tint = Color.White, modifier = Modifier.padding(8.dp).size(24.dp))
                }
            }
            Column(Modifier.weight(1f).padding(start = 14.dp)) {
                Text(t.title, style = MaterialTheme.typography.titleMedium)
                Text(t.subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Icon(Icons.AutoMirrored.Filled.ArrowForward, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

/** Текстовый отчёт инструмента для экспорта; null — у инструмента нет отчёта. */
private fun reportFor(vm: AppViewModel, t: Tool): (() -> String)? = when (t) {
    Tool.OVERVIEW -> { { vm.overview.report() } }
    Tool.WIFI -> { { vm.wifi.report() } }
    Tool.LAN -> { { vm.lan.report() } }
    Tool.DISCOVERY -> { { vm.discovery.report() } }
    Tool.PING -> { { vm.ping.report() } }
    Tool.TRACE -> { { vm.trace.report() } }
    Tool.MTR -> { { vm.mtr.report() } }
    Tool.SPEEDTEST -> { { vm.speedtest.report() } }
    Tool.MONITOR -> { { vm.monitor.report() } }
    Tool.PORTS -> { { vm.ports.report() } }
    Tool.DNS -> { { vm.dns.report() } }
    Tool.WHOIS -> { { vm.whois.report() } }
    Tool.PROPAGATION -> { { vm.propagation.report() } }
    Tool.HTTP -> { { vm.http.report() } }
    Tool.CERTS -> { { vm.certs.report() } }
    Tool.MAIL -> { { vm.mail.report() } }
    Tool.DNSBL -> { { vm.dnsbl.report() } }
    Tool.IPCALC -> { { vm.ipcalc.report() } }
    Tool.WOL -> { { vm.wol.report() } }
    Tool.CONVERTERS -> null
}

/** Кнопка «Экспорт»: поделиться отчётом или сохранить его как TXT / PDF. */
@Composable
private fun ExportAction(title: String, report: () -> String) {
    val ctx = LocalContext.current
    var menu by remember { mutableStateOf(false) }
    var pending by remember { mutableStateOf("") }
    val saveTxt = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("text/plain")) { uri ->
        if (uri != null) ReportExport.writeText(ctx, uri, pending)
    }
    val savePdf = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/pdf")) { uri ->
        if (uri != null) ReportExport.writePdf(ctx, uri, pending)
    }
    fun doc(): String? {
        val body = report()
        if (body.isBlank()) {
            Toast.makeText(ctx, "Отчёт появится после запуска проверки", Toast.LENGTH_SHORT).show()
            return null
        }
        return ReportExport.document(title, body)
    }
    Box {
        IconButton(onClick = { menu = true }) { Icon(Icons.Filled.Share, "Экспорт отчёта") }
        DropdownMenu(menu, { menu = false }) {
            DropdownMenuItem(text = { Text("Поделиться…") }, onClick = {
                menu = false; doc()?.let { ReportExport.share(ctx, title, it) }
            })
            DropdownMenuItem(text = { Text("Сохранить как текст…") }, onClick = {
                menu = false; doc()?.let { pending = it; saveTxt.launch(ReportExport.fileName(title, "txt")) }
            })
            DropdownMenuItem(text = { Text("Сохранить как PDF…") }, onClick = {
                menu = false; doc()?.let { pending = it; savePdf.launch(ReportExport.fileName(title, "pdf")) }
            })
        }
    }
}
