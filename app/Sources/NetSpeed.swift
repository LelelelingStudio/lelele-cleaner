import SwiftUI
import Foundation

// MARK: - 网速测试 + 画质换算

struct NetResult: Codable {
    var mbps: Double
    var seconds: Double
    var bytes: Int64
    var date: Date
}

final class NetTester: ObservableObject {
    @Published var running = false
    @Published var progress: Double = 0
    @Published var mbps: Double = 0
    @Published var peak: Double = 0
    @Published var samples: [Double] = []
    @Published var error: String?
    @Published var finished = false

    private var task: URLSessionDataTask?
    private var session: URLSession?
    private var startedAt = Date()
    var received: Int64 = 0
    private var lastTick = Date()
    private var lastBytes: Int64 = 0

    /// 本次测试总量：25 MB 足够测出带宽，又不至于太费流量
    static let bytes = 25_000_000

    func start() {
        guard !running else { return }
        running = true
        finished = false
        error = nil
        progress = 0
        samples = []
        mbps = 0
        peak = 0
        received = 0
        lastBytes = 0
        startedAt = Date()
        lastTick = Date()

        var req = URLRequest(url: URL(string: "https://speed.cloudflare.com/__down?bytes=\(Self.bytes)")!)
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let cfg = URLSessionConfiguration.ephemeral
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.timeoutIntervalForRequest = 30
        let s = URLSession(configuration: cfg, delegate: Delegate(self), delegateQueue: nil)
        session = s
        task = s.dataTask(with: req)
        task?.resume()

        // 20 秒还没跑完就按已收字节结算
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, self.running else { return }
            self.finish()
        }
    }

    func cancel() {
        task?.cancel()
        finish()
    }

    fileprivate func tick(_ total: Int64) {
        received = total
        let now = Date()
        let dt = now.timeIntervalSince(lastTick)
        if dt >= 0.2 {
            let db = Double(total - lastBytes)
            let inst = db * 8 / dt / 1_000_000
            lastTick = now
            lastBytes = total
            DispatchQueue.main.async {
                self.samples.append(inst)
                if self.samples.count > 60 { self.samples.removeFirst() }
                self.peak = max(self.peak, inst)
                self.mbps = inst
                self.progress = min(1, Double(total) / Double(Self.bytes))
            }
        }
    }

    fileprivate func finish() {
        let el = max(0.3, Date().timeIntervalSince(startedAt))
        let avg = Double(received) * 8 / el / 1_000_000
        task?.cancel()
        task = nil
        session?.invalidateAndCancel()
        session = nil
        let hist = NetResult(mbps: avg, seconds: el, bytes: received, date: Date())
        if received > 0 {
            var list = NetTester.history()
            list.insert(hist, at: 0)
            if list.count > 10 { list.removeLast(list.count - 10) }
            if let d = try? JSONEncoder().encode(list) {
                UserDefaults.standard.set(d, forKey: "lc.netHistory")
            }
        }
        DispatchQueue.main.async {
            self.mbps = avg
            self.progress = 1
            self.running = false
            self.finished = self.received > 0
            if self.received == 0 { self.error = t("net.failed") }
        }
    }

    static func history() -> [NetResult] {
        guard let d = UserDefaults.standard.data(forKey: "lc.netHistory"),
              let list = try? JSONDecoder().decode([NetResult].self, from: d) else { return [] }
        return list
    }

    private final class Delegate: NSObject, URLSessionDataDelegate {
        weak var owner: NetTester?
        init(_ owner: NetTester) { self.owner = owner }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            owner?.tick(Int64(dataTask.countOfBytesReceived))
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            owner?.finish()
        }
    }
}

struct NetPane: View {
    @ObservedObject var model: AppModel
    @StateObject private var tester = NetTester()

    /// 各画质的常见码率（Mbps）与每小时体积，用来算「这个网速加载要多久」
    private let profiles: [(String, Double)] = [
        ("360p", 0.8), ("720p", 2.5), ("1080p", 5.0),
        ("1440p", 10.0), ("4K", 20.0), ("4K HDR", 35.0)
    ]

    private var speed: Double { tester.finished ? tester.mbps : tester.peak }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Card {
                    HStack(alignment: .center, spacing: 22) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(tester.finished || tester.running ? String(format: "%.1f", speed) : "—")
                                .font(.system(size: 42, weight: .semibold, design: .rounded))
                                .foregroundStyle(Theme.accent)
                                .frame(width: 132, alignment: .leading)
                            Text("Mbps").font(.system(size: 11)).foregroundStyle(.secondary)
                                .padding(.leading, 2)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            if tester.running {
                                ProgressView(value: tester.progress).progressViewStyle(.linear)
                                    .tint(Theme.accent).frame(width: 300)
                                Text(String(format: t("net.testing"), Int(tester.progress * 100)))
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                            } else if tester.finished {
                                Spark(points: tester.samples, color: Theme.accent)
                                    .frame(width: 300, height: 46)
                                Text(String(format: t("net.done"), humanSize(tester.received)))
                                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
                            } else if let e = tester.error {
                                Text(e).font(.system(size: 11)).foregroundStyle(Theme.risky)
                            } else {
                                Text(t("net.hint")).font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button {
                            tester.running ? tester.cancel() : tester.start()
                        } label: {
                            Label(tester.running ? t("common.cancel") : t("net.start"),
                                  systemImage: tester.running ? "xmark" : "speedometer")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.accent)
                    }
                    .padding(.vertical, 6)
                }

                // 画质换算
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(t("net.tableTitle")).font(.system(size: 13, weight: .semibold))
                        Text(t("net.tableHint")).font(.system(size: 10.5)).foregroundStyle(.secondary)
                        Divider().opacity(0.4)
                        ForEach(profiles, id: \.0) { name, rate in
                            HStack {
                                Text(name).font(.system(size: 11.5, weight: .medium)).frame(width: 70, alignment: .leading)
                                Text(String(format: "%.1f Mbps", rate)).font(.system(size: 10.5)).foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
                                Text(String(format: t("net.perHour"), humanSize(Int64(rate * 1_000_000 / 8 * 3600))))
                                    .font(.system(size: 10.5)).foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
                                if speed > 0.05 {
                                    let ok = speed >= rate
                                    Text(ok ? t("net.playNow") : String(format: t("net.buffer"), Int(ceil(rate / max(0.05, speed) * 2))))
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(ok ? Theme.safe : Theme.care)
                                    Text(String(format: t("net.loadOneMin"), secs(60 * rate / max(0.05, speed))))
                                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                                } else {
                                    Text("—").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                                }
                                Spacer()
                            }
                        }
                    }
                }

                let hist = NetTester.history()
                if !hist.isEmpty {
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(t("net.history")).font(.system(size: 13, weight: .semibold))
                            ForEach(Array(hist.prefix(5).enumerated()), id: \.offset) { _, h in
                                HStack {
                                    Text(h.date.formatted(date: .abbreviated, time: .shortened))
                                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                                    Spacer()
                                    Text(String(format: "%.1f Mbps · %@", h.mbps, humanSize(h.bytes)))
                                        .font(.system(size: 11, weight: .medium))
                                }
                            }
                        }
                    }
                }

                Text(t("net.note")).font(.system(size: 10.5)).foregroundStyle(.tertiary)
            }
            .padding(22)
        }
    }

    private func secs(_ s: Double) -> String {
        if s < 1 { return String(format: "%.1f s", s) }
        if s < 60 { return String(format: "%.0f s", s) }
        return String(format: "%.0f min", s / 60)
    }
}
