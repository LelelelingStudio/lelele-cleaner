import AppKit
import Darwin

/// 1.5.8：崩溃日志。
/// 以前 App 崩了就是「闪一下就没了」，用户能给的线索只有「它挂了」。
/// 这里在启动时装两个钩子：NSException 和常见致命信号，崩溃时把原因与调用栈
/// 直接写进 ~/Library/Logs/LeleleCleaner/crash.log。
///
/// 信号处理器里不能分配内存、不能调 Swift 运行时，所以：
///   · 日志 fd 在启动时预先打开，一直留着；
///   · 信号数字用预分配的 C 缓冲区拼，不用字符串插值；
///   · 调用栈用 backtrace_symbols_fd（POSIX，直接写 fd）。
enum CrashLog {
    static var dir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/LeleleCleaner", isDirectory: true)
    }

    static var file: URL { dir.appendingPathComponent("crash.log") }

    nonisolated(unsafe) static var fd: Int32 = -1
    nonisolated(unsafe) static var scratch: UnsafeMutablePointer<UInt8>? = nil
    nonisolated(unsafe) private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true

        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fd = open(file.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        scratch = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)

        NSSetUncaughtExceptionHandler(lcExceptionHandler)

        for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP] {
            signal(sig, lcCrashSignal)
        }
    }

    /// NSException 分支用（此时还能正常分配内存）
    fileprivate static func writeAll(_ text: String) {
        guard fd >= 0 else { return }
        text.withCString { _ = write(fd, $0, strlen($0)) }
        fsync(fd)
    }

    static var lastCrash: String? {
        guard let s = try? String(contentsOf: file, encoding: .utf8), !s.isEmpty else { return nil }
        return s.split(separator: "\n").last { $0.hasPrefix("=== ") }.map(String.init)
    }

    static func revealInFinder() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }
}

/// NSException 钩子（@convention(c)，不能捕获上下文）
private func lcExceptionHandler(_ ex: NSException) {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let text = "\n=== \(f.string(from: Date())) NSException ===\n"
        + "name: \(ex.name.rawValue)\n"
        + "reason: \(ex.reason ?? "-")\n"
        + ex.callStackSymbols.joined(separator: "\n") + "\n"
    CrashLog.writeAll(text)
}

/// 顶层 C 函数：不捕获任何上下文，可以当信号处理器用
private func lcCrashSignal(_ sig: Int32) {
    let fd = CrashLog.fd
    if fd >= 0, let buf = CrashLog.scratch {
        let head: [UInt8] = Array("\n=== crash signal ".utf8)
        head.withUnsafeBufferPointer { _ = write(fd, $0.baseAddress, $0.count) }

        var v = sig
        var i = 8
        repeat {
            i -= 1
            buf[i] = UInt8(48 + v % 10)
            v /= 10
        } while v > 0
        _ = write(fd, buf + i, 8 - i)

        let tail: [UInt8] = Array(" ===\n".utf8)
        tail.withUnsafeBufferPointer { _ = write(fd, $0.baseAddress, $0.count) }

        var frames = [UnsafeMutableRawPointer?](repeating: nil, count: 64)
        let n = backtrace(&frames, Int32(frames.count))
        backtrace_symbols_fd(&frames, n, fd)
        fsync(fd)
    }
    signal(sig, SIG_DFL)
    raise(sig)
}
