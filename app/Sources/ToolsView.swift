import SwiftUI
import AppKit

// MARK: - 工具箱

struct ToolsView: View {
    @ObservedObject var model: AppModel
    @State private var tab = Int(ProcessInfo.processInfo.environment["LEL_TAB"] ?? "0") ?? 0

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(title: t("tools.title"), subtitle: t("tools.subtitle"))

            HStack(spacing: 8) {
                tabButton(t("tools.tab.apps"), 0)
                tabButton(t("tools.tab.dupes"), 1)
                tabButton(t("tools.tab.snap"), 2)
                tabButton(t("tools.tab.sys"), 3)
                tabButton(t("proc.title"), 4)
                tabButton(t("st.tab"), 5)
                tabButton(t("tools.tab.left"), 9)
                tabButton(t("tools.tab.dev"), 8)
                tabButton(t("tools.tab.img"), 6)
                tabButton(t("tools.tab.net"), 7)
                tabButton(t("tools.tab.junk"), 10)
                tabButton(t("tools.tab.shells"), 11)
                tabButton(t("tools.tab.dlog"), 12)
                tabButton(t("tools.tab.big"), 13)
                tabButton(t("tools.tab.trash"), 14)
                Spacer()
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 12)

            switch tab {
            case 0: UninstallerPane(model: model)
            case 1: DupesPane(model: model)
            case 2: SnapPane()
            case 3: SysPane(model: model)
            case 4: MonitorPane(model: model)
            case 9: LeftoverPane(model: model)
            case 8: DevCachePane(model: model)
            case 6: ImagePane(model: model)
            case 7: NetPane(model: model)
            case 10: JunkPane()
            case 11: ShellsPane()
            case 12: DeleteLogPane()
            case 13: BigFilesPane()
            case 14: TrashPane()
            default: StoragePane(model: model)
            }
        }
    }

    private func tabButton(_ title: String, _ index: Int) -> some View {
        Button {
            tab = index
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: tab == index ? .semibold : .regular))
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(Capsule().fill(tab == index ? Theme.accent.opacity(0.14) : Color.primary.opacity(0.04)))
                .foregroundStyle(tab == index ? Theme.accent : .secondary)
        }
        .buttonStyle(.plain)
        .focusable(false)
    }
}

// MARK: 应用

struct AppsPane: View {
    @ObservedObject var model: AppModel
    @State private var apps: [AppInfo] = []
    @State private var loading = false
    @State private var expanded: String? = nil
    @State private var leftovers: [String] = []
    @State private var query = ""
    @State private var confirmApp: AppInfo? = nil

    private var filtered: [AppInfo] {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return apps }
        return apps.filter { $0.name.lowercased().contains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(t("tools.appsHint")).font(.system(size: 10.5)).foregroundStyle(.tertiary)
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(.tertiary)
                    TextField(t("common.search"), text: $query)
                        .textFieldStyle(.plain).font(.system(size: 11)).frame(width: 120)
                }
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Capsule().fill(Color.primary.opacity(0.05)))

                Button(t("common.refresh")) { load() }
                    .buttonStyle(.bordered).font(.system(size: 11))
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 8)

            if loading {
                Spacer()
                ProgressView().controlSize(.small)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filtered) { app in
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
                                        if expanded == app.path {
                                            expanded = nil; leftovers = []
                                        } else {
                                            expanded = app.path
                                            leftovers = Scanner.leftovers(of: app)
                                        }
                                    } label: {
                                        Text(t("tools.leftovers") + (expanded == app.path ? " ▾" : " ▸"))
                                            .font(.system(size: 10.5))
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)

                                    Button(t("tools.uninstall")) { confirmApp = app }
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
                                    VStack(alignment: .leading, spacing: 3) {
                                        if leftovers.isEmpty {
                                            Text(t("common.none")).font(.system(size: 10)).foregroundStyle(.tertiary)
                                        } else {
                                            ForEach(leftovers, id: \.self) { p in
                                                Text(p.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                                    .font(.system(size: 9.5))
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.leading, 46).padding(.trailing, 12).padding(.bottom, 8)
                                }
                                Divider().opacity(0.35).padding(.leading, 46)
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
        }
        .onAppear { if apps.isEmpty { load() } }
        .alert(t("tools.uninstall"), isPresented: Binding(
            get: { confirmApp != nil },
            set: { if !$0 { confirmApp = nil } }
        )) {
            Button(t("common.cancel"), role: .cancel) { confirmApp = nil }
            Button(t("common.delete"), role: .destructive) {
                if let app = confirmApp {
                    let paths = [app.path] + Scanner.leftovers(of: app)
                    _ = Scanner.trashPaths(paths, subfolder: t("trash.sub.uninstall"))
                    apps.removeAll { $0.path == app.path }
                    expanded = nil
                    model.refreshVolume()
                }
                confirmApp = nil
            }
        } message: {
            Text(confirmApp.map { "\($0.name) → \(t("common.delete"))" } ?? "")
        }
    }

    private func load() {
        loading = true
        Task {
            let list = await Task.detached(priority: .userInitiated) { Scanner.appsList() }.value
            apps = list
            loading = false
        }
    }
}

struct AppIcon: View {
    var path: String
    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: path))
            .resizable().frame(width: 24, height: 24)
    }
}

// MARK: 重复文件

struct DupesPane: View {
    @ObservedObject var model: AppModel
    @State private var tab = Int(ProcessInfo.processInfo.environment["LEL_DUPTAB"] ?? "0") ?? 0

    private var groups: [DupGroup] { tab == 0 ? model.dupContent : model.dupNames }
    private var wasted: Int64 { model.dupContent.reduce(0) { $0 + $1.wasted } }

    private var segRow: some View {
        HStack(spacing: 8) {
            seg(t("dupes.content"), 0)
            seg(t("dupes.name"), 1)
            seg(t("dupes.similar"), 2)
            Spacer()
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 6)
    }

    var body: some View {
        VStack(spacing: 0) {
            segRow
            if tab == 2 { SimilarPane() } else { listBody }
        }
    }

    private var listBody: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if !model.dupContent.isEmpty {
                    Text("\(t("tools.wasted")) \(humanSize(wasted))")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.accent)
                }
                Button(model.dupLoading ? t("dupes.scanning") : t("tools.dupesScan")) { model.loadDuplicates() }
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
                    .font(.system(size: 11)).disabled(model.dupLoading)
                if model.dupLoading {
                    Button(t("common.cancel")) { model.cancelDuplicates() }
                        .buttonStyle(.bordered).font(.system(size: 11))
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 6)

            Text(tab == 0 ? t("dupes.contentHint") : t("dupes.nameHint"))
                .font(.system(size: 10)).foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 28).padding(.bottom, 10)

            if model.dupLoading {
                VStack(spacing: 10) {
                    Spacer()
                    ProgressView()
                    Text(t("dupes.scanning")).font(.system(size: 11)).foregroundStyle(.secondary)
                    Button(t("common.cancelScan")) { model.cancelDuplicates() }
                        .buttonStyle(.bordered).controlSize(.small)
                    Spacer()
                }
            } else if groups.isEmpty {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: model.dupScanned ? "checkmark.seal" : "square.on.square")
                        .font(.system(size: 32)).foregroundStyle(Theme.safe.opacity(0.65))
                    Text(model.dupScanned ? t("tools.dupesEmpty") : t("tools.dupesHint"))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(groups) { g in
                            Card {
                                VStack(alignment: .leading, spacing: 7) {
                                    HStack(spacing: 8) {
                                        if g.kind == .name {
                                            Text(g.isFolder ? t("dupes.kind.folder") : t("dupes.kind.file"))
                                                .font(.system(size: 9.5, weight: .medium))
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .background(Capsule().fill(Theme.care.opacity(0.15)))
                                                .foregroundStyle(Theme.care)
                                        } else if g.sameName {
                                            Text(t("dupes.byName"))
                                                .font(.system(size: 9.5, weight: .medium))
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .background(Capsule().fill(Theme.accent.opacity(0.15)))
                                                .foregroundStyle(Theme.accent)
                                        }
                                        Text(g.kind == .name
                                             ? (g.name.isEmpty ? "\(g.files.count) \(t("common.items"))" : g.name)
                                             : "\(g.files.count) × \(humanSize(g.size))")
                                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                                        Spacer()
                                        if g.wasted > 0 {
                                            Text("\(t("tools.wasted")) \(humanSize(g.wasted))")
                                                .font(.system(size: 10.5)).foregroundStyle(Theme.care)
                                        }
                                        if g.sameSize {
                                        Button(t("dupes.keepFirst")) {
                                            let dupes = Array(g.files.dropFirst())
                                            _ = Scanner.trashPaths(dupes)
                                            model.dupContent.removeAll { $0.id == g.id }
                                            model.dupNames.removeAll { $0.id == g.id }
                                        }
                                        .buttonStyle(.bordered).controlSize(.small)
                                        }
                                    }
                                    ForEach(Array(g.files.prefix(8)), id: \.self) { f in
                                        HStack(spacing: 6) {
                                            Image(systemName: g.isFolder ? "folder" : "doc")
                                                .font(.system(size: 9)).foregroundStyle(.tertiary)
                                            Text(f.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                                .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                                            Spacer()
                                            Button {
                                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f)])
                                            } label: { Image(systemName: "folder").font(.system(size: 9)) }
                                            .buttonStyle(.plain).foregroundStyle(.tertiary)
                                        }
                                    }
                                    if g.files.count > 8 {
                                        Text("+ \(g.files.count - 8) …")
                                            .font(.system(size: 10)).foregroundStyle(.tertiary)
                                            .padding(.leading, 18)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
                }
            }
        }
        .onAppear { if !model.dupScanned && !model.dupLoading { model.loadDuplicates() } }
    }

    private func seg(_ title: String, _ i: Int) -> some View {
        Button { tab = i } label: {
            HStack(spacing: 5) {
                Text(title).font(.system(size: 11.5, weight: tab == i ? .semibold : .regular))
                Text("\(i == 0 ? model.dupContent.count : model.dupNames.count)")
                    .font(.system(size: 9.5)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(tab == i ? Theme.accent.opacity(0.14) : Color.primary.opacity(0.04)))
            .foregroundStyle(tab == i ? Theme.accent : .secondary)
        }
        .buttonStyle(.plain).focusable(false)
    }
}

// MARK: 进程与内存

struct ProcPane: View {
    @ObservedObject var model: AppModel
    @State private var timer: Timer? = nil

    private var maxRSS: Int64 { max(1, model.procs.first?.rss ?? 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(t("proc.own")).font(.system(size: 10.5)).foregroundStyle(.secondary)
                    Text(humanSize(model.ownMem))
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.accent)
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.accent.opacity(0.10)))

                VStack(alignment: .leading, spacing: 4) {
                    Text(t("proc.note")).font(.system(size: 10.5)).foregroundStyle(.secondary)
                    Text(t("proc.hint")).font(.system(size: 10)).foregroundStyle(.tertiary)
                    if model.scanning {
                        HStack(spacing: 8) {
                            ProgressView(value: model.progress)
                                .progressViewStyle(.linear).tint(Theme.accent).frame(width: 140)
                            Text(t(model.phaseKey)).font(.system(size: 10)).foregroundStyle(.secondary)
                            Button(t("common.cancelScan")) { model.cancelScan() }
                                .buttonStyle(.bordered).controlSize(.small)
                        }
                    } else {
                        Text(t("scan.none")).font(.system(size: 10)).foregroundStyle(.tertiary)
                    }
                }
                Spacer()
                Button {
                    model.refreshProcesses()
                } label: {
                    Label(t("proc.refresh"), systemImage: "arrow.clockwise").font(.system(size: 11))
                }
                .buttonStyle(.bordered)
            }
            .padding(.horizontal, 28)

            Text(t("proc.top")).font(.system(size: 11, weight: .semibold)).padding(.horizontal, 28)

            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(model.procs) { p in
                        HStack(spacing: 10) {
                            Text(p.name).font(.system(size: 11)).lineLimit(1).frame(width: 170, alignment: .leading)
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.primary.opacity(0.05))
                                    Capsule()
                                        .fill(p.name.contains("LeleleCleaner")
                                              ? Theme.accent
                                              : Theme.accent.opacity(0.45))
                                        .frame(width: max(3, geo.size.width * CGFloat(Double(p.rss) / Double(maxRSS))))
                                }
                            }
                            .frame(height: 7)
                            Text(humanSize(p.rss))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 72, alignment: .trailing)
                            Text("\(p.pid)").font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(.tertiary).frame(width: 52, alignment: .trailing)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.025)))
                    }
                }
                .padding(.horizontal, 28)
            }
            Spacer(minLength: 8)
        }
        .padding(.top, 4)
        .onAppear {
            model.refreshProcesses()
            timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
                Task { @MainActor in model.refreshProcesses() }
            }
        }
        .onDisappear { timer?.invalidate(); timer = nil }
    }
}

// MARK: 快照

struct SnapPane: View {
    @State private var snaps: [String] = []
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(t("tools.snapHint")).font(.system(size: 10.5)).foregroundStyle(.tertiary)
            if loading {
                ProgressView().controlSize(.small)
            } else if snaps.isEmpty {
                Text(t("tools.snapNone")).font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                Text("\(snaps.count) \(t("common.items"))")
                    .font(.system(size: 12, weight: .semibold))
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(snaps, id: \.self) { s in
                            HStack(spacing: 8) {
                                Image(systemName: "clock.arrow.circlepath").font(.system(size: 10)).foregroundStyle(.tertiary)
                                Text(s.replacingOccurrences(of: "com.apple.TimeMachine.", with: "")
                                    .replacingOccurrences(of: ".local", with: ""))
                                    .font(.system(size: 11.5, design: .monospaced))
                                Spacer()
                            }
                            .padding(.vertical, 5).padding(.horizontal, 10)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.04)))
                        }
                    }
                }
                HStack {
                    Text("/usr/bin/tmutil deletelocalsnapshots <date>")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Button(t("common.copy")) {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString("/usr/bin/tmutil deletelocalsnapshots ", forType: .string)
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 28)
        .onAppear {
            Task {
                let s = await Task.detached { Scanner.snapshots() }.value
                snaps = s
                loading = false
            }
        }
    }
}

// MARK: 系统

struct SysPane: View {
    @ObservedObject var model: AppModel
    @State private var mem: (total: Int64, free: Int64) = (0, 0)
    @State private var trash: (size: Int64, count: Int) = (0, 0)
    @State private var logins: [String] = []
    @State private var confirmEmpty = false

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(t("tools.sysMem")).font(.system(size: 12, weight: .semibold))
                            Spacer()
                            Text("\(humanSize(mem.total - mem.free)) / \(humanSize(mem.total))")
                                .font(.system(size: 11, design: .rounded)).foregroundStyle(.secondary)
                        }
                        bar(Double(mem.total - mem.free) / Double(max(1, mem.total)))
                    }
                }

                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(t("tools.sysDisk")).font(.system(size: 12, weight: .semibold))
                            Spacer()
                            Text("\(humanSize(model.volume.used)) / \(humanSize(model.volume.total))")
                                .font(.system(size: 11, design: .rounded)).foregroundStyle(.secondary)
                        }
                        bar(model.volume.total > 0 ? Double(model.volume.used) / Double(model.volume.total) : 0)
                    }
                }

                Card {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t("tools.sysTrash")).font(.system(size: 12, weight: .semibold))
                            Text("\(trash.count) \(t("common.items")) · \(humanSize(trash.size))")
                                .font(.system(size: 10.5)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(t("common.open")) {
                            NSWorkspace.shared.open(URL(fileURLWithPath: "\(NSHomeDirectory())/.Trash"))
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                        Button(t("common.emptyTrash")) { confirmEmpty = true }
                            .buttonStyle(.bordered).controlSize(.small).tint(Theme.risky)
                    }
                }

                Card {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(t("tools.sysLogin")) · \(logins.count)")
                            .font(.system(size: 12, weight: .semibold))
                        if logins.isEmpty {
                            Text(t("common.none")).font(.system(size: 10.5)).foregroundStyle(.tertiary)
                        } else {
                            ForEach(logins.prefix(12), id: \.self) { l in
                                Text(l).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 20)
        }
        .onAppear(perform: reload)
        .alert(t("common.emptyTrash"), isPresented: $confirmEmpty) {
            Button(t("common.cancel"), role: .cancel) {}
            Button(t("common.delete"), role: .destructive) {
                _ = Scanner.emptyTrash()
                reload()
            }
        } message: {
            Text(t("tools.sysTrash") + " · " + humanSize(trash.size))
        }
    }

    private func bar(_ v: Double) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.06))
                Capsule().fill(Theme.accent.opacity(0.8))
                    .frame(width: max(3, geo.size.width * min(1, max(0, v))))
            }
        }
        .frame(height: 7)
    }

    private func reload() {
        Task {
            let m = await Task.detached { Scanner.memory() }.value
            let tr = await Task.detached { Scanner.trashSize() }.value
            let lg = await Task.detached { Scanner.loginItems() }.value
            mem = m; trash = tr; logins = lg
            model.refreshVolume()
        }
    }
}

// MARK: - 历史

struct HistoryView: View {
    @ObservedObject var model: AppModel
    @State private var entries: [HistoryEntry] = []

    private var total: Int64 { entries.reduce(0) { $0 + $1.freed } }

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(title: t("hist.title"), subtitle: t("hist.subtitle"), trailing: nil)

            HStack(spacing: 16) {
                Card {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t("hist.total")).font(.system(size: 11)).foregroundStyle(.secondary)
                        Text(humanSize(total)).font(.system(size: 20, weight: .bold, design: .rounded))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Card {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t("hist.times")).font(.system(size: 11)).foregroundStyle(.secondary)
                        Text("\(entries.count)").font(.system(size: 20, weight: .bold, design: .rounded))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 12)

            if entries.isEmpty {
                Spacer()
                Text(t("hist.none")).font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(entries) { e in
                            HStack(spacing: 10) {
                                Image(systemName: "trash.circle").font(.system(size: 14)).foregroundStyle(Theme.accent.opacity(0.7))
                                Text(Self.df.string(from: e.date)).font(.system(size: 11.5))
                                Text("\(e.items) \(t("common.items"))").font(.system(size: 10.5)).foregroundStyle(.secondary)
                                Spacer()
                                Text(humanSize(e.freed)).font(.system(size: 12, weight: .medium, design: .rounded))
                            }
                            .padding(.horizontal, 10).padding(.vertical, 8)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
                }
            }
        }
        .onAppear { entries = Scanner.loadHistory() }
    }

    static let df: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()
}
