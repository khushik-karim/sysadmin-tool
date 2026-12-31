import SwiftUI

// MARK: - Логика IPv4

enum IPv4Calc {
    static func parse(_ s: String) -> UInt32? {
        var addr = in_addr()
        guard inet_pton(AF_INET, s, &addr) == 1 else { return nil }
        return UInt32(bigEndian: addr.s_addr)
    }

    static func str(_ v: UInt32) -> String {
        "\(v >> 24 & 0xFF).\(v >> 16 & 0xFF).\(v >> 8 & 0xFF).\(v & 0xFF)"
    }

    static func mask(_ prefix: Int) -> UInt32 {
        prefix == 0 ? 0 : UInt32.max << UInt32(32 - prefix)
    }

    static func prefix(fromMask m: String) -> Int? {
        guard let v = parse(m) else { return nil }
        let p = v.nonzeroBitCount
        return mask(p) == v ? p : nil
    }

    static func binary(_ v: UInt32) -> String {
        (0..<4).map { i in
            let octet = (v >> UInt32(24 - i * 8)) & 0xFF
            let b = String(octet, radix: 2)
            return String(repeating: "0", count: 8 - b.count) + b
        }.joined(separator: ".")
    }

    static func kind(_ v: UInt32) -> String {
        func inNet(_ net: String, _ p: Int) -> Bool {
            guard let n = parse(net) else { return false }
            return v & mask(p) == n
        }
        if inNet("10.0.0.0", 8) || inNet("172.16.0.0", 12) || inNet("192.168.0.0", 16) { return "Частный (RFC 1918)" }
        if inNet("127.0.0.0", 8) { return "Loopback" }
        if inNet("169.254.0.0", 16) { return "Link-local (APIPA)" }
        if inNet("100.64.0.0", 10) { return "CGNAT (RFC 6598)" }
        if inNet("224.0.0.0", 4) { return "Multicast" }
        if inNet("240.0.0.0", 4) { return "Зарезервирован" }
        if inNet("0.0.0.0", 8) { return "«Эта сеть»" }
        if inNet("192.0.2.0", 24) || inNet("198.51.100.0", 24) || inNet("203.0.113.0", 24) { return "Документация (TEST-NET)" }
        if inNet("198.18.0.0", 15) { return "Бенчмаркинг" }
        return "Публичный"
    }

    static func klass(_ v: UInt32) -> String {
        let first = v >> 24
        switch first {
        case 0...127: return "A"
        case 128...191: return "B"
        case 192...223: return "C"
        case 224...239: return "D (multicast)"
        default: return "E"
        }
    }
}

struct IPv4Result {
    let address: UInt32
    let prefix: Int

    var mask: UInt32 { IPv4Calc.mask(prefix) }
    var wildcard: UInt32 { ~mask }
    var network: UInt32 { address & mask }
    var broadcast: UInt32 { network | wildcard }
    var total: UInt64 { UInt64(1) << UInt64(32 - prefix) }
    var hosts: UInt64 {
        switch prefix {
        case 32: 1
        case 31: 2
        default: total - 2
        }
    }
    var firstHost: UInt32 { prefix >= 31 ? network : network + 1 }
    var lastHost: UInt32 { prefix >= 31 ? broadcast : broadcast - 1 }

    var reverseZone: String {
        let octets = [network >> 24 & 0xFF, network >> 16 & 0xFF, network >> 8 & 0xFF, network & 0xFF]
        let n = max(1, prefix / 8)
        return octets.prefix(n).reversed().map(String.init).joined(separator: ".") + ".in-addr.arpa"
    }
}

// MARK: - Логика IPv6

enum IPv6Calc {
    static func parse(_ s: String) -> [UInt8]? {
        var a = in6_addr()
        guard inet_pton(AF_INET6, s, &a) == 1 else { return nil }
        return withUnsafeBytes(of: &a) { Array($0) }
    }

    static func compressed(_ b: [UInt8]) -> String {
        var a = in6_addr()
        withUnsafeMutableBytes(of: &a) { $0.copyBytes(from: b) }
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        inet_ntop(AF_INET6, &a, &buf, socklen_t(buf.count))
        return buf.asString
    }

    static func expanded(_ b: [UInt8]) -> String {
        stride(from: 0, to: 16, by: 2).map { String(format: "%02x%02x", b[$0], b[$0 + 1]) }.joined(separator: ":")
    }

    static func apply(_ b: [UInt8], prefix: Int, fillOnes: Bool) -> [UInt8] {
        var r = b
        for i in 0..<16 {
            let bitsInByte = max(0, min(8, prefix - i * 8))
            let m: UInt8 = bitsInByte == 0 ? 0 : UInt8(truncatingIfNeeded: 0xFF << (8 - bitsInByte))
            r[i] = fillOnes ? (b[i] & m) | ~m : b[i] & m
        }
        return r
    }

    static func kind(_ b: [UInt8]) -> String {
        if b.allSatisfy({ $0 == 0 }) { return "Неуказанный (::)" }
        if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return "Loopback (::1)" }
        if b[0] == 0xFE && b[1] & 0xC0 == 0x80 { return "Link-local (fe80::/10)" }
        if b[0] & 0xFE == 0xFC { return "Unique local (fc00::/7)" }
        if b[0] == 0xFF { return "Multicast (ff00::/8)" }
        if b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0D && b[3] == 0xB8 { return "Документация (2001:db8::/32)" }
        if b[0] & 0xE0 == 0x20 { return "Global unicast (2000::/3)" }
        if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xFF && b[11] == 0xFF { return "IPv4-mapped" }
        return "Другой"
    }

    static func count(prefix: Int) -> String {
        let bits = 128 - prefix
        if bits < 64 { return "\(UInt64(1) << UInt64(bits))" }
        return "2^\(bits) ≈ \(String(format: "%.3e", pow(2.0, Double(bits))))"
    }
}

// MARK: - Модель

struct SubnetRow: Identifiable {
    let id: Int
    let network: String
    let range: String
    let broadcast: String
}

@MainActor
final class IPCalcModel: ObservableObject {
    @Published var input = "192.168.1.10/24"
    @Published var splitPrefix = 26

    enum Parsed {
        case v4(IPv4Result)
        case v6(addr: [UInt8], prefix: Int)
        case error(String)
        case empty
    }

    var parsed: Parsed {
        let s = input.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return .empty }
        let parts = s.split(whereSeparator: { $0 == "/" || $0 == " " }).map(String.init)
        let addr = parts[0]

        if addr.contains(":") {
            guard let b = IPv6Calc.parse(addr) else { return .error("Некорректный IPv6 адрес") }
            let p = parts.count > 1 ? Int(parts[1]) : 64
            guard let p, (0...128).contains(p) else { return .error("Префикс IPv6 должен быть 0–128") }
            return .v6(addr: b, prefix: p)
        }

        guard let a = IPv4Calc.parse(addr) else { return .error("Некорректный IPv4 адрес") }
        var prefix = 24
        if parts.count > 1 {
            if let p = Int(parts[1]), (0...32).contains(p) {
                prefix = p
            } else if let p = IPv4Calc.prefix(fromMask: parts[1]) {
                prefix = p
            } else {
                return .error("Некорректная маска или префикс")
            }
        } else {
            // По умолчанию — классовая маска
            let first = a >> 24
            prefix = first < 128 ? 8 : first < 192 ? 16 : 24
        }
        return .v4(IPv4Result(address: a, prefix: prefix))
    }

    func subnets(of r: IPv4Result) -> (rows: [SubnetRow], total: UInt64) {
        guard splitPrefix > r.prefix else { return ([], 0) }
        let count = UInt64(1) << UInt64(splitPrefix - r.prefix)
        let size = UInt64(1) << UInt64(32 - splitPrefix)
        let limit = min(count, 1024)
        var rows: [SubnetRow] = []
        rows.reserveCapacity(Int(limit))
        for i in 0..<limit {
            let net = UInt32(truncatingIfNeeded: UInt64(r.network) + i * size)
            let sub = IPv4Result(address: net, prefix: splitPrefix)
            rows.append(SubnetRow(
                id: Int(i),
                network: "\(IPv4Calc.str(net))/\(splitPrefix)",
                range: "\(IPv4Calc.str(sub.firstHost)) – \(IPv4Calc.str(sub.lastHost))",
                broadcast: IPv4Calc.str(sub.broadcast)))
        }
        return (rows, count)
    }
}

// MARK: - UI

struct IPCalcView: View {
    @ObservedObject var model: IPCalcModel

    var body: some View {
        ToolPage(tool: .ipcalc, subtitle: "Расчёт подсетей IPv4/IPv6: маска, диапазон, broadcast, разбиение", report: { model.report }) {
            Bar {
                TextField("IP/префикс или IP маска, напр. 10.0.0.5/22 или 2001:db8::1/48", text: $model.input)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(maxWidth: 520)
                Menu("Примеры") {
                    Button("192.168.1.10/24") { model.input = "192.168.1.10/24" }
                    Button("10.20.30.40 255.255.240.0") { model.input = "10.20.30.40 255.255.240.0" }
                    Button("172.16.5.4/30") { model.input = "172.16.5.4/30" }
                    Button("2001:db8:abcd:12::1/64") { model.input = "2001:db8:abcd:12::1/64" }
                }
                .fixedSize()
            }

            switch model.parsed {
            case .empty:
                Text("Введите адрес").foregroundStyle(.secondary)
            case .error(let e):
                Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            case .v4(let r):
                v4View(r)
            case .v6(let b, let p):
                v6View(b, p)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func v4View(_ r: IPv4Result) -> some View {
        Columns(alignment: .top, spacing: 12) {
            Card(title: "Подсеть") {
                KVRow(key: "Адрес", value: IPv4Calc.str(r.address), keyWidth: 125)
                KVRow(key: "Маска", value: "\(IPv4Calc.str(r.mask)) = /\(r.prefix)", keyWidth: 125)
                KVRow(key: "Wildcard", value: IPv4Calc.str(r.wildcard), keyWidth: 125)
                KVRow(key: "Сеть", value: "\(IPv4Calc.str(r.network))/\(r.prefix)", keyWidth: 125)
                KVRow(key: "Broadcast", value: r.prefix >= 31 ? "—" : IPv4Calc.str(r.broadcast), keyWidth: 125)
                KVRow(key: "Диапазон хостов", value: "\(IPv4Calc.str(r.firstHost)) – \(IPv4Calc.str(r.lastHost))", keyWidth: 125)
                KVRow(key: "Хостов", value: "\(r.hosts.formatted()) (всего адресов \(r.total.formatted()))", keyWidth: 125)
                KVRow(key: "Класс", value: IPv4Calc.klass(r.address), mono: false, keyWidth: 125)
                KVRow(key: "Тип", value: IPv4Calc.kind(r.address), mono: false, keyWidth: 125)
                KVRow(key: "Обратная зона", value: r.reverseZone, keyWidth: 125)
                KVRow(key: "HEX", value: String(format: "0x%08X", r.address), keyWidth: 125)
                KVRow(key: "Целое", value: "\(r.address)", keyWidth: 125)
            }
            .frame(minWidth: Platform.isPhone ? nil : 430, maxWidth: Platform.isPhone ? .infinity : 560)
            Card(title: "Двоичное представление") {
                BinaryRow(label: "Адрес", value: r.address, prefix: r.prefix)
                BinaryRow(label: "Маска", value: r.mask, prefix: r.prefix)
                BinaryRow(label: "Сеть", value: r.network, prefix: r.prefix)
                BinaryRow(label: "Broadcast", value: r.broadcast, prefix: r.prefix)
                Text("Синим — биты сети, серым — биты хоста")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }

        let split = model.subnets(of: r)
        Card {
            Bar {
                Text("Разбиение на подсети").font(.headline)
                Spacer()
                Stepper("Новый префикс: /\(model.splitPrefix)", value: $model.splitPrefix, in: 1...32)
                    .fixedSize()
            }
            if model.splitPrefix <= r.prefix {
                Text("Новый префикс должен быть больше /\(r.prefix)").foregroundStyle(.secondary)
            } else {
                Text("\(split.total.formatted()) подсетей по \(IPv4Result(address: 0, prefix: model.splitPrefix).hosts.formatted()) хостов" +
                     (split.total > 1024 ? " (показаны первые 1024)" : ""))
                    .foregroundStyle(.secondary)
                Table(split.rows) {
                    TableColumn("#") { row in Text("\(row.id + 1)") }.width(40)
                    TableColumn("Сеть") { row in Text(row.network).font(.system(.body, design: .monospaced)) }
                    TableColumn("Хосты") { row in Text(row.range).font(.system(.body, design: .monospaced)) }
                    TableColumn("Broadcast") { row in Text(row.broadcast).font(.system(.body, design: .monospaced)) }
                }
                .frame(minHeight: 160)
            }
        }
    }

    @ViewBuilder
    private func v6View(_ b: [UInt8], _ p: Int) -> some View {
        let net = IPv6Calc.apply(b, prefix: p, fillOnes: false)
        let last = IPv6Calc.apply(b, prefix: p, fillOnes: true)
        Card(title: "IPv6") {
            KVRow(key: "Адрес", value: IPv6Calc.compressed(b))
            KVRow(key: "Полная форма", value: IPv6Calc.expanded(b))
            KVRow(key: "Префикс", value: "/\(p)")
            KVRow(key: "Сеть", value: "\(IPv6Calc.compressed(net))/\(p)")
            KVRow(key: "Первый адрес", value: IPv6Calc.compressed(net))
            KVRow(key: "Последний адрес", value: IPv6Calc.compressed(last))
            KVRow(key: "Адресов", value: IPv6Calc.count(prefix: p))
            KVRow(key: "Подсетей /64", value: p <= 64 ? IPv6Calc.count(prefix: 128 - (64 - p)) : "—")
            KVRow(key: "Тип", value: IPv6Calc.kind(b), mono: false)
        }
        .frame(maxWidth: 700)
    }
}

private struct BinaryRow: View {
    let label: String
    let value: UInt32
    let prefix: Int

    var body: some View {
        HStack {
            Text(label).foregroundStyle(.secondary).frame(width: Platform.isPad ? 90 : 72, alignment: .leading)
            Text(attributed).font(.system(size: 12, design: .monospaced)).fixedSize().textSelection(.enabled)
        }
    }

    private var attributed: AttributedString {
        var result = AttributedString()
        var bitIndex = 0
        for ch in IPv4Calc.binary(value) {
            var piece = AttributedString(String(ch))
            if ch == "." {
                piece.foregroundColor = .secondary
            } else {
                piece.foregroundColor = bitIndex < prefix ? .blue : .gray
                bitIndex += 1
            }
            result += piece
        }
        return result
    }
}
