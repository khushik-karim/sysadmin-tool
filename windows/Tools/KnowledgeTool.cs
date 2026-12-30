using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Material.Icons;
using SysAdminTool.Core;

namespace SysAdminTool.Tools;

/// <summary>База знаний: справочник по стандартам сети, работает без интернета.</summary>
public sealed class KnowledgeTool : ToolView
{
    static readonly IBrush Found = new SolidColorBrush(Color.Parse("#554DA3FF")), Tip = new SolidColorBrush(Color.Parse("#22FFA23A"));
    readonly TextBox _query = Ui.Field("Поиск: 3389, dfs, 568b, mtu…", mono: false);
    readonly ListBox _list = new() { Background = Ui.CardBg, CornerRadius = new CornerRadius(10) };
    readonly TextBlock _none = Ui.Text("Ничего не найдено. Попробуйте одно слово или номер: vlan, 443, poe.", 13, Ui.Secondary, wrap: true);
    readonly StackPanel _page = Ui.V(12);
    readonly ScrollViewer _scroll;
    readonly List<(Grid Grid, Knowledge.Block Block)> _tables = [];
    Knowledge.Article _article;
    Control? _target;
    bool _filling;

    public KnowledgeTool()
    {
        var last = Prefs.String("knowledge.last");
        _article = Knowledge.Shared.Articles.FirstOrDefault(a => a.Id == last) ?? Knowledge.Shared.Articles.First();
        _page.Margin = new Thickness(0, 0, 16, 0);
        _scroll = Ui.Scroll(_page);
        _query.TextChanged += (_, _) => { Fill(true); Render(); };
        _list.SelectionChanged += (_, _) =>
        {
            if (_filling || (_list.SelectedItem as ListBoxItem)?.Tag is not Knowledge.Article a) return;
            Open(a); Render();
        };
        _page.SizeChanged += (_, e) => { if (e.WidthChanged) Fit(); };
        DockPanel.SetDock(_query, Dock.Top); DockPanel.SetDock(_none, Dock.Top);
        _query.Margin = new Thickness(0, 0, 0, 8); _none.Margin = new Thickness(4, 4, 4, 8);
        var left = new DockPanel { Children = { _query, _none, _list } };
        Grid.SetColumn(_scroll, 1);
        Content = new Grid { ColumnDefinitions = new("280,*"), ColumnSpacing = 16, Children = { left, _scroll } };
        Fill(false); Render();
    }

    void Open(Knowledge.Article a) { _article = a; Prefs.SetString("knowledge.last", a.Id); }

    void Fill(bool pick)
    {
        _filling = true;
        _list.Items.Clear();
        var search = Knowledge.Words(_query.Text).Length > 0;
        ListBoxItem Item(Knowledge.Article a, Control c) => new() { Content = c, Tag = a, Padding = new Thickness(10, 6) };
        if (search)
        {
            var hits = Knowledge.Shared.Find(_query.Text);
            if (pick && hits.Count > 0) Open(hits[0].Article);
            foreach (var h in hits)
            {
                var place = Ui.Text(h.Place, 11.5, Ui.Secondary, wrap: true); place.MaxLines = 2; place.TextTrimming = TextTrimming.CharacterEllipsis;
                _list.Items.Add(Item(h.Article, Ui.V(2, Ui.Text(h.Article.Title, 13, wrap: true), place)));
            }
            _none.IsVisible = hits.Count == 0; _list.IsVisible = hits.Count > 0;
        }
        else
        {
            _none.IsVisible = false; _list.IsVisible = true;
            foreach (var s in Knowledge.Shared.Sections)
            {
                _list.Items.Add(new ListBoxItem { Content = Ui.Text(s.Title, 12, Ui.Secondary, FontWeight.SemiBold), IsEnabled = false, Padding = new Thickness(10, 10, 10, 4) });
                foreach (var a in s.Articles) _list.Items.Add(Item(a, Ui.Text(a.Title, 13, wrap: true)));
            }
        }
        _list.SelectedItem = _list.Items.OfType<ListBoxItem>().FirstOrDefault(i => (i.Tag as Knowledge.Article)?.Id == _article.Id);
        _filling = false;
    }

    static TextBlock Body(string s, IBrush? color = null) => Ui.Text(s, 13.5, color, wrap: true, select: true).Also(t => t.VerticalAlignment = VerticalAlignment.Top);

    void Render()
    {
        _tables.Clear(); _page.Children.Clear(); _target = null;
        var words = Knowledge.Words(_query.Text);
        _page.Children.Add(Ui.V(3, Ui.Text(_article.Title, 18, null, FontWeight.Bold, wrap: true, select: true), Body(_article.Summary, Ui.Secondary)));
        foreach (var b in _article.Blocks)
        {
            if (b.Pic != null && Picture(b) is { } pic) _page.Children.Add(pic);
            if (b.H != null) _page.Children.Add(Ui.Text(b.H, 14.5, null, FontWeight.SemiBold, wrap: true));
            if (b.Text != null) _page.Children.Add(Body(b.Text));
            if (b.Note != null)
                _page.Children.Add(new Border { Background = Tip, CornerRadius = new CornerRadius(8), Padding = new Thickness(10), Child = Mark(Ui.Icon(MaterialIconKind.LightbulbOn, 17, Ui.Orange), b.Note) });
            if (b.List != null) _page.Children.Add(Ui.V(6, b.List.Select(s => (Control)Mark(Ui.Text("•", 13.5, Ui.Secondary), s)).ToArray()));
            if (b.Head != null && b.Rows != null) _page.Children.Add(Table(b, words));
        }
        var refs = new WrapPanel { Children = { Ui.Text("Источники:", 12.5, Ui.Secondary).Also(t => t.Margin = new Thickness(0, 0, 8, 0)) } };
        for (var i = 0; i < _article.Refs.Length; i++)
        {
            var link = Knowledge.Link(_article.Refs[i]);
            var t = Ui.Text(_article.Refs[i] + (i < _article.Refs.Length - 1 ? "," : ""), 12.5, link != null ? Ui.Accent : Ui.Secondary);
            t.Margin = new Thickness(0, 0, 6, 0);
            if (link != null) { t.Cursor = new Cursor(StandardCursorType.Hand); t.PointerPressed += (_, _) => OpenLink(link); ToolTip.SetTip(t, link); }
            refs.Children.Add(t);
        }
        _page.Children.Add(refs);
        Fit();
        _scroll.Offset = default;
        // Прокрутка к найденной строке — когда таблица уже разложена.
        if (_target is { } x) Dispatcher.UIThread.Post(() =>
        {
            if (x == _target && x.TranslatePoint(default, _page) is { } p) _scroll.Offset = new Vector(0, Math.Max(0, p.Y - _scroll.Viewport.Height / 2));
        }, DispatcherPriority.Background);
    }

    static Border? Picture(Knowledge.Block b)
    {
        if (Knowledge.Picture(b.Pic!, true) is not { } png) return null;
        using var m = new MemoryStream(png);
        var image = new Image { Source = new Avalonia.Media.Imaging.Bitmap(m), Stretch = Stretch.Uniform };
        RenderOptions.SetBitmapInterpolationMode(image, Avalonia.Media.Imaging.BitmapInterpolationMode.HighQuality);
        Avalonia.Automation.AutomationProperties.SetName(image, b.Alt);
        return new Border { MaxWidth = 560, HorizontalAlignment = HorizontalAlignment.Left, CornerRadius = new CornerRadius(10), ClipToBounds = true, BorderBrush = Ui.CardBorder, BorderThickness = new Thickness(1), Child = image };
    }

    static Grid Mark(Control icon, string text)
    {
        icon.VerticalAlignment = VerticalAlignment.Top;
        return new Grid { ColumnDefinitions = new("Auto,*"), ColumnSpacing = 8, Children = { icon, Body(text).Also(t => Grid.SetColumn(t, 1)) } };
    }

    Border Table(Knowledge.Block b, string[] words)
    {
        var g = new Grid();
        foreach (var _ in b.Head!) g.ColumnDefinitions.Add(new ColumnDefinition());
        void Row(string[] cells, int n)
        {
            g.RowDefinitions.Add(new RowDefinition(GridLength.Auto));
            var hit = n > 0 && words.Length > 0 && Knowledge.Has(string.Join(" · ", cells), words);
            var back = new Border { Background = hit ? Found : n > 0 && n % 2 == 0 ? Ui.RowAlt : null, BorderBrush = Ui.CardBorder, BorderThickness = new Thickness(0, n > 0 ? 1 : 0, 0, 0) };
            Grid.SetRow(back, n); Grid.SetColumnSpan(back, cells.Length); g.Children.Add(back);
            if (hit) _target ??= back;
            for (var c = 0; c < cells.Length; c++)
            {
                var t = n == 0 ? Ui.Text(cells[c], 12.5, Ui.Secondary, FontWeight.SemiBold, wrap: true) : Body(cells[c]);
                t.Margin = new Thickness(10, 6); Grid.SetRow(t, n); Grid.SetColumn(t, c); g.Children.Add(t);
            }
        }
        Row(b.Head, 0);
        for (var i = 0; i < b.Rows!.Length; i++) Row(b.Rows[i], i + 1);
        _tables.Add((g, b));
        return new Border { Background = Ui.CardBg, BorderBrush = Ui.CardBorder, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(8), ClipToBounds = true, Child = g };
    }

    void Fit()
    {
        var total = _page.Bounds.Width - 2;
        if (total < 100) return;
        foreach (var (g, b) in _tables)
        {
            var w = Knowledge.Widths(b, total, 8.2, 38);
            for (var i = 0; i < w.Length; i++) g.ColumnDefinitions[i].Width = new GridLength(w[i], GridUnitType.Star);
        }
    }

    static void OpenLink(string url) => Shell.Open(url);

    public override RichReport? Rich()
    {
        var r = new RichReport(_article.Title);
        r.Text(_article.Summary);
        foreach (var b in _article.Blocks)
        {
            if (b.Pic != null && Knowledge.Picture(b.Pic, false) is { } png) r.Image(png, b.Alt);
            if (b.H != null) r.Heading(b.H);
            r.Text(b.Text);
            if (b.Note != null) r.Note(RTone.Warn, b.Note);
            if (b.List != null) r.Notes(b.List.Select(s => (RTone.Muted, s)));
            if (b.Head != null && b.Rows != null) r.Table(b.Head, b.Rows.Select(x => x.Select(c => new RCell(c)).ToArray()));
        }
        r.Text("Источники: " + string.Join(", ", _article.Refs));
        return r;
    }
}
