import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 图片压缩 / 转格式

struct ImageJob: Identifiable {
    let id = UUID()
    let url: URL
    var before: Int64
    var after: Int64 = 0
    var out: URL?
    var failed = false
}

final class ImageWork: ObservableObject {
    @Published var jobs: [ImageJob] = []
    @Published var running = false
    @Published var progress: Double = 0
    @Published var current = ""
    @Published var format = "jpeg"      // jpeg / png / heic / keep
    @Published var quality = 0.75
    @Published var maxDimension = 0     // 0 = 不缩放
    @Published var outDir: URL?
    @Published var doneMsg = ""

    var beforeTotal: Int64 { jobs.reduce(0) { $0 + $1.before } }
    var afterTotal: Int64 { jobs.reduce(0) { $0 + $1.after } }

    static let imageExt: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tiff", "tif", "gif", "bmp", "webp"]

    func add(_ urls: [URL]) {
        var list = jobs
        for u in urls where !list.contains(where: { $0.url == u }) {
            let size = Self.fileSize(u.path)
            list.append(ImageJob(url: u, before: size))
        }
        jobs = list
    }

    func pick() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.title = t("img.pick")
        if panel.runModal() == .OK {
            var urls: [URL] = []
            for u in panel.urls {
                if (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil)
                    while let f = e?.nextObject() as? URL {
                        if Self.imageExt.contains(f.pathExtension.lowercased()) { urls.append(f) }
                    }
                } else {
                    urls.append(u)
                }
            }
            add(urls)
        }
    }

    func run() {
        guard !jobs.isEmpty, !running else { return }
        running = true
        progress = 0
        doneMsg = ""
        let fmt = format
        let q = quality
        let maxDim = maxDimension
        let outRoot = outDir ?? jobs[0].url.deletingLastPathComponent().appendingPathComponent("lclean-images")

        let snapshot = jobs
        DispatchQueue.global(qos: .userInitiated).async {
            try? FileManager.default.createDirectory(at: outRoot, withIntermediateDirectories: true)
            var result = snapshot
            for i in result.indices {
                let job = result[i]
                DispatchQueue.main.async {
                    self.current = job.url.lastPathComponent
                    self.progress = Double(i) / Double(max(1, result.count))
                }
                let target = Self.targetURL(for: job.url, format: fmt, dir: outRoot)
                var args = ["-s", "format"]
                let outFmt: String
                switch fmt {
                case "png": outFmt = "png"
                case "heic": outFmt = "heic"
                case "jpeg": outFmt = "jpeg"
                default: outFmt = "jpeg"
                }
                args.append(outFmt)
                if outFmt != "png" {
                    args += ["-s", "formatOptions", "\(Int(q * 100))"]
                }
                if maxDim > 0 {
                    args += ["-Z", "\(maxDim)"]
                }
                args += [job.url.path, "--out", target.path]
                let r = Self.sips(args)
                if r == 0 {
                    let sz = Self.fileSize(target.path)
                    // 压缩后反而变大且格式没变，就保留原文件
                    if sz >= job.before && outFmt == job.url.pathExtension.lowercased().replacingOccurrences(of: "jpg", with: "jpeg") {
                        result[i].after = job.before
                        result[i].out = job.url
                    } else {
                        result[i].after = sz
                        result[i].out = target
                    }
                } else {
                    result[i].failed = true
                    result[i].after = job.before
                }
            }
            let saved = result.reduce(Int64(0)) { $0 + max(0, $1.before - $1.after) }
            DispatchQueue.main.async {
                self.jobs = result
                self.running = false
                self.progress = 1
                self.current = ""
                self.doneMsg = String(format: t("img.done"), humanSize(saved))
            }
        }
    }

    private static func fileSize(_ path: String) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64).flatMap { $0 } ?? 0
    }

    private static func targetURL(for src: URL, format: String, dir: URL) -> URL {
        let ext: String
        switch format {
        case "png": ext = "png"
        case "heic": ext = "heic"
        default: ext = "jpeg"
        }
        let base = src.deletingPathExtension().lastPathComponent
        var candidate = dir.appendingPathComponent("\(base).\(ext)")
        var n = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(base)-\(n).\(ext)")
            n += 1
        }
        return candidate
    }

    private static func sips(_ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sips")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    private static func pixelSize(_ url: URL) -> NSSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
        guard let w = props[kCGImagePropertyPixelWidth] as? Double,
              let h = props[kCGImagePropertyPixelHeight] as? Double else { return nil }
        return NSSize(width: w, height: h)
    }
}

struct ImagePane: View {
    @ObservedObject var model: AppModel
    @StateObject private var work = ImageWork()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Button { work.pick() } label: {
                        Label(t("img.pick"), systemImage: "photo.on.rectangle.angled")
                    }
                    Button { work.run() } label: {
                        Label(t("img.run"), systemImage: "arrow.down.right.and.arrow.up.left")
                    }
                    .disabled(work.jobs.isEmpty || work.running)
                    if !work.jobs.isEmpty {
                        Button(t("common.selectNone")) { work.jobs = [] }
                    }
                    Spacer()
                    Text(String(format: t("img.count"), work.jobs.count))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }

                if work.running || work.progress > 0 && !work.doneMsg.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: work.progress)
                            .progressViewStyle(.linear)
                            .tint(Theme.accent)
                        HStack {
                            Text(work.running ? "\(work.current)" : work.doneMsg)
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Text("\(Int(work.progress * 100))%")
                                .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.accent)
                        }
                    }
                }

                settings

                if work.jobs.isEmpty {
                    Card {
                        VStack(spacing: 8) {
                            Image(systemName: "photo.stack")
                                .font(.system(size: 26)).foregroundStyle(Theme.accent.opacity(0.6))
                            Text(t("img.emptyHint")).font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 26)
                    }
                } else {
                    Card {
                        VStack(spacing: 0) {
                            ForEach(work.jobs) { job in
                                row(job)
                                Divider().opacity(0.4)
                            }
                        }
                    }
                }
            }
            .padding(22)
        }
    }

    private var settings: some View {
        Card {
            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(t("img.format")).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    Picker("", selection: $work.format) {
                        Text("JPEG").tag("jpeg")
                        Text("PNG").tag("png")
                        Text("HEIC").tag("heic")
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 220)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(String(format: t("img.quality"), Int(work.quality * 100)))
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    Slider(value: $work.quality, in: 0.3...1.0).frame(width: 180).tint(Theme.accent)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(t("img.maxDim")).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    Picker("", selection: $work.maxDimension) {
                        Text(t("img.keepSize")).tag(0)
                        Text("4096 px").tag(4096)
                        Text("2048 px").tag(2048)
                        Text("1600 px").tag(1600)
                        Text("1080 px").tag(1080)
                    }
                    .labelsHidden().frame(width: 130)
                }
                Spacer()
                if !work.jobs.isEmpty && work.afterTotal > 0 {
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(humanSize(work.beforeTotal) + " → " + humanSize(work.afterTotal))
                            .font(.system(size: 12, weight: .semibold))
                        Text(work.afterTotal < work.beforeTotal
                             ? String(format: t("img.saved"), Int((1 - Double(work.afterTotal) / Double(max(1, work.beforeTotal))) * 100))
                             : t("img.noGain"))
                            .font(.system(size: 10.5)).foregroundStyle(work.afterTotal < work.beforeTotal ? Theme.safe : .secondary)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func row(_ job: ImageJob) -> some View {
        HStack(spacing: 10) {
            Image(systemName: job.failed ? "exclamationmark.triangle" : "photo")
                .font(.system(size: 12))
                .foregroundStyle(job.failed ? Theme.risky : Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.url.lastPathComponent).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Text(job.url.deletingLastPathComponent().path)
                    .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(humanSize(job.before)).font(.system(size: 11)).foregroundStyle(.secondary)
            if job.after > 0 {
                Text("→").font(.system(size: 10)).foregroundStyle(.tertiary)
                Text(humanSize(job.after)).font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(job.after <= job.before ? Theme.safe : Theme.care)
            }
            if let out = job.out {
                Button { NSWorkspace.shared.activateFileViewerSelecting([out]) } label: {
                    Image(systemName: "folder").font(.system(size: 11))
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
    }
}
