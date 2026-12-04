import Foundation

/// 给「大目录」补一句人话解释：这东西是什么、删了会怎样。
/// 纯规则表，不联网、不调模型，命中不到就返回空串（界面不显示那一行）。
enum WhyBig {

    private struct Rule {
        let match: (String) -> Bool
        let zh: String
        let en: String
        /// 只看体积：小于这个值就不解释，避免每行都塞一句废话
        let minSize: Int64
    }

    private static let mb: Int64 = 1024 * 1024
    private static let gb: Int64 = 1024 * mb

    private static func has(_ p: String, _ s: String) -> Bool {
        p.range(of: s, options: .caseInsensitive) != nil
    }

    private static let rules: [Rule] = [
        Rule(match: { has($0, "/node_modules/") || $0.hasSuffix("/node_modules") },
             zh: "每个项目各自装一份依赖，项目之间不共用；删掉后在该项目跑一次 npm install 就完整回来",
             en: "Each project keeps its own copy of dependencies; delete it and one npm install brings it all back",
             minSize: 100 * mb),

        Rule(match: { has($0, "Developer/Xcode/DerivedData") },
             zh: "Xcode 每次编译的中间产物和索引；删掉只影响下一次编译速度，代码不受影响",
             en: "Intermediate build products and indexes from Xcode; removing only costs you a slower next build",
             minSize: 100 * mb),

        Rule(match: { has($0, "Developer/CoreSimulator") || has($0, "/CoreSimulator/") },
             zh: "iOS 模拟器镜像和运行数据；删掉不影响真机，需要时 Xcode 会重新下载",
             en: "iOS Simulator runtimes and device data; real devices are unaffected and Xcode re-downloads on demand",
             minSize: 200 * mb),

        Rule(match: { has($0, "Developer/Xcode/iOS DeviceSupport") || has($0, "/DeviceSupport/") },
             zh: "调试真机时缓存的符号文件；删掉后下次连手机会重新生成",
             en: "Symbols cached while debugging real devices; regenerated the next time you plug a phone in",
             minSize: 100 * mb),

        Rule(match: { has($0, "Developer/Xcode/Archives") },
             zh: "打包归档（含 dSYM）；如果你还要给已上架的版本查崩溃，别删",
             en: "Build archives with dSYMs; keep them if you still need to symbolicate crashes of shipped builds",
             minSize: 100 * mb),

        Rule(match: { has($0, "/ms-playwright/") },
             zh: "Playwright 下载的浏览器内核；删掉后跑自动化测试时会重新下载",
             en: "Browser binaries downloaded by Playwright; re-downloaded the next time you run tests",
             minSize: 50 * mb),

        Rule(match: { has($0, "/.npm/") || has($0, "/.npm") },
             zh: "npm 的下载缓存；删掉只是下次装包要重新联网下载，不影响已装好的项目",
             en: "npm's download cache; removing it only means re-downloading packages later, installed projects are untouched",
             minSize: 50 * mb),

        Rule(match: { has($0, "/.cargo/") || has($0, "/target/debug") || has($0, "/target/release") },
             zh: "Rust 编译产物和 crate 缓存；cargo build 可以重新生成",
             en: "Rust build output and crate cache; cargo build regenerates it",
             minSize: 100 * mb),

        Rule(match: { has($0, "/go/pkg/mod") },
             zh: "Go 模块缓存；删掉后构建时会重新拉取依赖",
             en: "Go module cache; dependencies are fetched again on the next build",
             minSize: 100 * mb),

        Rule(match: { has($0, "/.gradle/") || has($0, "/.m2/") },
             zh: "Gradle / Maven 的依赖与构建缓存；删掉后首次构建会变慢",
             en: "Gradle / Maven dependency and build caches; the first build afterwards is slower",
             minSize: 100 * mb),

        Rule(match: { has($0, "/.cache/pip") || has($0, "/pip/") },
             zh: "pip 下载过的安装包缓存；删掉不影响已装好的环境",
             en: "Cached pip wheels; installed environments are unaffected",
             minSize: 50 * mb),

        Rule(match: { has($0, "Metadata/CoreSpotlight/DocumentProcessing") || has($0, "CoreSpotlight/DocumentProcessing") },
             zh: "Spotlight 给文档做语义索引时的写前日志；删掉可以，Spotlight 会重建，重建期间搜索会变慢",
             en: "Write-ahead journals from Spotlight's semantic document indexing; safe to delete, Spotlight rebuilds and search is slower meanwhile",
             minSize: 100 * mb),

        Rule(match: { has($0, "/Library/Caches/") },
             zh: "App 的缓存文件；删掉后 App 会自己重建，个别会掉一次登录或索引",
             en: "App cache files; apps rebuild them, a few may re-index or ask you to sign in again",
             minSize: 100 * mb),

        Rule(match: { has($0, "/Containers/com.docker") || has($0, "Docker/") },
             zh: "Docker 镜像和容器层；删掉后要重新拉取镜像",
             en: "Docker images and container layers; images must be pulled again",
             minSize: 200 * mb),

        Rule(match: { has($0, ".photoslibrary") },
             zh: "照片图库，这是你的原始数据；除非确认已备份，不要删",
             en: "Your photo library — original data. Do not remove it unless you have a verified backup",
             minSize: 0),

        Rule(match: { has($0, "/.Trash/") },
             zh: "废纸篓里的文件；清空后才真正释放磁盘空间",
             en: "Files already in the Trash; space is only freed once it is emptied",
             minSize: 0),

        Rule(match: { p in has(p, "/Library/Application Support/") && has(p, "Doubao") },
             zh: "豆包本地的会话、附件和生成物缓存；聊天记录在云端，本地缓存可以重建",
             en: "Doubao's local session, attachment and output cache; chats live in the cloud and this can be rebuilt",
             minSize: 200 * mb),
    ]

    /// 命中规则就返回一句解释，否则空串
    static func explain(path: String, size: Int64, force: Bool = false) -> String {
        let p = path
        for r in rules where r.match(p) {
            if force || size >= r.minSize {
                return L.lang == "zh" ? r.zh : r.en
            }
        }
        return ""
    }
}
