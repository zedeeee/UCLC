#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

class AppSettings {
    static CATIA_Engine_Mode := "com_bifrost"
    static EdgeAdvisor_Cfg := ""
    static DEBUG_I := false
    static config_obj := ""
}

#Include ..\Lib\CATIA_Connector.ahk
#Include ..\Actions\catia_edge_advisor\CatiaEdgeAdvisor.ahk

; Offline unit tests for multi-instance isolation contracts in
; CatiaEdgeService and CatiaEdgeAdvisor (solution D).
; Zero GUI, zero MsgBox, zero live CATIA dependency.
; Exit code: 0 = all pass, 1 = one or more failures.

failures := []
total := 0
_getapp_calls := 0
_start_cmd_calls := 0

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

; =========================================================================
; 1. CatiaEdgeService
; =========================================================================

; --- MakeCacheKey: instance isolation ---
k_inst_a := CatiaEdgeService.MakeCacheKey("100|111", "Part1.CATPart", "body", "PartBody", "S1|B1")
k_inst_b := CatiaEdgeService.MakeCacheKey("200|222", "Part1.CATPart", "body", "PartBody", "S1|B1")
AssertTrue(k_inst_a !== k_inst_b, "MakeCacheKey differs across inst_key values")
AssertEq(CatiaEdgeService.MakeCacheKey("", "Part1.CATPart", "body", "PartBody", "S1|B1"), "", "MakeCacheKey returns empty when inst_key is empty")

; --- ClearCacheForInstance ---
CatiaEdgeService.ClearCache()
CatiaEdgeService._CacheStore("100|111", { inst_key: "100|111", pid: 100, ctime: 111, edges: [], truncated: false, total_seen: 0 })
CatiaEdgeService._CacheStore("200|222", { inst_key: "200|222", pid: 200, ctime: 222, edges: [], truncated: false, total_seen: 0 })
removed_for_inst := CatiaEdgeService.ClearCacheForInstance("100|111")
AssertEq(removed_for_inst, 1, "ClearCacheForInstance returns removed entry count")
AssertTrue(CatiaEdgeService._cache.Has("200|222"), "ClearCacheForInstance keeps other instance entry")
AssertTrue(!CatiaEdgeService._cache.Has("100|111"), "ClearCacheForInstance removes target instance entry")
AssertEq(CatiaEdgeService._cache.Count, 1, "ClearCacheForInstance leaves one entry")

; --- EvictDeadCache ---
CatiaEdgeService.ClearCache()
cur_pid := DllCall("GetCurrentProcessId", "UInt")
cur_ct := BifrostBridge.get_process_creation_time(cur_pid)
alive_inst_key := String(cur_pid) . "|" . String(cur_ct)
wrong_ct_inst_key := String(cur_pid) . "|" . String(cur_ct + 1)
dead_inst_key := String(0xFFFFFFFE) . "|123"
alive_cache_key := "alive|" . cur_pid
wrong_ct_cache_key := "wrong_ct|" . cur_pid
dead_cache_key := "dead_pid"
CatiaEdgeService._CacheStore(alive_cache_key, { inst_key: alive_inst_key, pid: cur_pid, ctime: cur_ct, edges: [], truncated: false, total_seen: 0 })
CatiaEdgeService._CacheStore(wrong_ct_cache_key, { inst_key: wrong_ct_inst_key, pid: cur_pid, ctime: cur_ct + 1, edges: [], truncated: false, total_seen: 0 })
CatiaEdgeService._CacheStore(dead_cache_key, { inst_key: dead_inst_key, pid: 0xFFFFFFFE, ctime: 123, edges: [], truncated: false, total_seen: 0 })
evicted_cache_n := CatiaEdgeService.EvictDeadCache(Map(alive_inst_key, 1))
AssertEq(evicted_cache_n, 2, "EvictDeadCache evicts wrong-ctime and dead-PID entries")
AssertTrue(CatiaEdgeService._cache.Has(alive_cache_key), "EvictDeadCache keeps alive entry")
AssertTrue(!CatiaEdgeService._cache.Has(wrong_ct_cache_key), "EvictDeadCache evicts same-PID wrong-ctime entry")
AssertTrue(!CatiaEdgeService._cache.Has(dead_cache_key), "EvictDeadCache evicts dead-PID entry")
AssertEq(CatiaEdgeService._cache.Count, 1, "EvictDeadCache leaves only alive entry")

; --- TriggerPartCommand does not touch _GetApp ---
orig_start_cmd_desc := CATIAConnector.GetOwnPropDesc("start_command")
orig_getapp_desc := CatiaEdgeService.GetOwnPropDesc("_GetApp")
_getapp_calls := 0
_start_cmd_calls := 0
try {
    CATIAConnector.DefineProp("start_command", { Call: _MockStartCommand })
    CatiaEdgeService.DefineProp("_GetApp", { Call: _MockGetApp })
    tpc_res := CatiaEdgeService.TriggerPartCommand(12345, "fillet")
    AssertEq(tpc_res, false, "TriggerPartCommand returns false when start_command returns 0")
    AssertEq(_getapp_calls, 0, "TriggerPartCommand does not call _GetApp")
    AssertEq(_start_cmd_calls, 1, "TriggerPartCommand invokes mocked start_command once")
} finally {
    CATIAConnector.DefineProp("start_command", orig_start_cmd_desc)
    CatiaEdgeService.DefineProp("_GetApp", orig_getapp_desc)
    CatiaEdgeService.ClearCache()
}

; =========================================================================
; 2. CatiaEdgeAdvisor (solution D)
; =========================================================================

hud := MockHud()
orig_hud := CatiaEdgeAdvisor._hud
orig_cp_dir := CatiaPathProbe._cached_dir
orig_cp_done := CatiaPathProbe._cached_done
try {
    ; Keep path probing offline/deterministic during session switches.
    CatiaPathProbe._cached_dir := ""
    CatiaPathProbe._cached_done := true

    CatiaEdgeAdvisor._ResetAllSessions()
    CatiaEdgeAdvisor._hud := hud
    CatiaEdgeAdvisor._running := false
    CatiaEdgeAdvisor._busy_com := false
    CatiaEdgeAdvisor._debounce_pending := false
    CatiaEdgeAdvisor._debounce_ctx := ""
    CatiaEdgeAdvisor._debounce_inst_key := ""
    CatiaEdgeAdvisor._param_reapply_inst_key := ""

    ; --- A -> B -> A switch and silent HUD restore ---
    CatiaEdgeAdvisor._active_inst_key := "1001|10001"
    CatiaEdgeAdvisor._active_pid := 1001
    CatiaEdgeAdvisor._active_hwnd := 111
    CatiaEdgeAdvisor._sessions["1001|10001"] := CatiaEdgeAdvisor._NewSession("1001|10001", 1001, 10001)
    CatiaEdgeAdvisor._last_sel_sig := "sigA"
    CatiaEdgeAdvisor._dismissed_sig := ""
    CatiaEdgeAdvisor._last_anchor := { x: 10, y: 20 }
    CatiaEdgeAdvisor._loop_hwnd := 111
    CatiaEdgeAdvisor._loop_inst_key := "1001|10001"
    hud.visible := true
    hud.hide_calls := 0

    sw_ab := CatiaEdgeAdvisor._SwitchSession("2002|20002", 222)
    AssertTrue(sw_ab, "_SwitchSession A->B returns true")
    AssertEq(hud.visible, false, "A->B hides HUD")
    AssertTrue(hud.hide_calls >= 1, "A->B calls HUD.Hide")
    sess_a_saved := CatiaEdgeAdvisor._sessions["1001|10001"]
    AssertEq(sess_a_saved.hud_was_visible, true, "A session records HUD was visible")
    AssertEq(CatiaEdgeAdvisor._last_sel_sig, "", "A->B clears active selection signature")
    AssertEq(CatiaEdgeAdvisor._loop_inst_key, "", "A->B clears active loop instance key")
    AssertEq(CatiaEdgeAdvisor._GetSessionCount(), 2, "A->B creates second session")

    CatiaEdgeAdvisor._last_sel_sig := "sigB"
    CatiaEdgeAdvisor._dismissed_sig := "disB"
    CatiaEdgeAdvisor._loop_inst_key := "2002|20002"

    sw_ba := CatiaEdgeAdvisor._SwitchSession("1001|10001", 111)
    AssertTrue(sw_ba, "_SwitchSession B->A returns true")
    AssertEq(CatiaEdgeAdvisor._last_sel_sig, "sigA", "B->A restores A selection signature")
    AssertEq(CatiaEdgeAdvisor._dismissed_sig, "", "B->A restores A dismissed signature")
    AssertEq(CatiaEdgeAdvisor._loop_inst_key, "1001|10001", "B->A restores A loop instance key")
    AssertEq(CatiaEdgeAdvisor._restore_hud_pending, true, "B->A sets silent HUD restore pending")
    AssertEq(hud.visible, false, "B->A does not force-show HUD immediately")

    ; --- _OnDebounceTimer cross-instance guard ---
    hud.visible := false
    CatiaEdgeAdvisor._running := true
    CatiaEdgeAdvisor._debounce_pending := true
    CatiaEdgeAdvisor._debounce_inst_key := "1001|10001"
    CatiaEdgeAdvisor._debounce_ctx := { sig: "sigA", inst_key: "1001|10001", hwnd: 111, anchor: { x: 10, y: 20 }, mode: "single_edge", is_line: true, count: 1, snapshot: {} }
    CatiaEdgeAdvisor._active_inst_key := "2002|20002"
    debounce_threw := false
    try {
        try CatiaEdgeAdvisor._OnDebounceTimer()
        catch as e
            debounce_threw := true
    } finally {
        CatiaEdgeAdvisor._running := false
    }
    AssertTrue(!debounce_threw, "_OnDebounceTimer does not throw")
    AssertEq(CatiaEdgeAdvisor._debounce_pending, false, "_OnDebounceTimer clears _debounce_pending")
    AssertEq(CatiaEdgeAdvisor._debounce_inst_key, "", "_OnDebounceTimer clears _debounce_inst_key")
    AssertEq(hud.visible, false, "_OnDebounceTimer does not show HUD across instances")

    ; --- _OnParamReapplyTimer cross-instance guard ---
    CatiaEdgeAdvisor._param_reapply_inst_key := "1001|10001"
    CatiaEdgeAdvisor._active_inst_key := "2002|20002"
    reapply_threw := false
    try CatiaEdgeAdvisor._OnParamReapplyTimer()
    catch as e
        reapply_threw := true
    AssertTrue(!reapply_threw, "_OnParamReapplyTimer does not throw")
    AssertEq(CatiaEdgeAdvisor._param_reapply_inst_key, "", "_OnParamReapplyTimer does not apply across instances")

    ; --- _OnLoopStep cross-instance guard ---
    CatiaEdgeAdvisor._loop_plan := { side: "a" }
    CatiaEdgeAdvisor._loop_hwnd := 111
    CatiaEdgeAdvisor._loop_inst_key := "1001|10001"
    CatiaEdgeAdvisor._loop_all_edges := [1]
    CatiaEdgeAdvisor._active_inst_key := "2002|20002"
    CatiaEdgeAdvisor._loop_count_a := 7
    CatiaEdgeAdvisor._loop_count_b := 3
    loop_threw := false
    try CatiaEdgeAdvisor._OnLoopStep("a", 1)
    catch as e
        loop_threw := true
    AssertTrue(!loop_threw, "_OnLoopStep does not throw")
    AssertEq(CatiaEdgeAdvisor._loop_count_a, 7, "_OnLoopStep does not change _loop_count_a across instances")
    AssertEq(CatiaEdgeAdvisor._loop_count_b, 3, "_OnLoopStep does not change _loop_count_b across instances")

    ; --- _EvictDeadInstances and _ResetAllSessions ---
    cur_pid := DllCall("GetCurrentProcessId", "UInt")
    cur_ct := BifrostBridge.get_process_creation_time(cur_pid)
    CatiaEdgeAdvisor._ResetAllSessions()
    dead_sess_key := String(0xFFFFFFFE) . "|123"
    wrong_ct_sess_key := String(cur_pid) . "|" . String(cur_ct + 1)
    CatiaEdgeAdvisor._sessions[dead_sess_key] := CatiaEdgeAdvisor._NewSession(dead_sess_key, 0xFFFFFFFE, 123)
    CatiaEdgeAdvisor._sessions[wrong_ct_sess_key] := CatiaEdgeAdvisor._NewSession(wrong_ct_sess_key, cur_pid, cur_ct + 1)
    CatiaEdgeAdvisor._EvictDeadInstances()
    AssertEq(CatiaEdgeAdvisor._GetSessionCount(), 0, "_EvictDeadInstances removes dead-PID and wrong-ctime sessions")

    alive_sess_key := String(cur_pid) . "|" . String(cur_ct)
    CatiaEdgeAdvisor._sessions[alive_sess_key] := CatiaEdgeAdvisor._NewSession(alive_sess_key, cur_pid, cur_ct)
    CatiaEdgeAdvisor._EvictDeadInstances()
    AssertEq(CatiaEdgeAdvisor._GetSessionCount(), 1, "_EvictDeadInstances keeps alive current-process session")

    CatiaEdgeAdvisor._ResetAllSessions()
    AssertEq(CatiaEdgeAdvisor._GetSessionCount(), 0, "_ResetAllSessions clears all sessions")
} finally {
    CatiaEdgeAdvisor._running := false
    CatiaEdgeAdvisor._busy_com := false
    CatiaEdgeAdvisor._hud := orig_hud
    CatiaEdgeAdvisor._ResetAllSessions()
    CatiaEdgeAdvisor._CancelDebounce()
    CatiaEdgeAdvisor._debounce_pending := false
    CatiaEdgeAdvisor._debounce_ctx := ""
    CatiaEdgeAdvisor._debounce_inst_key := ""
    CatiaEdgeAdvisor._param_reapply_inst_key := ""
    CatiaEdgeAdvisor._last_sel_sig := ""
    CatiaEdgeAdvisor._dismissed_sig := ""
    CatiaEdgeAdvisor._last_anchor := ""
    CatiaEdgeAdvisor._restore_hud_pending := false
    CatiaEdgeAdvisor._loop_count_a := 0
    CatiaEdgeAdvisor._loop_count_b := 0
    CatiaPathProbe._cached_dir := orig_cp_dir
    CatiaPathProbe._cached_done := orig_cp_done
}

if (failures.Length > 0) {
    for msg in failures
        FileAppend(msg . "`n", "*")
    FileAppend(Format("FAIL: {1}/{2} assertions failed.`n", failures.Length, total), "*")
    ExitApp(1)
}
FileAppend(Format("PASS: {1}/{1} assertions passed.`n", total), "*")
ExitApp(0)

_MockStartCommand(p*) {
    global _start_cmd_calls
    _start_cmd_calls += 1
    return 0
}

_MockGetApp(p*) {
    global _getapp_calls
    _getapp_calls += 1
    return ""
}

class MockHud {
    __New() {
        this.visible := false
        this.hide_calls := 0
        this.last_dir := ""
        this.params_calls := 0
    }

    IsVisible() {
        return this.visible ? true : false
    }

    Hide() {
        this.hide_calls += 1
        this.visible := false
    }

    SetGraphicDir(d) {
        this.last_dir := d
    }

    SetParams(args*) {
        this.params_calls += 1
    }

    SetLoopState(state := "") {
    }

    SetStatus(text := "") {
    }

    IsSubmenuVisible() {
        return false
    }

    IsPointInside(x, y) {
        return false
    }

    IsSubmenuHovered() {
        return false
    }

    IsSubmenuPinned() {
        return false
    }

    Show(x, y, view := "") {
        this.visible := true
    }

    Destroy() {
    }
}
