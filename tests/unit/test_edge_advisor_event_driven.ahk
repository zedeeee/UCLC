#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

class AppSettings {
    static CATIA_Engine_Mode := "com_bifrost"
    static EdgeAdvisor_Cfg := ""
    static DEBUG_I := false
    static config_obj := ""

    static GetEdgeAdvisorConfig() {
        return ""
    }
}

#Include ..\..\Lib\CATIA_Connector.ahk
#Include ..\..\Actions\catia_edge_advisor\CatiaEdgeAdvisor.ahk

; Offline unit tests for event-driven CatiaEdgeAdvisor controller.
; Zero GUI, zero MsgBox, zero live CATIA dependency.
; Exit code: 0 = all pass, 1 = one or more failures.

failures := []
total := 0
_mock_doc_title := ""
_mock_snap_mode := "null"
_mock_part_sig := ""
_mock_snap_calls := 0
_mock_poll_calls := 0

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
; 1. _IsBlockedDocTitle
; =========================================================================
AssertEq(CatiaEdgeAdvisor._IsBlockedDocTitle(".CATDrawing"), true, ".CATDrawing blocked")
AssertEq(CatiaEdgeAdvisor._IsBlockedDocTitle(".catdrawing"), true, ".catdrawing blocked (case-insensitive)")
AssertEq(CatiaEdgeAdvisor._IsBlockedDocTitle("[foo.CATDrawing]"), true, "[foo.CATDrawing] blocked")
AssertEq(CatiaEdgeAdvisor._IsBlockedDocTitle("[foo.CATDrawing]*"), true, "[foo.CATDrawing]* blocked")
AssertEq(CatiaEdgeAdvisor._IsBlockedDocTitle(".CATProcess"), true, ".CATProcess blocked")
AssertEq(CatiaEdgeAdvisor._IsBlockedDocTitle(".CATAnalysis"), true, ".CATAnalysis blocked")
AssertEq(CatiaEdgeAdvisor._IsBlockedDocTitle(".catalog"), true, ".catalog blocked")
AssertEq(CatiaEdgeAdvisor._IsBlockedDocTitle(".CATMaterial"), true, ".CATMaterial blocked")
AssertEq(CatiaEdgeAdvisor._IsBlockedDocTitle(".CATPart"), false, ".CATPart allowed")
AssertEq(CatiaEdgeAdvisor._IsBlockedDocTitle(".CATProduct"), false, ".CATProduct allowed")
AssertEq(CatiaEdgeAdvisor._IsBlockedDocTitle(".stp"), false, ".stp allowed")
AssertEq(CatiaEdgeAdvisor._IsBlockedDocTitle(""), false, "empty title allowed")
AssertEq(CatiaEdgeAdvisor._IsBlockedDocTitle("[Drawing1.CATPart]"), false, "[Drawing1.CATPart] allowed")

mock_client := MockEdgeAdvisorClient()
CatiaEdgeAdvisor.SetClient(mock_client)

; =========================================================================
; 2. Start() / single _PollTick() leaves no persistent polling
; =========================================================================
orig_poll_once_desc := CatiaEdgeAdvisor.GetOwnPropDesc("_PollOnce")
try {
    CatiaEdgeAdvisor.DefineProp("_PollOnce", { Call: _MockPollOnce })
    CatiaEdgeAdvisor._hud := ""
    CatiaEdgeAdvisor._running := false
    start_res := CatiaEdgeAdvisor.Start()
    AssertTrue(IsObject(start_res) && start_res.ok == true, "Start() returns ok")
    Sleep 300
    AssertEq(_mock_poll_calls, 0, "Start() does not schedule background polling")
    CatiaEdgeAdvisor._PollTick()
    AssertEq(_mock_poll_calls, 1, "single manual _PollTick() executes once")
    Sleep 350
    AssertEq(_mock_poll_calls, 1, "_PollTick() does not reschedule itself")
    CatiaEdgeAdvisor.Stop()
    AssertEq(CatiaEdgeAdvisor._running, false, "Stop() stops advisor")
} finally {
    CatiaEdgeAdvisor.DefineProp("_PollOnce", orig_poll_once_desc)
    CatiaEdgeAdvisor._running := false
}

; =========================================================================
; 3. Blocked title OnForegroundChanged / click path: zero RPC, HUD hidden
; =========================================================================
hud := MockHud()
_ResetAdvisorForTest(hud)
hud.visible := true
hud.hide_calls := 0
_mock_doc_title := "CTS80-79F01-005.CATDrawing"
_mock_snap_calls := 0
mock_client.snapshot_calls := 0
orig_title_desc := CatiaEdgeAdvisor.GetOwnPropDesc("_GetWindowTitleSafe")
orig_cursor_desc := CatiaEdgeAdvisor.GetOwnPropDesc("_CursorPos")
orig_catia_win_desc := CatiaEdgeAdvisor.GetOwnPropDesc("_IsCatiaProcessWindow")
try {
    CatiaEdgeAdvisor.DefineProp("_GetWindowTitleSafe", { Call: _MockGetWindowTitleSafe })
    CatiaEdgeAdvisor.DefineProp("_CursorPos", { Call: _MockCursorNearClick })
    CatiaEdgeAdvisor.DefineProp("_IsCatiaProcessWindow", { Call: _MockCatiaWindowTrue })

    CatiaEdgeAdvisor.OnForegroundChanged(1234)
    AssertEq(_mock_snap_calls, 0, "OnForegroundChanged blocked title issues zero snapshot RPC")
    AssertEq(mock_client.snapshot_calls, 0, "OnForegroundChanged blocked title issues zero client Snapshot call")
    AssertEq(hud.visible, false, "OnForegroundChanged blocked title hides visible HUD")
    AssertEq(CatiaEdgeAdvisor._paused_by_fg, true, "OnForegroundChanged blocked title sets _paused_by_fg")

    hud.visible := true
    CatiaEdgeAdvisor._last_fg_title := "CTS80-79F01-005.CATDrawing"
    CatiaEdgeAdvisor._click_down := { x: 50, y: 50, tick: A_TickCount - 30, hwnd: 777, on_hud: false }
    CatiaEdgeAdvisor._OnLButtonUpHook()
    AssertEq(_mock_snap_calls, 0, "blocked title click path issues zero snapshot RPC")
    AssertEq(hud.visible, false, "blocked title click path hides visible HUD")
    AssertEq(CatiaEdgeAdvisor._last_click, "", "blocked title click path clears _last_click")
    AssertEq(CatiaEdgeAdvisor._click_retry_left, 0, "blocked title click path cancels click retry")
} finally {
    CatiaEdgeAdvisor.DefineProp("_GetWindowTitleSafe", orig_title_desc)
    CatiaEdgeAdvisor.DefineProp("_CursorPos", orig_cursor_desc)
    CatiaEdgeAdvisor.DefineProp("_IsCatiaProcessWindow", orig_catia_win_desc)
}

; =========================================================================
; 4. _OnClickRetryTimer retry budget / hard outcomes
; =========================================================================
_ResetAdvisorForTest(hud)
hud.visible := false
orig_title_desc := CatiaEdgeAdvisor.GetOwnPropDesc("_GetWindowTitleSafe")
orig_eval_fg_desc := CatiaEdgeAdvisor.GetOwnPropDesc("_EvaluateForeground")
orig_inst_key_desc := CatiaEdgeAdvisor.GetOwnPropDesc("_GetInstanceKey")
orig_catia_win_desc := CatiaEdgeAdvisor.GetOwnPropDesc("_IsCatiaProcessWindow")
orig_retry_timer_fn := CatiaEdgeAdvisor._click_retry_timer_fn
try {
    CatiaEdgeAdvisor.DefineProp("_GetWindowTitleSafe", { Call: _MockGetWindowTitleSafe })
    CatiaEdgeAdvisor.DefineProp("_EvaluateForeground", { Call: _MockEvalAllowed })
    CatiaEdgeAdvisor.DefineProp("_GetInstanceKey", { Call: _MockInstanceKey })
    CatiaEdgeAdvisor.DefineProp("_IsCatiaProcessWindow", { Call: _MockCatiaWindowFalse })
    CatiaEdgeAdvisor._click_retry_timer_fn := _NoopTimer

    ; --- .CATPart, SNAP_NULL: 3 total calls (1 + max 2 retries) then stop ---
    _ResetRetryScenario("null", "Part1.CATPart", "")
    CatiaEdgeAdvisor._OnClickRetryTimer()
    CatiaEdgeAdvisor._OnClickRetryTimer()
    CatiaEdgeAdvisor._OnClickRetryTimer()
    AssertEq(_mock_snap_calls, 3, ".CATPart SNAP_NULL total calls == 3")
    AssertEq(CatiaEdgeAdvisor._click_retry_left, 0, ".CATPart SNAP_NULL retry budget exhausted")

    ; --- .CATProduct, UNCHANGED: 3 total calls then stop ---
    _ResetRetryScenario("unchanged", "Prod1.CATProduct", "n1:edge1")
    CatiaEdgeAdvisor._OnClickRetryTimer()
    CatiaEdgeAdvisor._OnClickRetryTimer()
    CatiaEdgeAdvisor._OnClickRetryTimer()
    AssertEq(_mock_snap_calls, 3, ".CATProduct UNCHANGED total calls == 3")
    AssertEq(CatiaEdgeAdvisor._click_retry_left, 0, ".CATProduct UNCHANGED retry budget exhausted")

    ; --- EMPTY: retries until confirmed, <= 3 calls, stops ---
    _ResetRetryScenario("empty", "Part1.CATPart", "")
    CatiaEdgeAdvisor._OnClickRetryTimer()
    CatiaEdgeAdvisor._OnClickRetryTimer()
    AssertTrue(_mock_snap_calls <= 3, "EMPTY total calls <= 3")
    AssertEq(CatiaEdgeAdvisor._click_retry_left, 0, "EMPTY retry stops with budget exhausted")

    ; --- NOT_PART_DESIGN: immediate stop, no retry ---
    _ResetRetryScenario("not_part", "Part1.CATPart", "")
    CatiaEdgeAdvisor._OnClickRetryTimer()
    AssertEq(_mock_snap_calls, 1, "NOT_PART_DESIGN stops immediately without retry")
    AssertEq(CatiaEdgeAdvisor._click_retry_left, 0, "NOT_PART_DESIGN cancels retry")

    ; --- EMPTY_CONFIRMED: immediate stop, no retry ---
    _ResetRetryScenario("empty", "Part1.CATPart", "")
    CatiaEdgeAdvisor._empty_streak := CatiaEdgeAdvisor.EMPTY_CONFIRM_STREAK - 1
    CatiaEdgeAdvisor._OnClickRetryTimer()
    AssertEq(_mock_snap_calls, 1, "EMPTY_CONFIRMED stops immediately without retry")
    AssertEq(CatiaEdgeAdvisor._click_retry_left, 0, "EMPTY_CONFIRMED cancels retry")
} finally {
    CatiaEdgeAdvisor._CancelClickRetry()
    CatiaEdgeAdvisor._click_retry_timer_fn := orig_retry_timer_fn
    CatiaEdgeAdvisor.DefineProp("_GetWindowTitleSafe", orig_title_desc)
    CatiaEdgeAdvisor.DefineProp("_EvaluateForeground", orig_eval_fg_desc)
    CatiaEdgeAdvisor.DefineProp("_GetInstanceKey", orig_inst_key_desc)
    CatiaEdgeAdvisor.DefineProp("_IsCatiaProcessWindow", orig_catia_win_desc)
}

; =========================================================================
; 5. Esc dismiss hook mutual exclusion / _OnEscDismiss zero RPC
; =========================================================================
_ResetAdvisorForTest(hud)
hud.visible := true
hud.pinned := false
_mock_snap_calls := 0
mock_client.snapshot_calls := 0
AssertEq(CatiaEdgeAdvisor._IsEscDismissActive(), true, "unpinned visible HUD: Esc dismiss active")
AssertEq(CatiaEdgeAdvisor._IsEscInterceptActive(), false, "unpinned visible HUD: Esc intercept inactive")
hud.pinned := true
AssertEq(CatiaEdgeAdvisor._IsEscDismissActive(), false, "pinned visible HUD: Esc dismiss inactive")
AssertEq(CatiaEdgeAdvisor._IsEscInterceptActive(), true, "pinned visible HUD: Esc intercept active")
AssertTrue(CatiaEdgeAdvisor._IsEscDismissActive() != CatiaEdgeAdvisor._IsEscInterceptActive(), "Esc dismiss and intercept strictly mutually exclusive")
hud.visible := false
AssertEq(CatiaEdgeAdvisor._IsEscDismissActive(), false, "hidden HUD: Esc dismiss inactive")
AssertEq(CatiaEdgeAdvisor._IsEscInterceptActive(), false, "hidden HUD: Esc intercept inactive")

hud.pinned := false
hud.visible := true
hud.hide_calls := 0
CatiaEdgeAdvisor._last_sel_sig := "sigEsc"
CatiaEdgeAdvisor._OnEscDismiss()
AssertEq(hud.visible, false, "_OnEscDismiss hides visible HUD")
AssertEq(hud.hide_calls, 1, "_OnEscDismiss calls HUD.Hide")
AssertEq(_mock_snap_calls, 0, "_OnEscDismiss issues zero snapshot RPC")
AssertEq(mock_client.snapshot_calls, 0, "_OnEscDismiss issues zero client Snapshot call")

; =========================================================================
; 6. _OnHudWatchTimer far distance hides HUD with zero RPC
; =========================================================================
_ResetAdvisorForTest(hud)
hud.visible := true
hud.pinned := false
hud.point_inside := false
hud.submenu_hovered := false
hud.edit_popup := false
hud.hide_calls := 0
CatiaEdgeAdvisor._last_sel_sig := "sigWatch"
CatiaEdgeAdvisor._last_anchor := { x: 10, y: 10 }
_mock_snap_calls := 0
mock_client.snapshot_calls := 0
orig_cursor_desc := CatiaEdgeAdvisor.GetOwnPropDesc("_CursorPos")
try {
    CatiaEdgeAdvisor.DefineProp("_CursorPos", { Call: _MockCursorFarFromAnchor })

    CatiaEdgeAdvisor._OnHudWatchTimer()
    AssertEq(hud.visible, false, "_OnHudWatchTimer cursor >260px hides HUD")
    AssertTrue(hud.hide_calls >= 1, "_OnHudWatchTimer calls HUD.Hide when far")
    AssertEq(CatiaEdgeAdvisor._dismissed_sig, "sigWatch", "_OnHudWatchTimer sets _dismissed_sig to last selection signature")
    AssertEq(CatiaEdgeAdvisor._keep_sub_view, false, "_OnHudWatchTimer clears _keep_sub_view")
    AssertEq(_mock_snap_calls, 0, "_OnHudWatchTimer issues zero snapshot RPC")
    AssertEq(mock_client.snapshot_calls, 0, "_OnHudWatchTimer issues zero client Snapshot call")
} finally {
    CatiaEdgeAdvisor.DefineProp("_CursorPos", orig_cursor_desc)
}

; =========================================================================
; 7. _OnSimilarMode delegates to EdgeAdvisorClient.Match
; =========================================================================
_ResetAdvisorForTest(hud)
mock7 := MockEdgeAdvisorClient()
CatiaEdgeAdvisor.SetClient(mock7)
CatiaEdgeAdvisor._active_hwnd := 4321
CatiaEdgeAdvisor._current_snapshot := { ok: true, count: 1, sig: "sigOld", raw_dn_sig: "rawOld", all_edges: [{ sig: "e1" }], seed: { sig: "e1" } }
_mock_snap_mode := "unchanged"
_mock_part_sig := "sigNew"
_mock_snap_calls := 0
mock7.match_response := { ok: true, fallback: false, data: Map("ok", true, "mode", "similar", "matched_count", 2, "unknown_count", 1, "applied", true, "message", ""), error: "" }
CatiaEdgeAdvisor._OnSimilarMode("similar", false)
AssertEq(mock7.match_calls, 1, "_OnSimilarMode invokes client.Match once")
AssertEq(mock7.last_match_hwnd, 4321, "_OnSimilarMode passes active hwnd")
AssertEq(mock7.last_match_mode, "similar", "_OnSimilarMode passes mode")
AssertEq(mock7.last_match_apply, true, "_OnSimilarMode passes apply=true")
AssertEq(mock7.last_match_append, false, "_OnSimilarMode passes append=false")
AssertTrue(mock7.last_match_cfg is Map, "_OnSimilarMode passes config Map")
cfg := mock7.last_match_cfg
AssertTrue(cfg.Has("strict_dir_tol_deg") && cfg.Has("strict_len_tol_mm") && cfg.Has("angle_tol_deg") && cfg.Has("len_tol_mm") && cfg.Has("sharp_angle_tol_deg"), "match config has tolerance fields")
AssertEq(cfg["filter_tangent"], true, "match config forces filter_tangent=true")
AssertEq(cfg["max_edges"], 2500, "match config max_edges default")
AssertEq(cfg["max_ms"], 3500, "match config max_ms default")
AssertEq(CatiaEdgeAdvisor._status_text, "已匹配 2 条（含 1 未判定）", "_OnSimilarMode unknown_count status")
AssertEq(hud.last_status, "已匹配 2 条（含 1 未判定）", "_OnSimilarMode updates HUD status")
AssertEq(CatiaEdgeAdvisor._keep_sub_view, true, "_OnSimilarMode applied keeps sub view")
AssertEq(mock7.snapshot_calls, 1, "_OnSimilarMode re-reads snapshot after apply")
AssertEq(CatiaEdgeAdvisor._last_sel_sig, "sigNew", "_OnSimilarMode syncs _last_sel_sig from new snapshot")

; --- transport failure -> 核心服务不可用 ---
CatiaEdgeAdvisor._keep_sub_view := false
mock7.match_response := { ok: false, fallback: true, data: "", error: "transport unavailable" }
CatiaEdgeAdvisor._OnSimilarMode("similar", false)
AssertEq(CatiaEdgeAdvisor._status_text, "核心服务不可用", "transport failure reports 核心服务不可用")
AssertEq(hud.last_status, "核心服务不可用", "transport failure updates HUD status")

; --- fused -> 超限熔断 (N边) ---
mock7.match_response := { ok: true, fallback: false, data: Map("ok", false, "fused", true, "reason", "TOO_MANY_EDGES", "total_seen", 3000, "message", "超限"), error: "" }
CatiaEdgeAdvisor._OnSimilarMode("similar", false)
AssertEq(CatiaEdgeAdvisor._status_text, "超限熔断 (3000边)", "fused response reports 超限熔断 (N边)")
AssertEq(hud.last_status, "超限熔断 (3000边)", "fused response updates HUD status")

; --- error response message ---
mock7.match_response := { ok: true, fallback: false, data: Map("ok", false, "reason", "BODY_SEARCH_FAILED", "message", ""), error: "" }
CatiaEdgeAdvisor._OnSimilarMode("similar", false)
AssertEq(CatiaEdgeAdvisor._status_text, "当前 Body 边线搜索失败，已中止（禁止回退全文档）", "BODY_SEARCH_FAILED reports body search failure")
AssertTrue(CatiaEdgeAdvisor._busy_com == false, "error response leaves _busy_com false")

; --- matched_count 0 ---
mock7.match_response := { ok: true, fallback: false, data: Map("ok", true, "matched_count", 0, "unknown_count", 0, "applied", false), error: "" }
CatiaEdgeAdvisor._OnSimilarMode("similar", false)
AssertEq(CatiaEdgeAdvisor._status_text, "无匹配边（未改动原选区）", "zero matches reports no-match status")

; --- applied false ---
CatiaEdgeAdvisor._keep_sub_view := false
mock7.match_response := { ok: true, fallback: false, data: Map("ok", true, "matched_count", 2, "unknown_count", 0, "applied", false), error: "" }
CatiaEdgeAdvisor._OnSimilarMode("similar", false)
AssertEq(CatiaEdgeAdvisor._status_text, "应用选区失败", "applied=false reports apply failure")
AssertEq(CatiaEdgeAdvisor._keep_sub_view, false, "applied=false keeps _keep_sub_view false")

; =========================================================================
; 8. _OnSimilarMode loop / _OnLoopStep SliceLoop delegation
; =========================================================================
_ResetAdvisorForTest(hud)
mock8 := MockEdgeAdvisorClient()
CatiaEdgeAdvisor.SetClient(mock8)
CatiaEdgeAdvisor._running := true
CatiaEdgeAdvisor._active_hwnd := 4321
CatiaEdgeAdvisor._active_inst_key := "111|1001"
CatiaEdgeAdvisor._active_pid := 111
_mock_snap_mode := "unchanged"
_mock_part_sig := "sigLoop"
_mock_snap_calls := 0
orig_inst_key_desc8 := CatiaEdgeAdvisor.GetOwnPropDesc("_GetInstanceKey")
try {
    CatiaEdgeAdvisor.DefineProp("_GetInstanceKey", { Call: _MockInstanceKey })
    loop_obj := Map("count_a", 2, "count_b", 3, "max_a", 5, "max_b", 6, "is_closed", false, "stop_a", "", "stop_b", "", "matched_indices", [1, 2])
    mock8.match_response := { ok: true, fallback: false, data: Map("ok", true, "mode", "loop", "matched_count", 2, "unknown_count", 0, "applied", true, "loop", loop_obj), error: "" }
    CatiaEdgeAdvisor._OnSimilarMode("loop", false)
    AssertTrue(IsObject(CatiaEdgeAdvisor._loop_plan) && CatiaEdgeAdvisor._loop_plan == loop_obj, "_OnSimilarMode loop stores _loop_plan")
    AssertEq(CatiaEdgeAdvisor._loop_count_a, 2, "loop init count_a")
    AssertEq(CatiaEdgeAdvisor._loop_count_b, 3, "loop init count_b")
    AssertEq(CatiaEdgeAdvisor._loop_hwnd, 4321, "loop init hwnd")
    AssertEq(CatiaEdgeAdvisor._loop_inst_key, "111|1001", "loop init inst key")
    AssertTrue(hud.loop_state_calls >= 1, "loop init updates HUD loop state")
    AssertEq(hud.last_loop_state.count_a, 2, "loop init HUD count_a")
    AssertEq(hud.last_loop_state.count_b, 3, "loop init HUD count_b")
    AssertEq(CatiaEdgeAdvisor._status_text, "已选 2 条边", "loop init status")

    mock8.slice_response := { ok: true, fallback: false, data: Map("ok", true, "applied", true, "applied_count", 3, "count_a", 3, "count_b", 3, "max_a", 5, "max_b", 6, "matched_indices", [1, 2, 3], "is_closed", false, "stop_a", "", "stop_b", ""), error: "" }
    hud.loop_state_calls := 0
    prev_snaps := mock8.snapshot_calls
    CatiaEdgeAdvisor._OnLoopStep("a", 1)
    AssertEq(mock8.slice_calls, 1, "_OnLoopStep invokes client.SliceLoop once")
    AssertEq(mock8.last_slice_hwnd, 4321, "_OnLoopStep passes loop hwnd")
    AssertEq(mock8.last_slice_a, 3, "_OnLoopStep passes next_a")
    AssertEq(mock8.last_slice_b, 3, "_OnLoopStep passes count_b")
    AssertEq(mock8.last_slice_apply, true, "_OnLoopStep passes apply=true")
    AssertEq(mock8.last_slice_append, false, "_OnLoopStep passes append=false")
    AssertEq(CatiaEdgeAdvisor._loop_count_a, 3, "_OnLoopStep updates _loop_count_a")
    AssertEq(CatiaEdgeAdvisor._loop_count_b, 3, "_OnLoopStep updates _loop_count_b")
    AssertEq(CatiaEdgeAdvisor._keep_sub_view, true, "_OnLoopStep keeps sub view")
    AssertEq(mock8.snapshot_calls, prev_snaps + 1, "_OnLoopStep re-reads snapshot")
    AssertTrue(hud.loop_state_calls >= 1, "_OnLoopStep updates HUD loop state")
    AssertEq(hud.last_loop_state.count_a, 3, "_OnLoopStep HUD count_a")
    AssertEq(hud.last_status, "Loop 已选 3 条（A:3/5 B:3/6）", "_OnLoopStep updates HUD status")
    AssertEq(CatiaEdgeAdvisor._status_text, "Loop 已选 3 条（A:3/5 B:3/6）", "_OnLoopStep updates _status_text")
} finally {
    CatiaEdgeAdvisor.DefineProp("_GetInstanceKey", orig_inst_key_desc8)
}

; =========================================================================
; Cleanup
; =========================================================================
CatiaEdgeAdvisor._running := false
CatiaEdgeAdvisor._busy_com := false
CatiaEdgeAdvisor._in_flight := false
CatiaEdgeAdvisor._hud := ""
CatiaEdgeAdvisor.SetClient("")
CatiaEdgeAdvisor._ResetAllSessions()
CatiaEdgeAdvisor._CancelDebounce()
CatiaEdgeAdvisor._CancelClickRetry()
CatiaEdgeAdvisor._StopHudWatchTimer()

if (failures.Length > 0) {
    for msg in failures
        FileAppend(msg . "`n", "*")
    FileAppend(Format("FAIL: {1}/{2} assertions failed.`n", failures.Length, total), "*")
    ExitApp(1)
}
FileAppend(Format("PASS: {1}/{1} assertions passed.`n", total), "*")
ExitApp(0)

_ResetAdvisorForTest(test_hud) {
    CatiaEdgeAdvisor._running := true
    CatiaEdgeAdvisor._in_flight := false
    CatiaEdgeAdvisor._busy_com := false
    CatiaEdgeAdvisor._paused_by_fg := false
    CatiaEdgeAdvisor._hud := test_hud
    if IsObject(test_hud) {
        test_hud.visible := false
        if test_hud.HasOwnProp("hide_calls")
            test_hud.hide_calls := 0
    }
    CatiaEdgeAdvisor._ResetAllSessions()
    CatiaEdgeAdvisor._CancelDebounce()
    CatiaEdgeAdvisor._CancelClickRetry()
    CatiaEdgeAdvisor._StopHudWatchTimer()
    CatiaEdgeAdvisor._last_sel_sig := ""
    CatiaEdgeAdvisor._last_anchor := ""
    CatiaEdgeAdvisor._current_snapshot := ""
    CatiaEdgeAdvisor._last_click := ""
    CatiaEdgeAdvisor._click_down := ""
    CatiaEdgeAdvisor._last_fg_title := ""
    CatiaEdgeAdvisor._dismissed_sig := ""
    CatiaEdgeAdvisor._empty_streak := 0
    CatiaEdgeAdvisor._snap_null_streak := 0
    CatiaEdgeAdvisor._keep_sub_view := false
    CatiaEdgeAdvisor._restore_hud_pending := false
    CatiaEdgeAdvisor._last_poll_outcome := ""
    CatiaEdgeAdvisor._active_inst_key := ""
    CatiaEdgeAdvisor._active_pid := 0
    CatiaEdgeAdvisor._active_hwnd := 0
    CatiaEdgeAdvisor._active_similar_mode := ""
    CatiaEdgeAdvisor._loop_plan := ""
    CatiaEdgeAdvisor._loop_count_a := 0
    CatiaEdgeAdvisor._loop_count_b := 0
    CatiaEdgeAdvisor._loop_hwnd := 0
    CatiaEdgeAdvisor._loop_inst_key := ""
    CatiaEdgeAdvisor._cfg := CatiaEdgeAdvisor._DefaultCfg()
}

_ResetRetryScenario(mode, title, sig) {
    global _mock_snap_mode, _mock_doc_title, _mock_part_sig, _mock_snap_calls
    _mock_snap_mode := mode
    _mock_doc_title := title
    _mock_part_sig := sig
    _mock_snap_calls := 0
    CatiaEdgeAdvisor._running := true
    CatiaEdgeAdvisor._in_flight := false
    CatiaEdgeAdvisor._busy_com := false
    CatiaEdgeAdvisor._paused_by_fg := false
    CatiaEdgeAdvisor._snap_null_streak := 0
    CatiaEdgeAdvisor._empty_streak := 0
    CatiaEdgeAdvisor._dismissed_sig := ""
    CatiaEdgeAdvisor._last_sel_sig := sig
    CatiaEdgeAdvisor._click_prev_sig := sig
    CatiaEdgeAdvisor._click_retry_left := CatiaEdgeAdvisor.MAX_CLICK_RETRIES
    CatiaEdgeAdvisor._click_retry_hwnd := 4321
    CatiaEdgeAdvisor._click_retry_inst_key := ""
    CatiaEdgeAdvisor._last_anchor := ""
    CatiaEdgeAdvisor._keep_sub_view := false
    CatiaEdgeAdvisor._restore_hud_pending := false
    CatiaEdgeAdvisor._active_inst_key := "111|1001"
    CatiaEdgeAdvisor._active_pid := 111
    CatiaEdgeAdvisor._active_hwnd := 4321
    CatiaEdgeAdvisor._last_poll_outcome := ""
    CatiaEdgeAdvisor._cfg := CatiaEdgeAdvisor._DefaultCfg()
}

_NoopTimer(*) {
}

_MockPollOnce(p*) {
    global _mock_poll_calls
    _mock_poll_calls += 1
}

_MockGetWindowTitleSafe(p*) {
    global _mock_doc_title
    return _mock_doc_title
}

_MockCursorNearClick(p*) {
    return { x: 52, y: 51 }
}

_MockCursorFarFromAnchor(p*) {
    return { x: 500, y: 500 }
}

_MockCatiaWindowTrue(p*) {
    return true
}

_MockCatiaWindowFalse(p*) {
    return false
}

_MockEvalAllowed(p*) {
    return { allowed: true, dialog: false, label: "Main_Interface" }
}

_MockInstanceKey(p*) {
    return "111|1001"
}

class MockEdgeAdvisorClient {
    snapshot_calls := 0
    dialog_calls := 0
    cache_clear_calls := 0
    evict_calls := 0
    last_evict_keys := ""
    match_calls := 0
    last_match_hwnd := 0
    last_match_mode := ""
    last_match_apply := false
    last_match_append := false
    last_match_cfg := ""
    match_response := ""
    slice_calls := 0
    last_slice_hwnd := 0
    last_slice_a := 0
    last_slice_b := 0
    last_slice_apply := false
    last_slice_append := false
    slice_response := ""
    trigger_calls := 0
    last_trigger_hwnd := 0
    last_trigger_cmd := ""
    trigger_response := ""
    dialog_active := false
    status_calls := 0

    __New() {
        this.match_response := { ok: true, fallback: false, data: Map("ok", true, "matched_count", 1, "unknown_count", 0, "applied", true), error: "" }
        this.slice_response := { ok: true, fallback: false, data: Map("ok", true, "applied", true, "applied_count", 1, "count_a", 1, "count_b", 1, "max_a", 5, "max_b", 5, "matched_indices", [1], "is_closed", false, "stop_a", "", "stop_b", ""), error: "" }
        this.trigger_response := { ok: true, fallback: false, data: Map("ok", true, "cmd_kind", "", "error", ""), error: "" }
    }

    Snapshot(hwnd, allow_dialog_mode := false, prev_raw_dn_sig := "") {
        global _mock_snap_calls, _mock_snap_mode, _mock_part_sig
        this.snapshot_calls += 1
        _mock_snap_calls += 1
        mode := _mock_snap_mode
        data := ""
        if (mode == "null")
            return { ok: true, fallback: false, data: "", error: "" }
        if (mode == "not_part")
            data := { ok: false, reason: "NOT_PART_DESIGN", count: 0 }
        else if (mode == "empty")
            data := { ok: true, count: 0, all_edges: [], seed: "", is_single_edge: false }
        else if (mode == "unchanged")
            data := { ok: true, count: 1, sig: _mock_part_sig, all_edges: [{ ref: "e1", is_line: true }], seed: { ref: "e1", is_line: true }, is_single_edge: true }
        else
            return { ok: true, fallback: false, data: "", error: "" }
        return { ok: true, fallback: false, data: data, error: "" }
    }

    Match(hwnd, mode, apply := true, append := false, config := "") {
        this.match_calls += 1
        this.last_match_hwnd := hwnd
        this.last_match_mode := mode
        this.last_match_apply := apply ? true : false
        this.last_match_append := append ? true : false
        this.last_match_cfg := config
        return this.match_response
    }

    SliceLoop(hwnd, count_a, count_b, apply := true, append := false) {
        this.slice_calls += 1
        this.last_slice_hwnd := hwnd
        this.last_slice_a := count_a
        this.last_slice_b := count_b
        this.last_slice_apply := apply ? true : false
        this.last_slice_append := append ? true : false
        return this.slice_response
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
        this.pinned := false
        this.point_inside := false
        this.submenu_hovered := false
        this.edit_popup := false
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
        return this.point_inside ? true : false
    }

    IsSubmenuHovered() {
        return this.submenu_hovered ? true : false
    }

    IsSubmenuPinned() {
        return this.pinned ? true : false
    }

    IsEditPopupActive() {
        return this.edit_popup ? true : false
    }

    UnpinAndHideSubmenu() {
        this.pinned := false
    }

    Show(x, y, view := "") {
        this.visible := true
    }

    Destroy() {
    }
}
