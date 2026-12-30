#Requires AutoHotkey v2.0

; DesktopExtrasModule (Phase 1A-3)
; 可选桌面杂项模块：全局音量滚轮、Everything 快速呼出、计算器快捷键与滚轮切窗。
; 实现鸭子类型 IModule 契约，不硬依赖 ModuleHost.ahk / Lib/UCLC_UI.ahk，可独立运行与单测。
; 零注册不变量：未 Start()、已 Stop() 或 enabled == false 时，0 热键注册、0 窗口组创建、0 活跃定时器。
class DesktopExtrasModule {
    static MODULE_ID := "builtin.desktop_extras"
    static DEFAULT_DOUBLE_TAP_MS := 400

    ; VolumeController 加速参数（与 Lib/UCLC_System.ahk 保持语义一致）
    static VOL_BASE_INCREMENT := 1
    static VOL_MIN_INTERVAL := 10
    static VOL_MAX_INTERVAL := 20
    static VOL_MIN_MULTIPLIER := 1
    static VOL_MAX_MULTIPLIER := 7
    static VOL_SIGMOID_K := 1.5

    _ctx := ""
    _deps := ""
    _config := ""
    _initialized := false
    _running := false
    _state := "created"

    _registered_hotkeys := ""
    _active_features := ""
    _calc_group_created := false

    _vol_last_tick := 0
    _rctrl_has_last_press := false
    _rctrl_last_press_tick := 0
    _tooltip_timer_active := false
    _tooltip_clear_fn := ""
    _win_wheel_used := false
    _last_error := ""

    ; 预绑定热键回调，确保注册/注销/热重载稳定一致
    _cb_vol_up := ""
    _cb_vol_down := ""
    _cb_vol_mute := ""
    _cb_rctrl_tap := ""
    _cb_calc := ""
    _cb_win_wheel_down := ""
    _cb_win_wheel_up := ""

    static Manifest() {
        return Map(
            "id", DesktopExtrasModule.MODULE_ID,
            "name", "桌面效率增强工具",
            "kind", "resident",
            "default_enabled", false,
            "requires", [],
            "description", "可选桌面杂项模块：全局音量滚轮、Everything 快速呼出、计算器快捷键与滚轮切窗（关闭时零热键注册）"
        )
    }

    Manifest() {
        return DesktopExtrasModule.Manifest()
    }

    __New(deps := "") {
        this._registered_hotkeys := Map()
        this._active_features := []
        this._config := this._default_config()

        this._tooltip_clear_fn := ObjBindMethod(this, "_on_tooltip_timer")
        this._cb_vol_up := ObjBindMethod(this, "_on_volume_up")
        this._cb_vol_down := ObjBindMethod(this, "_on_volume_down")
        this._cb_vol_mute := ObjBindMethod(this, "_on_volume_mute")
        this._cb_rctrl_tap := ObjBindMethod(this, "_on_rcontrol_tap")
        this._cb_calc := ObjBindMethod(this, "_on_calc_hotkey")
        this._cb_win_wheel_down := ObjBindMethod(this, "_on_win_wheel_down")
        this._cb_win_wheel_up := ObjBindMethod(this, "_on_win_wheel_up")

        this._deps := {
            register_hotkey: this._resolve_dep(deps, "register_hotkey", ObjBindMethod(this, "_default_register_hotkey")),
            add_window_group: this._resolve_dep(deps, "add_window_group", ObjBindMethod(this, "_default_add_window_group")),
            parse_hotkey: this._resolve_dep(deps, "parse_hotkey", ObjBindMethod(DesktopExtrasModule, "ParseHotkey")),
            sound_adjust: this._resolve_dep(deps, "sound_adjust", ObjBindMethod(this, "_default_sound_adjust")),
            sound_toggle_mute: this._resolve_dep(deps, "sound_toggle_mute", ObjBindMethod(this, "_default_sound_toggle_mute")),
            show_tooltip: this._resolve_dep(deps, "show_tooltip", ObjBindMethod(this, "_default_show_tooltip")),
            launch_calc: this._resolve_dep(deps, "launch_calc", ObjBindMethod(this, "_default_launch_calc")),
            launch_everything: this._resolve_dep(deps, "launch_everything", ObjBindMethod(this, "_default_launch_everything")),
            handle_win_wheel: this._resolve_dep(deps, "handle_win_wheel", ObjBindMethod(this, "_default_handle_win_wheel")),
            get_tick: this._resolve_dep(deps, "get_tick", ObjBindMethod(this, "_default_get_tick")),
            key_wait: this._resolve_dep(deps, "key_wait", ObjBindMethod(this, "_default_key_wait")),
            log: this._resolve_dep(deps, "log", ""),
            settings_pages: this._resolve_dep(deps, "settings_pages", "")
        }
    }

    ; =========================================================================
    ; IModule Lifecycle
    ; =========================================================================

    Init(ctx := "") {
        this._ctx := ctx
        raw_cfg := this._extract_config_from_ctx(ctx)
        if IsObject(raw_cfg)
            this._config := this._normalize_config(raw_cfg)
        this._initialized := true
        if !this._running
            this._state := "initialized"
        return { ok: true, message: "DesktopExtrasModule 已初始化" }
    }

    Start() {
        this._running := true
        this._last_error := ""

        if !this._config["enabled"] {
            this._unregister_all_hotkeys()
            this._reset_runtime_state()
            this._state := "disabled"
            return { ok: true, message: "DesktopExtrasModule 已禁用（零热键注册）" }
        }

        sync_res := this._sync_registrations()
        this._state := "running"
        return sync_res
    }

    Stop() {
        errors := this._unregister_all_hotkeys()
        this._reset_runtime_state()
        this._running := false
        this._state := "stopped"

        if (errors.Length > 0) {
            this._last_error := errors[1]
            return { ok: false, message: "DesktopExtrasModule 停止时发生部分热键注销失败：" . errors[1] }
        }
        this._last_error := ""
        return { ok: true, message: "DesktopExtrasModule 已停止" }
    }

    OnConfigChanged(new_cfg) {
        this._config := this._normalize_config(new_cfg)
        if !this._running {
            return { ok: true, message: "DesktopExtrasModule 配置已暂存（模块未运行，零热键注册）" }
        }

        this._last_error := ""
        if !this._config["enabled"] {
            this._unregister_all_hotkeys()
            this._reset_runtime_state()
            this._state := "disabled"
            return { ok: true, message: "DesktopExtrasModule 已禁用并注销全部热键" }
        }

        sync_res := this._sync_registrations()
        this._state := "running"
        return sync_res
    }

    GetStatus() {
        features_copy := []
        for _, feat in this._active_features
            features_copy.Push(feat)

        is_effectively_running := (this._running && this._config["enabled"]) ? true : false
        hk_count := this._registered_hotkeys.Count

        if !this._running {
            msg := (this._state == "stopped") ? "已停止" : (this._initialized ? "已初始化（未启动）" : "未初始化")
        } else if !this._config["enabled"] {
            msg := "已禁用（零热键注册）"
        } else if (hk_count == 0) {
            msg := "运行中（未启用任何子功能，0 个热键）"
        } else {
            msg := Format("运行中（{} 个子功能，{} 个热键）", features_copy.Length, hk_count)
        }

        if (this._last_error != "")
            msg .= "；最近错误：" . this._last_error

        return {
            state: this._state,
            running: is_effectively_running,
            registered_hotkeys_count: hk_count,
            active_features: features_copy,
            message: msg
        }
    }

    static _settings_page_specs := []

    static SetSettingsPageSpecs(specs) {
        DesktopExtrasModule._settings_page_specs := IsObject(specs) ? specs : []
    }

    ; 设置页描述（IModule 契约 · Blueprint §3.2）：零 GUI / 零 IsSet 依赖，由 UI 装配层注入页面规格
    GetSettingsPage() {
        if (IsObject(this._deps) && HasProp(this._deps, "settings_pages") && IsObject(this._deps.settings_pages)) {
            if !(this._deps.settings_pages is Array) || this._deps.settings_pages.Length > 0
                return this._deps.settings_pages
        }
        if (DesktopExtrasModule._settings_page_specs.Length > 0)
            return DesktopExtrasModule._settings_page_specs
        return ""
    }

    ; =========================================================================
    ; Pure Hotkey Parser (no dependency on Lib/UCLC_UI.ahk)
    ; =========================================================================

    static ParseHotkey(display_str) {
        if !(display_str is String) {
            try {
                display_str := String(display_str)
            } catch Error as e {
                return ""
            }
        }
        raw := Trim(display_str)
        if (raw == "")
            return ""

        ; Already AHK syntax (e.g. "^!c", "#+c", "^!F12", "^!{F12}")
        if (RegExMatch(raw, "^([\^!\+#~\*\$<>]+)(.+)$", &m)
            && !RegExMatch(raw, "i)\b(ctrl|control|lctrl|rctrl|lcontrol|rcontrol|alt|lalt|ralt|shift|lshift|rshift|win|windows|meta|super|lwin|rwin)\b")) {
            mods := m[1]
            if RegExMatch(m[2], "^[\^!\+#~\*\$<>]+$")
                return ""
            key := DesktopExtrasModule._normalize_key_token(m[2])
            if (key == "")
                return ""
            return mods . key
        }

        parts := StrSplit(raw, "+")
        if (parts.Length == 0)
            return ""
        if (Trim(parts[parts.Length]) == "")
            return ""

        mod_map := Map(
            "ctrl", "^",
            "control", "^",
            "lctrl", "<^",
            "lcontrol", "<^",
            "rctrl", ">^",
            "rcontrol", ">^",
            "alt", "!",
            "lalt", "<!",
            "ralt", ">!",
            "shift", "+",
            "lshift", "<+",
            "rshift", ">+",
            "win", "#",
            "windows", "#",
            "meta", "#",
            "super", "#",
            "lwin", "<#",
            "rwin", ">#"
        )
        non_key_aliases := Map(
            "ctrl", true,
            "win", true,
            "windows", true,
            "meta", true,
            "super", true
        )

        mods := ""
        seen_mods := Map()
        key_token := ""

        for idx, raw_part in parts {
            tok := Trim(raw_part)
            if (tok == "")
                return ""
            low := StrLower(tok)
            is_last := (idx == parts.Length)
            if (!is_last && mod_map.Has(low)) {
                sym := mod_map[low]
                if !seen_mods.Has(sym) {
                    seen_mods[sym] := true
                    mods .= sym
                }
            } else if (is_last) {
                if (parts.Length > 1 && mod_map.Has(low))
                    return ""
                if (parts.Length == 1 && non_key_aliases.Has(low))
                    return ""
                key_token := DesktopExtrasModule._normalize_key_token(tok)
            } else {
                return ""
            }
        }

        if (key_token == "")
            return ""
        return mods . key_token
    }

    static FormatHotkeyForSend(ahk_hk) {
        if !(ahk_hk is String) {
            try {
                ahk_hk := String(ahk_hk)
            } catch Error as e {
                return ""
            }
        }
        raw := Trim(ahk_hk)
        if (raw == "")
            return ""
        if RegExMatch(raw, "^([\^!\+#~\*\$<>]*)(.+)$", &m) {
            mods := RegExReplace(m[1], "[~\*\$]", "")
            key := Trim(m[2])
            if (key == "")
                return ""
            if (StrLen(key) > 1 && !(SubStr(key, 1, 1) == "{" && SubStr(key, -1) == "}"))
                key := "{" . key . "}"
            return mods . key
        }
        return raw
    }

    static _normalize_key_token(tok) {
        key := Trim(String(tok))
        if (key == "")
            return ""
        if (StrLen(key) >= 3 && SubStr(key, 1, 1) == "{" && SubStr(key, -1) == "}")
            key := Trim(SubStr(key, 2, StrLen(key) - 2))
        if (key == "")
            return ""
        if (StrLen(key) == 1 && RegExMatch(key, "^[A-Za-z]$"))
            return StrLower(key)
        return key
    }

    ; =========================================================================
    ; Public Testable Event Entrypoints
    ; =========================================================================

    ; 处理 ~RControl 双击逻辑（单次忽略、<=400ms 双击触发、>400ms 慢双击忽略并重记起点）
    HandleRControlTap(now_ms := "") {
        if (!this._running || !this._config["enabled"] || !this._config["everything_enabled"])
            return false

        now := (now_ms == "") ? this._deps.get_tick.Call() : Number(now_ms)
        window_ms := this._config["everything_double_tap_ms"]

        if (!this._rctrl_has_last_press) {
            this._rctrl_has_last_press := true
            this._rctrl_last_press_tick := now
            this._safe_key_wait("Control")
            return false
        }

        elapsed := now - this._rctrl_last_press_tick
        if (elapsed < 0 || elapsed > window_ms) {
            this._rctrl_has_last_press := true
            this._rctrl_last_press_tick := now
            this._safe_key_wait("Control")
            return false
        }

        ; 双击命中：立即重置状态，避免三连击误触发第二次
        this._rctrl_has_last_press := false
        this._rctrl_last_press_tick := 0
        this._safe_key_wait("Control")

        raw_hk := this._config["everything_hotkey"]
        parsed_hk := (raw_hk != "") ? this._deps.parse_hotkey.Call(raw_hk) : ""
        cfg := Map(
            "hotkey", raw_hk,
            "parsed_hotkey", parsed_hk,
            "path", this._config["everything_path"]
        )
        this._deps.launch_everything.Call(cfg)
        return true
    }

    ; =========================================================================
    ; Registration Diff & Sync Engine
    ; =========================================================================

    _sync_registrations() {
        desired_map := Map()
        desired_order := []
        planned_features := Map()
        need_calc_group := false
        errors := []

        if (this._config["volume_enabled"]) {
            this._add_desired(desired_map, desired_order, "RAlt & WheelUp", this._cb_vol_up, "volume")
            this._add_desired(desired_map, desired_order, "RAlt & WheelDown", this._cb_vol_down, "volume")
            this._add_desired(desired_map, desired_order, "RAlt & MButton", this._cb_vol_mute, "volume")
            planned_features["volume"] := true
        }

        if (this._config["everything_enabled"]) {
            this._add_desired(desired_map, desired_order, "~RControl", this._cb_rctrl_tap, "everything")
            planned_features["everything"] := true
        } else {
            this._rctrl_has_last_press := false
            this._rctrl_last_press_tick := 0
        }

        if (this._config["calc_enabled"]) {
            raw_calc_hk := this._config["calc_hotkey"]
            if (raw_calc_hk != "") {
                parsed_calc_hk := ""
                try {
                    parsed_calc_hk := Trim(String(this._deps.parse_hotkey.Call(raw_calc_hk)))
                } catch Error as e {
                    err_msg := "解析计算器快捷键失败：" . e.Message
                    errors.Push(err_msg)
                    this._log(err_msg)
                }
                if (parsed_calc_hk != "") {
                    need_calc_group := true
                    this._add_desired(desired_map, desired_order, parsed_calc_hk, this._cb_calc, "calc")
                    planned_features["calc"] := true
                }
            }
        }

        if (this._config["win_wheel_enabled"]) {
            this._add_desired(desired_map, desired_order, "#WheelDown", this._cb_win_wheel_down, "win_wheel")
            this._add_desired(desired_map, desired_order, "#WheelUp", this._cb_win_wheel_up, "win_wheel")
            planned_features["win_wheel"] := true
        } else if (this._win_wheel_used) {
            this._reset_win_wheel_monitor()
        }

        ; 1) 卸载已移除或回调已变更的旧热键
        to_remove := []
        for hk, reg_entry in this._registered_hotkeys {
            if (!desired_map.Has(hk) || desired_map[hk].fn != reg_entry.fn)
                to_remove.Push(hk)
        }
        for _, hk in to_remove {
            reg_entry := this._registered_hotkeys[hk]
            try {
                this._deps.register_hotkey.Call(hk, reg_entry.fn, "Off")
            } catch Error as e {
                err_msg := Format("注销热键 {} 失败：{}", hk, e.Message)
                errors.Push(err_msg)
                this._log(err_msg)
            }
            this._registered_hotkeys.Delete(hk)
        }

        ; 2) 仅当计算器子功能启用且热键有效时，惰性创建 group_calc 窗口组
        if (need_calc_group && !this._calc_group_created) {
            try {
                this._deps.add_window_group.Call("group_calc", "计算器")
                this._deps.add_window_group.Call("group_calc", "Calculator")
                this._calc_group_created := true
            } catch Error as e {
                err_msg := "创建计算器窗口组 group_calc 失败：" . e.Message
                errors.Push(err_msg)
                this._log(err_msg)
            }
        }

        ; 3) 注册新增热键
        for _, hk in desired_order {
            if this._registered_hotkeys.Has(hk)
                continue
            target := desired_map[hk]
            try {
                this._deps.register_hotkey.Call(hk, target.fn, "On")
                this._registered_hotkeys[hk] := { fn: target.fn, feature: target.feature }
            } catch Error as e {
                err_msg := Format("注册热键 {} 失败：{}", hk, e.Message)
                errors.Push(err_msg)
                this._log(err_msg)
            }
        }

        ; 4) 按实际成功注册的热键重建 active_features（保持固定顺序）
        active_set := Map()
        for _, reg_entry in this._registered_hotkeys
            active_set[reg_entry.feature] := true
        this._active_features := []
        for _, feat_name in ["volume", "everything", "calc", "win_wheel"] {
            if (planned_features.Has(feat_name) && active_set.Has(feat_name))
                this._active_features.Push(feat_name)
        }

        if (errors.Length > 0) {
            this._last_error := errors[1]
            return { ok: false, message: errors[1] }
        }
        return {
            ok: true,
            message: Format("DesktopExtrasModule 已同步 {} 个热键", this._registered_hotkeys.Count)
        }
    }

    _add_desired(desired_map, desired_order, hk, fn, feature) {
        if !desired_map.Has(hk)
            desired_order.Push(hk)
        desired_map[hk] := { fn: fn, feature: feature }
    }

    _unregister_all_hotkeys() {
        errors := []
        keys := []
        for hk, _ in this._registered_hotkeys
            keys.Push(hk)

        for _, hk in keys {
            reg_entry := this._registered_hotkeys[hk]
            try {
                this._deps.register_hotkey.Call(hk, reg_entry.fn, "Off")
            } catch Error as e {
                err_msg := Format("注销热键 {} 失败：{}", hk, e.Message)
                errors.Push(err_msg)
                this._log(err_msg)
            }
            this._registered_hotkeys.Delete(hk)
        }
        this._active_features := []
        return errors
    }

    _reset_runtime_state() {
        this._rctrl_has_last_press := false
        this._rctrl_last_press_tick := 0
        this._vol_last_tick := 0
        this._cancel_tooltip_timer()
        if (this._win_wheel_used)
            this._reset_win_wheel_monitor()
    }

    ; =========================================================================
    ; Hotkey Handlers
    ; =========================================================================

    _on_volume_up(*) {
        if (!this._running || !this._config["enabled"] || !this._config["volume_enabled"])
            return
        delta := this._compute_volume_increment()
        this._deps.sound_adjust.Call(delta)
    }

    _on_volume_down(*) {
        if (!this._running || !this._config["enabled"] || !this._config["volume_enabled"])
            return
        delta := this._compute_volume_increment()
        this._deps.sound_adjust.Call(-delta)
    }

    _on_volume_mute(*) {
        if (!this._running || !this._config["enabled"] || !this._config["volume_enabled"])
            return
        this._deps.sound_toggle_mute.Call()
    }

    _on_rcontrol_tap(*) {
        this.HandleRControlTap()
    }

    _on_calc_hotkey(*) {
        if (!this._running || !this._config["enabled"] || !this._config["calc_enabled"])
            return
        this._deps.launch_calc.Call()
    }

    _on_win_wheel_down(*) {
        if (!this._running || !this._config["enabled"] || !this._config["win_wheel_enabled"])
            return
        this._win_wheel_used := true
        this._deps.handle_win_wheel.Call(1, A_EventInfo)
    }

    _on_win_wheel_up(*) {
        if (!this._running || !this._config["enabled"] || !this._config["win_wheel_enabled"])
            return
        this._win_wheel_used := true
        this._deps.handle_win_wheel.Call(-1, A_EventInfo)
    }

    _compute_volume_increment() {
        now := this._deps.get_tick.Call()
        interval := now - this._vol_last_tick
        this._vol_last_tick := now

        if (interval > 0) {
            if (interval < DesktopExtrasModule.VOL_MIN_INTERVAL) {
                multiplier := DesktopExtrasModule.VOL_MAX_MULTIPLIER
            } else if (interval > DesktopExtrasModule.VOL_MAX_INTERVAL) {
                multiplier := DesktopExtrasModule.VOL_MIN_MULTIPLIER
            } else {
                scaled := (interval - DesktopExtrasModule.VOL_MIN_INTERVAL)
                    / (DesktopExtrasModule.VOL_MAX_INTERVAL - DesktopExtrasModule.VOL_MIN_INTERVAL)
                sigmoid_in := (scaled - 0.5) * DesktopExtrasModule.VOL_SIGMOID_K
                sigmoid_out := 1 / (1 + Exp(-sigmoid_in))
                multiplier := DesktopExtrasModule.VOL_MIN_MULTIPLIER
                    + (DesktopExtrasModule.VOL_MAX_MULTIPLIER - DesktopExtrasModule.VOL_MIN_MULTIPLIER) * sigmoid_out
            }
        } else {
            multiplier := DesktopExtrasModule.VOL_MIN_MULTIPLIER
        }

        return Round(DesktopExtrasModule.VOL_BASE_INCREMENT * multiplier, 2)
    }

    ; =========================================================================
    ; Default Win32 / AHK v2 Adapters
    ; =========================================================================

    _default_register_hotkey(hk, fn, state) {
        HotIf()
        if (state == "Off") {
            if IsObject(fn)
                Hotkey(hk, fn, "Off")
            else
                Hotkey(hk, "Off")
        } else {
            Hotkey(hk, fn, state)
        }
    }

    _default_add_window_group(group_name, spec) {
        GroupAdd(group_name, spec)
    }

    _default_sound_adjust(delta) {
        sign := (delta >= 0) ? "+" : "-"
        mag := Abs(delta)
        SoundSetVolume(sign . mag)
        current_vol := Integer(SoundGetVolume())
        mute_status := SoundGetMute() ? "(静音)" : ""
        this._deps.show_tooltip.Call(Format("当前音量：{} {}", current_vol, mute_status), 1000)
    }

    _default_sound_toggle_mute() {
        SoundSetMute(-1)
        mute_status := SoundGetMute() ? "静音" : ("解除静音：" . Integer(SoundGetVolume()))
        this._deps.show_tooltip.Call(mute_status, 1000)
    }

    _default_show_tooltip(msg, ms := 1000) {
        this._cancel_tooltip_timer()
        ToolTip(msg)
        if (msg != "" && ms > 0) {
            this._tooltip_timer_active := true
            SetTimer(this._tooltip_clear_fn, -ms)
        }
    }

    _on_tooltip_timer(*) {
        this._tooltip_timer_active := false
        ToolTip()
    }

    _cancel_tooltip_timer() {
        if (this._tooltip_timer_active) {
            try {
                SetTimer(this._tooltip_clear_fn, 0)
            } catch Error as e {
                this._log("取消 Tooltip 定时器失败：" . e.Message)
            }
            this._tooltip_timer_active := false
            try {
                ToolTip()
            } catch Error as e {
                this._log("关闭 Tooltip 失败：" . e.Message)
            }
        }
    }

    _default_launch_calc() {
        try {
            WinActivate("ahk_group group_calc")
        } catch Error as e {
            Run("Calc")
            if WinWait("ahk_group group_calc", , 5)
                WinActivate("ahk_group group_calc")
        }
    }

    _default_launch_everything(cfg) {
        Sleep(30)
        raw_hk := this._get_key(cfg, "hotkey", "")
        ev_path := this._get_key(cfg, "path", "")
        if (raw_hk == "") {
            this._deps.show_tooltip.Call("未配置 Everything 热键，请在设置中配置", 2500)
            return false
        }

        if ProcessExist("Everything.exe") {
            parsed := this._get_key(cfg, "parsed_hotkey", "")
            if (parsed == "")
                parsed := this._deps.parse_hotkey.Call(raw_hk)
            hk_send := DesktopExtrasModule.FormatHotkeyForSend(parsed)
            if (hk_send != "") {
                SendEvent(hk_send)
                return true
            }
            return false
        }

        if (ev_path != "" && FileExist(ev_path)) {
            Run(ev_path)
            return true
        }

        this._deps.show_tooltip.Call("未找到 Everything.exe，请在设置中配置路径", 2500)
        return false
    }

    _default_handle_win_wheel(dir, event_info := 120) {
        monitor := this._resolve_win_wheel_monitor()
        if (IsObject(monitor) && HasMethod(monitor, "Handle")) {
            monitor.Handle(dir, event_info)
            return
        }
        ; 独立运行且未加载 WinWheelMonitor 时的安全降级
        if (GetKeyState("LWin", "P") || GetKeyState("RWin", "P")) {
            arrow := (dir >= 0) ? "Right" : "Left"
            SendInput("{Blind}^{" . arrow . "}")
        }
    }

    _default_get_tick() {
        return A_TickCount
    }

    _default_key_wait(key) {
        return KeyWait(key)
    }

    _safe_key_wait(key) {
        try {
            this._deps.key_wait.Call(key)
        } catch Error as e {
            this._log(Format("KeyWait({}) 异常：{}", key, e.Message))
        }
    }

    _resolve_win_wheel_monitor() {
        if (IsObject(this._ctx) && this._has_key(this._ctx, "win_wheel_monitor")) {
            m := this._get_key(this._ctx, "win_wheel_monitor", "")
            if IsObject(m)
                return m
        }
        return DesktopExtrasModule._try_resolve_global("WinWheelMonitor")
    }

    _reset_win_wheel_monitor() {
        this._win_wheel_used := false
        monitor := this._resolve_win_wheel_monitor()
        if (IsObject(monitor) && HasMethod(monitor, "ResetState")) {
            try {
                monitor.ResetState()
            } catch Error as e {
                this._log("重置 WinWheelMonitor 状态失败：" . e.Message)
            }
        }
    }

    static _try_resolve_global(name) {
        try {
            val := %name%
            return IsObject(val) ? val : ""
        } catch Error as e {
            return ""
        }
    }

    ; =========================================================================
    ; Config Extraction & Normalization Helpers
    ; =========================================================================

    _default_config() {
        return Map(
            "enabled", true,
            "volume_enabled", false,
            "everything_enabled", false,
            "everything_hotkey", "",
            "everything_path", "",
            "everything_double_tap_ms", DesktopExtrasModule.DEFAULT_DOUBLE_TAP_MS,
            "calc_enabled", false,
            "calc_hotkey", "",
            "win_wheel_enabled", false
        )
    }

    _normalize_config(raw_cfg) {
        cfg := this._default_config()
        if !IsObject(raw_cfg)
            return cfg

        if this._has_key(raw_cfg, "enabled")
            cfg["enabled"] := this._to_bool(this._get_key(raw_cfg, "enabled", true), true)

        ; Volume
        if this._has_key(raw_cfg, "volume_enabled") {
            cfg["volume_enabled"] := this._to_bool(this._get_key(raw_cfg, "volume_enabled", false), false)
        } else if this._has_key(raw_cfg, "Volume") {
            vol_sec := this._get_key(raw_cfg, "Volume", "")
            if (IsObject(vol_sec) && this._has_key(vol_sec, "Enabled"))
                cfg["volume_enabled"] := this._to_bool(this._get_key(vol_sec, "Enabled", false), false)
        }

        ; Everything
        if this._has_key(raw_cfg, "everything_enabled") {
            cfg["everything_enabled"] := this._to_bool(this._get_key(raw_cfg, "everything_enabled", false), false)
        } else if this._has_key(raw_cfg, "Everything") {
            ev_sec := this._get_key(raw_cfg, "Everything", "")
            if (IsObject(ev_sec) && this._has_key(ev_sec, "Enabled"))
                cfg["everything_enabled"] := this._to_bool(this._get_key(ev_sec, "Enabled", false), false)
        }

        if this._has_key(raw_cfg, "everything_hotkey") {
            cfg["everything_hotkey"] := Trim(String(this._get_key(raw_cfg, "everything_hotkey", "")))
        } else if this._has_key(raw_cfg, "Everything") {
            ev_sec := this._get_key(raw_cfg, "Everything", "")
            if (IsObject(ev_sec) && this._has_key(ev_sec, "Hotkey"))
                cfg["everything_hotkey"] := Trim(String(this._get_key(ev_sec, "Hotkey", "")))
        }

        if this._has_key(raw_cfg, "everything_path") {
            cfg["everything_path"] := Trim(String(this._get_key(raw_cfg, "everything_path", "")))
        } else if this._has_key(raw_cfg, "Everything") {
            ev_sec := this._get_key(raw_cfg, "Everything", "")
            if (IsObject(ev_sec) && this._has_key(ev_sec, "Path"))
                cfg["everything_path"] := Trim(String(this._get_key(ev_sec, "Path", "")))
        }

        if this._has_key(raw_cfg, "everything_double_tap_ms") {
            try {
                dt := Integer(this._get_key(raw_cfg, "everything_double_tap_ms", DesktopExtrasModule.DEFAULT_DOUBLE_TAP_MS))
                if (dt > 0)
                    cfg["everything_double_tap_ms"] := dt
            } catch Error as e {
                this._log("无效的 everything_double_tap_ms：" . e.Message)
            }
        }

        ; Calculator
        if this._has_key(raw_cfg, "calc_enabled") {
            cfg["calc_enabled"] := this._to_bool(this._get_key(raw_cfg, "calc_enabled", false), false)
        } else if this._has_key(raw_cfg, "Calculator") {
            calc_sec := this._get_key(raw_cfg, "Calculator", "")
            if (IsObject(calc_sec) && this._has_key(calc_sec, "Enabled"))
                cfg["calc_enabled"] := this._to_bool(this._get_key(calc_sec, "Enabled", false), false)
        }

        if this._has_key(raw_cfg, "calc_hotkey") {
            cfg["calc_hotkey"] := Trim(String(this._get_key(raw_cfg, "calc_hotkey", "")))
        } else if this._has_key(raw_cfg, "Calculator") {
            calc_sec := this._get_key(raw_cfg, "Calculator", "")
            if (IsObject(calc_sec) && this._has_key(calc_sec, "Hotkey"))
                cfg["calc_hotkey"] := Trim(String(this._get_key(calc_sec, "Hotkey", "")))
        }

        ; Win + Wheel
        if this._has_key(raw_cfg, "win_wheel_enabled") {
            cfg["win_wheel_enabled"] := this._to_bool(this._get_key(raw_cfg, "win_wheel_enabled", false), false)
        } else if this._has_key(raw_cfg, "WinWheel") {
            ww_sec := this._get_key(raw_cfg, "WinWheel", "")
            if (IsObject(ww_sec) && this._has_key(ww_sec, "Enabled"))
                cfg["win_wheel_enabled"] := this._to_bool(this._get_key(ww_sec, "Enabled", false), false)
        }

        return cfg
    }

    _extract_config_from_ctx(ctx) {
        if !IsObject(ctx)
            return ""

        if this._has_key(ctx, "config") {
            cfg := this._get_key(ctx, "config", "")
            if IsObject(cfg) {
                if this._has_key(cfg, DesktopExtrasModule.MODULE_ID)
                    return this._get_key(cfg, DesktopExtrasModule.MODULE_ID, "")
                return cfg
            }
        }

        if this._has_key(ctx, "get_config") {
            getter := this._get_key(ctx, "get_config", "")
            if (IsObject(getter) && HasMethod(getter, "Call")) {
                try {
                    cfg := getter.Call(DesktopExtrasModule.MODULE_ID)
                    if IsObject(cfg)
                        return cfg
                } catch Error as e {
                    try {
                        cfg := getter.Call()
                        if IsObject(cfg)
                            return cfg
                    } catch Error as e2 {
                        this._log("通过 ctx.get_config 获取配置失败：" . e2.Message)
                    }
                }
            }
        }

        for _, k in ["enabled", "volume_enabled", "everything_enabled", "everything_hotkey", "everything_path", "calc_enabled", "calc_hotkey", "win_wheel_enabled", "Volume", "Everything", "Calculator", "WinWheel"] {
            if this._has_key(ctx, k)
                return ctx
        }
        return ""
    }

    _resolve_dep(deps, name, default_fn) {
        if (IsObject(deps) && this._has_key(deps, name)) {
            candidate := this._get_key(deps, name, "")
            if (IsObject(candidate) && HasMethod(candidate, "Call"))
                return candidate
        }
        return default_fn
    }

    _has_key(container, key) {
        if !IsObject(container)
            return false
        if (container is Map)
            return container.Has(key)
        return HasProp(container, key)
    }

    _get_key(container, key, default_val := "") {
        if !IsObject(container)
            return default_val
        if (container is Map)
            return container.Has(key) ? container[key] : default_val
        return HasProp(container, key) ? container.%key% : default_val
    }

    _to_bool(val, default_val := false) {
        if (val is Integer)
            return val != 0
        if (val is String) {
            low := StrLower(Trim(val))
            if (low == "true" || low == "1" || low == "yes" || low == "on")
                return true
            if (low == "false" || low == "0" || low == "no" || low == "off" || low == "")
                return false
            return default_val
        }
        return val ? true : false
    }

    _log(msg) {
        if (IsObject(this._deps) && IsObject(this._deps.log) && HasMethod(this._deps.log, "Call")) {
            try {
                this._deps.log.Call(msg)
            } catch Error as e {
                ; ignore logger error
            }
            return
        }
        if (IsObject(this._ctx) && this._has_key(this._ctx, "log")) {
            logger := this._get_key(this._ctx, "log", "")
            if (IsObject(logger) && HasMethod(logger, "Call")) {
                try {
                    logger.Call(msg)
                } catch Error as e {
                    ; ignore ctx logger error
                }
            }
        }
    }
}
