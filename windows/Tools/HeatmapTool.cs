using System.Globalization;
using System.Net;
using System.Text;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using Avalonia.Platform.Storage;
using Material.Icons;
using SysAdminTool.Core;

namespace SysAdminTool.Tools;

// Тепловая карта Wi-Fi: план помещения (картинка или сетка), точки замера и
// интерполяция между ними. Координаты точек — доли ширины и высоты плана (0…1).

public sealed class HeatPoint
{
    public double X, Y;
    public int Rssi;
    public double? PingMs, Loss;
    public string? Ssid, Bssid;
    public int Channel;
    public DateTime Time = DateTime.Now;
}

/// <summary>В Windows уровень шума недоступен, поэтому показателей два: сигнал и задержка до роутера.</summary>
public enum HeatMetric { Rssi, Ping }

public static class Heat
{
    public static string Title(HeatMetric m) => m == HeatMetric.Rssi ? "Сигнал" : "Задержка";
    public static string Unit(HeatMetric m) => m == HeatMetric.Rssi ? "dBm" : "мс";
    public static (string, string) Legend(HeatMetric m) => m == HeatMetric.Rssi ? ("−90 dBm", "−30 dBm") : ("100 мс", "2 мс");
    public static double? Value(HeatMetric m, HeatPoint p) => m == HeatMetric.Rssi ? p.Rssi : p.PingMs;

    /// <summary>0 — плохо (красный), 1 — хорошо (зелёный).</summary>
    public static double Quality(HeatMetric m, double v) =>
        Math.Clamp(m == HeatMetric.Rssi ? (v + 90) / 60 : 1 - (v - 2) / 98, 0, 1);

    public static string Label(HeatMetric m, double v) =>
        m == HeatMetric.Rssi || v >= 10 ? Math.Round(v).ToString(CultureInfo.InvariantCulture) : v.ToString("0.0", CultureInfo.InvariantCulture);

    static readonly (double T, double R, double G, double B)[] Stops =
        [(0, 0.86, 0.15, 0.15), (0.35, 0.96, 0.55, 0.10), (0.6, 0.95, 0.85, 0.15), (1, 0.20, 0.78, 0.35)];

    public static (double R, double G, double B) Rgb(double t)
    {
        for (var i = 1; i < Stops.Length; i++)
            if (t <= Stops[i].T)
            {
                var a = Stops[i - 1]; var b = Stops[i];
                var k = (t - a.T) / (b.T - a.T);
                return (a.R + (b.R - a.R) * k, a.G + (b.G - a.G) * k, a.B + (b.B - a.B) * k);
            }
        return (Stops[^1].R, Stops[^1].G, Stops[^1].B);
    }

    public static Color Color(double t)
    {
        var (r, g, b) = Rgb(t);
        return Avalonia.Media.Color.FromRgb((byte)(r * 255), (byte)(g * 255), (byte)(b * 255));
    }

    /// <summary>Обратно взвешенные расстояния; дальше ~40 % плана от ближайшей точки карта прозрачна.</summary>
    public static WriteableBitmap? Render(IReadOnlyList<HeatPoint> points, HeatMetric metric, double aspect)
    {
        var pts = points.Select(p => (p.X, p.Y, V: Value(metric, p))).Where(p => p.V != null)
            .Select(p => (p.X, p.Y, Q: Quality(metric, p.V!.Value))).ToList();
        if (pts.Count == 0) return null;
        int w = 160, h = Math.Max(20, (int)(160 / Math.Max(0.2, aspect)));
        const double inner = 0.22, outer = 0.38; // полная заливка / граница затухания
        var bmp = new WriteableBitmap(new PixelSize(w, h), new Vector(96, 96), PixelFormat.Bgra8888, AlphaFormat.Premul);
        using var fb = bmp.Lock();
        var row = new byte[w * 4];
        for (var j = 0; j < h; j++)
        {
            var y = (j + 0.5) / h;
            for (var i = 0; i < w; i++)
            {
                var x = (i + 0.5) / w;
                double num = 0, den = 0, nearest = double.MaxValue; double? exact = null;
                foreach (var (x0, y0, q0) in pts)
                {
                    var dx = (x - x0) * aspect; var dy = y - y0;
                    var d2 = dx * dx + dy * dy;
                    nearest = Math.Min(nearest, d2);
                    if (d2 < 1e-9) { exact = q0; break; }
                    var wgt = 1 / (d2 * Math.Sqrt(d2));
                    num += wgt * q0; den += wgt;
                }
                var q = exact ?? num / den;
                var d = Math.Sqrt(nearest) / Math.Max(1, aspect);
                var alpha = d < inner ? 1 : Math.Max(0, 1 - (d - inner) / (outer - inner));
                var (r, g, b) = Rgb(q);
                var a = 0.62 * alpha;
                var o = i * 4;
                row[o] = (byte)(b * a * 255); row[o + 1] = (byte)(g * a * 255);
                row[o + 2] = (byte)(r * a * 255); row[o + 3] = (byte)(a * 255);
            }
            System.Runtime.InteropServices.Marshal.Copy(row, 0, fb.Address + j * fb.RowBytes, row.Length);
        }
        return bmp;
    }
}

/// <summary>План, тепловой слой, точки и (для сохранения в PNG) шкала — всё рисуется в Render.</summary>
public sealed class HeatCanvas : Control
{
    public Bitmap? Plan;
    public WriteableBitmap? Overlay;
    public IReadOnlyList<HeatPoint> Points = [];
    public HeatMetric Metric;
    public (double X, double Y)? Measuring;
    public bool ForExport;

    public double Aspect => Plan is { } p && p.PixelSize.Height > 0 ? (double)p.PixelSize.Width / p.PixelSize.Height : 4.0 / 3.0;

    public Action<double, double>? PointTapped;
    public Action<int>? DeleteRequested;

    public HeatCanvas()
    {
        RenderOptions.SetBitmapInterpolationMode(this, BitmapInterpolationMode.HighQuality);
        Cursor = new Cursor(StandardCursorType.Cross);
        ClipToBounds = true;
    }

    /// <summary>Область плана внутри контрола (с сохранением пропорций).</summary>
    public Rect MapRect()
    {
        var b = Bounds.Size;
        var legend = ForExport ? 60 : 0;
        var avail = new Size(b.Width, Math.Max(1, b.Height - legend));
        var w = Math.Min(avail.Width, avail.Height * Aspect);
        var h = w / Aspect;
        return ForExport ? new Rect(0, 0, w, h) : new Rect((avail.Width - w) / 2, (avail.Height - h) / 2, w, h);
    }

    public override void Render(DrawingContext ctx)
    {
        if (ForExport) ctx.FillRectangle(new SolidColorBrush(Avalonia.Media.Color.Parse("#101418")), new Rect(Bounds.Size));
        var r = MapRect();
        using (ctx.PushClip(new RoundedRect(r, ForExport ? 0 : 8)))
        {
            ctx.FillRectangle(new SolidColorBrush(Avalonia.Media.Color.Parse("#1B2026")), r);
            if (Plan != null) ctx.DrawImage(Plan, new Rect(Plan.Size), r);
            else
            {
                var pen = new Pen(new SolidColorBrush(Avalonia.Media.Color.FromArgb(28, 255, 255, 255)), 1);
                var step = r.Width / 24;
                for (var x = r.X; x <= r.Right + 0.5; x += step) ctx.DrawLine(pen, new Point(x, r.Y), new Point(x, r.Bottom));
                for (var y = r.Y; y <= r.Bottom + 0.5; y += step) ctx.DrawLine(pen, new Point(r.X, y), new Point(r.Right, y));
            }
            if (Overlay != null) ctx.DrawImage(Overlay, new Rect(Overlay.Size), r);
        }
        if (!ForExport) ctx.DrawRectangle(null, new Pen(Ui.CardBorder, 1), new RoundedRect(r, 8));

        var scale = ForExport ? r.Width / 900 : 1;
        var white = new Pen(Brushes.White, 2 * scale);
        var tag = new SolidColorBrush(Avalonia.Media.Color.FromArgb(160, 0, 0, 0));
        var face = new Typeface(FontFamily.Default, FontStyle.Normal, FontWeight.SemiBold);
        foreach (var p in Points)
        {
            var v = Heat.Value(Metric, p);
            var c = new Point(r.X + p.X * r.Width, r.Y + p.Y * r.Height);
            IBrush fill = v is { } vv ? new SolidColorBrush(Heat.Color(Heat.Quality(Metric, vv))) : Brushes.Gray;
            ctx.DrawEllipse(fill, white, c, 6 * scale, 6 * scale);
            var ft = new FormattedText(v is { } lv ? Heat.Label(Metric, lv) : "—", CultureInfo.InvariantCulture,
                FlowDirection.LeftToRight, face, 11 * scale, Brushes.White);
            var tl = new Point(c.X - ft.Width / 2, c.Y + 9 * scale);
            ctx.DrawRectangle(tag, null, new RoundedRect(new Rect(tl.X - 4 * scale, tl.Y - 1, ft.Width + 8 * scale, ft.Height + 2), 7 * scale));
            ctx.DrawText(ft, tl);
        }
        if (Measuring is { } m)
        {
            var c = new Point(r.X + m.X * r.Width, r.Y + m.Y * r.Height);
            ctx.DrawEllipse(new SolidColorBrush(Avalonia.Media.Color.FromArgb(90, 77, 163, 255)), new Pen(Ui.Accent, 2), c, 14, 14);
        }

        if (ForExport)
        {
            var (lo, hi) = Heat.Legend(Metric);
            var y = r.Bottom + 30;
            var lf = new FormattedText(lo, CultureInfo.InvariantCulture, FlowDirection.LeftToRight, new Typeface(FontFamily.Default), 20, Ui.Secondary);
            ctx.DrawText(lf, new Point(20, y - lf.Height / 2));
            var gx = 20 + lf.Width + 14;
            var grad = new LinearGradientBrush { StartPoint = new RelativePoint(0, 0, RelativeUnit.Relative), EndPoint = new RelativePoint(1, 0, RelativeUnit.Relative) };
            for (var k = 0; k <= 10; k++) grad.GradientStops.Add(new GradientStop(Heat.Color(k / 10.0), k / 10.0));
            ctx.DrawRectangle(grad, null, new RoundedRect(new Rect(gx, y - 6, 360, 12), 6));
            var hf = new FormattedText(hi, CultureInfo.InvariantCulture, FlowDirection.LeftToRight, new Typeface(FontFamily.Default), 20, Ui.Secondary);
            ctx.DrawText(hf, new Point(gx + 374, y - hf.Height / 2));
        }
    }

    protected override void OnPointerPressed(PointerPressedEventArgs e)
    {
        base.OnPointerPressed(e);
        if (ForExport) return;
        var r = MapRect();
        var pos = e.GetPosition(this);
        if (!r.Contains(pos)) return;
        var props = e.GetCurrentPoint(this).Properties;
        if (props.IsRightButtonPressed)
        {
            // ближайшая точка в радиусе 16 px
            var best = -1; var bestD = 16.0 * 16;
            for (var i = 0; i < Points.Count; i++)
            {
                var dx = r.X + Points[i].X * r.Width - pos.X; var dy = r.Y + Points[i].Y * r.Height - pos.Y;
                var d = dx * dx + dy * dy;
                if (d < bestD) { bestD = d; best = i; }
            }
            if (best >= 0) DeleteRequested?.Invoke(best);
            e.Handled = true;
        }
        else if (props.IsLeftButtonPressed)
        {
            PointTapped?.Invoke(Math.Clamp((pos.X - r.X) / r.Width, 0, 1), Math.Clamp((pos.Y - r.Y) / r.Height, 0, 1));
            e.Handled = true;
        }
    }
}

public sealed class HeatmapTool : ToolView
{
    static string Dir => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "SysAdminTool");
    static string PlanPath => Path.Combine(Dir, "heatmap-plan.png");
    const string PointsKey = "heatmap.points";

    readonly List<HeatPoint> _points;
    readonly HeatCanvas _canvas = new();
    readonly StatCard _now = new("Сейчас", "—", MaterialIconKind.Wifi);
    readonly StatCard _net = new("Сеть", "—", MaterialIconKind.AccessPointNetwork);
    readonly StatCard _count = new("Точек", "0", MaterialIconKind.MapMarkerMultiple);
    readonly StatCard _range = new("Мин / средн / макс", "—", MaterialIconKind.ChartBar);
    readonly StatCard _weak = new("Слабый сигнал (< −70)", "—", MaterialIconKind.AlertOutline);
    readonly TextBlock _status = Ui.Caption("");
    readonly Border _legendBar = new() { Width = 220, Height = 8, CornerRadius = new CornerRadius(4), VerticalAlignment = VerticalAlignment.Center };
    readonly TextBlock _legendLo = Ui.Caption(""), _legendHi = Ui.Caption("");
    readonly Button _gridBtn, _undoBtn, _clearBtn, _pngBtn;
    HeatMetric _metric = HeatMetric.Rssi;
    CancellationTokenSource? _live;

    public HeatmapTool()
    {
        _points = Prefs.List<HeatPoint>(PointsKey);
        try { if (File.Exists(PlanPath)) _canvas.Plan = new Bitmap(PlanPath); } catch { }
        _canvas.PointTapped = Measure;
        _canvas.DeleteRequested = AskDelete;

        var metric = new Ui.Segmented(["Сигнал", "Задержка"], 0, i => { _metric = (HeatMetric)i; Redraw(); });
        _gridBtn = Ui.Button("Сетка", ClearPlan, MaterialIconKind.Grid);
        ToolTip.SetTip(_gridBtn, "Убрать план и вернуть сетку");
        _undoBtn = Ui.Button("", Undo, MaterialIconKind.Undo);
        ToolTip.SetTip(_undoBtn, "Удалить последнюю точку");
        _clearBtn = Ui.Button("", AskClear, MaterialIconKind.Delete);
        ToolTip.SetTip(_clearBtn, "Удалить все точки");
        _pngBtn = Ui.Button("Сохранить PNG…", SavePng, MaterialIconKind.ContentSave);

        var bar = Ui.Row(8, Ui.H(8, Ui.Button("Загрузить план…", LoadPlan, MaterialIconKind.Image), _gridBtn, metric),
            _undoBtn, _clearBtn, _pngBtn);
        var stats = Ui.Columns(10, _now, _net, _count, _range, _weak);
        var legend = Ui.H(8, _legendLo, _legendBar, _legendHi);
        var bottom = Ui.Row(12, _status, legend);
        _status.VerticalAlignment = VerticalAlignment.Center;

        var top = Ui.V(12, bar, stats);
        top.Margin = new Thickness(0, 0, 0, 12);
        bottom.Margin = new Thickness(0, 10, 0, 0);
        DockPanel.SetDock(top, Dock.Top);
        DockPanel.SetDock(bottom, Dock.Bottom);
        Content = new DockPanel { Children = { top, bottom, _canvas } };
        Redraw();
    }

    public override void Shown() => LiveLoop();

    async void LiveLoop()
    {
        if (_live != null) return;
        var cts = _live = new CancellationTokenSource();
        try
        {
            while (!cts.IsCancellationRequested)
            {
                var link = await Task.Run(WlanApi.ReadLink);
                if (link == null)
                {
                    _now.Set(OperatingSystem.IsWindows() ? "нет связи" : "только Windows", Ui.Secondary);
                    _net.Set("—");
                }
                else
                {
                    _now.Set($"{link.Rssi} dBm", RssiBrush(link.Rssi));
                    _net.Set((string.IsNullOrEmpty(link.Ssid) ? "скрыто" : link.Ssid) + (link.Channel > 0 ? $" · к. {link.Channel}" : ""));
                }
                await Task.Delay(1000, cts.Token);
                if (!IsVisible || Parent == null) break;
            }
        }
        catch (OperationCanceledException) { }
        if (_live == cts) _live = null;
    }

    static IBrush RssiBrush(int rssi) => rssi >= -60 ? Ui.Green : rssi >= -70 ? Ui.Yellow : rssi >= -80 ? Ui.Orange : Ui.Red;

    void Redraw()
    {
        _canvas.Points = _points;
        _canvas.Metric = _metric;
        _canvas.Overlay = Heat.Render(_points, _metric, _canvas.Aspect);
        _canvas.InvalidateVisual();
        _count.Set(_points.Count.ToString());
        var vals = _points.Select(p => Heat.Value(_metric, p)).Where(v => v != null).Select(v => v!.Value).ToList();
        _range.Set(vals.Count == 0 ? "—"
            : $"{Heat.Label(_metric, vals.Min())} / {Heat.Label(_metric, vals.Average())} / {Heat.Label(_metric, vals.Max())} {Heat.Unit(_metric)}");
        var weak = _points.Count(p => p.Rssi < -70);
        _weak.Set(_points.Count == 0 ? "—" : weak.ToString(), _points.Count == 0 ? null : weak > 0 ? Ui.Orange : Ui.Green);
        var (lo, hi) = Heat.Legend(_metric);
        _legendLo.Text = lo; _legendHi.Text = hi;
        var grad = new LinearGradientBrush { StartPoint = new RelativePoint(0, 0, RelativeUnit.Relative), EndPoint = new RelativePoint(1, 0, RelativeUnit.Relative) };
        for (var k = 0; k <= 10; k++) grad.GradientStops.Add(new GradientStop(Heat.Color(k / 10.0), k / 10.0));
        _legendBar.Background = grad;
        _gridBtn.IsVisible = _canvas.Plan != null;
        _undoBtn.IsEnabled = _clearBtn.IsEnabled = _pngBtn.IsEnabled = _points.Count > 0;
        if (string.IsNullOrEmpty(_status.Text) || _points.Count == 0) _status.Text = _points.Count == 0
            ? "Щёлкните по плану там, где стоите: замер займёт 2–3 секунды. Правый щелчок по точке — удалить."
            : "Щёлкните по плану, чтобы добавить точку. Правый щелчок по точке — удалить.";
    }

    void Changed()
    {
        Prefs.SetList(PointsKey, _points);
        Redraw();
    }

    /// <summary>Замер в точке: 5 отсчётов сигнала за 2 секунды и 4 ping до шлюза параллельно.</summary>
    async void Measure(double x, double y)
    {
        if (_canvas.Measuring != null) return;
        var first = await Task.Run(WlanApi.ReadLink);
        if (first == null)
        {
            _status.Text = OperatingSystem.IsWindows() ? "Нет подключения к Wi-Fi: замер невозможен" : "Замеры Wi-Fi работают в Windows";
            return;
        }
        _canvas.Measuring = (x, y);
        _canvas.InvalidateVisual();
        _status.Text = "Замер…";
        var ping = PingGateway();
        var samples = new List<int>();
        WlanApi.Link? last = first;
        for (var k = 0; k < 5; k++)
        {
            var l = k == 0 ? first : await Task.Run(WlanApi.ReadLink);
            if (l != null) { samples.Add(l.Rssi); last = l; }
            if (k < 4) await Task.Delay(450);
        }
        var (ms, loss) = await ping;
        _canvas.Measuring = null;
        if (samples.Count == 0) { _status.Text = "Связь пропала во время замера"; Redraw(); return; }
        var avg = (int)Math.Round(samples.Average());
        _points.Add(new HeatPoint
        {
            X = x, Y = y, Rssi = avg, PingMs = ms, Loss = loss,
            Ssid = string.IsNullOrEmpty(last?.Ssid) ? null : last.Ssid,
            Bssid = string.IsNullOrEmpty(last?.Bssid) ? null : last.Bssid,
            Channel = last?.Channel ?? 0,
        });
        _status.Text = $"Точка {_points.Count}: {avg} dBm" + (ms is { } m ? $", ping {m.ToString("0.0", CultureInfo.InvariantCulture)} мс" : "");
        Changed();
    }

    static async Task<(double?, double?)> PingGateway()
    {
        var gw = NetInfo.Gateway();
        if (gw == null || !IPAddress.TryParse(gw, out var addr)) return (null, null);
        var res = new List<double?>();
        for (var i = 0; i < 4; i++)
        {
            res.Add((await Icmp.SendAsync(addr, 1000)).Ms);
            await Task.Delay(150);
        }
        var ok = res.Where(r => r != null).Select(r => r!.Value).ToList();
        return (ok.Count == 0 ? null : ok.Average(), 100.0 * (res.Count - ok.Count) / res.Count);
    }

    void Undo()
    {
        if (_points.Count == 0) return;
        _points.RemoveAt(_points.Count - 1);
        _status.Text = "";
        Changed();
    }

    void AskDelete(int i)
    {
        var p = _points[i];
        var menu = new ContextMenu();
        var del = new MenuItem { Header = $"Удалить точку {i + 1} ({p.Rssi} dBm)" };
        del.Click += (_, _) => { if (i < _points.Count) { _points.RemoveAt(i); _status.Text = ""; Changed(); } };
        menu.Items.Add(del);
        menu.Open(_canvas);
    }

    async void AskClear()
    {
        if (_points.Count == 0) return;
        if (!await Confirm("Удалить все точки?", $"Будет удалено точек: {_points.Count}.", "Удалить")) return;
        _points.Clear();
        _status.Text = "";
        Changed();
    }

    async Task<bool> Confirm(string title, string text, string ok)
    {
        var owner = TopLevel.GetTopLevel(this) as Window;
        if (owner == null) return true;
        var result = false;
        var dlg = new Window
        {
            Title = title, Width = 420, SizeToContent = SizeToContent.Height, CanResize = false,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, Background = owner.Background,
        };
        var yes = Ui.Button(ok, () => { result = true; dlg.Close(); }, accent: true);
        var no = Ui.Button("Отмена", () => dlg.Close());
        var buttons = Ui.H(8, no, yes);
        buttons.HorizontalAlignment = HorizontalAlignment.Right;
        dlg.Content = new Border { Padding = new Thickness(20), Child = Ui.V(16, Ui.Headline(title), Ui.Text(text, 13, null, wrap: true), buttons) };
        await dlg.ShowDialog(owner);
        return result;
    }

    async void LoadPlan()
    {
        var top = TopLevel.GetTopLevel(this);
        if (top == null) return;
        var files = await top.StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions
        {
            Title = "План помещения", AllowMultiple = false,
            FileTypeFilter = [new FilePickerFileType("Изображения") { Patterns = ["*.png", "*.jpg", "*.jpeg", "*.bmp", "*.gif", "*.webp"] }],
        });
        if (files.Count == 0) return;
        Bitmap bmp;
        try
        {
            await using var st = await files[0].OpenReadAsync();
            bmp = new Bitmap(st);
            // большие картинки уменьшаем до 2048 px по большей стороне
            var s = bmp.PixelSize;
            if (Math.Max(s.Width, s.Height) > 2048)
            {
                var k = 2048.0 / Math.Max(s.Width, s.Height);
                bmp = bmp.CreateScaledBitmap(new PixelSize((int)(s.Width * k), (int)(s.Height * k)), BitmapInterpolationMode.HighQuality);
            }
        }
        catch (Exception e) { Toast($"Не удалось открыть картинку: {e.Message}"); return; }
        if (_points.Count > 0 && await Confirm("Удалить точки замеров?",
                "Точки привязаны к старому плану и на новом окажутся не на своих местах.", "Удалить точки"))
            _points.Clear();
        try { Directory.CreateDirectory(Dir); bmp.Save(PlanPath); } catch { }
        _canvas.Plan = bmp;
        Changed();
    }

    void ClearPlan()
    {
        try { File.Delete(PlanPath); } catch { }
        _canvas.Plan = null;
        Redraw();
    }

    /// <summary>Картинка карты для отчёта: план, тепловой слой, точки и шкала.</summary>
    byte[]? RenderPng(int w)
    {
        try
        {
            var export = new HeatCanvas { Plan = _canvas.Plan, Points = _points, Metric = _metric, ForExport = true };
            var h = (int)(w / export.Aspect) + 60;
            export.Overlay = Heat.Render(_points, _metric, export.Aspect);
            export.Measure(new Size(w, h));
            export.Arrange(new Rect(0, 0, w, h));
            using var rtb = new RenderTargetBitmap(new PixelSize(w, h));
            rtb.Render(export);
            using var ms = new MemoryStream();
            rtb.Save(ms);
            return ms.ToArray();
        }
        catch { return null; }
    }

    async void SavePng()
    {
        var top = TopLevel.GetTopLevel(this);
        if (top == null || _points.Count == 0) return;
        var file = await top.StorageProvider.SaveFilePickerAsync(new FilePickerSaveOptions
        {
            Title = "Сохранить тепловую карту", SuggestedFileName = ReportExport.FileName("Тепловая карта Wi-Fi", "png"),
            DefaultExtension = "png", FileTypeChoices = [new FilePickerFileType("PNG") { Patterns = ["*.png"] }],
        });
        if (file == null) return;
        try
        {
            var export = new HeatCanvas { Plan = _canvas.Plan, Points = _points, Metric = _metric, ForExport = true };
            const int w = 1600;
            var h = (int)(w / export.Aspect) + 60;
            export.Overlay = Heat.Render(_points, _metric, export.Aspect);
            export.Measure(new Size(w, h));
            export.Arrange(new Rect(0, 0, w, h));
            using var rtb = new RenderTargetBitmap(new PixelSize(w, h));
            rtb.Render(export);
            await using var st = await file.OpenWriteAsync();
            st.SetLength(0);
            rtb.Save(st);
            Toast($"Сохранено: {file.Name}");
        }
        catch (Exception e) { Toast($"Не удалось сохранить: {e.Message}"); }
    }

    public override RichReport? Rich()
    {
        if (_points.Count == 0) return null;
        var inv = CultureInfo.InvariantCulture;
        var r = new RichReport($"Точек замера: {_points.Count}");
        var rs = _points.Select(p => p.Rssi).ToList();
        var weak = rs.Count(v => v < -70);
        var pings = _points.Where(p => p.PingMs != null).Select(p => p.PingMs!.Value).Order().ToList();
        var avg = (int)Math.Round(rs.Average());
        r.Metrics(new RMetric("Лучший сигнал", $"{rs.Max()} dBm", R.Signal(rs.Max())), new RMetric("Средний", $"{avg} dBm", R.Signal(avg)),
            new RMetric("Худший", $"{rs.Min()} dBm", R.Signal(rs.Min())), new RMetric("Слабых точек", $"{weak}", weak > 0 ? RTone.Warn : RTone.Good, "сигнал < −70 dBm"),
            new RMetric("Ping медиана", pings.Count == 0 ? "—" : R.Ms(pings[pings.Count / 2])));
        if (RenderPng(1000) is { } png) r.Image(png, "Карта покрытия по замерам.");
        r.Chart(new RChart("Сигнал по точкам", "dBm", [new RSeries("", rs.Select(v => (double?)v).ToList(), RTone.Good)])
            { XLabels = Enumerable.Range(1, rs.Count).Select(i => $"{i}").ToList(), Bars = rs.Count <= 40, Zero = false });
        if (weak > 0) r.Note(RTone.Warn, $"В {weak} точк{(weak == 1 ? "е" : "ах")} сигнал слабее −70 dBm: там возможны обрывы видео и звонков. Поможет перенос роутера ближе к центру или mesh-точка.");
        r.Table(["№", ">Сигнал", ">Ping", ">Потери", ">Канал", "BSSID", "Время"], _points.Select((p, k) => new[]
        {
            R.C($"{k + 1}"), R.C($"{p.Rssi} dBm", R.Signal(p.Rssi)), R.C(p.PingMs is { } m ? m.ToString("0.0", inv) + " мс" : "—"),
            R.C(p.Loss is { } l ? $"{Math.Round(l)} %" : "—", (p.Loss ?? 0) > 0 ? RTone.Warn : RTone.Plain), R.C($"{p.Channel}"),
            R.C(p.Bssid ?? "—", mono: true), R.C(p.Time.ToString("HH:mm:ss", inv)),
        }));
        return r;
    }
}
