#Requires AutoHotkey v2.0

class UCLCApp {
    static _instance := ""

    __New() {
        UCLCApp._instance := this
        this.shell_bootstrap := ""
        this.core_bridge := ""
        this.intel_client := ""
        this.edge_client := ""
    }

    Run() {
        DpiMonitorHelper.EnablePerMonitorV2()

        ; 先启动 uclc-core.exe 并挂接 CoreBridge，再执行 AppSettings.Init()；
        ; 固定传递 DefaultConfigDir，由 ConfigStore 解析 local.config_dir 并自动打开 catalog.db
        this.core_bridge := UclcCoreBridge({ config_dir: AppSettings.DefaultConfigDir })
        OnExit((*) => this._ShutdownCoreBridge())
        started := this.core_bridge.Start()
        if (started) {
            this.intel_client := CatiaIntelClient(this.core_bridge)
            CommandEngine.SetIntelClient(this.intel_client)
            StateManager.AttachCoreBridge(this.core_bridge)
            AppSettings.AttachCoreBridge(this.core_bridge)
            core_status := this.core_bridge.GetStatus()
            Logger.info("UCLC Core 桥接已启动 (PID=" . core_status.pid . ")")
        } else {
            this.intel_client := ""
            CommandEngine.SetIntelClient("")
            Logger.info("UCLC Core 桥接未启动（优雅降级）：" . this.core_bridge.GetLastError())
        }

        AppSettings.Init()
        FeatureMatcher.InitFromConfig()
        add_coustom_tray_menu()

        this.check_commands_config()

        WindowManager.add_group_by_exe("group_autoime", "AutoIME")

        for wb, _ in AppSettings.alias_obj {
            if !AppSettings.workbench_list.Has(wb)
                AppSettings.workbench_list[wb] := ""
        }

        this.shell_bootstrap := UclcShellBootstrap({
            desktop_deps: {
                show_tooltip: (msg, ms := 1000) => Logger.tooltip(msg, ms),
                handle_win_wheel: (dir, ev_info := 0) => WinWheelMonitor.Handle(dir, ev_info),
                launch_everything: ObjBindMethod(UCLCApp, "_LaunchEverything"),
                log: (msg) => Logger.info(msg)
            }
        })
        boot_res := this.shell_bootstrap.Start(AppSettings)
        if (!boot_res.ok) {
            for _, err in boot_res.errors {
                err_id := (IsObject(err) && HasProp(err, "id")) ? err.id : ""
                err_action := (IsObject(err) && HasProp(err, "action")) ? err.action : ""
                err_msg := (IsObject(err) && HasProp(err, "message")) ? err.message : String(err)
                Logger.info("ShellBootstrap 启动错误 [" . err_id . "/" . err_action . "]：" . err_msg)
            }
        }
        WinEventHook.AddForegroundListener(ObjBindMethod(this.shell_bootstrap, "NotifyForegroundChanged"))
        OnExit((*) => (this.shell_bootstrap.Shutdown(), 0))

        this.register_hotkeys()
        KeyboardController.register_anti_sticky_hotkeys()

        WinEventHook.AddForegroundListener(ObjBindMethod(HudRuntime, "OnForegroundChanged"))
        WinEventHook.AddForegroundListener(ObjBindMethod(ActionRegistry, "NotifyForegroundChanged"))
        WinEventHook.Start()
        HudRuntime.SyncWithSettings()
        ActionRegistry.RegisterResidentTarget("builtin.catia_edge_advisor", CatiaEdgeAdvisor)
        ActionRegistry.Init()
        ActionRegistry.SyncResidents()
        OnExit((*) => AppSettings.FlushPendingConfig())
        OnExit((*) => ActionRegistry.ShutdownResidents())
        OnExit((*) => HudRuntime.Shutdown())
        OnExit((*) => WinEventHook.Stop())

        if (started) {
            this.edge_client := EdgeAdvisorClient(this.core_bridge)
            CatiaEdgeAdvisor.SetIntelClient(this.intel_client)
            CatiaEdgeAdvisor.SetClient(this.edge_client)
            CatiaEdgeAdvisor._SyncNativeCatiaConfig()
        }

        SubprocessHost.Init(this.core_bridge, A_ScriptHwnd, ObjBindMethod(this, "_OnConfigChangedFromSettings"))
        OnExit((*) => SubprocessHost.ShutdownAll())

        ; 启动版本更新检查 (延时3秒执行首次检查，之后每 1 小时循环检查一次)
        SetTimer(() => UCLCUpdater.CheckForUpdate(false), -3000)
        SetTimer(() => UCLCUpdater.CheckForUpdate(false), 3600000)
    }

    _OnConfigChangedFromSettings() {
        try {
            AppSettings.Init()
            if (IsObject(UCLCApp._instance) && IsObject(UCLCApp._instance.core_bridge))
                AppSettings.AttachCoreBridge(UCLCApp._instance.core_bridge)
        } catch Error as e {
            Logger.info("热重载配置失败：" . e.Message)
        }
        try FeatureMatcher.InitFromConfig()
        try HudRuntime.SyncWithSettings()
        try UCLCApp.SyncDesktopExtras()
        try ActionRegistry.SyncResidents()
        try CatiaEdgeAdvisor._SyncNativeCatiaConfig()
    }

    _ShutdownCoreBridge() {
        try CommandEngine.SetIntelClient("")
        try CatiaEdgeAdvisor.SetClient("")
        try CatiaEdgeAdvisor.SetIntelClient("")
        try AppSettings.DetachCoreBridge()
        try StateManager.DetachCoreBridge()
        if (IsObject(this.core_bridge)) {
            try this.core_bridge.Shutdown()
        }
        return 0
    }

    start_tips_timer() {
        this.tips_array := []
        tips_file := A_ScriptDir "\data\tips.json"
        if FileExist(tips_file) {
            try {
                this.tips_array := JSON.parse(FileRead(tips_file, "UTF-8"))
            } catch Error as e {
                Logger.info("解析 tips.json 失败：" . e.Message)
            }
        }
        if (this.tips_array.Length > 0) {
            this.rotate_tray_tip()
            SetTimer(ObjBindMethod(this, "rotate_tray_tip"), 300000) ; 5分钟更换一次
        } else {
            A_IconTip := "UCLC - " . AppSettings.Version
        }
    }

    rotate_tray_tip() {
        if A_IsSuspended
            return
        if (this.tips_array.Length == 0)
            return
        idx := Random(1, this.tips_array.Length)
        A_IconTip := this.tips_array[idx]
    }

    check_commands_config() {
        if (!FileExist(AppSettings.commands_json_path)) {
            cmd_file_name := ""
            SplitPath(AppSettings.commands_json_path, &cmd_file_name)
            if (cmd_file_name == "")
                cmd_file_name := "commands.json"
            MsgBox(
                "未找到主配置文件 (" cmd_file_name ")，且默认配置模板 (data\commands.example.json) 也缺失！`n"
                "请检查程序包完整性后重试。", "UCLC - 配置文件缺失", 16
            )
            ExitApp
        }
    }

    register_hotkeys() {
        customize_hotkey_list_dict := Map()

        for workbench, keys_map in AppSettings.hotkey_obj {
            for hotkey_str, _ in keys_map {
                if !customize_hotkey_list_dict.Has(hotkey_str) {
                    customize_hotkey_list_dict.Set(hotkey_str, "")
                }
            }
        }

        single_key := (*) => WinActive("ahk_group GroupCATIA") && HudRuntime.CanRunSingleKey()
        try {
            for each_hotkey in customize_hotkey_list_dict {
                if (StrLen(each_hotkey) == 1)
                    HotIf(single_key)
                else
                    HotIfWinActive("ahk_group GroupCATIA")
                Hotkey(each_hotkey, ObjBindMethod(CommandEngine, "register_command"))
            }
        } finally {
            HotIf()
        }

        ; 注册基于物理按压态的连击回退路由（逻辑修饰键单向剥离后，死按物理修饰键连击依然 100% 命中）
        PhysicalHotkeyRouter.register_physical_fallbacks(customize_hotkey_list_dict)
        HudRuntime.SetExplicitHotkeys(customize_hotkey_list_dict)
    }

    static _LaunchEverything(cfg) {
        Sleep 30
        hk := (cfg is Map && cfg.Has("hotkey")) ? Trim(String(cfg["hotkey"]))
            : ((IsObject(cfg) && HasProp(cfg, "hotkey")) ? Trim(String(cfg.hotkey)) : Trim(String(AppSettings.Everything_Hotkey)))
        ev_path := (cfg is Map && cfg.Has("path")) ? Trim(String(cfg["path"]))
            : ((IsObject(cfg) && HasProp(cfg, "path")) ? Trim(String(cfg.path)) : Trim(String(AppSettings.Everything_Path)))
        parsed_hk := (cfg is Map && cfg.Has("parsed_hotkey")) ? Trim(String(cfg["parsed_hotkey"]))
            : ((IsObject(cfg) && HasProp(cfg, "parsed_hotkey")) ? Trim(String(cfg.parsed_hotkey)) : "")
        if (hk == "") {
            MsgBox("未配置 Everything 热键。`n`n请在 Everything「选项」->「键盘」->「显示窗口」中设置，完成后重新载入 UCLC 生效。", "UCLC - Everything 快速呼出", 48)
            return false
        }

        if ProcessExist("Everything.exe") {
            hk_send := (parsed_hk != "") ? DesktopExtrasModule.FormatHotkeyForSend(parsed_hk) : parse_hotkey_from_display(hk)
            if (hk_send != "")
                SendEvent hk_send
            return true
        }

        if (ev_path != "" && FileExist(ev_path)) {
            Run ev_path
            return true
        }

        result := MsgBox("已启用 Everything 快速呼出，但未找到 Everything.exe。`n`n是否现在打开 UCLC 设置窗口进行配置？", "UCLC - Everything 快速呼出", 36)
        if (result == "Yes") {
            ShowSettingsGUI()
        }
        return false
    }

    static SyncDesktopExtras() {
        if (IsObject(UCLCApp._instance) && IsObject(UCLCApp._instance.shell_bootstrap)) {
            res := UCLCApp._instance.shell_bootstrap.SyncDesktopExtras(AppSettings)
            if (IsObject(res) && !res.ok) {
                err_detail := ""
                if (HasProp(res, "errors") && IsObject(res.errors)) {
                    for _, err in res.errors {
                        if (err_detail != "")
                            err_detail .= "；"
                        if (IsObject(err) && HasProp(err, "message"))
                            err_detail .= String(err.message)
                        else
                            err_detail .= String(err)
                    }
                }
                if (err_detail == "")
                    err_detail := "未知错误"
                Logger.info("热重载桌面增强模块失败：" . err_detail)
            }
            return res
        }
        return { ok: false, skipped: true }
    }
}

#HotIf WinActive
{
    ^+r::
    {
        Logger.tooltip("重新载入 UCLC", 1000)
        Sleep 1000
        Logger.tooltip("", 0)
        Reload
    }
}

#HotIf

^!F12:: EventFlightRecorder.dump("MANUAL_HOTKEY")

#HotIf WinActive("ahk_group GroupCATIA") && !AppSettings.IsHudActive()
{
    Space::
    {
        power_input_edit_control_hwnd := CATIAWindow.get_power_input_edit_hwnd()
        ; 未找到 Power-Input 或当前焦点位于结构树重命名等其他内联编辑框时，无修饰干扰原样透传空格
        if (!power_input_edit_control_hwnd || CATIAWindow.is_focus_in_other_edit(power_input_edit_control_hwnd)) {
            SendInput "{Blind}{Space}"
            return
        }

        edit_text := ControlGetText(power_input_edit_control_hwnd)

        if (edit_text == "") {
            ; 零 LCtrl 污染：COM 模式优先直发 StartCommand，否则通过 Power-Input 提交原生 Repeat/Redo 命令
            if (AppSettings.config_obj.Has("通用") && AppSettings.config_obj["通用"].Has("EmptySpaceMode")
                && StrLower(AppSettings.config_obj["通用"]["EmptySpaceMode"]) == "ctrl_y") {
                SendInput "^y"
            } else {
                com_handled := false
                if (AppSettings.IsComMode()) {
                    com_target := CommandEngine.resolve_com_target_hwnd(power_input_edit_control_hwnd)
                    com_res := CommandEngine.ExecuteCatiaCommand("CATAfrRedoOrRepeatHdr", com_target, 0)
                    if (IsObject(com_res) && (com_res.handled || com_res.sent))
                        com_handled := true
                }
                if (!com_handled) {
                    CATIAInstance.submit_power_input_command("CATAfrRedoOrRepeatHdr", power_input_edit_control_hwnd)
                }
            }
            return
        }

        CommandEngine.execute(edit_text, "alias", power_input_edit_control_hwnd)
    }

    ~Esc::
    {
        if (hwnd := CATIAWindow.get_power_input_edit_hwnd()) {
            ControlSetText("", hwnd)
        }
    }
}

#HotIf WinActive("ahk_group GroupCATIA")
{
    +Tab::
    {
        GroupActivate "GroupCATIA"
        Logger.tooltip(WinGetTitle("A"), 1000)
    }
}

#HotIf (AppSettings.config_obj.Has("CatiaMButton") && Type(AppSettings.config_obj["CatiaMButton"]) == "Map" && AppSettings.config_obj["CatiaMButton"].Has("Enabled") && AppSettings.ToBoolInt(AppSettings.config_obj["CatiaMButton"]["Enabled"], 0) && CATIAInstance.is_catia_dialog_context())
!MButton:: CATIAInstance.click_dialog_confirm_button()
+MButton:: CATIAInstance.click_dialog_preview_button()
#HotIf
