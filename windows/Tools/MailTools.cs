using System.Diagnostics;
using System.Text;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Material.Icons;
using SysAdminTool.Core;

namespace SysAdminTool.Tools;

/// <summary>DNS-запросы проверок почты и спам-списков через встроенный клиент (UDP/TCP 53), с одним повтором.</summary>
public sealed class SimpleDns(string server)
{
    public readonly string Server = server;

    public static SimpleDns System() =>
        new(DnsClient.SystemServers().FirstOrDefault(s => IPv4.Parse(s) != null) ?? DnsClient.SystemServers().FirstOrDefault() ?? "8.8.8.8");

    DnsClient.Response Q(string name, string type)
    {
        try { return DnsClient.Query(name, type, Server, 3000); }
        catch { return DnsClient.Query(name, type, Server, 3000); }
    }

    public List<string> Records(string name, string type)
    {
        try { return Q(name, type).Records.Where(r => r.Type == type).Select(r => r.Data).ToList(); }
        catch { return []; }
    }

    public string Status(string name) { try { return Q(name, "SOA").Status; } catch { return ""; } }

    /// <summary>TXT из нескольких строк в кавычках склеивается в одну запись.</summary>
    public List<string> Txt(string name) => Records(name, "TXT").Select(DnsClient.JoinTxt).ToList();
    public List<string> A(string name) => Records(name, "A");
    public List<string> Aaaa(string name) => Records(name, "AAAA");
    public string? Ptr(string ip) => Records(ip, "PTR").FirstOrDefault()?.TrimEnd('.');

    public List<(int Pref, string Host)> Mx(string name) =>
        Records(name, "MX").Select(l => l.Split(' ')).Where(p => p.Length == 2 && int.TryParse(p[0], out _))
            .Select(p => (int.Parse(p[0]), p[1].TrimEnd('.'))).OrderBy(x => x.Item1).ToList();
}

// ---------------------------------------------------------------- Проверка почты домена

public sealed class MailTool : ToolView
{
    public enum Level { Ok, Info, Warn, Fail }
    public enum Section { Mx, Spf, Dkim, Dmarc, Extra }
    public sealed record Check(Section S, Level L, string Title, string Detail = "");

    static readonly (Section S, string Title, string Hint)[] Sections =
    [
        (Section.Mx, "MX", "серверы"), (Section.Spf, "SPF", "отправители"), (Section.Dkim, "DKIM", "подпись"),
        (Section.Dmarc, "DMARC", "политика"), (Section.Extra, "Дополнительно", "MTA-STS, TLS-RPT, BIMI"),
    ];

    static readonly string[] DkimSelectors =
    [
        "default", "google", "selector1", "selector2", "k1", "k2", "k3", "s1", "s2", "dkim", "mail",
        "smtp", "mx", "sig1", "key1", "dk", "zoho", "yandex", "mailru", "protonmail", "fm1", "fm2",
        "mandrill", "sendgrid", "smtpapi", "everlytickey1", "mxvault", "pm", "cm", "20230601", "20221208",
    ];

    readonly TextBox _domain = Ui.Field("Домен или адрес почты", "gmail.com");
    readonly TextBox _selector = Ui.Field("Селектор DKIM", "", 230);
    readonly Ui.RunButton _run;
    readonly TextBlock _status = Ui.Caption("");
    readonly Grid _summary;
    readonly StatCard[] _cards;
    readonly StackPanel _list = Ui.V(10);
    readonly List<Check> _checks = new();
    CancellationTokenSource? _cts;
    string _host = "";

    public MailTool()
    {
        _run = new Ui.RunButton("Проверить", "Стоп", Start, () => { _cts?.Cancel(); _status.Text = "Остановлено"; });
        _domain.OnEnter(Start);
        _selector.OnEnter(Start);
        _cards = Sections.Select(s => new StatCard(s.Title, "—")).ToArray();
        _summary = Ui.Columns(8, _cards);
        Content = Ui.Scroll(Ui.V(12,
            Ui.Row(8, _domain, _selector, _run),
            _status, _summary, _list,
            Ui.Caption("Проверяются только публичные DNS-записи домена: письма не отправляются.")));
    }

    static IBrush Color(Level l) => l switch { Level.Ok => Ui.Green, Level.Info => Ui.Accent, Level.Warn => Ui.Orange, _ => Ui.Red };
    static MaterialIconKind Icon(Level l) => l switch
    {
        Level.Ok => MaterialIconKind.CheckCircle, Level.Info => MaterialIconKind.Information,
        Level.Warn => MaterialIconKind.Alert, _ => MaterialIconKind.CloseCircle,
    };
    static string Word(Level l) => l switch { Level.Ok or Level.Info => "в порядке", Level.Warn => "есть замечания", _ => "проблема" };

    async void Start()
    {
        var d = (_domain.Text ?? "").Trim().ToLowerInvariant();
        d = d[(d.LastIndexOf('@') + 1)..];
        var host = Validator.Host(d);
        if (host == null || !host.Contains('.') || IPv4.Parse(host) != null || host.Contains(':'))
        {
            _status.Text = "Введите домен, например example.com";
            return;
        }
        var sel = (_selector.Text ?? "").Trim().ToLowerInvariant();
        if (sel.Length > 0 && !sel.All(c => char.IsLetterOrDigit(c) || "-_.".Contains(c))) { _status.Text = "Некорректный селектор DKIM"; return; }
        _cts?.Cancel();
        var cts = _cts = new CancellationTokenSource();
        _checks.Clear();
        _host = host;
        Render();
        _run.SetRunning(true);
        _status.Text = $"Проверяю {host}…";
        var dns = SimpleDns.System();
        var sw = Stopwatch.StartNew();
        var parts = await Task.WhenAll(
            Task.Run(() => Mx(dns, host)),
            Task.Run(() => Spf(dns, host)),
            Task.Run(() => Dkim(dns, host, sel.Length > 0 ? sel : null)),
            Task.Run(() => Dmarc(dns, host)),
            Task.Run(() => Extras(dns, host)));
        var nx = await Task.Run(() => dns.Status(host)) == "NXDOMAIN";
        if (_cts != cts) return;
        foreach (var p in parts) _checks.AddRange(p);
        _status.Text = nx ? $"Домен {host} не найден в DNS (NXDOMAIN)" : $"{host}: проверено за {sw.Elapsed.TotalSeconds.F(1)} с через {dns.Server}";
        _cts = null;
        _run.SetRunning(false);
        Render();
    }

    Level? LevelOf(Section s) => _checks.Where(c => c.S == s).Select(c => (Level?)c.L).Max();

    void Render()
    {
        for (var i = 0; i < Sections.Length; i++)
        {
            var l = LevelOf(Sections[i].S);
            _cards[i].Set(l is { } x ? Word(x) : "—", l is { } y ? Color(y) : null);
        }
        _list.Children.Clear();
        foreach (var (s, title, hint) in Sections)
        {
            var items = _checks.Where(c => c.S == s).ToList();
            if (items.Count == 0) continue;
            var rows = new List<Control>();
            foreach (var c in items)
            {
                var g = new Grid { ColumnDefinitions = new("26,*"), Margin = new Thickness(0, 4) };
                g.Children.Add(Ui.Icon(Icon(c.L), 18, Color(c.L)).Also(x => x.VerticalAlignment = VerticalAlignment.Top));
                var t = Ui.V(2, Ui.Text(c.Title, 13, wrap: true));
                if (c.Detail.Length > 0)
                    t.Children.Add(new SelectableTextBlock { Text = c.Detail, FontFamily = Ui.Mono, FontSize = 12, Foreground = Ui.Secondary, TextWrapping = TextWrapping.Wrap });
                Grid.SetColumn(t, 1);
                g.Children.Add(t);
                rows.Add(g);
            }
            _list.Children.Add(Ui.Card($"{title} — {hint}", rows.ToArray()));
        }
    }

    // ---------- MX

    static List<Check> Mx(SimpleDns dns, string domain)
    {
        var mx = dns.Mx(domain);
        if (mx.Count == 1 && mx[0].Host.Length == 0)
            return [new(Section.Mx, Level.Info, "Null MX: домен явно не принимает почту (RFC 7505)")];
        if (mx.Count == 0)
        {
            var a = dns.A(domain);
            return a.Count == 0
                ? [new(Section.Mx, Level.Fail, "Нет MX-записей: почта на этот домен не доставляется")]
                : [new(Section.Mx, Level.Warn, "Нет MX-записей", $"Почту будут доставлять на A-запись домена ({string.Join(", ", a)}). Лучше явно указать MX.")];
        }
        var o = new List<Check> { new(Section.Mx, Level.Ok, $"Почтовых серверов: {mx.Count}", string.Join("\n", mx.Select(m => $"{m.Pref} {m.Host}"))) };
        var hosts = mx.Take(6).ToList();
        o.AddRange(hosts.AsParallel().AsOrdered().Select(h => MxHost(dns, h.Host)));
        if (mx.Count > hosts.Count) o.Add(new(Section.Mx, Level.Info, $"Проверены первые {hosts.Count} из {mx.Count} серверов"));
        return o;
    }

    static Check MxHost(SimpleDns dns, string host)
    {
        if (IPv4.Parse(host) != null || host.Contains(':'))
            return new(Section.Mx, Level.Fail, $"{host}: в MX указан IP-адрес", "По RFC 5321 в MX должно быть имя хоста, а не адрес.");
        var a = dns.A(host);
        var aaaa = dns.Aaaa(host);
        var ip = a.FirstOrDefault();
        if (ip == null)
            return aaaa.Count == 0 ? new(Section.Mx, Level.Fail, $"{host} не разрешается в IP-адрес")
                : new(Section.Mx, Level.Ok, host, "IPv6: " + string.Join(", ", aaaa));
        var addrs = string.Join(", ", a.Concat(aaaa));
        var ptr = dns.Ptr(ip);
        if (ptr == null)
            return new(Section.Mx, Level.Warn, $"{host}: у {ip} нет PTR-записи", $"Адреса: {addrs}\nБез обратной записи часть серверов отклоняет почту от этого узла.");
        var forward = dns.A(ptr);
        return forward.Contains(ip)
            ? new(Section.Mx, Level.Ok, host, $"Адреса: {addrs}\nPTR {ip} → {ptr} ✓")
            : new(Section.Mx, Level.Info, $"{host}: PTR не совпадает с прямой записью",
                $"Адреса: {addrs}\nPTR {ip} → {ptr}, но {ptr} → {(forward.Count > 0 ? string.Join(", ", forward) : "нет адреса")}");
    }

    // ---------- SPF

    static List<string> SpfRecords(SimpleDns dns, string domain) =>
        dns.Txt(domain).Where(t => t.ToLowerInvariant() == "v=spf1" || t.ToLowerInvariant().StartsWith("v=spf1 ")).ToList();

    static List<Check> Spf(SimpleDns dns, string domain)
    {
        var recs = SpfRecords(dns, domain);
        if (recs.Count == 0)
            return [new(Section.Spf, Level.Fail, "SPF не настроен", "Любой сервер может отправлять письма от имени домена. Пример: v=spf1 mx -all")];
        if (recs.Count > 1)
            return [new(Section.Spf, Level.Fail, $"Несколько SPF-записей ({recs.Count})", "По RFC 7208 это ошибка: получатели считают SPF недействительным.\n" + string.Join("\n", recs))];
        var rec = recs[0];
        var o = new List<Check> { new(Section.Spf, Level.Ok, "Запись SPF найдена", rec) };
        var terms = rec.Split(' ', StringSplitOptions.RemoveEmptyEntries).Skip(1).Select(t => t.ToLowerInvariant()).ToList();
        var all = terms.FirstOrDefault(t => t is "all" or "+all" or "-all" or "~all" or "?all");
        switch (all)
        {
            case "-all": o.Add(new(Section.Spf, Level.Ok, "Строгая политика -all: остальные серверы отклоняются")); break;
            case "~all": o.Add(new(Section.Spf, Level.Ok, "Мягкая политика ~all: письма с других серверов помечаются (softfail)")); break;
            case "?all": o.Add(new(Section.Spf, Level.Warn, "?all — нейтральная политика", "SPF фактически не защищает: используйте ~all или -all.")); break;
            case "all" or "+all": o.Add(new(Section.Spf, Level.Fail, "+all разрешает отправку с любого сервера", "Замените на ~all или -all.")); break;
            default:
                if (!terms.Any(t => t.StartsWith("redirect=")))
                    o.Add(new(Section.Spf, Level.Warn, "Нет завершающего механизма all", "Без него политика для остальных серверов нейтральная. Добавьте ~all или -all."));
                break;
        }
        if (terms.Any(t => t.TrimStart('+', '-', '~', '?').StartsWith("ptr")))
            o.Add(new(Section.Spf, Level.Warn, "Механизм ptr устарел", "RFC 7208 не рекомендует ptr: он медленный и ненадёжный."));
        var problems = new List<string>();
        var lookups = CountLookups(dns, domain, rec, 0, [], problems);
        o.Add(lookups > 10
            ? new(Section.Spf, Level.Fail, $"DNS-запросов: {lookups} из 10 допустимых", "При превышении лимита SPF считается недействительным (permerror). Сократите число include.")
            : new(Section.Spf, lookups >= 9 ? Level.Warn : Level.Ok, $"DNS-запросов при проверке: {lookups} из 10",
                lookups >= 9 ? "Лимит почти исчерпан: новый include может сломать SPF." : ""));
        o.AddRange(problems.Select(p => new Check(Section.Spf, Level.Warn, p)));
        return o;
    }

    /// <summary>Механизмы, требующие DNS-запроса (RFC 7208, §4.6.4), с учётом вложенных include.</summary>
    static int CountLookups(SimpleDns dns, string domain, string record, int depth, HashSet<string> visited, List<string> problems)
    {
        if (depth >= 10 || !visited.Add(domain.ToLowerInvariant())) return 0;
        var count = 0;
        foreach (var raw in record.Split(' ', StringSplitOptions.RemoveEmptyEntries).Skip(1))
        {
            var t = raw.ToLowerInvariant().TrimStart('+', '-', '~', '?');
            string? nested = null;
            if (t.StartsWith("include:")) { count++; nested = t["include:".Length..]; }
            else if (t.StartsWith("redirect=")) { count++; nested = t["redirect=".Length..]; }
            else if (t is "a" or "mx" or "ptr" || t.StartsWith("a:") || t.StartsWith("a/") || t.StartsWith("mx:") || t.StartsWith("mx/")
                     || t.StartsWith("ptr:") || t.StartsWith("exists:")) count++;
            if (nested == null || nested.Contains('%') || count > 20) continue;
            var sub = SpfRecords(dns, nested).FirstOrDefault();
            if (sub != null) count += CountLookups(dns, nested, sub, depth + 1, visited, problems);
            else problems.Add($"{t}: у {nested} нет SPF-записи");
        }
        return count;
    }

    static Dictionary<string, string> Tags(string rec)
    {
        var d = new Dictionary<string, string>();
        foreach (var part in rec.Split(';'))
        {
            var kv = part.Split('=', 2).Select(x => x.Trim()).ToArray();
            if (kv.Length == 2) d[kv[0].ToLowerInvariant()] = kv[1];
            else if (kv.Length == 1 && kv[0].ToLowerInvariant() == "p") d["p"] = "";
        }
        return d;
    }

    // ---------- DMARC

    static List<Check> Dmarc(SimpleDns dns, string domain)
    {
        var recs = dns.Txt("_dmarc." + domain).Where(t => t.ToLowerInvariant().StartsWith("v=dmarc1")).ToList();
        if (recs.Count == 0)
            return [new(Section.Dmarc, Level.Fail, "DMARC не настроен",
                $"Получатели не знают, что делать с поддельными письмами. Начните с: v=DMARC1; p=none; rua=mailto:dmarc@{domain}")];
        if (recs.Count > 1)
            return [new(Section.Dmarc, Level.Fail, "Несколько DMARC-записей", "Получатели проигнорируют DMARC.\n" + string.Join("\n", recs))];
        var t = Tags(recs[0]);
        var o = new List<Check> { new(Section.Dmarc, Level.Ok, "Запись DMARC найдена", recs[0]) };
        o.Add(t.GetValueOrDefault("p")?.ToLowerInvariant() switch
        {
            "reject" => new(Section.Dmarc, Level.Ok, "p=reject: поддельные письма отклоняются"),
            "quarantine" => new(Section.Dmarc, Level.Ok, "p=quarantine: поддельные письма попадают в спам"),
            "none" => new(Section.Dmarc, Level.Warn, "p=none: только мониторинг",
                "Поддельные письма доставляются как обычно. После анализа отчётов переходите на quarantine или reject."),
            _ => new(Section.Dmarc, Level.Fail, "Нет корректного тега p", "Тег p обязателен: none, quarantine или reject."),
        });
        if (int.TryParse(t.GetValueOrDefault("pct"), out var pct) && pct < 100)
            o.Add(new(Section.Dmarc, Level.Warn, $"pct={pct}: политика применяется только к {pct}% писем"));
        if (t.TryGetValue("sp", out var sp))
            o.Add(new(Section.Dmarc, sp.ToLowerInvariant() == "none" ? Level.Warn : Level.Info, $"Для поддоменов: sp={sp}"));
        o.Add(t.TryGetValue("rua", out var rua)
            ? new(Section.Dmarc, Level.Ok, "Сводные отчёты приходят", rua)
            : new(Section.Dmarc, Level.Info, "Нет rua: сводные отчёты не собираются", "Без отчётов не видно, кто отправляет почту от имени домена."));
        return o;
    }

    // ---------- DKIM

    static List<Check> Dkim(SimpleDns dns, string domain, string? extra)
    {
        var selectors = extra == null ? DkimSelectors.ToList() : new[] { extra }.Concat(DkimSelectors.Where(s => s != extra)).ToList();
        var found = selectors.AsParallel().AsOrdered().WithDegreeOfParallelism(12)
            .Select(s => (s, rec: dns.Txt($"{s}._domainkey.{domain}").FirstOrDefault(r => r.Contains("p="))))
            .Where(x => x.rec != null).ToList();
        if (found.Count == 0)
            return
            [
                extra != null
                    ? new(Section.Dkim, Level.Fail, $"DKIM не найден для селектора «{extra}»",
                        $"Нет записи {extra}._domainkey.{domain}, а среди {selectors.Count - 1} распространённых селекторов тоже ничего нет.")
                    : new(Section.Dkim, Level.Warn, $"DKIM не найден среди {selectors.Count} распространённых селекторов",
                        "Селектор может быть другим: он указан в заголовке DKIM-Signature письма (параметр s=). Введите его в поле «Селектор DKIM»."),
            ];
        var o = found.Select(f =>
        {
            var (l, text) = DescribeKey(f.rec!);
            return new Check(Section.Dkim, l, $"Селектор «{f.s}»: {text}", f.rec!.Length > 140 ? f.rec[..140] + "…" : f.rec);
        }).ToList();
        // Пустой ключ у многих селекторов сразу — это запись *._domainkey: домен явно отказался от DKIM.
        var revoked = o.Count(c => c.L == Level.Info);
        if (revoked > 3)
        {
            o.RemoveAll(c => c.L == Level.Info);
            o.Add(new(Section.Dkim, Level.Info, $"Пустые ключи у {revoked} селекторов", "Похоже на запись *._domainkey с p=: домен явно отключил DKIM-подписи."));
        }
        if (o.All(c => c.L == Level.Info))
            o.Insert(0, new(Section.Dkim, Level.Warn, "Найдены только отозванные ключи",
                "Действующий селектор может быть другим: он указан в заголовке DKIM-Signature письма (параметр s=)."));
        return o;
    }

    static (Level, string) DescribeKey(string rec)
    {
        var t = Tags(rec).ToDictionary(k => k.Key, k => k.Value.Replace(" ", ""));
        var p = t.GetValueOrDefault("p", "");
        if (p.Length == 0) return (Level.Info, "ключ отозван (пустой p=) — обычно это старый ключ после ротации");
        if (t.GetValueOrDefault("k")?.ToLowerInvariant() == "ed25519") return (Level.Ok, "ключ Ed25519");
        int bytes;
        try { bytes = Convert.FromBase64String(p).Length; } catch { bytes = p.Length * 3 / 4; }
        // Размер SubjectPublicKeyInfo: ~162 байта для RSA-1024, ~294 для 2048, ~550 для 4096.
        var bits = bytes < 140 ? 512 : bytes < 200 ? 1024 : bytes < 420 ? 2048 : 4096;
        return bits <= 1024 ? (Level.Warn, $"ключ RSA {bits} бит — рекомендуется 2048") : (Level.Ok, $"ключ RSA {bits} бит");
    }

    // ---------- Дополнительно

    static List<Check> Extras(SimpleDns dns, string domain)
    {
        var o = new List<Check>();
        var sts = dns.Txt("_mta-sts." + domain).FirstOrDefault(t => t.ToLowerInvariant().StartsWith("v=stsv1"));
        o.Add(sts != null ? new(Section.Extra, Level.Ok, "MTA-STS включён", sts)
            : new(Section.Extra, Level.Info, "MTA-STS не настроен", "Защищает входящую почту от перехвата через отключение TLS."));
        var rpt = dns.Txt("_smtp._tls." + domain).FirstOrDefault(t => t.ToLowerInvariant().StartsWith("v=tlsrptv1"));
        o.Add(rpt != null ? new(Section.Extra, Level.Ok, "TLS-RPT: отчёты о проблемах TLS включены", rpt)
            : new(Section.Extra, Level.Info, "TLS-RPT не настроен"));
        var bimi = dns.Txt("default._bimi." + domain).FirstOrDefault(t => t.ToLowerInvariant().StartsWith("v=bimi1"));
        if (bimi != null) o.Add(new(Section.Extra, Level.Ok, "BIMI: логотип в почтовых клиентах", bimi));
        return o;
    }

    public override RichReport? Rich()
    {
        if (_checks.Count == 0) return null;
        var r = new RichReport($"Домен {_host}");
        static RTone T(Level l) => l switch { Level.Ok => RTone.Good, Level.Info => RTone.Accent, Level.Warn => RTone.Warn, _ => RTone.Bad };
        int fails = _checks.Count(c => c.L == Level.Fail), warns = _checks.Count(c => c.L == Level.Warn);
        r.Metrics(new RMetric("Проверок", $"{_checks.Count}"), new RMetric("В порядке", $"{_checks.Count(c => c.L == Level.Ok)}", RTone.Good),
            new RMetric("Предупреждений", $"{warns}", warns > 0 ? RTone.Warn : RTone.Muted), new RMetric("Ошибок", $"{fails}", fails > 0 ? RTone.Bad : RTone.Muted));
        r.Text(_status.Text);
        foreach (var (s, title, hint) in Sections)
        {
            var items = _checks.Where(c => c.S == s).ToList();
            if (items.Count == 0) continue;
            r.Heading(title, hint);
            r.Notes(items.Select(c => (T(c.L), c.Title + (c.Detail.Length > 0 ? "\n" + c.Detail.Trim() : ""))));
        }
        return r;
    }
}

// ---------------------------------------------------------------- Спам-списки (DNSBL)

public sealed class DnsblTool : ToolView
{
    public sealed record Zone(string Name, string Z);

    /// <summary>Те же списки, что в macOS-версии; проверены на тестовой записи 127.0.0.2.</summary>
    static readonly Zone[] IpLists =
    [
        new("Spamhaus ZEN", "zen.spamhaus.org"), new("SpamCop", "bl.spamcop.net"),
        new("Barracuda", "b.barracudacentral.org"), new("UCEPROTECT L1", "dnsbl-1.uceprotect.net"),
        new("PSBL", "psbl.surriel.com"), new("Mailspike", "bl.mailspike.net"),
        new("SpamRATS", "all.spamrats.com"), new("Blocklist.de", "bl.blocklist.de"),
        new("DroneBL", "dnsbl.dronebl.org"), new("GBUdb", "truncate.gbudb.net"),
        new("JustSpam", "dnsbl.justspam.org"), new("s5h.net", "all.s5h.net"),
        new("0spam", "bl.0spam.org"), new("SPFBL", "dnsbl.spfbl.net"), new("NordSpam", "bl.nordspam.com"),
    ];

    static readonly Zone[] DomainLists =
    [
        new("Spamhaus DBL", "dbl.spamhaus.org"), new("SURBL", "multi.surbl.org"), new("NordSpam DBL", "dbl.nordspam.com"),
    ];

    /// <summary>Порядок важен: по нему сортируются строки (худшее сверху).</summary>
    public enum State { Clean, Info, Refused, Error, Listed }

    sealed record Result(Zone List, State St, string Detail, string Reason = "");
    sealed class Target(string value, string origin)
    {
        public readonly string Value = value, Origin = origin;
        public List<Result> Results = [];
        public int Listed => Results.Count(r => r.St == State.Listed);
    }

    readonly TextBox _input = Ui.Field("Домен, адрес почты или IPv4", "gmail.com");
    readonly Ui.RunButton _run;
    readonly ProgressBar _progress = new() { Minimum = 0, Maximum = 1, Height = 6 };
    readonly TextBlock _status = Ui.Caption("");
    readonly StatCard _addrs = new("Адресов"), _listedCard = new("В списках"), _refusedCard = new("Отказ сервиса");
    readonly StackPanel _out = Ui.V(10);
    readonly List<Target> _targets = new();
    CancellationTokenSource? _cts;
    int _done, _total;
    string _query = "";

    public DnsblTool()
    {
        _run = new Ui.RunButton("Проверить", "Стоп", Start, () => _cts?.Cancel());
        _input.OnEnter(Start);
        Content = Ui.Scroll(Ui.V(12,
            Ui.Row(8, _input, _run),
            _progress, _status,
            Ui.Columns(8, _addrs, _listedCard, _refusedCard),
            _out,
            Ui.Caption("Для домена проверяются сам домен (доменные списки), его A-записи и адреса почтовых серверов из MX. " +
                       "Некоторые списки (Spamhaus, SURBL) не отвечают публичным DNS-серверам вроде 8.8.8.8 — тогда в строке будет «отказ».")));
        Render();
    }

    static (State, string) Interpret(string zone, List<string> codes)
    {
        if (codes.Count == 0) return (State.Clean, "не найден");
        if (codes.Any(c => c.StartsWith("127.255.255.")) || (zone == "dbl.spamhaus.org" && codes.Contains("127.0.1.255")))
            return (State.Refused, "сервис отклонил запрос: он не отвечает публичным DNS-серверам или превышен лимит");
        if (zone == "multi.surbl.org" && codes.Count == 1 && codes[0] == "127.0.0.1") return (State.Refused, "сервис отклонил запрос с этого DNS-сервера");
        if (zone == "zen.spamhaus.org")
        {
            var parts = codes.Select(c => c switch
            {
                "127.0.0.2" => ("SBL — источник спама", State.Listed),
                "127.0.0.3" => ("CSS — рассылка спама", State.Listed),
                "127.0.0.4" or "127.0.0.5" or "127.0.0.6" or "127.0.0.7" => ("XBL — заражённый узел или прокси", State.Listed),
                "127.0.0.9" => ("DROP — сеть злоумышленников", State.Listed),
                "127.0.0.10" or "127.0.0.11" => ("PBL — адрес из диапазона, откуда почту отправлять не должны (обычно домашний или динамический)", State.Info),
                _ => ((string, State)?)null,
            }).Where(x => x != null).Select(x => x!.Value).ToList();
            if (parts.Count > 0) return (parts.Max(p => p.Item2), string.Join("; ", parts.Select(p => p.Item1).Distinct().Order()));
        }
        if (!codes.All(c => c.StartsWith("127."))) return (State.Error, "непонятный ответ: " + string.Join(", ", codes));
        return (State.Listed, $"в списке ({string.Join(", ", codes)})");
    }

    static string Reversed(string ip) => string.Join('.', ip.Split('.').Reverse());

    async void Start()
    {
        var q = Validator.Host((_input.Text ?? "").Trim()) ?? (_input.Text ?? "").Trim();
        q = q[(q.LastIndexOf('@') + 1)..].ToLowerInvariant().Trim('.');
        if (q.Length == 0 || q.Contains(' ')) { _status.Text = "Введите домен или IPv4-адрес"; return; }
        if (q.Contains(':')) { _status.Text = "IPv6 почти не поддерживается спам-списками: проверьте IPv4-адрес сервера"; return; }
        _cts?.Cancel();
        var cts = _cts = new CancellationTokenSource();
        var dns = SimpleDns.System();
        _targets.Clear(); _done = 0; _total = 0; _query = q;
        Render();
        _run.SetRunning(true);
        _status.Text = "Определяю адреса…";
        var sw = Stopwatch.StartNew();
        var list = await Task.Run(() =>
        {
            var o = new List<(string, string)>();
            if (IPv4.Parse(q) != null) { o.Add((q, "адрес")); return o; }
            o.Add((q, "домен"));
            var seen = new HashSet<string>();
            foreach (var a in dns.A(q).Take(2)) if (seen.Add(a)) o.Add((a, $"A-запись {q}"));
            var mx = dns.Mx(q).Where(m => m.Host.Length > 0).ToList();
            foreach (var m in mx.Take(4))
            foreach (var a in dns.A(m.Host).Take(1))
                if (seen.Add(a)) o.Add((a, $"MX {m.Host}"));
            if (o.Count == 1 && mx.Count == 0 && dns.Status(q) == "NXDOMAIN") return null;
            return o;
        });
        if (_cts != cts) return;
        if (list == null) { _status.Text = $"Домен {q} не найден в DNS"; Finish(cts); return; }
        foreach (var (v, origin) in list)
        {
            var t = new Target(v, origin);
            t.Results = (IPv4.Parse(v) != null ? IpLists : DomainLists).Select(z => new Result(z, State.Info, "…")).ToList();
            _targets.Add(t);
        }
        _total = _targets.Sum(t => t.Results.Count);
        _status.Text = $"Проверяю {_targets.Count} адресов по спискам…";
        Render();
        using var sem = new SemaphoreSlim(16);
        foreach (var t in _targets.ToList())
        {
            var results = await Task.WhenAll(t.Results.Select(r => Task.Run(async () =>
            {
                await sem.WaitAsync();
                try
                {
                    if (cts.IsCancellationRequested) return r;
                    var name = (IPv4.Parse(t.Value) != null ? Reversed(t.Value) : t.Value) + "." + r.List.Z;
                    var (st, detail) = Interpret(r.List.Z, dns.A(name));
                    var reason = st == State.Listed ? dns.Txt(name).FirstOrDefault() ?? "" : "";
                    Ui.Post(() => { if (_cts == cts) { _done++; _progress.Value = _total == 0 ? 0 : (double)_done / _total; } });
                    return new Result(r.List, st, detail, reason);
                }
                finally { sem.Release(); }
            })));
            if (_cts != cts) return;
            t.Results = results.OrderByDescending(r => r.St).ThenBy(r => r.List.Name).ToList();
            Render();
        }
        _status.Text = cts.IsCancellationRequested ? "Остановлено" : $"{q}: проверено за {sw.Elapsed.TotalSeconds.F(1)} с через {dns.Server}";
        Finish(cts);
    }

    void Finish(CancellationTokenSource cts)
    {
        if (_cts != cts) return;
        _cts = null;
        _run.SetRunning(false);
        Render();
    }

    static IBrush Color(State s) => s switch
    {
        State.Listed => Ui.Red, State.Clean => Ui.Green, State.Info => Ui.Accent, State.Refused => Ui.Orange, _ => Ui.Orange,
    };

    static string Mark(State s) => s switch
    {
        State.Listed => "в списке", State.Clean => "чисто", State.Info => "инфо", State.Refused => "отказ", _ => "ошибка",
    };

    void Render()
    {
        _progress.Value = _total == 0 ? 0 : (double)_done / _total;
        var listed = _targets.Sum(t => t.Listed);
        var refused = _targets.Sum(t => t.Results.Count(r => r.St == State.Refused));
        _addrs.Set(_targets.Count.ToString());
        _listedCard.Set(listed.ToString(), _cts == null && _targets.Count > 0 ? (listed > 0 ? Ui.Red : Ui.Green) : null);
        _refusedCard.Set(refused.ToString(), refused > 0 ? Ui.Orange : null);
        _out.Children.Clear();
        foreach (var t in _targets)
        {
            var table = new Table(["", "Список", "Зона", "Результат"], ["16", "150", "200", "*"]);
            table.SetRows(t.Results.Select(r => new Table.Row(
                Ui.Text("●", 12, r.Detail == "…" ? Ui.Secondary : Color(r.St)),
                Table.Cell(r.List.Name),
                Table.Cell(r.List.Z, Ui.Secondary, mono: true, size: 12),
                r.Reason.Length > 0 ? Table.Cell2($"{Mark(r.St)}: {r.Detail}", r.Reason, color: Color(r.St))
                    : Table.Cell(r.Detail == "…" ? "…" : $"{Mark(r.St)}: {r.Detail}", r.Detail == "…" ? Ui.Secondary : Color(r.St)))));
            var head = Ui.Row(8, Ui.V(1, Ui.Text(t.Value, 15, null, FontWeight.SemiBold, mono: true), Ui.Caption(t.Origin)),
                Ui.Text(t.Results.Any(r => r.Detail == "…") ? "проверка…" : t.Listed > 0 ? $"в {Fmt.Plural(t.Listed, "списке", "списках", "списках")}" : "чисто", 14,
                    t.Results.Any(r => r.Detail == "…") ? Ui.Secondary : t.Listed > 0 ? Ui.Red : Ui.Green, FontWeight.SemiBold));
            _out.Children.Add(Ui.CardOf(Ui.V(8, head, table)));
        }
    }

    public override RichReport? Rich()
    {
        if (_targets.Count == 0) return null;
        var r = new RichReport($"Проверка: {_query}");
        var listed = _targets.Sum(t => t.Listed);
        r.Metrics(new RMetric("Адресов проверено", $"{_targets.Count}"), new RMetric("Попаданий в списки", $"{listed}", listed > 0 ? RTone.Bad : RTone.Good));
        if (!string.IsNullOrWhiteSpace(_status.Text)) r.Note(listed > 0 ? RTone.Bad : RTone.Good, _status.Text);
        foreach (var t in _targets)
        {
            r.Heading($"{t.Value} — {t.Origin}", t.Listed > 0 ? $"В списках: {t.Listed}" : "Ни в одном списке");
            r.Table(["Список", "Зона", "Результат", "Подробности"], t.Results.Select(x =>
            {
                var (word, tone) = x.St switch
                {
                    State.Listed => ("в списке", RTone.Bad), State.Clean => ("чисто", RTone.Good), State.Info => ("инфо", RTone.Accent),
                    State.Refused => ("отказ", RTone.Warn), _ => ("ошибка", RTone.Warn),
                };
                return new[] { R.C(x.List.Name), R.C(x.List.Z, RTone.Muted, true), R.C(word, tone), R.C(x.Detail + (x.Reason.Length > 0 ? " — " + x.Reason : "")) };
            }));
        }
        return r;
    }
}
