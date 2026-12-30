#Requires AutoHotkey v2.0

#Include "..\kernel\EventBus.ahk"
#Include "..\kernel\ModuleHost.ahk"
#Include "..\modules\desktop_extras\DesktopExtrasModule.ahk"

; UCLC ShellBootstrap (Phase 1B-2)
; 统一装配 EventBus / ModuleHost / DesktopExtrasModule，并将既有 resident Action
; 目标对象适配为标准 IModule 契约；零 GUI、零弹窗，关闭时保证零热键注册。

class ActionModuleAdapter extends IModule {
    _spec := ""
    _target := ""
    _manifest := ""
    _ctx := ""
    _sub_token := 0
    _running := false
    _last_error := ""

    __New(spec, target_obj) {
        if !IsObject(spec)
            throw ValueError("ActionModuleAdapter spec must be a Map or Object", -1)
        if !IsObject(target_obj)
            throw ValueError("ActionModuleAdapter target_obj must be an Object", -1)
        this._spec := spec
        this._target := target_obj
        this._manifest := ActionModuleAdapter._NormalizeManifest(spec)
        this._sub_token := 0
        this._running := false
        this._last_error := ""
    }

    Manifest() {
        requires_copy := []
        for dep in this._manifest.requires
            requires_copy.Push(dep)
        return Map(
            "id", this._manifest.id,
            "name", this._manifest.name,
            "kind", this._manifest.kind,
            "default_enabled", this._manifest.default_enabled,
            "requires", requires_copy,
            "description", this._manifest.description
        )
    }

    Init(ctx := "") {
        this._ctx := ctx
        this._SubscribeForeground()
        return { ok: true, message: "ActionModuleAdapter 已初始化：" . this._manifest.id }
    }

    Start() {
        if !IsObject(this._target)
            return { ok: false, message: "resident Action 目标无效：" . this._manifest.id }

        res := ""
        if HasMethod(this._target, "Start")
            res := this._target.Start()
        else if HasMethod(this._target, "Enable")
            res := this._target.Enable()
        else
            return { ok: false, message: "resident Action 缺少启动入口：" . this._manifest.id }

        outcome := ActionModuleAdapter._NormalizeResult(res, "已启动 resident Action：" . this._manifest.id)
        if (outcome.ok) {
            this._running := true
            this._last_error := ""
            this._SubscribeForeground()
        } else {
            this._last_error := outcome.message
        }
        return outcome
    }

    Stop() {
        this._UnsubscribeForeground()
        this._running := false

        if !IsObject(this._target)
            return { ok: true, message: "resident Action 目标无效，已跳过停止：" . this._manifest.id }

        res := ""
        if HasMethod(this._target, "Stop")
            res := this._target.Stop()
        else if HasMethod(this._target, "Disable")
            res := this._target.Disable()
        else
            return { ok: true, message: "resident Action 无可停止入口：" . this._manifest.id }

        outcome := ActionModuleAdapter._NormalizeResult(res, "已停止 resident Action：" . this._manifest.id)
        if (outcome.ok)
            this._last_error := ""
        else
            this._last_error := outcome.message
        return outcome
    }

    OnConfigChanged(new_cfg := "") {
        if !IsObject(this._target)
            return { ok: false, message: "resident Action 目标无效：" . this._manifest.id }

        res := ""
        if HasMethod(this._target, "ReloadConfig")
            res := this._target.ReloadConfig()
        else if HasMethod(this._target, "Reload")
            res := this._target.Reload()
        else if HasMethod(this._target, "ApplyConfig")
            res := this._target.ApplyConfig()
        else
            return { ok: true, message: "resident Action 无配置重载入口：" . this._manifest.id }

        outcome := ActionModuleAdapter._NormalizeResult(res, "已重载 resident Action 配置：" . this._manifest.id)
        if (outcome.ok)
            this._last_error := ""
        else
            this._last_error := outcome.message
        return outcome
    }

    GetStatus() {
        running := this._running ? true : false
        state := running ? "running" : "stopped"
        text := running ? "运行中" : "已停止"

        if IsObject(this._target) && HasMethod(this._target, "GetStatus") {
            try {
                res := this._target.GetStatus()
                if IsObject(res) {
                    has_running := false
                    raw_running := ActionModuleAdapter._ReadField(res, "running", &has_running)
                    if has_running
                        running := raw_running ? true : false

                    has_state := false
                    raw_state := ActionModuleAdapter._ReadField(res, "state", &has_state)
                    if (has_state && !IsObject(raw_state) && String(raw_state) != "")
                        state := String(raw_state)
                    else
                        state := running ? "running" : "stopped"

                    has_text := false
                    raw_text := ActionModuleAdapter._ReadField(res, "text", &has_text)
                    if (has_text && !IsObject(raw_text) && String(raw_text) != "") {
                        text := String(raw_text)
                    } else {
                        has_msg := false
                        raw_msg := ActionModuleAdapter._ReadField(res, "message", &has_msg)
                        if (has_msg && !IsObject(raw_msg) && String(raw_msg) != "")
                            text := String(raw_msg)
                        else
                            text := running ? "运行中" : "已停止"
                    }
                } else {
                    state := running ? "running" : "stopped"
                    text := running ? "运行中" : "已停止"
                }
            } catch Error as e {
                state := "error"
                text := "GetStatus() 失败：" . e.Message
            } catch Any as raw_err {
                state := "error"
                text := "GetStatus() 失败：" . (IsObject(raw_err) ? Type(raw_err) : String(raw_err))
            }
        } else if IsObject(this._target) && HasMethod(this._target, "IsRunning") {
            try {
                running := this._target.IsRunning() ? true : false
                state := running ? "running" : "stopped"
                text := running ? "运行中" : "已停止"
            } catch Error as e {
                state := "error"
                text := "IsRunning() 失败：" . e.Message
            } catch Any as raw_err {
                state := "error"
                text := "IsRunning() 失败：" . (IsObject(raw_err) ? Type(raw_err) : String(raw_err))
            }
        }

        if (this._last_error != "")
            text .= "；最近错误：" . this._last_error

        return { state: state, running: running, message: text }
    }

    OpenConfig(owner_hwnd := 0) {
        if !IsObject(this._target)
            return { ok: false, message: "resident Action 目标无效：" . this._manifest.id }
        if !HasMethod(this._target, "OpenConfig")
            return { ok: false, message: "resident Action 缺少配置入口：" . this._manifest.id }
        res := this._target.OpenConfig(owner_hwnd)
        return ActionModuleAdapter._NormalizeResult(res, "已打开配置：" . this._manifest.id)
    }

    GetSettingsPage() {
        if IsObject(this._target) && HasMethod(this._target, "GetSettingsPage")
            return this._target.GetSettingsPage()
        return ""
    }

    _SubscribeForeground() {
        if (this._sub_token != 0)
            return
        bus := ""
        if IsObject(this._ctx) {
            try {
                bus := this._ctx.bus
            } catch Error as e {
                bus := ""
            } catch Any as raw_err {
                bus := ""
            }
        }
        if (!IsObject(bus) || !HasMethod(bus, "Subscribe"))
            return
        this._sub_token := bus.Subscribe("catia.foreground_changed", ObjBindMethod(this, "_OnForegroundEvent"))
    }

    _UnsubscribeForeground() {
        if (this._sub_token == 0)
            return
        token := this._sub_token
        this._sub_token := 0

        bus := ""
        if IsObject(this._ctx) {
            try {
                bus := this._ctx.bus
            } catch Error as e {
                bus := ""
            } catch Any as raw_err {
                bus := ""
            }
        }
        if (IsObject(bus) && HasMethod(bus, "Unsubscribe")) {
            try {
                bus.Unsubscribe(token)
            } catch Error as e {
                this._last_error := e.Message
            } catch Any as raw_err {
                this._last_error := IsObject(raw_err) ? Type(raw_err) : String(raw_err)
            }
        }
    }

    _OnForegroundEvent(payload := "") {
        if !this._running
            return
        if !IsObject(this._target) || !HasMethod(this._target, "OnForegroundChanged")
            return

        hwnd := 0
        if IsObject(payload) {
            has_hwnd := false
            raw_hwnd := ActionModuleAdapter._ReadField(payload, "hwnd", &has_hwnd)
            if (has_hwnd && !IsObject(raw_hwnd))
                hwnd := raw_hwnd
        }

        try {
            this._target.OnForegroundChanged(hwnd)
        } catch Error as e {
            this._last_error := e.Message
        } catch Any as raw_err {
            this._last_error := IsObject(raw_err) ? Type(raw_err) : String(raw_err)
        }
    }

    static _NormalizeManifest(spec) {
        has_id := false
        raw_id := ActionModuleAdapter._ReadField(spec, "id", &has_id)
        id := (has_id && !IsObject(raw_id)) ? Trim(String(raw_id)) : ""
        if (id == "") {
            has_entry := false
            raw_entry := ActionModuleAdapter._ReadField(spec, "entry", &has_entry)
            if (has_entry && !IsObject(raw_entry))
                id := Trim(String(raw_entry))
        }
        if (id == "")
            throw ValueError("ActionModuleAdapter spec missing non-empty 'id'", -1)

        has_name := false
        raw_name := ActionModuleAdapter._ReadField(spec, "name", &has_name)
        name := (has_name && !IsObject(raw_name)) ? Trim(String(raw_name)) : ""
        if (name == "")
            name := id

        kind := "resident"
        has_kind := false
        raw_kind := ActionModuleAdapter._ReadField(spec, "kind", &has_kind)
        if (has_kind && !IsObject(raw_kind)) {
            k := Trim(String(raw_kind))
            if (k == "resident" || k == "trigger" || k == "hybrid")
                kind := k
        }

        default_enabled := false
        has_default := false
        raw_default := ActionModuleAdapter._ReadField(spec, "default_enabled", &has_default)
        if (has_default && !IsObject(raw_default))
            default_enabled := raw_default ? true : false

        requires := []
        has_req := false
        raw_req := ActionModuleAdapter._ReadField(spec, "requires", &has_req)
        if (has_req && (raw_req is Array)) {
            for dep in raw_req {
                if !IsObject(dep) {
                    dep_id := Trim(String(dep))
                    if (dep_id != "")
                        requires.Push(dep_id)
                }
            }
        }

        description := ""
        has_desc := false
        raw_desc := ActionModuleAdapter._ReadField(spec, "description", &has_desc)
        if (has_desc && !IsObject(raw_desc)) {
            description := String(raw_desc)
        } else {
            has_legacy_desc := false
            raw_legacy_desc := ActionModuleAdapter._ReadField(spec, "desc", &has_legacy_desc)
            if (has_legacy_desc && !IsObject(raw_legacy_desc))
                description := String(raw_legacy_desc)
        }

        return {
            id: id,
            name: name,
            kind: kind,
            default_enabled: default_enabled,
            requires: requires,
            description: description
        }
    }

    static _NormalizeResult(res, default_msg) {
        if (res == "")
            return { ok: true, message: default_msg }
        if IsObject(res) {
            has_ok := false
            ok_val := ActionModuleAdapter._ReadField(res, "ok", &has_ok)
            has_msg := false
            msg_val := ActionModuleAdapter._ReadField(res, "message", &has_msg)
            ok := has_ok ? (ok_val ? true : false) : true
            msg := (has_msg && !IsObject(msg_val)) ? String(msg_val) : ""
            if (msg == "")
                msg := default_msg
            return { ok: ok, message: msg }
        }
        ok := res ? true : false
        return { ok: ok, message: default_msg }
    }

    static _ReadField(container, key, &found) {
        found := false
        if !IsObject(container)
            return ""
        if (container is Map) {
            if container.Has(key) {
                found := true
                return container[key]
            }
            return ""
        }
        if HasProp(container, key) {
            found := true
            return container.%key%
        }
        return ""
    }
}

class UclcShellBootstrap {
    static DESKTOP_EXTRAS_ID := "builtin.desktop_extras"

    bus := ""
    host := ""
    desktop_extras := ""
    _initialized := false
    _desktop_cfg := ""

    __New(opts := "") {
        this._initialized := false
        this._desktop_cfg := ""

        bus := UclcShellBootstrap._OptField(opts, "bus", "")
        if (bus == "")
            bus := UclcEventBus()
        this.bus := bus

        services := UclcShellBootstrap._OptField(opts, "services", "")
        if (services == "")
            services := Map()

        this.host := UclcModuleHost(this.bus, services)

        desktop_deps := UclcShellBootstrap._OptField(opts, "desktop_deps", "")
        this.desktop_extras := DesktopExtrasModule(desktop_deps)
        this.host.Register(this.desktop_extras)
    }

    RegisterResidentAction(spec, target_obj) {
        adapter := ActionModuleAdapter(spec, target_obj)
        this.host.Register(adapter)
        return adapter
    }

    Start(settings_obj := "", states_map := "") {
        desktop_cfg := UclcShellBootstrap.BuildDesktopExtrasConfig(settings_obj)
        this._desktop_cfg := desktop_cfg

        init_res := this.host.InitAll(Map(UclcShellBootstrap.DESKTOP_EXTRAS_ID, desktop_cfg))
        errors := []
        for _, init_err in init_res.errors {
            errors.Push({
                id: UclcShellBootstrap._ReadSetting(init_err, "id", ""),
                action: "init",
                message: UclcShellBootstrap._ReadSetting(init_err, "message", "")
            })
        }
        this._initialized := init_res.ok ? true : false

        effective := Map()
        if (states_map is Map) {
            for k, v in states_map
                effective[k] := v
        } else if (IsObject(states_map) && HasMethod(states_map, "OwnProps")) {
            for k, v in states_map.OwnProps()
                effective[k] := v
        }
        if !effective.Has(UclcShellBootstrap.DESKTOP_EXTRAS_ID)
            effective[UclcShellBootstrap.DESKTOP_EXTRAS_ID] := desktop_cfg["enabled"] ? true : false

        sync_res := this.host.SyncEnabled(effective)
        for _, sync_err in sync_res.errors
            errors.Push(sync_err)

        return {
            ok: (errors.Length == 0),
            started: sync_res.started,
            stopped: sync_res.stopped,
            errors: errors
        }
    }

    SyncDesktopExtras(settings_obj) {
        desktop_cfg := UclcShellBootstrap.BuildDesktopExtrasConfig(settings_obj)
        this._desktop_cfg := desktop_cfg
        cfg_map := Map(UclcShellBootstrap.DESKTOP_EXTRAS_ID, desktop_cfg)

        started := []
        stopped := []
        notified := []
        errors := []

        if !desktop_cfg["enabled"] {
            notify_res := this.host.NotifyConfigChanged(cfg_map)
            for _, nid in notify_res.notified
                notified.Push(nid)
            for _, nerr in notify_res.errors
                errors.Push(nerr)

            stop_res := this.host.StopModule(UclcShellBootstrap.DESKTOP_EXTRAS_ID)
            if (stop_res.ok) {
                if (stop_res.state == "stopped")
                    stopped.Push(UclcShellBootstrap.DESKTOP_EXTRAS_ID)
            } else {
                errors.Push({
                    id: UclcShellBootstrap.DESKTOP_EXTRAS_ID,
                    action: "stop",
                    message: stop_res.message
                })
            }
            return { ok: (errors.Length == 0), started: started, stopped: stopped, notified: notified, errors: errors }
        }

        if (this.host.GetState(UclcShellBootstrap.DESKTOP_EXTRAS_ID) != "running") {
            start_res := this.host.StartModule(UclcShellBootstrap.DESKTOP_EXTRAS_ID)
            if (start_res.ok) {
                started.Push(UclcShellBootstrap.DESKTOP_EXTRAS_ID)
            } else {
                errors.Push({
                    id: UclcShellBootstrap.DESKTOP_EXTRAS_ID,
                    action: "start",
                    message: start_res.message
                })
            }
        }

        notify_res := this.host.NotifyConfigChanged(cfg_map)
        for _, nid in notify_res.notified
            notified.Push(nid)
        for _, nerr in notify_res.errors
            errors.Push(nerr)

        return { ok: (errors.Length == 0), started: started, stopped: stopped, notified: notified, errors: errors }
    }

    NotifyForegroundChanged(hwnd) {
        return this.bus.Publish("catia.foreground_changed", { hwnd: hwnd })
    }

    Shutdown() {
        return this.host.ShutdownAll()
    }

    static BuildDesktopExtrasConfig(settings_obj := "") {
        volume_enabled := UclcShellBootstrap._ReadBoolSetting(settings_obj, "Volume_Enabled", false)
        everything_enabled := UclcShellBootstrap._ReadBoolSetting(settings_obj, "Everything_Enabled", false)
        everything_hotkey := Trim(UclcShellBootstrap._ReadStringSetting(settings_obj, "Everything_Hotkey", ""))
        everything_path := Trim(UclcShellBootstrap._ReadStringSetting(settings_obj, "Everything_Path", ""))
        calc_enabled := UclcShellBootstrap._ReadBoolSetting(settings_obj, "Calc_Enabled", false)
        calc_hotkey := Trim(UclcShellBootstrap._ReadStringSetting(settings_obj, "Calc_Hotkey", ""))

        win_wheel_enabled := true
        if UclcShellBootstrap._HasSetting(settings_obj, "WinWheel_Enabled")
            win_wheel_enabled := UclcShellBootstrap._ReadBoolSetting(settings_obj, "WinWheel_Enabled", true)

        enabled := (volume_enabled || everything_enabled || calc_enabled || win_wheel_enabled) ? true : false

        return Map(
            "enabled", enabled,
            "volume_enabled", volume_enabled,
            "everything_enabled", everything_enabled,
            "everything_hotkey", everything_hotkey,
            "everything_path", everything_path,
            "everything_double_tap_ms", DesktopExtrasModule.DEFAULT_DOUBLE_TAP_MS,
            "calc_enabled", calc_enabled,
            "calc_hotkey", calc_hotkey,
            "win_wheel_enabled", win_wheel_enabled
        )
    }

    static _OptField(opts, key, default_val := "") {
        if !IsObject(opts)
            return default_val
        if (opts is Map)
            return opts.Has(key) ? opts[key] : default_val
        if HasProp(opts, key)
            return opts.%key%
        return default_val
    }

    static _HasSetting(container, key) {
        if !IsObject(container)
            return false
        if (container is Map)
            return container.Has(key)
        if HasProp(container, key)
            return true
        try {
            _probe := container.%key%
            return true
        } catch Error as e {
            return false
        } catch Any as raw_err {
            return false
        }
    }

    static _ReadSetting(container, key, default_val := "") {
        if !IsObject(container)
            return default_val
        if (container is Map)
            return container.Has(key) ? container[key] : default_val
        if HasProp(container, key)
            return container.%key%
        try {
            return container.%key%
        } catch Error as e {
            return default_val
        } catch Any as raw_err {
            return default_val
        }
    }

    static _ReadBoolSetting(container, key, default_val := false) {
        if !UclcShellBootstrap._HasSetting(container, key)
            return default_val ? true : false
        raw := UclcShellBootstrap._ReadSetting(container, key, "")
        return UclcShellBootstrap._ToBool(raw, default_val) ? true : false
    }

    static _ReadStringSetting(container, key, default_val := "") {
        if !UclcShellBootstrap._HasSetting(container, key)
            return default_val
        raw := UclcShellBootstrap._ReadSetting(container, key, default_val)
        if !IsObject(raw)
            return String(raw)
        return default_val
    }

    static _ToBool(val, default_val := false) {
        if (val is Integer)
            return val != 0
        if (val is Float)
            return val != 0
        if (val is String) {
            low := StrLower(Trim(val))
            if (low == "true" || low == "1" || low == "yes" || low == "on")
                return true
            if (low == "false" || low == "0" || low == "no" || low == "off" || low == "")
                return false
            return default_val ? true : false
        }
        return val ? true : false
    }
}
