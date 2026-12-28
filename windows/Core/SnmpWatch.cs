using System.Text.Json.Serialization;

namespace SysAdminTool.Core;

/// <summary>Опрос устройства для слежения. Блокирует поток: вызывать не из интерфейса и по одному.</summary>
public sealed class SnmpProbe(string host, int port, string community, bool v2, SnmpV3? v3 = null)
{
    public sealed record Port(string Name, bool Up, double? Load, ulong Errors);
    public sealed class Reading { public DateTime Time = DateTime.Now; public string Name = ""; public double? Cpu; public List<SnmpSensor> Sensors = []; public List<Port> Ports = []; }

    SnmpClient? _client; SnmpDevice? _dev;
    List<SnmpPort> _ports = [];
    DateTime? _base; DateTime _agentAt; double? _agent;

    public Reading Round()
    {
        try
        {
            if (_dev == null)
            {
                var a = Validator.ResolveAsync(host).GetAwaiter().GetResult() ?? throw new SnmpException($"Не удалось найти адрес узла {host}");
                _client = new SnmpClient(a, port, community, v2, CancellationToken.None, v3);
                _dev = new SnmpDevice(_client);
            }
            if (_ports.Count == 0) _ports = _dev.Ports();
            var k = _dev.Counters(); var t = _dev.ReadAt; var info = _dev.Info(); var read = DateTime.UtcNow;
            if (k.Keys.Any(i => _ports.All(p => p.Id != i)))
            {
                var known = _ports.ToDictionary(p => p.Id);
                _ports = _dev.Ports().Select(p => known.GetValueOrDefault(p.Id) ?? p).ToList();
            }
            var first = _base == null; var sec = _base is { } b ? (t - b).TotalSeconds : 0;
            var reset = !first && SnmpMath.Rebooted(_agent, info.AgentUptime, (read - _agentAt).TotalSeconds);
            var r = new Reading { Name = info.Name, Cpu = info.Cpu, Sensors = _dev.Sensors() };
            foreach (var p in _ports)
            {
                if (!k.TryGetValue(p.Id, out var v)) { p.Oper = 0; p.InRate = p.OutRate = null; continue; }
                p.Admin = v.Admin; p.Oper = v.Oper;
                var was = p.NewErrors;
                if (first || (p.Last.OctIn == null && p.Last.ErrIn == null)) p.Last = v.C;
                else
                {
                    SnmpMath.Apply(p, v.C, sec, reset, t.ToLocalTime());
                    p.History.Clear();
                    if (Wraps(p.Last.Wide, p.Speed, sec)) p.InRate = p.OutRate = null;
                }
                r.Ports.Add(new Port(p.Name, p.Up, p.Load, p.NewErrors - was));
            }
            _base = t; _agent = info.AgentUptime; _agentAt = read;
            return r;
        }
        catch { _client?.Dispose(); _client = null; _dev = null; throw; }
    }

    /// <summary>32-битный счётчик быстрого порта между опросами успевает переполниться: скорости по нему верить нельзя.</summary>
    public static bool Wraps(bool wide, double speed, double sec) => !wide && speed / 8 * sec > uint.MaxValue;
}

/// <summary>
/// Слежение за устройствами по SNMP: загрузка портов, ошибки, температура, процессор. Работает в потоке интерфейса, окно не нужно.
/// Список с community хранится только на этом компьютере и в резервную копию не попадает.
/// </summary>
public static class SnmpWatch
{
    public sealed class Device
    {
        public string Id = Guid.NewGuid().ToString();
        public string Name = "", Host = "";
        /// <summary>Community; в файле настроек зашифровано ключом учётной записи Windows.</summary>
        public string Secured = "";
        public bool V2 = true, On = true;
        /// <summary>Есть — опрос по SNMPv3.</summary>
        public SnmpV3? V3;
        /// <summary>Пороги; 0 — не следить.</summary>
        public int Load = 80, Errors = 100, Temp = 70, Cpu = 90;
        /// <summary>Порты, за которыми не следим, через запятую.</summary>
        public string Skip = "";
        /// <summary>О чём уже сообщили: ключ → текст.</summary>
        public Dictionary<string, string> Active = [];
        [JsonIgnore] public string Community { get => Secret.Unprotect(Secured); set => Secured = Secret.Protect(value); }
        [JsonIgnore] public string Title => Name.Length > 0 ? Name : Host;
        [JsonIgnore] public HashSet<string> Skipped => Skip.ToLowerInvariant().Split([',', ';', '\n'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).ToHashSet();
    }

    public sealed class State
    {
        public DateTime? At; public string? Error;
        public (string Name, double Load)? Port; public double? Temp, Cpu;
        /// <summary>Нагрузка появляется со второго опроса.</summary>
        public bool Measured;
    }

    /// <summary>Показатель, который сравнивают с порогом. X null — сейчас неизвестен.</summary>
    public sealed record Value(string Key, string Label, double? X, double Limit, string Unit);
    public sealed record Change(string Key, bool Up, string Text);

    public static readonly int[] Schedules = [1, 5, 15];
    public const int Needed = 2;
    public const string Silent = "silent";

    public static readonly List<Device> List = Prefs.List<Device>("snmpwatch.list");
    static readonly Dictionary<string, State> States = [];
    static readonly Dictionary<string, SnmpProbe> Probes = [];
    static readonly Dictionary<string, Dictionary<string, int>> Strikes = [];
    static readonly Dictionary<string, DateTime> Next = [];
    /// <summary>Ошибки портов за последний час.</summary>
    static readonly Dictionary<string, List<(DateTime Time, string Port, ulong Count)>> Errors = [];
    static readonly HashSet<string> BusyIds = [];

    public static event Action? Changed;
    /// <summary>Раз в сколько минут опрашивать.</summary>
    public static int Every
    {
        get => (int)Prefs.Long("snmpwatch.every") is var e && Schedules.Contains(e) ? e : 5;
        set { Prefs.SetLong("snmpwatch.every", value); Next.Clear(); }
    }
    public static int Alerts => List.Count(d => d.On && d.Active.Count > 0);
    public static Device? Find(string host) => List.FirstOrDefault(d => d.Host == host);
    public static State? StateOf(Device d) => States.GetValueOrDefault(d.Id);
    public static bool Busy(Device d) => BusyIds.Contains(d.Id);
    public static bool Suspicious(Device d) => Strikes.GetValueOrDefault(d.Id) is { Count: > 0 };

    /// <summary>«адрес» или «адрес:порт».</summary>
    public static (string Host, int Port)? Split(string? s)
    {
        var t = (s ?? "").Trim();
        // Одно двоеточие — порт, несколько — адрес IPv6.
        var parts = t.Split(':');
        if (parts.Length != 2) return Validator.Host(t) is { } a ? (a, 161) : null;
        return Validator.Host(parts[0]) is { } h && int.TryParse(parts[1], out var p) && p is > 0 and <= 65535 ? (h, p) : null;
    }

    static void Store() => Prefs.SetList("snmpwatch.list", List);
    static void Forget(string id) { Probes.Remove(id); Strikes.Remove(id); Next.Remove(id); Errors.Remove(id); }

    /// <summary>Текст ошибки или null. d — новые значения; old — изменяемое устройство.</summary>
    public static string? Save(Device? old, Device d)
    {
        d.Host = d.Host.Trim(); d.Name = LanSpeed.Clean(d.Name); if (d.Skip.Length > 500) d.Skip = d.Skip[..500];
        if (d.Community.Length == 0) d.Community = "public";
        if (d.V3 != null) { d.V3.User = d.V3.User.Trim(); if (d.V3.Problem is { } e) return e; }
        if (Split(d.Host) == null) return "Проверьте адрес: например, 192.168.1.1";
        if (List.Any(x => x.Host == d.Host && x != old)) return "Устройство с таким адресом уже есть в списке";
        if (d.Load is < 0 or > 100 || d.Cpu is < 0 or > 100 || d.Temp is < 0 or > 150 || d.Errors is < 0 or > 1_000_000) return "Проверьте пороги: проценты от 0 до 100, температура до 150 °C";
        if (old != null)
        {
            // Устройство с другим адресом — уже не то, о котором сообщали.
            d.Id = old.Id; d.Active = old.Host == d.Host && d.On ? old.Active : [];
            var i = List.IndexOf(old);
            if (i < 0) return "Устройство уже удалено из списка";
            List[i] = d;
        }
        else List.Add(d);
        Forget(d.Id); Store(); Changed?.Invoke();
        return null;
    }

    public static void Remove(Device d) { List.RemoveAll(x => x.Id == d.Id); States.Remove(d.Id); Forget(d.Id); Store(); Changed?.Invoke(); }

    // ---------- Пороги ----------

    public static List<Value> Values(Device d, SnmpProbe.Reading r, IReadOnlyDictionary<string, ulong> hour)
    {
        var skip = d.Skipped; var o = new SortedDictionary<string, Value>(StringComparer.Ordinal);
        // Одинаковые имена портов и датчиков: берём худший.
        void Add(Value v) { if (!o.TryGetValue(v.Key, out var old) || (old.X ?? -1) < (v.X ?? -1)) o[v.Key] = v; }
        foreach (var p in r.Ports.Where(p => !skip.Contains(p.Name.ToLowerInvariant())))
        {
            if (d.Load > 0) Add(new("load/" + p.Name, $"Порт {p.Name}: загрузка", p.Up ? p.Load : 0, d.Load, " %"));
            if (d.Errors > 0) Add(new("err/" + p.Name, $"Порт {p.Name}: ошибок за час", hour.GetValueOrDefault(p.Name), d.Errors, ""));
        }
        if (d.Temp > 0) foreach (var s in r.Sensors) Add(new("temp/" + s.Name, $"Температура, {s.Name}", s.Value, d.Temp, " °C"));
        if (d.Cpu > 0 && r.Cpu != null) Add(new("cpu", "Процессор", r.Cpu, d.Cpu, " %"));
        return o.Values.ToList();
    }

    /// <summary>Превышение — две проверки подряд, чтобы не сообщать о коротком всплеске; возврат — ниже 90 % порога.</summary>
    public static List<Change> Evaluate(List<Value> values, IReadOnlyDictionary<string, string> active, Dictionary<string, int> strikes)
    {
        var o = new List<Change>(); var keys = values.Select(v => v.Key).ToHashSet();
        foreach (var v in values)
        {
            if (v.X is not { } x) continue;
            var text = $"{v.Label} {x.F(0)}{v.Unit}";
            if (active.ContainsKey(v.Key)) { if (x < v.Limit * 0.9) { o.Add(new(v.Key, false, text)); strikes.Remove(v.Key); } }
            else if (x >= v.Limit)
            {
                var n = strikes[v.Key] = strikes.GetValueOrDefault(v.Key) + 1;
                if (n >= Needed) { o.Add(new(v.Key, true, $"{text} (порог {v.Limit.F(0)}{v.Unit})")); strikes.Remove(v.Key); }
            }
            else strikes.Remove(v.Key);
        }
        foreach (var k in strikes.Keys.Where(k => !keys.Contains(k)).ToList()) strikes.Remove(k);
        return o;
    }

    static void Apply(Device d, List<Change> changes, List<string>? drop = null)
    {
        if (changes.Count == 0 && drop is not { Count: > 0 }) return;
        foreach (var k in drop ?? []) d.Active.Remove(k);
        foreach (var c in changes) if (c.Up) d.Active[c.Key] = c.Text; else d.Active.Remove(c.Key);
        Store();
        foreach (var (up, icon, head) in new[] { (true, "🟠", "Порог превышен: "), (false, "🟢", "Снова в норме: ") })
        {
            var l = changes.Where(c => c.Up == up).Select(c => c.Text).ToList();
            if (l.Count == 0) continue;
            var body = string.Join("\n", l.Take(10)) + (l.Count > 10 ? $"\nи ещё: {l.Count - 10}" : "");
            Notifier.Send(head + d.Title, body);
            Telegram.Note($"{icon} {head}{d.Title}\n{body}");
        }
    }

    // ---------- Опрос ----------

    public static async Task Check(Device d)
    {
        if (Split(d.Host) is not { } h || !BusyIds.Add(d.Id)) return;
        Changed?.Invoke();
        try
        {
            if (!Probes.TryGetValue(d.Id, out var p)) Probes[d.Id] = p = new SnmpProbe(h.Host, h.Port, d.Community, d.V2, d.V3);
            var (r, error) = await Task.Run<(SnmpProbe.Reading?, string?)>(() =>
            {
                try { return (p.Round(), null); }
                catch (SnmpException e) { return (null, e.Message); }
                catch (Exception e) { return (null, "Ошибка опроса: " + e.Message); }
            });
            // Пока шёл опрос, устройство могли изменить или удалить.
            if (Probes.GetValueOrDefault(d.Id) != p || !List.Contains(d)) return;
            if (!States.TryGetValue(d.Id, out var s)) States[d.Id] = s = new State();
            if (!Strikes.TryGetValue(d.Id, out var mark)) Strikes[d.Id] = mark = [];
            var quiet = Tools.QuietHours.Active;
            if (r == null)
            {
                s.Error = error;
                if (!quiet && !d.Active.ContainsKey(Silent) && (mark[Silent] = mark.GetValueOrDefault(Silent) + 1) >= Needed)
                {
                    mark.Remove(Silent);
                    Apply(d, [new(Silent, true, "Не отвечает по SNMP")]);
                }
            }
            else
            {
                var skip = d.Skipped;
                var top = r.Ports.Where(x => x.Up && x.Load != null && !skip.Contains(x.Name.ToLowerInvariant())).MaxBy(x => x.Load);
                States[d.Id] = new State { At = r.Time, Port = top != null ? (top.Name, top.Load!.Value) : null, Temp = r.Sensors.Count > 0 ? r.Sensors.Max(x => x.Value) : null, Cpu = r.Cpu, Measured = s.Measured || (s.At != null && s.Error == null) };
                if (!Errors.TryGetValue(d.Id, out var log)) Errors[d.Id] = log = [];
                log.RemoveAll(x => (r.Time - x.Time).TotalHours >= 1);
                log.AddRange(r.Ports.Where(x => x.Errors > 0).Select(x => (r.Time, x.Name, x.Errors)));
                if (!quiet)
                {
                    mark.Remove(Silent);
                    var v = Values(d, r, log.GroupBy(x => x.Port).ToDictionary(g => g.Key, g => g.Aggregate(0UL, (a, x) => a + x.Count)));
                    var changes = Evaluate(v, d.Active, mark);
                    if (d.Active.ContainsKey(Silent)) changes.Insert(0, new(Silent, false, "Отвечает по SNMP"));
                    // Порог выключили, порт исчез или попал в исключения: превышение больше не наше.
                    var keys = v.Select(x => x.Key).ToHashSet();
                    Apply(d, changes, d.Active.Keys.Where(k => k != Silent && !keys.Contains(k)).ToList());
                }
            }
            // Подозрение перепроверяем через минуту, не дожидаясь расписания.
            Next[d.Id] = DateTime.UtcNow.AddMinutes(mark.Count == 0 ? Every : 1);
        }
        finally { BusyIds.Remove(d.Id); Changed?.Invoke(); }
    }

    /// <summary>Идёт, пока работает программа, в том числе из трея.</summary>
    public static async void Start()
    {
        while (true)
        {
            var due = List.Where(d => d.On && DateTime.UtcNow >= Next.GetValueOrDefault(d.Id)).ToList();
            // Без сети виноваты не устройства.
            if (due.Count > 0 && await Task.Run(NetInfo.Gateway) != null) foreach (var d in due) _ = Check(d);
            await Task.Delay(TimeSpan.FromSeconds(10));
        }
    }
}
