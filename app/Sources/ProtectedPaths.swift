import Foundation

/// 1.6.0 安全护栏：按「目录名」匹配到的路径，必须再过一遍这里。
/// 起因：清 node_modules 时误删 ~/.nvm/versions/node/.../lib/node_modules，npm 与所有全局工具一起消失。
enum ProtectedPaths {

    /// 这些片段出现即永不列出、永不删除
    private static let hardPatterns: [String] = [
        "/.nvm/", "/.fnm/", "/.volta/", "/.asdf/", "/.pyenv/", "/.rbenv/",
        "/.sdkman/", "/.gvm/", "/.cargo/bin/", "/.rustup/",
        "/lib/node_modules/", "/lib/python", "site-packages/", "/dist-packages/",
        "/opt/homebrew/", "/homebrew/", "/usr/local/Cellar/", "/usr/local/opt/",
        "/Library/Frameworks/", "/System/", "/usr/lib/", "/usr/bin/", "/bin/", "/sbin/",
        "/Library/Apple/", "/private/var/db/", "/Library/Keychains/",
    ]

    /// 家目录下这些一级目录本身也保护（不是整个子树，子目录另判）
    private static let protectedHomes: [String] = [
        ".ssh", ".gnupg", ".config", ".local", ".gitconfig", ".netrc",
    ]

    private static var home: String { NSHomeDirectory() }

    /// 是否受保护（永不可删、永不出现在清理列表里）
    static func isProtected(_ raw: String) -> Bool {
        let p = URL(fileURLWithPath: raw).standardizedFileURL.path
        if p == "/" || p == home { return true }
        for pat in hardPatterns where p.contains(pat) { return true }
        // 家目录一级目录本体
        let rel = p.hasPrefix(home + "/") ? String(p.dropFirst(home.count + 1)) : ""
        if !rel.isEmpty, !rel.contains("/"), protectedHomes.contains(rel) { return true }
        return false
    }

    /// 给 UI 看的原因；不受保护返回 nil
    static func reason(_ raw: String) -> String? {
        guard isProtected(raw) else { return nil }
        let p = raw
        if p.contains("/.nvm/") || p.contains("/.fnm/") || p.contains("/.volta/") || p.contains("/.asdf/") {
            return L.lang == "zh" ? "这是语言版本管理器本体，删了所有 node/工具都会消失"
                                  : "This is the version manager itself — removing it wipes node and every tool"
        }
        if p.contains("/lib/node_modules/") || p.contains("site-packages") || p.contains("dist-packages") {
            return L.lang == "zh" ? "这是全局安装目录，删了 npm 包和命令行工具会一起没了"
                                  : "This is a global install location — removing it takes npm packages and CLIs with it"
        }
        if p.contains("/opt/homebrew/") || p.contains("/usr/local/Cellar/") || p.contains("/usr/local/opt/") {
            return L.lang == "zh" ? "Homebrew 本体目录，删了已装软件全部失效"
                                  : "Homebrew's own tree — removing it breaks every installed formula"
        }
        return L.lang == "zh" ? "系统或受保护目录，不允许删除" : "System or protected location — not removable"
    }

    /// node_modules 是不是「项目依赖」：同目录或上溯 3 层里有 package.json 才算
    static func isProjectNodeModules(_ path: String) -> Bool {
        let fm = FileManager.default
        var dir = (path as NSString).deletingLastPathComponent
        for _ in 0..<4 {
            if fm.fileExists(atPath: dir + "/package.json") { return true }
            let up = (dir as NSString).deletingLastPathComponent
            if up == dir || up.isEmpty { break }
            dir = up
        }
        return false
    }

    /// 目录名命中但其实是全局包目录/版本管理器 → 视为受保护
    static func blockedByNameMatch(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        if isProtected(path) { return true }
        if name == "node_modules" && !isProjectNodeModules(path) {
            // 没有 package.json 的 node_modules 多半是全局安装目录
            return true
        }
        return false
    }
}
