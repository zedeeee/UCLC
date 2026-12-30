#Requires AutoHotkey v2.0
#Include "CoreBridge.ahk"

; EdgeAdvisorClient: thin AHK v2 facade over uclc-core.exe JSON-RPC 2.0
; domain: edge.*.
; Zero GUI / zero MsgBox; every call returns a structured fail-safe result:
;   { ok, fallback, data, error }

class EdgeAdvisorClient {
    _transport := ""
    _last_error := ""

    __New(transport) {
        this._transport := transport
        this._last_error := ""
    }

    _ResolveClient() {
        t := this._transport
        if !IsObject(t)
            return ""
        if (HasMethod(t, "IsAvailable") && HasProp(t, "_client")) {
            try {
                if !t.IsAvailable()
                    return ""
            } catch Error as e {
                this._last_error := e.Message
                return ""
            }
            client := t._client
            if (IsObject(client) && HasMethod(client, "Call"))
                return client
            return ""
        }
        if HasMethod(t, "Call")
            return t
        return ""
    }

    _Invoke(method, params := "") {
        client := this._ResolveClient()
        if !IsObject(client) || !HasMethod(client, "Call") {
            this._last_error := "transport unavailable"
            return { ok: false, fallback: true, data: "", error: "transport unavailable" }
        }
        try {
            res := client.Call(method, params)
            this._last_error := ""
            return { ok: true, fallback: false, data: res, error: "" }
        } catch Error as e {
            this._last_error := e.Message
            return { ok: false, fallback: true, data: "", error: e.Message }
        }
    }

    GetLastError() => this._last_error

    IsAvailable() => IsObject(this._ResolveClient())

    static _JsonBool(flag) {
        if IsObject(flag) {
            if (flag == JSON.true)
                return JSON.true
            if (flag == JSON.false)
                return JSON.false
        }
        return flag ? JSON.true : JSON.false
    }

    static _ToMap(value) {
        out := Map()
        if (value is Map) {
            for k, v in value
                out[k] := v
            return out
        }
        if (IsObject(value) && Type(value) == "Object") {
            for k, v in value.OwnProps()
                out[k] := v
        }
        return out
    }

    ; -------------------------------------------------------------------------
    ; edge.*
    ; -------------------------------------------------------------------------

    Snapshot(hwnd, allow_dialog_mode := false, prev_raw_dn_sig := "") {
        p := Map(
            "hwnd", Integer(hwnd),
            "allow_dialog_mode", EdgeAdvisorClient._JsonBool(allow_dialog_mode)
        )
        if (prev_raw_dn_sig != "")
            p["prev_raw_dn_sig"] := String(prev_raw_dn_sig)
        return this._Invoke("edge.snapshot", p)
    }

    Match(hwnd, mode, apply := true, append := false, config := "") {
        p := Map(
            "hwnd", Integer(hwnd),
            "mode", String(mode),
            "apply", EdgeAdvisorClient._JsonBool(apply),
            "append", EdgeAdvisorClient._JsonBool(append)
        )
        if IsObject(config) {
            cfg_map := EdgeAdvisorClient._ToMap(config)
            for key in ["keep_unknown_sharp", "filter_tangent"] {
                if (cfg_map.Has(key))
                    cfg_map[key] := EdgeAdvisorClient._JsonBool(cfg_map[key])
            }
            p["config"] := cfg_map
        }
        return this._Invoke("edge.match", p)
    }

    SliceLoop(hwnd, count_a, count_b, apply := true, append := false) {
        p := Map(
            "hwnd", Integer(hwnd),
            "count_a", Integer(count_a),
            "count_b", Integer(count_b),
            "apply", EdgeAdvisorClient._JsonBool(apply),
            "append", EdgeAdvisorClient._JsonBool(append)
        )
        return this._Invoke("edge.slice_loop", p)
    }

    TriggerCommand(hwnd, cmd_kind) {
        p := Map(
            "hwnd", Integer(hwnd),
            "cmd_kind", String(cmd_kind)
        )
        return this._Invoke("edge.trigger_command", p)
    }

    DialogActive(hwnd) {
        p := Map("hwnd", Integer(hwnd))
        return this._Invoke("edge.dialog_active", p)
    }

    CacheClear(hwnd := 0, inst_key := "") {
        p := Map()
        if (hwnd)
            p["hwnd"] := Integer(hwnd)
        if (inst_key != "")
            p["inst_key"] := String(inst_key)
        return this._Invoke("edge.cache_clear", p)
    }

    CacheEvictDead(alive_keys := "") {
        p := Map()
        if (alive_keys is Array) {
            arr := []
            for k in alive_keys
                arr.Push(String(k))
            p["alive_keys"] := arr
        } else if (alive_keys is Map) {
            arr := []
            for k, _ in alive_keys
                arr.Push(String(k))
            p["alive_keys"] := arr
        }
        return this._Invoke("edge.cache_evict_dead", p)
    }

    Status() {
        return this._Invoke("edge.status", Map())
    }
}
