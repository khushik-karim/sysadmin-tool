using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Material.Icons;
using SysAdminTool.Core;

namespace SysAdminTool.Tools;

/// <summary>Скорость между двумя устройствами с этой программой в локальной сети.</summary>
public sealed class LanSpeedTool : ToolView
{
    static readonly int[] Seconds = [5, 10, 20];
    static readonly IBrush DownColor = Ui.Accent, UpColor = Ui.Purple;

    readonly TextBox _host = Ui.Field("Адрес второго устройства", Prefs.String("lanspeed.host") ?? "");
    readonly TextBox _code = Ui.Field("Код агента", Prefs.String("lanspeed.code") ?? "", 120);
    readonly Ui.RunButton _run;
    readonly Button _find;
    readonly TextBlock _status = Ui.Text("", 13, Ui.Secondary, wrap: true, select: true);
    readonly TextBlock _receiveText = Ui.Text("", 13, Ui.Secondary, wrap: true, select: true);
    readonly CheckBox _receive;
    readonly WrapPanel _peers = new() { IsVisible = false };
    readonly TextBlock _downValue = Ui.Text("—", 40, Ui.Primary, FontWeight.Bold), _upValue = Ui.Text("—", 40, Ui.Primary, FontWeight.Bold);
    readonly StatCard _ping = new("Задержка", icon: MaterialIconKind.TimerOutline), _jitter = new("Джиттер", icon: MaterialIconKind.Waveform),
        _loaded = new("Под нагрузкой", icon: MaterialIconKind.Gauge), _used = new("Передано", icon: MaterialIconKind.SwapVertical);
    readonly LineChart _chart = new() { Height = 170, MinTop = 10 };
    readonly StackPanel _notes = Ui.V(6);
    readonly DispatcherTimer _watch = new() { Interval = TimeSpan.FromMilliseconds(500) };
    int _seconds = 10;
    CancellationTokenSource? _cts;
    LanSpeedServer? _server;
    LanResult? _r;
    string _target = "";

    public LanSpeedTool()
    {
        _run = new Ui.RunButton("Начать замер", "Стоп", Start, () => _cts?.Cancel());
        _host.OnEnter(Start);
        _code.OnEnter(Start);
        _code.TextChanged += (_, _) => Prefs.SetString("lanspeed.code", _code.Text ?? "");
        ToolTip.SetTip(_code, "Нужен, только если на втором устройстве стоит агент. Код показан при его установке");
        _find = Ui.Button("Найти", Find, MaterialIconKind.Magnify);
        // Приём не запоминается: после перезапуска программы он выключен.
        _receive = Ui.Check("Принимать замеры на этом устройстве", false, Receive);
        _receiveText.VerticalAlignment = VerticalAlignment.Center;
        _receiveText.TextAlignment = TextAlignment.Right;
        _watch.Tick += (_, _) => Watch();
        var recv = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*"), ColumnSpacing = 16, Children = { _receive, _receiveText } };
        Grid.SetColumn(_receiveText, 1);
        static Border Big(string title, string note, MaterialIconKind icon, IBrush color, TextBlock value) => Ui.CardOf(Ui.V(6,
            Ui.H(6, Ui.Icon(icon, 18, color), Ui.Text(title, 16, color, FontWeight.SemiBold), Ui.Text(note, 12, Ui.Secondary)), Ui.H(8, value, Ui.Text("Мбит/с", 15, Ui.Secondary))), 14);
        var legend = Ui.H(16, Ui.Text("● приём", 12, DownColor), Ui.Text("● передача", 12, UpColor));
        _status.IsVisible = false;
        Content = Ui.Scroll(Ui.V(12, Ui.Card(null, recv),
            Ui.Row(8, _host, _code, _find, Ui.Combo(Seconds.Select(s => $"{s} с"), 1, i => _seconds = Seconds[i], 85), _run), _status, _peers,
            Ui.Columns(12, Big("Приём", "оттуда сюда", MaterialIconKind.ArrowDownCircle, DownColor, _downValue), Big("Передача", "отсюда туда", MaterialIconKind.ArrowUpCircle, UpColor, _upValue)),
            Ui.Columns(8, _ping, _jitter, _loaded, _used), _notes,
            Ui.Card("Скорость во время замера, Мбит/с", _chart, legend),
            Ui.Caption($"Откройте этот инструмент на обоих устройствах (macOS, Windows или Android) и на одном включите приём, а на другом нажмите «Найти». На компьютер, где программа не нужна, можно поставить агента: он ждёт замеров всегда и пускает по коду. Приём доступен только из локальной сети, полученные данные сразу выбрасываются. Порт {LanSpeed.Port}, TCP и UDP: если спросит брандмауэр, разрешите доступ в частных сетях.")));
        Render();
    }

    void Status(string text, bool failed = false)
    {
        _status.Text = text; _status.IsVisible = text.Length > 0;
        _status.Foreground = failed ? Ui.Red : Ui.Secondary;
    }

    async void Find()
    {
        if (_cts != null) return;
        _find.IsEnabled = false;
        Status("Ищу устройства с включённым приёмом…");
        List<LanPeer> found;
        try { found = await Task.Run(() => LanSpeed.Discover()); } catch (Exception e) { found = []; Status(e.Message, true); }
        _find.IsEnabled = _cts == null;
        _peers.Children.Clear();
        foreach (var p in found.Take(8))
        {
            var b = Ui.Button($"{p.Name} · {p.Ip}{(p.System.EndsWith("агент", StringComparison.Ordinal) ? " · агент" : "")}", () => { if (_cts == null) Choose(p); });
            b.Margin = new Thickness(0, 0, 8, 6);
            _peers.Children.Add(b);
        }
        _peers.IsVisible = found.Count > 0;
        if (_cts != null) return;
        Status(found.Count == 0 ? "Никого не нашёл. Включите приём на втором устройстве или введите его адрес вручную" : "Выберите устройство и начните замер");
        if (found.Count == 1) Choose(found[0]);
    }

    void Choose(LanPeer p) => _host.Text = p.Port == LanSpeed.Port ? p.Ip : $"{p.Ip}:{p.Port}";

    static (string Host, int Port)? Split(string? s)
    {
        var p = (s ?? "").Trim().Split(':');
        if (p.Length > 2 || Validator.Host(p[0]) is not { } h) return null;
        return p.Length == 1 ? (h, LanSpeed.Port) : int.TryParse(p[1], out var n) && n is > 0 and <= 65535 ? (h, n) : null;
    }

    async void Start()
    {
        if (_cts != null) return;
        if (Split(_host.Text) is not { } a) { Status("Найдите устройство или введите его адрес", true); return; }
        var cts = _cts = new CancellationTokenSource(); var ms = _seconds * 1000; var code = _code.Text ?? "";
        _target = _host.Text!.Trim(); Prefs.SetString("lanspeed.host", _target);
        _r = new LanResult(); _run.SetRunning(true); _find.IsEnabled = false; Render();
        Status($"Подключаюсь к {_target}…");
        try
        {
            _r = await Task.Run(() => new LanSpeedClient(cts.Token, code).Run(a.Host, a.Port, ms, r => Dispatcher.UIThread.Post(() =>
            {
                if (_cts != cts) return;
                _r = r; Render();
                Status($"{r.Title} · " + (r.Phase == LanPhase.Ping ? "измеряю задержку" : r.Phase == LanPhase.Down ? "измеряю приём" : "измеряю передачу"));
            })));
            Status($"Готово: {_r.Title}");
        }
        catch (OperationCanceledException) { Status("Остановлено"); }
        catch (Exception e) { Status(e.Message, true); }
        _cts = null; _run.SetRunning(false); _find.IsEnabled = true;
        Render();
    }

    void Receive(bool on)
    {
        _watch.Stop(); _server?.Stop(); _server = null;
        _receiveText.Text = ""; _receiveText.Foreground = Ui.Secondary;
        if (!on) return;
        var s = new LanSpeedServer();
        try { s.Start(); }
        catch (LanSpeedException e)
        {
            _receiveText.Text = e.Message; _receiveText.Foreground = Ui.Red;
            Dispatcher.UIThread.Post(() => { var t = _receiveText.Text; _receive.IsChecked = false; _receiveText.Text = t; _receiveText.Foreground = Ui.Red; });
            return;
        }
        _server = s; _ticks = 0; _watch.Start(); Watch();
    }

    int _ticks; string _own = "";

    void Watch()
    {
        if (_server is not { } s) return;
        if (_ticks++ % 10 == 0) _own = string.Join(", ", LanSpeed.OwnAddresses().Take(3));
        var st = s.Snapshot();
        if (st.Peer.Length > 0) _receiveText.Text = $"Идёт замер с «{st.Peer}» ({st.Ip})" + (st.Rate is { } v ? $": {Speed(v)} Мбит/с" : "");
        else if (DateTime.UtcNow - st.LastUsed > TimeSpan.FromMinutes(30)) { _receive.IsChecked = false; _receiveText.Text = "Приём выключен: полчаса не было замеров"; }
        else _receiveText.Text = _own.Length == 0 ? "Жду. Адрес в локальной сети не найден" : $"Жду. Адрес этого устройства: {_own}" + (st.Tests > 0 ? $" · замеров: {st.Tests}" : "");
    }

    static string Speed(double? v) => v is { } x ? (x >= 100 ? x.F(0) : x.F(1)) : "—";

    void Render()
    {
        var r = _r; var on = _cts != null;
        _downValue.Text = Speed(on && r?.Phase == LanPhase.Down ? r.Live : r?.Down);
        _upValue.Text = Speed(on && r?.Phase == LanPhase.Up ? r.Live : r?.Up);
        _ping.Set(R.Ms(r?.Ping)); _jitter.Set(R.Ms(r?.Jitter)); _loaded.Set(R.Ms(r?.Loaded));
        _used.Set(r == null ? "—" : $"{r.Bytes / 1e6:0} МБ");
        _notes.Children.Clear();
        if (r?.Phase == LanPhase.Done)
            foreach (var (tone, text) in LanSpeed.Notes(r))
                _notes.Children.Add(Ui.Text(text, 13, tone == RTone.Good ? Ui.Green : tone == RTone.Bad ? Ui.Red : tone == RTone.Warn ? Ui.Orange : Ui.Secondary, wrap: true));
        _notes.IsVisible = _notes.Children.Count > 0;
        var down = r?.DownSeries ?? []; var up = r?.UpSeries ?? [];
        _chart.Capacity = Math.Max(20, Math.Max(down.Count, up.Count));
        _chart.Set(new LineChart.Series("down", DownColor, down), new LineChart.Series("up", UpColor, up));
    }

    public override RichReport? Rich()
    {
        if (_r is not { Down: not null } x) return null;
        var r = new RichReport($"Этот компьютер ↔ {x.Title}, {_target}");
        r.Metrics(new RMetric("Приём", $"{Speed(x.Down)} Мбит/с", RTone.Accent, "оттуда сюда"), new RMetric("Передача", $"{Speed(x.Up)} Мбит/с", RTone.Accent, "отсюда туда"),
            new RMetric("Задержка", R.Ms(x.Ping), R.Latency(x.Ping), $"джиттер {R.Ms(x.Jitter)}"), new RMetric("Под нагрузкой", R.Ms(x.Loaded), R.Latency(x.Loaded)),
            new RMetric("Передано", $"{x.Bytes / 1e6:0} МБ"));
        r.Notes(LanSpeed.Notes(x));
        var n = Math.Max(x.DownSeries.Count, x.UpSeries.Count);
        if (n > 1)
            r.Chart(new RChart("Скорость во время замера", "Мбит/с", [
                new RSeries("Приём", x.DownSeries.Concat(Enumerable.Repeat<double?>(null, n - x.DownSeries.Count)).ToList(), RTone.Accent),
                new RSeries("Передача", x.UpSeries.Concat(Enumerable.Repeat<double?>(null, n - x.UpSeries.Count)).ToList(), RTone.Good)]));
        return r;
    }
}
