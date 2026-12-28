#Requires AutoHotkey v2.0
#Include "CatiaPathProbe.ahk"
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
    static MAX_CLICK_RETRIES := 2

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

    ; 多实例会话状态（按 pid|ctime 独立）
    static _sessions := Map()
    static _active_inst_key := ""
    static _active_pid := 0

    ; 内部辅助状态
    static _debounce_pending := false
    static _debounce_ctx := ""
    static _debounce_inst_key := ""
    static _last_view_mode := ""
    static _dismissed_sig := ""
    static _local_cfg_override := ""
    static _empty_streak := 0
    static _busy_com := false
    static _snap_null_streak := 0
    static _last_click := ""
    static _click_down := ""
    static _click_retry_left := 0
    static _click_retry_timer_fn := ""
    static _click_retry_hwnd := 0
    static _click_retry_inst_key := ""
    static _click_prev_sig := ""
    static _watch_timer_fn := ""
    static _last_fg_title := ""
    static _last_poll_outcome := ""
    static _keep_sub_view := false
    static _restore_hud_pending := false
    static _active_similar_mode := ""
    static _last_similar_shift := false
    static _param_save_timer_fn := ""
    static _param_save_pending := false
    static _param_reapply_timer_fn := ""
    static _param_reapply_inst_key := ""
    static _loop_plan := ""
    static _loop_count_a := 0
    static _loop_count_b := 0
    static _loop_is_shift := false
    static _loop_hwnd := 0
    static _loop_inst_key := ""
    static _loop_all_edges := []
    static _hooks_installed := false
    static _cond_click_fn := ""
    static _cond_esc_fn := ""
    static _cond_esc_dismiss_fn := ""
    static _hk_lbtn_down_fn := ""
    static _hk_lbtn_up_fn := ""
    static _hk_esc_fn := ""
    static _hk_esc_dismiss_fn := ""
    static _diag_last_key := ""
    static _diag_log_path := A_Temp . "\uclc_edge_advisor.log"

    ; ---------------- 配置 ----------------

    static _DefaultCfg() {
        def := Map(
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
            "max_edges", 2500,
            "max_ms", 3500,
            "b27_graphic_dir", ""
        )
        if IsSet(AppSettings) && AppSettings.HasMethod("GetDefaultEdgeAdvisorConfig") {
            try {
                src := AppSettings.GetDefaultEdgeAdvisorConfig()
                if IsObject(src) {
                    for key, def_val in def {
                        if (key == "filter_tangent")
                            continue
                        def[key] := this._CfgGet(src, key, def_val)
                    }
                }
            }
        }
        def["filter_tangent"] := true
        return def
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
        ; 范围固定为当前 Body、相切过滤固定开启，忽略外部覆盖
        cfg["scope"] := "body"
        cfg["filter_tangent"] := true
        cfg["angle_tol_deg"] := this._ClampNum(cfg["angle_tol_deg"], 0.0, 89.0, 5.0)
        len_parsed := this._ParseNumStrict(cfg["len_tol_mm"])
        if (len_parsed.ok && len_parsed.val < 0.0)
            cfg["len_tol_mm"] := -1.0
        else
            cfg["len_tol_mm"] := this._ClampNum(cfg["len_tol_mm"], 0.0, 1000.0, 0.1)
        cfg["sharp_angle_tol_deg"] := this._ClampNum(cfg["sharp_angle_tol_deg"], 0.5, 89.0, 5.0)
        cfg["strict_dir_tol_deg"] := this._ClampNum(cfg["strict_dir_tol_deg"], 0.01, 10.0, 0.1)
        cfg["strict_len_tol_mm"] := this._ClampNum(cfg["strict_len_tol_mm"], 0.001, 10.0, 0.01)
        cfg["keep_unknown_sharp"] := this._ToBool(cfg["keep_unknown_sharp"], true)
        cfg["allow_dialog_mode"] := this._ToBool(cfg["allow_dialog_mode"], false)
        cfg["debounce_ms"] := this._ClampInt(cfg["debounce_ms"], 50, 2000, 200)
        cfg["poll_ms"] := this._ClampInt(cfg["poll_ms"], 100, 2000, 200)
        cfg["max_edges"] := this._ClampInt(cfg["max_edges"], 50, 10000, 2500)
        cfg["max_ms"] := this._ClampInt(cfg["max_ms"], 200, 20000, 3500)
        cfg["b27_graphic_dir"] := Trim(String(cfg["b27_graphic_dir"]))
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

    static _ParseNumStrict(v) {
        if IsInteger(v) || IsFloat(v)
            return { ok: true, val: v + 0.0 }
        if IsObject(v)
            return { ok: false, val: 0.0 }
        s := Trim(String(v))
        if !RegExMatch(s, "^[+-]?(?:\d+(?:\.\d*)?|\.\d+)$")
            return { ok: false, val: 0.0 }
        return { ok: true, val: s + 0.0 }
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
        this._ResetAllSessions()
        this._current_scope := "body"
        this._running := true
        this._in_flight := false
        this._busy_com := false
        this._snap_null_streak := 0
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
        this._click_retry_left := 0
        this._click_retry_hwnd := 0
        this._click_retry_inst_key := ""
        this._click_prev_sig := ""
        this._last_poll_outcome := ""
        this._keep_sub_view := false
        this._active_similar_mode := ""
        this._last_similar_shift := false
        this._loop_plan := ""
        this._loop_count_a := 0
        this._loop_count_b := 0
        this._loop_is_shift := false
        this._loop_hwnd := 0
        this._loop_all_edges := []
        this._diag_last_key := ""
        this._CancelClickRetry()
        this._StopHudWatchTimer()
        if !IsObject(this._timer_fn)
            this._timer_fn := ObjBindMethod(this, "_PollTick")
        if !IsObject(this._debounce_timer_fn)
            this._debounce_timer_fn := ObjBindMethod(this, "_OnDebounceTimer")
        if !IsObject(this._click_retry_timer_fn)
            this._click_retry_timer_fn := ObjBindMethod(this, "_OnClickRetryTimer")
        if !IsObject(this._watch_timer_fn)
            this._watch_timer_fn := ObjBindMethod(this, "_OnHudWatchTimer")
        if !IsObject(this._param_save_timer_fn)
            this._param_save_timer_fn := ObjBindMethod(this, "_FlushCfgSave")
        if !IsObject(this._param_reapply_timer_fn)
            this._param_reapply_timer_fn := ObjBindMethod(this, "_OnParamReapplyTimer")

        mode := ""
        try mode := AppSettings.CATIA_Engine_Mode
        if (mode != "com_bifrost")
            this._status_text := "待机：当前通道非 com_bifrost"
        else
            this._status_text := "已启动"

        this._InstallHooks()
        return { ok: true, message: "已启动 CATIA 选边智能推荐" }
    }

    static Stop() {
        this._running := false
        this._RemoveHooks()
        this._CancelClickRetry()
        this._StopHudWatchTimer()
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
        if (this._param_save_pending)
            this._FlushCfgSave()
        try {
            if IsObject(this._param_save_timer_fn)
                SetTimer(this._param_save_timer_fn, 0)
        } catch {
        }
        try {
            if IsObject(this._param_reapply_timer_fn)
                SetTimer(this._param_reapply_timer_fn, 0)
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
        this._busy_com := false
        this._snap_null_streak := 0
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
        this._click_retry_left := 0
        this._click_retry_hwnd := 0
        this._click_retry_inst_key := ""
        this._click_prev_sig := ""
        this._last_fg_title := ""
        this._last_poll_outcome := ""
        this._keep_sub_view := false
        this._ClearLoopState()
        this._last_similar_shift := false
        this._ResetAllSessions()
        try CatiaEdgeService.ClearCache()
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

    ; ---------------- 多实例会话（按 pid|ctime 独立） ----------------

    static _NewSession(key, pid, ctime) {
        return {
            key: String(key),
            pid: Integer(pid),
            ctime: Integer(ctime),
            active_hwnd: 0,
            last_sel_sig: "",
            last_anchor: "",
            current_snapshot: "",
            last_view_mode: "",
            dismissed_sig: "",
            empty_streak: 0,
            snap_null_streak: 0,
            keep_sub_view: false,
            active_similar_mode: "",
            last_similar_shift: false,
            current_scope: "body",
            loop_plan: "",
            loop_count_a: 0,
            loop_count_b: 0,
            loop_is_shift: false,
            loop_hwnd: 0,
            loop_inst_key: "",
            loop_all_edges: [],
            hud_was_visible: false
        }
    }

    static _PackSession() {
        if (this._active_inst_key == "")
            return
        if !(this._sessions is Map) || !this._sessions.Has(this._active_inst_key)
            return
        sess := this._sessions[this._active_inst_key]
        if !IsObject(sess)
            return
        sess.active_hwnd := this._active_hwnd
        sess.last_sel_sig := this._last_sel_sig
        sess.last_anchor := this._last_anchor
        sess.current_snapshot := this._current_snapshot
        sess.last_view_mode := this._last_view_mode
        sess.dismissed_sig := this._dismissed_sig
        sess.empty_streak := this._empty_streak
        sess.snap_null_streak := this._snap_null_streak
        sess.keep_sub_view := this._keep_sub_view ? true : false
        sess.active_similar_mode := this._active_similar_mode
        sess.last_similar_shift := this._last_similar_shift ? true : false
        sess.current_scope := this._current_scope
        sess.loop_plan := this._loop_plan
        sess.loop_count_a := this._loop_count_a
        sess.loop_count_b := this._loop_count_b
        sess.loop_is_shift := this._loop_is_shift ? true : false
        sess.loop_hwnd := this._loop_hwnd
        sess.loop_inst_key := this._loop_inst_key
        sess.loop_all_edges := this._loop_all_edges
        this._sessions[this._active_inst_key] := sess
    }

    static _UnpackSession(sess) {
        this._active_hwnd := sess.active_hwnd
        this._last_sel_sig := sess.last_sel_sig
        this._last_anchor := sess.last_anchor
        this._current_snapshot := sess.current_snapshot
        this._last_view_mode := sess.last_view_mode
        this._dismissed_sig := sess.dismissed_sig
        this._empty_streak := sess.empty_streak
        this._snap_null_streak := sess.snap_null_streak
        this._keep_sub_view := sess.keep_sub_view ? true : false
        this._active_similar_mode := sess.active_similar_mode
        this._last_similar_shift := sess.last_similar_shift ? true : false
        this._current_scope := sess.current_scope
        this._loop_plan := sess.loop_plan
        this._loop_count_a := sess.loop_count_a
        this._loop_count_b := sess.loop_count_b
        this._loop_is_shift := sess.loop_is_shift ? true : false
        this._loop_hwnd := sess.loop_hwnd
        this._loop_inst_key := sess.loop_inst_key
        this._loop_all_edges := sess.loop_all_edges
        ; 切回旧实例必须保持静默：不得仅凭历史可见标记自动重弹 HUD
        this._restore_hud_pending := false
    }

    static _ClearWorkingSessionState() {
        this._active_hwnd := 0
        this._last_sel_sig := ""
        this._last_anchor := ""
        this._current_snapshot := ""
        this._last_view_mode := ""
        this._dismissed_sig := ""
        this._empty_streak := 0
        this._snap_null_streak := 0
        this._keep_sub_view := false
        this._restore_hud_pending := false
        this._active_similar_mode := ""
        this._last_similar_shift := false
        this._current_scope := "body"
        this._ClearLoopState(true)
    }

    static _GetSessionCount() {
        return (this._sessions is Map) ? this._sessions.Count : 0
    }

    static _ResetAllSessions() {
        this._sessions := Map()
        this._active_inst_key := ""
        this._active_pid := 0
        this._debounce_inst_key := ""
        this._param_reapply_inst_key := ""
        this._loop_inst_key := ""
        this._last_fg_title := ""
        this._ClearWorkingSessionState()
    }

    static _GetInstanceKey(hwnd) {
        h := hwnd ? Integer(hwnd) : 0
        if (!h)
            return ""
        try {
            k := CatiaEdgeService.GetInstanceKey(h)
        } catch as e {
            ; 协同模块未提供接口时本地兜底，保持单实例链路可用
            try {
                if !DllCall("IsWindow", "Ptr", h, "Int")
                    return ""
                pid := 0
                DllCall("GetWindowThreadProcessId", "Ptr", h, "UInt*", &pid, "UInt")
                if (!pid)
                    return ""
                ct := this._GetProcessCtime(pid)
                if (!ct || ct < 0)
                    return ""
                return String(pid) . "|" . String(ct)
            } catch as ex {
            }
            return ""
        }
        if IsObject(k)
            return ""
        return String(k)
    }

    static _GetForegroundHwnd() {
        fg := 0
        try fg := DllCall("GetForegroundWindow", "Ptr")
        if (!fg)
            try fg := WinExist("A")
        return fg
    }

    static _GetForegroundInstanceKey() {
        return this._GetInstanceKey(this._GetForegroundHwnd())
    }

    static _GetProcessCtime(pid) {
        ; 返回 >0: 进程创建时间；0: 已退出/无效；-1: 无可用探测接口
        p := pid ? Integer(pid) : 0
        if (!p)
            return 0
        try {
            if IsSet(BifrostBridge) {
                ct := BifrostBridge.get_process_creation_time(p)
                return ct ? ct : 0
            }
        } catch as e {
        }
        try {
            if IsSet(CATIAConnector) {
                ct := CATIAConnector._get_process_creation_time(p)
                return ct ? ct : 0
            }
        } catch as e {
        }
        return -1
    }

    static _SwitchSession(new_key, hwnd := 0) {
        new_key := String(new_key)
        h := hwnd ? Integer(hwnd) : 0
        if (new_key == "")
            return false
        if (new_key == this._active_inst_key) {
            if (h)
                this._active_hwnd := h
            return false
        }
        if (this._active_inst_key != "") {
            prev_hud_vis := false
            try prev_hud_vis := (IsObject(this._hud) && this._hud.IsVisible()) ? true : false
            this._PackSession()
            if (this._sessions is Map && this._sessions.Has(this._active_inst_key)) {
                prev_sess := this._sessions[this._active_inst_key]
                if IsObject(prev_sess)
                    prev_sess.hud_was_visible := prev_hud_vis
            }
        }
        ; 双重保险：切走时取消全局防抖定时器，防止 A 的弹框落到 B
        this._CancelDebounce()
        this._CancelClickRetry()
        this._StopHudWatchTimer()
        pid := 0
        ctime := 0
        if RegExMatch(new_key, "^(\d+)\|(\d+)$", &km) {
            pid := Integer(km[1])
            ctime := Integer(km[2])
        }
        sess := ""
        if (this._sessions is Map && this._sessions.Has(new_key))
            sess := this._sessions[new_key]
        if !IsObject(sess) {
            sess := this._NewSession(new_key, pid, ctime)
            this._sessions[new_key] := sess
        } else {
            if (!sess.pid && pid)
                sess.pid := pid
            if (!sess.ctime && ctime)
                sess.ctime := ctime
        }
        this._UnpackSession(sess)
        this._active_inst_key := new_key
        this._active_pid := sess.pid
        if (h)
            this._active_hwnd := h
        ; 静默恢复：不强制弹 HUD，隐藏残留浮窗避免把 A 的浮窗留在 B 上
        if IsObject(this._hud) {
            try {
                if (this._hud.IsVisible())
                    this._hud.Hide()
            } catch as e {
            }
            try {
                if (this._hud.HasMethod("ClearSessionVisualState"))
                    this._hud.ClearSessionVisualState()
            } catch as e {
            }
            ; 多版本 CATIA 并存时按目标窗口刷新图标目录
            try this._hud.SetGraphicDir(CatiaPathProbe.ResolveGraphicDir(this._CfgGet(this._cfg, "b27_graphic_dir", ""), false, h ? h : this._active_hwnd))
        }
        this._Diag("SESSION_SWITCH", "key=" . new_key . " hwnd=" . (h ? h : this._active_hwnd))
        return true
    }

    static _EvictDeadInstances() {
        if !(this._sessions is Map)
            return
        if (this._sessions.Count == 0) {
            try CatiaEdgeService.EvictDeadCache(Map())
            return
        }
        alive_keys := Map()
        ctime_map := Map()
        dead_keys := []
        for k, sess in this._sessions {
            pid := IsObject(sess) ? Integer(sess.pid) : 0
            ct := -1
            if (pid) {
                if ctime_map.Has(pid)
                    ct := ctime_map[pid]
                else {
                    ct := this._GetProcessCtime(pid)
                    ctime_map[pid] := ct
                }
            }
            if (ct >= 0 && (!ct || ct != sess.ctime))
                dead_keys.Push(k)
            else
                alive_keys[k] := 1
        }
        for k in dead_keys {
            try this._sessions.Delete(k)
        }
        if (dead_keys.Length > 0) {
            this._Diag("EVICT_DEAD", "n=" . dead_keys.Length . " active=" . this._active_inst_key)
            if (this._active_inst_key != "" && !this._sessions.Has(this._active_inst_key)) {
                this._ClearWorkingSessionState()
                if IsObject(this._hud) {
                    try this._hud.Hide()
                }
                this._CancelDebounce()
                this._CancelClickRetry()
                this._StopHudWatchTimer()
                this._param_reapply_inst_key := ""
                this._active_inst_key := ""
                this._active_pid := 0
            }
        }
        try CatiaEdgeService.EvictDeadCache(alive_keys)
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
        pid := 0
        try pid := Integer(this._active_pid)
        if (!pid && this._active_hwnd) {
            try pid := Integer(WinGetPID("ahk_id " . this._active_hwnd))
        }
        key := pid . "|" . ev . "|" . det
        if (dedup && key == this._diag_last_key)
            return
        this._diag_last_key := key
        try {
            if (FileExist(this._diag_log_path) && FileGetSize(this._diag_log_path) > CatiaEdgeAdvisor.DIAG_MAX_BYTES)
                FileDelete(this._diag_log_path)
        } catch as e {
        }
        try {
            line := Format("{1}-{2}-{3} {4}:{5}:{6}.{7} pid={8} [{9}] {10}`r`n", A_YYYY, A_MM, A_DD, A_Hour, A_Min, A_Sec, A_MSec, pid, ev, det)
            FileAppend(line, this._diag_log_path, "UTF-8")
        } catch as e {
        }
    }

    static _InstallHooks() {
        if (this._hooks_installed)
            return
        this._cond_click_fn := ObjBindMethod(this, "_IsClickWatchActive")
        this._cond_esc_fn := ObjBindMethod(this, "_IsEscInterceptActive")
        this._cond_esc_dismiss_fn := ObjBindMethod(this, "_IsEscDismissActive")
        this._hk_lbtn_down_fn := ObjBindMethod(this, "_OnLButtonDownHook")
        this._hk_lbtn_up_fn := ObjBindMethod(this, "_OnLButtonUpHook")
        this._hk_esc_fn := ObjBindMethod(this, "_OnEscPinned")
        this._hk_esc_dismiss_fn := ObjBindMethod(this, "_OnEscDismiss")
        try {
            HotIf(this._cond_click_fn)
            Hotkey("~*LButton", this._hk_lbtn_down_fn, "On")
            Hotkey("~*LButton Up", this._hk_lbtn_up_fn, "On")
            HotIf(this._cond_esc_fn)
            Hotkey("*Esc", this._hk_esc_fn, "On")
            HotIf(this._cond_esc_dismiss_fn)
            Hotkey("~*Esc", this._hk_esc_dismiss_fn, "On")
            this._hooks_installed := true
        } catch as e {
            try HotIf(this._cond_click_fn)
            try Hotkey("~*LButton", this._hk_lbtn_down_fn, "Off")
            try Hotkey("~*LButton Up", this._hk_lbtn_up_fn, "Off")
            try HotIf(this._cond_esc_fn)
            try Hotkey("*Esc", this._hk_esc_fn, "Off")
            try HotIf(this._cond_esc_dismiss_fn)
            try Hotkey("~*Esc", this._hk_esc_dismiss_fn, "Off")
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
            try HotIf(this._cond_esc_dismiss_fn)
            try Hotkey("~*Esc", this._hk_esc_dismiss_fn, "Off")
        } finally {
            HotIf()
        }
        this._hooks_installed := false
    }

    static _IsBifrostModeActive() {
        mode := ""
        try mode := AppSettings.CATIA_Engine_Mode
        return mode == "com_bifrost"
    }

    static _IsClickWatchActive(*) {
        try {
            if (!this._running || !this._IsBifrostModeActive())
                return false
            if (IsObject(this._hud) && this._hud.IsVisible() && this._hud.IsSubmenuPinned())
                return true
            pt := this._CursorPos()
            target_hwnd := this._ResolveCursorRootWindow(pt)
            if (target_hwnd) {
                ; 直接跨窗口点击到非激活 CATIA 实例时，前台窗口仍是旧窗口；
                ; 以 WindowFromPoint + GA_ROOT 命中的实际目标窗口为准。
                return this._IsCatiaProcessWindow(target_hwnd)
            }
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
            if (!this._running || !IsObject(this._hud) || !this._hud.IsVisible() || !this._hud.IsSubmenuPinned())
                return false
            if (this._hud.HasMethod("IsEditPopupActive") && this._hud.IsEditPopupActive())
                return false
            return true
        } catch as e {
            return false
        }
    }

    static _IsEscDismissActive(*) {
        try {
            if (!this._running || !IsObject(this._hud) || !this._hud.IsVisible() || this._hud.IsSubmenuPinned())
                return false
            if (this._hud.HasMethod("IsEditPopupActive") && this._hud.IsEditPopupActive())
                return false
            return true
        } catch as e {
            return false
        }
    }

    static _OnLButtonDownHook(*) {
        if (!this._running || !this._IsBifrostModeActive())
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
        target_hwnd := this._ResolveCursorRootWindow(pt)
        if (!target_hwnd)
            target_hwnd := fg
        if (!target_hwnd || !this._IsCatiaProcessWindow(target_hwnd)) {
            this._click_down := ""
            this._Diag("CLICK_DOWN_DENY", "label=Not_CATIA", true)
            return
        }
        if (target_hwnd == fg) {
            ev := this._EvaluateForeground(target_hwnd)
            if (!ev.allowed) {
                this._click_down := ""
                this._Diag("CLICK_DOWN_DENY", "label=" . ev.label, true)
                return
            }
        } else {
            ; 跨窗口直接点击未激活 CATIA 实例：跳过非激活窗口的控件焦点拒绝，
            ; 仅校验进程与模态弹窗阻断。
            fg_class := ""
            try fg_class := StrLower(WinGetClass("ahk_id " . target_hwnd))
            if HudFocusGuard._IsForegroundBlockedDialog(target_hwnd, fg_class) {
                this._click_down := ""
                this._Diag("CLICK_DOWN_DENY", "label=DIALOG", true)
                return
            }
        }
        ; 新按下即丢弃上一次残留单击，避免边2消费边1的旧坐标
        this._last_click := ""
        this._click_down := { x: pt.x, y: pt.y, tick: A_TickCount, hwnd: target_hwnd, on_hud: false }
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
            click_hwnd := (d.hwnd && this._IsCatiaProcessWindow(d.hwnd)) ? d.hwnd : this._ResolveCursorRootWindow(pt)
            title := this._GetWindowTitleSafe(click_hwnd)
            if (title != this._last_fg_title) {
                this._last_fg_title := title
                this._CancelDebounce()
                this._CancelClickRetry()
            }
            if (this._IsBlockedDocTitle(title)) {
                this._last_click := ""
                this._CancelClickRetry()
                if IsObject(this._hud) && this._hud.IsVisible() {
                    try this._hud.Hide()
                }
                this._StopHudWatchTimer()
                this._keep_sub_view := false
                this._Diag("BLOCKED_DOC_TITLE", "hwnd=" . click_hwnd . " title=" . title, true)
                return
            }
            this._last_click := { x: pt.x, y: pt.y, tick: A_TickCount, hwnd: click_hwnd }
            this._Diag("CLICK_OK", Format("pt={1},{2} dist={3:.1f} dur={4}", pt.x, pt.y, dist, dur))
            this._ScheduleClickCheck(click_hwnd)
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

    static _OnEscDismiss(*) {
        this._ResetSelectionState("ESC_DISMISS")
    }

    static _CancelClickRetry() {
        this._click_retry_left := 0
        this._click_retry_hwnd := 0
        this._click_retry_inst_key := ""
        this._click_prev_sig := ""
        try {
            if IsObject(this._click_retry_timer_fn)
                SetTimer(this._click_retry_timer_fn, 0)
        } catch {
        }
    }

    static _ScheduleClickCheck(click_hwnd) {
        this._CancelClickRetry()
        if !IsObject(this._click_retry_timer_fn)
            this._click_retry_timer_fn := ObjBindMethod(this, "_OnClickRetryTimer")
        this._click_retry_left := CatiaEdgeAdvisor.MAX_CLICK_RETRIES
        this._click_retry_hwnd := click_hwnd ? Integer(click_hwnd) : 0
        this._click_retry_inst_key := this._GetInstanceKey(this._click_retry_hwnd)
        this._click_prev_sig := this._last_sel_sig
        try SetTimer(this._click_retry_timer_fn, -20)
    }

    static _OnClickRetryTimer() {
        if (!this._running) {
            this._CancelClickRetry()
            return
        }
        mode_ok := this._IsBifrostModeActive()
        target_hwnd := this._click_retry_hwnd ? this._click_retry_hwnd : this._GetForegroundHwnd()
        title := this._GetWindowTitleSafe(target_hwnd)
        blocked := this._IsBlockedDocTitle(title)
        if (!mode_ok || this._IsInteractingHud() || blocked) {
            this._CancelClickRetry()
            if (!mode_ok || blocked) {
                if IsObject(this._hud) && this._hud.IsVisible() {
                    try this._hud.Hide()
                }
                this._StopHudWatchTimer()
                this._keep_sub_view := false
            }
            return
        }
        if (this._busy_com || this._in_flight) {
            if (this._click_retry_left > 0) {
                this._click_retry_left -= 1
                if !IsObject(this._click_retry_timer_fn)
                    this._click_retry_timer_fn := ObjBindMethod(this, "_OnClickRetryTimer")
                try SetTimer(this._click_retry_timer_fn, -Max(100, this._CfgInt("poll_ms", 200)))
            } else {
                this._CancelClickRetry()
            }
            return
        }
        if (this._click_retry_inst_key != "" && this._IsCatiaProcessWindow(this._click_retry_hwnd)) {
            fg_hwnd := this._GetForegroundHwnd()
            fg_key := fg_hwnd ? this._GetInstanceKey(fg_hwnd) : ""
            if (fg_key == "" || fg_key != this._click_retry_inst_key) {
                this._CancelClickRetry()
                return
            }
        }
        this._last_poll_outcome := ""
        this._in_flight := true
        try {
            this._PollOnce()
        } finally {
            this._in_flight := false
        }
        outcome := String(this._last_poll_outcome)
        hard := (outcome == "NOT_PART_DESIGN" || outcome == "DIALOG_ACTIVE" || outcome == "NO_APP" || outcome == "NO_DOCUMENT" || outcome == "FG_BLOCKED" || outcome == "DISMISSED" || outcome == "CHANGED" || outcome == "NOT_ALL_EDGES" || outcome == "NON_SOLID_EDGE" || outcome == "EMPTY_CONFIRMED")
        retry_ok := false
        if (outcome == "SNAP_NULL" || outcome == "EMPTY") {
            retry_ok := true
        } else if (outcome == "UNCHANGED" && this._last_sel_sig == this._click_prev_sig) {
            retry_ok := true
        }
        if (hard || !retry_ok) {
            this._CancelClickRetry()
            return
        }
        if (outcome == "EMPTY" && this._click_retry_left <= 0) {
            this._ResetSelectionState("EMPTY_CONFIRMED")
            this._CancelClickRetry()
            return
        }
        if (this._click_retry_left > 0) {
            this._click_retry_left -= 1
            if !IsObject(this._click_retry_timer_fn)
                this._click_retry_timer_fn := ObjBindMethod(this, "_OnClickRetryTimer")
            try SetTimer(this._click_retry_timer_fn, -Max(100, this._CfgInt("poll_ms", 200)))
        } else {
            this._CancelClickRetry()
        }
    }

    static _StartHudWatchTimer() {
        if (!this._running || !IsObject(this._hud) || !this._hud.IsVisible()) {
            this._StopHudWatchTimer()
            return
        }
        if !IsObject(this._watch_timer_fn)
            this._watch_timer_fn := ObjBindMethod(this, "_OnHudWatchTimer")
        interval := Max(100, Min(250, this._CfgInt("poll_ms", 200)))
        try SetTimer(this._watch_timer_fn, interval)
    }

    static _StopHudWatchTimer() {
        try {
            if IsObject(this._watch_timer_fn)
                SetTimer(this._watch_timer_fn, 0)
        } catch {
        }
    }

    static _OnHudWatchTimer() {
        if (!this._running || !IsObject(this._hud) || !this._hud.IsVisible()) {
            this._StopHudWatchTimer()
            return
        }
        if (this._hud.HasMethod("IsEditPopupActive")) {
            try {
                if (this._hud.IsEditPopupActive())
                    return
            } catch as e {
            }
        }
        if (this._hud.HasMethod("IsSubmenuPinned")) {
            try {
                if (this._hud.IsSubmenuPinned())
                    return
            } catch as e {
            }
        }
        pt := this._CursorPos()
        if (this._hud.IsPointInside(pt.x, pt.y))
            return
        if (this._hud.HasMethod("IsSubmenuHovered")) {
            try {
                if (this._hud.IsSubmenuHovered())
                    return
            } catch as e {
            }
        }
        if !IsObject(this._last_anchor)
            return
        ax := this._last_anchor.x
        ay := this._last_anchor.y
        dist := Sqrt((pt.x - ax) * (pt.x - ax) + (pt.y - ay) * (pt.y - ay))
        if (dist > 260) {
            this._dismissed_sig := this._last_sel_sig
            this._CancelDebounce()
            this._CancelClickRetry()
            try this._hud.Hide()
            this._keep_sub_view := false
            this._StopHudWatchTimer()
            this._Diag("DISMISS_FAR", Format("sig={1} dist={2:.1f}", this._last_sel_sig, dist))
        }
    }

    static _IsBlockedDocTitle(title) {
        return RegExMatch(StrLower(String(title)), "\.(?:catdrawing|catprocess|catanalysis|catalog|catmaterial)(?:\s*\]|\s*\*|\s|$)") ? true : false
    }

    static _GetWindowTitleSafe(hwnd) {
        h := hwnd ? Integer(hwnd) : 0
        if (!h)
            return ""
        try {
            return String(WinGetTitle("ahk_id " . h))
        } catch as e {
            return ""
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

    static _NormalizeRootWindow(hwnd) {
        h := hwnd ? Integer(hwnd) : 0
        if (!h)
            return 0
        try {
            if DllCall("IsWindow", "Ptr", h, "Int") {
                root := DllCall("GetAncestor", "Ptr", h, "UInt", 2, "Ptr")
                if (root)
                    return Integer(root)
            }
        } catch {
        }
        return h
    }

    static _GetWindowPid(hwnd) {
        h := hwnd ? Integer(hwnd) : 0
        if (!h)
            return 0
        pid := 0
        try DllCall("GetWindowThreadProcessId", "Ptr", h, "UInt*", &pid, "UInt")
        return pid ? Integer(pid) : 0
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
        c_hwnd := this._NormalizeRootWindow(Integer(this._ToNum(this._Val(c, "hwnd", 0), 0)))
        fg_h := this._NormalizeRootWindow(Integer(this._ToNum(fg_hwnd ? fg_hwnd : 0, 0)))
        if (c_hwnd && fg_h && c_hwnd != fg_h) {
            ; 同一 CATIA 实例内的子窗口/MDI 子帧与主框架同 PID，必须允许匹配；
            ; 仅跨进程窗口差异才判为 CLICK_HWND_MISMATCH。
            if (this._GetWindowPid(c_hwnd) != this._GetWindowPid(fg_h)) {
                this._last_click := ""
                this._Diag("CLICK_HWND_MISMATCH", Format("click={1} fg={2}", c_hwnd, fg_h))
                return ""
            }
        }
        this._last_click := ""
        return { x: Integer(c.x), y: Integer(c.y), age: age }
    }

    static _ClearLoopState(clear_active_mode := true) {
        this._loop_plan := ""
        this._loop_count_a := 0
        this._loop_count_b := 0
        this._loop_is_shift := false
        this._loop_hwnd := 0
        this._loop_inst_key := ""
        this._loop_all_edges := []
        if (clear_active_mode)
            this._active_similar_mode := ""
        if IsObject(this._hud) {
            try this._hud.SetLoopState("")
        }
    }

    static _ResetSelectionState(reason) {
        this._CancelDebounce()
        this._CancelClickRetry()
        this._StopHudWatchTimer()
        try {
            if IsObject(this._param_reapply_timer_fn)
                SetTimer(this._param_reapply_timer_fn, 0)
        } catch {
        }
        this._param_reapply_inst_key := ""
        this._ClearLoopState()
        prev := this._last_sel_sig
        this._last_sel_sig := ""
        this._dismissed_sig := ""
        this._last_view_mode := ""
        this._last_anchor := ""
        this._current_snapshot := ""
        this._empty_streak := 0
        this._keep_sub_view := false
        this._restore_hud_pending := false
        this._last_click := ""
        this._click_down := ""
        if IsObject(this._hud) && this._hud.IsVisible() {
            try this._hud.Hide()
        }
        this._Diag("RESET", "reason=" . reason . " prev=" . prev)
    }

    static ReloadConfig() {
        this._cfg := this._LoadCfg()
        this._current_scope := "body"
        this._CancelClickRetry()
        this._StopHudWatchTimer()
        try CatiaEdgeService.ClearCache()
        if IsObject(this._hud) {
            if this._hud.HasMethod("SetGraphicDir") {
                try this._hud.SetGraphicDir(CatiaPathProbe.ResolveGraphicDir(this._CfgGet(this._cfg, "b27_graphic_dir", ""), false, this._active_hwnd))
            }
            this._SyncHudParams()
        }
        this._last_sel_sig := ""
        this._last_view_mode := ""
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
        if IsSet(AppSettings) {
            AppSettings.SaveEdgeAdvisorConfig(normalized)
            this._local_cfg_override := ""
        } else {
            this._local_cfg_override := normalized
        }
        this.ReloadConfig()
        if IsObject(this._hud) {
            try this._hud.SetGraphicDir(CatiaPathProbe.ResolveGraphicDir(this._CfgGet(this._cfg, "b27_graphic_dir", ""), false, this._active_hwnd))
        }
        this._status_text := "配置已应用"
    }

    static _ResetDialogConfig() {
        defaults := this._DefaultCfg()
        this._ApplyDialogConfig(defaults)
        if IsObject(this._hud) {
            try this._hud.SetGraphicDir(CatiaPathProbe.ResolveGraphicDir(this._CfgGet(this._cfg, "b27_graphic_dir", ""), false, this._active_hwnd))
        }
        return defaults
    }

    static OnForegroundChanged(hwnd) {
        if (!this._running)
            return
        try {
            this._EvictDeadInstances()
            if (IsObject(this._hud) && this._hud.HasMethod("IsEditPopupActive")) {
                try {
                    if (this._hud.IsEditPopupActive())
                        return
                } catch as e {
                }
            }
            fg := hwnd ? Integer(hwnd) : 0
            if (this._busy_com || this._in_flight || this._IsInteractingHud()) {
                this._Diag("FG_SKIP_BUSY_OR_HUD", "hwnd=" . fg, true)
                return
            }
            title := this._GetWindowTitleSafe(fg)
            if (title != this._last_fg_title) {
                this._last_fg_title := title
                this._CancelDebounce()
                this._CancelClickRetry()
                if (this._IsBlockedDocTitle(title)) {
                    this._paused_by_fg := true
                    if IsObject(this._hud) && this._hud.IsVisible() {
                        try this._hud.Hide()
                    }
                    this._StopHudWatchTimer()
                    this._keep_sub_view := false
                    this._Diag("BLOCKED_DOC_TITLE", "hwnd=" . fg . " title=" . title, true)
                    return
                }
            } else if (this._IsBlockedDocTitle(title)) {
                this._paused_by_fg := true
                this._CancelDebounce()
                this._CancelClickRetry()
                if IsObject(this._hud) && this._hud.IsVisible() {
                    try this._hud.Hide()
                }
                this._StopHudWatchTimer()
                this._keep_sub_view := false
                return
            }
            ev := this._EvaluateForeground(fg)
            allowed := ev.allowed ? true : false
            if (allowed) {
                this._paused_by_fg := false
                ; 事件驱动：仅在有效左键单击后由 ReadSelectionSnapshot 实时读取工作台，不再定时轮询
                fg_key := this._GetInstanceKey(fg)
                if (fg_key != "" && fg_key != this._active_inst_key) {
                    this._SwitchSession(fg_key, fg)
                }
                return
            }
            this._paused_by_fg := true
            this._CancelDebounce()
            this._CancelClickRetry()
            this._StopHudWatchTimer()
            if IsObject(this._hud) {
                try this._hud.Hide()
            }
            this._Diag("HIDE_FG_EVT", "hwnd=" . fg . " label=" . this._Val(ev, "label", ""), true)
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
            this._EvictDeadInstances()
            if (this._busy_com) {
                this._Diag("POLL_SKIP_BUSY", "busy_com=true", true)
            } else {
                this._PollOnce()
            }
        } catch as e {
            this._status_text := "轮询异常: " . e.Message
        } finally {
            this._in_flight := false
        }
    }

    static _PollOnce() {
        this._last_poll_outcome := ""
        if (!this._running)
            return
        if (this._busy_com)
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
            this._StopHudWatchTimer()
            this._keep_sub_view := false
            this._last_poll_outcome := "FG_BLOCKED"
            return
        }

        fg_hwnd := 0
        try fg_hwnd := DllCall("GetForegroundWindow", "Ptr")
        if (!fg_hwnd)
            try fg_hwnd := WinExist("A")

        ; 用户正在拖动/点击浮窗自身时绝不隐藏、不打断
        if (this._IsInteractingHud()) {
            this._last_poll_outcome := "DISMISSED"
            return
        }
        ; 浮窗不可见时二级菜单保持标志失效，避免新选区命中 SIMILAR_SYNC 分支不重弹
        if (!IsObject(this._hud) || !this._hud.IsVisible()) {
            this._keep_sub_view := false
            this._StopHudWatchTimer()
        }

        ev := this._EvaluateForeground(fg_hwnd)
        if (!ev.allowed) {
            this._paused_by_fg := true
            this._CancelDebounce()
            if IsObject(this._hud) && this._hud.IsVisible() {
                try this._hud.Hide()
                this._Diag("HIDE_FG", "label=" . this._Val(ev, "label", ""), true)
            }
            this._StopHudWatchTimer()
            this._keep_sub_view := false
            this._last_poll_outcome := "FG_BLOCKED"
            ; 保留 _last_sel_sig / _dismissed_sig / _last_anchor
            return
        }
        this._paused_by_fg := false

        fg_key := this._GetInstanceKey(fg_hwnd)
        if (fg_key == "") {
            ; 进程已死/无效句柄：隐藏浮窗并返回，绝不串台
            if IsObject(this._hud) && this._hud.IsVisible() {
                try this._hud.Hide()
                this._Diag("HIDE_INVALID_INST", "hwnd=" . fg_hwnd, true)
            }
            this._CancelDebounce()
            this._StopHudWatchTimer()
            this._keep_sub_view := false
            this._last_poll_outcome := "NO_APP"
            return
        }
        if (fg_key != this._active_inst_key) {
            this._SwitchSession(fg_key, fg_hwnd)
        }

        ; COM 读取期间持有 _busy_com，阻止 OnForegroundChanged 回调切会话打断轮询
        snap := ""
        this._busy_com := true
        try {
            snap := this._ReadSnapshot(fg_hwnd)
        } finally {
            this._busy_com := false
        }
        ; 若读取期间会话被切换，丢弃本次快照，绝不把旧实例结果写入新会话
        if (this._active_inst_key != fg_key) {
            this._Diag("POLL_SNAPSHOT_STALE", "fg_key=" . fg_key . " active=" . this._active_inst_key, true)
            this._last_poll_outcome := "CHANGED"
            return
        }
        if !IsObject(snap) {
            this._snap_null_streak += 1
            if (this._snap_null_streak < 2) {
                this._Diag("NON_OK_WAIT", "snap=null streak=" . this._snap_null_streak, true)
                this._last_poll_outcome := "SNAP_NULL"
                return
            }
            ; 连续失败时保留全部锁定与抑制状态
            this._CancelDebounce()
            this._empty_streak := 0
            if IsObject(this._hud) && this._hud.IsVisible() && !this._IsInteractingHud() {
                try this._hud.Hide()
            }
            this._StopHudWatchTimer()
            this._keep_sub_view := false
            this._Diag("NON_OK", "snap=null streak=" . this._snap_null_streak, true)
            this._last_poll_outcome := "SNAP_NULL"
            return
        }
        this._snap_null_streak := 0

        snap_ok := this._HasKey(snap, "ok") ? this._ToBool(this._Val(snap, "ok", true), true) : true
        if (!snap_ok) {
            reason := String(this._Val(snap, "reason", ""))
            if (reason == "NOT_ALL_EDGES" || reason == "NON_SOLID_EDGE") {
                this._last_poll_outcome := reason
                this._ResetSelectionState(reason)
                return
            }
            this._CancelDebounce()
            this._empty_streak := 0
            if IsObject(this._hud) && this._hud.IsVisible() {
                try this._hud.Hide()
            }
            this._StopHudWatchTimer()
            this._keep_sub_view := false
            this._Diag("NON_OK", "reason=" . reason, true)
            this._last_poll_outcome := (reason != "") ? reason : "NO_APP"
            ; 保留全部锁定与抑制状态
            return
        }

        count := this._SnapshotCount(snap)
        if (count <= 0) {
            this._last_poll_outcome := "EMPTY"
            this._empty_streak += 1
            if (this._empty_streak < CatiaEdgeAdvisor.EMPTY_CONFIRM_STREAK) {
                this._CancelDebounce()
                this._Diag("EMPTY_WAIT", "streak=" . this._empty_streak, true)
                return
            }
            this._ResetSelectionState("EMPTY_CONFIRMED")
            this._last_poll_outcome := "EMPTY_CONFIRMED"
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
            this._restore_hud_pending := false
            this._last_sel_sig := sig
            this._last_poll_outcome := "DISMISSED"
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
                        this._CancelClickRetry()
                        try this._hud.Hide()
                        this._keep_sub_view := false
                        this._StopHudWatchTimer()
                        this._Diag("DISMISS_FAR", Format("sig={1} dist={2:.1f}", sig, dist))
                        this._last_poll_outcome := "DISMISSED"
                        return
                    }
                }
            }
        }

        ; 保持二级菜单视图前确认锚点窗口仍属当前实例，避免跨实例复用
        if (this._keep_sub_view && this._active_inst_key != "") {
            keep_hwnd := this._active_hwnd ? this._active_hwnd : fg_hwnd
            if (this._GetInstanceKey(keep_hwnd) != this._active_inst_key)
                this._keep_sub_view := false
        }

        if (sig != this._last_sel_sig) {
            this._last_poll_outcome := "CHANGED"
            this._restore_hud_pending := false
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
                    inst_key: this._active_inst_key,
                    anchor: { x: Integer(anchor.x), y: Integer(anchor.y) },
                    mode: sel_mode,
                    is_line: is_line,
                    count: count,
                    snapshot: snap
                }
                this._ScheduleDebounce()
                this._Diag("QUEUE_SHOW", Format("sig={1} anchor={2},{3} age={4}", sig, anchor.x, anchor.y, this._HasKey(anchor, "age") ? anchor.age : -1))
            }
        } else {
            this._last_poll_outcome := "UNCHANGED"
            if (this._restore_hud_pending) {
                if (IsObject(this._hud) && this._hud.IsVisible()) {
                    this._restore_hud_pending := false
                } else if (IsObject(this._last_anchor)) {
                    ; 切回原实例且真实选区仍一致：静默恢复此前被隐藏的 HUD
                    this._restore_hud_pending := false
                    this._last_view_mode := sel_mode
                    this._ShowHudForSnapshot(snap, fg_hwnd, sel_mode, is_line, this._last_anchor)
                }
            } else if (IsObject(this._hud) && this._hud.IsVisible() && !this._keep_sub_view && sel_mode != this._last_view_mode) {
                if (IsObject(this._last_anchor)) {
                    this._last_view_mode := sel_mode
                    this._ShowHudForSnapshot(snap, fg_hwnd, sel_mode, is_line, this._last_anchor)
                }
            }
        }
        if IsObject(this._hud) && this._hud.IsVisible()
            this._StartHudWatchTimer()
    }

    static _ScheduleDebounce() {
        this._debounce_inst_key := this._active_inst_key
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
        debounce_key := this._debounce_inst_key
        this._debounce_inst_key := ""
        if !IsObject(ctx)
            return
        ; 实时前台实例与调度时不一致则丢弃，防止 A 的防抖弹框落到 B
        fg_key := this._GetForegroundInstanceKey()
        ctx_key := this._HasKey(ctx, "inst_key") ? String(ctx.inst_key) : ""
        if (fg_key == "" || debounce_key == "" || fg_key != debounce_key || debounce_key != this._active_inst_key || this._active_inst_key == "" || (ctx_key != "" && ctx_key != debounce_key))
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
        this._debounce_inst_key := ""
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
        try this._hud.SetGraphicDir(CatiaPathProbe.ResolveGraphicDir(this._CfgGet(this._cfg, "b27_graphic_dir", ""), false, hwnd))
        this._active_hwnd := hwnd
        this._current_snapshot := snap
        this._last_anchor := { x: Integer(anchor.x), y: Integer(anchor.y) }
        count := this._SnapshotCount(snap)
        status := this._status_text
        if (status == "" || status == "已启动" || InStr(status, "待机"))
            status := Format("已选 {1} 条边", count)
        view := Map(
            "mode", mode,
            "scope", "body",
            "is_line", is_line ? true : false,
            "status", status,
            "submenu_visible", this._hud.IsSubmenuVisible()
        )
        try {
            this._hud.Show(Integer(anchor.x), Integer(anchor.y), view)
            this._StartHudWatchTimer()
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
            on_param_change: ObjBindMethod(this, "_OnParamChange"),
            on_loop_step: ObjBindMethod(this, "_OnLoopStep")
        }
        this._hud := EdgeAdvisorHud(cb, this._cfg)
        try this._hud.SetGraphicDir(CatiaPathProbe.ResolveGraphicDir(this._CfgGet(this._cfg, "b27_graphic_dir", ""), false, this._active_hwnd))
        return this._hud
    }

    ; ---------------- 前台守卫与快照解析 ----------------

    static _IsCatiaProcessWindow(hwnd) {
        if (!hwnd)
            return false
        h := Integer(hwnd)
        try {
            if !DllCall("IsWindow", "Ptr", h, "Int")
                return false
        } catch {
            return false
        }
        try {
            return StrLower(WinGetProcessName("ahk_id " . h)) == "cnext.exe"
        } catch {
            return false
        }
    }

    static _ResolveCursorRootWindow(pt := "") {
        if !IsObject(pt)
            pt := this._CursorPos()
        px := Integer(this._ToNum(this._Val(pt, "x", 0), 0))
        py := Integer(this._ToNum(this._Val(pt, "y", 0), 0))
        lparam := (Integer(px) & 0xFFFFFFFF) | (Integer(py) << 32)
        w := 0
        try w := DllCall("WindowFromPoint", "Int64", lparam, "Ptr")
        if (!w)
            return 0
        root := 0
        try root := DllCall("GetAncestor", "Ptr", w, "UInt", 2, "Ptr")
        return root ? Integer(root) : Integer(w)
    }

    static _EvaluateForeground(fg_hwnd) {
        if (!fg_hwnd || !this._IsCatiaProcessWindow(fg_hwnd))
            return { allowed: false, dialog: false, label: "Not_CATIA" }
        res := ""
        allow := false
        try {
            res := HudFocusGuard.Evaluate(fg_hwnd)
            if IsObject(res)
                allow := this._Val(res, "allow", false) ? true : false
        } catch as e {
            allow := false
        }
        if (allow)
            return { allowed: true, dialog: false, label: "Main_Interface" }
        if (this._CfgBool("allow_dialog_mode", false)) {
            try {
                if (CatiaEdgeService.IsFilletOrChamferDialogActive(fg_hwnd))
                    return { allowed: true, dialog: true, label: "Dialog_Mode" }
            } catch as e {
            }
        }
        reason := ""
        if IsObject(res)
            reason := String(this._Val(res, "reason", ""))
        return { allowed: false, dialog: false, label: reason }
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
            snap := CatiaEdgeService.ReadSelectionSnapshot(hwnd, this._CfgBool("allow_dialog_mode", false), this._last_sel_sig, this._current_snapshot)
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

    ; ---------------- 回调：命令 / 相似边 / 参数 / Loop ----------------

    static _OnCommand(cmd_kind) {
        if (this._busy_com) {
            this._Diag("BUSY_SKIP", "cmd=" . String(cmd_kind), true)
            return
        }
        this._busy_com := true
        try {
            this._dismissed_sig := this._last_sel_sig
            this._CancelDebounce()
            if IsObject(this._hud) {
                try this._hud.Hide()
            }
            this._StopHudWatchTimer()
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
        } finally {
            this._busy_com := false
        }
    }

    static _SyncHudParams() {
        if !IsObject(this._hud)
            return
        if !IsObject(this._cfg)
            this._cfg := this._LoadCfg()
        try {
            this._hud.SetParams(
                this._CfgGet(this._cfg, "angle_tol_deg", 5.0),
                this._CfgGet(this._cfg, "len_tol_mm", 0.1)
            )
        } catch as e {
        }
    }

    static _OnParamChange(key, val) {
        if !IsObject(this._cfg)
            this._cfg := this._LoadCfg()
        k := String(key)
        if (k == "angle_tol_deg") {
            ap := this._ParseNumStrict(val)
            if (!ap.ok || ap.val < 0.0)
                return
            this._cfg["angle_tol_deg"] := this._ClampNum(ap.val, 0.0, 89.0, 5.0)
        } else if (k == "len_tol_mm") {
            lp := this._ParseNumStrict(val)
            if (!lp.ok)
                return
            if (lp.val < 0.0)
                this._cfg["len_tol_mm"] := -1.0
            else
                this._cfg["len_tol_mm"] := this._ClampNum(lp.val, 0.0, 1000.0, 0.1)
        } else if (k == "filter_tangent") {
            ; 相切过滤写死开启，忽略外部修改
            this._cfg["filter_tangent"] := true
            return
        } else {
            return
        }
        this._cfg["scope"] := "body"
        this._cfg["filter_tangent"] := true
        this._Diag("PARAM_CHG", Format("{1}={2} mode={3}", k, this._cfg[k], this._active_similar_mode))
        this._SyncHudParams()

        ; 防抖落盘 450ms
        if !IsObject(this._param_save_timer_fn)
            this._param_save_timer_fn := ObjBindMethod(this, "_FlushCfgSave")
        this._param_save_pending := true
        if IsSet(AppSettings) && AppSettings.HasMethod("RegisterPendingFlush") {
            try AppSettings.RegisterPendingFlush("edge_advisor_cfg", ObjBindMethod(this, "_FlushPendingIfDirty"))
        }
        try SetTimer(this._param_save_timer_fn, 0)
        try SetTimer(this._param_save_timer_fn, -450)

        ; 相似边模式下防抖实时重算并替换选区 120ms
        hud_visible := false
        try hud_visible := (IsObject(this._hud) && this._hud.IsVisible()) ? true : false
        snap_valid := IsObject(this._current_snapshot)
        if (snap_valid && !(this._current_snapshot is Array) && this._HasKey(this._current_snapshot, "ok"))
            snap_valid := this._ToBool(this._Val(this._current_snapshot, "ok", true), true)
        if (hud_visible && this._active_similar_mode == "similar" && snap_valid && this._SnapshotIsLine(this._current_snapshot)) {
            if !IsObject(this._param_reapply_timer_fn)
                this._param_reapply_timer_fn := ObjBindMethod(this, "_OnParamReapplyTimer")
            this._param_reapply_inst_key := this._active_inst_key
            try SetTimer(this._param_reapply_timer_fn, 0)
            try SetTimer(this._param_reapply_timer_fn, -120)
        }
    }

    static _FlushPendingIfDirty() {
        if (this._param_save_pending)
            this._FlushCfgSave()
    }

    static _FlushCfgSave() {
        try {
            if IsObject(this._param_save_timer_fn)
                SetTimer(this._param_save_timer_fn, 0)
        } catch {
        }
        if !IsSet(AppSettings)
            return
        if !IsObject(this._cfg)
            return
        try {
            AppSettings.SaveEdgeAdvisorConfig(this._cfg)
            this._param_save_pending := false
            if AppSettings.HasMethod("UnregisterPendingFlush")
                AppSettings.UnregisterPendingFlush("edge_advisor_cfg")
        } catch as err {
            if IsSet(Logger)
                Logger.info("保存选边推荐参数失败: " . err.Message)
            this._status_text := "保存选边推荐参数失败: " . err.Message
        }
    }

    static _OnParamReapplyTimer() {
        static retried := false
        ; 绑定调度时的实例键：前台已切换则直接丢弃，绝不把 A 的参数重应用打到 B
        sched_key := this._param_reapply_inst_key
        fg_key := this._GetForegroundInstanceKey()
        if (sched_key == "" || fg_key == "" || fg_key != sched_key || sched_key != this._active_inst_key) {
            this._param_reapply_inst_key := ""
            retried := false
            this._Diag("PARAM_REAPPLY_DROP", "fg_key=" . fg_key . " sched_key=" . sched_key, true)
            return
        }
        if (this._busy_com) {
            this._Diag("PARAM_REAPPLY_BUSY", "mode=similar", true)
            if (!retried) {
                retried := true
                try {
                    if IsObject(this._param_reapply_timer_fn) {
                        SetTimer(this._param_reapply_timer_fn, 0)
                        SetTimer(this._param_reapply_timer_fn, -120)
                    }
                } catch {
                }
            }
            return
        }
        retried := false
        this._param_reapply_inst_key := ""
        this._Diag("PARAM_REAPPLY", "mode=similar")
        this._OnSimilarMode("similar", this._last_similar_shift)
    }

    static _OnSimilarMode(mode, is_shift := false) {
        mode := String(mode)
        if (this._busy_com) {
            this._Diag("BUSY_SKIP", "similar mode=" . mode, true)
            return
        }
        this._busy_com := true
        try {
        this._active_similar_mode := mode
        this._last_similar_shift := is_shift ? true : false
        if (mode != "loop" && mode != "curve_loop")
            this._ClearLoopState(false)
        if (mode != "similar") {
            try {
                if IsObject(this._param_reapply_timer_fn)
                    SetTimer(this._param_reapply_timer_fn, 0)
            } catch {
            }
            this._param_reapply_inst_key := ""
        }
        hwnd := this._active_hwnd
        if (!hwnd) {
            try hwnd := DllCall("GetForegroundWindow", "Ptr")
        }
        if !IsObject(this._cfg)
            this._cfg := this._LoadCfg()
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
            ; 扫描固定仅限当前 Body，禁止任何范围回退
            scan_t0 := A_TickCount
            scan_cfg := Map()
            if (this._cfg is Map) {
                for ck, cv in this._cfg
                    scan_cfg[ck] := cv
            }
            scan_cfg["scan_mode"] := mode
            scan := CatiaEdgeService.ScanCandidateEdges(hwnd, "body", seed_edge, scan_cfg)
            scan_cost := A_TickCount - scan_t0
            scan_ok_d := IsObject(scan) ? this._ToBool(this._Val(scan, "ok", true), true) : true
            scan_reason_d := IsObject(scan) ? String(this._Val(scan, "reason", "")) : ""
            scan_elapsed_d := IsObject(scan) ? this._Val(scan, "elapsed_ms", scan_cost) : scan_cost
            scan_seen_d := IsObject(scan) ? this._Val(scan, "total_seen", 0) : 0
            scan_cache_d := IsObject(scan) ? this._Val(scan, "from_cache", false) : false
            this._Diag("SCAN_DONE", Format("ok={1} reason={2} elapsed_ms={3} total_seen={4} from_cache={5}", scan_ok_d, scan_reason_d, scan_elapsed_d, scan_seen_d, scan_cache_d))
            if (this._IsScanFused(scan)) {
                scan_msg_d := IsObject(scan) ? String(this._Val(scan, "message", "")) : ""
                scan_seen_i := Integer(Round(this._ToNum(scan_seen_d, 0)))
                fmsg := "超限熔断"
                if (scan_reason_d == "TOO_MANY_EDGES" || InStr(scan_msg_d, "超限")) {
                    if (scan_seen_i > 0)
                        fmsg := Format("超限熔断 ({1}边)", scan_seen_i)
                } else if (scan_msg_d != "") {
                    fmsg := scan_msg_d
                }
                this._hud.SetStatus(fmsg)
                this._status_text := fmsg
                return
            }
            if IsObject(scan) && !(scan is Array) && this._HasKey(scan, "ok") {
                okv := this._ToBool(this._Val(scan, "ok", true), true)
                if (!okv) {
                    reason := String(this._Val(scan, "reason", ""))
                    scan_msg := String(this._Val(scan, "message", ""))
                    ; 有中文详细原因时直接展示，不再用 "扫描失败: reason" 覆盖
                    if (scan_msg != "")
                        msg := scan_msg
                    else if (reason == "BODY_SEARCH_FAILED")
                        msg := "当前 Body 边线搜索失败，已中止（禁止回退全文档）"
                    else if (reason != "")
                        msg := "扫描失败: " . reason
                    else
                        msg := "扫描失败"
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
            ; filter_tangent 写死为 true，直线模式始终预过滤
            is_straight_mode := (mode == "similar" || mode == "parallel_sharp" || mode == "parallel_same_len" || mode == "draft_angle" || mode == "dir_and_len")
            if is_straight_mode {
                try {
                    ; 先按有效容差预筛候选直线边，再仅对 pre_cands 补面几何
                    angle := this._ToNum(this._Val(this._cfg, "angle_tol_deg", 5.0), 5.0)
                    len := this._ToNum(this._Val(this._cfg, "len_tol_mm", 0.1), 0.1)
                    strict_dir_tol := this._ToNum(this._Val(this._cfg, "strict_dir_tol_deg", 0.1), 0.1)
                    strict_len_tol := this._ToNum(this._Val(this._cfg, "strict_len_tol_mm", 0.01), 0.01)
                    if (mode == "parallel_sharp") {
                        angle := strict_dir_tol
                        len := -1.0
                    } else if (mode == "parallel_same_len") {
                        angle := strict_dir_tol
                        len := strict_len_tol
                    } else if (mode == "draft_angle") {
                        len := strict_len_tol
                    }
                    eff_ang := (angle == 0.0) ? 0.01 : angle
                    eff_len := (len == 0.0) ? 0.001 : len
                    no_len_filter := (len < 0)
                    seed_is_line := this._ToBool(this._Val(seed_edge, "is_line", false), false)
                    pre_cands := []
                    if (seed_is_line) {
                        seed_dir := EdgeGeometry._EdgeDir(seed_edge)
                        seed_len := EdgeGeometry._EdgeLen(seed_edge)
                        for ce in cand {
                            if !IsObject(ce) || !this._ToBool(this._Val(ce, "is_line", false), false)
                                continue
                            if (EdgeGeometry.AngleDegBetweenDirs(seed_dir, EdgeGeometry._EdgeDir(ce), true) > eff_ang)
                                continue
                            if (!no_len_filter && Abs(EdgeGeometry._EdgeLen(ce) - seed_len) > eff_len)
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
            } else if (mode == "loop" || mode == "curve_loop" || mode == "ring") {
                ; loop/curve_loop/ring：仅对已测量且含 face_keys 的候选补面几何（受 max_ms 预算保护）
                try {
                    face_cands := []
                    for ce in cand {
                        if !IsObject(ce)
                            continue
                        if !this._ToBool(this._Val(ce, "measured", false), false)
                            continue
                        fks := this._Val(ce, "face_keys", [])
                        if !(fks is Array) || fks.Length == 0
                            continue
                        face_cands.Push(ce)
                    }
                    if (face_cands.Length > 0) {
                        fg_res := CatiaEdgeService.EnsureFaceGeoms(hwnd, face_cands, face_geom_map, this._cfg)
                        if IsObject(fg_res)
                            face_geom_map := fg_res
                    }
                } catch as e {
                }
            }
            match_mode := mode
            match_cfg := this._cfg
            if (mode == "dir_and_len") {
                try {
                    mc := Map()
                    for mk, mv in this._cfg
                        mc[mk] := mv
                    ang_raw := this._ToNum(this._Val(this._cfg, "angle_tol_deg", 5.0), 5.0)
                    len_raw := this._ToNum(this._Val(this._cfg, "len_tol_mm", 0.1), 0.1)
                    mc["angle_tol_deg"] := (ang_raw == 0.0) ? 0.01 : ang_raw
                    mc["len_tol_mm"] := (len_raw < 0) ? 1000000000.0 : ((len_raw == 0.0) ? 0.001 : len_raw)
                    mc["filter_tangent"] := true
                    mc["scope"] := "body"
                    match_cfg := mc
                } catch as e {
                    match_cfg := this._cfg
                }
            }
            match_res := EdgeGeometry.MatchEdges(seed_edge, cand, match_mode, match_cfg, face_geom_map)
            if (!IsObject(match_res) || !this._ToBool(this._Val(match_res, "ok", false), false)) {
                m_msg := IsObject(match_res) ? String(this._Val(match_res, "message", "")) : ""
                status := (m_msg != "") ? m_msg : "匹配失败"
                this._hud.SetStatus(status)
                this._status_text := status
                return
            }
            is_loop_mode := (mode == "loop" || mode == "curve_loop")
            if is_loop_mode {
                this._loop_plan := match_res
                this._loop_count_a := Integer(this._ToNum(this._Val(match_res, "count_a", 0), 0))
                this._loop_count_b := Integer(this._ToNum(this._Val(match_res, "count_b", 0), 0))
                this._loop_is_shift := is_shift ? true : false
                this._loop_hwnd := Integer(hwnd)
                this._loop_inst_key := this._GetInstanceKey(this._loop_hwnd)
                this._loop_all_edges := cand
                chain_a := this._Val(match_res, "chain_a", [])
                chain_b := this._Val(match_res, "chain_b", [])
                loop_max_a := (chain_a is Array) ? chain_a.Length : 0
                loop_max_b := (chain_b is Array) ? chain_b.Length : 0
                try {
                    this._hud.SetLoopState({
                        active: true,
                        count_a: this._loop_count_a,
                        max_a: loop_max_a,
                        count_b: this._loop_count_b,
                        max_b: loop_max_b,
                        is_closed: this._ToBool(this._Val(match_res, "is_closed", false), false),
                        stop_a: this._Val(match_res, "stop_a", ""),
                        stop_b: this._Val(match_res, "stop_b", "")
                    })
                } catch as e {
                }
            }
            matched_indices := this._Val(match_res, "matched_indices", [])
            refs := this._RefsForIndices(cand, matched_indices)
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
            unk := Integer(this._ToNum(this._Val(match_res, "unknown_count", 0), 0))
            status := (unk > 0) ? Format("已匹配 {1} 条（含 {2} 未判定）", n, unk) : Format("已匹配 {1} 条", n)
            if is_loop_mode {
                status := Format("已选 {1} 条边", n)
                if (this._ToBool(this._Val(match_res, "is_closed", false), false))
                    status .= " · 闭环"
                else {
                    lmsg := String(this._Val(match_res, "message", ""))
                    if (lmsg != "")
                        status .= " · " . lmsg
                }
            } else if (mode == "ring") {
                status := Format("已选 {1} 条边", n)
                rmsg := String(this._Val(match_res, "message", ""))
                if (rmsg != "")
                    status .= " · " . rmsg
            }
            apply_ok := true
            if IsObject(apply_res) {
                okv := this._ToBool(this._Val(apply_res, "ok", true), true)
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
            this._Diag("SIMILAR_APPLY", Format("mode={1} refs={2} apply_ok={3}", mode, refs.Length, apply_ok))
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
        } finally {
            this._busy_com := false
        }
    }

    static _OnLoopStep(side, delta) {
        if (this._busy_com) {
            this._Diag("BUSY_SKIP", "loop side=" . String(side), true)
            return
        }
        this._busy_com := true
        try {
        if !IsObject(this._loop_plan) || this._loop_hwnd == 0
            return
        if !IsObject(this._loop_all_edges) || this._loop_all_edges.Length <= 0
            return
        ; Loop 步进必须绑定原实例且实时前台一致，否则挂起返回，绝不向后台实例发选区
        fg_key := this._GetForegroundInstanceKey()
        if (this._loop_inst_key == "" || fg_key != this._loop_inst_key || this._loop_inst_key != this._active_inst_key || this._GetInstanceKey(this._loop_hwnd) != this._loop_inst_key) {
            this._Diag("LOOP_STEP_DEFER", Format("side={1} fg_key={2} loop_key={3}", String(side), fg_key, this._loop_inst_key), true)
            return
        }
        d := Integer(this._ToNum(delta, 0))
        if (d == 0)
            return
        sd := String(side)
        next_a := this._loop_count_a
        next_b := this._loop_count_b
        if (sd == "a")
            next_a := this._loop_count_a + d
        else
            next_b := this._loop_count_b + d
        sliced := EdgeGeometry.SliceLoopSelection(this._loop_plan, next_a, next_b)
        if !IsObject(sliced)
            return
        if (sliced.count_a == this._loop_count_a && sliced.count_b == this._loop_count_b)
            return
        this._loop_count_a := sliced.count_a
        this._loop_count_b := sliced.count_b
        matched_indices := this._Val(sliced, "matched_indices", [])
        refs := this._RefsForIndices(this._loop_all_edges, matched_indices)
        apply_res := ""
        try {
            apply_res := CatiaEdgeService.ApplySelection(this._loop_hwnd, refs, this._loop_is_shift ? true : false)
        } catch as e {
            status := "Loop 应用失败: " . e.Message
            if IsObject(this._hud) {
                try this._hud.SetStatus(status)
            }
            this._status_text := status
            return
        }
        apply_ok := true
        if IsObject(apply_res) {
            if (this._HasKey(apply_res, "ok") && !this._ToBool(this._Val(apply_res, "ok", true), true))
                apply_ok := false
        } else if (!apply_res) {
            apply_ok := false
        }
        if (!apply_ok) {
            status := "Loop 应用选区失败"
            if IsObject(this._hud) {
                try this._hud.SetStatus(status)
            }
            this._status_text := status
            return
        }
        this._keep_sub_view := true
        new_snap := this._ReadSnapshot(this._loop_hwnd)
        if (IsObject(new_snap) && this._ToBool(this._Val(new_snap, "ok", true), true) && this._SnapshotCount(new_snap) > 0) {
            this._current_snapshot := new_snap
            new_sig := this._SnapshotSig(new_snap)
            if (new_sig != "")
                this._last_sel_sig := new_sig
        }
        max_a := Integer(this._ToNum(sliced.max_a, 0))
        max_b := Integer(this._ToNum(sliced.max_b, 0))
        status := Format("Loop 已选 {1} 条（A:{2}/{3} B:{4}/{5}）", refs.Length, sliced.count_a, sliced.max_a, sliced.count_b, sliced.max_b)
        if IsObject(this._hud) {
            try this._hud.SetLoopState({
                active: true,
                count_a: this._loop_count_a,
                max_a: max_a,
                count_b: this._loop_count_b,
                max_b: max_b,
                is_closed: this._ToBool(this._Val(sliced, "is_closed", false), false),
                stop_a: this._Val(sliced, "stop_a", ""),
                stop_b: this._Val(sliced, "stop_b", "")
            })
            try this._hud.SetStatus(status)
        }
        this._status_text := status
        this._Diag("LOOP_STEP", Format("side={1} delta={2} count_a={3} count_b={4} refs={5}", sd, d, this._loop_count_a, this._loop_count_b, refs.Length))
        } finally {
            this._busy_com := false
        }
    }

    ; ---------------- 服务 / 几何调用适配 ----------------

    static _CallScanCandidateEdges(hwnd) {
        try {
            return CatiaEdgeService.ScanCandidateEdges(hwnd, "body", this._cfg)
        } catch as e {
        }
        try {
            return CatiaEdgeService.ScanCandidateEdges(hwnd, this._cfg, "body")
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
            r2 := CatiaEdgeService.ScanCandidateEdges(hwnd, "body")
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

    static _RefsForIndices(all_edges, matched_indices) {
        refs := []
        if !(all_edges is Array) || !(matched_indices is Array)
            return refs
        n := all_edges.Length
        for m_idx in matched_indices {
            i := Integer(this._ToNum(m_idx, 0))
            if (i < 1 || i > n)
                continue
            ce := all_edges[i]
            ref_obj := (IsObject(ce) && this._HasKey(ce, "ref") && IsObject(this._Val(ce, "ref", "")))
                ? this._Val(ce, "ref", "")
                : ce
            if IsObject(ref_obj)
                refs.Push(ref_obj)
        }
        return refs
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
                res := EdgeGeometry.MatchEdges(mode, selected, candidates, this._cfg, "body")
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
