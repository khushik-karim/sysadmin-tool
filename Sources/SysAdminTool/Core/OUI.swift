import Foundation

/// Производитель сетевого устройства по первым трём байтам MAC-адреса (реестр IEEE MA-L).
/// База лежит в Contents/Resources/oui.deflate: raw DEFLATE текста «AABBCC<TAB>Название».
/// Собирается скриптом scripts/make-oui.py.
enum OUI {
    private static let table: [UInt32: String] = load()

    private static func load() -> [UInt32: String] {
        guard let url = Bundle.main.url(forResource: "oui", withExtension: "deflate"),
              let packed = try? Data(contentsOf: url),
              let data = try? (packed as NSData).decompressed(using: .zlib) as Data else { return [:] }
        var t: [UInt32: String] = [:]
        t.reserveCapacity(42_000)
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            guard let tab = line.firstIndex(of: "\t"), let key = UInt32(line[..<tab], radix: 16) else { continue }
            t[key] = String(line[line.index(after: tab)...])
        }
        return t
    }

    private static func bytes(_ mac: String) -> [UInt8]? {
        let parts = mac.split(whereSeparator: { $0 == ":" || $0 == "-" })
        guard parts.count == 6 else { return nil }
        let b = parts.compactMap { UInt8($0, radix: 16) }
        return b.count == 6 ? b : nil
    }

    static func vendor(_ mac: String) -> String? {
        guard let b = bytes(mac) else { return nil }
        return table[UInt32(b[0]) << 16 | UInt32(b[1]) << 8 | UInt32(b[2])]
    }

    /// Локально администрируемый адрес (бит U/L): так выглядят «частные» случайные MAC
    /// телефонов и ноутбуков, а также виртуальные интерфейсы.
    static func isLocallyAdministered(_ mac: String) -> Bool {
        guard let b = bytes(mac) else { return false }
        return b[0] & 0x02 != 0
    }

    /// Текст для интерфейса: производитель, «случайный MAC» или пустая строка.
    static func describe(_ mac: String) -> String {
        if let v = vendor(mac) { return v }
        if isLocallyAdministered(mac) { return "Случайный (частный) MAC" }
        return ""
    }
}
