import Foundation

/// 1.6.0 空壳目录：空文件夹、只剩 .git 的废弃项目。
/// 判定保守：只看「目录里没有任何可见文件/子目录」，或者「除 .git 外全空」。
struct EmptyShellItem: Identifiable, Sendable {
    enum Kind: String, Sendable {
        case empty      // 完全空的目录
        case gitOnly    // 只有 .git，没有工作文件
    }
    var id: String { path }
    var path: String
    var size: Int64
    var kind: Kind
    var modified: Date
}

enum EmptyShellScanner {

    private static var home: String { NSHomeDirectory() }

    static var roots: [String] {
        [home + "/Downloads", home + "/Desktop", home + "/Documents",
         home + "/Projects", home + "/Developer", home + "/Movies"]
    }

    private static func visibleChildren(_ dir: String, fm: FileManager) -> [String] {
        guard let all = try? fm.contentsOfDirectory(atPath: dir) else { return [] }
        return all.filter { $0 != ".DS_Store" }
    }

    static func scan(depth: Int = 6, token: CancelToken? = nil) -> [EmptyShellItem] {
        let fm = FileManager.default
        var out: [EmptyShellItem] = []
        var seen = Set<String>()

        for root in roots {
            guard fm.fileExists(atPath: root) else { continue }
            guard let en = fm.enumerator(at: URL(fileURLWithPath: root),
                                         includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                                         options: [.skipsHiddenFiles]) else { continue }
            while let url = en.nextObject() as? URL {
                if token?.isCancelled == true { return out.sorted { $0.size > $1.size } }
                let p = url.path
                if ProtectedPaths.isProtected(p) { continue; en.skipDescendants(); continue }
                let d = p.replacingOccurrences(of: root + "/", with: "").split(separator: "/").count
                if d > depth { en.skipDescendants(); continue }
                let rv = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
                guard rv?.isDirectory == true else { continue }

                let kids = visibleChildren(p, fm: fm)
                let mod = rv?.contentModificationDate ?? Date()
                if kids.isEmpty {
                    if seen.insert(p).inserted {
                        out.append(.init(path: p, size: 0, kind: .empty, modified: mod))
                    }
                    en.skipDescendants()
                } else if kids == [".git"] {
                    if seen.insert(p).inserted {
                        let sz = duSize(p)
                        out.append(.init(path: p, size: sz, kind: .gitOnly, modified: mod))
                    }
                    en.skipDescendants()
                }
            }
        }
        return out.sorted { $0.size > $1.size }
    }

    private static func duSize(_ path: String) -> Int64 {
        let s = Shell.run("/usr/bin/du", ["-sk", path])
        guard let kb = s.split(separator: "\t").first.flatMap({ Int64($0.trimmingCharacters(in: .whitespaces)) })
        else { return 0 }
        return kb * 1024
    }
}
