#Requires AutoHotkey v2.0
#Include Bifrost\Bifrost.ahk

/**
 * CATIA V5 COM 连接器
 * 支持两种 COM 通道：
 *   - com_standard: 系统 ROT 标准单实例连接（首个注册实例走 COM，其余自动降级 Power-Input，原实例关闭自动失效重连）
 *   - com_bifrost : 基于 Bifrost 的 STA 跨套间桥接（多实例按 PID 精准隔离）
 */
class CATIAConnector {
    static TARGET_MODULE := ""
    static TARGET_SYMBOL := ""

    ; Bifrost 通道状态（严格维持每 PID 单例代理缓存）
    static _bridge := ""
    static _init_attempted := false
    static _last_error := ""
    static default_timeout_ms := 1500
    static fail_cooldown_ms := 2000
    static _last_clear_dead_tick := 0
    static clear_dead_interval_ms := 30000

    ; 常规 COM（ROT 单实例）通道状态
    static _std_app := ""
    static _std_pid := 0
    static _std_pid_confidence := "" ; "exact" | "oldest" | ""
    static _std_fail_until := 0
    static _std_last_error := ""
    static instance_channel_map := Map() ; pid => "COM" | "Power-Input"

    static _log(msg) {
        if IsSet(EventFlightRecorder)
            EventFlightRecorder.log("COM_FLOW", msg)
    }

    static _active_mode(mode := "") {
        if (mode != "")
            return mode
        if IsSet(AppSettings) && AppSettings.HasProp("CATIA_Engine_Mode")
            return AppSettings.CATIA_Engine_Mode
        return "legacy"
    }

    static has_bifrost_config() {
        return Trim(this.TARGET_MODULE) != "" && Trim(this.TARGET_SYMBOL) != ""
    }

    static configure(module_name, factory_symbol) {
        mod_clean := Trim(String(module_name))
        sym_clean := Trim(String(factory_symbol))
        if (mod_clean == this.TARGET_MODULE && sym_clean == this.TARGET_SYMBOL)
            return

        this.TARGET_MODULE := mod_clean
        this.TARGET_SYMBOL := sym_clean
        this._bridge := ""
        this._init_attempted := false
        this._last_error := ""
        this._last_clear_dead_tick := 0
        this._log("Bifrost 目标参数已更新，桥接实例将在下次连接时重建")
    }

    static _resolve_dll_path() {
        SplitPath(A_LineFile, , &lib_dir)
        candidates := [
            lib_dir . "\Bifrost\Bifrost64.dll",
            A_ScriptDir . "\Lib\Bifrost\Bifrost64.dll"
        ]
        for path in candidates {
            if FileExist(path)
                return path
        }
        return ""
    }

    static get_bifrost_version() {
        dll_path := this._resolve_dll_path()
        if (dll_path == "")
            return ""
        try {
            ver := FileGetVersion(dll_path)
            return ver
        } catch {
            return ""
        }
    }

    static _ensure_loaded() {
        if (this._bridge)
            return true
        if (this._init_attempted)
            return false
        this._init_attempted := true

        if (A_PtrSize != 8) {
            this._last_error := "Bifrost 仅支持 64 位 AutoHotkey"
            this._log(this._last_error)
            return false
        }

        if (!this.has_bifrost_config()) {
            this._last_error := "未配置目标模块名或工厂符号名"
            return false
        }

        dll_path := this._resolve_dll_path()
        if (dll_path == "") {
            this._last_error := "未找到 Bifrost64.dll"
            this._log(this._last_error)
            return false
        }

        try {
            this._bridge := BifrostBridge(
                dll_path,
                this.TARGET_MODULE,
                this.TARGET_SYMBOL,
                BifrostBridge.FLAG_BORROWED_PTR,
                this.default_timeout_ms,
                this.fail_cooldown_ms
            )
            this._last_error := ""
            this._log("已加载 Bifrost64.dll: " . dll_path)
            return true
        } catch Error as e {
            this._last_error := "加载 Bifrost64.dll 失败: " . e.Message
            this._log(this._last_error)
            return false
        }
    }

    static is_available(mode := "") {
        m := this._active_mode(mode)
        if (m == "com_standard")
            return true
        if (m == "com_bifrost")
            return this._ensure_loaded()
        return false
    }

    static get_status_detail(mode := "") {
        m := this._active_mode(mode)
        if (m == "legacy")
            return { ready: true, text: "当前通道：AHK / Power-Input（无需 COM 握手）" }

        if (m == "com_standard")
            return { ready: true, text: "标准 COM 就绪（首个注册实例走 COM，其余自动降级）" }

        if (A_PtrSize != 8)
            return { ready: false, text: "Bifrost 不可用：需 64 位 AutoHotkey 运行环境" }

        dll_path := this._resolve_dll_path()
        if (dll_path == "")
            return { ready: false, text: "Bifrost 未就绪：未找到 Bifrost64.dll" }

        ver := this.get_bifrost_version()
        ver_tag := ver != "" ? " v" . ver : ""
        if (!this.has_bifrost_config())
            return { ready: false, text: "Bifrost" . ver_tag . "：未配置参数，请点击【配置参数】" }

        if (this._ensure_loaded())
            return { ready: true, text: "Bifrost" . ver_tag . "：组件与参数均已就绪" }

        return { ready: false, text: "Bifrost" . ver_tag . " 加载失败：" . this.get_last_error() }
    }

    static get_last_error(mode := "") {
        m := this._active_mode(mode)
        if (m == "com_standard")
            return this._std_last_error != "" ? this._std_last_error : "常规 COM 未就绪"
        if (this._bridge) {
            err := this._bridge.get_last_error()
            if (err != "")
                return err
        }
        return this._last_error != "" ? this._last_error : "Bifrost 未就绪"
    }

    static clear_dead() {
        if (this._bridge)
            this._bridge.clear_dead()
        if (this._std_pid && !ProcessExist(this._std_pid))
            this._invalidate_standard_cache("原 ROT 注册实例已退出")
    }

    static _maybe_clear_dead(force := false) {
        now := A_TickCount
        if (!force && !this._last_clear_dead_tick) {
            this._last_clear_dead_tick := now
            return
        }
        if (force || (now - this._last_clear_dead_tick) >= this.clear_dead_interval_ms) {
            this._last_clear_dead_tick := now
            this.clear_dead()
        }
    }

    static invalidate_pid(pid, clear_cooldown := true) {
        if (this._bridge && pid > 0)
            return this._bridge.invalidate_pid(pid, clear_cooldown)
        return false
    }

    ; =========================================================================
    ; 常规 COM（系统 ROT 单实例）实现：自动降级标记 + 原实例关闭后自动接管
    ; =========================================================================

    static get_process_creation_time(pid) {
        return BifrostBridge.get_process_creation_time(pid)
    }

    static _get_process_creation_time(pid) {
        return BifrostBridge.get_process_creation_time(pid)
    }

    static enumerate_catia_instances() {
        prev := DetectHiddenWindows(true)
        seen := Map()
        list := []
        try {
            for hwnd in WinGetList("ahk_exe CNEXT.exe") {
                if !DllCall("IsWindowVisible", "Ptr", hwnd)
                    continue
                pid := WinGetPID(hwnd)
                if (!pid || seen.Has(pid))
                    continue
                title := WinGetTitle(hwnd)
                if !InStr(title, "CATIA")
                    continue
                seen[pid] := true
                list.Push({
                    pid: pid,
                    hwnd: hwnd,
                    title: title,
                    create_time: this._get_process_creation_time(pid)
                })
            }
        } finally {
            DetectHiddenWindows(prev)
        }

        ; 按进程创建时间升序排列（最早启动的实例排在最前）
        n := list.Length
        Loop n {
            i := A_Index
            Loop n - i {
                j := A_Index
                if (list[j].create_time > list[j + 1].create_time) {
                    tmp := list[j]
                    list[j] := list[j + 1]
                    list[j + 1] := tmp
                }
            }
        }
        return list
    }

    static _invalidate_standard_cache(reason := "") {
        if (this._std_app != "" || this._std_pid != 0) {
            if (reason != "")
                this._log("常规 COM 缓存失效: " . reason)
        }
        this._std_app := ""
        this._std_pid := 0
        this._std_pid_confidence := ""
        this._std_fail_until := 0
        this.instance_channel_map := Map()
    }

    static _bind_standard_pid(app, instances) {
        if (instances.Length == 0)
            return { pid: 0, confidence: "" }
        if (instances.Length == 1)
            return { pid: instances[1].pid, confidence: "exact" }

        ; 多实例时优先用 app.Caption 精确匹配窗口标题
        cap := ""
        try cap := Trim(String(app.Caption))
        if (cap != "") {
            matched := []
            for inst in instances {
                if (inst.title == cap || InStr(inst.title, cap) || InStr(cap, inst.title))
                    matched.Push(inst)
            }
            if (matched.Length == 1)
                return { pid: matched[1].pid, confidence: "exact" }
        }

        ; 标题均相同时，回退到最早启动的存活实例（Windows ROT 首注册语义）
        return { pid: instances[1].pid, confidence: "oldest" }
    }

    static _sync_standard_channel_map(instances) {
        this.instance_channel_map := Map()
        for inst in instances {
            if (this._std_pid && inst.pid == this._std_pid && this._std_app != "")
                this.instance_channel_map[inst.pid] := "COM"
            else
                this.instance_channel_map[inst.pid] := "Power-Input"
        }
    }

    static get_standard_app(target_pid := 0, force_refresh := false) {
        ; 1. 若原注册实例已关闭，立即失效缓存并清冷却，允许重新接管新注册实例
        if (this._std_pid && !ProcessExist(this._std_pid)) {
            this._invalidate_standard_cache(Format("原注册 PID {1} 已关闭，准备重探测 ROT", this._std_pid))
        }

        ; 2. 若要求强制刷新或当前无缓存，尝试连接 ROT
        if (force_refresh) {
            this._invalidate_standard_cache("手动刷新 ROT 状态")
        }

        if (this._std_app == "") {
            if (!force_refresh && this._std_fail_until && A_TickCount < this._std_fail_until) {
                if (target_pid)
                    this.instance_channel_map[target_pid] := "Power-Input"
                return ""
            }

            instances := this.enumerate_catia_instances()
            if (instances.Length == 0) {
                this._std_last_error := "未检测到运行中的 CATIA 实例"
                this._std_fail_until := A_TickCount + this.fail_cooldown_ms
                return ""
            }

            try {
                app := ComObjActive("CATIA.Application")
            } catch Error as e {
                this._std_last_error := "ROT 中无可用 CATIA.Application: " . e.Message
                this._std_fail_until := A_TickCount + this.fail_cooldown_ms
                this._sync_standard_channel_map(instances)
                this._log(this._std_last_error . "（全部实例降级 Power-Input）")
                return ""
            }

            bound := this._bind_standard_pid(app, instances)
            this._std_app := app
            this._std_pid := bound.pid
            this._std_pid_confidence := bound.confidence
            this._std_fail_until := 0
            this._std_last_error := ""
            this._sync_standard_channel_map(instances)
            this._log(Format("常规 COM 已绑定 ROT 实例 PID {1} (confidence={2})", this._std_pid, this._std_pid_confidence))
        }

        ; 3. 精确路由：目标 PID 与 ROT 注册 PID 不一致时，标记并降级 Power-Input，绝不串台
        if (target_pid && this._std_pid && target_pid != this._std_pid) {
            this.instance_channel_map[target_pid] := "Power-Input"
            return ""
        }

        if (target_pid && this._std_pid && target_pid == this._std_pid)
            this.instance_channel_map[target_pid] := "COM"

        return this._std_app
    }

    static get_instance_channel(pid) {
        if (this.instance_channel_map.Has(pid))
            return this.instance_channel_map[pid]
        return "Power-Input"
    }

    static inspect_standard_instances() {
        instances := this.enumerate_catia_instances()
        if (instances.Length == 0)
            return { instances: [], rot_pid: 0, confidence: "", err: "未检测到运行中的 CATIA 实例" }

        app := this.get_standard_app(0, true)
        rows := []
        for inst in instances {
            is_rot := (app != "" && this._std_pid == inst.pid)
            channel := is_rot ? "COM" : "Power-Input"
            wb := ""
            doc := "<无活动文档>"
            if (is_rot) {
                try wb := app.GetWorkbenchId()
                try doc := app.ActiveDocument.Name
            }
            rows.Push({
                pid: inst.pid,
                hwnd: inst.hwnd,
                title: inst.title,
                channel: channel,
                wb: wb,
                doc: doc
            })
        }
        return {
            instances: rows,
            rot_pid: this._std_pid,
            confidence: this._std_pid_confidence,
            err: app == "" ? this._std_last_error : ""
        }
    }

    ; =========================================================================
    ; 统一对外接口（按 mode 自动路由 com_standard / com_bifrost）
    ; =========================================================================

    static _get_pid_by_hwnd(hwnd) {
        if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd, "Int"))
            return 0
        pid := 0
        tid := DllCall("GetWindowThreadProcessId", "Ptr", hwnd, "UInt*", &pid, "UInt")
        return (tid && pid) ? pid : 0
    }

    static format_bifrost_error(err_text, hr := 0) {
        err := Trim(String(err_text))
        hr_u := 0
        if (hr) {
            try hr_u := Integer(hr) & 0xFFFFFFFF
            catch
                hr_u := 0
        }
        if (hr_u != 0) {
            hex := Format("0x{1:08X}", hr_u)
            if !InStr(err, hex, false)
                err := (err != "" ? err . " " : "") . Format("(hr=0x{1:08X})", hr_u)
        }
        is_mod_not_found := (hr_u == 0x8007007E) || (InStr(err, "0x8007007E", false) != 0)
        hint := " — 目标模块未在该实例中加载（可能为延迟加载 DLL，建议改选进程启动即常驻的核心模块）"
        if (is_mod_not_found && !InStr(err, "目标模块未在该实例中加载", false))
            err .= hint
        return err
    }

    static get_app_by_hwnd(hwnd, timeout_ms := 0, mode := "") {
        m := this._active_mode(mode)
        if (m == "com_standard") {
            pid := this._get_pid_by_hwnd(hwnd)
            return this.get_standard_app(pid)
        }
        if (m != "com_bifrost")
            return ""
        if (!this._ensure_loaded())
            return ""
        this._maybe_clear_dead()
        pid := this._get_pid_by_hwnd(hwnd)
        if (!pid) {
            this._last_error := "无法从窗口句柄解析目标进程 PID"
            return ""
        }
        ; CATIA 单进程单 STA：按 PID 路由到 OleMainThreadWndClass STA 查找器，
        ; 避免 hwnd 指向浮动/附属非 STA 窗口时握手超时。
        app := this._bridge.get_by_pid(pid, timeout_ms)
        if (!app) {
            err := this.format_bifrost_error(this._bridge.get_last_error(pid), this._bridge.get_last_hr(pid))
            this._last_error := err
            if (err != "")
                this._log("HWND 握手失败: " . err)
        }
        return app
    }

    static get_app_by_pid(pid, timeout_ms := 0, mode := "") {
        m := this._active_mode(mode)
        if (m == "com_standard")
            return this.get_standard_app(pid)
        if (m != "com_bifrost")
            return ""
        if (!this._ensure_loaded())
            return ""
        this._maybe_clear_dead()
        app := this._bridge.get_by_pid(pid, timeout_ms)
        if (!app) {
            err := this.format_bifrost_error(this._bridge.get_last_error(pid), this._bridge.get_last_hr(pid))
            this._last_error := err
            if (err != "")
                this._log(Format("PID {1} 握手失败: {2}", pid, err))
        }
        return app
    }

    static _is_ascii_command_id(cmd_id) {
        if (cmd_id == "")
            return false
        return RegExMatch(cmd_id, "^[\x21-\x7E]+$") != 0
    }

    static _is_disconnect_error(err) {
        msg := ""
        try msg := String(err.Message)
        if (msg != "") {
            if (InStr(msg, "0x80010108", false)
                || InStr(msg, "0x800706BA", false)
                || InStr(msg, "RPC_E_DISCONNECTED", false)
                || InStr(msg, "RPC_S_SERVER_UNAVAILABLE", false))
                return true
        }
        if err.HasProp("Number")
            return ((err.Number & 0xFFFFFFFF) == 0x80010108) || ((err.Number & 0xFFFFFFFF) == 0x800706BA)
        return false
    }

    /**
     * 通过 COM 代理向目标实例发射 StartCommand
     * @return Integer
     *   1  = 执行成功
     *   -1 = 已发射但抛出异常（禁止降级重发至 Power-Input）
     *   0  = 未发射（非 ASCII 命令 / 非 ROT 实例自动降级 / 未就绪 / 冷却中，可降级 Power-Input）
     */
    static start_command(target, command_id, is_hwnd := true, timeout_ms := 0, mode := "") {
        if (!this._is_ascii_command_id(command_id))
            return 0

        m := this._active_mode(mode)
        if (m != "com_standard" && m != "com_bifrost")
            return 0

        pid := is_hwnd ? this._get_pid_by_hwnd(target) : target
        app := is_hwnd ? this.get_app_by_hwnd(target, timeout_ms, m) : this.get_app_by_pid(target, timeout_ms, m)
        if (!app)
            return 0

        try {
            this._log(Format("[{1}] PID {2} StartCommand -> {3}", m, pid, command_id))
            app.StartCommand(command_id)
            return 1
        } catch Error as e {
            this._log(Format("[{1}] PID {2} StartCommand 异常: {3}", m, pid, e.Message))
            if (m == "com_standard") {
                ; 若原 ROT 实例已退出或 RPC 断开，立刻失效缓存，下次自动探测新实例或降级 Power-Input
                if (!pid || !ProcessExist(pid) || InStr(e.Message, "RPC") || InStr(e.Message, "0x800706BA") || InStr(e.Message, "0x80010108")) {
                    this._invalidate_standard_cache("StartCommand 捕获连接断开")
                    return 0
                }
            } else {
                if (!pid || !ProcessExist(pid)) {
                    if (pid)
                        this.invalidate_pid(pid, true)
                    this.clear_dead()
                } else if (this._is_disconnect_error(e)) {
                    this.invalidate_pid(pid, true)
                    this._log(Format("[com_bifrost] PID {1} 检测到 COM 断连，已驱逐缓存（不自动重发）", pid))
                }
            }
            return -1
        }
    }
}
