import SwiftUI
import AppKit
import WebKit

// MARK: - 小了（网页版 SDK 面板）
//
// 说明：1.5.0 走的是了了了岭工作室自己的「小了」网页 SDK，用 WKWebView 加载托管在
// cleaner.leleleling.site 的宿主页，同源校验天然通过，不需要伪造 Origin，也不需要 token。
// 如果这个页面还没上线，面板会退化成「在浏览器里打开小了」。

/// 注入给小的的上下文（只有聚合事实，默认不含真实路径）
enum LECContext {
    static var contextJSON: String {
        let v = Scanner.volume()
        let trend = TrendStore.load().last
        var dict: [String: Any] = [
            "app": "LeleleCleaner",
            "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.5.0",
            "os": "macOS \(ProcessInfo.processInfo.operatingSystemVersionString.replacingOccurrences(of: "Version ", with: ""))",
            "machine": machineName(),
            "disk": [
                "total": v.total,
                "free": v.free,
                "kind": "满载前剩余"
            ]
        ]
        if let t = trend {
            dict["trend"] = ["lastSample": ISO8601DateFormatter().string(from: t.t),
                             "used": t.used]
        }
        let data = (try? JSONSerialization.data(withJSONObject: dict)) ?? Data()
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    static func machineName() -> String {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else {
            return "Mac"
        }
        var buf = [CChar](repeating: 0, count: size + 1)
        guard sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0) == 0 else { return "Mac" }
        return String(cString: buf).trimmingCharacters(in: .whitespaces)
    }
}

@MainActor
final class AIPanelController: NSObject {
    static let shared = AIPanelController()
    private var panel: NSPanel?
    private var web: WKWebView?
    private var loadFailed = false
    private var host: NSHostingView<AIPanelShell>?

    static var hostURL: URL {
        if let s = ProcessInfo.processInfo.environment["LEL_AI_URL"], let u = URL(string: s) { return u }
        return URL(string: "https://cleaner.leleleling.site/xiaole.html")!
    }

    func toggle() {
        if panel?.isVisible == true { hide() } else { show() }
    }

    func show() {
        if panel == nil { build() }
        panel?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        reloadIfNeeded()
    }

    func hide() { panel?.orderOut(nil) }

    private func build() {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 620),
                        styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                        backing: .buffered, defer: false)
        p.title = L.s("ai.title")
        p.titlebarAppearsTransparent = true
        p.isFloatingPanel = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isReleasedWhenClosed = false

        let cfg = WKWebViewConfiguration()
        let js = "window.__LEL_CONTEXT__ = \(LECContext.contextJSON);"
        cfg.userContentController.addUserScript(
            WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let w = WKWebView(frame: .zero, configuration: cfg)
        w.navigationDelegate = self
        w.setValue(false, forKey: "drawsBackground")
        web = w

        let shell = AIPanelShell(web: w,
                                 openInBrowser: { [weak self] in
                                     NSWorkspace.shared.open(self?.currentURL ?? AIPanelController.hostURL)
                                 },
                                 retry: { [weak self] in self?.reloadIfNeeded(force: true) })
        let h = NSHostingView(rootView: shell)
        host = h
        p.contentView = h
        p.center()
        panel = p
        reloadIfNeeded(force: true)
    }

    private var currentURL: URL?

    private func reloadIfNeeded(force: Bool = false) {
        guard let web else { return }
        if !force, !loadFailed, web.url != nil { return }
        loadFailed = false
        currentURL = AIPanelController.hostURL
        web.load(URLRequest(url: AIPanelController.hostURL))
    }

    fileprivate func didFail() {
        loadFailed = true
    }
}

extension AIPanelController: WKNavigationDelegate {
    nonisolated func webView(_ webView: WKWebView,
                             didFailProvisionalNavigation navigation: WKNavigation!,
                             withError error: Error) {
        Task { @MainActor in self.didFail() }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.didFail() }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            // 页面 404 时把失败态显示出来，让用户能一键去浏览器
            webView.evaluateJavaScript("document.body ? document.body.innerText.length : 0") { n, _ in
                let len = (n as? Int) ?? 0
                Task { @MainActor in
                    if len < 40 { self.didFail() }
                }
            }
        }
    }
}

struct AIPanelShell: View {
    let web: WKWebView
    var openInBrowser: () -> Void
    var retry: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Circle().fill(Theme.accent).frame(width: 6, height: 6)
                Text(t("ai.subtitle")).font(.system(size: 10)).foregroundStyle(.secondary)
                Spacer()
                Button { retry() } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 10))
                }.buttonStyle(.plain).foregroundStyle(.secondary)
                Button { openInBrowser() } label: {
                    Image(systemName: "safari").font(.system(size: 10))
                }.buttonStyle(.plain).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.top, 26).padding(.bottom, 6)

            WebHolder(web: web)
        }
    }
}

struct WebHolder: NSViewRepresentable {
    let web: WKWebView
    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
