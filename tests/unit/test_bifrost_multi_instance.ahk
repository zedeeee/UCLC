#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

class AppSettings {
    static CATIA_Engine_Mode := "com_bifrost"
}

#Include ..\..\Lib\CATIA_Connector.ahk
#Include ..\..\Actions\catia_edge_advisor\CatiaPathProbe.ahk

; Offline unit tests for BifrostBridge / CATIAConnector / CatiaPathProbe multi-instance contracts.
; Zero GUI, zero MsgBox, zero DLL / live CATIA dependency.

class MockBridge {
    start_command_calls := 0
    invalidate_pid_calls := 0
    get_by_pid_calls := 0
    get_by_hwnd_calls := 0
    clear_dead_calls := 0
    last_get_by_pid_pid := 0
    last_get_by_pid_timeout := 0
    last_error_pid := 0
    last_hr_pid := 0
    fail_get_by_pid := false
    error_text := ""
    error_hr := 0
    proxy := ""

    __New() {
        this.proxy := { Base: MockProxy.Prototype, owner: this }
    }

    get_by_pid(pid, timeout_ms := 0) {
        this.get_by_pid_calls += 1
        this.last_get_by_pid_pid := pid
        this.last_get_by_pid_timeout := timeout_ms
        if (this.fail_get_by_pid)
            return ""
        return this.proxy
    }

    get_by_hwnd(hwnd, timeout_ms := 0) {
        this.get_by_hwnd_calls += 1
        return this.proxy
    }

    invalidate_pid(pid, clear_cooldown := true) {
        this.invalidate_pid_calls += 1
        return true
    }

    clear_dead() {
        this.clear_dead_calls += 1
        return ""
    }

    get_last_error(pid := 0) {
        this.last_error_pid := pid
        return this.error_text
    }

    get_last_hr(pid := 0) {
        this.last_hr_pid := pid
        return this.error_hr
    }
}

class MockProxy {
    owner := ""
    StartCommand(cmd) {
        this.owner.start_command_calls += 1
        throw Error("RPC_E_DISCONNECTED 0x80010108")
    }
}

class FakeHwndDetector {
    static mode := "miss"
    static hit_value := ""
    static last_hwnd := 0
    static last_force := false
    static call_count := 0

    static Reset() {
        FakeHwndDetector.mode := "miss"
        FakeHwndDetector.hit_value := ""
        FakeHwndDetector.last_hwnd := 0
        FakeHwndDetector.last_force := false
        FakeHwndDetector.call_count := 0
    }

    static Call(target_hwnd, force_refresh := false) {
        FakeHwndDetector.call_count += 1
        FakeHwndDetector.last_hwnd := target_hwnd
        FakeHwndDetector.last_force := force_refresh
        if (FakeHwndDetector.mode == "hit")
            return FakeHwndDetector.hit_value
        return ""
    }
}

failures := []
total := 0

AssertTrue(cond, msg) {
    global failures, total
    total += 1
    if (!cond)
        failures.Push("FAIL: " . msg)
}

AssertEq(actual, expected, msg) {
    global failures, total
    total += 1
    if (actual !== expected)
        failures.Push(Format("FAIL: {} (expected='{}', actual='{}')", msg, String(expected), String(actual)))
}

cur_pid := DllCall("GetCurrentProcessId", "UInt")
cur_ct := BifrostBridge.get_process_creation_time(cur_pid)

; --- 1. BifrostBridge ---
AssertTrue(cur_ct > 0, "get_process_creation_time(current pid) > 0")
AssertEq(BifrostBridge.get_process_creation_time(0), 0, "get_process_creation_time(0) == 0")
AssertEq(BifrostBridge.get_process_creation_time(0xFFFFFFFE), 0, "get_process_creation_time(0xFFFFFFFE) == 0")

; invalidate_pid(pid, clear_cooldown) contract
b_inv := _NewBridgeMock()
b_inv._cache[101] := { proxy: "p101", ctime: 111 }
b_inv._fail_until[101] := { until: DllCall("GetTickCount64", "UInt64") + 5000, ctime: 111, hr: 0x80070005, err: "old" }
b_inv._last_err_by_pid[101] := { hr: 0x80070005, err: "old", ctime: 111 }
AssertTrue(b_inv.invalidate_pid(101, false), "invalidate_pid(101, false) returns true")
AssertTrue(!b_inv._cache.Has(101), "invalidate_pid(101, false) removes _cache entry")
AssertTrue(b_inv._fail_until.Has(101), "invalidate_pid(101, false) keeps _fail_until entry")
AssertTrue(b_inv._last_err_by_pid.Has(101), "invalidate_pid(101, false) keeps _last_err_by_pid entry")
AssertTrue(b_inv.invalidate_pid(101, true), "invalidate_pid(101, true) returns true")
AssertTrue(!b_inv._fail_until.Has(101), "invalidate_pid(101, true) removes _fail_until entry")
AssertTrue(!b_inv._last_err_by_pid.Has(101), "invalidate_pid(101, true) removes _last_err_by_pid entry")
AssertTrue(!b_inv.invalidate_pid(101, true), "third invalidate_pid(101, true) returns false")

; _in_cooldown: PID reuse guard by creation time
b_cd := _NewBridgeMock()
now_tick := DllCall("GetTickCount64", "UInt64")
b_cd._fail_until[101] := { until: now_tick + 5000, ctime: 111, hr: 0x80070005, err: "old" }
b_cd._last_err_by_pid[101] := { hr: 0x80070005, err: "old", ctime: 111 }
AssertTrue(!b_cd._in_cooldown(101, 222), "_in_cooldown rejects mismatched ctime")
AssertTrue(!b_cd._fail_until.Has(101), "_in_cooldown mismatched ctime deletes stale cooldown")
AssertTrue(!b_cd._last_err_by_pid.Has(101), "_in_cooldown mismatched ctime deletes stale last error")
b_cd._fail_until[101] := { until: DllCall("GetTickCount64", "UInt64") + 5000, ctime: cur_ct, hr: 0x80070005, err: "old" }
AssertTrue(b_cd._in_cooldown(101, cur_ct), "_in_cooldown accepts matching ctime within window")
AssertEq(b_cd.last_hr, 0x80070005, "_in_cooldown updates last_hr")
AssertEq(b_cd.get_last_error(101), "old", "_in_cooldown records get_last_error(101)")
AssertEq(b_cd.get_last_hr(101), 0x80070005, "_in_cooldown records get_last_hr(101)")

; evict_dead: dead PID, stale ctime eviction, expired cooldown cleanup
b_ev := _NewBridgeMock()
now_tick := DllCall("GetTickCount64", "UInt64")
dead_pid := 0xFFFFFFFE
expired_pid := 0xFFFFFFFC
b_ev._cache[dead_pid] := { proxy: "dead", ctime: 999 }
b_ev._fail_until[dead_pid] := { until: now_tick + 5000, ctime: 999, hr: 0x80070005, err: "dead" }
b_ev._last_err_by_pid[dead_pid] := { hr: 0x80070005, err: "dead", ctime: 999 }
b_ev._cache[cur_pid] := { proxy: "stale", ctime: cur_ct + 1 }
b_ev._fail_until[cur_pid] := { until: now_tick + 5000, ctime: cur_ct + 1, hr: 0x80070005, err: "stale" }
b_ev._last_err_by_pid[cur_pid] := { hr: 0x80070005, err: "stale", ctime: cur_ct + 1 }
b_ev._fail_until[expired_pid] := { until: now_tick - 10, ctime: cur_ct, hr: 0x80070005, err: "expired" }
b_ev.evict_dead()
AssertTrue(!b_ev._cache.Has(dead_pid), "evict_dead removes dead PID from _cache")
AssertTrue(!b_ev._fail_until.Has(dead_pid), "evict_dead removes dead PID from _fail_until")
AssertTrue(!b_ev._last_err_by_pid.Has(dead_pid), "evict_dead removes dead PID from _last_err_by_pid")
AssertTrue(!b_ev._cache.Has(cur_pid), "evict_dead removes stale-ctime _cache entry")
AssertTrue(!b_ev._fail_until.Has(cur_pid), "evict_dead removes stale-ctime _fail_until entry")
AssertTrue(!b_ev._last_err_by_pid.Has(cur_pid), "evict_dead removes stale-ctime _last_err_by_pid entry")
AssertTrue(!b_ev._fail_until.Has(expired_pid), "evict_dead removes expired _fail_until entry")

; clear_dead keeps live valid cache/cooldown/error entries
b_keep := _NewBridgeMock()
now_tick := DllCall("GetTickCount64", "UInt64")
b_keep._cache[cur_pid] := { proxy: "live_proxy", ctime: cur_ct }
b_keep._fail_until[cur_pid] := { until: now_tick + 5000, ctime: cur_ct, hr: 0x80070005, err: "live_err" }
b_keep._last_err_by_pid[cur_pid] := { hr: 0x80070005, err: "live_err", ctime: cur_ct }
b_keep._fail_until[expired_pid] := { until: now_tick - 10, ctime: cur_ct, hr: 0x80070005, err: "expired" }
b_keep.clear_dead()
AssertTrue(b_keep._cache.Has(cur_pid), "clear_dead keeps valid live _cache entry")
AssertEq(b_keep._cache.Has(cur_pid) ? b_keep._cache[cur_pid].proxy : "<missing>", "live_proxy", "clear_dead keeps _cache proxy intact")
AssertTrue(b_keep._fail_until.Has(cur_pid), "clear_dead keeps unexpired live _fail_until entry")
AssertTrue(b_keep._last_err_by_pid.Has(cur_pid), "clear_dead keeps valid live _last_err_by_pid entry")
AssertEq(b_keep._last_err_by_pid.Has(cur_pid) ? b_keep._last_err_by_pid[cur_pid].err : "<missing>", "live_err", "clear_dead keeps _last_err_by_pid payload intact")
AssertTrue(!b_keep._fail_until.Has(expired_pid), "clear_dead removes expired _fail_until entry")

; isolated expiry check on live PID with matching ctime
b_exp := _NewBridgeMock()
now_tick := DllCall("GetTickCount64", "UInt64")
b_exp._fail_until[cur_pid] := { until: now_tick - 10, ctime: cur_ct, hr: 0x80070005, err: "expired" }
b_exp.clear_dead()
AssertTrue(!b_exp._fail_until.Has(cur_pid), "clear_dead removes expired cooldown for live PID")

; get_last_error(pid) / get_last_hr(pid) are PID-isolated
b_err := _NewBridgeMock()
b_err._last_err_by_pid[101] := { hr: 0x80070005, err: "err101", ctime: 111 }
b_err._last_err_by_pid[202] := { hr: 0x80004005, err: "err202", ctime: 222 }
AssertEq(b_err.get_last_error(101), "err101", "get_last_error(101) isolated")
AssertEq(b_err.get_last_hr(101), 0x80070005, "get_last_hr(101) isolated")
AssertEq(b_err.get_last_error(202), "err202", "get_last_error(202) isolated")
AssertEq(b_err.get_last_hr(202), 0x80004005, "get_last_hr(202) isolated")
AssertEq(b_err.get_last_error(999), "", "get_last_error(unknown pid) == empty")
AssertEq(b_err.get_last_hr(999), 0, "get_last_hr(unknown pid) == 0")

; --- 2. CATIAConnector ---
AssertEq(CATIAConnector.get_process_creation_time(cur_pid), cur_ct, "CATIAConnector.get_process_creation_time matches BifrostBridge")
AssertEq(CATIAConnector._get_process_creation_time(cur_pid), cur_ct, "CATIAConnector._get_process_creation_time matches BifrostBridge")

AssertTrue(CATIAConnector._is_disconnect_error(Error("0x80010108")), "_is_disconnect_error 0x80010108")
AssertTrue(CATIAConnector._is_disconnect_error(Error("0x800706BA")), "_is_disconnect_error 0x800706BA")
AssertTrue(CATIAConnector._is_disconnect_error(Error("RPC_E_DISCONNECTED")), "_is_disconnect_error RPC_E_DISCONNECTED")
AssertTrue(CATIAConnector._is_disconnect_error(Error("RPC_S_SERVER_UNAVAILABLE")), "_is_disconnect_error RPC_S_SERVER_UNAVAILABLE")
AssertTrue(CATIAConnector._is_disconnect_error({ Message: "x", Number: -2147417848 }), "_is_disconnect_error HRESULT number")
AssertTrue(!CATIAConnector._is_disconnect_error(Error("syntax error")), "_is_disconnect_error rejects syntax error")
AssertTrue(!CATIAConnector._is_disconnect_error(Error("timeout")), "_is_disconnect_error rejects timeout")

; start_command strategy 2: disconnect error -> return -1, call StartCommand once, invalidate once
orig_bridge := CATIAConnector._bridge
orig_init := CATIAConnector._init_attempted
orig_last_error := CATIAConnector._last_error
mock_bridge := MockBridge()
try {
    CATIAConnector._bridge := mock_bridge
    CATIAConnector._init_attempted := true
    ret := CATIAConnector.start_command(cur_pid, "FilletHeader", false, 0, "com_bifrost")
    AssertEq(ret, -1, "start_command returns -1 when StartCommand throws disconnect error")
    AssertEq(mock_bridge.start_command_calls, 1, "start_command calls StartCommand exactly once")
    AssertEq(mock_bridge.invalidate_pid_calls, 1, "start_command invalidates PID exactly once on disconnect")
    AssertEq(mock_bridge.get_by_pid_calls, 1, "start_command resolves APP by PID exactly once")
    AssertEq(mock_bridge.clear_dead_calls, 0, "start_command does not call clear_dead for live PID")
} finally {
    CATIAConnector._bridge := orig_bridge
    CATIAConnector._init_attempted := orig_init
    CATIAConnector._last_error := orig_last_error
}

; get_app_by_hwnd routes through _bridge.get_by_pid(pid) in com_bifrost mode
mock_hwnd_bridge := MockBridge()
orig_bridge2 := CATIAConnector._bridge
orig_init2 := CATIAConnector._init_attempted
orig_last_error2 := CATIAConnector._last_error
try {
    CATIAConnector._bridge := mock_hwnd_bridge
    CATIAConnector._init_attempted := true
    CATIAConnector._last_error := ""

    app_by_hwnd := CATIAConnector.get_app_by_hwnd(A_ScriptHwnd, 1234, "com_bifrost")
    AssertTrue(IsObject(app_by_hwnd), "get_app_by_hwnd returns bridge proxy for valid window hwnd")
    AssertEq(mock_hwnd_bridge.get_by_pid_calls, 1, "get_app_by_hwnd calls _bridge.get_by_pid once")
    AssertEq(mock_hwnd_bridge.get_by_hwnd_calls, 0, "get_app_by_hwnd never calls _bridge.get_by_hwnd")
    AssertEq(mock_hwnd_bridge.last_get_by_pid_pid, cur_pid, "get_app_by_hwnd passes PID resolved from hwnd")
    AssertEq(mock_hwnd_bridge.last_get_by_pid_timeout, 1234, "get_app_by_hwnd forwards timeout_ms to get_by_pid")

    zero_app := CATIAConnector.get_app_by_hwnd(0, 0, "com_bifrost")
    AssertEq(zero_app, "", "get_app_by_hwnd returns empty for zero hwnd")
    AssertEq(CATIAConnector._last_error, "无法从窗口句柄解析目标进程 PID", "get_app_by_hwnd sets error when PID cannot be resolved")
    AssertEq(mock_hwnd_bridge.get_by_pid_calls, 1, "get_app_by_hwnd skips bridge when hwnd invalid")

    mock_hwnd_bridge.fail_get_by_pid := true
    mock_hwnd_bridge.error_text := "handshake boom"
    mock_hwnd_bridge.error_hr := 0x80070005
    CATIAConnector._last_error := ""
    failed_app := CATIAConnector.get_app_by_hwnd(A_ScriptHwnd, 0, "com_bifrost")
    AssertEq(failed_app, "", "get_app_by_hwnd returns empty when bridge get_by_pid fails")
    AssertTrue(InStr(CATIAConnector._last_error, "handshake boom") != 0 && InStr(CATIAConnector._last_error, "0x80070005") != 0, "get_app_by_hwnd logs per-PID error and hr")
    AssertEq(mock_hwnd_bridge.last_error_pid, cur_pid, "get_app_by_hwnd reads per-PID get_last_error")
    AssertEq(mock_hwnd_bridge.last_hr_pid, cur_pid, "get_app_by_hwnd reads per-PID get_last_hr")
} finally {
    CATIAConnector._bridge := orig_bridge2
    CATIAConnector._init_attempted := orig_init2
    CATIAConnector._last_error := orig_last_error2
}

; --- 3. CatiaPathProbe ---
probe_root := A_Temp . "\uclc_path_probe_test_" . cur_pid
probe_good_root := probe_root . "\R1"
probe_bad_root := probe_root . "\R2"
probe_good_dir := probe_good_root . "\resources\graphic"
probe_hit_dir := probe_root . "\HitGraphic"
probe_sentinel := probe_root . "\AutoSentinel"

try {
    DirCreate(probe_good_root . "\code\bin")
    DirCreate(probe_good_dir . "\icons\normal")
    FileAppend("", probe_good_dir . "\icons\normal\I_FilletEdge.bmp")
    DirCreate(probe_bad_root . "\code\bin")
    DirCreate(probe_bad_root . "\resources\graphic")
    CatiaPathProbe.ClearCaches()

    AssertEq(CatiaPathProbe._GraphicDirFromExePath(probe_good_root . "\code\bin\CNEXT.exe"), probe_good_dir, "_GraphicDirFromExePath resolves CNEXT.exe graphic dir")
    AssertEq(CatiaPathProbe._GraphicDirFromExePath(probe_good_root . "\code\bin\Other.exe"), "", "_GraphicDirFromExePath rejects non-CNEXT exe")
    AssertEq(CatiaPathProbe._GraphicDirFromExePath(probe_bad_root . "\code\bin\CNEXT.exe"), "", "_GraphicDirFromExePath returns empty when icons dir missing")

    ; original _DetectByHwnd: verify _exe_dir_cache write and ClearCaches reset
    prev_dhw := DetectHiddenWindows(true)
    try {
        exe_p := ""
        try exe_p := WinGetProcessPath("ahk_id " . A_ScriptHwnd)
        if (exe_p != "") {
            CatiaPathProbe.ClearCaches()
            detect_res := CatiaPathProbe._DetectByHwnd(A_ScriptHwnd, false)
            AssertEq(detect_res, "", "_DetectByHwnd on non-CATIA process returns empty")
            cache_key := StrLower(String(exe_p))
            AssertTrue(CatiaPathProbe._exe_dir_cache.Has(cache_key), "_DetectByHwnd writes _exe_dir_cache entry")
            AssertEq(CatiaPathProbe._exe_dir_cache.Has(cache_key) ? CatiaPathProbe._exe_dir_cache[cache_key] : "<missing>", "", "_DetectByHwnd caches empty result for non-CATIA exe")
        } else {
            failures.Push("FAIL: could not resolve script process path for _exe_dir_cache test")
            total += 1
        }
        CatiaPathProbe.ClearCaches()
        AssertEq(CatiaPathProbe._exe_dir_cache.Count, 0, "ClearCaches empties _exe_dir_cache")
        AssertEq(CatiaPathProbe._cached_dir, "", "ClearCaches resets _cached_dir")
        AssertTrue(CatiaPathProbe._cached_done == false, "ClearCaches resets _cached_done")
    } finally {
        DetectHiddenWindows(prev_dhw)
    }

    ; ResolveGraphicDir priority via temporary _DetectByHwnd override
    orig_detect_desc := CatiaPathProbe.GetOwnPropDesc("_DetectByHwnd")
    try {
        CatiaPathProbe.DefineProp("_DetectByHwnd", { Call: FakeHwndDetector.Call })
        FakeHwndDetector.Reset()
        FakeHwndDetector.mode := "hit"
        FakeHwndDetector.hit_value := probe_hit_dir

        r_hit := CatiaPathProbe.ResolveGraphicDir(probe_good_dir, false, 12345)
        AssertEq(r_hit, probe_hit_dir, "ResolveGraphicDir prefers hwnd hit over valid cfg_dir")
        AssertEq(FakeHwndDetector.last_hwnd, 12345, "ResolveGraphicDir passes target_hwnd to _DetectByHwnd")
        AssertTrue(FakeHwndDetector.last_force == false, "ResolveGraphicDir passes force_refresh=false to _DetectByHwnd")
        AssertEq(FakeHwndDetector.call_count, 1, "ResolveGraphicDir with hwnd invokes _DetectByHwnd once")

        FakeHwndDetector.Reset()
        r_cfg := CatiaPathProbe.ResolveGraphicDir(probe_good_dir, false, 12345)
        AssertEq(r_cfg, probe_good_dir, "ResolveGraphicDir falls back to valid cfg_dir when hwnd misses")

        CatiaPathProbe.ClearCaches()
        CatiaPathProbe._cached_dir := probe_sentinel
        CatiaPathProbe._cached_done := true
        r_auto_empty := CatiaPathProbe.ResolveGraphicDir("", false, 12345)
        AssertEq(r_auto_empty, probe_sentinel, "ResolveGraphicDir falls through to auto-detect when hwnd misses and cfg_dir empty")
        r_auto_bad := CatiaPathProbe.ResolveGraphicDir(probe_bad_root . "\resources\graphic", false, 12345)
        AssertEq(r_auto_bad, probe_sentinel, "ResolveGraphicDir falls through to auto-detect when cfg_dir invalid")

        ; 1-arg / 2-arg backward compatibility (target_hwnd defaults to 0)
        FakeHwndDetector.Reset()
        FakeHwndDetector.mode := "hit"
        FakeHwndDetector.hit_value := probe_hit_dir
        AssertEq(CatiaPathProbe.ResolveGraphicDir(probe_good_dir), probe_good_dir, "ResolveGraphicDir(cfg_dir) keeps 1-arg compatibility")
        AssertEq(CatiaPathProbe.ResolveGraphicDir(probe_good_dir, false), probe_good_dir, "ResolveGraphicDir(cfg_dir, false) keeps 2-arg compatibility")
        AssertEq(FakeHwndDetector.call_count, 0, "1-arg/2-arg ResolveGraphicDir does not call _DetectByHwnd")
    } finally {
        CatiaPathProbe.DefineProp("_DetectByHwnd", orig_detect_desc)
    }
} finally {
    CatiaPathProbe.ClearCaches()
    try DirDelete(probe_root, 1)
}

if (failures.Length > 0) {
    for msg in failures
        FileAppend(msg . "`n", "*")
    FileAppend(Format("FAIL: {1}/{2} assertions failed.`n", failures.Length, total), "*")
    ExitApp(1)
}
FileAppend(Format("PASS: {1}/{1} assertions passed.`n", total), "*")
ExitApp(0)

_NewBridgeMock() {
    b := { Base: BifrostBridge.Prototype }
    b.h_dll := 0
    b.default_timeout_ms := 1500
    b.fail_cooldown_ms := 2000
    b.last_hr := 0
    b._last_err_text := ""
    b._cache := Map()
    b._fail_until := Map()
    b._last_err_by_pid := Map()
    return b
}
