import SwiftUI
import AppKit

/// Переход из одного инструмента в другой с подставленным адресом
/// (например, «Пинг» из списка устройств LAN).
@MainActor
final class ToolRouter: ObservableObject {
    static let shared = ToolRouter()

    enum Action: Equatable {
        case ping, mtr, snmp, portscan, wake, monitor, certs
    }

    struct Request: Equatable {
        let id = UUID()
        let action: Action
        let host: String
        var mac = ""
        var name = ""
        var port = 0
    }

    @Published var request: Request?
    /// Просто открыть инструмент (из строки меню).
    @Published var show: Tool?

    func send(_ action: Action, host: String, mac: String = "", name: String = "", port: Int = 0) {
        request = Request(action: action, host: host, mac: mac, name: name, port: port)
    }
}

/// Пункты контекстного меню для устройства: открыть, подключиться, диагностировать, скопировать.
struct DeviceMenu: View {
    let ip: String
    var mac: String = ""
    var name: String = ""
    var port: Int = 0          // известный порт сервиса (из Bonjour/SSDP)
    var scheme: String? = nil  // http/https, если это веб-сервис

    private var router: ToolRouter { .shared }
    private var hostForURL: String { ip.contains(":") ? "[\(ip)]" : ip }
    private var hasMAC: Bool { WakeOnLAN.macBytes(mac) != nil }

    var body: some View {
        if let scheme, port > 0 {
            Button("Открыть \(scheme)://…:\(port)") { open("\(scheme)://\(hostForURL):\(port)/") }
        }
        Button("Открыть в браузере (http)") { open("http://\(hostForURL)/") }
        Button("Открыть в браузере (https)") { open("https://\(hostForURL)/") }
        Button("Подключиться по SSH") { open("ssh://\(hostForURL)") }
        if port > 0, scheme == nil {
            Button("Сканировать порт \(port)…") { router.send(.portscan, host: ip, port: port) }
        }
        Divider()
        Button("Пинг") { router.send(.ping, host: ip) }
        Button("MTR (трассировка)") { router.send(.mtr, host: ip) }
        Button("Опросить по SNMP") { router.send(.snmp, host: ip) }
        Button("Сканировать порты") { router.send(.portscan, host: ip) }
        Button("Добавить в мониторинг") { router.send(.monitor, host: ip, name: name) }
        if hasMAC {
            Button("Разбудить (Wake-on-LAN)") { router.send(.wake, host: ip, mac: mac, name: name) }
        }
        Divider()
        Button("Скопировать IP") { copy(ip) }
        if hasMAC { Button("Скопировать MAC") { copy(mac) } }
        if !name.isEmpty { Button("Скопировать имя") { copy(name) } }
    }

    private func open(_ s: String) {
        if let u = URL(string: s) { NSWorkspace.shared.open(u) }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}
