using System.IO.Pipes;
using System.Runtime.Versioning;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Microsoft.Win32;
using SysAdminTool.Tools;

namespace SysAdminTool.Core;

/// <summary>Работа без окна: программа остаётся в трее.</summary>
public static class BackgroundMode
{
    public static bool Enabled
    {
        get => Prefs.Bool("monitor.background");
        set { Prefs.SetBool("monitor.background", value); Tray.Update(); }
    }
}

/// <summary>Автозапуск при входе в Windows (раздел Run текущего пользователя, прав администратора не нужно).</summary>
public static class Autostart
{
    const string Key = @"Software\Microsoft\Windows\CurrentVersion\Run", Name = "SysAdminTool";
    static string Command => $"\"{Environment.ProcessPath}\" --background";

    public static bool Supported => OperatingSystem.IsWindows();
    public static bool Enabled => OperatingSystem.IsWindows() && Read() != null;

    [SupportedOSPlatform("windows")]
    static string? Read()
    {
        try { using var k = Registry.CurrentUser.OpenSubKey(Key); return k?.GetValue(Name) as string; }
        catch { return null; }
    }

    /// <summary>Текст ошибки или null.</summary>
    public static string? Set(bool on)
    {
        if (!OperatingSystem.IsWindows()) return "Автозапуск доступен только в Windows";
        try
        {
            using var k = Registry.CurrentUser.CreateSubKey(Key);
            if (on) k.SetValue(Name, Command); else k.DeleteValue(Name, false);
            return null;
        }
        catch (Exception e) { return $"Не удалось изменить автозапуск: {e.Message}"; }
    }

    /// <summary>Программу могли переложить в другую папку: обновляем путь.</summary>
    public static void Refresh()
    {
        if (OperatingSystem.IsWindows() && Read() is { } old && old != Command) Set(true);
    }
}

/// <summary>Одна копия программы на пользователя: иначе две копии проверяли бы узлы и затирали настройки друг друга.</summary>
public static class SingleInstance
{
    static readonly string Name = "SysAdminTool-" + Convert.ToHexString(
        System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(Environment.UserDomainName + "/" + Environment.UserName)))[..16];
    static Mutex? _mutex;

    /// <summary>true — мы первые; false — другая копия работает и покажет своё окно.</summary>
    public static bool Claim()
    {
        try
        {
            _mutex = new Mutex(true, Name, out var first);
            if (first) return true;
            using var c = new NamedPipeClientStream(".", Name, PipeDirection.Out, PipeOptions.CurrentUserOnly);
            c.Connect(2000);
            c.WriteByte(1);
            return false;
        }
        catch { return true; }   // прежняя копия не отвечает (например, закрывается) — работаем
    }

    public static void Listen(Action show) => Task.Run(async () =>
    {
        while (true)
        {
            try
            {
                using var s = new NamedPipeServerStream(Name, PipeDirection.In, 1, PipeTransmissionMode.Byte, PipeOptions.CurrentUserOnly | PipeOptions.Asynchronous);
                await s.WaitForConnectionAsync();
                if (s.ReadByte() == 1) show();
            }
            catch { await Task.Delay(1000); }
        }
    });
}

/// <summary>Значок в трее: число недоступных узлов, открыть окно, пауза, выход.</summary>
public static class Tray
{
    static TrayIcon? _icon;
    static IClassicDesktopStyleApplicationLifetime? _desktop;
    static MonitorTool? _monitor;
    static Bitmap? _base;
    static int _shownDown = -1;
    static readonly NativeMenuItem Summary = new() { IsEnabled = false }, Toggle = new();

    public static bool Quitting { get; private set; }

    public static void Setup(Application app, IClassicDesktopStyleApplicationLifetime desktop, MainWindow window)
    {
        _desktop = desktop;
        desktop.ShutdownRequested += (_, _) => { Quitting = true; MonitorHistory.FlushAll(); };
        _monitor = window.Get<MonitorTool>();
        try { _base = new Bitmap(Avalonia.Platform.AssetLoader.Open(new Uri("avares://SysAdminTool/Assets/AppIcon.png"))); } catch { }
        var open = new NativeMenuItem("Открыть SysAdmin Tool");
        open.Click += (_, _) => window.Reveal();
        Toggle.Click += (_, _) => _monitor.Toggle();
        var quit = new NativeMenuItem("Выход");
        quit.Click += (_, _) => Quit();
        _icon = new TrayIcon
        {
            Menu = new NativeMenu { Items = { Summary, new NativeMenuItemSeparator(), open, Toggle, new NativeMenuItemSeparator(), quit } },
            IsVisible = false,
        };
        _icon.Clicked += (_, _) => window.Reveal();
        TrayIcon.SetIcons(app, [_icon]);
        _monitor.Changed += Update;
        Update();
    }

    public static void Update()
    {
        if (_icon == null || _monitor == null || Quitting) return;
        Summary.Header = _monitor.Summary;
        Toggle.Header = _monitor.Running ? "Остановить мониторинг" : "Начать мониторинг";
        _icon.ToolTipText = $"SysAdmin Tool — {_monitor.Summary}";
        var down = _monitor.DownCount;
        if (down != _shownDown)
        {
            _shownDown = down;
            if (Draw(down) is { } i) _icon.Icon = i;
        }
        _icon.IsVisible = BackgroundMode.Enabled;
    }

    /// <summary>Значок программы, при падениях — с красным кружком и числом.</summary>
    static WindowIcon? Draw(int down)
    {
        if (_base == null) return null;
        try
        {
            const int n = 64;
            var bmp = new RenderTargetBitmap(new PixelSize(n, n));
            using (var c = bmp.CreateDrawingContext())
            {
                c.DrawImage(_base, new Rect(0, 0, n, n));
                if (down > 0)
                {
                    c.DrawEllipse(Ui.Red, null, new Point(42, 42), 22, 22);
                    var t = new FormattedText(down > 9 ? "9+" : $"{down}", System.Globalization.CultureInfo.InvariantCulture, FlowDirection.LeftToRight,
                        new Typeface(FontFamily.Default, FontStyle.Normal, FontWeight.Bold), down > 9 ? 26 : 34, Brushes.White);
                    c.DrawText(t, new Point(42 - t.Width / 2, 42 - t.Height / 2));
                }
            }
            return new WindowIcon(bmp);
        }
        catch { return null; }
    }

    public static void Quit()
    {
        if (Quitting) return;
        Quitting = true;
        MonitorHistory.FlushAll();
        if (_icon != null) _icon.IsVisible = false;
        _desktop?.Shutdown();
    }
}
