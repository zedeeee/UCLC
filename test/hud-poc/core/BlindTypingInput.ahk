#Requires AutoHotkey v2.0
#Include DpiMonitorHelper.ahk
#Include FocusGuard.ahk

class BlindTypingInput {
    matcher := ""
    renderer := ""
    on_execute := ""
    on_repeat := ""
    metrics := ""
    active_wb := "CATAifAssemblyWkb"
    ttl_ms := 2500
    mode_tag := "DRY"
    buffer := ""
    matches := []
    selected_idx := 1
    target_hwnd := 0
    running := false
    status_text := ""
    _win_event_hook := 0
    _cb_win_event := 0
    _ttl_timer := ""
    _status_timer := ""
    _cond_letter := ""
    _cond_buf := ""
    _cond_empty_space := ""

    __New(matcher, renderer, on_execute, on_repeat, metrics := "", active_wb := "CATAifAssemblyWkb", ttl_ms := 2500) {
        this.matcher := matcher
        this.renderer := renderer
        this.on_execute := on_execute
        this.on_repeat := on_repeat
        this.metrics := metrics
        this.active_wb := active_wb
        this.ttl_ms := ttl_ms
        this.mode_tag := "DRY"
        this.buffer := ""
        this.matches := []
        this.selected_idx := 1
        this.target_hwnd := 0
        this.running := false
        this.status_text := ""
        this._win_event_hook := 0
        this._cb_win_event := 0
        this._cond_letter := ObjBindMethod(this, "_CondLetter")
        this._cond_buf := ObjBindMethod(this, "_CondBuf")
        this._cond_empty_space := ObjBindMethod(this, "_CondEmptySpace")
        this._ttl_timer := ObjBindMethod(this, "_OnTtlExpire")
        this._status_timer := ObjBindMethod(this, "_OnStatusClear")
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

    IsBuffering() {
        return this.buffer != ""
    }

    SetModeTag(tag) {
        this.mode_tag := tag
        if (this.IsBuffering())
            this._Refresh(false)
    }

    SetActiveWorkbench(wb) {
        this.active_wb := wb
        if (this.IsBuffering()) {
            this.selected_idx := 1
            this._Refresh(true)
        }
    }

    ShowStatusFlash(text, ms := 1200) {
        try {
            this.status_text := text
            if (this.buffer != "") {
                this._Refresh(false)
            } else if IsObject(this.renderer) {
                logical_h := 62
                try logical_h := this.renderer.ComputeLogicalHeight(0, true)
                logical_w := this._GetLogicalWidth()
                pt := this._GetCursorScreenPos()
                rect := DpiMonitorHelper.ComputeHudRect(pt.x, pt.y, logical_w, logical_h)
                this.renderer.Render({
                    buffer: "",
                    wb_tag: this.active_wb,
                    mode_tag: this.mode_tag,
                    status_text: this.status_text,
                    items: [],
                    selected_idx: 1,
                    click_through: true
                }, rect)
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
        this._TryHotkey("~*LButton", ObjBindMethod(this, "Clear", "MOUSE_CLICK"))
        this._TryHotkey("~*RButton", ObjBindMethod(this, "Clear", "MOUSE_CLICK"))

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
            rend_hwnd := 0
            if IsObject(this.renderer) {
                try rend_hwnd := this.renderer.hwnd
            }
            if (hwnd != rend_hwnd)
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
            if (this.buffer == "")
                this.target_hwnd := res.fg_hwnd
            this.buffer .= ch
            this.selected_idx := 1
            this._ResetTtl()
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
                this._ResetTtl()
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
            this._ResetTtl()
            this._Refresh(false)
        } catch {
        }
    }

    _Commit(*) {
        try {
            hwnd := this.target_hwnd
            entry := ""
            if (this.matches.Length >= this.selected_idx && this.selected_idx >= 1)
                entry := this.matches[this.selected_idx]
            raw_buf := this.buffer
            this.Clear("COMMIT")
            if IsObject(entry)
                this.on_execute.Call(entry, hwnd)
            else
                this.ShowStatusFlash("[无匹配] " raw_buf, 1000)
        } catch {
        }
    }

    _Repeat(*) {
        try {
            res := FocusGuard.Evaluate("Space(Repeat)", true)
            if (res.allowed)
                this.on_repeat.Call(res.fg_hwnd)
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

    _ResetTtl() {
        ttl := this.ttl_ms
        if (ttl < 1)
            ttl := 1
        try SetTimer(this._ttl_timer, -ttl)
    }

    _OnTtlExpire() {
        try {
            if (this.buffer != "")
                this.Clear("TTL")
        } catch {
        }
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
                t0 := 0
                if IsObject(this.metrics)
                    t0 := this.metrics.BeginTick()
                this.matches := this.matcher.Match(this.buffer, this.active_wb, 8)
                if IsObject(this.metrics)
                    match_us := this.metrics.ElapsedUs(t0)
            }

            logical_h := 120
            if IsObject(this.renderer) {
                try logical_h := this.renderer.ComputeLogicalHeight(this.matches.Length)
            }
            logical_w := this._GetLogicalWidth()
            pt := this._GetCursorScreenPos()
            rect := DpiMonitorHelper.ComputeHudRect(pt.x, pt.y, logical_w, logical_h)

            fg_before := 0
            try fg_before := DllCall("GetForegroundWindow", "Ptr")
            t1 := 0
            if IsObject(this.metrics)
                t1 := this.metrics.BeginTick()
            this.renderer.Render({
                buffer: this.buffer,
                wb_tag: this.active_wb,
                mode_tag: this.mode_tag,
                status_text: this.status_text,
                items: this.matches,
                selected_idx: this.selected_idx,
                click_through: true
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
        try SetTimer(this._ttl_timer, 0)
        this.buffer := ""
        this.matches := []
        this.selected_idx := 1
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
            for k in ["*Space", "*Enter", "*Backspace", "*Esc", "*Tab", "*Down", "*Up", "~*LButton", "~*RButton"] {
                try Hotkey(k, "Off")
            }
            HotIf(this._cond_empty_space)
            try Hotkey("Space", "Off")
            HotIf()
        } catch {
            try HotIf()
        }

        try SetTimer(this._ttl_timer, 0)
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
