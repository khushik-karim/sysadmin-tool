#if os(iOS)
import SwiftUI
import UIKit
import WebKit

@main
struct SysAdminToolApp: App {
    @Environment(\.scenePhase) private var phase

    init() {
        Notifier.setUp()
        MonitorModel.shared.resumeIfNeeded()
        Telegram.shared.resume()
        Task { await CertsModel.shared.autoCheckLoop() }
        Task { await LanAgents.shared.loop() }
        Task { await SnmpWatch.shared.loop() }
        Task { await Updates.shared.loop() }
        Task { await Digest.shared.loop() }
    }

    var body: some Scene {
        WindowGroup { ContentView() }
            .commands { ReportCommands() }   // меню и сочетания для клавиатуры iPad
            .onChange(of: phase) { if phase == .background { MonitorHistory.shared.flushAll(); MonitorRefresh.schedule() } }
            .backgroundTask(.appRefresh(MonitorRefresh.id)) { await MonitorRefresh.run() }
    }
}

/// PDF формата A4 из HTML-отчёта.
@MainActor
final class HTMLToPDF: NSObject, WKNavigationDelegate {
    private static var jobs: [HTMLToPDF] = []
    private let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 760, height: 1000))
    private let url: URL
    private let completion: ((Bool) -> Void)?

    static func write(_ html: String, to url: URL, completion: ((Bool) -> Void)? = nil) { jobs.append(HTMLToPDF(html, url, completion)) }

    private init(_ html: String, _ url: URL, _ completion: ((Bool) -> Void)?) {
        self.url = url; self.completion = completion
        super.init()
        web.navigationDelegate = self
        web.loadHTMLString(html, baseURL: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let page = CGRect(x: 0, y: 0, width: 595, height: 842), r = UIPrintPageRenderer(), data = NSMutableData()
        r.addPrintFormatter(webView.viewPrintFormatter(), startingAtPageAt: 0)
        r.setValue(page, forKey: "paperRect"); r.setValue(page.insetBy(dx: 28, dy: 30), forKey: "printableRect")
        UIGraphicsBeginPDFContextToData(data, page, nil)
        for i in 0..<r.numberOfPages { UIGraphicsBeginPDFPage(); r.drawPage(at: i, in: UIGraphicsGetPDFContextBounds()) }
        UIGraphicsEndPDFContext()
        finish(r.numberOfPages > 0 && data.write(to: url, atomically: true))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(false) }

    private func finish(_ ok: Bool) { completion?(ok); Self.jobs.removeAll { $0 === self } }
}
#endif
