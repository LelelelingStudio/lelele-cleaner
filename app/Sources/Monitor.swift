import SwiftUI
import AppKit
import Darwin

// MARK: - 系统采样（内存 / CPU / 网络）

struct MemBreakdown {
    var total: Int64 = 0
    var wired: Int64 = 0
    var active: Int64 = 0
    var inactive: Int64 = 0
    var compressed: Int64 = 0
    var free: Int64 = 0
    var swapUsed: Int64 = 0
    var swapTotal: Int64 = 0

    var used: Int64 { wired + active + compressed }
    var ratio: Double { total > 0 ? Double(used) / Double(total) : 0 }
}

enum SysSample {
    static func memory() -> MemBreakdown {
        var m = MemBreakdown()
        m.total = Int64(ProcessInfo.processInfo.physicalMemory)

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        let page = Int64(vm_kernel_page_size)
        if kr == KERN_SUCCESS {
            // 1.6.5：原来看的是 active_count，但 macOS 的 active 里混了大量「文件缓存」，
            // 那些页随时可以丢掉，算成「已用」会让占用率常年 95%+，跟活动监视器差得离谱。
            // 改成活动监视器的口径：
            //   App 内存 = 匿名页(internal) − 可清除页(purgeable)
            //   文件缓存 = 外部页(external) + 可清除页
            //   可用     = 完全空闲 + 预测性(speculative) 缓存
            let wired = Int64(stats.wire_count) * page
            let compressed = Int64(stats.compressor_page_count) * page
            let internalPages = Int64(stats.internal_page_count) * page
            let purgeable = Int64(stats.purgeable_count) * page
            let externalPages = Int64(stats.external_page_count) * page
            let speculative = Int64(stats.speculative_count) * page
            let freePure = Int64(stats.free_count) * page

            m.wired = wired
            m.compressed = compressed
            m.active = max(0, internalPages - purgeable)      // App 内存
            m.inactive = externalPages + purgeable             // 文件缓存（图上标「缓存」）
            m.free = freePure + speculative
        }

        // swap
        var xsw = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &xsw, &size, nil, 0) == 0 {
            m.swapUsed = Int64(xsw.xsu_used)
            m.swapTotal = Int64(xsw.xsu_total)
        }
        return m
    }

    /// 返回 0...1，调用者自己算两次差值
    static func cpuTicks() -> (user: Double, system: Double, idle: Double, nice: Double) {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return (0, 0, 0, 0) }
        return (Double(info.cpu_ticks.0), Double(info.cpu_ticks.1),
                Double(info.cpu_ticks.2), Double(info.cpu_ticks.3))
    }

    static func netBytes() -> (down: Int64, up: Int64) {
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let first = addrs else { return (0, 0) }
        defer { freeifaddrs(addrs) }
        var down: Int64 = 0, up: Int64 = 0
        var p = first
        while true {
            if let addr = p.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
               let data = p.pointee.ifa_data {
                let d = data.assumingMemoryBound(to: if_data.self).pointee
                down += Int64(d.ifi_ibytes)
                up += Int64(d.ifi_obytes)
            }
            guard let next = p.pointee.ifa_next else { break }
            p = next
        }
        return (down, up)
    }
}

// MARK: - 活动监视器

struct MonitorPane: View {
    @ObservedObject var model: AppModel
    @State private var mem = MemBreakdown()
    @State private var cpuHistory: [Double] = Array(repeating: 0, count: 60)
    @State private var cpu: Double = 0
    @State private var netHistory: [(down: Double, up: Double)] = Array(repeating: (0, 0), count: 60)
    @State private var netNow: (down: Double, up: Double) = (0, 0)
    @State private var timer: Timer? = nil
    @State private var lastTicks: (user: Double, system: Double, idle: Double, nice: Double)? = nil
    @State private var lastNet: (down: Int64, up: Int64)? = nil
    @State private var selected: Int? = nil
    @State private var procTick = 0
    @State private var procQuery = ""
    @State private var purgeMsg = ""
    @State private var purging = false

    private var maxRSS: Int64 { max(1, model.procs.first?.rss ?? 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                memoryCard
                cpuCard
                netCard
            }
            .padding(.horizontal, 22)

            HStack {
                Text(t("mon.procs")).font(.system(size: 11, weight: .semibold))
                Spacer()
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").font(.system(size: 9)).foregroundStyle(.tertiary)
                    TextField(L.lang == "zh" ? "搜索进程" : "Search", text: $procQuery)
                        .textFieldStyle(.plain).font(.system(size: 10.5)).frame(width: 100)
                }
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(Color.primary.opacity(0.05)))
                Text(String(format: t("mon.ownShare"), humanSize(model.ownMem)))
                    .font(.system(size: 10)).foregroundStyle(.tertiary)
                Button {
                    model.refreshProcesses()
                } label: {
                    Label(t("proc.refresh"), systemImage: "arrow.clockwise").font(.system(size: 10.5))
                }
                .buttonStyle(.bordered).controlSize(.small)
            }
            .padding(.horizontal, 28)

            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(filteredProcs) { p in
                        HStack(spacing: 10) {
                            Text(p.name).font(.system(size: 11)).lineLimit(1).frame(width: 180, alignment: .leading)
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.primary.opacity(0.05))
                                    Capsule()
                                        .fill(p.name.contains("LeleleCleaner") ? Theme.accent : Theme.accent.opacity(0.45))
                                        .frame(width: max(3, geo.size.width * CGFloat(Double(p.rss) / Double(maxRSS))))
                                }
                            }
                            .frame(height: 7)
                            Text(humanSize(p.rss))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary).frame(width: 72, alignment: .trailing)
                            Text("\(p.pid)").font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(.tertiary).frame(width: 52, alignment: .trailing)
                            Button {
                                kill(p)
                            } label: {
                                Image(systemName: "xmark.circle").font(.system(size: 10))
                            }
                            .buttonStyle(.plain).foregroundStyle(.tertiary)
                            .help(t("mon.quit"))
                        }
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.025)))
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
        }
        .onAppear { start() }
        .onDisappear { timer?.invalidate() }
    }

    // MARK: 卡片

    private var memoryCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Text(t("mon.memory")).font(.system(size: 11, weight: .semibold))
                HStack(alignment: .center, spacing: 12) {
                    ZStack {
                        Circle().stroke(Color.primary.opacity(0.07), lineWidth: 9)
                        Circle()
                            .trim(from: 0, to: min(1, mem.ratio))
                            .stroke(Theme.accent, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        VStack(spacing: 1) {
                            Text(String(format: "%.0f%%", mem.ratio * 100))
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                            Text(humanSize(mem.used)).font(.system(size: 8.5)).foregroundStyle(.tertiary)
                        }
                    }
                    .frame(width: 74, height: 74)

                    VStack(alignment: .leading, spacing: 3) {
                        legend(t("mon.wired"), mem.wired, Theme.risky)
                        legend(t("mon.active"), mem.active, Theme.accent)
                        legend(t("mon.inactive"), mem.inactive, Theme.safe)
                        legend(t("mon.compressed"), mem.compressed, Theme.care)
                        legend(t("mon.free"), mem.free, Color.primary.opacity(0.25))
                        if mem.swapTotal > 0 {
                            Text(String(format: "Swap %@ / %@", humanSize(mem.swapUsed), humanSize(mem.swapTotal)))
                                .font(.system(size: 8.5)).foregroundStyle(.tertiary).padding(.top, 2)
                        }
                        HStack(spacing: 6) {
                            Circle().fill(pressureColor).frame(width: 5, height: 5)
                            Text(pressureText).font(.system(size: 8.5)).foregroundStyle(.secondary)
                        }
                        .padding(.top, 2)
                    }
                    Spacer()
                }
                HStack(spacing: 8) {
                    Button(purging ? (L.lang == "zh" ? "释放中…" : "Releasing…")
                                   : (L.lang == "zh" ? "释放内存" : "Free memory")) { purge() }
                        .buttonStyle(.bordered).controlSize(.small)
                        .disabled(purging)
                    if !purgeMsg.isEmpty {
                        Text(purgeMsg).font(.system(size: 8.5)).foregroundStyle(.tertiary).lineLimit(1)
                    }
                    Spacer()
                }
            }
            .frame(minWidth: 250)
        }
    }

    private var filteredProcs: [ProcInfo] {
        let q = procQuery.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return model.procs }
        return model.procs.filter { $0.name.lowercased().contains(q) }
    }

    /// 内存压力：按可用比例 + swap 占用估算，跟活动监视器的三档口径接近
    private var pressureLevel: Int {
        guard mem.total > 0 else { return 0 }
        let freeRatio = Double(mem.free + mem.inactive) / Double(mem.total)
        let swapRatio = mem.swapTotal > 0 ? Double(mem.swapUsed) / Double(mem.swapTotal) : 0
        if freeRatio < 0.08 || swapRatio > 0.8 { return 2 }
        if freeRatio < 0.18 || swapRatio > 0.4 { return 1 }
        return 0
    }

    private var pressureText: String {
        switch pressureLevel {
        case 2: return L.lang == "zh" ? "内存紧张，建议关掉几个大 App" : "Memory tight — close a few heavy apps"
        case 1: return L.lang == "zh" ? "内存偏高，但系统还撑得住" : "Memory elevated but still healthy"
        default: return L.lang == "zh" ? "内存正常" : "Memory normal"
        }
    }

    private var pressureColor: Color {
        switch pressureLevel {
        case 2: return Theme.risky
        case 1: return Theme.care
        default: return Theme.accent
        }
    }

    /// purge 会回收 inactive 页；需要管理员权限，走系统授权框
    private func purge() {
        guard !purging else { return }
        purging = true
        purgeMsg = ""
        let before = mem.used
        let script = "do shell script \"/usr/sbin/purge\" with administrator privileges"
        Task.detached(priority: .userInitiated) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", script]
            p.standardError = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            var ok = false
            do { try p.run(); p.waitUntilExit(); ok = p.terminationStatus == 0 } catch { ok = false }
            let after = SysSample.memory().used
            await MainActor.run {
                self.purging = false
                if ok {
                    let gained = max(0, before - after)
                    self.purgeMsg = L.lang == "zh"
                        ? String(format: "已释放 %@ 左右", humanSize(gained))
                        : String(format: "Freed about %@", humanSize(gained))
                } else {
                    self.purgeMsg = L.lang == "zh" ? "没有执行（授权被取消）" : "Not run (authorisation cancelled)"
                }
                self.tick()
            }
        }
    }

    private func legend(_ name: String, _ v: Int64, _ c: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(c).frame(width: 5, height: 5)
            Text(name).font(.system(size: 9)).foregroundStyle(.secondary)
            Spacer(minLength: 6)
            Text(humanSize(v)).font(.system(size: 9, design: .rounded)).foregroundStyle(.tertiary)
        }
    }

    private var cpuCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(t("mon.cpu")).font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Text(String(format: "%.0f%%", cpu * 100))
                        .font(.system(size: 11, design: .rounded)).foregroundStyle(Theme.accent)
                }
                Spark(points: cpuHistory, color: Theme.accent)
                    .frame(height: 56)
                Text("\(ProcessInfo.processInfo.activeProcessorCount) \(t("mon.cores"))")
                    .font(.system(size: 8.5)).foregroundStyle(.tertiary)
            }
            .frame(minWidth: 190)
        }
    }

    private var netCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(t("mon.net")).font(.system(size: 11, weight: .semibold))
                    Spacer()
                }
                HStack(spacing: 10) {
                    Label("↓ " + rate(netNow.down), systemImage: "arrow.down")
                        .font(.system(size: 10, design: .rounded)).foregroundStyle(Theme.accent)
                    Label("↑ " + rate(netNow.up), systemImage: "arrow.up")
                        .font(.system(size: 10, design: .rounded)).foregroundStyle(Theme.care)
                }
                Spark(points: netHistory.map { $0.down }, color: Theme.accent.opacity(0.8))
                    .frame(height: 36)
                Spark(points: netHistory.map { $0.up }, color: Theme.care.opacity(0.7))
                    .frame(height: 20)
            }
            .frame(minWidth: 180)
        }
    }

    // MARK: 采样

    private func start() {
        // 进页面就先拉一次进程表（原来只在你点「刷新」或杀掉一个进程后才有数据）
        model.refreshProcesses()
        tick()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in tick() }
    }

    private func tick() {
        mem = SysSample.memory()
        let t2 = SysSample.cpuTicks()
        if let last = lastTicks {
            let du = t2.user - last.user, ds = t2.system - last.system
            let di = t2.idle - last.idle, dn = t2.nice - last.nice
            let total = du + ds + di + dn
            if total > 0 {
                cpu = max(0, min(1, (du + ds + dn) / total))
                cpuHistory.removeFirst()
                cpuHistory.append(cpu)
            }
        }
        lastTicks = t2

        let nb = SysSample.netBytes()
        if let last = lastNet {
            let d = Double(max(0, nb.down - last.down)) / 1.5
            let u = Double(max(0, nb.up - last.up)) / 1.5
            netNow = (d, u)
            netHistory.removeFirst()
            netHistory.append((d, u))
        }
        lastNet = nb

        // 每 15 秒顺带刷新一次进程榜，不用手动点
        procTick += 1
        if procTick % 10 == 0 { model.refreshProcesses() }
    }

    private func rate(_ bytesPerSec: Double) -> String {
        humanSize(Int64(bytesPerSec)) + "/s"
    }

    private func kill(_ p: ProcInfo) {
        let alert = NSAlert()
        alert.messageText = t("mon.quit")
        alert.informativeText = "\(p.name) · PID \(p.pid)"
        alert.addButton(withTitle: t("common.cancel"))
        alert.addButton(withTitle: t("mon.quit"))
        if alert.runModal() == .alertSecondButtonReturn {
            Darwin.kill(pid_t(p.pid), SIGTERM)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { model.refreshProcesses() }
        }
    }
}

/// 迷你折线
struct Spark: View {
    var points: [Double]
    var color: Color
    var body: some View {
        GeometryReader { geo in
            let maxV = max(0.0001, points.max() ?? 1)
            Path { p in
                guard points.count > 1 else { return }
                let stepX = geo.size.width / CGFloat(points.count - 1)
                for (i, v) in points.enumerated() {
                    let x = CGFloat(i) * stepX
                    let y = geo.size.height - CGFloat(v / maxV) * (geo.size.height - 2) - 1
                    if i == 0 { p.move(to: CGPoint(x: x, y: y)) }
                    else { p.addLine(to: CGPoint(x: x, y: y)) }
                }
            }
            .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            .background(
                Color.clear
                    .overlay(alignment: .bottom) { Rectangle().fill(color.opacity(0.06)).frame(height: 1) }
            )
        }
    }
}
