#Requires AutoHotkey v2.0
#Include "UiCommon.ahk"

class SettingsModel {
    __New(core_bridge := "", owner_hwnd_fn := "") {
        this.core_bridge := core_bridge
        this.owner_hwnd_fn := owner_hwnd_fn
        this.original_json_str := ""
        this.original_commands_obj := ""
        this.parsed_import_data := Map()
        this.parsed_import_wb_id := ""
        this.import_items := []
        this.last_core_sync_error := ""
    }

    GetLastCoreSyncError() {
        return this.last_core_sync_error
    }

    _HandleCoreSyncError(err_msg, silent := false) {
        err_msg := String(err_msg)
        if (err_msg == "")
            err_msg := "未知内核同步错误"
        this.last_core_sync_error := err_msg
        if IsSet(EventFlightRecorder) {
            try EventFlightRecorder.log("SETTINGS_CORE_SYNC", err_msg)
        }
        low_err := StrLower(err_msg)
        is_method_missing := (InStr(low_err, "method not found") > 0) || (InStr(low_err, "-32601") > 0)
        if (!is_method_missing && !silent) {
            UiModalHelper.ShowModalMsgBox("本地命令已保存，但同步到原生内核失败：" . err_msg, "内核同步警告", "Icon! 48", this.GetOwnerHwnd())
        }
    }

    GetOwnerHwnd() {
        try {
            if IsObject(this.owner_hwnd_fn) {
                hwnd := this.owner_hwnd_fn.Call()
                return hwnd ? hwnd : 0
            }
        } catch {
        }
        try {
            if IsSet(SettingsShell)
                return SettingsShell.GetActiveHwnd()
        } catch {
        }
        return 0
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

    validate_no_duplicates(curr_obj, silent := false, &out_conflict := "") {
        out_conflict := ""
        for wb, cmdArray in curr_obj {
            if (!IsObject(cmdArray))
                continue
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
                            out_conflict := { type: "alias", wb_name: wb_name, value: al_clean, first: prev_title, second: title }
                            if (!silent) {
                                msg := "在工作台「" . wb_name . "」内发现重复别名！`n`n别名：「" . al_clean . "」`n冲突命令 1：「" . prev_title . "」`n冲突命令 2：「" . title . "」`n`n同一个工作台内的别名不允许重复，请修改为唯一别名后再保存。"
                                UiModalHelper.ShowModalMsgBox(msg, "用户别名已存在", "Icon! 16", this.GetOwnerHwnd())
                            }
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
                            hk_display := format_hotkey_for_display(hk_clean)
                            out_conflict := { type: "hotkey", wb_name: wb_name, value: hk_display, first: prev_title, second: title }
                            if (!silent) {
                                msg := "在工作台「" . wb_name . "」内发现重复快捷键！`n`n快捷键：「" . hk_display . "」`n冲突命令 1：「" . prev_title . "」`n冲突命令 2：「" . title . "」`n`n同一个工作台内的快捷键不允许重复，请修改为唯一快捷键后再保存。"
                                UiModalHelper.ShowModalMsgBox(msg, "快捷键已存在", "Icon! 16", this.GetOwnerHwnd())
                            }
                            return false
                        }
                        used_hotkeys[hk_norm] := title
                    }
                }
            }
        }
        return true
    }

    flush_commands_json(curr_obj, silent := false) {
        this.last_core_sync_error := ""
        if (!this.validate_no_duplicates(curr_obj, silent)) {
            return false
        }
        AppSettings.commands_obj := curr_obj
        has_bridge := IsObject(this.core_bridge)
            && HasMethod(this.core_bridge, "IsAvailable")
            && HasMethod(this.core_bridge, "SaveCommands")
        bridge_available := false
        if (has_bridge) {
            try bridge_available := this.core_bridge.IsAvailable() ? true : false
            catch {
            }
        }
        if (bridge_available) {
            try {
                resp := this.core_bridge.SaveCommands(curr_obj)
                ok := false
                fallback := false
                err_msg := ""
                if (IsObject(resp)) {
                    if (resp is Map) {
                        ok := resp.Has("ok") ? (resp["ok"] ? true : false) : true
                        fallback := resp.Has("fallback") ? (resp["fallback"] ? true : false) : false
                        if resp.Has("error")
                            err_msg := String(resp["error"])
                    } else {
                        ok := HasProp(resp, "ok") ? (resp.ok ? true : false) : true
                        fallback := HasProp(resp, "fallback") ? (resp.fallback ? true : false) : false
                        if HasProp(resp, "error")
                            err_msg := String(resp.error)
                    }
                } else {
                    ok := resp ? true : false
                }
                if (ok && !fallback) {
                    AppSettings.RebuildCommandIndexes()
                    return true
                }
                if (err_msg != "" || !ok)
                    this._HandleCoreSyncError(err_msg, silent)
            } catch Error as sync_err {
                this._HandleCoreSyncError(sync_err.Message, silent)
            }
        }
        try {
            AppSettings.FlushCommands()
            return true
        } catch Error as e {
            if (!silent)
                UiModalHelper.ShowModalMsgBox("写入 JSON 文件失败: " e.Message, "错误", "16", this.GetOwnerHwnd())
            return false
        }
    }

    save_bifrost_params(moduleName, factorySymbol, silent := false) {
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
            if (!silent)
                UiModalHelper.ShowModalMsgBox("保存 Bifrost 参数失败: " e.Message, "错误", "16", this.GetOwnerHwnd())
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
