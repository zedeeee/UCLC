#Requires AutoHotkey v2.0
#SingleInstance Force

#Include core\DpiMonitorHelper.ahk
#Include core\WorkbenchResolver.ahk
#Include core\Matcher.ahk
#Include core\BifrostAdapter.ahk
#Include core\PerfMetrics.ahk
#Include core\BlindTypingInput.ahk
#Include renderers\GdipLayeredRenderer.ahk

; 无头 CLI 自检：不依赖 CATIA，不弹任何模态窗口。
; 输出 UTF-8 结构化文本；有失败断言时退出码为 1。

class _MockMatcher {
    last_max := 0
    items := []
    __New(items) {
        this.items := items
    }
    Match(query, active_wb := "CATAfrGeneralWks", max_results := 8) {
        this.last_max := max_results
        return this.items
    }
}

class _ClickRecorder {
    hit := 0
    HitTestListItem(x, y) {
        return this.hit
    }
    Hide() {
    }
}

class _ExecuteRecorder {
    alias := ""
    OnExec(entry, hwnd) {
        this.alias := entry.alias
        return { ok: true, silent: true, msg: "" }
    }
}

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

_SafeMatch(matcher_obj, query) {
    if (matcher_obj == "" || !IsObject(matcher_obj))
        return []
    res := matcher_obj.Match(query, "CATAifAssemblyWkb", 8)
    return (res is Array) ? res : []
}

_HasForbidden(text, forbidden) {
    s := String(text)
    for w in forbidden {
        if InStr(s, w)
            return w
    }
    return ""
}

TestWorkbenchResolver() {
    _out("=== [1] WorkbenchResolver ===")
    resolver := ""
    try {
        resolver := WorkbenchResolver()
    } catch as e {
        _check(false, "WorkbenchResolver: Load", e.Message . " @ " . e.File . ":" . e.Line)
        return
    }
    cases := [
        { raw: "PrtCfg", id: "CATPcfPartWkb", disp: "零件设计" },
        { raw: "Assembly", id: "CATAifAssemblyWkb", disp: "装配设计" },
        { raw: "CATShapeDesignWorkbench", id: "CATShapeDesignWorkbenchWkb", disp: "创成式外形设计" },
        { raw: "UnknownXYZ", id: "CATAfrGeneralWks", disp: "通用" }
    ]
    for c in cases {
        id := ""
        disp := ""
        try {
            id := resolver.Resolve(c.raw)
            disp := resolver.GetDisplayName(id)
        } catch as e {
            _check(false, "WorkbenchResolver: " . c.raw, e.Message)
            continue
        }
        _check(id == c.id && disp == c.disp, "WorkbenchResolver: " . c.raw . " -> " . c.id . " / " . c.disp, "id=" . id . ", display=" . disp)
    }
}

TestMatcher() {
    _out("=== [2] Matcher ===")
    cmd_path := A_ScriptDir . "\..\..\data\commands.example.json"
    _check(FileExist(cmd_path) != "", "Matcher: 示例命令库存在", cmd_path)

    m := ""
    try {
        m := Matcher(cmd_path)
    } catch as e {
        _check(false, "Matcher: Load", e.Message . " @ " . e.File . ":" . e.Line . " what=" . e.What)
        return ""
    }

    try {
        rp := Matcher.ResolveCommandsPath()
        rp_ok := IsObject(rp) && rp.HasProp("path") && rp.HasProp("kind") && (rp.kind == "USER" || rp.kind == "EXAMPLE")
        rp_detail := ""
        if IsObject(rp) {
            if rp.HasProp("path")
                rp_detail .= "path=" . rp.path
            if rp.HasProp("kind")
                rp_detail .= " kind=" . rp.kind
        }
        _check(rp_ok, "Matcher: ResolveCommandsPath 返回 path/kind", rp_detail)
    } catch as e {
        _check(false, "Matcher: ResolveCommandsPath 调用", e.Message)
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
    _out("=== [3] DpiMonitorHelper ===")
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

TestBifrostAdapter() {
    _out("=== [4] BifrostAdapter ===")
    ad := ""
    try {
        ad := BifrostAdapter()
    } catch as e {
        _check(false, "BifrostAdapter: Load", e.Message . " @ " . e.File . ":" . e.Line)
        return
    }

    forbidden := ["StartCommand", "Fail-Fast", "[LIVE]", "[DRY]"]
    msgs := []

    try {
        _check(ad.dry_run == true, "BifrostAdapter: 默认 DRY", "dry_run=" . ad.dry_run)
        res_ascii := ad.Execute({ alias: "F", desc: "沿 指定 轴移动", cmd_id: "CATAifDirectManipulationHdr", is_ascii: true }, 0)
        ascii_ok := false
        try {
            ascii_ok := (res_ascii.ok == true && res_ascii.silent == true && res_ascii.msg == "")
        }
        _check(ascii_ok, "BifrostAdapter: DRY ASCII 静默成功", "ok=" . res_ascii.ok . ", silent=" . res_ascii.silent . ", msg=[" . res_ascii.msg . "]")
        msgs.Push({ label: "DRY ASCII", text: res_ascii.msg })

        res_cn := ad.Execute({ alias: "M", desc: "测量间距", cmd_id: "测量间距", is_ascii: false }, 0)
        _check(res_cn.ok == false && res_cn.msg == "这条命令需要先迁移为 Command ID",
            "BifrostAdapter: DRY 非 ASCII 人话提示", "ok=" . res_cn.ok . ", msg=[" . res_cn.msg . "]")
        msgs.Push({ label: "DRY 非 ASCII", text: res_cn.msg })
    } catch as e {
        _check(false, "BifrostAdapter: DRY Execute", e.Message . " @ " . e.File . ":" . e.Line)
    }

    try {
        sw_off := ad.SetLiveMode(false)
        if IsObject(sw_off) {
            msgs.Push({ label: "切回模拟", text: sw_off.msg })
            _check(sw_off.ok == true, "BifrostAdapter: SetLiveMode(false) ok", "msg=[" . sw_off.msg . "]")
        }
        sw_on := ad.SetLiveMode(true)
        if IsObject(sw_on) {
            msgs.Push({ label: "切到真实", text: sw_on.msg })
        }
        try {
            ad.SetLiveMode(false)
        }
    } catch as e {
        msgs.Push({ label: "切换异常", text: e.Message })
    }

    for m in msgs {
        bad := _HasForbidden(m.text, forbidden)
        _check(bad == "", "BifrostAdapter: 提示语无黑话 [" . m.label . "]", "msg=[" . m.text . "]" . (bad != "" ? " hit=" . bad : ""))
    }

    try {
        if IsObject(ad) && ad.HasProp("_bridge")
            ad.Destroy()
    } catch {
    }
}

_MakeRenderState(query, items, selected_idx, mode_tag, scale, scroll_offset := 0) {
    return {
        buffer: query,
        items: items,
        selected_idx: selected_idx,
        scroll_offset: scroll_offset,
        status_text: "",
        mode_tag: mode_tag,
        active_wb: "CATAifAssemblyWkb",
        wb_display: "装配设计",
        scale: scale,
        work_area: { left: 0, top: 0, right: 1920, bottom: 1080, dpi: 96, scale: 1.0 }
    }
}

_MakeItems15() {
    arr := []
    Loop 15 {
        i := A_Index
        arr.Push({ alias: "K" . i, desc: "测试命令 " . i, cmd_id: "Cmd" . i, is_ascii: true })
    }
    return arr
}

TestRenderer(matcher_obj) {
    _out("=== [5] GdipLayeredRenderer ===")
    DpiMonitorHelper.EnablePerMonitorV2()

    renderer := ""
    metrics := ""
    destroyed := false
    try {
        renderer := GdipLayeredRenderer()
        meta := renderer.GetMeta()
        _check(meta.name == "GDI+ DWM-Dual", "Renderer: GetMeta().name", meta.name)
        _check(meta.input_hwnd != 0 && meta.list_hwnd != 0 && meta.input_hwnd != meta.list_hwnd,
            "Renderer: 双独立窗口 hwnd", "input=" . meta.input_hwnd . ", list=" . meta.list_hwnd)
        _check(meta.input_alpha == 128, "Renderer: 输入框 alpha == 128", "input_alpha=" . meta.input_alpha)
        _check(meta.list_alpha_idle == 13 && meta.list_alpha_hover == 245,
            "Renderer: 列表 alpha 13/245", "idle=" . meta.list_alpha_idle . ", hover=" . meta.list_alpha_hover)
        _check(meta.dwm_corner_hr == 0, "Renderer: DWM DWMWCP_ROUND == S_OK", "hr=" . Format("0x{:08X}", meta.dwm_corner_hr & 0xFFFFFFFF))

        ; ---- Tab 锚点锁定测试 ----
        wa96 := { left: 0, top: 0, right: 1920, bottom: 1080, dpi: 96, scale: 1.0 }
        anchor200 := { x: 200, y: 200, work_area: wa96, scale: 1.0 }
        items_tab := _SafeMatch(matcher_obj, "f")
        if (items_tab.Length < 2) {
            items_tab := [
                { alias: "F", desc: "沿 指定 轴移动", cmd_id: "CATAifDirectManipulationHdr", is_ascii: true },
                { alias: "FX", desc: "沿 X 轴移动", cmd_id: "CATAifDirectManipulationHdr", is_ascii: true }
            ]
        }
        renderer.Render(_MakeRenderState("f", items_tab, 1, "DRY", 1.0), anchor200)
        rects0 := renderer.GetWindowRects()
        in_cnt0 := renderer.input_render_count
        li_cnt0 := renderer.list_render_count
        _check(rects0.input.visible && rects0.list.visible, "Renderer: Render 后双窗可见",
            "in_vis=" . rects0.input.visible . ", list_vis=" . rects0.list.visible)

        renderer.RenderListSelection(2)
        rects1 := renderer.GetWindowRects()
        _check(rects1.input.x == rects0.input.x && rects1.input.y == rects0.input.y && rects1.list.x == rects0.list.x && rects1.list.y == rects0.list.y,
            "Renderer: Tab 快路径锚点锁定",
            "in0=" . rects0.input.x . "," . rects0.input.y . " in1=" . rects1.input.x . "," . rects1.input.y . " li0=" . rects0.list.x . "," . rects0.list.y . " li1=" . rects1.list.x . "," . rects1.list.y)
        _check(renderer.input_render_count == in_cnt0, "Renderer: Tab 快路径输入框零重绘",
            "before=" . in_cnt0 . ", after=" . renderer.input_render_count)
        _check(renderer.list_render_count == li_cnt0 + 1, "Renderer: Tab 快路径列表仅重绘 1 次",
            "before=" . li_cnt0 . ", after=" . renderer.list_render_count)

        ; ---- 底边上翻测试 ----
        anchor_bottom := { x: 200, y: 1020, work_area: wa96, scale: 1.0 }
        renderer.Render(_MakeRenderState("f", items_tab, 1, "LIVE", 1.0), anchor_bottom)
        rects_flip := renderer.GetWindowRects()
        _check(rects_flip.input.y == 1020 && rects_flip.list.y < rects_flip.input.y && rects_flip.list.y >= 0,
            "Renderer: 底边仅列表上翻",
            "in_y=" . rects_flip.input.y . ", list_y=" . rects_flip.list.y . ", list_h=" . rects_flip.list.h)

        ; ---- 200 帧稳定性与零泄漏 ----
        metrics := PerfMetrics()
        warm_queries := ["f", "fx", "m", "ze", "f"]
        for q in warm_queries {
            items := _SafeMatch(matcher_obj, q)
            renderer.Render(_MakeRenderState(q, items, 1, "DRY", 1.0))
        }
        ; 预热滚动条轨道/滑块（常态与悬停色）画刷，避免计入后续 200 帧增量
        items15_warm := _MakeItems15()
        renderer.Render(_MakeRenderState("k", items15_warm, 1, "DRY", 1.0, 0))
        renderer._is_hovered := true
        renderer.Render(_MakeRenderState("k", items15_warm, 1, "DRY", 1.0, 3))
        renderer._is_hovered := false
        ; 确保滚动条三种颜色画刷已进入缓存，不计入 200 帧增量
        try renderer._Brush(0x387D7D99)
        try renderer._Brush(0xA85F6B8A)
        try renderer._Brush(0xD83566A6)

        metrics.SnapshotMemory("before")

        queries := ["f", "fx", "m", "ze"]
        scales := [1.0, 1.25, 1.5]
        mode_tags := ["DRY", "LIVE"]
        fg_changed := 0
        items15_stable := _MakeItems15()

        Loop 200 {
            idx := A_Index
            if (Mod(idx, 50) == 0)
                renderer.ToggleTextHint()
            q := queries[Mod(idx - 1, queries.Length) + 1]
            sc := scales[Mod(idx - 1, scales.Length) + 1]
            tag := mode_tags[Mod(idx - 1, mode_tags.Length) + 1]

            mt0 := metrics.BeginTick()
            if (Mod(idx, 2) == 0)
                items := items15_stable
            else
                items := _SafeMatch(matcher_obj, q)
            match_us := metrics.ElapsedUs(mt0)

            state := _MakeRenderState(q, items, 1, tag, sc, (Mod(idx, 2) == 0) ? Mod(idx - 1, 8) : 0)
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
        in_total := renderer.input_render_count
        li_total := renderer.list_render_count
        _out("[METRIC] render_counts input=" . in_total . " list=" . li_total)
        _check(in_total > 0 && li_total > 0, "Renderer: 双窗渲染计数 > 0", "input=" . in_total . ", list=" . li_total)

        renderer.Hide()
        rects_hidden := renderer.GetWindowRects()
        _check(!rects_hidden.input.visible && !rects_hidden.list.visible, "Renderer: Hide 双窗隐藏",
            "in_vis=" . rects_hidden.input.visible . ", list_vis=" . rects_hidden.list.visible)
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

TestListScrollAndClick() {
    _out("=== [6] List Scroll / Hover / Click ===")
    renderer := ""
    destroyed := false
    try {
        renderer := GdipLayeredRenderer()
        wa96 := { left: 0, top: 0, right: 1920, bottom: 1080, dpi: 96, scale: 1.0 }
        anchor200 := { x: 200, y: 200, work_area: wa96, scale: 1.0 }
        items15 := _MakeItems15()
        renderer.Render(_MakeRenderState("k", items15, 1, "DRY", 1.0, 0), anchor200)
        st := renderer._last_list_state
        _check(st.selected_idx == 1 && st.scroll_offset == 0,
            "ListScroll: 初始 selected=1 scroll=0", "sel=" . st.selected_idx . ", scroll=" . st.scroll_offset)

        ; 0) 双窗联合包围盒与同步透明度联动（空闲 128/13 <-> 悬停 245/245；状态卡 245）
        meta_init := renderer.GetMeta()
        _check(meta_init.input_cur_alpha == 128 && meta_init.list_cur_alpha == 13,
            "HudFade: 双窗空闲初态 128/13", "in=" . meta_init.input_cur_alpha . ", list=" . meta_init.list_cur_alpha)
        rects_u := renderer.GetWindowRects()
        gap_y := rects_u.input.y + rects_u.input.h + 2
        _check(renderer._IsPointInHudUnion(rects_u.input.x + 20, gap_y, 4) == true,
            "HudFade: 联合包围盒覆盖 4px 缝隙", "y=" . gap_y)
        _check(renderer._IsPointInHudUnion(rects_u.input.x - 50, rects_u.input.y, 4) == false,
            "HudFade: 联合包围盒排除外部", "x=" . (rects_u.input.x - 50))
        renderer._is_hovered := true
        renderer._StartFadeTo(true)
        renderer._anim_start_tick := A_TickCount - 75
        renderer._StepFade()
        _check(renderer._input_cur_alpha > 128 && renderer._input_cur_alpha < 245
            && renderer._cur_alpha > 13 && renderer._cur_alpha < 245,
            "HudFade: 悬停过渡中途双窗同步推进", "in=" . renderer._input_cur_alpha . ", list=" . renderer._cur_alpha)
        renderer._anim_start_tick := A_TickCount - 200
        renderer._StepFade()
        _check(renderer._input_cur_alpha == 245 && renderer._cur_alpha == 245 && !renderer._anim_timer_active,
            "HudFade: 悬停完成双窗统一 245 且停表", "in=" . renderer._input_cur_alpha . ", list=" . renderer._cur_alpha . ", anim=" . renderer._anim_timer_active)
        renderer._is_hovered := false
        renderer._StartFadeTo(false)
        renderer._anim_start_tick := A_TickCount - 200
        renderer._StepFade()
        _check(renderer._input_cur_alpha == 128 && renderer._cur_alpha == 13 && !renderer._anim_timer_active,
            "HudFade: 移出完成双窗回落 128/13 且停表", "in=" . renderer._input_cur_alpha . ", list=" . renderer._cur_alpha)
        renderer.RenderStatusOnly("无法连接到当前 CATIA 窗口", anchor200)
        _check(renderer._input_cur_alpha == 245,
            "HudFade: 错误/状态短闪保持 245 高清", "in=" . renderer._input_cur_alpha)
        renderer.Render(_MakeRenderState("k", items15, 1, "DRY", 1.0, 0), anchor200)
        st := renderer._last_list_state

        ; 1) 滚轮下滚 2 格：仅 scroll_offset 变，selected_idx 不变，输入框零重绘
        in_cnt0 := renderer.input_render_count
        li_cnt0 := renderer.list_render_count
        renderer.RenderListSelection(1, 2)
        _check(st.selected_idx == 1 && st.scroll_offset == 2,
            "ListScroll: RenderListSelection(1,2) 高亮不变 scroll=2", "sel=" . st.selected_idx . ", scroll=" . st.scroll_offset)
        _check(renderer.input_render_count == in_cnt0,
            "ListScroll: 滚轮快路径输入框零重绘", "before=" . in_cnt0 . ", after=" . renderer.input_render_count)
        _check(renderer.list_render_count == li_cnt0 + 1,
            "ListScroll: 滚轮快路径列表重绘 1 次", "before=" . li_cnt0 . ", after=" . renderer.list_render_count)

        ; 2) 越界 clamp
        renderer.RenderListSelection(1, 99)
        _check(st.scroll_offset == 7, "ListScroll: scroll=99 clamp 到 7", "scroll=" . st.scroll_offset)
        renderer.RenderListSelection(1, -5)
        _check(st.scroll_offset == 0, "ListScroll: scroll=-5 clamp 到 0", "scroll=" . st.scroll_offset)

        ; 3) HitTestListItem 精确命中
        renderer.RenderListSelection(1, 3)
        rects := renderer.GetWindowRects()
        hit_mid := renderer.HitTestListItem(rects.list.x + 50, rects.list.y + 2 + 23 + 10)
        _check(hit_mid == 5, "HitTestListItem: scroll=3 第 2 可见行 -> 5", "hit=" . hit_mid)
        hit_footer := renderer.HitTestListItem(rects.list.x + 50, rects.list.y + rects.list.h - 8)
        _check(hit_footer == 0, "HitTestListItem: 底栏区域 -> 0", "hit=" . hit_footer)
        hit_out := renderer.HitTestListItem(rects.list.x - 10, rects.list.y + 10)
        _check(hit_out == 0, "HitTestListItem: 列表外 -> 0", "hit=" . hit_out)

        ; 4) IsPointInList
        in_hit := renderer.IsPointInList(rects.list.x + 50, rects.list.y + 10)
        out_hit := renderer.IsPointInList(rects.list.x - 10, rects.list.y + 10)
        inp_hit := renderer.IsPointInList(rects.input.x + 10, rects.input.y + 10)
        _check(in_hit == true && out_hit == false && inp_hit == false,
            "IsPointInList: 列表内 true / 列表外与输入框内 false",
            "in=" . in_hit . ", out=" . out_hit . ", input=" . inp_hit)

        ; 5) BlindTypingInput 状态机：ensure visible / 滚轮不改 selected / 悬停保 scroll
        bt := BlindTypingInput("", renderer, "", "", "", "CATAfrGeneralWks", "", 0)
        bt.running := true
        bt.buffer := "k"
        bt.matches := items15
        bt.selected_idx := 1
        bt.scroll_offset := 0
        renderer.RenderListSelection(1, 0)
        Loop 9
            bt._MoveSelection(1)
        _check(bt.selected_idx == 10 && bt.scroll_offset == 2,
            "BlindTyping: 9 次移动 ensure visible -> sel=10 scroll=2",
            "sel=" . bt.selected_idx . ", scroll=" . bt.scroll_offset)
        _check(st.selected_idx == 10 && st.scroll_offset == 2,
            "BlindTyping: ensure visible 同步到列表状态",
            "sel=" . st.selected_idx . ", scroll=" . st.scroll_offset)
        bt._ScrollList(-1)
        _check(bt.scroll_offset == 1 && bt.selected_idx == 10,
            "BlindTyping: 滚轮上滚仅改 scroll 不改 selected",
            "sel=" . bt.selected_idx . ", scroll=" . bt.scroll_offset)
        bt._ScrollList(-1)
        bt._ScrollList(-1)
        _check(bt.scroll_offset == 0 && bt.selected_idx == 10,
            "BlindTyping: 滚轮顶部 clamp 不回绕",
            "sel=" . bt.selected_idx . ", scroll=" . bt.scroll_offset)
        bt._ScrollList(1)
        _check(bt.scroll_offset == 1 && bt.selected_idx == 10,
            "BlindTyping: 滚轮下滚 1 行",
            "sel=" . bt.selected_idx . ", scroll=" . bt.scroll_offset)
        bt._OnHoverItem(4)
        _check(bt.selected_idx == 4 && bt.scroll_offset == 1,
            "BlindTyping: 悬停高亮保留 scroll_offset",
            "sel=" . bt.selected_idx . ", scroll=" . bt.scroll_offset)

        ; 5b) 单击执行命中行 / 点击留白仅吞掉
        click_r := _ClickRecorder()
        exec_r := _ExecuteRecorder()
        bt.renderer := click_r
        bt.on_execute := ObjBindMethod(exec_r, "OnExec")
        bt.buffer := "k"
        bt.matches := items15
        bt.selected_idx := 1
        bt.scroll_offset := 0
        click_r.hit := 5
        bt._ClickList()
        _check(exec_r.alias == "K5" && bt.buffer == "",
            "BlindTyping: 单击命中绝对行 5 执行并收起",
            "alias=" . exec_r.alias . ", buffer=[" . bt.buffer . "]")
        bt.buffer := "k"
        bt.matches := items15
        bt.selected_idx := 2
        bt.scroll_offset := 1
        exec_r.alias := ""
        click_r.hit := 0
        bt._ClickList()
        _check(exec_r.alias == "" && bt.buffer == "k" && bt.matches.Length == 15 && bt.selected_idx == 2,
            "BlindTyping: 点击底栏/留白不执行不关闭",
            "alias=[" . exec_r.alias . "], len=" . bt.matches.Length . ", sel=" . bt.selected_idx)
        bt.renderer := renderer

        ; 5c) 匹配上限 50 且重匹配复位
        mock := _MockMatcher(items15)
        bt.matcher := mock
        bt.selected_idx := 7
        bt.scroll_offset := 5
        bt._Refresh(true)
        _check(mock.last_max == 50, "BlindTyping: 匹配上限 50", "last_max=" . mock.last_max)
        _check(bt.selected_idx == 1 && bt.scroll_offset == 0,
            "BlindTyping: 重匹配复位 sel=1 scroll=0",
            "sel=" . bt.selected_idx . ", scroll=" . bt.scroll_offset)
        _check(renderer._last_list_state.scroll_offset == 0,
            "Renderer: state.scroll_offset 传入渲染",
            "scroll=" . renderer._last_list_state.scroll_offset)

        renderer.Hide()
        renderer.Destroy()
        destroyed := true
    } catch as e {
        _check(false, "ListScroll: 流程", e.Message . " @ " . e.File . ":" . e.Line . " what=" . e.What)
    } finally {
        if (!destroyed && renderer != "" && IsObject(renderer)) {
            try renderer.Hide()
            try renderer.Destroy()
        }
    }
}

main() {
    _out("[INFO] UCLC HUD POC headless self-test")
    TestWorkbenchResolver()
    matcher_obj := TestMatcher()
    TestDpi()
    TestBifrostAdapter()
    TestRenderer(matcher_obj)
    TestListScrollAndClick()

    _out("[SUMMARY] PASS=" . g_passed . " FAIL=" . g_errors.Length)
    if (g_errors.Length > 0) {
        for err in g_errors
            _out("[ERROR] " . err)
    }
    ExitApp(g_errors.Length ? 1 : 0)
}

main()
