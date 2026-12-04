import SwiftUI

/// 统一的耗时操作进度条
/// 规则：任何超过 0.3 秒的操作都必须显示它；图标固定用 🔍。
struct ScanProgressBar: View {
    var label: String
    var detail: String = ""
    /// nil = 不确定进度（来回扫光）；0...1 = 真实进度
    var progress: Double? = nil
    var onCancel: (() -> Void)? = nil
    var compact: Bool = false

    @State private var pulse = false

    var body: some View {
        HStack(spacing: 9) {
            Text("🔍")
                .font(.system(size: compact ? 12 : 14))
                .scaleEffect(pulse ? 1.10 : 0.94)
                .opacity(pulse ? 1.0 : 0.7)
                .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: pulse)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(label)
                        .font(.system(size: compact ? 10.5 : 11.5, weight: .medium))
                        .lineLimit(1)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: compact ? 10 : 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if let p = progress {
                        Text("\(Int((min(1, max(0, p)) * 100).rounded()))%")
                            .font(.system(size: 10.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                if let p = progress {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.accent.opacity(0.14))
                            Capsule()
                                .fill(LinearGradient(colors: [Theme.accent, Theme.accent.opacity(0.65)],
                                                     startPoint: .leading, endPoint: .trailing))
                                .frame(width: max(5, g.size.width * min(1, max(0, p))))
                        }
                    }
                    .frame(height: 5)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .controlSize(.small)
                        .tint(Theme.accent)
                }
            }

            if let onCancel {
                Button(action: onCancel) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(t("common.cancel"))
            }
        }
        .onAppear { pulse = true }
    }
}

/// 卡片形式的进度块（用于页面内的扫描区）
struct ScanProgressCard: View {
    var label: String
    var detail: String = ""
    var progress: Double? = nil
    var onCancel: (() -> Void)? = nil

    var body: some View {
        ScanProgressBar(label: label, detail: detail, progress: progress, onCancel: onCancel)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Theme.accentSoft)
            )
    }
}
