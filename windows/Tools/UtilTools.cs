using System.Globalization;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Documents;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform.Storage;
using Material.Icons;
using SysAdminTool.Core;

namespace SysAdminTool.Tools;

// ---------------------------------------------------------------- IP-калькулятор

public sealed class IpCalcTool : ToolView
{
    static readonly string[] Examples = ["192.168.1.10/24", "10.0.0.0 255.255.252.0", "172.16.5.4/20", "2001:db8:abcd::1/48", "fe80::1/64"];

    readonly TextBox _input = Ui.Field("10.0.0.1/24, 10.0.0.1 255.255.255.0 или 2001:db8::1/64", "192.168.1.10/24");
    readonly StackPanel _out = Ui.V(12);
    readonly Slider _split = new() { Minimum = 1, Maximum = 32, IsSnapToTickEnabled = true, TickFrequency = 1, Width = 320 };
    int _splitPrefix = 26;

    public IpCalcTool()
    {
        _input.TextChanged += (_, _) => Render();
        var ex = Ui.H(6, Ui.Caption("Примеры:"));
        foreach (var e in Examples)
        {
            var b = new Button { Content = e.Split(' ', '/')[0], FontSize = 12, Padding = new Thickness(8, 3) };
            b.Click += (_, _) => _input.Text = e;
            ex.Children.Add(b);
        }
        _split.PropertyChanged += (_, e) =>
        {
            if (e.Property == Slider.ValueProperty && (int)_split.Value != _splitPrefix) { _splitPrefix = (int)_split.Value; Render(); }
        };
        Content = Ui.Scroll(Ui.V(12, _input, ex, _out));
        Render();
    }

    abstract record Parsed;
    sealed record V4(IPv4Result R) : Parsed;
    sealed record V6(byte[] Addr, int Prefix) : Parsed;
    sealed record Err(string Msg) : Parsed;

    static Parsed Parse(string raw)
    {
        var s = raw.Trim();
        if (s.Length == 0) return new Err("Введите адрес, например 10.0.0.1/24 или 2001:db8::1/64");
        // «IP/префикс», «IP маска» и «IP/маска»
        var parts = s.Split(['/', ' '], StringSplitOptions.RemoveEmptyEntries);
        var ip = parts[0];
        var pfx = parts.Length > 1 ? parts[1] : null;
        if (ip.Contains(':'))
        {
            var b = IPv6.Parse(ip);
            if (b == null) return new Err("Некорректный IPv6-адрес");
            var p = pfx == null ? 64 : int.TryParse(pfx, out var x) ? x : -1;
            return p is < 0 or > 128 ? new Err("Префикс IPv6: 0–128") : new V6(b, p);
        }
        var v = IPv4.Parse(ip);
        if (v == null) return new Err("Некорректный IPv4-адрес");
        int prefix;
        if (pfx == null) prefix = 24;
        else if (pfx.Contains('.')) { if (IPv4.PrefixFromMask(pfx) is not { } m) return new Err("Некорректная маска"); prefix = m; }
        else if (!int.TryParse(pfx, out prefix) || prefix is < 0 or > 32) return new Err("Префикс IPv4: 0–32");
        return new V4(new IPv4Result(v.Value, prefix));
    }

    void Render()
    {
        _out.Children.Clear();
        switch (Parse(_input.Text ?? ""))
        {
            case Err e: _out.Children.Add(Ui.Text(e.Msg, 13, Ui.Red)); break;
            case V4 v: RenderV4(v.R); break;
            case V6 v: RenderV6(v.Addr, v.Prefix); break;
        }
    }

    void RenderV4(IPv4Result r)
    {
        var s = IPv4.Str;
        _out.Children.Add(Ui.Card("Сеть IPv4",
            Ui.Kv("Адрес", s(r.Address)),
            Ui.Kv("Сеть", $"{s(r.Network)}/{r.Prefix}"),
            Ui.Kv("Маска", s(r.MaskV)),
            Ui.Kv("Wildcard", s(r.Wildcard)),
            Ui.Kv("Broadcast", r.Prefix >= 31 ? "—" : s(r.Broadcast)),
            Ui.Kv("Диапазон", $"{s(r.FirstHost)} – {s(r.LastHost)}"),
            Ui.Kv("Хостов", r.Hosts.ToString("N0", CultureInfo.GetCultureInfo("ru-RU"))),
            Ui.Kv("Класс", IPv4.Klass(r.Address), mono: false),
            Ui.Kv("Тип", IPv4.Kind(r.Address), mono: false),
            Ui.Kv("PTR-зона", r.ReverseZone),
            Ui.Kv("Hex", $"0x{r.Address:X8}")));

        _out.Children.Add(Ui.Card("Двоичное представление",
            Binary("Адрес", r.Address, r.Prefix), Binary("Маска", r.MaskV, r.Prefix), Binary("Сеть", r.Network, r.Prefix),
            Ui.Caption("Синим — сетевая часть, серым — узловая.")));

        if (r.Prefix >= 32) { _out.Children.Add(Ui.Card("Разбиение на подсети", Ui.Text("Сеть /32 разбить нельзя", 13, Ui.Secondary))); return; }
        var target = Math.Clamp(_splitPrefix, r.Prefix + 1, 32);
        _split.Minimum = r.Prefix + 1;
        _split.Value = target;
        var count = 1L << (target - r.Prefix);
        var step = 1L << (32 - target);
        var hosts = new IPv4Result(r.Network, target).Hosts;
        var lines = new StringBuilder();
        var shown = Math.Min(count, 256);
        for (var i = 0L; i < shown; i++)
        {
            var sub = new IPv4Result(r.Network + i * step, target);
            lines.Append($"{(s(sub.Network) + "/" + target),-20} {s(sub.FirstHost)} – {s(sub.LastHost)}\n");
        }
        if (count > shown) lines.Append($"… и ещё {count - shown}");
        if (_split.Parent is Panel old) old.Children.Remove(_split);
        _out.Children.Add(Ui.Card("Разбиение на подсети",
            Ui.H(12, Ui.Text($"Новый префикс: /{target}", 13), _split),
            Ui.Caption($"{count:N0} подсетей по {hosts:N0} хостов"),
            new SelectableTextBlock { Text = lines.ToString().TrimEnd(), FontFamily = Ui.Mono, FontSize = 12 }));
    }

    static Control Binary(string label, long v, int prefix)
    {
        var tb = new SelectableTextBlock { FontFamily = Ui.Mono, FontSize = 13 };
        tb.Inlines!.Add(new Run(label.PadRight(7)) { Foreground = Ui.Secondary });
        var bit = 0;
        foreach (var c in IPv4.Binary(v))
        {
            if (c == '.') { tb.Inlines.Add(new Run(".") { Foreground = Ui.Secondary }); continue; }
            tb.Inlines.Add(new Run(c.ToString()) { Foreground = bit++ < prefix ? Ui.Accent : Ui.Secondary });
        }
        return tb;
    }

    void RenderV6(byte[] b, int prefix)
    {
        var net = IPv6.Apply(b, prefix, false);
        var last = IPv6.Apply(b, prefix, true);
        var subnets = prefix > 64 ? "—" : prefix == 64 ? "1" : 64 - prefix < 63 ? (1L << (64 - prefix)).ToString("N0", CultureInfo.GetCultureInfo("ru-RU")) : $"2^{64 - prefix}";
        _out.Children.Add(Ui.Card("Сеть IPv6",
            Ui.Kv("Сжатый", IPv6.Compressed(b)),
            Ui.Kv("Полный", IPv6.Expanded(b)),
            Ui.Kv("Сеть", $"{IPv6.Compressed(net)}/{prefix}"),
            Ui.Kv("Первый", IPv6.Compressed(net)),
            Ui.Kv("Последний", IPv6.Compressed(last)),
            Ui.Kv("Адресов", IPv6.Count(prefix)),
            Ui.Kv("Подсетей /64", subnets),
            Ui.Kv("Тип", IPv6.Kind(b), mono: false)));
    }

    public override RichReport? Rich()
    {
        var input = _input.Text ?? "";
        switch (Parse(input))
        {
            case V4 { R: var x }:
                var s = IPv4.Str;
                var r = new RichReport(input);
                r.Metrics(new RMetric("Сеть", $"{s(x.Network)}/{x.Prefix}", RTone.Accent), new RMetric("Хостов", $"{x.Hosts}"), new RMetric("Тип", IPv4.Kind(x.Address)));
                r.Pairs([("Адрес", R.C(s(x.Address), mono: true)), ("Маска", R.C($"{s(x.MaskV)} (/{x.Prefix})", mono: true)),
                    ("Wildcard", R.C(s(x.Wildcard), mono: true)), ("Broadcast", R.C(x.Prefix >= 31 ? "—" : s(x.Broadcast), mono: true)),
                    ("Диапазон узлов", R.C($"{s(x.FirstHost)} – {s(x.LastHost)}", mono: true)), ("PTR-зона", R.C(x.ReverseZone, mono: true))]);
                return r;
            case V6 v:
                var r6 = new RichReport(input);
                r6.Pairs([("Адрес", R.C($"{IPv6.Compressed(v.Addr)}/{v.Prefix}", mono: true)), ("Полная запись", R.C(IPv6.Expanded(v.Addr), mono: true)),
                    ("Сеть", R.C($"{IPv6.Compressed(IPv6.Apply(v.Addr, v.Prefix, false))}/{v.Prefix}", mono: true)),
                    ("Последний адрес", R.C(IPv6.Compressed(IPv6.Apply(v.Addr, v.Prefix, true)), mono: true)), ("Тип", R.C(IPv6.Kind(v.Addr)))]);
                return r6;
            default: return null;
        }
    }
}

// ---------------------------------------------------------------- Wake-on-LAN

public sealed class WolTool : ToolView
{
    public sealed class Device
    {
        public string Name = "", Mac = "", Target = "";
        public int Port = 9;
    }

    readonly TextBox _name = Ui.Field("Название (необязательно)", mono: false);
    readonly TextBox _mac = Ui.Field("MAC-адрес, например AA:BB:CC:DD:EE:FF");
    readonly TextBox _target = Ui.Field("Широковещательный адрес", "", 200);
    readonly TextBox _port = Ui.Field("Порт", "9", 80);
    readonly TextBlock _status = Ui.Text("", 13, wrap: true);
    readonly StackPanel _saved = Ui.V(0);
    readonly List<Device> _devices;

    public WolTool()
    {
        _devices = Prefs.List<Device>("wol.devices");
        _target.Text = DefaultBroadcast();
        _mac.TextChanged += (_, _) =>
        {
            var t = _mac.Text ?? "";
            if (t.Trim().Length > 0 && ParseMac(t) == null) _mac.BorderBrush = Ui.Red;
            else _mac.ClearValue(TextBox.BorderBrushProperty);
            var vendor = ParseMac(t) != null ? Oui.Vendor(t) : null;
            ToolTip.SetTip(_mac, vendor);
        };
        Content = Ui.Scroll(Ui.V(12,
            Ui.Card("Устройство",
                _name, _mac,
                Ui.H(8, Ui.Caption("Куда"), _target, Ui.Caption("Порт"), _port),
                Ui.H(8, Ui.Button("Разбудить", () => _ = Send(Current()), MaterialIconKind.Power, accent: true),
                    Ui.Button("Сохранить", SaveCurrent, MaterialIconKind.ContentSave)),
                _status),
            Ui.Card("Сохранённые", _saved),
            Ui.Caption("Целевой компьютер должен быть подключён кабелем и иметь включённый Wake-on-LAN в BIOS/UEFI и в свойствах сетевой карты " +
                       "(Диспетчер устройств → сетевой адаптер → Управление электропитанием и Дополнительно → Wake on Magic Packet).")));
        RenderSaved();
    }

    static string DefaultBroadcast()
    {
        if (NetInfo.PrimarySubnet() is not { } p || IPv4.Parse(p.Ip) is not { } v) return "255.255.255.255";
        var m = IPv4.Mask(p.Prefix);
        return IPv4.Str((v & m) | (~m & 0xFFFFFFFFL));
    }

    public static byte[]? ParseMac(string s)
    {
        var hex = new string(s.Trim().Where(c => !":-. ".Contains(c)).ToArray());
        if (hex.Length != 12 || !hex.All(Uri.IsHexDigit)) return null;
        return Enumerable.Range(0, 6).Select(i => Convert.ToByte(hex.Substring(i * 2, 2), 16)).ToArray();
    }

    /// <summary>Magic packet: 6×FF + 16 повторов MAC = 102 байта.</summary>
    static byte[] Packet(byte[] mac)
    {
        var p = new byte[102];
        for (var i = 0; i < 6; i++) p[i] = 0xFF;
        for (var i = 0; i < 16; i++) Array.Copy(mac, 0, p, 6 + i * 6, 6);
        return p;
    }

    Device Current()
    {
        var mac = (_mac.Text ?? "").Trim();
        return new Device
        {
            Name = string.IsNullOrWhiteSpace(_name.Text) ? mac : _name.Text!.Trim(), Mac = mac,
            Target = (_target.Text ?? "").Trim(), Port = int.TryParse(_port.Text, out var p) ? p : 0,
        };
    }

    void Status(string s, bool ok)
    {
        _status.Text = s;
        _status.Foreground = ok ? Ui.Green : Ui.Red;
    }

    async Task Send(Device d)
    {
        var m = ParseMac(d.Mac);
        if (m == null) { Status($"Некорректный MAC: {d.Mac}", false); return; }
        if (d.Port is < 1 or > 65535) { Status("Некорректный порт", false); return; }
        try
        {
            var pkt = Packet(m);
            var addr = IPAddress.TryParse(d.Target, out var a) ? a : (await Dns.GetHostAddressesAsync(d.Target)).First(x => x.AddressFamily == AddressFamily.InterNetwork);
            using var u = new UdpClient { EnableBroadcast = true };
            await u.SendAsync(pkt, pkt.Length, new IPEndPoint(addr, d.Port));
            // повтор: UDP может потеряться
            await Task.Delay(100);
            await u.SendAsync(pkt, pkt.Length, new IPEndPoint(addr, d.Port));
            Status($"Magic packet (102 байта) отправлен на {d.Target}:{d.Port} для {Oui.Normalize(d.Mac).ToUpperInvariant()}", true);
        }
        catch (Exception e) { Status("Ошибка отправки: " + e.Message, false); }
    }

    /// <summary>Из меню устройства в других инструментах: заполнить форму и отправить пакет.</summary>
    public void WakeFor(string mac, string name)
    {
        _mac.Text = mac;
        _name.Text = name;
        _ = Send(Current());
    }

    void SaveCurrent()
    {
        var d = Current();
        if (ParseMac(d.Mac) == null) { Status("Некорректный MAC", false); return; }
        _devices.RemoveAll(x => string.Equals(x.Mac, d.Mac, StringComparison.OrdinalIgnoreCase));
        _devices.Add(d);
        Prefs.SetList("wol.devices", _devices);
        Status($"Сохранено: {d.Name}", true);
        RenderSaved();
    }

    public List<Backup.Wake> BackupDevices() => _devices.Select(d => new Backup.Wake(d.Name, d.Mac, d.Target, d.Port)).ToList();

    /// <summary>Устройства из резервной копии: у тех, что уже есть (по MAC), обновляются название и адрес.</summary>
    public string Merge(List<Backup.Wake> list)
    {
        int added = 0, updated = 0, same = 0;
        foreach (var d in list)
        {
            var mac = ParseMac(d.Mac)!;
            if (_devices.Find(x => ParseMac(x.Mac) is { } m && m.AsSpan().SequenceEqual(mac)) is { } old)
            {
                if ((old.Name, old.Target, old.Port) == (d.Name, d.Target, d.Port)) { same++; continue; }
                (old.Name, old.Target, old.Port) = (d.Name, d.Target, d.Port);
                updated++;
            }
            else { _devices.Add(new Device { Name = d.Name, Mac = d.Mac, Target = d.Target, Port = d.Port }); added++; }
        }
        Prefs.SetList("wol.devices", _devices);
        RenderSaved();
        return Backup.Summary(added, updated, same);
    }

    void RenderSaved()
    {
        _saved.Children.Clear();
        if (_devices.Count == 0) { _saved.Children.Add(Ui.Text("Пока пусто", 13, Ui.Secondary)); return; }
        foreach (var d in _devices)
        {
            var wake = new Button { Content = Ui.Icon(MaterialIconKind.Power, 18, Ui.Accent), Background = Brushes.Transparent };
            ToolTip.SetTip(wake, "Разбудить");
            wake.Click += (_, _) => _ = Send(d);
            var del = new Button { Content = Ui.Icon(MaterialIconKind.TrashCanOutline, 16, Ui.Secondary), Background = Brushes.Transparent };
            ToolTip.SetTip(del, "Удалить");
            del.Click += (_, _) => { _devices.Remove(d); Prefs.SetList("wol.devices", _devices); RenderSaved(); };
            var row = Ui.Row(6, Ui.V(2, Ui.Text(d.Name, 13),
                    Ui.Text($"{d.Mac.ToUpperInvariant()}  →  {d.Target}:{d.Port}", 12, Ui.Secondary, mono: true)), wake, del);
            row.Margin = new Thickness(0, 4);
            row.PointerPressed += (_, _) => { _name.Text = d.Name; _mac.Text = d.Mac; _target.Text = d.Target; _port.Text = d.Port.ToString(); };
            _saved.Children.Add(row);
        }
    }
}

// ---------------------------------------------------------------- Конвертеры

public static class Converters
{
    public static string B64Encode(string s, bool urlSafe)
    {
        var b = Convert.ToBase64String(Encoding.UTF8.GetBytes(s));
        return urlSafe ? b.TrimEnd('=').Replace('+', '-').Replace('/', '_') : b;
    }

    /// <summary>Обычный и URL-safe Base64, с «=» и без. null — не Base64.</summary>
    public static byte[]? B64Decode(string s)
    {
        var t = new string(s.Where(c => !char.IsWhiteSpace(c)).ToArray()).Replace('-', '+').Replace('_', '/');
        if (t.Length == 0 || t.Length % 4 == 1) return null;
        if (t.Length % 4 != 0) t += new string('=', 4 - t.Length % 4);
        try { return Convert.FromBase64String(t); } catch { return null; }
    }

    /// <summary>Текст, если байты — корректный UTF-8, иначе hex.</summary>
    public static (string Text, bool IsText) Describe(byte[] b)
    {
        try
        {
            var s = new UTF8Encoding(false, true).GetString(b);
            return s.Contains('\0') ? (Hex(b, " "), false) : (s, true);
        }
        catch { return (Hex(b, " "), false); }
    }

    public static string Hex(byte[] b, string sep = "") => string.Join(sep, b.Select(x => x.ToString("x2")));

    public static readonly string[] Algos = ["MD5", "SHA-1", "SHA-256", "SHA-384", "SHA-512"];

    static IncrementalHash Make(string a) => IncrementalHash.CreateHash(a switch
    {
        "MD5" => HashAlgorithmName.MD5, "SHA-1" => HashAlgorithmName.SHA1, "SHA-256" => HashAlgorithmName.SHA256,
        "SHA-384" => HashAlgorithmName.SHA384, _ => HashAlgorithmName.SHA512,
    });

    public static List<(string, string)> Hashes(byte[] b) => Algos.Select(a =>
    {
        using var h = Make(a);
        h.AppendData(b);
        return (a, Hex(h.GetHashAndReset()));
    }).ToList();

    public static List<(string, string)> HashStream(Stream s, long size, Action<double> progress, CancellationToken ct)
    {
        var hs = Algos.Select(Make).ToList();
        var buf = new byte[1 << 20];
        long done = 0; int n;
        var last = DateTime.UtcNow;
        while ((n = s.Read(buf, 0, buf.Length)) > 0)
        {
            ct.ThrowIfCancellationRequested();
            foreach (var h in hs) h.AppendData(buf, 0, n);
            done += n;
            if (size > 0 && (DateTime.UtcNow - last).TotalMilliseconds > 100) { last = DateTime.UtcNow; progress((double)done / size); }
        }
        var res = Algos.Select((a, i) => (a, Hex(hs[i].GetHashAndReset()))).ToList();
        foreach (var h in hs) h.Dispose();
        return res;
    }

    public sealed record Jwt(string Header, string Payload, List<(string, string)> Claims, string Status, bool Expired);

    public static Jwt? DecodeJwt(string raw)
    {
        var token = raw.Trim();
        if (token.StartsWith("bearer ", StringComparison.OrdinalIgnoreCase)) token = token[7..].Trim();
        var parts = token.Split('.');
        if (parts.Length != 3 && parts.Length != 5) return null;
        var h = B64Decode(parts[0]);
        var p = B64Decode(parts[1]);
        if (h == null || p == null) return null;
        if (parts.Length == 5) return new Jwt(Pretty(h), "", [], "JWE: содержимое зашифровано, читается только заголовок", false);
        JsonObject? obj;
        try { obj = JsonNode.Parse(p) as JsonObject; } catch { obj = null; }
        if (obj == null) return new Jwt(Pretty(h), Pretty(p), [], "", false);
        var now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0;
        var names = new Dictionary<string, string> { ["iat"] = "Выдан (iat)", ["nbf"] = "Действует с (nbf)", ["exp"] = "Истекает (exp)" };
        var claims = new List<(string, string)>();
        var expired = false;
        foreach (var k in new[] { "iat", "nbf", "exp" })
        {
            if (obj[k] is not JsonValue jv || !jv.TryGetValue<double>(out var v)) continue;
            claims.Add((names[k], $"{FullDate(v)} ({Relative(v - now)})"));
            if (k == "exp") expired = v < now;
        }
        foreach (var k in new[] { "iss", "sub", "aud" })
            if (obj[k] is { } n) claims.Add((k, n is JsonValue sv && sv.TryGetValue<string>(out var str) ? str : n.ToJsonString()));
        var status = obj["exp"] == null ? "Срок действия не указан" : expired ? "Токен истёк" : "Токен действителен по времени";
        return new Jwt(Pretty(h), Pretty(p), claims, status, expired);
    }

    static readonly JsonSerializerOptions Indented = new() { WriteIndented = true, Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

    public static string Pretty(byte[] b)
    {
        try
        {
            var s = Encoding.UTF8.GetString(b).Trim();
            if (s.StartsWith('{') || s.StartsWith('[')) return JsonNode.Parse(s)!.ToJsonString(Indented);
        }
        catch { }
        return Describe(b).Text;
    }

    static readonly CultureInfo Ru = CultureInfo.GetCultureInfo("ru-RU");

    public static string FullDate(double sec, bool utc = false)
    {
        var d = DateTimeOffset.FromUnixTimeMilliseconds((long)(sec * 1000));
        return utc ? d.UtcDateTime.ToString("d MMMM yyyy, HH:mm:ss", Ru) + " UTC" : d.LocalDateTime.ToString("d MMMM yyyy, HH:mm:ss", Ru);
    }

    public static string Relative(double diff)
    {
        var a = Math.Abs(diff);
        if (a < 60) return diff >= 0 ? "через несколько секунд" : "только что";
        var (n, f) = a < 3600 ? ((long)(a / 60), new[] { "минуту", "минуты", "минут" })
            : a < 86400 ? ((long)(a / 3600), new[] { "час", "часа", "часов" })
            : a < 86400 * 365 ? ((long)(a / 86400), new[] { "день", "дня", "дней" })
            : ((long)(a / (86400 * 365.25)), new[] { "год", "года", "лет" });
        var w = Fmt.Plural(n, f[0], f[1], f[2]);
        return diff >= 0 ? $"через {w}" : $"{w} назад";
    }

    /// <summary>Unix-время (с, мс, мкс) или дата. Возвращает секунды и способ распознавания.</summary>
    public static (double Sec, string How)? ParseTime(string raw)
    {
        var s = raw.Trim();
        if (double.TryParse(s, NumberStyles.Float, CultureInfo.InvariantCulture, out var n))
            return Math.Abs(n) < 1e11 ? (n, "секунды") : Math.Abs(n) < 1e14 ? (n / 1000, "миллисекунды") : (n / 1e6, "микросекунды");
        if (s.Contains('T') && DateTimeOffset.TryParse(s, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var iso))
            return (iso.ToUnixTimeMilliseconds() / 1000.0, "ISO 8601");
        foreach (var f in new[] { "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd", "dd.MM.yyyy HH:mm:ss", "dd.MM.yyyy HH:mm", "dd.MM.yyyy" })
            if (DateTime.TryParseExact(s, f, CultureInfo.InvariantCulture, DateTimeStyles.AssumeLocal, out var d))
                return (new DateTimeOffset(d).ToUnixTimeMilliseconds() / 1000.0, "местное время");
        return null;
    }

    const string Similar = "Il1O0o";
    public const string Symbols = "!@#$%^&*()-_=+[]{};:,.?/";

    public static List<string> Alphabet(bool upper, bool lower, bool digits, bool sym, bool noSimilar)
    {
        var sets = new List<string>();
        if (upper) sets.Add("ABCDEFGHIJKLMNOPQRSTUVWXYZ");
        if (lower) sets.Add("abcdefghijklmnopqrstuvwxyz");
        if (digits) sets.Add("0123456789");
        if (sym) sets.Add(Symbols);
        return sets.Select(s => noSimilar ? new string(s.Where(c => !Similar.Contains(c)).ToArray()) : s).Where(s => s.Length > 0).ToList();
    }

    /// <summary>Криптостойкий генератор; хотя бы один символ из каждого набора.</summary>
    public static string Password(int length, List<string> sets)
    {
        if (sets.Count == 0 || length < sets.Count) return "";
        var all = string.Concat(sets);
        var chars = sets.Select(s => s[RandomNumberGenerator.GetInt32(s.Length)]).ToList();
        while (chars.Count < length) chars.Add(all[RandomNumberGenerator.GetInt32(all.Length)]);
        for (var i = chars.Count - 1; i > 0; i--)
        {
            var j = RandomNumberGenerator.GetInt32(i + 1);
            (chars[i], chars[j]) = (chars[j], chars[i]);
        }
        return new string(chars.ToArray());
    }

    public static double Entropy(int length, List<string> sets)
    {
        var n = sets.Sum(s => s.Length);
        return n > 1 ? length * Math.Log2(n) : 0;
    }

    public static (string, IBrush) Strength(double bits) =>
        bits < 45 ? ("слабый", Ui.Red) : bits < 70 ? ("средний", Ui.Orange) : bits < 100 ? ("сильный", Ui.Green) : ("очень сильный", Ui.Green);
}

public sealed class ConvertersTool : ToolView
{
    static readonly string[] Modes = ["Base64", "Хэши", "JWT", "Время", "Пароли", "UUID"];
    readonly ContentControl _page = new();
    readonly Ui.Segmented _mode;
    readonly Func<string>[] _reports = new Func<string>[6];

    public ConvertersTool()
    {
        var pages = new Control[] { Base64Page(), HashPage(), JwtPage(), TimePage(), PasswordPage(), UuidPage() };
        _mode = new Ui.Segmented(Modes, 0, i => _page.Content = pages[i]);
        _page.Content = pages[0];
        Content = Ui.Scroll(Ui.V(14, _mode, _page));
    }

    static TextBox Area(string text = "", bool readOnly = false, double minHeight = 90) => new()
    {
        Text = text, AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, FontFamily = Ui.Mono, FontSize = 13,
        MinHeight = minHeight, IsReadOnly = readOnly,
    };

    static Control Out(string title, TextBox box) =>
        Ui.V(4, Ui.Row(6, Ui.Caption(title), Ui.CopyButton(() => box.Text ?? "")), box);

    Control Base64Page()
    {
        var input = Area("Привет, SysAdmin!");
        var output = Area(readOnly: true);
        var info = Ui.Caption("");
        bool decode = false, urlSafe = false;
        void Update()
        {
            var s = input.Text ?? "";
            if (!decode) { output.Text = Converters.B64Encode(s, urlSafe); info.Text = $"{Encoding.UTF8.GetByteCount(s)} байт → {output.Text.Length} символов"; return; }
            var b = Converters.B64Decode(s);
            if (b == null) { output.Text = ""; info.Text = s.Trim().Length == 0 ? "" : "Это не Base64"; info.Foreground = Ui.Red; return; }
            var (t, isText) = Converters.Describe(b);
            output.Text = t;
            info.Foreground = Ui.Secondary;
            info.Text = $"{b.Length} байт" + (isText ? ", текст UTF-8" : ", двоичные данные (hex)");
        }
        input.TextChanged += (_, _) => Update();
        var dir = new Ui.Segmented(["Кодировать", "Декодировать"], 0, i => { decode = i == 1; Update(); });
        Update();
        _reports[0] = () => $"Base64 ({(decode ? "декодирование" : "кодирование")})\n\nВход:\n{input.Text}\n\nРезультат:\n{output.Text}\n";
        return Ui.V(10, Ui.H(14, dir, Ui.Check("URL-safe (без + / =)", false, v => { urlSafe = v; Update(); })),
            Ui.V(4, Ui.Caption("Вход"), input), Out("Результат", output), info);
    }

    Control HashPage()
    {
        var input = Area("hello", minHeight: 70);
        var compare = Ui.Field("Вставьте ожидаемый хэш для сравнения");
        var textTable = Ui.V(4);
        var fileBox = Ui.V(6);
        var fileName = Ui.Text("", 13);
        var progress = new ProgressBar { Minimum = 0, Maximum = 1, Height = 6, IsVisible = false };
        List<(string, string)> textHashes = [], fileHashes = [];

        void Rows(StackPanel panel, List<(string, string)> hashes)
        {
            panel.Children.Clear();
            var cmp = (compare.Text ?? "").Trim().ToLowerInvariant().Replace(":", "").Replace(" ", "");
            foreach (var (a, h) in hashes)
            {
                var match = cmp.Length > 0 && cmp == h;
                var g = new Grid { ColumnDefinitions = new("80,*,auto"), Margin = new Thickness(0, 2) };
                g.Children.Add(Ui.Text(a, 12, Ui.Secondary));
                var t = new SelectableTextBlock { Text = h, FontFamily = Ui.Mono, FontSize = 12, TextWrapping = TextWrapping.Wrap, Foreground = match ? Ui.Green : Ui.Primary };
                Grid.SetColumn(t, 1); g.Children.Add(t);
                var c = Ui.CopyButton(() => h);
                Grid.SetColumn(c, 2); g.Children.Add(c);
                panel.Children.Add(g);
            }
            if (cmp.Length > 0 && hashes.Count > 0)
                panel.Children.Add(hashes.Any(x => x.Item2 == cmp) ? Ui.Text("✓ Совпадает", 13, Ui.Green) : Ui.Text("✗ Не совпадает ни с одним", 13, Ui.Red));
        }
        void Update() { textHashes = Converters.Hashes(Encoding.UTF8.GetBytes(input.Text ?? "")); Rows(textTable, textHashes); if (fileHashes.Count > 0) Rows(fileBox, fileHashes); }
        input.TextChanged += (_, _) => Update();
        compare.TextChanged += (_, _) => Update();
        Update();

        async void PickFile()
        {
            var top = TopLevel.GetTopLevel(this);
            if (top == null) return;
            var files = await top.StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions { Title = "Файл для хэширования", AllowMultiple = false });
            if (files.Count == 0) return;
            var f = files[0];
            fileName.Text = f.Name;
            fileBox.Children.Clear();
            progress.IsVisible = true; progress.Value = 0;
            try
            {
                var props = await f.GetBasicPropertiesAsync();
                var size = (long)(props.Size ?? 0);
                await using var s = await f.OpenReadAsync();
                fileHashes = await Task.Run(() => Converters.HashStream(s, size, p => Ui.Post(() => progress.Value = p), CancellationToken.None));
                fileName.Text = $"{f.Name} · {Fmt.Bytes(size)}";
                Rows(fileBox, fileHashes);
            }
            catch (Exception e) { fileName.Text = $"{f.Name}: не удалось прочитать ({e.Message})"; }
            progress.IsVisible = false;
        }

        _reports[1] = () => "Хэши текста:\n" + string.Join("\n", textHashes.Select(h => $"{h.Item1}: {h.Item2}")) +
                            (fileHashes.Count > 0 ? $"\n\nФайл {fileName.Text}:\n" + string.Join("\n", fileHashes.Select(h => $"{h.Item1}: {h.Item2}")) : "") + "\n";
        return Ui.V(10,
            Ui.V(4, Ui.Caption("Текст (UTF-8)"), input), textTable, compare,
            Ui.Card("Хэш файла", Ui.H(10, Ui.Button("Выбрать файл…", PickFile, MaterialIconKind.FileOutline), fileName), progress, fileBox,
                Ui.Caption("Файл читается локально и никуда не отправляется.")));
    }

    Control JwtPage()
    {
        var input = Area(Converters.B64Encode("""{"alg":"HS256","typ":"JWT"}""", true) + "." +
                         Converters.B64Encode("""{"sub":"admin","name":"SysAdmin Tool","iat":1735689600,"exp":1893456000}""", true) + ".signature");
        var outBox = Ui.V(10);
        Converters.Jwt? last = null;
        void Update()
        {
            outBox.Children.Clear();
            var j = last = Converters.DecodeJwt(input.Text ?? "");
            if (j == null) { if ((input.Text ?? "").Trim().Length > 0) outBox.Children.Add(Ui.Text("Это не JWT: нужен токен вида xxxxx.yyyyy.zzzzz", 13, Ui.Red)); return; }
            if (j.Status.Length > 0) outBox.Children.Add(Ui.Text(j.Status, 14, j.Expired ? Ui.Red : j.Status.StartsWith("Токен действ") ? Ui.Green : Ui.Orange, FontWeight.SemiBold));
            if (j.Claims.Count > 0) outBox.Children.Add(Ui.CardOf(Ui.V(3, j.Claims.Select(c => (Control)Ui.Kv(c.Item1, c.Item2, 170, mono: false)).ToArray())));
            outBox.Children.Add(Out("Заголовок", Area(j.Header, true, 60)));
            if (j.Payload.Length > 0) outBox.Children.Add(Out("Данные (payload)", Area(j.Payload, true)));
            outBox.Children.Add(Ui.Caption("Подпись не проверяется: для этого нужен секрет или открытый ключ издателя. Токен никуда не отправляется."));
        }
        input.TextChanged += (_, _) => Update();
        Update();
        _reports[2] = () => last == null ? "" : $"JWT\n{last.Status}\n\n" + string.Join("\n", last.Claims.Select(c => $"{c.Item1}: {c.Item2}")) +
                                                $"\n\nЗаголовок:\n{last.Header}\n\nДанные:\n{last.Payload}\n";
        return Ui.V(10, Ui.V(4, Ui.Caption("Токен (можно с «Bearer »)"), input), outBox);
    }

    Control TimePage()
    {
        var input = Ui.Field("Unix-время или дата: 1700000000, 2025-01-31 12:00, 31.01.2025", DateTimeOffset.UtcNow.ToUnixTimeSeconds().ToString());
        var outBox = Ui.V(4);
        var nowText = Ui.Text("", 13, Ui.Secondary, mono: true);
        string report = "";
        void Update()
        {
            outBox.Children.Clear();
            var p = Converters.ParseTime(input.Text ?? "");
            if (p == null) { report = ""; if ((input.Text ?? "").Trim().Length > 0) outBox.Children.Add(Ui.Text("Не удалось распознать время", 13, Ui.Red)); return; }
            var (sec, how) = p.Value;
            var now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0;
            var iso = DateTimeOffset.FromUnixTimeMilliseconds((long)(sec * 1000)).UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture);
            var rows = new (string, string)[]
            {
                ("Распознано как", how),
                ("Местное время", Converters.FullDate(sec)),
                ("UTC", Converters.FullDate(sec, true)),
                ("ISO 8601", iso),
                ("Unix, секунды", ((long)Math.Floor(sec)).ToString()),
                ("Unix, миллисекунды", ((long)Math.Floor(sec * 1000)).ToString()),
                ("Относительно сейчас", Converters.Relative(sec - now)),
            };
            foreach (var (k, v) in rows)
            {
                var g = Ui.Kv(k, v, 190);
                var c = Ui.CopyButton(() => v);
                outBox.Children.Add(Ui.Row(6, g, c));
            }
            report = "Время: " + input.Text + "\n\n" + string.Join("\n", rows.Select(r => $"{r.Item1}: {r.Item2}")) + "\n";
        }
        input.TextChanged += (_, _) => Update();
        Update();
        var timer = new Avalonia.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        timer.Tick += (_, _) => nowText.Text = $"Сейчас: {DateTimeOffset.UtcNow.ToUnixTimeSeconds()}";
        timer.Start();
        nowText.Text = $"Сейчас: {DateTimeOffset.UtcNow.ToUnixTimeSeconds()}";
        _reports[3] = () => report;
        return Ui.V(10, Ui.Row(8, input, Ui.Button("Сейчас", () => input.Text = DateTimeOffset.UtcNow.ToUnixTimeSeconds().ToString(), MaterialIconKind.ClockOutline)),
            nowText, Ui.CardOf(outBox));
    }

    Control PasswordPage()
    {
        int length = 20; bool up = true, lo = true, dg = true, sy = true, ns = false;
        var list = Ui.V(4);
        var strength = Ui.Text("", 13);
        var lenText = Ui.Text("20", 13, mono: true);
        var slider = new Slider { Minimum = 6, Maximum = 64, Value = 20, IsSnapToTickEnabled = true, TickFrequency = 1, Width = 300 };
        List<string> pw = [];
        void Gen()
        {
            var sets = Converters.Alphabet(up, lo, dg, sy, ns);
            pw = Enumerable.Range(0, 5).Select(_ => Converters.Password(length, sets)).ToList();
            list.Children.Clear();
            foreach (var p in pw)
            {
                var c = Ui.CopyButton(() => p);
                list.Children.Add(Ui.Row(6, new SelectableTextBlock { Text = p, FontFamily = Ui.Mono, FontSize = 14, VerticalAlignment = VerticalAlignment.Center }, c));
            }
            var bits = Converters.Entropy(length, sets);
            var (w, col) = Converters.Strength(bits);
            strength.Text = sets.Count == 0 ? "Выберите хотя бы один набор символов" : $"Стойкость: {w} (≈{bits:0} бит энтропии)";
            strength.Foreground = sets.Count == 0 ? Ui.Red : col;
        }
        slider.PropertyChanged += (_, e) => { if (e.Property == Slider.ValueProperty) { length = (int)slider.Value; lenText.Text = length.ToString(); Gen(); } };
        Gen();
        _reports[4] = () => "";
        return Ui.V(10,
            Ui.H(10, Ui.Caption("Длина"), slider, lenText),
            new WrapPanel
            {
                Children =
                {
                    Ui.Check("A–Z", true, v => { up = v; Gen(); }), Ui.Check("a–z", true, v => { lo = v; Gen(); }),
                    Ui.Check("0–9", true, v => { dg = v; Gen(); }), Ui.Check("Символы " + Converters.Symbols, true, v => { sy = v; Gen(); }),
                    Ui.Check("Без похожих (Il1O0o)", false, v => { ns = v; Gen(); }),
                },
            }.Also(w => { foreach (var c in w.Children) c.Margin = new Thickness(0, 0, 16, 0); }),
            Ui.Button("Сгенерировать", Gen, MaterialIconKind.Refresh, accent: true),
            Ui.CardOf(list), strength,
            Ui.Caption("Пароли создаются криптостойким генератором прямо на компьютере и нигде не сохраняются; в отчёт они не попадают."));
    }

    Control UuidPage()
    {
        int count = 5; bool upper = false;
        var box = Area(readOnly: true, minHeight: 140);
        var countField = Ui.Field("", "5", 70);
        void Gen()
        {
            count = int.TryParse(countField.Text, out var n) ? Math.Clamp(n, 1, 100) : 5;
            box.Text = string.Join("\n", Enumerable.Range(0, count).Select(_ => upper ? Guid.NewGuid().ToString().ToUpperInvariant() : Guid.NewGuid().ToString()));
        }
        countField.OnEnter(Gen);
        Gen();
        _reports[5] = () => "UUID v4:\n" + box.Text + "\n";
        return Ui.V(10,
            Ui.H(10, Ui.Caption("Количество"), countField, Ui.Check("ПРОПИСНЫЕ", false, v => { upper = v; Gen(); }),
                Ui.Button("Сгенерировать", Gen, MaterialIconKind.Refresh, accent: true)),
            Out("UUID версии 4 (случайные)", box));
    }

    public override string? Report() => _reports[_mode.Selected]?.Invoke() ?? "";
}
