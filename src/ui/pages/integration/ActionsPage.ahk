#Requires AutoHotkey v2.0
#Include "..\..\UiCommon.ahk"
#Include "..\..\SettingsShell.ahk"

class ActionsPage extends ISettingsPage {
    gui := ""
    shell := ""
    view := ""
    controls := []
    _controls_ready := false

    __New() {
        this.controls := []
        this._controls_ready := false
    }

    Meta() {
        return { id: "actions", title: "7. 扩展 / Actions", heading: "扩展 / Actions 管理", order: 70 }
    }

    Build(gui_obj, shell) {
        this.gui := gui_obj
        this.view := gui_obj
        this.shell := shell
        this.controls := []

        ; [7] 扩展 / Actions 面板（仅官方源码内静态注册的内置 Action）
        c7_desc := this._AddCtrl("Text", "x225 y78 w290 h34 c666666", "管理官方内置扩展（启停即时写入 config.json 并同步常驻服务）。")
        c7_lv := this._AddCtrl("ListView", "x225 y116 w290 h172 Grid -Multi", ["名称", "类型", "状态", "ID"])
        c7_lv.ModifyCol(1, 128)
        c7_lv.ModifyCol(2, 54)
        c7_lv.ModifyCol(3, 62)
        c7_lv.ModifyCol(4, 0)
        this.view.Lv_Actions := c7_lv
        c7_btnToggle := this._AddCtrl("Button", "x225 y296 w88 h26", "启用/禁用")
        this.view.Btn_ToggleAction := c7_btnToggle
        c7_btnCfg := this._AddCtrl("Button", "x321 y296 w88 h26", "配置...")
        this.view.Btn_ConfigAction := c7_btnCfg
        c7_btnRefresh := this._AddCtrl("Button", "x417 y296 w98 h26", "刷新状态")
        this.view.Btn_RefreshActions := c7_btnRefresh
        c7_hint := this._AddCtrl("Text", "x225 y330 w290 h51 c666666", "选中一项查看说明、依赖与运行状态。")
        this.view.Txt_ActionHint := c7_hint

        this._controls_ready := true
    }

    Bind(shell) {
        if IsObject(shell)
            this.shell := shell
        if !this._controls_ready
            return
        this.view.Lv_Actions.OnEvent("ItemSelect", ObjBindMethod(this, "OnActionListSelect"))
        this.view.Btn_ToggleAction.OnEvent("Click", ObjBindMethod(this, "OnToggleActionClick"))
        this.view.Btn_ConfigAction.OnEvent("Click", ObjBindMethod(this, "OnConfigActionClick"))
        this.view.Btn_RefreshActions.OnEvent("Click", ObjBindMethod(this, "RefreshActionsList"))
    }

    Load(shell) {
        if IsObject(shell)
            this.shell := shell
        if !this._controls_ready
            return
        this.RefreshActionsList()
    }

    OnActivate(shell) {
        if IsObject(shell)
            this.shell := shell
        if !this._controls_ready
            return
        this.RefreshActionsList()
    }

    SetVisible(visible) {
        for ctrl in this.controls {
            if IsObject(ctrl) {
                try ctrl.Visible := visible ? true : false
            }
        }
    }

    ShowModalMsgBox(text, title, options := "", owner_hwnd := 0) {
        if (IsObject(this.shell) && HasMethod(this.shell, "ShowModalMsgBox"))
            return this.shell.ShowModalMsgBox(text, title, options, owner_hwnd)
        return ""
    }

    SetStatus(text) {
        if (IsObject(this.shell) && HasMethod(this.shell, "SetStatus"))
            this.shell.SetStatus(text)
    }

    is_valid() {
        return (this._controls_ready && IsObject(this.shell)) ? true : false
    }

    _AddCtrl(ctrl_type, options, text := "") {
        if (text == "")
            ctrl := this.gui.Add(ctrl_type, options)
        else
            ctrl := this.gui.Add(ctrl_type, options, text)
        this.controls.Push(ctrl)
        return ctrl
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
        this.SetStatus(Format("已{1}扩展：{2}", next_state ? "启用" : "禁用", id))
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
            this.SetStatus(res.message)
    }
}
