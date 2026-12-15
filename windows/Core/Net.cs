using System.Diagnostics;
using System.IO.Compression;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Numerics;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace SysAdminTool.Core;

public static class IPv4
{
    /// <summary>Строгий разбор «a.b.c.d» без DNS-запросов.</summary>
    public static long? Parse(string s)
    {
        var parts = s.Trim().Split('.');
        if (parts.Length != 4) return null;
        long v = 0;
        foreach (var p in parts)
        {
            if (p.Length == 0 || p.Length > 3 || !p.All(char.IsAsciiDigit)) return null;
            var n = int.Parse(p);
            if (n > 255) return null;
            v = (v << 8) | (uint)n;
        }
        return v;
    }

    public static string Str(long v) => $"{(v >> 24) & 0xFF}.{(v >> 16) & 0xFF}.{(v >> 8) & 0xFF}.{v & 0xFF}";

    public static long Mask(int prefix) => prefix == 0 ? 0 : (0xFFFFFFFFL << (32 - prefix)) & 0xFFFFFFFFL;

    public static int? PrefixFromMask(string m)
    {
        var v = Parse(m);
        if (v == null) return null;
        var p = BitOperations.PopCount((ulong)v.Value);
        return Mask(p) == v ? p : null;
    }

    public static string Binary(long v) =>
        string.Join('.', Enumerable.Range(0, 4).Select(i => Convert.ToString((v >> (24 - i * 8)) & 0xFF, 2).PadLeft(8, '0')));

    public static bool IsPrivate(string ip)
    {
        var v = Parse(ip);
        if (v == null) return false;
        bool In(string net, int p) => (v.Value & Mask(p)) == Parse(net);
        return In("10.0.0.0", 8) || In("172.16.0.0", 12) || In("192.168.0.0", 16) || In("169.254.0.0", 16);
    }

    public static string Kind(long v)
    {
        bool In(string net, int p) => (v & Mask(p)) == Parse(net);
        if (In("10.0.0.0", 8) || In("172.16.0.0", 12) || In("192.168.0.0", 16)) return "Частный (RFC 1918)";
        if (In("127.0.0.0", 8)) return "Loopback";
        if (In("169.254.0.0", 16)) return "Link-local (APIPA)";
        if (In("100.64.0.0", 10)) return "CGNAT (RFC 6598)";
        if (In("224.0.0.0", 4)) return "Multicast";
        if (In("240.0.0.0", 4)) return "Зарезервирован";
        if (In("0.0.0.0", 8)) return "«Эта сеть»";
        if (In("192.0.2.0", 24) || In("198.51.100.0", 24) || In("203.0.113.0", 24)) return "Документация (TEST-NET)";
        if (In("198.18.0.0", 15)) return "Бенчмаркинг";
        return "Публичный";
    }

    public static string Klass(long v) => (v >> 24) switch
    {
        <= 127 => "A",
        <= 191 => "B",
        <= 223 => "C",
        <= 239 => "D (multicast)",
        _ => "E",
    };
}

public record IPv4Result(long Address, int Prefix)
{
    public long MaskV => IPv4.Mask(Prefix);
    public long Wildcard => ~MaskV & 0xFFFFFFFFL;
    public long Network => Address & MaskV;
    public long Broadcast => Network | Wildcard;
    public long Total => 1L << (32 - Prefix);
    public long Hosts => Prefix switch { 32 => 1, 31 => 2, _ => Total - 2 };
    public long FirstHost => Prefix >= 31 ? Network : Network + 1;
    public long LastHost => Prefix >= 31 ? Broadcast : Broadcast - 1;
    public string ReverseZone
    {
        get
        {
            long[] o = [(Network >> 24) & 0xFF, (Network >> 16) & 0xFF, (Network >> 8) & 0xFF, Network & 0xFF];
            return string.Join('.', o.Take(Math.Max(1, Prefix / 8)).Reverse()) + ".in-addr.arpa";
        }
    }
}

public static class IPv6
{
    public static byte[]? Parse(string s)
    {
        if (!s.Contains(':') || !s.All(c => char.IsAsciiLetterOrDigit(c) || c == ':' || c == '.')) return null;
        return IPAddress.TryParse(s, out var a) && a.AddressFamily == AddressFamily.InterNetworkV6 ? a.GetAddressBytes() : null;
    }

    /// <summary>RFC 5952: самая длинная серия нулевых групп (от двух) заменяется на «::».</summary>
    public static string Compressed(byte[] b)
    {
        var groups = Enumerable.Range(0, 8).Select(i => ((b[i * 2] << 8) | b[i * 2 + 1]).ToString("x")).ToList();
        int bestStart = -1, bestLen = 0, k = 0;
        while (k < groups.Count)
        {
            if (groups[k] == "0")
            {
                var j = k;
                while (j < groups.Count && groups[j] == "0") j++;
                if (j - k > bestLen && j - k > 1) { bestStart = k; bestLen = j - k; }
                k = j;
            }
            else k++;
        }
        if (bestStart < 0) return string.Join(':', groups);
        return string.Join(':', groups.Take(bestStart)) + "::" + string.Join(':', groups.Skip(bestStart + bestLen));
    }

    public static string Expanded(byte[] b) =>
        string.Join(':', Enumerable.Range(0, 8).Select(i => $"{b[i * 2]:x2}{b[i * 2 + 1]:x2}"));

    public static byte[] Apply(byte[] b, int prefix, bool fillOnes)
    {
        var r = new byte[16];
        for (var i = 0; i < 16; i++)
        {
            var bits = Math.Clamp(prefix - i * 8, 0, 8);
            var m = bits == 0 ? 0 : (0xFF << (8 - bits)) & 0xFF;
            r[i] = (byte)(fillOnes ? (b[i] & m) | (~m & 0xFF) : b[i] & m);
        }
        return r;
    }

    public static string Kind(byte[] u)
    {
        if (u.All(x => x == 0)) return "Неуказанный (::)";
        if (u.Take(15).All(x => x == 0) && u[15] == 1) return "Loopback (::1)";
        if (u[0] == 0xFE && (u[1] & 0xC0) == 0x80) return "Link-local (fe80::/10)";
        if ((u[0] & 0xFE) == 0xFC) return "Unique local (fc00::/7)";
        if (u[0] == 0xFF) return "Multicast (ff00::/8)";
        if (u[0] == 0x20 && u[1] == 0x01 && u[2] == 0x0D && u[3] == 0xB8) return "Документация (2001:db8::/32)";
        if ((u[0] & 0xE0) == 0x20) return "Global unicast (2000::/3)";
        return "Другой";
    }

    public static string Count(int prefix)
    {
        var bits = 128 - prefix;
        return bits < 63 ? (1L << bits).ToString() : $"2^{bits} ≈ {Math.Pow(2, bits):0.000e+00}";
    }
}

/// <summary>
/// Производитель сетевого устройства по первым трём байтам MAC (реестр IEEE MA-L).
/// База — raw DEFLATE текста «AABBCC&lt;TAB&gt;Название», общая с macOS и Android.
/// </summary>
public static class Oui
{
    static volatile Dictionary<int, string> _table = new();

    public static void Load()
    {
        if (_table.Count > 0) return;
        try
        {
            using var raw = typeof(Oui).Assembly.GetManifestResourceStream("oui.deflate")!;
            using var z = new DeflateStream(raw, CompressionMode.Decompress);
            using var rd = new StreamReader(z, Encoding.UTF8);
            var map = new Dictionary<int, string>(48_000);
            while (rd.ReadLine() is { } line)
            {
                if (line.Length > 7 && line[6] == '\t' && int.TryParse(line.AsSpan(0, 6), System.Globalization.NumberStyles.HexNumber, null, out var k))
                    map[k] = line[7..];
            }
            _table = map;
        }
        catch { }
    }

    static int[]? Bytes(string mac)
    {
        var parts = mac.Split(':', '-');
        if (parts.Length != 6) return null;
        var b = new int[6];
        for (var i = 0; i < 6; i++)
            if (!int.TryParse(parts[i], System.Globalization.NumberStyles.HexNumber, null, out b[i]) || b[i] > 255) return null;
        return b;
    }

    public static string? Vendor(string mac)
    {
        var b = Bytes(mac);
        return b == null ? null : _table.GetValueOrDefault((b[0] << 16) | (b[1] << 8) | b[2]);
    }

    /// <summary>Локально администрируемый адрес: «частный» случайный MAC телефонов и ноутбуков.</summary>
    public static bool IsLocallyAdministered(string mac) => Bytes(mac) is { } b && (b[0] & 0x02) != 0;

    public static string Describe(string? mac)
    {
        if (string.IsNullOrEmpty(mac)) return "";
        return Vendor(mac) ?? (IsLocallyAdministered(mac) ? "Случайный (частный) MAC" : "");
    }

    /// <summary>MAC в едином виде aa:bb:cc:dd:ee:ff.</summary>
    public static string Normalize(string mac)
    {
        var parts = mac.Trim().Replace('-', ':').Split(':');
        return parts.Length == 6 ? string.Join(':', parts.Select(p => p.PadLeft(2, '0').ToLowerInvariant())) : mac.Trim().ToLowerInvariant();
    }
}

/// <summary>Небольшие списки и настройки в %APPDATA%\SysAdminTool\settings.json.</summary>
public static class Prefs
{
    static readonly object Lock = new();
    static JsonObject? _root;

    static string Dir => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "SysAdminTool");
    static string FilePath => Path.Combine(Dir, "settings.json");

    static JsonObject Root
    {
        get
        {
            if (_root != null) return _root;
            try { _root = JsonNode.Parse(File.ReadAllText(FilePath)) as JsonObject; } catch { }
            return _root ??= new JsonObject();
        }
    }

    static void Save()
    {
        try
        {
            Directory.CreateDirectory(Dir);
            var tmp = FilePath + ".tmp";
            File.WriteAllText(tmp, Root.ToJsonString(new JsonSerializerOptions { WriteIndented = true }));
            File.Move(tmp, FilePath, true);
        }
        catch { }
    }

    public static string? String(string key) { lock (Lock) return Root[key]?.GetValue<string>(); }
    public static void SetString(string key, string v) { lock (Lock) { Root[key] = v; Save(); } }
    public static bool Bool(string key, bool def = false) { lock (Lock) return Root[key]?.GetValue<bool>() ?? def; }
    public static void SetBool(string key, bool v) { lock (Lock) { Root[key] = v; Save(); } }
    public static long Long(string key, long def = 0) { lock (Lock) return Root[key]?.GetValue<long>() ?? def; }
    public static void SetLong(string key, long v) { lock (Lock) { Root[key] = v; Save(); } }

    public static List<T> List<T>(string key)
    {
        lock (Lock)
        {
            try { return Root[key]?.Deserialize<List<T>>(JsonOpts) ?? []; } catch { return []; }
        }
    }

    public static void SetList<T>(string key, List<T> items)
    {
        lock (Lock) { Root[key] = JsonSerializer.SerializeToNode(items, JsonOpts); Save(); }
    }

    static readonly JsonSerializerOptions JsonOpts = new() { IncludeFields = true };
}

/// <summary>Системные уведомления: в Windows — всплывающее уведомление, плюс сообщение в окне приложения.</summary>
public static class Notifier
{
    /// <summary>Показ уведомления внутри окна (подключает главное окно).</summary>
    public static Action<string, string>? InApp;

    public static void Send(string title, string body)
    {
        Avalonia.Threading.Dispatcher.UIThread.Post(() => InApp?.Invoke(title, body));
        Task.Run(() =>
        {
            try
            {
                if (OperatingSystem.IsWindows()) WindowsToast(title, body);
                else if (OperatingSystem.IsMacOS())
                    Shell.Run("osascript", ["-e", $"display notification {AppleQuote(body)} with title {AppleQuote(title)}"], 5000);
            }
            catch { }
        });
    }

    static string AppleQuote(string s) => "\"" + s.Replace("\\", "\\\\").Replace("\"", "\\\"") + "\"";

    /// <summary>Тост Windows 10/11 через встроенный PowerShell (без сторонних модулей).</summary>
    static void WindowsToast(string title, string body)
    {
        static string X(string s) => System.Security.SecurityElement.Escape(s) ?? "";
        var xml = $"<toast><visual><binding template='ToastGeneric'><text>{X(title)}</text><text>{X(body)}</text></binding></visual></toast>";
        var script =
            "[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null;" +
            "[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null;" +
            "$x = New-Object Windows.Data.Xml.Dom.XmlDocument; $x.LoadXml($env:SAT_TOAST);" +
            "$app = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\\WindowsPowerShell\\v1.0\\powershell.exe';" +
            "[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($app).Show([Windows.UI.Notifications.ToastNotification]::new($x))";
        var psi = new ProcessStartInfo("powershell.exe")
        {
            UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardOutput = true, RedirectStandardError = true,
        };
        foreach (var a in new[] { "-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden", "-Command", script }) psi.ArgumentList.Add(a);
        psi.Environment["SAT_TOAST"] = xml;
        using var p = Process.Start(psi);
        p?.WaitForExit(10000);
    }
}

/// <summary>Запуск системных утилит (arp, netsh, ipconfig) без окна консоли.</summary>
public static class Shell
{
    public record Result(int Code, string Out);

    public static Result Run(string exe, IEnumerable<string> args, int timeoutMs = 15000)
    {
        try
        {
            var psi = new ProcessStartInfo(exe)
            {
                UseShellExecute = false, CreateNoWindow = true,
                RedirectStandardOutput = true, RedirectStandardError = true,
                StandardOutputEncoding = OperatingSystem.IsWindows() ? ConsoleEncoding() : Encoding.UTF8,
            };
            foreach (var a in args) psi.ArgumentList.Add(a);
            using var p = Process.Start(psi)!;
            var outTask = p.StandardOutput.ReadToEndAsync();
            var errTask = p.StandardError.ReadToEndAsync();
            if (!p.WaitForExit(timeoutMs)) { try { p.Kill(true); } catch { } return new Result(-1, "превышено время ожидания"); }
            return new Result(p.ExitCode, outTask.Result + errTask.Result);
        }
        catch (Exception e)
        {
            return new Result(-1, e.Message);
        }
    }

    /// <summary>Кодировка вывода консольных утилит Windows (OEM: cp866 в русской Windows).</summary>
    static Encoding ConsoleEncoding()
    {
        try
        {
            Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
            return Encoding.GetEncoding(System.Globalization.CultureInfo.CurrentCulture.TextInfo.OEMCodePage);
        }
        catch { return Encoding.UTF8; }
    }

    /// <summary>Открыть ссылку или программу (браузер, ssh://).</summary>
    public static void Open(string target)
    {
        try { Process.Start(new ProcessStartInfo(target) { UseShellExecute = true }); }
        catch
        {
            try
            {
                if (OperatingSystem.IsMacOS()) Process.Start("open", target);
                else if (OperatingSystem.IsLinux()) Process.Start("xdg-open", target);
            }
            catch { }
        }
    }
}

/// <summary>Сведения об интерфейсах, шлюзе и подсетях этого компьютера.</summary>
public static class NetInfo
{
    public record Iface(string Name, string Description, string Type, string Mac, List<string> V4, List<string> V6,
        List<int> Prefixes, List<string> Gateways, List<string> Dns, long Speed, bool Up);

    public static List<Iface> Interfaces()
    {
        var list = new List<Iface>();
        foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
        {
            if (ni.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
            IPInterfaceProperties p;
            try { p = ni.GetIPProperties(); } catch { continue; }
            var v4 = new List<string>(); var v6 = new List<string>(); var pre = new List<int>();
            foreach (var u in p.UnicastAddresses)
            {
                if (u.Address.AddressFamily == AddressFamily.InterNetwork) { v4.Add(u.Address.ToString()); pre.Add(u.PrefixLength); }
                else if (u.Address.AddressFamily == AddressFamily.InterNetworkV6) v6.Add(u.Address.ToString());
            }
            var gw = p.GatewayAddresses.Select(g => g.Address.ToString().Split('%')[0]).Where(g => g != "0.0.0.0" && g != "::").Distinct().ToList();
            var dns = p.DnsAddresses.Select(d => d.ToString().Split('%')[0]).Where(d => !d.StartsWith("fec0")).Distinct().ToList();
            string mac = "";
            try
            {
                var b = ni.GetPhysicalAddress().GetAddressBytes();
                if (b.Length == 6) mac = string.Join(':', b.Select(x => x.ToString("x2")));
            }
            catch { }
            long speed = 0;
            try { speed = ni.Speed; } catch { }
            list.Add(new Iface(ni.Name, ni.Description, TypeName(ni.NetworkInterfaceType), mac, v4, v6, pre, gw, dns,
                speed, ni.OperationalStatus == OperationalStatus.Up));
        }
        // сначала активные с IPv4 и шлюзом
        return list.OrderByDescending(i => i.Up).ThenByDescending(i => i.Gateways.Count > 0).ThenByDescending(i => i.V4.Count > 0).ToList();
    }

    static string TypeName(NetworkInterfaceType t) => t switch
    {
        NetworkInterfaceType.Wireless80211 => "Wi-Fi",
        NetworkInterfaceType.Ethernet or NetworkInterfaceType.GigabitEthernet or NetworkInterfaceType.FastEthernetT => "Ethernet",
        NetworkInterfaceType.Ppp => "PPP",
        NetworkInterfaceType.Tunnel => "Туннель",
        _ => t.ToString(),
    };

    /// <summary>Основной интерфейс: активный, с IPv4 и шлюзом.</summary>
    public static Iface? Primary() =>
        Interfaces().FirstOrDefault(i => i.Up && i.V4.Count > 0 && i.Gateways.Count > 0)
        ?? Interfaces().FirstOrDefault(i => i.Up && i.V4.Any(a => !a.StartsWith("169.254")));

    /// <summary>Подсеть основного интерфейса: (адрес, префикс).</summary>
    public static (string Ip, int Prefix)? PrimarySubnet()
    {
        var p = Primary();
        if (p == null) return null;
        for (var i = 0; i < p.V4.Count; i++)
            if (!p.V4[i].StartsWith("169.254")) return (p.V4[i], i < p.Prefixes.Count ? p.Prefixes[i] : 24);
        return null;
    }

    public static string? Gateway() => Primary()?.Gateways.FirstOrDefault(g => g.Contains('.')) ?? Primary()?.Gateways.FirstOrDefault();

    public static string FormatSpeed(long bps) => bps switch
    {
        <= 0 => "—",
        >= 1_000_000_000 => $"{bps / 1e9:0.#} Гбит/с",
        _ => $"{bps / 1e6:0} Мбит/с",
    };
}
