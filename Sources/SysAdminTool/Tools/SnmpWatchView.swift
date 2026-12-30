import SwiftUI

/// Окно «Слежение» в инструменте SNMP.
struct SnmpWatchSheet: View {
    @ObservedObject var model: SnmpModel
    @ObservedObject private var watch = SnmpWatch.shared
    @Environment(\.dismiss) private var dismiss
    @State private var editing: SnmpWatch.Device?
    @State private var removing: SnmpWatch.Device?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Bar {
                Text("Слежение по порогам").font(.title2.bold())
                Spacer()
                Picker("Опрос", selection: $watch.every) { ForEach(SnmpWatch.schedules, id: \.self) { Text($0 == 1 ? "каждую минуту" : "каждые \($0) минут").tag($0) } }.fixedSize()
                Button { editing = draft } label: { Label("Добавить", systemImage: "plus") }
            }
            if watch.devices.isEmpty {
                ContentUnavailableView("Устройств пока нет", systemImage: "bell.badge", description: Text("Добавьте роутер или коммутатор, и программа сообщит, если порт перегружен, растут ошибки, устройство перегрелось или перестало отвечать."))
                    .frame(height: 240)
            } else {
                ScrollView {
                    VStack(spacing: 0) { ForEach(watch.devices) { row($0); Divider() } }
                }.frame(minHeight: 200, maxHeight: Platform.isPhone ? nil : 420)
            }
            Text("\(Platform.isPhone ? "Опрос идёт, пока программа открыта." : "Опрос идёт, пока программа открыта или работает в фоне.") О превышении сообщаем после двух проверок подряд, вторая — через минуту. В тихие часы уведомлений нет. Список, community и пароли SNMPv3 хранятся только на этом устройстве.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack { Spacer(); Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(20).sheetSize(width: 680)
        .sheet(item: $editing) { SnmpWatchEditor(device: $0) }
        .confirmationDialog("Удалить «\(removing?.title ?? "")» из слежения?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { d in
            Button("Удалить", role: .destructive) { watch.remove(d) }
        }
    }

    /// Новое устройство: берём то, что введено для опроса.
    private var draft: SnmpWatch.Device {
        let host = model.host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, watch.find(host: host) == nil else { return .init() }
        return .init(name: model.target == host ? model.info?.name ?? "" : "", host: host, community: model.community, v2: model.version != 1, v3: model.version == 3 ? model.v3 : nil)
    }

    static func summary(_ s: SnmpWatch.State?) -> String {
        guard let s, let at = s.at else { return "ещё не опрошено" }
        var p: [String] = []
        if let x = s.port { p.append("\(x.name) \(x.load.fmt(0)) %") } else if !s.measured { p.append("нагрузка появится после второго опроса") }
        if let t = s.temp { p.append("\(t.fmt(0)) °C") }
        if let c = s.cpu { p.append("процессор \(c.fmt(0)) %") }
        return (p + [at.formatted(date: .omitted, time: .shortened)]).joined(separator: " · ")
    }

    private func row(_ d: SnmpWatch.Device) -> some View {
        let s = watch.states[d.id]
        let color: Color = !d.on ? .gray : d.active[SnmpWatch.silent] != nil || s?.error != nil ? .red : !d.active.isEmpty ? .orange : s?.at != nil ? .green : .gray
        return HStack(alignment: .top, spacing: 10) {
            Circle().fill(color).frame(width: 9, height: 9).padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) { Text(d.title).fontWeight(.medium); if !d.name.isEmpty { Text(d.host).font(.caption.monospaced()).foregroundStyle(.secondary) } }
                if !d.on { Text("не следим").font(.callout).foregroundStyle(.secondary) }
                else if let e = s?.error { Text(e).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                else { Text(Self.summary(s)).font(.callout).foregroundStyle(.secondary) }
                ForEach(d.active.filter { $0.key != SnmpWatch.silent }.sorted { $0.key < $1.key }, id: \.key) { Text($0.value).font(.callout).foregroundStyle(.orange) }
            }
            Spacer(minLength: 8)
            if watch.busy.contains(d.id) { ProgressView().controlSize(.small) }
            Button { Task { await watch.check(d) } } label: { Image(systemName: "arrow.clockwise") }.disabled(watch.busy.contains(d.id)).help("Опросить сейчас")
            Button { editing = d } label: { Image(systemName: "pencil") }.help("Изменить")
            Button { removing = d } label: { Image(systemName: "trash") }.help("Удалить")
        }.padding(.vertical, 8)
    }
}

struct SnmpWatchEditor: View {
    @State var device: SnmpWatch.Device
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Устройство").font(.title2.bold())
            Form {
                FormField("Имя", text: $device.name, prompt: "Коммутатор, 2 этаж")
                FormField("Адрес", text: $device.host, prompt: "192.168.1.1")
                Picker("Версия", selection: version) { Text("v3").tag(3); Text("v2c").tag(2); Text("v1").tag(1) }
                if device.v3 == nil { FormField("Community", text: $device.community) }
                else {
                    FormField("Пользователь", text: access.user)
                    Picker("Проверка", selection: access.auth) { ForEach(SnmpV3.Auth.allCases) { Text($0.title).tag($0) } }
                    if access.auth.wrappedValue != .none {
                        FormField("Пароль проверки", text: access.authPass, secure: true)
                        Picker("Шифрование", selection: access.priv) { ForEach(SnmpV3.Priv.allCases) { Text($0.title).tag($0) } }
                        if access.priv.wrappedValue != .none { FormField("Пароль шифрования", text: access.privPass, secure: true) }
                    }
                }
                Toggle("Следить", isOn: $device.on)
                Section {
                    limit("Загрузка порта, %", $device.load)
                    limit("Ошибок на порту за час", $device.errors)
                    limit("Температура, °C", $device.temp)
                    limit("Процессор, %", $device.cpu)
                    FormField("Кроме портов", text: $device.skip, prompt: "ether5, wlan1")
                }
            }
            Text("Сообщим, когда значение дойдёт до порога. 0 — не следить. На быстрых портах старых устройств без 64-битных счётчиков загрузку измерить нельзя.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).foregroundStyle(.red) }
            HStack { Spacer(); Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Сохранить") {
                    error = SnmpWatch.shared.save(device)
                    if error == nil { Task { _ = await Notifier.requestPermission() }; dismiss() }
                }.keyboardShortcut(.defaultAction) }
        }.padding(20).sheetSize(width: 440)
    }

    private var version: Binding<Int> {
        Binding(get: { device.v3 != nil ? 3 : device.v2 ? 2 : 1 }, set: { v in
            if v == 3 { if device.v3 == nil { device.v3 = .init() } } else { device.v3 = nil; device.v2 = v == 2 }
        })
    }
    private var access: Binding<SnmpV3> { Binding(get: { device.v3 ?? .init() }, set: { device.v3 = $0 }) }

    private func limit(_ title: String, _ v: Binding<Int>) -> some View { FormNumber(title, value: v) }
}
