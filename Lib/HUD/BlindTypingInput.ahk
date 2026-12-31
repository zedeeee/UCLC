#Requires AutoHotkey v2.0
#Include DpiMonitorHelper.ahk
#Include GdipLayeredRenderer.ahk

class HudFocusGuard {
    static Evaluate(fg_hwnd := 0, mock_state := "") {
        if IsObject(mock_state) {
            in_catia := false
            is_dialog := false
            fg_class := ""
            is_enabled := true
            owner_hwnd := 0
            ctrl_class := ""
            if (mock_state is Map) {
                if mock_state.Has("in_catia_group")
                    in_catia := mock_state["in_catia_group"] ? true : false
                if mock_state.Has("is_dialog")
                    is_dialog := mock_state["is_dialog"] ? true : false
                if mock_state.Has("fg_class")
                    fg_class := StrLower(String(mock_state["fg_class"]))
                if mock_state.Has("is_enabled")
                    is_enabled := mock_state["is_enabled"] ? true : false
                if mock_state.Has("owner_hwnd")
                    owner_hwnd := mock_state["owner_hwnd"]
                if mock_state.Has("ctrl_class")
                    ctrl_class := StrLower(String(mock_state["ctrl_class"]))
            } else {
                if mock_state.HasProp("in_catia_group")
                    in_catia := mock_state.in_catia_group ? true : false
                if mock_state.HasProp("is_dialog")
                    is_dialog := mock_state.is_dialog ? true : false
                if mock_state.HasProp("fg_class")
                    fg_class := StrLower(String(mock_state.fg_class))
                if mock_state.HasProp("is_enabled")
                    is_enabled := mock_state.is_enabled ? true : false
                if mock_state.HasProp("owner_hwnd")
                    owner_hwnd := mock_state.owner_hwnd
                if mock_state.HasProp("ctrl_class")
                    ctrl_class := StrLower(String(mock_state.ctrl_class))
            }
            if (!is_dialog && (fg_class == "#32770" || !is_enabled || owner_hwnd != 0))
                is_dialog := true
            if (!in_catia)
                return { allow: false, reason: "NOT_CATIA", fg_hwnd: fg_hwnd, fg_class: fg_class, ctrl_class: ctrl_class }
            if (is_dialog)
                return { allow: false, reason: "DIALOG", fg_hwnd: fg_hwnd, fg_class: fg_class, ctrl_class: ctrl_class }
            if (this._IsEditControlClass(ctrl_class))
                return { allow: false, reason: "EDIT_CTRL", fg_hwnd: fg_hwnd, fg_class: fg_class, ctrl_class: ctrl_class }
            return { allow: true, reason: "VIEWPORT_OK", fg_hwnd: fg_hwnd, fg_class: fg_class, ctrl_class: ctrl_class }
        }

        fg_class := ""
        ctrl_class := ""
        if (!fg_hwnd)
            try fg_hwnd := DllCall("GetForegroundWindow", "Ptr")
        if (!fg_hwnd)
            fg_hwnd := WinExist("A")

        ; 确定性判断目标窗口是否属 CATIA：直接检查 fg_hwnd 自身进程名，
        ; 只有进程名查询失败时才回退 GroupCATIA，避免漏认第 2/3 个实例。
        in_catia := false
        proc_ok := false
        if (fg_hwnd) {
            try {
                pname := StrLower(WinGetProcessName("ahk_id " . fg_hwnd))
                if (pname != "") {
                    proc_ok := true
                    if (pname == "cnext.exe")
                        in_catia := true
                }
            } catch {
                proc_ok := false
            }
        }
        if (!proc_ok) {
            try {
                if WinActive("ahk_group GroupCATIA")
                    in_catia := true
            } catch {
            }
        }
        if (!fg_hwnd || !in_catia) {
            try {
                if (fg_hwnd)
                    fg_class := StrLower(WinGetClass("ahk_id " fg_hwnd))
            } catch {
            }
            return { allow: false, reason: "NOT_CATIA", fg_hwnd: fg_hwnd, fg_class: fg_class, ctrl_class: ctrl_class }
        }

        try fg_class := StrLower(WinGetClass("ahk_id " fg_hwnd))
        if (this._IsForegroundBlockedDialog(fg_hwnd, fg_class))
            return { allow: false, reason: "DIALOG", fg_hwnd: fg_hwnd, fg_class: fg_class, ctrl_class: ctrl_class }

        ctrl_hwnd := 0
        focus_arg := fg_hwnd ? ("ahk_id " . fg_hwnd) : "A"
        focus_val := ""
        try focus_val := ControlGetFocus(focus_arg)
        if (focus_val == "" && focus_arg != "A") {
            try focus_val := ControlGetFocus("A")
        }
        try {
            if (focus_val is Integer) {
                ctrl_hwnd := focus_val
            } else if (focus_val != "") {
                try ctrl_hwnd := ControlGetHwnd(String(focus_val), focus_arg)
                if (!ctrl_hwnd)
                    try ctrl_hwnd := ControlGetHwnd(String(focus_val), "A")
                if (!ctrl_hwnd)
                    ctrl_class := StrLower(String(focus_val))
            }
            if (ctrl_hwnd)
                ctrl_class := StrLower(WinGetClass("ahk_id " ctrl_hwnd))
        } catch {
        }
        if (this._IsEditControlClass(ctrl_class))
            return { allow: false, reason: "EDIT_CTRL", fg_hwnd: fg_hwnd, fg_class: fg_class, ctrl_class: ctrl_class }
        return { allow: true, reason: "VIEWPORT_OK", fg_hwnd: fg_hwnd, fg_class: fg_class, ctrl_class: ctrl_class }
    }

    static _IsForegroundBlockedDialog(fg_hwnd, fg_class := "") {
        if (StrLower(String(fg_class)) == "#32770")
            return true
        if (fg_hwnd && DllCall("IsWindow", "Ptr", fg_hwnd, "Int")) {
            if (!DllCall("IsWindowEnabled", "Ptr", fg_hwnd, "Int"))
                return true
            if (DllCall("GetWindow", "Ptr", fg_hwnd, "UInt", 4, "Ptr") != 0) ; GW_OWNER = 4
                return true
        }
        return false
    }

    static _IsEditControlClass(ctrl_class) {
        c := StrLower(String(ctrl_class))
        if (c == "")
            return false
        return (c == "edit" || c == "combolbox" || SubStr(c, 1, 8) == "richedit" || SubStr(c, 1, 8) == "combobox")
    }
}

class BlindTypingInput {
    static MAX_RESULTS := 50

    matcher := ""
    renderer := ""
    on_execute := ""
    on_repeat := ""
    on_resolve_wb := ""
    active_wb := "CATAfrGeneralWks"
    wb_display := ""
    buffer := ""
    matches := []
    selected_idx := 1
    scroll_offset := 0
    target_hwnd := 0
    running := false
    status_text := ""
    _anchor_rect := ""
    _dock_mode := "cursor"
    _focus_guard := ""
    _explicit_hk_set := ""
    _bound_hotkeys := []
    _wb_cache := Map()
    _active_fg_hwnd := 0
    _async_wb_hwnd := 0
    _status_timer := ""
    _async_wb_timer := ""
    _cond_letter := ""
    _cond_buf := ""
    _cond_empty_space := ""
    _cond_list_mouse := ""
    _cond_outside_lbtn := ""

    _running {
        get {
            return this.running
        }
        set {
            this.running := value
        }
    }

    _target_hwnd {
        get {
            return this.target_hwnd
        }
        set {
            this.target_hwnd := value
        }
    }

    _active_wb {
        get {
            return this.active_wb
        }
        set {
            this.active_wb := value
        }
    }

    _active_wb_display {
        get {
            return this.wb_display
        }
        set {
            this.wb_display := value
        }
    }

    focus_guard {
        get {
            return this._focus_guard
        }
        set {
            this._focus_guard := value
        }
    }

    __New(matcher, renderer, on_execute, on_repeat, on_resolve_wb := "", focus_guard := "", explicit_hotkeys := "") {
        this.matcher := matcher
        this.renderer := renderer
        this.on_execute := on_execute
        this.on_repeat := on_repeat
        this.on_resolve_wb := on_resolve_wb
        this._focus_guard := IsObject(focus_guard) ? focus_guard : HudFocusGuard
        this.active_wb := "CATAfrGeneralWks"
        this.wb_display := ""
        this.buffer := ""
        this.matches := []
        this.selected_idx := 1
        this.scroll_offset := 0
        this.target_hwnd := 0
        this.running := false
        this.status_text := ""
        this._anchor_rect := ""
        this._dock_mode := "cursor"
        if IsObject(this.renderer) && this.renderer.HasMethod("GetMeta") {
            try {
                meta := this.renderer.GetMeta()
                if IsObject(meta) {
                    dm := ""
                    if (meta is Map) {
                        if meta.Has("dock_mode")
                            dm := meta["dock_mode"]
                    } else if meta.HasProp("dock_mode") {
                        dm := meta.dock_mode
                    }
                    this._dock_mode := (StrLower(Trim(String(dm))) == "bottom") ? "bottom" : "cursor"
                }
            }
        }
        this._explicit_hk_set := Map()
        this._bound_hotkeys := []
        this._wb_cache := Map()
        this._active_fg_hwnd := 0
        this._async_wb_hwnd := 0
        this._cond_letter := ObjBindMethod(this, "_CondLetter")
        this._cond_buf := ObjBindMethod(this, "_CondBuf")
        this._cond_empty_space := ObjBindMethod(this, "_CondEmptySpace")
        this._cond_list_mouse := ObjBindMethod(this, "_CondListMouse")
        this._cond_outside_lbtn := ObjBindMethod(this, "_CondOutsideLbtn")
        this._status_timer := ObjBindMethod(this, "_OnStatusClear")
        this._async_wb_timer := ObjBindMethod(this, "_RunAsyncWbResolve")
        this.UpdateExplicitHotkeys(explicit_hotkeys)
        if IsObject(this.renderer) && this.renderer.HasMethod("SetHoverCallback")
            try this.renderer.SetHoverCallback(ObjBindMethod(this, "_OnHoverItem"))
    }

    _LogError(scope, e) {
        try {
            msg := String(scope)
            if IsObject(e) && e.HasProp("Message")
                msg .= ": " . String(e.Message)
            if IsSet(EventFlightRecorder) {
                try EventFlightRecorder.log("HUD", msg)
            }
        } catch {
        }
    }

    _AllowOf(res) {
        if !IsObject(res)
            return res ? true : false
        if res.HasProp("allow")
            return res.allow ? true : false
        if res.HasProp("allowed")
            return res.allowed ? true : false
        return false
    }

    _CondLetter(ThisHotkey := "") {
        if (!this.running)
            return false
        ; 显式单键只让出别名的后续字符；空缓冲区和组合键仍由命令处理。
        if (this._IsExplicitHotkey(ThisHotkey) && (!this.IsBuffering() || StrLen(ThisHotkey) != 1))
            return false
        res := this._focus_guard.Evaluate()
        return this._CanCaptureLetter(res)
    }

    _CanCaptureLetter(res := "") {
        if (!IsObject(res)) {
            if (!this.running)
                return false
            res := this._focus_guard.Evaluate()
        }
        return this._AllowOf(res)
    }

    _CondBuf(*) {
        return this.running && this.IsBuffering()
    }

    _CondEmptySpace(*) {
        return this._CanEmptySpaceRepeat()
    }

    _CanEmptySpaceRepeat() {
        if (!this.running || this.IsBuffering())
            return false
        res := this._focus_guard.Evaluate()
        return this._AllowOf(res)
    }

    _CondListMouse(*) {
        return this.running && this.IsBuffering() && this._IsCursorOverList()
    }

    _CondOutsideLbtn(*) {
        return this.running && this.IsBuffering() && !this._IsCursorOverList()
    }

    _IsCursorOverList() {
        if !IsObject(this.renderer)
            return false
        if !this.renderer.HasMethod("IsPointInList")
            return false
        try {
            pt := this._GetCursorScreenPos()
            return this.renderer.IsPointInList(pt.x, pt.y)
        } catch as e {
            this._LogError("cursor_over_list", e)
            return false
        }
    }

    IsBuffering() {
        return this.buffer != ""
    }

    SetActiveWorkbench(wb, display := "") {
        this.active_wb := wb
        this.wb_display := display
        if (this.IsBuffering()) {
            this.selected_idx := 1
            this.scroll_offset := 0
            this._Refresh(true)
        }
    }

    ShowStatusFlash(text, ms := 1600, anchor_rect := "") {
        try {
            this.status_text := text
            if (this.buffer != "") {
                this._Refresh(false)
            } else if IsObject(this.renderer) {
                logical_w := this._GetLogicalWidth()
                rect := ""
                if (IsObject(anchor_rect) && anchor_rect.HasProp("x") && anchor_rect.HasProp("y")) {
                    wa := ""
                    if (anchor_rect.HasProp("work_area") && IsObject(anchor_rect.work_area))
                        wa := anchor_rect.work_area
                    if !IsObject(wa)
                        wa := DpiMonitorHelper.GetWorkAreaAtPoint(anchor_rect.x, anchor_rect.y)
                    rect := {
                        x: anchor_rect.x,
                        y: anchor_rect.y,
                        w: anchor_rect.HasProp("w") ? anchor_rect.w : 0,
                        h: anchor_rect.HasProp("h") ? anchor_rect.h : 0,
                        scale: anchor_rect.HasProp("scale") ? anchor_rect.scale : wa.scale,
                        work_area: wa
                    }
                    if anchor_rect.HasProp("logical_w")
                        rect.logical_w := anchor_rect.logical_w
                } else {
                    rect := this._ComputeAnchor(this.target_hwnd ? this.target_hwnd : WinExist("A"), this._IsBottomDock() ? GdipLayeredRenderer.BOTTOM_INPUT_HEIGHT : 34)
                }
                if (this.renderer.HasMethod("RenderStatusOnly")) {
                    this.renderer.RenderStatusOnly(text, rect)
                } else if (this.renderer.HasMethod("Render")) {
                    logical_h := 62
                    try {
                        if this.renderer.HasMethod("ComputeLogicalHeight")
                            logical_h := this.renderer.ComputeLogicalHeight(0, true)
                    }
                    status_wa := rect.work_area
                    r2 := ""
                    if (this._IsBottomDock()) {
                        r2 := rect
                    } else {
                        r2 := DpiMonitorHelper.ComputeHudRect(rect.x, rect.y, logical_w, logical_h, 0, 0, status_wa)
                        r2.work_area := status_wa
                    }
                    this.renderer.Render({
                        query: "",
                        active_wb: this.active_wb,
                        active_wb_display: this.wb_display,
                        status_text: this.status_text,
                        items: [],
                        selected_idx: 1,
                        scroll_offset: 0,
                        total_count: 0,
                        click_through: true,
                        work_area: status_wa
                    }, r2)
                }
            }
            neg_ms := Max(1, ms)
            SetTimer(this._status_timer, -neg_ms)
        } catch as e {
            this._LogError("status_flash", e)
        }
    }

    _TryHotkey(key, fn, cond) {
        this._bound_hotkeys.Push({ hk: key, fn: fn, cond: cond })
        try Hotkey(key, fn, "On")
    }

    _IsExplicitHotkey(hk) {
        return this._explicit_hk_set.Has(StrLower(String(hk)))
    }

    UpdateExplicitHotkeys(explicit_hotkeys) {
        this._explicit_hk_set := Map()
        if (explicit_hotkeys is Map) {
            for k in explicit_hotkeys {
                key := StrLower(Trim(String(k)))
                if (key != "")
                    this._explicit_hk_set[key] := true
            }
        } else if (explicit_hotkeys is Array) {
            for v in explicit_hotkeys {
                key := StrLower(Trim(String(v)))
                if (key != "")
                    this._explicit_hk_set[key] := true
            }
        }
        if (this.running) {
            this._UnregisterHotkeys()
            this._RegisterHotkeys()
        }
    }

    _RegisterHotkeys() {
        this._bound_hotkeys := []
        try {
            HotIf(this._cond_letter)
            Loop 26 {
                ch := Chr(96 + A_Index)
                this._TryHotkey(ch, ObjBindMethod(this, "_OnChar", ch), this._cond_letter)
                up := "+" ch
                if (!this._IsExplicitHotkey(up))
                    this._TryHotkey(up, ObjBindMethod(this, "_OnChar", StrUpper(ch)), this._cond_letter)
            }

            HotIf(this._cond_buf)
            this._TryHotkey("*Space", ObjBindMethod(this, "_Commit"), this._cond_buf)
            this._TryHotkey("*Enter", ObjBindMethod(this, "_Commit"), this._cond_buf)
            this._TryHotkey("*Backspace", ObjBindMethod(this, "_Backspace"), this._cond_buf)
            this._TryHotkey("*Esc", ObjBindMethod(this, "Clear", "ESC"), this._cond_buf)
            this._TryHotkey("*Tab", ObjBindMethod(this, "_MoveSelection", 1), this._cond_buf)
            this._TryHotkey("*Down", ObjBindMethod(this, "_MoveSelectionVertical", 1), this._cond_buf)
            this._TryHotkey("*Up", ObjBindMethod(this, "_MoveSelectionVertical", -1), this._cond_buf)
            this._TryHotkey("~*RButton", ObjBindMethod(this, "Clear", "MOUSE_CLICK"), this._cond_buf)

            HotIf(this._cond_list_mouse)
            this._TryHotkey("*WheelUp", ObjBindMethod(this, "_ScrollListVertical", -1), this._cond_list_mouse)
            this._TryHotkey("*WheelDown", ObjBindMethod(this, "_ScrollListVertical", 1), this._cond_list_mouse)
            this._TryHotkey("*LButton", ObjBindMethod(this, "_ClickList"), this._cond_list_mouse)

            HotIf(this._cond_outside_lbtn)
            this._TryHotkey("~*LButton", ObjBindMethod(this, "Clear", "MOUSE_CLICK"), this._cond_outside_lbtn)

            HotIf(this._cond_empty_space)
            this._TryHotkey("Space", ObjBindMethod(this, "_Repeat"), this._cond_empty_space)
        } finally {
            try HotIf()
        }
    }

    _UnregisterHotkeys() {
        for item in this._bound_hotkeys {
            try {
                HotIf(item.cond)
                Hotkey(item.hk, item.fn, "Off")
            }
        }
        try HotIf()
        this._bound_hotkeys := []
    }

    Start() {
        if (this.running)
            return
        this.running := true
        if IsObject(this.renderer) && this.renderer.HasMethod("SetHoverCallback")
            try this.renderer.SetHoverCallback(ObjBindMethod(this, "_OnHoverItem"))
        this._RegisterHotkeys()
    }

    Stop() {
        this.running := false
        this._UnregisterHotkeys()
        if IsObject(this.renderer) && this.renderer.HasMethod("SetHoverCallback")
            try this.renderer.SetHoverCallback("")
        try SetTimer(this._status_timer, 0)
        try SetTimer(this._async_wb_timer, 0)
        this._async_wb_hwnd := 0
        this.status_text := ""
        this.Clear("STOP")
    }

    OnForegroundChanged(hwnd) {
        try {
            if (hwnd == this._active_fg_hwnd)
                return
            this._active_fg_hwnd := hwnd
            if (this.IsBuffering())
                this.Clear("WIN_SWITCH")
        } catch as e {
            this._LogError("foreground", e)
        }
    }

    _ResolveMatcherDisplay(id) {
        if (id == "" || !IsObject(this.matcher))
            return ""
        if this.matcher.HasMethod("GetWorkbenchDisplay") {
            try {
                return String(this.matcher.GetWorkbenchDisplay(id))
            } catch {
            }
        }
        return ""
    }

    _EntryGet(entry, key, default := "") {
        if !IsObject(entry)
            return default
        if (entry is Map)
            return entry.Has(key) ? entry[key] : default
        if entry.HasProp(key)
            return entry.%key%
        return default
    }

    _GetWbCacheEntry(hwnd) {
        if (!hwnd || !this._wb_cache.Has(hwnd))
            return ""
        entry := this._wb_cache[hwnd]
        if (!IsObject(entry))
            return ""
        tick := this._EntryGet(entry, "tick", 0)
        if (!IsNumber(tick))
            tick := 0
        if ((A_TickCount - tick) > 1500) {
            this._wb_cache.Delete(hwnd)
            return ""
        }
        return entry
    }

    _StoreWbCache(hwnd, id, display) {
        if (!hwnd)
            return
        this._wb_cache[hwnd] := { id: id, display: display, tick: A_TickCount }
        while (this._wb_cache.Count > 64) {
            oldest_key := ""
            oldest_tick := 0
            first := true
            for k, v in this._wb_cache {
                t := this._EntryGet(v, "tick", 0)
                if (!IsNumber(t))
                    t := 0
                if (first || t < oldest_tick) {
                    first := false
                    oldest_tick := t
                    oldest_key := k
                }
            }
            if (oldest_key == "")
                break
            this._wb_cache.Delete(oldest_key)
        }
    }

    _ResolveWbForFirstChar(target_hwnd) {
        entry := this._GetWbCacheEntry(target_hwnd)
        if IsObject(entry) {
            id := String(this._EntryGet(entry, "id", ""))
            if (id == "")
                id := "CATAfrGeneralWks"
            display := String(this._EntryGet(entry, "display", ""))
            if (display == "")
                display := this._ResolveMatcherDisplay(id)
            this.active_wb := id
            this.wb_display := display
            return
        }
        this.active_wb := "CATAfrGeneralWks"
        this.wb_display := ""
        if IsObject(this.on_resolve_wb) {
            this._async_wb_hwnd := target_hwnd
            SetTimer(this._async_wb_timer, -1)
        }
    }

    _RunAsyncWbResolve() {
        target_hwnd := this._async_wb_hwnd
        this._async_wb_hwnd := 0
        if (!target_hwnd || !IsObject(this.on_resolve_wb))
            return
        try {
            wb_info := this.on_resolve_wb.Call(target_hwnd)
            if !IsObject(wb_info)
                return
            id := ""
            display := ""
            if (wb_info is Map) {
                if wb_info.Has("id")
                    id := String(wb_info["id"])
                if wb_info.Has("display")
                    display := String(wb_info["display"])
            } else {
                if wb_info.HasProp("id")
                    id := String(wb_info.id)
                if wb_info.HasProp("display")
                    display := String(wb_info.display)
            }
            if (id == "" && display == "")
                return
            if (id == "")
                id := "CATAfrGeneralWks"
            if (display == "")
                display := this._ResolveMatcherDisplay(id)
            this._StoreWbCache(target_hwnd, id, display)
            if (this.IsBuffering() && this.target_hwnd == target_hwnd) {
                this.active_wb := id
                this.wb_display := display
                this._Refresh(true)
            }
        } catch as e {
            this._LogError("async_wb", e)
        }
    }

    _OnChar(ch, *) {
        try {
            try SetTimer(this._status_timer, 0)
            this.status_text := ""
            res := this._focus_guard.Evaluate()
            if (!this._AllowOf(res))
                return
            if (this.buffer == "") {
                target := res.fg_hwnd
                this.target_hwnd := target
                this._ResolveWbForFirstChar(target)
                rect := this._ComputeAnchor(target, 36)
                this._anchor_rect := rect
            }
            this.buffer .= ch
            this.selected_idx := 1
            this.scroll_offset := 0
            this._Refresh()
        } catch as e {
            this._LogError("on_char", e)
        }
    }

    _Backspace(*) {
        try {
            if (this.buffer == "")
                return
            this.buffer := SubStr(this.buffer, 1, StrLen(this.buffer) - 1)
            if (this.buffer == "") {
                this.Clear("BACKSPACE_EMPTY")
            } else {
                this.selected_idx := 1
                this.scroll_offset := 0
                this._Refresh()
            }
        } catch as e {
            this._LogError("backspace", e)
        }
    }

    _MoveSelectionVertical(screen_dir, *) {
        delta := this._IsBottomDock() ? -screen_dir : screen_dir
        this._MoveSelection(delta)
    }

    _ScrollListVertical(screen_dir, *) {
        delta := this._IsBottomDock() ? -screen_dir : screen_dir
        this._ScrollList(delta)
    }

    _MoveSelection(delta, *) {
        try {
            n := this.matches.Length
            if (n == 0)
                return
            idx := this.selected_idx + delta
            if (idx < 1)
                idx := n
            else if (idx > n)
                idx := 1
            this.selected_idx := idx
            vis_rows := GdipLayeredRenderer.VISIBLE_ROWS
            ; ensure visible：键盘移动后自动带动滚动视口
            if (idx < this.scroll_offset + 1)
                this.scroll_offset := idx - 1
            else if (idx > this.scroll_offset + vis_rows)
                this.scroll_offset := idx - vis_rows
            max_off := Max(0, n - vis_rows)
            if (this.scroll_offset < 0)
                this.scroll_offset := 0
            if (this.scroll_offset > max_off)
                this.scroll_offset := max_off
            if IsObject(this.renderer) && this.renderer.HasMethod("RenderListSelection")
                this.renderer.RenderListSelection(this.selected_idx, this.scroll_offset)
            else
                this._Refresh(false)
        } catch as e {
            this._LogError("move_selection", e)
        }
    }

    _ScrollList(delta, *) {
        try {
            vis_rows := GdipLayeredRenderer.VISIBLE_ROWS
            if (!this.IsBuffering() || this.matches.Length <= vis_rows)
                return
            max_off := this.matches.Length - vis_rows
            next := Max(0, Min(this.scroll_offset + delta, max_off))
            if (next == this.scroll_offset)
                return
            this.scroll_offset := next
            ; 仅滚动视口，绝不修改 selected_idx
            if IsObject(this.renderer) && this.renderer.HasMethod("RenderListSelection")
                this.renderer.RenderListSelection(this.selected_idx, this.scroll_offset)
        } catch as e {
            this._LogError("scroll_list", e)
        }
    }

    _ClickList(*) {
        try {
            if (!this.IsBuffering() || !IsObject(this.renderer) || !this.renderer.HasMethod("HitTestListItem"))
                return
            pt := this._GetCursorScreenPos()
            abs_idx := this.renderer.HitTestListItem(pt.x, pt.y)
            if (abs_idx >= 1 && abs_idx <= this.matches.Length) {
                this.selected_idx := abs_idx
                this._Commit()
            }
        } catch as e {
            this._LogError("click_list", e)
        }
    }

    _OnHoverItem(abs_idx) {
        try {
            if (!this.IsBuffering() || abs_idx < 1 || abs_idx > this.matches.Length)
                return
            if (abs_idx == this.selected_idx)
                return
            this.selected_idx := abs_idx
            if IsObject(this.renderer) && this.renderer.HasMethod("RenderListSelection")
                this.renderer.RenderListSelection(this.selected_idx, this.scroll_offset)
        } catch as e {
            this._LogError("hover_item", e)
        }
    }

    _Commit(*) {
        try {
            hwnd := this.target_hwnd
            anchor := this._anchor_rect
            entry := ""
            if (this.matches.Length >= this.selected_idx && this.selected_idx >= 1)
                entry := this.matches[this.selected_idx]
            this.Clear("COMMIT")
            if IsObject(entry) {
                res := ""
                if IsObject(this.on_execute)
                    res := this.on_execute.Call(entry, hwnd)
                if IsObject(res) {
                    ok := res.HasProp("ok") ? (res.ok ? true : false) : false
                    silent := res.HasProp("silent") ? (res.silent ? true : false) : false
                    msg := res.HasProp("msg") ? String(res.msg) : ""
                    if (!ok && !silent)
                        this.ShowStatusFlash(msg, 2000, anchor)
                    else if (ok && !silent && msg != "")
                        this.ShowStatusFlash(msg, 1200, anchor)
                }
            } else {
                this.ShowStatusFlash("没有匹配的命令", 1200, anchor)
            }
        } catch as e {
            this._LogError("commit", e)
        }
    }

    _GetEmptySpaceMode() {
        if !IsSet(AppSettings)
            return ""
        try {
            cfg := AppSettings.config_obj
            if !IsObject(cfg)
                return ""
            general := ""
            key_general := "通用"
            if (cfg is Map) {
                if cfg.Has(key_general)
                    general := cfg[key_general]
            } else if cfg.HasProp(key_general) {
                general := cfg.%key_general%
            }
            if !IsObject(general)
                return ""
            if (general is Map)
                return general.Has("EmptySpaceMode") ? String(general["EmptySpaceMode"]) : ""
            if general.HasProp("EmptySpaceMode")
                return String(general.EmptySpaceMode)
        } catch {
        }
        return ""
    }

    _Repeat(*) {
        try {
            res_focus := this._focus_guard.Evaluate()
            if (!this._AllowOf(res_focus))
                return
            this.Clear("COMMIT")
            if (this._GetEmptySpaceMode() == "ctrl_y") {
                SendInput("^y")
                return
            }
            target := res_focus.fg_hwnd
            if IsObject(this.on_repeat) {
                res := this.on_repeat.Call(target)
                if IsObject(res) {
                    ok := res.HasProp("ok") ? (res.ok ? true : false) : false
                    silent := res.HasProp("silent") ? (res.silent ? true : false) : false
                    msg := res.HasProp("msg") ? String(res.msg) : ""
                    if (!ok && !silent && msg != "")
                        this.ShowStatusFlash(msg, 2000)
                    else if (ok && !silent && msg != "")
                        this.ShowStatusFlash(msg, 1200)
                }
            }
        } catch as e {
            this._LogError("repeat", e)
        }
    }

    _GetLogicalWidth() {
        if (this._IsBottomDock())
            return DpiMonitorHelper.BOTTOM_LOGICAL_WIDTH
        return GdipLayeredRenderer.LOGICAL_WIDTH
    }

    _IsBottomDock() {
        return this._dock_mode == "bottom"
    }

    _ComputeAnchor(target_hwnd := 0, logical_h := 36) {
        if (this._IsBottomDock()) {
            bw := DpiMonitorHelper.BOTTOM_LOGICAL_WIDTH
            bh := GdipLayeredRenderer.BOTTOM_INPUT_HEIGHT
            return DpiMonitorHelper.ComputeCatiaBottomAnchor(target_hwnd, bw, bh)
        }
        pt := this._GetCursorScreenPos()
        wa := DpiMonitorHelper.GetWorkAreaAtPoint(pt.x, pt.y)
        rect := DpiMonitorHelper.ComputeHudRect(pt.x, pt.y, this._GetLogicalWidth(), logical_h, 16, 20, wa)
        rect.work_area := wa
        return rect
    }

    _GetCursorScreenPos() {
        x := 0
        y := 0
        try {
            pt := Buffer(8, 0)
            if DllCall("GetCursorPos", "Ptr", pt.Ptr, "Int") {
                x := NumGet(pt, 0, "Int")
                y := NumGet(pt, 4, "Int")
            }
        } catch {
        }
        return { x: x, y: y }
    }

    _OnStatusClear() {
        try {
            this.status_text := ""
            if (this.buffer == "") {
                if IsObject(this.renderer) && this.renderer.HasMethod("Hide")
                    this.renderer.Hide()
            } else {
                this._Refresh(false)
            }
        } catch as e {
            this._LogError("status_clear", e)
        }
    }

    _Refresh(rematch := true) {
        try {
            if (rematch) {
                this.selected_idx := 1
                this.scroll_offset := 0
                res := ""
                if IsObject(this.matcher) && this.matcher.HasMethod("Match")
                    res := this.matcher.Match(this.buffer, this.active_wb, BlindTypingInput.MAX_RESULTS)
                this.matches := (res is Array) ? res : []
            }

            logical_h := 120
            if IsObject(this.renderer) {
                try {
                    if this.renderer.HasMethod("ComputeLogicalHeight")
                        logical_h := this.renderer.ComputeLogicalHeight(this.matches.Length)
                }
            }
            rect := this._anchor_rect
            if !IsObject(rect)
                rect := this._ComputeAnchor(this.target_hwnd, logical_h)
            work_area := (IsObject(rect) && rect.HasProp("work_area")) ? rect.work_area : ""

            if IsObject(this.renderer) && this.renderer.HasMethod("Render") {
                this.renderer.Render({
                    query: this.buffer,
                    active_wb: this.active_wb,
                    active_wb_display: this.wb_display,
                    status_text: this.status_text,
                    items: this.matches,
                    selected_idx: this.selected_idx,
                    scroll_offset: this.scroll_offset,
                    total_count: this.matches.Length,
                    click_through: true,
                    work_area: work_area
                }, rect)
            }
        } catch as e {
            this._LogError("refresh", e)
        }
    }

    Clear(reason := "", *) {
        this._anchor_rect := ""
        this.buffer := ""
        this.matches := []
        this.selected_idx := 1
        this.scroll_offset := 0
        this.target_hwnd := 0
        if (this.status_text == "" && IsObject(this.renderer)) {
            try {
                if this.renderer.HasMethod("Hide")
                    this.renderer.Hide()
            }
        }
    }

    ApplyAppearance(cfg) {
        if IsObject(cfg) {
            dm := ""
            has_dm := false
            if (cfg is Map) {
                if cfg.Has("dock_mode") {
                    dm := cfg["dock_mode"]
                    has_dm := true
                }
            } else if cfg.HasProp("dock_mode") {
                dm := cfg.dock_mode
                has_dm := true
            }
            if (has_dm)
                this._dock_mode := (StrLower(Trim(String(dm))) == "bottom") ? "bottom" : "cursor"
        }
        if IsObject(this.renderer) && this.renderer.HasMethod("ApplyAppearance")
            return this.renderer.ApplyAppearance(cfg)
        return false
    }
}

class _HudAppSettingsMatcher {
    Match(query, active_wb, max_results) {
        if !IsSet(AppSettings)
            return []
        try {
            res := AppSettings.MatchHud(query, active_wb, max_results)
            return (res is Array) ? res : []
        } catch as e {
            try {
                if IsSet(EventFlightRecorder) {
                    EventFlightRecorder.log("HUD", "MatchHud failed: " . e.Message)
                }
            } catch {
            }
        }
        return []
    }

    GetWorkbenchDisplay(wb_id) {
        if !IsSet(AppSettings)
            return ""
        try {
            return String(AppSettings.GetWbShortName(wb_id))
        } catch as e {
            try {
                if IsSet(EventFlightRecorder) {
                    EventFlightRecorder.log("HUD", "GetWbShortName failed: " . e.Message)
                }
            } catch {
            }
        }
        return ""
    }
}

class HudRuntime {
    static _controller := ""
    static _renderer := ""
    static _preview_renderer := ""
    static _explicit_hotkeys := ""

    static IsRunning() {
        return IsObject(this._controller)
    }

    static ShowPreview(cfg, state, anchor_rect := "", force_hover := false) {
        try {
            if !IsObject(this._preview_renderer) {
                this._preview_renderer := GdipLayeredRenderer(cfg)
                this._preview_renderer.SetPreviewHover(force_hover, false)
            } else {
                this._preview_renderer.SetPreviewHover(force_hover, false)
                this._preview_renderer.ApplyAppearance(cfg)
            }
            this._preview_renderer.Render(state, anchor_rect)
            return true
        } catch as e {
            this._LogError("show_preview", e)
            this.HidePreview()
            return false
        }
    }

    static HidePreview() {
        if IsObject(this._preview_renderer) {
            try this._preview_renderer.Hide()
            try this._preview_renderer.Destroy()
        }
        this._preview_renderer := ""
    }

    ; 在 HotIf 阶段让出单键，不吞掉输入后再模拟补发。
    static CanRunSingleKey(power_input_hwnd := unset) {
        if (this.IsRunning())
            return !this._controller.IsBuffering()

        ; 非 HUD 模式下，Space 提交的是 Power-Input 中已有的文本。
        if !IsSet(power_input_hwnd)
            power_input_hwnd := CATIAWindow.get_power_input_edit_hwnd()
        if (power_input_hwnd) {
            try return ControlGetText(power_input_hwnd) == ""
        }
        return true
    }

    static SetExplicitHotkeys(hk_map) {
        this._explicit_hotkeys := hk_map
        if IsObject(this._controller)
            this._controller.UpdateExplicitHotkeys(hk_map)
    }

    static SyncWithSettings() {
        active := false
        if IsSet(AppSettings) {
            try {
                active := AppSettings.IsHudActive() ? true : false
            } catch as e {
                this._LogError("hud_active", e)
                active := false
            }
        }
        if (!active) {
            this.Stop()
            return
        }

        if IsObject(this._controller) {
            try {
                if this._controller.HasMethod("ApplyAppearance")
                    this._controller.ApplyAppearance(AppSettings.GetHudConfig())
            } catch as e {
                this._LogError("apply_appearance", e)
            }
            try {
                this._controller.UpdateExplicitHotkeys(this._explicit_hotkeys)
            } catch as e {
                this._LogError("explicit_hotkeys", e)
            }
            return
        }

        try {
            cfg := ""
            try cfg := AppSettings.GetHudConfig()
            renderer := _LazyHudRendererProxy(() => GdipLayeredRenderer(AppSettings.GetHudConfig()), cfg)
            matcher := _HudAppSettingsMatcher()
            on_exec := ""
            on_rep := ""
            on_res := ""
            if IsSet(CommandEngine) {
                on_exec := ObjBindMethod(CommandEngine, "execute_hud_entry")
                on_rep := ObjBindMethod(CommandEngine, "repeat_last_hud")
                on_res := ObjBindMethod(CommandEngine, "resolve_hud_workbench")
            }
            controller := BlindTypingInput(matcher, renderer, on_exec, on_rep, on_res, HudFocusGuard, this._explicit_hotkeys)
            this._renderer := renderer
            this._controller := controller
            controller.Start()
        } catch as e {
            this._LogError("sync_start", e)
            this.Stop()
        }
    }

    static OnForegroundChanged(hwnd) {
        if IsObject(this._controller) {
            try {
                this._controller.OnForegroundChanged(hwnd)
            } catch as e {
                this._LogError("foreground", e)
            }
        }
    }

    static Stop() {
        if IsObject(this._controller) {
            try {
                this._controller.Stop()
            } catch {
            }
        }
        this._controller := ""
        if IsObject(this._renderer) {
            try {
                this._renderer.Destroy()
            } catch {
            }
        }
        this._renderer := ""
        this.HidePreview()
    }

    static Shutdown() {
        this.Stop()
    }

    static _LogError(scope, e) {
        try {
            msg := String(scope)
            if IsObject(e) && e.HasProp("Message")
                msg .= ": " . String(e.Message)
            if IsSet(EventFlightRecorder) {
                try EventFlightRecorder.log("HUD", msg)
            }
        } catch {
        }
    }
}

class _LazyHudRendererProxy {
    __New(factory, cfg := "") {
        this._factory := factory
        this._inner := ""
        this._pending_cfg := ""
        this._pending_hover := ""
        this._pending_hover_set := false
        this._pending_hover_cb := ""
        this._pending_hover_cb_set := false
        this._dock_mode := "cursor"
        this._destroyed := false
        if IsObject(cfg)
            this.ApplyAppearance(cfg)
    }

    _Ensure() {
        if (this._destroyed)
            return ""
        if IsObject(this._inner)
            return this._inner
        inner := this._factory.Call()
        this._inner := inner
        if (this._pending_hover_cb_set) {
            try inner.SetHoverCallback(this._pending_hover_cb)
            this._pending_hover_cb_set := false
        }
        if IsObject(this._pending_cfg) {
            try inner.ApplyAppearance(this._pending_cfg)
            this._pending_cfg := ""
        }
        if (this._pending_hover_set) {
            try inner.SetPreviewHover(this._pending_hover, false)
            this._pending_hover_set := false
        }
        return this._inner
    }

    hwnd {
        get {
            return IsObject(this._inner) ? this._inner.hwnd : 0
        }
    }

    input_hwnd {
        get {
            return IsObject(this._inner) ? this._inner.input_hwnd : 0
        }
    }

    list_hwnd {
        get {
            return IsObject(this._inner) ? this._inner.list_hwnd : 0
        }
    }

    input_render_count {
        get {
            return IsObject(this._inner) ? this._inner.input_render_count : 0
        }
    }

    list_render_count {
        get {
            return IsObject(this._inner) ? this._inner.list_render_count : 0
        }
    }

    GetMeta() {
        if IsObject(this._inner)
            return this._inner.GetMeta()
        return {
            name: "GDI+ DWM-Dual (lazy)",
            dock_mode: this._dock_mode,
            input_hwnd: 0,
            list_hwnd: 0,
            hwnd: 0,
            input_alpha: 128,
            list_idle_alpha: 13,
            list_hover_alpha: 255,
            dwm_corner_hr: -1,
            dwm_border_hr: -1,
            text_hint: 5,
            font_size: 12,
            in_render_count: 0,
            list_render_count: 0
        }
    }

    GetHwnd() {
        return IsObject(this._inner) ? this._inner.GetHwnd() : 0
    }

    IsVisible() {
        return IsObject(this._inner) ? this._inner.IsVisible() : false
    }

    GetRect() {
        if !IsObject(this._inner)
            return { x: 0, y: 0, w: 0, h: 0 }
        if this._inner.HasMethod("GetRect")
            return this._inner.GetRect()
        if this._inner.HasMethod("GetWindowRects")
            return this._inner.GetWindowRects().input
        return { x: 0, y: 0, w: 0, h: 0 }
    }

    ComputeInputLogicalHeight(status_only := false) {
        if IsObject(this._inner)
            return this._inner.ComputeInputLogicalHeight(status_only)
        if (this._dock_mode == "bottom")
            return GdipLayeredRenderer.BOTTOM_INPUT_HEIGHT
        return status_only ? 34 : 36
    }

    ComputeListLogicalHeight(item_count) {
        if IsObject(this._inner)
            return this._inner.ComputeListLogicalHeight(item_count)
        if (item_count < 0)
            item_count := 0
        area_h := (item_count > 0) ? (Min(item_count, GdipLayeredRenderer.VISIBLE_ROWS) * GdipLayeredRenderer.ROW_H_FIRST + GdipLayeredRenderer.LIST_TOP_PAD * 2) : 26
        return area_h + GdipLayeredRenderer.LIST_BOTTOM_BAR_H
    }

    ComputeLogicalHeight(item_count, status_only := false) {
        if IsObject(this._inner)
            return this._inner.ComputeLogicalHeight(item_count, status_only)
        if (status_only)
            return this.ComputeInputLogicalHeight(true)
        gap := (this._dock_mode == "bottom") ? 0 : GdipLayeredRenderer.INPUT_GAP
        return this.ComputeInputLogicalHeight(false) + gap + this.ComputeListLogicalHeight(item_count)
    }

    Render(state, anchor_rect := "", only_list := false) {
        inner := this._Ensure()
        if !IsObject(inner)
            return
        inner.Render(state, anchor_rect, only_list)
    }

    RenderStatusOnly(text, anchor_rect := "") {
        inner := this._Ensure()
        if !IsObject(inner)
            return
        inner.RenderStatusOnly(text, anchor_rect)
    }

    RenderListSelection(selected_idx, scroll_offset := -1) {
        if IsObject(this._inner)
            this._inner.RenderListSelection(selected_idx, scroll_offset)
    }

    Hide() {
        if IsObject(this._inner)
            this._inner.Hide()
    }

    SetClickThrough(enable := true) {
        if IsObject(this._inner)
            this._inner.SetClickThrough(enable)
    }

    SetHoverCallback(fn) {
        if IsObject(this._inner) {
            this._inner.SetHoverCallback(fn)
            return
        }
        this._pending_hover_cb := fn
        this._pending_hover_cb_set := true
    }

    SetPreviewHover(active, apply_now := true) {
        if IsObject(this._inner)
            return this._inner.SetPreviewHover(active, apply_now)
        if (this._destroyed)
            return false
        this._pending_hover := active ? true : false
        this._pending_hover_set := true
        return true
    }

    ApplyAppearance(cfg) {
        if (this._destroyed)
            return false
        if IsObject(this._inner)
            return this._inner.ApplyAppearance(cfg)
        if !IsObject(cfg)
            return false
        has_dm := false
        dm := ""
        if (cfg is Map) {
            if cfg.Has("dock_mode") {
                dm := cfg["dock_mode"]
                has_dm := true
            }
        } else if cfg.HasProp("dock_mode") {
            dm := cfg.dock_mode
            has_dm := true
        }
        if (has_dm && Trim(String(dm)) != "")
            this._dock_mode := (StrLower(Trim(String(dm))) == "bottom") ? "bottom" : "cursor"
        this._pending_cfg := cfg
        return true
    }

    IsPointInList(screen_x, screen_y) {
        if IsObject(this._inner)
            return this._inner.IsPointInList(screen_x, screen_y)
        return false
    }

    HitTestListItem(screen_x, screen_y) {
        if IsObject(this._inner)
            return this._inner.HitTestListItem(screen_x, screen_y)
        return 0
    }

    UpdateHover() {
        if IsObject(this._inner) && this._inner.HasMethod("UpdateHover")
            return this._inner.UpdateHover()
        return false
    }

    StepFade() {
        if IsObject(this._inner) && this._inner.HasMethod("StepFade")
            return this._inner.StepFade()
    }

    Stop() {
        if IsObject(this._inner) && this._inner.HasMethod("Stop")
            return this._inner.Stop()
    }

    Destroy() {
        if (this._destroyed)
            return
        this._destroyed := true
        inner := this._inner
        this._inner := ""
        if IsObject(inner) {
            try inner.Destroy()
        }
        this._pending_cfg := ""
        this._pending_hover := ""
        this._pending_hover_set := false
        this._pending_hover_cb := ""
        this._pending_hover_cb_set := false
    }

    __Delete() {
        try this.Destroy()
    }
}
