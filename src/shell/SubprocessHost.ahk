#Requires AutoHotkey v2.0

; UCLC 轻量宿主：仅按需拉起设置界面子进程，共享主进程 uclc-core.exe Named Pipe。
class SubprocessHost {
    static WM_UCLC_CONFIG_CHANGED := 0x8310

    static _core_bridge := ""
    static _parent_hwnd := 0
    static _settings_pid := 0
    static _on_config_changed := ""

    static Init(core_bridge, parent_hwnd := 0, on_config_changed := "") {
        this._core_bridge := IsObject(core_bridge) ? core_bridge : ""
        this._parent_hwnd := parent_hwnd ? parent_hwnd : 0
        this._on_config_changed := on_config_changed
        try OnMessage(this.WM_UCLC_CONFIG_CHANGED, _SubprocessHostOnConfigChanged)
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

    static ShutdownAll() {
        try OnMessage(this.WM_UCLC_CONFIG_CHANGED, _SubprocessHostOnConfigChanged, 0)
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

    static _Log(msg) {
        if IsSet(Logger)
            try Logger.info("[SubprocessHost] " . msg)
    }
}

_SubprocessHostOnConfigChanged(wParam, lParam, msg, hwnd) {
    return SubprocessHost._OnConfigChangedMessage()
}

ShowSettingsGUI(*) => SubprocessHost.LaunchSettings()
show_settings_gui(*) => SubprocessHost.LaunchSettings()
