package local.sysadmintool

import android.app.Application
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material.icons.filled.Menu
import androidx.compose.material.icons.automirrored.filled.MenuBook
import androidx.compose.material.icons.filled.Sensors
import androidx.compose.material3.DrawerValue
import androidx.compose.material3.ModalDrawerSheet
import androidx.compose.material3.ModalNavigationDrawer
import androidx.compose.material3.NavigationDrawerItem
import androidx.compose.material3.NavigationDrawerItemDefaults
import androidx.compose.material3.PermanentDrawerSheet
import androidx.compose.material3.rememberDrawerState
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.text.style.TextOverflow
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
import androidx.compose.material.icons.filled.Calculate
import androidx.compose.material.icons.filled.GridView
import androidx.compose.material.icons.filled.Cast
import androidx.compose.material.icons.filled.Speed
import androidx.compose.material.icons.filled.SyncAlt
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
import androidx.compose.material.icons.filled.Shield
import androidx.compose.material.icons.filled.SettingsEthernet
import androidx.compose.material.icons.filled.Wifi
import androidx.compose.material.icons.filled.GridOn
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
import local.sysadmintool.core.Report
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
import local.sysadmintool.tools.ToolSettingsDialog
import local.sysadmintool.tools.ToolVisibility
import androidx.compose.material.icons.filled.ArrowCircleDown
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.HorizontalDivider
import local.sysadmintool.tools.InterferenceScreen
import local.sysadmintool.tools.InterferenceState
import local.sysadmintool.tools.DiscoveryScreen
import local.sysadmintool.tools.DiscoveryState
import local.sysadmintool.tools.SpeedTestScreen
import local.sysadmintool.tools.SpeedTestState
import local.sysadmintool.tools.CertsScreen
import local.sysadmintool.tools.CertsState
import local.sysadmintool.tools.ConfigScreen
import local.sysadmintool.tools.report
import local.sysadmintool.tools.MonitorScreen
import local.sysadmintool.tools.MonitorState
import local.sysadmintool.tools.DnsblScreen
import local.sysadmintool.tools.DnsblState
import local.sysadmintool.tools.PropagationScreen
import local.sysadmintool.tools.PropagationState
import local.sysadmintool.tools.BackupScreen
import local.sysadmintool.tools.BackupState
import local.sysadmintool.tools.ConvertersScreen
import local.sysadmintool.tools.ConvertersState
import local.sysadmintool.tools.DnsState
import local.sysadmintool.tools.HttpScreen
import local.sysadmintool.tools.HttpState
import local.sysadmintool.tools.IpCalcScreen
import local.sysadmintool.tools.IpCalcState
import local.sysadmintool.tools.LanScreen
import local.sysadmintool.tools.NetMapScreen
import local.sysadmintool.tools.NetMapState
import local.sysadmintool.tools.ZoneScreen
import local.sysadmintool.tools.ZoneState
import androidx.compose.material.icons.filled.AccountTree
import androidx.compose.material.icons.filled.Backup
import androidx.compose.material.icons.filled.FileCopy
import androidx.compose.material.icons.filled.Dns
import androidx.compose.material.icons.filled.MedicalServices
import androidx.compose.material.icons.filled.Router
import local.sysadmintool.tools.DhcpScreen
import local.sysadmintool.tools.DhcpState
import local.sysadmintool.tools.InetScreen
import local.sysadmintool.tools.InetState
import local.sysadmintool.tools.LanSpeedScreen
import local.sysadmintool.tools.LanSpeedState
import local.sysadmintool.tools.SnmpScreen
import local.sysadmintool.tools.SnmpState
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
import local.sysadmintool.tools.HeatmapScreen
import local.sysadmintool.tools.HeatmapState
import local.sysadmintool.tools.WifiState
import local.sysadmintool.tools.WolScreen
import local.sysadmintool.tools.WolState

enum class Tool(val title: String, val subtitle: String, val icon: ImageVector, val section: String) {
    OVERVIEW("Обзор сети", "Интерфейсы, шлюз, DNS, внешний IP", Icons.Filled.Hub, "Сеть"),
    WIFI("Wi-Fi анализатор", "Сигнал, сети вокруг, загрузка каналов", Icons.Filled.Wifi, "Сеть"),
    HEATMAP("Тепловая карта Wi-Fi", "Покрытие сети по замерам на плане помещения", Icons.Filled.GridOn, "Сеть"),
    INTERFERENCE("Помехи Wi-Fi", "Соседние сети на вашем канале, провалы сигнала, задержка и потери", Icons.Filled.Sensors, "Сеть"),
    LAN("Сканер LAN", "Устройства в локальной сети", Icons.Filled.Devices, "Сеть"),
    NETMAP("Карта сети", "Роутер и устройства по типам", Icons.Filled.AccountTree, "Сеть"),
    IPPLAN("План IP-адресов", "Занятые, свободные и закреплённые адреса", Icons.Filled.GridView, "Сеть"),
    DISCOVERY("Сервисы в сети", "Принтеры, Chromecast, AirPlay, NAS: Bonjour и UPnP", Icons.Filled.Cast, "Сеть"),
    INTERNET("Не работает интернет", "Одна кнопка: где обрыв и что делать", Icons.Filled.MedicalServices, "Диагностика"),
    PING("Ping", "Задержка, потери, джиттер", Icons.Filled.MonitorHeart, "Диагностика"),
    TRACE("Traceroute", "Маршрут до узла по хопам", Icons.Filled.Route, "Диагностика"),
    MTR("MTR", "Потери и задержка на каждом участке маршрута", Icons.Filled.Timeline, "Диагностика"),
    SPEEDTEST("Тест скорости", "Скачивание, отдача и задержка через Cloudflare", Icons.Filled.Speed, "Диагностика"),
    LANSPEED("Скорость LAN", "Скорость между двумя устройствами в вашей сети", Icons.Filled.SyncAlt, "Диагностика"),
    MONITOR("Мониторинг", "Доступность узлов по расписанию с уведомлениями", Icons.Filled.NotificationsActive, "Диагностика"),
    SNMP("SNMP", "Нагрузка портов, ошибки, температура устройства", Icons.Filled.Router, "Диагностика"),
    DHCP("Проверка DHCP", "Кто выдал адрес этому телефону", Icons.Filled.Dns, "Диагностика"),
    PORTS("Сканер портов", "TCP connect-сканирование", Icons.Filled.SettingsEthernet, "Диагностика"),
    SECURITY("Проверка безопасности", "Опасные службы в сети и ошибки в настройках", Icons.Filled.Shield, "Диагностика"),
    DNS("DNS Lookup", "Записи DNS и сравнение резолверов", Icons.Filled.Language, "DNS и веб"),
    WHOIS("Whois", "Данные о домене, IP или AS", Icons.Filled.Person, "DNS и веб"),
    PROPAGATION("Распространение DNS", "Запись у 21 DNS-сервера в разных странах", Icons.Filled.Public, "DNS и веб"),
    ZONE("Проверка DNS-зоны", "NS, делегирование, SOA, AXFR, DNSSEC, CAA", Icons.Filled.Dns, "DNS и веб"),
    HTTP("HTTP / SSL", "Ответ, заголовки, тайминги, сертификаты", Icons.Filled.Security, "DNS и веб"),
    CERTS("Сроки сертификатов", "Окончание SSL-сертификатов и регистрации доменов", Icons.Filled.EventAvailable, "DNS и веб"),
    MAIL("Проверка почты", "MX, SPF, DKIM, DMARC домена", Icons.Filled.MarkEmailRead, "DNS и веб"),
    DNSBL("Спам-списки", "Почтовый сервер или домен в чёрных списках", Icons.Filled.Block, "DNS и веб"),
    IPCALC("IP калькулятор", "Подсети IPv4 / IPv6", Icons.Filled.Calculate, "Утилиты"),
    WOL("Wake-on-LAN", "Включение компьютеров по сети", Icons.Filled.PowerSettingsNew, "Утилиты"),
    CONVERTERS("Конвертеры", "Base64, хэши, JWT, время, пароли, UUID", Icons.Filled.SwapHoriz, "Утилиты"),
    KNOWLEDGE("База знаний", "Кабели, Wi-Fi, адреса, порты и коды без интернета", Icons.AutoMirrored.Filled.MenuBook, "Утилиты"),
    CONFIGS("Копии конфигураций", "Настройки роутеров и коммутаторов по SSH", Icons.Filled.FileCopy, "Утилиты"),
    BACKUP("Резервная копия", "Узлы, имена и списки одним файлом", Icons.Filled.Backup, "Утилиты"),
}

/** Состояния инструментов живут в ViewModel: ping и сканы не прерываются при навигации и повороте. */
class AppViewModel(app: Application) : AndroidViewModel(app) {
    val overview = OverviewState(app, viewModelScope)
    val wifi = WifiState(app, viewModelScope)
    val heatmap = HeatmapState(app, viewModelScope)
    val interference = InterferenceState(app, viewModelScope)
    val lan = LanState.get(app).also { local.sysadmintool.core.LanWatch.get(app).start() }
    val netmap = NetMapState(lan, viewModelScope)
    val zone = ZoneState(app, viewModelScope)
    val ping = PingState(viewModelScope)
    val trace = TraceState(viewModelScope)
    val mtr = MtrState(viewModelScope)
    val snmp = SnmpState(app, viewModelScope)
    val ports = PortScanState(viewModelScope)
    val dns = DnsState(app, viewModelScope)
    val whois = WhoisState(viewModelScope)
    val http = HttpState(viewModelScope)
    val mail = MailState(app, viewModelScope)
    val ipcalc = IpCalcState()
    val wol = WolState(app)
    val discovery = DiscoveryState(app, viewModelScope)
    val speedtest = SpeedTestState(viewModelScope)
    val lanspeed = LanSpeedState(app, viewModelScope)
    val dhcp = DhcpState(app)
    val internet = InetState(app, viewModelScope)
    val certs = CertsState.get(app)
    val configs = local.sysadmintool.core.ConfigWatch.get(app).also { it.start(); local.sysadmintool.core.Digest.get(app).start() }
    val security = local.sysadmintool.tools.SecurityState(app, viewModelScope, lan, configs)
    // Общий на всё приложение: в фоне им пользуется служба, когда экранов уже нет.
    val monitor = MonitorState.get(app).also { it.resumeIfNeeded() }
    val dnsbl = DnsblState(app, viewModelScope)
    val propagation = PropagationState(viewModelScope)
    val converters = ConvertersState(app, viewModelScope)
    val knowledge = local.sysadmintool.tools.KnowledgeState(app)
    val updates = local.sysadmintool.core.Updates(app)
    val backup = BackupState(app, viewModelScope, monitor, lan, certs, wol, local.sysadmintool.core.IPPlan.get(app), local.sysadmintool.core.LanAgents.get(app))

    init {
        viewModelScope.launch { updates.loop() }
        // База производителей по MAC (~40 тыс. записей) загружается в фоне.
        viewModelScope.launch(kotlinx.coroutines.Dispatchers.IO) { local.sysadmintool.core.Oui.load(app) }
    }

    override fun onCleared() {
        ping.stop()
        mtr.stop()
        snmp.stop()
        lanspeed.close()
        // флаг «включён» сохраняется для следующего запуска
        if (!monitor.background) monitor.suspendChecks()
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
    val ctx = LocalContext.current
    val prefs = remember { local.sysadmintool.core.Prefs(ctx) }
    // Как на macOS: открывается последний инструмент, список инструментов — в боковой панели.
    val saved = remember { prefs.string("lastTool")?.takeIf { n -> Tool.entries.any { it.name == n } } }
    val visibility = remember { ToolVisibility(prefs) }
    var showSettings by rememberSaveable { mutableStateOf(false) }
    var current by rememberSaveable {
        mutableStateOf(saved?.takeIf { visibility.isVisible(Tool.valueOf(it)) } ?: visibility.first.name)
    }
    val tool = Tool.valueOf(current)
    LaunchedEffect(current) { prefs.setString("lastTool", current) }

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
            local.sysadmintool.core.ToolRouter.Action.SNMP -> {
                vm.snmp.stop(); vm.snmp.host = r.host; vm.snmp.start(); current = Tool.SNMP.name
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
                vm.monitor.newComment = ""
                vm.monitor.newGroup = ""
                vm.monitor.add(); current = Tool.MONITOR.name
            }
        }
    }

    if (showSettings) ToolSettingsDialog(visibility, vm.updates) {
        showSettings = false
        if (!visibility.isVisible(tool)) current = visibility.first.name
    }

    BoxWithConstraints(Modifier.fillMaxSize()) {
        val width = maxWidth
        if (width >= 600.dp) {
            // Планшет или телефон в альбомной ориентации: боковая панель всегда видна.
            Row(Modifier.fillMaxSize()) {
                PermanentDrawerSheet(
                    Modifier.width(if (width >= 840.dp) 280.dp else 240.dp),
                    drawerContainerColor = MaterialTheme.colorScheme.surfaceContainer,
                ) {
                    Sidebar(tool, visibility, vm.updates, { showSettings = true }) { current = it.name }
                }
                ToolPane(
                    vm, tool, wide = true,
                    insets = WindowInsets.systemBars.only(WindowInsetsSides.End + WindowInsetsSides.Vertical),
                    navIcon = null,
                )
            }
        } else {
            // Телефон: та же панель выезжает слева по кнопке ☰.
            val drawer = rememberDrawerState(if (saved == null) DrawerValue.Open else DrawerValue.Closed)
            val scope = rememberCoroutineScope()
            BackHandler(enabled = drawer.isOpen) { scope.launch { drawer.close() } }
            ModalNavigationDrawer(
                drawerState = drawer,
                // жест только закрывает панель: свайпы внутри инструментов (графики, ряды кнопок) не открывают её случайно
                gesturesEnabled = drawer.isOpen,
                drawerContent = {
                    ModalDrawerSheet(
                        Modifier.width(300.dp),
                        drawerContainerColor = MaterialTheme.colorScheme.surfaceContainer,
                    ) {
                        Sidebar(tool, visibility, vm.updates, { showSettings = true }) { current = it.name; scope.launch { drawer.close() } }
                    }
                },
            ) {
                ToolPane(
                    vm, tool, wide = false,
                    insets = WindowInsets.systemBars,
                    navIcon = {
                        IconButton(onClick = { scope.launch { drawer.open() } }) {
                            Icon(Icons.Filled.Menu, "Инструменты")
                        }
                    },
                )
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ToolPane(
    vm: AppViewModel,
    tool: Tool,
    wide: Boolean,
    insets: WindowInsets,
    navIcon: (@Composable () -> Unit)?,
) {
    Scaffold(
        contentWindowInsets = insets,
        topBar = {
            TopAppBar(
                windowInsets = insets.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Top),
                title = {
                    Column {
                        Text(tool.title, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        if (wide) Text(
                            tool.subtitle, style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1, overflow = TextOverflow.Ellipsis,
                        )
                    }
                },
                navigationIcon = { navIcon?.invoke() },
                actions = { reportFor(vm, tool)?.let { ExportAction(tool.title, it) } },
            )
        },
    ) { padding ->
        Box(Modifier.padding(padding).fillMaxSize()) {
            when (tool) {
                Tool.OVERVIEW -> OverviewScreen(vm.overview)
                Tool.WIFI -> WifiScreen(vm.wifi)
                Tool.HEATMAP -> HeatmapScreen(vm.heatmap)
                Tool.INTERFERENCE -> InterferenceScreen(vm.interference)
                Tool.LAN -> LanScreen(vm.lan)
                Tool.NETMAP -> NetMapScreen(vm.netmap)
                Tool.IPPLAN -> local.sysadmintool.tools.IPPlanScreen(vm.lan)
                Tool.ZONE -> ZoneScreen(vm.zone)
                Tool.PING -> PingScreen(vm.ping)
                Tool.TRACE -> TraceScreen(vm.trace)
                Tool.MTR -> MtrScreen(vm.mtr)
                Tool.SNMP -> SnmpScreen(vm.snmp)
                Tool.PORTS -> PortScanScreen(vm.ports)
                Tool.SECURITY -> local.sysadmintool.tools.SecurityScreen(vm.security)
                Tool.DNS -> DnsScreen(vm.dns)
                Tool.WHOIS -> WhoisScreen(vm.whois)
                Tool.HTTP -> HttpScreen(vm.http)
                Tool.MAIL -> MailScreen(vm.mail)
                Tool.IPCALC -> IpCalcScreen(vm.ipcalc)
                Tool.WOL -> WolScreen(vm.wol)
                Tool.DISCOVERY -> DiscoveryScreen(vm.discovery)
                Tool.SPEEDTEST -> SpeedTestScreen(vm.speedtest)
                Tool.LANSPEED -> LanSpeedScreen(vm.lanspeed)
                Tool.DHCP -> DhcpScreen(vm.dhcp)
                Tool.INTERNET -> InetScreen(vm.internet)
                Tool.CERTS -> CertsScreen(vm.certs)
                Tool.MONITOR -> MonitorScreen(vm.monitor)
                Tool.DNSBL -> DnsblScreen(vm.dnsbl)
                Tool.PROPAGATION -> PropagationScreen(vm.propagation)
                Tool.CONVERTERS -> ConvertersScreen(vm.converters)
                Tool.BACKUP -> BackupScreen(vm.backup)
                Tool.CONFIGS -> ConfigScreen(vm.configs)
                Tool.KNOWLEDGE -> local.sysadmintool.tools.KnowledgeScreen(vm.knowledge)
            }
        }
    }
}

/** Боковая панель, как в macOS: инструменты по разделам, выбранный подсвечен. */
@Composable
private fun Sidebar(selected: Tool, visibility: ToolVisibility, updates: local.sysadmintool.core.Updates, settings: () -> Unit, open: (Tool) -> Unit) {
    // Скрытый инструмент, открытый из меню устройства, виден в списке, пока выбран.
    val sections = Tool.entries.filter { visibility.isVisible(it) || it == selected }.groupBy { it.section }
    val listState = rememberLazyListState()
    LaunchedEffect(Unit) {
        // выбранный инструмент сразу виден, даже если он внизу списка
        var idx = 1 // после заголовка
        for ((_, tools) in sections) {
            idx++ // заголовок раздела
            val i = tools.indexOf(selected)
            if (i >= 0) { idx += i; break }
            idx += tools.size
        }
        if (idx > 8) listState.scrollToItem(idx - 4)
    }
    Column(Modifier.fillMaxSize()) {
        LazyColumn(Modifier.weight(1f), state = listState, contentPadding = PaddingValues(horizontal = 12.dp, vertical = 8.dp)) {
            item {
                Text(
                    "SysAdmin Tool", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.padding(start = 16.dp, top = 12.dp, bottom = 4.dp),
                )
            }
            sections.forEach { (section, tools) ->
                item {
                    Text(
                        section, style = MaterialTheme.typography.labelLarge,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(start = 16.dp, top = 16.dp, bottom = 6.dp),
                    )
                }
                items(tools, key = { it.name }) { t ->
                    NavigationDrawerItem(
                        label = { Text(t.title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                        icon = { Icon(t.icon, null, Modifier.size(22.dp)) },
                        selected = t == selected,
                        onClick = { open(t) },
                        modifier = Modifier.height(46.dp),
                        shape = RoundedCornerShape(10.dp),
                        colors = NavigationDrawerItemDefaults.colors(
                            selectedContainerColor = MaterialTheme.colorScheme.primaryContainer,
                            selectedIconColor = Color.White,
                            selectedTextColor = Color.White,
                            unselectedIconColor = MaterialTheme.colorScheme.primary,
                            unselectedContainerColor = Color.Transparent,
                        ),
                    )
                }
            }
        }
        HorizontalDivider()
        updates.available?.let { v ->
            NavigationDrawerItem(
                label = { Text("Доступна версия $v") },
                icon = { Icon(Icons.Filled.ArrowCircleDown, null, Modifier.size(22.dp)) },
                selected = false,
                onClick = { updates.open() },
                modifier = Modifier.padding(start = 12.dp, end = 12.dp, top = 6.dp).height(46.dp),
                shape = RoundedCornerShape(10.dp),
                colors = NavigationDrawerItemDefaults.colors(unselectedIconColor = local.sysadmintool.ui.Green, unselectedContainerColor = Color.Transparent),
            )
        }
        NavigationDrawerItem(
            label = { Text("Настройки") },
            icon = { Icon(Icons.Filled.Settings, null, Modifier.size(22.dp)) },
            selected = false,
            onClick = settings,
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp).height(46.dp),
            shape = RoundedCornerShape(10.dp),
            colors = NavigationDrawerItemDefaults.colors(
                unselectedIconColor = MaterialTheme.colorScheme.primary,
                unselectedContainerColor = Color.Transparent,
            ),
        )
    }
}

/** Текстовый отчёт инструмента для экспорта; null — у инструмента нет отчёта. */
private fun reportFor(vm: AppViewModel, t: Tool): (() -> Report)? = when (t) {
    Tool.OVERVIEW -> { { vm.overview.report() } }
    Tool.WIFI -> { { vm.wifi.report() } }
    Tool.HEATMAP -> { { vm.heatmap.report() } }
    Tool.INTERFERENCE -> { { vm.interference.report() } }
    Tool.LAN -> { { vm.lan.report() } }
    Tool.NETMAP -> { { vm.netmap.report() } }
    Tool.IPPLAN -> { { local.sysadmintool.tools.ipPlanReport(local.sysadmintool.core.IPPlan.get(vm.getApplication()), vm.lan) } }
    Tool.ZONE -> { { vm.zone.report() } }
    Tool.DISCOVERY -> { { vm.discovery.report() } }
    Tool.PING -> { { vm.ping.report() } }
    Tool.TRACE -> { { vm.trace.report() } }
    Tool.MTR -> { { vm.mtr.report() } }
    Tool.SNMP -> { { vm.snmp.report() } }
    Tool.SPEEDTEST -> { { vm.speedtest.report() } }
    Tool.LANSPEED -> { { vm.lanspeed.report() } }
    Tool.DHCP -> { { vm.dhcp.report() } }
    Tool.INTERNET -> { { vm.internet.report() } }
    Tool.MONITOR -> { { vm.monitor.report() } }
    Tool.PORTS -> { { vm.ports.report() } }
    Tool.SECURITY -> { { vm.security.report() } }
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
    Tool.BACKUP -> null
    Tool.CONFIGS -> { { vm.configs.report() } }
    Tool.KNOWLEDGE -> if (vm.knowledge.open == null) null else ({ vm.knowledge.report() })
}
/** Кнопка «Экспорт»: PDF с графиками (через печать), HTML, текст или «поделиться». */
@Composable
internal fun ExportAction(title: String, report: () -> Report) {
    val ctx = LocalContext.current
    var menu by remember { mutableStateOf(false) }
    var pending by remember { mutableStateOf("") }
    val saveTxt = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("text/plain")) { uri ->
        if (uri != null) ReportExport.writeText(ctx, uri, pending)
    }
    val saveHtml = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("text/html")) { uri ->
        if (uri != null) ReportExport.writeText(ctx, uri, pending)
    }
    fun rep(): Report? {
        val r = report()
        if (r.isEmpty) {
            Toast.makeText(ctx, "Отчёт появится после запуска проверки", Toast.LENGTH_SHORT).show()
            return null
        }
        return r
    }
    Box {
        IconButton(onClick = { menu = true }) { Icon(Icons.Filled.Share, "Экспорт отчёта") }
        DropdownMenu(menu, { menu = false }) {
            DropdownMenuItem(text = { Text("PDF с графиками…") }, onClick = {
                menu = false; rep()?.let { ReportExport.print(ctx, title, ReportExport.html(ctx, title, it)) }
            })
            DropdownMenuItem(text = { Text("Сохранить как HTML…") }, onClick = {
                menu = false; rep()?.let { pending = ReportExport.html(ctx, title, it); saveHtml.launch(ReportExport.fileName(title, "html")) }
            })
            DropdownMenuItem(text = { Text("Сохранить как текст…") }, onClick = {
                menu = false; rep()?.let { pending = ReportExport.text(title, it); saveTxt.launch(ReportExport.fileName(title, "txt")) }
            })
            DropdownMenuItem(text = { Text("Поделиться текстом…") }, onClick = {
                menu = false; rep()?.let { ReportExport.share(ctx, title, ReportExport.text(title, it)) }
            })
        }
    }
}
