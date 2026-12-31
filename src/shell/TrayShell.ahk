#Requires AutoHotkey v2.0
#Include "..\ui\UiCommon.ahk"

;-==== [ 原模块: tray_menu.ahk ] ====-
showProjectHomepage_cb(*) {
    Run "https://github.com/zedeeee/UCLC"
}

open_script_folder_cb(*)
{
    Run A_ScriptDir
}

reload_cb(*) {
    Reload
}

apply_script_paused_state(paused)
{
    if (paused) {
        Suspend(1)
        try KeyboardController.heal_sticky_state("Pause")
        try IMEController.cancel_confirm()
        try WinEventHook.Stop()
        if IsSet(WinWheelMonitor)
            try WinWheelMonitor.ResetAll()
        if IsSet(HudRuntime)
            try HudRuntime.Stop()
        if IsSet(CatiaEdgeAdvisor)
            try CatiaEdgeAdvisor.Stop()
        if FileExist(A_ScriptDir "\icon\UCLC_gray.ico")
            TraySetIcon(A_ScriptDir "\icon\UCLC_gray.ico", , true)
        A_IconTip := "UCLC（已暂停）"
    } else {
        Suspend(0)
        try WinEventHook.Start(true)
        if IsSet(HudRuntime)
            try HudRuntime.SyncWithSettings()
        if FileExist(A_ScriptDir "\icon\UCLC.ico")
            TraySetIcon(A_ScriptDir "\icon\UCLC.ico", , true)
        A_IconTip := (IsSet(AppSettings) && AppSettings.HasOwnProp("Version")) ? ("UCLC - " . AppSettings.Version) : "UCLC"
    }
}

disable_script_cb(ItemName, ItemPos, MyMenu)
{
    menu_toggleCheck_cb(ItemName, ItemPos, MyMenu)
    apply_script_paused_state(!A_IsSuspended)
}

exit_cb(*) {
    ExitApp
}

menu_toggleCheck_cb(ItemName, ItemPos, MyMenu)
{
    MyMenu.ToggleCheck(ItemName)
}

NoAction_cb(*) {
    Logger.tooltip("功能未开放", 2000)
}

run_spy_cb(*)
{
    install_roots := []
    seen_roots := Map()
    add_root(raw_path) {
        p := RTrim(Trim(String(raw_path)), "\/")
        if (p == "")
            return
        key := StrLower(p)
        if !seen_roots.Has(key) {
            seen_roots[key] := true
            install_roots.Push(p)
        }
    }

    try add_root(RegRead("HKEY_LOCAL_MACHINE\SOFTWARE\AutoHotkey", "InstallDir"))
    try add_root(RegRead("HKEY_CURRENT_USER\SOFTWARE\AutoHotkey", "InstallDir"))
    if (A_ProgramFiles != "")
        add_root(A_ProgramFiles "\AutoHotkey")
    local_app_data := EnvGet("LOCALAPPDATA")
    if (local_app_data != "")
        add_root(local_app_data "\Programs\AutoHotkey")

    spy_paths := []
    if (!A_IsCompiled && A_AhkPath != "") {
        SplitPath A_AhkPath, , &ahk_dir
        if (ahk_dir != "") {
            spy_paths.Push(ahk_dir "\..\UX\WindowSpy.ahk")
            spy_paths.Push(ahk_dir "\..\WindowSpy.ahk")
            spy_paths.Push(ahk_dir "\WindowSpy.ahk")
        }
    }
    for root in install_roots {
        spy_paths.Push(root "\UX\WindowSpy.ahk")
        spy_paths.Push(root "\WindowSpy.ahk")
        spy_paths.Push(root "\v2\WindowSpy.ahk")
    }

    spy_path := ""
    for path in spy_paths {
        if FileExist(path) {
            spy_path := path
            break
        }
    }

    ahk_exe := ""
    if (!A_IsCompiled && A_AhkPath != "" && FileExist(A_AhkPath)) {
        ahk_exe := A_AhkPath
    } else {
        exe_candidates := []
        for root in install_roots {
            exe_candidates.Push(root "\v2\AutoHotkey64.exe")
            exe_candidates.Push(root "\v2\AutoHotkey.exe")
            exe_candidates.Push(root "\AutoHotkey64.exe")
            exe_candidates.Push(root "\AutoHotkey.exe")
            exe_candidates.Push(root "\v2\AutoHotkey32.exe")
        }
        for exe_path in exe_candidates {
            if FileExist(exe_path) {
                ahk_exe := exe_path
                break
            }
        }
    }

    if (spy_path != "" && (!A_IsCompiled || ahk_exe != "")) {
        try {
            if (ahk_exe != "")
                Run('"' ahk_exe '" "' spy_path '"')
            else
                Run('"' spy_path '"')
            return
        } catch Error as e {
            MsgBox("启动 WindowSpy 失败：" . e.Message, "UCLC", 0x10)
            return
        }
    }

    if (A_IsCompiled) {
        MsgBox(
            "当前为独立编译版 UCLC.exe，未检测到本机安装 AutoHotkey v2，无法启动内置 WindowSpy。`n"
            "如需使用 WindowSpy，请安装 AutoHotkey v2。",
            "UCLC", 0x40
        )
    } else {
        MsgBox("无法找到 WindowSpy.ahk，请确认 AutoHotkey 是否完整安装。", "UCLC", 0x10)
    }
}

about_cb(*) => ShowAboutGUI()

tools_sub_menu := [
    ["打开脚本所在文件夹", open_script_folder_cb, ""],
    ["Windows Spy", run_spy_cb, ""]
]

class AboutGUI extends Gui {
    __New() {
        super.__New("-Resize -MaximizeBox", "关于 UCLC")
        this.OnEvent("Escape", (*) => this.Destroy())
        this.OnEvent("Close", (*) => this.Destroy())
        UIFont.Apply(this, "s9")

        ; 图标与标题
        if FileExist(A_ScriptDir "\icon\UCLC.ico")
            this.Add("Picture", "x20 y20 w48 h48", A_ScriptDir "\icon\UCLC.ico")

        UIFont.Apply(this, "s14 bold")
        this.Add("Text", "x80 y18 w320 h28", "UCLC")

        UIFont.Apply(this, "s9 norm c888888")
        ver_str := "版本: " . (IsSet(AppSettings) && AppSettings.HasProp("Version") ? AppSettings.Version : "v3.0.0")
        this.Add("Text", "x80 y46 w320 h20", ver_str)

        ; 分割线
        this.Add("Text", "x20 y75 w380 h1 0x10")

        ; 描述说明（优化后的版本）
        UIFont.Apply(this, "s9 norm c333333")
        descText := "像 AutoCAD 一样使用 CATIA`n简单易用的别名与快捷键配置界面`n提升绘图与建模效率"
        this.Add("Text", "x20 y88 w380 h55", descText)

        ; 运行环境与许可信息 GroupBox
        this.Add("GroupBox", "x20 y148 w380 h86", "运行环境与许可")
        UIFont.Apply(this, "s8 c666666")
        this.Add("Text", "x32 y168 w350 h18", "AHK 内核: AutoHotkey " . A_AhkVersion . " (" . (A_PtrSize * 8) . "位)")
        this.Add("Text", "x32 y188 w350 h18", "开源协议: MIT License  |  © 2026 zedeeee")
        this.Add("Link", "x32 y208 w356 h18", 'Powered by <a href="https://github.com/zedeeee/Bifrost">Bifrost</a> by zedeeee (Apache-2.0)')

        ; 底部操作按钮
        UIFont.Apply(this, "s9 norm")
        btnRepo := this.Add("Button", "x170 y246 w110 h28", "项目主页")
        btnRepo.OnEvent("Click", (*) => Run("https://github.com/zedeeee/UCLC"))

        btnClose := this.Add("Button", "x290 y246 w110 h28 Default", "确定")
        btnClose.OnEvent("Click", (*) => this.Destroy())
    }
}

show_about_gui(*) {
    static about_dlg := ""
    try {
        if IsObject(about_dlg) && WinExist(about_dlg.Hwnd) {
            about_dlg.Show()
            return
        }
    }
    about_dlg := AboutGUI()
    about_dlg.Show()
}
ShowAboutGUI(*) => show_about_gui()

add_coustom_tray_menu()
{
    if A_IsSuspended && FileExist(A_ScriptDir "\icon\UCLC_gray.ico")
        TraySetIcon(A_ScriptDir "\icon\UCLC_gray.ico", , true)
    else if FileExist(A_ScriptDir "\icon\UCLC.ico")
        TraySetIcon(A_ScriptDir "\icon\UCLC.ico", , true)

    A_IconTip := A_IsSuspended ? "UCLC（已暂停）" : "UCLC: 像AutoCAD一样使用CATIA"

    dyn_menu_items := [
        ["设置...", ShowSettingsGUI, ""],
        ["", NoAction_cb, ""],
        ["暂停脚本", disable_script_cb, ""],
        ["重新载入", reload_cb, ""],
        ["", NoAction_cb, ""],
        ["工具", NoAction_cb, tools_sub_menu],
        ["", NoAction_cb, ""],
        ["关于 UCLC", ShowAboutGUI, ""],
        ["", NoAction_cb, ""],
        ["退出", exit_cb, ""]
    ]

    cus_tray_menu := Menu()
    A_TrayMenu.Delete()

    for menu_item in dyn_menu_items
    {
        button_name := menu_item[1]
        callback_function := menu_item[2]
        sub_menu_items := menu_item[3]

        if button_name == ""
        {
            A_TrayMenu.Add()
            continue
        }

        ; 如果子菜单不为空，开始注册子菜单
        if sub_menu_items != ""
        {
            parent_button_name := button_name
            sub_menu_name := [button_name . "_sub_menu"]
            sub_menu_name[1] := Menu()

            for sub_menu_item in sub_menu_items
            {
                sub_button_name := sub_menu_item[1]
                sub_callback_function := sub_menu_item[2]
                sub_menu_name[1].Add(sub_button_name, sub_callback_function)
            }
            A_TrayMenu.Add(parent_button_name, sub_menu_name[1])
            continue
        }
        A_TrayMenu.Add(button_name, callback_function)
    }

    A_TrayMenu.Default := "关于 UCLC"

    ; 为重点菜单项配置原生图标
    try {
        if FileExist(A_ScriptDir "\icon\UCLC.ico")
            A_TrayMenu.SetIcon("关于 UCLC", A_ScriptDir "\icon\UCLC.ico")
    }
}
