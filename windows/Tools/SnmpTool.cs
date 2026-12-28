using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Material.Icons;
using SysAdminTool.Core;

namespace SysAdminTool.Tools;

/// <summary>Опрос роутера, коммутатора или сервера по SNMP: нагрузка портов, ошибки, время работы, температура.</summary>
public sealed class SnmpTool : ToolView
{
    static readonly int[] Intervals = [5, 10, 30, 60];

    readonly TextBox _host = Ui.Field("Адрес устройства", Prefs.String("snmp.host") ?? "");
    // Работает как пароль, поэтому на диск не сохраняется.
    readonly TextBox _community = Ui.Field("community", "public", 140);
    readonly Ui.RunButton _run;
    readonly Button _watch;
    readonly TextBlock _status = Ui.Text("", 13, Ui.Secondary, wrap: true, select: true);
    readonly StackPanel _head = Ui.V(10);
    readonly TextBlock _descr = Ui.Text("", 12, Ui.Secondary);
    readonly TextBlock _inText = Ui.Text(""), _outText = Ui.Text(""), _portTitle = Ui.Text("", 14, weight: FontWeight.SemiBold);
    readonly LineChart _chart = new() { Height = 120, MinTop = 0.001 };
    readonly Border _chartCard;
    readonly DockPanel _body;
    readonly Control _intro;
    readonly Table _table = new(["", "Порт", "Скорость", "Входящий", "Исходящий", "Загрузка", "Ошибки", "Отброшено"],
        ["12", "*", "90", "105", "105", "120", "100", "95"], "Нет активных портов");

    static readonly string[] Versions = ["3", "2c", "1"];
    int _version = Math.Max(0, Array.IndexOf(Versions, Prefs.String("snmp.version") ?? "2c"));
    // Пароли на диск не сохраняются, как и community.
    readonly SnmpV3Fields _v3 = new(new SnmpV3 { User = Prefs.String("snmp.v3.user") ?? "", Auth = Prefs.String("snmp.v3.auth") ?? "sha1", Priv = Prefs.String("snmp.v3.priv") ?? "aes128" });
    bool V2 => _version != 2;
    int _interval = int.TryParse(Prefs.String("snmp.interval"), out var n) && Intervals.Contains(n) ? n : 10;
    bool _onlyUp = true, _failed;
    CancellationTokenSource? _cts;
    SnmpInfo? _info;
    List<SnmpPort> _ports = [];
    List<SnmpSensor> _sensors = [];
    uint? _selected;
    string _target = "";

    public SnmpTool()
    {
        _run = new Ui.RunButton("Запуск", "Стоп", Start, Stop);
        _watch = Ui.Button("Слежение", ShowWatch, MaterialIconKind.BellOutline);
        ToolTip.SetTip(_watch, "Опрашивать устройства в фоне и сообщать о превышении порогов");
        _watch.VerticalAlignment = VerticalAlignment.Center;
        SnmpWatch.Changed += WatchState; WatchState();
        _host.OnEnter(Start); _community.OnEnter(Start);
        ToolTip.SetTip(_community, "Строка доступа SNMP, задаётся на устройстве. Не сохраняется после закрытия программы.");
        var top = Ui.V(10, Ui.Row(8, _host, _community,
            Ui.Combo(Versions.Select(v => "v" + v), _version, i => { _version = i; Prefs.SetString("snmp.version", Versions[i]); ShowVersion(); }, 80),
            Ui.Combo(Intervals.Select(i => $"{i} с"), Array.IndexOf(Intervals, _interval), i => { _interval = Intervals[i]; Prefs.SetString("snmp.interval", $"{_interval}"); }, 85),
            _run, _watch), _v3.Row(), _status);
        foreach (var f in _v3.Inputs) f.OnEnter(Start);
        ShowVersion();
        top.Margin = new Thickness(0, 0, 0, 10);
        DockPanel.SetDock(top, Dock.Top);

        _descr.TextTrimming = TextTrimming.CharacterEllipsis;
        _descr.HorizontalAlignment = HorizontalAlignment.Right;
        var legend = Ui.H(14, Dot(Ui.Accent, _inText), Dot(Ui.Orange, _outText));
        _portTitle.TextTrimming = TextTrimming.CharacterEllipsis;
        _chartCard = Ui.Card(null, Ui.Row(12, _portTitle, legend), _chart);
        var only = Ui.Check("Только активные порты", true, v => { _onlyUp = v; Render(); });
        var bar = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*"), ColumnSpacing = 16 };
        Grid.SetColumn(_descr, 1); _descr.VerticalAlignment = VerticalAlignment.Center;
        bar.Children.Add(only); bar.Children.Add(_descr);
        var upper = Ui.V(10, _head, _chartCard, bar);
        upper.Margin = new Thickness(0, 0, 0, 8);
        DockPanel.SetDock(upper, Dock.Top);
        _body = new DockPanel { Children = { upper, _table }, IsVisible = false };
        _intro = Ui.Card("Опрос по SNMP", Ui.Text("Введите адрес устройства и его community, а для SNMPv3 — пользователя и пароли. SNMP нужно заранее включить в настройках устройства и разрешить чтение. "
            + "Поддерживаются версии v1, v2c и v3; программа только читает и ничего не меняет.", 13, Ui.Secondary, wrap: true));
        _intro.VerticalAlignment = VerticalAlignment.Top;
        Content = new DockPanel { Children = { top, new Panel { Children = { _intro, _body } } } };
        _status.IsVisible = false;
    }

    void ShowVersion() { _community.IsVisible = _version != 0; _v3.Panel!.IsVisible = _version == 0; }

    static Control Dot(IBrush c, Control text) => Ui.H(6, new Border { Width = 8, Height = 8, CornerRadius = new CornerRadius(4), Background = c }, text);

    int _alerts = -1, _watched = -1;
    void WatchState()
    {
        var (n, bad) = (SnmpWatch.List.Count, SnmpWatch.Alerts);
        if ((n, bad) == (_watched, _alerts)) return;
        (_watched, _alerts) = (n, bad);
        var color = bad > 0 ? Ui.Orange : Ui.Primary;
        _watch.Content = Ui.H(6, Ui.Icon(bad > 0 ? MaterialIconKind.BellAlert : MaterialIconKind.BellOutline, 16, color), Ui.Text(n > 0 ? $"Слежение ({n})" : "Слежение", 13, color));
    }

    void ShowWatch()
    {
        var w = new SnmpWatchWindow(() =>
        {
            var host = (_host.Text ?? "").Trim();
            return host.Length == 0 || SnmpWatch.Find(host) != null ? new() : new() { Name = _target == host ? _info?.Name ?? "" : "", Host = host, Community = _community.Text ?? "", V2 = V2, V3 = _version == 0 ? _v3.Value : null };
        });
        if ((TopLevel.GetTopLevel(this) as Window ?? MainWindow.Instance) is { } o) w.ShowDialog(o); else w.Show();
    }

    public void StartFor(string host) { Stop(); _host.Text = host; Start(); }

    void Stop()
    {
        if (_cts == null) return;
        _cts.Cancel(); _cts = null;
        _run.SetRunning(false);
        Status(_status.Text + " · остановлено", _failed);
    }

    void Status(string text, bool failed = false)
    {
        _failed = failed;
        _status.Text = text; _status.IsVisible = text.Length > 0;
        _status.Foreground = failed ? Ui.Red : Ui.Secondary;
    }

    async void Start()
    {
        Stop();
        if (SnmpWatch.Split(_host.Text) is not { } a) { Status("Введите адрес устройства, например 192.168.1.1", true); return; }
        var v3 = _version == 0 ? _v3.Value : null;
        if (v3?.Problem is { } problem) { Status(problem, true); return; }
        if (v3 != null) { Prefs.SetString("snmp.v3.user", v3.User); Prefs.SetString("snmp.v3.auth", v3.Auth); Prefs.SetString("snmp.v3.priv", v3.Priv); }
        var cts = _cts = new CancellationTokenSource();
        var comm = string.IsNullOrEmpty(_community.Text) ? "public" : _community.Text;
        var v2 = V2;
        Prefs.SetString("snmp.host", _host.Text!.Trim());
        _target = _host.Text!.Trim();
        _info = null; _ports = []; _sensors = []; _selected = null;
        Render();
        _run.SetRunning(true);
        Status($"Подключаюсь к {_target}…");
        try { await Run(a.Host, a.Port, comm, v2, v3, cts.Token); }
        catch (OperationCanceledException) { }
        catch (SnmpException e) when (_cts == cts)
        {
            _cts = null; _run.SetRunning(false);
            Status(e.Message, true);
        }
        catch (SnmpException) { }
        catch (Exception e) when (_cts == cts)
        {
            _cts = null; _run.SetRunning(false);
            Status("Ошибка опроса: " + e.Message, true);
        }
    }

    async Task Run(string host, int port, string comm, bool v2, SnmpV3? v3, CancellationToken ct)
    {
        async Task<T> Work<T>(Func<T> f)
        {
            var r = await Task.Run(f, ct);
            ct.ThrowIfCancellationRequested();
            return r;
        }
        var addr = await Validator.ResolveAsync(host) ?? throw new SnmpException($"Не удалось найти адрес узла {host}");
        ct.ThrowIfCancellationRequested();
        using var client = new SnmpClient(addr, port, comm, v2, ct, v3);
        var dev = new SnmpDevice(client);
        _info = await Work(dev.Info);
        Status("Читаю список портов…");
        var list = await Work(dev.Ports);
        DateTime prev = DateTime.UtcNow, sensorsAt = DateTime.MinValue;
        var agent = _info.AgentUptime; var agentAt = DateTime.UtcNow; var first = true;
        while (true)
        {
            try
            {
                var round = DateTime.UtcNow;
                var k = await Work(dev.Counters);
                var t = dev.ReadAt;
                if (!first) _info = await Work(dev.Info);
                var read = DateTime.UtcNow;
                var reset = !first && SnmpMath.Rebooted(agent, _info.AgentUptime, (read - agentAt).TotalSeconds);
                if (!first && k.Keys.Any(i => list.All(p => p.Id != i)))
                {
                    var known = list.ToDictionary(p => p.Id);
                    list = (await Work(dev.Ports)).Select(p => known.GetValueOrDefault(p.Id) ?? p).ToList();
                }
                var sec = (t - prev).TotalSeconds;
                // Некоторые агенты обновляют счётчики раз в 15 секунд: одинаковые показания не считаем нулевой скоростью.
                var same = !first && !reset && sec < 60
                    && list.All(p => !k.TryGetValue(p.Id, out var v) || (v.C.OctIn == p.Last.OctIn && v.C.OctOut == p.Last.OctOut));
                foreach (var p in list)
                {
                    if (!k.TryGetValue(p.Id, out var v)) { p.Oper = 0; p.InRate = p.OutRate = null; continue; }
                    p.Admin = v.Admin; p.Oper = v.Oper;
                    if (first) p.Last = v.C;
                    else if (!same) SnmpMath.Apply(p, v.C, sec, reset, t.ToLocalTime());
                }
                if (!same) prev = t;
                if (!first) { agent = _info.AgentUptime; agentAt = read; }
                _ports = list;
                if ((t - sensorsAt).TotalSeconds >= 30) { _sensors = await Work(dev.Sensors); sensorsAt = t; }
                if (!first) _selected ??= list.MaxBy(p => Math.Max(p.InRate ?? -1, p.OutRate ?? -1))?.Id;
                Status($"Обновлено в {Fmt.Time(t.ToLocalTime())}" + (first ? " · скорость появится через несколько секунд" : reset ? " · устройство перезагружалось" : ""));
                Render();
                var wait = first ? 3 : Math.Max(1, _interval - (DateTime.UtcNow - round).TotalSeconds);
                first = false;
                await Task.Delay(TimeSpan.FromSeconds(wait), ct);
            }
            catch (SnmpException) when (!first)
            {
                // Устройство пропало: ждём его, показания остаются на экране.
                foreach (var p in list) { p.InRate = p.OutRate = null; p.AddPoint(new SnmpPoint(DateTime.Now, null, null)); }
                Status($"Нет ответа с {Fmt.Time(DateTime.Now)}, пробую снова", true);
                Render();
                await Task.Delay(TimeSpan.FromSeconds(_interval), ct);
            }
        }
    }

    // ---------- Экран ----------

    static RTone LoadTone(double? v) => v is not { } x ? RTone.Muted : x < 70 ? RTone.Good : x < 90 ? RTone.Warn : RTone.Bad;
    static RTone HeatTone(double? v) => v is not { } x ? RTone.Muted : x < 60 ? RTone.Good : x < 75 ? RTone.Warn : RTone.Bad;
    static IBrush Brush(RTone t) => t switch { RTone.Good => Ui.Green, RTone.Warn => Ui.Orange, RTone.Bad => Ui.Red, RTone.Muted => Ui.Secondary, _ => Ui.Primary };
    static string Count(ulong? total, ulong add) => total is { } t ? $"{t}" + (add > 0 ? $" (+{add})" : "") : "—";

    List<SnmpPort> ShownPorts => _onlyUp ? _ports.Where(p => p.Up).ToList() : _ports;
    SnmpSensor? Hottest => _sensors.MaxBy(s => s.Value);
    ulong NewErrors => _ports.Aggregate(0UL, (a, p) => a + p.NewErrors);

    static StatCard Stat(string title, string value, IBrush? color = null)
    {
        var c = new StatCard(title);
        c.Set(value, color);
        return c;
    }

    void Render()
    {
        _intro.IsVisible = _info == null;
        _body.IsVisible = _info != null;
        if (_info is not { } info) return;
        var hot = Hottest;
        var heat = Stat("Температура", hot != null ? $"{hot.Value.F(0)} °C" : "—", Brush(HeatTone(hot?.Value)));
        ToolTip.SetTip(heat, _sensors.Count == 0 ? "Устройство не сообщает температуру" : string.Join("\n", _sensors.Select(s => $"{s.Name}: {s.Value.F(1)} °C")));
        _head.Children.Clear();
        _head.Children.Add(Ui.Columns(10,
            Stat("Устройство", info.Name.Length > 0 ? info.Name : _target), Stat("Время работы", SnmpMath.Uptime(info.Uptime)),
            Stat("Активные порты", $"{_ports.Count(p => p.Up)} из {_ports.Count}"), heat,
            Stat("Процессор", info.Cpu is { } cpu ? $"{cpu.F(0)} %" : "—", Brush(LoadTone(info.Cpu))),
            Stat("Новые ошибки", $"{NewErrors}", NewErrors > 0 ? Ui.Red : Ui.Green)));
        _descr.Text = info.Descr;
        ToolTip.SetTip(_descr, info.Descr);

        var sel = _ports.Find(p => p.Id == _selected);
        _chartCard.IsVisible = sel != null;
        if (sel != null)
        {
            var (div, unit) = Scale(sel);
            _portTitle.Text = $"Порт {sel.Name}" + (sel.Alias.Length > 0 ? $" · {sel.Alias}" : "") + $", {unit}";
            _inText.Text = $"Входящий {SnmpMath.Rate(sel.InRate)}";
            _outText.Text = $"Исходящий {SnmpMath.Rate(sel.OutRate)}";
            _chart.Set(new LineChart.Series("Входящий", Ui.Accent, sel.History.Select(h => h.In / div).ToList()),
                new LineChart.Series("Исходящий", Ui.Orange, sel.History.Select(h => h.Out / div).ToList()));
        }
        _table.SetRows(ShownPorts.Select(p =>
        {
            var dot = new Border { Width = 8, Height = 8, CornerRadius = new CornerRadius(4), Background = p.Up ? Ui.Green : p.Admin == 2 ? Ui.Secondary : Ui.Red };
            ToolTip.SetTip(dot, p.State);
            var load = Ui.H(6, new ProgressBar { Minimum = 0, Maximum = 100, Value = p.Load ?? 0, MinWidth = 46, Width = 46, Height = 5, Foreground = Brush(LoadTone(p.Load)) },
                Ui.Text(p.Load is { } l ? $"{l.F(1)} %" : "—", 13));
            return new Table.Row(dot, Table.Cell2(p.Name, p.Alias, mono: true, color: p.Id == _selected ? Ui.Accent : null),
                Table.Cell(p.Speed > 0 ? SnmpMath.Rate(p.Speed) : "—", Ui.Secondary), Table.Cell(SnmpMath.Rate(p.InRate)), Table.Cell(SnmpMath.Rate(p.OutRate)), load,
                Table.Cell(Count(p.Errors, p.NewErrors), p.NewErrors > 0 ? Ui.Red : null), Table.Cell(Count(p.Drops, p.NewDrops), p.NewDrops > 0 ? Ui.Orange : null))
            { Tall = true, OnClick = _ => { _selected = p.Id; Render(); } };
        }));
    }

    static (double Div, string Name) Scale(SnmpPort p) => SnmpMath.Unit(p.History.Select(h => Math.Max(h.In ?? 0, h.Out ?? 0)).DefaultIfEmpty(0).Max());

    // ---------- Отчёт ----------

    public override RichReport? Rich()
    {
        if (_info is not { } info) return null;
        var r = new RichReport($"Устройство {_target}" + (info.Name.Length > 0 ? $", {info.Name}" : ""));
        var hot = Hottest;
        r.Metrics(new RMetric("Время работы", SnmpMath.Uptime(info.Uptime)), new RMetric("Активных портов", $"{_ports.Count(p => p.Up)} из {_ports.Count}"),
            new RMetric("Температура", hot != null ? $"{hot.Value.F(0)} °C" : "—", HeatTone(hot?.Value), hot?.Name),
            new RMetric("Процессор", info.Cpu is { } cpu ? $"{cpu.F(0)} %" : "—", LoadTone(info.Cpu)),
            new RMetric("Новых ошибок", $"{NewErrors}", NewErrors > 0 ? RTone.Bad : RTone.Good));
        r.Notes(Notes());
        if (_ports.Find(p => p.Id == _selected) is { History.Count: > 1 } sel)
        {
            var (div, unit) = Scale(sel);
            r.Chart(new RChart($"Нагрузка порта {sel.Name}", unit, [new RSeries("Входящий", sel.History.Select(h => h.In / div).ToList()),
                new RSeries("Исходящий", sel.History.Select(h => h.Out / div).ToList(), RTone.Warn)]) { XLabels = sel.History.Select(h => Fmt.Time(h.Time)).ToList() });
        }
        r.Heading("Порты");
        r.Table(["Порт", "Описание", "Состояние", ">Скорость", ">Входящий", ">Исходящий", ">Загрузка", ">Ошибки", ">Отброшено"], ShownPorts.Select(p => new[]
        {
            R.C(p.Name, mono: true), R.C(p.Alias), R.C(p.State, p.Up ? RTone.Good : RTone.Muted), R.C(p.Speed > 0 ? SnmpMath.Rate(p.Speed) : "—"),
            R.C(SnmpMath.Rate(p.InRate)), R.C(SnmpMath.Rate(p.OutRate)), R.C(p.Load is { } l ? $"{l.F(1)} %" : "—", LoadTone(p.Load)),
            R.C(Count(p.Errors, p.NewErrors), p.NewErrors > 0 ? RTone.Bad : RTone.Plain), R.C(Count(p.Drops, p.NewDrops), p.NewDrops > 0 ? RTone.Warn : RTone.Plain),
        }));
        if (_sensors.Count > 0)
        {
            r.Heading("Температура");
            r.Table(["Датчик", ">Температура"], _sensors.Select(s => new[] { R.C(s.Name), R.C($"{s.Value.F(1)} °C", HeatTone(s.Value)) }));
        }
        r.Heading("Устройство");
        r.Pairs(new[] { ("Имя", info.Name), ("Описание", info.Descr), ("Расположение", info.Location), ("Контакт", info.Contact) }
            .Where(x => x.Item2.Length > 0).Select(x => (x.Item1, R.C(x.Item2))));
        return r;
    }

    List<(RTone, string)> Notes()
    {
        var n = new List<(RTone, string)>();
        var bad = _ports.Where(p => p.NewErrors > 0).OrderByDescending(p => p.NewErrors).ToList();
        if (bad.Count > 0)
            n.Add((RTone.Bad, "За время наблюдения прибавились ошибки: " + string.Join(", ", bad.Take(8).Select(p => $"{p.Name} +{p.NewErrors}"))
                + (bad.Count > 8 ? $" и ещё портов: {bad.Count - 8}" : "") + ". Частые причины: кабель, разъём, несовпадение дуплекса."));
        foreach (var p in _ports.Where(p => p.Load >= 80)) n.Add((RTone.Warn, $"Порт {p.Name} загружен на {p.Load!.Value.F(0)} %."));
        if (Hottest is { Value: >= 60 } h) n.Add((h.Value >= 75 ? RTone.Bad : RTone.Warn, $"{h.Name}: {h.Value.F(0)} °C, проверьте охлаждение."));
        if (_info?.Cpu is >= 80 and { } c) n.Add((RTone.Warn, $"Процессор загружен на {c.F(0)} %."));
        if (n.Count == 0 && _ports.Any(p => p.InRate != null)) n.Add((RTone.Good, "Новых ошибок нет, порты не перегружены."));
        return n.Take(12).ToList();
    }
}

/// <summary>Поля SNMPv3: пользователь, проверка, шифрование.</summary>
public sealed class SnmpV3Fields
{
    readonly TextBox _user, _auth, _priv;
    readonly ComboBox _authKind, _privKind;
    public Control? Panel { get; private set; }
    public IEnumerable<TextBox> Inputs => [_user, _auth, _priv];

    public SnmpV3Fields(SnmpV3 a)
    {
        _user = Ui.Field("пользователь", a.User); _auth = Ui.Field("пароль проверки", a.AuthPass); _priv = Ui.Field("пароль шифрования", a.PrivPass);
        _auth.PasswordChar = _priv.PasswordChar = '•';
        _authKind = Ui.Combo(SnmpV3.Auths.Select(x => x.Title), Math.Max(0, Array.FindIndex(SnmpV3.Auths, x => x.Id == a.Auth)), _ => Refresh(), 130);
        _privKind = Ui.Combo(SnmpV3.Privs.Select(x => x.Title), Math.Max(0, Array.FindIndex(SnmpV3.Privs, x => x.Id == a.Priv)), _ => Refresh(), 150);
        Refresh();
    }

    void Refresh()
    {
        if (_authKind == null || _privKind == null) return; // список сообщает о выборе ещё при создании
        var on = SnmpV3.Auths[Math.Max(0, _authKind.SelectedIndex)].Id != "none";
        _auth.IsEnabled = _privKind.IsEnabled = on;
        _priv.IsEnabled = on && SnmpV3.Privs[Math.Max(0, _privKind.SelectedIndex)].Id != "none";
    }

    public SnmpV3 Value => new()
    {
        User = (_user.Text ?? "").Trim(), Auth = SnmpV3.Auths[Math.Max(0, _authKind.SelectedIndex)].Id, Priv = SnmpV3.Privs[Math.Max(0, _privKind.SelectedIndex)].Id,
        AuthPass = _auth.Text ?? "", PrivPass = _priv.Text ?? "",
    };

    /// <summary>Одной строкой, для экрана опроса.</summary>
    public Control Row()
    {
        var g = new Grid { ColumnDefinitions = new("*,Auto,*,Auto,*"), ColumnSpacing = 8 };
        Control[] c = [_user, _authKind, _auth, _privKind, _priv];
        for (var i = 0; i < c.Length; i++) { Grid.SetColumn(c[i], i); g.Children.Add(c[i]); }
        ToolTip.SetTip(g, "Те же значения, что заданы пользователю SNMPv3 на устройстве. Пароли не сохраняются после закрытия программы.");
        return Panel = g;
    }

    /// <summary>Столбцом, для окна устройства.</summary>
    public Control Column(Func<string, Control, Control> line) => Panel = Ui.V(8, line("Пользователь", _user), line("Проверка", _authKind), line("Пароль проверки", _auth), line("Шифрование", _privKind), line("Пароль шифрования", _priv));
}
