#Requires AutoHotkey v2.0
#Include "..\..\UiCommon.ahk"
#Include "..\..\SettingsShell.ahk"

class CatiaMButtonPage extends ISettingsPage {
    gui := ""
    shell := ""
    controls := []
    chk_catia_mbutton := ""
    txt_catia_mbutton_desc := ""
    _loading_settings := false

    Meta() {
        return {
            id: "catia_mbutton",
            title: "1. CATIA 中键增强",
            heading: "CATIA 中键增强设置",
            order: 10
        }
    }

    Build(gui_obj, shell) {
        this.gui := gui_obj
        this.shell := shell
        this.controls := []

        this.chk_catia_mbutton := gui_obj.Add("Checkbox", "x225 y82 h20", "中键功能增强")
        this.chk_catia_mbutton.ToolTip := "在 CATIA 弹窗中：Alt + 中键 = 确认，Shift + 中键 = 预览"
        this.txt_catia_mbutton_desc := gui_obj.Add("Text", "x225 y116 w290 h72 c666666", "说明：增强 CATIA 弹窗中的鼠标中键组合快捷键：`n`n• Alt ＋ 中键 ＝ 确认 (OK)`n• Shift ＋ 中键 ＝ 预览 (Preview)")
        this.controls.Push(this.chk_catia_mbutton, this.txt_catia_mbutton_desc)
    }

    Bind(shell) {
        if IsObject(shell)
            this.shell := shell
        if IsObject(this.chk_catia_mbutton)
            this.chk_catia_mbutton.OnEvent("Click", ObjBindMethod(this, "OnCatiaMButtonClick"))
    }

    Load(shell) {
        if IsObject(shell)
            this.shell := shell
        if !IsObject(this.chk_catia_mbutton)
            return
        this._loading_settings := true
        try {
            if (AppSettings.config_obj.Has("CatiaMButton") && Type(AppSettings.config_obj["CatiaMButton"]) == "Map" && AppSettings.config_obj["CatiaMButton"].Has("Enabled")) {
                this.chk_catia_mbutton.Value := AppSettings.ToBoolInt(AppSettings.config_obj["CatiaMButton"]["Enabled"], 0)
            } else {
                this.chk_catia_mbutton.Value := 0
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

    OnCatiaMButtonClick(*) {
        if (this._loading_settings || !this._IsShellValid())
            return
        val := this.chk_catia_mbutton.Value ? 1 : 0
        old := (AppSettings.config_obj.Has("CatiaMButton") && Type(AppSettings.config_obj["CatiaMButton"]) == "Map" && AppSettings.config_obj["CatiaMButton"].Has("Enabled"))
            ? AppSettings.ToBoolInt(AppSettings.config_obj["CatiaMButton"]["Enabled"], 0)
            : 0
        try {
            AppSettings.SaveConfigPatch("CatiaMButton", Map("Enabled", val))
        } catch Error as err {
            this.chk_catia_mbutton.Value := old
            this._ShowModal("保存 CATIA 中键增强设置失败：" . err.Message, "保存失败", "Icon! 16")
            return
        }
    }

    _IsShellValid() {
        if !IsObject(this.shell)
            return false
        if HasMethod(this.shell, "IsValid")
            return this.shell.IsValid() ? true : false
        return true
    }

    _ShowModal(text, title, options := "", owner_hwnd := 0) {
        if (IsObject(this.shell) && HasMethod(this.shell, "ShowModalMsgBox"))
            return this.shell.ShowModalMsgBox(text, title, options, owner_hwnd)
        return UiModalHelper.ShowModalMsgBox(text, title, options, owner_hwnd)
    }
}
