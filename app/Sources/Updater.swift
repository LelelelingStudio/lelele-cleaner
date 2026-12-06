import Foundation
import AppKit

/// 一条功能变更（网站 changelog.json 里的一条）
struct UpdateNote: Identifiable, Equatable {
    let id: String
    let version: String
    let zh: String
    let en: String
    let removed: Bool

    var text: String { L.lang == "zh" ? zh : en }
}

/// 一个可下载的安装包（网站 update.json 里 builds 的一条）
struct ArchBuild: Identifiable, Equatable {
    /// universal / arm64 / x86_64
    let arch: String
    let name: String
    let url: URL
    let size: Int64
    /// 最低系统版本，如 "12.0"；空 = 不限制
    let minOS: String
    /// 1.6.2：DMG 的 SHA-256 与 Ed25519 签名（update.json 提供）
    var sha256: String = ""
    var sig: String = ""

    var id: String { arch }

    var title: String {
        switch arch {
        case "arm64": return t("build.arm64")
        case "x86_64": return t("build.x86_64")
        default: return t("build.universal")
        }
    }

    /// 这台机器能不能装
    var fitsThisMac: Bool { Machine.meets(minOS) }
}

/// 机器环境：决定该给用户哪一个包
enum Machine {
    static var isAppleSilicon: Bool {
        var v: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.optional.arm64", &v, &size, nil, 0) == 0 { return v == 1 }
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    /// 当前进程是否跑在 Rosetta 翻译层里
    static var isRosetta: Bool {
        var v: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("sysctl.proc_translated", &v, &size, nil, 0) == 0 else { return false }
        return v == 1
    }

    /// 本机原生架构
    static var arch: String { isAppleSilicon ? "arm64" : "x86_64" }

    static var osParts: (Int, Int) {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return (v.majorVersion, v.minorVersion)
    }

    static var osText: String { "\(osParts.0).\(osParts.1)" }

    /// 芯片名：Apple M 系列取 "Apple M2"，Intel 取精简后的型号
    static var chipName: String {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else {
            return isAppleSilicon ? "Apple Silicon" : "Intel"
        }
        var buf = [CChar](repeating: 0, count: size + 1)
        if sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0) == 0 {
            let raw = String(cString: buf).trimmingCharacters(in: .whitespaces)
            if !raw.isEmpty {
                // "Intel(R) Core(TM) i7-7700HQ CPU @ 2.80GHz" → "Intel i7-7700HQ"
                if raw.hasPrefix("Intel") {
                    let parts = raw.replacingOccurrences(of: "(R)", with: "")
                        .replacingOccurrences(of: "(TM)", with: "")
                        .replacingOccurrences(of: "CPU", with: "")
                        .replacingOccurrences(of: "@", with: " ")
                        .split(separator: " ")
                        .map(String.init)
                        .filter { !$0.isEmpty }
                    return parts.count > 1 ? "Intel " + parts[1] : "Intel"
                }
                return raw
            }
        }
        return isAppleSilicon ? "Apple Silicon" : "Intel"
    }

    /// 弹窗顶上那行「这台机器是什么」
    static var summary: String {
        var parts = [chipName, "macOS \(osText)"]
        if isRosetta { parts.append("Rosetta") }
        return parts.joined(separator: " · ")
    }

    /// 本机系统版本是否 ≥ 需求版本
    static func meets(_ minOS: String) -> Bool {
        if minOS.isEmpty { return true }
        let need = minOS.split(separator: ".").map { Int($0) ?? 0 }
        let have = [osParts.0, osParts.1]
        for i in 0..<max(need.count, have.count) {
            let n = i < need.count ? need[i] : 0
            let h = i < have.count ? have[i] : 0
            if h != n { return h > n }
        }
        return true
    }
}

/// 无后端的更新检查：优先读网站 update.json（带架构清单），失败再退回 GitHub Releases。
/// 安装永远是「原地替换 /Applications 里的旧版」。
@MainActor
final class Updater: ObservableObject {
    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(version: String, notes: String, url: URL)
        case downloading
        case installing
        case installed(version: String)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var installedVersion = ""
    /// 当前版本 → 最新版本之间的功能差异（按 id 取最新一条，已删除的不列）
    @Published private(set) var notes: [UpdateNote] = []
    /// 这一版可选的安装包（现在 1 个，将来 3 个），由网站 update.json 决定
    @Published private(set) var builds: [ArchBuild] = []
    /// 用户当前选中的架构；默认是按机器自动推荐的那个
    @Published var selectedArch: String = ""
    @Published var showSheet = false
    /// 1.5.7：后台已经准备好的新版本号（空 = 没有）
    @Published private(set) var stagedVersion = ""
    /// 1.6.4：重启只允许发生一次。连点两次「重启」会起两个 shell、开两个新实例。
    private var isRestarting = false

    static let repo = "LelelelingStudio/lelele-cleaner"
    static let siteBase = "https://cleaner.leleleling.site/"
    static let apiURL = URL(string: "https://api.github.com/repos/LelelelingStudio/lelele-cleaner/releases/latest")!
    /// 网站上的功能清单（一条功能一个 id + 引入版本），升级弹窗据此算出「你这次多了哪些」
    static let changelogURL = URL(string: "https://cleaner.leleleling.site/changelog.json")!
    /// 网站上的安装包清单（哪个架构下哪个包）
    static let manifestURL = URL(string: "https://cleaner.leleleling.site/update.json")!

    let currentVersion: String =
        ProcessInfo.processInfo.environment["LEL_VER"]
        ?? (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0"

    private var autoChecked = false

    var hasUpdate: Bool { if case .available = phase { return true }; return false }
    var availableVersion: String {
        if case .available(let v, _, _) = phase { return v }
        return ""
    }

    /// 推荐给这台机器的包：同架构优先 → Universal → 第一个能装的
    var recommendedBuild: ArchBuild? { Self.pick(builds) }

    /// 用户实际选中的包（没选就是推荐的那个）
    var selectedBuild: ArchBuild? {
        if let b = builds.first(where: { $0.arch == selectedArch }) { return b }
        return recommendedBuild
    }

    /// 选中的包能不能装在这台机器上
    var selectionFits: Bool { selectedBuild?.fitsThisMac ?? false }

    func select(_ arch: String) { selectedArch = arch }

    /// 启动几秒后静默检查一次，不弹窗、不打扰
    func autoCheck() {
        guard !autoChecked else { return }
        autoChecked = true
        if ProcessInfo.processInfo.environment["LEL_NOUPDATE"] == "1" { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.phase == .idle else { return }
            self.check()
            // 1.5.7：查完就悄悄下载，等用户下次退出时替换 —— 不弹窗、不打断
            DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
                self?.stageSilently()
            }
        }
    }

    func check() {
        switch phase {
        case .checking, .downloading, .installing: return
        default: break
        }
        phase = .checking
        lcUpdLog("check start current=\(currentVersion) arch=\(Machine.arch) os=\(Machine.osText)")
        let current = currentVersion
        // 全放在后台线程同步拉取：清单很小，比 URLSession 回调在本 App 里更可靠
        DispatchQueue.global(qos: .utility).async {
            let manifest = Self.loadManifest()
            let release = Self.loadRelease()
            lcUpdLog("manifest=\(manifest == nil ? "nil" : "ok") release=\(release == nil ? "nil" : "ok")")

            // 版本号：清单和 Release 都有就取大的那个
            var latest = ""
            if let m = manifest, !m.version.isEmpty { latest = m.version }
            if let r = release, Self.isNewer(r.version, than: latest) { latest = r.version }
            guard !latest.isEmpty else {
                lcUpdLog("no version info")
                DispatchQueue.main.async { self.phase = .idle }
                return
            }

            let newer = Self.isNewer(latest, than: current)
            // 安装包列表：清单优先，没有就用 Release 里唯一那个 dmg（老格式兜底）
            var list: [ArchBuild] = manifest?.builds ?? []
            if list.isEmpty, let r = release, let u = URL(string: r.url) {
                list = [ArchBuild(arch: "universal", name: r.name, url: u,
                                  size: r.size, minOS: r.minOS)]
            }

            guard newer, let first = Self.pick(list) else {
                DispatchQueue.main.async {
                    self.builds = []
                    self.phase = .upToDate
                }
                return
            }

            let notes = release?.notes ?? ""
            DispatchQueue.main.async {
                self.builds = list
                self.selectedArch = first.arch
                self.phase = .available(version: latest, notes: notes, url: first.url)
            }

            // 1.5.7：全新安装的用户不该看到「你这次多了这些功能」——他本来就没有旧版本。
            // 第一次运行时记下版本号，之后才是真正的升级，才算 diff。
            let fresh = UserDefaults.standard.string(forKey: "lc.firstVersion") == nil
            if fresh { UserDefaults.standard.set(current, forKey: "lc.firstVersion") }
            let diff = fresh ? [] : Self.changelogDiff(from: current, to: latest)
            lcUpdLog("latest=\(latest) builds=\(list.map { $0.arch }.joined(separator: ",")) picked=\(first.arch) notes=\(diff.count)")
            if !diff.isEmpty {
                DispatchQueue.main.async { self.notes = diff }
            }
        }
    }

    /// 按机器挑默认包：同架构 → Universal → 第一个能装的
    nonisolated static func pick(_ list: [ArchBuild]) -> ArchBuild? {
        let usable = list.filter { $0.fitsThisMac }
        let pool = usable.isEmpty ? list : usable
        return pool.first { $0.arch == Machine.arch }
            ?? pool.first { $0.arch == "universal" }
            ?? pool.first
    }

    // MARK: - 清单

    struct Manifest {
        let version: String
        let builds: [ArchBuild]
    }

    /// 读网站 update.json；读不到就返回 nil（调用方退回 GitHub Release）
    nonisolated static func loadManifest() -> Manifest? {
        let url = ProcessInfo.processInfo.environment["LEL_UPDATE_JSON"].flatMap(URL.init(string:)) ?? manifestURL
        lcUpdLog("manifest url=\(url.absoluteString)")
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }

        let version = (obj["latest"] as? String) ?? ""
        let globalMinOS = (obj["minOS"] as? String) ?? ""
        let raw = (obj["builds"] as? [[String: Any]]) ?? []
        var builds: [ArchBuild] = []
        for it in raw {
            guard let arch = it["arch"] as? String else { continue }
            let name = (it["name"] as? String) ?? "LeleleCleaner.dmg"
            let rawURL = (it["url"] as? String) ?? ""
            guard let u = resolve(rawURL) else { continue }
            let size = (it["size"] as? NSNumber)?.int64Value ?? 0
            let minOS = (it["minOS"] as? String) ?? globalMinOS
            let sha = (it["sha256"] as? String) ?? ""
            let sg = (it["sig"] as? String) ?? ""
            builds.append(ArchBuild(arch: arch, name: name, url: u, size: size, minOS: minOS,
                                    sha256: sha, sig: sg))
        }
        guard !version.isEmpty, !builds.isEmpty else { return nil }
        return Manifest(version: version, builds: builds)
    }

    /// 相对路径按站点根拼，绝对路径原样用
    nonisolated static func resolve(_ s: String) -> URL? {
        if s.isEmpty { return nil }
        if s.hasPrefix("http://") || s.hasPrefix("https://") || s.hasPrefix("file://") {
            return URL(string: s)
        }
        if s.hasPrefix("/") {
            return URL(string: String(siteBase.dropLast()) + s)
        }
        return URL(string: siteBase + s)
    }

    // MARK: - Release 兜底

    struct Release {
        let version: String
        let notes: String
        let name: String
        let url: String
        let size: Int64
        let minOS: String
    }

    nonisolated static func loadRelease() -> Release? {
        guard let data = try? Data(contentsOf: apiURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = obj["tag_name"] as? String else { return nil }
        let ver = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let notes = (obj["body"] as? String) ?? ""
        let assets = (obj["assets"] as? [[String: Any]]) ?? []
        guard let dmg = assets.first(where: {
            (((($0["name"] as? String) ?? "").lowercased()).hasSuffix(".dmg"))
        }) else { return nil }
        return Release(version: ver, notes: notes,
                       name: (dmg["name"] as? String) ?? "LeleleCleaner.dmg",
                       url: (dmg["browser_download_url"] as? String) ?? "",
                       size: (dmg["size"] as? NSNumber)?.int64Value ?? 0,
                       minOS: "")
    }

    // MARK: - 下载安装

    func downloadAndInstall() {
        guard case .available(let ver, _, _) = phase,
              let build = selectedBuild, build.fitsThisMac else { return }
        phase = .downloading
        let url = build.url
        DispatchQueue.global(qos: .userInitiated).async {
            let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("LeleleCleaner-\(ver)-download.dmg")
            try? FileManager.default.removeItem(at: tmp)
            do {
                let data = try Data(contentsOf: url)
                try data.write(to: tmp)
            } catch {
                DispatchQueue.main.async { self.phase = .failed(error.localizedDescription) }
                return
            }
            DispatchQueue.main.async { self.phase = .installing }
            let err = Self.install(dmgAt: tmp, version: ver, sha256: build.sha256, sig: build.sig)
            DispatchQueue.main.async {
                if let err {
                    self.phase = .failed(err)
                } else {
                    self.installedVersion = ver
                    self.phase = .installed(version: ver)
                }
            }
        }
    }

    /// 用下载好的 DMG 在原地替换 /Applications 里的旧版（不新建第二个 App）
    nonisolated private static func install(dmgAt tmp: URL, version: String,
                                            sha256: String = "", sig: String = "") -> String? {
        // 1.6.2：先校验，再挂载。校验不过不安装、不降级、不绕过。
        // 1.6.3（安全评审 #1）：校验改为无条件执行。此前写成 `if !sha256.isEmpty || !sig.isEmpty`，
        // 等于把「要不要校验」交给清单自己决定——把 update.json 里的 sha256/sig 删掉就整段跳过，
        // 属于 fail-open。现在缺字段直接拒绝，任何下载都必须过哈希 + 签名两关。
        let chk = UpdateIntegrity.check(file: tmp.path, expectedSHA: sha256, signature: sig)
        if !chk.ok { return chk.reason }
        let fm = FileManager.default
        // 1.5.7：不再往 ~/Downloads 里丢安装包，统一放自己的 updates 目录，用完即删
        let updates = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/LeleleCleaner/updates", isDirectory: true)
        try? fm.createDirectory(at: updates, withIntermediateDirectories: true)
        let dmg = updates.appendingPathComponent("LeleleCleaner-\(version).dmg")
        try? fm.removeItem(at: dmg)
        do { try fm.copyItem(at: tmp, to: dmg) } catch {
            return error.localizedDescription
        }
        defer { try? fm.removeItem(at: dmg) }   // 装完就删，不留垃圾
        
        // 挂载
        let mnt = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("lclean-mnt-\(getpid())")
        try? fm.createDirectory(at: mnt, withIntermediateDirectories: true)
        _ = Shell.run("/usr/bin/hdiutil",
                      ["attach", "-nobrowse", "-noautoopen", "-quiet",
                       "-mountpoint", mnt.path, dmg.path])

        defer {
            Shell.run("/usr/bin/hdiutil", ["detach", mnt.path, "-quiet", "-force"])
        }

        guard let items = try? fm.contentsOfDirectory(at: mnt, includingPropertiesForKeys: nil),
              let src = items.first(where: { $0.pathExtension == "app" }) else {
            DispatchQueue.main.async { NSWorkspace.shared.open(dmg) }
            return L.s("update.manualHint")
        }

        // 目标路径：如果当前就是从 /Applications 里运行的，就替换它自己；否则统一放 /Applications/LeleleCleaner.app
        let running = Bundle.main.bundleURL
        let dest: URL
        if running.path.hasPrefix("/Applications/") {
            dest = running
        } else {
            dest = URL(fileURLWithPath: "/Applications/LeleleCleaner.app")
        }

        // 先整份复制到同目录临时名（不碰旧版），复制成功再换，任何一步失败都保住旧版
        let staged = dest.deletingLastPathComponent()
            .appendingPathComponent(".\(dest.lastPathComponent).new")
        try? fm.removeItem(at: staged)
        _ = Shell.run("/usr/bin/ditto", [src.path, staged.path])
        guard fm.fileExists(atPath: staged.path) else {
            try? fm.removeItem(at: staged)
            DispatchQueue.main.async { NSWorkspace.shared.open(dmg) }
            return L.s("update.manualHint")
        }

        // 1.6.3（安全评审 #2）：不再对下载来的 App 重新签名。
        // 能走到这里说明 DMG 已通过 sha256 + Ed25519 双验（见 install 开头），
        // 包内 App 是 build.sh 用固定身份签好的；用 --deep 再签一遍既废弃又破坏原签名链。
        // 隔离属性只对这个「已验签」的副本摘掉，否则换上去会弹「无法验证开发者」。
        Shell.run("/usr/bin/xattr", ["-d", "com.apple.quarantine", staged.path])

        // 换：旧版进废纸篓，新副本落回同一个路径（Dock 固定项、Launchpad 图标都跟着原路径走）
        // 1.5.4：不再「自己替换自己」。运行中的 .app 被换掉会让 Dock 图标变成幽灵、
        // 旧窗口关不掉、权限因为新旧签名不一致被重置。这里只留好新副本，
        // 真正的替换交给 restart() 的脚本：等本进程退出之后再换。
        UserDefaults.standard.set(staged.path, forKey: "lc.stagedUpdate")
        UserDefaults.standard.set(version, forKey: "lc.stagedVersion")
        return nil
    }

    /// 1.5.7：后台悄悄把新版本准备好（不弹窗、不打断）。
    /// 下载 + 展开都在后台线程，结束后只留一个「已就绪」标记；真正的替换发生在退出时。
    func stageSilently() {
        guard case .available(let ver, _, _) = phase,
              let build = selectedBuild, build.fitsThisMac,
              UserDefaults.standard.string(forKey: "lc.stagedVersion") != ver,
              ProcessInfo.processInfo.environment["LEL_NOAUTOUPD"] != "1" else { return }
        let url = build.url
        DispatchQueue.global(qos: .background).async {
            let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("LeleleCleaner-\(ver)-auto.dmg")
            try? FileManager.default.removeItem(at: tmp)
            guard let data = try? Data(contentsOf: url) else { return }
            guard (try? data.write(to: tmp)) != nil else { return }
            _ = Self.install(dmgAt: tmp, version: ver, sha256: build.sha256, sig: build.sig)
            try? FileManager.default.removeItem(at: tmp)
            DispatchQueue.main.async { self.stagedVersion = ver }
        }
    }

    /// 退出时替换：App 已经退干净后再动文件，Dock 图标和权限都不会出问题。
    /// 不自动拉起 —— 用户是主动退出的，下次他自己打开就是新版。
    nonisolated static func swapOnQuitIfNeeded() {
        guard let staged = UserDefaults.standard.string(forKey: "lc.stagedUpdate"), !staged.isEmpty,
              FileManager.default.fileExists(atPath: staged) else { return }
        let dest = URL(fileURLWithPath: "/Applications/LeleleCleaner.app")
        guard FileManager.default.fileExists(atPath: dest.path) else { return }
        UserDefaults.standard.set("", forKey: "lc.stagedUpdate")

        let trashDest = "$HOME/.Trash/deleted by LeleleCleaner/Updates"
        let exe = dest.path + "/Contents/MacOS/LeleleCleaner"
        // 1.6.4：与 restart() 同口径——先等进程真的退干净再动文件；
        // 并且不再 xattr -dr（只去 quarantine 这一个属性，不整棵子树强摘）。
        let script = """
        i=0
        while [ $i -lt 40 ]; do
          pgrep -f '^\(exe)' >/dev/null 2>&1 || break
          sleep 0.2
          i=$((i+1))
        done
        mkdir -p "\(trashDest)"
        if [ -e '\(dest.path)' ]; then
          mv '\(dest.path)' "\(trashDest)/LeleleCleaner-更新前-$(date +%s).app" || exit 1
        fi
        mv '\(staged)' '\(dest.path)'
        xattr -d com.apple.quarantine '\(dest.path)' 2>/dev/null
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f '\(dest.path)' 2>/dev/null
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script]
        try? p.run()
    }

    /// 清掉 /Applications 里同一个 bundle id 的多余副本（只动我们自己，且进废纸篓）
    nonisolated private static func removeStrayCopies(keep: URL) {
        let fm = FileManager.default
        let mine = (Bundle.main.infoDictionary?["CFBundleIdentifier"] as? String) ?? "com.leleleling.cleaner"
        // 老版本用过 site.leleleling.cleaner，一起当自己人清掉
        let legacy = "site.leleleling.cleaner"
        guard let items = try? fm.contentsOfDirectory(at: URL(fileURLWithPath: "/Applications"),
                                                      includingPropertiesForKeys: nil) else { return }
        for it in items where it.pathExtension == "app" && it.path != keep.path {
            let plist = it.appendingPathComponent("Contents/Info.plist")
            let bid = (NSDictionary(contentsOf: plist)?["CFBundleIdentifier"] as? String) ?? ""
            if bid == mine || bid == legacy {
                var trashed: NSURL?
                try? fm.trashItem(at: it, resultingItemURL: &trashed)
            }
        }
    }

    /// 重启：先把自己关掉，再由 shell 拉起新版本 —— 跟豆包客户端一样「关掉再打开就是新版」
    func restart() {
        // 1.6.4：幂等。第二次点击直接忽略，否则会起第二个 shell 脚本、开出第二个窗口。
        if isRestarting { return }
        isRestarting = true
        phase = .installing

        let dest = URL(fileURLWithPath: "/Applications/LeleleCleaner.app")
        let target = FileManager.default.fileExists(atPath: dest.path) ? dest : Bundle.main.bundleURL
        let exe = target.path + "/Contents/MacOS/LeleleCleaner"

        // 标记「我正在为更新重启」，新进程看到它就不要再触发单实例保护
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "lc.restartingAt")

        let staged = UserDefaults.standard.string(forKey: "lc.stagedUpdate") ?? ""
        UserDefaults.standard.set("", forKey: "lc.stagedUpdate")

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        if !staged.isEmpty, FileManager.default.fileExists(atPath: staged) {
            // 1.5.4：先退出、后替换。
            // 1.6.4：不再靠「sleep 1.5 猜它退没退」——之前旧进程只要退得慢一点，
            // 就会变成「bundle 被搬走、界面还留在屏幕上」的幽灵进程。
            // 现在显式等它真的消失（最多 10 秒），等不到才强杀，再换文件。
            let trashDest = "$HOME/.Trash/deleted by LeleleCleaner/Updates"
            let script = """
            i=0
            while [ $i -lt 50 ]; do
              pgrep -f '^\(exe)' >/dev/null 2>&1 || break
              sleep 0.2
              i=$((i+1))
            done
            if pgrep -f '^\(exe)' >/dev/null 2>&1; then
              pkill -f '^\(exe)' 2>/dev/null
              sleep 0.8
            fi
            sleep 0.3
            mkdir -p "\(trashDest)"
            if [ -d '\(target.path)' ]; then
              if ! mv '\(target.path)' "\(trashDest)/LeleleCleaner-更新前-$(date +%s).app"; then
                echo "swap: move old app to Trash failed, aborting" >> "$HOME/Library/Logs/LeleleCleaner/updates.log"
                exit 1
              fi
            fi
            mv '\(staged)' '\(target.path)'
            /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f '\(target.path)' 2>/dev/null
            open '\(target.path)'
            """
            p.arguments = ["-c", script]
        } else {
            p.arguments = ["-c", "sleep 0.6; open '\(target.path)'"]
        }
        try? p.run()

        // 立刻关掉所有窗口并退出，旧界面不会留在屏幕上。
        // 兜底：NSApp.terminate 如果被某个 sheet / 动画卡住，2.5 秒后强制退出，
        // 保证「关不掉的旧窗口」这类情况不可能发生。
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 2.5)
            exit(0)
        }
        NSApp.terminate(nil)
    }

    /// 拉网站上的 changelog.json，算出「当前版本 < 版本 ≤ 最新版本」的功能，
    /// 同 id 只保留最新的那条；最新那条标了 removed 的就不显示（加了又删的功能不会骗人）。
    nonisolated static func changelogDiff(from current: String, to latest: String) -> [UpdateNote] {
        let url = ProcessInfo.processInfo.environment["LEL_CHANGELOG"].flatMap(URL.init(string:)) ?? changelogURL
        let payload = try? Data(contentsOf: url)
        return parseDiff(payload, from: current, to: latest)
    }

    nonisolated static func parseDiff(_ data: Data?, from current: String, to latest: String) -> [UpdateNote] {
        lcUpdLog("changelog bytes=\(data?.count ?? -1)")
        guard let data,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = obj["items"] as? [[String: Any]] else { return [] }

        var best: [String: UpdateNote] = [:]
        for it in items {
            guard let id = it["id"] as? String, let v = it["v"] as? String else { continue }
            guard isNewer(v, than: current), !isNewer(v, than: latest) else { continue }
            let note = UpdateNote(id: id, version: v,
                                  zh: (it["zh"] as? String) ?? "",
                                  en: (it["en"] as? String) ?? "",
                                  removed: (it["removed"] as? Bool) ?? false)
            if let exist = best[id], !isNewer(v, than: exist.version) { continue }
            best[id] = note
        }
        return best.values
            .filter { !$0.removed && !($0.zh.isEmpty && $0.en.isEmpty) }
            .sorted { isNewer($0.version, than: $1.version) }
    }

    /// 语义化版本比较：1.10 > 1.9
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            s.split(separator: ".").map { Int($0.prefix(while: { $0.isNumber })) ?? 0 }
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0
            let r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }
}

/// 更新流程调试日志（只有 LEL_DEBUG=1 才写）
func lcUpdLog(_ line: String) {
    guard ProcessInfo.processInfo.environment["LEL_DEBUG"] == "1" else { return }
    let path = "/tmp/lc_updater.log"
    let text = "[\(Date())] \(line)\n"
    if let h = FileHandle(forWritingAtPath: path) {
        h.seekToEndOfFile(); h.write(text.data(using: .utf8)!); h.closeFile()
    } else {
        try? text.write(toFile: path, atomically: true, encoding: .utf8)
    }
}
