using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace SysAdminTool.Core;

/// <summary>Замечание проверки безопасности. Уровни: 2 — опасно, 1 — внимание, 0 — к сведению.</summary>
public sealed record SecurityFinding(int Level, string Title, string Detail, string Advice)
{
    /// <summary>Постоянное имя: по нему сравнивают с прошлой проверкой и скрывают. «c:» — настройки, остальное — сеть.</summary>
    public string Key { get; init; } = "";
}

/// <summary>Правила общие для трёх систем: Resources/security/security.json.</summary>
public sealed class SecurityRules
{
    public sealed record HitInfo(int Level, string Title, string Advice);
    public sealed record PortRule(int Port, int? Level, string Title, string Advice, string? Send, string? Expect, HitInfo? Hit);
    public sealed record WebRule(int[] Ports, int Level, string Title, string Advice);
    public sealed record SnmpRule(string Community, int Level, string Title, string Advice);
    public sealed record ConfigRule(string Id, string[] Kinds, int Level, string Title, string Advice, string? Find, string? Only, string? Unless);
    public sealed record DetectRule(string Kind, string Find);

    public PortRule[] Ports { get; init; } = [];
    public WebRule Web { get; init; } = new([], 0, "", "");
    public SnmpRule[] Snmp { get; init; } = [];
    public ConfigRule[] Rules { get; init; } = [];
    public DetectRule[] Detect { get; init; } = [];
    public string Mask { get; init; } = "";

    static SecurityRules? _shared;
    public static SecurityRules Shared => _shared ??= Load();
    static SecurityRules Load()
    {
        using var s = typeof(SecurityRules).Assembly.GetManifestResourceStream("security.json")!;
        return JsonSerializer.Deserialize<SecurityRules>(s, new JsonSerializerOptions { PropertyNameCaseInsensitive = true })!;
    }
}

/// <summary>Проверка сохранённых настроек. К устройствам не подключается.</summary>
public static class SecurityConfig
{
    public sealed record Line(int N, string Text);

    static Regex Rx(string p) => new(p, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    /// <summary>Настройки в виде плоских строк «раздел | команда» с номерами строк исходного текста.</summary>
    public static List<Line> Flatten(string kind, string text)
    {
        var src = text.Split('\n').Select(l => l.TrimEnd('\r')).ToArray();
        var o = new List<Line>();
        switch (kind)
        {
            case "mikrotik":
            {
                var inline = Rx("^(/[a-z0-9 -]+?) ((add|set) .*)$");
                var path = "";
                for (var i = 0; i < src.Length;)
                {
                    var n = i + 1; var l = src[i++];
                    while (l.EndsWith('\\') && i < src.Length) l = l[..^1] + src[i++].TrimStart(' ');
                    l = l.Trim();
                    if (l.Length == 0) continue;
                    if (l[0] == '#') o.Add(new(n, l));
                    else if (l[0] == '/') { if (inline.IsMatch(l)) o.Add(new(n, inline.Replace(l, "$1 | $2"))); else path = l; }
                    else o.Add(new(n, $"{path} | {l}"));
                }
                break;
            }
            case "cisco" or "huawei":
            {
                var stack = new List<(int Indent, string Text)>();
                for (var i = 0; i < src.Length; i++)
                {
                    var t = src[i].Trim();
                    if (t.Length == 0) continue;
                    if (t[0] == '!' || t == "#") { stack.Clear(); continue; }
                    var d = src[i].TakeWhile(c => c == ' ').Count();
                    while (stack.Count > 0 && stack[^1].Indent >= d) stack.RemoveAt(stack.Count - 1);
                    stack.Add((d, t));
                    o.Add(new(i + 1, string.Join(" | ", stack.Select(x => x.Text))));
                }
                break;
            }
            case "fortigate":
            {
                var stack = new List<string>();
                for (var i = 0; i < src.Length; i++)
                {
                    var t = src[i].Trim();
                    if (t.Length == 0 || t[0] == '#') continue;
                    if (t == "next") { if (stack.Count > 0 && stack[^1].StartsWith("edit ")) stack.RemoveAt(stack.Count - 1); continue; }
                    if (t == "end") { while (stack.Count > 0) { var x = stack[^1]; stack.RemoveAt(stack.Count - 1); if (x.StartsWith("config ")) break; } continue; }
                    o.Add(new(i + 1, string.Join(" | ", stack.Append(t))));
                    if (t.StartsWith("config ") || t.StartsWith("edit ")) stack.Add(t);
                }
                break;
            }
            case "openwrt":
            {
                var package = ""; var open = false;
                for (var i = 0; i < src.Length; i++)
                {
                    var t = src[i].Trim();
                    if (t.Length == 0 || t[0] == '#') continue;
                    if (t.StartsWith("package ")) { package = t[8..].Trim(); open = false; }
                    else if (t.StartsWith("config ")) { o.Add(new(i + 1, $"{package} | {t} |")); open = true; }
                    else if (open) o[^1] = o[^1] with { Text = o[^1].Text + " " + t };
                }
                break;
            }
            default:
                for (var i = 0; i < src.Length; i++) if (src[i].Trim() is { Length: > 0 } t) o.Add(new(i + 1, t));
                break;
        }
        return o;
    }

    /// <summary>Тип устройства по тексту настроек: для «своей команды».</summary>
    public static string? Detect(string text, SecurityRules rules)
    {
        var l = text.Split('\n').Select(x => x.TrimEnd('\r')).ToArray();
        return rules.Detect.FirstOrDefault(d => { var r = Rx(d.Find); return l.Any(r.IsMatch); })?.Kind;
    }

    public static List<SecurityFinding> Check(string kind, string text, SecurityRules rules)
    {
        var lines = Flatten(kind, text); var mask = Rx(rules.Mask); var o = new List<SecurityFinding>();
        bool Has(string p) { var r = Rx(p); return lines.Any(l => r.IsMatch(l.Text)); }
        foreach (var r in rules.Rules.Where(r => r.Kinds.Contains(kind)))
        {
            if (r.Only != null && !Has(r.Only) || r.Unless != null && Has(r.Unless)) continue;
            var detail = "такой защиты в настройках нет";
            if (r.Find != null)
            {
                var x = Rx(r.Find); var hits = lines.Where(l => x.IsMatch(l.Text)).ToList();
                if (hits.Count == 0) continue;
                // Пароли и ключи не показываем: отчёт могут переслать.
                detail = string.Join("\n", hits.Take(3).Select(h => { var s = mask.Replace(h.Text, "$1 •••"); return $"строка {h.N}: " + (s.Length > 160 ? s[..160] + "…" : s); }))
                    + (hits.Count > 3 ? $"\nи ещё строк: {hits.Count - 3}" : "");
            }
            o.Add(new(r.Level, r.Title, detail, r.Advice) { Key = "c:" + r.Id });
        }
        return o;
    }
}

/// <summary>Проверка одного устройства сети. Пароли не подбираются, настройки не меняются.</summary>
public static class SecurityProbe
{
    public static async Task<bool> Open(string host, int port, CancellationToken ct, int timeout = 1000)
    {
        try
        {
            using var c = new TcpClient(AddressFamily.InterNetwork);
            using var t = CancellationTokenSource.CreateLinkedTokenSource(ct); t.CancelAfter(timeout);
            await c.ConnectAsync(IPAddress.Parse(host), port, t.Token);
            return true;
        }
        catch { return false; }
    }

    /// <summary>Подключиться, отправить строку и прочитать ответ. Байты — в Latin-1, чтобы проверять их выражениями.</summary>
    public static async Task<string> Talk(string host, int port, string? send, CancellationToken ct, int timeout = 2000, Func<string, bool>? enough = null)
    {
        var got = new StringBuilder();
        try
        {
            using var c = new TcpClient(AddressFamily.InterNetwork);
            using var t = CancellationTokenSource.CreateLinkedTokenSource(ct); t.CancelAfter(timeout);
            await c.ConnectAsync(IPAddress.Parse(host), port, t.Token);
            var s = c.GetStream();
            if (send != null) await s.WriteAsync(Encoding.Latin1.GetBytes(send), t.Token);
            var buf = new byte[16384];
            while (got.Length < 65536)
            {
                var n = await s.ReadAsync(buf, t.Token);
                if (n == 0) break;
                got.Append(Encoding.Latin1.GetString(buf, 0, n));
                if (enough?.Invoke(got.ToString()) == true) break;
            }
        }
        catch { }   // таймаут или обрыв: разбираем то, что успело прийти
        return got.ToString();
    }

    const RegexOptions I = RegexOptions.IgnoreCase | RegexOptions.CultureInvariant;

    /// <summary>Есть ли по http:// страница, которая спрашивает пароль. Перенаправление на https — это хорошо.</summary>
    public static async Task<bool> Login(string host, int port, CancellationToken ct)
    {
        var path = "/";
        for (var i = 0; i < 3; i++)
        {
            var r = await Talk(host, port, $"GET {path} HTTP/1.0\r\nHost: {host}\r\nUser-Agent: SysAdminTool\r\nConnection: close\r\n\r\n", ct, 3000);
            if (!r.StartsWith("HTTP/", StringComparison.Ordinal)) return false;
            if (Regex.IsMatch(r, @"^HTTP/\S+ 401") && Regex.IsMatch(r, @"^WWW-Authenticate: *(Basic|Digest)", I | RegexOptions.Multiline) || Regex.IsMatch(r, "<input[^>]*type=[\"']?password", I)) return true;
            var m = Regex.Match(r, @"^Location: *([^\r\n]+)", I | RegexOptions.Multiline);
            if (!Regex.IsMatch(r, @"^HTTP/\S+ 30[12378]") || !m.Success || Redirect(m.Groups[1].Value.Trim(), host, port) is not { } next) return false;
            path = next;
        }
        return false;
    }

    /// <summary>Путь на том же устройстве и порту или null, если уводят на https или другой адрес.</summary>
    public static string? Redirect(string to, string host, int port)
    {
        if (to.StartsWith("http://", StringComparison.OrdinalIgnoreCase))
        {
            var rest = to[7..]; var i = rest.IndexOf('/'); var at = i < 0 ? rest : rest[..i];
            if (at != $"{host}:{port}" && !(at == host && port == 80)) return null;
            return i < 0 ? "/" : rest[i..];
        }
        if (to.Contains("://") || to.StartsWith("//")) return null;
        return to.StartsWith('/') ? to : "/" + to;
    }

    public static string? Snmp(string host, string community, CancellationToken ct, int port = 161)
    {
        foreach (var v2 in new[] { true, false })
        {
            // Любой ответ, даже пустой, значит, что строка подошла.
            try { using var c = new SnmpClient(IPAddress.Parse(host), port, community, v2, ct) { TimeoutMs = 800, Tries = 2 }; return c.Get("1.3.6.1.2.1.1.1.0").Text ?? ""; }
            catch (SnmpException) { }
        }
        return null;
    }

    public static async Task<SecurityFinding?> Check(string host, SecurityRules.PortRule p, CancellationToken ct)
    {
        if (!await Open(host, p.Port, ct)) return null;
        var at = $"порт {p.Port}";
        if (p.Expect is { } e && p.Hit is { } h)
        {
            var x = new Regex(e, RegexOptions.CultureInvariant);
            if (x.IsMatch(await Talk(host, p.Port, p.Send, ct, enough: x.IsMatch))) return new(h.Level, h.Title, at, h.Advice) { Key = $"p:{p.Port}!" };
        }
        return p.Level is { } l ? new(l, p.Title, at, p.Advice) { Key = $"p:{p.Port}" } : null;
    }

    public static async Task<SecurityFinding?> Check(string host, SecurityRules.WebRule w, int port, CancellationToken ct) =>
        await Open(host, port, ct) && await Login(host, port, ct) ? new(w.Level, w.Title, $"http://{host}" + (port == 80 ? "" : $":{port}"), w.Advice) { Key = $"w:{port}" } : null;

    public static async Task<SecurityFinding?> Check(string host, SecurityRules.SnmpRule s, CancellationToken ct)
    {
        // Методы SnmpClient блокируют поток: отдельный поток, чтобы не занимать общий пул.
        var text = await Task.Factory.StartNew(() => { try { return Snmp(host, s.Community, ct); } catch (OperationCanceledException) { return null; } }, CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default);
        if (text == null) return null;
        var first = text.Split('\r', '\n')[0];
        return new(s.Level, s.Title, "порт 161" + (first.Length > 0 ? $", ответ: {(first.Length > 80 ? first[..80] : first)}" : ""), s.Advice) { Key = "s:" + s.Community };
    }
}
