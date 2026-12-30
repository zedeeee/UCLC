#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

#Include "..\..\Lib\UCLC_Trace.ahk"
#Include "..\..\Lib\CATIA_Connector.ahk"
#Include "..\..\Lib\UCLC_Core.ahk"

; Offline unit tests for CommandEngine native CatiaIntelClient routing.
; Zero GUI / zero popups / zero live CATIA dependency.
; Exit code: 0 = pass, 1 = fail.

OnError(_TestOnError)

g_passed := 0
g_failed := 0

class _TestCallback {
    static calls := 0
    static args := []

    static Reset() {
        _TestCallback.calls := 0
        _TestCallback.args := []
    }

    static Call(args*) {
        _TestCallback.calls += 1
        _TestCallback.args := []
        for arg in args
            _TestCallback.args.Push(arg)
    }
}

class _MockIntelClient {
    wb_queue := []
    start_queue := []
    wb_calls := []
    start_calls := []
    throw_start := false
    throw_wb := false

    __New() {
        this.wb_queue := []
        this.start_queue := []
        this.wb_calls := []
        this.start_calls := []
        this.throw_start := false
        this.throw_wb := false
    }

    CatiaGetWorkbench(pid := 0, hwnd := 0) {
        this.wb_calls.Push({ pid: pid, hwnd: hwnd })
        if (this.throw_wb)
            throw Error("wb rpc timeout")
        if (this.wb_queue.Length > 0)
            return this.wb_queue.RemoveAt(1)
        return { ok: true, fallback: false, data: Map("ok", true, "workbench_id", "", "channel", "ROT", "pid", pid, "error", ""), error: "" }
    }

    CatiaStartCommand(header_id, pid := 0, hwnd := 0) {
        this.start_calls.Push({ header_id: header_id, pid: pid, hwnd: hwnd })
        if (this.throw_start)
            throw Error("rpc timeout")
        if (this.start_queue.Length > 0)
            return this.start_queue.RemoveAt(1)
        return { ok: true, fallback: false, data: Map("ok", true, "channel", "ROT", "header_id", header_id, "pid", pid, "error", ""), error: "" }
    }
}

_RunAllTests()
FileAppend(Format("[SUMMARY] test_command_engine_routing: {} passed, {} failed`n", g_passed, g_failed), "*", "UTF-8")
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
    if (actual !== expected) {
        g_failed += 1
        FileAppend(Format("[FAIL] {} (expected='{}' [{}], actual='{}' [{}])`n", msg, String(expected), Type(expected), String(actual), Type(actual)), "*", "UTF-8")
    } else {
        g_passed += 1
    }
}

_TestOnError(err, mode) {
    msg := "[ERROR] " . err.File . ":" . err.Line . " " . err.Message
    FileAppend(msg . "`n", "*", "UTF-8")
    ExitApp(1)
    return 1
}

_IntelRes(ok, data, fallback := false, error := "") {
    return { ok: ok, fallback: fallback, data: data, error: error }
}

_PrepareAppSettings() {
    AppSettings.CATIA_Engine_Mode := "com_bifrost"
    AppSettings.CATIA_COM_Workbench := 1
    AppSettings.workbench_list := Map("CATPcfPartWkb", "")
    AppSettings.workbench_mapping := Map()
    AppSettings.com_wb_id_map := Map("COM_PART_ID", "CATPcfPartWkb")
    AppSettings.general_headers := Map()
    AppSettings.gsd_headers := Map()
    AppSettings.DEBUG_I := 0
}

_RunAllTests() {
    Utilities.DefineProp("_test_command_cb", { Call: _TestCallback.Call })
    _PrepareAppSettings()
    _TestClientAttachDetach()
    _TestResolveRootAndPid()
    _TestMatchCurrentWorkbench()
    _TestDispatchNativeChannels()
    _TestDispatchFailurePolicies()
    _TestTransportUnavailableLegacyFallback()
    _TestHudRouting()
}

; =============================================================================
; 1. Intel client attach / detach
; =============================================================================

_TestClientAttachDetach() {
    CommandEngine.SetIntelClient("")
    AssertEq(CommandEngine.GetIntelClient(), "", "Client: initially detached")
    AssertTrue(!CommandEngine._HasIntelClient(), "Client: _HasIntelClient false when detached")

    mock := _MockIntelClient()
    CommandEngine.SetIntelClient(mock)
    AssertTrue(CommandEngine.GetIntelClient() == mock, "Client: GetIntelClient returns attached mock")
    AssertTrue(CommandEngine._HasIntelClient(), "Client: _HasIntelClient true when attached")

    CommandEngine.SetIntelClient("")
    AssertEq(CommandEngine.GetIntelClient(), "", "Client: SetIntelClient('') detaches")
    AssertTrue(!CommandEngine._HasIntelClient(), "Client: _HasIntelClient false after detach")

    CommandEngine.SetIntelClient(mock)
    CommandEngine.SetIntelClient()
    AssertEq(CommandEngine.GetIntelClient(), "", "Client: SetIntelClient() default detaches")
    AssertTrue(!CommandEngine._HasIntelClient(), "Client: _HasIntelClient false after default detach")
}

; =============================================================================
; 2. Root / PID resolution safety
; =============================================================================

_TestResolveRootAndPid() {
    rp := CommandEngine._ResolveRootAndPid(0)
    AssertEq(rp.pid, 0, "RootPid: zero hwnd -> pid 0")
    AssertEq(rp.hwnd, 0, "RootPid: zero hwnd -> hwnd 0")

    rp := CommandEngine._ResolveRootAndPid(0x1234, 4321)
    AssertEq(rp.pid, 4321, "RootPid: synthetic hwnd keeps explicit pid safely")
    AssertEq(rp.hwnd, 0, "RootPid: synthetic hwnd resolves root hwnd to 0 (never passes child hwnd)")
}

; =============================================================================
; 3. match_current_workbench native routing / fallback
; =============================================================================

_TestMatchCurrentWorkbench() {
    _PrepareAppSettings()

    mock_hit := _MockIntelClient()
    mock_hit.wb_queue.Push(_IntelRes(true, Map("ok", true, "workbench_id", "COM_PART_ID", "channel", "ROT", "pid", 1, "error", "")))
    CommandEngine.SetIntelClient(mock_hit)
    wb_hit := CommandEngine.match_current_workbench(AppSettings.workbench_list, 0x2001)
    AssertEq(wb_hit, "CATPcfPartWkb", "Workbench: native hit maps via ResolveComWorkbenchId")
    AssertEq(mock_hit.wb_calls.Length, 1, "Workbench: native CatiaGetWorkbench called once")
    AssertEq(mock_hit.wb_calls[1].hwnd, 0, "Workbench: native lookup never passes synthetic/child hwnd")

    mock_miss := _MockIntelClient()
    mock_miss.wb_queue.Push(_IntelRes(true, Map("ok", true, "workbench_id", "UNKNOWN_WB", "channel", "ROT", "pid", 1, "error", "")))
    CommandEngine.SetIntelClient(mock_miss)
    wb_miss := CommandEngine.match_current_workbench(AppSettings.workbench_list, 0x2002)
    AssertTrue(wb_miss != "CATPcfPartWkb" && wb_miss != "", "Workbench: native mapping miss falls back cleanly")
    AssertEq(mock_miss.wb_calls.Length, 1, "Workbench: native miss still calls native once")

    mock_dom_fail := _MockIntelClient()
    mock_dom_fail.wb_queue.Push(_IntelRes(true, Map("ok", false, "workbench_id", "COM_PART_ID", "channel", "ROT", "pid", 1, "error", "no part")))
    CommandEngine.SetIntelClient(mock_dom_fail)
    wb_dom_fail := CommandEngine.match_current_workbench(AppSettings.workbench_list, 0x2003)
    AssertTrue(wb_dom_fail != "CATPcfPartWkb", "Workbench: native domain !ok does not map")
    AssertEq(mock_dom_fail.wb_calls.Length, 1, "Workbench: domain !ok does not retry native")

    CommandEngine.SetIntelClient("")
    AppSettings.CATIA_Engine_Mode := "com_bifrost"
    wb_offline := CommandEngine.match_current_workbench(AppSettings.workbench_list, 0x2004)
    AssertTrue(wb_offline != "CATPcfPartWkb" && wb_offline != "", "Workbench: offline legacy path returns non-native result")
    AssertEq(mock_dom_fail.wb_calls.Length, 1, "Workbench: offline does not call detached intel client")
}

; =============================================================================
; 4. _DispatchNativeCommand / ExecuteCatiaCommand single-dispatch channels
; =============================================================================

_TestDispatchNativeChannels() {
    _PrepareAppSettings()
    for channel in ["ROT", "Bifrost", "Power-Input"] {
        mock := _MockIntelClient()
        mock.start_queue.Push(_IntelRes(true, Map("ok", true, "channel", channel, "header_id", "CmdHdr", "pid", 77, "error", "")))
        CommandEngine.SetIntelClient(mock)

        res := CommandEngine.ExecuteCatiaCommand("CmdHdr", 0x3001, 77)
        AssertTrue(res.handled, "Dispatch " . channel . ": handled true")
        AssertTrue(res.sent, "Dispatch " . channel . ": sent true")
        AssertEq(res.channel, channel, "Dispatch " . channel . ": channel preserved")
        AssertEq(res.error, "", "Dispatch " . channel . ": no error")
        AssertTrue(!res.retry_legacy, "Dispatch " . channel . ": no legacy retry")
        AssertEq(mock.start_calls.Length, 1, "Dispatch " . channel . ": single dispatch only (no double Power-Input)")
        AssertEq(mock.start_calls[1].header_id, "CmdHdr", "Dispatch " . channel . ": header_id forwarded")
        AssertEq(mock.start_calls[1].pid, 77, "Dispatch " . channel . ": explicit pid forwarded")
        AssertEq(mock.start_calls[1].hwnd, 0, "Dispatch " . channel . ": never forwards synthetic/child hwnd")
        AssertTrue(!res.HasOwnProp("legacy_attempted"), "Dispatch " . channel . ": legacy path not attempted")
    }
}

; =============================================================================
; 5. Failure anti-reentry policies
; =============================================================================

_TestDispatchFailurePolicies() {
    _PrepareAppSettings()

    ; Native domain ok:false must fail closed without legacy retry
    mock_dom := _MockIntelClient()
    mock_dom.start_queue.Push(_IntelRes(true, Map("ok", false, "channel", "ROT", "header_id", "CmdHdr", "pid", 0, "error", "domain boom")))
    mock_dom.start_queue.Push(_IntelRes(true, Map("ok", false, "channel", "ROT", "header_id", "CmdHdr", "pid", 0, "error", "domain boom")))
    CommandEngine.SetIntelClient(mock_dom)
    d := CommandEngine._DispatchNativeCommand("CmdHdr", 0x4001, 88)
    AssertTrue(d.handled, "Domain fail: handled true")
    AssertTrue(!d.sent, "Domain fail: sent false")
    AssertEq(d.channel, "ROT", "Domain fail: channel preserved")
    AssertEq(d.error, "domain boom", "Domain fail: domain error preserved")
    AssertTrue(!d.retry_legacy, "Domain fail: no legacy retry")
    ex := CommandEngine.ExecuteCatiaCommand("CmdHdr", 0x4001, 88)
    AssertTrue(ex.handled && !ex.sent && !ex.retry_legacy, "Domain fail Execute: fail closed")
    AssertTrue(!ex.HasOwnProp("legacy_attempted"), "Domain fail Execute: no legacy attempt")
    AssertEq(mock_dom.start_calls.Length, 2, "Domain fail: one RPC per explicit invocation, no auto retry")

    ; RPC transport timeout/error after send must fail closed (anti-reentry)
    mock_timeout := _MockIntelClient()
    mock_timeout.start_queue.Push({ ok: false, fallback: true, data: "", error: "timeout after send" })
    mock_timeout.start_queue.Push({ ok: false, fallback: true, data: "", error: "timeout after send" })
    CommandEngine.SetIntelClient(mock_timeout)
    d := CommandEngine._DispatchNativeCommand("CmdHdr", 0x4002)
    AssertTrue(d.handled, "RPC timeout: handled true (anti-reentry)")
    AssertTrue(!d.sent, "RPC timeout: sent false")
    AssertTrue(!d.retry_legacy, "RPC timeout: no legacy retry")
    AssertEq(d.error, "timeout after send", "RPC timeout: error surfaced")
    ex := CommandEngine.ExecuteCatiaCommand("CmdHdr", 0x4002)
    AssertTrue(ex.handled && !ex.sent && !ex.retry_legacy, "RPC timeout Execute: fail closed")
    AssertTrue(!ex.HasOwnProp("legacy_attempted"), "RPC timeout Execute: no legacy attempt")
    AssertEq(mock_timeout.start_calls.Length, 2, "RPC timeout: one RPC per explicit invocation")

    ; Throwing client must also fail closed
    mock_throw := _MockIntelClient()
    mock_throw.throw_start := true
    CommandEngine.SetIntelClient(mock_throw)
    d := CommandEngine._DispatchNativeCommand("CmdHdr", 0x4003)
    AssertTrue(d.handled, "RPC throw: handled true")
    AssertTrue(!d.sent, "RPC throw: sent false")
    AssertTrue(!d.retry_legacy, "RPC throw: no legacy retry")
    AssertTrue(InStr(d.error, "rpc timeout") > 0, "RPC throw: error message preserved")
}

; =============================================================================
; 6. transport unavailable degrades to legacy CATIAConnector
; =============================================================================

_TestTransportUnavailableLegacyFallback() {
    _PrepareAppSettings()
    mock := _MockIntelClient()
    mock.start_queue.Push({ ok: false, fallback: true, data: "", error: "transport unavailable" })
    mock.start_queue.Push({ ok: false, fallback: true, data: "", error: "transport unavailable" })
    CommandEngine.SetIntelClient(mock)
    d := CommandEngine._DispatchNativeCommand("CmdHdr", 0x5001, 91)
    AssertTrue(!d.handled, "Transport unavailable: not handled natively")
    AssertTrue(!d.sent, "Transport unavailable: not sent natively")
    AssertTrue(d.retry_legacy, "Transport unavailable: retry_legacy true")
    AssertEq(d.error, "transport unavailable", "Transport unavailable: error preserved")

    AppSettings.CATIA_Engine_Mode := "legacy"
    ex := CommandEngine.ExecuteCatiaCommand("CmdHdr", 0x5001, 91)
    AssertTrue(ex.legacy_attempted, "Transport unavailable Execute: legacy CATIAConnector attempted")
    AssertEq(ex.legacy_status, 0, "Transport unavailable Execute: legacy status 0 in legacy mode")
    AssertTrue(!ex.sent, "Transport unavailable Execute: not sent")
    AssertTrue(!ex.handled, "Transport unavailable Execute: handled false")
    AssertEq(mock.start_calls.Length, 2, "Transport unavailable: one native RPC per explicit invocation")
}

; =============================================================================
; 7. resolve_hud_workbench / execute_hud_entry routing
; =============================================================================

_TestHudRouting() {
    _PrepareAppSettings()

    mock_wb_fail := _MockIntelClient()
    mock_wb_fail.wb_queue.Push(_IntelRes(true, Map("ok", false, "workbench_id", "", "channel", "", "pid", 1, "error", "no app")))
    CommandEngine.SetIntelClient(mock_wb_fail)
    wb_fail := CommandEngine.resolve_hud_workbench(0x6008)
    AssertEq(wb_fail.id, "CATAfrGeneralWks", "HUD workbench: native domain fail falls back to general")

    mock := _MockIntelClient()
    mock.wb_queue.Push(_IntelRes(true, Map("ok", true, "workbench_id", "COM_PART_ID", "channel", "ROT", "pid", 1, "error", "")))
    mock.start_queue.Push(_IntelRes(true, Map("ok", true, "channel", "ROT", "header_id", "CATPrtPadHdr", "pid", 1, "error", "")))
    CommandEngine.SetIntelClient(mock)

    wb := CommandEngine.resolve_hud_workbench(0x6001)
    AssertEq(wb.id, "CATPcfPartWkb", "HUD workbench: native CatiaGetWorkbench mapped")
    AssertEq(mock.wb_calls.Length, 1, "HUD workbench: one native workbench call")

    entry := Map("cmd_id", "CATPrtPadHdr", "callback", "_test_command_cb", "args", ["hello"])
    _TestCallback.Reset()
    res := CommandEngine.execute_hud_entry(entry, 0x6002)
    AssertTrue(res.ok, "HUD native success: ok true")
    AssertEq(res.code, "OK", "HUD native success: code OK")
    AssertTrue(res.silent, "HUD native success: silent true")
    AssertEq(res.msg, "", "HUD native success: empty msg")
    AssertEq(_TestCallback.calls, 1, "HUD native success: callback invoked exactly once")
    AssertEq(_TestCallback.args.Length, 1, "HUD native success: callback receives one arg")
    AssertEq(_TestCallback.args[1], "hello", "HUD native success: callback arg forwarded")
    AssertEq(mock.start_calls.Length, 1, "HUD native success: single native dispatch")
    AssertEq(mock.start_calls[1].header_id, "CATPrtPadHdr", "HUD native success: header_id forwarded")
    AssertEq(mock.start_calls[1].hwnd, 0, "HUD native success: never forwards synthetic/child hwnd")

    ; Native domain error -> COM_ERR, no callback
    mock.start_queue.Push(_IntelRes(true, Map("ok", false, "channel", "ROT", "header_id", "CATPrtPadHdr", "pid", 1, "error", "boom")))
    _TestCallback.Reset()
    res := CommandEngine.execute_hud_entry(entry, 0x6003)
    AssertTrue(!res.ok, "HUD domain fail: ok false")
    AssertEq(res.code, "COM_ERR", "HUD domain fail: code COM_ERR")
    AssertTrue(!res.silent, "HUD domain fail: not silent")
    AssertEq(res.msg, "boom", "HUD domain fail: msg preserved")
    AssertEq(_TestCallback.calls, 0, "HUD domain fail: callback not invoked")
    AssertEq(mock.start_calls.Length, 2, "HUD domain fail: single dispatch per call")

    ; Native empty channel + empty error -> NOT_READY, no callback
    mock.start_queue.Push(_IntelRes(true, Map("ok", false, "channel", "", "header_id", "CATPrtPadHdr", "pid", 0, "error", "")))
    _TestCallback.Reset()
    res := CommandEngine.execute_hud_entry(entry, 0x6004)
    AssertTrue(!res.ok, "HUD not-ready: ok false")
    AssertEq(res.code, "NOT_READY", "HUD not-ready: code NOT_READY")
    AssertEq(_TestCallback.calls, 0, "HUD not-ready: callback not invoked")

    ; Native RPC timeout -> COM_ERR, no callback
    mock.start_queue.Push({ ok: false, fallback: true, data: "", error: "timeout after send" })
    _TestCallback.Reset()
    res := CommandEngine.execute_hud_entry(entry, 0x6005)
    AssertTrue(!res.ok, "HUD RPC timeout: ok false")
    AssertEq(res.code, "COM_ERR", "HUD RPC timeout: code COM_ERR")
    AssertEq(res.msg, "timeout after send", "HUD RPC timeout: msg preserved")
    AssertEq(_TestCallback.calls, 0, "HUD RPC timeout: callback not invoked")

    ; Offline HUD fallback to legacy CATIAConnector path
    CommandEngine.SetIntelClient("")
    AppSettings.CATIA_Engine_Mode := "legacy"
    wb_offline := CommandEngine.resolve_hud_workbench(0x6006)
    AssertEq(wb_offline.id, "CATAfrGeneralWks", "HUD offline workbench: falls back to general workbench")
    start_calls_before := mock.start_calls.Length
    wb_calls_before := mock.wb_calls.Length
    _TestCallback.Reset()
    res := CommandEngine.execute_hud_entry(entry, 0x6007)
    AssertTrue(!res.ok, "HUD offline: legacy start_command not ready -> ok false")
    AssertEq(res.code, "NOT_READY", "HUD offline: code NOT_READY")
    AssertEq(_TestCallback.calls, 0, "HUD offline: callback not invoked")
    AssertEq(mock.start_calls.Length, start_calls_before, "HUD offline: detached intel start_command not called")
    AssertEq(mock.wb_calls.Length, wb_calls_before, "HUD offline: detached intel get_workbench not called")
}
