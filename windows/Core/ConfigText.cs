using System.Text.RegularExpressions;

namespace SysAdminTool.Core;

/// <summary>Разбор и сравнение настроек сетевого оборудования.</summary>
public static class ConfigText
{
    /// <summary>Перевод строк, управляющие последовательности терминала и пробелы в конце строк — не настройки.</summary>
    public static string Clean(string s)
    {
        var l = Regex.Replace(s.Replace("\r\n", "\n").Replace("\r", ""), "\x1B\\[[0-9;?]*[A-Za-z]", "").Split('\n').Select(x => x.TrimEnd(' ', '\t', '\0')).ToList();
        int a = l.FindIndex(x => x.Length > 0), b = l.FindLastIndex(x => x.Length > 0);
        return a < 0 ? "" : string.Join('\n', l.GetRange(a, b - a + 1)) + "\n";
    }

    const RegexOptions Opt = RegexOptions.IgnoreCase | RegexOptions.CultureInvariant;

    /// <summary>Строки, которые меняются сами: время выгрузки, размер, поправка часов.</summary>
    static readonly Regex Volatile = new(@"\A(# .* by RouterOS|Building configuration|Current configuration ?:|! Last configuration change at|! NVRAM config last updated|!Time:|ntp clock-period|## Last commit:|#conf_file_ver=)", Opt);

    public static List<string> Lines(string s)
    {
        var l = s.Split('\n').ToList();
        if (l[^1].Length == 0) l.RemoveAt(l.Count - 1);
        l.RemoveAll(IsVolatile);
        return l;
    }

    public static bool IsVolatile(string s) => Volatile.IsMatch(s);

    static readonly Regex Refusal = new(@"\A\s*(% ?(invalid|unknown|incomplete|ambiguous|authorization|unrecognized)|bad command|syntax error|expected |error:|unknown action|command fail|.*(command )?not found\z|.*permission denied)", Opt);

    static string Cut(string s) => s.Length > 120 ? s[..120] : s;

    /// <summary>Вместо настроек пришёл отказ: такую копию сохранять нельзя.</summary>
    public static string? Problem(string text, bool custom)
    {
        var l = text.Split('\n').Select(x => x.Trim()).Where(x => x.Length > 0).ToList();
        if (l.Count == 0) return "устройство ничего не ответило";
        if (l.Take(3).FirstOrDefault(x => Refusal.IsMatch(x)) is { } e) return $"устройство отказало: {Cut(e)}";
        // Постраничный вывод обрывается на первой странице.
        if (l.Any(x => Regex.IsMatch(x, @"\A-+ ?\(?more.*-+\z", Opt))) return "устройство выводит настройки постранично: отключите это для пользователя";
        return !custom && l.Count < 3 ? $"ответ не похож на настройки: {Cut(l[0])}" : null;
    }

    /// <summary>Cisco и Huawei рвут связь сразу после вывода. Копия цела, если дошла последняя строка.</summary>
    public static bool Finished(string text) => text.TrimEnd().Split('\n')[^1].Trim() is "end" or "return";

    public enum Kind { Same, Add, Del, Gap }
    public sealed record Line(Kind Kind, string Text);

    /// <summary>Построчное сравнение: наибольшая общая подпоследовательность.</summary>
    public static List<Line> Diff(List<string> a, List<string> b)
    {
        int p = 0, q = 0;
        while (p < a.Count && p < b.Count && a[p] == b[p]) p++;
        while (q < a.Count - p && q < b.Count - p && a[^(q + 1)] == b[^(q + 1)]) q++;
        int n = a.Count - p - q, m = b.Count - p - q;
        var r = a.Take(p).Select(x => new Line(Kind.Same, x)).ToList();
        if (n > 0 && m > 0 && (long)n * m <= 9_000_000)
        {
            var t = new int[n + 1, m + 1];
            for (var i = n - 1; i >= 0; i--)
                for (var j = m - 1; j >= 0; j--) t[i, j] = a[p + i] == b[p + j] ? t[i + 1, j + 1] + 1 : Math.Max(t[i + 1, j], t[i, j + 1]);
            for (int i = 0, j = 0; i < n || j < m;)
                if (i < n && j < m && a[p + i] == b[p + j]) { r.Add(new(Kind.Same, a[p + i])); i++; j++; }
                else if (i < n && (j == m || t[i + 1, j] >= t[i, j + 1])) r.Add(new(Kind.Del, a[p + i++]));
                else r.Add(new(Kind.Add, b[p + j++]));
        }
        else { r.AddRange(a.Skip(p).Take(n).Select(x => new Line(Kind.Del, x))); r.AddRange(b.Skip(p).Take(m).Select(x => new Line(Kind.Add, x))); }
        r.AddRange(a.Skip(a.Count - q).Select(x => new Line(Kind.Same, x)));
        return r;
    }

    /// <summary>Изменения и по 3 строки вокруг, остальное свёрнуто.</summary>
    public static List<Line> Hunks(List<Line> d, int around = 3)
    {
        var keep = new bool[d.Count];
        for (var i = 0; i < d.Count; i++)
            if (d[i].Kind != Kind.Same)
                for (var k = Math.Max(0, i - around); k <= Math.Min(d.Count - 1, i + around); k++) keep[k] = true;
        var r = new List<Line>();
        var skipped = 0;
        void Gap() { if (skipped > 0) r.Add(new(Kind.Gap, $"… без изменений строк: {skipped}")); skipped = 0; }
        for (var i = 0; i < d.Count; i++) if (keep[i]) { Gap(); r.Add(d[i]); } else skipped++;
        if (r.Count > 0) Gap();
        return r;
    }

    public static (int Add, int Del) Counts(List<Line> d) => (d.Count(x => x.Kind == Kind.Add), d.Count(x => x.Kind == Kind.Del));
}
