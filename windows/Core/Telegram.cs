using System.Net.Http;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Text;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using SysAdminTool.Tools;

namespace SysAdminTool.Core;

/// <summary>
/// Сообщения о падениях и восстановлениях через собственного бота пользователя. Работает в потоке интерфейса.
/// Недоставленное хранится и отправляется, когда появится связь: интернет часто падает вместе с узлами.
/// </summary>
public static class Telegram
{
    public sealed class Item { public string Text = ""; public DateTime Date;
        /// <summary>Не ждать конца тихих часов.</summary>
        public bool Urgent;
        /// <summary>Не раньше этого времени: часы из правила узла.</summary>
        public DateTime? After;
        internal bool Ready(DateTime now, bool quiet) => (After ?? now) <= now && (!quiet || Urgent);
        internal bool Expired(DateTime now) => (now - (After > Date ? After.Value : Date)).TotalHours > 24;
    }
    sealed record Failure(string Text, double? RetryAfter = null, string? NewChat = null);

    static readonly HttpClient Client = new() { Timeout = TimeSpan.FromSeconds(20) };
    static List<Item>? _queue;
    static List<Item> Queue => _queue ??= Prefs.List<Item>("telegram.queue");
    static CancellationTokenSource? _worker;
    /// <summary>Отправлять пока нечего: ждём нужных часов.</summary>
    static bool _idle;
    static string? _token;

    /// <summary>Изменилось состояние (для окна настроек).</summary>
    public static event Action? Changed;
    public static string? Status { get; private set; }
    public static bool Failed { get; private set; }

    public static bool On
    {
        get => Prefs.Bool("telegram.on");
        set { Prefs.SetBool("telegram.on", value); Restart(); }
    }
    public static string Token
    {
        get => _token ??= Secret.Unprotect(Prefs.String("telegram.token") ?? "");
        set { var v = value.Trim(); if (v == Token) return; _token = v; Prefs.SetString("telegram.token", Secret.Protect(v)); Restart(); }
    }
    public static string Chat
    {
        get => Prefs.String("telegram.chat") ?? "";
        set { var v = value.Trim(); if (v == Chat) return; Prefs.SetString("telegram.chat", v); Restart(); }
    }

    // Токен попадает в адрес запроса, поэтому лишних символов в нём быть не должно.
    static bool TokenOk => Regex.IsMatch(Token, @"\A[0-9]{3,20}:[A-Za-z0-9_-]{20,100}\z");
    static bool ChatOk => Regex.IsMatch(Chat, @"\A(-?[0-9]{1,20}|@[A-Za-z0-9_]{4,40})\z");

    // ---------- Тексты ----------

    static string Time(DateTime d) => d.ToString("dd.MM HH:mm", System.Globalization.CultureInfo.InvariantCulture);

    public static void Down(MonitorTool.Outage o, string? group, int behind, AlertRule rule) =>
        Send(Head("🔴 Недоступен", o, group) + $"\nПричина: {o.Reason}\nНачало: {Time(o.Start)}" + (behind > 0 ? $"\nЗа ним недоступны ещё узлы: {behind}" : ""), rule);

    public static void Up(MonitorTool.Outage o, string? group, AlertRule rule) =>
        Send(Head("🟢 Снова доступен", o, group) + $"\nНе работал: {o.DurationText} ({Time(o.Start)} – {Time(o.End ?? DateTime.Now)})", rule);

    /// <summary>Готовый текст: скорость LAN до агента упала или восстановилась.</summary>
    public static void Note(string text, AlertRule? rule = null) => Send(text, rule);

    static string Head(string title, MonitorTool.Outage o, string? group) =>
        $"{title}: {o.Label}" + (o.Comment is { } c ? $"\nКомментарий: {c}" : "") + (group is { } g ? $"\nГруппа: {g}" : "");

    // ---------- Очередь ----------

    static void Send(string text, AlertRule? rule = null)
    {
        if (rule is { ToTelegram: false }) return;
        if (!On || !TokenOk || !ChatOk) return;
        Queue.Add(new Item { Text = text.Length > 3400 ? text[..3400] : text, Date = DateTime.Now, Urgent = rule?.Always == true, After = rule?.NextOpen(DateTime.Now) });
        SaveQueue();
        // Очередь могла ждать конца тихих часов, а это сообщение не ждёт.
        if (rule?.Always == true && _idle) { _worker?.Cancel(); _worker = null; }
        Resume();
    }

    static void SaveQueue() => Prefs.SetList("telegram.queue", Queue);

    /// <summary>Настройки изменились: повторить сразу, а не после долгой паузы.</summary>
    static void Restart()
    {
        _worker?.Cancel();
        _worker = null;
        if (!On && Queue.Count > 0) { Queue.Clear(); SaveQueue(); }
        Resume();
    }

    public static async void Resume()
    {
        if (_worker != null || !On || !TokenOk || !ChatOk || Queue.Count == 0) return;
        var cts = _worker = new CancellationTokenSource();
        // Небольшая пауза собирает падения одной проверки в одно сообщение.
        double wait = 3, backoff = 15;
        _idle = false;
        while (Queue.Count > 0)
        {
            try { await Task.Delay(TimeSpan.FromSeconds(wait), cts.Token); } catch (OperationCanceledException) { return; }
            var now = DateTime.Now;
            Queue.RemoveAll(q => q.Expired(now));
            if (Queue.Count > 200) Queue.RemoveRange(0, Queue.Count - 200);
            if (Queue.Count == 0) break;
            var pick = new List<Item>();
            var length = 0;
            var quiet = QuietHours.Active;
            foreach (var q in Queue.Where(q => q.Ready(now, quiet)))
            {
                length += q.Text.Length + 2;
                if (pick.Count > 0 && length > 3500) break;
                pick.Add(q);
            }
            _idle = pick.Count == 0;
            if (_idle) { wait = 30; continue; }
            var (_, f) = await Call("sendMessage", new JsonObject
            {
                ["chat_id"] = Chat, ["text"] = string.Join("\n\n", pick.Select(q => q.Text)),
                ["link_preview_options"] = new JsonObject { ["is_disabled"] = true },
            });
            if (cts.IsCancellationRequested) return;
            if (f == null)
            {
                Queue.RemoveAll(pick.Contains);
                SaveQueue();
                Show($"Последнее сообщение доставлено в {Time(DateTime.Now)}", false);
                wait = 1.5; backoff = 15;
            }
            else
            {
                Show($"{f.Text}. Ждут отправки: {Queue.Count}", true);
                if (f.NewChat != null) { SaveQueue(); Chat = f.NewChat; return; }
                wait = f.RetryAfter ?? backoff;
                backoff = Math.Min(backoff * 2, 300);
            }
        }
        SaveQueue();
        _worker = null;
    }

    static void Show(string? s, bool bad) { Status = s; Failed = bad; Changed?.Invoke(); }

    // ---------- Настройка ----------

    const string BadToken = "Токен выглядит так: 123456789:ABC… Его выдаёт @BotFather";

    public static async Task Test()
    {
        if (!TokenOk) { Show(BadToken, true); return; }
        if (!ChatOk) { Show("Укажите чат: нажмите «Найти чат» или введите его номер", true); return; }
        var (_, f) = await Call("sendMessage", new JsonObject { ["chat_id"] = Chat, ["text"] = "✅ SysAdmin Tool: сообщения о падении узлов будут приходить сюда." });
        if (f == null) Show("Проверочное сообщение отправлено", false);
        else if (f.NewChat != null) { Chat = f.NewChat; Show("Номер группы изменился и обновлён. Повторите проверку", true); }
        else Show(f.Text, true);
    }

    /// <summary>Чаты, из которых боту недавно писали. Единственный подставляется сразу.</summary>
    public static async Task<List<(string Id, string Title)>> FindChats()
    {
        var list = new List<(string Id, string Title)>();
        if (!TokenOk) { Show(BadToken, true); return list; }
        var (result, f) = await Call("getUpdates", new JsonObject { ["timeout"] = 0 });
        if (f != null) { Show(f.Text, true); return list; }
        try
        {
            foreach (var u in (result as JsonArray ?? []).Reverse())
                foreach (var k in new[] { "message", "edited_message", "channel_post", "my_chat_member" })
                {
                    if (u?[k]?["chat"] is not JsonObject c || c["id"] is not { } idNode) continue;
                    var id = idNode.GetValue<long>().ToString();
                    var name = string.Join(" ", new[] { (string?)c["first_name"], (string?)c["last_name"] }.Where(x => !string.IsNullOrEmpty(x)));
                    var title = (string?)c["title"] ?? (name.Length > 0 ? name : (string?)c["username"] ?? id);
                    if (list.All(x => x.Id != id)) list.Add((id, title));
                }
        }
        catch { Show("Непонятный ответ Telegram", true); return []; }
        if (list.Count == 0) Show("Боту ещё никто не писал. Отправьте ему любое сообщение (в группе — /start) и повторите", true);
        else if (list.Count == 1) { Chat = list[0].Id; Show($"Найден чат: {list[0].Title}", false); }
        else Show($"Найдено чатов: {list.Count}. Выберите нужный", false);
        return list;
    }

    // ---------- Запрос ----------

    /// <summary>В текст ошибки не попадает адрес запроса: в нём токен.</summary>
    static async Task<(JsonNode? Result, Failure? Error)> Call(string method, JsonObject body)
    {
        var url = $"{Prefs.String("telegram.api") ?? "https://api.telegram.org"}/bot{Token}/{method}";
        int code; JsonNode? j = null;
        try
        {
            using var content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");
            using var r = await Client.PostAsync(url, content);
            code = (int)r.StatusCode;
            try { j = JsonNode.Parse(await r.Content.ReadAsStringAsync()); } catch (System.Text.Json.JsonException) { }
        }
        catch { return (null, new("Нет связи с Telegram")); }
        try
        {
            if (code == 200 && (bool?)j?["ok"] == true) return (j["result"], null);
            var p = j?["parameters"];
            return (null, new(code switch
            {
                401 or 404 => "Telegram не принял токен",
                403 => "Бот не может писать в этот чат: он заблокирован, удалён или ему ещё не писали",
                409 => "Сообщения бота уже читает другая программа. Введите номер чата вручную",
                429 => "Telegram просит подождать",
                400 => "Telegram не нашёл такой чат или отклонил сообщение",
                _ => $"Telegram ответил ошибкой {code}",
            }, (double?)p?["retry_after"], p?["migrate_to_chat_id"]?.ToString()));
        }
        catch { return (null, new("Непонятный ответ Telegram")); }
    }
}

/// <summary>Шифрование секрета ключом учётной записи Windows (DPAPI): из файла настроек его не прочитать на другом компьютере или под другим пользователем.</summary>
public static class Secret
{
    const string Prefix = "dpapi:";

    public static string Protect(string s)
    {
        if (s.Length == 0 || !OperatingSystem.IsWindows()) return s;
        return Run(Encoding.UTF8.GetBytes(s), true) is { } b ? Prefix + Convert.ToBase64String(b) : s;
    }

    public static string Unprotect(string s)
    {
        if (!s.StartsWith(Prefix) || !OperatingSystem.IsWindows()) return s;
        try { return Run(Convert.FromBase64String(s[Prefix.Length..]), false) is { } b ? Encoding.UTF8.GetString(b) : ""; }
        catch (FormatException) { return ""; }
    }

    [StructLayout(LayoutKind.Sequential)]
    struct Blob { public int Size; public IntPtr Data; }

    [DllImport("crypt32.dll", SetLastError = true)]
    static extern bool CryptProtectData(ref Blob input, IntPtr description, IntPtr entropy, IntPtr reserved, IntPtr prompt, int flags, out Blob output);
    [DllImport("crypt32.dll", SetLastError = true)]
    static extern bool CryptUnprotectData(ref Blob input, IntPtr description, IntPtr entropy, IntPtr reserved, IntPtr prompt, int flags, out Blob output);
    [DllImport("kernel32.dll")]
    static extern IntPtr LocalFree(IntPtr p);

    [SupportedOSPlatform("windows")]
    static byte[]? Run(byte[] data, bool protect)
    {
        const int noUi = 1;
        var h = GCHandle.Alloc(data, GCHandleType.Pinned);
        try
        {
            var input = new Blob { Size = data.Length, Data = h.AddrOfPinnedObject() };
            if (!(protect ? CryptProtectData(ref input, 0, 0, 0, 0, noUi, out var o) : CryptUnprotectData(ref input, 0, 0, 0, 0, noUi, out o))) return null;
            try { var r = new byte[o.Size]; Marshal.Copy(o.Data, r, 0, o.Size); return r; }
            finally { LocalFree(o.Data); }
        }
        catch { return null; }
        finally { h.Free(); }
    }
}
