import Foundation

// SNMP v1, v2c и v3 без сторонних библиотек: только чтение (GET, GETNEXT, GETBULK).

enum SnmpError: Error, LocalizedError {
    case resolve(String), noAnswer, refused, badReply, cancelled, agent(Int), v3(String)

    var errorDescription: String? {
        switch self {
        case .resolve(let h): "Не удалось найти адрес узла \(h)"
        case .noAnswer: "Устройство не ответило по SNMP. Проверьте, что SNMP на нём включён, community и версия указаны верно, а опрос с этого адреса разрешён: при неверной community устройства обычно молчат."
        case .refused: "На устройстве не работает SNMP: порт закрыт"
        case .badReply: "Устройство прислало непонятный ответ"
        case .cancelled: "Остановлено"
        case .agent(16): "Пользователю SNMPv3 не разрешено чтение: проверьте его права на устройстве"
        case .v3(let t): t
        case .agent(let c): "Устройство отклонило запрос, код \(c)"
        }
    }
}

enum SnmpValue {
    case int(Int64), uint(UInt64), bytes([UInt8]), oid([UInt32]), none

    var number: Double? { switch self { case .int(let v): Double(v); case .uint(let v): Double(v); default: nil } }
    var counter: UInt64? { switch self { case .uint(let v): v; case .int(let v): v >= 0 ? UInt64(v) : nil; default: nil } }
    var text: String? {
        guard case .bytes(let b) = self else { return nil }
        let cut = Data(b.prefix { $0 != 0 })
        let s = String(data: cut, encoding: .utf8) ?? String(data: cut, encoding: .isoLatin1) ?? ""
        let clean = String(String.UnicodeScalarView(s.unicodeScalars.map { $0.properties.generalCategory == .control ? " " : $0 }))
        let t = clean.split(separator: " ").joined(separator: " ")
        return t.isEmpty ? nil : String(t.prefix(300))
    }
}

/// Кодирование BER.
enum Ber {
    static func tlv(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] {
        let n = body.count
        if n < 128 { return [tag, UInt8(n)] + body }
        if n < 256 { return [tag, 0x81, UInt8(n)] + body }
        return [tag, 0x82, UInt8(n >> 8), UInt8(n & 255)] + body
    }

    static func int(_ v: Int) -> [UInt8] {
        var b = (0..<8).map { UInt8(truncatingIfNeeded: v >> (56 - 8 * $0)) }
        while b.count > 1, (b[0] == 0 && b[1] < 128) || (b[0] == 255 && b[1] >= 128) { b.removeFirst() }
        return tlv(2, b)
    }

    static func oid(_ o: [UInt32]) -> [UInt8] {
        var b: [UInt8] = []
        for v in [o[0] * 40 + o[1]] + o.dropFirst(2) {
            var part = [UInt8(v & 127)], r = v >> 7
            while r > 0 { part.insert(UInt8(r & 127) | 128, at: 0); r >>= 7 }
            b += part
        }
        return tlv(6, b)
    }

    struct Reader {
        let d: [UInt8]
        var i: Int
        let end: Int
        init(_ d: [UInt8]) { self.d = d; i = 0; end = d.count }
        init(_ d: [UInt8], _ from: Int, _ to: Int) { self.d = d; i = from; end = to }
        var more: Bool { i < end }
        var bytes: [UInt8] { Array(d[i..<end]) }

        /// Тег и границы содержимого; указатель переходит за элемент.
        mutating func next() throws -> (tag: UInt8, body: Reader) {
            guard i + 2 <= end else { throw SnmpError.badReply }
            let tag = d[i]; var n = Int(d[i + 1]); i += 2
            if n >= 128 {
                let k = n & 127
                guard k >= 1, k <= 4, i + k <= end else { throw SnmpError.badReply }
                n = d[i..<i + k].reduce(0) { $0 << 8 | Int($1) }; i += k
            }
            guard n <= end - i else { throw SnmpError.badReply }
            defer { i += n }
            return (tag, Reader(d, i, i + n))
        }

        mutating func expect(_ tag: UInt8) throws -> Reader {
            let r = try next()
            guard r.tag == tag else { throw SnmpError.badReply }
            return r.body
        }

        var signed: Int64 {
            var v: Int64 = more && d[i] >= 128 ? -1 : 0
            for b in d[i..<end].suffix(8) { v = v << 8 | Int64(b) }
            return v
        }
        var unsigned: UInt64 { d[i..<end].suffix(8).reduce(0) { $0 << 8 | UInt64($1) } }

        func oid() throws -> [UInt32] {
            var out: [UInt32] = [], v: UInt64 = 0
            for b in d[i..<end] {
                v = v << 7 | UInt64(b & 127)
                guard v <= UInt64(UInt32.max) else { throw SnmpError.badReply }
                if b < 128 { out.append(UInt32(v)); v = 0 }
            }
            guard let f = out.first else { throw SnmpError.badReply }
            let a = min(f / 40, 2)
            return [a, f - a * 40] + out.dropFirst()
        }
    }
}

/// Один опрашиваемый узел. Методы блокируют поток: вызывать не из главного и по одному.
final class SnmpClient: @unchecked Sendable {
    typealias Row = (oid: [UInt32], value: SnmpValue)
    /// Групповые запросы есть в v2c и v3.
    let v2: Bool
    private let community: [UInt8]
    private let usm: SnmpUsm?
    private var fd: Int32 = -1
    private var reqID = Int.random(in: 1...0x3fff_ffff)
    private let lock = NSLock()
    private var stopped = false
    var timeout = 2.0
    var tries = 3

    init(host: String, port: Int, community: String, v2: Bool, v3: SnmpV3? = nil) throws {
        self.v2 = v2 || v3 != nil
        usm = v3.map(SnmpUsm.init)
        self.community = Array(community.utf8)
        var hints = addrinfo(); hints.ai_socktype = SOCK_DGRAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let first = res else { throw SnmpError.resolve(host) }
        defer { freeaddrinfo(res) }
        var p: UnsafeMutablePointer<addrinfo>? = first
        while let a = p {
            let s = socket(a.pointee.ai_family, SOCK_DGRAM, 0)
            if s >= 0 {
                // connect: ядро пропустит ответы только с этого адреса.
                if connect(s, a.pointee.ai_addr, a.pointee.ai_addrlen) == 0 { fd = s; break }
                close(s)
            }
            p = a.pointee.ai_next
        }
        guard fd >= 0 else { throw SnmpError.noAnswer }
    }

    deinit { if fd >= 0 { close(fd) } }

    func cancel() { lock.withLock { stopped = true } }
    private var isStopped: Bool { lock.withLock { stopped } }

    static func parse(_ s: String) -> [UInt32] { s.split(separator: ".").compactMap { UInt32($0) } }

    // MARK: Запросы

    private func request(_ pdu: UInt8, _ oids: [[UInt32]], maxRep: Int = 0) throws -> (error: Int, rows: [Row]) {
        reqID = reqID % 0x3fff_ffff + 1
        let binds = oids.flatMap { Ber.tlv(0x30, Ber.oid($0) + [5, 0]) }
        let head = Ber.int(reqID) + Ber.int(0) + Ber.int(maxRep)   // для GETBULK это non-repeaters и max-repetitions
        let body = Ber.tlv(pdu, head + Ber.tlv(0x30, binds))
        func message() throws -> [UInt8] { try usm?.seal(body, id: reqID) ?? Ber.tlv(0x30, Ber.int(v2 ? 1 : 0) + Ber.tlv(4, community) + body) }
        var fixes = 0
        var buf = [UInt8](repeating: 0, count: 65536)
        var refused = false
        for n in 0..<tries {
            if isStopped { throw SnmpError.cancelled }
            if n > 0, let usm, usm.ambiguous { usm.flip() }
            var msg = try message()
            if send(fd, msg, msg.count, 0) < 0 { if errno == ECONNREFUSED { refused = true }; usleep(200_000); continue }
            var deadline = Date().addingTimeInterval(timeout)
            while true {
                let left = deadline.timeIntervalSinceNow
                if left <= 0 { break }
                if isStopped { throw SnmpError.cancelled }
                let slice = min(left, 0.25)
                var tv = timeval(tv_sec: 0, tv_usec: suseconds_t(max(1000, slice * 1e6)))
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                let n = recv(fd, &buf, buf.count, 0)
                if n < 0 { if errno == ECONNREFUSED { refused = true; break }; continue }
                refused = false
                // Чужой, опоздавший или повреждённый пакет пропускаем.
                let d = Array(buf[0..<n])
                guard let usm else {
                    if let r = try? Self.decode(d), r.id == reqID { return (r.error, r.rows) }
                    continue
                }
                do {
                    switch try usm.open(d, id: reqID) {
                    case .skip: continue
                    case .pdu(let p): if let r = try? Self.decode(pdu: p), r.id == reqID { return (r.error, r.rows) }
                    case .again:
                        // Узел сообщил свой номер или часы: повторяем запрос уже с ними.
                        fixes += 1
                        if fixes > 5 { throw SnmpError.v3("Не удалось согласовать время с устройством по SNMPv3") }
                        msg = try message()
                        _ = send(fd, msg, msg.count, 0)
                        deadline = Date().addingTimeInterval(timeout)
                    }
                } catch SnmpError.badReply { continue }
            }
        }
        throw refused ? SnmpError.refused : usm?.silence ?? SnmpError.noAnswer
    }

    static func decode(_ d: [UInt8]) throws -> (id: Int, error: Int, rows: [Row]) {
        var top = Ber.Reader(d)
        var m = try top.expect(0x30)
        _ = try m.expect(2); _ = try m.expect(4)
        return try decode(pdu: try m.expect(0xA2))
    }

    static func decode(pdu: Ber.Reader) throws -> (id: Int, error: Int, rows: [Row]) {
        var p = pdu
        let id = Int(try p.expect(2).signed), err = Int(try p.expect(2).signed)
        _ = try p.expect(2)
        var list = try p.expect(0x30), rows: [Row] = []
        while list.more {
            var b = try list.expect(0x30)
            let o = try b.expect(6).oid()
            let (tag, v) = try b.next()
            let value: SnmpValue = switch tag {
            case 2: .int(v.signed)
            case 0x41, 0x42, 0x43, 0x46, 0x47: .uint(v.unsigned)
            case 4: .bytes(Array(v.d[v.i..<v.end]))
            case 6: .oid((try? v.oid()) ?? [])
            default: .none   // нет такого объекта или конец таблицы
            }
            rows.append((o, value))
        }
        return (id, err, rows)
    }

    /// Отдельные значения; чего нет на устройстве, то nil.
    func get(_ oids: [[UInt32]]) throws -> [SnmpValue?] {
        var out: [SnmpValue?] = []
        // v1 отклоняет весь запрос, если нет хотя бы одного объекта.
        let step = v2 ? 16 : 1
        for from in stride(from: 0, to: oids.count, by: step) {
            let part = Array(oids[from..<min(from + step, oids.count)])
            let r = try request(0xA0, part)
            for o in part {
                let v = r.error == 0 ? r.rows.first { $0.oid == o }?.value : nil
                if case .some(.none) = v { out.append(nil) } else { out.append(v) }
            }
        }
        return out
    }

    func get(_ oid: String) throws -> SnmpValue? { try get([Self.parse(oid)])[0] }

    /// Столбец таблицы: остаток OID (номер строки) и значение.
    func walk(_ base: String, limit: Int = 4096) throws -> [Row] {
        let root = Self.parse(base)
        var cur = root, out: [Row] = [], rep = 20
        while out.count < limit {
            let r = try v2 ? request(0xA5, [cur], maxRep: rep) : request(0xA1, [cur])
            if r.error == 1, v2, rep > 1 { rep /= 2; continue }   // ответ не поместился в пакет
            if r.error == 2 { break }                             // v1: дальше ничего нет
            if r.error != 0 { throw SnmpError.agent(r.error) }
            if r.rows.isEmpty { break }
            for row in r.rows {
                if case .none = row.value { return out }
                // Номера обязаны расти, иначе неисправный агент завёл бы нас в бесконечный цикл.
                guard row.oid.starts(with: root), row.oid.count > root.count, cur.lexicographicallyPrecedes(row.oid) else { return out }
                cur = row.oid
                out.append((Array(row.oid.dropFirst(root.count)), row.value))
            }
        }
        return out
    }
}

// MARK: - Данные устройства

struct SnmpInfo {
    var name = "", descr = "", location = "", contact = ""
    var uptime: Double?
    /// Время работы самого агента: по нему видно перезагрузку.
    var agentUptime: Double?
    var cpu: Double?
}

struct SnmpSensor: Identifiable {
    var id: String
    var name: String
    var value: Double
}

struct SnmpCounters {
    var octIn: UInt64?, octOut: UInt64?
    var errIn: UInt64?, errOut: UInt64?, dropIn: UInt64?, dropOut: UInt64?
    /// Счётчики трафика 64-битные (32-битный на гигабите переполняется за 34 секунды).
    var wide = false
}

struct SnmpPort: Identifiable {
    let id: UInt32
    var name = "", alias = "", type = 0
    var speed: Double = 0            // бит/с, 0 — неизвестна
    var admin = 1, oper = 0
    var last = SnmpCounters()
    var inRate: Double?, outRate: Double?
    /// Прибавка с начала наблюдения.
    var newErrors: UInt64 = 0, newDrops: UInt64 = 0
    var history: [SnmpPoint] = []

    var up: Bool { oper == 1 }
    var state: String { admin == 2 ? "выключен" : up ? "активен" : "нет связи" }
    var errors: UInt64? { Self.sum(last.errIn, last.errOut) }
    var drops: UInt64? { Self.sum(last.dropIn, last.dropOut) }
    var load: Double? {
        guard speed > 0, let i = inRate, let o = outRate else { return nil }
        return min(100, max(i, o) / speed * 100)
    }
    private static func sum(_ a: UInt64?, _ b: UInt64?) -> UInt64? { a == nil && b == nil ? nil : (a ?? 0) &+ (b ?? 0) }
}

struct SnmpPoint { let time: Date; let i: Double?; let o: Double? }

enum SnmpMath {
    static let keep = 360

    /// Прибавка счётчика с учётом переполнения; nil — счётчик сброшен или его нет.
    static func delta(_ a: UInt64?, _ b: UInt64?, wide: Bool) -> UInt64? {
        guard let a, let b else { return nil }
        if b >= a { return b - a }
        return wide || a > 0xFFFF_FFFF ? nil : b + 0x1_0000_0000 - a
    }

    /// Перезагрузка: время агента разошлось с часами. Простого «стало меньше» мало: за время обрыва оно может обогнать прежнее. Раз в 497 дней счётчик переполняется, это не перезагрузка.
    static func rebooted(_ was: Double?, _ now: Double?, sec: Double) -> Bool {
        guard let was, let now else { return false }
        let d = now - was
        return abs((d < -40_000_000 ? d + 42_949_672.96 : d) - sec) > max(10, sec * 0.1)
    }

    /// Новые показания порта через `sec` секунд после прошлых; reset — устройство перезагружалось.
    static func apply(_ p: inout SnmpPort, _ c: SnmpCounters, sec: Double, reset: Bool, now: Date) {
        func rate(_ a: UInt64?, _ b: UInt64?) -> Double? {
            guard !reset, sec > 0, c.wide == p.last.wide, let d = delta(a, b, wide: c.wide) else { return nil }
            let r = Double(d) * 8 / sec
            // Быстрее самого порта не бывает: это сброс счётчика, а не трафик.
            return p.speed > 0 && r > p.speed * 1.5 ? nil : r
        }
        p.inRate = rate(p.last.octIn, c.octIn)
        p.outRate = rate(p.last.octOut, c.octOut)
        if !reset {
            // Ошибки не растут на миллиарды за опрос: такой скачок — тоже сброс.
            func add(_ a: UInt64?, _ b: UInt64?) -> UInt64 { let d = delta(a, b, wide: false) ?? 0; return d < 0x8000_0000 ? d : 0 }
            p.newErrors += add(p.last.errIn, c.errIn) + add(p.last.errOut, c.errOut)
            p.newDrops += add(p.last.dropIn, c.dropIn) + add(p.last.dropOut, c.dropOut)
        }
        p.last = c
        p.history.append(SnmpPoint(time: now, i: p.inRate, o: p.outRate))
        if p.history.count > keep { p.history.removeFirst(p.history.count - keep) }
    }

    static func rate(_ v: Double?) -> String {
        guard let v else { return "—" }
        let (d, u) = unit(v)
        let x = v / d
        return "\(x >= 100 || x == x.rounded() ? x.fmt(0) : x.fmt(1)) \(u)"
    }

    static func unit(_ v: Double) -> (Double, String) {
        v >= 0.9995e9 ? (1e9, "Гбит/с") : v >= 0.9995e6 ? (1e6, "Мбит/с") : v >= 0.9995e3 ? (1e3, "Кбит/с") : (1, "бит/с")
    }

    static func uptime(_ s: Double?) -> String {
        guard let s else { return "—" }
        let m = Int(s) / 60
        return m >= 1440 ? "\(m / 1440) д \(m % 1440 / 60) ч" : m >= 60 ? "\(m / 60) ч \(m % 60) мин" : m > 0 ? "\(m) мин" : "\(Int(s)) с"
    }
}

/// Чтение устройства: сведения, порты, датчики.
final class SnmpDevice: @unchecked Sendable {
    let c: SnmpClient
    init(_ c: SnmpClient) { self.c = c }

    func info() throws -> SnmpInfo {
        let sys = "1.3.6.1.2.1.1."
        let v = try c.get(["1.0", "3.0", "4.0", "5.0", "6.0"].map { SnmpClient.parse(sys + $0) }
            + ["1.3.6.1.2.1.25.1.1.0", "1.3.6.1.6.3.10.2.1.3.0"].map(SnmpClient.parse))
        var i = SnmpInfo()
        i.descr = v[0]?.text ?? ""; i.contact = v[2]?.text ?? ""; i.name = v[3]?.text ?? ""; i.location = v[4]?.text ?? ""
        i.agentUptime = v[1]?.number.map { $0 / 100 }
        // sysUpTime обнуляется каждые 497 дней, поэтому берём самое большое из известных значений.
        i.uptime = [i.agentUptime, v[5]?.number.map { $0 / 100 }, v[6]?.number].compactMap { $0 }.max()
        i.cpu = try cpu()
        return i
    }

    private var cpuBase: String?, cpuKnown = false
    private func cpu() throws -> Double? {
        for b in cpuKnown ? [cpuBase].compactMap({ $0 }) : ["1.3.6.1.2.1.25.3.3.1.2", "1.3.6.1.4.1.9.9.109.1.1.1.1.7"] {
            let v = try c.walk(b, limit: 512).compactMap { $0.value.number }
            if !v.isEmpty { cpuBase = b; cpuKnown = true; return v.reduce(0, +) / Double(v.count) }
        }
        cpuKnown = true
        return nil
    }

    private func column(_ oid: String) throws -> [UInt32: SnmpValue] {
        var d: [UInt32: SnmpValue] = [:]
        for r in try c.walk(oid) where r.oid.count == 1 { d[r.oid[0]] = r.value }
        return d
    }

    func ports() throws -> [SnmpPort] {
        let t = "1.3.6.1.2.1.2.2.1.", x = "1.3.6.1.2.1.31.1.1.1."
        let descr = try column(t + "2"), type = try column(t + "3"), speed = try column(t + "5")
        let name = try column(x + "1"), high = try column(x + "15"), alias = try column(x + "18")
        return Set(descr.keys).union(type.keys).union(name.keys).sorted().map { i in
            var p = SnmpPort(id: i)
            p.name = name[i]?.text ?? descr[i]?.text ?? "Порт \(i)"
            p.alias = alias[i]?.text ?? ""
            if p.alias.isEmpty, let d = descr[i]?.text, d != p.name { p.alias = d }
            p.type = Int(type[i]?.number ?? 0)
            let h = high[i]?.number ?? 0
            p.speed = h > 0 ? h * 1e6 : speed[i]?.number ?? 0
            return p
        }
    }

    /// Когда получены счётчики: после потерянных пакетов это заметно позже начала опроса.
    private(set) var readAt = Date()

    /// Состояние и счётчики всех портов за один проход.
    func counters() throws -> [UInt32: (admin: Int, oper: Int, c: SnmpCounters)] {
        let t = "1.3.6.1.2.1.2.2.1.", x = "1.3.6.1.2.1.31.1.1.1."
        // Счётчики трафика первыми: по ним считается скорость.
        let hin = try column(x + "6")
        readAt = Date()
        let hout = try column(x + "10")
        let needNarrow = hin.isEmpty || hout.isEmpty
        let oper = try column(t + "8"), admin = try column(t + "7")
        let missing = oper.keys.contains { hin[$0] == nil || hout[$0] == nil }
        let lin = needNarrow || missing ? try column(t + "10") : [:]
        if needNarrow { readAt = Date() }
        let lout = needNarrow || missing ? try column(t + "16") : [:]
        let ei = try column(t + "14"), eo = try column(t + "20"), di = try column(t + "13"), dout = try column(t + "19")
        var out: [UInt32: (Int, Int, SnmpCounters)] = [:]
        for i in Set(oper.keys).union(hin.keys).union(lin.keys) {
            var k = SnmpCounters()
            if let a = hin[i]?.counter, let b = hout[i]?.counter { k.octIn = a; k.octOut = b; k.wide = true }
            else { k.octIn = lin[i]?.counter; k.octOut = lout[i]?.counter }
            k.errIn = ei[i]?.counter; k.errOut = eo[i]?.counter; k.dropIn = di[i]?.counter; k.dropOut = dout[i]?.counter
            out[i] = (Int(admin[i]?.number ?? 1), Int(oper[i]?.number ?? 0), k)
        }
        return out
    }

    // MARK: Температура

    private var sources: [() throws -> [SnmpSensor]]?

    func sensors() throws -> [SnmpSensor] {
        let all: [() throws -> [SnmpSensor]] = sources ?? [
            { try self.entity("1.3.6.1.2.1.99.1.1.1.") },
            { try self.entity("1.3.6.1.4.1.9.9.91.1.1.1.1.") },
            { try self.table("1.3.6.1.4.1.9.9.13.1.3.1.2", "1.3.6.1.4.1.9.9.13.1.3.1.3", 1) },
            { try self.table("1.3.6.1.4.1.14988.1.1.3.100.1.2", "1.3.6.1.4.1.14988.1.1.3.100.1.3", 1, unit: "1.3.6.1.4.1.14988.1.1.3.100.1.4") },
            { try self.single("1.3.6.1.4.1.14988.1.1.3.10.0", "Плата", 10) + self.single("1.3.6.1.4.1.14988.1.1.3.11.0", "Процессор", 10) },
            { try self.table("1.3.6.1.4.1.2636.3.1.13.1.5", "1.3.6.1.4.1.2636.3.1.13.1.7", 1) },
            { try self.single("1.3.6.1.4.1.6574.1.2.0", "Система", 1) + self.table("1.3.6.1.4.1.6574.2.1.1.2", "1.3.6.1.4.1.6574.2.1.1.6", 1) },
            { try self.table("1.3.6.1.4.1.2021.13.16.2.1.2", "1.3.6.1.4.1.2021.13.16.2.1.3", 1000) },
        ]
        var used: [() throws -> [SnmpSensor]] = [], out: [SnmpSensor] = []
        for s in all {
            let r = try s()
            if r.isEmpty { continue }
            used.append(s)
            // Один и тот же датчик бывает и в общей таблице, и в таблице производителя.
            out += r.filter { n in !out.contains { $0.name == n.name } }
        }
        if sources == nil { sources = used }
        return out
    }

    private static func plausible(_ v: Double) -> Bool { v > -60 && v < 250 && v != 0 }

    private func single(_ oid: String, _ name: String, _ div: Double) throws -> [SnmpSensor] {
        guard let v = try c.get(oid)?.number, Self.plausible(v / div) else { return [] }
        return [SnmpSensor(id: oid, name: name, value: v / div)]
    }

    private func table(_ names: String, _ values: String, _ div: Double, unit: String? = nil) throws -> [SnmpSensor] {
        let v = try c.walk(values, limit: 512)
        if v.isEmpty { return [] }
        let n = Dictionary(try c.walk(names, limit: 512).map { ($0.oid, $0.value.text) }) { a, _ in a }
        let u = try unit.map { Dictionary(try c.walk($0, limit: 512).map { ($0.oid, $0.value.number) }) { a, _ in a } }
        return v.compactMap { r in
            if let u, u[r.oid] != 1 { return nil }
            guard let x = r.value.number, Self.plausible(x / div) else { return nil }
            let id = r.oid.map(String.init).joined(separator: ".")
            return SnmpSensor(id: values + "." + id, name: (n[r.oid] ?? nil) ?? "Датчик \(id)", value: x / div)
        }
    }

    /// ENTITY-SENSOR-MIB: тип 8 — градусы Цельсия, множитель и число знаков заданы отдельно.
    private func entity(_ base: String) throws -> [SnmpSensor] {
        let ids = try c.walk(base + "1").filter { $0.value.number == 8 }.map(\.oid).prefix(64)
        var out: [SnmpSensor] = []
        for i in ids {
            let v = try c.get([2, 3, 4, 5].map { SnmpClient.parse(base + "\($0)") + i } + [7, 2].map { SnmpClient.parse("1.3.6.1.2.1.47.1.1.1.1.\($0)") + i })
            guard let raw = v[2]?.number, (v[3]?.number ?? 1) == 1 else { continue }
            let x = raw * pow(10, 3 * ((v[0]?.number ?? 9) - 9) - (v[1]?.number ?? 0))
            guard Self.plausible(x) else { continue }
            let id = i.map(String.init).joined(separator: ".")
            out.append(SnmpSensor(id: base + id, name: v[4]?.text ?? v[5]?.text ?? "Датчик \(id)", value: x))
        }
        return out
    }
}
