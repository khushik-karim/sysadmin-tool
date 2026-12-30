#if os(macOS)
import Foundation

/// Копии настроек сетевого оборудования: забирает их по SSH, хранит версии и сообщает об изменениях.
@MainActor
final class ConfigWatch: ObservableObject {
    static let shared = ConfigWatch()
    /// Раз в сколько часов снимать; 0 — только вручную.
    static let schedules = [0, 6, 24, 168]
    static let maxVersions = 100

    enum Kind: String, Codable, CaseIterable, Identifiable {
        case mikrotik, cisco, huawei, juniper, fortigate, edgeos, openwrt, custom
        var id: String { rawValue }
        var title: String {
            switch self {
            case .mikrotik: "MikroTik"; case .cisco: "Cisco IOS"; case .huawei: "Huawei"; case .juniper: "Juniper"
            case .fortigate: "FortiGate"; case .edgeos: "EdgeOS / VyOS"; case .openwrt: "OpenWrt"; case .custom: "Своя команда"
            }
        }
        var command: String {
            switch self {
            case .mikrotik: "/export"; case .cisco: "show running-config"; case .huawei: "display current-configuration"
            case .juniper: "show configuration | display set | no-more"; case .fortigate: "show"
            case .edgeos: "/opt/vyatta/bin/vyatta-op-cmd-wrapper show configuration commands"; case .openwrt: "uci export"; case .custom: ""
            }
        }
    }

    struct Device: Codable, Identifiable, Equatable {
        var id = UUID()
        var name = "", host = "", port = 22, user = "admin", kind = Kind.mikrotik, command = ""
        /// Файл закрытого ключа SSH; пусто — вход по паролю.
        var keyFile = ""
        var checked: Date?
        var error: String?
        var failures = 0
        var title: String { name.isEmpty ? host : name }
        var run: String { kind == .custom ? command : kind.command }
    }

    struct Version: Identifiable, Hashable { var file: URL; var date: Date; var id: URL { file } }

    @Published private(set) var devices: [Device] = Store.load("configs.list", as: [Device].self) ?? []
    @Published private(set) var versions: [UUID: [Version]] = [:]
    @Published private(set) var busy: Set<UUID> = []
    @Published private(set) var every: Int

    private init() {
        let e = UserDefaults.standard.integer(forKey: "configs.every")
        every = Self.schedules.contains(e) ? e : 0
        for d in devices { versions[d.id] = scan(d.id) }
    }

    static func title(_ h: Int) -> String { h == 0 ? "только вручную" : h == 6 ? "каждые 6 часов" : h == 24 ? "раз в сутки" : "раз в неделю" }
    func change(_ h: Int) { every = h; UserDefaults.standard.set(h, forKey: "configs.every") }

    // MARK: Файлы

    /// Настройки и пароли доступны только этому пользователю: папка 0700, файлы 0600.
    private static let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "local.sysadmintool.app").appendingPathComponent("configs")
    private func dir(_ id: UUID) -> URL { Self.root.appendingPathComponent(id.uuidString) }

    private static func write(_ s: String, _ u: URL, mode: Int = 0o600) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Права задаём пустому файлу, а потом пишем: секрет ни на миг не виден другим.
        fm.createFile(atPath: u.path, contents: nil, attributes: [.posixPermissions: mode])
        let h = try FileHandle(forWritingTo: u)
        try h.write(contentsOf: Data(s.utf8)); try h.close()
    }

    nonisolated private static func stamp() -> DateFormatter {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyyMMdd-HHmmss"; return f
    }

    private func scan(_ id: UUID) -> [Version] {
        let f = Self.stamp()
        return ((try? FileManager.default.contentsOfDirectory(at: dir(id), includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "txt" }
            .compactMap { u in f.date(from: u.deletingPathExtension().lastPathComponent).map { Version(file: u, date: $0) } }.sorted { $0.date > $1.date }
    }

    func text(_ v: Version) -> String { (try? String(contentsOf: v.file, encoding: .utf8)) ?? "" }
    func password(_ id: UUID) -> String { (try? String(contentsOf: dir(id).appendingPathComponent("password"), encoding: .utf8)) ?? "" }

    /// Предыдущая версия того же устройства.
    func previous(_ v: Version, of id: UUID) -> Version? {
        guard let l = versions[id], let i = l.firstIndex(of: v), i + 1 < l.count else { return nil }
        return l[i + 1]
    }

    // MARK: Список

    private func store() { Store.save("configs.list", devices) }

    /// Текст ошибки или nil.
    func save(_ device: Device, password: String) -> String? {
        var d = device
        guard let h = Validator.host(d.host), !h.isEmpty else { return "Укажите адрес устройства" }
        d.host = h
        d.name = String(d.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        d.user = d.user.trimmingCharacters(in: .whitespacesAndNewlines)
        d.command = d.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...65535).contains(d.port) else { return "Порт — число от 1 до 65535" }
        guard !d.user.isEmpty, !d.user.hasPrefix("-"), !d.user.contains(where: \.isWhitespace) else { return "Укажите имя пользователя" }
        if d.kind == .custom, d.command.isEmpty || d.command.contains("\n") { return "Введите команду, которая выводит настройки" }
        if d.keyFile.isEmpty, password.isEmpty { return "Введите пароль или выберите файл ключа" }
        if password.contains(where: \.isNewline) { return "В пароле не должно быть перевода строки" }
        if !d.keyFile.isEmpty, !FileManager.default.isReadableFile(atPath: d.keyFile) { return "Файл ключа не найден" }
        if devices.contains(where: { $0.id != d.id && $0.host == d.host && $0.port == d.port }) { return "Это устройство уже есть в списке" }
        do { try Self.write(password, dir(d.id).appendingPathComponent("password")) } catch { return "Не удалось сохранить: \(error.localizedDescription)" }
        if let i = devices.firstIndex(where: { $0.id == d.id }) {
            if devices[i].host != d.host || devices[i].port != d.port { forgetHost(d.id) }
            d.error = nil; d.failures = 0; devices[i] = d
        } else { devices.append(d); versions[d.id] = [] }
        store()
        return nil
    }

    /// Вместе с устройством удаляются пароль и все его копии.
    func remove(_ d: Device) {
        devices.removeAll { $0.id == d.id }; versions[d.id] = nil
        try? FileManager.default.removeItem(at: dir(d.id))
        store()
    }

    /// Ключ устройства сменился законно (сброс, замена): при следующем входе запомним новый.
    func forgetHost(_ id: UUID) { try? FileManager.default.removeItem(at: dir(id).appendingPathComponent("known_hosts")) }

    // MARK: Снятие

    nonisolated static let changedKey = "ключ устройства изменился"

    func check(_ d: Device) async {
        guard !busy.contains(d.id) else { return }
        busy.insert(d.id)
        defer { busy.remove(d.id) }
        let r = await fetch(d)
        // Пока шёл опрос, устройство могли удалить.
        guard let i = devices.firstIndex(where: { $0.id == d.id }) else { return }
        devices[i].checked = Date()
        var problem = r.error
        if problem == nil { do { try keep(r.text, devices[i]) } catch { problem = "не удалось записать файл: \(error.localizedDescription)" } }
        devices[i].error = problem
        devices[i].failures = problem == nil ? 0 : devices[i].failures + 1
        // О первой неудаче не сообщаем: устройство могло перезагружаться.
        if let p = problem, devices[i].failures == 2 { tell("🟠 Не удаётся снять настройки: \(d.title)", p.prefix(1).uppercased() + p.dropFirst()) }
        store()
    }

    private func keep(_ text: String, _ d: Device) throws {
        let new = ConfigText.lines(text), old = versions[d.id]?.first.map { ConfigText.lines(self.text($0)) }
        guard new != old else { return }
        try Self.write(text, dir(d.id).appendingPathComponent(Self.stamp().string(from: Date()) + ".txt"))
        var l = scan(d.id)
        while l.count > Self.maxVersions { try? FileManager.default.removeItem(at: l.removeLast().file) }
        versions[d.id] = l
        if let old {
            let c = ConfigText.counts(ConfigText.diff(old, new))
            tell("🟣 Изменились настройки: \(d.title)", "Добавлено строк: \(c.add), убрано: \(c.del). Что именно — в «Копиях конфигураций».")
        }
    }

    /// Сами настройки в уведомления не попадают: в них бывают пароли.
    private func tell(_ title: String, _ body: String) {
        Notifier.send(String(title.dropFirst(2)), body)
        Telegram.shared.note("\(title)\n\(body)")
    }

    private func fetch(_ d: Device) async -> (text: String, error: String?) {
        let folder = dir(d.id), ask = Self.root.appendingPathComponent("askpass.sh")
        // Пароль ssh получает через окружение: в списке процессов и в файле сценария его нет.
        do { try Self.write("#!/bin/sh\nprintf '%s\\n' \"$SAT_SSH_PASS\"\n", ask, mode: 0o700) } catch { return ("", error.localizedDescription) }
        var o = ["ConnectTimeout=10", "StrictHostKeyChecking=accept-new", "UserKnownHostsFile=\"\(folder.path)/known_hosts\"", "GlobalKnownHostsFile=/dev/null",
                 "NumberOfPasswordPrompts=1", "ServerAliveInterval=10", "ServerAliveCountMax=3", "LogLevel=ERROR", "UpdateHostKeys=no",
                 // Старое оборудование новых алгоритмов не знает; новые остаются первыми.
                 "HostKeyAlgorithms=+ssh-rsa", "PubkeyAcceptedAlgorithms=+ssh-rsa", "KexAlgorithms=+diffie-hellman-group14-sha1,diffie-hellman-group-exchange-sha1,diffie-hellman-group1-sha1",
                 "Ciphers=+aes128-cbc,aes256-cbc,3des-cbc", "MACs=+hmac-sha1"]
        if d.keyFile.isEmpty { o += ["PubkeyAuthentication=no", "PreferredAuthentications=password,keyboard-interactive"] }
        else { o += ["IdentitiesOnly=yes", "IdentityFile=\"\(d.keyFile)\"", "PreferredAuthentications=publickey"] }
        let args = ["-F", "/dev/null", "-T", "-a", "-x"] + o.flatMap { ["-o", $0] } + ["-p", "\(d.port)", "-l", d.user, "--", d.host, d.run]
        var env = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "LC_ALL": "C"]
        env["SSH_ASKPASS"] = ask.path; env["SSH_ASKPASS_REQUIRE"] = "force"; env["DISPLAY"] = ":0"; env["SAT_SSH_PASS"] = password(d.id)
        let r = await Self.ssh(args, env)
        let text = ConfigText.clean(r.out)
        // Код 255 без сообщения — устройство просто не прислало код завершения.
        if text.isEmpty || r.status == 255 && !r.err.isEmpty && !ConfigText.finished(text) { return ("", Self.explain(r.err, status: r.status, timeout: r.timeout)) }
        return (text, ConfigText.problem(text, custom: d.kind == .custom))
    }

    nonisolated private static func ssh(_ args: [String], _ env: [String: String]) async -> (out: String, err: String, status: Int32, timeout: Bool) {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                let p = Process(), out = Pipe(), err = Pipe(), group = DispatchGroup()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh"); p.arguments = args; p.environment = env
                p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = err
                do { try p.run() } catch { cont.resume(returning: ("", error.localizedDescription, -1, false)); return }
                let late = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 120, execute: late)
                var e = Data()
                group.enter(); DispatchQueue.global().async { e = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
                var o = Data()
                while case let c = out.fileHandleForReading.availableData, !c.isEmpty { o.append(c); if o.count > 20_000_000 { p.terminate(); break } }
                p.waitUntilExit(); group.wait(); late.cancel()
                let killed = p.terminationReason == .uncaughtSignal
                cont.resume(returning: (killed ? "" : String(decoding: o, as: UTF8.self), String(decoding: e, as: UTF8.self), p.terminationStatus, killed))
            }
        }
    }

    nonisolated static func explain(_ err: String, status: Int32, timeout: Bool) -> String {
        if timeout { return "устройство отвечало слишком долго или прислало слишком много" }
        let l = err.lowercased()
        if l.contains("identification has changed") || l.contains("host key verification failed") { return changedKey }
        if l.contains("permission denied") || l.contains("too many authentication") { return "не подошли имя, пароль или ключ" }
        if l.contains("connection refused") { return "порт SSH закрыт" }
        if l.contains("timed out") || l.contains("no route") || l.contains("host is down") || l.contains("unreachable") { return "нет ответа" }
        if l.contains("could not resolve") || l.contains("not known") { return "имя не найдено в DNS" }
        if l.contains("no matching") { return "у устройства слишком старый SSH: нет общих алгоритмов" }
        if l.contains("passphrase") || l.contains("invalid format") || l.contains("error in libcrypto") { return "файл ключа не читается: проверьте его и пароль к нему" }
        if l.contains("closed by") || l.contains("reset by") || l.contains("broken pipe") { return "соединение оборвалось" }
        let last = err.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        return last.isEmpty ? "устройство ничего не ответило" : String(last.prefix(160))
    }

    // MARK: Расписание

    private func due(_ d: Device) -> Bool {
        guard every > 0 else { return false }
        guard let c = d.checked else { return true }
        // После неудачи повторяем через час, но не чаще расписания.
        return Date().timeIntervalSince(c) >= Double(d.failures > 0 ? 1 : every) * 3600
    }

    func loop() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(30))
            // В тихие часы не снимаем: уведомление всё равно пришлось бы откладывать.
            let list = QuietHours.active ? [] : devices.filter(due)
            guard !list.isEmpty, await NetInfo.defaultRoute().gateway != nil else { continue }
            for d in list { if let now = devices.first(where: { $0.id == d.id }) { await check(now) } }
        }
    }

    func checkAll() async { for d in devices { if let now = devices.first(where: { $0.id == d.id }) { await check(now) } } }

    /// Для сводки: у кого менялись настройки и с кого их не снять.
    func digest(since: Date) -> [String] {
        devices.compactMap { d in
            let l = versions[d.id] ?? [], n = l.dropLast().filter { $0.date >= since }.count
            let s = [n > 0 ? "изменений: \(n)" : nil, d.failures > 1 ? "не снимаются: \(d.error ?? "")" : nil].compactMap { $0 }
            return s.isEmpty ? nil : "\(d.title): " + s.joined(separator: ", ")
        }
    }
}
#endif
