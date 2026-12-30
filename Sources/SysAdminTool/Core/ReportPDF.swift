#if os(macOS)
import AppKit
import WebKit

/// PDF формата A4 из HTML-отчёта: WebKit сам разбивает таблицы и графики на страницы.
@MainActor
final class HTMLToPDF: NSObject, WKNavigationDelegate {
    private static var jobs: [HTMLToPDF] = []
    private let web: WKWebView
    private let window: NSWindow
    private let url: URL
    private let completion: ((Bool) -> Void)?

    static func write(_ html: String, to url: URL, completion: ((Bool) -> Void)? = nil) {
        jobs.append(HTMLToPDF(html: html, url: url, completion: completion))
    }

    private init(html: String, url: URL, completion: ((Bool) -> Void)?) {
        let frame = NSRect(x: 0, y: 0, width: 760, height: 1000)
        web = WKWebView(frame: frame)
        window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        self.url = url
        self.completion = completion
        super.init()
        web.navigationDelegate = self
        web.loadHTMLString(html, baseURL: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let info = NSPrintInfo()
        info.paperSize = NSSize(width: 595, height: 842)
        info.topMargin = 30; info.bottomMargin = 30; info.leftMargin = 28; info.rightMargin = 28
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        let op = webView.printOperation(with: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        op.view?.frame = webView.bounds
        op.runModal(for: window, delegate: self, didRun: #selector(printed(_:success:context:)), contextInfo: nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(false) }

    @objc private func printed(_ op: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?) {
        finish(success)
    }

    private func finish(_ ok: Bool) {
        completion?(ok)
        window.close()
        Self.jobs.removeAll { $0 === self }
    }
}
#endif
