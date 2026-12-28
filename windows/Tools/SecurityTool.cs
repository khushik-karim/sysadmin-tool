using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Media;
using Material.Icons;
using SysAdminTool.Core;

namespace SysAdminTool.Tools;

/// <summary>Проверка безопасности: опасные службы у устройств сети и ошибки в сохранённых настройках.</summary>
public sealed class SecurityTool : ToolView
{
    public sealed class Device
    {
        public string Host = "", Name = "", Mac = "";
        public List<SecurityFinding> Findings = [];
        public int Worst => Findings.Count == 0 ? -1 : Findings.Max(f => f.Level);
        public long Order => IPv4.Parse(Host) ?? long.MaxValue;
        public string Title => Name.Length > 0 ? Name : Host;
        public string Full => Name.Length > 0 ? $"{Name} ({Host})" : Host;
    }

    public static readonly string[] Levels = ["К сведению", "Внимание", "Опасно"];
    readonly CheckBox _net, _configs;
    readonly Ui.RunButton _run;
    readonly ProgressBar _progress = new() { Minimum = 0, Maximum = 1, Height = 6, IsVisible = false };
    readonly TextBlock _status = Ui.Caption(""), _notesText = Ui.Text("", 12.5, Ui.Secondary, wrap: true), _verdict = Ui.Headline("");
    readonly StatCard _bad = new("Опасно"), _warn = new("Внимание"), _info = new("К сведению"), _total = new("Устройств");
    readonly Grid _stats;
    readonly StackPanel _list = Ui.V(12);
    readonly List<Device> _devices = [];
    readonly List<string> _notes = [];
    readonly List<SecurityHistory.Ignored> _ignored = Prefs.List<SecurityHistory.Ignored>("security.ignored");
    /// <summary>Проверенное до конца в этот раз: только об этом можно сказать «исправлено».</summary>
    readonly HashSet<string> _doneNet = [], _doneConfigs = [];
    SecurityHistory.Diff? _diff;
    bool _showMuted;
    DateTime? _finished;
    CancellationTokenSource? _cts;

    public SecurityTool()
    {
        _net = Ui.Check("Устройства сети", !Prefs.Bool("security.nonet"), v => { Prefs.SetBool("security.nonet", !v); Enable(); });
        _configs = Ui.Check("Копии конфигураций", !Prefs.Bool("security.noconfigs"), v => { Prefs.SetBool("security.noconfigs", !v); Enable(); });
        _run = new Ui.RunButton("Проверить", "Стоп", () => _ = Start(), () => { _cts?.Cancel(); _status.Text = "Останавливаю…"; });
        _stats = Ui.Columns(10, _bad, _warn, _info, _total);
        var top = Ui.V(10, Ui.Row(8, Ui.H(16, _net, _configs), _run), _progress, _status, _notesText, _stats, _verdict);
        top.Margin = new Thickness(0, 0, 0, 12);
        DockPanel.SetDock(top, Dock.Top);
        var hint = Ui.Caption("Проверяйте только свою сеть. Пароли не подбираются и настройки не меняются: программа лишь смотрит, какие службы отвечают, и пробует стандартные строки SNMP. Этот компьютер не проверяется. Итог последней проверки хранится только на этом компьютере, чтобы показать, что изменилось.");
        hint.Margin = new Thickness(0, 10, 0, 0);
        DockPanel.SetDock(hint, Dock.Bottom);
        Content = new DockPanel { Children = { top, hint, Ui.Scroll(_list) } };
        Enable(); Render();
    }

    void Enable() { _net.IsEnabled = _configs.IsEnabled = _cts == null; _run.IsEnabled = _cts != null || _net.IsChecked == true || _configs.IsChecked == true; }

    SecurityHistory.Ignored? Rule(Device d, string key) => _ignored.Find(i => i.Hides(d.Host, d.Mac, key));
    /// <summary>Устройства без скрытых замечаний.</summary>
    List<Device> Visible => _devices.Select(d => new Device { Host = d.Host, Name = d.Name, Mac = d.Mac, Findings = d.Findings.Where(f => Rule(d, f.Key) == null).ToList() }).ToList();
    /// <summary>Скрытые, которые нашлись и в этот раз.</summary>
    List<(Device Device, SecurityHistory.Ignored Rule)> Muted => _devices.SelectMany(d => d.Findings.Select(f => (d, r: Rule(d, f.Key))).Where(x => x.r != null).Select(x => (x.d, x.r!))).ToList();
    bool IsNew(Device d, SecurityFinding f) => _diff?.Fresh.Contains(SecurityHistory.Ignored.Id(d.Host, f.Key)) == true;

    public void Ignore(Device d, SecurityFinding f, string reason)
    {
        _ignored.RemoveAll(i => i.Hides(d.Host, d.Mac, f.Key));
        reason = reason.Trim();
        _ignored.Add(new() { Host = d.Host, Mac = d.Mac, Key = f.Key, Title = f.Title, Reason = reason.Length > 200 ? reason[..200] : reason, Date = DateTime.UtcNow });
        Prefs.SetList("security.ignored", _ignored); Render();
    }

    void Restore(SecurityHistory.Ignored i) { _ignored.Remove(i); Prefs.SetList("security.ignored", _ignored); Render(); }

    /// <summary>Сравнить с прошлой проверкой и запомнить эту.</summary>
    void Remember()
    {
        var hosts = Prefs.List<SecurityHistory.Host>("security.last");
        var hidden = _devices.SelectMany(d => d.Findings.Where(f => Rule(d, f.Key) != null).Select(f => SecurityHistory.Ignored.Id(d.Host, f.Key))).ToHashSet();
        _diff = SecurityHistory.Update(hosts, _devices.Select(d => (d.Host, d.Name, d.Mac, d.Findings)), _doneNet, _doneConfigs, hidden, DateTime.UtcNow);
        Prefs.SetList("security.last", hosts);
    }

    int Count(int level) => Visible.Sum(d => d.Findings.Count(f => f.Level == level));
    /// <summary>Сначала самые опасные, внутри — по адресу.</summary>
    IEnumerable<Device> Sorted => Visible.Where(d => d.Findings.Count > 0).OrderByDescending(d => d.Worst).ThenBy(d => d.Order);
    List<Device> Clean => Visible.Where(d => d.Findings.Count == 0).OrderBy(d => d.Order).ToList();

    void Add(string host, string? name = null, IEnumerable<SecurityFinding>? f = null)
    {
        var d = _devices.FirstOrDefault(x => x.Host == host);
        if (d == null) _devices.Add(d = new Device { Host = host });
        if (!string.IsNullOrEmpty(name)) d.Name = name;
        if (f != null) d.Findings = d.Findings.Concat(f).OrderByDescending(x => x.Level).ToList();
    }

    public async Task Start()
    {
        if (_cts != null) return;
        using var cts = _cts = new CancellationTokenSource();
        _devices.Clear(); _notes.Clear(); _doneNet.Clear(); _doneConfigs.Clear(); _diff = null; _finished = null; _progress.Value = 0; _progress.IsVisible = true;
        _run.SetRunning(true); Enable(); Render();
        try
        {
            if (_configs.IsChecked == true) await Configs(SecurityRules.Shared, cts.Token);
            if (_net.IsChecked == true) await Network(SecurityRules.Shared, cts.Token);
            _finished = DateTime.Now; Remember();
            _status.Text = _devices.Count == 0 ? "" : $"Проверено устройств: {_devices.Count}";
        }
        catch (OperationCanceledException) { _status.Text = "Остановлено: показано то, что успели проверить"; }
        catch (Exception e) { _status.Text = $"Проверка прервана: {e.Message}"; }
        finally { _cts = null; _progress.IsVisible = false; _run.SetRunning(false); Enable(); Render(); }
    }

    static string Time(DateTime t) => t.ToString("dd'.'MM'.'yyyy HH':'mm");

    async Task Configs(SecurityRules rules, CancellationToken ct)
    {
        _status.Text = "Проверяю копии конфигураций…";
        var empty = 0;
        foreach (var d in ConfigWatch.List.ToList())
        {
            ct.ThrowIfCancellationRequested();
            if (ConfigWatch.Versions(d.Id).FirstOrDefault() is not { } v) { empty++; continue; }
            var type = d.Kind.Id;
            var found = await Task.Run(() =>
            {
                var text = ConfigWatch.Text(v);
                var kind = type == "custom" ? SecurityConfig.Detect(text, rules) : type;
                return kind == null ? null : SecurityConfig.Check(kind, text, rules);
            }, ct);
            if (found == null) { _notes.Add($"{d.Title}: по настройкам не удалось понять тип устройства, правила не применялись"); continue; }
            _doneConfigs.Add(d.Host);
            var day = Time(DateTime.SpecifyKind(v.Date, DateTimeKind.Utc).ToLocalTime());
            Add(d.Host, d.Name, found.Select(f => f with { Detail = $"Копия от {day}, {f.Detail}" }));
        }
        if (ConfigWatch.List.Count == 0) _notes.Add("Копий конфигураций пока нет. Добавьте роутеры и коммутаторы в «Копии конфигураций», и программа проверит их настройки");
        else if (empty > 0) _notes.Add($"Устройств без снятых настроек: {empty}. Снимите их в «Копиях конфигураций»");
        Render();
    }

    async Task Network(SecurityRules rules, CancellationToken ct)
    {
        _status.Text = "Ищу устройства в сети…";
        var (gw, sub) = await Task.Run(() => (NetInfo.Gateway(), NetInfo.PrimarySubnet()), ct);
        if (sub is not { } own || IPv4.Parse(own.Ip) is not { } ip || own.Prefix > 30 || !IPv4.IsPrivate(own.Ip)) { _notes.Add("Нет подключения к локальной сети: устройства не проверялись"); return; }
        var prefix = Math.Max(own.Prefix, 22);
        var net = ip & IPv4.Mask(prefix); long first = net + 1, last = (net | (~IPv4.Mask(prefix) & 0xFFFFFFFFL)) - 1;
        var subnet = $"{IPv4.Str(net)}/{prefix}";
        if (own.Prefix < 22) _notes.Add($"Сеть больше /22, проверена часть вокруг вашего адреса: {subnet}");
        var alive = new System.Collections.Concurrent.ConcurrentDictionary<string, bool>();
        using (var sem = new SemaphoreSlim(128))
            await Task.WhenAll(Enumerable.Range(0, (int)(last - first + 1)).Select(async i =>
            {
                await sem.WaitAsync(ct);
                try { var a = IPv4.Str(first + i); if (Icmp.Reached((await Icmp.SendAsync(IPAddress.Parse(a), 800)).Status)) alive[a] = true; } finally { sem.Release(); }
            }));
        ct.ThrowIfCancellationRequested();
        var arp = (await Task.Run(Arp.Read, ct)).Where(x => IPv4.Parse(x.Key) is { } n && n >= first && n <= last).ToList();
        // Proxy ARP: роутер отвечает своим MAC за чужие адреса, это не устройства.
        var many = arp.GroupBy(x => x.Value).Where(g => g.Count() > 3).Select(g => g.Key).ToHashSet();
        foreach (var x in arp) if (!many.Contains(x.Value) || x.Key == gw) alive[x.Key] = true; else alive.TryRemove(x.Key, out _);
        var mine = NetworkInterface.GetAllNetworkInterfaces().SelectMany(n => n.GetIPProperties().UnicastAddresses).Where(a => a.Address.AddressFamily == AddressFamily.InterNetwork).Select(a => a.Address.ToString()).ToHashSet();
        var hosts = alive.Keys.Where(h => !mine.Contains(h)).OrderBy(h => IPv4.Parse(h)).ToList();
        if (hosts.Count == 0) { _notes.Add($"В сети {subnet} другие устройства не найдены"); return; }
        var macs = arp.ToDictionary(x => x.Key, x => x.Value);
        var lan = MainWindow.Instance!.Get<LanTool>();
        var names = await Task.WhenAll(hosts.Select(async h => lan.Label(macs.GetValueOrDefault(h)) ?? await DnsClient.ReverseLookupAsync(h, 2000)));
        ct.ThrowIfCancellationRequested();
        for (var i = 0; i < hosts.Count; i++) Add(hosts[i], _devices.Any(d => d.Host == hosts[i] && d.Name.Length > 0) ? null : names[i]);
        foreach (var d in _devices) if (macs.TryGetValue(d.Host, out var mac)) d.Mac = mac;
        _status.Text = $"Проверяю устройства: {hosts.Count}, сеть {subnet}…";
        Render();
        await Probe(hosts, rules, ct);
        ct.ThrowIfCancellationRequested();
        _doneNet.UnionWith(hosts);
    }

    public async Task Probe(IReadOnlyList<string> hosts, SecurityRules rules, CancellationToken ct)
    {
        // Порты одного устройства не идут подряд: так его не перегрузить.
        var jobs = new List<(string Host, Func<Task<SecurityFinding?>> Run)>();
        foreach (var p in rules.Ports) foreach (var h in hosts) jobs.Add((h, () => SecurityProbe.Check(h, p, ct)));
        foreach (var p in rules.Web.Ports) foreach (var h in hosts) jobs.Add((h, () => SecurityProbe.Check(h, rules.Web, p, ct)));
        foreach (var s in rules.Snmp) foreach (var h in hosts) jobs.Add((h, () => SecurityProbe.Check(h, s, ct)));
        using var sem = new SemaphoreSlim(64);
        var done = 0;
        await Task.WhenAll(jobs.Select(async j =>
        {
            await sem.WaitAsync(ct);
            SecurityFinding? f;
            try { ct.ThrowIfCancellationRequested(); f = await Task.Run(j.Run, ct); } finally { sem.Release(); }
            // Продолжение идёт в потоке интерфейса.
            _progress.Value = ++done / (double)jobs.Count;
            if (f != null) { Add(j.Host, null, [f]); Render(); }
        }));
    }

    static IBrush Tone(int level) => level == 2 ? Ui.Red : level == 1 ? Ui.Orange : Ui.Secondary;
    (string Text, int Level) Verdict => Count(2) > 0 ? ("Есть опасные проблемы: начните с них", 2) : Count(1) > 0 ? ("Опасного не найдено, но есть что исправить", 1) : ("Серьёзных проблем не найдено", 0);

    void Render()
    {
        int b = Count(2), w = Count(1);
        _bad.Set($"{b}", b > 0 ? Ui.Red : Ui.Green); _warn.Set($"{w}", w > 0 ? Ui.Orange : Ui.Green); _info.Set($"{Count(0)}"); _total.Set($"{_devices.Count}");
        _stats.IsVisible = _devices.Count > 0;
        _status.IsVisible = !string.IsNullOrEmpty(_status.Text);
        _notesText.Text = string.Join("\n", _notes); _notesText.IsVisible = _notes.Count > 0;
        _verdict.IsVisible = _devices.Count > 0 && _cts == null;
        _verdict.Text = Verdict.Text; _verdict.Foreground = Verdict.Level == 0 ? Ui.Green : Tone(Verdict.Level);
        _list.Children.Clear();
        if (_devices.Count == 0)
        {
            _list.Children.Add(Ui.Card(_cts != null ? "Идёт проверка" : _finished == null ? "Проверка ещё не запускалась" : "Проверять было нечего",
                Ui.Text("Программа найдёт в вашей сети Telnet, базы и службы без пароля, стандартные строки SNMP, страницы входа без шифрования, а в снятых настройках роутеров — опасные параметры.", 13, Ui.Secondary, wrap: true)));
            return;
        }
        if (_diff is { } x)
        {
            var changes = Ui.Card(null, Ui.Row(10, Ui.H(10, Ui.Headline("С прошлой проверки"), Ui.Text(Time(x.Since.ToLocalTime()), 13, Ui.Secondary)), Ui.Text(x.Summary)));
            foreach (var f in x.Fixed) ((Panel)changes.Child!).Children.Add(Ui.H(8, Ui.Icon(MaterialIconKind.CheckCircle, 16, Ui.Green), Ui.Text(f.Title), Ui.Text($"{(f.Name.Length > 0 ? f.Name : f.Host)} · {f.How}", 12.5, Ui.Secondary)));
            _list.Children.Add(changes);
        }
        foreach (var d in Sorted)
        {
            var rows = new List<Control> { d.Name.Length > 0 ? Ui.H(10, Ui.Headline(d.Name), Ui.Text(d.Host, 13, Ui.Secondary)) : Ui.Headline(d.Host) };
            foreach (var f in d.Findings)
            {
                var icon = Ui.Icon(f.Level == 2 ? MaterialIconKind.AlertOctagon : f.Level == 1 ? MaterialIconKind.Alert : MaterialIconKind.InformationOutline, 18, Tone(f.Level));
                icon.VerticalAlignment = Avalonia.Layout.VerticalAlignment.Top;
                ToolTip.SetTip(icon, Levels[f.Level]);
                var where = Ui.Text(f.Detail, 12, Ui.Secondary, wrap: true, select: true); where.FontFamily = Ui.Mono;
                Control title = Ui.Text(f.Title, 13.5, null, FontWeight.SemiBold, wrap: true, select: true);
                if (IsNew(d, f)) title = new Grid { ColumnDefinitions = new("Auto,Auto"), ColumnSpacing = 8, Children = { title, new Border { Background = new SolidColorBrush(Color.Parse("#404DA3FF")), CornerRadius = new CornerRadius(8), Padding = new Thickness(7, 1), Child = Ui.Text("новое", 11.5) }.Also(b => Grid.SetColumn(b, 1)) } };
                var hide = new Button { Content = Ui.Icon(MaterialIconKind.EyeOffOutline, 16, Ui.Secondary), Background = Brushes.Transparent, Padding = new Thickness(5), VerticalAlignment = Avalonia.Layout.VerticalAlignment.Top, IsEnabled = _cts == null };
                ToolTip.SetTip(hide, "Скрыть: об этом известно, так и задумано");
                hide.Click += (_, _) => AskHide(d, f);
                Grid.SetColumn(hide, 2);
                var body = Ui.V(3, title, where, Ui.Text(f.Advice, 13, null, wrap: true, select: true));
                Grid.SetColumn(body, 1);
                rows.Add(new Border { BorderBrush = Ui.CardBorder, BorderThickness = new Thickness(0, 1, 0, 0), Padding = new Thickness(0, 8, 0, 0),
                    Child = new Grid { ColumnDefinitions = new("Auto,*,Auto"), ColumnSpacing = 10, Children = { icon, body, hide } } });
            }
            _list.Children.Add(Ui.Card(null, rows.ToArray()));
        }
        if (_cts == null && Clean is { Count: > 0 } c)
            _list.Children.Add(Ui.Card($"Без замечаний: {c.Count}", Ui.Text(string.Join("\n", c.Select(d => d.Full)), 13, Ui.Secondary, wrap: true, select: true)));
        if (Muted is { Count: > 0 } m)
        {
            var rows = m.Select(q => (Control)Ui.Row(10, Ui.V(2, Ui.Text(q.Rule.Title, 13.5, wrap: true), Ui.Text(q.Device.Title + (q.Rule.Reason.Length > 0 ? " · " + q.Rule.Reason : ""), 12.5, Ui.Secondary, wrap: true)), Ui.Button("Вернуть", () => Restore(q.Rule)))).ToArray();
            var head = Ui.Row(10, Ui.Headline($"Скрытые замечания: {m.Count}"), Ui.Button(_showMuted ? "Свернуть" : "Показать", () => { _showMuted = !_showMuted; Render(); }));
            _list.Children.Add(Ui.Card(null, _showMuted ? [head, .. rows] : [head]));
        }
    }

    void AskHide(Device d, SecurityFinding f)
    {
        var w = HideDialog(d, f);
        if ((TopLevel.GetTopLevel(this) as Window ?? MainWindow.Instance) is { } o) w.ShowDialog(o); else w.Show();
    }

    public Window HideDialog(Device d, SecurityFinding f)
    {
        var w = new Window { Title = "Скрыть замечание", Width = 460, SizeToContent = SizeToContent.Height, CanResize = false, WindowStartupLocation = WindowStartupLocation.CenterOwner, Background = new SolidColorBrush(Color.Parse("#15191E")) };
        var reason = Ui.Field("причина, необязательно", mono: false);
        void Ok() { Ignore(d, f, reason.Text ?? ""); w.Close(); }
        reason.OnEnter(Ok);
        var buttons = Ui.H(8, Ui.Button("Отмена", w.Close), Ui.Button("Скрыть", Ok, accent: true));
        buttons.HorizontalAlignment = Avalonia.Layout.HorizontalAlignment.Right;
        w.Content = Ui.V(12, Ui.Text($"Скрыть «{f.Title}»?", 15, null, FontWeight.SemiBold, wrap: true),
            Ui.Text($"Для устройства {d.Title} это замечание больше не будет считаться проблемой. Вернуть его можно внизу списка.", 13, null, wrap: true), reason, buttons).Also(v => v.Margin = new Thickness(18));
        return w;
    }

    public override RichReport? Rich()
    {
        if (_devices.Count == 0) return null;
        var r = new RichReport(_finished is { } t ? $"Проверено {Time(t)}" : "Проверка не закончена");
        r.Metrics(new RMetric("Опасно", $"{Count(2)}", Count(2) > 0 ? RTone.Bad : RTone.Good), new RMetric("Внимание", $"{Count(1)}", Count(1) > 0 ? RTone.Warn : RTone.Good),
            new RMetric("К сведению", $"{Count(0)}", RTone.Muted), new RMetric("Устройств", $"{_devices.Count}"));
        r.Notes(_notes.Select(n => (RTone.Accent, n)).Prepend((Verdict.Level == 2 ? RTone.Bad : Verdict.Level == 1 ? RTone.Warn : RTone.Good, Verdict.Text)));
        if (_diff is { } x)
        {
            r.Heading("С прошлой проверки", Time(x.Since.ToLocalTime())); r.Text(x.Summary);
            if (x.Fixed.Count > 0) r.Table(["Исправлено", "Устройство", "Почему так считаем"], x.Fixed.Select(f => new[] { R.C(f.Title, RTone.Good), R.C(f.Device), R.C(f.How) }));
        }
        foreach (var d in Sorted)
        {
            r.Heading(d.Title, d.Name.Length > 0 ? d.Host : null);
            r.Table(["Уровень", "Замечание", "Где", "Что сделать"], d.Findings.Select(f => new[]
                { R.C(Levels[f.Level], f.Level == 2 ? RTone.Bad : f.Level == 1 ? RTone.Warn : RTone.Muted), R.C(f.Title + (IsNew(d, f) ? " (новое)" : "")), R.C(f.Detail), R.C(f.Advice) }));
        }
        if (Clean is { Count: > 0 } c) { r.Heading("Без замечаний"); r.Text(string.Join(", ", c.Select(d => d.Full))); }
        if (Muted is { Count: > 0 } m)
        {
            r.Heading("Скрытые замечания");
            r.Table(["Замечание", "Устройство", "Причина", "Скрыто"], m.Select(q => new[] { R.C(q.Rule.Title), R.C(q.Device.Full), R.C(q.Rule.Reason.Length > 0 ? q.Rule.Reason : "не указана"), R.C(Time(q.Rule.Date.ToLocalTime())) }));
        }
        return r;
    }
}
