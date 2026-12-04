import AppKit
import Foundation

// 生成 DMG 卷图标：App 图标 + 右下角「下载」徽标（⏬）
// 用法：swift make_volume_icon.swift <input-1024.png> <output-1024.png>
let args = CommandLine.arguments
guard args.count >= 3, let src = NSImage(contentsOfFile: args[1]) else {
    print("usage: make_volume_icon.swift <in.png> <out.png>"); exit(1)
}
let out = args[2]
let S = 1024

// 用 sRGB 位图上下文，避免颜色被冲淡
guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: S, pixelsHigh: S,
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                 isPlanar: false, colorSpaceName: .calibratedRGB,
                                 bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
rep.size = NSSize(width: S, height: S)
guard let gc = NSGraphicsContext(bitmapImageRep: rep) else { exit(1) }
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = gc

let full = NSRect(x: 0, y: 0, width: S, height: S)
src.draw(in: full, from: .zero, operation: .sourceOver, fraction: 1)

let c = CGPoint(x: 762, y: 262)
let R: CGFloat = 214

// 白色描边（与图标分离）
NSColor.white.setFill()
NSBezierPath(ovalIn: NSRect(x: c.x - R, y: c.y - R, width: R * 2, height: R * 2)).fill()

// 绿色渐变圆
let inner = NSRect(x: c.x - R + 20, y: c.y - R + 20, width: (R - 20) * 2, height: (R - 20) * 2)
NSGraphicsContext.saveGraphicsState()
NSBezierPath(ovalIn: inner).addClip()
let grad = NSGradient(colors: [
    NSColor(srgbRed: 0.22, green: 0.78, blue: 0.57, alpha: 1),
    NSColor(srgbRed: 0.03, green: 0.52, blue: 0.40, alpha: 1),
])!
grad.draw(in: inner, angle: -90)
NSGraphicsContext.restoreGraphicsState()

// 下载箭头（白色）
NSColor.white.setFill()
// 竖杆（下沿压进三角形，避免出现断层）
NSBezierPath(roundedRect: NSRect(x: c.x - 23, y: c.y - 6, width: 46, height: 116),
             xRadius: 12, yRadius: 12).fill()
// 箭头头部
let arrow = NSBezierPath()
arrow.move(to: NSPoint(x: c.x, y: c.y - 88))
arrow.line(to: NSPoint(x: c.x - 76, y: c.y + 6))
arrow.line(to: NSPoint(x: c.x + 76, y: c.y + 6))
arrow.close()
arrow.fill()
// 托盘横线
NSBezierPath(roundedRect: NSRect(x: c.x - 84, y: c.y - 140, width: 168, height: 26),
             xRadius: 13, yRadius: 13).fill()

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
try! png.write(to: URL(fileURLWithPath: out))
print(out)
