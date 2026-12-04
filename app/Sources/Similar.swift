import SwiftUI
import AppKit
import ImageIO
import QuickLookThumbnailing

// MARK: - 相似图片（dHash 64 位 + 汉明距离）

struct SimilarGroup: Identifiable {
    let id: String
    var files: [String]
    var size: Int64
    var wasted: Int64 { size * Int64(max(0, files.count - 1)) }
}

enum SimilarScanner {
    /// 只在常用目录里找，别把整块盘翻一遍
    private static var roots: [String] {
        let home = NSHomeDirectory()
        return ["Pictures", "Desktop", "Downloads", "Documents", "Movies"].map { home + "/" + $0 }
    }

    static func files(limit: Int = 1600) -> [String] {
        var out: [String] = []
        for r in roots {
            let q = "kMDItemContentTypeTree == \"public.image\"c && kMDItemFSSize > 102400"
            let res = Shell.run("/usr/bin/mdfind", ["-onlyin", r, q])
            for line in res.split(separator: "\n") where out.count < limit {
                let p = String(line)
                guard !p.contains("/Library/") else { continue }
                out.append(p)
            }
            if out.count >= limit { break }
        }
        return out
    }

    /// 64 位差值哈希：缩到 9×8 灰度，比较相邻像素亮度
    static func dHash(_ path: String) -> UInt64? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 9
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let w = 9, h = 8
        var buf = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        var hash: UInt64 = 0
        var bit = 0
        for y in 0..<h {
            for x in 0..<(w - 1) {
                let a = buf[y * w + x], b = buf[y * w + x + 1]
                if a > b { hash |= (1 << UInt64(bit)) }
                bit += 1
            }
        }
        return hash
    }

    static func size(_ path: String) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[FileAttributeKey.size] as? NSNumber)?.int64Value ?? 0
    }

    /// 距离阈值越小越严：5 位以内基本是同一张的裁切/压缩版
    static func groups(token: CancelToken? = nil, threshold: Int = 6) -> [SimilarGroup] {
        let list = files()
        var hashes: [(String, UInt64, Int64)] = []
        for p in list {
            if token?.isCancelled == true { return [] }
            guard let h = dHash(p) else { continue }
            hashes.append((p, h, size(p)))
        }
        var used = [Bool](repeating: false, count: hashes.count)
        var out: [SimilarGroup] = []
        for i in 0..<hashes.count {
            if used[i] { continue }
            var members = [i]
            for j in (i + 1)..<hashes.count {
                if used[j] { continue }
                if (hashes[i].1 ^ hashes[j].1).nonzeroBitCount <= threshold {
                    members.append(j); used[j] = true
                }
            }
            guard members.count > 1 else { continue }
            used[i] = true
            let files = members.map { hashes[$0].0 }
            let biggest = members.map { hashes[$0].2 }.max() ?? 0
            out.append(SimilarGroup(id: files[0], files: files, size: biggest))
        }
        return out.sorted { $0.wasted > $1.wasted }
    }
}

@MainActor
final class SimilarModel: ObservableObject {
    @Published var groups: [SimilarGroup] = []
    @Published var loading = false
    @Published var scanned = false
    @Published var note = ""

    func scan() {
        guard !loading else { return }
        loading = true; note = ""
        Task.detached(priority: .utility) {
            let g = SimilarScanner.groups()
            await MainActor.run {
                self.groups = g
                self.loading = false
                self.scanned = true
                self.note = g.isEmpty ? L.s("sim.none") : ""
            }
        }
    }

    func removeRest(of g: SimilarGroup) {
        let rest = Array(g.files.dropFirst())
        _ = Scanner.trashPaths(rest, subfolder: "Similar")
        groups.removeAll { $0.id == g.id }
    }
}

struct SimThumb: View {
    var path: String
    var side: CGFloat = 64
    @State private var img: NSImage?

    var body: some View {
        Group {
            if let img {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
            } else {
                Rectangle().fill(Color.primary.opacity(0.06))
                    .overlay(Image(systemName: "photo").font(.system(size: 12)).foregroundStyle(.tertiary))
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .task {
            let p = path
            let image: NSImage? = await Task.detached(priority: .utility) {
                guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: p) as CFURL, nil) else { return nil }
                let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                          kCGImageSourceThumbnailMaxPixelSize: 160]
                guard let cg = CGImageSourceCreateThumbnailAtIndex(s, 0, o as CFDictionary) else { return nil }
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }.value
            img = image
        }
    }
}

struct SimilarPane: View {
    @StateObject private var model = SimilarModel()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(t("sim.hint")).font(.system(size: 10)).foregroundStyle(.tertiary)
                Spacer()
                if !model.groups.isEmpty {
                    Text("\(t("tools.wasted")) \(humanSize(model.groups.reduce(0) { $0 + $1.wasted }))")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.accent)
                }
                Button(model.loading ? t("dupes.scanning") : t("sim.scan")) { model.scan() }
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
                    .font(.system(size: 11)).disabled(model.loading)
            }
            .padding(.horizontal, 28).padding(.bottom, 10)

            if model.loading {
                VStack(spacing: 10) {
                    Spacer(); ProgressView()
                    Text(t("sim.scanning")).font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                }
            } else if model.groups.isEmpty {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: model.scanned ? "checkmark.seal" : "photo.on.rectangle.angled")
                        .font(.system(size: 32)).foregroundStyle(Theme.safe.opacity(0.65))
                    Text(model.scanned ? t("sim.none") : t("sim.idle"))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(model.groups) { g in
                            Card {
                                HStack(alignment: .top, spacing: 10) {
                                    HStack(spacing: 6) {
                                        ForEach(Array(g.files.prefix(4)), id: \.self) { f in SimThumb(path: f) }
                                    }
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("\(g.files.count) \(t("sim.count"))")
                                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                                        Text("\(t("tools.wasted")) \(humanSize(g.wasted))")
                                            .font(.system(size: 10.5)).foregroundStyle(Theme.care)
                                        Text(g.files[0].replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                            .font(.system(size: 9.5)).foregroundStyle(.tertiary).lineLimit(1)
                                    }
                                    Spacer()
                                    Button(t("dupes.keepFirst")) { model.removeRest(of: g) }
                                        .buttonStyle(.bordered).controlSize(.small)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 28).padding(.bottom, 20)
                }
            }
        }
        .onAppear { if !model.scanned && !model.loading { model.scan() } }
    }
}
