#Requires AutoHotkey v2.0
#Include "..\..\UiCommon.ahk"
#Include "..\..\SettingsShell.ahk"

class EverythingSettingsPage extends ISettingsPage {
    gui := ""
    shell := ""
    controls := []
    chk_everything := ""
    txt_everything_path := ""
    edit_everything_path := ""
    btn_browse_everything := ""
    txt_everything_hotkey := ""
    edit_everything_hotkey := ""
    txt_everything_desc := ""
    ih := ""
    _focused_ctrl := ""
    _is_active := false
    _everything_path_timer_fn := ""
    _loading_settings := false

    Meta() {
        return {
            id: "everything",
            title: "3. Everything 快速呼出",
            heading: "Everything 快速呼出设置",
            order: 30
        }
    }

    Build(gui_obj, shell) {
        this.gui := gui_obj
        this.shell := shell
        this.controls := []
        this._focused_ctrl := ""
        this._is_active := false

        this.chk_everything := gui_obj.Add("Checkbox", "x225 y82 h20", "Everything 快速呼出")
        this.chk_everything.ToolTip := "双击右 Ctrl 键或按下设定快捷键唤起 Everything"
        this.txt_everything_path := gui_obj.Add("Text", "x225 y116 w290 h20", "Everything.exe 可执行文件路径:")
        this.edit_everything_path := gui_obj.Add("Edit", "x225 y138 w255 h24", "")
        this.btn_browse_everything := gui_obj.Add("Button", "x485 y138 w35 h24", "...")
        this.btn_browse_everything.ToolTip := "选择 Everything.exe 所在路径"
        this.txt_everything_hotkey := gui_obj.Add("Text", "x225 y174 w150 h20", "显示窗口快捷键 (热键):")
        this.edit_everything_hotkey := gui_obj.Add("Edit", "x380 y171 w140 h24", "")
        this.txt_everything_desc := gui_obj.Add("Text", "x225 y206 w290 h112 c666666", "说明：支持双击【右 Ctrl】或按设定的热键唤起 Everything。`n`n提示：可直接在上方编辑框录入或修改热键（自动保存），双击标签可清空；请确保与 Everything「选项」->「键盘」->「显示窗口」中的热键保持一致。")
        this.controls.Push(this.chk_everything, this.txt_everything_path, this.edit_everything_path, this.btn_browse_everything, this.txt_everything_hotkey, this.edit_everything_hotkey, this.txt_everything_desc)
    }

    Bind(shell) {
        if IsObject(shell)
            this.shell := shell
        if !IsObject(this.chk_everything)
            return
        this.chk_everything.OnEvent("Click", ObjBindMethod(this, "OnEverythingEnabledClick"))
        this.btn_browse_everything.OnEvent("Click", ObjBindMethod(this, "BrowseEverything"))
        this.edit_everything_path.OnEvent("Change", ObjBindMethod(this, "OnEverythingPathChange"))
        this.edit_everything_path.OnEvent("LoseFocus", ObjBindMethod(this, "OnEverythingPathLoseFocus"))
        this.txt_everything_path.OnEvent("Click", ObjBindMethod(this, "OnEverythingPathClear"))
        this.edit_everything_hotkey.OnEvent("Focus", ObjBindMethod(this, "OnEverythingHotkeyFocus"))
        this.edit_everything_hotkey.OnEvent("LoseFocus", ObjBindMethod(this, "OnEverythingHotkeyLoseFocus"))
        this.txt_everything_hotkey.OnEvent("Click", ObjBindMethod(this, "OnEverythingHotkeyClear"))
    }

    Load(shell) {
        if IsObject(shell)
            this.shell := shell
        if !IsObject(this.chk_everything)
            return
        this._loading_settings := true
        try {
            this.chk_everything.Value := AppSettings.Everything_Enabled ? 1 : 0
            this.edit_everything_path.Value := AppSettings.Everything_Path
            this.edit_everything_hotkey.Value := AppSettings.Everything_Hotkey
        } finally {
            this._loading_settings := false
        }
    }

    SetVisible(visible) {
        for ctrl in this.controls {
            if IsObject(ctrl)
                ctrl.Visible := visible ? true : false
        }
    }

    OnActivate(shell) {
        if IsObject(shell)
            this.shell := shell
        this._is_active := true
    }

    OnDeactivate(shell) {
        if IsObject(shell)
            this.shell := shell
        this._is_active := false
        this._focused_ctrl := ""
        this._StopInputHook()
        this.FlushPending()
    }

    FlushPending() {
        this._StopInputHook()
        ok := true
        if (!this._FlushEverythingHotkey())
            ok := false
        if (!this._FlushEverythingPath())
            ok := false
        return ok
    }

    Dispose() {
        this._is_active := false
        this._focused_ctrl := ""
        this._StopInputHook()
        try this._FlushEverythingPath()
        try this._FlushEverythingHotkey()
        if (this.HasProp("_everything_path_timer_fn") && this._everything_path_timer_fn) {
            try SetTimer(this._everything_path_timer_fn, 0)
            this._everything_path_timer_fn := ""
        }
        try AppSettings.UnregisterPendingFlush("ui_everything_path")
    }

    OnEverythingEnabledClick(*) {
        if (this._loading_settings || !this._IsShellValid())
            return
        val := this.chk_everything.Value ? 1 : 0
        old := AppSettings.Everything_Enabled ? 1 : 0
        try {
            AppSettings.SaveConfigPatch("Everything", Map("Enabled", val))
        } catch Error as err {
            this.chk_everything.Value := old
            AppSettings.Everything_Enabled := old
            this._ShowModal("保存 Everything 设置失败：" . err.Message, "保存失败", "Icon! 16")
            return
        }
        AppSettings.Everything_Enabled := val
        this._SyncDesktopExtrasRuntime()
    }

    BrowseEverything(*) {
        path := FileSelect(, , "请选择 Everything.exe", "程序 (*.exe)")
        if path {
            this.edit_everything_path.Value := path
            this._FlushEverythingPath()
        }
    }

    OnEverythingPathChange(*) {
        if (this._loading_settings || !this._IsShellValid())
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
        if (this._loading_settings || !this._IsShellValid())
            return
        this.edit_everything_path.Value := ""
        this.edit_everything_path.Focus()
        if (this._FlushEverythingPath())
            this._SetStatus("已清空 Everything 可执行文件路径")
    }

    _FlushEverythingPath() {
        AppSettings.UnregisterPendingFlush("ui_everything_path")
        if (this.HasProp("_everything_path_timer_fn") && this._everything_path_timer_fn) {
            try SetTimer(this._everything_path_timer_fn, 0)
        }
        if (this._loading_settings || !this._IsShellValid())
            return true
        path := Trim(this.edit_everything_path.Value)
        old_path := String(AppSettings.Everything_Path)
        if (path == old_path)
            return true
        try {
            AppSettings.SaveConfigPatch("Everything", Map("Path", path))
        } catch Error as err {
            this.edit_everything_path.Value := old_path
            this._ShowModal("保存 Everything 路径失败：" . err.Message, "保存失败", "Icon! 16")
            return false
        }
        AppSettings.Everything_Path := path
        this._SyncDesktopExtrasRuntime()
        return true
    }

    OnEverythingHotkeyFocus(GuiCtrlObj, *) {
        this._focused_ctrl := ""
        this._StopInputHook()
        this._focused_ctrl := GuiCtrlObj
        ih := InputHook("L1 M")
        ih.KeyOpt("{All}", "E")
        ih.KeyOpt("{LCtrl}{RCtrl}{LAlt}{RAlt}{LShift}{RShift}{LWin}{RWin}", "-E")
        ih.OnEnd := ObjBindMethod(this, "OnEverythingInputHookEnd", GuiCtrlObj)
        this.ih := ih
        ih.Start()
    }

    OnEverythingHotkeyLoseFocus(GuiCtrlObj, *) {
        if (this._focused_ctrl == GuiCtrlObj)
            this._focused_ctrl := ""
        this._StopInputHook()
        this._FlushEverythingHotkey()
    }

    OnEverythingInputHookEnd(GuiCtrlObj, ih) {
        try {
            _ := GuiCtrlObj.Hwnd
        } catch {
            return
        }
        if (this.HasProp("ih") && this.ih && this.ih != ih)
            return
        if (this.HasProp("ih") && this.ih == ih)
            this.ih := ""
        restart := (this._is_active && this._focused_ctrl == GuiCtrlObj)
        if (ih.EndReason = "EndKey") {
            key := ih.EndKey
            if (key = "Backspace" || key = "Delete") {
                GuiCtrlObj.Value := ""
            } else if (key = "Escape" || key = "Tab" || key = "Enter" || key = "NumpadEnter") {
                restart := false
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
                GuiCtrlObj.Value := format_hotkey_for_display(mods . key)
            }
        }
        this._FlushEverythingHotkey()
        if (restart) {
            try {
                if (this.gui.FocusedCtrl == GuiCtrlObj)
                    this.OnEverythingHotkeyFocus(GuiCtrlObj)
            }
        }
    }

    OnEverythingHotkeyClear(*) {
        if (this._loading_settings || !this._IsShellValid())
            return
        this.edit_everything_hotkey.Value := ""
        this.edit_everything_hotkey.Focus()
        if (this._FlushEverythingHotkey())
            this._SetStatus("已清空 Everything 呼出热键")
    }

    _FlushEverythingHotkey() {
        if (this._loading_settings || !this._IsShellValid())
            return true
        hk := Trim(this.edit_everything_hotkey.Value)
        old_hk := String(AppSettings.Everything_Hotkey)
        if (hk == old_hk)
            return true
        try {
            AppSettings.SaveConfigPatch("Everything", Map("Hotkey", hk))
        } catch Error as err {
            this.edit_everything_hotkey.Value := old_hk
            this._ShowModal("保存 Everything 热键失败：" . err.Message, "保存失败", "Icon! 16")
            return false
        }
        AppSettings.Everything_Hotkey := hk
        this._SyncDesktopExtrasRuntime()
        return true
    }

    _StopInputHook() {
        ih := ""
        if (this.HasProp("ih") && this.ih) {
            ih := this.ih
            this.ih := ""
        }
        this._focused_ctrl := ""
        if IsObject(ih)
            try ih.Stop()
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

class SystemHotkeysSettingsPage extends ISettingsPage {
    gui := ""
    shell := ""
    controls := []
    chk_volume := ""
    txt_volume_desc := ""
    txt_calc_divider := ""
    chk_calc := ""
    edit_calc_hotkey := ""
    txt_calc_desc := ""
    ih := ""
    _focused_ctrl := ""
    _is_active := false
    _loading_settings := false

    Meta() {
        return {
            id: "system_hotkeys",
            title: "4. 系统快捷键",
            heading: "系统快捷键设置",
            order: 40
        }
    }

    Build(gui_obj, shell) {
        this.gui := gui_obj
        this.shell := shell
        this.controls := []
        this._focused_ctrl := ""
        this._is_active := false

        this.chk_volume := gui_obj.Add("Checkbox", "x225 y82 h20", "音量快速调节")
        this.chk_volume.ToolTip := "按住 右Alt 键并滚动鼠标滚轮调节音量，点击鼠标中键静音"
        this.txt_volume_desc := gui_obj.Add("Text", "x240 y108 w275 h40 c666666", "• 按住【右Alt】＋ 鼠标滚轮：上下调节系统音量`n• 点击【鼠标滚轮（中键）】：一键静音/解除静音")
        this.txt_calc_divider := gui_obj.Add("Text", "x225 y156 w290 h1 0x10")
        this.chk_calc := gui_obj.Add("Checkbox", "x225 y172 h20", "打开计算器")
        this.chk_calc.ToolTip := "快捷唤起系统自带计算器，多次按下可在前后台间捞起窗口"
        this.edit_calc_hotkey := gui_obj.Add("Edit", "x315 y169 w140 h24", "")
        this.edit_calc_hotkey.ToolTip := "鼠标点进热键录入框里，直接按下你想绑定的快捷键组合"
        SendMessage(0x1501, 1, StrPtr("点击录入热键"), this.edit_calc_hotkey.Hwnd)
        this.txt_calc_desc := gui_obj.Add("Text", "x225 y206 w290 h40 c666666", "说明：录入组合快捷键（如 Win + C）。按下即可快速呼出或隐藏系统计算器，方便切换使用。")
        this.controls.Push(this.chk_volume, this.txt_volume_desc, this.txt_calc_divider, this.chk_calc, this.edit_calc_hotkey, this.txt_calc_desc)
    }

    Bind(shell) {
        if IsObject(shell)
            this.shell := shell
        if !IsObject(this.chk_volume)
            return
        this.chk_volume.OnEvent("Click", ObjBindMethod(this, "OnVolumeClick"))
        this.chk_calc.OnEvent("Click", ObjBindMethod(this, "OnCalcClick"))
        this.edit_calc_hotkey.OnEvent("Focus", ObjBindMethod(this, "OnCalcHotkeyFocus"))
        this.edit_calc_hotkey.OnEvent("LoseFocus", ObjBindMethod(this, "OnCalcHotkeyLoseFocus"))
    }

    Load(shell) {
        if IsObject(shell)
            this.shell := shell
        if !IsObject(this.chk_volume)
            return
        this._loading_settings := true
        try {
            this.chk_volume.Value := AppSettings.Volume_Enabled ? 1 : 0
            this.chk_calc.Value := AppSettings.Calc_Enabled ? 1 : 0
            this.edit_calc_hotkey.Value := AppSettings.Calc_Hotkey
            if (AppSettings.Calc_Hotkey == "") {
                this.chk_calc.Opt("+Disabled")
                this.chk_calc.Value := 0
            } else {
                this.chk_calc.Opt("-Disabled")
            }
        } finally {
            this._loading_settings := false
        }
    }

    SetVisible(visible) {
        for ctrl in this.controls {
            if IsObject(ctrl)
                ctrl.Visible := visible ? true : false
        }
    }

    OnActivate(shell) {
        if IsObject(shell)
            this.shell := shell
        this._is_active := true
    }

    OnDeactivate(shell) {
        if IsObject(shell)
            this.shell := shell
        this._is_active := false
        this._focused_ctrl := ""
        this._StopInputHook()
        this.FlushPending()
    }

    FlushPending() {
        this._StopInputHook()
        if (!this._FlushCalcHotkey())
            return false
        return true
    }

    Dispose() {
        this._is_active := false
        this._focused_ctrl := ""
        this._StopInputHook()
        try this._FlushCalcHotkey()
    }

    OnVolumeClick(*) {
        if (this._loading_settings || !this._IsShellValid())
            return
        val := this.chk_volume.Value ? 1 : 0
        old := AppSettings.Volume_Enabled ? 1 : 0
        try {
            AppSettings.SaveConfigPatch("Volume", Map("Enabled", val))
        } catch Error as err {
            this.chk_volume.Value := old
            AppSettings.Volume_Enabled := old
            this._ShowModal("保存音量快捷键设置失败：" . err.Message, "保存失败", "Icon! 16")
            return
        }
        AppSettings.Volume_Enabled := val
        this._SyncDesktopExtrasRuntime()
    }

    OnCalcHotkeyFocus(GuiCtrlObj, *) {
        this._focused_ctrl := ""
        this._StopInputHook()
        this._focused_ctrl := GuiCtrlObj
        ih := InputHook("L1 M")
        ih.KeyOpt("{All}", "E")
        ih.KeyOpt("{LCtrl}{RCtrl}{LAlt}{RAlt}{LShift}{RShift}{LWin}{RWin}", "-E")
        ih.OnEnd := ObjBindMethod(this, "OnCalcInputHookEnd", GuiCtrlObj)
        this.ih := ih
        ih.Start()
    }

    OnCalcHotkeyLoseFocus(GuiCtrlObj, *) {
        if (this._focused_ctrl == GuiCtrlObj)
            this._focused_ctrl := ""
        this._StopInputHook()
        this._FlushCalcHotkey()
    }

    OnCalcInputHookEnd(GuiCtrlObj, ih) {
        try {
            _ := GuiCtrlObj.Hwnd
        } catch {
            return
        }
        if (this.HasProp("ih") && this.ih && this.ih != ih)
            return
        if (this.HasProp("ih") && this.ih == ih)
            this.ih := ""
        restart := (this._is_active && this._focused_ctrl == GuiCtrlObj)
        if (ih.EndReason = "EndKey") {
            key := ih.EndKey
            if (key = "Backspace" || key = "Delete") {
                GuiCtrlObj.Value := ""
            } else if (key = "Escape" || key = "Tab" || key = "Enter" || key = "NumpadEnter") {
                restart := false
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
                GuiCtrlObj.Value := format_hotkey_for_display(mods . key)
            }
        }

        if (GuiCtrlObj.Value == "") {
            this.chk_calc.Opt("+Disabled")
            this.chk_calc.Value := 0
        } else {
            this.chk_calc.Opt("-Disabled")
        }
        this._FlushCalcHotkey()

        if (restart) {
            try {
                if (this.gui.FocusedCtrl == GuiCtrlObj)
                    this.OnCalcHotkeyFocus(GuiCtrlObj)
            }
        }
    }

    OnCalcClick(*) {
        if (this._loading_settings || !this._IsShellValid())
            return
        hk := Trim(this.edit_calc_hotkey.Value)
        if (hk == "") {
            this.chk_calc.Value := 0
            this.chk_calc.Opt("+Disabled")
        }
        val := (hk != "" && this.chk_calc.Value) ? 1 : 0
        old_en := AppSettings.Calc_Enabled ? 1 : 0
        old_hk := String(AppSettings.Calc_Hotkey)
        try {
            AppSettings.SaveConfigPatch("Calculator", Map("Enabled", val, "Hotkey", hk))
        } catch Error as err {
            this.chk_calc.Value := old_en
            this.edit_calc_hotkey.Value := old_hk
            this.chk_calc.Opt(old_hk == "" ? "+Disabled" : "-Disabled")
            AppSettings.Calc_Enabled := old_en
            AppSettings.Calc_Hotkey := old_hk
            this._ShowModal("保存计算器设置失败：" . err.Message, "保存失败", "Icon! 16")
            return
        }
        AppSettings.Calc_Enabled := val
        AppSettings.Calc_Hotkey := hk
        this._SyncDesktopExtrasRuntime()
        this._SetStatus("计算器快捷键修改已保存并立即生效。")
    }

    OnCalcHotkeyClear(*) {
        if (this._loading_settings || !this._IsShellValid())
            return
        old_en := AppSettings.Calc_Enabled ? 1 : 0
        old_hk := String(AppSettings.Calc_Hotkey)
        this.edit_calc_hotkey.Value := ""
        this.chk_calc.Value := 0
        this.chk_calc.Opt("+Disabled")
        try {
            AppSettings.SaveConfigPatch("Calculator", Map("Enabled", 0, "Hotkey", ""))
        } catch Error as err {
            this.edit_calc_hotkey.Value := old_hk
            this.chk_calc.Value := old_en
            this.chk_calc.Opt(old_hk == "" ? "+Disabled" : "-Disabled")
            AppSettings.Calc_Enabled := old_en
            AppSettings.Calc_Hotkey := old_hk
            this._ShowModal("清空计算器热键失败：" . err.Message, "保存失败", "Icon! 16")
            return
        }
        AppSettings.Calc_Enabled := 0
        AppSettings.Calc_Hotkey := ""
        this._SyncDesktopExtrasRuntime()
        this.edit_calc_hotkey.Focus()
        this._SetStatus("已清空计算器热键")
    }

    _FlushCalcHotkey() {
        if (this._loading_settings || !this._IsShellValid())
            return true
        hk := Trim(this.edit_calc_hotkey.Value)
        if (hk == "") {
            this.chk_calc.Value := 0
            this.chk_calc.Opt("+Disabled")
        } else {
            this.chk_calc.Opt("-Disabled")
        }
        en := (hk != "" && this.chk_calc.Value) ? 1 : 0
        old_en := AppSettings.Calc_Enabled ? 1 : 0
        old_hk := String(AppSettings.Calc_Hotkey)
        if (en == old_en && hk == old_hk)
            return true
        try {
            AppSettings.SaveConfigPatch("Calculator", Map("Enabled", en, "Hotkey", hk))
        } catch Error as err {
            this.edit_calc_hotkey.Value := old_hk
            this.chk_calc.Value := old_en
            this.chk_calc.Opt(old_hk == "" ? "+Disabled" : "-Disabled")
            AppSettings.Calc_Enabled := old_en
            AppSettings.Calc_Hotkey := old_hk
            this._ShowModal("保存计算器热键失败：" . err.Message, "保存失败", "Icon! 16")
            return false
        }
        AppSettings.Calc_Enabled := en
        AppSettings.Calc_Hotkey := hk
        this._SyncDesktopExtrasRuntime()
        return true
    }

    _StopInputHook() {
        ih := ""
        if (this.HasProp("ih") && this.ih) {
            ih := this.ih
            this.ih := ""
        }
        this._focused_ctrl := ""
        if IsObject(ih)
            try ih.Stop()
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
