using System.Globalization;
using System.Text;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Media;

namespace SysAdminTool.Core;

/// <summary>
/// История проверок за 70 дней (отчёту нужен весь прошлый месяц): по каждому узлу суммы за каждые 10 минут. Работает в потоке интерфейса.
/// Файл узла только дописывается; строки одной десятиминутки при чтении складываются, поэтому сбой ничего не портит.
/// Строка: номер_десятиминутки удачно неудачно сумма_мс макс_мс
/// </summary>
public static class MonitorHistory
{
    public const int SlotSeconds = 600;
    const int KeepDays = 70;

    public sealed class Bucket
    {
        public long Start;      // секунды Unix
        public int Seconds = SlotSeconds;
        public int Ok, Fail;
        public double Sum, Max;
        public int Total => Ok + Fail;
        public double? Avg => Ok > 0 ? Sum / Ok : null;
        public double? Share => Total > 0 ? (double)Ok / Total : null;
        public DateTime Time => DateTimeOffset.FromUnixTimeSeconds(Start).LocalDateTime;
        public void Add(Bucket b) { Ok += b.Ok; Fail += b.Fail; Sum += b.Sum; Max = Math.Max(Max, b.Max); }
    }

    static readonly Dictionary<string, List<Bucket>> Data = new();
    static readonly Dictionary<string, (Bucket B, long Since)> Pending = new();
    static string Dir => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "SysAdminTool", "history");
    static string FilePath(string id) => Path.Combine(Dir, string.Concat(id.Where(c => char.IsAsciiLetterOrDigit(c) || c == '-')) + ".txt");
    static long Now => DateTimeOffset.UtcNow.ToUnixTimeSeconds();

    public static void Record(string id, double? ms)
    {
        var now = Now;
        var start = now / SlotSeconds * SlotSeconds;
        Bucket One() => ms is { } v ? new() { Start = start, Ok = 1, Sum = v, Max = v } : new() { Start = start, Fail = 1 };
        var list = Load(id);
        if (list.Count > 0 && list[^1].Start >= start) list[^1].Add(One()); else list.Add(One());
        if (Pending.TryGetValue(id, out var p) && p.B.Start != start) Flush(id);
        if (Pending.TryGetValue(id, out p)) p.B.Add(One()); else Pending[id] = p = (One(), now);
        if (now - p.Since >= 120) Flush(id);
    }

    public static void FlushAll() { foreach (var id in Pending.Keys.ToList()) Flush(id); }

    static void Flush(string id)
    {
        if (!Pending.Remove(id, out var p)) return;
        try { Directory.CreateDirectory(Dir); File.AppendAllText(FilePath(id), Line(p.B)); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    static string Line(Bucket b) => string.Create(CultureInfo.InvariantCulture, $"{b.Start / SlotSeconds} {b.Ok} {b.Fail} {b.Sum:0.0} {b.Max:0.0}\n");

    static List<Bucket> Load(string id)
    {
        if (Data.TryGetValue(id, out var d)) return d;
        var by = new SortedDictionary<long, Bucket>();
        var lines = 0;
        var now = Now / SlotSeconds;
        var inv = CultureInfo.InvariantCulture;
        try
        {
            if (File.Exists(FilePath(id)))
                foreach (var l in File.ReadLines(FilePath(id)))
                {
                    lines++;
                    var f = l.Split(' ');
                    if (f.Length != 5 || !long.TryParse(f[0], out var s) || !int.TryParse(f[1], out var ok) || !int.TryParse(f[2], out var fail)
                        || !double.TryParse(f[3], NumberStyles.Float, inv, out var sum) || !double.TryParse(f[4], NumberStyles.Float, inv, out var max)
                        || s < now - KeepDays * 86400 / SlotSeconds || s > now || ok < 0 || fail < 0 || !double.IsFinite(sum) || !double.IsFinite(max)) continue;
                    var b = new Bucket { Start = s * SlotSeconds, Ok = ok, Fail = fail, Sum = sum, Max = max };
                    if (by.TryGetValue(s, out var old)) old.Add(b); else by[s] = b;
                }
            // Старое и лишние строки убираем, чтобы файл не рос.
            if (lines > by.Count * 3 / 2 + 50)
            {
                var tmp = FilePath(id) + ".tmp";
                File.WriteAllText(tmp, string.Concat(by.Values.Select(Line)));
                File.Move(tmp, FilePath(id), true);
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        return Data[id] = by.Values.ToList();
    }

    public static void Remove(string id)
    {
        Data.Remove(id);
        Pending.Remove(id);
        try { File.Delete(FilePath(id)); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    /// <summary>Сумма за последние секунды.</summary>
    public static Bucket Total(string id, int seconds)
    {
        var r = new Bucket { Start = Now - seconds, Seconds = seconds };
        foreach (var b in Load(id)) if (b.Start > r.Start) r.Add(b);
        return r;
    }

    /// <summary>Десятиминутки с from до to (секунды Unix), по порядку.</summary>
    public static List<Bucket> Range(string id, long from, long to) => Load(id).Where(b => b.Start >= from && b.Start < to && b.Total > 0).ToList();

    /// <summary>Отрезки подряд по seconds, последний включает текущий момент; пустые — без проверок.</summary>
    public static List<Bucket> Series(string id, int seconds, int count)
    {
        var shift = (long)TimeZoneInfo.Local.GetUtcOffset(DateTime.Now).TotalSeconds;
        var begin = ((Now + shift) / seconds + 1) * seconds - shift - (long)seconds * count;
        var r = Enumerable.Range(0, count).Select(i => new Bucket { Start = begin + (long)i * seconds, Seconds = seconds }).ToList();
        foreach (var b in Load(id)) if (b.Start >= begin && (b.Start - begin) / seconds is var i && i < count) r[(int)i].Add(b);
        return r;
    }

    /// <summary>99,996 % не должно выглядеть как 100 %.</summary>
    public static string Percent(double? share) => share is not { } s ? "—" : s >= 1 ? "100%" : $"{(Math.Floor(s * 10000) / 100).F(2)}%";

    public static IBrush Color(double? share) => share is not { } s ? NoData : s >= 0.999 ? Ui.Green : s >= 0.95 ? Ui.Orange : Ui.Red;
    static readonly IBrush NoData = new SolidColorBrush(Avalonia.Media.Color.FromArgb(60, 154, 164, 178));
}

/// <summary>Линия среднего отклика, под ней полоса доступности; при наведении — подробности отрезка.</summary>
public sealed class HistoryChart : Control
{
    List<MonitorHistory.Bucket> _b = [];
    bool _daily;
    int _hover = -1;
    const double Left = 52, BottomH = 40, Top = 8;
    static readonly IPen Grid = new Pen(new SolidColorBrush(Color.FromArgb(40, 255, 255, 255)), 1);
    static readonly IPen Cross = new Pen(new SolidColorBrush(Color.FromArgb(140, 255, 255, 255)), 1);

    public void Set(List<MonitorHistory.Bucket> buckets, bool daily) { _b = buckets; _daily = daily; _hover = -1; InvalidateVisual(); }

    double Step => (Bounds.Width - Left) / Math.Max(1, _b.Count);

    protected override void OnPointerMoved(PointerEventArgs e)
    {
        var x = e.GetPosition(this).X;
        var i = x < Left || _b.Count == 0 ? -1 : Math.Min(_b.Count - 1, (int)((x - Left) / Step));
        if (i != _hover) { _hover = i; InvalidateVisual(); }
    }
    protected override void OnPointerExited(PointerEventArgs e) { _hover = -1; InvalidateVisual(); }

    static FormattedText Text(string s, double size, IBrush color) => new(s, CultureInfo.InvariantCulture, FlowDirection.LeftToRight, new Typeface(FontFamily.Default), size, color);

    public override void Render(DrawingContext ctx)
    {
        var (w, h) = (Bounds.Width, Bounds.Height);
        ctx.FillRectangle(Brushes.Transparent, new Rect(0, 0, w, h)); // чтобы ловить наведение
        if (w < 100 || h < 80 || _b.Count == 0) return;
        var plot = h - Top - BottomH;
        var step = Step;
        var peak = LineChart.NiceCeil(Math.Max(1, _b.Max(b => b.Avg ?? 0)));
        for (var i = 0; i <= 4; i++)
        {
            var y = Top + plot * i / 4;
            ctx.DrawLine(Grid, new Point(Left, y), new Point(w, y));
            var t = Text((peak * (4 - i) / 4).ToString("0.##", CultureInfo.InvariantCulture) + (i == 0 ? " мс" : ""), 10, Ui.Secondary);
            ctx.DrawText(t, new Point(Left - 6 - t.Width, y - t.Height / 2));
        }
        var pen = new Pen(Ui.Accent, 2) { LineJoin = PenLineJoin.Round, LineCap = PenLineCap.Round };
        Point? prev = null;
        for (var i = 0; i < _b.Count; i++)
        {
            ctx.FillRectangle(MonitorHistory.Color(_b[i].Share), new Rect(Left + step * i, Top + plot + 8, Math.Max(1, step - (step > 4 ? 1 : 0)), 8));
            if (_b[i].Avg is not { } a) { prev = null; continue; }
            var p = new Point(Left + step * (i + 0.5), Top + plot * (1 - a / peak));
            if (prev is { } q) ctx.DrawLine(pen, q, p);
            else if (i + 1 == _b.Count || _b[i + 1].Avg == null) ctx.DrawEllipse(Ui.Accent, null, p, 2, 2);
            prev = p;
        }
        for (var k = 0; k <= 4; k++)
        {
            var i = Math.Min(_b.Count - 1, _b.Count * k / 4);
            var t = Text(_b[i].Time.ToString(_daily ? "dd.MM" : "HH:mm", CultureInfo.InvariantCulture), 10, Ui.Secondary);
            var x = k == 4 ? w - t.Width : k == 0 ? Left : Left + step * i - t.Width / 2;
            ctx.DrawText(t, new Point(x, h - 15));
        }
        if (_hover < 0 || _hover >= _b.Count) return;
        var hx = Left + step * (_hover + 0.5);
        ctx.DrawLine(Cross, new Point(hx, Top), new Point(hx, Top + plot + 16));
        var tip = Text(Tip(_b[_hover]), 12, Ui.Primary);
        var tx = hx > w / 2 ? hx - tip.Width - 26 : hx + 12;
        ctx.DrawRectangle(Ui.CardBg, new Pen(Ui.CardBorder, 1), new Rect(tx, 12, tip.Width + 14, tip.Height + 10), 6, 6);
        ctx.DrawText(tip, new Point(tx + 7, 17));
    }

    static string Tip(MonitorHistory.Bucket b)
    {
        var head = $"{b.Time.ToString("dd.MM HH:mm", CultureInfo.InvariantCulture)} – {b.Time.AddSeconds(b.Seconds).ToString("HH:mm", CultureInfo.InvariantCulture)}";
        if (b.Total == 0) return head + "\nпроверок не было";
        return head + $"\nотклик {Fmt.Ms(b.Avg)}" + (b.Ok > 0 ? $", до {Fmt.Ms(b.Max)}" : "") + $"\nдоступность {MonitorHistory.Percent(b.Share)} ({b.Ok} из {b.Total})";
    }
}
