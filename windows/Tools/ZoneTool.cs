using System.Diagnostics;
using System.Globalization;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Material.Icons;
using SysAdminTool.Core;
using Level = SysAdminTool.Tools.MailTool.Level;

namespace SysAdminTool.Tools;

// ---------------------------------------------------------------- Проверка DNS-зоны

/// <summary>Здоровье DNS-зоны: делегирование, ответы каждого сервера имён, SOA, AXFR, открытая рекурсия, DNSSEC и CAA.</summary>
public sealed class ZoneTool : ToolView
{
    public enum Section { Delegation, Servers, Soa, Security }
    public sealed record Check(Section S, Level L, string Title, string Detail = "");

    public sealed class Server(string ns, string ip)
    {
        public readonly string Ns = ns, Ip = ip;
        public bool Responded, Authoritative, OpenRecursion;
        public string Status = "";
        public uint? Serial;
        public long? Ms;
        public HashSet<string> NsSet = new();
        public int Axfr;
    }

    sealed record Soa(string Mname, string Rname, uint Serial, long Refresh, long Retry, long Expire, long Minimum)
    {
        public static Soa? Parse(string data)
        {
            var p = data.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            if (p.Length < 7 || !uint.TryParse(p[2], out var s) || !long.TryParse(p[3], out var a) || !long.TryParse(p[4], out var b) ||
                !long.TryParse(p[5], out var c) || !long.TryParse(p[6], out var d)) return null;
            return new(Dot(p[0]), Dot(p[1]), s, a, b, c, d);
        }

        /// <summary>hostmaster.example.com → hostmaster@example.com.</summary>
        public string Email => Rname.IndexOf('.') is var i and > 0 ? Rname[..i].Replace("\\", "") + "@" + Rname[(i + 1)..] : Rname;
    }

    static readonly (Section S, string Title, string Hint)[] Sections =
    [
        (Section.Delegation, "Делегирование", "NS у регистратора и в зоне"), (Section.Servers, "Серверы имён", "ответы каждого сервера"),
        (Section.Soa, "SOA", "серийный номер и таймеры"), (Section.Security, "Безопасность", "AXFR, рекурсия, DNSSEC, CAA"),
    ];

    readonly TextBox _domain = Ui.Field("Домен", "example.com");
    readonly Ui.RunButton _run;
    readonly TextBlock _status = Ui.Caption("");
    readonly StatCard[] _cards;
    readonly StackPanel _list = Ui.V(10);
    readonly List<Check> _checks = new();
    readonly List<Server> _servers = new();
    CancellationTokenSource? _cts;
    string _zone = "";

    public ZoneTool()
    {
        _run = new Ui.RunButton("Проверить", "Стоп", Start, Stop);
        _domain.OnEnter(() => { if (!_run.Running) Start(); });
        _cards = Sections.Select(s => new StatCard(s.Title, "—").Also(c => ToolTip.SetTip(c, s.Hint))).ToArray();
        Content = Ui.Scroll(Ui.V(12,
            Ui.Row(8, _domain, _run, Ui.CopyButton(() => Report() ?? "")),
            _status, Ui.Columns(8, _cards), _list,
            Ui.Caption("Запросы идут напрямую к серверам имён зоны. Передача зоны (AXFR) только запрашивается: если сервер её отдаёт, записи не сохраняются.")));
    }

    void Stop()
    {
        _cts?.Cancel();
        _cts = null;
        _run.SetRunning(false);
        _status.Text = "Остановлено";
    }

    static string Dot(string s) => s.Trim().TrimEnd('.').ToLowerInvariant();

    static IBrush Color(Level l) => l switch { Level.Ok => Ui.Green, Level.Info => Ui.Accent, Level.Warn => Ui.Orange, _ => Ui.Red };
    static MaterialIconKind Icon(Level l) => l switch
    {
        Level.Ok => MaterialIconKind.CheckCircle, Level.Info => MaterialIconKind.Information,
        Level.Warn => MaterialIconKind.Alert, _ => MaterialIconKind.CloseCircle,
    };
    static string Word(Level l) => l switch { Level.Ok or Level.Info => "в порядке", Level.Warn => "есть замечания", _ => "проблема" };

    /// <summary>10000 → «2 ч 46 мин»: две старшие ненулевые единицы.</summary>
    static string Dur(long s)
    {
        var parts = new[] { (s / 86400, "дн."), (s % 86400 / 3600, "ч"), (s % 3600 / 60, "мин"), (s % 60, "с") }
            .Where(x => x.Item1 > 0).Take(2).Select(x => $"{x.Item1} {x.Item2}").ToList();
        return parts.Count == 0 ? "0 с" : string.Join(' ', parts);
    }

    async void Start()
    {
        var d = (_domain.Text ?? "").Trim().ToLowerInvariant();
        d = d[(d.LastIndexOf('@') + 1)..];
        if ((d.StartsWith("http://") || d.StartsWith("https://")) && Uri.TryCreate(d, UriKind.Absolute, out var u)) d = u.Host;
        d = d.Trim('.');
        var host = Validator.Host(d);
        if (host == null || !host.Contains('.') || IPv4.Parse(host) != null || host.Contains(':'))
        {
            _status.Text = "Введите домен, например example.com";
            return;
        }
        _cts?.Cancel();
        var cts = _cts = new CancellationTokenSource();
        _checks.Clear();
        _servers.Clear();
        _zone = host;
        Render();
        _run.SetRunning(true);
        _status.Text = $"Проверяю зону {host}…";
        var sw = Stopwatch.StartNew();
        var (checks, servers) = await Task.Run(() => Run(host, t => Ui.Post(() => { if (_cts == cts) _status.Text = t; }), cts.Token));
        if (_cts != cts) return;
        _checks.AddRange(checks);
        _servers.AddRange(servers);
        _status.Text = $"{host}: проверено за {sw.Elapsed.TotalSeconds.F(1)} с";
        _cts = null;
        _run.SetRunning(false);
        Render();
    }

    static (List<Check>, List<Server>) Run(string zone, Action<string> progress, CancellationToken ct)
    {
        var o = new List<Check>();
        var dns = SimpleDns.System();
        var resolver = dns.Server;

        // 1. SOA и NS через обычный резолвер
        var soaR = DnsClient.Ask(zone, "SOA", resolver, timeoutMs: 3000);
        if (soaR?.Status == "NXDOMAIN") return ([new(Section.Delegation, Level.Fail, $"Домен {zone} не существует (NXDOMAIN)")], []);
        var nsR = DnsClient.Ask(zone, "NS", resolver, timeoutMs: 3000);
        var nsNames = (nsR?.Answers ?? []).Where(r => r.Type == "NS" && Dot(r.Name) == zone).Select(r => Dot(r.Data)).Distinct().Order().ToList();
        if (nsNames.Count == 0)
        {
            if (soaR == null) return ([new(Section.Delegation, Level.Fail, "DNS-резолвер не отвечает", "Проверьте подключение к интернету.")], []);
            var apex = soaR.Authority.Concat(soaR.Answers).FirstOrDefault(r => r.Type == "SOA") is { } a ? Dot(a.Name) : null;
            if (apex != null && apex != zone)
                return ([new(Section.Delegation, Level.Info, $"{zone} — не отдельная зона, а имя внутри зоны {apex}", $"Проверьте зону {apex}.")], []);
            return ([new(Section.Delegation, Level.Fail, "У зоны нет NS-записей")], []);
        }
        if (ct.IsCancellationRequested) return ([], []);

        // 2. Адреса серверов имён
        progress($"Ищу адреса {nsNames.Count} серверов имён…");
        var v4 = new Dictionary<string, List<string>>();
        var v6 = new Dictionary<string, List<string>>();
        Parallel.ForEach(nsNames, ns =>
        {
            var a = dns.A(ns); var aaaa = dns.Aaaa(ns);
            lock (v4) { v4[ns] = a; v6[ns] = aaaa; }
        });

        // 3. Делегирование у родительской зоны
        progress("Спрашиваю родительскую зону…");
        string? parent = null;
        var delegation = new List<string>();
        var labels = zone.Split('.').ToList();
        while (labels.Count > 1)
        {
            labels.RemoveAt(0);
            var cand = string.Join('.', labels);
            var pns = dns.Records(cand, "NS").Select(Dot).ToList();
            if (pns.Count == 0) continue;
            parent = cand;
            foreach (var p in pns.Take(3))
            {
                var ip = dns.A(p).FirstOrDefault();
                if (ip == null) continue;
                var r = DnsClient.Ask(zone, "NS", ip, recursive: false);
                var set = (r?.Authority ?? []).Concat(r?.Answers ?? []).Where(x => x.Type == "NS" && Dot(x.Name) == zone).Select(x => Dot(x.Data)).Distinct().Order().ToList();
                if (set.Count > 0) { delegation = set; break; }
            }
            break;
        }
        if (ct.IsCancellationRequested) return ([], []);

        // 4. Каждый сервер имён по IPv4
        progress("Опрашиваю серверы имён…");
        var probeName = zone.EndsWith("example.com") ? "www.wikipedia.org" : "www.example.com";
        var servers = nsNames.SelectMany(ns => v4[ns].Select(ip => new Server(ns, ip))).ToList();
        Parallel.ForEach(servers, new ParallelOptions { MaxDegreeOfParallelism = 8 }, s =>
        {
            var soa = DnsClient.Ask(zone, "SOA", s.Ip, recursive: false);
            s.Responded = soa != null;
            s.Status = soa?.Status ?? "нет ответа";
            s.Ms = soa?.Ms;
            s.Authoritative = soa is { Aa: true, Status: "NOERROR" };
            s.Serial = soa?.Answers.FirstOrDefault(r => r.Type == "SOA") is { } sr ? Soa.Parse(sr.Data)?.Serial : null;
            if (soa == null || ct.IsCancellationRequested) return;
            var nsr = DnsClient.Ask(zone, "NS", s.Ip, recursive: false);
            s.NsSet = (nsr?.Answers ?? []).Where(r => r.Type == "NS").Select(r => Dot(r.Data)).ToHashSet();
            s.Axfr = DnsClient.Axfr(zone, s.Ip);
            var rec = DnsClient.Ask(probeName, "A", s.Ip, recursive: true);
            s.OpenRecursion = rec is { Ra: true, Status: "NOERROR" } && rec.Answers.Any(r => r.Type == "A");
        });
        servers = servers.OrderBy(s => s.Ns).ThenBy(s => s.Ip).ToList();
        if (ct.IsCancellationRequested) return ([], []);

        // 5. DNSSEC и CAA
        progress("Проверяю DNSSEC и CAA…");
        var ds = dns.Records(zone, "DS");
        var keys = dns.Records(zone, "DNSKEY");
        var caa = dns.Records(zone, "CAA");
        var ad = DnsClient.Ask(zone, "SOA", "1.1.1.1", dnssec: true, timeoutMs: 3000);

        // ---- Делегирование
        var allV4 = nsNames.SelectMany(n => v4[n]).ToList();
        var detail = string.Join("\n", nsNames.Select(ns =>
        {
            var a = v4[ns].Concat(v6[ns]).ToList();
            return a.Count == 0 ? $"{ns} — адреса нет" : $"{ns}  {string.Join(", ", a)}";
        }));
        o.Add(nsNames.Count >= 2
            ? new(Section.Delegation, Level.Ok, $"Серверов имён: {nsNames.Count}", detail)
            : new(Section.Delegation, Level.Warn, "Только один сервер имён", detail + "\nПри его сбое домен перестанет открываться. Нужно не меньше двух."));
        var noAddr = nsNames.Where(n => v4[n].Count == 0 && v6[n].Count == 0).ToList();
        if (noAddr.Count > 0)
            o.Add(new(Section.Delegation, Level.Fail, $"У серверов нет адреса: {string.Join(", ", noAddr)}", "Имя сервера имён не разрешается в IP — через него зону не найти."));
        if (parent != null)
        {
            if (delegation.Count == 0) o.Add(new(Section.Delegation, Level.Info, $"Не удалось получить делегирование из зоны {parent}"));
            else if (delegation.ToHashSet().SetEquals(nsNames)) o.Add(new(Section.Delegation, Level.Ok, $"Делегирование в зоне {parent} совпадает с NS зоны"));
            else
            {
                var lines = new List<string>();
                var onlyParent = delegation.Except(nsNames).ToList();
                var onlyZone = nsNames.Except(delegation).ToList();
                if (onlyParent.Count > 0) lines.Add("Только у регистратора: " + string.Join(", ", onlyParent));
                if (onlyZone.Count > 0) lines.Add("Только в зоне: " + string.Join(", ", onlyZone));
                o.Add(new(Section.Delegation, Level.Warn, "NS у регистратора и в зоне различаются",
                    string.Join("\n", lines) + "\nИсправьте список NS у регистратора или в зоне, чтобы они совпадали."));
            }
        }
        var nets = allV4.Select(ip => string.Join('.', ip.Split('.').Take(3))).ToHashSet();
        if (allV4.Count >= 2)
            o.Add(nets.Count >= 2
                ? new(Section.Delegation, Level.Ok, $"Серверы в разных сетях: {nets.Count} подсетей /24")
                : new(Section.Delegation, Level.Warn, "Все серверы имён в одной сети /24", "Сбой этой сети отключит все серверы сразу. Лучше разнести их по разным сетям."));
        var with6 = nsNames.Count(n => v6[n].Count > 0);
        o.Add(with6 > 0
            ? new(Section.Delegation, Level.Ok, $"IPv6: {with6} из {nsNames.Count} серверов")
            : new(Section.Delegation, Level.Info, "У серверов имён нет IPv6-адресов"));

        // ---- Серверы имён
        if (servers.Count == 0) o.Add(new(Section.Servers, Level.Fail, "Нет серверов имён с IPv4-адресом для проверки"));
        var silent = servers.Where(s => !s.Responded).ToList();
        if (silent.Count > 0)
            o.Add(new(Section.Servers, Level.Fail, $"Не отвечают: {silent.Count} из {servers.Count}", string.Join("\n", silent.Select(s => $"{s.Ns} ({s.Ip})"))));
        var lame = servers.Where(s => s.Responded && !s.Authoritative).ToList();
        if (lame.Count > 0)
            o.Add(new(Section.Servers, Level.Fail, $"Не обслуживают зону (lame delegation): {lame.Count}",
                string.Join("\n", lame.Select(s => $"{s.Ns} ({s.Ip}) — {s.Status}")) + "\nСервер указан в NS, но не отвечает за зону авторитетно."));
        var good = servers.Where(s => s.Authoritative).ToList();
        if (good.Count > 0 && lame.Count == 0 && silent.Count == 0)
            o.Add(new(Section.Servers, Level.Ok, $"Все {good.Count} адресов серверов отвечают авторитетно"));
        var serials = good.Where(s => s.Serial != null).Select(s => s.Serial!.Value).ToHashSet();
        if (serials.Count == 1) o.Add(new(Section.Servers, Level.Ok, $"Серийный номер SOA одинаковый на всех серверах: {serials.First()}"));
        else if (serials.Count > 1)
            o.Add(new(Section.Servers, Level.Warn, "Серийные номера SOA различаются",
                string.Join("\n", good.Select(s => $"{s.Ns} ({s.Ip}): {s.Serial?.ToString() ?? "—"}")) + "\nВторичные серверы не получили последние изменения зоны."));
        var nsSets = good.Select(s => string.Join(' ', s.NsSet.Order())).Where(x => x.Length > 0).ToHashSet();
        if (nsSets.Count > 1 || (nsSets.Count == 1 && nsSets.First() != string.Join(' ', nsNames)))
            o.Add(new(Section.Servers, Level.Warn, "Серверы отдают разные списки NS", string.Join("\n", good.Select(s => $"{s.Ns}: {string.Join(", ", s.NsSet.Order())}"))));
        var times = good.Where(s => s.Ms != null).Select(s => s.Ms!.Value).ToList();
        if (times.Count > 0)
        {
            long lo = times.Min(), hi = times.Max();
            o.Add(hi > 400
                ? new(Section.Servers, Level.Warn, $"Медленный ответ: до {hi} мс", string.Join("\n", good.Where(s => s.Ms > 400).Select(s => $"{s.Ns} ({s.Ip}): {s.Ms} мс")))
                : new(Section.Servers, Level.Ok, $"Время ответа: {(lo == hi ? $"{lo}" : $"{lo}–{hi}")} мс"));
        }

        // ---- SOA
        if (soaR?.Answers.FirstOrDefault(r => r.Type == "SOA") is { } soaRec && Soa.Parse(soaRec.Data) is { } soa)
        {
            o.Add(new(Section.Soa, Level.Info, $"Первичный сервер: {soa.Mname}", $"Ответственный: {soa.Email}\nСерийный номер: {soa.Serial}"));
            if (!nsNames.Contains(soa.Mname))
                o.Add(new(Section.Soa, Level.Info, "Первичный сервер из SOA не указан в NS", "Так бывает при скрытом мастер-сервере; если это не так, проверьте поле MNAME."));
            var str = soa.Serial.ToString(CultureInfo.InvariantCulture);
            o.Add(str.Length == 10 && DateTime.TryParseExact(str[..8], "yyyyMMdd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var dt) && dt < DateTime.Now.AddDays(2)
                ? new(Section.Soa, Level.Ok, "Серийный номер в формате ГГГГММДДnn")
                : new(Section.Soa, Level.Info, "Серийный номер не в формате даты", "Это допустимо: важно только, чтобы номер рос при каждом изменении зоны."));
            var issues = new List<string>();
            if (soa.Refresh is < 1200 or > 86400) issues.Add($"Refresh {Dur(soa.Refresh)}: рекомендуется от 20 мин до 1 дн.");
            if (soa.Retry >= soa.Refresh) issues.Add($"Retry {Dur(soa.Retry)} должен быть меньше Refresh");
            if (soa.Expire < 604800) issues.Add($"Expire {Dur(soa.Expire)}: меньше недели — вторичные серверы быстро перестанут отвечать при сбое первичного");
            if (soa.Minimum is < 300 or > 86400) issues.Add($"Minimum (TTL отрицательных ответов) {Dur(soa.Minimum)}: рекомендуется от 5 мин до 1 дн.");
            var values = $"Refresh {Dur(soa.Refresh)} · Retry {Dur(soa.Retry)} · Expire {Dur(soa.Expire)} · Minimum {Dur(soa.Minimum)}";
            o.Add(issues.Count == 0
                ? new(Section.Soa, Level.Ok, "Таймеры SOA в рекомендуемых пределах", values)
                : new(Section.Soa, Level.Warn, "Таймеры SOA вне рекомендаций", values + "\n" + string.Join("\n", issues)));
        }
        else o.Add(new(Section.Soa, Level.Fail, "Не удалось получить запись SOA"));

        // ---- Безопасность
        var open = servers.Where(s => s.Axfr > 0).ToList();
        if (open.Count > 0)
            o.Add(new(Section.Security, Level.Fail, "Передача зоны (AXFR) открыта",
                string.Join("\n", open.Select(s => $"{s.Ns} ({s.Ip}): отдал {s.Axfr} записей")) +
                "\nЛюбой может скачать все записи зоны, включая внутренние имена. Разрешите AXFR только вторичным серверам."));
        else if (good.Count > 0) o.Add(new(Section.Security, Level.Ok, "Передача зоны (AXFR) закрыта на всех серверах"));
        var recursive = servers.Where(s => s.OpenRecursion).ToList();
        if (recursive.Count > 0)
            o.Add(new(Section.Security, Level.Warn, "Открытая рекурсия на серверах имён",
                string.Join("\n", recursive.Select(s => $"{s.Ns} ({s.Ip})")) + "\nАвторитетный сервер отвечает на чужие запросы — его могут использовать для DDoS-атак с усилением."));
        else if (good.Count > 0) o.Add(new(Section.Security, Level.Ok, "Серверы не выполняют рекурсию для посторонних"));
        if (ds.Count > 0)
        {
            if (ad?.Ad == true)
                o.Add(new(Section.Security, Level.Ok, "DNSSEC включён, подпись проверяется", $"DS у регистратора: {ds.Count} · ключей DNSKEY: {keys.Count}"));
            else if (ad?.Status == "SERVFAIL")
                o.Add(new(Section.Security, Level.Fail, "DNSSEC настроен с ошибкой: подпись не проходит проверку",
                    "Проверяющие резолверы (Cloudflare, Google) не откроют домен. Сверьте DS у регистратора с ключами зоны."));
            else if (ad == null)
                o.Add(new(Section.Security, Level.Info, "DNSSEC: DS опубликована, проверить подпись не удалось", "Резолвер 1.1.1.1 недоступен из этой сети."));
            else o.Add(new(Section.Security, Level.Warn, "DNSSEC: DS опубликована, но подпись не подтверждена"));
        }
        else if (keys.Count > 0)
            o.Add(new(Section.Security, Level.Warn, "Зона подписана, но DS у регистратора нет",
                "Ключи DNSKEY есть, но цепочка доверия не замкнута: добавьте DS-запись у регистратора."));
        else
            o.Add(new(Section.Security, Level.Info, "Зона не подписана DNSSEC",
                "DNSSEC защищает от подмены DNS-ответов. Включить его можно у DNS-хостинга и регистратора."));
        var caaLines = caa.Where(c => c.Contains("issue") || c.Contains("iodef")).ToList();
        o.Add(caaLines.Count == 0
            ? new(Section.Security, Level.Info, "CAA-записей нет", "Сертификат для домена может выпустить любой центр сертификации. CAA ограничивает их список.")
            : new(Section.Security, Level.Ok, "CAA: разрешённые центры сертификации", string.Join("\n", caaLines)));
        return (o, servers);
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
        if (_servers.Count > 0)
        {
            var t = new Table(["Сервер", "IP", "Ответ", "Авторитетный", "Серийный", "AXFR"], ["*", "130", "80", "110", "110", "80"]);
            t.SetRows(_servers.Select(s => new Table.Row(
                Table.Cell(s.Ns), Table.Cell(s.Ip, mono: true),
                s.Responded ? Table.Cell(s.Ms is { } ms ? $"{ms} мс" : "—", mono: true) : Table.Cell("нет", Ui.Red),
                s.Authoritative ? Table.Cell("да", Ui.Green) : Table.Cell(s.Responded ? s.Status : "—", Ui.Red),
                Table.Cell(s.Serial?.ToString() ?? "—", Ui.Secondary, mono: true),
                s.Axfr > 0 ? Table.Cell("открыт", Ui.Red) : Table.Cell("закрыт", Ui.Green))));
            t.Height = Math.Min(40 + _servers.Count * 30, 330);
            _list.Children.Add(Ui.Card("Серверы имён", t));
        }
        foreach (var (s, title, hint) in Sections)
        {
            var items = _checks.Where(c => c.S == s).ToList();
            if (items.Count == 0) continue;
            var rows = new List<Control>();
            foreach (var c in items)
            {
                var g = new Grid { ColumnDefinitions = new("26,*"), Margin = new Thickness(0, 4) };
                g.Children.Add(Ui.Icon(Icon(c.L), 18, Color(c.L)).Also(x => x.VerticalAlignment = VerticalAlignment.Top));
                var tx = Ui.V(2, Ui.Text(c.Title, 13, wrap: true));
                if (c.Detail.Length > 0)
                    tx.Children.Add(new SelectableTextBlock { Text = c.Detail, FontFamily = Ui.Mono, FontSize = 12, Foreground = Ui.Secondary, TextWrapping = TextWrapping.Wrap });
                Grid.SetColumn(tx, 1);
                g.Children.Add(tx);
                rows.Add(g);
            }
            _list.Children.Add(Ui.Card($"{title} — {hint}", rows.ToArray()));
        }
    }

    public override string? Report()
    {
        if (_checks.Count == 0) return null;
        var lines = new List<string> { $"Зона {_zone}", _status.Text ?? "" };
        foreach (var (s, title, _) in Sections)
        {
            var items = _checks.Where(c => c.S == s).ToList();
            if (items.Count == 0) continue;
            lines.Add("");
            lines.Add(title);
            foreach (var c in items) lines.Add($"[{Word(c.L)}] {c.Title}" + (c.Detail.Length > 0 ? "\n    " + c.Detail.Replace("\n", "\n    ") : ""));
        }
        return string.Join("\n", lines);
    }

    public override RichReport? Rich()
    {
        if (_checks.Count == 0) return null;
        var r = new RichReport($"Зона {_zone}");
        static RTone T(Level l) => l switch { Level.Ok => RTone.Good, Level.Info => RTone.Accent, Level.Warn => RTone.Warn, _ => RTone.Bad };
        int fails = _checks.Count(c => c.L == Level.Fail), warns = _checks.Count(c => c.L == Level.Warn);
        r.Metrics(new RMetric("Серверов имён", $"{_servers.Select(s => s.Ns).Distinct().Count()}"),
            new RMetric("В порядке", $"{_checks.Count(c => c.L == Level.Ok)}", RTone.Good),
            new RMetric("Предупреждений", $"{warns}", warns > 0 ? RTone.Warn : RTone.Muted), new RMetric("Ошибок", $"{fails}", fails > 0 ? RTone.Bad : RTone.Muted));
        r.Text(_status.Text ?? "");
        if (_servers.Count > 0)
        {
            r.Heading("Серверы имён");
            r.Table(["Сервер", "IP", "Ответ", "Авторитетный", "Серийный", "AXFR"], _servers.Select(s => new[]
            {
                R.C(s.Ns), R.C(s.Ip, mono: true), s.Responded ? R.C(s.Ms is { } ms ? $"{ms} мс" : "—") : R.C("нет", RTone.Bad),
                s.Authoritative ? R.C("да", RTone.Good) : R.C(s.Responded ? s.Status : "—", RTone.Bad),
                R.C(s.Serial?.ToString() ?? "—", mono: true), s.Axfr > 0 ? R.C("открыт", RTone.Bad) : R.C("закрыт", RTone.Good),
            }));
        }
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
