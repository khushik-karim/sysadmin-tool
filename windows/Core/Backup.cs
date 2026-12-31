using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using SysAdminTool.Tools;

namespace SysAdminTool.Core;

/// <summary>
/// Резервная копия настроек: один файл JSON для macOS, Windows и Android.
/// Токен Telegram, журнал падений и история проверок в файл не попадают.
/// </summary>
public sealed class Backup
{
    /// <param name="Mac">Нижний регистр через двоеточие; пусто — MAC неизвестен (Android его не показывает).</param>
    public sealed record Device(string Mac, string Ip, string Name, string? Label, string? Note, DeviceKind? Kind, DateTime First, DateTime Last);
    public sealed record Cert(string Host, int Port);
    public sealed record Wake(string Name, string Mac, string Target, int Port);
    public sealed record Options(int? Interval = null, bool? Notify = null, bool? Quiet = null, int? QuietFrom = null, int? QuietTo = null, bool? CertsNotify = null)
    {
        public bool IsEmpty => this == new Options();
    }
    /// <summary>Агент «Скорости LAN»; Code — только если пользователь попросил сохранить коды.</summary>
    public sealed record Agent(string Host, string Name, bool Auto, string? Code);
    public sealed class BadFile(string message) : Exception(message);

    public List<MonitorList.Row> Nodes = [];
    public List<Device> Devices = [];
    public List<Cert> Certs = [];
    public List<Wake> Wakes = [];
    public Options Settings = new();
    /// <summary>Правила уведомлений групп; пустое имя — общее.</summary>
    public Dictionary<string, AlertRule> Rules = [];
    public List<IPPlan.Entry> Plan = [];
    public List<IPPlan.Pool> Pools = [];
    public List<Agent> Agents = [];

    // Заполняется при чтении
    public List<string> NodeErrors = [];
    public int Skipped;
    public DateTime? Created;
    public string Source = "";

    public bool IsEmpty => Nodes.Count + Devices.Count + Certs.Count + Wakes.Count + Rules.Count + Plan.Count + Pools.Count + Agents.Count == 0 && Settings.IsEmpty;

    public const string Format = "sysadmin-tool-backup";
    public const int Version = 1;
    public const int MaxBytes = 10_000_000;
    public const int MaxItems = 10_000;
    static readonly int[] Intervals = [10, 30, 60, 300];

    public static BadFile NotBackup => new("Это не файл резервной копии SysAdmin Tool.");
    public static BadFile TooBig => new("Файл слишком большой для резервной копии.");
    static BadFile TooNew => new("Файл сделан в более новой версии программы. Обновите SysAdmin Tool и повторите.");

    // ---------- Запись ----------

    public byte[] Write(string source)
    {
        static JsonObject Item(params (string Key, JsonNode? Value)[] pairs)
        {
            var o = new JsonObject();
            foreach (var (k, v) in pairs) if (v != null) o[k] = v;
            return o;
        }
        static JsonNode? S(string? s) => string.IsNullOrEmpty(s) ? null : JsonValue.Create(s);
        static long T(DateTime d) => new DateTimeOffset(d).ToUnixTimeSeconds();
        static JsonArray List<T>(IEnumerable<T> items, Func<T, JsonObject> f) => new(items.Take(MaxItems).Select(i => (JsonNode?)f(i)).ToArray());

        var root = new JsonObject
        {
            ["format"] = Format, ["version"] = Version, ["source"] = source, ["created"] = DateTimeOffset.Now.ToUnixTimeSeconds(),
            ["nodes"] = List(Nodes, r => Item(("kind", r.Kind.ToString().ToLowerInvariant()), ("address", r.Address), ("port", r.Port > 0 ? r.Port : null),
                ("comment", S(r.Comment)), ("group", S(r.Group)), ("parent", S(r.Parent)), ("paused", r.Paused ? true : null), ("rule", r.Rule?.Json()))),
            ["devices"] = List(Devices.OrderByDescending(d => d.Last), d => Item(("mac", S(d.Mac)), ("ip", S(d.Ip)), ("name", S(d.Name)),
                ("label", S(d.Label)), ("note", S(d.Note)), ("kind", S(d.Kind?.Key())), ("first", T(d.First)), ("last", T(d.Last)))),
            ["certs"] = List(Certs, c => Item(("host", c.Host), ("port", c.Port))),
            ["wol"] = List(Wakes, w => Item(("name", w.Name), ("mac", w.Mac), ("target", w.Target), ("port", w.Port))),
            ["settings"] = Item(("interval", Settings.Interval), ("notify", Settings.Notify), ("quiet", Settings.Quiet),
                ("quietFrom", Settings.QuietFrom), ("quietTo", Settings.QuietTo), ("certsNotify", Settings.CertsNotify)),
            ["rules"] = List(Rules.OrderBy(x => x.Key, StringComparer.Ordinal), x => Item(("group", x.Key), ("rule", x.Value.Json()))),
            ["ipplan"] = List(Plan.OrderByDescending(e => e.Last ?? DateTime.MaxValue), e => Item(("ip", e.Ip), ("reserved", e.Reserved ? true : null), ("name", S(e.Name)), ("note", S(e.Note)),
                ("owner", S(e.Owner)), ("mac", S(e.Mac)), ("host", S(e.Host)), ("last", e.Last is { } l ? T(l) : null))),
            ["dhcp"] = List(Pools, p => Item(("subnet", p.Subnet), ("from", p.From), ("to", p.To))),
            ["agents"] = List(Agents, a => Item(("host", a.Host), ("name", S(a.Name)), ("auto", a.Auto), ("code", S(a.Code)))),
        };
        return JsonSerializer.SerializeToUtf8Bytes(root, new JsonSerializerOptions { WriteIndented = true, Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping });
    }

    // ---------- Чтение ----------

    /// <summary>Файл могли поправить руками или повредить: каждую запись проверяем, негодные пропускаем.</summary>
    public static Backup Read(byte[] data)
    {
        if (data.Length > MaxBytes) throw TooBig;
        var body = data.AsMemory(data is [0xEF, 0xBB, 0xBF, ..] ? 3 : 0);
        JsonDocument doc;
        try { doc = JsonDocument.Parse(body); } catch (JsonException) { throw NotBackup; }
        using var _ = doc;
        var root = doc.RootElement;
        if (root.ValueKind != JsonValueKind.Object || Str(root, "format") != Format || Int(root, "version") is not { } version || version < 1) throw NotBackup;
        if (version > Version) throw TooNew;

        var b = new Backup { Source = Line(Str(root, "source"), 60) ?? "", Created = Date(root, "created") };

        List<JsonElement> Items(string key)
        {
            if (!root.TryGetProperty(key, out var list) || list.ValueKind != JsonValueKind.Array) return [];
            var good = list.EnumerateArray().Take(MaxItems).Where(e => e.ValueKind == JsonValueKind.Object).ToList();
            b.Skipped += list.GetArrayLength() - good.Count;
            return good;
        }

        foreach (var o in Items("nodes"))
        {
            var address = (Str(o, "address") ?? "").Trim();
            var head = address.Length > 60 ? address[..60] : address;
            MonitorTool.Kind? kind = Str(o, "kind") switch { "ping" => MonitorTool.Kind.Ping, "tcp" => MonitorTool.Kind.Tcp, "http" => MonitorTool.Kind.Http, _ => null };
            if (kind is not { } k) { b.NodeErrors.Add($"{head}: неизвестный тип"); continue; }
            var port = k == MonitorTool.Kind.Tcp ? Int(o, "port") ?? 0 : 0;
            if (address.Length > 2000) { b.NodeErrors.Add($"{head}…: слишком длинный адрес"); continue; }
            if (MonitorTool.Problem(k, address, port) is { } p) { b.NodeErrors.Add($"{head}: {p}"); continue; }
            b.Nodes.Add(new(k, k == MonitorTool.Kind.Http ? address : Validator.Host(address) ?? address, port, Line(Str(o, "comment"), 200),
                Line(Str(o, "group"), 60), Line(Str(o, "parent"), 2100), Bool(o, "paused") ?? false, AlertRule.Parse(o, "rule")));
        }

        var seen = new HashSet<string>();
        foreach (var o in Items("devices"))
        {
            string? mac = Mac(Str(o, "mac")), ip = Ip(Str(o, "ip"));
            if ((mac ?? ip) is not { } key) { b.Skipped++; continue; }
            if (!seen.Add(key)) continue;
            var last = Date(o, "last") ?? DateTime.Now;
            var first = Date(o, "first") ?? last;
            var kind = Str(o, "kind");
            b.Devices.Add(new(mac ?? "", ip ?? "", Line(Str(o, "name"), 200) ?? "", Line(Str(o, "label"), 80), Text(Str(o, "note"), 500),
                DeviceKinds.All.Where(k => k.Key() == kind).Select(k => (DeviceKind?)k).FirstOrDefault(), first < last ? first : last, last));
        }

        foreach (var o in Items("certs"))
        {
            if (Validator.Host((Str(o, "host") ?? "").ToLowerInvariant()) is not { Length: > 0 } h || Port(o, 443) is not { } p) { b.Skipped++; continue; }
            var c = new Cert(h, p);
            if (!b.Certs.Contains(c)) b.Certs.Add(c);
        }

        seen.Clear();
        foreach (var o in Items("wol"))
        {
            if (Mac(Str(o, "mac")) is not { } mac || Validator.Host(Str(o, "target") ?? "255.255.255.255") is not { Length: > 0 } target || Port(o, 9) is not { } p) { b.Skipped++; continue; }
            if (seen.Add(mac)) b.Wakes.Add(new(Line(Str(o, "name"), 200) ?? mac, mac, target, p));
        }

        if (root.TryGetProperty("settings", out var s) && s.ValueKind == JsonValueKind.Object)
        {
            int? Minute(string k) => Int(s, k) is { } v and >= 0 and < 1440 ? v : null;
            b.Settings = new(Int(s, "interval") is { } i && Intervals.Contains(i) ? i : null, Bool(s, "notify"), Bool(s, "quiet"),
                Minute("quietFrom"), Minute("quietTo"), Bool(s, "certsNotify"));
        }

        foreach (var o in Items("rules"))
            if (AlertRule.Parse(o, "rule") is { } rule) b.Rules[Line(Str(o, "group"), 60) ?? ""] = rule; else b.Skipped++;

        seen.Clear();
        foreach (var o in Items("ipplan"))
        {
            if (Str(o, "ip") is not { } ip || IPv4.Parse(ip) is not { } num || IPv4.Str(num) != ip) { b.Skipped++; continue; }
            if (!seen.Add(ip)) continue;
            var e = new IPPlan.Entry(ip)
            {
                Reserved = Bool(o, "reserved") ?? false, Name = Line(Str(o, "name"), 80), Note = Text(Str(o, "note"), 500), Owner = Mac(Str(o, "owner")),
                Mac = Mac(Str(o, "mac")), Host = Line(Str(o, "host"), 200), Last = Date(o, "last"),
            };
            if (e.IsEmpty) b.Skipped++; else b.Plan.Add(e);
        }

        foreach (var o in Items("dhcp"))
        {
            if (IPPlan.CheckedPool(Str(o, "subnet"), Str(o, "from"), Str(o, "to")) is not { } p) { b.Skipped++; continue; }
            b.Pools.RemoveAll(x => x.Subnet == p.Subnet);
            b.Pools.Add(p);
        }

        seen.Clear();
        foreach (var o in Items("agents"))
        {
            var host = (Str(o, "host") ?? "").Trim();
            if (host.Length > 300 || LanAgents.Split(host) == null) { b.Skipped++; continue; }
            var code = Str(o, "code")?.Trim();
            if (code is not { Length: <= 100 } || LanCode.Clean(code).Length < LanCode.Minimum) code = null;
            if (seen.Add(host)) b.Agents.Add(new(host, LanSpeed.Clean(Str(o, "name") ?? ""), Bool(o, "auto") ?? true, code));
        }
        return b;
    }

    static string? Str(JsonElement o, string k)
    {
        // Битые суррогаты и не-UTF-8 внутри строки: считаем, что значения нет.
        try { return o.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null; }
        catch (InvalidOperationException) { return null; }
    }
    static bool? Bool(JsonElement o, string k) =>
        o.TryGetProperty(k, out var v) ? v.ValueKind switch { JsonValueKind.True => true, JsonValueKind.False => false, _ => null } : null;
    static double? Number(JsonElement o, string k) =>
        o.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.Number && v.TryGetDouble(out var d) ? d : null;
    static int? Int(JsonElement o, string k) => Number(o, k) is { } d && Math.Abs(d) < 1e9 && d == Math.Round(d) ? (int)d : null;
    static int? Port(JsonElement o, int def) => !o.TryGetProperty("port", out _) ? def : Int(o, "port") is { } p and >= 1 and <= 65535 ? p : null;
    /// <summary>Секунды с 1970 года; даты из будущего и до 2000 года отбрасываем.</summary>
    static DateTime? Date(JsonElement o, string k) =>
        Number(o, k) is { } d && d >= 946_684_800 && d <= DateTimeOffset.Now.ToUnixTimeSeconds() + 86400 ? DateTimeOffset.FromUnixTimeSeconds((long)d).LocalDateTime : null;

    public static string? Mac(string? s)
    {
        var p = (s ?? "").ToLowerInvariant().Replace('-', ':').Split(':');
        if (p.Length != 6 || !p.All(x => x.Length is 1 or 2 && x.All(char.IsAsciiHexDigit))) return null;
        var m = string.Join(':', p.Select(x => x.PadLeft(2, '0')));
        return m == "00:00:00:00:00:00" ? null : m;
    }
    static string? Ip(string? s) =>
        s != null && Regex.IsMatch(s, @"^(\d{1,3}(\.\d{1,3}){3}|[0-9a-fA-F:.]*:[0-9a-fA-F:.]*)\z") && System.Net.IPAddress.TryParse(s, out _) ? s : null;

    static string? Line(string? s, int max) => Text(s == null ? null : Regex.Replace(s, @"\s+", " "), max);
    /// <summary>Заметка может быть в несколько строк.</summary>
    static string? Text(string? s, int max)
    {
        var t = (s ?? "").Trim();
        if (t.Length > max) t = t[..(char.IsHighSurrogate(t[max - 1]) ? max - 1 : max)].Trim();
        return t.Length == 0 ? null : t;
    }

    /// <summary>«Добавлено: 3, обновлено: 1, без изменений: 5».</summary>
    public static string Summary(int added, int updated, int same, int noMac = 0)
    {
        var s = new List<string> { $"Добавлено: {added}" };
        if (updated > 0) s.Add($"обновлено: {updated}");
        if (same > 0) s.Add($"без изменений: {same}");
        if (noMac > 0) s.Add($"пропущено без MAC-адреса: {noMac}");
        return string.Join(", ", s);
    }
}
