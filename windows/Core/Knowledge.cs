using System.Text.Json;

namespace SysAdminTool.Core;

/// <summary>База знаний по стандартам сети. Статьи общие для трёх систем: Resources/knowledge/knowledge.json.</summary>
public sealed class Knowledge
{
    /// <summary>Часть статьи: рисунок, заголовок, текст, важное, список или таблица.</summary>
    public sealed record Block(string? Pic, string? Alt, string? H, string? Text, string? Note, string[]? List, string[]? Head, string[][]? Rows);
    public sealed record Article(string Id, string Title, string Summary, string Tags, string[] Refs, Block[] Blocks);
    public sealed record Section(string Title, Article[] Articles);
    /// <summary>Найденная статья и место в ней.</summary>
    public sealed record Hit(Article Article, string Place);

    public Section[] Sections { get; init; } = [];

    static Knowledge? _shared;
    public static Knowledge Shared => _shared ??= Load();
    static Knowledge Load()
    {
        using var s = typeof(Knowledge).Assembly.GetManifestResourceStream("knowledge.json")!;
        return JsonSerializer.Deserialize<Knowledge>(s, new JsonSerializerOptions { PropertyNameCaseInsensitive = true })!;
    }

    /// <summary>Рисунок к статье: есть светлый и тёмный.</summary>
    public static byte[]? Picture(string name, bool dark)
    {
        using var s = typeof(Knowledge).Assembly.GetManifestResourceStream($"pics/{name}{(dark ? "-dark" : "")}.png");
        if (s == null) return null;
        using var m = new MemoryStream(); s.CopyTo(m); return m.ToArray();
    }

    public IEnumerable<Article> Articles => Sections.SelectMany(s => s.Articles);

    static string Fold(string s) => s.ToLowerInvariant().Replace('ё', 'е');
    public static string[] Words(string? q) => Fold(q ?? "").Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);

    /// <summary>Все слова есть в тексте. Число ищется целиком: 22 не найдёт 220.</summary>
    public static bool Has(string text, string[] words)
    {
        var t = Fold(text);
        return words.All(w =>
        {
            if (!w.All(char.IsAsciiDigit)) return t.Contains(w, StringComparison.Ordinal);
            for (var i = t.IndexOf(w, StringComparison.Ordinal); i >= 0; i = t.IndexOf(w, i + 1, StringComparison.Ordinal))
                if ((i == 0 || !char.IsDigit(t[i - 1])) && (i + w.Length == t.Length || !char.IsDigit(t[i + w.Length]))) return true;
            return false;
        });
    }

    /// <summary>Сначала совпадения в названии, затем в одной строке, затем в ключевых словах и во всей статье.</summary>
    public List<Hit> Find(string? q)
    {
        var w = Words(q);
        if (w.Length == 0) return [];
        var o = new List<(int Rank, Hit Hit)>();
        foreach (var a in Articles)
        {
            var parts = a.Blocks.SelectMany(b => new[] { b.H, b.Text, b.Note }.OfType<string>().Concat(b.List ?? []).Concat((b.Rows ?? []).Select(r => string.Join(" · ", r)))).ToList();
            var place = parts.Find(p => Has(p, w));
            var rank = Has(a.Title, w) ? 0 : place != null ? 1 : Has(a.Tags + " " + a.Summary, w) ? 2
                : Has(string.Join("\n", new[] { a.Title, a.Tags, a.Summary }.Concat(parts).Concat(a.Refs).Concat(a.Blocks.SelectMany(b => b.Head ?? []))), w) ? 3 : -1;
            if (rank >= 0) o.Add((rank, new Hit(a, place ?? a.Summary)));
        }
        return o.OrderBy(x => x.Rank).Select(x => x.Hit).ToList();
    }

    /// <summary>Ссылка на текст RFC; у остальных источников открытых страниц нет.</summary>
    public static string? Link(string source) => source.StartsWith("RFC ", StringComparison.Ordinal) && int.TryParse(source.AsSpan(4), out var n) ? $"https://www.rfc-editor.org/rfc/rfc{n}" : null;

    /// <summary>Ширина столбцов: по длине текста, а если не помещаются — пропорционально ей.</summary>
    public static double[] Widths(Block b, double total, double ch, int cap)
    {
        const double pad = 24;
        string[] head = b.Head ?? []; var rows = b.Rows ?? [];
        var word = head.Select((h, i) => rows.Select(r => r[i]).Prepend(h).SelectMany(s => s.Split(' ')).Max(s => s.Length)).ToArray();
        var full = head.Select((h, i) => rows.Select(r => r[i].Length).Prepend(h.Length).Max()).ToArray();
        var want = full.Select((f, i) => Math.Max(Math.Min(f, cap), word[i]) * ch + pad).ToArray();
        var sum = want.Sum();
        if (sum <= total) // лишнее место — тем, чей текст не поместился целиком, иначе последнему
        {
            var need = full.Select((f, i) => Math.Max(0, f * ch + pad - want[i])).ToArray(); double all = need.Sum(), free = total - sum;
            return want.Select((x, i) => all == 0 ? i == want.Length - 1 ? x + free : x : x + need[i] / all * free).ToArray();
        }
        // Самое длинное слово должно поместиться, остальное делим.
        var least = word.Select(x => x * ch + pad).ToArray(); var floor = least.Sum();
        if (floor >= total) return least.Select(x => x / floor * total).ToArray();
        var extra = want.Select((x, i) => x - least[i]).ToArray(); var sumExtra = extra.Sum();
        return least.Select((x, i) => x + extra[i] / sumExtra * (total - floor)).ToArray();
    }
}
