import SwiftUI
import AppKit

// MARK: - 命令行板块

struct TerminalView: View {
    @ObservedObject var model: AppModel
    @State private var installed = false
    @State private var copiedKey: String? = nil
    @State private var output: String = ""
    @State private var running = false
    @State private var depth: Int = 2

    private var cliPath: String {
        Bundle.main.bundlePath + "/Contents/MacOS/lclean"
    }
    private var userBin: String { NSHomeDirectory() + "/bin/lclean" }

    private let commands: [(cmd: String, descKey: String)] = [
        ("lclean overview", "term.cmd.overview"),
        ("lclean scan", "term.cmd.scan"),
        ("lclean tree ~ -d 3", "term.cmd.tree"),
        ("lclean dupes", "term.cmd.dupes"),
        ("lclean big --min 100", "term.cmd.big"),
        ("lclean types", "term.cmd.types"),
        ("lclean clean --dry-run", "term.cmd.clean"),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PageHeader(title: t("term.title"), subtitle: t("term.subtitle"))

                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "terminal").foregroundStyle(Theme.accent)
                            Text(t("term.path")).font(.system(size: 12, weight: .semibold))
                            Spacer()
                            if installed {
                                Label(t("term.installed"), systemImage: "checkmark.circle.fill")
                                    .font(.system(size: 10.5)).foregroundStyle(Theme.safe)
                            }
                        }
                        HStack(spacing: 8) {
                            Text(cliPath)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                                .padding(.horizontal, 9).padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.05)))
                            Button(t("term.copy")) { copy(cliPath, "path") }
                                .buttonStyle(.bordered).controlSize(.small)
                            Button(t("term.reveal")) {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: cliPath)])
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                            Spacer()
                            Button(t("term.install")) { install() }
                                .buttonStyle(.borderedProminent).tint(Theme.accent).controlSize(.small)
                                .disabled(installed)
                        }

                        Divider().opacity(0.6)

                        Text(t("term.addPath")).font(.system(size: 11)).foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Text("export PATH=\"$HOME/bin:$PATH\"")
                                .font(.system(size: 11, design: .monospaced))
                                .padding(.horizontal, 9).padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 7).fill(Color.black.opacity(0.045)))
                            Button(t("term.copy")) { copy("export PATH=\"$HOME/bin:$PATH\"", "pathline") }
                                .buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                }

                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(t("term.commands")).font(.system(size: 12, weight: .semibold))
                        ForEach(commands, id: \.cmd) { row in
                            HStack(spacing: 10) {
                                Text(row.cmd)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(Theme.accent)
                                Text(t(row.descKey))
                                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
                                Spacer()
                                Button(copiedKey == row.cmd ? t("term.copied") : t("term.copy")) {
                                    copy(installed ? row.cmd.replacingOccurrences(of: "lclean", with: userBin)
                                                   : row.cmd, row.cmd)
                                }
                                .buttonStyle(.plain).font(.system(size: 10.5)).foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 3)
                        }
                        Text(t("term.hint")).font(.system(size: 10)).foregroundStyle(.tertiary)
                        Text(t("term.englishNote")).font(.system(size: 10)).foregroundStyle(.tertiary)
                    }
                }

                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text(t("term.tree")).font(.system(size: 12, weight: .semibold))
                            Spacer()
                            Text("\(t("term.level")) \(depth)").font(.system(size: 10.5)).foregroundStyle(.secondary)
                            Stepper("", value: $depth, in: 1...5).labelsHidden()
                            Button {
                                runTree()
                            } label: {
                                Label(t("term.try"), systemImage: "play.fill").font(.system(size: 10.5))
                            }
                            .buttonStyle(.bordered).controlSize(.small).disabled(running)
                            Button {
                                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"))
                            } label: {
                                Text(t("term.openTerminal")).font(.system(size: 10.5))
                            }
                            .buttonStyle(.plain).foregroundStyle(.tertiary)
                        }
                        ScrollView {
                            Text(output.isEmpty ? "$ lclean tree ~ -d \(depth)" : output)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(output.isEmpty ? .tertiary : .secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(height: 190)
                        .padding(9)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.05)))
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 24)
        }
        .onAppear {
            GuideStore.shared.touch(.cli)
            installed = FileManager.default.fileExists(atPath: userBin)
        }
    }

    private func copy(_ s: String, _ key: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(s, forType: .string)
        copiedKey = key
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            if copiedKey == key { copiedKey = nil }
        }
    }

    private func install() {
        let fm = FileManager.default
        let dir = NSHomeDirectory() + "/bin"
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // 先删旧的再复制，避免 “text file busy”
        try? fm.removeItem(atPath: userBin)
        do {
            try fm.copyItem(atPath: cliPath, toPath: userBin)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: userBin)
            installed = true
            // 1.6.3（安全评审 #3）：不再静默修改用户的 ~/.zshrc。
            // 清理工具偷偷改 shell 启动文件属于典型的持久化行为，必须先问过用户。
            if confirmShellPath() {
                addPathToShell()
                output = L.lang == "zh"
                    ? "已安装到 ~/bin，并把 ~/bin 加进了 PATH（改动的是你的 ~/.zshrc，可随时删掉那两行）"
                    : "Installed to ~/bin and added ~/bin to PATH (that edits your ~/.zshrc; you can remove those lines anytime)"
            } else {
                output = L.lang == "zh"
                    ? "已安装到 ~/bin。没有改动 ~/.zshrc；想在终端直接敲 lclean 的话，把那行 export PATH 粘进去即可。"
                    : "Installed to ~/bin. ~/.zshrc was left untouched; paste the export PATH line yourself if you want `lclean` on PATH."
            }
        } catch {
            output = t("term.fail.install") + error.localizedDescription
        }
    }

    /// 是否允许把 ~/bin 写进 ~/.zshrc —— 显式征求同意
    private func confirmShellPath() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = L.lang == "zh" ? "要把 ~/bin 加入 PATH 吗？" : "Add ~/bin to PATH?"
        alert.informativeText = L.lang == "zh"
            ? "这会在 ~/.zshrc 末尾追加两行（带 # lelele-cleaner 标记），只影响你自己的终端配置。选「不修改」也能用完整路径调用 lclean。"
            : "This appends two lines to the end of ~/.zshrc (marked # lelele-cleaner). It only affects your own shell. Choosing \"Don't modify\" still lets you run lclean by full path."
        alert.addButton(withTitle: L.lang == "zh" ? "加入 PATH" : "Add to PATH")
        alert.addButton(withTitle: L.lang == "zh" ? "不修改" : "Don't modify")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// 把 ~/bin 写进 ~/.zshrc（只写一次，带标记）
    private func addPathToShell() {
        let zshrc = NSHomeDirectory() + "/.zshrc"
        let marker = "# lelele-cleaner"
        let existing = (try? String(contentsOfFile: zshrc, encoding: .utf8)) ?? ""
        guard !existing.contains(marker) else { return }
        let line = "\n\(marker)\nexport PATH=\"$HOME/bin:$PATH\"\n"
        if let handle = FileHandle(forWritingAtPath: zshrc) {
            handle.seekToEndOfFile()
            handle.write(line.data(using: .utf8)!)
            try? handle.close()
        } else {
            try? line.write(toFile: zshrc, atomically: true, encoding: .utf8)
        }
    }

    private func runTree() {
        running = true
        output = ""
        let path = cliPath
        let d = depth
        Task.detached(priority: .userInitiated) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = ["tree", NSHomeDirectory(), "-d", "\(d)"]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            do { try p.run() } catch {
                await MainActor.run { self.output = t("term.fail.run") + error.localizedDescription; self.running = false }
                return
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let text = String(data: data, encoding: .utf8) ?? ""
            await MainActor.run {
                self.output = text
                self.running = false
            }
        }
    }
}
