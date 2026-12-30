#Requires AutoHotkey v2.0
#Include "..\UiCommon.ahk"
#Include "..\SettingsModel.ahk"
#Include "..\SettingsShell.ahk"
#Include "CmdImportModal.ahk"

class CommandsPage extends ISettingsPage {
    __New() {
        this.gui := ""
        this.shell := ""
        this.model := ""
        this.current_selected_cmd := ""
        this.current_selected_wb := ""
        this.current_selected_item := 0
        this.active_input_hook := ""
        this.ih := ""
        this.focused_ctrl := ""
        this._is_active := false
        this.is_rendering := false
        this.is_validating := false
        this._loading_settings := false
        this._blur_timer_fn := ""
        this._pending_move_origins := Map()
        this.item_map := Map()
        this.tv_map := this.item_map
        this.workbench_ids := [""]
        this.last_ddl_items_str := ""
        this.alias_pool := []
        this.button_alias_pool := []
        this.alias_edits := []
        this.btn_add_alias := []
        this.btn_del_alias := []
        this.hotkey_pool := []
        this.hk_edits := []
        this.hotkey_edits := []
        this.btn_add_hk := []
        this.btn_del_hk := []
        this.tv_commands := ""
        this.tv_alias := ""
        this.tv_imagelist := 0
        this.ddl_wb := ""
        this.ddl_workbench := ""
        this.txt_search_label := ""
        this.Txt_Search := ""
        this.edit_search := ""
        this.Txt_Cat := ""
        this.txt_wb_name := ""
        this.Txt_CatVal := ""
        this.Txt_Desc := ""
        this.edit_desc := ""
        this.Txt_Cmd := ""
        this.txt_cmd_id := ""
        this.Edit_Cmd := ""
        this.Txt_Alias := ""
        this.Txt_Hotkey := ""
        this.btn_revert := ""
        this.Btn_Revert := ""
        this.btn_revert_all := ""
        this.Btn_RevertAll := ""
        this.btn_save := ""
        this.btn_import_cmd := ""
        this.Btn_OpenCmdLib := ""
        this.btn_clear_aliases := ""
        this.btn_clear_hks := ""
    }

    Meta() {
        return { id: "commands", title: "命令", order: 10 }
    }

    Build(gui_obj, shell) {
        this.gui := gui_obj
        this.shell := shell
        if IsObject(shell) && HasProp(shell, "model")
            this.model := shell.model

        this.tv_commands := gui_obj.Add("TreeView", "x20 y45 w190 h330")
        this.tv_alias := this.tv_commands
        try {
            this.tv_imagelist := DllCall("ImageList_Create", "int", 16, "int", 16, "uint", 0x20, "int", 1, "int", 1, "ptr")
            if this.tv_imagelist
                this.tv_commands.SetImageList(this.tv_imagelist, 0)
        } catch {
            this.tv_imagelist := 0
        }

        this.btn_import_cmd := gui_obj.Add("Button", "x20 y380 w190 h28", "导入命令ID")
        this.btn_import_cmd.ToolTip := "从本地文件或本机命令库批量导入新的命令"
        this.Btn_OpenCmdLib := this.btn_import_cmd

        gui_obj.Add("Text", "x235 y43 w60 h20", "工作台:")
        this.ddl_wb := gui_obj.Add("DropDownList", "x295 y40 w195 Choose1", ["全部工作台"])
        this.ddl_wb.ToolTip := "按所属工作台过滤左侧命令列表"
        this.ddl_workbench := this.ddl_wb

        this.txt_search_label := gui_obj.Add("Text", "x235 y73 w60 h20", "搜　索:")
        this.Txt_Search := this.txt_search_label
        this.edit_search := gui_obj.Add("Edit", "x295 y72 w195")
        this.edit_search.ToolTip := "支持拼音首字母模糊匹配"

        gui_obj.Add("Text", "x230 y100 w270 h1 0x10")
        gui_obj.Add("Text", "x230 y113 w270 h20 c0055AA", "■ 命令详细属性")

        this.btn_clear_aliases := gui_obj.Add("Button", "x382 y110 w56 h18 Disabled", "清空别名")
        this.btn_clear_hks := gui_obj.Add("Button", "x442 y110 w58 h18 Disabled", "清空热键")

        this.Txt_Cat := gui_obj.Add("Text", "x235 y139 w60 h20 Hidden", "所属模块:")
        this.txt_wb_name := gui_obj.Add("Text", "x295 y139 w195 h20 cBlue Hidden", "")
        this.Txt_CatVal := this.txt_wb_name

        this.Txt_Desc := gui_obj.Add("Text", "x235 y169 w60 h20 Hidden", "功能描述:")
        this.Txt_Desc.ToolTip := "显示该命令的具体功能说明"
        this.edit_desc := gui_obj.Add("Edit", "x295 y168 w195 Hidden ReadOnly", "")
        this.edit_desc.ToolTip := "显示该命令的具体功能说明"

        this.Txt_Cmd := gui_obj.Add("Text", "x235 y199 w60 h20 Hidden", "执行指令:")
        this.Txt_Cmd.ToolTip := "底层 CATIA 命令标识符，通常自动导入生成，无需手动修改"
        this.txt_cmd_id := gui_obj.Add("Edit", "x295 y198 w195 Hidden ReadOnly", "")
        this.txt_cmd_id.ToolTip := "底层 CATIA 命令标识符，通常自动导入生成，无需手动修改"
        this.Edit_Cmd := this.txt_cmd_id

        this.Txt_Alias := gui_obj.Add("Text", "x235 y229 w60 h20 Hidden", "触发别名:")
        this.Txt_Alias.ToolTip := "在 CATIA 绘图区内直接输入这些字母即可快速触发该命令"

        this.alias_pool := []
        this.btn_add_alias := []
        this.btn_del_alias := []
        loop 3 {
            e := gui_obj.Add("Edit", "x295 y0 w135 Hidden Uppercase", "")
            btn_add := gui_obj.Add("Button", "x440 y0 w24 h24 Hidden", "+")
            btn_del := gui_obj.Add("Button", "x466 y0 w24 h24 Hidden", "-")
            this.alias_pool.Push({ e: e, add: btn_add, del: btn_del })
            this.btn_add_alias.Push(btn_add)
            this.btn_del_alias.Push(btn_del)
        }

        this.Txt_Hotkey := gui_obj.Add("Text", "x235 y0 w60 h20 Hidden", "绑定热键:")
        this.Txt_Hotkey.ToolTip := "绑定全局键盘快捷键（例如：Ctrl+Shift+A），按下即触发"
        this.hotkey_pool := []
        this.btn_add_hk := []
        this.btn_del_hk := []
        loop 2 {
            e := gui_obj.Add("Edit", "x295 y0 w135 Hidden", "")
            SendMessage(0x1501, 1, StrPtr("直接按键录入"), e.Hwnd)
            btn_add := gui_obj.Add("Button", "x440 y0 w24 h24 Hidden", "+")
            btn_del := gui_obj.Add("Button", "x466 y0 w24 h24 Hidden", "-")
            this.hotkey_pool.Push({ e: e, add: btn_add, del: btn_del })
            this.btn_add_hk.Push(btn_add)
            this.btn_del_hk.Push(btn_del)
        }

        this.btn_revert := gui_obj.Add("Button", "x215 y380 w78 h28 Hidden Disabled", "撤销")
        this.btn_revert.ToolTip := "撤销当前命令修改"
        this.Btn_Revert := this.btn_revert
        this.btn_revert_all := gui_obj.Add("Button", "x299 y380 w82 h28 Hidden Disabled", "撤销全部")
        this.btn_revert_all.ToolTip := "撤销全部未保存的命令修改"
        this.Btn_RevertAll := this.btn_revert_all
        this.btn_save := gui_obj.Add("Button", "x387 y380 w130 h28 Disabled", "保存全部命令修改")
        this.btn_save.ToolTip := "保存全局所有修改"
    }

    Bind(shell) {
        this.shell := shell
        if IsObject(shell) && HasProp(shell, "model")
            this.model := shell.model

        this.ddl_wb.OnEvent("Change", ObjBindMethod(this, "OnWorkbenchFilter"))
        this.edit_search.OnEvent("Change", ObjBindMethod(this, "OnSearchFilter"))
        this.tv_commands.OnEvent("ItemSelect", ObjBindMethod(this, "on_command_tree_select"))
        this.tv_commands.OnEvent("ContextMenu", ObjBindMethod(this, "on_command_tree_context_menu"))

        for idx, p in this.alias_pool {
            p.add.OnEvent("Click", ObjBindMethod(this, "OnAddAlias", idx))
            p.del.OnEvent("Click", ObjBindMethod(this, "OnDelAlias", idx))
            p.e.OnEvent("Change", ObjBindMethod(this, "OnAliasChange", idx))
            p.e.OnEvent("LoseFocus", ObjBindMethod(this, "OnAliasLoseFocus", idx))
        }

        for idx, p in this.hotkey_pool {
            p.add.OnEvent("Click", ObjBindMethod(this, "OnAddHotkey", idx))
            p.del.OnEvent("Click", ObjBindMethod(this, "OnDelHotkey", idx))
            p.e.OnEvent("Change", ObjBindMethod(this, "OnHotkeyChange", idx))
            p.e.OnEvent("Focus", ObjBindMethod(this, "OnHotkeyFocus", idx))
            p.e.OnEvent("LoseFocus", ObjBindMethod(this, "OnHotkeyLoseFocus", idx))
        }

        this.btn_revert.OnEvent("Click", ObjBindMethod(this, "OnRevertChanges"))
        this.btn_revert_all.OnEvent("Click", ObjBindMethod(this, "OnRevertAllChanges"))
        this.btn_save.OnEvent("Click", ObjBindMethod(this, "SaveCurrentItem"))
        this.btn_import_cmd.OnEvent("Click", (*) => CmdImportModal.Show(this.shell, this))

        this.btn_clear_aliases.OnEvent("Click", ObjBindMethod(this, "ClearAllAliases"))
        this.btn_clear_hks.OnEvent("Click", ObjBindMethod(this, "ClearAllHotkeys"))
        this.Txt_Alias.OnEvent("DoubleClick", ObjBindMethod(this, "ClearAllAliases"))
        this.Txt_Hotkey.OnEvent("DoubleClick", ObjBindMethod(this, "ClearAllHotkeys"))
        this.Txt_Search.OnEvent("DoubleClick", (*) => this._OnSearchTitleDoubleClick())
    }

    _RefreshWorkbenchIds() {
        sort_str := ""
        if IsObject(AppSettings.commands_obj) {
            for k, _v in AppSettings.commands_obj {
                if (k != "_comment")
                    sort_str .= AppSettings.GetWbName(k) "|||" k "`n"
            }
        }
        sort_str := Sort(Trim(sort_str, "`n"))

        wb_list := ["全部工作台"]
        this.workbench_ids := [""]
        loop parse sort_str, "`n", "`r" {
            if (A_LoopField == "")
                continue
            parts := StrSplit(A_LoopField, "|||")
            wb_list.Push(parts[1])
            this.workbench_ids.Push(parts[2])
        }

        this.last_ddl_items_str := ""
        if IsObject(this.ddl_wb) {
            this.ddl_wb.Delete()
            this.ddl_wb.Add(wb_list)
            if (wb_list.Length > 0)
                this.ddl_wb.Choose(1)
        }
    }

    Load(shell) {
        if IsObject(shell) {
            this.shell := shell
            if HasProp(shell, "model")
                this.model := shell.model
            if HasProp(shell, "gui") && IsObject(shell.gui)
                this.gui := shell.gui
        }

        this._StopInputHook()
        this._CancelBlurTimer()
        this.current_selected_cmd := ""
        this.current_selected_wb := ""
        this.current_selected_item := 0
        this.active_input_hook := ""
        this.ih := ""
        this.focused_ctrl := ""
        this.is_rendering := false
        this.is_validating := false
        this.item_map := Map()
        this.tv_map := this.item_map
        this.alias_edits := []
        this.hk_edits := []
        this.hotkey_edits := []
        this._pending_move_origins := Map()

        this._loading_settings := true
        try {
            this._RefreshWorkbenchIds()
            this.update_workbench_ddl()
            this.load_command_tree()
            this.ClearRightPane()
            this.CheckGlobalDirty()
        } finally {
            this._loading_settings := false
        }
    }

    ClearRightPane() {
        this.clear_detail_pane()
        this.alias_edits := []
        this.hk_edits := []
        this.hotkey_edits := []
        this.current_selected_cmd := ""
        this.current_selected_wb := ""
        this.current_selected_item := 0
    }

    clear_detail_pane() {
        if IsObject(this.Txt_Cat)
            this.Txt_Cat.Opt("Hidden")
        if IsObject(this.txt_wb_name)
            this.txt_wb_name.Opt("Hidden")
        if IsObject(this.Txt_Desc)
            this.Txt_Desc.Opt("Hidden")
        if IsObject(this.edit_desc)
            this.edit_desc.Opt("Hidden")
        if IsObject(this.Txt_Cmd)
            this.Txt_Cmd.Opt("Hidden")
        if IsObject(this.txt_cmd_id)
            this.txt_cmd_id.Opt("Hidden")
        if IsObject(this.Txt_Alias)
            this.Txt_Alias.Opt("Hidden")

        for p in this.alias_pool {
            p.e.Opt("Hidden")
            p.add.Opt("Hidden")
            p.del.Opt("Hidden")
        }

        if IsObject(this.Txt_Hotkey)
            this.Txt_Hotkey.Opt("Hidden")
        for p in this.hotkey_pool {
            p.e.Opt("Hidden")
            p.add.Opt("Hidden")
            p.del.Opt("Hidden")
        }

        if IsObject(this.btn_revert)
            this.btn_revert.Opt("Hidden")
        if IsObject(this.btn_clear_aliases)
            this.btn_clear_aliases.Opt("+Disabled")
        if IsObject(this.btn_clear_hks)
            this.btn_clear_hks.Opt("+Disabled")
    }

    render_detail_panel(wb_name, cmd) {
        for p in this.alias_pool {
            p.e.Opt("Hidden")
            p.add.Opt("Hidden")
            p.del.Opt("Hidden")
        }
        for p in this.hotkey_pool {
            p.e.Opt("Hidden")
            p.add.Opt("Hidden")
            p.del.Opt("Hidden")
        }

        this.txt_wb_name.Value := wb_name
        this.edit_desc.Value := cmd.Has("desc") ? cmd["desc"] : ""
        this.txt_cmd_id.Value := cmd.Has("command") ? cmd["command"] : ""

        this.Txt_Cat.Opt("-Hidden")
        this.txt_wb_name.Opt("-Hidden")
        this.Txt_Desc.Opt("-Hidden")
        this.edit_desc.Opt("-Hidden")
        this.Txt_Cmd.Opt("-Hidden")
        this.txt_cmd_id.Opt("-Hidden")
        this.Txt_Alias.Opt("-Hidden")

        cur_y := 228
        aliases := (cmd.Has("aliases") && cmd["aliases"].Length > 0) ? cmd["aliases"] : [""]
        alias_edits := []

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

            p.add.Opt((Trim(hk) != "" && hotkeys.Length < 2) ? "-Disabled" : "+Disabled")
            p.del.Opt((hotkeys.Length > 1) ? "-Disabled" : "+Disabled")
            hotkey_edits.Push(p.e)
            cur_y += 26
        }

        this.btn_revert.Move(215, 380)
        this.btn_revert_all.Move(299, 380)
        this.btn_save.Move(387, 380)
        this.btn_revert.Opt("-Hidden")

        if IsObject(this.btn_clear_aliases)
            this.btn_clear_aliases.Opt("-Disabled")
        if IsObject(this.btn_clear_hks)
            this.btn_clear_hks.Opt("-Disabled")

        this.alias_edits := alias_edits
        this.hk_edits := hotkey_edits
        this.hotkey_edits := hotkey_edits
        return { alias_edits: alias_edits, hotkey_edits: hotkey_edits }
    }

    GetTreeViewScrollState() {
        if (!IsObject(this.tv_commands))
            return { top_cmd: "", hpos: 0 }
        tv_hwnd := this.tv_commands.Hwnd
        top_hItem := SendMessage(0x110A, 0x0005, 0, tv_hwnd)
        top_cmd := ""
        if (top_hItem && this.item_map.Has(top_hItem)) {
            info := this.item_map[top_hItem]
            if (info.type == "Item")
                top_cmd := info.cmd
        }
        hpos := DllCall("GetScrollPos", "ptr", tv_hwnd, "int", 0, "int")
        return { top_cmd: top_cmd, hpos: hpos }
    }

    load_command_tree(filter := "", select_cmd := "", top_cmd := "", hpos := 0) {
        this.ClearRightPane()
        if !IsObject(this.tv_commands)
            return
        this.tv_commands.Delete()
        this.item_map.Clear()
        this.tv_map := this.item_map

        wb_filter_id := ""
        if (IsObject(this.ddl_wb) && this.ddl_wb.Value > 1) {
            wb_filter_id := this.workbench_ids[this.ddl_wb.Value]
        }

        if IsObject(AppSettings.commands_obj) {
            for category, cmdArray in AppSettings.commands_obj {
                if (category == "_comment" || !IsObject(cmdArray))
                    continue
                if (wb_filter_id != "" && category != wb_filter_id)
                    continue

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
                        if (!matched)
                            continue
                    }

                    if (catId == 0) {
                        catId := this.tv_commands.Add(AppSettings.GetWbName(category))
                        this.item_map[catId] := { type: "Category", name: category }
                    }

                    itemId := this.tv_commands.Add(display_name, catId)
                    this.item_map[itemId] := { type: "Item", category: category, index: index, cmd: cmd }
                }

                if (catId != 0)
                    this.tv_commands.Modify(catId, "Expand")
            }
        }

        this.CheckGlobalDirty()

        top_item_id := 0
        if (top_cmd != "") {
            for id, info in this.item_map {
                if (info.type == "Item" && info.cmd == top_cmd) {
                    top_item_id := id
                    break
                }
            }
        }

        if (top_item_id != 0) {
            this.tv_commands.Modify(top_item_id, "VisFirst")
        } else {
            first_cat := this.tv_commands.GetNext()
            if (first_cat)
                this.tv_commands.Modify(first_cat, "VisFirst")
        }

        target_item_id := 0
        if (select_cmd != "") {
            for id, info in this.item_map {
                if (info.type == "Item" && info.cmd == select_cmd) {
                    target_item_id := id
                    break
                }
            }
        }

        if (target_item_id != 0) {
            this.tv_commands.Modify(target_item_id, "Select")
            this.on_command_tree_select(this.tv_commands, target_item_id)
        }

        if (hpos > 0) {
            tv_hwnd := this.tv_commands.Hwnd
            DllCall("SetScrollPos", "ptr", tv_hwnd, "int", 0, "int", hpos, "int", 1)
            SendMessage(0x0114, 4 | (hpos << 16), 0, tv_hwnd)
        }
    }

    OnWorkbenchFilter(CtrlObj, *) {
        if (CtrlObj.Text != "")
            CtrlObj.ToolTip := CtrlObj.Text
        this.load_command_tree(this.edit_search.Value)
    }

    OnSearchFilter(CtrlObj, *) {
        this.load_command_tree(CtrlObj.Value)
    }

    _OnSearchTitleDoubleClick() {
        this.edit_search.Value := ""
        this.OnSearchFilter(this.edit_search)
        this.edit_search.Focus()
        if IsObject(this.shell)
            this.shell.SetStatus("已快速清空搜索框")
    }

    on_command_tree_select(GuiCtrlObj, Item) {
        _unused_ctrl := GuiCtrlObj
        this.ClearRightPane()
        if (!this.item_map.Has(Item))
            return
        info := this.item_map[Item]
        if (info.type != "Item")
            return

        this.current_selected_item := Item
        this.current_selected_wb := info.category
        this.current_selected_cmd := info.cmd

        this.is_rendering := true
        res := this.render_detail_panel(AppSettings.GetWbName(info.category), info.cmd)
        this.alias_edits := res.alias_edits
        this.hk_edits := res.hotkey_edits
        this.hotkey_edits := res.hotkey_edits
        this.is_rendering := false

        this.CheckGlobalDirty()
        if IsObject(this.shell)
            this.shell.SetStatus("")
    }

    on_command_tree_context_menu(GuiCtrlObj, Item, IsRightClick, X, Y) {
        if (!Item || !this.item_map.Has(Item))
            return
        info := this.item_map[Item]
        if (info.type != "Item")
            return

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
            for wb_id, _v in AppSettings.commands_obj {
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

        for t_cmd in target_cmds {
            if (cmd_id != "" && t_cmd.Has("command") && Trim(t_cmd["command"]) == cmd_id) {
                t_title := (t_cmd.Has("desc") && t_cmd["desc"] != "") ? t_cmd["desc"] : (t_cmd.Has("command") ? t_cmd["command"] : "未知")
                wb_name := AppSettings.GetWbName(target_wb)

                msg := "目标工作台已存在相同命令，无需重复添加。`n`n"
                    . "• 目标工作台：" . wb_name . "`n"
                    . "• 命令 ID：" . cmd_id . "`n"
                    . "• 现有命令：" . t_title

                this.shell.ShowModalMsgBox(msg, "命令已存在", "Iconi")
                return false
            }
        }

        removed_aliases := []
        removed_hotkeys := []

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
                if (conflict)
                    removed_aliases.Push(al_clean)
                else
                    safe_aliases.Push(al_clean)
            }
            new_cmd["aliases"] := safe_aliases
        }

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
                if (conflict)
                    removed_hotkeys.Push(hk_clean)
                else
                    safe_hotkeys.Push(hk_clean)
            }
            new_cmd["hotkeys"] := safe_hotkeys
        }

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
            this.shell.ShowModalMsgBox(msg, "配置项自动重置提示", "Iconi")
        }

        return true
    }

    copy_command_item(Item, target_wb, _ItemName := "", _ItemPos := 0, _MyMenu := "") {
        if (!Item || !this.item_map.Has(Item))
            return
        info := this.item_map[Item]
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
        this.load_command_tree(this.edit_search.Value, info.cmd, scroll_state.top_cmd, scroll_state.hpos)
        this.CheckGlobalDirty()
        this.shell.SetStatus("已复制命令「" title "」到工作台「" wb_name "」（未保存，点击「保存全部命令修改」生效）")
    }

    move_command_item(Item, target_wb, _ItemName := "", _ItemPos := 0, _MyMenu := "") {
        if (!Item || !this.item_map.Has(Item))
            return
        info := this.item_map[Item]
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
        this.load_command_tree(this.edit_search.Value, new_cmd, scroll_state.top_cmd, scroll_state.hpos)
        this.CheckGlobalDirty()
        this.shell.SetStatus("已移动命令「" title "」到工作台「" wb_name "」（未保存，点击「保存全部命令修改」生效）")
    }

    delete_command_item(Item, *) {
        if (!Item || !this.item_map.Has(Item))
            return
        info := this.item_map[Item]
        if (info.type != "Item")
            return

        cmd := info.cmd
        wb := info.category
        del_idx := info.index
        title := (cmd.Has("desc") && cmd["desc"] != "") ? cmd["desc"] : (cmd.Has("command") ? cmd["command"] : "该命令")

        res := this.shell.ShowModalMsgBox("确定删除命令「" . title . "」？", "确认删除命令", "OKCancel Icon?")
        if (res != "OK")
            return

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

            if (top_cmd == cmd)
                top_cmd := select_cmd
        }

        this.load_command_tree(this.edit_search.Value, select_cmd, top_cmd, hpos)
        this.shell.SetStatus("已删除命令：" . title)
    }

    SaveInputsToCurrentCmd() {
        if (this.HasProp("is_rendering") && this.is_rendering)
            return
        if !IsObject(this.tv_commands)
            return
        itemId := this.tv_commands.GetSelection()
        if (!itemId || !this.item_map.Has(itemId) || this.item_map[itemId].type != "Item")
            return

        cmd := this.item_map[itemId].cmd
        cmd["command"] := Trim(this.txt_cmd_id.Value)

        desc_val := Trim(this.edit_desc.Value)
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
        for e in this.hk_edits {
            v := Trim(e.Value)
            if (v != "")
                new_hotkeys.Push(parse_hotkey_from_display(v))
        }
        if (new_hotkeys.Length > 0)
            cmd["hotkeys"] := new_hotkeys
        else if (cmd.Has("hotkeys"))
            cmd.Delete("hotkeys")
    }

    _GetSelectedItemId() {
        if !IsObject(this.tv_commands)
            return 0
        itemId := this.tv_commands.GetSelection()
        if (!itemId || !this.item_map.Has(itemId) || this.item_map[itemId].type != "Item")
            return 0
        return itemId
    }

    OnAddAlias(idx, *) {
        this.SaveInputsToCurrentCmd()
        itemId := this._GetSelectedItemId()
        if (!itemId)
            return
        cmd := this.item_map[itemId].cmd
        if (!cmd.Has("aliases"))
            cmd["aliases"] := []
        if (cmd["aliases"].Length >= 3)
            return
        cmd["aliases"].InsertAt(idx + 1, "")
        this.on_command_tree_select(this.tv_commands, itemId)
    }

    OnDelAlias(idx, *) {
        this.SaveInputsToCurrentCmd()
        itemId := this._GetSelectedItemId()
        if (!itemId)
            return
        cmd := this.item_map[itemId].cmd
        if (cmd.Has("aliases") && cmd["aliases"].Length >= idx)
            cmd["aliases"].RemoveAt(idx)
        this.on_command_tree_select(this.tv_commands, itemId)
    }

    OnAddHotkey(idx, *) {
        this.SaveInputsToCurrentCmd()
        itemId := this._GetSelectedItemId()
        if (!itemId)
            return
        cmd := this.item_map[itemId].cmd
        if (!cmd.Has("hotkeys"))
            cmd["hotkeys"] := []
        if (cmd["hotkeys"].Length >= 2)
            return
        cmd["hotkeys"].InsertAt(idx + 1, "")
        this.on_command_tree_select(this.tv_commands, itemId)
    }

    OnDelHotkey(idx, *) {
        this.SaveInputsToCurrentCmd()
        itemId := this._GetSelectedItemId()
        if (!itemId)
            return
        cmd := this.item_map[itemId].cmd
        if (cmd.Has("hotkeys") && cmd["hotkeys"].Length >= idx)
            cmd["hotkeys"].RemoveAt(idx)
        this.on_command_tree_select(this.tv_commands, itemId)
    }

    update_right_pane_styles(info, orig_cmd) {
        if (orig_cmd == "") {
            desc_bold := "bold"
            cmd_bold := "bold"
            alias_bold := "bold"
            hk_bold := "bold"
        } else {
            desc_bold := ((info.cmd.Has("desc") ? info.cmd["desc"] : "") != (orig_cmd.Has("desc") ? orig_cmd["desc"] : "")) ? "bold" : "norm"
            cmd_bold := (info.cmd["command"] != orig_cmd["command"]) ? "bold" : "norm"
            alias_bold := !is_array_equal(info.cmd.Has("aliases") ? info.cmd["aliases"] : [], orig_cmd.Has("aliases") ? orig_cmd["aliases"] : []) ? "bold" : "norm"
            hk_bold := !is_array_equal(info.cmd.Has("hotkeys") ? info.cmd["hotkeys"] : [], orig_cmd.Has("hotkeys") ? orig_cmd["hotkeys"] : []) ? "bold" : "norm"
        }
        try {
            UIFont.Apply(this.Txt_Desc, "s9 " . desc_bold)
            UIFont.Apply(this.edit_desc, "s9 " . desc_bold)
            UIFont.Apply(this.Txt_Cmd, "s9 " . cmd_bold)
            UIFont.Apply(this.txt_cmd_id, "s9 " . cmd_bold)
            UIFont.Apply(this.Txt_Alias, "s9 " . alias_bold)
            for e in this.alias_edits
                UIFont.Apply(e, "s9 " . alias_bold)
            UIFont.Apply(this.Txt_Hotkey, "s9 " . hk_bold)
            for e in this.hk_edits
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

        if (index >= 1 && index <= orig_list.Length) {
            cand := orig_list[index]
            cand_name := cand.Has("command") ? cand["command"] : ""
            cand_desc := cand.Has("desc") ? cand["desc"] : ""
            if (cand_name == cmd_name && cand_desc == cmd_desc)
                return cand
        }

        for cand in orig_list {
            cand_name := cand.Has("command") ? cand["command"] : ""
            cand_desc := cand.Has("desc") ? cand["desc"] : ""
            if (cand_name == cmd_name && cand_desc == cmd_desc)
                return cand
        }

        if (index >= 1 && index <= orig_list.Length) {
            cand := orig_list[index]
            cand_name := cand.Has("command") ? cand["command"] : ""
            if (cand_name == cmd_name)
                return cand
        }

        for cand in orig_list {
            cand_name := cand.Has("command") ? cand["command"] : ""
            if (cand_name == cmd_name)
                return cand
        }

        return ""
    }

    CheckGlobalDirty() {
        if (!IsObject(this.model))
            return
        is_dirty := this.model.check_dirty(AppSettings.commands_obj)
        if IsObject(this.btn_save)
            this.btn_save.Opt(is_dirty ? "-Disabled" : "+Disabled")
        if IsObject(this.btn_revert_all) {
            this.btn_revert_all.Enabled := is_dirty
            this.btn_revert_all.Visible := is_dirty
        }

        if IsObject(this.tv_commands) {
            for id, info in this.item_map {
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
                        this.tv_commands.Modify(id, "Bold")
                        if (id == this.tv_commands.GetSelection()) {
                            if IsObject(this.btn_revert)
                                this.btn_revert.Opt("-Disabled")
                            this.update_right_pane_styles(info, orig_cmd)
                        }
                    } else {
                        this.tv_commands.Modify(id, "-Bold")
                        if (id == this.tv_commands.GetSelection()) {
                            if IsObject(this.btn_revert)
                                this.btn_revert.Opt("+Disabled")
                            this.update_right_pane_styles(info, orig_cmd)
                        }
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
                    if (JSON.stringify(cmd) != JSON.stringify(orig_cmd))
                        modified++
                }
            }

            for i, orig in orig_cmds {
                if (!matched_orig.Has(i))
                    deleted++
            }

            if (added > 0 || modified > 0 || deleted > 0)
                stats_map[wb] := { added: added, modified: modified, deleted: deleted }
        }

        for wb, orig_cmds in orig_obj {
            if (!curr_obj.Has(wb) && orig_cmds.Length > 0)
                stats_map[wb] := { added: 0, modified: 0, deleted: orig_cmds.Length }
        }

        return stats_map
    }

    update_workbench_ddl() {
        if (!this.HasProp("workbench_ids") || !this.workbench_ids || !IsObject(this.ddl_wb))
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

        curr_choice := this.ddl_wb.Value
        curr_items_str := ""
        max_len := 0
        for item in wb_list {
            curr_items_str .= item . "`n"
            if (StrLen(item) > max_len)
                max_len := StrLen(item)
        }

        if (!this.HasProp("last_ddl_items_str") || this.last_ddl_items_str !== curr_items_str) {
            this.last_ddl_items_str := curr_items_str
            this.ddl_wb.Delete()
            this.ddl_wb.Add(wb_list)
            if (curr_choice > 0 && curr_choice <= wb_list.Length)
                this.ddl_wb.Choose(curr_choice)
            else
                this.ddl_wb.Choose(1)
        }

        dropped_width := Max(195, Integer(max_len * 7.2 + 30))
        SendMessage(0x0160, dropped_width, 0, this.ddl_wb.Hwnd)

        if (this.ddl_wb.Text != "")
            this.ddl_wb.ToolTip := this.ddl_wb.Text
    }

    RefreshAliasHotkeyBtnStates() {
        alias_cnt := this.alias_edits ? this.alias_edits.Length : 0
        for i, edit_ctrl in (this.alias_edits ? this.alias_edits : []) {
            p := this.alias_pool[i]
            val := Trim(edit_ctrl.Value)
            p.add.Opt((val != "" && alias_cnt < 3) ? "-Disabled" : "+Disabled")
            p.del.Opt((alias_cnt > 1) ? "-Disabled" : "+Disabled")
        }

        hk_cnt := this.hk_edits ? this.hk_edits.Length : 0
        for i, edit_ctrl in (this.hk_edits ? this.hk_edits : []) {
            p := this.hotkey_pool[i]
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
            if IsObject(this.shell)
                this.shell.SetStatus("已清空当前命令的别名")
        }
    }

    ClearAllHotkeys(*) {
        if (!this.hk_edits || this.hk_edits.Length == 0)
            return
        cleared := false
        for edit_ctrl in this.hk_edits {
            if (edit_ctrl.Value != "") {
                edit_ctrl.Value := ""
                cleared := true
            }
        }
        if (cleared) {
            this.OnDetailChange()
            if (this.hk_edits.Length > 0)
                this.hk_edits[1].Focus()
            if IsObject(this.shell)
                this.shell.SetStatus("已清空当前命令的热键")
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
        _unused_idx := idx
        _unused_ctrl := GuiCtrlObj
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
        _unused_idx := idx
        _unused_ctrl := GuiCtrlObj
        if (this.HasProp("is_rendering") && this.is_rendering)
            return
        this.SaveInputsToCurrentCmd()
        this.CheckGlobalDirty()
        this.RefreshAliasHotkeyBtnStates()
    }

    OnActivate(shell) {
        if IsObject(shell) {
            this.shell := shell
            if HasProp(shell, "model")
                this.model := shell.model
        }
        this._is_active := true
    }

    OnDeactivate(shell) {
        if IsObject(shell) {
            this.shell := shell
            if HasProp(shell, "model")
                this.model := shell.model
        }
        this._is_active := false
        this._StopInputHook()
        this._CancelBlurTimer()
        this.focused_ctrl := ""
        try this.SaveInputsToCurrentCmd()
    }

    _CancelBlurTimer() {
        if (this.HasProp("_blur_timer_fn") && this._blur_timer_fn)
            try SetTimer(this._blur_timer_fn, 0)
    }

    SyncDraft() {
        this._StopInputHook()
        this._CancelBlurTimer()
        if (this.HasProp("is_rendering") && this.is_rendering)
            return
        if (this._GetSelectedItemId())
            try this.SaveInputsToCurrentCmd()
    }

    _StopInputHook() {
        hook := ""
        if (this.HasProp("active_input_hook") && this.active_input_hook)
            hook := this.active_input_hook
        else if (this.HasProp("ih") && this.ih)
            hook := this.ih
        this.active_input_hook := ""
        this.ih := ""
        this.focused_ctrl := ""
        if IsObject(hook)
            try hook.Stop()
    }

    OnHotkeyFocus(idx, GuiCtrlObj, *) {
        this.focused_ctrl := ""
        this._StopInputHook()
        this.focused_ctrl := GuiCtrlObj
        ih := InputHook("L1 M")
        ih.KeyOpt("{All}", "E")
        ih.KeyOpt("{LCtrl}{RCtrl}{LAlt}{RAlt}{LShift}{RShift}{LWin}{RWin}", "-E")
        ih.OnEnd := ObjBindMethod(this, "OnInputHookEnd", idx, GuiCtrlObj)
        this.active_input_hook := ih
        this.ih := ih
        ih.Start()
    }

    OnHotkeyLoseFocus(idx, GuiCtrlObj, *) {
        if (this.focused_ctrl == GuiCtrlObj)
            this.focused_ctrl := ""
        this._StopInputHook()
        this.ValidateFieldLoseFocus("hotkey", idx, GuiCtrlObj)
    }

    OnInputHookEnd(idx, GuiCtrlObj, ih) {
        try {
            _ := GuiCtrlObj.Hwnd
        } catch {
            return
        }
        if (this.active_input_hook == ih) {
            this.active_input_hook := ""
            this.ih := ""
        }
        restart := (this._is_active && this.focused_ctrl == GuiCtrlObj)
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
            this.OnHotkeyChange(idx, GuiCtrlObj)
        }
        if (restart)
            this.OnHotkeyFocus(idx, GuiCtrlObj)
    }

    ValidateFieldLoseFocus(type, idx, GuiCtrlObj) {
        if (this.HasProp("is_rendering") && this.is_rendering)
            return
        if (this.HasProp("is_validating") && this.is_validating)
            return
        val := Trim(GuiCtrlObj.Value)
        if (val == "")
            return

        itemId := this._GetSelectedItemId()
        if (!itemId)
            return
        info := this.item_map[itemId]
        wb := info.category
        wb_name := AppSettings.GetWbName(wb)
        curr_title := (info.cmd.Has("desc") && info.cmd["desc"] != "") ? info.cmd["desc"] : (info.cmd.Has("command") ? info.cmd["command"] : "当前命令")

        is_alias := (type == "alias")
        typeName := is_alias ? "别名" : "快捷键"
        dlgTitle := is_alias ? "用户别名已存在" : "快捷键已存在"
        edits := is_alias ? this.alias_edits : this.hk_edits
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
        msg := "在工作台「" . wb_name . "」内发现重复" . typeName . "！`n`n" . typeName . "：「" . val . "」`n冲突命令 1：「" . t1 . "」`n冲突命令 2：「" . t2 . "」`n`n同一个工作台内的" . typeName . "不允许重复，" . tail_tip
        owner_hwnd := IsObject(this.gui) ? this.gui.Hwnd : 0
        this.shell.ShowModalMsgBox(msg, dlgTitle, "Icon! 16", owner_hwnd)
    }

    OnKeyDown(wParam, lParam, msg, hwnd) {
        _unused_lparam := lParam
        _unused_msg := msg
        if (wParam == 0x2E && IsObject(this.tv_commands) && hwnd == this.tv_commands.Hwnd) {
            selected_item := this.tv_commands.GetSelection()
            if (selected_item && this.item_map.Has(selected_item) && this.item_map[selected_item].type == "Item") {
                this.delete_command_item(selected_item)
                return 0
            }
        }
        return ""
    }

    OnLButtonDown(wParam, lParam, msg, hwnd) {
        _unused_wparam := wParam
        _unused_lparam := lParam
        _unused_msg := msg
        if IsObject(this.gui) {
            try {
                ctrl := this.focused_ctrl
                if (!ctrl || Type(ctrl) != "Gui.Edit")
                    return ""
                win_class := WinGetClass(hwnd)
                if (win_class == "Edit" || win_class == "SysTreeView32" || win_class == "ComboBox")
                    return ""
                if (win_class == "Button") {
                    style := WinGetStyle(hwnd)
                    if ((style & 0xF) != 0x7)
                        return ""
                }
                if (!this.HasProp("_blur_timer_fn") || !this._blur_timer_fn)
                    this._blur_timer_fn := ObjBindMethod(this, "do_blur")
                SetTimer(this._blur_timer_fn, -10)
            }
        }
        return ""
    }

    do_blur() {
        if IsObject(this.gui) && HasProp(this.gui, "tabs")
            try this.gui.tabs.Focus()
    }

    OnRevertChanges(*) {
        if !IsObject(this.tv_commands)
            return
        itemId := this.tv_commands.GetSelection()
        if (!itemId || !this.item_map.Has(itemId) || this.item_map[itemId].type != "Item")
            return
        wb := this.item_map[itemId].category
        info := this.item_map[itemId]

        orig_cmd := this.GetOriginalCmd(wb, info.cmd, info.index)
        if (orig_cmd != "") {
            restored_cmd := JSON.parse(JSON.stringify(orig_cmd))
            this.item_map[itemId].cmd := restored_cmd
            if (AppSettings.commands_obj.Has(wb) && info.index <= AppSettings.commands_obj[wb].Length)
                AppSettings.commands_obj[wb][info.index] := restored_cmd
            this.on_command_tree_select(this.tv_commands, itemId)
            this.CheckGlobalDirty()
            this.shell.SetStatus("已撤销对当前选中命令的修改。")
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
            this.load_command_tree(this.edit_search.Value, restored_sel, scroll_state.top_cmd, scroll_state.hpos)
            if (!this.tv_commands.GetSelection())
                this.ClearRightPane()
            this.CheckGlobalDirty()
            this.shell.SetStatus(msg)
        }
    }

    OnRevertAllChanges(*) {
        if (!this.model.check_dirty(AppSettings.commands_obj))
            return
        res := this.shell.ShowModalMsgBox("确认放弃全部未保存的命令修改并恢复到上次保存状态？", "撤销全部修改", "YesNo Icon?")
        if (res != "Yes")
            return
        if (this.HasProp("_pending_move_origins") && IsObject(this._pending_move_origins))
            this._pending_move_origins.Clear()
        this.model.rollback_commands()
        this.load_command_tree(this.edit_search.Value)
        if IsObject(this.tv_commands) && !this.tv_commands.GetSelection()
            this.ClearRightPane()
        this.CheckGlobalDirty()
        this.shell.SetStatus("已撤销全部未保存的命令修改。")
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
            } catch Error {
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
        itemId := IsObject(this.tv_commands) ? this.tv_commands.GetSelection() : 0
        saved_key := ""
        if (itemId && this.item_map.Has(itemId) && this.item_map[itemId].type == "Item") {
            saved_info := this.item_map[itemId]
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

        if (!this.model.flush_commands_json(AppSettings.commands_obj))
            return false
        if (this.HasProp("_pending_move_origins") && IsObject(this._pending_move_origins))
            this._pending_move_origins.Clear()
        this.model.reset_commands_baseline()
        this.load_command_tree(this.edit_search.Value)

        if (saved_key != "" && IsObject(this.tv_commands)) {
            for id, info in this.item_map {
                if (info.type == "Item" && this._BuildCmdCompositeKey(info.category, info.cmd) == saved_key) {
                    this.tv_commands.Modify(id, "Select Vis")
                    this.on_command_tree_select(this.tv_commands, id)
                    break
                }
            }
        }
        this.CheckGlobalDirty()
        if IsObject(this.shell)
            this.shell.SetStatus(hotkey_changed ? "已保存全部命令修改！请重新载入 UCLC 以应用最新热键配置。" : "已保存全部命令修改。")
        return true
    }

    OnImportApplied(target_wb := "") {
        if IsObject(this.tv_commands) {
            this.load_command_tree(this.edit_search.Value)
            this.ClearRightPane()
            this.CheckGlobalDirty()
        }
        if IsObject(this.shell) {
            if (target_wb != "")
                this.shell.SetStatus("已应用导入修改到工作台「" AppSettings.GetWbName(target_wb) "」（未保存）")
            else
                this.shell.SetStatus("已应用导入修改（未保存）")
        }
    }

    _FlushInputsSafely() {
        try {
            if (this.HasProp("is_rendering") && this.is_rendering)
                return
            if IsObject(this.tv_commands)
                this.SaveInputsToCurrentCmd()
        } catch {
        }
    }

    HasUnsavedChanges() {
        this._FlushInputsSafely()
        if (!IsSet(AppSettings) || !HasProp(AppSettings, "commands_obj"))
            return false
        if (!IsObject(this.model) || !HasMethod(this.model, "check_dirty"))
            return false
        has_baseline := !HasProp(this.model, "original_json_str") || this.model.original_json_str != ""
        if (!has_baseline)
            return false
        return this.model.check_dirty(AppSettings.commands_obj) ? true : false
    }

    FlushPending() {
        this._StopInputHook()
        try {
            if (this.current_selected_item && IsObject(this.item_map) && this.item_map.Has(this.current_selected_item) && this.item_map[this.current_selected_item].type == "Item")
                this.SaveInputsToCurrentCmd()
        } catch {
        }
        return true
    }

    Save() {
        this._StopInputHook()
        try {
            this.SaveInputsToCurrentCmd()
        } catch {
            return false
        }
        if (!IsSet(AppSettings) || !HasProp(AppSettings, "commands_obj"))
            return true
        if (!IsObject(this.model) || !HasMethod(this.model, "check_dirty"))
            return true
        has_baseline := !HasProp(this.model, "original_json_str") || this.model.original_json_str != ""
        if (!has_baseline)
            return true
        if (!this.model.check_dirty(AppSettings.commands_obj))
            return true
        return this.SaveCurrentItem() ? true : false
    }

    Rollback() {
        this.Load(this.shell)
    }

    Dispose() {
        this._is_active := false
        this._StopInputHook()
        this._CancelBlurTimer()
        if (HasProp(this, "_pending_move_origins") && IsObject(this._pending_move_origins))
            this._pending_move_origins := Map()
        this.focused_ctrl := ""
    }
}
