using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Material.Icons;
using SysAdminTool.Core;

namespace SysAdminTool.Tools;

/// <summary>План IP-адресов: сетка подсети с занятыми, свободными и закреплёнными адресами.</summary>
public sealed class IPPlanTool : ToolView
{
    static readonly Color Blue = Ui.AccentColor, Gray = Color.Parse("#7C8796");

    readonly TextBox _subnet = Ui.Field("192.168.1.0/24", IPPlan.Subnet, 170), _from = Ui.Field("первый", "", 130), _to = Ui.Field("последний", "", 130);
    readonly Ui.RunButton _run;
    readonly TextBlock _error = Ui.Text("", 13, Ui.Red, wrap: true), _empty = Ui.Text("Таких адресов нет", 13, Ui.Secondary);
    readonly StatCard _busy = new("Заняты"), _free = new("Свободны"), _reserved = new("В резерве"), _stale = new("Давно молчат");
    readonly Button _first;
    readonly StackPanel _grid = Ui.V(10);
    readonly Table _table = new(["IP-адрес", "Состояние", "Имя", "MAC", "Последний ответ", "Заметка"], ["130", "130", "*", "135", "110", "*"]);
    readonly ScrollViewer _scroll;
    readonly Control _legend;
    int _filter;
    bool _list = Prefs.Bool("ipplan.list"), _filling;
    DateTime _drawn;
    IPPlan.Row? _next;
    LanTool? _lan;

    LanTool Lan
    {
        get
        {
            if (_lan != null) return _lan;
            _lan = MainWindow.Instance!.Get<LanTool>();
            // Во время сканирования список меняется часто, а в сетке до тысячи клеток.
            _lan.Changed += () => { if (!_lan.Scanning || (DateTime.UtcNow - _drawn).TotalSeconds > 1) Render(); };
            return _lan;
        }
    }

    public IPPlanTool()
    {
        _run = new Ui.RunButton("Сканировать", "Стоп", Scan, () => Lan.Stop());
        _subnet.OnEnter(Scan);
        _subnet.TextChanged += (_, _) => { IPPlan.Subnet = _subnet.Text ?? ""; LoadPool(); Render(); };
        _from.TextChanged += (_, _) => SavePool();
        _to.TextChanged += (_, _) => SavePool();
        _first = Ui.Button("", () => { if (_next is { } x) Edit(x); });
        ToolTip.SetTip(_first, "Закрепить этот адрес. Диапазон DHCP пропущен.");
        var dhcp = Ui.Caption("DHCP");
        ToolTip.SetTip(dhcp, "Адреса, которые роутер раздаёт сам. Закреплять их вручную не стоит: роутер может выдать их кому-то ещё.");
        _scroll = Ui.Scroll(_grid);
        _legend = Legend();
        var top = Ui.V(12, Ui.Wrap(10, Ui.H(10, Ui.Caption("Подсеть"), _subnet), _run, Ui.H(10, dhcp, _from, _to)), _error,
            Ui.Columns(8, _busy, _free, _reserved, _stale),
            Ui.Wrap(12, new Ui.Segmented(IPPlan.Filters, 0, i => { _filter = i; Render(); }), new Ui.Segmented(["Сетка", "Список"], _list ? 1 : 0, i => { _list = i == 1; Prefs.SetBool("ipplan.list", _list); Render(); }), _first),
            _legend, _empty);
        top.Margin = new Thickness(0, 0, 0, 12);
        DockPanel.SetDock(top, Dock.Top);
        var hint = Ui.Caption($"Программа запоминает, кто отвечал, при каждом сканировании здесь и в сканере LAN. «Давно молчит» — не отвечал больше {IPPlan.StaleDays} дней. «Свободен» — ещё ни разу не отвечал: выключенное устройство, которое программа не видела, сюда тоже попадёт. Некоторые устройства не отвечают на проверку, их адреса лучше закрепить.");
        hint.Margin = new Thickness(0, 10, 0, 0);
        DockPanel.SetDock(hint, Dock.Bottom);
        Content = new DockPanel { Children = { top, hint, new Panel { Children = { _scroll, _table } } } };
        IPPlan.Changed += Render;
    }

    public override void Shown()
    {
        if (string.IsNullOrWhiteSpace(_subnet.Text)) { Lan.Shown(); _subnet.Text = Lan.Subnet; }
        LoadPool();
        Render();
    }

    void Scan()
    {
        if (IPPlan.Parse(_subnet.Text) is not { } n || Lan.Scanning) return;
        Lan.Scan(n.Key);
        Render();
    }

    void LoadPool()
    {
        _filling = true;
        var p = IPPlan.Parse(_subnet.Text) is { } n ? IPPlan.PoolOf(n) : null;
        _from.Text = p is { } a ? IPv4.Str(a.From) : "";
        _to.Text = p is { } b ? IPv4.Str(b.To) : "";
        _filling = false;
    }

    string? _poolError;
    /// <summary>Пока адреса дописывают, об ошибке молчим.</summary>
    void SavePool()
    {
        if (_filling || IPPlan.Parse(_subnet.Text) is not { } n) return;
        string f = (_from.Text ?? "").Trim(), t = (_to.Text ?? "").Trim();
        _poolError = null;
        if ((f + t).Length == 0 || (IPv4.Parse(f) != null && IPv4.Parse(t) != null)) _poolError = IPPlan.SetPool(n, f, t);
        Render();
    }

    List<IPPlan.Row> Rows(IPPlan.Net n) => IPPlan.Rows(n, Lan.Hosts.Select(h => h.Ip).ToHashSet(), Lan.Label);

    static Color ColorOf(IPPlan.State s) => s switch
    {
        IPPlan.State.Online => Color.Parse("#3FCF6E"), IPPlan.State.Offline => Blue, IPPlan.State.Stale => Color.Parse("#FFA23A"), IPPlan.State.Reserved => Color.Parse("#C969F5"), _ => Gray,
    };
    static IBrush Fill(IPPlan.State s) => new SolidColorBrush(ColorOf(s), s == IPPlan.State.Service ? 0.05 : s == IPPlan.State.Free ? 0.16 : 0.42);

    static Control Legend()
    {
        var p = new WrapPanel { Orientation = Orientation.Horizontal };
        void Add(Control c) { c.Margin = new Thickness(0, 0, 16, 0); p.Children.Add(c); }
        foreach (var s in Enum.GetValues<IPPlan.State>().Where(s => s != IPPlan.State.Service))
            Add(Ui.H(5, new Border { Width = 14, Height = 14, CornerRadius = new CornerRadius(3), Background = Fill(s) }, Ui.Text(IPPlan.Title(s), 12, Ui.Secondary)));
        Add(Ui.H(5, Ui.Icon(MaterialIconKind.Lock, 12, Ui.Secondary), Ui.Text("закреплён", 12, Ui.Secondary)));
        Add(Ui.H(5, new Border { Width = 14, Height = 14, CornerRadius = new CornerRadius(3), BorderBrush = Ui.Secondary, BorderThickness = new Thickness(1) }, Ui.Text("DHCP", 12, Ui.Secondary)));
        return p;
    }

    void Render()
    {
        _drawn = DateTime.UtcNow;
        if (MainWindow.Instance == null) return;
        _run.SetRunning(Lan.Scanning);
        var net = IPPlan.Parse(_subnet.Text);
        _error.Text = net == null && !string.IsNullOrWhiteSpace(_subnet.Text) ? "Подсеть от /22 до /30, например 192.168.1.0/24" : _poolError ?? "";
        _error.IsVisible = _error.Text.Length > 0;
        var all = net == null ? [] : Rows(net);
        _busy.Set($"{all.Count(r => r.Busy)}");
        _free.Set($"{all.Count(r => r.State == IPPlan.State.Free)}", Ui.Green);
        _reserved.Set($"{all.Count(r => r.Reserved)}", Ui.Purple);
        var stale = all.Count(r => r.State == IPPlan.State.Stale);
        _stale.Set($"{stale}", stale > 0 ? Ui.Orange : null);
        _next = IPPlan.Entries.Count == 0 ? null : IPPlan.FirstFree(all);
        _first.IsVisible = _next != null;
        _first.Content = $"Первый свободный: {_next?.Ip}";
        var shown = all.Where(r => r.Passes(_filter) && !(_list && r.State == IPPlan.State.Service)).ToList();
        _empty.IsVisible = net != null && shown.Count == 0;
        _scroll.IsVisible = _legend.IsVisible = !_list;
        _table.IsVisible = _list && shown.Count > 0;
        _grid.Children.Clear();
        _table.SetRows(_list ? shown.Select(Line) : []);
        if (_list) return;
        var blocks = shown.GroupBy(r => r.Address >> 8).ToList();
        foreach (var b in blocks)
        {
            if (blocks.Count > 1) _grid.Children.Add(Ui.Text($"{IPv4.Str(b.Key << 8)}/24", 13, Ui.Secondary, mono: true));
            var wrap = new WrapPanel { Orientation = Orientation.Horizontal };
            foreach (var r in b) wrap.Children.Add(Cell(r));
            _grid.Children.Add(wrap);
        }
    }

    static string Hint(IPPlan.Row x) => string.Join("\n", new[]
    {
        $"{x.Ip}: {IPPlan.Title(x.State)}", x.Name, x.Reserved && x.State != IPPlan.State.Reserved ? "адрес закреплён" : "", x.Conflict ? "отвечает другое устройство" : "",
        x.Dhcp ? "из диапазона DHCP" : "", x.Entry?.Last is { } t ? $"последний ответ {Fmt.DateTimeShort(t)}" : "", x.Entry?.Note ?? "",
    }.Where(s => s.Length > 0));

    Control Cell(IPPlan.Row x)
    {
        var service = x.State == IPPlan.State.Service;
        var text = Ui.Text($"{x.Address & 255}", 13, x.State == IPPlan.State.Free || service ? Ui.Secondary : Ui.Primary, x.Busy ? FontWeight.SemiBold : FontWeight.Normal, mono: true);
        text.HorizontalAlignment = HorizontalAlignment.Center;
        var panel = new Panel { Children = { text } };
        if (x.Reserved) panel.Children.Add(Ui.Icon(MaterialIconKind.Lock, 9, Ui.Primary).Also(i => { i.HorizontalAlignment = HorizontalAlignment.Right; i.VerticalAlignment = VerticalAlignment.Top; i.Margin = new Thickness(0, 2, 2, 0); }));
        var b = new Border
        {
            Width = 48, Height = 30, Margin = new Thickness(0, 0, 5, 5), CornerRadius = new CornerRadius(6), Background = Fill(x.State), Child = panel,
            BorderThickness = new Thickness(x.Conflict ? 2 : 1), BorderBrush = x.Conflict ? Ui.Red : x.Dhcp ? Ui.Secondary : Brushes.Transparent,
        };
        ToolTip.SetTip(b, Hint(x));
        if (service) return b;
        b.Cursor = new Cursor(StandardCursorType.Hand);
        b.PointerReleased += (_, e) => { if (e.InitialPressMouseButton == MouseButton.Left) Edit(x); };
        b.ContextMenu = Menu(x);
        return b;
    }

    ContextMenu Menu(IPPlan.Row x)
    {
        ContextMenu m;
        if (x.Busy) m = ToolRouter.DeviceMenu(this, x.Ip, x.Entry?.Mac, x.Name.Length > 0 ? x.Name : null);
        else
        {
            m = new ContextMenu();
            var copy = new MenuItem { Header = "Скопировать IP" };
            copy.Click += (_, _) => Ui.Copy(this, x.Ip);
            m.Items.Add(copy);
        }
        var edit = new MenuItem { Header = x.Reserved ? "Изменить…" : "Закрепить или подписать…", Icon = Ui.Icon(MaterialIconKind.Pencil, 16) };
        edit.Click += (_, _) => Edit(x);
        m.Items.Insert(0, edit);
        m.Items.Insert(1, new Separator());
        return m;
    }

    Table.Row Line(IPPlan.Row x) => new(
        Ui.H(6, Ui.Text("●", 11, new SolidColorBrush(ColorOf(x.State))), Ui.Text(x.Ip, 13, mono: true), x.Reserved ? Ui.Icon(MaterialIconKind.Lock, 12, Ui.Secondary) : null),
        Table.Cell(x.Conflict ? "чужое устройство" : IPPlan.Title(x.State), x.Conflict ? Ui.Red : x.State == IPPlan.State.Free ? Ui.Secondary : null),
        Table.Cell(x.Name), Table.Cell(x.Entry?.Mac ?? x.Entry?.Owner ?? "", mono: true, size: 12),
        Table.Cell(x.Entry?.Last is { } t ? Fmt.DateTimeShort(t) : "", Ui.Secondary), Table.Cell(x.Entry?.Note ?? "", Ui.Secondary))
    { OnDoubleClick = _ => Edit(x), ContextMenu = Menu(x) };

    /// <summary>Один адрес: закрепить, подписать, забыть.</summary>
    void Edit(IPPlan.Row x)
    {
        var e = x.Entry;
        var w = new Window
        {
            Title = x.Ip, Width = 520, SizeToContent = SizeToContent.Height, CanResize = false, WindowStartupLocation = WindowStartupLocation.CenterOwner,
            Background = new SolidColorBrush(Color.Parse("#15191E")),
        };
        Control Field(string key, Control c) => new Grid { ColumnDefinitions = new("110,*"), Children = { Ui.Text(key, 13, Ui.Secondary), c.Also(v => Grid.SetColumn(v, 1)) } };
        var name = Ui.Field("например, Принтер бухгалтерии", e?.Name ?? "", mono: false); name.MaxLength = 80;
        var owner = Ui.Field("необязательно: aa:bb:cc:dd:ee:ff", e?.Owner ?? (e?.Reserved == true ? "" : e?.Mac ?? ""));
        var note = new TextBox { Text = e?.Note ?? "", Watermark = "где стоит, кто отвечает…", AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, MinHeight = 60, MaxHeight = 130, MaxLength = 500 };
        var ownerLine = Field("За MAC", owner);
        var warn = Ui.Text("Адрес внутри диапазона DHCP: роутер может выдать его другому устройству. Закрепите его и в настройках роутера.", 13, Ui.Orange, wrap: true);
        void Toggle(bool v) { ownerLine.IsVisible = v; warn.IsVisible = v && x.Dhcp; }
        // Свободный адрес открывают, чтобы закрепить.
        var on = e?.Reserved ?? true;
        var reserved = Ui.Check("Закрепить адрес", on, Toggle);
        Toggle(on);
        var error = Ui.Text("", 13, Ui.Red, wrap: true); error.IsVisible = false;
        void Ok()
        {
            var problem = IPPlan.Save(x.Ip, reserved.IsChecked == true, name.Text, note.Text, owner.Text);
            if (problem == null) { w.Close(); return; }
            error.Text = problem; error.IsVisible = true;
        }
        name.OnEnter(Ok); owner.OnEnter(Ok);
        var buttons = Ui.H(8, e != null ? Ui.Button("Забыть адрес", () => { IPPlan.Forget(x.Ip); w.Close(); }) : null, Ui.Button("Отмена", w.Close), Ui.Button("Сохранить", Ok, accent: true));
        buttons.HorizontalAlignment = HorizontalAlignment.Right;
        w.Content = Ui.V(10, Ui.Text($"{x.Ip}: {IPPlan.Title(x.State)}", 16, weight: FontWeight.SemiBold, select: true),
            e?.Last is { } t ? Ui.Kv("Последний ответ", Fmt.DateTimeShort(t), 130, mono: false) : null, e?.Host is { } h ? Ui.Kv("Имя в сети", h, 130, mono: false) : null,
            e?.Mac is { } m ? Ui.Kv("MAC", m + (Oui.Describe(m) is { Length: > 0 } v ? $" · {v}" : ""), 130) : null,
            x.Conflict ? Ui.Text($"Адрес закреплён за {e!.Owner}, а отвечает другое устройство.", 13, Ui.Red, wrap: true) : null,
            reserved, Field("Имя", name), ownerLine, Field("Заметка", note), warn,
            Ui.Caption("Это пометка в плане, настройки роутера она не меняет. Если указать MAC, программа покажет, когда адрес занял кто-то другой."), error, buttons).Also(v => v.Margin = new Thickness(18));
        if ((TopLevel.GetTopLevel(this) as Window ?? MainWindow.Instance) is { } o) w.ShowDialog(o); else w.Show();
    }

    public override RichReport? Rich() => IPPlan.Parse(_subnet.Text) is { } n && IPPlan.Entries.Count > 0 ? IPPlan.Report(n, Rows(n)) : null;
}
