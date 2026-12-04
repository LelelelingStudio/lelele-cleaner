import SwiftUI

// MARK: - 思维导图（真正的树状结构：横向缩进 + 连接线）

struct MindMapPane: View {
    @ObservedObject var model: AppModel
    @State private var limit: [String: Int] = [:]

    private struct Row: Identifiable {
        var id: String { node.path + "|" + String(depth) }
        var node: DiskNode
        var depth: Int
        /// 每一层祖先是否还有后续兄弟（决定竖线要不要继续画）
        var continues: [Bool]
        var isLast: Bool
        var hasKids: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().opacity(0.3)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        rowView(row)
                    }
                    if let root = model.mapRoot, root.children.isEmpty, !model.mapLoading {
                        Text(t("common.none"))
                            .font(.system(size: 11)).foregroundStyle(.tertiary)
                            .padding(.leading, 14).padding(.vertical, 10)
                    }
                }
                .padding(.vertical, 6)
            }
        }
    }

    // MARK: 头部

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "list.bullet.indent").font(.system(size: 11)).foregroundStyle(Theme.accent)
            Text(t("map.tree")).font(.system(size: 11.5, weight: .semibold))
            if model.mapLoading {
                Text("\(Int(model.mapProgress * 100))%")
                    .font(.system(size: 9.5, design: .rounded)).foregroundStyle(.tertiary)
            }
            Spacer()
            Button {
                if let r = model.mapRoot { expandAll(r) }
            } label: { Image(systemName: "chevron.down.circle").font(.system(size: 11)) }
                .buttonStyle(.plain).foregroundStyle(.secondary).help(t("map.expandAll"))
            Button {
                model.mapCollapsed = Set(allPaths())
            } label: { Image(systemName: "chevron.right.circle").font(.system(size: 11)) }
                .buttonStyle(.plain).foregroundStyle(.secondary).help(t("map.collapseAll"))
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }

    // MARK: 拍平成行

    private var rows: [Row] {
        guard let root = model.mapRoot else { return [] }
        var out: [Row] = []
        func walk(_ node: DiskNode, depth: Int, continues: [Bool], isLast: Bool) {
            let kids = node.children
            out.append(Row(node: node, depth: depth, continues: continues, isLast: isLast, hasKids: !kids.isEmpty))
            if model.mapCollapsed.contains(node.path) { return }
            let shown = Array(kids.prefix(limit[node.path] ?? 40))
            for (i, k) in shown.enumerated() {
                walk(k, depth: depth + 1, continues: continues + [i < shown.count - 1 || kids.count > shown.count],
                     isLast: i == shown.count - 1 && kids.count <= shown.count)
            }
            if kids.count > shown.count {
                out.append(Row(node: DiskNode(name: String(format: t("map.moreItems"), "\(kids.count - shown.count)"),
                                             path: node.path + "/.__more__", size: 0),
                               depth: depth + 1, continues: continues, isLast: true, hasKids: false))
            }
        }
        walk(root, depth: 0, continues: [], isLast: true)
        return out
    }

    // MARK: 单行

    private func rowView(_ row: Row) -> some View {
        let hovered = model.mapHoverPath == row.node.path
        let isMore = row.node.path.hasSuffix("/.__more__")
        let isRoot = row.depth == 0
        let pct: Double = {
            guard let root = model.mapRoot, root.size > 0 else { return 0 }
            return Double(row.node.size) / Double(root.size)
        }()

        return HStack(spacing: 6) {
            TreeGutter(depth: row.depth, continues: row.continues,
                       hasKids: row.hasKids,
                       collapsed: model.mapCollapsed.contains(row.node.path),
                       isLast: row.isLast,
                       highlighted: hovered) {
                if isMore {
                    let shown = limit[row.node.path.replacingOccurrences(of: "/.__more__", with: "")] ?? 40
                    let base = row.node.path.replacingOccurrences(of: "/.__more__", with: "")
                    limit[base] = shown + 100
                } else if row.hasKids {
                    if model.mapCollapsed.contains(row.node.path) {
                        model.mapCollapsed.remove(row.node.path)
                    } else {
                        model.mapCollapsed.insert(row.node.path)
                    }
                } else if isMore == false {
                    model.drill(into: row.node)
                }
            }

            Circle()
                .fill(isRoot ? Theme.accent : Color.primary.opacity(0.22))
                .frame(width: isRoot ? 6 : 4.5, height: isRoot ? 6 : 4.5)

            Text(isMore ? "＋" : row.node.name)
                .font(.system(size: isRoot ? 12 : 10.8, weight: isRoot ? .semibold : .regular))
                .foregroundStyle(hovered ? Theme.accent : (isMore ? Color.secondary : Color.primary))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 6)

            if !isMore {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.07))
                        Capsule().fill(Theme.accent.opacity(isRoot ? 0.75 : 0.45))
                            .frame(width: max(1.5, g.size.width * min(1, pct)))
                    }
                }
                .frame(width: 34, height: 4)

                Text(humanSize(row.node.size))
                    .font(.system(size: 9.5, design: .rounded))
                    .foregroundStyle(.tertiary)
                    .frame(width: 62, alignment: .trailing)
            }
        }
        .padding(.trailing, 12)
        .padding(.vertical, 2.5)
        .background(hovered ? Theme.accent.opacity(0.10) : Color.clear)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { model.mapHoverPath = row.node.path }
            else if model.mapHoverPath == row.node.path { model.mapHoverPath = nil }
        }
    }

    // MARK: 工具

    private func expandAll(_ node: DiskNode) {
        model.mapCollapsed.removeAll()
    }

    private func allPaths() -> [String] {
        var out: [String] = []
        func walk(_ n: DiskNode) {
            if !n.children.isEmpty {
                out.append(n.path)
                for c in n.children { walk(c) }
            }
        }
        if let r = model.mapRoot { walk(r) }
        return out
    }
}

/// 左侧的树状连接线：竖线沿祖先层级延续，末端拐一个肘形接节点
struct TreeGutter: View {
    var depth: Int
    var continues: [Bool]
    var hasKids: Bool
    var collapsed: Bool
    var isLast: Bool
    var highlighted: Bool
    var onTap: () -> Void

    var body: some View {
        ZStack(alignment: .leading) {
            Canvas { ctx, size in
                let step: CGFloat = 13
                let midY = size.height / 2
                var lines = Path()
                for i in 0..<depth {
                    let x = step * CGFloat(i) + 7
                    let cont = i < continues.count ? continues[i] : false
                    if cont {
                        lines.move(to: CGPoint(x: x, y: 0))
                        lines.addLine(to: CGPoint(x: x, y: size.height))
                    }
                }
                if depth > 0 {
                    let x = step * CGFloat(depth - 1) + 7
                    lines.move(to: CGPoint(x: x, y: isLast ? midY : 0))
                    lines.addLine(to: CGPoint(x: x, y: midY))
                    lines.addLine(to: CGPoint(x: x + 8, y: midY))
                }
                ctx.stroke(lines, with: .color(Color.primary.opacity(highlighted ? 0.35 : 0.16)), lineWidth: 1)
            }
            if hasKids {
                Button(action: onTap) {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(highlighted ? Theme.accent : .secondary)
                        .frame(width: 11, height: 11)
                        .background(Circle().fill(Color.primary.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .offset(x: CGFloat(max(0, depth - 1)) * 13 + 12)
            }
        }
        .frame(width: CGFloat(depth) * 13 + 20)
    }
}
