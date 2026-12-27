using System.Buffers.Binary;
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;

namespace SysAdminTool.Core;

public enum LanPhase { Ping, Down, Up, Done }
public sealed record LanPeer(string Ip, int Port, string System, string Name);
public sealed class LanSpeedException(string text) : Exception(text);

public sealed record LanResult
{
    public LanPhase Phase { get; set; }
    public string System { get; set; } = "";
    public string Name { get; set; } = "";
    public double? Ping, Jitter, Loaded, Down, Up, Live;
    public List<double?> DownSeries = [], UpSeries = [];
    public long Bytes;
    /// <summary>Копия для экрана: списки растут в другом потоке.</summary>
    public LanResult Copy() => this with { DownSeries = [.. DownSeries], UpSeries = [.. UpSeries] };
    public string Title => System.Length == 0 ? Name : $"{Name} ({System})";
}

/// <summary>
/// Скорость между двумя устройствами с этой программой. Обмен одинаков на macOS, Windows и Android:
/// TCP 47813, первая строка «SATLAN1 ОПЕРАЦИЯ сеанс мс имя», ответ «OK система|имя» или «BUSY».
/// PING — эхо по байту; DOWN — данные отсюда заданное время; UP — данные сюда, обратно каждые 250 мс
/// идут отметки (мс и байты, по 8 байт). Скорость всегда считает получатель: у отправителя её завышают буферы.
/// Если у принимающей стороны задан код (агент), до «OK» она пишет «AUTH случайная_строка», а в ответ ждёт подпись
/// HMAC-SHA256 этой строки и запроса: сам код по сети не идёт. Неверная подпись — «DENIED».
/// Поиск: UDP на том же порту, «SATLAN1?» → «SATLAN1!порт|система|имя».
/// </summary>
public static class LanSpeed
{
    public const int Port = 47813, Streams = 4, Chunk = 128 * 1024, Warmup = 1500;
    public const string SystemName = "Windows";

    public static string DeviceName => Clean(Environment.MachineName);

    /// <summary>Имя пришло из сети: одна строка, без управляющих символов и не длиннее 60 знаков.</summary>
    public static string Clean(string s)
    {
        var t = string.Concat(s.Select(c => char.IsControl(c) || c == '|' || char.GetUnicodeCategory(c) is global::System.Globalization.UnicodeCategory.Format
            or global::System.Globalization.UnicodeCategory.LineSeparator or global::System.Globalization.UnicodeCategory.ParagraphSeparator ? ' ' : c)).Trim();
        return t.Length > 60 ? t[..60] : t;
    }

    public static bool Allowed(IPAddress a)
    {
        if (a.IsIPv4MappedToIPv6) a = a.MapToIPv4();
        var b = a.GetAddressBytes();
        // 100.64/10 — адреса Tailscale и подобных сетей.
        return b.Length == 4 && (IPAddress.IsLoopback(a) || IPv4.IsPrivate(a.ToString()) || b[0] == 100 && b[1] is >= 64 and < 128);
    }

    static IEnumerable<(IPAddress Ip, int Prefix)> Nets() => NetInfo.Interfaces().Where(i => i.Up)
        .SelectMany(i => i.V4.Select((a, n) => (IPAddress.Parse(a), n < i.Prefixes.Count ? i.Prefixes[n] : 24)));

    public static List<string> OwnAddresses() => Nets().Where(n => Allowed(n.Ip)).Select(n => n.Ip.ToString()).Where(a => !a.StartsWith("169.254.")).ToList();

    public static double? Median(IEnumerable<double> a)
    {
        var s = a.OrderBy(x => x).ToList();
        return s.Count == 0 ? null : s.Count % 2 == 1 ? s[s.Count / 2] : (s[s.Count / 2 - 1] + s[s.Count / 2]) / 2;
    }

    public static List<(RTone, string)> Notes(LanResult r)
    {
        var n = new List<(RTone, string)>();
        if (r.Down is not { } d || r.Up is not { } u) return n;
        double lo = Math.Min(d, u), hi = Math.Max(d, u);
        if (hi < 100 && lo > 80) n.Add((RTone.Warn, "Скорость упёрлась в 100 Мбит/с. Обычно это порт на 100 Мбит/с или кабель, в котором работают не все 4 пары: проверьте кабель и порты на пути."));
        else if (lo >= 900) n.Add((RTone.Good, hi > 1000 ? "Сеть работает быстрее гигабита." : "Полная скорость гигабитной сети."));
        else if (hi < 50) n.Add((RTone.Bad, "Для локальной сети это медленно. По Wi-Fi подойдите ближе к роутеру и перейдите на 5 ГГц, по кабелю проверьте порт и сам кабель."));
        else n.Add((RTone.Plain, "Для Wi-Fi это обычная скорость. По гигабитному кабелю ожидайте около 940 Мбит/с."));
        if (hi > lo * 2 && hi - lo > 20) n.Add((RTone.Warn, "В одну сторону заметно быстрее, чем в другую. По Wi-Fi так бывает из-за слабого передатчика или помех, по кабелю — из-за ошибок на порту."));
        if (r.Ping is { } p && r.Loaded is { } l && l - p > 50) n.Add((RTone.Warn, $"Под нагрузкой задержка выросла на {Math.Round(l - p)} мс: во время больших копирований звонки и удалённый рабочий стол будут подтормаживать."));
        return n;
    }

    /// <summary>Поиск устройств с включённым приёмом: широковещательный запрос во все подсети.</summary>
    public static List<LanPeer> Discover(int port = Port)
    {
        var nets = Nets().ToList();
        var own = nets.Select(n => n.Ip.ToString()).ToHashSet();
        var targets = new HashSet<IPAddress> { IPAddress.Broadcast };
        foreach (var (ip, prefix) in nets.Where(n => Allowed(n.Ip) && n.Prefix is > 0 and < 32))
            targets.Add(IPAddress.Parse(IPv4.Str(IPv4.Parse(ip.ToString())!.Value | (~IPv4.Mask(prefix) & 0xFFFFFFFFL))));
        var found = new Dictionary<string, LanPeer>();
        // Отдельный сокет на каждый адрес: на Windows общий запрос уходит только через один интерфейс.
        var socks = new List<Socket>();
        foreach (var a in nets.Where(n => Allowed(n.Ip)).Select(n => n.Ip).Append(IPAddress.Any))
            try { var s = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp) { EnableBroadcast = true }; socks.Add(s); s.Bind(new IPEndPoint(a, 0)); } catch (SocketException) { }
        try
        {
            var sw = Stopwatch.StartNew(); var sent = 0; var buf = new byte[512];
            while (sw.ElapsedMilliseconds < 1800)
            {
                if (sent < 3 && sw.ElapsedMilliseconds >= sent * 400)
                {
                    sent++;
                    foreach (var s in socks) foreach (var t in targets) try { s.SendTo("SATLAN1?"u8, SocketFlags.None, new IPEndPoint(t, port)); } catch (SocketException) { }
                }
                var ready = new List<Socket>(socks);
                Socket.Select(ready, null, null, 100_000);
                foreach (var s in ready)
                {
                    EndPoint from = new IPEndPoint(IPAddress.Any, 0); int n;
                    try { n = s.ReceiveFrom(buf, ref from); } catch (SocketException) { continue; }
                    var text = Encoding.UTF8.GetString(buf, 0, n); var a = ((IPEndPoint)from).Address;
                    if (!text.StartsWith("SATLAN1!", StringComparison.Ordinal) || own.Contains(a.ToString()) || !Allowed(a)) continue;
                    var p = text[8..].Split('|', 3);
                    if (p.Length == 3 && int.TryParse(p[0], out var q) && q is > 0 and < 65536) found[$"{a}:{q}"] = new LanPeer(a.ToString(), q, Clean(p[1]), Clean(p[2]));
                }
            }
        }
        finally { socks.ForEach(s => s.Dispose()); }
        return found.Values.OrderBy(p => p.Name, StringComparer.CurrentCultureIgnoreCase).ToList();
    }
}

/// <summary>Код доступа агента: 10 знаков без похожих друг на друга букв и цифр. Регистр, пробелы и дефисы не важны.</summary>
public static class LanCode
{
    public const int Minimum = 8;
    public static string Make() => RandomNumberGenerator.GetString("23456789ABCDEFGHJKLMNPQRSTUVWXYZ", 10);
    public static string Clean(string? s) => string.Concat((s ?? "").ToUpperInvariant().Where(char.IsAsciiLetterOrDigit));
    public static string Pretty(string s) => s.Length == 10 ? $"{s[..5]}-{s[5..]}" : s;
    public static string Nonce() => Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(16));
    public static string Sign(string code, string nonce, string op, string session, int ms) =>
        Convert.ToHexStringLower(HMACSHA256.HashData(Encoding.UTF8.GetBytes(Clean(code)), Encoding.UTF8.GetBytes($"SATLAN1|{nonce}|{op}|{session}|{ms}")));
    public static bool Check(string answer, string code, string nonce, string op, string session, int ms) =>
        CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(answer), Encoding.UTF8.GetBytes(Sign(code, nonce, op, session, ms)));
}

/// <summary>Неблокирующий сокет: все ожидания короткие, поэтому остановка срабатывает сразу.</summary>
sealed class LanSocket : IDisposable
{
    public readonly Socket S;
    public LanSocket(Socket s) { S = s; s.Blocking = false; s.NoDelay = true; }
    public void Dispose() => S.Dispose();

    /// <summary>Прочитано байт; 0 — за это время ничего не пришло; -1 — соединение закрыто.</summary>
    public int Read(Span<byte> b, int ms)
    {
        try
        {
            S.Poll(Math.Max(0, ms) * 1000, SelectMode.SelectRead);
            var n = S.Receive(b, SocketFlags.None, out var e);
            return n > 0 ? n : e is SocketError.WouldBlock or SocketError.Interrupted ? 0 : -1;
        }
        catch (Exception x) when (x is SocketException or ObjectDisposedException) { return -1; }
    }

    public int Write(ReadOnlySpan<byte> b, int ms)
    {
        try
        {
            // На оборванном соединении Poll отвечает «нельзя», поэтому пробуем в любом случае: ошибку покажет сама запись.
            S.Poll(Math.Max(0, ms) * 1000, SelectMode.SelectWrite);
            var n = S.Send(b, SocketFlags.None, out var e);
            return e is SocketError.Success ? n : e is SocketError.WouldBlock or SocketError.NoBufferSpaceAvailable or SocketError.Interrupted ? 0 : -1;
        }
        catch (Exception x) when (x is SocketException or ObjectDisposedException) { return -1; }
    }

    public bool ReadAll(Span<byte> b, int ms)
    {
        var sw = Stopwatch.StartNew();
        while (b.Length > 0)
        {
            var left = ms - (int)sw.ElapsedMilliseconds; if (left <= 0) return false;
            var n = Read(b, left); if (n < 0) return false;
            b = b[n..];
        }
        return true;
    }

    public bool WriteAll(ReadOnlySpan<byte> b, int ms)
    {
        var sw = Stopwatch.StartNew();
        while (b.Length > 0)
        {
            var left = ms - (int)sw.ElapsedMilliseconds; if (left <= 0) return false;
            var n = Write(b, left); if (n < 0) return false;
            b = b[n..];
        }
        return true;
    }

    public bool WriteLine(string s) => WriteAll(Encoding.UTF8.GetBytes(s + "\n"), 3000);

    public string? Line(int ms)
    {
        var sw = Stopwatch.StartNew(); var o = new List<byte>(); Span<byte> b = stackalloc byte[1];
        while (o.Count < 400)
        {
            var left = ms - (int)sw.ElapsedMilliseconds; if (left <= 0) return null;
            var n = Read(b, left); if (n < 0) return null;
            if (n == 0) continue;
            if (b[0] == 10) return Encoding.UTF8.GetString(o.ToArray());
            o.Add(b[0]);
        }
        return null;
    }

    public void EndWrite() { try { S.Shutdown(SocketShutdown.Send); } catch (Exception x) when (x is SocketException or ObjectDisposedException) { } }

    public static byte[] Noise() { var b = new byte[LanSpeed.Chunk]; Random.Shared.NextBytes(b); return b; }
    public static Thread Go(Action f) { var t = new Thread(() => f()) { IsBackground = true }; t.Start(); return t; }
}

/// <summary>Принимающая сторона. Работает только пока её включил пользователь, пускает только адреса локальной сети,
/// одновременно ведёт один замер, полученное сразу выбрасывает.</summary>
public sealed class LanSpeedServer(string code = "", bool agent = false)
{
    /// <summary>Пустой код — пускать всех из локальной сети.</summary>
    readonly string _code = LanCode.Clean(code);
    /// <summary>Агент подписывается, чтобы в поиске его было видно.</summary>
    readonly string _system = agent ? LanSpeed.SystemName + ", агент" : LanSpeed.SystemName;
    int _connections, _denied;
    string _deniedIp = "";
    public sealed record State(string Peer, string Ip, double? Rate, int Tests, DateTime LastUsed, int Denied, string DeniedIp);

    readonly object _lock = new();
    readonly string _name = LanSpeed.DeviceName;
    readonly byte[] _noise = LanSocket.Noise();
    volatile bool _stopped;
    string _session = "", _peer = "", _ip = "", _op = "";
    int _active, _tests;
    long _bytes, _seenBytes, _seenAt = Stopwatch.GetTimestamp();
    DateTime _used = DateTime.UtcNow;

    public void Stop() => _stopped = true;

    /// <summary>Что происходит сейчас; скорость — с прошлого вызова.</summary>
    public State Snapshot()
    {
        lock (_lock)
        {
            var b = Interlocked.Read(ref _bytes); var ms = Stopwatch.GetElapsedTime(_seenAt).TotalMilliseconds;
            double? rate = _active > 0 && _op != "PING" && ms > 0 ? (b - _seenBytes) * 8 / ms / 1000 : null;
            _seenBytes = b; _seenAt = Stopwatch.GetTimestamp();
            return new State(_active > 0 ? _peer : "", _ip, rate, _tests, _used, _denied, _deniedIp);
        }
    }

    public void Start(int port = LanSpeed.Port, int idleMs = 200)
    {
        var tcp = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp);
        var udp = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
        try { tcp.Bind(new IPEndPoint(IPAddress.Any, port)); tcp.Listen(16); udp.Bind(new IPEndPoint(IPAddress.Any, port)); }
        catch (SocketException e)
        {
            tcp.Dispose(); udp.Dispose();
            throw new LanSpeedException(e.SocketErrorCode == SocketError.AddressAlreadyInUse ? $"Порт {port} уже занят: возможно, приём включён в другой копии программы или установлен агент" : $"Не удалось открыть порт {port}: {e.Message}");
        }
        LanSocket.Go(() =>
        {
            using (tcp)
                while (!_stopped)
                    try
                    {
                        if (!tcp.Poll(idleMs * 1000, SelectMode.SelectRead)) continue;
                        var c = tcp.Accept(); var a = ((IPEndPoint)c.RemoteEndPoint!).Address;
                        if (!LanSpeed.Allowed(a)) { c.Dispose(); continue; }
                        // Один замер держит до 9 соединений; лишние сразу закрываем, чтобы их нельзя было накопить.
                        if (Volatile.Read(ref _connections) >= 32) { c.Dispose(); continue; }
                        Interlocked.Increment(ref _connections);
                        LanSocket.Go(() =>
                        {
                            try { using var s = new LanSocket(c); Serve(s, a.ToString()); }
                            catch (Exception x) when (x is SocketException or ObjectDisposedException) { }
                            finally { Interlocked.Decrement(ref _connections); }
                        });
                    }
                    catch (SocketException) { Thread.Sleep(20); }
        });
        LanSocket.Go(() =>
        {
            var buf = new byte[64]; var reply = Encoding.UTF8.GetBytes($"SATLAN1!{port}|{_system}|{_name}");
            using (udp)
                while (!_stopped)
                    try
                    {
                        if (!udp.Poll(idleMs * 1000, SelectMode.SelectRead)) continue;
                        EndPoint from = new IPEndPoint(IPAddress.Any, 0);
                        var n = udp.ReceiveFrom(buf, ref from);
                        if (buf.AsSpan(0, n).SequenceEqual("SATLAN1?"u8) && LanSpeed.Allowed(((IPEndPoint)from).Address)) udp.SendTo(reply, from);
                    }
                    catch (SocketException) { }
        });
    }

    void Serve(LanSocket s, string ip)
    {
        var p = s.Line(5000)?.Split(' ', 5);
        if (p is not { Length: 5 } || p[0] != "SATLAN1" || p[1] is not ("PING" or "DOWN" or "UP") || !int.TryParse(p[3], out var ms) || ms is < 0 or > 30_000) return;
        if (_code.Length > 0)
        {
            var nonce = LanCode.Nonce();
            if (!s.WriteLine("AUTH " + nonce) || s.Line(5000) is not { } answer) return;
            if (!LanCode.Check(answer, _code, nonce, p[1], p[2], ms))
            {
                lock (_lock) { _denied++; _deniedIp = ip; }
                Thread.Sleep(1000); // подбирать код перебором долго
                s.WriteLine("DENIED"); return;
            }
        }
        bool ok;
        lock (_lock)
        {
            ok = _active == 0 || _session == p[2] && _active < 12;
            if (ok)
            {
                if (_session != p[2]) _tests++;
                _session = p[2]; _active++; _ip = ip; _peer = LanSpeed.Clean(p[4]); _used = DateTime.UtcNow;
                if (p[1] != "PING" || _active == 1) _op = p[1];
            }
        }
        if (!ok) { s.WriteLine("BUSY"); return; }
        try
        {
            if (!s.WriteLine($"OK {_system}|{_name}")) return;
            var sw = Stopwatch.StartNew();
            if (p[1] == "PING")
            {
                Span<byte> b = stackalloc byte[1];
                // Весь замер держит это соединение: тишина дольше 10 с значит, что второй стороны уже нет.
                while (!_stopped && s.ReadAll(b, 10_000) && s.WriteAll(b, 2000)) { }
            }
            else if (p[1] == "DOWN")
            {
                var off = 0;
                while (!_stopped && sw.ElapsedMilliseconds < ms)
                {
                    var n = s.Write(_noise.AsSpan(off), 200); if (n < 0) return;
                    off = (off + n) % _noise.Length; Interlocked.Add(ref _bytes, n);
                }
                s.EndWrite();
                Span<byte> b = stackalloc byte[64]; var end = sw.ElapsedMilliseconds + 3000;
                while (!_stopped && sw.ElapsedMilliseconds < end && s.Read(b, 200) >= 0) { }
            }
            else
            {
                var b = new byte[LanSpeed.Chunk]; long total = 0, next = 250; var m = new byte[16];
                bool Mark() { BinaryPrimitives.WriteInt64BigEndian(m, sw.ElapsedMilliseconds); BinaryPrimitives.WriteInt64BigEndian(m.AsSpan(8), total); return s.WriteAll(m, 2000); }
                while (!_stopped && sw.ElapsedMilliseconds < ms + 10_000)
                {
                    var n = s.Read(b, (int)Math.Max(1, next - sw.ElapsedMilliseconds)); if (n < 0) break;
                    total += n; Interlocked.Add(ref _bytes, n);
                    if (sw.ElapsedMilliseconds >= next) { next = sw.ElapsedMilliseconds + 250; if (!Mark()) return; }
                }
                Mark();
            }
        }
        finally { lock (_lock) { _active--; _used = DateTime.UtcNow; } }
    }
}

/// <summary>Сторона, которая запускает замер.</summary>
public sealed class LanSpeedClient(CancellationToken ct, string code = "")
{
    readonly string _code = LanCode.Clean(code);
    readonly string _session = Random.Shared.NextInt64(1, long.MaxValue).ToString("x"), _name = LanSpeed.DeviceName;
    IPEndPoint _addr = new(IPAddress.Loopback, LanSpeed.Port);
    volatile string? _error;

    LanSocket Open()
    {
        var s = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp);
        try
        {
            using var limit = CancellationTokenSource.CreateLinkedTokenSource(ct); limit.CancelAfter(4000);
            s.ConnectAsync(_addr, limit.Token).AsTask().GetAwaiter().GetResult();
            return new LanSocket(s);
        }
        catch (OperationCanceledException)
        {
            s.Dispose(); ct.ThrowIfCancellationRequested();
            throw new LanSpeedException("Устройство не отвечает. Проверьте адрес, включён ли на нём приём и не мешает ли брандмауэр");
        }
        catch (SocketException e)
        {
            s.Dispose();
            throw new LanSpeedException(e.SocketErrorCode == SocketError.ConnectionRefused ? "На этом устройстве приём не включён. Откройте на нём «Скорость LAN» и включите приём" : $"Нет связи с устройством: {e.Message}");
        }
    }

    LanSocket[] OpenAll()
    {
        var a = new List<LanSocket>();
        try { for (var i = 0; i < LanSpeed.Streams; i++) a.Add(Open()); return [.. a]; }
        catch { a.ForEach(s => s.Dispose()); throw; }
    }

    (string System, string Name) Hello(LanSocket s, string op, int ms)
    {
        if (!s.WriteLine($"SATLAN1 {op} {_session} {ms} {_name}") || s.Line(5000) is not { } r) throw new LanSpeedException("Ответила не наша программа, или соединение оборвалось");
        if (r.StartsWith("AUTH ", StringComparison.Ordinal))
        {
            if (_code.Length == 0) throw new LanSpeedException("Устройство защищено кодом. Введите код доступа, который показал агент при установке");
            if (!s.WriteLine(LanCode.Sign(_code, r[5..], op, _session, ms)) || s.Line(5000) is not { } next) throw new LanSpeedException("Соединение прервалось при проверке кода");
            r = next;
        }
        if (r == "DENIED") throw new LanSpeedException("Неверный код доступа. Проверьте код, который показал агент при установке");
        if (r == "BUSY") throw new LanSpeedException("Устройство занято другим замером, повторите чуть позже");
        if (!r.StartsWith("OK ", StringComparison.Ordinal)) throw new LanSpeedException("По этому адресу отвечает другая программа");
        var p = r[3..].Split('|', 2);
        return (LanSpeed.Clean(p[0]), p.Length > 1 ? LanSpeed.Clean(p[1]) : "");
    }

    static double? Echo(LanSocket s)
    {
        Span<byte> b = [1]; var t = Stopwatch.GetTimestamp();
        return s.WriteAll(b, 3000) && s.ReadAll(b, 3000) ? Stopwatch.GetElapsedTime(t).TotalMilliseconds : null;
    }

    /// <summary>Отвечает ли устройство и подходит ли код, без замера.</summary>
    public (string System, string Name) Probe(string host, int port)
    {
        Resolve(host, port);
        using var s = Open();
        return Hello(s, "PING", 0);
    }

    void Resolve(string host, int port)
    {
        IPAddress? ip;
        try { ip = IPAddress.TryParse(host, out var lit) ? lit : Dns.GetHostAddresses(host, AddressFamily.InterNetwork).FirstOrDefault(); } catch (SocketException) { ip = null; }
        if (ip is not { AddressFamily: AddressFamily.InterNetwork }) throw new LanSpeedException($"Не удалось найти адрес «{host}»");
        _addr = new IPEndPoint(ip, port);
    }

    /// <summary>Весь замер; вызывать не из потока окна.</summary>
    public LanResult Run(string host, int port, int ms, Action<LanResult> update)
    {
        Resolve(host, port);
        var r = new LanResult();
        using var probe = Open();
        (r.System, r.Name) = Hello(probe, "PING", 0);
        update(r.Copy());
        var idle = new List<double>();
        for (var i = 0; i < 20; i++)
        {
            ct.ThrowIfCancellationRequested();
            idle.Add(Echo(probe) ?? throw new LanSpeedException("Соединение прервалось"));
            Thread.Sleep(40);
        }
        r.Ping = LanSpeed.Median(idle);
        r.Jitter = idle.Zip(idle.Skip(1), (a, b) => Math.Abs(a - b)).Average();

        // Задержка под нагрузкой — тем же соединением, пока идут оба замера.
        var load = new List<double>(); var finished = false;
        var probing = LanSocket.Go(() =>
        {
            while (!Volatile.Read(ref finished) && !ct.IsCancellationRequested) { if (Echo(probe) is not { } t) break; lock (load) load.Add(t); Thread.Sleep(200); }
        });
        double? Loaded() { lock (load) return LanSpeed.Median(load); }
        try
        {
            r.Phase = LanPhase.Down; update(r.Copy());
            Download(ms, r, update);
            r.Phase = LanPhase.Up; r.Live = null; r.Loaded = Loaded(); update(r.Copy());
            Upload(ms, r, update);
            r.Phase = LanPhase.Done; r.Live = null; r.Loaded = Loaded();
            return r;
        }
        finally { Volatile.Write(ref finished, true); probing.Join(); }
    }

    void Check(bool running)
    {
        ct.ThrowIfCancellationRequested();
        if (_error is { } e) throw new LanSpeedException(e);
        if (!running) throw new LanSpeedException("Соединение прервалось во время замера");
    }

    void Download(int ms, LanResult r, Action<LanResult> update)
    {
        var socks = OpenAll(); long total = 0; int done = 0; var over = false;
        var threads = socks.Select(s => LanSocket.Go(() =>
        {
            try
            {
                Hello(s, "DOWN", ms);
                var b = new byte[LanSpeed.Chunk];
                while (!ct.IsCancellationRequested && !Volatile.Read(ref over)) { var n = s.Read(b, 200); if (n < 0) return; Interlocked.Add(ref total, n); }
            }
            catch (LanSpeedException e) { _error ??= e.Message; }
            finally { Interlocked.Increment(ref done); }
        })).ToList();
        try
        {
            var sw = Stopwatch.StartNew(); var before = r.Bytes; double lastT = 0, lastB = 0; var series = new List<(double Ms, double Bytes)> { (0, 0) };
            while (true)
            {
                Thread.Sleep(250);
                var t = sw.Elapsed.TotalMilliseconds; var b = Interlocked.Read(ref total);
                if (t >= ms) break;
                Check(Volatile.Read(ref done) < LanSpeed.Streams);
                var rate = (b - lastB) * 8 / (t - lastT) / 1000;
                (lastT, lastB) = (t, b);
                series.Add((t, b));
                r.Live = rate; r.DownSeries.Add(rate); r.Bytes = before + b;
                r.Down = Average([[.. series]]);
                update(r.Copy());
            }
        }
        finally { Volatile.Write(ref over, true); threads.ForEach(t => t.Join()); foreach (var s in socks) s.Dispose(); }
        if (r.Down is not > 0) throw new LanSpeedException("Данные не дошли: проверьте связь между устройствами");
    }

    void Upload(int ms, LanResult r, Action<LanResult> update)
    {
        var socks = OpenAll(); int done = 0; var over = false; var noise = LanSocket.Noise();
        var marks = socks.Select(_ => new List<(double Ms, double Bytes)> { (0, 0) }).ToArray();
        var threads = socks.Select((s, i) => LanSocket.Go(() =>
        {
            Thread? reader = null;
            try
            {
                Hello(s, "UP", ms);
                reader = LanSocket.Go(() =>
                {
                    var b = new byte[16]; var have = 0;
                    while (!ct.IsCancellationRequested && !Volatile.Read(ref over))
                    {
                        var n = s.Read(b.AsSpan(have), 200); if (n < 0) return;
                        if ((have += n) < 16) continue;
                        have = 0;
                        lock (marks[i]) marks[i].Add((BinaryPrimitives.ReadInt64BigEndian(b), BinaryPrimitives.ReadInt64BigEndian(b.AsSpan(8))));
                    }
                });
                var sw = Stopwatch.StartNew(); var off = 0;
                while (!ct.IsCancellationRequested && !Volatile.Read(ref over) && sw.ElapsedMilliseconds < ms)
                {
                    var n = s.Write(noise.AsSpan(off), 200); if (n < 0) return;
                    off = (off + n) % noise.Length;
                }
                s.EndWrite();
            }
            catch (LanSpeedException e) { _error ??= e.Message; }
            finally { Interlocked.Increment(ref done); reader?.Join(); }
        })).ToList();
        try
        {
            var sw = Stopwatch.StartNew(); var before = r.Bytes;
            while (true)
            {
                Thread.Sleep(250);
                var t = sw.Elapsed.TotalMilliseconds;
                if (t >= ms + 250) break;
                Check(Volatile.Read(ref done) < LanSpeed.Streams || t > ms * 0.95);
                var all = marks.Select(m => { lock (m) return m.ToArray(); }).ToArray();
                if (all.Any(m => m.Length < 2)) continue;
                var rate = all.Sum(m => m[^1].Ms > m[^2].Ms ? (m[^1].Bytes - m[^2].Bytes) * 8 / (m[^1].Ms - m[^2].Ms) / 1000 : 0);
                r.Live = rate; r.UpSeries.Add(rate); r.Bytes = before + (long)all.Sum(m => m[^1].Bytes);
                r.Up = Average(all); update(r.Copy());
            }
        }
        finally { Volatile.Write(ref over, true); threads.ForEach(t => t.Join()); foreach (var s in socks) s.Dispose(); }
        if (r.Up is not > 0) throw new LanSpeedException("Данные не дошли: проверьте связь между устройствами");
    }

    /// <summary>Средняя после разгона, по часам получателя. Разгон отсчитывается от первых данных: сразу после подключения они идут рывками.</summary>
    static double? Average((double Ms, double Bytes)[][] all)
    {
        double sum = 0;
        foreach (var m in all)
        {
            var s = Array.FindIndex(m, x => x.Bytes > 0);
            if (s < 0 || m[^1].Ms <= m[s].Ms) return null;
            // Пока разгон не кончился, показываем то, что есть.
            var i = Array.FindIndex(m, x => x.Ms >= m[s].Ms + LanSpeed.Warmup);
            if (i < 0 || m[^1].Ms - m[i].Ms < 500) i = s;
            sum += (m[^1].Bytes - m[i].Bytes) * 8 / (m[^1].Ms - m[i].Ms) / 1000;
        }
        return sum;
    }
}
