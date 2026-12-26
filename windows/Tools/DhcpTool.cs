using Avalonia.Controls;
using Avalonia.Threading;
using Material.Icons;
using SysAdminTool.Core;

namespace SysAdminTool.Tools;

/// <summary>Какие серверы DHCP раздают адреса в сети и нет ли среди них лишнего.</summary>
public sealed class DhcpTool : ToolView
{
    readonly Ui.RunButton _run;
    readonly TextBlock _status = Ui.Text("", 13, Ui.Secondary, wrap: true, select: true);
    readonly StatCard _count = new("Серверов DHCP", icon: MaterialIconKind.Server), _ip = new("Ваш адрес", icon: MaterialIconKind.Monitor), _gw = new("Шлюз", icon: MaterialIconKind.RouterWireless);
    readonly Grid _stats;
    readonly StackPanel _notes = Ui.V(6), _list = Ui.V(12);
    CancellationTokenSource? _cts;
    List<DhcpServer> _servers = [];
    List<DhcpIface> _ifs = [];
    bool _done;

    public DhcpTool()
    {
        _run = new Ui.RunButton("Проверить", "Стоп", Start, () => _cts?.Cancel());
        _stats = Ui.Columns(8, _count, _ip, _gw);
        var top = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*"), ColumnSpacing = 12, Children = { _run, _status } };
        Grid.SetColumn(_status, 1); _status.VerticalAlignment = Avalonia.Layout.VerticalAlignment.Center;
        Content = Ui.Scroll(Ui.V(12, top, _stats, _notes, _list,
            Ui.Caption("Программа отправляет обычный запрос адреса и собирает ответы всех серверов. Сам адрес она не занимает и настройки сети не меняет. Проверяется только та сеть, к которой подключён компьютер. Если брандмауэр спросит, разрешите доступ, иначе ответы не дойдут.")));
        Render();
    }

    void Status(string text, bool failed = false) { _status.Text = text; _status.Foreground = failed ? Ui.Red : Ui.Secondary; }

    async void Start()
    {
        if (_cts != null) return;
        var cts = _cts = new CancellationTokenSource();
        _servers = []; _ifs = []; _done = false; _run.SetRunning(true); Status("Опрашиваю сеть, около 8 секунд…"); Render();
        try
        {
            _ifs = await Task.Run(Dhcp.Interfaces);
            var list = await Task.Run(() =>
            {
                var l = Dhcp.Probe(_ifs, cts.Token, x => Dispatcher.UIThread.Post(() => { if (_cts == cts) { _servers = x; Render(); } }));
                if (!cts.IsCancellationRequested) { var arp = Arp.Read(); foreach (var s in l) s.Mac = arp.GetValueOrDefault(s.From); }
                return l;
            });
            _servers = list; _done = !cts.IsCancellationRequested;
            Status(_done ? "" : "Остановлено");
        }
        catch (Exception e) { Status(e.Message, true); }
        _cts = null; _run.SetRunning(false); Render();
    }

    int Count => _servers.Select(s => s.Iface + s.Ip).Distinct().Count();
    string Gateway => _ifs.Find(i => i.Gateway.Length > 0)?.Gateway ?? "—";

    void Render()
    {
        _stats.IsVisible = _done || _servers.Count > 0;
        _count.Set($"{Count}", Count == 1 ? Ui.Green : Ui.Orange);
        _ip.Set(_ifs.FirstOrDefault()?.Ip ?? "—"); _gw.Set(Gateway);
        _notes.Children.Clear(); _list.Children.Clear();
        if (_done)
            foreach (var (tone, text) in Dhcp.Notes(_servers, _ifs))
                _notes.Children.Add(Ui.Text(text, 13, tone == RTone.Good ? Ui.Green : tone == RTone.Bad ? Ui.Red : tone == RTone.Warn ? Ui.Orange : Ui.Secondary, wrap: true, select: true));
        _notes.IsVisible = _notes.Children.Count > 0;
        foreach (var s in _servers)
            _list.Children.Add(Ui.Card($"Сервер {s.Ip}" + (_ifs.Count > 1 ? $" · {s.Iface}" : ""), s.Rows().Select(r => (Control)Ui.Kv(r.Key, r.Value)).ToArray()));
        _list.IsVisible = _servers.Count > 0;
    }

    public override RichReport? Rich()
    {
        if (!_done) return null;
        var r = new RichReport("Интерфейсы: " + string.Join(", ", _ifs.Select(i => $"{i.Name} ({i.Ip})")));
        r.Metrics(new RMetric("Серверов DHCP", $"{Count}", Count == 1 ? RTone.Good : RTone.Warn), new RMetric("Ваш адрес", _ifs.FirstOrDefault()?.Ip ?? "—"), new RMetric("Шлюз", Gateway));
        r.Notes(Dhcp.Notes(_servers, _ifs));
        foreach (var s in _servers)
        {
            r.Heading($"Сервер {s.Ip}" + (_ifs.Count > 1 ? $" ({s.Iface})" : ""));
            r.Pairs(s.Rows().Select(x => (x.Key, R.C(x.Value))));
        }
        return r;
    }
}
