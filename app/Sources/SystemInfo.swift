import SwiftUI
import AppKit

/// 设备与系统信息（全部本地读取）
struct SystemInfo: Equatable {
    var modelID = "-"
    var modelName = "-"
    var chip = "-"
    var cores = "-"
    var memoryGB = "-"
    var osName = "-"
    var osBuild = "-"
    var serial = "-"
    var bootDisk = "-"
    var diskFormat = "-"
    var diskMedia = "-"
    var diskTotal: Int64 = 0
    var diskFree: Int64 = 0
    var uptime = "-"
    var battery = "-"
    var thermal = "-"
    var hostName = "-"
    var arch = "-"
}

enum SysInfoLoader {
    private static func run(_ path: String, _ args: [String]) -> String {
        Shell.run(path, args).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 常见机型 ID → 友好名称
    private static let modelNames: [String: String] = [
        "MacBookAir10,1": "MacBook Air (M1, 2020)",
        "MacBookPro17,1": "MacBook Pro 13″ (M1, 2020)",
        "MacBookPro18,1": "MacBook Pro 16″ (M1 Pro/Max, 2021)",
        "MacBookPro18,2": "MacBook Pro 16″ (M1 Pro/Max, 2021)",
        "MacBookPro18,3": "MacBook Pro 14″ (M1 Pro/Max, 2021)",
        "MacBookPro18,4": "MacBook Pro 14″ (M1 Pro/Max, 2021)",
        "Mac14,2": "MacBook Air (M2, 2022)",
        "Mac14,15": "MacBook Air 15″ (M2, 2023)",
        "Mac15,12": "MacBook Air 13″ (M3, 2024)",
        "Mac15,13": "MacBook Air 15″ (M3, 2024)",
        "MacBookAir10,1 ": "MacBook Air",
    ]

    static func load() -> SystemInfo {
        var info = SystemInfo()

        info.modelID = run("/usr/sbin/sysctl", ["-n", "hw.model"])
        info.modelName = modelNames[info.modelID] ?? info.modelID

        let brand = run("/usr/sbin/sysctl", ["-n", "machdep.cpu.brand_string"])
        info.chip = brand.isEmpty ? run("/usr/sbin/sysctl", ["-n", "hw.chip"]) : brand

        let pCores = run("/usr/sbin/sysctl", ["-n", "hw.perflevel0.physicalcpu"])
        let eCores = run("/usr/sbin/sysctl", ["-n", "hw.perflevel1.physicalcpu"])
        let totalCores = run("/usr/sbin/sysctl", ["-n", "hw.ncpu"])
        if !pCores.isEmpty, !eCores.isEmpty {
            info.cores = "\(pCores)P + \(eCores)E (\(totalCores))"
        } else {
            info.cores = totalCores.isEmpty ? "-" : totalCores
        }

        if let mem = Int64(run("/usr/sbin/sysctl", ["-n", "hw.memsize"])), mem > 0 {
            info.memoryGB = String(format: "%.0f GB", Double(mem) / 1_073_741_824)
        }

        let v = ProcessInfo.processInfo.operatingSystemVersion
        info.osName = "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
        let build = run("/usr/bin/sw_vers", ["-buildVersion"])
        info.osBuild = build.isEmpty ? "-" : build

        let serial = run("/usr/sbin/ioreg", ["-rd1", "-c", "IOPlatformExpertDevice"])
        if let line = serial.split(separator: "\n").first(where: { $0.contains("IOPlatformSerialNumber") }),
           let last = line.components(separatedBy: "\"").dropLast().last {
            info.serial = last.count > 4 ? "••••" + last.suffix(4) : last
        }

        info.hostName = ProcessInfo.processInfo.hostName.replacingOccurrences(of: ".local", with: "")
        info.arch = run("/usr/bin/uname", ["-m"])

        // 磁盘
        let vol = Scanner.volume()
        info.diskTotal = vol.total
        info.diskFree = vol.free
        let root = URL(fileURLWithPath: "/")
        if let vals = try? root.resourceValues(forKeys: [.volumeLocalizedNameKey, .volumeIsInternalKey]) {
            info.bootDisk = vals.volumeLocalizedName ?? "Macintosh HD"
        } else {
            info.bootDisk = "Macintosh HD"
        }
        let volInfo = run("/usr/sbin/diskutil", ["info", "/"])
        for line in volInfo.split(separator: "\n") where line.contains("File System Personality:") {
            info.diskFormat = line.components(separatedBy: ":").dropFirst()
                .joined(separator: ":").trimmingCharacters(in: .whitespaces)
        }
        // 物理磁盘型号走 disk0（卷信息里没有这一项）
        let phys = run("/usr/sbin/diskutil", ["info", "disk0"])
        var proto = ""
        for line in phys.split(separator: "\n") {
            let s = String(line)
            if s.contains("Device / Media Name:") {
                info.diskMedia = s.components(separatedBy: ":").dropFirst()
                    .joined(separator: ":").trimmingCharacters(in: .whitespaces)
            } else if s.contains("Protocol:") {
                proto = s.components(separatedBy: ":").dropFirst()
                    .joined(separator: ":").trimmingCharacters(in: .whitespaces)
            } else if s.contains("Solid State:") && s.contains("Yes") {
                if !proto.isEmpty { proto += " · SSD" }
            }
        }
        if !proto.isEmpty { info.diskMedia += " · " + proto }

        // 运行时长
        let up = Int(ProcessInfo.processInfo.systemUptime)
        let d = up / 86400, h = (up % 86400) / 3600, m = (up % 3600) / 60
        info.uptime = d > 0 ? "\(d)d \(h)h \(m)m" : "\(h)h \(m)m"

        // 电池
        let batt = run("/usr/bin/pmset", ["-g", "batt"])
        if let r = batt.range(of: #"\d+%"#, options: .regularExpression) {
            var text = String(batt[r])
            if batt.contains("; charging") || batt.contains("; AC attached") { text += " ⚡︎" }
            else if batt.contains("discharging") { text += " ↓" }
            info.battery = text
        } else {
            info.battery = "-"
        }

        switch ProcessInfo.processInfo.thermalState {
        case .nominal: info.thermal = t("sys.thermal.nominal")
        case .fair: info.thermal = t("sys.thermal.fair")
        case .serious: info.thermal = t("sys.thermal.serious")
        case .critical: info.thermal = t("sys.thermal.critical")
        @unknown default: info.thermal = "-"
        }

        return info
    }
}

/// 系统设置快捷入口
struct SettingsLink: Identifiable {
    var id: String { url }
    var title: String
    var icon: String
    var url: String
}

enum SettingsLinks {
    static var all: [SettingsLink] {
        [
            SettingsLink(title: t("link.updates"), icon: "arrow.triangle.2.circlepath", url: "updates"),
            SettingsLink(title: t("link.storage"), icon: "internaldrive", url: "storage"),
            SettingsLink(title: t("link.battery"), icon: "battery.75", url: "battery"),
            SettingsLink(title: t("link.privacy"), icon: "lock.shield", url: "privacy"),
            SettingsLink(title: t("link.login"), icon: "person.badge.clock", url: "login"),
            SettingsLink(title: t("link.network"), icon: "wifi", url: "network"),
            SettingsLink(title: t("link.displays"), icon: "display", url: "displays"),
            SettingsLink(title: t("link.sound"), icon: "speaker.wave.2", url: "sound"),
            SettingsLink(title: t("link.keyboard"), icon: "keyboard", url: "keyboard"),
            SettingsLink(title: t("link.appearance"), icon: "paintpalette", url: "appearance"),
            SettingsLink(title: t("link.notifications"), icon: "bell", url: "notifications"),
            SettingsLink(title: t("link.accessibility"), icon: "figure.arms.open", url: "accessibility"),
            SettingsLink(title: t("link.wallpaper"), icon: "photo", url: "wallpaper"),
            SettingsLink(title: t("link.sharing"), icon: "arrowshape.turn.up.right", url: "sharing"),
            SettingsLink(title: t("link.screentime"), icon: "hourglass", url: "screentime"),
            SettingsLink(title: t("link.users"), icon: "person.2", url: "users"),
        ]
    }

    /// url 字段这里存的是「面板键」，由 SettingsResolver 在本机真实安装的面板里解析出 id。
    /// 写死 id 会在系统升级后静默失效 —— 表现就是「每次都跳到通用页」。
    static func open(_ link: SettingsLink) {
        if SettingsResolver.open(link.url) { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }
}

// MARK: - 系统设置页

struct SystemView: View {
    @ObservedObject var updater: Updater
    @State private var info = SystemInfo()
    @State private var loading = true

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(
                title: t("sys.title"),
                subtitle: t("sys.subtitle"),
                trailing: AnyView(
                    HStack(spacing: 8) {
                        if loading { ProgressView().controlSize(.small) }
                        Button(t("sys.refresh")) { reload() }
                            .buttonStyle(.bordered)
                            .font(.system(size: 11))
                    }
                )
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    deviceCard
                    updateCard
                    linksCard
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 36)
            }
        }
        .onAppear(perform: reload)
    }

    private func reload() {
        loading = true
        Task.detached(priority: .userInitiated) {
            let i = SysInfoLoader.load()
            await MainActor.run {
                info = i
                loading = false
            }
        }
    }

    // MARK: 设备详情

    private var deviceCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(t("sys.device"), systemImage: "laptopcomputer")
                .font(.system(size: 12.5, weight: .semibold))

            LazyVGrid(columns: [GridItem(.flexible(), alignment: .topLeading),
                                GridItem(.flexible(), alignment: .topLeading)], spacing: 10) {
                row(t("sys.model"), info.modelName, sub: info.modelID)
                row(t("sys.chip"), info.chip, sub: info.arch)
                row(t("sys.cores"), info.cores, sub: nil)
                row(t("sys.memory"), info.memoryGB, sub: nil)
                row(t("sys.macos"), info.osName, sub: info.osBuild)
                row(t("sys.serial"), info.serial, sub: nil)
                row(t("sys.bootDisk"), info.bootDisk, sub: info.diskFormat)
                row(t("sys.diskMedia"), info.diskMedia.isEmpty ? "-" : info.diskMedia, sub: nil)
                row(t("sys.uptime"), info.uptime, sub: nil)
                row(t("sys.battery"), info.battery, sub: info.thermal)
                row(t("sys.hostname"), info.hostName, sub: nil)
                row(t("sys.diskFree"), humanSize(info.diskFree), sub: "\(t("sys.diskTotal")) \(humanSize(info.diskTotal))")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBG)
    }

    private func row(_ title: String, _ value: String, sub: String?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 9.5)).foregroundStyle(.tertiary)
            Text(value)
                .font(.system(size: 12, weight: .medium))
                .textSelection(.enabled)
                .lineLimit(1)
            if let sub, !sub.isEmpty {
                Text(sub).font(.system(size: 9.5)).foregroundStyle(.tertiary).lineLimit(1)
            }
        }
    }

    // MARK: 更新

    private var updateCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(t("sys.updates"), systemImage: "arrow.down.circle")
                .font(.system(size: 12.5, weight: .semibold))
            Text(t("sys.updateHint"))
                .font(.system(size: 10.5)).foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button {
                    SettingsLinks.open(SettingsLinks.all[0])
                } label: {
                    Label(t("sys.checkMac"), systemImage: "apple.logo")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    updater.showSheet = true
                    updater.check()
                } label: {
                    Label(t("sys.checkApp"), systemImage: "sparkles")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    NSWorkspace.shared.open(URL(string: "https://cleaner.leleleling.site/")!)
                } label: {
                    Label(t("sys.releasePage"), systemImage: "safari")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()
                Text("v\(updater.currentVersion)").font(.system(size: 10)).foregroundStyle(.tertiary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBG)
    }

    // MARK: 快捷入口

    private var linksCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(t("sys.links"), systemImage: "slider.horizontal.3")
                .font(.system(size: 12.5, weight: .semibold))
            Text(t("sys.linksHint")).font(.system(size: 10.5)).foregroundStyle(.secondary)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                ForEach(SettingsLinks.all) { link in
                    Button {
                        SettingsLinks.open(link)
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: link.icon)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(Theme.accent)
                            Text(link.title)
                                .font(.system(size: 10))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.primary.opacity(0.04))
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(link.title)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBG)
    }

    private var cardBG: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Theme.cardBG)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06))
            )
    }
}
