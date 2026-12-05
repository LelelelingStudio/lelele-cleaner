import Foundation

/// 把现有实现接到 Bus 上（v0 先接「写盘 / 隐私」这批）。
/// 业务代码一行不改，这里只做参数搬运和结果整理。
enum CleanerBusWiring {

    private static var didWire = false

    static func wireOnce() {
        guard !didWire else { return }
        didWire = true
        let bus = CleanerBus.shared

        // MARK: 清理（危险，必须 confirm）

        bus.register(cap: "clean.trash", tier: .danger, appSince: "1.5.0",
                     note: "移入 ~/.Trash/deleted by LeleleCleaner") { p in
            let paths = BusParams.strings(p, "paths")
            guard !paths.isEmpty else { throw busFail("E_BAD_PARAMS", "缺少 paths") }
            let sub = BusParams.string(p, "subfolder") ?? "Tools"
            let n = Scanner.trashPaths(paths, subfolder: sub)
            return ["moved": n, "requested": paths.count]
        }

        bus.register(cap: "clean.purge", tier: .danger, appSince: "1.5.0",
                     note: "永久删除，写删除日志") { p in
            let paths = BusParams.strings(p, "paths")
            guard !paths.isEmpty else { throw busFail("E_BAD_PARAMS", "缺少 paths") }
            let r = Scanner.deletePermanently(paths)
            return ["ok": r.ok, "failed": r.failed, "freedBytes": r.freed]
        }

        bus.register(cap: "clean.uninstall", tier: .danger, appSince: "1.6.0",
                     note: "卸载应用；移动失败即停手") { p in
            let paths = BusParams.strings(p, "paths")
            guard !paths.isEmpty else { throw busFail("E_BAD_PARAMS", "缺少 paths") }
            let sub = BusParams.string(p, "subfolder") ?? "Apps"
            let ok = AppUninstaller.removeWithAuth(paths, subfolder: sub)
            if !ok { throw busFail("E_MOVE_FAILED", "搬进废纸篓失败，已停手（详见 uninstall-failed.log）") }
            return ["removed": paths.count]
        }

        // MARK: 只读体检

        bus.register(cap: "clean.emptyShells", tier: .public, appSince: "1.6.0",
                     note: "空目录 / 只剩 .git 的项目（只读）") { p in
            let items = EmptyShellScanner.scan(depth: BusParams.int(p, "depth", default: 6))
            return ["items": items.map {
                ["path": $0.path, "bytes": $0.size, "kind": $0.kind.rawValue]
            }]
        }

        bus.register(cap: "junk.check", tier: .public, appSince: "1.6.0",
                     note: "垃圾体检（只读，给结论不给删）") { _ in
            let items = JunkCheck.scan()
            return ["items": items.map {
                ["key": $0.key, "title": $0.title, "bytes": $0.size,
                 "level": $0.level.rawValue, "paths": $0.paths, "suggestion": $0.suggestion]
            }]
        }

        // MARK: 废纸篓

        bus.register(cap: "trash.list", tier: .public, appSince: "1.6.1",
                     note: "列出废纸篓顶层条目") { _ in
            let items = TrashScan.list()
            let f = ISO8601DateFormatter()
            return ["items": items.map {
                ["path": $0.path, "name": $0.name, "bytes": $0.size,
                 "modified": f.string(from: $0.modified), "isDir": $0.isDir]
            }]
        }

        bus.register(cap: "trash.restore", tier: .danger, appSince: "1.6.1",
                     note: "还原到桌面，重名加序号") { p in
            let path = BusParams.string(p, "path") ?? ""
            guard !path.isEmpty else { throw busFail("E_BAD_PARAMS", "缺少 path") }
            guard let item = TrashScan.list().first(where: { $0.path == path }) else {
                throw busFail("E_NOT_FOUND", "废纸篓里没有这个条目")
            }
            if let err = TrashScan.restore(item) {
                throw busFail("E_RESTORE_FAILED", err)
            }
            return ["restored": path]
        }

        bus.register(cap: "trash.purge", tier: .danger, appSince: "1.6.1",
                     note: "清空废纸篓，逐条写日志") { p in
            let paths = Set(BusParams.strings(p, "paths"))
            let all = TrashScan.list()
            let items = paths.isEmpty ? all : all.filter { paths.contains($0.path) }
            guard !items.isEmpty else { throw busFail("E_BAD_PARAMS", "没有可清空的条目") }
            let r = TrashScan.purge(items)
            return ["ok": r.ok, "freedBytes": r.freed]
        }

        // MARK: 更新校验

        bus.register(cap: "update.verify", tier: .public, appSince: "1.6.2",
                     note: "算 sha256 + 验 Ed25519 签名") { p in
            guard let file = BusParams.string(p, "file"), !file.isEmpty else {
                throw busFail("E_BAD_PARAMS", "缺少 file")
            }
            let sha = BusParams.string(p, "sha256") ?? ""
            let sig = BusParams.string(p, "sig") ?? ""
            let r = UpdateIntegrity.check(file: file, expectedSHA: sha, signature: sig)
            if !r.ok { throw busFail("E_VERIFY_FAILED", r.reason ?? "校验失败") }
            return ["ok": true, "sha256": sha]
        }
    }
}
