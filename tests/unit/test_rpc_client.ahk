#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

#Include "..\..\src\shell\RpcClient.ahk"

; Unit & live dual-process integration tests for UclcRpcClient.
; Zero GUI, zero MsgBox. Live tests (4-8) auto-run when bin\uclc-core.exe exists
; (or fail closed when UCLC_REQUIRE_LIVE_CORE=1).

OnError(_TestOnError)

g_passed := 0
g_failed := 0

_RunAllTests()
FileAppend(Format("[SUMMARY] test_rpc_client: {} passed, {} failed`n", g_passed, g_failed), "*", "UTF-8")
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

AssertThrows(fn, msg) {
    global g_passed, g_failed
    threw := false
    try {
        fn()
    } catch Error as caught_err {
        threw := true
    }
    if (threw) {
        g_passed += 1
    } else {
        g_failed += 1
        FileAppend("[FAIL] " . msg . " (did not throw)`n", "*", "UTF-8")
    }
}

_TestOnError(err, mode) {
    msg := "[ERROR] "
    try {
        msg .= String(err.Message)
    } catch Error as fmt_err {
        msg .= "unknown error"
    }
    FileAppend(msg . "`n", "*", "UTF-8")
    ExitApp(1)
    return 1
}

_WaitPidDead(target_pid, timeout_ms := 2000) {
    deadline := DllCall("kernel32\GetTickCount64", "UInt64") + timeout_ms
    loop {
        if (!ProcessExist(target_pid))
            return true
        if (DllCall("kernel32\GetTickCount64", "UInt64") >= deadline)
            return false
        Sleep(20)
    }
}

_RunAllTests() {
    ; =========================================================================
    ; 1. NormalizePipePath & ExtractPipeToken (offline)
    ; =========================================================================

    AssertEq(UclcRpcClient.NormalizePipePath("good_1"), "\\.\pipe\good_1", "NormalizePipePath plain valid token")
    AssertEq(UclcRpcClient.NormalizePipePath("\\.\pipe\good_1"), "\\.\pipe\good_1", "NormalizePipePath preserves prefixed valid pipe")
    AssertEq(UclcRpcClient.NormalizePipePath("uclc-core.v3_01"), "\\.\pipe\uclc-core.v3_01", "NormalizePipePath allows dots, hyphens, underscores")
    AssertEq(UclcRpcClient.ExtractPipeToken("\\.\pipe\good_1"), "good_1", "ExtractPipeToken strips pipe prefix")
    AssertEq(UclcRpcClient.ExtractPipeToken("good_1"), "good_1", "ExtractPipeToken returns plain token")

    invalid_pipes := ["", ".", "..", "a..b", "a/b", "a\b", "a b", " lead", "trail ", "bad`n", "\\.\pipe\", "\\.\pipe\..", "\\.\pipe\a/b", "\\.\pipe\a b"]
    for idx, bad_pipe in invalid_pipes {
        pipe_val := bad_pipe
        AssertThrows(() => UclcRpcClient.NormalizePipePath(pipe_val), Format("NormalizePipePath rejects invalid case #{} ('{}')", idx, StrReplace(pipe_val, "`n", "\n")))
    }
    AssertThrows(() => UclcRpcClient.NormalizePipePath(12345), "NormalizePipePath rejects non-string input")

    tok200 := ""
    Loop 200
        tok200 .= "a"
    tok201 := tok200 . "b"
    AssertEq(StrLen(tok200), 200, "Fixture tok200 length == 200")
    AssertEq(StrLen(tok201), 201, "Fixture tok201 length == 201")
    AssertEq(UclcRpcClient.ExtractPipeToken(tok200), tok200, "ExtractPipeToken accepts 200-char token")
    AssertEq(UclcRpcClient.NormalizePipePath(tok200), "\\.\pipe\" . tok200, "NormalizePipePath accepts 200-char token")
    AssertEq(UclcRpcClient.ExtractPipeToken("\\.\pipe\" . tok200), tok200, "ExtractPipeToken accepts prefixed 200-char token")
    AssertEq(UclcRpcClient.NormalizePipePath("\\.\pipe\" . tok200), "\\.\pipe\" . tok200, "NormalizePipePath accepts prefixed 200-char token")
    AssertThrows(() => UclcRpcClient.ExtractPipeToken(tok201), "ExtractPipeToken rejects 201-char token (> 200)")
    AssertThrows(() => UclcRpcClient.NormalizePipePath(tok201), "NormalizePipePath rejects 201-char token (> 200)")
    AssertThrows(() => UclcRpcClient.ExtractPipeToken("\\.\pipe\" . tok201), "ExtractPipeToken rejects prefixed 201-char token (> 200)")
    AssertThrows(() => UclcRpcClient.NormalizePipePath("\\.\pipe\" . tok201), "NormalizePipePath rejects prefixed 201-char token (> 200)")
    tok201_val_err := false
    try {
        UclcRpcClient.NormalizePipePath(tok201)
    } catch ValueError as ve {
        tok201_val_err := (ve.Message != "")
    }
    AssertTrue(tok201_val_err, "NormalizePipePath throws ValueError for 201-char token")

    ; =========================================================================
    ; 2. EncodeFrame + DecodeLengthPrefix: ASCII & multi-byte UTF-8 (offline)
    ; =========================================================================

    ascii_json := '{"jsonrpc":"2.0","id":1,"method":"sys.ping","params":{}}'
    ascii_buf := UclcRpcClient.EncodeFrame(ascii_json)
    ascii_len := UclcRpcClient.DecodeLengthPrefix(ascii_buf)
    AssertEq(ascii_len, StrLen(ascii_json), "EncodeFrame ASCII byte length equals character length")
    AssertEq(ascii_buf.Size, 4 + ascii_len, "EncodeFrame ASCII buffer size == 4 + byte_len (no trailing NUL)")
    AssertEq(StrGet(ascii_buf.Ptr + 4, ascii_len, "UTF-8"), ascii_json, "EncodeFrame ASCII round-trip via StrGet")

    base_json := '{"jsonrpc":"2.0","id":2,"method":"search","params":{"q":""}}'
    cjk_json := '{"jsonrpc":"2.0","id":2,"method":"search","params":{"q":"倒圆角"}}'
    base_buf := UclcRpcClient.EncodeFrame(base_json)
    cjk_buf := UclcRpcClient.EncodeFrame(cjk_json)
    base_len := UclcRpcClient.DecodeLengthPrefix(base_buf)
    cjk_len := UclcRpcClient.DecodeLengthPrefix(cjk_buf)
    AssertEq(cjk_len - base_len, 9, "EncodeFrame UTF-8 Chinese '倒圆角' adds exact 9 bytes (not 3 chars)")
    AssertEq(cjk_buf.Size, 4 + cjk_len, "EncodeFrame UTF-8 buffer size == 4 + byte_len")
    AssertEq(StrGet(cjk_buf.Ptr + 4, cjk_len, "UTF-8"), cjk_json, "EncodeFrame UTF-8 Chinese round-trip via StrGet")

    ; Verify JSON.stringify compact mode + JSON.parse Map/bool contract
    req_map := Map("jsonrpc", "2.0", "id", 7, "method", "sys.ping", "params", Map("label", "倒圆角", "flag", JSON.true))
    compact_json := JSON.stringify(req_map, 0)
    compact_frame := UclcRpcClient.EncodeFrame(compact_json)
    compact_len := UclcRpcClient.DecodeLengthPrefix(compact_frame)
    parsed_roundtrip := JSON.parse(StrGet(compact_frame.Ptr + 4, compact_len, "UTF-8"))
    AssertTrue(parsed_roundtrip is Map, "JSON.parse returns Map by default")
    AssertEq(parsed_roundtrip["id"], 7, "JSON round-trip preserves integer id")
    AssertEq(parsed_roundtrip["params"]["label"], "倒圆角", "JSON round-trip preserves UTF-8 Chinese string")
    AssertTrue(parsed_roundtrip["params"]["flag"] == true, "JSON round-trip decodes JSON.true as truthy")

    ; =========================================================================
    ; 3. Empty payload, oversized (> MAX_FRAME_BYTES), and invalid prefix rejection
    ; =========================================================================

    AssertThrows(() => UclcRpcClient.EncodeFrame(""), "EncodeFrame rejects empty payload")
    AssertThrows(() => UclcRpcClient.EncodeFrame(123), "EncodeFrame rejects non-string payload")

    block64 := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    oversized := block64
    Loop 16
        oversized .= oversized ; 64 * 2^16 = 4194304 bytes
    oversized .= "X" ; 4194305 bytes (> MAX_FRAME_BYTES)
    AssertEq(StrLen(oversized), UclcRpcClient.MAX_FRAME_BYTES + 1, "Oversized test string is MAX_FRAME_BYTES + 1 bytes")
    AssertThrows(() => UclcRpcClient.EncodeFrame(oversized), "EncodeFrame rejects payload > MAX_FRAME_BYTES")

    AssertThrows(() => UclcRpcClient.DecodeLengthPrefix("not-a-buffer"), "DecodeLengthPrefix rejects non-Buffer")
    AssertThrows(() => UclcRpcClient.DecodeLengthPrefix(Buffer(3, 0)), "DecodeLengthPrefix rejects Buffer smaller than 4 bytes")

    default_exe := UclcRpcClient.ResolveDefaultExePath()
    AssertTrue(InStr(default_exe, "\bin\uclc-core.exe") > 0, "ResolveDefaultExePath targets bin\uclc-core.exe")
    AssertTrue(!InStr(default_exe, ".."), "ResolveDefaultExePath normalizes relative '..' segments")

    ; Strict JSON-RPC 2.0 response version validation (offline)
    valid_resp := UclcRpcClient.ParseResponse('{"jsonrpc":"2.0","id":1,"result":{"ok":true}}', 1)
    AssertTrue(valid_resp is Map && valid_resp["ok"], "ParseResponse accepts exact string jsonrpc '2.0'")
    AssertThrows(() => UclcRpcClient.ParseResponse('{"id":1,"result":{"ok":true}}', 1), "ParseResponse rejects missing jsonrpc field")
    AssertThrows(() => UclcRpcClient.ParseResponse('{"jsonrpc":2.0,"id":1,"result":{"ok":true}}', 1), "ParseResponse rejects numeric float jsonrpc 2.0")
    AssertThrows(() => UclcRpcClient.ParseResponse('{"jsonrpc":2,"id":1,"result":{"ok":true}}', 1), "ParseResponse rejects integer jsonrpc 2")
    AssertThrows(() => UclcRpcClient.ParseResponse('{"jsonrpc":"2.00","id":1,"result":{"ok":true}}', 1), "ParseResponse rejects non-exact string jsonrpc '2.00'")
    AssertThrows(() => UclcRpcClient.ParseResponse('{"jsonrpc":"1.0","id":1,"result":{"ok":true}}', 1), "ParseResponse rejects jsonrpc '1.0'")
    AssertThrows(() => UclcRpcClient.ParseResponse('{"jsonrpc":{},"id":1,"result":{"ok":true}}', 1), "ParseResponse rejects object jsonrpc")
    AssertThrows(() => UclcRpcClient.ParseResponse('{"jsonrpc":null,"id":1,"result":{"ok":true}}', 1), "ParseResponse rejects null jsonrpc")

    ; =========================================================================
    ; 4-8. Live dual-process integration tests (when bin\uclc-core.exe exists)
    ; =========================================================================

    if (!FileExist(default_exe)) {
        if (EnvGet("UCLC_REQUIRE_LIVE_CORE") == "1") {
            AssertTrue(false, "UCLC_REQUIRE_LIVE_CORE=1 but bin\uclc-core.exe not found at '" . default_exe . "'")
            return
        }
        FileAppend("[SKIP] bin\uclc-core.exe not found at '" . default_exe . "'; skipping live dual-process tests (4-8)`n", "*", "UTF-8")
        return
    }

    cur_pid := DllCall("kernel32\GetCurrentProcessId", "UInt")
    test_pipe := Format("uclc-rpc-test-{}-{}", cur_pid, DllCall("kernel32\GetTickCount64", "UInt64"))
    client := UclcRpcClient(default_exe, test_pipe)
    try {
        ; 4. Ping()
        AssertTrue(client.Start(), "Live: client.Start() launches core and waits for pipe")
        AssertTrue(client.pid > 0 && client.IsProcessAlive(), "Live: core process is alive with valid PID")
        ping_res := client.Ping()
        AssertTrue(ping_res is Map, "Live Ping: result is Map")
        AssertTrue(ping_res.Has("pong") && ping_res["pong"], "Live Ping: pong is truthy")
        AssertTrue(ping_res.Has("server_time_ms") && Number(ping_res["server_time_ms"]) > 0, "Live Ping: server_time_ms > 0")

        ; 5. GetInfo()
        info_res := client.GetInfo()
        AssertTrue(info_res is Map, "Live GetInfo: result is Map")
        AssertEq(info_res.Has("name") ? info_res["name"] : "", "uclc-core", "Live GetInfo: name == uclc-core")
        AssertEq(info_res.Has("protocol") ? info_res["protocol"] : "", "jsonrpc-2.0", "Live GetInfo: protocol == jsonrpc-2.0")
        AssertEq(info_res.Has("framing") ? info_res["framing"] : "", "uint32_le", "Live GetInfo: framing == uint32_le")
        AssertTrue(info_res.Has("fts5_enabled") && info_res["fts5_enabled"], "Live GetInfo: fts5_enabled is truthy")
        AssertEq(info_res.Has("parent_pid") ? Integer(info_res["parent_pid"]) : 0, cur_pid, "Live GetInfo: parent_pid == current PID")

        ; 6. RPC application error (-32601) does NOT trigger spurious crash-restart
        pid_before := client.pid
        unknown_err_msg := ""
        unknown_err_is_transport := false
        try {
            client.Call("no.such.method")
        } catch Error as rpc_err {
            unknown_err_msg := rpc_err.Message
            unknown_err_is_transport := (rpc_err is UclcRpcTransportError)
        }
        AssertTrue(unknown_err_msg != "", "Live UnknownMethod: client.Call('no.such.method') throws Error")
        AssertTrue(InStr(unknown_err_msg, "-32601") > 0, "Live UnknownMethod: Error contains -32601 (actual: " . unknown_err_msg . ")")
        AssertTrue(!unknown_err_is_transport, "Live UnknownMethod: Error is not UclcRpcTransportError")
        AssertEq(client.pid, pid_before, "Live UnknownMethod: client.pid == pid_before (no spurious crash-restart)")
        AssertTrue(client.IsProcessAlive(), "Live UnknownMethod: core process remains alive")

        ; 7. Crash self-healing
        old_pid := client.pid
        ProcessClose(old_pid)
        AssertTrue(_WaitPidDead(old_pid, 2000), "Live Crash: killed core process exits")
        AssertTrue(!client.IsProcessAlive(), "Live Crash: IsProcessAlive() detects dead process")
        heal_ping := client.Ping()
        AssertTrue(heal_ping is Map && heal_ping.Has("pong") && heal_ping["pong"], "Live Crash: Ping() self-heals and returns pong")
        AssertTrue(client.pid > 0 && client.pid != old_pid && client.IsProcessAlive(), "Live Crash: recovered with new live PID")

        ; 8. Graceful Shutdown()
        shutdown_pid := client.pid
        shut_res := client.Shutdown()
        AssertTrue(shut_res is Map && shut_res.Has("shutting_down") && shut_res["shutting_down"], "Live Shutdown: shutting_down is truthy")
        AssertTrue(_WaitPidDead(shutdown_pid, 2000), "Live Shutdown: core process exits within 2000ms")
        AssertTrue(!client.IsProcessAlive(), "Live Shutdown: IsProcessAlive() is false after shutdown")
    } finally {
        try {
            client.Stop(300)
        } catch Error as cleanup_err {
            FileAppend("[WARN] Live cleanup Stop() error: " . cleanup_err.Message . "`n", "*", "UTF-8")
        }
    }
}
