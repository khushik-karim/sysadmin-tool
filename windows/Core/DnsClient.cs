using System.Buffers.Binary;
using System.Diagnostics;
using System.Globalization;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.RegularExpressions;

namespace SysAdminTool.Core;

/// <summary>Минимальный DNS-клиент (RFC 1035): UDP с переходом на TCP при усечении ответа.</summary>
public static class DnsClient
{
    public record Record(string Name, long Ttl, string Type, string Data);
    public record Response(string Status, List<Record> Records, long TimeMs, string Server);

    public static readonly string[] Types =
        ["A", "AAAA", "CNAME", "MX", "NS", "TXT", "SOA", "PTR", "SRV", "CAA", "DS", "DNSKEY", "ANY"];

    static readonly Dictionary<string, int> TypeCodes = new()
    {
        ["A"] = 1, ["NS"] = 2, ["CNAME"] = 5, ["SOA"] = 6, ["PTR"] = 12, ["MX"] = 15, ["TXT"] = 16,
        ["AAAA"] = 28, ["SRV"] = 33, ["DS"] = 43, ["DNSKEY"] = 48, ["CAA"] = 257, ["ANY"] = 255,
    };
    static readonly Dictionary<int, string> TypeNames = TypeCodes.ToDictionary(kv => kv.Value, kv => kv.Key);
    static readonly Dictionary<int, string> RCodes = new()
    {
        [0] = "NOERROR", [1] = "FORMERR", [2] = "SERVFAIL", [3] = "NXDOMAIN", [4] = "NOTIMP", [5] = "REFUSED",
    };

    /// <summary>IP-адрес → имя в зоне in-addr.arpa / ip6.arpa для PTR-запроса.</summary>
    public static string? ReverseName(string ip)
    {
        if (!IPAddress.TryParse(ip.Trim(), out var a)) return null;
        var b = a.GetAddressBytes();
        if (a.AddressFamily == AddressFamily.InterNetwork)
            return $"{b[3]}.{b[2]}.{b[1]}.{b[0]}.in-addr.arpa";
        var hex = Convert.ToHexStringLower(b);
        return string.Join('.', hex.Reverse()) + ".ip6.arpa";
    }

    /// <summary>DNS-серверы системы (для запросов «как у системы»).</summary>
    public static List<string> SystemServers()
    {
        var list = new List<string>();
        try
        {
            foreach (var ni in System.Net.NetworkInformation.NetworkInterface.GetAllNetworkInterfaces())
            {
                if (ni.OperationalStatus != System.Net.NetworkInformation.OperationalStatus.Up) continue;
                foreach (var d in ni.GetIPProperties().DnsAddresses)
                {
                    if (d.IsIPv6SiteLocal || (d.AddressFamily == AddressFamily.InterNetworkV6 && d.ToString().StartsWith("fec0"))) continue;
                    var s = d.ToString().Split('%')[0];
                    if (!list.Contains(s)) list.Add(s);
                }
            }
        }
        catch { }
        if (list.Count == 0 && OperatingSystem.IsMacOS() && File.Exists("/etc/resolv.conf"))
        {
            foreach (var line in File.ReadAllLines("/etc/resolv.conf"))
            {
                var m = Regex.Match(line, @"^\s*nameserver\s+(\S+)");
                if (m.Success && !list.Contains(m.Groups[1].Value)) list.Add(m.Groups[1].Value);
            }
        }
        if (list.Count == 0) list.Add("1.1.1.1");
        return list;
    }

    public static Response Query(string name, string type, string server, int timeoutMs = 3000)
    {
        var qname = type == "PTR" ? ReverseName(name) ?? name : name;
        var qtype = TypeCodes.GetValueOrDefault(type, 1);
        return QueryRaw(qname, qtype, server, timeoutMs);
    }

    public static Response QueryRaw(string qname, int qtype, string server, int timeoutMs = 3000, int port = 53)
    {
        var id = Random.Shared.Next(0, 0xFFFF);
        var packet = BuildQuery(id, qname, qtype, recursive: true, edns: true);
        var addr = IPAddress.Parse(server.Split('%')[0]);
        var sw = Stopwatch.StartNew();
        byte[] resp;
        using (var udp = new UdpClient(addr.AddressFamily))
        {
            udp.Client.ReceiveTimeout = timeoutMs;
            udp.Send(packet, packet.Length, new IPEndPoint(addr, port));
            var deadline = DateTime.UtcNow.AddMilliseconds(timeoutMs);
            while (true)
            {
                var ep = new IPEndPoint(IPAddress.Any, 0);
                var r = udp.Receive(ref ep);
                if (r.Length >= 2 && BinaryPrimitives.ReadUInt16BigEndian(r) == id) { resp = r; break; }
                if (DateTime.UtcNow > deadline) throw new SocketException((int)SocketError.TimedOut);
            }
        }
        if (resp.Length > 3 && (resp[2] & 0x02) != 0) resp = QueryTcp(packet, addr, timeoutMs, port);
        return Parse(resp, sw.ElapsedMilliseconds, server);
    }

    static byte[] QueryTcp(byte[] packet, IPAddress addr, int timeoutMs, int port)
    {
        using var tcp = new TcpClient(addr.AddressFamily);
        if (!tcp.ConnectAsync(addr, port).Wait(timeoutMs)) throw new SocketException((int)SocketError.TimedOut);
        tcp.ReceiveTimeout = timeoutMs;
        var s = tcp.GetStream();
        var len = new byte[2];
        BinaryPrimitives.WriteUInt16BigEndian(len, (ushort)packet.Length);
        s.Write(len); s.Write(packet);
        s.ReadExactly(len);
        var buf = new byte[BinaryPrimitives.ReadUInt16BigEndian(len)];
        s.ReadExactly(buf);
        return buf;
    }

    static readonly IdnMapping Idn = new();

    /// <summary>Ответ целиком: флаги (AA, RA, AD), ответ и раздел полномочий.</summary>
    public sealed record Full(string Status, int Flags, List<Record> Answers, List<Record> Authority, long Ms)
    {
        public bool Aa => (Flags & 0x0400) != 0;
        public bool Ra => (Flags & 0x0080) != 0;
        public bool Ad => (Flags & 0x0020) != 0;
    }

    /// <summary>Запрос с выбором рекурсии и бита DNSSEC OK; null — сервер не ответил.</summary>
    public static Full? Ask(string name, string type, string server, bool recursive = true, bool dnssec = false, int timeoutMs = 2000)
    {
        try
        {
            var id = Random.Shared.Next(0, 0xFFFF);
            var packet = BuildQuery(id, name, TypeCodes.GetValueOrDefault(type, 1), recursive, edns: true, dnssecOk: dnssec);
            var addr = IPAddress.Parse(server.Split('%')[0]);
            var sw = Stopwatch.StartNew();
            byte[] resp;
            using (var udp = new UdpClient(addr.AddressFamily))
            {
                udp.Client.ReceiveTimeout = timeoutMs;
                udp.Send(packet, packet.Length, new IPEndPoint(addr, 53));
                var deadline = DateTime.UtcNow.AddMilliseconds(timeoutMs);
                while (true)
                {
                    var ep = new IPEndPoint(IPAddress.Any, 0);
                    var r = udp.Receive(ref ep);
                    if (r.Length >= 2 && BinaryPrimitives.ReadUInt16BigEndian(r) == id) { resp = r; break; }
                    if (DateTime.UtcNow > deadline) return null;
                }
            }
            var ms = sw.ElapsedMilliseconds;
            if (resp.Length > 3 && (resp[2] & 0x02) != 0) resp = QueryTcp(packet, addr, timeoutMs, 53);
            var m = ParseMessage(resp);
            return new Full(RCodes.GetValueOrDefault(m.Flags & 0xF, $"RCODE {m.Flags & 0xF}"), m.Flags, m.Answers, m.Authority, ms);
        }
        catch { return null; }
    }

    /// <summary>Попытка передачи зоны (AXFR по TCP): число полученных записей, 0 — передача закрыта.</summary>
    public static int Axfr(string zone, string server, int timeoutMs = 3000)
    {
        try
        {
            var addr = IPAddress.Parse(server);
            var packet = BuildQuery(Random.Shared.Next(0, 0xFFFF), zone, 252, recursive: false, edns: false);
            using var tcp = new TcpClient(addr.AddressFamily);
            if (!tcp.ConnectAsync(addr, 53).Wait(timeoutMs)) return 0;
            tcp.ReceiveTimeout = timeoutMs;
            var st = tcp.GetStream();
            var len = new byte[2];
            BinaryPrimitives.WriteUInt16BigEndian(len, (ushort)packet.Length);
            st.Write(len); st.Write(packet);
            var count = 0; var soas = 0;
            var deadline = DateTime.UtcNow.AddSeconds(10);
            // Зона идёт несколькими сообщениями и заканчивается повтором SOA.
            while (soas < 2 && count < 100_000 && DateTime.UtcNow < deadline)
            {
                st.ReadExactly(len);
                var buf = new byte[BinaryPrimitives.ReadUInt16BigEndian(len)];
                st.ReadExactly(buf);
                var m = ParseMessage(buf);
                if ((m.Flags & 0xF) != 0 || m.Answers.Count == 0) break;
                count += m.Answers.Count;
                soas += m.Answers.Count(r => r.Type == "SOA");
            }
            return soas >= 1 ? count : 0;
        }
        catch { return 0; }
    }

    public static byte[] BuildQuery(int id, string name, int qtype, bool recursive, bool edns, bool unicastResponse = false, bool dnssecOk = false)
    {
        var ms = new MemoryStream();
        void U16(int v) { ms.WriteByte((byte)(v >> 8)); ms.WriteByte((byte)v); }
        U16(id);
        U16(recursive ? 0x0100 : 0);
        U16(1); U16(0); U16(0); U16(edns ? 1 : 0);
        foreach (var label in name.TrimEnd('.').Split('.'))
        {
            if (label.Length == 0) continue;
            string ascii;
            try { ascii = label.All(c => c < 128) ? label : Idn.GetAscii(label); } catch { ascii = label; }
            var bytes = Encoding.UTF8.GetBytes(ascii);
            ms.WriteByte((byte)bytes.Length); ms.Write(bytes);
        }
        ms.WriteByte(0);
        U16(qtype); U16(unicastResponse ? 0x8001 : 1);
        if (edns)
        {
            // EDNS0 OPT: разрешаем UDP-ответы до 4096 байт
            ms.WriteByte(0); U16(41); U16(4096); U16(0); U16(dnssecOk ? 0x8000 : 0); U16(0);
        }
        return ms.ToArray();
    }

    public sealed class Reader(byte[] b)
    {
        public readonly byte[] B = b;
        public int Pos;
        public int U8() => B[Pos++];
        public int U16() => (U8() << 8) | U8();
        public long U32() => ((long)U16() << 16) | (long)U16();

        public string Name()
        {
            var labels = new List<string>();
            var p = Pos;
            var jumped = false;
            var guard = 0;
            while (guard++ < 128)
            {
                int len = B[p];
                if (len == 0) { p++; break; }
                if ((len & 0xC0) == 0xC0)
                {
                    var ptr = ((len & 0x3F) << 8) | B[p + 1];
                    if (!jumped) Pos = p + 2;
                    jumped = true;
                    p = ptr;
                }
                else
                {
                    labels.Add(Encoding.UTF8.GetString(B, p + 1, len));
                    p += len + 1;
                }
            }
            if (!jumped) Pos = p;
            return string.Join('.', labels) + ".";
        }
    }

    /// <summary>Записи ответа из всех секций (для mDNS важны и дополнительные).</summary>
    public record Message(int Id, int Flags, List<Record> Answers, List<Record> All)
    {
        public List<Record> Authority { get; init; } = [];
    }

    public static Message ParseMessage(byte[] b)
    {
        var r = new Reader(b);
        var id = r.U16();
        var flags = r.U16();
        int qd = r.U16(), an = r.U16(), ns = r.U16(), ar = r.U16();
        for (var i = 0; i < qd; i++) { r.Name(); r.U16(); r.U16(); }
        var answers = new List<Record>();
        var authority = new List<Record>();
        var all = new List<Record>();
        for (var i = 0; i < an + ns + ar; i++)
        {
            if (r.Pos >= b.Length) break;
            var name = r.Name();
            var type = r.U16(); r.U16();
            var ttl = r.U32();
            var len = r.U16();
            var end = r.Pos + len;
            string data;
            try { data = RData(r, type, len); } catch { data = "<ошибка разбора>"; }
            r.Pos = end;
            if (type == 41) continue; // OPT
            var rec = new Record(name, ttl, TypeNames.GetValueOrDefault(type, $"TYPE{type}"), data);
            all.Add(rec);
            if (i < an) answers.Add(rec);
            else if (i < an + ns) authority.Add(rec);
        }
        return new Message(id, flags, answers, all) { Authority = authority };
    }

    static Response Parse(byte[] b, long ms, string server)
    {
        var m = ParseMessage(b);
        var status = RCodes.GetValueOrDefault(m.Flags & 0xF, $"RCODE {m.Flags & 0xF}");
        return new Response(status, m.Answers, ms, server);
    }

    static string RData(Reader r, int type, int len)
    {
        var start = r.Pos;
        switch (type)
        {
            case 1: return $"{r.U8()}.{r.U8()}.{r.U8()}.{r.U8()}";
            case 28: return new IPAddress(r.B.AsSpan(start, 16)).ToString();
            case 2: case 5: case 12: return r.Name();
            case 15: { var pref = r.U16(); return $"{pref} {r.Name()}"; }
            case 16:
            {
                var parts = new List<string>();
                while (r.Pos < start + len)
                {
                    var l = r.U8();
                    parts.Add("\"" + Encoding.UTF8.GetString(r.B, r.Pos, l) + "\"");
                    r.Pos += l;
                }
                return string.Join(' ', parts);
            }
            case 6: return $"{r.Name()} {r.Name()} {r.U32()} {r.U32()} {r.U32()} {r.U32()} {r.U32()}";
            case 33: return $"{r.U16()} {r.U16()} {r.U16()} {r.Name()}";
            case 257:
            {
                var f = r.U8(); var tl = r.U8();
                var tag = Encoding.ASCII.GetString(r.B, r.Pos, tl); r.Pos += tl;
                var value = Encoding.UTF8.GetString(r.B, r.Pos, start + len - r.Pos);
                return $"{f} {tag} \"{value}\"";
            }
            case 43:
            {
                var keyTag = r.U16(); var alg = r.U8(); var dt = r.U8();
                var digest = Convert.ToHexString(r.B, r.Pos, start + len - r.Pos);
                return $"{keyTag} {alg} {dt} {digest}";
            }
            case 48:
            {
                var f = r.U16(); var proto = r.U8(); var alg = r.U8();
                var key = Convert.ToBase64String(r.B, r.Pos, start + len - r.Pos);
                return $"{f} {proto} {alg} {key[..Math.Min(44, key.Length)]}…";
            }
            default: return Convert.ToHexStringLower(r.B, start, len);
        }
    }

    /// <summary>TXT-данные без кавычек, склеенные (для SPF, DMARC, DKIM).</summary>
    public static string JoinTxt(string data) =>
        string.Concat(Regex.Matches(data, "\"([^\"]*)\"").Select(m => m.Groups[1].Value));

    /// <summary>Обратное имя через системный резолвер (имя устройства в сети).</summary>
    public static async Task<string?> ReverseLookupAsync(string ip, int timeoutMs = 1500)
    {
        try
        {
            var t = Dns.GetHostEntryAsync(ip);
            if (await Task.WhenAny(t, Task.Delay(timeoutMs)) != t) return null;
            var h = t.Result.HostName;
            return h == ip ? null : h;
        }
        catch { return null; }
    }
}

/// <summary>Whois по TCP/43 с переходом по ссылкам refer / Registrar WHOIS Server (как утилита whois).</summary>
public static class WhoisClient
{
    public static string Query(string q)
    {
        var sb = new StringBuilder();
        var server = "whois.iana.org";
        var visited = new HashSet<string>();
        for (var i = 0; i < 3; i++)
        {
            if (!visited.Add(server)) break;
            sb.Append($"% Сервер: {server}\n");
            var text = Ask(server, q);
            sb.Append(text).Append('\n');
            var next = Regex.Matches(text, @"(?im)^\s*(refer|whois|Registrar WHOIS Server):\s*(\S+)")
                .Select(m => m.Groups[2].Value.Replace("whois://", "").TrimEnd('/'))
                .FirstOrDefault(s => s.Contains('.') && !visited.Contains(s));
            if (next == null) break;
            server = next;
        }
        return sb.ToString();
    }

    static string Ask(string server, string q)
    {
        try
        {
            using var tcp = new TcpClient();
            if (!tcp.ConnectAsync(server, 43).Wait(8000)) return $"Ошибка запроса к {server}: нет ответа\n";
            tcp.ReceiveTimeout = 10000;
            var s = tcp.GetStream();
            s.Write(Encoding.ASCII.GetBytes(q + "\r\n"));
            using var ms = new MemoryStream();
            s.CopyTo(ms);
            return Encoding.UTF8.GetString(ms.ToArray());
        }
        catch (Exception e)
        {
            return $"Ошибка запроса к {server}: {e.InnerException?.Message ?? e.Message}\n";
        }
    }
}
