import AppKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - LSFP 内置查看器
//
// 独立窗口，不进主窗口的页面体系：双击 .lsfp、URL scheme、快照列表里点开都走这里。
// 快捷键：← → 同目录上一张/下一张，+ - 缩放，0 适应窗口，⌘S 存成 PNG。

/// 自己处理按键的窗口（NSWindowController 收不到 keyDown）
final class ViewerWindow: NSWindow {
    var onKey: ((NSEvent) -> Bool)?
    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class ViewerWindowController: NSWindowController {

    private static var shared: ViewerWindowController?
    private var paths: [String] = []
    private var index = 0

    static func open(path: String) {
        let dir = (path as NSString).deletingLastPathComponent
        var list = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
            .filter { $0.lowercased().hasSuffix(".lsfp") }
            .sorted()
            .map { dir + "/" + $0 }
        if !list.contains(path) { list.insert(path, at: 0) }
        let wc = shared ?? ViewerWindowController()
        shared = wc
        wc.paths = list
        wc.index = list.firstIndex(of: path) ?? 0
        wc.reload()
        wc.showWindow(nil)
        wc.window?.makeKeyAndOrderFront(nil)
        wc.window?.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
    }

    private let imageView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()

    private init() {
        let win = ViewerWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
                           styleMask: [.titled, .closable, .resizable, .miniaturizable],
                           backing: .buffered, defer: false)
        win.title = "LSFP"
        win.minSize = NSSize(width: 420, height: 320)
        win.isReleasedWhenClosed = false
        super.init(window: win)

        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = NSColor.black.withAlphaComponent(0.92)
        scroll.autohidesScrollers = true

        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.wantsLayer = true
        scroll.documentView = imageView

        label.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        label.textColor = .secondaryLabelColor
        label.alignment = .center

        let container = NSView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(scroll)
        container.addSubview(label)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: container.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: label.topAnchor, constant: -4),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -6),
            label.heightAnchor.constraint(equalToConstant: 16),
        ])
        win.contentView = container
        win.onKey = { [weak self] ev in self?.handleKey(ev) ?? false }
        win.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        if let w = window { w.makeKey() }
    }

    // MARK: 内容

    private var current: String? {
        paths.indices.contains(index) ? paths[index] : nil
    }

    func reload() {
        guard let path = current, let img = LSFP.loadImage(path) else {
            imageView.image = nil
            label.stringValue = t("viewer.unreadable")
            return
        }
        imageView.image = NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height))
        imageView.frame = NSRect(x: 0, y: 0, width: img.width, height: img.height)
        let attrs = (try? FileManager.default.attributesOfItem(atPath: path)) ?? [:]
        let bytes = (attrs[FileAttributeKey.size] as? NSNumber)?.int64Value ?? 0
        label.stringValue = "\(index + 1)/\(paths.count) · \(img.width)×\(img.height) · \(humanSize(bytes)) · \((path as NSString).lastPathComponent)"
        window?.title = "LSFP · \((path as NSString).lastPathComponent)"
        fitWindow(to: img)
    }

    private func fitWindow(to img: CGImage) {
        guard let win = window, let screen = win.screen ?? NSScreen.main else { return }
        let avail = screen.visibleFrame
        let scale = min(1, min(avail.width * 0.85 / CGFloat(img.width),
                               (avail.height - 80) * 0.85 / CGFloat(img.height)))
        let w = max(420, CGFloat(img.width) * scale + 40)
        let h = max(320, CGFloat(img.height) * scale + 80)
        win.setContentSize(NSSize(width: w, height: h))
        win.center()
    }

    // MARK: 交互

    private func handleKey(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 123: step(-1); return true                       // ←
        case 124: step(1); return true                        // →
        default: break
        }
        switch event.charactersIgnoringModifiers {
        case "0":
            if let im = imageView.image,
               let cg = im.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                fitWindow(to: cg)
            }
            return true
        case "+", "=": zoom(1.25); return true
        case "-": zoom(0.8); return true
        case "s" where event.modifierFlags.contains(.command): exportPNG(); return true
        default: return false
        }
    }

    private func step(_ d: Int) {
        guard !paths.isEmpty else { return }
        index = (index + d + paths.count) % paths.count
        reload()
    }

    private func zoom(_ f: CGFloat) {
        let s = imageView.frame.size
        imageView.frame = NSRect(x: 0, y: 0, width: s.width * f, height: s.height * f)
    }

    private func exportPNG() {
        guard let img = imageView.image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = ((current ?? "LSFP") as NSString).lastPathComponent.replacingOccurrences(of: ".lsfp", with: ".png")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
    }
}
