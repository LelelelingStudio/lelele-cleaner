import Foundation
import CryptoKit

// 用法：xcrun swift Tools/ed_sign.swift <dmg> <私钥文件>
// 输出 sha256 与 Ed25519 签名（签的是 sha256 的十六进制字符串，与 App 内校验一致）
let args = CommandLine.arguments
guard args.count >= 3 else { fputs("usage: ed_sign.swift <file> <keyfile>\n", stderr); exit(1) }
let path = args[1]
guard let keyB64 = try? String(contentsOfFile: args[2], encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines),
      let keyData = Data(base64Encoded: keyB64),
      let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: keyData) else {
    fputs("bad key\n", stderr); exit(1)
}
guard let fh = FileHandle(forReadingAtPath: path) else { fputs("no file\n", stderr); exit(1) }
var hasher = SHA256()
while true {
    let d = (try? fh.read(upToCount: 1024 * 1024)) ?? Data()
    if d.isEmpty { break }
    hasher.update(data: d)
}
let sha = hasher.finalize().map { String(format: "%02x", $0) }.joined()
let sig = try key.signature(for: Data(sha.utf8)).base64EncodedString()
let attrs = try? FileManager.default.attributesOfItem(atPath: path)
let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
print("sha256=\(sha)")
print("sig=\(sig)")
print("size=\(size)")
