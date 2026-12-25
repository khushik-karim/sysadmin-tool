using System.Globalization;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;

namespace SysAdminTool.Core;

public static class Fmt
{
    static readonly CultureInfo Ru = new("ru-RU");

    /// <summary>Число с заданным количеством знаков после запятой (через точку, как в выводе утилит).</summary>
    public static string F(this double v, int digits = 1) => v.ToString("F" + digits, CultureInfo.InvariantCulture);
    public static string Ms(double? v, int digits = 1) => v is { } x ? $"{x.F(digits)} мс" : "—";
    public static string Date(DateTime d) => d.ToString("d MMM yyyy", Ru);
    public static string DateTimeShort(DateTime d) => d.ToString("d MMM HH:mm", Ru);
    public static string Time(DateTime d) => d.ToString("HH:mm:ss", Ru);

    public static string Bytes(long b) => b switch
    {
        < 1024 => $"{b} Б",
        < 1024 * 1024 => $"{b / 1024.0:0.#} КБ",
        < 1024L * 1024 * 1024 => $"{b / 1048576.0:0.#} МБ",
        _ => $"{b / 1073741824.0:0.##} ГБ",
    };

    public static string Duration(TimeSpan t) =>
        t.TotalDays >= 1 ? $"{(int)t.TotalDays} д {t.Hours} ч" :
        t.TotalHours >= 1 ? $"{(int)t.TotalHours} ч {t.Minutes} мин" :
        t.TotalMinutes >= 1 ? $"{(int)t.TotalMinutes} мин" : $"{Math.Max(0, (int)t.TotalSeconds)} с";

    /// <summary>Склонение: 1 день, 2 дня, 5 дней.</summary>
    public static string Plural(long n, string one, string few, string many)
    {
        var m10 = Math.Abs(n) % 10; var m100 = Math.Abs(n) % 100;
        var w = m10 == 1 && m100 != 11 ? one : m10 is >= 2 and <= 4 && (m100 < 12 || m100 > 14) ? few : many;
        return $"{n} {w}";
    }
}

public static class Validator
{
    /// <summary>Имя узла или IP из ввода: без схемы, пути и пробелов; null — некорректно.</summary>
    public static string? Host(string? s)
    {
        if (string.IsNullOrWhiteSpace(s)) return null;
        var h = s.Trim();
        var i = h.IndexOf("://", StringComparison.Ordinal);
        if (i >= 0) h = h[(i + 3)..];
        if (!h.StartsWith('[')) { var slash = h.IndexOf('/'); if (slash >= 0) h = h[..slash]; }
        h = h.Trim('[', ']');
        if (h.Length == 0 || h.Length > 253 || h[0] == '-' || h.Any(char.IsWhiteSpace)) return null;
        if (IPAddress.TryParse(h, out _)) return h;
        // хост:порт → хост
        if (h.Count(c => c == ':') == 1) h = h[..h.IndexOf(':')];
        return h.All(c => char.IsLetterOrDigit(c) || c is '.' || c is '-' || c is '_') ? h.TrimEnd('.') : null;
    }

    /// <summary>Разрешение имени в адрес (сначала IPv4).</summary>
    public static async Task<IPAddress?> ResolveAsync(string host)
    {
        if (IPAddress.TryParse(host, out var ip)) return ip;
        try
        {
            var list = await Dns.GetHostAddressesAsync(host);
            return list.FirstOrDefault(a => a.AddressFamily == AddressFamily.InterNetwork) ?? list.FirstOrDefault();
        }
        catch { return null; }
    }
}

/// <summary>ICMP-эхо без прав администратора (в Windows — через IcmpSendEcho).</summary>
public static class Icmp
{
    public sealed record Reply(IPStatus Status, IPAddress? From, double? Ms);

    static readonly byte[] Payload = Enumerable.Range(0, 32).Select(i => (byte)('a' + i % 23)).ToArray();

    public static async Task<Reply> SendAsync(IPAddress addr, int timeoutMs = 2000, int ttl = 128)
    {
        using var p = new Ping();
        var sw = System.Diagnostics.Stopwatch.StartNew();
        try
        {
            var r = await p.SendPingAsync(addr, TimeSpan.FromMilliseconds(timeoutMs), Payload, new PingOptions(ttl, true));
            var wall = sw.Elapsed.TotalMilliseconds;
            double? ms = r.Status is IPStatus.Success or IPStatus.TtlExpired or IPStatus.TimeExceeded
                ? (r.RoundtripTime > 0 ? r.RoundtripTime : Math.Max(0.1, Math.Min(wall, 1)))
                : null;
            // Windows округляет время до миллисекунд; для быстрых ответов берём точное «настенное» время
            if (ms is { } m && m <= 1 && wall < 5) ms = Math.Max(0.05, wall);
            return new Reply(r.Status, r.Address != null && !r.Address.Equals(IPAddress.Any) ? r.Address : null, ms);
        }
        catch (PingException e) when (e.InnerException is SocketException se)
        {
            return new Reply(IPStatus.Unknown, null, null) { };
        }
        catch
        {
            return new Reply(IPStatus.Unknown, null, null);
        }
    }

    public static bool Reached(IPStatus s) => s == IPStatus.Success;
    public static bool Expired(IPStatus s) => s is IPStatus.TtlExpired or IPStatus.TimeExceeded;
}
