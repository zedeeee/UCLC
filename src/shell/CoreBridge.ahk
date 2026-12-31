#Requires AutoHotkey v2.0
#Include "RpcClient.ahk"

; Managed lifecycle & graceful-degradation facade around UclcRpcClient for AHK shell modules.
; Zero GUI / zero popups; all RPC failures surface as structured fallback results.

class UclcCoreBridge {
    _client := ""
    _available := false
    _last_error := ""
    _opts := ""
    _client_factory := ""

    __New(opts := "") {
        this._client := ""
        this._available := false
        this._last_error := ""
        this._opts := UclcCoreBridge._NormalizeOpts(opts)
        this._client_factory := this._opts.Has("client_factory") ? this._opts["client_factory"] : ""
    }

    static _NormalizeOpts(opts) {
        norm := Map()
        if !IsObject(opts)
            return norm
        keys := ["exe_path", "pipe_name", "pipe_token", "config_dir", "catalog_db", "enable_default_config", "connect_timeout_ms", "io_timeout_ms", "auto_restart", "attach_only", "max_restart_attempts", "client_factory"]
        for key in keys {
            if (opts is Map) {
                if (opts.Has(key))
                    norm[key] := opts[key]
            } else if (ObjHasOwnProp(opts, key)) {
                norm[key] := opts.%key%
            }
        }
        if (norm.Has("pipe_token") && (!norm.Has("pipe_name") || norm["pipe_name"] == ""))
            norm["pipe_name"] := norm["pipe_token"]
        return norm
    }

    _BuildRealClientOpts() {
        eff := Map()
        for key in ["pipe_name", "connect_timeout_ms", "io_timeout_ms", "auto_restart", "attach_only", "max_restart_attempts"] {
            if (this._opts.Has(key))
                eff[key] := this._opts[key]
        }
        exe_path := this._opts.Has("exe_path") ? String(this._opts["exe_path"]) : ""
        if (exe_path == "")
            exe_path := UclcRpcClient.ResolveDefaultExePath()
        eff["exe_path"] := exe_path

        cfg_dir := this._opts.Has("config_dir") ? String(this._opts["config_dir"]) : ""
        if (cfg_dir == "") {
            enable_default := this._opts.Has("enable_default_config") ? this._opts["enable_default_config"] : false
            if (enable_default)
                cfg_dir := A_AppData . "\UCLC"
        }
        if (cfg_dir != "")
            eff["config_dir"] := cfg_dir
        if (this._opts.Has("catalog_db") && String(this._opts["catalog_db"]) != "")
            eff["catalog_db"] := String(this._opts["catalog_db"])
        return eff
    }

    Start() {
        if (this.IsAvailable())
            return true
        if (IsObject(this._client))
            this.Shutdown()

        client := ""
        try {
            if (IsObject(this._client_factory) || this._client_factory != "") {
                factory := this._client_factory
                client := factory(this._opts)
                if !IsObject(client)
                    throw Error("client_factory did not return a client object", -1)
            } else {
                eff_opts := this._BuildRealClientOpts()
                attach_only := eff_opts.Has("attach_only") ? (eff_opts["attach_only"] ? true : false) : false
                if (!attach_only) {
                    exe_path := eff_opts.Has("exe_path") ? eff_opts["exe_path"] : ""
                    if (exe_path == "" || !FileExist(exe_path)) {
                        this._available := false
                        this._last_error := "uclc-core.exe not found: " . exe_path
                        this._client := ""
                        this._Log("start failed: " . this._last_error)
                        return false
                    }
                }
                client := UclcRpcClient(eff_opts)
            }

            if (!client.Start()) {
                err_msg := UclcCoreBridge._ClientLastError(client)
                if (err_msg == "")
                    err_msg := "Core client failed to start"
                throw Error(err_msg, -1)
            }

            if HasMethod(client, "Ping") {
                ping_res := client.Ping()
                if (!ping_res)
                    throw Error("Core ping failed", -1)
                if (ping_res is Map && ping_res.Has("pong") && !ping_res["pong"])
                    throw Error("Core ping returned pong=false", -1)
            }

            this._client := client
            this._available := true
            this._last_error := ""
            this._Log("started")
            return true
        } catch Error as e {
            if (IsObject(client) && HasMethod(client, "Stop")) {
                try {
                    client.Stop()
                } catch Error as stop_err {
                    this._Log("stop after failed start failed: " . stop_err.Message)
                }
            }
            this._client := ""
            this._available := false
            this._last_error := e.Message
            this._Log("start failed: " . e.Message)
            return false
        }
    }

    IsAvailable() {
        return this._available && IsObject(this._client)
    }

    GetLastError() {
        return this._last_error
    }

    GetPipeToken() {
        if (IsObject(this._client) && HasMethod(this._client, "GetPipeToken"))
            return this._client.GetPipeToken()
        if (this._opts.Has("pipe_name"))
            return String(this._opts["pipe_name"])
        return ""
    }

    GetStatus() {
        pid := 0
        if (IsObject(this._client) && HasProp(this._client, "pid"))
            pid := this._client.pid
        return { available: this.IsAvailable(), pid: pid, last_error: this._last_error }
    }

    Shutdown() {
        client := this._client
        this._client := ""
        this._available := false
        if (IsObject(client) && HasMethod(client, "Stop")) {
            try {
                client.Stop()
            } catch Error as e {
                this._last_error := e.Message
                this._Log("shutdown stop failed: " . e.Message)
            }
        }
        return true
    }

    __Delete() {
        this.Shutdown()
    }

    GetUpdaterState(key, default_val := "") {
        if !this.IsAvailable()
            return { ok: false, fallback: true, value: default_val, error: this._last_error }
        try {
            res := this._client.ConfigGetUpdaterState()
            val := default_val
            if (res is Map && res.Has("updater_state") && res["updater_state"] is Map) {
                us := res["updater_state"]
                if (us.Has(key) && String(us[key]) != "")
                    val := us[key]
            }
            this._last_error := ""
            return { ok: true, fallback: false, value: val, error: "" }
        } catch Error as e {
            this._last_error := e.Message
            this._Log("GetUpdaterState fallback: " . e.Message)
            return { ok: false, fallback: true, value: default_val, error: e.Message }
        }
    }

    SetUpdaterState(key, value := "") {
        if !this.IsAvailable()
            return { ok: false, fallback: true, error: this._last_error }
        try {
            this._client.ConfigSetUpdaterState(key, value)
            this._last_error := ""
            return { ok: true, fallback: false, error: "" }
        } catch Error as e {
            this._last_error := e.Message
            this._Log("SetUpdaterState fallback: " . e.Message)
            return { ok: false, fallback: true, error: e.Message }
        }
    }

    GetConfig() {
        if !this.IsAvailable()
            return { ok: false, fallback: true, data: "", error: this._last_error }
        try {
            data := this._client.ConfigGet()
            this._last_error := ""
            return { ok: true, fallback: false, data: data, error: "" }
        } catch Error as e {
            this._last_error := e.Message
            this._Log("GetConfig fallback: " . e.Message)
            return { ok: false, fallback: true, data: "", error: e.Message }
        }
    }

    PatchConfig(sync_patch := "", local_patch := "", replace_sections := "") {
        if !this.IsAvailable()
            return { ok: false, fallback: true, data: "", error: this._last_error }
        try {
            if (IsObject(replace_sections) && replace_sections.Length > 0)
                data := this._client.ConfigPatch(sync_patch, local_patch, 0, replace_sections)
            else
                data := this._client.ConfigPatch(sync_patch, local_patch)
            this._last_error := ""
            return { ok: true, fallback: false, data: data, error: "" }
        } catch Error as e {
            this._last_error := e.Message
            this._Log("PatchConfig fallback: " . e.Message)
            return { ok: false, fallback: true, data: "", error: e.Message }
        }
    }

    GetCommands() {
        if !this.IsAvailable()
            return { ok: false, fallback: true, data: "", error: this._last_error }
        try {
            data := this._client.CommandsGet()
            this._last_error := ""
            return { ok: true, fallback: false, data: data, error: "" }
        } catch Error as e {
            this._last_error := e.Message
            this._Log("GetCommands fallback: " . e.Message)
            return { ok: false, fallback: true, data: "", error: e.Message }
        }
    }

    SaveCommands(commands_map) {
        if !this.IsAvailable()
            return { ok: false, fallback: true, data: "", error: this._last_error }
        try {
            data := this._client.CommandsSave(commands_map)
            this._last_error := ""
            return { ok: true, fallback: false, data: data, error: "" }
        } catch Error as e {
            this._last_error := e.Message
            this._Log("SaveCommands fallback: " . e.Message)
            return { ok: false, fallback: true, data: "", error: e.Message }
        }
    }

    static _ClientLastError(client) {
        if (IsObject(client) && HasProp(client, "_last_error")) {
            try {
                return String(client._last_error)
            } catch Error as prop_err {
                return prop_err.Message
            }
        }
        return ""
    }

    _Log(details) {
        if (!IsSet(EventFlightRecorder))
            return
        try {
            EventFlightRecorder.log("CORE_BRIDGE", String(details))
        } catch Error as log_err {
            if (log_err.Message == "")
                return
        }
    }
}
