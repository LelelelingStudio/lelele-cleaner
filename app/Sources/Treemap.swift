import SwiftUI
import AppKit

// MARK: - 嵌套矩形树图

struct TreemapCell: Identifiable {
    var id = UUID()
    var node: DiskNode
    var rect: CGRect
    var level: Int
    var color: Color
    var isContainer: Bool = false
}

enum Treemap {

    /// 基础分割：把 nodes 按面积切分到 rect 中
    static func layout(nodes: [DiskNode], in rect: CGRect) -> [(node: DiskNode, rect: CGRect)] {
        guard !nodes.isEmpty, rect.width > 2, rect.height > 2 else { return [] }
        let sorted = nodes.sorted { $0.size > $1.size }.filter { $0.size > 0 }
        let total = Double(sorted.reduce(Int64(0)) { $0 + $1.size })
        guard total > 0 else { return [] }
        let scale = Double(rect.width) * Double(rect.height) / total
        let areas = sorted.map { Double($0.size) * scale }

        var out: [(DiskNode, CGRect)] = []
        var frame = rect
        var i = 0
        while i < areas.count {
            let short = Double(min(frame.width, frame.height))
            var count = 1
            var sum = areas[i]
            var mx = areas[i], mn = areas[i]
            var best = worst(sum, short, mx, mn)
            while i + count < areas.count {
                let a = areas[i + count]
                let nSum = sum + a
                let nMax = max(mx, a), nMin = min(mn, a)
                let r = worst(nSum, short, nMax, nMin)
                if r > best { break }
                sum = nSum; mx = nMax; mn = nMin; best = r
                count += 1
            }
            // 沿短边铺行：宽扁画布 → 竖条，竖长画布 → 横条
            let horizontal = frame.width <= frame.height
            let thick = horizontal
                ? CGFloat(sum / Double(max(1, frame.width)))
                : CGFloat(sum / Double(max(1, frame.height)))
            var offset: CGFloat = 0
            for k in 0..<count {
                let a = CGFloat(areas[i + k])
                var r: CGRect
                if horizontal {
                    let w = thick > 0 ? a / thick : 0
                    r = CGRect(x: frame.minX + offset, y: frame.minY,
                               width: min(w, max(0, frame.width - offset)), height: thick)
                    offset += w
                } else {
                    let h = thick > 0 ? a / thick : 0
                    r = CGRect(x: frame.minX, y: frame.minY + offset,
                               width: thick, height: min(h, max(0, frame.height - offset)))
                    offset += h
                }
                out.append((sorted[i + k], r))
            }
            if horizontal {
                frame = CGRect(x: frame.minX, y: frame.minY + thick,
                               width: frame.width, height: max(0, frame.height - thick))
            } else {
                frame = CGRect(x: frame.minX + thick, y: frame.minY,
                               width: max(0, frame.width - thick), height: frame.height)
            }
            i += count
        }
        return out
    }

    private static func worst(_ sum: Double, _ side: Double, _ maxA: Double, _ minA: Double) -> Double {
        guard sum > 0, side > 0, minA > 0 else { return .infinity }
        let s2 = sum * sum, w2 = side * side
        return max(w2 * maxA / s2, s2 / (w2 * minA))
    }

    // 避开紫色系，整体走青绿 / 蓝 / 琥珀，保持“了了了”的清爽感
    private static let hues: [Double] = [0.47, 0.55, 0.34, 0.09, 0.42, 0.50, 0.20, 0.02, 0.38, 0.13]

    static func color(_ branch: Int, _ level: Int) -> Color {
        let h = hues[branch % hues.count]
        let s = max(0.28, 0.52 - Double(level) * 0.05)
        let b = max(0.42, 0.82 - Double(level) * 0.10)
        return Color(hue: h, saturation: s, brightness: b)
    }

    /// 把占比过小的兄弟节点合并成「其他」，避免出现一堆细条
    static func mergeSmall(_ nodes: [DiskNode], minShare: Double = 0.012, maxCount: Int = 14) -> [DiskNode] {
        let total = Double(nodes.reduce(Int64(0)) { $0 + $1.size })
        guard total > 0 else { return nodes }
        var keep: [DiskNode] = []
        var restSize: Int64 = 0
        for n in nodes.sorted(by: { $0.size > $1.size }) {
            if Double(n.size) / total >= minShare && keep.count < maxCount {
                keep.append(n)
            } else {
                restSize += n.size
            }
        }
        if restSize > 0 {
            keep.append(DiskNode(name: L.s("cat.other"), path: "other", size: restSize, children: []))
        }
        return keep
    }

    /// 递归构建所有层级的矩形
    static func build(nodes: [DiskNode], in rect: CGRect, level: Int,
                      maxLevel: Int, branch: Int, out: inout [TreemapCell]) {
        let merged = level == 0
            ? nodes
            : mergeSmall(nodes, minShare: level == 1 ? 0.01 : 0.025,
                         maxCount: level == 1 ? 22 : 14)
        let parts = layout(nodes: merged, in: rect)
        for (idx, part) in parts.enumerated() {
            let branchID = level == 0 ? idx : branch
            let color = color(branchID, level)
            let isContainer = level + 1 < maxLevel && !part.node.children.isEmpty
            out.append(TreemapCell(node: part.node, rect: part.rect, level: level,
                                   color: color, isContainer: isContainer))
            guard isContainer else { continue }
            // 内边距 + 顶部标题栏
            let pad: CGFloat = max(2, 5 - CGFloat(level) * 1.5)
            let header: CGFloat = part.rect.height > 52 ? 16 : 0
            let inner = part.rect.insetBy(dx: pad, dy: pad)
            var childRect = inner
            childRect.origin.y += header
            childRect.size.height -= header
            guard childRect.width > 8, childRect.height > 8 else { continue }
            build(nodes: part.node.children, in: childRect, level: level + 1,
                  maxLevel: maxLevel, branch: branchID, out: &out)
        }
    }
}

// MARK: - 视图

struct TreemapView: View {
    @ObservedObject var model: AppModel
    @State private var hovered: TreemapCell? = nil
    /// 0 = 地图，1 = 思维导图，2 = 并排
    @AppStorage("lc.mapMode") private var mode = 2

    var body: some View {
        VStack(spacing: 0) {
            header
            breadcrumb
            panes
            legend
        }
        .onAppear {
            if model.mapRoot == nil {
                if let d = Int(ProcessInfo.processInfo.environment["LEL_MAPDEPTH"] ?? "") {
                    model.mapDepth = max(1, min(8, d))
                }
                let start = ProcessInfo.processInfo.environment["LEL_MAPROOT"] ?? NSHomeDirectory()
                model.loadMap(root: start, depth: model.mapDepth, pushTrail: false)
            }
        }
    }

    private var header: some View {
        PageHeader(
            title: t("map.title"),
            subtitle: t("map.subtitle"),
            trailing: AnyView(
                HStack(spacing: 10) {
                    Picker("", selection: $mode) {
                        Image(systemName: "square.grid.2x2").tag(0)
                        Image(systemName: "list.bullet.indent").tag(1)
                        Image(systemName: "rectangle.split.2x1").tag(2)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 108)
                    .help(t("map.modeHint"))

                    HStack(spacing: 6) {
                        Text(t("map.depth")).font(.system(size: 11)).foregroundStyle(.secondary)
                        Stepper("", value: Binding(
                            get: { model.mapDepth },
                            set: { model.setDepth($0) }
                        ), in: 1...8).labelsHidden()
                        Text("\(model.mapDepth)").font(.system(size: 11, weight: .medium)).frame(width: 10)
                        Image(systemName: "info.circle")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .help(t("map.depthHint"))
                    }
                    Button { pickFolder() } label: {
                        Label(t("map.choose"), systemImage: "folder.badge.plus").font(.system(size: 11))
                    }
                    .buttonStyle(.bordered)
                    Button {
                        model.loadMap(root: model.currentMapNode?.path ?? NSHomeDirectory(),
                                      depth: model.mapDepth, force: true, pushTrail: false)
                    } label: {
                        Image(systemName: "arrow.clockwise").font(.system(size: 11))
                    }
                    .buttonStyle(.bordered)
                }
            )
        )
    }

    private var breadcrumb: some View {
        HStack(spacing: 6) {
            Button {
                model.mapHome()
            } label: {
                Label(t("map.home"), systemImage: "house").font(.system(size: 11))
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)

            ForEach(Array(model.mapTrail.enumerated()), id: \.offset) { idx, item in
                Image(systemName: "chevron.right").font(.system(size: 8)).foregroundStyle(.tertiary)
                Button {
                    let target = item
                    model.mapTrail = Array(model.mapTrail.prefix(idx))
                    model.loadMap(root: target.path, force: false, pushTrail: false)
                } label: {
                    Text(item.name).font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.plain)
            }
            if let cur = model.currentMapNode {
                Image(systemName: "chevron.right").font(.system(size: 8)).foregroundStyle(.tertiary)
                Text(cur.name).font(.system(size: 11, weight: .semibold)).foregroundStyle(.primary)
            }
            Spacer()
            if let cur = model.currentMapNode {
                Text(humanSize(cur.size)).font(.system(size: 11, design: .rounded)).foregroundStyle(.secondary)
                Button { model.mapUp() } label: {
                    Label(t("map.up"), systemImage: "arrow.up.left").font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundStyle(model.mapTrail.isEmpty ? .tertiary : .secondary)
                .disabled(model.mapTrail.isEmpty)
            }
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 10)
    }

    private var panes: some View {
        HStack(spacing: 12) {
            if mode == 0 || mode == 2 {
                canvasArea
                    .frame(maxWidth: .infinity)
            }
            if mode == 1 || mode == 2 {
                MindMapPane(model: model)
                    .frame(width: mode == 2 ? 400 : nil)
                    .frame(maxWidth: mode == 2 ? 400 : .infinity)
            }
        }
    }

    private var canvasArea: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.025))

            if model.mapLoading && (model.currentMapNode?.children.isEmpty ?? true) {
                VStack(spacing: 12) {
                    ScanProgressBar(
                        label: t("map.loading"),
                        detail: model.mapFoldersDone > 0
                            ? L.f("map.progressDone", "\(model.mapFoldersDone)")
                            : "",
                        progress: model.mapProgress > 0 ? model.mapProgress : nil
                    )
                    .frame(maxWidth: 360)
                    Text(t("map.restricted"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
                .padding(24)
            }
            if let node = model.currentMapNode, !node.children.isEmpty {
                GeometryReader { geo in
                    let rect = CGRect(origin: .zero, size: geo.size)
                    var cells: [TreemapCell] = []
                    let _ = Treemap.build(nodes: node.children, in: rect, level: 0,
                                          maxLevel: model.mapDepth, branch: 0, out: &cells)
                    ZStack {
                        Canvas { ctx, _ in
                            for cell in cells {
                                let r = cell.rect
                                guard r.width > 1, r.height > 1 else { continue }
                                if cell.level == 0 {
                                    let path = Path(roundedRect: r.insetBy(dx: 1, dy: 1), cornerRadius: 6)
                                    ctx.fill(path, with: .color(cell.color.opacity(0.55)))
                                    ctx.stroke(path, with: .color(.white.opacity(0.45)), lineWidth: 1)
                                } else if cell.isContainer {
                                    ctx.fill(Path(r), with: .color(cell.color.opacity(0.35)))
                                    ctx.stroke(Path(r), with: .color(.white.opacity(0.45)), lineWidth: 0.8)
                                } else {
                                    ctx.fill(Path(r), with: .color(cell.color))
                                }

                                if let hp = model.mapHoverPath, hp == cell.node.path {
                                    let p2 = Path(roundedRect: r.insetBy(dx: 1.5, dy: 1.5), cornerRadius: 5)
                                    ctx.stroke(p2, with: .color(Theme.accent), lineWidth: 2.5)
                                } else if let hp = model.mapHoverPath, hp.hasPrefix(cell.node.path + "/") {
                                    let p2 = Path(roundedRect: r.insetBy(dx: 1.5, dy: 1.5), cornerRadius: 5)
                                    ctx.stroke(p2, with: .color(.white.opacity(0.7)), lineWidth: 1.2)
                                }

                                let w = r.width
                                let fs: CGFloat = min(11.5, max(8, w / 12))
                                if r.height > 18 && w > 40 {
                                    // 文字裁剪在方块内，避免溢出
                                    var c = ctx
                                    c.clip(to: Path(r.insetBy(dx: 1, dy: 1)))
                                    let text = Text(cell.node.name)
                                        .font(.system(size: fs, weight: cell.level == 0 ? .bold : .semibold))
                                        .foregroundColor(.white)
                                    c.draw(text, at: CGPoint(x: r.minX + 5, y: r.minY + 3), anchor: .topLeading)

                                    if !cell.isContainer && r.height > 30 && w > 70 {
                                        let sub = Text(humanSize(cell.node.size))
                                            .font(.system(size: max(7.5, fs - 1.5), design: .rounded))
                                            .foregroundColor(.white.opacity(0.9))
                                        c.draw(sub, at: CGPoint(x: r.minX + 5, y: r.minY + 4 + fs),
                                               anchor: .topLeading)
                                    }
                                }
                            }
                        }
                        .drawingGroup()

                        if let h = hovered {
                            RoundedRectangle(cornerRadius: 3)
                                .strokeBorder(Color.white, lineWidth: 1.5)
                                .frame(width: h.rect.width + 1, height: h.rect.height + 1)
                                .position(x: h.rect.midX, y: h.rect.midY)
                                .allowsHitTesting(false)
                        }

                        // 用自绘的 NSView 跟踪鼠标：macOS 12 没有 onContinuousHover / SpatialTapGesture
                        MapMouseTracker(
                            onHover: { p in
                                if let p {
                                    hovered = deepest(cells, at: p)
                                    model.mapHoverPath = hovered?.node.path
                                } else {
                                    hovered = nil
                                    model.mapHoverPath = nil
                                }
                            },
                            onClick: { p in
                                guard let hit = deepest(cells, at: p) else { return }
                                // 文件夹：进入它的地图并重新扫描；文件：只高亮，不跳访达
                                if hit.isContainer || !hit.node.children.isEmpty || isDirectory(hit.node.path) {
                                    model.drill(into: hit.node)
                                    hovered = nil
                                }
                            }
                        )
                            .contextMenu {
                                if let h = hovered {
                                    Button(t("map.reveal")) {
                                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: h.node.path)])
                                    }
                                    Button(t("common.copy")) {
                                        let pb = NSPasteboard.general
                                        pb.clearContents()
                                        pb.setString(h.node.path, forType: .string)
                                    }
                                }
                            }
                    }
                }
                .padding(10)
            } else if let node = model.currentMapNode {
                Text("\(node.children.count) \(t("common.items"))")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 24)
        .overlay(alignment: .top) {
            // 边扫边画：方块已经出来了，进度条浮在上面继续报进度
            if model.mapLoading && !(model.currentMapNode?.children.isEmpty ?? true) {
                ScanProgressBar(label: t("map.loading"),
                                detail: L.f("map.progressDone", "\(model.mapFoldersDone)"),
                                progress: model.mapProgress,
                                compact: true)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.regularMaterial))
                    .padding(.top, 20).padding(.horizontal, 48)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if let h = hovered {
                HStack(spacing: 7) {
                    RoundedRectangle(cornerRadius: 2).fill(h.color).frame(width: 8, height: 8)
                    Text(h.node.name).font(.system(size: 11, weight: .medium)).lineLimit(1)
                    Text(humanSize(h.node.size)).font(.system(size: 11, design: .rounded)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill(.regularMaterial))
                .padding(.trailing, 36).padding(.bottom, 26)
                .allowsHitTesting(false)
            }
        }
    }

    private var legend: some View {
        HStack(spacing: 14) {
            Label(t("map.hint"), systemImage: "hand.tap")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            Spacer()
            Text("\(model.currentMapNode?.children.count ?? 0) \(t("common.items"))")
                .font(.system(size: 10)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 10)
    }

    private func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    private func deepest(_ cells: [TreemapCell], at p: CGPoint) -> TreemapCell? {
        var best: TreemapCell? = nil
        for c in cells where c.rect.contains(p) {
            if best == nil || c.level > best!.level ||
                (c.level == best!.level && c.rect.width * c.rect.height < best!.rect.width * best!.rect.height) {
                best = c
            }
        }
        return best
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
        if panel.runModal() == .OK, let url = panel.url {
            model.loadMap(root: url.path, depth: max(2, model.mapDepth), force: true)
        }
    }
}


/// 鼠标位置/点击上报（兼容 macOS 12）
struct MapMouseTracker: NSViewRepresentable {
    var onHover: (CGPoint?) -> Void
    var onClick: (CGPoint) -> Void

    func makeNSView(context: Context) -> MapTrackingView {
        let v = MapTrackingView()
        v.onHover = onHover
        v.onClick = onClick
        return v
    }

    func updateNSView(_ v: MapTrackingView, context: Context) {
        v.onHover = onHover
        v.onClick = onClick
    }
}

final class MapTrackingView: NSView {
    var onHover: ((CGPoint?) -> Void)?
    var onClick: ((CGPoint) -> Void)?
    private var area: NSTrackingArea?

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: bounds,
                               options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(a)
        area = a
    }

    override func mouseMoved(with event: NSEvent) {
        onHover?(convert(event.locationInWindow, from: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        onHover?(convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        onHover?(nil)
    }

    override func mouseDown(with event: NSEvent) {
        onClick?(convert(event.locationInWindow, from: nil))
    }
}
