using SysAdminTool.Tools;

namespace SysAdminTool.Core;

/// <summary>Сводка в Telegram: раз в день или в неделю одно сообщение о том, что было и что скоро истечёт.</summary>
public static class Digest
{
    public static readonly (int Id, string Title)[] Modes = [(0, "не присылать"), (1, "каждый день"), (7, "по понедельникам")];

    /// <summary>0 — выключена, 1 — каждый день, 7 — по понедельникам.</summary>
    public static int Mode
    {
        get => (int)Prefs.Long("digest.mode") is var m && Modes.Any(x => x.Id == m) ? m : 0;
        set { Prefs.SetLong("digest.mode", value); Skip(); }
    }

    /// <summary>Минуты от начала суток.</summary>
    public static int Minute
    {
        get => (int)Math.Clamp(Prefs.Long("digest.minute", 9 * 60), 0, 1439);
        set { Prefs.SetLong("digest.minute", value); Skip(); }
    }

    /// <summary>Настройку изменили: уже прошедшее сегодня время не считается пропущенным.</summary>
    static void Skip() => Prefs.SetLong("digest.last", DateTimeOffset.Now.ToUnixTimeSeconds());

    /// <summary>Последний назначенный момент не позже now.</summary>
    static DateTime? Scheduled(int mode, int minute, DateTime now)
    {
        if (mode > 0)
            for (var back = 0; back <= 7; back++)
            {
                var t = now.Date.AddDays(-back).AddMinutes(minute);
                if (t <= now && (mode == 1 || t.DayOfWeek == DayOfWeek.Monday)) return t;
            }
        return null;
    }

    /// <summary>Пора ли отправить. Если компьютер был выключен, сводка приходит позже, но не через полсуток.</summary>
    public static bool Due(int mode, int minute, DateTime last, DateTime now) =>
        Scheduled(mode, minute, now) is { } t && last < t && (now - t).TotalHours < 12;

    public static async void Start()
    {
        while (true)
        {
            await Task.Delay(TimeSpan.FromSeconds(30));
            if (!Telegram.On || !Due(Mode, Minute, DateTimeOffset.FromUnixTimeSeconds(Prefs.Long("digest.last")).LocalDateTime, DateTime.Now)) continue;
            Skip();
            await MainWindow.Instance!.Get<CertsTool>().RetryUnknown();
            Telegram.Note(Text(DateTime.Now));
        }
    }

    public static string List(IReadOnlyCollection<string> l, int max = 5) =>
        string.Concat(l.Take(max).Select(s => "\n• " + s)) + (l.Count > max ? $"\n• и ещё: {l.Count - max}" : "");

    public static string Text(DateTime now)
    {
        var days = Mode == 7 ? 7 : 1;
        var start = now.AddDays(-days);
        var r = new List<string> { $"📋 Сводка за {(days == 7 ? "неделю" : "сутки")}" };
        if (MainWindow.Instance!.Get<MonitorTool>().DigestText(start, now) is { } m) r.Add(m);
        var snmp = SnmpWatch.List.Where(d => d.On).SelectMany(d => d.Active.Values.Order().Select(a => $"{d.Title}: {a}")).ToList();
        if (snmp.Count > 0) r.Add("🟠 SNMP, выше порога:" + List(snmp));
        var fresh = LanWatch.Recent.Where(f => f.Date >= start.ToUniversalTime()).Select(f => f.Text).ToList();
        if (fresh.Count > 0) r.Add($"🔵 Новых устройств: {fresh.Count}" + List(fresh));
        var configs = ConfigWatch.Digest(start.ToUniversalTime());
        if (configs.Count > 0) r.Add("🟣 Конфигурации:" + List(configs));
        var certs = MainWindow.Instance.Get<CertsTool>().Expiring();
        if (certs.Count > 0) r.Add("⏳ Скоро истекает:" + List(certs, 8));
        var unknown = MainWindow.Instance.Get<CertsTool>().Unknown();
        if (unknown.Count > 0) r.Add("⚪️ Не удалось проверить сертификат:" + List(unknown));
        if (r.Count == 1) r.Add("Следить пока не за чем: добавьте узлы в мониторинг.");
        else if (snmp.Count + fresh.Count + configs.Count + certs.Count + unknown.Count == 0) r.Add("Новых устройств и истекающих сертификатов нет.");
        return string.Join("\n\n", r);
    }
}
