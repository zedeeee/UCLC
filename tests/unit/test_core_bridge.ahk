#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

#Include "..\..\src\shell\CoreBridge.ahk"

; Unit & live integration tests for UclcCoreBridge.
; Zero GUI / zero popups. Live tests auto-run when bin\uclc-core.exe exists
; (or fail closed when UCLC_REQUIRE_LIVE_CORE=1).

OnError(_TestOnError)

g_passed := 0
g_failed := 0

_RunAllTests()
FileAppend(Format("[SUMMARY] test_core_bridge: {} passed, {} failed`n", g_passed, g_failed), "*", "UTF-8")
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

_ReturnMockClient(holder, opts, client) {
    holder["opts"] := opts
    holder["client"] := client
    return client
}

_RunAllTests() {
    ; =========================================================================
    ; 1. Missing exe_path: Start() fails closed without throwing (offline)
    ; =========================================================================
    missing_exe := A_Temp . "\uclc_core_bridge_missing_" . DllCall("GetCurrentProcessId", "UInt") . "_" . A_TickCount . "\uclc-core.exe"
    missing_bridge := UclcCoreBridge({ exe_path: missing_exe })
    AssertEq(missing_bridge.Start(), false, "Missing exe: Start() returns false without throwing")
    AssertTrue(!missing_bridge.IsAvailable(), "Missing exe: IsAvailable() is false")
    AssertTrue(InStr(missing_bridge.GetLastError(), "uclc-core.exe not found:") > 0, "Missing exe: GetLastError() reports not found")
    missing_status := missing_bridge.GetStatus()
    AssertTrue(!missing_status.available, "Missing exe: GetStatus().available is false")
    AssertEq(missing_status.pid, 0, "Missing exe: GetStatus().pid == 0")
    missing_get := missing_bridge.GetUpdaterState("LastCheckTime", "def")
    AssertEq(missing_get.ok, false, "Missing exe: GetUpdaterState().ok == false")
    AssertEq(missing_get.fallback, true, "Missing exe: GetUpdaterState().fallback == true")
    AssertEq(missing_get.value, "def", "Missing exe: GetUpdaterState().value == default")
    AssertEq(missing_get.error, missing_bridge.GetLastError(), "Missing exe: GetUpdaterState().error mirrors last error")
    missing_set := missing_bridge.SetUpdaterState("LastCheckTime", "20261229162000")
    AssertEq(missing_set.ok, false, "Missing exe: SetUpdaterState().ok == false")
    AssertEq(missing_set.fallback, true, "Missing exe: SetUpdaterState().fallback == true")
    missing_cfg := missing_bridge.GetConfig()
    AssertEq(missing_cfg.ok, false, "Missing exe: GetConfig().ok == false")
    AssertEq(missing_cfg.fallback, true, "Missing exe: GetConfig().fallback == true")
    missing_patch := missing_bridge.PatchConfig(Map("general", Map("debug", 1)), Map("startup", 1))
    AssertEq(missing_patch.ok, false, "Missing exe: PatchConfig().ok == false")
    AssertEq(missing_patch.fallback, true, "Missing exe: PatchConfig().fallback == true")
    missing_cmds := missing_bridge.GetCommands()
    AssertEq(missing_cmds.ok, false, "Missing exe: GetCommands().ok == false")
    AssertEq(missing_cmds.fallback, true, "Missing exe: GetCommands().fallback == true")
    missing_save := missing_bridge.SaveCommands(Map())
    AssertEq(missing_save.ok, false, "Missing exe: SaveCommands().ok == false")
    AssertEq(missing_save.fallback, true, "Missing exe: SaveCommands().fallback == true")
    missing_bridge.Shutdown()
    AssertTrue(!missing_bridge.IsAvailable(), "Missing exe: Shutdown() on never-started bridge is safe")

    ; =========================================================================
    ; 2. Mock client_factory happy path (offline)
    ; =========================================================================
    holder_happy := Map("opts", "", "client", "")
    mock_client := MockCoreClient()
    factory_happy := (opts) => _ReturnMockClient(holder_happy, opts, mock_client)
    mock_bridge := UclcCoreBridge({
        config_dir: "C:\\Temp\\uclc_mock_cfg",
        pipe_name: "uclc-mock-pipe",
        client_factory: factory_happy
    })
    AssertEq(mock_bridge.Start(), true, "Mock happy: Start() returns true")
    AssertTrue(mock_bridge.IsAvailable(), "Mock happy: IsAvailable() is true after Start")
    AssertEq(mock_bridge.GetLastError(), "", "Mock happy: GetLastError() is empty after Start")
    AssertTrue(holder_happy["opts"] is Map, "Mock happy: factory receives normalized opts Map")
    AssertEq(holder_happy["opts"].Has("config_dir") ? holder_happy["opts"]["config_dir"] : "", "C:\\Temp\\uclc_mock_cfg", "Mock happy: factory receives config_dir")
    AssertEq(holder_happy["opts"].Has("pipe_name") ? holder_happy["opts"]["pipe_name"] : "", "uclc-mock-pipe", "Mock happy: factory receives pipe_name")
    AssertTrue(mock_client.started, "Mock happy: client.Start() invoked")
    AssertEq(mock_client.ping_count, 1, "Mock happy: client.Ping() invoked during Start")
    mock_status := mock_bridge.GetStatus()
    AssertTrue(mock_status.available, "Mock happy: GetStatus().available is true")
    AssertEq(mock_status.pid, 4242, "Mock happy: GetStatus().pid mirrors client.pid")
    AssertEq(mock_status.last_error, "", "Mock happy: GetStatus().last_error is empty")

    set_res := mock_bridge.SetUpdaterState("LastCheckTime", "20261229162000")
    AssertEq(set_res.ok, true, "Mock happy: SetUpdaterState().ok == true")
    AssertEq(set_res.fallback, false, "Mock happy: SetUpdaterState().fallback == false")
    AssertEq(set_res.error, "", "Mock happy: SetUpdaterState().error == ''")
    AssertEq(mock_client.last_set_key, "LastCheckTime", "Mock happy: client received updater key")
    AssertEq(mock_client.last_set_value, "20261229162000", "Mock happy: client received updater value")
    get_res := mock_bridge.GetUpdaterState("LastCheckTime", "def")
    AssertEq(get_res.ok, true, "Mock happy: GetUpdaterState().ok == true")
    AssertEq(get_res.fallback, false, "Mock happy: GetUpdaterState().fallback == false")
    AssertEq(get_res.value, "20261229162000", "Mock happy: GetUpdaterState().value matches")
    AssertEq(get_res.error, "", "Mock happy: GetUpdaterState().error == ''")
    get_default_res := mock_bridge.GetUpdaterState("MissingKey", "def")
    AssertEq(get_default_res.ok, true, "Mock happy: GetUpdaterState(missing).ok == true")
    AssertEq(get_default_res.fallback, false, "Mock happy: GetUpdaterState(missing).fallback == false")
    AssertEq(get_default_res.value, "def", "Mock happy: GetUpdaterState(missing).value == default")
    set_empty_res := mock_bridge.SetUpdaterState("LastCheckTime", "")
    AssertEq(set_empty_res.ok, true, "Mock happy: SetUpdaterState(empty).ok == true")
    get_after_delete := mock_bridge.GetUpdaterState("LastCheckTime", "empty")
    AssertEq(get_after_delete.ok, true, "Mock happy: GetUpdaterState(after delete).ok == true")
    AssertEq(get_after_delete.value, "empty", "Mock happy: GetUpdaterState(after delete).value == default")

    cfg_res := mock_bridge.GetConfig()
    AssertEq(cfg_res.ok, true, "Mock happy: GetConfig().ok == true")
    AssertEq(cfg_res.fallback, false, "Mock happy: GetConfig().fallback == false")
    AssertTrue(cfg_res.data is Map, "Mock happy: GetConfig().data is Map")
    AssertEq(cfg_res.data["schema_version"], 2, "Mock happy: GetConfig().data.schema_version == 2")
    patch_res := mock_bridge.PatchConfig(Map("general", Map("debug", 1)), Map("startup", 1))
    AssertEq(patch_res.ok, true, "Mock happy: PatchConfig().ok == true")
    AssertEq(patch_res.fallback, false, "Mock happy: PatchConfig().fallback == false")
    AssertTrue(patch_res.data is Map, "Mock happy: PatchConfig().data is Map")
    AssertTrue(mock_client.last_sync_patch is Map, "Mock happy: PatchConfig forwarded sync patch")
    AssertEq(mock_client.last_sync_patch["general"]["debug"], 1, "Mock happy: sync patch general.debug == 1")
    AssertTrue(mock_client.last_local_patch is Map, "Mock happy: PatchConfig forwarded local patch")
    AssertEq(mock_client.last_local_patch["startup"], 1, "Mock happy: local patch startup == 1")
    cfg_after := mock_bridge.GetConfig()
    AssertEq(cfg_after.ok, true, "Mock happy: GetConfig(after patch).ok == true")
    AssertEq(cfg_after.data["sync"]["general"]["debug"], 1, "Mock happy: config reflects sync patch")
    AssertEq(cfg_after.data["local"]["startup"], 1, "Mock happy: config reflects local patch")
    AssertEq(cfg_after.data["effective"]["general"]["debug"], 1, "Mock happy: effective reflects sync patch")
    AssertEq(cfg_after.data["effective"]["general"]["startup"], 1, "Mock happy: effective reflects local patch")
    AssertEq(mock_client.last_replace_sections, "", "Mock happy: 2-arg PatchConfig leaves replace_sections empty")

    patch_replace_res := mock_bridge.PatchConfig(Map("AutoIME", Map("Enabled", 1, "CATIA", "CNEXT.exe")), "", ["AutoIME"])
    AssertEq(patch_replace_res.ok, true, "Mock happy: PatchConfig(replace).ok == true")
    AssertEq(patch_replace_res.fallback, false, "Mock happy: PatchConfig(replace).fallback == false")
    AssertTrue(mock_client.last_replace_sections is Array, "Mock happy: PatchConfig(replace) forwarded replace_sections as Array")
    AssertEq(mock_client.last_replace_sections.Length, 1, "Mock happy: replace_sections has 1 section")
    AssertEq(mock_client.last_replace_sections[1], "AutoIME", "Mock happy: replace_sections[1] == AutoIME")

    cmds_res := mock_bridge.GetCommands()
    AssertEq(cmds_res.ok, true, "Mock happy: GetCommands().ok == true")
    AssertEq(cmds_res.fallback, false, "Mock happy: GetCommands().fallback == false")
    AssertTrue(cmds_res.data is Map, "Mock happy: GetCommands().data is Map")
    save_res := mock_bridge.SaveCommands(Map("Part", [Map("cmd", "Pad")]))
    AssertEq(save_res.ok, true, "Mock happy: SaveCommands().ok == true")
    AssertEq(save_res.fallback, false, "Mock happy: SaveCommands().fallback == false")
    AssertTrue(save_res.data is Map && save_res.data.Has("ok") && save_res.data["ok"], "Mock happy: SaveCommands().data reports ok")
    AssertTrue(mock_client.last_saved_commands is Map, "Mock happy: SaveCommands forwarded commands map")

    mock_bridge.Shutdown()
    AssertTrue(!mock_bridge.IsAvailable(), "Mock happy: IsAvailable() false after Shutdown")
    AssertTrue(mock_client.stopped, "Mock happy: client.Stop() invoked on Shutdown")
    AssertEq(mock_bridge.GetStatus().pid, 0, "Mock happy: GetStatus().pid == 0 after Shutdown")
    after_shutdown := mock_bridge.GetUpdaterState("LastCheckTime", "def")
    AssertEq(after_shutdown.ok, false, "Mock happy: GetUpdaterState after Shutdown .ok == false")
    AssertEq(after_shutdown.fallback, true, "Mock happy: GetUpdaterState after Shutdown .fallback == true")
    AssertEq(after_shutdown.value, "def", "Mock happy: GetUpdaterState after Shutdown .value == default")

    ; =========================================================================
    ; 3. Mock failures degrade gracefully (offline)
    ; =========================================================================
    holder_ping := Map("opts", "", "client", "")
    ping_client := MockCoreClient()
    ping_client.ping_error := "mock ping failure"
    factory_ping := (opts) => _ReturnMockClient(holder_ping, opts, ping_client)
    ping_bridge := UclcCoreBridge({ client_factory: factory_ping })
    AssertEq(ping_bridge.Start(), false, "Mock Ping throw: Start() returns false")
    AssertTrue(!ping_bridge.IsAvailable(), "Mock Ping throw: IsAvailable() is false")
    AssertEq(ping_bridge.GetLastError(), "mock ping failure", "Mock Ping throw: GetLastError() captures ping error")
    AssertTrue(ping_client.stopped, "Mock Ping throw: failed Start() stops client")
    ping_status := ping_bridge.GetStatus()
    AssertTrue(!ping_status.available, "Mock Ping throw: GetStatus().available is false")
    AssertEq(ping_status.pid, 0, "Mock Ping throw: GetStatus().pid == 0")
    ping_get := ping_bridge.GetUpdaterState("LastCheckTime", "def")
    AssertEq(ping_get.ok, false, "Mock Ping throw: GetUpdaterState().ok == false")
    AssertEq(ping_get.fallback, true, "Mock Ping throw: GetUpdaterState().fallback == true")
    AssertEq(ping_get.value, "def", "Mock Ping throw: GetUpdaterState().value == default")
    AssertEq(ping_get.error, "mock ping failure", "Mock Ping throw: GetUpdaterState().error surfaces ping error")
    ping_bridge.Shutdown()

    holder_updater := Map("opts", "", "client", "")
    updater_client := MockCoreClient()
    updater_client.updater_error := "mock updater state failure"
    factory_updater := (opts) => _ReturnMockClient(holder_updater, opts, updater_client)
    updater_bridge := UclcCoreBridge({ client_factory: factory_updater })
    AssertEq(updater_bridge.Start(), true, "Mock updater throw: Start() succeeds when Ping succeeds")
    AssertTrue(updater_bridge.IsAvailable(), "Mock updater throw: IsAvailable() is true")
    updater_get := updater_bridge.GetUpdaterState("LastCheckTime", "def")
    AssertEq(updater_get.ok, false, "Mock updater throw: GetUpdaterState().ok == false")
    AssertEq(updater_get.fallback, true, "Mock updater throw: GetUpdaterState().fallback == true")
    AssertEq(updater_get.value, "def", "Mock updater throw: GetUpdaterState().value == default")
    AssertEq(updater_get.error, "mock updater state failure", "Mock updater throw: GetUpdaterState().error surfaces error")
    AssertEq(updater_bridge.GetLastError(), "mock updater state failure", "Mock updater throw: GetLastError() updated")
    AssertTrue(updater_bridge.IsAvailable(), "Mock updater throw: bridge stays available for other RPCs")
    updater_cfg := updater_bridge.GetConfig()
    AssertEq(updater_cfg.ok, true, "Mock updater throw: GetConfig() still works")
    AssertEq(updater_cfg.fallback, false, "Mock updater throw: GetConfig().fallback == false")
    updater_bridge.Shutdown()
    AssertTrue(!updater_bridge.IsAvailable(), "Mock updater throw: Shutdown() clears availability")

    ; =========================================================================
    ; 3b. Mock client_factory failure paths (offline)
    ; =========================================================================
    bad_factory := (opts) => ""
    bad_factory_bridge := UclcCoreBridge({ client_factory: bad_factory })
    AssertEq(bad_factory_bridge.Start(), false, "Bad factory: Start() returns false")
    AssertTrue(!bad_factory_bridge.IsAvailable(), "Bad factory: IsAvailable() is false")
    AssertTrue(InStr(bad_factory_bridge.GetLastError(), "client_factory") > 0, "Bad factory: GetLastError() mentions client_factory")
    bad_factory_bridge.Shutdown()

    holder_start_false := Map("opts", "", "client", "")
    start_false_client := MockCoreClient()
    start_false_client.start_returns_false := true
    factory_start_false := (opts) => _ReturnMockClient(holder_start_false, opts, start_false_client)
    start_false_bridge := UclcCoreBridge({ client_factory: factory_start_false })
    AssertEq(start_false_bridge.Start(), false, "Start false: Start() returns false")
    AssertTrue(!start_false_bridge.IsAvailable(), "Start false: IsAvailable() is false")
    AssertTrue(InStr(start_false_bridge.GetLastError(), "mock start failed") > 0, "Start false: GetLastError() surfaces mock start failure")
    AssertTrue(start_false_client.stop_calls >= 1, "Start false: client.Stop() invoked after failed Start")
    start_false_bridge.Shutdown()

    ; =========================================================================
    ; 4. Live integration test (when bin\uclc-core.exe exists)
    ; =========================================================================
    default_exe := UclcRpcClient.ResolveDefaultExePath()
    if (!FileExist(default_exe)) {
        if (EnvGet("UCLC_REQUIRE_LIVE_CORE") == "1") {
            AssertTrue(false, "UCLC_REQUIRE_LIVE_CORE=1 but bin\uclc-core.exe not found at '" . default_exe . "'")
            return
        }
        FileAppend("[SKIP] bin\uclc-core.exe not found at '" . default_exe . "'; skipping live CoreBridge tests`n", "*", "UTF-8")
        return
    }

    tmp_cfg_dir := A_Temp . "\uclc_core_bridge_live_cfg_" . DllCall("GetCurrentProcessId", "UInt") . "_" . A_TickCount
    bridge := ""
    try {
        DirCreate(tmp_cfg_dir)
        bridge := UclcCoreBridge({ config_dir: tmp_cfg_dir })
        AssertEq(bridge.Start(), true, "Live Bridge: Start() launches core and confirms ping")
        AssertTrue(bridge.IsAvailable(), "Live Bridge: IsAvailable() is true after Start")
        status0 := bridge.GetStatus()
        AssertTrue(status0.available, "Live Bridge: GetStatus().available is true")
        live_pid := status0.pid
        AssertTrue(live_pid > 0, "Live Bridge: GetStatus().pid > 0")

        set1 := bridge.SetUpdaterState("LastCheckTime", "20261229162000")
        AssertTrue((set1.ok && !set1.fallback && set1.error == ""), "Live Bridge: SetUpdaterState LastCheckTime succeeds")
        get1 := bridge.GetUpdaterState("LastCheckTime")
        AssertTrue((get1.ok && !get1.fallback && get1.error == ""), "Live Bridge: GetUpdaterState LastCheckTime succeeds")
        AssertEq(get1.value, "20261229162000", "Live Bridge: GetUpdaterState returns persisted LastCheckTime")
        AssertTrue(!FileExist(tmp_cfg_dir . "\.state"), "Live Bridge: zero .state file created")
        AssertTrue(FileExist(tmp_cfg_dir . "\local.json") != "", "Live Bridge: local.json exists")

        set2 := bridge.SetUpdaterState("LastCheckTime", "")
        AssertTrue((set2.ok && !set2.fallback && set2.error == ""), "Live Bridge: SetUpdaterState empty deletes key")
        get2 := bridge.GetUpdaterState("LastCheckTime", "empty")
        AssertTrue((get2.ok && !get2.fallback && get2.error == ""), "Live Bridge: GetUpdaterState after delete succeeds")
        AssertEq(get2.value, "empty", "Live Bridge: GetUpdaterState returns default after delete")

        patch1 := bridge.PatchConfig(Map("general", Map("debug", 1)), Map("startup", 1))
        AssertTrue((patch1.ok && !patch1.fallback && patch1.error == ""), "Live Bridge: PatchConfig succeeds")
        cfg_live := bridge.GetConfig()
        AssertTrue((cfg_live.ok && !cfg_live.fallback && cfg_live.error == ""), "Live Bridge: GetConfig succeeds")
        AssertTrue(cfg_live.data is Map, "Live Bridge: GetConfig().data is Map")
        if (cfg_live.data is Map) {
            sync_ok := cfg_live.data.Has("sync") && cfg_live.data["sync"] is Map && cfg_live.data["sync"].Has("general") && cfg_live.data["sync"]["general"] is Map
            AssertEq((sync_ok ? Integer(cfg_live.data["sync"]["general"].Has("debug") ? cfg_live.data["sync"]["general"]["debug"] : -1) : -1), 1, "Live Bridge: GetConfig sync.general.debug == 1")
            local_ok := cfg_live.data.Has("local") && cfg_live.data["local"] is Map && cfg_live.data["local"].Has("startup")
            AssertEq((local_ok ? Integer(cfg_live.data["local"]["startup"]) : -1), 1, "Live Bridge: GetConfig local.startup == 1")
            eff_ok := cfg_live.data.Has("effective") && cfg_live.data["effective"] is Map && cfg_live.data["effective"].Has("general") && cfg_live.data["effective"]["general"] is Map
            AssertEq((eff_ok ? Integer(cfg_live.data["effective"]["general"].Has("debug") ? cfg_live.data["effective"]["general"]["debug"] : -1) : -1), 1, "Live Bridge: GetConfig effective.general.debug == 1")
            AssertEq((eff_ok ? Integer(cfg_live.data["effective"]["general"].Has("startup") ? cfg_live.data["effective"]["general"]["startup"] : -1) : -1), 1, "Live Bridge: GetConfig effective.general.startup == 1")
        }

        bridge.Shutdown()
        AssertTrue(!bridge.IsAvailable(), "Live Bridge: IsAvailable() false after Shutdown")
        AssertEq(bridge.GetStatus().pid, 0, "Live Bridge: GetStatus().pid == 0 after Shutdown")
        AssertTrue(_WaitPidDead(live_pid, 2000), "Live Bridge: daemon process exits after Shutdown")
    } finally {
        if (IsObject(bridge)) {
            try {
                bridge.Shutdown()
            } catch Error as cleanup_err {
                FileAppend("[WARN] Live CoreBridge cleanup Shutdown() error: " . cleanup_err.Message . "`n", "*", "UTF-8")
            }
        }
        if (DirExist(tmp_cfg_dir)) {
            try {
                DirDelete(tmp_cfg_dir, true)
            } catch Error as dir_cleanup_err {
                FileAppend("[WARN] Live CoreBridge cleanup DirDelete() error: " . dir_cleanup_err.Message . "`n", "*", "UTF-8")
            }
        }
    }
}

class MockCoreClient {
    pid := 4242
    started := false
    stopped := false
    stop_calls := 0
    ping_count := 0
    start_result := true
    start_returns_false := false
    start_error := ""
    _last_error := ""
    ping_error := ""
    updater_error := ""
    set_updater_error := ""
    config_error := ""
    patch_error := ""
    commands_error := ""
    save_commands_error := ""
    updater_state := ""
    config_data := ""
    commands_data := ""
    last_set_key := ""
    last_set_value := ""
    last_sync_patch := ""
    last_local_patch := ""
    last_replace_sections := ""
    last_saved_commands := ""

    __New() {
        this.updater_state := Map()
        this.config_data := Map(
            "schema_version", 2,
            "sync", Map("general", Map("debug", 0)),
            "local", Map("startup", 0),
            "effective", Map("general", Map("debug", 0, "startup", 0))
        )
        this.commands_data := Map()
    }

    Start() {
        if (this.start_error != "")
            throw Error(this.start_error)
        if (this.start_returns_false) {
            this._last_error := "mock start failed"
            return false
        }
        if (!this.start_result)
            return false
        this.started := true
        return true
    }

    Stop() {
        this.stopped := true
        this.stop_calls += 1
        return true
    }

    Ping() {
        this.ping_count += 1
        if (this.ping_error != "")
            throw Error(this.ping_error)
        return Map("pong", true)
    }

    ConfigGetUpdaterState() {
        if (this.updater_error != "")
            throw Error(this.updater_error)
        return Map("updater_state", this._CopyMap(this.updater_state))
    }

    ConfigSetUpdaterState(key, value := "") {
        if (this.set_updater_error != "")
            throw Error(this.set_updater_error)
        key_str := String(key)
        val_str := String(value)
        this.last_set_key := key_str
        this.last_set_value := val_str
        if (val_str == "") {
            if (this.updater_state.Has(key_str))
                this.updater_state.Delete(key_str)
        } else {
            this.updater_state[key_str] := val_str
        }
        return Map("updater_state", this._CopyMap(this.updater_state))
    }

    ConfigGet() {
        if (this.config_error != "")
            throw Error(this.config_error)
        return this.config_data
    }

    ConfigPatch(sync_patch := "", local_patch := "", timeout_ms := 0, replace_sections := "") {
        if (this.patch_error != "")
            throw Error(this.patch_error)
        this.last_sync_patch := sync_patch
        this.last_local_patch := local_patch
        this.last_replace_sections := replace_sections
        if (sync_patch is Map && sync_patch.Has("general") && sync_patch["general"] is Map) {
            debug_val := sync_patch["general"].Has("debug") ? sync_patch["general"]["debug"] : 0
            this.config_data["sync"]["general"]["debug"] := debug_val
            this.config_data["effective"]["general"]["debug"] := debug_val
        }
        if (local_patch is Map && local_patch.Has("startup")) {
            this.config_data["local"]["startup"] := local_patch["startup"]
            this.config_data["effective"]["general"]["startup"] := local_patch["startup"]
        }
        return this.config_data
    }

    CommandsGet() {
        if (this.commands_error != "")
            throw Error(this.commands_error)
        return Map("commands", this._CopyMap(this.commands_data))
    }

    CommandsSave(commands_map) {
        if (this.save_commands_error != "")
            throw Error(this.save_commands_error)
        this.last_saved_commands := commands_map
        this.commands_data := commands_map
        return Map("ok", true, "commands", commands_map)
    }

    _CopyMap(src) {
        dst := Map()
        for k, v in src
            dst[k] := v
        return dst
    }
}
