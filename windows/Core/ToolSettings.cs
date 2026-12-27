using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;

namespace SysAdminTool.Core;

/// <summary>Какие инструменты скрыты из бокового меню. Хранятся именно скрытые: новые инструменты после обновления видны сразу.</summary>
public static class ToolSettings
{
    const string Key = "hiddenTools";
    static readonly HashSet<string> Hidden = [.. (Prefs.String(Key) ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries)];

    public static bool IsVisible(ToolDef t) => !Hidden.Contains(t.Id);
    static int Count => ToolList.All.Count(IsVisible);
    public static ToolDef First => ToolList.All.FirstOrDefault(IsVisible) ?? ToolList.All[0];

    /// <summary>Последний видимый инструмент скрыть нельзя: меню осталось бы пустым.</summary>
    static bool CanHide(params ToolDef[] tools) => ToolList.All.Any(t => IsVisible(t) && !tools.Contains(t));

    static void Set(bool visible, params ToolDef[] tools)
    {
        if (!visible && !CanHide(tools)) return;
        foreach (var t in tools) if (visible) Hidden.Remove(t.Id); else Hidden.Add(t.Id);
        Prefs.SetString(Key, string.Join(",", Hidden.Order()));
    }

    /// <summary>Окно настроек: галочки инструментов по разделам.</summary>
    public static void Show(Window owner, Action changed, Action closed)
    {
        var checks = new List<(ToolDef Tool, CheckBox Box)>();
        var links = new List<(ToolDef[] Tools, Button Button)>();
        var count = Ui.Text("", 13, Ui.Secondary);
        Button all = null!;
        var busy = false;

        void Refresh()
        {
            busy = true;
            foreach (var (t, box) in checks)
            {
                box.IsChecked = IsVisible(t);
                box.IsEnabled = !IsVisible(t) || CanHide(t);
            }
            foreach (var (tools, b) in links)
            {
                var full = tools.All(IsVisible);
                b.Content = Ui.Text(full ? "Скрыть раздел" : "Показать раздел", 12, Ui.Accent);
                b.IsEnabled = !full || CanHide(tools);
            }
            count.Text = $"В меню {Count} из {ToolList.All.Length}";
            all.IsEnabled = Count < ToolList.All.Length;
            busy = false;
            changed();
        }

        Control Section(string name)
        {
            var tools = ToolList.All.Where(t => t.Section == name).ToArray();
            var link = new Button { Background = Brushes.Transparent, Padding = new Thickness(6, 2) };
            link.Click += (_, _) => { Set(!tools.All(IsVisible), tools); Refresh(); };
            links.Add((tools, link));
            var p = Ui.V(0, Ui.Row(8, Ui.Headline(name), link));
            foreach (var t in tools)
            {
                var box = Ui.Check("", IsVisible(t), v => { if (busy) return; Set(v, t); Refresh(); });
                box.Content = Ui.H(8, Ui.Icon(t.Icon, 16, Ui.Accent), Ui.Text(t.Title));
                box.MinHeight = 28;
                checks.Add((t, box));
                p.Children.Add(box);
            }
            return p;
        }

        var s = ToolList.Sections;
        var left = Ui.V(14, Section(s[0]), Section(s[2]));
        var right = Ui.V(14, Section(s[1]), Section(s[3]));
        left.VerticalAlignment = right.VerticalAlignment = VerticalAlignment.Top;
        var w = new Window
        {
            Title = "Настройки", Width = 640, SizeToContent = SizeToContent.Height, CanResize = false,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, Background = new SolidColorBrush(Color.Parse("#15191E")),
        };
        all = Ui.Button("Показать все", () => { Set(true, ToolList.All); Refresh(); });
        count.VerticalAlignment = VerticalAlignment.Center;
        var status = Ui.Text("", 13, Ui.Secondary);
        var check = Ui.Button("Проверить", () => { if (Updates.Available != null) Updates.Open(); else _ = Updates.Check(); });
        void ShowUpdate()
        {
            status.Text = Updates.Status; check.IsEnabled = !Updates.Checking;
            check.Content = Updates.Available != null ? "Открыть страницу" : "Проверить";
        }
        Updates.Changed += ShowUpdate;
        ShowUpdate();
        var version = Ui.Text($"Версия {Updates.Version}"); version.VerticalAlignment = status.VerticalAlignment = VerticalAlignment.Center;
        var updates = new Border { BorderBrush = Ui.CardBorder, BorderThickness = new Thickness(0, 1, 0, 0), Padding = new Thickness(0, 10, 0, 0),
            Child = Ui.V(6, Ui.Row(12, Ui.H(12, version, Ui.Check("Раз в сутки проверять обновления", Updates.Auto, v => Updates.Auto = v)), check), status) };
        var body = Ui.V(14, Ui.Headline("Настройки"),
            Ui.Caption("Отметьте инструменты, которые нужны в боковом меню. Скрытые не выключаются: мониторинг и проверка сертификатов продолжают работать."),
            Ui.Columns(28, left, right), updates,
            Ui.Row(12, Ui.H(12, all, count), Ui.Button("Готово", w.Close, accent: true)));
        body.Margin = new Thickness(18);
        w.Content = Ui.Scroll(body);
        w.MaxHeight = 760;
        w.Closed += (_, _) => { Updates.Changed -= ShowUpdate; closed(); };
        Refresh();
        w.ShowDialog(owner);
    }
}
