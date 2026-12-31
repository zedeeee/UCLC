#Requires AutoHotkey v2.0
#Include "CatiaIntelClient.ahk"

; CommandCaptureHook: zero-injection UI signal hook for CATIA command capture.
; Owns an isolated ~*LButton hotkey, a dedicated out-of-context WinEvent hook,
; and cached one-shot debounce / periodic poll timers. All hooks and timers are
; injectable via opts so headless tests can prove zero leftovers after Stop.
; Never touches the global WinEventHook and never injects into CATIA.

class CommandCaptureHook {
    _intel := ""
    _sampler := ""
    _on_events_cb := ""
    _active := false
    _hotkey_registered := false
    _win_event_installed := false
    _win_event_handle := ""
    _poll_timer_armed := false
    _debounce_timer_armed := false
    _sampler_started := false
    _pending_click := ""
    _last_error := ""

    _hotkey_fn := ""
    _win_event_install_fn := ""
    _win_event_remove_fn := ""
    _timer_fn := ""
    _window_at_cursor_fn := ""
    _is_catia_fn := ""
    _get_window_info_fn := ""
    _clock_fn := ""
    _win_event_dedupe := ""

    _on_lbutton_cb := ""
    _on_probe_timer_cb := ""
    _on_poll_timer_cb := ""
    _on_win_event_cb := ""
    _hotif_cb := ""

    __New(intel_client, on_events_cb := "", opts := "") {
        this._intel := intel_client
        this._on_events_cb := on_events_cb
        this._active := false
        this._hotkey_registered := false
        this._win_event_installed := false
        this._win_event_handle := ""
        this._poll_timer_armed := false
        this._debounce_timer_armed := false
        this._sampler_started := false
        this._pending_click := ""
        this._last_error := ""
        this._clock_fn := ""
        this._win_event_dedupe := Map()

        this._hotkey_fn := ObjBindMethod(this, "_DefaultHotkey")
        this._win_event_install_fn := ObjBindMethod(this, "_DefaultWinEventInstall")
        this._win_event_remove_fn := ObjBindMethod(this, "_DefaultWinEventRemove")
        this._timer_fn := ObjBindMethod(this, "_DefaultTimer")
        this._window_at_cursor_fn := ObjBindMethod(this, "_DefaultWindowAtCursor")
        this._is_catia_fn := ObjBindMethod(this, "_DefaultIsCatia")
        this._get_window_info_fn := ObjBindMethod(this, "_DefaultGetWindowInfo")

        fn := this._PickOpt(opts, "hotkey_fn")
        if IsObject(fn)
            this._hotkey_fn := fn
        fn := this._PickOpt(opts, "win_event_install_fn")
        if IsObject(fn)
            this._win_event_install_fn := fn
        fn := this._PickOpt(opts, "win_event_remove_fn")
        if IsObject(fn)
            this._win_event_remove_fn := fn
        fn := this._PickOpt(opts, "timer_fn")
        if IsObject(fn)
            this._timer_fn := fn
        fn := this._PickOpt(opts, "window_at_cursor_fn")
        if IsObject(fn)
            this._window_at_cursor_fn := fn
        fn := this._PickOpt(opts, "is_catia_fn")
        if IsObject(fn)
            this._is_catia_fn := fn
        fn := this._PickOpt(opts, "get_window_info_fn")
        if IsObject(fn)
            this._get_window_info_fn := fn
        this._clock_fn := this._PickOpt(opts, "clock_fn")

        this._hotif_cb := (*) => this._active
        this._on_lbutton_cb := ObjBindMethod(this, "_OnLButton")
        this._on_probe_timer_cb := ObjBindMethod(this, "_OnProbeTimer")
        this._on_poll_timer_cb := ObjBindMethod(this, "_OnPollTimer")
        this._on_win_event_cb := ObjBindMethod(this, "_OnWinEvent")

        injected_sampler := this._PickOpt(opts, "sampler")
        if IsObject(injected_sampler) {
            this._sampler := injected_sampler
            if !IsObject(this._intel) {
                try this._intel := this._sampler._intel
            }
        } else {
            sampler_opts := Map("is_catia_fn", this._is_catia_fn)
            clock_fn := this._PickOpt(opts, "clock_fn")
            if IsObject(clock_fn)
                sampler_opts["clock_fn"] := clock_fn
            this._sampler := CommandCaptureSampler(intel_client, sampler_opts)
        }
    }

    IsActive() {
        return this._active ? true : false
    }

    Start() {
        if this._active
            return true
        if !IsObject(this._sampler)
            return false
        if IsObject(this._win_event_dedupe)
            this._win_event_dedupe.Clear()
        try {
            if HasMethod(this._sampler, "ResetSession")
                this._sampler.ResetSession()
            if !this._sampler.Start() {
                try this.Stop()
                return false
            }
            this._sampler_started := true

            this._hotkey_fn.Call("~*LButton", this._on_lbutton_cb, "On")
            this._hotkey_registered := true

            handle := this._win_event_install_fn.Call(this._on_win_event_cb)
            this._win_event_handle := handle
            this._win_event_installed := true

            this._timer_fn.Call(this._on_poll_timer_cb, 120)
            this._poll_timer_armed := true

            this._active := true
            return true
        } catch Error as e {
            this._last_error := e.Message
            try this.Stop()
            return false
        }
    }

    Stop() {
        was_active := this._active
        this._active := false
        try {
            if this._poll_timer_armed {
                this._poll_timer_armed := false
                try this._timer_fn.Call(this._on_poll_timer_cb, 0)
            }
            if this._debounce_timer_armed {
                this._debounce_timer_armed := false
                try this._timer_fn.Call(this._on_probe_timer_cb, 0)
            }
            if this._win_event_installed {
                this._win_event_installed := false
                handle := this._win_event_handle
                this._win_event_handle := ""
                try this._win_event_remove_fn.Call(handle)
            }
            if this._hotkey_registered {
                this._hotkey_registered := false
                try this._hotkey_fn.Call("~*LButton", this._on_lbutton_cb, "Off")
            }
        } finally {
            this._pending_click := ""
            if (was_active || this._sampler_started) {
                this._sampler_started := false
                try {
                    if IsObject(this._sampler)
                        this._sampler.Stop()
                }
            }
        }
        return true
    }

    Dispose() {
        return this.Stop()
    }

    __Delete() {
        try this.Dispose()
    }

    ; -------------------------------------------------------------------------
    ; Input / timer / WinEvent callbacks
    ; -------------------------------------------------------------------------

    _OnLButton(*) {
        if !this._active
            return
        hwnd := 0
        try hwnd := Integer(this._window_at_cursor_fn.Call())
        catch Error as e {
            this._last_error := e.Message
            return
        }
        if !hwnd
            return
        is_catia := false
        try is_catia := this._is_catia_fn.Call(hwnd) ? true : false
        catch Error as e {
            this._last_error := e.Message
            return
        }
        if !is_catia
            return

        info := ""
        try info := this._get_window_info_fn.Call(hwnd)
        catch Error as e {
            this._last_error := e.Message
            return
        }
        root_hwnd := Integer(this._Pick(info, "root_hwnd", hwnd))
        if !root_hwnd
            root_hwnd := Integer(hwnd)
        pid := Integer(this._Pick(info, "pid", 0))
        ctrl_class := String(this._Pick(info, "class", ""))
        this._pending_click := Map(
            "hwnd", Integer(hwnd),
            "root_hwnd", root_hwnd,
            "pid", pid,
            "class", ctrl_class
        )
        this._debounce_timer_armed := true
        try {
            this._timer_fn.Call(this._on_probe_timer_cb, -50)
        } catch Error as e {
            this._debounce_timer_armed := false
            this._last_error := e.Message
        }
    }

    _OnProbeTimer() {
        this._debounce_timer_armed := false
        if !this._active
            return
        ctx := this._pending_click
        this._pending_click := ""
        if !(ctx is Map)
            return
        if !IsObject(this._sampler)
            return
        root_hwnd := Integer(ctx["root_hwnd"])
        pid := Integer(ctx["pid"])
        ctrl_class := ""
        if ctx.Has("class")
            ctrl_class := String(ctx["class"])

        labels := []
        if IsObject(this._intel) {
            probe_res := ""
            try probe_res := this._intel.ToolbarProbeWindow(root_hwnd, false, true)
            catch Error as e {
                this._last_error := e.Message
            }
            labels := this._ExtractProbeLabels(probe_res)
        }
        for button_label in labels {
            try this._sampler.EmitToolbarDiff(pid, root_hwnd, button_label, "")
            catch Error as e {
                this._last_error := e.Message
            }
        }
        try this._sampler.EmitClick(pid, root_hwnd, "", ctrl_class)
        catch Error as e {
            this._last_error := e.Message
        }
    }

    _OnWinEvent(hHook, event, hwnd, idObject := 0, idChild := 0, *) {
        try {
            if (event != 0x0003 && event != 0x0010 && event != 0x8002)
                return
            if (idObject != 0 || idChild != 0)
                return
            if !this._active || !hwnd
                return
            if !this._IsCatiaHwnd(hwnd)
                return
            info := ""
            try info := this._get_window_info_fn.Call(hwnd)
            catch Error as e {
                this._last_error := e.Message
                return
            }
            title := Trim(String(this._Pick(info, "title", "")))
            if (title == "")
                return
            if (event == 0x8002 || event == 0x0003) {
                root_hwnd := Integer(this._Pick(info, "root_hwnd", hwnd))
                if !root_hwnd
                    root_hwnd := Integer(hwnd)
                if (root_hwnd != Integer(hwnd))
                    return
                is_visible := this._Pick(info, "is_visible", true) ? true : false
                if !is_visible
                    return
                if (InStr(StrUpper(title), "CATIA V5") == 1)
                    return
                if !this._ShouldEmitWinEventSignal(hwnd, title)
                    return
            }
            pid := Integer(this._Pick(info, "pid", 0))
            if !IsObject(this._sampler)
                return
            try this._sampler.EmitDialogOpen(pid, hwnd, title, "")
            catch Error as e {
                this._last_error := e.Message
            }
        } catch Error as e {
            this._last_error := e.Message
        }
    }

    _NowMs() {
        if IsObject(this._clock_fn) {
            try return Integer(this._clock_fn.Call())
            catch Error as e {
                this._last_error := e.Message
            }
        }
        return A_TickCount
    }

    _ShouldEmitWinEventSignal(hwnd, title) {
        now_ms := this._NowMs()
        if !IsObject(this._win_event_dedupe)
            this._win_event_dedupe := Map()
        key := Integer(hwnd) . "`n" . title
        if this._win_event_dedupe.Has(key) {
            last_ms := Integer(this._win_event_dedupe[key])
            if (now_ms - last_ms < 800)
                return false
        }
        this._win_event_dedupe[key] := now_ms
        return true
    }

    _OnPollTimer() {
        if !this._active || !IsObject(this._sampler)
            return
        poll_res := ""
        try poll_res := this._sampler.PollNewEvents(64)
        catch Error as e {
            this._last_error := e.Message
            return
        }
        ev_list := this._ExtractEvents(poll_res)
        if !(ev_list is Array) || ev_list.Length == 0
            return
        cb := this._on_events_cb
        if !IsObject(cb)
            return
        try cb.Call(ev_list)
        catch Error as e {
            this._last_error := e.Message
        }
    }

    ; -------------------------------------------------------------------------
    ; Probe / result helpers
    ; -------------------------------------------------------------------------

    _ExtractProbeLabels(probe_res) {
        labels := []
        seen := Map()
        if !IsObject(probe_res)
            return labels
        if !CommandCaptureHook._ResultOk(probe_res)
            return labels
        data := this._Pick(probe_res, "data", "")
        if !IsObject(data)
            return labels

        diff := this._Pick(data, "diff", "")
        if IsObject(diff) {
            for key in ["activated", "changed"] {
                arr := this._Pick(diff, key, "")
                if !(arr is Array)
                    continue
                for btn in arr {
                    label := Trim(String(this._Pick(btn, "label", "")))
                    if (label == "")
                        continue
                    lk := StrLower(label)
                    if seen.Has(lk)
                        continue
                    seen[lk] := true
                    labels.Push(label)
                }
            }
            return labels
        }
        buttons := this._Pick(data, "buttons", "")
        if (buttons is Array) {
            for btn in buttons {
                active := this._Pick(btn, "active", false)
                pressed := this._Pick(btn, "l1_pressed", false)
                if !(active ? true : false) && !(pressed ? true : false)
                    continue
                label := Trim(String(this._Pick(btn, "label", "")))
                if (label == "")
                    continue
                lk := StrLower(label)
                if seen.Has(lk)
                    continue
                seen[lk] := true
                labels.Push(label)
            }
        }
        return labels
    }

    _ExtractEvents(poll_res) {
        if (poll_res is Array)
            return poll_res
        if !IsObject(poll_res)
            return []
        if !CommandCaptureHook._ResultOk(poll_res)
            return []
        data := this._Pick(poll_res, "data", "")
        if !IsObject(data)
            return []
        events := this._Pick(data, "events", "")
        if (events is Array)
            return events
        return []
    }

    _IsCatiaHwnd(hwnd) {
        fn := this._is_catia_fn
        if !IsObject(fn)
            return false
        try {
            return fn.Call(hwnd) ? true : false
        } catch Error as e {
            this._last_error := e.Message
            return false
        }
    }

    static _ResultOk(res) {
        if !IsObject(res)
            return false
        if (res is Map)
            return (res.Has("ok") && res["ok"]) ? true : false
        return (ObjHasOwnProp(res, "ok") && res.ok) ? true : false
    }

    _PickOpt(opts, key) {
        if !IsObject(opts)
            return ""
        if (opts is Map)
            return opts.Has(key) ? opts[key] : ""
        if (HasProp(opts, key) || ObjHasOwnProp(opts, key))
            return opts.%key%
        return ""
    }

    _Pick(obj, key, default := "") {
        if !IsObject(obj)
            return default
        if (obj is Map)
            return obj.Has(key) ? obj[key] : default
        if (HasProp(obj, key) || ObjHasOwnProp(obj, key))
            return obj.%key%
        return default
    }

    ; -------------------------------------------------------------------------
    ; Default adapters (real OS hooks; all injectable for tests)
    ; -------------------------------------------------------------------------

    _DefaultHotkey(key, fn, mode) {
        try {
            HotIf(this._hotif_cb)
            return Hotkey(key, fn, mode)
        } finally {
            HotIf()
        }
    }

    _DefaultTimer(cb, period) {
        return SetTimer(cb, period)
    }

    _DefaultWindowAtCursor() {
        win_hwnd := 0
        ctrl_hwnd := 0
        try MouseGetPos(, , &win_hwnd, &ctrl_hwnd, 2)
        return ctrl_hwnd ? ctrl_hwnd : win_hwnd
    }

    _DefaultIsCatia(hwnd) {
        if !hwnd
            return false
        proc := ""
        try proc := StrLower(WinGetProcessName(hwnd))
        catch {
            return false
        }
        return proc == "cnext.exe"
    }

    _DefaultGetWindowInfo(hwnd) {
        title := ""
        pid := 0
        cls := ""
        root := 0
        is_visible := false
        try title := WinGetTitle(hwnd)
        try pid := WinGetPID(hwnd)
        try cls := WinGetClass(hwnd)
        try root := DllCall("GetAncestor", "Ptr", hwnd, "UInt", 2, "Ptr")
        if !root
            root := hwnd
        try is_visible := DllCall("IsWindowVisible", "Ptr", hwnd, "Int") != 0
        return Map(
            "hwnd", hwnd,
            "root_hwnd", root,
            "pid", pid,
            "title", title,
            "class", cls,
            "is_visible", is_visible
        )
    }

    static WinEventIds() {
        return [0x0003, 0x0010, 0x8002]
    }

    _DefaultWinEventInstall(cb) {
        cb_ptr := CallbackCreate(cb, "F", 7)
        hooks := []
        try {
            for ev in CommandCaptureHook.WinEventIds() {
                hook_ptr := DllCall("SetWinEventHook"
                    , "UInt", ev
                    , "UInt", ev
                    , "Ptr", 0
                    , "Ptr", cb_ptr
                    , "UInt", 0
                    , "UInt", 0
                    , "UInt", 0
                    , "Ptr")
                if !hook_ptr
                    throw Error("SetWinEventHook failed")
                hooks.Push(hook_ptr)
            }
        } catch Error as e {
            for hp in hooks {
                try DllCall("UnhookWinEvent", "Ptr", hp)
            }
            try CallbackFree(cb_ptr)
            throw e
        }
        return Map("hooks", hooks, "cb_ptr", cb_ptr)
    }

    _DefaultWinEventRemove(handle) {
        cb_ptr := Integer(this._Pick(handle, "cb_ptr", 0))
        hooks := this._Pick(handle, "hooks", "")
        if (hooks is Array) {
            for hp in hooks {
                hook_ptr := Integer(hp)
                if hook_ptr
                    try DllCall("UnhookWinEvent", "Ptr", hook_ptr)
            }
        } else {
            hook_ptr := Integer(this._Pick(handle, "hook_ptr", 0))
            if hook_ptr
                try DllCall("UnhookWinEvent", "Ptr", hook_ptr)
        }
        if cb_ptr {
            try CallbackFree(cb_ptr)
        }
        return true
    }
}
