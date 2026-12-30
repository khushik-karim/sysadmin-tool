using System.Diagnostics;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.RegularExpressions;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Material.Icons;
using SysAdminTool.Core;

namespace SysAdminTool.Tools;

// ---------------------------------------------------------------- DNS

public sealed class DnsTool : ToolView
{
    static readonly (string Name, string Ip)[] Resolvers =
    [
        ("Google", "8.8.8.8"), ("Cloudflare", "1.1.1.1"), ("Quad9", "9.9.9.9"),
        ("OpenDNS", "208.67.222.222"), ("AdGuard", "94.140.14.14"), ("Яндекс", "77.88.8.8"),
    ];

    readonly TextBox _name = Ui.Field("Домен или IP (для PTR)", "microsoft.com");
    readonly ComboBox _type, _server;
    readonly Button _go, _cmp;
    readonly StackPanel _result = Ui.V(6);
    readonly StackPanel _compare = Ui.V(6);
    DnsClient.Response? _resp;
    readonly List<(string Label, string Ip, long? Ms, string Answer)> _cmpRows = new();
    string _qname = "", _qtype = "A";

    public DnsTool()
    {
        _type = Ui.Combo(DnsClient.Types, 0, _ => { }, 100);
        _server = Ui.Combo(new[] { "Системный" }.Concat(Resolvers.Select(r => $"{r.Name} ({r.Ip})")), 0, _ => { }, 200);
        _go = Ui.Button("Найти", Lookup, MaterialIconKind.Magnify, accent: true);
        _cmp = Ui.Button("Сравнить резолверы", Compare, MaterialIconKind.CompareHorizontal);
        _name.OnEnter(Lookup);
        Content = Ui.Scroll(Ui.V(12,
            Ui.Row(8, _name, Ui.H(6, Ui.Caption("Тип"), _type), Ui.H(6, Ui.Caption("Сервер"), _server), _go),
            _result,
            Ui.Card("Сравнение резолверов", _cmp, _compare)));
    }

    string Type => DnsClient.Types[Math.Max(0, _type.SelectedIndex)];

    string ServerIp => _server.SelectedIndex <= 0
        ? DnsClient.SystemServers().FirstOrDefault(s => s.Contains('.')) ?? DnsClient.SystemServers().FirstOrDefault() ?? "8.8.8.8"
        : Resolvers[_server.SelectedIndex - 1].Ip;

    async void Lookup()
    {
        var n = Validator.Host(_name.Text);
        _result.Children.Clear();
        if (n == null) { _result.Children.Add(Ui.Text("Некорректное имя", 13, Ui.Red)); return; }
        var t = Type; var srv = ServerIp;
        _go.IsEnabled = false;
        try
        {
            _resp = await Task.Run(() => DnsClient.Query(n, t, srv));
            _qname = n; _qtype = t;
            RenderResult();
        }
        catch (Exception e)
        {
            _resp = null;
            _result.Children.Add(Ui.Text($"Нет ответа от {srv}: {e.Message}", 13, Ui.Red, wrap: true));
        }
        _go.IsEnabled = true;
    }

    void RenderResult()
    {
        var r = _resp!;
        var rows = Ui.V(0);
        rows.Children.Add(Ui.Row(8, Ui.Text(r.Status, 14, r.Status == "NOERROR" ? Ui.Green : Ui.Red, FontWeight.SemiBold, mono: true),
            Ui.Caption($"{r.TimeMs} мс · {r.Server}")));
        if (r.Records.Count == 0) rows.Children.Add(Ui.Text("Записей нет", 13, Ui.Secondary));
        foreach (var rec in r.Records)
        {
            var g = new Grid { ColumnDefinitions = new("70,*"), Margin = new Thickness(0, 8, 0, 0) };
            g.Children.Add(Ui.Text(rec.Type, 13, Ui.Accent, mono: true));
            var right = Ui.V(2, new SelectableTextBlock { Text = rec.Data, FontFamily = Ui.Mono, FontSize = 13, TextWrapping = TextWrapping.Wrap },
                Ui.Caption($"{rec.Name}  ·  TTL {rec.Ttl}"));
            Grid.SetColumn(right, 1);
            g.Children.Add(right);
            rows.Children.Add(g);
        }
        _result.Children.Add(Ui.CardOf(rows));
    }

    async void Compare()
    {
        var n = Validator.Host(_name.Text);
        if (n == null) return;
        var t = Type;
        _cmp.IsEnabled = false;
        _compare.Children.Clear();
        _compare.Children.Add(Ui.Caption("Опрос…"));
        var list = new List<(string, string)>();
        if (DnsClient.SystemServers().FirstOrDefault() is { } sys) list.Add(("Системный", sys));
        list.AddRange(Resolvers);
        var res = await Task.WhenAll(list.Select(x => Task.Run(() =>
        {
            try
            {
                var r = DnsClient.Query(n, t, x.Item2, 2500);
                var ans = r.Records.Where(rr => rr.Type == t || t == "ANY").Select(rr => rr.Data).OrderBy(s => s).ToList();
                return (x.Item1, x.Item2, (long?)r.TimeMs, ans.Count > 0 ? string.Join("\n", ans) : r.Status);
            }
            catch { return (x.Item1, x.Item2, (long?)null, "таймаут"); }
        })));
        _cmpRows.Clear();
        _cmpRows.AddRange(res.OrderBy(r => r.Item3 ?? long.MaxValue));
        _compare.Children.Clear();
        foreach (var c in _cmpRows)
        {
            var g = new Grid { ColumnDefinitions = new("150,*,80"), Margin = new Thickness(0, 4) };
            g.Children.Add(Ui.V(1, Ui.Text(c.Label, 13), Ui.Text(c.Ip, 11, Ui.Secondary, mono: true)));
            var a = new SelectableTextBlock { Text = c.Answer, FontFamily = Ui.Mono, FontSize = 12, TextWrapping = TextWrapping.Wrap };
            Grid.SetColumn(a, 1); g.Children.Add(a);
            var ms = Ui.Text(c.Ms is { } m ? $"{m} мс" : "—", 13, c.Ms is { } mm ? (mm < 50 ? Ui.Green : mm < 150 ? Ui.Orange : Ui.Red) : Ui.Secondary, mono: true);
            ms.HorizontalAlignment = HorizontalAlignment.Right;
            Grid.SetColumn(ms, 2); g.Children.Add(ms);
            _compare.Children.Add(g);
        }
        var distinct = _cmpRows.Where(c => c.Ms != null).Select(c => c.Answer).Distinct().Count();
        if (distinct > 1) _compare.Children.Add(Ui.Caption($"Резолверы вернули разные ответы ({distinct} вариантов) — нормально для CDN, подозрительно для обычного сайта."));
        _cmp.IsEnabled = true;
    }

    public override RichReport? Rich()
    {
        if (_resp == null && _cmpRows.Count == 0) return null;
        var r = new RichReport($"{_qname} · {_qtype}");
        if (_resp is { } x)
        {
            r.Metrics(new RMetric("Статус", x.Status, x.Status == "NOERROR" ? RTone.Good : RTone.Bad), new RMetric("Время ответа", $"{x.TimeMs} мс", R.Latency(x.TimeMs)),
                new RMetric("Записей", $"{x.Records.Count}"), new RMetric("Сервер", x.Server));
            if (x.Records.Count > 0)
            {
                r.Heading("Записи");
                r.Table(["Имя", ">TTL", "Тип", "Значение"], x.Records.Select(c => new[] { R.C(c.Name, mono: true), R.C($"{c.Ttl}"), R.C(c.Type, RTone.Accent), R.C(c.Data, mono: true) }));
            }
        }
        if (_cmpRows.Count > 0)
        {
            r.Heading("Сравнение резолверов");
            r.Chart(new RChart("Время ответа", "мс", [new RSeries("", _cmpRows.Select(c => c.Ms is { } m ? (double?)m : null).ToList())])
                { XLabels = _cmpRows.Select(c => c.Label).ToList(), Bars = true });
            r.Table(["Резолвер", "Адрес", ">Время", "Ответ"], _cmpRows.Select(c => new[]
                { R.C(c.Label), R.C(c.Ip, mono: true), R.C(c.Ms is { } m ? $"{m} мс" : "—", R.Latency(c.Ms)), R.C(c.Answer, mono: true) }));
        }
        return r;
    }
}

// ---------------------------------------------------------------- Whois

public sealed class WhoisTool : ToolView
{
    readonly TextBox _q = Ui.Field("Домен или IP-адрес", "wikipedia.org");
    readonly Button _go;
    readonly StackPanel _summary = Ui.V(4);
    readonly ConsoleView _console = new("Ответ WHOIS-сервера появится здесь");
    string _raw = "", _query = "";

    public WhoisTool()
    {
        _go = Ui.Button("Запросить", Run, MaterialIconKind.Magnify, accent: true);
        _q.OnEnter(Run);
        var top = Ui.V(12, Ui.Row(8, _q, _go), _summary);
        top.Margin = new Thickness(0, 0, 0, 12);
        DockPanel.SetDock(top, Dock.Top);
        Content = new DockPanel { Children = { top, _console } };
    }

    async void Run()
    {
        var q = Validator.Host(_q.Text);
        if (q == null) return;
        _go.IsEnabled = false;
        _console.Value = "Запрос…";
        _summary.Children.Clear();
        try
        {
            _raw = await Task.Run(() => WhoisClient.Query(q));
            _query = q;
            _console.Value = _raw;
            Summarize();
        }
        catch (Exception e) { _console.Value = "Ошибка: " + e.Message; }
        _go.IsEnabled = true;
    }

    void Summarize()
    {
        string? Find(params string[] keys)
        {
            foreach (var k in keys)
            {
                var m = Regex.Match(_raw, $@"^\s*{Regex.Escape(k)}\s*:\s*(.+)$", RegexOptions.Multiline | RegexOptions.IgnoreCase);
                if (m.Success && m.Groups[1].Value.Trim().Length > 0) return m.Groups[1].Value.Trim();
            }
            return null;
        }
        var items = new (string, string?)[]
        {
            ("Регистратор", Find("Registrar", "registrar", "Sponsoring Registrar")),
            ("Создан", Find("Creation Date", "created", "Registered on", "Created On")),
            ("Истекает", Find("Registry Expiry Date", "Registrar Registration Expiration Date", "paid-till", "Expiry Date", "Expiration Date", "expires")),
            ("Обновлён", Find("Updated Date", "last-modified", "changed")),
            ("Владелец", Find("Registrant Organization", "org", "OrgName", "Organization", "owner")),
            ("Сеть", Find("NetRange", "inetnum", "CIDR", "route")),
            ("Страна", Find("Registrant Country", "Country", "country")),
            ("NS", Find("Name Server", "nserver")),
        };
        var any = false;
        foreach (var (k, v) in items)
            if (v != null) { _summary.Children.Add(Ui.Kv(k, v, 130, mono: false)); any = true; }
        if (any) _summary.Children.Insert(0, Ui.Headline("Кратко"));
    }

    public override RichReport? Rich()
    {
        if (_raw.Length == 0) return null;
        var r = new RichReport($"Запрос: {_query}");
        var keys = new HashSet<string> { "domain name", "registrar", "creation date", "registry expiry date", "expiry date", "paid-till",
            "name server", "nserver", "org", "orgname", "netname", "country", "cidr", "inetnum", "origin" };
        var seen = new HashSet<string>();
        var pairs = new List<(string, RCell)>();
        foreach (var line in _raw.Split('\n'))
        {
            var c = line.IndexOf(':');
            if (c <= 0) continue;
            var k = line[..c].Trim(); var v = line[(c + 1)..].Trim();
            if (v.Length == 0 || !keys.Contains(k.ToLowerInvariant()) || !seen.Add(k.ToLowerInvariant() + v) || pairs.Count >= 16) continue;
            pairs.Add((k, R.C(v)));
        }
        if (pairs.Count > 0) { r.Heading("Главное"); r.Pairs(pairs); }
        r.Heading("Полный ответ");
        r.Pre(_raw);
        return r;
    }
}

// ---------------------------------------------------------------- Распространение DNS

public sealed record PublicResolver(string Name, string Ip, string Country, string Flag);

public static class PublicResolvers
{
    /// <summary>Те же серверы, что в macOS- и Android-версиях; страна — по оператору (anycast отвечает из ближайшего узла).</summary>
    public static readonly PublicResolver[] All =
    [
        new("Google", "8.8.8.8", "США", "US"),
        new("Cloudflare", "1.1.1.1", "США", "US"),
        new("Quad9", "9.9.9.9", "Швейцария", "CH"),
        new("OpenDNS", "208.67.222.222", "США", "US"),
        new("Level3 / Lumen", "4.2.2.1", "США", "US"),
        new("UltraDNS", "156.154.70.1", "США", "US"),
        new("Verisign", "64.6.64.6", "США", "US"),
        new("Comodo", "8.26.56.26", "США", "US"),
        new("Hurricane Electric", "74.82.42.42", "США", "US"),
        new("CleanBrowsing", "185.228.168.9", "США", "US"),
        new("Control D", "76.76.2.0", "Канада", "CA"),
        new("UOL", "200.221.11.100", "Бразилия", "BR"),
        new("AdGuard", "94.140.14.14", "Кипр", "CY"),
        new("DNS.Watch", "84.200.69.80", "Германия", "DE"),
        new("SafeDNS", "195.46.39.39", "Европа", "EU"),
        new("Яндекс", "77.88.8.8", "Россия", "RU"),
        new("KT", "168.126.63.1", "Южная Корея", "KR"),
        new("Quad101", "101.101.101.101", "Тайвань", "TW"),
        new("AliDNS", "223.5.5.5", "Китай", "CN"),
        new("DNSPod (Tencent)", "119.29.29.29", "Китай", "CN"),
        new("Baidu", "180.76.76.76", "Китай", "CN"),
    ];
}

public sealed class PropagationTool : ToolView
{
    static readonly string[] Types = ["A", "AAAA", "CNAME", "MX", "NS", "TXT", "SOA", "CAA"];
    static readonly IBrush[] Palette = [Ui.Green, Ui.Orange, Ui.Purple, new SolidColorBrush(Color.Parse("#FF6482")), new SolidColorBrush(Color.Parse("#64D2FF")), Ui.Yellow];

    sealed class RowData(PublicResolver r)
    {
        public readonly PublicResolver R = r;
        public List<string> Answers = [];
        public long? Ttl, Ms;
        public string Status = "…";
        public bool Done;
        public bool Ok => Status == "NOERROR";
        public string Key => Answers.Count == 0 ? "∅ " + Status : string.Join("\n", Answers.Order());
    }

    readonly TextBox _name = Ui.Field("Домен", "example.com");
    readonly Ui.Segmented _type;
    readonly Ui.RunButton _run;
    readonly TextBlock _status = Ui.Caption("");
    readonly StackPanel _groups = Ui.V(4);
    readonly Table _table = new(["", "Сервер", "Страна", "Ответ", "TTL", "Время"], ["16", "200", "120", "*", "80", "70"], "Введите домен и нажмите «Проверить»");
    readonly List<RowData> _rows = new();
    CancellationTokenSource? _cts;
    string _qname = "", _qtype = "A";

    public PropagationTool()
    {
        _type = new Ui.Segmented(Types, 0, _ => { });
        _run = new Ui.RunButton("Проверить", "Стоп", Start, () => _cts?.Cancel());
        _name.OnEnter(Start);
        var top = Ui.V(10, Ui.Row(8, _name, _run), _type, _status, _groups);
        top.Margin = new Thickness(0, 0, 0, 12);
        DockPanel.SetDock(top, Dock.Top);
        var hint = Ui.Caption("Страна указана по оператору: крупные сервисы работают через anycast и отвечают из ближайшего узла. Разные ответы сразу после смены записи — нормально, пока не истёк TTL.");
        hint.Margin = new Thickness(0, 10, 0, 0);
        DockPanel.SetDock(hint, Dock.Bottom);
        Content = new DockPanel { Children = { top, hint, _table } };
    }

    List<(string Key, int Count)> Groups => _rows.Where(r => r.Done && r.Ok).GroupBy(r => r.Key)
        .Select(g => (g.Key, g.Count())).OrderByDescending(g => g.Item2).ToList();

    int? GroupIndex(RowData r, List<(string Key, int Count)> g)
    {
        if (!r.Ok) return null;
        var i = g.FindIndex(x => x.Key == r.Key);
        return i >= 0 ? i : null;
    }

    async void Start()
    {
        var n = Validator.Host(_name.Text);
        if (n == null) { _status.Text = "Некорректное имя"; return; }
        _cts?.Cancel();
        var cts = _cts = new CancellationTokenSource();
        var t = Types[_type.Selected];
        _qname = n; _qtype = t;
        _rows.Clear();
        _rows.AddRange(PublicResolvers.All.Select(r => new RowData(r)));
        _status.Text = "";
        _run.SetRunning(true);
        Render();
        var sw = Stopwatch.StartNew();
        await Task.WhenAll(_rows.Select(row => Task.Run(() =>
        {
            DnsClient.Response? resp = null;
            for (var i = 0; i < 2 && resp == null && !cts.IsCancellationRequested; i++)
                try { resp = DnsClient.Query(n, t, row.R.Ip, 3000); } catch { }
            Ui.Post(() =>
            {
                if (_cts != cts) return;
                if (resp == null) row.Status = "нет ответа";
                else
                {
                    var typed = resp.Records.Where(r => r.Type == t).ToList();
                    var recs = typed.Count > 0 ? typed : resp.Records;
                    row.Answers = recs.Select(r => r.Type == t ? r.Data : $"{r.Type} {r.Data}").ToList();
                    row.Ttl = recs.Count > 0 ? recs.Min(r => r.Ttl) : null;
                    row.Ms = resp.TimeMs;
                    row.Status = resp.Status;
                }
                row.Done = true;
                Render();
            });
        })));
        await Task.Delay(50);
        if (_cts != cts) return;
        var g = Groups;
        _status.Text = $"{n} {t}: ответили {_rows.Count(r => r.Ok)} из {_rows.Count} за {sw.Elapsed.TotalSeconds.F(1)} с · " +
                       (g.Count <= 1 ? "ответ везде одинаковый" : $"вариантов ответа: {g.Count}, основной у {g[0].Count}");
        _cts = null;
        _run.SetRunning(false);
    }

    void Render()
    {
        var g = Groups;
        _groups.Children.Clear();
        if (g.Count > 1)
        {
            _groups.Children.Add(Ui.Headline("Варианты ответа"));
            for (var i = 0; i < g.Count; i++)
                _groups.Children.Add(Ui.H(8, Ui.Text("●", 12, Palette[i % Palette.Length]),
                    Ui.Text($"{i + 1}: {g[i].Count} серв. —", 12, Ui.Secondary), Ui.Text(g[i].Key.Replace("\n", ", "), 12, mono: true)));
        }
        _table.SetRows(_rows.Select(r =>
        {
            var gi = GroupIndex(r, g);
            var ans = !r.Done ? Table.Cell("…", Ui.Secondary)
                : r.Answers.Count == 0 ? Table.Cell(r.Ok ? "нет записей" : r.Status, r.Ok ? Ui.Secondary : Ui.Red)
                : new SelectableTextBlock { Text = string.Join("\n", r.Answers), FontFamily = Ui.Mono, FontSize = 12, TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center };
            return new Table.Row(
                Ui.Text(gi != null && g.Count > 1 ? "●" : "", 12, gi is { } x ? Palette[x % Palette.Length] : Ui.Secondary),
                Table.Cell2(r.R.Name, r.R.Ip, mono: false),
                Table.Cell(r.R.Country, Ui.Secondary),
                ans,
                Table.Cell(r.Ttl?.ToString() ?? "", Ui.Secondary, mono: true),
                Table.Cell(r.Ms is { } m ? $"{m} мс" : "", Ui.Secondary, mono: true)) { Tall = true };
        }));
    }

    public override RichReport? Rich()
    {
        if (_rows.Count == 0) return null;
        var g = Groups;
        var r = new RichReport($"{_qname} · {_qtype}");
        var done = _rows.Where(x => x.Done).ToList();
        var agree = g.Count > 0 ? g[0].Count : 0;
        r.Metrics(new RMetric("Серверов", $"{_rows.Count}"), new RMetric("Ответили", $"{done.Count(x => x.Ok)}"),
            new RMetric("Вариантов ответа", $"{g.Count}", g.Count > 1 ? RTone.Warn : RTone.Good),
            new RMetric("С большинством", $"{agree} из {done.Count}", agree == done.Count ? RTone.Good : RTone.Warn));
        r.Text(_status.Text);
        if (g.Count > 0)
        {
            r.Heading("Варианты ответа");
            r.Table(["Вариант", ">Серверов", "Ответ"], g.Select((x, i) => new[] { R.C($"{i + 1}", i == 0 ? RTone.Good : RTone.Warn), R.C($"{x.Count}"), R.C(x.Key, mono: true) }));
        }
        r.Heading("По серверам");
        r.Table(["Сервер", "Адрес", "Страна", "Ответ", ">TTL", ">Время"], _rows.Select(x =>
        {
            var gi = GroupIndex(x, g);
            return new[]
            {
                R.C(x.R.Name), R.C(x.R.Ip, mono: true), R.C(x.R.Country),
                R.C(gi is { } i ? $"вариант {i + 1}" : x.Status, gi == 0 ? RTone.Good : x.Ok ? RTone.Warn : RTone.Bad),
                R.C(x.Ttl?.ToString() ?? "—"), R.C(x.Ms is { } m ? $"{m} мс" : "—"),
            };
        }));
        return r;
    }
}

// ---------------------------------------------------------------- Сертификаты: общее

public sealed record CertInfo(string Subject, string Issuer, DateTime NotBefore, DateTime NotAfter, List<string> Sans,
    string Sha256, string KeyInfo, string SigAlg);

public static class CertUtil
{
    public static string Cn(string dn)
    {
        var m = Regex.Match(dn, @"CN=([^,]+)");
        if (m.Success) return m.Groups[1].Value.Trim();
        m = Regex.Match(dn, @"O=([^,]+)");
        return m.Success ? m.Groups[1].Value.Trim() : dn;
    }

    public static CertInfo Info(X509Certificate2 c)
    {
        var sans = new List<string>();
        foreach (var ext in c.Extensions)
            if (ext is X509SubjectAlternativeNameExtension san)
            {
                sans.AddRange(san.EnumerateDnsNames());
                sans.AddRange(san.EnumerateIPAddresses().Select(a => a.ToString()));
            }
        var sha = Convert.ToHexString(SHA256.HashData(c.RawData));
        sha = string.Join(':', Enumerable.Range(0, sha.Length / 2).Select(i => sha.Substring(i * 2, 2)));
        string key;
        if (c.GetRSAPublicKey() is { } rsa) key = $"RSA {rsa.KeySize} бит";
        else if (c.GetECDsaPublicKey() is { } ec) key = $"EC {ec.KeySize} бит";
        else key = c.PublicKey.Oid.FriendlyName ?? c.PublicKey.Oid.Value ?? "?";
        return new CertInfo(Cn(c.Subject), Cn(c.Issuer), c.NotBefore, c.NotAfter, sans, sha, key, c.SignatureAlgorithm.FriendlyName ?? "");
    }

    public static string Tls(SslProtocols p) => p switch
    {
        SslProtocols.Tls13 => "TLS 1.3",
        SslProtocols.Tls12 => "TLS 1.2",
#pragma warning disable SYSLIB0039
        SslProtocols.Tls11 => "TLS 1.1",
        SslProtocols.Tls => "TLS 1.0",
#pragma warning restore SYSLIB0039
        _ => p.ToString(),
    };

    public static string TrustError(SslPolicyErrors e, X509Chain? chain)
    {
        if (e == SslPolicyErrors.None) return "";
        if (e.HasFlag(SslPolicyErrors.RemoteCertificateNameMismatch)) return "имя сервера не совпадает с сертификатом";
        if (e.HasFlag(SslPolicyErrors.RemoteCertificateNotAvailable)) return "сервер не прислал сертификат";
        var st = chain?.ChainStatus.Select(s => s.Status).ToList() ?? [];
        if (st.Contains(X509ChainStatusFlags.NotTimeValid)) return "срок действия истёк или ещё не начался";
        if (st.Contains(X509ChainStatusFlags.Revoked)) return "сертификат отозван";
        if (st.Contains(X509ChainStatusFlags.UntrustedRoot) || st.Contains(X509ChainStatusFlags.PartialChain))
            return "не доверенный: самоподписанный или неизвестный издатель";
        return "цепочка не прошла проверку: " + string.Join(", ", st);
    }

    public static string Translate(Exception e)
    {
        for (var c = e; c != null; c = c.InnerException)
        {
            if (c is SocketException se)
                return se.SocketErrorCode switch
                {
                    SocketError.HostNotFound or SocketError.NoData => "имя не найдено в DNS",
                    SocketError.ConnectionRefused => "соединение отклонено: порт закрыт",
                    SocketError.TimedOut => "нет ответа",
                    _ => se.Message,
                };
            if (c is OperationCanceledException or TimeoutException) return "нет ответа";
            if (c is AuthenticationException) return "ошибка TLS-рукопожатия: " + (c.InnerException?.Message ?? c.Message);
        }
        return e.Message;
    }

    /// <summary>
    /// TLS-рукопожатие: цепочку забираем даже у недействительного сертификата,
    /// а результат штатной проверки (доверие + имя хоста) записываем отдельно.
    /// </summary>
    public sealed record Handshake(List<X509Certificate2> Chain, string TrustError, SslProtocols Protocol, string Cipher, string? Error);

    public static async Task<Handshake> FetchAsync(string host, int port, int timeoutMs = 8000, Socket? connected = null)
    {
        List<X509Certificate2> chain = [];
        var trust = "";
        try
        {
            using var cts = new CancellationTokenSource(timeoutMs);
            Socket sock;
            if (connected != null) sock = connected;
            else
            {
                sock = new Socket(SocketType.Stream, ProtocolType.Tcp);
                await sock.ConnectAsync(host, port, cts.Token);
            }
            await using var ns = new NetworkStream(sock, ownsSocket: true);
            await using var ssl = new SslStream(ns, false, (_, cert, ch, errors) =>
            {
                if (ch != null) chain = ch.ChainElements.Select(e => new X509Certificate2(e.Certificate)).ToList();
                if (chain.Count == 0 && cert != null) chain = [new X509Certificate2(cert)];
                trust = TrustError(errors, ch);
                return true;
            });
            await ssl.AuthenticateAsClientAsync(new SslClientAuthenticationOptions
            {
                TargetHost = host,
                CertificateRevocationCheckMode = X509RevocationMode.NoCheck,
            }, cts.Token);
            return new(chain, trust, ssl.SslProtocol, ssl.NegotiatedCipherSuite.ToString(), null);
        }
        catch (Exception e)
        {
            return new(chain, trust, SslProtocols.None, "", chain.Count > 0 && trust.Length > 0 ? null : Translate(e));
        }
    }
}

// ---------------------------------------------------------------- HTTP

public sealed class HttpTool : ToolView
{
    sealed record Result(string FinalUrl, int Code, string Reason, List<(string K, string V)> Headers, List<string> Redirects,
        double DnsMs, double ConnectMs, double? TlsMs, double TtfbMs, double TotalMs, long Bytes, string Ip,
        string? Tls, string? Cipher, List<CertInfo> Certs, string? TrustError);

    readonly TextBox _url = Ui.Field("https://example.com", "https://www.microsoft.com");
    readonly Ui.Segmented _method;
    bool _follow = true;
    readonly Button _go;
    readonly StackPanel _out = Ui.V(12);
    Result? _res;

    public HttpTool()
    {
        _method = new Ui.Segmented(["GET", "HEAD"], 0, _ => { });
        _go = Ui.Button("Запросить", Run, MaterialIconKind.Send, accent: true);
        _url.OnEnter(Run);
        Content = Ui.Scroll(Ui.V(12,
            Ui.Row(8, _url, _go),
            Ui.H(16, _method, Ui.Check("Следовать перенаправлениям", true, v => _follow = v)),
            _out));
    }

    async void Run()
    {
        var u = (_url.Text ?? "").Trim();
        if (u.Length == 0) return;
        if (!u.Contains("://")) u = "https://" + u;
        if (!Uri.TryCreate(u, UriKind.Absolute, out var uri) || uri.Scheme is not ("http" or "https")) { Error("Некорректный адрес"); return; }
        _go.IsEnabled = false;
        _out.Children.Clear();
        _out.Children.Add(Ui.Caption("Запрос…"));
        try
        {
            _res = await Probe(uri, _method.Selected == 1 ? "HEAD" : "GET", _follow);
            Render();
        }
        catch (Exception e) { _res = null; Error(CertUtil.Translate(e)); }
        _go.IsEnabled = true;
    }

    void Error(string s)
    {
        _out.Children.Clear();
        _out.Children.Add(Ui.Text(s, 13, Ui.Red, wrap: true));
    }

    static readonly HttpClient Client = new(new SocketsHttpHandler
    {
        AllowAutoRedirect = false, AutomaticDecompression = DecompressionMethods.All, PooledConnectionLifetime = TimeSpan.Zero,
        SslOptions = { RemoteCertificateValidationCallback = (_, _, _, _) => true }, // проверку делаем сами в CertUtil
    }) { Timeout = TimeSpan.FromSeconds(15) };

    static async Task<Result> Probe(Uri start, string method, bool follow)
    {
        var redirects = new List<string>();
        var current = start;
        for (var hop = 0; hop < 10; hop++)
        {
            var https = current.Scheme == "https";
            // Отдельно меряем DNS, TCP и TLS: HttpClient не отдаёт такие тайминги.
            var sw = Stopwatch.StartNew();
            var addrs = IPAddress.TryParse(current.Host, out var lit) ? [lit] : await Dns.GetHostAddressesAsync(current.Host);
            var addr = addrs.FirstOrDefault(a => a.AddressFamily == AddressFamily.InterNetwork) ?? addrs.First();
            var dnsMs = sw.Elapsed.TotalMilliseconds;
            var sock = new Socket(addr.AddressFamily, SocketType.Stream, ProtocolType.Tcp);
            using (var cts = new CancellationTokenSource(8000)) await sock.ConnectAsync(addr, current.Port, cts.Token);
            var connectMs = sw.Elapsed.TotalMilliseconds - dnsMs;
            double? tlsMs = null; string? tls = null, cipher = null, trustErr = null;
            List<CertInfo> certs = [];
            if (https)
            {
                var t0 = sw.Elapsed.TotalMilliseconds;
                var hs = await CertUtil.FetchAsync(current.IdnHost, current.Port, 8000, sock);
                if (hs.Error != null) throw new Exception("TLS: " + hs.Error);
                tlsMs = sw.Elapsed.TotalMilliseconds - t0;
                tls = CertUtil.Tls(hs.Protocol); cipher = hs.Cipher;
                certs = hs.Chain.Select(CertUtil.Info).ToList();
                trustErr = hs.TrustError.Length > 0 ? hs.TrustError : null;
            }
            else sock.Dispose();

            // Сам запрос — штатным клиентом
            var r0 = sw.Elapsed.TotalMilliseconds;
            using var req = new HttpRequestMessage(new HttpMethod(method), current);
            req.Headers.UserAgent.ParseAdd("SysAdminTool/1.20 (Windows)");
            using var resp = await Client.SendAsync(req, HttpCompletionOption.ResponseHeadersRead);
            var ttfb = sw.Elapsed.TotalMilliseconds - r0;
            long bytes = 0;
            if (method != "HEAD")
            {
                try
                {
                    await using var s = await resp.Content.ReadAsStreamAsync();
                    var buf = new byte[16384]; int n;
                    while ((n = await s.ReadAsync(buf)) > 0) bytes += n;
                }
                catch { }
            }
            var total = sw.Elapsed.TotalMilliseconds;
            var headers = resp.Headers.Concat(resp.Content.Headers).SelectMany(h => h.Value.Select(v => (h.Key, v)))
                .OrderBy(h => h.Key, StringComparer.OrdinalIgnoreCase).ToList();
            var code = (int)resp.StatusCode;
            if (follow && code is >= 300 and < 400 && resp.Headers.Location is { } loc)
            {
                redirects.Add($"{code} → {loc}");
                current = loc.IsAbsoluteUri ? loc : new Uri(current, loc);
                continue;
            }
            return new Result(current.ToString(), code, resp.ReasonPhrase ?? "", headers, redirects, dnsMs, connectMs, tlsMs, ttfb, total,
                bytes, addr.ToString(), tls, cipher, certs, trustErr);
        }
        throw new Exception("Слишком много перенаправлений");
    }

    void Render()
    {
        var r = _res!;
        _out.Children.Clear();
        var codeColor = r.Code < 300 ? Ui.Green : r.Code < 400 ? Ui.Orange : Ui.Red;
        _out.Children.Add(Ui.CardOf(Ui.V(6,
            Ui.H(10, Ui.Text($"{r.Code}", 28, codeColor, FontWeight.Bold), Ui.Text(r.Reason, 16, codeColor)),
            Ui.Text(r.FinalUrl, 12, Ui.Secondary, mono: true, wrap: true),
            Ui.Caption($"IP {r.Ip} · {Fmt.Bytes(r.Bytes)}" + (r.Tls != null ? $" · {r.Tls}, {r.Cipher}" : "")))));

        // Тайминги: полоска с этапами
        var phases = new List<(string, double, IBrush)> { ("DNS", r.DnsMs, Ui.Purple), ("TCP", r.ConnectMs, Ui.Orange) };
        if (r.TlsMs is { } tl) phases.Add(("TLS", tl, Ui.Yellow));
        phases.Add(("Ожидание ответа", r.TtfbMs, Ui.Accent));
        var rest = Math.Max(0, r.TotalMs - phases.Sum(p => p.Item2));
        phases.Add(("Загрузка", rest, Ui.Green));
        var bar = new Grid { Height = 14, ColumnDefinitions = new(string.Join(",", phases.Select(p => $"{Math.Max(p.Item2, r.TotalMs / 200).F(3)}*"))) };
        for (var i = 0; i < phases.Count; i++)
        {
            var b = new Border { Background = phases[i].Item3, CornerRadius = new CornerRadius(i == 0 ? 4 : 0, i == phases.Count - 1 ? 4 : 0, i == phases.Count - 1 ? 4 : 0, i == 0 ? 4 : 0) };
            ToolTip.SetTip(b, $"{phases[i].Item1}: {Fmt.Ms(phases[i].Item2)}");
            Grid.SetColumn(b, i);
            bar.Children.Add(b);
        }
        var legend = new WrapPanel();
        foreach (var p in phases)
            legend.Children.Add(Ui.H(5, Ui.Text("●", 12, p.Item3), Ui.Text($"{p.Item1} {Fmt.Ms(p.Item2)}", 12, Ui.Secondary)).Also(x => x.Margin = new Thickness(0, 4, 16, 0)));
        _out.Children.Add(Ui.Card($"Время: {Fmt.Ms(r.TotalMs)}", bar, legend));

        if (r.Redirects.Count > 0)
            _out.Children.Add(Ui.Card("Перенаправления", r.Redirects.Select(x => (Control)Ui.Text(x, 12, mono: true, wrap: true)).ToArray()));

        if (r.Certs.Count > 0)
        {
            var list = new List<Control>();
            if (r.TrustError != null) list.Add(Ui.Text("⚠ " + r.TrustError, 13, Ui.Red, wrap: true));
            for (var i = 0; i < r.Certs.Count; i++)
            {
                var c = r.Certs[i];
                var days = (int)Math.Floor((c.NotAfter - DateTime.Now).TotalDays);
                var role = i == 0 ? "Сертификат сайта" : i == r.Certs.Count - 1 ? "Корневой" : "Промежуточный";
                var box = Ui.V(3,
                    Ui.H(8, Ui.Text(c.Subject, 13, null, FontWeight.SemiBold), Ui.Text(role, 11, Ui.Secondary)),
                    Ui.Kv("Издатель", c.Issuer, 130, mono: false),
                    Ui.Kv("Действует", $"{Fmt.Date(c.NotBefore)} — {Fmt.Date(c.NotAfter)} ({(days < 0 ? $"истёк {-days} дн. назад" : $"ещё {days} дн.")})", 130, mono: false,
                        color: days < 0 ? Ui.Red : days < 15 ? Ui.Orange : null),
                    Ui.Kv("Ключ", $"{c.KeyInfo}, {c.SigAlg}", 130, mono: false));
                if (i == 0 && c.Sans.Count > 0) box.Children.Add(Ui.Kv("Имена (SAN)", string.Join(", ", c.Sans.Take(20)) + (c.Sans.Count > 20 ? $" и ещё {c.Sans.Count - 20}" : ""), 130));
                box.Children.Add(Ui.Kv("SHA-256", c.Sha256, 130).Also(g => ((TextBlock)g.Children[1]).FontSize = 11));
                if (i > 0) box.Margin = new Thickness(0, 10, 0, 0);
                list.Add(box);
            }
            _out.Children.Add(Ui.Card("Цепочка сертификатов", list.ToArray()));
        }

        var hdr = Ui.V(2);
        foreach (var (k, v) in r.Headers)
        {
            var g = new Grid { ColumnDefinitions = new("230,*") };
            g.Children.Add(Ui.Text(k, 12, Ui.Accent, mono: true));
            var val = new SelectableTextBlock { Text = v, FontFamily = Ui.Mono, FontSize = 12, TextWrapping = TextWrapping.Wrap };
            Grid.SetColumn(val, 1);
            g.Children.Add(val);
            hdr.Children.Add(g);
        }
        _out.Children.Add(Ui.Card($"Заголовки ответа ({r.Headers.Count})", hdr));
    }

    public override RichReport? Rich()
    {
        if (_res is not { } x) return null;
        var r = new RichReport(x.FinalUrl);
        r.Metrics(new List<RMetric?>
        {
            new("Ответ", $"{x.Code} {x.Reason}", x.Code < 300 ? RTone.Good : x.Code < 400 ? RTone.Accent : RTone.Bad),
            new("Время", $"{Math.Round(x.TotalMs)} мс", x.TotalMs < 500 ? RTone.Good : x.TotalMs < 1500 ? RTone.Warn : RTone.Bad),
            new("Размер", Fmt.Bytes(x.Bytes)),
            x.Tls != null ? new RMetric("TLS", x.Tls, Note: x.Cipher) : null,
        }.OfType<RMetric>());
        r.Pairs([("Адрес сервера", R.C(x.Ip, mono: true))]);
        if (x.TrustError != null) r.Note(RTone.Bad, $"Сертификат не доверен: {x.TrustError}");
        var t = new List<(string, double)> { ("DNS", x.DnsMs), ("Соединение", x.ConnectMs) };
        if (x.TlsMs is { } tls) t.Add(("TLS", tls));
        t.Add(("Ожидание ответа", x.TtfbMs)); t.Add(("Всего", x.TotalMs));
        r.Heading("Тайминги");
        r.Chart(new RChart("Этапы запроса", "мс", [new RSeries("", t.Select(v => (double?)v.Item2).ToList())]) { XLabels = t.Select(v => v.Item1).ToList(), Bars = true });
        r.Table(["Этап", ">Время"], t.Select(v => new[] { R.C(v.Item1), R.C(R.Ms(v.Item2)) }));
        if (x.Redirects.Count > 0)
        {
            r.Heading("Перенаправления");
            r.Table(["№", "Адрес"], x.Redirects.Select((u, i) => new[] { R.C($"{i + 1}"), R.C(u, mono: true) }));
        }
        if (x.Certs.Count > 0)
        {
            r.Heading("Цепочка сертификатов");
            r.Table(["Кому выдан", "Кем выдан", "Действует до", ">Осталось", "Ключ"], x.Certs.Select(c =>
            {
                var d = (int)Math.Floor((c.NotAfter - DateTime.Now).TotalDays);
                return new[] { R.C(c.Subject), R.C(c.Issuer), R.C(Fmt.Date(c.NotAfter)), R.C($"{d} дн.", d < 0 ? RTone.Bad : d < 14 ? RTone.Warn : RTone.Good), R.C(c.KeyInfo) };
            }));
        }
        if (x.Headers.Count > 0)
        {
            r.Heading("Заголовки ответа");
            r.Table(["Заголовок", "Значение"], x.Headers.Select(h => new[] { R.C(h.K, RTone.Accent, true), R.C(h.V, mono: true) }));
        }
        return r;
    }
}

public static class ControlExt
{
    public static T Also<T>(this T c, Action<T> a) { a(c); return c; }
}

// ---------------------------------------------------------------- Сроки SSL-сертификатов

public sealed class CertsTool : ToolView
{
    public sealed class Target
    {
        public string Host = "";
        public int Port = 443;
        public string Id => $"{Host}:{Port}";
        public string Label => Port == 443 ? Host : Id;
    }

    sealed record Check(DateTime? NotAfter, string Issuer, string Tls, bool Trusted, string? TrustError, string? Error)
    {
        public int? DaysLeft => NotAfter is { } d ? (int)Math.Floor((d - DateTime.Now).TotalDays) : null;
    }

    sealed class Notified { public string Id = ""; public int T; }

    static readonly int[] Thresholds = [30, 14, 7, 1, 0];

    readonly List<Target> _targets;
    readonly Dictionary<string, Check> _results = new();
    readonly TextBox _new = Ui.Field("домен или домен:порт");
    readonly Button _checkAll;
    readonly CheckBox _notifyBox;
    readonly StatCard _count = new("Сайтов"), _soon = new("Истекают ≤ 30 дн."), _bad = new("С ошибками"), _doms = new("Домены ≤ 30 дн."), _last = new("Проверено");
    /// <summary>Сроки регистрации по доменам; хранятся между запусками, чтобы не спрашивать реестры лишний раз.</summary>
    readonly Dictionary<string, DomainExpiry.Info> _domains = Prefs.List<DomainExpiry.Info>("certs.domains").DistinctBy(d => d.Name).ToDictionary(d => d.Name);
    bool _asking;
    readonly Table _table = new(["", "Сайт", "Осталось", "Действует до", "Домен", "Издатель", "TLS", ""],
        ["16", "*", "150", "105", "95", "*", "60", "34"], "Добавьте сайты для проверки");
    bool _notify, _running;
    DateTime? _lastCheck;

    public CertsTool()
    {
        _targets = Prefs.List<Target>("certs.targets");
        if (_targets.Count == 0 && !Prefs.Bool("certs.saved"))
            _targets = [new() { Host = "github.com" }, new() { Host = "wikipedia.org" }, new() { Host = "expired.badssl.com" }];
        _notify = Prefs.Bool("certs.notify");
        _new.OnEnter(Add);
        _notifyBox = Ui.Check("Уведомлять за 30, 14, 7 и 1 день до окончания", _notify, v => { _notify = v; Prefs.SetBool("certs.notify", v); if (v) NotifyIfNeeded(); });
        _checkAll = Ui.Button("Проверить все", () => _ = CheckAsync(_targets.ToList()), MaterialIconKind.Refresh, accent: true);
        var top = Ui.V(12,
            Ui.Row(8, _new, Ui.Button("Добавить", Add, MaterialIconKind.Plus), _checkAll),
            _notifyBox,
            Ui.Columns(8, _count, _soon, _doms, _bad, _last));
        top.Margin = new Thickness(0, 0, 0, 12);
        DockPanel.SetDock(top, Dock.Top);
        var hint = Ui.Caption("Сертификаты проверяются при запуске и раз в 12 часов, пока приложение открыто. Соединение только устанавливает TLS и сразу закрывается — данные не передаются. Срок домена программа раз в сутки спрашивает у его реестра; некоторые реестры, например .de, его не сообщают.");
        hint.Margin = new Thickness(0, 10, 0, 0);
        DockPanel.SetDock(hint, Dock.Bottom);
        Content = new DockPanel { Children = { top, hint, _table } };
        Render();
    }

    List<string> DomainNames() => _targets.Select(t => DomainExpiry.Registered(t.Host)).OfType<string>().Distinct().Order().ToList();
    int DomainsSoon() => DomainNames().Count(n => (_domains.GetValueOrDefault(n)?.DaysLeft ?? 999) <= 30);

    /// <summary>Сертификаты и домены, которым осталось не больше 30 дней: для сводки.</summary>
    public List<string> Expiring() => _targets.Select(t => (Name: $"Сертификат {t.Label}", Days: _results.GetValueOrDefault(t.Id)?.DaysLeft))
        .Concat(DomainNames().Select(n => (Name: $"Домен {n}", Days: _domains.GetValueOrDefault(n)?.DaysLeft)))
        .Where(x => x.Days <= 30).OrderBy(x => x.Days).Select(x => $"{x.Name}: {DaysText(x.Days!.Value)}").ToList();

    /// <summary>Сайты, срок которых узнать не удалось или ещё не успели.</summary>
    List<Target> UnknownTargets() => _targets.Where(t => _results.GetValueOrDefault(t.Id)?.DaysLeft == null).ToList();
    public List<string> Unknown() => UnknownTargets().Select(t => t.Label).ToList();
    public Task RetryUnknown() => CheckAsync(UnknownTargets());

    /// <summary>Реестры спрашиваем по одному и не чаще раза в сутки.</summary>
    async Task CheckDomains()
    {
        if (_asking) return;
        _asking = true;
        try
        {
            void Store() => Prefs.SetList("certs.domains", _domains.Values.ToList());
            while (DomainNames().FirstOrDefault(n => _domains.GetValueOrDefault(n)?.Stale ?? true) is { } n)
            {
                var i = await DomainExpiry.Fetch(n);
                // Реестр не ответил или отказал: прежний срок остаётся верным.
                if (i.Until == null && i.Error != DomainExpiry.Missing) i.Until = _domains.GetValueOrDefault(n)?.Until;
                _domains[n] = i;
                Store();
                Render();
            }
            var gone = _domains.Keys.Except(DomainNames()).ToList();
            foreach (var g in gone) _domains.Remove(g);
            if (gone.Count > 0) Store();
        }
        finally { _asking = false; }
    }

    void Save()
    {
        Prefs.SetList("certs.targets", _targets);
        Prefs.SetBool("certs.saved", true);
    }

    /// <summary>Проверка при запуске и затем раз в 12 часов, пока приложение работает.</summary>
    public async void StartAutoCheck()
    {
        while (true)
        {
            var last = DateTimeOffset.FromUnixTimeMilliseconds(Prefs.Long("certs.lastAuto"));
            if (_targets.Count > 0 && (DateTimeOffset.Now - last).TotalHours >= 12 || _results.Count == 0 && _targets.Count > 0)
            {
                Prefs.SetLong("certs.lastAuto", DateTimeOffset.Now.ToUnixTimeMilliseconds());
                await CheckAsync(_targets.ToList());
            }
            await Task.Delay(TimeSpan.FromMinutes(10));
        }
    }

    public bool NotifyOn { get => _notify; set => _notifyBox.IsChecked = value; }
    public List<Backup.Cert> BackupCerts() => _targets.Select(t => new Backup.Cert(t.Host, t.Port)).ToList();

    /// <summary>Сайты из резервной копии; если список ещё не меняли, примеры из него не нужны.</summary>
    public string Merge(List<Backup.Cert> list)
    {
        if (list.Count > 0 && !Prefs.Bool("certs.saved")) { _targets.Clear(); _results.Clear(); }
        var added = list.Where(c => !_targets.Any(t => t.Host == c.Host && t.Port == c.Port)).Select(c => new Target { Host = c.Host, Port = c.Port }).ToList();
        _targets.AddRange(added);
        Save();
        Render();
        _ = CheckAsync(added);
        return Backup.Summary(added.Count, 0, list.Count - added.Count);
    }

    public void AddHost(string h)
    {
        _new.Text = h;
        Add();
    }

    void Add()
    {
        var raw = (_new.Text ?? "").Trim().ToLowerInvariant();
        if (raw.Contains("://")) raw = raw[(raw.IndexOf("://") + 3)..];
        raw = raw.Split('/')[0];
        var port = 443;
        if (raw.Count(c => c == ':') == 1)
        {
            if (int.TryParse(raw.Split(':')[1], out var p)) port = p;
            raw = raw.Split(':')[0];
        }
        var h = Validator.Host(raw);
        if (string.IsNullOrEmpty(h) || port is < 1 or > 65535) { Toast($"Некорректное имя: {_new.Text}"); return; }
        _new.Text = "";
        if (_targets.Any(t => t.Host == h && t.Port == port)) return;
        var t = new Target { Host = h, Port = port };
        _targets.Add(t);
        Save();
        Render();
        _ = CheckAsync([t]);
    }

    void Remove(Target t)
    {
        _targets.Remove(t);
        _results.Remove(t.Id);
        Save();
        Render();
    }

    async Task CheckAsync(List<Target> list)
    {
        if (list.Count == 0) return;
        _running = true;
        _checkAll.IsEnabled = false;
        Render();
        await Task.WhenAll(list.Select(async t =>
        {
            var hs = await Task.Run(() => CertUtil.FetchAsync(t.Host, t.Port));
            var leaf = hs.Chain.FirstOrDefault();
            Check c = leaf == null
                ? new(null, "", "", false, null, hs.Error ?? "сервер не прислал сертификат")
                : new(leaf.NotAfter, CertUtil.Cn(leaf.Issuer), hs.Protocol == SslProtocols.None ? "" : CertUtil.Tls(hs.Protocol),
                    hs.TrustError.Length == 0, hs.TrustError.Length > 0 ? hs.TrustError : null, null);
            _results[t.Id] = c;
            Render();
        }));
        _running = false;
        _lastCheck = DateTime.Now;
        _checkAll.IsEnabled = true;
        Render();
        if (_notify) NotifyIfNeeded();
        await CheckDomains();
        if (_notify) NotifyIfNeeded();
    }

    void NotifyIfNeeded()
    {
        var done = Prefs.List<Notified>("certs.notified").ToDictionary(n => n.Id, n => n.T);
        void Warn(string key, int? left, string title, string what)
        {
            if (left is not { } days) return;
            int? th = Thresholds.Where(x => days <= x).Select(x => (int?)x).LastOrDefault();
            if (th == null) { done.Remove(key); return; }
            if (done.TryGetValue(key, out var prev) && prev <= th) return;
            done[key] = th.Value;
            var body = what + (days < 0 ? $" истёк {-days} дн. назад" : days == 0 ? " истекает сегодня" : $" истекает через {days} дн.");
            Notifier.Send(title, body);
        }
        foreach (var t in _targets) Warn(t.Id, _results.GetValueOrDefault(t.Id)?.DaysLeft, $"SSL: {t.Label}", "Сертификат");
        foreach (var n in DomainNames()) Warn("domain/" + n, _domains.GetValueOrDefault(n)?.DaysLeft, $"Домен: {n}", "Срок регистрации");
        Prefs.SetList("certs.notified", done.Select(kv => new Notified { Id = kv.Key, T = kv.Value }).ToList());
    }

    static string DaysText(int d) => d < 0 ? $"истёк {-d} дн. назад" : d == 0 ? "сегодня" : $"{d} дн.";

    static IBrush Color(Check? c)
    {
        return c == null || c.Error != null ? Ui.Secondary : Color(c.DaysLeft);
    }

    static IBrush Color(int? days)
    {
        if (days is not { } d) return Ui.Secondary;
        return d < 8 ? Ui.Red : d < 15 ? Ui.Orange : d < 31 ? Ui.Yellow : Ui.Green;
    }

    IEnumerable<Target> Sorted => _targets.OrderBy(t => _results.GetValueOrDefault(t.Id)?.DaysLeft ?? int.MaxValue).ThenBy(t => t.Label);

    void Render()
    {
        var soon = _results.Values.Count(r => (r.DaysLeft ?? 999) <= 30);
        var bad = _results.Values.Count(r => r.Error != null || !r.Trusted);
        _count.Set(_targets.Count.ToString());
        _soon.Set(soon.ToString(), soon > 0 ? Ui.Orange : null);
        var doms = DomainsSoon();
        _doms.Set(doms.ToString(), doms > 0 ? Ui.Orange : null);
        _bad.Set(bad.ToString(), bad > 0 ? Ui.Red : null);
        _last.Set(_running ? "идёт…" : _lastCheck is { } l ? Fmt.Time(l) : "—");
        _table.SetRows(Sorted.Select(t =>
        {
            var r = _results.GetValueOrDefault(t.Id);
            var del = new Button { Content = Ui.Icon(MaterialIconKind.TrashCanOutline, 15, Ui.Secondary), Background = Brushes.Transparent, Padding = new Thickness(4) };
            ToolTip.SetTip(del, "Убрать из списка");
            del.Click += (_, _) => Remove(t);
            Control left, until, issuer;
            if (r == null) { left = Table.Cell(_running ? "…" : "не проверен", Ui.Secondary); until = Table.Cell(""); issuer = Table.Cell(""); }
            else if (r.Error != null) { left = Table.Cell("ошибка", Ui.Red); until = Table.Cell(""); issuer = Table.Cell(r.Error, Ui.Red, size: 12); }
            else
            {
                left = Table.Cell(r.DaysLeft is { } d ? DaysText(d) : "?", Color(r), weight: FontWeight.SemiBold);
                until = Table.Cell(r.NotAfter is { } na ? Fmt.Date(na) : "", Ui.Secondary);
                issuer = r.Trusted ? Table.Cell(r.Issuer, Ui.Secondary) : Table.Cell2(r.Issuer, "⚠ " + r.TrustError, color: Ui.Red);
            }
            var dn = DomainExpiry.Registered(t.Host);
            var di = dn == null ? null : _domains.GetValueOrDefault(dn);
            var dom = Table.Cell(dn == null ? "—" : di == null ? "…" : di.DaysLeft is { } dl ? DaysText(dl) : "неизвестно", Color(di?.DaysLeft));
            if (dn != null) ToolTip.SetTip(dom, $"{dn}: " + (di?.Until is { } du ? "оплачен до " + Fmt.Date(du) : di?.Error ?? "ещё не проверен"));
            return new Table.Row(Ui.Text("●", 12, Color(r)), Table.Cell(t.Label, mono: true), left, until, dom, issuer,
                Table.Cell(r?.Tls ?? "", Ui.Secondary), del)
            { Tall = true };
        }));
    }

    public override RichReport? Rich()
    {
        if (_targets.Count == 0) return null;
        var r = new RichReport($"Сайтов: {_targets.Count}");
        var soon = _results.Values.Count(c => (c.DaysLeft ?? 999) <= 30);
        var bad = _results.Values.Count(c => c.Error != null || !c.Trusted);
        r.Metrics(new RMetric("Проверено", $"{_results.Count} из {_targets.Count}"), new RMetric("Истекают за 30 дней", $"{soon}", soon > 0 ? RTone.Warn : RTone.Good),
            new RMetric("С ошибками", $"{bad}", bad > 0 ? RTone.Bad : RTone.Good), new RMetric("Домены за 30 дней", $"{DomainsSoon()}", DomainsSoon() > 0 ? RTone.Warn : RTone.Good));
        r.Table(["Сайт", ">Осталось", "Действует до", "Кем выдан", "TLS", "Доверие", "Домен до"], Sorted.Select(t =>
        {
            var di = DomainExpiry.Registered(t.Host) is { } dn ? _domains.GetValueOrDefault(dn) : null;
            var dom = di?.Until is { } du ? R.C(Fmt.Date(du), di.DaysLeft < 8 ? RTone.Bad : di.DaysLeft < 31 ? RTone.Warn : RTone.Plain) : R.C(di?.Error ?? "", RTone.Muted);
            var c = _results.GetValueOrDefault(t.Id);
            if (c == null) return new[] { R.C(t.Label), R.C("не проверен", RTone.Muted), R.C(""), R.C(""), R.C(""), R.C(""), dom };
            if (c.Error != null) return new[] { R.C(t.Label), R.C("ошибка", RTone.Bad), R.C(c.Error), R.C(""), R.C(""), R.C(""), dom };
            var d = c.DaysLeft;
            var tone = d is not { } dd ? RTone.Muted : dd < 8 ? RTone.Bad : dd < 31 ? RTone.Warn : RTone.Good;
            return new[]
            {
                R.C(t.Label, mono: true), R.C(d is { } x ? DaysText(x) : "?", tone), R.C(c.NotAfter is { } na ? Fmt.Date(na) : "?"),
                R.C(c.Issuer), R.C(c.Tls), R.C(c.Trusted ? "да" : $"нет: {c.TrustError}", c.Trusted ? RTone.Good : RTone.Bad), dom,
            };
        }));
        return r;
    }
}
