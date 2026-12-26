using System.Globalization;
using System.Text;

namespace SysAdminTool.Core;

// Отчёт инструмента: итоги-карточки, таблицы, графики и выводы.
// Из одного отчёта получаются текст (копирование, TXT), HTML и PDF.

public enum RTone { Plain, Good, Warn, Bad, Accent, Muted }

public sealed record RCell(string Text, RTone Tone = RTone.Plain, bool Mono = false)
{
    public static implicit operator RCell(string s) => new(s);
}

public sealed record RMetric(string Label, string Value, RTone Tone = RTone.Plain, string? Note = null);

public sealed record RSeries(string Name, IReadOnlyList<double?> Values, RTone Tone = RTone.Accent);

public sealed record RChart(string Title, string Unit, IReadOnlyList<RSeries> Series)
{
    /// <summary>Подписи по оси X (по одной на точку); показываются выборочно.</summary>
    public IReadOnlyList<string> XLabels { get; init; } = [];
    /// <summary>Отрезки индексов, выделенные оранжевым (эпизоды).</summary>
    public IReadOnlyList<(int From, int To)> Bands { get; init; } = [];
    /// <summary>Индексы, отмеченные красной линией (потери).</summary>
    public IReadOnlyList<int> Marks { get; init; } = [];
    public bool Bars { get; init; }
    /// <summary>Ось Y от нуля (для неотрицательных величин).</summary>
    public bool Zero { get; init; } = true;
    public string? Caption { get; init; }
}

public abstract record RBlock
{
    public sealed record Heading(string Title, string? Caption) : RBlock;
    public sealed record Metrics(IReadOnlyList<RMetric> Items) : RBlock;
    /// <summary>Колонка с «&gt;» в начале названия выравнивается вправо.</summary>
    public sealed record Table(IReadOnlyList<string> Cols, IReadOnlyList<RCell[]> Rows) : RBlock;
    public sealed record Chart(RChart C) : RBlock;
    public sealed record Notes(IReadOnlyList<(RTone Tone, string Text)> Items) : RBlock;
    public sealed record Text(string Value) : RBlock;
    public sealed record Pre(string Value) : RBlock;
    public sealed record Pairs(IReadOnlyList<(string Key, RCell Value)> Items) : RBlock;
    public sealed record Image(byte[] Png, string? Caption) : RBlock;
}

public sealed class RichReport(string subtitle = "")
{
    public string Subtitle { get; } = subtitle;
    public List<RBlock> Blocks { get; } = [];
    public bool IsEmpty => Blocks.Count == 0;

    public void Heading(string t, string? caption = null) => Blocks.Add(new RBlock.Heading(t, caption));
    public void Metrics(params RMetric[] m) { if (m.Length > 0) Blocks.Add(new RBlock.Metrics(m)); }
    public void Metrics(IEnumerable<RMetric> m) => Metrics(m.ToArray());
    public void Table(string[] cols, IEnumerable<RCell[]> rows)
    {
        var list = rows.ToList();
        if (list.Count > 0) Blocks.Add(new RBlock.Table(cols, list));
    }
    public void Chart(RChart c) { if (c.Series.Any(s => s.Values.Any(v => v != null))) Blocks.Add(new RBlock.Chart(c)); }
    public void Notes(IEnumerable<(RTone, string)> n) { var l = n.ToList(); if (l.Count > 0) Blocks.Add(new RBlock.Notes(l)); }
    public void Note(RTone t, string s) => Notes([(t, s)]);
    public void Text(string? s) { if (!string.IsNullOrWhiteSpace(s)) Blocks.Add(new RBlock.Text(s)); }
    public void Pre(string? s) { if (!string.IsNullOrWhiteSpace(s)) Blocks.Add(new RBlock.Pre(s.Trim())); }
    public void Pairs(IEnumerable<(string, RCell)> p) { var l = p.ToList(); if (l.Count > 0) Blocks.Add(new RBlock.Pairs(l)); }
    public void Image(byte[] png, string? caption = null) => Blocks.Add(new RBlock.Image(png, caption));

    /// <summary>Старый текстовый отчёт: целиком моноширинным блоком.</summary>
    public static RichReport FromText(string? text)
    {
        var r = new RichReport();
        r.Pre(text);
        return r;
    }
}

public static class R
{
    static readonly CultureInfo Inv = CultureInfo.InvariantCulture;
    public static string Num(double v) => Math.Abs(v) >= 100 || v == Math.Round(v) ? v.ToString("0", Inv) : v.ToString("0.0", Inv);
    public static string Ms(double? v) => v is { } x ? x.ToString("0.0", Inv) + " мс" : "—";
    /// <summary>Цвет для процента потерь: до 1 % — норма, до 5 % — заметно, больше — плохо.</summary>
    public static RTone Loss(double v) => v < 1 ? RTone.Good : v < 5 ? RTone.Warn : RTone.Bad;
    /// <summary>Цвет для задержки: до 50 мс — хорошо, до 150 мс — терпимо.</summary>
    public static RTone Latency(double? v) => v is not { } x ? RTone.Muted : x < 50 ? RTone.Good : x < 150 ? RTone.Warn : RTone.Bad;
    public static RTone Signal(int rssi) => rssi >= -60 ? RTone.Good : rssi >= -70 ? RTone.Warn : RTone.Bad;
    public static RCell C(string text, RTone tone = RTone.Plain, bool mono = false) => new(text, tone, mono);
    public static string Css(this RTone t) => t.ToString().ToLowerInvariant();

    public static string Color(RTone t) => t switch
    {
        RTone.Accent => "#2563eb", RTone.Good => "#16a34a", RTone.Warn => "#d97706",
        RTone.Bad => "#dc2626", RTone.Muted => "#94a3b8", _ => "#7c3aed",
    };

    public static double NiceStep(double range)
    {
        if (range <= 0) return 1;
        var raw = range / 4;
        var mag = Math.Pow(10, Math.Floor(Math.Log10(raw)));
        var f = raw / mag;
        return (f <= 1 ? 1 : f <= 2 ? 2 : f <= 2.5 ? 2.5 : f <= 5 ? 5 : 10) * mag;
    }

    /// <summary>Шкала Y: нижняя и верхняя граница, шаг.</summary>
    public static (double Lo, double Hi, double Step)? Scale(RChart c)
    {
        var all = c.Series.SelectMany(s => s.Values).Where(v => v != null).Select(v => v!.Value).ToList();
        if (all.Count == 0) return null;
        double lo = all.Min(), hi = all.Max();
        if (c.Zero && lo >= 0) lo = 0;
        if (c.Bars && hi <= 0) hi = 0;
        if (hi == lo) hi = lo + 1;
        var step = NiceStep(hi - lo);
        return (Math.Floor(lo / step) * step, Math.Ceiling(hi / step) * step, step);
    }

    /// <summary>Какие подписи оси X показывать.</summary>
    public static IEnumerable<int> LabelIndexes(RChart c, int n) =>
        n <= (c.Bars ? 16 : 12) ? Enumerable.Range(0, n) : Enumerable.Range(0, 6).Select(k => (int)Math.Round(k * (n - 1) / 5.0)).Distinct();
}

// ---------------------------------------------------------------- Текст

public static class ReportText
{
    public static string Render(string title, string date, RichReport r)
    {
        var sb = new StringBuilder($"SysAdmin Tool — {title}\n");
        if (r.Subtitle.Length > 0) sb.Append(r.Subtitle).Append('\n');
        sb.Append(date).Append('\n').Append(new string('─', 48)).Append('\n');
        if (r.IsEmpty) return sb.Append("\nНет данных: сначала запустите проверку.\n").ToString();
        foreach (var b in r.Blocks)
        {
            sb.Append('\n');
            switch (b)
            {
                case RBlock.Heading h: sb.Append(h.Title.ToUpperInvariant()).Append('\n'); if (h.Caption != null) sb.Append(h.Caption).Append('\n'); break;
                case RBlock.Metrics m:
                    var w = m.Items.Max(x => x.Label.Length);
                    foreach (var x in m.Items) sb.Append((x.Label + ":").PadRight(w + 2)).Append(x.Value).Append(x.Note != null ? $" ({x.Note})" : "").Append('\n');
                    break;
                case RBlock.Table t: sb.Append(Table(t.Cols, t.Rows)); break;
                case RBlock.Chart ch:
                    sb.Append($"График «{ch.C.Title}»");
                    foreach (var s in ch.C.Series)
                    {
                        var v = s.Values.Where(x => x != null).Select(x => x!.Value).ToList();
                        if (v.Count == 0) continue;
                        sb.Append("\n  ").Append(s.Name.Length > 0 ? s.Name + ": " : "")
                          .Append($"точек: {v.Count}, мин {R.Num(v.Min())}, средн {R.Num(v.Average())}, макс {R.Num(v.Max())}")
                          .Append(ch.C.Unit.Length > 0 ? " " + ch.C.Unit : "");
                    }
                    sb.Append('\n');
                    break;
                case RBlock.Notes n:
                    foreach (var (t, s) in n.Items) sb.Append(Mark(t)).Append(' ').Append(s.Replace("\n", "\n  ")).Append('\n');
                    break;
                case RBlock.Text x: sb.Append(x.Value).Append('\n'); break;
                case RBlock.Pre p: sb.Append(p.Value).Append('\n'); break;
                case RBlock.Pairs p:
                    var pw = p.Items.Max(x => x.Key.Length);
                    foreach (var (k, v) in p.Items) sb.Append((k + ":").PadRight(pw + 2)).Append(v.Text).Append('\n');
                    break;
                case RBlock.Image im: sb.Append($"[Изображение{(im.Caption != null ? ": " + im.Caption : "")}]\n"); break;
            }
        }
        return sb.ToString();
    }

    public static string Mark(RTone t) => t switch { RTone.Good => "✓", RTone.Warn => "!", RTone.Bad => "✗", _ => "•" };

    public static string Table(IReadOnlyList<string> cols, IReadOnlyList<RCell[]> rows)
    {
        var titles = cols.Select(c => c.TrimStart('>')).ToList();
        var right = cols.Select(c => c.StartsWith('>')).ToList();
        var w = titles.Select(t => t.Length).ToList();
        foreach (var r in rows) for (var i = 0; i < r.Length && i < w.Count; i++) w[i] = Math.Max(w[i], Math.Min(r[i].Text.Length, 60));
        string Line(IReadOnlyList<string> cells) => string.Join("  ", cells.Select((s, i) =>
            i < right.Count && right[i] ? s.PadLeft(w[i]) : i == cells.Count - 1 ? s : s.PadRight(w[i]))).TrimEnd() + "\n";
        var sb = new StringBuilder(Line(titles));
        sb.Append(string.Join("  ", w.Select(x => new string('─', x)))).Append('\n');
        foreach (var r in rows) sb.Append(Line(r.Select(c => c.Text.Replace("\n", " ")).ToList()));
        return sb.ToString();
    }
}

// ---------------------------------------------------------------- HTML

public static class ReportHtml
{
    static readonly CultureInfo Inv = CultureInfo.InvariantCulture;
    public static string Esc(string s) => s.Replace("&", "&amp;").Replace("<", "&lt;").Replace(">", "&gt;").Replace("\"", "&quot;");

    public static string Render(string title, string date, string version, RichReport r)
    {
        var b = new StringBuilder();
        if (r.IsEmpty) b.Append("<p class=\"empty\">Нет данных: сначала запустите проверку.</p>");
        var pending = ""; // заголовок держим на одной странице со следующим блоком
        foreach (var block in r.Blocks)
        {
            if (block is RBlock.Heading h)
            {
                b.Append(pending);
                pending = $"<h2>{Esc(h.Title)}</h2>" + (h.Caption != null ? $"<p class=\"cap\">{Esc(h.Caption)}</p>" : "");
                continue;
            }
            var wrap = pending.Length > 0;
            if (wrap) { b.Append("<div class=\"keep\">").Append(pending); pending = ""; }
            switch (block)
            {
                case RBlock.Metrics m:
                    b.Append("<div class=\"tiles\">");
                    foreach (var x in m.Items)
                        b.Append($"<div class=\"tile\"><div class=\"tl\">{Esc(x.Label)}</div><div class=\"tv {x.Tone.Css()}\">{Esc(x.Value)}</div>")
                         .Append(x.Note != null ? $"<div class=\"tn\">{Esc(x.Note)}</div>" : "").Append("</div>");
                    b.Append("</div>");
                    break;
                case RBlock.Table t:
                    var right = t.Cols.Select(c => c.StartsWith('>')).ToList();
                    b.Append("<table><thead><tr>");
                    for (var i = 0; i < t.Cols.Count; i++) b.Append($"<th{(right[i] ? " class=\"r\"" : "")}>{Esc(t.Cols[i].TrimStart('>'))}</th>");
                    b.Append("</tr></thead><tbody>");
                    foreach (var row in t.Rows)
                    {
                        b.Append("<tr>");
                        for (var i = 0; i < row.Length; i++)
                        {
                            var c = row[i];
                            var cls = new List<string>();
                            if (i < right.Count && right[i]) cls.Add("r");
                            if (c.Tone != RTone.Plain) cls.Add(c.Tone.Css());
                            if (c.Mono) cls.Add(c.Text.Length <= 24 ? "m nb" : "m"); // короткий адрес не переносим
                            if (c.Text.Split((char[]?)null).All(x => x.Length <= 12)) cls.Add("w"); // обычные слова не рвём
                            var text = Esc(c.Text).Replace("\n", "<br>");
                            var pill = c.Tone is RTone.Good or RTone.Warn or RTone.Bad;
                            b.Append($"<td{(cls.Count > 0 ? $" class=\"{string.Join(' ', cls)}\"" : "")}>{(pill ? $"<span class=\"pill\">{text}</span>" : text)}</td>");
                        }
                        b.Append("</tr>");
                    }
                    b.Append("</tbody></table>");
                    break;
                case RBlock.Chart ch: b.Append(Chart(ch.C)); break;
                case RBlock.Notes n:
                    b.Append("<div class=\"notes\">");
                    foreach (var (t, s) in n.Items) b.Append($"<div class=\"note {t.Css()}\"><span class=\"ic\">{Icon(t)}</span><span>{NoteText(s)}</span></div>");
                    b.Append("</div>");
                    break;
                case RBlock.Text x: b.Append($"<p>{Esc(x.Value).Replace("\n", "<br>")}</p>"); break;
                case RBlock.Pre p: b.Append($"<pre>{Esc(p.Value)}</pre>"); break;
                case RBlock.Pairs p:
                    b.Append("<dl>");
                    foreach (var (k, v) in p.Items) b.Append($"<dt>{Esc(k)}</dt><dd class=\"{v.Tone.Css()}{(v.Mono ? " m" : "")}\">{Esc(v.Text)}</dd>");
                    b.Append("</dl>");
                    break;
                case RBlock.Image im:
                    b.Append($"<figure class=\"img\"><img alt=\"\" src=\"data:image/png;base64,{Convert.ToBase64String(im.Png)}\">")
                     .Append(im.Caption != null ? $"<p class=\"cap\">{Esc(im.Caption)}</p>" : "").Append("</figure>");
                    break;
            }
            if (wrap) b.Append("</div>");
        }
        b.Append(pending);
        return "<!DOCTYPE html><html lang=\"ru\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">" +
               $"<title>{Esc(title)} — SysAdmin Tool</title><style>{Css}</style></head><body><main>" +
               $"<header><div class=\"brand\"><span class=\"logo\">⌘</span>SysAdmin Tool</div><h1>{Esc(title)}</h1>" +
               (r.Subtitle.Length > 0 ? $"<div class=\"sub\">{Esc(r.Subtitle)}</div>" : "") +
               $"<div class=\"date\">{Esc(date)}</div></header>{b}<footer>SysAdmin Tool {Esc(version)} · {Esc(date)}</footer></main></body></html>";
    }

    /// <summary>Первая строка — заголовок, остальные — пояснение мелким шрифтом.</summary>
    public static string NoteText(string s)
    {
        var i = s.IndexOf('\n');
        return i < 0 ? Esc(s) : $"<b>{Esc(s[..i])}</b><small>{Esc(s[(i + 1)..]).Replace("\n", "<br>")}</small>";
    }

    public static string Icon(RTone t) => t switch { RTone.Good => "✓", RTone.Warn => "!", RTone.Bad => "✕", _ => "i" };

    static string F(double v) => v.ToString("0.0", Inv);

    public static string Chart(RChart c)
    {
        var n = c.Series.Max(s => s.Values.Count);
        if (n == 0 || R.Scale(c) is not (var lo, var hi, var step)) return "";
        const double W = 720, H = 210, pl = 46, pr = 10, pt = 10, pb = 26;
        double w = W - pl - pr, h = H - pt - pb;
        double X(double i) => c.Bars ? pl + (i + 0.5) * w / n : pl + (n > 1 ? i * w / (n - 1) : w / 2);
        double Y(double v) => pt + h - (v - lo) / (hi - lo) * h;
        var slot = c.Bars ? w / n : n > 1 ? w / (n - 1) : w;
        var s = new StringBuilder($"<svg viewBox=\"0 0 {W} {H}\" role=\"img\">");
        for (var v = lo; v <= hi + step / 2; v += step)
        {
            var yy = Y(v);
            s.Append($"<line x1=\"{F(pl)}\" x2=\"{F(W - pr)}\" y1=\"{F(yy)}\" y2=\"{F(yy)}\" class=\"grid\"/>");
            s.Append($"<text x=\"{F(pl - 6)}\" y=\"{F(yy + 3.5)}\" class=\"ya\">{R.Num(v)}</text>");
        }
        foreach (var (a, z) in c.Bands)
        {
            double x0 = Math.Max(pl, X(a) - slot / 2), x1 = Math.Min(W - pr, X(z) + slot / 2);
            s.Append($"<rect x=\"{F(x0)}\" y=\"{F(pt)}\" width=\"{F(Math.Max(2, x1 - x0))}\" height=\"{F(h)}\" class=\"band\"/>");
        }
        foreach (var m in c.Marks) s.Append($"<line x1=\"{F(X(m))}\" x2=\"{F(X(m))}\" y1=\"{F(pt)}\" y2=\"{F(pt + h)}\" class=\"mark\"/>");
        var k = c.Series.Count;
        for (var si = 0; si < k; si++)
        {
            var sr = c.Series[si];
            var col = R.Color(sr.Tone);
            string Tip(int i, double v) => $"<title>{Esc(i < c.XLabels.Count ? c.XLabels[i] : (i + 1).ToString())}: {R.Num(v)} {Esc(c.Unit)}</title>";
            if (c.Bars)
            {
                var bw = slot * 0.72 / k;
                for (var i = 0; i < sr.Values.Count; i++)
                {
                    if (sr.Values[i] is not { } v) continue;
                    var x0 = X(i) - slot * 0.36 + si * bw;
                    double bse = Y(Math.Max(lo, Math.Min(0, hi))), top = Y(v);
                    s.Append($"<rect x=\"{F(x0)}\" y=\"{F(Math.Min(bse, top))}\" width=\"{F(Math.Max(1, bw - 1))}\" height=\"{F(Math.Max(1, Math.Abs(bse - top)))}\" rx=\"2\" fill=\"{col}\">{Tip(i, v)}</rect>");
                }
            }
            else
            {
                var seg = new List<string>();
                void Flush()
                {
                    if (seg.Count > 1) s.Append($"<polyline points=\"{string.Join(' ', seg)}\" fill=\"none\" stroke=\"{col}\" stroke-width=\"1.8\" stroke-linejoin=\"round\"/>");
                    else if (seg.Count == 1) { var p = seg[0].Split(','); s.Append($"<circle cx=\"{p[0]}\" cy=\"{p[1]}\" r=\"2.5\" fill=\"{col}\"/>"); }
                    seg.Clear();
                }
                for (var i = 0; i < sr.Values.Count; i++)
                    if (sr.Values[i] is { } v) seg.Add($"{F(X(i))},{F(Y(v))}"); else Flush();
                Flush();
                if (n <= 40)
                    for (var i = 0; i < sr.Values.Count; i++)
                        if (sr.Values[i] is { } v) s.Append($"<circle cx=\"{F(X(i))}\" cy=\"{F(Y(v))}\" r=\"2.6\" fill=\"{col}\">{Tip(i, v)}</circle>");
            }
        }
        if (c.XLabels.Count > 0)
            foreach (var i in R.LabelIndexes(c, n))
            {
                if (i >= c.XLabels.Count) continue;
                var anchor = c.Bars ? "middle" : i == 0 ? "start" : i == n - 1 ? "end" : "middle";
                s.Append($"<text x=\"{F(X(i))}\" y=\"{F(H - 8)}\" class=\"xa\" text-anchor=\"{anchor}\">{Esc(c.XLabels[i])}</text>");
            }
        s.Append("</svg>");
        var legend = "";
        if (c.Series.Count > 1 || c.Series[0].Name.Length > 0)
        {
            legend = "<div class=\"legend\">" + string.Concat(c.Series.Select(x => $"<span><i style=\"background:{R.Color(x.Tone)}\"></i>{Esc(x.Name)}</span>"));
            if (c.Bands.Count > 0) legend += "<span><i class=\"lb\"></i>эпизоды помех</span>";
            if (c.Marks.Count > 0) legend += "<span><i class=\"lm\"></i>потери</span>";
            legend += "</div>";
        }
        return $"<figure class=\"chart\"><figcaption>{Esc(c.Title)}{(c.Unit.Length > 0 ? $"<span>, {Esc(c.Unit)}</span>" : "")}</figcaption>{legend}{s}" +
               (c.Caption != null ? $"<p class=\"cap\">{Esc(c.Caption)}</p>" : "") + "</figure>";
    }

    const string Css = @"
:root{--fg:#0f172a;--mut:#64748b;--line:#e2e8f0;--bg:#f8fafc;--card:#fff;--soft:#f1f5f9;--acc:#2563eb}
@media screen and (prefers-color-scheme:dark){:root{--fg:#e2e8f0;--mut:#94a3b8;--line:#334155;--bg:#0b1220;--card:#111a2e;--soft:#16213a}}
*{box-sizing:border-box}html{-webkit-print-color-adjust:exact;print-color-adjust:exact}
body{margin:0;background:var(--bg);color:var(--fg);font:13px/1.45 -apple-system,BlinkMacSystemFont,""Segoe UI"",Roboto,""Helvetica Neue"",Arial,sans-serif}
main{max-width:880px;margin:0 auto;padding:28px 28px 20px}
header{background:linear-gradient(135deg,#1d4ed8,#2563eb 55%,#0ea5e9);color:#fff;border-radius:14px;padding:18px 22px 16px;margin-bottom:18px}
.brand{font-size:11px;letter-spacing:.08em;text-transform:uppercase;opacity:.85;display:flex;align-items:center;gap:7px}
.logo{display:inline-grid;place-items:center;width:18px;height:18px;border-radius:5px;background:rgba(255,255,255,.22);font-size:11px}
h1{margin:6px 0 2px;font-size:24px;line-height:1.2}.sub{font-size:14px;opacity:.95;word-break:break-word}.date{font-size:12px;opacity:.8;margin-top:6px}
h2{font-size:15px;margin:22px 0 8px;padding-bottom:5px;border-bottom:2px solid var(--line)}
.cap{color:var(--mut);font-size:12px;margin:-2px 0 8px}
.tiles{display:grid;grid-template-columns:repeat(auto-fill,minmax(150px,1fr));gap:8px;margin:10px 0}
.tile{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:9px 12px;break-inside:avoid}
.tl{font-size:10.5px;text-transform:uppercase;letter-spacing:.04em;color:var(--mut)}
.tv{font-size:18px;font-weight:650;margin-top:2px;word-break:break-word}.tn{font-size:11px;color:var(--mut)}
.good{color:#16a34a}.warn{color:#d97706}.bad{color:#dc2626}.accent{color:var(--acc)}.muted{color:var(--mut)}
table{width:100%;border-collapse:separate;border-spacing:0;background:var(--card);border:1px solid var(--line);border-radius:10px;overflow:hidden;margin:8px 0 12px;font-size:12px}
thead{display:table-header-group}th{background:var(--soft);text-align:left;font-weight:600;color:var(--mut);font-size:11px;text-transform:uppercase;letter-spacing:.03em;padding:7px 9px;border-bottom:1px solid var(--line)}
td{padding:6px 9px;border-bottom:1px solid var(--line);vertical-align:top;word-break:break-word}tr:last-child td{border-bottom:0}
tbody tr:nth-child(even) td{background:var(--soft)}tr{break-inside:avoid;page-break-inside:avoid}
.r{text-align:right;font-variant-numeric:tabular-nums;white-space:nowrap}.nb{white-space:nowrap}.w{word-break:normal}.m{font-family:ui-monospace,Menlo,Consolas,monospace;font-size:11.5px}
td.good .pill,td.warn .pill,td.bad .pill{display:inline-block;padding:1px 8px;border-radius:999px;font-weight:600;font-size:11px}
td.good .pill{background:#dcfce7}td.warn .pill{background:#fef3c7}td.bad .pill{background:#fee2e2}
@media screen and (prefers-color-scheme:dark){td.good .pill{background:#14532d}td.warn .pill{background:#713f12}td.bad .pill{background:#7f1d1d}.good,td.good{color:#4ade80}.bad,td.bad{color:#f87171}.warn,td.warn{color:#fbbf24}}
.chart{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:10px 12px 6px;margin:10px 0;break-inside:avoid;page-break-inside:avoid}
figure{margin-left:0;margin-right:0}figcaption{font-weight:600;font-size:12.5px}figcaption span{font-weight:400;color:var(--mut)}
svg{width:100%;height:auto;display:block;margin-top:4px;overflow:visible}
.grid{stroke:var(--line);stroke-width:1}.ya,.xa{fill:var(--mut);font-size:10px}.ya{text-anchor:end}
.band{fill:#f59e0b;opacity:.2}.mark{stroke:#dc2626;stroke-width:1.4;opacity:.75}
.legend{display:flex;flex-wrap:wrap;gap:12px;font-size:11px;color:var(--mut);margin-top:3px}.legend i{display:inline-block;width:10px;height:10px;border-radius:3px;margin-right:5px;vertical-align:-1px}
.legend .lb{background:#f59e0b;opacity:.45}.legend .lm{background:#dc2626;width:3px}
.notes{display:grid;gap:6px;margin:8px 0}
.note{display:flex;gap:9px;align-items:flex-start;background:var(--card);border:1px solid var(--line);border-left:4px solid var(--mut);border-radius:8px;padding:8px 11px;break-inside:avoid}
.note .ic{flex:none;display:inline-grid;place-items:center;width:18px;height:18px;border-radius:50%;color:#fff;background:var(--mut);font-size:11px;font-weight:700}
.note.good{border-left-color:#16a34a;color:inherit}.note.good .ic{background:#16a34a}.note.warn{border-left-color:#d97706;color:inherit}.note.warn .ic{background:#d97706}
.note.bad{border-left-color:#dc2626;color:inherit}.note.bad .ic{background:#dc2626}.note.accent{border-left-color:#2563eb;color:inherit}.note.accent .ic{background:#2563eb}
.note small{display:block;color:var(--mut);font-size:11.5px;margin-top:2px;white-space:pre-wrap}
.img{margin:10px 0;break-inside:avoid}.img img{width:100%;border-radius:10px;border:1px solid var(--line);display:block}
pre{background:var(--soft);border:1px solid var(--line);border-radius:10px;padding:10px 12px;font:11px/1.45 ui-monospace,Menlo,Consolas,monospace;white-space:pre-wrap;word-break:break-all}
dl{display:grid;grid-template-columns:max-content 1fr;gap:5px 16px;background:var(--card);border:1px solid var(--line);border-radius:10px;padding:10px 14px;margin:8px 0}
dt{color:var(--mut)}dd{margin:0;font-weight:500;word-break:break-word}
p{margin:6px 0}.empty{color:var(--mut);font-size:15px;text-align:center;padding:40px 0}
footer{margin-top:22px;padding-top:8px;border-top:1px solid var(--line);color:var(--mut);font-size:11px;text-align:center}
.keep{break-inside:avoid;page-break-inside:avoid}
@page{size:A4;margin:12mm 11mm}
@media print{body{background:#fff}main{max-width:none;padding:0 3px}}
@media (max-width:600px){main{padding:14px}.tiles{grid-template-columns:repeat(2,1fr)}table{font-size:11px}td,th{padding:5px 6px}}
";
}
