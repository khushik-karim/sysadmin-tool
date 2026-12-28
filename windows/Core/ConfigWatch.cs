using System.Globalization;
using System.Net.Sockets;
using System.Text.Json.Serialization;
using Renci.SshNet;
using Renci.SshNet.Common;
using SysAdminTool.Tools;

namespace SysAdminTool.Core;

/// <summary>Копии настроек сетевого оборудования: забирает их по SSH, хранит версии и сообщает об изменениях. Работает в потоке интерфейса.</summary>
public static class ConfigWatch
{
    public sealed record Kind(string Id, string Title, string Command);
    public static readonly Kind[] Kinds =
    [
        new("mikrotik", "MikroTik", "/export"), new("cisco", "Cisco IOS", "show running-config"), new("huawei", "Huawei", "display current-configuration"),
        new("juniper", "Juniper", "show configuration | display set | no-more"), new("fortigate", "FortiGate", "show"),
        new("edgeos", "EdgeOS / VyOS", "/opt/vyatta/bin/vyatta-op-cmd-wrapper show configuration commands"), new("openwrt", "OpenWrt", "uci export"), new("custom", "Своя команда", ""),
    ];

    public sealed class Device
    {
        public string Id = Guid.NewGuid().ToString();
        public string Name = "", Host = "", User = "admin", Type = "mikrotik", Command = "";
        public int Port = 22;
        /// <summary>Файл закрытого ключа SSH; пусто — вход по паролю.</summary>
        public string KeyFile = "";
        /// <summary>Пароль; в файле настроек зашифрован ключом учётной записи Windows.</summary>
        public string Secured = "";
        /// <summary>Отпечаток ключа устройства, запомненный при первом входе.</summary>
        public string Fingerprint = "";
        public DateTime? Checked;
        public string? Error;
        public int Failures;
        [JsonIgnore] public string Password { get => Secret.Unprotect(Secured); set => Secured = Secret.Protect(value); }
        [JsonIgnore] public string Title => Name.Length > 0 ? Name : Host;
        [JsonIgnore] public Kind Kind => Kinds.FirstOrDefault(k => k.Id == Type) ?? Kinds[0];
        [JsonIgnore] public string Run => Type == "custom" ? Command : Kind.Command;
    }

    public sealed record Version(string File, DateTime Date);

    /// <summary>Раз в сколько часов снимать; 0 — только вручную.</summary>
    public static readonly int[] Schedules = [0, 6, 24, 168];
    public const int MaxVersions = 100;
    public const string KeyChanged = "ключ устройства изменился";

    public static event Action? Changed;
    public static readonly List<Device> List = Prefs.List<Device>("configs.list");
    static readonly Dictionary<string, List<Version>> Cache = [];
    static readonly HashSet<string> Active = [];
    public static bool Busy(string id) => Active.Contains(id);
    public static bool AnyBusy => Active.Count > 0;

    public static int Every
    {
        get => (int)Prefs.Long("configs.every") is var e && Schedules.Contains(e) ? e : 0;
        set => Prefs.SetLong("configs.every", value);
    }
    public static string Title(int h) => h switch { 0 => "только вручную", 6 => "каждые 6 часов", 24 => "раз в сутки", _ => "раз в неделю" };

    // ---------- Файлы ----------

    const string Stamp = "yyyyMMdd-HHmmss";
    static string Dir(string id) => Path.Combine(Prefs.Dir, "configs", id);

    public static List<Version> Versions(string id)
    {
        if (Cache.TryGetValue(id, out var l)) return l;
        l = [];
        if (Directory.Exists(Dir(id)))
            foreach (var f in Directory.GetFiles(Dir(id), "*.txt"))
                if (DateTime.TryParseExact(Path.GetFileNameWithoutExtension(f), Stamp, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out var d)) l.Add(new(f, d));
        l.Sort((a, b) => b.Date.CompareTo(a.Date));
        return Cache[id] = l;
    }

    public static string Text(Version v) { try { return File.ReadAllText(v.File); } catch (IOException) { return ""; } }

    /// <summary>Предыдущая версия того же устройства.</summary>
    public static Version? Previous(string id, Version v) => Versions(id) is var l && l.IndexOf(v) is >= 0 and var i && i + 1 < l.Count ? l[i + 1] : null;

    // ---------- Список ----------

    static void Store() { Prefs.SetList("configs.list", List); Changed?.Invoke(); }

    /// <summary>Текст ошибки или null.</summary>
    public static string? Save(Device? old, Device d)
    {
        if (Validator.Host(d.Host) is not { Length: > 0 } h) return "Укажите адрес устройства";
        d.Host = h; d.Name = d.Name.Trim(); d.User = d.User.Trim(); d.Command = d.Command.Trim(); d.KeyFile = d.KeyFile.Trim();
        if (d.Name.Length > 80) d.Name = d.Name[..80];
        if (d.Port is < 1 or > 65535) return "Порт — число от 1 до 65535";
        if (d.User.Length == 0 || d.User.Any(char.IsWhiteSpace)) return "Укажите имя пользователя";
        if (d.Type == "custom" && (d.Command.Length == 0 || d.Command.Contains('\n'))) return "Введите команду, которая выводит настройки";
        if (d.KeyFile.Length == 0 && d.Password.Length == 0) return "Введите пароль или выберите файл ключа";
        if (d.KeyFile.Length > 0 && !File.Exists(d.KeyFile)) return "Файл ключа не найден";
        if (List.Any(x => x != old && x.Host == d.Host && x.Port == d.Port)) return "Это устройство уже есть в списке";
        if (old != null)
        {
            d.Id = old.Id; d.Checked = old.Checked;
            if (old.Host == d.Host && old.Port == d.Port) d.Fingerprint = old.Fingerprint;
            if (List.IndexOf(old) is >= 0 and var i) List[i] = d; else List.Add(d);
        }
        else List.Add(d);
        Store();
        return null;
    }

    /// <summary>Вместе с устройством удаляются все его копии.</summary>
    public static void Remove(Device d)
    {
        List.RemoveAll(x => x.Id == d.Id); Cache.Remove(d.Id);
        try { if (Directory.Exists(Dir(d.Id))) Directory.Delete(Dir(d.Id), true); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        Store();
    }

    /// <summary>Ключ устройства сменился законно (сброс, замена): при следующем входе запомним новый.</summary>
    public static void ForgetHost(Device d) { d.Fingerprint = ""; Store(); }

    // ---------- Снятие ----------

    public static async Task Check(Device d)
    {
        if (!Active.Add(d.Id)) return;
        Changed?.Invoke();
        try
        {
            var (text, problem, print) = await Task.Run(() => Fetch(d));
            // Пока шёл опрос, устройство могли удалить или изменить.
            if (!List.Contains(d)) return;
            if (print.Length > 0) d.Fingerprint = print;
            d.Checked = DateTime.UtcNow;
            if (problem == null)
                try { Keep(text, d); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { problem = $"не удалось записать файл: {e.Message}"; }
            d.Error = problem;
            d.Failures = problem == null ? 0 : d.Failures + 1;
            // О первой неудаче не сообщаем: устройство могло перезагружаться.
            if (problem != null && d.Failures == 2) Tell("🟠", $"Не удаётся снять настройки: {d.Title}", char.ToUpper(problem[0]) + problem[1..]);
        }
        finally { Active.Remove(d.Id); Store(); }
    }

    static void Keep(string text, Device d)
    {
        var fresh = ConfigText.Lines(text);
        var old = Versions(d.Id).FirstOrDefault() is { } v ? ConfigText.Lines(Text(v)) : null;
        if (old != null && old.SequenceEqual(fresh)) return;
        Directory.CreateDirectory(Dir(d.Id));
        File.WriteAllText(Path.Combine(Dir(d.Id), DateTime.UtcNow.ToString(Stamp, CultureInfo.InvariantCulture) + ".txt"), text);
        Cache.Remove(d.Id);
        var l = Versions(d.Id);
        while (l.Count > MaxVersions) { File.Delete(l[^1].File); l.RemoveAt(l.Count - 1); }
        if (old == null) return;
        var (add, del) = ConfigText.Counts(ConfigText.Diff(old, fresh));
        Tell("🟣", $"Изменились настройки: {d.Title}", $"Добавлено строк: {add}, убрано: {del}. Что именно — в «Копиях конфигураций».");
    }

    /// <summary>Сами настройки в уведомления не попадают: в них бывают пароли.</summary>
    static void Tell(string mark, string title, string body) { Notifier.Send(title, body); Telegram.Note($"{mark} {title}\n{body}"); }

    static (string Text, string? Error, string Print) Fetch(Device d)
    {
        string print = ""; var changed = false;
        try
        {
            var pass = d.Password;
            var ask = new KeyboardInteractiveAuthenticationMethod(d.User);
            ask.AuthenticationPrompt += (_, e) => { foreach (var p in e.Prompts) p.Response = pass; };
            AuthenticationMethod[] auth = d.KeyFile.Length > 0
                ? [new PrivateKeyAuthenticationMethod(d.User, new ModernFirst(pass.Length > 0 ? new PrivateKeyFile(d.KeyFile, pass) : new PrivateKeyFile(d.KeyFile)))]
                : [new PasswordAuthenticationMethod(d.User, pass), ask];
            using var ssh = new SshClient(new ConnectionInfo(d.Host, d.Port, d.User, auth) { Timeout = TimeSpan.FromSeconds(10) });
            ssh.KeepAliveInterval = TimeSpan.FromSeconds(10);
            // Ключ сверяем до отправки пароля.
            ssh.HostKeyReceived += (_, e) => { print = e.FingerPrintSHA256; changed = d.Fingerprint.Length > 0 && d.Fingerprint != print; e.CanTrust = !changed; };
            ssh.Connect();
            using var cmd = ssh.CreateCommand(d.Run);
            cmd.CommandTimeout = TimeSpan.FromSeconds(120);
            var broken = false;
            try { cmd.Execute(); } catch (SshConnectionException) { broken = true; }
            var text = ConfigText.Clean(cmd.Result);
            if (broken && !ConfigText.Finished(text)) return ("", "соединение оборвалось", print);
            return (text, ConfigText.Problem(text, d.Type == "custom"), print);
        }
        catch (Exception e) { return ("", changed ? KeyChanged : Explain(e), changed ? "" : print); }
    }

    /// <summary>Строгие серверы рвут связь, если первым предложить устаревший ssh-rsa: он идёт последним.</summary>
    sealed class ModernFirst(PrivateKeyFile key) : IPrivateKeySource
    {
        public IReadOnlyCollection<Renci.SshNet.Security.HostAlgorithm> HostKeyAlgorithms { get; } = key.HostKeyAlgorithms.OrderBy(a => a.Name == "ssh-rsa").ToList();
    }

    static string Explain(Exception e) => e switch
    {
        SshConnectionException { DisconnectReason: Renci.SshNet.Messages.Transport.DisconnectReason.NoMoreAuthenticationMethodsAvailable } or SshAuthenticationException => "не подошли имя, пароль или ключ",
        SshPassPhraseNullOrEmptyException => "файл ключа не читается: проверьте его и пароль к нему",
        SocketException { SocketErrorCode: SocketError.ConnectionRefused } => "порт SSH закрыт",
        SocketException { SocketErrorCode: SocketError.HostNotFound or SocketError.NoData or SocketError.TryAgain } => "имя не найдено в DNS",
        SocketException { SocketErrorCode: SocketError.ConnectionReset } => "соединение оборвалось",
        SocketException => "нет ответа",
        SshOperationTimeoutException when e.Message.Contains("Command", StringComparison.OrdinalIgnoreCase) => "устройство отвечало слишком долго",
        SshOperationTimeoutException => "нет ответа",
        SshConnectionException when e.Message.Contains("negotiation", StringComparison.OrdinalIgnoreCase) || e.Message.Contains("matching", StringComparison.OrdinalIgnoreCase) => "у устройства слишком старый SSH: нет общих алгоритмов",
        SshConnectionException => "соединение оборвалось",
        SshException or InvalidOperationException or NotSupportedException or System.Security.Cryptography.CryptographicException when e.StackTrace?.Contains("PrivateKeyFile") == true => "файл ключа не читается: проверьте его и пароль к нему",
        _ => e.Message.Length > 160 ? e.Message[..160] : e.Message,
    };

    // ---------- Расписание ----------

    static bool Due(Device d) =>
        // После неудачи повторяем через час, но не чаще расписания.
        Every > 0 && (d.Checked is not { } c || (DateTime.UtcNow - c).TotalHours >= (d.Failures > 0 ? 1 : Every));

    public static async void Start()
    {
        while (true)
        {
            await Task.Delay(TimeSpan.FromSeconds(30));
            // В тихие часы не снимаем: уведомление всё равно пришлось бы откладывать.
            if (QuietHours.Active || !List.Any(Due) || await Task.Run(NetInfo.Gateway) == null) continue;
            foreach (var d in List.Where(Due).ToList()) if (List.Contains(d)) await Check(d);
        }
    }

    public static async Task CheckAll() { foreach (var d in List.ToList()) if (List.Contains(d)) await Check(d); }

    /// <summary>Для сводки: у кого менялись настройки и с кого их не снять.</summary>
    public static List<string> Digest(DateTime since) => List.Select(d =>
    {
        var l = Versions(d.Id);
        var n = l.Take(Math.Max(0, l.Count - 1)).Count(v => v.Date >= since);
        var s = new[] { n > 0 ? $"изменений: {n}" : null, d.Failures > 1 ? $"не снимаются: {d.Error}" : null }.OfType<string>().ToList();
        return s.Count == 0 ? null : $"{d.Title}: {string.Join(", ", s)}";
    }).OfType<string>().ToList();
}
