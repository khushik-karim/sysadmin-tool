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
        c.DefaultRequestHeaders.UserAgent.ParseAdd("SysAdminTool/1.9 speedtest (Windows)");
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

    sealed class Status
    {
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
    static readonly int[] Intervals = [10, 30, 60, 300];

    readonly List<Target> _targets;
    readonly Dictionary<string, Status> _status = new();
    readonly ComboBox _kind;
    readonly TextBox _address = Ui.Field("адрес или имя");
    readonly TextBox _port = Ui.Field("порт", "443", 80);
    readonly TextBox _comment = Ui.Field("комментарий", "", 190, mono: false);
    readonly Ui.RunButton _run;
    readonly StatCard _count = new("Узлов"), _up = new("Доступны"), _down = new("Недоступны"), _state = new("Состояние");
    readonly TextBlock _last = Ui.Caption("");
    readonly Table _table = new(["", "Узел", "Ответ", "Доступность", "В состоянии", "История", ""],
        ["16", "*", "110", "100", "100", "130", "62"], "Добавьте узлы для проверки");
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
        _run = new Ui.RunButton("Начать мониторинг", "Стоп", Start, Stop);
        var intervalIdx = Math.Max(0, Array.IndexOf(Intervals, _interval));
        var top = Ui.V(12,
            Ui.Row(8, _address, _kind, _port, _comment, Ui.Button("Добавить", Add, MaterialIconKind.Plus)),
            Ui.Row(12, Ui.H(14, _run,
                    Ui.H(6, Ui.Caption("Интервал"), Ui.Combo(["10 с", "30 с", "1 мин", "5 мин"], intervalIdx, i => { _interval = Intervals[i]; Prefs.SetLong("monitor.interval", _interval); }, 100)),
                    Ui.Check("Уведомления", _notify, v => { _notify = v; Prefs.SetBool("monitor.notify", v); })),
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
        Add();
    }

    void Add()
    {
        var a = (_address.Text ?? "").Trim();
        if (a.Length == 0) return;
        var kind = (Kind)_kind.SelectedIndex;
        if (kind != Kind.Http && Validator.Host(a) == null) { Toast($"Некорректный адрес: {a}"); return; }
        var port = int.TryParse(_port.Text, out var p) ? p : 0;
        if (kind == Kind.Tcp && port is < 1 or > 65535) { Toast("Порт от 1 до 65535"); return; }
        var t = new Target { Kind = kind, Address = kind == Kind.Http ? a : Validator.Host(a)!, Port = kind == Kind.Tcp ? port : 0, Comment = Target.Clean(_comment.Text) };
        _targets.Add(t);
        Save();
        _address.Text = "";
        _comment.Text = "";
        Render();
        if (_cts != null) _ = Probe(t);
    }

    void EditComment(Target t)
    {
        var text = Ui.Field("например, сервер 1С, отвечает Иванов", t.Comment ?? "", mono: false);
        text.MaxLength = MaxComment;
        var w = new Window
        {
            Title = "Комментарий к узлу", Width = 480, SizeToContent = SizeToContent.Height, CanResize = false,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, Background = new SolidColorBrush(Color.Parse("#15191E")),
        };
        void Apply()
        {
            t.Comment = Target.Clean(text.Text);
            Save();
            Render();
            w.Close();
        }
        text.OnEnter(Apply);
        var buttons = Ui.H(8, Ui.Button("Отмена", () => w.Close()), Ui.Button("Сохранить", Apply, accent: true));
        buttons.HorizontalAlignment = HorizontalAlignment.Right;
        w.Content = Ui.V(10,
            Ui.Headline("Комментарий к узлу"),
            Ui.Text($"{t.Label} · {Target.Title(t.Kind)}", 13, Ui.Secondary, mono: true),
            text,
            Ui.Caption("Виден в списке, в уведомлениях и в отчётах. Пустое поле убирает комментарий."),
            buttons).Also(v => v.Margin = new Thickness(18));
        w.Opened += (_, _) => text.Focus();
        if ((TopLevel.GetTopLevel(this) as Window ?? MainWindow.Instance) is { } o) w.ShowDialog(o); else w.Show();
    }

    void Remove(Target t)
    {
        _targets.Remove(t);
        _status.Remove(t.Id);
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
                _last.Text = $"последняя проверка {Fmt.Time(DateTime.Now)}";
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
                    c.DefaultRequestHeaders.UserAgent.ParseAdd("SysAdminTool/1.9 monitor (Windows)");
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
        var (ms, err) = await Task.Run(() => Check(t));
        if (!_targets.Contains(t)) return;
        if (!_status.TryGetValue(t.Id, out var s)) _status[t.Id] = s = new Status();
        var now = DateTime.Now;
        s.Checks++;
        s.History.Add(ms);
        if (s.History.Count > 40) s.History.RemoveAt(0);
        s.LastMs = ms; s.LastError = err;
        if (ms != null)
        {
            s.Successes++; s.FailStreak = 0;
            if (s.Up != true)
            {
                if (s.AlertedDown && _notify) Notifier.Send($"Снова доступен: {t.FullLabel}", $"Был недоступен {Fmt.Duration(now - s.Since)}");
                s.Up = true; s.Since = now; s.AlertedDown = false;
            }
        }
        else
        {
            s.FailStreak++;
            if (s.Up == null || (s.Up == true && s.FailStreak >= FailThreshold)) { s.Up = false; s.Since = now; }
            if (s.Up == false && !s.AlertedDown && s.FailStreak >= FailThreshold)
            {
                s.AlertedDown = true;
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
        var now = DateTime.Now;
        _table.SetRows(_targets.Select(t =>
        {
            var s = _status.GetValueOrDefault(t.Id);
            var dot = Ui.Text("●", 12, s?.Up == true ? Ui.Green : s?.Up == false ? Ui.Red : Ui.Secondary);
            var bars = new HistoryBars { Capacity = 30, Width = 120, Height = 16 };
            bars.Set(s?.History ?? []);
            var del = new Button { Content = Ui.Icon(MaterialIconKind.TrashCanOutline, 15, Ui.Secondary), Background = Brushes.Transparent, Padding = new Thickness(4) };
            ToolTip.SetTip(del, "Убрать из списка");
            del.Click += (_, _) => Remove(t);
            var edit = new Button { Content = Ui.Icon(MaterialIconKind.Pencil, 15, Ui.Secondary), Background = Brushes.Transparent, Padding = new Thickness(4) };
            ToolTip.SetTip(edit, "Комментарий");
            edit.Click += (_, _) => EditComment(t);
            var node = Table.Cell2(t.Label, t.Comment is { } c ? $"{Target.Title(t.Kind)} · {c}" : Target.Title(t.Kind), mono: true);
            if (t.Comment != null) ToolTip.SetTip(node, t.Comment);
            return new Table.Row(dot,
                node,
                Table.Cell(s?.LastMs is { } ms ? Fmt.Ms(ms) : s?.LastError ?? "—", s?.LastError != null ? Ui.Red : null),
                Table.Cell(s?.Uptime is { } u ? $"{u.F(1)}%" : "—", mono: true),
                Table.Cell(s?.Up != null ? Fmt.Duration(now - s.Since) : "—", Ui.Secondary),
                bars, Ui.H(2, edit, del)) { Tall = true, OnDoubleClick = _ => EditComment(t) };
        }));
    }

    public override RichReport? Rich()
    {
        if (_targets.Count == 0) return null;
        var r = new RichReport($"Интервал проверки {_interval} с");
        var up = _targets.Count(t => _status.GetValueOrDefault(t.Id)?.Up == true);
        var down = _targets.Count(t => _status.GetValueOrDefault(t.Id)?.Up == false);
        r.Metrics(new RMetric("Узлов", $"{_targets.Count}"), new RMetric("Доступны", $"{up}", RTone.Good), new RMetric("Недоступны", $"{down}", down > 0 ? RTone.Bad : RTone.Muted));
        var withComments = _targets.Any(t => t.Comment != null);
        string[] head = [.. withComments ? new[] { "Узел", "Комментарий" } : ["Узел"], "Тип", "Состояние", ">Отклик", ">Доступность", ">Проверок", "В состоянии"];
        r.Table(head, _targets.Select(t =>
        {
            var s = _status.GetValueOrDefault(t.Id);
            var (state, tone) = s?.Up switch { true => ("доступен", RTone.Good), false => ("недоступен", RTone.Bad), _ => ("не проверен", RTone.Muted) };
            RCell[] node = withComments ? [R.C(t.Label, mono: true), R.C(t.Comment ?? "")] : [R.C(t.Label, mono: true)];
            return node.Concat(new[]
            {
                R.C(Target.Title(t.Kind)), R.C(state, tone), R.C(s?.LastMs is { } m ? R.Ms(m) : s?.LastError ?? "—"),
                R.C(s?.Uptime is { } u ? $"{u.F(1)} %" : "—", (s?.Uptime ?? 100) < 99 ? RTone.Warn : RTone.Plain),
                R.C(s != null ? $"{s.Checks}" : "—"), R.C(s != null ? Fmt.Duration(DateTime.Now - s.Since) : "—"),
            }).ToArray();
        }));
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
