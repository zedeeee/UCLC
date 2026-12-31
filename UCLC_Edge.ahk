#Requires AutoHotkey v2.0
#SingleInstance Force
#NoTrayIcon
SetTitleMatchMode 2
A_MaxHotkeysPerInterval := 1000

#Include Lib\UCLC_Trace.ahk
#Include Lib\UCLC_System.ahk
#Include Lib\CATIA_Connector.ahk
#Include Lib\UCLC_PEFactoryFinder.ahk
#Include Lib\UCLC_Core.ahk
#Include src\shell\CoreBridge.ahk
#Include src\shell\CatiaIntelClient.ahk
#Include src\shell\EdgeAdvisorClient.ahk
#Include Lib\HUD\DpiMonitorHelper.ahk
#Include Lib\HUD\GdipLayeredRenderer.ahk
#Include Lib\HUD\BlindTypingInput.ahk
#Include Lib\UCLC_Actions.ahk
#Include Actions\catia_edge_advisor\CatiaEdgeAdvisor.ahk

WM_UCLC_EDGE_SHUTDOWN := 0x8311

; CATIA Edge Advisor 独立子进程入口：仅按需拉起，复用主进程 uclc-core.exe Named Pipe，attach_only 不拥有 core 生命周期
class UclcEdgeApp {
    static WATCH_INTERVAL_MS := 2000
    static CATIA_ABSENT_LIMIT_MS := 10000

    static pipe_token := ""
    static parent_pid := 0
    static parent_hwnd := 0
    static core_bridge := ""
    static intel_client := ""
    static edge_client := ""
    static no_catia_since := -1
    static shutting_down := false
    static cleanup_done := false
    static watch_timer_fn := ""

    static Run() {
        this.ParseArgs()
        DpiMonitorHelper.EnablePerMonitorV2()

        if (this.pipe_token != "") {
            this.core_bridge := UclcCoreBridge({ pipe_name: this.pipe_token, attach_only: true })
            if (this.core_bridge.Start()) {
                AppSettings.AttachCoreBridge(this.core_bridge)
                StateManager.AttachCoreBridge(this.core_bridge)
                this.intel_client := CatiaIntelClient(this.core_bridge)
                this.edge_client := EdgeAdvisorClient(this.core_bridge)
                CommandEngine.SetIntelClient(this.intel_client)
            }
        }

        AppSettings.Init()
        WindowManager.add_group_by_exe("group_autoime", "AutoIME")

        CatiaEdgeAdvisor.SetIntelClient(this.intel_client)
        CatiaEdgeAdvisor.SetClient(this.edge_client)
        try CatiaEdgeAdvisor._SyncNativeCatiaConfig()

        WinEventHook.AddForegroundListener(ObjBindMethod(ActionRegistry, "NotifyForegroundChanged"))
        WinEventHook.Start()
        ActionRegistry.RegisterResidentTarget("builtin.catia_edge_advisor", CatiaEdgeAdvisor)
        ActionRegistry.Init()
        ActionRegistry.SyncResidents()
    }

    static StartWatch() {
        if IsObject(this.watch_timer_fn)
            return
        this.watch_timer_fn := ObjBindMethod(UclcEdgeApp, "_WatchTick")
        SetTimer(this.watch_timer_fn, this.WATCH_INTERVAL_MS)
    }

    static ParseArgs() {
        args := A_Args
        i := 1
        while (i <= args.Length) {
            arg := String(args[i])
            if (arg == "--pipe" && i < args.Length) {
                this.pipe_token := String(args[i + 1])
                i += 2
                continue
            }
            if (arg == "--parent-pid" && i < args.Length) {
                this.parent_pid := this._ToInt(args[i + 1])
                i += 2
                continue
            }
            if (arg == "--parent-hwnd" && i < args.Length) {
                this.parent_hwnd := this._ToInt(args[i + 1])
                i += 2
                continue
            }
            i += 1
        }
    }

    static _ToInt(raw) {
        s := Trim(String(raw))
        if (s == "")
            return 0
        try return Integer(s)
        catch as e {
            return 0
        }
    }

    static _WatchTick() {
        if (this.shutting_down)
            return
        if (this.parent_pid > 0 && !ProcessExist(this.parent_pid)) {
            this.RequestShutdown()
            return
        }
        if (!ProcessExist("CNEXT.exe")) {
            now := A_TickCount
            if (this.no_catia_since < 0)
                this.no_catia_since := now
            if (now - this.no_catia_since >= this.CATIA_ABSENT_LIMIT_MS) {
                this.RequestShutdown()
                return
            }
        } else {
            this.no_catia_since := -1
        }
    }

    static RequestShutdown() {
        if (this.shutting_down)
            return
        this.shutting_down := true
        if IsObject(this.watch_timer_fn) {
            try SetTimer(this.watch_timer_fn, 0)
        }
        this.Cleanup()
        ExitApp(0)
    }

    static Cleanup() {
        if (this.cleanup_done)
            return
        this.cleanup_done := true
        if IsObject(this.watch_timer_fn) {
            try SetTimer(this.watch_timer_fn, 0)
        }
        try ActionRegistry.ShutdownResidents()
        try CatiaEdgeAdvisor.Stop()
        try WinEventHook.Stop()
        if IsObject(this.core_bridge) {
            try this.core_bridge.Shutdown()
        }
        try CommandEngine.SetIntelClient("")
        try CatiaEdgeAdvisor.SetClient("")
        try CatiaEdgeAdvisor.SetIntelClient("")
        try AppSettings.DetachCoreBridge()
        try StateManager.DetachCoreBridge()
        this.core_bridge := ""
        this.intel_client := ""
        this.edge_client := ""
        this.no_catia_since := -1
    }
}

_RequestShutdown() {
    UclcEdgeApp.RequestShutdown()
}

_OnExitCleanup(*) {
    UclcEdgeApp.Cleanup()
}

UclcEdgeApp.Run()
OnMessage(WM_UCLC_EDGE_SHUTDOWN, (*) => _RequestShutdown())
OnExit((*) => _OnExitCleanup())
UclcEdgeApp.StartWatch()
