#Requires AutoHotkey v2.0
#SingleInstance Force
#NoTrayIcon
SetTitleMatchMode 2

;@Ahk2Exe-SetName UCLC_Settings
;@Ahk2Exe-SetDescription UCLC Settings UI
;@Ahk2Exe-SetProductName UCLC
;@Ahk2Exe-SetCopyright Copyright (c) zedeeee (MIT License)
;@Ahk2Exe-SetOrigFilename UCLC_Settings.exe

; ============================================================================
; UCLC 设置中心独立子进程入口
; 由主进程（托盘「设置...」或热键）按需拉起：
;   UCLC_Settings.ahk --pipe <token> --parent-pid <pid> --parent-hwnd <hwnd>
; 通过 attach_only 复用主进程 uclc-core.exe 的 Named Pipe；关窗或父进程退出即
; ExitApp(0) 归还全部内存。零托盘图标污染（#NoTrayIcon）。
; ============================================================================

; === UCLC 核心基础库（与主进程 UCLC.ahk 保持同一依赖集合） ===
#Include Lib\UCLC_Trace.ahk
#Include Lib\UCLC_System.ahk
#Include Lib\UCLC_WinWheel.ahk
#Include Lib\CATIA_Connector.ahk
#Include Lib\UCLC_PEFactoryFinder.ahk
#Include Lib\UCLC_Core.ahk
#Include src\shell\CoreBridge.ahk
#Include src\shell\CatiaIntelClient.ahk
#Include src\shell\CommandCaptureHook.ahk
#Include src\shell\EdgeAdvisorClient.ahk
#Include src\shell\ShellBootstrap.ahk
#Include Lib\HUD\DpiMonitorHelper.ahk
#Include Lib\HUD\GdipLayeredRenderer.ahk
#Include Lib\HUD\BlindTypingInput.ahk
#Include Lib\UCLC_Actions.ahk
#Include src\ui\UiBootstrap.ahk
#Include Lib\UCLC_Updater.ahk
; === UCLC 核心基础库 ===

WM_UCLC_CONFIG_CHANGED := 0x8310
g_settings_parent_pid := 0
g_settings_parent_hwnd := 0
g_settings_core_bridge := ""
g_settings_intel_client := ""
g_settings_edge_client := ""
g_settings_shell_bootstrap := ""

RunSettingsSubprocess() {
    global g_settings_parent_pid, g_settings_parent_hwnd
    global g_settings_core_bridge, g_settings_intel_client, g_settings_edge_client
    global g_settings_shell_bootstrap

    parent_pid := 0
    parent_hwnd := 0
    pipe_token := ""
    _ParseSettingsArgs(A_Args, &pipe_token, &parent_pid, &parent_hwnd)
    g_settings_parent_pid := parent_pid
    g_settings_parent_hwnd := parent_hwnd

    DpiMonitorHelper.EnablePerMonitorV2()

    started := false
    if (pipe_token != "") {
        try {
            core_bridge := UclcCoreBridge({ pipe_name: pipe_token, attach_only: true, auto_restart: false })
            g_settings_core_bridge := core_bridge
            started := core_bridge.Start() ? true : false
            if (started) {
                AppSettings.AttachCoreBridge(core_bridge)
                StateManager.AttachCoreBridge(core_bridge)
                intel_client := CatiaIntelClient(core_bridge)
                edge_client := EdgeAdvisorClient(core_bridge)
                g_settings_intel_client := intel_client
                g_settings_edge_client := edge_client
                CommandEngine.SetIntelClient(intel_client)
            }
        } catch Error as bridge_err {
            started := false
            try Logger.info("UCLC 设置中心挂接 Core 失败：" . bridge_err.Message)
        }
    }

    AppSettings.Init()
    FeatureMatcher.InitFromConfig()

    shell_bootstrap := UclcShellBootstrap({ desktop_deps: {} })
    g_settings_shell_bootstrap := shell_bootstrap
    UiBootstrap.BindDesktopExtrasPages(DesktopExtrasModule)

    SettingsShell.SetModuleHost(shell_bootstrap.host)
    if (started) {
        SettingsShell.SetCoreBridge(g_settings_core_bridge)
        SettingsShell.SetIntelClient(g_settings_intel_client)
        SettingsShell.SetEdgeClient(g_settings_edge_client)
    } else {
        SettingsShell.SetCoreBridge("")
        SettingsShell.SetIntelClient("")
        SettingsShell.SetEdgeClient("")
    }

    SettingsShell.OnConfigSaved := _NotifyParentConfigChanged
    OnExit(_SettingsOnExit)

    try SettingsShell.Show()
    catch Error as show_err {
        try Logger.info("UCLC 设置中心启动失败：" . show_err.Message)
        try AppSettings.FlushPendingConfig()
        ExitApp(1)
    }

    SetTimer(_SettingsMonitorTick, 300)
}

_NotifyParentConfigChanged() {
    global WM_UCLC_CONFIG_CHANGED, g_settings_parent_hwnd
    hwnd := g_settings_parent_hwnd
    if (!(hwnd > 0))
        return
    try {
        if !DllCall("IsWindow", "Ptr", hwnd, "Int")
            return
        DllCall("PostMessageW", "Ptr", hwnd, "UInt", WM_UCLC_CONFIG_CHANGED, "Ptr", 0, "Ptr", 0)
    }
}

_SettingsMonitorTick() {
    global g_settings_parent_pid
    active_hwnd := 0
    try active_hwnd := SettingsShell.GetActiveHwnd()
    parent_gone := (g_settings_parent_pid > 0 && !ProcessExist(g_settings_parent_pid))
    if (active_hwnd != 0 && !parent_gone)
        return
    try SetTimer(_SettingsMonitorTick, 0)
    try AppSettings.FlushPendingConfig()
    ExitApp(0)
}

_SettingsOnExit(*) {
    global g_settings_core_bridge, g_settings_intel_client, g_settings_edge_client
    global g_settings_shell_bootstrap

    try SetTimer(_SettingsMonitorTick, 0)
    try AppSettings.FlushPendingConfig()

    try SettingsShell.OnConfigSaved := ""
    try SettingsShell.SetCoreBridge("")
    try SettingsShell.SetIntelClient("")
    try SettingsShell.SetEdgeClient("")
    try SettingsShell.SetModuleHost("")

    try CommandEngine.SetIntelClient("")
    try AppSettings.DetachCoreBridge()
    try StateManager.DetachCoreBridge()

    if (IsObject(g_settings_core_bridge)) {
        try g_settings_core_bridge.Shutdown()
    }
    g_settings_core_bridge := ""
    g_settings_intel_client := ""
    g_settings_edge_client := ""
    g_settings_shell_bootstrap := ""

    return 0
}

_ParseSettingsArgs(args, &pipe_token, &parent_pid, &parent_hwnd) {
    pipe_token := ""
    parent_pid := 0
    parent_hwnd := 0
    if !IsObject(args)
        return

    i := 1
    n := args.Length
    while (i <= n) {
        arg := _UnquoteSettingsArg(String(args[i]))
        key := arg
        val := ""
        has_inline := false
        if (SubStr(arg, 1, 1) == "-") {
            eq := InStr(arg, "=")
            if (eq > 1) {
                key := SubStr(arg, 1, eq - 1)
                val := SubStr(arg, eq + 1)
                has_inline := true
            }
        }
        if (key == "--pipe" || key == "--parent-pid" || key == "--parent-hwnd") {
            if (!has_inline) {
                if (i < n) {
                    i += 1
                    val := String(args[i])
                } else {
                    val := ""
                }
            }
            val := _UnquoteSettingsArg(val)
            if (key == "--pipe")
                pipe_token := val
            else if (key == "--parent-pid")
                parent_pid := _ParseSettingsInt(val, 0)
            else if (key == "--parent-hwnd")
                parent_hwnd := _ParseSettingsInt(val, 0)
        }
        i += 1
    }
}

_UnquoteSettingsArg(raw) {
    s := Trim(String(raw))
    loop 4 {
        if (StrLen(s) >= 2) {
            first := SubStr(s, 1, 1)
            last := SubStr(s, -1)
            if ((first == '"' && last == '"') || (first == "'" && last == "'")) {
                s := Trim(SubStr(s, 2, StrLen(s) - 2))
                continue
            }
        }
        break
    }
    return s
}

_ParseSettingsInt(raw, default_val := 0) {
    s := Trim(String(raw))
    if RegExMatch(s, "^[+-]?\d+$") {
        try return Integer(s)
    }
    return default_val
}

RunSettingsSubprocess()
