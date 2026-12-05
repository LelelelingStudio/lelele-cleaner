# 了了了清理工具 · Lelele Cleaner

好看、透明、可还原的 macOS 清理工具，来自 **了了了岭工作室 (Leleleling Studio)**。

> 下载页：https://cleaner.leleleling.site/
> 直接下载：`downloads/LeleleCleaner-1.6.3.dmg`（约 8.0 MB，macOS 12+）

![icon](assets/icon-256.png)

## 功能

- **存储地图**：整个磁盘用嵌套矩形表示，面积 = 占用；点方块钻进去，层级 1–8 可调，右键在访达中显示。
- **内容查重**：大小相同或相差 ≤0.5 KB 的文件，比对头尾 64 KB（不看文件名）；同名项目仅在体积一致时列出。
- **可清理项扫描**：用户缓存、应用残留、大文件，按「安全 / 注意 / 谨慎」分级，默认只勾安全项。
- **进程与内存**：本应用占用 + 内存 Top 12，扫描随时可取消。
- **命令行 `lclean`**：`overview / scan / tree / dupes / names / big / types / clean / procs`，与界面共用同一套引擎。
- **系统设置页**：机型 / 芯片 / 内存 / 序列号 / 磁盘型号 / 电池 / 运行时长，12 个系统设置面板一键直达。
- **应用内升级**：左下角「可以升级」→ 下载 DMG → 替换 /Applications → 重启；检查走 GitHub Releases，无需后端。
- **分类筛选**：按风险等级、大小段（如 100–500 MB）或自定义区间筛选，并可一键选中筛选结果。
- **中英双语**：默认跟随系统，非中文回退英文；支持手动切换。
- **本机计算**：扫描与统计全在本机，不建账号、不上传文件清单、无第三方统计；清理先移入 `废纸篓/deleted by LeleleCleaner/`。
- **联网只有四处**（隐私承诺逐条列出）：
  1. App 内「小了」面板：点了才加载 `cleaner.leleleling.site/xiaole.html`，对话发到 `back-xiaole.leleleling.site`，并附带磁盘总量与剩余空间；
  2. 更新检查：`update.json`、`changelog.json`、GitHub Releases API，只读版本信息；
  3. 网速测试：点了才请求 `speed.cloudflare.com/__down`；
  4. 「小了」在未给城市时按 IP 估位置：`ipwho.is`。
- **删除快照不可还原**：`tmutil deletelocalsnapshots` 删除的本地快照无法恢复，界面上单独二次确认。

## 安装

1. 下载 DMG，把 App 拖进「应用程序」。
2. 若提示「应用已损坏 / 不完整，移到废纸篓」，那不是文件坏了，是 Gatekeeper 隔离标记：
   系统设置 → 隐私与安全性 → 在「安全性」里点「仍要打开」；或直接执行
   ```bash
   xattr -dr com.apple.quarantine "/Applications/LeleleCleaner.app"
   ```

## 从源码构建

需要 macOS 12+ 与 Xcode 命令行工具（Swift 6+）。

```bash
./build.sh              # 编译 App + 内置 CLI
./Tools/build_dmg.sh    # 生成带自定义窗口的 DMG
```

## 许可与署名

本项目采用 **AGPL-3.0**，并附加必须保留出品署名的要求：

- 任何分发、修改、或作为网络服务提供，都必须保留 `NOTICE` 与 `LICENSE`，以及界面上的「了了了岭工作室 / Leleleling Studio」署名；
- 不得闭源分发本软件或其衍生作品；
- 修改版需注明「基于 了了了岭工作室 的 了了了清理工具 修改」。

详见 [NOTICE](NOTICE) 与 [LICENSE](LICENSE)。

© 2026 了了了岭工作室 · Leleleling Studio

## Star History

<a href="https://www.star-history.com/?repos=lelelelingstudio%2Flelele-cleaner&type=date&legend=top-left">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/chart?repos=lelelelingstudio/lelele-cleaner&type=date&theme=dark&legend=top-left" />
  <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/chart?repos=lelelelingstudio/lelele-cleaner&type=date&legend=top-left" />
  <img alt="Star History Chart" src="https://api.star-history.com/chart?repos=lelelelingstudio/lelele-cleaner&type=date&legend=top-left" />
</picture>
</a>
