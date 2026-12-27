using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Numerics;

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
