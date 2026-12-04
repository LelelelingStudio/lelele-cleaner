import SwiftUI
import Foundation

// MARK: - 卸载残留（深度）：按「主人」归组

struct LeftoverItem: Identifiable, Hashable {
    var path: String
    var area: String
    var size: Int64
    var id: String { path }
}

struct LeftoverGroup: Identifiable {
    var key: String          // 反查出来的 bundle/owner 标识
    var label: String        // 给人看的名字
    var items: [LeftoverItem]
    var total: Int64 { items.reduce(0) { $0 + $1.size } }
    var id: String { key }
    var areas: [String] { Array(Set(items.map { $0.area })).sorted() }
}

enum LeftoverScanner {
    private static let home = NSHomeDirectory()

    /// 这些不算「主人跑了」，系统自己要用的
    private static let sysSkip = ["com.apple.", "com.microsoft.autoupdate", "com.google.keystone",
                                 "com.leleleling.", "org.swift.", "org.codesignature", "com.apple"]

    private static let areas: [(String, String, String?) ] = [
        ("Application Support", "\(home)/Library/Application Support", nil),
        ("Caches", "\(home)/Library/Caches", nil),
        ("Containers", "\(home)/Library/Containers", nil),
        ("Group Containers", "\(home)/Library/Group Containers", nil),
        ("Saved Application State", "\(home)/Library/Saved Application State", ".savedState"),
        ("Preferences", "\(home)/Library/Preferences", ".plist"),
        ("HTTPStorages", "\(home)/Library/HTTPStorages", nil),
        ("WebKit", "\(home)/Library/WebKit", nil),
        ("Logs", "\(home)/Library/Logs", nil),
        ("LaunchAgents", "\(home)/Library/LaunchAgents", ".plist")
    ]

    /// 已安装 App 的标识与名字。
    /// 只读 Info.plist，不量体积——Scanner.appsList 会给每个 App 算一遍大小，太慢。
    private static func installed() -> (ids: Set<String>, names: Set<String>) {
        var ids = Set<String>(), names = Set<String>()
        let roots = ["/Applications", home + "/Applications",
                     "/System/Applications", "/System/Applications/Utilities",
                     "/Applications/Utilities"]
        for root in roots {
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: root) else { continue }
            for e in entries {
                var appPath = root + "/" + e
                if !e.hasSuffix(".app") {
                    // /Applications/Chrome Apps.localized 这类二级目录
                    if let subs = try? FileManager.default.contentsOfDirectory(atPath: appPath) {
                        for s2 in subs where s2.hasSuffix(".app") {
                            let d = appPath + "/" + s2
                            collect(d, &ids, &names)
                        }
                    }
                    continue
                }
                collect(appPath, &ids, &names)
            }
        }
        return (ids, names)
    }

    private static func collect(_ path: String, _ ids: inout Set<String>, _ names: inout Set<String>) {
        let base = (path as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")
        names.insert(base.lowercased())
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path + "/Contents/Info.plist")),
              let d = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return }
        if let b = d["CFBundleIdentifier"] as? String, !b.isEmpty { ids.insert(b.lowercased()) }
        if let n = d["CFBundleDisplayName"] as? String { names.insert(n.lowercased()) }
        if let n = d["CFBundleName"] as? String { names.insert(n.lowercased()) }
    }

    /// 从目录名/文件名里猜出主人标识：去掉 .plist / .savedState，保留反域名
    private static func ownerKey(_ entry: String, suffix: String?) -> (key: String, label: String)? {
        var e = entry
        if let s = suffix, e.hasSuffix(s) { e = String(e.dropLast(s.count)) }
        if e.hasPrefix(".") || e.isEmpty { return nil }
        let lower = e.lowercased()
        if sysSkip.contains(where: { lower.hasPrefix($0) }) { return nil }
        // 形如 com.vendor.app 的直接当 key；否则用名字当 key
        let looksBundle = lower.contains(".") && !lower.contains(" ") &&
                          lower.split(separator: ".").count >= 2
        return (looksBundle ? lower : lower, e)
    }

    /// 主人还在不在：bundle id 命中已装 App，或名字命中已装 App，都算还在
    private static func stillInstalled(key: String, label: String,
                                       ids: Set<String>, names: Set<String>) -> Bool {
        if ids.contains(key) { return true }
        let n = label.lowercased()
            .replacingOccurrences(of: ".plist", with: "")
            .replacingOccurrences(of: ".savedstate", with: "")
        if names.contains(n) { return true }
        // com.vendor.app 里最后一段通常就是 App 名
        let tail = key.split(separator: ".").last.map(String.init) ?? key
        if tail.count >= 3, names.contains(tail) { return true }
        for name in names where name.count >= 4 && key.contains(name) { return true }
        return false
    }

    static func scan(token: CancelToken? = nil) -> [LeftoverGroup] {
        let (ids, names) = installed()
        var cands: [(path: String, key: String, label: String, area: String, isDir: Bool)] = []

        for (area, base, suffix) in areas {
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: base) else { continue }
            for e in entries {
                if token?.isCancelled == true { return [] }
                guard let (key, label) = ownerKey(e, suffix: suffix) else { continue }
                if stillInstalled(key: key, label: label, ids: ids, names: names) { continue }
                let p = base + "/" + e
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir) else { continue }
                cands.append((p, key, label, area, isDir.boolValue))
            }
        }

        // 一次 du 批量拿目录体积，比逐个 du 快一个数量级
        let dirs = cands.filter { $0.isDir }.map { $0.path }
        let sizes = QuickScanner.sizes(dirs)

        var buckets: [String: (label: String, items: [LeftoverItem])] = [:]
        for c in cands {
            let size = c.isDir ? (sizes[c.path] ?? 0) : fileSize(c.path)
            if size < 16 * 1024 { continue }
            var b = buckets[c.key] ?? (label: c.label, items: [])
            b.items.append(LeftoverItem(path: c.path, area: c.area, size: size))
            buckets[c.key] = b
        }

        return buckets.map { k, v in
            LeftoverGroup(key: k, label: v.label, items: v.items.sorted { $0.size > $1.size })
        }
        .filter { $0.total > 256 * 1024 }
        .sorted { $0.total > $1.total }
    }

    private static func fileSize(_ path: String) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[FileAttributeKey.size] as? NSNumber)?.int64Value ?? 0
    }
}

@MainActor
final class LeftoverModel: ObservableObject {
    @Published var groups: [LeftoverGroup] = []
    @Published var loading = false
    @Published var scanned = false
    @Published var done = ""
    @Published var pick: Set<String> = []

    func scan() {
        guard !loading else { return }
        loading = true; done = ""
        Task.detached(priority: .utility) {
            let g = LeftoverScanner.scan()
            await MainActor.run {
                self.groups = g
                self.loading = false
                self.scanned = true
                self.pick = []
            }
        }
    }

    var pickedItems: [LeftoverItem] {
        groups.filter { pick.contains($0.id) }.flatMap { $0.items }
    }
    var pickedSize: Int64 { pickedItems.reduce(0) { $0 + $1.size } }

    func trashPicked() {
        let items = pickedItems
        guard !items.isEmpty else { return }
        let n = Scanner.trashPaths(items.map { $0.path }, subfolder: "Leftovers")
        done = L.f("left.done", "\(n)")
        let gone = Set(items.map { $0.path })
        groups = groups.compactMap { g in
            var g2 = g
            g2.items = g.items.filter { !gone.contains($0.path) }
            return g2.items.isEmpty ? nil : g2
        }
        pick = []
    }
}

struct LeftoverPane: View {
    @ObservedObject var model: AppModel
    @StateObject private var lm = LeftoverModel()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(t("left.hint")).font(.system(size: 10)).foregroundStyle(.tertiary)
                Spacer()
                if lm.pickedSize > 0 {
                    Text(humanSize(lm.pickedSize))
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.accent)
                }
                Button(t("left.scan")) { lm.scan() }
                    .buttonStyle(.bordered).font(.system(size: 11)).disabled(lm.loading)
                Button(L.f("left.trash", humanSize(lm.pickedSize))) { lm.trashPicked() }
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
                    .font(.system(size: 11)).disabled(lm.pickedSize == 0)
            }
            .padding(.horizontal, 28).padding(.bottom, 8)

            if lm.loading {
                VStack(spacing: 10) {
                    Spacer(); ProgressView()
                    Text(t("left.scanning")).font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                }
            } else if lm.groups.isEmpty {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: lm.scanned ? "checkmark.seal" : "shippingbox")
                        .font(.system(size: 32)).foregroundStyle(Theme.safe.opacity(0.65))
                    Text(lm.scanned ? t("left.none") : t("left.idle"))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(lm.groups) { g in
                            Card {
                                HStack(alignment: .top, spacing: 8) {
                                    Toggle("", isOn: Binding(
                                        get: { lm.pick.contains(g.id) },
                                        set: { on in
                                            if on { lm.pick.insert(g.id) } else { lm.pick.remove(g.id) }
                                        }))
                                    .toggleStyle(.checkbox).labelsHidden()
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(g.label)
                                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                                .lineLimit(1)
                                            Text(g.areas.joined(separator: " · "))
                                                .font(.system(size: 9)).foregroundStyle(.tertiary)
                                        }
                                        ForEach(Array(g.items.prefix(4))) { it in
                                            Text(it.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                                .font(.system(size: 9.5)).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                        if g.items.count > 4 {
                                            Text("+\(g.items.count - 4)").font(.system(size: 9)).foregroundStyle(.tertiary)
                                        }
                                    }
                                    Spacer()
                                    Text(humanSize(g.total))
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(Theme.care)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 28).padding(.bottom, 20)
                }
            }

            if !lm.done.isEmpty {
                Text(lm.done).font(.system(size: 10)).foregroundStyle(Theme.safe)
                    .padding(.bottom, 8)
            }
        }
        .onAppear { if !lm.scanned && !lm.loading { lm.scan() } }
    }
}
