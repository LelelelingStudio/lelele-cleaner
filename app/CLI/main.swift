import Foundation

// MARK: - lclean · command line front-end for Lelele Cleaner
// Shares the same scanning engine as the GUI (Sources/Scanner.swift), so numbers match.
// Output is English by design; the GUI carries the long-form explanation.

enum ANSI {
    static let on = isatty(STDOUT_FILENO) == 1
    static func c(_ code: String, _ s: String) -> String { on ? "\u{001B}[\(code)m\(s)\u{001B}[0m" : s }
    static func bold(_ s: String) -> String { c("1", s) }
    static func dim(_ s: String) -> String { c("2", s) }
    static func green(_ s: String) -> String { c("32", s) }
    static func yellow(_ s: String) -> String { c("33", s) }
    static func red(_ s: String) -> String { c("31", s) }
    static func cyan(_ s: String) -> String { c("36", s) }
}

func human(_ bytes: Int64) -> String {
    let units = ["B", "KB", "MB", "GB", "TB"]
    var v = Double(bytes), i = 0
    while v >= 1024 && i < units.count - 1 { v /= 1024; i += 1 }
    return i == 0 ? "\(Int(v)) B" : String(format: "%.1f %@", v, units[i])
}

func pad(_ s: String, _ n: Int) -> String {
    let w = s.count
    return w >= n ? s : s + String(repeating: " ", count: n - w)
}

func bar(_ ratio: Double, width: Int = 22) -> String {
    let filled = max(0, min(width, Int((ratio * Double(width)).rounded())))
    return String(repeating: "█", count: filled) + String(repeating: "░", count: width - filled)
}

func riskTag(_ r: Risk) -> String {
    switch r {
    case .safe: return ANSI.green("safe")
    case .care: return ANSI.yellow("care")
    case .data: return ANSI.red("data")
    }
}

// MARK: - Progress bar

/// The engine reports no percentage, so this sweeps a bar while the job runs on the
/// calling thread's stack (the animation lives on its own thread) and settles at 100%.
func withProgress<T>(_ label: String, _ work: () -> T) -> T {
    guard ANSI.on else { return work() }
    let started = Date()
    let lock = NSLock()
    var done = false
    let width = 24
    // 进度写 stderr：`lclean tree > out.txt`、`--json | jq` 都不会被进度条污染
    let out = FileHandle.standardError

    let animator = Thread {
        var phase = 0
        while true {
            lock.lock(); let finished = done; lock.unlock()
            if finished { break }
            let elapsed = Date().timeIntervalSince(started)
            var cells = [Character](repeating: "░", count: width)
            for k in 0..<(width * 2 / 5) {
                cells[(phase + k) % width] = "█"
            }
            let pct = min(99, Int(elapsed * 12))
            let text = "\r  " + ANSI.cyan(String(cells)) + " \(pad("\(pct)%", 5)) \(label) \(String(format: "%.1fs", elapsed))"
            out.write(text.data(using: .utf8)!)
            phase += 1
            usleep(90_000)
        }
    }
    animator.stackSize = 128 * 1024
    animator.start()

    let value = work()

    lock.lock(); done = true; lock.unlock()
    usleep(120_000)
    let elapsed = Date().timeIntervalSince(started)
    let final = "\r  " + ANSI.green(bar(1, width: width)) + " 100%   \(label) \(String(format: "%.1fs", elapsed))" + String(repeating: " ", count: 8) + "\n"
    out.write(final.data(using: .utf8)!)
    return value
}

// MARK: - Commands

let home = NSHomeDirectory()

func cmdOverview() {
    let v = Scanner.volume()
    let used = v.total - v.free
    print(ANSI.bold("Lelele Cleaner · disk overview"))
    print("")
    print("  Disk   \(human(used)) / \(human(v.total))   free \(ANSI.cyan(human(v.free)))")
    print("  " + bar(Double(used) / Double(max(1, v.total)), width: 40) + String(format: "  %.0f%%", Double(used) / Double(max(1, v.total)) * 100))
    print("")
    print(ANSI.bold("  Where space goes"))
    for c in Scanner.topLevelUsage().prefix(8) {
        let ratio = v.total > 0 ? Double(c.size) / Double(v.total) : 0
        print("  " + pad(c.name, 18) + pad(human(c.size), 10) + ANSI.dim(bar(ratio, width: 24)))
    }
    print("")
    print(ANSI.dim("  Next: lclean scan   to see what is reclaimable"))
}

func cmdScan(json: Bool, minMB: Int) {
    if !json { print(ANSI.bold("Reclaimable items") + ANSI.dim("   (read-only, nothing is touched)")) }
    let token = CancelToken()
    let caches = withProgress("scanning caches") {
        Scanner.cacheItems(token: token).filter { $0.size >= Int64(minMB) * 1024 * 1024 }
    }
    let orphans = withProgress("scanning leftovers") {
        Scanner.orphanItems(token: token).filter { $0.size >= 1024 * 1024 }
    }
    let total = caches.reduce(Int64(0)) { $0 + $1.size } + orphans.reduce(Int64(0)) { $0 + $1.size }

    if json {
        let dict: [[String: Any]] = (caches + orphans).map {
            ["name": $0.name, "path": $0.path, "size": $0.size,
             "kind": $0.kind.rawValue, "risk": $0.risk.rawValue]
        }
        if let d = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted]) {
            print(String(data: d, encoding: .utf8) ?? "[]")
        }
        return
    }

    print("")
    var idx = 1
    func line(_ i: Int, _ item: ScanItem) {
        print("  " + pad("\(i).", 5) + riskTag(item.risk) + "  " + pad(human(item.size), 9) + "  " + item.name)
        print("        " + ANSI.dim(item.path))
    }
    for item in caches.sorted(by: { $0.size > $1.size }) { line(idx, item); idx += 1 }
    for item in orphans.sorted(by: { $0.size > $1.size }) { line(idx, item); idx += 1 }
    print("")
    print(ANSI.bold("  Total reclaimable: \(human(total))") + ANSI.dim("   (\(caches.count + orphans.count) items)"))
    print(ANSI.dim("  Clean: lclean clean --safe --dry-run first, then --yes to really move them to Trash"))
}

func renderTree(_ node: DiskNode, prefix: String = "", isLast: Bool = true, depth: Int, maxDepth: Int, total: Int64) {
    let connector = prefix.isEmpty ? "" : (isLast ? "└── " : "├── ")
    let ratio = total > 0 ? Double(node.size) / Double(total) : 0
    let sizeText = pad(human(node.size), 9)
    var label = node.name
    if label.count > 24 { label = String(label.prefix(23)) + "…" }
    print(prefix + ANSI.dim(connector) + pad(label, 26)
          + ANSI.cyan(sizeText)
          + ANSI.dim(bar(ratio, width: 14) + String(format: " %4.1f%%", ratio * 100)))
    guard depth < maxDepth else { return }
    let nextPrefix = prefix + (prefix.isEmpty ? "" : (isLast ? "    " : "│   "))
    let kids = node.children
    for (i, child) in kids.enumerated() {
        renderTree(child, prefix: nextPrefix, isLast: i == kids.count - 1,
                   depth: depth + 1, maxDepth: maxDepth, total: total)
    }
}

func cmdTree(path: String, depth: Int, count: Int) {
    let target = (path as NSString).expandingTildeInPath
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: target, isDirectory: &isDir), isDir.boolValue else {
        print(ANSI.red("Not a folder: \(target)")); exit(1)
    }
    let node = withProgress("measuring \(target.replacingOccurrences(of: home, with: "~"))") {
        Scanner.diskTree(root: target, depth: depth, useCache: true)
    }
    print(ANSI.bold(node.path) + "   " + ANSI.cyan(human(node.size)))
    let total = node.size
    for (i, child) in node.children.prefix(count).enumerated() {
        renderTree(child, isLast: i == min(count, node.children.count) - 1,
                   depth: 1, maxDepth: depth, total: total)
    }
    if node.children.count > count {
        print(ANSI.dim("  … \(node.children.count - count) more items"))
    }
}

func cmdDupes(limit: Int) {
    print(ANSI.bold("Duplicate content (same size or within 0.5 KB; compares first/last 64 KB, names ignored)"))
    let groups = withProgress("hunting duplicates") { Scanner.duplicates(limit: limit) }
    var wasted: Int64 = 0
    for (i, g) in groups.enumerated() {
        wasted += g.wasted
        print("")
        print("  " + ANSI.bold("\(i + 1). \(g.files.count) copies × \(human(g.size))") + ANSI.dim("   reclaim \(human(g.wasted))"))
        for f in g.files {
            print("     " + f.replacingOccurrences(of: home, with: "~"))
        }
    }
    print("")
    print(ANSI.bold("  \(groups.count) groups, about \(human(wasted)) reclaimable"))
}

func cmdNames() {
    print(ANSI.bold("Same-name items (identical name and size)"))
    let groups = withProgress("grouping names") { Scanner.sameNameGroups() }
    for (i, g) in groups.prefix(30).enumerated() {
        print("")
        print("  " + ANSI.bold("\(i + 1). \(g.name)") + ANSI.dim("  \(g.isFolder ? "folder" : "file") · \(g.files.count) places"))
        for f in g.files.prefix(6) {
            print("     " + f.replacingOccurrences(of: home, with: "~"))
        }
        if g.files.count > 6 { print(ANSI.dim("     … \(g.files.count - 6) more")) }
    }
    print("")
    print(ANSI.dim("  \(groups.count) groups"))
}

func cmdClean(safeOnly: Bool, dryRun: Bool, minMB: Int) {
    let all = withProgress("collecting items") { Scanner.cacheItems() + Scanner.orphanItems() }
    let items = all
        .filter { safeOnly ? $0.risk == .safe : true }
        .filter { $0.size >= Int64(minMB) * 1024 * 1024 }
    guard !items.isEmpty else { print("Nothing matches those filters."); return }
    let total = items.reduce(Int64(0)) { $0 + $1.size }
    print(ANSI.bold("Moving \(items.count) items, \(human(total)) → Trash/deleted by LeleleCleaner/cli/"))
    for i in items { print("  · " + i.path.replacingOccurrences(of: home, with: "~")) }
    if dryRun {
        print("")
        print(ANSI.yellow("Dry run (--dry-run): nothing was moved."))
        print(ANSI.dim("When it looks right: lclean clean" + (safeOnly ? " --safe" : "") + " --yes"))
        return
    }
    let moved = withProgress("moving to Trash") {
        Scanner.trashPaths(items.map { $0.path }, subfolder: "cli")
    }
    print("")
    print(ANSI.green("Moved \(moved) items to Trash (restorable)."))
}

func cmdBig(minMB: Int, limit: Int) {
    print(ANSI.bold("Large files · over \(minMB) MB"))
    let files = withProgress("finding large files") {
        Array(Scanner.largeFiles(minMB: minMB).prefix(limit))
    }
    for (i, f) in files.enumerated() {
        print("  " + pad("\(i + 1).", 5) + ANSI.cyan(pad(human(f.size), 10)) + f.path.replacingOccurrences(of: home, with: "~"))
    }
    print("")
    print(ANSI.dim("  \(files.count) files. Per-folder view: lclean tree <path> -d 2"))
}

func cmdTypes() {
    print(ANSI.bold("Space by file type") + ANSI.dim("   (Desktop / Downloads / Documents)"))
    let fm = FileManager.default
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
    var byExt: [String: (count: Int, size: Int64)] = [:]
    for root in ["\(home)/Desktop", "\(home)/Downloads", "\(home)/Documents"] {
        guard let en = fm.enumerator(at: URL(fileURLWithPath: root),
                                     includingPropertiesForKeys: Array(keys),
                                     options: [.skipsHiddenFiles]) else { continue }
        while let url = en.nextObject() as? URL {
            guard let rv = try? url.resourceValues(forKeys: keys),
                  rv.isRegularFile == true, let size = rv.fileSize else { continue }
            let ext = url.pathExtension.lowercased()
            let key = ext.isEmpty ? "(no ext)" : ext
            let old = byExt[key] ?? (0, 0)
            byExt[key] = (old.count + 1, old.size + Int64(size))
        }
    }
    let total = byExt.values.reduce(Int64(0)) { $0 + $1.size }
    for (ext, v) in byExt.sorted(by: { $0.value.size > $1.value.size }).prefix(12) {
        let ratio = total > 0 ? Double(v.size) / Double(total) : 0
        print("  " + pad(ext, 14) + ANSI.cyan(pad(human(v.size), 10)) + ANSI.dim(bar(ratio, width: 16))
              + String(format: " %4.1f%%", ratio * 100) + ANSI.dim("  \(v.count) files"))
    }
    print("")
    print(ANSI.dim("  Total \(human(total))"))
}

func cmdProcs() {
    print(ANSI.bold("Memory usage"))
    print("  This app  " + ANSI.cyan(human(Scanner.ownMemory())))
    print("")
    for p in Scanner.processes(limit: 12) {
        print("  " + pad(human(p.rss), 10) + pad(p.name, 30) + ANSI.dim("pid \(p.pid)"))
    }
}

/// 界面语言：zh / en。--lang 显式指定优先，其次跟系统 LANG 走。
var cliLang = "en"
if let i = CommandLine.arguments.firstIndex(of: "--lang"),
   i + 1 < CommandLine.arguments.count {
    cliLang = CommandLine.arguments[i + 1].hasPrefix("zh") ? "zh" : "en"
} else {
    let env = ProcessInfo.processInfo.environment
    let tag = env["LANG"] ?? env["LC_ALL"] ?? ""
    cliLang = tag.hasPrefix("zh") ? "zh" : "en"
}

func usage() {
    if cliLang == "zh" {
        print("""
        \(ANSI.bold("lclean")) — 了了了清理 · 命令行

        \(ANSI.bold("用法"))
          lclean overview              磁盘概况与空间去向
          lclean scan [--min N] [--json]
                                       列出可清理的缓存与残留
          lclean tree [路径] [-d N]     目录树 + 大小条（默认 ~，深度 3）
          lclean dupes [-n N]          内容完全相同的文件
          lclean names                 同名同大小的文件与文件夹
          lclean big [--min N]         最大的文件（默认 50 MB）
          lclean types                 按扩展名分组统计
          lclean clean [--safe] [--dry-run] [--yes] [--min N]
                                       移入废纸篓；不加 --yes 只预览
          lclean procs                 本 App 与各进程内存占用
          lclean version               版本
          lclean usewhat [--lang zh|en]
                                       打印这份说明

        \(ANSI.bold("说明"))
          · 只用本地文件与系统命令，不联网、不上传。
          · 删除一律进废纸篓的 deleted by LeleleCleaner/cli/，随时可还原。
          · 图形界面里有更详细的中英文说明。
        """)
        return
    }
    print("""
    \(ANSI.bold("lclean")) — Lelele Cleaner, command line

    \(ANSI.bold("Usage"))
      lclean overview              Disk usage and where space goes
      lclean scan [--min N]        List reclaimable caches/leftovers (--json for JSON)
      lclean tree [path] [-d N]    Tree view with size bars (default ~, depth 3)
      lclean dupes [-n N]          Files with identical content (names ignored)
      lclean names                 Same-name, same-size files and folders
      lclean big [--min N]         Largest files (default 50 MB)
      lclean types                 Space grouped by extension
      lclean clean [--safe] [--dry-run] [--yes] [--min N]
                                   Moves items to Trash; dry run unless --yes
      lclean procs                 Memory used by this app and top processes
      lclean version               Print version
      lclean usewhat [--lang zh|en]
                                   Print this help

    \(ANSI.bold("Notes"))
      · Local files and system tools only. No network, no uploads.
      · Everything removed goes to Trash/deleted by LeleleCleaner/cli/ and stays restorable.
      · The GUI explains every option in Chinese and English in more detail.
    """)
}

// MARK: - Entry

var rest = Array(CommandLine.arguments.dropFirst())
let cmd = rest.first ?? "overview"
if !rest.isEmpty { rest.removeFirst() }

var positional: [String] = []
var opts: [String: String] = [:]
var flags = Set<String>()
let valueFlags: Set<String> = ["-d", "--depth", "-n", "--min", "--lang"]
var i = 0
while i < rest.count {
    let a = rest[i]
    if a.hasPrefix("-") {
        if valueFlags.contains(a), i + 1 < rest.count {
            opts[a] = rest[i + 1]
            i += 2
            continue
        }
        flags.insert(a)
        i += 1
    } else {
        positional.append(a)
        i += 1
    }
}

switch cmd {
case "overview", "ov":
    cmdOverview()
case "scan":
    cmdScan(json: flags.contains("--json"), minMB: Int(opts["--min"] ?? "0") ?? 0)
case "tree":
    let path = positional.first ?? home
    let depth = Int(opts["-d"] ?? opts["--depth"] ?? "3") ?? 3
    cmdTree(path: path, depth: max(1, min(8, depth)), count: 40)
case "dupes":
    cmdDupes(limit: Int(opts["-n"] ?? "1500") ?? 1500)
case "names":
    cmdNames()
case "big":
    cmdBig(minMB: Int(opts["--min"] ?? "50") ?? 50, limit: 30)
case "types":
    cmdTypes()
case "clean":
    cmdClean(safeOnly: flags.contains("--safe"),
             dryRun: !flags.contains("--yes") || flags.contains("--dry-run"),
             minMB: Int(opts["--min"] ?? "0") ?? 0)
case "procs", "ps":
    cmdProcs()
case "usewhat", "help", "-h", "--help":
    usage()
case "version", "--version", "-v":
    // 版本号直接从 App 的 Info.plist 读，别再手改第二处
    let exe = Bundle.main.executableURL?.path ?? CommandLine.arguments[0]
    let outside = ((exe as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
    let plist = outside + "/Info.plist"
    let ver = (NSDictionary(contentsOfFile: plist)?["CFBundleShortVersionString"] as? String) ?? "?"
    print("lclean \(ver) · Lelele Cleaner")
default:
    usage()
}
