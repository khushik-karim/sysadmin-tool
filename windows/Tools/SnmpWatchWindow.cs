using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Material.Icons;
using SysAdminTool.Core;

namespace SysAdminTool.Tools;

/// <summary>Окно «Слежение по порогам» в инструменте SNMP.</summary>
public sealed class SnmpWatchWindow : Window
{
    readonly StackPanel _rows = Ui.V(0);
    readonly Func<SnmpWatch.Device> _draft;

    /// <param name="draft">Новое устройство: то, что введено для опроса.</param>
    public SnmpWatchWindow(Func<SnmpWatch.Device> draft)
    {
        _draft = draft;
        Title = "Слежение по порогам"; Width = 700; SizeToContent = SizeToContent.Height; CanResize = false;
        WindowStartupLocation = WindowStartupLocation.CenterOwner; Background = new SolidColorBrush(Color.Parse("#15191E"));
        var label = Ui.Text("Опрос", 13, Ui.Secondary); label.VerticalAlignment = VerticalAlignment.Center;
        var every = Ui.Combo(SnmpWatch.Schedules.Select(m => m == 1 ? "каждую минуту" : $"каждые {m} минут"), Array.IndexOf(SnmpWatch.Schedules, SnmpWatch.Every), i => SnmpWatch.Every = SnmpWatch.Schedules[i], 160);
        var head = Ui.Headline("Устройства"); head.VerticalAlignment = VerticalAlignment.Center;
        var scroll = Ui.Scroll(_rows); scroll.MaxHeight = 420; scroll.MinHeight = 140;
        var done = Ui.Button("Готово", Close, accent: true); done.HorizontalAlignment = HorizontalAlignment.Right;
        Content = Ui.V(12, Ui.Row(8, head, label, every, Ui.Button("Добавить", () => Edit(null, _draft()), MaterialIconKind.Plus)), scroll,
            Ui.Caption("Опрос идёт, пока программа открыта или работает в фоне. О превышении сообщаем после двух проверок подряд, вторая — через минуту. В тихие часы уведомлений нет. Список, community и пароли SNMPv3 хранятся только на этом компьютере."), done)
            .Also(v => v.Margin = new Thickness(18));
        SnmpWatch.Changed += Render;
        Closed += (_, _) => SnmpWatch.Changed -= Render;
        Render();
    }

    void Render()
    {
        _rows.Children.Clear();
        if (SnmpWatch.List.Count == 0)
            _rows.Children.Add(Ui.Text("Добавьте роутер или коммутатор, и программа сообщит, если порт перегружен, растут ошибки, устройство перегрелось или перестало отвечать.", 13, Ui.Secondary, wrap: true));
        foreach (var d in SnmpWatch.List) _rows.Children.Add(Row(d));
    }

    public static string Summary(SnmpWatch.State? s)
    {
        if (s?.At is not { } at) return "ещё не опрошено";
        var p = new List<string>();
        if (s.Port is { } x) p.Add($"{x.Name} {x.Load.F(0)} %"); else if (!s.Measured) p.Add("нагрузка появится после второго опроса");
        if (s.Temp is { } t) p.Add($"{t.F(0)} °C");
        if (s.Cpu is { } c) p.Add($"процессор {c.F(0)} %");
        return string.Join(" · ", p.Append(at.ToString("HH:mm")));
    }

    Control Row(SnmpWatch.Device d)
    {
        var s = SnmpWatch.StateOf(d);
        var color = !d.On ? Ui.Secondary : d.Active.ContainsKey(SnmpWatch.Silent) || s?.Error != null ? Ui.Red : d.Active.Count > 0 ? Ui.Orange : s?.At != null ? Ui.Green : Ui.Secondary;
        var dot = new Border { Width = 9, Height = 9, CornerRadius = new CornerRadius(5), Background = color, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 5, 0, 0) };
        var text = Ui.V(2, Ui.H(8, Ui.Text(d.Title, 13, weight: FontWeight.SemiBold), d.Name.Length > 0 ? Ui.Text(d.Host, 12, Ui.Secondary, mono: true) : null),
            !d.On ? Ui.Text("не следим", 13, Ui.Secondary) : s?.Error is { } e ? Ui.Text(e, 13, Ui.Red, wrap: true) : Ui.Text(Summary(s), 13, Ui.Secondary));
        foreach (var (_, t) in d.Active.Where(a => a.Key != SnmpWatch.Silent).OrderBy(a => a.Key, StringComparer.Ordinal)) text.Children.Add(Ui.Text(t, 13, Ui.Orange, wrap: true));
        Button Icon(MaterialIconKind k, string tip, Action f, bool on = true)
        {
            var b = new Button { Content = Ui.Icon(k, 16, Ui.Primary), Padding = new Thickness(7, 5), IsEnabled = on };
            b.Click += (_, _) => f(); ToolTip.SetTip(b, tip);
            return b;
        }
        var buttons = Ui.H(4, Icon(MaterialIconKind.Refresh, "Опросить сейчас", () => _ = SnmpWatch.Check(d), !SnmpWatch.Busy(d)),
            Icon(MaterialIconKind.Pencil, "Изменить", () => Edit(d, d)), Icon(MaterialIconKind.TrashCanOutline, "Удалить", () => Ask(d)));
        buttons.VerticalAlignment = VerticalAlignment.Top;
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto"), ColumnSpacing = 10 };
        Control[] cells = [dot, text, buttons];
        for (var i = 0; i < cells.Length; i++) { Grid.SetColumn(cells[i], i); g.Children.Add(cells[i]); }
        return new Border { Child = g, BorderBrush = Ui.CardBorder, BorderThickness = new Thickness(0, 0, 0, 1), Padding = new Thickness(0, 8) };
    }

    static Window Dialog(string title, double width) => new()
    {
        Title = title, Width = width, SizeToContent = SizeToContent.Height, CanResize = false, WindowStartupLocation = WindowStartupLocation.CenterOwner,
        Background = new SolidColorBrush(Color.Parse("#15191E")),
    };

    void Ask(SnmpWatch.Device d)
    {
        var w = Dialog("Удалить устройство", 420);
        var b = Ui.H(8, Ui.Button("Отмена", w.Close), Ui.Button("Удалить", () => { SnmpWatch.Remove(d); w.Close(); }, accent: true)); b.HorizontalAlignment = HorizontalAlignment.Right;
        w.Content = Ui.V(14, Ui.Text($"Удалить «{d.Title}» из слежения?", wrap: true), b).Also(v => v.Margin = new Thickness(18));
        w.ShowDialog(this);
    }

    void Edit(SnmpWatch.Device? old, SnmpWatch.Device d)
    {
        var w = Dialog("Устройство", 460);
        TextBox name = Ui.Field("Коммутатор, 2 этаж", d.Name, mono: false), host = Ui.Field("192.168.1.1", d.Host), comm = Ui.Field("public", d.Community), skip = Ui.Field("ether5, wlan1", d.Skip);
        TextBox load = Ui.Field("0", $"{d.Load}"), errors = Ui.Field("0", $"{d.Errors}"), temp = Ui.Field("0", $"{d.Temp}"), cpu = Ui.Field("0", $"{d.Cpu}");
        var v3 = new SnmpV3Fields(d.V3 ?? new());
        Control? commLine = null, v3Lines = null;
        void ShowVersion(int i) { if (commLine == null || v3Lines == null) return; commLine.IsVisible = i != 0; v3Lines.IsVisible = i == 0; }
        var version = Ui.Combo(["v3", "v2c", "v1"], d.V3 != null ? 0 : d.V2 ? 1 : 2, ShowVersion, 100);
        var on = Ui.Check("Следить", d.On, _ => { });
        var error = Ui.Text("", 13, Ui.Red, wrap: true); error.IsVisible = false;
        static int Num(TextBox t) => string.IsNullOrWhiteSpace(t.Text) ? 0 : int.TryParse(t.Text.Trim(), out var n) ? n : -1;
        void Ok()
        {
            var e = SnmpWatch.Save(old, new SnmpWatch.Device
            {
                Name = name.Text ?? "", Host = host.Text ?? "", Community = comm.Text ?? "", V2 = version.SelectedIndex != 2, V3 = version.SelectedIndex == 0 ? v3.Value : null, On = on.IsChecked == true,
                Load = Num(load), Errors = Num(errors), Temp = Num(temp), Cpu = Num(cpu), Skip = skip.Text ?? "",
            });
            if (e == null) { w.Close(); return; }
            error.Text = e; error.IsVisible = true;
        }
        foreach (var f in new[] { name, host, comm, skip, load, errors, temp, cpu }.Concat(v3.Inputs)) f.OnEnter(Ok);
        static Control Line(string key, Control c) => new Grid { ColumnDefinitions = new("170,*"), Children = { Ui.Text(key, 13, Ui.Secondary).Also(t => t.VerticalAlignment = VerticalAlignment.Center), c.Also(x => Grid.SetColumn(x, 1)) } };
        commLine = Line("Community", comm); v3Lines = v3.Column(Line); ShowVersion(version.SelectedIndex);
        var buttons = Ui.H(8, Ui.Button("Отмена", w.Close), Ui.Button("Сохранить", Ok, accent: true)); buttons.HorizontalAlignment = HorizontalAlignment.Right;
        w.Content = Ui.V(8, Line("Имя", name), Line("Адрес", host), Line("Версия", version), commLine, v3Lines, on,
            Line("Загрузка порта, %", load), Line("Ошибок на порту за час", errors), Line("Температура, °C", temp), Line("Процессор, %", cpu), Line("Кроме портов", skip),
            Ui.Caption("Сообщим, когда значение дойдёт до порога. 0 — не следить. На быстрых портах старых устройств без 64-битных счётчиков загрузку измерить нельзя."), error, buttons)
            .Also(v => v.Margin = new Thickness(18));
        w.ShowDialog(this);
    }
}
