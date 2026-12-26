using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Material.Icons;
using Material.Icons.Avalonia;
using SysAdminTool.Core;

namespace SysAdminTool.Tools;

/// <summary>«Не работает интернет»: одна кнопка, цепочка проверок и причина с советами.</summary>
public sealed class InetTool : ToolView
{
    readonly Ui.RunButton _run;
    readonly TextBlock _status = Ui.Text("", 13, Ui.Secondary, wrap: true);
    readonly StackPanel _out = Ui.V(12);
    CancellationTokenSource? _cts;
    Inet.Facts? _facts;

    public InetTool()
    {
        _run = new Ui.RunButton("Найти причину", "Стоп", Start, () => _cts?.Cancel());
        _status.VerticalAlignment = VerticalAlignment.Center;
        Content = Ui.Scroll(Ui.V(12, Ui.H(12, _run, _status), _out,
            Ui.Caption("Программа обращается к серверам Cloudflare, Google, Quad9, Яндекса, Apple и Microsoft и ничего не меняет в настройках.")));
        Render();
    }

    async void Start()
    {
        if (_cts != null) return;
        var cts = _cts = new CancellationTokenSource();
        _facts = null; _run.SetRunning(true); _status.Text = "Проверяю, до 10 секунд…"; Render();
        try
        {
            var f = await new InetProbe().Run(p => Dispatcher.UIThread.Post(() => { if (_cts == cts && !cts.IsCancellationRequested) { _facts = p; Render(); } }), cts.Token).WaitAsync(cts.Token);
            _facts = f; _status.Text = "";
        }
        catch (OperationCanceledException) { _facts = null; _status.Text = "Остановлено"; }
        catch (Exception e) { _facts = null; _status.Text = e.Message; }
        _cts = null; _run.SetRunning(false); Render();
    }

    static IBrush Color(Inet.St s) => s switch { Inet.St.Ok => Ui.Green, Inet.St.Warn => Ui.Orange, Inet.St.Bad => Ui.Red, _ => Ui.Secondary };
    static RTone Tone(Inet.St s) => s switch { Inet.St.Ok => RTone.Good, Inet.St.Warn => RTone.Warn, Inet.St.Bad => RTone.Bad, _ => RTone.Muted };
    static MaterialIcon Icon(Inet.St s, double size) => new()
    {
        Kind = s switch { Inet.St.Ok => MaterialIconKind.CheckCircle, Inet.St.Warn => MaterialIconKind.Alert, Inet.St.Bad => MaterialIconKind.CloseCircle, Inet.St.Wait => MaterialIconKind.TimerSand, _ => MaterialIconKind.MinusCircleOutline },
        Width = size, Height = size, Foreground = Color(s), VerticalAlignment = VerticalAlignment.Top,
    };
    static string AdviceTitle(Inet.Verdict v) => v.State == Inet.St.Ok ? "Если проблема осталась" : "Что сделать";

    static Grid Line(string cols, params Control[] c)
    {
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions(cols), ColumnSpacing = 8 };
        for (var i = 0; i < c.Length; i++) { Grid.SetColumn(c[i], i); g.Children.Add(c[i]); }
        return g;
    }

    void Render()
    {
        _out.Children.Clear(); _out.IsVisible = _facts != null;
        if (_facts == null) return;
        if (Inet.Conclude(_facts) is { } v)
        {
            var p = Ui.V(8, Line("Auto,*", Icon(v.State, 24), Ui.Text(v.Title, 19, Color(v.State), FontWeight.Bold, wrap: true)), Ui.Text(v.Text, 13, wrap: true, select: true), Ui.Headline(AdviceTitle(v)));
            for (var i = 0; i < v.Advice.Count; i++) p.Children.Add(Line("Auto,*", Ui.Text($"{i + 1}.", 13, Ui.Secondary), Ui.Text(v.Advice[i], 13, wrap: true, select: true)));
            var c = Ui.CardOf(p, 14); c.BorderBrush = Color(v.State); _out.Children.Add(c);
        }
        _out.Children.Add(Ui.Card("Что проверено", Inet.Steps(_facts).Select(s => (Control)Line("Auto,130,*", Icon(s.State, 16), Ui.Text(s.Title),
            Ui.Text(s.Text, 13, s.State is Inet.St.Bad or Inet.St.Warn ? Color(s.State) : Ui.Secondary, wrap: true, select: true))).ToArray()));
    }

    public override RichReport? Rich()
    {
        if (_facts == null || Inet.Conclude(_facts) is not { } v) return null;
        var r = new RichReport(v.Title);
        r.Note(Tone(v.State), v.Text);
        r.Heading("Что проверено"); r.Pairs(Inet.Steps(_facts).Select(s => (s.Title, R.C(s.Text, Tone(s.State)))));
        r.Heading(AdviceTitle(v)); r.Table(["№", "Действие"], v.Advice.Select((a, i) => new RCell[] { $"{i + 1}", a }));
        return r;
    }
}
