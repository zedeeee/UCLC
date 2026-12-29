#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

#Include "..\..\Lib\UCLC_Core.ahk"
#Include "..\..\src\shell\CoreBridge.ahk"

; Headless unit & live E2E tests for StateManager CoreBridge delegation (Phase 1B-3B).
; Zero GUI / zero popups / zero real AppData dependency.
; Live tests auto-run when bin\uclc-core.exe exists (or fail closed when UCLC_REQUIRE_LIVE_CORE=1).

OnError(_TestOnError)

g_passed := 0
g_failed := 0

_RunAllTests()
FileAppend(Format("[SUMMARY] test_state_manager_bridge: {} passed, {} failed`n", g_passed, g_failed), "*", "UTF-8")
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

_HasNoBom(path) {
    f := FileOpen(path, "r")
    try {
        buf := Buffer(3, 0)
        n := f.RawRead(buf, 3)
        if (n < 3)
            return true
        return !(NumGet(buf, 0, "UChar") == 0xEF && NumGet(buf, 1, "UChar") == 0xBB && NumGet(buf, 2, "UChar") == 0xBF)
    } finally {
        f.Close()
    }
}

_ResetState(dir) {
    AppSettings.DefaultConfigDir := dir
    StateManager._loaded := false
    StateManager._state_obj := Map()
}

_RunAllTests() {
    temp_root := A_Temp . "\uclc_state_bridge_test_" . DllCall("GetCurrentProcessId", "UInt") . "_" . A_TickCount
    orig_default_config_dir := AppSettings.DefaultConfigDir
    orig_bridge := StateManager._core_bridge
    orig_loaded := StateManager._loaded
    orig_state_obj := StateManager._state_obj

    try {
        DirCreate(temp_root)
        StateManager.AttachCoreBridge("")

        ; =====================================================================
        ; 1. Unattached legacy .state path
        ; =====================================================================
        dir_legacy := temp_root . "\legacy"
        DirCreate(dir_legacy)
        _ResetState(dir_legacy)
        StateManager.AttachCoreBridge("")
        AssertEq(StateManager._core_bridge, "", "Unattached: AttachCoreBridge('') clears bridge")

        StateManager.Set("LastCheckTime", "20261229162000")
        AssertEq(StateManager.Get("LastCheckTime"), "20261229162000", "Unattached: Set/Get round-trips value")
        AssertTrue(FileExist(dir_legacy . "\.state") != "", "Unattached: Set writes .state under DefaultConfigDir")
        AssertTrue(_HasNoBom(dir_legacy . "\.state"), "Unattached: .state written without BOM")
        legacy_disk := JSON.parse(FileRead(dir_legacy . "\.state", "UTF-8"))
        AssertEq(legacy_disk["LastCheckTime"], "20261229162000", "Unattached: .state JSON contains value")

        StateManager.Set("LastCheckTime", "")
        AssertEq(StateManager.Get("LastCheckTime", "fallback"), "fallback", "Unattached: Set empty removes key")
        legacy_disk2 := JSON.parse(FileRead(dir_legacy . "\.state", "UTF-8"))
        AssertTrue(!legacy_disk2.Has("LastCheckTime"), "Unattached: .state JSON key removed")
        AssertEq(StateManager.Get("MissingKey", "def"), "def", "Unattached: missing key returns default")

        ; =====================================================================
        ; 2a. Attached mock CoreBridge delegation (zero .state file)
        ; =====================================================================
        dir_delegate := temp_root . "\delegate"
        DirCreate(dir_delegate)
        mock_delegate := MockStateBridge()
        _ResetState(dir_delegate)
        StateManager.AttachCoreBridge(mock_delegate)
        AssertTrue(StateManager._HasLiveCoreBridge(), "Mock delegate: _HasLiveCoreBridge() is true")

        StateManager.Set("LastCheckTime", "20261229162000")
        AssertEq(mock_delegate.set_calls, 1, "Mock delegate: Set routes to bridge.SetUpdaterState")
        AssertEq(mock_delegate.store.Has("LastCheckTime") ? mock_delegate.store["LastCheckTime"] : "", "20261229162000", "Mock delegate: bridge store receives value")
        AssertEq(StateManager._loaded, false, "Mock delegate: Set does not call Init()")
        AssertEq(StateManager._state_obj.Has("LastCheckTime") ? StateManager._state_obj["LastCheckTime"] : "", "20261229162000", "Mock delegate: Set updates in-memory cache")

        AssertEq(StateManager.Get("LastCheckTime"), "20261229162000", "Mock delegate: Get routes to bridge.GetUpdaterState")
        AssertEq(mock_delegate.get_calls, 1, "Mock delegate: bridge.GetUpdaterState invoked once")
        AssertEq(StateManager._loaded, false, "Mock delegate: Get does not call Init()")

        StateManager.Set("LatestIsPreview", "1")
        AssertEq(StateManager.Get("LatestIsPreview"), "1", "Mock delegate: second key round-trips")

        StateManager.Set("LastCheckTime", "")
        AssertTrue(!mock_delegate.store.Has("LastCheckTime"), "Mock delegate: Set empty deletes key in bridge store")
        AssertTrue(!StateManager._state_obj.Has("LastCheckTime"), "Mock delegate: Set empty removes key from in-memory cache")
        AssertEq(StateManager.Get("LastCheckTime", "NONE"), "NONE", "Mock delegate: deleted key returns default")
        AssertEq(StateManager.Get("MissingKey", "def"), "def", "Mock delegate: missing key returns default")
        AssertTrue(!FileExist(dir_delegate . "\.state"), "Mock delegate: zero .state file created")

        ; =====================================================================
        ; 2b. Unavailable mock falls back to legacy .state
        ; =====================================================================
        dir_unavail := temp_root . "\unavail"
        DirCreate(dir_unavail)
        mock_unavail := MockStateBridge()
        mock_unavail.available := false
        _ResetState(dir_unavail)
        StateManager.AttachCoreBridge(mock_unavail)
        AssertTrue(!StateManager._HasLiveCoreBridge(), "Mock unavailable: _HasLiveCoreBridge() is false")

        StateManager.Set("LegacyKey", "legacyVal")
        AssertEq(mock_unavail.set_calls, 0, "Mock unavailable: Set does not call bridge")
        AssertTrue(FileExist(dir_unavail . "\.state") != "", "Mock unavailable: Set falls back to .state")
        unavail_disk := JSON.parse(FileRead(dir_unavail . "\.state", "UTF-8"))
        AssertEq(unavail_disk["LegacyKey"], "legacyVal", "Mock unavailable: .state persists fallback value")
        AssertEq(StateManager.Get("LegacyKey"), "legacyVal", "Mock unavailable: Get falls back to .state")
        AssertEq(mock_unavail.get_calls, 0, "Mock unavailable: Get does not call bridge")

        ; =====================================================================
        ; 2c. RPC fallback result ({ ok: false, fallback: true }) falls back to .state
        ; =====================================================================
        dir_fallback := temp_root . "\fallback"
        DirCreate(dir_fallback)
        mock_fallback := MockStateBridge()
        mock_fallback.fallback_mode := true
        _ResetState(dir_fallback)
        StateManager.AttachCoreBridge(mock_fallback)
        AssertTrue(StateManager._HasLiveCoreBridge(), "Mock RPC fallback: bridge still live")

        StateManager.Set("FallbackKey", "fbVal")
        AssertEq(mock_fallback.set_calls, 1, "Mock RPC fallback: Set attempts bridge first")
        AssertTrue(FileExist(dir_fallback . "\.state") != "", "Mock RPC fallback: Set falls back to .state")
        fallback_disk := JSON.parse(FileRead(dir_fallback . "\.state", "UTF-8"))
        AssertEq(fallback_disk["FallbackKey"], "fbVal", "Mock RPC fallback: .state persists value")

        AssertEq(StateManager.Get("FallbackKey", "def"), "fbVal", "Mock RPC fallback: Get falls back to .state")
        AssertEq(mock_fallback.get_calls, 1, "Mock RPC fallback: Get attempts bridge first")

        ; =====================================================================
        ; 2d. Throwing mock falls back to .state without crashing
        ; =====================================================================
        dir_throw := temp_root . "\throw"
        DirCreate(dir_throw)
        mock_throw := MockStateBridge()
        mock_throw.throw_get := true
        mock_throw.throw_set := true
        _ResetState(dir_throw)
        StateManager.AttachCoreBridge(mock_throw)

        StateManager.Set("ThrowKey", "throwVal")
        AssertEq(mock_throw.set_calls, 1, "Mock throw: Set attempts bridge and catches")
        AssertTrue(FileExist(dir_throw . "\.state") != "", "Mock throw: Set falls back to .state")
        throw_disk := JSON.parse(FileRead(dir_throw . "\.state", "UTF-8"))
        AssertEq(throw_disk["ThrowKey"], "throwVal", "Mock throw: .state persists value")

        AssertEq(StateManager.Get("ThrowKey", "def"), "throwVal", "Mock throw: Get falls back to .state")
        AssertEq(mock_throw.get_calls, 1, "Mock throw: Get attempts bridge and catches")

        ; =====================================================================
        ; 3. Live isolated uclc-core.exe E2E
        ; =====================================================================
        StateManager.AttachCoreBridge("")
        exe_path := UclcRpcClient.ResolveDefaultExePath()
        require_live := (EnvGet("UCLC_REQUIRE_LIVE_CORE") == "1")
        if (!FileExist(exe_path)) {
            if (require_live) {
                AssertTrue(false, "UCLC_REQUIRE_LIVE_CORE=1 but bin\uclc-core.exe not found at '" . exe_path . "'")
                return
            }
            FileAppend("[SKIP] bin\uclc-core.exe not found at '" . exe_path . "'; skipping live StateManager bridge tests`n", "*", "UTF-8")
            return
        }

        dir_live := temp_root . "\live"
        DirCreate(dir_live)
        unique_pipe := "uclc-state-bridge-" . DllCall("GetCurrentProcessId", "UInt") . "-" . A_TickCount
        bridge := ""
        try {
            bridge := UclcCoreBridge({ exe_path: exe_path, pipe_name: unique_pipe, config_dir: dir_live })
            AssertEq(bridge.Start(), true, "Live StateManager: UclcCoreBridge.Start() launches core")
            AssertTrue(bridge.IsAvailable(), "Live StateManager: bridge.IsAvailable() is true")

            _ResetState(dir_live)
            StateManager.AttachCoreBridge(bridge)
            AssertTrue(StateManager._HasLiveCoreBridge(), "Live StateManager: _HasLiveCoreBridge() is true")

            StateManager.Set("LastCheckTime", "20261229162000")
            StateManager.Set("AvailableUpdateVersion", "v9.9.9")
            StateManager.Set("LatestIsPreview", "1")
            AssertEq(StateManager.Get("LastCheckTime", ""), "20261229162000", "Live StateManager: LastCheckTime round-trips")
            AssertEq(StateManager.Get("AvailableUpdateVersion", ""), "v9.9.9", "Live StateManager: AvailableUpdateVersion round-trips")
            AssertEq(StateManager.Get("LatestIsPreview", "0"), "1", "Live StateManager: LatestIsPreview round-trips")

            StateManager.Set("AvailableUpdateVersion", "")
            AssertEq(StateManager.Get("AvailableUpdateVersion", "NONE"), "NONE", "Live StateManager: deleted key returns default")
            AssertEq(StateManager.Get("LastCheckTime", ""), "20261229162000", "Live StateManager: other keys preserved after delete")

            AssertTrue(!FileExist(dir_live . "\.state"), "Live StateManager: zero .state file created")
            AssertTrue(FileExist(dir_live . "\local.json") != "", "Live StateManager: local.json exists")

            local_disk := JSON.parse(FileRead(dir_live . "\local.json", "UTF-8"))
            AssertTrue(local_disk is Map && local_disk.Has("updater_state") && local_disk["updater_state"] is Map, "Live StateManager: local.json has updater_state Map")
            if (local_disk is Map && local_disk.Has("updater_state") && local_disk["updater_state"] is Map) {
                updater_state := local_disk["updater_state"]
                AssertEq(updater_state.Has("LastCheckTime") ? updater_state["LastCheckTime"] : "", "20261229162000", "Live StateManager: local.json updater_state persists LastCheckTime")
                AssertTrue(!updater_state.Has("AvailableUpdateVersion"), "Live StateManager: local.json updater_state removed AvailableUpdateVersion")
                AssertEq(updater_state.Has("LatestIsPreview") ? updater_state["LatestIsPreview"] : "", "1", "Live StateManager: local.json updater_state persists LatestIsPreview")
            }
        } finally {
            StateManager.AttachCoreBridge("")
            if (IsObject(bridge)) {
                try {
                    bridge.Shutdown()
                } catch Error as cleanup_err {
                    FileAppend("[WARN] Live StateManager cleanup Shutdown() error: " . cleanup_err.Message . "`n", "*", "UTF-8")
                }
            }
        }
    } finally {
        StateManager._core_bridge := orig_bridge
        AppSettings.DefaultConfigDir := orig_default_config_dir
        StateManager._loaded := orig_loaded
        StateManager._state_obj := orig_state_obj
        if DirExist(temp_root) {
            try {
                DirDelete(temp_root, true)
            } catch Error as dir_cleanup_err {
                FileAppend("[WARN] StateManager bridge cleanup DirDelete() error: " . dir_cleanup_err.Message . "`n", "*", "UTF-8")
            }
        }
    }
}

class MockStateBridge {
    available := true
    fallback_mode := false
    throw_get := false
    throw_set := false
    get_calls := 0
    set_calls := 0
    store := ""

    __New() {
        this.store := Map()
    }

    IsAvailable() {
        return this.available
    }

    GetUpdaterState(key, default_val := "") {
        this.get_calls += 1
        if (this.throw_get)
            throw Error("mock GetUpdaterState failure")
        if (this.fallback_mode)
            return { ok: false, fallback: true, value: default_val, error: "mock fallback" }
        key_str := String(key)
        val := (this.store.Has(key_str) && String(this.store[key_str]) != "") ? this.store[key_str] : default_val
        return { ok: true, fallback: false, value: val, error: "" }
    }

    SetUpdaterState(key, value := "") {
        this.set_calls += 1
        if (this.throw_set)
            throw Error("mock SetUpdaterState failure")
        if (this.fallback_mode)
            return { ok: false, fallback: true, error: "mock fallback" }
        key_str := String(key)
        val_str := String(value)
        if (val_str == "") {
            if (this.store.Has(key_str))
                this.store.Delete(key_str)
        } else {
            this.store[key_str] := val_str
        }
        return { ok: true, fallback: false, error: "" }
    }
}
