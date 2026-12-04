import Foundation
import AppKit

/// 1.6.0 删除日志：每一次移入废纸篓 / 彻底删除都留一行，可回溯、可解释。
/// 位置：~/Library/Logs/LeleleCleaner/deletions.log
enum DeleteLog {

    private static let lock = NSLock()
    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    static var dir: String { NSHomeDirectory() + "/Library/Logs/LeleleCleaner" }
    static var file: String { dir + "/deletions.log" }

    /// action: trash / purge
    static func record(_ paths: [String], action: String, sizes: [String: Int64] = [:], note: String = "") {
        guard !paths.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir) {
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }
        if !fm.fileExists(atPath: file) {
            fm.createFile(atPath: file, contents: nil)
        }
        guard let fh = FileHandle(forWritingAtPath: file) else { return }
        defer { try? fh.close() }
        fh.seekToEndOfFile()
        let now = fmt.string(from: Date())
        var buf = ""
        for p in paths {
            let sz = sizes[p].map { String($0) } ?? "-"
            buf += "\(now)\t\(action)\t\(sz)\t\(p)"
            if !note.isEmpty { buf += "\t\(note)" }
            buf += "\n"
        }
        if let d = buf.data(using: .utf8) { fh.write(d) }
    }

    /// 最近 n 条，倒序
    static func recent(_ n: Int = 300) -> [String] {
        guard let all = try? String(contentsOfFile: file, encoding: .utf8) else { return [] }
        let lines = all.split(separator: "\n").map(String.init)
        return Array(lines.suffix(n).reversed())
    }

    static func size() -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: file))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func reveal() {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file)])
    }
}
