import AppKit
import Foundation

// 生成 DMG 窗口背景图：中英双语排版（英文更大一些），包含 Gatekeeper 说明
let W: CGFloat = 680, H: CGFloat = 440

let img = NSImage(size: NSSize(width: W, height: H))
img.lockFocus()
guard let ctx = NSGraphicsContext.current?.cgContext else { exit(1) }

// 背景渐变
let space = CGColorSpaceCreateDeviceRGB()
let colors = [
    NSColor(srgbRed: 0.965, green: 0.988, blue: 0.985, alpha: 1).cgColor,
    NSColor(srgbRed: 0.898, green: 0.958, blue: 0.943, alpha: 1).cgColor,
]
let grad = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: H), end: CGPoint(x: W, y: 0), options: [])

// 柔和圆
NSColor(srgbRed: 0.20, green: 0.55, blue: 0.47, alpha: 0.08).setFill()
NSBezierPath(ovalIn: NSRect(x: -60, y: H - 150, width: 260, height: 260)).fill()
NSColor(srgbRed: 0.20, green: 0.55, blue: 0.47, alpha: 0.06).setFill()
NSBezierPath(ovalIn: NSRect(x: W - 170, y: -70, width: 240, height: 240)).fill()

func draw(_ text: String, _ rect: NSRect, size: CGFloat, weight: NSFont.Weight,
          color: NSColor, align: NSTextAlignment = .center, spacing: CGFloat = 2) {
    let style = NSMutableParagraphStyle()
    style.alignment = align
    style.lineSpacing = spacing
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: color,
        .paragraphStyle: style,
    ]
    (text as NSString).draw(in: rect, withAttributes: attrs)
}

let accent = NSColor(srgbRed: 0.10, green: 0.40, blue: 0.33, alpha: 1)
let body = NSColor(srgbRed: 0.22, green: 0.28, blue: 0.26, alpha: 1)

// ---- 顶部：品牌 + 标题（中英双语，英文更大更明显）----
draw("了了了岭工作室 · Leleleling Studio", NSRect(x: 0, y: H - 30, width: W, height: 16),
     size: 10.5, weight: .medium, color: body.withAlphaComponent(0.5))

draw("Lelele Cleaner", NSRect(x: 0, y: H - 74, width: W, height: 34),
     size: 26, weight: .bold, color: accent)
draw("了了了清理工具 · 了了了岭工作室", NSRect(x: 0, y: H - 108, width: W, height: 24),
     size: 14, weight: .medium, color: accent.withAlphaComponent(0.66))

// 图标区在窗口中部（y ≈ 154…286 图像坐标），这里文字都避开它

// ---- 图标下方：说明卡片 ----
let card = NSRect(x: 40, y: 22, width: W - 80, height: 130)
let cardPath = NSBezierPath(roundedRect: card, xRadius: 16, yRadius: 16)
NSColor.white.withAlphaComponent(0.62).setFill()
cardPath.fill()
NSColor(srgbRed: 0.20, green: 0.55, blue: 0.47, alpha: 0.16).setStroke()
cardPath.lineWidth = 1
cardPath.stroke()

let warn = NSColor(srgbRed: 0.58, green: 0.29, blue: 0.08, alpha: 1)
let cx: CGFloat = 56, cw = W - 112

// ① 安装
draw("① 把左边的 App 拖进右边的「应用程序」", NSRect(x: cx, y: 118, width: cw, height: 19),
     size: 13, weight: .semibold, color: body, align: .left)
draw("① Drag the app into the Applications folder", NSRect(x: cx, y: 99, width: cw, height: 18),
     size: 12, weight: .medium, color: body.withAlphaComponent(0.66), align: .left)

// 分隔线
NSColor(srgbRed: 0.20, green: 0.55, blue: 0.47, alpha: 0.14).setFill()
NSRect(x: cx, y: 90, width: cw, height: 1).fill()

// ② Gatekeeper
draw("② 提示「应用已损坏 / 不完整」？点「取消」，再去 系统设置 › 隐私与安全性 › 仍要打开",
     NSRect(x: cx, y: 70, width: cw, height: 18),
     size: 11.5, weight: .semibold, color: warn, align: .left)
draw("② “App is damaged”? Hit Cancel, then System Settings › Privacy & Security › Open Anyway",
     NSRect(x: cx, y: 52, width: cw, height: 17),
     size: 11, weight: .medium, color: warn.withAlphaComponent(0.85), align: .left)

// 底部：系统要求 + 终端命令
draw("macOS 14+ · Apple Silicon / Intel · xattr -dr com.apple.quarantine \"/Applications/LeleleCleaner.app\"",
     NSRect(x: cx, y: 32, width: cw, height: 16),
     size: 8.8, weight: .regular, color: body.withAlphaComponent(0.42), align: .left)

img.unlockFocus()

guard let tiff = img.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else { exit(1) }

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "dmg_bg.png"
try! png.write(to: URL(fileURLWithPath: out))
// 标记为 144dpi（2x），Finder 才会按 680x440 点铺满窗口
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/sips")
p.arguments = ["-s", "dpiWidth", "144", "-s", "dpiHeight", "144", out]
try? p.run()
p.waitUntilExit()
print(out)
