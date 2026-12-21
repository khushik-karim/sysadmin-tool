using System.Net.Sockets;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Material.Icons;
using SysAdminTool.Core;

namespace SysAdminTool.Tools;

// ---------------------------------------------------------------- Карта сети

/// <summary>Схема локальной сети: Интернет → роутер → устройства, сгруппированные по типам.
/// Устройства берутся из сканера LAN; тип уточняется по нескольким TCP-портам.</summary>
public sealed class NetMapTool : ToolView
{
    public sealed record Device(string Ip, string? Mac, string Name, string Vendor, DeviceKind Kind, string Reason, bool Online, bool IsNew, string? Note);

    readonly Ui.RunButton _run;
    readonly TextBlock _status = Ui.Caption("Нажмите «Сканировать сеть»: найдём устройства и разложим их по типам");
    readonly StatCard _online = new("В сети", "—", MaterialIconKind.AccessPoint), _typed = new("Тип определён", "—", MaterialIconKind.CheckDecagramOutline),
        _new = new("Новых", "—", MaterialIconKind.Creation), _offline = new("Не в сети (известные)", "—", MaterialIconKind.SleepOff);
    readonly StackPanel _map = Ui.V(0);
    readonly Dictionary<string, HashSet<int>> _ports = new();
    bool _showOffline, _running;
    CancellationTokenSource? _cts;
    LanTool? _lan;

    LanTool Lan
    {
        get
        {
            if (_lan != null) return _lan;
            _lan = MainWindow.Instance!.Get<LanTool>();
            _lan.Changed += () => { if (!_running) Render(); };
            return _lan;
        }
    }

    public NetMapTool()
    {
        _run = new Ui.RunButton("Сканировать сеть", "Стоп", Start, Stop);
        var offline = Ui.Check("Показывать не в сети", false, v => { _showOffline = v; Render(); });
        var hint = Ui.Caption("Двойной щелчок по устройству — имя и тип, правый клик — действия");
        hint.VerticalAlignment = VerticalAlignment.Center;
        Content = Ui.Scroll(Ui.V(12,
            Ui.Row(12, Ui.H(12, _run, offline), hint),
            _status,
            Ui.Columns(8, _online, _typed, _new, _offline),
            _map,
            Ui.Caption("Тип определяется по шлюзу, имени в сети, производителю (по MAC) и открытым портам: 22, 80, 443, 445, 554, 631, 3389, 5000, 9100. " +
                       "Если тип угадан неверно, задайте его вручную — он сохранится на этом компьютере.")));
    }

    public override void Shown() => Render();

    async void Start()
    {
        var lan = Lan;
        _cts?.Cancel();
        var cts = _cts = new CancellationTokenSource();
        _running = true;
        _run.SetRunning(true);
        _status.Text = "Сканирую сеть…";
        lan.Scan();
        while (lan.Scanning && !cts.IsCancellationRequested) await Task.Delay(300);
        if (cts.IsCancellationRequested) return;
        var ips = lan.Hosts.Where(h => h.Ip != lan.SelfIp).Select(h => h.Ip).ToList();
        _status.Text = $"Проверяю порты у {ips.Count} устройств…";
        var found = await Probe(ips, cts.Token);
        if (cts.IsCancellationRequested) return;
        foreach (var ip in ips) _ports[ip] = found.GetValueOrDefault(ip) ?? new HashSet<int>();
        _status.Text = $"Устройств в сети: {lan.Hosts.Count}";
        Finish();
    }

    void Stop()
    {
        _cts?.Cancel();
        _lan?.Stop();
        _status.Text = "Остановлено";
        Finish();
    }

    void Finish()
    {
        _cts = null;
        _running = false;
        _run.SetRunning(false);
        Render();
    }

    static async Task<Dictionary<string, HashSet<int>>> Probe(List<string> ips, CancellationToken ct)
    {
        var found = new Dictionary<string, HashSet<int>>();
        using var sem = new SemaphoreSlim(48);
        var jobs = ips.SelectMany(ip => DeviceClassifier.ProbePorts.Select(p => (ip, p))).Select(async j =>
        {
            await sem.WaitAsync(ct).ConfigureAwait(false);
            try
            {
                using var tcp = new TcpClient();
                using var t = CancellationTokenSource.CreateLinkedTokenSource(ct);
                t.CancelAfter(700);
                await tcp.ConnectAsync(j.ip, j.p, t.Token);
                lock (found) { if (!found.TryGetValue(j.ip, out var s)) found[j.ip] = s = new(); s.Add(j.p); }
            }
            catch { }
            finally { sem.Release(); }
        });
        try { await Task.WhenAll(jobs); } catch (OperationCanceledException) { }
        return found;
    }

    public List<Device> Devices()
    {
        var lan = Lan;
        var list = new List<Device>();
        var seen = new HashSet<string>();
        foreach (var h in lan.Hosts)
        {
            if (h.Mac != null) seen.Add(h.Mac);
            var known = h.Mac != null && lan.History.TryGetValue(h.Mac, out var k) ? k : null;
            var isGw = h.Ip == lan.Gateway;
            var (kind, reason) = DeviceClassifier.Classify(new(h.Mac ?? "", h.Mac != null ? Oui.Vendor(h.Mac) ?? "" : "", h.Name ?? "",
                isGw, h.Ip == lan.SelfIp, _ports.GetValueOrDefault(h.Ip)));
            if (!isGw && DeviceKinds.Parse(known?.Kind) is { } manual) { kind = manual; reason = "задан вручную"; }
            var name = known?.Label ?? h.Name ?? (h.Ip == lan.SelfIp ? "этот компьютер" : "");
            list.Add(new(h.Ip, h.Mac, name, Oui.Describe(h.Mac), kind, reason, true, lan.IsNew(h.Key), known?.Note));
        }
        if (_showOffline)
        {
            foreach (var d in lan.History.Values)
            {
                if (d.Mac == null || seen.Contains(d.Mac)) continue;
                var (kind, reason) = DeviceClassifier.Classify(new(d.Mac, Oui.Vendor(d.Mac) ?? "", d.Name ?? ""));
                if (DeviceKinds.Parse(d.Kind) is { } manual) { kind = manual; reason = "задан вручную"; }
                if (kind == DeviceKind.Router) kind = DeviceKind.Network;
                list.Add(new(d.Ip, d.Mac, d.Display ?? "", Oui.Describe(d.Mac), kind, reason, false, false, d.Note));
            }
        }
        return list.OrderBy(d => IPv4.Parse(d.Ip) ?? long.MaxValue).ToList();
    }

    void Render()
    {
        if (MainWindow.Instance == null) return;
        var lan = Lan;
        var all = Devices();
        var online = all.Where(d => d.Online).ToList();
        var offlineCount = lan.History.Values.Count(k => k.Mac != null && !lan.Hosts.Any(h => h.Mac == k.Mac));
        _online.Set(online.Count > 0 ? $"{online.Count}" : "—");
        _typed.Set(online.Count > 0 ? $"{online.Count(d => d.Kind != DeviceKind.Other)} из {online.Count}" : "—");
        var nNew = online.Count(d => d.IsNew);
        _new.Set(online.Count > 0 ? $"{nNew}" : "—", nNew > 0 ? Ui.Orange : null);
        _offline.Set($"{offlineCount}", Ui.Secondary);
        _map.Children.Clear();
        if (all.Count == 0) return;

        var router = online.FirstOrDefault(d => d.Kind == DeviceKind.Router);
        _map.Children.Add(Node(MaterialIconKind.Web, "Интернет", "внешняя сеть", null));
        _map.Children.Add(Wire());
        _map.Children.Add(Node(DeviceKind.Router.Icon(), router?.Name is { Length: > 0 } rn ? rn : "Роутер",
            router != null ? $"{router.Ip}" + (router.Vendor.Length > 0 ? $" · {router.Vendor}" : "") : lan.Gateway ?? "шлюз не найден", router));
        _map.Children.Add(Wire());

        var groups = DeviceKinds.GroupOrder.Select(k => (k, items: all.Where(d => d.Kind == k).ToList())).Where(g => g.items.Count > 0).ToList();
        // шина: от роутера вниз к группам
        var bus = new Border { Height = 2, Background = Ui.CardBorder, Margin = new Thickness(25, 0, 0, 0) };
        _map.Children.Add(bus);
        var wrap = new WrapPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(14, 0, 0, 0) };
        foreach (var (k, items) in groups) wrap.Children.Add(Group(k, items));
        _map.Children.Add(wrap);
    }

    static Border Wire() => new() { Width = 2, Height = 16, Background = Ui.CardBorder, HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(25, 0, 0, 0) };

    Control Node(MaterialIconKind icon, string title, string sub, Device? d)
    {
        var badge = new Border
        {
            Width = 36, Height = 36, CornerRadius = new CornerRadius(8), Background = Ui.AccentDark,
            Child = Ui.Icon(icon, 20, Brushes.White).Also(i => { i.HorizontalAlignment = HorizontalAlignment.Center; i.VerticalAlignment = VerticalAlignment.Center; }),
        };
        var text = Ui.V(2, Ui.Text(title, 14, weight: FontWeight.SemiBold), Ui.Text(sub, 12, Ui.Secondary, wrap: true));
        text.VerticalAlignment = VerticalAlignment.Center;
        var card = Ui.CardOf(Ui.H(10, badge, text), 10);
        card.Width = 380;
        card.HorizontalAlignment = HorizontalAlignment.Left;
        card.Margin = new Thickness(8, 0, 0, 0);
        if (d != null) Attach(card, d);
        return card;
    }

    Control Group(DeviceKind k, List<Device> items)
    {
        var rows = new List<Control>();
        foreach (var d in items)
        {
            var dot = new Border { Width = 8, Height = 8, CornerRadius = new CornerRadius(4), Background = d.Online ? Ui.Green : Ui.Secondary, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 6, 0, 0) };
            var title = d.Name.Length > 0 ? d.Name : d.Vendor.Length > 0 ? d.Vendor : "Без имени";
            var line = Ui.H(6, Ui.Text(title, 13, d.Online ? null : Ui.Secondary),
                d.Note != null ? Ui.Icon(MaterialIconKind.NoteTextOutline, 13, Ui.Secondary) : null,
                d.IsNew ? Badge("Новое") : null);
            var col = Ui.V(1, line, Ui.Text(d.Ip, 11, Ui.Secondary, mono: true));
            var row = new Grid { ColumnDefinitions = new("16,*"), Margin = new Thickness(0, 3), Background = Brushes.Transparent };
            row.Children.Add(dot);
            row.Children.Add(col.Also(c => Grid.SetColumn(c, 1)));
            ToolTip.SetTip(row, string.Join("\n", new[] { d.Vendor, $"Тип: {d.Kind.Single()} ({d.Reason})", d.Mac, d.Note }.Where(x => !string.IsNullOrEmpty(x))));
            Attach(row, d);
            rows.Add(row);
        }
        var head = new Grid { ColumnDefinitions = new("Auto,*,Auto"), Margin = new Thickness(0, 0, 0, 4) };
        head.Children.Add(Ui.Icon(k.Icon(), 16, Ui.Accent).Also(i => i.Margin = new Thickness(0, 0, 6, 0)));
        head.Children.Add(Ui.Text(k.Title(), 13, weight: FontWeight.SemiBold).Also(t => Grid.SetColumn(t, 1)));
        head.Children.Add(Ui.Text($"{items.Count}", 12, Ui.Secondary).Also(t => Grid.SetColumn(t, 2)));
        var card = Ui.CardOf(Ui.V(2, new Control[] { head, new Border { Height = 1, Background = Ui.CardBorder, Margin = new Thickness(0, 0, 0, 4) } }.Concat(rows).ToArray()), 10);
        card.Width = 250;
        card.VerticalAlignment = VerticalAlignment.Top;
        var drop = new Border { Width = 2, Height = 14, Background = Ui.CardBorder, HorizontalAlignment = HorizontalAlignment.Center };
        return Ui.V(0, drop, card).Also(v => v.Margin = new Thickness(0, 0, 10, 10));
    }

    void Attach(Control c, Device d)
    {
        var lan = Lan;
        c.ContextMenu = lan.WithEdit(ToolRouter.DeviceMenu(c, d.Ip, d.Mac, d.Name), d.Mac, d.Ip, d.Name, Render);
        if (d.Mac != null) c.DoubleTapped += (_, _) => lan.EditDevice(d.Mac, d.Ip, d.Name, Render);
    }

    static Border Badge(string text) => new()
    {
        Background = new SolidColorBrush(Color.Parse("#8A5A00")), CornerRadius = new CornerRadius(5), Padding = new Thickness(5, 0),
        Child = Ui.Text(text, 10, Brushes.White, FontWeight.SemiBold), VerticalAlignment = VerticalAlignment.Center,
    };

    public override RichReport? Rich()
    {
        var all = Devices();
        if (all.Count == 0) return null;
        var lan = Lan;
        var online = all.Where(d => d.Online).ToList();
        var typed = online.Count(d => d.Kind != DeviceKind.Other);
        var nNew = online.Count(d => d.IsNew);
        var r = new RichReport($"Подсеть {lan.Subnet}");
        r.Metrics(new RMetric("Устройств в сети", $"{online.Count}"),
            new RMetric("Тип определён", $"{typed} из {online.Count}", typed == online.Count ? RTone.Good : RTone.Plain),
            new RMetric("Новых", $"{nNew}", nNew > 0 ? RTone.Warn : RTone.Muted), new RMetric("Шлюз", lan.Gateway ?? "—"));
        var order = new[] { DeviceKind.Router }.Concat(DeviceKinds.GroupOrder).ToList();
        var counts = order.Select(k => (k, n: online.Count(d => d.Kind == k))).Where(x => x.n > 0).ToList();
        if (counts.Count > 1)
            r.Chart(new RChart("Устройства по типам", "шт.", [new RSeries("", counts.Select(c => (double?)c.n).ToList())])
                { XLabels = counts.Select(c => c.k.Title().Length > 14 ? c.k.Title()[..14] : c.k.Title()).ToList(), Bars = true });
        foreach (var k in order)
        {
            var items = all.Where(d => d.Kind == k).ToList();
            if (items.Count == 0) continue;
            r.Heading(k.Title(), $"{items.Count} шт.");
            r.Table(["Имя", "IP", "MAC", "Производитель", "Почему этот тип", "Состояние"], items.Select(d => new[]
            {
                R.C(d.Name.Length > 0 ? d.Name : "—"), R.C(d.Ip, mono: true), R.C(d.Mac ?? "—", mono: true), R.C(d.Vendor), R.C(d.Reason, RTone.Muted),
                d.Online ? R.C(d.IsNew ? "в сети, новое" : "в сети", d.IsNew ? RTone.Warn : RTone.Good) : R.C("не в сети", RTone.Muted),
            }));
        }
        return r;
    }
}
