using System.Diagnostics;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;

namespace SysAdminTool.Core;

/// <summary>Ответ одного сервера DHCP.</summary>
public sealed class DhcpServer
{
    public string Iface = "", Ip = "", From = "", Offered = "", Mask = "", Domain = "", Tftp = "", Wpad = "";
    public List<string> Gateways = [], Dns = [], Ntp = [], Routes = [];
    public uint? Lease;
    public double Ms;
    public string? Mac;
    public string Id => $"{Iface}|{Ip}|{From}";
    public string Vendor => Mac == null ? "" : Oui.Describe(Mac);

    /// <summary>Строки для экрана и отчёта; пустые пропускаются.</summary>
    public IEnumerable<(string Key, string Value)> Rows() => new[]
    {
        ("Предлагает адрес", Offered), ("Маска", Mask.Length == 0 ? "" : Mask + (IPv4.PrefixFromMask(Mask) is { } p ? $" (/{p})" : "")), ("Шлюз", string.Join(", ", Gateways)), ("DNS", string.Join(", ", Dns)),
        ("Аренда", Lease is { } l ? Dhcp.LeaseText(l) : ""), ("Домен", Domain), ("Время (NTP)", string.Join(", ", Ntp)), ("Загрузка по сети", Tftp),
        ("Прокси (WPAD)", Wpad), ("Маршруты", string.Join("; ", Routes)), ("MAC сервера", Mac == null ? "" : Mac + (Vendor.Length > 0 ? $" · {Vendor}" : "")),
        ("Ответ пришёл с", From == Ip ? "" : From), ("Ответил за", $"{Ms:0} мс"),
    }.Where(x => x.Item2.Length > 0);
}

public sealed record DhcpIface(string Name, int Index, string Ip, byte[] Mac, string Gateway);

/// <summary>
/// Какие серверы DHCP есть в сети: обычный запрос DISCOVER и сбор всех предложений.
/// REQUEST не отправляется, поэтому адрес не занимается и настройки сети не меняются.
/// </summary>
public static class Dhcp
{
    public const int Duration = 8000;
    static readonly byte[] Wanted = [1, 3, 6, 15, 42, 51, 54, 58, 66, 121, 252];

    public static byte[] Packet(uint xid, byte[] mac, int secs, string? relay)
    {
        var d = new byte[300];
        d[0] = 1; d[1] = 1; d[2] = 6; d[3] = (byte)(relay == null ? 0 : 1);
        for (var i = 0; i < 4; i++) d[4 + i] = (byte)(xid >> (24 - 8 * i));
        d[8] = (byte)(secs >> 8); d[9] = (byte)secs;
        // Флаг «широковещательно»: иначе часть серверов ответит на адрес, которого у нас ещё нет.
        if (relay == null) d[10] = 0x80; else IPAddress.Parse(relay).GetAddressBytes().CopyTo(d, 24);
        mac.CopyTo(d, 28);
        // Client-ID (61) не добавляем: с ним сервер принимает нас за новое устройство и придерживает лишний адрес.
        byte[] o = [99, 130, 83, 99, 53, 1, 1, 55, (byte)Wanted.Length, .. Wanted, 255];
        o.CopyTo(d, 236);
        return d;
    }

    /// <summary>Предложение (OFFER) на наш запрос или null.</summary>
    public static (uint Xid, DhcpServer Server)? Parse(ReadOnlySpan<byte> span, string from)
    {
        var b = span.ToArray();
        if (b.Length < 244 || b[0] != 2 || !b.AsSpan(236, 4).SequenceEqual<byte>([99, 130, 83, 99])) return null;
        var o = new Dictionary<byte, List<byte>>();
        void Read(int i, int end)
        {
            while (i < end && b[i] != 255)
            {
                if (b[i] == 0) { i++; continue; }
                if (i + 1 >= end || i + 2 + b[i + 1] > end) return;
                // Длинный параметр может прийти несколькими частями (RFC 3396).
                if (!o.TryGetValue(b[i], out var v)) o[b[i]] = v = [];
                v.AddRange(b.AsSpan(i + 2, b[i + 1]));
                i += 2 + b[i + 1];
            }
        }
        Read(240, b.Length);
        var over = o.TryGetValue(52, out var ov) && ov.Count > 0 ? ov[0] : 0;
        if ((over & 1) != 0) Read(108, 236);
        if ((over & 2) != 0) Read(44, 108);
        if (!o.TryGetValue(53, out var kind) || kind is not [2]) return null;
        static string Ip(IEnumerable<byte> a) => string.Join('.', a);
        List<string> List(byte k) => o.TryGetValue(k, out var v) ? v.Chunk(4).Where(c => c.Length == 4).Select(Ip).ToList() : [];
        static string Str(IEnumerable<byte> v) => LanSpeed.Clean(Encoding.UTF8.GetString(v.TakeWhile(c => c != 0).ToArray()));
        string Text(byte k) => o.TryGetValue(k, out var v) ? Str(v) : "";
        var s = new DhcpServer
        {
            From = from, Ip = List(54).FirstOrDefault() ?? from, Offered = Ip(b[16..20]), Mask = List(1).FirstOrDefault() ?? "", Gateways = List(3), Dns = List(6), Ntp = List(42),
            Domain = Text(15), Tftp = Text(66), Wpad = Text(252),
        };
        if (o.TryGetValue(51, out var l) && l.Count == 4) s.Lease = (uint)(l[0] << 24 | l[1] << 16 | l[2] << 8 | l[3]);
        if (s.Tftp.Length == 0 && (over & 2) == 0) s.Tftp = Str(b[44..108]);
        // Параметр 121: длина сети, значащие байты сети, шлюз.
        if (o.TryGetValue(121, out var r))
            for (var i = 0; i < r.Count;)
            {
                int n = r[i], k = (n + 7) / 8;
                if (n > 32 || i + 5 + k > r.Count) break;
                s.Routes.Add($"{Ip(r.GetRange(i + 1, k).Concat(new byte[4 - k]))}/{n} → {Ip(r.GetRange(i + 1 + k, 4))}");
                i += 5 + k;
            }
        return ((uint)(b[4] << 24 | b[5] << 16 | b[6] << 8 | b[7]), s);
    }

    static bool Same(string a, string b, string mask) => IPv4.Parse(a) is not { } x || IPv4.Parse(b) is not { } y || IPv4.Parse(mask) is not { } m || m == 0 || (x & m) == (y & m);

    public static string LeaseText(uint s)
    {
        if (s == uint.MaxValue) return "бессрочно";
        var p = new[] { (s / 86400, "д"), (s % 86400 / 3600, "ч"), (s % 3600 / 60, "мин") }.Where(x => x.Item1 > 0).Select(x => $"{x.Item1} {x.Item2}").ToList();
        return p.Count == 0 ? $"{s} с" : string.Join(' ', p);
    }

    /// <summary>Проводные и Wi-Fi интерфейсы с адресом; виртуальные сети не опрашиваются: у них свой DHCP.</summary>
    public static List<DhcpIface> Interfaces()
    {
        var list = new List<DhcpIface>();
        foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
        {
            if (ni.OperationalStatus != OperationalStatus.Up || ni.NetworkInterfaceType is NetworkInterfaceType.Loopback or NetworkInterfaceType.Tunnel or NetworkInterfaceType.Ppp) continue;
            if (!OperatingSystem.IsWindows() && !ni.Name.StartsWith("en")) continue;
            if (new[] { "virtual", "vmware", "hyper-v", "tap-", "wintun", "wireguard", "loopback", "vpn" }.Any(v => ni.Description.Contains(v, StringComparison.OrdinalIgnoreCase))) continue;
            try
            {
                var p = ni.GetIPProperties(); var mac = ni.GetPhysicalAddress().GetAddressBytes();
                if (mac.Length != 6 || p.UnicastAddresses.FirstOrDefault(u => u.Address.AddressFamily == AddressFamily.InterNetwork) is not { } a) continue;
                var gw = p.GatewayAddresses.Select(g => g.Address).FirstOrDefault(g => g.AddressFamily == AddressFamily.InterNetwork && !g.Equals(IPAddress.Any));
                list.Add(new DhcpIface(ni.Name, p.GetIPv4Properties().Index, a.Address.ToString(), mac, gw?.ToString() ?? ""));
            }
            catch (NetworkInformationException) { }
        }
        return list.OrderByDescending(i => i.Gateway.Length > 0).ToList();
    }

    /// <summary>Опрос; вызывать не из потока окна. Адрес и порты — для проверки на поддельном сервере.</summary>
    public static List<DhcpServer> Probe(List<DhcpIface> ifs, CancellationToken ct, Action<List<DhcpServer>>? found = null, IPAddress? dest = null, int server = 67, int client = 68, int duration = Duration)
    {
        dest ??= IPAddress.Broadcast;
        var links = new List<(DhcpIface I, Socket S, uint Xid, bool Relay)>(); var denied = false;
        try
        {
            foreach (var i in ifs)
                // Порт 68 общий со службой DHCP; если он не дался, представляемся ретранслятором: ему отвечают на 67.
                foreach (var (port, relay) in new[] { (client, false), (server, true) })
                {
                    var s = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
                    try
                    {
                        s.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
                        s.EnableBroadcast = true;
                        // На Windows интерфейс задаёт адрес привязки, на macOS — отдельный параметр (IP_BOUND_IF).
                        if (OperatingSystem.IsMacOS() && dest.Equals(IPAddress.Broadcast)) s.SetRawSocketOption(0, 25, BitConverter.GetBytes(i.Index));
                        s.Bind(new IPEndPoint(OperatingSystem.IsWindows() ? IPAddress.Parse(i.Ip) : IPAddress.Any, port));
                        links.Add((i, s, (uint)Random.Shared.NextInt64(1, uint.MaxValue), relay));
                        break;
                    }
                    catch (SocketException) { s.Dispose(); denied = true; }
                }
            if (links.Count == 0) throw new LanSpeedException(denied ? "Система не дала открыть порт DHCP (68)" : "Нет подключённой сети Wi-Fi или Ethernet");
            var all = new Dictionary<string, DhcpServer>(); var buf = new byte[4096]; int sent = 0, errors = 0; var sw = Stopwatch.StartNew();
            List<DhcpServer> Sorted() => all.Values.OrderBy(s => links.FindIndex(l => l.I.Name == s.Iface)).ThenBy(s => s.Ms).ToList();
            while (sw.ElapsedMilliseconds < duration && !ct.IsCancellationRequested)
            {
                // Три запроса: сервер может проверять свободный адрес пару секунд, а первый пакет — потеряться.
                if (sent < 3 && sw.ElapsedMilliseconds >= sent * 2000)
                {
                    foreach (var l in links)
                        try { l.S.SendTo(Packet(l.Xid, l.I.Mac, sent * 2, l.Relay ? l.I.Ip : null), new IPEndPoint(dest, server)); } catch (SocketException) { errors++; }
                    if (++sent == 3 && errors == links.Count * 3) throw new LanSpeedException("Не удалось отправить запрос DHCP. Проверьте подключение к сети и брандмауэр");
                }
                var ready = links.Select(l => l.S).ToList();
                Socket.Select(ready, null, null, 100_000);
                foreach (var s in ready)
                {
                    EndPoint from = new IPEndPoint(IPAddress.Any, 0); int n;
                    try { n = s.ReceiveFrom(buf, ref from); } catch (SocketException) { continue; }
                    if (Parse(buf.AsSpan(0, n), ((IPEndPoint)from).Address.ToString()) is not { } r || links.FindIndex(l => l.Xid == r.Xid) is var k && k < 0) continue;
                    r.Server.Iface = links[k].I.Name; r.Server.Ms = sw.Elapsed.TotalMilliseconds;
                    // Повторный ответ берём, только если он полнее; время — первого.
                    if (all.TryGetValue(r.Server.Id, out var old)) { if (r.Server.Rows().Count() <= old.Rows().Count()) continue; r.Server.Ms = old.Ms; }
                    all[r.Server.Id] = r.Server; found?.Invoke(Sorted());
                }
            }
            return Sorted();
        }
        finally { links.ForEach(l => l.S.Dispose()); }
    }

    public static List<(RTone, string)> Notes(List<DhcpServer> list, List<DhcpIface> ifs)
    {
        var n = new List<(RTone Tone, string Text)>();
        foreach (var i in ifs)
        {
            var s = list.Where(x => x.Iface == i.Name).ToList(); var at = ifs.Count > 1 ? $"{i.Name}: " : "";
            if (s.Count == 0)
            {
                n.Add((RTone.Warn, at + (i.Ip.StartsWith("169.254.") ? $"сервер DHCP не ответил, поэтому компьютер назначил себе адрес {i.Ip} и сети у него нет. Проверьте роутер и кабель." : "никто не ответил. Либо адреса в этой сети заданы вручную, либо запросы DHCP блокирует брандмауэр или коммутатор.")));
                continue;
            }
            var ids = s.Select(x => x.Ip).Distinct().Order(StringComparer.Ordinal).ToList();
            if (ids.Count == 1) n.Add((RTone.Good, at + $"адреса раздаёт один сервер, {s[0].Ip}. Другие не ответили."));
            else
            {
                var main = s.Find(x => i.Gateway.Length > 0 && x.Gateways.Contains(i.Gateway)) ?? s[0];
                var odd = s.Where(x => x.Ip != main.Ip && (!x.Gateways.SequenceEqual(main.Gateways) || !Same(x.Offered, main.Offered, main.Mask))).ToList();
                if (odd.Count == 0) n.Add((RTone.Warn, at + $"отвечают серверы: {string.Join(", ", ids)}. Шлюз и подсеть у них одинаковые: так выглядит резервная пара. Если вы её не настраивали, один из них лишний."));
                foreach (var o in odd)
                    n.Add((RTone.Bad, at + $"похоже, лишний сервер DHCP: {o.Ip}{(o.Vendor.Length > 0 ? $" ({o.Vendor})" : "")}. Он раздаёт {(o.Gateways.Count == 0 ? "адреса без шлюза" : $"шлюз {o.Gateways[0]}")} и адреса вида {o.Offered}, а основной сервер {main.Ip} — шлюз {main.Gateways.FirstOrDefault() ?? "не указан"}. Часть устройств останется без сети. Чаще всего это второй роутер, подключённый через порт LAN: отключите на нём DHCP."));
            }
            foreach (var x in s)
            {
                var w = ids.Count > 1 ? $"{at}{x.Ip}: " : at;
                if (x.Gateways.Count == 0) n.Add((RTone.Warn, w + "сервер не сообщает шлюз, устройства не выйдут в интернет."));
                else if (ids.Count == 1 && i.Gateway.Length > 0 && !x.Gateways.Contains(i.Gateway)) n.Add((RTone.Warn, w + $"сервер раздаёт шлюз {x.Gateways[0]}, а этот компьютер работает через {i.Gateway}. Возможно, адрес здесь задан вручную или включён VPN."));
                else if (!Same(x.Offered, x.Gateways[0], x.Mask)) n.Add((RTone.Warn, w + $"предложенный адрес {x.Offered} и шлюз {x.Gateways[0]} из разных подсетей, связи с интернетом не будет."));
                if (x.Dns.Count == 0) n.Add((RTone.Warn, w + "сервер не сообщает DNS, сайты по именам открываться не будут."));
                if (x.Lease < 600) n.Add((RTone.Warn, w + $"очень короткая аренда ({LeaseText(x.Lease.Value)}): при перебоях роутера устройства быстро потеряют адрес."));
                if (x.Wpad.Length > 0) n.Add((RTone.Warn, w + $"сервер назначает устройствам прокси: {x.Wpad}. Если вы этого не настраивали, проверьте, чьё это устройство."));
                if (x.Routes.Count > 0) n.Add((RTone.Plain, w + "сервер раздаёт свои маршруты. Они могут увести трафик мимо VPN, поэтому проверьте, что их задали вы."));
            }
        }
        // Первая буква после необязательного имени интерфейса — прописная.
        return n.Select(x => (x.Tone, ifs.Count > 1 ? x.Text : char.ToUpper(x.Text[0]) + x.Text[1..])).ToList();
    }
}
