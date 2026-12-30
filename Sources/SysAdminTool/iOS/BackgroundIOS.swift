#if os(iOS)
import BackgroundTasks
import SwiftUI

/// На iPhone нет строки меню и автозапуска: общему коду нужны только эти имена.
@MainActor
enum Background {
    nonisolated static let key = "monitor.background"
    nonisolated static let windowID = "main"
}

/// Редкие проверки мониторинга при свёрнутой программе. Когда и как часто их запускать, решает iOS.
enum MonitorRefresh {
    static let id = "monitor.refresh"

    static func schedule() {
        guard UserDefaults.standard.bool(forKey: "monitor.running") else { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id); return }
        let r = BGAppRefreshTaskRequest(identifier: id)
        r.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }

    static func run() async {
        schedule()
        await MonitorModel.shared.checkInBackground()
    }
}
#endif
