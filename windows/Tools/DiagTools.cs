using System.Net;
using System.Net.NetworkInformation;
using System.Text;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Material.Icons;
using SysAdminTool.Core;

namespace SysAdminTool.Tools;

// ---------------------------------------------------------------- Обзор сети

public sealed class OverviewTool : ToolView
{
    readonly StackPanel _body = Ui.V(12);
    string _public4 = "…", _public6 = "…";
    List<NetInfo.Iface> _ifaces = new();
    bool _loaded;

    public OverviewTool()
    {
        var top = Ui.Row(8, Ui.Caption("Сводка по активному подключению"), Ui.Button("Обновить", Refresh, MaterialIconKind.Refresh));
        Content = new DockPanel { Children = { Dock(top), Ui.Scroll(_body) } };
    }

    static Control Dock(Control c) { DockPanel.SetDock(c, Avalonia.Controls.Dock.Top); c.Margin = new Thickness(0, 0, 0, 12); return c; }

    public override void Shown() { if (!_loaded) Refresh(); }

    async void Refresh()
    {
        _loaded = true;
        _public4 = "…"; _public6 = "…";
        _ifaces = await Task.Run(NetInfo.Interfaces);
        Render();
        var a = PublicIp("https://api.ipify.org");
        var b = PublicIp("https://api64.ipify.org");
        _public4 = await a;
        var v6 = await b;
        _public6 = v6 == _public4 || !v6.Contains(':') ? "нет IPv6" : v6;
        Render();
    }

    static async Task<string> PublicIp(string url)
    {
        try
        {
            using var c = new HttpClient { Timeout = TimeSpan.FromSeconds(6) };
            return (await c.GetStringAsync(url)).Trim();
        }
        catch { return "недоступно"; }
    }

    void Render()
    {
        _body.Children.Clear();
        var p = _ifaces.FirstOrDefault(i => i.Up && i.V4.Count > 0 && i.Gateways.Count > 0);
        if (p == null)
            _body.Children.Add(Ui.Card("Подключение", Ui.Text("Нет активного сетевого подключения", 13, Ui.Red)));
        else
        {
            var v4 = p.V4.Select((a, i) => $"{a}/{(i < p.Prefixes.Count ? p.Prefixes[i] : 0)}");
            _body.Children.Add(Ui.Card("Подключение",
                Ui.Kv("Тип", p.Type, mono: false),
                Ui.Kv("Интерфейс", $"{p.Name} — {p.Description}", mono: false),
                Ui.Kv("IPv4", string.Join("\n", v4)),
                Ui.Kv("Шлюз", string.Join("\n", p.Gateways)),
                Ui.Kv("DNS", string.Join("\n", p.Dns)),
                Ui.Kv("MAC", p.Mac.Length > 0 ? p.Mac : "—"),
                Ui.Kv("Скорость", NetInfo.FormatSpeed(p.Speed), mono: false)));
        }
        var up = TimeSpan.FromMilliseconds(Environment.TickCount64);
        _body.Children.Add(Ui.Card("Внешний адрес",
            Ui.Kv("Публичный IPv4", _public4),
            Ui.Kv("Публичный IPv6", _public6),
            Ui.Kv("Имя компьютера", Environment.MachineName),
            Ui.Kv("Работает без перезагрузки", Fmt.Duration(up), mono: false)));
        var card = Ui.V(10);
        foreach (var i in _ifaces.Where(i => i.Up && (i.V4.Count > 0 || i.V6.Count > 0)))
        {
            var block = Ui.V(3, Ui.H(6, Ui.Text("●", 12, Ui.Green), Ui.Text(i.Name, 14, Ui.Primary, FontWeight.SemiBold),
                Ui.Text(i.Type + (i.Description.Length > 0 && i.Description != i.Name ? " · " + i.Description : ""), 12, Ui.Secondary)));
            for (var k = 0; k < i.V4.Count; k++) block.Children.Add(Ui.Kv("IPv4", $"{i.V4[k]}/{(k < i.Prefixes.Count ? i.Prefixes[k] : 0)}"));
            foreach (var a in i.V6) block.Children.Add(Ui.Kv("IPv6", a.Split('%')[0]));
            if (i.Mac.Length > 0) block.Children.Add(Ui.Kv("MAC", i.Mac + (Oui.Describe(i.Mac) is { Length: > 0 } v ? $"  ({v})" : "")));
            card.Children.Add(block);
        }
        _body.Children.Add(Ui.Card("Интерфейсы", card));
    }

    public override RichReport? Rich()
    {
        if (_ifaces.Count == 0) return null;
        var r = new RichReport($"Компьютер {Environment.MachineName}");
        var act = _ifaces.Where(i => i.Up && (i.V4.Count > 0 || i.V6.Count > 0)).ToList();
        var gw = act.SelectMany(i => i.Gateways).FirstOrDefault();
        r.Metrics(new RMetric("Шлюз", gw ?? "—"), new RMetric("Внешний IPv4", _public4, RTone.Accent), new RMetric("Внешний IPv6", _public6));
        r.Heading("Интерфейсы");
        r.Table(["Интерфейс", "IPv4", "IPv6", "Шлюз", "DNS", "MAC"], act.Select(i => new[]
        {
            R.C($"{i.Name}\n{i.Type}"),
            R.C(string.Join("\n", i.V4.Select((a, k) => $"{a}/{(k < i.Prefixes.Count ? i.Prefixes[k] : 0)}")), mono: true),
            R.C(string.Join("\n", i.V6.Select(a => a.Split('%')[0])), mono: true),
            R.C(string.Join("\n", i.Gateways), mono: true), R.C(string.Join("\n", i.Dns), mono: true), R.C(i.Mac, mono: true),
        }));
        return r;
    }
}

// ---------------------------------------------------------------- Ping

public sealed class PingTool : ToolView
{
    readonly TextBox _host = Ui.Field("Хост или IP", "8.8.8.8");
    readonly Ui.RunButton _run;
    readonly StatCard _sent = new("Отпр. / получ."), _loss = new("Потери"), _min = new("Мин"), _avg = new("Сред"), _max = new("Макс"), _jit = new("Джиттер");
    readonly LineChart _chart = new() { Height = 150, Capacity = 60 };
    readonly ConsoleView _console = new();
    readonly List<double?> _samples = new();
    int _count = 10; double _interval = 1;
    CancellationTokenSource? _cts;
    string _target = "";

    public PingTool()
    {
        _run = new Ui.RunButton("Запуск", "Стоп", Start, Stop);
        _host.OnEnter(Start);
        var opts = Ui.H(16,
            Ui.H(6, Ui.Caption("Пакетов"), new Ui.Segmented(["5", "10", "50", "∞"], 1, i => _count = new[] { 5, 10, 50, 0 }[i])),
            Ui.H(6, Ui.Caption("Интервал"), new Ui.Segmented(["0.2 с", "0.5 с", "1 с", "2 с"], 2, i => _interval = new[] { 0.2, 0.5, 1, 2 }[i])));
        var stats = Ui.Columns(8, _sent, _loss, _min, _avg, _max, _jit);
        var chartCard = Ui.Card("Задержка, мс", _chart);
        var top = Ui.V(12, Ui.Row(8, _host, _run), opts, stats, chartCard);
        top.Margin = new Thickness(0, 0, 0, 12);
        DockPanel.SetDock(top, Dock.Top);
        Content = new DockPanel { Children = { top, _console } };
        UpdateStats();
    }

    public void StartFor(string host) { Stop(); _host.Text = host; Start(); }

    async void Start()
    {
        var h = Validator.Host(_host.Text);
        if (h == null) { Toast("Некорректный адрес"); return; }
        Stop();
        _samples.Clear();
        _console.Value = "";
        _target = h;
        var cts = _cts = new CancellationTokenSource();
        _run.SetRunning(true);
        UpdateStats();
        var addr = await Validator.ResolveAsync(h);
        if (addr == null) { _console.Append($"Не удалось разрешить имя {h}"); Finish(cts); return; }
        _console.Append($"Обмен пакетами с {h} [{addr}] по 32 байта:");
        var seq = 1;
        try
        {
            while (!cts.IsCancellationRequested && (_count == 0 || seq <= _count))
            {
                var t0 = DateTime.UtcNow;
                var r = await Icmp.SendAsync(addr);
                if (cts.IsCancellationRequested) break;
                var ok = Icmp.Reached(r.Status);
                _samples.Add(ok ? r.Ms : null);
                if (_samples.Count > 2000) _samples.RemoveAt(0);
                _console.Append(ok ? $"Ответ от {addr}: icmp_seq={seq} время={r.Ms!.Value.F(2)} мс"
                    : $"{StatusText(r.Status)}: icmp_seq={seq}");
                UpdateStats();
                seq++;
                if (_count == 0 || seq <= _count)
                {
                    var wait = TimeSpan.FromSeconds(_interval) - (DateTime.UtcNow - t0);
                    if (wait > TimeSpan.Zero) await Task.Delay(wait, cts.Token);
                }
            }
        }
        catch (TaskCanceledException) { }
        Finish(cts);
    }

    public static string StatusText(IPStatus s) => s switch
    {
        IPStatus.TimedOut => "Превышен интервал ожидания",
        IPStatus.DestinationHostUnreachable => "Узел недоступен",
        IPStatus.DestinationNetworkUnreachable => "Сеть недоступна",
        IPStatus.DestinationUnreachable or IPStatus.DestinationPortUnreachable => "Адресат недоступен",
        IPStatus.TtlExpired or IPStatus.TimeExceeded => "Истёк TTL",
        _ => "Нет ответа",
    };

    void Finish(CancellationTokenSource cts)
    {
        if (_cts != cts) return;
        if (_samples.Count > 0) _console.Append(Summary());
        _cts = null;
        _run.SetRunning(false);
    }

    void Stop()
    {
        var c = _cts;
        if (c == null) return;
        c.Cancel();
        Finish(c);
    }

    List<double> Values => _samples.Where(s => s.HasValue).Select(s => s!.Value).ToList();
    int Received => _samples.Count(s => s.HasValue);
    double LossPct => _samples.Count == 0 ? 0 : _samples.Count(s => !s.HasValue) * 100.0 / _samples.Count;
    double? Jitter
    {
        get
        {
            var v = Values;
            return v.Count < 2 ? null : v.Zip(v.Skip(1), (a, b) => Math.Abs(b - a)).Average();
        }
    }

    string Summary()
    {
        var v = Values;
        var stat = v.Count == 0 ? "" : $"\nмин/сред/макс = {v.Min().F(2)}/{v.Average().F(2)}/{v.Max().F(2)} мс";
        return $"--- {_target}: отправлено {_samples.Count}, получено {Received}, потери {LossPct.F(1)}%{stat}";
    }

    void UpdateStats()
    {
        var v = Values;
        _sent.Set($"{_samples.Count} / {Received}");
        _loss.Set($"{LossPct.F(0)} %", LossPct == 0 ? Ui.Green : LossPct < 10 ? Ui.Orange : Ui.Red);
        _min.Set(v.Count > 0 ? Fmt.Ms(v.Min()) : "—");
        _avg.Set(v.Count > 0 ? Fmt.Ms(v.Average()) : "—");
        _max.Set(v.Count > 0 ? Fmt.Ms(v.Max()) : "—");
        _jit.Set(Fmt.Ms(Jitter));
        var pts = _samples.Count > 60 ? _samples.Skip(_samples.Count - 60).ToList() : _samples.ToList();
        _chart.Set(new LineChart.Series("ping", Ui.Accent, pts));
    }

    public override RichReport? Rich()
    {
        if (_samples.Count == 0) return null;
        var v = Values;
        double? avg = v.Count > 0 ? v.Average() : null;
        double? jitter = v.Count > 1 ? v.Zip(v.Skip(1), (a, b) => Math.Abs(b - a)).Average() : null;
        var r = new RichReport($"Узел {_target}");
        r.Metrics(new RMetric("Отправлено", $"{_samples.Count}"), new RMetric("Получено", $"{Received}"),
            new RMetric("Потери", $"{LossPct.F(1)} %", R.Loss(LossPct)),
            new RMetric("Средняя задержка", R.Ms(avg), R.Latency(avg), $"мин {R.Ms(v.Count > 0 ? v.Min() : null)} · макс {R.Ms(v.Count > 0 ? v.Max() : null)}"),
            new RMetric("Джиттер", R.Ms(jitter), (jitter ?? 0) > 30 ? RTone.Warn : RTone.Plain));
        var lost = Enumerable.Range(0, _samples.Count).Where(i => _samples[i] == null).ToList();
        r.Chart(new RChart("Задержка по запросам", "мс", [new RSeries("", _samples.ToList())])
        {
            XLabels = Enumerable.Range(1, _samples.Count).Select(i => $"#{i}").ToList(), Marks = lost,
            Caption = lost.Count > 0 ? "Красные линии — потерянные пакеты." : null,
        });
        var notes = new List<(RTone, string)>();
        if (Received == 0) notes.Add((RTone.Bad, "Узел не ответил ни на один запрос."));
        else if (LossPct >= 5) notes.Add((RTone.Bad, "Высокие потери — соединение нестабильно."));
        else if (LossPct > 0) notes.Add((RTone.Warn, "Были единичные потери пакетов."));
        else notes.Add((RTone.Good, "Все пакеты дошли."));
        if ((jitter ?? 0) > 30) notes.Add((RTone.Warn, "Большой разброс задержки — возможны проблемы со звонками и играми."));
        r.Notes(notes);
        r.Heading("Вывод команды");
        r.Pre(_console.Value);
        return r;
    }
}

// ---------------------------------------------------------------- Traceroute

public sealed class TraceTool : ToolView
{
    sealed record Hop(int Ttl, string? Ip, double? Ms, string? Name);

    readonly TextBox _host = Ui.Field("Хост или IP", "8.8.8.8");
    readonly Ui.RunButton _run;
    readonly TextBlock _status = Ui.Caption("");
    readonly Table _table = new(["№", "Узел", "Имя", "Задержка"], ["40", "160", "*", "100"], "Нажмите «Запуск», чтобы построить маршрут");
    readonly List<Hop> _hops = new();
    bool _resolveNames = true;
    CancellationTokenSource? _cts;
    string _target = "";

    public TraceTool()
    {
        _run = new Ui.RunButton("Запуск", "Стоп", Start, () => _cts?.Cancel());
        _host.OnEnter(Start);
        var top = Ui.V(10, Ui.Row(8, _host, Ui.Check("Имена узлов", true, v => _resolveNames = v), _run), _status);
        top.Margin = new Thickness(0, 0, 0, 12);
        DockPanel.SetDock(top, Dock.Top);
        Content = new DockPanel { Children = { top, _table } };
    }

    async void Start()
    {
        var h = Validator.Host(_host.Text);
        if (h == null) { Toast("Некорректный адрес"); return; }
        _cts?.Cancel();
        var cts = _cts = new CancellationTokenSource();
        _hops.Clear();
        Render();
        _target = h;
        _run.SetRunning(true);
        var addr = await Validator.ResolveAsync(h);
        if (addr == null) { _status.Text = $"Не удалось разрешить имя {h}"; Done(cts); return; }
        _status.Text = $"Маршрут до {h} [{addr}], не более 30 прыжков…";
        for (var ttl = 1; ttl <= 30 && !cts.IsCancellationRequested; ttl++)
        {
            // три попытки, берём лучшую
            Icmp.Reply? best = null;
            for (var i = 0; i < 3 && !cts.IsCancellationRequested; i++)
            {
                var r = await Icmp.SendAsync(addr, 2000, ttl);
                if (r.From != null && (best == null || (r.Ms ?? 9e9) < (best.Ms ?? 9e9))) best = r;
                if (best != null && i >= 1) break;
            }
            if (cts.IsCancellationRequested) break;
            var ip = best?.From?.ToString();
            _hops.Add(new Hop(ttl, ip, best?.Ms, null));
            Render();
            if (ip != null && _resolveNames)
            {
                var idx = _hops.Count - 1;
                _ = Task.Run(async () =>
                {
                    var n = await DnsClient.ReverseLookupAsync(ip, 2000);
                    if (n != null) Ui.Post(() => { if (idx < _hops.Count && _hops[idx].Ip == ip) { _hops[idx] = _hops[idx] with { Name = n }; Render(); } });
                });
            }
            if (best != null && Icmp.Reached(best.Status)) { _status.Text = $"Маршрут до {h} [{addr}] построен: {ttl} {Fmt.Plural(ttl, "прыжок", "прыжка", "прыжков").Split(' ')[1]}"; break; }
        }
        if (cts.IsCancellationRequested) _status.Text = "Остановлено";
        else if (_hops.Count >= 30 && !(_hops.Last().Ip == addr.ToString())) _status.Text = $"Узел {h} не ответил за 30 прыжков";
        Done(cts);
    }

    void Done(CancellationTokenSource cts)
    {
        if (_cts == cts) { _cts = null; _run.SetRunning(false); }
    }

    void Render()
    {
        _table.SetRows(_hops.Select(h => new Table.Row(
            Table.Cell(h.Ttl.ToString(), Ui.Secondary),
            Table.Cell(h.Ip ?? "*", h.Ip == null ? Ui.Secondary : null, mono: true),
            Table.Cell(h.Name ?? "", Ui.Secondary),
            Table.Cell(Fmt.Ms(h.Ms), h.Ms is { } m ? HistoryBars.ColorFor(m) : Ui.Secondary, mono: true))
        {
            ContextMenu = h.Ip != null ? ToolRouter.DeviceMenu(this, h.Ip, name: h.Name) : null,
        }));
    }

    public override RichReport? Rich()
    {
        if (_hops.Count == 0) return null;
        var r = new RichReport($"До {_target}");
        var last = _hops[^1].Ms;
        r.Metrics(new RMetric("Хопов", $"{_hops.Count}"), new RMetric("Задержка до цели", R.Ms(last), R.Latency(last)));
        r.Text(_status.Text);
        r.Chart(new RChart("Задержка по хопам", "мс", [new RSeries("", _hops.Select(h => h.Ms).ToList())]) { XLabels = _hops.Select(h => $"{h.Ttl}").ToList(), Bars = true });
        r.Table(["№", "Узел", "Имя", ">Задержка"], _hops.Select(h => new[]
        {
            R.C($"{h.Ttl}"), R.C(h.Ip ?? "*", h.Ip == null ? RTone.Muted : RTone.Plain, true), R.C(h.Name ?? ""), R.C(R.Ms(h.Ms), R.Latency(h.Ms)),
        }));
        return r;
    }
}

// ---------------------------------------------------------------- MTR

public sealed class MtrTool : ToolView
{
    sealed class Hop(int ttl)
    {
        public int Ttl = ttl;
        public string? Ip, Name;
        public int Sent, Recv;
        public double? Last, Best, Worst;
        double _sum, _sumSq;
        public readonly List<double?> History = new();
        public double Loss => Sent == 0 ? 0 : (Sent - Recv) * 100.0 / Sent;
        public double? Avg => Recv == 0 ? null : _sum / Recv;
        public double? StDev => Recv < 2 ? null : Math.Sqrt(Math.Max(0, _sumSq / Recv - Math.Pow(_sum / Recv, 2)));

        public void Add(double? ms)
        {
            Sent++;
            Last = ms;
            History.Add(ms);
            if (History.Count > 60) History.RemoveAt(0);
            if (ms is not { } v) return;
            Recv++; _sum += v; _sumSq += v * v;
            Best = Best is { } b ? Math.Min(b, v) : v;
            Worst = Worst is { } w ? Math.Max(w, v) : v;
        }
    }

    readonly TextBox _host = Ui.Field("Хост или IP", "8.8.8.8");
    readonly Ui.RunButton _run;
    readonly TextBlock _status = Ui.Caption("");
    readonly Table _table = new(["№", "Узел", "Потери", "Отпр", "Посл", "Сред", "Лучш", "Худш", "Откл", "История"],
        ["34", "*", "70", "50", "66", "66", "66", "66", "60", "130"], "MTR раз в секунду опрашивает каждый узел маршрута. Нажмите «Запуск».");
    readonly List<Hop> _hops = new();
    CancellationTokenSource? _cts;
    string _target = "";
    int _rounds;

    public MtrTool()
    {
        _run = new Ui.RunButton("Запуск", "Стоп", Start, Stop);
        _host.OnEnter(Start);
        var top = Ui.V(10, Ui.Row(8, _host, _run), _status);
        top.Margin = new Thickness(0, 0, 0, 12);
        DockPanel.SetDock(top, Dock.Top);
        var hint = Ui.Caption("Потери на промежуточном узле при нуле потерь дальше — обычно ограничение ICMP на роутере, а не проблема связи. Правый клик по строке — действия с узлом.");
        hint.Margin = new Thickness(0, 10, 0, 0);
        DockPanel.SetDock(hint, Dock.Bottom);
        Content = new DockPanel { Children = { top, hint, _table } };
    }

    public void StartFor(string host) { Stop(); _host.Text = host; Start(); }

    void Stop() { _cts?.Cancel(); }

    async void Start()
    {
        var h = Validator.Host(_host.Text);
        if (h == null) { Toast("Некорректный адрес"); return; }
        _cts?.Cancel();
        var cts = _cts = new CancellationTokenSource();
        _hops.Clear(); _rounds = 0;
        _target = h;
        Render();
        _run.SetRunning(true);
        var addr = await Validator.ResolveAsync(h);
        if (addr == null) { _status.Text = $"Не удалось разрешить имя {h}"; Done(cts); return; }
        var maxTtl = 30;
        try
        {
            while (!cts.IsCancellationRequested)
            {
                var t0 = DateTime.UtcNow;
                var replies = await Task.WhenAll(Enumerable.Range(1, maxTtl).Select(ttl => Icmp.SendAsync(addr, 1500, ttl)));
                if (cts.IsCancellationRequested) break;
                // где маршрут закончился: первый TTL с ответом от цели
                var end = Array.FindIndex(replies, r => Icmp.Reached(r.Status));
                if (end >= 0) maxTtl = end + 1;
                else
                {
                    // хвост из сплошных таймаутов не показываем
                    var lastAnswer = Array.FindLastIndex(replies, r => r.From != null);
                    maxTtl = Math.Max(Math.Min(30, lastAnswer + 2), _hops.Count);
                }
                while (_hops.Count > maxTtl) _hops.RemoveAt(_hops.Count - 1);
                for (var i = 0; i < maxTtl; i++)
                {
                    if (i >= _hops.Count) _hops.Add(new Hop(i + 1));
                    var hop = _hops[i];
                    var r = replies[i];
                    if (r.From != null && hop.Ip != r.From.ToString())
                    {
                        if (hop.Ip == null) { hop.Ip = r.From.ToString(); ResolveName(hop); }
                    }
                    hop.Add(r.From != null ? r.Ms : null);
                }
                _rounds++;
                _status.Text = $"{h} [{addr}] · циклов: {_rounds} · узлов: {_hops.Count}";
                Render();
                var wait = TimeSpan.FromSeconds(1) - (DateTime.UtcNow - t0);
                if (wait > TimeSpan.Zero) await Task.Delay(wait, cts.Token);
            }
        }
        catch (TaskCanceledException) { }
        Done(cts);
    }

    void ResolveName(Hop hop)
    {
        var ip = hop.Ip!;
        _ = Task.Run(async () =>
        {
            var n = await DnsClient.ReverseLookupAsync(ip, 2500);
            if (n != null) Ui.Post(() => { if (hop.Ip == ip) { hop.Name = n; Render(); } });
        });
    }

    void Done(CancellationTokenSource cts)
    {
        if (_cts != cts) return;
        _cts = null;
        _run.SetRunning(false);
        if (_rounds > 0) _status.Text += " · остановлено";
    }

    void Render()
    {
        var scale = _hops.Select(h => h.Worst ?? 0).DefaultIfEmpty(0).Max();
        _table.SetRows(_hops.Select(h =>
        {
            var bars = new HistoryBars { Capacity = 30, Width = 120, Height = 16, Scale = scale };
            bars.Set(h.History);
            var lossColor = h.Loss == 0 ? Ui.Green : h.Loss < 20 ? Ui.Orange : Ui.Red;
            return new Table.Row(
                Table.Cell(h.Ttl.ToString(), Ui.Secondary),
                Table.Cell2(h.Name ?? h.Ip ?? "???", h.Name != null ? h.Ip ?? "" : "", mono: true, color: h.Ip == null ? Ui.Secondary : null),
                Table.Cell($"{h.Loss.F(1)}%", h.Sent == 0 ? Ui.Secondary : lossColor, mono: true),
                Table.Cell(h.Sent.ToString(), mono: true),
                Table.Cell(h.Last?.F(1) ?? "—", mono: true),
                Table.Cell(h.Avg?.F(1) ?? "—", mono: true),
                Table.Cell(h.Best?.F(1) ?? "—", mono: true),
                Table.Cell(h.Worst?.F(1) ?? "—", mono: true),
                Table.Cell(h.StDev?.F(1) ?? "—", mono: true),
                bars)
            { ContextMenu = h.Ip != null ? ToolRouter.DeviceMenu(this, h.Ip, name: h.Name) : null, Tall = true };
        }));
    }

    public override RichReport? Rich()
    {
        if (_hops.Count == 0) return null;
        var r = new RichReport($"До {_target}");
        var last = _hops[^1];
        var worst = _hops.MaxBy(h => h.Loss)!;
        r.Metrics(new RMetric("Хопов", $"{_hops.Count}"), new RMetric("Задержка до цели", R.Ms(last.Avg), R.Latency(last.Avg)),
            new RMetric("Потери у цели", $"{last.Loss.F(1)} %", R.Loss(last.Loss)),
            new RMetric("Худший участок", $"{worst.Loss.F(0)} %", R.Loss(worst.Loss), $"хоп {worst.Ttl}"));
        r.Text(_status.Text);
        var labels = _hops.Select(h => $"{h.Ttl}").ToList();
        r.Chart(new RChart("Задержка по хопам", "мс", [new RSeries("Средняя", _hops.Select(h => h.Avg).ToList()), new RSeries("Худшая", _hops.Select(h => h.Worst).ToList(), RTone.Warn)])
            { XLabels = labels, Bars = true });
        if (_hops.Any(h => h.Loss > 0))
            r.Chart(new RChart("Потери по хопам", "%", [new RSeries("", _hops.Select(h => (double?)h.Loss).ToList(), RTone.Bad)])
            {
                XLabels = labels, Bars = true,
                Caption = "Потери только на промежуточном узле при нормальной цели обычно не страшны: роутеры отвечают на ping с низким приоритетом.",
            });
        static RCell F(double? v) => R.C(v?.F(1) ?? "—");
        r.Table(["№", "Узел", ">Потери", ">Отпр", ">Посл", ">Сред", ">Лучш", ">Худш", ">Ст.откл"], _hops.Select(h => new[]
        {
            R.C($"{h.Ttl}"), R.C((h.Ip ?? "???") + (h.Name != null && h.Name != h.Ip ? "\n" + h.Name : ""), h.Ip == null ? RTone.Muted : RTone.Plain, true),
            R.C($"{h.Loss.F(1)} %", h.Loss > 0 ? R.Loss(h.Loss) : RTone.Plain), R.C($"{h.Sent}"), F(h.Last),
            R.C(h.Avg?.F(1) ?? "—", R.Latency(h.Avg)), F(h.Best), F(h.Worst), F(h.StDev),
        }));
        return r;
    }
}
