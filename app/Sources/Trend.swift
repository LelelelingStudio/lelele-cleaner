import SwiftUI
import Foundation

// MARK: - 空间趋势：每 6 小时记一笔，画出「什么时候写满」

struct TrendPoint: Codable, Identifiable {
    var t: Date
    var total: Int64
    var free: Int64
    var top: [String: Int64]

    var id: Double { t.timeIntervalSince1970 }
    var used: Int64 { max(0, total - free) }
}

enum TrendStore {
    static var file: String {
        NSHomeDirectory() + "/Library/Application Support/LeleleCleaner/trend.jsonl"
    }

    static func load() -> [TrendPoint] {
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return [] }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return text.split(separator: "\n").compactMap {
            try? dec.decode(TrendPoint.self, from: Data($0.utf8))
        }
    }

    /// 采一次样；6 小时内已经采过就跳过，避免每次开窗都写
    @discardableResult
    static func sampleIfNeeded(force: Bool = false) -> TrendPoint? {
        let all = load()
        if !force, let last = all.last, Date().timeIntervalSince(last.t) < 6 * 3600 {
            return nil
        }
        let v = Scanner.volume()
        let tops = quickTops()
        let p = TrendPoint(t: Date(), total: v.total, free: v.free, top: tops)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        guard let line = try? enc.encode(p) else { return nil }
        var data = Data()
        data.append(line); data.append(Data("\n".utf8))
        try? FileManager.default.createDirectory(
            atPath: (file as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true)
        if let h = FileHandle(forWritingAtPath: file) {
            h.seekToEndOfFile(); h.write(data); h.closeFile()
        } else {
            try? data.write(to: URL(fileURLWithPath: file))
        }
        trim()
        return p
    }

    /// 只留最近 2000 条（约两年）
    private static func trim() {
        let all = load()
        guard all.count > 2000 else { return }
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let keep = all.suffix(2000)
        let text = keep.compactMap { try? enc.encode($0) }
            .compactMap { String(data: $0, encoding: .utf8) }
            .joined(separator: "\n")
        try? text.write(toFile: file, atomically: true, encoding: .utf8)
    }

    /// 家里最占地方的几个一级目录（只要体积，不递归，很快）
    private static func quickTops() -> [String: Int64] {
        let home = NSHomeDirectory()
        let names = ["Library", "Documents", "Downloads", "Desktop", "Movies", "Music", "Pictures", "Applications"]
        let paths = names.map { home + "/" + $0 }
        let out = Shell.run("/usr/bin/du", ["-sk"] + paths)
        var map: [String: Int64] = [:]
        for line in out.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard parts.count == 2, let kb = Int64(parts[0]) else { continue }
            let name = (parts[1] as NSString).lastPathComponent
            map[name] = kb * 1024
        }
        return map
    }

    /// 最近 N 天
    static func recent(days: Int = 30) -> [TrendPoint] {
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        return load().filter { $0.t >= cutoff }
    }

    /// 按最近 7 天的线性速度，估算还有几天写满
    static func daysUntilFull() -> Int? {
        let pts = recent(days: 14)
        guard pts.count >= 2, let first = pts.first, let last = pts.last else { return nil }
        let dt = last.t.timeIntervalSince(first.t) / 86400
        guard dt > 0.2 else { return nil }
        let growth = Double(last.used - first.used) / dt
        guard growth > 50 * 1024 * 1024 else { return nil }   // 一天涨不到 50 MB 就不预测
        let left = Double(last.free)
        return max(1, Int(left / growth))
    }
}

// MARK: - 迷你曲线

struct TrendSpark: View {
    var points: [TrendPoint]
    var height: CGFloat = 38

    private func coords(_ size: CGSize) -> [CGPoint] {
        let vals = points.map { Double($0.used) }
        guard vals.count > 1 else { return [] }
        let rawMin = vals.min() ?? 0
        let rawMax = vals.max() ?? 1
        // 上下各留 12% 余量，避免两点采样被拉成贴边的直线
        let pad = max(1.0, (rawMax - rawMin) * 0.12)
        let low = rawMin - pad
        let span = max(1.0, (rawMax + pad) - low)
        var out: [CGPoint] = []
        for (i, v) in vals.enumerated() {
            let x = size.width * CGFloat(i) / CGFloat(vals.count - 1)
            let y = size.height * CGFloat(1 - (v - low) / span)
            out.append(CGPoint(x: x, y: y))
        }
        return out
    }

    var body: some View {
        GeometryReader { geo in
            let pts = coords(geo.size)
            ZStack {
                if pts.count > 1 {
                    Path { p in
                        p.move(to: CGPoint(x: 0, y: geo.size.height))
                        p.addLine(to: pts[0])
                        for q in pts.dropFirst() { p.addLine(to: q) }
                        p.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height))
                        p.closeSubpath()
                    }
                    .fill(LinearGradient(colors: [Theme.accent.opacity(0.16), Theme.accent.opacity(0.01)],
                                         startPoint: .top, endPoint: .bottom))

                    Path { p in
                        p.move(to: pts[0])
                        for q in pts.dropFirst() { p.addLine(to: q) }
                    }
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))

                    Circle().fill(Theme.accent)
                        .frame(width: 5, height: 5)
                        .position(pts[pts.count - 1])
                }
            }
        }
        .frame(height: height)
    }
}

// MARK: - 概览里的趋势卡片

struct TrendCard: View {
    @State private var points: [TrendPoint] = []
    @State private var days: Int? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "chart.line.uptrend.xyaxis").font(.system(size: 11))
                    .foregroundStyle(Theme.accent)
                Text(t("trend.title")).font(.system(size: 11.5, weight: .semibold))
                Spacer()
                if let d = days {
                    Text(L.f("trend.full", "\(d)"))
                        .font(.system(size: 9.5))
                        .foregroundStyle(d < 14 ? Theme.risky : .secondary)
                }
            }
            if points.count >= 2 {
                TrendSpark(points: points)
                HStack {
                    if let last = points.last {
                        Text(L.f("trend.free", humanSize(last.free)))
                            .font(.system(size: 9)).foregroundStyle(.secondary)
                        Text("·").font(.system(size: 9)).foregroundStyle(.tertiary)
                    }
                    Text(L.f("trend.span", "\(points.count)"))
                        .font(.system(size: 9)).foregroundStyle(.tertiary)
                    Spacer()
                    if let a = points.first, let b = points.last {
                        let d = b.used - a.used
                        Text((d >= 0 ? "+" : "−") + humanSize(abs(d)))
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(d > 0 ? Theme.risky : Theme.safe)
                    }
                }
            } else {
                Text(t("trend.recording")).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.035)))
        .onAppear {
            TrendStore.sampleIfNeeded()
            points = TrendStore.recent(days: 30)
            days = TrendStore.daysUntilFull()
        }
    }
}
