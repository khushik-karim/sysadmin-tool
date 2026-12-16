using System.Runtime.InteropServices;
using System.Text;

namespace SysAdminTool.Core;

/// <summary>
/// Native Wifi API Windows (wlanapi.dll): список сетей вокруг и текущее подключение.
/// Не зависит от языка системы, в отличие от разбора вывода netsh.
/// В Windows 11 24H2+ для имён сетей и BSSID нужно разрешение «Расположение» для классических приложений.
/// </summary>
public static class WlanApi
{
    public sealed record Bss(string Ssid, string Bssid, int Rssi, int Quality, int FreqMhz, int Channel, int WidthMhz,
        string Phy, string Security, bool Mine);

    public sealed record Connection(string Interface, string Profile, string Ssid, string Bssid, string Phy, int Quality,
        int RxMbps, int TxMbps, string Auth, string Cipher);

    public sealed record Snapshot(List<Bss> Networks, Connection? Current, string? Error);

    [DllImport("wlanapi.dll")] static extern uint WlanOpenHandle(uint ver, IntPtr res, out uint negotiated, out IntPtr handle);
    [DllImport("wlanapi.dll")] static extern uint WlanCloseHandle(IntPtr handle, IntPtr res);
    [DllImport("wlanapi.dll")] static extern uint WlanEnumInterfaces(IntPtr handle, IntPtr res, out IntPtr list);
    [DllImport("wlanapi.dll")] static extern uint WlanScan(IntPtr handle, ref Guid iface, IntPtr ssid, IntPtr ie, IntPtr res);
    [DllImport("wlanapi.dll")] static extern uint WlanGetNetworkBssList(IntPtr handle, ref Guid iface, IntPtr ssid, int bssType,
        [MarshalAs(UnmanagedType.Bool)] bool secEnabled, IntPtr res, out IntPtr list);
    [DllImport("wlanapi.dll")] static extern uint WlanQueryInterface(IntPtr handle, ref Guid iface, int opcode, IntPtr res,
        out uint size, out IntPtr data, IntPtr valueType);
    [DllImport("wlanapi.dll")] static extern void WlanFreeMemory(IntPtr p);

    const int OpcodeCurrentConnection = 7;
    const uint ErrorAccessDenied = 5, ErrorServiceNotActive = 1062, ErrorNotFound = 1168;

    /// <summary>Запросить у драйвера новое сканирование (результат через 2–4 секунды).</summary>
    public static void Scan()
    {
        if (!OperatingSystem.IsWindows()) return;
        try
        {
            if (WlanOpenHandle(2, IntPtr.Zero, out _, out var h) != 0) return;
            try
            {
                foreach (var (g, _) in Interfaces(h))
                {
                    var guid = g;
                    WlanScan(h, ref guid, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
                }
            }
            finally { WlanCloseHandle(h, IntPtr.Zero); }
        }
        catch { }
    }

    public static Snapshot Read()
    {
        if (!OperatingSystem.IsWindows()) return new([], null, "Wi-Fi анализатор работает в Windows");
        IntPtr h;
        try
        {
            var rc = WlanOpenHandle(2, IntPtr.Zero, out _, out h);
            if (rc == ErrorServiceNotActive) return new([], null, "Служба автонастройки WLAN не запущена — на компьютере нет Wi-Fi или он отключён");
            if (rc != 0) return new([], null, $"Wi-Fi недоступен (код {rc})");
        }
        catch (DllNotFoundException) { return new([], null, "В системе нет компонента Wi-Fi (wlanapi.dll)"); }

        try
        {
            var ifaces = Interfaces(h);
            if (ifaces.Count == 0) return new([], null, "Wi-Fi адаптер не найден");
            var nets = new List<Bss>();
            Connection? current = null;
            string? error = null;
            foreach (var (g, desc) in ifaces)
            {
                var guid = g;
                var conn = QueryConnection(h, guid, desc, out var connBssid);
                current ??= conn;
                var rc = WlanGetNetworkBssList(h, ref guid, IntPtr.Zero, 3, false, IntPtr.Zero, out var list);
                if (rc == ErrorAccessDenied)
                {
                    error = "Windows не даёт приложению список сетей: включите «Параметры → Конфиденциальность и защита → Расположение» " +
                            "и «Разрешить классическим приложениям доступ к расположению», затем нажмите «Обновить».";
                    continue;
                }
                if (rc != 0) continue;
                try { nets.AddRange(ParseBssList(list, connBssid)); }
                finally { WlanFreeMemory(list); }
            }
            // Одна запись на BSSID, лучшая по сигналу
            nets = nets.GroupBy(n => n.Bssid).Select(g => g.OrderByDescending(n => n.Rssi).First())
                .OrderByDescending(n => n.Mine).ThenByDescending(n => n.Rssi).ToList();
            return new(nets, current, nets.Count == 0 ? error : null);
        }
        catch (Exception e) { return new([], null, "Ошибка Wi-Fi API: " + e.Message); }
        finally { WlanCloseHandle(h, IntPtr.Zero); }
    }

    public sealed record Link(string Ssid, string Bssid, int Rssi, int Quality, int Channel);

    const int OpcodeChannelNumber = 8, OpcodeRssi = 0x10000102;

    /// <summary>
    /// Быстрое чтение текущего подключения для замеров: SSID, BSSID, RSSI в dBm и канал.
    /// Без сканирования, поэтому подходит для частого опроса. null — нет подключения или не Windows.
    /// </summary>
    public static Link? ReadLink()
    {
        if (!OperatingSystem.IsWindows()) return null;
        try
        {
            if (WlanOpenHandle(2, IntPtr.Zero, out _, out var h) != 0) return null;
            try
            {
                foreach (var (g, desc) in Interfaces(h))
                {
                    var guid = g;
                    var conn = QueryConnection(h, guid, desc, out var bssid);
                    if (conn == null) continue;
                    // RSSI из драйвера; если он недоступен — пересчёт из качества (0…100 % ≈ −100…−50 dBm)
                    var rssi = conn.Quality / 2 - 100;
                    if (WlanQueryInterface(h, ref guid, OpcodeRssi, IntPtr.Zero, out _, out var pr, IntPtr.Zero) == 0)
                    {
                        try { var v = Marshal.ReadInt32(pr); if (v is < 0 and > -127) rssi = v; }
                        finally { WlanFreeMemory(pr); }
                    }
                    var ch = 0;
                    if (WlanQueryInterface(h, ref guid, OpcodeChannelNumber, IntPtr.Zero, out _, out var pc, IntPtr.Zero) == 0)
                    {
                        try { ch = Marshal.ReadInt32(pc); }
                        finally { WlanFreeMemory(pc); }
                    }
                    return new Link(conn.Ssid, bssid ?? "", rssi, conn.Quality, ch);
                }
            }
            finally { WlanCloseHandle(h, IntPtr.Zero); }
        }
        catch { }
        return null;
    }

    static List<(Guid, string)> Interfaces(IntPtr h)
    {
        var res = new List<(Guid, string)>();
        if (WlanEnumInterfaces(h, IntPtr.Zero, out var list) != 0) return res;
        try
        {
            var n = Marshal.ReadInt32(list, 0);
            for (var i = 0; i < n; i++)
            {
                var p = list + 8 + i * 532;
                var guid = Marshal.PtrToStructure<Guid>(p);
                var desc = Marshal.PtrToStringUni(p + 16) ?? "";
                res.Add((guid, desc));
            }
        }
        finally { WlanFreeMemory(list); }
        return res;
    }

    static Connection? QueryConnection(IntPtr h, Guid guid, string desc, out string? bssid)
    {
        bssid = null;
        if (WlanQueryInterface(h, ref guid, OpcodeCurrentConnection, IntPtr.Zero, out _, out var p, IntPtr.Zero) != 0) return null;
        try
        {
            var state = Marshal.ReadInt32(p, 0);
            if (state != 1) return null; // wlan_interface_state_connected
            var profile = Marshal.PtrToStringUni(p + 8) ?? "";
            var a = p + 520;                                   // WLAN_ASSOCIATION_ATTRIBUTES
            var ssid = ReadSsid(a);
            bssid = ReadMac(a + 40);
            var phy = PhyName(Marshal.ReadInt32(a, 48));
            var quality = Marshal.ReadInt32(a, 56);
            var rx = Marshal.ReadInt32(a, 60) / 1000;
            var tx = Marshal.ReadInt32(a, 64) / 1000;
            var s = p + 588;                                   // WLAN_SECURITY_ATTRIBUTES
            var auth = AuthName(Marshal.ReadInt32(s, 8));
            var cipher = CipherName(Marshal.ReadInt32(s, 12));
            return new Connection(desc, profile, ssid, bssid, phy, quality, rx, tx, auth, cipher);
        }
        finally { WlanFreeMemory(p); }
    }

    static List<Bss> ParseBssList(IntPtr list, string? mine)
    {
        var res = new List<Bss>();
        var n = Marshal.ReadInt32(list, 4);
        for (var i = 0; i < n; i++)
        {
            var e = list + 8 + i * 360;
            var ssid = ReadSsid(e);
            var bssid = ReadMac(e + 40);
            var phyCode = Marshal.ReadInt32(e, 52);
            var rssi = Marshal.ReadInt32(e, 56);
            var quality = Marshal.ReadInt32(e, 60);
            var cap = (ushort)Marshal.ReadInt16(e, 88);
            var freq = Marshal.ReadInt32(e, 92) / 1000;
            var ieOff = Marshal.ReadInt32(e, 352);
            var ieSize = Marshal.ReadInt32(e, 356);
            var ie = new byte[Math.Max(0, ieSize)];
            if (ieSize > 0) Marshal.Copy(e + ieOff, ie, 0, ieSize);
            var (width, security, phyIe) = ParseIe(ie, cap, freq);
            var phy = PhyName(phyCode);
            if (phyIe != null && (phy == "—" || string.Compare(phyIe, phy, StringComparison.Ordinal) > 0)) phy = phyIe;
            res.Add(new Bss(ssid, bssid, rssi, quality, freq, Channel(freq), width, phy, security, mine != null && bssid == mine));
        }
        return res;
    }

    static string ReadSsid(IntPtr p)
    {
        var len = Math.Clamp(Marshal.ReadInt32(p), 0, 32);
        var b = new byte[len];
        Marshal.Copy(p + 4, b, 0, len);
        return Encoding.UTF8.GetString(b);
    }

    static string ReadMac(IntPtr p)
    {
        var b = new byte[6];
        Marshal.Copy(p, b, 0, 6);
        return string.Join(':', b.Select(x => x.ToString("x2")));
    }

    public static int Channel(int mhz) => mhz switch
    {
        2484 => 14,
        >= 2412 and < 2484 => (mhz - 2407) / 5,
        >= 5000 and < 5925 => (mhz - 5000) / 5,
        >= 5955 and <= 7115 => (mhz - 5950) / 5,
        _ => 0,
    };

    public static string Band(int mhz) => mhz < 3000 ? "2,4 ГГц" : mhz < 5925 ? "5 ГГц" : "6 ГГц";

    /// <summary>Ширина канала, защита и поколение Wi-Fi по информационным элементам маяка.</summary>
    static (int Width, string Security, string? Phy) ParseIe(byte[] ie, ushort cap, int freq)
    {
        int width = 20;
        bool rsn = false, wpa = false, sae = false, psk = false, eap = false, owe = false, ht = false, vht = false, he = false, eht = false;
        for (var i = 0; i + 2 <= ie.Length;)
        {
            int id = ie[i], len = ie[i + 1];
            if (i + 2 + len > ie.Length) break;
            var d = new ReadOnlySpan<byte>(ie, i + 2, len);
            switch (id)
            {
                case 61 when len >= 2: // HT Operation
                    ht = true;
                    if ((d[1] & 0x03) is 1 or 3 && (d[1] & 0x04) != 0) width = Math.Max(width, 40);
                    break;
                case 45: ht = true; break;
                case 191: vht = true; break;
                case 192 when len >= 3: // VHT Operation
                    vht = true;
                    if (d[0] == 1) width = Math.Max(width, d[2] != 0 && Math.Abs(d[2] - d[1]) == 8 ? 160 : 80);
                    else if (d[0] is 2 or 3) width = 160;
                    break;
                case 48 when len >= 8: // RSN
                {
                    rsn = true;
                    var pairwise = d[6] | (d[7] << 8);
                    var off = 8 + pairwise * 4;
                    if (off + 2 <= len)
                    {
                        var akmCount = d[off] | (d[off + 1] << 8);
                        for (var k = 0; k < akmCount && off + 2 + k * 4 + 4 <= len; k++)
                        {
                            var t = d[off + 2 + k * 4 + 3];
                            if (t is 2 or 6) psk = true;
                            else if (t is 8 or 24) sae = true;
                            else if (t is 1 or 5 or 11 or 12) eap = true;
                            else if (t == 18) owe = true;
                        }
                    }
                    break;
                }
                case 221 when len >= 4 && d[0] == 0x00 && d[1] == 0x50 && d[2] == 0xF2 && d[3] == 1: wpa = true; break;
                case 255 when len >= 1:
                    if (d[0] == 35 || d[0] == 36) he = true;
                    if (d[0] == 106 || d[0] == 108) eht = true;
                    if (d[0] == 36 && len >= 7 && freq >= 5925)
                    {
                        // HE Operation в 6 ГГц: ширина в поле 6 GHz Operation Information
                        var heOpParams = d[1] | (d[2] << 8) | (d[3] << 16);
                        var vhtPresent = (heOpParams & (1 << 14)) != 0;
                        var cohosted = (heOpParams & (1 << 15)) != 0;
                        var sixPresent = (heOpParams & (1 << 17)) != 0;
                        var p = 7 + (vhtPresent ? 3 : 0) + (cohosted ? 1 : 0);
                        if (sixPresent && p + 2 <= len)
                        {
                            var ctrl = d[p + 1] & 0x03;
                            width = Math.Max(width, ctrl switch { 1 => 40, 2 => 80, 3 => 160, _ => 20 });
                        }
                    }
                    break;
            }
            i += 2 + len;
        }
        string sec;
        if (rsn)
        {
            if (sae && psk) sec = "WPA2/WPA3";
            else if (sae) sec = "WPA3";
            else if (owe) sec = "OWE";
            else if (eap) sec = "WPA2-Enterprise";
            else sec = wpa ? "WPA/WPA2" : "WPA2";
        }
        else if (wpa) sec = "WPA";
        else if ((cap & 0x10) != 0) sec = "WEP";
        else sec = "Открытая";
        var phy = eht ? "Wi-Fi 7" : he ? "Wi-Fi 6" : vht ? "Wi-Fi 5" : ht ? "Wi-Fi 4" : null;
        if (he && freq >= 5925) phy = eht ? "Wi-Fi 7" : "Wi-Fi 6E";
        return (width, sec, phy);
    }

    static string PhyName(int t) => t switch
    {
        4 => "802.11a", 5 => "802.11b", 6 => "802.11g", 7 => "Wi-Fi 4", 8 => "Wi-Fi 5", 10 => "Wi-Fi 6", 11 => "Wi-Fi 7", _ => "—",
    };

    static string AuthName(int a) => a switch
    {
        1 => "Открытая", 2 => "WEP", 3 => "WPA-Enterprise", 4 => "WPA-Personal", 6 => "WPA2-Enterprise", 7 => "WPA2-Personal",
        8 => "WPA3-Enterprise 192", 9 => "WPA3-Personal", 10 => "OWE", 11 => "WPA3-Enterprise", _ => $"тип {a}",
    };

    static string CipherName(int c) => c switch
    {
        0 => "нет", 1 => "WEP-40", 2 => "TKIP", 4 => "CCMP (AES)", 5 => "WEP-104", 6 => "BIP", 8 => "GCMP", 9 => "GCMP-256", 10 => "CCMP-256",
        0x100 => "WPA", 0x101 => "WEP", _ => $"тип {c}",
    };
}
