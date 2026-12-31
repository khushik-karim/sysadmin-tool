using System.Globalization;
using System.Text;
using SysAdminTool.Tools;

namespace SysAdminTool.Core;

/// <summary>
/// Список узлов мониторинга в CSV: одинаковый формат на macOS, Windows и Android.
/// Читает также простой список адресов (по одному в строке) и файлы, пересохранённые в Excel.
/// </summary>
public static class MonitorList
{
    public sealed record Row(MonitorTool.Kind Kind, string Address, int Port, string? Comment, string? Group, string? Parent, bool Paused = false,
        AlertRule? Rule = null);

    public const int MaxRows = 1000;
    public const int MaxBytes = 2_000_000;

    // ---------- Запись ----------

    public static byte[] Export(IEnumerable<Row> rows)
    {
        static string Q(string? s)
        {
            if (string.IsNullOrEmpty(s)) return "";
            return s.IndexOfAny([';', ',', '"', '\t', '\n']) >= 0 || s[0] is ' ' or '#' || s[^1] == ' ' ? "\"" + s.Replace("\"", "\"\"") + "\"" : s;
        }
        var sb = new StringBuilder("Тип;Адрес;Порт;Комментарий;Группа;Зависит от\r\n");
        foreach (var r in rows)
        {
            var kind = r.Kind switch { MonitorTool.Kind.Ping => "Ping", MonitorTool.Kind.Tcp => "TCP", _ => "HTTP" };
            sb.Append(string.Join(';', kind, Q(r.Address), r.Port > 0 ? r.Port.ToString(CultureInfo.InvariantCulture) : "", Q(r.Comment), Q(r.Group), Q(r.Parent))).Append("\r\n");
        }
        // BOM нужен Excel, чтобы узнать UTF-8.
        return [0xEF, 0xBB, 0xBF, .. Encoding.UTF8.GetBytes(sb.ToString())];
    }

    // ---------- Чтение ----------

    /// <summary>UTF-8, UTF-16 с меткой или Windows-1251 (так сохраняет русский Excel).</summary>
    static string Decode(byte[] d)
    {
        string s;
        if (d.Length >= 2 && d[0] == 0xFF && d[1] == 0xFE) s = Encoding.Unicode.GetString(d);
        else if (d.Length >= 2 && d[0] == 0xFE && d[1] == 0xFF) s = Encoding.BigEndianUnicode.GetString(d);
        else
        {
            try { s = new UTF8Encoding(false, true).GetString(d); }
            catch (ArgumentException)
            {
                Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
                s = Encoding.GetEncoding(1251).GetString(d);
            }
        }
        return s.TrimStart('\uFEFF').Replace("\r\n", "\n").Replace('\r', '\n');
    }

    /// <summary>Разбор CSV с кавычками: номер строки файла и ячейки.</summary>
    static List<(int Line, List<string> Cells)> Cells(string text)
    {
        // Разделитель — самый частый в первой непустой строке (вне кавычек).
        var counts = new Dictionary<char, int>();
        bool quoted = false, seen = false;
        foreach (var c in text)
        {
            if (c == '"') quoted = !quoted;
            if (!quoted)
            {
                if (c == '\n') { if (seen) break; continue; }
                counts[c] = counts.GetValueOrDefault(c) + 1;
            }
            if (c != ' ') seen = true;
        }
        var sep = ';';
        foreach (var c in new[] { ';', '\t', ',' })
            if (counts.GetValueOrDefault(c) > counts.GetValueOrDefault(sep)) sep = c;

        var result = new List<(int, List<string>)>();
        var row = new List<string>();
        var cell = new StringBuilder();
        int line = 1, start = 1;
        quoted = false;
        void EndCell() { row.Add(cell.ToString().Trim()); cell.Clear(); }
        void EndRow()
        {
            EndCell();
            if (row.Any(x => x.Length > 0)) result.Add((start, row));
            row = [];
        }
        for (var i = 0; i < text.Length; i++)
        {
            var c = text[i];
            if (c == '\n') line++;
            if (quoted)
            {
                if (c != '"') cell.Append(c);
                else if (i + 1 < text.Length && text[i + 1] == '"') { cell.Append(c); i++; }
                else quoted = false;
            }
            else if (c == '"' && string.IsNullOrWhiteSpace(cell.ToString())) { quoted = true; cell.Clear(); }
            else if (c == sep) EndCell();
            else if (c == '\n') { EndRow(); start = line; }
            else cell.Append(c);
        }
        EndRow();
        return result;
    }

    enum Column { Kind, Address, Port, Comment, Group, Parent }

    static Column? Name(string s) => s.ToLowerInvariant() switch
    {
        "тип" or "type" or "проверка" => Column.Kind,
        "адрес" or "address" or "host" or "ip" or "узел" => Column.Address,
        "порт" or "port" => Column.Port,
        "комментарий" or "comment" or "описание" or "имя" or "name" => Column.Comment,
        "группа" or "group" => Column.Group,
        "зависит от" or "depends on" or "parent" => Column.Parent,
        _ => null,
    };

    static MonitorTool.Kind? KindOf(string s) => s.ToLowerInvariant() switch
    {
        "ping" or "icmp" => MonitorTool.Kind.Ping,
        "tcp" or "tcp-порт" => MonitorTool.Kind.Tcp,
        "http" or "https" or "http(s)" => MonitorTool.Kind.Http,
        _ => null,
    };

    public static (List<Row> Rows, List<string> Errors) Parse(byte[] data)
    {
        var rows = new List<Row>();
        var errors = new List<string>();
        if (data.Length > MaxBytes) { errors.Add("Файл слишком большой для списка узлов"); return (rows, errors); }
        var table = Cells(Decode(data)).Where(r => !r.Cells[0].StartsWith('#')).ToList();
        if (table.Count == 0) return (rows, errors);
        Column?[]? header = null;
        if (table[0].Cells.Any(c => Name(c) == Column.Address))
        {
            header = table[0].Cells.Select(Name).ToArray();
            table.RemoveAt(0);
        }
        foreach (var (line, cells) in table)
        {
            if (rows.Count >= MaxRows) { errors.Add($"Строка {line} и далее: больше {MaxRows} узлов не загружается"); break; }
            // Без заголовка: «тип, адрес, порт, комментарий, группа» или «адрес, комментарий, группа».
            Column?[] columns = header ?? (KindOf(cells[0]) != null
                ? [Column.Kind, Column.Address, Column.Port, Column.Comment, Column.Group, Column.Parent] : [Column.Address, Column.Comment, Column.Group]);
            var v = new Dictionary<Column, string>();
            foreach (var (col, s) in columns.Zip(cells))
                if (col is { } known && s.Length > 0) v.TryAdd(known, s);
            void Fail(string s) => errors.Add($"Строка {line}: {s}");

            if (!v.TryGetValue(Column.Address, out var address)) { Fail("нет адреса"); continue; }
            var portText = v.GetValueOrDefault(Column.Port);
            // «узел:порт» — ровно одно двоеточие и цифры после него (не IPv6).
            var parts = address.Split(':');
            var hostPort = parts.Length == 2 && parts[0].Length > 0 && parts[1].Length > 0 && parts[1].All(char.IsAsciiDigit);
            MonitorTool.Kind kind;
            if (v.TryGetValue(Column.Kind, out var t))
            {
                if (KindOf(t) is not { } k) { Fail($"неизвестный тип «{(t.Length > 30 ? t[..30] : t)}»"); continue; }
                kind = k;
            }
            else kind = address.Contains("://") ? MonitorTool.Kind.Http : hostPort || portText != null ? MonitorTool.Kind.Tcp : MonitorTool.Kind.Ping;
            if (kind == MonitorTool.Kind.Tcp && portText == null && hostPort) (address, portText) = (parts[0], parts[1]);
            var port = kind == MonitorTool.Kind.Tcp && int.TryParse(portText, NumberStyles.None, CultureInfo.InvariantCulture, out var n) ? n : 0;
            if (MonitorTool.Problem(kind, address, port) is { } problem) { Fail(problem); continue; }
            if (kind != MonitorTool.Kind.Http) address = Validator.Host(address)!;
            rows.Add(new Row(kind, address, port, MonitorTool.Target.Clean(v.GetValueOrDefault(Column.Comment)), MonitorTool.Target.CleanGroup(v.GetValueOrDefault(Column.Group)), v.GetValueOrDefault(Column.Parent)));
        }
        return (rows, errors);
    }

    /// <summary>Итог загрузки для пользователя.</summary>
    public static string Summary(int added, int updated, int same, int lost, List<string> errors)
    {
        if (added + updated + same == 0 && errors.Count == 0) return "В файле нет узлов.";
        var s = new List<string> { $"Добавлено: {added}" };
        if (updated > 0) s.Add($"Обновлены комментарий, группа или зависимость: {updated}");
        if (same > 0) s.Add($"Уже были в списке: {same}");
        if (lost > 0) s.Add($"Не найден узел из столбца «Зависит от»: {lost}");
        if (errors.Count > 0)
        {
            s.Add($"Пропущено: {errors.Count}");
            s.AddRange(errors.Take(5));
            if (errors.Count > 5) s.Add($"…и ещё {errors.Count - 5}");
        }
        return string.Join('\n', s);
    }
}
