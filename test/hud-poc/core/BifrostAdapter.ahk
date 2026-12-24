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

    _FailFast(msg) {
        this.dry_run := true
        this.last_status := "FAIL_FAST"
        this.last_message := msg
        return { ok: false, msg: msg }
    }

    SetLiveMode(enable) {
        if (!enable) {
            this.dry_run := true
            this.last_status := "DRY_RUN"
            this.last_message := "已切回 Dry-run 安全回显"
            return { ok: true, msg: this.last_message }
        }
        if (A_PtrSize != 8)
            return this._FailFast("Fail-Fast: 需要 64 位 AutoHotkey v2")
        if !FileExist(this.dll_path)
            return this._FailFast("Fail-Fast: 未找到 Bifrost64.dll: " this.dll_path)
        if (this.module_name == "")
            return this._FailFast("Fail-Fast: 缺少 BifrostModule 配置")
        if (this.factory_symbol == "")
            return this._FailFast("Fail-Fast: 缺少 BifrostSymbol 配置")
        if !this._bridge {
            try {
                this._bridge := BifrostBridge(this.dll_path, this.module_name, this.factory_symbol, BifrostBridge.FLAG_BORROWED_PTR, 1500, 2000)
            } catch Error as e {
                return this._FailFast("Fail-Fast: " e.Message)
            }
        }
        this.dry_run := false
        this.last_status := "LIVE"
        this.last_message := "Live 模式已就绪 (Bifrost64.dll)"
        return { ok: true, msg: this.last_message }
    }

    Execute(entry, target_hwnd := 0) {
        if (!entry.is_ascii) {
            if (!this.dry_run)
                return { ok: false, code: "NON_ASCII", msg: "Fail-Fast: 非 ASCII 命令 [" entry.cmd_id "] 需迁移为 CommandHeader ID" }
            return { ok: true, code: "DRY_NON_ASCII", msg: "[DRY][待迁移] " entry.alias " -> " entry.cmd_id }
        }
        if (this.dry_run)
            return { ok: true, code: "DRY_RUN", msg: Format("[DRY] {1} -> {2} ({3})", entry.alias, entry.cmd_id, entry.desc) }

        hwnd := target_hwnd
        if (!hwnd) {
            try hwnd := WinActive("A")
        }
        if (!hwnd)
            return { ok: false, code: "NOT_READY", msg: "Fail-Fast: 无活动窗口" }
        if (!IsObject(this._bridge))
            return { ok: false, code: "NOT_READY", msg: "Fail-Fast: Bifrost 未初始化" }

        app := ""
        try app := this._bridge.get_by_hwnd(hwnd)
        if (!IsObject(app)) {
            err := ""
            try err := this._bridge.get_last_error()
            if (err == "")
                err := "目标窗口未就绪"
            return { ok: false, code: "NOT_READY", msg: "Fail-Fast: " err }
        }
        try {
            app.StartCommand(entry.cmd_id)
            return { ok: true, code: "SENT", msg: "[LIVE] StartCommand -> " entry.cmd_id }
        } catch Error as e {
            return { ok: false, code: "ERR", msg: "Fail-Fast: " e.Message }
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
