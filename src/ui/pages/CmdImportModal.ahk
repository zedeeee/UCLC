#Requires AutoHotkey v2.0
#Include "..\UiCommon.ahk"
#Include "..\SettingsModel.ahk"
#Include "..\SettingsShell.ahk"

class CmdImportModal {
    static _ActiveInstance := ""

    static Show(shell, commands_page := "") {
        modal := CmdImportModal(shell, commands_page)
        CmdImportModal._ActiveInstance := modal
        return modal.ShowModal()
    }

    __New(shell, commands_page := "") {
        this.shell := shell
        this.model := ""
        if IsObject(shell) {
            try this.model := shell.model
        }
        this.commands_page := commands_page
        if (!IsObject(this.commands_page) && IsObject(shell) && HasMethod(shell, "GetPage")) {
            try this.commands_page := shell.GetPage("commands")
        }
        this.owner_gui := ""
        this.owner_hwnd := 0
        if IsObject(shell) {
            try this.owner_gui := shell.gui
            if HasMethod(shell, "GetHwnd")
                try this.owner_hwnd := shell.GetHwnd()
        }
        if (!this.owner_hwnd && IsObject(this.owner_gui))
            try this.owner_hwnd := this.owner_gui.Hwnd

        this.dlg := ""
        this.dlg_hwnd := 0
        this.import_wb_ids := [""]
        this.ddl_import_wb := ""
        this.Btn_AddWb := ""
        this.Btn_ImportCommands := ""
        this.Btn_ReadTxt := ""
        this.Btn_ScanCore := ""
        this.chk_filter_all := ""
        this.chk_filter_new := ""
        this.chk_filter_update := ""
        this.chk_filter_overwrite := ""
        this.chk_filter_same := ""
        this.chk_filter_delete := ""
        this.chk_filter_ignore := ""
        this.lv_import := ""
        this.txt_empty_lv := ""
        this.btn_mark_delete := ""
        this.btn_mark_ignore := ""
        this.txt_sel_count := ""
        this.btn_resetView := ""
        this.Btn_ApplyAll := ""
    }

    ShowModal() {
        owner_hwnd := this.owner_hwnd
        dlg := Gui("+Owner" owner_hwnd " -MinimizeBox -MaximizeBox", "导入命令ID")
        UIFont.Apply(dlg)
        this.dlg := dlg
        this.dlg_hwnd := dlg.Hwnd
        if IsObject(this.owner_gui)
            try this.owner_gui.Opt("+Disabled")
        if (IsObject(this.shell) && HasMethod(this.shell, "RegisterActiveModal"))
            try this.shell.RegisterActiveModal(dlg.Hwnd)

        dlg.Add("GroupBox", "x20 y15 w740 h65", "数据源获取")
        dlg.Add("Text", "x30 y43 w70 h20", "目标工作台:")

        sort_str := ""
        if IsObject(AppSettings.commands_obj) {
            for k, _v in AppSettings.commands_obj {
                if (k != "_comment")
                    sort_str .= AppSettings.GetWbName(k) "|||" k "`n"
            }
        }
        sort_str := Sort(Trim(sort_str, "`n"))

        wb_list3 := ["通过导入文件确定"]
        this.import_wb_ids := [""]
        loop parse sort_str, "`n", "`r" {
            if (A_LoopField == "")
                continue
            parts := StrSplit(A_LoopField, "|||")
            wb_list3.Push(parts[1])
            this.import_wb_ids.Push(parts[2])
        }

        this.ddl_import_wb := dlg.Add("DropDownList", "x100 y39 w195 Choose1", wb_list3)
        this.ddl_import_wb.ToolTip := "选择导入目标工作台"
        this.Btn_AddWb := dlg.Add("Button", "x300 y38 w24 h26", "+")
        this.Btn_AddWb.ToolTip := "添加自定义目标工作台"
        this.Btn_ImportCommands := dlg.Add("Button", "x330 y38 w118 h26", "从预设导入命令")
        this.Btn_ReadTxt := dlg.Add("Button", "x454 y38 w130 h26", "读取导出文件(.txt)")
        this.Btn_ReadTxt.ToolTip := "从 CATIA 导出的 Workshop Exposition 文件导入"
        this.Btn_ScanCore := dlg.Add("Button", "x590 y38 w150 h26", "本机命令库扫描(Core)")
        this.Btn_ScanCore.ToolTip := "从原生 uclc-core.exe 命令目录扫描并导入"

        dlg.Add("GroupBox", "x20 y90 w740 h410", "同步状态视图")
        dlg.Add("Text", "x25 y103 w60 h36 +0x200", "  筛选:")

        this.chk_filter_all := dlg.Add("CheckBox", "x85 y103 w60 h36 Checked", "全部`n(0)")
        UIFont.Apply(dlg, "s9 bold c107C10")
        dlg.Add("Text", "x155 y103 w14 h36 +0x200", "+")
        UIFont.Apply(dlg, "s9 norm cDefault")
        this.chk_filter_new := dlg.Add("CheckBox", "x169 y103 w60 h36 Checked", "新增`n(0)")

        UIFont.Apply(dlg, "s9 bold c0078D7")
        dlg.Add("Text", "x239 y103 w14 h36 +0x200", "T")
        UIFont.Apply(dlg, "s9 norm cDefault")
        this.chk_filter_update := dlg.Add("CheckBox", "x253 y103 w85 h36 Checked", "更新标题`n(0)")

        UIFont.Apply(dlg, "s9 bold c0078D7")
        dlg.Add("Text", "x348 y103 w14 h36 +0x200", "C")
        UIFont.Apply(dlg, "s9 norm cDefault")
        this.chk_filter_overwrite := dlg.Add("CheckBox", "x362 y103 w85 h36 Checked", "更新命令`n(0)")

        UIFont.Apply(dlg, "s9 bold c107C10")
        dlg.Add("Text", "x457 y103 w14 h36 +0x200", "=")
        UIFont.Apply(dlg, "s9 norm cDefault")
        this.chk_filter_same := dlg.Add("CheckBox", "x471 y103 w60 h36 Checked", "已有`n(0)")

        UIFont.Apply(dlg, "s9 bold cE81123")
        dlg.Add("Text", "x541 y103 w14 h36 +0x200", "D")
        UIFont.Apply(dlg, "s9 norm cDefault")
        this.chk_filter_delete := dlg.Add("CheckBox", "x555 y103 w75 h36 Checked", "删除`n(0)")

        UIFont.Apply(dlg, "s9 bold cE81123")
        dlg.Add("Text", "x640 y103 w14 h36 +0x200", "i")
        UIFont.Apply(dlg, "s9 norm cDefault")
        this.chk_filter_ignore := dlg.Add("CheckBox", "x654 y103 w60 h36 Checked", "忽略`n(0)")

        this.lv_import := dlg.Add("ListView", "x30 y144 w720 h306 Grid", ["标题", "命令 ID", "导入的命令 ID", "操作"])
        this.lv_import.ModifyCol(1, 160)
        this.lv_import.ModifyCol(2, 240)
        this.lv_import.ModifyCol(3, 253)
        this.lv_import.ModifyCol(4, 50)
        this.lv_import.ModifyCol(4, "Center")

        this.txt_empty_lv := dlg.Add("Text", "x250 y280 w280 h30 Center c808080 BackgroundTrans", "请点击上方按钮获取数据")

        this.btn_mark_delete := dlg.Add("Button", "x30 y460 w80 h24 Disabled", "删除选中")
        this.btn_mark_ignore := dlg.Add("Button", "x120 y460 w80 h24 Disabled", "忽略选中")
        this.txt_sel_count := dlg.Add("Text", "x220 y464 w150 h20", "已选中: 0 项")

        this.btn_resetView := dlg.Add("Button", "x30 y510 w150 h28", "重置视图")
        this.Btn_ApplyAll := dlg.Add("Button", "x600 y510 w150 h28 Default", "应用修改")

        this.ddl_import_wb.OnEvent("Change", ObjBindMethod(this, "on_target_workbench_changed"))
        this.Btn_AddWb.OnEvent("Click", ObjBindMethod(this, "OnAddTargetWorkbench"))
        this.Btn_ImportCommands.OnEvent("Click", ObjBindMethod(this, "OnImportCommands"))
        this.Btn_ReadTxt.OnEvent("Click", ObjBindMethod(this, "OnReadExportedTxt"))
        this.Btn_ScanCore.OnEvent("Click", ObjBindMethod(this, "OnScanCoreCatalog"))

        this.chk_filter_all.OnEvent("Click", ObjBindMethod(this, "on_filter_all"))
        this.chk_filter_new.OnEvent("Click", ObjBindMethod(this, "on_filter_new"))
        this.chk_filter_update.OnEvent("Click", ObjBindMethod(this, "on_filter_update"))
        this.chk_filter_overwrite.OnEvent("Click", ObjBindMethod(this, "on_filter_overwrite"))
        this.chk_filter_same.OnEvent("Click", ObjBindMethod(this, "on_filter_same"))
        this.chk_filter_delete.OnEvent("Click", ObjBindMethod(this, "on_filter_delete"))
        this.chk_filter_ignore.OnEvent("Click", ObjBindMethod(this, "on_filter_ignore"))

        this.lv_import.OnEvent("Click", ObjBindMethod(this, "on_import_list_view_click"))
        this.lv_import.OnEvent("ItemSelect", ObjBindMethod(this, "on_import_list_view_item_select"))
        this.lv_import.OnEvent("DoubleClick", ObjBindMethod(this, "on_import_list_view_double_click"))
        this.lv_import.OnEvent("ContextMenu", ObjBindMethod(this, "on_import_list_view_context_menu"))

        this.btn_mark_delete.OnEvent("Click", ObjBindMethod(this, "on_mark_items_to_delete"))
        this.btn_mark_ignore.OnEvent("Click", ObjBindMethod(this, "on_mark_items_to_ignore"))
        this.btn_resetView.OnEvent("Click", ObjBindMethod(this, "on_reset_import_view"))
        this.Btn_ApplyAll.OnEvent("Click", ObjBindMethod(this, "on_apply_import_all"))

        close_dlg(*) {
            if IsObject(this.owner_gui)
                try this.owner_gui.Opt("-Disabled")
            this.CloseModal()
        }

        dlg.OnEvent("Close", close_dlg)
        dlg.OnEvent("Escape", close_dlg)

        dlg.Show("w780 h550")
    }

    CloseModal() {
        hwnd := this.dlg_hwnd
        if IsObject(this.owner_gui)
            try this.owner_gui.Opt("-Disabled")
        if (IsObject(this.shell) && HasMethod(this.shell, "ClearActiveModal"))
            try this.shell.ClearActiveModal(hwnd)
        if IsObject(this.dlg) && this.dlg_hwnd {
            try this.dlg.Destroy()
        }
        this.dlg := ""
        this.dlg_hwnd := 0
        CmdImportModal._ActiveInstance := ""
    }

    ShowModalMsgBox(text, title, options := "", owner_hwnd := 0) {
        target_owner := owner_hwnd ? owner_hwnd : (this.dlg_hwnd ? this.dlg_hwnd : this.owner_hwnd)
        return UiModalHelper.ShowModalMsgBox(text, title, options, target_owner)
    }

    _GetField(obj, key, default_val := "") {
        if !IsObject(obj)
            return default_val
        if (obj is Map)
            return obj.Has(key) ? obj[key] : default_val
        if HasProp(obj, key)
            return obj.%key%
        if ObjHasOwnProp(obj, key)
            return obj.%key%
        return default_val
    }

    _GetSelectedTargetWb() {
        if !IsObject(this.ddl_import_wb)
            return ""
        try {
            idx := this.ddl_import_wb.Value
            if (idx > 1 && idx <= this.import_wb_ids.Length)
                return this.import_wb_ids[idx]
            text := Trim(this.ddl_import_wb.Text)
            if (text != "" && text != "通过导入文件确定")
                return text
        } catch {
        }
        return ""
    }

    _ExtractCatalogHits(res) {
        data := this._GetField(res, "data", "")
        hits := this._GetField(data, "hits", "")
        if (hits is Array)
            return hits
        return []
    }

    on_target_workbench_changed(ctrl, *) {
        target_wb := (ctrl.Value > 1 && ctrl.Value <= this.import_wb_ids.Length) ? this.import_wb_ids[ctrl.Value] : ctrl.Text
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
                    this.ddl_import_wb.Choose(found_idx)
                } else {
                    this.ddl_import_wb.Add([AppSettings.GetWbName(target_wb)])
                    this.import_wb_ids.Push(target_wb)
                    this.ddl_import_wb.Choose(this.import_wb_ids.Length)
                }
            } else {
                this.txt_empty_lv.Value := "无法从文件中解析出工作台 ID，请手动选择目标工作台"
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
        c_new := 0
        c_upd := 0
        c_ovr := 0
        c_sam := 0
        c_del := 0
        c_ign := 0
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

        this.chk_filter_all.Text := "全部`n(" c_all ")"
        this.chk_filter_new.Text := "新增`n(" c_new ")"
        this.chk_filter_update.Text := "更新标题`n(" c_upd ")"
        this.chk_filter_overwrite.Text := "更新命令`n(" c_ovr ")"
        this.chk_filter_same.Text := "已有`n(" c_sam ")"
        this.chk_filter_delete.Text := "删除`n(" c_del ")"
        this.chk_filter_ignore.Text := "忽略`n(" c_ign ")"

        showNew := this.chk_filter_new.Value
        showUpdate := this.chk_filter_update.Value
        showOverwrite := this.chk_filter_overwrite.Value
        showSame := this.chk_filter_same.Value
        showDelete := this.chk_filter_delete.Value
        showIgnore := this.chk_filter_ignore.Value

        this.lv_import.Opt("-Redraw")
        this.lv_import.Delete()
        this.txt_empty_lv.Visible := false

        for item in items {
            a := this.get_item_attr(item, "action")
            if ((a == "+" && showNew) || (a == "T" && showUpdate) || (a == "C" && showOverwrite)
                || (a == "=" && showSame) || (a == "D" && showDelete) || (a == "i" && showIgnore)) {
                title := this.get_item_attr(item, "title")
                local_id := this.get_item_attr(item, "local_id")
                imported_id := this.get_item_attr(item, "imported_id")
                this.lv_import.Add("", title, local_id, imported_id, a)
            }
        }
        if (this.lv_import.GetCount() == 0) {
            this.txt_empty_lv.Visible := true
        }
        this.lv_import.Opt("+Redraw")
        this.lv_import.ModifyCol(1, "Sort")
        this.txt_sel_count.Value := "已选中: 0 项"
    }

    handle_filter_click(ctrl) {
        if GetKeyState("Alt", "P") {
            this.chk_filter_new.Value := (ctrl == this.chk_filter_new)
            this.chk_filter_update.Value := (ctrl == this.chk_filter_update)
            this.chk_filter_overwrite.Value := (ctrl == this.chk_filter_overwrite)
            this.chk_filter_same.Value := (ctrl == this.chk_filter_same)
            this.chk_filter_delete.Value := (ctrl == this.chk_filter_delete)
            this.chk_filter_ignore.Value := (ctrl == this.chk_filter_ignore)
        }
        allChecked := this.chk_filter_new.Value && this.chk_filter_update.Value && this.chk_filter_overwrite.Value && this.chk_filter_same.Value && this.chk_filter_delete.Value && this.chk_filter_ignore.Value
        this.chk_filter_all.Value := allChecked
        this.render_import_lv()
    }

    on_filter_all(ctrl, *) {
        state := ctrl.Value
        this.chk_filter_new.Value := state
        this.chk_filter_update.Value := state
        this.chk_filter_overwrite.Value := state
        this.chk_filter_same.Value := state
        this.chk_filter_delete.Value := state
        this.chk_filter_ignore.Value := state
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
        sel_count := this.lv_import.GetCount("S")
        this.txt_sel_count.Value := "已选中: " sel_count " 项"
    }
    on_import_list_view_double_click(*) {
    }
    on_import_list_view_context_menu(*) {
    }

    _SetItemAction(item, action) {
        if HasProp(item, "action")
            item.action := action
        else if (Type(item) == "Map")
            item["action"] := action
    }

    on_mark_items_to_delete(*) {
        selected := []
        row := 0
        while (row := this.lv_import.GetNext(row))
            selected.Push(row)
        if (selected.Length == 0)
            return

        for r in selected {
            this.lv_import.Modify(r, "Col4", "D")
            title := this.lv_import.GetText(r, 1)
            old_id := this.lv_import.GetText(r, 2)
            new_id := this.lv_import.GetText(r, 3)
            for item in this.model.import_items {
                if (this.get_item_attr(item, "title") == title && this.get_item_attr(item, "local_id") == old_id && this.get_item_attr(item, "imported_id") == new_id) {
                    this._SetItemAction(item, "D")
                    break
                }
            }
        }
        this.render_import_lv()
    }

    on_mark_items_to_ignore(*) {
        selected := []
        row := 0
        while (row := this.lv_import.GetNext(row))
            selected.Push(row)
        if (selected.Length == 0)
            return

        for r in selected {
            this.lv_import.Modify(r, "Col4", "i")
            title := this.lv_import.GetText(r, 1)
            old_id := this.lv_import.GetText(r, 2)
            new_id := this.lv_import.GetText(r, 3)
            for item in this.model.import_items {
                if (this.get_item_attr(item, "title") == title && this.get_item_attr(item, "local_id") == old_id && this.get_item_attr(item, "imported_id") == new_id) {
                    this._SetItemAction(item, "i")
                    break
                }
            }
        }
        this.render_import_lv()
    }

    on_reset_import_view(*) {
        target_wb := this._GetSelectedTargetWb()
        if (target_wb == "" && this.ddl_import_wb.Value == 1)
            target_wb := "通过导入文件确定"
        this.refresh_import_diff(target_wb)
    }

    OnAddTargetWorkbench(*) {
        owner_hwnd := this.dlg_hwnd ? this.dlg_hwnd : this.owner_hwnd
        add_dlg := Gui("+Owner" owner_hwnd " +ToolWindow -MinimizeBox -MaximizeBox", "添加目标工作台")
        UIFont.Apply(add_dlg)
        if IsObject(this.dlg)
            try this.dlg.Opt("+Disabled")

        add_dlg.Add("Text", "x15 y15 w330 h20", "请输入目标工作台 ID:")
        edit_wb := add_dlg.Add("Edit", "x15 y40 w330 h24")
        btn_ok := add_dlg.Add("Button", "x150 y80 w90 h28 Default", "确定")
        btn_cancel := add_dlg.Add("Button", "x250 y80 w90 h28", "取消")

        confirmed := false
        new_wb := ""
        do_close(ok, *) {
            confirmed := ok ? true : false
            try new_wb := Trim(edit_wb.Value)
            if IsObject(this.dlg)
                try this.dlg.Opt("-Disabled")
            add_dlg.Destroy()
        }
        btn_ok.OnEvent("Click", do_close.Bind(true))
        btn_cancel.OnEvent("Click", do_close.Bind(false))
        add_dlg.OnEvent("Close", do_close.Bind(false))
        add_dlg.OnEvent("Escape", do_close.Bind(false))

        add_hwnd := add_dlg.Hwnd
        add_dlg.Show("w360 h120 Center")
        try WinWaitClose(add_hwnd)

        if (!confirmed || new_wb == "")
            return

        found_idx := 0
        for i, id in this.import_wb_ids {
            if (id == new_wb) {
                found_idx := i
                break
            }
        }
        if (found_idx > 0) {
            this.ddl_import_wb.Choose(found_idx)
        } else {
            this.ddl_import_wb.Add([AppSettings.GetWbName(new_wb)])
            this.import_wb_ids.Push(new_wb)
            this.ddl_import_wb.Choose(this.import_wb_ids.Length)
        }
        this.refresh_import_diff(new_wb)
    }

    OnReadExportedTxt(*) {
        owner_win := this.dlg
        try owner_win.Opt("+OwnDialogs")
        selectedFile := FileSelect("", , "选择 CATIA 导出的 Workshop Exposition 文件", "Text Documents (*.txt)")
        if (selectedFile = "")
            return
        try this.ddl_import_wb.Choose(1)
        try {
            this.model.parse_import_file(selectedFile)
            this.refresh_import_diff("通过导入文件确定")
        } catch Error as e {
            this.ShowModalMsgBox(e.Message, "解析错误", "Iconx", owner_win.Hwnd)
        }
    }

    OnImportCommands(*) {
        owner_win := this.dlg
        owner_hwnd := owner_win.Hwnd
        cmd_id_dir := A_ScriptDir "\data\command-id"
        if !DirExist(cmd_id_dir) {
            this.ShowModalMsgBox("未找到工作台命令库目录：" cmd_id_dir, "错误", "Iconx", owner_hwnd)
            return
        }

        dlg := Gui("+Owner" owner_hwnd " -MinimizeBox -MaximizeBox", "导入内置工作台命令")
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

        default_wb := (this.ddl_import_wb.Value > 1 && this.ddl_import_wb.Value <= this.import_wb_ids.Length) ? this.import_wb_ids[this.ddl_import_wb.Value] : ""

        fill_lv(filter_str := "") {
            lv.Opt("-Redraw")
            lv.Delete()
            default_row := 0
            for item in all_items {
                if (filter_str != "" && !InStr(item.name, filter_str) && !InStr(item.id, filter_str))
                    continue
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
                this.ShowModalMsgBox("请先选择一个工作台！", "提示", "Iconi", owner_hwnd)
                return
            }
            sel_id := lv.GetText(row, 2)
            try owner_win.Opt("-Disabled")
            dlg.Destroy()
            try {
                this.model.parse_import_file(cmd_id_dir "\" sel_id ".txt")
                this.ddl_import_wb.Choose(1)
                this.refresh_import_diff("通过导入文件确定")
            } catch Error as e {
                this.ShowModalMsgBox(e.Message, "解析错误", "Iconx", owner_hwnd)
            }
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

    OnScanCoreCatalog(*) {
        intel := ""
        if (IsObject(this.shell) && HasMethod(this.shell, "GetIntelClient"))
            intel := this.shell.GetIntelClient()
        if (!IsObject(intel) || !HasMethod(intel, "CatalogList")) {
            this.ShowModalMsgBox("本机命令库不可用：原生 uclc-core.exe 未启动或离线。`n`n您仍可使用 Workshop Exposition 导出文件（.txt）导入命令。", "本机命令库离线", "Iconi")
            return
        }

        target_wb := this._GetSelectedTargetWb()

        st := ""
        try st := intel.CatalogStatus()
        catch Error as e {
            this.ShowModalMsgBox("读取本机命令库状态失败：" . e.Message . "`n`n您仍可使用 Workshop Exposition 导出文件（.txt）导入命令。", "本机命令库不可用", "Iconx")
            return
        }
        if (!IsObject(st) || !(this._GetField(st, "ok", false))) {
            err_msg := IsObject(st) ? String(this._GetField(st, "error", "")) : ""
            if (err_msg == "")
                err_msg := "原生 uclc-core.exe 未响应"
            this.ShowModalMsgBox("读取本机命令库状态失败：" . err_msg . "`n`n您仍可使用 Workshop Exposition 导出文件（.txt）导入命令。", "本机命令库不可用", "Iconx")
            return
        }

        status_data := this._GetField(st, "data", "")
        raw_count := this._GetField(status_data, "commands_count", "")
        if (raw_count == "")
            raw_count := this._GetField(status_data, "commands_total", 0)
        count := 0
        try count := Integer(raw_count)
        catch
            count := 0

        need_scan := false
        if (count <= 0) {
            need_scan := true
        } else {
            confirm := this.ShowModalMsgBox("本机命令库当前已有 " . count . " 条命令。`n`n是否重新扫描本机 CATIA 命令库？`n（选择「否」将直接使用现有缓存）", "本机命令库扫描", "YesNo Icon?")
            if (confirm == "Yes")
                need_scan := true
        }

        if (need_scan) {
            scan_res := ""
            try scan_res := intel.CatalogScan(Map("full_rebuild", false, "scan_dlls", false))
            catch Error as e {
                this.ShowModalMsgBox("扫描本机命令库失败：" . e.Message, "扫描失败", "Iconx")
                return
            }
            if (!IsObject(scan_res) || !(this._GetField(scan_res, "ok", false))) {
                scan_err := IsObject(scan_res) ? String(this._GetField(scan_res, "error", "")) : ""
                if (scan_err == "")
                    scan_err := "未知错误"
                this.ShowModalMsgBox("扫描本机命令库失败：" . scan_err, "扫描失败", "Iconx")
                return
            }
            scan_data := this._GetField(scan_res, "data", "")
            if !(this._GetField(scan_data, "ok", true)) {
                this.ShowModalMsgBox("扫描本机命令库未返回成功状态。", "扫描失败", "Iconx")
                return
            }
            total := 0
            try total := Integer(this._GetField(scan_data, "commands_total", 0))
            catch
                total := 0
            if (total <= 0) {
                diag := this._FormatScanDiagnostics(scan_data)
                prompt := "扫描完成但未发现任何 CATIA 命令。`n是否手动指定 CATEnv 环境文件 (.txt) 或 CATIA 安装目录后重新扫描？"
                if (diag != "")
                    prompt := diag . "`n`n" . prompt
                choice := this.ShowModalMsgBox(prompt, "本机命令库扫描", "YesNo Icon?")
                empty_msg := "未发现本机 CATIA 命令。`n`n您仍可使用「读取导出文件(.txt)」导入 CATIA Workshop Exposition 导出文件（.txt）来导入命令。"
                if (choice == "Yes") {
                    manual_data := this._ManualCatalogRescan(intel)
                    if !IsObject(manual_data) {
                        this.ShowModalMsgBox(empty_msg, "本机命令库为空", "Iconi")
                        return
                    }
                    scan_data := manual_data
                    try total := Integer(this._GetField(scan_data, "commands_total", 0))
                    catch
                        total := 0
                    if (total <= 0) {
                        diag2 := this._FormatScanDiagnostics(scan_data)
                        if (diag2 != "")
                            empty_msg := diag2 . "`n`n" . empty_msg
                        this.ShowModalMsgBox(empty_msg, "本机命令库为空", "Iconi")
                        return
                    }
                } else {
                    this.ShowModalMsgBox(empty_msg, "本机命令库为空", "Iconi")
                    return
                }
            }
            warn_list := this._GetField(scan_data, "warnings", "")
            if (IsObject(warn_list) && warn_list.Length > 0) {
                warn_diag := this._FormatScanDiagnostics(scan_data)
                if (warn_diag != "")
                    this.ShowModalMsgBox("本机命令库扫描完成（发现 " . total . " 条命令），但存在以下告警：`n`n" . warn_diag, "本机命令库扫描告警", "Icon!")
            }
        }

        parsed := Map()
        wb_filter := target_wb
        offset := 0
        page_limit := 500
        max_pages := 20
        page_count := 0
        first_page := true

        loop {
            res := ""
            try res := intel.CatalogList(wb_filter, page_limit, offset)
            catch Error as e {
                this.ShowModalMsgBox("查询本机命令库失败：" . e.Message, "查询失败", "Iconx")
                return
            }
            if (!IsObject(res) || !(this._GetField(res, "ok", false))) {
                res_err := IsObject(res) ? String(this._GetField(res, "error", "")) : ""
                if (res_err == "")
                    res_err := "未知错误"
                this.ShowModalMsgBox("查询本机命令库失败：" . res_err, "查询失败", "Iconx")
                return
            }

            data := this._GetField(res, "data", "")
            total := 0
            try total := Integer(this._GetField(data, "total", 0))
            catch
                total := 0
            items := this._GetField(data, "items", "")
            if !(items is Array)
                items := []

            if (first_page && wb_filter != "" && total == 0) {
                wb_filter := ""
                offset := 0
                first_page := false
                continue
            }
            first_page := false

            for cmd in items {
                if !IsObject(cmd)
                    continue
                header_id := Trim(String(this._GetField(cmd, "header_id", "")))
                if (header_id == "")
                    continue
                title_zh := Trim(String(this._GetField(cmd, "title_zh", "")))
                title_en := Trim(String(this._GetField(cmd, "title_en", "")))
                title := (title_zh != "") ? title_zh : ((title_en != "") ? title_en : header_id)
                parsed[header_id] := title
            }

            offset += items.Length
            page_count++
            if (items.Length == 0 || offset >= total || page_count >= max_pages)
                break
        }

        if (parsed.Count == 0) {
            this.ShowModalMsgBox("本机命令库中未查询到可用命令。", "提示", "Iconi")
            return
        }

        this.model.parsed_import_data := parsed
        this.model.parsed_import_wb_id := target_wb
        this.refresh_import_diff(target_wb)
        this.render_import_lv()
        if (IsObject(this.shell) && HasMethod(this.shell, "SetStatus"))
            this.shell.SetStatus("已从本机命令库加载 " . parsed.Count . " 条命令")
    }

    _FormatScanDiagnostics(scan_data) {
        max_items := 8
        text := ""
        roots := this._GetField(scan_data, "scanned_roots", "")
        if !(roots is Array)
            roots := []
        text .= "已扫描目录（" . String(roots.Length) . "）："
        shown := 0
        for root_path in roots {
            if (shown >= max_items)
                break
            text .= "`n  • " . String(root_path)
            shown++
        }
        if (roots.Length > max_items)
            text .= "`n  … 另有 " . String(roots.Length - max_items) . " 个"

        warnings := this._GetField(scan_data, "warnings", "")
        if !(warnings is Array)
            warnings := []
        if (warnings.Length > 0) {
            text .= "`n告警（" . String(warnings.Length) . "）："
            shown := 0
            for warn in warnings {
                if (shown >= max_items)
                    break
                text .= "`n  • " . String(warn)
                shown++
            }
            if (warnings.Length > max_items)
                text .= "`n  … 另有 " . String(warnings.Length - max_items) . " 个"
        }
        return text
    }

    _ManualCatalogRescan(intel) {
        choice := this.ShowModalMsgBox("请选择手动指定的 CATIA 命令库来源：`n`n是：选择 CATEnv 环境文件 (.txt)；否：选择 CATIA 安装目录（如 ...\B28\win_b64）", "手动指定命令库来源", "YesNo Icon?")
        params := ""
        if (choice == "Yes") {
            owner_win := this.dlg
            if IsObject(owner_win)
                try owner_win.Opt("+OwnDialogs")
            selected_file := FileSelect("", , "选择 CATEnv 环境文件", "CATEnv (*.txt)")
            if (selected_file == "")
                return ""
            params := Map("full_rebuild", false, "scan_dlls", false, "auto_discover", false, "env_files", [selected_file])
        } else if (choice == "No") {
            owner_win := this.dlg
            if IsObject(owner_win)
                try owner_win.Opt("+OwnDialogs")
            selected_dir := DirSelect(, 3, "选择 CATIA 安装目录（如 ...\B28\win_b64）")
            if (selected_dir == "")
                return ""
            params := Map("full_rebuild", false, "scan_dlls", false, "auto_discover", false, "install_roots", [selected_dir])
        } else {
            return ""
        }
        if !IsObject(intel)
            return ""
        scan_res := ""
        try scan_res := intel.CatalogScan(params)
        catch Error as e {
            this.ShowModalMsgBox("扫描本机命令库失败：" . e.Message, "扫描失败", "Iconx")
            return ""
        }
        if (!IsObject(scan_res) || !(this._GetField(scan_res, "ok", false))) {
            scan_err := IsObject(scan_res) ? String(this._GetField(scan_res, "error", "")) : ""
            if (scan_err == "")
                scan_err := "未知错误"
            this.ShowModalMsgBox("扫描本机命令库失败：" . scan_err, "扫描失败", "Iconx")
            return ""
        }
        scan_data := this._GetField(scan_res, "data", "")
        if !(this._GetField(scan_data, "ok", true)) {
            this.ShowModalMsgBox("扫描本机命令库未返回成功状态。", "扫描失败", "Iconx")
            return ""
        }
        return scan_data
    }

    _BuildImportRowKey(title, old_id, new_id, action) {
        sep := Chr(0x1F)
        return String(title) sep String(old_id) sep String(new_id) sep String(action)
    }

    on_apply_import_all(*) {
        owner_win := this.dlg
        owner_hwnd := owner_win.Hwnd
        target_wb := (this.ddl_import_wb.Value > 1 && this.ddl_import_wb.Value <= this.import_wb_ids.Length) ? this.import_wb_ids[this.ddl_import_wb.Value] : this.ddl_import_wb.Text
        if (target_wb == "通过导入文件确定" || target_wb == "") {
            this.ShowModalMsgBox("请先选择目标工作台或导入文件", "提示", "Iconi", owner_hwnd)
            return
        }

        local_array := AppSettings.commands_obj.Has(target_wb) ? AppSettings.commands_obj[target_wb] : []

        selected_keys := Map()
        selected_count := 0
        row := 0
        while (row := this.lv_import.GetNext(row)) {
            title := this.lv_import.GetText(row, 1)
            old_id := this.lv_import.GetText(row, 2)
            new_id := this.lv_import.GetText(row, 3)
            action := this.lv_import.GetText(row, 4)
            selected_keys[this._BuildImportRowKey(title, old_id, new_id, action)] := true
            selected_count++
        }

        if (selected_count == 0) {
            this.ShowModalMsgBox("请先在列表中选中要应用的命令行（可多选）。", "提示", "Iconi", owner_hwnd)
            return
        }

        c_new := 0
        c_upd := 0
        c_ovr := 0
        c_del := 0
        strNew := ""
        strUpd := ""
        strOvr := ""
        strDel := ""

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
            this.ShowModalMsgBox("没有实质性的修改需要应用。", "提示", "Iconi", owner_hwnd)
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

        confirm_gui := Gui("+Owner" owner_hwnd " +ToolWindow -MinimizeBox -MaximizeBox", "确认执行以下操作")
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

        confirm_hwnd := confirm_gui.Hwnd
        owner_win.Opt("+Disabled")
        confirm_gui.Show("AutoSize Center")
        btn_cancel.Focus()
        WinWaitClose(confirm_hwnd)

        if (!user_confirmed)
            return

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

        for cmd in local_array {
            cmd_id := cmd.Has("command") ? cmd["command"] : ""
            if (cmd_id == "")
                continue

            cmd_sig := SettingsModel.GetCommandSignature(cmd)
            is_composite := (cmd.Has("args") && IsObject(cmd["args"]) && cmd["args"].Length > 0) || (cmd.Has("callback") && cmd["callback"] != "")

            if (!is_composite && selected_modifications.Has(cmd_id)) {
                mod_info := selected_modifications[cmd_id]
                if (mod_info["type"] == "D") {
                    continue
                } else if (mod_info["type"] == "C") {
                    new_cmd := cmd.Clone()
                    new_cmd["command"] := mod_info["new_id"]
                    new_cmd["desc"] := mod_info["title"]
                    new_sig := SettingsModel.GetCommandSignature(new_cmd)
                    if (!added_signatures.Has(new_sig)) {
                        added_signatures[new_sig] := true
                        new_array.Push(new_cmd)
                    }
                } else if (mod_info["type"] == "T") {
                    new_cmd := cmd.Clone()
                    new_cmd["desc"] := mod_info["title"]
                    if (!added_signatures.Has(cmd_sig)) {
                        added_signatures[cmd_sig] := true
                        new_array.Push(new_cmd)
                    }
                }
            } else {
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

        AppSettings.commands_obj[target_wb] := new_array
        if (IsObject(this.commands_page) && HasMethod(this.commands_page, "OnImportApplied"))
            this.commands_page.OnImportApplied(target_wb)
        this.ShowModalMsgBox("修改已应用！请点击主界面「保存全部命令修改」写入配置文件。", "成功", "Iconi T3", owner_hwnd)
        this.on_reset_import_view()
    }
}
