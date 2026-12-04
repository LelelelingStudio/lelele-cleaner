import SwiftUI
import AppKit

// MARK: - 悬浮球

/// 桌面上的小圆球：显示剩余空间，点一下打开主窗口，可以拖到任意位置。
final class FloatingBall {
    private(set) var panel: NSPanel?
    private var timer: Timer?

    static let shared = FloatingBall()

    var onQuick: (() -> Void)?

    func show(onOpen: @escaping () -> Void, onClean: @escaping () -> Void) {
        if panel != nil { return }
        let size: CGFloat = 78
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: size, height: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.isMovableByWindowBackground = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false

        let view = BallView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        view.onOpen = onOpen
        view.onClean = onClean
        view.onQuick = { [weak self] in self?.onQuick?() }
        p.contentView = view

        let saved = UserDefaults.standard.string(forKey: "lc.ballPos") ?? ""
        if let comma = saved.firstIndex(of: ","),
           let x = Double(saved[..<comma]),
           let y = Double(saved[saved.index(after: comma)...]) {
            // 换显示器 / 拔掉外接屏后，位置可能在屏幕外 —— 夹回可见区域免得「球不见了」
            var origin = NSPoint(x: x, y: y)
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: x + size / 2, y: y + size / 2)) }) ?? NSScreen.main {
                let f = screen.visibleFrame
                origin.x = min(max(f.minX, origin.x), f.maxX - size)
                origin.y = min(max(f.minY, origin.y), f.maxY - size)
            }
            p.setFrameOrigin(origin)
        } else if let screen = NSScreen.main {
            let f = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: f.maxX - size - 24, y: f.minY + 120))
        }
        p.orderFrontRegardless()
        panel = p
        view.refresh()

        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak view] _ in
            view?.refresh()
        }
    }

    deinit { timer?.invalidate() }
}

/// 单块视图：画圆环 + 文本，并自行处理拖动与单击
final class BallView: NSView {
    var onOpen: (() -> Void)?
    var onClean: (() -> Void)?
    var onQuick: (() -> Void)?
    private var pressedAt: NSPoint = .zero
    private var dragged = false
    private var free: Int64 = 0
    private var total: Int64 = 1
    private var hovering = false

    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    func refresh() {
        let attrs = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())
        free = (attrs?[.systemFreeSize] as? Int64) ?? 0
        total = (attrs?[.systemSize] as? Int64) ?? 1
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let inset: CGFloat = 4
        let rect = bounds.insetBy(dx: inset, dy: inset)
        NSColor.clear.setFill()
        bounds.fill()

        // 底
        let bg = NSBezierPath(ovalIn: rect)
        NSColor.windowBackgroundColor.withAlphaComponent(hovering ? 0.98 : 0.92).setFill()
        bg.fill()

        // 已用比例圆环
        let used = total > 0 ? min(1.0, max(0.0, 1 - Double(free) / Double(total))) : 0
        let ring = NSBezierPath()
        ring.appendArc(withCenter: NSPoint(x: rect.midX, y: rect.midY),
                       radius: rect.width / 2 - 4,
                       startAngle: 90, endAngle: 90 - 360 * CGFloat(used), clockwise: true)
        ring.lineWidth = 7
        ring.lineCapStyle = .round
        Theme.nsAccent.setStroke()
        ring.stroke()

        // 文本
        let pct = String(format: "%d%%", Int((used * 100).rounded()))
        let pStyle = NSMutableParagraphStyle()
        pStyle.alignment = .center
        let big: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: pStyle
        ]
        let small: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 8.5, weight: .medium),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: pStyle
        ]
        let w = rect.width
        NSAttributedString(string: pct, attributes: big)
            .draw(in: NSRect(x: rect.minX, y: rect.midY - 4, width: w, height: 20))
        NSAttributedString(string: L.s("ball.freeW"), attributes: small)
            .draw(in: NSRect(x: rect.minX, y: rect.midY - 18, width: w, height: 14))
        var freeText = humanSize(free)
        if freeText.count > 7 { freeText = freeText.replacingOccurrences(of: " ", with: "") }
        NSAttributedString(string: freeText, attributes: [
            .font: NSFont.systemFont(ofSize: 8.5, weight: .medium),
            .foregroundColor: Theme.nsAccent,
            .paragraphStyle: pStyle
        ]).draw(in: NSRect(x: rect.minX + 4, y: rect.midY + 12, width: w - 8, height: 13))
    }

    override func mouseDown(with event: NSEvent) {
        pressedAt = event.locationInWindow
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        if !dragged {
            dragged = true
            window?.performDrag(with: event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if !dragged {
            if event.modifierFlags.contains(.option) {
                onClean?()
            } else if event.clickCount >= 2 {
                onOpen?()
            } else {
                onQuick?()
            }
        } else if let f = window?.frame {
            UserDefaults.standard.set("\(Int(f.origin.x)),\(Int(f.origin.y))", forKey: "lc.ballPos")
        }
    }

    override func rightMouseUp(with event: NSEvent) {
        let menu = NSMenu()
        let open = NSMenuItem(title: L.s("ball.open"), action: #selector(actOpen), keyEquivalent: "")
        let clean = NSMenuItem(title: L.s("ball.clean"), action: #selector(actClean), keyEquivalent: "")
        let hide = NSMenuItem(title: L.s("ball.hide"), action: #selector(actHide), keyEquivalent: "")
        for it in [open, clean, hide] { it.target = self }
        menu.addItem(open)
        menu.addItem(clean)
        menu.addItem(.separator())
        menu.addItem(hide)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func actOpen() { onOpen?() }
    @objc private func actClean() { onClean?() }
    @objc private func actHide() {
        UserDefaults.standard.set(false, forKey: "lc.ball")
        NotificationCenter.default.post(name: Notification.Name("lc.ballToggle"), object: nil)
    }
}
