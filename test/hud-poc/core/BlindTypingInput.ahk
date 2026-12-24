#Requires AutoHotkey v2.0
#Include DpiMonitorHelper.ahk
#Include FocusGuard.ahk

class BlindTypingInput {
    matcher := ""
    renderer := ""
    on_execute := ""
    on_repeat := ""
    metrics := ""
    active_wb := "CATAfrGeneralWks"
    wb_display := ""
    on_resolve_wb := ""
    ttl_ms := 0
    mode_tag := "DRY"
    buffer := ""
    matches := []
    selected_idx := 1
    scroll_offset := 0
    target_hwnd := 0
    running := false
    status_text := ""
    _has_anchor := false
    _anchor_rect := ""
    _win_event_hook := 0
    _cb_win_event := 0
    _status_timer := ""
    _cond_letter := ""
    _cond_buf := ""
    _cond_empty_space := ""
    _cond_list_mouse := ""
    _cond_outside_lbtn := ""

    __New(matcher, renderer, on_execute, on_repeat, metrics := "", active_wb := "CATAfrGeneralWks", on_resolve_wb := "", ttl_ms := 0) {
        this.matcher := matcher
        this.renderer := renderer
        this.on_execute := on_execute
        this.on_repeat := on_repeat
        this.metrics := metrics
        this.active_wb := active_wb
        this.on_resolve_wb := on_resolve_wb
        this.ttl_ms := ttl_ms
        this.wb_display := ""
        this.mode_tag := "DRY"
        this.buffer := ""
        this.matches := []
        this.selected_idx := 1
        this.scroll_offset := 0
        this.target_hwnd := 0
        this.running := false
        this.status_text := ""
        this._has_anchor := false
        this._anchor_rect := ""
        this._win_event_hook := 0
        this._cb_win_event := 0
        this._cond_letter := ObjBindMethod(this, "_CondLetter")
        this._cond_buf := ObjBindMethod(this, "_CondBuf")
        this._cond_empty_space := ObjBindMethod(this, "_CondEmptySpace")
        this._cond_list_mouse := ObjBindMethod(this, "_CondListMouse")
        this._cond_outside_lbtn := ObjBindMethod(this, "_CondOutsideLbtn")
        this._status_timer := ObjBindMethod(this, "_OnStatusClear")
        if IsObject(this.renderer) && this.renderer.HasMethod("SetHoverCallback")
            try this.renderer.SetHoverCallback(ObjBindMethod(this, "_OnHoverItem"))
    }

    _CondLetter(*) {
        return this._CanCaptureLetter()
    }

    _CondBuf(*) {
        return this.running && this.IsBuffering()
    }

    _CondEmptySpace(*) {
        return this._CanEmptySpaceRepeat()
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
        } catch {
            return false
        }
    }

    IsBuffering() {
        return this.buffer != ""
    }

    SetModeTag(tag) {
        this.mode_tag := tag
        if (this.IsBuffering())
            this._Refresh(false)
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

    ShowStatusFlash(text, ms := 1600) {
        try {
            this.status_text := text
            if (this.buffer != "") {
                this._Refresh(false)
            } else if IsObject(this.renderer) {
                pt := this._GetCursorScreenPos()
                wa := DpiMonitorHelper.GetWorkAreaAtPoint(pt.x, pt.y)
                if (IsObject(this._anchor_rect) && this._anchor_rect.HasProp("work_area"))
                    wa := this._anchor_rect.work_area
                logical_w := this._GetLogicalWidth()
                if this.renderer.HasMethod("RenderStatusOnly") {
                    rect := DpiMonitorHelper.ComputeHudRect(pt.x, pt.y, logical_w, 34, 16, 20, wa)
                    rect.work_area := wa
                    this.renderer.RenderStatusOnly(text, rect)
                } else {
                    logical_h := 62
                    try logical_h := this.renderer.ComputeLogicalHeight(0, true)
                    rect := DpiMonitorHelper.ComputeHudRect(pt.x, pt.y, logical_w, logical_h, 16, 20, wa)
                    rect.work_area := wa
                    this.renderer.Render({
                        buffer: "",
                        wb_tag: this.active_wb,
                        wb_display: this.wb_display,
                        mode_tag: this.mode_tag,
                        status_text: this.status_text,
                        items: [],
                        selected_idx: 1,
                        click_through: true,
                        work_area: wa
                    }, rect)
                }
            }
            ms2 := Max(1, ms)
            SetTimer(this._status_timer, -ms2)
        } catch {
        }
    }

    _CanCaptureLetter() {
        res := FocusGuard.Evaluate("", false)
        if (!res.allowed && (res.reason == "EDIT_CTRL" || res.reason == "DIALOG_32770"))
            FocusGuard.Evaluate("BLOCKED", true, true)
        return this.running && res.allowed
    }

    _CanEmptySpaceRepeat() {
        if (!this.running || this.IsBuffering())
            return false
        return FocusGuard.Evaluate("", false).allowed
    }

    _TryHotkey(key, fn) {
        try Hotkey(key, fn, "On")
    }

    Start() {
        if (this.running)
            return
        this.running := true

        HotIf(this._cond_letter)
        Loop 26 {
            ch := Chr(96 + A_Index)
            this._TryHotkey(ch, ObjBindMethod(this, "_OnChar", ch))
            this._TryHotkey("+" ch, ObjBindMethod(this, "_OnChar", StrUpper(ch)))
        }

        HotIf(this._cond_buf)
        this._TryHotkey("*Space", ObjBindMethod(this, "_Commit"))
        this._TryHotkey("*Enter", ObjBindMethod(this, "_Commit"))
        this._TryHotkey("*Backspace", ObjBindMethod(this, "_Backspace"))
        this._TryHotkey("*Esc", ObjBindMethod(this, "Clear", "ESC"))
        this._TryHotkey("*Tab", ObjBindMethod(this, "_MoveSelection", 1))
        this._TryHotkey("*Down", ObjBindMethod(this, "_MoveSelection", 1))
        this._TryHotkey("*Up", ObjBindMethod(this, "_MoveSelection", -1))
        this._TryHotkey("~*RButton", ObjBindMethod(this, "Clear", "MOUSE_CLICK"))

        HotIf(this._cond_list_mouse)
        this._TryHotkey("*WheelUp", ObjBindMethod(this, "_ScrollList", -1))
        this._TryHotkey("*WheelDown", ObjBindMethod(this, "_ScrollList", 1))
        this._TryHotkey("*LButton", ObjBindMethod(this, "_ClickList"))

        HotIf(this._cond_outside_lbtn)
        this._TryHotkey("~*LButton", ObjBindMethod(this, "Clear", "MOUSE_CLICK"))

        HotIf(this._cond_empty_space)
        this._TryHotkey("Space", ObjBindMethod(this, "_Repeat"))

        HotIf()

        try {
            this._cb_win_event := CallbackCreate(ObjBindMethod(this, "_OnWinEvent"), "F", 7)
            this._win_event_hook := DllCall("SetWinEventHook", "UInt", 3, "UInt", 3, "Ptr", 0, "Ptr", this._cb_win_event, "UInt", 0, "UInt", 0, "UInt", 2, "Ptr")
        } catch {
            this._cb_win_event := 0
            this._win_event_hook := 0
        }
    }

    _OnWinEvent(hHook, event, hwnd, idObject, idChild, thread, time) {
        try {
            if !this.IsBuffering()
                return
            if (!hwnd || hwnd == this.target_hwnd)
                return
            if IsObject(this.renderer) {
                for prop in ["hwnd", "input_hwnd", "list_hwnd"] {
                    own_hwnd := 0
                    try own_hwnd := this.renderer.%prop%
                    if (own_hwnd && hwnd == own_hwnd)
                        return
                }
            }
            this.Clear("WIN_SWITCH")
        } catch {
        }
    }

    _OnChar(ch, *) {
        try {
            try SetTimer(this._status_timer, 0)
            this.status_text := ""
            res := FocusGuard.Evaluate(ch, true)
            if (!res.allowed)
                return
            if (this.buffer == "") {
                this.target_hwnd := res.fg_hwnd
                if (IsObject(this.on_resolve_wb)) {
                    try {
                        wb_info := this.on_resolve_wb.Call(res.fg_hwnd)
                        if IsObject(wb_info) {
                            has_id := (wb_info is Map) ? wb_info.Has("id") : wb_info.HasProp("id")
                            has_display := (wb_info is Map) ? wb_info.Has("display") : wb_info.HasProp("display")
                            if (has_id && has_display) {
                                this.active_wb := String((wb_info is Map) ? wb_info["id"] : wb_info.id)
                                this.wb_display := String((wb_info is Map) ? wb_info["display"] : wb_info.display)
                            }
                        }
                    } catch {
                    }
                }
                pt := this._GetCursorScreenPos()
                wa := DpiMonitorHelper.GetWorkAreaAtPoint(pt.x, pt.y)
                rect := DpiMonitorHelper.ComputeHudRect(pt.x, pt.y, this._GetLogicalWidth(), 36, 16, 20, wa)
                rect.work_area := wa
                this._anchor_rect := rect
                this._has_anchor := true
            }
            this.buffer .= ch
            this.selected_idx := 1
            this.scroll_offset := 0
            this._Refresh()
        } catch {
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
        } catch {
        }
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
            ; ensure visible：键盘移动后自动带动滚动视口
            if (idx < this.scroll_offset + 1)
                this.scroll_offset := idx - 1
            else if (idx > this.scroll_offset + 8)
                this.scroll_offset := idx - 8
            max_off := Max(0, n - 8)
            if (this.scroll_offset < 0)
                this.scroll_offset := 0
            if (this.scroll_offset > max_off)
                this.scroll_offset := max_off
            if IsObject(this.renderer) && this.renderer.HasMethod("RenderListSelection")
                this.renderer.RenderListSelection(this.selected_idx, this.scroll_offset)
            else
                this._Refresh(false)
        } catch {
        }
    }

    _ScrollList(delta, *) {
        try {
            if (!this.IsBuffering() || this.matches.Length <= 8)
                return
            max_off := this.matches.Length - 8
            next := Max(0, Min(this.scroll_offset + delta, max_off))
            if (next == this.scroll_offset)
                return
            this.scroll_offset := next
            ; 仅滚动视口，绝不修改 selected_idx
            if IsObject(this.renderer) && this.renderer.HasMethod("RenderListSelection")
                this.renderer.RenderListSelection(this.selected_idx, this.scroll_offset)
        } catch {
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
        } catch {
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
        } catch {
        }
    }

    _Commit(*) {
        try {
            hwnd := this.target_hwnd
            entry := ""
            if (this.matches.Length >= this.selected_idx && this.selected_idx >= 1)
                entry := this.matches[this.selected_idx]
            this.Clear("COMMIT")
            if IsObject(entry) {
                res := this.on_execute.Call(entry, hwnd)
                if IsObject(res) {
                    should_flash := !res.ok || ((!res.HasProp("silent") || !res.silent) && res.HasProp("msg") && res.msg != "")
                    if (should_flash)
                        this.ShowStatusFlash(res.msg, res.ok ? 1200 : 1800)
                }
            } else {
                this.ShowStatusFlash("没有匹配的命令", 1200)
            }
        } catch {
        }
    }

    _Repeat(*) {
        try {
            res_focus := FocusGuard.Evaluate("Space(Repeat)", true)
            if (res_focus.allowed) {
                this.Clear("COMMIT")
                res := this.on_repeat.Call(res_focus.fg_hwnd)
                if IsObject(res) {
                    should_flash := !res.ok || ((!res.HasProp("silent") || !res.silent) && res.HasProp("msg") && res.msg != "")
                    if (should_flash)
                        this.ShowStatusFlash(res.msg, res.ok ? 1200 : 1800)
                }
            }
        } catch {
        }
    }

    _GetLogicalWidth() {
        w := 520
        if IsObject(this.renderer) {
            try {
                if this.renderer.HasProp("LOGICAL_WIDTH") && this.renderer.LOGICAL_WIDTH > 0
                    w := this.renderer.LOGICAL_WIDTH
            } catch {
            }
        }
        return w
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
                if IsObject(this.renderer)
                    this.renderer.Hide()
            } else {
                this._Refresh(false)
            }
        } catch {
        }
    }

    _Refresh(rematch := true) {
        try {
            match_us := 0.0
            if (rematch) {
                this.selected_idx := 1
                this.scroll_offset := 0
                t0 := 0
                if IsObject(this.metrics)
                    t0 := this.metrics.BeginTick()
                this.matches := this.matcher.Match(this.buffer, this.active_wb, 50)
                if IsObject(this.metrics)
                    match_us := this.metrics.ElapsedUs(t0)
            }

            logical_h := 120
            if IsObject(this.renderer) {
                try logical_h := this.renderer.ComputeLogicalHeight(this.matches.Length)
            }
            rect := this._anchor_rect
            if !IsObject(rect) {
                pt := this._GetCursorScreenPos()
                wa := DpiMonitorHelper.GetWorkAreaAtPoint(pt.x, pt.y)
                rect := DpiMonitorHelper.ComputeHudRect(pt.x, pt.y, this._GetLogicalWidth(), logical_h, 16, 20, wa)
                rect.work_area := wa
            }
            work_area := (IsObject(rect) && rect.HasProp("work_area")) ? rect.work_area : ""

            fg_before := 0
            try fg_before := DllCall("GetForegroundWindow", "Ptr")
            t1 := 0
            if IsObject(this.metrics)
                t1 := this.metrics.BeginTick()
            this.renderer.Render({
                buffer: this.buffer,
                wb_tag: this.active_wb,
                wb_display: this.wb_display,
                mode_tag: this.mode_tag,
                status_text: this.status_text,
                items: this.matches,
                selected_idx: this.selected_idx,
                scroll_offset: this.scroll_offset,
                click_through: true,
                work_area: work_area
            }, rect)
            render_us := 0.0
            if IsObject(this.metrics)
                render_us := this.metrics.ElapsedUs(t1)
            fg_after := 0
            try fg_after := DllCall("GetForegroundWindow", "Ptr")
            if IsObject(this.metrics)
                this.metrics.RecordFrame(match_us, render_us, fg_before, fg_after)
        } catch {
        }
    }

    Clear(reason := "", *) {
        this._has_anchor := false
        this._anchor_rect := ""
        this.buffer := ""
        this.matches := []
        this.selected_idx := 1
        this.scroll_offset := 0
        this.target_hwnd := 0
        if (this.status_text == "" && IsObject(this.renderer)) {
            try this.renderer.Hide()
        }
    }

    Stop() {
        this.running := false
        try {
            HotIf(this._cond_letter)
            Loop 26 {
                ch := Chr(96 + A_Index)
                try Hotkey(ch, "Off")
                try Hotkey("+" ch, "Off")
            }
            HotIf(this._cond_buf)
            for k in ["*Space", "*Enter", "*Backspace", "*Esc", "*Tab", "*Down", "*Up", "~*RButton"] {
                try Hotkey(k, "Off")
            }
            HotIf(this._cond_list_mouse)
            for k in ["*WheelUp", "*WheelDown", "*LButton"] {
                try Hotkey(k, "Off")
            }
            HotIf(this._cond_outside_lbtn)
            try Hotkey("~*LButton", "Off")
            HotIf(this._cond_empty_space)
            try Hotkey("Space", "Off")
            HotIf()
        } catch {
            try HotIf()
        }

        if IsObject(this.renderer) && this.renderer.HasMethod("SetHoverCallback")
            try this.renderer.SetHoverCallback("")

        try SetTimer(this._status_timer, 0)

        if (this._win_event_hook) {
            try DllCall("UnhookWinEvent", "Ptr", this._win_event_hook)
            this._win_event_hook := 0
        }
        if (this._cb_win_event) {
            try CallbackFree(this._cb_win_event)
            this._cb_win_event := 0
        }

        this.status_text := ""
        this.Clear("STOP")
    }
}
