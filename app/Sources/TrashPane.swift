import SwiftUI
import AppKit

/// 1.6.1 废纸篓扫描：列出废纸篓里的条目、体积、时间，可还原到桌面或清空。
struct TrashItem: Identifiable, Sendable {
    var id: String { path }
    var path: String
    var name: String
    var size: Int64
    var modified: Date
    var isDir: Bool
}

enum TrashScan {
    static var root: String { NSHomeDirectory() + "/.Trash" }

    static func list(token: CancelToken? = nil) -> [TrashItem] {
        let fm = FileManager.default
        guard let es = try? fm.contentsOfDirectory(atPath: root) else { return [] }
        var out: [TrashItem] = []
        for e in es where e != ".DS_Store" {
            if token?.isCancelled == true { break }
            let p = root + "/" + e
            let a = try? fm.attributesOfItem(atPath: p)
            let isDir = (a?[.type] as? FileAttributeType) == .typeDirectory
            let mod = (a?[.modificationDate] as? Date) ?? Date()
            var sz: Int64 = 0
            if isDir {
                let r = Shell.run("/usr/bin/du", ["-sk", p])
                let kb = r.split(separator: "\t").first.flatMap { Int64($0.trimmingCharacters(in: .whitespaces)) } ?? 0
                sz = kb * 1024
            } else {
                sz = (a?[.size] as? NSNumber)?.int64Value ?? 0
            }
            out.append(.init(path: p, name: e, size: sz, modified: mod, isDir: isDir))
        }
        return out.sorted { $0.size > $1.size }
    }

    /// 还原到桌面；重名就加序号，不覆盖任何东西
    @discardableResult
    static func restore(_ item: TrashItem) -> String? {
        let fm = FileManager.default
        let desk = NSHomeDirectory() + "/Desktop"
        var dest = desk + "/" + item.name
        var i = 1
        while fm.fileExists(atPath: dest) {
            i += 1
            dest = desk + "/" + item.name + "_\(i)"
        }
        do { try fm.moveItem(atPath: item.path, toPath: dest); return dest } catch { return nil }
    }

    /// 清空（真正删除，可达数秒）
    static func purge(_ items: [TrashItem]) -> (ok: Int, freed: Int64) {
        let fm = FileManager.default
        var ok = 0, freed: Int64 = 0
        var removed: [String] = []
        for it in items {
            if (try? fm.removeItem(atPath: it.path)) != nil {
                ok += 1; freed += it.size; removed.append(it.path)
            }
        }
        DeleteLog.record(removed, action: "purge", note: "trash-empty")
        return (ok, freed)
    }
}

struct TrashPane: View {
    @State private var items: [TrashItem] = []
    @State private var picked = Set<String>()
    @State private var running = false
    @State private var message = ""
    @State private var confirmEmpty = false

    private var total: Int64 { items.reduce(0) { $0 + $1.size } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("\(items.count) \(L.lang == "zh" ? "项" : "items") · \(humanSize(total))")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                Spacer()
                Button(L.lang == "zh" ? "扫描" : "Scan") { run() }
                    .buttonStyle(.bordered).disabled(running)
                Button(L.lang == "zh" ? "还原所选到桌面" : "Restore selected") {
                    var n = 0
                    for it in items where picked.contains(it.path) {
                        if TrashScan.restore(it) != nil { n += 1 }
                    }
                    message = L.lang == "zh" ? "已还原 \(n) 项到桌面" : "Restored \(n) item(s) to Desktop"
                    picked.removeAll(); run()
                }
                .buttonStyle(.bordered).disabled(picked.isEmpty)
                Button(L.lang == "zh" ? "清空废纸篓" : "Empty Trash") { confirmEmpty = true }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .disabled(items.isEmpty)
            }
            .padding(.horizontal, 28).padding(.vertical, 10)

            if !message.isEmpty {
                Text(message).font(.system(size: 10.5)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 28).padding(.bottom, 6)
            }

            if items.isEmpty {
                Spacer()
                Text(running ? (L.lang == "zh" ? "读取中…" : "Reading…")
                             : (L.lang == "zh" ? "废纸篓是空的" : "Trash is empty"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(items) { it in
                            HStack(spacing: 10) {
                                Button {
                                    if picked.contains(it.path) { picked.remove(it.path) }
                                    else { picked.insert(it.path) }
                                } label: {
                                    Image(systemName: picked.contains(it.path) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(picked.contains(it.path) ? Theme.accent : Color.secondary.opacity(0.5))
                                }
                                .buttonStyle(.plain)
                                Image(systemName: it.isDir ? "folder" : "doc")
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(it.name).font(.system(size: 12)).lineLimit(1)
                                    Text(it.modified.formatted(date: .numeric, time: .shortened))
                                        .font(.system(size: 9.5)).foregroundStyle(.tertiary)
                                }
                                Spacer()
                                Text(humanSize(it.size))
                                    .font(.system(size: 11.5, design: .rounded))
                                    .frame(width: 76, alignment: .trailing)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 5)
                        }
                    }
                    .padding(.horizontal, 28).padding(.bottom, 16)
                }
            }
        }
        .onAppear { if items.isEmpty { run() } }
        .alert(L.lang == "zh" ? "清空废纸篓？" : "Empty the Trash?", isPresented: $confirmEmpty) {
            Button(L.lang == "zh" ? "取消" : "Cancel", role: .cancel) {}
            Button(L.lang == "zh" ? "清空" : "Empty", role: .destructive) {
                let r = TrashScan.purge(items)
                message = L.lang == "zh" ? "已清空 \(r.ok) 项，释放 \(humanSize(r.freed))"
                                         : "Emptied \(r.ok) item(s), freed \(humanSize(r.freed))"
                picked.removeAll(); run()
            }
        } message: {
            Text(L.lang == "zh" ? "这一步是真正删除，不能还原。所有路径都会写进删除记录。"
                                : "This deletes permanently. Every path is written to the deletion log.")
        }
    }

    private func run() {
        guard !running else { return }
        running = true
        Task.detached(priority: .userInitiated) {
            let r = TrashScan.list()
            await MainActor.run {
                self.items = r
                self.running = false
            }
        }
    }
}
