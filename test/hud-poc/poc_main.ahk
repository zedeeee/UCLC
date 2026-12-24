#Requires AutoHotkey v2.0
#SingleInstance Force

#Include core\DpiMonitorHelper.ahk
#Include core\FocusGuard.ahk
#Include core\WorkbenchResolver.ahk
#Include core\Matcher.ahk
#Include core\BifrostAdapter.ahk
#Include core\PerfMetrics.ahk
#Include core\BlindTypingInput.ahk
#Include renderers\GdipLayeredRenderer.ahk

; 全局运行态（供回调、热键与退出清理共享）
g_metrics := ""
g_wb_resolver := ""
g_matcher := ""
g_adapter := ""
g_renderer := ""
g_blind := ""
g_manual_wb := "CATAfrGeneralWks"

OnExit(Cleanup)
StartPoc()

F7::CycleWorkbench()
F8::ToggleTextHint()
F9::ToggleLiveMode()
F10::ExportReports()
F11::ToggleDemoMode()
^!q::SafeExit()

StartPoc() {
    global g_metrics, g_wb_resolver, g_matcher, g_adapter, g_renderer, g_blind, g_manual_wb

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

    ; 3. 实例化核心组件（Matcher 自动优先加载用户真实 commands.json）
    g_metrics := PerfMetrics()
    g_wb_resolver := WorkbenchResolver()
    g_matcher := Matcher()
    g_adapter := BifrostAdapter()
    g_renderer := GdipLayeredRenderer()

    ; 4. 记录启动内存基线
    g_metrics.SnapshotMemory("startup")

    ; 5. 启动盲打输入器（不再传 TTL，不再硬编码装配工作台）
    g_manual_wb := "CATAfrGeneralWks"
    g_blind := BlindTypingInput(g_matcher, g_renderer, OnExecute, OnRepeat, g_metrics, "CATAfrGeneralWks", ResolveActiveWorkbench)
    g_blind.Start()
    try g_blind.SetModeTag(g_adapter.GetModeTag())
    try g_blind.SetActiveWorkbench("CATAfrGeneralWks", g_wb_resolver.GetDisplayName("CATAfrGeneralWks"))

    ; 6. 托盘提示 + 短闪状态卡片
    mode_label := demo_mode ? "演示模式" : "CATIA 模式"
    TrayTip("UCLC 命令框运行中 · " . mode_label . "`nF7 工作台 · F8 字体 · F9 模拟/真实 · F10 导出诊断 · F11 演示 · Ctrl+Alt+Q 退出", "UCLC HUD POC", 1)
    lib_label := (g_matcher.source_kind == "USER") ? "用户命令库" : "示例命令库"
    g_blind.ShowStatusFlash("命令框已就绪（" . lib_label . "）", 2200)
}

ResolveActiveWorkbench(fg_hwnd) {
    global g_adapter, g_wb_resolver, g_matcher, g_manual_wb
    if (FocusGuard.demo_mode) {
        wb := g_manual_wb
        return { id: wb, display: g_wb_resolver.GetDisplayName(wb) }
    }
    raw := ""
    try raw := g_adapter.GetActiveWorkbenchId(fg_hwnd)
    id := "CATAfrGeneralWks"
    if (raw != "") {
        try {
            resolved := g_wb_resolver.Resolve(raw, g_matcher.workbench_data)
            if (resolved != "")
                id := resolved
        }
    }
    return { id: id, display: g_wb_resolver.GetDisplayName(id) }
}

CycleWorkbench() {
    global g_matcher, g_wb_resolver, g_blind, g_manual_wb
    try {
        wbs := g_matcher.GetWorkbenches()
        if (wbs.Length == 0)
            return
        idx := 1
        for i, wb in wbs {
            if (wb == g_manual_wb) {
                idx := Mod(i, wbs.Length) + 1
                break
            }
        }
        g_manual_wb := wbs[idx]
        disp := g_wb_resolver.GetDisplayName(g_manual_wb)
        try g_blind.SetActiveWorkbench(g_manual_wb, disp)
        g_blind.ShowStatusFlash("已切换到 " . disp . " 工作台", 1400)
    } catch as e {
        g_blind.ShowStatusFlash("切换工作台失败：" . e.Message, 1800)
    }
}

ToggleTextHint() {
    global g_renderer, g_blind
    try {
        res := g_renderer.ToggleTextHint()
        label := (res.hint == 2) ? "无抗锯齿" : "清晰抗锯齿"
        g_blind.ShowStatusFlash("字体已切换：" . label, 1200)
    } catch as e {
        g_blind.ShowStatusFlash("切换字体失败：" . e.Message, 2000)
    }
}

OnExecute(entry, hwnd) {
    global g_adapter
    try {
        return g_adapter.Execute(entry, hwnd)
    } catch as e {
        return { ok: false, code: -1, silent: false, msg: "执行失败：" . e.Message }
    }
}

OnRepeat(hwnd) {
    global g_adapter
    try {
        return g_adapter.RepeatLast(hwnd)
    } catch as e {
        return { ok: false, code: -1, silent: false, msg: "重复执行失败：" . e.Message }
    }
}

ToggleLiveMode() {
    global g_adapter, g_blind
    try {
        res := g_adapter.SetLiveMode(g_adapter.dry_run)
        g_blind.SetModeTag(g_adapter.GetModeTag())
        if (res.ok) {
            if (g_adapter.dry_run)
                g_blind.ShowStatusFlash("已切回模拟模式", 1400)
            else
                g_blind.ShowStatusFlash("已切到真实执行", 1400)
        } else {
            g_blind.ShowStatusFlash("切换失败：" . res.msg, 2000)
        }
    } catch as e {
        g_blind.ShowStatusFlash("切换模式失败：" . e.Message, 2000)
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

        g_blind.ShowStatusFlash("已导出诊断报告（" . row_count . " 条记录）", 2200)
    } catch as e {
        g_blind.ShowStatusFlash("导出失败：" . e.Message, 2000)
    }
}

ToggleDemoMode() {
    global g_blind
    try {
        FocusGuard.demo_mode := !FocusGuard.demo_mode
        if (FocusGuard.demo_mode)
            g_blind.ShowStatusFlash("演示模式（任意窗口可用）", 1900)
        else
            g_blind.ShowStatusFlash("CATIA 模式（仅在 CATIA 中响应）", 1900)
    } catch as e {
        g_blind.ShowStatusFlash("切换演示模式失败：" . e.Message, 2000)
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
