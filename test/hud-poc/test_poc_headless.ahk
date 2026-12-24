#Requires AutoHotkey v2.0
#SingleInstance Force

#Include core\DpiMonitorHelper.ahk
#Include core\Matcher.ahk
#Include core\PerfMetrics.ahk
#Include renderers\GdipLayeredRenderer.ahk

; 无头 CLI 自检：不依赖 CATIA，不弹任何模态窗口。
; 输出 UTF-8 结构化文本；有失败断言时退出码为 1。

g_errors := []
g_passed := 0

_out(text) {
    FileAppend(text . "`n", "*", "UTF-8")
}

_check(cond, label, detail := "") {
    global g_errors, g_passed
    line := label . (detail != "" ? " | " . detail : "")
    if (cond) {
        g_passed++
        _out("[PASS] " . line)
    } else {
        g_errors.Push(line)
        _out("[FAIL] " . line)
    }
}

_CountOf(x) {
    if (x is Array)
        return x.Length
    if (x is Map)
        return x.Count
    if (x is Object) {
        if x.HasProp("Count")
            return x.Count
        if x.HasProp("Length")
            return x.Length
        cnt := 0
        for _ in x.OwnProps()
            cnt++
        return cnt
    }
    return 0
}

_SafeMatch(matcher, query) {
    if (matcher == "" || !IsObject(matcher))
        return []
    res := matcher.Match(query)
    return (res is Array) ? res : []
}

TestMatcher() {
    _out("=== [1] Matcher ===")
    cmd_path := A_ScriptDir . "\..\..\data\commands.example.json"
    _check(FileExist(cmd_path) != "", "Matcher: 示例命令库存在", cmd_path)

    m := ""
    try {
        m := Matcher(cmd_path)
    } catch as e {
        _check(false, "Matcher: Load", e.Message . " @ " . e.File . ":" . e.Line . " what=" . e.What)
        return ""
    }

    wb_count := _CountOf(m.GetWorkbenches())
    _check(wb_count >= 5, "Matcher: wb_count >= 5", "wb_count=" . wb_count)

    ; "f": 首项应为 F，且 FX 排在 F 之后
    items_f := _SafeMatch(m, "f")
    f_first_ok := (items_f.Length >= 1 && items_f[1].alias == "F")
    fx_idx := 0
    for i, it in items_f {
        if (it.alias == "FX") {
            fx_idx := i
            break
        }
    }
    first_alias := (items_f.Length >= 1) ? items_f[1].alias : ""
    _check(f_first_ok && fx_idx > 1, "Matcher: 'f' 首项 F 且优于 FX", "len=" . items_f.Length . ", first=" . first_alias . ", fx_idx=" . fx_idx)

    ; "gz": 通用工作台合并命中 CATAfrIsoViewHdr
    items_gz := _SafeMatch(m, "gz")
    found_gz := false
    for it in items_gz {
        if (it.cmd_id == "CATAfrIsoViewHdr") {
            found_gz := true
            break
        }
    }
    _check(found_gz, "Matcher: 'gz' 命中 CATAfrIsoViewHdr", "len=" . items_gz.Length)

    ; "m": 命中中文命令 测量间距，且 is_ascii=false
    items_m := _SafeMatch(m, "m")
    found_m := false
    m_is_ascii := true
    for it in items_m {
        if (it.desc == "测量间距") {
            found_m := true
            m_is_ascii := it.is_ascii
            break
        }
    }
    _check(found_m && m_is_ascii == false, "Matcher: 'm' 命中 测量间距 且 is_ascii=false", "found=" . found_m . ", is_ascii=" . m_is_ascii)

    ; 结果数不超过 max_results=8
    items_hdr := _SafeMatch(m, "hdr")
    items_a := _SafeMatch(m, "a")
    _check(items_hdr.Length <= 8 && items_a.Length <= 8, "Matcher: 'hdr'/'a' 返回 <= 8", "hdr=" . items_hdr.Length . ", a=" . items_a.Length)

    ; 空查询返回 0
    items_empty := _SafeMatch(m, "")
    _check(items_empty.Length == 0, "Matcher: 空查询返回 0", "len=" . items_empty.Length)

    return m
}

TestDpi() {
    _out("=== [2] DpiMonitorHelper ===")
    wa96 := { left: 0, top: 0, right: 1920, bottom: 1080, dpi: 96, scale: 1.0 }
    r1 := DpiMonitorHelper.ComputeHudRect(100, 100, 400, 300, 16, 20, wa96)
    _check(!r1.flipped_x && !r1.flipped_y, "Dpi: 正常位置不翻转", "flipped_x=" . r1.flipped_x . ", flipped_y=" . r1.flipped_y)
    _check(r1.x >= wa96.left && r1.y >= wa96.top && r1.x + r1.w <= wa96.right && r1.y + r1.h <= wa96.bottom,
        "Dpi: 正常位置在边界内", "rect=" . r1.x . "," . r1.y . "," . r1.w . "," . r1.h)
    _check(Abs(r1.w - 400) <= 1 && Abs(r1.h - 300) <= 1, "Dpi: 96dpi 宽高为 1x", "w=" . r1.w . ", h=" . r1.h)

    r2 := DpiMonitorHelper.ComputeHudRect(1910, 1070, 400, 300, 16, 20, wa96)
    _check(r2.flipped_x && r2.flipped_y, "Dpi: 右下越界双向翻转", "flipped_x=" . r2.flipped_x . ", flipped_y=" . r2.flipped_y)
    _check(r2.x >= wa96.left && r2.y >= wa96.top && r2.x + r2.w <= wa96.right && r2.y + r2.h <= wa96.bottom,
        "Dpi: 翻转后不超边界", "rect=" . r2.x . "," . r2.y . "," . r2.w . "," . r2.h)

    wa144 := { left: 0, top: 0, right: 2880, bottom: 1620, dpi: 144, scale: 1.5 }
    r3 := DpiMonitorHelper.ComputeHudRect(100, 100, 400, 300, 16, 20, wa144)
    _check(Abs(r3.w - 600) <= 1 && Abs(r3.h - 450) <= 1, "Dpi: 144dpi 宽高按 1.5x 缩放", "w=" . r3.w . ", h=" . r3.h . ", scale=" . r3.scale)
}

_MakeRenderState(query, items, selected, mode_tag, scale) {
    return {
        buffer: query,
        items: items,
        selected_index: selected,
        status_text: "",
        mode_tag: mode_tag,
        active_wb: "CATAifAssemblyWkb",
        scale: scale
    }
}

TestRenderer(matcher) {
    _out("=== [3] GdipLayeredRenderer ===")
    DpiMonitorHelper.EnablePerMonitorV2()

    renderer := ""
    metrics := ""
    destroyed := false
    try {
        renderer := GdipLayeredRenderer()
        meta := renderer.GetMeta()
        _check(meta.name == "GDI+ DWM-Rounded", "Renderer: GetMeta().name", meta.name)
        _check(meta.dwm_corner_hr == 0, "Renderer: DWM DWMWCP_ROUND == S_OK", "hr=" . Format("0x{:08X}", meta.dwm_corner_hr & 0xFFFFFFFF))
        _check(meta.alpha_idle == 140 && meta.alpha_hover == 245, "Renderer: alpha 55%/96%", "idle=" . meta.alpha_idle . ", hover=" . meta.alpha_hover)

        metrics := PerfMetrics()

        ; 预热 5 次，避免首次字体/GDI 初始化噪点
        warm_queries := ["f", "fx", "m", "ze", "f"]
        for q in warm_queries {
            items := _SafeMatch(matcher, q)
            renderer.Render(_MakeRenderState(q, items, 0, "DRY", 1.0))
        }

        metrics.SnapshotMemory("before")

        queries := ["f", "fx", "m", "ze"]
        scales := [1.0, 1.25, 1.5]
        mode_tags := ["DRY", "LIVE"]
        fg_changed := 0

        Loop 200 {
            idx := A_Index
            if (Mod(idx, 50) == 0)
                renderer.ToggleTextHint()
            q := queries[Mod(idx - 1, queries.Length) + 1]
            sc := scales[Mod(idx - 1, scales.Length) + 1]
            tag := mode_tags[Mod(idx - 1, mode_tags.Length) + 1]

            mt0 := metrics.BeginTick()
            items := _SafeMatch(matcher, q)
            match_us := metrics.ElapsedUs(mt0)

            state := _MakeRenderState(q, items, 0, tag, sc)
            fg_before := DllCall("GetForegroundWindow", "Ptr")
            rt0 := metrics.BeginTick()
            renderer.Render(state)
            render_us := metrics.ElapsedUs(rt0)
            fg_after := DllCall("GetForegroundWindow", "Ptr")

            if (fg_after != fg_before)
                fg_changed++
            metrics.RecordFrame(match_us, render_us, fg_before, fg_after)
        }

        metrics.SnapshotMemory("after_200")
        renderer.Hide()
        renderer.Destroy()
        destroyed := true

        sum := metrics.GetSummary()
        _out("[METRIC] count=" . sum.count . " render_p50=" . Round(sum.render_p50, 2) . "us render_p95=" . Round(sum.render_p95, 2) . "us render_max=" . Round(sum.render_max, 2) . "us delta_gdi=" . sum.delta_gdi . " delta_user=" . sum.delta_user . " delta_ws_kb=" . sum.delta_ws_kb)
        _out("[METRIC] match_p50=" . Round(sum.match_p50, 2) . "us match_p95=" . Round(sum.match_p95, 2) . "us focus_steal_count=" . sum.focus_steal_count)

        _check(sum.count == 200, "Renderer: 采样帧数 == 200", "count=" . sum.count)
        _check(sum.focus_steal_count == 0 && fg_changed == 0, "Renderer: 零焦点抢占", "focus_steal_count=" . sum.focus_steal_count . ", fg_changed=" . fg_changed)
        _check(sum.delta_gdi <= 2, "Renderer: delta_gdi <= 2", "delta_gdi=" . sum.delta_gdi)
        _check(sum.delta_user <= 2, "Renderer: delta_user <= 2", "delta_user=" . sum.delta_user)
    } catch as e {
        _check(false, "Renderer: 200 次渲染流程", e.Message . " @ " . e.File . ":" . e.Line . " what=" . e.What)
    } finally {
        if (!destroyed && renderer != "" && IsObject(renderer)) {
            try renderer.Hide()
            try renderer.Destroy()
        }
    }
}

main() {
    _out("[INFO] UCLC HUD POC headless self-test")
    matcher := TestMatcher()
    TestDpi()
    TestRenderer(matcher)

    _out("[SUMMARY] PASS=" . g_passed . " FAIL=" . g_errors.Length)
    if (g_errors.Length > 0) {
        for err in g_errors
            _out("[ERROR] " . err)
    }
    ExitApp(g_errors.Length ? 1 : 0)
}

main()
