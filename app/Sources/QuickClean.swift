import SwiftUI
import AppKit
import Combine

// MARK: - 快速清理的项

struct QuickItem: Identifiable, Hashable {
    let id: String
    let path: String
    let name: String
    let size: Int64
    /// 删掉会发生什么
    let note: String
}

struct QuickCategory: Identifiable, Hashable {
    let id: String
    let title: String
    let hint: String
    var items: [QuickItem]
    var on: Bool = true

    var size: Int64 { items.reduce(0) { $0 + $1.size } }
    var isEmpty: Bool { items.isEmpty }
}

// MARK: - 扫描器（不依赖主界面，自己跑自己的）

enum QuickScanner {
    static let fm = FileManager.default

    /// 一次 du 拿一批目录的体积（单目录逐个遍历太慢，快清面板等不起）
    static func sizes(_ paths: [String]) -> [String: Int64] {
        guard !paths.isEmpty else { return [:] }
        let out = Shell.run("/usr/bin/du", ["-sk"] + paths)
        var map: [String: Int64] = [:]
        for line in out.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard parts.count == 2, let kb = Int64(parts[0]) else { continue }
            map[parts[1]] = kb * 1024
        }
        return map
    }

    static func dirSize(_ path: String) -> Int64 { sizes([path])[path] ?? 0 }

    static func modDate(_ path: String) -> Date {
        ((try? fm.attributesOfItem(atPath: path))?[FileAttributeKey.modificationDate] as? Date) ?? Date()
    }

    /// 缓存：~/Library/Caches 下单个超过 30 MB、且 14 天没动过的子项
    static func cache() -> [QuickItem] {
        let root = NSHomeDirectory() + "/Library/Caches"
        guard let names = try? fm.contentsOfDirectory(atPath: root) else { return [] }
        let cutoff = Date().addingTimeInterval(-14 * 86400)
        let candidates = names.filter { !$0.hasPrefix("com.apple.") }
            .map { root + "/" + $0 }
            .filter { modDate($0) < cutoff }
        let map = sizes(candidates)
        var out: [QuickItem] = []
        for p in candidates {
            guard let sz = map[p], sz > 30 * 1024 * 1024 else { continue }
            out.append(QuickItem(id: "cache:" + p, path: p,
                                 name: (p as NSString).lastPathComponent, size: sz,
                                 note: L.s("quick.note.cache")))
        }
        return out.sorted { $0.size > $1.size }
    }

    /// 开发缓存：编译器产物、包管理器缓存、很久没动的 node_modules
    static func devCache() -> [QuickItem] {
        let home = NSHomeDirectory()
        var out: [QuickItem] = []
        let known: [(String, String, String)] = [
            (home + "/Library/Developer/Xcode/DerivedData", "DerivedData", "quick.note.derived"),
            (home + "/Library/Developer/Xcode/Archives", "Xcode Archives", "quick.note.archives"),
            (home + "/.npm/_cacache", "npm", "quick.note.npm"),
            (home + "/Library/Caches/Homebrew", "Homebrew", "quick.note.brew"),
            (home + "/.cache/pip", "pip", "quick.note.pip"),
            (home + "/Library/Caches/Yarn", "Yarn", "quick.note.yarn"),
            (home + "/Library/Caches/pnpm", "pnpm", "quick.note.pnpm")
        ]
        let existing = known.filter { fm.fileExists(atPath: $0.0) }
        let map = sizes(existing.map { $0.0 })
        for (p, name, note) in existing {
            guard let sz = map[p], sz > 20 * 1024 * 1024 else { continue }
            out.append(QuickItem(id: "dev:" + p, path: p, name: name, size: sz, note: L.s(note)))
        }
        return out.sorted { $0.size > $1.size }
    }

    /// 大文件：> 500 MB 且 90 天没打开
    static func bigFiles() -> [QuickItem] {
        let home = NSHomeDirectory()
        let roots = ["/Downloads", "/Desktop", "/Documents", "/Movies"].map { home + $0 }
        let cutoff = Date().addingTimeInterval(-90 * 86400)
        // 走 Spotlight，比遍历整棵目录树快两个数量级
        let out = Shell.run("/usr/bin/mdfind", ["-onlyin", home, "kMDItemFSSize > 524288000"])
        var items: [QuickItem] = []
        for full in out.split(separator: "\n").map(String.init) {
            guard roots.contains(where: { full.hasPrefix($0 + "/") }) else { continue }
            guard let a = try? fm.attributesOfItem(atPath: full),
                  (a[FileAttributeKey.type] as? FileAttributeType) == .typeRegular,
                  let n = a[FileAttributeKey.size] as? NSNumber else { continue }
            let date = (a[FileAttributeKey.modificationDate] as? Date) ?? Date()
            guard date < cutoff else { continue }
            items.append(QuickItem(id: "big:" + full, path: full,
                                   name: (full as NSString).lastPathComponent,
                                   size: n.int64Value, note: L.s("quick.note.big")))
            if items.count >= 30 { break }
        }
        return items.sorted { $0.size > $1.size }
    }

    /// 旧安装包：下载文件夹里 30 天前的 dmg/pkg/zip
    static func oldInstallers() -> [QuickItem] {
        let dir = NSHomeDirectory() + "/Downloads"
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return [] }
        var out: [QuickItem] = []
        for n in names {
            let ext = (n as NSString).pathExtension.lowercased()
            guard ["dmg", "pkg", "zip", "xip"].contains(ext) else { continue }
            let p = dir + "/" + n
            guard modDate(p) < cutoff else { continue }
            let sz = (((try? fm.attributesOfItem(atPath: p))?[FileAttributeKey.size] as? NSNumber)?.int64Value) ?? 0
            guard sz > 10 * 1024 * 1024 else { continue }
            out.append(QuickItem(id: "inst:" + p, path: p, name: n, size: sz,
                                 note: L.s("quick.note.installer")))
        }
        return out.sorted { $0.size > $1.size }
    }

    static func all() -> [QuickCategory] {
        [QuickCategory(id: "cache", title: L.s("quick.cat.cache"), hint: L.s("quick.hint.cache"), items: cache()),
         QuickCategory(id: "dev", title: L.s("quick.cat.dev"), hint: L.s("quick.hint.dev"), items: devCache()),
         QuickCategory(id: "big", title: L.s("quick.cat.big"), hint: L.s("quick.hint.big"), items: bigFiles()),
         QuickCategory(id: "inst", title: L.s("quick.cat.inst"), hint: L.s("quick.hint.inst"), items: oldInstallers())]
    }
}

// MARK: - 撤销台账

struct QuickUndoRecord: Codable {
    var date: Date
    var pairs: [[String]]   // [from, to]
}

enum QuickUndoStore {
    static var file: String {
        NSHomeDirectory() + "/Library/Application Support/LeleleCleaner/quick-undo.json"
    }

    static func save(_ r: QuickUndoRecord) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(r) {
            try? FileManager.default.createDirectory(
                atPath: (file as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true)
            try? d.write(to: URL(fileURLWithPath: file))
        }
    }

    static func load() -> QuickUndoRecord? {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: file)) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(QuickUndoRecord.self, from: d)
    }
}

// MARK: - 面板模型

@MainActor
final class QuickModel: ObservableObject {
    @Published var cats: [QuickCategory] = []
    @Published var scanning = false
    @Published var busy = false
    @Published var doneText: String = ""
    @Published var undoable: Int64 = 0

    var total: Int64 {
        cats.filter { $0.on }.reduce(0) { $0 + $1.size }
    }

    func refresh() {
        if let r = QuickUndoStore.load(), Date().timeIntervalSince(r.date) < 7 * 86400 {
            undoable = r.pairs.reduce(0) { acc, p in
                acc + ((((try? FileManager.default.attributesOfItem(atPath: p[1]))?[FileAttributeKey.size] as? NSNumber)?.int64Value) ?? 0)
            }
        } else {
            undoable = 0
        }
    }

    func scan() {
        guard !scanning else { return }
        scanning = true
        doneText = ""
        Task.detached(priority: .userInitiated) {
            let found = QuickScanner.all()
            await MainActor.run {
                self.cats = found
                self.scanning = false
                self.refresh()
            }
        }
    }

    /// 全部移进废纸篓的子文件夹，记台账，可撤销
    func clean() {
        guard !busy else { return }
        let picked = cats.filter { $0.on }.flatMap { $0.items }
        guard !picked.isEmpty else { return }
        busy = true
        let fm = FileManager.default
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HHmmss"
        let root = NSHomeDirectory() + "/.Trash/deleted by LeleleCleaner/Quick/\(f.string(from: Date()))"
        try? fm.createDirectory(atPath: root, withIntermediateDirectories: true)

        Task.detached(priority: .userInitiated) {
            var pairs: [[String]] = []
            var freed: Int64 = 0
            for it in picked {
                var dest = root + "/" + it.name
                var i = 1
                while fm.fileExists(atPath: dest) {
                    i += 1
                    dest = root + "/\(it.name)_\(i)"
                }
                if (try? fm.moveItem(atPath: it.path, toPath: dest)) != nil {
                    pairs.append([it.path, dest])
                    freed += it.size
                }
            }
            QuickUndoStore.save(QuickUndoRecord(date: Date(), pairs: pairs))
            await MainActor.run {
                self.busy = false
                self.doneText = L.f("quick.done", humanSize(freed))
                self.cats = []
                self.refresh()
            }
        }
    }

    func undo() {
        guard let r = QuickUndoStore.load(), !busy else { return }
        busy = true
        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var back = 0
            for p in r.pairs {
                guard fm.fileExists(atPath: p[1]) else { continue }
                var dest = p[0]
                if fm.fileExists(atPath: dest) { continue }
                let dir = (dest as NSString).deletingLastPathComponent
                try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
                if (try? fm.moveItem(atPath: p[1], toPath: dest)) != nil { back += 1 }
                _ = dest
                dest = p[0]
            }
            try? fm.removeItem(atPath: QuickUndoStore.file)
            await MainActor.run {
                self.busy = false
                self.doneText = L.f("quick.undone", "\(back)")
                self.refresh()
                self.scan()
            }
        }
    }
}

// MARK: - 面板界面

struct QuickPanelView: View {
    @ObservedObject var model: QuickModel
    var onDetail: () -> Void
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text(t("quick.title")).font(.system(size: 13, weight: .semibold))
                Spacer()
                Button { onClose() } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }.buttonStyle(.plain)
            }

            if model.scanning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(t("quick.scanning")).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                .frame(height: 60)
            } else if model.cats.allSatisfy({ $0.isEmpty }) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.doneText.isEmpty ? t("quick.clean0") : model.doneText)
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    Button(t("quick.rescan")) { model.scan() }
                        .buttonStyle(.bordered).controlSize(.small)
                }
            } else {
                Text(L.f("quick.total", humanSize(model.total)))
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                Text(t("quick.totalHint"))
                    .font(.system(size: 10)).foregroundStyle(.secondary)

                VStack(spacing: 6) {
                    ForEach(model.cats.indices, id: \.self) { i in
                        if !model.cats[i].isEmpty { catRow(i) }
                    }
                }

                HStack(spacing: 8) {
                    Button { model.clean() } label: {
                        Text(t("quick.cleanNow")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.busy || model.total == 0)
                    Button { onDetail() } label: { Text(t("quick.detail")) }
                        .buttonStyle(.bordered)
                }
            }

            if model.busy {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(t("quick.working")).font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
            } else if !model.doneText.isEmpty, model.cats.allSatisfy({ $0.isEmpty }) {
                Text(model.doneText).font(.system(size: 10.5)).foregroundStyle(Theme.safe)
            }

            if model.undoable > 0 {
                Button {
                    model.undo()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.backward").font(.system(size: 9))
                        Text(L.f("quick.undo", humanSize(model.undoable))).font(.system(size: 10))
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 300)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { model.refresh(); if model.cats.isEmpty { model.scan() } }
    }

    @ViewBuilder private func catRow(_ i: Int) -> some View {
        let c = model.cats[i]
        HStack(spacing: 8) {
            Button {
                model.cats[i].on.toggle()
            } label: {
                Image(systemName: c.on ? "checkmark.square.fill" : "square")
                    .font(.system(size: 12))
                    .foregroundStyle(c.on ? Theme.accent : Color.secondary.opacity(0.5))
            }.buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 1) {
                Text(c.title).font(.system(size: 11.5))
                Text(c.hint).font(.system(size: 9)).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 4)
            Text(humanSize(c.size)).font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3).padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.035)))
        .opacity(c.on ? 1 : 0.55)
    }
}

// MARK: - 面板窗口

@MainActor
final class QuickPanelController {
    static let shared = QuickPanelController()
    private var panel: NSPanel?
    private var host: NSHostingView<QuickPanelView>?
    private var sizeWatch: Any?
    let model = QuickModel()

    func toggle() {
        if panel?.isVisible == true { hide() } else { show() }
    }

    func show() {
        if panel == nil { build() }
        position()
        fit(reposition: true)
        panel?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        model.scan()
    }

    func hide() { panel?.orderOut(nil) }

    private func build() {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 320),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .floating
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = QuickPanelView(model: model,
                                  onDetail: { [weak self] in
                                      self?.hide()
                                      NotificationCenter.default.post(name: Notification.Name("lc.quickDetail"), object: nil)
                                  },
                                  onClose: { [weak self] in self?.hide() })
        let h = NSHostingView(rootView: view)
        h.wantsLayer = true
        h.layer?.cornerRadius = 12
        h.layer?.masksToBounds = true
        p.contentView = h
        host = h
        panel = p
        // 内容变了就跟着长高，静止在屏幕右侧
        sizeWatch = model.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.fit() }
        }
    }

    private func position() { fit(reposition: true) }

    /// 按 SwiftUI 内容的实际高度调整窗口
    private func fit(reposition: Bool = false) {
        guard let p = panel, let host else { return }
        var size = host.fittingSize
        size.width = 300
        size.height = min(max(size.height, 120), 620)
        guard abs(p.frame.height - size.height) > 1 || reposition else { return }
        let top = p.frame.maxY
        let screen = NSScreen.main?.visibleFrame ?? .zero
        p.setContentSize(size)
        if reposition || top == 0 {
            p.setFrameOrigin(NSPoint(x: screen.maxX - size.width - 12,
                                     y: screen.midY - size.height / 2))
        } else {
            p.setFrameOrigin(NSPoint(x: p.frame.minX, y: top - size.height))
        }
    }
}
