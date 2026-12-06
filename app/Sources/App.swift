import SwiftUI
import AppKit

/// 崩溃日志路径（信号处理函数里不能用闭包捕获，只能走全局）
private var lcCrashLogPath = NSHomeDirectory() + "/Library/Application Support/LeleleCleaner/crash.log"

private func lcAppendCrash(_ line: String) {
    if let h = FileHandle(forWritingAtPath: lcCrashLogPath) {
        h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile()
    } else {
        try? line.write(toFile: lcCrashLogPath, atomically: true, encoding: .utf8)
    }
}

@main
struct LeleleCleanerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        Settings { EmptyView() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private var statusItem: NSStatusItem?
    private var statusTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        CrashLog.install()
        migratePrefsIfNeeded()
        // 单实例：重复打开时把已有窗口叫到前面，而不是再起一个球/图标。
        // 1.6.4：不再用「15 秒内一律放行」的时间窗口——那等于给连点两次重启、
        // 或两个新进程同时启动留了后门，最后就是两个窗口。
        // 现在改成：发现有兄弟进程，先给它 1.2 秒退干净（更新重启时它正在退），
        // 还活着才认定是真·重复启动，激活它然后自己退出。
        UserDefaults.standard.removeObject(forKey: "lc.restartingAt")
        if let bid = Bundle.main.bundleIdentifier {
            let me = ProcessInfo.processInfo.processIdentifier
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bid)
                .filter { $0.processIdentifier != me }
            if !others.isEmpty {
                usleep(1_200_000)
                let still = NSRunningApplication.runningApplications(withBundleIdentifier: bid)
                    .filter { $0.processIdentifier != me && !$0.isTerminated }
                if let other = still.first {
                    other.activate(options: [.activateAllWindows])
                    NSApp.terminate(nil)
                    return
                }
            }
        }
        installCrashLog()
        NSApp.setActivationPolicy(.regular)

        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 750),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        w.title = L.s("app.name")
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = true
        w.minSize = NSSize(width: 980, height: 660)
        w.backgroundColor = .windowBackgroundColor
        w.isReleasedWhenClosed = false
        w.isRestorable = false
        w.identifier = NSUserInterfaceItemIdentifier("main")
        let host = NSHostingView(rootView: RootView())
        if #available(macOS 13.0, *) { host.sizingOptions = [] }
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 1100, height: 750))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        w.contentView = container
        w.setContentSize(NSSize(width: 1100, height: 750))
        w.center()
        w.makeKeyAndOrderFront(nil)
        // SwiftUI / 窗口状态恢复都可能把窗口缩成小方块，这里连续钉一段时间的尺寸
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
        var pins = 0
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak w] timer in
            pins += 1
            guard let w else { timer.invalidate(); return }
            // 只钉自己的窗口：以前这里遍历 NSApp.windows，把 SwiftUI 的 Settings 空窗口
            // 也放大到 1100×750 摆到脸上，还会不断重建状态栏窗口
            if w.frame.width < 980 || w.frame.height < 660 {
                w.setContentSize(NSSize(width: 1100, height: 750))
                w.center()
            }
            self.closeStrayWindows()
            if ProcessInfo.processInfo.environment["LEL_DEBUG"] == "1" {
                for win in NSApp.windows {
                    print("WIN \(win.windowNumber) \(Int(win.frame.width))x\(Int(win.frame.height)) vis=\(win.isVisible) main=\(win.canBecomeMain) cls=\(type(of: win))")
                }
                fflush(stdout)
            }
            if pins >= 20 { timer.invalidate() }
            if ProcessInfo.processInfo.environment["LEL_DEBUG"] == "1" {
                let frames = NSApp.windows.map { "\($0.title)=\(Int($0.frame.width))x\(Int($0.frame.height)) vis=\($0.isVisible)" }
                print("PIN \(pins) main=\(Int(w.frame.width))x\(Int(w.frame.height)) windows:", frames.joined(separator: " | "))
                fflush(stdout)
            }
        }
        window = w
        // 关掉系统恢复出来的「Settings / 设置」空窗口（SwiftUI Settings 场景只挂了 EmptyView）
        closeStrayWindows()
        for delay in [0.25, 0.9, 1.8] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.closeStrayWindows() }
        }

        if ProcessInfo.processInfo.environment["LEL_NOACT"] != "1" {
            NSApp.activate(ignoringOtherApps: true)
        }

        if ProcessInfo.processInfo.environment["LEL_NOMENUBAR"] != "1" {
            setupMenuBar()
        }
        if ProcessInfo.processInfo.environment["LEL_NOBALL"] != "1" {
            showBallIfWanted()
        }
        TrendStore.sampleIfNeeded()
        Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in
            TrendStore.sampleIfNeeded()
        }
        if ProcessInfo.processInfo.environment["LEL_QUICK"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                Task { @MainActor in QuickPanelController.shared.show() }
            }
        }
        NotificationCenter.default.addObserver(forName: Notification.Name("lc.ballToggle"), object: nil, queue: .main) { [weak self] _ in
            self?.showBallIfWanted()
        }
        NotificationCenter.default.addObserver(forName: Notification.Name("lc.quickPanel"), object: nil, queue: .main) { _ in
            Task { @MainActor in QuickPanelController.shared.toggle() }
        }
        NotificationCenter.default.addObserver(forName: Notification.Name("lc.quickDetail"), object: nil, queue: .main) { [weak self] _ in
            self?.openClean()
        }
        NotificationCenter.default.addObserver(forName: Notification.Name("lc.openAI"), object: nil, queue: .main) { _ in
            Task { @MainActor in AIPanelController.shared.show() }
        }
    }

    // MARK: - 悬浮球

    private func showBallIfWanted() {
        let wanted = UserDefaults.standard.object(forKey: "lc.ball") as? Bool ?? true
        if wanted {
            FloatingBall.shared.show(onOpen: { [weak self] in self?.openWindow() },
                                     onClean: { [weak self] in self?.openClean() })
            FloatingBall.shared.onQuick = { Task { @MainActor in QuickPanelController.shared.toggle() } }
            FloatingBall.shared.panel?.orderFrontRegardless()
        } else {
            FloatingBall.shared.panel?.orderOut(nil)
        }
        if let menu = statusItem?.menu, let item = menu.item(withTag: 902) {
            item.state = wanted ? .on : .off
        }
    }

    @objc private func toggleBall() {
        let now = !(UserDefaults.standard.object(forKey: "lc.ball") as? Bool ?? true)
        UserDefaults.standard.set(now, forKey: "lc.ball")
        showBallIfWanted()
    }

    // MARK: - 崩溃日志

    /// 有任何未捕获异常 / 崩溃信号，都往这个文件里写一行，方便事后查「为什么突然没了」
    private func installCrashLog() {
        let dir = NSHomeDirectory() + "/Library/Application Support/LeleleCleaner"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        lcCrashLogPath = dir + "/crash.log"
        NSSetUncaughtExceptionHandler { ex in
            let line = "[\(Date())] EXCEPTION \(ex.name.rawValue): \(ex.reason ?? "")\n" +
                       ex.callStackSymbols.joined(separator: "\n") + "\n\n"
            lcAppendCrash(line)
        }
        for sig in [SIGABRT, SIGSEGV, SIGILL, SIGTRAP] {
            signal(sig) { s in
                lcAppendCrash("[\(Date())] SIGNAL \(s)\n")
                exit(128 + s)
            }
        }
    }

    // MARK: - 菜单栏常驻

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Lelele Cleaner")
        item.button?.imagePosition = .imageLeading
        let menu = NSMenu()
        let info = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        info.isEnabled = false
        info.tag = 901
        menu.addItem(info)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: L.s("mb.open"), action: #selector(openWindow), keyEquivalent: "o"))
        menu.addItem(NSMenuItem(title: L.s("mb.clean"), action: #selector(openClean), keyEquivalent: "c"))
        menu.addItem(NSMenuItem(title: L.s("ai.title"), action: #selector(openAI), keyEquivalent: "a"))
        let ballItem = NSMenuItem(title: L.s("mb.ball"), action: #selector(toggleBall), keyEquivalent: "b")
        ballItem.tag = 902
        menu.addItem(ballItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: L.s("mb.quit"), action: #selector(quitApp), keyEquivalent: "q"))
        for it in menu.items where it.action != nil { it.target = self }
        item.menu = menu
        statusItem = item
        updateStatus()
        statusTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            self?.updateStatus()
        }
    }

    private func updateStatus() {
        guard let button = statusItem?.button else { return }
        let attrs = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())
        let free = (attrs?[.systemFreeSize] as? Int64) ?? 0
        let total = (attrs?[.systemSize] as? Int64) ?? 1
        button.title = " " + humanSize(free)
        if let menu = statusItem?.menu, let info = menu.item(withTag: 901) {
            info.title = String(format: L.s("mb.free"), humanSize(free), humanSize(total))
        }
    }

    @objc private func openWindow() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        // 每次打开窗口都允许播一次「有新版本」横幅
        NotificationCenter.default.post(name: Notification.Name("lc.windowOpened"), object: nil)
    }

    @objc private func openAI() {
        Task { @MainActor in AIPanelController.shared.show() }
    }

    @objc private func openClean() {
        openWindow()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
        NotificationCenter.default.post(name: Notification.Name("lc.openPage"), object: "clean")
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - 换 bundle id 后的偏好迁移

    /// 1.5.0 起 bundle id 从 site.leleleling.cleaner 改成 com.leleleling.cleaner，
    /// 老用户的设置存在旧域里，第一次启动时搬过来一次。
    private func migratePrefsIfNeeded() {
        let done = "lc.migratedFromSiteDomain"
        guard !UserDefaults.standard.bool(forKey: done) else { return }
        UserDefaults.standard.set(true, forKey: done)
        guard let old = UserDefaults(suiteName: "site.leleleling.cleaner") else { return }
        for (k, v) in old.dictionaryRepresentation() {
            if k.hasPrefix("NS") || k.hasPrefix("Apple") || k.hasPrefix("AK") { continue }
            if UserDefaults.standard.object(forKey: k) == nil {
                UserDefaults.standard.set(v, forKey: k)
            }
        }
        lcUpdLog("prefs migrated from site.leleleling.cleaner")
    }

    // MARK: - URL scheme（快捷指令 / Siri / 外部调用）

    func application(_ application: NSApplication, open urls: [URL]) {
        for u in urls {
            // 双击 / 拖到图标上的 .lsfp 走内置查看器
            if u.isFileURL, u.pathExtension.lowercased() == "lsfp" {
                ViewerWindowController.open(path: u.path)
                continue
            }
            handleURL(u)
        }
    }

    private func handleURL(_ url: URL) {
        guard url.scheme?.lowercased() == "lelelecleaner" else { return }
        let action = (url.host ?? "").lowercased()
        let parts = url.pathComponents.filter { $0 != "/" }
        switch action {
        case "clean":
            openClean()
        case "scan":
            openWindow()
            NotificationCenter.default.post(name: Notification.Name("lc.startScan"), object: nil)
        case "quick":
            NotificationCenter.default.post(name: Notification.Name("lc.quickPanel"), object: nil)
        case "view":
            // lelelecleaner://view?path=/xxx/a.lsfp
            if let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "path" })?.value, !q.isEmpty {
                ViewerWindowController.open(path: q)
            } else if let p = parts.first {
                ViewerWindowController.open(path: p.removingPercentEncoding ?? p)
            }
        case "ai":
            openWindow()
            NotificationCenter.default.post(name: Notification.Name("lc.openAI"), object: nil)
        case "page":
            openWindow()
            if let p = parts.first {
                NotificationCenter.default.post(name: Notification.Name("lc.openPage"), object: p)
            }
        default:
            openWindow()
        }
    }

    /// 把 SwiftUI Settings 场景恢复出来的空窗口、以及任何非本次运行创建的杂窗关掉
    private func closeStrayWindows() {
        for win in NSApp.windows {
            if let mine = window, win === mine { continue }
            if win is NSPanel { continue }                        // 快清浮层 / 小了面板
            if win.className.contains("NSStatusBarWindow") { continue }
            let t = win.title
            let looksLikeSettings = t.contains("Settings") || t.contains("设置") || t.contains("Preferences") || t.contains("偏好设置")
            let isBlankAppKit = win.className == "AppKitWindow" && (win.contentView?.subviews.isEmpty ?? true)
            if looksLikeSettings || isBlankAppKit {
                win.orderOut(nil)
                win.close()
            }
        }
    }

    /// 1.5.7：退出时如果后台已经下好新版本，就趁进程退干净之后把文件换掉。
    /// 下次用户自己打开 App 就是新版，中途不弹窗、不需要他点「重启」。
    func applicationWillTerminate(_ notification: Notification) {
        Updater.swapOnQuitIfNeeded()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 有菜单栏图标或悬浮球时关窗不退，随时能叫回来
        let ballOn = UserDefaults.standard.object(forKey: "lc.ball") as? Bool ?? true
        let menuBarOn = ProcessInfo.processInfo.environment["LEL_NOMENUBAR"] != "1"
        return !(ballOn || menuBarOn)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { window?.makeKeyAndOrderFront(nil) }
        return true
    }
}
