#Requires AutoHotkey v2.0
#Include "..\..\UiCommon.ahk"
#Include "..\..\SettingsShell.ahk"

class AutoImePage extends ISettingsPage {
    gui := ""
    shell := ""
    controls := []
    chk_autoime := ""
    btn_manage_ime := ""
    txt_autoime_desc := ""
    _loading_settings := false

    Meta() {
        return {
            id: "auto_ime",
            title: "2. 输入法自动切换",
            heading: "输入法自动切换设置",
            order: 20
        }
    }

    Build(gui_obj, shell) {
        this.gui := gui_obj
        this.shell := shell
        this.controls := []

        this.chk_autoime := gui_obj.Add("Checkbox", "x225 y82 h20", "输入法自动切换")
        this.chk_autoime.ToolTip := "保持英文状态可避免在使用命令别名时误触中文输入法"
        this.btn_manage_ime := gui_obj.Add("Button", "x355 y80 w80 h24", "配置")
        this.txt_autoime_desc := gui_obj.Add("Text", "x225 y116 w290 h56 c666666", "说明：切换至设定的 CAD/建模软件（如 CATIA、SolidWorks）时，自动切换为英文输入法，避免输入命令时被拼音打断。")
        this.controls.Push(this.chk_autoime, this.btn_manage_ime, this.txt_autoime_desc)
    }

    Bind(shell) {
        if IsObject(shell)
            this.shell := shell
        if !IsObject(this.chk_autoime)
            return
        this.chk_autoime.OnEvent("Click", ObjBindMethod(this, "OnAutoIMEClick"))
        this.btn_manage_ime.OnEvent("Click", ObjBindMethod(this, "OnOpenImeRulesModal"))
    }

    Load(shell) {
        if IsObject(shell)
            this.shell := shell
        if !IsObject(this.chk_autoime)
            return
        this._loading_settings := true
        try {
            this.chk_autoime.Value := AppSettings.AutoIME_Enabled ? 1 : 0
        } finally {
            this._loading_settings := false
        }
        this.OnToggleAutoIME()
    }

    SetVisible(visible) {
        for ctrl in this.controls {
            if IsObject(ctrl)
                ctrl.Visible := visible ? true : false
        }
    }

    OnToggleAutoIME(*) {
        enabled := this.chk_autoime.Value
        this.btn_manage_ime.Opt(enabled ? "-Disabled" : "+Disabled")
    }

    OnAutoIMEClick(*) {
        if (this._loading_settings || !this._IsShellValid())
            return
        val := this.chk_autoime.Value ? 1 : 0
        old := AppSettings.AutoIME_Enabled ? 1 : 0
        try {
            AppSettings.SaveConfigPatch("AutoIME", Map("Enabled", val))
        } catch Error as err {
            this.chk_autoime.Value := old
            AppSettings.AutoIME_Enabled := old
            this.OnToggleAutoIME()
            this._ShowModal("保存输入法自动切换设置失败：" . err.Message, "保存失败", "Icon! 16")
            return
        }
        AppSettings.AutoIME_Enabled := val
        this.OnToggleAutoIME()
    }

    OnShowImeGuide(owner_hwnd := 0, *) {
        msg := "【前提条件】`n`n"
            . "需在 Windows 语言设置中添加并启用英文输入法（如：英语(美国) - 美式键盘）。`n`n"
            . "提示：单语言中文输入法无法自动切换中英文。"
        this._ShowModal(msg, "UCLC - 输入法自动切换", "Iconi", IsInteger(owner_hwnd) ? owner_hwnd : 0)
    }

    OnOpenImeRulesModal(*) {
        owner_hwnd := this._GetOwnerHwnd()
        dlg := Gui("+Owner" owner_hwnd " -MinimizeBox -MaximizeBox", "管理输入法自动切换规则")
        UIFont.Apply(dlg)
        this.gui.Opt("+Disabled")
        this._RegisterActiveModal(dlg.Hwnd)

        try {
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
        } catch Error as err {
            try this.gui.Opt("-Disabled")
            this._ClearActiveModal(dlg.Hwnd)
            try dlg.Destroy()
            this._ShowModal("打开输入法规则窗口失败：" . err.Message, "UCLC - 输入法自动切换", "Icon! 16", owner_hwnd)
            return
        }

        close_rules_dlg(*) {
            try this.gui.Opt("-Disabled")
            this._ClearActiveModal(dlg.Hwnd)
            try dlg.Destroy()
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
                this._ShowModal("保存输入法规则失败：" . err.Message, "UCLC - 输入法自动切换", "Icon! 16", dlg.Hwnd)
                return
            }
            try WindowManager.add_group_by_exe("group_autoime", "AutoIME")
            this.OnToggleAutoIME()
            this._SetStatus("输入法规则已保存（新增进程已生效，删除项将在重载 UCLC 后生效）。")
            close_rules_dlg()
        }

        do_add(*) => this.show_auto_ime_modal("", "", 0, lv_rules, dlg)

        do_edit(*) {
            row := lv_rules.GetNext(0)
            if (row == 0) {
                this._ShowModal("请先在表格中选择要修改的规则！", "UCLC - 输入法自动切换", "Iconi", dlg.Hwnd)
                return
            }
            label := lv_rules.GetText(row, 1)
            exe := lv_rules.GetText(row, 2)
            this.show_auto_ime_modal(label, exe, row, lv_rules, dlg)
        }

        do_del(*) {
            row := lv_rules.GetNext(0)
            if (row == 0) {
                this._ShowModal("请先在表格中选择要删除的规则！", "UCLC - 输入法自动切换", "Iconi", dlg.Hwnd)
                return
            }
            label := lv_rules.GetText(row, 1)
            if (this._ShowModal("确定移除 " label " 的输入法切换规则？", "UCLC - 输入法自动切换", "YesNo Icon?", dlg.Hwnd) == "Yes") {
                lv_rules.Delete(row)
            }
        }

        try {
            btn_add.OnEvent("Click", do_add)
            btn_edit.OnEvent("Click", do_edit)
            btn_del.OnEvent("Click", do_del)
            lv_rules.OnEvent("DoubleClick", do_edit)
            link_guide.OnEvent("Click", (*) => this.OnShowImeGuide(dlg.Hwnd))
            btn_save_rules.OnEvent("Click", do_save_rules)
            dlg.OnEvent("Close", close_rules_dlg)
            dlg.OnEvent("Escape", close_rules_dlg)

            dlg.Show("w515 h300")
        } catch Error as err {
            try this.gui.Opt("-Disabled")
            this._ClearActiveModal(dlg.Hwnd)
            try dlg.Destroy()
            this._ShowModal("打开输入法规则窗口失败：" . err.Message, "UCLC - 输入法自动切换", "Icon! 16", owner_hwnd)
        }
    }

    show_auto_ime_modal(default_label := "", default_exe := "", edit_row := 0, target_lv := 0, parent_dlg := 0) {
        title := edit_row > 0 ? "修改规则" : "添加规则"
        owner_hwnd := parent_dlg ? parent_dlg.Hwnd : this._GetOwnerHwnd()
        dlg := Gui("+Owner" owner_hwnd " -MinimizeBox -MaximizeBox", title)
        UIFont.Apply(dlg)
        if parent_dlg
            parent_dlg.Opt("+Disabled")
        else
            this.gui.Opt("+Disabled")
        this._RegisterActiveModal(dlg.Hwnd)

        edit_label := ""
        edit_exe := ""
        btn_capture := ""
        btn_confirm := ""
        btn_cancel := ""

        close_dlg(*) {
            if parent_dlg {
                try parent_dlg.Opt("-Disabled")
                this._RegisterActiveModal(parent_dlg.Hwnd)
            } else {
                try this.gui.Opt("-Disabled")
                this._ClearActiveModal(dlg.Hwnd)
            }
            try dlg.Destroy()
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
                            this._ShowModal("不能选择桌面或系统资源管理器！", "UCLC - 输入法自动切换", "Iconi", dlg.Hwnd)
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
                this._ShowModal("请输入软件名称！", "UCLC - 输入法自动切换", "Iconi", dlg.Hwnd)
                edit_label.Focus()
                return
            }
            if (exe == "") {
                this._ShowModal("请点击【指定目标程序】以获取进程名称！", "UCLC - 输入法自动切换", "Iconi", dlg.Hwnd)
                return
            }

            if (edit_row > 0 && target_lv) {
                target_lv.Modify(edit_row, "", label, exe)
            } else if target_lv {
                target_lv.Add("", label, exe)
            }
            close_dlg()
        }

        try {
            dlg.Add("Text", "x15 y20 w64 h20 Right", "软件名称:")
            edit_label := dlg.Add("Edit", "x85 y16 w240 h24", default_label)

            dlg.Add("Text", "x15 y55 w64 h20 Right", "进程名称:")
            edit_exe := dlg.Add("Edit", "x85 y51 w240 h24 ReadOnly", default_exe)

            btn_capture := dlg.Add("Button", "x85 y83 w240 h26", "指定目标程序")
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
        } catch Error as err {
            if parent_dlg {
                try parent_dlg.Opt("-Disabled")
                this._ClearActiveModal(dlg.Hwnd)
                this._RegisterActiveModal(parent_dlg.Hwnd)
            } else {
                try this.gui.Opt("-Disabled")
                this._ClearActiveModal(dlg.Hwnd)
            }
            try dlg.Destroy()
            this._ShowModal("打开规则编辑窗口失败：" . err.Message, "UCLC - 输入法自动切换", "Icon! 16", owner_hwnd)
        }
    }

    _GetOwnerHwnd() {
        try {
            if IsObject(this.gui)
                return this.gui.Hwnd
        } catch {
        }
        return 0
    }

    _RegisterActiveModal(hwnd) {
        if (IsObject(this.shell) && HasMethod(this.shell, "RegisterActiveModal")) {
            try this.shell.RegisterActiveModal(hwnd)
        }
    }

    _ClearActiveModal(hwnd := 0) {
        if (IsObject(this.shell) && HasMethod(this.shell, "ClearActiveModal")) {
            try this.shell.ClearActiveModal(hwnd)
        }
    }

    _IsShellValid() {
        if !IsObject(this.shell)
            return false
        if HasMethod(this.shell, "IsValid")
            return this.shell.IsValid() ? true : false
        return true
    }

    _SetStatus(text) {
        if (IsObject(this.shell) && HasMethod(this.shell, "SetStatus")) {
            try {
                this.shell.SetStatus(text)
            } catch {
            }
        }
    }

    _ShowModal(text, title, options := "", owner_hwnd := 0) {
        if (IsObject(this.shell) && HasMethod(this.shell, "ShowModalMsgBox"))
            return this.shell.ShowModalMsgBox(text, title, options, owner_hwnd)
        return UiModalHelper.ShowModalMsgBox(text, title, options, owner_hwnd)
    }
}
