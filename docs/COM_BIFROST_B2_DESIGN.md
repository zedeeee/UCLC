# UCLC 全 COM（Bifrost）纯 B2 架构分析与改造设计

> 状态：设计共识已锁定（待实机验证 4 个边界项后施工）
> 基准分支：`v3-dev`（`b70281f`）
> 当前分支：`feat/com-bifrost-analysis`（worktree：`D:/git/worktrees/UCLC/com-bifrost-analysis`）
> 范围说明：**已剔除方案 B1**（保留 Power-Input 收别名、仅替换输出端 `StartCommand`）。本文仅针对 **`com_bifrost` 走纯 B2（输入端与输出端双双脱离 Power-Input）**。

---

## 1. 核心结论

将执行端从 `ControlSetText("c:...") + PostMessageW(VK_RETURN)` 替换为 `app.StartCommand(id)`，**本身并不能消除 Power-Input 识别**——此前仍需定位 `msctls_statusbar321` 的 `Edit` 控件，是因为 UCLC 把 Power-Input 当成了**别名输入缓冲前端**。

在剔除方案 B1 后，唯一自洽的架构结论是：

- **`com_bifrost` 模式**：输入端改为「全局无焦按键缓冲 + 光标附近轻量 HUD + 实时候选列表」，输出端直走 `app.StartCommand(id)`，工作台识别补齐为全量 `GetWorkbenchId()` 映射，非 ASCII 命令名强制迁移为纯 ASCII `CommandHeader` ID。运行期**零接触 Power-Input、零 `SendEnter`、零 `PhysicalHotkeyRouter`、零 `WebBrowser` 回退**。
- **`legacy` / `com_standard` 模式**：维持现有 Power-Input 链路不动（作为零依赖兼容与 ROT 单实例降级兜底），通过**模块级硬隔离**与 B2 彻底切开，禁止在热路径继续堆砌 `if (IsComMode())`。

---

## 2. 已锁定的设计决策基线

| # | 决策点 | 已锁定结论 |
| :--- | :--- | :--- |
| D1 | 引擎模式共存策略 | 保留 `legacy` / `com_standard` / `com_bifrost` 三模式共存，**仅 `com_bifrost` 走纯 B2** |
| D2 | 别名输入前端形态 | 全局无焦按键缓冲 + 光标附近轻量 HUD + 实时候选列表（类似 AutoCAD 动态输入） |
| D3 | 非 ASCII 命令名 | 强制纯 ASCII `CommandHeader` ID；提供旧中文命令名一次性自动迁移映射 |
| D4 | 失败与降级边界 | **严格隔离（Fail-Fast）**：`com_bifrost` 未配置 / DLL 缺失 / 握手失败 / `GetWorkbenchId()` 未命中时仅气泡提示或回退 `CATAfrGeneralWks`，**绝不静默降级 Power-Input 或读取 `WebBrowser`** |
| D5 | 编辑框防吞字守卫 | 极轻量焦点守卫：仅当焦点不在 `Edit`/`RichEdit`/`ComboBox` 且不在 CATIA 弹窗内时拦截盲打 |
| D6 | 字符集与控制键语义 | 仅纯字母 `A-Z`（含 `Shift+A-Z`，大小写不敏感）进缓冲；数字、符号、`c:`、坐标原样透传。缓冲非空：`Space`/`Enter` 发射，`Backspace`/`Esc` 编辑/清空，`Tab`/上下键选候选；缓冲为空：`Space` 触发 Repeat，`Enter` 原样透传；切窗/点击鼠标/闲置 **2.5s** 自动清空缓冲 |
| D7 | HUD 位置与候选交互 | 光标附近轻量 HUD + 实时候选列表；`Enter`/`Space` 执行首项或当前高亮项，`Tab`/上下键切换候选 |
| D8 | `AutoIME` 策略 | 依赖 VK/SC 层钩子免疫中文 IME：`com_bifrost` 下默认关闭 CATIA 主窗口级 `AutoIME` 强切英文（保留开关供 `legacy`/`com_standard` 或用户自选） |
| D9 | 热键修饰键与连击路由 | `com_bifrost` 下**彻底旁路** `PhysicalHotkeyRouter`、`strip_active_modifiers_unidirectional`、`15ms` `QS_INPUT` 排空与 `AttachThreadInput`；原生 `Hotkey -> StartCommand`。仅在实机测出松 `Alt` 误激活菜单栏时补最小 `{vk07}` mask |
| D10 | 候选匹配与发射时机 | 仅检索当前工作台 + `CATAfrGeneralWks`；别名前缀匹配（大小写不敏感）优先，支持 `desc`/命令 ID 子串兜底；**始终等 `Space`/`Enter` 确认发射**（防止 `F` 抢跑 `FX`） |
| D11 | 代码隔离粒度 | **模块级硬隔离**：新增独立 B2 模块（`BlindTypingInput` / `CommandPaletteHUD` / `BifrostDispatcher`），顶层按 `CATIA_Engine_Mode` 路由 |
| D12 | GSD `Hdr` 纠偏主路径 | 全量 `data/command-id/*.txt` 静态字典预校准 + `StartCommand` 异常 `try/catch` 自动翻转 `Hdr` 后缀重试；`"超级输入消息"` 弹窗轮询降级为待实机确认项 |
| D13 | 本阶段交付 | 产出本设计文档，暂不改动业务源码 |

> 注（D10 关键工程约束）：纯 `A-Z` 盲打经 VK/SC 钩子拦截时不经过中文 IME，**无法直接键入汉字**。因此“中文 `desc` 子串兜底”实际生效范围需要预构建拼音首字母索引（如 `"测量间距" -> "cljj"`），或一期仅支持 ASCII 别名/命令 ID 子串兜底并预留 `search_keys` 扩展字段；不得在设计或 UI 文案中误导用户“可直接打中文搜索”。

---

## 3. 架构总览（硬隔离双通道）

```mermaid
flowchart TD
    Startup["UCLCApp.Run()"] --> Router{"AppSettings.CATIA_Engine_Mode"}

    Router -- "legacy / com_standard" --> LegacyMod["LegacyPowerInputEngine (原链路保留)"]
    LegacyMod --> LegacyIn["CATIAWindow Power-Input 识别 + Space::"]
    LegacyMod --> LegacyHK["PhysicalHotkeyRouter + 单向修饰键剥离 + 15ms排空"]
    LegacyMod --> LegacyOut["c:命令写入 + PostMessageW(VK_RETURN) / com_standard ROT"]
    LegacyMod --> LegacyIME["AutoIME 主窗口强切英文"]

    Router -- "com_bifrost" --> BifrostMod["BifrostEngine B2 (零 Power-Input)"]
    BifrostMod --> FocusGuard["FocusGuard (排除 Edit/RichEdit/ComboBox/弹窗)"]
    BifrostMod --> BlindIn["BlindTypingInput (VK/SC A-Z + Shift+A-Z, 2.5s TTL)"]
    BifrostMod --> NativeHK["Native Hotkey (零剥离 / 零排空 / 优先级高于盲打)"]
    BlindIn --> HUD["CommandPaletteHUD (光标跟随 + 实时候选)"]
    HUD --> Dispatcher["BifrostDispatcher"]
    NativeHK --> Dispatcher
    Dispatcher --> WbResolver["WorkbenchResolver (全量 GetWorkbenchId 映射)"]
    Dispatcher --> CmdResolver["HeaderResolver (纯 ASCII ID + GSD 全量字典)"]
    Dispatcher --> Connector["CATIAConnector (Bifrost STA 按 PID 隔离)"]
    Connector --> StartCmd["app.StartCommand(headerId)"]
    StartCmd -- "成功 (==1)" --> Callback["执行关联 callback (若有)"]
    StartCmd -- "异常 (==-1) / 未就绪 (==0)" --> FailFast["Fail-Fast 气泡提示 + 阻断 callback"]
```

---

## 4. 现存代码耦合点与 5 个待修硬伤

以下问题均在 `v3-dev`（`b70281f`）源码中实锤存在：

1. **空框 `Space` 重复仍强依赖 Power-Input 句柄**
   - 位置：[UCLC.ahk](file:///D:/git/UCLC/UCLC.ahk#L232-L236)
   - 问题：即使处于 `com_bifrost`，`Space::` 入口仍先校验 `CATIAWindow.get_power_input_edit_hwnd()`。CATalyst B27 `basug_C2/basugat0601.htm` 明确 Power-Input 是 P2 选项；若用户未启用 P2 或隐藏状态栏，空框按 `Space` 重复命令直接失效退化为空格。
2. **工作台识别失败未清框导致脏字符粘连（仅影响 `legacy`/`com_standard`，B2 天然消除）**
   - 位置：[Lib/UCLC_Core.ahk](file:///D:/git/UCLC/Lib/UCLC_Core.ahk#L2115-L2117) 与 [L2156-L2159](file:///D:/git/UCLC/Lib/UCLC_Core.ahk#L2156-L2159)
   - 问题：`com_status != 0` 后手动清框了，但更早的 `match_current_workbench` 失败 `return` 时未清框。
3. **`com_status == 1` 后仍轮询 `"超级输入消息"` 弹窗，且热键模式下传空句柄**
   - 位置：[Lib/UCLC_Core.ahk](file:///D:/git/UCLC/Lib/UCLC_Core.ahk#L1929-L1999)、[L2185-L2187](file:///D:/git/UCLC/Lib/UCLC_Core.ahk#L2185-L2187)、[L2204](file:///D:/git/UCLC/Lib/UCLC_Core.ahk#L2204)
   - 问题：热键路径 `power_input_hwnd := 0`，却在 `StartCommand` 成功后仍挂 `async_check_hdr`；若触发 `handle_hdr_error` 后 `retry_com == 0`，会撞上 `0` 句柄/误调 `ControlFocus`。
4. **`com_status == -1`（`StartCommand` 已抛异常）时仍无条件执行 `callback`**
   - 位置：[Lib/UCLC_Core.ahk](file:///D:/git/UCLC/Lib/UCLC_Core.ahk#L2164-L2198)
   - 问题：命令未拉起，`quick_manipulation` / `cat_auto_graph_tree_reorder` 等 `callback` 仍会白等 5 秒 `WinWait`。
5. **两处尚未迁移的硬编码 Power-Input / GUI 耦合**
   - `Utilities.export_workshop_exposition()`（[Lib/UCLC_Core.ahk](file:///D:/git/UCLC/Lib/UCLC_Core.ahk#L2218-L2237)）：硬编码 `ControlSetText("c:Workshop Exposition")` + `safe_send_enter`。本地 [CATAfrGeneralWks.txt](file:///D:/git/UCLC/data/command-id/CATAfrGeneralWks.txt#L540-L541) 与 CATalyst `CATFrameHeader.CATAfrWksExpositionHdr` 均确认可用标准 ID `CATAfrWksExpositionHdr`。
   - `AppSettings.com_wb_id_map`（[Lib/UCLC_Core.ahk](file:///D:/git/UCLC/Lib/UCLC_Core.ahk#L281-L291)）：仅手写 **9 条**映射；而 `data/command-id/` 有 **92** 个工作台导出文件、`data/workbench_mapping.json` 有 **177** 个键（其中 **80** 个含简体中文，且 92 个 txt 全部存在于 `workbench_mapping.json` 中，缺失 `0`）。未命中这 9 条时，`match_current_workbench`（[Lib/UCLC_Core.ahk](file:///D:/git/UCLC/Lib/UCLC_Core.ahk#L2015-L2045)）在 `com_bifrost` 下会静默回退 `ControlGetHwnd("WebBrowser", "A")`，工具栏未吸附即报 `ERROR_NOT_DOCKED`。
   - 示例配置 [data/commands.example.json](file:///D:/git/UCLC/data/commands.example.json#L42)：存在唯一非 ASCII 命令 `"command": "测量间距"`，触发 `_is_ascii_command_id()` 返回 `0` 强制降级。CATalyst B27 headers 与本地 [CATAfrGeneralWks.txt](file:///D:/git/UCLC/data/command-id/CATAfrGeneralWks.txt#L1622) 已确认存在标准英文 Header（`MeasureBetween` / `CATMeasureBetweenHdr` / `CATAifAsmSpaceMeasureBetweenHdr`）。

---

## 5. 输入方式切换带来的操作逻辑全维度变化

| 维度 | 旧链路（`legacy` / Power-Input） | 纯 B2（`com_bifrost`） |
| :--- | :--- | :--- |
| 命令输入位置 | 依赖状态栏右下角 `msctls_statusbar321` -> `Edit` | 无焦 VK/SC 按键缓冲 + 光标附近轻量 HUD |
| CATIA 环境前置条件 | 需 P2 许可启用 Power-Input、状态栏可见、工作台工具栏吸附 | **全部解除**（仅需 64 位 AHK + `Bifrost64.dll` + 目标参数） |
| 焦点与编辑保护 | 判断焦点是否等于 Power-Input 句柄 | 通用 `FocusGuard`：排除 `Edit`/`RichEdit`/`ComboBox` 与 `#32770` 等弹窗 |
| 原生数值/查询输入 | 与 Power-Input 文本框同槽，易被 `Space`/`~Esc` 踩踏 | 数字、`=`、`,`、`.`、`-`、`:`、`c:` 在缓冲为空时零拦截原样透传给 CATIA |
| 热键修饰键处理 | `strip_active_modifiers_unidirectional` + `15ms` 排空 + `AttachThreadInput` 抹零 `afKeyState` | 零剥离、零排空、零 `AttachThreadInput`（待实机验证松 `Alt` 菜单行为） |
| 修饰键连击路由 | `PhysicalHotkeyRouter`（基于 `GetKeyState("P")` 补救逻辑键已剥离） | 彻底旁路，直接使用 Windows 原生 `Hotkey("!Q", ...)` |
| `Space` 键语义 | 需兼职：透传 / 空框 Repeat / 提交别名 / 找句柄 | 焦点守卫外：缓冲非空=发射；缓冲为空=直发 Repeat；编辑框/弹窗内=透传 |
| `Enter` 键语义 | 作为 `PostMessageW(VK_RETURN)` 被脚本合成注入 | 缓冲为空原样透传给 CATIA；缓冲非空发射当前选中/首项候选 |
| `Esc` 键语义 | `~Esc` 调 `ControlSetText("", power_input_hwnd)` | 缓冲非空拦截清空缓冲并隐藏 HUD；缓冲为空原样透传取消当前 CATIA 命令 |
| 中文输入法 (`AutoIME`) | 切进 CATIA 强切英文，打断中文注释/重命名，5s 后可能误报 | 默认不对 CATIA 主窗口强切英文；VK/SC 钩子直接免疫中文 IME |
| 非 ASCII 命令 | 降级写 `c:测量间距` + 回车 | 禁止；通过迁移表统一转为 ASCII `CommandHeader` ID |
| GSD `Hdr` 纠偏 | 异步轮询 `"超级输入消息"` 模态框并关闭重试 | 全量 `data/command-id/*.txt`（92 文件 / 9860 ID / 6743 `Hdr`）预校准 + 异常翻转重试 |
| `callback` 触发条件 | 无论 `StartCommand` 是否抛异常都执行 | 仅在 `start_command == 1` 时执行；`0`/`-1` 直接阻断并气泡报错 |
| 多实例隔离 | `com_standard` 仅首注册实例走 COM，其余降级 | 按 HWND/PID 走 Bifrost STA 代理严格隔离，零串台、零降级 |

---

## 6. 纯 B2 模块设计规格

建议新增目录 `Lib/BifrostEngine/`（由主入口按模式 `#Include` 或统一导出），严禁单文件继续膨胀。所有新模块遵守 4 空格缩进、UTF-8、零全局污染、`OnExit`/切换模式/挂起时显式释放全部 Hotkey/Timer/GUI 句柄。

### 6.1 `FocusGuard`（`Lib/BifrostEngine/FocusGuard.ahk`）
- 职责：极轻量判定当前前台是否允许进入盲打拦截。
- 放行条件（任一命中即**不拦截**，原样透传按键）：
  1. 前台窗口不属于 `GroupCATIA`；
  2. 前台存在活跃 CATIA 模态/交互弹窗（复用 `CATIAInstance.is_catia_dialog_context()`，不碰 Power-Input）；
  3. `ControlGetFocus("A")` 命中编辑/输入类控件：`Edit`、`RichEdit*`、`ComboBox`、`ComboLBox`（大小写不敏感匹配前缀/精确类名；若 `ControlGetFocus` 失败且主窗为视口类，默认视为视口允许拦截；实机需补测 CATIA 自绘公式/树节点重命名窗口类名）。
- 性能约束：仅在按键按下瞬间查一次焦点控件类名，零轮询、零控件树枚举。

### 6.2 `BlindTypingInput`（`Lib/BifrostEngine/BlindTypingInput.ahk`）
- 状态机：`IDLE` <-> `BUFFERING`（纯内存字段：`buffer`、`selected_idx`、`matches`、`last_tick`、`target_hwnd`）。
- 键位绑定（`HotIf` 限定：`AppSettings.CATIA_Engine_Mode == "com_bifrost" && WinActive("ahk_group GroupCATIA") && FocusGuard.CanCaptureBlindInput()`）：
  - **字符捕获**：`a-z` 与 `+a-z`（无 Ctrl/Alt/Win）。`commands.json` 显式注册的 `hotkeys` **优先级高于盲打**（例如若用户绑了 `+Q`，不进缓冲直接执行热键）。
  - **缓冲控制**（仅 `BUFFERING` 态拦截，即 `HotIf` 追加 `BlindTypingInput.IsBuffering()`）：
    - `Space` / `Enter`：发射当前高亮项（默认第 1 项），清空并退出 `BUFFERING`；
    - `Backspace`：删末字符；删空自动回到 `IDLE` 并隐藏 HUD；
    - `Esc`：清空并回到 `IDLE`（不透传，避免误取消正在进行的 CATIA 命令）；
    - `Tab` / `Down` / `Up`：在候选列表中循环移动高亮索引。
  - **空缓冲特殊键**：
    - `Space`（`IDLE` 且 `FocusGuard` 放行）：直发 Repeat（`EmptySpaceMode == "ctrl_y"` 时发 `^y`，否则调 `BifrostDispatcher.RepeatLastCommand(hwnd)`）；
    - `Enter`（`IDLE`）：不拦截，原样透传；
    - 数字 `0-9`、`.`、`,`、`=`、`-`、`:`、`/` 等符号：不拦截，原样透传（保护坐标/尺寸/`c:` 原生查询）。
- 自动清空守卫（防脏缓冲）：
  - 闲置 **2.5s**（单次重置 `SetTimer(..., -2500)`，严禁常驻高频轮询）；
  - 鼠标左/右键点击（`~*LButton`、`~*RButton` 仅在 `BUFFERING` 态激活）；
  - 前台窗口切换（复用 `WinEventHook` 回调通知 `BlindTypingInput.Clear()`）。
- 资源释放：`Stop()` / `OnExit` 统一关闭 TTL Timer、解绑动态 Hotkey、调用 `HUD.Destroy()`。

### 6.3 `CommandPaletteHUD`（`Lib/BifrostEngine/CommandPaletteHUD.ahk`）
- 窗口属性：无标题栏、置顶、`+ToolWindow +E0x08000000`（`WS_EX_NOACTIVATE`，**绝对禁止抢占 CATIA 焦点**），`-DPIScale` 按当前显示器 DPI 自适应或基于鼠标所在屏幕工作区裁剪防止越界。
- 定位：跟随光标右下偏移（如 `+16, +20`），若超出当前显示器工作区则自动翻转到光标左/上方。
- 视觉内容：
  - 顶部输入回显条（大号等宽字符显示当前 `buffer`，右侧显示当前识别到的工作台短名）；
  - 下方候选列表（最多显示 6~8 条，避免遮挡视口）：`[别名]  命令中文 desc  (HeaderID)`，高亮当前选中项。
- 性能优化：单实例 GUI 句柄复用，`Show("NoActivate ...")` / `Hide()` 切换，严禁每次击键销毁重建 GUI。

### 6.4 `BifrostDispatcher`（`Lib/BifrostEngine/BifrostDispatcher.ahk`）
- 统一入口：
  - `ExecuteEntry(cmd_entry, target_hwnd)`（来自 HUD 选择或原生 Hotkey）
  - `RepeatLastCommand(target_hwnd)`（来自空缓冲 `Space`）
  - `ExportWorkshopExposition(target_hwnd)`（替换 `Utilities.export_workshop_exposition` 的 Power-Input 硬编码）
- 严格执行链路（**零 Power-Input 回退**）：
  1. `hwnd -> pid` 校验（严格按触发时 `target_hwnd`，防切窗串台）；
  2. `wb := WorkbenchResolver.Resolve(app, workbench_list)`：调 `app.GetWorkbenchId()` -> 查全量映射表 -> 命中返回；未命中记录 `COM_FLOW` 日志并回退 `"CATAfrGeneralWks"`，**绝不读取 `WebBrowser` 工具栏**；
  3. `cmd_id := HeaderResolver.Resolve(original_id, wb)`：
     - 非 ASCII -> 直接 Fail-Fast 气泡提示“检测到未迁移的中文命令名，请在设置中完成迁移”，阻断发射与 `callback`；
     - ASCII -> 若 `wb` 属于已知存在 `Hdr` 差异的工作台，优先用全量 `data/command-id/*.txt` 字典做精确匹配预校准；
  4. 调用 `CATIAConnector.start_command(target_hwnd, cmd_id, true, 0, "com_bifrost")`：
     - 返回 `1` -> 仅此时执行关联 `callback`；
     - 返回 `-1` 且符合 `Hdr` 翻转条件 -> 仅当实机验证确认异常可区分时自动翻转 `Hdr` 重试 1 次（重试成功则缓存映射）；否则气泡提示错误并阻断 `callback`；
     - 返回 `0`（未配置/DLL 缺失/握手失败/冷却）-> Fail-Fast 气泡提示 `CATIAConnector.get_last_error("com_bifrost")`，阻断 `callback`，**绝不降级 Power-Input**。

### 6.5 `HeaderResolver` & `CommandMigration`
- **全量字典预加载**：把当前 `AppSettings.LoadStaticHeaderDictionaries()`（仅读 `CATAfrGeneralWks.txt` 和 `CATShapeDesignWorkbenchWkb.txt`）扩展为按需或启动索引全部 `data/command-id/*.txt`（92 文件，共 9860 条 `Id` 定义、6743 条以 `Hdr` 结尾），建立 `workbench_id -> Map(lower_id => exact_id)`。
- **一次性中文命令迁移**：
  - 范围：扫描 `commands.json`（含 `data/commands.example.json`）中的非 ASCII `command` 字段（当前示例库仅 `"测量间距"` -> 待确认统一选用 `CATAifAsmSpaceMeasureBetweenHdr` 还是通用 `MeasureBetween`）；
  - 策略：提供内置映射表（支持按工作台区分）+ GUI/启动提示确认后原子写入 `commands.json`（先备份 `.bak`）；未映射的自定义中文命令保留原值并在设置界面标红提示手动绑定 `CommandHeader` ID。

### 6.6 `WorkbenchResolver`
- 现状：`AppSettings.com_wb_id_map` 仅手写 9 条映射，远少于 `data/command-id/` 的 92 个和 `data/workbench_mapping.json` 的 177 个。
- 方案：
  1. 维持现有 9 条别名（`PrtCfg` -> `CATPcfPartWkb` 等 `GetWorkbenchId()` 特有短名）；
  2. 直接命中 `workbench_mapping.json`（177 键已 100% 覆盖 92 个命令导出文件）的原生 ID 无需转换；
  3. 实机运行一次采集脚本（遍历常用工作台记录 `app.GetWorkbenchId()` 真实返回值）补齐 `data/com_wb_id_map.json`，替换核心代码中的硬编码 Map。

### 6.7 `Matcher`（候选检索）
- 检索范围：当前工作台命令表 + `CATAfrGeneralWks`（同工作台条目优先去重）。
- 排序优先级：
  1. 别名**精确匹配**（大小写不敏感）；
  2. 别名**前缀匹配**（按别名长度升序，短别名优先，如输 `F` 时 `F` 排在 `FX` 前）；
  3. ASCII 命令 ID 子串匹配（或预生成的 `pinyin_initials` 拼音首字母前缀匹配——二期可选）；
  4. 同优先级下按用户常用频次/原配置顺序稳定排序。
- 候选上限：HUD 最多渲染 8 条。

### 6.8 `AppSettings` / `WinEventHook` / `UCLC.ahk` 顶层路由改造
- `WinEventHook.OnWinEvent`：仅当 `AppSettings.CATIA_Engine_Mode != "com_bifrost"` 时触发默认 `AutoIME` 主窗口强切英文（若用户显式开启了针对 `com_bifrost` 的 `ForceAutoIME`，才允许覆盖）；窗口切换时若 `BlindTypingInput.IsBuffering()` 则立即 `Clear()`。
- `UCLCApp.Run()`：
  - 若为 `com_bifrost`：挂载 `BlindTypingInput` + 原生 `Hotkey -> BifrostDispatcher`，**不注册** `PhysicalHotkeyRouter`，**不挂载** `UCLC.ahk` 中的旧 `Space::` / `~Esc::` Power-Input 逻辑；
  - 若为 `legacy` / `com_standard`：保持现有注册路径零改动。
- **保留的全仓共用能力**（与 Power-Input 无关，不可删）：
  - `FeatureMatcher` / `WinEventHook`（`GroupCATIA` 归类）
  - `CatiaMButton` 对话框确认/预览（`!MButton` / `+MButton`）
  - `KeyboardController.heal_sticky_state` / `on_key_up` / `watchdog_check`（服务于全局其他热键与跨窗失焦防粘滞）
  - `EventFlightRecorder` 时序黑匣子（新增 `BLIND_IN` 日志类别）
- **配置切换生效机制**：在设置 GUI 切换引擎模式后，保持现有提示重载（或封装统一的 `SwitchEngineMode` 先 `Stop()` 旧引擎再 `Start()` 新引擎，防止热键与 GUI 句柄泄漏）。

---

## 7. 迁出与裁剪边界清单

| 现有组件 | `legacy` / `com_standard` | `com_bifrost`（纯 B2） |
| :--- | :--- | :--- |
| `CATIAWindow.get_power_input_edit_hwnd` | 保留 | **零调用** |
| `CATIAWindow.is_focus_in_other_edit` | 保留 | **替换**为 `FocusGuard` |
| `KeyboardController.strip_active_modifiers_unidirectional` | 保留 | **零调用**（待实机确认 `{vk07}` 是否需要） |
| `KeyboardController.send_enter_direct_zero_global` / `scheme_b` | 保留 | **零调用** |
| `PhysicalHotkeyRouter` | 保留 | **零注册** |
| `CATIAInstance.async_check_hdr` / `handle_hdr_error` | 保留 | **降级待验**（优先字典预校准 + 异常重试） |
| `CATIAInstance.submit_power_input_command` | 保留 | **零调用** |
| `Utilities.export_workshop_exposition` Power-Input 路径 | 保留 | **替换**为 `StartCommand("CATAfrWksExpositionHdr")` |
| `CommandEngine.match_current_workbench` `WebBrowser` 回退 | 保留 | **零调用**（未命中回退 `CATAfrGeneralWks`） |
| `AutoIME` 主窗口默认强切英文 | 保留 | **默认关闭** |
| `CATIAConnector._is_ascii_command_id` 降级逻辑 | `com_standard` 保留 | **改 Fail-Fast**，不再返回 `0` 触发降级 |
| `FeatureMatcher` / `GroupCATIA` / `CatiaMButton` | 保留 | **保留** |
| `KeyboardController.heal_sticky_state` / `watchdog_check` | 保留 | **保留** |

---

## 8. 改码前必须实机验证的 4 个边界项

| # | 验证项 | 实测方法 | 对设计的分叉影响 |
| :--- | :--- | :--- | :--- |
| V1 | `StartCommand` 传错 `Hdr` 后缀的真实行为 | 在 GSD 工作台对同一命令分别传带/不带 `Hdr` 调用 `app.StartCommand(...)`，观察 `HRESULT` 返回与是否弹窗 | 抛异常 -> 直接按 D12 异常翻转重试；静默失败或仍弹 `"超级输入消息"` -> 调整为静态全量字典强校验 / 剥离句柄后的轻量弹窗监听 |
| V2 | 逻辑 `Alt`/`Ctrl`/`Shift` 按住时调用 `app.StartCommand(id)` | 绑定 `!Q` / `^E` / `+R`，触发交互命令与普通命令，并观察松开 `Alt` 后菜单栏是否被聚焦 | 无副作用 -> 维持 D9 零剥离；松 `Alt` 激活菜单 -> 仅补 `{vk07}` mask（不剥离、不排空）；影响交互命令 -> 按命令粒度加可选修饰键处理 |
| V3 | Bifrost STA 下 `StartCommand` 调用交互式/模态命令 | 在 `com_bifrost` 下连续触发 `CATAifDirectManipulationHdr`（带 `quick_manipulation` `callback`）与 `CATPstReorderHdr`（带 `cat_auto_graph_tree_reorder`），记录耗时与是否超时（`default_timeout_ms = 1500`） | 正常返回且无阻塞 -> 沿用当前 STA 超时；阻塞直至对话框关闭或超时 -> 改异步派发或排查 Bifrost 线程消息泵策略 |
| V4 | `CATAfrRedoOrRepeatHdr` vs `RedoOrRepeat` | 本地 `CATAfrGeneralWks.txt:L6-L7` 记 `Id = CATAfrRedoOrRepeatHdr`、`DLL = RedoOrRepeat`，CATalyst 注册为 `CATFrameHeader.RedoOrRepeat`；在目标 CATIA 版本分别实测 `StartCommand` | 以实测稳定可重复触发的 ID 作为 `BifrostDispatcher.RepeatLastCommand` 默认值，必要时保留候选列表 |

> 附 V5（顺带核查）：实机确认 CATIA **结构树内联重命名**与**公式编辑器**的窗口/控件类名（确认 `ControlGetFocus("A")` 是否稳定返回 `Edit`/`RichEdit*` 而非自绘窗口），避免 `FocusGuard` 漏判吞字。

---

## 9. 施工阶段拆分与验收红线

### 阶段拆分
1. **阶段 0（验证与数据补齐）**：完成 V1~V5 实机采样；产出 `data/com_wb_id_map.json`（全常用工作台 `GetWorkbenchId()` 实测映射）；确认 `"测量间距"` 迁移目标 ID。
2. **阶段 1（无侵入新模块骨架）**：实现 `FocusGuard`、`CommandPaletteHUD`、`BlindTypingInput`、`WorkbenchResolver`、`HeaderResolver`、`BifrostDispatcher` 与 `CommandMigration`（含单元测试脚本校验匹配排序与迁移规则）。
3. **阶段 2（顶层路由接线与缺陷修复）**：在 `UCLCApp.Run()` 与 `WinEventHook` 接入引擎分流；修复 `callback` 在 `com_status == -1` 时的越界执行、`export_workshop_exposition` 硬编码及工作台识别失败清框遗漏。
4. **阶段 3（设置 GUI 同步与真机验收）**：在设置界面标注 `com_bifrost` 的无 Power-Input / `AutoIME` 默认策略差异与中文命令迁移入口；在多开 CATIA 真实环境中覆盖别名、热键、弹窗、中文注释、数值输入、模式切换与退出清理。

### 静态与安全红线
- 每次改动后必须通过：`AutoHotkey64.exe /validate /ErrorStdOut UCLC.ahk`（exit code `0`）。
- 必须通过：`python scripts/check_modal_audit.py`（exit code `0`），严禁新增任何模态 `MsgBox` 阻塞热键与按键释放链路。
- 业务功能与真实按键手感一律由用户在实机 CATIA 环境手动验收。
- 遵守 `UCLC` 分支规范：严禁 `git add .`，通过 `feat/*` / `fix/*` 以 `--no-ff -F <temp_file>` 合入 `v3-dev`。
