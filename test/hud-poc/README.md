# UCLC HUD POC

CATIA 命令输入 HUD 的概念验证目录：纯 AHK v2 + 系统 `gdiplus.dll` / `dwmapi.dll`（DWM 原生 Win11 `8 DIP` 圆角/阴影 + 整窗半透明悬停渐变），零新增外部 DLL。

## 目录说明

```text
test/hud-poc/
├─ core/                         核心逻辑
│  ├─ DpiMonitorHelper.ahk        Per-Monitor V2 DPI 与工作区计算
│  ├─ FocusGuard.ahk              前台焦点守卫（严格 CATIA / 演示模式）
│  ├─ Matcher.ahk                 命令别名匹配
│  ├─ BifrostAdapter.ahk          CATIA 执行适配（DRY / LIVE）
│  ├─ PerfMetrics.ahk             帧耗时与 GDI/USER 对象统计
│  └─ BlindTypingInput.ahk        盲打输入状态机
├─ renderers/
│  └─ GdipLayeredRenderer.ahk     GDI+ DIB BitBlt + LWA_ALPHA 悬停半透明 + DWM 原生圆角渲染器
├─ poc_main.ahk                   主入口（托盘 + 热键）
├─ test_poc_headless.ahk          无头 CLI 自检（不需要 CATIA）
└─ README.md                      本文件
```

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
| `F8` | A/B 热切文字渲染模式：`NoAA`（`SingleBitPerPixelGridFit=2`，无抗锯齿） / `CT`（`ClearTypeGridFit=5`） |
| `F9` | 切换 `Dry-run` / `Bifrost Live` 执行模式，并同步 HUD 徽章 |
| `F10` | 导出 `scratch/hud_poc/perf_report.txt` 与 `scratch/hud_poc/focus_guard_v5.csv`，短闪提示行数与 `p95` / `focus_steal_count` |
| `F11` | 切换 `FocusGuard.demo_mode`（演示模式 / 严格 CATIA 模式） |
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

- `Matcher`：示例命令库加载、`f`/`gz`/`m`/`hdr`/`a`/空查询的匹配与排序；
- `DpiMonitorHelper`：96dpi 正常与右下越界翻转、144dpi 1.5x 缩放；
- `GdipLayeredRenderer`：预热后连续 200 帧渲染（交替查询与 `1.0/1.25/1.5` scale），校验零焦点抢占、`delta_gdi <= 2`、`delta_user <= 2`，并打印完整耗时/对象增量指标。

退出码 `0` 表示全部通过，`1` 表示存在失败断言。

## 转正进 `Lib/` 的说明

- **零新增 DLL**：渲染器仅调用系统自带 `gdiplus.dll` 与 `user32/gdi32` API，不需要在 `deps.lock.json`、`THIRD_PARTY_NOTICES.md` 或打包脚本中增加任何二进制依赖。
- **模态审计**：`scripts/check_modal_audit.py` 默认排除 `test/` 目录；转正到 `Lib/` 后需保证零违规。渲染器宿主窗口已通过 `class _HudLayeredHost extends Gui` 继承实例化（不直接写 `Gui(...)` 调用），因此不会被误判为二级弹窗；若后续新增其它窗口调用，仍需遵守 `+Owner` / `Opt("+Disabled")` / `Opt("-Disabled")` 规范，或按现有 `TOP_LEVEL_GUI_ALLOWLIST` 机制登记。
