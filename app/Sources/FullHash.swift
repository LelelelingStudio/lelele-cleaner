import Foundation
import CryptoKit

/// 1.6.0 全文件二次校验：头尾指纹只做快筛，最终判定走完整 SHA-256。
enum FullHash {

    /// 流式 SHA-256，1 MB 一块，不把整个文件读进内存
    static func sha256(_ path: String, token: CancelToken? = nil) -> String? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        var hasher = SHA256()
        while true {
            if token?.isCancelled == true { return nil }
            let data = (try? fh.read(upToCount: 1024 * 1024)) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 把「头尾指纹一致」的组再验一遍：只有全文件哈希也一致才保留。
    /// 组内文件大小可能相差 ≤0.5 KB（历史逻辑），全量哈希会自然把这种伪重复剔除。
    static func verify(_ groups: [DupGroup], token: CancelToken? = nil) -> [DupGroup] {
        var out: [DupGroup] = []
        for g in groups {
            if token?.isCancelled == true { return out }
            guard g.kind == .content, g.files.count > 1 else { out.append(g); continue }
            var byHash: [String: [String]] = [:]
            var order: [String] = []
            for p in g.files {
                guard let h = sha256(p, token: token) else { continue }
                if byHash[h] == nil { order.append(h) }
                byHash[h, default: []].append(p)
            }
            for h in order {
                guard let fs = byHash[h], fs.count > 1 else { continue }
                var ng = g
                ng.files = fs.sorted()
                ng.verified = true
                out.append(ng)
            }
        }
        return out
    }

    /// 单组是否全部一致（UI 上「为什么判定为重复」用）
    static func sameContent(_ paths: [String], token: CancelToken? = nil) -> Bool {
        guard paths.count > 1 else { return false }
        guard let first = sha256(paths[0], token: token) else { return false }
        for p in paths.dropFirst() {
            guard sha256(p, token: token) == first else { return false }
        }
        return true
    }
}
