import SwiftUI
import AppKit

// MARK: - 1.6.0 新增面板：垃圾体检 / 空壳目录 / 删除记录

struct JunkPane: View {
    @State private var items: [JunkItem] = []
    @State private var running = false
    @State private var done = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(L.lang == "zh" ? "体检只做检查，不会替你删任何东西" : "A checkup only — nothing is removed for you")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                Spacer()
                Button {
                    run()
                } label: {
                    Label(running ? (L.lang == "zh" ? "检查中…" : "Checking…")
                                  : (L.lang == "zh" ? "开始体检" : "Run checkup"),
                          systemImage: "stethoscope")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(running)
            }
            .padding(.horizontal, 28).padding(.vertical, 10)

            if items.isEmpty {
                Spacer()
                Text(done ? (L.lang == "zh" ? "没有发现明显问题" : "Nothing obvious to fix")
                          : (L.lang == "zh" ? "点右上角开始体检" : "Run a checkup to see results"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(items) { it in row(it) }
                    }
                    .padding(.horizontal, 28).padding(.bottom, 16)
                }
            }
        }
    }

    private func row(_ it: JunkItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(color(it.level)).frame(width: 7, height: 7)
                Text(it.title).font(.system(size: 12.5, weight: .medium))
                Spacer()
                Text(humanSize(it.size)).font(.system(size: 12, weight: .semibold, design: .rounded))
            }
            Text(it.detail).font(.system(size: 10.5)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Text(it.suggestion).font(.system(size: 10)).foregroundStyle(.tertiary)
                Spacer()
                if let p = it.paths.first {
                    Button(L.lang == "zh" ? "在访达中显示" : "Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
                    }
                    .buttonStyle(.plain).font(.system(size: 10.5)).foregroundStyle(Theme.accent)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.03)))
    }

    private func color(_ l: JunkItem.Level) -> Color {
        switch l {
        case .safe: return .green
        case .care: return .orange
        case .data: return .red
        }
    }

    private func run() {
        guard !running else { return }
        running = true; done = false
        Task.detached(priority: .userInitiated) {
            let r = JunkCheck.scan()
            await MainActor.run {
                self.items = r
                self.running = false
                self.done = true
            }
        }
    }
}

struct ShellsPane: View {
    @State private var items: [EmptyShellItem] = []
    @State private var picked = Set<String>()
    @State private var running = false
    @State private var message = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(L.lang == "zh" ? "空文件夹和只剩 .git 的废弃项目" : "Empty folders and abandoned .git-only projects")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                Spacer()
                Button(L.lang == "zh" ? "扫描" : "Scan") { run() }
                    .buttonStyle(.bordered).disabled(running)
                Button(L.lang == "zh" ? "移到废纸篓" : "Move to Trash") {
                    let paths = Array(picked)
                    guard !paths.isEmpty else { return }
                    let n = Scanner.trashPaths(paths, subfolder: "Shells")
                    message = L.lang == "zh" ? "已移动 \(n) 项" : "Moved \(n) item(s)"
                    picked.removeAll()
                    run()
                }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
                .disabled(picked.isEmpty)
            }
            .padding(.horizontal, 28).padding(.vertical, 10)

            if !message.isEmpty {
                Text(message).font(.system(size: 10.5)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 28).padding(.bottom, 6)
            }

            if items.isEmpty {
                Spacer()
                Text(running ? (L.lang == "zh" ? "扫描中…" : "Scanning…")
                             : (L.lang == "zh" ? "没有发现空壳目录" : "No empty shells found"))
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
                                Image(systemName: it.kind == .empty ? "folder" : "folder.badge.minus")
                                    .font(.system(size: 12)).foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text((it.path as NSString).lastPathComponent)
                                        .font(.system(size: 12)).lineLimit(1)
                                    Text(it.path).font(.system(size: 9.5)).foregroundStyle(.tertiary).lineLimit(1)
                                }
                                Spacer()
                                Text(it.kind == .empty ? (L.lang == "zh" ? "空" : "empty")
                                                       : (L.lang == "zh" ? "只剩 .git" : ".git only"))
                                    .font(.system(size: 10)).foregroundStyle(.secondary)
                                Text(humanSize(it.size)).font(.system(size: 11, design: .rounded))
                                    .frame(width: 70, alignment: .trailing)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                        }
                    }
                    .padding(.horizontal, 28).padding(.bottom, 16)
                }
            }
        }
        .onAppear { if items.isEmpty { run() } }
    }

    private func run() {
        guard !running else { return }
        running = true
        Task.detached(priority: .userInitiated) {
            let r = EmptyShellScanner.scan()
            await MainActor.run {
                self.items = r
                self.running = false
            }
        }
    }
}

struct DeleteLogPane: View {
    @State private var lines: [String] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(L.lang == "zh" ? "每次删除都会留一行记录，可回溯到具体路径"
                                    : "Every deletion leaves a line here, down to the exact path")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                Spacer()
                Button(L.lang == "zh" ? "打开日志文件" : "Open log file") { DeleteLog.reveal() }
                    .buttonStyle(.bordered)
                Button(L.lang == "zh" ? "刷新" : "Refresh") { load() }
                    .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(Theme.accent)
            }
            .padding(.horizontal, 28).padding(.vertical, 10)

            if lines.isEmpty {
                Spacer()
                Text(L.lang == "zh" ? "还没有删除记录" : "No deletions recorded yet")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                            Text(l)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(l.contains("\tpurge\t") ? .red : .secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, 28).padding(.bottom, 16)
                }
            }
        }
        .onAppear { load() }
    }

    private func load() { lines = DeleteLog.recent(500) }
}

// MARK: - 1.6.0 大文件排行（按类型分组）

struct BigFilesPane: View {
    @State private var items: [ScanItem] = []
    @State private var running = false
    @State private var groupByType = true
    @State private var minMB = 100

    private var grouped: [(String, [ScanItem])] {
        guard groupByType else { return [("", items)] }
        var map: [String: [ScanItem]] = [:]
        for it in items {
            let ext = (it.path as NSString).pathExtension.lowercased()
            map[ext.isEmpty ? (L.lang == "zh" ? "无扩展名" : "no extension") : ext, default: []].append(it)
        }
        return map.map { ($0.key, $0.value.sorted { $0.size > $1.size }) }
            .sorted { $0.1.reduce(0) { $0 + $1.size } > $1.1.reduce(0) { $0 + $1.size } }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("", selection: $minMB) {
                    Text("≥ 100 MB").tag(100)
                    Text("≥ 500 MB").tag(500)
                    Text("≥ 1 GB").tag(1024)
                }
                .pickerStyle(.segmented).frame(width: 260)
                Toggle(L.lang == "zh" ? "按类型分组" : "Group by type", isOn: $groupByType)
                    .toggleStyle(.switch).controlSize(.mini)
                Spacer()
                Button(L.lang == "zh" ? "扫描" : "Scan") { run() }
                    .buttonStyle(.bordered).disabled(running)
            }
            .padding(.horizontal, 28).padding(.vertical, 10)

            if items.isEmpty {
                Spacer()
                Text(running ? (L.lang == "zh" ? "扫描中…" : "Scanning…")
                             : (L.lang == "zh" ? "点扫描，列出最大的文件" : "Scan to list the largest files"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(grouped.enumerated()), id: \.offset) { _, g in
                            HStack(spacing: 6) {
                                Text(g.0.isEmpty ? (L.lang == "zh" ? "全部" : "All") : g.0.uppercased())
                                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.accent)
                                Text("\(g.1.count)")
                                    .font(.system(size: 10)).foregroundStyle(.tertiary)
                                Text(humanSize(g.1.reduce(0) { $0 + $1.size }))
                                    .font(.system(size: 10, design: .rounded)).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 28)
                            ForEach(g.1.prefix(20)) { it in
                                HStack(spacing: 10) {
                                    Image(systemName: "doc").font(.system(size: 11)).foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(it.name).font(.system(size: 12)).lineLimit(1)
                                        let why = WhyBig.explain(path: it.path, size: it.size, force: true)
                                        Text(why.isEmpty ? it.path : why)
                                            .font(.system(size: 9.5)).foregroundStyle(.tertiary).lineLimit(1)
                                    }
                                    Spacer()
                                    Text(humanSize(it.size))
                                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                        .frame(width: 76, alignment: .trailing)
                                    Button {
                                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: it.path)])
                                    } label: { Image(systemName: "folder").font(.system(size: 10)) }
                                    .buttonStyle(.plain).foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 38)
                                .padding(.vertical, 4)
                            }
                        }
                    }
                    .padding(.bottom, 16)
                }
            }
        }
    }

    private func run() {
        guard !running else { return }
        running = true
        let mb = minMB
        Task.detached(priority: .userInitiated) {
            let r = Scanner.largeFiles(minMB: mb)
            await MainActor.run {
                self.items = Array(r.sorted { $0.size > $1.size }.prefix(300))
                self.running = false
            }
        }
    }
}
