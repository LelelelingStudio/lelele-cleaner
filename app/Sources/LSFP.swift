import Foundation
import CoreGraphics
import ImageIO
import Compression

// MARK: - LSFP：工作室自研的索引色 + RLE + gzip 图片格式
//
// 文件结构（全部小端）：
//   "LSFP"(4) | 版本 0x04 0x00(2) | 宽 u32 | 高 u32 | 调色板数 u16 | RGB×n
//   | 0x01 块头 + 长度 u32 + RLE(id u16, run u16)… | 0xFF 结束 + u32 0
// 整段用 gzip 包一层。
//
// 说明：Compression 框架的 COMPRESSION_ZLIB 是裸 deflate，正好就是 gzip 的载荷，
// 所以这里自己剥/加 gzip 头和尾（CRC32 + 原始长度）。

enum LSFPError: Error {
    case notLSFP
    case truncated
    case badPalette
    case encodeFailed
}

enum LSFP {
    static let magic: [UInt8] = [0x4C, 0x53, 0x46, 0x50]   // "LSFP"

    static func looksLikeLSFP(_ data: Data) -> Bool {
        guard data.count > 18 else { return false }
        let b = [UInt8](data.prefix(6))
        if b[0] == 0x1F && b[1] == 0x8B {          // 常见：gzip 包着
            if let raw = gunzip(data) { return raw.starts(with: magic) }
            return false
        }
        return Array(b.prefix(4)) == magic
    }

    // MARK: - gzip

    /// 去掉 gzip 头（按 FLG 位跳过可选字段），返回裸 deflate 载荷 + 尾部信息
    private static func splitGzip(_ data: Data) -> (payload: Data, crc: UInt32, size: UInt32)? {
        let bytes = [UInt8](data)
        guard bytes.count > 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 0x08 else { return nil }
        let flg = bytes[3]
        var i = 10
        if flg & 0x04 != 0 {                        // FEXTRA
            guard i + 2 <= bytes.count else { return nil }
            let xlen = Int(bytes[i]) | Int(bytes[i + 1]) << 8
            i += 2 + xlen
        }
        if flg & 0x08 != 0 {                        // FNAME
            while i < bytes.count && bytes[i] != 0 { i += 1 }
            i += 1
        }
        if flg & 0x10 != 0 {                        // FCOMMENT
            while i < bytes.count && bytes[i] != 0 { i += 1 }
            i += 1
        }
        if flg & 0x02 != 0 { i += 2 }               // FHCRC
        guard i + 8 <= bytes.count else { return nil }
        let end = bytes.count - 8
        let crc = UInt32(bytes[end]) | UInt32(bytes[end + 1]) << 8
            | UInt32(bytes[end + 2]) << 16 | UInt32(bytes[end + 3]) << 24
        let isize = UInt32(bytes[end + 4]) | UInt32(bytes[end + 5]) << 8
            | UInt32(bytes[end + 6]) << 16 | UInt32(bytes[end + 7]) << 24
        return (Data(bytes[i..<end]), crc, isize)
    }

    static func gunzip(_ data: Data) -> Data? {
        guard let (payload, _, isize) = splitGzip(data) else { return nil }
        // 原始大小写在 gzip 尾部；给一点余量，解不出来再翻倍
        var cap = max(Int(isize), payload.count * 4, 64 * 1024)
        for _ in 0..<6 {
            var out = Data(count: cap)
            let n = out.withUnsafeMutableBytes { dst -> Int in
                payload.withUnsafeBytes { src -> Int in
                    guard let d = dst.bindMemory(to: UInt8.self).baseAddress,
                          let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(d, cap, s, payload.count, nil, COMPRESSION_ZLIB)
                }
            }
            if n > 0 { return out.prefix(n) }
            cap *= 2
        }
        return nil
    }

    static func gzip(_ raw: Data) -> Data {
        var out = Data([0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03])
        let payload = raw.withUnsafeBytes { src -> Data in
            let cap = max(raw.count + raw.count / 2 + 1024, 4096)
            var dst = Data(count: cap)
            let n = dst.withUnsafeMutableBytes { d -> Int in
                guard let db = d.bindMemory(to: UInt8.self).baseAddress,
                      let sb = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(db, cap, sb, raw.count, nil, COMPRESSION_ZLIB)
            }
            return dst.prefix(max(0, n))
        }
        out.append(payload)
        var crc = crc32(raw)
        var size = UInt32(truncatingIfNeeded: raw.count)
        withUnsafeBytes(of: &crc) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &size) { out.append(contentsOf: $0) }
        return out
    }

    private static let crcTable: [UInt32] = {
        (0...255).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
            return c
        }
    }()

    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            for b in buf { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        }
        return c ^ 0xFFFF_FFFF
    }

    // MARK: - 解码

    /// 解成 CGImage（索引色展开成 32 位 BGRA）
    static func decode(_ fileData: Data) -> CGImage? {
        let raw: Data
        if fileData.count > 2, [UInt8](fileData.prefix(2)) == [0x1F, 0x8B] {
            guard let g = gunzip(fileData) else { return nil }
            raw = g
        } else {
            raw = fileData
        }
        let b = [UInt8](raw)
        guard b.count >= 18, Array(b[0..<4]) == magic else { return nil }
        var o = 6
        func u16() -> Int? { guard o + 2 <= b.count else { return nil }
            let v = Int(b[o]) | Int(b[o + 1]) << 8; o += 2; return v }
        func u32() -> Int? { guard o + 4 <= b.count else { return nil }
            let v = Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 | Int(b[o + 3]) << 24
            o += 4; return v }

        guard let w = u32(), let h = u32(), w > 0, h > 0, w < 40000, h < 40000 else { return nil }
        guard let cc = u16(), cc > 0, cc <= 256, o + cc * 3 <= b.count else { return nil }
        var pal = [(UInt8, UInt8, UInt8)]()
        pal.reserveCapacity(cc)
        for _ in 0..<cc {
            pal.append((b[o], b[o + 1], b[o + 2])); o += 3
        }

        let total = w * h
        var px = [UInt8](repeating: 0, count: total * 4)
        var p = 0
        while o < b.count {
            let type = b[o]; o += 1
            guard let len = u32() else { break }
            if type == 0xFF { break }
            if type == 0x01 {
                let end = min(o + len, b.count)
                while o + 4 <= end {
                    let id = Int(b[o]) | Int(b[o + 1]) << 8
                    let run = Int(b[o + 2]) | Int(b[o + 3]) << 8
                    o += 4
                    let c = id < pal.count ? pal[id] : (0, 0, 0)
                    var n = run
                    while n > 0 && p < total {
                        px[p * 4] = c.2; px[p * 4 + 1] = c.1; px[p * 4 + 2] = c.0; px[p * 4 + 3] = 255
                        p += 1; n -= 1
                    }
                }
                o = end
            } else {
                o += len
            }
        }

        guard let provider = CGDataProvider(data: Data(px) as CFData),
              let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: w * 4, space: cs,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue
                                                | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false,
                       intent: .defaultIntent)
    }

    // MARK: - 编码

    /// 从 CGImage 编 LSFP：先按 4×4×4 分桶量化到 ≤256 色，再按行 RLE
    static func encode(_ image: CGImage, maxColors: Int = 256) -> Data? {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        var pix = [UInt8](repeating: 0, count: w * h * 4)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: &pix, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        // 颜色直方图（半透明像素先合成到白底，和网页版一致）
        var hist = [UInt32: Int]()
        hist.reserveCapacity(w * h / 4)
        for i in stride(from: 0, to: pix.count, by: 4) {
            let a = Int(pix[i + 3])
            if a == 0 { continue }
            var r = Int(pix[i]), g = Int(pix[i + 1]), b = Int(pix[i + 2])
            if a < 255 {
                r = (r * a + 255 * (255 - a)) / 255
                g = (g * a + 255 * (255 - a)) / 255
                b = (b * a + 255 * (255 - a)) / 255
            }
            let key = UInt32(r << 16 | g << 8 | b)
            hist[key, default: 0] += 1
        }
        let sorted = hist.sorted { $0.value > $1.value }

        var palette: [(UInt8, UInt8, UInt8)] = []
        var map: [UInt32: UInt16] = [:]
        if sorted.count <= maxColors {
            for (k, _) in sorted {
                map[k] = UInt16(palette.count)
                palette.append((UInt8((k >> 16) & 0xFF), UInt8((k >> 8) & 0xFF), UInt8(k & 0xFF)))
            }
        } else {
            // 4 位分桶取前 256 个，桶内加权平均
            struct Bucket { var r = 0; var g = 0; var b = 0; var c = 0 }
            var buckets = [Int: Bucket]()
            for (k, n) in sorted {
                let r = Int((k >> 16) & 0xFF), g = Int((k >> 8) & 0xFF), b = Int(k & 0xFF)
                let key = ((r >> 4) << 8) | ((g >> 4) << 4) | (b >> 4)
                var bu = buckets[key] ?? Bucket()
                bu.r += r * n; bu.g += g * n; bu.b += b * n; bu.c += n
                buckets[key] = bu
            }
            let top = buckets.values.sorted { $0.c > $1.c }.prefix(maxColors)
            for bu in top {
                let c = max(1, bu.c)
                palette.append((UInt8(bu.r / c), UInt8(bu.g / c), UInt8(bu.b / c)))
            }
            for (k, _) in sorted {
                let r = Int((k >> 16) & 0xFF), g = Int((k >> 8) & 0xFF), b = Int(k & 0xFF)
                var best = 0, bestD = Int.max
                for (i, c) in palette.enumerated() {
                    let dr = r - Int(c.0), dg = g - Int(c.1), db = b - Int(c.2)
                    let d = dr * dr + dg * dg + db * db
                    if d < bestD { bestD = d; best = i }
                }
                map[k] = UInt16(best)
            }
        }
        guard !palette.isEmpty else { return nil }

        // 索引 + RLE
        var idx = [UInt16](repeating: 0, count: w * h)
        for p in 0..<(w * h) {
            let a = Int(pix[p * 4 + 3])
            if a == 0 { idx[p] = 0; continue }
            var r = Int(pix[p * 4]), g = Int(pix[p * 4 + 1]), b = Int(pix[p * 4 + 2])
            if a < 255 {
                r = (r * a + 255 * (255 - a)) / 255
                g = (g * a + 255 * (255 - a)) / 255
                b = (b * a + 255 * (255 - a)) / 255
            }
            idx[p] = map[UInt32(r << 16 | g << 8 | b)] ?? 0
        }
        var rle = [UInt8]()
        rle.reserveCapacity(w * h / 2)
        var i = 0
        while i < idx.count {
            let id = idx[i]
            var run = 1
            while i + run < idx.count && idx[i + run] == id && run < 65535 { run += 1 }
            rle.append(UInt8(id & 0xFF)); rle.append(UInt8(id >> 8))
            rle.append(UInt8(run & 0xFF)); rle.append(UInt8(run >> 8))
            i += run
        }

        var out = Data()
        out.append(contentsOf: magic)
        out.append(contentsOf: [0x04, 0x00])
        appendU32(&out, UInt32(w)); appendU32(&out, UInt32(h))
        let cc = UInt16(palette.count)
        out.append(UInt8(cc & 0xFF)); out.append(UInt8(cc >> 8))
        for c in palette { out.append(contentsOf: [c.0, c.1, c.2]) }
        out.append(0x01)
        appendU32(&out, UInt32(rle.count))
        out.append(contentsOf: rle)
        out.append(0xFF)
        appendU32(&out, 0)
        return gzip(out)
    }

    private static func appendU32(_ d: inout Data, _ v: UInt32) {
        d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF))
        d.append(UInt8((v >> 16) & 0xFF)); d.append(UInt8((v >> 24) & 0xFF))
    }

    // MARK: - 文件与缩略图

    static func decodeFile(_ path: String) -> CGImage? {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return decode(d)
    }

    /// 任何图片（含 LSFP）→ CGImage，给查看器和 QuickLook 用
    static func loadImage(_ path: String) -> CGImage? {
        if path.lowercased().hasSuffix(".lsfp") { return decodeFile(path) }
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    static func write(_ image: CGImage, to path: String) -> Bool {
        guard let data = encode(image) else { return false }
        do {
            try data.write(to: URL(fileURLWithPath: path))
            return true
        } catch { return false }
    }

    /// 截图归档：把一张图存成 .lsfp，放在 ~/Pictures/LeleleCleaner Screenshots/
    @discardableResult
    static func archiveScreenshot(_ image: CGImage, name: String? = nil) -> String? {
        let fm = FileManager.default
        let dir = NSHomeDirectory() + "/Pictures/LeleleCleaner Screenshots"
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let base = name ?? ("Screenshot " + f.string(from: Date()))
        let path = dir + "/" + base + ".lsfp"
        return write(image, to: path) ? path : nil
    }
}
