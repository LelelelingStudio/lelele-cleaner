import SwiftUI
import AppKit

// MARK: - 配色

enum Theme {
    static let accent = Color(red: 0.09, green: 0.62, blue: 0.58)
    static let accentSoft = Color(red: 0.09, green: 0.62, blue: 0.58).opacity(0.12)
    static let safe = Color(red: 0.16, green: 0.60, blue: 0.36)
    static let care = Color(red: 0.85, green: 0.55, blue: 0.10)
    static let risky = Color(red: 0.85, green: 0.33, blue: 0.20)
    static let cardBG = Color(nsColor: .controlBackgroundColor)
    static let nsAccent = NSColor(calibratedRed: 0.09, green: 0.62, blue: 0.58, alpha: 1)
}

// MARK: - 状态

@MainActor
final class AppModel: ObservableObject {
    @Published var volume = VolumeInfo(total: 0, free: 0)
    @Published var cacheItems: [ScanItem] = []
    @Published var orphanItems: [ScanItem] = []
    @Published var largeItems: [ScanItem] = []
    @Published var categories: [Category] = []
    @Published var typeBuckets: [TypeBucket] = []

    @Published var scanning = false
    @Published var statusText = ""
    @Published var progress: Double = 0
    @Published var phaseKey: String = ""
    @Published var scannedOnce = false
    @Published var protectedPaths: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "protectedPaths") ?? [])

    @Published var selection = Set<String>()
    @Published var largeMinMB = 200

    @Published var mapRoot: DiskNode? = nil
    @Published var mapTrail: [(name: String, path: String)] = []
    @Published var mapDepth = 3
    /// 本次运行里扫过的「根 → 体积表」，最多留 3 份；钻到根目录外再回来也不用重扫
    var mapSizeCache: [String: [String: Int64]] = [:]
    @Published var mapLoading = false
    @Published var mapProgress: Double = 0
    @Published var mapFoldersDone = 0
    private var mapRequest = 0
    private var mapSizes: [String: Int64] = [:]
    private var mapSizesRoot: String = ""
    private var mapTops: [(name: String, path: String, size: Int64)] = []

    // 思维导图：悬停路径（地图与导图共用）+ 折叠状态（扫描结束也不会被重置）
    @Published var mapHoverPath: String? = nil
    @Published var mapCollapsed: Set<String> = []

    /// 上一轮清理的空间账本
    @Published var lastPermanentFreed: Int64 = 0
    @Published var lastTrashedSize: Int64 = 0
    @Published var lastRoundSummary: String = ""

    // 扫描进程
    @Published var scanTask: Task<Void, Never>? = nil
    var scanToken: CancelToken? = nil

    // 查重
    @Published var dupContent: [DupGroup] = []
    @Published var dupNames: [DupGroup] = []
    @Published var dupLoading = false
    @Published var dupScanned = false
    var dupToken: CancelToken? = nil

    // 进程与内存
    @Published var procs: [ProcInfo] = []
    @Published var ownMem: Int64 = 0

    // 扫描期间阻止 App Nap 把任务挂起
    private var activity: NSObjectProtocol? = nil
    private func beginActivity() {
        guard activity == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep],
            reason: "Lelele Cleaner scanning")
    }
    private func endActivity() {
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
    }

    var cleanItems: [ScanItem] { cacheItems + orphanItems }
    var selectedItems: [ScanItem] { cleanItems.filter { selection.contains($0.path) } }
    var selectedSize: Int64 { selectedItems.reduce(0) { $0 + $1.size } }
    /// 概览上的「可清理」= 可安全清的缓存 + 卸载残留。
    /// 需要确认的（浏览器缓存、npm/Playwright 这类）不算进来，避免数字虚高；
    /// 它们在清理页仍然能看到，带「需确认」标记。
    var reclaimable: Int64 {
        cacheItems.filter { $0.risk == .safe }.reduce(0) { $0 + $1.size }
            + orphanItems.reduce(0) { $0 + $1.size }
    }
    var largeTotal: Int64 { largeItems.reduce(0) { $0 + $1.size } }

    func refreshVolume() { volume = Scanner.volume() }

    func loadCategories() {
        Task {
            let list = await Task.detached(priority: .utility) { Scanner.topLevelUsage() }.value
            categories = list
            let types = await Task.detached(priority: .utility) { Scanner.fileTypeUsage() }.value
            typeBuckets = types
        }
    }

    func fullScan() {
        guard !scanning else { return }
        scanning = true
        selection.removeAll()
        progress = 0.02
        phaseKey = "phase.cache"
        let token = CancelToken()
        scanToken = token
        beginActivity()
        scanTask = Task {
            statusText = t("common.loading")
            let cache = await Task.detached(priority: .userInitiated) {
                Scanner.cacheItems(token: token)
            }.value
            if token.isCancelled { finishCancel(); return }
            cacheItems = cache
            progress = 0.35
            phaseKey = "phase.orphan"
            let orphan = await Task.detached(priority: .userInitiated) {
                Scanner.orphanItems(token: token)
            }.value
            if token.isCancelled { finishCancel(); return }
            orphanItems = orphan
            progress = 0.6
            phaseKey = "phase.large"
            statusText = t("files.scanning")
            let minMB = largeMinMB
            let large = await Task.detached(priority: .userInitiated) { () -> [ScanItem] in
                Scanner.largeFiles(minMB: minMB, token: token)
            }.value
            if token.isCancelled { finishCancel(); return }
            largeItems = large
            progress = 0.9
            selection = Set(cache.filter { $0.risk == .safe && !protectedPaths.contains($0.path) }.map { $0.path })
            refreshVolume()
            loadCategories()
            progress = 1
            phaseKey = "phase.done"
            scanning = false
            scannedOnce = true
            statusText = ""
            scanTask = nil
            endActivity()
        }
    }

    func cancelScan() {
        scanToken?.cancel()
        scanTask?.cancel()
        finishCancel()
    }

    private func finishCancel() {
        scanToken?.cancel()
        endActivity()
        scanning = false
        statusText = ""
        phaseKey = "phase.cancelled"
        scanTask = nil
    }

    func rescanLarge() {
        let token = CancelToken()
        Task {
            statusText = t("files.scanning")
            let minMB = largeMinMB
            let large = await Task.detached(priority: .userInitiated) { () -> [ScanItem] in
                Scanner.largeFiles(minMB: minMB, token: token)
            }.value
            largeItems = large
            statusText = ""
        }
    }

    func loadDuplicates() {
        guard !dupLoading else { return }
        dupLoading = true
        dupScanned = false
        let token = CancelToken()
        dupToken = token
        beginActivity()
        Task {
            let content = await Task.detached(priority: .utility) {
                Scanner.duplicates(token: token)
            }.value
            let names = await Task.detached(priority: .utility) {
                Scanner.sameNameGroups(token: token)
            }.value
            dupContent = content
            dupNames = names
            dupScanned = true
            dupLoading = false
            dupToken = nil
            endActivity()
        }
    }

    func cancelDuplicates() {
        dupToken?.cancel()
        dupLoading = false
        endActivity()
    }

    func refreshProcesses() {
        Task {
            let list = await Task.detached(priority: .utility) { Scanner.processes(limit: 12) }.value
            let own = await Task.detached(priority: .utility) { Scanner.ownMemory() }.value
            procs = list
            ownMem = own
        }
    }

    func toggleProtect(_ path: String) {
        if protectedPaths.contains(path) { protectedPaths.remove(path) } else { protectedPaths.insert(path) }
        UserDefaults.standard.set(Array(protectedPaths), forKey: "protectedPaths")
        if protectedPaths.contains(path) { selection.remove(path) }
    }

    func exportReport() -> URL? {
        Scanner.exportReport(cache: cacheItems, orphan: orphanItems, large: largeItems, volume: volume)
    }

    func loadMap(root: String, depth: Int? = nil, force: Bool = false, pushTrail: Bool = true) {
        let d = max(1, min(8, depth ?? mapDepth))
        mapDepth = d
        let norm = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath().path

        if pushTrail, let cur = mapRoot, cur.path != norm {
            mapTrail.append((cur.name, cur.path))
        }

        // 这个目录已经扫过：直接从内存里的「路径 → 体积」表切片。
        // 改层级 / 返回上一级 / 再次进入 都走这里，毫秒级，不重新扫盘。
        // 同一个根、或这个根的子孙目录：都能直接用已有数据切片（钻取不用重扫）
        if !force, !mapSizes.isEmpty,
           norm == mapSizesRoot || norm.hasPrefix(mapSizesRoot + "/") {
            let sliced = Scanner.treeFromSizes(root: norm, sizes: mapSizes, depth: d)
            // 体积表里没有这个目录（或整块是 0）而它其实有东西 —— 补扫这一层，
            // 别让「上层几十 M、点进去 0 B」再出现
            let listing = (try? FileManager.default.contentsOfDirectory(atPath: norm)) ?? []
            let hasKids = listing.contains { $0 != ".DS_Store" }
            if sliced.size == 0, hasKids {
                loadMap(root: norm, depth: d, force: true, pushTrail: false)
                return
            }
            mapRoot = sliced
            mapLoading = false
            mapProgress = 1
            return
        }

        // 之前扫过同一个目录（但已经钻到根目录外）：直接拿会话里那份体积表
        if !force, let cached = mapSizeCache[norm] {
            mapSizes = cached
            mapSizesRoot = norm
            mapRoot = Scanner.treeFromSizes(root: norm, sizes: cached, depth: d)
            mapLoading = false
            mapProgress = 1
            return
        }

        mapLoading = true
        mapProgress = 0
        mapFoldersDone = 0
        mapRequest += 1
        beginActivity()
        let req = mapRequest
        let token = CancelToken()

        // 先把顶层目录骨架画出来（体积暂记 0），扫到哪个填哪个
        mapTops = []
        for e in Scanner.directEntries(norm) where e.isDir && e.name != ".DS_Store" {
            let p = norm.hasSuffix("/") ? norm + e.name : norm + "/" + e.name
            mapTops.append((e.name, p, 0))
        }
        mapRoot = DiskNode(name: (norm as NSString).lastPathComponent, path: norm, size: 0,
                           children: mapTops.map { DiskNode(name: $0.name, path: $0.path, size: 0) })
        mapSizesRoot = norm
        mapSizes = [:]

        Task {
            var scanned: [String: Int64] = [:]
            let node = await Task.detached(priority: .userInitiated) { () -> DiskNode in
                Scanner.diskTree(root: norm, depth: d, useCache: !force, token: token, progress: { p, done in
                    Task { @MainActor in
                        guard req == self.mapRequest else { return }
                        if p > self.mapProgress { self.mapProgress = p }
                        if done > 0 { self.mapFoldersDone = done }
                    }
                }, onFolder: { name, path, size, done, total in
                    Task { @MainActor in
                        guard req == self.mapRequest else { return }
                        self.mapProgress = Double(done) / Double(max(1, total))
                        self.mapFoldersDone = done
                        self.fillTop(name: name, path: path, size: size)
                    }
                }, onSizes: { sizes in
                    scanned = sizes
                })
            }.value
            guard req == mapRequest else { return }
            mapRoot = node
            if scanned.isEmpty { scanned = Scanner.loadSizeMap(root: norm, maxAge: 3600) ?? [:] }
            mapSizes = scanned
            mapSizesRoot = norm
            if !scanned.isEmpty {
                if mapSizeCache.count >= 3 { mapSizeCache.removeAll() }
                mapSizeCache[norm] = scanned
            }
            mapProgress = 1
            mapLoading = false
            endActivity()
        }
    }

    /// 流式：某个顶层目录算完了，立刻把它的大小画上去并按体积重排
    private func fillTop(name: String, path: String, size: Int64) {
        if let i = mapTops.firstIndex(where: { $0.path == path }) {
            mapTops[i].size = size
        } else {
            mapTops.append((name, path, size))
        }
        let kids = mapTops.sorted { $0.size > $1.size }
            .map { DiskNode(name: $0.name, path: $0.path, size: $0.size) }
        guard let cur = mapRoot else { return }
        mapRoot = DiskNode(name: cur.name, path: cur.path,
                           size: kids.reduce(0) { $0 + $1.size }, children: kids)
    }

    /// 点击方块：进入这个文件夹，按当前层级重新扫描它的结构
    func drill(into node: DiskNode) {
        // 手上已经有全量体积表时，进入子目录只是内存切片，不需要重新扫盘
        loadMap(root: node.path, force: false)
    }

    func mapUp() {
        guard let last = mapTrail.popLast() else { return }
        loadMap(root: last.path, force: false, pushTrail: false)
    }

    func mapHome() {
        mapTrail.removeAll()
        loadMap(root: NSHomeDirectory(), force: false, pushTrail: false)
    }

    var currentMapNode: DiskNode? { mapRoot }

    func setDepth(_ d: Int) {
        mapDepth = max(1, min(8, d))
        guard let cur = mapRoot else { return }
        loadMap(root: cur.path, depth: mapDepth, force: false, pushTrail: false)
    }

    /// 删除策略（1.3 起）
    /// - 可再生垃圾（缓存类 + 风险「安全」）：**彻底删除**，不备份、不进废纸篓、不记录路径
    /// - 其它（残留、大文件、注意/谨慎项）：移入 `deleted by LeleleCleaner`，可手动拖回
    func trash(_ items: [ScanItem]) async -> (moved: Int, failed: Int, size: Int64) {
        func regenerable(_ i: ScanItem) -> Bool { i.kind == .cache && i.risk == .safe }
        let permanent = items.filter(regenerable)
        let keep = items.filter { !regenerable($0) }
        let permanentPaths = permanent.map { $0.path }
        let keepPaths = keep.map { $0.path }
        let keepSize = keep.reduce(Int64(0)) { $0 + $1.size }

        let r = await Task.detached(priority: .userInitiated) { () -> (moved: Int, failed: Int, freed: Int64) in
            let del = Scanner.deletePermanently(permanentPaths)
            let trashed = Scanner.trashPaths(keepPaths, subfolder: "Clean")
            return (del.ok + trashed, del.failed + (keepPaths.count - trashed), del.freed)
        }.value

        if r.moved > 0 {
            Scanner.appendHistory(HistoryEntry(date: Date(), items: r.moved, freed: r.freed + keepSize))
        }
        lastPermanentFreed = r.freed
        lastTrashedSize = keepSize
        cacheItems.removeAll { items.contains($0) }
        orphanItems.removeAll { items.contains($0) }
        selection.subtract(Set(items.map { $0.path }))
        refreshVolume()
        return (r.moved, r.failed, r.freed + keepSize)
    }
}

// MARK: - 根视图

struct RootView: View {
    @StateObject private var model = AppModel()
    @StateObject private var updater = Updater()
    @AppStorage("lc.lang") private var langSel = "auto"
    @State private var page: Page = Page(rawValue: ProcessInfo.processInfo.environment["LEL_PAGE"] ?? "overview") ?? .overview
    @State private var guide: GuideKind? = nil
    // 新版本横幅：一次窗口只播一次，8 秒自动收
    @State private var bannerOn = false
    @State private var bannerShownThisOpen = false
    @State private var bannerToken = 0

    enum GuideKind: Equatable {
        case basic
        case advanced
        case returning([FeatureID])
    }

    enum Page: String, CaseIterable, Identifiable {
        case overview, clean, map, files, tools, terminal, system, permissions, history, about
        var id: String { rawValue }
        var title: String {
            switch self {
            case .overview: return t("nav.overview")
            case .clean: return t("nav.clean")
            case .map: return t("nav.map")
            case .files: return t("nav.files")
            case .tools: return t("nav.tools")
            case .terminal: return t("nav.terminal")
            case .system: return t("nav.system")
            case .permissions: return t("nav.permissions")
            case .history: return t("nav.history")
            case .about: return t("nav.about")
            }
        }
        var feature: FeatureID {
            switch self {
            case .overview, .about: return .overview
            case .clean: return .clean
            case .map: return .map
            case .files: return .files
            case .tools: return .dupes
            case .terminal: return .cli
            case .system, .permissions: return .overview
            case .history: return .history
            }
        }
        var icon: String {
            switch self {
            case .overview: return "square.grid.2x2"
            case .clean: return "sparkles"
            case .map: return "square.split.2x2"
            case .files: return "doc.on.doc"
            case .tools: return "wrench.and.screwdriver"
            case .terminal: return "terminal"
            case .system: return "gearshape"
            case .permissions: return "checkmark.shield"
            case .history: return "clock.arrow.circlepath"
            case .about: return "info.circle"
            }
        }
    }

    /// 有新版本时从顶部滑下来 8 秒，期间点「查看」直接开更新弹窗
    private func flashBanner(after delay: Double) {
        guard updater.hasUpdate, !bannerShownThisOpen else { return }
        bannerShownThisOpen = true
        bannerToken += 1
        let token = bannerToken
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard bannerToken == token, updater.hasUpdate else { return }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { bannerOn = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                guard bannerToken == token else { return }
                withAnimation(.easeInOut(duration: 0.25)) { bannerOn = false }
            }
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            HStack(spacing: 0) {
                sidebar
                Divider().opacity(0.5)
                content
            }
            if bannerOn {
                UpdateBanner(updater: updater) {
                    withAnimation(.easeInOut(duration: 0.2)) { bannerOn = false }
                    updater.showSheet = true
                } onClose: {
                    withAnimation(.easeInOut(duration: 0.2)) { bannerOn = false }
                }
                .padding(.top, 10)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(minWidth: 960, minHeight: 640)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            model.refreshVolume()
            // 旧回收目录并入新目录（只做一次，只移动不删除）
            if !UserDefaults.standard.bool(forKey: "lc.trashMigrated") {
                UserDefaults.standard.set(true, forKey: "lc.trashMigrated")
                Task.detached(priority: .utility) { Scanner.migrateLegacyTrash() }
            }
            // 首次启动先走一遍「权限体检」，之后不再零散弹窗
            if !UserDefaults.standard.bool(forKey: "lc.permsAsked"),
               ProcessInfo.processInfo.environment["LEL_NOPERM"] != "1",
               ProcessInfo.processInfo.environment["LEL_PAGE"] == nil {
                page = .permissions
            }
            if !model.scannedOnce, page == .overview || page == .clean { model.fullScan() }
            GuideStore.shared.touch(page.feature)
            evaluateGuide()
            updater.autoCheck()
        }
        .sheet(isPresented: $updater.showSheet) {
            UpdateSheet(updater: updater)
        }
        .onChange(of: updater.availableVersion) { v in
            if !v.isEmpty {
                flashBanner(after: 0.4)
                if ProcessInfo.processInfo.environment["LEL_SHOWUPD"] == "1" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { updater.showSheet = true }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("lc.windowOpened"))) { _ in
            bannerShownThisOpen = false
            flashBanner(after: 0.1)
        }
        .onChange(of: page) { p in GuideStore.shared.touch(p.feature) }
        .overlay {
            switch guide {
            case .basic:
                OnboardingView(pages: GuideScript.basic, badgeKey: "guide.badge") {
                    GuideStore.shared.markBasicDone()
                    withAnimation(.easeOut(duration: 0.2)) { guide = nil }
                }
                .transition(.opacity)
            case .advanced:
                OnboardingView(pages: GuideScript.advanced, badgeKey: "guide.badge.adv") {
                    GuideStore.shared.markAdvancedDone()
                    withAnimation(.easeOut(duration: 0.2)) { guide = nil }
                }
                .transition(.opacity)
            case .returning(let fs):
                ReturnReminderView(features: fs, onClose: {
                    GuideStore.shared.markNudged(fs)
                    withAnimation(.easeOut(duration: 0.2)) { guide = nil }
                }, onGo: { f in
                    GuideStore.shared.markNudged(fs)
                    GuideStore.shared.touch(f)
                    withAnimation(.easeOut(duration: 0.2)) {
                        guide = nil
                        if let p = Page(rawValue: f.page) { page = p }
                    }
                })
            case nil:
                EmptyView()
            }
        }
    }

    private func evaluateGuide() {
        let store = GuideStore.shared
        if ProcessInfo.processInfo.environment["LEL_NOGUIDE"] == "1" { guide = nil; return }
        if let forced = ProcessInfo.processInfo.environment["LEL_GUIDE"] {
            switch forced {
            case "basic": guide = .basic; return
            case "advanced": guide = .advanced; return
            case "return": guide = .returning(FeatureID.allCases.filter { [.map, .dupes, .cli].contains($0) }); return
            default: break
            }
        }
        if !store.basicDone {
            guide = .basic
        } else if store.shouldShowAdvanced() {
            guide = .advanced
        } else {
            let dormant = store.dormantFeatures()
            guide = dormant.isEmpty ? nil : .returning(dormant)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(t("app.name")).font(.system(size: 14, weight: .semibold))
                    Text(t("app.tagline")).font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 40)
            .padding(.bottom, 18)

            VStack(spacing: 3) {
                ForEach(Page.allCases) { p in
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) { page = p }
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: p.icon)
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: 18)
                            Text(p.title).font(.system(size: 13, weight: page == p ? .semibold : .regular))
                            Spacer()
                        }
                        .padding(.vertical, 7)
                        .padding(.horizontal, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(page == p ? Color.primary.opacity(0.08) : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .foregroundStyle(page == p ? .primary : .secondary)
                }
            }
            .padding(.horizontal, 8)

            Spacer()

            if model.scanning {
                ScanProgressBar(
                    label: t(model.phaseKey),
                    detail: model.statusText,
                    progress: model.progress,
                    onCancel: { model.cancelScan() },
                    compact: true
                )
                .padding(.horizontal, 16).padding(.bottom, 14)
            } else if !model.statusText.isEmpty {
                ScanProgressBar(label: model.statusText, progress: nil, compact: true)
                    .padding(.horizontal, 16).padding(.bottom, 14)
            }

            // 有新版本：左下角一个绿色小胶囊，点开看详情
            if updater.hasUpdate {
                Button {
                    updater.showSheet = true
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                        VStack(alignment: .leading, spacing: 0) {
                            Text(t("update.available"))
                                .font(.system(size: 11.5, weight: .semibold))
                            Text("v" + updater.availableVersion)
                                .font(.system(size: 9.5))
                                .opacity(0.75)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 7)
                    .padding(.horizontal, 10)
                    .foregroundStyle(.white)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(LinearGradient(colors: [Theme.accent.opacity(0.95), Theme.accent.opacity(0.75)],
                                                 startPoint: .top, endPoint: .bottom))
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
                .transition(.opacity)
            }

            Button {
                updater.showSheet = true
                updater.check()
            } label: {
                HStack(spacing: 6) {
                    Text("v\(updater.currentVersion)")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                    if updater.hasUpdate {
                        Text(t("update.badge"))
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(Theme.accent))
                    } else {
                        Text("Lelele")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.quaternary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(t("update.check"))
            .padding(.horizontal, 18)
            .padding(.bottom, 16)
        }
        .frame(width: 208)
        .background(.regularMaterial)
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .overview:
            OverviewView(model: model) { page = .clean }
        case .clean:
            CleanView(model: model)
        case .map:
            TreemapView(model: model)
        case .files:
            LargeFilesView(model: model)
        case .tools:
            ToolsView(model: model)
        case .terminal:
            TerminalView(model: model)
        case .system:
            SystemView(updater: updater)
        case .permissions:
            PermissionCenterView(onDone: { page = .overview })
        case .history:
            HistoryView(model: model)
        case .about:
            AboutView(onGuide: {
                GuideStore.shared.resetGuide()
                guide = .basic
            }, updater: updater)
        }
    }
}

// MARK: - 通用组件

struct PageHeader: View {
    var title: String
    var subtitle: String
    var trailing: AnyView? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 24, weight: .bold))
                Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            if let trailing { trailing }
        }
        .padding(.horizontal, 28)
        .padding(.top, 30)
        .padding(.bottom, 16)
    }
}

struct Card<Content: View>: View {
    var body_content: Content
    init(@ViewBuilder content: () -> Content) { self.body_content = content() }
    var body: some View {
        body_content
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Theme.cardBG)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
            )
    }
}

struct RiskDot: View {
    var risk: Risk
    var color: Color {
        switch risk {
        case .safe: return Theme.safe
        case .care: return Theme.care
        case .data: return Theme.risky
        }
    }
    var body: some View {
        Text(risk.title)
            .font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 7).padding(.vertical, 2.5)
            .background(Capsule().fill(color.opacity(0.14)))
            .foregroundStyle(color)
    }
}

// MARK: - 概览

struct OverviewView: View {
    @ObservedObject var model: AppModel
    var goClean: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHeader(title: t("ov.title"), subtitle: t("app.tagline"),
                           trailing: AnyView(
                            HStack(spacing: 8) {
                                Button {
                                    if let url = model.exportReport() {
                                        NSWorkspace.shared.activateFileViewerSelecting([url])
                                    }
                                } label: {
                                    Label(t("common.export"), systemImage: "square.and.arrow.up")
                                        .font(.system(size: 11.5))
                                }
                                .buttonStyle(.bordered)
                                .disabled(model.scanning)

                                Button {
                                    model.fullScan()
                                } label: {
                                    Label(model.scanning ? t("ov.scanning") : t("ov.scanAll"),
                                          systemImage: "arrow.triangle.2.circlepath")
                                        .font(.system(size: 11.5, weight: .medium))
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(Theme.accent)
                                .disabled(model.scanning)
                            }
                           ))

                if model.scanning {
                    HStack(spacing: 10) {
                        ProgressView(value: model.progress)
                            .progressViewStyle(.linear)
                            .tint(Theme.accent)
                        Text(t(model.phaseKey))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 130, alignment: .leading)
                    }
                    .padding(.horizontal, 28)
                    .padding(.top, -6)
                }

                TrendCard()
                    .padding(.horizontal, 28)

                HStack(alignment: .top, spacing: 16) {
                    diskCard
                    VStack(spacing: 16) {
                        statCard(t("ov.quickClean"), humanSize(model.reclaimable),
                                 t("ov.quickCleanHint"), "sparkles", Theme.accent) { goClean() }
                        statCard(t("ov.orphans"), humanSize(model.orphanItems.reduce(0) { $0 + $1.size }),
                                 t("ov.orphansHint"), "questionmark.folder", Theme.risky) { goClean() }
                    }
                    .frame(width: 250)
                }
                .padding(.horizontal, 28)

                HStack(alignment: .top, spacing: 16) {
                    typeCard
                    categoriesCard
                }
                .padding(.horizontal, 28)

                Spacer(minLength: 20)
            }
        }
    }

    private var diskCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                Text(t("ov.disk")).font(.system(size: 13, weight: .semibold))
                HStack(spacing: 22) {
                    ZStack {
                        Circle()
                            .stroke(Color.primary.opacity(0.07), lineWidth: 14)
                        Circle()
                            .trim(from: 0, to: ratio)
                            .stroke(
                                LinearGradient(colors: [Theme.accent, Theme.accent.opacity(0.55)],
                                               startPoint: .top, endPoint: .bottom),
                                style: StrokeStyle(lineWidth: 14, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                        VStack(spacing: 1) {
                            Text("\(Int(ratio * 100))%")
                                .font(.system(size: 22, weight: .bold, design: .rounded))
                            Text(t("ov.used")).font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 118, height: 118)

                    VStack(alignment: .leading, spacing: 10) {
                        infoRow(t("ov.used"), humanSize(model.volume.used), Theme.accent)
                        infoRow(t("ov.free"), humanSize(model.volume.free), Color.secondary)
                        infoRow(t("common.total"), humanSize(model.volume.total), Color.secondary)
                    }
                    Spacer()
                }
            }
        }
    }

    private var ratio: CGFloat {
        guard model.volume.total > 0 else { return 0 }
        return CGFloat(model.volume.used) / CGFloat(model.volume.total)
    }

    private func infoRow(_ title: String, _ value: String, _ color: Color) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).font(.system(size: 11.5)).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
            Text(value).font(.system(size: 12.5, weight: .medium, design: .rounded))
        }
    }

    private func statCard(_ title: String, _ value: String, _ hint: String,
                          _ icon: String, _ tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Card {
                HStack(spacing: 12) {
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(tint)
                        .frame(width: 34, height: 34)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tint.opacity(0.12)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.system(size: 11.5)).foregroundStyle(.secondary)
                        Text(value).font(.system(size: 16, weight: .semibold, design: .rounded))
                        Text(hint).font(.system(size: 9.5)).foregroundStyle(.tertiary)
                    }
                    Spacer()
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var typeCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(t("ov.typeChart")).font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text(t("ov.typeHint")).font(.system(size: 9.5)).foregroundStyle(.tertiary)
                }
                if model.typeBuckets.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(t("common.loading")).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .frame(height: 120)
                } else {
                    HStack(spacing: 14) {
                        TypeDonut(buckets: model.typeBuckets)
                            .frame(width: 118, height: 118)
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(model.typeBuckets.prefix(6)) { b in
                                HStack(spacing: 6) {
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(Treemap.color(b.index, 0))
                                        .frame(width: 8, height: 8)
                                    Text(b.name).font(.system(size: 10.5))
                                    Spacer()
                                    Text(humanSize(b.size))
                                        .font(.system(size: 10, design: .rounded))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: 360)
    }

    private var categoriesCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(t("ov.byCategory")).font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text(t("ov.byCategoryHint")).font(.system(size: 10)).foregroundStyle(.tertiary)
                }
                if model.categories.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(t("common.loading")).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(model.categories) { c in
                        HStack(spacing: 10) {
                            Text(c.name).font(.system(size: 11.5)).frame(width: 92, alignment: .leading)
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.primary.opacity(0.06))
                                    Capsule()
                                        .fill(LinearGradient(colors: [Theme.accent.opacity(0.85), Theme.accent.opacity(0.45)],
                                                             startPoint: .leading, endPoint: .trailing))
                                        .frame(width: max(3, geo.size.width * ratio(c.size)))
                                }
                            }
                            .frame(height: 7)
                            Text(humanSize(c.size))
                                .font(.system(size: 11, design: .rounded))
                                .foregroundStyle(.secondary)
                                .frame(width: 66, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }

    private func ratio(_ size: Int64) -> CGFloat {
        let maxV = model.categories.first?.size ?? 1
        guard maxV > 0 else { return 0 }
        return CGFloat(size) / CGFloat(maxV)
    }
}

// MARK: - 清理

struct CleanView: View {
    @ObservedObject var model: AppModel
    @State private var filter: Int = 0
    @State private var adv = ItemFilter()
    @State private var showFilter = false
    @State private var query = ""
    @State private var confirm = false
    @State private var toast: String? = nil

    private var items: [ScanItem] {
        var base: [ScanItem]
        switch filter {
        case 1: base = model.cacheItems
        case 2: base = model.orphanItems
        default: base = model.cleanItems
        }
        base = adv.apply(base)
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter { $0.name.lowercased().contains(q) || $0.path.lowercased().contains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(
                title: t("clean.title"),
                subtitle: t("clean.subtitle"),
                trailing: AnyView(
                    HStack(spacing: 8) {
                        Button(t("common.selectAll")) {
                            model.selection.formUnion(items.map { $0.path })
                        }
                        .buttonStyle(.bordered)
                        Button(t("common.selectNone")) { model.selection.removeAll() }
                            .buttonStyle(.bordered)
                    }
                    .font(.system(size: 11))
                )
            )

            if model.scanning {
                HStack(spacing: 10) {
                    ProgressView(value: model.progress)
                        .progressViewStyle(.linear)
                        .tint(Theme.accent)
                    Text(t(model.phaseKey))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 130, alignment: .leading)
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 10)
            }

            HStack(spacing: 8) {
                segButton(t("clean.filter.all"), 0, count: model.cleanItems.count)
                segButton(t("clean.filter.cache"), 1, count: model.cacheItems.count)
                segButton(t("clean.filter.orphan"), 2, count: model.orphanItems.count)
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(.tertiary)
                    TextField(t("clean.searchPlaceholder"), text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .frame(width: 150)
                }
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(Capsule().fill(Color.primary.opacity(0.05)))

                Button {
                    showFilter.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                            .font(.system(size: 10.5))
                        Text(t("filter.button"))
                            .font(.system(size: 10.5, weight: adv.isActive ? .semibold : .regular))
                        if adv.isActive {
                            Circle().fill(Theme.accent).frame(width: 5, height: 5)
                        }
                    }
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(Capsule().fill(adv.isActive ? Theme.accentSoft : Color.primary.opacity(0.05)))
                    .foregroundStyle(adv.isActive ? Theme.accent : Color.secondary)
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showFilter, arrowEdge: .bottom) {
                    FilterPopover(filter: $adv,
                                  summary: L.f("filter.summary", items.count, humanSize(items.reduce(0) { $0 + $1.size })),
                                  onSelectAll: {
                                      model.selection.formUnion(items.map { $0.path })
                                  })
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 12)

            if model.scanning && items.isEmpty {
                Spacer()
                VStack(spacing: 10) {
                    ProgressView()
                    Text(t("common.loading")).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
            } else if items.isEmpty {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.seal").font(.system(size: 34)).foregroundStyle(Theme.safe.opacity(0.7))
                    Text(t("common.empty")).font(.system(size: 13)).foregroundStyle(.secondary)
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { item in
                            ItemRow(item: item,
                                    selected: model.selection.contains(item.path),
                                    isProtected: model.protectedPaths.contains(item.path),
                                    onProtect: { model.toggleProtect(item.path) },
                                    onToggle: {
                                        if model.selection.contains(item.path) {
                                            model.selection.remove(item.path)
                                        } else {
                                            model.selection.insert(item.path)
                                        }
                                    })
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 90)
                }
            }

            footer
        }
        .alert(t("clean.confirmTitle"), isPresented: $confirm) {
            Button(t("common.cancel"), role: .cancel) {}
            Button(t("common.delete"), role: .destructive) {
                let picked = model.selectedItems
                Task {
                    let r = await model.trash(picked)
                    toast = L.f("clean.doneBody", r.moved, humanSize(r.size))
                        + (r.failed > 0 ? "\n" + t("clean.runningHint") : "")
                }
            }
        } message: {
            Text(L.f("clean.confirmBody", model.selectedItems.count, humanSize(model.selectedSize)))
        }
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .font(.system(size: 11.5))
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(Capsule().fill(Color.primary.opacity(0.85)))
                    .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                    .padding(.bottom, 76)
                    .transition(.opacity)
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                            withAnimation { self.toast = nil }
                        }
                    }
            }
        }
    }

    private func segButton(_ title: String, _ value: Int, count: Int) -> some View {
        Button {
            filter = value
        } label: {
            HStack(spacing: 5) {
                Text(title).font(.system(size: 11.5, weight: filter == value ? .semibold : .regular))
                Text("\(count)").font(.system(size: 10)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 11).padding(.vertical, 5)
            .background(
                Capsule().fill(filter == value ? Theme.accent.opacity(0.14) : Color.primary.opacity(0.04))
            )
            .foregroundStyle(filter == value ? Theme.accent : .secondary)
        }
        .buttonStyle(.plain)
        .focusable(false)
    }

    private var footer: some View {
        HStack {
            Text("\(t("common.selected")) \(model.selectedItems.count) \(t("common.items"))")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            Text("·").foregroundStyle(.tertiary)
            Text(humanSize(model.selectedSize))
                .font(.system(size: 14, weight: .semibold, design: .rounded))
            Spacer()
            Button {
                NSWorkspace.shared.open(URL(fileURLWithPath: "\(NSHomeDirectory())/.Trash/豆包清理的东西"))
            } label: {
                Label(t("common.reveal"), systemImage: "trash")
                    .font(.system(size: 11.5))
            }
            .buttonStyle(.bordered)

            Button {
                confirm = true
            } label: {
                Label(t("common.delete"), systemImage: "trash.slash")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .disabled(model.selectedItems.isEmpty)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 12)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
    }
}

struct ItemRow: View {
    var item: ScanItem
    var selected: Bool
    var isProtected: Bool = false
    var onProtect: (() -> Void)? = nil
    var onToggle: () -> Void
    @State private var hover = false

    var icon: String {
        switch item.kind {
        case .cache: return "shippingbox"
        case .orphan: return "questionmark.folder"
        case .large: return "doc"
        }
    }

    var body: some View {
        HStack(spacing: 11) {
            Button(action: onToggle) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(selected ? Theme.accent : Color.secondary.opacity(0.5))
            }
            .buttonStyle(.plain)

            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(item.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    if isProtected {
                        Image(systemName: "lock.fill").font(.system(size: 8)).foregroundStyle(Theme.care)
                    }
                }
                if !item.note.isEmpty {
                    Text(item.note).font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(1)
                }
                let why = WhyBig.explain(path: item.path, size: item.size)
                if !why.isEmpty {
                    Text(why)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary.opacity(0.85))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(why)
                }
            }

            Spacer(minLength: 12)

            RiskDot(risk: item.risk)

            Text(humanSize(item.size))
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .frame(width: 74, alignment: .trailing)

            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
            } label: {
                Image(systemName: "folder").font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .foregroundStyle(hover ? Theme.accent : Color.secondary.opacity(0.6))
            .help(t("common.reveal"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(hover ? Color.primary.opacity(0.04) : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { onToggle() }
        .contextMenu {
            Button(t("common.reveal")) {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
            }
            if let onProtect {
                Button(isProtected ? t("common.unprotect") : t("common.protect"), action: onProtect)
            }
        }
    }
}

// MARK: - 大文件

struct LargeFilesView: View {
    @ObservedObject var model: AppModel
    @State private var adv = ItemFilter()
    @State private var showFilter = false

    private var shown: [ScanItem] { adv.apply(model.largeItems) }

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(
                title: t("files.title"),
                subtitle: t("files.subtitle"),
                trailing: AnyView(
                    HStack(spacing: 10) {
                        Text("\(t("files.min")): \(model.largeMinMB) MB")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        Stepper("", value: $model.largeMinMB, in: 50...2000, step: 50)
                            .labelsHidden()
                            .onChange(of: model.largeMinMB) { _ in model.rescanLarge() }
                        Button(t("common.rescan")) { model.rescanLarge() }
                            .buttonStyle(.bordered)
                            .font(.system(size: 11))
                        Button {
                            showFilter.toggle()
                        } label: {
                            Image(systemName: "line.3.horizontal.decrease.circle")
                        }
                        .buttonStyle(.bordered)
                        .font(.system(size: 11))
                        .popover(isPresented: $showFilter, arrowEdge: .bottom) {
                            FilterPopover(filter: $adv,
                                          summary: L.f("filter.summary", shown.count, humanSize(shown.reduce(0) { $0 + $1.size })))
                        }
                    }
                )
            )

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(shown) { item in
                        ItemRow(item: item,
                                selected: false,
                                onToggle: {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
                                })
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 40)
            }
        }
    }
}

// MARK: - 关于

struct AboutView: View {
    var onGuide: () -> Void
    @ObservedObject var updater: Updater
    @AppStorage("lc.lang") private var langSel = "auto"

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            Text(t("app.name")).font(.system(size: 20, weight: .bold))
            Text("\(t("about.version")) \(updater.currentVersion)").font(.system(size: 11)).foregroundStyle(.secondary)
            Text(t("about.desc"))
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
                .padding(.top, 4)
            Link("github.com/LelelelingStudio/lelele-cleaner",
                 destination: URL(string: "https://github.com/LelelelingStudio/lelele-cleaner")!)
                .font(.system(size: 11))
            VStack(spacing: 2) {
                Text("了了了岭工作室 · 了了了助开发")
                    .font(.system(size: 10.5, weight: .medium))
                Text("LelelelingStudio · LeleleTools")
                    .font(.system(size: 9.5))
            }
            .foregroundStyle(.tertiary)
            Text("AGPL-3.0")
                .font(.system(size: 9.5)).foregroundStyle(.quaternary)
            VStack(spacing: 5) {
                Text(t("about.language")).font(.system(size: 10.5)).foregroundStyle(.secondary)
                Picker("", selection: $langSel) {
                    Text(t("about.lang.auto")).tag("auto")
                    Text("中文").tag("zh")
                    Text("English").tag("en")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 250)
            }
            .padding(.top, 4)

            // 1.5.5：签名身份说明 —— 用户有权知道为什么系统会看到一张"非 Apple"证书
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.seal")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(t("about.sign.title"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                Text(t("about.sign.body"))
                    .font(.system(size: 9.5)).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(t("about.sign.why"))
                    .font(.system(size: 9.5)).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(t("about.sign.note"))
                    .font(.system(size: 9.5)).foregroundStyle(.quaternary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 430, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.035)))

            HStack(spacing: 8) {
                Button(t("common.guide"), action: onGuide)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button {
                    updater.showSheet = true
                    updater.check()
                } label: {
                    Text(t("update.check"))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button(t("about.logs")) { CrashLog.revealInFinder() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .padding(.top, 4)
            if case .upToDate = updater.phase {
                Text(t("update.upToDate")).font(.system(size: 10)).foregroundStyle(.tertiary)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 环形图

struct TypeDonut: View {
    var buckets: [TypeBucket]

    private var total: Int64 { buckets.reduce(0) { $0 + $1.size } }

    var body: some View {
        ZStack {
            Canvas { ctx, size in
                let rect = CGRect(origin: .zero, size: size).insetBy(dx: 9, dy: 9)
                let center = CGPoint(x: rect.midX, y: rect.midY)
                let radius = min(rect.width, rect.height) / 2
                let lineW: CGFloat = 15
                var start = -90.0
                for b in buckets {
                    let share = total > 0 ? Double(b.size) / Double(total) : 0
                    let end = start + share * 360
                    var path = Path()
                    path.addArc(center: center, radius: radius,
                                startAngle: .degrees(start), endAngle: .degrees(max(start + 0.4, end - 0.8)),
                                clockwise: false)
                    ctx.stroke(path, with: .color(Treemap.color(b.index, 0)),
                               style: StrokeStyle(lineWidth: lineW, lineCap: .butt))
                    start = end
                }
            }
            VStack(spacing: 0) {
                Text(humanSize(total))
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                Text(t("common.total"))
                    .font(.system(size: 8.5))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - 更新弹窗

struct UpdateSheet: View {
    @ObservedObject var updater: Updater
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 46, height: 46)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 16, weight: .semibold))
                    Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Spacer()
            }

            switch updater.phase {
            case .available(_, let notes, _):
                machineAndBuilds
                if !updater.notes.isEmpty {
                    // 只列「你这个版本之后新增的」，一条功能一行
                    ScrollView {
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(updater.notes) { n in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Circle().fill(Theme.accent).frame(width: 5, height: 5)
                                        .offset(y: -3)
                                    Text(n.text)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 6)
                                    Text(n.version)
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 210)
                    .padding(11)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
                } else if !notes.isEmpty {
                    ScrollView {
                        Text(notes)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 210)
                    .padding(11)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
                }
            case .installed:
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.safe)
                    Text(L.f("update.ready", updater.installedVersion))
                        .font(.system(size: 12))
                }
            case .failed(let msg):
                Text(t("update.failed") + msg)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.risky)
                    .fixedSize(horizontal: false, vertical: true)
            case .downloading:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(t("update.downloading")).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            case .installing:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(t("update.installing")).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            case .checking:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(t("update.checking")).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            default:
                EmptyView()
            }

            if case .available = updater.phase, !updater.stagedVersion.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.safe)
                    Text(L.f("update.staged", updater.stagedVersion))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                Spacer()
                if case .installed = updater.phase {
                    Button(t("update.restart")) { updater.restart() }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                } else if case .available = updater.phase {
                    Button(t("update.later")) { dismiss() }
                        .buttonStyle(.bordered)
                    Button(installLabel) { updater.downloadAndInstall() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!updater.selectionFits)
                } else {
                    Button(t("common.done")) { dismiss() }
                        .buttonStyle(.bordered)
                }
            }
        }
        .padding(22)
        // 固定尺寸：尺寸随内容变会让上半截偶发不重绘（黑一块，鼠标划过才好）
        .frame(width: 520, height: 430)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    /// 这台机器 + 可下载的包（一个就写一行，多个就出单选）
    @ViewBuilder private var machineAndBuilds: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "desktopcomputer").font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Text(Machine.summary).font(.system(size: 10.5)).foregroundStyle(.secondary)
                Spacer()
                Text(t("update.machineNote")).font(.system(size: 9.5)).foregroundStyle(.quaternary)
            }

            if updater.builds.count <= 1 {
                if let b = updater.selectedBuild {
                    HStack(spacing: 6) {
                        Image(systemName: "shippingbox").font(.system(size: 10.5)).foregroundStyle(Theme.accent)
                        Text(b.title).font(.system(size: 11, weight: .medium))
                        Text(b.size > 0 ? humanSize(b.size) : "")
                            .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                        if !b.fitsThisMac {
                            Text(L.f("update.needOS", b.minOS))
                                .font(.system(size: 9.5)).foregroundStyle(Theme.risky)
                        }
                        Spacer()
                    }
                }
            } else {
                VStack(spacing: 5) {
                    ForEach(updater.builds) { b in
                        buildRow(b)
                    }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.04)))
            }
        }
    }

    @ViewBuilder private func buildRow(_ b: ArchBuild) -> some View {
        let selected = updater.selectedBuild?.arch == b.arch
        let recommended = updater.recommendedBuild?.arch == b.arch
        Button {
            updater.select(b.arch)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 11))
                    .foregroundStyle(selected ? Theme.accent : Color.secondary.opacity(0.5))
                Text(b.title).font(.system(size: 11, weight: selected ? .medium : .regular))
                if recommended {
                    Text(t("update.recommended"))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(Theme.accent.opacity(0.85)))
                }
                if !b.fitsThisMac {
                    Text(L.f("update.needOS", b.minOS))
                        .font(.system(size: 9.5)).foregroundStyle(Theme.risky)
                }
                Spacer(minLength: 4)
                Text(b.size > 0 ? humanSize(b.size) : "")
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!b.fitsThisMac)
    }

    private var installLabel: String {
        guard let b = updater.selectedBuild, b.size > 0 else { return t("update.install") }
        return t("update.install") + " · " + humanSize(b.size)
    }

    private var title: String {
        switch updater.phase {
        case .available: return t("update.title")
        case .installed: return t("update.doneTitle")
        case .failed: return t("update.failedTitle")
        case .upToDate: return t("update.upToDate")
        default: return t("update.check")
        }
    }

    private var subtitle: String {
        switch updater.phase {
        case .available(let v, _, _):
            return "\(t("update.current")) v\(updater.currentVersion)  →  \(t("update.new")) v\(v)"
        case .installed(let v):
            return "v\(updater.currentVersion)  →  v\(v)"
        default:
            return "Lelele Cleaner · v\(updater.currentVersion)"
        }
    }
}

// MARK: - 新版本横幅（窗口顶部 8 秒）

struct UpdateBanner: View {
    @ObservedObject var updater: Updater
    var onOpen: () -> Void
    var onClose: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(L.f("banner.new", updater.availableVersion))
                    .font(.system(size: 12, weight: .semibold))
                Text(L.f("banner.from", updater.currentVersion))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Button(t("banner.view"), action: onOpen)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            Button {
                onClose()
            } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.accentSoft)
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Theme.accent.opacity(0.35), lineWidth: 1))
                .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
        )
        .frame(maxWidth: 520)
    }
}
