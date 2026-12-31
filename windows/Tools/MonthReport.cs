using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using SysAdminTool.Core;

namespace SysAdminTool.Tools;

/// <summary>Период отчёта: последние 30 дней, текущий или прошлый месяц. Время местное.</summary>
public sealed record ReportPeriod(string Title, DateTime Start, DateTime End)
{
    public static List<ReportPeriod> All(DateTime now)
    {
        var month = new DateTime(now.Year, now.Month, 1);
        return [new("Последние 30 дней", now.Date.AddDays(-29), now), new(Name(month), month, now), new(Name(month.AddMonths(-1)), month.AddMonths(-1), month)];
    }

    static string Name(DateTime d)
    {
        var s = d.ToString("MMMM yyyy", System.Globalization.CultureInfo.GetCultureInfo("ru-RU"));
        return char.ToUpper(s[0]) + s[1..];
    }

    public string Dates => $"{Start:dd'.'MM'.'yyyy} – {End.AddSeconds(-1):dd'.'MM'.'yyyy}";

    /// <summary>Начала календарных дней периода.</summary>
    public List<DateTime> Days()
    {
        var r = new List<DateTime>();
        for (var d = Start.Date; d < End && r.Count < 40; d = d.AddDays(1)) r.Add(d);
        return r;
    }
}

// Отчёт о доступности узлов за месяц: для руководителя или заказчика.
// Доступность — доля удачных проверок, падения и простой — по журналу.
public sealed partial class MonitorTool
{
    public sealed class NodeMonth(Target t, int days)
    {
        public readonly Target Target = t;
        public readonly MonitorHistory.Bucket Sum = new();
        public readonly List<MonitorHistory.Bucket> Days = Enumerable.Range(0, days).Select(_ => new MonitorHistory.Bucket()).ToList();
        public int Falls;
        public double Down, Longest;
        /// <summary>Какую долю периода узел проверяли.</summary>
        public double Watched;
    }

    /// <summary>Часть падения внутри периода, секунды.</summary>
    public static double Overlap(Outage o, ReportPeriod p, DateTime now)
    {
        var end = o.End ?? now;
        return Math.Max(0, ((end < p.End ? end : p.End) - (o.Start > p.Start ? o.Start : p.Start)).TotalSeconds);
    }

    static long Unix(DateTime d) => new DateTimeOffset(d).ToUnixTimeSeconds();

    public List<NodeMonth> Months(ReportPeriod p, DateTime now)
    {
        var days = p.Days().Select(Unix).ToList();
        return (HasGroups ? Sections().SelectMany(g => g.Items) : _targets).Select(t =>
        {
            var n = new NodeMonth(t, days.Count);
            var list = MonitorHistory.Range(t.Id, Unix(p.Start), Unix(p.End));
            var i = 0;
            foreach (var b in list)
            {
                n.Sum.Add(b);
                while (i + 1 < days.Count && days[i + 1] <= b.Start) i++;
                if (days.Count > 0) n.Days[i].Add(b);
            }
            n.Watched = Math.Min(1, list.Count * (double)MonitorHistory.SlotSeconds / Math.Max(1, ((p.End < now ? p.End : now) - p.Start).TotalSeconds));
            foreach (var o in _outages.Where(o => o.TargetId == t.Id && o.Start < p.End && (o.End ?? now) > p.Start))
            {
                var d = Overlap(o, p, now);
                n.Falls++; n.Down += d; n.Longest = Math.Max(n.Longest, d);
            }
            return n;
        }).ToList();
    }

    /// <summary>Средняя доступность: у каждого узла равный вес, сколько бы раз его ни проверяли.</summary>
    static double? Average(IEnumerable<double?> shares) { var s = shares.OfType<double>().ToList(); return s.Count == 0 ? null : s.Average(); }

    /// <summary>Часть сводки о мониторинге; null — узлов нет.</summary>
    public string? DigestText(DateTime start, DateTime now)
    {
        if (_targets.Count == 0) return null;
        var all = Months(new ReportPeriod("", start, now), now);
        var seen = all.Where(n => n.Sum.Total > 0).ToList();
        var s = $"Мониторинг: узлов {_targets.Count}" + (Running ? "" : ", сейчас остановлен");
        if (Average(seen.Select(n => n.Sum.Share)) is { } a) s += $", доступность {MonitorHistory.Percent(a)}";
        var bad = all.Where(n => n.Falls > 0).OrderByDescending(n => n.Down).ToList();
        if (bad.Count > 0) s += $"\n🔴 Падений: {bad.Sum(n => n.Falls)}" + Digest.List(bad.Select(n => $"{n.Target.FullLabel}: {n.Falls}, простой {Fmt.Duration(TimeSpan.FromSeconds(n.Down))}").ToList());
        else if (seen.Count > 0) s += "\n✅ Падений не было";
        var down = _targets.Where(t => _status.GetValueOrDefault(t.Id)?.Up == false).Select(t => t.FullLabel).ToList();
        return Running && down.Count > 0 ? s + "\nСейчас недоступны:" + Digest.List(down) : s;
    }

    static RTone ShareTone(double? s) => s is not { } x ? RTone.Muted : x >= 0.999 ? RTone.Good : x >= 0.95 ? RTone.Warn : RTone.Bad;
    static string Span(double sec) => sec > 0 ? Fmt.Duration(TimeSpan.FromSeconds(sec)) : "—";

    public RichReport? MonthReport(ReportPeriod p, DateTime now)
    {
        var all = Months(p, now);
        var list = all.Where(n => n.Sum.Total > 0).ToList();
        if (list.Count == 0) return null;
        var r = new RichReport($"{p.Title}, {p.Dates}");
        var avg = Average(list.Select(n => n.Sum.Share));
        int falls = list.Sum(n => n.Falls); var down = list.Sum(n => n.Down);
        r.Metrics(new RMetric("Средняя доступность", MonitorHistory.Percent(avg), ShareTone(avg)),
            new RMetric("Узлов", $"{list.Count}", Note: $"без падений: {list.Count(n => n.Falls == 0)}"),
            new RMetric("Падений", $"{falls}", falls > 0 ? RTone.Warn : RTone.Good),
            new RMetric("Суммарный простой", Span(down), down > 0 ? RTone.Warn : RTone.Good, "по всем узлам"));
        var notes = new List<(RTone, string)>();
        if (falls == 0) notes.Add((RTone.Good, "За период не было ни одного падения."));
        if (list.Where(n => n.Down > 0).MaxBy(n => n.Down) is { } w) notes.Add((RTone.Bad, $"Дольше всех не работал {w.Target.FullLabel}: {Span(w.Down)}, падений: {w.Falls}."));
        var part = list.Count(n => n.Watched < 0.9);
        if (part > 0) notes.Add((RTone.Warn, $"Узлов, которые проверялись меньше 90 % времени: {part}. Для них доступность посчитана только за время проверок."));
        if (all.Count > list.Count) notes.Add((RTone.Muted, $"Без проверок за период, в отчёт не вошли узлы: {all.Count - list.Count}."));
        if (_outages.Count >= MaxOutages && _outages[0].Start > p.Start)
            notes.Add((RTone.Warn, $"Журнал хранит последние {MaxOutages} падений. Падения до {Fmt.DateTimeShort(_outages[0].Start)} в отчёт не вошли."));
        r.Notes(notes);

        var labels = p.Days().Select(d => d.ToString("dd'.'MM")).ToList();
        r.Chart(new RChart("Средняя доступность по дням", "%", [new RSeries("", labels.Select((_, i) => Average(list.Select(n => n.Days[i].Share)) * 100).ToList())]) { XLabels = labels, Zero = false });

        if (HasGroups)
        {
            r.Heading("Группы");
            r.Table(["Группа", ">Узлов", ">Доступность", ">Падений", ">Простой"], list.GroupBy(n => n.Target.Group ?? "Без группы").Select(g =>
            {
                var a = Average(g.Select(n => n.Sum.Share));
                return new[] { R.C(g.Key), R.C($"{g.Count()}"), R.C(MonitorHistory.Percent(a), ShareTone(a)), R.C($"{g.Sum(n => n.Falls)}"), R.C(Span(g.Sum(n => n.Down))) };
            }));
        }
        r.Heading("Узлы");
        r.Table(["Узел", "Комментарий", ">Доступность", ">Падений", ">Простой", ">Самое долгое", ">Средний отклик", ">Проверялся"], list.Select(n => new[]
        {
            R.C(n.Target.Label, mono: true), R.C(n.Target.Comment ?? ""), R.C(MonitorHistory.Percent(n.Sum.Share), ShareTone(n.Sum.Share)), R.C($"{n.Falls}"),
            R.C(Span(n.Down)), R.C(Span(n.Longest)), R.C(Fmt.Ms(n.Sum.Avg)), R.C($"{(n.Watched * 100).F(0)} %", n.Watched < 0.9 ? RTone.Warn : RTone.Plain),
        }));

        var ids = list.Select(n => n.Target.Id).ToHashSet();
        var longest = _outages.Where(o => ids.Contains(o.TargetId) && Overlap(o, p, now) > 0).OrderByDescending(o => Overlap(o, p, now)).ToList();
        if (longest.Count > 0)
        {
            r.Heading("Самые долгие падения", longest.Count > 20 ? $"20 из {longest.Count}" : null);
            r.Table(["Узел", "Комментарий", "Причина", "Начало", "Конец", ">Длительность"], longest.Take(20).Select(o => new[]
            {
                R.C(o.Label, mono: true), R.C(o.Comment ?? ""), R.C(o.Reason), R.C(Fmt.DateTimeShort(o.Start)), R.C(o.EndText, o.End == null ? RTone.Bad : RTone.Plain), R.C(o.DurationText),
            }));
        }
        var worst = list.Where(n => n.Sum.Share < 0.999).OrderBy(n => n.Sum.Share).Take(6).ToList();
        if (worst.Count > 0) r.Heading("Наименее доступные узлы, по дням");
        foreach (var n in worst)
            r.Chart(new RChart(n.Target.FullLabel, "%", [new RSeries("", n.Days.Select(d => d.Share * 100).ToList())]) { XLabels = labels, Zero = false });
        r.Text($"Доступность — доля удачных проверок. Паузы и время, когда мониторинг не работал, не учитываются. Падение записывается после нескольких неудачных проверок подряд (сколько — задано в правилах уведомлений).");
        return r;
    }

    /// <summary>Окно «Отчёт за месяц»: период, итоги и сохранение.</summary>
    public void ShowMonth()
    {
        var w = Dialog("Отчёт о доступности", 860); w.Height = 600;
        var periods = ReportPeriod.All(DateTime.Now);
        var now = DateTime.Now; var p = periods[0];
        StatCard avg = new("Средняя доступность"), count = new("Узлов"), falls = new("Падений"), down = new("Суммарный простой");
        var table = new Table(["Узел", "Доступность", "Падений", "Простой", "Проверялся"], ["*", "100", "80", "120", "90"], "За этот период проверок не было");
        var dates = Ui.Text("", 13, Ui.Secondary); dates.VerticalAlignment = VerticalAlignment.Center;
        var toast = Ui.Text("", 12, Ui.Secondary); toast.VerticalAlignment = VerticalAlignment.Center;
        void Fill()
        {
            var list = Months(p, now).Where(n => n.Sum.Total > 0).ToList();
            var a = Average(list.Select(n => n.Sum.Share));
            avg.Set(MonitorHistory.Percent(a), MonitorHistory.Color(a)); count.Set($"{list.Count}"); falls.Set($"{list.Sum(n => n.Falls)}"); down.Set(Span(list.Sum(n => n.Down)));
            dates.Text = p.Dates; toast.Text = "";
            table.SetRows(list.Select(n => new Table.Row(Table.Cell2(n.Target.Label, n.Target.Comment ?? "", mono: true),
                Table.Cell(MonitorHistory.Percent(n.Sum.Share), MonitorHistory.Color(n.Sum.Share)), Table.Cell($"{n.Falls}"), Table.Cell(Span(n.Down)),
                Table.Cell($"{(n.Watched * 100).F(0)} %", n.Watched < 0.9 ? Ui.Orange : null)) { Tall = true }));
        }
        var pick = Ui.Combo(periods.Select(x => x.Title), 0, i => { p = periods[i]; Fill(); }, 190);
        var top = Ui.V(12, Ui.Row(12, dates, pick), Ui.Columns(8, avg, count, falls, down));
        top.Margin = new Thickness(0, 0, 0, 12);
        DockPanel.SetDock(top, Dock.Top);
        var foot = Ui.Row(8, toast, ReportExport.ExportButton("Доступность за месяц", () => MonthReport(p, now), s => toast.Text = s), Ui.Button("Готово", w.Close, accent: true));
        foot.Margin = new Thickness(0, 12, 0, 0);
        DockPanel.SetDock(foot, Dock.Bottom);
        w.Content = new DockPanel { Margin = new Thickness(18), Children = { top, foot, table } };
        Fill();
        ShowDialog(w);
    }
}
