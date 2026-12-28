using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Templates;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform.Storage;
using Avalonia.Styling;
using Material.Icons;
using SysAdminTool.Core;

namespace SysAdminTool.Tools;

/// <summary>Копии конфигураций: устройства, версии и что изменилось.</summary>
public sealed class ConfigTool : ToolView
{
    readonly Button _all;
    readonly Table _table = new(["Устройство", "Тип", "Изменено", "Версий", "Состояние", ""], ["*", "95", "120", "52", "1.4*", "96"],
        "Добавьте роутер или коммутатор с включённым SSH. Лучше завести на нём отдельного пользователя только с правом чтения.");
    readonly ListBox _versions = new() { Width = 165, Background = Ui.CardBg, CornerRadius = new CornerRadius(8) };
    readonly ListBox _lines = new() { Background = Ui.ConsoleBg, CornerRadius = new CornerRadius(8), Padding = new Thickness(4) };
    readonly TextBlock _summary = Ui.Text("", 13, Ui.Secondary);
    readonly Button _copy, _save;
    readonly Grid _history;
    readonly TextBox _query = Ui.Field("Найти во всех настройках", mono: false).Also(t => t.Width = 215);
    readonly CheckBox _word;
    readonly ComboBox _modes, _partner = new() { Width = 170 };
    readonly Button _back;
    readonly TextBlock _found = Ui.Text("", 13, Ui.Secondary);
    readonly ListBox _hits = new() { Background = Ui.CardBg, CornerRadius = new CornerRadius(8) };
    readonly DockPanel _results;
    string? _device, _other;
    ConfigWatch.Version? _version;
    /// <summary>0 — изменения, 1 — целиком, 2 — сравнение с другим устройством.</summary>
    int _mode;
    /// <summary>_opened — открыта найденная строка: результаты ждут под кнопкой «К результатам».</summary>
    bool _filling, _opened;
    CancellationTokenSource? _search;
    List<ConfigWatch.Device> _partners = [];
    sealed record Hit(ConfigWatch.Device Device, ConfigSearch.Entry Entry);
    public const int MaxHits = 500;
    bool Searching => !string.IsNullOrWhiteSpace(_query.Text);

    public ConfigTool()
    {
        _word = Ui.Check("Слово целиком", Prefs.Bool("configs.word"), v => { Prefs.SetBool("configs.word", v); _ = Search(0); });
        ToolTip.SetTip(_word, "Только целые слова и адреса: 192.168.1.1 не найдёт 192.168.1.10");
        _query.TextChanged += (_, _) => { _opened = false; _ = Search(250); };
        _all = Ui.Button("Снять все сейчас", () => _ = ConfigWatch.CheckAll(), MaterialIconKind.Download, accent: true);
        var every = Ui.Combo(ConfigWatch.Schedules.Select(ConfigWatch.Title), Array.IndexOf(ConfigWatch.Schedules, ConfigWatch.Every), i => ConfigWatch.Every = ConfigWatch.Schedules[i], 165);
        var label = Ui.Text("Снимать"); label.VerticalAlignment = VerticalAlignment.Center;
        var top = Ui.H(8, Ui.Button("Добавить", () => Edit(null), MaterialIconKind.Plus), _all, label, every, _query, _word);
        top.Margin = new Thickness(0, 0, 0, 12);
        DockPanel.SetDock(top, Dock.Top);
        var hint = Ui.Caption("Копии хранятся только на этом компьютере, в папке вашей учётной записи; пароли зашифрованы ключом Windows. В «Резервную копию» они не входят. В настройках бывают пароли: не пересылайте их без проверки.");
        hint.Margin = new Thickness(0, 10, 0, 0);
        DockPanel.SetDock(hint, Dock.Bottom);

        _versions.ItemTemplate = new FuncDataTemplate<ConfigWatch.Version>((v, _) => Ui.Text(v == null ? "" : Time(v.Date)));
        _versions.SelectionChanged += (_, _) => { if (!_filling && _versions.SelectedItem is ConfigWatch.Version v) { _version = v; Show(); } };
        _lines.ItemTemplate = new FuncDataTemplate<ConfigText.Line>((l, _) => l == null ? null : new TextBlock
        {
            Text = l.Kind switch { ConfigText.Kind.Add => "+ ", ConfigText.Kind.Del => "− ", ConfigText.Kind.Gap => "", _ => "  " } + l.Text, FontFamily = Ui.Mono, FontSize = 12.5,
            Foreground = l.Kind switch { ConfigText.Kind.Add => Ui.Green, ConfigText.Kind.Del => Ui.Red, ConfigText.Kind.Gap => Ui.Secondary, _ => Ui.Primary },
        });
        // Строки текста стоят плотно, без отступов списка.
        _lines.Styles.Add(new Style(x => x.OfType<ListBoxItem>()) { Setters = { new Setter(PaddingProperty, new Thickness(6, 1)), new Setter(MinHeightProperty, 0.0) } });
        ScrollViewer.SetHorizontalScrollBarVisibility(_lines, Avalonia.Controls.Primitives.ScrollBarVisibility.Auto);
        _copy = Ui.CopyButton(() => _version is { } v ? ConfigWatch.Text(v) : "");
        _save = Ui.Button("Сохранить…", SaveFile);
        _modes = Ui.Combo(["Изменения", "Целиком", "С другим"], 0, i => { _mode = i; Show(); }, 125);
        _partner.PlaceholderText = "Выберите устройство";
        _partner.SelectionChanged += (_, _) => { if (!_filling && _partner.SelectedIndex >= 0) { _other = _partners[_partner.SelectedIndex].Id; Show(); } };
        _back = Ui.Button("К результатам", () => { _opened = false; Panes(); }, MaterialIconKind.ChevronLeft);
        _summary.VerticalAlignment = VerticalAlignment.Center; _summary.TextTrimming = TextTrimming.CharacterEllipsis;
        var bar = Ui.Row(8, _summary, _back, _partner, _modes, _copy, _save);
        bar.Margin = new Thickness(0, 0, 0, 8);
        DockPanel.SetDock(bar, Dock.Top);
        var right = new DockPanel { Children = { bar, _lines } };
        Grid.SetColumn(right, 1);
        _history = new Grid { ColumnDefinitions = new("Auto,*"), ColumnSpacing = 12, Margin = new Thickness(0, 12, 0, 0), Children = { _versions, right } };
        Grid.SetRow(_history, 1);
        _hits.ItemTemplate = new FuncDataTemplate<Hit>((h, _) =>
        {
            if (h == null) return null;
            var text = Ui.Text(h.Entry.Text, 12.5); text.FontFamily = Ui.Mono; text.TextTrimming = TextTrimming.CharacterEllipsis;
            var where = Ui.Text(h.Entry.Section, 11.5, Ui.Secondary); where.TextTrimming = TextTrimming.CharacterEllipsis; where.IsVisible = h.Entry.Section.Length > 0;
            var name = Ui.Text(h.Device.Title, 13); name.TextTrimming = TextTrimming.CharacterEllipsis;
            var n = Ui.Text($"{h.Entry.N}", 12.5, Ui.Secondary); n.HorizontalAlignment = HorizontalAlignment.Right;
            var g = new Grid { ColumnDefinitions = new("150,46,*"), ColumnSpacing = 10 };
            Control[] cells = [name, n, Ui.V(1, where, text)];
            for (var i = 0; i < cells.Length; i++) { Grid.SetColumn(cells[i], i); g.Children.Add(cells[i]); }
            return g;
        });
        _hits.Styles.Add(new Style(x => x.OfType<ListBoxItem>()) { Setters = { new Setter(PaddingProperty, new Thickness(10, 4)), new Setter(MinHeightProperty, 0.0) } });
        _hits.SelectionChanged += (_, _) => { if (_hits.SelectedItem is Hit h) { _hits.SelectedItem = null; Go(h); } };
        _found.Margin = new Thickness(0, 0, 0, 8); DockPanel.SetDock(_found, Dock.Top);
        _results = new DockPanel { Margin = new Thickness(0, 12, 0, 0), Children = { _found, _hits } };
        Grid.SetRow(_results, 1);
        Content = new DockPanel { Children = { top, hint, new Grid { RowDefinitions = new("2*,3*"), Children = { _table, _history, _results } } } };
        ConfigWatch.Changed += () => { Render(); if (Searching) _ = Search(0); };
        Render();
    }

    static string Time(DateTime utc) => DateTime.SpecifyKind(utc, DateTimeKind.Utc).ToLocalTime().ToString("dd'.'MM'.'yyyy HH':'mm");

    void Render()
    {
        if (!ConfigWatch.List.Any(d => d.Id == _device)) { _device = ConfigWatch.List.FirstOrDefault()?.Id; _version = null; }
        _all.IsEnabled = ConfigWatch.List.Count > 0 && !ConfigWatch.AnyBusy;
        _query.IsVisible = _word.IsVisible = ConfigWatch.List.Count > 0;
        Panes();
        _table.SetRows(ConfigWatch.List.ToList().Select(d =>
        {
            Button Act(MaterialIconKind k, string tip, Action a)
            {
                var b = new Button { Content = Ui.Icon(k, 15, Ui.Secondary), Background = Brushes.Transparent, Padding = new Thickness(4) };
                ToolTip.SetTip(b, tip);
                b.Click += (_, _) => a();
                return b;
            }
            var l = ConfigWatch.Versions(d.Id);
            var sel = d.Id == _device;
            var name = d.Name.Length > 0 ? Table.Cell2(d.Name, d.Host, color: sel ? Ui.Accent : null) : Table.Cell(d.Host, sel ? Ui.Accent : null, mono: true);
            return new Table.Row(name, Table.Cell(d.Kind.Title), Table.Cell(l.Count > 0 ? Time(l[0].Date) : "—"), Table.Cell($"{l.Count}"), State(d),
                Ui.H(2, Act(MaterialIconKind.Download, "Снять настройки сейчас", () => _ = ConfigWatch.Check(d)), Act(MaterialIconKind.PencilOutline, "Изменить", () => Edit(d)), Act(MaterialIconKind.TrashCanOutline, "Удалить", () => Delete(d))))
            { Tall = true, OnClick = _ => { _device = d.Id; _version = null; Render(); } };
        }));
        var list = _device == null ? [] : ConfigWatch.Versions(_device);
        if (_version == null || !list.Contains(_version)) _version = list.FirstOrDefault();
        _filling = true;
        _versions.ItemsSource = list.ToList();
        _versions.SelectedItem = _version;
        _filling = false;
        Show();
    }

    void Panes()
    {
        var results = Searching && !_opened;
        _results.IsVisible = results && ConfigWatch.List.Count > 0; _history.IsVisible = !results && ConfigWatch.List.Count > 0; _back.IsVisible = Searching;
    }

    async Task Search(int delay)
    {
        _search?.Cancel(); var cts = _search = new CancellationTokenSource();
        Panes();
        if (!Searching) { _hits.ItemsSource = null; return; }
        try
        {
            await Task.Delay(delay, cts.Token);
            string q = _query.Text!; var word = _word.IsChecked == true;
            var list = ConfigWatch.List.Select(d => (d, v: ConfigWatch.Versions(d.Id).FirstOrDefault())).Where(x => x.v != null).ToList();
            var hits = await Task.Run(() => list.SelectMany(x => { var t = ConfigWatch.Text(x.v!); return ConfigSearch.Find(q, word, ConfigSearch.Entries(ConfigSearch.Kind(x.d.Kind.Id, t), t)).Select(e => new Hit(x.d, e)); }).ToList());
            if (cts.IsCancellationRequested) return;
            _hits.ItemsSource = hits.Take(MaxHits).ToList();
            _found.Text = hits.Count == 0 ? "Ничего не найдено" : $"Найдено строк: {hits.Count}, устройств: {hits.Select(h => h.Device.Id).Distinct().Count()}" + (hits.Count > MaxHits ? $", показаны первые {MaxHits}" : "");
        }
        catch (OperationCanceledException) { }
    }

    void Go(Hit h)
    {
        _opened = true; _device = h.Device.Id; _version = null;
        _modes.SelectedIndex = 1;
        Render();
        var i = h.Entry.N - 1;
        // Список сначала должен получить размер, иначе прокрутка не сработает.
        Avalonia.Threading.Dispatcher.UIThread.Post(() => { if (i >= _lines.ItemCount) return; _lines.SelectedIndex = i; _lines.ScrollIntoView(Math.Min(i + 6, _lines.ItemCount - 1)); _lines.ScrollIntoView(i); }, Avalonia.Threading.DispatcherPriority.Background);
    }

    static Control State(ConfigWatch.Device d)
    {
        if (ConfigWatch.Busy(d.Id)) return Table.Cell("снимаю…", Ui.Secondary);
        if (d.Error is { } e)
        {
            var c = Table.Cell("⚠ " + e, Ui.Orange);
            ToolTip.SetTip(c, e);
            if (e != ConfigWatch.KeyChanged) return c;
            var trust = Ui.Button("Доверять новому", () => { ConfigWatch.ForgetHost(d); _ = ConfigWatch.Check(d); });
            ToolTip.SetTip(trust, "Нажимайте, только если устройство заменили или сбросили. Иначе за его адресом может быть чужое.");
            return Ui.V(4, c, trust);
        }
        return d.Checked is { } t ? Table.Cell("✓ проверено " + Time(t), Ui.Green) : Table.Cell("ещё не снималось", Ui.Secondary);
    }

    void Show()
    {
        _copy.IsEnabled = _save.IsEnabled = _version != null;
        List<ConfigText.Line> l = [];
        var me = ConfigWatch.List.Find(d => d.Id == _device);
        _partners = me == null ? [] : ConfigWatch.List.Where(d => d != me && d.Type == me.Type && ConfigWatch.Versions(d.Id).Count > 0).ToList();
        if (_partners.All(d => d.Id != _other)) _other = null;
        var was = _filling; _filling = true;
        _partner.ItemsSource = _partners.Select(d => d.Title).ToList(); _partner.SelectedIndex = _partners.FindIndex(d => d.Id == _other);
        _partner.IsVisible = _mode == 2 && _partners.Count > 0;
        _filling = was;
        if (_version is not { } v || _device == null) _summary.Text = "Копий пока нет";
        else if (_mode == 2)
        {
            if (_partners.Find(d => d.Id == _other) is { } o)
            {
                string a = ConfigWatch.Text(v), b = ConfigWatch.Text(ConfigWatch.Versions(o.Id)[0]), k = ConfigSearch.Kind(me!.Kind.Id, a);
                var r = ConfigSearch.Compare(ConfigSearch.Entries(k, a), ConfigSearch.Entries(k, b));
                l = r.Lines;
                _summary.Text = l.Count == 0 ? "Настройки одинаковые" : $"Одинаково: {r.Same} · − здесь: {r.OnlyA} · + там: {r.OnlyB}";
            }
            else _summary.Text = _partners.Count == 0 ? "Нужно второе устройство того же типа со снятой копией" : "";
        }
        else if (_mode == 1)
        {
            l = ConfigWatch.Text(v).TrimEnd('\n').Split('\n').Select(x => new ConfigText.Line(ConfigText.Kind.Same, x)).ToList();
            _summary.Text = $"Строк: {l.Count}";
        }
        else if (ConfigWatch.Previous(_device, v) is { } p)
        {
            l = ConfigText.Hunks(ConfigText.Diff(ConfigText.Lines(ConfigWatch.Text(p)), ConfigText.Lines(ConfigWatch.Text(v))));
            var (add, del) = ConfigText.Counts(l);
            _summary.Text = $"Добавлено: {add}, убрано: {del}";
        }
        else _summary.Text = "Первая копия, сравнивать не с чем";
        ToolTip.SetTip(_summary, _summary.Text);
        _lines.ItemsSource = l;
    }

    async void SaveFile()
    {
        if (_version is not { } v || ConfigWatch.List.FirstOrDefault(d => d.Id == _device) is not { } d || TopLevel.GetTopLevel(this) is not { } top) return;
        try
        {
            var name = string.Concat($"{d.Title} {Path.GetFileName(v.File)}".Select(c => Path.GetInvalidFileNameChars().Contains(c) ? '-' : c));
            var file = await top.StorageProvider.SaveFilePickerAsync(new() { Title = "Сохранить настройки", SuggestedFileName = name, DefaultExtension = "txt" });
            if (file == null) return;
            await using var st = await file.OpenWriteAsync();
            st.SetLength(0);
            await st.WriteAsync(System.Text.Encoding.UTF8.GetBytes(ConfigWatch.Text(v)));
            Toast($"Сохранено: {file.Name}");
        }
        catch (Exception e) { Toast($"Не удалось сохранить файл: {e.Message}"); }
    }

    static Window Dialog(string title, double width) => new()
    {
        Title = title, Width = width, SizeToContent = SizeToContent.Height, CanResize = false, WindowStartupLocation = WindowStartupLocation.CenterOwner,
        Background = new SolidColorBrush(Color.Parse("#15191E")),
    };

    void Open(Window w) { if ((TopLevel.GetTopLevel(this) as Window ?? MainWindow.Instance) is { } o) w.ShowDialog(o); else w.Show(); }

    void Delete(ConfigWatch.Device d)
    {
        var w = Dialog("Удалить устройство", 420);
        var buttons = Ui.H(8, Ui.Button("Отмена", w.Close), Ui.Button("Удалить", () => { ConfigWatch.Remove(d); w.Close(); }, accent: true));
        buttons.HorizontalAlignment = HorizontalAlignment.Right;
        w.Content = Ui.V(14, Ui.Headline($"Удалить «{d.Title}» и все копии его настроек?"),
            Ui.Text($"Сохранённых версий: {ConfigWatch.Versions(d.Id).Count}. Вернуть их будет нельзя.", 13, null, wrap: true), buttons).Also(v => v.Margin = new Thickness(18));
        Open(w);
    }

    void Edit(ConfigWatch.Device? old) => Open(Editor(old));

    public Window Editor(ConfigWatch.Device? old)
    {
        var d = old ?? new ConfigWatch.Device();
        var w = Dialog(old == null ? "Новое устройство" : d.Title, 500);
        TextBox name = Ui.Field("необязательно", d.Name, mono: false), host = Ui.Field("192.168.1.1", d.Host), port = Ui.Field("22", $"{d.Port}", 70), command = Ui.Field("cat /etc/config.conf", d.Command),
            user = Ui.Field("admin", d.User), file = Ui.Field(@"C:\Users\…\.ssh\id_ed25519", d.KeyFile), pass = Ui.Field("", d.Password);
        pass.PasswordChar = '•';
        var fixedCommand = Ui.Text("", 12.5, Ui.Secondary); fixedCommand.FontFamily = Ui.Mono; fixedCommand.TextTrimming = TextTrimming.CharacterEllipsis;
        var error = Ui.Text("", 13, Ui.Red, wrap: true); error.IsVisible = false;
        static Control Line(string key, Control c) => new Grid { ColumnDefinitions = new("120,*"), Children = { Ui.Text(key, 13, Ui.Secondary).Also(t => t.VerticalAlignment = VerticalAlignment.Center), c.Also(x => Grid.SetColumn(x, 1)) } };
        int type = Math.Max(0, Array.FindIndex(ConfigWatch.Kinds, k => k.Id == d.Type)), byKey = d.KeyFile.Length > 0 ? 1 : 0;
        var pick = Ui.Button("Выбрать…", async () =>
        {
            var files = await w.StorageProvider.OpenFilePickerAsync(new() { Title = "Закрытый ключ SSH", AllowMultiple = false });
            if (files.Count > 0 && files[0].TryGetLocalPath() is { } p) file.Text = p;
        });
        var fileLine = Line("Файл ключа", Ui.Row(8, file, pick));
        void Refresh()
        {
            command.IsVisible = ConfigWatch.Kinds[type].Id == "custom"; fixedCommand.IsVisible = !command.IsVisible; fixedCommand.Text = ConfigWatch.Kinds[type].Command;
            fileLine.IsVisible = byKey == 1; pass.Watermark = byKey == 1 ? "пароль ключа, если есть" : "";
        }
        void Ok()
        {
            var n = new ConfigWatch.Device
            {
                Name = name.Text ?? "", Host = host.Text ?? "", Port = int.TryParse(port.Text?.Trim(), out var x) ? x : 0, Type = ConfigWatch.Kinds[type].Id, Command = command.Text ?? "",
                User = user.Text ?? "", KeyFile = byKey == 1 ? file.Text ?? "" : "", Password = pass.Text ?? "",
            };
            var e = byKey == 1 && n.KeyFile.Trim().Length == 0 ? "Выберите файл ключа" : ConfigWatch.Save(old, n);
            if (e != null) { error.Text = e; error.IsVisible = true; return; }
            _device = n.Id; w.Close(); Render();
            _ = ConfigWatch.Check(n);
        }
        foreach (var f in new[] { name, host, port, command, user, file, pass }) f.OnEnter(Ok);
        var portLabel = Ui.Text("порт"); portLabel.VerticalAlignment = VerticalAlignment.Center;
        var buttons = Ui.H(8, Ui.Button("Отмена", w.Close), Ui.Button("Сохранить и снять", Ok, accent: true)); buttons.HorizontalAlignment = HorizontalAlignment.Right;
        w.Content = Ui.V(9, Line("Название", name), Line("Адрес", Ui.Row(8, host, portLabel, port)),
            Line("Тип", Ui.Combo(ConfigWatch.Kinds.Select(k => k.Title), type, i => { type = i; Refresh(); }, 200)), Line("Команда", Ui.V(0, command, fixedCommand)), Line("Пользователь", user),
            Line("Вход", Ui.Combo(["по паролю", "по ключу SSH"], byKey, i => { byKey = i; Refresh(); }, 200)), fileLine, Line("Пароль", pass),
            Ui.Caption("Программа только читает настройки. Заведите на устройстве отдельного пользователя с правом чтения: тогда сохранённый пароль не даст ничего изменить."), error, buttons).Also(v => v.Margin = new Thickness(18));
        Refresh();
        return w;
    }

    public override RichReport? Rich()
    {
        if (ConfigWatch.List.Count == 0) return null;
        var r = new RichReport($"Устройств: {ConfigWatch.List.Count}");
        r.Table(["Устройство", "Адрес", "Тип", "Последнее изменение", ">Версий", "Состояние"], ConfigWatch.List.Select(d => (d, l: ConfigWatch.Versions(d.Id))).Select(x => new[]
        {
            R.C(x.d.Title), R.C(x.d.Host, mono: true), R.C(x.d.Kind.Title), R.C(x.l.Count > 0 ? Time(x.l[0].Date) : "—"), R.C($"{x.l.Count}"),
            x.d.Error is { } e ? R.C(e, RTone.Warn) : x.d.Checked is { } t ? R.C("проверено " + Time(t), RTone.Good) : R.C("не снималось", RTone.Muted),
        }));
        return r;
    }
}
