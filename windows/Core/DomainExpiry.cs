using System.Globalization;
using System.Net;
using System.Net.Http;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace SysAdminTool.Core;

/// <summary>Срок регистрации домена: официальный RDAP реестра, а если его нет — Whois.</summary>
public static class DomainExpiry
{
    public sealed class Info
    {
        public string Name = "";
        public DateTime? Until;
        public string? Error;
        public DateTime Checked = DateTime.UtcNow;
        [System.Text.Json.Serialization.JsonIgnore] public int? DaysLeft => Until is { } u ? (int)Math.Floor((u - DateTime.UtcNow).TotalDays) : null;
        /// <summary>Реестры ограничивают частоту запросов: срок спрашиваем раз в сутки, после ошибки — через 6 часов.</summary>
        [System.Text.Json.Serialization.JsonIgnore] public bool Stale => Math.Abs((DateTime.UtcNow - Checked).TotalHours) > (Error == null ? 24 : 6);
    }

    public const string Missing = "домен не зарегистрирован";

    /// <summary>Зоны второго уровня, в которых домены регистрируют на третьем: example.co.uk, example.com.tj.</summary>
    static readonly HashSet<string> Second = ["co", "com", "net", "org", "gov", "edu", "ac", "or", "ne", "go", "gob", "mil", "nom", "ltd", "plc", "sch", "msk", "spb"];
    static readonly HashSet<string> Local = ["local", "lan", "internal", "home", "corp", "localdomain", "localhost", "test", "example", "invalid", "arpa"];

    /// <summary>mail.example.com → example.com; null — адрес или имя внутри своей сети.</summary>
    public static string? Registered(string host)
    {
        var h = host.EndsWith('.') ? host[..^1] : host;
        if (h.Contains(':') || IPAddress.TryParse(h, out _)) return null;
        try { h = new IdnMapping().GetAscii(h).ToLowerInvariant(); } catch (ArgumentException) { return null; }
        var p = h.Split('.');
        if (p.Length < 2 || p.Contains("") || Local.Contains(p[^1]) || p[^1].All(char.IsAsciiDigit) || !Regex.IsMatch(h, @"\A[a-z0-9.-]+\z")) return null;
        var n = p[^1].Length == 2 && Second.Contains(p[^2]) ? 3 : 2;
        var d = string.Join('.', p.TakeLast(n));
        return p.Length >= n && !d.StartsWith('-') ? d : null;
    }

    static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(15) };
    static Dictionary<string, string>? _servers;

    /// <summary>Адреса RDAP по зонам из официального списка IANA.</summary>
    static async Task<string?> Server(string tld)
    {
        if (_servers == null)
            try { _servers = Bootstrap(await Http.GetStringAsync("https://data.iana.org/rdap/dns.json")); }
            catch (Exception e) when (e is HttpRequestException or TaskCanceledException) { }
        return _servers?.GetValueOrDefault(tld);
    }

    static JsonNode? Json(string s) { try { return JsonNode.Parse(s); } catch (System.Text.Json.JsonException) { return null; } }

    public static Dictionary<string, string>? Bootstrap(string json)
    {
        try
        {
            var r = new Dictionary<string, string>();
            foreach (var s in Json(json)!["services"]!.AsArray())
                if (s![1]!.AsArray().Select(u => u!.GetValue<string>()).FirstOrDefault(u => u.StartsWith("https://")) is { } url)
                    foreach (var t in s[0]!.AsArray()) r[t!.GetValue<string>()] = url.EndsWith('/') ? url : url + "/";
            return r;
        }
        catch (Exception e) when (e is NullReferenceException or InvalidOperationException or ArgumentOutOfRangeException) { return null; }
    }

    public static async Task<Info> Fetch(string domain)
    {
        var tld = domain[(domain.LastIndexOf('.') + 1)..];
        if (await Server(tld) is { } b)
            try
            {
                using var q = new HttpRequestMessage(HttpMethod.Get, $"{b}domain/{domain}");
                q.Headers.TryAddWithoutValidation("Accept", "application/rdap+json");
                q.Headers.TryAddWithoutValidation("User-Agent", "SysAdminTool");
                using var a = await Http.SendAsync(q);
                if (a.StatusCode == HttpStatusCode.NotFound) return new() { Name = domain, Error = Missing };
                if (a.IsSuccessStatusCode && Rdap(await a.Content.ReadAsStringAsync()) is { } t) return new() { Name = domain, Until = t };
            }
            catch (Exception e) when (e is HttpRequestException or TaskCanceledException or InvalidOperationException) { }
        var text = await Task.Run(() => WhoisClient.Query(domain));
        if (Whois(text) is { } w) return new() { Name = domain, Until = w };
        // Ответ есть, а срока нет: так отвечают, например, .de и .tj.
        return new() { Name = domain, Error = text.Contains("Ошибка запроса") ? $"реестр .{tld} не ответил" : $"реестр .{tld} не сообщает срок" };
    }

    public static DateTime? Rdap(string json)
    {
        try
        {
            return Json(json)?["events"]?.AsArray().FirstOrDefault(e => e?["eventAction"]?.GetValue<string>() == "expiration")?["eventDate"]?.GetValue<string>() is { } s ? Date(s) : null;
        }
        catch (InvalidOperationException) { return null; }
    }

    static readonly Regex Line = new(@"^[ \t]*(?:Registry Expiry Date|Registrar Registration Expiration Date|paid-till|Expiry Date|Expiration Date|Expiration Time|Expire Date|Expires On|Expires|Expire|Renewal Date|Valid Until)[ \t]*\.*[ \t]*:[ \t]*(\S.*)$",
        RegexOptions.Multiline | RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    public static DateTime? Whois(string text) =>
        Line.Matches(text.Replace("\r", "")).Select(m => Date(m.Groups[1].Value)).FirstOrDefault(d => d != null);

    static readonly string[] Months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"];

    /// <summary>Дата в начале строки: 2027-08-13…, 2027.08.13, 20270813, 13.08.2027, 13-Aug-2027. Время отбрасываем: счёт идёт в днях.</summary>
    public static DateTime? Date(string s)
    {
        int y, m, d;
        int N(Match x, int i) => int.Parse(x.Groups[i].Value, CultureInfo.InvariantCulture);
        if (Regex.Match(s, @"\A([0-9]{4})[-./]?([0-9]{2})[-./]?([0-9]{2})(?![0-9])") is { Success: true } a) (y, m, d) = (N(a, 1), N(a, 2), N(a, 3));
        else if (Regex.Match(s, @"\A([0-9]{1,2})[-./]([0-9]{1,2})[-./]([0-9]{4})") is { Success: true } b) (y, m, d) = (N(b, 3), N(b, 2), N(b, 1));
        else if (Regex.Match(s, @"\A([0-9]{1,2})[- ]([a-zA-Z]{3})[a-zA-Z]*[- ]([0-9]{4})") is { Success: true } c) (y, m, d) = (N(c, 3), Array.IndexOf(Months, c.Groups[2].Value.ToLowerInvariant()) + 1, N(c, 1));
        else return null;
        return y is >= 1990 and <= 2200 && m is >= 1 and <= 12 && d >= 1 && d <= DateTime.DaysInMonth(y, m) ? new DateTime(y, m, d, 0, 0, 0, DateTimeKind.Utc) : null;
    }
}
