using System.Globalization;
using System.IO.Compression;
using System.Text;
using System.Text.RegularExpressions;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using Avalonia.Platform.Storage;
using Material.Icons;

namespace SysAdminTool.Core;

/// <summary>Отчёты инструментов: оформление, сохранение в TXT и PDF.</summary>
public static class ReportExport
{
    static readonly CultureInfo Ru = new("ru-RU");

    public static string Document(string title, string body)
    {
        var d = DateTime.Now.ToString("d MMMM yyyy, HH:mm", Ru);
        return $"SysAdmin Tool — {title}\n{d}\n{new string('─', 48)}\n\n{body.Trim()}\n";
    }

    public static string FileName(string title, string ext)
    {
        var d = DateTime.Now.ToString("yyyy-MM-dd_HHmm", CultureInfo.InvariantCulture);
        return $"{Regex.Replace(title, @"[^\p{L}\p{N}]+", "_").Trim('_')}_{d}.{ext}";
    }

    public static void WriteText(Stream s, string text)
    {
        // BOM — чтобы Блокнот старых версий Windows открыл кириллицу правильно
        var bytes = Encoding.UTF8.GetPreamble().Concat(Encoding.UTF8.GetBytes(text.Replace("\n", "\r\n"))).ToArray();
        s.Write(bytes);
    }

    /// <summary>
    /// PDF формата A4: текст отрисовывается моноширинным шрифтом в страницы-изображения
    /// (кириллица отображается без встраивания шрифтов).
    /// </summary>
    public static void WritePdf(Stream s, string text)
    {
        const int dpi = 150;
        const int pw = 1240, ph = 1754;               // A4 при 150 dpi
        const double margin = 90, fontSize = 17.5;     // ≈ 8.4 pt
        var lines = new List<string>();
        foreach (var raw in text.Replace("\r", "").Split('\n'))
        {
            var l = raw;
            const int maxChars = 98;
            while (l.Length > maxChars) { lines.Add(l[..maxChars]); l = "  " + l[maxChars..]; }
            lines.Add(l);
        }
        var lineH = fontSize * 1.42;
        var perPage = (int)((ph - margin * 2 - 30) / lineH);
        var pages = new List<byte[]>();
        for (var start = 0; start < Math.Max(1, lines.Count); start += perPage)
        {
            var chunk = lines.Skip(start).Take(perPage);
            var pageNo = start / perPage + 1;
            var totalPages = (lines.Count + perPage - 1) / perPage;
            pages.Add(RenderPage(string.Join('\n', chunk), pageNo, Math.Max(1, totalPages), pw, ph, dpi, margin, fontSize, lineH));
        }
        WritePdfImages(s, pages, pw, ph, dpi);
    }

    static byte[] RenderPage(string text, int pageNo, int total, int pw, int ph, int dpi, double margin, double fontSize, double lineH)
    {
        var scale = 96.0 / dpi;
        var tb = new TextBlock
        {
            Text = text, FontFamily = Ui.Mono, FontSize = fontSize * scale, LineHeight = lineH * scale,
            Foreground = Brushes.Black, TextWrapping = TextWrapping.NoWrap,
        };
        var footer = new TextBlock
        {
            Text = $"{pageNo} / {total}", FontSize = 13 * scale, Foreground = Brushes.Gray,
            HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Bottom,
        };
        var root = new Border
        {
            Background = Brushes.White,
            Padding = new Thickness(margin * scale),
            Child = new Panel { Children = { tb, footer } },
        };
        var size = new Size(pw * scale, ph * scale);
        root.Measure(size);
        root.Arrange(new Rect(size));
        using var rtb = new RenderTargetBitmap(new PixelSize(pw, ph), new Vector(dpi, dpi));
        rtb.Render(root);
        return Rgb(rtb);
    }

    /// <summary>Пиксели страницы в RGB со сжатием zlib — для вставки в PDF.</summary>
    public static byte[] Rgb(RenderTargetBitmap rtb)
    {
        int pw = rtb.PixelSize.Width, ph = rtb.PixelSize.Height;
        var stride = pw * 4;
        var buf = new byte[stride * ph];
        unsafe
        {
            fixed (byte* p = buf) rtb.CopyPixels(new PixelRect(0, 0, pw, ph), (nint)p, buf.Length, stride);
        }
        // BGRA (Windows) или RGBA (другие системы) → RGB
        var bgr = rtb.Format != Avalonia.Platform.PixelFormat.Rgba8888;
        int r0 = bgr ? 2 : 0, b0 = bgr ? 0 : 2;
        var rgb = new byte[pw * ph * 3];
        for (int i = 0, j = 0; i < buf.Length; i += 4, j += 3)
        {
            rgb[j] = buf[i + r0]; rgb[j + 1] = buf[i + 1]; rgb[j + 2] = buf[i + b0];
        }
        using var ms = new MemoryStream();
        using (var z = new ZLibStream(ms, CompressionLevel.Optimal, true)) z.Write(rgb);
        return ms.ToArray();
    }

    public static void WritePdfImages(Stream s, List<byte[]> pages, int pw, int ph, int dpi)
    {
        var offsets = new List<long>();
        var w = new BinaryWriter(s, Encoding.ASCII, true);
        void Str(string x) => w.Write(Encoding.ASCII.GetBytes(x));
        Str("%PDF-1.4\n"); w.Write(new byte[] { 0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A });
        var n = pages.Count;
        // 1 — каталог, 2 — список страниц; на каждую страницу: страница, содержимое, изображение
        void Obj(int id, Action body) { w.Flush(); offsets.Add(s.Position); Str($"{id} 0 obj\n"); body(); Str("\nendobj\n"); }
        var ptW = pw * 72.0 / dpi; var ptH = ph * 72.0 / dpi;
        string F(double v) => v.ToString("0.##", CultureInfo.InvariantCulture);
        Obj(1, () => Str("<< /Type /Catalog /Pages 2 0 R >>"));
        Obj(2, () => Str($"<< /Type /Pages /Count {n} /Kids [{string.Join(' ', Enumerable.Range(0, n).Select(i => $"{3 + i * 3} 0 R"))}] >>"));
        for (var i = 0; i < n; i++)
        {
            int pageId = 3 + i * 3, contId = pageId + 1, imgId = pageId + 2;
            Obj(pageId, () => Str($"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {F(ptW)} {F(ptH)}] /Resources << /XObject << /Im{i} {imgId} 0 R >> >> /Contents {contId} 0 R >>"));
            var content = $"q {F(ptW)} 0 0 {F(ptH)} 0 0 cm /Im{i} Do Q";
            Obj(contId, () => { Str($"<< /Length {content.Length} >>\nstream\n{content}\nendstream"); });
            Obj(imgId, () =>
            {
                Str($"<< /Type /XObject /Subtype /Image /Width {pw} /Height {ph} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode /Length {pages[i].Length} >>\nstream\n");
                w.Write(pages[i]);
                Str("\nendstream");
            });
        }
        w.Flush();
        var xref = s.Position;
        Str($"xref\n0 {offsets.Count + 1}\n0000000000 65535 f \n");
        foreach (var o in offsets) Str($"{o:D10} 00000 n \n");
        Str($"trailer\n<< /Size {offsets.Count + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n");
        w.Flush();
    }

    static string Today => DateTime.Now.ToString("d MMMM yyyy, HH:mm", Ru);

    public static string Version =>
        System.Reflection.Assembly.GetExecutingAssembly().GetCustomAttributes(typeof(System.Reflection.AssemblyInformationalVersionAttribute), false)
            .OfType<System.Reflection.AssemblyInformationalVersionAttribute>().FirstOrDefault()?.InformationalVersion.Split('+')[0] ?? "";

    public static string Text(string title, RichReport r) => ReportText.Render(title, Today, r);
    public static string Html(string title, RichReport r) => ReportHtml.Render(title, Today, Version, r);

    /// <summary>Кнопка «Экспорт» с меню: открыть в браузере, скопировать, сохранить PDF, HTML или текст.</summary>
    public static Button ExportButton(string title, Func<RichReport?> report, Action<string> toast)
    {
        var b = Ui.Button("Экспорт", () => { }, MaterialIconKind.ExportVariant);
        var menu = new MenuFlyout();
        RichReport? Rep()
        {
            var r = report();
            if (r == null || r.IsEmpty) { toast("Отчёт появится после запуска проверки"); return null; }
            return r;
        }
        async Task Save(string ext, string typeName, string[] patterns, Action<Stream, RichReport> write)
        {
            var r = Rep();
            if (r == null) return;
            var top = TopLevel.GetTopLevel(b);
            if (top == null) return;
            var file = await top.StorageProvider.SaveFilePickerAsync(new FilePickerSaveOptions
            {
                Title = $"Сохранить отчёт — {title}",
                SuggestedFileName = FileName(title, ext),
                DefaultExtension = ext,
                FileTypeChoices = [new FilePickerFileType(typeName) { Patterns = patterns }],
            });
            if (file == null) return;
            try
            {
                await using var st = await file.OpenWriteAsync();
                st.SetLength(0);
                write(st, r);
                toast($"Сохранено: {file.Name}");
            }
            catch (Exception e) { toast($"Не удалось сохранить: {e.Message}"); }
        }
        var open = new MenuItem { Header = "Открыть в браузере" };
        open.Click += (_, _) =>
        {
            var r = Rep();
            if (r == null) return;
            try
            {
                var dir = Path.Combine(Path.GetTempPath(), "SysAdminTool-reports");
                Directory.CreateDirectory(dir);
                var path = Path.Combine(dir, FileName(title, "html"));
                File.WriteAllText(path, Html(title, r), new UTF8Encoding(true));
                System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(path) { UseShellExecute = true });
            }
            catch (Exception e) { toast($"Не удалось открыть: {e.Message}"); }
        };
        var copy = new MenuItem { Header = "Скопировать текстом" };
        copy.Click += (_, _) => { var r = Rep(); if (r != null) { Ui.Copy(b, Text(title, r)); toast("Отчёт скопирован"); } };
        var pdf = new MenuItem { Header = "Сохранить как PDF…" };
        pdf.Click += async (_, _) => await Save("pdf", "PDF", ["*.pdf"], (s, r) => ReportPdf.Write(s, title, Today, Version, r));
        var html = new MenuItem { Header = "Сохранить как HTML…" };
        html.Click += async (_, _) => await Save("html", "Веб-страница", ["*.html"], (s, r) => s.Write(new UTF8Encoding(true).GetPreamble().Concat(Encoding.UTF8.GetBytes(Html(title, r))).ToArray()));
        var txt = new MenuItem { Header = "Сохранить как текст…" };
        txt.Click += async (_, _) => await Save("txt", "Текст", ["*.txt"], (s, r) => WriteText(s, Text(title, r)));
        menu.Items.Add(open);
        menu.Items.Add(copy);
        menu.Items.Add(new Separator());
        menu.Items.Add(pdf);
        menu.Items.Add(html);
        menu.Items.Add(txt);
        b.Flyout = menu;
        return b;
    }
}
