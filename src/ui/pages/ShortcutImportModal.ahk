#Requires AutoHotkey v2.0
#Include "..\UiCommon.ahk"
#Include "..\SettingsModel.ahk"
#Include "..\SettingsShell.ahk"

; ShortcutImportModal: 从本机 CATIA 快捷键配置（CATSettings 用户自定义 /
; .CATRsc 默认配置）读取快捷键并批量导入到 AppSettings.commands_obj。
; 不直接写盘；导入后由用户在命令页面点击「保存全部命令修改」落盘。
class ShortcutImportModal {
    static _ActiveInstance := ""

    static Show(shell := "", commands_page := "") {
        if IsObject(ShortcutImportModal._ActiveInstance) {
            inst := ShortcutImportModal._ActiveInstance
            try {
                if (IsObject(inst.dlg) && inst.dlg_hwnd && WinExist("ahk_id " . inst.dlg_hwnd)) {
                    WinActivate("ahk_id " . inst.dlg_hwnd)
                    return inst
                }
            }
            ShortcutImportModal._ActiveInstance := ""
        }
        modal := ShortcutImportModal(shell, commands_page)
        ShortcutImportModal._ActiveInstance := modal
        return modal.ShowModal()
    }

    ; -------------------------------------------------------------------------
    ; Pure converter: CATIA accelerator -> AHK v2 hotkey syntax
    ; -------------------------------------------------------------------------

    static CatiaAcceleratorToAhk(raw_accel) {
        raw := Trim(String(raw_accel))
        if (raw == "")
            return ""

        literal_plus := false
        token_src := raw
        if (SubStr(raw, -2) == "++") {
            literal_plus := true
            token_src := SubStr(raw, 1, StrLen(raw) - 2)
        }

        parts := StrSplit(token_src, "+")
        has_ctrl := false
        has_alt := false
        has_shift := false
        has_win := false
        key_tokens := []
        for part in parts {
            tok := Trim(part)
            if (tok == "")
                continue
            low := StrLower(tok)
            if (low == "ctrl" || low == "control")
                has_ctrl := true
            else if (low == "alt")
                has_alt := true
            else if (low == "shift")
                has_shift := true
            else if (low == "win" || low == "super" || low == "meta")
                has_win := true
            else
                key_tokens.Push(tok)
        }

        if (literal_plus) {
            if (key_tokens.Length > 0)
                return ""
            ; Literal '+' key (OEM_PLUS) mapped to virtual key to avoid clashing with Shift modifier.
            key_norm := "vkBB"
        } else {
            if (key_tokens.Length != 1)
                return ""
            key_norm := ShortcutImportModal._NormalizeKeyToken(key_tokens[1])
            if (key_norm == "")
                return ""
        }

        mods := ""
        if has_ctrl
            mods .= "^"
        if has_alt
            mods .= "!"
        if has_shift
            mods .= "+"
        if has_win
            mods .= "#"
        ; Never hijack bare single-character keys (plain typing keys).
        if (mods == "" && StrLen(key_norm) == 1)
            return ""
        return mods . key_norm
    }

    static _NormalizeKeyToken(tok) {
        low := StrLower(Trim(tok))
        if (low == "")
            return ""
        if (low == "del" || low == "delete")
            return "Delete"
        if (low == "ins" || low == "insert")
            return "Insert"
        if (low == "ret" || low == "return" || low == "enter")
            return "Enter"
        if (low == "esc" || low == "escape")
            return "Escape"
        if (low == "spc" || low == "space")
            return "Space"
        if (low == "back" || low == "backspace")
            return "Backspace"
        if (low == "pgup" || low == "pageup" || low == "prior")
            return "PgUp"
        if (low == "pgdn" || low == "pagedown" || low == "next")
            return "PgDn"
        if (low == "tab")
            return "Tab"
        if (low == "home")
            return "Home"
        if (low == "end")
            return "End"
        if (low == "left")
            return "Left"
        if (low == "right")
            return "Right"
        if (low == "up")
            return "Up"
        if (low == "down")
            return "Down"
        if RegExMatch(low, "^f([1-9]|1[0-2])$")
            return StrUpper(low)
        if (StrLen(tok) == 1) {
            if RegExMatch(tok, "^[A-Za-z0-9]$")
                return StrLower(tok)
            if InStr("-=[]\;',./", tok) > 0
                return tok
            return ""
        }
        return ""
    }

    ; -------------------------------------------------------------------------
    ; Alias / source / fallback helpers
    ; -------------------------------------------------------------------------

    static NormalizeAliases(list, max_count := 3) {
        out := []
        seen := Map()
        if !(list is Array)
            return out
        try max_count := Integer(max_count)
        catch
            max_count := 3
        for item in list {
            if (out.Length >= max_count)
                break
            al := StrUpper(Trim(String(item)))
            if (al == "")
                continue
            low := StrLower(al)
            if seen.Has(low)
                continue
            seen[low] := true
            out.Push(al)
        }
        return out
    }

    static ParseAliasesInput(raw_text) {
        s := StrReplace(String(raw_text), "，", ",")
        tokens := StrSplit(s, [",", "`t", "`r", "`n", " ", Chr(0x3000)])
        return ShortcutImportModal.NormalizeAliases(tokens, 3)
    }

    static JoinAliasesDisplay(aliases) {
        if !(aliases is Array)
            return ""
        out := ""
        for item in aliases {
            al := Trim(String(item))
            if (al == "")
                continue
            out .= (out == "" ? "" : ", ") . al
        }
        return out
    }

    static SourceDisplayLabel(source) {
        s := StrLower(Trim(String(source)))
        if (s == "user")
            return "自定义"
        if (s == "default")
            return "默认"
        return Trim(String(source))
    }

    static IsFallbackStatus(status) {
        s := Trim(String(status))
        if (s == "")
            return false
        if (s == "已满(2个)" || s == "无法转换")
            return true
        if (InStr(s, "热键冲突") == 1)
            return true
        return false
    }

    static _ReadRowField(row, key, default_val := "") {
        if !IsObject(row)
            return default_val
        if (row is Map)
            return row.Has(key) ? row[key] : default_val
        if HasProp(row, key)
            return row.%key%
        if ObjHasOwnProp(row, key)
            return row.%key%
        return default_val
    }

    static AddFallbackCommandsTo(commands_obj, fallback_rows) {
        if !IsObject(commands_obj) || !(commands_obj is Map)
            return 0
        if !(fallback_rows is Array)
            return 0
        added := 0
        for row in fallback_rows {
            header_id := Trim(String(ShortcutImportModal._ReadRowField(row, "header_id", "")))
            if (header_id == "")
                continue
            low_id := StrLower(header_id)
            already := false
            for wb_id, cmds in commands_obj {
                if (wb_id == "_comment" || !IsObject(cmds))
                    continue
                for cmd in cmds {
                    if !IsObject(cmd) || !(cmd is Map)
                        continue
                    cmd_id := cmd.Has("command") ? Trim(String(cmd["command"])) : ""
                    if (StrLower(cmd_id) == low_id) {
                        already := true
                        break
                    }
                }
                if already
                    break
            }
            if already
                continue
            wb := Trim(String(ShortcutImportModal._ReadRowField(row, "workbench_id", "")))
            if (wb == "")
                wb := "CATAfrGeneralWks"
            title := Trim(String(ShortcutImportModal._ReadRowField(row, "title", "")))
            if (title == "")
                title := header_id
            if !commands_obj.Has(wb)
                commands_obj[wb] := []
            commands_obj[wb].Push(Map(
                "desc", title,
                "command", header_id,
                "aliases", [],
                "hotkeys", []
            ))
            added += 1
        }
        return added
    }

    ; -------------------------------------------------------------------------
    ; Instance lifecycle
    ; -------------------------------------------------------------------------

    __New(shell := "", commands_page := "") {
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
        this.ddl_source := ""
        this.edit_search := ""
        this.btn_refresh := ""
        this.txt_summary := ""
        this.txt_note := ""
        this.lv_list := ""
        this.edit_row_alias := ""
        this.lbl_row_alias := ""
        this.txt_row_alias_hint := ""
        this.btn_select_importable := ""
        this.btn_clear_selection := ""
        this.btn_import_selected := ""
        this.btn_close := ""
        this._icon_handles := ""

        this._catalog_items := []
        this._rows := []
        this._visible_rows := []
        this._summary_total := 0
        this._summary_user := 0
        this._summary_default := 0
        this._selected_row_index := 0
        this._syncing_alias := false
        this._empty_catalog_prompted := false
    }

    ShowModal() {
        owner_hwnd := this.owner_hwnd
        dlg := Gui("+Owner" owner_hwnd " -MinimizeBox -MaximizeBox", "导入 CATIA 快捷键")
        UIFont.Apply(dlg)
        this.dlg := dlg
        this.dlg_hwnd := dlg.Hwnd
        this._icon_handles := UiWindowIcon.Apply(dlg)
        if IsObject(this.owner_gui)
            try this.owner_gui.Opt("+Disabled")
        if (IsObject(this.shell) && HasMethod(this.shell, "RegisterActiveModal"))
            try this.shell.RegisterActiveModal(dlg.Hwnd)

        try dlg.Opt("+OwnDialogs")

        this.ddl_source := dlg.Add("DropDownList", "x20 y16 w180 Choose1", ["全部来源", "用户自定义", "CATIA 默认"])
        this.ddl_source.ToolTip := "按快捷键来源筛选"
        this.edit_search := dlg.Add("Edit", "x210 y16 w430 h24", "")
        this.edit_search.ToolTip := "搜索命令名 / 命令ID / 工作台 / 快捷键"
        this.btn_refresh := dlg.Add("Button", "x650 y16 w90 h26", "刷新")
        this.btn_refresh.ToolTip := "重新读取本机 CATIA 快捷键配置"

        this.txt_summary := dlg.Add("Text", "x20 y48 w720 h18", "共 0 条 · 用户自定义 0 条 · 默认 0 条")
        this.txt_note := dlg.Add("Text", "x20 y68 w720 h18 c808080", "注：部分自定义快捷键可能无法自动读取，未识别的请手动添加。")

        this.lv_list := dlg.Add("ListView", "x20 y92 w720 h324 Checked Grid", ["命令名", "命令ID", "工作台", "快捷键", "用户别名", "来源", "状态"])
        this.lv_list.ModifyCol(1, 135)
        this.lv_list.ModifyCol(2, 130)
        this.lv_list.ModifyCol(3, 90)
        this.lv_list.ModifyCol(4, 90)
        this.lv_list.ModifyCol(5, 90)
        this.lv_list.ModifyCol(6, 55)
        this.lv_list.ModifyCol(7, 120)

        this.lbl_row_alias := dlg.Add("Text", "x20 y430 w116 h20", "选中行用户别名:")
        this.edit_row_alias := dlg.Add("Edit", "x138 y427 w250 h24 Uppercase", "")
        this.edit_row_alias.ToolTip := "最多 3 个，逗号分隔"
        this.txt_row_alias_hint := dlg.Add("Text", "x396 y430 w180 h20 c808080", "最多 3 个，逗号分隔")

        this.btn_select_importable := dlg.Add("Button", "x20 y468 w110 h28", "全选可导入")
        this.btn_select_importable.ToolTip := "勾选所有状态为可导入或待新增命令的行"
        this.btn_clear_selection := dlg.Add("Button", "x140 y468 w100 h28", "取消全选")
        this.btn_import_selected := dlg.Add("Button", "x490 y468 w120 h28 Default", "导入选中")
        this.btn_close := dlg.Add("Button", "x620 y468 w120 h28", "关闭")

        this.ddl_source.OnEvent("Change", ObjBindMethod(this, "OnFilterChanged"))
        this.edit_search.OnEvent("Change", ObjBindMethod(this, "OnFilterChanged"))
        this.btn_refresh.OnEvent("Click", ObjBindMethod(this, "OnRefreshClick"))
        this.btn_select_importable.OnEvent("Click", ObjBindMethod(this, "OnSelectImportable"))
        this.btn_clear_selection.OnEvent("Click", ObjBindMethod(this, "OnClearSelection"))
        this.btn_import_selected.OnEvent("Click", ObjBindMethod(this, "OnImportSelected"))
        this.btn_close.OnEvent("Click", ObjBindMethod(this, "OnCloseClick"))
        this.lv_list.OnEvent("ItemSelect", ObjBindMethod(this, "OnRowSelected"))
        this.edit_row_alias.OnEvent("Change", ObjBindMethod(this, "OnRowAliasChanged"))

        close_dlg(*) {
            if IsObject(this.owner_gui)
                try this.owner_gui.Opt("-Disabled")
            this.CloseModal()
        }
        dlg.OnEvent("Close", close_dlg)
        dlg.OnEvent("Escape", close_dlg)

        dlg.Show("w760 h520")
        this.ReloadCatalog()
    }

    CloseModal() {
        hwnd := this.dlg_hwnd
        if IsObject(this.owner_gui)
            try this.owner_gui.Opt("-Disabled")
        if (IsObject(this.shell) && HasMethod(this.shell, "ClearActiveModal"))
            try this.shell.ClearActiveModal(hwnd)
        handles := this._icon_handles
        this._icon_handles := ""
        UiWindowIcon.Release(handles)
        if IsObject(this.dlg) && this.dlg_hwnd {
            try this.dlg.Destroy()
        }
        this.dlg := ""
        this.dlg_hwnd := 0
        if (ShortcutImportModal._ActiveInstance == this)
            ShortcutImportModal._ActiveInstance := ""
    }

    OnCloseClick(*) {
        this.CloseModal()
    }

    ShowModalMsgBox(text, title, options := "", owner_hwnd := 0) {
        target_owner := owner_hwnd ? owner_hwnd : (this.dlg_hwnd ? this.dlg_hwnd : this.owner_hwnd)
        if (IsObject(this.shell) && HasMethod(this.shell, "ShowModalMsgBox")) {
            try return this.shell.ShowModalMsgBox(text, title, options, target_owner)
        }
        return UiModalHelper.ShowModalMsgBox(text, title, options, target_owner)
    }

    ; -------------------------------------------------------------------------
    ; Data loading
    ; -------------------------------------------------------------------------

    _ResolveIntelClient() {
        intel := ""
        if (IsObject(this.shell) && HasMethod(this.shell, "GetIntelClient"))
            try intel := this.shell.GetIntelClient()
        return intel
    }

    _GetSelectedSource() {
        if !IsObject(this.ddl_source)
            return "all"
        v := 1
        try v := this.ddl_source.Value
        if (v == 2)
            return "user"
        if (v == 3)
            return "default"
        return "all"
    }

    OnRefreshClick(*) {
        this.ReloadCatalog()
    }

    ReloadCatalog() {
        intel := this._ResolveIntelClient()
        if (!IsObject(intel) || !HasMethod(intel, "CatalogShortcuts")) {
            this._SetFailedState("读取快捷键失败：原生 uclc-core.exe 未启动或离线。")
            this.ShowModalMsgBox("读取快捷键失败：原生 uclc-core.exe 未启动或离线（catalog.shortcuts 不可用）。`n`n请确认 CATIA 通信接口已启用后重试。", "快捷键导入", "Iconi")
            return
        }
        res := ""
        try res := intel.CatalogShortcuts(this._GetSelectedSource(), 500, 0)
        catch Error as e {
            this._SetFailedState("读取快捷键失败：" . e.Message)
            this.ShowModalMsgBox("读取快捷键失败：" . e.Message, "快捷键导入", "Iconx")
            return
        }
        if (!IsObject(res) || !(this._GetField(res, "ok", false))) {
            err_msg := IsObject(res) ? Trim(String(this._GetField(res, "error", ""))) : ""
            if (err_msg == "")
                err_msg := "未知错误"
            msg := "读取快捷键失败：" . err_msg
            if InStr(err_msg, "-32601")
                msg := "读取快捷键失败：原生内核版本过旧（不支持 catalog.shortcuts 接口），请更新或重启 uclc-core.exe 后重试。`n`n" . err_msg
            this._SetFailedState(msg)
            this.ShowModalMsgBox(msg, "快捷键导入", "Iconx")
            return
        }

        data := this._GetField(res, "data", "")
        if !(data is Map)
            data := Map()
        items := this._GetField(data, "items", [])
        if !(items is Array)
            items := []
        this._catalog_items := items

        user_cnt := 0
        default_cnt := 0
        for it in items {
            if !IsObject(it)
                continue
            src := StrLower(Trim(String(this._GetField(it, "source", ""))))
            if (src == "user")
                user_cnt += 1
            else if (src == "default")
                default_cnt += 1
        }
        this._summary_total := this._ToInt(this._GetField(data, "total", items.Length), items.Length)
        this._summary_user := this._ToInt(this._GetField(data, "user_count", user_cnt), user_cnt)
        this._summary_default := this._ToInt(this._GetField(data, "default_count", default_cnt), default_cnt)

        this._UpdateSummaryText()
        this._RebuildRows()
        this._RenderList()
        this._HandleEmptyCatalogRedirect(intel)
    }

    _HandleEmptyCatalogRedirect(intel) {
        if (this._summary_total != 0)
            return
        if (this._empty_catalog_prompted)
            return
        catalog_empty := true
        if (IsObject(intel) && HasMethod(intel, "CatalogStatus")) {
            st := ""
            try st := intel.CatalogStatus()
            catch {
                st := ""
            }
            if (IsObject(st) && (this._GetField(st, "ok", false) ? true : false)) {
                data := this._GetField(st, "data", "")
                raw_count := this._GetField(data, "commands_count", "")
                if (raw_count == "")
                    raw_count := this._GetField(data, "commands_total", 0)
                count := 0
                try count := Integer(raw_count)
                catch
                    count := 0
                catalog_empty := (count == 0)
            }
        }
        if !catalog_empty
            return
        this._empty_catalog_prompted := true
        ans := ""
        try ans := this.ShowModalMsgBox("本机命令库为空，是否前往扫描？", "快捷键导入", "YesNo Icon?")
        if (ans != "Yes")
            return
        this.CloseModal()
        shell := this.shell
        if (IsObject(shell) && HasProp(shell, "pages") && HasMethod(shell, "SwitchTab")) {
            for idx, page in shell.pages {
                if !IsObject(page) || !HasMethod(page, "Meta")
                    continue
                meta := ""
                try meta := page.Meta()
                if (IsObject(meta) && this._GetField(meta, "id", "") == "advanced") {
                    try shell.SwitchTab(idx)
                    break
                }
            }
        }
    }

    _SetFailedState(msg) {
        this._catalog_items := []
        this._rows := []
        this._visible_rows := []
        this._summary_total := 0
        this._summary_user := 0
        this._summary_default := 0
        if IsObject(this.txt_summary)
            try this.txt_summary.Value := "加载失败：" . msg
        if IsObject(this.lv_list) {
            try {
                this.lv_list.Opt("-Redraw")
                this.lv_list.Delete()
                this.lv_list.Opt("+Redraw")
            }
        }
    }

    _UpdateSummaryText() {
        if !IsObject(this.txt_summary)
            return
        try this.txt_summary.Value := "共 " . this._summary_total . " 条 · 用户自定义 " . this._summary_user . " 条 · 默认 " . this._summary_default . " 条"
    }

    _ToInt(v, default := 0) {
        try return Integer(v)
        catch
            return default
    }

    _GetField(obj, key, default := "") {
        if !IsObject(obj)
            return default
        if (obj is Map)
            return obj.Has(key) ? obj[key] : default
        if HasProp(obj, key)
            return obj.%key%
        if ObjHasOwnProp(obj, key)
            return obj.%key%
        return default
    }

    _NormHotkey(hk) {
        s := Trim(String(hk))
        if (s == "")
            return ""
        try return normalize_hotkey_for_cmp(s)
        return StrLower(s)
    }

    _CmdHasHotkey(cmd, hk_norm) {
        if (hk_norm == "")
            return false
        if !(cmd is Map) || !cmd.Has("hotkeys") || !(cmd["hotkeys"] is Array)
            return false
        for hk in cmd["hotkeys"] {
            if (this._NormHotkey(hk) == hk_norm)
                return true
        }
        return false
    }

    _CmdHotkeyCount(cmd) {
        if !(cmd is Map) || !cmd.Has("hotkeys") || !(cmd["hotkeys"] is Array)
            return 0
        return cmd["hotkeys"].Length
    }

    _BuildCommandIndexes() {
        idx_cmd := Map()
        idx_hk := Map()
        try {
            if (IsSet(AppSettings) && IsObject(AppSettings.commands_obj)) {
                for wb, cmds in AppSettings.commands_obj {
                    if (wb == "_comment" || !IsObject(cmds))
                        continue
                    for cmd in cmds {
                        if !IsObject(cmd) || !(cmd is Map)
                            continue
                        cmd_id := cmd.Has("command") ? Trim(String(cmd["command"])) : ""
                        if (cmd_id == "")
                            continue
                        label := (cmd.Has("desc") && String(cmd["desc"]) != "") ? String(cmd["desc"]) : cmd_id
                        low_id := StrLower(cmd_id)
                        if !idx_cmd.Has(low_id)
                            idx_cmd[low_id] := { wb: wb, cmd: cmd, label: label }
                        if (cmd.Has("hotkeys") && (cmd["hotkeys"] is Array)) {
                            for hk in cmd["hotkeys"] {
                                hk_norm := this._NormHotkey(hk)
                                if (hk_norm != "" && !idx_hk.Has(hk_norm))
                                    idx_hk[hk_norm] := label
                            }
                        }
                    }
                }
            }
        } catch Error {
        }
        return { cmd: idx_cmd, hk: idx_hk }
    }

    _RebuildRows() {
        indexes := this._BuildCommandIndexes()
        idx_cmd := indexes.cmd
        idx_hk := indexes.hk

        rows := []
        for item in this._catalog_items {
            if !IsObject(item)
                continue
            header_id := Trim(String(this._GetField(item, "header_id", "")))
            raw_accel := Trim(String(this._GetField(item, "accelerator", "")))
            source := StrLower(Trim(String(this._GetField(item, "source", ""))))
            wb_id := Trim(String(this._GetField(item, "workbench_id", "")))
            title_zh := Trim(String(this._GetField(item, "title_zh", "")))
            title_en := Trim(String(this._GetField(item, "title_en", "")))
            title := (title_zh != "") ? title_zh : ((title_en != "") ? title_en : header_id)

            ahk_hk := ShortcutImportModal.CatiaAcceleratorToAhk(raw_accel)
            low_id := StrLower(header_id)
            existing := idx_cmd.Has(low_id) ? idx_cmd[low_id] : ""

            status := ""
            if (ahk_hk == "") {
                status := "无法转换"
            } else {
                hk_norm := this._NormHotkey(ahk_hk)
                if (IsObject(existing) && this._CmdHasHotkey(existing.cmd, hk_norm)) {
                    status := "已存在"
                } else if (hk_norm != "" && idx_hk.Has(hk_norm)) {
                    status := "热键冲突: " . idx_hk[hk_norm]
                } else if (IsObject(existing) && this._CmdHotkeyCount(existing.cmd) >= 2) {
                    status := "已满(2个)"
                } else if (IsObject(existing)) {
                    status := "可导入"
                } else {
                    status := "待新增命令"
                }
            }

            existing_aliases := []
            if IsObject(existing) && IsObject(existing.cmd) && existing.cmd.Has("aliases") && (existing.cmd["aliases"] is Array)
                existing_aliases := ShortcutImportModal.NormalizeAliases(existing.cmd["aliases"], 3)

            rows.Push(Map(
                "title", title,
                "header_id", header_id,
                "workbench_id", wb_id,
                "raw_accel", raw_accel,
                "ahk_hk", ahk_hk,
                "source", source,
                "status", status,
                "existing_aliases", existing_aliases,
                "user_aliases", [],
                "aliases_edited", false
            ))
        }
        this._rows := rows
    }

    OnFilterChanged(*) {
        this._RenderList()
    }

    _RenderList() {
        if !IsObject(this.lv_list)
            return
        src_filter := this._GetSelectedSource()
        needle := ""
        if IsObject(this.edit_search)
            try needle := StrLower(Trim(this.edit_search.Value))

        lv := this.lv_list
        lv.Opt("-Redraw")
        lv.Delete()
        visible := []

        for row in this._rows {
            if (src_filter != "all" && row["source"] != src_filter)
                continue
            if (needle != "") {
                hay := StrLower(row["title"] . "`n" . row["header_id"] . "`n" . row["workbench_id"] . "`n" . row["raw_accel"] . "`n" . row["ahk_hk"])
                if !InStr(hay, needle)
                    continue
            }
            visible.Push(row)

            wb_display := row["workbench_id"]
            if (wb_display != "" && IsSet(AppSettings)) {
                try wb_display := AppSettings.GetWbName(wb_display)
            }
            source_label := ShortcutImportModal.SourceDisplayLabel(row["source"])
            alias_text := ShortcutImportModal.JoinAliasesDisplay(this._RowAliases(row))
            default_checked := (row["source"] == "user" && (row["status"] == "可导入" || row["status"] == "待新增命令"))
            if default_checked
                lv.Add("Check", row["title"], row["header_id"], wb_display, row["raw_accel"], alias_text, source_label, row["status"])
            else
                lv.Add("", row["title"], row["header_id"], wb_display, row["raw_accel"], alias_text, source_label, row["status"])
        }
        this._visible_rows := visible
        lv.Opt("+Redraw")
        this._SyncRowAliasEdit()
    }

    _RowAliases(row) {
        if !IsObject(row) || !(row is Map)
            return []
        if (row.Has("aliases_edited") && row["aliases_edited"])
            return row.Has("user_aliases") ? row["user_aliases"] : []
        if (row.Has("existing_aliases"))
            return row["existing_aliases"]
        if (row.Has("user_aliases"))
            return row["user_aliases"]
        return []
    }

    _SyncRowAliasEdit() {
        row_idx := 0
        if IsObject(this.lv_list)
            try row_idx := this.lv_list.GetNext(0, "S")
        this._selected_row_index := row_idx
        row_data := (row_idx > 0 && row_idx <= this._visible_rows.Length) ? this._visible_rows[row_idx] : ""
        if !IsObject(this.edit_row_alias)
            return
        this._syncing_alias := true
        try {
            this.edit_row_alias.Value := IsObject(row_data) ? ShortcutImportModal.JoinAliasesDisplay(this._RowAliases(row_data)) : ""
        } finally {
            this._syncing_alias := false
        }
    }

    OnRowSelected(*) {
        this._SyncRowAliasEdit()
    }

    OnRowAliasChanged(ctrl, *) {
        if this._syncing_alias
            return
        row_idx := 0
        if IsObject(this.lv_list)
            try row_idx := this.lv_list.GetNext(0, "S")
        if (row_idx <= 0)
            row_idx := this._selected_row_index
        if (row_idx <= 0 || row_idx > this._visible_rows.Length)
            return
        row := this._visible_rows[row_idx]
        parsed := ShortcutImportModal.ParseAliasesInput(ctrl.Value)
        row["user_aliases"] := parsed
        row["aliases_edited"] := true
        this._selected_row_index := row_idx
        if IsObject(this.lv_list)
            try this.lv_list.Modify(row_idx, "Col5", ShortcutImportModal.JoinAliasesDisplay(parsed))
    }

    _IsImportableStatus(status) {
        return (status == "可导入" || status == "待新增命令")
    }

    OnSelectImportable(*) {
        if !IsObject(this.lv_list)
            return
        lv := this.lv_list
        lv.Opt("-Redraw")
        for idx, row in this._visible_rows {
            if this._IsImportableStatus(row["status"])
                lv.Modify(idx, "Check")
            else
                lv.Modify(idx, "-Check")
        }
        lv.Opt("+Redraw")
    }

    OnClearSelection(*) {
        if !IsObject(this.lv_list)
            return
        lv := this.lv_list
        lv.Opt("-Redraw")
        loop this._visible_rows.Length
            lv.Modify(A_Index, "-Check")
        lv.Opt("+Redraw")
    }

    _FindExistingCommand(header_id) {
        low := StrLower(Trim(String(header_id)))
        if (low == "")
            return ""
        try {
            if !(IsSet(AppSettings) && IsObject(AppSettings.commands_obj))
                return ""
            for wb, cmds in AppSettings.commands_obj {
                if (wb == "_comment" || !IsObject(cmds))
                    continue
                for cmd in cmds {
                    if !IsObject(cmd) || !(cmd is Map)
                        continue
                    cmd_id := cmd.Has("command") ? Trim(String(cmd["command"])) : ""
                    if (StrLower(cmd_id) == low)
                        return { wb: wb, cmd: cmd }
                }
            }
        } catch Error {
        }
        return ""
    }

    _ApplyRowAliases(target_cmd, aliases, edited) {
        if !IsObject(target_cmd) || !edited
            return
        clean := ShortcutImportModal.NormalizeAliases(aliases, 3)
        target_cmd["aliases"] := clean
    }

    OnImportSelected(*) {
        if !IsObject(this.lv_list)
            return
        checked := Map()
        row_index := 0
        while (row_index := this.lv_list.GetNext(row_index, "C"))
            checked[row_index] := true

        if (checked.Count == 0) {
            this.ShowModalMsgBox("请先在列表中勾选要导入的快捷键。`n`n提示：默认快捷键项默认不勾选，避免覆盖 Ctrl+C / Ctrl+V 等常用按键。", "导入快捷键", "Iconi")
            return
        }

        try {
            if !IsSet(AppSettings)
                throw Error("AppSettings 不可用")
            if !IsObject(AppSettings.commands_obj)
                AppSettings.commands_obj := Map()
        } catch Error as e {
            this.ShowModalMsgBox("无法访问命令配置：" . e.Message, "导入快捷键", "Iconx")
            return
        }

        applied := 0
        added_cmds := 0
        skipped := 0
        fallback_rows := []
        last_wb := ""

        for idx, entry in this._visible_rows {
            if !checked.Has(idx)
                continue
            header_id := Trim(String(entry["header_id"]))
            status := entry["status"]
            found := this._FindExistingCommand(header_id)

            if !this._IsImportableStatus(status) {
                if IsObject(found) {
                    skipped += 1
                    continue
                }
                if (header_id != "" && ShortcutImportModal.IsFallbackStatus(status)) {
                    fallback_rows.Push(entry)
                    continue
                }
                skipped += 1
                continue
            }

            ahk_hk := entry["ahk_hk"]
            if (header_id == "" || ahk_hk == "") {
                skipped += 1
                continue
            }
            hk_norm := this._NormHotkey(ahk_hk)
            row_aliases := this._RowAliases(entry)
            aliases_edited := entry.Has("aliases_edited") ? (entry["aliases_edited"] ? true : false) : false

            if IsObject(found) {
                target_wb := found.wb
                target_cmd := found.cmd
                if !target_cmd.Has("hotkeys") || !(target_cmd["hotkeys"] is Array)
                    target_cmd["hotkeys"] := []
                hks := target_cmd["hotkeys"]
                if (hks.Length >= 2 || this._CmdHasHotkey(target_cmd, hk_norm)) {
                    skipped += 1
                    continue
                }
                hks.Push(ahk_hk)
                target_cmd["hotkeys"] := hks
                this._ApplyRowAliases(target_cmd, row_aliases, aliases_edited)
                applied += 1
                last_wb := target_wb
            } else {
                target_wb := Trim(String(entry["workbench_id"]))
                if (target_wb == "")
                    target_wb := "CATAfrGeneralWks"
                if !AppSettings.commands_obj.Has(target_wb)
                    AppSettings.commands_obj[target_wb] := []
                title := Trim(String(entry["title"]))
                if (title == "")
                    title := header_id
                new_aliases := ShortcutImportModal.NormalizeAliases(row_aliases, 3)
                AppSettings.commands_obj[target_wb].Push(Map(
                    "desc", title,
                    "command", header_id,
                    "aliases", new_aliases,
                    "hotkeys", [ahk_hk]
                ))
                applied += 1
                added_cmds += 1
                last_wb := target_wb
            }
        }

        fallback_added := 0
        if (fallback_rows.Length > 0) {
            msg := "有 " . fallback_rows.Length . " 项因快捷键冲突或无法识别无法直接导入快捷键。`n`n"
                . "是否「忽略快捷键/别名导入」，仅将命令（工作台、标题、命令ID）添加到配置中，热键和别名留空？"
            if (this.ShowModalMsgBox(msg, "导入快捷键", "YesNo Icon?") == "Yes") {
                fallback_added := ShortcutImportModal.AddFallbackCommandsTo(AppSettings.commands_obj, fallback_rows)
                if (fallback_added > 0) {
                    for row in fallback_rows {
                        wb := Trim(String(row["workbench_id"]))
                        if (wb == "")
                            wb := "CATAfrGeneralWks"
                        last_wb := wb
                    }
                }
            }
        }

        if (applied == 0 && fallback_added == 0) {
            this.ShowModalMsgBox("没有可导入的选中项（跳过 " . skipped . " 项，可能已存在、热键冲突或热键已满）。", "导入快捷键", "Iconi")
            return
        }

        if (IsObject(this.commands_page) && HasMethod(this.commands_page, "OnImportApplied")) {
            try this.commands_page.OnImportApplied(last_wb)
        } else if (IsObject(this.commands_page) && HasMethod(this.commands_page, "load_command_tree")) {
            try this.commands_page.load_command_tree()
        }

        this._RebuildRows()
        this._RenderList()
        summary_msg := "已导入 " . applied . " 条快捷键（新增命令 " . added_cmds . " 条）"
        if (fallback_added > 0)
            summary_msg .= "，已忽略快捷键/别名导入 " . fallback_added . " 条命令"
        if (skipped > 0)
            summary_msg .= "，跳过 " . skipped . " 项"
        summary_msg .= "。请点击主界面「保存全部命令修改」写入配置文件。"
        this.ShowModalMsgBox(summary_msg, "导入快捷键", "Iconi")
    }
}
