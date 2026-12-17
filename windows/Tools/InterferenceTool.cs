using System.Globalization;
using System.Net;
using System.Text;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Material.Icons;
using SysAdminTool.Core;

namespace SysAdminTool.Tools;

// Помехи Wi-Fi: соседние сети на том же и перекрывающихся каналах плюс наблюдение во времени
// (провалы сигнала, обрывы связи, скачки задержки и потери до роутера). Уровень шума Windows не сообщает.

public enum AirKind { Co, Adjacent }

public sealed record AirNet(string Ssid, string Bssid, int Rssi, string Band, int Channel, int Width);

public sealed record Interferer(AirNet Net, AirKind Kind, double Overlap, double Impact, bool Mine)
{
    public string KindTitle => Kind == AirKind.Co ? "Тот же канал" : "Перекрытие";
}

public sealed record AirAnalysis(string Band, int Channel, int Width, List<Interferer> Interferers, double Score, (int Channel, double Score)? Recommended)
{
    public int CoCount => Interferers.Count(i => i.Kind == AirKind.Co);
    public int AdjCount => Interferers.Count(i => i.Kind == AirKind.Adjacent);
    public (string Title, IBrush Color) Level => AirMath.Level(Score);
}

public static class AirMath
{
    public static string BandOf(int mhz) => mhz >= 5925 ? "6" : mhz >= 4900 ? "5" : "2.4";
    public static string BandTitle(string b) => b == "2.4" ? "2,4 ГГц" : b + " ГГц";

    /// <summary>Занятая полоса в МГц с учётом ширины канала.</summary>
    public static (double Lo, double Hi) Span(string band, int ch, int width)
    {
        double w = Math.Max(20, width);
        if (band == "2.4")
        {
            var c = ch == 14 ? 2484.0 : 2407.0 + 5 * ch;
            if (width >= 40) return ch <= 7 ? (c - 11, c + 31) : (c - 31, c + 11);
            return (c - 11, c + 11);
        }
        var is6 = band == "6";
        var f0 = is6 ? 5950.0 : 5000.0;
        if (width <= 20) { var c = f0 + 5 * ch; return (c - 10, c + 10); }
        var bas = is6 ? 1 : ch <= 144 ? 36 : 149;
        var n = Math.Max(1, width / 20) * 4;
        var start = bas + Math.Max(0, ch - bas) / n * n;
        var lo = f0 + 5 * start - 10;
        return (lo, lo + w);
    }

    static double Overlap((double Lo, double Hi) a, (double Lo, double Hi) b) => Math.Max(0, Math.Min(a.Hi, b.Hi) - Math.Max(a.Lo, b.Lo));

    public static (AirKind Kind, double Frac, double Impact)? Impact(AirNet n, string band, int ch, int width)
    {
        if (n.Band != band || n.Channel <= 0) return null;
        var mine = Span(band, ch, width);
        var ov = Overlap(mine, Span(band, n.Channel, n.Width));
        if (ov <= 0.5) return null;
        var frac = Math.Min(1, ov / (mine.Hi - mine.Lo));
        if (n.Channel == ch)
        {
            var i = Math.Clamp((n.Rssi + 90) / 30.0, 0, 1);
            return i > 0 ? (AirKind.Co, frac, i) : null;
        }
        var j = frac * Math.Clamp((n.Rssi + 85) / 25.0, 0, 1);
        return j > 0.02 ? (AirKind.Adjacent, frac, j) : null;
    }

    public static double Score(IEnumerable<AirNet> nets, string band, int ch, int width) =>
        nets.Sum(n => Impact(n, band, ch, width)?.Impact ?? 0);

    public static (string, IBrush) Level(double s) => s < 0.6 ? ("Низкие", Ui.Green) : s < 1.8 ? ("Умеренные", Ui.Yellow) : ("Высокие", Ui.Red);

    public static int[] Candidates(string band, int width) => band switch
    {
        "2.4" => [1, 6, 11],
        "5" => width <= 20 ? [36, 40, 44, 48, 149, 153, 157, 161, 165] : width <= 40 ? [36, 44, 149, 157] : width <= 80 ? [36, 149] : [36],
        _ => [],
    };

    public static AirAnalysis Analyze(string band, int ch, int width, string? bssid, string? ssid, IReadOnlyList<AirNet> nets)
    {
        var others = nets.Where(n => string.IsNullOrEmpty(bssid) || !n.Bssid.Equals(bssid, StringComparison.OrdinalIgnoreCase)).ToList();
        var list = others.Select(n => (n, r: Impact(n, band, ch, width)))
            .Where(x => x.r != null)
            .Select(x => new Interferer(x.n, x.r!.Value.Kind, x.r.Value.Frac, x.r.Value.Impact, !string.IsNullOrEmpty(ssid) && x.n.Ssid == ssid))
            .OrderByDescending(i => i.Impact).ToList();
        var total = list.Sum(i => i.Impact);
        (int, double)? rec = null;
        var scored = Candidates(band, width).Select(c => (c, Score(others, band, c, width))).ToList();
        if (scored.Count > 0)
        {
            var best = scored.MinBy(x => x.Item2);
            if (best.c != ch && best.Item2 < total - 0.3) rec = best;
        }
        return new AirAnalysis(band, ch, width, list, total, rec);
    }
}

public sealed record AirSample(int Sec, int? Rssi, double? Ping, bool Lost, bool Down);

public sealed class AirEpisode
{
    public int Start, End, Loss, Spikes, Drops, Down;
    public double? MaxPing;
    public int? MinRssi;
    public int Duration => End - Start + 1;
    public string Kinds => string.Join(", ", new[]
    {
        Down > 0 ? $"нет связи {Down}" : null, Loss > 0 ? $"потери {Loss}" : null,
        Spikes > 0 ? $"скачки ping {Spikes}" : null, Drops > 0 ? $"провал сигнала {Drops}" : null,
    }.Where(s => s != null));
}

public sealed class AirWatchStats
{
    public int Count;
    public double? LossPct, Median, P95, Jitter;
    public List<AirEpisode> Episodes = [];
    public double DisturbedPct;
    public List<(string Text, IBrush Color)> Findings = [];

    static double? MedianOf(List<double> v)
    {
        if (v.Count == 0) return null;
        var s = v.OrderBy(x => x).ToList(); var m = s.Count / 2;
        return s.Count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2;
    }

    public static string Clock(int sec) => $"{sec / 60}:{sec % 60:00}";

    public static AirWatchStats Compute(IReadOnlyList<AirSample> samples, string band, bool pingAvailable, AirAnalysis? neighbors)
    {
        var st = new AirWatchStats { Count = samples.Count };
        if (samples.Count == 0) return st;
        var pings = samples.Where(s => s.Ping != null).Select(s => s.Ping!.Value).ToList();
        if (pingAvailable)
        {
            st.LossPct = 100.0 * samples.Count(s => s.Lost) / samples.Count;
            st.Median = MedianOf(pings);
            if (pings.Count > 0) st.P95 = pings.OrderBy(x => x).ElementAt(Math.Min(pings.Count - 1, (int)(pings.Count * 0.95)));
        }
        if (pings.Count > 1) st.Jitter = pings.Zip(pings.Skip(1), (a, b) => Math.Abs(b - a)).Average();
        var medRssi = MedianOf(samples.Where(s => s.Rssi != null).Select(s => (double)s.Rssi!.Value).ToList());
        var enough = samples.Count >= 10;

        foreach (var s in samples)
        {
            var spike = enough && s.Ping is { } p && st.Median is { } m && p > Math.Max(m * 3, m + 15);
            var drop = enough && s.Rssi is { } r && medRssi is { } mr && r < mr - 8;
            if (!(s.Lost || spike || drop || s.Down)) continue;
            if (st.Episodes.Count == 0 || s.Sec - st.Episodes[^1].End > 3) st.Episodes.Add(new AirEpisode { Start = s.Sec, End = s.Sec });
            var e = st.Episodes[^1];
            e.End = s.Sec;
            if (s.Lost) e.Loss++; if (spike) e.Spikes++; if (drop) e.Drops++; if (s.Down) e.Down++;
            if (s.Ping is { } pp) e.MaxPing = Math.Max(e.MaxPing ?? 0, pp);
            if (s.Rssi is { } rr) e.MinRssi = Math.Min(e.MinRssi ?? 0, rr);
        }
        st.DisturbedPct = 100.0 * st.Episodes.Sum(e => e.Duration) / samples.Count;

        int drops = st.Episodes.Sum(e => e.Drops), down = st.Episodes.Sum(e => e.Down);
        var f = st.Findings;
        var inv = CultureInfo.InvariantCulture;
        if (!enough) { f.Add(("Идёт сбор данных: выводы появятся через 10 секунд.", Ui.Secondary)); return st; }
        if (st.Episodes.Count == 0 && (st.LossPct ?? 0) < 1)
            f.Add(("Эфир спокойный: за время наблюдения не было провалов сигнала, скачков задержки и потерь.", Ui.Green));
        if (down > 0)
            f.Add(($"Компьютер терял подключение к Wi-Fi на {down} с: роутер перезагружался, сеть отключала устройство или связь пропадала из-за слабого сигнала.", Ui.Red));
        if (drops > 0)
            f.Add(($"Сигнал проседал на 8 dB и больше ({drops} с): препятствие между вами и роутером, движение людей, перемещение ноутбука или роутер снижал мощность.", Ui.Orange));
        var quietEps = st.Episodes.Where(e => e.Loss + e.Spikes > 0 && e.Drops == 0 && e.Down == 0).ToList();
        var quiet = quietEps.Sum(e => e.Duration);
        int ql = quietEps.Sum(e => e.Loss), qs = quietEps.Sum(e => e.Spikes);
        var what = ql > 0 && qs > 0 ? "Задержка подскакивала и пакеты терялись" : ql > 0 ? "Пакеты терялись" : "Задержка подскакивала";
        if (quiet > 0)
        {
            var t = $"{what} при ровном сигнале ({quiet} с): эфир занят другими устройствами и соседними сетями, работает источник помех не из Wi-Fi (микроволновка, Bluetooth, радионяня) или перегружен сам роутер.";
            if (band == "2.4") t += " В 2,4 ГГц так часто мешает микроволновка — проверьте, совпадают ли всплески с её работой.";
            if (neighbors != null && neighbors.CoCount + neighbors.AdjCount > 0) t += $" Рядом {neighbors.CoCount + neighbors.AdjCount} сет. на вашем и соседних каналах — см. список выше.";
            f.Add((t, Ui.Orange));
        }
        if (st.LossPct is { } l && l >= 2) f.Add(($"Потери до роутера {l.ToString("0.0", inv)} %: звонки и игры будут прерываться. Норма — меньше 1 %.", Ui.Red));
        if (st.Jitter is { } j && j > 10 && st.Median is { } jm && st.P95 is { } jp && jp - jm > 10) f.Add(($"Большой разброс задержки (джиттер {j.ToString("0.0", inv)} мс) — признак борьбы за эфир.", Ui.Orange));
        return st;
    }
}

/// <summary>Ряд значений по секундам: оранжевые полосы — эпизоды помех, красные линии — потери.</summary>
public sealed class AirChart : Control
{
    IReadOnlyList<double?> _values = [];
    IReadOnlyList<bool> _lost = [];
    IReadOnlyList<AirEpisode> _episodes = [];
    int _n = 60;
    public IBrush Line { get; set; } = Ui.Accent;
    public string Unit { get; set; } = "";
    static readonly Typeface Face = new(FontFamily.Default);
    static readonly IPen GridPen = new Pen(new SolidColorBrush(Color.FromArgb(40, 255, 255, 255)), 1);

    public AirChart() { Height = 130; }

    public void Set(IReadOnlyList<double?> values, IReadOnlyList<bool> lost, IReadOnlyList<AirEpisode> episodes, int n)
    {
        _values = values; _lost = lost; _episodes = episodes; _n = Math.Max(2, n);
        InvalidateVisual();
    }

    public override void Render(DrawingContext ctx)
    {
        double w = Bounds.Width, h = Bounds.Height;
        if (w < 40 || h < 20) return;
        const double left = 44, top = 6, bottom = 18;
        var pw = w - left - 4; var ph = h - top - bottom;
        double X(double i) => left + pw * i / (_n - 1);
        var ok = _values.Where(v => v != null).Select(v => v!.Value).ToList();
        double lo = 0, hi = 1;
        if (ok.Count > 0)
        {
            lo = ok.Min(); hi = ok.Max();
            var pad = Math.Max(1, (hi - lo) * 0.15);
            lo = ok.Min() >= 0 ? Math.Max(0, lo - pad) : lo - pad; hi += pad;
        }
        for (var k = 0; k <= 3; k++)
        {
            var y = top + ph * k / 3;
            ctx.DrawLine(GridPen, new Point(left, y), new Point(w - 4, y));
            if (ok.Count == 0) continue;
            var v = hi - (hi - lo) * k / 3;
            var ft = new FormattedText(v.ToString(Math.Abs(hi - lo) < 10 ? "0.#" : "0", CultureInfo.InvariantCulture), CultureInfo.InvariantCulture,
                FlowDirection.LeftToRight, Face, 10, Ui.Secondary);
            ctx.DrawText(ft, new Point(left - 6 - ft.Width, y - ft.Height / 2));
        }
        for (var s = 0; s < _n; s += _n <= 120 ? 15 : _n <= 600 ? 60 : 300)
        {
            var ft = new FormattedText(AirWatchStats.Clock(s), CultureInfo.InvariantCulture, FlowDirection.LeftToRight, Face, 10, Ui.Secondary);
            ctx.DrawText(ft, new Point(Math.Min(w - ft.Width - 2, X(s) - (s == 0 ? 0 : ft.Width / 2)), h - bottom + 3));
        }
        var band = new SolidColorBrush(Color.FromArgb(46, 255, 162, 58));
        foreach (var e in _episodes)
        {
            var x0 = Math.Max(left, X(e.Start - 0.5)); var x1 = Math.Min(w - 4, X(e.End + 0.5));
            ctx.FillRectangle(band, new Rect(x0, top, Math.Max(2, x1 - x0), ph));
        }
        var lostPen = new Pen(new SolidColorBrush(Color.FromArgb(180, 255, 90, 82)), 1.5);
        for (var i = 0; i < _lost.Count; i++)
            if (_lost[i]) ctx.DrawLine(lostPen, new Point(X(i), top), new Point(X(i), top + ph));
        if (ok.Count == 0) return;
        var pen = new Pen(Line, 2) { LineJoin = PenLineJoin.Round };
        Point? prev = null;
        for (var i = 0; i < _values.Count; i++)
        {
            if (_values[i] is not { } v) { prev = null; continue; }
            var p = new Point(X(i), top + ph * (1 - (v - lo) / (hi - lo)));
            if (prev is { } pp) ctx.DrawLine(pen, pp, p);
            prev = p;
        }
    }
}

public sealed class InterferenceTool : ToolView
{
    readonly StatCard _net = new("Сеть", "—", MaterialIconKind.Wifi);
    readonly StatCard _chan = new("Канал и ширина", "—", MaterialIconKind.RulerSquare);
    readonly StatCard _sig = new("Сигнал", "—", MaterialIconKind.SignalCellular3);
    readonly StatCard _level = new("Помехи от соседей", "—", MaterialIconKind.AlertOutline);
    readonly TextBlock _scanInfo = Ui.Caption("");
    readonly TextBlock _counts = Ui.Text("", 13);
    readonly TextBlock _rec = Ui.Text("", 13, Ui.Green, wrap: true);
    readonly TextBlock _bandHint = Ui.Caption("");
    readonly TextBlock _error = Ui.Text("", 13, Ui.Orange, wrap: true);
    readonly Table _table = new(["Сеть", "BSSID", "Канал", "Ширина", "Сигнал", "Тип", "Влияние"],
        ["*", "140", "60", "70", "80", "110", "150"], "На вашем канале и соседних нет других сетей.");

    readonly Ui.Segmented _minutes;
    readonly Ui.RunButton _run;
    readonly StackPanel _watchBody = Ui.V(10);
    readonly TextBlock _watchHint = Ui.Caption("Каждую секунду записываются сигнал и ping до роутера. Оставьте ноутбук на месте и пользуйтесь сетью как обычно: всплески будут отмечены на графике. Чтобы проверить подозрительный прибор, включите его во время наблюдения.");
    readonly StatCard _elapsed = new("Прошло", "—", MaterialIconKind.Clock);
    readonly StatCard _loss = new("Потери", "—", MaterialIconKind.CloseOctagon);
    readonly StatCard _ping = new("Ping медиана / 95 %", "—", MaterialIconKind.Timer);
    readonly StatCard _jitter = new("Джиттер", "—", MaterialIconKind.ChartLineVariant);
    readonly StatCard _eps = new("Эпизодов помех", "—", MaterialIconKind.LightningBolt);
    readonly TextBlock _noGw = Ui.Text("Шлюз не найден — записывается только сигнал.", 13, Ui.Orange);
    readonly AirChart _pingChart = new() { Line = Ui.Accent };
    readonly AirChart _rssiChart = new() { Line = Ui.Green };
    readonly StackPanel _findings = Ui.V(6);
    readonly StackPanel _episodes = Ui.V(3);

    static readonly int[] MinuteOptions = [1, 2, 5, 10, 30];
    int _minutesSel = 5;
    WlanApi.Link? _link;
    string _band = "2.4";
    int _width = 20;
    List<AirNet> _nets = [];
    DateTime? _lastScan;
    readonly List<AirSample> _samples = [];
    bool _pingAvailable;
    AirWatchStats _stats = new();
    CancellationTokenSource? _live, _watch;

    public InterferenceTool()
    {
        _minutes = new Ui.Segmented(MinuteOptions.Select(m => $"{m} мин"), 2, i => _minutesSel = MinuteOptions[i]);
        _run = new Ui.RunButton("Наблюдать", "Стоп", StartWatch, StopWatch);

        var neighbors = Ui.Card(null,
            Ui.Row(10, Ui.Headline("Соседние сети, которые мешают"), _scanInfo, Ui.Button("Сканировать", () => Scan(true), MaterialIconKind.Refresh)),
            _error, _counts, _rec, _table, _bandHint);
        _table.MaxHeight = 420;

        var charts = Ui.V(6,
            Ui.Caption("Ping до роутера, мс · красные линии — потери, оранжевые полосы — эпизоды помех"), _pingChart,
            Ui.Caption("Сигнал, dBm"), _rssiChart);
        _watchBody.Children.AddRange([Ui.Columns(10, _elapsed, _loss, _ping, _jitter, _eps), _noGw, charts, _findings, _episodes]);
        _watchBody.IsVisible = false;
        var watch = Ui.Card(null,
            Ui.Row(10, Ui.Headline("Наблюдение за эфиром"), _minutes, _run),
            _watchHint, _watchBody);

        var page = Ui.V(14, Ui.Columns(10, _net, _chan, _sig, _level), neighbors, watch);
        page.Margin = new Thickness(0, 0, 8, 0);
        Content = Ui.Scroll(page);
        _error.IsVisible = false;
        _rec.IsVisible = false;
        RenderNeighbors();
    }

    public override void Shown()
    {
        LiveLoop();
        if (_lastScan == null) Scan(true);
    }

    async void LiveLoop()
    {
        if (_live != null) return;
        var cts = _live = new CancellationTokenSource();
        try
        {
            while (!cts.IsCancellationRequested)
            {
                _link = await Task.Run(WlanApi.ReadLink);
                RenderCurrent();
                await Task.Delay(2000, cts.Token);
                if (_watch == null && (!IsVisible || Parent == null)) break;
            }
        }
        catch (OperationCanceledException) { }
        if (_live == cts) _live = null;
    }

    async void Scan(bool fresh)
    {
        if (fresh) await Task.Run(WlanApi.Scan);
        var snap = await Task.Run(WlanApi.Read);
        Apply(snap);
        if (fresh && OperatingSystem.IsWindows())
        {
            await Task.Delay(3500);
            Apply(await Task.Run(WlanApi.Read));
        }
    }

    void Apply(WlanApi.Snapshot snap)
    {
        _nets = snap.Networks.Select(n => new AirNet(n.Ssid, n.Bssid, n.Rssi, AirMath.BandOf(n.FreqMhz), n.Channel, n.WidthMhz)).ToList();
        var mine = snap.Networks.FirstOrDefault(n => n.Mine);
        if (mine != null) { _band = AirMath.BandOf(mine.FreqMhz); _width = mine.WidthMhz; }
        _lastScan = DateTime.Now;
        _error.Text = snap.Error ?? "";
        _error.IsVisible = snap.Error != null;
        RenderCurrent();
    }

    AirAnalysis? Analysis()
    {
        if (_link == null || _link.Channel <= 0) return null;
        // диапазон по собственной точке доступа из скана; без неё — по номеру канала
        var mine = _nets.FirstOrDefault(n => n.Bssid.Equals(_link.Bssid, StringComparison.OrdinalIgnoreCase));
        var band = mine?.Band ?? (_band == "6" ? "6" : _link.Channel <= 14 ? "2.4" : "5");
        var width = mine?.Width ?? _width;
        return AirMath.Analyze(band, _link.Channel, width, _link.Bssid, _link.Ssid, _nets);
    }

    void RenderCurrent()
    {
        var a = Analysis();
        if (_link == null)
        {
            _net.Set(OperatingSystem.IsWindows() ? "нет связи" : "только Windows", Ui.Secondary);
            _chan.Set("—"); _sig.Set("—"); _level.Set("—");
        }
        else
        {
            _net.Set(string.IsNullOrEmpty(_link.Ssid) ? "скрыто" : _link.Ssid);
            _chan.Set(a != null ? $"{a.Channel} · {AirMath.BandTitle(a.Band)} · {a.Width} МГц" : $"{_link.Channel}");
            _sig.Set($"{_link.Rssi} dBm", _link.Rssi >= -60 ? Ui.Green : _link.Rssi >= -70 ? Ui.Yellow : _link.Rssi >= -80 ? Ui.Orange : Ui.Red);
            if (a != null) _level.Set(a.Level.Title, a.Level.Color); else _level.Set("—");
        }
        RenderNeighbors(a);
    }

    void RenderNeighbors(AirAnalysis? a = null)
    {
        _scanInfo.Text = _lastScan is { } t ? $"Скан: {t:HH:mm:ss}" : "";
        _scanInfo.HorizontalAlignment = HorizontalAlignment.Right;
        if (a == null)
        {
            _counts.Text = OperatingSystem.IsWindows() ? "Подключитесь к Wi-Fi, чтобы оценить помехи." : "Анализ помех работает в Windows.";
            _rec.IsVisible = false;
            _table.SetRows([]);
            _table.IsVisible = false;
            _bandHint.Text = "";
            return;
        }
        _table.IsVisible = true;
        _counts.Text = $"На том же канале: {a.CoCount} · с перекрытием: {a.AdjCount}";
        var inv = CultureInfo.InvariantCulture;
        _rec.Text = a.Recommended is { } r
            ? $"Свободнее канал {r.Channel}: помехи {r.Score.ToString("0.00", inv)} против {a.Score.ToString("0.00", inv)} на текущем. Канал меняется в настройках роутера."
            : _lastScan != null ? "Текущий канал — один из лучших." : "";
        _rec.IsVisible = _rec.Text.Length > 0;
        _table.SetRows(a.Interferers.Take(40).Select(i =>
        {
            var bar = new ProgressBar { Minimum = 0, Maximum = 1, Value = i.Impact, Width = 90, Height = 6, MinHeight = 6, VerticalAlignment = VerticalAlignment.Center,
                Foreground = i.Impact > 0.66 ? Ui.Red : i.Impact > 0.33 ? Ui.Orange : Ui.Yellow };
            return new Table.Row(
                Table.Cell(i.Net.Ssid + (i.Mine ? "  · ваша" : "")),
                Table.Cell(i.Net.Bssid, Ui.Secondary, mono: true),
                Table.Cell($"{i.Net.Channel}"),
                Table.Cell($"{i.Net.Width} МГц"),
                Table.Cell($"{i.Net.Rssi} dBm", i.Net.Rssi >= -60 ? Ui.Green : i.Net.Rssi >= -70 ? Ui.Yellow : Ui.Orange),
                Table.Cell(i.KindTitle),
                Ui.H(6, bar, Ui.Text($"{Math.Round(i.Impact * 100)} %", 12, Ui.Secondary)));
        }));
        _bandHint.Text = a.Band == "2.4"
            ? "В 2,4 ГГц не перекрываются только каналы 1, 6 и 11. Сети на промежуточных каналах (2–5, 7–10) мешают сильнее, чем сети на том же канале: их передачу роутер не может распознать и просто принимает за шум."
            : "Сети на том же канале делят с вашей эфир по очереди. Сети, чья широкая полоса (40/80/160 МГц) накрывает ваш канал, мешают частично.";
    }

    async void StartWatch()
    {
        if (_watch != null) return;
        var first = await Task.Run(WlanApi.ReadLink);
        if (first == null)
        {
            Toast(OperatingSystem.IsWindows() ? "Нет подключения к Wi-Fi" : "Наблюдение за Wi-Fi работает в Windows");
            return;
        }
        var cts = _watch = new CancellationTokenSource();
        _run.SetRunning(true);
        _minutes.IsEnabled = false;
        _samples.Clear();
        _stats = new AirWatchStats();
        _watchHint.IsVisible = false;
        _watchBody.IsVisible = true;
        LiveLoop();
        var total = _minutesSel * 60;
        var gw = await Task.Run(NetInfo.Gateway);
        IPAddress? addr = gw != null && IPAddress.TryParse(gw, out var a) ? a : null;
        _pingAvailable = addr != null;
        var t0 = DateTime.UtcNow;
        try
        {
            for (var k = 0; k < total && !cts.IsCancellationRequested; k++)
            {
                var pingTask = addr != null ? Icmp.SendAsync(addr, 900) : Task.FromResult(new Icmp.Reply(System.Net.NetworkInformation.IPStatus.Unknown, null, null));
                var link = await Task.Run(WlanApi.ReadLink);
                var rtt = (await pingTask).Ms;
                _link = link;
                _samples.Add(new AirSample(k, link?.Rssi, rtt, addr != null && rtt == null, link == null));
                RenderWatch(total);
                var wait = t0.AddSeconds(k + 1) - DateTime.UtcNow;
                if (wait > TimeSpan.Zero) await Task.Delay(wait, cts.Token);
            }
        }
        catch (OperationCanceledException) { }
        _watch = null;
        _run.SetRunning(false);
        _minutes.IsEnabled = true;
    }

    void StopWatch() => _watch?.Cancel();

    void RenderWatch(int total)
    {
        var a = Analysis();
        _stats = AirWatchStats.Compute(_samples, a?.Band ?? _band, _pingAvailable, a);
        var s = _stats;
        var inv = CultureInfo.InvariantCulture;
        _elapsed.Set($"{AirWatchStats.Clock(s.Count)} из {AirWatchStats.Clock(total)}");
        _loss.Set(s.LossPct is { } l ? $"{l.ToString("0.0", inv)} %" : "—", s.LossPct is not { } ll ? null : ll >= 2 ? Ui.Red : ll > 0 ? Ui.Orange : Ui.Green);
        _ping.Set(s.Median is { } m ? $"{m.ToString("0.0", inv)} / {(s.P95 ?? m).ToString("0.0", inv)} мс" : "—");
        _jitter.Set(s.Jitter is { } j ? $"{j.ToString("0.0", inv)} мс" : "—", s.Jitter > 10 ? Ui.Orange : null);
        _eps.Set($"{s.Episodes.Count} · {s.DisturbedPct.ToString("0", inv)} %", s.Episodes.Count == 0 ? Ui.Green : Ui.Orange);
        _noGw.IsVisible = !_pingAvailable;
        var n = Math.Max(60, _samples.Count);
        _pingChart.Set(_samples.Select(x => x.Ping).ToList(), _samples.Select(x => x.Lost).ToList(), s.Episodes, n);
        _rssiChart.Set(_samples.Select(x => x.Rssi is { } r ? (double?)r : null).ToList(), [], s.Episodes, n);
        _findings.Children.Clear();
        foreach (var (t, c) in s.Findings) _findings.Children.Add(Ui.Text("• " + t, 13, c, wrap: true));
        _episodes.Children.Clear();
        if (s.Episodes.Count > 0)
        {
            _episodes.Children.Add(Ui.Headline("Эпизоды"));
            foreach (var e in s.Episodes.TakeLast(20).Reverse())
                _episodes.Children.Add(Ui.Text($"{AirWatchStats.Clock(e.Start)}–{AirWatchStats.Clock(e.End + 1)}   {e.Duration} с   {e.Kinds}" +
                    (e.MaxPing is { } mp ? $"   ping до {mp.ToString("0", inv)} мс" : "") +
                    (e.MinRssi is { } mr && e.Drops > 0 ? $"   сигнал {mr} dBm" : ""), 13));
        }
    }

    public override RichReport? Rich()
    {
        if (_link == null) return null;
        var a = Analysis();
        var inv = CultureInfo.InvariantCulture;
        static RTone T(IBrush c) => c == Ui.Green ? RTone.Good : c == Ui.Red ? RTone.Bad : c == Ui.Orange ? RTone.Warn : RTone.Muted;
        var r = new RichReport($"Сеть {(string.IsNullOrEmpty(_link.Ssid) ? "скрыто" : _link.Ssid)} · канал {_link.Channel}" +
                               (a != null ? $" ({AirMath.BandTitle(a.Band)}, {a.Width} МГц)" : ""));
        var m = new List<RMetric> { new("Сигнал", $"{_link.Rssi} dBm", R.Signal(_link.Rssi)) };
        if (a != null)
        {
            m.Add(new RMetric("Помехи от соседей", a.Level.Title, T(a.Level.Color), $"оценка {a.Score.ToString("0.00", inv)}"));
            m.Add(new RMetric("Соседних сетей", $"{a.CoCount + a.AdjCount}", Note: $"на канале {a.CoCount}, с перекрытием {a.AdjCount}"));
        }
        r.Metrics(m);
        if (a != null)
        {
            r.Heading("Соседние сети, которые мешают");
            if (a.Recommended is { } rec) r.Note(RTone.Warn, $"Свободнее канал {rec.Channel}: оценка помех {rec.Score.ToString("0.00", inv)} против {a.Score.ToString("0.00", inv)} сейчас.");
            else r.Note(RTone.Good, "Текущий канал — один из лучших в этом диапазоне.");
            if (a.Interferers.Count > 0)
            {
                r.Chart(new RChart("Влияние соседних сетей", "%", [new RSeries("", a.Interferers.Select(i => (double?)Math.Round(i.Impact * 100)).ToList(), RTone.Warn)])
                    { XLabels = a.Interferers.Select(i => (i.Net.Ssid.Length > 0 ? i.Net.Ssid : "скрытая") is var s && s.Length > 12 ? s[..12] : s).ToList(), Bars = true });
                r.Table(["Сеть", "BSSID", ">Канал", ">Ширина", ">Сигнал", "Тип", ">Влияние"], a.Interferers.Select(i => new[]
                {
                    R.C((i.Net.Ssid.Length > 0 ? i.Net.Ssid : "(скрытая)") + (i.Mine ? " (ваша)" : ""), i.Mine ? RTone.Accent : RTone.Plain),
                    R.C(i.Net.Bssid, mono: true), R.C($"{i.Net.Channel}"), R.C($"{i.Net.Width} МГц"), R.C($"{i.Net.Rssi} dBm", R.Signal(i.Net.Rssi)),
                    R.C(i.KindTitle), R.C($"{Math.Round(i.Impact * 100)} %", i.Impact >= 0.5 ? RTone.Bad : i.Impact >= 0.2 ? RTone.Warn : RTone.Plain),
                }));
            }
        }
        var st = _stats;
        if (st.Count > 0)
        {
            r.Heading("Наблюдение за эфиром", $"{AirWatchStats.Clock(st.Count)} · каждую секунду");
            r.Metrics(new RMetric("Потери", st.LossPct is { } l ? $"{l.ToString("0.0", inv)} %" : "—", R.Loss(st.LossPct ?? 0)),
                new RMetric("Ping медиана", R.Ms(st.Median), R.Latency(st.Median), $"95 %: {R.Ms(st.P95)}"),
                new RMetric("Джиттер", R.Ms(st.Jitter), (st.Jitter ?? 0) > 10 ? RTone.Warn : RTone.Plain),
                new RMetric("Эпизодов помех", $"{st.Episodes.Count}", st.Episodes.Count == 0 ? RTone.Good : RTone.Warn, $"{st.DisturbedPct.ToString("0", inv)} % времени"));
            var bands = st.Episodes.Select(e => (e.Start, e.End)).ToList();
            var labels = _samples.Select(x => AirWatchStats.Clock(x.Sec)).ToList();
            r.Chart(new RChart("Ping до роутера", "мс", [new RSeries("Ping", _samples.Select(x => x.Ping).ToList())])
                { XLabels = labels, Bands = bands, Marks = _samples.Where(x => x.Lost).Select(x => x.Sec).ToList() });
            r.Chart(new RChart("Сигнал", "dBm", [new RSeries("Сигнал", _samples.Select(x => x.Rssi is { } v ? (double?)v : null).ToList(), RTone.Good)])
                { XLabels = labels, Bands = bands, Zero = false });
            r.Notes(st.Findings.Select(f => (T(f.Color), f.Text)));
            if (st.Episodes.Count > 0)
            {
                r.Heading("Эпизоды");
                r.Table(["Время", ">Длит.", "Что было", ">Ping до", ">Сигнал до"], st.Episodes.Select(e => new[]
                {
                    R.C($"{AirWatchStats.Clock(e.Start)}–{AirWatchStats.Clock(e.End + 1)}", mono: true), R.C($"{e.Duration} с"), R.C(e.Kinds, RTone.Warn),
                    R.C(e.MaxPing is { } p ? $"{Math.Round(p)} мс" : "—"), R.C(e.MinRssi is { } s ? $"{s} dBm" : "—"),
                }));
            }
        }
        return r;
    }
}
