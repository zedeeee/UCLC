#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

#Include "..\..\src\shell\EdgeAdvisorClient.ahk"

; Unit & live integration tests for EdgeAdvisorClient (edge.* JSON-RPC 2.0).
; Zero GUI / zero popups. Live tests auto-run when bin\uclc-core.exe exists
; (or fail closed when UCLC_REQUIRE_LIVE_CORE=1).

OnError(_TestOnError)

g_passed := 0
g_failed := 0

_RunAllTests()
FileAppend(Format("[SUMMARY] test_edge_advisor_client: {} passed, {} failed`n", g_passed, g_failed), "*", "UTF-8")
ExitApp(g_failed > 0 ? 1 : 0)

AssertTrue(cond, msg) {
    global g_passed, g_failed
    if (cond) {
        g_passed += 1
    } else {
        g_failed += 1
        FileAppend("[FAIL] " . msg . "`n", "*", "UTF-8")
    }
}

AssertEq(actual, expected, msg) {
    global g_passed, g_failed
    if (Type(actual) == Type(expected) && actual == expected) {
        g_passed += 1
    } else {
        g_failed += 1
        FileAppend(Format("[FAIL] {} (expected='{}' [{}], actual='{}' [{}])`n", msg, String(expected), Type(expected), String(actual), Type(actual)), "*", "UTF-8")
    }
}

_TestOnError(err, mode) {
    msg := "[ERROR] "
    try {
        msg .= String(err.Message)
    } catch Error as fmt_err {
        msg .= "unknown error: " . fmt_err.Message
    }
    FileAppend(msg . "`n", "*", "UTF-8")
    ExitApp(1)
    return 1
}

_Get(obj, key, default := "") {
    if (obj is Map && obj.Has(key))
        return obj[key]
    return default
}

_Prop(obj, key, default := "") {
    if (obj is Map)
        return obj.Has(key) ? obj[key] : default
    if (IsObject(obj) && ObjHasOwnProp(obj, key))
        return obj.%key%
    return default
}

_RunAllTests() {
    _RunOfflineClientTests()
    _RunLiveTests()
}

; =============================================================================
; 1. Offline mock transport tests
; =============================================================================

_RunOfflineClientTests() {
    mock := MockEdgeTransport()
    edge := EdgeAdvisorClient(mock)

    ; --- edge.snapshot ---
    res := edge.Snapshot(0x1234)
    AssertTrue(res.ok && !res.fallback && res.error == "", "Client: Snapshot success shape")
    AssertEq(mock.LastMethod(), "edge.snapshot", "Client: Snapshot method")
    snap_params := mock.LastParams()
    AssertTrue(snap_params is Map, "Client: Snapshot params is Map")
    AssertEq(Integer(snap_params["hwnd"]), 0x1234, "Client: Snapshot forwards hwnd")
    AssertTrue(snap_params["allow_dialog_mode"] == JSON.false, "Client: Snapshot default allow_dialog_mode is JSON.false")
    AssertTrue(!snap_params.Has("prev_raw_dn_sig"), "Client: Snapshot omits empty prev_raw_dn_sig")

    res := edge.Snapshot(0x2222, true, "raw-sig-1")
    AssertTrue(res.ok && !res.fallback, "Client: Snapshot with dialog mode success")
    snap_params := mock.LastParams()
    AssertEq(Integer(snap_params["hwnd"]), 0x2222, "Client: Snapshot hwnd with options")
    AssertTrue(snap_params["allow_dialog_mode"] == JSON.true, "Client: Snapshot encodes allow_dialog_mode=true as JSON.true")
    AssertEq(snap_params["prev_raw_dn_sig"], "raw-sig-1", "Client: Snapshot forwards prev_raw_dn_sig")

    ; --- edge.match ---
    res := edge.Match(0x100, "loop")
    AssertTrue(res.ok && !res.fallback, "Client: Match defaults success")
    AssertEq(mock.LastMethod(), "edge.match", "Client: Match method")
    match_params := mock.LastParams()
    AssertEq(Integer(match_params["hwnd"]), 0x100, "Client: Match forwards hwnd")
    AssertEq(match_params["mode"], "loop", "Client: Match forwards mode")
    AssertTrue(match_params["apply"] == JSON.true, "Client: Match default apply is JSON.true")
    AssertTrue(match_params["append"] == JSON.false, "Client: Match default append is JSON.false")
    AssertTrue(!match_params.Has("config"), "Client: Match omits config when empty")

    res := edge.Match(0x101, "count", false, true, Map("keep_unknown_sharp", false, "filter_tangent", true, "extra", 5))
    AssertTrue(res.ok && !res.fallback, "Client: Match with Map config success")
    match_params := mock.LastParams()
    AssertEq(Integer(match_params["hwnd"]), 0x101, "Client: Match hwnd with options")
    AssertEq(match_params["mode"], "count", "Client: Match mode with options")
    AssertTrue(match_params["apply"] == JSON.false, "Client: Match encodes apply=false as JSON.false")
    AssertTrue(match_params["append"] == JSON.true, "Client: Match encodes append=true as JSON.true")
    cfg := match_params["config"]
    AssertTrue(cfg is Map, "Client: Match config is Map")
    AssertTrue(cfg["keep_unknown_sharp"] == JSON.false, "Client: Match config encodes keep_unknown_sharp=false")
    AssertTrue(cfg["filter_tangent"] == JSON.true, "Client: Match config encodes filter_tangent=true")
    AssertEq(cfg["extra"], 5, "Client: Match config preserves non-bool fields")

    res := edge.Match(0x102, "loop", true, false, { keep_unknown_sharp: true, filter_tangent: false })
    AssertTrue(res.ok, "Client: Match with plain Object config success")
    plain_cfg := mock.LastParams()["config"]
    AssertTrue(plain_cfg is Map, "Client: Match converts plain Object config to Map")
    AssertTrue(plain_cfg["keep_unknown_sharp"] == JSON.true, "Client: Match plain Object keep_unknown_sharp=true")
    AssertTrue(plain_cfg["filter_tangent"] == JSON.false, "Client: Match plain Object filter_tangent=false")

    ; --- edge.slice_loop ---
    res := edge.SliceLoop(0x200, 3, 4)
    AssertTrue(res.ok && !res.fallback, "Client: SliceLoop defaults success")
    AssertEq(mock.LastMethod(), "edge.slice_loop", "Client: SliceLoop method")
    slice_params := mock.LastParams()
    AssertEq(Integer(slice_params["hwnd"]), 0x200, "Client: SliceLoop forwards hwnd")
    AssertEq(Integer(slice_params["count_a"]), 3, "Client: SliceLoop forwards count_a")
    AssertEq(Integer(slice_params["count_b"]), 4, "Client: SliceLoop forwards count_b")
    AssertTrue(slice_params["apply"] == JSON.true, "Client: SliceLoop default apply is JSON.true")
    AssertTrue(slice_params["append"] == JSON.false, "Client: SliceLoop default append is JSON.false")

    res := edge.SliceLoop(0x201, 5, 6, false, true)
    AssertTrue(res.ok, "Client: SliceLoop with options success")
    slice_params := mock.LastParams()
    AssertTrue(slice_params["apply"] == JSON.false, "Client: SliceLoop encodes apply=false")
    AssertTrue(slice_params["append"] == JSON.true, "Client: SliceLoop encodes append=true")

    ; --- edge.trigger_command ---
    res := edge.TriggerCommand(0x300, "loop")
    AssertTrue(res.ok && !res.fallback, "Client: TriggerCommand success")
    AssertEq(mock.LastMethod(), "edge.trigger_command", "Client: TriggerCommand method")
    trig_params := mock.LastParams()
    AssertEq(Integer(trig_params["hwnd"]), 0x300, "Client: TriggerCommand forwards hwnd")
    AssertEq(trig_params["cmd_kind"], "loop", "Client: TriggerCommand forwards cmd_kind")

    ; --- edge.dialog_active ---
    res := edge.DialogActive(0x400)
    AssertTrue(res.ok && !res.fallback, "Client: DialogActive success")
    AssertEq(mock.LastMethod(), "edge.dialog_active", "Client: DialogActive method")
    AssertEq(Integer(mock.LastParams()["hwnd"]), 0x400, "Client: DialogActive forwards hwnd")

    ; --- edge.cache_clear ---
    res := edge.CacheClear()
    AssertTrue(res.ok && !res.fallback, "Client: CacheClear global success")
    AssertEq(mock.LastMethod(), "edge.cache_clear", "Client: CacheClear method")
    clear_params := mock.LastParams()
    AssertTrue(clear_params is Map, "Client: CacheClear params is Map")
    AssertTrue(!clear_params.Has("hwnd"), "Client: CacheClear global omits hwnd")
    AssertTrue(!clear_params.Has("inst_key"), "Client: CacheClear global omits inst_key")

    res := edge.CacheClear(0x500, "100|200")
    AssertTrue(res.ok, "Client: CacheClear scoped success")
    clear_params := mock.LastParams()
    AssertEq(Integer(clear_params["hwnd"]), 0x500, "Client: CacheClear scoped forwards hwnd")
    AssertEq(clear_params["inst_key"], "100|200", "Client: CacheClear scoped forwards inst_key")

    ; --- edge.cache_evict_dead ---
    res := edge.CacheEvictDead()
    AssertTrue(res.ok && !res.fallback, "Client: CacheEvictDead default success")
    AssertEq(mock.LastMethod(), "edge.cache_evict_dead", "Client: CacheEvictDead method")
    evict_params := mock.LastParams()
    AssertTrue(evict_params is Map, "Client: CacheEvictDead params is Map")
    AssertTrue(!evict_params.Has("alive_keys"), "Client: CacheEvictDead default omits alive_keys")

    res := edge.CacheEvictDead(["1001|100", "1002|200"])
    AssertTrue(res.ok, "Client: CacheEvictDead Array success")
    alive := mock.LastParams()["alive_keys"]
    AssertTrue(alive is Array, "Client: CacheEvictDead encodes Array as alive_keys")
    AssertEq(alive.Length, 2, "Client: CacheEvictDead Array length")
    AssertEq(alive[1], "1001|100", "Client: CacheEvictDead Array element 1")
    AssertEq(alive[2], "1002|200", "Client: CacheEvictDead Array element 2")

    res := edge.CacheEvictDead(Map("1001|100", true, "1002|200", true))
    AssertTrue(res.ok, "Client: CacheEvictDead Map success")
    alive := mock.LastParams()["alive_keys"]
    AssertTrue(alive is Array, "Client: CacheEvictDead encodes Map keys as alive_keys Array")
    AssertEq(alive.Length, 2, "Client: CacheEvictDead Map key count")
    AssertEq(alive[1], "1001|100", "Client: CacheEvictDead Map key 1")
    AssertEq(alive[2], "1002|200", "Client: CacheEvictDead Map key 2")

    ; --- edge.status ---
    res := edge.Status()
    AssertTrue(res.ok && !res.fallback, "Client: Status success")
    AssertEq(mock.LastMethod(), "edge.status", "Client: Status method")
    AssertTrue(mock.LastParams() is Map, "Client: Status params is Map")
    AssertEq(edge.GetLastError(), "", "Client: GetLastError empty after success")
    AssertTrue(edge.IsAvailable(), "Client: IsAvailable true with mock transport")

    ; --- unavailable transports ---
    unavailable := EdgeAdvisorClient("")
    res := unavailable.Status()
    AssertEq(res.ok, false, "Client unavailable: ok false")
    AssertEq(res.fallback, true, "Client unavailable: fallback true")
    AssertEq(res.data, "", "Client unavailable: data empty")
    AssertEq(res.error, "transport unavailable", "Client unavailable: error message")
    AssertEq(unavailable.GetLastError(), "transport unavailable", "Client unavailable: GetLastError message")
    AssertTrue(!unavailable.IsAvailable(), "Client unavailable: IsAvailable false")

    non_transport := EdgeAdvisorClient(Map())
    res := non_transport.Status()
    AssertEq(res.error, "transport unavailable", "Client non-transport object: error message")

    ; --- throwing transport degrades gracefully ---
    failing := MockEdgeTransport()
    failing.errors["edge.snapshot"] := "mock edge exploded"
    failing_edge := EdgeAdvisorClient(failing)
    res := failing_edge.Snapshot(0x1234)
    AssertEq(res.ok, false, "Client throw: ok false")
    AssertEq(res.fallback, true, "Client throw: fallback true")
    AssertEq(res.data, "", "Client throw: data empty")
    AssertEq(res.error, "mock edge exploded", "Client throw: error surfaces exception message")
    AssertEq(failing_edge.GetLastError(), "mock edge exploded", "Client throw: GetLastError surfaces exception message")

    res := failing_edge.DialogActive(0x1234)
    AssertTrue(res.ok, "Client throw: subsequent call recovers")
    AssertEq(failing_edge.GetLastError(), "", "Client throw: GetLastError cleared after recovery")

    ; --- UclcCoreBridge-shaped wrapper lifecycle ---
    bridge_client := MockBridgeClient()
    bridge := UclcCoreBridge({ client_factory: (opts) => bridge_client })
    AssertEq(bridge.Start(), true, "Client bridge: UclcCoreBridge starts")
    bridge_edge := EdgeAdvisorClient(bridge)
    res := bridge_edge.Status()
    AssertTrue(res.ok && !res.fallback && res.error == "", "Client bridge: Status via bridge")
    AssertEq(bridge_client.calls.Length, 1, "Client bridge: one RPC forwarded")
    AssertEq(bridge_client.calls[1]["method"], "edge.status", "Client bridge: forwards edge.status")

    bridge.Shutdown()
    res := bridge_edge.Status()
    AssertEq(res.ok, false, "Client bridge unavailable: ok false")
    AssertEq(res.fallback, true, "Client bridge unavailable: fallback true")
    AssertEq(res.error, "transport unavailable", "Client bridge unavailable: error message")
    AssertEq(bridge_client.calls.Length, 1, "Client bridge unavailable: no RPC sent")

    unstarted := UclcCoreBridge({ client_factory: (opts) => bridge_client })
    unstarted_edge := EdgeAdvisorClient(unstarted)
    res := unstarted_edge.Status()
    AssertEq(res.ok, false, "Client unstarted bridge: ok false")
    AssertEq(res.fallback, true, "Client unstarted bridge: fallback true")
    AssertEq(res.error, "transport unavailable", "Client unstarted bridge: error message")
    unstarted.Shutdown()
}

; =============================================================================
; 2. Live uclc-core.exe cross-process E2E
; =============================================================================

_RunLiveTests() {
    exe_path := A_ScriptDir . "\..\..\bin\uclc-core.exe"
    if (!FileExist(exe_path)) {
        if (EnvGet("UCLC_REQUIRE_LIVE_CORE") == "1") {
            AssertTrue(false, "UCLC_REQUIRE_LIVE_CORE=1 but bin\uclc-core.exe not found at '" . exe_path . "'")
            return
        }
        FileAppend("[SKIP] bin\uclc-core.exe not found at '" . exe_path . "'; skipping live EdgeAdvisorClient tests`n", "*", "UTF-8")
        return
    }

    bridge := ""
    try {
        bridge := UclcCoreBridge({ exe_path: exe_path })
        started := false
        try {
            started := bridge.Start()
        } catch Error as start_err {
            AssertTrue(false, "Live: uclc-core.exe failed to start: " . start_err.Message)
            return
        }
        AssertTrue(started, "Live: uclc-core.exe starts")
        if !started
            return

        client := EdgeAdvisorClient(bridge)

        ; --- edge.status ---
        status_res := client.Status()
        AssertTrue(status_res.ok && !status_res.fallback, "Live: edge.status succeeds")
        AssertEq(Integer(_Get(status_res.data, "cache_size", -1)), 0, "Live: edge.status cache_size == 0")
        AssertEq(Integer(_Get(status_res.data, "active_sessions", -1)), 0, "Live: edge.status active_sessions == 0")
        AssertEq(Integer(_Get(status_res.data, "total_scans", -1)), 0, "Live: edge.status total_scans == 0")
        AssertEq(Integer(_Get(status_res.data, "cache_hits", -1)), 0, "Live: edge.status cache_hits == 0")

        ; --- edge.dialog_active ---
        dialog_res := client.DialogActive(A_ScriptHwnd)
        AssertTrue(dialog_res.ok && !dialog_res.fallback, "Live: edge.dialog_active succeeds")
        AssertTrue(dialog_res.data is Map && dialog_res.data.Has("active"), "Live: edge.dialog_active returns active field")

        ; --- edge.cache_clear ---
        clear_res := client.CacheClear()
        AssertTrue(clear_res.ok && !clear_res.fallback, "Live: edge.cache_clear succeeds")
        AssertTrue(_Get(clear_res.data, "ok", false), "Live: edge.cache_clear reports ok")
        AssertEq(Integer(_Get(clear_res.data, "removed", -1)), 0, "Live: edge.cache_clear removed == 0")

        ; --- edge.cache_evict_dead ---
        evict_res := client.CacheEvictDead(["1001|100"])
        AssertTrue(evict_res.ok && !evict_res.fallback, "Live: edge.cache_evict_dead succeeds")
        AssertTrue(_Get(evict_res.data, "ok", false), "Live: edge.cache_evict_dead reports ok")
        AssertEq(Integer(_Get(evict_res.data, "evicted", -1)), 0, "Live: edge.cache_evict_dead evicted == 0")

        ; --- edge.snapshot: transport ok, engine reports not attached ---
        snap_res := client.Snapshot(A_ScriptHwnd, false)
        AssertTrue(snap_res.ok && !snap_res.fallback, "Live: edge.snapshot transport succeeds")
        AssertTrue(snap_res.data is Map, "Live: edge.snapshot returns Map")
        AssertTrue(!_Get(snap_res.data, "ok", true), "Live: edge.snapshot reports ok == false without CATIA")
        AssertTrue(snap_res.data is Map && snap_res.data.Has("reason"), "Live: edge.snapshot returns reason field")

        ; --- edge.snapshot with hwnd=0 -> JSON-RPC -32602 error caught cleanly ---
        err_res := client.Snapshot(0)
        AssertEq(err_res.ok, false, "Live: edge.snapshot(hwnd=0) ok false")
        AssertEq(err_res.fallback, true, "Live: edge.snapshot(hwnd=0) fallback true")
        AssertTrue(err_res.error != "", "Live: edge.snapshot(hwnd=0) surfaces error message")
        AssertTrue(client.GetLastError() != "", "Live: edge.snapshot(hwnd=0) records last error")
    } finally {
        if IsObject(bridge) {
            try {
                bridge.Shutdown()
            } catch Error as bridge_err {
                FileAppend("[WARN] Live EdgeAdvisorClient cleanup bridge.Shutdown() error: " . bridge_err.Message . "`n", "*", "UTF-8")
            }
        }
    }
}

; =============================================================================
; Mocks
; =============================================================================

class MockEdgeTransport {
    calls := []
    responses := Map()
    errors := Map()

    __New() {
        this.calls := []
        this.responses := Map()
        this.errors := Map()
    }

    Call(method, params := "") {
        this.calls.Push(Map("method", method, "params", params))
        if this.errors.Has(method)
            throw Error(this.errors[method])
        if this.responses.Has(method)
            return this.responses[method]
        return Map("ok", true, "method", method)
    }

    LastMethod() {
        return this.calls.Length ? this.calls[this.calls.Length]["method"] : ""
    }

    LastParams() {
        return this.calls.Length ? this.calls[this.calls.Length]["params"] : ""
    }
}

class MockBridgeClient {
    pid := 888
    started := false
    stopped := false
    calls := []

    __New() {
        this.calls := []
    }

    Start() {
        this.started := true
        return true
    }

    Stop() {
        this.stopped := true
        return true
    }

    Ping() {
        return Map("pong", true)
    }

    Call(method, params := "") {
        this.calls.Push(Map("method", method, "params", params))
        return Map("ok", true, "method", method)
    }
}
