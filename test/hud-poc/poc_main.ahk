#Requires AutoHotkey v2.0
#SingleInstance Force

#Include core\DpiMonitorHelper.ahk
#Include core\FocusGuard.ahk
#Include core\Matcher.ahk
#Include core\BifrostAdapter.ahk
#Include core\PerfMetrics.ahk
#Include core\BlindTypingInput.ahk
#Include renderers\GdipLayeredRenderer.ahk

; 全局运行态（供回调、热键与退出清理共享）
g_metrics := ""
g_matcher := ""
g_adapter := ""
g_renderer := ""
g_blind := ""

OnExit(Cleanup)
StartPoc()

F8::ToggleTextHint()
F9::ToggleLiveMode()
F10::ExportReports()
F11::ToggleDemoMode()
^!q::SafeExit()

StartPoc() {
    global g_metrics, g_matcher, g_adapter, g_renderer, g_blind

    ; 1. 尽早启用 Per-Monitor V2 DPI 感知
    DpiMonitorHelper.EnablePerMonitorV2()

    ; 2. 解析 --demo 参数
    demo_mode := false
    for arg in A_Args {
        if (arg == "--demo")
            demo_mode := true
    }
    if (demo_mode)
        FocusGuard.demo_mode := true

    ; 3. 实例化核心组件
    g_metrics := PerfMetrics()
    g_matcher := Matcher()
    g_adapter := BifrostAdapter()
    g_renderer := GdipLayeredRenderer()

    ; 4. 记录启动内存基线
    g_metrics.SnapshotMemory("startup")

    ; 5. 启动盲打输入器
    g_blind := BlindTypingInput(g_matcher, g_renderer, OnExecute, OnRepeat, g_metrics, "CATAifAssemblyWkb", 2500)
    g_blind.Start()
    try g_blind.SetModeTag(g_adapter.GetModeTag())

    ; 6. 托盘提示 + 短闪状态卡片
    mode_label := demo_mode ? "演示模式（任意窗口）" : "严格 CATIA 模式"
    TrayTip("UCLC HUD POC 运行中 · " . mode_label . "`nF8 字体抗锯齿 · F9 模式 · F10 导出 · F11 演示 · Ctrl+Alt+Q 退出", "UCLC HUD POC", 1)
    g_blind.ShowStatusFlash("HUD POC 就绪 · F8 字体 · F9 模式 · F10 导出 · F11 演示 · ^!q 退出", 2600)
}

ToggleTextHint() {
    global g_renderer, g_blind
    try {
        res := g_renderer.ToggleTextHint()
        label := (res.hint == 2) ? "NoAA (SingleBitPerPixelGridFit)" : "CT (ClearTypeGridFit)"
        g_blind.ShowStatusFlash("文字渲染: " . label, 1200)
    } catch as e {
        g_blind.ShowStatusFlash("切换字体模式失败: " . e.Message, 2000)
    }
}

OnExecute(entry, hwnd) {
    global g_adapter, g_blind
    try {
        res := g_adapter.Execute(entry, hwnd)
        g_blind.ShowStatusFlash(res.msg, res.ok ? 1100 : 2000)
        return res
    } catch as e {
        g_blind.ShowStatusFlash("执行异常: " . e.Message, 2000)
        return { ok: false, code: -1, msg: e.Message }
    }
}

OnRepeat(hwnd) {
    global g_adapter, g_blind
    try {
        res := g_adapter.RepeatLast(hwnd)
        g_blind.ShowStatusFlash(res.msg, 900)
        return res
    } catch as e {
        g_blind.ShowStatusFlash("重复执行异常: " . e.Message, 2000)
        return { ok: false, code: -1, msg: e.Message }
    }
}

ToggleLiveMode() {
    global g_adapter, g_blind
    try {
        res := g_adapter.SetLiveMode(g_adapter.dry_run)
        g_blind.SetModeTag(g_adapter.GetModeTag())
        if (res.ok)
            g_blind.ShowStatusFlash("模式已切换: " . g_adapter.GetModeTag() . " · " . res.msg, 1400)
        else
            g_blind.ShowStatusFlash("模式切换失败: " . res.msg, 2000)
    } catch as e {
        g_blind.ShowStatusFlash("模式切换异常: " . e.Message, 2000)
    }
}

ExportReports() {
    global g_metrics, g_blind
    try {
        out_dir := A_ScriptDir . "\..\..\scratch\hud_poc"
        DirCreate(out_dir)
        perf_path := out_dir . "\perf_report.txt"
        focus_path := out_dir . "\focus_guard_v5.csv"

        g_metrics.ExportReport(perf_path)
        row_count := FocusGuard.ExportCsv(focus_path)
        sum := g_metrics.GetSummary()

        g_blind.ShowStatusFlash("已导出 perf + FocusGuard(" . row_count . " 行) · p95=" . Round(sum.render_p95, 1) . "us · focus_steal=" . sum.focus_steal_count, 2200)
    } catch as e {
        g_blind.ShowStatusFlash("导出失败: " . e.Message, 2000)
    }
}

ToggleDemoMode() {
    global g_blind
    try {
        FocusGuard.demo_mode := !FocusGuard.demo_mode
        if (FocusGuard.demo_mode)
            g_blind.ShowStatusFlash("FocusGuard: 演示模式（任意窗口可触发，非严格 CATIA）", 1900)
        else
            g_blind.ShowStatusFlash("FocusGuard: 严格 CATIA 模式（仅 CATIA 窗口触发）", 1900)
    } catch as e {
        g_blind.ShowStatusFlash("切换演示模式失败: " . e.Message, 2000)
    }
}

SafeExit() {
    ExitApp()
}

Cleanup(ExitReason, ExitCode) {
    global g_blind, g_adapter, g_renderer
    try {
        if (g_blind != "" && IsObject(g_blind))
            g_blind.Stop()
    } catch {
    }
    try {
        if (g_adapter != "" && IsObject(g_adapter))
            g_adapter.Destroy()
    } catch {
    }
    try {
        if (g_renderer != "" && IsObject(g_renderer))
            g_renderer.Destroy()
    } catch {
    }
    return 0
}
