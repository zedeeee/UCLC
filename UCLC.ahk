#Requires AutoHotKey v2.0
#SingleInstance Force
SetTitleMatchMode 2
A_MaxHotkeysPerInterval := 1000
A_MenuMaskKey := "vkE8"
try ProcessSetPriority("High")

;@Ahk2Exe-SetName UCLC
;@Ahk2Exe-SetDescription UCLC - Use CATIA Like AutoCAD
;@Ahk2Exe-SetProductName UCLC
;@Ahk2Exe-SetCopyright Copyright (c) zedeeee (MIT License)
;@Ahk2Exe-SetOrigFilename UCLC.exe

; === UCLC 核心基础库 ===
#Include Lib\UCLC_Trace.ahk
#Include Lib\UCLC_System.ahk
#Include Lib\UCLC_WinWheel.ahk
#Include Lib\CATIA_Connector.ahk
#Include Lib\UCLC_PEFactoryFinder.ahk
#Include Lib\UCLC_Core.ahk
#Include Lib\UCLC_UI.ahk
#Include Lib\UCLC_Updater.ahk
#Include Lib\HUD\DpiMonitorHelper.ahk
#Include Lib\HUD\GdipLayeredRenderer.ahk
#Include Lib\HUD\BlindTypingInput.ahk
#Include Lib\UCLC_Actions.ahk
#Include Actions\catia_edge_advisor\CatiaEdgeAdvisor.ahk
; === UCLC 核心基础库 ===

class UCLCApp {
    __New() {
        this.volume_control := VolumeController()
    }

    Run() {
        DpiMonitorHelper.EnablePerMonitorV2()
        AppSettings.Init()
        FeatureMatcher.InitFromConfig()
        add_coustom_tray_menu()

        this.check_commands_config()

        GroupAdd "group_calc", "计算器"
        GroupAdd "group_calc", "Calculator"
        WindowManager.add_group_by_exe("group_autoime", "AutoIME")

        if (AppSettings.Calc_Enabled && AppSettings.Calc_Hotkey != "") {
            try {
                hk := parse_hotkey_from_display(AppSettings.Calc_Hotkey)
                Hotkey(hk, ObjBindMethod(UCLCApp, "run_calc"), "On")
            } catch Error as e {
                Logger.info("计算器快捷键绑定失败：" . e.Message)
            }
        }

        for wb, _ in AppSettings.alias_obj {
            if !AppSettings.workbench_list.Has(wb)
                AppSettings.workbench_list[wb] := ""
        }

        this.register_hotkeys()
        KeyboardController.register_anti_sticky_hotkeys()

        WinEventHook.AddForegroundListener(ObjBindMethod(HudRuntime, "OnForegroundChanged"))
        WinEventHook.AddForegroundListener(ObjBindMethod(ActionRegistry, "NotifyForegroundChanged"))
        WinEventHook.Start()
        HudRuntime.SyncWithSettings()
        ActionRegistry.Init()
        ActionRegistry.SyncResidents()
        OnExit((*) => AppSettings.FlushPendingConfig())
        OnExit((*) => ActionRegistry.ShutdownResidents())
        OnExit((*) => HudRuntime.Shutdown())
        OnExit((*) => WinEventHook.Stop())

        ; 启动版本更新检查 (延时3秒执行首次检查，之后每 1 小时循环检查一次)
        SetTimer(() => UCLCUpdater.CheckForUpdate(false), -3000)
        SetTimer(() => UCLCUpdater.CheckForUpdate(false), 3600000)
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
        HotIfWinActive("ahk_group GroupCATIA")

        customize_hotkey_list_dict := Map()

        for workbench, keys_map in AppSettings.hotkey_obj {
            for hotkey_str, _ in keys_map {
                if !customize_hotkey_list_dict.Has(hotkey_str) {
                    customize_hotkey_list_dict.Set(hotkey_str, "")
                }
            }
        }

        for each_hotkey in customize_hotkey_list_dict {
            Hotkey(each_hotkey, ObjBindMethod(CommandEngine, "register_command"))
        }

        ; 注册基于物理按压态的连击回退路由（逻辑修饰键单向剥离后，死按物理修饰键连击依然 100% 命中）
        PhysicalHotkeyRouter.register_physical_fallbacks(customize_hotkey_list_dict)
        HudRuntime.SetExplicitHotkeys(customize_hotkey_list_dict)
    }

    static run_calc(*) {
        try {
            WinActivate("ahk_group group_calc")
        }
        catch as e {
            Run "Calc"
            WinWait("ahk_group group_calc")
            WinActivate("ahk_group group_calc")
        }
    }
}

app := UCLCApp()
app.Run()

#HotIf WinActive
{
    ^+r::
    {
        Logger.tooltip("重新载入 UCLC", 1000)
        Sleep 1000
        Logger.tooltip("", 0)
        Reload
    }

    ~RControl::
    {
        if !AppSettings.Everything_Enabled {
            return
        }

        static last_press := 0
        now := A_TickCount
        if (now - last_press > 400) {
            last_press := now
            KeyWait "Control"
            return
        }
        last_press := 0

        KeyWait "Control"
        Sleep 30
        if (AppSettings.Everything_Hotkey == "") {
            MsgBox("未配置 Everything 热键。`n`n请在 Everything「选项」->「键盘」->「显示窗口」中设置，完成后重新载入 UCLC 生效。", "UCLC - Everything 快速呼出", 48)
            return
        }

        if ProcessExist("Everything.exe") {
            hk_send := parse_hotkey_from_display(AppSettings.Everything_Hotkey)
            if (hk_send != "")
                SendEvent hk_send
            return
        }

        if (AppSettings.Everything_Path and FileExist(AppSettings.Everything_Path)) {
            Run AppSettings.Everything_Path
        }
        else {
            result := MsgBox(
                "已启用 Everything 快速呼出，但未找到 Everything.exe。`n`n"
                "是否现在打开 UCLC 设置窗口进行配置？"
                , "UCLC - Everything 快速呼出"
                , 36
            )

            if (result == "Yes") {
                ShowSettingsGUI()
            }
        }
    }
}

#HotIf
#WheelDown:: WinWheelMonitor.Handle(1, A_EventInfo)
#WheelUp:: WinWheelMonitor.Handle(-1, A_EventInfo)

#HotIf AppSettings.Volume_Enabled
RAlt & WheelUp::
{
    increment := app.volume_control.get_volume_increment()
    SoundSetVolume "+" . increment
    app.volume_control.show_volume_status()
    Sleep 5
}

RAlt & WheelDown::
{
    increment := app.volume_control.get_volume_increment()
    SoundSetVolume "-" . increment
    app.volume_control.show_volume_status()
    Sleep 5
}

RAlt & MButton::
{
    SoundSetMute -1
    muteStatus := SoundGetMute() ? "静音" : "解除静音：" . Integer(SoundGetVolume())
    Logger.tooltip(muteStatus, 1000)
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
                com_sent := 0
                if (AppSettings.IsComMode()) {
                    com_target := CommandEngine.resolve_com_target_hwnd(power_input_edit_control_hwnd)
                    if (com_target)
                        com_sent := CATIAConnector.start_command(com_target, "CATAfrRedoOrRepeatHdr", true)
                }
                if (com_sent == 0) {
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