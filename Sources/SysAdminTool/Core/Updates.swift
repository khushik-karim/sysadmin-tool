import AppKit

/// Проверка новой версии на GitHub. Программа только сообщает о ней: скачивает и ставит пользователь.
@MainActor
final class Updates: ObservableObject {
    static let shared = Updates()
    private static let api = URL(string: "https://api.github.com/repos/khushik-karim/sysadmin-tool/releases/latest")!

    @Published var auto: Bool { didSet { UserDefaults.standard.set(!auto, forKey: "updates.off") } }
    @Published private(set) var latest: String?
    @Published private(set) var status = ""
    @Published private(set) var checking = false

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    private init() {
        auto = !UserDefaults.standard.bool(forKey: "updates.off")
        latest = UserDefaults.standard.string(forKey: "updates.latest")
    }

    /// Номер новой версии, если она новее этой.
    var available: String? { latest.flatMap { Self.newer($0, than: Self.version) ? $0 : nil } }

    /// Номер из метки выпуска «v1.14». Он попадает в адрес страницы, поэтому допускаются только цифры и точки.
    nonisolated static func number(_ tag: String) -> String? {
        tag.range(of: "^v?[0-9]{1,5}(\\.[0-9]{1,5}){1,3}$", options: .regularExpression) == nil ? nil : tag.replacingOccurrences(of: "v", with: "")
    }

    nonisolated static func newer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    func open() {
        guard let v = available, let u = URL(string: "https://github.com/khushik-karim/sysadmin-tool/releases/tag/v\(v)") else { return }
        NSWorkspace.shared.open(u)
    }

    func check() async {
        guard !checking else { return }
        checking = true; status = "Проверяю…"
        defer { checking = false }
        var req = URLRequest(url: Self.api, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("SysAdminTool", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (d, r) = try? await URLSession(configuration: .ephemeral).data(for: req), (r as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let v = (j["tag_name"] as? String).flatMap(Self.number) else {
            status = "Не удалось проверить: GitHub не ответил"; return
        }
        latest = v
        UserDefaults.standard.set(v, forKey: "updates.latest")
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "updates.last")
        status = available == nil ? "Установлена последняя версия" : "Доступна версия \(v)"
    }

    /// Раз в сутки, пока программа работает.
    func loop() async {
        while !Task.isCancelled {
            if auto, Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey: "updates.last") > 86400 { await check(); status = "" }
            try? await Task.sleep(for: .seconds(3600))
        }
    }
}
