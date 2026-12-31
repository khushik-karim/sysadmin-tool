using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Material.Icons;
using Material.Icons.Avalonia;

namespace SysAdminTool.Core;

/// <summary>Общие элементы интерфейса — те же, что в версии для macOS: карточки, статистика, таблицы, консоль.</summary>
public static class Ui
{
    public static readonly Color AccentColor = Color.Parse("#4DA3FF");
    public static readonly IBrush Accent = new SolidColorBrush(AccentColor);
    public static readonly IBrush AccentDark = new SolidColorBrush(Color.Parse("#0D4A85"));
    public static readonly IBrush CardBg = new SolidColorBrush(Color.Parse("#1F242B"));
    public static readonly IBrush CardBorder = new SolidColorBrush(Color.Parse("#30363F"));
    public static readonly IBrush ConsoleBg = new SolidColorBrush(Color.Parse("#14181D"));
    public static readonly IBrush Secondary = new SolidColorBrush(Color.Parse("#9AA4B2"));
    public static readonly IBrush Primary = new SolidColorBrush(Color.Parse("#E8ECF1"));
    public static readonly IBrush Green = new SolidColorBrush(Color.Parse("#3FCF6E"));
    public static readonly IBrush Orange = new SolidColorBrush(Color.Parse("#FFA23A"));
    public static readonly IBrush Red = new SolidColorBrush(Color.Parse("#FF5A52"));
    public static readonly IBrush Yellow = new SolidColorBrush(Color.Parse("#F5C542"));
    public static readonly IBrush Purple = new SolidColorBrush(Color.Parse("#C969F5"));
    public static readonly IBrush RowAlt = new SolidColorBrush(Color.Parse("#1A1F25"));

    public static readonly FontFamily Mono = new("Cascadia Mono, Consolas, Menlo, Courier New, monospace");

    public static void Post(Action a) => Dispatcher.UIThread.Post(a);

    // ---------- Текст ----------

    public static TextBlock Text(string text, double size = 13, IBrush? color = null, FontWeight weight = FontWeight.Normal,
        bool mono = false, bool wrap = false, bool select = false)
    {
        var t = select ? new SelectableTextBlock() : new TextBlock();
        t.Text = text;
        t.FontSize = size;
        t.FontWeight = weight;
        if (color != null) t.Foreground = color;
        if (mono) t.FontFamily = Mono;
        t.TextWrapping = wrap ? TextWrapping.Wrap : TextWrapping.NoWrap;
        if (!wrap) t.TextTrimming = TextTrimming.CharacterEllipsis;
        t.VerticalAlignment = VerticalAlignment.Center;
        return t;
    }

    public static TextBlock Caption(string text) => Text(text, 12, Secondary, wrap: true);
    public static TextBlock Headline(string text) => Text(text, 14, null, FontWeight.SemiBold);

    public static MaterialIcon Icon(MaterialIconKind kind, double size = 18, IBrush? color = null) =>
        new() { Kind = kind, Width = size, Height = size, Foreground = color ?? Primary, VerticalAlignment = VerticalAlignment.Center };

    // ---------- Контейнеры ----------

    public static StackPanel V(double spacing, params Control?[] children)
    {
        var p = new StackPanel { Spacing = spacing, Orientation = Orientation.Vertical };
        foreach (var c in children) if (c != null) p.Children.Add(c);
        return p;
    }

    public static StackPanel H(double spacing, params Control?[] children)
    {
        var p = new StackPanel { Spacing = spacing, Orientation = Orientation.Horizontal };
        foreach (var c in children) if (c != null) { c.VerticalAlignment = VerticalAlignment.Center; p.Children.Add(c); }
        return p;
    }

    /// <summary>Строка, которая в узком окне переносится на следующую.</summary>
    public static WrapPanel Wrap(double spacing, params Control[] children)
    {
        var p = new WrapPanel { ItemSpacing = spacing, LineSpacing = 8 };
        foreach (var c in children) { c.VerticalAlignment = VerticalAlignment.Center; p.Children.Add(c); }
        return p;
    }

    /// <summary>Строка: первый элемент растягивается, остальные по размеру.</summary>
    public static Grid Row(double spacing, Control stretch, params Control[] rest)
    {
        var g = new Grid { ColumnSpacing = spacing };
        g.ColumnDefinitions.Add(new ColumnDefinition(GridLength.Star));
        stretch.VerticalAlignment = VerticalAlignment.Center;
        g.Children.Add(stretch);
        for (var i = 0; i < rest.Length; i++)
        {
            g.ColumnDefinitions.Add(new ColumnDefinition(GridLength.Auto));
            Grid.SetColumn(rest[i], i + 1);
            rest[i].VerticalAlignment = VerticalAlignment.Center;
            g.Children.Add(rest[i]);
        }
        return g;
    }

    /// <summary>Равные колонки (карточки статистики в ряд).</summary>
    public static Grid Columns(double spacing, params Control[] items)
    {
        var g = new Grid { ColumnSpacing = spacing };
        for (var i = 0; i < items.Length; i++)
        {
            g.ColumnDefinitions.Add(new ColumnDefinition(GridLength.Star));
            Grid.SetColumn(items[i], i);
            g.Children.Add(items[i]);
        }
        return g;
    }

    public static Border Card(string? title, params Control[] children)
    {
        var p = V(8);
        if (title != null) p.Children.Add(Headline(title));
        foreach (var c in children) p.Children.Add(c);
        return CardOf(p);
    }

    public static Border CardOf(Control content, double padding = 12) => new()
    {
        Background = CardBg,
        BorderBrush = CardBorder,
        BorderThickness = new Thickness(1),
        CornerRadius = new CornerRadius(10),
        Padding = new Thickness(padding),
        Child = content,
    };

    /// <summary>Пара «ключ — значение» с выделяемым значением.</summary>
    public static Grid Kv(string key, string value, double keyWidth = 160, bool mono = true, IBrush? color = null)
    {
        var g = new Grid { ColumnSpacing = 10 };
        g.ColumnDefinitions.Add(new ColumnDefinition(keyWidth, GridUnitType.Pixel));
        g.ColumnDefinitions.Add(new ColumnDefinition(GridLength.Star));
        var k = Text(key, 13, Secondary);
        k.VerticalAlignment = VerticalAlignment.Top;
        var v = Text(value, 13, color, mono: mono, wrap: true, select: true);
        Grid.SetColumn(v, 1);
        g.Children.Add(k);
        g.Children.Add(v);
        return g;
    }

    public static ScrollViewer Scroll(Control content) => new()
    {
        Content = content,
        HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
        VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
    };

    // ---------- Поля и кнопки ----------

    public static TextBox Field(string watermark, string text = "", double width = double.NaN, bool mono = true)
    {
        var t = new TextBox { Watermark = watermark, Text = text, VerticalContentAlignment = VerticalAlignment.Center };
        if (!double.IsNaN(width)) t.Width = width;
        if (mono) t.FontFamily = Mono;
        return t;
    }

    /// <summary>Enter в поле запускает действие.</summary>
    public static T OnEnter<T>(this T box, Action action) where T : TextBox
    {
        box.KeyDown += (_, e) => { if (e.Key == Key.Enter) { e.Handled = true; action(); } };
        return box;
    }

    public static Button Button(string text, Action onClick, MaterialIconKind? icon = null, bool accent = false)
    {
        var b = new Button { VerticalAlignment = VerticalAlignment.Center };
        b.Content = icon is { } k
            ? H(6, Icon(k, 16, accent ? Brushes.White : Primary), new TextBlock { Text = text, VerticalAlignment = VerticalAlignment.Center })
            : text;
        if (accent) b.Classes.Add("accent");
        b.Click += (_, _) => onClick();
        return b;
    }

    /// <summary>Кнопка «Запуск / Стоп»: текст и иконка меняются вызовом SetRunning.</summary>
    public sealed class RunButton : Button
    {
        protected override Type StyleKeyOverride => typeof(Button);
        readonly string _start, _stop;
        readonly MaterialIcon _icon = new() { Width = 16, Height = 16 };
        readonly TextBlock _text = new() { VerticalAlignment = VerticalAlignment.Center };
        public bool Running { get; private set; }

        public RunButton(string start, string stop, Action onStart, Action onStop)
        {
            _start = start; _stop = stop;
            Content = H(6, _icon, _text);
            VerticalAlignment = VerticalAlignment.Center;
            MinWidth = 120;
            SetRunning(false);
            Click += (_, _) => { if (Running) onStop(); else onStart(); };
        }

        public void SetRunning(bool running)
        {
            Running = running;
            _icon.Kind = running ? MaterialIconKind.Stop : MaterialIconKind.Play;
            _icon.Foreground = Brushes.White;
            _text.Text = running ? _stop : _start;
            Classes.Set("accent", !running);
            Background = running ? new SolidColorBrush(Color.Parse("#8E2A2A")) : null;
        }
    }

    /// <summary>Группа переключателей (как сегменты на macOS); возвращает выбранный индекс через колбэк.</summary>
    public sealed class Segmented : StackPanel
    {
        readonly List<ToggleButton> _buttons = new();
        readonly Action<int> _changed;
        public int Selected { get; private set; }

        public Segmented(IEnumerable<string> options, int selected, Action<int> changed)
        {
            Orientation = Orientation.Horizontal;
            Spacing = 4;
            _changed = changed;
            var i = 0;
            foreach (var o in options)
            {
                var idx = i++;
                var b = new ToggleButton { Content = o, Padding = new Thickness(10, 4), MinWidth = 36 };
                b.Click += (_, _) => Select(idx, true);
                _buttons.Add(b);
                Children.Add(b);
            }
            Select(selected, false);
        }

        public void Select(int idx, bool notify)
        {
            Selected = idx;
            for (var i = 0; i < _buttons.Count; i++) _buttons[i].IsChecked = i == idx;
            if (notify) _changed(idx);
        }

        public new bool IsEnabled { set { foreach (var b in _buttons) b.IsEnabled = value; } }
    }

    public static ComboBox Combo(IEnumerable<string> items, int selected, Action<int> changed, double width = double.NaN)
    {
        var c = new ComboBox { ItemsSource = items.ToList(), SelectedIndex = selected, VerticalAlignment = VerticalAlignment.Center };
        if (!double.IsNaN(width)) c.Width = width;
        c.SelectionChanged += (_, _) => { if (c.SelectedIndex >= 0) changed(c.SelectedIndex); };
        return c;
    }

    public static CheckBox Check(string text, bool value, Action<bool> changed)
    {
        var c = new CheckBox { Content = text, IsChecked = value, VerticalAlignment = VerticalAlignment.Center };
        c.IsCheckedChanged += (_, _) => changed(c.IsChecked == true);
        return c;
    }

    public static async void Copy(Control from, string text)
    {
        var cb = TopLevel.GetTopLevel(from)?.Clipboard;
        if (cb != null) await cb.SetTextAsync(text);
    }

    public static Button CopyButton(Func<string> text)
    {
        var b = new Button { Padding = new Thickness(6), Background = Brushes.Transparent };
        var icon = Icon(MaterialIconKind.ContentCopy, 15, Secondary);
        b.Content = icon;
        ToolTip.SetTip(b, "Скопировать");
        b.Click += async (_, _) =>
        {
            Copy(b, text());
            icon.Kind = MaterialIconKind.Check;
            await Task.Delay(1200);
            icon.Kind = MaterialIconKind.ContentCopy;
        };
        return b;
    }
}

/// <summary>Карточка статистики: подпись и крупное значение.</summary>
public sealed class StatCard : Border
{
    readonly TextBlock _value;

    public StatCard(string title, string value = "—", MaterialIconKind? icon = null)
    {
        var head = icon is { } k ? Ui.H(4, Ui.Icon(k, 12, Ui.Secondary), Ui.Text(title, 12, Ui.Secondary)) : (Control)Ui.Text(title, 12, Ui.Secondary);
        _value = Ui.Text(value, 18, Ui.Primary, FontWeight.SemiBold, select: true);
        Child = Ui.V(4, head, _value);
        Background = Ui.CardBg;
        BorderBrush = Ui.CardBorder;
        BorderThickness = new Thickness(1);
        CornerRadius = new CornerRadius(8);
        Padding = new Thickness(10);
    }

    public void Set(string value, IBrush? color = null)
    {
        _value.Text = value;
        _value.Foreground = color ?? Ui.Primary;
    }
}

/// <summary>Консоль вывода с автопрокруткой и кнопкой копирования.</summary>
public sealed class ConsoleView : Border
{
    readonly SelectableTextBlock _text;
    readonly ScrollViewer _scroll;
    readonly string _placeholder;
    string _value = "";

    public ConsoleView(string placeholder = "Здесь появится вывод команды")
    {
        _placeholder = placeholder;
        _text = new SelectableTextBlock
        {
            FontFamily = Ui.Mono, FontSize = 12, Margin = new Thickness(10),
            TextWrapping = TextWrapping.Wrap, Foreground = Ui.Secondary, Text = placeholder,
        };
        _scroll = new ScrollViewer { Content = _text, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        var copy = Ui.CopyButton(() => _value);
        copy.HorizontalAlignment = HorizontalAlignment.Right;
        copy.VerticalAlignment = VerticalAlignment.Top;
        copy.Margin = new Thickness(4);
        Child = new Panel { Children = { _scroll, copy } };
        Background = Ui.ConsoleBg;
        BorderBrush = Ui.CardBorder;
        BorderThickness = new Thickness(1);
        CornerRadius = new CornerRadius(8);
    }

    public string Value
    {
        get => _value;
        set
        {
            _value = value;
            _text.Text = value.Length == 0 ? _placeholder : value;
            _text.Foreground = value.Length == 0 ? Ui.Secondary : Ui.Primary;
            Dispatcher.UIThread.Post(() => _scroll.ScrollToEnd(), DispatcherPriority.Background);
        }
    }

    public void Append(string line) => Value = _value + line + "\n";
}

/// <summary>
/// Простая таблица: заголовок и строки в сетке с фиксированными колонками.
/// Ширины: число — пиксели, «*» — растянуть, «2*» — пропорционально.
/// </summary>
public sealed class Table : Border
{
    readonly string[] _widths;
    readonly Grid _header;
    readonly StackPanel _rows = new();
    readonly ScrollViewer _scroll;
    readonly TextBlock _empty;

    public Table(string[] headers, string[] widths, string emptyText = "")
    {
        _widths = widths;
        _header = MakeGrid();
        for (var i = 0; i < headers.Length; i++)
        {
            var t = Ui.Text(headers[i], 12, Ui.Secondary, FontWeight.SemiBold);
            Grid.SetColumn(t, i);
            _header.Children.Add(t);
        }
        var headerBorder = new Border
        {
            Child = _header, Padding = new Thickness(10, 7), BorderBrush = Ui.CardBorder, BorderThickness = new Thickness(0, 0, 0, 1),
        };
        _empty = Ui.Text(emptyText, 13, Ui.Secondary, wrap: true);
        _empty.Margin = new Thickness(12);
        _scroll = new ScrollViewer { Content = new Panel { Children = { _rows, _empty } }, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        var dock = new DockPanel();
        DockPanel.SetDock(headerBorder, Dock.Top);
        dock.Children.Add(headerBorder);
        dock.Children.Add(_scroll);
        Child = dock;
        Background = Ui.CardBg;
        BorderBrush = Ui.CardBorder;
        BorderThickness = new Thickness(1);
        CornerRadius = new CornerRadius(8);
        ClipToBounds = true;
    }

    Grid MakeGrid()
    {
        var g = new Grid { ColumnSpacing = 10 };
        foreach (var w in _widths)
        {
            if (w.EndsWith('*'))
                g.ColumnDefinitions.Add(new ColumnDefinition(w.Length == 1 ? 1 : double.Parse(w[..^1], System.Globalization.CultureInfo.InvariantCulture), GridUnitType.Star));
            else if (w == "auto") g.ColumnDefinitions.Add(new ColumnDefinition(GridLength.Auto));
            else g.ColumnDefinitions.Add(new ColumnDefinition(double.Parse(w, System.Globalization.CultureInfo.InvariantCulture), GridUnitType.Pixel));
        }
        return g;
    }

    /// <summary>Заменить строки. Строка — набор ячеек (строки или готовые элементы).</summary>
    public void SetRows(IEnumerable<Row> rows)
    {
        _rows.Children.Clear();
        var i = 0;
        foreach (var r in rows)
        {
            if (r.Header)
            {
                _rows.Children.Add(new Border { Child = r.Cells[0], Padding = new Thickness(10, 7, 10, 5), Background = Ui.RowAlt });
                i = 0;
                continue;
            }
            var g = MakeGrid();
            for (var c = 0; c < r.Cells.Length && c < _widths.Length; c++)
            {
                var cell = r.Cells[c];
                Grid.SetColumn(cell, c);
                g.Children.Add(cell);
            }
            var b = new Border { Child = g, Padding = new Thickness(10, r.Tall ? 6 : 5), Background = i++ % 2 == 1 ? Ui.RowAlt : Brushes.Transparent };
            if (r.ContextMenu != null) b.ContextMenu = r.ContextMenu;
            if (r.OnDoubleClick != null) b.DoubleTapped += (_, _) => r.OnDoubleClick(b);
            if (r.OnClick != null)
            {
                b.Cursor = new Cursor(StandardCursorType.Hand);
                b.PointerReleased += (_, e) => { if (e.InitialPressMouseButton == MouseButton.Left) r.OnClick(b); };
            }
            _rows.Children.Add(b);
        }
        _empty.IsVisible = _rows.Children.Count == 0 && !string.IsNullOrEmpty(_empty.Text);
    }

    public string EmptyText { set { _empty.Text = value; _empty.IsVisible = _rows.Children.Count == 0 && value.Length > 0; } }

    public sealed class Row(params Control[] cells)
    {
        public Control[] Cells { get; } = cells;
        public ContextMenu? ContextMenu { get; init; }
        public Action<Control>? OnClick { get; init; }
        public Action<Control>? OnDoubleClick { get; init; }
        public bool Tall { get; init; }
        /// <summary>Заголовок группы: первая ячейка на всю ширину таблицы.</summary>
        public bool Header { get; init; }
    }

    public static Control Cell(string text, IBrush? color = null, bool mono = false, FontWeight weight = FontWeight.Normal, double size = 13) =>
        Ui.Text(text, size, color, weight, mono, select: false);

    /// <summary>Две строки в ячейке: основная и подпись.</summary>
    public static Control Cell2(string main, string sub, bool mono = false, IBrush? color = null) =>
        Ui.V(1, Ui.Text(main, 13, color, mono: mono), sub.Length > 0 ? Ui.Text(sub, 11, Ui.Secondary) : null);
}
