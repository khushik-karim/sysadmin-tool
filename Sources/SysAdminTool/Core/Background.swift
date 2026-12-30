#if os(macOS)
import AppKit
import Combine
import ServiceManagement
import SwiftUI

/// Работа без окна: значок в строке меню и запуск при входе в систему.
@MainActor
enum Background {
    nonisolated static let key = "monitor.background"
    nonisolated static let windowID = "main"

    static var enabled: Bool { UserDefaults.standard.bool(forKey: key) }

    static var mainWindows: [NSWindow] { NSApp.windows.filter { $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) } }

    /// Программу запустила система при входе (или её попросили стартовать без окна).
    static let startedHidden: Bool = {
        if CommandLine.arguments.contains("--background") { return true }
        guard let e = NSAppleEventManager.shared().currentAppleEvent, e.eventID == AEEventID(kAEOpenApplication) else { return false }
        return e.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }()

    static var atLogin: Bool { SMAppService.mainApp.status == .enabled }

    /// Текст ошибки или подсказки, nil — всё получилось.
    static func setAtLogin(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else if SMAppService.mainApp.status != .notRegistered { try SMAppService.mainApp.unregister() }
        } catch {
            if !on { return nil }
            return "Не удалось включить автозапуск: \(error.localizedDescription)"
        }
        if on, SMAppService.mainApp.status == .requiresApproval {
            return "Разрешите SysAdmin Tool в «Системных настройках → Основные → Объекты входа»."
        }
        return nil
    }
}

/// Значок в строке меню: число недоступных узлов, открыть окно, пауза, выход.
/// На AppKit: MenuBarExtra из SwiftUI с переключаемым показом зацикливает перерисовку меню.
@MainActor
final class StatusBar: NSObject, NSMenuDelegate {
    static let shared = StatusBar()

    /// Открывает новое окно; даёт ContentView, пока оно есть.
    var openWindow: (() -> Void)?
    private var item: NSStatusItem?
    private var bag: AnyCancellable?
    private var monitor: MonitorModel { .shared }

    /// Показать или убрать значок по текущей настройке.
    func refresh() {
        guard Background.enabled else {
            if let i = item { NSStatusBar.system.removeStatusItem(i) }
            item = nil
            bag = nil
            return
        }
        guard item == nil else { return }
        let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        i.menu = menu
        item = i
        update()
        bag = monitor.objectWillChange.debounce(for: .milliseconds(300), scheduler: RunLoop.main).sink { [weak self] in
            MainActor.assumeIsolated { self?.update() }
        }
    }

    private func update() {
        guard let b = item?.button else { return }
        let down = monitor.downCount
        let name = down > 0 ? "exclamationmark.triangle.fill" : monitor.running ? "heart.text.square" : "pause.circle"
        b.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        b.imagePosition = .imageLeading
        b.title = down > 0 ? " \(down)" : ""
        b.toolTip = "SysAdmin Tool: \(monitor.summary)"
        b.setAccessibilityLabel("SysAdmin Tool: \(monitor.summary)")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?) {
            let m = NSMenuItem(title: title, action: action, keyEquivalent: "")
            m.target = self
            m.isEnabled = action != nil
            menu.addItem(m)
        }
        add(monitor.summary, nil)
        let down = monitor.downTargets
        for t in down.prefix(10) { add("⚠︎ \(t.fullLabel)", #selector(openMonitor)) }
        if down.count > 10 { add("…и ещё \(down.count - 10)", nil) }
        menu.addItem(.separator())
        add("Открыть SysAdmin Tool", #selector(openApp))
        add(monitor.running ? "Остановить мониторинг" : "Начать мониторинг", #selector(toggle))
        menu.addItem(.separator())
        add("Завершить SysAdmin Tool", #selector(quit))
    }

    @objc private func openMonitor() { ToolRouter.shared.show = .monitor; openApp() }
    @objc private func toggle() { monitor.running ? monitor.stop() : monitor.start() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc func openApp() {
        NSApp.setActivationPolicy(.regular)
        if let w = Background.mainWindows.first {
            w.deminiaturize(nil)
            w.makeKeyAndOrderFront(nil)
        } else if let openWindow {
            openWindow()
        } else {
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: .init())
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}
#endif
