#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

#Include "..\..\src\shell\RpcClient.ahk"

; Unit & live dual-process integration tests for UclcRpcClient.
; Zero GUI, zero MsgBox. Live tests (4-10) auto-run when bin\uclc-core.exe exists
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

    ; Optional config_dir property from options (offline)
    opt_client := UclcRpcClient({ config_dir: "C:\Temp\uclc_cfg_opt", pipe_name: "uclc-opt-check" })
    AssertEq(opt_client.config_dir, "C:\Temp\uclc_cfg_opt", "Options object populates config_dir property")
    plain_client := UclcRpcClient(default_exe, "uclc-plain-check")
    AssertEq(plain_client.config_dir, "", "Default constructor leaves config_dir empty")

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
    ; 4-10. Live dual-process integration tests (when bin\uclc-core.exe exists)
    ; =========================================================================

    if (!FileExist(default_exe)) {
        if (EnvGet("UCLC_REQUIRE_LIVE_CORE") == "1") {
            AssertTrue(false, "UCLC_REQUIRE_LIVE_CORE=1 but bin\uclc-core.exe not found at '" . default_exe . "'")
            return
        }
        FileAppend("[SKIP] bin\uclc-core.exe not found at '" . default_exe . "'; skipping live dual-process tests (4-10)`n", "*", "UTF-8")
        return
    }

    cur_pid := DllCall("kernel32\GetCurrentProcessId", "UInt")

    ; -------------------------------------------------------------------------
    ; 4-8. Default-mode safety (NO config_dir / NO --enable-default-config)
    ; -------------------------------------------------------------------------
    test_pipe := Format("uclc-rpc-test-{}-{}", cur_pid, DllCall("kernel32\GetTickCount64", "UInt64"))
    client := UclcRpcClient(default_exe, test_pipe)
    try {
        ; 4. Ping()
        AssertTrue(client.Start(), "Live DefaultMode: client.Start() launches core and waits for pipe")
        AssertTrue(client.pid > 0 && client.IsProcessAlive(), "Live DefaultMode: core process is alive with valid PID")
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

        ; 5b. Default-mode isolation: config.get is NOT registered (-32601) without --config-dir / --enable-default-config
        pid_before_cfg := client.pid
        cfg_disabled_err := ""
        cfg_disabled_is_transport := false
        try {
            client.ConfigGet()
        } catch Error as cfg_err {
            cfg_disabled_err := cfg_err.Message
            cfg_disabled_is_transport := (cfg_err is UclcRpcTransportError)
        }
        AssertTrue(cfg_disabled_err != "", "Live DefaultMode: config.get throws when ConfigStore is disabled")
        AssertTrue(InStr(cfg_disabled_err, "-32601") > 0, "Live DefaultMode: config.get returns -32601 (actual: " . cfg_disabled_err . ")")
        AssertTrue(!cfg_disabled_is_transport, "Live DefaultMode: config.get -32601 is not UclcRpcTransportError")
        AssertEq(client.pid, pid_before_cfg, "Live DefaultMode: config.get -32601 does not trigger restart")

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

        ; 7b. attach_only: sys.info populates pid; Stop() must not kill parent core
        attach_client := UclcRpcClient({ pipe_name: test_pipe, attach_only: true })
        AssertTrue(attach_client.Start(), "Live AttachOnly: Start() attaches to existing pipe")
        AssertTrue(attach_client.pid > 0, "Live AttachOnly: sys.info populated positive pid")
        AssertEq(attach_client.pid, client.pid, "Live AttachOnly: pid matches server core pid")
        attach_pong := attach_client.Ping()
        AssertTrue(attach_pong is Map && attach_pong.Has("pong") && attach_pong["pong"], "Live AttachOnly: Ping() works over attached pipe")
        attach_client.Stop(300)
        AssertTrue(client.IsProcessAlive(), "Live AttachOnly: Stop() does not kill server core process")
        attach_after_stop_ping := client.Ping()
        AssertTrue(attach_after_stop_ping is Map && attach_after_stop_ping.Has("pong") && attach_after_stop_ping["pong"], "Live AttachOnly: server core still responds after attach Stop()")

        ; Re-attach so pid is populated before testing transport-error path below
        AssertTrue(attach_client.Start(), "Live AttachOnly: re-Start() attaches again")
        AssertTrue(attach_client.pid > 0, "Live AttachOnly: re-attached pid populated")

        ; 8. Graceful Shutdown()
        shutdown_pid := client.pid
        shut_res := client.Shutdown()
        AssertTrue(shut_res is Map && shut_res.Has("shutting_down") && shut_res["shutting_down"], "Live Shutdown: shutting_down is truthy")
        AssertTrue(_WaitPidDead(shutdown_pid, 2000), "Live Shutdown: core process exits within 2000ms")
        AssertTrue(!client.IsProcessAlive(), "Live Shutdown: IsProcessAlive() is false after shutdown")

        ; 8b. attach_only transport error: throws, clears pid, never restarts/spawns
        attach_dead_msg := ""
        attach_dead_is_transport := false
        try {
            attach_client.Ping()
        } catch Error as attach_dead_err {
            attach_dead_msg := attach_dead_err.Message
            attach_dead_is_transport := (attach_dead_err is UclcRpcTransportError)
        }
        AssertTrue(attach_dead_msg != "", "Live AttachOnly error: Ping() on dead core throws")
        AssertTrue(attach_dead_is_transport, "Live AttachOnly error: throws UclcRpcTransportError")
        AssertTrue(InStr(attach_dead_msg, "Core process is not running") > 0, "Live AttachOnly error: reports core not running (actual: " . attach_dead_msg . ")")
        AssertEq(attach_client.pid, 0, "Live AttachOnly error: pid cleared without restart")
        AssertTrue(!attach_client.IsProcessAlive(), "Live AttachOnly error: attach client has no live process")
        try {
            attach_client.Stop(300)
        } catch Error as attach_cleanup_err {
            FileAppend("[WARN] Live AttachOnly cleanup Stop() error: " . attach_cleanup_err.Message . "`n", "*", "UTF-8")
        }
    } finally {
        try {
            client.Stop(300)
        } catch Error as cleanup_err {
            FileAppend("[WARN] Live cleanup Stop() error: " . cleanup_err.Message . "`n", "*", "UTF-8")
        }
    }

    ; -------------------------------------------------------------------------
    ; 9-10. Live isolated ConfigStore E2E (legacy v3 migration + RPC wrappers)
    ; -------------------------------------------------------------------------
    tmp_cfg_dir := A_Temp . "\uclc_rpc_live_cfg_" . DllCall("GetCurrentProcessId", "UInt") . "_" . A_TickCount
    cfg_client := ""
    try {
        DirCreate(tmp_cfg_dir)

        legacy_cfg_json := '{"通用":{"DEBUG":1},"General":{"Startup":1},"Everything":{"Path":"C:\\Tools\\Everything.exe"}}'
        legacy_state_json := '{"LastCheckTime":"20261229010000","AvailableUpdateVersion":"v3.3.0"}'
        FileAppend(legacy_cfg_json, tmp_cfg_dir . "\config.json", "UTF-8-RAW")
        FileAppend(legacy_state_json, tmp_cfg_dir . "\.state", "UTF-8-RAW")

        cfg_pipe := Format("uclc-rpc-cfg-test-{}-{}", cur_pid, DllCall("kernel32\GetTickCount64", "UInt64"))
        cfg_client := UclcRpcClient({
            exe_path: default_exe,
            pipe_name: cfg_pipe,
            config_dir: tmp_cfg_dir
        })
        AssertTrue(cfg_client.Start(), "Live ConfigStore: cfg_client.Start() launches core with --config-dir")
        AssertTrue(cfg_client.pid > 0 && cfg_client.IsProcessAlive(), "Live ConfigStore: core process is alive")

        ; 9a. ConfigGet() verifies v3 -> v2 lossless migration and disk artifacts
        cfg := cfg_client.ConfigGet()
        AssertTrue(cfg is Map, "Live ConfigGet: result is Map")
        AssertEq(cfg.Has("schema_version") ? Integer(cfg["schema_version"]) : 0, 2, "Live ConfigGet: schema_version == 2")
        AssertTrue(cfg.Has("migrated_from_v3") && cfg["migrated_from_v3"], "Live ConfigGet: migrated_from_v3 is truthy")

        AssertTrue(cfg.Has("local") && cfg["local"] is Map, "Live ConfigGet: local object present")
        AssertEq(cfg["local"].Has("startup") ? Integer(cfg["local"]["startup"]) : -1, 1, "Live ConfigGet: local.startup == 1")
        AssertEq(cfg["local"].Has("everything_path") ? cfg["local"]["everything_path"] : "", "C:\Tools\Everything.exe", "Live ConfigGet: local.everything_path migrated")

        AssertTrue(cfg.Has("sync") && cfg["sync"] is Map, "Live ConfigGet: sync object present")
        AssertTrue(cfg["sync"].Has("general") && cfg["sync"]["general"] is Map, "Live ConfigGet: sync.general object present")
        AssertEq(cfg["sync"]["general"].Has("debug") ? Integer(cfg["sync"]["general"]["debug"]) : -1, 1, "Live ConfigGet: sync.general.debug == 1 (migrated from 通用.DEBUG)")
        AssertTrue(!cfg["sync"].Has("通用"), "Live ConfigGet: legacy Chinese section 通用 removed from sync")

        AssertTrue(cfg.Has("effective") && cfg["effective"] is Map, "Live ConfigGet: effective object present")
        AssertEq(cfg["effective"]["general"].Has("debug") ? Integer(cfg["effective"]["general"]["debug"]) : -1, 1, "Live ConfigGet: effective.general.debug == 1")
        AssertEq(cfg["effective"]["general"].Has("startup") ? Integer(cfg["effective"]["general"]["startup"]) : -1, 1, "Live ConfigGet: effective.general.startup == 1")
        AssertEq(cfg["effective"]["Everything"].Has("Path") ? cfg["effective"]["Everything"]["Path"] : "", "C:\Tools\Everything.exe", "Live ConfigGet: effective.Everything.Path == C:\Tools\Everything.exe")

        AssertTrue(!FileExist(tmp_cfg_dir . "\.state"), "Live Migration: legacy .state removed")
        AssertTrue(FileExist(tmp_cfg_dir . "\.state.migrated.bak") != "", "Live Migration: .state.migrated.bak exists")
        AssertTrue(DirExist(tmp_cfg_dir . "\backups\v3-pre-migration") != "", "Live Migration: backups\v3-pre-migration exists")
        AssertTrue(FileExist(tmp_cfg_dir . "\local.json") != "", "Live Migration: local.json exists")

        disk_local_migration := JSON.parse(FileRead(tmp_cfg_dir . "\local.json", "UTF-8"))
        AssertTrue(disk_local_migration.Has("updater_state") && disk_local_migration["updater_state"] is Map, "Live Migration: local.json contains updater_state Map on disk")
        if (disk_local_migration.Has("updater_state") && disk_local_migration["updater_state"] is Map) {
            AssertEq(disk_local_migration["updater_state"].Has("LastCheckTime") ? disk_local_migration["updater_state"]["LastCheckTime"] : "", "20261229010000", "Live Migration: .state LastCheckTime moved into local.json.updater_state")
            AssertEq(disk_local_migration["updater_state"].Has("AvailableUpdateVersion") ? disk_local_migration["updater_state"]["AvailableUpdateVersion"] : "", "v3.3.0", "Live Migration: .state AvailableUpdateVersion moved into local.json.updater_state")
        }

        ; 9b. ConfigGetUpdaterState()
        st := cfg_client.ConfigGetUpdaterState()
        AssertTrue(st is Map && st.Has("updater_state") && st["updater_state"] is Map, "Live UpdaterState: result contains updater_state Map")
        AssertEq(st["updater_state"].Has("LastCheckTime") ? st["updater_state"]["LastCheckTime"] : "", "20261229010000", "Live UpdaterState: LastCheckTime migrated")
        AssertEq(st["updater_state"].Has("AvailableUpdateVersion") ? st["updater_state"]["AvailableUpdateVersion"] : "", "v3.3.0", "Live UpdaterState: AvailableUpdateVersion migrated")

        ; 9c. ConfigSetUpdaterState() deletion via empty value
        set_st := cfg_client.ConfigSetUpdaterState("AvailableUpdateVersion", "")
        AssertTrue(set_st is Map && set_st.Has("updater_state") && set_st["updater_state"] is Map, "Live SetUpdaterState: result contains updater_state Map")
        AssertTrue(!set_st["updater_state"].Has("AvailableUpdateVersion"), "Live SetUpdaterState: AvailableUpdateVersion deleted in response")
        st2 := cfg_client.ConfigGetUpdaterState()
        AssertTrue(!st2["updater_state"].Has("AvailableUpdateVersion"), "Live SetUpdaterState: re-query confirms AvailableUpdateVersion deleted")
        AssertEq(st2["updater_state"].Has("LastCheckTime") ? st2["updater_state"]["LastCheckTime"] : "", "20261229010000", "Live SetUpdaterState: LastCheckTime preserved")

        ; 9d. ConfigPatch() updates both sync and local layers and persists to disk
        patch_res := cfg_client.ConfigPatch(Map("general", Map("debug", 0)), Map("startup", 0))
        AssertTrue(patch_res is Map, "Live ConfigPatch: result is Map")
        AssertEq(Integer(patch_res["sync"]["general"]["debug"]), 0, "Live ConfigPatch: response sync.general.debug == 0")
        AssertEq(Integer(patch_res["local"]["startup"]), 0, "Live ConfigPatch: response local.startup == 0")

        cfg2 := cfg_client.ConfigGet()
        AssertEq(Integer(cfg2["sync"]["general"]["debug"]), 0, "Live ConfigPatch: re-query sync.general.debug == 0")
        AssertEq(Integer(cfg2["local"]["startup"]), 0, "Live ConfigPatch: re-query local.startup == 0")
        AssertEq(Integer(cfg2["effective"]["general"]["debug"]), 0, "Live ConfigPatch: re-query effective.general.debug == 0")
        AssertEq(Integer(cfg2["effective"]["general"]["startup"]), 0, "Live ConfigPatch: re-query effective.general.startup == 0")
        AssertEq(cfg2["local"]["everything_path"], "C:\Tools\Everything.exe", "Live ConfigPatch: unmodified local.everything_path preserved")

        disk_cfg := JSON.parse(FileRead(tmp_cfg_dir . "\config.json", "UTF-8"))
        disk_local := JSON.parse(FileRead(tmp_cfg_dir . "\local.json", "UTF-8"))
        AssertEq(Integer(disk_cfg["general"]["debug"]), 0, "Live ConfigPatch: config.json on disk persisted general.debug == 0")
        AssertEq(Integer(disk_local["startup"]), 0, "Live ConfigPatch: local.json on disk persisted startup == 0")
        AssertTrue(!disk_local["updater_state"].Has("AvailableUpdateVersion"), "Live SetUpdaterState: local.json on disk persisted deletion")

        ; 9e. ConfigPatch(replace) wholesale replaces AutoIME and deletes omitted AUTOCAD rule
        seed_autoime := cfg_client.ConfigPatch(Map("AutoIME", Map("Enabled", 1, "AUTOCAD", "acad.exe", "CATIA", "CNEXT.exe")), "")
        AssertTrue(seed_autoime is Map, "Live ConfigPatch(replace seed): result is Map")
        seed_autoime_section := (seed_autoime is Map && seed_autoime.Has("sync") && seed_autoime["sync"] is Map && seed_autoime["sync"].Has("AutoIME") && seed_autoime["sync"]["AutoIME"] is Map) ? seed_autoime["sync"]["AutoIME"] : Map()
        AssertEq(seed_autoime_section.Has("AUTOCAD") ? seed_autoime_section["AUTOCAD"] : "", "acad.exe", "Live ConfigPatch(replace seed): AutoIME.AUTOCAD seeded")
        AssertEq(seed_autoime_section.Has("CATIA") ? seed_autoime_section["CATIA"] : "", "CNEXT.exe", "Live ConfigPatch(replace seed): AutoIME.CATIA seeded")

        replace_res := cfg_client.ConfigPatch(Map("AutoIME", Map("Enabled", 1, "CATIA", "CNEXT.exe")), "", 0, ["AutoIME"])
        AssertTrue(replace_res is Map, "Live ConfigPatch(replace): result is Map")
        replace_autoime := (replace_res is Map && replace_res.Has("sync") && replace_res["sync"] is Map && replace_res["sync"].Has("AutoIME") && replace_res["sync"]["AutoIME"] is Map) ? replace_res["sync"]["AutoIME"] : Map()
        AssertEq(replace_autoime.Has("Enabled") ? Integer(replace_autoime["Enabled"]) : -1, 1, "Live ConfigPatch(replace): response AutoIME.Enabled == 1")
        AssertEq(replace_autoime.Has("CATIA") ? replace_autoime["CATIA"] : "", "CNEXT.exe", "Live ConfigPatch(replace): response AutoIME.CATIA == CNEXT.exe")
        AssertTrue(!replace_autoime.Has("AUTOCAD"), "Live ConfigPatch(replace): response AutoIME.AUTOCAD deleted")

        cfg3 := cfg_client.ConfigGet()
        AssertTrue(cfg3 is Map, "Live ConfigPatch(replace): ConfigGet result is Map")
        cfg3_autoime := (cfg3 is Map && cfg3.Has("sync") && cfg3["sync"] is Map && cfg3["sync"].Has("AutoIME") && cfg3["sync"]["AutoIME"] is Map) ? cfg3["sync"]["AutoIME"] : Map()
        AssertEq(cfg3_autoime.Has("Enabled") ? Integer(cfg3_autoime["Enabled"]) : -1, 1, "Live ConfigPatch(replace): ConfigGet AutoIME.Enabled == 1")
        AssertEq(cfg3_autoime.Has("CATIA") ? cfg3_autoime["CATIA"] : "", "CNEXT.exe", "Live ConfigPatch(replace): ConfigGet AutoIME.CATIA persisted")
        AssertTrue(!cfg3_autoime.Has("AUTOCAD"), "Live ConfigPatch(replace): ConfigGet AutoIME.AUTOCAD deleted")
        AssertEq((cfg3 is Map && cfg3.Has("sync") && cfg3["sync"].Has("general") && cfg3["sync"]["general"].Has("debug")) ? Integer(cfg3["sync"]["general"]["debug"]) : -1, 0, "Live ConfigPatch(replace): unrelated general.debug preserved")

        disk_cfg_after_replace := JSON.parse(FileRead(tmp_cfg_dir . "\config.json", "UTF-8"))
        disk_autoime := (disk_cfg_after_replace.Has("AutoIME") && disk_cfg_after_replace["AutoIME"] is Map) ? disk_cfg_after_replace["AutoIME"] : Map()
        AssertTrue(!disk_autoime.Has("AUTOCAD"), "Live ConfigPatch(replace): config.json on disk omitted AutoIME.AUTOCAD deleted")

        ; 10. CommandsGet() & CommandsSave() cross-process round-trip
        cmds0 := cfg_client.CommandsGet()
        AssertTrue(cmds0 is Map && cmds0.Has("commands") && cmds0["commands"] is Map, "Live CommandsGet: initial result contains commands Map")
        AssertEq(cmds0["commands"].Count, 0, "Live CommandsGet: initial commands map is empty")

        save_cmds_res := cfg_client.CommandsSave(Map("Part", [Map("cmd", "Pad", "aliases", ["凸台"], "hotkeys", [], "desc", "   ")]))
        AssertTrue(save_cmds_res is Map && save_cmds_res.Has("ok") && save_cmds_res["ok"], "Live CommandsSave: ok is truthy")

        cmds1 := cfg_client.CommandsGet()
        AssertTrue(cmds1["commands"].Has("Part") && cmds1["commands"]["Part"] is Array && cmds1["commands"]["Part"].Length == 1, "Live CommandsSave: re-query has Part command entry")
        first_cmd := cmds1["commands"]["Part"][1]
        AssertEq(first_cmd["cmd"], "Pad", "Live CommandsSave: cmd == Pad")
        AssertEq(first_cmd["aliases"][1], "凸台", "Live CommandsSave: UTF-8 Chinese alias preserved")
        AssertTrue(!first_cmd.Has("hotkeys"), "Live CommandsSave: empty hotkeys stripped")
        AssertTrue(!first_cmd.Has("desc"), "Live CommandsSave: blank desc stripped")

        cfg_shutdown_pid := cfg_client.pid
        cfg_shut_res := cfg_client.Shutdown()
        AssertTrue(cfg_shut_res is Map && cfg_shut_res.Has("shutting_down") && cfg_shut_res["shutting_down"], "Live ConfigStore Shutdown: shutting_down is truthy")
        AssertTrue(_WaitPidDead(cfg_shutdown_pid, 2000), "Live ConfigStore Shutdown: core process exits within 2000ms")
    } finally {
        if (IsObject(cfg_client)) {
            try {
                cfg_client.Stop(300)
            } catch Error as cfg_cleanup_err {
                FileAppend("[WARN] Live ConfigStore cleanup Stop() error: " . cfg_cleanup_err.Message . "`n", "*", "UTF-8")
            }
        }
        if (DirExist(tmp_cfg_dir)) {
            try {
                DirDelete(tmp_cfg_dir, true)
            } catch Error as dir_cleanup_err {
                FileAppend("[WARN] Live ConfigStore cleanup DirDelete() error: " . dir_cleanup_err.Message . "`n", "*", "UTF-8")
            }
        }
    }
}
