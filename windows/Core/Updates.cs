using System.Net.Http;
using System.Reflection;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace SysAdminTool.Core;

/// <summary>Проверка новой версии на GitHub. Программа только сообщает о ней: скачивает и ставит пользователь.</summary>
public static class Updates
{
    const string Repo = "khushik-karim/sysadmin-tool";

    public static event Action? Changed;
    public static string Status { get; private set; } = "";
    public static bool Checking { get; private set; }
    public static bool Auto { get => !Prefs.Bool("updates.off"); set => Prefs.SetBool("updates.off", !value); }
    public static string Version { get; } = (typeof(Updates).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion ?? "0").Split('+')[0];

    /// <summary>Номер новой версии, если она новее этой.</summary>
    public static string? Available => Prefs.String("updates.latest") is { } v && Number(v) != null && Newer(v, Version) ? v : null;

    /// <summary>Номер из метки выпуска «v1.14». Он попадает в адрес страницы, поэтому допускаются только цифры и точки.</summary>
    public static string? Number(string? tag) => tag != null && Regex.IsMatch(tag, @"\Av?[0-9]{1,5}(\.[0-9]{1,5}){1,3}\z") ? tag.TrimStart('v') : null;

    public static bool Newer(string a, string b)
    {
        static int[] P(string s) => s.Split('.').Select(x => int.TryParse(x, out var n) ? n : 0).Concat(new int[4]).Take(4).ToArray();
        return P(a).AsSpan().SequenceCompareTo(P(b)) > 0;
    }

    public static void Open() { if (Available is { } v) Shell.Open($"https://github.com/{Repo}/releases/tag/v{v}"); }

    public static async Task Check()
    {
        if (Checking) return;
        Checking = true; Status = "Проверяю…"; Changed?.Invoke();
        try
        {
            using var c = new HttpClient { Timeout = TimeSpan.FromSeconds(15) };
            c.DefaultRequestHeaders.UserAgent.ParseAdd("SysAdminTool");
            c.DefaultRequestHeaders.Accept.ParseAdd("application/vnd.github+json");
            using var j = JsonDocument.Parse(await c.GetStringAsync($"https://api.github.com/repos/{Repo}/releases/latest"));
            var v = Number(j.RootElement.GetProperty("tag_name").GetString()) ?? throw new FormatException();
            Prefs.SetString("updates.latest", v);
            Prefs.SetLong("updates.last", DateTimeOffset.UtcNow.ToUnixTimeSeconds());
            Status = Available == null ? "Установлена последняя версия" : $"Доступна версия {v}";
        }
        catch (Exception e) when (e is HttpRequestException or TaskCanceledException or JsonException or FormatException or KeyNotFoundException or InvalidOperationException) { Status = "Не удалось проверить: GitHub не ответил"; }
        Checking = false; Changed?.Invoke();
    }

    /// <summary>Раз в сутки, пока программа работает.</summary>
    public static async void Start()
    {
        while (true)
        {
            if (Auto && DateTimeOffset.UtcNow.ToUnixTimeSeconds() - Prefs.Long("updates.last") > 86400) { await Check(); Status = ""; }
            await Task.Delay(TimeSpan.FromHours(1));
        }
    }
}
