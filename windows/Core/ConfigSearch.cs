namespace SysAdminTool.Core;

/// <summary>Поиск по настройкам и сравнение двух устройств. Строка помнит раздел, в котором стоит.</summary>
public static class ConfigSearch
{
    public sealed record Entry(int N, string Section, string Text);

    /// <summary>Тип по настройкам устройства; для «своей команды» — по тексту.</summary>
    public static string Kind(string kind, string text) => kind == "custom" ? SecurityConfig.Detect(text, SecurityRules.Shared) ?? "" : kind;

    public static List<Entry> Entries(string kind, string text)
    {
        var src = text.Split('\n').Select(l => l.Trim()).ToArray(); var o = new List<Entry>();
        if (kind == "openwrt")
        {
            string package = "", block = "";
            for (var i = 0; i < src.Length; i++)
            {
                var t = src[i];
                if (t.Length == 0) continue;
                if (t.StartsWith("package ")) { package = t[8..]; block = ""; o.Add(new(i + 1, "", t)); }
                else if (t.StartsWith("config ")) { block = t; o.Add(new(i + 1, package, t)); }
                else o.Add(new(i + 1, block.Length == 0 ? package : package + " | " + block, t));
            }
            return o;
        }
        foreach (var l in SecurityConfig.Flatten(kind, text))
        {
            string section = "", t = l.Text;
            if (kind == "mikrotik")
            {
                if (l.Text[0] != '#' && l.Text.IndexOf(" | ", StringComparison.Ordinal) is >= 0 and var p) { section = l.Text[..p]; t = l.Text[(p + 3)..]; }
            }
            else if (kind is "cisco" or "huawei" or "fortigate")
            {
                t = src[l.N - 1];
                if (l.Text.Length > t.Length + 3) section = l.Text[..^(t.Length + 3)];
            }
            o.Add(new(l.N, section, t));
        }
        return o;
    }

    /// <summary>word — целиком: 192.168.1.1 не находит 192.168.1.10.</summary>
    public static List<Entry> Find(string query, bool word, List<Entry> list)
    {
        var q = query.Trim();
        if (q.Length == 0) return [];
        static bool Part(string s, int i) => i >= 0 && i < s.Length && (char.IsLetterOrDigit(s[i]) || s[i] == '_');
        return list.Where(e =>
        {
            for (var i = e.Text.IndexOf(q, StringComparison.OrdinalIgnoreCase); i >= 0; i = i + 1 < e.Text.Length ? e.Text.IndexOf(q, i + 1, StringComparison.OrdinalIgnoreCase) : -1)
                if (!word || !Part(e.Text, i - 1) && !Part(e.Text, i + q.Length)) return true;
            return false;
        }).ToList();
    }

    /// <summary>Чем отличаются два устройства: порядок строк не важен, строки собраны по разделам.</summary>
    public static (List<ConfigText.Line> Lines, int Same, int OnlyA, int OnlyB) Compare(List<Entry> first, List<Entry> second)
    {
        static List<Entry> Useful(List<Entry> l) => l.Where(e => e.Text[0] != '#' && !ConfigText.IsVolatile(e.Text)).ToList();
        static List<Entry> Rest(List<Entry> l, List<Entry> other)
        {
            var left = other.GroupBy(e => (e.Section, e.Text)).ToDictionary(g => g.Key, g => g.Count());
            return l.Where(e => { var k = (e.Section, e.Text); if (left.GetValueOrDefault(k) == 0) return true; left[k]--; return false; }).ToList();
        }
        List<Entry> a = Useful(first), b = Useful(second), x = Rest(a, b), y = Rest(b, a);
        ILookup<string, string> gx = x.ToLookup(e => e.Section, e => e.Text), gy = y.ToLookup(e => e.Section, e => e.Text);
        var lines = new List<ConfigText.Line>();
        foreach (var s in x.Concat(y).Select(e => e.Section).Distinct())
        {
            lines.Add(new(ConfigText.Kind.Gap, s.Length == 0 ? "общие строки" : s));
            lines.AddRange(gx[s].Select(t => new ConfigText.Line(ConfigText.Kind.Del, t)));
            lines.AddRange(gy[s].Select(t => new ConfigText.Line(ConfigText.Kind.Add, t)));
        }
        return (lines, a.Count - x.Count, x.Count, y.Count);
    }
}
