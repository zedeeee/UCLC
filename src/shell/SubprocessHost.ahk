#Requires AutoHotkey v2.0

; UCLC 轻量宿主：按需拉起设置界面与 Edge 顾问子进程，共享主进程 uclc-core.exe Named Pipe。
class SubprocessHost {
    static WM_UCLC_CONFIG_CHANGED := 0x8310
    static WM_UCLC_EDGE_SHUTDOWN := 0x8311

    static _core_bridge := ""
    static _parent_hwnd := 0
    static _settings_pid := 0
    static _edge_pid := 0
    static _on_config_changed := ""
    static _edge_timer_fn := ""
    static _edge_started := false

    static Init(core_bridge, parent_hwnd := 0, on_config_changed := "") {
        this._core_bridge := IsObject(core_bridge) ? core_bridge : ""
        this._parent_hwnd := parent_hwnd ? parent_hwnd : 0
        this._on_config_changed := on_config_changed
        try OnMessage(this.WM_UCLC_CONFIG_CHANGED, _SubprocessHostOnConfigChanged)
    }

    static StartEdgeSupervisor() {
        this._edge_timer_fn := _SubprocessHostEdgeTimerTick
        try SetTimer(this._edge_timer_fn, 3000)
        this.SyncEdge()
    }

    static StopEdgeSupervisor() {
        if IsObject(this._edge_timer_fn)
            try SetTimer(this._edge_timer_fn, 0)
    }

    static LaunchSettings() {
        if (this._settings_pid > 0 && ProcessExist(this._settings_pid)) {
            try WinActivate("UCLC 配置管理 ahk_pid " . this._settings_pid)
            return this._settings_pid
        }

        cmd := this._BuildChildCommand("UCLC_Settings.ahk", "UCLC_Settings.exe")
        pid := 0
        try {
            Run(cmd, A_ScriptDir, "", &pid)
        } catch Error as e {
            this._Log("启动设置子进程失败：" . e.Message)
            this._settings_pid := 0
            return 0
        }
        this._settings_pid := pid
        return pid
    }

    static SyncEdge() {
        try {
            enabled := (IsSet(ActionRegistry)
                && ActionRegistry.IsEnabled("builtin.catia_edge_advisor")
                && ProcessExist("CNEXT.exe"))
        } catch Error as e {
            enabled := false
        }

        if (enabled) {
            if (this._edge_pid == 0 || !ProcessExist(this._edge_pid)) {
                cmd := this._BuildChildCommand("UCLC_Edge.ahk", "UCLC_Edge.exe")
                pid := 0
                try {
                    Run(cmd, A_ScriptDir, "Hide", &pid)
                } catch Error as e {
                    this._Log("启动 Edge 子进程失败：" . e.Message)
                    this._edge_pid := 0
                    this._edge_started := false
                    return
                }
                this._edge_pid := pid
                this._edge_started := true
                this._Log("Edge 子进程已启动 (PID=" . pid . ")")
            }
        } else {
            if (this._edge_pid > 0) {
                if ProcessExist(this._edge_pid) {
                    this._RequestEdgeShutdown(this._edge_pid, 1500)
                    if ProcessExist(this._edge_pid) {
                        this._Log("Edge 子进程未在 1500ms 内退出，保留 PID=" . this._edge_pid)
                        return
                    }
                }
                this._edge_pid := 0
            }
            this._edge_started := false
        }
    }

    static StopEdge(wait_ms := 1500) {
        pid := this._edge_pid
        if (pid > 0 && ProcessExist(pid)) {
            this._RequestEdgeShutdown(pid, wait_ms)
            if ProcessExist(pid) {
                try ProcessClose(pid)
            }
        }
        this._edge_pid := 0
        this._edge_started := false
    }

    static ShutdownAll() {
        this.StopEdgeSupervisor()
        try OnMessage(this.WM_UCLC_CONFIG_CHANGED, _SubprocessHostOnConfigChanged, 0)
        try this.StopEdge(800)
        if (this._settings_pid > 0 && ProcessExist(this._settings_pid)) {
            pid := this._settings_pid
            try WinClose("ahk_pid " . pid)
            start_tick := A_TickCount
            while (ProcessExist(pid) && (A_TickCount - start_tick) < 500)
                Sleep 20
        }
        this._settings_pid := 0
    }

    static _BuildChildCommand(script_name, exe_name) {
        parent_hwnd := this._parent_hwnd ? this._parent_hwnd : A_ScriptHwnd
        token := ""
        try {
            if (IsObject(this._core_bridge) && HasMethod(this._core_bridge, "GetPipeToken"))
                token := String(this._core_bridge.GetPipeToken())
        } catch {
            token := ""
        }
        args := ('--pipe "' . token . '" --parent-pid ' . DllCall("GetCurrentProcessId", "UInt")
            . ' --parent-hwnd ' . parent_hwnd)
        exe_path := A_ScriptDir "\" . exe_name
        if FileExist(exe_path)
            return '"' . exe_path . '" ' . args

        script_path := A_ScriptDir "\" . script_name
        ahk_path := A_AhkPath
        if (ahk_path == "")
            ahk_path := "AutoHotkey64.exe"
        return '"' . ahk_path . '" "' . script_path . '" ' . args
    }

    static _OnConfigChangedMessage() {
        if (this._on_config_changed != "") {
            try {
                cb := this._on_config_changed
                cb()
            } catch Error as e {
                this._Log("处理配置变更消息失败：" . e.Message)
            }
        }
        return 0
    }

    static _RequestEdgeShutdown(pid, wait_ms := 1500) {
        hwnd := 0
        prev_hidden := DetectHiddenWindows(true)
        try {
            hwnd := WinExist("ahk_pid " . pid . " ahk_class AutoHotkey")
            if !hwnd
                hwnd := WinExist("ahk_pid " . pid . " ahk_class AutoHotkeyGUI")
            if hwnd
                DllCall("PostMessageW", "Ptr", hwnd, "UInt", this.WM_UCLC_EDGE_SHUTDOWN, "Ptr", 0, "Ptr", 0)
        } catch {
        }
        try DetectHiddenWindows(prev_hidden)
        start_tick := A_TickCount
        while (ProcessExist(pid) && (A_TickCount - start_tick) < wait_ms)
            Sleep 30
    }

    static _Log(msg) {
        if IsSet(Logger)
            try Logger.info("[SubprocessHost] " . msg)
    }
}

_SubprocessHostOnConfigChanged(wParam, lParam, msg, hwnd) {
    return SubprocessHost._OnConfigChangedMessage()
}

_SubprocessHostEdgeTimerTick() {
    SubprocessHost.SyncEdge()
}

ShowSettingsGUI(*) => SubprocessHost.LaunchSettings()
show_settings_gui(*) => SubprocessHost.LaunchSettings()
