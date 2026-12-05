import SwiftUI
import AppKit

// MARK: - 残留项

struct Residue: Identifiable, Hashable, Sendable {
    var id: String { path }
    var path: String
    var size: Int64
    var area: String
}

// MARK: - 卸载扫描器

enum AppUninstaller {
    private static var home: String { NSHomeDirectory() }

    /// 应用根目录（递归两层，抓得到 Chrome Apps、Adobe 子目录之类的）
    private static let appRoots = [
        "/Applications",
        "\(home)/Applications",
        "/Applications/Utilities",
        "\(home)/Applications/Utilities",
    ]

    static func scanApps() -> [AppInfo] {
        let fm = FileManager.default
        var paths: [String] = []
        for root in appRoots {
            guard let es = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for e in es {
                let p = "\(root)/\(e)"
                if e.hasSuffix(".app") {
                    paths.append(p)
                } else if !e.hasPrefix(".") {
                    // 一级子目录里的 app（Chrome Apps.localized / 旧版安装器目录等）
                    if let subs = try? fm.contentsOfDirectory(atPath: p) {
                        for s in subs where s.hasSuffix(".app") { paths.append("\(p)/\(s)") }
                    }
                }
            }
        }
        var seen = Set<String>()
        paths = paths.filter { seen.insert($0).inserted }
        guard !paths.isEmpty else { return [] }

        var list: [AppInfo] = []
        for p in paths {
            var bid = ""
            if let d = try? Data(contentsOf: URL(fileURLWithPath: "\(p)/Contents/Info.plist")),
               let dict = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any] {
                bid = dict["CFBundleIdentifier"] as? String ?? ""
            }
            let name = ((p as NSString).lastPathComponent as NSString).deletingPathExtension
            list.append(AppInfo(path: p, name: name, size: Scanner.sizeOf(p), bundleID: bid))
        }
        return list.sorted { $0.size > $1.size }
    }

    private static func norm(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: ".", with: "")
            .replacingOccurrences(of: "the", with: "")
    }

    /// 生成匹配用的键：bundle id、名字、bundle id 末段
    private static func keys(of app: AppInfo) -> [String] {
        var k: [String] = []
        if !app.bundleID.isEmpty {
            k.append(app.bundleID.lowercased())
            if let last = app.bundleID.split(separator: ".").last, last.count >= 4 {
                k.append(String(last).lowercased())
            }
        }
        let n = norm(app.name)
        if n.count >= 3 { k.append(n) }
        return Array(Set(k))
    }

    private struct Area {
        var label: String
        var path: String
        /// 目录里的条目逐个匹配；false = 整个路径直接按名字匹配（比如单个 plist）
        var isDir: Bool = true
    }

    private static func areas() -> [Area] {
        var a: [Area] = []
        let uL = "\(home)/Library"
        for d in ["Application Support", "Caches", "Containers", "Group Containers",
                  "Application Scripts", "HTTPStorages", "WebKit", "Saved Application State",
                  "Logs", "LaunchAgents", "Cookies", "Preferences", "Services"] {
            a.append(Area(label: d, path: "\(uL)/\(d)"))
        }
        let sL = "/Library"
        for d in ["Application Support", "Caches", "Preferences", "LaunchAgents",
                  "LaunchDaemons", "PrivilegedHelperTools", "Logs"] {
            a.append(Area(label: t("uni.area.system") + " " + d, path: "\(sL)/\(d)"))
        }
        a.append(Area(label: ".config", path: "\(home)/.config"))
        return a
    }

    /// 边扫边回调：每找到一项就 onItem 一次（主线程），进度按目录数推进
    static func residues(of app: AppInfo,
                         onItem: @escaping (Residue) -> Void,
                         onProgress: @escaping (Double, String) -> Void,
                         token: CancelToken?) -> [Residue] {
        let keys = keys(of: app)
        guard !keys.isEmpty else { return [] }
        let fm = FileManager.default
        let list = areas()
        var out: [Residue] = []
        var seen = Set<String>()

        func hit(_ name: String) -> Bool {
            let low = name.lowercased()
            let n = norm(name.replacingOccurrences(of: ".plist", with: ""))
            for k in keys {
                if low.contains(k) { return true }
                if k.count >= 4 && n.contains(k) { return true }
            }
            return false
        }

        for (i, area) in list.enumerated() {
            if token?.isCancelled == true { break }
            onProgress(Double(i) / Double(list.count), area.label)
            guard let es = try? fm.contentsOfDirectory(atPath: area.path) else { continue }
            for e in es {
                if token?.isCancelled == true { break }
                guard hit(e) else { continue }
                let p = "\(area.path)/\(e)"
                guard seen.insert(p).inserted else { continue }
                let size = Scanner.sizeOf(p)
                let r = Residue(path: p, size: size, area: area.label)
                out.append(r)
                DispatchQueue.main.async { onItem(r) }
            }
        }
        onProgress(1, "")
        return out.sorted { $0.size > $1.size }
    }

    /// 删不掉的（/Applications 里属于 root 的 App）用管理员权限搬到废纸篓，仍然可恢复
    static func removeWithAuth(_ paths: [String], subfolder: String) -> Bool {
        guard !paths.isEmpty else { return true }
        let ts = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let dest = "\(home)/.Trash/deleted by LeleleCleaner/\(ts)_\(subfolder)"
        // 1.6.2（评审第 2 条）：移动失败就停手并记录，绝不回退成 root 永久删除。
        // 1.6.3（安全评审 #4）：脚本先落到 0700 的临时文件再执行，不再把整段命令拼进
        // AppleScript 字符串做二次解析（文件名里的引号、反斜杠、换行都能穿出去）。
        // 日志改用绝对路径：提权后 $HOME 是 /var/root，原来的 $HOME/... 会写进不存在的目录而丢失。
        let log = "\(home)/Library/Logs/LeleleCleaner/uninstall-failed.log"
        var cmds = ["#!/bin/sh", "set -u", "mkdir -p \(sq(dest))", "mkdir -p \(sq((log as NSString).deletingLastPathComponent))"]
        for p in paths {
            cmds.append("if [ -e \(sq(p)) ]; then mv \(sq(p)) \(sq(dest))/ || { echo \(sq(p)) >> \(sq(log)); exit 2; }; fi")
        }
        let script = cmds.joined(separator: "\n") + "\n"
        let scriptPath = NSTemporaryDirectory() + "lclean-uninstall-\(getpid()).sh"
        guard (try? script.write(toFile: scriptPath, atomically: true, encoding: .utf8)) != nil else { return false }
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptPath)
        defer { try? FileManager.default.removeItem(atPath: scriptPath) }

        var ok = false
        DispatchQueue.main.sync {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            // 只把「临时脚本路径」交给 AppleScript，用户文件名不再进这一层
            proc.arguments = ["-e", "do shell script \"/bin/sh \(scriptPath)\" with administrator privileges"]
            proc.standardError = FileHandle.nullDevice
            proc.standardOutput = FileHandle.nullDevice
            do {
                try proc.run()
                proc.waitUntilExit()
                ok = proc.terminationStatus == 0
            } catch { ok = false }
        }
        return ok
    }

    private static func sq(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

// MARK: - 卸载页

struct UninstallerPane: View {
    @ObservedObject var model: AppModel
    @State private var apps: [AppInfo] = []
    @State private var loading = false
    @State private var query = ""
    @State private var expanded: String? = nil
    @State private var residues: [Residue] = []
    @State private var selected: Set<String> = []
    @State private var scanning = false
    @State private var scanProgress: Double = 0
    @State private var scanPhase = ""
    @State private var token: CancelToken? = nil
    @State private var confirmApp: AppInfo? = nil
    @State private var deleting = false
    @State private var note: String? = nil

    private var filtered: [AppInfo] {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return apps }
        return apps.filter { $0.name.lowercased().contains(q) || $0.bundleID.lowercased().contains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(t("uni.hint")).font(.system(size: 10.5)).foregroundStyle(.tertiary)
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(.tertiary)
                    TextField(t("common.search"), text: $query)
                        .textFieldStyle(.plain).font(.system(size: 11)).frame(width: 130)
                }
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Capsule().fill(Color.primary.opacity(0.05)))

                Button {
                    load()
                } label: {
                    Label(t("common.refresh"), systemImage: "arrow.clockwise").font(.system(size: 11))
                }
                .buttonStyle(.bordered)
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 8)

            if let note {
                Text(note).font(.system(size: 10.5)).foregroundStyle(Theme.accent)
                    .padding(.horizontal, 28).padding(.bottom, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if loading {
                Spacer()
                ScanProgressBar(label: t("uni.loading"), progress: nil)
                    .padding(.horizontal, 60)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filtered) { app in
                            row(app)
                            Divider().opacity(0.3).padding(.leading, 46)
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
        }
        .onAppear { if apps.isEmpty { load() } }
        .alert(t("uni.confirm"), isPresented: Binding(
            get: { confirmApp != nil },
            set: { if !$0 { confirmApp = nil } }
        )) {
            Button(t("common.cancel"), role: .cancel) { confirmApp = nil }
            Button(scanning ? t("uni.deleteAnyway") : t("common.delete"), role: .destructive) {
                if let app = confirmApp { performDelete(app) }
                confirmApp = nil
            }
        } message: {
            Text(alertMessage)
        }
    }

    private var alertMessage: String {
        guard let app = confirmApp else { return "" }
        let picked = residues.filter { selected.contains($0.path) }
        let base = "\(app.name)\n\(t("uni.residueCount")): \(picked.count) · \(humanSize(picked.reduce(0) { $0 + $1.size }))"
        if scanning {
            return base + "\n\n" + t("uni.stillScanning")
        }
        return base + "\n\n" + t("uni.trashNote")
    }

    private func row(_ app: AppInfo) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                AppIcon(path: app.path)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    Text(app.bundleID.isEmpty ? app.path : app.bundleID)
                        .font(.system(size: 9.5)).foregroundStyle(.tertiary).lineLimit(1)
                }
                Spacer()
                Text(humanSize(app.size))
                    .font(.system(size: 12, design: .rounded)).foregroundStyle(.secondary)

                Button {
                    toggle(app)
                } label: {
                    Text(t("uni.residues") + (expanded == app.path ? " ▾" : " ▸"))
                        .font(.system(size: 10.5))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(t("tools.uninstall")) {
                    if expanded == app.path {
                        confirmApp = app
                    } else {
                        toggle(app)
                        confirmApp = app
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(Theme.risky)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .contentShape(Rectangle())
            .onTapGesture {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: app.path)])
            }

            if expanded == app.path {
                residueList(app)
            }
        }
    }

    private func residueList(_ app: AppInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if scanning {
                ScanProgressBar(label: t("uni.scanningResidues"),
                                detail: scanPhase,
                                progress: scanProgress,
                                onCancel: { token?.cancel() },
                                compact: true)
                    .padding(.trailing, 12)
            }

            HStack(spacing: 8) {
                Button(t("uni.scanAgain")) { startScan(app) }
                    .buttonStyle(.bordered).controlSize(.small)
                Button(t("uni.selectAll")) {
                    if selected.count == residues.count { selected = [] }
                    else { selected = Set(residues.map { $0.path }) }
                }
                .buttonStyle(.bordered).controlSize(.small)
                .disabled(residues.isEmpty)
                Text("\(residues.count) \(t("uni.items")) · \(humanSize(residues.reduce(0) { $0 + $1.size }))")
                    .font(.system(size: 10)).foregroundStyle(.tertiary)
                Spacer()
            }

            if residues.isEmpty && !scanning {
                Text(t("uni.noResidues")).font(.system(size: 10)).foregroundStyle(.tertiary)
            } else {
                ForEach(residues) { r in
                    HStack(spacing: 6) {
                        Toggle("", isOn: Binding(
                            get: { selected.contains(r.path) },
                            set: { v in
                                if v { selected.insert(r.path) } else { selected.remove(r.path) }
                            }
                        ))
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                        Text(r.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            .font(.system(size: 9.5)).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Text(r.area).font(.system(size: 8.5)).foregroundStyle(.tertiary)
                        Text(humanSize(r.size)).font(.system(size: 9.5, design: .rounded))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 46).padding(.trailing, 12).padding(.bottom, 10)
    }

    private func toggle(_ app: AppInfo) {
        if expanded == app.path {
            expanded = nil
            token?.cancel()
            residues = []; selected = []; scanning = false
        } else {
            expanded = app.path
            residues = []; selected = []
            startScan(app)
        }
    }

    private func startScan(_ app: AppInfo) {
        token?.cancel()
        let tk = CancelToken()
        token = tk
        scanning = true
        scanProgress = 0
        scanPhase = ""
        residues = []
        selected = []
        Task.detached(priority: .userInitiated) {
            let found = AppUninstaller.residues(of: app, onItem: { r in
                // 1.5.4：列表是 SwiftUI 正在渲染的状态，必须回主线程改
                DispatchQueue.main.async {
                    residues.append(r)
                    selected.insert(r.path)
                }
            }, onProgress: { p, phase in
                DispatchQueue.main.async {
                    scanProgress = p
                    scanPhase = phase
                }
            }, token: tk)
            await MainActor.run {
                if !tk.isCancelled {
                    residues = found
                    selected = Set(found.map { $0.path })
                }
                scanning = false
            }
        }
    }

    private func performDelete(_ app: AppInfo) {
        token?.cancel()
        deleting = true
        let picked = residues.filter { selected.contains($0.path) }.map { $0.path }
        let paths = [app.path] + picked
        Task.detached(priority: .userInitiated) {
            var okPaths: [String] = []
            var failed: [String] = []
            for p in paths {
                if Scanner.trashSingle(p, subfolder: t("trash.sub.uninstall")) { okPaths.append(p) }
                else { failed.append(p) }
            }
            var usedAuth = false
            if !failed.isEmpty {
                usedAuth = AppUninstaller.removeWithAuth(failed, subfolder: t("trash.sub.uninstall"))
                if usedAuth { failed = [] }
            }
            await MainActor.run {
                apps.removeAll { $0.path == app.path }
                expanded = nil
                residues = []; selected = []
                scanning = false
                deleting = false
                model.refreshVolume()
                note = failed.isEmpty
                    ? "\(app.name) · \(okPaths.count + (usedAuth ? paths.count - okPaths.count : 0)) \(t("uni.deleted"))"
                    : t("uni.deleteFailed")
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { note = nil }
            }
        }
    }

    private func load() {
        loading = true
        Task.detached(priority: .userInitiated) {
            let list = AppUninstaller.scanApps()
            await MainActor.run {
                apps = list
                loading = false
                if let target = ProcessInfo.processInfo.environment["LEL_UNI_EXPAND"],
                   let hit = list.first(where: { $0.name.lowercased().contains(target.lowercased()) }) {
                    toggle(hit)
                }
            }
        }
    }
}
