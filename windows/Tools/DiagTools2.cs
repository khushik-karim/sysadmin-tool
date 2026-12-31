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
        c.DefaultRequestHeaders.UserAgent.ParseAdd("SysAdminTool/1.23 speedtest (Windows)");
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

/// <summary>Тихие часы: каждый день с одного времени до другого, можно через полночь. Время — в минутах от начала суток.</summary>
public static class QuietHours
{
    public static bool On { get => Prefs.Bool("monitor.quiet"); set => Prefs.SetBool("monitor.quiet", value); }
    public static int From { get => (int)Prefs.Long("monitor.quiet.from", 23 * 60); set => Prefs.SetLong("monitor.quiet.from", value); }
    public static int To { get => (int)Prefs.Long("monitor.quiet.to", 7 * 60); set => Prefs.SetLong("monitor.quiet.to", value); }

    public static bool Active => On && Contains((int)DateTime.Now.TimeOfDay.TotalMinutes, From, To);
    internal static bool Contains(int m, int from, int to) => from <= to ? m >= from && m < to : m >= from || m < to;
}

public sealed partial class MonitorTool : ToolView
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
        /// <summary>До какого времени узел не проверять (null — проверять, MaxValue — пока не возобновят).</summary>
        public DateTime? PausedUntil;
        /// <summary>Узел, через который виден этот (роутер филиала). Пока тот лежит, об этом не сообщаем.</summary>
        public string? Parent;
        /// <summary>Своё правило уведомлений (null — как у группы или общее).</summary>
        public AlertRule? Rule;
        /// <summary>Комментарий, а без него адрес: «Роутер офиса».</summary>
        [System.Text.Json.Serialization.JsonIgnore]
        public string ShortName => Comment ?? Label;
        [System.Text.Json.Serialization.JsonIgnore]
        public bool Paused => PausedUntil > DateTime.Now;
        [System.Text.Json.Serialization.JsonIgnore]
        public string PauseText => PausedUntil is not { } d || d.Year == 9999 ? "без срока" :
            "до " + d.ToString(d.Date == DateTime.Today ? "HH:mm" : "dd.MM HH:mm", System.Globalization.CultureInfo.InvariantCulture);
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
        public string? Cause;       // недоступен из-за этого узла
        public bool Held;           // лежал вместе с узлом, от которого зависит
        public DateTime? FreeSince; // когда тот узел поднялся
        public int SlowRun, OkRun;  // медленных и нормальных ответов подряд
        public bool SlowAlerted;    // о медленном отклике уже сообщили
        public void Free() { Cause = null; Held = false; FreeSince = null; }
        public double? Uptime => Checks > 0 ? Successes * 100.0 / Checks : null;
    }

    const int MaxComment = 200;
    const int MaxGroup = 60;
    const int MaxOutages = 500;
    /// <summary>Сколько ждать зависимые узлы после восстановления главного: им нужно время загрузиться.</summary>
    const int GraceSeconds = 120;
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
        ["16", "1.2*", "*", "95", "85", "95", "100", "90"], "Добавьте узлы для проверки");
    readonly ComboBox _intervalBox;
    int _interval;
    bool _notify;
    CancellationTokenSource? _cts;
    readonly TextBlock _hint = Ui.Caption("");

    /// <summary>Изменился список или состояние узлов (для значка в трее).</summary>
    public event Action? Changed;
    public bool Running => _cts != null;
    public int DownCount => _targets.Count(t => _status.GetValueOrDefault(t.Id)?.Up == false);
    public string Summary
    {
        get
        {
            if (!Running) return "Мониторинг остановлен";
            if (_targets.Count == 0) return "Нет узлов для проверки";
            var paused = _targets.Count(t => t.Paused);
            if (paused == _targets.Count) return "Все узлы на паузе";
            return $"Доступны {_targets.Count(t => _status.GetValueOrDefault(t.Id)?.Up == true)} из {_targets.Count - paused}"
                + (paused > 0 ? $", на паузе {paused}" : "") + (QuietHours.Active ? ". Тихие часы" : "");
        }
    }
    public void Toggle() { if (Running) Stop(); else Start(); }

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
        _run = new Ui.RunButton("Начать", "Стоп", Start, Stop);
        var intervalIdx = Math.Max(0, Array.IndexOf(Intervals, _interval));
        _intervalBox = Ui.Combo(["10 с", "30 с", "1 мин", "5 мин"], intervalIdx, i => { _interval = Intervals[i]; Prefs.SetLong("monitor.interval", _interval); }, 100);
        UpdateLogButton();
        var log = new Button { Content = Ui.H(6, Ui.Icon(MaterialIconKind.History, 16), _logText), VerticalAlignment = VerticalAlignment.Center };
        ToolTip.SetTip(log, "Журнал падений: когда узел упал, сколько лежал и почему");
        log.Click += (_, _) => ShowLog();
        var settings = Ui.Button("Настройки", ShowSettings, MaterialIconKind.CogOutline);
        ToolTip.SetTip(settings, "Уведомления, работа в фоне и автозапуск");
        var rules = Ui.Button("Правила", ShowRules, MaterialIconKind.BellOutline);
        ToolTip.SetTip(rules, "Когда и куда сообщать: для всех узлов, для группы или для одного узла");
        var month = Ui.Button("Отчёт", ShowMonth, MaterialIconKind.FileChartOutline);
        ToolTip.SetTip(month, "Доступность узлов за месяц: проценты, падения и простой. Сохраняется в PDF");
        var top = Ui.V(12,
            Ui.Row(8, _address, _kind, _port, _comment, Ui.H(2, _group, _groupPick), Ui.Button("Добавить", Add, MaterialIconKind.Plus)),
            Ui.Row(12, Ui.Wrap(10, _run,
                    Ui.H(6, Ui.Caption("Интервал"), _intervalBox),
                    settings, rules, log, month, list),
                _last),
            Ui.Columns(8, _count, _up, _down, _state));
        top.Margin = new Thickness(0, 0, 0, 12);
        DockPanel.SetDock(top, Dock.Top);
        UpdateHint();
        _hint.Margin = new Thickness(0, 10, 0, 0);
        DockPanel.SetDock(_hint, Dock.Bottom);
        Content = new DockPanel { Children = { top, _hint, _table } };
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

    // ---------- Зависимости ----------

    Target? Find(string? id) => id == null ? null : _targets.Find(t => t.Id == id);

    /// <summary>Узлы, через которые виден этот: ближайший первым.</summary>
    List<Target> Ancestors(Target t)
    {
        var r = new List<Target>();
        var seen = new HashSet<string> { t.Id };
        for (var p = Find(t.Parent); p != null && seen.Add(p.Id); p = Find(p.Parent)) r.Add(p);
        return r;
    }

    bool Depends(Target t, string id) => Ancestors(t).Any(a => a.Id == id);

    /// <summary>Самый дальний узел в цепочке, который сейчас не отвечает. Узлы на паузе не проверяются, поэтому пропускаем их.</summary>
    Target? RootCause(Target t)
    {
        Target? cause = null;
        foreach (var a in Ancestors(t).Where(a => !a.Paused))
        {
            if (_status.GetValueOrDefault(a.Id) is not { FailStreak: > 0 }) break;
            cause = a;
        }
        return cause;
    }

    Target? CauseOf(Target t) => Find(_status.GetValueOrDefault(t.Id)?.Cause);

    /// <summary>Остальные узлы группы, кроме тех, от которых зависит сам узел.</summary>
    List<Target> GroupMates(Target t, string? group) => CanonicalGroup(group) is { } g ? _targets.Where(x => x != t && x.Group == g && !Depends(t, x.Id)).ToList() : [];

    /// <summary>Привязать к узлу всю его группу или отвязать. Уже заданные зависимости не трогаем.</summary>
    void BindGroup(Target node, bool on)
    {
        foreach (var m in GroupMates(node, node.Group))
            if (!on) { if (m.Parent == node.Id) m.Parent = null; }
            else if (m.Parent == null) m.Parent = node.Id;
    }

    // ---------- Пауза ----------

    /// <summary>Название и длительность в минутах; null — пока не возобновят.</summary>
    static readonly (string Name, int? Minutes)[] Pauses = [("30 минут", 30), ("1 час", 60), ("4 часа", 240), ("24 часа", 1440), ("Пока не возобновлю", null)];

    void Pause(List<Target> items, int? minutes)
    {
        foreach (var t in items)
        {
            t.PausedUntil = minutes is { } m ? DateTime.Now.AddMinutes(m) : DateTime.MaxValue;
            if (_status.TryGetValue(t.Id, out var s)) { s.Up = null; s.LastMs = null; s.LastError = null; s.FailStreak = 0; s.AlertedDown = false; s.SlowRun = s.OkRun = 0; s.SlowAlerted = false; s.Free(); }
            CloseOutage(t.Id, Mark.Stopped);
        }
        Save();
        Render();
    }

    void Resume(List<Target> items)
    {
        foreach (var t in items.Where(t => t.PausedUntil != null))
        {
            t.PausedUntil = null;
            if (_cts != null) _ = Probe(t);
        }
        Save();
        Render();
    }

    /// <summary>Пауза для узла или всей группы; если на паузе все — кнопка возобновляет.</summary>
    Button PauseButton(List<Target> items)
    {
        var resume = items.All(t => t.Paused);
        var b = new Button { Content = Ui.Icon(resume ? MaterialIconKind.Play : MaterialIconKind.Pause, 15, resume ? Ui.Accent : Ui.Secondary), Background = Brushes.Transparent, Padding = new Thickness(4) };
        ToolTip.SetTip(b, resume ? items.Count == 1 ? $"Возобновить проверки (пауза {items[0].PauseText})" : "Возобновить проверки группы"
            : items.Count == 1 ? "Приостановить проверки" : "Приостановить всю группу");
        if (resume) { b.Click += (_, _) => Resume(items); return b; }
        var menu = new MenuFlyout();
        void Add(string text, Action act)
        {
            var mi = new MenuItem { Header = new TextBlock { Text = text } };
            mi.Click += (_, _) => act();
            menu.Items.Add(mi);
        }
        foreach (var (name, minutes) in Pauses) Add(name, () => Pause(items, minutes));
        if (items.Any(t => t.Paused)) { menu.Items.Add(new Separator()); Add("Возобновить все", () => Resume(items)); }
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
        m.Items.Add(Item("История за 30 дней…", () => ShowHistory(t)));
        m.Items.Add(Item("Изменить…", () => Edit(t)));
        if (HasGroups)
        {
            var sub = new MenuItem { Header = "Группа" };
            foreach (var g in Groups) sub.Items.Add(Item(g, () => SetGroup(t, g), t.Group != g));
            sub.Items.Add(new Separator());
            sub.Items.Add(Item("Без группы", () => SetGroup(t, null), t.Group != null));
            m.Items.Add(sub);
        }
        if (t.Paused) m.Items.Add(Item("Возобновить проверки", () => Resume([t])));
        else
        {
            var sub = new MenuItem { Header = "Приостановить" };
            foreach (var (name, minutes) in Pauses) sub.Items.Add(Item(name, () => Pause([t], minutes)));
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
            var data = MonitorList.Export(Sections().SelectMany(s => s.Items).Select(t => new MonitorList.Row(t.Kind, t.Address, t.Port, t.Comment, t.Group, Find(t.Parent)?.Label)));
            await using var st = await file.OpenWriteAsync();
            st.SetLength(0);
            await st.WriteAsync(data);
            Toast($"Сохранено: {file.Name}");
        }
        catch (Exception e) { Notice($"Не удалось сохранить файл: {e.Message}"); }
    }

    /// <summary>Добавляет новые узлы; у тех, что уже есть, обновляет комментарий и группу, если они заданы в файле.</summary>
    /// <param name="restoring">Из резервной копии: если список ещё не меняли, примеры из него не нужны.</param>
    public string Merge(List<MonitorList.Row> rows, List<string> errors, bool restoring = false)
    {
        if (restoring && rows.Count > 0 && _cts == null && !Prefs.Bool("monitor.saved")) _targets.Clear();
        int updated = 0, same = 0, lost = 0;
        var nodes = new List<Target>();
        var untouched = new HashSet<Target>();
        var added = new List<Target>();
        foreach (var r in rows)
        {
            var group = CanonicalGroup(r.Group);
            if (_targets.Find(t => t.Kind == r.Kind && t.Port == r.Port && string.Equals(t.Address, r.Address, StringComparison.OrdinalIgnoreCase)) is { } old)
            {
                nodes.Add(old);
                var (c, g, x) = (r.Comment ?? old.Comment, group ?? old.Group, r.Rule ?? old.Rule);
                if (c == old.Comment && g == old.Group && x == old.Rule) { same++; untouched.Add(old); continue; }
                (old.Comment, old.Group, old.Rule) = (c, g, x);
                updated++;
                continue;
            }
            var n = new Target { Kind = r.Kind, Address = r.Address, Port = r.Port, Comment = r.Comment, Group = group, PausedUntil = r.Paused ? DateTime.MaxValue : null, Rule = r.Rule };
            _targets.Add(n);
            added.Add(n);
            nodes.Add(n);
        }
        // Зависимости — когда все узлы уже в списке.
        foreach (var (r, t) in rows.Zip(nodes))
        {
            if (r.Parent == null) continue;
            var up = _targets.Where(x => string.Equals(x.Label, r.Parent, StringComparison.OrdinalIgnoreCase)).MinBy(x => (int)x.Kind);
            if (up == null) { lost++; continue; }
            if (up == t || t.Parent == up.Id || Depends(up, t.Id)) continue;
            t.Parent = up.Id;
            if (untouched.Remove(t)) { same--; updated++; }
        }
        Save();
        Render();
        if (_cts != null) foreach (var t in added.Where(t => !t.Paused)) _ = Probe(t);
        return MonitorList.Summary(added.Count, updated, same, lost, errors);
    }

    // ---------- Резервная копия ----------

    public int IntervalSeconds => _interval;
    public bool NotifyOn => _notify;
    public List<MonitorList.Row> BackupRows() => Sections().SelectMany(s => s.Items)
        .Select(t => new MonitorList.Row(t.Kind, t.Address, t.Port, t.Comment, t.Group, Find(t.Parent)?.Label, t.PausedUntil is { Year: 9999 }, t.Rule)).ToList();

    public void Apply(int? interval, bool? notify)
    {
        if (interval is { } i && Array.IndexOf(Intervals, i) is >= 0 and var n) _intervalBox.SelectedIndex = n;
        if (notify is { } v) { _notify = v; Prefs.SetBool("monitor.notify", v); }
        Render();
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

    void UpdateHint() => _hint.Text = (BackgroundMode.Enabled
        ? "Мониторинг работает и с закрытым окном: значок в трее."
        : "Мониторинг работает, пока приложение открыто. Чтобы он шёл и с закрытым окном, включите «Работать в фоне» в настройках.")
        + $" Сколько неудач подряд считать падением, задаётся в «Правилах» (сейчас {RuleOf((string?)null).Fails}). Нажмите на столбик «История», чтобы увидеть графики за 30 дней.";

    /// <summary>Уведомления, работа в фоне и автозапуск.</summary>
    void ShowSettings()
    {
        var error = Ui.Text("", 13, Ui.Orange, wrap: true);
        error.IsVisible = false;
        Control Line(CheckBox box, string hint) => Ui.V(0, box, Ui.Caption(hint).Also(c => c.Margin = new Thickness(28, 0, 0, 0)));
        CheckBox auto = null!;
        var busy = false;
        auto = Ui.Check("Запускать при входе в Windows", Autostart.Enabled, v =>
        {
            if (busy) return;
            var problem = Autostart.Set(v);
            error.Text = problem ?? "";
            error.IsVisible = problem != null;
            if (problem != null) { busy = true; auto.IsChecked = Autostart.Enabled; busy = false; }
        });
        auto.IsEnabled = BackgroundMode.Enabled && Autostart.Supported;
        var times = Enumerable.Range(0, 48).Select(i => $"{i / 2:00}:{i % 2 * 30:00}").ToList();
        var quiet = Ui.H(8, Ui.Text("Каждый день с"), Ui.Combo(times, QuietHours.From / 30, i => { QuietHours.From = i * 30; Render(); }, 95),
            Ui.Text("до"), Ui.Combo(times, QuietHours.To / 30, i => { QuietHours.To = i * 30; Render(); }, 95));
        quiet.Margin = new Thickness(28, -6, 0, 0);
        quiet.IsVisible = QuietHours.On;
        var telegram = TelegramFields(out var unsubscribe);
        telegram.IsVisible = Telegram.On;
        var w = Dialog("Настройки мониторинга", 500);
        w.Closed += (_, _) => unsubscribe();
        w.SizeToContent = SizeToContent.Height;
        w.CanResize = false;
        var ok = Ui.Button("Готово", () => w.Close(), accent: true);
        ok.HorizontalAlignment = HorizontalAlignment.Right;
        var scroll = new ScrollViewer { HorizontalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Disabled };
        Ui.V(14,
            Ui.Headline("Настройки мониторинга"),
            Line(Ui.Check("Уведомления", _notify, v => { _notify = v; Prefs.SetBool("monitor.notify", v); }), "Сообщать, когда узел упал и когда поднялся."),
            Line(Ui.Check("Тихие часы", QuietHours.On, v => { QuietHours.On = v; quiet.IsVisible = v; Render(); }), "Проверки идут, но без тревог и записей в журнале: удобно для ночных перезагрузок. Если узел не поднялся к концу тихих часов, падение запишется с настоящим временем начала. Сообщения в Telegram подождут до конца тихих часов."),
            quiet,
            Line(Ui.Check("Работать в фоне", BackgroundMode.Enabled, v =>
            {
                BackgroundMode.Enabled = v;
                auto.IsEnabled = v && Autostart.Supported;
                // без работы в фоне автозапуск только открывал бы окно при каждом входе
                if (!v && Autostart.Enabled) auto.IsChecked = false;
                UpdateHint();
            }), "Окно можно закрыть: проверки продолжатся, а в трее останется значок с числом недоступных узлов. Полностью закрыть программу: «Выход» в меню значка."),
            Line(auto, "Без окна, сразу в трей."),
            error,
            Line(Ui.Check("Сообщать в Telegram", Telegram.On, v => { Telegram.On = v; telegram.IsVisible = v; }), "Падения и восстановления пришлёт ваш бот. В Telegram уходят адреса, комментарии и группы узлов."),
            telegram, ok).Also(v => v.Margin = new Thickness(18)).Also(v => scroll.Content = v);
        w.Content = scroll;
        // На невысоком экране окно прокручивается, а не уходит за край.
        if ((TopLevel.GetTopLevel(this) as Window)?.Screens.Primary is { } screen) w.MaxHeight = Math.Max(400, screen.WorkingArea.Height / screen.Scaling - 50);
        ShowDialog(w);
    }

    /// <summary>Токен, чат и проверка отправки.</summary>
    static Control TelegramFields(out Action unsubscribe)
    {
        var token = Ui.Field("123456789:ABC…", Telegram.Token);
        token.PasswordChar = '•';
        token.TextChanged += (_, _) => Telegram.Token = token.Text ?? "";
        var chat = Ui.Field("номер или @канал", Telegram.Chat);
        chat.TextChanged += (_, _) => Telegram.Chat = chat.Text ?? "";
        var status = Ui.Text("", 13, wrap: true);
        void Refresh()
        {
            status.Text = Telegram.Status ?? "";
            status.IsVisible = Telegram.Status != null;
            status.Foreground = Telegram.Failed ? Ui.Orange : Ui.Green;
            if (chat.Text != Telegram.Chat && !chat.IsFocused) chat.Text = Telegram.Chat;
        }
        Telegram.Changed += Refresh;
        unsubscribe = () => Telegram.Changed -= Refresh;
        Refresh();
        var choice = new StackPanel { Spacing = 4, IsVisible = false };
        Button find = null!, test = null!;
        async void Run(Func<Task> work)
        {
            find.IsEnabled = test.IsEnabled = false;
            try { await work(); } finally { find.IsEnabled = test.IsEnabled = true; }
        }
        find = Ui.Button("Найти чат", () => Run(async () =>
        {
            choice.IsVisible = false;
            choice.Children.Clear();
            var list = await Telegram.FindChats();
            chat.Text = Telegram.Chat;
            if (list.Count < 2) return;
            foreach (var (id, title) in list)
                choice.Children.Add(Ui.Button(title, () => { chat.Text = id; choice.IsVisible = false; }));
            choice.IsVisible = true;
        }));
        test = Ui.Button("Отправить проверку", () => Run(Telegram.Test));
        test.HorizontalAlignment = HorizontalAlignment.Left;
        return Ui.V(8,
            Ui.Caption("Создайте бота у @BotFather и вставьте его токен. Затем напишите боту любое сообщение и нажмите «Найти чат»."),
            Ui.Row(8, token), Ui.Row(8, chat, find), choice, test, status, DigestFields()).Also(v => v.Margin = new Thickness(28, -6, 0, 0));
    }

    /// <summary>Когда присылать сводку.</summary>
    static Control DigestFields()
    {
        var times = Enumerable.Range(0, 48).Select(i => $"{i / 2:00}:{i % 2 * 30:00}").ToList();
        var hint = Ui.Caption("Одно сообщение: доступность, падения, новые устройства, сертификаты и домены, которые скоро закончатся.");
        var at = Ui.H(8, Ui.Text("в"), Ui.Combo(times, Digest.Minute / 30, i => Digest.Minute = i * 30, 95));
        var now = Ui.Button("Прислать сейчас", () => Telegram.Note(Digest.Text(DateTime.Now)));
        void Refresh() => at.IsVisible = hint.IsVisible = now.IsVisible = Digest.Mode > 0;
        var mode = Ui.Combo(Digest.Modes.Select(m => m.Title), Array.FindIndex(Digest.Modes, m => m.Id == Digest.Mode), i => { Digest.Mode = Digest.Modes[i].Id; Refresh(); }, 170);
        Refresh();
        foreach (var t in at.Children.OfType<TextBlock>()) t.VerticalAlignment = VerticalAlignment.Center;
        var label = Ui.Text("Сводка"); label.VerticalAlignment = VerticalAlignment.Center;
        return Ui.V(6, Ui.H(8, label, mode, at), hint, now);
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
        // без самого узла и тех, кто зависит от него
        var parents = _targets.Where(x => x != t && !Depends(x, t.Id)).ToList();
        var parentBox = Ui.Combo(parents.Select(x => x.FullLabel).Prepend("ни от кого"), Math.Max(0, parents.FindIndex(x => x.Id == t.Parent) + 1), _ => { });
        parentBox.HorizontalAlignment = HorizontalAlignment.Stretch;
        var mates = GroupMates(t, t.Group);
        var wasWhole = mates.Count > 0 && mates.All(m => Depends(m, t.Id));
        var whole = Ui.Check("Вся группа зависит от этого узла", wasWhole, _ => { });
        whole.IsVisible = mates.Count > 0;
        whole.Margin = new Thickness(110, 0, 0, 0);
        group.TextChanged += (_, _) => whole.IsVisible = GroupMates(t, group.Text).Count > 0;
        var rule = RuleOf(t);
        var ruleFields = RuleFields(rule, r => rule = r);
        var ruleHint = Ui.Caption("");
        void RuleHint() { var g = CanonicalGroup(group.Text); ruleHint.Text = $"Сейчас как у {(g != null && _rules.ContainsKey(g) ? "группы" : "всех")}: {RuleOf(g).Summary}."; }
        var ownRule = Ui.Check("Своё правило уведомлений", t.Rule != null, v => { ruleFields.IsVisible = v; ruleHint.IsVisible = !v; });
        (ruleFields.IsVisible, ruleHint.IsVisible) = (t.Rule != null, t.Rule == null);
        ruleFields.Margin = ruleHint.Margin = new Thickness(28, 0, 0, 0);
        group.TextChanged += (_, _) => RuleHint();
        RuleHint();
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
            t.Rule = ownRule.IsChecked == true ? rule : null;
            t.Parent = parentBox.SelectedIndex > 0 && _targets.Contains(parents[parentBox.SelectedIndex - 1]) ? parents[parentBox.SelectedIndex - 1].Id : null;
            if (whole.IsVisible && whole.IsChecked == true != wasWhole) BindGroup(t, !wasWhole);
            if (kind != t.Kind || a != t.Address || p != t.Port)
            {
                (t.Kind, t.Address, t.Port) = (kind, a, p);
                _status.Remove(t.Id);
                CloseOutage(t.Id, Mark.Stopped);
                MonitorHistory.Remove(t.Id);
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
            Line("Зависит от", parentBox), whole, ownRule, ruleFields, ruleHint,
            error,
            Ui.Caption("Если узел виден через другой, например камеры через роутер филиала, укажите его в «Зависит от»: когда роутер упадёт, придёт одно уведомление, а не по одному на каждую камеру."),
            Ui.Caption("Комментарий виден в списке, в уведомлениях и в отчётах. При смене адреса, порта или типа статистика узла начинается заново."),
            buttons).Also(v => v.Margin = new Thickness(18));
        ShowDialog(w);
    }

    // ---------- Правила уведомлений ----------

    public sealed class GroupRule { public string Group = ""; public AlertRule Rule = new(); }
    /// <summary>Правила групп; пустое имя — общее правило.</summary>
    readonly Dictionary<string, AlertRule> _rules = Prefs.List<GroupRule>("monitor.rules").DistinctBy(x => x.Group).ToDictionary(x => x.Group, x => x.Rule);
    public IReadOnlyDictionary<string, AlertRule> Rules => _rules;

    AlertRule RuleOf(Target t) => t.Rule ?? RuleOf(t.Group);
    /// <summary>Правило для узлов группы без своих.</summary>
    AlertRule RuleOf(string? group) => (group != null ? _rules.GetValueOrDefault(group) : null) ?? _rules.GetValueOrDefault("") ?? new AlertRule();

    /// <summary>null — убрать правило группы. Пустое имя — общее правило.</summary>
    void SetRule(string group, AlertRule? r) { if (r == null) _rules.Remove(group); else _rules[group] = r; SaveRules(); }

    void SaveRules()
    {
        Prefs.SetList("monitor.rules", _rules.Select(x => new GroupRule { Group = x.Key, Rule = x.Value }).ToList());
        UpdateHint();
        Render();
    }

    /// <summary>Правила групп из резервной копии.</summary>
    public void MergeRules(Dictionary<string, AlertRule> list)
    {
        foreach (var (g, r) in list) _rules[CanonicalGroup(g) ?? ""] = r;
        if (list.Count > 0) SaveRules();
    }

    /// <summary>Поля одного правила.</summary>
    static StackPanel RuleFields(AlertRule rule, Action<AlertRule> changed)
    {
        void Set(AlertRule r) { rule = r; changed(r); }
        var fails = AlertRule.FailChoices.Append(rule.Fails).Distinct().Order().ToList();
        var failBox = Ui.Combo(fails.Select(n => n == 1 ? "первую неудачу" : $"{n} неудач{(n < 5 ? "и" : "")} подряд"), fails.IndexOf(rule.Fails), i => Set(rule with { Fails = fails[i] }), 190);
        var slow = Ui.Field("мс", $"{(rule.Slow > 0 ? rule.Slow : 200)}", 80);
        slow.MaxLength = 5;
        int Ms() => int.TryParse(slow.Text, out var n) ? Math.Clamp(n, 1, AlertRule.MaxSlow) : 200;
        slow.TextChanged += (_, _) => { if (rule.Slow > 0) Set(rule with { Slow = Ms() }); };
        var slowBox = Ui.H(6, slow, Ui.Text("мс"));
        slowBox.IsVisible = rule.Slow > 0;
        var times = Enumerable.Range(0, 48).Select(i => AlertRule.Time(i * 30)).ToList();
        int from = rule.From ?? 480, to = rule.To ?? 1200;
        var hours = Ui.H(8, Ui.Combo(times, from / 30, i => { from = i * 30; Set(rule with { From = from }); }, 95), Ui.Text("до"), Ui.Combo(times, to / 30, i => { to = i * 30; Set(rule with { To = to }); }, 95));
        hours.IsVisible = rule.From != null;
        var channels = Enum.GetValues<AlertChannel>();
        return Ui.V(8,
            Ui.H(8, Ui.Text("Считать падением"), failBox),
            Ui.H(8, Ui.Check("Предупреждать, если отклик дольше", rule.Slow > 0, v => { slowBox.IsVisible = v; Set(rule with { Slow = v ? Ms() : 0 }); }), slowBox),
            Ui.H(8, Ui.Check("Только в эти часы", rule.From != null, v => { hours.IsVisible = v; Set(rule with { From = v ? from : null, To = v ? to : null }); }), hours),
            Ui.Check("Только по будням", rule.Weekdays, v => Set(rule with { Weekdays = v })),
            Ui.Check("Сообщать и в тихие часы", rule.Always, v => Set(rule with { Always = v })),
            Ui.H(8, Ui.Text("Куда"), Ui.Combo(channels.Select(AlertRule.Title), Array.IndexOf(channels, rule.Channel), i => Set(rule with { Channel = channels[i] }), 230)));
    }

    /// <summary>Правила уведомлений: общее и для каждой группы.</summary>
    void ShowRules()
    {
        var w = Dialog("Правила уведомлений", 520);
        w.SizeToContent = SizeToContent.Height;
        w.CanResize = false;
        var body = Ui.V(10);
        var groups = Groups.ToList();
        void Fill(string group)
        {
            body.Children.Clear();
            if (group.Length > 0)
                body.Children.Add(Ui.Check("Своё правило для группы", _rules.ContainsKey(group), v => { SetRule(group, v ? RuleOf((string?)null) : null); Ui.Post(() => Fill(group)); }));
            if (group.Length == 0 || _rules.ContainsKey(group)) body.Children.Add(RuleFields(RuleOf(group), r => SetRule(group, r)));
            else body.Children.Add(Ui.Text($"Как у всех: {RuleOf((string?)null).Summary}.", 13, Ui.Secondary, wrap: true));
        }
        Fill("");
        var who = Ui.Combo(groups.Select(g => $"Группа «{g}»").Prepend("Все узлы"), 0, i => Fill(i == 0 ? "" : groups[i - 1]), 260);
        var own = _targets.Where(t => t.Rule != null).Select(t => t.ShortName).ToList();
        var ok = Ui.Button("Готово", () => w.Close(), accent: true);
        ok.HorizontalAlignment = HorizontalAlignment.Right;
        w.Content = Ui.V(14, Ui.Headline("Правила уведомлений"), Ui.H(8, Ui.Text("Для кого"), who), body,
            own.Count > 0 ? Ui.Caption("Со своим правилом: " + string.Join(", ", own)) : null,
            Ui.Caption($"Важнее всего правило узла (кнопка «Изменить»), затем группы, затем общее. Если узел упал не в свои часы и не поднялся, сообщение придёт, когда они начнутся, а в журнале будет настоящее время падения. О медленном отклике сообщаем после {AlertRule.SlowStreak} таких ответов подряд."),
            _notify ? null : Ui.Text("Уведомления программы сейчас выключены: включите их в «Настройках» мониторинга.", 13, Ui.Orange, wrap: true), ok).Also(v => v.Margin = new Thickness(18));
        ShowDialog(w);
    }

    /// <summary>Узел отвечает, но долго: сообщаем один раз и ещё раз, когда отклик вернулся в норму.</summary>
    void CheckSlow(Target t)
    {
        if (_status.GetValueOrDefault(t.Id) is not { Up: true } s) return;
        var r = RuleOf(t);
        if (s.SlowAlerted && r.Slow == 0) { s.SlowAlerted = false; return; }
        var start = !s.SlowAlerted && r.Slow > 0 && s.SlowRun >= AlertRule.SlowStreak;
        if ((!start && !(s.SlowAlerted && s.OkRun >= AlertRule.SlowStreak)) || r.Silent) return;
        s.SlowAlerted = start;
        var title = (start ? "Медленно отвечает: " : "Отклик снова в норме: ") + t.FullLabel;
        var body = $"{(s.LastMs ?? 0).F(0)} мс, порог {r.Slow} мс";
        if (_notify && r.ToDevice) Notifier.Send(title, body);
        Telegram.Note((start ? "🟠 " : "🟢 ") + title + "\n" + body, r);
    }

    // ---------- Журнал падений ----------

    void OpenOutage(Target t, DateTime since, string reason, int behind)
    {
        // Запись могла остаться с прошлого запуска: узел всё это время лежал.
        if (_outages.Any(o => o.TargetId == t.Id && o.End == null)) return;
        _outages.Add(new Outage { TargetId = t.Id, Label = t.Label, Comment = t.Comment, Reason = reason, Start = since });
        Telegram.Down(_outages[^1], t.Group, behind, RuleOf(t));
        if (_outages.Count > MaxOutages) _outages.RemoveRange(0, _outages.Count - MaxOutages);
        SaveLog();
    }

    void CloseOutage(string id, Mark mark)
    {
        if (_outages.FindLast(o => o.TargetId == id && o.End == null) is not { } o) return;
        o.End = DateTime.Now;
        o.Mark = mark;
        if (mark != Mark.Stopped && _targets.Find(t => t.Id == id) is { } t) Telegram.Up(o, t.Group, RuleOf(t));
        SaveLog();
    }

    void SaveLog()
    {
        Prefs.SetList("monitor.log", _outages);
        UpdateLogButton();
    }

    /// <summary>История узла: доступность за сутки, неделю и месяц, график отклика, таблица по часам или дням.</summary>
    void ShowHistory(Target t)
    {
        var w = Dialog($"История: {t.Label}", 860);
        w.Height = 660;
        // отрезок графика и их число; строка таблицы (час или день) и число строк
        (int Step, int Count, int Row, int Rows)[] periods = [(600, 144, 3600, 24), (3600, 168, 86400, 7), (6 * 3600, 120, 86400, 30)];
        var index = 0;
        StatCard day = new("Доступность за сутки"), week = new("За 7 дней"), month = new("За 30 дней"), avg = new("Средний отклик, 30 дней");
        var chart = new HistoryChart { Height = 210 };
        var table = new Table(["Время", "", "Доступность", "Средний отклик", "Наибольший", "Проверок", "Падений"], ["*", "16", "*", "*", "*", "*", "*"], "За этот период проверок не было");
        void Fill()
        {
            var p = periods[index];
            var sums = new[] { 1, 7, 30 }.Select(d => MonitorHistory.Total(t.Id, d * 86400)).ToList();
            day.Set(MonitorHistory.Percent(sums[0].Share));
            week.Set(MonitorHistory.Percent(sums[1].Share));
            month.Set(MonitorHistory.Percent(sums[2].Share));
            avg.Set(Fmt.Ms(sums[2].Avg));
            chart.Set(MonitorHistory.Series(t.Id, p.Step, p.Count), index > 0);
            var ru = System.Globalization.CultureInfo.GetCultureInfo("ru-RU");
            table.SetRows(MonitorHistory.Series(t.Id, p.Row, p.Rows).Where(b => b.Total > 0).Reverse().Select(b =>
            {
                var falls = _outages.Count(o => o.TargetId == t.Id && o.Start >= b.Time && o.Start < b.Time.AddSeconds(b.Seconds));
                return new Table.Row(Table.Cell(b.Time.ToString(index == 0 ? "HH:mm" : "dd.MM, ddd", ru)), Ui.Text("●", 11, MonitorHistory.Color(b.Share)),
                    Table.Cell(MonitorHistory.Percent(b.Share)), Table.Cell(Fmt.Ms(b.Avg)), Table.Cell(b.Ok > 0 ? Fmt.Ms(b.Max) : "—"),
                    Table.Cell(b.Total.ToString()), Table.Cell(falls > 0 ? falls.ToString() : "—"));
            }));
        }
        var pick = Ui.Combo(["Сутки", "Неделя", "Месяц"], 0, i => { index = i; Fill(); }, 120);
        Fill();
        var top = Ui.V(12,
            Ui.Row(12, Ui.V(2, Ui.Headline(t.Label), Ui.Caption(t.Comment ?? Target.Title(t.Kind))), pick),
            Ui.Columns(8, day, week, month, avg), chart);
        top.Margin = new Thickness(0, 0, 0, 12);
        DockPanel.SetDock(top, Dock.Top);
        var note = Ui.Caption("Доступность — доля удачных проверок. Время на паузе и когда мониторинг не работал не учитывается.");
        note.Margin = new Thickness(0, 10, 0, 0);
        DockPanel.SetDock(note, Dock.Bottom);
        w.Content = new DockPanel { Margin = new Thickness(16), Children = { top, note, table } };
        ShowDialog(w);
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
        var head = Ui.Row(10, Ui.Caption($"Падение записывается после нескольких неудачных проверок подряд (сколько — в «Правилах»); начало — время первой из них. «Не более» — узел поднялся, пока мониторинг не работал. Хранятся последние {MaxOutages} записей."), clear);
        head.Margin = new Thickness(0, 0, 0, 10);
        DockPanel.SetDock(head, Dock.Top);
        w.Content = new DockPanel { Margin = new Thickness(16), Children = { head, table } };
        ShowDialog(w);
    }

    void Remove(Target t)
    {
        foreach (var x in _targets.Where(x => x.Parent == t.Id)) x.Parent = t.Parent;
        _targets.Remove(t);
        _status.Remove(t.Id);
        CloseOutage(t.Id, Mark.Stopped);
        MonitorHistory.Remove(t.Id);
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
                if (cts.IsCancellationRequested) break;
                Settle();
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
                    c.DefaultRequestHeaders.UserAgent.ParseAdd("SysAdminTool/1.23 monitor (Windows)");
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
        if (t.Paused) return;
        // Проверяем копию: адрес могут изменить, пока идёт проверка, — тогда результат уже не нужен.
        var c = new Target { Kind = t.Kind, Address = t.Address, Port = t.Port };
        var (ms, err) = await Task.Run(() => Check(c));
        if (t.Paused || !_targets.Contains(t) || t.Kind != c.Kind || t.Address != c.Address || t.Port != c.Port) return;
        MonitorHistory.Record(t.Id, ms);
        if (!_status.TryGetValue(t.Id, out var s)) _status[t.Id] = s = new Status();
        var now = DateTime.Now;
        var rule = RuleOf(t);
        // Был ли перерыв в проверках (перезапуск, пауза, сон компьютера).
        var gap = s.LastCheck is not { } lc || (now - lc).TotalSeconds > _interval * 2 + 60;
        s.LastCheck = now;
        s.Checks++;
        s.History.Add(ms);
        if (s.History.Count > 40) s.History.RemoveAt(0);
        s.LastMs = ms; s.LastError = err;
        if (ms != null && rule.Slow > 0 && ms > rule.Slow) { s.SlowRun++; s.OkRun = 0; } else { s.SlowRun = 0; s.OkRun = ms == null ? 0 : s.OkRun + 1; }
        if (ms != null)
        {
            s.Successes++; s.FailStreak = 0; s.Free();
            CloseOutage(t.Id, gap ? Mark.Approx : Mark.None);
            if (s.Up != true)
            {
                if (s.AlertedDown && _notify && rule.ToDevice && !rule.Silent) Notifier.Send($"Снова доступен: {t.FullLabel}", $"Был недоступен {Fmt.Duration(now - s.Since)}");
                s.Up = true; s.Since = now; s.AlertedDown = false;
            }
        }
        else
        {
            s.FailStreak++;
            if (s.FailStreak == 1) s.FailSince = now;
            if (s.Up == null || (s.Up == true && s.FailStreak >= rule.Fails)) { s.Up = false; s.Since = now; }
        }
        Render();
    }

    /// <summary>После каждого круга проверок: о каких падениях сообщить. Ждём весь круг, чтобы знать, жив ли узел, от которого зависит упавший.</summary>
    void Settle()
    {
        var now = DateTime.Now;
        foreach (var t in _targets.Where(t => !t.Paused)) CheckSlow(t);
        foreach (var t in _targets.Where(t => !t.Paused))
        {
            var rule = RuleOf(t);
            if (_status.GetValueOrDefault(t.Id) is not { Up: false, AlertedDown: false } s) continue;
            if (RootCause(t) is { } c)
            {
                s.Cause = c.Id;
                if (_status[c.Id].Up == false) s.Held = true;
                s.FreeSince = null;
                continue;
            }
            s.Cause = null;
            if (s.Held)
            {
                s.FreeSince ??= now;
                if ((now - s.FreeSince.Value).TotalSeconds < GraceSeconds) continue;
                s.Held = false;
            }
            // В тихие часы ждём: если узел не поднимется до их конца, падение запишется тогда, с настоящим началом.
            if (s.FailStreak < rule.Fails || rule.Silent) continue;
            s.AlertedDown = true;
            s.SlowAlerted = false;
            var reason = s.LastError ?? "нет ответа";
            var behind = _targets.Count(x => !x.Paused && _status.GetValueOrDefault(x.Id) is { FailStreak: > 0, AlertedDown: false } && Depends(x, t.Id));
            OpenOutage(t, s.FailSince, reason, behind);
            if (_notify && rule.ToDevice) Notifier.Send($"Недоступен: {t.FullLabel}", reason + (behind > 0 ? $". За ним недоступны ещё узлы: {behind}" : ""));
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
        _state.Set(_cts == null ? "остановлен" : QuietHours.Active ? "тихие часы" : "идёт", _cts != null ? Ui.Green : Ui.Secondary);
        _groupPick.IsVisible = HasGroups;
        var now = DateTime.Now;
        Table.Row Node(Target t)
        {
            var s = _status.GetValueOrDefault(t.Id);
            var cause = CauseOf(t);
            var dot = Ui.Text("●", 12, s?.Up == true ? Ui.Green : s?.Up == false ? cause != null ? Ui.Orange : Ui.Red : Ui.Secondary);
            var bars = new HistoryBars { Capacity = 25, Width = 100, Height = 16 };
            bars.Set(s?.History ?? []);
            var past = new Button { Content = s?.History.Count > 0 ? bars : Ui.Icon(MaterialIconKind.ChartLine, 15, Ui.Secondary), Background = Brushes.Transparent, Padding = new Thickness(0, 4), BorderThickness = new Thickness(0) };
            ToolTip.SetTip(past, "История за 30 дней");
            past.Click += (_, _) => ShowHistory(t);
            var del = new Button { Content = Ui.Icon(MaterialIconKind.TrashCanOutline, 15, Ui.Secondary), Background = Brushes.Transparent, Padding = new Thickness(4) };
            ToolTip.SetTip(del, "Убрать из списка");
            del.Click += (_, _) => Remove(t);
            var edit = new Button { Content = Ui.Icon(MaterialIconKind.Pencil, 15, Ui.Secondary), Background = Brushes.Transparent, Padding = new Thickness(4) };
            ToolTip.SetTip(edit, "Изменить");
            edit.Click += (_, _) => Edit(t);
            var parent = Find(t.Parent);
            var node = Table.Cell2(t.Label, Target.Title(t.Kind) + (parent != null ? $" · за «{parent.ShortName}»" : ""), mono: true);
            ToolTip.SetTip(node, t.Label + (parent != null ? $"\nЗависит от узла {parent.FullLabel}" : ""));
            var answer = Table.Cell(t.Paused ? "пауза" : s?.LastMs is { } ms ? Fmt.Ms(ms) : cause != null ? "нет связи" : s?.LastError ?? "—", cause != null ? Ui.Orange : s?.LastError != null ? Ui.Red : null);
            if (!t.Paused && s?.LastMs is { } last && RuleOf(t) is { Slow: > 0 } sr && last > sr.Slow) { ((TextBlock)answer).Foreground = Ui.Orange; ToolTip.SetTip(answer, $"Дольше порога {sr.Slow} мс"); }
            if (cause != null) ToolTip.SetTip(answer, $"Не отвечает узел {cause.FullLabel}, от которого зависит этот. Отдельного уведомления и записи в журнале не будет.");
            var comment = Ui.Text(t.Comment ?? "—", 13, t.Comment == null ? Ui.Secondary : null, wrap: true);
            comment.MaxLines = 2;
            comment.TextTrimming = TextTrimming.CharacterEllipsis;
            if (t.Comment != null) ToolTip.SetTip(comment, t.Comment);
            return new Table.Row(dot,
                node, comment,
                answer,
                Table.Cell(s?.Uptime is { } u ? $"{u.F(1)}%" : "—", mono: true),
                Table.Cell(t.Paused ? t.PauseText : s?.Up != null ? Fmt.Duration(now - s.Since) : "—", Ui.Secondary),
                past, Ui.H(2, PauseButton([t]), edit, del)) { Tall = true, OnDoubleClick = _ => Edit(t), ContextMenu = NodeMenu(t) };
        }
        Table.Row GroupRow(string? group, List<Target> items)
        {
            var ups = items.Where(t => !t.Paused).Select(t => _status.GetValueOrDefault(t.Id)?.Up).ToList();
            var text = ups.Count == 0 ? "на паузе" :
                (ups.All(u => u == null) ? $"узлов: {items.Count}" : $"доступны {ups.Count(u => u == true)} из {ups.Count}") + (ups.Count < items.Count ? $", на паузе {items.Count - ups.Count}" : "");
            return new Table.Row(Ui.H(8, Ui.Text(group ?? "Без группы", 13, null, FontWeight.SemiBold), Ui.Text(text, 12, ups.Contains(false) ? Ui.Red : Ui.Secondary), PauseButton(items))) { Header = true };
        }
        _table.SetRows(HasGroups ? Sections().SelectMany(g => g.Items.Select(Node).Prepend(GroupRow(g.Group, g.Items))) : _targets.Select(Node));
        Changed?.Invoke();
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
            var (state, tone) = t.Paused ? ("на паузе", RTone.Muted) : s?.Up switch { true => ("доступен", RTone.Good), false => CauseOf(t) is { } c ? ($"недоступен из-за «{c.ShortName}»", RTone.Warn) : ("недоступен", RTone.Bad), _ => ("не проверен", RTone.Muted) };
            RCell[] node = withComments ? [R.C(t.Label, mono: true), R.C(t.Comment ?? "")] : [R.C(t.Label, mono: true)];
            if (withGroups) node = [R.C(t.Group ?? "—"), .. node];
            return node.Concat(new[]
            {
                R.C(Target.Title(t.Kind)), R.C(state, tone), R.C(s?.LastMs is { } m ? R.Ms(m) : s?.LastError ?? "—"),
                R.C(s?.Uptime is { } u ? $"{u.F(1)} %" : "—", (s?.Uptime ?? 100) < 99 ? RTone.Warn : RTone.Plain),
                R.C(s != null ? $"{s.Checks}" : "—"), R.C(s != null ? Fmt.Duration(DateTime.Now - s.Since) : "—"),
            }).ToArray();
        }));
        var past = _targets.Select(t => (T: t, P: new[] { 1, 7, 30 }.Select(d => MonitorHistory.Total(t.Id, d * 86400)).ToArray())).Where(x => x.P[2].Total > 0).ToList();
        if (past.Count > 0)
        {
            r.Heading("Доступность за период");
            r.Table(["Узел", "Комментарий", ">Сутки", ">7 дней", ">30 дней", ">Средний отклик"], past.Select(x => new[] { R.C(x.T.Label, mono: true), R.C(x.T.Comment ?? "") }
                .Concat(x.P.Select(p => R.C(MonitorHistory.Percent(p.Share), (p.Share ?? 1) < 0.99 ? RTone.Warn : RTone.Plain))).Append(R.C(Fmt.Ms(x.P[2].Avg))).ToArray()));
        }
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
