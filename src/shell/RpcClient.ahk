#Requires AutoHotkey v2.0
#Include "..\..\Lib\JSON.ahk"

; UCLC Named Pipe JSON-RPC 2.0 client for native core process (uclc-core.exe).
; Wire framing: uint32_le byte length prefix + exact UTF-8 JSON bytes (no NUL).
; Zero GUI / zero MsgBox; all errors surface as structured exceptions.

class UclcRpcTransportError extends Error {
    win32_error := 0

    __New(message, win32_error := 0) {
        super.__New(message, -1, win32_error ? ("win32=" . win32_error) : "")
        this.win32_error := win32_error
    }
}

class UclcRpcClient {
    static MAX_FRAME_BYTES := 4194304
    static MAX_PIPE_TOKEN_LEN := 200
    static PIPE_PREFIX := "\\.\pipe\"
    static _instance_seq := 0

    ; Win32 constants
    static ERROR_FILE_NOT_FOUND := 2
    static ERROR_BROKEN_PIPE := 109
    static ERROR_SEM_TIMEOUT := 121
    static ERROR_PIPE_BUSY := 231
    static ERROR_NO_DATA := 232
    static ERROR_MORE_DATA := 234
    static ERROR_IO_PENDING := 997
    static WAIT_OBJECT_0 := 0
    static WAIT_TIMEOUT := 258
    static GENERIC_READ := 0x80000000
    static GENERIC_WRITE := 0x40000000
    static OPEN_EXISTING := 3
    static FILE_FLAG_OVERLAPPED := 0x40000000
    static INVALID_HANDLE_VALUE := -1
    static PROCESS_TERMINATE := 0x0001
    static PROCESS_QUERY_LIMITED_INFORMATION := 0x1000
    static SYNCHRONIZE := 0x00100000
    static STILL_ACTIVE := 259

    exe_path := ""
    config_dir := ""
    catalog_db := ""
    pipe_token := ""
    pipe_path := ""
    pid := 0
    connect_timeout_ms := 2500
    io_timeout_ms := 3000
    auto_restart := true
    attach_only := false
    max_restart_attempts := 2
    _next_id := 0
    _last_error := ""
    _pid_ctime := 0

    ; -------------------------------------------------------------------------
    ; Static protocol & path helpers
    ; -------------------------------------------------------------------------

    static ExtractPipeToken(raw_name) {
        if !(raw_name is String)
            throw ValueError("Pipe name must be a String", -1)
        token := raw_name
        if (StrLen(token) >= 9 && (SubStr(token, 1, 9) = this.PIPE_PREFIX))
            token := SubStr(token, 10)
        if (StrLen(token) > this.MAX_PIPE_TOKEN_LEN)
            throw ValueError(Format("Pipe name token exceeds max length ({} > {})", StrLen(token), this.MAX_PIPE_TOKEN_LEN), -1)
        if (token == "" || token == "." || InStr(token, "..") || !RegExMatch(token, "\A[A-Za-z0-9._-]+\z"))
            throw ValueError("Invalid pipe name: " . raw_name, -1)
        return token
    }

    static NormalizePipePath(raw_name) {
        return this.PIPE_PREFIX . this.ExtractPipeToken(raw_name)
    }

    static EncodeFrame(json_text) {
        if !(json_text is String)
            throw ValueError("Frame payload must be a String", -1)
        byte_len := StrPut(json_text, "UTF-8") - 1
        if (byte_len <= 0)
            throw ValueError("Frame payload must not be empty", -1)
        if (byte_len > this.MAX_FRAME_BYTES)
            throw ValueError(Format("Frame payload exceeds MAX_FRAME_BYTES ({} > {})", byte_len, this.MAX_FRAME_BYTES), -1)

        buf := Buffer(4 + byte_len, 0)
        NumPut("UInt", byte_len, buf, 0)
        written := StrPut(json_text, buf.Ptr + 4, byte_len, "UTF-8")
        if (written != byte_len)
            throw Error(Format("UTF-8 frame encoding mismatch: expected {}, wrote {}", byte_len, written), -1)
        return buf
    }

    static DecodeLengthPrefix(buf) {
        if !(buf is Buffer) || buf.Size < 4
            throw ValueError("DecodeLengthPrefix requires a Buffer of at least 4 bytes", -1)
        return NumGet(buf, 0, "UInt")
    }

    static ResolveDefaultExePath() {
        fallback := this._GetFullPath(A_ScriptDir . "\bin\uclc-core.exe")
        if (A_IsCompiled)
            return fallback

        SplitPath(A_LineFile, , &file_dir)
        if (file_dir != "") {
            candidate := this._GetFullPath(file_dir . "\..\..\bin\uclc-core.exe")
            if (candidate != "") {
                if FileExist(candidate)
                    return candidate
                if (fallback != "" && FileExist(fallback))
                    return fallback
                return candidate
            }
        }
        return fallback
    }

    static _GetFullPath(path) {
        if (path == "")
            return ""
        needed := DllCall("kernel32\GetFullPathNameW", "Str", path, "UInt", 0, "Ptr", 0, "Ptr", 0, "UInt")
        if (needed <= 0)
            return path
        buf := Buffer(needed * 2, 0)
        len := DllCall("kernel32\GetFullPathNameW", "Str", path, "UInt", needed, "Ptr", buf.Ptr, "Ptr", 0, "UInt")
        if (len <= 0 || len >= needed)
            return path
        return StrGet(buf, len, "UTF-16")
    }

    static _GetHandleCreationTime(h_proc) {
        if (!h_proc)
            return 0
        ct := 0
        et := 0
        kt := 0
        ut := 0
        if !DllCall("kernel32\GetProcessTimes", "Ptr", h_proc, "Int64*", &ct, "Int64*", &et, "Int64*", &kt, "Int64*", &ut, "Int")
            return 0
        return ct
    }

    static _GetProcessCreationTime(pid) {
        if (!pid || pid <= 0)
            return 0
        h_proc := DllCall("kernel32\OpenProcess", "UInt", this.PROCESS_QUERY_LIMITED_INFORMATION, "Int", 0, "UInt", pid, "Ptr")
        if (!h_proc)
            return 0
        try {
            return this._GetHandleCreationTime(h_proc)
        } finally {
            DllCall("kernel32\CloseHandle", "Ptr", h_proc, "Int")
        }
    }

    static _OptGet(options, key, default_val) {
        if (options is Map)
            return options.Has(key) ? options[key] : default_val
        if (IsObject(options) && ObjHasOwnProp(options, key))
            return options.%key%
        return default_val
    }

    static _BuildRpcError(err_obj) {
        if (err_obj is Map) {
            code := err_obj.Has("code") ? err_obj["code"] : 0
            msg := err_obj.Has("message") ? String(err_obj["message"]) : "Unknown RPC error"
            detail := Format("JSON-RPC error {}: {}", code, msg)
            if (err_obj.Has("data") && err_obj["data"] != "" && !(err_obj["data"] == JSON.null)) {
                data_val := err_obj["data"]
                data_str := IsObject(data_val) ? JSON.stringify(data_val, 0) : String(data_val)
                detail .= " (" . data_str . ")"
            }
            return Error(detail, -1, String(code))
        }
        return Error("JSON-RPC error: " . String(err_obj), -1)
    }

    static ParseResponse(resp_json, req_id) {
        try {
            resp := JSON.parse(resp_json)
        } catch Error as parse_err {
            throw Error("Failed to parse JSON-RPC response: " . parse_err.Message, -1)
        }

        if !(resp is Map)
            throw Error("JSON-RPC response must be a JSON object", -1)
        if !(resp.Has("jsonrpc") && Type(resp["jsonrpc"]) == "String" && resp["jsonrpc"] == "2.0") {
            ver_desc := !resp.Has("jsonrpc")
                ? "<missing>"
                : (IsObject(resp["jsonrpc"]) ? ("<" . Type(resp["jsonrpc"]) . ">") : String(resp["jsonrpc"]))
            throw Error("Invalid or missing jsonrpc version: " . ver_desc, -1)
        }

        has_id := resp.Has("id")
        resp_id := has_id ? resp["id"] : ""
        id_matches := has_id && (Type(resp_id) == Type(req_id)) && (resp_id == req_id)
        has_err := resp.Has("error") && resp["error"] != "" && !(resp["error"] == JSON.null)
        if (has_err) {
            if (has_id && resp_id != "" && !id_matches)
                throw Error(Format("JSON-RPC error response id mismatch: expected {}, got {}", req_id, IsObject(resp_id) ? ("<" . Type(resp_id) . ">") : String(resp_id)), -1)
            throw this._BuildRpcError(resp["error"])
        }

        if (!id_matches)
            throw Error(Format("JSON-RPC response id mismatch: expected {}, got {}", req_id, has_id ? (IsObject(resp_id) ? ("<" . Type(resp_id) . ">") : String(resp_id)) : "<missing>"), -1)
        if (!resp.Has("result"))
            throw Error("JSON-RPC response missing 'result' field", -1)
        return resp["result"]
    }

    ; -------------------------------------------------------------------------
    ; Lifecycle
    ; -------------------------------------------------------------------------

    __New(exe_path := "", pipe_name := "", options := "") {
        if (IsObject(exe_path)) {
            options := exe_path
            exe_path := UclcRpcClient._OptGet(options, "exe_path", "")
            pipe_name := UclcRpcClient._OptGet(options, "pipe_name", UclcRpcClient._OptGet(options, "pipe_token", ""))
        } else if (IsObject(pipe_name)) {
            options := pipe_name
            pipe_name := UclcRpcClient._OptGet(options, "pipe_name", UclcRpcClient._OptGet(options, "pipe_token", ""))
        }

        if (pipe_name == "") {
            UclcRpcClient._instance_seq += 1
            local self_pid := DllCall("kernel32\GetCurrentProcessId", "UInt")
            local tick := DllCall("kernel32\GetTickCount64", "UInt64")
            pipe_name := Format("uclc-core-{}-{}-{}", self_pid, tick, UclcRpcClient._instance_seq)
        }

        this.pipe_token := UclcRpcClient.ExtractPipeToken(pipe_name)
        this.pipe_path := UclcRpcClient.NormalizePipePath(this.pipe_token)
        this.exe_path := (exe_path != "") ? String(exe_path) : UclcRpcClient.ResolveDefaultExePath()
        this.config_dir := ""
        this.catalog_db := ""
        this.pid := 0
        this._pid_ctime := 0
        this._next_id := 0
        this._last_error := ""

        if (IsObject(options)) {
            cfg_dir := UclcRpcClient._OptGet(options, "config_dir", "")
            this.config_dir := (cfg_dir != "") ? String(cfg_dir) : ""
            cat_db := UclcRpcClient._OptGet(options, "catalog_db", "")
            this.catalog_db := (cat_db != "") ? String(cat_db) : ""
            this.connect_timeout_ms := Integer(UclcRpcClient._OptGet(options, "connect_timeout_ms", this.connect_timeout_ms))
            this.io_timeout_ms := Integer(UclcRpcClient._OptGet(options, "io_timeout_ms", this.io_timeout_ms))
            this.auto_restart := UclcRpcClient._OptGet(options, "auto_restart", this.auto_restart) ? true : false
            this.attach_only := UclcRpcClient._OptGet(options, "attach_only", this.attach_only) ? true : false
            this.max_restart_attempts := Integer(UclcRpcClient._OptGet(options, "max_restart_attempts", this.max_restart_attempts))
        }
    }

    __Delete() {
        try {
            if (this.attach_only) {
                this.pid := 0
                this._pid_ctime := 0
            } else if (this.pid > 0) {
                this.Stop(300)
            }
        } catch Error as del_err {
            this._last_error := del_err.Message
        }
    }

    GetPipeToken() {
        return this.pipe_token
    }

    IsProcessAlive() {
        if (!this.pid || this.pid <= 0)
            return false
        h_proc := DllCall("kernel32\OpenProcess", "UInt", UclcRpcClient.PROCESS_QUERY_LIMITED_INFORMATION, "Int", 0, "UInt", this.pid, "Ptr")
        if (!h_proc)
            return false
        try {
            exit_code := 0
            if !DllCall("kernel32\GetExitCodeProcess", "Ptr", h_proc, "UInt*", &exit_code, "Int")
                return false
            if (exit_code != UclcRpcClient.STILL_ACTIVE)
                return false
            if (this._pid_ctime != 0) {
                ctime := UclcRpcClient._GetHandleCreationTime(h_proc)
                if (ctime != 0 && ctime != this._pid_ctime)
                    return false
            }
            return true
        } finally {
            DllCall("kernel32\CloseHandle", "Ptr", h_proc, "Int")
        }
    }

    Start(timeout_ms := 0) {
        eff_timeout := (timeout_ms > 0) ? Integer(timeout_ms) : Integer(this.connect_timeout_ms)
        if (eff_timeout <= 0)
            eff_timeout := 2500

        if (this.attach_only) {
            if (this._WaitPipeUntilReady(eff_timeout, false)) {
                this.pid := 0
                this._pid_ctime := 0
                try {
                    this._next_id += 1
                    req_id := this._next_id
                    req_obj := Map(
                        "jsonrpc", "2.0",
                        "id", req_id,
                        "method", "sys.info",
                        "params", Map()
                    )
                    req_frame := UclcRpcClient.EncodeFrame(JSON.stringify(req_obj, 0))
                    info := this._CallOnce(req_id, req_frame, Integer(Min(eff_timeout, 1500)))
                    if (info is Map && info.Has("pid")) {
                        probe_pid := Integer(info["pid"])
                        if (probe_pid > 0) {
                            this.pid := probe_pid
                            this._pid_ctime := UclcRpcClient._GetProcessCreationTime(probe_pid)
                        }
                    }
                } catch Error as probe_err {
                    this.pid := 0
                    this._pid_ctime := 0
                }
                this._last_error := ""
                return true
            }
            this._last_error := Format("Existing pipe '{}' did not become ready within {}ms (attach_only)", this.pipe_path, eff_timeout)
            throw UclcRpcTransportError(this._last_error)
        }

        if (this.IsProcessAlive()) {
            if (this._WaitPipeUntilReady(eff_timeout, false)) {
                this._last_error := ""
                return true
            }
            this._last_error := Format("Existing core process (pid={}) pipe '{}' did not become ready within {}ms", this.pid, this.pipe_path, eff_timeout)
            throw UclcRpcTransportError(this._last_error)
        }

        this.pid := 0
        this._pid_ctime := 0

        if (this.exe_path == "" || !FileExist(this.exe_path)) {
            this._last_error := "Core executable not found: " . this.exe_path
            throw Error(this._last_error, -1)
        }

        parent_pid := DllCall("kernel32\GetCurrentProcessId", "UInt")
        cmd := Format('"{1}" --pipe "{2}" --parent-pid {3}', this.exe_path, this.pipe_token, parent_pid)
        if (this.config_dir != "") {
            if (InStr(this.config_dir, '"') || InStr(this.config_dir, "`n") || InStr(this.config_dir, "`r"))
                throw ValueError("Invalid config_dir path: contains illegal quote or newline", -1)
            escaped_cfg_dir := RegExReplace(this.config_dir, "(\\+)$", "$1$1")
            cmd .= Format(' --config-dir "{1}"', escaped_cfg_dir)
        }
        if (this.catalog_db != "") {
            if (InStr(this.catalog_db, '"') || InStr(this.catalog_db, "`n") || InStr(this.catalog_db, "`r"))
                throw ValueError("Invalid catalog_db path: contains illegal quote or newline", -1)
            escaped_cat_db := RegExReplace(this.catalog_db, "(\\+)$", "$1$1")
            cmd .= Format(' --catalog-db "{1}"', escaped_cat_db)
        }
        SplitPath(this.exe_path, , &work_dir)

        spawned_pid := 0
        try {
            Run(cmd, work_dir != "" ? work_dir : A_WorkingDir, "Hide", &spawned_pid)
        } catch Error as launch_err {
            this._last_error := Format("Failed to launch core '{}': {}", this.exe_path, launch_err.Message)
            throw Error(this._last_error, -1)
        }

        if (!spawned_pid) {
            this._last_error := "Core launch succeeded without returning a valid PID"
            throw Error(this._last_error, -1)
        }

        this.pid := spawned_pid
        this._pid_ctime := UclcRpcClient._GetProcessCreationTime(spawned_pid)

        ready := false
        try {
            ready := this._WaitPipeUntilReady(eff_timeout, true)
        } catch Error as wait_err {
            this._last_error := wait_err.Message
            throw wait_err
        }

        if (!ready) {
            this._TerminatePid(spawned_pid)
            this.pid := 0
            this._pid_ctime := 0
            this._last_error := Format("Timed out after {}ms waiting for pipe '{}' (pid={})", eff_timeout, this.pipe_path, spawned_pid)
            throw UclcRpcTransportError(this._last_error, UclcRpcClient.ERROR_SEM_TIMEOUT)
        }

        this._last_error := ""
        return true
    }

    Stop(graceful_timeout_ms := 500) {
        if (this.attach_only) {
            this.pid := 0
            this._pid_ctime := 0
            return true
        }

        if (!this.IsProcessAlive()) {
            this.pid := 0
            this._pid_ctime := 0
            return true
        }

        target_pid := this.pid
        wait_ms := (graceful_timeout_ms > 0) ? Integer(graceful_timeout_ms) : 0
        if (wait_ms > 0) {
            try {
                this.Call("sys.shutdown", Map(), Min(wait_ms, 500))
            } catch Error as stop_err {
                this._last_error := stop_err.Message
            }
            if (this._WaitProcessExit(target_pid, wait_ms)) {
                this.pid := 0
                this._pid_ctime := 0
                return true
            }
        }

        this._TerminatePid(target_pid)
        this._WaitProcessExit(target_pid, 1000)
        this.pid := 0
        this._pid_ctime := 0
        return true
    }

    ; -------------------------------------------------------------------------
    ; RPC methods
    ; -------------------------------------------------------------------------

    Call(method, params := "", timeout_ms := 0) {
        if !(method is String) || method == ""
            throw ValueError("RPC method must be a non-empty String", -1)

        if (IsObject(params)) {
            pt := Type(params)
            if (pt != "Map" && pt != "Object" && pt != "Array")
                throw ValueError("RPC params must be a Map, Object, Array, or empty", -1)
            eff_params := params
        } else if (params == "") {
            eff_params := Map()
        } else {
            throw ValueError("RPC params must be a Map, Object, Array, or empty", -1)
        }

        eff_timeout := (timeout_ms > 0) ? Integer(timeout_ms) : Integer(this.io_timeout_ms)
        if (eff_timeout <= 0)
            eff_timeout := 3000

        allow_restart := this.auto_restart && !this.attach_only && (method != "sys.shutdown")
        max_retries := allow_restart ? Max(0, Integer(this.max_restart_attempts)) : 0

        if (!this.IsProcessAlive()) {
            if (allow_restart) {
                this.Start()
            } else if (this.pid > 0) {
                this.pid := 0
                this._pid_ctime := 0
                this._last_error := "Core process is not running"
                throw UclcRpcTransportError(this._last_error)
            }
        }

        attempt := 0
        while (attempt <= max_retries) {
            this._next_id += 1
            req_id := this._next_id
            req_obj := Map(
                "jsonrpc", "2.0",
                "id", req_id,
                "method", method,
                "params", eff_params
            )
            req_json := JSON.stringify(req_obj, 0)
            req_frame := UclcRpcClient.EncodeFrame(req_json)

            try {
                res := this._CallOnce(req_id, req_frame, eff_timeout)
                this._last_error := ""
                return res
            } catch Error as call_err {
                this._last_error := call_err.Message
                if (allow_restart && (call_err is UclcRpcTransportError) && attempt < max_retries) {
                    attempt += 1
                    this.Stop(200)
                    this.Start()
                    continue
                }
                throw call_err
            }
        }

        throw UclcRpcTransportError("RPC call failed after restart retries: " . this._last_error)
    }

    Ping(timeout_ms := 0) {
        return this.Call("sys.ping", Map(), timeout_ms)
    }

    GetInfo(timeout_ms := 0) {
        return this.Call("sys.info", Map(), timeout_ms)
    }

    Shutdown(timeout_ms := 0, wait_exit_ms := 2000) {
        target_pid := this.pid
        res := this.Call("sys.shutdown", Map(), timeout_ms)
        if (target_pid > 0 && wait_exit_ms > 0) {
            if (this._WaitProcessExit(target_pid, Integer(wait_exit_ms))) {
                this.pid := 0
                this._pid_ctime := 0
            }
        }
        return res
    }

    ConfigGet(timeout_ms := 0) {
        return this.Call("config.get", "", timeout_ms)
    }

    ConfigPatch(sync_patch := "", local_patch := "", timeout_ms := 0, replace_sections := "") {
        params := Map()
        if (IsObject(sync_patch) || sync_patch != "")
            params["sync"] := sync_patch
        if (IsObject(local_patch) || local_patch != "")
            params["local"] := local_patch
        if (IsObject(replace_sections) && replace_sections.Length > 0)
            params["replace"] := replace_sections
        return this.Call("config.patch", params, timeout_ms)
    }

    ConfigGetUpdaterState(timeout_ms := 0) {
        return this.Call("config.get_updater_state", "", timeout_ms)
    }

    ConfigSetUpdaterState(key, value := "", timeout_ms := 0) {
        return this.Call("config.set_updater_state", Map("key", String(key), "value", String(value)), timeout_ms)
    }

    CommandsGet(timeout_ms := 0) {
        return this.Call("commands.get", "", timeout_ms)
    }

    CommandsSave(commands_map, timeout_ms := 0) {
        return this.Call("commands.save", Map("commands", commands_map), timeout_ms)
    }

    ; -------------------------------------------------------------------------
    ; Internal Named Pipe transport (overlapped I/O with strict deadlines)
    ; -------------------------------------------------------------------------

    _WaitPipeUntilReady(timeout_ms, fail_fast_on_exit) {
        deadline := DllCall("kernel32\GetTickCount64", "UInt64") + timeout_ms
        loop {
            now := DllCall("kernel32\GetTickCount64", "UInt64")
            if (now >= deadline)
                return false
            slice := Integer(Min(100, deadline - now))
            if (slice < 1)
                slice := 1

            if DllCall("kernel32\WaitNamedPipeW", "Str", this.pipe_path, "UInt", slice, "Int")
                return true

            err := A_LastError
            if (fail_fast_on_exit && !this.IsProcessAlive()) {
                dead_pid := this.pid
                this.pid := 0
                this._pid_ctime := 0
                throw UclcRpcTransportError(Format("Core process (pid={}) exited before pipe '{}' became ready (err={})", dead_pid, this.pipe_path, err), err)
            }

            if (err != UclcRpcClient.ERROR_SEM_TIMEOUT) {
                now2 := DllCall("kernel32\GetTickCount64", "UInt64")
                if (now2 >= deadline)
                    return false
                Sleep(Integer(Min(15, Max(1, deadline - now2))))
            }
        }
    }

    _CallOnce(req_id, req_frame, timeout_ms) {
        deadline := DllCall("kernel32\GetTickCount64", "UInt64") + timeout_ms
        h_pipe := this._OpenPipe(deadline)
        h_event := 0
        try {
            h_event := DllCall("kernel32\CreateEventW", "Ptr", 0, "Int", 1, "Int", 0, "Ptr", 0, "Ptr")
            if (!h_event)
                throw UclcRpcTransportError("CreateEventW failed (err=" . A_LastError . ")", A_LastError)

            this._WriteAll(h_pipe, h_event, req_frame, req_frame.Size, deadline)

            hdr_buf := Buffer(4, 0)
            this._ReadExact(h_pipe, h_event, hdr_buf, 4, deadline)
            resp_len := UclcRpcClient.DecodeLengthPrefix(hdr_buf)
            if (resp_len <= 0 || resp_len > UclcRpcClient.MAX_FRAME_BYTES)
                throw UclcRpcTransportError(Format("Invalid response frame length: {} (max={})", resp_len, UclcRpcClient.MAX_FRAME_BYTES))

            payload_buf := Buffer(resp_len, 0)
            this._ReadExact(h_pipe, h_event, payload_buf, resp_len, deadline)
            resp_json := StrGet(payload_buf, resp_len, "UTF-8")
        } finally {
            if (h_event)
                DllCall("kernel32\CloseHandle", "Ptr", h_event, "Int")
            if (h_pipe != UclcRpcClient.INVALID_HANDLE_VALUE && h_pipe != 0)
                DllCall("kernel32\CloseHandle", "Ptr", h_pipe, "Int")
        }

        return UclcRpcClient.ParseResponse(resp_json, req_id)
    }

    _OpenPipe(deadline) {
        loop {
            h := DllCall("kernel32\CreateFileW"
                , "Str", this.pipe_path
                , "UInt", UclcRpcClient.GENERIC_READ | UclcRpcClient.GENERIC_WRITE
                , "UInt", 0
                , "Ptr", 0
                , "UInt", UclcRpcClient.OPEN_EXISTING
                , "UInt", UclcRpcClient.FILE_FLAG_OVERLAPPED
                , "Ptr", 0
                , "Ptr")
            if (h != UclcRpcClient.INVALID_HANDLE_VALUE && h != 0)
                return h

            err := A_LastError
            now := DllCall("kernel32\GetTickCount64", "UInt64")
            if (now >= deadline)
                throw UclcRpcTransportError(Format("Timed out connecting to pipe '{}' (err={})", this.pipe_path, err), err)

            if (err == UclcRpcClient.ERROR_PIPE_BUSY) {
                wait_ms := Integer(Min(250, Max(1, deadline - now)))
                DllCall("kernel32\WaitNamedPipeW", "Str", this.pipe_path, "UInt", wait_ms, "Int")
                continue
            }

            if (err == UclcRpcClient.ERROR_FILE_NOT_FOUND) {
                if (!this.IsProcessAlive())
                    throw UclcRpcTransportError(Format("Pipe '{}' not found (err={})", this.pipe_path, err), err)
                Sleep(Integer(Min(15, Max(1, deadline - now))))
                continue
            }

            throw UclcRpcTransportError(Format("CreateFileW failed on '{}' (err={})", this.pipe_path, err), err)
        }
    }

    _WriteAll(h_pipe, h_event, buf, total_bytes, deadline) {
        ov := Buffer(3 * A_PtrSize + 8, 0)
        offset := 0
        while (offset < total_bytes) {
            now := DllCall("kernel32\GetTickCount64", "UInt64")
            if (now >= deadline)
                throw UclcRpcTransportError("Timed out writing to pipe '" . this.pipe_path . "'", UclcRpcClient.ERROR_SEM_TIMEOUT)
            remaining_ms := Integer(Max(1, deadline - now))

            NumPut("Ptr", 0, "Ptr", 0, "UInt", 0, "UInt", 0, "Ptr", h_event, ov, 0)
            DllCall("kernel32\ResetEvent", "Ptr", h_event, "Int")

            chunk_bytes := total_bytes - offset
            ok := DllCall("kernel32\WriteFile"
                , "Ptr", h_pipe
                , "Ptr", buf.Ptr + offset
                , "UInt", chunk_bytes
                , "Ptr", 0
                , "Ptr", ov.Ptr
                , "Int")
            transferred := 0
            if (ok) {
                if !DllCall("kernel32\GetOverlappedResult", "Ptr", h_pipe, "Ptr", ov.Ptr, "UInt*", &transferred, "Int", 1, "Int") {
                    err := A_LastError
                    throw UclcRpcTransportError(Format("GetOverlappedResult failed after WriteFile (err={})", err), err)
                }
            } else {
                err := A_LastError
                if (err != UclcRpcClient.ERROR_IO_PENDING)
                    throw UclcRpcTransportError(Format("WriteFile failed on '{}' (err={})", this.pipe_path, err), err)

                wait_rc := DllCall("kernel32\WaitForSingleObject", "Ptr", h_event, "UInt", remaining_ms, "UInt")
                if (wait_rc != UclcRpcClient.WAIT_OBJECT_0) {
                    this._CancelOverlapped(h_pipe, ov)
                    throw UclcRpcTransportError(Format("WriteFile timed out on '{}' (wait_rc={})", this.pipe_path, wait_rc), UclcRpcClient.ERROR_SEM_TIMEOUT)
                }
                if !DllCall("kernel32\GetOverlappedResult", "Ptr", h_pipe, "Ptr", ov.Ptr, "UInt*", &transferred, "Int", 1, "Int") {
                    err2 := A_LastError
                    throw UclcRpcTransportError(Format("WriteFile completion failed on '{}' (err={})", this.pipe_path, err2), err2)
                }
            }

            if (transferred == 0)
                throw UclcRpcTransportError("WriteFile transferred 0 bytes on '" . this.pipe_path . "'")
            offset += transferred
        }
    }

    _ReadExact(h_pipe, h_event, buf, total_bytes, deadline) {
        ov := Buffer(3 * A_PtrSize + 8, 0)
        offset := 0
        while (offset < total_bytes) {
            now := DllCall("kernel32\GetTickCount64", "UInt64")
            if (now >= deadline)
                throw UclcRpcTransportError("Timed out reading from pipe '" . this.pipe_path . "'", UclcRpcClient.ERROR_SEM_TIMEOUT)
            remaining_ms := Integer(Max(1, deadline - now))

            NumPut("Ptr", 0, "Ptr", 0, "UInt", 0, "UInt", 0, "Ptr", h_event, ov, 0)
            DllCall("kernel32\ResetEvent", "Ptr", h_event, "Int")

            chunk_bytes := total_bytes - offset
            ok := DllCall("kernel32\ReadFile"
                , "Ptr", h_pipe
                , "Ptr", buf.Ptr + offset
                , "UInt", chunk_bytes
                , "Ptr", 0
                , "Ptr", ov.Ptr
                , "Int")
            transferred := 0
            if (ok) {
                if !DllCall("kernel32\GetOverlappedResult", "Ptr", h_pipe, "Ptr", ov.Ptr, "UInt*", &transferred, "Int", 1, "Int") {
                    err := A_LastError
                    if (err != UclcRpcClient.ERROR_MORE_DATA || transferred == 0)
                        throw UclcRpcTransportError(Format("GetOverlappedResult failed after ReadFile (err={})", err), err)
                }
            } else {
                err := A_LastError
                if (err == UclcRpcClient.ERROR_MORE_DATA) {
                    DllCall("kernel32\GetOverlappedResult", "Ptr", h_pipe, "Ptr", ov.Ptr, "UInt*", &transferred, "Int", 0, "Int")
                    if (transferred == 0)
                        transferred := NumGet(ov, A_PtrSize, "UPtr")
                } else if (err == UclcRpcClient.ERROR_IO_PENDING) {
                    wait_rc := DllCall("kernel32\WaitForSingleObject", "Ptr", h_event, "UInt", remaining_ms, "UInt")
                    if (wait_rc != UclcRpcClient.WAIT_OBJECT_0) {
                        this._CancelOverlapped(h_pipe, ov)
                        throw UclcRpcTransportError(Format("ReadFile timed out on '{}' (wait_rc={})", this.pipe_path, wait_rc), UclcRpcClient.ERROR_SEM_TIMEOUT)
                    }
                    if !DllCall("kernel32\GetOverlappedResult", "Ptr", h_pipe, "Ptr", ov.Ptr, "UInt*", &transferred, "Int", 1, "Int") {
                        err2 := A_LastError
                        if (err2 != UclcRpcClient.ERROR_MORE_DATA || transferred == 0)
                            throw UclcRpcTransportError(Format("ReadFile completion failed on '{}' (err={})", this.pipe_path, err2), err2)
                    }
                } else {
                    throw UclcRpcTransportError(Format("ReadFile failed on '{}' (err={})", this.pipe_path, err), err)
                }
            }

            if (transferred == 0)
                throw UclcRpcTransportError("Unexpected EOF reading from pipe '" . this.pipe_path . "'", UclcRpcClient.ERROR_BROKEN_PIPE)
            offset += transferred
        }
    }

    _CancelOverlapped(h_pipe, ov) {
        DllCall("kernel32\CancelIoEx", "Ptr", h_pipe, "Ptr", ov.Ptr, "Int")
        discard := 0
        DllCall("kernel32\GetOverlappedResult", "Ptr", h_pipe, "Ptr", ov.Ptr, "UInt*", &discard, "Int", 1, "Int")
    }

    _WaitProcessExit(target_pid, timeout_ms) {
        if (!target_pid || target_pid <= 0)
            return true
        h_proc := DllCall("kernel32\OpenProcess", "UInt", UclcRpcClient.SYNCHRONIZE | UclcRpcClient.PROCESS_QUERY_LIMITED_INFORMATION, "Int", 0, "UInt", target_pid, "Ptr")
        if (!h_proc)
            return true
        try {
            if (this._pid_ctime != 0) {
                ctime := UclcRpcClient._GetHandleCreationTime(h_proc)
                if (ctime != 0 && ctime != this._pid_ctime)
                    return true
            }
            wait_rc := DllCall("kernel32\WaitForSingleObject", "Ptr", h_proc, "UInt", Max(0, Integer(timeout_ms)), "UInt")
            return (wait_rc == UclcRpcClient.WAIT_OBJECT_0)
        } finally {
            DllCall("kernel32\CloseHandle", "Ptr", h_proc, "Int")
        }
    }

    _TerminatePid(target_pid) {
        if (!target_pid || target_pid <= 0)
            return
        h_proc := DllCall("kernel32\OpenProcess", "UInt", UclcRpcClient.PROCESS_TERMINATE | UclcRpcClient.PROCESS_QUERY_LIMITED_INFORMATION, "Int", 0, "UInt", target_pid, "Ptr")
        if (!h_proc)
            return
        try {
            if (this._pid_ctime != 0) {
                ctime := UclcRpcClient._GetHandleCreationTime(h_proc)
                if (ctime != 0 && ctime != this._pid_ctime)
                    return
            }
            DllCall("kernel32\TerminateProcess", "Ptr", h_proc, "UInt", 1, "Int")
        } finally {
            DllCall("kernel32\CloseHandle", "Ptr", h_proc, "Int")
        }
    }
}
