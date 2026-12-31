import SwiftUI

struct WOLDevice: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var mac: String
    var broadcast: String
    var port: UInt16
}

enum WakeOnLAN {
    enum WOLError: LocalizedError {
        case badMAC, badAddress, socket(String)
        var errorDescription: String? {
            switch self {
            case .badMAC: "Некорректный MAC-адрес"
            case .badAddress: "Некорректный broadcast-адрес"
            case .socket(let s): "Ошибка сокета: \(s)"
            }
        }
    }

    static func macBytes(_ mac: String) -> [UInt8]? {
        let hex = mac.filter { $0.isHexDigit }
        guard hex.count == 12 else { return nil }
        var bytes: [UInt8] = []
        var idx = hex.startIndex
        for _ in 0..<6 {
            let next = hex.index(idx, offsetBy: 2)
            guard let b = UInt8(hex[idx..<next], radix: 16) else { return nil }
            bytes.append(b)
            idx = next
        }
        return bytes
    }

    static func send(mac: String, broadcast: String, port: UInt16) throws {
        guard let m = macBytes(mac) else { throw WOLError.badMAC }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, broadcast, &addr.sin_addr) == 1 else { throw WOLError.badAddress }

        var packet = [UInt8](repeating: 0xFF, count: 6)
        for _ in 0..<16 { packet += m }

        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw WOLError.socket(String(cString: strerror(errno))) }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))
        let sent = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, packet, packet.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if sent < 0 { throw WOLError.socket(String(cString: strerror(errno))) }
    }
}

@MainActor
final class WOLModel: ObservableObject {
    @Published var name = ""
    @Published var mac = ""
    @Published var broadcast = "255.255.255.255"
    @Published var port: UInt16 = 9
    @Published var message: (String, Bool)?
    @Published var devices: [WOLDevice] = [] {
        didSet { save() }
    }

    private let key = "wol.devices"

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let list = try? JSONDecoder().decode([WOLDevice].self, from: data) {
            devices = list
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(devices) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    func wake(mac: String, broadcast: String, port: UInt16, label: String) {
        do {
            try WakeOnLAN.send(mac: mac, broadcast: broadcast, port: port)
            message = ("Magic packet отправлен: \(label) → \(broadcast):\(port)", true)
        } catch {
            message = (error.localizedDescription, false)
        }
    }

    /// Устройства из резервной копии: у тех, что уже есть (по MAC), обновляются название и адрес.
    func merge(_ list: [Backup.Wake]) -> String {
        var all = devices, added = 0, updated = 0, same = 0
        for d in list {
            let port = UInt16(clamping: d.port)
            if let i = all.firstIndex(where: { Backup.mac($0.mac) == d.mac || WakeOnLAN.macBytes($0.mac) == WakeOnLAN.macBytes(d.mac) }) {
                if all[i].name == d.name, all[i].broadcast == d.target, all[i].port == port { same += 1; continue }
                (all[i].name, all[i].broadcast, all[i].port) = (d.name, d.target, port)
                updated += 1
            } else {
                all.append(WOLDevice(name: d.name, mac: d.mac, broadcast: d.target, port: port))
                added += 1
            }
        }
        devices = all
        return Backup.summary(added, updated, same)
    }

    func addDevice() {
        guard WakeOnLAN.macBytes(mac) != nil else { message = ("Некорректный MAC-адрес", false); return }
        let title = name.isEmpty ? mac : name
        devices.append(WOLDevice(name: title, mac: mac, broadcast: broadcast, port: port))
        name = ""
    }
}

/// Список с прокруткой; на iPhone прокручивается вся страница.
private struct DeviceList<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        #if os(macOS)
        List { content }.listStyle(.inset)
        #else
        VStack(alignment: .leading, spacing: 10) { content }
        #endif
    }
}

struct WOLView: View {
    @ObservedObject var model: WOLModel

    var body: some View {
        ToolPage(tool: .wol, subtitle: "Удалённое включение компьютеров magic-пакетом", report: { model.report }) {
            Card(title: "Устройство") {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    GridRow {
                        Text("Название").foregroundStyle(.secondary)
                        TextField("Сервер в серверной", text: $model.name).textFieldStyle(.roundedBorder)
                    }
                    GridRow {
                        Text("MAC-адрес").foregroundStyle(.secondary)
                        TextField("AA:BB:CC:DD:EE:FF", text: $model.mac)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.body, design: .monospaced))
                    }
                    GridRow {
                        Text("Broadcast").foregroundStyle(.secondary)
                        TextField("192.168.1.255", text: $model.broadcast)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.body, design: .monospaced))
                    }
                    GridRow {
                        Text("UDP порт").foregroundStyle(.secondary)
                        Picker("", selection: $model.port) {
                            Text("9").tag(UInt16(9)); Text("7").tag(UInt16(7))
                        }
                        .labelsHidden()
                        .frame(width: 80)
                    }
                }
                HStack {
                    Button {
                        model.wake(mac: model.mac, broadcast: model.broadcast, port: model.port,
                                   label: model.name.isEmpty ? model.mac : model.name)
                    } label: {
                        Label("Разбудить", systemImage: "power")
                    }
                    .buttonStyle(.borderedProminent)
                    Button {
                        model.addDevice()
                    } label: {
                        Label("Сохранить в список", systemImage: "plus")
                    }
                }
            }
            .frame(maxWidth: 520)

            if let m = model.message {
                Label(m.0, systemImage: m.1 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(m.1 ? .green : .red)
            }

            Text("Сохранённые устройства").font(.headline)
            if model.devices.isEmpty {
                Text("Список пуст").foregroundStyle(.secondary)
            }
            DeviceList {
                ForEach(model.devices) { d in
                    HStack {
                        Image(systemName: "desktopcomputer")
                        VStack(alignment: .leading) {
                            Text(d.name).fontWeight(.semibold)
                            Text(verbatim: "\(d.mac)  →  \(d.broadcast):\(d.port)")
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Разбудить") {
                            model.wake(mac: d.mac, broadcast: d.broadcast, port: d.port, label: d.name)
                        }
                        Button(role: .destructive) {
                            model.devices.removeAll { $0.id == d.id }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 2)
                }
            }
            if Platform.isPhone {
                Text("Apple не даёт программам рассылать пакеты всей сети без особого разрешения, поэтому на \(Platform.deviceWord) компьютер в этой же сети может не проснуться. Через роутер работает: впишите в поле Broadcast его адрес, если на нём настроена пересылка Wake-on-LAN.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
