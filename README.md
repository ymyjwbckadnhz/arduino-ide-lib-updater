# Arduino IDE Lib Updater

> One-click Arduino library updates for Arduino IDE 2 on Windows: close the IDE,
> run the bundled `arduino-cli` with retries/timeouts, then reopen the IDE and
> report the result. Includes an optional WMIC compatibility shim for Windows 11
> 24H2+, where `wmic.exe` is no longer installed by default.

Windows-only · Arduino IDE 2.3.x · MIT

## 为什么需要它

Arduino IDE 2.x 的「全部安装 / Install All」批量更新有时会卡住：界面一直显示
“更新库中…”，后端其实已经空闲，只能关闭 IDE 再重开才能继续。这个插件把更新
流程改成了可靠的两阶段操作：

1. 插件关闭 Arduino IDE；
2. 独立的 PowerShell 助手在 **IDE 完全关闭后**调用 IDE 自带的 `arduino-cli`
   更新库（带重试、超时和日志）；
3. 更新完成后通过 `explorer.exe` 重新启动 IDE（等同于用户手动双击，避免新 IDE
   从旧 IDE 的插件进程上下文启动而卡在 `initialized_layout`）；
4. 插件加载后读取结果并弹出成功 / 失败通知。

插件**不修改** Arduino IDE 的安装文件，也不需要管理员权限。

## 功能

- 状态栏常驻按钮 **`更新库`**；命令面板命令
  `Arduino Lib Updater: 更新全部库（关闭 IDE → CLI → 重开）`。
- 确认框、保存全部编辑器、代理不可达警告。
- `arduino-cli lib update-index`（可选，最多 2 次尝试）。
- `arduino-cli lib upgrade`（默认最多 3 次，单次默认 300 秒超时）。
- 更新完成后自动重开 IDE；重开后显示结果通知和「打开日志」按钮。
- 启动看门狗：重开的 IDE 若在 60 秒内没有进入 `ready`（插件未激活、结果未被消费），
  助手会尝试关闭卡住的 IDE 并重开一次；仅当仍无法关闭时才强制结束卡住的 IDE。
- 可选 WMIC 兼容层，用于消除 Windows 11 24H2+ 关闭 IDE 时的
  `spawn wmic.exe ENOENT` 后端异常。
- 日志位于 `%LOCALAPPDATA%\ArduinoLibUpdater\`，保留最近 20 份更新日志。

## 安装

### 从 Release 安装

1. 从本仓库的 Releases 页面下载 `arduino-lib-updater-<version>.vsix`。
2. 把它复制到 `%USERPROFILE%\.arduinoIDE\plugins\`。
3. 重启 Arduino IDE。
4. 右下角出现 `更新库` 即表示加载成功；也可在命令面板搜索 `Arduino Lib Updater`。

如果 IDE 没有自动解包，也可以使用仓库里的安装脚本（会同时解包到
`%USERPROFILE%\.arduinoIDE\deployedPlugins\`）：

```powershell
# 在仓库根目录
.\scripts\install.ps1
```

### 从源码构建

要求：Windows 10/11、Node.js 18+、PowerShell 5.1+、Arduino IDE 2.3.x。

```powershell
npm install
npm run compile
npm run package
# 生成 arduino-lib-updater-<version>.vsix
npm run deploy
```

重启 Arduino IDE 即可加载。

## 使用

1. 先保存当前 Sketch（插件也会尝试 `saveAll`，但不要依赖它）。
2. 点击右下角 `更新库`，在弹窗中确认。
3. Arduino IDE 关闭，随后出现独立的更新控制台。
4. 等待更新完成；IDE 会自动重开并弹出结果通知。
5. 若失败，在通知里点「打开日志」，或查看
   `%LOCALAPPDATA%\ArduinoLibUpdater\update-*.log`。

> 更新期间不要手动关闭黑色控制台窗口；中断助手会导致 IDE 保持在关闭状态。
> 关闭 IDE 的流程不会强杀进程；只有启动看门狗判定 IDE 卡死且无法优雅关闭时，
> 才会强制结束卡住的 IDE 并重开一次。

### 设置

在 Arduino IDE 设置里搜索 `arduinoLibUpdater`，或编辑
`%USERPROFILE%\.arduinoIDE\settings.json`：

| 设置 | 默认 | 说明 |
|---|---|---|
| `arduinoLibUpdater.retries` | `3` | `lib upgrade` 最大尝试次数（1–6） |
| `arduinoLibUpdater.attemptTimeoutSec` | `300` | 每次尝试的超时时间（30–1800 秒） |
| `arduinoLibUpdater.updateIndexFirst` | `true` | 升级前先刷新库索引 |

## 原理

```
插件命令
  ├─ 确认、保存编辑器
  ├─ 启动隐藏的 launch-helper.ps1
  ├─ 启动器通过 Start-Process 打开独立的 PowerShell 助手（可见控制台），然后退出
  ├─ 等助手写入 ready 文件（已启动、预检查通过）
  └─ 返回；助手在 ready 后约 2 秒关闭 IDE
助手进程
  ├─ 等待 Arduino IDE 与 arduino-cli daemon 退出
  ├─ arduino-cli lib update-index（可重试）
  ├─ arduino-cli lib upgrade（超时 + 重试）
  ├─ 写结果 JSON，释放锁和 ready
  ├─ 通过 explorer.exe 启动 IDE（等同手动双击）
  ├─ 等插件激活并读取、删除结果文件（= UI ready；最多 60 秒）
  │    └─ 超时：关闭卡住的 IDE；必要时强制结束并重开一次
  └─ 确认 IDE ready 后退出
重开后的插件
  ├─ 激活时读取并删除 last-result.json
  └─ 弹出结果通知 + 「打开日志」
```

两个关键文件：

- `resources/launch-helper.ps1`：隐藏启动器，保证助手在 IDE 退出后继续运行，并把
  助手放到自己的可见控制台里。
- `resources/update-libs.ps1`：关闭等待、CLI 调用、重试/超时、就绪检测、重开 IDE。

更完整的实现说明见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

## 日志与故障排查

所有日志都在 `%LOCALAPPDATA%\ArduinoLibUpdater\`：

- `update-YYYYMMDD-HHMMSS.log`：每次更新的 CLI 输出和生命周期日志；
- `plugin.log`：插件启动、启动器、结果通知日志；
- `last-result.json`：最近一次结果（被插件消费后删除）。

常见问题、恢复步骤和日志采集方式见 [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)。

## WMIC 兼容层（可选）

Windows 11 24H2 起默认移除了 `%SystemRoot%\System32\wmic.exe`。Arduino IDE 2 的
Theia 后端在关闭时会调用 wmic 清理子进程，因此日志会出现：

```
Uncaught Exception: Error: spawn wmic.exe ENOENT
```

这通常不影响更新，但会造成后端异常/状态保存不稳定。`wmic-compat/` 提供了一个
只实现 Arduino IDE 所需三组查询的轻量 `wmic.exe`：

```powershell
.\wmic-compat\build.ps1
.\wmic-compat\test.ps1
.\wmic-compat\install.ps1 -AddToUserPath
# 重启 Arduino IDE；必要时重启 explorer.exe 或重新登录
```

卸载：

```powershell
.\wmic-compat\install.ps1 -Uninstall
```

详细说明、支持范围和安全性说明见 [wmic-compat/README.md](wmic-compat/README.md)。

## 仓库结构

```
src/                 插件 TypeScript 源码
resources/           启动器与更新助手（PowerShell）
scripts/             编译、打包、安装脚本
test/                自包含的 Node 测试（使用假的 IDE 环境）
wmic-compat/         WMIC 兼容层（C# 源码 + 构建/安装脚本）
docs/                架构、故障排查、开发文档
```

## 开发与测试

```powershell
npm install
npm run compile
npm test
npm run package
npm run deploy
```

`npm test` 会创建临时假 IDE 环境（`_test/`，已在 `.gitignore` 中忽略），不接触
真实用户配置、真实 Arduino IDE 或真实库。

WMIC 兼容层：

```powershell
npm run build:wmic
```

更多开发说明见 [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)。

## 已知限制

- 仅支持 Windows（助手依赖 Windows PowerShell 和 `arduino-cli.exe`）。
- 只更新「已安装库中有更新的全部库」，不支持选择单个库。
- 代理配置来自 `%USERPROFILE%\.arduinoIDE\arduino-cli.yaml`；Clash 等代理未启动时
  更新会失败。确认框会提前警告。
- 内置的「全部安装」按钮仍然是原来的行为；请使用 `更新库` 按钮。
- 插件是本地 VSIX 插件，不经过 Arduino 插件市场。

## 测试环境

已在 Windows 11 + Arduino IDE 2.3.11（Arduino CLI 1.6.0）上验证：
关闭 IDE → CLI 更新 → Explorer 重开 → UI 就绪 → 结果通知的完整链路。

## License

[MIT](LICENSE)

变更记录见 [CHANGELOG.md](CHANGELOG.md)。
