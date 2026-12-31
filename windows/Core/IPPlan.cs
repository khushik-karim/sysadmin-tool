using System.Text.Json.Serialization;

namespace SysAdminTool.Core;

/// <summary>План адресов: кто на каком IP отвечал, какие адреса закреплены и какие свободны. Записи хранятся по IP.</summary>
public static class IPPlan
{
    public sealed record Entry(string Ip)
    {
        /// <summary>Адрес закреплён: его не предлагаем как свободный.</summary>
        public bool Reserved { get; init; }
        public string? Name { get; init; }
        public string? Note { get; init; }
        /// <summary>MAC устройства, за которым закреплён адрес.</summary>
        public string? Owner { get; init; }
        /// <summary>Кто отвечал последним и когда.</summary>
        public string? Mac { get; init; }
        public string? Host { get; init; }
        public DateTime? Last { get; init; }
        [JsonIgnore] public bool IsEmpty => !Reserved && Name == null && Note == null && Owner == null && Last == null;
        /// <summary>Закреплён за одним устройством, а отвечает другое.</summary>
        [JsonIgnore] public bool Conflict => Owner != null && Mac != null && Owner != Mac;
    }

    /// <summary>Диапазон, который раздаёт DHCP-сервер.</summary>
    public sealed record Pool(string Subnet, string From, string To);

    public sealed record Net(long Base, int Prefix)
    {
        public long Top => Base | (~IPv4.Mask(Prefix) & 0xFFFFFFFFL);
        public string Key => $"{IPv4.Str(Base)}/{Prefix}";
    }

    public enum State { Online, Offline, Stale, Reserved, Free, Service }
    public static readonly string[] Filters = ["Все", "Заняты", "Свободны", "Резерв", "Давно молчат"];

    public sealed record Row(long Address, State State, Entry? Entry, string Name, bool Dhcp)
    {
        public string Ip => IPv4.Str(Address);
        public bool Busy => State is State.Online or State.Offline or State.Stale;
        public bool Reserved => Entry?.Reserved == true;
        public bool Conflict => Entry?.Conflict == true;
        public bool Passes(int filter) => filter switch { 1 => Busy, 2 => State == State.Free, 3 => Reserved, 4 => State == State.Stale, _ => true };
    }

    public const int StaleDays = 30, MaxEntries = 5000;

    static readonly Dictionary<string, Entry> Map = Prefs.List<Entry>("ipplan.entries").Where(e => e.Ip != null).DistinctBy(e => e.Ip).ToDictionary(e => e.Ip);
    static readonly List<Pool> PoolList = Prefs.List<Pool>("ipplan.pools");

    public static event Action? Changed;
    public static IReadOnlyCollection<Entry> Entries => Map.Values;
    public static IReadOnlyList<Pool> Pools => PoolList;
    public static string Subnet { get => Prefs.String("ipplan.subnet") ?? ""; set => Prefs.SetString("ipplan.subnet", value); }

    static void Store() { Prefs.SetList("ipplan.entries", Map.Values.ToList()); Changed?.Invoke(); }

    public static string Title(State s) => s switch
    {
        State.Online => "в сети", State.Offline => "сейчас не в сети", State.Stale => "давно не отвечал", State.Reserved => "в резерве", State.Free => "свободен", _ => "служебный",
    };

    // ---------- Подсеть ----------

    public static Net? Parse(string? s)
    {
        var p = (s ?? "").Trim().Split('/');
        if (p.Length != 2 || IPv4.Parse(p[0]) is not { } ip || !int.TryParse(p[1], System.Globalization.NumberStyles.None, null, out var n) || n is < 22 or > 30) return null;
        return new(ip & IPv4.Mask(n), n);
    }

    public static Pool? CheckedPool(string? subnet, string? from, string? to) =>
        Parse(subnet) is { } n && IPv4.Parse(from ?? "") is { } a && IPv4.Parse(to ?? "") is { } b && a <= b && a > n.Base && b < n.Top ? new(n.Key, IPv4.Str(a), IPv4.Str(b)) : null;

    public static (long From, long To)? PoolOf(Net n) =>
        PoolList.Find(p => p.Subnet == n.Key) is { } p && IPv4.Parse(p.From) is { } a && IPv4.Parse(p.To) is { } b && a <= b ? (a, b) : null;

    /// <summary>Текст ошибки или null. Пустые поля убирают диапазон.</summary>
    public static string? SetPool(Net n, string from, string to)
    {
        Pool? p = null;
        if (from.Trim().Length + to.Trim().Length > 0 && (p = CheckedPool(n.Key, from, to)) == null) return $"Укажите первый и последний адрес DHCP из подсети {n.Key}";
        PoolList.RemoveAll(x => x.Subnet == n.Key);
        if (p != null) PoolList.Add(p);
        Prefs.SetList("ipplan.pools", PoolList);
        Changed?.Invoke();
        return null;
    }

    // ---------- Состояние ----------

    public static State StateOf(long a, Net n, Entry? e, bool live, DateTime now) =>
        a == n.Base || a == n.Top ? State.Service : live ? State.Online
        : e?.Last is { } t ? (now - t).TotalDays > StaleDays ? State.Stale : State.Offline
        : e?.Reserved == true ? State.Reserved : State.Free;

    public static List<Row> Rows(Net n, IReadOnlySet<string> live, Func<string?, string?> label)
    {
        var pool = PoolOf(n); var now = DateTime.Now;
        var rows = new List<Row>();
        for (var a = n.Base; a <= n.Top; a++)
        {
            var ip = IPv4.Str(a); var e = Map.GetValueOrDefault(ip);
            rows.Add(new(a, StateOf(a, n, e, live.Contains(ip), now), e, e?.Name ?? label(e?.Mac) ?? e?.Host ?? "", pool is { } p && a >= p.From && a <= p.To));
        }
        return rows;
    }

    /// <summary>Первый свободный адрес вне диапазона DHCP: его роутер никому не выдаст.</summary>
    public static Row? FirstFree(IEnumerable<Row> rows) => rows.FirstOrDefault(r => r.State == State.Free && !r.Dhcp);

    /// <summary>Свободные адреса подряд: «192.168.1.5 – 192.168.1.19».</summary>
    public static List<(string Text, int Count)> FreeRanges(IEnumerable<Row> rows)
    {
        var l = new List<(long A, long B)>();
        foreach (var r in rows.Where(r => r.State == State.Free && !r.Dhcp))
            if (l.Count > 0 && l[^1].B + 1 == r.Address) l[^1] = (l[^1].A, r.Address); else l.Add((r.Address, r.Address));
        return l.Select(x => (x.A == x.B ? IPv4.Str(x.A) : $"{IPv4.Str(x.A)} – {IPv4.Str(x.B)}", (int)(x.B - x.A) + 1)).ToList();
    }

    // ---------- Изменения ----------

    /// <summary>Ответившие адреса после сканирования LAN.</summary>
    public static void Observe(IEnumerable<(string Ip, string? Mac, string? Host)> list)
    {
        var now = DateTime.Now; var any = false;
        foreach (var (ip, m, host) in list)
        {
            if (IPv4.Parse(ip) == null) continue;
            any = true;
            var e = Map.GetValueOrDefault(ip) ?? new Entry(ip);
            // Адрес перешёл к другому устройству: старое имя из сети к нему не относится.
            if (Backup.Mac(m) is { } mac && mac != e.Mac) e = e with { Mac = mac, Host = null };
            Map[ip] = e with { Host = string.IsNullOrEmpty(host) ? e.Host : Cut(host, 200), Last = now };
        }
        if (!any) return;
        if (Map.Count > MaxEntries)
            foreach (var e in Map.Values.Where(e => !e.Reserved && e.Name == null && e.Note == null).OrderBy(e => e.Last ?? DateTime.MinValue).Take(Map.Count - MaxEntries).ToList()) Map.Remove(e.Ip);
        Store();
    }

    static string? Cut(string? s, int max) { var t = (s ?? "").Trim(); return t.Length == 0 ? null : t.Length > max ? t[..max] : t; }

    /// <summary>Текст ошибки или null.</summary>
    public static string? Save(string ip, bool reserved, string? name, string? note, string? owner)
    {
        var mac = Backup.Mac((owner ?? "").Trim());
        if (!string.IsNullOrWhiteSpace(owner) && mac == null) return "MAC-адрес выглядит так: aa:bb:cc:dd:ee:ff";
        var e = (Map.GetValueOrDefault(ip) ?? new Entry(ip)) with { Reserved = reserved, Name = Cut(name, 80), Note = Cut(note, 500), Owner = reserved ? mac : null };
        if (e.IsEmpty) Map.Remove(ip); else Map[ip] = e;
        Store();
        return null;
    }

    /// <summary>Забыть всё об адресе: он снова свободен, пока кто-нибудь не ответит.</summary>
    public static void Forget(string ip) { Map.Remove(ip); Store(); }

    public static string Merge(List<Entry> list, List<Pool> dhcp)
    {
        int added = 0, updated = 0, same = 0;
        foreach (var n in list)
        {
            if (!Map.TryGetValue(n.Ip, out var was)) { Map[n.Ip] = n; added++; continue; }
            var e = was with { Reserved = was.Reserved || n.Reserved, Name = n.Name ?? was.Name, Note = n.Note ?? was.Note, Owner = n.Owner ?? was.Owner };
            if (n.Last is { } t && t > (e.Last ?? DateTime.MinValue)) e = e with { Last = t, Mac = n.Mac ?? e.Mac, Host = n.Host ?? e.Host };
            if (e == was) same++; else { Map[n.Ip] = e; updated++; }
        }
        foreach (var p in dhcp) { PoolList.RemoveAll(x => x.Subnet == p.Subnet); PoolList.Add(p); }
        if (dhcp.Count > 0) Prefs.SetList("ipplan.pools", PoolList);
        Store();
        return Backup.Summary(added, updated, same);
    }

    public static RichReport Report(Net n, List<Row> rows)
    {
        var r = new RichReport($"Подсеть {n.Key}");
        var stale = rows.Count(x => x.State == State.Stale);
        r.Metrics(new RMetric("Заняты", $"{rows.Count(x => x.Busy)}"), new RMetric("Свободны", $"{rows.Count(x => x.State == State.Free)}", RTone.Good),
            new RMetric("В резерве", $"{rows.Count(x => x.Reserved)}"), new RMetric("Давно молчат", $"{stale}", stale > 0 ? RTone.Warn : RTone.Muted));
        if (PoolOf(n) is { } p) r.Text($"Диапазон DHCP: {IPv4.Str(p.From)} – {IPv4.Str(p.To)}");
        var used = rows.Where(x => x.Entry != null).ToList();
        if (used.Count > 0)
            r.Table(["IP", "Состояние", "Имя", "MAC", "Последний ответ", "Заметка"], used.Select(x => new[]
            {
                R.C(x.Ip, mono: true),
                R.C(Title(x.State) + (x.Reserved && x.State != State.Reserved ? ", в резерве" : "") + (x.Conflict ? ", чужое устройство" : ""),
                    x.Conflict ? RTone.Bad : x.State == State.Stale ? RTone.Warn : x.State == State.Online ? RTone.Good : RTone.Plain),
                R.C(x.Name), R.C(x.Entry!.Mac ?? x.Entry.Owner ?? "", mono: true), R.C(x.Entry.Last is { } t ? Fmt.DateTimeShort(t) : "—"), R.C(x.Entry.Note ?? ""),
            }));
        var free = FreeRanges(rows);
        if (free.Count > 0)
        {
            r.Heading("Свободные адреса", PoolOf(n) == null ? null : "вне диапазона DHCP");
            r.Table(["Адреса", ">Сколько"], free.Select(f => new[] { R.C(f.Text, mono: true), R.C($"{f.Count}") }));
        }
        return r;
    }
}
