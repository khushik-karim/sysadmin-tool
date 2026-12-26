using System.Diagnostics;
using System.Net;
using System.Net.Http;
using System.Net.Security;
using System.Net.Sockets;

namespace SysAdminTool.Core;

/// <summary>Сбор фактов для диагностики интернета. Прав администратора не нужно, настройки не меняются.</summary>
public sealed class InetProbe
{
    /// <summary>Адреса разных компаний: недоступность одной ещё не значит, что интернета нет.</summary>
    public string[] Hosts = ["1.1.1.1", "8.8.8.8", "9.9.9.9", "77.88.8.8"];
    public string[] Names = ["cloudflare.com", "google.com"];
    /// <summary>Страницы с заранее известным ответом: чужой ответ — признак страницы входа.</summary>
    public (string Url, string Want)[] Plain = [("http://captive.apple.com/hotspot-detect.html", "Success"), ("http://www.msftconnecttest.com/connecttest.txt", "Microsoft Connect Test"), ("http://connectivitycheck.gstatic.com/generate_204", "")];
    public string[] Sites = ["https://www.google.com/generate_204", "https://www.cloudflare.com/cdn-cgi/trace", "https://ya.ru/"];
    /// <summary>Подмена для проверок: серверы DNS и прокси вместо системных.</summary>
    public string[]? DnsOverride; public IWebProxy? ProxyOverride;

    static readonly string[] Virtual = ["virtual", "vmware", "hyper-v", "tap-", "wintun", "wireguard", "loopback", "vpn", "bluetooth"];

    /// <summary>Прогоняет проверки; update получает копию фактов по мере готовности.</summary>
    public async Task<Inet.Facts> Run(Action<Inet.Facts> update, CancellationToken ct)
    {
        var (f, dns) = await Task.Run(Link, ct);
        update(f.Copy());
        if (f.Done) return f;
        async Task Part(Func<Task<Action>> work)
        {
            var set = await Task.Run(work, ct);
            ct.ThrowIfCancellationRequested();
            Inet.Facts copy; lock (f) { set(); copy = f.Copy(); }
            update(copy);
        }
        await Task.WhenAll(
            Part(async () =>
            {
                if (f.Gateway.Length == 0) return () => f.GwDone = true;
                var (ms, loss) = await Ping(f.Gateway);
                // Роутер может не отвечать на ping: тогда годится любой ответ по TCP, даже отказ.
                var alive = ms != null || (await Task.WhenAll(new[] { 80, 443, 53 }.Select(p => Tcp(f.Gateway, p, true)))).Contains(true);
                return () => { f.GwDone = true; f.GwAlive = alive; f.GwMs = ms; f.GwLoss = loss; };
            }),
            Part(async () =>
            {
                var open = Task.WhenAll(Hosts.Select(h => Tcp(h, 443, false)));
                var pings = await Task.WhenAll(Hosts.Take(3).Select(Ping)); var ok = await open;
                var best = pings.Where(p => p.Ms != null).OrderBy(p => p.Loss).ThenBy(p => p.Ms).Cast<(double? Ms, double Loss)?>().FirstOrDefault();
                return () => { f.NetDone = true; f.NetOk = Hosts.Where((_, i) => ok[i]).ToList(); f.NetMs = best?.Ms; f.NetLoss = best?.Loss; };
            }),
            Part(async () =>
            {
                var pub = Task.WhenAll(Hosts.Take(2).Select(DnsQuery)); var sys = Resolves();
                var own = await Task.WhenAll(dns.Select(DnsQuery)); var p = await pub;
                var r = DnsOverride == null ? await sys : own.Any(m => m != null);
                return () => { f.DnsDone = true; f.Dns = dns.Zip(own).ToList(); f.Resolve = r; f.Pub = p.Any(m => m != null); };
            }),
            Part(async () =>
            {
                var plain = Task.WhenAll(Plain.Select(p => PlainCheck(p.Url, p.Want))); var sys = Site(false); var direct = Site(true);
                var r = await plain; var s = await sys; var d = await direct;
                return () =>
                {
                    f.WebDone = true; f.Clean = r.Any(x => x.Clean); f.Portal = r.FirstOrDefault(x => x.Portal.Length > 0).Portal ?? ""; f.Sys = s; f.Direct = d;
                    // Дату берём ближайшую к нашей: иногда страница приходит из кэша со старой датой.
                    f.Skew = r.Select(x => x.Skew).Where(x => x != null).MinBy(x => Math.Abs(x!.Value));
                };
            }));
        return f;
    }

    (Inet.Facts, string[] Dns) Link()
    {
        var f = new Inet.Facts();
        var all = NetInfo.Interfaces().Where(i => i.Up).ToList();
        // Через какой интерфейс система пошла бы в интернет: сокет UDP узнаёт это, ничего не отправляя.
        string? local = null;
        try { using var s = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp); s.Connect(IPAddress.Parse("1.1.1.1"), 443); local = ((IPEndPoint)s.LocalEndPoint!).Address.ToString(); } catch (SocketException) { }
        var routed = local == null ? null : all.Find(i => i.V4.Contains(local));
        static string Gw(NetInfo.Iface i) => i.Gateways.Find(g => g.Contains('.')) ?? "";
        var phys = all.Where(i => i.Type is "Wi-Fi" or "Ethernet" && (OperatingSystem.IsWindows() || i.Name.StartsWith("en")) && !Virtual.Any(v => i.Description.Contains(v, StringComparison.OrdinalIgnoreCase))).ToList();
        var link = phys.Find(i => i == routed && Gw(i).Length > 0) ?? phys.Find(i => Gw(i).Length > 0) ?? routed ?? phys.Find(i => i.V4.Count > 0) ?? (OperatingSystem.IsWindows() ? phys.FirstOrDefault() : null);
        if (link == null) return (f, []);
        f.Link = true; f.Wifi = link.Type == "Wi-Fi" || WlanApi.ReadLink() != null && link.Type != "Ethernet"; f.Name = link.Type is "Wi-Fi" or "Ethernet" ? link.Type : link.Name;
        f.Ip = (link == routed ? local : null) ?? link.V4.Find(a => !a.StartsWith("169.254.")) ?? link.V4.FirstOrDefault() ?? "";
        f.V6 = link.V6.Any(a => a.StartsWith('2') || a.StartsWith('3')); f.Gateway = Gw(link);
        f.Vpn = routed != null && routed != link && !phys.Contains(routed);
        if (f.Wifi) f.Rssi = WlanApi.ReadLink()?.Rssi;
        try
        {
            var u = new Uri("https://www.google.com/"); var p = (ProxyOverride ?? HttpClient.DefaultProxy).GetProxy(u);
            if (p != null && p != u) f.Proxy = $"{p.Host}:{p.Port}";
        }
        catch { }
        var dns = (f.Vpn ? routed!.Dns.Concat(link.Dns) : link.Dns).Where(d => d.Contains('.')).Distinct().Take(4).ToArray();
        return (f, DnsOverride ?? dns);
    }

    /// <summary>10 запросов; если первые 4 без ответа, дальше не ждём.</summary>
    static async Task<(double? Ms, double Loss)> Ping(string ip)
    {
        var ok = new List<double>(); var n = 0; var a = IPAddress.Parse(ip);
        while (n < 10 && !(n == 4 && ok.Count == 0))
        {
            var r = await Icmp.SendAsync(a, 800);
            if (Icmp.Reached(r.Status) && r.Ms is { } m) ok.Add(m);
            n++; await Task.Delay(120);
        }
        return ok.Count == 0 ? (null, 100) : (ok.Order().ElementAt(ok.Count / 2), (n - ok.Count) * 100.0 / n);
    }

    static async Task<bool> Tcp(string ip, int port, bool refusedOk)
    {
        using var s = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp); using var t = new CancellationTokenSource(3000);
        try { await s.ConnectAsync(IPAddress.Parse(ip), port, t.Token); return true; }
        catch (SocketException e) { return refusedOk && e.SocketErrorCode == SocketError.ConnectionRefused; }
        catch (OperationCanceledException) { return false; }
    }

    /// <summary>Время ответа сервера DNS в мс; две попытки по 2 с. Ошибка вместо адреса ответом не считается.</summary>
    Task<double?> DnsQuery(string server) => Task.Run(() =>
    {
        foreach (var n in Names)
            try
            {
                var sw = Stopwatch.StartNew(); var r = DnsClient.Query(n, "A", server, 2000);
                if (r.Status == "NOERROR" && r.Records.Count > 0) return sw.Elapsed.TotalMilliseconds;
            }
            catch (Exception) { }
        return (double?)null;
    });

    /// <summary>Находит ли имена сама система; ждём не дольше 5 секунд.</summary>
    async Task<bool> Resolves()
    {
        async Task<bool> One(string n) { try { return (await System.Net.Dns.GetHostAddressesAsync(n).WaitAsync(TimeSpan.FromSeconds(5))).Length > 0; } catch (Exception) { return false; } }
        return (await Task.WhenAll(Names.Select(One))).Contains(true);
    }

    static async Task<(bool Clean, string Portal, double? Skew)> PlainCheck(string url, string want)
    {
        using var c = new HttpClient(new SocketsHttpHandler { UseProxy = false, AllowAutoRedirect = false }) { Timeout = TimeSpan.FromSeconds(6), MaxResponseContentBufferSize = 200_000 };
        try
        {
            using var r = await c.GetAsync(url); var code = (int)r.StatusCode; var body = await r.Content.ReadAsStringAsync();
            var skew = r.Headers.Date is { } d ? (DateTimeOffset.UtcNow - d).TotalSeconds : (double?)null;
            if (want.Length == 0 ? code == 204 : code == 200 && body.Contains(want)) return (true, "", skew);
            if (code >= 400 && code != 511) return (false, "", skew);
            return (false, r.Headers.Location is { IsAbsoluteUri: true } l ? l.Host : $"с адресом {new Uri(url).Host}", skew);
        }
        catch (Exception) { return (false, "", null); }
    }

    async Task<Inet.Site> Site(bool direct)
    {
        var cert = false;
        var h = new SocketsHttpHandler { UseProxy = !direct, AllowAutoRedirect = false, ConnectTimeout = TimeSpan.FromSeconds(6) };
        if (!direct && ProxyOverride != null) h.Proxy = ProxyOverride;
        h.SslOptions.RemoteCertificateValidationCallback = (_, _, _, e) => { if (e != SslPolicyErrors.None) cert = true; return e == SslPolicyErrors.None; };
        using var c = new HttpClient(h) { Timeout = TimeSpan.FromSeconds(6) };
        async Task<bool> One(string u) { try { using var r = await c.GetAsync(u, HttpCompletionOption.ResponseHeadersRead); return r.StatusCode != HttpStatusCode.ProxyAuthenticationRequired; } catch (Exception) { return false; } }
        var tasks = Sites.Select(One).ToList();
        while (tasks.Count > 0) { var t = await Task.WhenAny(tasks); if (await t) return Inet.Site.Ok; tasks.Remove(t); }
        return cert ? Inet.Site.Cert : Inet.Site.Fail;
    }
}
