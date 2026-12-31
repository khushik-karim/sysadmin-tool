using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
using SysAdminTool.Tools;

namespace SysAdminTool.Core;

public enum AlertChannel { All, Device, Telegram, None }

/// <summary>Правило уведомлений: своё у узла, иначе у его группы, иначе общее.</summary>
public sealed record AlertRule
{
    /// <summary>Сколько неудач подряд считать падением.</summary>
    public int Fails { get; init; } = 2;
    /// <summary>Предупреждать, если отклик дольше стольких мс; 0 — не следить.</summary>
    public int Slow { get; init; }
    /// <summary>Сообщать только в эти часы, минуты от начала суток; null — всегда.</summary>
    public int? From { get; init; }
    public int? To { get; init; }
    public bool Weekdays { get; init; }
    public AlertChannel Channel { get; init; }
    /// <summary>Сообщать и в тихие часы.</summary>
    public bool Always { get; init; }

    public static readonly int[] FailChoices = [1, 2, 3, 5, 10];
    public const int MaxSlow = 60_000;
    /// <summary>Столько медленных ответов подряд — предупреждение, столько же нормальных — отбой.</summary>
    public const int SlowStreak = 3;

    [JsonIgnore] public bool ToDevice => Channel is AlertChannel.All or AlertChannel.Device;
    [JsonIgnore] public bool ToTelegram => Channel is AlertChannel.All or AlertChannel.Telegram;
    [JsonIgnore] public (int From, int To)? Hours => From is { } f && To is { } t && f != t ? (f, t) : null;

    public static string Title(AlertChannel c) => c switch
    {
        AlertChannel.All => "программа и Telegram", AlertChannel.Device => "только программа", AlertChannel.Telegram => "только Telegram", _ => "никуда, только в журнал",
    };

    /// <summary>Можно ли сообщать в этот день недели (1 — понедельник) и минуту суток.</summary>
    public bool Open(int day, int minute) => !(Weekdays && day > 5) && (Hours is not { } h || QuietHours.Contains(minute, h.From, h.To));

    static (int Day, int Minute) Moment(DateTime d) => (((int)d.DayOfWeek + 6) % 7 + 1, d.Hour * 60 + d.Minute);

    /// <summary>Сейчас сообщать нельзя: не те часы или тихие часы.</summary>
    [JsonIgnore]
    public bool Silent
    {
        get { var (d, m) = Moment(DateTime.Now); return !Open(d, m) || (QuietHours.Active && !Always); }
    }

    /// <summary>Через сколько минут правило снова разрешит сообщения; 0 — уже разрешает.</summary>
    public int Wait(int day, int minute)
    {
        for (var k = 0; k < 8 * 1440; k++)
        {
            if (Open(day, minute)) return k;
            if (++minute == 1440) { minute = 0; day = day % 7 + 1; }
        }
        return 0;
    }

    public DateTime? NextOpen(DateTime now) { var (d, m) = Moment(now); return Wait(d, m) is > 0 and var k ? now.AddMinutes(k) : null; }

    public static string Time(int m) => $"{m / 60:00}:{m % 60:00}";

    /// <summary>«после 3 неудач, отклик дольше 200 мс, 08:00–20:00 по будням, только Telegram».</summary>
    [JsonIgnore]
    public string Summary
    {
        get
        {
            var s = new List<string> { Fails == 1 ? "после первой неудачи" : $"после {Fails} неудач" };
            if (Slow > 0) s.Add($"отклик дольше {Slow} мс");
            if (Hours is { } h) s.Add($"{Time(h.From)}–{Time(h.To)}" + (Weekdays ? " по будням" : "")); else if (Weekdays) s.Add("по будням");
            if (Channel != AlertChannel.All) s.Add(Title(Channel));
            if (Always) s.Add("и в тихие часы");
            return string.Join(", ", s);
        }
    }

    // ---------- Резервная копия ----------

    public JsonObject Json()
    {
        var o = new JsonObject { ["fails"] = Fails, ["channel"] = Channel.ToString().ToLowerInvariant() };
        if (Slow > 0) o["slow"] = Slow;
        if (Hours is { } h) { o["from"] = h.From; o["to"] = h.To; }
        if (Weekdays) o["weekdays"] = true;
        if (Always) o["always"] = true;
        return o;
    }

    /// <summary>Негодные значения заменяются обычными.</summary>
    public static AlertRule? Parse(JsonElement parent, string key)
    {
        if (!parent.TryGetProperty(key, out var o) || o.ValueKind != JsonValueKind.Object) return null;
        int? Int(string k, int min, int max) => o.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.Number && v.TryGetDouble(out var d) && d == Math.Round(d) && d >= min && d <= max ? (int)d : null;
        bool Is(string k) => o.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.True;
        int? f = Int("from", 0, 1439), t = Int("to", 0, 1439);
        var ok = f != null && t != null && f != t;
        var name = o.TryGetProperty("channel", out var c) && c.ValueKind == JsonValueKind.String ? c.GetRawText().Trim('"') : "";
        return new AlertRule
        {
            Fails = Int("fails", 1, 100) ?? 2, Slow = Int("slow", 1, MaxSlow) ?? 0, From = ok ? f : null, To = ok ? t : null, Weekdays = Is("weekdays"), Always = Is("always"),
            Channel = Enum.GetValues<AlertChannel>().FirstOrDefault(x => x.ToString().ToLowerInvariant() == name),
        };
    }
}
