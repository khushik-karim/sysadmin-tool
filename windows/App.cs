using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Controls.Notifications;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Styling;
using Avalonia.Themes.Fluent;
using Material.Icons;
using Material.Icons.Avalonia;
using SysAdminTool.Core;
using SysAdminTool.Tools;

namespace SysAdminTool;

static class Program
{
    [STAThread]
    public static void Main(string[] args)
    {
        // Второй запуск только показывает окно уже работающей программы (она могла остаться в трее).
        if (!SingleInstance.Claim()) return;
        BuildAvaloniaApp().StartWithClassicDesktopLifetime(args);
    }

    public static AppBuilder BuildAvaloniaApp() =>
        AppBuilder.Configure<App>().UsePlatformDetect().WithInterFont().LogToTrace();
}

public sealed class App : Application
{
    public override void Initialize()
    {
        RequestedThemeVariant = ThemeVariant.Dark;
        Styles.Add(new FluentTheme());
        Styles.Add(new MaterialIconStyles(null));
        Name = "SysAdmin Tool";
    }

    public override void OnFrameworkInitializationCompleted()
    {
        // Экранный диктор и другие средства UI Automation могут «нажать» неактивную кнопку:
        // Avalonia бросает на это ElementNotEnabledException, который иначе закрывает программу.
        Avalonia.Threading.Dispatcher.UIThread.UnhandledException += (_, e) =>
        {
            if (e.Exception is Avalonia.Automation.ElementNotEnabledException) e.Handled = true;
        };
        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            desktop.ShutdownMode = ShutdownMode.OnExplicitShutdown;
            var window = new MainWindow();
            Tray.Setup(this, desktop, window);
            var hidden = BackgroundMode.Enabled && desktop.Args?.Contains("--background") == true;
            if (!hidden) desktop.MainWindow = window;
            window.StartBackgroundTasks();
            SingleInstance.Listen(() => Ui.Post(window.Reveal));
            Autostart.Refresh();
        }
        base.OnFrameworkInitializationCompleted();
    }
}

/// <summary>Страница инструмента. Экземпляр живёт всё время работы окна: ping и сканы не прерываются при переключении.</summary>
public abstract class ToolView : UserControl
{
    /// <summary>Отчёт для «Экспорта» с таблицами и графиками; если его нет — берётся текстовый Report().</summary>
    public virtual RichReport? Rich() => null;
    /// <summary>Простой текстовый отчёт (для инструментов без Rich()).</summary>
    public virtual string? Report() => null;
    public virtual bool HasReport => true;
    /// <summary>Вызывается при каждом показе страницы.</summary>
    public virtual void Shown() { }
    /// <summary>Сообщение внизу окна.</summary>
    protected void Toast(string text) => MainWindow.Instance?.Toast(text);
}

public sealed record ToolDef(string Id, string Title, string Subtitle, MaterialIconKind Icon, string Section, Func<ToolView> Factory);

public static class ToolList
{
    public static readonly string[] Sections = ["Сеть", "Диагностика", "DNS и веб", "Утилиты"];

    public static readonly ToolDef[] All =
    [
        new("overview", "Обзор сети", "Интерфейсы, маршрут по умолчанию, DNS и внешний IP", MaterialIconKind.Lan, "Сеть", () => new OverviewTool()),
        new("wifi", "Wi-Fi анализатор", "Текущее подключение, окружающие сети и загрузка каналов", MaterialIconKind.Wifi, "Сеть", () => new WifiTool()),
        new("heatmap", "Тепловая карта Wi-Fi", "Обойдите помещение и отмечайте на плане, где стоите: покрытие сети строится по замерам", MaterialIconKind.Grid, "Сеть", () => new HeatmapTool()),
        new("interference", "Помехи Wi-Fi", "Соседние сети на вашем канале и наблюдение за эфиром: провалы сигнала, обрывы, задержка и потери", MaterialIconKind.AccessPointNetworkOff, "Сеть", () => new InterferenceTool()),
        new("lan", "Сканер LAN / ARP", "Поиск устройств в локальной сети (ping-sweep + ARP-таблица)", MaterialIconKind.Monitor, "Сеть", () => new LanTool()),
        new("netmap", "Карта сети", "Схема локальной сети: роутер и устройства по типам", MaterialIconKind.SitemapOutline, "Сеть", () => new NetMapTool()),
        new("ipplan", "План IP-адресов", "Какие адреса подсети заняты, свободны и за кем закреплены", MaterialIconKind.ViewGrid, "Сеть", () => new IPPlanTool()),
        new("discovery", "Сервисы в сети", "Принтеры, AirPlay, Chromecast, NAS, умный дом и другие сервисы: Bonjour (mDNS) и UPnP (SSDP)", MaterialIconKind.Cast, "Сеть", () => new DiscoveryTool()),
        new("internet", "Не работает интернет", "Одна кнопка: где обрыв и что делать", MaterialIconKind.Stethoscope, "Диагностика", () => new InetTool()),
        new("ping", "Ping", "Проверка доступности узла, задержки, потерь и джиттера", MaterialIconKind.Pulse, "Диагностика", () => new PingTool()),
        new("traceroute", "Traceroute", "Маршрут пакетов до узла по хопам", MaterialIconKind.Routes, "Диагностика", () => new TraceTool()),
        new("mtr", "MTR", "Traceroute и ping вместе: потери и задержка на каждом участке маршрута", MaterialIconKind.ChartBar, "Диагностика", () => new MtrTool()),
        new("speedtest", "Тест скорости", "Скорость скачивания и отдачи, задержка и джиттер через серверы Cloudflare", MaterialIconKind.Speedometer, "Диагностика", () => new SpeedTestTool()),
        new("lanspeed", "Скорость LAN", "Скорость между двумя устройствами в вашей сети, без интернета", MaterialIconKind.SwapHorizontal, "Диагностика", () => new LanSpeedTool()),
        new("monitor", "Мониторинг", "Проверка узлов по расписанию: ping, TCP-порт или HTTP, с уведомлением о падении и восстановлении", MaterialIconKind.HeartPulse, "Диагностика", () => new MonitorTool()),
        new("snmp", "SNMP", "Нагрузка портов, ошибки, время работы и температура роутера, коммутатора или сервера", MaterialIconKind.Gauge, "Диагностика", () => new SnmpTool()),
        new("dhcp", "Проверка DHCP", "Какие серверы раздают адреса в вашей сети и нет ли среди них лишнего", MaterialIconKind.Server, "Диагностика", () => new DhcpTool()),
        new("portscan", "Сканер портов", "TCP connect-сканирование. Сканируйте только свои узлы или с разрешения владельца.", MaterialIconKind.DoorOpen, "Диагностика", () => new PortScanTool()),
        new("security", "Проверка безопасности", "Опасные службы у устройств сети и ошибки в сохранённых настройках", MaterialIconKind.ShieldSearch, "Диагностика", () => new SecurityTool()),
        new("dns", "DNS Lookup", "Запросы DNS-записей и сравнение публичных резолверов", MaterialIconKind.Web, "DNS и веб", () => new DnsTool()),
        new("whois", "Whois", "Регистрационные данные домена, IP-адреса или AS", MaterialIconKind.CardAccountDetails, "DNS и веб", () => new WhoisTool()),
        new("propagation", "Распространение DNS", $"Одна запись у {PublicResolvers.All.Length} публичных DNS-серверов в разных странах: обновилась ли она везде", MaterialIconKind.Earth, "DNS и веб", () => new PropagationTool()),
        new("zone", "Проверка DNS-зоны", "Серверы имён, делегирование, SOA, передача зоны, DNSSEC и CAA", MaterialIconKind.Dns, "DNS и веб", () => new ZoneTool()),
        new("http", "HTTP / SSL", "Код ответа, заголовки, тайминги запроса и цепочка SSL-сертификатов", MaterialIconKind.ShieldLock, "DNS и веб", () => new HttpTool()),
        new("certs", "Сроки сертификатов", "Когда закончатся SSL-сертификаты и регистрация доменов, с предупреждениями за 30, 14 и 7 дней", MaterialIconKind.CalendarClock, "DNS и веб", () => new CertsTool()),
        new("mail", "Проверка почты", "MX, SPF, DKIM и DMARC почтового домена с подсказками по исправлению", MaterialIconKind.EmailCheck, "DNS и веб", () => new MailTool()),
        new("dnsbl", "Спам-списки", "Не попал ли почтовый сервер или домен в чёрные списки спама", MaterialIconKind.Cancel, "DNS и веб", () => new DnsblTool()),
        new("ipcalc", "IP калькулятор", "Расчёт подсетей IPv4/IPv6: маска, диапазон, broadcast, разбиение", MaterialIconKind.Calculator, "Утилиты", () => new IpCalcTool()),
        new("wol", "Wake-on-LAN", "Удалённое включение компьютеров magic-пакетом", MaterialIconKind.Power, "Утилиты", () => new WolTool()),
        new("converters", "Конвертеры", "Base64, хэши, JWT, Unix-время, пароли и UUID — всё считается локально", MaterialIconKind.SwapHorizontal, "Утилиты", () => new ConvertersTool()),
        new("knowledge", "База знаний", "Стандарты сети: кабели, Wi-Fi, адреса, порты и коды. Работает без интернета", MaterialIconKind.BookOpenPageVariant, "Утилиты", () => new KnowledgeTool()),
        new("configs", "Копии конфигураций", "Настройки роутеров и коммутаторов по SSH: хранит версии и показывает, что изменилось", MaterialIconKind.FileDocumentMultipleOutline, "Утилиты", () => new ConfigTool()),
        new("backup", "Резервная копия", "Перенос узлов, имён и списков на другой компьютер или телефон одним файлом", MaterialIconKind.BackupRestore, "Утилиты", () => new BackupTool()),
    ];
}

/// <summary>Переход в другой инструмент с подставленным адресом (из меню устройства).</summary>
public static class ToolRouter
{
    public enum Action { Ping, Mtr, Snmp, PortScan, Wake, Monitor, Certs }
    public sealed record Request(Action Action, string Host, string Mac = "", string Name = "", int Port = 0);

    public static event System.Action<Request>? Requested;
    public static void Send(Action a, string host, string mac = "", string name = "", int port = 0) =>
        Requested?.Invoke(new Request(a, host, mac, name, port));

    static bool ValidMac(string? m) =>
        m != null && System.Text.RegularExpressions.Regex.IsMatch(m, "^([0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}$") && m != "00:00:00:00:00:00";

    /// <summary>Контекстное меню устройства: открыть, подключиться, диагностировать, скопировать.</summary>
    public static ContextMenu DeviceMenu(Control owner, string ip, string? mac = null, string? name = null, int port = 0, string? scheme = null)
    {
        var h = ip.Contains(':') ? $"[{ip}]" : ip;
        var m = new ContextMenu();
        void Item(string text, System.Action act)
        {
            var mi = new MenuItem { Header = text };
            mi.Click += (_, _) => act();
            m.Items.Add(mi);
        }
        if (scheme != null && port > 0) Item($"Открыть {scheme}://…:{port}", () => Shell.Open($"{scheme}://{h}:{port}/"));
        Item("Открыть в браузере (http)", () => Shell.Open($"http://{h}/"));
        Item("Открыть в браузере (https)", () => Shell.Open($"https://{h}/"));
        Item("Подключиться по SSH", () => OpenSsh(ip));
        if (OperatingSystem.IsWindows()) Item("Удалённый рабочий стол (RDP)", () => Shell.Run("mstsc.exe", [$"/v:{ip}"], 1000));
        if (port > 0 && scheme == null) Item($"Проверить порт {port}", () => Send(Action.PortScan, ip, port: port));
        if (port is 443 or 8443 or 993 or 465 or 995 || scheme == "https") Item("Следить за сертификатом", () => Send(Action.Certs, ip, port: port > 0 ? port : 443));
        m.Items.Add(new Separator());
        Item("Ping", () => Send(Action.Ping, ip));
        Item("MTR (трассировка)", () => Send(Action.Mtr, ip));
        Item("Опросить по SNMP", () => Send(Action.Snmp, ip));
        Item("Сканировать порты", () => Send(Action.PortScan, ip));
        Item("Добавить в мониторинг", () => Send(Action.Monitor, ip, name: name ?? ""));
        if (ValidMac(mac)) Item("Разбудить (Wake-on-LAN)", () => Send(Action.Wake, ip, mac!, name ?? ""));
        m.Items.Add(new Separator());
        Item("Скопировать IP", () => { Ui.Copy(owner, ip); MainWindow.Instance?.Toast($"Скопировано: {ip}"); });
        if (ValidMac(mac)) Item("Скопировать MAC", () => { Ui.Copy(owner, mac!); MainWindow.Instance?.Toast($"Скопировано: {mac}"); });
        if (!string.IsNullOrEmpty(name)) Item("Скопировать имя", () => { Ui.Copy(owner, name); MainWindow.Instance?.Toast($"Скопировано: {name}"); });
        return m;
    }

    static void OpenSsh(string ip)
    {
        // Адрес уходит в командную строку cmd.exe: пропускаем только IP или имя узла, без &, |, пробелов и т. п.
        // «%» — только как числовой номер интерфейса IPv6 (fe80::1%12), иначе cmd подставит %ПЕРЕМЕННУЮ%;
        // \z вместо $, чтобы не пропустить перевод строки в конце.
        if (!System.Text.RegularExpressions.Regex.IsMatch(ip, @"^(?!-)[A-Za-z0-9.:_-]+(%[0-9]+)?\z"))
        {
            MainWindow.Instance?.Toast("Некорректный адрес для SSH");
            return;
        }
        if (OperatingSystem.IsWindows())
        {
            // OpenSSH встроен в Windows 10/11; открываем его в новом окне консоли
            try
            {
                System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("cmd.exe", $"/k ssh {ip}") { UseShellExecute = true });
            }
            catch { MainWindow.Instance?.Toast("Не удалось запустить ssh"); }
        }
        else Shell.Open($"ssh://{ip}");
    }
}

public sealed class MainWindow : Window
{
    public static MainWindow? Instance { get; private set; }

    readonly Dictionary<string, ToolView> _views = new();
    readonly Dictionary<string, Border> _items = new();
    readonly Dictionary<string, Control> _heads = new();
    readonly ContentControl _content = new();
    readonly MaterialIcon _headerIcon = new() { Width = 24, Height = 24, Foreground = Brushes.White };
    readonly TextBlock _headerTitle = Ui.Text("", 22, Ui.Primary, FontWeight.Bold);
    readonly TextBlock _headerSub = Ui.Text("", 13, Ui.Secondary);
    readonly ContentControl _export = new();
    readonly ScrollViewer _sidebarScroll;
    WindowNotificationManager? _notifications;
    ToolDef _current;

    public MainWindow()
    {
        Instance = this;
        Title = "SysAdmin Tool";
        Width = 1180; Height = 780;
        MinWidth = 960; MinHeight = 620;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        try { Icon = new WindowIcon(Avalonia.Platform.AssetLoader.Open(new Uri("avares://SysAdminTool/Assets/AppIcon.ico"))); } catch { }
        Background = new SolidColorBrush(Color.Parse("#15191E"));

        // Боковая панель: инструменты по разделам, как на macOS
        var list = new StackPanel { Margin = new Thickness(10, 10, 10, 16) };
        var title = Ui.Text("SysAdmin Tool", 17, Ui.Primary, FontWeight.SemiBold);
        title.Margin = new Thickness(10, 4, 0, 4);
        list.Children.Add(title);
        foreach (var section in ToolList.Sections)
        {
            var head = Ui.Text(section, 12, Ui.Secondary, FontWeight.SemiBold);
            head.Margin = new Thickness(10, 14, 0, 4);
            list.Children.Add(head);
            _heads[section] = head;
            foreach (var t in ToolList.All.Where(t => t.Section == section))
            {
                var item = new Border
                {
                    CornerRadius = new CornerRadius(7),
                    Padding = new Thickness(10, 6),
                    Margin = new Thickness(0, 1),
                    Background = Brushes.Transparent,
                    Cursor = new Cursor(StandardCursorType.Hand),
                    Child = Ui.H(10, Ui.Icon(t.Icon, 18, Ui.Accent), Ui.Text(t.Title, 14, Ui.Primary)),
                };
                item.PointerEntered += (_, _) => { if (_current != t) item.Background = new SolidColorBrush(Color.FromArgb(25, 255, 255, 255)); };
                item.PointerExited += (_, _) => { if (_current != t) item.Background = Brushes.Transparent; };
                item.PointerPressed += (_, e) => { if (e.GetCurrentPoint(item).Properties.IsLeftButtonPressed) Select(t); };
                _items[t.Id] = item;
                list.Children.Add(item);
            }
        }
        _sidebarScroll = new ScrollViewer { Content = list, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        var settings = new Button
        {
            Content = Ui.H(10, Ui.Icon(MaterialIconKind.CogOutline, 18, Ui.Accent), Ui.Text("Настройки", 14, Ui.Primary)),
            Background = Brushes.Transparent,
            CornerRadius = new CornerRadius(7),
            Padding = new Thickness(10, 7),
            Margin = new Thickness(10, 8),
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Left,
        };
        var updateText = Ui.Text("", 14, Ui.Primary);
        var update = new Button
        {
            Content = Ui.H(10, Ui.Icon(MaterialIconKind.ArrowDownCircle, 18, Ui.Green), updateText),
            Background = Brushes.Transparent, CornerRadius = new CornerRadius(7), Padding = new Thickness(10, 7), Margin = new Thickness(10, 8, 10, -4),
            HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Left,
        };
        update.Click += (_, _) => Updates.Open();
        ToolTip.SetTip(update, "Открыть страницу выпуска на GitHub");
        void ShowUpdate() { update.IsVisible = Updates.Available != null; updateText.Text = $"Доступна версия {Updates.Available}"; }
        Updates.Changed += ShowUpdate;
        ShowUpdate();
        settings.Click += (_, _) => ToolSettings.Show(this, UpdateSidebar, LeaveHidden);
        ToolTip.SetTip(settings, "Какие инструменты показывать в меню");
        var foot = new Border { BorderBrush = Ui.CardBorder, BorderThickness = new Thickness(0, 1, 0, 0), Child = Ui.V(0, update, settings) };
        DockPanel.SetDock(foot, Dock.Bottom);
        var side = new DockPanel { Children = { foot, _sidebarScroll } };
        var sidebar = new Border
        {
            Width = 250,
            Background = new SolidColorBrush(Color.Parse("#1B2026")),
            BorderBrush = Ui.CardBorder,
            BorderThickness = new Thickness(0, 0, 1, 0),
            Child = side,
        };

        // Заголовок страницы: значок, название, описание, «Экспорт»
        var tile = new Border
        {
            Width = 42, Height = 42, CornerRadius = new CornerRadius(10),
            Background = new LinearGradientBrush
            {
                StartPoint = new RelativePoint(0, 0, RelativeUnit.Relative), EndPoint = new RelativePoint(0, 1, RelativeUnit.Relative),
                GradientStops = { new GradientStop(Color.Parse("#5AAEFF"), 0), new GradientStop(Color.Parse("#2F7FE0"), 1) },
            },
            Child = _headerIcon,
        };
        _headerIcon.HorizontalAlignment = HorizontalAlignment.Center;
        var header = Ui.Row(12, Ui.H(12, tile, Ui.V(2, _headerTitle, _headerSub)), _export);
        header.Margin = new Thickness(0, 0, 0, 14);
        var detail = new DockPanel { Margin = new Thickness(20, 18, 20, 16) };
        DockPanel.SetDock(header, Dock.Top);
        detail.Children.Add(header);
        detail.Children.Add(_content);

        var root = new DockPanel();
        DockPanel.SetDock(sidebar, Dock.Left);
        root.Children.Add(sidebar);
        root.Children.Add(detail);
        Content = root;

        Notifier.InApp = (t, b) => { if (IsVisible) _notifications?.Show(new Notification(t, b, NotificationType.Warning, TimeSpan.FromSeconds(8))); };
        ToolRouter.Requested += r => Ui.Post(() => Handle(r));

        var last = Prefs.String("lastTool");
        _current = ToolList.All.FirstOrDefault(t => t.Id == last && ToolSettings.IsVisible(t)) ?? ToolSettings.First;
        Select(_current, force: true);

        Opened += (_, _) =>
        {
            _notifications ??= new WindowNotificationManager(this) { Position = NotificationPosition.BottomRight, MaxItems = 3 };
            // выбранный пункт виден в списке
            Ui.Post(() => _items[_current.Id].BringIntoView());
        };
        Closing += (_, e) =>
        {
            // Завершение сеанса Windows не задерживаем
            if (Tray.Quitting || e.CloseReason is WindowCloseReason.OSShutdown or WindowCloseReason.ApplicationShutdown) return;
            if (BackgroundMode.Enabled) { e.Cancel = true; Hide(); }
        };
        Closed += (_, _) => Tray.Quit();
    }

    /// <summary>Фоновые задачи: идут, пока работает программа, даже если окно не открывали.</summary>
    public void StartBackgroundTasks()
    {
        Task.Run(Oui.Load);
        Get<MonitorTool>().ResumeIfNeeded();
        Telegram.Resume();
        Get<CertsTool>().StartAutoCheck();
        LanAgents.Start();
        SnmpWatch.Start();
        LanWatch.Start();
        ConfigWatch.Start();
        Digest.Start();
        Updates.Start();
    }

    public void Reveal()
    {
        if (Tray.Quitting) return;
        Show();
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Activate();
        // Windows не всегда отдаёт фокус программе из трея: коротко поднимаем окно поверх остальных
        Topmost = true;
        Topmost = false;
    }

    public T Get<T>() where T : ToolView
    {
        var def = ToolList.All.First(t => ProbeType(t) == typeof(T));
        return (T)View(def);
    }

    static readonly Dictionary<string, Type> TypeCache = new();
    static Type ProbeType(ToolDef t)
    {
        // тип страницы по идентификатору — без создания лишних экземпляров
        if (TypeCache.TryGetValue(t.Id, out var ty)) return ty;
        ty = t.Id switch
        {
            "overview" => typeof(OverviewTool), "wifi" => typeof(WifiTool), "lan" => typeof(LanTool), "netmap" => typeof(NetMapTool), "ipplan" => typeof(IPPlanTool), "zone" => typeof(ZoneTool), "discovery" => typeof(DiscoveryTool),
            "ping" => typeof(PingTool), "traceroute" => typeof(TraceTool), "mtr" => typeof(MtrTool), "snmp" => typeof(SnmpTool), "speedtest" => typeof(SpeedTestTool), "lanspeed" => typeof(LanSpeedTool), "dhcp" => typeof(DhcpTool), "internet" => typeof(InetTool),
            "monitor" => typeof(MonitorTool), "portscan" => typeof(PortScanTool), "security" => typeof(SecurityTool), "dns" => typeof(DnsTool), "whois" => typeof(WhoisTool),
            "propagation" => typeof(PropagationTool), "http" => typeof(HttpTool), "certs" => typeof(CertsTool), "mail" => typeof(MailTool),
            "dnsbl" => typeof(DnsblTool), "ipcalc" => typeof(IpCalcTool), "wol" => typeof(WolTool), "backup" => typeof(BackupTool), "configs" => typeof(ConfigTool), "knowledge" => typeof(KnowledgeTool), _ => typeof(ConvertersTool),
        };
        return TypeCache[t.Id] = ty;
    }

    ToolView View(ToolDef def)
    {
        if (!_views.TryGetValue(def.Id, out var v)) _views[def.Id] = v = def.Factory();
        return v;
    }

    void Select(ToolDef t, bool force = false)
    {
        if (_current == t && !force) return;
        if (_items.TryGetValue(_current.Id, out var old)) old.Background = Brushes.Transparent;
        _current = t;
        _items[t.Id].Background = Ui.AccentDark;
        UpdateSidebar();
        _headerIcon.Kind = t.Icon;
        _headerTitle.Text = t.Title;
        _headerSub.Text = t.Subtitle;
        ToolTip.SetTip(_headerSub, t.Subtitle);
        var view = View(t);
        _export.Content = view.HasReport ? ReportExport.ExportButton(t.Title, () => view.Rich() ?? RichReport.FromText(view.Report()), Toast) : null;
        _content.Content = view;
        view.Shown();
        Prefs.SetString("lastTool", t.Id);
    }

    /// <summary>Скрытый инструмент, открытый из меню устройства, виден в списке, пока выбран.</summary>
    void UpdateSidebar()
    {
        foreach (var t in ToolList.All) _items[t.Id].IsVisible = ToolSettings.IsVisible(t) || t == _current;
        foreach (var (section, head) in _heads) head.IsVisible = ToolList.All.Any(t => t.Section == section && _items[t.Id].IsVisible);
    }

    void LeaveHidden() { if (!ToolSettings.IsVisible(_current)) Select(ToolSettings.First); }

    public void SelectTool<T>() where T : ToolView => Select(ToolList.All.First(t => ProbeType(t) == typeof(T)));

    public void Toast(string text) =>
        _notifications?.Show(new Notification(null, text, NotificationType.Information, TimeSpan.FromSeconds(3)));

    /// <summary>Действие из меню устройства: подставить адрес в нужный инструмент и открыть его.</summary>
    void Handle(ToolRouter.Request r)
    {
        switch (r.Action)
        {
            case ToolRouter.Action.Ping: SelectTool<PingTool>(); Get<PingTool>().StartFor(r.Host); break;
            case ToolRouter.Action.Mtr: SelectTool<MtrTool>(); Get<MtrTool>().StartFor(r.Host); break;
            case ToolRouter.Action.Snmp: SelectTool<SnmpTool>(); Get<SnmpTool>().StartFor(r.Host); break;
            case ToolRouter.Action.PortScan: SelectTool<PortScanTool>(); Get<PortScanTool>().StartFor(r.Host, r.Port); break;
            case ToolRouter.Action.Wake: SelectTool<WolTool>(); Get<WolTool>().WakeFor(r.Mac, r.Name); break;
            case ToolRouter.Action.Monitor: SelectTool<MonitorTool>(); Get<MonitorTool>().AddPing(r.Host); break;
            case ToolRouter.Action.Certs: SelectTool<CertsTool>(); Get<CertsTool>().AddHost(r.Port > 0 && r.Port != 443 ? $"{r.Host}:{r.Port}" : r.Host); break;
        }
    }
}
