import Foundation

/// 了了了清理器 · 兼容器核心（v0）
///
/// 只做三件事：登记能力、按调用方版本找到该由谁执行、把结果原样交回。
/// 这一层不碰 UI、不碰业务实现；具体实现由 `CleanerBusWiring.swift` 注入。
/// 设计见 docs/PLAN-cleaner-bus.md。

// MARK: - 公共类型

enum BusTier: String {
    case `public`   // 对外承诺兼容
    case `internal` // 自家入口用，可改
    case danger     // 写盘或读隐私，必须带 confirm
}

enum CallerTag: String {
    case cli, url, xiaole, mcp, ui, shortcut, unknown
}

struct BusError {
    let code: String        // E_CAP_MISSING / E_CAP_NOT_IN_APP / E_SEMANTICS_CHANGED ...
    let message: String
    let tried: [String]
    let since: String?      // 能力从哪个 App 版本开始有
    let suggestedVersion: String?

    static func make(_ code: String, _ message: String,
                     tried: [String] = [], since: String? = nil,
                     suggestedVersion: String? = nil) -> BusError {
        BusError(code: code, message: message, tried: tried,
                 since: since, suggestedVersion: suggestedVersion)
    }
}

struct BusMeta {
    let capability: String
    let implVersion: Int
    let appSince: String
    let caller: CallerTag
    var degraded: Bool = false
    var defaulted: [String] = []
    var adapterPath: [String] = []
}

struct BusResult {
    let ok: Bool
    let data: [String: Any]?
    let error: BusError?
    let meta: BusMeta

    static func success(_ data: [String: Any], _ meta: BusMeta) -> BusResult {
        BusResult(ok: true, data: data, error: nil, meta: meta)
    }

    static func failure(_ error: BusError, _ meta: BusMeta) -> BusResult {
        BusResult(ok: false, data: nil, error: error, meta: meta)
    }

    /// 给日志用的一行摘要
    var logLine: String {
        let status = ok ? "ok" : "fail:\(error?.code ?? "?")"
        var parts = ["cap=\(meta.capability)", "v=\(meta.implVersion)",
                     "appSince=\(meta.appSince)", "caller=\(meta.caller.rawValue)",
                     "result=\(status)"]
        if meta.degraded { parts.append("degraded") }
        if !meta.defaulted.isEmpty { parts.append("defaulted=\(meta.defaulted.joined(separator: ","))") }
        return parts.joined(separator: " ")
    }
}

/// 一次能力的实现：收参数、返回数据；抛错就当成失败，不往上冒。
typealias BusImpl = ([String: Any]) throws -> [String: Any]

struct BusRegistration {
    let cap: String
    let tier: BusTier
    let capVersion: Int
    let appSince: String
    let appUntil: String?
    let impl: BusImpl?
    let note: String
}

/// 版本比较：把 "1.6.10" 拆成 [1,6,10]，逐段比
enum BusVersion {
    static func parts(_ s: String) -> [Int] {
        s.split(separator: ".").map { Int($0) ?? 0 }
    }

    static func compare(_ a: String, _ b: String) -> Int {
        let x = parts(a), y = parts(b)
        let n = max(x.count, y.count)
        for i in 0..<n {
            let l = i < x.count ? x[i] : 0
            let r = i < y.count ? y[i] : 0
            if l != r { return l < r ? -1 : 1 }
        }
        return 0
    }
}

// MARK: - 注册表

final class CleanerBus {
    static let shared = CleanerBus()

    private let lock = NSLock()
    private var regs: [String: [BusRegistration]] = [:]
    private(set) var busAPI: Int = 1

    /// 注册一个能力。同名能力的多个版本按 capVersion 共存；完全重复（能力 + 版本）直接拒绝。
    @discardableResult
    func register(cap: String,
                  tier: BusTier,
                  capVersion: Int = 1,
                  appSince: String,
                  appUntil: String? = nil,
                  note: String = "",
                  impl: BusImpl?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !cap.isEmpty, cap.contains(".") else {
            BusLog.write("register rejected: bad cap name \"\(cap)\"")
            return false
        }
        var list = regs[cap] ?? []
        if list.contains(where: { $0.capVersion == capVersion }) {
            BusLog.write("register rejected: \(cap)@\(capVersion) already exists")
            return false
        }
        list.append(BusRegistration(cap: cap, tier: tier, capVersion: capVersion,
                                    appSince: appSince, appUntil: appUntil,
                                    impl: impl, note: note))
        regs[cap] = list.sorted { $0.capVersion < $1.capVersion }
        return true
    }

    /// 按「调用方是什么 App 版本」调用。这是主入口。
    func call(_ cap: String,
              params: [String: Any] = [:],
              app: String,
              caller: CallerTag = .unknown) -> BusResult {
        lock.lock()
        let list = regs[cap] ?? []
        lock.unlock()

        guard !list.isEmpty else {
            let meta = BusMeta(capability: cap, implVersion: 0, appSince: "-", caller: caller)
            return .failure(.make("E_CAP_MISSING", "没有这个能力：\(cap)"), meta)
        }

        // 1) 这个 App 版本该由哪条负责：appSince ≤ app 且（appUntil 为空 或 app < appUntil）
        let eligible = list.filter { reg in
            BusVersion.compare(reg.appSince, app) <= 0
            && (reg.appUntil == nil || BusVersion.compare(app, reg.appUntil!) < 0)
        }
        guard let chosen = eligible.max(by: { $0.capVersion < $1.capVersion }) else {
            let earliest = list.map { $0.appSince }.min { BusVersion.compare($0, $1) < 0 } ?? "?"
            let meta = BusMeta(capability: cap, implVersion: 0, appSince: earliest, caller: caller)
            return .failure(.make("E_CAP_NOT_IN_APP",
                                  "能力 \(cap) 从 \(earliest) 起才有，你这版还没有",
                                  tried: list.map { "\($0.capVersion)@\($0.appSince)" },
                                  since: earliest), meta)
        }

        var meta = BusMeta(capability: cap, implVersion: chosen.capVersion,
                           appSince: chosen.appSince, caller: caller)

        guard let impl = chosen.impl else {
            return .failure(.make("E_NOT_WIRED",
                                  "能力 \(cap) 已登记，但这一版还没把实现接进来",
                                  since: chosen.appSince), meta)
        }

        // 2) 危险能力必须显式确认
        if chosen.tier == .danger, !BusParams.bool(params, "confirm") {
            return .failure(.make("E_CONFIRM_REQUIRED",
                                  "这是写盘/隐私能力，需要 confirm:true 才能执行"), meta)
        }

        // 3) 执行
        do {
            let data = try impl(params)
            BusLog.write("call \(cap) app=\(app) caller=\(caller.rawValue) ok")
            return .success(data, meta)
        } catch let e as BusFailure {
            BusLog.write("call \(cap) app=\(app) caller=\(caller.rawValue) fail=\(e.error.code)")
            return .failure(e.error, meta)
        } catch {
            let err = BusError.make("E_IMPL_FAILED", error.localizedDescription)
            BusLog.write("call \(cap) app=\(app) caller=\(caller.rawValue) fail=E_IMPL_FAILED")
            return .failure(err, meta)
        }
    }

    /// 兼容老调用方：只知道接口版本、不知道自己是什么 App 版本
    func call(_ cap: String,
              params: [String: Any] = [:],
              version: Int,
              caller: CallerTag = .unknown) -> BusResult {
        lock.lock()
        let list = regs[cap] ?? []
        lock.unlock()
        if let exact = list.first(where: { $0.capVersion == version }) {
            return call(cap, params: params, app: exact.appSince, caller: caller)
        }
        guard let newest = list.max(by: { $0.capVersion < $1.capVersion }) else {
            let meta = BusMeta(capability: cap, implVersion: 0, appSince: "-", caller: caller)
            return .failure(.make("E_CAP_MISSING", "没有这个能力：\(cap)"), meta)
        }
        // 要的版本比当前新：语义不明，不允许猜测
        if version > newest.capVersion {
            let meta = BusMeta(capability: cap, implVersion: newest.capVersion,
                               appSince: newest.appSince, caller: caller)
            return .failure(.make("E_SEMANTICS_CHANGED",
                                  "\(cap) 当前最高只到 v\(newest.capVersion)，v\(version) 还不存在",
                                  tried: list.map { "\($0.capVersion)" },
                                  suggestedVersion: "\(newest.capVersion)"), meta)
        }
        return call(cap, params: params, app: newest.appSince, caller: caller)
    }

    // MARK: 查询

    /// 某个 App 版本能用哪些能力
    func getFunctions(app: String) -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        var out: [[String: Any]] = []
        for cap in regs.keys.sorted() {
            guard let list = regs[cap] else { continue }
            let eligible = list.filter {
                BusVersion.compare($0.appSince, app) <= 0
                && ($0.appUntil == nil || BusVersion.compare(app, $0.appUntil!) < 0)
            }
            guard let best = eligible.max(by: { $0.capVersion < $1.capVersion }) else { continue }
            out.append(["cap": cap, "capVersion": best.capVersion,
                        "since": best.appSince, "tier": best.tier.rawValue,
                        "wired": best.impl != nil, "note": best.note])
        }
        return out
    }

    /// 比某个 App 版本新加了什么
    func getNew(since app: String) -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        var out: [[String: Any]] = []
        for cap in regs.keys.sorted() {
            guard let list = regs[cap] else { continue }
            for reg in list where BusVersion.compare(reg.appSince, app) > 0 {
                out.append(["cap": cap, "capVersion": reg.capVersion,
                            "since": reg.appSince, "tier": reg.tier.rawValue,
                            "note": reg.note])
            }
        }
        return out.sorted { ($0["since"] as? String ?? "") < ($1["since"] as? String ?? "") }
    }

    /// 自检：给 `lclean compat audit` 和界面用
    func audit(app: String) -> [String: Any] {
        lock.lock()
        let snapshot = regs
        lock.unlock()

        var total = 0, wired = 0, unwired: [String] = []
        var publicCount = 0, internalCount = 0, dangerCount = 0
        var names: [String] = []
        for (cap, list) in snapshot {
            total += list.count
            names.append(cap)
            for reg in list {
                if reg.impl != nil { wired += 1 } else { unwired.append("\(cap)@\(reg.capVersion)") }
                switch reg.tier {
                case .public: publicCount += 1
                case .internal: internalCount += 1
                case .danger: dangerCount += 1
                }
            }
        }
        return [
            "busAPI": busAPI,
            "caps": snapshot.count,
            "registrations": total,
            "wired": wired,
            "unwired": unwired.sorted(),
            "tiers": ["public": publicCount, "internal": internalCount, "danger": dangerCount],
            "availableInApp": getFunctions(app: app).count,
            "app": app
        ]
    }
}

// MARK: - 参数工具

enum BusParams {
    static func string(_ p: [String: Any], _ k: String) -> String? {
        if let s = p[k] as? String { return s }
        if let n = p[k] as? NSNumber { return n.stringValue }
        return nil
    }

    static func bool(_ p: [String: Any], _ k: String) -> Bool {
        if let b = p[k] as? Bool { return b }
        if let n = p[k] as? NSNumber { return n.boolValue }
        if let s = p[k] as? String { return s == "true" || s == "1" }
        return false
    }

    static func int(_ p: [String: Any], _ k: String, default d: Int = 0) -> Int {
        if let i = p[k] as? Int { return i }
        if let n = p[k] as? NSNumber { return n.intValue }
        if let s = p[k] as? String, let i = Int(s) { return i }
        return d
    }

    static func strings(_ p: [String: Any], _ k: String) -> [String] {
        if let a = p[k] as? [String] { return a }
        if let s = p[k] as? String, !s.isEmpty { return [s] }
        return []
    }
}

// MARK: - 实现里主动报错

struct BusFailure: Error {
    let error: BusError
}

func busFail(_ code: String, _ message: String, since: String? = nil) -> BusFailure {
    BusFailure(error: .make(code, message, since: since))
}

// MARK: - 日志

enum BusLog {
    static let path: String = {
        let dir = NSHomeDirectory() + "/Library/Logs/LeleleCleaner"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir + "/bus.log"
    }()

    private static let queue = DispatchQueue(label: "lc.bus.log")

    static func write(_ line: String) {
        queue.async {
            let ts = ISO8601DateFormatter().string(from: Date())
            let row = "\(ts) \(line)\n"
            guard let data = row.data(using: .utf8) else { return }
            let fm = FileManager.default
            if !fm.fileExists(atPath: path) {
                fm.createFile(atPath: path, contents: data)
                return
            }
            if let fh = FileHandle(forWritingAtPath: path) {
                fh.seekToEndOfFile()
                fh.write(data)
                try? fh.close()
            }
        }
    }
}
