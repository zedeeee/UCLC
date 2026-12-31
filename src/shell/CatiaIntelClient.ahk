#Requires AutoHotkey v2.0
#Include "CoreBridge.ahk"

; CatiaIntelClient: thin AHK v2 facade over uclc-core.exe JSON-RPC 2.0
; domains: catalog.*, toolbar.*, capture.*, catia.*.
; Zero GUI / zero MsgBox; every call returns a structured fail-safe result:
;   { ok, fallback, data, error }

class CatiaIntelClient {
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

    _Invoke(method, params := "", timeout_ms := 0) {
        client := this._ResolveClient()
        if !IsObject(client) || !HasMethod(client, "Call") {
            this._last_error := "transport unavailable"
            return { ok: false, fallback: true, data: "", error: "transport unavailable" }
        }
        try {
            if (timeout_ms > 0) {
                fn := client.GetMethod("Call")
                if (fn.IsVariadic || fn.MaxParams >= 4)
                    res := client.Call(method, params, timeout_ms)
                else
                    res := client.Call(method, params)
            } else {
                res := client.Call(method, params)
            }
            this._last_error := ""
            return { ok: true, fallback: false, data: res, error: "" }
        } catch Error as e {
            this._last_error := e.Message
            return { ok: false, fallback: true, data: "", error: e.Message }
        }
    }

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
    ; catalog.*
    ; -------------------------------------------------------------------------

    CatalogStatus() {
        return this._Invoke("catalog.status", Map())
    }

    static _NormalizeCatalogScanParams(opts) {
        p := CatiaIntelClient._ToMap(opts)
        for key in ["full_rebuild", "scan_dlls", "auto_discover"] {
            if (p.Has(key))
                p[key] := CatiaIntelClient._JsonBool(p[key])
        }
        return p
    }

    CatalogScan(opts := "", timeout_ms := 60000) {
        return this._Invoke("catalog.scan", CatiaIntelClient._NormalizeCatalogScanParams(opts), timeout_ms)
    }

    CatalogScanStart(opts := "", timeout_ms := 5000) {
        return this._Invoke("catalog.scan_start", CatiaIntelClient._NormalizeCatalogScanParams(opts), timeout_ms)
    }

    CatalogScanStatus(timeout_ms := 3000) {
        return this._Invoke("catalog.scan_status", Map(), timeout_ms)
    }

    CatalogSearch(query, workbench_id := "", limit := 20) {
        p := Map("query", String(query), "limit", Integer(limit))
        if (workbench_id != "")
            p["workbench_id"] := String(workbench_id)
        return this._Invoke("catalog.search", p)
    }

    CatalogList(workbench_id := "", limit := 500, offset := 0) {
        p := Map("limit", Integer(limit), "offset", Integer(offset))
        if (workbench_id != "")
            p["workbench_id"] := String(workbench_id)
        return this._Invoke("catalog.list", p)
    }

    CatalogGet(header_id) {
        return this._Invoke("catalog.get", Map("header_id", String(header_id)))
    }

    CatalogShortcuts(source := "all", limit := 500, offset := 0) {
        p := Map("source", String(source), "limit", Integer(limit), "offset", Integer(offset))
        return this._Invoke("catalog.shortcuts", p)
    }

    ; -------------------------------------------------------------------------
    ; toolbar.*
    ; -------------------------------------------------------------------------

    ToolbarProbeWindow(hwnd, include_l2_pixels := true, diff_with_last := false, max_controls := 512) {
        p := Map(
            "hwnd", Integer(hwnd),
            "include_l2_pixels", CatiaIntelClient._JsonBool(include_l2_pixels),
            "diff_with_last", CatiaIntelClient._JsonBool(diff_with_last),
            "max_controls", Integer(max_controls)
        )
        return this._Invoke("toolbar.probe_window", p)
    }

    ToolbarDiff(before_buttons, after_buttons) {
        p := Map(
            "before", this._BuildSnapshot(before_buttons),
            "after", this._BuildSnapshot(after_buttons)
        )
        return this._Invoke("toolbar.diff", p)
    }

    ToolbarClearCache(hwnd := 0) {
        p := Map()
        if (hwnd)
            p["hwnd"] := Integer(hwnd)
        return this._Invoke("toolbar.clear_cache", p)
    }

    _BuildSnapshot(value) {
        buttons := ""
        if (value is Array) {
            buttons := value
        } else if (value is Map) {
            if (value.Has("buttons"))
                buttons := value["buttons"]
            else
                buttons := [value]
        } else if (IsObject(value) && Type(value) == "Object") {
            if (ObjHasOwnProp(value, "buttons"))
                buttons := value.buttons
        }
        out_buttons := []
        if (buttons is Array) {
            for b in buttons
                out_buttons.Push(this._NormalizeButton(b))
        }
        return Map("buttons", out_buttons)
    }

    _NormalizeButton(button) {
        if !(button is Map) {
            if !IsObject(button)
                return button
            button := CatiaIntelClient._ToMap(button)
        }
        out := Map()
        for k, v in button
            out[k] := v
        for key in ["is_owner_draw", "l1_pressed", "l2_msaa_checked", "l2_pixel_active", "active"] {
            if (out.Has(key))
                out[key] := CatiaIntelClient._JsonBool(out[key])
        }
        return out
    }

    ; -------------------------------------------------------------------------
    ; capture.*
    ; -------------------------------------------------------------------------

    CaptureStart() {
        return this._Invoke("capture.start", Map())
    }

    CaptureStop() {
        return this._Invoke("capture.stop", Map())
    }

    CaptureClear() {
        return this._Invoke("capture.clear", Map())
    }

    CaptureStatus() {
        return this._Invoke("capture.status", Map())
    }

    CaptureIngestSignal(sig_map) {
        p := CatiaIntelClient._ToMap(sig_map)
        if (p.Has("is_catia_window"))
            p["is_catia_window"] := CatiaIntelClient._JsonBool(p["is_catia_window"])
        return this._Invoke("capture.ingest_signal", p)
    }

    CaptureFlush(now_ms := 0) {
        p := Map()
        if (now_ms)
            p["now_ms"] := Integer(now_ms)
        return this._Invoke("capture.flush", p)
    }

    CapturePoll(since_seq := 0, limit := 64, now_ms := 0) {
        p := Map("since_seq", Integer(since_seq), "limit", Integer(limit))
        if (now_ms)
            p["now_ms"] := Integer(now_ms)
        return this._Invoke("capture.poll", p)
    }

    ; -------------------------------------------------------------------------
    ; catia.*
    ; -------------------------------------------------------------------------

    CatiaConfigure(cfg_map) {
        p := CatiaIntelClient._ToMap(cfg_map)
        if (p.Has("use_com_workbench"))
            p["use_com_workbench"] := CatiaIntelClient._JsonBool(p["use_com_workbench"])
        return this._Invoke("catia.configure", p)
    }

    CatiaStatus() {
        return this._Invoke("catia.status", Map())
    }

    CatiaListInstances() {
        return this._Invoke("catia.list_instances", Map())
    }

    CatiaGetWorkbench(pid := 0, hwnd := 0) {
        p := Map()
        if (pid)
            p["pid"] := Integer(pid)
        if (hwnd)
            p["hwnd"] := Integer(hwnd)
        return this._Invoke("catia.get_workbench", p)
    }

    CatiaStartCommand(header_id, pid := 0, hwnd := 0) {
        p := Map("header_id", String(header_id))
        if (pid)
            p["pid"] := Integer(pid)
        if (hwnd)
            p["hwnd"] := Integer(hwnd)
        return this._Invoke("catia.start_command", p)
    }
}

; CommandCaptureSampler: zero-injection AHK thin-shell sampler.
; Never injects DLLs and never hooks CATIA internals; emits only lightweight
; UI signals to the native capture engine. Non-CATIA HWNDs are filtered locally
; without sending any RPC.

class CommandCaptureSampler {
    _intel := ""
    _active := false
    _last_seq := 0
    _clock_fn := ""
    _is_catia_fn := ""
    _last_error := ""

    __New(intel_client, opts := "") {
        this._intel := intel_client
        this._active := false
        this._last_seq := 0
        this._last_error := ""
        this._clock_fn := () => DllCall("kernel32\GetTickCount64", "UInt64")
        this._is_catia_fn := (hwnd) => true
        if (opts is Map) {
            if (opts.Has("clock_fn") && IsObject(opts["clock_fn"]))
                this._clock_fn := opts["clock_fn"]
            if (opts.Has("is_catia_fn") && IsObject(opts["is_catia_fn"]))
                this._is_catia_fn := opts["is_catia_fn"]
        } else if (IsObject(opts) && Type(opts) == "Object") {
            if (ObjHasOwnProp(opts, "clock_fn") && IsObject(opts.clock_fn))
                this._clock_fn := opts.clock_fn
            if (ObjHasOwnProp(opts, "is_catia_fn") && IsObject(opts.is_catia_fn))
                this._is_catia_fn := opts.is_catia_fn
        }
    }

    Start() {
        if this._active
            return true
        if !IsObject(this._intel)
            return false
        res := this._intel.CaptureStart()
        if !CommandCaptureSampler._ResultOk(res)
            return false
        if CommandCaptureSampler._ResultFallback(res)
            return false
        if !CommandCaptureSampler._ResultDataOk(res, false)
            return false
        this._active := true
        return true
    }

    Stop() {
        was_active := this._active
        this._active := false
        if (was_active && IsObject(this._intel))
            this._intel.CaptureStop()
        return true
    }

    IsActive() {
        return this._active
    }

    ; -------------------------------------------------------------------------
    ; Ultra-light signal emitters
    ; -------------------------------------------------------------------------

    EmitClick(pid, hwnd, workbench_id := "", control_class := "") {
        gate := this._Gate(hwnd)
        if IsObject(gate)
            return gate
        return this._Ingest("click", pid, hwnd, "", workbench_id, control_class)
    }

    EmitMenuOpen(pid, hwnd, control_class := "#32768") {
        gate := this._Gate(hwnd)
        if IsObject(gate)
            return gate
        return this._Ingest("menu_open", pid, hwnd, "", "", control_class)
    }

    EmitMenuItem(pid, hwnd, label, workbench_id := "") {
        gate := this._Gate(hwnd)
        if IsObject(gate)
            return gate
        return this._Ingest("menu_item", pid, hwnd, label, workbench_id)
    }

    EmitMenuClose(pid, hwnd, control_class := "#32768") {
        gate := this._Gate(hwnd)
        if IsObject(gate)
            return gate
        return this._Ingest("menu_close", pid, hwnd, "", "", control_class)
    }

    EmitDialogOpen(pid, hwnd, title, workbench_id := "") {
        gate := this._Gate(hwnd)
        if IsObject(gate)
            return gate
        return this._Ingest("dialog_open", pid, hwnd, title, workbench_id)
    }

    EmitToolbarDiff(pid, hwnd, button_label, workbench_id := "") {
        gate := this._Gate(hwnd)
        if IsObject(gate)
            return gate
        return this._Ingest("toolbar_diff", pid, hwnd, button_label, workbench_id)
    }

    EmitPowerInput(pid, hwnd, command_text, workbench_id := "") {
        gate := this._Gate(hwnd)
        if IsObject(gate)
            return gate
        return this._Ingest("power_input", pid, hwnd, command_text, workbench_id)
    }

    EmitCancel(pid, hwnd) {
        gate := this._Gate(hwnd)
        if IsObject(gate)
            return gate
        return this._Ingest("cancel", pid, hwnd)
    }

    PollNewEvents(limit := 64, now_ms := 0) {
        if !IsObject(this._intel)
            return { ok: false, fallback: true, data: "", error: "intel client unavailable" }
        if (now_ms <= 0)
            now_ms := this._NowMs()
        res := this._intel.CapturePoll(this._last_seq, limit, now_ms)
        if !CommandCaptureSampler._ResultOk(res)
            return res
        data := CommandCaptureSampler._ResultField(res, "data", "")
        if !(data is Map)
            return res
        if (data.Has("events") && data["events"] is Array) {
            for ev in data["events"] {
                if (ev is Map && ev.Has("seq")) {
                    seq := Integer(ev["seq"])
                    if (seq > this._last_seq)
                        this._last_seq := seq
                }
            }
        }
        return res
    }

    ; Reset the local cursor and clear native capture history (capture.stop
    ; does not clear history, so a fresh session must clear explicitly).
    ResetSession() {
        if !IsObject(this._intel)
            return { ok: false, fallback: true, data: "", error: "intel client unavailable" }
        res := ""
        try {
            res := this._intel.CaptureClear()
        } catch Error as e {
            this._last_error := e.Message
            return { ok: false, fallback: true, data: "", error: e.Message }
        }
        if (CommandCaptureSampler._ResultOk(res)
            && !CommandCaptureSampler._ResultFallback(res)
            && CommandCaptureSampler._ResultDataOk(res, true))
            this._last_seq := 0
        return res
    }

    ; -------------------------------------------------------------------------
    ; Internal helpers
    ; -------------------------------------------------------------------------

    static _ResultOk(res) {
        if !IsObject(res)
            return false
        if (res is Map)
            return (res.Has("ok") && res["ok"]) ? true : false
        return (ObjHasOwnProp(res, "ok") && res.ok) ? true : false
    }

    static _ResultField(obj, key, default := "") {
        if !IsObject(obj)
            return default
        if (obj is Map)
            return obj.Has(key) ? obj[key] : default
        if ObjHasOwnProp(obj, key)
            return obj.%key%
        return default
    }

    static _ResultFallback(res) {
        v := CommandCaptureSampler._ResultField(res, "fallback", false)
        return v ? true : false
    }

    static _ResultDataOk(res, default_ok) {
        data := CommandCaptureSampler._ResultField(res, "data", "")
        if !IsObject(data)
            return true
        v := CommandCaptureSampler._ResultField(data, "ok", default_ok)
        return v ? true : false
    }

    _Gate(hwnd) {
        if !this._active
            return { ok: false, skipped: true, reason: "inactive" }
        if !this._IsCatia(hwnd)
            return { ok: false, skipped: true, reason: "non-catia" }
        return ""
    }

    _IsCatia(hwnd) {
        fn := this._is_catia_fn
        if !IsObject(fn)
            return true
        try {
            return fn(hwnd) ? true : false
        } catch Error as e {
            this._last_error := e.Message
            return false
        }
    }

    _NowMs() {
        fn := this._clock_fn
        if IsObject(fn) {
            ts := fn()
            return Integer(ts)
        }
        return Integer(DllCall("kernel32\GetTickCount64", "UInt64"))
    }

    _Ingest(kind, pid, hwnd, text := "", workbench_id := "", control_class := "") {
        sig := Map(
            "kind", kind,
            "timestamp_ms", this._NowMs(),
            "pid", Integer(pid),
            "hwnd", Integer(hwnd),
            "is_catia_window", JSON.true
        )
        if (workbench_id != "")
            sig["workbench_id"] := String(workbench_id)
        if (text != "")
            sig["text"] := String(text)
        if (control_class != "")
            sig["control_class"] := String(control_class)
        return this._intel.CaptureIngestSignal(sig)
    }
}
