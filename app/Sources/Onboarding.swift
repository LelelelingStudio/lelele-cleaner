import SwiftUI

// MARK: - 新手引导

struct GuidePage {
    let icon: String
    let titleKey: String
    let bodyKey: String
}

enum GuideScript {
    /// 首次启动：只讲最关键的 4 件事，别一次塞太多
    static let basic: [GuidePage] = [
        GuidePage(icon: "sparkles", titleKey: "guide.t1", bodyKey: "guide.b1"),
        GuidePage(icon: "checklist", titleKey: "guide.t2", bodyKey: "guide.b2"),
        GuidePage(icon: "square.split.2x2", titleKey: "guide.t3", bodyKey: "guide.b3"),
        GuidePage(icon: "lock.shield", titleKey: "guide.t4", bodyKey: "guide.b4"),
    ]

    /// 第二天之后才出现：介绍进阶功能，只播一次
    static let advanced: [GuidePage] = [
        GuidePage(icon: "square.on.square", titleKey: "guide.a1.t", bodyKey: "guide.a1.d"),
        GuidePage(icon: "memorychip", titleKey: "guide.a2.t", bodyKey: "guide.a2.d"),
        GuidePage(icon: "terminal", titleKey: "guide.a3.t", bodyKey: "guide.a3.d"),
        GuidePage(icon: "cursorarrow.click.2", titleKey: "guide.a4.t", bodyKey: "guide.a4.d"),
    ]
}

struct OnboardingView: View {
    var pages: [GuidePage]
    var badgeKey: String = "guide.badge"
    var onFinish: () -> Void
    @State private var step = 0

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            LinearGradient(colors: [Theme.accent.opacity(0.18), Theme.accent.opacity(0.02), Color.clear],
                           startPoint: .topLeading, endPoint: .bottomTrailing)

            VStack(spacing: 0) {
                HStack {
                    Text(t(badgeKey))
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .background(Capsule().fill(Theme.accent.opacity(0.14)))
                        .foregroundStyle(Theme.accent)
                    Spacer()
                }
                .padding(.top, 22)

                Spacer()
                ZStack {
                    Circle()
                        .fill(Theme.accent.opacity(0.10))
                        .frame(width: 132, height: 132)
                    Image(systemName: pages[step].icon)
                        .font(.system(size: 46, weight: .light))
                        .foregroundStyle(Theme.accent)
                }
                .padding(.bottom, 26)

                Text(t(pages[step].titleKey))
                    .font(.system(size: 22, weight: .bold))
                    .multilineTextAlignment(.center)
                    .padding(.bottom, 10)

                Text(t(pages[step].bodyKey))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .frame(maxWidth: 440)

                HStack(spacing: 7) {
                    ForEach(pages.indices, id: \.self) { i in
                        Capsule()
                            .fill(i == step ? Theme.accent : Color.primary.opacity(0.15))
                            .frame(width: i == step ? 18 : 6, height: 6)
                            .animation(.easeOut(duration: 0.18), value: step)
                    }
                }
                .padding(.top, 26)

                Spacer()

                HStack(spacing: 10) {
                    Button(t("guide.skip")) { onFinish() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)

                    Spacer()

                    if step > 0 {
                        Button(t("guide.back")) { withAnimation(.easeOut(duration: 0.18)) { step -= 1 } }
                            .buttonStyle(.bordered)
                            .font(.system(size: 11.5))
                    }
                    Button {
                        if step == pages.count - 1 {
                            onFinish()
                        } else {
                            withAnimation(.easeOut(duration: 0.18)) { step += 1 }
                        }
                    } label: {
                        Text(step == pages.count - 1 ? t("guide.start") : t("guide.next"))
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 96)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .keyboardShortcut(.defaultAction)
                }
                .padding(.bottom, 26)
            }
            .padding(.horizontal, 48)
            .padding(.top, 30)
        }
        .ignoresSafeArea()
    }
}

// MARK: - 两周没碰过的功能提醒

struct ReturnReminderView: View {
    var features: [FeatureID]
    var onClose: () -> Void
    var onGo: (FeatureID) -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.28).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "hand.wave")
                        .font(.system(size: 18, weight: .light))
                        .foregroundStyle(Theme.accent)
                    Text(t("return.title")).font(.system(size: 15, weight: .semibold))
                    Spacer()
                }
                Text(t("return.body"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(spacing: 6) {
                    ForEach(features.prefix(3)) { f in
                        HStack(spacing: 8) {
                            Image(systemName: f.icon)
                                .font(.system(size: 12)).foregroundStyle(Theme.accent)
                                .frame(width: 18)
                            Text(t(f.titleKey)).font(.system(size: 12))
                            Spacer()
                            Button(t("return.go")) { onGo(f) }
                                .buttonStyle(.bordered).controlSize(.small)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
                    }
                }

                HStack {
                    Spacer()
                    Button(t("return.close")) { onClose() }
                        .buttonStyle(.borderedProminent).tint(Theme.accent)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(width: 420)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: .black.opacity(0.18), radius: 26, y: 10))
        }
        .transition(.opacity)
    }
}
