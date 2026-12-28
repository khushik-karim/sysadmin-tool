namespace SysAdminTool.Core;

/// <summary>Что нашли в прошлый раз и какие замечания пользователь скрыл. Хранится только на этом компьютере.</summary>
public static class SecurityHistory
{
    public sealed class Item { public int Level; public string Title = ""; }
    /// <summary>Mac отличает устройство от чужого с тем же адресом: ноутбук бывает в разных сетях.</summary>
    public sealed class Side { public DateTime At; public string Mac = ""; public Dictionary<string, Item> Items = []; }
    /// <summary>Сеть и настройки запоминаются отдельно: их можно проверять по одному.</summary>
    public sealed class Host { public string Address = "", Name = ""; public Side? Net, Configs; }

    public sealed class Ignored
    {
        public string Host = "", Key = "", Title = "", Reason = "", Mac = ""; public DateTime Date;
        public bool Hides(string host, string mac, string key) => host == Host && key == Key && (IsConfig(key) || Same(mac, Mac));
        public static string Id(string host, string key) => host + " " + key;
    }

    public sealed record Fixed(string Host, string Name, string Title, int Level, string Key)
    {
        public string Device => Name.Length > 0 ? $"{Name} ({Host})" : Host;
        public string How => IsConfig(Key) ? "в новой копии настроек этого нет"
            : Key.StartsWith("s:") ? "эта строка больше не подходит"
            : Key.StartsWith("w:") ? "страница входа по http больше не открывается"
            : Key.EndsWith('!') ? "без пароля больше не отвечает" : "служба больше не отвечает";
    }

    /// <summary>Сравнение с прошлой проверкой. Устройства, которых сейчас нет в сети, сюда не попадают.</summary>
    public sealed class Diff
    {
        public DateTime Since; public List<Fixed> Fixed = []; public HashSet<string> Fresh = []; public int Same;
        public string Summary => $"Исправлено: {Fixed.Count} · Новых: {Fresh.Count} · Осталось: {Same}";
    }

    static bool Same(string a, string b) => a.Length == 0 || b.Length == 0 || a == b;
    public static bool IsConfig(string key) => key.StartsWith("c:", StringComparison.Ordinal);

    /// <summary>Сравнить и запомнить в hosts. net и configs — адреса, проверенные сейчас до конца. null — раньше их не проверяли.</summary>
    public static Diff? Update(List<Host> hosts, IEnumerable<(string Host, string Name, string Mac, List<SecurityFinding> Findings)> found, HashSet<string> net, HashSet<string> configs, HashSet<string> ignored, DateTime now)
    {
        var diff = new Diff(); var compared = false;
        foreach (var d in found)
        {
            var h = hosts.Find(x => x.Address == d.Host);
            if (h == null) hosts.Add(h = new Host { Address = d.Host });
            if (d.Name.Length > 0) h.Name = d.Name;
            foreach (var config in new[] { true, false })
            {
                if (!(config ? configs : net).Contains(d.Host)) continue;
                var cur = d.Findings.Where(f => IsConfig(f.Key) == config).DistinctBy(f => f.Key).ToDictionary(f => f.Key);
                if ((config ? h.Configs : h.Net) is { } old && (config || Same(old.Mac, d.Mac)))
                {
                    compared = true;
                    if (old.At > diff.Since) diff.Since = old.At;
                    // «Порт открыт» и «открыт без пароля» («!») — одна служба: ухудшение не «исправлено», улучшение не «новое».
                    diff.Fixed.AddRange(old.Items.Where(x => !cur.ContainsKey(x.Key) && !cur.ContainsKey(x.Key + "!")).OrderByDescending(x => x.Value.Level).ThenBy(x => x.Key, StringComparer.Ordinal)
                        .Select(x => new Fixed(d.Host, h.Name, x.Value.Title, x.Value.Level, x.Key)));
                    foreach (var k in cur.Keys.Where(k => !ignored.Contains(Ignored.Id(d.Host, k))))
                        if (old.Items.ContainsKey(k) || old.Items.ContainsKey(k + "!")) diff.Same++; else diff.Fresh.Add(Ignored.Id(d.Host, k));
                }
                var side = new Side { At = now, Mac = config ? "" : d.Mac, Items = cur.ToDictionary(x => x.Key, x => new Item { Level = x.Value.Level, Title = x.Value.Title }) };
                if (config) h.Configs = side; else h.Net = side;
            }
        }
        // Год не виденные устройства забываем.
        hosts.RemoveAll(h => (h.Net?.At ?? default) < now.AddDays(-365) && (h.Configs?.At ?? default) < now.AddDays(-365));
        return compared ? diff : null;
    }
}
