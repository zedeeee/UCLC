#Requires AutoHotkey v2.0
#Include "..\UiCommon.ahk"
#Include "..\Dialogs.ahk"
#Include "..\SettingsShell.ahk"

class AdvancedPage extends ISettingsPage {
    gui := ""
    shell := ""
    _loading_settings := false
    btn_manage_knowledge := ""
    btn_manual_mark := ""
    chk_debug := ""
    txt_core_status := ""
    txt_catalog_status := ""
    prog_catalog_scan := ""
    txt_scan_pct := ""
    btn_catalog_scan := ""
    btn_core_refresh := ""
    _scan_timer_fn := ""
    _scan_polling := false
    _scan_default_btn_text := "立即扫描本机 CATIA 命令库"

    Meta() {
        return { id: "advanced", title: "高级", order: 40 }
    }

    Build(gui_obj, shell) {
        this.gui := gui_obj
        this.shell := shell

        gui_obj.Add("GroupBox", "x25 y46 w500 h92", "CATIA 窗口管理")
        gui_obj.Add("Text", "x40 y70 w470 h20 c666666", "管理 UCLC 已识别的 CATIA 窗口特征，或手动标记绘图窗口与弹窗。")
        this.btn_manage_knowledge := gui_obj.Add("Button", "x40 y98 w220 h28", "管理已标记的窗口")
        this.btn_manage_knowledge.ToolTip := "查看或删除已标记的 CATIA 窗口特征锚点"
        this.btn_manual_mark := gui_obj.Add("Button", "x280 y98 w220 h28", "手动标记窗口")
        this.btn_manual_mark.ToolTip := "选择窗口类型后点击对应的 CATIA 窗口进行标记"

        gui_obj.Add("GroupBox", "x25 y148 w500 h66", "调试与诊断")
        this.chk_debug := gui_obj.Add("Checkbox", "x40 y175 h20", "启用调试模式 (Debug)")
        this.chk_debug.ToolTip := "警告：仅在排查软件 Bug 时开启，日常使用请务必关闭以防产生大量冗余日志文件"

        gui_obj.Add("GroupBox", "x25 y224 w500 h162", "uclc-core 原生内核与本机命令库")
        this.txt_core_status := gui_obj.Add("Text", "x40 y248 w470 h18", "内核状态：检测中...")
        this.txt_catalog_status := gui_obj.Add("Text", "x40 y270 w470 h18", "本机命令库：检测中...")
        this.prog_catalog_scan := gui_obj.Add("Progress", "x40 y294 w415 h16 Range0-100 c0078D7 BackgroundE6E6E6 Hidden", 0)
        this.txt_scan_pct := gui_obj.Add("Text", "x460 y292 w50 h18 Right Hidden", "0%")
        this.btn_catalog_scan := gui_obj.Add("Button", "x40 y324 w230 h30", "立即扫描本机 CATIA 命令库")
        this.btn_catalog_scan.ToolTip := "通过 uclc-core 扫描本机 CATIA 命令库并更新本地缓存"
        this.btn_core_refresh := gui_obj.Add("Button", "x285 y324 w120 h30", "刷新状态")
        this.btn_core_refresh.ToolTip := "重新检测 uclc-core 内核与本机命令库状态"
    }

    Bind(shell) {
        if IsObject(shell)
            this.shell := shell
        if !IsObject(this.btn_manage_knowledge)
            return
        this.btn_manage_knowledge.OnEvent("Click", ObjBindMethod(this, "OnManageKnowledgeClick"))
        this.btn_manual_mark.OnEvent("Click", ObjBindMethod(this, "OnManualMarkClick"))
        this.chk_debug.OnEvent("Click", ObjBindMethod(this, "OnDebugClick"))
        this.btn_catalog_scan.OnEvent("Click", ObjBindMethod(this, "OnCatalogScanClick"))
        this.btn_core_refresh.OnEvent("Click", ObjBindMethod(this, "RefreshCoreStatus"))
    }

    Load(shell) {
        if IsObject(shell)
            this.shell := shell
        this._SyncDebugControl()
        this.RefreshCoreStatus()
    }

    OnActivate(shell) {
        if IsObject(shell)
            this.shell := shell
        this._SyncDebugControl()
        this.RefreshCoreStatus()
        if (!this._scan_polling) {
            intel := this._GetIntelClient()
            if (IsObject(intel) && HasMethod(intel, "CatalogScanStatus")) {
                try {
                    res := intel.CatalogScanStatus()
                    if (IsObject(res) && (this._ReadField(res, "ok", false) ? true : false)) {
                        data := this._ReadField(res, "data", "")
                        state := StrLower(Trim(String(this._ReadField(data, "state", ""))))
                        if (state == "running")
                            this._BeginScanPolling(data)
                    }
                } catch {
                }
            }
        }
    }

    OnManageKnowledgeClick(*) {
        ShowKnowledgeManagerGUI(this.gui)
    }

    OnManualMarkClick(*) {
        ShowManualMarkGUI(this.gui)
    }

    OnDebugClick(*) {
        if (this._loading_settings || !this._IsShellValid())
            return
        val := this.chk_debug.Value ? 1 : 0
        old := this._GetDebugState() ? 1 : 0
        try {
            AppSettings.SaveConfigPatch("通用", Map("DEBUG", val))
        } catch Error as err {
            this.chk_debug.Value := old
            this._ShowModal("保存调试设置失败：" . err.Message, "保存失败", "Icon! 16")
            return
        }
        try AppSettings.Debug := val
        try AppSettings.DEBUG_I := val
    }

    RefreshCoreStatus(*) {
        core_text := "内核状态：离线（优雅降级）"
        catalog_text := "本机命令库：离线（优雅降级）"
        catalog_tooltip := ""

        bridge := this._GetCoreBridge()
        if (IsObject(bridge) && HasMethod(bridge, "GetStatus")) {
            try {
                st := bridge.GetStatus()
                available := this._ReadField(st, "available", false) ? true : false
                pid := this._ReadField(st, "pid", 0)
                last_err := String(this._ReadField(st, "last_error", ""))
                if (available) {
                    core_text := "内核状态：在线 (PID=" . String(pid) . ")"
                } else if (last_err != "") {
                    core_text := "内核状态：离线（优雅降级） — " . last_err
                }
            } catch Error as err {
                core_text := "内核状态：离线（优雅降级） — " . err.Message
            }
        }

        intel := this._GetIntelClient()
        if (IsObject(intel) && HasMethod(intel, "CatalogStatus")) {
            try {
                res := intel.CatalogStatus()
                ok := this._ReadField(res, "ok", false) ? true : false
                if (ok) {
                    data := this._ReadField(res, "data", "")
                    open := this._ReadField(data, "open", false) ? true : false
                    count := this._ReadField(data, "commands_count", 0)
                    shortcuts := this._ReadField(data, "shortcuts_count", 0)
                    db_path := String(this._ReadField(data, "db_path", ""))
                    catalog_text := "本机命令库：" . (open ? "已打开" : "未打开")
                    catalog_text .= " · 命令 " . String(count) . " 条 · 快捷方式 " . String(shortcuts) . " 条"
                    if (db_path != "")
                        catalog_tooltip := db_path
                } else {
                    err_msg := String(this._ReadField(res, "error", ""))
                    if (err_msg != "")
                        catalog_text := "本机命令库：离线（优雅降级） — " . err_msg
                }
            } catch Error as err {
                catalog_text := "本机命令库：离线（优雅降级） — " . err.Message
            }
        }

        if IsObject(this.txt_core_status)
            this.txt_core_status.Text := core_text
        if (IsObject(this.txt_catalog_status) && !this._scan_polling) {
            this.txt_catalog_status.Text := catalog_text
            this.txt_catalog_status.ToolTip := catalog_tooltip
        }
    }

    OnCatalogScanClick(*) {
        if this._scan_polling
            return
        intel := this._GetIntelClient()
        if (!IsObject(intel) || !HasMethod(intel, "CatalogScanStart") || !HasMethod(intel, "CatalogScanStatus")) {
            this.RefreshCoreStatus()
            this._ShowModal("本机命令库扫描不可用：uclc-core 未就绪（已优雅降级）。", "扫描本机命令库", "Icon! 16")
            return
        }
        this._StartAsyncCatalogScan(Map("full_rebuild", false, "scan_dlls", false))
    }

    _StartAsyncCatalogScan(params_map) {
        intel := this._GetIntelClient()
        if (!IsObject(intel) || !HasMethod(intel, "CatalogScanStart") || !HasMethod(intel, "CatalogScanStatus")) {
            this.RefreshCoreStatus()
            this._ShowModal("本机命令库扫描不可用：uclc-core 未就绪（已优雅降级）。", "扫描本机命令库", "Icon! 16")
            return
        }
        res := ""
        try {
            res := intel.CatalogScanStart(params_map)
        } catch Error as err {
            this.RefreshCoreStatus()
            this._ShowModal("扫描本机命令库失败：" . err.Message, "扫描失败", "Icon! 16")
            return
        }
        if (!IsObject(res) || !(this._ReadField(res, "ok", false))) {
            err_msg := IsObject(res) ? String(this._ReadField(res, "error", "")) : ""
            if (err_msg == "")
                err_msg := "未知错误"
            this.RefreshCoreStatus()
            if InStr(err_msg, "-32601")
                this._ShowModal("本机命令库扫描不可用：原生内核版本过旧（不支持 catalog.scan_start），请重启或更新 uclc-core 后重试。`n`n" . err_msg, "扫描失败", "Icon! 16")
            else
                this._ShowModal("扫描本机命令库失败：" . err_msg, "扫描失败", "Icon! 16")
            return
        }
        data := this._ReadField(res, "data", "")
        state := StrLower(Trim(String(this._ReadField(data, "state", ""))))
        if (state == "done") {
            this._FinishCatalogScanSuccess(data)
            return
        }
        if (state == "error") {
            this._FinishCatalogScanError(data)
            return
        }
        this._BeginScanPolling(data)
    }

    _BeginScanPolling(initial_data := "") {
        this._scan_polling := true
        if IsObject(this.btn_catalog_scan) {
            try this.btn_catalog_scan.Enabled := false
            try this.btn_catalog_scan.Text := "扫描中..."
        }
        this._UpdateScanProgressUI(initial_data)
        if (this._scan_timer_fn != "") {
            try SetTimer(this._scan_timer_fn, 0)
        }
        this._scan_timer_fn := ObjBindMethod(this, "_PollCatalogScan")
        SetTimer(this._scan_timer_fn, 250)
    }

    _StopScanPolling() {
        if (this._scan_timer_fn != "") {
            try SetTimer(this._scan_timer_fn, 0)
            this._scan_timer_fn := ""
        }
        this._scan_polling := false
        if IsObject(this.btn_catalog_scan) {
            try this.btn_catalog_scan.Text := this._scan_default_btn_text
            try this.btn_catalog_scan.Enabled := true
        }
        this._HideScanProgress()
    }

    _ComputeScanPct(data) {
        phase := StrLower(Trim(String(this._ReadField(data, "phase", ""))))
        if (phase == "committing")
            return 99
        if (phase == "discovering")
            return 5
        if (phase == "enumerating")
            return 10
        files_scanned := 0
        try files_scanned := Integer(this._ReadField(data, "files_scanned", 0))
        files_total := 0
        try files_total := Integer(this._ReadField(data, "files_total", 0))
        if (files_total > 0) {
            pct := Round(files_scanned * 100 / files_total)
            if (pct < 0)
                pct := 0
            if (pct > 100)
                pct := 100
            return pct
        }
        return 0
    }

    _UpdateScanProgressUI(data) {
        pct := this._ComputeScanPct(data)
        if IsObject(this.prog_catalog_scan) {
            try {
                this.prog_catalog_scan.Value := pct
                this.prog_catalog_scan.Opt("-Hidden")
            }
        }
        if IsObject(this.txt_scan_pct) {
            try {
                this.txt_scan_pct.Text := String(pct) . "%"
                this.txt_scan_pct.Opt("-Hidden")
            }
        }
        if IsObject(this.txt_catalog_status)
            try this.txt_catalog_status.Text := this._FormatScanProgress(data)
    }

    _HideScanProgress() {
        if IsObject(this.prog_catalog_scan) {
            try {
                this.prog_catalog_scan.Value := 0
                this.prog_catalog_scan.Opt("+Hidden")
            }
        }
        if IsObject(this.txt_scan_pct) {
            try {
                this.txt_scan_pct.Text := "0%"
                this.txt_scan_pct.Opt("+Hidden")
            }
        }
    }

    _PollCatalogScan() {
        if (!this._scan_polling || !this._IsShellValid()) {
            this._StopScanPolling()
            return
        }
        intel := this._GetIntelClient()
        if (!IsObject(intel) || !HasMethod(intel, "CatalogScanStatus")) {
            this._StopScanPolling()
            this.RefreshCoreStatus()
            this._ShowModal("扫描本机命令库失败：uclc-core 未就绪（已优雅降级）。", "扫描失败", "Icon! 16")
            return
        }
        res := ""
        try {
            res := intel.CatalogScanStatus()
        } catch Error as err {
            this._StopScanPolling()
            this.RefreshCoreStatus()
            this._ShowModal("扫描本机命令库失败：" . err.Message, "扫描失败", "Icon! 16")
            return
        }
        if (!IsObject(res) || !(this._ReadField(res, "ok", false))) {
            err_msg := IsObject(res) ? String(this._ReadField(res, "error", "")) : ""
            if (err_msg == "")
                err_msg := "未知错误"
            this._StopScanPolling()
            this.RefreshCoreStatus()
            this._ShowModal("扫描本机命令库失败：" . err_msg, "扫描失败", "Icon! 16")
            return
        }
        data := this._ReadField(res, "data", "")
        state := StrLower(Trim(String(this._ReadField(data, "state", ""))))
        if (state == "running") {
            this._UpdateScanProgressUI(data)
            if IsObject(this.btn_catalog_scan)
                try this.btn_catalog_scan.Text := "扫描中..."
            return
        }
        if (state == "done") {
            this._StopScanPolling()
            this._FinishCatalogScanSuccess(data)
            return
        }
        if (state == "error") {
            this._StopScanPolling()
            this._FinishCatalogScanError(data)
            return
        }
        if (state == "idle") {
            this._StopScanPolling()
            this.RefreshCoreStatus()
            return
        }
        this._UpdateScanProgressUI(data)
    }

    _FinishCatalogScanSuccess(data) {
        this._HideScanProgress()
        result := this._ExtractScanResult(data)
        total := this._ReadField(result, "commands_total", 0)
        this.RefreshCoreStatus()
        summary := this._FormatScanSummary(result)
        if (total == 0) {
            ans := this._ShowModal(summary . "`n`n未发现任何 CATIA 命令。是否手动指定 CATIA 安装目录或 CATEnv 环境文件后重新扫描？", "扫描本机命令库", "YesNo Icon?")
            if (ans == "Yes")
                this._PromptManualCatalogSource()
            return
        }
        this._ShowModal(summary, "扫描本机命令库", "Iconi")
    }

    _FinishCatalogScanError(data) {
        this._HideScanProgress()
        err_msg := String(this._ReadField(data, "error", ""))
        if (err_msg == "")
            err_msg := "未知错误"
        this.RefreshCoreStatus()
        this._ShowModal("扫描本机命令库失败：" . err_msg, "扫描失败", "Icon! 16")
    }

    _ExtractScanResult(data) {
        result := this._ReadField(data, "result", "")
        if (result is Map)
            return result
        if (IsObject(result)) {
            if (result == JSON.null)
                return Map()
            out := Map()
            for k, v in result.OwnProps()
                out[k] := v
            return out
        }
        return data
    }

    _FormatScanProgress(data) {
        phase := StrLower(Trim(String(this._ReadField(data, "phase", ""))))
        phase_label := "扫描中..."
        if (phase == "discovering")
            phase_label := "正在发现 CATIA 安装目录..."
        else if (phase == "enumerating")
            phase_label := "正在枚举文件..."
        else if (phase == "scanning")
            phase_label := "正在扫描文件"
        else if (phase == "committing")
            phase_label := "正在写入命令索引..."
        files_scanned := 0
        try files_scanned := Integer(this._ReadField(data, "files_scanned", 0))
        files_total := 0
        try files_total := Integer(this._ReadField(data, "files_total", 0))
        elapsed_ms := 0
        try elapsed_ms := Integer(this._ReadField(data, "elapsed_ms", 0))
        if (elapsed_ms < 0)
            elapsed_ms := 0
        elapsed_s := Format("{:.1f}", elapsed_ms / 1000.0)
        return "本机命令库：" . phase_label . " (" . String(files_scanned) . "/" . String(files_total) . ") · " . elapsed_s . "s"
    }

    _PromptManualCatalogSource() {
        choice := this._ShowModal("请选择手动指定的 CATIA 命令库来源：`n`n是：选择 CATEnv 环境文件 (.txt)；否：选择 CATIA 安装目录（如 ...\B28\win_b64）", "手动指定命令库来源", "YesNo Icon?")
        params := ""
        if (choice == "Yes") {
            owner_win := this.gui
            if IsObject(owner_win)
                try owner_win.Opt("+OwnDialogs")
            selected_file := FileSelect("", , "选择 CATEnv 环境文件", "CATEnv (*.txt)")
            if (selected_file == "")
                return ""
            params := Map("full_rebuild", false, "scan_dlls", false, "auto_discover", false, "env_files", [selected_file])
        } else if (choice == "No") {
            owner_win := this.gui
            if IsObject(owner_win)
                try owner_win.Opt("+OwnDialogs")
            selected_dir := DirSelect(, 3, "选择 CATIA 安装目录（如 ...\B28\win_b64）")
            if (selected_dir == "")
                return ""
            params := Map("full_rebuild", false, "scan_dlls", false, "auto_discover", false, "install_roots", [selected_dir])
        } else {
            return ""
        }
        this._StartAsyncCatalogScan(params)
        return ""
    }

    _FormatScanSummary(data) {
        total := this._ReadField(data, "commands_total", 0)
        files_scanned := this._ReadField(data, "files_scanned", 0)
        elapsed := this._ReadField(data, "elapsed_ms", 0)
        auto_discovered := this._ReadField(data, "auto_discovered", false) ? true : false
        cache_hit := this._ReadField(data, "cache_hit", false) ? true : false
        text := "扫描完成：共发现 " . String(total) . " 条命令，扫描 " . String(files_scanned) . " 个文件，耗时 " . String(elapsed) . " ms。"
        if (cache_hit)
            text .= "（命令库未变更，命中缓存）"
        text .= "`n自动发现：" . (auto_discovered ? "是" : "否")

        max_items := 8
        roots := this._ReadField(data, "scanned_roots", "")
        if !(roots is Array)
            roots := []
        text .= "`n已扫描目录（" . String(roots.Length) . "）："
        shown := 0
        for root_path in roots {
            if (shown >= max_items)
                break
            text .= "`n  • " . String(root_path)
            shown++
        }
        if (roots.Length > max_items)
            text .= "`n  … 另有 " . String(roots.Length - max_items) . " 个"

        warnings := this._ReadField(data, "warnings", "")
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

    _SyncDebugControl() {
        if !IsObject(this.chk_debug)
            return
        this._loading_settings := true
        try {
            this.chk_debug.Value := this._GetDebugState() ? 1 : 0
        } finally {
            this._loading_settings := false
        }
    }

    _GetDebugState() {
        try {
            val := AppSettings.Debug
            if (StrLen(String(val)) > 0)
                return val ? true : false
        } catch {
        }
        try {
            val := AppSettings.DEBUG_I
            if (StrLen(String(val)) > 0)
                return val ? true : false
        } catch {
        }
        try {
            cfg := AppSettings.config_obj
            if (IsObject(cfg) && (cfg is Map) && cfg.Has("通用") && (cfg["通用"] is Map)) {
                sec := cfg["通用"]
                if (sec.Has("Debug"))
                    return sec["Debug"] ? true : false
                if (sec.Has("DEBUG"))
                    return sec["DEBUG"] ? true : false
            }
        } catch {
        }
        return false
    }

    _GetCoreBridge() {
        if (!IsObject(this.shell) || !HasMethod(this.shell, "GetCoreBridge"))
            return ""
        try {
            return this.shell.GetCoreBridge()
        } catch {
        }
        return ""
    }

    _GetIntelClient() {
        if (!IsObject(this.shell) || !HasMethod(this.shell, "GetIntelClient"))
            return ""
        try {
            return this.shell.GetIntelClient()
        } catch {
        }
        return ""
    }

    _ReadField(obj, key, default_val := "") {
        if !IsObject(obj)
            return default_val
        if (obj is Map)
            return obj.Has(key) ? obj[key] : default_val
        if ObjHasOwnProp(obj, key)
            return obj.%key%
        if HasProp(obj, key)
            return obj.%key%
        return default_val
    }

    _IsShellValid() {
        if !IsObject(this.shell)
            return false
        if HasMethod(this.shell, "IsValid")
            return this.shell.IsValid() ? true : false
        return true
    }

    _ShowModal(text, title, options := "") {
        return this.shell.ShowModalMsgBox(text, title, options)
    }
}
