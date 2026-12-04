import SwiftUI
import AppKit

// MARK: - 开发缓存专项

struct DevCacheItem: Identifiable, Hashable {
    let id: String
    let path: String
    let title: String
    /// 删了会怎样
    let consequence: String
    let size: Int64
    /// safe = 纯缓存；care = 删了要重新装/编译
    let safe: Bool
}

enum DevCacheScanner {
    static let fm = FileManager.default

    static func size(_ p: String) -> Int64 {
        guard fm.fileExists(atPath: p) else { return 0 }
        let out = Shell.run("/usr/bin/du", ["-sk", p])
        guard let kb = Int64(out.split(separator: "\t").first ?? "") else { return 0 }
        return kb * 1024
    }

    static func scan() -> [DevCacheItem] {
        let h = NSHomeDirectory()
        var out: [DevCacheItem] = []
        var seen = Set<String>()

        func add(_ p: String, _ title: String, _ cons: String, _ safe: Bool) {
            guard !seen.contains(p), fm.fileExists(atPath: p) else { return }
            let s = size(p)
            guard s > 5 * 1024 * 1024 else { return }
            seen.insert(p)
            out.append(DevCacheItem(id: p, path: p, title: title, consequence: cons, size: s, safe: safe))
        }

        add(h + "/Library/Developer/Xcode/DerivedData", t("dev.derived"),
            t("dev.derived.note"), true)
        add(h + "/Library/Developer/Xcode/iOS DeviceSupport", t("dev.devicesupport"),
            t("dev.devicesupport.note"), true)
        add(h + "/Library/Developer/CoreSimulator/Caches", t("dev.simcache"),
            t("dev.simcache.note"), true)
        add(h + "/Library/Caches/Homebrew", "Homebrew", t("dev.brew.note"), true)
        add(h + "/.npm/_cacache", "npm", t("dev.npm.note"), true)
        add(h + "/Library/Caches/Yarn", "Yarn", t("dev.yarn.note"), true)
        add(h + "/Library/Caches/pnpm", "pnpm", t("dev.pnpm.note"), true)
        add(h + "/.cache/pip", "pip", t("dev.pip.note"), true)
        add(h + "/Library/Caches/org.swift.swiftpm", "SwiftPM", t("dev.spm.note"), true)
        add(h + "/Library/Caches/CocoaPods", "CocoaPods", t("dev.pods.note"), true)
        add(h + "/Library/Caches/ms-playwright", "Playwright", t("dev.playwright.note"), true)

        // node_modules：只在 30 天没动过的项目里收，且不递归太深
        for root in [h + "/Documents", h + "/Desktop", h + "/Developer", h + "/Projects"] {
            guard fm.fileExists(atPath: root) else { continue }
            let find = Shell.run("/usr/bin/find", [root, "-maxdepth", "4", "-name", "node_modules",
                                                   "-type", "d", "-prune"])
            let cutoff = Date().addingTimeInterval(-30 * 86400)
            for p in find.split(separator: "\n").map(String.init) {
                let m = ((try? fm.attributesOfItem(atPath: p))?[FileAttributeKey.modificationDate] as? Date) ?? Date()
                guard m < cutoff else { continue }
                add(p, (p as NSString).deletingLastPathComponent.components(separatedBy: "/").last ?? "node_modules",
                    t("dev.node.note"), false)
            }
        }
        return out.sorted { $0.size > $1.size }
    }
}

@MainActor
final class DevCacheModel: ObservableObject {
    @Published var items: [DevCacheItem] = []
    @Published var on = Set<String>()
    @Published var scanning = false
    @Published var message = ""

    var total: Int64 { items.reduce(0) { $0 + $1.size } }
    var picked: [DevCacheItem] { items.filter { on.contains($0.id) } }
    var pickedSize: Int64 { picked.reduce(0) { $0 + $1.size } }

    func scan() {
        guard !scanning else { return }
        scanning = true
        message = ""
        Task.detached(priority: .userInitiated) {
            let list = DevCacheScanner.scan()
            await MainActor.run {
                self.items = list
                // 默认只勾「纯缓存」，可能影响项目的默认不勾
                self.on = Set(list.filter { $0.safe }.map { $0.id })
                self.scanning = false
            }
        }
    }

    func clean() {
        let list = picked
        guard !list.isEmpty else { return }
        let paths = list.map { $0.path }
        Task.detached(priority: .userInitiated) {
            let n = Scanner.trashPaths(paths, subfolder: "DevCache")
            Scanner.appendHistory(HistoryEntry(date: Date(), items: n,
                                               freed: list.reduce(0) { $0 + $1.size }))
            await MainActor.run {
                self.message = L.f("dev.moved", "\(n)")
                self.items.removeAll { list.contains($0) }
                self.on.subtract(Set(list.map { $0.id }))
            }
        }
    }

    func reveal(_ p: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
    }
}

struct DevCachePane: View {
    @ObservedObject var model: AppModel
    @StateObject private var vm = DevCacheModel()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("dev.title")).font(.system(size: 14, weight: .semibold))
                    Text(t("dev.subtitle")).font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
                Spacer()
                if vm.scanning {
                    ProgressView().controlSize(.small)
                }
                Text(L.f("dev.total", humanSize(vm.total)))
                    .font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                Button(t("dev.rescan")) { vm.scan() }.buttonStyle(.bordered).controlSize(.small)
                Button(L.f("dev.clean", humanSize(vm.pickedSize))) { vm.clean() }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .disabled(vm.picked.isEmpty)
            }
            .padding(.horizontal, 28).padding(.bottom, 10)

            if !vm.message.isEmpty {
                Text(vm.message).font(.system(size: 10.5)).foregroundStyle(Theme.safe)
                    .padding(.bottom, 6)
            }

            ScrollView {
                VStack(spacing: 6) {
                    ForEach(vm.items) { it in
                        HStack(spacing: 9) {
                            Button {
                                if vm.on.contains(it.id) { vm.on.remove(it.id) } else { vm.on.insert(it.id) }
                            } label: {
                                Image(systemName: vm.on.contains(it.id) ? "checkmark.square.fill" : "square")
                                    .font(.system(size: 12))
                                    .foregroundStyle(vm.on.contains(it.id) ? Theme.accent : Color.secondary.opacity(0.5))
                            }.buttonStyle(.plain)

                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 6) {
                                    Text(it.title).font(.system(size: 11.5, weight: .medium))
                                    if !it.safe {
                                        Text(t("dev.care"))
                                            .font(.system(size: 8.5, weight: .semibold))
                                            .padding(.horizontal, 4).padding(.vertical, 1)
                                            .background(Capsule().fill(Theme.risky.opacity(0.15)))
                                            .foregroundStyle(Theme.risky)
                                    }
                                }
                                Text(it.consequence).font(.system(size: 9.5)).foregroundStyle(.tertiary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 6)
                            Text(humanSize(it.size)).font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Button {
                                vm.reveal(it.path)
                            } label: {
                                Image(systemName: "magnifyingglass").font(.system(size: 9.5))
                            }.buttonStyle(.plain).foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 5).padding(.horizontal, 8)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.035)))
                    }
                }
                .padding(.horizontal, 28).padding(.bottom, 20)
            }
        }
        .onAppear { if vm.items.isEmpty { vm.scan() } }
    }
}
