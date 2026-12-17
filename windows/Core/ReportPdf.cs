using System.Globalization;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Shapes;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;

namespace SysAdminTool.Core;

/// <summary>
/// PDF формата A4 из отчёта: карточки, таблицы, графики и выводы раскладываются по страницам
/// (таблицы и длинный текст переносятся на следующую страницу), страницы рисуются Avalonia.
/// </summary>
public static class ReportPdf
{
    const double PageW = 794, PageH = 1123, Margin = 40;   // A4 при 96 точках на дюйм
    const double ContentW = PageW - Margin * 2;
    const double FooterH = 26;
    const int Dpi = 150;

    static readonly IBrush Fg = Brush("#0f172a"), Mut = Brush("#64748b"), Line = Brush("#e2e8f0"), Soft = Brush("#f1f5f9"), White = Brushes.White;
    static readonly FontFamily Mono = new("Cascadia Mono, Consolas, Menlo, Courier New, monospace");

    static IBrush Brush(string hex) => new SolidColorBrush(Color.Parse(hex));
    static IBrush ToneBrush(RTone t) => t switch
    {
        RTone.Good => Brush("#16a34a"), RTone.Warn => Brush("#d97706"), RTone.Bad => Brush("#dc2626"),
        RTone.Accent => Brush("#2563eb"), RTone.Muted => Mut, _ => Fg,
    };
    static IBrush PillBrush(RTone t) => t switch { RTone.Good => Brush("#dcfce7"), RTone.Warn => Brush("#fef3c7"), _ => Brush("#fee2e2") };

    public static void Write(Stream s, string title, string date, string version, RichReport r)
    {
        var pages = Paginate(Pieces(title, date, r));
        var images = new List<byte[]>();
        for (var i = 0; i < pages.Count; i++)
            images.Add(RenderPage(pages[i], $"SysAdmin Tool {version} · {date} · стр. {i + 1} из {pages.Count}"));
        ReportExport.WritePdfImages(s, images, (int)(PageW * Dpi / 96), (int)(PageH * Dpi / 96), Dpi);
    }

    // ------------------------------------------------------------ Разбивка на страницы

    /// <summary>Кусок страницы. Split — как разрезать, если не помещается (таблица, текст), иначе null.</summary>
    sealed record Piece(Func<Control> Make, Func<double, (Piece Head, Piece Tail)?>? Split = null, bool KeepWithNext = false);

    static double Height(Control c)
    {
        c.Measure(new Size(ContentW, double.PositiveInfinity));
        return c.DesiredSize.Height;
    }

    static List<List<Control>> Paginate(List<Piece> pieces)
    {
        var pages = new List<List<Control>>();
        var page = new List<Control>();
        var free = PageH - Margin * 2 - FooterH;
        var left = free;
        var queue = new Queue<Piece>(pieces);
        while (queue.Count > 0)
        {
            var p = queue.Dequeue();
            var c = p.Make();
            var h = Height(c);
            // Заголовок раздела не оставляем внизу страницы без следующего блока
            if (p.KeepWithNext && queue.Count > 0)
            {
                var next = queue.Peek();
                var nh = Math.Min(Height(next.Make()), 120);
                if (h + nh > left && page.Count > 0) { pages.Add(page); page = []; left = free; }
            }
            if (h <= left) { page.Add(c); left -= h; continue; }
            if (p.Split != null && p.Split(left) is ({ } head, { } tail))
            {
                page.Add(head.Make());
                pages.Add(page); page = []; left = free;
                var rest = new List<Piece> { tail };
                rest.AddRange(queue);
                queue = new Queue<Piece>(rest);
                continue;
            }
            if (page.Count > 0) { pages.Add(page); page = []; left = free; }
            if (h > left && p.Split != null && p.Split(left) is ({ } h2, { } t2))
            {
                page.Add(h2.Make());
                pages.Add(page); page = []; left = free;
                var rest = new List<Piece> { t2 };
                rest.AddRange(queue);
                queue = new Queue<Piece>(rest);
                continue;
            }
            page.Add(c); left -= h;   // слишком большой блок — обрежется краем страницы
        }
        if (page.Count > 0) pages.Add(page);
        if (pages.Count == 0) pages.Add([]);
        return pages;
    }

    static byte[] RenderPage(List<Control> items, string footer)
    {
        var stack = new StackPanel();
        foreach (var c in items) stack.Children.Add(c);
        var foot = new TextBlock
        {
            Text = footer, FontSize = 9.5, Foreground = Mut, HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Bottom,
        };
        var root = new Border
        {
            Background = White, Padding = new Thickness(Margin), Width = PageW, Height = PageH,
            Child = new Panel { Children = { stack, foot } },
        };
        var size = new Size(PageW, PageH);
        root.Measure(size);
        root.Arrange(new Rect(size));
        var px = new PixelSize((int)(PageW * Dpi / 96), (int)(PageH * Dpi / 96));
        using var rtb = new RenderTargetBitmap(px, new Vector(Dpi, Dpi));
        rtb.Render(root);
        return ReportExport.Rgb(rtb);
    }

    // ------------------------------------------------------------ Блоки

    static TextBlock T(string text, double size = 11, IBrush? fg = null, FontWeight weight = FontWeight.Normal, bool mono = false, bool wrap = true) => new()
    {
        Text = text, FontSize = size, Foreground = fg ?? Fg, FontWeight = weight,
        TextWrapping = wrap ? TextWrapping.Wrap : TextWrapping.NoWrap,
        FontFamily = mono ? Mono : FontFamily.Default,
    };

    static Border Card(Control child, Thickness? pad = null, Thickness? margin = null) => new()
    {
        Background = White, BorderBrush = Line, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(8),
        Padding = pad ?? new Thickness(10, 8), Margin = margin ?? new Thickness(0, 4, 0, 6), Child = child,
    };

    static List<Piece> Pieces(string title, string date, RichReport r)
    {
        var list = new List<Piece> { new(() => Header(title, r.Subtitle, date)) };
        if (r.IsEmpty) list.Add(new(() => T("Нет данных: сначала запустите проверку.", 14, Mut)));
        foreach (var b in r.Blocks)
        {
            switch (b)
            {
                case RBlock.Heading h: list.Add(new(() => Heading(h), KeepWithNext: true)); break;
                case RBlock.Metrics m:
                    // По 4 в ряд; 5 и 6 карточек — по 3, чтобы последний ряд не оставался с одной
                    var per = m.Items.Count <= 4 ? m.Items.Count : m.Items.Count is 5 or 6 or 9 ? 3 : 4;
                    foreach (var chunk in m.Items.Chunk(per)) list.Add(new(() => Tiles(chunk, per)));
                    break;
                case RBlock.Table t: list.Add(TablePiece(t.Cols, t.Rows, false)); break;
                case RBlock.Chart c: list.Add(new(() => ChartBox(c.C))); break;
                case RBlock.Notes n:
                    foreach (var (tone, text) in n.Items) list.Add(new(() => Note(tone, text)));
                    break;
                case RBlock.Text x: list.Add(new(() => new Border { Margin = new Thickness(0, 3), Child = T(x.Value) })); break;
                case RBlock.Pre p: list.Add(PrePiece(p.Value.Replace("\r", "").Split('\n'))); break;
                case RBlock.Pairs p: list.Add(new(() => Pairs(p.Items))); break;
                case RBlock.Image im: list.Add(new(() => ImageBox(im))); break;
            }
        }
        return list;
    }

    static Control Header(string title, string subtitle, string date)
    {
        var st = new StackPanel { Spacing = 2 };
        st.Children.Add(T("SYSADMIN TOOL", 9, Brush("#dbeafe"), FontWeight.SemiBold));
        st.Children.Add(T(title, 21, White, FontWeight.Bold));
        if (subtitle.Length > 0) st.Children.Add(T(subtitle, 12, White));
        st.Children.Add(T(date, 10, Brush("#dbeafe")));
        return new Border
        {
            CornerRadius = new CornerRadius(12), Padding = new Thickness(18, 14), Margin = new Thickness(0, 0, 0, 12), Child = st,
            Background = new LinearGradientBrush
            {
                StartPoint = new RelativePoint(0, 0, RelativeUnit.Relative), EndPoint = new RelativePoint(1, 1, RelativeUnit.Relative),
                GradientStops = { new GradientStop(Color.Parse("#1d4ed8"), 0), new GradientStop(Color.Parse("#2563eb"), 0.55), new GradientStop(Color.Parse("#0ea5e9"), 1) },
            },
        };
    }

    static Control Heading(RBlock.Heading h)
    {
        var st = new StackPanel { Margin = new Thickness(0, 12, 0, 4) };
        st.Children.Add(new Border { BorderBrush = Line, BorderThickness = new Thickness(0, 0, 0, 2), Padding = new Thickness(0, 0, 0, 4), Child = T(h.Title, 13.5, Fg, FontWeight.Bold) });
        if (h.Caption != null) st.Children.Add(new Border { Margin = new Thickness(0, 3, 0, 0), Child = T(h.Caption, 10.5, Mut) });
        return st;
    }

    static Control Tiles(RMetric[] items, int per)
    {
        var g = new Grid { Margin = new Thickness(0, 3) };
        for (var i = 0; i < per; i++) g.ColumnDefinitions.Add(new ColumnDefinition(GridLength.Star));
        for (var i = 0; i < items.Length; i++)
        {
            var x = items[i];
            var st = new StackPanel { Spacing = 1 };
            st.Children.Add(T(x.Label.ToUpperInvariant(), 8.5, Mut));
            st.Children.Add(T(x.Value, 15, ToneBrush(x.Tone), FontWeight.Bold));
            if (x.Note != null) st.Children.Add(T(x.Note, 9, Mut));
            var card = Card(st, margin: new Thickness(i == 0 ? 0 : 4, 0, i == per - 1 ? 0 : 4, 0));
            Grid.SetColumn(card, i);
            g.Children.Add(card);
        }
        return g;
    }

    static Control Note(RTone tone, string text)
    {
        var i = text.IndexOf('\n');
        var st = new StackPanel { Spacing = 2 };
        st.Children.Add(T(i < 0 ? text : text[..i], 11, Fg, i < 0 ? FontWeight.Normal : FontWeight.SemiBold));
        if (i >= 0) st.Children.Add(T(text[(i + 1)..], 10, Mut));
        var icon = new Border
        {
            Width = 16, Height = 16, CornerRadius = new CornerRadius(8), Background = tone == RTone.Plain ? Mut : ToneBrush(tone),
            VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 0, 8, 0),
            Child = T(ReportHtml.Icon(tone), 9.5, White, FontWeight.Bold, wrap: false).Also(t => { t.HorizontalAlignment = HorizontalAlignment.Center; t.VerticalAlignment = VerticalAlignment.Center; }),
        };
        var dock = new DockPanel();
        DockPanel.SetDock(icon, Dock.Left);
        dock.Children.Add(icon);
        dock.Children.Add(st);
        return new Border
        {
            Background = White, BorderBrush = Line, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(6),
            Margin = new Thickness(0, 2, 0, 3), Child = new Border
            {
                BorderBrush = tone == RTone.Plain ? Mut : ToneBrush(tone), BorderThickness = new Thickness(4, 0, 0, 0),
                CornerRadius = new CornerRadius(6, 0, 0, 6), Padding = new Thickness(9, 7), Child = dock,
            },
        };
    }

    static Control Pairs(IReadOnlyList<(string Key, RCell Value)> items)
    {
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*") };
        for (var i = 0; i < items.Count; i++)
        {
            g.RowDefinitions.Add(new RowDefinition(GridLength.Auto));
            var k = T(items[i].Key, 11, Mut).Also(t => t.Margin = new Thickness(0, 2, 16, 2));
            var v = T(items[i].Value.Text, 11, ToneBrush(items[i].Value.Tone), FontWeight.Medium, items[i].Value.Mono).Also(t => t.Margin = new Thickness(0, 2));
            Grid.SetRow(k, i); Grid.SetRow(v, i); Grid.SetColumn(v, 1);
            g.Children.Add(k); g.Children.Add(v);
        }
        return Card(g, new Thickness(12, 8));
    }

    static Piece PrePiece(string[] lines)
    {
        Control Make() => new Border
        {
            Background = Soft, BorderBrush = Line, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(8),
            Padding = new Thickness(10, 8), Margin = new Thickness(0, 4),
            Child = T(string.Join("\n", lines), 8.5, Fg, mono: true).Also(t => t.TextWrapping = TextWrapping.Wrap),
        };
        return new(Make, room =>
        {
            if (lines.Length < 2) return null;
            int lo = 1, hi = lines.Length - 1, best = 0;
            while (lo <= hi)
            {
                var mid = (lo + hi) / 2;
                if (Height(PrePiece(lines[..mid]).Make()) <= room) { best = mid; lo = mid + 1; } else hi = mid - 1;
            }
            return best == 0 ? null : (PrePiece(lines[..best]), PrePiece(lines[best..]));
        });
    }

    static Piece TablePiece(IReadOnlyList<string> cols, IReadOnlyList<RCell[]> rows, bool continued)
    {
        return new(() => Table(cols, rows), room =>
        {
            if (rows.Count < 2) return null;
            int lo = 1, hi = rows.Count - 1, best = 0;
            while (lo <= hi)
            {
                var mid = (lo + hi) / 2;
                if (Height(Table(cols, rows.Take(mid).ToList())) <= room) { best = mid; lo = mid + 1; } else hi = mid - 1;
            }
            return best == 0 ? null : (TablePiece(cols, rows.Take(best).ToList(), continued), TablePiece(cols, rows.Skip(best).ToList(), true));
        });
    }

    static Control Table(IReadOnlyList<string> cols, IReadOnlyList<RCell[]> rows)
    {
        var right = cols.Select(c => c.StartsWith('>')).ToArray();
        // Ширина колонок — по самому длинному тексту, но не уже заголовка и не шире 40 символов
        var weight = cols.Select((c, i) => Math.Clamp(Math.Max(c.TrimStart('>').Length,
            rows.Count == 0 ? 0 : rows.Max(r => i < r.Length ? r[i].Text.Split('\n').Max(l => l.Length) : 0)), 3, 40)).ToArray();
        var g = new Grid();
        foreach (var w in weight) g.ColumnDefinitions.Add(new ColumnDefinition(w, GridUnitType.Star));
        void Add(Control c, int row, int col, IBrush? bg, bool last)
        {
            c.VerticalAlignment = VerticalAlignment.Center;
            var cell = new Border
            {
                Background = bg, Padding = new Thickness(7, 4.5), Child = c,
                BorderBrush = Line, BorderThickness = new Thickness(0, 0, 0, last ? 0 : 1),
            };
            Grid.SetRow(cell, row); Grid.SetColumn(cell, col);
            g.Children.Add(cell);
        }
        g.RowDefinitions.Add(new RowDefinition(GridLength.Auto));
        for (var i = 0; i < cols.Count; i++)
            Add(T(cols[i].TrimStart('>').ToUpperInvariant(), 8.5, Mut, FontWeight.SemiBold).Also(t => { if (right[i]) t.TextAlignment = TextAlignment.Right; }), 0, i, Soft, false);
        for (var r = 0; r < rows.Count; r++)
        {
            g.RowDefinitions.Add(new RowDefinition(GridLength.Auto));
            var bg = r % 2 == 1 ? Brush("#f8fafc") : White;
            for (var i = 0; i < cols.Count; i++)
            {
                var c = i < rows[r].Length ? rows[r][i] : new RCell("");
                var tb = T(c.Text, c.Mono ? 9.5 : 10, c.Tone == RTone.Plain ? Fg : ToneBrush(c.Tone),
                    c.Tone is RTone.Good or RTone.Warn or RTone.Bad ? FontWeight.SemiBold : FontWeight.Normal, c.Mono);
                if (right[i]) tb.TextAlignment = TextAlignment.Right;
                Control content = tb;
                if (c.Tone is RTone.Good or RTone.Warn or RTone.Bad && c.Text.Length > 0)
                    content = new Border
                    {
                        Background = PillBrush(c.Tone), CornerRadius = new CornerRadius(8), Padding = new Thickness(7, 1),
                        HorizontalAlignment = right[i] ? HorizontalAlignment.Right : HorizontalAlignment.Left, Child = tb,
                    };
                Add(content, r + 1, i, bg, r == rows.Count - 1);
            }
        }
        return new Border
        {
            BorderBrush = Line, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(8), ClipToBounds = true,
            Margin = new Thickness(0, 4, 0, 8), Child = g,
        };
    }

    static Control ImageBox(RBlock.Image im)
    {
        var st = new StackPanel { Margin = new Thickness(0, 4, 0, 8), Spacing = 4 };
        try
        {
            using var ms = new MemoryStream(im.Png);
            var bmp = new Bitmap(ms);
            var h = Math.Min(560, ContentW * bmp.PixelSize.Height / bmp.PixelSize.Width);
            st.Children.Add(new Image { Source = bmp, Height = h, Stretch = Stretch.Uniform });
        }
        catch { return st; }
        if (im.Caption != null) st.Children.Add(T(im.Caption, 10, Mut));
        return st;
    }

    static Control ChartBox(RChart c)
    {
        var st = new StackPanel { Spacing = 3 };
        var title = new TextBlock { FontSize = 11, Foreground = Fg };
        title.Inlines!.Add(new Avalonia.Controls.Documents.Run(c.Title) { FontWeight = FontWeight.SemiBold });
        if (c.Unit.Length > 0) title.Inlines.Add(new Avalonia.Controls.Documents.Run(", " + c.Unit) { Foreground = Mut });
        st.Children.Add(title);
        if (c.Series.Count > 1 || c.Series[0].Name.Length > 0)
        {
            var legend = new WrapPanel();
            void Item(IBrush b, string text, double w = 9)
            {
                legend.Children.Add(new Rectangle { Width = w, Height = 9, Fill = b, RadiusX = 2, RadiusY = 2, Margin = new Thickness(0, 0, 4, 0), VerticalAlignment = VerticalAlignment.Center });
                legend.Children.Add(T(text, 9.5, Mut, wrap: false).Also(t => t.Margin = new Thickness(0, 0, 12, 0)));
            }
            foreach (var s in c.Series) Item(ToneBrush(s.Tone == RTone.Plain ? RTone.Accent : s.Tone), s.Name);
            if (c.Bands.Count > 0) Item(Brush("#73f59e0b"), "эпизоды помех");
            if (c.Marks.Count > 0) Item(Brush("#dc2626"), "потери", 3);
            st.Children.Add(legend);
        }
        st.Children.Add(new ChartControl(c) { Height = 190 });
        if (c.Caption != null) st.Children.Add(T(c.Caption, 9.5, Mut));
        return Card(st, new Thickness(10, 8, 10, 6));
    }

    /// <summary>График: линии или столбики, сетка, эпизоды и отметки потерь.</summary>
    sealed class ChartControl(RChart c) : Control
    {
        static readonly Typeface Face = new(FontFamily.Default);

        public override void Render(DrawingContext ctx)
        {
            var n = c.Series.Max(s => s.Values.Count);
            if (n == 0 || R.Scale(c) is not (var lo, var hi, var step)) return;
            double W = Bounds.Width, H = Bounds.Height, pl = 40, pr = 6, pt = 6, pb = 20;
            double w = W - pl - pr, h = H - pt - pb;
            double X(double i) => c.Bars ? pl + (i + 0.5) * w / n : pl + (n > 1 ? i * w / (n - 1) : w / 2);
            double Y(double v) => pt + h - (v - lo) / (hi - lo) * h;
            var slot = c.Bars ? w / n : n > 1 ? w / (n - 1) : w;
            var grid = new Pen(Line, 1);
            void Text(string s, double x, double y, TextAlignment align)
            {
                var ft = new FormattedText(s, CultureInfo.CurrentCulture, FlowDirection.LeftToRight, Face, 8.5, Mut);
                var dx = align == TextAlignment.Right ? -ft.Width : align == TextAlignment.Center ? -ft.Width / 2 : 0;
                ctx.DrawText(ft, new Point(x + dx, y));
            }
            for (var v = lo; v <= hi + step / 2; v += step)
            {
                var yy = Y(v);
                ctx.DrawLine(grid, new Point(pl, yy), new Point(W - pr, yy));
                Text(R.Num(v), pl - 5, yy - 6, TextAlignment.Right);
            }
            var band = new SolidColorBrush(Color.Parse("#33f59e0b"));
            foreach (var (a, z) in c.Bands)
            {
                double x0 = Math.Max(pl, X(a) - slot / 2), x1 = Math.Min(W - pr, X(z) + slot / 2);
                ctx.FillRectangle(band, new Rect(x0, pt, Math.Max(2, x1 - x0), h));
            }
            var mark = new Pen(new SolidColorBrush(Color.Parse("#c0dc2626")), 1.2);
            foreach (var m in c.Marks) ctx.DrawLine(mark, new Point(X(m), pt), new Point(X(m), pt + h));
            var k = c.Series.Count;
            for (var si = 0; si < k; si++)
            {
                var sr = c.Series[si];
                var brush = new SolidColorBrush(Color.Parse(R.Color(sr.Tone)));
                if (c.Bars)
                {
                    var bw = slot * 0.72 / k;
                    for (var i = 0; i < sr.Values.Count; i++)
                    {
                        if (sr.Values[i] is not { } v) continue;
                        var x0 = X(i) - slot * 0.36 + si * bw;
                        double bse = Y(Math.Max(lo, Math.Min(0, hi))), top = Y(v);
                        ctx.DrawRectangle(brush, null, new RoundedRect(new Rect(x0, Math.Min(bse, top), Math.Max(1, bw - 1), Math.Max(1, Math.Abs(bse - top))), 2));
                    }
                }
                else
                {
                    var pen = new Pen(brush, 1.6, lineJoin: PenLineJoin.Round);
                    Point? prev = null;
                    for (var i = 0; i < sr.Values.Count; i++)
                    {
                        if (sr.Values[i] is not { } v) { prev = null; continue; }
                        var p = new Point(X(i), Y(v));
                        if (prev is { } q) ctx.DrawLine(pen, q, p);
                        else if (i + 1 >= sr.Values.Count || sr.Values[i + 1] == null) ctx.DrawEllipse(brush, null, p, 2, 2);
                        if (n <= 40) ctx.DrawEllipse(brush, null, p, 2.2, 2.2);
                        prev = p;
                    }
                }
            }
            if (c.XLabels.Count > 0)
                foreach (var i in R.LabelIndexes(c, n))
                {
                    if (i >= c.XLabels.Count) continue;
                    var align = c.Bars ? TextAlignment.Center : i == 0 ? TextAlignment.Left : i == n - 1 ? TextAlignment.Right : TextAlignment.Center;
                    Text(c.XLabels[i], X(i), H - 14, align);
                }
        }
    }
}

static class ControlExt
{
    public static T Also<T>(this T x, Action<T> a) { a(x); return x; }
}
