#Requires AutoHotkey v2.0
#SingleInstance Force

#Include ..\..\..\Lib\UCLC_Trace.ahk
#Include ..\..\..\Lib\CATIA_Connector.ahk
#Include ..\..\..\Lib\UCLC_Core.ahk
#Include ..\..\..\Lib\HUD\DpiMonitorHelper.ahk
#Include ..\..\..\Lib\HUD\GdipLayeredRenderer.ahk
#Include ..\..\..\Lib\HUD\BlindTypingInput.ahk
#Include core\PerfMetrics.ahk

; 无头 CLI 回归自检：直接测试生产代码 Lib/UCLC_Core.ahk 与 Lib/HUD/*；
; 不依赖 CATIA，不弹任何模态窗口，输出 UTF-8 结构化文本；有失败断言时退出码为 1。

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

class _FailExecuteRecorder {
    called := 0
    OnExec(entry, hwnd) {
        this.called += 1
        return { ok: false, silent: false, msg: "失败" }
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

_SafeMatch(query, active_wb := "CATAifAssemblyWkb", max_results := 50) {
    try {
        res := AppSettings.MatchHud(query, active_wb, max_results)
        return (res is Array) ? res : []
    } catch {
        return []
    }
}

_MakeRenderState(query, items, selected_idx := 1, scale := 1.0, scroll_offset := 0, status_text := "") {
    return {
        query: query,
        items: items,
        selected_idx: selected_idx,
        scroll_offset: scroll_offset,
        total_count: items.Length,
        status_text: status_text,
        active_wb: "CATAifAssemblyWkb",
        active_wb_display: "装配设计",
        click_through: true,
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

TestWorkbench() {
    _out("=== [1] AppSettings Workbench ===")
    try {
        AppSettings.LoadWorkbenchMapping()
    } catch as e {
        _check(false, "AppSettings: LoadWorkbenchMapping 调用", e.Message . " @ " . e.File . ":" . e.Line)
    }
    ; 测试脚本位于 tests\unit\hud，A_ScriptDir 不是仓库根：直接手动解析仓库根 data\workbench_mapping.json
    mapping_path := A_ScriptDir . "\..\..\..\data\workbench_mapping.json"
    mapping_exists := (FileExist(mapping_path) != "")
    _check(mapping_exists, "AppSettings: workbench_mapping.json 存在", mapping_path)
    if (mapping_exists) {
        try {
            parsed := JSON.parse(FileRead(mapping_path, "UTF-8"))
            AppSettings.workbench_mapping := parsed.Has("mapping") ? parsed["mapping"] : parsed
            AppSettings.com_wb_id_map := (parsed.Has("com_id_map") && Type(parsed["com_id_map"]) == "Map")
                ? parsed["com_id_map"] : Map()
        } catch as e {
            _check(false, "AppSettings: 手动加载 workbench_mapping.json", e.Message . " @ " . e.File . ":" . e.Line)
        }
    }
    _check(AppSettings.workbench_mapping.Count > 0, "AppSettings: workbench_mapping 已加载", "count=" . AppSettings.workbench_mapping.Count)

    wb_map := AppSettings.workbench_list
    cases := [
        { raw: "PrtCfg", id: "CATPcfPartWkb" },
        { raw: "Assembly", id: "CATAifAssemblyWkb" },
        { raw: "CATShapeDesignWorkbench", id: "CATShapeDesignWorkbenchWkb" },
        { raw: "UnknownXYZ", id: "" }
    ]
    for c in cases {
        got := ""
        try {
            got := AppSettings.ResolveComWorkbenchId(c.raw, wb_map)
        } catch as e {
            _check(false, "AppSettings: ResolveComWorkbenchId(" . c.raw . ")", e.Message . " @ " . e.File . ":" . e.Line)
            continue
        }
        _check(got == c.id, "AppSettings: ResolveComWorkbenchId(" . c.raw . ") -> [" . c.id . "]", "got=[" . got . "]")
    }

    short_cases := [
        { id: "CATPcfPartWkb", disp: "零件设计" },
        { id: "CATAifAssemblyWkb", disp: "装配设计" },
        { id: "CATShapeDesignWorkbenchWkb", disp: "创成式外形设计" },
        { id: "CATAfrGeneralWks", disp: "通用" },
        { id: "CATAfrFooBarWks", disp: "FooBarWks" },
        { id: "CATAifSnapHdr", disp: "SnapHdr" },
        { id: "CATBazWks", disp: "BazWks" },
        { id: "CATAfr", disp: "通用" }
    ]
    for c in short_cases {
        got := ""
        try {
            got := AppSettings.GetWbShortName(c.id)
        } catch as e {
            _check(false, "AppSettings: GetWbShortName(" . c.id . ")", e.Message . " @ " . e.File . ":" . e.Line)
            continue
        }
        _check(got == c.disp, "AppSettings: GetWbShortName(" . c.id . ") -> " . c.disp, "got=[" . got . "]")
    }
    long_id := "CATABCDEFGHIJKLMNOPQRSTUVWXYZ"
    long_disp := ""
    try {
        long_disp := AppSettings.GetWbShortName(long_id)
    } catch as e {
        _check(false, "AppSettings: GetWbShortName 超长兜底", e.Message . " @ " . e.File . ":" . e.Line)
    }
    _check(long_disp == "KLMNOPQRSTUVWXYZ", "AppSettings: GetWbShortName 超长兜底截断 16 字符", "got=[" . long_disp . "], len=" . StrLen(long_disp))
}

TestCommandIndex() {
    _out("=== [2] AppSettings Command Index / MatchHud ===")
    cmd_path := A_ScriptDir . "\..\..\..\data\commands.example.json"
    _check(FileExist(cmd_path) != "", "CommandIndex: 示例命令库存在", cmd_path)
    try {
        AppSettings.commands_obj := JSON.parse(FileRead(cmd_path, "UTF-8"))
        AppSettings.BuildHudIndex()
    } catch as e {
        _check(false, "CommandIndex: 加载 commands.example.json / BuildHudIndex", e.Message . " @ " . e.File . ":" . e.Line)
        return
    }
    _check(AppSettings.hud_index.Length > 0, "CommandIndex: hud_index 非空", "len=" . AppSettings.hud_index.Length)

    ; "f": 首项 F，且 FX 排在 F 之后
    items_f := _SafeMatch("f", "CATAifAssemblyWkb", 50)
    f_first_ok := (items_f.Length >= 1 && items_f[1].alias == "F")
    fx_idx := 0
    for i, it in items_f {
        if (it.alias == "FX") {
            fx_idx := i
            break
        }
    }
    first_alias := (items_f.Length >= 1) ? items_f[1].alias : ""
    _check(f_first_ok && fx_idx > 1, "MatchHud: 'f' 首项 F 且优于 FX", "len=" . items_f.Length . ", first=" . first_alias . ", fx_idx=" . fx_idx)

    ; "gz": 命中 CATAfrIsoViewHdr
    items_gz := _SafeMatch("gz", "CATAifAssemblyWkb", 50)
    found_gz := false
    for it in items_gz {
        if (it.cmd_id == "CATAfrIsoViewHdr") {
            found_gz := true
            break
        }
    }
    _check(found_gz, "MatchHud: 'gz' 命中 CATAfrIsoViewHdr", "len=" . items_gz.Length)

    ; "m": 命中非 ASCII 中文命令 测量间距
    items_m := _SafeMatch("m", "CATAfrGeneralWks", 50)
    found_m := false
    m_is_ascii := true
    for it in items_m {
        if (it.desc == "测量间距") {
            found_m := true
            m_is_ascii := it.is_ascii
            break
        }
    }
    _check(found_m && m_is_ascii == false, "MatchHud: 'm' 命中 测量间距 且 is_ascii=false", "found=" . found_m . ", is_ascii=" . m_is_ascii)

    ; 短查询显式上限 8
    items_f8 := _SafeMatch("f", "CATAifAssemblyWkb", 8)
    _check(items_f8.Length >= 1 && items_f8.Length <= 8, "MatchHud: 短查询 'f' max_results=8 返回 <= 8", "len=" . items_f8.Length)

    ; 空查询返回 []
    items_empty := AppSettings.MatchHud("", "CATAfrGeneralWks", 8)
    empty_len := (items_empty is Array) ? items_empty.Length : -1
    _check((items_empty is Array) && empty_len == 0, "MatchHud: 空查询返回 []", "len=" . empty_len)

    ; "a" 默认上限 <= 50（显式 8 上限对照）
    items_a := AppSettings.MatchHud("a", "CATAifAssemblyWkb")
    a_len := (items_a is Array) ? items_a.Length : -1
    _check((items_a is Array) && a_len <= 50, "MatchHud: 'a' 默认上限 <= 50", "len=" . a_len)
    items_a8 := AppSettings.MatchHud("a", "CATAifAssemblyWkb", 8)
    a8_len := (items_a8 is Array) ? items_a8.Length : -1
    _check((items_a8 is Array) && a8_len <= 8, "MatchHud: 'a' 显式上限 8", "len=" . a8_len)

    ; active_wb 优先级高于 CATAfrGeneralWks 去重（临时注入同 cmd_id + alias 重复项）
    try {
        orig_commands := AppSettings.commands_obj
        if (!orig_commands.Has("CATAfrGeneralWks") || !(orig_commands["CATAfrGeneralWks"] is Array))
            orig_commands["CATAfrGeneralWks"] := []
        if (!orig_commands.Has("CATAifAssemblyWkb") || !(orig_commands["CATAifAssemblyWkb"] is Array))
            orig_commands["CATAifAssemblyWkb"] := []
        orig_commands["CATAfrGeneralWks"].Push({ aliases: ["ZDUP"], command: "HUD_DupPriorityHdr", desc: "去重优先级测试" })
        orig_commands["CATAifAssemblyWkb"].Push({ aliases: ["ZDUP"], command: "HUD_DupPriorityHdr", desc: "去重优先级测试" })
        AppSettings.BuildHudIndex()
        dup_res := AppSettings.MatchHud("zdup", "CATAifAssemblyWkb", 50)
        dup_len := (dup_res is Array) ? dup_res.Length : -1
        dup_wb := ((dup_res is Array) && dup_res.Length >= 1) ? dup_res[1].wb : ""
        dup_ok := ((dup_res is Array) && dup_res.Length == 1 && dup_res[1].wb == "CATAifAssemblyWkb" && dup_res[1].cmd_id == "HUD_DupPriorityHdr")
        _check(dup_ok, "MatchHud: active_wb 优先级高于 CATAfrGeneralWks 去重", "len=" . dup_len . ", wb=" . dup_wb)
    } catch as e {
        _check(false, "MatchHud: active_wb 去重测试", e.Message . " @ " . e.File . ":" . e.Line)
    } finally {
        try {
            AppSettings.commands_obj := JSON.parse(FileRead(cmd_path, "UTF-8"))
            AppSettings.BuildHudIndex()
        } catch {
        }
    }

    ; NormalizeHudConfig 边界 clamp 与 hover <= Min(input, list) 约束
    n_lo := AppSettings.NormalizeHudConfig(1, 1, -5, -1, -10, 2)
    _check(n_lo.font_size == 10 && n_lo.input_transparency == 0 && n_lo.list_transparency == 0 && n_lo.hover_transparency == 0 && n_lo.text_hint == 2,
        "NormalizeHudConfig: 下界 clamp (font 10 / input 0 / list 0 / hover 0 / hint 2)",
        "font=" . n_lo.font_size . ", input=" . n_lo.input_transparency . ", list=" . n_lo.list_transparency . ", hover=" . n_lo.hover_transparency . ", hint=" . n_lo.text_hint)
    n_hi := AppSettings.NormalizeHudConfig(1, 99, 999, 999, 999, 5)
    _check(n_hi.font_size == 18 && n_hi.input_transparency == 255 && n_hi.list_transparency == 255 && n_hi.hover_transparency == 255 && n_hi.text_hint == 5,
        "NormalizeHudConfig: 上界 clamp (font 18 / input 255 / list 255 / hover 255 / hint 5)",
        "font=" . n_hi.font_size . ", input=" . n_hi.input_transparency . ", list=" . n_hi.list_transparency . ", hover=" . n_hi.hover_transparency . ", hint=" . n_hi.text_hint)
    n_hov_li := AppSettings.NormalizeHudConfig(1, 12, 100, 60, 200, 5)
    _check(n_hov_li.hover_transparency == 60,
        "NormalizeHudConfig: hover 受 list 下限约束 (min(100,60)=60)", "hover=" . n_hov_li.hover_transparency)
    n_hov_in := AppSettings.NormalizeHudConfig(1, 12, 40, 150, 80, 5)
    _check(n_hov_in.hover_transparency == 40,
        "NormalizeHudConfig: hover 受 input 下限约束 (min(40,150)=40)", "hover=" . n_hov_in.hover_transparency)
    n_def := AppSettings.NormalizeHudConfig(1, 12, 127, 242, 0, 5)
    _check(n_def.input_transparency == 127 && n_def.list_transparency == 242 && n_def.hover_transparency == 0,
        "NormalizeHudConfig: 默认透明度值原样保留 (127/242/0)",
        "input=" . n_def.input_transparency . ", list=" . n_def.list_transparency . ", hover=" . n_def.hover_transparency)
    n_hint3 := AppSettings.NormalizeHudConfig(1, 14, 95, 215, 10, 3)
    _check(n_hint3.text_hint == 5, "NormalizeHudConfig: text_hint 非 2/5 回退 5 (3->5)", "hint=" . n_hint3.text_hint)
    n_hint0 := AppSettings.NormalizeHudConfig(1, 12, 127, 242, 0, 0)
    _check(n_hint0.text_hint == 5, "NormalizeHudConfig: text_hint 0 回退 5", "hint=" . n_hint0.text_hint)
    n_hint99 := AppSettings.NormalizeHudConfig(1, 12, 127, 242, 0, 99)
    _check(n_hint99.text_hint == 5, "NormalizeHudConfig: text_hint 99 回退 5", "hint=" . n_hint99.text_hint)
    n_mid := AppSettings.NormalizeHudConfig(1, 14, 95, 215, 20, 2)
    _check(n_mid.font_size == 14 && n_mid.input_transparency == 95 && n_mid.list_transparency == 215 && n_mid.hover_transparency == 20 && n_mid.text_hint == 2,
        "NormalizeHudConfig: 区间内原样保留",
        "font=" . n_mid.font_size . ", input=" . n_mid.input_transparency . ", list=" . n_mid.list_transparency . ", hover=" . n_mid.hover_transparency . ", hint=" . n_mid.text_hint)

    ; NormalizeHudDockMode 与 10 参 NormalizeHudConfig bottom 配置
    dock_cases := [
        { raw: "bottom", exp: "bottom" },
        { raw: "BOTTOM ", exp: "bottom" },
        { raw: "cursor", exp: "cursor" },
        { raw: "invalid", exp: "cursor" }
    ]
    for c in dock_cases {
        got := AppSettings.NormalizeHudDockMode(c.raw)
        _check(got == c.exp, "NormalizeHudDockMode: [" . c.raw . "] -> " . c.exp, "got=[" . got . "]")
    }
    n_bot_def := AppSettings.NormalizeHudConfig(1, 12, 127, 242, 0, 5, "bottom", 90, 200, 10)
    _check(n_bot_def.dock_mode == "bottom" && n_bot_def.bottom_input_transparency == 90 && n_bot_def.bottom_list_transparency == 200 && n_bot_def.bottom_hover_transparency == 10,
        "NormalizeHudConfig: 10 参 bottom 默认值保留 (bottom/90/200/10)",
        "dock=" . n_bot_def.dock_mode . ", bi=" . n_bot_def.bottom_input_transparency . ", bl=" . n_bot_def.bottom_list_transparency . ", bh=" . n_bot_def.bottom_hover_transparency)
    n_bot_lo := AppSettings.NormalizeHudConfig(1, 12, 127, 242, 0, 5, "bottom", -5, -5, -5)
    _check(n_bot_lo.bottom_input_transparency == 0 && n_bot_lo.bottom_list_transparency == 0 && n_bot_lo.bottom_hover_transparency == 0,
        "NormalizeHudConfig: bottom 下界 clamp (-5 -> 0)",
        "bi=" . n_bot_lo.bottom_input_transparency . ", bl=" . n_bot_lo.bottom_list_transparency . ", bh=" . n_bot_lo.bottom_hover_transparency)
    n_bot_hi := AppSettings.NormalizeHudConfig(1, 12, 127, 242, 0, 5, "bottom", 999, 999, 999)
    _check(n_bot_hi.bottom_input_transparency == 255 && n_bot_hi.bottom_list_transparency == 255 && n_bot_hi.bottom_hover_transparency == 255,
        "NormalizeHudConfig: bottom 上界 clamp (999 -> 255)",
        "bi=" . n_bot_hi.bottom_input_transparency . ", bl=" . n_bot_hi.bottom_list_transparency . ", bh=" . n_bot_hi.bottom_hover_transparency)
    n_bot_hov := AppSettings.NormalizeHudConfig(1, 12, 127, 242, 0, 5, "bottom", 80, 50, 120)
    _check(n_bot_hov.bottom_hover_transparency == 50 && n_bot_hov.input_transparency == 127 && n_bot_hov.list_transparency == 242 && n_bot_hov.hover_transparency == 0,
        "NormalizeHudConfig: bottom hover 独立受 min(bottom_input,bottom_list) 约束且 cursor 不变 (min(80,50)=50)",
        "bh=" . n_bot_hov.bottom_hover_transparency . ", input=" . n_bot_hov.input_transparency . ", list=" . n_bot_hov.list_transparency . ", hover=" . n_bot_hov.hover_transparency)
    n_legacy := AppSettings.NormalizeHudConfig(1, 12, 127, 242, 0, 5)
    _check(n_legacy.dock_mode == "cursor" && n_legacy.bottom_input_transparency == 90 && n_legacy.bottom_list_transparency == 200 && n_legacy.bottom_hover_transparency == 10,
        "NormalizeHudConfig: 6 参兼容返回 cursor 与 bottom 90/200/10",
        "dock=" . n_legacy.dock_mode . ", bi=" . n_legacy.bottom_input_transparency . ", bl=" . n_legacy.bottom_list_transparency . ", bh=" . n_legacy.bottom_hover_transparency)

    ; IsHudActive：仅 com_bifrost && HUD_Enabled 为真
    old_mode := AppSettings.CATIA_Engine_Mode
    old_hud := AppSettings.HUD_Enabled
    try {
        AppSettings.CATIA_Engine_Mode := "com_bifrost"
        AppSettings.HUD_Enabled := 1
        _check((AppSettings.IsHudActive() ? true : false) == true, "IsHudActive: com_bifrost + HUD_Enabled=1 -> true")
        AppSettings.HUD_Enabled := 0
        _check((AppSettings.IsHudActive() ? true : false) == false, "IsHudActive: com_bifrost + HUD_Enabled=0 -> false")
        AppSettings.CATIA_Engine_Mode := "com_standard"
        AppSettings.HUD_Enabled := 1
        _check((AppSettings.IsHudActive() ? true : false) == false, "IsHudActive: com_standard + HUD_Enabled=1 -> false")
        AppSettings.CATIA_Engine_Mode := "legacy"
        AppSettings.HUD_Enabled := 1
        _check((AppSettings.IsHudActive() ? true : false) == false, "IsHudActive: legacy + HUD_Enabled=1 -> false")
    } finally {
        AppSettings.CATIA_Engine_Mode := old_mode
        AppSettings.HUD_Enabled := old_hud
    }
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

    ; ComputeBottomAnchorFromBounds: 1920x1080@96dpi 居中 640x38 底部锚点
    b1 := DpiMonitorHelper.ComputeBottomAnchorFromBounds({ left: 0, right: 1920, bottom: 1000 }, wa96)
    _check(b1.w == 640 && b1.h == 38 && b1.x == 640 && b1.y == 962 && b1.anchor_bottom == 1000,
        "Dpi: ComputeBottomAnchorFromBounds 1920x1080 96dpi -> 640x38 @ 640,962 bottom=1000",
        "w=" . b1.w . ", h=" . b1.h . ", x=" . b1.x . ", y=" . b1.y . ", bottom=" . b1.anchor_bottom)

    ; 窄视口按 bounds_w - 24 收缩并居中
    b2 := DpiMonitorHelper.ComputeBottomAnchorFromBounds({ left: 100, right: 600, bottom: 900 }, wa96)
    _check(b2.w == 476 && b2.x == 112,
        "Dpi: ComputeBottomAnchorFromBounds 窄视口 clamp 至 500-24=476 且居中 x=112",
        "w=" . b2.w . ", x=" . b2.x . ", y=" . b2.y)

    ; 任务栏 work_area.bottom 约束
    wa_task := { left: 0, top: 0, right: 1920, bottom: 1040, dpi: 96, scale: 1.0 }
    b3 := DpiMonitorHelper.ComputeBottomAnchorFromBounds({ left: 0, right: 1920, bottom: 1080 }, wa_task)
    _check(b3.anchor_bottom == 1040 && b3.y == 1002,
        "Dpi: ComputeBottomAnchorFromBounds 受 work_area.bottom 约束 (1040 / y=1002)",
        "anchor_bottom=" . b3.anchor_bottom . ", y=" . b3.y . ", h=" . b3.h)

    ; 144dpi (scale 1.5)
    b4 := DpiMonitorHelper.ComputeBottomAnchorFromBounds({ left: 0, right: 2880, bottom: 1500 }, wa144)
    _check(b4.w == 960 && b4.h == 57 && b4.y == 1443,
        "Dpi: ComputeBottomAnchorFromBounds 144dpi 1.5x -> 960x57 y=1443",
        "w=" . b4.w . ", h=" . b4.h . ", y=" . b4.y)

    ; ComputeCatiaBottomAnchor：无论 CATIA 是否运行均不得回退 cursor
    cat_res := DpiMonitorHelper.ComputeCatiaBottomAnchor(0, 640, 38, wa96)
    cat_wa := cat_res.work_area
    cat_in_wa := IsObject(cat_wa) && cat_res.x >= cat_wa.left && cat_res.y >= cat_wa.top && (cat_res.x + cat_res.w <= cat_wa.right) && (cat_res.y + cat_res.h <= cat_wa.bottom)
    _check(cat_res.source != "" && cat_res.dock_mode == "bottom" && cat_in_wa,
        "Dpi: ComputeCatiaBottomAnchor 始终 bottom 且落在 work_area 内",
        "source=" . cat_res.source . ", dock=" . cat_res.dock_mode . ", rect=" . cat_res.x . "," . cat_res.y . "," . cat_res.w . "," . cat_res.h)
}

TestFocusGuard() {
    _out("=== [4] HudFocusGuard ===")
    ; 直接调用条件和字符处理，不注册系统热键，也不需要 CATIA。
    guard := { Evaluate: (*) => { allow: true } }
    typing := BlindTypingInput("", "", "", "", "", guard, ["K", "+m"])
    typing.running := true
    _check(!typing._CondLetter("k"), "显式单键在 HUD 缓冲区为空时优先")
    _check(typing._CondLetter("p"), "普通字符可以开始输入别名")
    typing.buffer := "p"
    _check(typing._CondLetter("K"), "单键可以作为别名后续字符")
    typing._OnChar("k")
    _check(typing.buffer == "pk", "别名保留与快捷键相同的字母")
    _check(!typing._CondLetter("+m"), "显式组合键不作为别名字符")
    guard.Evaluate := (*) => { allow: false }
    _check(!typing._CondLetter("k"), "输入中仍遵守焦点保护")
    guard.Evaluate := (*) => { allow: true }
    previous := HudRuntime._controller
    input_gui := Gui()
    try {
        HudRuntime._controller := typing
        _check(!HudRuntime.CanRunSingleKey(), "HUD 输入期间命令让出单键")
        typing.Clear()
        _check(!typing._CondLetter("k") && HudRuntime.CanRunSingleKey(), "清空别名后恢复单键快捷键")

        HudRuntime._controller := ""
        edit := input_gui.AddEdit(, "p")
        _check(!HudRuntime.CanRunSingleKey(edit.Hwnd), "Power-Input 有文本时单键透传")
        edit.Value := ""
        _check(HudRuntime.CanRunSingleKey(edit.Hwnd), "Power-Input 为空时允许单键")
        _check(HudRuntime.CanRunSingleKey(0), "没有 Power-Input 时允许单键")
    } finally {
        HudRuntime._controller := previous
        input_gui.Destroy()
    }

    cases := [
        { state: { in_catia_group: false, is_dialog: false, ctrl_class: "" }, allow: false, reason: "NOT_CATIA", label: "非 CATIA 前台" },
        { state: { in_catia_group: true, is_dialog: true, ctrl_class: "" }, allow: false, reason: "DIALOG", label: "CATIA 对话框" },
        { state: { in_catia_group: true, is_dialog: false, ctrl_class: "" }, allow: true, reason: "VIEWPORT_OK", label: "CATIA 视口" },
        { state: { in_catia_group: true, is_dialog: false, fg_class: "#32770", ctrl_class: "" }, allow: false, reason: "DIALOG", label: "fg_class=#32770 视为对话框" },
        { state: { in_catia_group: true, is_dialog: false, fg_class: "afx:main", is_enabled: false, owner_hwnd: 0, ctrl_class: "" }, allow: false, reason: "DIALOG", label: "前台窗口禁用视为对话框" },
        { state: { in_catia_group: true, is_dialog: false, fg_class: "afx:main", is_enabled: true, owner_hwnd: 12345, ctrl_class: "" }, allow: false, reason: "DIALOG", label: "owned 窗口视为对话框" },
        { state: { in_catia_group: true, is_dialog: false, fg_class: "afx:main", is_enabled: true, owner_hwnd: 0, ctrl_class: "" }, allow: true, reason: "VIEWPORT_OK", label: "正常主视口" }
    ]
    for c in cases {
        res := ""
        try {
            res := HudFocusGuard.Evaluate(0, c.state)
        } catch as e {
            _check(false, "HudFocusGuard: " . c.label, e.Message . " @ " . e.File . ":" . e.Line)
            continue
        }
        _check(res.allow == c.allow && res.reason == c.reason, "HudFocusGuard: " . c.label . " -> allow=" . c.allow . " reason=" . c.reason,
            "allow=" . res.allow . ", reason=" . res.reason)
    }
    edit_classes := ["Edit", "RichEdit20W", "ComboBox", "ComboLBox"]
    for cls in edit_classes {
        res := ""
        try {
            res := HudFocusGuard.Evaluate(0, { in_catia_group: true, is_dialog: false, ctrl_class: cls })
        } catch as e {
            _check(false, "HudFocusGuard: EDIT_CTRL (" . cls . ")", e.Message . " @ " . e.File . ":" . e.Line)
            continue
        }
        _check(res.allow == false && res.reason == "EDIT_CTRL", "HudFocusGuard: EDIT_CTRL (" . cls . ")",
            "allow=" . res.allow . ", reason=" . res.reason . ", ctrl=" . res.ctrl_class)
    }
    main_gui := ""
    owned_gui := ""
    try {
        main_gui := Gui("+ToolWindow", "HudFocusGuardTestMain")
        owned_gui := Gui("+ToolWindow +Owner" main_gui.Hwnd, "HudFocusGuardTestOwned")
        _check(HudFocusGuard._IsForegroundBlockedDialog(main_gui.Hwnd, "afx:main") == false,
            "HudFocusGuard: 主窗口启用且无 owner -> 不拦截（存在 owned 窗口时）")
        _check(HudFocusGuard._IsForegroundBlockedDialog(owned_gui.Hwnd, "afx:owned") == true,
            "HudFocusGuard: owned 窗口 -> 拦截")
        _check(HudFocusGuard._IsForegroundBlockedDialog(main_gui.Hwnd, "#32770") == true,
            "HudFocusGuard: fg_class=#32770 -> 拦截")
        DllCall("EnableWindow", "Ptr", main_gui.Hwnd, "Int", 0)
        _check(HudFocusGuard._IsForegroundBlockedDialog(main_gui.Hwnd, "afx:main") == true,
            "HudFocusGuard: 禁用主窗口 -> 拦截")
    } catch as e {
        _check(false, "HudFocusGuard: Win32 HWND 断言", e.Message . " @ " . e.File . ":" . e.Line)
    } finally {
        if IsObject(main_gui)
            try DllCall("EnableWindow", "Ptr", main_gui.Hwnd, "Int", 1)
        if IsObject(owned_gui)
            try owned_gui.Destroy()
        if IsObject(main_gui)
            try main_gui.Destroy()
    }
}

TestRenderer() {
    _out("=== [5] GdipLayeredRenderer ===")
    DpiMonitorHelper.EnablePerMonitorV2()

    renderer := ""
    r2 := ""
    destroyed := false
    r2_destroyed := false
    try {
        renderer := GdipLayeredRenderer()
        meta := renderer.GetMeta()
        _check(meta.name == "GDI+ DWM-Dual", "Renderer: GetMeta().name", meta.name)
        _check(meta.input_hwnd != 0 && meta.list_hwnd != 0 && meta.input_hwnd != meta.list_hwnd,
            "Renderer: 双独立窗口 hwnd", "input=" . meta.input_hwnd . ", list=" . meta.list_hwnd)
        _check(meta.input_alpha == 128, "Renderer: 输入框默认 alpha == 128", "input_alpha=" . meta.input_alpha)
        _check(meta.list_idle_alpha == 13 && meta.list_hover_alpha == 255,
            "Renderer: 列表默认 alpha 13/255", "idle=" . meta.list_idle_alpha . ", hover=" . meta.list_hover_alpha)
        _check(meta.text_hint == 5, "Renderer: 默认 text_hint == 5 (ClearType)", "text_hint=" . meta.text_hint)
        _check(meta.font_size == 12, "Renderer: 默认 font_size == 12", "font_size=" . meta.font_size)

        ; Win10/Win11 DWM 兼容：dwm_corner_hr 为 0 或非 0 均通过，仅 == 0 时提示 Win11 圆角生效
        _check(meta.HasProp("dwm_corner_hr") && IsNumber(meta.dwm_corner_hr),
            "Renderer: DWM 圆角属性（Win10/Win11 兼容）",
            "hr=" . Format("0x{:08X}", meta.dwm_corner_hr & 0xFFFFFFFF))
        if (meta.dwm_corner_hr == 0)
            _out("[INFO] DWM Win11 rounded corners active")

        wa96 := { left: 0, top: 0, right: 1920, bottom: 1080, dpi: 96, scale: 1.0 }
        anchor200 := { x: 200, y: 200, work_area: wa96, scale: 1.0 }
        items_tab := _SafeMatch("f", "CATAifAssemblyWkb", 50)
        if (items_tab.Length < 2) {
            items_tab := [
                { alias: "F", desc: "沿 指定 轴移动", cmd_id: "CATAifDirectManipulationHdr", is_ascii: true },
                { alias: "FX", desc: "沿 X 轴移动", cmd_id: "CATAifDirectManipulationHdr", is_ascii: true }
            ]
        }

        ; ---- ApplyAppearance 热更新（含 hover_alpha 与 0~255 极限）----
        renderer.Render(_MakeRenderState("f", items_tab, 1, 1.0), anchor200)
        ok_hot := renderer.ApplyAppearance({ font_size: 14, input_alpha: 160, list_alpha: 40, hover_alpha: 220, text_hint: 2 })
        meta_hot := renderer.GetMeta()
        lm_hot := renderer.GetLayoutMetrics()
        hot_meta_ok := (meta_hot.font_size == 14 && meta_hot.input_alpha == 160 && meta_hot.list_idle_alpha == 40 && meta_hot.list_hover_alpha == 220 && meta_hot.text_hint == 2)
        hot_lm_ok := (lm_hot.input_alpha == 160 && lm_hot.list_idle_alpha == 40 && lm_hot.hover_alpha == 220 && lm_hot.text_hint == 2 && Abs(lm_hot.font_scale - 14.0 / 12.0) <= 0.001)
        _check(ok_hot && hot_meta_ok && hot_lm_ok, "Renderer: ApplyAppearance 热更新生效 (font14/input160/list40/hover220/hint2)",
            "meta font=" . meta_hot.font_size . ", input=" . meta_hot.input_alpha . ", list=" . meta_hot.list_idle_alpha . ", hover=" . meta_hot.list_hover_alpha . ", hint=" . meta_hot.text_hint . ", scale=" . lm_hot.font_scale)
        ok_edge := renderer.ApplyAppearance({ input_alpha: 0, list_alpha: 255, hover_alpha: 200 })
        meta_edge := renderer.GetMeta()
        _check(ok_edge && meta_edge.input_alpha == 0 && meta_edge.list_idle_alpha == 255 && meta_edge.list_hover_alpha == 200,
            "Renderer: ApplyAppearance 支持 0~255 极限 alpha",
            "input=" . meta_edge.input_alpha . ", list=" . meta_edge.list_idle_alpha . ", hover=" . meta_edge.list_hover_alpha)
        renderer.SetPreviewHover(true)
        as_ph_on := renderer.GetAlphaState()
        _check(as_ph_on.input_cur_alpha == 200 && as_ph_on.cur_alpha == 200,
            "Renderer: SetPreviewHover(true) 双窗切至 hover_alpha",
            "in=" . as_ph_on.input_cur_alpha . ", list=" . as_ph_on.cur_alpha)
        renderer.SetPreviewHover(false)
        as_ph_off := renderer.GetAlphaState()
        _check(as_ph_off.input_cur_alpha == 0 && as_ph_off.cur_alpha == 255,
            "Renderer: SetPreviewHover(false) 双窗恢复空闲 alpha",
            "in=" . as_ph_off.input_cur_alpha . ", list=" . as_ph_off.cur_alpha)
        in_before_alpha := meta_edge.in_render_count
        li_before_alpha := meta_edge.list_render_count
        renderer.ApplyAppearance({ input_alpha: 100, list_alpha: 50, hover_alpha: 210 })
        meta_after_alpha := renderer.GetMeta()
        _check(meta_after_alpha.in_render_count == in_before_alpha && meta_after_alpha.list_render_count == li_before_alpha,
            "Renderer: 纯 alpha 更新跳过 GDI+ 重绘",
            "in=" . in_before_alpha . "->" . meta_after_alpha.in_render_count . ", list=" . li_before_alpha . "->" . meta_after_alpha.list_render_count)
        ok_restore := renderer.ApplyAppearance({ font_size: 12, input_alpha: 128, list_alpha: 13, hover_alpha: 255, text_hint: 5 })
        meta_rest := renderer.GetMeta()
        lm_rest := renderer.GetLayoutMetrics()
        restore_meta_ok := (meta_rest.font_size == 12 && meta_rest.input_alpha == 128 && meta_rest.list_idle_alpha == 13 && meta_rest.list_hover_alpha == 255 && meta_rest.text_hint == 5)
        restore_lm_ok := (lm_rest.input_alpha == 128 && lm_rest.list_idle_alpha == 13 && lm_rest.hover_alpha == 255 && lm_rest.text_hint == 5 && Abs(lm_rest.font_scale - 1.0) <= 0.001)
        _check(ok_restore && restore_meta_ok && restore_lm_ok, "Renderer: ApplyAppearance 恢复默认 (font12/input128/list13/hover255/hint5)",
            "meta font=" . meta_rest.font_size . ", input=" . meta_rest.input_alpha . ", list=" . meta_rest.list_idle_alpha . ", hover=" . meta_rest.list_hover_alpha . ", hint=" . meta_rest.text_hint . ", scale=" . lm_rest.font_scale)

        ; ---- Tab 快路径锚点锁定 ----
        renderer.Render(_MakeRenderState("f", items_tab, 1, 1.0), anchor200)
        rects0 := renderer.GetWindowRects()
        meta0 := renderer.GetMeta()
        in_cnt0 := meta0.in_render_count
        li_cnt0 := meta0.list_render_count
        _check(rects0.input.visible && rects0.list.visible, "Renderer: Render 后双窗可见",
            "in_vis=" . rects0.input.visible . ", list_vis=" . rects0.list.visible)

        renderer.RenderListSelection(2)
        rects1 := renderer.GetWindowRects()
        meta1 := renderer.GetMeta()
        _check(rects1.input.x == rects0.input.x && rects1.input.y == rects0.input.y && rects1.list.x == rects0.list.x && rects1.list.y == rects0.list.y,
            "Renderer: Tab 快路径锚点锁定",
            "in0=" . rects0.input.x . "," . rects0.input.y . " in1=" . rects1.input.x . "," . rects1.input.y . " li0=" . rects0.list.x . "," . rects0.list.y . " li1=" . rects1.list.x . "," . rects1.list.y)
        _check(meta1.in_render_count == in_cnt0 + 1, "Renderer: Tab 切换同步刷新输入框内联预览",
            "before=" . in_cnt0 . ", after=" . meta1.in_render_count)
        _check(IsObject(renderer._last_input_scene) && IsObject(renderer._last_input_scene.selected_item) && renderer._last_input_scene.selected_item.cmd_id == items_tab[2].cmd_id,
            "Renderer: Tab 切换同步更新 _last_input_scene.selected_item",
            "got=" . (IsObject(renderer._last_input_scene) && IsObject(renderer._last_input_scene.selected_item) ? renderer._last_input_scene.selected_item.cmd_id : "") . ", exp=" . items_tab[2].cmd_id)
        _check(meta1.list_render_count == li_cnt0 + 1, "Renderer: Tab 快路径列表仅重绘 1 次",
            "before=" . li_cnt0 . ", after=" . meta1.list_render_count)
        renderer.RenderListSelection(2, 0)
        meta1_same := renderer.GetMeta()
        _check(meta1_same.in_render_count == meta1.in_render_count, "Renderer: 选中项未变时输入框零重绘",
            "before=" . meta1.in_render_count . ", after=" . meta1_same.in_render_count)

        ; ---- 底边上翻 ----
        anchor_bottom := { x: 200, y: 1020, work_area: wa96, scale: 1.0 }
        renderer.Render(_MakeRenderState("f", items_tab, 1, 1.0), anchor_bottom)
        rects_flip := renderer.GetWindowRects()
        _check(rects_flip.input.y == 1020 && rects_flip.list.y < rects_flip.input.y && rects_flip.list.y >= 0,
            "Renderer: 底边仅列表上翻",
            "in_y=" . rects_flip.input.y . ", list_y=" . rects_flip.list.y . ", list_h=" . rects_flip.list.h)

        ; ---- 预热后 200 帧稳定性与零泄漏（仅使用公开 API） ----
        metrics := PerfMetrics()
        warm_queries := ["f", "fx", "m", "ze", "f"]
        for q in warm_queries {
            items := _SafeMatch(q)
            renderer.Render(_MakeRenderState(q, items, 1, 1.0), anchor200)
        }
        items15_warm := _MakeItems15()
        for sc in [1.0, 1.25, 1.5] {
            renderer.SetTextHint(5)
            renderer.Render(_MakeRenderState("k", items15_warm, 1, sc, 0), anchor200)
            renderer.SetTextHint(2)
            renderer.Render(_MakeRenderState("k", items15_warm, 1, sc, 3), anchor200)
        }
        renderer.SetTextHint(5)
        renderer.SetHoverForTest(true, 200)
        renderer.Render(_MakeRenderState("k", items15_warm, 1, 1.0, 3), anchor200)
        renderer.SetHoverForTest(false, 200)
        renderer.Render(_MakeRenderState("k", items15_warm, 1, 1.0, 0), anchor200)

        metrics.SnapshotMemory("before")

        queries := ["f", "fx", "m", "ze"]
        scales := [1.0, 1.25, 1.5]
        fg_changed := 0
        items15_stable := _MakeItems15()
        cur_hint := 5
        Loop 200 {
            idx := A_Index
            if (Mod(idx, 50) == 0) {
                cur_hint := (cur_hint == 5) ? 2 : 5
                renderer.SetTextHint(cur_hint)
            }
            q := queries[Mod(idx - 1, queries.Length) + 1]
            sc := scales[Mod(idx - 1, scales.Length) + 1]

            mt0 := metrics.BeginTick()
            if (Mod(idx, 2) == 0) {
                items := items15_stable
                off := Mod(idx - 1, 8)
            } else {
                items := _SafeMatch(q)
                off := 0
            }
            match_us := metrics.ElapsedUs(mt0)

            state := _MakeRenderState(q, items, 1, sc, off)
            fg_before := DllCall("GetForegroundWindow", "Ptr")
            rt0 := metrics.BeginTick()
            renderer.Render(state, anchor200)
            render_us := metrics.ElapsedUs(rt0)
            fg_after := DllCall("GetForegroundWindow", "Ptr")
            if (fg_after != fg_before)
                fg_changed++
            metrics.RecordFrame(match_us, render_us, fg_before, fg_after)
        }
        metrics.SnapshotMemory("after_200")

        meta_end := renderer.GetMeta()
        in_total := meta_end.in_render_count
        li_total := meta_end.list_render_count
        _out("[METRIC] render_counts input=" . in_total . " list=" . li_total)
        _check(in_total > 0 && li_total > 0, "Renderer: 双窗渲染计数 > 0", "input=" . in_total . ", list=" . li_total)

        renderer.Hide()
        rects_hidden := renderer.GetWindowRects()
        _check(!rects_hidden.input.visible && !rects_hidden.list.visible, "Renderer: Hide 双窗隐藏",
            "in_vis=" . rects_hidden.input.visible . ", list_vis=" . rects_hidden.list.visible)

        sum := metrics.GetSummary()
        _out("[METRIC] count=" . sum.count . " render_p50=" . Round(sum.render_p50, 2) . "us render_p95=" . Round(sum.render_p95, 2) . "us render_max=" . Round(sum.render_max, 2) . "us delta_gdi=" . sum.delta_gdi . " delta_user=" . sum.delta_user . " delta_ws_kb=" . sum.delta_ws_kb)
        _out("[METRIC] match_p50=" . Round(sum.match_p50, 2) . "us match_p95=" . Round(sum.match_p95, 2) . "us focus_steal_count=" . sum.focus_steal_count)
        _check(sum.count == 200, "Renderer: 采样帧数 == 200", "count=" . sum.count)
        _check(sum.focus_steal_count == 0 && fg_changed == 0, "Renderer: 零焦点抢占", "focus_steal_count=" . sum.focus_steal_count . ", fg_changed=" . fg_changed)
        _check(sum.delta_gdi <= 2, "Renderer: delta_gdi <= 2", "delta_gdi=" . sum.delta_gdi)
        _check(sum.delta_user <= 2, "Renderer: delta_user <= 2", "delta_user=" . sum.delta_user)

        ; ---- GDI+ 引用计数：第二实例 Destroy 后首实例仍可正常渲染 ----
        r2 := GdipLayeredRenderer()
        r2.Render(_MakeRenderState("k", items15_stable, 1, 1.0, 0), anchor200)
        r2_rects := r2.GetWindowRects()
        _check(r2_rects.input.visible && r2_rects.list.visible, "Renderer: 第二实例可正常渲染",
            "in_vis=" . r2_rects.input.visible . ", list_vis=" . r2_rects.list.visible)
        r2.Hide()
        r2.Destroy()
        r2_destroyed := true

        meta_before_r2 := renderer.GetMeta()
        renderer.Render(_MakeRenderState("k", items15_stable, 1, 1.0, 0), anchor200)
        rects_after_r2 := renderer.GetWindowRects()
        meta_after_r2 := renderer.GetMeta()
        _check(rects_after_r2.input.visible && rects_after_r2.list.visible && meta_after_r2.in_render_count > meta_before_r2.in_render_count && meta_after_r2.list_render_count > meta_before_r2.list_render_count,
            "Renderer: 第二实例 Destroy 后首实例仍可正常渲染",
            "in=" . meta_before_r2.in_render_count . "->" . meta_after_r2.in_render_count . ", list=" . meta_before_r2.list_render_count . "->" . meta_after_r2.list_render_count)

        renderer.Hide()
        rects_hidden2 := renderer.GetWindowRects()
        _check(!rects_hidden2.input.visible && !rects_hidden2.list.visible, "Renderer: 首实例 Hide 双窗隐藏",
            "in_vis=" . rects_hidden2.input.visible . ", list_vis=" . rects_hidden2.list.visible)
        renderer.Destroy()
        destroyed := true
        _check(true, "Renderer: 首实例 Destroy 无崩溃")
    } catch as e {
        _check(false, "Renderer: 渲染/稳定性/引用计数流程", e.Message . " @ " . e.File . ":" . e.Line . " what=" . e.What)
    } finally {
        if (!r2_destroyed && r2 != "" && IsObject(r2)) {
            try r2.Hide()
            try r2.Destroy()
        }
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
        lm := renderer.GetLayoutMetrics()
        vis_rows := lm.visible_rows
        row_h_first := lm.row_h_first
        row_h_rest := lm.row_h_rest
        top_pad := lm.list_top_pad
        bottom_bar_h := lm.list_bottom_bar_h
        _check(bottom_bar_h == 0, "ListLayout: LIST_BOTTOM_BAR_H == 0", "bar_h=" . bottom_bar_h)
        max_off := Max(0, items15.Length - vis_rows)

        renderer.Render(_MakeRenderState("k", items15, 1, 1.0, 0), anchor200)
        st := renderer._last_list_state
        _check(st.selected_idx == 1 && st.scroll_offset == 0,
            "ListScroll: 初始 selected=1 scroll=0", "sel=" . st.selected_idx . ", scroll=" . st.scroll_offset)

        ; 悬停淡入淡出：公开 SetHoverForTest 驱动
        as_init := renderer.GetAlphaState()
        _check(as_init.input_cur_alpha == 128 && as_init.cur_alpha == 13,
            "HudFade: 双窗空闲初态 128/13", "in=" . as_init.input_cur_alpha . ", list=" . as_init.cur_alpha)
        renderer.SetHoverForTest(true, 75)
        as_mid_in := renderer.GetAlphaState()
        _check(as_mid_in.input_cur_alpha > 128 && as_mid_in.input_cur_alpha < 255 && as_mid_in.cur_alpha > 13 && as_mid_in.cur_alpha < 255,
            "HudFade: 悬停过渡中途双窗同步推进", "in=" . as_mid_in.input_cur_alpha . ", list=" . as_mid_in.cur_alpha)
        renderer.SetHoverForTest(true, 200)
        as_hover := renderer.GetAlphaState()
        lm_hover := renderer.GetLayoutMetrics()
        _check(as_hover.input_cur_alpha == 255 && as_hover.cur_alpha == 255 && !lm_hover.anim_active,
            "HudFade: 悬停完成双窗统一 255 且停表", "in=" . as_hover.input_cur_alpha . ", list=" . as_hover.cur_alpha . ", anim=" . lm_hover.anim_active)
        renderer.SetHoverForTest(false, 75)
        as_mid_out := renderer.GetAlphaState()
        _check(as_mid_out.input_cur_alpha > 128 && as_mid_out.input_cur_alpha < 255 && as_mid_out.cur_alpha > 13 && as_mid_out.cur_alpha < 255,
            "HudFade: 移出过渡中途双窗同步回落", "in=" . as_mid_out.input_cur_alpha . ", list=" . as_mid_out.cur_alpha)
        renderer.SetHoverForTest(false, 200)
        as_idle := renderer.GetAlphaState()
        lm_idle := renderer.GetLayoutMetrics()
        _check(as_idle.input_cur_alpha == 128 && as_idle.cur_alpha == 13 && !lm_idle.anim_active,
            "HudFade: 移出完成双窗回落 128/13 且停表", "in=" . as_idle.input_cur_alpha . ", list=" . as_idle.cur_alpha . ", anim=" . lm_idle.anim_active)

        renderer.RenderStatusOnly("无法连接到当前 CATIA 窗口", anchor200)
        as_flash := renderer.GetAlphaState()
        _check(as_flash.input_cur_alpha == 255, "HudFade: 错误/状态短闪保持 255 高清", "in=" . as_flash.input_cur_alpha)
        renderer.Render(_MakeRenderState("k", items15, 1, 1.0, 0), anchor200)
        st := renderer._last_list_state

        ; 1) 滚轮下滚 2 格：仅 scroll_offset 变，selected_idx 不变，输入框零重绘
        meta_sc0 := renderer.GetMeta()
        in_cnt0 := meta_sc0.in_render_count
        li_cnt0 := meta_sc0.list_render_count
        renderer.RenderListSelection(1, 2)
        _check(st.selected_idx == 1 && st.scroll_offset == 2,
            "ListScroll: RenderListSelection(1,2) 高亮不变 scroll=2", "sel=" . st.selected_idx . ", scroll=" . st.scroll_offset)
        meta_sc1 := renderer.GetMeta()
        _check(meta_sc1.in_render_count == in_cnt0,
            "ListScroll: 滚轮快路径输入框零重绘", "before=" . in_cnt0 . ", after=" . meta_sc1.in_render_count)
        _check(meta_sc1.list_render_count == li_cnt0 + 1,
            "ListScroll: 滚轮快路径列表重绘 1 次", "before=" . li_cnt0 . ", after=" . meta_sc1.list_render_count)

        ; 2) 越界 clamp
        renderer.RenderListSelection(1, 99)
        _check(st.scroll_offset == max_off, "ListScroll: scroll=99 clamp 到 max_off=" . max_off, "scroll=" . st.scroll_offset)
        renderer.RenderListSelection(1, -5)
        _check(st.scroll_offset == 0, "ListScroll: scroll=-5 clamp 到 0", "scroll=" . st.scroll_offset)

        ; 3) HitTestListItem 精确命中（行高/边距取自 GetLayoutMetrics）
        renderer.RenderListSelection(1, 3)
        rects := renderer.GetWindowRects()
        _check(rects.list.h == vis_rows * row_h_first + top_pad * 2,
            "ListLayout: cursor 列表高度扣除微栏", "h=" . rects.list.h . ", expected=" . (vis_rows * row_h_first + top_pad * 2))
        hit_y := rects.list.y + top_pad + row_h_first + Round(row_h_rest / 2)
        hit_mid := renderer.HitTestListItem(rects.list.x + 50, hit_y)
        _check(hit_mid == 5, "HitTestListItem: scroll=3 第 2 可见行 -> 5", "hit=" . hit_mid)
        hit_last := renderer.HitTestListItem(rects.list.x + 50, rects.list.y + top_pad + (vis_rows - 1) * row_h_first + Round(row_h_rest / 2))
        _check(hit_last == 3 + vis_rows, "HitTestListItem: scroll=3 最后可见行 -> " . (3 + vis_rows), "hit=" . hit_last)
        hit_edge := renderer.HitTestListItem(rects.list.x + 50, rects.list.y + rects.list.h)
        _check(hit_edge == 0, "HitTestListItem: 列表底边越界 -> 0", "hit=" . hit_edge)
        hit_out := renderer.HitTestListItem(rects.list.x - 10, rects.list.y + 10)
        _check(hit_out == 0, "HitTestListItem: 列表外 -> 0", "hit=" . hit_out)

        ; 4) IsPointInList
        in_hit := renderer.IsPointInList(rects.list.x + 50, rects.list.y + 10)
        out_hit := renderer.IsPointInList(rects.list.x - 10, rects.list.y + 10)
        inp_hit := renderer.IsPointInList(rects.input.x + 10, rects.input.y + 10)
        _check(in_hit == true && out_hit == false && inp_hit == false,
            "IsPointInList: 列表内 true / 列表外与输入框内 false",
            "in=" . in_hit . ", out=" . out_hit . ", input=" . inp_hit)

        ; 5) BlindTypingInput 状态机：新构造签名 + SetActiveWorkbench
        bt := BlindTypingInput("", renderer, "", "")
        bt.SetActiveWorkbench("CATAfrGeneralWks", "通用")
        bt.running := true
        bt.buffer := "k"
        bt.matches := items15
        bt.selected_idx := 1
        bt.scroll_offset := 0
        renderer.RenderListSelection(1, 0)
        Loop 9
            bt._MoveSelection(1)
        exp_sel := 1 + 9
        exp_scroll := exp_sel - vis_rows
        _check(bt.selected_idx == exp_sel && bt.scroll_offset == exp_scroll,
            "BlindTyping: 9 次移动 ensure visible -> sel=" . exp_sel . " scroll=" . exp_scroll,
            "sel=" . bt.selected_idx . ", scroll=" . bt.scroll_offset)
        _check(st.selected_idx == exp_sel && st.scroll_offset == exp_scroll,
            "BlindTyping: ensure visible 同步到列表状态",
            "sel=" . st.selected_idx . ", scroll=" . st.scroll_offset)
        bt._ScrollList(-1)
        _check(bt.scroll_offset == exp_scroll - 1 && bt.selected_idx == exp_sel,
            "BlindTyping: 滚轮上滚仅改 scroll 不改 selected",
            "sel=" . bt.selected_idx . ", scroll=" . bt.scroll_offset)
        bt._ScrollList(-1)
        bt._ScrollList(-1)
        _check(bt.scroll_offset == 0 && bt.selected_idx == exp_sel,
            "BlindTyping: 滚轮顶部 clamp 不回绕",
            "sel=" . bt.selected_idx . ", scroll=" . bt.scroll_offset)
        bt._ScrollList(1)
        _check(bt.scroll_offset == 1 && bt.selected_idx == exp_sel,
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

        ; 5d) 失败短闪保留原锚点
        renderer.Render(_MakeRenderState("k", items15, 1, 1.0, 0), anchor200)
        before_rect := renderer.GetWindowRects().input
        fail_r := _FailExecuteRecorder()
        bt.renderer := renderer
        bt.matcher := ""
        bt.on_execute := ObjBindMethod(fail_r, "OnExec")
        bt.buffer := "k"
        bt.matches := items15
        bt.selected_idx := 1
        bt.scroll_offset := 0
        bt.target_hwnd := 0
        bt.status_text := ""
        bt._anchor_rect := { x: 200, y: 200, w: before_rect.w, h: before_rect.h, scale: 1.0, work_area: wa96 }
        bt._Commit()
        after_rect := renderer.GetWindowRects().input
        ; 状态短闪为 34 DIP 单行卡片，锚点 x/y/w 应与提交前输入框一致（高度由 36 变 34 属正常）
        _check(fail_r.called == 1 && bt.buffer == "" && bt.matches.Length == 0 && after_rect.visible && after_rect.x == before_rect.x && after_rect.y == before_rect.y && after_rect.w == before_rect.w,
            "BlindTyping: 失败短闪保留原锚点",
            "called=" . fail_r.called . ", before=" . before_rect.x . "," . before_rect.y . "," . before_rect.w . "," . before_rect.h . ", after=" . after_rect.x . "," . after_rect.y . "," . after_rect.w . "," . after_rect.h)
        try SetTimer(bt._status_timer, 0)
        bt.status_text := ""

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

TestBottomDock() {
    _out("=== [7] Bottom Dock HUD ===")
    DpiMonitorHelper.EnablePerMonitorV2()
    renderer := ""
    destroyed := false
    try {
        wa96 := { left: 0, top: 0, right: 1920, bottom: 1080, dpi: 96, scale: 1.0 }
        anchor_bot := { x: 640, y: 962, w: 640, h: 38, scale: 1.0, work_area: wa96 }
        items15 := _MakeItems15()
        renderer := GdipLayeredRenderer({ dock_mode: "bottom", input_alpha: 128, list_alpha: 13, hover_alpha: 255, bottom_input_alpha: 165, bottom_list_alpha: 55, bottom_hover_alpha: 245 })

        meta := renderer.GetMeta()
        _check(meta.dock_mode == "bottom", "BottomDock: GetMeta().dock_mode == bottom", "dock_mode=" . meta.dock_mode)
        _check(meta.input_alpha == 165 && meta.list_idle_alpha == 55 && meta.list_hover_alpha == 245,
            "BottomDock: GetMeta bottom 双组 alpha == 165/55/245",
            "input=" . meta.input_alpha . ", idle=" . meta.list_idle_alpha . ", hover=" . meta.list_hover_alpha)

        lm := renderer.GetLayoutMetrics()
        _check(lm.dock_mode == "bottom" && lm.logical_width == 640 && lm.input_gap == 0 && lm.input_height == 38,
            "BottomDock: 布局指标 bottom / width=640 / gap=0 / input_h=38",
            "dock=" . lm.dock_mode . ", width=" . lm.logical_width . ", gap=" . lm.input_gap . ", input_h=" . lm.input_height)

        renderer.Render(_MakeRenderState("k", items15, 1, 1.0, 0), anchor_bot)
        rects := renderer.GetWindowRects()
        _check(rects.input.w == 640 && rects.input.h == 38,
            "BottomDock: 输入框窗口 640x38", "w=" . rects.input.w . ", h=" . rects.input.h)
        _check(rects.list.y + rects.list.h == rects.input.y && rects.list.w == 640,
            "BottomDock: 列表零间隙向上展开 (list.y+list.h == input.y)",
            "list_y=" . rects.list.y . ", list_h=" . rects.list.h . ", input_y=" . rects.input.y . ", list_w=" . rects.list.w)

        ; 仅 bottom alpha 热更新应跳过 GDI+ 重绘
        meta_pa0 := renderer.GetMeta()
        in_cnt_pa := meta_pa0.in_render_count
        li_cnt_pa := meta_pa0.list_render_count
        ok_pa := renderer.ApplyAppearance({ bottom_input_alpha: 150, bottom_list_alpha: 60, bottom_hover_alpha: 240 })
        meta_pa1 := renderer.GetMeta()
        _check(ok_pa && meta_pa1.in_render_count == in_cnt_pa && meta_pa1.list_render_count == li_cnt_pa,
            "BottomDock: 纯 bottom alpha 更新跳过 GDI+ 重绘",
            "in=" . in_cnt_pa . "->" . meta_pa1.in_render_count . ", list=" . li_cnt_pa . "->" . meta_pa1.list_render_count)
        ok_pa_back := renderer.ApplyAppearance({ bottom_input_alpha: 165, bottom_list_alpha: 55, bottom_hover_alpha: 245 })
        meta_pa2 := renderer.GetMeta()
        _check(ok_pa_back && meta_pa2.in_render_count == in_cnt_pa && meta_pa2.list_render_count == li_cnt_pa,
            "BottomDock: 恢复 bottom alpha 仍跳过 GDI+ 重绘",
            "in=" . in_cnt_pa . "->" . meta_pa2.in_render_count . ", list=" . li_cnt_pa . "->" . meta_pa2.list_render_count)

        ; Bottom 模式选中项变化同步刷新 Window A 内联预览；同选中项滚轮输入框零重绘
        meta_rs0 := renderer.GetMeta()
        renderer.RenderListSelection(2, 0)
        meta_rs1 := renderer.GetMeta()
        _check(IsObject(renderer._last_input_scene) && IsObject(renderer._last_input_scene.selected_item) && renderer._last_input_scene.selected_item.alias == "K2",
            "BottomDock: 选中项变化刷新输入框内联预览 K2",
            "alias=" . (IsObject(renderer._last_input_scene) && IsObject(renderer._last_input_scene.selected_item) ? renderer._last_input_scene.selected_item.alias : ""))
        _check(meta_rs1.in_render_count == meta_rs0.in_render_count + 1,
            "BottomDock: 选中项变化输入框重绘 1 次",
            "before=" . meta_rs0.in_render_count . ", after=" . meta_rs1.in_render_count)
        renderer.RenderListSelection(2, 2)
        meta_rs2 := renderer.GetMeta()
        _check(meta_rs2.in_render_count == meta_rs1.in_render_count,
            "BottomDock: 同选中项滚轮输入框零重绘",
            "before=" . meta_rs1.in_render_count . ", after=" . meta_rs2.in_render_count)

        ; Bottom 模式 HitTestListItem：列表填满窗口高度，底部向上编号
        renderer.Render(_MakeRenderState("k", items15, 1, 1.0, 3), anchor_bot)
        rects3 := renderer.GetWindowRects()
        lm3 := renderer.GetLayoutMetrics()
        _check(lm3.list_bottom_bar_h == 0, "BottomDock: list_bottom_bar_h == 0", "bar_h=" . lm3.list_bottom_bar_h)
        _check(rects3.list.h == lm3.visible_rows * lm3.row_h_first + lm3.list_top_pad * 2,
            "BottomDock: 列表高度扣除微栏", "h=" . rects3.list.h . ", expected=" . (lm3.visible_rows * lm3.row_h_first + lm3.list_top_pad * 2))
        hit_bar := renderer.HitTestListItem(rects3.list.x + 50, rects3.list.y - 1)
        _check(hit_bar == 0, "BottomDock: 列表顶部越界 HitTest -> 0", "hit=" . hit_bar)
        y_row0 := rects3.list.y + rects3.list.h - lm3.list_top_pad - Round(lm3.row_h_rest / 2)
        hit_row0 := renderer.HitTestListItem(rects3.list.x + 50, y_row0)
        _check(hit_row0 == 4, "BottomDock: HitTest 底端第 1 行 -> 4 (off+1)", "hit=" . hit_row0 . ", y=" . y_row0)
        y_row1 := rects3.list.y + rects3.list.h - lm3.list_top_pad - lm3.row_h_first - Round(lm3.row_h_rest / 2)
        hit_row1 := renderer.HitTestListItem(rects3.list.x + 50, y_row1)
        _check(hit_row1 == 5, "BottomDock: HitTest 底端第 2 行 -> 5 (off+2)", "hit=" . hit_row1 . ", y=" . y_row1)

        ; 状态短闪保持底部 640x38 与 hover_alpha 245
        renderer.RenderStatusOnly("已发送", anchor_bot)
        rects_st := renderer.GetWindowRects()
        as_st := renderer.GetAlphaState()
        _check(rects_st.input.w == 640 && rects_st.input.h == 38 && rects_st.input.y == 962 && as_st.input_cur_alpha == 245,
            "BottomDock: StatusFlash 保持 640x38 @ y=962 且 alpha=245",
            "w=" . rects_st.input.w . ", h=" . rects_st.input.h . ", y=" . rects_st.input.y . ", alpha=" . as_st.input_cur_alpha)

        ; 切回 cursor 恢复 cursor alpha 与 480/4 布局
        ok_cur := renderer.ApplyAppearance({ dock_mode: "cursor" })
        meta_cur := renderer.GetMeta()
        lm_cur := renderer.GetLayoutMetrics()
        _check(ok_cur && meta_cur.dock_mode == "cursor" && meta_cur.input_alpha == 128 && meta_cur.list_idle_alpha == 13 && meta_cur.list_hover_alpha == 255 && lm_cur.input_gap == 4 && lm_cur.logical_width == 480,
            "BottomDock: 切回 cursor 恢复 128/13/255 与 width=480/gap=4",
            "dock=" . meta_cur.dock_mode . ", input=" . meta_cur.input_alpha . ", idle=" . meta_cur.list_idle_alpha . ", hover=" . meta_cur.list_hover_alpha . ", gap=" . lm_cur.input_gap . ", width=" . lm_cur.logical_width)

        ; 切回 bottom 后验证 BlindTypingInput 底部翻转方向与 Tab +1
        ok_bot := renderer.ApplyAppearance({ dock_mode: "bottom" })
        meta_bot := renderer.GetMeta()
        _check(ok_bot && meta_bot.dock_mode == "bottom" && meta_bot.input_alpha == 165 && meta_bot.list_idle_alpha == 55 && meta_bot.list_hover_alpha == 245,
            "BottomDock: 切回 bottom 恢复 165/55/245",
            "dock=" . meta_bot.dock_mode . ", input=" . meta_bot.input_alpha . ", idle=" . meta_bot.list_idle_alpha . ", hover=" . meta_bot.list_hover_alpha)
        renderer.Render(_MakeRenderState("k", items15, 1, 1.0, 0), anchor_bot)
        bt := BlindTypingInput("", renderer, "", "")
        bt.buffer := "k"
        bt.matches := items15
        bt.selected_idx := 1
        bt.scroll_offset := 0
        bt._MoveSelectionVertical(-1)
        _check(bt.selected_idx == 2, "BottomDock: BlindTypingVertical(-1) Up -> idx 2", "sel=" . bt.selected_idx)
        bt._MoveSelectionVertical(1)
        _check(bt.selected_idx == 1, "BottomDock: BlindTypingVertical(1) Down -> idx 1", "sel=" . bt.selected_idx)
        bt._ScrollListVertical(-1)
        _check(bt.scroll_offset == 1, "BottomDock: BlindTypingVertical(-1) WheelUp -> scroll 1", "scroll=" . bt.scroll_offset)
        bt._ScrollListVertical(1)
        _check(bt.scroll_offset == 0, "BottomDock: BlindTypingVertical(1) WheelDown -> scroll 0", "scroll=" . bt.scroll_offset)
        bt._MoveSelection(1)
        _check(bt.selected_idx == 2, "BottomDock: BlindTyping Tab 仍为 +1 -> idx 2", "sel=" . bt.selected_idx)

        renderer.Hide()
        renderer.Destroy()
        destroyed := true
        _check(true, "BottomDock: Renderer Destroy 无崩溃")
    } catch as e {
        _check(false, "BottomDock: 流程", e.Message . " @ " . e.File . ":" . e.Line . " what=" . e.What)
    } finally {
        if (!destroyed && renderer != "" && IsObject(renderer)) {
            try renderer.Hide()
            try renderer.Destroy()
        }
    }
}

main() {
    _out("[INFO] UCLC HUD headless self-test")
    try {
        TestWorkbench()
    } catch as e {
        _check(false, "TestWorkbench 未捕获异常", e.Message . " @ " . e.File . ":" . e.Line . " what=" . e.What)
    }
    try {
        TestCommandIndex()
    } catch as e {
        _check(false, "TestCommandIndex 未捕获异常", e.Message . " @ " . e.File . ":" . e.Line . " what=" . e.What)
    }
    try {
        TestDpi()
    } catch as e {
        _check(false, "TestDpi 未捕获异常", e.Message . " @ " . e.File . ":" . e.Line . " what=" . e.What)
    }
    try {
        TestFocusGuard()
    } catch as e {
        _check(false, "TestFocusGuard 未捕获异常", e.Message . " @ " . e.File . ":" . e.Line . " what=" . e.What)
    }
    try {
        TestRenderer()
    } catch as e {
        _check(false, "TestRenderer 未捕获异常", e.Message . " @ " . e.File . ":" . e.Line . " what=" . e.What)
    }
    try {
        TestListScrollAndClick()
    } catch as e {
        _check(false, "TestListScrollAndClick 未捕获异常", e.Message . " @ " . e.File . ":" . e.Line . " what=" . e.What)
    }
    try {
        TestBottomDock()
    } catch as e {
        _check(false, "TestBottomDock 未捕获异常", e.Message . " @ " . e.File . ":" . e.Line . " what=" . e.What)
    }

    _out("[SUMMARY] PASS=" . g_passed . " FAIL=" . g_errors.Length)
    if (g_errors.Length > 0) {
        for err in g_errors
            _out("[ERROR] " . err)
    }
    ExitApp(g_errors.Length ? 1 : 0)
}

main()
