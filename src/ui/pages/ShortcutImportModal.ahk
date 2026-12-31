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
        this.btn_select_importable := ""
        this.btn_clear_selection := ""
        this.btn_import_selected := ""
        this.btn_close := ""

        this._catalog_items := []
        this._rows := []
        this._visible_rows := []
        this._summary_total := 0
        this._summary_user := 0
        this._summary_default := 0
    }

    ShowModal() {
        owner_hwnd := this.owner_hwnd
        dlg := Gui("+Owner" owner_hwnd " -MinimizeBox -MaximizeBox", "导入 CATIA 快捷键")
        UIFont.Apply(dlg)
        this.dlg := dlg
        this.dlg_hwnd := dlg.Hwnd
        if IsObject(this.owner_gui)
            try this.owner_gui.Opt("+Disabled")
        if (IsObject(this.shell) && HasMethod(this.shell, "RegisterActiveModal"))
            try this.shell.RegisterActiveModal(dlg.Hwnd)

        try dlg.Opt("+OwnDialogs")

        this.ddl_source := dlg.Add("DropDownList", "x20 y16 w180 Choose1", ["全部来源", "用户自定义 (CATSettings)", "CATIA 默认 (.CATRsc)"])
        this.ddl_source.ToolTip := "按快捷键来源筛选"
        this.edit_search := dlg.Add("Edit", "x210 y16 w430 h24", "")
        this.edit_search.ToolTip := "搜索命令名 / 命令ID / 工作台 / 快捷键"
        this.btn_refresh := dlg.Add("Button", "x650 y16 w90 h26", "刷新")
        this.btn_refresh.ToolTip := "重新读取本机 CATIA 快捷键配置"

        this.txt_summary := dlg.Add("Text", "x20 y48 w720 h18", "共 0 条 · 用户自定义 0 条 · 默认 0 条")
        this.txt_note := dlg.Add("Text", "x20 y68 w720 h18 c808080", "注：FrameGeneral.CATSettings 为未公开二进制格式，若未自动识别请手动绑定。")

        this.lv_list := dlg.Add("ListView", "x20 y92 w720 h360 Checked Grid", ["命令名", "命令ID", "工作台", "CATIA 快捷键", "UCLC 热键", "来源", "状态"])
        this.lv_list.ModifyCol(1, 130)
        this.lv_list.ModifyCol(2, 130)
        this.lv_list.ModifyCol(3, 100)
        this.lv_list.ModifyCol(4, 95)
        this.lv_list.ModifyCol(5, 85)
        this.lv_list.ModifyCol(6, 70)
        this.lv_list.ModifyCol(7, 100)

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

            rows.Push(Map(
                "title", title,
                "header_id", header_id,
                "workbench_id", wb_id,
                "raw_accel", raw_accel,
                "ahk_hk", ahk_hk,
                "source", source,
                "status", status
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
            source_label := (row["source"] == "user") ? "用户自定义" : ((row["source"] == "default") ? "默认" : row["source"])
            default_checked := (row["source"] == "user" && (row["status"] == "可导入" || row["status"] == "待新增命令"))
            if default_checked
                lv.Add("Check", row["title"], row["header_id"], wb_display, row["raw_accel"], row["ahk_hk"], source_label, row["status"])
            else
                lv.Add("", row["title"], row["header_id"], wb_display, row["raw_accel"], row["ahk_hk"], source_label, row["status"])
        }
        this._visible_rows := visible
        lv.Opt("+Redraw")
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
        last_wb := ""

        for idx, entry in this._visible_rows {
            if !checked.Has(idx)
                continue
            if !this._IsImportableStatus(entry["status"]) {
                skipped += 1
                continue
            }
            header_id := entry["header_id"]
            ahk_hk := entry["ahk_hk"]
            if (header_id == "" || ahk_hk == "") {
                skipped += 1
                continue
            }
            hk_norm := this._NormHotkey(ahk_hk)
            found := this._FindExistingCommand(header_id)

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
                AppSettings.commands_obj[target_wb].Push(Map(
                    "desc", title,
                    "command", header_id,
                    "aliases", [],
                    "hotkeys", [ahk_hk]
                ))
                applied += 1
                added_cmds += 1
                last_wb := target_wb
            }
        }

        if (applied == 0) {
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
        this.ShowModalMsgBox("已导入 " . applied . " 条快捷键（新增命令 " . added_cmds . " 条）。请点击主界面「保存全部命令修改」写入配置文件。", "导入快捷键", "Iconi")
    }
}
