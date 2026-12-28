import CommonCrypto
import CryptoKit
import Foundation

// SNMPv3: пользователь, проверка подлинности и шифрование (USM, RFC 3414, 3826, 7860).

struct SnmpV3: Codable, Hashable, Sendable {
    enum Auth: String, Codable, CaseIterable, Identifiable {
        case sha1, sha256, sha384, sha512, md5, none
        var id: String { rawValue }
        var title: String { switch self { case .sha1: "SHA-1"; case .sha256: "SHA-256"; case .sha384: "SHA-384"; case .sha512: "SHA-512"; case .md5: "MD5"; case .none: "без проверки" } }
        /// Длина подписи в сообщении.
        var size: Int { switch self { case .none: 0; case .md5, .sha1: 12; case .sha256: 24; case .sha384: 32; case .sha512: 48 } }

        func hash(_ d: [UInt8]) -> [UInt8] {
            switch self {
            case .none: []
            case .md5: Array(Insecure.MD5.hash(data: d)); case .sha1: Array(Insecure.SHA1.hash(data: d))
            case .sha256: Array(SHA256.hash(data: d)); case .sha384: Array(SHA384.hash(data: d)); case .sha512: Array(SHA512.hash(data: d))
            }
        }

        func sign(_ d: [UInt8], _ key: [UInt8]) -> [UInt8] {
            func mac<H: HashFunction>(_: H.Type) -> [UInt8] { Array(Array(HMAC<H>.authenticationCode(for: d, using: SymmetricKey(data: key))).prefix(size)) }
            return switch self {
            case .none: []
            case .md5: mac(Insecure.MD5.self); case .sha1: mac(Insecure.SHA1.self)
            case .sha256: mac(SHA256.self); case .sha384: mac(SHA384.self); case .sha512: mac(SHA512.self)
            }
        }
    }

    enum Priv: String, Codable, CaseIterable, Identifiable {
        case aes128, aes256, des, none
        var id: String { rawValue }
        var title: String { switch self { case .aes128: "AES-128"; case .aes256: "AES-256"; case .des: "DES"; case .none: "без шифрования" } }
    }

    var user = "", auth = Auth.sha1, authPass = "", priv = Priv.aes128, privPass = ""

    /// Без проверки подлинности шифрования не бывает.
    var cipher: Priv { auth == .none ? .none : priv }

    /// Текст ошибки или nil.
    var problem: String? {
        if user.isEmpty { return "Введите имя пользователя SNMPv3" }
        if user.utf8.count > 32 { return "Имя пользователя SNMPv3 — не длиннее 32 байт" }
        if auth != .none, authPass.utf8.count < 8 { return "Пароль проверки SNMPv3 — не короче 8 символов" }
        if cipher != .none, privPass.utf8.count < 8 { return "Пароль шифрования SNMPv3 — не короче 8 символов" }
        return nil
    }
}

/// Защита сообщений одного узла: помнит его номер, часы и ключи.
final class SnmpUsm {
    enum Opened { case pdu(Ber.Reader), again, skip }

    let access: SnmpV3
    private(set) var engine: [UInt8] = []
    private var boots = 0, time = 0, at = Date()
    private var authKey: [UInt8] = [], privKey: [UInt8] = []
    private var salt = UInt64.random(in: 0...UInt64.max)
    /// Ключ AES-256 из короткого хеша производители удлиняют двумя способами: пробуем оба, пока устройство не ответит.
    private var cisco = true, settled = false, rejected = false

    init(_ a: SnmpV3) { access = a }

    var ambiguous: Bool { !settled && !engine.isEmpty && access.cipher == .aes256 && access.auth.hash([]).count < 32 }
    func flip() { cisco.toggle(); derive() }

    // MARK: Ключи

    static func key(_ pass: [UInt8], _ engine: [UInt8], _ a: SnmpV3.Auth) -> [UInt8] {
        guard !pass.isEmpty else { return [] }
        var d = [UInt8](); d.reserveCapacity(1_048_576 + pass.count)
        while d.count < 1_048_576 { d += pass }
        let ku = a.hash(Array(d.prefix(1_048_576)))
        return a.hash(ku + engine + ku)
    }

    private func derive() {
        guard access.auth != .none else { return }
        authKey = Self.key(Array(access.authPass.utf8), engine, access.auth)
        guard access.cipher != .none else { return }
        privKey = Self.key(Array(access.privPass.utf8), engine, access.auth)
        if access.cipher == .aes256, privKey.count < 32 { privKey += cisco ? Self.key(privKey, engine, access.auth) : access.auth.hash(privKey) }
    }

    // MARK: Сообщения

    private static func be(_ v: UInt64, _ n: Int) -> [UInt8] { (0..<n).map { UInt8(truncatingIfNeeded: v >> UInt64(8 * (n - 1 - $0))) } }

    /// Готовое сообщение. Пока номер узла неизвестен — запрос знакомства без имени и данных.
    func seal(_ pdu: [UInt8], id: Int) throws -> [UInt8] {
        let known = !engine.isEmpty, auth = known ? access.auth : .none, cipher = known ? access.cipher : .none
        let now = known ? time + Int(Date().timeIntervalSince(at)) : 0
        let body = known ? pdu : Ber.tlv(0xA0, Ber.int(id) + Ber.int(0) + Ber.int(0) + Ber.tlv(0x30, []))
        var data = Ber.tlv(0x30, Ber.tlv(4, engine) + Ber.tlv(4, []) + body), salted: [UInt8] = []
        if cipher != .none {
            salt &+= 1
            salted = cipher == .des ? Self.be(UInt64(boots), 4) + Self.be(salt, 4) : Self.be(salt, 8)
            if cipher == .des { data += [UInt8](repeating: 0, count: (8 - data.count % 8) % 8) }
            data = Ber.tlv(4, try crypt(data, salted, boots, now, encrypt: true))
        }
        let flags: UInt8 = 4 | (auth == .none ? 0 : 1) | (cipher == .none ? 0 : 2)
        let head = Ber.tlv(0x30, Ber.int(id) + Ber.int(65507) + Ber.tlv(4, [flags]) + Ber.int(3))
        let usm = Ber.tlv(0x30, Ber.tlv(4, engine) + Ber.int(known ? boots : 0) + Ber.int(now) + Ber.tlv(4, known ? Array(access.user.utf8) : [])
            + Ber.tlv(4, [UInt8](repeating: 0, count: auth.size)) + Ber.tlv(4, salted))
        var msg = Ber.tlv(0x30, Ber.int(3) + head + Ber.tlv(4, usm) + data)
        if auth != .none {
            // Подпись стоит перед солью и данными и считается по сообщению с нулями на её месте.
            let p = msg.count - data.count - Ber.tlv(4, salted).count - auth.size
            msg.replaceSubrange(p..<p + auth.size, with: auth.sign(msg, authKey))
        }
        return msg
    }

    /// Разбор ответа. Чужое, повреждённое и неподписанное пропускаем.
    func open(_ d: [UInt8], id: Int) throws -> Opened {
        var top = Ber.Reader(d), m = try top.expect(0x30)
        guard try m.expect(2).signed == 3 else { return .skip }
        var head = try m.expect(0x30)
        guard try head.expect(2).signed == Int64(id) else { return .skip }
        _ = try head.expect(2)
        let flags = UInt8(truncatingIfNeeded: try head.expect(4).unsigned)
        var outer = try m.expect(4), u = try outer.expect(0x30)
        let from = try u.expect(4).bytes, b = Int(try u.expect(2).signed), t = Int(try u.expect(2).signed)
        _ = try u.expect(4)
        let sign = try u.expect(4), salted = try u.expect(4).bytes
        var verified = false
        if flags & 1 != 0, access.auth != .none, !engine.isEmpty, from == engine {
            guard sign.end - sign.i == access.auth.size else { return .skip }
            var z = d; for k in sign.i..<sign.end { z[k] = 0 }
            guard access.auth.sign(z, authKey) == sign.bytes else { return .skip }
            verified = true
        }
        var scoped: Ber.Reader
        if flags & 2 != 0 {
            guard verified, access.cipher != .none else { return .skip }
            var plain = Ber.Reader(try crypt(try m.expect(4).bytes, salted, b, t, encrypt: false))
            scoped = try plain.expect(0x30)
        } else { scoped = try m.expect(0x30) }
        _ = try scoped.expect(4); _ = try scoped.expect(4)
        let (tag, pdu) = try scoped.next()
        if tag == 0xA8 { return try report(pdu, from, b, t) }
        // Защита ответа не слабее запрошенной.
        guard tag == 0xA2, access.auth == .none || verified, access.cipher == .none || flags & 2 != 0 else { return .skip }
        settled = true
        return .pdu(pdu)
    }

    /// Служебный ответ: узел сообщает свой номер и часы или объясняет отказ.
    private func report(_ pdu: Ber.Reader, _ from: [UInt8], _ b: Int, _ t: Int) throws -> Opened {
        var p = pdu
        _ = try p.expect(2); _ = try p.expect(2); _ = try p.expect(2)
        var list = try p.expect(0x30), bind = try list.expect(0x30)
        let oid = try bind.expect(6).oid(), usm: [UInt32] = [1, 3, 6, 1, 6, 3, 15, 1, 1]
        guard oid.starts(with: usm), oid.count > usm.count else { throw SnmpError.v3("Устройство отклонило запрос SNMPv3") }
        switch oid[usm.count] {
        case 2, 4:
            guard !from.isEmpty, b >= 0, t >= 0 else { return .skip }
            boots = b; time = t; at = Date()
            if from != engine { engine = from; derive() }
            return .again
        case 1: throw SnmpError.v3("Устройство не принимает такую защиту. Проверьте, какие проверка и шифрование заданы для этого пользователя")
        case 3: throw SnmpError.v3("На устройстве нет пользователя SNMPv3 «\(access.user)»")
        case 5: throw SnmpError.v3("Не подошёл пароль проверки SNMPv3 или выбран другой алгоритм")
        case 6:
            if ambiguous, !rejected { rejected = true; flip(); return .again }
            throw SnmpError.v3("Не подошёл пароль шифрования SNMPv3 или выбран другой алгоритм")
        default: throw SnmpError.v3("Устройство отклонило запрос SNMPv3")
        }
    }

    /// Молчание на первый же защищённый запрос почти всегда означает неверный пароль шифрования.
    var silence: SnmpError {
        if engine.isEmpty { return .v3("Устройство не ответило по SNMPv3. Проверьте, что версия 3 на нём включена, а опрос с этого адреса разрешён.") }
        if !settled, access.cipher != .none { return .v3("Устройство отвечает, но не принимает зашифрованный запрос: скорее всего, не подошёл пароль шифрования или выбран другой алгоритм") }
        return .v3("Устройство перестало отвечать по SNMPv3")
    }

    private func crypt(_ d: [UInt8], _ salted: [UInt8], _ b: Int, _ t: Int, encrypt: Bool) throws -> [UInt8] {
        let des = access.cipher == .des, n = access.cipher == .aes256 ? 32 : 16
        guard salted.count == 8, privKey.count >= n, !des || d.count % 8 == 0 else { throw SnmpError.badReply }
        let key = Array(privKey.prefix(des ? 8 : n))
        let iv = des ? zip(privKey[8..<16], salted).map { $0 ^ $1 } : Self.be(UInt64(UInt32(truncatingIfNeeded: b)), 4) + Self.be(UInt64(UInt32(truncatingIfNeeded: t)), 4) + salted
        var c: CCCryptorRef?
        guard CCCryptorCreateWithMode(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCMode(des ? kCCModeCBC : kCCModeCFB), CCAlgorithm(des ? kCCAlgorithmDES : kCCAlgorithmAES),
                                      CCPadding(ccNoPadding), iv, key, key.count, nil, 0, 0, 0, &c) == kCCSuccess, let c else { throw SnmpError.badReply }
        defer { CCCryptorRelease(c) }
        var out = [UInt8](repeating: 0, count: d.count + 16), moved = 0
        guard CCCryptorUpdate(c, d, d.count, &out, out.count, &moved) == kCCSuccess else { throw SnmpError.badReply }
        return Array(out.prefix(moved))
    }
}
