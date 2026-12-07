import Foundation
import CryptoKit

// MARK: - 数据模型

enum ItemKind: String, Sendable {
    case cache, orphan, large
    var title: String {
        switch self {
        case .cache: return t("kind.cache")
        case .orphan: return t("kind.orphan")
        case .large: return t("kind.large")
        }
    }
}

enum Risk: String, Sendable {
    case safe, care, data
    var title: String {
        switch self {
        case .safe: return t("risk.safe")
        case .care: return t("risk.care")
        case .data: return t("risk.data")
        }
    }
}

struct ScanItem: Identifiable, Hashable, Sendable {
    var id = UUID()
    var path: String
    var name: String
    var size: Int64
    var kind: ItemKind
    var risk: Risk
    var note: String = ""

    static func == (l: ScanItem, r: ScanItem) -> Bool { l.path == r.path && l.kind == r.kind }
    func hash(into h: inout Hasher) { h.combine(path); h.combine(kind.rawValue) }
}

struct Category: Identifiable, Hashable, Sendable {
    var id: String { name }
    var name: String
    var size: Int64
}

struct DiskNode: Identifiable, Codable, Sendable {
    var id = UUID()
    var name: String
    var path: String
    var size: Int64
    var children: [DiskNode] = []
    var isLeaf: Bool { children.isEmpty }
}

struct VolumeInfo {
    var total: Int64
    var free: Int64
    var used: Int64 { max(0, total - free) }
}

// MARK: - 工具

/// 可取消标记：扫描任务被用户取消后，循环里检查并尽快退出
final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return flag
    }
    func cancel() { lock.lock(); flag = true; lock.unlock() }
}

final class DataBox: @unchecked Sendable {
    var data = Data()
}

enum Shell {
    @discardableResult
    static func run(_ path: String, _ args: [String], token: CancelToken? = nil) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        // 关键修复：stderr 必须被丢弃。
        // 之前给了 Pipe 却从不读取，du 在 ~ 下会输出几万行 "Operation not permitted"，
        // 64KB 管道缓冲写满后子进程永久阻塞 → 界面一直「计算中」，取消后拿到空输出 → 显示 0 项。
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        // 后台线程持续读管道，避免输出塞满管道把子进程卡死；
        // 主线程这边轮询取消标记，取消后终止子进程。
        let box = DataBox()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            box.data = out.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        if let token {
            while p.isRunning {
                if token.isCancelled {
                    p.terminate()
                    break
                }
                usleep(120_000)
            }
        }
        p.waitUntilExit()
        done.wait()
        return String(data: box.data, encoding: .utf8) ?? ""
    }
}

func humanSize(_ bytes: Int64) -> String {
    let b = Double(bytes)
    let units = ["B", "KB", "MB", "GB", "TB"]
    var v = b, i = 0
    while v >= 1024 && i < units.count - 1 { v /= 1024; i += 1 }
    if i == 0 { return String(format: "%.0f %@", v, units[i]) }
    return String(format: v >= 100 ? "%.0f %@" : "%.1f %@", v, units[i])
}

// MARK: - 扫描引擎

enum Scanner {

    static func volume() -> VolumeInfo {
        let url = URL(fileURLWithPath: "/")
        if let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
           let total = v.volumeTotalCapacity,
           let free = v.volumeAvailableCapacityForImportantUsage {
            return VolumeInfo(total: Int64(total), free: Int64(free))
        }
        return VolumeInfo(total: 0, free: 0)
    }

    /// 目录大小（KB）
    static func sizeOf(_ path: String) -> Int64 {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            let attrs = try? FileManager.default.attributesOfItem(atPath: path)
            return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        }
        let out = Shell.run("/usr/bin/du", ["-sk", path])
        guard let first = out.split(separator: "\t").first,
              let kb = Int64(first.trimmingCharacters(in: .whitespaces)) else { return 0 }
        return kb * 1024
    }

    /// 并行量一批路径的体积：du 单次不快，但一堆目录并行能明显缩短总时间。
    /// 并发度压在 8，避免把磁盘队列打爆反而更慢。
    static func sizesParallel(_ paths: [String], limit: Int = 8) -> [String: Int64] {
        var out: [String: Int64] = [:]
        out.reserveCapacity(paths.count)
        if paths.isEmpty { return out }
        let lock = NSLock()
        let sem = DispatchSemaphore(value: max(2, min(limit, 8)))
        DispatchQueue.concurrentPerform(iterations: paths.count) { i in
            sem.wait()
            let s = sizeOf(paths[i])
            lock.lock(); out[paths[i]] = s; lock.unlock()
            sem.signal()
        }
        return out
    }

    // MARK: 可清理缓存

    private struct CacheSpec {
        let path: String
        let label: String
        let risk: Risk
        let note: String
    }

    private static var home: String { NSHomeDirectory() }

    static func cacheItems(token: CancelToken? = nil) -> [ScanItem] {
        var specs: [CacheSpec] = [
            .init(path: "\(home)/.npm/_cacache", label: "npm cache", risk: .care, note: t("cache.npm.note")),
            .init(path: "\(home)/.npm/_npx", label: "npx temp packages", risk: .safe, note: t("cache.npx.note")),
            .init(path: "\(home)/Library/pnpm/store", label: "pnpm store", risk: .care, note: t("cache.pnpm.note")),
            .init(path: "\(home)/Library/pnpm/package-manager-store", label: "pnpm store", risk: .care, note: t("cache.pnpmVer.note")),
            .init(path: "\(home)/.yarn/cache", label: "yarn cache", risk: .safe, note: ""),
            .init(path: "\(home)/Library/Caches/pip", label: "pip cache", risk: .safe, note: t("cache.pip.note")),
            .init(path: "\(home)/.cache/pip", label: "pip cache", risk: .safe, note: ""),
            .init(path: "\(home)/Library/Caches/org.swift.swiftpm", label: "SwiftPM cache", risk: .safe, note: ""),
            .init(path: "\(home)/Library/Caches/Homebrew", label: "Homebrew cache", risk: .safe, note: ""),
            .init(path: "\(home)/Library/Caches/typescript", label: "TypeScript", risk: .safe, note: ""),
            .init(path: "\(home)/Library/Caches/node-gyp", label: "node-gyp", risk: .safe, note: ""),
            .init(path: "\(home)/.gradle/caches", label: "Gradle cache", risk: .care, note: ""),
            .init(path: "\(home)/.cargo/registry", label: "Cargo registry", risk: .care, note: ""),
            .init(path: "\(home)/.chromium-browser-snapshots", label: "Puppeteer Chromium", risk: .care, note: t("cache.puppeteer.note")),
            .init(path: "\(home)/.agent-browser", label: "Chrome for Testing", risk: .care, note: t("cache.cft.note")),
            .init(path: "\(home)/Library/Caches/ms-playwright", label: "Playwright browsers", risk: .care, note: t("cache.playwright.note")),
            .init(path: "\(home)/Library/Developer/Xcode/DerivedData", label: "Xcode DerivedData", risk: .safe, note: t("cache.derived.note")),
            .init(path: "\(home)/Library/Developer/CoreSimulator/Devices", label: "Simulator devices", risk: .care, note: t("cache.sim.note")),
            .init(path: "\(home)/Movies/CapCut/User Data/Cache", label: "CapCut cache", risk: .safe, note: t("cache.capcut.note")),
            .init(path: "\(home)/Library/Caches/com.spotify.client", label: "Spotify cache", risk: .care, note: t("cache.spotify.note")),
            .init(path: "\(home)/Library/Caches/Google/Chrome", label: "Chrome cache", risk: .care, note: t("cache.chrome.note")),
            .init(path: "\(home)/Library/Caches/Firefox", label: "Firefox cache", risk: .care, note: ""),
            .init(path: "\(home)/Library/Caches/com.apple.Safari", label: "Safari cache", risk: .care, note: ""),
        ]

        // ~/Library/Caches 下自动发现
        let skipPrefix = ["com.apple.", "GeoServices", "CloudKit", "FamilyCircle"]
        let known = Set(specs.map { ($0.path as NSString).lastPathComponent })
        if let dirs = try? FileManager.default.contentsOfDirectory(atPath: "\(home)/Library/Caches") {
            for d in dirs where !skipPrefix.contains(where: { d.hasPrefix($0) }) && !known.contains(d) {
                let p = "\(home)/Library/Caches/\(d)"
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue else { continue }
                specs.append(.init(path: p, label: d, risk: .safe, note: ""))
            }
        }

        // Application Support 内的缓存子目录
        if let apps = try? FileManager.default.contentsOfDirectory(atPath: "\(home)/Library/Application Support") {
            for a in apps {
                for sub in ["Cache", "CachedData", "GPUCache", "Code Cache"] {
                    let p = "\(home)/Library/Application Support/\(a)/\(sub)"
                    var isDir: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue else { continue }
                    specs.append(.init(path: p, label: "\(a) · \(sub)", risk: .safe, note: ""))
                }
            }
        }

        var uniq: [(path: String, label: String, risk: Risk, note: String)] = []
        var seen = Set<String>()
        for s in specs {
            guard !seen.contains(s.path) else { continue }
            seen.insert(s.path)
            guard FileManager.default.fileExists(atPath: s.path) else { continue }
            uniq.append((s.path, s.label, s.risk, s.note))
        }

        let measured = sizesParallel(uniq.map { $0.path })
        var items: [ScanItem] = []
        for u in uniq {
            guard token?.isCancelled != true else { break }
            let size = measured[u.path] ?? 0
            let floor: Int64 = 2 * 1024 * 1024
            guard size > floor else { continue }
            items.append(ScanItem(path: u.path, name: u.label, size: size, kind: .cache, risk: u.risk, note: u.note))
        }
        return items.sorted { $0.size > $1.size }
    }

    // MARK: 卸载残留

    private static func installedIdentifiers() -> (names: Set<String>, ids: Set<String>) {
        var names = Set<String>(), ids = Set<String>()
        let roots = ["/Applications", "\(home)/Applications", "/System/Applications",
                     "/System/Applications/Utilities", "/Applications/Utilities"]
        for root in roots {
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: root) else { continue }
            for e in entries {
                let p = "\(root)/\(e)"
                if e.hasSuffix(".app") {
                    addBundle(p, &names, &ids)
                } else {
                    // 二级目录（Chrome Apps.localized 等）
                    if let subs = try? FileManager.default.contentsOfDirectory(atPath: p) {
                        for s in subs where s.hasSuffix(".app") { addBundle("\(p)/\(s)", &names, &ids) }
                    }
                }
            }
        }
        return (names, ids)
    }

    private static func addBundle(_ path: String, _ names: inout Set<String>, _ ids: inout Set<String>) {
        names.insert((path as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "").lowercased())
        let plist = "\(path)/Contents/Info.plist"
        if let data = try? Data(contentsOf: URL(fileURLWithPath: plist)),
           let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            if let b = dict["CFBundleIdentifier"] as? String, !b.isEmpty { ids.insert(b.lowercased()) }
            if let n = dict["CFBundleDisplayName"] as? String { names.insert(n.lowercased()) }
        }
    }

    static func orphanItems(token: CancelToken? = nil) -> [ScanItem] {
        let (names, ids) = installedIdentifiers()
        let sysPrefix = ["com.apple.", "group.com.apple", "CloudDocs", "MobileSync", "Adobe", "Microsoft",
                            "com.google.", "Google", "com.microsoft."]
        let sysNames: Set<String> = ["Animoji", "PassKit", "SharedImageCache", "mbuseragent",
                                     "networkserviceproxy", "familycircled", "GeoServices", "Biome",
                                     "DiagnosticReports", "Metadata", "CloudKit", "iOS DeviceSupport"]
        let mine = ["lelele", "nook", "doubao", "dsh"]

        func known(_ raw: String) -> Bool {
            var n = raw.lowercased()
            if n.hasSuffix(".plist") { n = String(n.dropLast(6)) }
            if ids.contains(n) || names.contains(n) { return true }
            if ids.contains(where: { !$0.isEmpty && n.contains($0) }) { return true }
            if names.contains(where: { $0.count > 2 && (n.contains($0) || $0.contains(n)) }) { return true }
            return false
        }

        let areas = ["Application Support", "Caches", "Containers", "Application Scripts",
                     "Saved Application State", "HTTPStorages", "WebKit", "Logs"]
        var out: [ScanItem] = []
        var candidates: [(String, String, String)] = []   // (path, name, area)
        for area in areas {
            let base = "\(home)/Library/\(area)"
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: base) else { continue }
            for e in entries {
                if e.hasPrefix(".") { continue }
                if sysNames.contains(e) { continue }
                if sysPrefix.contains(where: { e.hasPrefix($0) }) { continue }
                if mine.contains(where: { e.lowercased().contains($0) }) { continue }
                if known(e) { continue }
                let p = "\(base)/\(e)"
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue else { continue }
                candidates.append((p, e, area))
            }
        }
        let measured = sizesParallel(candidates.map { $0.0 })
        for c in candidates {
            let size = measured[c.0] ?? 0
            guard size > 1024 * 1024 else { continue }
            out.append(ScanItem(path: c.0, name: c.1, size: size, kind: .orphan, risk: .data,
                                note: "\(t("common.path")): Library/\(c.2)"))
        }
        return out.sorted { $0.size > $1.size }
    }

    // MARK: 大文件

    static func largeFiles(minMB: Int, token: CancelToken? = nil) -> [ScanItem] {
        let out = Shell.run("/usr/bin/find", [home, "-type", "f", "-size", "+\(minMB)M",
                                              "-not", "-path", "*/.Trash/*",
                                              "-not", "-path", "*/node_modules/*",
                                              "-not", "-path", "*/Library/Caches/*"])
        var items: [ScanItem] = []
        for line in out.split(separator: "\n") {
            let path = String(line)
            let attrs = try? FileManager.default.attributesOfItem(atPath: path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            guard size > 0 else { continue }
            items.append(ScanItem(path: path, name: (path as NSString).lastPathComponent,
                                  size: size, kind: .large, risk: .data,
                                  note: (path as NSString).deletingLastPathComponent))
        }
        return items.sorted { $0.size > $1.size }
    }

    // MARK: 存储地图

    private static func cacheDir() -> String {
        let d = "\(home)/Library/Application Support/LeleleCleaner"
        try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        return d
    }

    // MARK: - 极速目录扫描（getattrlistbulk）

    /// 批量读取一个目录项列表：一次系统调用拿回一整批「名字 + 类型 + 大小」。
    /// du 是「每个文件 stat 一次」，这里是「每批几百个文件一次调用」，系统调用少一个数量级。
    @discardableResult
    private static func bulkScan(_ path: String, into sizes: inout [String: Int64], count: inout Int,
                                 parallel: Bool = false) -> Int64 {
        guard let dh = opendir(path) else { return 0 }
        defer { closedir(dh) }
        let fd = dirfd(dh)

        var al = attrlist()
        al.bitmapcount = 5
        al.commonattr = 0x80000000 | 0x1 | 0x8 | 0x20000000   // returned | name | objtype | error
        al.fileattr = 0x200                                    // ATTR_FILE_DATALENGTH

        let bufSize = 128 * 1024
        let buf = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 8)
        defer { buf.deallocate() }

        var total: Int64 = 0
        var dirs: [String] = []

        while true {
            let n = getattrlistbulk(fd, &al, buf, bufSize, 0)
            if n <= 0 { break }
            var ptr = buf
            for _ in 0..<n {
                let entryLen = Int(ptr.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
                if entryLen <= 0 { break }
                var off = 4
                let returned = ptr.loadUnaligned(fromByteOffset: off, as: attribute_set_t.self)
                off += MemoryLayout<attribute_set_t>.size

                var name = ""
                if returned.commonattr & 0x1 != 0 {
                    let ref = ptr.loadUnaligned(fromByteOffset: off, as: attrreference_t.self)
                    let base = ptr.advanced(by: off + Int(ref.attr_dataoffset))
                    name = String(cString: base.assumingMemoryBound(to: CChar.self))
                    off += MemoryLayout<attrreference_t>.size
                }
                var objType: UInt32 = 0
                if returned.commonattr & 0x8 != 0 {
                    objType = ptr.loadUnaligned(fromByteOffset: off, as: UInt32.self)
                    off += MemoryLayout<UInt32>.size
                }
                if returned.commonattr & 0x20000000 != 0 {
                    off += MemoryLayout<UInt32>.size
                }
                var size: Int64 = 0
                if returned.fileattr & 0x200 != 0 {
                    size = ptr.loadUnaligned(fromByteOffset: off, as: Int64.self)
                    off += MemoryLayout<Int64>.size
                }
                _ = off
                ptr = ptr.advanced(by: entryLen)

                if name == "." || name == ".." || name.isEmpty { continue }
                count += 1
                if objType == 2 {          // VDIR
                    dirs.append(name)
                } else {
                    total += size
                }
            }
        }

        if parallel, dirs.count >= 3 {
            // 子目录互不依赖，并行递归（只在顶层开，避免线程爆炸）
            let lock = NSLock()
            var parts = [[String: Int64]](repeating: [:], count: dirs.count)
            var totals = [Int64](repeating: 0, count: dirs.count)
            var subCount = 0
            DispatchQueue.concurrentPerform(iterations: dirs.count) { i in
                let p = path.hasSuffix("/") ? path + dirs[i] : path + "/" + dirs[i]
                var local: [String: Int64] = [:]
                var c = 0
                totals[i] = bulkScan(p, into: &local, count: &c, parallel: false)
                lock.lock()
                parts[i] = local
                subCount += c
                lock.unlock()
            }
            for i in 0..<dirs.count {
                for (k, v) in parts[i] { sizes[k] = v }
                total += totals[i]
            }
            count += subCount
        } else {
            for d in dirs {
                let p = path.hasSuffix("/") ? path + d : path + "/" + d
                total += bulkScan(p, into: &sizes, count: &count)
            }
        }
        sizes[path] = total
        return total
    }

    /// 只列一层（不递归），返回 (名字, 大小, 是否目录)。
    /// 用来补上「体积表只记目录、不记文件」的缺口：钻取到全是文件的目录时不再显示 0B。
    static func directEntries(_ path: String) -> [(name: String, size: Int64, isDir: Bool)] {
        guard let dh = opendir(path) else { return [] }
        defer { closedir(dh) }
        let fd = dirfd(dh)

        var al = attrlist()
        al.bitmapcount = 5
        al.commonattr = 0x80000000 | 0x1 | 0x8 | 0x20000000
        al.fileattr = 0x200

        let bufSize = 128 * 1024
        let buf = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 8)
        defer { buf.deallocate() }

        var out: [(String, Int64, Bool)] = []
        while true {
            let n = getattrlistbulk(fd, &al, buf, bufSize, 0)
            if n <= 0 { break }
            var ptr = buf
            for _ in 0..<n {
                let entryLen = Int(ptr.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
                if entryLen <= 0 { break }
                var off = 4
                let returned = ptr.loadUnaligned(fromByteOffset: off, as: attribute_set_t.self)
                off += MemoryLayout<attribute_set_t>.size
                var name = ""
                if returned.commonattr & 0x1 != 0 {
                    let ref = ptr.loadUnaligned(fromByteOffset: off, as: attrreference_t.self)
                    let base = ptr.advanced(by: off + Int(ref.attr_dataoffset))
                    name = String(cString: base.assumingMemoryBound(to: CChar.self))
                    off += MemoryLayout<attrreference_t>.size
                }
                var objType: UInt32 = 0
                if returned.commonattr & 0x8 != 0 {
                    objType = ptr.loadUnaligned(fromByteOffset: off, as: UInt32.self)
                    off += MemoryLayout<UInt32>.size
                }
                if returned.commonattr & 0x20000000 != 0 { off += MemoryLayout<UInt32>.size }
                var size: Int64 = 0
                if returned.fileattr & 0x200 != 0 {
                    size = ptr.loadUnaligned(fromByteOffset: off, as: Int64.self)
                    off += MemoryLayout<Int64>.size
                }
                ptr = ptr.advanced(by: entryLen)
                if name == "." || name == ".." || name.isEmpty { continue }
                out.append((name, size, objType == 2))
            }
        }
        return out
    }

    /// 顶层目录并发扫描；每完成一个顶层目录回调一次（用于边扫边画）
    static func fastSizeMap(root: String,
                            token: CancelToken? = nil,
                            onFolder: ((_ name: String, _ path: String, _ size: Int64, _ done: Int, _ total: Int) -> Void)? = nil) -> [String: Int64] {
        let rootPath = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath().path
        var tops: [(name: String, path: String)] = []
        for e in directEntries(rootPath) where e.isDir && e.name != ".DS_Store" {
            let p = rootPath.hasSuffix("/") ? rootPath + e.name : rootPath + "/" + e.name
            tops.append((e.name, p))
        }

        if tops.isEmpty {
            var sizes: [String: Int64] = [:]
            var c = 0
            bulkScan(rootPath, into: &sizes, count: &c)
            return sizes
        }

        let lk = NSLock()
        var parts = [[String: Int64]](repeating: [:], count: tops.count)
        var done = 0
        DispatchQueue.concurrentPerform(iterations: tops.count) { i in
            if token?.isCancelled == true { return }
            var local: [String: Int64] = [:]
            var c = 0
            let usePar = ProcessInfo.processInfo.environment["LEL_NOPAR"] != "1"
            let total = bulkScan(tops[i].path, into: &local, count: &c, parallel: usePar)
            lk.lock()
            parts[i] = local
            done += 1
            let d = done
            lk.unlock()
            onFolder?(tops[i].name, tops[i].path, total, d, tops.count)
        }

        var sizes: [String: Int64] = [:]
        sizes.reserveCapacity(150_000)
        for p in parts { for (k, v) in p { sizes[k] = v } }
        return sizes
    }

    /// 用「路径 → 体积」表按指定层级切出树（纯内存操作，毫秒级）。
    /// 改层级不需要重新扫描，就是靠这个。
    static func treeFromSizes(root: String, sizes: [String: Int64], depth: Int) -> DiskNode {
        let rootPath = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath().path
        let name = (rootPath as NSString).lastPathComponent
        let built = buildTree(rootPath: rootPath, sizes: sizes, depth: max(1, min(8, depth)))
        // 目录自身的真实体积（体积表里有就以它为准，children 只覆盖子目录）
        let real = sizes[rootPath] ?? built.total
        var node = DiskNode(name: name.isEmpty ? rootPath : name, path: rootPath,
                            size: max(real, built.total), children: built.children)

        // 缺口 = 目录体积 − 子目录体积之和 = 直接躺在这个目录里的文件
        let covered = built.children.reduce(Int64(0)) { $0 + $1.size }
        let gap = real - covered
        if gap > 512 * 1024 || (built.children.isEmpty && real > 0) {
            let entries = directEntries(rootPath).filter { !$0.isDir && $0.size > 0 }
            var leaves: [DiskNode] = entries
                .sorted { $0.size > $1.size }
                .prefix(60)
                .map { e in
                    let p = rootPath.hasSuffix("/") ? rootPath + e.name : rootPath + "/" + e.name
                    return DiskNode(name: e.name, path: p, size: e.size)
                }
            let rest = entries.reduce(Int64(0)) { $0 + $1.size } - leaves.reduce(Int64(0)) { $0 + $1.size }
            if rest > 0 {
                leaves.append(DiskNode(name: t("map.filesRest"), path: rootPath + "/.__files__", size: rest))
            }
            if !leaves.isEmpty {
                node.children = (node.children + leaves).sorted { $0.size > $1.size }
            }
        }
        return node
    }

    /// 扫描结果落盘（LZFSE 压缩，140k 条目录大约 1–2 MB），下次打开地图可直接复用
    static func saveSizeMap(_ sizes: [String: Int64], root: String) {
        let rootPath = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath().path
        let key = rootPath.replacingOccurrences(of: "/", with: "_")
        let url = URL(fileURLWithPath: "\(cacheDir())/sizes_\(key).lz")
        let payload: [String: Any] = ["root": rootPath, "date": Date().timeIntervalSince1970, "sizes": sizes]
        guard let data = try? PropertyListSerialization.data(fromPropertyList: payload, format: .binary, options: 0),
              let packed = try? (data as NSData).compressed(using: .lzfse) else { return }
        try? packed.write(to: url)
    }

    static func loadSizeMap(root: String, maxAge: TimeInterval = 600) -> [String: Int64]? {
        let rootPath = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath().path
        let key = rootPath.replacingOccurrences(of: "/", with: "_")
        let url = URL(fileURLWithPath: "\(cacheDir())/sizes_\(key).lz")
        guard let packed = try? Data(contentsOf: url),
              let raw = try? (packed as NSData).decompressed(using: .lzfse) as Data,
              let obj = try? PropertyListSerialization.propertyList(from: raw, format: nil),
              let dict = obj as? [String: Any],
              let date = dict["date"] as? Double,
              Date().timeIntervalSince1970 - date < maxAge,
              dict["root"] as? String == rootPath,
              let sizes = dict["sizes"] as? [String: Int64], !sizes.isEmpty else { return nil }
        return sizes
    }

    /// 解析 du 输出（每行「KB<TAB>路径」）
    private static func parseDu(_ out: String, into sizes: inout [String: Int64]) {
        for line in out.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2,
                  let kb = Int64(parts[0].trimmingCharacters(in: .whitespaces)) else { continue }
            let p = String(parts[1]).trimmingCharacters(in: .whitespaces)
            let norm = URL(fileURLWithPath: p).standardizedFileURL.path
            sizes[norm] = kb * 1024
        }
    }

    /// 把扁平的「路径 → 体积」表还原成树。
    /// 一次性建立 parent → children 索引（O(n)），避免原来那种「每个父目录都全表扫一遍」的 O(n²)。
    private static let indexLock = NSLock()
    private static var indexCache: [String: (Int, [String: [(String, Int64)]])] = [:]

    /// 把「路径 → 体积」表建成 parent → children 索引；同一份表只建一次，
    /// 之后改层级、钻进子目录都是内存切片，毫秒级。
    private static func childIndex(rootPath: String, sizes: [String: Int64]) -> [String: [(String, Int64)]] {
        let key = rootPath + "#" + String(sizes.count)
        indexLock.lock()
        if let hit = indexCache[key] { indexLock.unlock(); return hit.1 }
        indexLock.unlock()

        var childrenOf: [String: [(String, Int64)]] = [:]
        childrenOf.reserveCapacity(sizes.count)
        for (p, sz) in sizes where p != rootPath {
            let parent = (p as NSString).deletingLastPathComponent
            childrenOf[parent, default: []].append(((p as NSString).lastPathComponent, sz))
        }
        indexLock.lock()
        if indexCache.count > 4 { indexCache.removeAll() }
        indexCache[key] = (sizes.count, childrenOf)
        indexLock.unlock()
        return childrenOf
    }

    private static func buildTree(rootPath: String, sizes: [String: Int64], depth: Int) -> (children: [DiskNode], total: Int64) {
        let childrenOf = childIndex(rootPath: rootPath, sizes: sizes)

        func join(_ p: String, _ n: String) -> String {
            p.hasSuffix("/") ? p + n : p + "/" + n
        }

        func build(_ p: String, _ level: Int) -> [DiskNode] {
            guard level > 0, let kids = childrenOf[p], !kids.isEmpty else { return [] }
            var out: [DiskNode] = []
            out.reserveCapacity(kids.count)
            for (name, sz) in kids {
                let cp = join(p, name)
                out.append(DiskNode(name: name, path: cp, size: sz,
                                    children: build(cp, level - 1)))
            }
            return out.sorted { $0.size > $1.size }
        }

        let kids = build(rootPath, depth)
        let total = kids.reduce(Int64(0)) { $0 + $1.size }
        return (kids, total)
    }

    /// 存储地图：先查本地缓存（10 分钟），没有就用 getattrlistbulk 并发扫一遍。
    /// 只扫一次「路径 → 体积」全集，之后切任何层级都是纯内存操作，秒出。
    static func diskTree(root: String, depth rawDepth: Int, useCache: Bool = true,
                         token: CancelToken? = nil,
                         progress: ((Double, Int) -> Void)? = nil,
                         onFolder: ((String, String, Int64, Int, Int) -> Void)? = nil,
                         onSizes: (([String: Int64]) -> Void)? = nil) -> DiskNode {
        let depth = max(1, min(8, rawDepth))
        let rootPath = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath().path

        if useCache, let cached = loadSizeMap(root: rootPath) {
            progress?(1, 0)
            onSizes?(cached)
            return treeFromSizes(root: rootPath, sizes: cached, depth: depth)
        }

        let sizes = fastSizeMap(root: rootPath, token: token, onFolder: onFolder)
        if token?.isCancelled == true {
            return DiskNode(name: (rootPath as NSString).lastPathComponent, path: rootPath, size: 0)
        }

        var node = treeFromSizes(root: rootPath, sizes: sizes, depth: depth)
        if node.children.isEmpty {
            // 极端权限情况下的兜底：至少把顶层目录列出来，不要显示「0 项」
            var s2: [String: Int64] = [:]
            parseDu(Shell.run("/usr/bin/du", ["-k", "-d", "1", rootPath], token: token), into: &s2)
            if let es = try? FileManager.default.contentsOfDirectory(atPath: rootPath) {
                node.children = es.filter { $0 != ".DS_Store" }.map {
                    let p = rootPath.hasSuffix("/") ? rootPath + $0 : rootPath + "/" + $0
                    return DiskNode(name: $0, path: p, size: s2[p] ?? 0)
                }.sorted { $0.size > $1.size }
                node.size = node.children.reduce(0) { $0 + $1.size }
            }
        }
        saveSizeMap(sizes, root: rootPath)
        onSizes?(sizes)
        progress?(1, 0)
        return node
    }


    // MARK: 顶层分类占用

    private static func displayName(_ raw: String) -> String {
        let zh: [String: String] = [
            "Desktop": "桌面", "Documents": "文稿", "Downloads": "下载", "Movies": "影片",
            "Music": "音乐", "Pictures": "图片", "Library": "资源库", "Public": "公共",
            ".Trash": "废纸篓", "Applications": "应用程序", "System": "系统",
        ]
        let en: [String: String] = [
            "Desktop": "Desktop", "Documents": "Documents", "Downloads": "Downloads", "Movies": "Movies",
            "Music": "Music", "Pictures": "Pictures", "Library": "Library", "Public": "Public",
            ".Trash": "Trash", "Applications": "Applications", "System": "System",
        ]
        if L.lang == "zh" { return zh[raw] ?? raw }
        return en[raw] ?? raw
    }

    /// 1.5.4：整个家目录的 du 很贵（老机器上一分钟以上），加单飞 + 15 分钟缓存，
    /// 避免界面每次重建都重新跑一遍，把磁盘和 CPU 拖死。
    private static let tlLock = NSLock()
    private static var tlCache: (at: Date, list: [Category])?
    private static var tlBusy = false

    static func topLevelUsage(force: Bool = false) -> [Category] {
        tlLock.lock()
        if !force, let c = tlCache, Date().timeIntervalSince(c.at) < 900 {
            tlLock.unlock(); return c.list
        }
        if tlBusy { tlLock.unlock(); return tlCache?.list ?? [] }
        tlBusy = true
        tlLock.unlock()

        let list = topLevelUsageUncached()

        tlLock.lock()
        tlBusy = false
        tlCache = (Date(), list)
        tlLock.unlock()
        return list
    }

    private static func topLevelUsageUncached() -> [Category] {
        var list: [(String, Int64)] = []
        let out = Shell.run("/usr/bin/du", ["-k", "-d", "1", home])
        for line in out.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, let kb = Int64(parts[0].trimmingCharacters(in: .whitespaces)) else { continue }
            let p = String(parts[1])
            guard p != home else { continue }
            let name = (p as NSString).lastPathComponent
            guard !name.isEmpty, !name.hasPrefix(".") else { continue }
            list.append((displayName(name), kb * 1024))
        }
        let apps = sizeOf("/Applications")
        if apps > 0 { list.append((displayName("Applications"), apps)) }

        list.sort { $0.1 > $1.1 }
        var result = list.prefix(6).map { Category(name: $0.0, size: $0.1) }
        let rest = list.dropFirst(6).reduce(Int64(0)) { $0 + $1.1 }
        if rest > 0 {
            result.append(Category(name: L.s("cat.other"), size: rest))
        }
        return result
    }
    // MARK: - 工具箱：应用列表

    static func appsList() -> [AppInfo] {
        let fm = FileManager.default
        var paths: [String] = []
        for root in ["/Applications", "\(home)/Applications"] {
            guard let es = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for e in es where e.hasSuffix(".app") { paths.append("\(root)/\(e)") }
        }
        guard !paths.isEmpty else { return [] }
        let out = Shell.run("/usr/bin/du", ["-sk"] + paths)
        var sizeMap: [String: Int64] = [:]
        for line in out.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, let kb = Int64(parts[0].trimmingCharacters(in: .whitespaces)) else { continue }
            sizeMap[String(parts[1])] = kb * 1024
        }
        var list: [AppInfo] = []
        for p in paths {
            let name = ((p as NSString).lastPathComponent as NSString).deletingPathExtension
            var bid = ""
            if let d = try? Data(contentsOf: URL(fileURLWithPath: "\(p)/Contents/Info.plist")),
               let dict = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any] {
                bid = dict["CFBundleIdentifier"] as? String ?? ""
            }
            list.append(AppInfo(path: p, name: name, size: sizeMap[p] ?? sizeOf(p), bundleID: bid))
        }
        return list.sorted { $0.size > $1.size }
    }

    /// 单个路径移入废纸篓（返回是否成功）
    static func trashSingle(_ path: String, subfolder: String = "Tools") -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return true }
        let dest = trashRoot + "/" + subfolder
        try? FileManager.default.createDirectory(atPath: dest, withIntermediateDirectories: true)
        let name = (path as NSString).lastPathComponent
        var target = dest + "/" + name
        if FileManager.default.fileExists(atPath: target) {
            // 1.6.4：原来用「秒级时间戳」拼接，同一秒删两个同名文件会撞在一起，
            // 后一个直接覆盖前一个（等于静默丢数据）。改成毫秒 + 自增，保证唯一。
            let ms = Int(Date().timeIntervalSince1970 * 1000)
            var n = 0
            repeat {
                target = dest + "/\(ms)_\(n)_\(name)"
                n += 1
            } while FileManager.default.fileExists(atPath: target)
        }
        do {
            try FileManager.default.moveItem(atPath: path, toPath: target)
            return true
        } catch {
            return false
        }
    }

    /// 找出某 App 的相关残留目录（不删除，仅列出）
    static func leftovers(of app: AppInfo) -> [String] {
        var out: [String] = []
        let areas = ["Application Support", "Caches", "Containers", "Application Scripts",
                     "HTTPStorages", "Saved Application State", "WebKit", "Preferences"]
        let keys = [app.bundleID, app.name].filter { !$0.isEmpty }
        for area in areas {
            let base = "\(home)/Library/\(area)"
            guard let es = try? FileManager.default.contentsOfDirectory(atPath: base) else { continue }
            for e in es {
                for k in keys where e.lowercased().contains(k.lowercased()) {
                    out.append("\(base)/\(e)")
                    break
                }
            }
        }
        return out
    }

    // MARK: - 工具箱：重复文件

    /// 扫描范围：用户最常放东西的几个文件夹，跳过资源库/依赖目录，保证不卡
    private static func dupRoots() -> [String] {
        ["\(home)/Downloads", "\(home)/Desktop", "\(home)/Documents", "\(home)/Movies", "\(home)/Pictures"]
    }

    private static let dupSkipDirs: Set<String> = [
        "Library", "node_modules", ".git", ".Trash", "Applications", "System",
        ".npm", ".cache", "DerivedData", "Photos Library.photoslibrary",
    ]

    /// 快速内容指纹：只读前 64KB + 文件大小，忽略文件名。够快也够准。
    private static func quickFingerprint(_ path: String, size: Int64) -> String? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        let head = (try? fh.read(upToCount: 65536)) ?? Data()
        if head.isEmpty { return nil }
        var hasher = Insecure.MD5()
        hasher.update(data: head)
        // 再取尾部 64KB：只读两头，几乎不会误判，也不用整文件哈希
        if size > 131_072, (try? fh.seek(toOffset: UInt64(size - 65536))) != nil,
           let tail = try? fh.read(upToCount: 65536) {
            hasher.update(data: tail)
        }
        hasher.update(data: Data("\(size)".utf8))
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 完整内容哈希（仅用于大小相差 0.5KB 以内的候选，数量很少）
    private static func fullHash(_ path: String) -> String {
        Shell.run("/sbin/md5", ["-q", path]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 内容重复：大小相同（或相差 ≤ 0.5KB）再看内容指纹，名字不参与判断
    static func duplicates(minKB: Int = 64, limit: Int = 1500,
                           token: CancelToken? = nil) -> [DupGroup] {
        let fm = FileManager.default
        var files: [(path: String, name: String, size: Int64)] = []
        let minBytes = Int64(minKB) * 1024
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        for root in dupRoots() {
            // 用预取属性的 URL 枚举，避免对每个文件单独 stat（几十万次会很慢）
            guard let en = fm.enumerator(at: URL(fileURLWithPath: root),
                                         includingPropertiesForKeys: Array(keys),
                                         options: [.skipsHiddenFiles]) else { continue }
            while let url = en.nextObject() as? URL {
                if token?.isCancelled == true { return [] }
                let rel = url.path.replacingOccurrences(of: root + "/", with: "")
                let parts = rel.split(separator: "/").map(String.init)
                if parts.contains(where: { dupSkipDirs.contains($0) }) { continue }
                guard let rv = try? url.resourceValues(forKeys: keys),
                      rv.isRegularFile == true,
                      let size = rv.fileSize, Int64(size) >= minBytes else { continue }
                if ProtectedPaths.isProtected(url.path) { continue }
                files.append((url.path, url.lastPathComponent, Int64(size)))
                if files.count >= limit { break }
            }
            if files.count >= limit { break }
        }

        if ProcessInfo.processInfo.environment["LEL_DEBUG"] == "1" {
            FileHandle.standardError.write("DUP collected \(files.count)\n".data(using: .utf8)!)
        }
        // 按 512B 分桶：同桶内大小最多差 511B，正好覆盖「相差 0.5K」
        var buckets: [Int64: [(path: String, name: String, size: Int64)]] = [:]
        for f in files { buckets[f.size / 512, default: []].append(f) }

        var groups: [DupGroup] = []
        var hashed = 0
        for (_, bucket) in buckets {
            guard bucket.count > 1 else { continue }
            if token?.isCancelled == true { break }
            // 优先比较名字也相同的组合（用户最关心），再退回纯内容比对
            var byHash: [String: [(path: String, name: String, size: Int64)]] = [:]
            for f in bucket {
                guard hashed < limit * 2 else { break }
                guard let fp = autoreleasepool(invoking: { quickFingerprint(f.path, size: f.size) }) else { continue }
                hashed += 1
                byHash[fp, default: []].append(f)
            }
            for (_, fs) in byHash where fs.count > 1 {
                // 头尾各 64KB 指纹一致即视为同一内容（大小可能差 ≤0.5KB）
                let sz = fs.map { $0.size }.min() ?? 0
                groups.append(DupGroup(kind: .content, size: sz, files: fs.map { $0.path }.sorted()))
            }
        }
        if ProcessInfo.processInfo.environment["LEL_DEBUG"] == "1" {
            FileHandle.standardError.write("DUP hashed \(hashed) groups \(groups.count)\n".data(using: .utf8)!)
        }
        files.removeAll(keepingCapacity: false)
        buckets.removeAll(keepingCapacity: false)
        // 1.6.0：头尾指纹只是快筛，最终判定交给全文件 SHA-256
        groups = FullHash.verify(groups, token: token)
        // 名字也相同的排前面，再按浪费空间排序
        return groups.sorted { a, b in
            let an = Set(a.files.map { ($0 as NSString).lastPathComponent.lowercased() }).count == 1
            let bn = Set(b.files.map { ($0 as NSString).lastPathComponent.lowercased() }).count == 1
            if an != bn { return an }
            return a.wasted > b.wasted
        }
    }

    /// 同名项目：名字相同的文件 / 文件夹（可能复制错位置）
    /// 两步走：先只记名字（快、省内存），再对重名的少数项目取属性，避免对几十万个文件逐个 stat
    static func sameNameGroups(limit: Int = 80, token: CancelToken? = nil) -> [DupGroup] {
        let fm = FileManager.default
        var byName: [String: [String]] = [:]
        var visited = 0
        let maxVisited = 40_000
        for root in dupRoots().prefix(3) {
            guard let en = fm.enumerator(atPath: root) else { continue }
            while let rel = en.nextObject() as? String {
                if token?.isCancelled == true { return [] }
                visited += 1
                if visited > maxVisited { break }
                let parts = rel.split(separator: "/").map(String.init)
                if parts.contains(where: { dupSkipDirs.contains($0) }) { continue }
                let name = parts.last ?? rel
                if name.hasPrefix(".") { continue }
                byName[name.lowercased(), default: []].append("\(root)/\(rel)")
            }
            if visited > maxVisited { break }
        }
        var groups: [DupGroup] = []
        for (_, paths) in byName where paths.count > 1 {
            if groups.count >= limit { break }
            if token?.isCancelled == true { break }
            var isFolder = false
            var size: Int64 = 0
            var minS: Int64 = .max
            var maxS: Int64 = 0
            for p in paths.prefix(12) {
                guard let a = try? fm.attributesOfItem(atPath: p) else { continue }
                if a[.type] as? FileAttributeType == .typeDirectory {
                    isFolder = true
                } else if let s = (a[.size] as? NSNumber)?.int64Value {
                    size += s
                    minS = min(minS, s)
                    maxS = max(maxS, s)
                }
            }
            // 同名但体积差太多的（比如各项目里的 game.js）不算“可疑重复”，跳过，避免噪音
            let sameSize = isFolder || (maxS - minS <= 512)
            if !sameSize { continue }
            let display = (paths[0] as NSString).lastPathComponent
            groups.append(DupGroup(kind: .name, size: size, files: paths.sorted(),
                                   name: display, isFolder: isFolder, sameSize: sameSize))
        }
        return groups.sorted { $0.files.count > $1.files.count }
    }

    // MARK: - 工具箱：进程与内存

    static func processes(limit: Int = 12) -> [ProcInfo] {
        let out = Shell.run("/bin/ps", ["-axo", "pid=,rss=,comm="])
        var list: [ProcInfo] = []
        for line in out.split(separator: "\n") {
            let t = line.split(separator: " ", omittingEmptySubsequences: true)
            guard t.count >= 3, let pid = Int(t[0]), let rss = Int64(t[1]) else { continue }
            let name = t[2...].joined(separator: " ")
            let short = (name as NSString).lastPathComponent
            list.append(ProcInfo(pid: pid, name: short, rss: rss * 1024, path: name))
        }
        return Array(list.sorted { $0.rss > $1.rss }.prefix(limit))
    }

    /// 本进程实际占用：取 task_vm_info.phys_footprint，与活动监视器「内存」列同口径。
    /// 旧实现用 ps 的 RSS，会把 dyld 共享缓存、SwiftUI/AppKit 的共享只读页全算进来，
    /// 一个几乎空转的 SwiftUI 应用也能报到 150 MB+，数字看着吓人但并不真占。
    static func ownMemory() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr -> kern_return_t in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { p in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), p, &count)
            }
        }
        if kr == KERN_SUCCESS, info.phys_footprint > 0 {
            return Int64(info.phys_footprint)
        }
        // 兜底：真拿不到就退回 RSS，宁可偏高也不要显示 0
        let out = Shell.run("/bin/ps", ["-o", "rss=", "-p", "\(ProcessInfo.processInfo.processIdentifier)"])
        return (Int64(out.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0) * 1024
    }

    // MARK: - 工具箱：废纸篓

    static func trashSize() -> (size: Int64, count: Int) {
        let p = "\(home)/.Trash"
        let size = sizeOf(p)
        let count = (try? FileManager.default.contentsOfDirectory(atPath: p))?.count ?? 0
        return (size, count)
    }

    // MARK: - 工具箱：时间机器快照

    static func snapshots() -> [String] {
        let out = Shell.run("/usr/bin/tmutil", ["listlocalsnapshots", "/"])
        return out.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.contains("com.apple.TimeMachine") }
    }

    // MARK: - 工具箱：登录项 / 系统

    static func loginItems() -> [String] {
        var out: [String] = []
        for base in ["\(home)/Library/LaunchAgents", "/Library/LaunchAgents"] {
            guard let es = try? FileManager.default.contentsOfDirectory(atPath: base) else { continue }
            for e in es where e.hasSuffix(".plist") {
                out.append(((e as NSString).deletingPathExtension))
            }
        }
        return out.sorted()
    }

    static func memory() -> (total: Int64, free: Int64) {
        var total: Int64 = Int64(ProcessInfo.processInfo.physicalMemory)
        let out = Shell.run("/usr/bin/vm_stat", [])
        var pageSize: Int64 = 4096
        if let r = out.range(of: "page size of ") {
            let tail = out[r.upperBound...]
            let num = tail.prefix(while: { $0.isNumber })
            if let v = Int64(num) { pageSize = v }
        }
        func pages(_ key: String) -> Int64 {
            for line in out.split(separator: "\n") where line.contains(key) {
                let digits = line.compactMap { $0.isNumber ? $0 : nil }
                if let v = Int64(String(digits)) { return v * pageSize }
            }
            return 0
        }
        let free = pages("Pages free") + pages("Pages inactive") + pages("Pages speculative")
        if total <= 0 { total = 8 * 1024 * 1024 * 1024 }
        return (total, min(free, total))
    }

    // MARK: - 历史记录

    private static var historyURL: URL {
        let base = "\(home)/Library/Application Support/LeleleCleaner"
        try? FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
        return URL(fileURLWithPath: "\(base)/history.json")
    }

    static func loadHistory() -> [HistoryEntry] {
        guard let d = try? Data(contentsOf: historyURL),
              let list = try? JSONDecoder().decode([HistoryEntry].self, from: d) else { return [] }
        return list
    }

    static func appendHistory(_ e: HistoryEntry) {
        var list = loadHistory()
        list.insert(e, at: 0)
        if list.count > 100 { list = Array(list.prefix(100)) }
        if let d = try? JSONEncoder().encode(list) { try? d.write(to: historyURL) }
    }

    // MARK: - 导出报告

    static func exportReport(cache: [ScanItem], orphan: [ScanItem],
                             large: [ScanItem], volume: VolumeInfo) -> URL? {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        var md = "# \(L.s("app.name")) · \(L.s("report.title"))\n\n"
        md += "- \(L.s("report.time")): \(f.string(from: Date()))\n"
        md += "- \(L.s("common.total")): \(humanSize(volume.total)) · \(L.s("ov.used")) \(humanSize(volume.used)) · \(L.s("ov.free")) \(humanSize(volume.free))\n\n"

        func section(_ title: String, _ items: [ScanItem]) {
            md += "## \(title)  ·  \(humanSize(items.reduce(0) { $0 + $1.size }))\n\n"
            md += "| \(L.s("common.name")) | \(L.s("common.size")) | \(L.s("common.path")) |\n|---|---:|---|\n"
            for i in items.prefix(100) {
                md += "| \(i.name) | \(humanSize(i.size)) | `\(i.path)` |\n"
            }
            md += "\n"
        }
        section(L.s("clean.filter.cache"), cache)
        section(L.s("clean.filter.orphan"), orphan)
        section(L.s("files.title"), large)

        let name = "LeleleCleaner-Report-\(Int(Date().timeIntervalSince1970)).md"
        let url = URL(fileURLWithPath: "\(home)/Desktop/\(name)")
        do { try md.write(to: url, atomically: true, encoding: .utf8); return url } catch { return nil }
    }

    /// 用户文件 / 应用残留的回收目录（1.3 起改名，不再是「豆包清理的东西」）
    static var trashRoot: String { "\(home)/.Trash/deleted by LeleleCleaner" }
    /// 1.2 及以前的旧目录
    static var legacyTrashRoot: String { "\(home)/.Trash/豆包清理的东西" }

    /// 通用：把任意路径移到 废纸篓/deleted by LeleleCleaner/<时间戳>/
    @discardableResult
    static func trashPaths(_ paths: [String], subfolder: String = "Tools") -> Int {
        let fm = FileManager.default
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HHmm"
        let root = "\(trashRoot)/\(f.string(from: Date()))_\(subfolder)"
        try? fm.createDirectory(atPath: root, withIntermediateDirectories: true)
        var n = 0
        var moved: [String] = []
        var sizes: [String: Int64] = [:]
        for p in paths {
            var dest = "\(root)/\((p as NSString).lastPathComponent)"
            var i = 1
            while fm.fileExists(atPath: dest) {
                i += 1
                dest = "\(root)/\((p as NSString).lastPathComponent)_\(i)"
            }
            if (try? fm.moveItem(atPath: p, toPath: dest)) != nil {
                n += 1
                moved.append(p)
                sizes[p] = sizeOf(p)
            }
        }
        DeleteLog.record(moved, action: "trash", sizes: sizes)
        return n
    }

    /// 彻底删除。只用于「可再生垃圾」（缓存/日志/临时/编译产物）：
    /// 不备份、不进废纸篓、不记录路径 —— 这样空间才是真的腾出来，而不是搬了个家。
    @discardableResult
    static func deletePermanently(_ paths: [String], token: CancelToken? = nil) -> (ok: Int, failed: Int, freed: Int64) {
        let fm = FileManager.default
        var ok = 0, failed = 0
        var freed: Int64 = 0
        var purged: [String] = []
        for p in paths {
            if token?.isCancelled == true { break }
            guard isSafeToDelete(p) else { failed += 1; continue }
            let sz = sizeOf(p)
            do {
                try fm.removeItem(atPath: p)
                ok += 1
                freed += sz
                purged.append(p)
            } catch {
                failed += 1
            }
        }
        DeleteLog.record(purged, action: "purge")
        return (ok, failed, freed)
    }

    /// 护栏：拒绝删除磁盘根、家目录、系统目录、应用目录本体
    static func isSafeToDelete(_ raw: String) -> Bool {
        let path = URL(fileURLWithPath: raw).standardizedFileURL.path
        if ProtectedPaths.isProtected(path) { return false }
        guard (path as NSString).pathComponents.count >= 4 else { return false }
        let banned = ["/", NSHomeDirectory(), "/System", "/Library", "/Applications",
                      "/Users", "/private", "/bin", "/sbin", "/usr", "/etc", "/var", "/Volumes", "/cores"]
        for b in banned {
            let bp = URL(fileURLWithPath: b).standardizedFileURL.path
            if path == bp { return false }
            if b == "/" { continue }
        }
        return true
    }

    /// 把旧目录内容并入新目录（只移动，不删除；条目数不一致就保留原目录）
    /// 返回搬运的条目数
    @discardableResult
    static func migrateLegacyTrash() -> Int {
        let fm = FileManager.default
        let old = legacyTrashRoot
        guard fm.fileExists(atPath: old) else { return 0 }
        let dest = "\(trashRoot)/legacy"
        try? fm.createDirectory(atPath: dest, withIntermediateDirectories: true)
        guard let es = try? fm.contentsOfDirectory(atPath: old) else { return 0 }
        var moved = 0
        for e in es where e != ".DS_Store" {
            var target = "\(dest)/\(e)"
            var i = 1
            while fm.fileExists(atPath: target) {
                i += 1
                target = "\(dest)/\(e)_\(i)"
            }
            if (try? fm.moveItem(atPath: "\(old)/\(e)", toPath: target)) != nil { moved += 1 }
        }
        // 搬空之后才删掉空壳（里面还有东西就留着，绝不强删）
        if let rest = try? fm.contentsOfDirectory(atPath: old),
           rest.filter({ $0 != ".DS_Store" }).isEmpty {
            try? fm.removeItem(atPath: old)
        }
        return moved
    }

    /// 清空废纸篓（不可恢复）
    @discardableResult
    static func emptyTrash() -> Bool {
        let fm = FileManager.default
        let p = "\(home)/.Trash"
        guard let es = try? fm.contentsOfDirectory(atPath: p) else { return false }
        var ok = true
        for e in es where e != ".DS_Store" {
            do { try fm.removeItem(atPath: "\(p)/\(e)") } catch { ok = false }
        }
        return ok
    }

    // MARK: - 文件类型占用

    private static let ftLock = NSLock()
    private static var ftCache: (at: Date, list: [TypeBucket])?
    private static var ftBusy = false

    static func fileTypeUsage(force: Bool = false) -> [TypeBucket] {
        ftLock.lock()
        if !force, let c = ftCache, Date().timeIntervalSince(c.at) < 900 {
            ftLock.unlock(); return c.list
        }
        if ftBusy { ftLock.unlock(); return ftCache?.list ?? [] }
        ftBusy = true
        ftLock.unlock()

        let list = fileTypeUsageUncached()

        ftLock.lock()
        ftBusy = false
        ftCache = (Date(), list)
        ftLock.unlock()
        return list
    }

    private static func fileTypeUsageUncached() -> [TypeBucket] {
        let roots = ["\(home)/Desktop", "\(home)/Documents", "\(home)/Downloads",
                     "\(home)/Movies", "\(home)/Music", "\(home)/Pictures"]
        let quoted = roots.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
        let cmd = "/usr/bin/find \(quoted) -type f -size +512k -print0 2>/dev/null | xargs -0 /usr/bin/stat -f '%z\t%N' 2>/dev/null"
        let out = Shell.run("/bin/sh", ["-c", cmd])

        let cats: [(String, [String])] = [
            ("cat.image", ["png", "jpg", "jpeg", "heic", "gif", "webp", "tiff", "bmp", "raw", "svg", "psd"]),
            ("cat.video", ["mp4", "mov", "mkv", "avi", "webm", "m4v", "flv", "wmv"]),
            ("cat.audio", ["mp3", "wav", "flac", "aac", "m4a", "aiff", "ogg"]),
            ("cat.doc", ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "md", "key", "numbers", "pages", "rtf", "csv"]),
            ("cat.archive", ["zip", "rar", "7z", "tar", "gz", "bz2", "xz", "dmg", "iso", "pkg"]),
            ("cat.code", ["js", "ts", "jsx", "tsx", "py", "swift", "java", "c", "cpp", "h", "html", "css", "json", "sh", "rb", "go", "rs", "sql"]),
        ]
        var sums = [Int64](repeating: 0, count: cats.count + 1)   // 最后一格是其它
        for line in out.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, let size = Int64(parts[0].trimmingCharacters(in: .whitespaces)) else { continue }
            let ext = ((String(parts[1]) as NSString).pathExtension).lowercased()
            var idx = cats.count
            for (i, c) in cats.enumerated() where c.1.contains(ext) { idx = i; break }
            sums[idx] += size
        }
        var result: [TypeBucket] = []
        for (i, c) in cats.enumerated() where sums[i] > 0 {
            result.append(TypeBucket(name: L.s(c.0), size: sums[i], index: i))
        }
        if sums[cats.count] > 0 {
            result.append(TypeBucket(name: L.s("cat.other"), size: sums[cats.count], index: cats.count))
        }
        return result.sorted { $0.size > $1.size }
    }
}

// MARK: - 工具箱模型

struct AppInfo: Identifiable, Hashable, Sendable {
    var id: String { path }
    var path: String
    var name: String
    var size: Int64
    var bundleID: String
}

enum DupKind: String, Sendable {
    case content
    case name
}

struct DupGroup: Identifiable, Sendable {
    var id: String { "\(kind.rawValue)-\(files.first ?? UUID().uuidString)" }
    var kind: DupKind = .content
    var size: Int64
    var files: [String]
    var name: String = ""
    var isFolder: Bool = false
    var sameSize: Bool = true
    /// 1.6.0：是否已通过全文件 SHA-256 二次校验
    var verified: Bool = false
    var wasted: Int64 { kind == .content ? size * Int64(max(0, files.count - 1)) : 0 }
    /// 是否每个路径的文件名都一样
    var sameName: Bool {
        Set(files.map { ($0 as NSString).lastPathComponent.lowercased() }).count == 1
    }
}

struct ProcInfo: Identifiable, Sendable {
    var id: Int { pid }
    var pid: Int
    var name: String
    var rss: Int64
    var path: String = ""
}

struct TypeBucket: Identifiable, Sendable {
    var id: Int { index }
    var name: String
    var size: Int64
    var index: Int
}

struct HistoryEntry: Identifiable, Codable, Sendable {
    var id = UUID()
    var date: Date
    var items: Int
    var freed: Int64
}
