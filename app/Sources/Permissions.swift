import SwiftUI
import AppKit
import Photos
import UserNotifications
import ServiceManagement

// MARK: - 权限状态

enum PermState: Equatable {
    case granted
    case denied
    case unknown       // 还没问过
    case checking

    var title: String {
        switch self {
        case .granted: return t("perm.state.granted")
        case .denied: return t("perm.state.denied")
        case .unknown: return t("perm.state.unknown")
        case .checking: return t("perm.state.checking")
        }
    }

    var color: Color {
        switch self {
        case .granted: return Theme.safe
        case .denied: return Theme.risky
        case .unknown: return Color.secondary
        case .checking: return Theme.care
        }
    }
}

// MARK: - 权限中心数据

@MainActor
final class PermissionStore: ObservableObject {
    @Published var folders: PermState = .unknown
    @Published var fullDisk: PermState = .unknown
    @Published var photos: PermState = .unknown
    @Published var notifications: PermState = .unknown
    @Published var loginItem: PermState = .unknown
    @Published var automation: PermState = .unknown
    @Published var admin: PermState = .unknown
    @Published var busy = false

    private var home: String { NSHomeDirectory() }

    private var folderTargets: [String] {
        ["\(home)/Desktop", "\(home)/Documents", "\(home)/Downloads"]
    }

    /// 只读检查，不会弹窗
    func refreshQuietly() {
        fullDisk = checkFullDisk()
        photos = photosState()
        loginItem = loginState()
        notifications = .unknown
        refreshNotificationState()
    }

    /// 一次把「能弹窗的」全弹完：文件夹 → 照片 → 通知 → 管理员密码。
    /// 完全磁盘访问苹果只允许在系统设置里开，不在这里排队。
    func askAll() async {
        await requestFolders()
        requestPhotos()
        try? await Task.sleep(nanoseconds: 600_000_000)
        requestNotifications()
        try? await Task.sleep(nanoseconds: 600_000_000)
        requestAdmin()
        refreshQuietly()
    }

    // MARK: 文件与文件夹

    /// 主动触发一次访问，让系统把三个目录的授权弹窗一次性弹完
    func requestFolders() async {
        busy = true
        let targets = folderTargets
        let ok = await Task.detached(priority: .userInitiated) { () -> Int in
            var n = 0
            for p in targets {
                if (try? FileManager.default.contentsOfDirectory(atPath: p)) != nil { n += 1 }
            }
            return n
        }.value
        folders = ok == 0 ? .denied : (ok == targets.count ? .granted : .denied)
        busy = false
    }

    // MARK: 完全磁盘访问

    private func checkFullDisk() -> PermState {
        // 这几个目录都受 TCC 保护：没有 FDA 时读取会直接返回 nil，且不会弹窗
        let probes = [
            "\(home)/Library/Mail",
            "\(home)/Library/Safari",
            "\(home)/Library/Application Support/com.apple.TCC",
        ]
        for p in probes {
            if (try? FileManager.default.contentsOfDirectory(atPath: p)) != nil { return .granted }
        }
        return .denied
    }

    func recheckFullDisk() {
        fullDisk = checkFullDisk()
    }

    func openFullDiskSettings() {
        if !SettingsResolver.open("privacy", anchor: "Privacy_AllFiles") {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
        }
    }

    // MARK: 照片

    private func photosState() -> PermState {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized, .limited: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .unknown
        @unknown default: return .unknown
        }
    }

    func requestPhotos() {
        busy = true
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] _ in
            Task { @MainActor in
                self?.photos = self?.photosState() ?? .unknown
                self?.busy = false
            }
        }
    }

    // MARK: 通知

    func refreshNotificationState() {
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] s in
            let st: PermState
            switch s.authorizationStatus {
            case .authorized, .provisional, .ephemeral: st = .granted
            case .denied: st = .denied
            case .notDetermined: st = .unknown
            @unknown default: st = .unknown
            }
            Task { @MainActor in self?.notifications = st }
        }
    }

    func requestNotifications() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] _, _ in
            Task { @MainActor in self?.refreshNotificationState() }
        }
    }

    // MARK: 登录项（常驻）

    /// macOS 12 没有 SMAppService，退回自己写 LaunchAgent
    private var legacyAgentPath: String {
        NSHomeDirectory() + "/Library/LaunchAgents/com.leleleling.cleaner.login.plist"
    }

    /// 换 bundle id 之前注册的旧 LaunchAgent
    private var legacyAgentPaths: [String] {
        [NSHomeDirectory() + "/Library/LaunchAgents/site.leleleling.cleaner.login.plist"]
    }

    private func loginState() -> PermState {
        if #available(macOS 13.0, *) {
            switch SMAppService.mainApp.status {
            case .enabled: return .granted
            case .requiresApproval, .notRegistered, .notFound: return .unknown
            @unknown default: return .unknown
            }
        }
        return FileManager.default.fileExists(atPath: legacyAgentPath) ? .granted : .unknown
    }

    func toggleLoginItem() {
        if #available(macOS 13.0, *) {
            let svc = SMAppService.mainApp
            do {
                if svc.status == .enabled {
                    try svc.unregister()
                } else {
                    try svc.register()
                }
            } catch {
                // 注册失败一般是被系统策略拦下，让用户去设置里点
                SettingsResolver.open("login")
            }
        } else {
            toggleLegacyAgent()
        }
        loginItem = loginState()
    }

    @available(macOS, introduced: 10.0, obsoleted: 13.0)
    private func toggleLegacyAgent() {
        let fm = FileManager.default
        if fm.fileExists(atPath: legacyAgentPath) {
            _ = Shell.run("/bin/launchctl", ["unload", "-w", legacyAgentPath])
            try? fm.removeItem(atPath: legacyAgentPath)
            return
        }
        let exe = Bundle.main.bundlePath + "/Contents/MacOS/LeleleCleaner"
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>Label</key><string>com.leleleling.cleaner.login</string>
        <key>ProgramArguments</key><array><string>\(exe)</string><string>--background</string></array>
        <key>RunAtLoad</key><true/>
        <key>ProcessType</key><string>Interactive</string>
        </dict></plist>
        """
        let dir = NSHomeDirectory() + "/Library/LaunchAgents"
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? plist.write(toFile: legacyAgentPath, atomically: true, encoding: .utf8)
        _ = Shell.run("/bin/launchctl", ["load", "-w", legacyAgentPath])
    }

    // MARK: 管理员权限（原生密码弹窗）

    /// 用 osascript 的 with administrator privileges，弹出系统原生的「输入密码」框。
    /// 只在本次运行有效，不会把密码存到任何地方。
    func requestAdmin() {
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", "do shell script \"/usr/bin/true\" with administrator privileges"]
            p.standardError = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            var ok = false
            do {
                try p.run()
                p.waitUntilExit()
                ok = (p.terminationStatus == 0)
            } catch {
                ok = false
            }
            Task { @MainActor in
                self.admin = ok ? .granted : .denied
                self.busy = false
                UserDefaults.standard.set(ok, forKey: "lc.adminGranted")
            }
        }
    }

    // MARK: 控制访达（自动化）

    func requestAutomation() {
        busy = true
        let script = "tell application \"Finder\" to count windows"
        DispatchQueue.global(qos: .userInitiated).async {
            var err: NSDictionary? = nil
            let apple = NSAppleScript(source: script)
            _ = apple?.executeAndReturnError(&err)
            let ok = err == nil
            Task { @MainActor in
                self.automation = ok ? .granted : .denied
                self.busy = false
            }
        }
    }
}

// MARK: - 权限中心页

struct PermissionCenterView: View {
    @StateObject private var store = PermissionStore()
    @AppStorage("lc.permsAsked") private var permsAsked = false
    var onDone: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(
                title: t("perm.title"),
                subtitle: t("perm.subtitle"),
                trailing: AnyView(
                    HStack(spacing: 8) {
                        Button(t("perm.askAll")) {
                            Task { await store.askAll() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.accent)
                        .font(.system(size: 11))
                        Button(t("perm.recheck")) {
                            store.refreshQuietly()
                        }
                        .buttonStyle(.bordered)
                        .font(.system(size: 11))
                    }
                )
            )

            ScrollView {
                VStack(spacing: 10) {
                    introCard

                    row(id: "folders",
                        icon: "folder",
                        title: t("perm.folders"),
                        why: t("perm.folders.why"),
                        impact: t("perm.folders.impact"),
                        state: store.folders,
                        optional: false,
                        actionTitle: t("perm.folders.action")) {
                        Task { await store.requestFolders() }
                    }

                    row(id: "admin",
                        icon: "key",
                        title: t("perm.admin"),
                        why: t("perm.admin.why"),
                        impact: t("perm.admin.impact"),
                        state: store.admin,
                        optional: true,
                        actionTitle: t("perm.admin.action")) {
                        store.requestAdmin()
                    }

                    row(id: "fda",
                        icon: "lock.open",
                        title: t("perm.fda"),
                        why: t("perm.fda.why"),
                        impact: t("perm.fda.impact"),
                        state: store.fullDisk,
                        optional: true,
                        actionTitle: t("perm.fda.action")) {
                        store.openFullDiskSettings()
                        // 用户在设置里授权后回来，靠手动「重新检查」
                    }

                    row(id: "photos",
                        icon: "photo.on.rectangle",
                        title: t("perm.photos"),
                        why: t("perm.photos.why"),
                        impact: t("perm.photos.impact"),
                        state: store.photos,
                        optional: true,
                        actionTitle: t("perm.photos.action")) {
                        store.requestPhotos()
                    }

                    row(id: "notif",
                        icon: "bell",
                        title: t("perm.notif"),
                        why: t("perm.notif.why"),
                        impact: t("perm.notif.impact"),
                        state: store.notifications,
                        optional: true,
                        actionTitle: t("perm.notif.action")) {
                        store.requestNotifications()
                    }

                    row(id: "login",
                        icon: "power",
                        title: t("perm.login"),
                        why: t("perm.login.why"),
                        impact: t("perm.login.impact"),
                        state: store.loginItem,
                        optional: true,
                        actionTitle: t("perm.login.action")) {
                        store.toggleLoginItem()
                    }

                    row(id: "finder",
                        icon: "cursorarrow.rays",
                        title: t("perm.finder"),
                        why: t("perm.finder.why"),
                        impact: t("perm.finder.impact"),
                        state: store.automation,
                        optional: true,
                        actionTitle: t("perm.finder.action")) {
                        store.requestAutomation()
                    }

                    noAskCard
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 24)
            }

            footer
        }
        .onAppear { store.refreshQuietly() }
        // 从系统设置授权完切回来，状态自动刷新，不用再手动点「重新检查」
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.refreshQuietly()
        }
    }

    private var introCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 16))
                .foregroundStyle(Theme.accent)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(t("perm.intro.title")).font(.system(size: 12.5, weight: .semibold))
                Text(t("perm.intro.body")).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.accentSoft))
    }

    private var noAskCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "checkmark.seal")
                .font(.system(size: 15))
                .foregroundStyle(Theme.safe)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(t("perm.never.title")).font(.system(size: 12.5, weight: .semibold))
                Text(t("perm.never.body")).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.safe.opacity(0.10)))
    }

    private func row(id: String, icon: String, title: String, why: String, impact: String,
                     state: PermState, optional: Bool, actionTitle: String,
                     action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 22, height: 22)
                .foregroundStyle(state == .granted ? Theme.safe : Theme.accent)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(title).font(.system(size: 12.5, weight: .semibold))
                    if optional {
                        Text(t("perm.optional"))
                            .font(.system(size: 9.5, weight: .medium))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(Color.secondary.opacity(0.14)))
                            .foregroundStyle(.secondary)
                    }
                    badge(state)
                    Spacer(minLength: 0)
                }
                Text(why).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(impact).font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if state != .granted {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .font(.system(size: 11))
                    .disabled(store.busy)
            }
        }
        .padding(13)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.cardBG))
    }

    private func badge(_ s: PermState) -> some View {
        Text(s.title)
            .font(.system(size: 9.5, weight: .semibold))
            .padding(.horizontal, 6).padding(.vertical, 1.5)
            .background(Capsule().fill(s.color.opacity(0.14)))
            .foregroundStyle(s.color)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text(t("perm.footer.hint"))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Spacer()
            Button(t("perm.footer.done")) {
                permsAsked = true
                onDone?()
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .font(.system(size: 12, weight: .medium))
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 14)
        .background(.regularMaterial)
    }
}
