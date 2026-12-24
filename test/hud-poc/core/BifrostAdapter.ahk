#Requires AutoHotkey v2.0
#Include ..\..\..\Lib\Bifrost\Bifrost.ahk
#Include ..\..\..\Lib\JSON.ahk

class BifrostAdapter {
    dry_run := true
    last_status := "DRY_RUN"
    last_message := ""
    module_name := ""
    factory_symbol := ""
    dll_path := ""
    _bridge := ""
    _wb_fail_until := Map()
    _wb_cooldown_ms := 2000

    __New(dll_path := "", local_override_path := "") {
        SplitPath(A_LineFile, , &coreDir)
        SplitPath(coreDir, , &hudDir)
        SplitPath(hudDir, , &testDir)
        SplitPath(testDir, , &repoRoot)
        if (dll_path == "")
            dll_path := repoRoot "\Lib\Bifrost\Bifrost64.dll"
        this.dll_path := dll_path
        if (local_override_path == "")
            local_override_path := hudDir "\local_bifrost.json"
        this._LoadConfig(local_override_path)
    }

    _LoadConfig(local_override_path := "") {
        cfg_path := A_AppData "\UCLC\config.json"
        try {
            if FileExist(cfg_path) {
                text := FileRead(cfg_path, "UTF-8")
                cfg := JSON.parse(text, false, true)
                if (IsObject(cfg) && Type(cfg) == "Map" && cfg.Has("CATIAEngine")) {
                    eng := cfg["CATIAEngine"]
                    if (IsObject(eng) && Type(eng) == "Map") {
                        if (eng.Has("BifrostModule"))
                            this.module_name := String(eng["BifrostModule"])
                        if (eng.Has("BifrostSymbol"))
                            this.factory_symbol := String(eng["BifrostSymbol"])
                    }
                }
            }
        } catch {
        }

        try {
            if (local_override_path != "" && FileExist(local_override_path)) {
                text2 := FileRead(local_override_path, "UTF-8")
                ov := JSON.parse(text2, false, true)
                if (IsObject(ov) && Type(ov) == "Map") {
                    if (ov.Has("BifrostModule"))
                        this.module_name := String(ov["BifrostModule"])
                    if (ov.Has("BifrostSymbol"))
                        this.factory_symbol := String(ov["BifrostSymbol"])
                }
            }
        } catch {
        }
    }

    _EnsureBridge() {
        if (A_PtrSize != 8)
            return { ok: false, msg: "尚未配置 CATIA 连接" }
        if !FileExist(this.dll_path)
            return { ok: false, msg: "尚未配置 CATIA 连接" }
        if (this.module_name == "")
            return { ok: false, msg: "尚未配置 CATIA 连接" }
        if (this.factory_symbol == "")
            return { ok: false, msg: "尚未配置 CATIA 连接" }
        if !IsObject(this._bridge) {
            try {
                this._bridge := BifrostBridge(this.dll_path, this.module_name, this.factory_symbol, BifrostBridge.FLAG_BORROWED_PTR, 1500, 2000)
            } catch {
                return { ok: false, msg: "无法连接到当前 CATIA 窗口" }
            }
        }
        return { ok: true, msg: "" }
    }

    GetActiveWorkbenchId(target_hwnd := 0) {
        if (!this._EnsureBridge().ok)
            return ""
        hwnd := target_hwnd ? target_hwnd : WinActive("A")
        if (!hwnd)
            return ""
        if (this._wb_fail_until.Has(hwnd) && A_TickCount < this._wb_fail_until[hwnd])
            return ""
        try {
            app := this._bridge.get_by_hwnd(hwnd)
            if (!IsObject(app)) {
                this._wb_fail_until[hwnd] := A_TickCount + this._wb_cooldown_ms
                return ""
            }
            wb := Trim(String(app.GetWorkbenchId()))
            if (this._wb_fail_until.Has(hwnd))
                this._wb_fail_until.Delete(hwnd)
            return wb
        } catch {
            this._wb_fail_until[hwnd] := A_TickCount + this._wb_cooldown_ms
            return ""
        }
    }

    SetLiveMode(enable) {
        if (!enable) {
            this.dry_run := true
            this.last_status := "DRY_RUN"
            this.last_message := "已切回模拟模式"
            return { ok: true, msg: this.last_message }
        }
        br := this._EnsureBridge()
        if (!br.ok) {
            this.dry_run := true
            this.last_status := "NOT_READY"
            this.last_message := br.msg
            return br
        }
        this.dry_run := false
        this.last_status := "LIVE"
        this.last_message := "已切到真实执行"
        return { ok: true, msg: this.last_message }
    }

    Execute(entry, target_hwnd := 0) {
        if (!entry.is_ascii)
            return { ok: false, code: "NON_ASCII", silent: false, msg: "这条命令需要先迁移为 Command ID" }
        if (this.dry_run)
            return { ok: true, code: "DRY_RUN", silent: true, msg: "" }

        hwnd := target_hwnd
        if (!hwnd) {
            try hwnd := WinActive("A")
        }
        if (!hwnd)
            return { ok: false, code: "NOT_READY", silent: false, msg: "无法连接到当前 CATIA 窗口" }
        if (!IsObject(this._bridge))
            return { ok: false, code: "NOT_READY", silent: false, msg: "无法连接到当前 CATIA 窗口" }

        app := ""
        try app := this._bridge.get_by_hwnd(hwnd)
        if (!IsObject(app))
            return { ok: false, code: "NOT_READY", silent: false, msg: "无法连接到当前 CATIA 窗口" }

        try {
            app.StartCommand(entry.cmd_id)
            return { ok: true, code: "SENT", silent: true, msg: "" }
        } catch {
            return { ok: false, code: "ERR", silent: false, msg: "命令执行失败，请检查当前工作台" }
        }
    }

    RepeatLast(target_hwnd := 0) {
        return this.Execute({ alias: "Space", desc: "重复上一次命令", cmd_id: "CATAfrRedoOrRepeatHdr", is_ascii: true }, target_hwnd)
    }

    GetModeTag() {
        return this.dry_run ? "DRY" : "LIVE"
    }

    Destroy() {
        this._bridge := ""
    }
}
