import SwiftUI
import AppKit
import CryptoKit

// MARK: - Логика (без UI)

enum Converters {
    // Base64

    static func base64Encode(_ s: String, urlSafe: Bool) -> String {
        var out = Data(s.utf8).base64EncodedString()
        if urlSafe {
            out = out.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .trimmingCharacters(in: CharacterSet(charactersIn: "="))
        }
        return out
    }

    /// Декодирует обычный и URL-safe Base64, с выравниванием «=» и без. nil — не Base64.
    static func base64Decode(_ s: String) -> Data? {
        var t = s.filter { !$0.isWhitespace }
            .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard !t.isEmpty else { return nil }
        let pad = t.count % 4
        if pad == 1 { return nil }
        if pad > 0 { t += String(repeating: "=", count: 4 - pad) }
        return Data(base64Encoded: t)
    }

    /// Текст, если данные — UTF-8, иначе hex-дамп.
    static func describe(_ d: Data) -> (text: String, isText: Bool) {
        if let s = String(data: d, encoding: .utf8), !s.contains("\u{0}") { return (s, true) }
        return (hex(d, separator: " "), false)
    }

    static func hex(_ d: Data, separator: String = "") -> String {
        d.map { String(format: "%02x", $0) }.joined(separator: separator)
    }

    // Хэши

    static let hashNames = ["MD5", "SHA-1", "SHA-256", "SHA-384", "SHA-512"]

    static func hashes(_ d: Data) -> [(String, String)] {
        [
            ("MD5", hex(Data(Insecure.MD5.hash(data: d)))),
            ("SHA-1", hex(Data(Insecure.SHA1.hash(data: d)))),
            ("SHA-256", hex(Data(SHA256.hash(data: d)))),
            ("SHA-384", hex(Data(SHA384.hash(data: d)))),
            ("SHA-512", hex(Data(SHA512.hash(data: d)))),
        ]
    }

    /// Хэши файла потоково, без загрузки целиком в память.
    static func hashes(file url: URL, progress: @Sendable (Double) -> Void) throws -> [(String, String)] {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.doubleValue ?? 0
        var md5 = Insecure.MD5(), sha1 = Insecure.SHA1(), s256 = SHA256(), s384 = SHA384(), s512 = SHA512()
        var done = 0.0
        while true {
            let chunk = try h.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            md5.update(data: chunk); sha1.update(data: chunk); s256.update(data: chunk)
            s384.update(data: chunk); s512.update(data: chunk)
            done += Double(chunk.count)
            if size > 0 { progress(done / size) }
        }
        return [
            ("MD5", hex(Data(md5.finalize()))), ("SHA-1", hex(Data(sha1.finalize()))),
            ("SHA-256", hex(Data(s256.finalize()))), ("SHA-384", hex(Data(s384.finalize()))),
            ("SHA-512", hex(Data(s512.finalize()))),
        ]
    }

    // JWT

    struct JWT {
        var header = ""
        var payload = ""
        var claims: [(String, String)] = []
        var status = ""
        var expired = false
    }

    static func decodeJWT(_ raw: String) -> JWT? {
        var token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.lowercased().hasPrefix("bearer ") { token = String(token.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 || parts.count == 5,
              let h = base64Decode(String(parts[0])), let p = base64Decode(String(parts[1])) else { return nil }
        var jwt = JWT(header: prettyJSON(h), payload: prettyJSON(p))
        if parts.count == 5 { jwt.status = "JWE: содержимое зашифровано, читается только заголовок"; jwt.payload = "" }
        guard let obj = try? JSONSerialization.jsonObject(with: p) as? [String: Any] else { return jwt }
        let now = Date()
        let names = ["iat": "Выдан (iat)", "nbf": "Действует с (nbf)", "exp": "Истекает (exp)"]
        for key in ["iat", "nbf", "exp"] {
            guard let v = (obj[key] as? NSNumber)?.doubleValue else { continue }
            let d = Date(timeIntervalSince1970: v)
            jwt.claims.append((names[key]!, "\(fullDate(d)) (\(relative(d, from: now)))"))
            if key == "exp" { jwt.expired = d < now }
        }
        for key in ["iss", "sub", "aud"] {
            if let v = obj[key] { jwt.claims.append((key, "\(v)")) }
        }
        if jwt.status.isEmpty {
            jwt.status = obj["exp"] == nil ? "Срок действия не указан" : (jwt.expired ? "Токен истёк" : "Токен действителен по времени")
        }
        return jwt
    }

    static func prettyJSON(_ d: Data) -> String {
        guard let o = try? JSONSerialization.jsonObject(with: d),
              let out = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return describe(d).text }
        return String(decoding: out, as: UTF8.self)
    }

    // Время

    static func fullDate(_ d: Date, utc: Bool = false) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMMM yyyy, HH:mm:ss"
        if utc { f.timeZone = TimeZone(identifier: "UTC") }
        return f.string(from: d) + (utc ? " UTC" : "")
    }

    static func relative(_ d: Date, from now: Date = Date()) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.unitsStyle = .full
        return f.localizedString(for: d, relativeTo: now)
    }

    /// Unix-время (секунды, миллисекунды, микросекунды) или дата в ISO 8601 / «гггг-мм-дд чч:мм:сс».
    static func parseTime(_ raw: String) -> (date: Date, note: String)? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if let n = Double(s) {
            switch abs(n) {
            case ..<1e11: return (Date(timeIntervalSince1970: n), "секунды")
            case ..<1e14: return (Date(timeIntervalSince1970: n / 1000), "миллисекунды")
            default: return (Date(timeIntervalSince1970: n / 1e6), "микросекунды")
            }
        }
        let iso = ISO8601DateFormatter()
        for opts: ISO8601DateFormatter.Options in [[.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime]] {
            iso.formatOptions = opts
            if let d = iso.date(from: s) { return (d, "ISO 8601") }
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for fmt in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd", "dd.MM.yyyy HH:mm:ss", "dd.MM.yyyy HH:mm", "dd.MM.yyyy"] {
            f.dateFormat = fmt
            if let d = f.date(from: s) { return (d, "местное время") }
        }
        return nil
    }

    // Пароли

    static let similar = Set("Il1O0o")
    static let symbols = "!@#$%^&*()-_=+[]{};:,.?/"

    static func alphabet(upper: Bool, lower: Bool, digits: Bool, symbols sym: Bool, noSimilar: Bool) -> [[Character]] {
        var sets: [[Character]] = []
        if upper { sets.append(Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")) }
        if lower { sets.append(Array("abcdefghijklmnopqrstuvwxyz")) }
        if digits { sets.append(Array("0123456789")) }
        if sym { sets.append(Array(symbols)) }
        if noSimilar { sets = sets.map { $0.filter { !similar.contains($0) } } }
        return sets.filter { !$0.isEmpty }
    }

    /// Криптостойкий генератор (SystemRandomNumberGenerator); хотя бы один символ из каждого набора.
    static func password(length: Int, sets: [[Character]]) -> String {
        guard !sets.isEmpty, length >= sets.count else { return "" }
        var rng = SystemRandomNumberGenerator()
        let all = sets.flatMap { $0 }
        var chars = sets.map { $0.randomElement(using: &rng)! }
        while chars.count < length { chars.append(all.randomElement(using: &rng)!) }
        chars.shuffle(using: &rng)
        return String(chars)
    }

    static func entropy(length: Int, sets: [[Character]]) -> Double {
        let n = sets.reduce(0) { $0 + $1.count }
        return n > 1 ? Double(length) * log2(Double(n)) : 0
    }

    static func strength(_ bits: Double) -> (String, Color) {
        switch bits {
        case ..<45: ("слабый", .red)
        case ..<70: ("средний", .orange)
        case ..<100: ("сильный", .green)
        default: ("очень сильный", .green)
        }
    }
}

// MARK: - Модель

@MainActor
final class ConvertersModel: ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case base64 = "Base64", hash = "Хэши", jwt = "JWT", time = "Время", password = "Пароли", uuid = "UUID"
        var id: String { rawValue }
    }

    @Published var mode: Mode = .base64

    @Published var b64Input = "Привет, SysAdmin!"
    @Published var b64Decode = false
    @Published var b64UrlSafe = false

    @Published var hashInput = "hello"
    @Published var fileName: String?
    @Published var fileHashes: [(String, String)] = []
    @Published var fileProgress: Double?
    @Published var compare = ""

    @Published var jwtInput = ""

    @Published var timeInput = ""

    @Published var pwLength = 20.0
    @Published var pwUpper = true
    @Published var pwLower = true
    @Published var pwDigits = true
    @Published var pwSymbols = true
    @Published var pwNoSimilar = false
    @Published var passwords: [String] = []

    @Published var uuidCount = 5
    @Published var uuidUpper = false
    @Published var uuids: [String] = []

    init() {
        timeInput = String(Int(Date().timeIntervalSince1970))
        // Пример токена (без подписи): только для демонстрации разбора.
        let h = Converters.base64Encode(#"{"alg":"HS256","typ":"JWT"}"#, urlSafe: true)
        let p = Converters.base64Encode(#"{"sub":"admin","name":"SysAdmin Tool","iat":1735689600,"exp":1893456000}"#, urlSafe: true)
        jwtInput = "\(h).\(p).signature"
        generatePasswords()
        generateUUIDs()
    }

    var b64Output: (text: String, error: Bool, note: String) {
        if b64Decode {
            guard let d = Converters.base64Decode(b64Input) else { return ("", true, "Это не Base64") }
            let r = Converters.describe(d)
            return (r.text, false, r.isText ? "\(d.count) байт, UTF-8" : "\(d.count) байт, двоичные данные (hex)")
        }
        let out = Converters.base64Encode(b64Input, urlSafe: b64UrlSafe)
        return (out, false, "\(Data(b64Input.utf8).count) байт → \(out.count) символов")
    }

    var textHashes: [(String, String)] { Converters.hashes(Data(hashInput.utf8)) }

    var pwSets: [[Character]] {
        Converters.alphabet(upper: pwUpper, lower: pwLower, digits: pwDigits, symbols: pwSymbols, noSimilar: pwNoSimilar)
    }

    func generatePasswords() {
        let sets = pwSets
        passwords = (0..<6).map { _ in Converters.password(length: Int(pwLength), sets: sets) }
    }

    func generateUUIDs() {
        uuids = (0..<max(1, min(uuidCount, 100))).map { _ in
            let s = UUID().uuidString
            return uuidUpper ? s : s.lowercased()
        }
    }

    func pickFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        hashFile(url)
    }

    func hashFile(_ url: URL) {
        fileName = url.lastPathComponent
        fileHashes = []
        fileProgress = 0
        Task.detached {
            let r = try? Converters.hashes(file: url) { p in
                Task { @MainActor in self.fileProgress = p }
            }
            await MainActor.run {
                self.fileHashes = r ?? []
                self.fileProgress = nil
                if r == nil { self.fileName = "\(url.lastPathComponent): не удалось прочитать файл" }
            }
        }
    }

    /// Совпадает ли введённое значение с одним из хэшей (сравнение без учёта регистра и пробелов).
    func matches(_ value: String) -> Bool {
        let c = compare.lowercased().filter { !$0.isWhitespace && $0 != ":" }
        return !c.isEmpty && c == value
    }
}

// MARK: - UI

struct ConvertersView: View {
    @ObservedObject var model: ConvertersModel

    var body: some View {
        ToolPage(tool: .converters, subtitle: "Base64, хэши, JWT, Unix-время, пароли и UUID — всё считается локально") {
            Picker("", selection: $model.mode) {
                ForEach(ConvertersModel.Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 520)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch model.mode {
                    case .base64: base64
                    case .hash: hash
                    case .jwt: jwt
                    case .time: time
                    case .password: password
                    case .uuid: uuid
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // Base64

    private var base64: some View {
        let out = model.b64Output
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("", selection: $model.b64Decode) {
                    Text("Кодировать").tag(false)
                    Text("Декодировать").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 260)
                if !model.b64Decode { Toggle("URL-safe (без + / =)", isOn: $model.b64UrlSafe) }
                Spacer()
                Button {
                    model.b64Input = out.text
                    model.b64Decode.toggle()
                } label: { Label("Поменять местами", systemImage: "arrow.up.arrow.down") }
                .disabled(out.error || out.text.isEmpty)
            }
            Card(title: model.b64Decode ? "Base64" : "Текст") { editor($model.b64Input) }
            Card(title: model.b64Decode ? "Результат" : "Base64") {
                HStack(alignment: .top) {
                    Text(out.error ? out.note : out.text)
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(out.error ? .red : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !out.error { CopyButton(text: out.text) }
                }
                if !out.error { Text(out.note).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    // Хэши

    private var hash: some View {
        VStack(alignment: .leading, spacing: 10) {
            Card(title: "Текст (UTF-8)") { editor($model.hashInput, height: 70) }
            Card(title: "Хэши текста") { hashTable(model.textHashes) }
            Card(title: "Файл") {
                HStack {
                    Button { model.pickFile() } label: { Label("Выбрать файл…", systemImage: "doc") }
                    if let n = model.fileName { Text(n).lineLimit(1).truncationMode(.middle) }
                    Spacer()
                }
                if let p = model.fileProgress { ProgressView(value: p) }
                if !model.fileHashes.isEmpty { hashTable(model.fileHashes) }
                Text("Можно перетащить файл в это окно.").font(.caption).foregroundStyle(.secondary)
            }
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                guard let p = providers.first else { return false }
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { Task { @MainActor in model.hashFile(url) } }
                }
                return true
            }
            HStack {
                Text("Сравнить с:")
                TextField("вставьте ожидаемый хэш с сайта загрузки", text: $model.compare)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
            }
            if !model.compare.isEmpty {
                let all = model.textHashes + model.fileHashes
                if let hit = all.first(where: { model.matches($0.1) }) {
                    Label("Совпадает с \(hit.0)", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                } else {
                    Label("Не совпадает ни с одним хэшем", systemImage: "xmark.seal.fill").foregroundStyle(.red)
                }
            }
        }
    }

    private func hashTable(_ rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(rows, id: \.0) { name, value in
                HStack(alignment: .firstTextBaseline) {
                    Text(name).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                    Text(value)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(model.matches(value) ? .green : .primary)
                        .textSelection(.enabled)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    CopyButton(text: value)
                }
            }
        }
    }

    // JWT

    private var jwt: some View {
        VStack(alignment: .leading, spacing: 10) {
            Card(title: "Токен") { editor($model.jwtInput, height: 80) }
            if model.jwtInput.trimmingCharacters(in: .whitespaces).isEmpty {
                EmptyView()
            } else if let t = Converters.decodeJWT(model.jwtInput) {
                Label(t.status, systemImage: t.expired ? "clock.badge.xmark" : "clock.badge.checkmark")
                    .foregroundStyle(t.expired ? .red : .secondary)
                if !t.claims.isEmpty {
                    Card(title: "Основное") {
                        ForEach(t.claims, id: \.0) { KVRow(key: $0.0, value: $0.1, mono: false, keyWidth: 150) }
                    }
                }
                HStack(alignment: .top, spacing: 10) {
                    Card(title: "Заголовок") { json(t.header) }
                    if !t.payload.isEmpty { Card(title: "Данные (payload)") { json(t.payload) } }
                }
                Text("Подпись не проверяется: для этого нужен ключ. Токен разбирается только на этом компьютере.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Label("Это не JWT: ожидаются три части через точку (header.payload.signature)", systemImage: "xmark.octagon")
                    .foregroundStyle(.red)
            }
        }
    }

    private func json(_ s: String) -> some View {
        Text(s)
            .font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topTrailing) { CopyButton(text: s) }
    }

    // Время

    private var time: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("1735689600, 1735689600000 или 2025-01-01 12:00:00", text: $model.timeInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(maxWidth: 420)
                Button("Сейчас") { model.timeInput = String(Int(Date().timeIntervalSince1970)) }
            }
            if let (d, note) = Converters.parseTime(model.timeInput) {
                Card(title: "Распознано как: \(note)") {
                    KVRow(key: "Местное время", value: Converters.fullDate(d), mono: false)
                    KVRow(key: "UTC", value: Converters.fullDate(d, utc: true), mono: false)
                    KVRow(key: "Относительно", value: Converters.relative(d), mono: false)
                    KVRow(key: "ISO 8601", value: ISO8601DateFormatter().string(from: d))
                    KVRow(key: "Unix, секунды", value: String(Int(d.timeIntervalSince1970.rounded(.down))))
                    KVRow(key: "Unix, миллисекунды", value: String(Int64((d.timeIntervalSince1970 * 1000).rounded(.down))))
                    KVRow(key: "RFC 2822", value: rfc2822(d))
                }
            } else if !model.timeInput.isEmpty {
                Label("Не удалось распознать: введите число или дату вида 2025-01-01 12:00:00", systemImage: "xmark.octagon")
                    .foregroundStyle(.red)
            }
        }
    }

    private func rfc2822(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return f.string(from: d)
    }

    // Пароли

    private var password: some View {
        let sets = model.pwSets
        let bits = Converters.entropy(length: Int(model.pwLength), sets: sets)
        let (word, color) = Converters.strength(bits)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Длина: \(Int(model.pwLength))").frame(width: 80, alignment: .leading)
                Slider(value: $model.pwLength, in: 8...64, step: 1).frame(maxWidth: 300)
                Button { model.generatePasswords() } label: { Label("Сгенерировать", systemImage: "arrow.clockwise") }
                    .buttonStyle(.borderedProminent)
            }
            HStack(spacing: 16) {
                Toggle("A–Z", isOn: $model.pwUpper)
                Toggle("a–z", isOn: $model.pwLower)
                Toggle("0–9", isOn: $model.pwDigits)
                Toggle("Символы", isOn: $model.pwSymbols)
                Toggle("Без похожих (I l 1 O 0)", isOn: $model.pwNoSimilar)
            }
            .toggleStyle(.checkbox)
            if sets.isEmpty {
                Text("Выберите хотя бы один набор символов").foregroundStyle(.red)
            } else {
                Text("Стойкость: \(Int(bits)) бит — \(word)").foregroundStyle(color)
                Card {
                    ForEach(Array(model.passwords.enumerated()), id: \.offset) { _, p in
                        HStack {
                            Text(p).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                            Spacer()
                            CopyButton(text: p)
                        }
                    }
                }
                Text("Пароли создаются криптостойким генератором системы и никуда не отправляются.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onChange(of: model.pwLength) { model.generatePasswords() }
        .onChange(of: [model.pwUpper, model.pwLower, model.pwDigits, model.pwSymbols, model.pwNoSimilar]) {
            model.generatePasswords()
        }
    }

    // UUID

    private var uuid: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Stepper("Количество: \(model.uuidCount)", value: $model.uuidCount, in: 1...100)
                Toggle("Заглавные", isOn: $model.uuidUpper).toggleStyle(.checkbox)
                Button { model.generateUUIDs() } label: { Label("Сгенерировать", systemImage: "arrow.clockwise") }
                    .buttonStyle(.borderedProminent)
                Spacer()
                CopyButton(text: model.uuids.joined(separator: "\n"))
            }
            Card {
                ForEach(model.uuids, id: \.self) { u in
                    Text(u).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                }
            }
            Text("UUID версии 4 (случайные).").font(.caption).foregroundStyle(.secondary)
        }
        .onChange(of: model.uuidCount) { model.generateUUIDs() }
        .onChange(of: model.uuidUpper) { model.generateUUIDs() }
    }

    private func editor(_ text: Binding<String>, height: CGFloat = 90) -> some View {
        TextEditor(text: text)
            .font(.system(.body, design: .monospaced))
            .frame(height: height)
            .scrollContentBackground(.hidden)
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
    }
}
