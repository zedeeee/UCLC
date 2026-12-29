#Requires AutoHotkey v2.0

#Include "UCLC_Core.ahk"
#Include "UCLC_System.ahk"
#Include "UCLC_PEFactoryFinder.ahk"

class UIFont {
    static NAME := "Microsoft YaHei UI"

    static Apply(target, opts := "s9") {
        target.SetFont(opts, UIFont.NAME)
    }
}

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
        if (about_dlg && WinExist(about_dlg.Hwnd)) {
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

;-==== [ 原模块: SettingsGUI.ahk ] ====-
show_settings_gui(*) {
    if (!SettingsController.instance || !SettingsController.instance.is_valid()) {
        model := SettingsModel()
        view := SettingsView()
        SettingsController.instance := SettingsController(model, view)
    }
    SettingsController.instance.show()
}

ShowSettingsGUI(*) => show_settings_gui()


is_array_equal(arr1, arr2) {
    if (arr1.Length != arr2.Length)
        return false
    for idx, item in arr1 {
        if (item != arr2[idx])
            return false
    }
    return true
}

format_hotkey_for_display(hk) {
    if (hk == "")
        return ""
    display := ""
    if InStr(hk, "^")
        display .= "Ctrl + "
    if InStr(hk, "!")
        display .= "Alt + "
    if InStr(hk, "+")
        display .= "Shift + "
    if InStr(hk, "#")
        display .= "Win + "
    key := RegExReplace(hk, "[\^!\+#]", "")
    display .= StrUpper(key)
    return display
}

parse_hotkey_from_display(display) {
    if (display == "")
        return ""
    hk := ""
    if InStr(display, "Ctrl + ")
        hk .= "^"
    if InStr(display, "Alt + ")
        hk .= "!"
    if InStr(display, "Shift + ")
        hk .= "+"
    if InStr(display, "Win + ")
        hk .= "#"
    key := StrReplace(display, "Ctrl + ", "")
    key := StrReplace(key, "Alt + ", "")
    key := StrReplace(key, "Shift + ", "")
    key := StrReplace(key, "Win + ", "")
    if (StrLen(key) > 1 && !InStr(key, "{"))
        key := "{" . key . "}"
    hk .= key
    return hk
}

normalize_hotkey_for_cmp(hk) {
    if (hk == "")
        return ""
    if (InStr(hk, " + ") || InStr(hk, "Ctrl") || InStr(hk, "Alt") || InStr(hk, "Shift") || InStr(hk, "Win"))
        hk := parse_hotkey_from_display(hk)
    return StrLower(parse_hotkey_from_display(format_hotkey_for_display(hk)))
}

class SettingsModel {
    __New() {
        this.original_json_str := ""
        this.original_commands_obj := ""
        this.parsed_import_data := Map()
        this.parsed_import_wb_id := ""
        this.import_items := []
    }

    static GetCommandSignature(cmd) {
        if !IsObject(cmd)
            return ""
        cmd_id := (Type(cmd) == "Map") ? (cmd.Has("command") ? cmd["command"] : "") : (HasProp(cmd, "command") ? cmd.command : "")
        if (cmd_id == "")
            return ""
        sig := cmd_id
        has_args := (Type(cmd) == "Map") ? cmd.Has("args") : HasProp(cmd, "args")
        if (has_args) {
            args := (Type(cmd) == "Map") ? cmd["args"] : cmd.args
            if IsObject(args) && (args.Length > 0) {
                sig .= "|"
                for arg in args
                    sig .= arg . ","
            }
        }
        has_cb := (Type(cmd) == "Map") ? cmd.Has("callback") : HasProp(cmd, "callback")
        if (has_cb) {
            cb := (Type(cmd) == "Map") ? cmd["callback"] : cmd.callback
            if (cb != "")
                sig .= "|cb:" . cb
        }
        return sig
    }

    init(reload_from_disk := false) {
        if (reload_from_disk)
            AppSettings.Init()
        this.reset_commands_baseline()
    }

    reset_commands_baseline() {
        baseline_clone := AppSettings._DeepClone(AppSettings.commands_obj)
        AppSettings.StripEmptyCommandKeys(baseline_clone)
        this.original_json_str := JSON.stringify(baseline_clone)
        this.original_commands_obj := JSON.parse(this.original_json_str)
    }

    rollback_commands() {
        if (this.original_json_str == "")
            return
        AppSettings.commands_obj := JSON.parse(this.original_json_str)
        AppSettings.RebuildCommandIndexes()
    }

    check_dirty(current_obj) {
        dirty_clone := AppSettings._DeepClone(current_obj)
        AppSettings.StripEmptyCommandKeys(dirty_clone)
        current_json := JSON.stringify(dirty_clone)
        return current_json !== this.original_json_str
    }

    get_unsaved_changes_summary(curr_obj) {
        curr_obj := AppSettings._DeepClone(curr_obj)
        AppSettings.StripEmptyCommandKeys(curr_obj)
        try {
            orig_obj := JSON.parse(this.original_json_str)
        } catch {
            return "无法解析数据以生成变更列表。"
        }

        diffs := []
        for wb, cmds in curr_obj {
            wb_name := AppSettings.GetWbName(wb)
            wb_diffs := []
            orig_cmds := orig_obj.Has(wb) ? orig_obj[wb] : []

            matched_orig := Map()

            for cmd in cmds {
                cmd_id := cmd.Has("command") ? cmd["command"] : ""
                cmd_desc := cmd.Has("desc") ? cmd["desc"] : ""
                title := (cmd_desc != "") ? cmd_desc : cmd_id

                matched_idx := 0
                ; 优先按 command + desc 精确匹配未使用的原始项
                for i, orig in orig_cmds {
                    if (matched_orig.Has(i))
                        continue
                    if (orig.Has("command") && orig["command"] == cmd_id && (orig.Has("desc") ? orig["desc"] : "") == cmd_desc) {
                        matched_idx := i
                        break
                    }
                }
                ; 若没有，退而按 command 匹配未使用的原始项
                if (matched_idx == 0 && cmd_id != "") {
                    for i, orig in orig_cmds {
                        if (matched_orig.Has(i))
                            continue
                        if (orig.Has("command") && orig["command"] == cmd_id) {
                            matched_idx := i
                            break
                        }
                    }
                }

                if (matched_idx == 0) {
                    wb_diffs.Push("  + 新增: " title)
                } else {
                    matched_orig[matched_idx] := true
                    orig_cmd := orig_cmds[matched_idx]
                    if (JSON.stringify(cmd) != JSON.stringify(orig_cmd)) {
                        wb_diffs.Push("  * 修改: " title)
                    }
                }
            }

            for i, orig in orig_cmds {
                if (!matched_orig.Has(i)) {
                    title := orig.Has("desc") && orig["desc"] != "" ? orig["desc"] : (orig.Has("command") ? orig["command"] : "未知")
                    wb_diffs.Push("  - 删除: " title)
                }
            }

            if (wb_diffs.Length > 0) {
                diffs.Push("【工作台: " wb_name "】")
                diffs.Push(wb_diffs*)
            }
        }

        for wb, cmds in orig_obj {
            if !curr_obj.Has(wb) {
                wb_name := AppSettings.GetWbName(wb)
                diffs.Push("【工作台: " wb_name "】")
                diffs.Push("  - 整个工作台被移除")
            }
        }

        if (diffs.Length == 0)
            return "检测到深层属性变更，无命令级差异。"

        summary := ""
        count := 0
        for item in diffs {
            if (count >= 15) {
                summary .= "  ... 以及其他未显示的修改`n"
                break
            }
            summary .= item "`n"
            count++
        }
        return Trim(summary, "`n")
    }

    validate_no_duplicates(curr_obj) {
        owner_opt := "Icon! 16" . (SettingsController.instance && SettingsController.instance.is_valid() ? " Owner" . SettingsController.instance.view.Hwnd : "")
        for wb, cmdArray in curr_obj {
            wb_name := AppSettings.GetWbName(wb)
            used_aliases := Map()
            used_hotkeys := Map()
            for idx, cmd in cmdArray {
                title := (cmd.Has("desc") && cmd["desc"] != "") ? cmd["desc"] : (cmd.Has("command") ? cmd["command"] : "未知命令")
                if (cmd.Has("aliases")) {
                    for al in cmd["aliases"] {
                        al_clean := Trim(al)
                        if (al_clean == "")
                            continue
                        al_lower := StrLower(al_clean)
                        if (used_aliases.Has(al_lower)) {
                            prev_title := used_aliases[al_lower]
                            MsgBox("在工作台「" . wb_name . "」内发现重复别名！`n`n别名：「" . al_clean . "」`n冲突命令 1：「" . prev_title . "」`n冲突命令 2：「" . title . "」`n`n同一个工作台内的别名不允许重复，请修改为唯一别名后再保存。", "用户别名已存在", owner_opt)
                            return false
                        }
                        used_aliases[al_lower] := title
                    }
                }
                if (cmd.Has("hotkeys")) {
                    for hk in cmd["hotkeys"] {
                        hk_clean := Trim(hk)
                        if (hk_clean == "")
                            continue
                        hk_norm := normalize_hotkey_for_cmp(hk_clean)
                        if (used_hotkeys.Has(hk_norm)) {
                            prev_title := used_hotkeys[hk_norm]
                            MsgBox("在工作台「" . wb_name . "」内发现重复快捷键！`n`n快捷键：「" . format_hotkey_for_display(hk_clean) . "」`n冲突命令 1：「" . prev_title . "」`n冲突命令 2：「" . title . "」`n`n同一个工作台内的快捷键不允许重复，请修改为唯一快捷键后再保存。", "快捷键已存在", owner_opt)
                            return false
                        }
                        used_hotkeys[hk_norm] := title
                    }
                }
            }
        }
        return true
    }

    flush_commands_json(curr_obj) {
        if (!this.validate_no_duplicates(curr_obj)) {
            return false
        }
        AppSettings.commands_obj := curr_obj
        try {
            AppSettings.FlushCommands()
            return true
        } catch Error as e {
            owner_opt := "16" . (SettingsController.instance && SettingsController.instance.is_valid() ? " Owner" . SettingsController.instance.view.Hwnd : "")
            MsgBox("写入 JSON 文件失败: " e.Message, "错误", owner_opt)
            return false
        }
    }

    save_bifrost_params(moduleName, factorySymbol) {
        prev_module := AppSettings.CATIA_Bifrost_Module
        prev_symbol := AppSettings.CATIA_Bifrost_Symbol
        try {
            mod_clean := Trim(String(moduleName))
            sym_clean := Trim(String(factorySymbol))
            AppSettings.SaveConfigPatch("CATIAEngine", Map("BifrostModule", mod_clean, "BifrostSymbol", sym_clean))
            AppSettings.CATIA_Bifrost_Module := mod_clean
            AppSettings.CATIA_Bifrost_Symbol := sym_clean
            CATIAConnector.configure(mod_clean, sym_clean)
            return true
        } catch Error as e {
            AppSettings.CATIA_Bifrost_Module := prev_module
            AppSettings.CATIA_Bifrost_Symbol := prev_symbol
            owner_opt := "16" . (SettingsController.instance && SettingsController.instance.is_valid() ? " Owner" . SettingsController.instance.view.Hwnd : "")
            MsgBox("保存 Bifrost 参数失败: " e.Message, "错误", owner_opt)
            return false
        }
    }

    parse_import_file(filepath) {
        content := FileRead(filepath, "UTF-8")
        if (!InStr(content, "Workshop Exposition") || InStr(content, Chr(0xFFFD))) {
            content := FileRead(filepath, "CP0")
            if !InStr(content, "Workshop Exposition") {
                throw Error("所选文件非有效的 Workshop Exposition 导出文件！")
            }
        }

        parsed_commands := Map()
        wb_id := ""
        current_title := ""

        loop parse content, "`n", "`r" {
            line := Trim(A_LoopField)
            if RegExMatch(line, "^Workshop Exposition of\s+(.+)$", &match) {
                if (wb_id == "")
                    wb_id := Trim(match[1])
            } else if RegExMatch(line, "^Title=\s*(.+)$", &match) {
                current_title := Trim(match[1])
            } else if RegExMatch(line, "^Id\s*=\s*(.+)$", &match) {
                if (current_title != "") {
                    parsed_commands[Trim(match[1])] := current_title
                    current_title := ""
                }
            }
        }

        this.parsed_import_data := parsed_commands
        this.parsed_import_wb_id := wb_id
        return { data: parsed_commands, wb_id: wb_id }
    }

    calculate_import_diff(target_wb) {
        parsed_commands := this.parsed_import_data
        if (!parsed_commands || parsed_commands.Count == 0) {
            this.import_items := []
            return []
        }

        local_array := AppSettings.commands_obj.Has(target_wb) ? AppSettings.commands_obj[target_wb] : []

        local_by_id := Map()
        local_by_title := Map()
        for cmd in local_array {
            is_composite := ((Type(cmd) == "Map" ? cmd.Has("args") : HasProp(cmd, "args")) && (Type(cmd) == "Map" ? cmd["args"] : cmd.args).Length > 0)
                || ((Type(cmd) == "Map" ? cmd.Has("callback") : HasProp(cmd, "callback")) && (Type(cmd) == "Map" ? cmd["callback"] : cmd.callback) != "")

            cmd_id := (Type(cmd) == "Map") ? (cmd.Has("command") ? cmd["command"] : "") : (HasProp(cmd, "command") ? cmd.command : "")
            desc := (Type(cmd) == "Map") ? (cmd.Has("desc") ? cmd["desc"] : "") : (HasProp(cmd, "desc") ? cmd.desc : "")

            ; 只有纯原生命令（无 args 且无 callback）才作为导入 ID 比较映射的目标，防止复合命令被标准 ID 导入逻辑误覆盖
            if (cmd_id != "" && !is_composite) {
                if !local_by_id.Has(cmd_id)
                    local_by_id[cmd_id] := cmd
            }
            if (desc != "" && !is_composite) {
                if !local_by_title.Has(desc)
                    local_by_title[desc] := cmd
            }
        }

        import_items := []
        matched_local_ids := Map()

        for id, title in parsed_commands {
            if local_by_id.Has(id) {
                local_desc := (local_by_id[id].Has("desc") && local_by_id[id]["desc"] != "") ? local_by_id[id]["desc"] : local_by_id[id]["command"]
                if (local_desc == title) {
                    import_items.Push({ title: title, local_id: id, action: "=", imported_id: id })
                } else {
                    import_items.Push({ title: title, local_id: local_by_id[id]["command"], action: "T", imported_id: id })
                }
                matched_local_ids[id] := true
            } else if local_by_title.Has(title) {
                old_id := local_by_title[title]["command"]
                import_items.Push({ title: title, local_id: old_id, action: "C", imported_id: id })
                matched_local_ids[old_id] := true
            } else {
                import_items.Push({ title: title, local_id: "", action: "+", imported_id: id })
            }
        }


        this.import_items := import_items
        return import_items
    }
}


class SettingsView extends Gui {
    __New() {
        super.__New("-Resize -MaximizeBox", "UCLC 配置管理")
        UIFont.Apply(this)

        this.tabs := this.Add("Tab3", "x10 y10 w530 h460", ["命令", "集成", "常规", "高级"])

        ; =============== 第一页: 命令配置 ===============
        this.tabs.UseTab(1)

        ; ====================
        ; 左侧：命令树与导入
        ; ====================
        this.tv_alias := this.Add("TreeView", "x20 y45 w190 h330")
        this.Btn_OpenCmdLib := this.Add("Button", "x20 y380 w190 h28", "导入命令ID")
        this.Btn_OpenCmdLib.ToolTip := "从本地文件批量导入新的命令"

        ; ====================
        ; 右侧上：全局检索区
        ; ====================
        this.Add("Text", "x235 y43 w60 h20", "工作台:")
        this.ddl_workbench := this.Add("DropDownList", "x295 y40 w195 Choose1", ["全部工作台"])
        this.ddl_workbench.ToolTip := "按所属工作台过滤左侧命令列表"

        this.Txt_Search := this.Add("Text", "x235 y73 w60 h20", "搜　索:")
        this.edit_search := this.Add("Edit", "x295 y72 w195")
        this.edit_search.ToolTip := "支持拼音首字母模糊匹配"

        ; 分割线
        this.Add("Text", "x230 y100 w270 h1 0x10")

        ; ====================
        ; 右侧下：详情编辑区
        ; ====================
        this.Add("Text", "x230 y113 w270 h20 c0055AA", "■ 命令详细属性")

        this.tabs.UseTab(1)
        this.Txt_Cat := this.Add("Text", "x235 y139 w60 h20 Hidden", "所属模块:")
        this.Txt_CatVal := this.Add("Text", "x295 y139 w195 h20 cBlue Hidden", "")

        this.Txt_Desc := this.Add("Text", "x235 y169 w60 h20 Hidden", "功能描述:")
        this.Txt_Desc.ToolTip := "显示该命令的具体功能说明"
        this.edit_desc := this.Add("Edit", "x295 y168 w195 Hidden ReadOnly", "")
        this.edit_desc.ToolTip := "显示该命令的具体功能说明"

        this.Txt_Cmd := this.Add("Text", "x235 y199 w60 h20 Hidden", "执行指令:")
        this.Txt_Cmd.ToolTip := "底层 CATIA 命令标识符，通常自动导入生成，无需手动修改"
        this.Edit_Cmd := this.Add("Edit", "x295 y198 w195 Hidden ReadOnly", "")
        this.Edit_Cmd.ToolTip := "底层 CATIA 命令标识符，通常自动导入生成，无需手动修改"

        this.Txt_Alias := this.Add("Text", "x235 y229 w60 h20 Hidden", "触发别名:")
        this.Txt_Alias.ToolTip := "在 CATIA 绘图区内直接输入这些字母即可快速触发该命令"

        this.alias_pool := []
        loop 10 {
            e := this.Add("Edit", "x295 y0 w135 Hidden Uppercase", "")
            btn_add := this.Add("Button", "x440 y0 w24 h24 Hidden", "+")
            btn_del := this.Add("Button", "x466 y0 w24 h24 Hidden", "-")
            this.alias_pool.Push({ e: e, add: btn_add, del: btn_del })
        }

        this.Txt_Hotkey := this.Add("Text", "x235 y0 w60 h20 Hidden", "绑定热键:")
        this.Txt_Hotkey.ToolTip := "绑定全局键盘快捷键（例如：Ctrl+Shift+A），按下即触发"
        this.hotkey_pool := []
        loop 10 {
            e := this.Add("Edit", "x295 y0 w135 Hidden", "")
            SendMessage(0x1501, 1, StrPtr("直接按键录入"), e.Hwnd)
            btn_add := this.Add("Button", "x440 y0 w24 h24 Hidden", "+")
            btn_del := this.Add("Button", "x466 y0 w24 h24 Hidden", "-")
            this.hotkey_pool.Push({ e: e, add: btn_add, del: btn_del })
        }

        this.Btn_Revert := this.Add("Button", "x215 y380 w78 h28 Hidden Disabled", "撤销")
        this.Btn_Revert.ToolTip := "撤销当前命令修改"
        this.Btn_RevertAll := this.Add("Button", "x299 y380 w82 h28 Hidden Disabled", "撤销全部")
        this.Btn_RevertAll.ToolTip := "撤销全部未保存的命令修改"
        this.btn_save := this.Add("Button", "x387 y380 w130 h28 Disabled", "保存全部命令修改")
        this.btn_save.ToolTip := "保存全局所有修改"
        this.SB := this.Add("StatusBar")
        version_str := AppSettings.Version
        ; 动态计算分段位置（收紧字宽：英文约 6.5px，加上 15px 边距）
        part1_width := 550 - (StrLen(RegExReplace(version_str, "[^\x00-\xff]", "xx")) * 7.5 + 20)
        this.SB.SetParts(part1_width)
        this.SB.SetText(version_str, 2)

        ; =============== 第二页: 集成 (Integration) ===============
        this.tabs.UseTab(2)

        ; ====================
        ; 左侧：集成分类列表
        ; ====================
        this.lb_integration := this.Add("ListBox", "x20 y45 w180 h330 Choose1", ["1. CATIA 中键增强", "2. 输入法自动切换", "3. Everything 快速呼出", "4. 系统快捷键", "5. CATIA 通信接口", "6. HUD", "7. 扩展 / Actions"])
        this.lb_integration.ToolTip := "点击左侧类别，右侧切换显示对应的配置面板"
        ; 增大列表项行高（LB_SETITEMHEIGHT），避免中文与英文混排时行距过紧
        SendMessage(0x01A0, 0, 19, this.lb_integration.Hwnd)

        ; ====================
        ; 右侧上：分类标题与分割线
        ; ====================
        this.lbl_intTitle := this.Add("Text", "x220 y45 w300 h20 c0055AA", "■ CATIA 中键增强设置")
        UIFont.Apply(this.lbl_intTitle, "s9 w700")
        this.Add("Text", "x220 y67 w300 h1 0x10")

        ; ====================
        ; 右侧下：分类动态设置面板
        ; ====================
        this.int_panes := [[], [], [], [], [], [], []]

        ; [1] CATIA 面板
        c1_chk := this.Chk_CatiaMButton := this.Add("Checkbox", "x225 y82 h20", "中键功能增强")
        c1_chk.ToolTip := "在 CATIA 弹窗中：Alt + 中键 = 确认，Shift + 中键 = 预览"
        c1_desc := this.Add("Text", "x225 y116 w290 h72 c666666", "说明：增强 CATIA 弹窗中的鼠标中键组合快捷键：`n`n• Alt ＋ 中键 ＝ 确认 (OK)`n• Shift ＋ 中键 ＝ 预览 (Preview)")
        this.int_panes[1].Push(c1_chk, c1_desc)

        ; [2] 输入法自动切换面板
        c2_chk := this.Chk_AutoIME := this.Add("Checkbox", "x225 y82 h20", "输入法自动切换")
        c2_chk.ToolTip := "保持英文状态可避免在使用命令别名时误触中文输入法"
        c2_btn := this.Btn_ManageIME := this.Add("Button", "x355 y80 w80 h24", "配置")
        c2_desc := this.Add("Text", "x225 y116 w290 h56 c666666", "说明：切换至设定的 CAD/建模软件（如 CATIA、SolidWorks）时，自动切换为英文输入法，避免输入命令时被拼音打断。")
        this.int_panes[2].Push(c2_chk, c2_btn, c2_desc)

        ; [3] Everything 快速呼出面板
        c3_chk := this.Chk_Everything := this.Add("Checkbox", "x225 y82 h20", "Everything 快速呼出")
        c3_chk.ToolTip := "双击右 Ctrl 键或按下设定快捷键唤起 Everything"
        c3_lbl := this.Txt_EverythingPath := this.Add("Text", "x225 y116 w290 h20", "Everything.exe 可执行文件路径:")
        c3_edit := this.Edit_EverythingPath := this.Add("Edit", "x225 y138 w255 h24", "")
        c3_btn := this.Btn_BrowseEverything := this.Add("Button", "x485 y138 w35 h24", "...")
        c3_btn.ToolTip := "选择 Everything.exe 所在路径"
        c3_lbl2 := this.Txt_EverythingHotkey := this.Add("Text", "x225 y174 w150 h20", "显示窗口快捷键 (热键):")
        c3_hkedit := this.Edit_EverythingHotkey := this.Add("Edit", "x380 y171 w140 h24", "")
        c3_desc := this.Add("Text", "x225 y206 w290 h112 c666666", "说明：支持双击【右 Ctrl】或按设定的热键唤起 Everything。`n`n提示：可直接在上方编辑框录入或修改热键（自动保存），双击标签可清空；请确保与 Everything「选项」->「键盘」->「显示窗口」中的热键保持一致。")
        this.int_panes[3].Push(c3_chk, c3_lbl, c3_edit, c3_btn, c3_lbl2, c3_hkedit, c3_desc)

        ; [4] 系统快捷键面板
        c4_chk1 := this.Chk_Volume := this.Add("Checkbox", "x225 y82 h20", "音量快速调节")
        c4_chk1.ToolTip := "按住 右Alt 键并滚动鼠标滚轮调节音量，点击鼠标中键静音"
        c4_desc1 := this.Add("Text", "x240 y108 w275 h40 c666666", "• 按住【右Alt】＋ 鼠标滚轮：上下调节系统音量`n• 点击【鼠标滚轮（中键）】：一键静音/解除静音")
        c4_div := this.Add("Text", "x225 y156 w290 h1 0x10")
        c4_chk2 := this.Chk_Calc := this.Add("Checkbox", "x225 y172 h20", "打开计算器")
        c4_chk2.ToolTip := "快捷唤起系统自带计算器，多次按下可在前后台间捞起窗口"
        c4_edit := this.Edit_CalcHotkey := this.Add("Edit", "x315 y169 w140 h24", "")
        c4_edit.ToolTip := "鼠标点进热键录入框里，直接按下你想绑定的快捷键组合"
        SendMessage(0x1501, 1, StrPtr("点击录入热键"), c4_edit.Hwnd)
        c4_desc2 := this.Add("Text", "x225 y206 w290 h40 c666666", "说明：录入组合快捷键（如 Win + C）。按下即可快速呼出或隐藏系统计算器，方便切换使用。")
        this.int_panes[4].Push(c4_chk1, c4_desc1, c4_div, c4_chk2, c4_edit, c4_desc2)

        ; [5] CATIA 通信接口面板（3 个 Radio 必须连续创建以满足 Win32 WS_GROUP 互斥规则）
        c5_radLegacy := this.Rad_CatiaLegacy := this.Add("Radio", "x225 y78 w290 h20 Group", "- AHK / Power-Input 窗口通道")
        c5_radStdCom := this.Rad_CatiaStdCOM := this.Add("Radio", "x225 y134 w290 h20", "- COM 接口（标准单实例）")
        c5_radBifrost := this.Rad_CatiaBifrost := this.Add("Radio", "x225 y208 w290 h20", "- Bifrost（多实例）")

        c5_desc1 := this.Add("Text", "x243 y98 w272 h34 c666666", "兼容模式：通过 Power-Input 与 空格键 执行命令。")
        c5_desc2 := this.Add("Text", "x243 y154 w272 h51 c666666", "直连系统 ROT 标准 COM 接口；受系统机制限制仅可控制首个注册的 CATIA 实例，其余自动降级 Power-Input。")
        c5_desc3 := this.Add("Text", "x243 y228 w272 h51 c666666", "由 Bifrost STA 桥接引擎驱动，穿透 ROT 单实例限制：多开按 PID 精准隔离连接，直调原生接口、零闪框不依赖 GUI；")
        c5_div1 := this.Add("Text", "x225 y283 w290 h1 0x10")
        c5_chkWb := this.Chk_CatiaComWb := this.Add("Checkbox", "x225 y289 w300 h20", "优先通过 COM 自动识别工作台（无需工具栏吸附）")
        c5_chkWb.ToolTip := "COM 模式下优先调用 app.GetWorkbenchId() 识别当前工作台，无需工作台工具栏保持吸附；Bifrost 模式强制启用。"
        c5_div2 := this.Add("Text", "x225 y313 w290 h1 0x10")
        c5_status := this.Txt_CatiaComStatus := this.Add("Text", "x225 y319 w290 h34 c666666", "接口状态：待检测")
        c5_btnCfg := this.Btn_ConfigBifrost := this.Add("Button", "x325 y359 w92 h26", "配置参数...")
        c5_btnCfg.ToolTip := "手动配置 Bifrost 连接所需的目标模块名与工厂符号名"
        c5_btnTest := this.Btn_TestCatiaCom := this.Add("Button", "x425 y359 w92 h26", "测试连接")
        c5_btnTest.ToolTip := "检测当前运行中的 CATIA 实例并验证所选通信接口状态"
        this.int_panes[5].Push(c5_radLegacy, c5_radStdCom, c5_radBifrost, c5_desc1, c5_desc2, c5_desc3, c5_div1, c5_chkWb, c5_div2, c5_status, c5_btnCfg, c5_btnTest)

        ; [6] HUD 面板
        c6_chk := this.Chk_HudEnabled := this.Add("Checkbox", "x225 y82 w290 h20", "启用 HUD（仅 Bifrost 模式生效）")
        c6_desc := this.Txt_HudDesc := this.Add("Text", "x243 y104 w272 h34 c666666", "仅在 Bifrost 多实例模式下接管命令输入并显示光标 HUD；关闭后回退 Power-Input 与 ToolTip。")
        c6_div := this.Add("Text", "x225 y144 w290 h1 0x10")
        c6_lblDock := this.Add("Text", "x225 y156 w65 h20", "显示位置:")
        c6_ddlDock := this.Ddl_HudDockMode := this.Add("DropDownList", "x295 y152 w220 Choose1", ["光标跟随", "底部"])
        c6_lblFont := this.Add("Text", "x225 y188 w58 h20", "字体大小:")
        c6_editFont := this.Edit_HudFontSize := this.Add("Edit", "x285 y184 w50 h24 Number", "")
        c6_updown := this.Add("UpDown", "Range10-18")
        c6_lblPt := this.Add("Text", "x339 y188 w18 h20 c666666", "pt")
        c6_lblHint := this.Add("Text", "x368 y188 w38 h20", "渲染:")
        c6_ddlHint := this.Ddl_HudTextHint := this.Add("DropDownList", "x408 y184 w107 Choose1", ["抗锯齿", "无抗锯齿"])
        c6_div2 := this.Add("Text", "x225 y220 w290 h1 0x10")
        ; 透明度区块：单字独立 Text 控件像素级分散对齐（首字 x225，末字 x279，冒号 x295）
        c6_in1 := this.Add("Text", "x225 y238 w14 h20", "输")
        c6_in2 := this.Add("Text", "x252 y238 w14 h20", "入")
        c6_in3 := this.Add("Text", "x279 y238 w14 h20", "框")
        c6_inCol := this.Add("Text", "x295 y238 w8 h20", ":")
        c6_sldInput := this.Slider_HudInputTransparency := this.Add("Slider", "x305 y233 w170 h26 Range0-255 AltSubmit ToolTip")
        c6_txtInput := this.Txt_HudInputTransparencyVal := this.Add("Edit", "x480 y236 w35 h20 Number Limit3 -E0x200 -Border BackgroundFFFFFF c666666", String(AppSettings.HUD_InputTransparency))
        c6_txtInput.ToolTip := "点击直接输入 0~255 精确透明度值"
        c6_li1 := this.Add("Text", "x225 y270 w14 h20", "列")
        c6_li2 := this.Add("Text", "x279 y270 w14 h20", "表")
        c6_liCol := this.Add("Text", "x295 y270 w8 h20", ":")
        c6_sldList := this.Slider_HudListTransparency := this.Add("Slider", "x305 y265 w170 h26 Range0-255 AltSubmit ToolTip")
        c6_txtList := this.Txt_HudListTransparencyVal := this.Add("Edit", "x480 y268 w35 h20 Number Limit3 -E0x200 -Border BackgroundFFFFFF c666666", String(AppSettings.HUD_ListTransparency))
        c6_txtList.ToolTip := "点击直接输入 0~255 精确透明度值"
        c6_hv1 := this.Add("Text", "x225 y302 w14 h20", "鼠")
        c6_hv2 := this.Add("Text", "x243 y302 w14 h20", "标")
        c6_hv3 := this.Add("Text", "x261 y302 w14 h20", "悬")
        c6_hv4 := this.Add("Text", "x279 y302 w14 h20", "浮")
        c6_hvCol := this.Add("Text", "x295 y302 w8 h20", ":")
        c6_sldHover := this.Slider_HudHoverTransparency := this.Add("Slider", "x305 y297 w170 h26 Range0-255 AltSubmit ToolTip")
        c6_txtHover := this.Txt_HudHoverTransparencyVal := this.Add("Edit", "x480 y300 w35 h20 Number Limit3 -E0x200 -Border BackgroundFFFFFF c666666", String(AppSettings.HUD_HoverTransparency))
        c6_txtHover.ToolTip := "点击直接输入 0~255 精确透明度值（不可高于输入框与列表的最小值）"
        c6_scope := this.Txt_HudTransparencyScope := this.Add("Text", "x225 y330 w290 h20 c666666", "当前编辑：光标跟随透明度")
        c6_inactive := this.Txt_HudInactiveTip := this.Add("Text", "x225 y352 w290 h36 c888888", "提示：HUD 仅在同时开启「启用 HUD」开关且通信接口为 Bifrost 时生效。")
        this.int_panes[6].Push(
            c6_chk, c6_desc, c6_div, c6_lblDock, c6_ddlDock, c6_lblFont, c6_editFont, c6_updown, c6_lblPt,
            c6_lblHint, c6_ddlHint, c6_div2,
            c6_in1, c6_in2, c6_in3, c6_inCol, c6_sldInput, c6_txtInput,
            c6_li1, c6_li2, c6_liCol, c6_sldList, c6_txtList,
            c6_hv1, c6_hv2, c6_hv3, c6_hv4, c6_hvCol, c6_sldHover, c6_txtHover,
            c6_scope, c6_inactive
        )

        ; [7] 扩展 / Actions 面板（仅官方源码内静态注册的内置 Action）
        c7_desc := this.Add("Text", "x225 y78 w290 h34 c666666", "管理官方内置扩展（启停即时写入 config.json 并同步常驻服务）。")
        c7_lv := this.Lv_Actions := this.Add("ListView", "x225 y116 w290 h172 Grid -Multi", ["名称", "类型", "状态", "ID"])
        c7_lv.ModifyCol(1, 128)
        c7_lv.ModifyCol(2, 54)
        c7_lv.ModifyCol(3, 62)
        c7_lv.ModifyCol(4, 0)
        c7_btnToggle := this.Btn_ToggleAction := this.Add("Button", "x225 y296 w88 h26", "启用/禁用")
        c7_btnCfg := this.Btn_ConfigAction := this.Add("Button", "x321 y296 w88 h26", "配置...")
        c7_btnRefresh := this.Btn_RefreshActions := this.Add("Button", "x417 y296 w98 h26", "刷新状态")
        c7_hint := this.Txt_ActionHint := this.Add("Text", "x225 y330 w290 h51 c666666", "选中一项查看说明、依赖与运行状态。")
        this.int_panes[7].Push(c7_desc, c7_lv, c7_btnToggle, c7_btnCfg, c7_btnRefresh, c7_hint)

        this.SwitchIntegrationPane(1)

        ; =============== 第三页: 常规 (General) ===============
        this.tabs.UseTab(3)
        this.Add("GroupBox", "x20 y40 w510 h70", "启动选项")
        this.Chk_Startup := this.Add("Checkbox", "x40 y66 h20", "跟随系统启动")
        this.Chk_DesktopShortcut := this.Add("Checkbox", "x220 y66 h20", "桌面快捷方式")
        this.Chk_DesktopShortcut.Value := AppSettings.DesktopShortcut_Enabled

        this.Add("GroupBox", "x20 y125 w510 h115", "个人配置")
        this.Add("Text", "x40 y153 w65 h20", "存储路径:")
        this.Edit_ConfigDir := this.Add("Edit", "x105 y150 w270 h24 ReadOnly", AppSettings.ConfigDir)
        this.Edit_ConfigDir.ToolTip := "  配置文件的存放路径（只读），点击【选择...】或【恢复默认】切换目录"
        this.Btn_BrowseConfigDir := this.Add("Button", "x382 y149 w62 h26", "选择...")
        this.Btn_ResetConfigDir := this.Add("Button", "x449 y149 w66 h26", "恢复默认")
        this.Btn_ImportConfig := this.Add("Button", "x40 y192 w140 h26", "导入备份配置")
        this.Btn_ExportConfig := this.Add("Button", "x190 y192 w140 h26", "导出备份配置")

        this.Add("GroupBox", "x20 y255 w510 h85", "软件更新")
        this.Chk_Updater := this.Add("Checkbox", "x40 y280 h20", "启用自动检查更新")
        this.Add("Text", "x220 y282 w65 h20", "更新分支:")
        choose_idx := (AppSettings.Updater_Channel == "Preview") ? 2 : 1
        this.Ddl_UpdaterChannel := this.Add("DropDownList", "x285 y279 w150 Choose" . choose_idx, ["稳定版", "预览版"])
        this.Btn_CheckUpdate := this.Add("Button", "x440 y278 w65 h26", "检查更新")
        avail_ver := ""
        try avail_ver := StateManager.Get("AvailableUpdateVersion", "")
        has_notice := (AppSettings.Updater_Enabled && avail_ver != "")
        is_preview := (StateManager.Get("LatestIsPreview", "0") == "1")
        ver_tag := is_preview ? " [预览版]" : " [稳定版]"
        this.Lbl_UpdateNotice := this.Add("Text", "x40 y311 w340 h20 cRed w700" . (has_notice ? "" : " Hidden"), has_notice ? "发现新版本 " avail_ver ver_tag "！" : "")
        this.Link_ViewUpdate := this.Add("Link", "x390 y311 w130 h20" . (has_notice ? "" : " Hidden"), '<a id="view_update">查看更新内容</a>')


        ; =============== 第四页: 高级 (Advanced) ===============
        this.tabs.UseTab(4)

        this.Add("GroupBox", "x20 y40 w510 h70", "CATIA 窗口识别管理")
        this.Btn_ManageVector := this.Add("Button", "x35 y65 w160 h30", "管理已标记的窗口...")
        this.Btn_ManageVector.OnEvent("Click", (*) => ShowKnowledgeManagerGUI(this))

        this.Btn_ManualMark := this.Add("Button", "x215 y65 w160 h30", "手动标记窗口...")
        this.Btn_ManualMark.OnEvent("Click", (*) => ShowManualMarkGUI(this))

        this.Add("GroupBox", "x20 y120 w510 h110", "调试与运行诊断")
        this.Chk_Debug := this.Add("Checkbox", "x35 y145 h20 +Disabled", "开启详细 Debug 调试日志")
        this.Chk_Debug.ToolTip := "警告：仅在排查软件 Bug 时开启，日常使用请务必关闭以防产生大量冗余日志文件"


        ; =============== (原第三页工作台命令库已重构成弹窗) ===============
    }

    clear_detail_pane() {
        this.Txt_Cat.Opt("Hidden")
        this.Txt_CatVal.Opt("Hidden")
        this.Txt_Desc.Opt("Hidden")
        this.edit_desc.Opt("Hidden")
        this.Txt_Cmd.Opt("Hidden")
        this.Edit_Cmd.Opt("Hidden")
        this.Txt_Alias.Opt("Hidden")

        for p in this.alias_pool {
            p.e.Opt("Hidden")
            p.add.Opt("Hidden")
            p.del.Opt("Hidden")
        }

        this.Txt_Hotkey.Opt("Hidden")
        for p in this.hotkey_pool {
            p.e.Opt("Hidden")
            p.add.Opt("Hidden")
            p.del.Opt("Hidden")
        }

        this.Btn_Revert.Opt("Hidden")
    }

    render_detail_panel(wb_name, cmd) {
        this.Txt_CatVal.Value := wb_name
        this.edit_desc.Value := cmd.Has("desc") ? cmd["desc"] : ""
        this.Edit_Cmd.Value := cmd.Has("command") ? cmd["command"] : ""

        this.Txt_Cat.Opt("-Hidden")
        this.Txt_CatVal.Opt("-Hidden")
        this.Txt_Desc.Opt("-Hidden")
        this.edit_desc.Opt("-Hidden")
        this.Txt_Cmd.Opt("-Hidden")
        this.Edit_Cmd.Opt("-Hidden")
        this.Txt_Alias.Opt("-Hidden")

        cur_y := 228
        aliases := (cmd.Has("aliases") && cmd["aliases"].Length > 0) ? cmd["aliases"] : [""]
        alias_edits := []

        ; 限制别名最多 3 个
        for idx, al in aliases {
            if (idx > 3)
                break
            p := this.alias_pool[idx]
            p.e.Value := al
            p.e.Move(295, cur_y, 135, 23)
            p.add.Move(440, cur_y, 24, 23)
            p.del.Move(466, cur_y, 24, 23)

            p.e.Opt("-Hidden")
            p.add.Opt("-Hidden")
            p.del.Opt("-Hidden")

            ; 达到 3 个别名上限时禁用 ➕ 按钮
            p.add.Opt((Trim(al) != "" && aliases.Length < 3) ? "-Disabled" : "+Disabled")
            p.del.Opt((aliases.Length > 1) ? "-Disabled" : "+Disabled")
            alias_edits.Push(p.e)
            cur_y += 26
        }

        cur_y += 2
        this.Txt_Hotkey.Move(, cur_y + 2)
        this.Txt_Hotkey.Opt("-Hidden")

        hotkeys := (cmd.Has("hotkeys") && cmd["hotkeys"].Length > 0) ? cmd["hotkeys"] : [""]
        hotkey_edits := []

        ; 限制快捷键最多 2 个
        for idx, hk in hotkeys {
            if (idx > 2)
                break
            p := this.hotkey_pool[idx]
            try p.e.Value := format_hotkey_for_display(hk)
            catch
                p.e.Value := ""
            p.e.Move(295, cur_y, 135, 23)
            p.add.Move(440, cur_y, 24, 23)
            p.del.Move(466, cur_y, 24, 23)

            p.e.Opt("-Hidden")
            p.add.Opt("-Hidden")
            p.del.Opt("-Hidden")

            ; 达到 2 个快捷键上限时禁用 ➕ 按钮
            p.add.Opt((Trim(hk) != "" && hotkeys.Length < 2) ? "-Disabled" : "+Disabled")
            p.del.Opt((hotkeys.Length > 1) ? "-Disabled" : "+Disabled")
            hotkey_edits.Push(p.e)
            cur_y += 26
        }

        ; 像素级绝对水平对齐左侧【导入命令ID】按钮 (y=380, h28)
        this.Btn_Revert.Move(215, 380)
        this.Btn_RevertAll.Move(299, 380)
        this.btn_save.Move(387, 380)
        this.Btn_Revert.Opt("-Hidden")

        return { alias_edits: alias_edits, hotkey_edits: hotkey_edits }
    }

    SwitchIntegrationPane(idx) {
        titles := ["■ CATIA 中键增强设置", "■ 输入法自动化控制", "■ Everything 快速呼出", "■ 系统级全局快捷键", "■ CATIA 通信接口设置", "■ HUD 设置", "■ 扩展 / Actions 管理"]
        if (idx >= 1 && idx <= titles.Length)
            this.lbl_intTitle.Text := titles[idx]
        for i, pane in this.int_panes {
            for ctrl in pane {
                ctrl.Visible := (i == idx)
            }
        }
    }
}


class SettingsController {
    static instance := ""

    __New(model, view) {
        this.model := model
        this.view := view
        this._loading_settings := false
        this._hud_ui_loading := false
        this._hud_transparency_syncing := false
        this._hud_preview_hover := false
        this._hud_editing_mode := "cursor"
        this._hud_drafts := { cursor: { input: 127, list: 242, hover: 0 }, bottom: { input: 90, list: 200, hover: 10 } }
        this._hud_saved_state := ""
        this._hud_save_timer_fn := ObjBindMethod(this, "_FlushHudConfig")
        this._everything_path_timer_fn := ObjBindMethod(this, "_FlushEverythingPath")
        this._hover_slider_cb := 0
        this._hover_slider_hwnd := 0
        this._initialized_shown := false
        this._pending_move_origins := Map()
        this.BindEvents()

        this.tv_map := Map()
        this.alias_edits := []
        this.hotkey_edits := []
    }

    is_valid() {
        try return this.HasProp("view") && this.view && WinExist(this.view.Hwnd) != 0
        catch
            return false
    }

    show() {
        if (this.HasProp("_initialized_shown") && this._initialized_shown && this.is_valid()) {
            this.view.Show("w550 h440")
            try WinActivate(this.view.Hwnd)
            return
        }

        this.model.init()
        this.LoadGeneralSettings()
        this.load_command_tree()
        if (!this.HasProp("OnLButtonDownBound") || !this.OnLButtonDownBound) {
            this.OnLButtonDownBound := ObjBindMethod(this, "on_lbutton_down")
            OnMessage(0x0201, this.OnLButtonDownBound)
        }
        if (!this.HasProp("OnKeyDownBound") || !this.OnKeyDownBound) {
            this.OnKeyDownBound := ObjBindMethod(this, "OnKeyDown")
            OnMessage(0x0100, this.OnKeyDownBound)
        }

        tips_file := A_ScriptDir "\data\tips.json"
        if FileExist(tips_file) {
            try {
                tips_array := JSON.parse(FileRead(tips_file, "UTF-8"))
                if (tips_array.Length > 0)
                    this.view.SB.SetText(" " . tips_array[Random(1, tips_array.Length)])
            }
        }

        this.view.Show("w550 h440")
        this._initialized_shown := true
    }

    OnKeyDown(wParam, lParam, msg, hwnd) {
        if (wParam == 0x0D && this.is_valid()) {
            if (hwnd == this.view.Edit_HudFontSize.Hwnd) {
                this.OnHudFontSizeCommit()
                return 0
            }
            if (hwnd == this.view.Txt_HudInputTransparencyVal.Hwnd) {
                this.OnHudTransparencyEditCommit("input")
                return 0
            }
            if (hwnd == this.view.Txt_HudListTransparencyVal.Hwnd) {
                this.OnHudTransparencyEditCommit("list")
                return 0
            }
            if (hwnd == this.view.Txt_HudHoverTransparencyVal.Hwnd) {
                this.OnHudTransparencyEditCommit("hover")
                return 0
            }
        }
        if (wParam == 0x2E && this.HasProp("view") && this.view && this.view.tv_alias && hwnd == this.view.tv_alias.Hwnd) {
            selected_item := this.view.tv_alias.GetSelection()
            if (selected_item && this.tv_map.Has(selected_item) && this.tv_map[selected_item].type == "Item") {
                this.delete_command_item(selected_item)
                return 0
            }
        }
    }

    BindEvents() {
        this.view.OnEvent("Close", ObjBindMethod(this, "OnClose"))
        this.view.Ddl_UpdaterChannel.OnEvent("Change", ObjBindMethod(this, "OnUpdaterChannelChange"))
        this.view.Btn_CheckUpdate.OnEvent("Click", (*) => UCLCUpdater.CheckForUpdate(true, this.view))
        this.view.Link_ViewUpdate.OnEvent("Click", ObjBindMethod(this, "OnViewUpdateClick"))
        this.view.OnEvent("Escape", ObjBindMethod(this, "OnClose"))
        this.on_mouse_move_bound := ObjBindMethod(this, "on_mouse_move")
        OnMessage(0x0200, this.on_mouse_move_bound)

        this.view.ddl_workbench.OnEvent("Change", ObjBindMethod(this, "OnWorkbenchFilter"))
        this.view.edit_search.OnEvent("Change", ObjBindMethod(this, "OnSearchFilter"))
        this.view.tv_alias.OnEvent("ItemSelect", ObjBindMethod(this, "on_command_tree_select"))
        this.view.tv_alias.OnEvent("ContextMenu", ObjBindMethod(this, "on_command_tree_context_menu"))

        for idx, p in this.view.alias_pool {
            p.add.OnEvent("Click", ObjBindMethod(this, "OnAddAlias", idx))
            p.del.OnEvent("Click", ObjBindMethod(this, "OnDelAlias", idx))
            p.e.OnEvent("Change", ObjBindMethod(this, "OnAliasChange", idx))
            p.e.OnEvent("LoseFocus", ObjBindMethod(this, "OnAliasLoseFocus", idx))
        }

        for idx, p in this.view.hotkey_pool {
            p.add.OnEvent("Click", ObjBindMethod(this, "OnAddHotkey", idx))
            p.del.OnEvent("Click", ObjBindMethod(this, "OnDelHotkey", idx))
            p.e.OnEvent("Change", ObjBindMethod(this, "OnHotkeyChange", idx))
            p.e.OnEvent("Focus", ObjBindMethod(this, "OnHotkeyFocus", idx))
            p.e.OnEvent("LoseFocus", ObjBindMethod(this, "OnHotkeyLoseFocus", idx))
        }

        this.view.Btn_Revert.OnEvent("Click", ObjBindMethod(this, "OnRevertChanges"))
        this.view.Btn_RevertAll.OnEvent("Click", ObjBindMethod(this, "OnRevertAllChanges"))
        this.view.btn_save.OnEvent("Click", ObjBindMethod(this, "SaveCurrentItem"))

        this.view.Btn_BrowseEverything.OnEvent("Click", ObjBindMethod(this, "BrowseEverything"))
        this.view.Btn_BrowseConfigDir.OnEvent("Click", ObjBindMethod(this, "BrowseConfigDir"))
        this.view.Btn_ResetConfigDir.OnEvent("Click", ObjBindMethod(this, "ResetConfigDir"))
        this.view.Btn_ImportConfig.OnEvent("Click", ObjBindMethod(this, "ImportConfigFile"))
        this.view.Btn_ExportConfig.OnEvent("Click", ObjBindMethod(this, "ExportConfigFile"))

        this.view.Edit_CalcHotkey.OnEvent("Focus", ObjBindMethod(this, "OnCalcHotkeyFocus"))
        this.view.Edit_CalcHotkey.OnEvent("LoseFocus", ObjBindMethod(this, "OnCalcHotkeyLoseFocus"))
        this.view.Edit_EverythingHotkey.OnEvent("Focus", ObjBindMethod(this, "OnEverythingHotkeyFocus"))
        this.view.Edit_EverythingHotkey.OnEvent("LoseFocus", ObjBindMethod(this, "OnEverythingHotkeyLoseFocus"))
        this.view.Edit_EverythingPath.OnEvent("Change", ObjBindMethod(this, "OnEverythingPathChange"))
        this.view.Edit_EverythingPath.OnEvent("LoseFocus", ObjBindMethod(this, "OnEverythingPathLoseFocus"))

        this.view.tabs.OnEvent("Change", ObjBindMethod(this, "OnTabChange"))
        this.view.lb_integration.OnEvent("Change", ObjBindMethod(this, "OnIntegrationSelect"))
        this.view.Chk_CatiaMButton.OnEvent("Click", ObjBindMethod(this, "OnCatiaMButtonClick"))
        this.view.Chk_AutoIME.OnEvent("Click", ObjBindMethod(this, "OnAutoIMEClick"))
        this.view.Chk_Everything.OnEvent("Click", ObjBindMethod(this, "OnEverythingEnabledClick"))
        this.view.Chk_Volume.OnEvent("Click", ObjBindMethod(this, "OnVolumeClick"))
        this.view.Chk_Calc.OnEvent("Click", ObjBindMethod(this, "OnCalcClick"))
        this.view.Btn_ManageIME.OnEvent("Click", ObjBindMethod(this, "OnOpenImeRulesModal"))
        this.view.Rad_CatiaLegacy.OnEvent("Click", ObjBindMethod(this, "OnToggleCatiaEngine"))
        this.view.Rad_CatiaStdCOM.OnEvent("Click", ObjBindMethod(this, "OnToggleCatiaEngine"))
        this.view.Rad_CatiaBifrost.OnEvent("Click", ObjBindMethod(this, "OnToggleCatiaEngine"))
        this.view.Chk_CatiaComWb.OnEvent("Click", ObjBindMethod(this, "OnToggleCatiaEngine"))
        this.view.Btn_ConfigBifrost.OnEvent("Click", ObjBindMethod(this, "OnOpenBifrostConfigModal"))
        this.view.Btn_TestCatiaCom.OnEvent("Click", ObjBindMethod(this, "OnTestCatiaCom"))
        this.view.Chk_HudEnabled.OnEvent("Click", ObjBindMethod(this, "OnHudEnabledClick"))
        this.view.Ddl_HudDockMode.OnEvent("Change", ObjBindMethod(this, "OnHudDockModeChange"))
        this.view.Edit_HudFontSize.OnEvent("Change", ObjBindMethod(this, "OnHudFontSizeChange"))
        this.view.Edit_HudFontSize.OnEvent("LoseFocus", ObjBindMethod(this, "OnHudFontSizeCommit"))
        this.view.Ddl_HudTextHint.OnEvent("Change", ObjBindMethod(this, "OnHudTextHintChange"))
        this.view.Slider_HudInputTransparency.OnEvent("Change", ObjBindMethod(this, "OnHudTransparencyChange", "input"))
        this.view.Slider_HudListTransparency.OnEvent("Change", ObjBindMethod(this, "OnHudTransparencyChange", "list"))
        this.view.Slider_HudHoverTransparency.OnEvent("Change", ObjBindMethod(this, "OnHudTransparencyChange", "hover"))
        this.view.Txt_HudInputTransparencyVal.OnEvent("Change", ObjBindMethod(this, "OnHudTransparencyEditChange", "input"))
        this.view.Txt_HudListTransparencyVal.OnEvent("Change", ObjBindMethod(this, "OnHudTransparencyEditChange", "list"))
        this.view.Txt_HudHoverTransparencyVal.OnEvent("Change", ObjBindMethod(this, "OnHudTransparencyEditChange", "hover"))
        this.view.Txt_HudInputTransparencyVal.OnEvent("LoseFocus", ObjBindMethod(this, "OnHudTransparencyEditCommit", "input"))
        this.view.Txt_HudListTransparencyVal.OnEvent("LoseFocus", ObjBindMethod(this, "OnHudTransparencyEditCommit", "list"))
        this.view.Txt_HudHoverTransparencyVal.OnEvent("LoseFocus", ObjBindMethod(this, "OnHudTransparencyEditCommit", "hover"))
        this.view.Chk_Startup.OnEvent("Click", ObjBindMethod(this, "OnStartupClick"))
        this.view.Chk_DesktopShortcut.OnEvent("Click", ObjBindMethod(this, "OnDesktopShortcutClick"))
        this.view.Chk_Updater.OnEvent("Click", ObjBindMethod(this, "OnUpdaterEnabledClick"))
        this.view.Lv_Actions.OnEvent("ItemSelect", ObjBindMethod(this, "OnActionListSelect"))
        this.view.Lv_Actions.OnEvent("DoubleClick", ObjBindMethod(this, "OnToggleActionClick"))
        this.view.Btn_ToggleAction.OnEvent("Click", ObjBindMethod(this, "OnToggleActionClick"))
        this.view.Btn_ConfigAction.OnEvent("Click", ObjBindMethod(this, "OnConfigActionClick"))
        this.view.Btn_RefreshActions.OnEvent("Click", ObjBindMethod(this, "RefreshActionsList"))
        this._InstallHoverSliderClamp()

        this.view.Btn_OpenCmdLib.OnEvent("Click", ObjBindMethod(this, "OnOpenCmdLibraryModal"))

        ; 双击标题快速清空输入框 (Issue #43)
        this.view.Txt_Search.OnEvent("DoubleClick", (*) => (this.view.edit_search.Value := "", this.OnSearchFilter(this.view.edit_search), this.view.edit_search.Focus(), this.view.SB.SetText("已快速清空搜索框")))
        this.view.Txt_Alias.OnEvent("DoubleClick", (*) => this.ClearAllAliases())
        this.view.Txt_Hotkey.OnEvent("DoubleClick", (*) => this.ClearAllHotkeys())
        this.view.Txt_EverythingPath.OnEvent("DoubleClick", ObjBindMethod(this, "OnEverythingPathClear"))
        this.view.Txt_EverythingHotkey.OnEvent("DoubleClick", ObjBindMethod(this, "OnEverythingHotkeyClear"))
        this.view.Chk_Calc.OnEvent("DoubleClick", ObjBindMethod(this, "OnCalcHotkeyClear"))
    }

    LoadGeneralSettings() {
        this._loading_settings := true
        try {
            this.view.Chk_Everything.Value := AppSettings.Everything_Enabled ? 1 : 0
            this.view.Edit_EverythingPath.Value := AppSettings.Everything_Path
            this.view.Edit_EverythingHotkey.Value := AppSettings.Everything_Hotkey

            this.view.Chk_Debug.Value := AppSettings.DEBUG_I ? 1 : 0
            this.view.Chk_Debug.Opt("+Disabled")
            this.view.Chk_AutoIME.Value := AppSettings.AutoIME_Enabled ? 1 : 0

            this.view.Chk_Updater.Value := AppSettings.Updater_Enabled ? 1 : 0
            this.view.Ddl_UpdaterChannel.Choose(AppSettings.Updater_Channel == "Preview" ? 2 : 1)

            ; 打开设置页时以系统实时状态校对，避免外部删除快捷方式/关闭自启后仍显示旧勾选
            if (!StartupManager.IsEnabled())
                AppSettings.Startup_Enabled := 0
            if (!FileExist(A_Desktop "\UCLC.lnk"))
                AppSettings.DesktopShortcut_Enabled := 0
            this.view.Chk_Startup.Value := AppSettings.Startup_Enabled ? 1 : 0
            this.view.Chk_DesktopShortcut.Value := AppSettings.DesktopShortcut_Enabled ? 1 : 0
            this.view.Edit_ConfigDir.Value := AppSettings.ConfigDir

            this.view.Chk_Volume.Value := AppSettings.Volume_Enabled ? 1 : 0
            this.view.Chk_Calc.Value := AppSettings.Calc_Enabled ? 1 : 0
            this.view.Edit_CalcHotkey.Value := AppSettings.Calc_Hotkey
            if (AppSettings.Calc_Hotkey == "") {
                this.view.Chk_Calc.Opt("+Disabled")
                this.view.Chk_Calc.Value := 0
            } else {
                this.view.Chk_Calc.Opt("-Disabled")
            }
            if (AppSettings.config_obj.Has("CatiaMButton") && Type(AppSettings.config_obj["CatiaMButton"]) == "Map" && AppSettings.config_obj["CatiaMButton"].Has("Enabled")) {
                this.view.Chk_CatiaMButton.Value := AppSettings.ToBoolInt(AppSettings.config_obj["CatiaMButton"]["Enabled"], 0)
            } else {
                this.view.Chk_CatiaMButton.Value := 0
            }

            mode := AppSettings.CATIA_Engine_Mode
            this.view.Rad_CatiaLegacy.Value := (mode == "legacy") ? 1 : 0
            this.view.Rad_CatiaStdCOM.Value := (mode == "com_standard") ? 1 : 0
            this.view.Rad_CatiaBifrost.Value := (mode == "com_bifrost") ? 1 : 0
            this.view.Chk_CatiaComWb.Value := AppSettings.CATIA_COM_Workbench ? 1 : 0
            this._hud_ui_loading := true
            try {
                this.view.Chk_HudEnabled.Value := AppSettings.HUD_Enabled ? 1 : 0
                this.view.Edit_HudFontSize.Value := String(AppSettings.HUD_FontSize)
                this._hud_drafts.cursor := { input: AppSettings.HUD_InputTransparency, list: AppSettings.HUD_ListTransparency, hover: AppSettings.HUD_HoverTransparency }
                this._hud_drafts.bottom := { input: AppSettings.HUD_BottomInputTransparency, list: AppSettings.HUD_BottomListTransparency, hover: AppSettings.HUD_BottomHoverTransparency }
                this._hud_editing_mode := AppSettings.NormalizeHudDockMode(AppSettings.HUD_DockMode)
                this.view.Ddl_HudDockMode.Choose(this._hud_editing_mode == "bottom" ? 2 : 1)
                this._ApplyHudDraftToControls(this._hud_editing_mode)
                this.view.Ddl_HudTextHint.Choose(AppSettings.HUD_TextHint == 2 ? 2 : 1)
                this._hud_preview_hover := false
                this._hud_saved_state := this._CaptureHudState()
            } finally {
                this._hud_ui_loading := false
            }
            this.OnToggleCatiaEngine()
            this.RefreshActionsList()

            this.OnToggleAutoIME()

            sort_str := ""
            for k, v in AppSettings.commands_obj {
                if (k != "_comment") {
                    sort_str .= AppSettings.GetWbName(k) "|||" k "`n"
                }
            }
            sort_str := Sort(Trim(sort_str, "`n"))

            wb_list := ["全部工作台"]
            this.workbench_ids := [""]
            this.import_wb_ids := [""]
            wb_list3 := ["通过导入文件确定"]
            loop parse sort_str, "`n", "`r" {
                if (A_LoopField == "") {
                    continue
                }
                parts := StrSplit(A_LoopField, "|||")
                wb_list.Push(parts[1])
                this.workbench_ids.Push(parts[2])
                wb_list3.Push(parts[1])
                this.import_wb_ids.Push(parts[2])
            }

            this.view.ddl_workbench.Delete()
            this.view.ddl_workbench.Add(wb_list)
            this.view.ddl_workbench.Choose(1)

            if (this.view.HasProp("ddl_import_wb") && this.view.ddl_import_wb) {
                try {
                    this.view.ddl_import_wb.Delete()
                    this.view.ddl_import_wb.Add(wb_list3)
                    this.view.ddl_import_wb.Choose(1)
                }
            }
        } finally {
            this._loading_settings := false
        }
    }

    OnClose(*) {
        if (this.HasProp("model") && this.model && this.model.original_json_str != "") {
            this.SaveInputsToCurrentCmd()
            if (this.model.check_dirty(AppSettings.commands_obj)) {
                summary := this.model.get_unsaved_changes_summary(AppSettings.commands_obj)
                result := this.ShowModalMsgBox("当前配置有未保存的修改：`n`n" summary "`n`n是否在退出前保存？", "未保存的修改", "YesNoCancel Icon?")
                if (result == "Cancel") {
                    return true
                } else if (result == "Yes") {
                    if (!this.SaveCurrentItem())
                        return true
                } else if (result == "No") {
                    this.model.rollback_commands()
                }
            }
        }
        this._FlushCalcHotkey()
        this._FlushEverythingHotkey()
        AppSettings.FlushPendingConfig()
        this._release_all()
    }

    _release_all() {
        this._HideHudPreview()
        this._RemoveHoverSliderClamp()
        this._initialized_shown := false
        if (this.HasProp("_pending_move_origins") && IsObject(this._pending_move_origins))
            this._pending_move_origins := ""
        if this.HasProp("_hud_save_timer_fn") && this._hud_save_timer_fn
            try SetTimer(this._hud_save_timer_fn, 0)
        if this.HasProp("_everything_path_timer_fn") && this._everything_path_timer_fn
            try SetTimer(this._everything_path_timer_fn, 0)
        AppSettings.UnregisterPendingFlush("ui_hud_cfg")
        AppSettings.UnregisterPendingFlush("ui_everything_path")
        ; --- 1. 注销全局消息钩子 ---
        if this.HasProp("OnLButtonDownBound") && this.OnLButtonDownBound {
            OnMessage(0x0201, this.OnLButtonDownBound, 0)
            this.OnLButtonDownBound := ""
        }
        if this.HasProp("on_mouse_move_bound") && this.on_mouse_move_bound {
            OnMessage(0x0200, this.on_mouse_move_bound, 0)
            this.on_mouse_move_bound := ""
        }
        if this.HasProp("OnKeyDownBound") && this.OnKeyDownBound {
            OnMessage(0x0100, this.OnKeyDownBound, 0)
            this.OnKeyDownBound := ""
        }

        ; --- 2. 停止 InputHook ---
        if this.HasProp("ih") && this.ih {
            this.ih.Stop()
            this.ih := ""
        }

        ; --- 3. 销毁物理窗口 & 断开对象引用 ---
        if this.HasProp("view") && this.view {
            this.view.Destroy()
        }

        this.view := ""
        this.model := ""
        this.alias_edits := ""
        this.hotkey_edits := ""
        this.tv_map := ""
    }

    ClearRightPane() {
        this.view.clear_detail_pane()
        this.alias_edits := []
        this.hotkey_edits := []
    }

    GetTreeViewScrollState() {
        if (!this.view || !this.view.tv_alias)
            return { top_cmd: "", hpos: 0 }
        tv_hwnd := this.view.tv_alias.Hwnd
        ; 0x110A = TVM_GETNEXTITEM, 0x0005 = TVGN_FIRSTVISIBLE
        top_hItem := SendMessage(0x110A, 0x0005, 0, tv_hwnd)
        top_cmd := ""
        if (top_hItem && this.tv_map.Has(top_hItem)) {
            info := this.tv_map[top_hItem]
            if (info.type == "Item")
                top_cmd := info.cmd
        }
        hpos := DllCall("GetScrollPos", "ptr", tv_hwnd, "int", 0, "int") ; SB_HORZ
        return { top_cmd: top_cmd, hpos: hpos }
    }

    load_command_tree(filter := "", select_cmd := "", top_cmd := "", hpos := 0) {
        this.ClearRightPane()
        this.view.tv_alias.Delete()
        this.tv_map.Clear()

        wb_filter_id := ""
        if (this.view.ddl_workbench.Value > 1) {
            wb_filter_id := this.workbench_ids[this.view.ddl_workbench.Value]
        }

        for category, cmdArray in AppSettings.commands_obj {
            if (category == "_comment") {
                continue
            }
            if (wb_filter_id != "" && category != wb_filter_id) {
                continue
            }

            catId := 0
            for index, cmd in cmdArray {
                display_name := (cmd.Has("desc") && cmd["desc"] != "") ? cmd["desc"] : (cmd.Has("command") ? cmd["command"] : "未知")

                if (filter != "") {
                    matched := false
                    if InStr(display_name, filter) || (cmd.Has("command") && InStr(cmd["command"], filter))
                        matched := true
                    if (!matched && cmd.Has("aliases")) {
                        for al in cmd["aliases"] {
                            if InStr(al, filter) {
                                matched := true
                                break
                            }
                        }
                    }
                    if (!matched && cmd.Has("hotkeys")) {
                        for hk in cmd["hotkeys"] {
                            if InStr(hk, filter) {
                                matched := true
                                break
                            }
                        }
                    }
                    if (!matched) {
                        continue
                    }
                }

                if (catId == 0) {
                    catId := this.view.tv_alias.Add(AppSettings.GetWbName(category))
                    this.tv_map[catId] := { type: "Category", name: category }
                }

                itemId := this.view.tv_alias.Add(display_name, catId)
                this.tv_map[itemId] := { type: "Item", category: category, index: index, cmd: cmd }
            }

            if (catId != 0)
                this.view.tv_alias.Modify(catId, "Expand")
        }

        this.CheckGlobalDirty()

        ; 1. 优先还原视口最顶部的第一行可见项目 (Top Visible Item)
        top_item_id := 0
        if (top_cmd != "") {
            for id, info in this.tv_map {
                if (info.type == "Item" && info.cmd == top_cmd) {
                    top_item_id := id
                    break
                }
            }
        }

        if (top_item_id != 0) {
            this.view.tv_alias.Modify(top_item_id, "VisFirst")
        } else {
            first_cat := this.view.tv_alias.GetNext()
            if (first_cat) {
                this.view.tv_alias.Modify(first_cat, "VisFirst")
            }
        }

        ; 2. 选中目标命令项 (Select Target Item)
        target_item_id := 0
        if (select_cmd != "") {
            for id, info in this.tv_map {
                if (info.type == "Item" && info.cmd == select_cmd) {
                    target_item_id := id
                    break
                }
            }
        }

        if (target_item_id != 0) {
            this.view.tv_alias.Modify(target_item_id, "Select")
            this.on_command_tree_select(this.view.tv_alias, target_item_id)
        }

        ; 3. 还原水平滚动条位置
        if (hpos > 0) {
            tv_hwnd := this.view.tv_alias.Hwnd
            DllCall("SetScrollPos", "ptr", tv_hwnd, "int", 0, "int", hpos, "int", 1)
            SendMessage(0x0114, 4 | (hpos << 16), 0, tv_hwnd) ; WM_HSCROLL (SB_THUMBPOSITION)
        }
    }

    OnWorkbenchFilter(CtrlObj, *) {
        if (CtrlObj.Text != "")
            CtrlObj.ToolTip := CtrlObj.Text
        this.load_command_tree(this.view.edit_search.Value)
    }

    OnSearchFilter(CtrlObj, *) {
        this.load_command_tree(CtrlObj.Value)
    }

    on_command_tree_select(GuiCtrlObj, Item) {
        this.ClearRightPane()
        if (!this.tv_map.Has(Item)) {
            return
        }
        info := this.tv_map[Item]
        if (info.type != "Item") {
            return
        }

        this.is_rendering := true
        res := this.view.render_detail_panel(AppSettings.GetWbName(info.category), info.cmd)
        this.alias_edits := res.alias_edits
        this.hotkey_edits := res.hotkey_edits
        this.is_rendering := false

        this.CheckGlobalDirty()
        this.view.SB.SetText("")
    }

    on_command_tree_context_menu(GuiCtrlObj, Item, IsRightClick, X, Y) {
        if (!Item || !this.tv_map.Has(Item)) {
            return
        }
        info := this.tv_map[Item]
        if (info.type != "Item") {
            return
        }

        if (GuiCtrlObj.GetSelection() != Item) {
            GuiCtrlObj.Modify(Item, "Select")
            this.on_command_tree_select(GuiCtrlObj, Item)
        }

        title := (info.cmd.Has("desc") && info.cmd["desc"] != "") ? info.cmd["desc"] : (info.cmd.Has("command") ? info.cmd["command"] : "该命令")
        m := Menu()
        m.Add("删除命令 (" . title . ")", ObjBindMethod(this, "delete_command_item", Item))

        if (AppSettings.commands_obj.Count > 1) {
            menu_copy := Menu()
            menu_move := Menu()
            has_other := false
            for wb_id, _ in AppSettings.commands_obj {
                if (wb_id == info.category)
                    continue
                wb_name := AppSettings.GetWbName(wb_id)
                menu_copy.Add(wb_name, ObjBindMethod(this, "copy_command_item", Item, wb_id))
                menu_move.Add(wb_name, ObjBindMethod(this, "move_command_item", Item, wb_id))
                has_other := true
            }
            if (has_other) {
                m.Add()
                m.Add("复制到", menu_copy)
                m.Add("移动到", menu_move)
            }
        }

        m.Show()
    }

    resolve_move_collision(new_cmd, target_wb) {
        if (!AppSettings.commands_obj.Has(target_wb))
            return true

        target_cmds := AppSettings.commands_obj[target_wb]
        cmd_id := new_cmd.Has("command") ? Trim(new_cmd["command"]) : ""

        ; 1. 检查命令ID重复：极简排版提示并停止
        for t_cmd in target_cmds {
            if (cmd_id != "" && t_cmd.Has("command") && Trim(t_cmd["command"]) == cmd_id) {
                t_title := (t_cmd.Has("desc") && t_cmd["desc"] != "") ? t_cmd["desc"] : (t_cmd.Has("command") ? t_cmd["command"] : "未知")
                wb_name := AppSettings.GetWbName(target_wb)

                msg := "目标工作台已存在相同命令，无需重复添加。`n`n"
                    . "• 目标工作台：" . wb_name . "`n"
                    . "• 命令 ID：" . cmd_id . "`n"
                    . "• 现有命令：" . t_title

                this.ShowModalMsgBox(msg, "命令已存在", "Iconi")
                return false
            }
        }

        removed_aliases := []
        removed_hotkeys := []

        ; 2. 检查并过滤别名重复：清空/剔除冲突项
        if (new_cmd.Has("aliases") && Type(new_cmd["aliases"]) == "Array") {
            safe_aliases := []
            for al in new_cmd["aliases"] {
                al_clean := Trim(al)
                if (al_clean == "")
                    continue
                conflict := false
                for t_cmd in target_cmds {
                    if (t_cmd.Has("aliases") && Type(t_cmd["aliases"]) == "Array") {
                        for t_al in t_cmd["aliases"] {
                            if (StrLower(al_clean) == StrLower(Trim(t_al))) {
                                conflict := true
                                break
                            }
                        }
                    }
                    if (conflict)
                        break
                }
                if (conflict) {
                    removed_aliases.Push(al_clean)
                } else {
                    safe_aliases.Push(al_clean)
                }
            }
            new_cmd["aliases"] := safe_aliases
        }

        ; 3. 检查并过滤热键重复：清空/剔除冲突项
        if (new_cmd.Has("hotkeys") && Type(new_cmd["hotkeys"]) == "Array") {
            safe_hotkeys := []
            for hk in new_cmd["hotkeys"] {
                hk_clean := Trim(hk)
                if (hk_clean == "")
                    continue
                conflict := false
                for t_cmd in target_cmds {
                    if (t_cmd.Has("hotkeys") && Type(t_cmd["hotkeys"]) == "Array") {
                        for t_hk in t_cmd["hotkeys"] {
                            if (normalize_hotkey_for_cmp(hk_clean) == normalize_hotkey_for_cmp(Trim(t_hk))) {
                                conflict := true
                                break
                            }
                        }
                    }
                    if (conflict)
                        break
                }
                if (conflict) {
                    removed_hotkeys.Push(hk_clean)
                } else {
                    safe_hotkeys.Push(hk_clean)
                }
            }
            new_cmd["hotkeys"] := safe_hotkeys
        }

        ; 如果有别名或热键被剔除，给予结构化排版的轻量提示
        if (removed_aliases.Length > 0 || removed_hotkeys.Length > 0) {
            msg := "已完成跨工作台操作，部分冲突配置项已自动重置：`n"
            if (removed_aliases.Length > 0) {
                al_str := ""
                for item in removed_aliases
                    al_str .= (al_str == "" ? "" : "、") . item
                msg .= "`n• 清空的重复别名：" . al_str
            }
            if (removed_hotkeys.Length > 0) {
                hk_str := ""
                for item in removed_hotkeys
                    hk_str .= (hk_str == "" ? "" : "、") . item
                msg .= "`n• 清空的重复热键：" . hk_str
            }
            msg .= "`n`n如有需要，请前往目标工作台重新配置。"
            this.ShowModalMsgBox(msg, "配置项自动重置提示", "Iconi")
        }

        return true
    }

    copy_command_item(Item, target_wb, ItemName, ItemPos, MyMenu) {
        if (!Item || !this.tv_map.Has(Item))
            return
        info := this.tv_map[Item]
        cmd := info.cmd

        new_cmd := AppSettings._DeepClone(cmd)

        if (!this.resolve_move_collision(new_cmd, target_wb))
            return

        if (!AppSettings.commands_obj.Has(target_wb))
            AppSettings.commands_obj[target_wb] := []
        AppSettings.commands_obj[target_wb].Push(new_cmd)

        title := (new_cmd.Has("desc") && new_cmd["desc"] != "") ? new_cmd["desc"] : (new_cmd.Has("command") ? new_cmd["command"] : "该命令")
        wb_name := AppSettings.GetWbName(target_wb)

        scroll_state := this.GetTreeViewScrollState()
        this.load_command_tree(this.view.edit_search.Value, info.cmd, scroll_state.top_cmd, scroll_state.hpos)
        this.CheckGlobalDirty()
        this.view.SB.SetText("已复制命令「" title "」到工作台「" wb_name "」（未保存，点击「保存全部命令修改」生效）")
    }

    move_command_item(Item, target_wb, ItemName, ItemPos, MyMenu) {
        if (!Item || !this.tv_map.Has(Item))
            return
        info := this.tv_map[Item]
        cmd := info.cmd
        src_wb := info.category

        if (src_wb == target_wb)
            return

        new_cmd := AppSettings._DeepClone(cmd)

        if (!this.resolve_move_collision(new_cmd, target_wb))
            return

        if (!AppSettings.commands_obj.Has(target_wb))
            AppSettings.commands_obj[target_wb] := []
        AppSettings.commands_obj[target_wb].Push(new_cmd)

        if (AppSettings.commands_obj.Has(src_wb)) {
            cmdArray := AppSettings.commands_obj[src_wb]
            for idx, c in cmdArray {
                if (c == cmd) {
                    if (!this.HasProp("_pending_move_origins") || !IsObject(this._pending_move_origins))
                        this._pending_move_origins := Map()
                    this._pending_move_origins[new_cmd] := { src_wb: src_wb, src_idx: idx, orig_cmd: AppSettings._DeepClone(cmd) }
                    cmdArray.RemoveAt(idx)
                    break
                }
            }
        }

        title := (new_cmd.Has("desc") && new_cmd["desc"] != "") ? new_cmd["desc"] : (new_cmd.Has("command") ? new_cmd["command"] : "该命令")
        wb_name := AppSettings.GetWbName(target_wb)

        scroll_state := this.GetTreeViewScrollState()
        this.load_command_tree(this.view.edit_search.Value, new_cmd, scroll_state.top_cmd, scroll_state.hpos)
        this.CheckGlobalDirty()
        this.view.SB.SetText("已移动命令「" title "」到工作台「" wb_name "」（未保存，点击「保存全部命令修改」生效）")
    }

    delete_command_item(Item, *) {
        if (!Item || !this.tv_map.Has(Item)) {
            return
        }
        info := this.tv_map[Item]
        if (info.type != "Item") {
            return
        }

        cmd := info.cmd
        wb := info.category
        del_idx := info.index
        title := (cmd.Has("desc") && cmd["desc"] != "") ? cmd["desc"] : (cmd.Has("command") ? cmd["command"] : "该命令")

        res := this.ShowModalMsgBox("确定删除命令「" . title . "」？", "确认删除命令", "OKCancel Icon?")
        if (res != "OK") {
            return
        }

        scroll_state := this.GetTreeViewScrollState()
        top_cmd := scroll_state.top_cmd
        hpos := scroll_state.hpos

        select_cmd := ""
        if (AppSettings.commands_obj.Has(wb)) {
            cmdArray := AppSettings.commands_obj[wb]
            removed_idx := 0
            for idx, c in cmdArray {
                if (c == cmd) {
                    cmdArray.RemoveAt(idx)
                    removed_idx := idx
                    break
                }
            }
            if (removed_idx == 0 && del_idx <= cmdArray.Length) {
                cmdArray.RemoveAt(del_idx)
                removed_idx := del_idx
            }

            if (cmdArray.Length > 0 && removed_idx > 0) {
                next_idx := (removed_idx <= cmdArray.Length) ? removed_idx : cmdArray.Length
                select_cmd := cmdArray[next_idx]
            }

            if (top_cmd == cmd) {
                top_cmd := select_cmd
            }
        }

        this.load_command_tree(this.view.edit_search.Value, select_cmd, top_cmd, hpos)
        this.view.SB.SetText("已删除命令：" . title)
    }

    SaveInputsToCurrentCmd() {
        if (this.HasProp("is_rendering") && this.is_rendering)
            return
        itemId := this.view.tv_alias.GetSelection()
        if (!itemId || !this.tv_map.Has(itemId) || this.tv_map[itemId].type != "Item") {
            return
        }

        cmd := this.tv_map[itemId].cmd
        cmd["command"] := Trim(this.view.Edit_Cmd.Value)

        desc_val := Trim(this.view.edit_desc.Value)
        if (desc_val != "")
            cmd["desc"] := desc_val
        else if (cmd.Has("desc"))
            cmd.Delete("desc")

        new_aliases := []
        for e in this.alias_edits {
            v := Trim(e.Value)
            if (v != "")
                new_aliases.Push(v)
        }
        if (new_aliases.Length > 0)
            cmd["aliases"] := new_aliases
        else if (cmd.Has("aliases"))
            cmd.Delete("aliases")

        new_hotkeys := []
        for e in this.hotkey_edits {
            v := Trim(e.Value)
            if (v != "")
                new_hotkeys.Push(parse_hotkey_from_display(v))
        }
        if (new_hotkeys.Length > 0)
            cmd["hotkeys"] := new_hotkeys
        else if (cmd.Has("hotkeys"))
            cmd.Delete("hotkeys")
    }

    OnAddAlias(idx, *) {
        this.SaveInputsToCurrentCmd()
        itemId := this.view.tv_alias.GetSelection()
        cmd := this.tv_map[itemId].cmd
        if (!cmd.Has("aliases")) {
            cmd["aliases"] := []
        }
        if (cmd["aliases"].Length >= 3)
            return
        cmd["aliases"].InsertAt(idx + 1, "")
        this.on_command_tree_select(this.view.tv_alias, itemId)
    }

    OnDelAlias(idx, *) {
        this.SaveInputsToCurrentCmd()
        itemId := this.view.tv_alias.GetSelection()
        cmd := this.tv_map[itemId].cmd
        if (cmd.Has("aliases") && cmd["aliases"].Length >= idx)
            cmd["aliases"].RemoveAt(idx)
        this.on_command_tree_select(this.view.tv_alias, itemId)
    }

    OnAddHotkey(idx, *) {
        this.SaveInputsToCurrentCmd()
        itemId := this.view.tv_alias.GetSelection()
        cmd := this.tv_map[itemId].cmd
        if (!cmd.Has("hotkeys")) {
            cmd["hotkeys"] := []
        }
        if (cmd["hotkeys"].Length >= 2)
            return
        cmd["hotkeys"].InsertAt(idx + 1, "")
        this.on_command_tree_select(this.view.tv_alias, itemId)
    }

    OnDelHotkey(idx, *) {
        this.SaveInputsToCurrentCmd()
        itemId := this.view.tv_alias.GetSelection()
        cmd := this.tv_map[itemId].cmd
        if (cmd.Has("hotkeys") && cmd["hotkeys"].Length >= idx)
            cmd["hotkeys"].RemoveAt(idx)
        this.on_command_tree_select(this.view.tv_alias, itemId)
    }

    update_right_pane_styles(info, orig_cmd) {
        if (orig_cmd == "") {
            desc_bold := "bold", cmd_bold := "bold", alias_bold := "bold", hk_bold := "bold"
        } else {
            desc_bold := ((info.cmd.Has("desc") ? info.cmd["desc"] : "") != (orig_cmd.Has("desc") ? orig_cmd["desc"] : "")) ? "bold" : "norm"
            cmd_bold := (info.cmd["command"] != orig_cmd["command"]) ? "bold" : "norm"
            alias_bold := !is_array_equal(info.cmd.Has("aliases") ? info.cmd["aliases"] : [], orig_cmd.Has("aliases") ? orig_cmd["aliases"] : []) ? "bold" : "norm"
            hk_bold := !is_array_equal(info.cmd.Has("hotkeys") ? info.cmd["hotkeys"] : [], orig_cmd.Has("hotkeys") ? orig_cmd["hotkeys"] : []) ? "bold" : "norm"
        }
        try {
            UIFont.Apply(this.view.Txt_Desc, "s9 " . desc_bold)
            UIFont.Apply(this.view.edit_desc, "s9 " . desc_bold)
            UIFont.Apply(this.view.Txt_Cmd, "s9 " . cmd_bold)
            UIFont.Apply(this.view.Edit_Cmd, "s9 " . cmd_bold)
            UIFont.Apply(this.view.Txt_Alias, "s9 " . alias_bold)
            for e in this.alias_edits
                UIFont.Apply(e, "s9 " . alias_bold)
            UIFont.Apply(this.view.Txt_Hotkey, "s9 " . hk_bold)
            for e in this.hotkey_edits
                UIFont.Apply(e, "s9 " . hk_bold)
        }
    }

    GetOriginalCmd(wb, cmd, index := 0) {
        if (!this.model.original_commands_obj || !this.model.original_commands_obj.Has(wb))
            return ""
        orig_list := this.model.original_commands_obj[wb]
        if (orig_list.Length == 0)
            return ""

        cmd_name := cmd.Has("command") ? cmd["command"] : ""
        cmd_desc := cmd.Has("desc") ? cmd["desc"] : ""

        ; 1. 优先按原索引位置精确比对 (command + desc 完全一致)
        if (index >= 1 && index <= orig_list.Length) {
            cand := orig_list[index]
            cand_name := cand.Has("command") ? cand["command"] : ""
            cand_desc := cand.Has("desc") ? cand["desc"] : ""
            if (cand_name == cmd_name && cand_desc == cmd_desc) {
                return cand
            }
        }

        ; 2. 全局按 (command + desc) 精确查找
        for cand in orig_list {
            cand_name := cand.Has("command") ? cand["command"] : ""
            cand_desc := cand.Has("desc") ? cand["desc"] : ""
            if (cand_name == cmd_name && cand_desc == cmd_desc) {
                return cand
            }
        }

        ; 3. 按 command 在原索引位置比对
        if (index >= 1 && index <= orig_list.Length) {
            cand := orig_list[index]
            cand_name := cand.Has("command") ? cand["command"] : ""
            if (cand_name == cmd_name) {
                return cand
            }
        }

        ; 4. 退而按 command 全局查找
        for cand in orig_list {
            cand_name := cand.Has("command") ? cand["command"] : ""
            if (cand_name == cmd_name) {
                return cand
            }
        }

        return ""
    }

    CheckGlobalDirty() {
        is_dirty := this.model.check_dirty(AppSettings.commands_obj)
        this.view.btn_save.Opt(is_dirty ? "-Disabled" : "+Disabled")
        this.view.Btn_RevertAll.Enabled := is_dirty
        this.view.Btn_RevertAll.Visible := is_dirty

        for id, info in this.tv_map {
            if (info.type == "Item") {
                wb := info.category
                orig_cmd := this.GetOriginalCmd(wb, info.cmd, info.index)

                item_dirty := false
                if (orig_cmd == "") {
                    item_dirty := true
                } else {
                    item_dirty := (info.cmd["command"] != orig_cmd["command"])
                        || (info.cmd.Has("desc") ? info.cmd["desc"] : "") != (orig_cmd.Has("desc") ? orig_cmd["desc"] : "")
                        || !is_array_equal(info.cmd.Has("aliases") ? info.cmd["aliases"] : [], orig_cmd.Has("aliases") ? orig_cmd["aliases"] : [])
                        || !is_array_equal(info.cmd.Has("hotkeys") ? info.cmd["hotkeys"] : [], orig_cmd.Has("hotkeys") ? orig_cmd["hotkeys"] : [])
                }

                if (item_dirty) {
                    this.view.tv_alias.Modify(id, "Bold")
                    if (id == this.view.tv_alias.GetSelection()) {
                        this.view.Btn_Revert.Opt("-Disabled")
                        this.update_right_pane_styles(info, orig_cmd)
                    }
                } else {
                    this.view.tv_alias.Modify(id, "-Bold")
                    if (id == this.view.tv_alias.GetSelection()) {
                        this.view.Btn_Revert.Opt("+Disabled")
                        this.update_right_pane_styles(info, orig_cmd)
                    }
                }
            }
        }
        this.update_workbench_ddl()
    }

    get_workbench_diff_stats() {
        stats_map := Map()
        try {
            if (!this.HasProp("model") || !this.model || this.model.original_json_str == "")
                return stats_map
            orig_obj := JSON.parse(this.model.original_json_str)
        } catch {
            return stats_map
        }

        curr_obj := AppSettings.commands_obj

        for wb, cmds in curr_obj {
            added := 0
            modified := 0
            deleted := 0

            orig_cmds := orig_obj.Has(wb) ? orig_obj[wb] : []
            matched_orig := Map()

            for cmd in cmds {
                cmd_id := cmd.Has("command") ? cmd["command"] : ""
                cmd_desc := cmd.Has("desc") ? cmd["desc"] : ""

                matched_idx := 0
                for i, orig in orig_cmds {
                    if (matched_orig.Has(i))
                        continue
                    if (orig.Has("command") && orig["command"] == cmd_id && (orig.Has("desc") ? orig["desc"] : "") == cmd_desc) {
                        matched_idx := i
                        break
                    }
                }
                if (matched_idx == 0 && cmd_id != "") {
                    for i, orig in orig_cmds {
                        if (matched_orig.Has(i))
                            continue
                        if (orig.Has("command") && orig["command"] == cmd_id) {
                            matched_idx := i
                            break
                        }
                    }
                }

                if (matched_idx == 0) {
                    added++
                } else {
                    matched_orig[matched_idx] := true
                    orig_cmd := orig_cmds[matched_idx]
                    if (JSON.stringify(cmd) != JSON.stringify(orig_cmd)) {
                        modified++
                    }
                }
            }

            for i, orig in orig_cmds {
                if (!matched_orig.Has(i)) {
                    deleted++
                }
            }

            if (added > 0 || modified > 0 || deleted > 0) {
                stats_map[wb] := { added: added, modified: modified, deleted: deleted }
            }
        }

        for wb, orig_cmds in orig_obj {
            if (!curr_obj.Has(wb) && orig_cmds.Length > 0) {
                stats_map[wb] := { added: 0, modified: 0, deleted: orig_cmds.Length }
            }
        }

        return stats_map
    }

    update_workbench_ddl() {
        if (!this.HasProp("workbench_ids") || !this.workbench_ids || !this.view.HasProp("ddl_workbench"))
            return

        stats_map := this.get_workbench_diff_stats()

        wb_list := ["全部工作台"]
        for idx, wb_id in this.workbench_ids {
            if (idx == 1)
                continue
            wb_name := AppSettings.GetWbName(wb_id)
            if (stats_map.Has(wb_id)) {
                st := stats_map[wb_id]
                tags := []
                if (st.added > 0)
                    tags.Push("+" . st.added)
                if (st.modified > 0)
                    tags.Push("*" . st.modified)
                if (st.deleted > 0)
                    tags.Push("-" . st.deleted)

                tag_str := ""
                for t in tags
                    tag_str .= (tag_str == "" ? "" : " ") . t

                wb_list.Push("* " . wb_name . " (" . tag_str . ")")
            } else {
                wb_list.Push(wb_name)
            }
        }

        curr_choice := this.view.ddl_workbench.Value
        curr_items_str := ""
        max_len := 0
        for item in wb_list {
            curr_items_str .= item . "`n"
            if (StrLen(item) > max_len)
                max_len := StrLen(item)
        }

        if (!this.HasProp("last_ddl_items_str") || this.last_ddl_items_str !== curr_items_str) {
            this.last_ddl_items_str := curr_items_str
            this.view.ddl_workbench.Delete()
            this.view.ddl_workbench.Add(wb_list)
            if (curr_choice > 0 && curr_choice <= wb_list.Length)
                this.view.ddl_workbench.Choose(curr_choice)
            else
                this.view.ddl_workbench.Choose(1)
        }

        ; 紧凑自适应计算展开列表的像素宽度（CB_SETDROPPEDWIDTH = 0x0160）
        dropped_width := Max(195, Integer(max_len * 7.2 + 30))
        SendMessage(0x0160, dropped_width, 0, this.view.ddl_workbench.Hwnd)

        if (this.view.ddl_workbench.Text != "")
            this.view.ddl_workbench.ToolTip := this.view.ddl_workbench.Text
    }

    RefreshAliasHotkeyBtnStates() {
        alias_cnt := this.alias_edits ? this.alias_edits.Length : 0
        for i, edit_ctrl in (this.alias_edits ? this.alias_edits : []) {
            p := this.view.alias_pool[i]
            val := Trim(edit_ctrl.Value)
            p.add.Opt((val != "" && alias_cnt < 3) ? "-Disabled" : "+Disabled")
            p.del.Opt((alias_cnt > 1) ? "-Disabled" : "+Disabled")
        }

        hk_cnt := this.hotkey_edits ? this.hotkey_edits.Length : 0
        for i, edit_ctrl in (this.hotkey_edits ? this.hotkey_edits : []) {
            p := this.view.hotkey_pool[i]
            val := Trim(edit_ctrl.Value)
            p.add.Opt((val != "" && hk_cnt < 2) ? "-Disabled" : "+Disabled")
            p.del.Opt((hk_cnt > 1) ? "-Disabled" : "+Disabled")
        }
    }

    ClearAllAliases(*) {
        if (!this.alias_edits || this.alias_edits.Length == 0)
            return
        cleared := false
        for edit_ctrl in this.alias_edits {
            if (edit_ctrl.Value != "") {
                edit_ctrl.Value := ""
                cleared := true
            }
        }
        if (cleared) {
            this.OnDetailChange()
            if (this.alias_edits.Length > 0)
                this.alias_edits[1].Focus()
            this.view.SB.SetText("已清空当前命令的别名")
        }
    }

    ClearAllHotkeys(*) {
        if (!this.hotkey_edits || this.hotkey_edits.Length == 0)
            return
        cleared := false
        for edit_ctrl in this.hotkey_edits {
            if (edit_ctrl.Value != "") {
                edit_ctrl.Value := ""
                cleared := true
            }
        }
        if (cleared) {
            this.OnDetailChange()
            if (this.hotkey_edits.Length > 0)
                this.hotkey_edits[1].Focus()
            this.view.SB.SetText("已清空当前命令的热键")
        }
    }

    OnDetailChange(*) {
        if (this.HasProp("is_rendering") && this.is_rendering)
            return
        this.SaveInputsToCurrentCmd()
        this.CheckGlobalDirty()
        this.RefreshAliasHotkeyBtnStates()
    }

    OnAliasChange(idx, GuiCtrlObj, *) {
        if (this.HasProp("is_rendering") && this.is_rendering)
            return
        this.SaveInputsToCurrentCmd()
        this.CheckGlobalDirty()
        this.RefreshAliasHotkeyBtnStates()
    }

    OnAliasLoseFocus(idx, GuiCtrlObj, *) {
        this.ValidateFieldLoseFocus("alias", idx, GuiCtrlObj)
    }

    OnHotkeyChange(idx, GuiCtrlObj, *) {
        if (this.HasProp("is_rendering") && this.is_rendering)
            return
        this.SaveInputsToCurrentCmd()
        this.CheckGlobalDirty()
        this.RefreshAliasHotkeyBtnStates()
    }

    OnHotkeyFocus(idx, GuiCtrlObj, *) {
        if this.HasProp("ih") && this.ih {
            this.ih.Stop()
            this.ih := ""
        }
        ih := InputHook("L1 M")
        ih.KeyOpt("{All}", "E")
        ih.KeyOpt("{LCtrl}{RCtrl}{LAlt}{RAlt}{LShift}{RShift}{LWin}{RWin}", "-E")
        ih.OnEnd := ObjBindMethod(this, "OnInputHookEnd", idx, GuiCtrlObj)
        this.ih := ih
        ih.Start()
    }

    OnHotkeyLoseFocus(idx, GuiCtrlObj, *) {
        if this.HasProp("ih") && this.ih {
            this.ih.Stop()
            this.ih := ""
        }
        this.ValidateFieldLoseFocus("hotkey", idx, GuiCtrlObj)
    }

    OnInputHookEnd(idx, GuiCtrlObj, ih) {
        try {
            _ := GuiCtrlObj.Hwnd
        } catch {
            return
        }
        if (ih.EndReason = "EndKey") {
            key := ih.EndKey
            if (key = "Backspace" || key = "Delete") {
                GuiCtrlObj.Value := ""
            } else if (key = "Escape" || key = "Tab" || key = "Enter" || key = "NumpadEnter") {
                ; pass
            } else {
                if (StrLen(key) == 1)
                    key := StrUpper(key)
                mods := ""
                if GetKeyState("Ctrl", "P")
                    mods .= "^"
                if GetKeyState("Alt", "P")
                    mods .= "!"
                if GetKeyState("Shift", "P")
                    mods .= "+"
                if GetKeyState("LWin", "P") or GetKeyState("RWin", "P")
                    mods .= "#"
                GuiCtrlObj.Value := this.FormatHotkeyForDisplay(mods . key)
            }
            this.OnHotkeyChange(idx, GuiCtrlObj)
        }
        try {
            if (this.view.focused_ctrl == GuiCtrlObj)
                this.OnHotkeyFocus(idx, GuiCtrlObj)
        }
    }

    ValidateFieldLoseFocus(type, idx, GuiCtrlObj) {
        if (this.HasProp("is_rendering") && this.is_rendering)
            return
        if (this.HasProp("is_validating") && this.is_validating)
            return
        val := Trim(GuiCtrlObj.Value)
        if (val == "")
            return

        itemId := this.view.tv_alias.GetSelection()
        if (!itemId || !this.tv_map.Has(itemId) || this.tv_map[itemId].type != "Item")
            return
        info := this.tv_map[itemId]
        wb := info.category
        wb_name := AppSettings.GetWbName(wb)
        curr_title := (info.cmd.Has("desc") && info.cmd["desc"] != "") ? info.cmd["desc"] : (info.cmd.Has("command") ? info.cmd["command"] : "当前命令")

        is_alias := (type == "alias")
        typeName := is_alias ? "别名" : "快捷键"
        dlgTitle := is_alias ? "用户别名已存在" : "快捷键已存在"
        edits := is_alias ? this.alias_edits : this.hotkey_edits
        propKey := is_alias ? "aliases" : "hotkeys"
        val_display := is_alias ? val : format_hotkey_for_display(val)

        norm_func := (v) => is_alias ? StrLower(Trim(v)) : normalize_hotkey_for_cmp(v)
        target_norm := norm_func(val)
        if (target_norm == "")
            return

        for i, e in edits {
            if (i != idx && norm_func(e.Value) == target_norm) {
                this.is_validating := true
                GuiCtrlObj.Value := ""
                this.SaveInputsToCurrentCmd()
                this.CheckGlobalDirty()
                this.ShowDuplicateMsgBox(wb_name, typeName, val_display, curr_title, curr_title, dlgTitle, is_alias)
                this.is_validating := false
                return
            }
        }

        if (AppSettings.commands_obj.Has(wb)) {
            for c in AppSettings.commands_obj[wb] {
                if (c == info.cmd)
                    continue
                if (c.Has(propKey)) {
                    for item_val in c[propKey] {
                        if (norm_func(item_val) == target_norm) {
                            title := (c.Has("desc") && c["desc"] != "") ? c["desc"] : (c.Has("command") ? c["command"] : "未知命令")
                            this.is_validating := true
                            GuiCtrlObj.Value := ""
                            this.SaveInputsToCurrentCmd()
                            this.CheckGlobalDirty()
                            this.ShowDuplicateMsgBox(wb_name, typeName, val_display, title, curr_title, dlgTitle, is_alias)
                            this.is_validating := false
                            return
                        }
                    }
                }
            }
        }
    }

    ShowDuplicateMsgBox(wb_name, typeName, val, t1, t2, dlgTitle, is_alias) {
        tail_tip := is_alias ? "请重新输入。" : "请选择其他快捷键。"
        owner_opt := "Icon! 16 Owner" . this.view.Hwnd
        MsgBox("在工作台「" . wb_name . "」内发现重复" . typeName . "！`n`n" . typeName . "：「" . val . "」`n冲突命令 1：「" . t1 . "」`n冲突命令 2：「" . t2 . "」`n`n同一个工作台内的" . typeName . "不允许重复，" . tail_tip, dlgTitle, owner_opt)
    }


    OnCalcHotkeyFocus(GuiCtrlObj, *) {
        if this.HasProp("ih") && this.ih {
            this.ih.Stop()
            this.ih := ""
        }
        ih := InputHook("L1 M")
        ih.KeyOpt("{All}", "E")
        ih.KeyOpt("{LCtrl}{RCtrl}{LAlt}{RAlt}{LShift}{RShift}{LWin}{RWin}", "-E")
        ih.OnEnd := ObjBindMethod(this, "OnCalcInputHookEnd", GuiCtrlObj)
        this.ih := ih
        ih.Start()
    }

    OnCalcHotkeyLoseFocus(GuiCtrlObj, *) {
        if this.HasProp("ih") && this.ih {
            this.ih.Stop()
            this.ih := ""
        }
        this._FlushCalcHotkey()
    }

    OnCalcInputHookEnd(GuiCtrlObj, ih) {
        try {
            _ := GuiCtrlObj.Hwnd
        } catch {
            return
        }
        if (ih.EndReason = "EndKey") {
            key := ih.EndKey
            if (key = "Backspace" || key = "Delete") {
                GuiCtrlObj.Value := ""
            } else if (key = "Escape" || key = "Tab" || key = "Enter" || key = "NumpadEnter") {
                ; pass
            } else {
                if (StrLen(key) == 1)
                    key := StrUpper(key)
                mods := ""
                if GetKeyState("Ctrl", "P")
                    mods .= "^"
                if GetKeyState("Alt", "P")
                    mods .= "!"
                if GetKeyState("Shift", "P")
                    mods .= "+"
                if GetKeyState("LWin", "P") or GetKeyState("RWin", "P")
                    mods .= "#"
                GuiCtrlObj.Value := this.FormatHotkeyForDisplay(mods . key)
            }
        }

        if (GuiCtrlObj.Value == "") {
            this.view.Chk_Calc.Opt("+Disabled")
            this.view.Chk_Calc.Value := 0
        } else {
            this.view.Chk_Calc.Opt("-Disabled")
        }
        this._FlushCalcHotkey()

        try {
            if (this.view.focused_ctrl == GuiCtrlObj)
                this.OnCalcHotkeyFocus(GuiCtrlObj)
        }
    }

    OnCalcClick(*) {
        if (this._loading_settings || !this.is_valid())
            return
        hk := Trim(this.view.Edit_CalcHotkey.Value)
        if (hk == "") {
            this.view.Chk_Calc.Value := 0
            this.view.Chk_Calc.Opt("+Disabled")
        }
        val := (hk != "" && this.view.Chk_Calc.Value) ? 1 : 0
        old_en := AppSettings.Calc_Enabled ? 1 : 0
        old_hk := String(AppSettings.Calc_Hotkey)
        try {
            AppSettings.SaveConfigPatch("Calculator", Map("Enabled", val, "Hotkey", hk))
        } catch Error as err {
            this.view.Chk_Calc.Value := old_en
            this.view.Edit_CalcHotkey.Value := old_hk
            this.view.Chk_Calc.Opt(old_hk == "" ? "+Disabled" : "-Disabled")
            AppSettings.Calc_Enabled := old_en
            AppSettings.Calc_Hotkey := old_hk
            this.ShowModalMsgBox("保存计算器设置失败：" . err.Message, "保存失败", "Icon! 16")
            return
        }
        AppSettings.Calc_Enabled := val
        AppSettings.Calc_Hotkey := hk
        this._SyncDesktopExtrasRuntime()
        this.view.SB.SetText("计算器快捷键修改已保存并立即生效。")
    }

    OnCalcHotkeyClear(*) {
        if (this._loading_settings || !this.is_valid())
            return
        old_en := AppSettings.Calc_Enabled ? 1 : 0
        old_hk := String(AppSettings.Calc_Hotkey)
        this.view.Edit_CalcHotkey.Value := ""
        this.view.Chk_Calc.Value := 0
        this.view.Chk_Calc.Opt("+Disabled")
        try {
            AppSettings.SaveConfigPatch("Calculator", Map("Enabled", 0, "Hotkey", ""))
        } catch Error as err {
            this.view.Edit_CalcHotkey.Value := old_hk
            this.view.Chk_Calc.Value := old_en
            this.view.Chk_Calc.Opt(old_hk == "" ? "+Disabled" : "-Disabled")
            AppSettings.Calc_Enabled := old_en
            AppSettings.Calc_Hotkey := old_hk
            this.ShowModalMsgBox("清空计算器热键失败：" . err.Message, "保存失败", "Icon! 16")
            return
        }
        AppSettings.Calc_Enabled := 0
        AppSettings.Calc_Hotkey := ""
        this._SyncDesktopExtrasRuntime()
        this.view.Edit_CalcHotkey.Focus()
        this.view.SB.SetText("已清空计算器热键")
    }

    _FlushCalcHotkey() {
        if (this._loading_settings || !this.is_valid())
            return true
        hk := Trim(this.view.Edit_CalcHotkey.Value)
        if (hk == "") {
            this.view.Chk_Calc.Value := 0
            this.view.Chk_Calc.Opt("+Disabled")
        } else {
            this.view.Chk_Calc.Opt("-Disabled")
        }
        en := (hk != "" && this.view.Chk_Calc.Value) ? 1 : 0
        old_en := AppSettings.Calc_Enabled ? 1 : 0
        old_hk := String(AppSettings.Calc_Hotkey)
        if (en == old_en && hk == old_hk)
            return true
        try {
            AppSettings.SaveConfigPatch("Calculator", Map("Enabled", en, "Hotkey", hk))
        } catch Error as err {
            this.view.Edit_CalcHotkey.Value := old_hk
            this.view.Chk_Calc.Value := old_en
            this.view.Chk_Calc.Opt(old_hk == "" ? "+Disabled" : "-Disabled")
            AppSettings.Calc_Enabled := old_en
            AppSettings.Calc_Hotkey := old_hk
            this.ShowModalMsgBox("保存计算器热键失败：" . err.Message, "保存失败", "Icon! 16")
            return false
        }
        AppSettings.Calc_Enabled := en
        AppSettings.Calc_Hotkey := hk
        this._SyncDesktopExtrasRuntime()
        return true
    }

    OnEverythingHotkeyFocus(GuiCtrlObj, *) {
        if this.HasProp("ih") && this.ih {
            this.ih.Stop()
            this.ih := ""
        }
        ih := InputHook("L1 M")
        ih.KeyOpt("{All}", "E")
        ih.KeyOpt("{LCtrl}{RCtrl}{LAlt}{RAlt}{LShift}{RShift}{LWin}{RWin}", "-E")
        ih.OnEnd := ObjBindMethod(this, "OnEverythingInputHookEnd", GuiCtrlObj)
        this.ih := ih
        ih.Start()
    }

    OnEverythingHotkeyLoseFocus(GuiCtrlObj, *) {
        if this.HasProp("ih") && this.ih {
            this.ih.Stop()
            this.ih := ""
        }
        this._FlushEverythingHotkey()
    }

    OnEverythingInputHookEnd(GuiCtrlObj, ih) {
        try {
            _ := GuiCtrlObj.Hwnd
        } catch {
            return
        }
        if (ih.EndReason = "EndKey") {
            key := ih.EndKey
            if (key = "Backspace" || key = "Delete") {
                GuiCtrlObj.Value := ""
            } else if (key = "Escape" || key = "Tab" || key = "Enter" || key = "NumpadEnter") {
                ; pass
            } else {
                if (StrLen(key) == 1)
                    key := StrUpper(key)
                mods := ""
                if GetKeyState("Ctrl", "P")
                    mods .= "^"
                if GetKeyState("Alt", "P")
                    mods .= "!"
                if GetKeyState("Shift", "P")
                    mods .= "+"
                if GetKeyState("LWin", "P") or GetKeyState("RWin", "P")
                    mods .= "#"
                GuiCtrlObj.Value := this.FormatHotkeyForDisplay(mods . key)
            }
        }
        this._FlushEverythingHotkey()
        try {
            if (this.view.focused_ctrl == GuiCtrlObj)
                this.OnEverythingHotkeyFocus(GuiCtrlObj)
        }
    }

    OnEverythingHotkeyClear(*) {
        if (this._loading_settings || !this.is_valid())
            return
        this.view.Edit_EverythingHotkey.Value := ""
        this.view.Edit_EverythingHotkey.Focus()
        if (this._FlushEverythingHotkey())
            this.view.SB.SetText("已清空 Everything 呼出热键")
    }

    _FlushEverythingHotkey() {
        if (this._loading_settings || !this.is_valid())
            return true
        hk := Trim(this.view.Edit_EverythingHotkey.Value)
        old_hk := String(AppSettings.Everything_Hotkey)
        if (hk == old_hk)
            return true
        try {
            AppSettings.SaveConfigPatch("Everything", Map("Hotkey", hk))
        } catch Error as err {
            this.view.Edit_EverythingHotkey.Value := old_hk
            this.ShowModalMsgBox("保存 Everything 热键失败：" . err.Message, "保存失败", "Icon! 16")
            return false
        }
        AppSettings.Everything_Hotkey := hk
        this._SyncDesktopExtrasRuntime()
        return true
    }

    FormatHotkeyForDisplay(hk) => format_hotkey_for_display(hk)
    ParseHotkeyFromDisplay(display) => parse_hotkey_from_display(display)

    on_lbutton_down(wParam, lParam, msg, hwnd) {
        if (this.HasProp("view") && this.view) {
            try {
                ctrl := this.view.focused_ctrl
                if (!ctrl || Type(ctrl) != "Gui.Edit") {
                    return
                }
                class := WinGetClass(hwnd)
                if (class == "Edit" || class == "SysTreeView32" || class == "ComboBox") {
                    return
                }
                if (class == "Button") {
                    style := WinGetStyle(hwnd)
                    if ((style & 0xF) != 0x7) {
                        return
                    }
                }
                SetTimer(ObjBindMethod(this, "do_blur"), -10)
            }
        }
    }

    do_blur() {
        if (this.view.tabs)
            try this.view.tabs.Focus()
    }

    OnRevertChanges(*) {
        itemId := this.view.tv_alias.GetSelection()
        if (!itemId || !this.tv_map.Has(itemId) || this.tv_map[itemId].type != "Item") {
            return
        }
        wb := this.tv_map[itemId].category
        info := this.tv_map[itemId]

        orig_cmd := this.GetOriginalCmd(wb, info.cmd, info.index)
        if (orig_cmd != "") {
            restored_cmd := JSON.parse(JSON.stringify(orig_cmd))
            this.tv_map[itemId].cmd := restored_cmd
            if (AppSettings.commands_obj.Has(wb) && info.index <= AppSettings.commands_obj[wb].Length) {
                AppSettings.commands_obj[wb][info.index] := restored_cmd
            }
            this.on_command_tree_select(this.view.tv_alias, itemId)
            this.CheckGlobalDirty()
            this.view.SB.SetText("已撤销对当前选中命令的修改。")
        } else {
            target_cmd := info.cmd
            if (AppSettings.commands_obj.Has(wb)) {
                arr := AppSettings.commands_obj[wb]
                for idx, c in arr {
                    if (c == target_cmd) {
                        arr.RemoveAt(idx)
                        break
                    }
                }
                orig_all := this.model.HasProp("original_commands_obj") ? this.model.original_commands_obj : Map()
                if (arr.Length == 0 && (Type(orig_all) != "Map" || !orig_all.Has(wb)))
                    AppSettings.commands_obj.Delete(wb)
            }
            restored_sel := ""
            msg := "已撤销复制/新增的命令。"
            if (this.HasProp("_pending_move_origins") && IsObject(this._pending_move_origins) && this._pending_move_origins.Has(target_cmd)) {
                origin := this._pending_move_origins[target_cmd]
                this._pending_move_origins.Delete(target_cmd)
                if (!AppSettings.commands_obj.Has(origin.src_wb))
                    AppSettings.commands_obj[origin.src_wb] := []
                src_arr := AppSettings.commands_obj[origin.src_wb]
                restored_sel := AppSettings._DeepClone(origin.orig_cmd)
                if (origin.src_idx >= 1 && origin.src_idx <= src_arr.Length)
                    src_arr.InsertAt(origin.src_idx, restored_sel)
                else
                    src_arr.Push(restored_sel)
                msg := "已将命令撤回至原工作台「" AppSettings.GetWbName(origin.src_wb) "」。"
            }
            scroll_state := this.GetTreeViewScrollState()
            this.load_command_tree(this.view.edit_search.Value, restored_sel, scroll_state.top_cmd, scroll_state.hpos)
            if (!this.view.tv_alias.GetSelection())
                this.ClearRightPane()
            this.CheckGlobalDirty()
            this.view.SB.SetText(msg)
        }
    }

    OnRevertAllChanges(*) {
        if (!this.model.check_dirty(AppSettings.commands_obj))
            return
        res := this.ShowModalMsgBox("确认放弃全部未保存的命令修改并恢复到上次保存状态？", "撤销全部修改", "YesNo Icon?")
        if (res != "Yes")
            return
        if (this.HasProp("_pending_move_origins") && IsObject(this._pending_move_origins))
            this._pending_move_origins.Clear()
        this.model.rollback_commands()
        this.load_command_tree(this.view.edit_search.Value)
        if (!this.view.tv_alias.GetSelection())
            this.ClearRightPane()
        this.CheckGlobalDirty()
        this.view.SB.SetText("已撤销全部未保存的命令修改。")
    }

    _BuildCmdCompositeKey(wb, cmd) {
        sep := Chr(0x1F)
        command := ""
        args_json := ""
        cb := ""
        if IsObject(cmd) {
            is_map := (Type(cmd) == "Map")
            if (is_map) {
                if (cmd.Has("command"))
                    command := String(cmd["command"])
                if (cmd.Has("callback"))
                    cb := String(cmd["callback"])
                args_val := cmd.Has("args") ? cmd["args"] : []
            } else {
                if HasProp(cmd, "command")
                    command := String(cmd.command)
                if HasProp(cmd, "callback")
                    cb := String(cmd.callback)
                args_val := HasProp(cmd, "args") ? cmd.args : []
            }
            try {
                args_json := JSON.stringify(args_val)
            } catch Error as e {
                args_json := ""
            }
        }
        return String(wb) sep command sep args_json sep cb
    }

    _GetCmdHotkeysSig(cmd) {
        if !IsObject(cmd)
            return ""
        is_map := (Type(cmd) == "Map")
        has_hk := is_map ? cmd.Has("hotkeys") : HasProp(cmd, "hotkeys")
        if (!has_hk)
            return ""
        hks := is_map ? cmd["hotkeys"] : cmd.hotkeys
        if (!IsObject(hks))
            return ""
        norm_items := []
        for hk in hks {
            hk_clean := Trim(String(hk))
            if (hk_clean == "")
                continue
            norm_items.Push(normalize_hotkey_for_cmp(hk_clean))
        }
        if (norm_items.Length == 0)
            return ""
        joined := ""
        for n in norm_items
            joined .= n "`n"
        return Sort(RTrim(joined, "`n"))
    }

    _BuildHotkeySignatureMap(commands_obj) {
        sig_map := Map()
        if !IsObject(commands_obj)
            return sig_map
        for wb, cmds in commands_obj {
            if (wb == "_comment" || !IsObject(cmds))
                continue
            for cmd in cmds {
                key := this._BuildCmdCompositeKey(wb, cmd)
                sig_map[key] := this._GetCmdHotkeysSig(cmd)
            }
        }
        return sig_map
    }

    SaveCurrentItem(*) {
        this.SaveInputsToCurrentCmd()
        itemId := this.view.tv_alias.GetSelection()
        saved_key := ""
        if (itemId && this.tv_map.Has(itemId) && this.tv_map[itemId].type == "Item") {
            saved_info := this.tv_map[itemId]
            saved_key := this._BuildCmdCompositeKey(saved_info.category, saved_info.cmd)
        }

        orig_hk_map := this._BuildHotkeySignatureMap(this.model.original_commands_obj)
        curr_hk_map := this._BuildHotkeySignatureMap(AppSettings.commands_obj)
        hotkey_changed := false
        for key, sig in curr_hk_map {
            if (!orig_hk_map.Has(key)) {
                if (sig != "")
                    hotkey_changed := true
            } else if (orig_hk_map[key] != sig) {
                hotkey_changed := true
            }
            if (hotkey_changed)
                break
        }
        if (!hotkey_changed) {
            for key, sig in orig_hk_map {
                if (!curr_hk_map.Has(key) && sig != "") {
                    hotkey_changed := true
                    break
                }
            }
        }

        if (!this.model.flush_commands_json(AppSettings.commands_obj)) {
            return false
        }
        if (this.HasProp("_pending_move_origins") && IsObject(this._pending_move_origins))
            this._pending_move_origins.Clear()
        this.model.reset_commands_baseline()
        this.load_command_tree(this.view.edit_search.Value)

        if (saved_key != "") {
            for id, info in this.tv_map {
                if (info.type == "Item" && this._BuildCmdCompositeKey(info.category, info.cmd) == saved_key) {
                    this.view.tv_alias.Modify(id, "Select Vis")
                    this.on_command_tree_select(this.view.tv_alias, id)
                    break
                }
            }
        }
        this.CheckGlobalDirty()
        this.view.SB.SetText(hotkey_changed ? "已保存全部命令修改！请重新载入 UCLC 以应用最新热键配置。" : "已保存全部命令修改。")
        return true
    }

    BrowseEverything(*) {
        path := FileSelect(, , "请选择 Everything.exe", "程序 (*.exe)")
        if path {
            this.view.Edit_EverythingPath.Value := path
            this._FlushEverythingPath()
        }
    }

    OnEverythingPathChange(*) {
        if (this._loading_settings || !this.is_valid())
            return
        if (!this.HasProp("_everything_path_timer_fn") || !this._everything_path_timer_fn)
            this._everything_path_timer_fn := ObjBindMethod(this, "_FlushEverythingPath")
        AppSettings.RegisterPendingFlush("ui_everything_path", this._everything_path_timer_fn)
        SetTimer(this._everything_path_timer_fn, -350)
    }

    OnEverythingPathLoseFocus(*) {
        this._FlushEverythingPath()
    }

    OnEverythingPathClear(*) {
        if (this._loading_settings || !this.is_valid())
            return
        this.view.Edit_EverythingPath.Value := ""
        this.view.Edit_EverythingPath.Focus()
        if (this._FlushEverythingPath())
            this.view.SB.SetText("已清空 Everything 可执行文件路径")
    }

    _FlushEverythingPath() {
        AppSettings.UnregisterPendingFlush("ui_everything_path")
        if (this.HasProp("_everything_path_timer_fn") && this._everything_path_timer_fn)
            try SetTimer(this._everything_path_timer_fn, 0)
        if (this._loading_settings || !this.is_valid())
            return true
        path := Trim(this.view.Edit_EverythingPath.Value)
        old_path := String(AppSettings.Everything_Path)
        if (path == old_path)
            return true
        try {
            AppSettings.SaveConfigPatch("Everything", Map("Path", path))
        } catch Error as err {
            this.view.Edit_EverythingPath.Value := old_path
            this.ShowModalMsgBox("保存 Everything 路径失败：" . err.Message, "保存失败", "Icon! 16")
            return false
        }
        AppSettings.Everything_Path := path
        this._SyncDesktopExtrasRuntime()
        return true
    }

    CreateShortcut(*) {
        ShortcutManager.CreateDesktopShortcut()
    }

    BrowseConfigDir(*) {
        path := DirSelect("*" . AppSettings.ConfigDir, 3, "请选择自定义同步/备份目录 (支持网盘文件夹)")
        if !path
            return
        this._ApplyConfigDirSwitch(path)
    }

    ResetConfigDir(*) {
        this._ApplyConfigDirSwitch(AppSettings.DefaultConfigDir)
    }

    _EnsureCommandsDraftSettledForSwitch() {
        if (!this.HasProp("model") || !this.model || this.model.original_json_str == "")
            return true
        this.SaveInputsToCurrentCmd()
        if (!this.model.check_dirty(AppSettings.commands_obj))
            return true
        ans := this.ShowModalMsgBox(
            "「命令」页存在未保存的修改。切换配置目录或导入前请先处理：`n`n选择【是】保存命令修改后继续；`n选择【否】放弃未保存修改后继续；`n选择【取消】中止操作。",
            "未保存的命令修改",
            "YesNoCancel Icon?"
        )
        if (ans == "Cancel")
            return false
        if (ans == "Yes")
            return this.SaveCurrentItem()
        this.model.rollback_commands()
        return true
    }

    _RefreshAllAfterConfigReload(sb_msg := "") {
        this.model.init(false)
        this.LoadGeneralSettings()
        this.load_command_tree(this.view.edit_search.Value)
        this.CheckGlobalDirty()
        this.RefreshActionsList()
        SettingsController.RefreshUpdateNotice()
        if IsSet(ActionRegistry)
            try ActionRegistry.SyncResidents()
        if IsSet(HudRuntime)
            try HudRuntime.SyncWithSettings()
        this._SyncDesktopExtrasRuntime()
        if (sb_msg != "")
            this.view.SB.SetText(sb_msg)
    }

    _ApplyConfigDirSwitch(target_dir) {
        norm_target := AppSettings.NormalizeDirPath(target_dir)
        if (norm_target == "")
            norm_target := AppSettings.NormalizeDirPath(AppSettings.DefaultConfigDir)
        if (AppSettings.PathsEqual(norm_target, AppSettings.ConfigDir)) {
            this.view.SB.SetText("目标目录与当前配置目录相同，无需切换。")
            return
        }
        AppSettings.FlushPendingConfig()
        if (!this._EnsureCommandsDraftSettledForSwitch())
            return

        existing := AppSettings.HasExistingConfigFiles(norm_target)
        conflict_mode := "migrate"
        if (existing.has_config || existing.has_commands) {
            found_desc := (existing.has_config ? "config.json" : "")
                . ((existing.has_config && existing.has_commands) ? " 与 " : "")
                . (existing.has_commands ? existing.commands_file : "")
            ans := this.ShowModalMsgBox(
                "目标目录中已存在配置文件（" found_desc "）：`n" norm_target "`n`n"
                "选择【是】：加载目标目录现有配置并立即重载；`n"
                "选择【否】：用当前配置覆盖目标目录（先备份目标为 .bak）；`n"
                "选择【取消】：放弃切换。",
                "目标目录存在已有配置",
                "YesNoCancel Icon?"
            )
            if (ans == "Cancel")
                return
            conflict_mode := (ans == "Yes") ? "load" : "overwrite"
        }

        try {
            AppSettings.SaveConfigDir(norm_target, conflict_mode)
            msg := (conflict_mode == "load")
                ? "已切换并加载目标目录配置（若热键有变更请重载 UCLC 生效）。"
                : ((conflict_mode == "overwrite")
                    ? "已用当前配置覆盖目标目录并完成切换（原文件已备份为 .bak）。"
                    : "已迁移并切换至新的配置目录。")
            this._RefreshAllAfterConfigReload(msg)
        } catch Error as err {
            this.view.Edit_ConfigDir.Value := AppSettings.ConfigDir
            this.ShowModalMsgBox(err.Message, "切换配置目录失败", "Icon! 16")
        }
    }

    _IsHudPaneActive() {
        return this.is_valid() && this.view.tabs.Value == 2 && this.view.lb_integration.Value == 6
    }

    _HideHudPreview() {
        if IsSet(HudRuntime)
            try HudRuntime.HidePreview()
        this._hud_preview_hover := false
    }

    _ComputeHudPreviewAnchor(dock_mode := "cursor") {
        sx := 0, sy := 0, sw := 0, sh := 0
        if (this.is_valid())
            WinGetPos(&sx, &sy, &sw, &sh, this.view.Hwnd)
        fb_cx := (sw > 0) ? Round(sx + sw / 2) : Round(A_ScreenWidth / 2)
        fb_cy := (sh > 0) ? Round(sy + sh / 2) : Round(A_ScreenHeight / 2)
        fb_wa := DpiMonitorHelper.GetWorkAreaAtPoint(fb_cx, fb_cy)
        if (dock_mode == "bottom")
            return DpiMonitorHelper.ComputeCatiaBottomAnchor(0, DpiMonitorHelper.BOTTOM_LOGICAL_WIDTH, GdipLayeredRenderer.BOTTOM_INPUT_HEIGHT, fb_wa)

        prev := DetectHiddenWindows(false)
        target_rect := ""
        try {
            for hwnd in WinGetList("ahk_exe CNEXT.exe") {
                try {
                    if !DllCall("IsWindowVisible", "Ptr", hwnd)
                        continue
                    if (WinGetMinMax(hwnd) == -1)
                        continue
                    title := WinGetTitle(hwnd)
                    if !InStr(title, "CATIA")
                        continue
                    wx := 0, wy := 0, ww := 0, wh := 0
                    WinGetPos(&wx, &wy, &ww, &wh, hwnd)
                    if (ww > 0 && wh > 0) {
                        target_rect := { x: wx, y: wy, w: ww, h: wh }
                        break
                    }
                } catch {
                    continue
                }
            }
        } finally {
            DetectHiddenWindows(prev)
        }

        if !IsObject(target_rect) {
            target_rect := { x: fb_wa.left, y: fb_wa.top, w: fb_wa.right - fb_wa.left, h: fb_wa.bottom - fb_wa.top }
        }

        cx := Round(target_rect.x + target_rect.w / 2)
        cy := Round(target_rect.y + target_rect.h / 2)
        wa := DpiMonitorHelper.GetWorkAreaAtPoint(cx, cy)
        scale := (IsObject(wa) && wa.scale > 0) ? wa.scale : 1.0
        logical_w := GdipLayeredRenderer.LOGICAL_WIDTH
        logical_h := 36 + GdipLayeredRenderer.INPUT_GAP + (8 * GdipLayeredRenderer.ROW_H_FIRST + GdipLayeredRenderer.LIST_TOP_PAD * 2 + GdipLayeredRenderer.LIST_BOTTOM_BAR_H)
        total_w := Round(logical_w * scale)
        total_h := Round(logical_h * scale)
        ax := Max(wa.left, Min(Round(cx - total_w / 2), Max(wa.left, wa.right - total_w)))
        ay := Max(wa.top, Min(Round(cy - total_h / 2), Max(wa.top, wa.bottom - total_h)))
        return { x: ax, y: ay, scale: scale, work_area: wa }
    }

    _BuildHudPreviewState() {
        items := [{ alias: "L", desc: "直线", cmd_id: "CATLineHdr", is_ascii: true }, { alias: "P", desc: "点", cmd_id: "CATPointHdr", is_ascii: true }, { alias: "SK", desc: "草图", cmd_id: "CATSketcherHdr", is_ascii: true }, { alias: "PAD", desc: "凸台", cmd_id: "CATPrtPadHdr", is_ascii: true }, { alias: "PK", desc: "凹槽", cmd_id: "CATPrtPocketHdr", is_ascii: true }, { alias: "F", desc: "沿指定轴移动", cmd_id: "CATAifDirectManipulationHdr", is_ascii: true }, { alias: "GZ", desc: "等轴测视图", cmd_id: "CATAfrIsoViewHdr", is_ascii: true }, { alias: "M", desc: "测量间距", cmd_id: "CATMeasureBetweenHdr", is_ascii: false }
        ]
        return {
            query: "p",
            items: items,
            selected_idx: 1,
            scroll_offset: 0,
            total_count: 8,
            active_wb: "CATPrtWkb",
            active_wb_display: "PartDesign",
            status_text: "预览模式 · 保存后正式生效",
            click_through: true
        }
    }

    _UpdateHudPreview() {
        if (!this._IsHudPaneActive() || !this.view.Chk_HudEnabled.Value || !IsSet(HudRuntime))
            return
        this._SaveControlsToHudDraft(this._hud_editing_mode)
        dock_mode := this._GetSelectedHudDockMode()
        cur := this._hud_drafts.cursor
        bot := this._hud_drafts.bottom
        hint := this.view.Ddl_HudTextHint.Value == 2 ? 2 : 5
        norm := AppSettings.NormalizeHudConfig(
            1,
            this.view.Edit_HudFontSize.Value,
            cur.input, cur.list, cur.hover,
            hint,
            dock_mode,
            bot.input, bot.list, bot.hover
        )
        cfg := {
            dock_mode: norm.dock_mode,
            font_size: norm.font_size,
            input_alpha: 255 - norm.input_transparency,
            list_alpha: 255 - norm.list_transparency,
            hover_alpha: 255 - norm.hover_transparency,
            bottom_input_alpha: 255 - norm.bottom_input_transparency,
            bottom_list_alpha: 255 - norm.bottom_list_transparency,
            bottom_hover_alpha: 255 - norm.bottom_hover_transparency,
            text_hint: norm.text_hint
        }
        anchor := this._ComputeHudPreviewAnchor(dock_mode)
        state := this._BuildHudPreviewState()
        HudRuntime.ShowPreview(cfg, state, anchor, this._hud_preview_hover)
    }

    _InstallHoverSliderClamp() {
        if (!this.HasProp("view") || !this.view || !this.view.HasProp("Slider_HudHoverTransparency"))
            return
        hwnd := this.view.Slider_HudHoverTransparency.Hwnd
        if (!hwnd || this._hover_slider_cb)
            return
        cb := CallbackCreate(ObjBindMethod(this, "_HoverSliderSubclassProc"), "", 6)
        if (!cb)
            return
        if DllCall("comctl32\SetWindowSubclass", "Ptr", hwnd, "Ptr", cb, "UPtr", 1, "UPtr", 0, "Int") {
            this._hover_slider_cb := cb
            this._hover_slider_hwnd := hwnd
        } else {
            CallbackFree(cb)
        }
    }

    _RemoveHoverSliderClamp() {
        hwnd := this.HasProp("_hover_slider_hwnd") ? this._hover_slider_hwnd : 0
        cb := this.HasProp("_hover_slider_cb") ? this._hover_slider_cb : 0
        if (hwnd && cb)
            try DllCall("comctl32\RemoveWindowSubclass", "Ptr", hwnd, "Ptr", cb, "UPtr", 1, "Int")
        if (cb)
            try CallbackFree(cb)
        this._hover_slider_hwnd := 0
        this._hover_slider_cb := 0
    }

    _GetHoverSliderMax() {
        if (!this.HasProp("view") || !this.view)
            return 255
        it := Integer(this.view.Slider_HudInputTransparency.Value)
        lt := Integer(this.view.Slider_HudListTransparency.Value)
        return Max(0, Min(255, Min(it, lt)))
    }

    _GetSliderMaxPixelX(hwnd, max_val) {
        ; 直接复用达到 min(input, list) 的那根滑块的真实拇指中心像素，避免 DPI/主题舍入差 1px
        it := Integer(this.view.Slider_HudInputTransparency.Value)
        lt := Integer(this.view.Slider_HudListTransparency.Value)
        ref_hwnd := (it <= lt) ? this.view.Slider_HudInputTransparency.Hwnd : this.view.Slider_HudListTransparency.Hwnd
        th := Buffer(16, 0)
        if (ref_hwnd) {
            SendMessage(0x0419, 0, th.Ptr, ref_hwnd) ; TBM_GETTHUMBRECT
            if (NumGet(th, 8, "Int") > NumGet(th, 0, "Int"))
                return Ceil((NumGet(th, 0, "Int") + NumGet(th, 8, "Int")) / 2.0)
        }
        ch := Buffer(16, 0)
        SendMessage(0x041A, 0, ch.Ptr, hwnd) ; TBM_GETCHANNELRECT
        SendMessage(0x0419, 0, th.Ptr, hwnd)
        ch_left := NumGet(ch, 0, "Int")
        ch_right := NumGet(ch, 8, "Int")
        thumb_w := Max(0, NumGet(th, 8, "Int") - NumGet(th, 0, "Int"))
        usable := Max(0, (ch_right - ch_left) - thumb_w)
        return Ceil(ch_left + thumb_w / 2.0 + usable * max_val / 255.0)
    }

    _HoverSliderSubclassProc(hwnd, msg, wParam, lParam, uIdSubclass, dwRefData) {
        if (msg == 0x0082) { ; WM_NCDESTROY：仅摘除子类化，回调由 _release_all 释放
            try DllCall("comctl32\RemoveWindowSubclass", "Ptr", hwnd, "Ptr", this._hover_slider_cb, "UPtr", uIdSubclass, "Int")
            this._hover_slider_hwnd := 0
            return DllCall("comctl32\DefSubclassProc", "Ptr", hwnd, "UInt", msg, "UPtr", wParam, "Ptr", lParam, "Ptr")
        }
        if (msg == 0x0201 || (msg == 0x0200 && (wParam & 1))) { ; WM_LBUTTONDOWN 或左键拖拽 WM_MOUSEMOVE
            max_val := this._GetHoverSliderMax()
            if (max_val < 255) {
                x := (lParam << 48) >> 48
                y := lParam >> 16
                max_x := this._GetSliderMaxPixelX(hwnd, max_val)
                if (x > max_x)
                    lParam := ((y & 0xFFFF) << 16) | (max_x & 0xFFFF)
            }
            res := DllCall("comctl32\DefSubclassProc", "Ptr", hwnd, "UInt", msg, "UPtr", wParam, "Ptr", lParam, "Ptr")
            if (SendMessage(0x0400, 0, 0, hwnd) > max_val) { ; TBM_GETPOS 兜底截断
                SendMessage(0x0405, 1, max_val, hwnd) ; TBM_SETPOS
                this.OnHudTransparencyChange("hover")
            }
            return res
        }
        if (msg == 0x0100) { ; WM_KEYDOWN：右/下/PageUp/PageDown/End 超限时直接阻断
            max_val := this._GetHoverSliderMax()
            if (wParam == 0x27 || wParam == 0x28 || wParam == 0x22 || wParam == 0x23) {
                if (SendMessage(0x0400, 0, 0, hwnd) >= max_val)
                    return 0
            }
            res := DllCall("comctl32\DefSubclassProc", "Ptr", hwnd, "UInt", msg, "UPtr", wParam, "Ptr", lParam, "Ptr")
            if (SendMessage(0x0400, 0, 0, hwnd) > max_val)
                SendMessage(0x0405, 1, max_val, hwnd)
            return res
        }
        if (msg == 0x020A) { ; WM_MOUSEWHEEL：滚轮改变后立刻截断
            max_val := this._GetHoverSliderMax()
            res := DllCall("comctl32\DefSubclassProc", "Ptr", hwnd, "UInt", msg, "UPtr", wParam, "Ptr", lParam, "Ptr")
            if (SendMessage(0x0400, 0, 0, hwnd) > max_val)
                SendMessage(0x0405, 1, max_val, hwnd)
            return res
        }
        return DllCall("comctl32\DefSubclassProc", "Ptr", hwnd, "UInt", msg, "UPtr", wParam, "Ptr", lParam, "Ptr")
    }

    _GetTransparencyControls(source) {
        if (source == "input")
            return { sld: this.view.Slider_HudInputTransparency, edt: this.view.Txt_HudInputTransparencyVal }
        if (source == "list")
            return { sld: this.view.Slider_HudListTransparency, edt: this.view.Txt_HudListTransparencyVal }
        return { sld: this.view.Slider_HudHoverTransparency, edt: this.view.Txt_HudHoverTransparencyVal }
    }

    _GetSelectedHudDockMode() {
        return (this.view.Ddl_HudDockMode.Value == 2) ? "bottom" : "cursor"
    }

    _SaveControlsToHudDraft(mode) {
        mode := (mode == "bottom") ? "bottom" : "cursor"
        it := Integer(this.view.Slider_HudInputTransparency.Value)
        lt := Integer(this.view.Slider_HudListTransparency.Value)
        ht := Integer(this.view.Slider_HudHoverTransparency.Value)
        max_hover := Min(it, lt)
        if (ht > max_hover)
            ht := max_hover
        draft := this._hud_drafts.%mode%
        draft.input := it
        draft.list := lt
        draft.hover := ht
    }

    _ApplyHudDraftToControls(mode) {
        mode := (mode == "bottom") ? "bottom" : "cursor"
        draft := this._hud_drafts.%mode%
        it := Integer(draft.input)
        lt := Integer(draft.list)
        ht := Integer(draft.hover)
        max_hover := Min(it, lt)
        if (ht > max_hover)
            ht := max_hover
        was_loading := this._loading_settings
        this._loading_settings := true
        this._hud_transparency_syncing := true
        try {
            this.view.Slider_HudInputTransparency.Value := it
            this.view.Slider_HudListTransparency.Value := lt
            this.view.Slider_HudHoverTransparency.Value := ht
            this.view.Txt_HudInputTransparencyVal.Value := String(it)
            this.view.Txt_HudListTransparencyVal.Value := String(lt)
            this.view.Txt_HudHoverTransparencyVal.Value := String(ht)
            this.view.Txt_HudTransparencyScope.Text := (mode == "bottom") ? "当前编辑：贴边底边透明度" : "当前编辑：光标跟随透明度"
        } finally {
            this._hud_transparency_syncing := false
            this._loading_settings := was_loading
        }
    }

    _CaptureHudState() {
        return {
            enabled: this.view.Chk_HudEnabled.Value ? 1 : 0,
            font: String(this.view.Edit_HudFontSize.Value),
            dock_mode: this._hud_editing_mode,
            hint_idx: this.view.Ddl_HudTextHint.Value,
            drafts: {
                cursor: { input: this._hud_drafts.cursor.input, list: this._hud_drafts.cursor.list, hover: this._hud_drafts.cursor.hover },
                bottom: { input: this._hud_drafts.bottom.input, list: this._hud_drafts.bottom.list, hover: this._hud_drafts.bottom.hover }
            },
            statics: {
                enabled: AppSettings.HUD_Enabled,
                font_size: AppSettings.HUD_FontSize,
                input_transparency: AppSettings.HUD_InputTransparency,
                list_transparency: AppSettings.HUD_ListTransparency,
                hover_transparency: AppSettings.HUD_HoverTransparency,
                text_hint: AppSettings.HUD_TextHint,
                dock_mode: AppSettings.HUD_DockMode,
                bottom_input_transparency: AppSettings.HUD_BottomInputTransparency,
                bottom_list_transparency: AppSettings.HUD_BottomListTransparency,
                bottom_hover_transparency: AppSettings.HUD_BottomHoverTransparency
            }
        }
    }

    _RestoreHudState(snap) {
        if (!IsObject(snap) || !this.is_valid())
            return
        st := snap.statics
        AppSettings.HUD_Enabled := st.enabled
        AppSettings.HUD_FontSize := st.font_size
        AppSettings.HUD_InputTransparency := st.input_transparency
        AppSettings.HUD_ListTransparency := st.list_transparency
        AppSettings.HUD_HoverTransparency := st.hover_transparency
        AppSettings.HUD_TextHint := st.text_hint
        AppSettings.HUD_DockMode := st.dock_mode
        AppSettings.HUD_BottomInputTransparency := st.bottom_input_transparency
        AppSettings.HUD_BottomListTransparency := st.bottom_list_transparency
        AppSettings.HUD_BottomHoverTransparency := st.bottom_hover_transparency
        this._hud_drafts.cursor := { input: snap.drafts.cursor.input, list: snap.drafts.cursor.list, hover: snap.drafts.cursor.hover }
        this._hud_drafts.bottom := { input: snap.drafts.bottom.input, list: snap.drafts.bottom.list, hover: snap.drafts.bottom.hover }
        this._hud_editing_mode := snap.dock_mode
        was_loading := this._loading_settings
        this._loading_settings := true
        try {
            this.view.Chk_HudEnabled.Value := snap.enabled
            this.view.Edit_HudFontSize.Value := snap.font
            this.view.Ddl_HudDockMode.Choose(snap.dock_mode == "bottom" ? 2 : 1)
            this.view.Ddl_HudTextHint.Choose(snap.hint_idx)
            this._ApplyHudDraftToControls(snap.dock_mode)
        } finally {
            this._loading_settings := was_loading
        }
    }

    _BuildHudSettingsMap() {
        this._SaveControlsToHudDraft(this._hud_editing_mode)
        dock_mode := this._GetSelectedHudDockMode()
        cur := this._hud_drafts.cursor
        bot := this._hud_drafts.bottom
        hint := this.view.Ddl_HudTextHint.Value == 2 ? 2 : 5
        norm := AppSettings.NormalizeHudConfig(
            this.view.Chk_HudEnabled.Value ? 1 : 0,
            this.view.Edit_HudFontSize.Value,
            cur.input, cur.list, cur.hover,
            hint,
            dock_mode,
            bot.input, bot.list, bot.hover
        )
        return {
            norm: norm,
            map: Map(
                "Enabled", norm.enabled ? 1 : 0,
                "FontSize", Integer(norm.font_size),
                "InputTransparency", Integer(norm.input_transparency),
                "ListTransparency", Integer(norm.list_transparency),
                "HoverTransparency", Integer(norm.hover_transparency),
                "TextHint", Integer(norm.text_hint),
                "DockMode", String(norm.dock_mode),
                "BottomInputTransparency", Integer(norm.bottom_input_transparency),
                "BottomListTransparency", Integer(norm.bottom_list_transparency),
                "BottomHoverTransparency", Integer(norm.bottom_hover_transparency)
            )
        }
    }

    _ApplyHudNormToSettings(norm) {
        AppSettings.HUD_Enabled := norm.enabled ? 1 : 0
        AppSettings.HUD_FontSize := norm.font_size
        AppSettings.HUD_InputTransparency := norm.input_transparency
        AppSettings.HUD_ListTransparency := norm.list_transparency
        AppSettings.HUD_HoverTransparency := norm.hover_transparency
        AppSettings.HUD_TextHint := norm.text_hint
        AppSettings.HUD_DockMode := norm.dock_mode
        AppSettings.HUD_BottomInputTransparency := norm.bottom_input_transparency
        AppSettings.HUD_BottomListTransparency := norm.bottom_list_transparency
        AppSettings.HUD_BottomHoverTransparency := norm.bottom_hover_transparency
    }

    _RefreshHudPreviewAfterStateChange() {
        if (!this.is_valid())
            return
        if (this._IsHudPaneActive() && this.view.Chk_HudEnabled.Value)
            this._UpdateHudPreview()
        else
            this._HideHudPreview()
    }

    _PersistHudSettings(err_title := "HUD 设置") {
        built := this._BuildHudSettingsMap()
        norm := built.norm
        hud_map := built.map
        has_legacy_input := false
        has_legacy_list := false
        legacy_input := ""
        legacy_list := ""
        if (Type(AppSettings.config_obj) == "Map" && AppSettings.config_obj.Has("HUD") && Type(AppSettings.config_obj["HUD"]) == "Map") {
            hud_obj := AppSettings.config_obj["HUD"]
            if hud_obj.Has("InputAlpha") {
                has_legacy_input := true
                legacy_input := hud_obj["InputAlpha"]
                hud_obj.Delete("InputAlpha")
            }
            if hud_obj.Has("ListAlpha") {
                has_legacy_list := true
                legacy_list := hud_obj["ListAlpha"]
                hud_obj.Delete("ListAlpha")
            }
        }
        try {
            AppSettings.SaveConfigPatch("HUD", hud_map)
        } catch Error as err {
            if (Type(AppSettings.config_obj) == "Map" && AppSettings.config_obj.Has("HUD") && Type(AppSettings.config_obj["HUD"]) == "Map") {
                if has_legacy_input
                    AppSettings.config_obj["HUD"]["InputAlpha"] := legacy_input
                if has_legacy_list
                    AppSettings.config_obj["HUD"]["ListAlpha"] := legacy_list
            }
            if (this.HasProp("_hud_saved_state") && this._hud_saved_state) {
                this._RestoreHudState(this._hud_saved_state)
                this._RefreshHudPreviewAfterStateChange()
            }
            this.ShowModalMsgBox("保存 HUD 设置失败：" . err.Message, err_title, "Icon! 16")
            return false
        }
        this._ApplyHudNormToSettings(norm)
        if (this.is_valid())
            this._hud_saved_state := this._CaptureHudState()
        if IsSet(HudRuntime)
            try HudRuntime.SyncWithSettings()
        this._RefreshHudPreviewAfterStateChange()
        return true
    }

    _ScheduleHudSave() {
        if (this._loading_settings || this._hud_ui_loading || !this.is_valid())
            return
        if (!this.HasProp("_hud_save_timer_fn") || !this._hud_save_timer_fn)
            this._hud_save_timer_fn := ObjBindMethod(this, "_FlushHudConfig")
        AppSettings.RegisterPendingFlush("ui_hud_cfg", this._hud_save_timer_fn)
        SetTimer(this._hud_save_timer_fn, -350)
    }

    _FlushHudConfig() {
        AppSettings.UnregisterPendingFlush("ui_hud_cfg")
        if (this.HasProp("_hud_save_timer_fn") && this._hud_save_timer_fn)
            try SetTimer(this._hud_save_timer_fn, 0)
        if (this._loading_settings || !this.is_valid())
            return true
        return this._PersistHudSettings("HUD 设置")
    }

    OnHudDockModeChange(*) {
        if (this._hud_ui_loading || this._loading_settings || !this.is_valid())
            return
        this._SaveControlsToHudDraft(this._hud_editing_mode)
        new_mode := this._GetSelectedHudDockMode()
        this._hud_editing_mode := new_mode
        this._ApplyHudDraftToControls(new_mode)
        this._hud_preview_hover := false
        this._PersistHudSettings("HUD 设置")
    }

    OnHudTransparencyChange(source, *) {
        if (this._hud_transparency_syncing || this._loading_settings)
            return
        it := Integer(this.view.Slider_HudInputTransparency.Value)
        lt := Integer(this.view.Slider_HudListTransparency.Value)
        ht := Integer(this.view.Slider_HudHoverTransparency.Value)
        max_hover := Min(it, lt)
        this._hud_transparency_syncing := true
        try {
            if (ht > max_hover) {
                ht := max_hover
                this.view.Slider_HudHoverTransparency.Value := ht
            }
            this.view.Txt_HudInputTransparencyVal.Value := String(it)
            this.view.Txt_HudListTransparencyVal.Value := String(lt)
            this.view.Txt_HudHoverTransparencyVal.Value := String(ht)
        } finally {
            this._hud_transparency_syncing := false
        }
        this._SaveControlsToHudDraft(this._hud_editing_mode)
        if (!this._hud_ui_loading && this._IsHudPaneActive()) {
            if (source == "hover")
                this._hud_preview_hover := true
            else if (source == "input" || source == "list")
                this._hud_preview_hover := false
            this._UpdateHudPreview()
        }
        this._ScheduleHudSave()
    }

    OnHudTransparencyEditChange(source, *) {
        if (this._hud_transparency_syncing || this._hud_ui_loading || this._loading_settings)
            return
        pair := this._GetTransparencyControls(source)
        raw := Trim(String(pair.edt.Value))
        if (raw == "" || !RegExMatch(raw, "^\d+$"))
            return
        val := Integer(raw)
        if (val < 0 || val > 255)
            return
        it := Integer(this.view.Slider_HudInputTransparency.Value)
        lt := Integer(this.view.Slider_HudListTransparency.Value)
        if (source == "hover") {
            if (val > Min(it, lt))
                return
        }
        this._hud_transparency_syncing := true
        try {
            pair.sld.Value := val
            if (source == "input")
                it := val
            else if (source == "list")
                lt := val
            max_hover := Min(it, lt)
            if (Integer(this.view.Slider_HudHoverTransparency.Value) > max_hover) {
                this.view.Slider_HudHoverTransparency.Value := max_hover
                this.view.Txt_HudHoverTransparencyVal.Value := String(max_hover)
            }
        } finally {
            this._hud_transparency_syncing := false
        }
        this._SaveControlsToHudDraft(this._hud_editing_mode)
        if (this._IsHudPaneActive()) {
            if (source == "hover")
                this._hud_preview_hover := true
            else
                this._hud_preview_hover := false
            this._UpdateHudPreview()
        }
        this._ScheduleHudSave()
    }

    OnHudTransparencyEditCommit(source, *) {
        if (this._hud_transparency_syncing || this._hud_ui_loading || this._loading_settings || !this.is_valid())
            return
        pair := this._GetTransparencyControls(source)
        raw := Trim(String(pair.edt.Value))
        if (raw == "" || !RegExMatch(raw, "^\d+$"))
            val := Integer(pair.sld.Value)
        else
            val := Max(0, Min(255, Integer(raw)))
        it := Integer(this.view.Slider_HudInputTransparency.Value)
        lt := Integer(this.view.Slider_HudListTransparency.Value)
        ht := Integer(this.view.Slider_HudHoverTransparency.Value)
        if (source == "input")
            it := val
        else if (source == "list")
            lt := val
        else
            ht := val
        max_hover := Min(it, lt)
        if (ht > max_hover)
            ht := max_hover
        this._hud_transparency_syncing := true
        try {
            this.view.Slider_HudInputTransparency.Value := it
            this.view.Slider_HudListTransparency.Value := lt
            this.view.Slider_HudHoverTransparency.Value := ht
            this.view.Txt_HudInputTransparencyVal.Value := String(it)
            this.view.Txt_HudListTransparencyVal.Value := String(lt)
            this.view.Txt_HudHoverTransparencyVal.Value := String(ht)
        } finally {
            this._hud_transparency_syncing := false
        }
        this._SaveControlsToHudDraft(this._hud_editing_mode)
        if (this._IsHudPaneActive()) {
            if (source == "hover")
                this._hud_preview_hover := true
            else
                this._hud_preview_hover := false
        }
        this._FlushHudConfig()
    }

    OnHudEnabledClick(*) {
        if (this._hud_ui_loading || this._loading_settings || !this.is_valid())
            return
        this._PersistHudSettings("HUD 设置")
    }

    OnHudTextHintChange(*) {
        if (this._hud_ui_loading || this._loading_settings || !this.is_valid())
            return
        this._PersistHudSettings("HUD 设置")
    }

    OnHudFontSizeChange(*) {
        if (this._hud_ui_loading || this._loading_settings || !this.is_valid())
            return
        if (this._IsHudPaneActive())
            this._UpdateHudPreview()
        this._ScheduleHudSave()
    }

    OnHudFontSizeCommit(*) {
        if (this._hud_ui_loading || this._loading_settings || !this.is_valid())
            return
        this._FlushHudConfig()
    }

    OnTabChange(*) {
        AppSettings.FlushPendingConfig()
        if (!this._IsHudPaneActive())
            this._HideHudPreview()
    }

    OnIntegrationSelect(*) {
        idx := this.view.lb_integration.Value
        if (idx >= 1 && idx <= this.view.int_panes.Length)
            this.view.SwitchIntegrationPane(idx)
        AppSettings.FlushPendingConfig()
        if (idx != 6)
            this._HideHudPreview()
        if (idx == 7)
            this.RefreshActionsList()
    }

    _GetSelectedActionId() {
        row := this.view.Lv_Actions.GetNext(0, "F")
        if (!row)
            return ""
        return Trim(String(this.view.Lv_Actions.GetText(row, 4)))
    }

    RefreshActionsList(*) {
        if (!IsSet(ActionRegistry) || !this.is_valid())
            return
        if (ActionRegistry.actions.Count == 0)
            ActionRegistry.Init()
        prev_id := this._GetSelectedActionId()
        lv := this.view.Lv_Actions
        lv.Opt("-Redraw")
        try {
            lv.Delete()
            selected_row := 0
            for spec in ActionRegistry.ListAll() {
                id := spec.Has("id") ? String(spec["id"]) : ""
                name := spec.Has("name") ? String(spec["name"]) : id
                kind := (spec.Has("kind") && spec["kind"] == "resident") ? "常驻" : "触发"
                enabled := ActionRegistry.IsEnabled(id)
                st_text := enabled ? "已启用" : "已禁用"
                if (enabled && kind == "常驻") {
                    rst := ActionRegistry.GetResidentStatus(id)
                    st_text := rst.running ? "运行中" : "待机"
                }
                row_idx := lv.Add("", name, kind, st_text, id)
                if (prev_id != "" && id == prev_id)
                    selected_row := row_idx
            }
            if (selected_row > 0)
                lv.Modify(selected_row, "Select Focus Vis")
            else if (lv.GetCount() > 0)
                lv.Modify(1, "Select Focus")
        } finally {
            lv.Opt("+Redraw")
        }
        this.OnActionListSelect()
    }

    OnActionListSelect(*) {
        if (!IsSet(ActionRegistry) || !this.is_valid())
            return
        id := this._GetSelectedActionId()
        if (id == "") {
            this.view.Btn_ToggleAction.Text := "启用/禁用"
            this.view.Btn_ToggleAction.Enabled := false
            this.view.Btn_ConfigAction.Enabled := false
            this.view.Txt_ActionHint.Text := "选中一项查看说明、依赖与运行状态。"
            return
        }
        spec := ActionRegistry.Get(id)
        enabled := ActionRegistry.IsEnabled(id)
        this.view.Btn_ToggleAction.Enabled := true
        this.view.Btn_ToggleAction.Text := enabled ? "禁用" : "启用"
        this.view.Btn_ConfigAction.Enabled := ActionRegistry.HasConfigDialog(id)
        desc := (Type(spec) == "Map" && spec.Has("desc")) ? String(spec["desc"]) : ""
        extra := ""
        if (ActionRegistry.GetKind(id) == "resident") {
            rst := ActionRegistry.GetResidentStatus(id)
            extra := "`n状态：" . rst.text
        }
        this.view.Txt_ActionHint.Text := (desc != "" ? desc : id) . extra
    }

    OnToggleActionClick(*) {
        if (!IsSet(ActionRegistry) || !this.is_valid())
            return
        id := this._GetSelectedActionId()
        if (id == "")
            return
        next_state := !ActionRegistry.IsEnabled(id)
        ActionRegistry.SetEnabled(id, next_state)
        try {
            AppSettings.SaveActionStates()
        } catch Error as err {
            ActionRegistry.SetEnabled(id, !next_state)
            this.RefreshActionsList()
            this.ShowModalMsgBox("保存扩展状态失败：" . err.Message, "保存失败", "Icon! 16")
            return
        }
        ActionRegistry.SyncResidents()
        this.view.SB.SetText(Format("已{1}扩展：{2}", next_state ? "启用" : "禁用", id))
        this.RefreshActionsList()
    }

    OnConfigActionClick(*) {
        if (!IsSet(ActionRegistry) || !this.is_valid())
            return
        id := this._GetSelectedActionId()
        if (id == "")
            return
        res := ActionRegistry.OpenConfig(id, this.view.Hwnd)
        if (!res.ok)
            this.view.SB.SetText(res.message)
    }

    ShowModalMsgBox(text, title, options := "", owner_hwnd := 0) {
        target_owner := owner_hwnd ? owner_hwnd : (this.is_valid() ? this.view.Hwnd : 0)
        opt_str := Trim(String(options))
        if (target_owner && !InStr(opt_str, "Owner"))
            opt_str := Trim(opt_str . " Owner" . target_owner)
        return MsgBox(text, title, opt_str)
    }

    GetSelectedCatiaMode() {
        if (this.view.Rad_CatiaBifrost.Value)
            return "com_bifrost"
        if (this.view.Rad_CatiaStdCOM.Value)
            return "com_standard"
        return "legacy"
    }

    _SyncCatiaEngineUi() {
        mode := this.GetSelectedCatiaMode()
        is_bifrost := (mode == "com_bifrost")

        ; Bifrost 强制启用、AHK 模式不适用，均置灰并固定勾选态；仅标准 COM 可编辑
        ; 进入不可编辑模式前先记住用户偏好，切回标准 COM 时恢复
        if (mode != "com_standard" && !this.HasProp("comWbPref"))
            this.comWbPref := this.view.Chk_CatiaComWb.Value
        if (mode == "com_standard") {
            if this.HasProp("comWbPref") {
                this.view.Chk_CatiaComWb.Value := this.comWbPref
                this.DeleteProp("comWbPref")
            }
            this.view.Chk_CatiaComWb.Opt("-Disabled")
        } else {
            this.view.Chk_CatiaComWb.Value := is_bifrost ? 1 : 0
            this.view.Chk_CatiaComWb.Opt("+Disabled")
        }
        this.view.Btn_ConfigBifrost.Opt(is_bifrost ? "-Disabled" : "+Disabled")

        detail := CATIAConnector.get_status_detail(mode)
        this.view.Txt_CatiaComStatus.Text := detail.text
        this.view.Txt_HudInactiveTip.Text := "提示：HUD 仅在同时开启「启用 HUD」开关且通信接口为 Bifrost 时生效。"

        can_test := (mode == "com_standard") || (is_bifrost && A_PtrSize == 8 && CATIAConnector.get_bifrost_version() != "")
        this.view.Btn_TestCatiaCom.Opt(can_test ? "-Disabled" : "+Disabled")
    }

    _CaptureCatiaEngineUiState() {
        old_mode := AppSettings.CATIA_Engine_Mode
        return {
            mode: old_mode,
            use_com: AppSettings.CATIA_Use_COM,
            com_wb: AppSettings.CATIA_COM_Workbench,
            wb_enabled: (old_mode == "com_standard"),
            cfg_btn_enabled: (old_mode == "com_bifrost"),
            test_btn_enabled: (old_mode == "com_standard") || (old_mode == "com_bifrost" && A_PtrSize == 8 && CATIAConnector.get_bifrost_version() != ""),
            status_text: this.view.Txt_CatiaComStatus.Text,
            hud_tip_text: this.view.Txt_HudInactiveTip.Text,
            has_pref: this.HasProp("comWbPref"),
            pref: this.HasProp("comWbPref") ? this.comWbPref : ""
        }
    }

    _RestoreCatiaEngineUiState(snap) {
        AppSettings.CATIA_Engine_Mode := snap.mode
        AppSettings.CATIA_Use_COM := snap.use_com
        AppSettings.CATIA_COM_Workbench := snap.com_wb
        this.view.Rad_CatiaLegacy.Value := (snap.mode == "legacy") ? 1 : 0
        this.view.Rad_CatiaStdCOM.Value := (snap.mode == "com_standard") ? 1 : 0
        this.view.Rad_CatiaBifrost.Value := (snap.mode == "com_bifrost") ? 1 : 0
        if (snap.mode == "com_standard")
            this.view.Chk_CatiaComWb.Value := snap.com_wb ? 1 : 0
        else
            this.view.Chk_CatiaComWb.Value := (snap.mode == "com_bifrost") ? 1 : 0
        this.view.Chk_CatiaComWb.Opt(snap.wb_enabled ? "-Disabled" : "+Disabled")
        this.view.Btn_ConfigBifrost.Opt(snap.cfg_btn_enabled ? "-Disabled" : "+Disabled")
        this.view.Btn_TestCatiaCom.Opt(snap.test_btn_enabled ? "-Disabled" : "+Disabled")
        this.view.Txt_CatiaComStatus.Text := snap.status_text
        this.view.Txt_HudInactiveTip.Text := snap.hud_tip_text
        if snap.has_pref
            this.comWbPref := snap.pref
        else if this.HasProp("comWbPref")
            this.DeleteProp("comWbPref")
    }

    OnToggleCatiaEngine(*) {
        should_save := !this._loading_settings && this.is_valid()
        snap := should_save ? this._CaptureCatiaEngineUiState() : ""
        this._SyncCatiaEngineUi()
        if (!should_save)
            return

        mode := this.GetSelectedCatiaMode()
        norm_mode := AppSettings.NormalizeEngineMode(mode)
        use_com_flag := (norm_mode == "com_standard" || norm_mode == "com_bifrost") ? 1 : 0
        ; Bifrost 强制启用；AHK 模式不适用，保留原偏好值；标准 COM 采用勾选值
        if (norm_mode == "com_bifrost")
            wb_flag := 1
        else if (norm_mode == "legacy")
            wb_flag := AppSettings.CATIA_COM_Workbench ? 1 : 0
        else
            wb_flag := this.view.Chk_CatiaComWb.Value ? 1 : 0

        try {
            AppSettings.SaveConfigPatch("CATIAEngine", Map("Mode", norm_mode, "UseCOM", use_com_flag, "UseCOMWorkbench", wb_flag))
        } catch Error as err {
            this._RestoreCatiaEngineUiState(snap)
            this.ShowModalMsgBox("保存 CATIA 通信接口设置失败：" . err.Message, "保存失败", "Icon! 16")
            return
        }
        AppSettings.CATIA_Engine_Mode := norm_mode
        AppSettings.CATIA_Use_COM := use_com_flag
        AppSettings.CATIA_COM_Workbench := wb_flag
        if IsSet(HudRuntime)
            try HudRuntime.SyncWithSettings()
    }

    OnOpenBifrostConfigModal(*) {
        dlg := Gui("+Owner" . this.view.Hwnd . " -MinimizeBox -MaximizeBox", "Bifrost 桥接参数配置")
        this.view.Opt("+Disabled")
        UIFont.Apply(dlg)

        ver := CATIAConnector.get_bifrost_version()
        ver_line := ver != "" ? "Bifrost 版本：v" . ver : "未检测到 Bifrost64.dll"
        dlg.Add("Text", "x20 y16 w380 c0055AA", ver_line)
        dlg.Add("Text", "x20 y40 w380 c666666", "请输入目标进程内的 COM 工厂定位参数：")

        dlg.Add("Text", "x20 y68 w380", "目标模块名 (Target Module):")
        edit_mod := dlg.Add("Edit", "x20 y88 w380 h24", AppSettings.CATIA_Bifrost_Module)

        dlg.Add("Text", "x20 y122 w380", "工厂符号名 (Factory Symbol):")
        edit_sym := dlg.Add("Edit", "x20 y142 w380 h24", AppSettings.CATIA_Bifrost_Symbol)

        btn_scan := dlg.Add("Button", "x20 y182 w110 h28", "查找参数...")
        btn_scan.ToolTip := "从本机运行中的程序或文件夹中只读查找候选模块名与符号名"
        btn_save := dlg.Add("Button", "x220 y182 w85 h28 Default", "保存")
        btn_cancel := dlg.Add("Button", "x315 y182 w85 h28", "取消")

        closed := false
        close_modal(*) {
            if (closed)
                return
            closed := true
            this.view.Opt("-Disabled")
            dlg.Destroy()
            WinActivate(this.view.Hwnd)
        }

        on_save(*) {
            mod_val := Trim(edit_mod.Value)
            sym_val := Trim(edit_sym.Value)
            if ((mod_val == "") != (sym_val == "")) {
                this.ShowModalMsgBox("请完整填写目标模块名与工厂符号名。", "Bifrost 参数配置", 48, dlg.Hwnd)
                if (mod_val == "")
                    edit_mod.Focus()
                else
                    edit_sym.Focus()
                return
            }
            is_clearing := (mod_val == "" && sym_val == "")
            if this.model.save_bifrost_params(mod_val, sym_val) {
                close_modal()
                this._SyncCatiaEngineUi()
                this.RefreshActionsList()
                if (is_clearing)
                    this.view.SB.SetText("Bifrost 目标参数已清空，配置文件已覆盖为空。")
                else
                    this.view.SB.SetText("Bifrost 目标参数已保存并即时生效。")
            }
        }

        btn_scan.OnEvent("Click", (*) => (
            insts := CATIAConnector.enumerate_catia_instances(),
            this.OnOpenPEFactoryFinderModal(dlg, edit_mod, edit_sym, insts.Length > 0 ? insts[1].pid : 0)
        ))
        btn_save.OnEvent("Click", on_save)
        btn_cancel.OnEvent("Click", close_modal)
        dlg.OnEvent("Close", close_modal)
        dlg.OnEvent("Escape", close_modal)

        dlg.Show("w420 h226")
        edit_mod.Focus()
    }

    OnOpenPEFactoryFinderModal(parent_dlg, edit_mod, edit_sym, preferred_pid := 0) {
        dlg := Gui("+Owner" . parent_dlg.Hwnd . " -MinimizeBox -MaximizeBox", "查找连接参数")
        parent_dlg.Opt("+Disabled")
        UIFont.Apply(dlg)

        ; 顶部引导语：关联上一层参数配置窗口
        dlg.Add("Text", "x16 y12 w788 h18 c555555", "从本机查找「目标模块名」与「工厂符号名」，选中后自动填回「Bifrost 桥接参数配置」。")

        ; 条件区统一 3 列垂直对齐网格：标签 x16 | 输入 x118..702 | 操作按钮 x710..804
        ; 同行控件统一 y 与 h24（Text 加 +0x200 垂直居中，Radio 显式 h24 与输入框中线对齐）
        ; 两个 Radio 必须连续创建以归入同一 Win32 互斥组（紧随其后的控件加 Group 收尾）
        rad_pid := dlg.Add("Radio", "x16 y40 w96 h24 Group Checked", "运行中的程序")
        rad_offline := dlg.Add("Radio", "x16 y74 w96 h24", "本地文件夹")

        ddl_proc := dlg.Add("DropDownList", "x118 y40 w486 Group Choose0")
        edit_pid := dlg.Add("Edit", "x612 y40 w90 h24 Number", "")
        edit_pid.ToolTip := "当前选中程序的进程号 (PID)，也可手动输入"
        btn_refresh := dlg.Add("Button", "x710 y40 w94 h24", "刷新")

        edit_dir := dlg.Add("Edit", "x118 y74 w584 h24", "")
        btn_browse := dlg.Add("Button", "x710 y74 w94 h24", "浏览...")

        dlg.Add("Text", "x34 y108 w78 h24 +0x200", "筛选词")
        edit_kw := dlg.Add("Edit", "x118 y108 w160 h24", "Application")
        edit_kw.ToolTip := "按接口类型名筛选，留空显示全部兼容项（默认通用词 Application）"
        dlg.Add("Text", "x294 y108 w94 h24 +0x200", "组件名 (可选)")
        edit_progid := dlg.Add("Edit", "x394 y108 w308 h24", "")
        edit_progid.ToolTip := "仅离线模式可用：填写系统组件注册名 (ProgID)，未选文件夹时可自动定位"
        btn_scan := dlg.Add("Button", "x710 y108 w94 h24 Default", "开始扫描")

        ; 细灰分隔线（SS_ETCHEDHORZ）划分条件区与结果区
        dlg.Add("Text", "x16 y146 w788 h1 0x10")

        status_txt := dlg.Add("Text", "x16 y156 w788 h18 c444444", "点击「开始扫描」，从所选程序或文件夹中只读查找候选参数。")

        lv := dlg.Add("ListView", "x16 y180 w788 h220 Grid -Multi", ["模块名", "常驻", "接口类型", "符号名"])
        lv.ModifyCol(1, 135)
        lv.ModifyCol(2, 86)
        lv.ModifyCol(3, 130)
        lv.ModifyCol(4, 430)

        dlg.Add("Text", "x16 y416 w466 h18 cB00020", "扫描本身仅只读；点「测试选中项」会在目标进程内调用所选符号。")

        btn_test := dlg.Add("Button", "x490 y410 w104 h28", "测试选中项")
        btn_apply := dlg.Add("Button", "x602 y410 w100 h28", "填入并关闭")
        btn_close := dlg.Add("Button", "x710 y410 w94 h28", "取消")

        proc_list := []
        last_candidates := []
        scanning := false
        closed := false

        sync_source_state(*) {
            use_pid := (rad_pid.Value == 1)
            ddl_proc.Enabled := use_pid && !scanning
            btn_refresh.Enabled := use_pid && !scanning
            edit_pid.Enabled := use_pid && !scanning
            edit_dir.Enabled := !use_pid && !scanning
            btn_browse.Enabled := !use_pid && !scanning
            edit_progid.Enabled := !use_pid && !scanning
            btn_test.Enabled := !scanning && last_candidates.Length > 0
        }

        populate_procs(*) {
            keep_pid := preferred_pid
            cur_pid_str := Trim(edit_pid.Value)
            if (cur_pid_str != "") {
                try keep_pid := Integer(cur_pid_str)
            }
            proc_list := PEFactoryFinder.ListCandidateProcesses()
            items := []
            selected_idx := 0
            for idx, p in proc_list {
                short_title := StrLen(p.title) > 36 ? SubStr(p.title, 1, 36) . "..." : p.title
                items.Push(Format("{} [{}] - {}", p.exe_name != "" ? p.exe_name : "PID", p.pid, short_title))
                if (keep_pid > 0 && p.pid == keep_pid && selected_idx == 0)
                    selected_idx := idx
            }
            ddl_proc.Delete()
            if (items.Length > 0)
                ddl_proc.Add(items)
            if (selected_idx > 0) {
                ddl_proc.Choose(selected_idx)
                edit_pid.Value := String(proc_list[selected_idx].pid)
            }
        }

        on_proc_change(*) {
            idx := ddl_proc.Value
            if (idx >= 1 && idx <= proc_list.Length)
                edit_pid.Value := String(proc_list[idx].pid)
        }

        on_browse(*) {
            picked := DirSelect(edit_dir.Value, 0, "选择要查找的本地文件夹")
            if (picked != "")
                edit_dir.Value := picked
        }

        close_modal(*) {
            if (closed || scanning)
                return
            closed := true
            parent_dlg.Opt("-Disabled")
            dlg.Destroy()
            WinActivate(parent_dlg.Hwnd)
        }

        apply_selected(*) {
            if (scanning)
                return
            row := lv.GetNext(0)
            if (!row || row > last_candidates.Length) {
                this.ShowModalMsgBox("请先在列表中选中一行结果。", "查找连接参数", 48, dlg.Hwnd)
                return
            }
            cand := last_candidates[row]
            if (cand.abi_group != "hresult_outptr") {
                this.ShowModalMsgBox("所选结果不兼容当前接口，无法填入。", "查找连接参数", 48, dlg.Hwnd)
                return
            }
            edit_mod.Value := cand.module
            edit_sym.Value := cand.symbol
            close_modal()
        }

        on_scan(*) {
            if (scanning)
                return
            opts := {
                pid: 0,
                exe_path: "",
                dir: "",
                progid: "",
                keyword: Trim(edit_kw.Value),
                include_incompatible: false
            }
            if (rad_pid.Value == 1) {
                pid_str := Trim(edit_pid.Value)
                if (pid_str == "") {
                    this.ShowModalMsgBox("请选择运行中的程序或填写进程号。", "查找连接参数", 48, dlg.Hwnd)
                    edit_pid.Focus()
                    return
                }
                try opts.pid := Integer(pid_str)
                if (opts.pid <= 0) {
                    this.ShowModalMsgBox("进程号必须为正整数。", "查找连接参数", 48, dlg.Hwnd)
                    edit_pid.Focus()
                    return
                }
            } else {
                opts.dir := Trim(edit_dir.Value)
                opts.progid := Trim(edit_progid.Value)
                if (opts.dir == "" && opts.progid == "") {
                    this.ShowModalMsgBox("请选择本地文件夹，或填写可选的组件名 (ProgID)。", "查找连接参数", 48, dlg.Hwnd)
                    edit_dir.Focus()
                    return
                }
            }

            scanning := true
            btn_scan.Enabled := false
            btn_apply.Enabled := false
            btn_close.Enabled := false
            sync_source_state()
            lv.Delete()
            last_candidates := []
            status_txt.Value := "正在只读查找，请稍候..."
            Sleep(-1)

            res := ""
            try {
                res := PEFactoryFinder.Scan(opts, (idx, total, dll_name) => (
                    status_txt.Value := Format("正在检查 ({}/{})：{}", idx, total, dll_name),
                    Sleep(-1)
                ))
            } finally {
                scanning := false
                btn_scan.Enabled := true
                btn_apply.Enabled := true
                btn_close.Enabled := true
                sync_source_state()
            }

            if !IsObject(res) || !res.ok {
                err_msg := IsObject(res) ? res.err : "扫描异常"
                status_txt.Value := "查找失败：" . err_msg
                this.ShowModalMsgBox("查找失败：" . err_msg, "查找连接参数", 48, dlg.Hwnd)
                return
            }

            last_candidates := res.candidates
            lv.Opt("-Redraw")
            has_partial := false
            for c in last_candidates {
                if (c.total_instances > 1 && c.is_partial_loaded)
                    resident_txt := Format("{}/{} 延迟", c.loaded_instances, c.total_instances)
                else if (c.total_instances > 1)
                    resident_txt := Format("{}/{} 常驻", c.loaded_instances, c.total_instances)
                else if (c.total_instances == 1)
                    resident_txt := "单实例"
                else
                    resident_txt := "离线"
                if (c.is_partial_loaded)
                    has_partial := true
                lv.Add(, c.module, resident_txt, c.out_type, c.symbol)
            }
            lv.Opt("+Redraw")

            scope_label := (res.scope == "loaded_module") ? "当前程序" : "本地文件夹"
            sec_str := Format("{:.2f}", res.elapsed_ms / 1000.0)
            summary := Format("已查找{} · 检查 {} 个文件（跳过 {} 个），共 {} 项，找到 {} 个结果 · 耗时 {} 秒",
                scope_label, res.dll_count, res.read_errors, res.export_total, last_candidates.Length, sec_str)
            if (res.keyword_source == "rot_gettypeinfo")
                summary .= " · 已自动识别类型: " . res.keyword_used
            if (has_partial)
                summary .= " · 全实例常驻模块已置顶"
            status_txt.Value := summary
            sync_source_state()
        }

        on_test_selected(*) {
            if (scanning)
                return
            if (A_PtrSize != 8) {
                this.ShowModalMsgBox("测试连接需要 64 位运行环境。", "测试选中项", 48, dlg.Hwnd)
                return
            }
            row := lv.GetNext(0)
            if (!row || row > last_candidates.Length) {
                this.ShowModalMsgBox("请先在列表中选中要测试的一行结果。", "测试选中项", 48, dlg.Hwnd)
                return
            }
            cand := last_candidates[row]
            if (cand.abi_group != "hresult_outptr") {
                this.ShowModalMsgBox("所选结果不兼容，无法测试。", "测试选中项", 48, dlg.Hwnd)
                return
            }
            dll_path := CATIAConnector._resolve_dll_path()
            if (dll_path == "") {
                this.ShowModalMsgBox("未找到 Bifrost64.dll，无法执行测试。", "测试选中项", 48, dlg.Hwnd)
                return
            }
            instances := CATIAConnector.enumerate_catia_instances()
            if (instances.Length == 0) {
                this.ShowModalMsgBox("未检测到运行中的目标实例。", "测试选中项", 48, dlg.Hwnd)
                return
            }

            warn := Format("即将尝试用以下参数连接程序（共 {} 个实例）：`n`n模块：{}`n符号：{}`n`n如果不匹配，可能导致程序异常或闪退。请先保存重要文件，是否继续？",
                instances.Length, cand.module, cand.symbol)
            if (this.ShowModalMsgBox(warn, "确认测试选中项", "YesNo Icon? Default2", dlg.Hwnd) != "Yes")
                return

            scanning := true
            btn_scan.Enabled := false
            btn_apply.Enabled := false
            btn_close.Enabled := false
            sync_source_state()
            status_txt.Value := Format("正在测试 {}（共 {} 个实例）...", cand.module, instances.Length)
            Sleep(-1)

            res := ""
            try {
                res := this._run_bifrost_instances_test(cand.module, cand.symbol, true, dlg.Hwnd, instances)
            } finally {
                scanning := false
                btn_scan.Enabled := true
                btn_apply.Enabled := true
                btn_close.Enabled := true
                sync_source_state()
            }
            if IsObject(res)
                status_txt.Value := Format("测试完成：成功 {} / {} 个实例", res.ok_count, res.total)
        }

        rad_pid.OnEvent("Click", sync_source_state)
        rad_offline.OnEvent("Click", sync_source_state)
        btn_refresh.OnEvent("Click", populate_procs)
        ddl_proc.OnEvent("Change", on_proc_change)
        btn_browse.OnEvent("Click", on_browse)
        btn_scan.OnEvent("Click", on_scan)
        btn_test.OnEvent("Click", on_test_selected)
        btn_apply.OnEvent("Click", apply_selected)
        lv.OnEvent("DoubleClick", apply_selected)
        btn_close.OnEvent("Click", close_modal)
        dlg.OnEvent("Close", close_modal)
        dlg.OnEvent("Escape", close_modal)

        populate_procs()
        sync_source_state()
        dlg.Show("w820 h452")
    }

    _run_bifrost_instances_test(module_name := "", factory_symbol := "", use_temp_bridge := false, owner_hwnd := 0, instances := "") {
        ver := CATIAConnector.get_bifrost_version()
        ver_header := "模式：Bifrost（多实例）`nBifrost DLL 版本：" . (ver != "" ? "v" . ver : "未知") . "`n"
        if (!use_temp_bridge) {
            if (!CATIAConnector.has_bifrost_config()) {
                this.ShowModalMsgBox(ver_header . "`n尚未配置 Bifrost 目标参数，请先点击【配置参数...】完成填写。", "CATIA 通信接口测试（Bifrost）", 48, owner_hwnd)
                return { ok_count: 0, total: 0 }
            }
            if !CATIAConnector.is_available("com_bifrost") {
                this.ShowModalMsgBox(ver_header . "`nBifrost 组件未就绪：" . CATIAConnector.get_last_error("com_bifrost"), "CATIA 通信接口测试（Bifrost）", 48, owner_hwnd)
                return { ok_count: 0, total: 0 }
            }
        }

        if !IsObject(instances)
            instances := CATIAConnector.enumerate_catia_instances()
        if (instances.Length == 0) {
            this.ShowModalMsgBox(ver_header . "`n未检测到运行中的 CATIA 实例。", "CATIA 通信接口测试（Bifrost）", 48, owner_hwnd)
            return { ok_count: 0, total: 0 }
        }

        bridge := ""
        app := ""
        ok_count := 0
        lines := ver_header . "检测到 " . instances.Length . " 个 CATIA 实例：`n"
        try {
            if (use_temp_bridge) {
                dll_path := CATIAConnector._resolve_dll_path()
                if (dll_path == "") {
                    this.ShowModalMsgBox(ver_header . "`n未找到 Bifrost64.dll。", "CATIA 通信接口测试（Bifrost）", 48, owner_hwnd)
                    return { ok_count: 0, total: instances.Length }
                }
                bridge := BifrostBridge(dll_path, module_name, factory_symbol, BifrostBridge.FLAG_BORROWED_PTR, 1500, 0)
            }
            for inst in instances {
                app := use_temp_bridge ? bridge.get_by_pid(inst.pid, 1500) : CATIAConnector.get_app_by_hwnd(inst.hwnd, 0, "com_bifrost")
                if (!app) {
                    err_txt := use_temp_bridge ? CATIAConnector.format_bifrost_error(bridge.get_last_error(inst.pid), bridge.get_last_hr(inst.pid)) : CATIAConnector.get_last_error("com_bifrost")
                    lines .= Format("`n• PID {}：连接失败（{}）", inst.pid, err_txt)
                    continue
                }
                ok_count++
                wb := ""
                doc := "<无活动文档>"
                try wb := app.GetWorkbenchId()
                try doc := app.ActiveDocument.Name
                lines .= Format("`n• PID {}：[Bifrost] 已连通 | 工作台={} | 文档={}", inst.pid, wb != "" ? wb : "-", doc)
                app := ""
            }
        } catch Error as e {
            lines .= "`n• 测试异常：" . e.Message
        } finally {
            ; 先释放 COM 代理再释放临时 BifrostBridge，防止提前卸载 DLL
            app := ""
            bridge := ""
        }
        if (use_temp_bridge)
            lines .= "`n`n提示：本次测试未保存配置；如需使用，请点「填入并关闭」并回上一窗口保存。"
        this.ShowModalMsgBox(lines, "CATIA 通信接口测试（Bifrost）", 64, owner_hwnd)
        return { ok_count: ok_count, total: instances.Length }
    }

    OnTestCatiaCom(*) {
        mode := this.GetSelectedCatiaMode()
        if (mode == "legacy") {
            this.ShowModalMsgBox("当前选择的是 AHK / Power-Input 窗口通道，无需 COM 握手。", "CATIA 通信接口测试", 64)
            return
        }

        if (mode == "com_standard") {
            res := CATIAConnector.inspect_standard_instances()
            if (res.instances.Length == 0) {
                this.ShowModalMsgBox("未检测到运行中的 CATIA 实例。", "CATIA 通信接口测试（标准 COM）", 48)
                return
            }
            lines := "模式：COM 接口（标准单实例）`n检测到 " . res.instances.Length . " 个 CATIA 实例：`n"
            for item in res.instances {
                if (item.channel == "COM") {
                    lines .= Format("`n• PID {}：[COM] 已连通 | 工作台={} | 文档={}", item.pid, item.wb != "" ? item.wb : "-", item.doc)
                } else {
                    lines .= Format("`n• PID {}：[Power-Input 降级] 非 ROT 注册实例，自动回退传统通道", item.pid)
                }
            }
            if (res.err != "") {
                lines .= "`n`nROT 状态：" . res.err
                lines .= "`n提示：当前已全部自动降级为 Power-Input；当新 CATIA 实例注册进 ROT 后将自动接管 COM。"
            } else if (res.instances.Length > 1) {
                lines .= "`n`n说明：仅首个注册实例走 COM，其余实例自动降级 Power-Input；原注册实例关闭后将自动失效并重探测新注册实例。如需全实例隔离请切换至 Bifrost。"
            }
            this.ShowModalMsgBox(lines, "CATIA 通信接口测试（标准 COM）", 64)
            return
        }

        ; 模式 3：Bifrost（多实例）
        this._run_bifrost_instances_test()
    }

    OnToggleAutoIME(*) {
        enabled := this.view.Chk_AutoIME.Value
        this.view.Btn_ManageIME.Opt(enabled ? "-Disabled" : "+Disabled")
    }

    OnAutoIMEClick(*) {
        if (this._loading_settings || !this.is_valid())
            return
        val := this.view.Chk_AutoIME.Value ? 1 : 0
        old := AppSettings.AutoIME_Enabled ? 1 : 0
        try {
            AppSettings.SaveConfigPatch("AutoIME", Map("Enabled", val))
        } catch Error as err {
            this.view.Chk_AutoIME.Value := old
            AppSettings.AutoIME_Enabled := old
            this.OnToggleAutoIME()
            this.ShowModalMsgBox("保存输入法自动切换设置失败：" . err.Message, "保存失败", "Icon! 16")
            return
        }
        AppSettings.AutoIME_Enabled := val
        this.OnToggleAutoIME()
    }

    OnCatiaMButtonClick(*) {
        if (this._loading_settings || !this.is_valid())
            return
        val := this.view.Chk_CatiaMButton.Value ? 1 : 0
        old := (AppSettings.config_obj.Has("CatiaMButton") && Type(AppSettings.config_obj["CatiaMButton"]) == "Map" && AppSettings.config_obj["CatiaMButton"].Has("Enabled"))
            ? AppSettings.ToBoolInt(AppSettings.config_obj["CatiaMButton"]["Enabled"], 0)
            : 0
        try {
            AppSettings.SaveConfigPatch("CatiaMButton", Map("Enabled", val))
        } catch Error as err {
            this.view.Chk_CatiaMButton.Value := old
            this.ShowModalMsgBox("保存 CATIA 中键增强设置失败：" . err.Message, "保存失败", "Icon! 16")
            return
        }
    }

    OnEverythingEnabledClick(*) {
        if (this._loading_settings || !this.is_valid())
            return
        val := this.view.Chk_Everything.Value ? 1 : 0
        old := AppSettings.Everything_Enabled ? 1 : 0
        try {
            AppSettings.SaveConfigPatch("Everything", Map("Enabled", val))
        } catch Error as err {
            this.view.Chk_Everything.Value := old
            AppSettings.Everything_Enabled := old
            this.ShowModalMsgBox("保存 Everything 设置失败：" . err.Message, "保存失败", "Icon! 16")
            return
        }
        AppSettings.Everything_Enabled := val
        this._SyncDesktopExtrasRuntime()
    }

    OnVolumeClick(*) {
        if (this._loading_settings || !this.is_valid())
            return
        val := this.view.Chk_Volume.Value ? 1 : 0
        old := AppSettings.Volume_Enabled ? 1 : 0
        try {
            AppSettings.SaveConfigPatch("Volume", Map("Enabled", val))
        } catch Error as err {
            this.view.Chk_Volume.Value := old
            AppSettings.Volume_Enabled := old
            this.ShowModalMsgBox("保存音量快捷键设置失败：" . err.Message, "保存失败", "Icon! 16")
            return
        }
        AppSettings.Volume_Enabled := val
        this._SyncDesktopExtrasRuntime()
    }

    _SyncDesktopExtrasRuntime() {
        if (IsSet(UCLCApp) && HasMethod(UCLCApp, "SyncDesktopExtras")) {
            try {
                UCLCApp.SyncDesktopExtras()
            } catch Error as e {
                Logger.info("热重载桌面增强模块失败：" . e.Message)
            }
        }
    }

    OnShowImeGuide(owner_hwnd := 0, *) {
        msg := "【前提条件】`n`n"
            . "需在 Windows 语言设置中添加并启用英文输入法（如：英语(美国) - 美式键盘）。`n`n"
            . "提示：单语言中文输入法无法自动切换中英文。"
        this.ShowModalMsgBox(msg, "UCLC - 输入法自动切换", "Iconi", IsInteger(owner_hwnd) ? owner_hwnd : 0)
    }

    OnOpenImeRulesModal(*) {
        dlg := Gui("+Owner" this.view.hwnd " -MinimizeBox -MaximizeBox", "管理输入法自动切换规则")
        UIFont.Apply(dlg)
        this.view.Opt("+Disabled")

        dlg.Add("Text", "x20 y15 w350 h20 cBlue", "规则列表：当匹配的进程窗口激活时自动切换至英文")
        lv_rules := dlg.Add("ListView", "x20 y40 w350 h200 Grid -Multi", ["软件名称", "进程名称 (exe)"])
        lv_rules.ModifyCol(1, 140)
        lv_rules.ModifyCol(2, 205)

        if AppSettings.config_obj.Has("AutoIME") {
            for label, exe in AppSettings.config_obj["AutoIME"] {
                if (label != "Enabled") {
                    lv_rules.Add("", label, exe)
                }
            }
        }

        btn_add := dlg.Add("Button", "x385 y40 w110 h28", "添加规则")
        btn_del := dlg.Add("Button", "x385 y80 w110 h28", "删除规则")
        btn_edit := dlg.Add("Button", "x385 y120 w110 h28", "修改规则")

        link_guide := dlg.Add("Link", "x20 y255 w350 h20 cGray", "说明：需在 Windows 中已添加英文输入法（<a id=`"guide`">查看前提</a>）。")

        btn_save_rules := dlg.Add("Button", "x385 y250 w110 h30 Default", "保存并关闭")

        close_rules_dlg(*) {
            this.view.Opt("-Disabled")
            dlg.Destroy()
        }

        do_save_rules(*) {
            enabled_int := AppSettings.AutoIME_Enabled ? 1 : 0
            if (Type(AppSettings.config_obj) == "Map" && AppSettings.config_obj.Has("AutoIME") && Type(AppSettings.config_obj["AutoIME"]) == "Map" && AppSettings.config_obj["AutoIME"].Has("Enabled")) {
                enabled_int := AppSettings.ToBoolInt(AppSettings.config_obj["AutoIME"]["Enabled"], AppSettings.AutoIME_Enabled)
            }
            auto_ime_map := Map()
            auto_ime_map["Enabled"] := enabled_int
            loop lv_rules.GetCount() {
                label := lv_rules.GetText(A_Index, 1)
                exe := lv_rules.GetText(A_Index, 2)
                if (label != "" && exe != "" && label != "Enabled") {
                    auto_ime_map[label] := exe
                }
            }
            had_auto := Type(AppSettings.config_obj) == "Map" && AppSettings.config_obj.Has("AutoIME")
            prev_auto := had_auto ? AppSettings._DeepClone(AppSettings.config_obj["AutoIME"]) : ""
            if (Type(AppSettings.config_obj) != "Map")
                AppSettings.config_obj := Map()
            AppSettings.config_obj["AutoIME"] := auto_ime_map
            try {
                AppSettings.FlushConfig()
            } catch Error as err {
                if (had_auto)
                    AppSettings.config_obj["AutoIME"] := prev_auto
                else
                    AppSettings.config_obj.Delete("AutoIME")
                this.ShowModalMsgBox("保存输入法规则失败：" . err.Message, "UCLC - 输入法自动切换", "Icon! 16", dlg.Hwnd)
                return
            }
            try WindowManager.add_group_by_exe("group_autoime", "AutoIME")
            this.OnToggleAutoIME()
            this.view.SB.SetText("输入法规则已保存（新增进程已生效，删除项将在重载 UCLC 后生效）。")
            close_rules_dlg()
        }

        do_add(*) => this.show_auto_ime_modal("", "", 0, lv_rules, dlg)

        do_edit(*) {
            row := lv_rules.GetNext(0)
            if (row == 0) {
                this.ShowModalMsgBox("请先在表格中选择要修改的规则！", "UCLC - 输入法自动切换", "Iconi", dlg.Hwnd)
                return
            }
            label := lv_rules.GetText(row, 1)
            exe := lv_rules.GetText(row, 2)
            this.show_auto_ime_modal(label, exe, row, lv_rules, dlg)
        }

        do_del(*) {
            row := lv_rules.GetNext(0)
            if (row == 0) {
                this.ShowModalMsgBox("请先在表格中选择要删除的规则！", "UCLC - 输入法自动切换", "Iconi", dlg.Hwnd)
                return
            }
            label := lv_rules.GetText(row, 1)
            if (this.ShowModalMsgBox("确定移除 " label " 的输入法切换规则？", "UCLC - 输入法自动切换", "YesNo Icon?", dlg.Hwnd) == "Yes") {
                lv_rules.Delete(row)
            }
        }

        btn_add.OnEvent("Click", do_add)
        btn_edit.OnEvent("Click", do_edit)
        btn_del.OnEvent("Click", do_del)
        lv_rules.OnEvent("DoubleClick", do_edit)
        link_guide.OnEvent("Click", (*) => this.OnShowImeGuide(dlg.Hwnd))
        btn_save_rules.OnEvent("Click", do_save_rules)
        dlg.OnEvent("Close", close_rules_dlg)
        dlg.OnEvent("Escape", close_rules_dlg)

        dlg.Show("w515 h300")
    }

    show_auto_ime_modal(default_label := "", default_exe := "", edit_row := 0, target_lv := 0, parent_dlg := 0) {
        title := edit_row > 0 ? "修改规则" : "添加规则"
        owner_hwnd := parent_dlg ? parent_dlg.Hwnd : this.view.hwnd
        dlg := Gui("+Owner" owner_hwnd " -MinimizeBox -MaximizeBox", title)
        UIFont.Apply(dlg)
        if parent_dlg
            parent_dlg.Opt("+Disabled")
        else
            this.view.Opt("+Disabled")

        dlg.Add("Text", "x15 y20 w64 h20 Right", "软件名称:")
        edit_label := dlg.Add("Edit", "x85 y16 w240 h24", default_label)

        dlg.Add("Text", "x15 y55 w64 h20 Right", "进程名称:")
        edit_exe := dlg.Add("Edit", "x85 y51 w240 h24 ReadOnly", default_exe)

        btn_capture := dlg.Add("Button", "x85 y83 w240 h26", "指定目标程序")

        close_dlg(*) {
            if parent_dlg
                parent_dlg.Opt("-Disabled")
            else
                this.view.Opt("-Disabled")
            dlg.Destroy()
        }

        do_capture(*) {
            dlg.Hide()
            ToolTip("请左键点击目标软件窗口以获取进程名称 (按 Esc 取消)...")

            cancelled := false
            loop {
                if GetKeyState("Escape", "P") {
                    cancelled := true
                    break
                }
                if GetKeyState("LButton", "P") {
                    break
                }
                Sleep 20
            }
            ToolTip()

            if (cancelled) {
                dlg.Show()
                WinActivate(dlg.Hwnd)
                return
            }

            KeyWait("LButton")
            MouseGetPos , , &target_hwnd
            if (target_hwnd) {
                try {
                    exe_name := WinGetProcessName(target_hwnd)
                    if (exe_name != "") {
                        if (StrLower(exe_name) == "explorer.exe") {
                            this.ShowModalMsgBox("不能选择桌面或系统资源管理器！", "UCLC - 输入法自动切换", "Iconi", dlg.Hwnd)
                        } else {
                            edit_exe.Value := exe_name
                            if (edit_label.Value == "") {
                                edit_label.Value := RegExReplace(exe_name, "(?i)\.exe$", "")
                            }
                        }
                    }
                }
            }
            dlg.Show()
            WinActivate(dlg.Hwnd)
            btn_confirm.Focus()
        }

        do_confirm(*) {
            label := Trim(edit_label.Value)
            exe := Trim(edit_exe.Value)
            if (label == "") {
                this.ShowModalMsgBox("请输入软件名称！", "UCLC - 输入法自动切换", "Iconi", dlg.Hwnd)
                edit_label.Focus()
                return
            }
            if (exe == "") {
                this.ShowModalMsgBox("请点击【指定目标程序】以获取进程名称！", "UCLC - 输入法自动切换", "Iconi", dlg.Hwnd)
                return
            }

            if (edit_row > 0 && target_lv) {
                target_lv.Modify(edit_row, "", label, exe)
            } else if target_lv {
                target_lv.Add("", label, exe)
            }
            close_dlg()
        }

        btn_capture.OnEvent("Click", do_capture)
        btn_confirm := dlg.Add("Button", "x85 y118 w110 h28 Default", "确认")
        btn_cancel := dlg.Add("Button", "x215 y118 w110 h28", "取消")

        btn_confirm.OnEvent("Click", do_confirm)
        btn_cancel.OnEvent("Click", close_dlg)
        dlg.OnEvent("Close", close_dlg)
        dlg.OnEvent("Escape", close_dlg)

        dlg.Show("w345 h158")
        if (default_label == "")
            edit_label.Focus()
        else
            btn_confirm.Focus()
    }

    OnStartupClick(*) {
        if (this._loading_settings || !this.is_valid())
            return
        val := this.view.Chk_Startup.Value ? 1 : 0
        old := AppSettings.Startup_Enabled ? 1 : 0
        ok := StartupManager.SetStartup(val ? true : false)
        if (!ok) {
            this.view.Chk_Startup.Value := old
            this.ShowModalMsgBox("设置开机自动启动失败，请检查系统权限或启动文件夹是否可写。", "设置失败", "Icon! 16")
            return
        }
        try {
            AppSettings.SaveConfigPatch("General", Map("Startup", val))
        } catch Error as err {
            try StartupManager.SetStartup(old ? true : false)
            this.view.Chk_Startup.Value := old
            AppSettings.Startup_Enabled := old
            this.ShowModalMsgBox("保存开机自动启动设置失败：" . err.Message, "保存失败", "Icon! 16")
            return
        }
        AppSettings.Startup_Enabled := val
    }

    OnDesktopShortcutClick(*) {
        if (this._loading_settings || !this.is_valid())
            return
        val := this.view.Chk_DesktopShortcut.Value ? 1 : 0
        old := AppSettings.DesktopShortcut_Enabled ? 1 : 0
        lnk_path := A_Desktop "\UCLC.lnk"
        ok := true
        if (val) {
            ok := ShortcutManager.CreateDesktopShortcut() && FileExist(lnk_path) != ""
        } else {
            if (FileExist(lnk_path)) {
                try FileDelete(lnk_path)
                catch Error as err {
                    ok := false
                }
            }
            if (ok && FileExist(lnk_path))
                ok := false
        }
        if (!ok) {
            this.view.Chk_DesktopShortcut.Value := old
            this.ShowModalMsgBox("设置桌面快捷方式失败，请检查桌面目录是否可写。", "设置失败", "Icon! 16")
            return
        }
        try {
            AppSettings.SaveConfigPatch("General", Map("DesktopShortcut", val))
        } catch Error as err {
            if (old) {
                try ShortcutManager.CreateDesktopShortcut()
            } else {
                if (FileExist(lnk_path)) {
                    try FileDelete(lnk_path)
                }
            }
            this.view.Chk_DesktopShortcut.Value := old
            AppSettings.DesktopShortcut_Enabled := old
            this.ShowModalMsgBox("保存桌面快捷方式设置失败：" . err.Message, "保存失败", "Icon! 16")
            return
        }
        AppSettings.DesktopShortcut_Enabled := val
    }

    OnUpdaterEnabledClick(*) {
        if (this._loading_settings || !this.is_valid())
            return
        val := this.view.Chk_Updater.Value ? 1 : 0
        old := AppSettings.Updater_Enabled ? 1 : 0
        try {
            AppSettings.SaveConfigPatch("Updater", Map("Enabled", val))
        } catch Error as err {
            this.view.Chk_Updater.Value := old
            AppSettings.Updater_Enabled := old
            this.ShowModalMsgBox("保存自动更新设置失败：" . err.Message, "保存失败", "Icon! 16")
            return
        }
        AppSettings.Updater_Enabled := val
        if (!val) {
            try StateManager.Set("AvailableUpdateVersion", "")
            try StateManager.Set("LastPromptVersion", "")
            try StateManager.Set("LastPromptDate", "")
            try StateManager.Set("LastCheckTime", "")
            SettingsController.RefreshUpdateNotice()
            if IsSet(add_coustom_tray_menu)
                try add_coustom_tray_menu()
        }
    }

    OnUpdaterChannelChange(*) {
        if (this._loading_settings || !this.is_valid())
            return
        new_channel := InStr(this.view.Ddl_UpdaterChannel.Text, "预览") ? "Preview" : "Release"
        if (new_channel != AppSettings.Updater_Channel) {
            try {
                AppSettings.SaveUpdaterConfig("Channel", new_channel)
            } catch Error as err {
                this.view.Ddl_UpdaterChannel.Choose(AppSettings.Updater_Channel == "Preview" ? 2 : 1)
                this.ShowModalMsgBox("保存更新分支失败：" . err.Message, "保存失败", "Icon! 16")
                return
            }
            try StateManager.Set("AvailableUpdateVersion", "")
            try StateManager.Set("LastPromptVersion", "")
            try StateManager.Set("LastPromptDate", "")
            try StateManager.Set("LastCheckTime", "")
            SettingsController.RefreshUpdateNotice()
            if (this.view.Chk_Updater.Value) {
                SetTimer(() => UCLCUpdater.CheckForUpdate(false), -100)
            }
        }
        if (new_channel == "Preview")
            this.view.SB.SetText("  预览版 — 适合尝鲜，优先体验最新功能与修复。")
        else
            this.view.SB.SetText("  稳定版 — 推荐日常使用。")
    }

    OnViewUpdateClick(*) {
        avail_ver := StateManager.Get("AvailableUpdateVersion", "")
        if (avail_ver != "") {
            ShowUpdateGUI(avail_ver, AppSettings.Version, StateManager.Get("LatestReleaseNotes", "暂无更新说明。"), StateManager.Get("LatestDownloadUrl", ""), this.view)
        } else {
            UCLCUpdater.CheckForUpdate(true, this.view)
        }
    }

    static RefreshUpdateNotice() {
        if (this.instance && this.instance.is_valid() && this.instance.view) {
            avail_ver := ""
            try avail_ver := StateManager.Get("AvailableUpdateVersion", "")
            has_notice := (AppSettings.Updater_Enabled && avail_ver != "")
            try {
                is_preview := (StateManager.Get("LatestIsPreview", "0") == "1")
                ver_tag := is_preview ? " [预览版]" : " [稳定版]"
                this.instance.view.Lbl_UpdateNotice.Text := has_notice ? "发现新版本 " avail_ver ver_tag "！" : ""
                this.instance.view.Lbl_UpdateNotice.Opt(has_notice ? "-Hidden" : "+Hidden")
                if (this.instance.view.HasProp("Link_ViewUpdate")) {
                    this.instance.view.Link_ViewUpdate.Opt(has_notice ? "-Hidden" : "+Hidden")
                    if (has_notice) {
                        try this.instance.view.Link_ViewUpdate.Text := '<a id="view_update">查看更新内容</a>'
                        try this.instance.view.Link_ViewUpdate.Redraw()
                    }
                }
            }
        }
    }

    ImportConfigFile(*) {
        cmd_file := AppSettings.GetCommandsFilename()
        source_dir := DirSelect("*" . AppSettings.ConfigDir, 3, "请选择要导入的 UCLC 备份文件夹 (可含 config.json 或 " cmd_file ")")
        if !source_dir
            return
        AppSettings.FlushPendingConfig()
        if (!this._EnsureCommandsDraftSettledForSwitch())
            return
        if (this.ShowModalMsgBox(
            "导入备份支持仅含 config.json 或仅含 " cmd_file " 的单文件或双文件导入。`n"
            "导入 config.json 将保留本机存储路径、启动项、Everything 路径与 B27 图标路径，原文件自动备份为 .bak。是否继续？",
            "导入确认",
            "YesNo Icon?"
        ) != "Yes")
            return
        try {
            res := AppSettings.ImportConfig(source_dir)
            imported := []
            if res.imported_config
                imported.Push("config.json")
            if res.imported_commands
                imported.Push(res.commands_file)
            label := ""
            for i, name in imported
                label .= (i > 1 ? " 与 " : "") . name
            this._RefreshAllAfterConfigReload("已导入 " label " 并重载设置（热键改动请重载 UCLC 生效）。")
            this.ShowModalMsgBox("已成功导入：" label "。`n界面已重新载入最新设置；若快捷键有变化，请重新载入 UCLC。", "导入成功", "Iconi")
        } catch Error as e {
            this.ShowModalMsgBox("导入失败: " e.Message, "错误", 16)
        }
    }

    ExportConfigFile(*) {
        AppSettings.FlushPendingConfig()
        if (this.HasProp("model") && this.model && this.model.original_json_str != "") {
            this.SaveInputsToCurrentCmd()
            if (this.model.check_dirty(AppSettings.commands_obj)) {
                if (this.ShowModalMsgBox(
                    "「命令」页存在未保存修改。本次导出仅包含磁盘上已落盘的配置与命令文件，不会自动保存草稿。是否继续？",
                    "导出提示",
                    "YesNo Icon?"
                ) != "Yes")
                    return
            }
        }
        target_dir := DirSelect("*" . AppSettings.ConfigDir, 3, "请选择或新建一个文件夹以保存 UCLC 配置备份")
        if !target_dir
            return
        try {
            res := AppSettings.ExportConfig(target_dir)
            items := []
            if res.exported_config
                items.Push("config.json（仅同步偏好）")
            if res.exported_commands
                items.Push(res.commands_file)
            list_str := ""
            for i, name in items
                list_str .= (i > 1 ? " 与 " : "") . name
            this.ShowModalMsgBox("配置成功备份至：`n" target_dir "`n`n已导出：" list_str "。", "导出成功", "Iconi")
        } catch Error as e {
            this.ShowModalMsgBox("导出失败: " e.Message, "错误", 16)
        }
    }


    on_mouse_move(wParam, lParam, msg, hwnd) {
        static prev_hwnd := 0
        static last_tip := ""
        if (hwnd == prev_hwnd) {
            return
        }
        prev_hwnd := hwnd
        try {
            guiCtrl := GuiCtrlFromHwnd(hwnd)
            if (guiCtrl && guiCtrl.HasProp("ToolTip") && guiCtrl.ToolTip != "") {
                this.view.SB.SetText(guiCtrl.ToolTip)
                last_tip := guiCtrl.ToolTip
            } else if (last_tip != "") {
                this.view.SB.SetText("")
                last_tip := ""
            }
        } catch {
            if (last_tip != "") {
                this.view.SB.SetText("")
                last_tip := ""
            }
        }
    }

    GetActiveModalOwner() {
        return (this.HasProp("cmd_lib_dlg") && this.cmd_lib_dlg) ? this.cmd_lib_dlg : this.view
    }

    OnOpenCmdLibraryModal(*) {
        dlg := Gui("+Owner" this.view.hwnd " -MinimizeBox -MaximizeBox", "导入命令ID")
        UIFont.Apply(dlg)
        this.cmd_lib_dlg := dlg
        this.view.Opt("+Disabled")

        dlg.Add("GroupBox", "x20 y15 w740 h65", "数据源获取")
        dlg.Add("Text", "x30 y43 w70 h20", "目标工作台:")

        sort_str := ""
        for k, v in AppSettings.commands_obj {
            if (k != "_comment") {
                sort_str .= AppSettings.GetWbName(k) "|||" k "`n"
            }
        }
        sort_str := Sort(Trim(sort_str, "`n"))

        wb_list3 := ["通过导入文件确定"]
        this.import_wb_ids := [""]
        loop parse sort_str, "`n", "`r" {
            if (A_LoopField == "") {
                continue
            }
            parts := StrSplit(A_LoopField, "|||")
            wb_list3.Push(parts[1])
            this.import_wb_ids.Push(parts[2])
        }

        this.view.ddl_import_wb := dlg.Add("DropDownList", "x100 y39 w250 Choose1", wb_list3)
        this.view.Btn_AddWb := dlg.Add("Button", "x355 y38 w24 h26 +Disabled", "+")
        this.view.Btn_ImportCommands := dlg.Add("Button", "x480 y38 w140 h26", "从预设导入命令")
        this.view.Btn_ReadTxt := dlg.Add("Button", "x630 y38 w120 h26 +Disabled", "从 TXT 导入")

        dlg.Add("GroupBox", "x20 y90 w740 h410", "同步状态视图")
        dlg.Add("Text", "x25 y103 w60 h36 +0x200", "  筛选:")

        this.view.chk_filter_all := dlg.Add("CheckBox", "x85 y103 w60 h36 Checked", "全部`n(0)")
        UIFont.Apply(dlg, "s9 bold c107C10")
        dlg.Add("Text", "x155 y103 w14 h36 +0x200", "+")
        UIFont.Apply(dlg, "s9 norm cDefault")
        this.view.chk_filter_new := dlg.Add("CheckBox", "x169 y103 w60 h36 Checked", "新增`n(0)")

        UIFont.Apply(dlg, "s9 bold c0078D7")
        dlg.Add("Text", "x239 y103 w14 h36 +0x200", "T")
        UIFont.Apply(dlg, "s9 norm cDefault")
        this.view.chk_filter_update := dlg.Add("CheckBox", "x253 y103 w85 h36 Checked", "更新标题`n(0)")

        UIFont.Apply(dlg, "s9 bold c0078D7")
        dlg.Add("Text", "x348 y103 w14 h36 +0x200", "C")
        UIFont.Apply(dlg, "s9 norm cDefault")
        this.view.chk_filter_overwrite := dlg.Add("CheckBox", "x362 y103 w85 h36 Checked", "更新命令`n(0)")

        UIFont.Apply(dlg, "s9 bold c107C10")
        dlg.Add("Text", "x457 y103 w14 h36 +0x200", "=")
        UIFont.Apply(dlg, "s9 norm cDefault")
        this.view.chk_filter_same := dlg.Add("CheckBox", "x471 y103 w60 h36 Checked", "已有`n(0)")

        UIFont.Apply(dlg, "s9 bold cE81123")
        dlg.Add("Text", "x541 y103 w14 h36 +0x200", "D")
        UIFont.Apply(dlg, "s9 norm cDefault")
        this.view.chk_filter_delete := dlg.Add("CheckBox", "x555 y103 w75 h36 Checked", "删除`n(0)")

        UIFont.Apply(dlg, "s9 bold cE81123")
        dlg.Add("Text", "x640 y103 w14 h36 +0x200", "i")
        UIFont.Apply(dlg, "s9 norm cDefault")
        this.view.chk_filter_ignore := dlg.Add("CheckBox", "x654 y103 w60 h36 Checked", "忽略`n(0)")

        this.view.lv_import := dlg.Add("ListView", "x30 y144 w720 h306 Grid", ["标题", "命令 ID", "导入的命令 ID", "操作"])
        this.view.lv_import.ModifyCol(1, 160)
        this.view.lv_import.ModifyCol(2, 240)
        this.view.lv_import.ModifyCol(3, 253)
        this.view.lv_import.ModifyCol(4, 50)
        this.view.lv_import.ModifyCol(4, "Center")

        this.view.txt_empty_lv := dlg.Add("Text", "x250 y280 w280 h30 Center c808080 BackgroundTrans", "请点击上方按钮获取数据")

        this.view.btn_mark_delete := dlg.Add("Button", "x30 y460 w80 h24 Disabled", "删除选中")
        this.view.btn_mark_ignore := dlg.Add("Button", "x120 y460 w80 h24 Disabled", "忽略选中")
        this.view.txt_sel_count := dlg.Add("Text", "x220 y464 w150 h20", "已选中: 0 项")

        this.view.btn_resetView := dlg.Add("Button", "x30 y510 w150 h28", "重置视图")
        this.view.Btn_ApplyAll := dlg.Add("Button", "x600 y510 w150 h28 Default", "应用修改")

        this.view.ddl_import_wb.OnEvent("Change", ObjBindMethod(this, "on_target_workbench_changed"))
        this.view.Btn_AddWb.OnEvent("Click", ObjBindMethod(this, "OnAddTargetWorkbench"))
        this.view.Btn_ImportCommands.OnEvent("Click", ObjBindMethod(this, "OnImportCommands"))
        this.view.Btn_ReadTxt.OnEvent("Click", ObjBindMethod(this, "OnReadExportedTxt"))

        this.view.chk_filter_all.OnEvent("Click", ObjBindMethod(this, "on_filter_all"))
        this.view.chk_filter_new.OnEvent("Click", ObjBindMethod(this, "on_filter_new"))
        this.view.chk_filter_update.OnEvent("Click", ObjBindMethod(this, "on_filter_update"))
        this.view.chk_filter_overwrite.OnEvent("Click", ObjBindMethod(this, "on_filter_overwrite"))
        this.view.chk_filter_same.OnEvent("Click", ObjBindMethod(this, "on_filter_same"))
        this.view.chk_filter_delete.OnEvent("Click", ObjBindMethod(this, "on_filter_delete"))
        this.view.chk_filter_ignore.OnEvent("Click", ObjBindMethod(this, "on_filter_ignore"))

        this.view.lv_import.OnEvent("Click", ObjBindMethod(this, "on_import_list_view_click"))
        this.view.lv_import.OnEvent("ItemSelect", ObjBindMethod(this, "on_import_list_view_item_select"))
        this.view.lv_import.OnEvent("DoubleClick", ObjBindMethod(this, "on_import_list_view_double_click"))
        this.view.lv_import.OnEvent("ContextMenu", ObjBindMethod(this, "on_import_list_view_context_menu"))

        this.view.btn_mark_delete.OnEvent("Click", ObjBindMethod(this, "on_mark_items_to_delete"))
        this.view.btn_mark_ignore.OnEvent("Click", ObjBindMethod(this, "on_mark_items_to_ignore"))
        this.view.btn_resetView.OnEvent("Click", ObjBindMethod(this, "on_reset_import_view"))
        this.view.Btn_ApplyAll.OnEvent("Click", ObjBindMethod(this, "on_apply_import_all"))

        close_dlg(*) {
            this.cmd_lib_dlg := ""
            try this.view.Opt("-Disabled")
            try dlg.Destroy()
            for prop in ["ddl_import_wb", "Btn_AddWb", "Btn_ImportCommands", "Btn_ReadTxt", "chk_filter_all", "chk_filter_new", "chk_filter_update", "chk_filter_overwrite", "chk_filter_same", "chk_filter_delete", "chk_filter_ignore", "lv_import", "txt_empty_lv", "btn_mark_delete", "btn_mark_ignore", "txt_sel_count", "btn_resetView", "Btn_ApplyAll"] {
                if this.view.HasProp(prop)
                    try this.view.DeleteProp(prop)
            }
        }

        dlg.OnEvent("Close", close_dlg)
        dlg.OnEvent("Escape", close_dlg)

        dlg.Show("w780 h550")
    }

    on_target_workbench_changed(ctrl, *) {
        target_wb := (ctrl.Value > 1) ? this.import_wb_ids[ctrl.Value] : ctrl.Text
        this.refresh_import_diff(target_wb)
    }

    refresh_import_diff(target_wb) {
        if (target_wb == "通过导入文件确定") {
            if (this.model.parsed_import_wb_id != "") {
                target_wb := this.model.parsed_import_wb_id
                found_idx := 0
                for i, id in this.import_wb_ids {
                    if (id == target_wb) {
                        found_idx := i
                        break
                    }
                }
                if (found_idx > 0) {
                    this.view.ddl_import_wb.Choose(found_idx)
                } else {
                    this.view.ddl_import_wb.Add([AppSettings.GetWbName(target_wb)])
                    this.import_wb_ids.Push(target_wb)
                    this.view.ddl_import_wb.Choose(this.import_wb_ids.Length)
                }
            } else {
                this.view.txt_empty_lv.Value := "无法从文件中解析出工作台 ID，请手动选择目标工作台"
                return
            }
        }

        this.model.calculate_import_diff(target_wb)
        this.render_import_lv()
    }

    get_item_attr(item, attr_name, default_val := "") {
        if !IsObject(item)
            return default_val
        if HasProp(item, attr_name)
            return item.%attr_name%
        if (Type(item) == "Map" && item.Has(attr_name))
            return item[attr_name]
        return default_val
    }

    render_import_lv() {
        items := this.model.import_items
        c_new := 0, c_upd := 0, c_ovr := 0, c_sam := 0, c_del := 0, c_ign := 0
        for item in items {
            a := this.get_item_attr(item, "action")
            if (a == "+") {
                c_new++
            } else if (a == "T") {
                c_upd++
            } else if (a == "C") {
                c_ovr++
            } else if (a == "=") {
                c_sam++
            } else if (a == "D") {
                c_del++
            } else if (a == "i") {
                c_ign++
            }
        }
        c_all := c_new + c_upd + c_ovr + c_sam + c_del + c_ign

        this.view.chk_filter_all.Text := "全部`n(" c_all ")"
        this.view.chk_filter_new.Text := "新增`n(" c_new ")"
        this.view.chk_filter_update.Text := "更新标题`n(" c_upd ")"
        this.view.chk_filter_overwrite.Text := "更新命令`n(" c_ovr ")"
        this.view.chk_filter_same.Text := "已有`n(" c_sam ")"
        this.view.chk_filter_delete.Text := "删除`n(" c_del ")"
        this.view.chk_filter_ignore.Text := "忽略`n(" c_ign ")"

        showNew := this.view.chk_filter_new.Value
        showUpdate := this.view.chk_filter_update.Value
        showOverwrite := this.view.chk_filter_overwrite.Value
        showSame := this.view.chk_filter_same.Value
        showDelete := this.view.chk_filter_delete.Value
        showIgnore := this.view.chk_filter_ignore.Value

        this.view.lv_import.Opt("-Redraw")
        this.view.lv_import.Delete()
        this.view.txt_empty_lv.Visible := false

        for item in items {
            a := this.get_item_attr(item, "action")
            if ((a == "+" && showNew) || (a == "T" && showUpdate) || (a == "C" && showOverwrite)
                || (a == "=" && showSame) || (a == "D" && showDelete) || (a == "i" && showIgnore)) {
                title := this.get_item_attr(item, "title")
                local_id := this.get_item_attr(item, "local_id")
                imported_id := this.get_item_attr(item, "imported_id")
                this.view.lv_import.Add("", title, local_id, imported_id, a)
            }
        }
        if (this.view.lv_import.GetCount() == 0) {
            this.view.txt_empty_lv.Visible := true
        }
        this.view.lv_import.Opt("+Redraw")
        this.view.lv_import.ModifyCol(1, "Sort")
        this.view.txt_sel_count.Value := "已选中: 0 项"
    }

    handle_filter_click(ctrl) {
        if GetKeyState("Alt", "P") {
            this.view.chk_filter_new.Value := (ctrl == this.view.chk_filter_new)
            this.view.chk_filter_update.Value := (ctrl == this.view.chk_filter_update)
            this.view.chk_filter_overwrite.Value := (ctrl == this.view.chk_filter_overwrite)
            this.view.chk_filter_same.Value := (ctrl == this.view.chk_filter_same)
            this.view.chk_filter_delete.Value := (ctrl == this.view.chk_filter_delete)
            this.view.chk_filter_ignore.Value := (ctrl == this.view.chk_filter_ignore)
        }
        allChecked := this.view.chk_filter_new.Value && this.view.chk_filter_update.Value && this.view.chk_filter_overwrite.Value && this.view.chk_filter_same.Value && this.view.chk_filter_delete.Value && this.view.chk_filter_ignore.Value
        this.view.chk_filter_all.Value := allChecked
        this.render_import_lv()
    }

    on_filter_all(ctrl, *) {
        state := ctrl.Value
        this.view.chk_filter_new.Value := state
        this.view.chk_filter_update.Value := state
        this.view.chk_filter_overwrite.Value := state
        this.view.chk_filter_same.Value := state
        this.view.chk_filter_delete.Value := state
        this.view.chk_filter_ignore.Value := state
        this.render_import_lv()
    }

    on_filter_new(ctrl, *) {
        this.handle_filter_click(ctrl)
    }
    on_filter_update(ctrl, *) {
        this.handle_filter_click(ctrl)
    }
    on_filter_overwrite(ctrl, *) {
        this.handle_filter_click(ctrl)
    }
    on_filter_same(ctrl, *) {
        this.handle_filter_click(ctrl)
    }
    on_filter_delete(ctrl, *) {
        this.handle_filter_click(ctrl)
    }
    on_filter_ignore(ctrl, *) {
        this.handle_filter_click(ctrl)
    }

    on_import_list_view_click(*) {

    }
    on_import_list_view_item_select(*) {
        sel_count := this.view.lv_import.GetCount("S")
        ; this.view.btn_mark_delete.Opt(sel_count > 0 ? "-Disabled" : "+Disabled")
        ; this.view.btn_mark_ignore.Opt(sel_count > 0 ? "-Disabled" : "+Disabled")
        this.view.txt_sel_count.Value := "已选中: " sel_count " 项"
    }
    on_import_list_view_double_click(*) {

    }
    on_import_list_view_context_menu(*) {

    }

    on_mark_items_to_delete(*) {
        selected := []
        row := 0
        while (row := this.view.lv_import.GetNext(row))
            selected.Push(row)
        if (selected.Length == 0) {
            return
        }

        for r in selected {
            this.view.lv_import.Modify(r, "Col4", "D")
            title := this.view.lv_import.GetText(r, 1)
            old_id := this.view.lv_import.GetText(r, 2)
            new_id := this.view.lv_import.GetText(r, 3)
            for item in this.model.import_items {
                if (this.get_item_attr(item, "title") == title && this.get_item_attr(item, "local_id") == old_id && this.get_item_attr(item, "imported_id") == new_id) {
                    if HasProp(item, "action")
                        item.action := "D"
                    else if (Type(item) == "Map")
                        item["action"] := "D"
                    break
                }
            }
        }
        this.render_import_lv()
    }

    on_mark_items_to_ignore(*) {
        selected := []
        row := 0
        while (row := this.view.lv_import.GetNext(row))
            selected.Push(row)
        if (selected.Length == 0) {
            return
        }

        for r in selected {
            this.view.lv_import.Modify(r, "Col4", "i")
            title := this.view.lv_import.GetText(r, 1)
            old_id := this.view.lv_import.GetText(r, 2)
            new_id := this.view.lv_import.GetText(r, 3)
            for item in this.model.import_items {
                if (this.get_item_attr(item, "title") == title && this.get_item_attr(item, "local_id") == old_id && this.get_item_attr(item, "imported_id") == new_id) {
                    if HasProp(item, "action")
                        item.action := "i"
                    else if (Type(item) == "Map")
                        item["action"] := "i"
                    break
                }
            }
        }
        this.render_import_lv()
    }

    on_reset_import_view(*) {
        target_wb := (this.view.ddl_import_wb.Value > 1) ? this.import_wb_ids[this.view.ddl_import_wb.Value] : this.view.ddl_import_wb.Text
        this.refresh_import_diff(target_wb)
    }

    OnAddTargetWorkbench(*) {

    }

    OnReadExportedTxt(*) {
        owner_win := this.GetActiveModalOwner()
        try owner_win.Opt("+OwnDialogs")
        selectedFile := FileSelect(3, , "选择 CATIA 导出的 Workshop Exposition 文件", "Text Documents (*.txt)")
        if (selectedFile = "") {
            return
        }
        this.view.ddl_import_wb.Choose(1)
        try {
            this.model.parse_import_file(selectedFile)
            this.refresh_import_diff("通过导入文件确定")
        } catch Error as e {
            this.ShowModalMsgBox(e.Message, "解析错误", "Iconx", owner_win.Hwnd)
        }
    }

    OnImportCommands(*) {
        owner_win := this.GetActiveModalOwner()
        cmd_id_dir := A_ScriptDir "\data\command-id"
        if !DirExist(cmd_id_dir) {
            this.ShowModalMsgBox("未找到工作台命令库目录：" cmd_id_dir, "错误", "Iconx", owner_win.Hwnd)
            return
        }

        dlg := Gui("+Owner" owner_win.hwnd " -MinimizeBox -MaximizeBox", "导入内置工作台命令")
        UIFont.Apply(dlg)
        owner_win.Opt("+Disabled")
        dlg.Add("Text", "x15 y15 w80 h20", "搜索工作台:")
        edit_search := dlg.Add("Edit", "x100 y11 w325 h24")
        lv := dlg.Add("ListView", "x15 y45 w410 h340 +Grid -Multi", ["工作台名称", "ID"])
        lv.ModifyCol(1, 260)
        lv.ModifyCol(2, 120)

        all_items := []
        loop files, cmd_id_dir "\*.txt" {
            id := StrReplace(A_LoopFileName, ".txt", "")
            all_items.Push({ name: AppSettings.GetWbName(id), id: id })
        }

        default_wb := (this.view.ddl_import_wb.Value > 1) ? this.import_wb_ids[this.view.ddl_import_wb.Value] : ""

        fill_lv(filter_str := "") {
            lv.Opt("-Redraw")
            lv.Delete()
            default_row := 0
            for item in all_items {
                if (filter_str != "" && !InStr(item.name, filter_str) && !InStr(item.id, filter_str)) {
                    continue
                }
                row := lv.Add("", item.name, item.id)
                if (default_wb != "" && item.id == default_wb)
                    default_row := row
            }
            lv.ModifyCol(1, "Sort")
            if (default_row > 0) {
                loop lv.GetCount() {
                    if (lv.GetText(A_Index, 2) == default_wb) {
                        lv.Modify(A_Index, "Select Focus Vis")
                        break
                    }
                }
            } else if (lv.GetCount() > 0) {
                lv.Modify(1, "Select Focus Vis")
            }
            lv.Opt("+Redraw")
        }
        fill_lv()
        edit_search.OnEvent("Change", (ctrl, *) => fill_lv(ctrl.Value))

        do_confirm(*) {
            row := lv.GetNext(0)
            if (row == 0) {
                this.ShowModalMsgBox("请先选择一个工作台！", "提示", "Iconi", dlg.Hwnd)
                return
            }
            sel_id := lv.GetText(row, 2)
            try owner_win.Opt("-Disabled")
            dlg.Destroy()
            this.model.parse_import_file(cmd_id_dir "\" sel_id ".txt")
            this.view.ddl_import_wb.Choose(1)
            this.refresh_import_diff("通过导入文件确定")
        }

        close_dlg(*) {
            try owner_win.Opt("-Disabled")
            dlg.Destroy()
        }

        btn_confirm := dlg.Add("Button", "x110 y405 w100 h30 Default", "确认导入")
        btn_cancel := dlg.Add("Button", "x230 y405 w100 h30", "取消")
        btn_confirm.OnEvent("Click", do_confirm)
        lv.OnEvent("DoubleClick", do_confirm)
        btn_cancel.OnEvent("Click", close_dlg)
        dlg.OnEvent("Close", close_dlg)
        dlg.OnEvent("Escape", close_dlg)
        dlg.Show("w440 h450")
    }

    _BuildImportRowKey(title, old_id, new_id, action) {
        sep := Chr(0x1F)
        return String(title) sep String(old_id) sep String(new_id) sep String(action)
    }

    on_apply_import_all(*) {
        owner_win := this.GetActiveModalOwner()
        target_wb := (this.view.ddl_import_wb.Value > 1) ? this.import_wb_ids[this.view.ddl_import_wb.Value] : this.view.ddl_import_wb.Text
        if (target_wb == "通过导入文件确定" || target_wb == "") {
            this.ShowModalMsgBox("请先选择目标工作台或导入文件", "提示", "Iconi", owner_win.Hwnd)
            return
        }

        if !AppSettings.commands_obj.Has(target_wb)
            AppSettings.commands_obj[target_wb] := []
        local_array := AppSettings.commands_obj[target_wb]

        selected_keys := Map()
        selected_count := 0
        row := 0
        while (row := this.view.lv_import.GetNext(row)) {
            title := this.view.lv_import.GetText(row, 1)
            old_id := this.view.lv_import.GetText(row, 2)
            new_id := this.view.lv_import.GetText(row, 3)
            action := this.view.lv_import.GetText(row, 4)
            selected_keys[this._BuildImportRowKey(title, old_id, new_id, action)] := true
            selected_count++
        }

        if (selected_count == 0) {
            this.ShowModalMsgBox("请先在列表中选中要应用的命令行（可多选）。", "提示", "Iconi", owner_win.Hwnd)
            return
        }

        c_new := 0, c_upd := 0, c_ovr := 0, c_del := 0
        strNew := "", strUpd := "", strOvr := "", strDel := ""

        for item in this.model.import_items {
            item_title := this.get_item_attr(item, "title")
            item_local := this.get_item_attr(item, "local_id")
            item_imported := this.get_item_attr(item, "imported_id")
            a := this.get_item_attr(item, "action")
            if !selected_keys.Has(this._BuildImportRowKey(item_title, item_local, item_imported, a))
                continue
            if (a == "+") {
                c_new++
                strNew .= "- " item_title " (" item_imported ")`r`n"
            } else if (a == "T") {
                c_upd++
                strUpd .= "- " item_title " (" item_imported ")`r`n"
            } else if (a == "C") {
                c_ovr++
                strOvr .= "- " item_title " (" item_imported ")`r`n"
            } else if (a == "D") {
                c_del++
                strDel .= "- " item_title " (" item_local ")`r`n"
            }
        }

        if (c_new == 0 && c_upd == 0 && c_ovr == 0 && c_del == 0) {
            this.ShowModalMsgBox("没有实质性的修改需要应用。", "提示", "Iconi", owner_win.Hwnd)
            return
        }

        full_msg := ""
        if c_new > 0
            full_msg .= "【新增】(数量: " c_new ")`r`n" strNew "`r`n"
        if c_upd > 0
            full_msg .= "【更新标题】(数量: " c_upd ")`r`n" strUpd "`r`n"
        if c_ovr > 0
            full_msg .= "【更新命令】(数量: " c_ovr ")`r`n" strOvr "`r`n"
        if c_del > 0
            full_msg .= "【删除】(数量: " c_del ")`r`n" strDel "`r`n"

        confirm_gui := Gui("+Owner" owner_win.hwnd " +ToolWindow -MinimizeBox -MaximizeBox", "确认执行以下操作")
        UIFont.Apply(confirm_gui)
        confirm_gui.Add("Text", "x15 y12 w450 h38", "将仅应用当前选中的改动到 [" AppSettings.GetWbName(target_wb) "] 工作台（未写盘，确认后仍需点击主界面「保存全部命令修改」）：")
        confirm_gui.Add("Edit", "x15 y54 w450 h286 ReadOnly Multi VScroll", full_msg)

        user_confirmed := false
        close_dialog(confirmed, *) {
            user_confirmed := confirmed
            try owner_win.Opt("-Disabled")
            confirm_gui.Destroy()
        }

        btn_ok := confirm_gui.Add("Button", "x250 y350 w100 h30 Default", "确认")
        btn_ok.OnEvent("Click", close_dialog.Bind(true))
        btn_cancel := confirm_gui.Add("Button", "x365 y350 w100 h30", "取消")
        btn_cancel.OnEvent("Click", close_dialog.Bind(false))
        confirm_gui.OnEvent("Close", close_dialog.Bind(false))
        confirm_gui.OnEvent("Escape", close_dialog.Bind(false))

        owner_win.Opt("+Disabled")
        confirm_gui.Show("AutoSize Center")
        btn_cancel.Focus()
        WinWaitClose(confirm_gui.hwnd)

        if (!user_confirmed) {
            return
        }

        selected_modifications := Map()
        selected_additions := []

        for item in this.model.import_items {
            title := this.get_item_attr(item, "title")
            old_id := this.get_item_attr(item, "local_id")
            action := this.get_item_attr(item, "action")
            new_id := this.get_item_attr(item, "imported_id")

            if !selected_keys.Has(this._BuildImportRowKey(title, old_id, new_id, action))
                continue

            if (action == "C") {
                selected_modifications[old_id] := Map("type", "C", "new_id", new_id, "title", title)
            } else if (action == "T") {
                selected_modifications[old_id] := Map("type", "T", "title", title)
            } else if (action == "D") {
                selected_modifications[old_id] := Map("type", "D")
            } else if (action == "+") {
                selected_additions.Push(Map("desc", title, "command", new_id, "aliases", [], "hotkeys", []))
            }
        }

        new_array := []
        added_signatures := Map()

        ; 按照本地原本的顺序重构，保证不改乱顺序
        for cmd in local_array {
            cmd_id := cmd.Has("command") ? cmd["command"] : ""
            if (cmd_id == "")
                continue

            cmd_sig := SettingsModel.GetCommandSignature(cmd)
            is_composite := (cmd.Has("args") && IsObject(cmd["args"]) && cmd["args"].Length > 0) || (cmd.Has("callback") && cmd["callback"] != "")

            ; 只有纯原生命令才会被导入修改表影响；复合命令坚决保留其参数与回调
            if (!is_composite && selected_modifications.Has(cmd_id)) {
                mod := selected_modifications[cmd_id]
                if (mod["type"] == "D") {
                    continue
                } else if (mod["type"] == "C") {
                    new_cmd := cmd.Clone()
                    new_cmd["command"] := mod["new_id"]
                    new_cmd["desc"] := mod["title"]
                    new_sig := SettingsModel.GetCommandSignature(new_cmd)
                    if (!added_signatures.Has(new_sig)) {
                        added_signatures[new_sig] := true
                        new_array.Push(new_cmd)
                    }
                } else if (mod["type"] == "T") {
                    new_cmd := cmd.Clone()
                    new_cmd["desc"] := mod["title"]
                    if (!added_signatures.Has(cmd_sig)) {
                        added_signatures[cmd_sig] := true
                        new_array.Push(new_cmd)
                    }
                }
            } else {
                ; 原有命令（包括所有带参/回调的复合命令）按复合唯一签名排重保留
                if (!added_signatures.Has(cmd_sig)) {
                    added_signatures[cmd_sig] := true
                    new_array.Push(cmd)
                }
            }
        }

        for add_cmd in selected_additions {
            add_sig := SettingsModel.GetCommandSignature(add_cmd)
            if (add_sig != "" && !added_signatures.Has(add_sig)) {
                added_signatures[add_sig] := true
                new_array.Push(add_cmd)
            }
        }

        ; 只更新内存，不直接落盘；由主界面「保存全部命令修改」按钮统一写入硬盘
        AppSettings.commands_obj[target_wb] := new_array
        this.load_command_tree(this.view.edit_search.Value)
        this.CheckGlobalDirty()
        this.ShowModalMsgBox("修改已应用！请点击主界面「保存全部命令修改」写入配置文件。", "成功", "Iconi T3", owner_win.Hwnd)
        this.on_reset_import_view()
    }
}

class UpdateGUI extends Gui {
    __New(latestVersion, currentVersion, releaseNotes, downloadUrl, parentGui := "") {
        super.__New("-MinimizeBox +MaximizeBox +Resize" . (parentGui ? " +Owner" . parentGui.Hwnd : ""), "UCLC 软件更新")
        this.Opt("+MinSize500x380")

        this.parentGui := parentGui
        this.latestVersion := latestVersion
        this.downloadUrl := downloadUrl

        is_preview := (StateManager.Get("LatestIsPreview", "0") == "1")
        ver_tag := is_preview ? " [预览版]" : " [稳定版]"
        UIFont.Apply(this, "s13 bold c0078D7")
        this.txt_latest := this.Add("Text", "x25 y20 w470 h26", "发现新版本 " latestVersion ver_tag)
        UIFont.Apply(this, "s9.5 norm c666666")
        this.txt_current := this.Add("Text", "x25 y48 w470 h20", "当前版本: " currentVersion)
        UIFont.Apply(this, "s9 norm cDefault")

        this.gb_notes := this.Add("GroupBox", "x20 y78 w480 h245", " 版本更新说明与日志 ")
        this.edit_notes := this.Add("Edit", "x32 y102 w456 h208 ReadOnly Multi +VScroll -E0x200 -Tabstop", releaseNotes)

        this.btn_skip := this.Add("Button", "x20 y338 w100 h34", "跳过此版本")
        this.btn_cancel := this.Add("Button", "x245 y338 w100 h34", "暂不更新")
        UIFont.Apply(this, "s9 bold")
        this.btn_download := this.Add("Button", "x355 y338 w145 h34 Default", "前往下载更新")
        UIFont.Apply(this, "s9 norm")

        this.btn_download.OnEvent("Click", ObjBindMethod(this, "OnDownload"))
        this.btn_skip.OnEvent("Click", ObjBindMethod(this, "OnSkip"))
        this.btn_cancel.OnEvent("Click", ObjBindMethod(this, "OnCancel"))
        this.OnEvent("Close", ObjBindMethod(this, "OnCancel"))
        this.OnEvent("Escape", ObjBindMethod(this, "OnCancel"))
        this.OnEvent("Size", ObjBindMethod(this, "OnSize"))
    }

    UpdateData(latestVersion, currentVersion, releaseNotes, downloadUrl) {
        this.latestVersion := latestVersion
        this.downloadUrl := downloadUrl
        is_preview := (StateManager.Get("LatestIsPreview", "0") == "1")
        ver_tag := is_preview ? " [预览版]" : " [稳定版]"
        this.txt_latest.Value := "发现新版本 " latestVersion ver_tag
        this.txt_current.Value := "当前版本: " currentVersion
        this.edit_notes.Value := releaseNotes
    }

    OnSize(guiObj, minMax, width, height, *) {
        if (minMax == -1)
            return
        try {
            this.txt_latest.Move(, , width - 50)
            this.txt_current.Move(, , width - 50)
            this.gb_notes.Move(, , width - 40, height - 145)
            this.edit_notes.Move(, , width - 64, height - 182)
            btnY := height - 52
            this.btn_skip.Move(, btnY)
            this.btn_cancel.Move(width - 275, btnY)
            this.btn_download.Move(width - 165, btnY)
        }
    }

    CloseModal() {
        if (this.HasProp("parentGui") && this.parentGui) {
            try this.parentGui.Opt("-Disabled")
            try WinActivate(this.parentGui.Hwnd)
        }
        this.Destroy()
        UpdateGUI.instance := ""
    }

    OnDownload(*) {
        if (this.downloadUrl != "")
            Run(this.downloadUrl)
        this.CloseModal()
    }

    OnSkip(*) {
        try {
            AppSettings.SaveUpdaterConfig("SkippedVersion", this.latestVersion)
        } catch Error as err {
            MsgBox("保存跳过版本失败：" . err.Message, "保存失败", "Owner" this.Hwnd)
            return
        }
        this.CloseModal()
    }

    OnCancel(*) {
        this.CloseModal()
    }

    static instance := ""
}

ShowUpdateGUI(latestVersion, currentVersion, releaseNotes, downloadUrl, parentGui := "") {
    if (UpdateGUI.instance && WinExist(UpdateGUI.instance.Hwnd)) {
        UpdateGUI.instance.UpdateData(latestVersion, currentVersion, releaseNotes, downloadUrl)
        if (UpdateGUI.instance.HasProp("parentGui") && UpdateGUI.instance.parentGui)
            try UpdateGUI.instance.parentGui.Opt("+Disabled")
        UpdateGUI.instance.Show()
        try UpdateGUI.instance.btn_download.Focus()
        try SendMessage(0x00B1, 0, 0, UpdateGUI.instance.edit_notes.Hwnd)
        return
    }
    if (parentGui)
        try parentGui.Opt("+Disabled")
    UpdateGUI.instance := UpdateGUI(latestVersion, currentVersion, releaseNotes, downloadUrl, parentGui)
    UpdateGUI.instance.Show("w660 h500 Center")
    try UpdateGUI.instance.btn_download.Focus()
    try SendMessage(0x00B1, 0, 0, UpdateGUI.instance.edit_notes.Hwnd)
}

class ManualMarkGUI extends Gui {
    __New(parentGui := "") {
        super.__New("-MinimizeBox -MaximizeBox +AlwaysOnTop +Owner" (parentGui ? parentGui.Hwnd : ""), "手动标记 CATIA 窗口")
        UIFont.Apply(this)
        this.parentGui := parentGui
        this.OnEvent("Close", ObjBindMethod(this, "OnClose"))
        this.OnEvent("Escape", ObjBindMethod(this, "OnClose"))

        this.Add("Text", "x20 y15 w340 h20", "先选择窗口类型，再点击对应的 CATIA 窗口：")

        this.radio_main := this.Add("Radio", "x20 y45 w100 h22 Checked", "绘图窗口")
        this.radio_popup := this.Add("Radio", "x140 y45 w150 h22", "弹窗")

        this.Add("GroupBox", "x20 y80 w340 h130", "获取到的窗口信息")

        this.Add("Text", "x35 y105 w40 h20", "程序:")
        this.edit_exe := this.Add("Edit", "x80 y102 w260 ReadOnly", "")

        this.Add("Text", "x35 y135 w40 h20", "类名:")
        this.edit_class := this.Add("Edit", "x80 y132 w260 ReadOnly", "")

        this.Add("Text", "x35 y165 w40 h20", "标题:")
        this.edit_title := this.Add("Edit", "x80 y162 w260 ReadOnly", "")

        this.btn_confirm := this.Add("Button", "x200 y225 w80 h30 +Disabled", "确认添加")
        this.btn_confirm.OnEvent("Click", ObjBindMethod(this, "OnConfirm"))

        this.btn_cancel := this.Add("Button", "x285 y225 w75 h30", "取消")
        this.btn_cancel.OnEvent("Click", ObjBindMethod(this, "OnClose"))

        this.captured_window := ""

        this.update_func := ObjBindMethod(this, "OnUpdate")
        SetTimer(this.update_func, 200)
    }

    OnUpdate() {
        try {
            hwnd := WinGetID("A")
            if (!hwnd || hwnd == this.Hwnd) {
                return
            }

            process_name := WinGetProcessName(hwnd)
            if (StrLower(process_name) == "cnext.exe") {
                win_info := Object()
                win_info.title := WinGetTitle(hwnd)
                win_info.class := WinGetClass(hwnd)
                win_info.exe := process_name
                win_info.hwnd := hwnd

                if (!this.captured_window || this.captured_window.hwnd != hwnd) {
                    this.captured_window := win_info
                    this.edit_exe.Value := win_info.exe
                    this.edit_class.Value := win_info.class
                    this.edit_title.Value := win_info.title
                    this.btn_confirm.Opt("-Disabled")
                }
            }
        }
    }

    OnConfirm(*) {
        if (!this.captured_window)
            return

        label := this.radio_main.Value ? "Main_Interface" : "Popup_Dialog"

        prev_vectors := AppSettings._DeepClone(FeatureMatcher.learned_vectors)
        FeatureMatcher.learn_sample(this.captured_window, label)
        try {
            FeatureMatcher.SaveToConfig()
        } catch Error as err {
            FeatureMatcher.learned_vectors := prev_vectors
            MsgBox("保存窗口规则失败：" . err.Message, "保存失败", 16 " Owner" this.Hwnd)
            return
        }

        Logger.tooltip("窗口规则已保存！", 1500)
        this.OnClose()
    }

    OnClose(*) {
        if (this.HasProp("update_func")) {
            SetTimer(this.update_func, 0)
        }
        if (this.HasProp("parentGui") && this.parentGui) {
            try WinShow(this.parentGui.Hwnd)
        }
        this.Destroy()
        ManualMarkGUI.instance := ""
    }

    static instance := ""
}

ShowManualMarkGUI(parentGui := "") {
    if (ManualMarkGUI.instance && WinExist(ManualMarkGUI.instance.Hwnd)) {
        ManualMarkGUI.instance.Show()
        return
    }
    if (parentGui)
        try WinHide(parentGui.Hwnd)

    ManualMarkGUI.instance := ManualMarkGUI(parentGui)
    ManualMarkGUI.instance.Show("w380 h280 Center")
}

class KnowledgeManagerGUI extends Gui {
    __New(parentGui := "") {
        super.__New("+Resize +MaximizeBox -MinimizeBox +MinSize400x200 +Owner" (parentGui ? parentGui.Hwnd : ""), "管理已标记的窗口")
        UIFont.Apply(this)
        this.parentGui := parentGui
        this.OnEvent("Close", ObjBindMethod(this, "OnClose"))
        this.OnEvent("Escape", ObjBindMethod(this, "OnClose"))
        this.OnEvent("Size", ObjBindMethod(this, "OnSize"))

        this.Add("Text", "x20 y20 w560 h20", "以下是 UCLC 已经认识的 CATIA 窗口。如果标记错误，您可以右键点击某项进行删除。")
        this.lv := this.Add("ListView", "x20 y50 w560 h280 +Grid", ["内部ID", "窗口类型", "程序", "类名", "标题"])

        this.lv.ModifyCol(1, 100)
        this.lv.ModifyCol(2, 100)
        this.lv.ModifyCol(3, 80)
        this.lv.ModifyCol(4, 120)
        this.lv.ModifyCol(5, 160)

        this.context_menu := Menu()
        this.context_menu.Add("删除选中的窗口记录", ObjBindMethod(this, "DeleteSelected"))

        this.lv.OnEvent("ContextMenu", ObjBindMethod(this, "ShowContextMenu"))

        this.LoadData()
    }

    OnSize(guiObj, minMax, width, height) {
        if (minMax == -1)
            return

        try {
            this.lv.Move(, , width - 40, height - 70)
        }
    }

    LoadData() {
        this.lv.Delete()

        for idx, base in FeatureMatcher.learned_vectors {
            this.lv.Add("", base["id"], base["label"], base["exe"], base["class_raw"], base["title_raw"])
        }
    }

    ShowContextMenu(GuiCtrlObj, Item, IsRightClick, X, Y) {
        if (Item = 0)
            return
        this.context_menu.Show(X, Y)
    }

    DeleteSelected(*) {
        selected_row := this.lv.GetNext(0, "F")
        if (!selected_row)
            return

        id_to_delete := this.lv.GetText(selected_row, 1)
        result := MsgBox("确定要删除 ID 为 " id_to_delete " 的特征锚点吗？`n删除后立即生效，且不可恢复。", "确认删除", 36 " Owner" this.Hwnd)
        if (result != "Yes")
            return

        new_vectors := []
        for base in FeatureMatcher.learned_vectors {
            if (base["id"] != id_to_delete) {
                new_vectors.Push(base)
            }
        }

        prev_vectors := FeatureMatcher.learned_vectors
        FeatureMatcher.learned_vectors := new_vectors
        try {
            FeatureMatcher.SaveToConfig()
        } catch Error as err {
            FeatureMatcher.learned_vectors := prev_vectors
            MsgBox("保存窗口记录删除失败：" . err.Message, "保存失败", 16 " Owner" this.Hwnd)
            return
        }
        this.LoadData()
        Logger.tooltip("窗口记录已删除并保存！", 1000)
    }

    OnClose(*) {
        if (this.parentGui)
            try this.parentGui.Opt("-Disabled")
        this.Destroy()
        KnowledgeManagerGUI.instance := ""
    }

    static instance := ""
}

ShowKnowledgeManagerGUI(parentGui := "") {
    if (KnowledgeManagerGUI.instance && WinExist(KnowledgeManagerGUI.instance.Hwnd)) {
        KnowledgeManagerGUI.instance.LoadData()
        if (parentGui)
            try parentGui.Opt("+Disabled")
        KnowledgeManagerGUI.instance.Show()
        return
    }
    if (parentGui)
        try parentGui.Opt("+Disabled")
    KnowledgeManagerGUI.instance := KnowledgeManagerGUI(parentGui)
    KnowledgeManagerGUI.instance.Show("w600 h350 Center")
}