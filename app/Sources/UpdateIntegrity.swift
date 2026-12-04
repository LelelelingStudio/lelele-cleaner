import Foundation
import CryptoKit

/// 1.6.2 更新完整性校验（评审第 1 条）：
/// update.json 必须同时给出 sha256 与 Ed25519 签名，两者都对才允许安装。
/// 私钥只存在开发机 ~/Library/Application Support/LeleleCleaner/Signing/ 下，不进仓库、不进 App。
enum UpdateIntegrity {

    /// 发布用公钥（对应私钥在开发机本地）
    static let publicKeyBase64 = "v0ZFN2zOIOGKLQhVdrwxqa2sJo0VWnN/0d3THU3F07w="

    static func sha256Hex(_ path: String) -> String? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        var hasher = SHA256()
        while true {
            let data = (try? fh.read(upToCount: 1024 * 1024)) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 签名对象是「sha256 的小写十六进制字符串」的 UTF-8 字节
    static func verify(sha256Hex: String, signatureBase64: String) -> Bool {
        guard let pubData = Data(base64Encoded: publicKeyBase64),
              let sig = Data(base64Encoded: signatureBase64),
              let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: pubData),
              let msg = sha256Hex.data(using: .utf8) else { return false }
        return pub.isValidSignature(sig, for: msg)
    }

    /// 一次做完「算哈希 + 验哈希值 + 验签名」
    static func check(file: String, expectedSHA: String, signature: String) -> (ok: Bool, reason: String?) {
        guard !expectedSHA.isEmpty, !signature.isEmpty else {
            return (false, L.lang == "zh" ? "更新清单缺少校验信息，已拒绝安装"
                                          : "The update manifest has no checksum; install refused")
        }
        guard let actual = sha256Hex(file) else {
            return (false, L.lang == "zh" ? "读不到下载的安装包" : "Could not read the downloaded package")
        }
        guard actual.lowercased() == expectedSHA.lowercased() else {
            return (false, L.lang == "zh" ? "安装包校验和不一致，可能被替换过，已拒绝安装"
                                          : "Checksum mismatch — the package may have been swapped; install refused")
        }
        guard verify(sha256Hex: actual, signatureBase64: signature) else {
            return (false, L.lang == "zh" ? "安装包签名无效，已拒绝安装"
                                          : "Signature invalid — install refused")
        }
        return (true, nil)
    }
}
