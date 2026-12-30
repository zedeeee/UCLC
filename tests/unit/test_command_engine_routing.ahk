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

class _LegacyConnectorStub {
    static calls := []
    static status := 1

    static Reset(status := 1) {
        _LegacyConnectorStub.calls := []
        _LegacyConnectorStub.status := status
    }

    static Call(target, command_id, is_hwnd := true, timeout_ms := 0, mode := "") {
        _LegacyConnectorStub.calls.Push({
            target: target,
            command_id: command_id,
            is_hwnd: is_hwnd,
            timeout_ms: timeout_ms,
            mode: mode
        })
        return _LegacyConnectorStub.status
    }
}

class _ResolveTargetStub {
    static hwnd := 0x7001
    static calls := []

    static Reset(hwnd) {
        _ResolveTargetStub.hwnd := hwnd
        _ResolveTargetStub.calls := []
    }

    static Call(power_input_hwnd := 0) {
        _ResolveTargetStub.calls.Push(power_input_hwnd)
        return _ResolveTargetStub.hwnd
    }
}

class _RootPidStub {
    static pid := 4242
    static hwnd := 0
    static calls := []

    static Reset(pid := 4242, hwnd := 0) {
        _RootPidStub.pid := pid
        _RootPidStub.hwnd := hwnd
        _RootPidStub.calls := []
    }

    static Call(target_hwnd := 0, explicit_pid := 0) {
        _RootPidStub.calls.Push({ target_hwnd: target_hwnd, explicit_pid: explicit_pid })
        return { pid: _RootPidStub.pid, hwnd: _RootPidStub.hwnd }
    }
}

class _PowerInputStub {
    static edit_lookup_calls := 0
    static send_enter_calls := 0
    static submit_calls := 0

    static Reset() {
        _PowerInputStub.edit_lookup_calls := 0
        _PowerInputStub.send_enter_calls := 0
        _PowerInputStub.submit_calls := 0
    }

    static GetEditHwnd() {
        _PowerInputStub.edit_lookup_calls += 1
        return 0
    }

    static SafeSendEnter(hwnd) {
        _PowerInputStub.send_enter_calls += 1
        return false
    }

    static Submit(cmd_id, hwnd) {
        _PowerInputStub.submit_calls += 1
        return false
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
    _TestExecuteNativeAndLegacyRouting()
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

; =============================================================================
; 8. CommandEngine.execute native/legacy routing + callback suppression
; =============================================================================

_TestExecuteNativeAndLegacyRouting() {
    _PrepareAppSettings()
    orig_resolve_desc := CommandEngine.GetOwnPropDesc("resolve_com_target_hwnd")
    orig_root_desc := CommandEngine.GetOwnPropDesc("_ResolveRootAndPid")
    orig_legacy_desc := CATIAConnector.GetOwnPropDesc("start_command")
    orig_pi_edit_desc := CATIAWindow.GetOwnPropDesc("get_power_input_edit_hwnd")
    orig_pi_enter_desc := CATIAInstance.GetOwnPropDesc("safe_send_enter_static")
    orig_pi_submit_desc := CATIAInstance.GetOwnPropDesc("submit_power_input_command")

    fake_com_hwnd := 0x7001
    fake_pi_hwnd := 0x7FFE7002
    try {
        CommandEngine.DefineProp("resolve_com_target_hwnd", { Call: _ResolveTargetStub.Call })
        CommandEngine.DefineProp("_ResolveRootAndPid", { Call: _RootPidStub.Call })
        CATIAConnector.DefineProp("start_command", { Call: _LegacyConnectorStub.Call })
        CATIAWindow.DefineProp("get_power_input_edit_hwnd", { Call: _PowerInputStub.GetEditHwnd })
        CATIAInstance.DefineProp("safe_send_enter_static", { Call: _PowerInputStub.SafeSendEnter })
        CATIAInstance.DefineProp("submit_power_input_command", { Call: _PowerInputStub.Submit })

        AppSettings.alias_obj := Map(
            "CATPcfPartWkb", Map(
                "FILLET", Map("command", "CATPrtPadHdr", "callback", "_test_command_cb", "args", ["alias-arg"])
            )
        )

        ; 1. Native success on Power-Input channel -> callback once, no legacy, no second Power-Input
        _PowerInputStub.Reset()
        _ResolveTargetStub.Reset(fake_com_hwnd)
        _RootPidStub.Reset(4242, 0)
        _LegacyConnectorStub.Reset(1)
        _TestCallback.Reset()
        mock := _MockIntelClient()
        mock.wb_queue.Push(_IntelRes(true, Map("ok", true, "workbench_id", "COM_PART_ID", "channel", "ROT", "pid", 4242, "error", "")))
        mock.start_queue.Push(_IntelRes(true, Map("ok", true, "channel", "Power-Input", "header_id", "CATPrtPadHdr", "pid", 4242, "error", "")))
        CommandEngine.SetIntelClient(mock)
        CommandEngine.execute("FILLET", "alias", fake_pi_hwnd)
        AssertEq(mock.start_calls.Length, 1, "Execute native Power-Input: CatiaStartCommand called once")
        AssertEq(mock.start_calls[1].header_id, "CATPrtPadHdr", "Execute native Power-Input: header_id routed from alias")
        AssertEq(mock.start_calls[1].pid, 4242, "Execute native Power-Input: resolved pid forwarded")
        AssertEq(_TestCallback.calls, 1, "Execute native Power-Input: callback invoked once")
        AssertEq(_TestCallback.args.Length, 1, "Execute native Power-Input: callback receives alias args")
        AssertEq(_TestCallback.args[1], "alias-arg", "Execute native Power-Input: callback arg forwarded")
        AssertEq(_LegacyConnectorStub.calls.Length, 0, "Execute native Power-Input: legacy CATIAConnector.start_command not called")
        AssertEq(_PowerInputStub.edit_lookup_calls, 0, "Execute native Power-Input: no Power-Input edit lookup")
        AssertEq(_PowerInputStub.send_enter_calls, 0, "Execute native Power-Input: no second Power-Input submission")
        AssertEq(_PowerInputStub.submit_calls, 0, "Execute native Power-Input: no submit_power_input_command fallback")

        ; 2. Native domain ok:false -> fail closed, no legacy retry, no callback
        _PowerInputStub.Reset()
        _LegacyConnectorStub.Reset(1)
        _TestCallback.Reset()
        mock_dom := _MockIntelClient()
        mock_dom.wb_queue.Push(_IntelRes(true, Map("ok", true, "workbench_id", "COM_PART_ID", "channel", "ROT", "pid", 4242, "error", "")))
        dom_fail := _IntelRes(true, Map("ok", false, "channel", "Power-Input", "header_id", "CATPrtPadHdr", "pid", 4242, "error", "rejected"))
        mock_dom.start_queue.Push(dom_fail)
        mock_dom.start_queue.Push(dom_fail)
        CommandEngine.SetIntelClient(mock_dom)
        CommandEngine.execute("FILLET", "alias", fake_pi_hwnd)
        AssertEq(mock_dom.start_calls.Length, 1, "Execute native domain fail: single CatiaStartCommand attempt")
        AssertEq(_LegacyConnectorStub.calls.Length, 0, "Execute native domain fail: legacy CATIAConnector.start_command not called")
        AssertEq(_TestCallback.calls, 0, "Execute native domain fail: callback not invoked")
        AssertEq(_PowerInputStub.edit_lookup_calls, 0, "Execute native domain fail: no Power-Input edit lookup")
        AssertEq(_PowerInputStub.send_enter_calls, 0, "Execute native domain fail: no Power-Input submission")
        d_fail := CommandEngine._DispatchNativeCommand("CATPrtPadHdr", fake_com_hwnd)
        AssertTrue(!d_fail.retry_legacy, "Execute native domain fail: retry_legacy false")
        AssertTrue(!d_fail.sent, "Execute native domain fail: dispatch sent false")
        AssertEq(d_fail.error, "rejected", "Execute native domain fail: domain error preserved")
        AssertEq(mock_dom.start_calls.Length, 2, "Execute native domain fail: one RPC per explicit invocation")

        ; 3. Native transport unavailable -> legacy CATIAConnector.start_command called cleanly
        _PowerInputStub.Reset()
        _LegacyConnectorStub.Reset(1)
        _TestCallback.Reset()
        mock_unavail_exec := _MockIntelClient()
        mock_unavail_exec.wb_queue.Push(_IntelRes(true, Map("ok", true, "workbench_id", "COM_PART_ID", "channel", "ROT", "pid", 4242, "error", "")))
        mock_unavail_exec.start_queue.Push({ ok: false, fallback: true, data: "", error: "transport unavailable" })
        CommandEngine.SetIntelClient(mock_unavail_exec)
        CommandEngine.execute("FILLET", "alias", fake_pi_hwnd)
        AssertEq(mock_unavail_exec.start_calls.Length, 1, "Execute transport unavailable: native attempt counted")
        AssertEq(_LegacyConnectorStub.calls.Length, 1, "Execute transport unavailable: legacy CATIAConnector.start_command called once")
        AssertEq(_LegacyConnectorStub.calls[1].target, fake_com_hwnd, "Execute transport unavailable: legacy target hwnd forwarded")
        AssertEq(_LegacyConnectorStub.calls[1].command_id, "CATPrtPadHdr", "Execute transport unavailable: legacy command id forwarded")
        AssertTrue(_LegacyConnectorStub.calls[1].is_hwnd, "Execute transport unavailable: legacy called in hwnd mode")
        AssertEq(_TestCallback.calls, 1, "Execute transport unavailable: callback invoked once after legacy success")
        AssertEq(_PowerInputStub.send_enter_calls, 0, "Execute transport unavailable: no Power-Input submission after legacy success")

        ; 4. Space-on-empty path: native when live, legacy fallback on transport unavailable
        _PowerInputStub.Reset()
        _LegacyConnectorStub.Reset(1)
        mock_live := _MockIntelClient()
        mock_live.start_queue.Push(_IntelRes(true, Map("ok", true, "channel", "ROT", "header_id", "CATAfrRedoOrRepeatHdr", "pid", 4242, "error", "")))
        CommandEngine.SetIntelClient(mock_live)
        res_live := CommandEngine.ExecuteCatiaCommand("CATAfrRedoOrRepeatHdr", 0x7101)
        AssertTrue(res_live.handled && res_live.sent, "ExecuteCatiaCommand live: handled and sent true")
        AssertEq(res_live.channel, "ROT", "ExecuteCatiaCommand live: native channel preserved")
        AssertTrue(!res_live.retry_legacy, "ExecuteCatiaCommand live: no legacy retry")
        AssertEq(mock_live.start_calls.Length, 1, "ExecuteCatiaCommand live: native CatiaStartCommand called once")
        AssertEq(mock_live.start_calls[1].header_id, "CATAfrRedoOrRepeatHdr", "ExecuteCatiaCommand live: repeat header forwarded")
        AssertEq(mock_live.start_calls[1].pid, 4242, "ExecuteCatiaCommand live: resolved pid forwarded")
        AssertEq(_LegacyConnectorStub.calls.Length, 0, "ExecuteCatiaCommand live: legacy CATIAConnector.start_command not called")

        mock_unavail_redo := _MockIntelClient()
        mock_unavail_redo.start_queue.Push({ ok: false, fallback: true, data: "", error: "transport unavailable" })
        CommandEngine.SetIntelClient(mock_unavail_redo)
        res_fallback := CommandEngine.ExecuteCatiaCommand("CATAfrRedoOrRepeatHdr", 0x7102)
        AssertTrue(!res_fallback.handled, "ExecuteCatiaCommand unavailable: handled false")
        AssertTrue(res_fallback.legacy_attempted, "ExecuteCatiaCommand unavailable: legacy attempted")
        AssertEq(res_fallback.legacy_status, 1, "ExecuteCatiaCommand unavailable: legacy status surfaced")
        AssertEq(mock_unavail_redo.start_calls.Length, 1, "ExecuteCatiaCommand unavailable: native attempt counted")
        AssertEq(_LegacyConnectorStub.calls.Length, 1, "ExecuteCatiaCommand unavailable: legacy CATIAConnector.start_command called once")
        AssertEq(_LegacyConnectorStub.calls[1].target, 4242, "ExecuteCatiaCommand unavailable: legacy called with resolved pid")
        AssertEq(_LegacyConnectorStub.calls[1].command_id, "CATAfrRedoOrRepeatHdr", "ExecuteCatiaCommand unavailable: repeat header forwarded to legacy")
        AssertTrue(!_LegacyConnectorStub.calls[1].is_hwnd, "ExecuteCatiaCommand unavailable: legacy uses pid mode when hwnd unresolved")
    } finally {
        CommandEngine.DefineProp("resolve_com_target_hwnd", orig_resolve_desc)
        CommandEngine.DefineProp("_ResolveRootAndPid", orig_root_desc)
        CATIAConnector.DefineProp("start_command", orig_legacy_desc)
        CATIAWindow.DefineProp("get_power_input_edit_hwnd", orig_pi_edit_desc)
        CATIAInstance.DefineProp("safe_send_enter_static", orig_pi_enter_desc)
        CATIAInstance.DefineProp("submit_power_input_command", orig_pi_submit_desc)
        CommandEngine.SetIntelClient("")
    }
}
