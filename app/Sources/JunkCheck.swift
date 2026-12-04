import Foundation

/// 1.6.0 垃圾体检：只读检查，给结论和体积，不替用户删。
struct JunkItem: Identifiable, Sendable {
    enum Level: String, Sendable { case safe, care, data }
    var id: String { key }
    var key: String
    var title: String
    var detail: String      // 为什么 / 删了会怎样
    var size: Int64
    var level: Level
    var paths: [String] = []
    var suggestion: String  // 一句话建议
}

enum JunkCheck {

    private static var home: String { NSHomeDirectory() }

    private static func du(_ path: String) -> Int64 {
        guard FileManager.default.fileExists(atPath: path) else { return 0 }
        let s = Shell.run("/usr/bin/du", ["-sk", path])
        guard let kb = s.split(separator: "\t").first.flatMap({ Int64($0.trimmingCharacters(in: .whitespaces)) })
        else { return 0 }
        return kb * 1024
    }

    static func scan(token: CancelToken? = nil) -> [JunkItem] {
        var out: [JunkItem] = []
        let zh = L.lang == "zh"

        // 1. 系统缓存
        if token?.isCancelled != true {
            let sz = du(home + "/Library/Caches")
            if sz > 200 * 1024 * 1024 {
                out.append(.init(key: "caches", title: zh ? "系统缓存" : "App caches",
                                 detail: zh ? "各 App 的缓存目录，删了会自己重建；个别 App 需要重新登录或重建索引"
                                            : "Per-app cache folders; they rebuild themselves, a few apps may re-index or ask you to sign in",
                                 size: sz, level: .safe, paths: [home + "/Library/Caches"],
                                 suggestion: zh ? "可以清，重启后体积会重新长一点" : "Safe to clear; it will grow back a little"))
            }
        }

        // 1.5 Spotlight 语义索引日志
        let spotlight = home + "/Library/Metadata/CoreSpotlight/DocumentProcessing"
        let ssz = du(spotlight)
        if ssz > 500 * 1024 * 1024 {
            out.append(.init(key: "spotlight", title: zh ? "Spotlight 语义索引日志" : "Spotlight embedding journals",
                             detail: zh ? "Spotlight 给文档生成向量特征时的写前日志，只追加。可删，删后 Spotlight 会重建，重建期间搜索会变慢"
                                        : "Append-only journals from Spotlight's embedding pipeline. Safe to delete; Spotlight rebuilds and search is slower while it does",
                             size: ssz, level: .safe, paths: [spotlight],
                             suggestion: zh ? "可以清，建议同时执行 mdutil -E / 让索引干净重建" : "Safe to clear; running mdutil -E / rebuilds cleanly"))
        }

        // 2. 旧 iOS 备份
        let backups = home + "/Library/Application Support/MobileSync/Backup"
        if let es = try? FileManager.default.contentsOfDirectory(atPath: backups), !es.isEmpty {
            let sz = du(backups)
            out.append(.init(key: "iosbackup", title: zh ? "iPhone / iPad 备份（\(es.count) 份）" : "iPhone / iPad backups (\(es.count))",
                             detail: zh ? "手机整机备份，删了以后换机、恢复数据就没了。确认 iCloud 也有备份再删"
                                        : "Full device backups. Removing them loses your restore point — verify iCloud has one first",
                             size: sz, level: .data, paths: [backups],
                             suggestion: zh ? "先去「关于本机 → 储存空间」确认不需要再删" : "Check Settings → General → Storage before removing"))
        }

        // 3. 多个 Xcode 版本
        let apps = (try? FileManager.default.contentsOfDirectory(atPath: "/Applications")) ?? []
        let xcodes = apps.filter { $0.hasPrefix("Xcode") && $0.hasSuffix(".app") }
        if xcodes.count > 1 {
            let sz = xcodes.dropFirst().reduce(Int64(0)) { $0 + du("/Applications/" + $1) }
            out.append(.init(key: "xcode", title: zh ? "多个 Xcode 版本（\(xcodes.count) 个）" : "Multiple Xcode versions (\(xcodes.count))",
                             detail: zh ? "旧版 Xcode 只在你需要兼容旧系统时才用得上，删掉能省最多空间"
                                        : "Old Xcode copies matter only for legacy OS support — usually the biggest easy win",
                             size: sz, level: .safe, paths: xcodes.dropFirst().map { "/Applications/" + $0 },
                             suggestion: zh ? "保留最新版，其余可以删" : "Keep the newest, remove the rest"))
        }

        // 4. 旧模拟器运行时
        let sim = Shell.run("/usr/bin/xcrun", ["simctl", "runtime", "list"])
        let unusedSim = sim.split(separator: "\n").filter { $0.contains("(unusable)") || $0.contains("unavailable") }
        if !unusedSim.isEmpty {
            let sz = du(home + "/Library/Developer/CoreSimulator")
            out.append(.init(key: "simruntime", title: zh ? "模拟器运行时（\(unusedSim.count) 项不可用）" : "Simulator runtimes (\(unusedSim.count) unusable)",
                             detail: zh ? "Xcode 升级后遗留的旧运行时，删了不影响现有模拟器"
                                        : "Leftover runtimes from Xcode upgrades; current simulators keep working",
                             size: sz, level: .safe, paths: [home + "/Library/Developer/CoreSimulator"],
                             suggestion: zh ? "在 Xcode → Settings → Platforms 里删旧运行时" : "Remove them in Xcode → Settings → Platforms"))
        }

        // 5. 大日志
        let logs = home + "/Library/Logs"
        if let en = FileManager.default.enumerator(atPath: logs) {
            var big: [String] = []
            var total: Int64 = 0
            let cutoff = Date().addingTimeInterval(-7 * 86400)
            while let rel = en.nextObject() as? String {
                if token?.isCancelled == true { break }
                let p = logs + "/" + rel
                guard let a = try? FileManager.default.attributesOfItem(atPath: p),
                      a[.type] as? FileAttributeType == .typeRegular,
                      let sz = (a[.size] as? NSNumber)?.int64Value, sz > 100 * 1024 * 1024,
                      let m = a[.modificationDate] as? Date, m < cutoff else { continue }
                big.append(p); total += sz
            }
            if !big.isEmpty {
                out.append(.init(key: "biglogs", title: zh ? "大日志（\(big.count) 个）" : "Large logs (\(big.count))",
                                 detail: zh ? "单个超过 100 MB 且一周没更新的日志，基本是历史调试残留"
                                            : "Single logs over 100 MB untouched for a week — usually stale debug output",
                                 size: total, level: .safe, paths: Array(big.prefix(50)),
                                 suggestion: zh ? "可以直接删" : "Safe to remove"))
            }
        }

        // 6. 长期未用的 App
        var stale: [String] = []
        var staleSize: Int64 = 0
        let yearAgo = Date().addingTimeInterval(-365 * 86400)
        for a in apps where a.hasSuffix(".app") {
            if token?.isCancelled == true { break }
            let p = "/Applications/" + a
            guard let m = try? FileManager.default.attributesOfItem(atPath: p)[.modificationDate] as? Date,
                  m < yearAgo else { continue }
            stale.append(p); staleSize += du(p)
        }
        if !stale.isEmpty {
            out.append(.init(key: "staleapps", title: zh ? "一年以上没动过的 App（\(stale.count) 个）" : "Apps untouched for a year (\(stale.count))",
                             detail: zh ? "按 App 包修改时间估算，不一定等于你没用；只做提示，不自动选中"
                                        : "Based on bundle modification time, which is only a hint — nothing is preselected",
                             size: staleSize, level: .care, paths: stale,
                             suggestion: zh ? "自己看一眼再决定" : "Review them yourself"))
        }

        // 7. 废纸篓
        let trash = home + "/.Trash"
        let tsz = du(trash)
        if tsz > 100 * 1024 * 1024 {
            out.append(.init(key: "trash", title: zh ? "废纸篓" : "Trash",
                             detail: zh ? "清空后才真正释放磁盘空间，之前只是搬了个家"
                                        : "Space is only freed once emptied — before that it was just moved",
                             size: tsz, level: .safe, paths: [trash],
                             suggestion: zh ? "确认里面没有还要的东西就清空" : "Empty it once you are sure nothing is needed"))
        }

        // 8. 陈年下载
        let dl = home + "/Downloads"
        if let es = try? FileManager.default.contentsOfDirectory(atPath: dl) {
            var old: [String] = []
            var osz: Int64 = 0
            let half = Date().addingTimeInterval(-180 * 86400)
            for e in es where !e.hasPrefix(".") {
                let p = dl + "/" + e
                guard let a = try? FileManager.default.attributesOfItem(atPath: p),
                      a[.type] as? FileAttributeType == .typeRegular,
                      let sz = (a[.size] as? NSNumber)?.int64Value, sz > 500 * 1024 * 1024,
                      let m = a[.modificationDate] as? Date, m < half else { continue }
                old.append(p); osz += sz
            }
            if !old.isEmpty {
                out.append(.init(key: "olddownloads", title: zh ? "下载目录里半年没动的大文件（\(old.count) 个）" : "Old large downloads (\(old.count))",
                                 detail: zh ? "超过 500 MB 且半年没改过，多半是装完就没用的安装包"
                                            : "Over 500 MB and untouched for half a year — usually installers you already used",
                                 size: osz, level: .care, paths: old,
                                 suggestion: zh ? "自己确认后删" : "Confirm before removing"))
            }
        }

        return out.sorted { $0.size > $1.size }
    }
}
