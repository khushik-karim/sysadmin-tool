using System.Net;
using SysAdminTool.Tools;

namespace SysAdminTool.Core;

/// <summary>
/// Поиск новых устройств по расписанию. Работает в потоке интерфейса, окно не нужно.
/// Привязан к одной сети (по MAC роутера): в чужой сети новым было бы всё подряд.
/// </summary>
public static class LanWatch
{
    public sealed class Waiting { public string Text = ""; }
    public static readonly int[] Schedules = [0, 15, 60, 360];

    public static event Action? Changed;
    public static string Status { get; private set; } = "";
    /// <summary>Сейчас компьютер в другой сети.</summary>
    public static bool Elsewhere { get; private set; }
    public static bool Busy { get; private set; }
    static DateTime _next = DateTime.MinValue;

    static int _every = (int)Prefs.Long("lanwatch.every") is var e && Schedules.Contains(e) ? e : 0;
    /// <summary>Раз в сколько минут искать; 0 — не искать.</summary>
    public static int Every => _every;
    /// <summary>MAC роутера и подсеть, за которыми следим.</summary>
    public static string Net { get => Prefs.String("lanwatch.net") ?? ""; set => Prefs.SetString("lanwatch.net", value); }
    static string Subnet { get => Prefs.String("lanwatch.subnet") ?? ""; set => Prefs.SetString("lanwatch.subnet", value); }
    /// <summary>Первая проверка только запоминает устройства.</summary>
    public static bool Learned { get => Prefs.Bool("lanwatch.learned"); private set => Prefs.SetBool("lanwatch.learned", value); }
    /// <summary>Найденное в тихие часы ждёт их конца.</summary>
    public static readonly List<Waiting> Queue = Prefs.List<Waiting>("lanwatch.waiting");

    public sealed class Found { public DateTime Date; public string Text = ""; }
    /// <summary>Найденное за последние 8 дней: для сводки.</summary>
    public static readonly List<Found> Recent = Prefs.List<Found>("lanwatch.found");

    static LanTool Lan => MainWindow.Instance!.Get<LanTool>();
    static void Say(string s) { Status = s; Changed?.Invoke(); }

    public static string Title(int m) => m == 0 ? "выключено" : m < 60 ? $"каждые {m} минут" : m == 60 ? "каждый час" : $"каждые {m / 60} ч";

    public static void Change(int m)
    {
        var was = _every;
        _every = m; Prefs.SetLong("lanwatch.every", m);
        if (m == 0) { Elsewhere = false; Say(""); } else if (was == 0) Follow(); else _next = DateTime.UtcNow.AddMinutes(m);
    }

    /// <summary>Следить за сетью, в которой компьютер сейчас.</summary>
    public static void Follow() { Net = ""; Learned = false; Elsewhere = false; _ = Scan(); }

    public static async Task Scan()
    {
        if (_every == 0 || Busy || Lan.Scanning) return;
        Busy = true; Changed?.Invoke();
        try
        {
            _next = DateTime.UtcNow.AddMinutes(_every);
            var (gw, sub) = await Task.Run(() => (NetInfo.Gateway(), NetInfo.PrimarySubnet()));
            if (gw == null || !IPAddress.TryParse(gw, out var gwIp) || sub is not { } own || IPv4.Parse(own.Ip) is not { } ip) { _next = DateTime.UtcNow.AddMinutes(1); Say("Нет подключения к локальной сети"); return; }
            // Сначала узнаём роутер: чужую сеть не опрашиваем.
            await Icmp.SendAsync(gwIp, 1000);
            if (!(await Task.Run(Arp.Read)).TryGetValue(gw, out var router)) { Say("Не удалось узнать роутер"); return; }
            var prefix = Math.Max(own.Prefix, 22);
            var net = ip & IPv4.Mask(prefix); long first = net + 1, last = (net | (~IPv4.Mask(prefix) & 0xFFFFFFFFL)) - 1;
            var subnet = $"{IPv4.Str(net)}/{prefix}";
            if (Net.Length > 0 && Net != router) { Elsewhere = true; Say($"Сейчас другая сеть, жду возвращения в {Subnet}"); return; }
            Elsewhere = false; Net = router; Subnet = subnet;
            Say($"Проверяю {subnet}…");
            using (var sem = new SemaphoreSlim(128))
                await Task.WhenAll(Enumerable.Range(0, (int)Math.Max(0, last - first + 1)).Select(async i =>
                {
                    await sem.WaitAsync();
                    try { await Icmp.SendAsync(IPAddress.Parse(IPv4.Str(first + i)), 800); } finally { sem.Release(); }
                }));
            var arp = (await Task.Run(Arp.Read)).Where(x => x.Key != own.Ip && IPv4.Parse(x.Key) is { } n && n >= first && n <= last).ToList();
            // Proxy ARP: роутер отвечает своим MAC за чужие адреса, это не устройства.
            var many = arp.GroupBy(x => x.Value).Where(g => g.Count() > 3).Select(g => g.Key).ToHashSet();
            var list = arp.Where(x => !many.Contains(x.Value) || x.Key == gw).ToList();
            // За время проверки слежение могли выключить.
            if (_every == 0 || Net != router) return;
            var fresh = await Lan.Absorb(list, Learned);
            var time = DateTime.Now.ToString("HH:mm");
            var status = $"{subnet} · проверено в {time}, " + (!Learned ? $"запомнено устройств: {list.Count}" : fresh.Count == 0 ? "новых нет" : $"новых: {fresh.Count}");
            if (Learned && fresh.Count > 0) { Queue.AddRange(fresh.Select(k => new Waiting { Text = Line(k) })); Prefs.SetList("lanwatch.waiting", Queue); Remember(fresh.Select(Line)); }
            Learned = true;
            Announce();
            Say(status);
        }
        finally { Busy = false; Changed?.Invoke(); }
    }

    static void Remember(IEnumerable<string> lines)
    {
        Recent.RemoveAll(f => f.Date < DateTime.UtcNow.AddDays(-8));
        Recent.AddRange(lines.Select(l => new Found { Date = DateTime.UtcNow, Text = l }));
        if (Recent.Count > 500) Recent.RemoveRange(0, Recent.Count - 500);
        Prefs.SetList("lanwatch.found", Recent);
    }

    static string Line(LanTool.Known k) => string.Join(" · ", new[] { k.Ip, Oui.Describe(k.Mac), k.Name, k.Mac }.Where(s => !string.IsNullOrEmpty(s)));

    public static void Announce()
    {
        if (Queue.Count == 0 || QuietHours.Active) return;
        var title = Queue.Count == 1 ? "Новое устройство в сети" : $"Новых устройств в сети: {Queue.Count}";
        var body = string.Join("\n", Queue.Take(8).Select(q => q.Text)) + (Queue.Count > 8 ? $"\nи ещё: {Queue.Count - 8}" : "");
        Notifier.Send(title, body);
        Telegram.Note($"🔵 {title}\n{body}");
        Queue.Clear(); Prefs.SetList("lanwatch.waiting", Queue);
    }

    public static async void Start()
    {
        while (true)
        {
            Announce();
            if (_every > 0 && DateTime.UtcNow >= _next) await Scan();
            await Task.Delay(TimeSpan.FromSeconds(20));
        }
    }
}
