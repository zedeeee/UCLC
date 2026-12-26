#Requires AutoHotkey v2.0
#Include "EdgeGeometry.ahk"
#Include "CatiaEdgeService.ahk"
#Include "EdgeAdvisorHud.ahk"
#Include "CatiaPropsDialog.ahk"
#Include "..\..\Lib\HUD\BlindTypingInput.ahk"

; CATIA 选边智能推荐常驻 Action 生命周期与轮询控制器
class CatiaEdgeAdvisor {
    static CLICK_VALID_MS := 2000
    static CLICK_MAX_DRAG_PX := 12
    static CLICK_MAX_DOWN_MS := 900
    static EMPTY_CONFIRM_STREAK := 2
    static DIAG_MAX_BYTES := 524288

    static _running := false
    static _in_flight := false
    static _paused_by_fg := false
    static _timer_fn := ""
    static _debounce_timer_fn := ""
    static _last_sel_sig := ""
    static _last_anchor := ""
    static _current_scope := "body"
    static _active_hwnd := 0
    static _current_snapshot := ""
    static _cfg := ""
    static _hud := ""
    static _status_text := "未启动"

    ; 内部辅助状态
    static _debounce_pending := false
    static _debounce_ctx := ""
    static _last_view_mode := ""
    static _dismissed_sig := ""
    static _local_cfg_override := ""
    static _empty_streak := 0
    static _last_click := ""
    static _click_down := ""
    static _keep_sub_view := false
    static _hooks_installed := false
    static _cond_click_fn := ""
    static _cond_esc_fn := ""
    static _hk_lbtn_down_fn := ""
    static _hk_lbtn_up_fn := ""
    static _hk_esc_fn := ""
    static _diag_last_key := ""
    static _diag_log_path := A_Temp . "\uclc_edge_advisor.log"

    ; ---------------- 配置 ----------------

    static _DefaultCfg() {
        return Map(
            "scope", "body",
            "angle_tol_deg", 5.0,
            "len_tol_mm", 0.1,
            "sharp_angle_tol_deg", 5.0,
            "strict_dir_tol_deg", 0.1,
            "strict_len_tol_mm", 0.01,
            "filter_tangent", true,
            "keep_unknown_sharp", true,
            "allow_dialog_mode", false,
            "debounce_ms", 200,
            "poll_ms", 200,
            "max_edges", 800,
            "max_ms", 2000,
            "b27_graphic_dir", "C:\Program Files\Dassault Systemes\B27\win_b64\resources\graphic"
        )
    }

    static _LoadCfg() {
        raw := ""
        has_app_cfg := false
        if IsSet(AppSettings) {
            try {
                raw := AppSettings.GetEdgeAdvisorConfig()
                if IsObject(raw)
                    has_app_cfg := true
            } catch as e {
                has_app_cfg := false
            }
        }
        if (!has_app_cfg && IsObject(this._local_cfg_override))
            raw := this._local_cfg_override
        return this._NormalizeCfg(raw)
    }

    static _NormalizeCfg(raw) {
        def := this._DefaultCfg()
        cfg := Map()
        for key, def_val in def {
            cfg[key] := this._CfgGet(raw, key, def_val)
        }
        scope := StrLower(Trim(String(cfg["scope"])))
        cfg["scope"] := (scope == "part_visible") ? "part_visible" : "body"
        cfg["angle_tol_deg"] := this._ClampNum(cfg["angle_tol_deg"], 0.0, 45.0, 5.0)
        cfg["len_tol_mm"] := this._ClampNum(cfg["len_tol_mm"], 0.0, 100.0, 0.1)
        cfg["sharp_angle_tol_deg"] := this._ClampNum(cfg["sharp_angle_tol_deg"], 0.5, 89.0, 5.0)
        cfg["strict_dir_tol_deg"] := this._ClampNum(cfg["strict_dir_tol_deg"], 0.01, 10.0, 0.1)
        cfg["strict_len_tol_mm"] := this._ClampNum(cfg["strict_len_tol_mm"], 0.001, 10.0, 0.01)
        cfg["filter_tangent"] := this._ToBool(cfg["filter_tangent"], true)
        cfg["keep_unknown_sharp"] := this._ToBool(cfg["keep_unknown_sharp"], true)
        cfg["allow_dialog_mode"] := this._ToBool(cfg["allow_dialog_mode"], false)
        cfg["debounce_ms"] := this._ClampInt(cfg["debounce_ms"], 50, 2000, 200)
        cfg["poll_ms"] := this._ClampInt(cfg["poll_ms"], 100, 2000, 200)
        cfg["max_edges"] := this._ClampInt(cfg["max_edges"], 50, 5000, 800)
        cfg["max_ms"] := this._ClampInt(cfg["max_ms"], 200, 15000, 2000)
        gdir := Trim(String(cfg["b27_graphic_dir"]))
        if (gdir == "")
            gdir := "C:\Program Files\Dassault Systemes\B27\win_b64\resources\graphic"
        cfg["b27_graphic_dir"] := gdir
        return cfg
    }

    static _CfgGet(cfg, key, default := "") {
        if !IsObject(cfg)
            return default
        if (cfg is Map)
            return cfg.Has(key) ? cfg[key] : default
        if cfg.HasProp(key)
            return cfg.%key%
        return default
    }

    static _CfgInt(key, default := 0) {
        v := this._CfgGet(this._cfg, key, default)
        return Integer(Round(this._ToNum(v, default)))
    }

    static _CfgBool(key, default := false) {
        v := this._CfgGet(this._cfg, key, default)
        return this._ToBool(v, default)
    }

    static _ToBool(v, default := false) {
        if IsInteger(v) || IsFloat(v)
            return v ? true : false
        if IsObject(v)
            return default
        s := StrLower(Trim(String(v)))
        if (s == "1" || s == "true" || s == "yes" || s == "on")
            return true
        if (s == "0" || s == "false" || s == "no" || s == "off")
            return false
        return default
    }

    static _ToNum(v, default := 0.0) {
        if IsInteger(v) || IsFloat(v)
            return v + 0.0
        if IsObject(v)
            return default
        s := Trim(String(v))
        if RegExMatch(s, "^[+-]?(?:\d+(?:\.\d*)?|\.\d+)")
            return s + 0.0
        return default
    }

    static _ClampNum(v, minv, maxv, default := 0.0) {
        n := this._ToNum(v, default)
        if (n < minv)
            return minv
        if (n > maxv)
            return maxv
        return n
    }

    static _ClampInt(v, minv, maxv, default := 0) {
        return Integer(Round(this._ClampNum(v, minv, maxv, default)))
    }

    static _Val(obj, key, default := "") {
        if !IsObject(obj)
            return default
        if (obj is Map)
            return obj.Has(key) ? obj[key] : default
        if obj.HasProp(key)
            return obj.%key%
        return default
    }

    static _HasKey(obj, key) {
        if !IsObject(obj) || (obj is Array)
            return false
        if (obj is Map)
            return obj.Has(key)
        return obj.HasProp(key)
    }

    ; ---------------- 生命周期 ----------------

    static Start() {
        if (this._running)
            return { ok: true, message: "已启动 CATIA 选边智能推荐" }
        this._cfg := this._LoadCfg()
        this._current_scope := String(this._cfg["scope"])
        this._running := true
        this._in_flight := false
        this._paused_by_fg := false
        this._last_sel_sig := ""
        this._last_anchor := ""
        this._active_hwnd := 0
        this._current_snapshot := ""
        this._last_view_mode := ""
        this._debounce_pending := false
        this._debounce_ctx := ""
        this._dismissed_sig := ""
        this._empty_streak := 0
        this._last_click := ""
        this._click_down := ""
        this._keep_sub_view := false
        this._diag_last_key := ""
        if !IsObject(this._timer_fn)
            this._timer_fn := ObjBindMethod(this, "_PollTick")
        if !IsObject(this._debounce_timer_fn)
            this._debounce_timer_fn := ObjBindMethod(this, "_OnDebounceTimer")

        mode := ""
        try mode := AppSettings.CATIA_Engine_Mode
        if (mode != "com_bifrost")
            this._status_text := "待机：当前通道非 com_bifrost"
        else
            this._status_text := "已启动"

        poll := Max(20, this._CfgInt("poll_ms", 200))
        try SetTimer(this._timer_fn, 0)
        try SetTimer(this._timer_fn, -poll)
        this._InstallHooks()
        return { ok: true, message: "已启动 CATIA 选边智能推荐" }
    }

    static Stop() {
        this._running := false
        this._RemoveHooks()
        try {
            if IsObject(this._timer_fn)
                SetTimer(this._timer_fn, 0)
        } catch {
        }
        try {
            if IsObject(this._debounce_timer_fn)
                SetTimer(this._debounce_timer_fn, 0)
        } catch {
        }
        this._debounce_pending := false
        this._debounce_ctx := ""
        if IsObject(this._hud) {
            try this._hud.Hide()
            try this._hud.Destroy()
        }
        this._hud := ""
        this._in_flight := false
        this._paused_by_fg := false
        this._last_sel_sig := ""
        this._last_anchor := ""
        this._current_snapshot := ""
        this._active_hwnd := 0
        this._last_view_mode := ""
        this._dismissed_sig := ""
        this._empty_streak := 0
        this._last_click := ""
        this._click_down := ""
        this._keep_sub_view := false
        this._diag_last_key := ""
        this._status_text := "已停止"
        return { ok: true, message: "已停止 CATIA 选边智能推荐" }
    }

    static GetDiagLogPath() => this._diag_log_path

    static IsRunning() {
        return this._running ? true : false
    }

    static GetStatusText() {
        return String(this._status_text)
    }

    ; ---------------- 诊断日志与轻量热键钩子 ----------------

    static _Diag(event, detail := "", dedup := false) {
        debug_on := false
        try {
            if (IsSet(AppSettings) && AppSettings.DEBUG_I)
                debug_on := true
        } catch as e {
            debug_on := false
        }
        if (!debug_on)
            return
        ev := String(event)
        det := String(detail)
        key := ev . "|" . det
        if (dedup && key == this._diag_last_key)
            return
        this._diag_last_key := key
        try {
            if (FileExist(this._diag_log_path) && FileGetSize(this._diag_log_path) > CatiaEdgeAdvisor.DIAG_MAX_BYTES)
                FileDelete(this._diag_log_path)
        } catch as e {
        }
        try {
            line := Format("{1}-{2}-{3} {4}:{5}:{6}.{7} [{8}] {9}`r`n", A_YYYY, A_MM, A_DD, A_Hour, A_Min, A_Sec, A_MSec, ev, det)
            FileAppend(line, this._diag_log_path, "UTF-8")
        } catch as e {
        }
    }

    static _InstallHooks() {
        if (this._hooks_installed)
            return
        this._cond_click_fn := ObjBindMethod(this, "_IsClickWatchActive")
        this._cond_esc_fn := ObjBindMethod(this, "_IsEscInterceptActive")
        this._hk_lbtn_down_fn := ObjBindMethod(this, "_OnLButtonDownHook")
        this._hk_lbtn_up_fn := ObjBindMethod(this, "_OnLButtonUpHook")
        this._hk_esc_fn := ObjBindMethod(this, "_OnEscPinned")
        try {
            HotIf(this._cond_click_fn)
            Hotkey("~*LButton", this._hk_lbtn_down_fn, "On")
            Hotkey("~*LButton Up", this._hk_lbtn_up_fn, "On")
            HotIf(this._cond_esc_fn)
            Hotkey("*Esc", this._hk_esc_fn, "On")
            this._hooks_installed := true
        } catch as e {
            try HotIf(this._cond_click_fn)
            try Hotkey("~*LButton", this._hk_lbtn_down_fn, "Off")
            try Hotkey("~*LButton Up", this._hk_lbtn_up_fn, "Off")
            try HotIf(this._cond_esc_fn)
            try Hotkey("*Esc", this._hk_esc_fn, "Off")
            this._hooks_installed := false
            this._Diag("HOOK_INSTALL_FAIL", e.Message)
        } finally {
            HotIf()
        }
    }

    static _RemoveHooks() {
        if (!this._hooks_installed)
            return
        try {
            try HotIf(this._cond_click_fn)
            try Hotkey("~*LButton", this._hk_lbtn_down_fn, "Off")
            try Hotkey("~*LButton Up", this._hk_lbtn_up_fn, "Off")
            try HotIf(this._cond_esc_fn)
            try Hotkey("*Esc", this._hk_esc_fn, "Off")
        } finally {
            HotIf()
        }
        this._hooks_installed := false
    }

    static _IsClickWatchActive(*) {
        try {
            if (!this._running)
                return false
            if (IsObject(this._hud) && this._hud.IsVisible() && this._hud.IsSubmenuPinned())
                return true
            fg := 0
            try fg := DllCall("GetForegroundWindow", "Ptr")
            if (!fg)
                try fg := WinExist("A")
            if (!fg)
                return false
            ev := this._EvaluateForeground(fg)
            return ev.allowed ? true : false
        } catch as e {
            return false
        }
    }

    static _IsEscInterceptActive(*) {
        try {
            return this._running && IsObject(this._hud) && this._hud.IsVisible() && this._hud.IsSubmenuPinned()
        } catch as e {
            return false
        }
    }

    static _OnLButtonDownHook(*) {
        if (!this._running)
            return
        pt := this._CursorPos()
        on_hud := (IsObject(this._hud) && this._hud.IsVisible() && this._hud.IsPointInside(pt.x, pt.y))
        if (!on_hud && IsObject(this._hud) && this._hud.IsVisible() && this._hud.IsSubmenuPinned()) {
            try this._hud.UnpinAndHideSubmenu()
            this._keep_sub_view := false
            this._Diag("UNPIN_OUTSIDE", "pt=" . pt.x . "," . pt.y)
        }
        if (on_hud) {
            this._click_down := ""
            return
        }
        fg := 0
        try fg := DllCall("GetForegroundWindow", "Ptr")
        if (!fg)
            try fg := WinExist("A")
        ev := this._EvaluateForeground(fg)
        if (!ev.allowed) {
            this._click_down := ""
            this._Diag("CLICK_DOWN_DENY", "label=" . ev.label, true)
            return
        }
        ; 新按下即丢弃上一次残留单击，避免边2消费边1的旧坐标
        this._last_click := ""
        this._click_down := { x: pt.x, y: pt.y, tick: A_TickCount, hwnd: fg, on_hud: false }
    }

    static _OnLButtonUpHook(*) {
        d := this._click_down
        this._click_down := ""
        if (!IsObject(d) || d.on_hud)
            return
        pt := this._CursorPos()
        dx := pt.x - d.x
        dy := pt.y - d.y
        dist := Sqrt(dx * dx + dy * dy)
        dur := A_TickCount - d.tick
        if (dist <= CatiaEdgeAdvisor.CLICK_MAX_DRAG_PX && dur <= CatiaEdgeAdvisor.CLICK_MAX_DOWN_MS) {
            this._last_click := { x: pt.x, y: pt.y, tick: A_TickCount, hwnd: d.hwnd }
            this._Diag("CLICK_OK", Format("pt={1},{2} dist={3:.1f} dur={4}", pt.x, pt.y, dist, dur))
        } else {
            this._Diag("CLICK_DROP", Format("dist={1:.1f} dur={2}", dist, dur))
        }
    }

    static _OnEscPinned(*) {
        if (this._running && IsObject(this._hud) && this._hud.IsVisible() && this._hud.IsSubmenuPinned()) {
            try this._hud.UnpinAndHideSubmenu()
            this._keep_sub_view := false
            this._Diag("UNPIN_ESC", "sig=" . this._last_sel_sig)
        }
    }

    static _HasPendingClickDown() {
        if !IsObject(this._click_down)
            return false
        if (this._Val(this._click_down, "on_hud", false))
            return false
        tick := this._ToNum(this._Val(this._click_down, "tick", A_TickCount), A_TickCount)
        age := A_TickCount - tick
        return (age >= 0 && age <= CatiaEdgeAdvisor.CLICK_VALID_MS) ? true : false
    }

    static _HasFreshClick() {
        if !IsObject(this._last_click)
            return false
        tick := this._ToNum(this._Val(this._last_click, "tick", A_TickCount), A_TickCount)
        age := A_TickCount - tick
        return (age >= 0 && age <= CatiaEdgeAdvisor.CLICK_VALID_MS) ? true : false
    }

    static _ConsumeValidClick(fg_hwnd) {
        if (!IsObject(this._last_click))
            return ""
        c := this._last_click
        age := A_TickCount - c.tick
        if (age < 0 || age > CatiaEdgeAdvisor.CLICK_VALID_MS) {
            this._last_click := ""
            this._Diag("CLICK_EXPIRED", "age=" . age)
            return ""
        }
        c_hwnd := Integer(this._ToNum(this._Val(c, "hwnd", 0), 0))
        fg_h := Integer(this._ToNum(fg_hwnd ? fg_hwnd : 0, 0))
        if (c_hwnd && fg_h && c_hwnd != fg_h) {
            c_allowed := false
            try c_allowed := this._EvaluateForeground(c_hwnd).allowed ? true : false
            if (!c_allowed || c_hwnd != fg_h) {
                this._last_click := ""
                this._Diag("CLICK_HWND_MISMATCH", Format("click={1} fg={2}", c_hwnd, fg_h))
                return ""
            }
        }
        this._last_click := ""
        return { x: Integer(c.x), y: Integer(c.y), age: age }
    }

    static _ResetSelectionState(reason) {
        this._CancelDebounce()
        prev := this._last_sel_sig
        this._last_sel_sig := ""
        this._dismissed_sig := ""
        this._last_view_mode := ""
        this._last_anchor := ""
        this._current_snapshot := ""
        this._empty_streak := 0
        this._keep_sub_view := false
        this._last_click := ""
        this._click_down := ""
        if IsObject(this._hud) && this._hud.IsVisible() {
            try this._hud.Hide()
        }
        this._Diag("RESET", "reason=" . reason . " prev=" . prev)
    }

    static ReloadConfig() {
        this._cfg := this._LoadCfg()
        this._current_scope := String(this._cfg["scope"])
        try CatiaEdgeService.InvalidateCache()
        if IsObject(this._hud) {
            if this._hud.HasMethod("SetGraphicDir") {
                try this._hud.SetGraphicDir(String(this._cfg["b27_graphic_dir"]))
            }
            this._SyncHudParams()
        }
        this._last_sel_sig := ""
        this._last_view_mode := ""
        if (this._running) {
            try SetTimer(this._timer_fn, 0)
            try SetTimer(this._timer_fn, -Max(20, this._CfgInt("poll_ms", 200)))
        }
        return this._cfg
    }

    static OpenConfig(owner_hwnd := 0) {
        return CatiaPropsDialog.Open(
            owner_hwnd,
            this._LoadCfg(),
            ObjBindMethod(this, "_ApplyDialogConfig"),
            ObjBindMethod(this, "_ResetDialogConfig")
        )
    }

    static _ApplyDialogConfig(new_cfg) {
        normalized := this._NormalizeCfg(new_cfg)
        saved := false
        if IsSet(AppSettings) {
            try {
                AppSettings.SaveEdgeAdvisorConfig(normalized)
                saved := true
            } catch as e {
                saved := false
            }
            if (!saved) {
                try {
                    if IsObject(AppSettings.config_obj) {
                        AppSettings.config_obj["EdgeAdvisor"] := normalized
                        AppSettings.FlushConfig()
                    }
                } catch as e {
                }
            }
        }
        this._local_cfg_override := saved ? "" : normalized
        this.ReloadConfig()
        this._status_text := "配置已应用"
    }

    static _ResetDialogConfig() {
        defaults := this._DefaultCfg()
        this._ApplyDialogConfig(defaults)
        return defaults
    }

    static OnForegroundChanged(hwnd) {
        if (!this._running)
            return
        try {
            if (IsObject(this._hud) && this._hud.HasMethod("IsEditPopupActive")) {
                try {
                    if (this._hud.IsEditPopupActive())
                        return
                } catch as e {
                }
            }
            fg := hwnd ? Integer(hwnd) : 0
            allowed := false
            label := this._PredictLabel(fg)
            if (label == "Main_Interface") {
                allowed := true
            } else if (this._CfgBool("allow_dialog_mode", false)) {
                try {
                    if (fg && CatiaEdgeService.IsFilletOrChamferDialogActive(fg))
                        allowed := true
                } catch as e {
                    allowed := false
                }
            }
            if (allowed) {
                this._paused_by_fg := false
                return
            }
            this._paused_by_fg := true
            this._CancelDebounce()
            if IsObject(this._hud) {
                try this._hud.Hide()
            }
            this._Diag("HIDE_FG_EVT", "hwnd=" . fg, true)
            ; 保留 _last_sel_sig 与 _dismissed_sig，避免短暂失焦回焦后原地反复弹出
        } catch as e {
        }
    }

    ; ---------------- 单飞尾链轮询 ----------------

    static _PollTick() {
        if (!this._running)
            return
        if (this._in_flight)
            return
        this._in_flight := true
        try {
            this._PollOnce()
        } catch as e {
            this._status_text := "轮询异常: " . e.Message
        } finally {
            this._in_flight := false
            if (this._running) {
                try SetTimer(this._timer_fn, -Max(100, this._CfgInt("poll_ms", 200)))
            }
        }
    }

    static _PollOnce() {
        if (!this._running)
            return

        mode := ""
        try mode := AppSettings.CATIA_Engine_Mode
        if (mode != "com_bifrost") {
            this._status_text := "待机：当前通道非 com_bifrost"
            this._CancelDebounce()
            if IsObject(this._hud) && this._hud.IsVisible() {
                try this._hud.Hide()
                this._Diag("HIDE_CHANNEL", "mode=" . mode, true)
            }
            this._keep_sub_view := false
            return
        }

        fg_hwnd := 0
        try fg_hwnd := DllCall("GetForegroundWindow", "Ptr")
        if (!fg_hwnd)
            try fg_hwnd := WinExist("A")

        ; 用户正在拖动/点击浮窗自身时绝不隐藏、不打断
        if (this._IsInteractingHud())
            return
        ; 浮窗不可见时二级菜单保持标志失效，避免新选区命中 SIMILAR_SYNC 分支不重弹
        if (!IsObject(this._hud) || !this._hud.IsVisible())
            this._keep_sub_view := false

        ev := this._EvaluateForeground(fg_hwnd)
        if (!ev.allowed) {
            this._paused_by_fg := true
            this._CancelDebounce()
            if IsObject(this._hud) && this._hud.IsVisible() {
                try this._hud.Hide()
                this._Diag("HIDE_FG", "label=" . this._Val(ev, "label", ""), true)
            }
            this._keep_sub_view := false
            ; 保留 _last_sel_sig / _dismissed_sig / _last_anchor
            return
        }
        this._paused_by_fg := false

        snap := this._ReadSnapshot(fg_hwnd)
        if !IsObject(snap) {
            ; 读取瞬时失败（如 COM 忙）时保留全部锁定与抑制状态
            this._CancelDebounce()
            this._empty_streak := 0
            if IsObject(this._hud) && this._hud.IsVisible() && !this._IsInteractingHud() {
                try this._hud.Hide()
            }
            this._keep_sub_view := false
            this._Diag("NON_OK", "snap=null", true)
            return
        }

        snap_ok := this._HasKey(snap, "ok") ? this._ToBool(this._Val(snap, "ok", true), true) : true
        if (!snap_ok) {
            reason := String(this._Val(snap, "reason", ""))
            if (reason == "NOT_ALL_EDGES") {
                this._ResetSelectionState("NOT_ALL_EDGES")
                return
            }
            this._CancelDebounce()
            this._empty_streak := 0
            if IsObject(this._hud) && this._hud.IsVisible() {
                try this._hud.Hide()
            }
            this._keep_sub_view := false
            this._Diag("NON_OK", "reason=" . reason, true)
            ; 保留全部锁定与抑制状态
            return
        }

        count := this._SnapshotCount(snap)
        if (count <= 0) {
            this._empty_streak += 1
            if (this._empty_streak < CatiaEdgeAdvisor.EMPTY_CONFIRM_STREAK) {
                this._CancelDebounce()
                this._Diag("EMPTY_WAIT", "streak=" . this._empty_streak, true)
                return
            }
            this._ResetSelectionState("EMPTY_CONFIRMED")
            return
        }
        this._empty_streak := 0

        sig := this._SnapshotSig(snap)
        if (sig == "")
            sig := "n" . count . ":unkeyed"
        if (InStr(sig, ":unkeyed") && this._last_sel_sig != "" && this._ExtractSigCount(this._last_sel_sig) == count) {
            if (!this._HasFreshClick() && !this._HasPendingClickDown()) {
                sig := this._last_sel_sig
                this._Diag("SIG_UNKEYED_KEEP", "sig=" . sig, true)
            }
        }
        is_line := this._SnapshotIsLine(snap)
        sel_mode := "single_edge"
        if (ev.dialog)
            sel_mode := "dialog_edge"
        else if (count > 1)
            sel_mode := "multi_edge"

        snap_mode := this._Val(snap, "mode", "")
        if (snap_mode == "")
            snap_mode := this._Val(snap, "selection_mode", "")
        if (snap_mode != "") {
            m2 := StrLower(Trim(String(snap_mode)))
            if (m2 == "single_edge" || m2 == "multi_edge" || m2 == "dialog_edge")
                sel_mode := m2
        }

        ; 同一选区已被隐藏/关闭时不再自动重弹（除非清空或换选其他边）
        if (sig == this._dismissed_sig) {
            this._last_sel_sig := sig
            return
        }

        ; 鼠标距浮窗锚点过远且二级菜单未悬停、未钉住时自动隐藏并锁定抑制
        if IsObject(this._hud) && this._hud.IsVisible() {
            pt := this._CursorPos()
            sub_pinned := this._hud.HasMethod("IsSubmenuPinned") ? this._hud.IsSubmenuPinned() : false
            if (!sub_pinned && !this._hud.IsPointInside(pt.x, pt.y) && !this._hud.IsSubmenuHovered()) {
                if IsObject(this._last_anchor) {
                    ax := this._last_anchor.x
                    ay := this._last_anchor.y
                    dist := Sqrt((pt.x - ax) * (pt.x - ax) + (pt.y - ay) * (pt.y - ay))
                    if (dist > 260) {
                        this._dismissed_sig := sig
                        this._CancelDebounce()
                        try this._hud.Hide()
                        this._keep_sub_view := false
                        this._Diag("DISMISS_FAR", Format("sig={1} dist={2:.1f}", sig, dist))
                        return
                    }
                }
            }
        }

        if (sig != this._last_sel_sig) {
            if (this._keep_sub_view && (!IsObject(this._hud) || !this._hud.IsVisible()))
                this._keep_sub_view := false
            if (this._keep_sub_view && IsObject(this._hud) && this._hud.IsVisible()) {
                ; 相似边应用后保持二级菜单视图，仅同步新选区签名
                this._last_sel_sig := sig
                this._current_snapshot := snap
                this._active_hwnd := fg_hwnd
                this._Diag("SIMILAR_SYNC", "sig=" . sig)
                return
            } else if (this._last_sel_sig != "" && count > 1 && IsObject(this._last_anchor)) {
                ; Shift 加选多边：锚点锁定在原锚点，不随新增边移动
                this._last_sel_sig := sig
                this._dismissed_sig := ""
                this._last_view_mode := sel_mode
                this._current_snapshot := snap
                this._active_hwnd := fg_hwnd
                this._status_text := Format("已选 {1} 条边", count)
                this._keep_sub_view := false
                this._Diag("MULTI_KEEP_ANCHOR", Format("sig={1} count={2}", sig, count))
                if (IsObject(this._hud) && this._hud.IsVisible())
                    this._ShowHudForSnapshot(snap, fg_hwnd, sel_mode, is_line, this._last_anchor)
                return
            } else {
                ; 优先使用快照显式锚点（测试/上游兼容），否则消费最近一次有效视口单击
                anchor := this._SnapshotAnchor(snap)
                if !IsObject(anchor)
                    anchor := this._ConsumeValidClick(fg_hwnd)
                if !IsObject(anchor) {
                    ; LButtonDown 已切选区、LButtonUp 尚未到达：等待下一拍自然命中 QUEUE_SHOW，
                    ; 严禁提前写入 _last_sel_sig 造成 SKIP_NO_CLICK 永久锁死新边
                    if (this._HasPendingClickDown()) {
                        this._Diag("SKIP_PENDING_CLICK", "sig=" . sig)
                        return
                    }
                    this._last_sel_sig := sig
                    this._last_anchor := ""
                    this._current_snapshot := snap
                    this._active_hwnd := fg_hwnd
                    this._Diag("SKIP_NO_CLICK", "sig=" . sig . " count=" . count)
                    return
                }
                this._last_anchor := { x: Integer(anchor.x), y: Integer(anchor.y) }
                this._last_sel_sig := sig
                this._dismissed_sig := ""
                this._last_view_mode := sel_mode
                this._keep_sub_view := false
                this._current_snapshot := snap
                this._active_hwnd := fg_hwnd
                this._status_text := Format("已选 {1} 条边", count)
                this._debounce_ctx := {
                    sig: sig,
                    hwnd: fg_hwnd,
                    anchor: { x: Integer(anchor.x), y: Integer(anchor.y) },
                    mode: sel_mode,
                    is_line: is_line,
                    count: count,
                    snapshot: snap
                }
                this._ScheduleDebounce()
                this._Diag("QUEUE_SHOW", Format("sig={1} anchor={2},{3} age={4}", sig, anchor.x, anchor.y, this._HasKey(anchor, "age") ? anchor.age : -1))
            }
        } else if (IsObject(this._hud) && this._hud.IsVisible() && !this._keep_sub_view && sel_mode != this._last_view_mode) {
            if (IsObject(this._last_anchor)) {
                this._last_view_mode := sel_mode
                this._ShowHudForSnapshot(snap, fg_hwnd, sel_mode, is_line, this._last_anchor)
            }
        }
    }

    static _ScheduleDebounce() {
        debounce := Max(0, this._CfgInt("debounce_ms", 200))
        if (debounce <= 0) {
            this._OnDebounceTimer()
            return
        }
        this._debounce_pending := true
        try SetTimer(this._debounce_timer_fn, -debounce)
    }

    static _OnDebounceTimer() {
        this._debounce_pending := false
        if (!this._running)
            return
        ctx := this._debounce_ctx
        this._debounce_ctx := ""
        if !IsObject(ctx)
            return
        if (this._paused_by_fg)
            return
        if (this._dismissed_sig != "" && ctx.sig == this._dismissed_sig)
            return
        if !IsObject(ctx.anchor)
            return
        this._ShowHudForSnapshot(ctx.snapshot, ctx.hwnd, ctx.mode, ctx.is_line ? true : false, ctx.anchor)
    }

    static _CancelDebounce() {
        this._debounce_pending := false
        this._debounce_ctx := ""
        try {
            if IsObject(this._debounce_timer_fn)
                SetTimer(this._debounce_timer_fn, 0)
        } catch {
        }
    }

    static _ShowHudForSnapshot(snap, hwnd, mode, is_line, anchor) {
        this._EnsureHud()
        if !IsObject(this._hud)
            return
        this._active_hwnd := hwnd
        this._current_snapshot := snap
        this._last_anchor := { x: Integer(anchor.x), y: Integer(anchor.y) }
        count := this._SnapshotCount(snap)
        status := this._status_text
        if (status == "" || status == "已启动" || InStr(status, "待机"))
            status := Format("已选 {1} 条边", count)
        view := Map(
            "mode", mode,
            "scope", this._current_scope,
            "is_line", is_line ? true : false,
            "status", status,
            "submenu_visible", this._hud.IsSubmenuVisible()
        )
        try {
            this._hud.Show(Integer(anchor.x), Integer(anchor.y), view)
            this._Diag("SHOW", Format("sig={1} mode={2} anchor={3},{4}", this._last_sel_sig, mode, anchor.x, anchor.y))
        } catch as e {
            this._status_text := "浮窗显示失败: " . e.Message
        }
    }

    static _EnsureHud() {
        if IsObject(this._hud)
            return this._hud
        if !IsObject(this._cfg)
            this._cfg := this._LoadCfg()
        cb := {
            on_command: ObjBindMethod(this, "_OnCommand"),
            on_similar_mode: ObjBindMethod(this, "_OnSimilarMode"),
            on_scope_toggle: ObjBindMethod(this, "_OnScopeToggle"),
            on_open_config: ObjBindMethod(this, "_OnOpenConfig"),
            on_param_change: ObjBindMethod(this, "_OnParamChange")
        }
        this._hud := EdgeAdvisorHud(cb, this._cfg)
        return this._hud
    }

    ; ---------------- 前台守卫与快照解析 ----------------

    static _GetWinInfo(hwnd) {
        info := Object()
        info.hwnd := hwnd
        info.title := ""
        info.class := ""
        info.exe := ""
        try info.title := WinGetTitle("ahk_id " . hwnd)
        try info.class := WinGetClass("ahk_id " . hwnd)
        try info.exe := WinGetProcessName("ahk_id " . hwnd)
        return info
    }

    static _PredictLabel(hwnd) {
        if (!hwnd)
            return ""
        info := this._GetWinInfo(hwnd)
        try {
            if IsSet(FeatureMatcher) {
                pred := FeatureMatcher.predict(info)
                if IsObject(pred) {
                    lbl := this._Val(pred, "label", "")
                    if (lbl != "")
                        return String(lbl)
                }
            }
        } catch as e {
        }
        return ""
    }

    static _EvaluateForeground(fg_hwnd) {
        allow_dialog_mode := this._CfgBool("allow_dialog_mode", false)
        dialog_active := false
        if (allow_dialog_mode) {
            try {
                if (fg_hwnd && CatiaEdgeService.IsFilletOrChamferDialogActive(fg_hwnd))
                    dialog_active := true
            } catch as e {
                dialog_active := false
            }
        }
        label := this._PredictLabel(fg_hwnd)
        if (label == "Main_Interface") {
            allow := false
            try {
                res := HudFocusGuard.Evaluate(fg_hwnd)
                if IsObject(res)
                    allow := this._Val(res, "allow", false) ? true : false
            } catch as e {
                allow := false
            }
            if (allow)
                return { allowed: true, dialog: false, label: label }
        }
        if (allow_dialog_mode && dialog_active)
            return { allowed: true, dialog: true, label: label }
        return { allowed: false, dialog: false, label: label }
    }

    static _IsInteractingHud() {
        if !IsObject(this._hud)
            return false
        if !this._hud.IsVisible()
            return false
        if this._hud.HasMethod("IsEditPopupActive") {
            try {
                if this._hud.IsEditPopupActive()
                    return true
            } catch as e {
            }
        }
        pt := this._CursorPos()
        if (this._hud.IsPointInside(pt.x, pt.y)) {
            ; 位于浮窗/二级菜单内，或正在按住鼠标拖动/点击
            return true
        }
        if (GetKeyState("LButton", "P") || GetKeyState("RButton", "P")) {
            if (this._hud.IsPointInside(pt.x, pt.y))
                return true
        }
        return false
    }

    static _CursorPos() {
        pt := Buffer(8, 0)
        if DllCall("GetCursorPos", "Ptr", pt.Ptr, "Int")
            return { x: NumGet(pt, 0, "Int"), y: NumGet(pt, 4, "Int") }
        return { x: 0, y: 0 }
    }

    static _ReadSnapshot(hwnd) {
        try {
            snap := CatiaEdgeService.ReadSelectionSnapshot(hwnd, this._CfgBool("allow_dialog_mode", false))
            if IsObject(snap)
                return snap
        } catch as e {
        }
        return ""
    }

    static _SnapshotEdges(snap) {
        if (snap is Array)
            return snap
        if !IsObject(snap)
            return []
        for key in ["all_edges", "edges", "selected_edges", "selection", "refs", "items", "selected"] {
            if this._HasKey(snap, key) {
                v := this._Val(snap, key, "")
                if (v is Array) {
                    if (v.Length > 0)
                        return v
                }
            }
        }
        if this._HasKey(snap, "seed") {
            sv := this._Val(snap, "seed", "")
            if IsObject(sv)
                return [sv]
        }
        return []
    }

    static _SnapshotCount(snap) {
        if (snap is Array)
            return snap.Length
        if !IsObject(snap)
            return 0
        for key in ["count", "edge_count", "selected_count", "num", "n"] {
            if this._HasKey(snap, key) {
                v := this._Val(snap, key, "")
                if IsNumber(v)
                    return Integer(v)
            }
        }
        edges := this._SnapshotEdges(snap)
        return edges.Length
    }

    static _SnapshotSig(snap) {
        if IsObject(snap) && !(snap is Array) {
            for key in ["sig", "signature", "selection_sig", "key", "hash"] {
                if this._HasKey(snap, key) {
                    v := this._Val(snap, key, "")
                    if (!IsObject(v) && v != "")
                        return String(v)
                }
            }
        }
        edges := this._SnapshotEdges(snap)
        if (edges.Length == 0)
            return ""
        keys := []
        valid := 0
        for e in edges {
            k := this._StableEdgeKey(e)
            if (k == "")
                return "n" . edges.Length . ":unkeyed"
            keys.Push(k)
            valid += 1
        }
        if (valid < edges.Length)
            return "n" . edges.Length . ":unkeyed"
        sorted := this._SortStrings(keys)
        out := ""
        for idx, k in sorted {
            if (idx > 1)
                out .= "|"
            out .= k
        }
        return "n" . edges.Length . ":" . out
    }

    static _SortStrings(arr) {
        out := []
        if !(arr is Array)
            return out
        for v in arr
            out.Push(String(v))
        i := 2
        while (i <= out.Length) {
            cur := out[i]
            j := i - 1
            while (j >= 1 && StrCompare(out[j], cur, true) > 0) {
                out[j + 1] := out[j]
                j -= 1
            }
            out[j + 1] := cur
            i += 1
        }
        return out
    }

    static _ExtractSigCount(sig) {
        s := String(sig)
        if RegExMatch(s, "^n(\d+):", &m)
            return Integer(m[1])
        return 0
    }

    static _SigVec3(v) {
        if (v is Array) {
            x := (v.Length >= 1) ? this._ToNum(v[1], 0.0) : 0.0
            y := (v.Length >= 2) ? this._ToNum(v[2], 0.0) : 0.0
            z := (v.Length >= 3) ? this._ToNum(v[3], 0.0) : 0.0
            return [x, y, z]
        }
        if IsObject(v) {
            return [
                this._ToNum(this._Val(v, "x", 0.0), 0.0),
                this._ToNum(this._Val(v, "y", 0.0), 0.0),
                this._ToNum(this._Val(v, "z", 0.0), 0.0)
            ]
        }
        return [0.0, 0.0, 0.0]
    }

    static _StableEdgeKey(e) {
        if !IsObject(e) {
            s := RegExReplace(String(e), "\s+", "")
            return s
        }
        fks := this._Val(e, "face_keys", "")
        kind := String(this._Val(e, "edge_kind", ""))
        if ((!(fks is Array) || fks.Length == 0) || kind == "") {
            dn := String(this._Val(e, "display_name", ""))
            if (Trim(dn) != "") {
                try {
                    parsed := EdgeGeometry.ParseBRepDisplayName(dn)
                    if IsObject(parsed) {
                        pk := this._Val(parsed, "face_keys", [])
                        if ((!(fks is Array) || fks.Length == 0) && (pk is Array))
                            fks := pk
                        if (kind == "")
                            kind := String(this._Val(parsed, "edge_kind", ""))
                    }
                } catch as ex {
                }
            }
        }
        if ((fks is Array) && fks.Length > 0) {
            arr := []
            for fk in fks
                arr.Push(String(fk))
            sorted_fks := this._SortStrings(arr)
            joined := ""
            for idx, fk in sorted_fks {
                if (idx > 1)
                    joined .= ","
                joined .= fk
            }
            base := kind . "(" . joined . ")"
            ; 同对面双边消歧：带几何信息时追加量化几何键
            measured := this._ToBool(this._Val(e, "measured", false), false)
            has_len := this._HasKey(e, "len")
            len_v := has_len ? this._ToNum(this._Val(e, "len", 0.0), 0.0) : 0.0
            has_mid := false
            mid_v := [0.0, 0.0, 0.0]
            mid_raw := this._HasKey(e, "mid") ? this._Val(e, "mid", "") : ""
            if IsObject(mid_raw) {
                mid_v := this._SigVec3(mid_raw)
                if (mid_v[1] != 0.0 || mid_v[2] != 0.0 || mid_v[3] != 0.0)
                    has_mid := true
            }
            if (!has_mid && this._HasKey(e, "start") && this._HasKey(e, "end")) {
                s_raw := this._Val(e, "start", "")
                e_raw := this._Val(e, "end", "")
                if (IsObject(s_raw) && IsObject(e_raw)) {
                    sv := this._SigVec3(s_raw)
                    ev3 := this._SigVec3(e_raw)
                    if ((sv[1] != 0.0 || sv[2] != 0.0 || sv[3] != 0.0) || (ev3[1] != 0.0 || ev3[2] != 0.0 || ev3[3] != 0.0)) {
                        mid_v := [(sv[1] + ev3[1]) / 2.0, (sv[2] + ev3[2]) / 2.0, (sv[3] + ev3[3]) / 2.0]
                        has_mid := true
                    }
                }
            }
            has_dir := false
            dir_v := [0.0, 0.0, 0.0]
            dir_raw := ""
            if this._HasKey(e, "dir") {
                dir_raw := this._Val(e, "dir", "")
            } else if this._HasKey(e, "norm_dir") {
                dir_raw := this._Val(e, "norm_dir", "")
            }
            if IsObject(dir_raw) {
                dir_v := this._SigVec3(dir_raw)
                mag := Sqrt(dir_v[1] * dir_v[1] + dir_v[2] * dir_v[2] + dir_v[3] * dir_v[3])
                if (mag > 1.0e-12) {
                    dir_v[1] := dir_v[1] / mag
                    dir_v[2] := dir_v[2] / mag
                    dir_v[3] := dir_v[3] / mag
                    if (Abs(dir_v[1]) > 1.0e-9) {
                        if (dir_v[1] < 0) {
                            dir_v[1] := -dir_v[1]
                            dir_v[2] := -dir_v[2]
                            dir_v[3] := -dir_v[3]
                        }
                    } else if (Abs(dir_v[2]) > 1.0e-9) {
                        if (dir_v[2] < 0) {
                            dir_v[1] := -dir_v[1]
                            dir_v[2] := -dir_v[2]
                            dir_v[3] := -dir_v[3]
                        }
                    } else if (dir_v[3] < 0) {
                        dir_v[1] := -dir_v[1]
                        dir_v[2] := -dir_v[2]
                        dir_v[3] := -dir_v[3]
                    }
                    if (Abs(dir_v[1]) <= 1.0e-9)
                        dir_v[1] := 0.0
                    if (Abs(dir_v[2]) <= 1.0e-9)
                        dir_v[2] := 0.0
                    if (Abs(dir_v[3]) <= 1.0e-9)
                        dir_v[3] := 0.0
                    has_dir := true
                }
            }
            has_geom := measured || has_mid || has_dir || (has_len && len_v > 0.0)
            if (has_geom) {
                if (has_len || measured)
                    base .= "#" . Format("{1:.2f}", len_v)
                if (has_mid)
                    base .= "@" . Format("{1:.2f},{2:.2f},{3:.2f}", mid_v[1], mid_v[2], mid_v[3])
                if (has_dir)
                    base .= "~" . Format("{1:.3f},{2:.3f},{3:.3f}", dir_v[1], dir_v[2], dir_v[3])
            }
            return base
        }
        if this._ToBool(this._Val(e, "measured", false), false) {
            len := this._ToNum(this._Val(e, "len", 0.0), 0.0)
            mid_v := this._SigVec3(this._Val(e, "mid", []))
            dir_v := this._SigVec3(this._Val(e, "dir", []))
            mag := Sqrt(dir_v[1] * dir_v[1] + dir_v[2] * dir_v[2] + dir_v[3] * dir_v[3])
            if (mag > 1.0e-12) {
                dir_v[1] := dir_v[1] / mag
                dir_v[2] := dir_v[2] / mag
                dir_v[3] := dir_v[3] / mag
            }
            if (Abs(dir_v[1]) > 1.0e-9) {
                if (dir_v[1] < 0) {
                    dir_v[1] := -dir_v[1]
                    dir_v[2] := -dir_v[2]
                    dir_v[3] := -dir_v[3]
                }
            } else if (Abs(dir_v[2]) > 1.0e-9) {
                if (dir_v[2] < 0) {
                    dir_v[1] := -dir_v[1]
                    dir_v[2] := -dir_v[2]
                    dir_v[3] := -dir_v[3]
                }
            } else if (dir_v[3] < 0) {
                dir_v[1] := -dir_v[1]
                dir_v[2] := -dir_v[2]
                dir_v[3] := -dir_v[3]
            }
            if (Abs(dir_v[1]) <= 1.0e-9)
                dir_v[1] := 0.0
            if (Abs(dir_v[2]) <= 1.0e-9)
                dir_v[2] := 0.0
            if (Abs(dir_v[3]) <= 1.0e-9)
                dir_v[3] := 0.0
            return "G:" . Format("{1:.2f}:{2:.2f},{3:.2f},{4:.2f}:{5:.3f},{6:.3f},{7:.3f}", len, mid_v[1], mid_v[2], mid_v[3], dir_v[1], dir_v[2], dir_v[3])
        }
        for key in ["display_name", "name", "id", "key", "uid", "ref", "edge_ref"] {
            if this._HasKey(e, key) {
                v := this._Val(e, key, "")
                if (!IsObject(v) && Trim(String(v)) != "") {
                    s := RegExReplace(String(v), "\s+", "")
                    if (s != "")
                        return s
                }
            }
        }
        return ""
    }

    static _SnapshotIsLine(snap) {
        if IsObject(snap) && !(snap is Array) {
            for key in ["is_line", "all_line", "is_all_line", "straight", "is_straight"] {
                if this._HasKey(snap, key)
                    return this._ToBool(this._Val(snap, key, true), true)
            }
        }
        edges := this._SnapshotEdges(snap)
        if (edges.Length > 0) {
            all_line := true
            found := false
            for e in edges {
                if IsObject(e) && this._HasKey(e, "is_line") {
                    found := true
                    if !this._ToBool(this._Val(e, "is_line", true), true)
                        all_line := false
                }
            }
            if found
                return all_line
        }
        return true
    }

    static _SnapshotAnchor(snap) {
        if IsObject(snap) && !(snap is Array) {
            pairs := [
                ["anchor_x", "anchor_y"],
                ["cursor_x", "cursor_y"],
                ["screen_x", "screen_y"],
                ["x", "y"]
            ]
            for pair in pairs {
                if (this._HasKey(snap, pair[1]) && this._HasKey(snap, pair[2])) {
                    ax := this._Val(snap, pair[1], "")
                    ay := this._Val(snap, pair[2], "")
                    if IsNumber(ax) && IsNumber(ay)
                        return { x: Integer(Round(ax)), y: Integer(Round(ay)) }
                }
            }
            for key in ["anchor", "cursor", "screen_pos", "pos"] {
                if this._HasKey(snap, key) {
                    v := this._Val(snap, key, "")
                    if IsObject(v) && this._HasKey(v, "x") && this._HasKey(v, "y") {
                        vx := this._Val(v, "x", 0)
                        vy := this._Val(v, "y", 0)
                        if IsNumber(vx) && IsNumber(vy)
                            return { x: Integer(Round(vx)), y: Integer(Round(vy)) }
                    }
                }
            }
        }
        return ""
    }

    ; ---------------- 回调：命令 / 相似边 / 范围 / 配置 ----------------

    static _OnCommand(cmd_kind) {
        this._dismissed_sig := this._last_sel_sig
        this._CancelDebounce()
        if IsObject(this._hud) {
            try this._hud.Hide()
        }
        this._Diag("DISMISS_CMD", "sig=" . this._dismissed_sig . " cmd=" . String(cmd_kind))
        hwnd := this._active_hwnd
        if (!hwnd) {
            try hwnd := DllCall("GetForegroundWindow", "Ptr")
        }
        try {
            ok := CatiaEdgeService.TriggerPartCommand(hwnd, cmd_kind)
            this._status_text := ok ? ("已触发命令: " . String(cmd_kind)) : ("命令触发失败: " . String(cmd_kind))
        } catch as e {
            this._status_text := "命令触发失败: " . e.Message
        }
    }

    static _OnScopeToggle() {
        this._current_scope := (this._current_scope == "body") ? "part_visible" : "body"
        this._status_text := (this._current_scope == "body") ? "范围: 当前 Body" : "范围: 全部可见"
        if IsObject(this._hud) {
            if this._hud.HasMethod("SetScope") {
                try this._hud.SetScope(this._current_scope)
            }
            try this._hud.SetStatus(this._status_text)
        }
    }

    static _SyncHudParams() {
        if !IsObject(this._hud) || !this._hud.HasMethod("SetParams")
            return
        if !IsObject(this._cfg)
            this._cfg := this._LoadCfg()
        try {
            this._hud.SetParams(
                this._CfgGet(this._cfg, "angle_tol_deg", 5.0),
                this._CfgGet(this._cfg, "len_tol_mm", 0.1),
                this._CfgBool("filter_tangent", true)
            )
        } catch as e {
        }
    }

    static _OnParamChange(key, val) {
        if !IsObject(this._cfg)
            this._cfg := this._LoadCfg()
        k := String(key)
        if (k == "angle_tol_deg") {
            this._cfg["angle_tol_deg"] := this._ClampNum(val, 0.0, 45.0, this._CfgGet(this._cfg, "angle_tol_deg", 5.0))
        } else if (k == "len_tol_mm") {
            this._cfg["len_tol_mm"] := this._ClampNum(val, 0.0, 100.0, this._CfgGet(this._cfg, "len_tol_mm", 0.1))
        } else if (k == "filter_tangent") {
            this._cfg["filter_tangent"] := this._ToBool(val, true)
        } else {
            return
        }
        this._SyncHudParams()
    }

    static _OnSimilarMode(mode, is_shift) {
        hwnd := this._active_hwnd
        if (!hwnd) {
            try hwnd := DllCall("GetForegroundWindow", "Ptr")
        }
        this._EnsureHud()
        if !IsObject(this._hud)
            return
        try {
            snap := this._current_snapshot
            if !IsObject(snap)
                snap := this._ReadSnapshot(hwnd)
            selected := this._SnapshotEdges(snap)
            seed_edge := (IsObject(snap) && this._HasKey(snap, "seed") && IsObject(this._Val(snap, "seed", "")))
                ? this._Val(snap, "seed", "")
                : (selected.Length > 0 ? selected[1] : "")
            if !IsObject(seed_edge) {
                this._hud.SetStatus("未读取到种子边")
                this._status_text := "未读取到种子边"
                return
            }
            scan := CatiaEdgeService.ScanCandidateEdges(hwnd, this._current_scope, seed_edge, this._cfg)
            if (this._IsScanFused(scan)) {
                this._hud.SetStatus("超限熔断")
                this._status_text := "超限熔断"
                return
            }
            if IsObject(scan) && !(scan is Array) && this._HasKey(scan, "ok") {
                okv := this._Val(scan, "ok", true)
                if (!okv) {
                    reason := String(this._Val(scan, "reason", ""))
                    if (reason == "")
                        reason := String(this._Val(scan, "message", ""))
                    msg := (reason != "") ? ("扫描失败: " . reason) : "扫描失败"
                    this._hud.SetStatus(msg)
                    this._status_text := msg
                    return
                }
            }
            cand := this._ExtractScanEdges(scan)
            if (cand.Length == 0) {
                this._hud.SetStatus("未扫到候选边")
                this._status_text := "未扫到候选边"
                return
            }
            face_geom_map := (IsObject(scan) && this._HasKey(scan, "face_geom_map") && IsObject(this._Val(scan, "face_geom_map", "")))
                ? this._Val(scan, "face_geom_map", "")
                : Map()
            filter_tangent := this._CfgBool("filter_tangent", true)
            is_straight_mode := (mode == "parallel_sharp" || mode == "parallel_same_len" || mode == "draft_angle" || mode == "dir_and_len")
            if (filter_tangent && is_straight_mode) {
                try {
                    ; 先按当前模式的 dir/len 容差预筛选候选直线边，避免对全量候选边扫全量相邻面
                    strict_dir_tol := this._ToNum(this._Val(this._cfg, "strict_dir_tol_deg", 0.1), 0.1)
                    strict_len_tol := this._ToNum(this._Val(this._cfg, "strict_len_tol_mm", 0.01), 0.01)
                    angle_tol := this._ToNum(this._Val(this._cfg, "angle_tol_deg", 5.0), 5.0)
                    len_tol := this._ToNum(this._Val(this._cfg, "len_tol_mm", 0.1), 0.1)
                    use_dir_tol := (mode == "parallel_sharp" || mode == "parallel_same_len") ? strict_dir_tol : angle_tol
                    has_len := (mode == "parallel_same_len" || mode == "draft_angle" || mode == "dir_and_len")
                    use_len_tol := 0.0
                    if (mode == "parallel_same_len" || mode == "draft_angle")
                        use_len_tol := strict_len_tol
                    else if (mode == "dir_and_len")
                        use_len_tol := len_tol
                    seed_is_line := this._Val(seed_edge, "is_line", false) ? true : false
                    pre_cands := []
                    if (seed_is_line) {
                        seed_dir := EdgeGeometry._EdgeDir(seed_edge)
                        seed_len := EdgeGeometry._EdgeLen(seed_edge)
                        for ce in cand {
                            if !IsObject(ce) || !this._Val(ce, "is_line", false)
                                continue
                            if (EdgeGeometry.AngleDegBetweenDirs(seed_dir, EdgeGeometry._EdgeDir(ce), true) > use_dir_tol)
                                continue
                            if (has_len && Abs(EdgeGeometry._EdgeLen(ce) - seed_len) > use_len_tol)
                                continue
                            pre_cands.Push(ce)
                        }
                    }
                    if (pre_cands.Length > 0) {
                        fg_res := CatiaEdgeService.EnsureFaceGeoms(hwnd, pre_cands, face_geom_map, this._cfg)
                        if IsObject(fg_res)
                            face_geom_map := fg_res
                    }
                } catch as e {
                }
            }
            match_res := EdgeGeometry.MatchEdges(seed_edge, cand, mode, this._cfg, face_geom_map)
            if (!IsObject(match_res) || !this._Val(match_res, "ok", false)) {
                m_msg := IsObject(match_res) ? String(this._Val(match_res, "message", "")) : ""
                status := (m_msg != "") ? m_msg : "匹配失败"
                this._hud.SetStatus(status)
                this._status_text := status
                return
            }
            matched_indices := this._Val(match_res, "matched_indices", [])
            refs := []
            if (matched_indices is Array) {
                for m_idx in matched_indices {
                    i := Integer(m_idx)
                    if (i >= 1 && i <= cand.Length) {
                        ce := cand[i]
                        ref_obj := (IsObject(ce) && this._HasKey(ce, "ref") && IsObject(this._Val(ce, "ref", "")))
                            ? this._Val(ce, "ref", "")
                            : ce
                        refs.Push(ref_obj)
                    }
                }
            }
            if (refs.Length <= 0) {
                this._hud.SetStatus("无匹配边（未改动原选区）")
                this._status_text := "无匹配边（未改动原选区）"
                return
            }
            apply_res := ""
            try {
                apply_res := CatiaEdgeService.ApplySelection(hwnd, refs, is_shift ? true : false)
            } catch as e {
                msg := "应用选区失败: " . e.Message
                this._hud.SetStatus("应用选区失败")
                this._status_text := msg
                return
            }
            n := refs.Length
            unk := Integer(this._Val(match_res, "unknown_count", 0))
            status := (unk > 0) ? Format("已匹配 {1} 条（含 {2} 未判定）", n, unk) : Format("已匹配 {1} 条", n)
            apply_ok := true
            if IsObject(apply_res) {
                okv := this._Val(apply_res, "ok", true)
                if (!okv) {
                    apply_ok := false
                    msg := String(this._Val(apply_res, "message", ""))
                    if (msg == "")
                        msg := String(this._Val(apply_res, "msg", ""))
                    status := (msg != "") ? msg : "应用选区失败"
                }
            } else if (!apply_res) {
                apply_ok := false
                status := "应用选区失败"
            }
            if (apply_ok) {
                ; 相似边应用成功后保持二级菜单与单边视图，仅同步新选区快照/签名
                this._keep_sub_view := true
                new_snap := this._ReadSnapshot(hwnd)
                if (IsObject(new_snap) && this._ToBool(this._Val(new_snap, "ok", true), true) && this._SnapshotCount(new_snap) > 0) {
                    this._current_snapshot := new_snap
                    new_sig := this._SnapshotSig(new_snap)
                    if (new_sig != "")
                        this._last_sel_sig := new_sig
                    this._Diag("SIMILAR_APPLIED", Format("mode={1} n={2} sig={3}", mode, n, this._last_sel_sig))
                } else {
                    this._Diag("SIMILAR_APPLIED_NO_RESNAP", Format("mode={1} n={2}", mode, n))
                }
            }
            this._hud.SetStatus(status)
            this._status_text := status
        } catch as e {
            try this._hud.SetStatus("匹配异常")
            this._status_text := "匹配异常: " . e.Message
        }
    }

    static _OnOpenConfig() {
        this._dismissed_sig := this._last_sel_sig
        this._CancelDebounce()
        if IsObject(this._hud) {
            try this._hud.Hide()
        }
        this._Diag("DISMISS_CFG", "sig=" . this._dismissed_sig)
        try this.OpenConfig(0)
    }

    ; ---------------- 服务 / 几何调用适配 ----------------

    static _CallScanCandidateEdges(hwnd) {
        try {
            return CatiaEdgeService.ScanCandidateEdges(hwnd, this._current_scope, this._cfg)
        } catch as e {
        }
        try {
            return CatiaEdgeService.ScanCandidateEdges(hwnd, this._cfg, this._current_scope)
        } catch as e {
        }
        ; 兼容 (hwnd, cfg) / (hwnd, scope) 两种双参签名，取候选更多或带熔断标记的结果
        best := ""
        best_score := -1
        try {
            r1 := CatiaEdgeService.ScanCandidateEdges(hwnd, this._cfg)
            sc1 := this._ScoreScanResult(r1)
            if (sc1 > best_score) {
                best := r1
                best_score := sc1
            }
        } catch as e {
        }
        try {
            r2 := CatiaEdgeService.ScanCandidateEdges(hwnd, this._current_scope)
            sc2 := this._ScoreScanResult(r2)
            if (sc2 > best_score) {
                best := r2
                best_score := sc2
            }
        } catch as e {
        }
        if (best_score >= 0)
            return best
        try {
            return CatiaEdgeService.ScanCandidateEdges(hwnd)
        } catch as e {
        }
        return []
    }

    static _ScoreScanResult(res) {
        if !IsObject(res)
            return -1
        score := 1
        if (res is Array)
            return res.Length
        if (this._IsScanFused(res))
            return 1000000
        edges := this._ExtractScanEdges(res)
        score += edges.Length
        if (this._HasKey(res, "ok") && !this._ToBool(this._Val(res, "ok", true), true))
            return 0
        return score
    }

    static _ExtractScanEdges(scan) {
        if (scan is Array)
            return scan
        if !IsObject(scan)
            return []
        for key in ["edges", "candidates", "items", "list", "result"] {
            if this._HasKey(scan, key) {
                v := this._Val(scan, key, "")
                if (v is Array)
                    return v
            }
        }
        return []
    }

    static _IsScanFused(scan) {
        if !IsObject(scan) || (scan is Array)
            return false
        for key in ["fused", "truncated", "aborted", "timeout", "timed_out", "exceeded", "limit_hit", "overflow"] {
            if this._HasKey(scan, key) && this._Val(scan, key, false)
                return true
        }
        reason := ""
        for key in ["reason", "message", "status", "error"] {
            if this._HasKey(scan, key)
                reason .= " " . String(this._Val(scan, key, ""))
        }
        reason := StrLower(reason)
        if (InStr(reason, "timeout") || InStr(reason, "超时") || InStr(reason, "truncat") || InStr(reason, "超限") || InStr(reason, "limit") || InStr(reason, "fuse") || InStr(reason, "熔断"))
            return true
        return false
    }

    static _CallEnsureFaceGeoms(hwnd, candidates, snap, selected) {
        try {
            return CatiaEdgeService.EnsureFaceGeoms(hwnd, candidates, this._cfg)
        } catch as e {
        }
        try {
            return CatiaEdgeService.EnsureFaceGeoms(hwnd, candidates)
        } catch as e {
        }
        try {
            return CatiaEdgeService.EnsureFaceGeoms(hwnd, this._cfg)
        } catch as e {
        }
        try {
            return CatiaEdgeService.EnsureFaceGeoms(hwnd)
        } catch as e {
        }
        try {
            return CatiaEdgeService.EnsureFaceGeoms(candidates, this._cfg)
        } catch as e {
        }
        try {
            return CatiaEdgeService.EnsureFaceGeoms(candidates)
        } catch as e {
        }
        return ""
    }

    static _ExtractRefs(res) {
        if (res is Array)
            return res
        if !IsObject(res)
            return []
        for key in ["refs", "matches", "edges", "result", "selected_refs", "items"] {
            if this._HasKey(res, key) {
                v := this._Val(res, key, "")
                if (v is Array)
                    return v
            }
        }
        return []
    }

    static _CallMatchEdges(mode, selected, candidates) {
        res := ""
        got := false
        try {
            res := EdgeGeometry.MatchEdges(mode, selected, candidates, this._cfg)
            got := true
        } catch as e {
            got := false
        }
        if (!got) {
            try {
                res := EdgeGeometry.MatchEdges(mode, selected, candidates, this._cfg, this._current_scope)
                got := true
            } catch as e {
            }
        }
        if (!got) {
            try {
                res := EdgeGeometry.MatchEdges(mode, selected, candidates)
                got := true
            } catch as e {
            }
        }
        if (!got) {
            try {
                res := EdgeGeometry.MatchEdges(mode, candidates, selected, this._cfg)
                got := true
            } catch as e {
            }
        }
        if (!got) {
            try {
                res := EdgeGeometry.MatchEdges(mode, candidates, selected)
                got := true
            } catch as e {
            }
        }
        if (!got)
            return []
        refs := this._ExtractRefs(res)
        if (refs.Length == 0 && (selected is Array) && (candidates is Array) && (selected.Length + candidates.Length > 0)) {
            ; 兼容参数顺序相反的实现：仅在首选顺序无结果时再探测一次
            alt := ""
            try alt := EdgeGeometry.MatchEdges(mode, candidates, selected, this._cfg)
            catch as e {
                try alt := EdgeGeometry.MatchEdges(mode, candidates, selected)
                catch as e2 {
                    alt := ""
                }
            }
            if IsObject(alt) {
                refs2 := this._ExtractRefs(alt)
                if (refs2.Length > 0)
                    return refs2
            }
        }
        return refs
    }
}
