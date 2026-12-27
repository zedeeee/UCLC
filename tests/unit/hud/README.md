# UCLC HUD 无头回归套件

CATIA 命令输入 HUD 已转正迁入 `Lib/HUD/` 并接入 UCLC 主工程（`com_bifrost` 模式 + 设置「集成 -> 6. HUD」）。原 `test/hud-poc/poc_main.ahk` 及重复的 PoC 模块（`BifrostAdapter` / `WorkbenchResolver` / `Matcher` / `FocusGuard` / `core\DpiMonitorHelper` / `core\BlindTypingInput` / `renderers\GdipLayeredRenderer`）已移除。

本目录仅保留直接测试生产代码 `Lib/UCLC_Core.ahk` 与 `Lib/HUD/*` 的无头回归套件：

```text
tests/unit/hud/
├─ core/PerfMetrics.ahk      帧耗时与 GDI/USER 对象统计（x86/x64 兼容）
├─ test_poc_headless.ahk     无头 CLI 回归自检（不需要 CATIA）
└─ README.md                 本文件
```

## 校验与无头自检

在仓库根目录执行（按实际 AutoHotkey v2 安装路径调整）：

```powershell
# 语法校验
AutoHotkey64.exe /validate /ErrorStdOut UCLC.ahk

# 无头回归自检（不弹 MsgBox，输出 UTF-8 [PASS]/[FAIL]/[INFO]/[METRIC]，退出码 0/1）
AutoHotkey64.exe tests\unit\hud\test_poc_headless.ahk
```

## 覆盖项

- `TestWorkbench`：`data\workbench_mapping.json` 加载、`ResolveComWorkbenchId` 归一化、`GetWbShortName` 中文显示名与前缀裁剪兜底；
- `TestCommandIndex`：`commands.example.json` 构建 HUD 索引、`MatchHud` 排序/非 ASCII/上限/去重、`NormalizeHudConfig` 边界 clamp、`IsHudActive` 模式判定；
- `TestDpi`：96 DPI 正常/越界双向翻转、144 DPI 1.5x 缩放；
- `TestFocusGuard`：`HudFocusGuard.Evaluate` 的 `NOT_CATIA` / `DIALOG` / `EDIT_CTRL` / `VIEWPORT_OK` 四条路径；
- `TestRenderer`：双窗独立性、默认外观与 `ApplyAppearance` 热更新、Win10/Win11 DWM 兼容、Tab 快路径锚点锁定与输入框零重绘、底边仅列表上翻、预热后 200 帧稳定性（查询/缩放/15 项滚动条/`SetTextHint` 2/5 轮换，零焦点抢占、`delta_gdi <= 2`、`delta_user <= 2`）、GDI+ 引用计数；
- `TestListScrollAndClick`：15 项滚动边界 clamp、`HitTestListItem`、`IsPointInList`、`SetHoverForTest` 悬停渐变、`BlindTypingInput` ensure visible/滚轮/悬停/单击执行/留白吞点击、匹配上限 50 与重匹配复位、失败短闪锚点保留。
