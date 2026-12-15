using System.Globalization;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Media;

namespace SysAdminTool.Core;

/// <summary>Линейный график нескольких рядов с сеткой и подписями оси Y.</summary>
public sealed class LineChart : Control
{
    public sealed record Series(string Name, IBrush Color, IReadOnlyList<double?> Points);

    List<Series> _series = new();
    public string Unit { get; set; } = "";
    /// <summary>Сколько точек показывать по оси X (0 — по самому длинному ряду).</summary>
    public int Capacity { get; set; }
    public double MinTop { get; set; } = 1;

    static readonly Typeface Face = new(FontFamily.Default);
    static readonly IPen GridPen = new Pen(new SolidColorBrush(Color.FromArgb(40, 255, 255, 255)), 1);

    public void Set(params Series[] series)
    {
        _series = series.ToList();
        InvalidateVisual();
    }

    /// <summary>Округление шкалы вверх до «красивого» числа: 1, 2, 2.5, 5 × 10^n.</summary>
    public static double NiceCeil(double v)
    {
        if (v <= 0) return 1;
        var exp = Math.Pow(10, Math.Floor(Math.Log10(v)));
        foreach (var m in new[] { 1, 2, 2.5, 5, 10 })
            if (m * exp >= v) return m * exp;
        return 10 * exp;
    }

    public override void Render(DrawingContext ctx)
    {
        var w = Bounds.Width; var h = Bounds.Height;
        if (w < 20 || h < 20) return;
        var all = _series.SelectMany(s => s.Points).Where(p => p.HasValue).Select(p => p!.Value).ToList();
        var count = Math.Max(Capacity, _series.Count == 0 ? 0 : _series.Max(s => s.Points.Count));
        const double left = 44, bottom = 6, top = 6;
        var plotW = w - left - 4; var plotH = h - top - bottom;
        var max = NiceCeil(Math.Max(MinTop, all.Count > 0 ? all.Max() * 1.1 : 0));

        for (var i = 0; i <= 4; i++)
        {
            var y = top + plotH * i / 4;
            ctx.DrawLine(GridPen, new Point(left, y), new Point(w - 4, y));
            if (all.Count == 0) continue;
            var label = Fmt(max * (4 - i) / 4);
            var ft = new FormattedText(label, CultureInfo.CurrentCulture, FlowDirection.LeftToRight, Face, 10, Ui.Secondary);
            ctx.DrawText(ft, new Point(left - 6 - ft.Width, y - ft.Height / 2));
        }
        if (count < 2) return;

        foreach (var s in _series)
        {
            var pen = new Pen(s.Color, 2) { LineJoin = PenLineJoin.Round };
            Point? prev = null;
            for (var i = 0; i < s.Points.Count; i++)
            {
                if (s.Points[i] is not { } v) { prev = null; continue; }
                var p = new Point(left + plotW * i / (count - 1), top + plotH * (1 - Math.Min(v, max) / max));
                if (prev is { } pp) ctx.DrawLine(pen, pp, p);
                else if (i == s.Points.Count - 1 || s.Points[Math.Min(i + 1, s.Points.Count - 1)] == null)
                    ctx.DrawEllipse(s.Color, null, p, 2, 2);
                prev = p;
            }
        }
    }

    static string Fmt(double v) => v >= 100 ? v.ToString("0") : v >= 10 ? v.ToString("0.#") : v.ToString("0.##");
}

/// <summary>Мини-история в виде столбиков (MTR, мониторинг): высота — задержка, красный — потеря.</summary>
public sealed class HistoryBars : Control
{
    IReadOnlyList<double?> _values = [];
    public int Capacity { get; set; } = 30;
    public double Scale { get; set; }

    public HistoryBars() { Height = 18; Width = 120; }

    public void Set(IReadOnlyList<double?> values)
    {
        _values = values;
        InvalidateVisual();
    }

    public static IBrush ColorFor(double ms) => ms < 50 ? Ui.Green : ms < 150 ? Ui.Yellow : ms < 300 ? Ui.Orange : Ui.Red;

    public override void Render(DrawingContext ctx)
    {
        var w = Bounds.Width; var h = Bounds.Height;
        var vals = _values.Count > Capacity ? _values.Skip(_values.Count - Capacity).ToList() : _values.ToList();
        var bw = w / Capacity;
        var max = Scale > 0 ? Scale : Math.Max(1, vals.Where(v => v.HasValue).Select(v => v!.Value).DefaultIfEmpty(1).Max());
        for (var i = 0; i < vals.Count; i++)
        {
            var x = w - (vals.Count - i) * bw;
            if (vals[i] is { } v)
            {
                var bh = Math.Max(2, h * Math.Min(1, v / max));
                ctx.FillRectangle(ColorFor(v), new Rect(x + 0.5, h - bh, Math.Max(1, bw - 1), bh));
            }
            else ctx.FillRectangle(new SolidColorBrush(Color.Parse("#B23A3A")), new Rect(x + 0.5, 0, Math.Max(1, bw - 1), h));
        }
    }
}

/// <summary>Столбики загрузки каналов Wi-Fi: по оси X каналы, у каждой сети — «колокол» ширины канала.</summary>
public sealed class ChannelChart : Control
{
    public sealed record Net(string Ssid, int Channel, int WidthMhz, int Signal, bool Mine);
    List<Net> _nets = new();
    bool _band5;

    static readonly Typeface Face = new(FontFamily.Default);

    public void Set(List<Net> nets, bool band5)
    {
        _nets = nets;
        _band5 = band5;
        InvalidateVisual();
    }

    public override void Render(DrawingContext ctx)
    {
        var w = Bounds.Width; var h = Bounds.Height;
        int[] channels = _band5
            ? [36, 40, 44, 48, 52, 56, 60, 64, 100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140, 144, 149, 153, 157, 161, 165]
            : [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14];
        const double bottom = 18, left = 8;
        var plotW = w - left * 2; var plotH = h - bottom - 4;
        var step = plotW / (channels.Length + 1);
        double X(int ch)
        {
            var i = Array.IndexOf(channels, ch);
            if (i < 0)
            {
                // ближайший канал из списка
                var best = channels.OrderBy(c => Math.Abs(c - ch)).First();
                i = Array.IndexOf(channels, best);
            }
            return left + step * (i + 1);
        }
        var grid = new Pen(new SolidColorBrush(Color.FromArgb(40, 255, 255, 255)), 1);
        ctx.DrawLine(grid, new Point(left, h - bottom), new Point(w - left, h - bottom));
        foreach (var ch in channels)
        {
            var ft = new FormattedText(ch.ToString(), CultureInfo.InvariantCulture, FlowDirection.LeftToRight, Face, 10, Ui.Secondary);
            ctx.DrawText(ft, new Point(X(ch) - ft.Width / 2, h - bottom + 3));
        }
        Color[] palette = [Color.Parse("#4DA3FF"), Color.Parse("#3FCF6E"), Color.Parse("#FFA23A"), Color.Parse("#C969F5"),
            Color.Parse("#F5C542"), Color.Parse("#FF6F91"), Color.Parse("#5ED6D6"), Color.Parse("#A0E060")];
        var idx = 0;
        foreach (var n in _nets.OrderBy(n => n.Mine))
        {
            var c = n.Mine ? Color.Parse("#FFFFFF") : palette[idx++ % palette.Length];
            // уровень сигнала -90…-30 дБм → высота
            var level = Math.Clamp((n.Signal + 95) / 65.0, 0.05, 1);
            var top = h - bottom - plotH * level;
            // ширина: 20 МГц ≈ 4 канала в 2,4 ГГц, в 5 ГГц канал = 20 МГц
            var halfSpan = _band5 ? step * Math.Max(1, n.WidthMhz / 20.0) / 2 : step * 2 * Math.Max(1, n.WidthMhz / 20.0);
            var cx = X(n.Channel);
            if (_band5 && n.WidthMhz > 20)
            {
                // центр широкого канала — между первичным и соседними
                var group = n.WidthMhz / 20;
                var first = channels.TakeWhile(ch => ch < n.Channel).Count();
                var start = first - first % group;
                if (start + group - 1 < channels.Length) cx = (X(channels[start]) + X(channels[start + group - 1])) / 2;
            }
            var geo = new StreamGeometry();
            using (var g = geo.Open())
            {
                g.BeginFigure(new Point(cx - halfSpan, h - bottom), true);
                g.CubicBezierTo(new Point(cx - halfSpan * 0.6, top), new Point(cx - halfSpan * 0.4, top), new Point(cx, top));
                g.CubicBezierTo(new Point(cx + halfSpan * 0.4, top), new Point(cx + halfSpan * 0.6, top), new Point(cx + halfSpan, h - bottom));
                g.EndFigure(true);
            }
            ctx.DrawGeometry(new SolidColorBrush(c, n.Mine ? 0.25 : 0.15), new Pen(new SolidColorBrush(c), n.Mine ? 2.5 : 1.5), geo);
            var label = new FormattedText(string.IsNullOrEmpty(n.Ssid) ? "(скрытая)" : n.Ssid, CultureInfo.CurrentCulture,
                FlowDirection.LeftToRight, Face, 10, new SolidColorBrush(c));
            ctx.DrawText(label, new Point(cx - label.Width / 2, Math.Max(0, top - label.Height - 1)));
        }
    }
}
