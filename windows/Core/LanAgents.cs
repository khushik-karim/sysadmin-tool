using System.Text.Json;

namespace SysAdminTool.Core;

/// <summary>
/// Компьютеры с агентом «Скорость LAN»: список, замеры по расписанию и их история. Работает в потоке интерфейса, окно не нужно.
/// Коды и история хранятся только на этом компьютере и в резервную копию не попадают.
/// </summary>
public static class LanAgents
{
    public sealed class Agent
    {
        public string Id = Guid.NewGuid().ToString();
        public string Name = "", Host = "";
        /// <summary>В файле настроек зашифрован ключом учётной записи Windows.</summary>
        public string Secured = "";
        /// <summary>Мерить по расписанию.</summary>
        public bool Auto = true;
        /// <summary>Скорость сейчас ниже обычной, об этом уже сообщили.</summary>
        public bool Low;
        /// <summary>Обычная скорость считается по замерам не раньше этого времени (секунды Unix).</summary>
        public long BaseFrom;
        [System.Text.Json.Serialization.JsonIgnore] public string Code { get => Secret.Unprotect(Secured); set => Secured = Secret.Protect(value); }
        [System.Text.Json.Serialization.JsonIgnore] public string Title => Name.Length > 0 ? Name : Host;
    }

    /// <summary>Один замер. Error — не удался, Low — ниже обычного, в расчёт обычной скорости не идёт.</summary>
    public sealed class Point
    {
        public long Time;
        public double? Down, Up, Ping;
        public string? Error;
        public bool Low;
        [System.Text.Json.Serialization.JsonIgnore] public DateTime Date => DateTimeOffset.FromUnixTimeSeconds(Time).LocalDateTime;
    }

    public static readonly int[] Schedules = [0, 1, 6, 24];
    public const int Seconds = 5, MaxPoints = 1000, KeepDays = 90;

    // Должно стоять раньше History: поля создаются по порядку, а история читается с этими настройками.
    static readonly JsonSerializerOptions Json = new() { IncludeFields = true };
    public static readonly List<Agent> List = Prefs.List<Agent>("lanagents.list");
    static readonly Dictionary<string, List<Point>> History = LoadHistory();
    static readonly Dictionary<string, string> Links = [];
    static CancellationTokenSource? _cts;

    public static event Action? Changed;
    /// <summary>Идёт обычный замер из «Скорости LAN»: два замера сразу испортили бы друг друга.</summary>
    public static bool Manual { get; set; }
    public static bool Busy => _cts != null;
    public static string? Current { get; private set; }
    public static double? Live { get; private set; }

    /// <summary>Раз в сколько часов мерить; 0 — не мерить.</summary>
    public static int Every
    {
        get => Array.IndexOf(Schedules, (int)Prefs.Long("lanagents.every")) is > 0 and var i ? Schedules[i] : 0;
        set { if (value > 0 && Every == 0) Prefs.SetLong("lanagents.lastRun", Now); Prefs.SetLong("lanagents.every", value); }
    }

    static long Now => DateTimeOffset.UtcNow.ToUnixTimeSeconds();
    static string FilePath => Path.Combine(Prefs.Dir, "lanagents.json");

    static Dictionary<string, List<Point>> LoadHistory()
    {
        try { return JsonSerializer.Deserialize<Dictionary<string, List<Point>>>(File.ReadAllText(FilePath), Json) ?? []; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { return []; }
    }

    static void SaveHistory()
    {
        try
        {
            Directory.CreateDirectory(Prefs.Dir);
            File.WriteAllText(FilePath + ".tmp", JsonSerializer.Serialize(History, Json));
            File.Move(FilePath + ".tmp", FilePath, true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    static void Store() => Prefs.SetList("lanagents.list", List);

    /// <summary>«адрес» или «адрес:порт».</summary>
    public static (string Host, int Port)? Split(string? s)
    {
        var p = (s ?? "").Trim().Split(':');
        if (p.Length > 2 || Validator.Host(p[0]) is not { } h) return null;
        return p.Length == 1 ? (h, LanSpeed.Port) : int.TryParse(p[1], out var n) && n is > 0 and <= 65535 ? (h, n) : null;
    }

    // ---------- Список ----------

    public static IReadOnlyList<Point> Points(Agent a) => History.GetValueOrDefault(a.Id) ?? [];
    public static Point? Last(Agent a) => Points(a).LastOrDefault();
    public static Agent? Find(string host) => List.FirstOrDefault(a => a.Host == host);
    /// <summary>Пустая строка — на связи, null — ещё не проверен, иначе почему не выйдет измерить: нет связи, неверный код.</summary>
    public static string? Problem(Agent a) => Links.GetValueOrDefault(a.Id);
    /// <summary>Занятый другим замером агент на связи.</summary>
    static string Link(string? error) => error == null || error.Contains("занято") ? "" : error;

    /// <summary>Текст ошибки или null.</summary>
    public static string? Save(Agent? old, string name, string host, string code, bool auto)
    {
        host = host.Trim();
        if (Split(host) == null) return "Проверьте адрес: например, 192.168.1.20";
        if (LanCode.Clean(code).Length < LanCode.Minimum) return "Введите код, который показал агент при установке";
        if (List.Any(x => x.Host == host && x != old)) return "Агент с таким адресом уже есть в списке";
        var a = old ?? new Agent();
        (a.Name, a.Host, a.Code, a.Auto) = (LanSpeed.Clean(name), host, code.Trim(), auto);
        if (old == null) List.Add(a);
        Store(); Changed?.Invoke();
        _ = CheckLinks([a]);
        return null;
    }

    public const string NeedCode = "Нет кода доступа: нажмите «…», «Изменить…» и введите код, который показал агент";

    /// <summary>Агенты из резервной копии. Без кода агент добавляется, но мерить не сможет, пока код не введут.</summary>
    public static string Merge(List<Backup.Agent> list)
    {
        int added = 0, updated = 0, same = 0, bare = 0;
        var touched = new List<Agent>();
        foreach (var n in list)
        {
            var old = Find(n.Host);
            var a = old ?? new Agent { Host = n.Host, Auto = n.Auto };
            var was = (a.Name, a.Code);
            if (n.Name.Length > 0) a.Name = n.Name;
            if (n.Code != null) a.Code = n.Code;
            if (string.IsNullOrEmpty(a.Code)) bare++;
            if (old == null) { List.Add(a); added++; }
            else if (was == (a.Name, a.Code)) { same++; continue; }
            else updated++;
            touched.Add(a);
        }
        Store(); Changed?.Invoke();
        _ = CheckLinks(touched);
        return Backup.Summary(added, updated, same) + (bare > 0 ? $", введите код: {bare}" : "");
    }

    public static void Remove(Agent a)
    {
        List.Remove(a); History.Remove(a.Id); Links.Remove(a.Id);
        Store(); SaveHistory(); Changed?.Invoke();
    }

    /// <summary>Новая скорость теперь обычная: например, компьютер перевели с кабеля на Wi-Fi.</summary>
    public static void AcceptAsNormal(Agent a)
    {
        a.Low = false; a.BaseFrom = LowStart(Points(a)) ?? Now;
        foreach (var p in Points(a).Where(p => p.Time >= a.BaseFrom)) p.Low = false;
        Store(); SaveHistory(); Changed?.Invoke();
    }

    // ---------- Обычная скорость ----------

    /// <summary>Медиана последних двадцати удачных замеров; пока их меньше трёх, сравнивать не с чем.</summary>
    public static (double Down, double Up)? Usual(IEnumerable<Point> points, long from)
    {
        var ok = points.Where(p => !p.Low && p.Time >= from && p.Down != null && p.Up != null).TakeLast(20).ToList();
        return ok.Count < 3 ? null : (LanSpeed.Median(ok.Select(p => p.Down!.Value))!.Value, LanSpeed.Median(ok.Select(p => p.Up!.Value))!.Value);
    }

    /// <summary>Упала: меньше половины обычной в любую сторону. Вернулась: не меньше 70 % в обе.</summary>
    public static bool IsLow(double down, double up, (double Down, double Up) usual, bool wasLow)
    {
        var k = wasLow ? 0.7 : 0.5;
        return down < usual.Down * k || up < usual.Up * k;
    }

    /// <summary>Начало последней полосы низких замеров.</summary>
    public static long? LowStart(IEnumerable<Point> points)
    {
        long? t = null;
        foreach (var p in points.Reverse().Where(p => p.Error == null)) { if (!p.Low) break; t = p.Time; }
        return t;
    }

    // ---------- Связь и замеры ----------

    public static async Task CheckLinks(IEnumerable<Agent>? list = null)
    {
        // Во время замера агент ответил бы «занят».
        if (Busy) return;
        await Task.WhenAll((list ?? List).ToList().Select(async a =>
        {
            if (Split(a.Host) is not { } h) return;
            var code = a.Code;
            if (string.IsNullOrEmpty(code)) { Links[a.Id] = NeedCode; return; }
            var link = await Task.Run(() =>
            {
                try { new LanSpeedClient(CancellationToken.None, code).Probe(h.Host, h.Port); return ""; } catch (LanSpeedException e) { return Link(e.Message); }
            });
            if (List.Contains(a)) Links[a.Id] = link;
        }));
        Changed?.Invoke();
    }

    public static void Stop() => _cts?.Cancel();

    public static async Task Measure(IEnumerable<Agent> agents, bool retryBusy = false)
    {
        var list = agents.ToList();
        if (Busy || Manual || list.Count == 0) return;
        var cts = _cts = new CancellationTokenSource();
        try
        {
            foreach (var a in list)
            {
                if (cts.IsCancellationRequested) break;
                if (!List.Contains(a) || string.IsNullOrEmpty(a.Code)) continue;
                Current = a.Id; Live = null; Changed?.Invoke();
                var p = await One(a, cts);
                // Другой компьютер мог мерить в то же время.
                for (var i = 0; retryBusy && i < 3 && p?.Error?.Contains("занято") == true; i++)
                {
                    await Task.Delay(15_000, cts.Token);
                    p = await One(a, cts);
                }
                // Скорость могло занять копирование файла, поэтому низкий результат перепроверяем.
                if (p is { Down: { } d, Up: { } u } && !a.Low && Usual(Points(a), a.BaseFrom) is { } b && IsLow(d, u, b, false))
                {
                    Live = null;
                    if (await One(a, cts) is { Down: { } d2, Up: { } u2 } y) (p.Down, p.Up, p.Ping) = (Math.Max(d, d2), Math.Max(u, u2), y.Ping);
                }
                if (p != null && !cts.IsCancellationRequested) Record(p, a);
            }
        }
        catch (OperationCanceledException) { }
        finally { _cts = null; Current = null; Live = null; SaveHistory(); Changed?.Invoke(); _ = CheckLinks(List.Where(a => Problem(a) == null)); }
    }

    static async Task<Point?> One(Agent a, CancellationTokenSource cts)
    {
        if (Split(a.Host) is not { } h) return null;
        var now = Now; var code = a.Code;
        try
        {
            var r = await Task.Run(() => new LanSpeedClient(cts.Token, code).Run(h.Host, h.Port, Seconds * 1000, x => Ui.Post(() =>
            {
                if (_cts == cts && Current == a.Id) { Live = x.Live; Changed?.Invoke(); }
            })));
            return new Point { Time = now, Down = r.Down, Up = r.Up, Ping = r.Ping };
        }
        catch (OperationCanceledException) { return null; }
        catch (LanSpeedException e) { return new Point { Time = now, Error = e.Message }; }
    }

    public static string Speed(double? v) => v is { } x ? (x >= 100 ? x.F(0) : x.F(1)) : "—";

    public static void Record(Point p, Agent a)
    {
        if (!History.TryGetValue(a.Id, out var h)) History[a.Id] = h = [];
        Links[a.Id] = Link(p.Error);
        if (p is { Down: { } d, Up: { } u } && Usual(h, a.BaseFrom) is { } b)
        {
            p.Low = IsLow(d, u, b, a.Low);
            if (p.Low != a.Low)
            {
                a.Low = p.Low; Store();
                var title = (p.Low ? "Скорость LAN упала: " : "Скорость LAN восстановилась: ") + a.Title;
                var body = $"Приём {Speed(d)}, передача {Speed(u)} Мбит/с. Обычно {Speed(b.Down)} и {Speed(b.Up)}";
                Notifier.Send(title, body);
                Telegram.Note((p.Low ? "🟠 " : "🟢 ") + title + "\n" + body);
            }
        }
        h.Add(p);
        var oldest = Now - KeepDays * 86400L;
        h.RemoveAll(x => x.Time < oldest);
        if (h.Count > MaxPoints) h.RemoveRange(0, h.Count - MaxPoints);
        Changed?.Invoke();
    }

    /// <summary>Расписание: идёт, пока работает программа, в том числе из трея.</summary>
    public static async void Start()
    {
        while (true)
        {
            var list = List.Where(a => a.Auto && !string.IsNullOrEmpty(a.Code)).ToList();
            if (Every > 0 && list.Count > 0 && !Busy && !Manual && Now - Prefs.Long("lanagents.lastRun") >= Every * 3600L)
            {
                Prefs.SetLong("lanagents.lastRun", Now);
                await Measure(list, retryBusy: true);
            }
            await Task.Delay(TimeSpan.FromMinutes(1));
        }
    }
}
