# UCLC HUD POC

CATIA 命令输入 HUD 的概念验证目录：纯 AHK v2 + 系统 `gdiplus.dll` / `dwmapi.dll`（DWM 原生 Win11 `8 DIP` 圆角/阴影 + 双独立宿主窗口），零新增外部 DLL。

## 目录说明

```text
test/hud-poc/
├─ core/                         核心逻辑
│  ├─ DpiMonitorHelper.ahk        Per-Monitor V2 DPI 与工作区计算
│  ├─ FocusGuard.ahk              前台焦点守卫（严格 CATIA / 演示模式）
│  ├─ WorkbenchResolver.ahk       CATIA 工作台 ID 归一化与中文显示名
│  ├─ Matcher.ahk                 命令别名匹配（自动优先加载用户 commands.json）
│  ├─ BifrostAdapter.ahk          CATIA 执行适配（模拟 / 真实执行）
│  ├─ PerfMetrics.ahk             帧耗时与 GDI/USER 对象统计
│  └─ BlindTypingInput.ahk        盲打输入状态机
├─ renderers/
│  └─ GdipLayeredRenderer.ahk     双独立 DWM 圆角窗口 + 双 DIB BitBlt 渲染器
├─ poc_main.ahk                   主入口（托盘 + 热键）
├─ test_poc_headless.ahk          无头 CLI 自检（不需要 CATIA）
└─ README.md                      本文件
```

## 界面与行为

- **双独立窗口**：
  - **Window A（输入框胶囊）**：空闲 `50%` 不透明（alpha `128`），显示橙色 `>` 提示符、光标与输入缓冲，右侧显示当前工作台中文短名（如“装配设计”“零件设计”）；仅模拟态最右侧显示极小浅琥珀角标“模拟”，真实执行态不显示角标。单行错误/状态短闪卡片保持 `96%`（alpha `245`）高清晰度。
  - **Window B（候选列表面板）**：独立整窗半透明，空闲 `5%` 不透明（alpha `13`）。鼠标移入整个 HUD 联合包围盒（输入框 + `4px` 缝隙 + 列表，外扩 `4px`）后，**双窗按同一 `150ms` ease-out cubic 曲线同步升至 `96%`（alpha `245`）**；移出后同步回落至各自空闲值（输入框 `128`、列表 `13`）。两窗均保持鼠标穿透。
- **定位**：输入框锚定在光标附近；候选列表默认位于输入框下方，间距 `4 DIP`，贴近屏幕底边时仅列表上翻到输入框上方，输入框位置不动。
- **候选列表滚动**：匹配上限 `50` 条，视口固定最多显示 `8` 行；鼠标位于列表上时滚轮每次滚动 `1` 行（仅移动视口，不改当前高亮，首尾 clamp 不回绕）；`Tab` / `↑` / `↓` 移动高亮并自动滚动到可见。超过 `8` 条时右侧显示 `3 DIP` 圆角滚动指示条，底栏右侧显示当前序号/总数（如 `23/50`，动态测宽不截断）。
- **悬停跟随与单击执行**：鼠标在列表内实际移动时高亮跟随所在行；单击左键直接执行命中的候选行，点击底栏/留白仅吞掉点击不误触 CATIA 也不关闭列表。列表内 `WheelUp` / `WheelDown` / `LButton` 由 `HotIf` 严格拦截（列表外左键照常透传并收起），Window A 输入框保持 100% 鼠标穿透。
- **不自动消失**：输入缓冲不再有 TTL 自动清空；`Esc` / 点击列表外 / 切换窗口时清空。
- **提交结果**：成功执行后静默收起 HUD；失败时弹出口语化提示卡片，不再直接弹出工程师黑话。
- **命令库加载**：`Matcher` 自动优先加载用户真实 `commands.json`（`kind = "USER"`），缺失时回退仓库自带 `data/commands.example.json`（`kind = "EXAMPLE"`）；启动短闪会提示当前使用的命令库。

## 启动

在仓库根目录执行（按实际 AutoHotkey v2 安装路径调整）：

```powershell
# 严格 CATIA 模式：仅当 CATIA 窗口处于前台时响应
AutoHotkey64.exe test\hud-poc\poc_main.ahk

# 任意窗口预览模式（等价于 FocusGuard.demo_mode := true）
AutoHotkey64.exe test\hud-poc\poc_main.ahk --demo
```

启动后托盘会显示运行提示，并在鼠标附近短闪一张状态卡片。

## 快捷键

| 快捷键 | 功能 |
| --- | --- |
| `F7` | 在命令库工作台列表中循环切换手动工作台（演示/离线调试用），同步 HUD 工作台中文名并短闪提示 |
| `F8` | A/B 热切文字渲染模式：`NoAA`（`SingleBitPerPixelGridFit=2`） / `CT`（`ClearTypeGridFit=5`），用于字体对比 |
| `F9` | 切换模拟 / 真实执行模式，并同步 HUD 角标（模拟态显示“模拟”，真实态隐藏） |
| `F10` | 导出 `scratch/hud_poc/perf_report.txt` 与 `scratch/hud_poc/focus_guard_v5.csv`，短闪“已导出诊断报告（N 条记录）” |
| `F11` | 切换演示模式 / CATIA 模式（等价于 `FocusGuard.demo_mode`） |
| `Ctrl+Alt+Q` | 安全退出并释放全部 GDI+/窗口资源 |

## V5 FocusGuard 类名采集步骤

当前 `core/FocusGuard.ahk` 的严格模式规则：前台进程为 `cnext.exe` 且窗口标题含 `CATIA`，并排除 `#32770` 对话框以及 `edit` / `richedit*` / `combobox*` / `combolbox` 焦点控件；其余情况判定为视口可输入。

1. 启动 CATIA V5，切到需要验证的工作台，让视口获得焦点。
2. 打开 AutoHotkey 自带的 **Window Spy**（托盘图标右键菜单，或 AutoHotkey 安装目录下 `WindowSpy.ahk`）。
3. 鼠标悬停 CATIA 主窗口，记录 **ahk_class** 与 **ahk_exe**（应为 `cnext.exe`，标题含 `CATIA`）。
4. 依次点开 CATIA 的对话框与 Power-Input 输入框，在 Window Spy 中记录焦点控件类名（如 `#32770`、`Edit`、`ComboBox` 等），确认它们会触发 `DIALOG_32770` / `EDIT_CTRL` 拦截。
5. 若新版本 CATIA 出现未覆盖的类名，在 `core/FocusGuard.ahk` 的 `Evaluate` 规则中补充/调整拦截条件。
6. 以严格模式启动 `poc_main.ahk`，在 CATIA 视口输入验证 HUD 触发；切到记事本或 CATIA 对话框确认不触发。可用 `F10` 导出 `focus_guard_v5.csv` 核对 `fg_class` / `ctrl_class` / `reason` 采样记录。
7. 需要临时在任意窗口验证 UI 时，用 `F11` 切换演示模式或加 `--demo` 启动；验证完切回严格模式，勿将演示模式当作 CATIA 验收结论。

## 无头自检

不需要启动 CATIA，不会弹出 `MsgBox`，输出 UTF-8 结构化文本并自动退出：

```powershell
AutoHotkey64.exe test\hud-poc\test_poc_headless.ahk
```

检查内容：

- `WorkbenchResolver`：`PrtCfg` / `Assembly` / `CATShapeDesignWorkbench` / 未知工作台的归一化与中文显示名；
- `Matcher`：显式加载示例命令库的 7 项匹配/排序，`ResolveCommandsPath()` 返回 `path` 与 `kind`（`USER` / `EXAMPLE`）；
- `DpiMonitorHelper`：96dpi 正常与右下越界翻转、144dpi 1.5x 缩放；
- `BifrostAdapter`：模拟态 ASCII 静默成功、非 ASCII 返回“这条命令需要先迁移为 Command ID”，失败与模式切换提示语不含 `StartCommand` / `Fail-Fast` / `[LIVE]` / `[DRY]`；
- `GdipLayeredRenderer`：双窗独立性（`input_hwnd != list_hwnd`、输入框 alpha `128`、列表 `13/245`、DWM 圆角 `S_OK`）、Tab 快路径锚点锁定与输入框零重绘、底边仅列表上翻；预热后连续 200 帧渲染（交替查询与 `1.0/1.25/1.5` scale、每 50 帧切换字体，并穿插 `total=15` 滚动条路径），校验零焦点抢占、`delta_gdi <= 2`、`delta_user <= 2`，并打印双窗渲染计数与完整耗时/对象增量指标；
- `List Scroll / Hover / Click`：`total=15` 列表的滚轮滚动（不改高亮、输入框零重绘、边界 clamp）、`HitTestListItem` 绝对行号命中与底栏/列表外归零、`IsPointInList` 边界判定、`BlindTypingInput` 键盘 `ensure visible` 与滚轮/悬停状态机、单击执行与留白吞掉、匹配上限 `50` 断言。

退出码 `0` 表示全部通过，`1` 表示存在失败断言。

## 转正进 `Lib/` 的说明

- **零新增 DLL**：渲染器仅调用系统自带 `gdiplus.dll` 与 `user32/gdi32` API，不需要在 `deps.lock.json`、`THIRD_PARTY_NOTICES.md` 或打包脚本中增加任何二进制依赖。
- **模态审计**：`scripts/check_modal_audit.py` 默认排除 `test/` 目录；转正到 `Lib/` 后需保证零违规。渲染器的两个宿主窗口均通过 `class _HudLayeredHost extends Gui` 继承实例化（不直接写 `Gui(...)` 调用），因此不会被误判为二级弹窗；若后续新增其它窗口调用，仍需遵守 `+Owner` / `Opt("+Disabled")` / `Opt("-Disabled")` 规范，或按现有 `TOP_LEVEL_GUI_ALLOWLIST` 机制登记。
