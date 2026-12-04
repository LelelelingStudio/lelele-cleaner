import Foundation
import AppKit
import QuickLookUI
import CoreGraphics

// MARK: - 访达空格预览 LSFP
//
// 自适应口径跟 lsfp.leleleling.site 的看图逻辑一致：
// 图片整张按比例塞进可视区域，不裁切、不撑出屏幕；小图不强行放大。

final class PreviewProvider: QLPreviewProvider, QLPreviewingController {

    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let url = request.fileURL
        guard let image = LSFP.loadImage(url.path) else {
            throw NSError(domain: "com.leleleling.cleaner.quicklook", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "无法解码这张 LSFP"])
        }

        let iw = CGFloat(image.width), ih = CGFloat(image.height)
        // 可用区域：主屏可见区域留边，读不到屏幕就退回 1100×760
        let visible = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1280, height: 800)
        let maxW = max(320, visible.width * 0.78)
        let maxH = max(240, visible.height * 0.80)
        let scale = min(maxW / iw, maxH / ih, 1)          // 只缩不放
        let tw = max(1, (iw * scale).rounded())
        let th = max(1, (ih * scale).rounded())

        let reply = QLPreviewReply(contextSize: CGSize(width: tw, height: th), isBitmap: true) { ctx, _ in
            ctx.interpolationQuality = .high
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: tw, height: th))
            // 窗口被拉成别的比例时也居中、保持比例
            let k = min(tw / iw, th / ih)
            let fw = iw * k, fh = ih * k
            let fit = CGRect(x: (tw - fw) / 2, y: (th - fh) / 2, width: fw, height: fh)
            ctx.draw(image, in: fit)
        }
        reply.title = url.lastPathComponent
        return reply
    }
}
