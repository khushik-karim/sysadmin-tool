using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform.Storage;
using Material.Icons;
using SysAdminTool.Core;

namespace SysAdminTool.Tools;

/// <summary>Резервная копия: узлы, имена устройств, сертификаты и WoL одним файлом для всех версий.</summary>
public sealed class BackupTool : ToolView
{
    enum Section { Nodes, Devices, Certs, Wake, Plan, Agents, Settings }
    static readonly (Section Id, string Title)[] Sections =
    [
        (Section.Nodes, "Узлы мониторинга"), (Section.Devices, "Устройства сети"), (Section.Certs, "Сроки сертификатов"),
        (Section.Wake, "Wake-on-LAN"), (Section.Plan, "План IP-адресов"), (Section.Agents, "Агенты «Скорости LAN»"),
        (Section.Settings, "Настройки мониторинга"),
    ];

    static readonly FilePickerFileType JsonType = new("Резервная копия (JSON)") { Patterns = ["*.json"] };

    public override bool HasReport => false;

    readonly StackPanel _now = Ui.V(8), _restore = Ui.V(10);
    readonly HashSet<Section> _picked = [];
    /// <summary>Сохранять коды доступа агентов. Не запоминается: каждый раз это решают заново.</summary>
    bool _withCodes;
    readonly StackPanel _codes;

    static MonitorTool Monitor => MainWindow.Instance!.Get<MonitorTool>();
    static LanTool Lan => MainWindow.Instance!.Get<LanTool>();
    static CertsTool Certs => MainWindow.Instance!.Get<CertsTool>();
    static WolTool Wol => MainWindow.Instance!.Get<WolTool>();

    public BackupTool()
    {
        var save = Ui.Button("Сохранить в файл…", Save, MaterialIconKind.ContentSave, accent: true);
        save.HorizontalAlignment = HorizontalAlignment.Left;
        var warn = Ui.Text("Коды лягут в файл открытым текстом: кто его прочитает, сможет запускать замеры на ваших компьютерах.", 13, Ui.Orange, wrap: true);
        warn.IsVisible = false;
        _codes = Ui.V(4, Ui.Check("Сохранить и коды доступа агентов", false, v => { _withCodes = v; warn.IsVisible = v; Shown(); }), warn);
        var body = Ui.V(14, Ui.Card("Сохранить", _now, _codes, save), Ui.Card("Восстановить", _restore),
            Ui.Caption("Файл подходит для Windows, macOS, Android, iPhone и iPad. Токен Telegram в него не попадает: на новом устройстве введите его заново. Коды агентов попадают, только если отметить это при сохранении. "
                + "Журнал падений и история проверок тоже остаются здесь. В файле есть адреса, имена и MAC-адреса вашей сети, храните его как рабочий документ."));
        body.MaxWidth = 680;
        body.HorizontalAlignment = HorizontalAlignment.Left;
        Content = Ui.Scroll(body);
        ShowStart();
    }

    public override void Shown()
    {
        _now.Children.Clear();
        _codes.IsVisible = LanAgents.List.Count > 0;
        var b = Collect();
        foreach (var (id, title) in Sections) _now.Children.Add(Ui.Kv(title, Summary(b, id), 190, mono: false));
    }

    Backup Collect() => new()
    {
        Nodes = Monitor.BackupRows(),
        Devices = Lan.BackupDevices(),
        Certs = Certs.BackupCerts(),
        Wakes = Wol.BackupDevices(),
        Settings = new(Monitor.IntervalSeconds, Monitor.NotifyOn, QuietHours.On, QuietHours.From, QuietHours.To, Certs.NotifyOn),
        Rules = new(Monitor.Rules), Plan = [.. IPPlan.Entries], Pools = [.. IPPlan.Pools],
        Agents = LanAgents.List.Select(a => new Backup.Agent(a.Host, a.Name, a.Auto, _withCodes && !string.IsNullOrEmpty(a.Code) ? a.Code : null)).ToList(),
    };

    static string Summary(Backup b, Section s)
    {
        if (s == Section.Settings) return b.Settings.IsEmpty ? "нет" : "интервал, уведомления, тихие часы";
        if (s == Section.Nodes) return $"{b.Nodes.Count}" + (b.Rules.Count + b.Nodes.Count(n => n.Rule != null) is > 0 and var r ? $", правил уведомлений {r}" : "");
        if (s == Section.Plan) return $"{b.Plan.Count}" + (b.Plan.Count(e => e.Reserved) is > 0 and var k ? $", закреплено {k}" : "");
        if (s == Section.Agents) return b.Agents.Count == 0 ? "0" : $"{b.Agents.Count}" + (b.Agents.Any(a => a.Code != null) ? ", с кодами" : ", без кодов");
        if (s != Section.Devices) return $"{(s == Section.Certs ? b.Certs.Count : b.Wakes.Count)}";
        var named = b.Devices.Count(d => d.Label != null || d.Note != null || d.Kind != null);
        return $"{b.Devices.Count}" + (named > 0 ? $", подписано {named}" : "");
    }

    static bool Has(Backup b, Section s) => s switch
    {
        Section.Nodes => b.Nodes.Count + b.NodeErrors.Count + b.Rules.Count > 0, Section.Plan => b.Plan.Count + b.Pools.Count > 0, Section.Agents => b.Agents.Count > 0, Section.Devices => b.Devices.Count > 0, Section.Certs => b.Certs.Count > 0,
        Section.Wake => b.Wakes.Count > 0, _ => !b.Settings.IsEmpty,
    };

    async void Save()
    {
        if (TopLevel.GetTopLevel(this) is not { } top) return;
        try
        {
            var file = await top.StorageProvider.SaveFilePickerAsync(new()
            {
                Title = "Сохранить резервную копию", SuggestedFileName = $"SysAdmin Tool {DateTime.Now:yyyy-MM-dd}.json", DefaultExtension = "json", FileTypeChoices = [JsonType],
            });
            if (file == null) return;
            var data = Collect().Write($"{(OperatingSystem.IsWindows() ? "Windows" : "macOS")} {ReportExport.Version}");
            await using var st = await file.OpenWriteAsync();
            st.SetLength(0);
            await st.WriteAsync(data);
            MainWindow.Instance?.Toast($"Сохранено: {file.Name}");
        }
        catch (Exception e) { MainWindow.Instance?.Toast($"Не удалось сохранить файл: {e.Message}"); }
    }

    // ---------- Восстановление ----------

    void ShowStart(params Control[] after)
    {
        _restore.Children.Clear();
        var open = Ui.Button("Выбрать файл…", Open, MaterialIconKind.FolderOpen);
        open.HorizontalAlignment = HorizontalAlignment.Left;
        _restore.Children.Add(open);
        foreach (var c in after) _restore.Children.Add(c);
    }

    async void Open()
    {
        if (TopLevel.GetTopLevel(this) is not { } top) return;
        try
        {
            var files = await top.StorageProvider.OpenFilePickerAsync(new() { Title = "Резервная копия SysAdmin Tool", AllowMultiple = false, FileTypeFilter = [JsonType, new("Все файлы") { Patterns = ["*"] }] });
            if (files.Count == 0) return;
            await using var st = await files[0].OpenReadAsync();
            var buf = new MemoryStream();
            var chunk = new byte[81920];
            for (int n; buf.Length <= Backup.MaxBytes && (n = await st.ReadAsync(chunk)) > 0;) buf.Write(chunk, 0, n);
            ShowFile(files[0].Name, Backup.Read(buf.ToArray()));
        }
        catch (Exception e) { ShowStart(Ui.Text(e is Backup.BadFile ? e.Message : $"Не удалось прочитать файл: {e.Message}", 13, Ui.Red, wrap: true)); }
    }

    void ShowFile(string name, Backup b)
    {
        _restore.Children.Clear();
        _picked.Clear();
        _restore.Children.Add(Ui.Text(name, 13, weight: FontWeight.SemiBold));
        var info = string.Join(", ", new[] { b.Created is { } c ? $"Создан {c:dd.MM.yyyy HH:mm}" : null, b.Source.Length > 0 ? b.Source : null }.Where(x => x != null));
        if (info.Length > 0) _restore.Children.Add(Ui.Caption(info));
        var go = Ui.Button("Восстановить", () => Restore(b), accent: true);
        foreach (var (id, title) in Sections.Where(s => Has(b, s.Id)))
        {
            _picked.Add(id);
            var check = Ui.Check(title, true, v => { if (v) _picked.Add(id); else _picked.Remove(id); go.IsEnabled = _picked.Count > 0; });
            check.Width = 220;
            _restore.Children.Add(Ui.H(8, check, Ui.Text(Summary(b, id), 13, Ui.Secondary)));
        }
        go.IsEnabled = _picked.Count > 0;
        if (_picked.Count == 0) _restore.Children.Add(Ui.Text("В файле нет ни одной записи."));
        if (b.Skipped > 0) _restore.Children.Add(Ui.Text($"Записей с ошибками: {b.Skipped}, они будут пропущены.", 13, Ui.Orange, wrap: true));
        _restore.Children.Add(Ui.Caption("Ничего не удаляется: новое добавится, а у того, что уже есть, обновятся имена, комментарии и группы из файла."));
        _restore.Children.Add(Ui.H(8, go, Ui.Button("Отмена", () => ShowStart())));
    }

    void Restore(Backup b)
    {
        var rows = new List<Control>();
        foreach (var (id, title) in Sections.Where(s => _picked.Contains(s.Id)))
        {
            string text;
            switch (id)
            {
                case Section.Nodes: 
                    text = b.Nodes.Count + b.NodeErrors.Count == 0 ? "Правила применены" : Monitor.Merge(b.Nodes, b.NodeErrors, restoring: true);
                    Monitor.MergeRules(b.Rules);
                    break;
                case Section.Plan: text = IPPlan.Merge(b.Plan, b.Pools); break;
                case Section.Agents: text = LanAgents.Merge(b.Agents); break;
                case Section.Devices: text = Lan.Merge(b.Devices); break;
                case Section.Certs: text = Certs.Merge(b.Certs); break;
                case Section.Wake: text = Wol.Merge(b.Wakes); break;
                default:
                    var s = b.Settings;
                    if (s.Quiet is { } q) QuietHours.On = q;
                    if (s.QuietFrom is { } f) QuietHours.From = f;
                    if (s.QuietTo is { } t) QuietHours.To = t;
                    Monitor.Apply(s.Interval, s.Notify);
                    if (s.CertsNotify is { } n) Certs.NotifyOn = n;
                    text = "Применены";
                    break;
            }
            var value = Ui.Text(text, 13, Ui.Secondary, wrap: true);
            value.MaxWidth = 420;
            var name = Ui.Text(title);
            name.Width = 180;
            var icon = Ui.Icon(MaterialIconKind.CheckCircle, 16, Ui.Green);
            icon.VerticalAlignment = name.VerticalAlignment = value.VerticalAlignment = VerticalAlignment.Top;
            rows.Add(Ui.H(8, icon, name, value));
        }
        ShowStart([.. rows]);
        Shown();
    }
}
