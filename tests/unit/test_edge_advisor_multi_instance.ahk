#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

class AppSettings {
    static CATIA_Engine_Mode := "com_bifrost"
    static EdgeAdvisor_Cfg := ""
    static DEBUG_I := false
    static config_obj := ""
}

#Include ..\..\Lib\CATIA_Connector.ahk
#Include ..\..\Actions\catia_edge_advisor\CatiaEdgeAdvisor.ahk

; Offline unit tests for multi-instance isolation contracts in
; CatiaEdgeAdvisor (solution D).
; Zero GUI, zero MsgBox, zero live CATIA dependency.
; Exit code: 0 = all pass, 1 = one or more failures.

failures := []
total := 0
_mock_window_pids := Map()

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
; Multi-instance isolation contracts
; =========================================================================

mock_client := MockEdgeAdvisorClient()
CatiaEdgeAdvisor.SetClient(mock_client)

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
    AssertTrue(hud.clear_visual_calls >= 1, "A->B calls HUD.ClearSessionVisualState")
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
    AssertEq(CatiaEdgeAdvisor._restore_hud_pending, false, "B->A stays silent: no HUD restore pending")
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

    ; --- _ConsumeValidClick same-PID window match / cross-PID rejection ---
    orig_get_pid_desc := CatiaEdgeAdvisor.GetOwnPropDesc("_GetWindowPid")
    try {
        CatiaEdgeAdvisor.DefineProp("_GetWindowPid", { Call: _MockGetWindowPid })
        _mock_window_pids := Map(111, 1001, 222, 1001, 333, 2002)

        CatiaEdgeAdvisor._last_click := { x: 15, y: 25, tick: A_TickCount, hwnd: 111 }
        same_pid_click := CatiaEdgeAdvisor._ConsumeValidClick(222)
        AssertTrue(IsObject(same_pid_click), "_ConsumeValidClick accepts same-PID different window")
        AssertEq(IsObject(same_pid_click) ? same_pid_click.x : -1, 15, "_ConsumeValidClick keeps click x")
        AssertEq(CatiaEdgeAdvisor._last_click, "", "_ConsumeValidClick clears click after same-PID accept")

        CatiaEdgeAdvisor._last_click := { x: 15, y: 25, tick: A_TickCount, hwnd: 111 }
        cross_pid_click := CatiaEdgeAdvisor._ConsumeValidClick(333)
        AssertEq(cross_pid_click, "", "_ConsumeValidClick rejects cross-PID window mismatch")
        AssertEq(CatiaEdgeAdvisor._last_click, "", "_ConsumeValidClick clears click after cross-PID reject")
    } finally {
        CatiaEdgeAdvisor.DefineProp("_GetWindowPid", orig_get_pid_desc)
        _mock_window_pids := Map()
    }

    ; --- OnForegroundChanged skips session switch while _in_flight ---
    orig_eval_fg_desc := CatiaEdgeAdvisor.GetOwnPropDesc("_EvaluateForeground")
    orig_get_inst_desc := CatiaEdgeAdvisor.GetOwnPropDesc("_GetInstanceKey")
    prev_fg_running := CatiaEdgeAdvisor._running
    prev_fg_busy := CatiaEdgeAdvisor._busy_com
    prev_fg_flight := CatiaEdgeAdvisor._in_flight
    prev_fg_hud := CatiaEdgeAdvisor._hud
    prev_inst_key := CatiaEdgeAdvisor._active_inst_key
    prev_inst_pid := CatiaEdgeAdvisor._active_pid
    prev_inst_hwnd := CatiaEdgeAdvisor._active_hwnd
    try {
        CatiaEdgeAdvisor._ResetAllSessions()
        CatiaEdgeAdvisor._hud := hud
        CatiaEdgeAdvisor._running := true
        CatiaEdgeAdvisor._busy_com := false
        CatiaEdgeAdvisor._in_flight := true
        pg_pid := DllCall("GetCurrentProcessId", "UInt")
        pg_ct := BifrostBridge.get_process_creation_time(pg_pid)
        pg_key := String(pg_pid) . "|" . String(pg_ct)
        CatiaEdgeAdvisor._active_inst_key := pg_key
        CatiaEdgeAdvisor._active_pid := pg_pid
        CatiaEdgeAdvisor._active_hwnd := A_ScriptHwnd
        CatiaEdgeAdvisor._sessions[pg_key] := CatiaEdgeAdvisor._NewSession(pg_key, pg_pid, pg_ct)
        CatiaEdgeAdvisor.DefineProp("_EvaluateForeground", { Call: _MockEvalAllowed })
        CatiaEdgeAdvisor.DefineProp("_GetInstanceKey", { Call: _MockInstKeyOther })
        CatiaEdgeAdvisor.OnForegroundChanged(222)
        AssertEq(CatiaEdgeAdvisor._active_inst_key, pg_key, "OnForegroundChanged skips session switch while _in_flight")
        AssertEq(CatiaEdgeAdvisor._GetSessionCount(), 1, "OnForegroundChanged creates no session while _in_flight")
    } finally {
        CatiaEdgeAdvisor.DefineProp("_EvaluateForeground", orig_eval_fg_desc)
        CatiaEdgeAdvisor.DefineProp("_GetInstanceKey", orig_get_inst_desc)
        CatiaEdgeAdvisor._ResetAllSessions()
        CatiaEdgeAdvisor._running := prev_fg_running
        CatiaEdgeAdvisor._busy_com := prev_fg_busy
        CatiaEdgeAdvisor._in_flight := prev_fg_flight
        CatiaEdgeAdvisor._hud := prev_fg_hud
        CatiaEdgeAdvisor._active_inst_key := prev_inst_key
        CatiaEdgeAdvisor._active_pid := prev_inst_pid
        CatiaEdgeAdvisor._active_hwnd := prev_inst_hwnd
    }

    ; --- _IsClickWatchActive gated by com_bifrost mode ---
    prev_engine_mode := AppSettings.CATIA_Engine_Mode
    prev_watch_running := CatiaEdgeAdvisor._running
    try {
        CatiaEdgeAdvisor._running := true
        AppSettings.CATIA_Engine_Mode := "legacy"
        AssertEq(CatiaEdgeAdvisor._IsClickWatchActive(), false, "_IsClickWatchActive returns false when mode != com_bifrost")
        AppSettings.CATIA_Engine_Mode := "com_standard"
        AssertEq(CatiaEdgeAdvisor._IsClickWatchActive(), false, "_IsClickWatchActive returns false under com_standard")
    } finally {
        AppSettings.CATIA_Engine_Mode := prev_engine_mode
        CatiaEdgeAdvisor._running := prev_watch_running
    }

    ; --- Bug 2 defaults ---
    def_cfg := CatiaEdgeAdvisor._DefaultCfg()
    AssertEq(def_cfg["max_edges"], 2500, "_DefaultCfg max_edges == 2500")
    AssertEq(def_cfg["max_ms"], 3500, "_DefaultCfg max_ms == 3500")
    norm_cfg := CatiaEdgeAdvisor._NormalizeCfg(def_cfg)
    AssertEq(norm_cfg["max_edges"], 2500, "_NormalizeCfg keeps default max_edges 2500")
    AssertEq(norm_cfg["max_ms"], 3500, "_NormalizeCfg keeps default max_ms 3500")

    ; --- HudFocusGuard mock ctx + deterministic process check ---
    hfg_ok := HudFocusGuard.Evaluate(0, Map("in_catia_group", true, "is_dialog", false, "fg_class", "AfxFrameOrView140", "ctrl_class", ""))
    AssertEq(hfg_ok.allow, true, "HudFocusGuard mock ctx allows CATIA viewport")
    hfg_no := HudFocusGuard.Evaluate(0, Map("in_catia_group", false))
    AssertEq(hfg_no.allow, false, "HudFocusGuard mock ctx rejects non-CATIA")
    hfg_live := ""
    try {
        hfg_live := HudFocusGuard.Evaluate(A_ScriptHwnd)
    } catch {
        hfg_live := { allow: true, reason: "THREW" }
    }
    AssertTrue(IsObject(hfg_live), "HudFocusGuard.Evaluate live path returns object without GroupCATIA")
    if IsObject(hfg_live) {
        AssertEq(hfg_live.allow, false, "HudFocusGuard.Evaluate rejects non-CNEXT script window")
        AssertEq(hfg_live.reason, "NOT_CATIA", "HudFocusGuard.Evaluate reports NOT_CATIA for non-CNEXT window")
    }

    ; --- _EvictDeadInstances calls CacheEvictDead RPC and _ResetAllSessions ---
    cur_pid := DllCall("GetCurrentProcessId", "UInt")
    cur_ct := BifrostBridge.get_process_creation_time(cur_pid)
    CatiaEdgeAdvisor._ResetAllSessions()
    dead_sess_key := String(0xFFFFFFFE) . "|123"
    wrong_ct_sess_key := String(cur_pid) . "|" . String(cur_ct + 1)
    CatiaEdgeAdvisor._sessions[dead_sess_key] := CatiaEdgeAdvisor._NewSession(dead_sess_key, 0xFFFFFFFE, 123)
    CatiaEdgeAdvisor._sessions[wrong_ct_sess_key] := CatiaEdgeAdvisor._NewSession(wrong_ct_sess_key, cur_pid, cur_ct + 1)
    mock_client.evict_calls := 0
    mock_client.last_evict_keys := ""
    CatiaEdgeAdvisor._EvictDeadInstances()
    AssertEq(CatiaEdgeAdvisor._GetSessionCount(), 0, "_EvictDeadInstances removes dead-PID and wrong-ctime sessions")
    AssertEq(mock_client.evict_calls, 1, "_EvictDeadInstances invokes CacheEvictDead RPC")
    AssertEq(IsObject(mock_client.last_evict_keys) ? mock_client.last_evict_keys.Length : -1, 0, "empty session set evicts with no alive keys")

    alive_sess_key := String(cur_pid) . "|" . String(cur_ct)
    CatiaEdgeAdvisor._sessions[alive_sess_key] := CatiaEdgeAdvisor._NewSession(alive_sess_key, cur_pid, cur_ct)
    mock_client.evict_calls := 0
    mock_client.last_evict_keys := ""
    CatiaEdgeAdvisor._EvictDeadInstances()
    AssertEq(CatiaEdgeAdvisor._GetSessionCount(), 1, "_EvictDeadInstances keeps alive current-process session")
    AssertEq(mock_client.evict_calls, 1, "_EvictDeadInstances invokes CacheEvictDead RPC with alive session")
    AssertTrue(IsObject(mock_client.last_evict_keys) && mock_client.last_evict_keys.Length == 1 && mock_client.last_evict_keys[1] == alive_sess_key, "_EvictDeadInstances passes alive inst keys")

    ; --- _OnCommand delegates to TriggerCommand and hides HUD ---
    CatiaEdgeAdvisor._active_hwnd := 4321
    CatiaEdgeAdvisor._busy_com := false
    CatiaEdgeAdvisor._last_sel_sig := "sigCmd"
    hud.visible := true
    hud.hide_calls := 0
    mock_client.trigger_calls := 0
    mock_client.last_trigger_hwnd := 0
    mock_client.last_trigger_cmd := ""
    mock_client.trigger_response := { ok: true, fallback: false, data: Map("ok", true, "cmd_kind", "fillet", "error", ""), error: "" }
    CatiaEdgeAdvisor._OnCommand("fillet")
    AssertEq(mock_client.trigger_calls, 1, "_OnCommand invokes client.TriggerCommand once")
    AssertEq(mock_client.last_trigger_hwnd, 4321, "_OnCommand passes active hwnd")
    AssertEq(mock_client.last_trigger_cmd, "fillet", "_OnCommand passes cmd_kind")
    AssertEq(hud.visible, false, "_OnCommand hides visible HUD")
    AssertTrue(hud.hide_calls >= 1, "_OnCommand calls HUD.Hide")
    AssertEq(CatiaEdgeAdvisor._status_text, "已触发命令: fillet", "_OnCommand reports triggered status")
    AssertEq(CatiaEdgeAdvisor._busy_com, false, "_OnCommand clears _busy_com")

    CatiaEdgeAdvisor._ResetAllSessions()
    AssertEq(CatiaEdgeAdvisor._GetSessionCount(), 0, "_ResetAllSessions clears all sessions")
} finally {
    CatiaEdgeAdvisor._running := false
    CatiaEdgeAdvisor._busy_com := false
    CatiaEdgeAdvisor._hud := orig_hud
    CatiaEdgeAdvisor.SetClient("")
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

_MockGetWindowPid(args*) {
    global _mock_window_pids
    hwnd := 0
    if (args.Length > 0) {
        last := args[args.Length]
        if IsNumber(last)
            hwnd := Integer(last)
    }
    if IsObject(_mock_window_pids) && _mock_window_pids.Has(hwnd)
        return _mock_window_pids[hwnd]
    return 0
}

_MockEvalAllowed(p*) {
    return { allowed: true, dialog: false, label: "Main_Interface" }
}

_MockInstKeyOther(p*) {
    return "2002|20002"
}

class MockEdgeAdvisorClient {
    snapshot_calls := 0
    dialog_calls := 0
    cache_clear_calls := 0
    evict_calls := 0
    last_evict_keys := ""
    match_calls := 0
    slice_calls := 0
    trigger_calls := 0
    last_trigger_hwnd := 0
    last_trigger_cmd := ""
    trigger_response := ""
    dialog_active := false
    status_calls := 0

    __New() {
        this.trigger_response := { ok: true, fallback: false, data: Map("ok", true, "cmd_kind", "", "error", ""), error: "" }
    }

    Snapshot(hwnd, allow_dialog_mode := false, prev_raw_dn_sig := "") {
        this.snapshot_calls += 1
        return { ok: true, fallback: false, data: { ok: true, count: 0, all_edges: [], seed: "", is_single_edge: false }, error: "" }
    }

    Match(hwnd, mode, apply := true, append := false, config := "") {
        this.match_calls += 1
        return { ok: true, fallback: false, data: Map("ok", true, "matched_count", 1, "unknown_count", 0, "applied", true), error: "" }
    }

    SliceLoop(hwnd, count_a, count_b, apply := true, append := false) {
        this.slice_calls += 1
        return { ok: true, fallback: false, data: Map("ok", true, "applied", true, "applied_count", 1, "count_a", count_a, "count_b", count_b, "max_a", 5, "max_b", 5, "matched_indices", [1], "is_closed", false, "stop_a", "", "stop_b", ""), error: "" }
    }

    TriggerCommand(hwnd, cmd_kind) {
        this.trigger_calls += 1
        this.last_trigger_hwnd := hwnd
        this.last_trigger_cmd := cmd_kind
        return this.trigger_response
    }

    DialogActive(hwnd) {
        this.dialog_calls += 1
        return { ok: true, fallback: false, data: Map("active", this.dialog_active ? true : false), error: "" }
    }

    CacheClear(hwnd := 0, inst_key := "") {
        this.cache_clear_calls += 1
        return { ok: true, fallback: false, data: Map("ok", true, "removed", 1), error: "" }
    }

    CacheEvictDead(alive_keys := "") {
        this.evict_calls += 1
        arr := []
        if (alive_keys is Map) {
            for k, _ in alive_keys
                arr.Push(String(k))
        } else if (alive_keys is Array) {
            for k in alive_keys
                arr.Push(String(k))
        }
        this.last_evict_keys := arr
        return { ok: true, fallback: false, data: Map("ok", true, "evicted", 0), error: "" }
    }

    Status() {
        this.status_calls += 1
        return { ok: true, fallback: false, data: Map("cache_size", 0, "active_sessions", 0, "total_scans", 0, "cache_hits", 0), error: "" }
    }
}

class MockHud {
    __New() {
        this.visible := false
        this.hide_calls := 0
        this.last_dir := ""
        this.params_calls := 0
        this.clear_visual_calls := 0
        this.last_status := ""
        this.status_calls := 0
        this.last_loop_state := ""
        this.loop_state_calls := 0
    }

    ClearSessionVisualState() {
        this.clear_visual_calls += 1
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
        this.last_loop_state := state
        this.loop_state_calls += 1
    }

    SetStatus(text := "") {
        this.last_status := text
        this.status_calls += 1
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
