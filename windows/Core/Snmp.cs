using System.Net;
using System.Net.Sockets;
using System.Text;

namespace SysAdminTool.Core;

// SNMP v1, v2c и v3 без сторонних библиотек: только чтение (GET, GETNEXT, GETBULK).

public sealed class SnmpException(string message) : Exception(message)
{
    /// <summary>Повреждённый пакет: его пропускают и ждут следующий.</summary>
    public bool Damaged { get; private init; }
    public static SnmpException NoAnswer() => new("Устройство не ответило по SNMP. Проверьте, что SNMP на нём включён, community и версия указаны верно, а опрос с этого адреса разрешён: при неверной community устройства обычно молчат.");
    public static SnmpException Refused() => new("На устройстве не работает SNMP: порт закрыт");
    public static SnmpException Bad() => new("Устройство прислало непонятный ответ") { Damaged = true };
}

/// <summary>Значение объекта: число (Signed или Unsigned) или байты. None — такого объекта нет.</summary>
public readonly struct SnmpValue
{
    public enum Kind { None, Int, UInt, Bytes, Oid }
    public Kind Type { get; init; }
    public long Signed { get; init; }
    public ulong Unsigned { get; init; }
    public byte[]? Raw { get; init; }

    public double? Number => Type == Kind.Int ? Signed : Type == Kind.UInt ? Unsigned : null;
    public ulong? Counter => Type == Kind.UInt ? Unsigned : Type == Kind.Int && Signed >= 0 ? (ulong)Signed : null;

    static readonly Encoding Strict = new UTF8Encoding(false, true);

    public string? Text
    {
        get
        {
            if (Type != Kind.Bytes) return null;
            var b = Raw!.TakeWhile(x => x != 0).ToArray();
            string s;
            try { s = Strict.GetString(b); } catch (ArgumentException) { s = Encoding.Latin1.GetString(b); }
            s = string.Join(' ', new string(s.Select(c => char.IsControl(c) ? ' ' : c).ToArray()).Split(' ', StringSplitOptions.RemoveEmptyEntries));
            return s.Length == 0 ? null : s.Length > 300 ? s[..300] : s;
        }
    }
}

/// <summary>Кодирование BER.</summary>
public static class Ber
{
    public static byte[] Tlv(byte tag, byte[] body)
    {
        var n = body.Length;
        byte[] head = n < 128 ? [tag, (byte)n] : n < 256 ? [tag, 0x81, (byte)n] : [tag, 0x82, (byte)(n >> 8), (byte)n];
        return [.. head, .. body];
    }

    public static byte[] Int(long v)
    {
        var b = Enumerable.Range(0, 8).Select(i => (byte)(v >> (56 - 8 * i))).ToList();
        while (b.Count > 1 && ((b[0] == 0 && b[1] < 128) || (b[0] == 255 && b[1] >= 128))) b.RemoveAt(0);
        return Tlv(2, b.ToArray());
    }

    public static byte[] Oid(uint[] o)
    {
        var b = new List<byte>();
        foreach (var v in o.Skip(2).Prepend(o[0] * 40 + o[1]))
        {
            var part = new List<byte> { (byte)(v & 127) };
            for (var r = v >> 7; r > 0; r >>= 7) part.Insert(0, (byte)((r & 127) | 128));
            b.AddRange(part);
        }
        return Tlv(6, b.ToArray());
    }

    public struct Reader(byte[] d, int from, int to)
    {
        int _i = from;
        public readonly bool More => _i < to;
        public readonly int Position => _i;
        public readonly ReadOnlySpan<byte> Rest => d.AsSpan(_i, to - _i);

        /// <summary>Тег и содержимое; указатель переходит за элемент.</summary>
        public (byte Tag, Reader Body) Next()
        {
            if (_i + 2 > to) throw SnmpException.Bad();
            var tag = d[_i]; long n = d[_i + 1]; _i += 2;
            if (n >= 128)
            {
                var k = (int)(n & 127);
                if (k is < 1 or > 4 || _i + k > to) throw SnmpException.Bad();
                n = 0;
                for (var j = 0; j < k; j++) n = n << 8 | d[_i + j];
                _i += k;
            }
            if (n > to - _i) throw SnmpException.Bad();
            var r = new Reader(d, _i, _i + (int)n);
            _i += (int)n;
            return (tag, r);
        }

        public Reader Expect(byte tag)
        {
            var (t, b) = Next();
            return t == tag ? b : throw SnmpException.Bad();
        }

        public readonly long Signed
        {
            get
            {
                var r = Rest;
                long v = r.Length > 0 && r[0] >= 128 ? -1 : 0;
                foreach (var b in r.Length > 8 ? r[^8..] : r) v = v << 8 | b;
                return v;
            }
        }

        public readonly ulong Unsigned
        {
            get { ulong v = 0; var r = Rest; foreach (var b in r.Length > 8 ? r[^8..] : r) v = v << 8 | b; return v; }
        }

        public readonly uint[] ReadOid()
        {
            var list = new List<uint>(); ulong v = 0;
            foreach (var b in Rest)
            {
                v = v << 7 | (uint)(b & 127);
                if (v > uint.MaxValue) throw SnmpException.Bad();
                if (b < 128) { list.Add((uint)v); v = 0; }
            }
            if (list.Count == 0) throw SnmpException.Bad();
            var a = Math.Min(list[0] / 40, 2);
            return [a, list[0] - a * 40, .. list.Skip(1)];
        }
    }
}

/// <summary>Один опрашиваемый узел. Методы блокируют поток: вызывать не из потока окна и по одному.</summary>
public sealed class SnmpClient : IDisposable
{
    public sealed record Row(uint[] Oid, SnmpValue Value);

    readonly Socket _s;
    readonly byte[] _community;
    readonly SnmpUsm? _usm;
    readonly CancellationToken _ct;
    readonly byte[] _buf = new byte[65536];
    int _id = Random.Shared.Next(1, 0x3fffffff);
    /// <summary>Групповые запросы есть в v2c и v3.</summary>
    public bool V2 { get; }
    public int TimeoutMs { get; init; } = 2000;
    public int Tries { get; init; } = 3;

    public SnmpClient(IPAddress host, int port, string community, bool v2, CancellationToken ct, SnmpV3? v3 = null)
    {
        V2 = v2 || v3 != null; _ct = ct;
        if (v3 != null) _usm = new SnmpUsm(v3);
        _community = Encoding.UTF8.GetBytes(community);
        _s = new Socket(host.AddressFamily, SocketType.Dgram, ProtocolType.Udp);
        // Connect: система пропустит ответы только с этого адреса.
        try { _s.Connect(new IPEndPoint(host, port)); }
        catch (SocketException) { _s.Dispose(); throw SnmpException.NoAnswer(); }
    }

    public void Dispose() => _s.Dispose();

    public static uint[] Parse(string s) => s.Split('.', StringSplitOptions.RemoveEmptyEntries).Select(uint.Parse).ToArray();

    // ---------- Запросы ----------

    (int Error, List<Row> Rows) Request(byte pdu, IReadOnlyList<uint[]> oids, int maxRep = 0)
    {
        _id = _id % 0x3fffffff + 1;
        var binds = oids.SelectMany(o => Ber.Tlv(0x30, [.. Ber.Oid(o), 5, 0])).ToArray();
        // для GETBULK это non-repeaters и max-repetitions
        byte[] body = [.. Ber.Int(_id), .. Ber.Int(0), .. Ber.Int(maxRep), .. Ber.Tlv(0x30, binds)];
        var data = Ber.Tlv(pdu, body);
        byte[] Message() => _usm?.Seal(data, _id) ?? Ber.Tlv(0x30, [.. Ber.Int(V2 ? 1 : 0), .. Ber.Tlv(4, _community), .. data]);
        var refused = false; var fixes = 0;
        for (var t = 0; t < Tries; t++)
        {
            _ct.ThrowIfCancellationRequested();
            if (t > 0 && _usm is { Ambiguous: true }) _usm.Flip();
            try { _s.Send(Message()); }
            catch (SocketException e) { refused |= IsRefused(e); Thread.Sleep(200); continue; }
            var until = Environment.TickCount64 + TimeoutMs;
            while (true)
            {
                var left = until - Environment.TickCount64;
                if (left <= 0) break;
                _ct.ThrowIfCancellationRequested();
                int n;
                try
                {
                    if (!_s.Poll((int)Math.Min(left, 250) * 1000, SelectMode.SelectRead)) continue;
                    n = _s.Receive(_buf);
                }
                catch (SocketException e) { if (IsRefused(e)) { refused = true; break; } continue; }
                refused = false;
                // Чужой, опоздавший или повреждённый пакет пропускаем.
                Ber.Reader? answer; var again = false;
                if (_usm == null) { try { answer = Pdu(_buf[..n]); } catch (SnmpException) { continue; } }
                else
                {
                    try { (answer, again) = _usm.Open(_buf[..n], _id); }
                    catch (SnmpException e) when (e.Damaged) { continue; }
                }
                if (again)
                {
                    // Узел сообщил свой номер или часы: повторяем запрос уже с ними.
                    if (++fixes > 5) throw new SnmpException("Не удалось согласовать время с устройством по SNMPv3");
                    try { _s.Send(Message()); } catch (SocketException) { break; }
                    until = Environment.TickCount64 + TimeoutMs;
                }
                else if (answer is { } p)
                    try { var r = Decode(p); if (r.Id == _id) return (r.Error, r.Rows); } catch (SnmpException) { }
            }
        }
        throw refused ? SnmpException.Refused() : _usm?.Silence() ?? SnmpException.NoAnswer();
    }

    static bool IsRefused(SocketException e) => e.SocketErrorCode is SocketError.ConnectionRefused or SocketError.ConnectionReset;

    static Ber.Reader Pdu(byte[] d)
    {
        var top = new Ber.Reader(d, 0, d.Length);
        var m = top.Expect(0x30);
        m.Expect(2); m.Expect(4);
        return m.Expect(0xA2);
    }

    static (long Id, int Error, List<Row> Rows) Decode(Ber.Reader p)
    {
        long id = p.Expect(2).Signed; var err = (int)p.Expect(2).Signed;
        p.Expect(2);
        var list = p.Expect(0x30);
        var rows = new List<Row>();
        while (list.More)
        {
            var b = list.Expect(0x30);
            var oid = b.Expect(6).ReadOid();
            var (tag, v) = b.Next();
            rows.Add(new Row(oid, tag switch
            {
                2 => new SnmpValue { Type = SnmpValue.Kind.Int, Signed = v.Signed },
                0x41 or 0x42 or 0x43 or 0x46 or 0x47 => new SnmpValue { Type = SnmpValue.Kind.UInt, Unsigned = v.Unsigned },
                4 => new SnmpValue { Type = SnmpValue.Kind.Bytes, Raw = v.Rest.ToArray() },
                6 => new SnmpValue { Type = SnmpValue.Kind.Oid },
                _ => default, // нет такого объекта или конец таблицы
            }));
        }
        return (id, err, rows);
    }

    /// <summary>Отдельные значения; чего нет на устройстве, то None.</summary>
    public List<SnmpValue> Get(IReadOnlyList<uint[]> oids)
    {
        var res = new List<SnmpValue>();
        // v1 отклоняет весь запрос, если нет хотя бы одного объекта.
        foreach (var part in oids.Chunk(V2 ? 16 : 1))
        {
            var r = Request(0xA0, part);
            foreach (var o in part)
                res.Add(r.Error == 0 ? r.Rows.Find(x => x.Oid.AsSpan().SequenceEqual(o))?.Value ?? default : default);
        }
        return res;
    }

    public SnmpValue Get(string oid) => Get([Parse(oid)])[0];

    /// <summary>Столбец таблицы: остаток OID (номер строки) и значение.</summary>
    public List<Row> Walk(string @base, int limit = 4096)
    {
        var root = Parse(@base); var cur = root; var res = new List<Row>(); var rep = 20;
        while (res.Count < limit)
        {
            var (error, rows) = V2 ? Request(0xA5, [cur], rep) : Request(0xA1, [cur]);
            if (error == 1 && V2 && rep > 1) { rep /= 2; continue; } // ответ не поместился в пакет
            if (error == 2) break;                                    // v1: дальше ничего нет
            if (error != 0) throw new SnmpException(error == 16 ? "Пользователю SNMPv3 не разрешено чтение: проверьте его права на устройстве" : $"Устройство отклонило запрос, код {error}");
            if (rows.Count == 0) break;
            foreach (var row in rows)
            {
                if (row.Value.Type == SnmpValue.Kind.None) return res;
                // Номера обязаны расти, иначе неисправный агент завёл бы нас в бесконечный цикл.
                if (row.Oid.Length <= root.Length || !row.Oid.AsSpan(0, root.Length).SequenceEqual(root) || row.Oid.AsSpan().SequenceCompareTo(cur) <= 0) return res;
                cur = row.Oid;
                res.Add(new Row(row.Oid[root.Length..], row.Value));
            }
        }
        return res;
    }
}

// ---------- Данные устройства ----------

public sealed class SnmpInfo
{
    public string Name = "", Descr = "", Location = "", Contact = "";
    public double? Uptime;
    /// <summary>Время работы самого агента: по нему видно перезагрузку.</summary>
    public double? AgentUptime;
    public double? Cpu;
}

public sealed record SnmpSensor(string Name, double Value);

public struct SnmpCounters
{
    public ulong? OctIn, OctOut, ErrIn, ErrOut, DropIn, DropOut;
    /// <summary>Счётчики трафика 64-битные (32-битный на гигабите переполняется за 34 секунды).</summary>
    public bool Wide;
}

public sealed record SnmpPoint(DateTime Time, double? In, double? Out);

public sealed class SnmpPort(uint id)
{
    public uint Id { get; } = id;
    public string Name = "", Alias = "";
    /// <summary>бит/с, 0 — неизвестна.</summary>
    public double Speed;
    public int Admin = 1, Oper;
    public SnmpCounters Last;
    public double? InRate, OutRate;
    /// <summary>Прибавка с начала наблюдения.</summary>
    public ulong NewErrors, NewDrops;
    public readonly List<SnmpPoint> History = [];

    public bool Up => Oper == 1;
    public string State => Admin == 2 ? "выключен" : Up ? "активен" : "нет связи";
    public ulong? Errors => Sum(Last.ErrIn, Last.ErrOut);
    public ulong? Drops => Sum(Last.DropIn, Last.DropOut);
    public double? Load => Speed > 0 && InRate is { } i && OutRate is { } o ? Math.Min(100, Math.Max(i, o) / Speed * 100) : null;
    static ulong? Sum(ulong? a, ulong? b) => a == null && b == null ? null : (a ?? 0) + (b ?? 0);

    public void AddPoint(SnmpPoint p)
    {
        History.Add(p);
        if (History.Count > SnmpMath.Keep) History.RemoveRange(0, History.Count - SnmpMath.Keep);
    }
}

public static class SnmpMath
{
    public const int Keep = 360;

    /// <summary>Прибавка счётчика с учётом переполнения; null — счётчик сброшен или его нет.</summary>
    public static ulong? Delta(ulong? x, ulong? y, bool wide)
    {
        if (x is not { } a || y is not { } b) return null;
        if (b >= a) return b - a;
        return wide || a > 0xFFFFFFFF ? null : b + 0x100000000 - a;
    }

    /// <summary>Перезагрузка: время агента разошлось с часами. Простого «стало меньше» мало: за время обрыва оно может обогнать прежнее. Раз в 497 дней счётчик переполняется, это не перезагрузка.</summary>
    public static bool Rebooted(double? was, double? now, double sec)
    {
        if (was is not { } a || now is not { } b) return false;
        var d = b - a;
        return Math.Abs((d < -40_000_000 ? d + 42_949_672.96 : d) - sec) > Math.Max(10, sec * 0.1);
    }

    /// <summary>Новые показания порта через sec секунд после прошлых; reset — устройство перезагружалось.</summary>
    public static void Apply(SnmpPort p, SnmpCounters c, double sec, bool reset, DateTime now)
    {
        double? Rate(ulong? a, ulong? b)
        {
            if (reset || sec <= 0 || c.Wide != p.Last.Wide || Delta(a, b, c.Wide) is not { } d) return null;
            var r = d * 8.0 / sec;
            // Быстрее самого порта не бывает: это сброс счётчика, а не трафик.
            return p.Speed > 0 && r > p.Speed * 1.5 ? null : r;
        }
        p.InRate = Rate(p.Last.OctIn, c.OctIn);
        p.OutRate = Rate(p.Last.OctOut, c.OctOut);
        if (!reset)
        {
            // Ошибки не растут на миллиарды за опрос: такой скачок — тоже сброс.
            static ulong Add(ulong? a, ulong? b) => Delta(a, b, false) is { } d && d < 0x80000000 ? d : 0;
            p.NewErrors += Add(p.Last.ErrIn, c.ErrIn) + Add(p.Last.ErrOut, c.ErrOut);
            p.NewDrops += Add(p.Last.DropIn, c.DropIn) + Add(p.Last.DropOut, c.DropOut);
        }
        p.Last = c;
        p.AddPoint(new SnmpPoint(now, p.InRate, p.OutRate));
    }

    public static string Rate(double? x)
    {
        if (x is not { } v) return "—";
        var (d, u) = Unit(v);
        var n = v / d;
        return $"{n.F(n >= 100 || n == Math.Round(n) ? 0 : 1)} {u}";
    }

    public static (double Div, string Name) Unit(double v) =>
        v >= 0.9995e9 ? (1e9, "Гбит/с") : v >= 0.9995e6 ? (1e6, "Мбит/с") : v >= 0.9995e3 ? (1e3, "Кбит/с") : (1, "бит/с");

    public static string Uptime(double? s) => s is { } v ? Fmt.Duration(TimeSpan.FromSeconds(v)) : "—";
}

/// <summary>Чтение устройства: сведения, порты, датчики.</summary>
public sealed class SnmpDevice(SnmpClient c)
{
    public SnmpInfo Info()
    {
        const string sys = "1.3.6.1.2.1.1.";
        var v = c.Get(new[] { "1.0", "3.0", "4.0", "5.0", "6.0" }.Select(x => sys + x)
            .Concat(["1.3.6.1.2.1.25.1.1.0", "1.3.6.1.6.3.10.2.1.3.0"]).Select(SnmpClient.Parse).ToList());
        var i = new SnmpInfo { Descr = v[0].Text ?? "", Contact = v[2].Text ?? "", Name = v[3].Text ?? "", Location = v[4].Text ?? "", AgentUptime = v[1].Number / 100 };
        // sysUpTime обнуляется каждые 497 дней, поэтому берём самое большое из известных значений.
        i.Uptime = new[] { i.AgentUptime, v[5].Number / 100, v[6].Number }.Max();
        i.Cpu = Cpu();
        return i;
    }

    string? _cpuBase; bool _cpuKnown;
    double? Cpu()
    {
        string[] list = _cpuKnown ? _cpuBase is { } k ? [k] : [] : ["1.3.6.1.2.1.25.3.3.1.2", "1.3.6.1.4.1.9.9.109.1.1.1.1.7"];
        foreach (var b in list)
        {
            var v = c.Walk(b, 512).Select(r => r.Value.Number).OfType<double>().ToList();
            if (v.Count > 0) { _cpuBase = b; _cpuKnown = true; return v.Average(); }
        }
        _cpuKnown = true;
        return null;
    }

    Dictionary<uint, SnmpValue> Column(string oid)
    {
        var d = new Dictionary<uint, SnmpValue>();
        foreach (var r in c.Walk(oid)) if (r.Oid.Length == 1) d[r.Oid[0]] = r.Value;
        return d;
    }

    const string T = "1.3.6.1.2.1.2.2.1.", X = "1.3.6.1.2.1.31.1.1.1.";

    public List<SnmpPort> Ports()
    {
        var descr = Column(T + "2"); var type = Column(T + "3"); var speed = Column(T + "5");
        var name = Column(X + "1"); var high = Column(X + "15"); var alias = Column(X + "18");
        return descr.Keys.Union(type.Keys).Union(name.Keys).Order().Select(i =>
        {
            var d = descr.GetValueOrDefault(i).Text;
            var p = new SnmpPort(i) { Name = name.GetValueOrDefault(i).Text ?? d ?? $"Порт {i}", Alias = alias.GetValueOrDefault(i).Text ?? "" };
            if (p.Alias.Length == 0 && d != null && d != p.Name) p.Alias = d;
            var h = high.GetValueOrDefault(i).Number ?? 0;
            p.Speed = h > 0 ? h * 1e6 : speed.GetValueOrDefault(i).Number ?? 0;
            return p;
        }).ToList();
    }

    /// <summary>Когда получены счётчики: после потерянных пакетов это заметно позже начала опроса.</summary>
    public DateTime ReadAt { get; private set; }

    /// <summary>Состояние и счётчики всех портов за один проход.</summary>
    public Dictionary<uint, (int Admin, int Oper, SnmpCounters C)> Counters()
    {
        // Счётчики трафика первыми: по ним считается скорость.
        var hin = Column(X + "6"); ReadAt = DateTime.UtcNow; var hout = Column(X + "10");
        var oper = Column(T + "8"); var admin = Column(T + "7");
        var narrow = hin.Count == 0 || hout.Count == 0 || oper.Keys.Any(k => !hin.ContainsKey(k) || !hout.ContainsKey(k));
        var lin = narrow ? Column(T + "10") : [];
        if (hin.Count == 0) ReadAt = DateTime.UtcNow;
        var lout = narrow ? Column(T + "16") : [];
        var ei = Column(T + "14"); var eo = Column(T + "20"); var di = Column(T + "13"); var dout = Column(T + "19");
        var res = new Dictionary<uint, (int, int, SnmpCounters)>();
        foreach (var i in oper.Keys.Union(hin.Keys).Union(lin.Keys))
        {
            var k = new SnmpCounters
            {
                ErrIn = ei.GetValueOrDefault(i).Counter, ErrOut = eo.GetValueOrDefault(i).Counter,
                DropIn = di.GetValueOrDefault(i).Counter, DropOut = dout.GetValueOrDefault(i).Counter,
            };
            if (hin.GetValueOrDefault(i).Counter is { } a && hout.GetValueOrDefault(i).Counter is { } b) { k.OctIn = a; k.OctOut = b; k.Wide = true; }
            else { k.OctIn = lin.GetValueOrDefault(i).Counter; k.OctOut = lout.GetValueOrDefault(i).Counter; }
            res[i] = ((int)(admin.GetValueOrDefault(i).Number ?? 1), (int)(oper.GetValueOrDefault(i).Number ?? 0), k);
        }
        return res;
    }

    // ---------- Температура ----------

    List<Func<List<SnmpSensor>>>? _sources;

    public List<SnmpSensor> Sensors()
    {
        List<Func<List<SnmpSensor>>> all = _sources ??
        [
            () => Entity("1.3.6.1.2.1.99.1.1.1."),
            () => Entity("1.3.6.1.4.1.9.9.91.1.1.1.1."),
            () => Table("1.3.6.1.4.1.9.9.13.1.3.1.2", "1.3.6.1.4.1.9.9.13.1.3.1.3", 1),
            () => Table("1.3.6.1.4.1.14988.1.1.3.100.1.2", "1.3.6.1.4.1.14988.1.1.3.100.1.3", 1, "1.3.6.1.4.1.14988.1.1.3.100.1.4"),
            () => [.. Single("1.3.6.1.4.1.14988.1.1.3.10.0", "Плата", 10), .. Single("1.3.6.1.4.1.14988.1.1.3.11.0", "Процессор", 10)],
            () => Table("1.3.6.1.4.1.2636.3.1.13.1.5", "1.3.6.1.4.1.2636.3.1.13.1.7", 1),
            () => [.. Single("1.3.6.1.4.1.6574.1.2.0", "Система", 1), .. Table("1.3.6.1.4.1.6574.2.1.1.2", "1.3.6.1.4.1.6574.2.1.1.6", 1)],
            () => Table("1.3.6.1.4.1.2021.13.16.2.1.2", "1.3.6.1.4.1.2021.13.16.2.1.3", 1000),
        ];
        var used = new List<Func<List<SnmpSensor>>>(); var res = new List<SnmpSensor>();
        foreach (var s in all)
        {
            var r = s();
            if (r.Count == 0) continue;
            used.Add(s);
            // Один и тот же датчик бывает и в общей таблице, и в таблице производителя.
            res.AddRange(r.Where(n => res.All(o => o.Name != n.Name)).ToList());
        }
        _sources ??= used;
        return res;
    }

    static bool Plausible(double v) => v > -60 && v < 250 && v != 0;

    List<SnmpSensor> Single(string oid, string name, double div) =>
        c.Get(oid).Number is { } v && Plausible(v / div) ? [new(name, v / div)] : [];

    List<SnmpSensor> Table(string names, string values, double div, string? unit = null)
    {
        var v = c.Walk(values, 512);
        if (v.Count == 0) return [];
        static string Key(uint[] o) => string.Join('.', o);
        var n = c.Walk(names, 512).ToDictionary(r => Key(r.Oid), r => r.Value.Text);
        var u = unit == null ? null : c.Walk(unit, 512).ToDictionary(r => Key(r.Oid), r => r.Value.Number);
        var res = new List<SnmpSensor>();
        foreach (var r in v)
        {
            var id = Key(r.Oid);
            if (u != null && u.GetValueOrDefault(id) != 1) continue;
            if (r.Value.Number is { } x && Plausible(x / div)) res.Add(new(n.GetValueOrDefault(id) ?? $"Датчик {id}", x / div));
        }
        return res;
    }

    /// <summary>ENTITY-SENSOR-MIB: тип 8 — градусы Цельсия, множитель и число знаков заданы отдельно.</summary>
    List<SnmpSensor> Entity(string @base)
    {
        var res = new List<SnmpSensor>();
        foreach (var i in c.Walk(@base + "1").Where(r => r.Value.Number == 8).Select(r => r.Oid).Take(64))
        {
            uint[] At(string b) => [.. SnmpClient.Parse(b), .. i];
            var v = c.Get([.. new[] { 2, 3, 4, 5 }.Select(k => At(@base + k)), .. new[] { 7, 2 }.Select(k => At("1.3.6.1.2.1.47.1.1.1.1." + k))]);
            if (v[2].Number is not { } raw || (v[3].Number ?? 1) != 1) continue;
            var x = raw * Math.Pow(10, 3 * ((v[0].Number ?? 9) - 9) - (v[1].Number ?? 0));
            if (Plausible(x)) res.Add(new(v[4].Text ?? v[5].Text ?? "Датчик " + string.Join('.', i), x));
        }
        return res;
    }
}
