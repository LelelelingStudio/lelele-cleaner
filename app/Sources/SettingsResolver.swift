import Foundation
import AppKit

/// 系统设置面板解析
///
/// 为什么需要它：macOS 14/15/26 的面板 bundle id 不一样，而且写错 id 时
/// 系统**不会报错**，只会把「系统设置」打开在默认的「通用」页 —— 用户看到的就是
/// 「每次点跳转都落到通用」。所以这里不硬编码，而是启动后扫一遍本机真实安装的
/// 面板扩展（ExtensionKit），按关键词匹配出 id，拼成 `x-apple.systempreferences:` URL。
enum SettingsResolver {

    struct Pane {
        let id: String
        let file: String
    }

    private static let lock = NSLock()
    private static var cachedPanes: [Pane]? = nil

    private static let roots = [
        "/System/Library/ExtensionKit/Extensions",
        "/System/Library/PreferencePanes",
    ]

    static func panes() -> [Pane] {
        lock.lock(); defer { lock.unlock() }
        if let cachedPanes { return cachedPanes }
        var list: [Pane] = []
        let fm = FileManager.default
        for root in roots {
            guard let es = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for e in es where e.hasSuffix(".appex") || e.hasSuffix(".prefPane") {
                let plist = root + "/" + e + "/Contents/Info.plist"
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: plist)),
                      let obj = try? PropertyListSerialization.propertyList(from: data, format: nil),
                      let dict = obj as? [String: Any],
                      let id = dict["CFBundleIdentifier"] as? String,
                      !id.isEmpty else { continue }
                list.append(Pane(id: id, file: e))
            }
        }
        cachedPanes = list
        return list
    }

    /// key → 面板文件名关键词（按优先级）
    private static let tokens: [String: [String]] = [
        "updates": ["SoftwareUpdateSettingsExtension", "Software Update"],
        "storage": ["Storage.appex", "StorageSettings", "Storage"],
        "battery": ["PowerPreferences", "BatterySettings"],
        "privacy": ["SecurityPrivacyExtension", "SecurityPrivacy"],
        "login": ["LoginItems.appex", "LoginItems"],
        "network": ["Network.appex", "Network-Settings"],
        "displays": ["DisplaysExt", "Displays-Settings"],
        "sound": ["Sound.appex", "Sound-Settings"],
        "keyboard": ["KeyboardSettings.appex", "Keyboard-Settings"],
        "appearance": ["Appearance.appex", "Appearance-Settings"],
        "notifications": ["NotificationsSettings.appex", "Notifications-Settings"],
        "accessibility": ["AccessibilitySettingsExtension", "Accessibility-Settings"],
        "wallpaper": ["Wallpaper.appex", "Wallpaper-Settings"],
        "sharing": ["Sharing.appex", "Sharing-Settings"],
        "siri": ["SiriPreferenceExtension", "Siri-Settings"],
        "users": ["UsersGroups.appex", "Users-Groups"],
        "screentime": ["ScreenTimePreferencesExtension", "Screen-Time"],
        "timemachine": ["TimeMachine"],
        "spotlight": ["Spotlight"],
        "language": ["Language"],
    ]

    /// 老系统（macOS 13/14）保底 id
    private static let legacy: [String: String] = [
        "updates": "com.apple.preferences.softwareupdate",
        "storage": "com.apple.settings.Storage",
        "battery": "com.apple.Battery-Settings.extension",
        "privacy": "com.apple.settings.PrivacySecurity.extension",
        "login": "com.apple.LoginItems-Settings.extension",
        "network": "com.apple.Network-Settings.extension",
        "displays": "com.apple.Displays-Settings.extension",
        "sound": "com.apple.Sound-Settings.extension",
        "keyboard": "com.apple.Keyboard-Settings.extension",
        "appearance": "com.apple.Appearance-Settings.extension",
        "notifications": "com.apple.Notifications-Settings.extension",
        "accessibility": "com.apple.Accessibility-Settings.extension",
        "wallpaper": "com.apple.Wallpaper-Settings.extension",
        "sharing": "com.apple.Sharing-Settings.extension",
        "siri": "com.apple.Siri-Settings.extension",
        "users": "com.apple.Users-Groups-Settings.extension",
        "screentime": "com.apple.Screen-Time-Settings.extension",
    ]

    static func paneID(_ key: String) -> String? {
        if let toks = tokens[key] {
            let all = panes()
            for t in toks {
                let low = t.lowercased()
                if let hit = all.first(where: { $0.file.lowercased().contains(low) }) {
                    return hit.id
                }
            }
        }
        return legacy[key]
    }

    /// 拼 URL；anchor 用于隐私与安全里的具体子项，例如 Privacy_AllFiles
    static func url(_ key: String, anchor: String? = nil) -> URL? {
        guard let id = paneID(key) else { return nil }
        var s = "x-apple.systempreferences:" + id
        if let anchor { s += "?" + anchor }
        return URL(string: s)
    }

    @discardableResult
    static func open(_ key: String, anchor: String? = nil) -> Bool {
        if let u = url(key, anchor: anchor), NSWorkspace.shared.open(u) { return true }
        // 保底：只在本机确实找不到面板时才打开系统设置本体（会落在「通用」，所以尽量别走到）
        return NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }
}
