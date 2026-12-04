import SwiftUI
import AppKit

// MARK: - 存储空间（对齐系统设置「通用 › 储存空间」的分类）

struct StorageCategory: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var size: Int64
    var color: Color
    var paths: [String]
    var risk: Risk = .safe
    var hint: String = ""
}

enum StorageScan {
    private static var home: String { NSHomeDirectory() }

    static func defs() -> [StorageCategory] {
        [
            StorageCategory(name: t("st.apps"), size: 0, color: Color(red: 0.36, green: 0.62, blue: 0.86),
                            paths: ["/Applications", "\(home)/Applications"],
                            hint: "Applications"),
            StorageCategory(name: t("st.photos"), size: 0, color: Color(red: 0.95, green: 0.62, blue: 0.36),
                            paths: ["\(home)/Pictures"], hint: "Pictures"),
            StorageCategory(name: t("st.music"), size: 0, color: Color(red: 0.85, green: 0.35, blue: 0.55),
                            paths: ["\(home)/Music"], hint: "Music"),
            StorageCategory(name: t("st.movies"), size: 0, color: Color(red: 0.55, green: 0.45, blue: 0.85),
                            paths: ["\(home)/Movies"], hint: "Movies"),
            StorageCategory(name: t("st.mail"), size: 0, color: Color(red: 0.30, green: 0.68, blue: 0.60),
                            paths: ["\(home)/Library/Mail"], hint: "Mail"),
            StorageCategory(name: t("st.messages"), size: 0, color: Color(red: 0.40, green: 0.75, blue: 0.45),
                            paths: ["\(home)/Library/Messages"], hint: "Messages"),
            StorageCategory(name: t("st.docs"), size: 0, color: Color(red: 0.92, green: 0.78, blue: 0.32),
                            paths: ["\(home)/Documents"], hint: "Documents"),
            StorageCategory(name: t("st.desktop"), size: 0, color: Color(red: 0.60, green: 0.72, blue: 0.30),
                            paths: ["\(home)/Desktop"], hint: "Desktop"),
            StorageCategory(name: t("st.downloads"), size: 0, color: Color(red: 0.88, green: 0.45, blue: 0.30),
                            paths: ["\(home)/Downloads"], hint: "Downloads"),
            StorageCategory(name: t("st.dev"), size: 0, color: Color(red: 0.45, green: 0.55, blue: 0.70),
                            paths: ["\(home)/Library/Developer", "\(home)/.npm", "\(home)/.cargo", "\(home)/.cache"],
                            hint: "Developer"),
            StorageCategory(name: t("st.system"), size: 0, color: Color(red: 0.55, green: 0.58, blue: 0.62),
                            paths: ["\(home)/Library", "/Library", "/private/var/folders", "/System/Volumes/Data/private/var/db"],
                            hint: "System Data"),
        ]
    }

    static func duKB(_ path: String) -> Int64 {
        guard FileManager.default.fileExists(atPath: path) else { return 0 }
        let out = Shell.run("/usr/bin/du", ["-sk", path])
        guard let first = out.split(separator: "\n").first else { return 0 }
        let kb = first.split(separator: "\t").first.map(String.init) ?? ""
        return (Int64(kb.trimmingCharacters(in: .whitespaces)) ?? 0) * 1024
    }

    /// 并发量出各类别体积；每算完一类回调一次（用于逐个亮起来）
    static func scan(onOne: @escaping (Int, Int64) -> Void,
                     onProgress: @escaping (Int, Int) -> Void,
                     token: CancelToken?) -> [StorageCategory] {
        var list = defs()
        // 系统数据里别把已经单独算过的邮件 / 信息 / 开发者再算一遍
        let already = ["\(home)/Library/Mail", "\(home)/Library/Messages", "\(home)/Library/Developer"]
        let n = list.count
        var done = 0
        let lk = NSLock()
        DispatchQueue.concurrentPerform(iterations: n) { i in
            guard token?.isCancelled != true else { return }
            var total: Int64 = 0
            for p in list[i].paths { total += duKB(p) }
            if list[i].id == t("st.system") {
                for p in already { total -= duKB(p) }
                if total < 0 { total = 0 }
            }
            lk.lock()
            list[i].size = total
            done += 1
            let d = done
            lk.unlock()
            DispatchQueue.main.async {
                onOne(i, total)
                onProgress(d, n)
            }
        }
        return list
    }
}

// MARK: - 页面

struct StoragePane: View {
    @ObservedObject var model: AppModel
    @State private var cats: [StorageCategory] = StorageScan.defs()
    @State private var scanning = false
    @State private var done = 0
    @State private var token: CancelToken? = nil
    @State private var hasScanned = false

    private var used: Int64 { model.volume.used }
    private var total: Int64 { model.volume.total }
    private var sum: Int64 { cats.reduce(0) { $0 + $1.size } }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(t("st.title")).font(.system(size: 12.5, weight: .semibold))
                            Spacer()
                            if scanning {
                                Text("\(done)/\(cats.count)")
                                    .font(.system(size: 10, design: .rounded)).foregroundStyle(.tertiary)
                            }
                            Button(hasScanned ? t("st.rescan") : t("st.scan")) {
                                startScan()
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(scanning)
                        }

                        if scanning {
                            ScanProgressBar(label: t("st.scanning"),
                                            progress: Double(done) / Double(max(1, cats.count)),
                                            onCancel: { token?.cancel() }, compact: true)
                        }

                        // 分段条
                        GeometryReader { g in
                            HStack(spacing: 1.5) {
                                ForEach(cats) { c in
                                    if c.size > 0 {
                                        RoundedRectangle(cornerRadius: 2)
                                            .fill(c.color)
                                            .frame(width: max(1.5, g.size.width * (sum > 0 ? Double(c.size) / Double(max(sum, used)) : 0)))
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                        }
                        .frame(height: 14)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.05)))

                        HStack {
                            Text("\(humanSize(used)) / \(humanSize(total))")
                                .font(.system(size: 11, design: .rounded)).foregroundStyle(.secondary)
                            Spacer()
                            Text(t("st.free") + " " + humanSize(max(0, total - used)))
                                .font(.system(size: 11, design: .rounded)).foregroundStyle(Theme.accent)
                        }

                        if sum > 0 && used > 0 && sum < used {
                            Text(String(format: t("st.otherHint"), humanSize(used - sum)))
                                .font(.system(size: 10)).foregroundStyle(.tertiary)
                        }
                    }
                }

                Card {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(cats.enumerated()), id: \.element.id) { idx, c in
                            HStack(spacing: 9) {
                                RoundedRectangle(cornerRadius: 3).fill(c.color).frame(width: 9, height: 9)
                                Text(c.name).font(.system(size: 11.5))
                                Spacer()
                                Text(sum > 0 ? String(format: "%.0f%%", Double(c.size) / Double(max(sum, 1)) * 100) : "—")
                                    .font(.system(size: 9.5, design: .rounded)).foregroundStyle(.tertiary)
                                    .frame(width: 34, alignment: .trailing)
                                Text(humanSize(c.size)).font(.system(size: 11, design: .rounded))
                                    .foregroundStyle(.secondary).frame(width: 66, alignment: .trailing)
                                Button {
                                    if let first = c.paths.first {
                                        NSWorkspace.shared.open(URL(fileURLWithPath: first))
                                    }
                                } label: { Image(systemName: "folder").font(.system(size: 9.5)) }
                                    .buttonStyle(.plain).foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 6)
                            if idx < cats.count - 1 { Divider().opacity(0.25) }
                        }
                    }
                }

                Card {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(t("st.sysLink")).font(.system(size: 11.5, weight: .medium))
                            Text(t("st.sysLinkWhy")).font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(t("st.openSys")) { SettingsResolver.open("storage") }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .onAppear {
            model.refreshVolume()
            if !hasScanned && ProcessInfo.processInfo.environment["LEL_STORE_AUTO"] == "1" { startScan() }
        }
    }

    private func startScan() {
        token?.cancel()
        let tk = CancelToken()
        token = tk
        scanning = true
        hasScanned = true
        done = 0
        cats = StorageScan.defs()
        Task.detached(priority: .userInitiated) {
            let result = StorageScan.scan(onOne: { i, sz in
                // 1.5.4：UI 状态一律回主线程改，避免后台线程与 SwiftUI 渲染抢同一个数组
                DispatchQueue.main.async {
                    if i < cats.count { cats[i].size = sz }
                }
            }, onProgress: { d, n in
                DispatchQueue.main.async {
                    done = d
                }
            }, token: tk)
            await MainActor.run {
                if !tk.isCancelled { cats = result }
                scanning = false
            }
        }
    }
}
