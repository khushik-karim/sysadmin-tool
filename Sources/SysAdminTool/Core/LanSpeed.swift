import CryptoKit
import Foundation

/// Скорость между двумя устройствами с этой программой. Обмен одинаков на macOS, Windows и Android:
/// TCP 47813, первая строка «SATLAN1 ОПЕРАЦИЯ сеанс мс имя», ответ «OK система|имя» или «BUSY».
/// PING — эхо по байту; DOWN — данные отсюда заданное время; UP — данные сюда, обратно каждые 250 мс
/// идут отметки (мс и байты, по 8 байт). Скорость всегда считает получатель: у отправителя её завышают буферы.
/// Если у принимающей стороны задан код (агент), до «OK» она пишет «AUTH случайная_строка», а в ответ ждёт подпись
/// HMAC-SHA256 этой строки и запроса: сам код по сети не идёт. Неверная подпись — «DENIED».
/// Поиск: UDP на том же порту, «SATLAN1?» → «SATLAN1!порт|система|имя».
enum LanSpeed {
    static let port = 47813, streams = 4, chunk = 128 * 1024, warmup = 1500.0

    struct Peer: Identifiable, Hashable { let ip: String; let port: Int; let system: String; let name: String; var id: String { "\(ip):\(port)" } }

    struct Failure: LocalizedError { let text: String; init(_ t: String) { text = t }; var errorDescription: String? { text } }

    enum Phase { case ping, down, up, done }

    struct Result {
        var phase = Phase.ping
        var system = "", name = ""
        var ping: Double?, jitter: Double?, loaded: Double?
        var down: Double?, up: Double?, live: Double?
        var downSeries: [Double] = [], upSeries: [Double] = []
        var bytes: UInt64 = 0
    }

#if os(iOS)
    static var deviceName: String { clean(Optional("iPhone") ?? "Mac") }
#else
    static var deviceName: String { clean(Host.current().localizedName ?? "Mac") }
#endif

    /// Имя пришло из сети: одна строка, без управляющих символов и не длиннее 60 знаков.
    static func clean(_ s: String) -> String {
        let bad: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator]
        let t = String(String.UnicodeScalarView(s.unicodeScalars.map { bad.contains($0.properties.generalCategory) || $0 == "|" ? " " : $0 }))
        return String(t.trimmingCharacters(in: .whitespaces).prefix(60))
    }

    static func allowed(_ ip: String) -> Bool { NetInfo.isPrivateIPv4(ip) || ip.hasPrefix("127.") }

    static func ownAddresses() -> [String] {
        NetInfo.interfaces().filter { $0.isUp && !$0.isLoopback }.flatMap { $0.ipv4.map(\.address) }.filter { NetInfo.isPrivateIPv4($0) && !$0.hasPrefix("169.254.") }
    }

    static func median(_ a: [Double]) -> Double? {
        let s = a.sorted()
        return s.isEmpty ? nil : s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    // MARK: выводы

    static func notes(_ r: Result) -> [(RTone, String)] {
        guard let d = r.down, let u = r.up else { return [] }
        var n: [(RTone, String)] = []
        let lo = min(d, u), hi = max(d, u)
        if hi < 100, lo > 80 {
            n.append((.warn, "Скорость упёрлась в 100 Мбит/с. Обычно это порт на 100 Мбит/с или кабель, в котором работают не все 4 пары: проверьте кабель и порты на пути."))
        } else if lo >= 900 {
            n.append((.good, hi > 1000 ? "Сеть работает быстрее гигабита." : "Полная скорость гигабитной сети."))
        } else if hi < 50 {
            n.append((.bad, "Для локальной сети это медленно. По Wi-Fi подойдите ближе к роутеру и перейдите на 5 ГГц, по кабелю проверьте порт и сам кабель."))
        } else {
            n.append((.plain, "Для Wi-Fi это обычная скорость. По гигабитному кабелю ожидайте около 940 Мбит/с."))
        }
        if hi > lo * 2, hi - lo > 20 { n.append((.warn, "В одну сторону заметно быстрее, чем в другую. По Wi-Fi так бывает из-за слабого передатчика или помех, по кабелю — из-за ошибок на порту.")) }
        if let p = r.ping, let l = r.loaded, l - p > 50 { n.append((.warn, "Под нагрузкой задержка выросла на \(Int((l - p).rounded())) мс: во время больших копирований звонки и удалённый рабочий стол будут подтормаживать.")) }
        return n
    }
}

/// Код доступа агента: 10 знаков без похожих друг на друга букв и цифр. Регистр, пробелы и дефисы не важны.
enum LanCode {
    private static let letters = Array("23456789ABCDEFGHJKLMNPQRSTUVWXYZ")
    static let minimum = 8

    static func make() -> String { String((0..<10).map { _ in letters.randomElement()! }) }
    static func clean(_ s: String) -> String { String(s.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }) }
    static func pretty(_ s: String) -> String { s.count == 10 ? "\(s.prefix(5))-\(s.suffix(5))" : s }
    static func nonce() -> String { (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined() }

    private static func mac(_ code: String, _ nonce: String, _ op: String, _ session: String, _ ms: Int) -> HMAC<SHA256>.MAC {
        HMAC<SHA256>.authenticationCode(for: Data("SATLAN1|\(nonce)|\(op)|\(session)|\(ms)".utf8), using: SymmetricKey(data: Data(clean(code).utf8)))
    }
    static func sign(_ code: String, nonce: String, op: String, session: String, ms: Int) -> String {
        mac(code, nonce, op, session, ms).map { String(format: "%02x", $0) }.joined()
    }
    static func check(_ answer: String?, _ code: String, nonce: String, op: String, session: String, ms: Int) -> Bool {
        let a = Array((answer ?? "").utf8), b = Array(sign(code, nonce: nonce, op: op, session: session, ms: ms).utf8)
        return a.count == b.count && zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

/// Неблокирующий сокет: все ожидания короткие, поэтому остановка срабатывает сразу.
final class LanSocket {
    let fd: Int32
    init(_ fd: Int32) {
        self.fd = fd
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, 4)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    }
    deinit { close(fd) }

    func wait(_ events: Int32, _ ms: Int) -> Bool {
        var p = pollfd(fd: fd, events: Int16(events), revents: 0)
        return poll(&p, 1, Int32(max(0, ms))) > 0
    }

    /// Прочитано байт; 0 — за это время ничего не пришло; -1 — соединение закрыто.
    func read(_ buf: UnsafeMutableRawPointer, _ size: Int, _ ms: Int) -> Int {
        guard wait(POLLIN, ms) else { return 0 }
        let n = recv(fd, buf, size, 0)
        return n > 0 ? n : n < 0 && (errno == EAGAIN || errno == EINTR) ? 0 : -1
    }

    func write(_ buf: UnsafeRawPointer, _ size: Int, _ ms: Int) -> Int {
        guard wait(POLLOUT, ms) else { return 0 }
        let n = send(fd, buf, size, 0)
        return n >= 0 ? n : errno == EAGAIN || errno == EINTR || errno == ENOBUFS ? 0 : -1
    }

    /// Всё целиком или false.
    func readAll(_ buf: UnsafeMutableRawPointer, _ size: Int, _ ms: Int) -> Bool {
        let end = LanSocket.now() + Double(ms); var got = 0
        while got < size {
            let left = Int(end - LanSocket.now()); if left <= 0 { return false }
            let n = read(buf + got, size - got, left); if n < 0 { return false }
            got += n
        }
        return true
    }

    func writeAll(_ d: Data, _ ms: Int) -> Bool {
        let end = LanSocket.now() + Double(ms); var sent = 0
        return d.withUnsafeBytes { p in
            while sent < d.count {
                let left = Int(end - LanSocket.now()); if left <= 0 { return false }
                let n = write(p.baseAddress! + sent, d.count - sent, left); if n < 0 { return false }
                sent += n
            }
            return true
        }
    }

    func line(_ ms: Int) -> String? {
        let end = LanSocket.now() + Double(ms); var out = Data(); var b: UInt8 = 0
        while out.count < 400 {
            let left = Int(end - LanSocket.now()); if left <= 0 { return nil }
            let n = read(&b, 1, left); if n < 0 { return nil }
            if n == 0 { continue }
            if b == 10 { return String(decoding: out, as: UTF8.self) }
            out.append(b)
        }
        return nil
    }

    static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

    static func v4(_ ip: UInt32, _ port: Int) -> sockaddr_in {
        var a = sockaddr_in(); a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); a.sin_family = sa_family_t(AF_INET)
        a.sin_port = in_port_t(port).bigEndian; a.sin_addr.s_addr = ip
        return a
    }
    static func text(_ a: sockaddr_in) -> String {
        var a = a.sin_addr, b = [CChar](repeating: 0, count: 16)
        inet_ntop(AF_INET, &a, &b, 16)
        return String(cString: b)
    }
    static func with<T>(_ a: inout sockaddr_in, _ f: (UnsafeMutablePointer<sockaddr>) -> T) -> T {
        withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1, f) }
    }
    static func noise() -> Data { var g = SystemRandomNumberGenerator(); var d = Data(capacity: LanSpeed.chunk); for _ in 0..<LanSpeed.chunk / 8 { withUnsafeBytes(of: g.next()) { d.append(contentsOf: $0) } }; return d }
}

/// Принимающая сторона. Работает только пока её включил пользователь, пускает только адреса локальной сети,
/// одновременно ведёт один замер, полученное сразу выбрасывает.
final class LanSpeedServer: @unchecked Sendable {
    struct State { var peer = "", ip = "", op = "", rate: Double?; var tests = 0, denied = 0, deniedIp = ""; var lastUsed = Date() }

    private let lock = NSLock()
    private var stopped = false, session = "", active = 0, bytes: UInt64 = 0, seen = (t: LanSocket.now(), b: UInt64(0))
    private var st = State()
    private let name = LanSpeed.deviceName, noise = LanSocket.noise(), code: String, system: String
    private var connections = 0

    /// Пустой код — пускать всех из локальной сети. Агент подписывается, чтобы в поиске его было видно.
    init(code: String = "", agent: Bool = false) { self.code = LanCode.clean(code); system = agent ? "macOS, агент" : Platform.system }

    private func sync<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
    private var isStopped: Bool { sync { stopped } }
    func stop() { sync { stopped = true } }

    /// Что происходит сейчас; скорость — с прошлого вызова.
    func snapshot() -> State {
        sync {
            let t = LanSocket.now(), dt = t - seen.t
            st.rate = active > 0 && (st.op == "DOWN" || st.op == "UP") && dt > 0 ? Double(bytes - seen.b) * 8 / dt / 1000 : nil
            seen = (t, bytes)
            var s = st; if active == 0 { s.peer = ""; s.op = "" }
            return s
        }
    }

    func start(port: Int = LanSpeed.port, idle: Int = 200) throws {
        let tcp = socket(AF_INET, SOCK_STREAM, 0), udp = socket(AF_INET, SOCK_DGRAM, 0)
        var on: Int32 = 1
        setsockopt(tcp, SOL_SOCKET, SO_REUSEADDR, &on, 4)
        var a = LanSocket.v4(INADDR_ANY, port)
        let len = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard LanSocket.with(&a, { bind(tcp, $0, len) }) == 0, listen(tcp, 16) == 0, LanSocket.with(&a, { bind(udp, $0, len) }) == 0 else {
            let busy = errno == EADDRINUSE; close(tcp); close(udp)
            throw LanSpeed.Failure(busy ? "Порт \(port) уже занят: возможно, приём включён в другой копии программы или установлен агент" : "Не удалось открыть порт \(port)")
        }
        let l = LanSocket(tcp), u = LanSocket(udp)
        Thread.detachNewThread { [self] in
            while !isStopped {
                guard l.wait(POLLIN, idle) else { continue }
                var from = sockaddr_in(), n = len
                let c = LanSocket.with(&from) { accept(l.fd, $0, &n) }
                guard c >= 0 else { usleep(20_000); continue }
                let s = LanSocket(c), ip = LanSocket.text(from)
                guard LanSpeed.allowed(ip) else { continue }
                // Один замер держит до 9 соединений; лишние сразу закрываем, чтобы их нельзя было накопить.
                guard sync({ if connections >= 32 { return false }; connections += 1; return true }) else { continue }
                Thread.detachNewThread { [self] in serve(s, ip); sync { connections -= 1 } }
            }
        }
        Thread.detachNewThread { [self] in
            var buf = [UInt8](repeating: 0, count: 64)
            let reply = Data("SATLAN1!\(port)|\(system)|\(name)".utf8)
            while !isStopped {
                guard u.wait(POLLIN, idle) else { continue }
                var from = sockaddr_in(), n = len
                let got = LanSocket.with(&from) { recvfrom(u.fd, &buf, 64, 0, $0, &n) }
                guard got == 8, String(decoding: buf[0..<8], as: UTF8.self) == "SATLAN1?", LanSpeed.allowed(LanSocket.text(from)) else { continue }
                _ = reply.withUnsafeBytes { p in LanSocket.with(&from) { sendto(u.fd, p.baseAddress, p.count, 0, $0, n) } }
            }
        }
    }

    private func serve(_ s: LanSocket, _ ip: String) {
        guard let l = s.line(5000) else { return }
        let p = l.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
        guard p.count == 5, p[0] == "SATLAN1", ["PING", "DOWN", "UP"].contains(p[1]), let ms = Int(p[3]), (0...30_000).contains(ms) else { return }
        if !code.isEmpty {
            let nonce = LanCode.nonce()
            guard s.writeAll(Data("AUTH \(nonce)\n".utf8), 2000), let answer = s.line(5000) else { return }
            guard LanCode.check(answer, code, nonce: nonce, op: p[1], session: p[2], ms: ms) else {
                sync { st.denied += 1; st.deniedIp = ip }
                usleep(1_000_000) // подбирать код перебором долго
                _ = s.writeAll(Data("DENIED\n".utf8), 1000); return
            }
        }
        let ok: Bool = sync {
            if active > 0, session != p[2] || active >= 12 { return false }
            if session != p[2] { st.tests += 1 }
            session = p[2]; active += 1; st.ip = ip; st.peer = LanSpeed.clean(p[4]); st.lastUsed = Date()
            if p[1] != "PING" { st.op = p[1] } else if active == 1 { st.op = "PING" }
            return true
        }
        guard ok else { _ = s.writeAll(Data("BUSY\n".utf8), 1000); return }
        defer { sync { active -= 1; st.lastUsed = Date() } }
        guard s.writeAll(Data("OK \(system)|\(name)\n".utf8), 2000) else { return }
        let t0 = LanSocket.now()
        switch p[1] {
        case "PING":
            var b: UInt8 = 0
            // Весь замер держит это соединение: тишина дольше 10 с значит, что второй стороны уже нет.
            while !isStopped, s.readAll(&b, 1, 10_000), s.writeAll(Data([b]), 2000) {}
        case "DOWN":
            var off = 0
            noise.withUnsafeBytes { d in
                while !isStopped, LanSocket.now() - t0 < Double(ms) {
                    let n = s.write(d.baseAddress! + off, d.count - off, 200)
                    if n < 0 { return }
                    off = (off + n) % d.count
                    sync { bytes += UInt64(n) }
                }
            }
            shutdown(s.fd, SHUT_WR)
            var b = [UInt8](repeating: 0, count: 64)
            let end = LanSocket.now() + 3000
            while !isStopped, LanSocket.now() < end, s.read(&b, 64, 200) >= 0 {}
        default:
            var total: UInt64 = 0, next = 250.0
            let b = UnsafeMutableRawPointer.allocate(byteCount: LanSpeed.chunk, alignment: 8); defer { b.deallocate() }
            func mark() -> Bool {
                var d = Data(); for v in [UInt64(LanSocket.now() - t0), total] { withUnsafeBytes(of: v.bigEndian) { d.append(contentsOf: $0) } }
                return s.writeAll(d, 2000)
            }
            while !isStopped, LanSocket.now() - t0 < Double(ms) + 10_000 {
                let n = s.read(b, LanSpeed.chunk, max(1, Int(next - (LanSocket.now() - t0))))
                if n < 0 { break }
                total += UInt64(n); sync { bytes += UInt64(n) }
                let t = LanSocket.now() - t0
                if t >= next { next = t + 250; if !mark() { return } }
            }
            _ = mark()
        }
    }
}

/// Сторона, которая запускает замер.
final class LanSpeedClient: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false, error: String?
    private let session = String(UInt64.random(in: 1...UInt64.max), radix: 36), name = LanSpeed.deviceName, code: String
    private var addr = sockaddr_in()

    private func sync<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
    init(code: String = "") { self.code = LanCode.clean(code) }
    func cancel() { sync { cancelled = true } }
    var isCancelled: Bool { sync { cancelled } }
    private func fail(_ t: String) { sync { if error == nil { error = t } } }

    private final class Counter: @unchecked Sendable {
        private let l = NSLock(); private var v: UInt64 = 0
        func add(_ n: Int) { l.lock(); v += UInt64(n); l.unlock() }
        var value: UInt64 { l.lock(); defer { l.unlock() }; return v }
    }
    private final class Marks: @unchecked Sendable {
        private let l = NSLock(); private var a: [(ms: Double, bytes: Double)] = [(0, 0)]
        func add(_ ms: UInt64, _ b: UInt64) { l.lock(); a.append((Double(ms), Double(b))); l.unlock() }
        var all: [(ms: Double, bytes: Double)] { l.lock(); defer { l.unlock() }; return a }
    }

    private func open() throws -> LanSocket {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw LanSpeed.Failure("Не удалось открыть соединение") }
        let s = LanSocket(fd)
        var a = addr
        if LanSocket.with(&a, { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }) != 0 {
            if errno == EINPROGRESS {
                let end = LanSocket.now() + 4000; var ready = false
                while !ready, LanSocket.now() < end { if isCancelled { throw CancellationError() }; ready = s.wait(POLLOUT, 100) }
                guard ready else { throw LanSpeed.Failure("Устройство не отвечает. Проверьте адрес, включён ли на нём приём и не мешает ли брандмауэр") }
                var e: Int32 = 0, n = socklen_t(4); getsockopt(fd, SOL_SOCKET, SO_ERROR, &e, &n); errno = e
            }
            if errno == ECONNREFUSED { throw LanSpeed.Failure("На этом устройстве приём не включён. Откройте на нём «Скорость LAN» и включите приём") }
            if errno != 0 { throw LanSpeed.Failure("Нет связи с устройством: " + String(cString: strerror(errno))) }
        }
        return s
    }

    /// Запрос и ответ «OK система|имя».
    private func hello(_ s: LanSocket, _ op: String, _ ms: Int) throws -> (String, String) {
        guard s.writeAll(Data("SATLAN1 \(op) \(session) \(ms) \(name)\n".utf8), 3000), var r = s.line(5000) else {
            throw LanSpeed.Failure("Ответила не наша программа, или соединение оборвалось")
        }
        if r.hasPrefix("AUTH ") {
            if code.isEmpty { throw LanSpeed.Failure("Устройство защищено кодом. Введите код доступа, который показал агент при установке") }
            guard s.writeAll(Data((LanCode.sign(code, nonce: String(r.dropFirst(5)), op: op, session: session, ms: ms) + "\n").utf8), 3000), let next = s.line(5000) else {
                throw LanSpeed.Failure("Соединение прервалось при проверке кода")
            }
            r = next
        }
        if r == "DENIED" { throw LanSpeed.Failure("Неверный код доступа. Проверьте код, который показал агент при установке") }
        if r == "BUSY" { throw LanSpeed.Failure("Устройство занято другим замером, повторите чуть позже") }
        guard r.hasPrefix("OK ") else { throw LanSpeed.Failure("По этому адресу отвечает другая программа") }
        let p = r.dropFirst(3).split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map { LanSpeed.clean(String($0)) }
        return (p[0], p.count > 1 ? p[1] : "")
    }

    private func echo(_ s: LanSocket) -> Double? {
        var b: UInt8 = 1
        let t = LanSocket.now()
        return s.writeAll(Data([1]), 3000) && s.readAll(&b, 1, 3000) ? LanSocket.now() - t : nil
    }

    /// Отвечает ли устройство и подходит ли код, без замера.
    func probe(host: String, port: Int) throws -> (system: String, name: String) {
        try resolve(host, port)
        return try hello(try open(), "PING", 0)
    }

    private func resolve(_ host: String, _ port: Int) throws {
        var hints = addrinfo(), res: UnsafeMutablePointer<addrinfo>?
        hints.ai_family = AF_INET; hints.ai_socktype = SOCK_STREAM
        guard getaddrinfo(host, nil, &hints, &res) == 0, let ai = res else { throw LanSpeed.Failure("Не удалось найти адрес «\(host)»") }
        addr = ai.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
        addr.sin_port = in_port_t(port).bigEndian
        freeaddrinfo(res)
    }

    /// Весь замер; вызывать не из главного потока.
    func run(host: String, port: Int, ms: Int, update: @escaping (LanSpeed.Result) -> Void) throws -> LanSpeed.Result {
        try resolve(host, port)
        var r = LanSpeed.Result()
        let probe = try open()
        (r.system, r.name) = try hello(probe, "PING", 0)
        update(r)
        var idle: [Double] = []
        for _ in 0..<20 {
            if isCancelled { throw CancellationError() }
            guard let t = echo(probe) else { throw LanSpeed.Failure("Соединение прервалось") }
            idle.append(t); usleep(40_000)
        }
        r.ping = LanSpeed.median(idle)
        r.jitter = zip(idle, idle.dropFirst()).map { abs($0 - $1) }.reduce(0, +) / Double(idle.count - 1)

        // Задержка под нагрузкой — тем же соединением, пока идут оба замера.
        let load = Marks2(), finished = Counter(), probing = DispatchGroup()
        DispatchQueue.global().async(group: probing) { [self] in
            while finished.value == 0, !isCancelled { if let t = echo(probe) { load.add(t) } else { break }; usleep(200_000) }
        }
        defer { finished.add(1); probing.wait() }

        r.phase = .down; update(r)
        try download(ms, &r, update)
        r.phase = .up; r.live = nil; r.loaded = LanSpeed.median(load.all); update(r)
        try upload(ms, &r, update)
        r.phase = .done; r.live = nil; r.loaded = LanSpeed.median(load.all)
        return r
    }

    private final class Marks2: @unchecked Sendable {
        private let l = NSLock(); private var a: [Double] = []
        func add(_ v: Double) { l.lock(); a.append(v); l.unlock() }
        var all: [Double] { l.lock(); defer { l.unlock() }; return a }
    }

    private func check(_ running: Bool) throws {
        if isCancelled { throw CancellationError() }
        if let e = sync({ error }) { throw LanSpeed.Failure(e) }
        if !running { throw LanSpeed.Failure("Соединение прервалось во время замера") }
    }

    private func download(_ ms: Int, _ r: inout LanSpeed.Result, _ update: (LanSpeed.Result) -> Void) throws {
        let socks = try (0..<LanSpeed.streams).map { _ in try open() }
        let total = Counter(), done = Counter(), over = Counter(), g = DispatchGroup()
        for s in socks {
            Thread.start(in: g) { [self] in
                defer { done.add(1) }
                do { _ = try hello(s, "DOWN", ms) } catch { fail(error.localizedDescription); return }
                let b = UnsafeMutableRawPointer.allocate(byteCount: LanSpeed.chunk, alignment: 8); defer { b.deallocate() }
                while !isCancelled, over.value == 0 {
                    let n = s.read(b, LanSpeed.chunk, 200); if n < 0 { return }
                    total.add(n)
                }
            }
        }
        defer { over.add(1); g.wait() }
        let t0 = LanSocket.now(), before = r.bytes
        var last = (t: 0.0, b: 0.0), series: [(ms: Double, bytes: Double)] = [(0, 0)]
        while true {
            usleep(250_000)
            let t = LanSocket.now() - t0, b = total.value
            if t >= Double(ms) { break }
            try check(done.value < UInt64(LanSpeed.streams))
            let rate = (Double(b) - last.b) * 8 / (t - last.t) / 1000
            last = (t, Double(b))
            series.append((ms: last.t, bytes: last.b))
            r.live = rate; r.downSeries.append(rate); r.bytes = before + b
            r.down = Self.average([series])
            update(r)
        }
        guard r.down ?? 0 > 0 else { throw LanSpeed.Failure("Данные не дошли: проверьте связь между устройствами") }
    }

    private func upload(_ ms: Int, _ r: inout LanSpeed.Result, _ update: (LanSpeed.Result) -> Void) throws {
        let socks = try (0..<LanSpeed.streams).map { _ in try open() }
        let marks = socks.map { _ in Marks() }, done = Counter(), over = Counter(), g = DispatchGroup(), noise = LanSocket.noise()
        for (s, m) in zip(socks, marks) {
            Thread.start(in: g) { [self] in
                defer { done.add(1) }
                do { _ = try hello(s, "UP", ms) } catch { fail(error.localizedDescription); return }
                Thread.start(in: g) { [self] in
                    var b = [UInt8](repeating: 0, count: 16), have = 0
                    while !isCancelled, over.value == 0 {
                        let n = b.withUnsafeMutableBytes { s.read($0.baseAddress! + have, 16 - have, 200) }
                        if n < 0 { return }
                        have += n
                        guard have == 16 else { continue }
                        have = 0
                        let v = b.withUnsafeBytes { ($0.loadUnaligned(as: UInt64.self).bigEndian, $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self).bigEndian) }
                        m.add(v.0, v.1)
                    }
                }
                let t0 = LanSocket.now(); var off = 0
                noise.withUnsafeBytes { d in
                    while !isCancelled, over.value == 0, LanSocket.now() - t0 < Double(ms) {
                        let n = s.write(d.baseAddress! + off, d.count - off, 200); if n < 0 { return }
                        off = (off + n) % d.count
                    }
                }
                shutdown(s.fd, SHUT_WR)
            }
        }
        defer { over.add(1); g.wait() }
        let t0 = LanSocket.now(), before = r.bytes
        while true {
            usleep(250_000)
            let t = LanSocket.now() - t0
            if t >= Double(ms) + 250 { break }
            try check(done.value < UInt64(LanSpeed.streams) || t > Double(ms) * 0.95)
            let all = marks.map(\.all)
            guard all.allSatisfy({ $0.count > 1 }) else { continue }
            let rate = all.reduce(0) { let a = $1[$1.count - 2], b = $1[$1.count - 1]; return $0 + (b.ms > a.ms ? (b.bytes - a.bytes) * 8 / (b.ms - a.ms) / 1000 : 0) }
            r.live = rate; r.upSeries.append(rate); r.bytes = before + UInt64(all.reduce(0) { $0 + $1.last!.bytes })
            r.up = Self.average(all); update(r)
        }
        guard r.up ?? 0 > 0 else { throw LanSpeed.Failure("Данные не дошли: проверьте связь между устройствами") }
    }

    /// Средняя после разгона, по часам получателя. Разгон отсчитывается от первых данных: сразу после подключения они идут рывками.
    private static func average(_ all: [[(ms: Double, bytes: Double)]]) -> Double? {
        var sum = 0.0
        for m in all {
            guard let s = m.first(where: { $0.bytes > 0 }), let b = m.last, b.ms > s.ms else { return nil }
            // Пока разгон не кончился, показываем то, что есть.
            let w = m.first { $0.ms >= s.ms + LanSpeed.warmup } ?? s, a = b.ms - w.ms >= 500 ? w : s
            sum += (b.bytes - a.bytes) * 8 / (b.ms - a.ms) / 1000
        }
        return sum
    }

    /// Поиск устройств с включённым приёмом: широковещательный запрос во все подсети.
    static func discover(port: Int = LanSpeed.port) -> [LanSpeed.Peer] {
        let fd = socket(AF_INET, SOCK_DGRAM, 0); guard fd >= 0 else { return [] }
        let s = LanSocket(fd); var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, 4)
        let nets = NetInfo.interfaces().filter { $0.isUp && !$0.isLoopback }.flatMap(\.ipv4)
        let own = Set(nets.map(\.address))
        var targets: Set<UInt32> = [INADDR_BROADCAST]
        for n in nets where LanSpeed.allowed(n.address) {
            let a = inet_addr(n.address), m = inet_addr(n.netmask)
            if m != INADDR_NONE, m != 0 { targets.insert(a | ~m) }
        }
        var found: [String: LanSpeed.Peer] = [:], buf = [UInt8](repeating: 0, count: 512)
        let t0 = LanSocket.now(); var sent = 0
        while LanSocket.now() - t0 < 1800 {
            if sent < 3, LanSocket.now() - t0 >= Double(sent) * 400 {
                sent += 1
                for t in targets { var a = LanSocket.v4(t, port); _ = LanSocket.with(&a) { sendto(fd, "SATLAN1?", 8, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            }
            guard s.wait(POLLIN, 100) else { continue }
            var from = sockaddr_in(), n = socklen_t(MemoryLayout<sockaddr_in>.size)
            let got = LanSocket.with(&from) { recvfrom(fd, &buf, 512, 0, $0, &n) }
            guard got > 8 else { continue }
            let t = String(decoding: buf[0..<got], as: UTF8.self), ip = LanSocket.text(from)
            guard t.hasPrefix("SATLAN1!"), !own.contains(ip), LanSpeed.allowed(ip) else { continue }
            let p = t.dropFirst(8).split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard p.count == 3, let port = Int(p[0]), (1...65535).contains(port) else { continue }
            let peer = LanSpeed.Peer(ip: ip, port: port, system: LanSpeed.clean(p[1]), name: LanSpeed.clean(p[2]))
            found[peer.id] = peer
        }
        return found.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

private extension Thread {
    static func start(in g: DispatchGroup, _ f: @escaping () -> Void) {
        g.enter()
        Thread.detachNewThread { f(); g.leave() }
    }
}
