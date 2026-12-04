import Foundation

// MARK: - 本地使用记录（无后端，全部存在 UserDefaults）

enum FeatureID: String, CaseIterable, Identifiable {
    case overview, clean, map, files, dupes, procs, cli, history

    var id: String { rawValue }

    var titleKey: String { "feat.\(rawValue)" }

    /// 对应的主页面（查重/进程都在工具箱里）
    var page: String {
        switch self {
        case .dupes, .procs: return "tools"
        case .cli: return "terminal"
        default: return rawValue
        }
    }
    var icon: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .clean: return "sparkles"
        case .map: return "square.split.2x2"
        case .files: return "doc.on.doc"
        case .dupes: return "square.on.square"
        case .procs: return "memorychip"
        case .cli: return "terminal"
        case .history: return "clock.arrow.circlepath"
        }
    }
}

final class GuideStore {
    static let shared = GuideStore()
    private let d = UserDefaults.standard

    private let kFirst = "lc.firstUse"
    private let kBasic = "lc.guide.basicDone"
    private let kAdvanced = "lc.guide.advancedDone"
    private func kLast(_ f: FeatureID) -> String { "lc.use.\(f.rawValue)" }
    private func kNudge(_ f: FeatureID) -> String { "lc.nudge.\(f.rawValue)" }

    private init() {
        if d.object(forKey: kFirst) == nil {
            d.set(Date(), forKey: kFirst)
        }
    }

    var firstUse: Date { d.object(forKey: kFirst) as? Date ?? Date() }
    var basicDone: Bool { d.bool(forKey: kBasic) }
    var advancedDone: Bool { d.bool(forKey: kAdvanced) }

    func markBasicDone() { d.set(true, forKey: kBasic) }
    func markAdvancedDone() { d.set(true, forKey: kAdvanced) }

    /// 记录某个功能被用过
    func touch(_ f: FeatureID) {
        d.set(Date(), forKey: kLast(f))
    }

    func lastUsed(_ f: FeatureID) -> Date {
        (d.object(forKey: kLast(f)) as? Date) ?? firstUse
    }

    /// 首次使用满一天后，才展示进阶引导（只展示一次）
    func shouldShowAdvanced(now: Date = Date()) -> Bool {
        guard !advancedDone else { return false }
        return now.timeIntervalSince(firstUse) >= 24 * 3600
    }

    /// 连续两周没碰过的功能（同一条提醒两周内只出现一次）
    func dormantFeatures(now: Date = Date()) -> [FeatureID] {
        guard advancedDone else { return [] }
        let twoWeeks: TimeInterval = 14 * 24 * 3600
        return FeatureID.allCases.filter { f in
            let last = lastUsed(f)
            guard now.timeIntervalSince(last) >= twoWeeks else { return false }
            let nudged = (d.object(forKey: kNudge(f)) as? Date) ?? .distantPast
            return now.timeIntervalSince(nudged) >= twoWeeks
        }
    }

    func markNudged(_ fs: [FeatureID]) {
        for f in fs { d.set(Date(), forKey: kNudge(f)) }
    }

    /// 调试用：把引导状态清空
    func resetGuide() {
        d.removeObject(forKey: kBasic)
        d.removeObject(forKey: kAdvanced)
    }
}
