using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.RegularExpressions;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Material.Icons;
using SysAdminTool.Core;

namespace SysAdminTool.Tools;

// ---------------------------------------------------------------- Wi-Fi

public sealed class WifiTool : ToolView
{
    readonly StackPanel _current = Ui.V(4);
    readonly ChannelChart _chart24 = new() { Height = 170 }, _chart5 = new() { Height = 170 };
    readonly Table _table = new(["", "Сеть", "BSSID", "Сигнал", "Канал", "Ширина", "Стандарт", "Защита"],
        ["16", "*", "140", "110", "90", "70", "80", "120"], "Сети появятся после сканирования");
    readonly TextBlock _error = Ui.Text("", 13, Ui.Orange, wrap: true);
    readonly TextBlock _updated = Ui.Caption("");
    readonly Ui.Segmented _band;
    WlanApi.Snapshot? _snap;
    CancellationTokenSource? _cts;
    bool _auto = true;

    public WifiTool()
    {
        _band = new Ui.Segmented(["2,4 ГГц", "5 ГГц"], 0, _ => RenderChart());
        var chartBox = new Panel { Children = { _chart24, _chart5 } };
        _chart5.IsVisible = false;
        var top = Ui.V(12,
            Ui.Row(10, Ui.H(10, Ui.Button("Обновить", () => Refresh(true), MaterialIconKind.Refresh),
                Ui.Check("Обновлять каждые 10 с", true, v => { _auto = v; if (v) AutoLoop(); else _cts?.Cancel(); })), _updated),
            _error,
            Ui.Card("Текущее подключение", _current),
            Ui.Card(null, Ui.Row(8, Ui.Headline("Загрузка каналов"), _band), chartBox));
        top.Margin = new Thickness(0, 0, 0, 12);
        DockPanel.SetDock(top, Dock.Top);
        Content = new DockPanel { Children = { top, _table } };
        _error.IsVisible = false;
    }

    public override void Shown()
    {
        if (_snap == null) Refresh(true);
        if (_auto) AutoLoop();
    }

    async void AutoLoop()
    {
        if (_cts != null) return;
        var cts = _cts = new CancellationTokenSource();
        try
        {
            while (!cts.IsCancellationRequested)
            {
                await Task.Delay(10_000, cts.Token);
                if (!IsVisible || Parent == null) break; // страница скрыта — не опрашиваем
                Refresh(true);
            }
        }
        catch (OperationCanceledException) { }
        if (_cts == cts) _cts = null;
    }

    async void Refresh(bool scan)
    {
        if (scan) await Task.Run(WlanApi.Scan);
        // драйверу нужно 2–4 с на сканирование; сначала показываем то, что уже есть
        _snap = await Task.Run(WlanApi.Read);
        Render();
        if (scan && OperatingSystem.IsWindows())
        {
            await Task.Delay(3500);
            _snap = await Task.Run(WlanApi.Read);
            Render();
        }
    }

    static IBrush SignalColor(int rssi) => rssi >= -55 ? Ui.Green : rssi >= -67 ? Ui.Yellow : rssi >= -75 ? Ui.Orange : Ui.Red;
    static string SignalText(int rssi) => rssi >= -55 ? "отличный" : rssi >= -67 ? "хороший" : rssi >= -75 ? "слабый" : "очень слабый";

    void Render()
    {
        var s = _snap;
        if (s == null) return;
        _updated.Text = $"обновлено {Fmt.Time(DateTime.Now)} · сетей: {s.Networks.Count}";
        _error.Text = s.Error ?? "";
        _error.IsVisible = s.Error != null;
        _current.Children.Clear();
        if (s.Current is { } c)
        {
            var mine = s.Networks.FirstOrDefault(n => n.Bssid == c.Bssid);
            _current.Children.Add(Ui.Kv("Сеть", c.Ssid.Length > 0 ? c.Ssid : c.Profile, mono: false));
            _current.Children.Add(Ui.Kv("BSSID", c.Bssid + (Oui.Vendor(c.Bssid) is { } v ? $"  ({v})" : "")));
            if (mine != null)
            {
                _current.Children.Add(Ui.Kv("Сигнал", $"{mine.Rssi} дБм — {SignalText(mine.Rssi)} (качество {c.Quality}%)", mono: false, color: SignalColor(mine.Rssi)));
                _current.Children.Add(Ui.Kv("Канал", $"{mine.Channel} ({WlanApi.Band(mine.FreqMhz)}, {mine.FreqMhz} МГц), ширина {mine.WidthMhz} МГц", mono: false));
            }
            else _current.Children.Add(Ui.Kv("Качество сигнала", $"{c.Quality}%", mono: false));
            _current.Children.Add(Ui.Kv("Стандарт", mine?.Phy is { } ph && ph != "—" ? ph : c.Phy, mono: false));
            _current.Children.Add(Ui.Kv("Скорость", $"приём {c.RxMbps} Мбит/с, передача {c.TxMbps} Мбит/с", mono: false));
            _current.Children.Add(Ui.Kv("Защита", $"{c.Auth}, {c.Cipher}", mono: false));
            _current.Children.Add(Ui.Kv("Адаптер", c.Interface, mono: false));
            var same = mine == null ? 0 : s.Networks.Count(n => !n.Mine && n.Channel == mine.Channel);
            if (mine != null && same > 0)
                _current.Children.Add(Ui.Caption($"На канале {mine.Channel} ещё {Fmt.Plural(same, "сеть", "сети", "сетей")}. " +
                    (mine.FreqMhz < 3000 ? "В 2,4 ГГц лучше использовать каналы 1, 6 или 11 и подключаться к 5 ГГц, если роутер умеет." : "")));
        }
        else _current.Children.Add(Ui.Text(OperatingSystem.IsWindows() ? "Нет подключения к Wi-Fi" : "Wi-Fi анализатор работает в Windows", 13, Ui.Secondary));

        _table.SetRows(s.Networks.Select(n => new Table.Row(
            Ui.Text(n.Mine ? "★" : "", 12, Ui.Accent),
            Table.Cell2(n.Ssid.Length > 0 ? n.Ssid : "(скрытая сеть)", Oui.Vendor(n.Bssid) ?? "", color: n.Ssid.Length > 0 ? null : Ui.Secondary),
            Table.Cell(n.Bssid, Ui.Secondary, mono: true, size: 12),
            Table.Cell($"{n.Rssi} дБм", SignalColor(n.Rssi), mono: true),
            Table.Cell($"{n.Channel} · {WlanApi.Band(n.FreqMhz).Replace(" ГГц", "")}", mono: true),
            Table.Cell($"{n.WidthMhz}", mono: true),
            Table.Cell(n.Phy, Ui.Secondary),
            Table.Cell(n.Security, n.Security is "Открытая" or "WEP" ? Ui.Red : n.Security == "WPA" ? Ui.Orange : null)) { Tall = true }));
        RenderChart();
    }

    void RenderChart()
    {
        var five = _band.Selected == 1;
        _chart24.IsVisible = !five;
        _chart5.IsVisible = five;
        var nets = (_snap?.Networks ?? []).Where(n => five ? n.FreqMhz is >= 4900 and < 5925 : n.FreqMhz < 3000)
            .Select(n => new ChannelChart.Net(n.Ssid, n.Channel, n.WidthMhz, n.Rssi, n.Mine)).ToList();
        (five ? _chart5 : _chart24).Set(nets, five);
    }

    public override RichReport? Rich()
    {
        var s = _snap;
        if (s == null || (s.Networks.Count == 0 && s.Current == null)) return null;
        var r = new RichReport(s.Current is { } cur ? $"Сеть {cur.Ssid}" : "");
        if (s.Current is { } c)
        {
            var mine = s.Networks.FirstOrDefault(n => n.Mine);
            r.Metrics(new List<RMetric?>
            {
                mine != null ? new RMetric("Сигнал", $"{mine.Rssi} dBm", R.Signal(mine.Rssi), $"качество {c.Quality} %") : new RMetric("Качество", $"{c.Quality} %"),
                mine != null ? new RMetric("Канал", $"{mine.Channel}", Note: $"{mine.WidthMhz} МГц") : null,
                new RMetric("Скорость", $"{c.RxMbps} / {c.TxMbps} Мбит/с", Note: "приём / передача"),
                new RMetric("Стандарт", c.Phy), new RMetric("Защита", c.Auth),
            }.OfType<RMetric>());
        }
        if (s.Networks.Count > 0)
        {
            r.Heading("Сети вокруг", $"Найдено: {s.Networks.Count}");
            var chans = s.Networks.Select(n => n.Channel).Distinct().Order().ToList();
            r.Chart(new RChart("Сетей на канале", "шт.", [new RSeries("", chans.Select(ch => (double?)s.Networks.Count(n => n.Channel == ch)).ToList())])
                { XLabels = chans.Select(ch => $"{ch}").ToList(), Bars = true });
            r.Table(["Сеть", "BSSID", ">Сигнал", ">Канал", ">Ширина", "Стандарт", "Защита"], s.Networks.OrderByDescending(n => n.Rssi).Select(n => new[]
            {
                R.C((n.Ssid.Length > 0 ? n.Ssid : "(скрытая)") + (n.Mine ? " ●" : ""), n.Mine ? RTone.Accent : RTone.Plain), R.C(n.Bssid, mono: true),
                R.C($"{n.Rssi} dBm", R.Signal(n.Rssi)), R.C($"{n.Channel}"), R.C($"{n.WidthMhz} МГц"), R.C(n.Phy), R.C(n.Security),
            }));
        }
        return r;
    }
}

// ---------------------------------------------------------------- Сканер LAN

public static class Arp
{
    /// <summary>Таблица ARP системы: IP → MAC (без широковещательных и multicast-записей).</summary>
    public static Dictionary<string, string> Read()
    {
        var res = new Dictionary<string, string>();
        var r = OperatingSystem.IsWindows() ? Shell.Run("arp", ["-a"], 8000) : Shell.Run("/usr/sbin/arp", ["-an"], 8000);
        foreach (Match m in Regex.Matches(r.Out, @"(\d{1,3}(?:\.\d{1,3}){3})\)?\s+(?:at\s+)?([0-9a-fA-F]{1,2}(?:[:-][0-9a-fA-F]{1,2}){5})"))
        {
            var mac = Oui.Normalize(m.Groups[2].Value);
            if (mac is "ff:ff:ff:ff:ff:ff" or "00:00:00:00:00:00" || mac.StartsWith("01:00:5e") || mac.StartsWith("33:33")) continue;
            res[m.Groups[1].Value] = mac;
        }
        return res;
    }
}

/// <summary>Имя компьютера Windows по NetBIOS (UDP 137, запрос NBSTAT).</summary>
public static class NetBios
{
    static readonly byte[] Query =
    [
        0x13, 0x37, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x20, 0x43, 0x4B, .. Enumerable.Repeat((byte)0x41, 30), 0x00,
        0x00, 0x21, 0x00, 0x01,
    ];

    public static async Task<string?> NameAsync(string ip, int timeoutMs = 800)
    {
        try
        {
            using var udp = new UdpClient();
            await udp.SendAsync(Query, Query.Length, new IPEndPoint(IPAddress.Parse(ip), 137));
            using var cts = new CancellationTokenSource(timeoutMs);
            var r = await udp.ReceiveAsync(cts.Token);
            var b = r.Buffer;
            // заголовок 12 + имя 34 + тип/класс/TTL/длина 10 → число имён
            var off = 12 + 34 + 10;
            if (b.Length <= off) return null;
            int count = b[off];
            for (var i = 0; i < count; i++)
            {
                var p = off + 1 + i * 18;
                if (p + 18 > b.Length) break;
                var name = Encoding.ASCII.GetString(b, p, 15).Trim();
                var suffix = b[p + 15];
                var group = (b[p + 16] & 0x80) != 0;
                if (suffix == 0x00 && !group && name.Length > 0) return name;
            }
        }
        catch { }
        return null;
    }
}

public sealed class LanTool : ToolView
{
    public sealed class Host
    {
        public string Ip = "";
        public long Num;
        public double? Ms;
        public string? Mac, Name, Tag;
        public string Key => Mac ?? Ip;
    }

    /// <summary>Устройство, которое уже встречалось в сети (ключ — MAC).</summary>
    public sealed class Known
    {
        public string Key = "", Ip = "";
        public string? Mac, Name;
        public DateTime First, Last;
        /// <summary>Своё имя, заметка и тип, заданные вручную (хранятся только на этом компьютере).</summary>
        public string? Label, Note, Kind;
        public string? Display => Label ?? Name;
    }

    readonly TextBox _subnet = Ui.Field("подсеть, например 192.168.1.0/24", "", 220);
    readonly Ui.RunButton _run;
    readonly ProgressBar _progress = new() { Minimum = 0, Maximum = 1, Height = 6 };
    readonly TextBlock _status = Ui.Caption("");
    readonly Button _historyButton;
    readonly Table _table = new(["IP-адрес", "Имя", "MAC", "Производитель", "Ответ"],
        ["130", "*", "150", "*", "80"], "Нажмите «Сканировать», чтобы найти устройства в сети");
    readonly List<Host> _hosts = new();
    readonly Dictionary<string, Known> _history;
    readonly HashSet<string> _newKeys = new();
    CancellationTokenSource? _cts;
    int _done, _total;
    string? _selfIp, _gateway;

    // ---- для карты сети
    public IReadOnlyList<Host> Hosts => _hosts;
    public IReadOnlyDictionary<string, Known> History => _history;
    public string? Gateway => _gateway;
    public string? SelfIp => _selfIp;
    public string Subnet => _subnet.Text ?? "";
    public bool Scanning => _cts != null;
    public bool IsNew(string key) => _newKeys.Contains(key);
    /// <summary>Список устройств или история изменились.</summary>
    public event Action? Changed;
    public void Scan() { if (_cts == null) Start(); }
    public void Scan(string subnet) { if (_cts == null) { _subnet.Text = subnet; Start(); } }
    public void Stop() => _cts?.Cancel();
    public string? Label(string? mac) => mac != null && _history.TryGetValue(mac, out var k) ? k.Label : null;
    public string? Note(string? mac) => mac != null && _history.TryGetValue(mac, out var k) ? k.Note : null;

    public LanTool()
    {
        _history = Prefs.List<Known>("lan.history").ToDictionary(k => k.Key);
        _run = new Ui.RunButton("Сканировать", "Стоп", Start, () => _cts?.Cancel());
        _subnet.OnEnter(Start);
        _historyButton = Ui.Button("История", ShowHistory, MaterialIconKind.History);
        var top = Ui.V(10, Ui.Row(8, Ui.H(8, Ui.Caption("Сеть"), _subnet), _historyButton, _run), _progress, _status, WatchRow());
        top.Margin = new Thickness(0, 0, 0, 12);
        DockPanel.SetDock(top, Dock.Top);
        var hint = Ui.Caption("Узлы ищутся ping-опросом всей подсети; устройства, которые не отвечают на ping, находятся по ARP-таблице. Двойной щелчок по строке — своё имя, тип и заметка, правый клик — действия с устройством.");
        hint.Margin = new Thickness(0, 10, 0, 0);
        DockPanel.SetDock(hint, Dock.Bottom);
        Content = new DockPanel { Children = { top, hint, _table } };
        UpdateHistoryButton();
    }

    /// <summary>«Сообщать о новых устройствах»: расписание и состояние.</summary>
    static Control WatchRow()
    {
        var label = Ui.Text("Сообщать о новых устройствах", 13); label.VerticalAlignment = VerticalAlignment.Center;
        var box = Ui.Combo(LanWatch.Schedules.Select(LanWatch.Title), Array.IndexOf(LanWatch.Schedules, LanWatch.Every), i => LanWatch.Change(LanWatch.Schedules[i]), 160);
        ToolTip.SetTip(box, "Программа сама проверяет сеть и сообщает о незнакомых устройствах. Работает, пока программа открыта или включена работа в фоне.");
        var status = Ui.Text("", 12, Ui.Secondary); status.VerticalAlignment = VerticalAlignment.Center;
        var follow = Ui.Button("Следить за этой сетью", LanWatch.Follow);
        void Refresh() { status.Text = LanWatch.Status; status.Foreground = LanWatch.Elsewhere ? Ui.Orange : Ui.Secondary; follow.IsVisible = LanWatch.Elsewhere; }
        LanWatch.Changed += Refresh; Refresh();
        return Ui.H(10, label, box, status, follow);
    }

    public override void Shown() { if (string.IsNullOrEmpty(_subnet.Text)) Detect(); }

    void Detect()
    {
        var p = NetInfo.PrimarySubnet();
        _gateway = NetInfo.Gateway();
        if (p == null) { _status.Text = "Нет IPv4-подключения"; return; }
        _selfIp = p.Value.Ip;
        var v = IPv4.Parse(p.Value.Ip)!.Value;
        // Слишком большие сети режем до /22 вокруг своего адреса (1022 узла)
        var prefix = Math.Max(p.Value.Prefix, 22);
        _subnet.Text = $"{IPv4.Str(v & IPv4.Mask(prefix))}/{prefix}";
        _status.Text = $"Ваш адрес {p.Value.Ip}/{p.Value.Prefix}" + (p.Value.Prefix < 22 ? " (сеть больше /22 — сканируем /22 вокруг вашего адреса)" : "");
    }

    async void Start()
    {
        if (string.IsNullOrWhiteSpace(_subnet.Text)) Detect();
        var parts = (_subnet.Text ?? "").Trim().Split('/');
        var baseIp = IPv4.Parse(parts[0]);
        if (baseIp == null || parts.Length != 2 || !int.TryParse(parts[1], out var prefix) || prefix is < 16 or > 30)
        {
            _status.Text = "Укажите подсеть вида 192.168.1.0/24 (от /16 до /30)";
            return;
        }
        var net = baseIp.Value & IPv4.Mask(prefix);
        long first = net + 1, last = (net | (~IPv4.Mask(prefix) & 0xFFFFFFFFL)) - 1;
        if (last - first > 4094) { _status.Text = "Слишком большая сеть: не больше 4094 адресов"; return; }
        _cts?.Cancel();
        var cts = _cts = new CancellationTokenSource();
        _hosts.Clear();
        _done = 0; _total = (int)(last - first + 1);
        _gateway ??= NetInfo.Gateway();
        _selfIp ??= NetInfo.PrimarySubnet()?.Ip;
        Render();
        _run.SetRunning(true);
        _status.Text = $"Опрос {_total} адресов…";
        var sw = Stopwatch.StartNew();
        using var sem = new SemaphoreSlim(128);
        var lastRender = DateTime.UtcNow;
        var tasks = new List<Task>();
        for (var n = first; n <= last; n++)
        {
            var num = n;
            tasks.Add(Task.Run(async () =>
            {
                await sem.WaitAsync();
                try
                {
                    if (cts.IsCancellationRequested) return;
                    var ip = IPv4.Str(num);
                    var r = await Icmp.SendAsync(IPAddress.Parse(ip), 800);
                    var ok = Icmp.Reached(r.Status);
                    Ui.Post(() =>
                    {
                        if (_cts != cts) return;
                        _done++;
                        if (ok) Add(new Host { Ip = ip, Num = num, Ms = r.Ms });
                        if (ok || (DateTime.UtcNow - lastRender).TotalMilliseconds > 200) { lastRender = DateTime.UtcNow; Render(); }
                    });
                }
                finally { sem.Release(); }
            }));
        }
        await Task.WhenAll(tasks);
        await Task.Delay(100);
        if (_cts != cts) return;
        // ARP-таблица: MAC найденных узлов и устройства, которые не отвечают на ping
        _status.Text = "Чтение ARP-таблицы и имён устройств…";
        var arp = await Task.Run(Arp.Read);
        foreach (var (ip, mac) in arp)
        {
            var num = IPv4.Parse(ip);
            if (num == null || num < first || num > last) continue;
            var h = _hosts.FirstOrDefault(x => x.Ip == ip);
            if (h == null) Add(h = new Host { Ip = ip, Num = num.Value });
            h.Mac = mac;
        }
        // свой компьютер
        var self = _hosts.FirstOrDefault(h => h.Ip == _selfIp);
        if (self == null && _selfIp != null && IPv4.Parse(_selfIp) is { } sn && sn >= first && sn <= last) Add(self = new Host { Ip = _selfIp, Num = sn });
        if (self != null) self.Mac ??= NetInfo.Primary()?.Mac is { Length: > 0 } m ? m : null;
        foreach (var h in _hosts)
            h.Tag = h.Ip == _selfIp ? "этот компьютер" : h.Ip == _gateway ? "шлюз" : null;
        Render();
        // Имена: обратный DNS, затем NetBIOS (компьютеры Windows)
        await Task.WhenAll(_hosts.ToList().Select(async h =>
        {
            var name = await DnsClient.ReverseLookupAsync(h.Ip, 2000) ?? await NetBios.NameAsync(h.Ip);
            if (name != null) Ui.Post(() => { h.Name = name; });
        }));
        await Task.Delay(50);
        if (_cts != cts) return;
        Remember();
        IPPlan.Observe(_hosts.Select(h => (h.Ip, h.Mac, h.Name)));
        _status.Text = $"Найдено устройств: {_hosts.Count} за {sw.Elapsed.TotalSeconds.F(1)} с" +
                       (_newKeys.Count > 0 ? $" · новых: {_newKeys.Count}" : "");
        _cts = null;
        _run.SetRunning(false);
        Render();
    }

    void Add(Host h)
    {
        _hosts.Add(h);
        _hosts.Sort((a, b) => a.Num.CompareTo(b.Num));
    }

    /// <summary>Первое сканирование только наполняет историю; дальше незнакомые устройства помечаются «Новое».</summary>
    void Remember()
    {
        var firstRun = _history.Count == 0;
        var now = DateTime.Now;
        foreach (var h in _hosts)
        {
            if (h.Ip == _selfIp || h.Mac == null) continue;
            var name = h.Name ?? (h.Tag == "шлюз" ? null : h.Tag);
            if (_history.TryGetValue(h.Key, out var old))
            {
                old.Ip = h.Ip; old.Name = name ?? old.Name; old.Last = now;
            }
            else
            {
                _history[h.Key] = new Known { Key = h.Key, Ip = h.Ip, Mac = h.Mac, Name = name, First = now, Last = now };
                if (!firstRun) _newKeys.Add(h.Key);
            }
        }
        SaveHistory();
    }

    /// <summary>Устройства, найденные в фоне: обновляет историю и возвращает незнакомые. mark — отметить их «Новое».</summary>
    public async Task<List<Known>> Absorb(List<KeyValuePair<string, string>> list, bool mark)
    {
        var names = (await Task.WhenAll(list.Where(x => !_history.ContainsKey(x.Value)).DistinctBy(x => x.Value)
            .Select(async x => (x.Value, Name: await DnsClient.ReverseLookupAsync(x.Key, 2000) ?? await NetBios.NameAsync(x.Key))))).ToDictionary(x => x.Value, x => x.Name);
        var now = DateTime.Now;
        var fresh = new List<Known>();
        foreach (var (ip, mac) in list)
        {
            if (_history.TryGetValue(mac, out var old)) { old.Ip = ip; old.Last = now; continue; }
            fresh.Add(_history[mac] = new Known { Key = mac, Ip = ip, Mac = mac, Name = names.GetValueOrDefault(mac), First = now, Last = now });
            if (mark) _newKeys.Add(mac);
        }
        IPPlan.Observe(list.Select(x => (x.Key, (string?)x.Value, names.GetValueOrDefault(x.Value))));
        SaveHistory();
        Render();
        return fresh;
    }

    void SaveHistory()
    {
        Prefs.SetList("lan.history", _history.Values.ToList());
        UpdateHistoryButton();
    }

    // ---------- Резервная копия ----------

    public List<Backup.Device> BackupDevices() => _history.Values
        .Select(k => new Backup.Device(Backup.Mac(k.Mac) ?? "", k.Ip, k.Name ?? "", k.Label, k.Note, DeviceKinds.Parse(k.Kind), k.First, k.Last)).ToList();

    /// <summary>Устройства из резервной копии: имя, заметка и тип берутся из файла, если они там есть.</summary>
    public string Merge(List<Backup.Device> list)
    {
        int added = 0, updated = 0, same = 0, noMac = 0;
        foreach (var d in list)
        {
            if (!CanEdit(d.Mac)) { noMac++; continue; }
            var kind = d.Kind?.Key();
            if (_history.TryGetValue(d.Mac, out var k))
            {
                var next = (d.Label ?? k.Label, d.Note ?? k.Note, kind ?? k.Kind);
                if (next == (k.Label, k.Note, k.Kind)) { same++; continue; }
                (k.Label, k.Note, k.Kind) = next;
                updated++;
            }
            else
            {
                _history[d.Mac] = new Known { Key = d.Mac, Ip = d.Ip, Mac = d.Mac, Name = d.Name.Length > 0 ? d.Name : null, First = d.First, Last = d.Last, Label = d.Label, Note = d.Note, Kind = kind };
                added++;
            }
        }
        SaveHistory();
        Render();
        return Backup.Summary(added, updated, same, noMac);
    }

    void UpdateHistoryButton() => ToolTip.SetTip(_historyButton, $"Известных устройств: {_history.Count}");

    void Render()
    {
        _progress.Value = _total == 0 ? 0 : (double)_done / _total;
        if (_cts != null && _done < _total) _status.Text = $"Опрошено {_done} из {_total}, найдено {_hosts.Count}";
        _table.SetRows(_hosts.Select(h =>
        {
            var isNew = _newKeys.Contains(h.Key);
            var vendor = Oui.Describe(h.Mac);
            var label = Label(h.Mac);
            var note = Note(h.Mac);
            var nameCell = Ui.H(6, Ui.Text(label ?? h.Name ?? "", 13, weight: label != null ? FontWeight.SemiBold : FontWeight.Normal),
                label != null && !string.IsNullOrEmpty(h.Name) ? Ui.Text(h.Name, 12, Ui.Secondary) : null,
                note != null ? Ui.Icon(MaterialIconKind.NoteTextOutline, 14, Ui.Secondary).Also(i => ToolTip.SetTip(i, note)) : null,
                h.Tag != null ? Badge(h.Tag, Ui.AccentDark) : null,
                isNew ? Badge("Новое", new SolidColorBrush(Color.Parse("#8A5A00"))) : null);
            return new Table.Row(
                Table.Cell(h.Ip, mono: true),
                nameCell,
                Table.Cell(h.Mac ?? "—", h.Mac == null ? Ui.Secondary : null, mono: true, size: 12),
                Table.Cell(vendor, Ui.Secondary),
                Table.Cell(h.Ms is { } ms ? Fmt.Ms(ms) : "ARP", Ui.Secondary, mono: true))
            {
                ContextMenu = WithEdit(ToolRouter.DeviceMenu(this, h.Ip, h.Mac, label ?? h.Name), h.Mac, h.Ip, h.Name),
                OnDoubleClick = CanEdit(h.Mac) ? _ => EditDevice(h.Mac!, h.Ip, h.Name) : null,
            };
        }));
        Changed?.Invoke();
    }

    static bool CanEdit(string? mac) =>
        mac != null && Regex.IsMatch(mac, "^([0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}$") && mac != "00:00:00:00:00:00";

    /// <summary>Добавляет в меню устройства пункт «Имя, заметка и тип…».</summary>
    public ContextMenu WithEdit(ContextMenu m, string? mac, string ip, string? hostname, Action? saved = null, Window? owner = null)
    {
        if (!CanEdit(mac)) return m;
        var mi = new MenuItem { Header = "Имя, заметка и тип…", Icon = Ui.Icon(MaterialIconKind.Pencil, 16) };
        mi.Click += (_, _) => EditDevice(mac!, ip, hostname, saved, owner);
        m.Items.Insert(0, mi);
        m.Items.Insert(1, new Separator());
        return m;
    }

    /// <summary>Окно «Своё имя, тип и заметка» для устройства (запись в истории создаётся, если её ещё нет).</summary>
    public void EditDevice(string mac, string ip, string? hostname, Action? saved = null, Window? owner = null)
    {
        if (!_history.TryGetValue(mac, out var k))
        {
            var now = DateTime.Now;
            k = new Known { Key = mac, Ip = ip, Mac = mac, Name = hostname, First = now, Last = now };
        }
        var label = Ui.Field("например, Принтер бухгалтерии", k.Label ?? "", mono: false);
        var kinds = new[] { "Определять автоматически" }.Concat(DeviceKinds.All.Select(x => x.Single())).ToList();
        var current = DeviceKinds.Parse(k.Kind) is { } ck ? Array.IndexOf(DeviceKinds.All, ck) + 1 : 0;
        var kindBox = Ui.Combo(kinds, current, _ => { }, 280);
        var note = new TextBox
        {
            Text = k.Note ?? "", Watermark = "где стоит, кто отвечает, инвентарный номер…", AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap, MinHeight = 70, MaxHeight = 140, MaxLength = 500,
        };
        label.MaxLength = 80;
        var w = new Window
        {
            Title = "Устройство", Width = 540, SizeToContent = SizeToContent.Height, CanResize = false,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, Background = new SolidColorBrush(Color.Parse("#15191E")),
        };
        void Save()
        {
            static string? Clean(string? s, int max) { var t = (s ?? "").Trim(); return t.Length == 0 ? null : t.Length > max ? t[..max] : t; }
            k.Label = Clean(label.Text, 80);
            k.Note = Clean(note.Text, 500);
            k.Kind = kindBox.SelectedIndex > 0 ? DeviceKinds.All[kindBox.SelectedIndex - 1].Key() : null;
            _history[mac] = k;
            SaveHistory();
            Render();
            saved?.Invoke();
            w.Close();
        }
        var save = Ui.Button("Сохранить", Save, accent: true);
        var cancel = Ui.Button("Отмена", () => w.Close());
        Control Line(string key, Control c) => new Grid { ColumnDefinitions = new("120,*"), Children = { Ui.Text(key, 13, Ui.Secondary).Also(t => t.VerticalAlignment = VerticalAlignment.Center), c.Also(x => Grid.SetColumn(x, 1)) } };
        var buttons = Ui.H(8, cancel, save);
        buttons.HorizontalAlignment = HorizontalAlignment.Right;
        w.Content = Ui.V(10,
            Ui.Headline("Устройство"),
            Ui.Kv("MAC", mac, 120), Ui.Kv("Последний IP", k.Ip, 120),
            Ui.Kv("Производитель", Oui.Describe(mac) is { Length: > 0 } v ? v : "—", 120, mono: false),
            Ui.Kv("Имя в сети", hostname ?? k.Name ?? "—", 120),
            Line("Своё имя", label), Line("Тип", kindBox), Line("Заметка", note),
            Ui.Caption("Имя, тип и заметка видны в сканере LAN, на карте сети и в отчётах. Хранятся только на этом компьютере."),
            buttons).Also(v => v.Margin = new Thickness(18));
        label.OnEnter(Save);
        if ((owner ?? TopLevel.GetTopLevel(this) as Window ?? MainWindow.Instance) is { } o) w.ShowDialog(o); else w.Show();
    }

    static Border Badge(string text, IBrush bg) => new()
    {
        Background = bg, CornerRadius = new CornerRadius(5), Padding = new Thickness(6, 1),
        Child = Ui.Text(text, 11, Brushes.White, FontWeight.SemiBold),
    };

    void ShowHistory()
    {
        var w = new Window
        {
            Title = "История устройств", Width = 820, Height = 520, WindowStartupLocation = WindowStartupLocation.CenterOwner,
            Background = new SolidColorBrush(Color.Parse("#15191E")),
        };
        var table = new Table(["Имя", "IP", "MAC", "Производитель", "Впервые", "Последний раз", ""],
            ["*", "120", "140", "*", "110", "110", "34"], "История пуста: запустите сканирование");
        void Fill()
        {
            table.SetRows(_history.Values.OrderByDescending(k => k.Last).Select(k =>
            {
                var del = new Button { Content = Ui.Icon(MaterialIconKind.TrashCanOutline, 15, Ui.Secondary), Background = Brushes.Transparent, Padding = new Thickness(4) };
                ToolTip.SetTip(del, "Забыть устройство");
                del.Click += (_, _) => { _history.Remove(k.Key); _newKeys.Remove(k.Key); SaveHistory(); Fill(); Render(); };
                var nameCell = Ui.H(6, Ui.Text(k.Display ?? "—", 13, k.Display == null ? Ui.Secondary : null, k.Label != null ? FontWeight.SemiBold : FontWeight.Normal),
                    k.Note != null ? Ui.Icon(MaterialIconKind.NoteTextOutline, 14, Ui.Secondary).Also(i => ToolTip.SetTip(i, k.Note)) : null);
                return new Table.Row(
                    nameCell,
                    Table.Cell(k.Ip, mono: true),
                    Table.Cell(k.Mac ?? "—", mono: true, size: 12),
                    Table.Cell(Oui.Describe(k.Mac), Ui.Secondary),
                    Table.Cell(Fmt.DateTimeShort(k.First), Ui.Secondary),
                    Table.Cell(Fmt.DateTimeShort(k.Last), Ui.Secondary),
                    del)
                {
                    ContextMenu = WithEdit(ToolRouter.DeviceMenu(this, k.Ip, k.Mac, k.Display), k.Mac, k.Ip, k.Name, Fill, w),
                    OnDoubleClick = CanEdit(k.Mac) ? _ => EditDevice(k.Mac!, k.Ip, k.Name, Fill, w) : null,
                };
            }));
        }
        Fill();
        var clear = Ui.Button("Очистить историю", () => { _history.Clear(); _newKeys.Clear(); SaveHistory(); Fill(); Render(); }, MaterialIconKind.DeleteSweep);
        var head = Ui.Row(10, Ui.Caption("Устройства, найденные при прошлых сканированиях. Двойной щелчок — своё имя, тип и заметка. Очистка истории удаляет и их."), clear);
        head.Margin = new Thickness(0, 0, 0, 10);
        DockPanel.SetDock(head, Dock.Top);
        w.Content = new DockPanel { Margin = new Thickness(16), Children = { head, table } };
        if (TopLevel.GetTopLevel(this) is Window owner) w.ShowDialog(owner); else w.Show();
    }

    public override RichReport? Rich()
    {
        if (_hosts.Count == 0) return null;
        var r = new RichReport($"Подсеть {_subnet.Text}");
        var newCount = _hosts.Count(h => _newKeys.Contains(h.Key));
        r.Metrics(new RMetric("Устройств", $"{_hosts.Count}"), new RMetric("Новых", $"{newCount}", newCount > 0 ? RTone.Warn : RTone.Muted),
            new RMetric("Известно за всё время", $"{_history.Count}"));
        r.Text(_status.Text);
        var vendors = _hosts.GroupBy(h => Oui.Describe(h.Mac) is { Length: > 0 } v ? v : "Неизвестно").Select(g => (g.Key, g.Count()))
            .OrderByDescending(x => x.Item2).Take(10).ToList();
        if (vendors.Count > 1)
            r.Chart(new RChart("Производители", "шт.", [new RSeries("", vendors.Select(v => (double?)v.Item2).ToList())])
                { XLabels = vendors.Select(v => v.Key.Length > 14 ? v.Key[..14] : v.Key).ToList(), Bars = true });
        var withNotes = _hosts.Any(h => Note(h.Mac) != null);
        string[] head = withNotes ? ["IP", "Имя", "MAC", "Производитель", ">Отклик", "Отметка", "Заметка"] : ["IP", "Имя", "MAC", "Производитель", ">Отклик", "Отметка"];
        r.Table(head, _hosts.Select(h =>
        {
            var row = new List<RCell>
            {
                R.C(h.Ip, mono: true), R.C(string.Join("\n", new[] { h.Tag, Label(h.Mac) ?? h.Name }.Where(x => !string.IsNullOrEmpty(x)))), R.C(h.Mac ?? "—", mono: true),
                R.C(Oui.Describe(h.Mac) ?? ""), R.C(R.Ms(h.Ms), R.Latency(h.Ms)),
                R.C(_newKeys.Contains(h.Key) ? "новое" : "", _newKeys.Contains(h.Key) ? RTone.Warn : RTone.Plain),
            };
            if (withNotes) row.Add(R.C(Note(h.Mac) ?? "", RTone.Muted));
            return row.ToArray();
        }));
        return r;
    }
}

// ---------------------------------------------------------------- Сервисы в сети (mDNS + SSDP)

public static class ServiceTypes
{
    public static readonly string[] Seed =
    [
        "_http._tcp", "_https._tcp", "_ssh._tcp", "_sftp-ssh._tcp", "_smb._tcp", "_afpovertcp._tcp",
        "_ipp._tcp", "_ipps._tcp", "_printer._tcp", "_pdl-datastream._tcp", "_uscan._tcp", "_scanner._tcp",
        "_airplay._tcp", "_raop._tcp", "_googlecast._tcp", "_spotify-connect._tcp", "_hap._tcp",
        "_homekit._tcp", "_companion-link._tcp", "_device-info._tcp", "_workstation._tcp", "_rfb._tcp",
        "_adisk._tcp", "_nfs._tcp", "_ftp._tcp", "_webdav._tcp", "_daap._tcp", "_matter._tcp",
        "_meshcop._udp", "_mqtt._tcp", "_home-assistant._tcp", "_hue._tcp", "_sonos._tcp", "_esphomelib._tcp",
        "_rdlink._tcp", "_sleep-proxy._udp", "_amzn-wplay._tcp", "_androidtvremote2._tcp",
    ];

    static readonly Dictionary<string, string> Names = new()
    {
        ["_http"] = "Веб (HTTP)", ["_https"] = "Веб (HTTPS)", ["_ssh"] = "SSH", ["_sftp-ssh"] = "SFTP", ["_smb"] = "Общие файлы (SMB)",
        ["_afpovertcp"] = "Общие файлы (AFP)", ["_ipp"] = "Принтер (IPP)", ["_ipps"] = "Принтер (IPPS)", ["_printer"] = "Принтер (LPD)",
        ["_pdl-datastream"] = "Принтер (RAW 9100)", ["_uscan"] = "Сканер (eSCL)", ["_scanner"] = "Сканер",
        ["_airplay"] = "AirPlay", ["_raop"] = "AirPlay-аудио", ["_googlecast"] = "Chromecast / Google Cast",
        ["_spotify-connect"] = "Spotify Connect", ["_hap"] = "HomeKit", ["_homekit"] = "HomeKit", ["_companion-link"] = "Устройство Apple",
        ["_device-info"] = "Сведения об устройстве", ["_workstation"] = "Компьютер", ["_rfb"] = "Экран (VNC)",
        ["_adisk"] = "Time Machine", ["_nfs"] = "NFS", ["_ftp"] = "FTP", ["_webdav"] = "WebDAV", ["_daap"] = "Медиатека iTunes",
        ["_matter"] = "Matter", ["_meshcop"] = "Thread (граничный маршрутизатор)", ["_mqtt"] = "MQTT", ["_home-assistant"] = "Home Assistant",
        ["_hue"] = "Philips Hue", ["_sonos"] = "Sonos", ["_esphomelib"] = "ESPHome", ["_rdlink"] = "Удалённый рабочий стол",
        ["_sleep-proxy"] = "Bonjour Sleep Proxy", ["_amzn-wplay"] = "Amazon Fire TV", ["_androidtvremote2"] = "Android TV",
        ["_airport"] = "AirPort", ["_touch-able"] = "Пульт Apple TV", ["_mediaremotetv"] = "Пульт Apple TV", ["_apple-mobdev2"] = "iPhone/iPad (синхронизация)",
        ["_remotepairing"] = "Устройство Apple", ["_rdp"] = "Удалённый рабочий стол (RDP)", ["_dacp"] = "Пульт iTunes",
        ["_teamviewer"] = "TeamViewer", ["_elg"] = "Elgato", ["_miio"] = "Xiaomi", ["_viziocast"] = "Vizio Cast",
    };

    public static string Title(string type)
    {
        var key = type.Split('.')[0];
        return Names.GetValueOrDefault(key, key.TrimStart('_'));
    }
}

/// <summary>Bonjour (mDNS, RFC 6762/6763): запросы «legacy unicast» с обычного порта — ответы приходят нам напрямую.</summary>
public static class Mdns
{
    public sealed record Service(string Type, string Instance, string Host, string Ip, int Port, List<string> Txt);

    static readonly IPEndPoint Group = new(IPAddress.Parse("224.0.0.251"), 5353);

    public static async Task<List<Service>> BrowseAsync(double seconds, CancellationToken ct)
    {
        var records = new List<DnsClient.Record>();
        var sockets = new List<UdpClient>();
        // отдельный сокет на каждый IPv4-интерфейс: запросы уходят во все локальные сети
        foreach (var i in NetInfo.Interfaces().Where(i => i.Up))
        foreach (var a in i.V4.Where(a => !a.StartsWith("169.254")))
        {
            try
            {
                var u = new UdpClient(new IPEndPoint(IPAddress.Parse(a), 0));
                u.Client.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastInterface, IPAddress.Parse(a).GetAddressBytes());
                u.Client.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastTimeToLive, 255);
                sockets.Add(u);
            }
            catch { }
        }
        if (sockets.Count == 0) return [];
        using var stop = CancellationTokenSource.CreateLinkedTokenSource(ct);
        stop.CancelAfter(TimeSpan.FromSeconds(seconds));
        var receivers = sockets.Select(u => Task.Run(async () =>
        {
            while (!stop.IsCancellationRequested)
            {
                try
                {
                    var r = await u.ReceiveAsync(stop.Token);
                    var m = DnsClient.ParseMessage(r.Buffer);
                    lock (records) records.AddRange(m.All);
                }
                catch (OperationCanceledException) { break; }
                catch { }
            }
        })).ToList();

        async Task Ask(string name, int type)
        {
            var q = DnsClient.BuildQuery(Random.Shared.Next(1, 0xFFFF), name, type, recursive: false, edns: false, unicastResponse: true);
            foreach (var u in sockets) { try { await u.SendAsync(q, q.Length, Group); } catch { } }
        }

        var asked = new HashSet<string>();
        async Task AskTypes(IEnumerable<string> types)
        {
            foreach (var t in types)
                if (asked.Add(t)) { await Ask(t + ".local", 12); await Task.Delay(15); }
        }

        try
        {
            await Ask("_services._dns-sd._udp.local", 12);
            await AskTypes(ServiceTypes.Seed);
            var deadline = DateTime.UtcNow.AddSeconds(seconds - 0.5);
            var round = 0;
            while (DateTime.UtcNow < deadline && !stop.IsCancellationRequested)
            {
                await Task.Delay(500, stop.Token);
                List<DnsClient.Record> snap;
                lock (records) snap = records.ToList();
                // типы, найденные через перечисление
                var types = snap.Where(r => r.Type == "PTR" && r.Name.StartsWith("_services._dns-sd._udp", StringComparison.OrdinalIgnoreCase))
                    .Select(r => r.Data.TrimEnd('.').Replace(".local", "")).Where(t => t.StartsWith('_'));
                await AskTypes(types);
                // экземпляры без SRV и хосты без адреса — спрашиваем отдельно
                if (round++ % 2 == 1)
                {
                    var srvKnown = snap.Where(r => r.Type == "SRV").Select(r => r.Name.ToLowerInvariant()).ToHashSet();
                    foreach (var inst in snap.Where(r => r.Type == "PTR" && !r.Name.StartsWith("_services")).Select(r => r.Data).Distinct())
                        if (!srvKnown.Contains(inst.ToLowerInvariant()) && asked.Add("srv:" + inst)) { await Ask(inst, 33); await Ask(inst, 16); }
                    var aKnown = snap.Where(r => r.Type == "A").Select(r => r.Name.ToLowerInvariant()).ToHashSet();
                    foreach (var host in snap.Where(r => r.Type == "SRV").Select(r => r.Data.Split(' ').Last()).Distinct())
                        if (!aKnown.Contains(host.ToLowerInvariant()) && asked.Add("a:" + host)) await Ask(host, 1);
                }
            }
        }
        catch (OperationCanceledException) { }
        try { await Task.WhenAll(receivers); } catch { }
        foreach (var u in sockets) u.Dispose();

        // Сборка: PTR тип → экземпляр, SRV экземпляр → хост:порт, A хост → IP, TXT экземпляр → строки
        List<DnsClient.Record> all;
        lock (records) all = records.ToList();
        static string K(string s) => s.TrimEnd('.').ToLowerInvariant();
        var srv = all.Where(r => r.Type == "SRV").GroupBy(r => K(r.Name)).ToDictionary(g => g.Key, g => g.First().Data);
        var txt = all.Where(r => r.Type == "TXT").GroupBy(r => K(r.Name)).ToDictionary(g => g.Key, g => g.First().Data);
        var addr = all.Where(r => r.Type == "A").GroupBy(r => K(r.Name)).ToDictionary(g => g.Key, g => g.First().Data);
        var res = new List<Service>();
        foreach (var p in all.Where(r => r.Type == "PTR" && !r.Name.StartsWith("_services", StringComparison.OrdinalIgnoreCase) && r.Name.Contains("._")).DistinctBy(r => K(r.Data)))
        {
            var type = p.Name.TrimEnd('.').Replace(".local", "");
            var instFull = p.Data.TrimEnd('.');
            var inst = instFull.EndsWith("." + type + ".local", StringComparison.OrdinalIgnoreCase) ? instFull[..^(type.Length + 7)] : instFull;
            inst = Regex.Replace(inst, @"\\(\d{3})", m => ((char)int.Parse(m.Groups[1].Value)).ToString()).Replace("\\.", ".");
            string host = "", ip = ""; int port = 0;
            if (srv.TryGetValue(K(instFull), out var s))
            {
                var parts = s.Split(' ');
                if (parts.Length >= 4) { int.TryParse(parts[2], out port); host = parts[3].TrimEnd('.'); }
                ip = addr.GetValueOrDefault(K(host), "");
            }
            var t = txt.TryGetValue(K(instFull), out var tx)
                ? Regex.Matches(tx, "\"([^\"]*)\"").Select(m => m.Groups[1].Value).Where(x => x.Length > 0).ToList() : [];
            res.Add(new Service(type, inst, host, ip, port, t));
        }
        return res;
    }
}

/// <summary>UPnP/DLNA: M-SEARCH на 239.255.255.250:1900, ответы собираем несколько секунд.</summary>
public static class Ssdp
{
    public sealed record Reply(string Ip, Dictionary<string, string> Headers);
    public sealed record Info(string Name, string Details);

    public static async Task<List<Reply>> SearchAsync(double seconds, CancellationToken ct)
    {
        var msg = Encoding.ASCII.GetBytes("M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: ssdp:all\r\nUSER-AGENT: Windows/10 UPnP/1.1 SysAdminTool/1.23\r\n\r\n");
        var res = new List<Reply>();
        var sockets = new List<UdpClient>();
        foreach (var i in NetInfo.Interfaces().Where(i => i.Up))
        foreach (var a in i.V4.Where(a => !a.StartsWith("169.254")))
        {
            try
            {
                var u = new UdpClient(new IPEndPoint(IPAddress.Parse(a), 0));
                u.Client.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastInterface, IPAddress.Parse(a).GetAddressBytes());
                u.Client.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastTimeToLive, 2);
                sockets.Add(u);
            }
            catch { }
        }
        using var stop = CancellationTokenSource.CreateLinkedTokenSource(ct);
        stop.CancelAfter(TimeSpan.FromSeconds(seconds));
        var group = new IPEndPoint(IPAddress.Parse("239.255.255.250"), 1900);
        var receivers = sockets.Select(u => Task.Run(async () =>
        {
            while (!stop.IsCancellationRequested)
            {
                try
                {
                    var r = await u.ReceiveAsync(stop.Token);
                    var text = Encoding.UTF8.GetString(r.Buffer);
                    var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                    foreach (var line in text.Split("\r\n").Skip(1))
                    {
                        var c = line.IndexOf(':');
                        if (c > 0) headers[line[..c].Trim()] = line[(c + 1)..].Trim();
                    }
                    lock (res) res.Add(new Reply(r.RemoteEndPoint.Address.ToString(), headers));
                }
                catch (OperationCanceledException) { break; }
                catch { }
            }
        })).ToList();
        // UDP теряется — повторяем запрос трижды
        for (var k = 0; k < 3 && !stop.IsCancellationRequested; k++)
        {
            foreach (var u in sockets) { try { await u.SendAsync(msg, msg.Length, group); } catch { } }
            try { await Task.Delay(400, stop.Token); } catch { break; }
        }
        try { await Task.WhenAll(receivers); } catch { }
        foreach (var u in sockets) u.Dispose();
        return res;
    }

    /// <summary>Описание устройства (XML по LOCATION). Загружаем только с того же частного адреса, что ответил.</summary>
    public static async Task<Info?> DescribeAsync(string location, string ip)
    {
        if (!Uri.TryCreate(location, UriKind.Absolute, out var u) || u.Host != ip || !IPv4.IsPrivate(ip) || u.Scheme != "http") return null;
        try
        {
            using var c = new HttpClient { Timeout = TimeSpan.FromSeconds(3) };
            var xml = await c.GetStringAsync(u);
            if (xml.Length > 200_000) return null;
            string Tag(string t) => WebUtility.HtmlDecode(Regex.Match(xml, $"<{t}>([^<]*)</{t}>").Groups[1].Value.Trim());
            var name = Tag("friendlyName");
            var parts = new[] { Tag("manufacturer"), Tag("modelName"), Tag("modelNumber") }.Where(p => p.Length > 0).Distinct();
            return name.Length == 0 ? null : new Info(name, string.Join(" · ", parts));
        }
        catch { return null; }
    }
}

public sealed class DiscoveryTool : ToolView
{
    sealed record Item(string Source, string Type, string Name, string Host, string Ip, int Port, string Details);

    readonly Ui.RunButton _run;
    readonly TextBlock _status = Ui.Caption("");
    readonly TextBox _filter = Ui.Field("Фильтр", mono: false);
    readonly Table _table = new(["Устройство / сервис", "Тип", "Адрес", "Порт", "Подробности"],
        ["*", "170", "130", "60", "1.2*"], "Нажмите «Искать», чтобы найти сервисы в локальной сети");
    readonly List<Item> _items = new();
    CancellationTokenSource? _cts;

    public DiscoveryTool()
    {
        _run = new Ui.RunButton("Искать", "Стоп", Start, () => _cts?.Cancel());
        _filter.Width = 220;
        _filter.TextChanged += (_, _) => Render();
        var top = Ui.V(10, Ui.Row(8, _status, _filter, _run));
        top.Margin = new Thickness(0, 0, 0, 12);
        DockPanel.SetDock(top, Dock.Top);
        var hint = Ui.Caption("Bonjour находит принтеры, Apple- и Google-устройства, NAS и умный дом; UPnP — роутеры, телевизоры и медиасерверы. Брандмауэр Windows может спросить разрешение для приложения — разрешите доступ в частных сетях.");
        hint.Margin = new Thickness(0, 10, 0, 0);
        DockPanel.SetDock(hint, Dock.Bottom);
        Content = new DockPanel { Children = { top, hint, _table } };
    }

    async void Start()
    {
        _cts?.Cancel();
        var cts = _cts = new CancellationTokenSource();
        _items.Clear();
        Render();
        _run.SetRunning(true);
        _status.Text = "Поиск Bonjour и UPnP…";
        var sw = Stopwatch.StartNew();
        var mdnsTask = Mdns.BrowseAsync(6, cts.Token);
        var ssdpTask = Ssdp.SearchAsync(4, cts.Token);
        try
        {
            var replies = await ssdpTask;
            // одно устройство — один LOCATION
            var byLoc = replies.GroupBy(r => r.Headers.GetValueOrDefault("LOCATION") ?? r.Ip).Select(g => g.First()).ToList();
            var described = await Task.WhenAll(byLoc.Select(async r =>
            {
                var loc = r.Headers.GetValueOrDefault("LOCATION") ?? "";
                var info = await Ssdp.DescribeAsync(loc, r.Ip);
                var server = r.Headers.GetValueOrDefault("SERVER") ?? "";
                var port = Uri.TryCreate(loc, UriKind.Absolute, out var u) ? u.Port : 0;
                return new Item("UPnP", "UPnP / SSDP", info?.Name ?? r.Ip, "", r.Ip, port, info?.Details is { Length: > 0 } d ? d : server);
            }));
            // одно устройство — одна строка UPnP (несколько LOCATION на одном IP — обычно корневое и вложенные)
            foreach (var it in described.GroupBy(d => d.Ip).Select(g => g.OrderByDescending(x => x.Name != x.Ip).First())) _items.Add(it);
            Render();
            var services = await mdnsTask;
            foreach (var s in services)
                _items.Add(new Item("Bonjour", s.Type, s.Instance, s.Host, s.Ip, s.Port, Details(s)));
        }
        catch (OperationCanceledException) { }
        _items.Sort((a, b) => string.Compare(a.Name, b.Name, StringComparison.CurrentCultureIgnoreCase));
        if (_cts == cts)
        {
            _status.Text = cts.IsCancellationRequested ? $"Остановлено · найдено {_items.Count}"
                : $"Найдено сервисов: {_items.Count(i => i.Source == "Bonjour")} Bonjour и {_items.Count(i => i.Source == "UPnP")} UPnP за {sw.Elapsed.TotalSeconds.F(1)} с";
            _cts = null;
            _run.SetRunning(false);
        }
        Render();
    }

    static string Details(Mdns.Service s)
    {
        string? Get(string k) => s.Txt.FirstOrDefault(t => t.StartsWith(k + "=", StringComparison.OrdinalIgnoreCase))?[(k.Length + 1)..];
        var parts = new[] { Get("md"), Get("model"), Get("ty"), Get("fn"), Get("product"), Get("am") }.Where(x => !string.IsNullOrEmpty(x)).Distinct().ToList();
        return string.Join(" · ", parts);
    }

    void Render()
    {
        var f = (_filter.Text ?? "").Trim();
        var list = f.Length == 0 ? _items : _items.Where(i =>
            $"{i.Name} {ServiceTypes.Title(i.Type)} {i.Ip} {i.Host} {i.Details}".Contains(f, StringComparison.CurrentCultureIgnoreCase)).ToList();
        _table.SetRows(list.Select(i =>
        {
            var scheme = i.Type.StartsWith("_https.") ? "https" : i.Type.StartsWith("_http.") || i.Source == "UPnP" ? "http" : null;
            return new Table.Row(
                Table.Cell2(i.Name, i.Host),
                Table.Cell2(i.Source == "UPnP" ? "UPnP-устройство" : ServiceTypes.Title(i.Type), i.Source == "UPnP" ? "SSDP" : i.Type),
                Table.Cell(i.Ip.Length > 0 ? i.Ip : "—", i.Ip.Length > 0 ? null : Ui.Secondary, mono: true),
                Table.Cell(i.Port > 0 ? i.Port.ToString() : "—", Ui.Secondary, mono: true),
                Table.Cell(i.Details, Ui.Secondary, size: 12))
            {
                Tall = true,
                ContextMenu = i.Ip.Length > 0 ? ToolRouter.DeviceMenu(this, i.Ip, name: i.Name, port: i.Port, scheme: scheme) : null,
            };
        }));
    }

    public override RichReport? Rich()
    {
        if (_items.Count == 0) return null;
        var r = new RichReport("Bonjour и UPnP");
        var groups = _items.GroupBy(i => i.Ip.Length > 0 ? i.Ip : i.Host).ToList();
        r.Metrics(new RMetric("Устройств", $"{groups.Count}"), new RMetric("Сервисов", $"{_items.Count}"));
        r.Text(_status.Text);
        var rows = new List<RCell[]>();
        foreach (var g in groups)
        {
            var host = g.FirstOrDefault(i => i.Host.Length > 0)?.Host ?? "";
            var k = 0;
            foreach (var s in g.OrderBy(i => i.Type))
                rows.Add([R.C(k++ == 0 ? g.Key + (host.Length == 0 || host == g.Key ? "" : "\n" + host) : "", mono: true),
                    R.C(s.Source == "UPnP" ? "UPnP" : ServiceTypes.Title(s.Type), RTone.Accent), R.C(s.Name), R.C(s.Port > 0 ? $"{s.Port}" : "—"),
                    R.C(s.Source, RTone.Muted), R.C(s.Details)]);
        }
        r.Table(["Устройство", "Сервис", "Имя", ">Порт", "Источник", "Подробности"], rows);
        return r;
    }
}
