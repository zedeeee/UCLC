# Bifrost 多实例配置

`Bifrost（多实例）` 是 UCLC 中最强的 CATIA 通信模式：它按进程隔离每一个多开的 CATIA 实例，无闪框、强制通过 COM 识别工作台，并解锁 **命令盲打 HUD** 与 **CATIA 选边智能推荐**。

本页说明启用 Bifrost 的前置条件、参数配置步骤以及常见故障处理。若尚未确定是否应该使用 Bifrost，请先阅读 [三种连接模式](/features/connection-modes)。

## 前置条件

启用 Bifrost 前，请逐项确认：

| 前置项 | 要求 |
| --- | --- |
| 运行环境 | 64 位 Windows；使用脚本版或源码运行时，必须安装 **64 位 AutoHotkey v2**（`-exe.zip` 免装 AutoHotkey 的版本不受此限） |
| Bifrost 动态库 | `Lib\Bifrost\Bifrost64.dll` 必须存在且版本匹配 |
| 通信参数 | 已在设置中配置好 `BifrostModule` 与 `BifrostSymbol`（通过下方步骤获取） |

### 发行包与源码运行的差异

- **发行包（`-exe.zip` / `-ahk.zip`）**：已内置 `Lib/Bifrost/Bifrost64.dll`，开箱即用。
- **源码运行**：仓库不跟踪 `Bifrost64.dll`，`legacy` 与 `com_standard` 两种模式可直接运行；若要启用 `com_bifrost`，请在仓库根目录打开 PowerShell 运行：

```powershell
.\scripts\fetch-deps.ps1
```

该脚本会依据依赖锁定文件自动下载 `Bifrost64.dll` 并做双层 SHA-256 校验。

### 版本绑定警告

::: warning 严禁单独升级 `Bifrost.ahk` 或 `Bifrost64.dll`
仓库将 Bifrost 锁定在 **v0.2.2**（Apache-2.0 许可）。`Lib/Bifrost/Bifrost.ahk` 与 `Bifrost64.dll` 必须**成对升级**，**严禁单独替换其中之一**，否则会因接口不匹配导致连接失败或异常崩溃。请通过 `.\scripts\fetch-deps.ps1` 或升级 UCLC 整体版本来更新。
:::

## 配置步骤

1. 在托盘图标右键 → `设置...`，进入「设置 → 集成 → `5. CATIA 通信接口`」。
2. 在模式下拉框中选择 `Bifrost（多实例）`。
3. 点击旁边的 `配置参数...` 按钮，打开 Bifrost 参数配置窗口。
4. 在参数窗口内点击 `查找参数...`，启动内置的**只读参数扫描器**。
5. 扫描方式有两种，按界面提示选择其一：
   - **运行中的程序**：直接扫描当前正在运行的 CATIA 进程，适合已经打开 CATIA 的场景。
   - **本地文件夹 / ProgID**：扫描本机安装目录或已注册的 ProgID，适合未运行 CATIA 或需要离线查找模块的场景。
6. 等待扫描完成，查看候选模块列表。列表按**多实例常驻覆盖率**排序，并带有 `N/M 常驻` 与 `延迟` 标签：
   - **优先选择 `N/M 常驻` 的核心模块**（即进程启动后立即常驻加载的模块），这样无论 CATIA 是否已进入特定工作台，都能稳定建立连接。
   - **不建议选择标记为 `延迟` 的模块**：这类模块只有在特定功能被触发后才会加载，连接时可能尚未就绪。
7. 选中目标条目后点击 `测试选中项` 验证。**点击前请先保存当前 CATIA 文档**，测试过程可能对 CATIA 产生干扰，未保存的修改存在丢失风险。
8. 测试通过后确认参数，修改会立即自动落盘并热生效（无需点击额外保存按钮，也无需重启）。

![Bifrost 查找参数扫描结果窗口](/pic/manual/features/05-bifrost-pe-finder.png)

<!-- uclc-img-todo:start features/05-bifrost-pe-finder.png -->
::: info 待补截图（IMG-05 · `pic/manual/features/05-bifrost-pe-finder.png`）
`配置参数...` 窗口中点击 `查找参数...` 后的扫描结果列表截图，需体现 `N/M 常驻`、`延迟` 标签以及 `测试选中项` 按钮（注意打码个人路径）。补拍同名覆盖后运行 `python docs/scripts/clean-img-todos.py` 自动删除本框。
:::
<!-- uclc-img-todo:end features/05-bifrost-pe-finder.png -->

## 验证连接：`测试连接`

参数确认后，点击 `测试连接`。UCLC 会**逐个检查当前所有运行中的 `CNEXT.exe` 实例**，并显示每个实例的工作台与文档状态，或给出具体错误码。

- 若多开的所有实例都显示正常状态，说明 Bifrost 已按进程隔离接管全部实例。
- 若某个实例显示错误码，请对照下方故障处理。

![测试连接多实例检测结果](/pic/manual/features/06-bifrost-test-connection.png)

<!-- uclc-img-todo:start features/06-bifrost-test-connection.png -->
::: info 待补截图（IMG-06 · `pic/manual/features/06-bifrost-test-connection.png`）
`测试连接` 返回的多实例检测结果截图，展示多个 `CNEXT.exe` 实例各自的工作台/文档状态。补拍同名覆盖后运行 `python docs/scripts/clean-img-todos.py` 自动删除本框。
:::
<!-- uclc-img-todo:end features/06-bifrost-test-connection.png -->

## 自动回退机制

Bifrost 并非在所有情况下都会强行接管，以下两种场景会**自动退回 Power-Input 窗口通道**：

1. **握手失败**：与目标 CATIA 实例无法建立 Bifrost 握手时，自动回退，保证命令仍能通过 Power-Input 执行。
2. **中文命令**：Bifrost 仅支持 ASCII Command ID；执行中文命令名时会自动改走 Power-Input。

因此看到部分操作走了旧通道属于正常回退，不必担心影响使用。

## 故障处理：`0x8007007E`

`0x8007007E` 表示系统找不到指定模块，在 Bifrost 场景下通常是因为**选到了未加载或延迟加载的模块**。

处理方法：

1. 重新打开 `配置参数...` → `查找参数...`。
2. 在扫描结果中改选带 `N/M 常驻` 标签的**常驻核心模块**，避免选择 `延迟` 模块。
3. 点击 `测试选中项` 复测（记得先保存 CATIA 文档）。
4. 确认参数后再次点击 `测试连接` 确认。

若更换常驻模块后仍然报错，请确认 `Lib\Bifrost\Bifrost64.dll` 是否完整（源码运行请重新执行 `.\scripts\fetch-deps.ps1`），以及是否使用了 64 位运行环境。

## 延伸阅读

- [三种连接模式](/features/connection-modes)
- [命令盲打 HUD](/features/hud)
- [CATIA 选边智能推荐](/features/edge-advisor)
- [热点 FAQ](/troubleshooting/faq)
