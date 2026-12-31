using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Material.Icons;
using SysAdminTool.Core;

namespace SysAdminTool.Tools;

/// <summary>Список агентов в «Скорости LAN».</summary>
public sealed class LanAgentsCard : UserControl
{
    readonly Func<(string Name, string Host, string Code)> _draft;
    readonly StackPanel _rows = Ui.V(0);
    readonly TextBlock _hint = Ui.Text("Добавьте компьютеры с агентом, чтобы мерить скорость до них одной кнопкой или по расписанию", 13, Ui.Secondary, wrap: true);
    readonly StackPanel _schedule;
    readonly Button _all, _stop;
    readonly Dictionary<string, TextBlock> _live = [];
    string? _shown;

    /// <param name="draft">Что подставить новому агенту: то, что уже введено для замера.</param>
    public LanAgentsCard(Func<(string, string, string)> draft)
    {
        _draft = draft;
        _all = Ui.Button("Измерить все", () => _ = LanAgents.Measure(LanAgents.List), MaterialIconKind.Play);
        _stop = Ui.Button("Стоп", LanAgents.Stop, MaterialIconKind.Stop);
        var every = Ui.Combo(LanAgents.Schedules.Select(Schedule), Array.IndexOf(LanAgents.Schedules, LanAgents.Every), i => LanAgents.Every = LanAgents.Schedules[i], 150);
        var label = Ui.Text("По расписанию", 13, Ui.Secondary); label.VerticalAlignment = VerticalAlignment.Center;
        _schedule = Ui.H(8, label, every);
        _hint.VerticalAlignment = VerticalAlignment.Center;
        var head = Ui.Headline("Агенты"); head.VerticalAlignment = VerticalAlignment.Center;
        var top = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto"), ColumnSpacing = 12 };
        var right = Ui.H(8, _schedule, _all, _stop, Ui.Button("Добавить", () => { var d = _draft(); Edit(null, d.Name, d.Host, d.Code); }, MaterialIconKind.Plus));
        Grid.SetColumn(_hint, 1); Grid.SetColumn(right, 2);
        top.Children.AddRange([head, _hint, right]);
        Content = Ui.CardOf(Ui.V(8, top, _rows));
        LanAgents.Changed += Render;
        Render();
    }

    static string Schedule(int h) => h switch { 0 => "выключено", 1 => "каждый час", 24 => "раз в сутки", _ => $"каждые {h} ч" };

    /// <summary>Во время замера меняется только скорость: строки не пересоздаём, иначе закрывались бы меню и подсказки.</summary>
    public void Render()
    {
        var state = string.Join("|", LanAgents.List.Select(a => $"{a.Id}{a.Title}{a.Host}{a.Low}{a.Auto}{LanAgents.Problem(a) ?? "?"}{LanAgents.Last(a)?.Time}{LanAgents.Points(a).Count}")) + LanAgents.Current + LanAgents.Busy + LanAgents.Manual + LanAgents.Every;
        if (LanAgents.Current is { } id && _live.TryGetValue(id, out var t)) t.Text = LanAgents.Live is { } v ? $"{LanAgents.Speed(v)} Мбит/с" : "подключаюсь…";
        if (state == _shown) return;
        _shown = state;
        var any = LanAgents.List.Count > 0;
        _hint.IsVisible = !any; _schedule.IsVisible = any;
        _all.IsVisible = any && !LanAgents.Busy; _all.IsEnabled = !LanAgents.Manual; _stop.IsVisible = LanAgents.Busy;
        _rows.Children.Clear(); _live.Clear();
        foreach (var a in LanAgents.List) _rows.Children.Add(Row(a));
        _rows.IsVisible = any;
    }

    Control Row(LanAgents.Agent a)
    {
        var p = LanAgents.Last(a); var link = LanAgents.Problem(a); var now = LanAgents.Current == a.Id;
        var dot = new Border { Width = 9, Height = 9, CornerRadius = new CornerRadius(5), VerticalAlignment = VerticalAlignment.Center, Background = link == null ? Ui.Secondary : link.Length == 0 ? Ui.Green : Ui.Red };
        ToolTip.SetTip(dot, link == null ? "Ещё не проверен" : link.Length == 0 ? "На связи" : link);
        var name = Ui.V(1, Ui.Text(a.Title), Ui.Text(a.Host, 11, Ui.Secondary, mono: true));
        Control value;
        if (now) { var live = Ui.Text("подключаюсь…", 13, Ui.Secondary); _live[a.Id] = live; value = live; }
        else if (p == null && string.IsNullOrEmpty(a.Code)) value = Ui.Text("нужен код доступа", 13, Ui.Orange);
        else if (p == null) value = Ui.Text("замеров нет", 13, Ui.Secondary);
        else
        {
            var color = p.Error != null ? Ui.Red : p.Low ? Ui.Orange : Ui.Primary;
            var main = Ui.Text(p.Error ?? $"↓ {LanAgents.Speed(p.Down)}  ↑ {LanAgents.Speed(p.Up)} Мбит/с", 13, color);
            main.TextTrimming = TextTrimming.CharacterEllipsis;
            if (p.Error != null) ToolTip.SetTip(main, p.Error);
            var note = p.Date.ToString(p.Date.Date == DateTime.Today ? "HH:mm" : "dd.MM.yyyy HH:mm");
            if (p.Low && LanAgents.Usual(LanAgents.Points(a), a.BaseFrom) is { } b) note += $" · обычно ↓ {LanAgents.Speed(b.Down)} ↑ {LanAgents.Speed(b.Up)}";
            else if (!a.Auto && LanAgents.Every > 0) note += " · без расписания";
            var sub = Ui.Text(note, 11, p.Low ? Ui.Orange : Ui.Secondary);
            main.HorizontalAlignment = sub.HorizontalAlignment = HorizontalAlignment.Right;
            value = Ui.V(1, main, sub);
        }
        value.HorizontalAlignment = HorizontalAlignment.Right;
        Button Icon(MaterialIconKind k, string tip, Action f, bool on)
        {
            var b = new Button { Content = Ui.Icon(k, 16, Ui.Primary), Padding = new Thickness(7, 5), IsEnabled = on };
            b.Click += (_, _) => f(); ToolTip.SetTip(b, tip);
            return b;
        }
        var more = Icon(MaterialIconKind.DotsHorizontal, "Ещё", () => { }, !now);
        var menu = new MenuFlyout();
        void Item(string text, Action f) { var m = new MenuItem { Header = text }; m.Click += (_, _) => f(); menu.Items.Add(m); }
        Item("Изменить…", () => Edit(a, a.Name, a.Host, a.Code));
        if (a.Low) Item("Считать эту скорость обычной", () => LanAgents.AcceptAsNormal(a));
        Item("Удалить…", () => Remove(a));
        more.Flyout = menu;
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,Auto,*,Auto"), ColumnSpacing = 10 };
        var buttons = Ui.H(4, Icon(MaterialIconKind.Play, "Измерить", () => _ = LanAgents.Measure([a]), !LanAgents.Busy && !LanAgents.Manual && !string.IsNullOrEmpty(a.Code)), Icon(MaterialIconKind.ChartLine, "История", () => History(a), p != null), more);
        Control[] cells = [dot, name, value, buttons];
        for (var i = 0; i < cells.Length; i++) { Grid.SetColumn(cells[i], i); cells[i].VerticalAlignment = VerticalAlignment.Center; g.Children.Add(cells[i]); }
        return new Border { Child = g, BorderBrush = Ui.CardBorder, BorderThickness = new Thickness(0, 1, 0, 0), Padding = new Thickness(0, 7) };
    }

    static Window Dialog(string title, double width) => new()
    {
        Title = title, Width = width, SizeToContent = SizeToContent.Height, CanResize = false, WindowStartupLocation = WindowStartupLocation.CenterOwner,
        Background = new SolidColorBrush(Color.Parse("#15191E")),
    };

    void Show(Window w, StackPanel body)
    {
        body.Margin = new Thickness(18); w.Content = body;
        if ((TopLevel.GetTopLevel(this) as Window ?? MainWindow.Instance) is { } o) w.ShowDialog(o); else w.Show();
    }

    static StackPanel Buttons(params Button[] b) { var p = Ui.H(8, b); p.HorizontalAlignment = HorizontalAlignment.Right; return p; }

    void Edit(LanAgents.Agent? a, string name, string host, string code)
    {
        var w = Dialog("Агент", 420);
        TextBox n = Ui.Field("Файловый сервер", name, mono: false), h = Ui.Field("192.168.1.20", host), c = Ui.Field("Код, который показал агент", code);
        var auto = Ui.Check("Мерить по расписанию", a?.Auto ?? true, _ => { });
        var error = Ui.Text("", 13, Ui.Red, wrap: true); error.IsVisible = false;
        void Ok()
        {
            var e = LanAgents.Save(a, n.Text ?? "", h.Text ?? "", c.Text ?? "", auto.IsChecked == true);
            if (e == null) { w.Close(); return; }
            error.Text = e; error.IsVisible = true;
        }
        foreach (var f in new[] { n, h, c }) f.OnEnter(Ok);
        Show(w, Ui.V(10, Ui.Caption("Имя"), n, Ui.Caption("Адрес"), h, Ui.Caption("Код доступа"), c, auto, error, Buttons(Ui.Button("Отмена", w.Close), Ui.Button("Сохранить", Ok, accent: true))));
    }

    void Remove(LanAgents.Agent a)
    {
        var w = Dialog("Удалить агента", 420);
        Show(w, Ui.V(14, Ui.Text($"Удалить «{a.Title}» из списка? Удалится и история замеров. Сам агент на том компьютере останется.", wrap: true),
            Buttons(Ui.Button("Отмена", w.Close), Ui.Button("Удалить", () => { LanAgents.Remove(a); w.Close(); }, accent: true))));
    }

    void History(LanAgents.Agent a)
    {
        var w = Dialog(a.Title, 680);
        var all = LanAgents.Points(a).ToList(); var ok = all.Where(p => p.Error == null).TakeLast(200).ToList();
        var chart = new LineChart { Height = 170, MinTop = 10, Capacity = Math.Max(10, ok.Count) };
        chart.Set(new LineChart.Series("down", Ui.Accent, ok.Select(p => p.Down).ToList()), new LineChart.Series("up", Ui.Purple, ok.Select(p => p.Up).ToList()));
        var table = new Table(["Время", "Приём", "Передача", "Задержка", "Примечание"], ["130", "70", "80", "80", "*"]);
        table.SetRows(all.AsEnumerable().Reverse().Take(200).Select(p =>
        {
            var c = p.Low ? Ui.Orange : null;
            var note = Table.Cell(p.Error ?? (p.Low ? "ниже обычной" : ""), Ui.Secondary);
            if (p.Error != null) ToolTip.SetTip(note, p.Error);
            return new Table.Row(Table.Cell(p.Date.ToString("dd.MM.yyyy HH:mm")), Table.Cell(LanAgents.Speed(p.Down), c), Table.Cell(LanAgents.Speed(p.Up), c), Table.Cell(R.Ms(p.Ping)), note);
        }));
        var usual = LanAgents.Usual(all, a.BaseFrom) is { } b ? $"Обычная скорость: приём {LanAgents.Speed(b.Down)}, передача {LanAgents.Speed(b.Up)} Мбит/с" : "Обычная скорость станет известна после трёх удачных замеров";
        var scroll = Ui.Scroll(table); scroll.MaxHeight = 260;
        Show(w, Ui.V(12, Ui.Text(usual, 13, Ui.Secondary), chart, Ui.H(16, Ui.Text("● приём", 12, Ui.Accent), Ui.Text("● передача", 12, Ui.Purple), Ui.Text("по замерам, последние справа", 12, Ui.Secondary)),
            scroll, Buttons(Ui.Button("Готово", w.Close, accent: true))));
    }
}
