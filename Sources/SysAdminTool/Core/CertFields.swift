import Foundation

/// Издатель и сроки из сертификата X.509 (DER). На iPhone системной функции для этого нет.
enum CertFields {
    private struct Node { var tag: UInt8, body: ArraySlice<UInt8> }

    private static func next(_ d: inout ArraySlice<UInt8>) -> Node? {
        guard d.count >= 2 else { return nil }
        let tag = d.removeFirst(); var n = Int(d.removeFirst())
        if n & 0x80 != 0 {
            let k = n & 0x7F; guard k > 0, k <= 4, d.count >= k else { return nil }
            n = 0; for _ in 0..<k { n = n << 8 | Int(d.removeFirst()) }
        }
        guard n <= d.count else { return nil }
        let b = d.prefix(n); d = d.dropFirst(n); return Node(tag: tag, body: b)
    }

    private static func date(_ n: Node) -> Date? {
        var s = String(decoding: n.body, as: UTF8.self)
        if n.tag == 0x17 { guard let y = Int(s.prefix(2)) else { return nil }; s = (y < 50 ? "20" : "19") + s }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyyMMddHHmmss'Z'"
        return f.date(from: s)
    }

    private static func text(_ n: Node) -> String {
        n.tag == 0x1E ? String(data: Data(n.body), encoding: .utf16BigEndian) ?? "" : String(data: Data(n.body), encoding: .utf8) ?? String(data: Data(n.body), encoding: .isoLatin1) ?? ""
    }

    static func parse(_ der: Data) -> (notBefore: Date?, notAfter: Date?, commonName: String?, organization: String?)? {
        var all = Array(der)[...]
        guard var cert = next(&all)?.body, var tbs = next(&cert)?.body, var n = next(&tbs) else { return nil }
        if n.tag == 0xA0 { guard let s = next(&tbs) else { return nil }; n = s }   // версия, затем серийный номер
        guard next(&tbs) != nil, var issuer = next(&tbs)?.body, var valid = next(&tbs)?.body else { return nil }
        var cn: String?, org: String?
        while var set = next(&issuer)?.body {
            while var pair = next(&set)?.body {
                guard let oid = next(&pair), let v = next(&pair) else { break }
                if Array(oid.body) == [0x55, 4, 3] { cn = text(v) } else if Array(oid.body) == [0x55, 4, 10] { org = text(v) }
            }
        }
        return (next(&valid).flatMap(date), next(&valid).flatMap(date), cn, org)
    }
}
