import Foundation

// Агент SysAdmin Tool для macOS: без окна, запускается вместе с системой и отвечает на замеры «Скорость LAN».
// Обмен и проверка кода — общие с программой (Core/LanSpeed.swift). Собирается agent/build.sh.

enum RTone { case plain, good, warn, bad, accent, muted }

let label = "local.sysadmintool.agent"
let folder = "/Library/Application Support/SysAdminAgent"
let binary = folder + "/sysadmin-agent", codeFile = folder + "/code"
let plist = "/Library/LaunchDaemons/\(label).plist", logFile = "/Library/Logs/SysAdminAgent.log"

func fail(_ t: String) -> Never { FileHandle.standardError.write(Data((t + "\n").utf8)); exit(1) }

func needRoot(_ command: String) { if geteuid() != 0 { fail("Нужны права администратора: sudo ./sysadmin-agent \(command)") } }

@discardableResult
func run(_ exe: String, _ args: [String]) -> (code: Int32, out: String) {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: exe); p.arguments = args; p.standardOutput = pipe; p.standardError = pipe
    do { try p.run() } catch { return (-1, error.localizedDescription) }
    let d = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: d, as: UTF8.self))
}

/// Файл сразу создаётся с нужными правами: код не бывает виден другим даже на мгновение.
func write(_ d: Data, _ path: String, _ mode: mode_t) throws {
    let tmp = path + ".new"
    unlink(tmp)
    let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard fd >= 0 else { throw LanSpeed.Failure("Не удалось записать \(path): \(String(cString: strerror(errno)))") }
    let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try h.write(contentsOf: d)
    fchmod(fd, mode)
    guard rename(tmp, path) == 0 else { throw LanSpeed.Failure("Не удалось записать \(path): \(String(cString: strerror(errno)))") }
}

func savedCode() -> String? {
    guard let s = try? String(contentsOfFile: codeFile, encoding: .utf8) else { return nil }
    let c = LanCode.clean(s)
    return c.count >= LanCode.minimum ? c : nil
}

func checked(_ s: String) -> String {
    let c = LanCode.clean(s)
    guard c.count >= LanCode.minimum, s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == " ") }) else {
        fail("Код: не короче \(LanCode.minimum) знаков, только латинские буквы и цифры")
    }
    return c
}

func option(_ name: String) -> String? {
    let a = CommandLine.arguments
    guard let i = a.firstIndex(of: name) else { return nil }
    guard i + 1 < a.count else { fail("После \(name) нужно значение") }
    return a[i + 1]
}

func log(_ t: String) {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    print("\(f.string(from: Date()))  \(t)"); fflush(stdout)
}

/// Приём замеров, пока процесс не остановят. Если порт занят открытой программой, ждёт, когда он освободится.
func serve(code: String, port: Int, ready: () -> Void = {}) -> Never {
    let s = LanSpeedServer(code: code, agent: true)
    ready()
    var waiting = false
    while true {
        do { try s.start(port: port, idle: 2000); break } catch {
            if !waiting { log(error.localizedDescription + ". Жду, когда порт освободится"); waiting = true }
            sleep(10)
        }
    }
    log("Агент запущен, порт \(port)")
    var tests = 0, denied = 0, reported = Date.distantPast
    while true {
        sleep(1)
        let st = s.snapshot()
        if st.tests > tests { tests = st.tests; log("Подключение: \(st.ip)" + (st.peer.isEmpty ? "" : " «\(st.peer)»")) }
        // Не чаще раза в минуту, чтобы чужие попытки не раздували журнал.
        if st.denied > denied, Date().timeIntervalSince(reported) > 60 {
            log("Неверный код: \(st.deniedIp), попыток: \(st.denied - denied)"); denied = st.denied; reported = Date()
        }
    }
}

/// Запуск из launchd: код и журнал открываются с правами root, дальше процесс работает как nobody.
func daemon() -> Never {
    guard geteuid() == 0, let code = savedCode() else { fail("Код доступа не найден, установите агента заново") }
    if let n = try? FileManager.default.attributesOfItem(atPath: logFile)[.size] as? Int, n > 1_000_000 { truncate(logFile, 0) }
    // Пока права ещё есть: запись могли удалить или запретить.
    if !firewallOpen() { log("Агента не было в разрешённых брандмауэра, добавляю"); allowInFirewall() }
    serve(code: code, port: LanSpeed.port) {
        guard let u = getpwnam("nobody") else { fail("Нет пользователя nobody") }
        let uid = u.pointee.pw_uid, gid = u.pointee.pw_gid
        guard setgroups(0, nil) == 0, setgid(gid) == 0, setuid(uid) == 0, geteuid() == uid, setuid(0) != 0 else { fail("Не удалось сбросить права") }
    }
}

let firewall = "/usr/libexec/ApplicationFirewall/socketfilterfw"

/// Правило ставим и при выключенном брандмауэре: включат его позже — агент останется доступен.
/// Старую запись убираем: после обновления файла она может к нему уже не подходить.
@discardableResult
func allowInFirewall() -> Bool {
    if inFirewall() { run(firewall, ["--remove", binary]) }
    run(firewall, ["--add", binary]); run(firewall, ["--unblockapp", binary])
    return firewallOpen()
}
func inFirewall() -> Bool { run(firewall, ["--listapps"]).out.contains(binary) }
func firewallOpen() -> Bool { inFirewall() && run(firewall, ["--getappblocked", binary]).out.contains("permitted") }

/// Что скажет пользователю install и status.
func firewallNote() -> String {
    let state = run(firewall, ["--getglobalstate"]).out
    if state.contains("State = 2") || run(firewall, ["--getblockall"]).out.contains("enabled") {
        return "Брандмауэр macOS блокирует все входящие подключения, агент будет недоступен.\nВыключите это в «Системные настройки → Сеть → Брандмауэр → Параметры»."
    }
    guard firewallOpen() else { return "Не удалось добавить агента в разрешённые брандмауэра. Сделайте это в «Системные настройки → Сеть → Брандмауэр → Параметры»." }
    return "Брандмауэр macOS: агент в разрешённых" + (state.contains("disabled") ? " (сейчас брандмауэр выключен)." : ".")
}

func bootout() {
    guard run("/bin/launchctl", ["print", "system/\(label)"]).code == 0 else { return }
    run("/bin/launchctl", ["bootout", "system/\(label)"])
    for _ in 0..<50 where run("/bin/launchctl", ["print", "system/\(label)"]).code == 0 { usleep(100_000) }
}

func bootstrap() throws {
    var last = ""
    for _ in 0..<5 {
        let r = run("/bin/launchctl", ["bootstrap", "system", plist])
        if r.code == 0 { return }
        last = r.out; sleep(1)
    }
    throw LanSpeed.Failure("launchd не запустил агента: \(last)")
}

func answers(_ code: String, _ seconds: Int) -> String? {
    var last = ""
    for i in 0..<max(1, seconds) {
        do { _ = try LanSpeedClient(code: code).probe(host: "127.0.0.1", port: LanSpeed.port); return nil } catch { last = error.localizedDescription }
        if i + 1 < seconds { sleep(1) }
    }
    return last
}

func summary(_ code: String) {
    let own = LanSpeed.ownAddresses().prefix(3).joined(separator: ", ")
    print("""

      Имя:          \(LanSpeed.deviceName)
      Адрес:        \(own.isEmpty ? "не найден, проверьте подключение к сети" : own)
      Код доступа:  \(LanCode.pretty(code))

    В SysAdmin Tool откройте «Скорость LAN», введите код в поле «Код агента», нажмите «Найти» и «Начать замер».
    """)
}

func install() {
    needRoot("install")
    let old = savedCode()
    var code = option("--code").map(checked) ?? old
    if code == nil, isatty(0) == 1 {
        print("Свой код доступа (от \(LanCode.minimum) латинских букв и цифр) или Enter, чтобы создать случайный: ", terminator: "")
        let s = (readLine() ?? "").trimmingCharacters(in: .whitespaces)
        if !s.isEmpty { code = checked(s) }
    }
    let key = code ?? LanCode.make()
    do {
        guard let me = Bundle.main.executablePath, let data = FileManager.default.contents(atPath: me) else { throw LanSpeed.Failure("Не удалось прочитать файл агента") }
        bootout()
        if mkdir(folder, 0o755) != 0, errno != EEXIST { throw LanSpeed.Failure("Не удалось создать \(folder)") }
        chown(folder, 0, 0); chmod(folder, 0o755)
        if me != binary { try write(data, binary, 0o755) }
        try write(Data((key + "\n").utf8), codeFile, 0o600)
        let job: [String: Any] = ["Label": label, "ProgramArguments": [binary, "daemon"], "RunAtLoad": true, "KeepAlive": true, "ThrottleInterval": 10,
                                  "ProcessType": "Interactive", "StandardOutPath": logFile, "StandardErrorPath": logFile]
        try write(try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0), plist, 0o644)
        // Включённый брандмауэр macOS иначе молча отбрасывает подключения к неподписанной программе.
        allowInFirewall()
        print(firewallNote())
        try bootstrap()
    } catch { fail("Не удалось установить: \(error.localizedDescription)") }
    if let e = answers(key, 15) { print("Агент установлен, но пока не отвечает: \(e).\nЖурнал: \(logFile)") } else { print("Агент установлен и отвечает. Он запускается вместе с системой.") }
    summary(key)
}

func uninstall() {
    needRoot("uninstall")
    bootout()
    if FileManager.default.fileExists(atPath: binary), inFirewall() { run(firewall, ["--remove", binary]) }
    for f in [plist, binary, codeFile, logFile] { unlink(f) }
    rmdir(folder)
    print("Агент удалён.")
}

func status() {
    needRoot("status")
    guard let code = savedCode() else { fail("Агент не установлен. Установить: sudo ./sysadmin-agent install") }
    if !firewallOpen() { print("Агента не было в разрешённых брандмауэра, добавляю."); allowInFirewall() }
    print(firewallNote())
    print(answers(code, 1).map { "Агент установлен, но не отвечает: \($0)" } ?? "Агент работает.")
    summary(code)
}

func newCode() {
    needRoot("newcode")
    guard savedCode() != nil else { fail("Агент не установлен. Установить: sudo ./sysadmin-agent install") }
    let key = option("--code").map(checked) ?? LanCode.make()
    do { try write(Data((key + "\n").utf8), codeFile, 0o600); bootout(); try bootstrap() } catch { fail(error.localizedDescription) }
    print("Код изменён, старый больше не подходит.")
    summary(key)
}

setvbuf(stdout, nil, _IOLBF, 0)
switch CommandLine.arguments.dropFirst().first {
case "install": install()
case "uninstall": uninstall()
case "status": status()
case "newcode": newCode()
case "daemon": daemon()
case "run":
    let port = option("--port").flatMap { Int($0) } ?? LanSpeed.port
    guard (1...65535).contains(port) else { fail("Неверный порт") }
    let key = option("--code").map(checked) ?? LanCode.make()
    print("Код доступа: \(LanCode.pretty(key)). Остановить: Ctrl+C")
    serve(code: key, port: port)
default:
    print("""
    Агент SysAdmin Tool: отвечает на замеры «Скорость LAN» без открытой программы.

      sudo ./sysadmin-agent install [--code КОД]   установить и запускать вместе с системой
      sudo ./sysadmin-agent status                 работает ли, адрес и код
      sudo ./sysadmin-agent newcode [--code КОД]   сменить код
      sudo ./sysadmin-agent uninstall              удалить полностью
      ./sysadmin-agent run [--code КОД]            поработать без установки, до Ctrl+C

    Порт \(LanSpeed.port), TCP и UDP. Пускает только из локальной сети и только по коду.
    """)
}
