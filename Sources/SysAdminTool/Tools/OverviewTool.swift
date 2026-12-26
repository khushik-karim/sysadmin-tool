import SwiftUI

@MainActor
final class OverviewModel: ObservableObject {
    @Published var interfaces: [NetInterface] = []
    @Published var gateway: String?
    @Published var defaultInterface: String?
    @Published var dnsServers: [String] = []
    @Published var searchDomains: [String] = []
    @Published var publicIPv4: String?
    @Published var publicIPv6: String?
    @Published var loadingPublic = false
    @Published var showInactive = false
    @Published var loaded = false

    let hostName = ProcessInfo.processInfo.hostName
    let osVersion = ProcessInfo.processInfo.operatingSystemVersionString

    func refresh() async {
        await NetInfo.loadMacs()
        var list = NetInfo.interfaces()
        let ports = await NetInfo.hardwarePorts()
        for i in list.indices { list[i].displayName = ports[list[i].name] }
        interfaces = list
        let route = await NetInfo.defaultRoute()
        gateway = route.gateway
        defaultInterface = route.interface
        dnsServers = await NetInfo.dnsServers()
        searchDomains = await NetInfo.searchDomains()
        loaded = true
    }

    func fetchPublicIP() async {
        loadingPublic = true
        async let v4 = NetInfo.publicIP(ipv6: false)
        async let v6 = NetInfo.publicIP(ipv6: true)
        publicIPv4 = await v4
        let six = await v6
        publicIPv6 = six.contains(":") ? six : "нет IPv6"
        loadingPublic = false
    }

    var visibleInterfaces: [NetInterface] {
        interfaces.filter { showInactive || ($0.isUp && $0.hasAddresses && !$0.isLoopback) }
    }

    var primaryIPv4: String {
        guard let d = defaultInterface,
              let i = interfaces.first(where: { $0.name == d }) else { return "—" }
        return i.ipv4.first?.address ?? "—"
    }
}

struct OverviewView: View {
    @ObservedObject var model: OverviewModel

    var body: some View {
        ToolPage(tool: .overview, subtitle: "Интерфейсы, маршрут по умолчанию, DNS и внешний IP", report: { model.report }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                        StatCard(title: "Имя хоста", value: model.hostName, icon: "desktopcomputer")
                        StatCard(title: "Локальный IP", value: model.primaryIPv4, icon: "number")
                        StatCard(title: "Шлюз", value: model.gateway ?? "—", icon: "arrow.triangle.branch")
                        StatCard(title: "Интерфейс по умолчанию", value: model.defaultInterface ?? "—", icon: "cable.connector")
                    }

                    HStack(alignment: .top, spacing: 12) {
                        Card(title: "Внешний IP") {
                            KVRow(key: "IPv4", value: model.publicIPv4 ?? "не запрошен", keyWidth: 50)
                            KVRow(key: "IPv6", value: model.publicIPv6 ?? "не запрошен", keyWidth: 50)
                            HStack {
                                Button {
                                    Task { await model.fetchPublicIP() }
                                } label: {
                                    Label("Узнать внешний IP", systemImage: "globe")
                                }
                                .disabled(model.loadingPublic)
                                if model.loadingPublic { ProgressView().controlSize(.small) }
                            }
                            Text("Запрос отправляется на api.ipify.org")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Card(title: "DNS") {
                            KVRow(key: "Серверы", value: model.dnsServers.joined(separator: "\n"), keyWidth: 110)
                            KVRow(key: "Домены поиска", value: model.searchDomains.joined(separator: ", "), keyWidth: 110)
                        }
                        Card(title: "Система") {
                            KVRow(key: "macOS", value: model.osVersion, mono: false, keyWidth: 60)
                            KVRow(key: "Аптайм", value: NetInfo.uptime(), mono: false, keyWidth: 60)
                        }
                    }

                    HStack {
                        Text("Сетевые интерфейсы").font(.headline)
                        Spacer()
                        Toggle("Показывать неактивные", isOn: $model.showInactive)
                            .toggleStyle(.switch).controlSize(.small)
                        Button {
                            Task { await model.refresh() }
                        } label: {
                            Label("Обновить", systemImage: "arrow.clockwise")
                        }
                    }

                    ForEach(model.visibleInterfaces) { iface in
                        InterfaceCard(iface: iface, isDefault: iface.name == model.defaultInterface)
                    }
                }
            }
        }
        .task {
            if !model.loaded { await model.refresh() }
        }
    }
}

private struct InterfaceCard: View {
    let iface: NetInterface
    let isDefault: Bool

    var body: some View {
        Card {
            HStack {
                Circle()
                    .fill(iface.isUp && iface.isRunning ? Color.green : Color.gray)
                    .frame(width: 9, height: 9)
                Text(iface.name).font(.headline.monospaced())
                if let d = iface.displayName {
                    Text(d).foregroundStyle(.secondary)
                }
                if isDefault {
                    Text("по умолчанию")
                        .font(.caption.bold())
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor.opacity(0.2)))
                }
                Spacer()
                Text(iface.isUp ? (iface.isRunning ? "UP, RUNNING" : "UP") : "DOWN")
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            if let mac = iface.mac { KVRow(key: "MAC", value: mac) }
            ForEach(iface.ipv4, id: \.self) { a in
                KVRow(key: "IPv4", value: "\(a.address)  /  \(a.netmask)  (/\(IPv4Calc.prefix(fromMask: a.netmask) ?? 0))")
            }
            ForEach(iface.ipv6, id: \.self) { a in
                KVRow(key: "IPv6", value: a)
            }
        }
    }
}
