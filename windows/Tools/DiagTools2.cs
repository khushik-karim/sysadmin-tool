using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;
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

// ---------------------------------------------------------------- Тест скорости

public sealed class SpeedTestTool : ToolView
{
    const string Base = "https://speed.cloudflare.com";
    const int Streams = 4, DownMs = 10_000, UpMs = 8_000;
    static readonly IBrush DownColor = Ui.Accent, UpColor = Ui.Purple;

    readonly Ui.RunButton _run;
    readonly TextBlock _phase = Ui.Text("Готов к запуску", 14, Ui.Secondary);
    readonly TextBlock _colo = Ui.Text("", 13, Ui.Secondary);
    readonly TextBlock _downValue = Ui.Text("—", 46, Ui.Primary, FontWeight.Bold), _upValue = Ui.Text("—", 46, Ui.Primary, FontWeight.Bold);
    readonly Border _downCard, _upCard;
    readonly StatCard _ping = new("Задержка", icon: MaterialIconKind.TimerOutline), _jitter = new("Джиттер", icon: MaterialIconKind.Waveform),
        _loaded = new("Под нагрузкой", icon: MaterialIconKind.Gauge), _used = new("Передано", icon: MaterialIconKind.SwapVertical);
    readonly LineChart _chart = new() { Height = 220, MinTop = 10 };
    readonly List<double?> _downSeries = new(), _upSeries = new();
    CancellationTokenSource? _cts;
    double? _down, _up, _pingMs, _jitterMs, _loadedMs;
    double _usedMB;
    string _coloCode = "";

    static readonly HttpClient Http = MakeClient();

    static HttpClient MakeClient()
    {
        var h = new SocketsHttpHandler { PooledConnectionLifetime = TimeSpan.FromMinutes(1), MaxConnectionsPerServer = 16, AutomaticDecompression = DecompressionMethods.None };
        var c = new HttpClient(h) { Timeout = Timeout.InfiniteTimeSpan };
        c.DefaultRequestHeaders.UserAgent.ParseAdd("SysAdminTool/1.10 speedtest (Windows)");
        return c;
    }

    public SpeedTestTool()
    {
        _run = new Ui.RunButton("Начать тест", "Стоп", Start, () => _cts?.Cancel());
        Border Big(string title, MaterialIconKind icon, IBrush color, TextBlock value)
        {
            var b = Ui.CardOf(Ui.V(6, Ui.H(6, Ui.Icon(icon, 18, color), Ui.Text(title, 16, color, FontWeight.SemiBold)),
                Ui.H(8, value, Ui.Text("Мбит/с", 15, Ui.Secondary))), 16);
            return b;
        }
        _downCard = Big("Скачивание", MaterialIconKind.ArrowDownCircle, DownColor, _downValue);
        _upCard = Big("Отдача", MaterialIconKind.ArrowUpCircle, UpColor, _upValue);
        var legend = Ui.H(16, Ui.H(5, Ui.Text("●", 12, DownColor), Ui.Text("скачивание", 12, DownColor)), Ui.H(5, Ui.Text("●", 12, UpColor), Ui.Text("отдача", 12, UpColor)));
        var body = Ui.V(12,
            Ui.Row(10, Ui.H(10, _run, _phase), _colo),
            Ui.Columns(12, _downCard, _upCard),
            Ui.Columns(8, _ping, _jitter, _loaded, _used),
            Ui.Card("Скорость во время теста, Мбит/с", _chart, legend),
            Ui.Caption("Тест передаёт много данных (на быстром канале — сотни мегабайт). Рост задержки под нагрузкой больше чем на 30–50 мс говорит о переполненных буферах роутера (bufferbloat): страдают звонки и игры. Ваш IP-адрес, который возвращает сервер, приложение не показывает и не сохраняет."));
        Content = Ui.Scroll(body);
        Render();
    }

    static double Median(List<double> a)
    {
        var s = a.OrderBy(x => x).ToList();
        return s.Count % 2 == 1 ? s[s.Count / 2] : (s[s.Count / 2 - 1] + s[s.Count / 2]) / 2;
    }

    static string FmtSpeed(double? v) => v is { } x ? (x >= 100 ? x.F(0) : x.F(1)) : "—";

    /// <summary>«Пустой» запрос: время ответа минус обработка на сервере (Server-Timing) ≈ сетевая задержка.</summary>
    static async Task<(double Ms, string Colo)?> Probe(CancellationToken ct)
    {
        try
        {
            using var req = new HttpRequestMessage(HttpMethod.Get, $"{Base}/__down?bytes=0");
            var sw = Stopwatch.StartNew();
            using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            cts.CancelAfter(5000);
            using var resp = await Http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, cts.Token);
            var ms = sw.Elapsed.TotalMilliseconds;
            await resp.Content.ReadAsByteArrayAsync(cts.Token);
            double server = 0;
            if (resp.Headers.TryGetValues("Server-Timing", out var st))
                foreach (Match m in Regex.Matches(string.Join(",", st), @"dur=([\d.]+)"))
                    server += double.Parse(m.Groups[1].Value, System.Globalization.CultureInfo.InvariantCulture);
            var ray = resp.Headers.TryGetValues("cf-ray", out var r) ? r.First() : "";
            var colo = ray.Contains('-') ? ray[(ray.LastIndexOf('-') + 1)..] : "";
            return resp.IsSuccessStatusCode ? (Math.Max(0.1, ms - server), colo) : null;
        }
        catch { return null; }
    }

    async void Start()
    {
        if (_cts != null) return;
        var cts = _cts = new CancellationTokenSource();
        _down = _up = _pingMs = _jitterMs = _loadedMs = null;
        _downSeries.Clear(); _upSeries.Clear(); _usedMB = 0; _coloCode = "";
        _run.SetRunning(true);
        try
        {
            SetPhase("Задержка…", null);
            var first = await Probe(cts.Token);
            if (first == null) { Toast("Сервер теста (speed.cloudflare.com) недоступен"); SetPhase("Сервер теста недоступен", null); return; }
            _coloCode = first.Value.Colo;
            var samples = new List<double>();
            for (var i = 0; i < 15 && !cts.IsCancellationRequested; i++)
                if (await Probe(cts.Token) is { } p) samples.Add(p.Ms);
            if (samples.Count > 0)
            {
                _pingMs = Median(samples);
                _jitterMs = samples.Zip(samples.Skip(1), (a, b) => Math.Abs(a - b)).DefaultIfEmpty(0).Average();
            }
            Render();
            if (cts.IsCancellationRequested) return;
            SetPhase("Скачивание…", _downCard);
            _down = await Transfer(false, cts.Token);
            Render();
            if (cts.IsCancellationRequested) return;
            SetPhase("Отдача…", _upCard);
            _up = await Transfer(true, cts.Token);
        }
        catch (OperationCanceledException) { }
        finally
        {
            _cts = null;
            _run.SetRunning(false);
            SetPhase(cts.IsCancellationRequested ? "Остановлено" : _down != null ? "Готово" : _phase.Text ?? "", null);
            Render();
        }
    }

    void SetPhase(string text, Border? active)
    {
        _phase.Text = text;
        _downCard.BorderBrush = active == _downCard ? DownColor : Ui.CardBorder;
        _upCard.BorderBrush = active == _upCard ? UpColor : Ui.CardBorder;
        _downCard.BorderThickness = new Thickness(active == _downCard ? 2 : 1);
        _upCard.BorderThickness = new Thickness(active == _upCard ? 2 : 1);
    }

    /// <summary>Несколько параллельных потоков фиксированное время; итог — без первой секунды разгона.</summary>
    async Task<double?> Transfer(bool up, CancellationToken outer)
    {
        long bytes = 0;
        var duration = up ? UpMs : DownMs;
        var sw = Stopwatch.StartNew();
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(outer);
        cts.CancelAfter(duration);
        var ct = cts.Token;
        var payload = new byte[1 << 20];
        if (up) Random.Shared.NextBytes(payload);
        var baseMB = _usedMB;

        async Task Worker()
        {
            var buf = new byte[64 * 1024];
            while (!ct.IsCancellationRequested)
            {
                try
                {
                    if (up)
                    {
                        using var content = new CountingContent(payload, 8, n => Interlocked.Add(ref bytes, n));
                        using var resp = await Http.PostAsync($"{Base}/__up", content, ct);
                    }
                    else
                    {
                        using var resp = await Http.GetAsync($"{Base}/__down?bytes=25000000", HttpCompletionOption.ResponseHeadersRead, ct);
                        await using var s = await resp.Content.ReadAsStreamAsync(ct);
                        int n;
                        while ((n = await s.ReadAsync(buf, ct)) > 0) Interlocked.Add(ref bytes, n);
                    }
                }
                catch (OperationCanceledException) { break; }
                catch { try { await Task.Delay(200, ct); } catch { break; } }
            }
        }

        var workers = Enumerable.Range(0, Streams).Select(_ => Task.Run(Worker)).ToList();
        var loadedSamples = new List<double>();
        var pinger = up ? Task.CompletedTask : Task.Run(async () =>
        {
            while (!ct.IsCancellationRequested)
            {
                if (await Probe(ct) is { } p) lock (loadedSamples) loadedSamples.Add(p.Ms);
                try { await Task.Delay(400, ct); } catch { break; }
            }
        });

        var marks = new List<(double T, long B)> { (0, 0) };
        (double T, long B)? warm = null;
        var series = up ? _upSeries : _downSeries;
        while (!ct.IsCancellationRequested)
        {
            try { await Task.Delay(250, ct); } catch { break; }
            var now = sw.Elapsed.TotalMilliseconds; var b = Interlocked.Read(ref bytes);
            marks.Add((now, b));
            if (warm == null && now >= 1000) warm = (now, b);
            var refMark = marks.LastOrDefault(m => now - m.T >= 1000);
            if (now >= 1000)
            {
                var mbps = (b - refMark.B) * 8.0 / ((now - refMark.T) / 1000.0) / 1e6;
                (up ? _upValue : _downValue).Text = FmtSpeed(mbps);
                series.Add(mbps);
            }
            _usedMB = baseMB + b / 1e6;
            Render(live: true);
        }
        try { await Task.WhenAll(workers.Append(pinger)); } catch { }
        outer.ThrowIfCancellationRequested();
        lock (loadedSamples) if (loadedSamples.Count > 0) _loadedMs = Median(loadedSamples);
        var end = sw.Elapsed.TotalMilliseconds; var total = Interlocked.Read(ref bytes);
        _usedMB = baseMB + total / 1e6;
        if (warm is not { } w || end - w.T < 500 || total <= w.B)
            return total > 0 ? total * 8.0 / (end / 1000.0) / 1e6 : null;
        return (total - w.B) * 8.0 / ((end - w.T) / 1000.0) / 1e6;
    }

    /// <summary>Тело POST, которое отдаёт один и тот же мегабайт несколько раз и считает отправленное.</summary>
    sealed class CountingContent(byte[] chunk, int times, Action<int> sent) : HttpContent
    {
        protected override async Task SerializeToStreamAsync(Stream stream, TransportContext? context, CancellationToken ct)
        {
            for (var i = 0; i < times; i++)
            {
                await stream.WriteAsync(chunk, ct);
                sent(chunk.Length);
            }
        }
        protected override Task SerializeToStreamAsync(Stream stream, TransportContext? context) => SerializeToStreamAsync(stream, context, CancellationToken.None);
        protected override bool TryComputeLength(out long length) { length = (long)chunk.Length * times; return true; }
    }

    void Render(bool live = false)
    {
        if (!live)
        {
            _downValue.Text = FmtSpeed(_down);
            _upValue.Text = FmtSpeed(_up);
        }
        _ping.Set(Fmt.Ms(_pingMs));
        _jitter.Set(Fmt.Ms(_jitterMs));
        _loaded.Set(Fmt.Ms(_loadedMs), _loadedMs is { } l && _pingMs is { } p ? (l - p < 30 ? Ui.Green : l - p < 80 ? Ui.Orange : Ui.Red) : null);
        _used.Set($"{_usedMB:0} МБ");
        _colo.Text = _coloCode.Length > 0 ? $"Узел Cloudflare: {_coloCode}" : "";
        var cap = Math.Max(40, Math.Max(_downSeries.Count, _upSeries.Count));
        _chart.Capacity = cap;
        _chart.Set(new LineChart.Series("down", DownColor, _downSeries), new LineChart.Series("up", UpColor, _upSeries));
    }

    public override RichReport? Rich()
    {
        if (_down == null && _pingMs == null) return null;
        var r = new RichReport($"Cloudflare, узел {(_coloCode.Length > 0 ? _coloCode : "?")}");
        static RTone T(double? v) => v is not { } x ? RTone.Muted : x >= 50 ? RTone.Good : x >= 10 ? RTone.Warn : RTone.Bad;
        r.Metrics(new RMetric("Скачивание", $"{FmtSpeed(_down)} Мбит/с", T(_down)), new RMetric("Отдача", $"{FmtSpeed(_up)} Мбит/с", T(_up)),
            new RMetric("Задержка", R.Ms(_pingMs), R.Latency(_pingMs), $"джиттер {R.Ms(_jitterMs)}"),
            new RMetric("Под нагрузкой", R.Ms(_loadedMs), R.Latency(_loadedMs)), new RMetric("Передано", $"{_usedMB:0} МБ"));
        var n = Math.Max(_downSeries.Count, _upSeries.Count);
        if (n > 1)
            r.Chart(new RChart("Скорость во время теста", "Мбит/с", [
                new RSeries("Скачивание", _downSeries.Concat(Enumerable.Repeat<double?>(null, n - _downSeries.Count)).ToList(), RTone.Accent),
                new RSeries("Отдача", _upSeries.Concat(Enumerable.Repeat<double?>(null, n - _upSeries.Count)).ToList(), RTone.Good)]));
        if (_pingMs is { } p && _loadedMs is { } l && l - p > 100)
            r.Note(RTone.Warn, $"Под нагрузкой задержка выросла на {Math.Round(l - p)} мс — признак переполненных буферов (bufferbloat). Помогает SQM/QoS на роутере.");
        return r;
    }
}

// ---------------------------------------------------------------- Мониторинг

public sealed class MonitorTool : ToolView
{
    public enum Kind { Ping, Tcp, Http }
    public sealed class Target
    {
        public string Id = Guid.NewGuid().ToString();
        public Kind Kind;
        public string Address = "";
        public int Port;
        /// <summary>Комментарий пользователя (null — не задан).</summary>
        public string? Comment;
        /// <summary>Группа, например «Камеры» (null — без группы).</summary>
        public string? Group;
        public static string? CleanGroup(string? s) => Clean(s) is { } g ? g.Length > MaxGroup ? g[..MaxGroup].Trim() : g : null;
        public string Label => Kind == Kind.Tcp ? $"{Address}:{Port}" : Address;
        /// <summary>Адрес с комментарием — для уведомлений.</summary>
        public string FullLabel => Comment is { } c ? $"{Label} ({c})" : Label;
        public static string? Clean(string? s)
        {
            var t = (s ?? "").ReplaceLineEndings(" ").Trim();
            return t.Length == 0 ? null : t.Length > MaxComment ? t[..MaxComment] : t;
        }
        public static string Title(Kind k) => k switch { Kind.Ping => "Ping", Kind.Tcp => "TCP-порт", _ => "HTTP(S)" };
    }

    public enum Mark
    {
        None,
        /// <summary>Узел поднялся, пока его не проверяли: точное время неизвестно.</summary>
        Approx,
        /// <summary>Узел убрали из списка или сменили ему адрес.</summary>
        Stopped,
    }

    /// <summary>Запись журнала: одно падение узла.</summary>
    public sealed class Outage
    {
        public string TargetId = "", Label = "", Reason = "";
        public string? Comment;
        public DateTime Start;
        public DateTime? End;
        public Mark Mark;
        [System.Text.Json.Serialization.JsonIgnore]
        public string DurationText
        {
            get
            {
                var d = Fmt.Duration((End ?? DateTime.Now) - Start);
                return Mark == Mark.Approx ? $"не более {d}" : d;
            }
        }
        [System.Text.Json.Serialization.JsonIgnore]
        public string EndText => End is not { } e ? "ещё недоступен" : Mark == Mark.Stopped ? "наблюдение прекращено" : Fmt.DateTimeShort(e);
    }

    sealed class Status
    {
        public DateTime FailSince = DateTime.Now; // первая неудача в текущей серии
        public DateTime? LastCheck;
        public bool? Up;
        public double? LastMs;
        public string? LastError;
        public readonly List<double?> History = new();
        public int Checks, Successes, FailStreak;
        public DateTime Since = DateTime.Now;
        public bool AlertedDown;
        public double? Uptime => Checks > 0 ? Successes * 100.0 / Checks : null;
    }

    const int FailThreshold = 2;
    const int MaxComment = 200;
    const int MaxGroup = 60;
    const int MaxOutages = 500;
    static readonly int[] Intervals = [10, 30, 60, 300];

    readonly List<Target> _targets;
    readonly List<Outage> _outages = Prefs.List<Outage>("monitor.log");
    readonly TextBlock _logText = new() { VerticalAlignment = VerticalAlignment.Center };
    readonly Dictionary<string, Status> _status = new();
    readonly ComboBox _kind;
    readonly TextBox _address = Ui.Field("адрес или имя");
    readonly TextBox _port = Ui.Field("порт", "443", 80);
    readonly TextBox _comment = Ui.Field("комментарий", "", 160, mono: false);
    readonly TextBox _group = Ui.Field("группа", "", 120, mono: false);
    readonly Button _groupPick;
    readonly Ui.RunButton _run;
    readonly StatCard _count = new("Узлов"), _up = new("Доступны"), _down = new("Недоступны"), _state = new("Состояние");
    readonly TextBlock _last = Ui.Caption("");
    readonly Table _table = new(["", "Узел", "Комментарий", "Ответ", "Доступность", "В состоянии", "История", ""],
        ["16", "1.2*", "*", "95", "85", "85", "100", "62"], "Добавьте узлы для проверки");
    int _interval;
    bool _notify;
    CancellationTokenSource? _cts;

    public MonitorTool()
    {
        _targets = Prefs.List<Target>("monitor.targets");
        if (_targets.Count == 0 && !Prefs.Bool("monitor.saved"))
            _targets =
            [
                new() { Kind = Kind.Ping, Address = "8.8.8.8" },
                new() { Kind = Kind.Ping, Address = "1.1.1.1" },
                new() { Kind = Kind.Http, Address = "https://www.microsoft.com" },
                new() { Kind = Kind.Tcp, Address = "github.com", Port = 22 },
            ];
        _interval = (int)Prefs.Long("monitor.interval", 30);
        _notify = Prefs.Bool("monitor.notify");
        _kind = Ui.Combo(["Ping", "TCP-порт", "HTTP(S)"], 0, i => { _port.IsVisible = i == 1; _address.Watermark = i == 2 ? "https://example.com/health" : "адрес или имя"; }, 130);
        _port.IsVisible = false;
        _address.OnEnter(Add);
        _comment.OnEnter(Add);
        _comment.MaxLength = MaxComment;
        _group.OnEnter(Add);
        _group.MaxLength = MaxGroup;
        _groupPick = GroupPicker(_group);
        var list = Ui.Button("Список", () => { }, MaterialIconKind.FormatListBulleted);
        ToolTip.SetTip(list, "Загрузить узлы из CSV или сохранить список для другого компьютера, телефона или Excel");
        var import = new MenuItem { Header = "Импорт из файла…" };
        import.Click += (_, _) => ImportList();
        var export = new MenuItem { Header = "Экспорт в файл…" };
        export.Click += (_, _) => ExportList();
        list.Flyout = new MenuFlyout { Items = { import, export } };
        _run = new Ui.RunButton("Начать мониторинг", "Стоп", Start, Stop);
        var intervalIdx = Math.Max(0, Array.IndexOf(Intervals, _interval));
        UpdateLogButton();
        var log = new Button { Content = Ui.H(6, Ui.Icon(MaterialIconKind.History, 16), _logText), VerticalAlignment = VerticalAlignment.Center };
        ToolTip.SetTip(log, "Журнал падений: когда узел упал, сколько лежал и почему");
        log.Click += (_, _) => ShowLog();
        var top = Ui.V(12,
            Ui.Row(8, _address, _kind, _port, _comment, Ui.H(2, _group, _groupPick), Ui.Button("Добавить", Add, MaterialIconKind.Plus)),
            Ui.Row(12, Ui.H(14, _run,
                    Ui.H(6, Ui.Caption("Интервал"), Ui.Combo(["10 с", "30 с", "1 мин", "5 мин"], intervalIdx, i => { _interval = Intervals[i]; Prefs.SetLong("monitor.interval", _interval); }, 100)),
                    Ui.Check("Уведомления", _notify, v => { _notify = v; Prefs.SetBool("monitor.notify", v); }), log, list),
                _last),
            Ui.Columns(8, _count, _up, _down, _state));
        top.Margin = new Thickness(0, 0, 0, 12);
        DockPanel.SetDock(top, Dock.Top);
        var hint = Ui.Caption("Мониторинг работает, пока приложение открыто (окно можно свернуть), и продолжается после перезапуска. Узел считается упавшим после 2 неудачных проверок подряд.");
        hint.Margin = new Thickness(0, 10, 0, 0);
        DockPanel.SetDock(hint, Dock.Bottom);
        Content = new DockPanel { Children = { top, hint, _table } };
        Render();
    }

    void Save()
    {
        Prefs.SetList("monitor.targets", _targets);
        Prefs.SetBool("monitor.saved", true);
    }

    public void ResumeIfNeeded() { if (Prefs.Bool("monitor.running")) Start(); }

    public void AddPing(string host)
    {
        _kind.SelectedIndex = 0;
        _address.Text = host;
        _comment.Text = "";
        _group.Text = "";
        Add();
    }

    void Add()
    {
        var a = (_address.Text ?? "").Trim();
        if (a.Length == 0) return;
        var kind = (Kind)_kind.SelectedIndex;
        var port = int.TryParse(_port.Text, out var p) ? p : 0;
        if (Problem(kind, a, port) is { } problem) { Toast(problem); return; }
        var t = new Target { Kind = kind, Address = kind == Kind.Http ? a : Validator.Host(a)!, Port = kind == Kind.Tcp ? port : 0, Comment = Target.Clean(_comment.Text), Group = CanonicalGroup(_group.Text) };
        _targets.Add(t);
        Save();
        _address.Text = "";
        _comment.Text = "";
        Render();
        if (_cts != null) _ = Probe(t);
    }

    /// <summary>Текст ошибки или null, если узел можно проверять.</summary>
    public static string? Problem(Kind kind, string address, int port) =>
        address.Length == 0 ? "Введите адрес" :
        (kind == Kind.Http ? address.Any(char.IsWhiteSpace) : Validator.Host(address) == null) ? $"Некорректный адрес: {address}" :
        kind == Kind.Tcp && port is < 1 or > 65535 ? "Порт от 1 до 65535" : null;

    // ---------- Группы ----------

    bool HasGroups => _targets.Any(t => t.Group != null);

    List<string> Groups => _targets.Select(t => t.Group).OfType<string>().Distinct()
        .OrderBy(g => g, StringComparer.Create(System.Globalization.CultureInfo.GetCultureInfo("ru-RU"), true)).ToList();

    /// <summary>Группы по алфавиту, узлы без группы — в конце.</summary>
    List<(string? Group, List<Target> Items)> Sections()
    {
        var r = Groups.Select(g => ((string?)g, _targets.Where(t => t.Group == g).ToList())).ToList();
        var rest = _targets.Where(t => t.Group == null).ToList();
        if (rest.Count > 0) r.Add((null, rest));
        return r;
    }

    /// <summary>«камеры» и «Камеры» — одна группа: берём уже принятое написание.</summary>
    string? CanonicalGroup(string? s) =>
        Target.CleanGroup(s) is not { } g ? null : _targets.Select(t => t.Group).FirstOrDefault(x => string.Equals(x, g, StringComparison.CurrentCultureIgnoreCase)) ?? g;

    void SetGroup(Target t, string? group)
    {
        t.Group = CanonicalGroup(group);
        Save();
        Render();
    }

    /// <summary>Кнопка рядом с полем: выбрать из существующих групп.</summary>
    Button GroupPicker(TextBox field)
    {
        var b = new Button { Content = Ui.Icon(MaterialIconKind.FolderOutline, 16, Ui.Secondary), Background = Brushes.Transparent, Padding = new Thickness(5), IsVisible = HasGroups };
        ToolTip.SetTip(b, "Выбрать группу");
        var menu = new MenuFlyout();
        menu.Opening += (_, _) =>
        {
            menu.Items.Clear();
            foreach (var g in Groups.Prepend(""))
            {
                var mi = new MenuItem { Header = new TextBlock { Text = g.Length > 0 ? g : "Без группы" } };
                mi.Click += (_, _) => field.Text = g;
                menu.Items.Add(mi);
            }
        };
        b.Flyout = menu;
        return b;
    }

    ContextMenu NodeMenu(Target t)
    {
        MenuItem Item(string text, Action act, bool enabled = true)
        {
            var mi = new MenuItem { Header = new TextBlock { Text = text }, IsEnabled = enabled };
            mi.Click += (_, e) => { e.Handled = true; act(); };
            return mi;
        }
        var m = new ContextMenu();
        m.Items.Add(Item("Изменить…", () => Edit(t)));
        if (HasGroups)
        {
            var sub = new MenuItem { Header = "Группа" };
            foreach (var g in Groups) sub.Items.Add(Item(g, () => SetGroup(t, g), t.Group != g));
            sub.Items.Add(new Separator());
            sub.Items.Add(Item("Без группы", () => SetGroup(t, null), t.Group != null));
            m.Items.Add(sub);
        }
        m.Items.Add(Item("Скопировать адрес", () => Ui.Copy(this, t.Label)));
        m.Items.Add(new Separator());
        m.Items.Add(Item("Убрать", () => Remove(t)));
        return m;
    }

    // ---------- Импорт и экспорт списка ----------

    static readonly Avalonia.Platform.Storage.FilePickerFileType CsvType = new("Список узлов (CSV, текст)") { Patterns = ["*.csv", "*.txt"] };

    async void ImportList()
    {
        if (TopLevel.GetTopLevel(this) is not { } top) return;
        try
        {
            var files = await top.StorageProvider.OpenFilePickerAsync(new() { Title = "Список узлов", AllowMultiple = false, FileTypeFilter = [CsvType, new("Все файлы") { Patterns = ["*"] }] });
            if (files.Count == 0) return;
            await using var st = await files[0].OpenReadAsync();
            var buf = new MemoryStream();
            var chunk = new byte[81920];
            for (int n; (n = await st.ReadAsync(chunk)) > 0 && buf.Length <= MonitorList.MaxBytes;) buf.Write(chunk, 0, n);
            var (rows, errors) = MonitorList.Parse(buf.ToArray());
            Notice(Merge(rows, errors));
        }
        catch (Exception e) { Notice($"Не удалось прочитать файл: {e.Message}"); }
    }

    async void ExportList()
    {
        if (_targets.Count == 0) { Toast("Список узлов пуст"); return; }
        if (TopLevel.GetTopLevel(this) is not { } top) return;
        try
        {
            var file = await top.StorageProvider.SaveFilePickerAsync(new() { Title = "Сохранить список узлов", SuggestedFileName = "Узлы мониторинга.csv", DefaultExtension = "csv", FileTypeChoices = [new("CSV") { Patterns = ["*.csv"] }] });
            if (file == null) return;
            var data = MonitorList.Export(Sections().SelectMany(s => s.Items).Select(t => new MonitorList.Row(t.Kind, t.Address, t.Port, t.Comment, t.Group)));
            await using var st = await file.OpenWriteAsync();
            st.SetLength(0);
            await st.WriteAsync(data);
            Toast($"Сохранено: {file.Name}");
        }
        catch (Exception e) { Notice($"Не удалось сохранить файл: {e.Message}"); }
    }

    /// <summary>Добавляет новые узлы; у тех, что уже есть, обновляет комментарий и группу, если они заданы в файле.</summary>
    string Merge(List<MonitorList.Row> rows, List<string> errors)
    {
        int updated = 0, same = 0;
        var added = new List<Target>();
        foreach (var r in rows)
        {
            var group = CanonicalGroup(r.Group);
            if (_targets.Find(t => t.Kind == r.Kind && t.Port == r.Port && string.Equals(t.Address, r.Address, StringComparison.OrdinalIgnoreCase)) is { } old)
            {
                var (c, g) = (r.Comment ?? old.Comment, group ?? old.Group);
                if (c == old.Comment && g == old.Group) { same++; continue; }
                (old.Comment, old.Group) = (c, g);
                updated++;
                continue;
            }
            var n = new Target { Kind = r.Kind, Address = r.Address, Port = r.Port, Comment = r.Comment, Group = group };
            _targets.Add(n);
            added.Add(n);
        }
        Save();
        Render();
        if (_cts != null) foreach (var t in added) _ = Probe(t);
        return MonitorList.Summary(added.Count, updated, same, errors);
    }

    void Notice(string text)
    {
        var w = Dialog("Список узлов", 460);
        w.SizeToContent = SizeToContent.Height;
        w.CanResize = false;
        var ok = Ui.Button("OK", () => w.Close(), accent: true);
        ok.HorizontalAlignment = HorizontalAlignment.Right;
        w.Content = Ui.V(14, Ui.Text(text, 13, wrap: true), ok).Also(v => v.Margin = new Thickness(18));
        ShowDialog(w);
    }

    static Window Dialog(string title, double width) => new()
    {
        Title = title, Width = width, WindowStartupLocation = WindowStartupLocation.CenterOwner,
        Background = new SolidColorBrush(Color.Parse("#15191E")),
    };

    void ShowDialog(Window w)
    {
        if ((TopLevel.GetTopLevel(this) as Window ?? MainWindow.Instance) is { } o) w.ShowDialog(o); else w.Show();
    }

    /// <summary>Правка узла: тип, адрес, порт и комментарий. При смене адреса статистика начинается заново.</summary>
    void Edit(Target t)
    {
        var address = Ui.Field("адрес или имя", t.Address);
        var port = Ui.Field("порт", t.Port > 0 ? t.Port.ToString() : "443", 90);
        port.HorizontalAlignment = HorizontalAlignment.Left;
        var comment = Ui.Field("например, сервер 1С, отвечает Иванов", t.Comment ?? "", mono: false);
        comment.MaxLength = MaxComment;
        var group = Ui.Field("например, Камеры или Филиал 2", t.Group ?? "", mono: false);
        group.MaxLength = MaxGroup;
        var error = Ui.Text("", 13, Ui.Red, wrap: true);
        error.IsVisible = false;
        Control Line(string key, Control c) => new Grid
        {
            ColumnDefinitions = new("110,*"),
            Children = { Ui.Text(key, 13, Ui.Secondary).Also(x => x.VerticalAlignment = VerticalAlignment.Center), c.Also(x => Grid.SetColumn(x, 1)) },
        };
        var portLine = Line("Порт", port);
        portLine.IsVisible = t.Kind == Kind.Tcp;
        var kindBox = Ui.Combo(["Ping", "TCP-порт", "HTTP(S)"], (int)t.Kind, i => portLine.IsVisible = i == (int)Kind.Tcp, 150);
        kindBox.HorizontalAlignment = HorizontalAlignment.Left;
        var w = Dialog("Узел", 520);
        w.SizeToContent = SizeToContent.Height;
        w.CanResize = false;
        void Apply()
        {
            var kind = (Kind)kindBox.SelectedIndex;
            var a = (address.Text ?? "").Trim();
            var p = kind != Kind.Tcp ? 0 : int.TryParse(port.Text, out var n) ? n : 0;
            if (Problem(kind, a, p) is { } problem) { error.Text = problem; error.IsVisible = true; return; }
            if (kind != Kind.Http) a = Validator.Host(a)!;
            t.Comment = Target.Clean(comment.Text);
            t.Group = CanonicalGroup(group.Text);
            if (kind != t.Kind || a != t.Address || p != t.Port)
            {
                (t.Kind, t.Address, t.Port) = (kind, a, p);
                _status.Remove(t.Id);
                CloseOutage(t.Id, Mark.Stopped);
                if (_cts != null && _targets.Contains(t)) _ = Probe(t);
            }
            Save();
            Render();
            w.Close();
        }
        address.OnEnter(Apply);
        port.OnEnter(Apply);
        comment.OnEnter(Apply);
        group.OnEnter(Apply);
        var buttons = Ui.H(8, Ui.Button("Отмена", () => w.Close()), Ui.Button("Сохранить", Apply, accent: true));
        buttons.HorizontalAlignment = HorizontalAlignment.Right;
        w.Content = Ui.V(10,
            Ui.Headline("Узел"),
            Line("Проверка", kindBox), Line("Адрес", address), portLine, Line("Комментарий", comment), Line("Группа", Ui.Row(4, group, GroupPicker(group))),
            error,
            Ui.Caption("Комментарий виден в списке, в уведомлениях и в отчётах. При смене адреса, порта или типа статистика узла начинается заново."),
            buttons).Also(v => v.Margin = new Thickness(18));
        ShowDialog(w);
    }

    // ---------- Журнал падений ----------

    void OpenOutage(Target t, DateTime since, string reason)
    {
        // Запись могла остаться с прошлого запуска: узел всё это время лежал.
        if (_outages.Any(o => o.TargetId == t.Id && o.End == null)) return;
        _outages.Add(new Outage { TargetId = t.Id, Label = t.Label, Comment = t.Comment, Reason = reason, Start = since });
        if (_outages.Count > MaxOutages) _outages.RemoveRange(0, _outages.Count - MaxOutages);
        SaveLog();
    }

    void CloseOutage(string id, Mark mark)
    {
        if (_outages.FindLast(o => o.TargetId == id && o.End == null) is not { } o) return;
        o.End = DateTime.Now;
        o.Mark = mark;
        SaveLog();
    }

    void SaveLog()
    {
        Prefs.SetList("monitor.log", _outages);
        UpdateLogButton();
    }

    void UpdateLogButton() => _logText.Text = $"Журнал ({_outages.Count})";

    void ShowLog()
    {
        var w = Dialog("Журнал падений", 900);
        w.Height = 520;
        var table = new Table(["", "Узел", "Причина", "Начало", "Конец", "Длительность"], ["16", "*", "150", "110", "160", "150"], "Падений не было");
        void Fill() => table.SetRows(_outages.AsEnumerable().Reverse().Select(o => new Table.Row(
            Ui.Text("●", 12, o.End == null ? Ui.Red : Ui.Secondary),
            Table.Cell2(o.Label, o.Comment ?? "", mono: true).Also(c => { if (o.Comment != null) ToolTip.SetTip(c, o.Comment); }),
            Table.Cell(o.Reason).Also(c => ToolTip.SetTip(c, o.Reason)),
            Table.Cell(Fmt.DateTimeShort(o.Start)),
            Table.Cell(o.EndText, o.End == null ? Ui.Red : null),
            Table.Cell(o.DurationText)) { Tall = true }));
        Fill();
        var sure = false;
        var clearText = new TextBlock { Text = "Очистить журнал" };
        var clear = new Button { Content = clearText, VerticalAlignment = VerticalAlignment.Center };
        clear.Click += (_, _) =>
        {
            if (!sure) { sure = true; clearText.Text = "Точно очистить?"; return; }
            sure = false;
            clearText.Text = "Очистить журнал";
            _outages.RemoveAll(o => o.End != null); // незавершённые падения остаются
            SaveLog();
            Fill();
        };
        var head = Ui.Row(10, Ui.Caption($"Падение записывается после {FailThreshold} неудачных проверок подряд; начало — время первой из них. «Не более» — узел поднялся, пока мониторинг не работал. Хранятся последние {MaxOutages} записей."), clear);
        head.Margin = new Thickness(0, 0, 0, 10);
        DockPanel.SetDock(head, Dock.Top);
        w.Content = new DockPanel { Margin = new Thickness(16), Children = { head, table } };
        ShowDialog(w);
    }

    void Remove(Target t)
    {
        _targets.Remove(t);
        _status.Remove(t.Id);
        CloseOutage(t.Id, Mark.Stopped);
        Save();
        Render();
    }

    async void Start()
    {
        if (_cts != null) return;
        var cts = _cts = new CancellationTokenSource();
        Prefs.SetBool("monitor.running", true);
        _run.SetRunning(true);
        Render();
        try
        {
            while (!cts.IsCancellationRequested)
            {
                await Task.WhenAll(_targets.ToList().Select(Probe));
                _last.Text = $"проверено {Fmt.Time(DateTime.Now)}";
                await Task.Delay(TimeSpan.FromSeconds(_interval), cts.Token);
            }
        }
        catch (OperationCanceledException) { }
    }

    void Stop()
    {
        _cts?.Cancel();
        _cts = null;
        Prefs.SetBool("monitor.running", false);
        _run.SetRunning(false);
        Render();
    }

    /// <summary>Время ответа в мс или текст ошибки.</summary>
    public static async Task<(double? Ms, string? Error)> Check(Target t)
    {
        switch (t.Kind)
        {
            case Kind.Ping:
            {
                var addr = await Validator.ResolveAsync(t.Address);
                if (addr == null) return (null, "имя не найдено");
                var r = await Icmp.SendAsync(addr, 3000);
                return Icmp.Reached(r.Status) ? (r.Ms, null) : (null, "нет ответа");
            }
            case Kind.Tcp:
            {
                var sw = Stopwatch.StartNew();
                try
                {
                    using var c = new TcpClient();
                    using var cts = new CancellationTokenSource(3000);
                    await c.ConnectAsync(t.Address, t.Port, cts.Token);
                    return (sw.Elapsed.TotalMilliseconds, null);
                }
                catch (SocketException e) when (e.SocketErrorCode == SocketError.ConnectionRefused) { return (null, "порт закрыт"); }
                catch (SocketException e) when (e.SocketErrorCode == SocketError.HostNotFound) { return (null, "имя не найдено"); }
                catch { return (null, "нет ответа"); }
            }
            default:
            {
                var url = t.Address.Contains("://") ? t.Address : "https://" + t.Address;
                var sw = Stopwatch.StartNew();
                try
                {
                    using var c = new HttpClient { Timeout = TimeSpan.FromSeconds(10) };
                    c.DefaultRequestHeaders.UserAgent.ParseAdd("SysAdminTool/1.10 monitor (Windows)");
                    using var resp = await c.GetAsync(url);
                    if ((int)resp.StatusCode >= 400) return (null, $"HTTP {(int)resp.StatusCode}");
                    await resp.Content.ReadAsByteArrayAsync();
                    return (sw.Elapsed.TotalMilliseconds, null);
                }
                catch (TaskCanceledException) { return (null, "нет ответа"); }
                catch (HttpRequestException e) when (e.InnerException is SocketException se && se.SocketErrorCode == SocketError.HostNotFound) { return (null, "имя не найдено"); }
                catch (HttpRequestException e) when (e.InnerException is System.Security.Authentication.AuthenticationException) { return (null, "ошибка сертификата"); }
                catch (Exception e) { return (null, e.InnerException?.Message ?? e.Message); }
            }
        }
    }

    async Task Probe(Target t)
    {
        // Проверяем копию: адрес могут изменить, пока идёт проверка, — тогда результат уже не нужен.
        var c = new Target { Kind = t.Kind, Address = t.Address, Port = t.Port };
        var (ms, err) = await Task.Run(() => Check(c));
        if (!_targets.Contains(t) || t.Kind != c.Kind || t.Address != c.Address || t.Port != c.Port) return;
        if (!_status.TryGetValue(t.Id, out var s)) _status[t.Id] = s = new Status();
        var now = DateTime.Now;
        // Был ли перерыв в проверках (перезапуск, пауза, сон компьютера).
        var gap = s.LastCheck is not { } lc || (now - lc).TotalSeconds > _interval * 2 + 60;
        s.LastCheck = now;
        s.Checks++;
        s.History.Add(ms);
        if (s.History.Count > 40) s.History.RemoveAt(0);
        s.LastMs = ms; s.LastError = err;
        if (ms != null)
        {
            s.Successes++; s.FailStreak = 0;
            CloseOutage(t.Id, gap ? Mark.Approx : Mark.None);
            if (s.Up != true)
            {
                if (s.AlertedDown && _notify) Notifier.Send($"Снова доступен: {t.FullLabel}", $"Был недоступен {Fmt.Duration(now - s.Since)}");
                s.Up = true; s.Since = now; s.AlertedDown = false;
            }
        }
        else
        {
            s.FailStreak++;
            if (s.FailStreak == 1) s.FailSince = now;
            if (s.Up == null || (s.Up == true && s.FailStreak >= FailThreshold)) { s.Up = false; s.Since = now; }
            if (s.Up == false && !s.AlertedDown && s.FailStreak >= FailThreshold)
            {
                s.AlertedDown = true;
                OpenOutage(t, s.FailSince, err ?? "нет ответа");
                if (_notify) Notifier.Send($"Недоступен: {t.FullLabel}", err ?? "нет ответа");
            }
        }
        Render();
    }

    void Render()
    {
        var up = _targets.Count(t => _status.GetValueOrDefault(t.Id)?.Up == true);
        var down = _targets.Count(t => _status.GetValueOrDefault(t.Id)?.Up == false);
        _count.Set(_targets.Count.ToString());
        _up.Set(up.ToString(), up > 0 ? Ui.Green : null);
        _down.Set(down.ToString(), down > 0 ? Ui.Red : null);
        _state.Set(_cts != null ? "идёт" : "остановлен", _cts != null ? Ui.Green : Ui.Secondary);
        _groupPick.IsVisible = HasGroups;
        var now = DateTime.Now;
        Table.Row Node(Target t)
        {
            var s = _status.GetValueOrDefault(t.Id);
            var dot = Ui.Text("●", 12, s?.Up == true ? Ui.Green : s?.Up == false ? Ui.Red : Ui.Secondary);
            var bars = new HistoryBars { Capacity = 25, Width = 100, Height = 16 };
            bars.Set(s?.History ?? []);
            var del = new Button { Content = Ui.Icon(MaterialIconKind.TrashCanOutline, 15, Ui.Secondary), Background = Brushes.Transparent, Padding = new Thickness(4) };
            ToolTip.SetTip(del, "Убрать из списка");
            del.Click += (_, _) => Remove(t);
            var edit = new Button { Content = Ui.Icon(MaterialIconKind.Pencil, 15, Ui.Secondary), Background = Brushes.Transparent, Padding = new Thickness(4) };
            ToolTip.SetTip(edit, "Изменить");
            edit.Click += (_, _) => Edit(t);
            var node = Table.Cell2(t.Label, Target.Title(t.Kind), mono: true);
            ToolTip.SetTip(node, t.Label);
            var comment = Ui.Text(t.Comment ?? "—", 13, t.Comment == null ? Ui.Secondary : null, wrap: true);
            comment.MaxLines = 2;
            comment.TextTrimming = TextTrimming.CharacterEllipsis;
            if (t.Comment != null) ToolTip.SetTip(comment, t.Comment);
            return new Table.Row(dot,
                node, comment,
                Table.Cell(s?.LastMs is { } ms ? Fmt.Ms(ms) : s?.LastError ?? "—", s?.LastError != null ? Ui.Red : null),
                Table.Cell(s?.Uptime is { } u ? $"{u.F(1)}%" : "—", mono: true),
                Table.Cell(s?.Up != null ? Fmt.Duration(now - s.Since) : "—", Ui.Secondary),
                bars, Ui.H(2, edit, del)) { Tall = true, OnDoubleClick = _ => Edit(t), ContextMenu = NodeMenu(t) };
        }
        Table.Row GroupRow(string? group, List<Target> items)
        {
            var ups = items.Select(t => _status.GetValueOrDefault(t.Id)?.Up).ToList();
            var text = ups.All(u => u == null) ? $"узлов: {items.Count}" : $"доступны {ups.Count(u => u == true)} из {items.Count}";
            return new Table.Row(Ui.H(8, Ui.Text(group ?? "Без группы", 13, null, FontWeight.SemiBold), Ui.Text(text, 12, ups.Contains(false) ? Ui.Red : Ui.Secondary))) { Header = true };
        }
        _table.SetRows(HasGroups ? Sections().SelectMany(g => g.Items.Select(Node).Prepend(GroupRow(g.Group, g.Items))) : _targets.Select(Node));
    }

    public override RichReport? Rich()
    {
        if (_targets.Count == 0) return null;
        var r = new RichReport($"Интервал проверки {_interval} с");
        var up = _targets.Count(t => _status.GetValueOrDefault(t.Id)?.Up == true);
        var down = _targets.Count(t => _status.GetValueOrDefault(t.Id)?.Up == false);
        r.Metrics(new RMetric("Узлов", $"{_targets.Count}"), new RMetric("Доступны", $"{up}", RTone.Good), new RMetric("Недоступны", $"{down}", down > 0 ? RTone.Bad : RTone.Muted));
        var withComments = _targets.Any(t => t.Comment != null);
        var withGroups = HasGroups;
        string[] head = [.. withGroups ? new[] { "Группа" } : [], .. withComments ? new[] { "Узел", "Комментарий" } : ["Узел"], "Тип", "Состояние", ">Отклик", ">Доступность", ">Проверок", "В состоянии"];
        r.Table(head, (withGroups ? Sections().SelectMany(g => g.Items) : _targets).Select(t =>
        {
            var s = _status.GetValueOrDefault(t.Id);
            var (state, tone) = s?.Up switch { true => ("доступен", RTone.Good), false => ("недоступен", RTone.Bad), _ => ("не проверен", RTone.Muted) };
            RCell[] node = withComments ? [R.C(t.Label, mono: true), R.C(t.Comment ?? "")] : [R.C(t.Label, mono: true)];
            if (withGroups) node = [R.C(t.Group ?? "—"), .. node];
            return node.Concat(new[]
            {
                R.C(Target.Title(t.Kind)), R.C(state, tone), R.C(s?.LastMs is { } m ? R.Ms(m) : s?.LastError ?? "—"),
                R.C(s?.Uptime is { } u ? $"{u.F(1)} %" : "—", (s?.Uptime ?? 100) < 99 ? RTone.Warn : RTone.Plain),
                R.C(s != null ? $"{s.Checks}" : "—"), R.C(s != null ? Fmt.Duration(DateTime.Now - s.Since) : "—"),
            }).ToArray();
        }));
        if (_outages.Count > 0)
        {
            r.Heading("Журнал падений", _outages.Count > 50 ? $"последние 50 из {_outages.Count}" : null);
            r.Table(["Узел", "Комментарий", "Причина", "Начало", "Конец", "Длительность"], _outages.TakeLast(50).Reverse().Select(o => new[]
            {
                R.C(o.Label, mono: true), R.C(o.Comment ?? ""), R.C(o.Reason), R.C(Fmt.DateTimeShort(o.Start)),
                R.C(o.EndText, o.End == null ? RTone.Bad : RTone.Plain), R.C(o.DurationText),
            }));
        }
        foreach (var t in _targets)
            if (_status.GetValueOrDefault(t.Id)?.History is { Count: > 1 } h)
                r.Chart(new RChart(t.FullLabel, "мс", [new RSeries("", h.ToList())]) { Marks = Enumerable.Range(0, h.Count).Where(i => h[i] == null).ToList() });
        return r;
    }
}

// ---------------------------------------------------------------- Сканер портов

public static class Ports
{
    public static readonly Dictionary<int, string> Common = new()
    {
        [20] = "FTP-data", [21] = "FTP", [22] = "SSH", [23] = "Telnet", [25] = "SMTP", [53] = "DNS", [67] = "DHCP",
        [80] = "HTTP", [110] = "POP3", [111] = "RPC", [123] = "NTP", [135] = "MS-RPC", [139] = "NetBIOS", [143] = "IMAP",
        [161] = "SNMP", [389] = "LDAP", [443] = "HTTPS", [445] = "SMB", [465] = "SMTPS", [514] = "Syslog",
        [548] = "AFP", [554] = "RTSP", [587] = "Submission", [631] = "IPP", [636] = "LDAPS", [873] = "rsync",
        [993] = "IMAPS", [995] = "POP3S", [1080] = "SOCKS", [1194] = "OpenVPN", [1433] = "MSSQL", [1521] = "Oracle",
        [1723] = "PPTP", [1883] = "MQTT", [2049] = "NFS", [2375] = "Docker", [3000] = "Dev", [3128] = "Squid",
        [3306] = "MySQL", [3389] = "RDP", [5000] = "UPnP/Dev", [5060] = "SIP", [5222] = "XMPP", [5432] = "PostgreSQL",
        [5900] = "VNC", [5985] = "WinRM", [6379] = "Redis", [6443] = "Kubernetes", [7000] = "AirPlay",
        [8000] = "HTTP-alt", [8080] = "HTTP-proxy", [8443] = "HTTPS-alt", [8888] = "HTTP-alt", [9000] = "Dev",
        [9090] = "Prometheus", [9100] = "Printer", [9200] = "Elasticsearch", [10000] = "Webmin", [27017] = "MongoDB",
    };

    /// <summary>«22,80,8000-8010» → список портов.</summary>
    public static List<int>? ParseList(string s)
    {
        var o = new SortedSet<int>();
        foreach (var part in s.Split([',', ' '], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            if (part.Contains('-'))
            {
                var ab = part.Split('-', 2);
                if (!int.TryParse(ab[0], out var a) || !int.TryParse(ab[1], out var b) || a is < 1 or > 65535 || b is < 1 or > 65535 || a > b) return null;
                for (var p = a; p <= b; p++) o.Add(p);
            }
            else
            {
                if (!int.TryParse(part, out var p) || p is < 1 or > 65535) return null;
                o.Add(p);
            }
        }
        return o.Count > 0 ? o.ToList() : null;
    }
}

public sealed class PortScanTool : ToolView
{
    readonly TextBox _host = Ui.Field("Хост или IP", "scanme.nmap.org");
    readonly TextBox _from = Ui.Field("с", "1", 80), _to = Ui.Field("по", "1024", 80), _list = Ui.Field("22,80,443,8000-8100", "22,80,443,8000-8100", 260);
    readonly Ui.Segmented _mode;
    readonly StackPanel _rangeBox, _listBox;
    readonly Ui.RunButton _run;
    readonly ProgressBar _progress = new() { Minimum = 0, Maximum = 1, Height = 6 };
    readonly TextBlock _status = Ui.Caption("");
    readonly Table _table = new(["Порт", "Сервис", "Отклик", ""], ["90", "*", "100", "120"], "Открытые порты появятся здесь");
    readonly List<(int Port, long Ms)> _open = new();
    int _timeout = 800, _done, _total;
    CancellationTokenSource? _cts;
    string _target = "";

    public PortScanTool()
    {
        _run = new Ui.RunButton("Сканировать", "Стоп", Start, () => _cts?.Cancel());
        _host.OnEnter(Start);
        _rangeBox = Ui.H(6, Ui.Caption("Порты"), _from, Ui.Caption("—"), _to);
        _listBox = Ui.H(6, Ui.Caption("Порты"), _list);
        _mode = new Ui.Segmented(["Популярные", "Диапазон", "Список"], 0, i => { _rangeBox.IsVisible = i == 1; _listBox.IsVisible = i == 2; });
        _rangeBox.IsVisible = _listBox.IsVisible = false;
        var top = Ui.V(10,
            Ui.Row(8, _host, _run),
            Ui.H(14, _mode, _rangeBox, _listBox,
                Ui.H(6, Ui.Caption("Таймаут"), new Ui.Segmented(["300 мс", "800 мс", "2 с"], 1, i => _timeout = new[] { 300, 800, 2000 }[i]))),
            _progress, _status);
        top.Margin = new Thickness(0, 0, 0, 12);
        DockPanel.SetDock(top, Dock.Top);
        Content = new DockPanel { Children = { top, _table } };
    }

    public void StartFor(string host, int port)
    {
        _cts?.Cancel();
        _host.Text = host;
        if (port > 0) { _mode.Select(2, true); _list.Text = port.ToString(); }
        Start();
    }

    async void Start()
    {
        var h = Validator.Host(_host.Text);
        if (h == null) { _status.Text = "Некорректный адрес"; return; }
        List<int>? ports = _mode.Selected switch
        {
            0 => Ports.Common.Keys.Order().ToList(),
            1 => int.TryParse(_from.Text, out var a) && int.TryParse(_to.Text, out var b) && a is >= 1 and <= 65535 && b is >= 1 and <= 65535 && a <= b
                ? Enumerable.Range(a, b - a + 1).ToList() : null,
            _ => Ports.ParseList(_list.Text ?? ""),
        };
        if (ports == null) { _status.Text = _mode.Selected == 1 ? "Некорректный диапазон" : "Некорректный список портов"; return; }
        _cts?.Cancel();
        var cts = _cts = new CancellationTokenSource();
        _open.Clear(); _done = 0; _total = ports.Count; _target = h;
        Render();
        _run.SetRunning(true);
        _status.Text = "Разрешение имени…";
        var addr = await Validator.ResolveAsync(h);
        if (addr == null) { _status.Text = $"Не удалось разрешить {h}"; Done(cts); return; }
        _status.Text = $"Сканирование {addr}…";
        var sw = Stopwatch.StartNew();
        using var sem = new SemaphoreSlim(128);
        var timeout = _timeout;
        var lastRender = DateTime.UtcNow;
        var tasks = ports.Select(async p =>
        {
            await sem.WaitAsync();
            try
            {
                if (cts.IsCancellationRequested) return;
                var s0 = Stopwatch.StartNew();
                var ok = false;
                try
                {
                    using var c = new TcpClient(addr.AddressFamily);
                    using var t = CancellationTokenSource.CreateLinkedTokenSource(cts.Token);
                    t.CancelAfter(timeout);
                    await c.ConnectAsync(addr, p, t.Token);
                    ok = true;
                }
                catch { }
                var ms = s0.ElapsedMilliseconds;
                Ui.Post(() =>
                {
                    if (_cts != cts) return;
                    _done++;
                    if (ok) { _open.Add((p, ms)); _open.Sort((x, y) => x.Port.CompareTo(y.Port)); Render(); }
                    else if ((DateTime.UtcNow - lastRender).TotalMilliseconds > 150) { lastRender = DateTime.UtcNow; Progress(); }
                });
            }
            finally { sem.Release(); }
        }).ToList();
        await Task.WhenAll(tasks);
        await Task.Delay(50);
        if (_cts == cts)
            _status.Text = cts.IsCancellationRequested
                ? $"Остановлено: проверено {_done} из {_total}"
                : $"Готово за {sw.Elapsed.TotalSeconds.F(1)} с: открыто {_open.Count} из {_total} ({addr})";
        Progress();
        Done(cts);
    }

    void Done(CancellationTokenSource cts)
    {
        if (_cts != cts) return;
        _cts = null;
        _run.SetRunning(false);
    }

    void Progress() => _progress.Value = _total == 0 ? 0 : (double)_done / _total;

    void Render()
    {
        Progress();
        var ip = _target;
        _table.SetRows(_open.Select(o =>
        {
            var svc = Ports.Common.GetValueOrDefault(o.Port, "");
            var scheme = o.Port switch { 80 or 8000 or 8080 or 8888 or 3000 or 5000 or 9000 or 9090 or 10000 => "http", 443 or 8443 or 6443 => "https", _ => null };
            var actions = Ui.H(4);
            if (scheme != null) actions.Children.Add(Ui.Button("Открыть", () => Shell.Open($"{scheme}://{ip}:{o.Port}/"), MaterialIconKind.OpenInNew));
            return new Table.Row(
                Table.Cell(o.Port.ToString(), Ui.Green, mono: true, weight: FontWeight.SemiBold),
                Table.Cell(svc.Length > 0 ? svc : "—", svc.Length > 0 ? null : Ui.Secondary),
                Table.Cell($"{o.Ms} мс", Ui.Secondary, mono: true),
                actions)
            { ContextMenu = ToolRouter.DeviceMenu(this, ip, port: o.Port, scheme: scheme) };
        }));
    }

    public override RichReport? Rich()
    {
        if (_total == 0) return null;
        var r = new RichReport($"Узел {_target}");
        r.Metrics(new RMetric("Проверено", $"{_done} из {_total}"), new RMetric("Открыто", $"{_open.Count}", _open.Count > 0 ? RTone.Accent : RTone.Muted));
        r.Text(_status.Text);
        r.Table(["Порт", "Состояние", ">Отклик", "Служба"], _open.OrderBy(o => o.Port).Select(o => new[]
        {
            R.C($"{o.Port}", mono: true), R.C("открыт", RTone.Good), R.C($"{o.Ms} мс"), R.C(Ports.Common.GetValueOrDefault(o.Port, "")),
        }));
        return r;
    }
}
