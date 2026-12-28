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

; Offline unit tests for event-driven CatiaEdgeAdvisor / CatiaEdgeService.
; Zero GUI, zero MsgBox, zero live CATIA dependency.
; Exit code: 0 = all pass, 1 = one or more failures.

failures := []
total := 0
_mock_doc_title := ""
_mock_snap_mode := "null"
_mock_part_sig := ""
_mock_snap_calls := 0
_mock_poll_calls := 0
_mock_dialog_calls := 0
_mock_ws_calls := 0
_mock_rs_calls := 0
_mock_measure_calls := 0
_mock_capture_calls := 0
_mock_dn_calls := 0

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
; 3. Blocked title OnForegroundChanged / click path: zero COM, HUD hidden
; =========================================================================
hud := MockHud()
_ResetAdvisorForTest(hud)
hud.visible := true
hud.hide_calls := 0
_mock_doc_title := "CTS80-79F01-005.CATDrawing"
_mock_snap_calls := 0
orig_title_desc := CatiaEdgeAdvisor.GetOwnPropDesc("_GetWindowTitleSafe")
orig_read_snap_desc := CatiaEdgeService.GetOwnPropDesc("ReadSelectionSnapshot")
orig_cursor_desc := CatiaEdgeAdvisor.GetOwnPropDesc("_CursorPos")
orig_catia_win_desc := CatiaEdgeAdvisor.GetOwnPropDesc("_IsCatiaProcessWindow")
try {
    CatiaEdgeAdvisor.DefineProp("_GetWindowTitleSafe", { Call: _MockGetWindowTitleSafe })
    CatiaEdgeService.DefineProp("ReadSelectionSnapshot", { Call: _MockReadSelectionSnapshot })
    CatiaEdgeAdvisor.DefineProp("_CursorPos", { Call: _MockCursorNearClick })
    CatiaEdgeAdvisor.DefineProp("_IsCatiaProcessWindow", { Call: _MockCatiaWindowTrue })

    CatiaEdgeAdvisor.OnForegroundChanged(1234)
    AssertEq(_mock_snap_calls, 0, "OnForegroundChanged blocked title issues zero ReadSelectionSnapshot")
    AssertEq(hud.visible, false, "OnForegroundChanged blocked title hides visible HUD")
    AssertEq(CatiaEdgeAdvisor._paused_by_fg, true, "OnForegroundChanged blocked title sets _paused_by_fg")

    hud.visible := true
    CatiaEdgeAdvisor._last_fg_title := "CTS80-79F01-005.CATDrawing"
    CatiaEdgeAdvisor._click_down := { x: 50, y: 50, tick: A_TickCount - 30, hwnd: 777, on_hud: false }
    CatiaEdgeAdvisor._OnLButtonUpHook()
    AssertEq(_mock_snap_calls, 0, "blocked title click path issues zero ReadSelectionSnapshot")
    AssertEq(hud.visible, false, "blocked title click path hides visible HUD")
    AssertEq(CatiaEdgeAdvisor._last_click, "", "blocked title click path clears _last_click")
    AssertEq(CatiaEdgeAdvisor._click_retry_left, 0, "blocked title click path cancels click retry")
} finally {
    CatiaEdgeAdvisor.DefineProp("_GetWindowTitleSafe", orig_title_desc)
    CatiaEdgeService.DefineProp("ReadSelectionSnapshot", orig_read_snap_desc)
    CatiaEdgeAdvisor.DefineProp("_CursorPos", orig_cursor_desc)
    CatiaEdgeAdvisor.DefineProp("_IsCatiaProcessWindow", orig_catia_win_desc)
}

; =========================================================================
; 4. _OnClickRetryTimer retry budget / hard outcomes
; =========================================================================
_ResetAdvisorForTest(hud)
hud.visible := false
orig_title_desc := CatiaEdgeAdvisor.GetOwnPropDesc("_GetWindowTitleSafe")
orig_read_snap_desc := CatiaEdgeService.GetOwnPropDesc("ReadSelectionSnapshot")
orig_eval_fg_desc := CatiaEdgeAdvisor.GetOwnPropDesc("_EvaluateForeground")
orig_inst_key_desc := CatiaEdgeAdvisor.GetOwnPropDesc("_GetInstanceKey")
orig_catia_win_desc := CatiaEdgeAdvisor.GetOwnPropDesc("_IsCatiaProcessWindow")
orig_retry_timer_fn := CatiaEdgeAdvisor._click_retry_timer_fn
try {
    CatiaEdgeAdvisor.DefineProp("_GetWindowTitleSafe", { Call: _MockGetWindowTitleSafe })
    CatiaEdgeService.DefineProp("ReadSelectionSnapshot", { Call: _MockReadSelectionSnapshot })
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
    CatiaEdgeService.DefineProp("ReadSelectionSnapshot", orig_read_snap_desc)
    CatiaEdgeAdvisor.DefineProp("_EvaluateForeground", orig_eval_fg_desc)
    CatiaEdgeAdvisor.DefineProp("_GetInstanceKey", orig_inst_key_desc)
    CatiaEdgeAdvisor.DefineProp("_IsCatiaProcessWindow", orig_catia_win_desc)
}

; =========================================================================
; 5. Esc dismiss hook mutual exclusion / _OnEscDismiss zero COM
; =========================================================================
_ResetAdvisorForTest(hud)
hud.visible := true
hud.pinned := false
_mock_snap_calls := 0
orig_read_snap_desc := CatiaEdgeService.GetOwnPropDesc("ReadSelectionSnapshot")
try {
    CatiaEdgeService.DefineProp("ReadSelectionSnapshot", { Call: _MockReadSelectionSnapshot })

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
    AssertEq(_mock_snap_calls, 0, "_OnEscDismiss issues zero ReadSelectionSnapshot")
} finally {
    CatiaEdgeService.DefineProp("ReadSelectionSnapshot", orig_read_snap_desc)
}

; =========================================================================
; 6. _OnHudWatchTimer far distance hides HUD with zero COM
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
orig_read_snap_desc := CatiaEdgeService.GetOwnPropDesc("ReadSelectionSnapshot")
orig_cursor_desc := CatiaEdgeAdvisor.GetOwnPropDesc("_CursorPos")
try {
    CatiaEdgeService.DefineProp("ReadSelectionSnapshot", { Call: _MockReadSelectionSnapshot })
    CatiaEdgeAdvisor.DefineProp("_CursorPos", { Call: _MockCursorFarFromAnchor })

    CatiaEdgeAdvisor._OnHudWatchTimer()
    AssertEq(hud.visible, false, "_OnHudWatchTimer cursor >260px hides HUD")
    AssertTrue(hud.hide_calls >= 1, "_OnHudWatchTimer calls HUD.Hide when far")
    AssertEq(CatiaEdgeAdvisor._dismissed_sig, "sigWatch", "_OnHudWatchTimer sets _dismissed_sig to last selection signature")
    AssertEq(CatiaEdgeAdvisor._keep_sub_view, false, "_OnHudWatchTimer clears _keep_sub_view")
    AssertEq(_mock_snap_calls, 0, "_OnHudWatchTimer issues zero ReadSelectionSnapshot")
} finally {
    CatiaEdgeService.DefineProp("ReadSelectionSnapshot", orig_read_snap_desc)
    CatiaEdgeAdvisor.DefineProp("_CursorPos", orig_cursor_desc)
}

; =========================================================================
; 7/8. CatiaEdgeService.ReadSelectionSnapshot dialog skip + reuse
; =========================================================================
_ResetAdvisorForTest(hud)
orig_sc_getapp := CatiaEdgeComScanner.GetOwnPropDesc("_GetApp")
orig_sc_getdoc := CatiaEdgeComScanner.GetOwnPropDesc("_GetActiveDoc")
orig_sc_getpart := CatiaEdgeComScanner.GetOwnPropDesc("_GetPart")
orig_sc_getspa := CatiaEdgeComScanner.GetOwnPropDesc("_GetWorkbenchSpa")
orig_sc_getsel := CatiaEdgeComScanner.GetOwnPropDesc("_GetSelection")
orig_sc_capture := CatiaEdgeComScanner.GetOwnPropDesc("_CaptureSelectionRefs")
orig_sc_measure := CatiaEdgeComScanner.GetOwnPropDesc("_MeasureEdgeRecord")
orig_brep_readdn := CatiaEdgeBrep.GetOwnPropDesc("_ReadDisplayName")
orig_brep_resolve := CatiaEdgeBrep.GetOwnPropDesc("_ResolveOwningSolidBody")
orig_svc_dialog := CatiaEdgeService.GetOwnPropDesc("IsFilletOrChamferDialogActive")
try {
    CatiaEdgeComScanner.DefineProp("_GetApp", { Call: _MockScannerGetApp })
    CatiaEdgeComScanner.DefineProp("_GetActiveDoc", { Call: _MockScannerGetActiveDoc })
    CatiaEdgeComScanner.DefineProp("_GetPart", { Call: _MockScannerGetPart })
    CatiaEdgeComScanner.DefineProp("_GetWorkbenchSpa", { Call: _MockScannerGetWorkbenchSpa })
    CatiaEdgeComScanner.DefineProp("_GetSelection", { Call: _MockScannerGetSelectionEmpty })
    CatiaEdgeComScanner.DefineProp("_CaptureSelectionRefs", { Call: _MockScannerCaptureSelectionRefs })
    CatiaEdgeComScanner.DefineProp("_MeasureEdgeRecord", { Call: _MockScannerMeasureEdgeRecord })
    CatiaEdgeBrep.DefineProp("_ReadDisplayName", { Call: _MockBrepReadDisplayName })
    CatiaEdgeBrep.DefineProp("_ResolveOwningSolidBody", { Call: _MockBrepResolveOwningSolidBody })
    CatiaEdgeService.DefineProp("IsFilletOrChamferDialogActive", { Call: _MockIsFilletDialogTrue })

    ; --- 7. allow_dialog_mode=false skips IsFilletOrChamferDialogActive ---
    _mock_dialog_calls := 0
    snap_no_dialog := CatiaEdgeService.ReadSelectionSnapshot(12345, false)
    AssertEq(_mock_dialog_calls, 0, "allow_dialog_mode=false skips IsFilletOrChamferDialogActive")
    AssertEq(snap_no_dialog.reason, "NO_SELECTION", "allow_dialog_mode=false continues to selection read")
    _mock_dialog_calls := 0
    snap_allow_dialog := CatiaEdgeService.ReadSelectionSnapshot(12345, true)
    AssertEq(_mock_dialog_calls, 1, "allow_dialog_mode=true calls IsFilletOrChamferDialogActive once")
    AssertEq(snap_allow_dialog.reason, "NO_SELECTION", "allow_dialog_mode=true still reads selection")

    ; --- 8. reuse skips workbench/body/measure/refs on identical raw_dn_sig ---
    CatiaEdgeComScanner.DefineProp("_GetSelection", { Call: _MockScannerGetSelectionEdge })
    _mock_ws_calls := 0
    _mock_rs_calls := 0
    _mock_measure_calls := 0
    _mock_capture_calls := 0
    _mock_dn_calls := 0
    snap_first := CatiaEdgeService.ReadSelectionSnapshot(12345, false)
    AssertEq(snap_first.ok, true, "first snapshot ok")
    AssertEq(snap_first.reused, false, "first snapshot reused == false")
    AssertEq(snap_first.raw_dn_sig, "n1:Edge1", "first snapshot raw_dn_sig built from display names")
    AssertEq(_mock_ws_calls, 1, "first snapshot calls _GetWorkbenchSpa once")
    AssertEq(_mock_rs_calls, 1, "first snapshot calls _ResolveOwningSolidBody once")
    AssertEq(_mock_measure_calls, 1, "first snapshot calls _MeasureEdgeRecord once")
    AssertEq(_mock_capture_calls, 1, "first snapshot calls _CaptureSelectionRefs once")
    AssertEq(_mock_dn_calls, 1, "first snapshot reuses check-loop display name in measure loop")

    _mock_ws_calls := 0
    _mock_rs_calls := 0
    _mock_measure_calls := 0
    _mock_capture_calls := 0
    _mock_dn_calls := 0
    snap_second := CatiaEdgeService.ReadSelectionSnapshot(12345, false, "", snap_first)
    AssertEq(snap_second.ok, true, "reused snapshot ok")
    AssertEq(snap_second.reused, true, "second snapshot reused == true")
    AssertEq(_mock_ws_calls, 0, "reused snapshot skips _GetWorkbenchSpa")
    AssertEq(_mock_rs_calls, 0, "reused snapshot skips _ResolveOwningSolidBody")
    AssertEq(_mock_measure_calls, 0, "reused snapshot skips _MeasureEdgeRecord")
    AssertEq(_mock_capture_calls, 0, "reused snapshot skips _CaptureSelectionRefs")
    AssertEq(snap_second.all_edges.Length, 1, "reused snapshot keeps all_edges length")
    AssertEq(snap_second.seed, snap_first.seed, "reused snapshot keeps seed")
} finally {
    CatiaEdgeComScanner.DefineProp("_GetApp", orig_sc_getapp)
    CatiaEdgeComScanner.DefineProp("_GetActiveDoc", orig_sc_getdoc)
    CatiaEdgeComScanner.DefineProp("_GetPart", orig_sc_getpart)
    CatiaEdgeComScanner.DefineProp("_GetWorkbenchSpa", orig_sc_getspa)
    CatiaEdgeComScanner.DefineProp("_GetSelection", orig_sc_getsel)
    CatiaEdgeComScanner.DefineProp("_CaptureSelectionRefs", orig_sc_capture)
    CatiaEdgeComScanner.DefineProp("_MeasureEdgeRecord", orig_sc_measure)
    CatiaEdgeBrep.DefineProp("_ReadDisplayName", orig_brep_readdn)
    CatiaEdgeBrep.DefineProp("_ResolveOwningSolidBody", orig_brep_resolve)
    CatiaEdgeService.DefineProp("IsFilletOrChamferDialogActive", orig_svc_dialog)
}

; =========================================================================
; Cleanup
; =========================================================================
CatiaEdgeAdvisor._running := false
CatiaEdgeAdvisor._busy_com := false
CatiaEdgeAdvisor._in_flight := false
CatiaEdgeAdvisor._hud := ""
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

_MockReadSelectionSnapshot(p*) {
    global _mock_snap_calls, _mock_snap_mode, _mock_part_sig
    _mock_snap_calls += 1
    mode := _mock_snap_mode
    if (mode == "null")
        return ""
    if (mode == "not_part")
        return { ok: false, reason: "NOT_PART_DESIGN", count: 0 }
    if (mode == "empty")
        return { ok: true, count: 0, all_edges: [], seed: "", is_single_edge: false }
    if (mode == "unchanged")
        return {
            ok: true,
            count: 1,
            sig: _mock_part_sig,
            all_edges: [{ ref: "e1", is_line: true }],
            seed: { ref: "e1", is_line: true },
            is_single_edge: true
        }
    return ""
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

_MockScannerGetApp(p*) {
    return FakeApp()
}

_MockScannerGetActiveDoc(p*) {
    return { Name: "Part1.CATPart" }
}

_MockScannerGetPart(p*) {
    return { Name: "Part1" }
}

_MockScannerGetWorkbenchSpa(p*) {
    global _mock_ws_calls
    _mock_ws_calls += 1
    return { Name: "SPA" }
}

_MockScannerGetSelectionEmpty(p*) {
    return ""
}

_MockScannerGetSelectionEdge(p*) {
    return FakeSel({ Type: "TriDimFeatEdge", DisplayName: "Edge1", Value: "v1", Reference: "r1" })
}

_MockScannerCaptureSelectionRefs(p*) {
    global _mock_capture_calls
    _mock_capture_calls += 1
    return ["ref1"]
}

_MockScannerMeasureEdgeRecord(p*) {
    global _mock_measure_calls
    _mock_measure_calls += 1
    return { display_name: "Edge1", is_line: true }
}

_MockBrepReadDisplayName(p*) {
    global _mock_dn_calls
    _mock_dn_calls += 1
    return "Edge1"
}

_MockBrepResolveOwningSolidBody(p*) {
    global _mock_rs_calls
    _mock_rs_calls += 1
    return { name: "PartBody", result_tag: "R1" }
}

_MockIsFilletDialogTrue(p*) {
    global _mock_dialog_calls
    _mock_dialog_calls += 1
    return true
}

class FakeApp {
    GetWorkbenchId() {
        return "PartDesign"
    }
}

class FakeSel {
    Count2 := 1
    Count := 1
    __New(item) {
        this._item := item
    }
    Item2(idx) {
        return this._item
    }
    Item(idx) {
        return this._item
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
    }

    SetStatus(text := "") {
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
