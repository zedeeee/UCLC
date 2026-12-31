#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

#Include "..\..\src\shell\CatiaIntelClient.ahk"

; Unit & live integration tests for CatiaIntelClient and CommandCaptureSampler.
; Zero GUI / zero popups. Live tests auto-run when bin\uclc-core.exe exists
; (or fail closed when UCLC_REQUIRE_LIVE_CORE=1).

OnError(_TestOnError)

g_passed := 0
g_failed := 0

_RunAllTests()
FileAppend(Format("[SUMMARY] test_catia_intel_client: {} passed, {} failed`n", g_passed, g_failed), "*", "UTF-8")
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

_Get(obj, key, default := "") {
    if (obj is Map && obj.Has(key))
        return obj[key]
    return default
}

_Prop(obj, key, default := "") {
    if (obj is Map)
        return obj.Has(key) ? obj[key] : default
    if (IsObject(obj) && ObjHasOwnProp(obj, key))
        return obj.%key%
    return default
}

_RunAllTests() {
    _RunOfflineClientTests()
    _RunOfflineSamplerTests()
    _RunLiveTests()
}

; =============================================================================
; 1. Offline mock transport tests
; =============================================================================

_RunOfflineClientTests() {
    mock := MockIntelTransport()
    intel := CatiaIntelClient(mock)

    ; --- catalog.* ---
    res := intel.CatalogStatus()
    AssertTrue(res.ok && !res.fallback && res.error == "", "Client: CatalogStatus success shape")
    AssertEq(mock.LastMethod(), "catalog.status", "Client: CatalogStatus method")
    AssertTrue(mock.LastParams() is Map, "Client: CatalogStatus params is Map")

    res := intel.CatalogScan(Map("install_roots", ["C:\CATIA"], "scan_dlls", false, "full_rebuild", true))
    AssertTrue(res.ok && !res.fallback, "Client: CatalogScan success")
    AssertEq(mock.LastMethod(), "catalog.scan", "Client: CatalogScan method")
    scan_params := mock.LastParams()
    AssertTrue(scan_params["install_roots"] is Array && scan_params["install_roots"].Length == 1, "Client: CatalogScan forwards install_roots")
    AssertTrue(scan_params["scan_dlls"] == JSON.false, "Client: CatalogScan encodes scan_dlls=false as JSON bool")
    AssertTrue(scan_params["full_rebuild"] == JSON.true, "Client: CatalogScan encodes full_rebuild=true as JSON bool")

    res := intel.CatalogScan(Map("auto_discover", false))
    AssertTrue(res.ok && !res.fallback, "Client: CatalogScan(auto_discover=false) success")
    AssertTrue(mock.LastParams()["auto_discover"] == JSON.false, "Client: CatalogScan encodes auto_discover=false as JSON bool")
    res := intel.CatalogScan(Map("auto_discover", true))
    AssertTrue(res.ok && !res.fallback, "Client: CatalogScan(auto_discover=true) success")
    AssertTrue(mock.LastParams()["auto_discover"] == JSON.true, "Client: CatalogScan encodes auto_discover=true as JSON bool")

    res := intel.CatalogScanStart(Map("install_roots", ["C:\CATIA"], "scan_dlls", false, "full_rebuild", true, "auto_discover", true))
    AssertTrue(res.ok && !res.fallback, "Client: CatalogScanStart success")
    AssertEq(mock.LastMethod(), "catalog.scan_start", "Client: CatalogScanStart method")
    start_scan_params := mock.LastParams()
    AssertTrue(start_scan_params["install_roots"] is Array && start_scan_params["install_roots"].Length == 1, "Client: CatalogScanStart forwards install_roots")
    AssertTrue(start_scan_params["scan_dlls"] == JSON.false, "Client: CatalogScanStart encodes scan_dlls=false as JSON bool")
    AssertTrue(start_scan_params["full_rebuild"] == JSON.true, "Client: CatalogScanStart encodes full_rebuild=true as JSON bool")
    AssertTrue(start_scan_params["auto_discover"] == JSON.true, "Client: CatalogScanStart encodes auto_discover=true as JSON bool")

    res := intel.CatalogScanStatus()
    AssertTrue(res.ok && !res.fallback, "Client: CatalogScanStatus success")
    AssertEq(mock.LastMethod(), "catalog.scan_status", "Client: CatalogScanStatus method")
    status_params := mock.LastParams()
    AssertTrue(status_params is Map && status_params.Count == 0, "Client: CatalogScanStatus sends empty Map params")

    res := intel.CatalogSearch("凸台", "PartDesign", 10)
    AssertTrue(res.ok && !res.fallback, "Client: CatalogSearch success")
    AssertEq(mock.LastMethod(), "catalog.search", "Client: CatalogSearch method")
    search_params := mock.LastParams()
    AssertEq(search_params["query"], "凸台", "Client: CatalogSearch forwards query")
    AssertEq(search_params["workbench_id"], "PartDesign", "Client: CatalogSearch forwards workbench_id")
    AssertEq(Integer(search_params["limit"]), 10, "Client: CatalogSearch forwards limit")

    res := intel.CatalogSearch("Pad")
    AssertTrue(res.ok, "Client: CatalogSearch default success")
    default_search_params := mock.LastParams()
    AssertTrue(!default_search_params.Has("workbench_id"), "Client: CatalogSearch omits empty workbench_id")
    AssertEq(Integer(default_search_params["limit"]), 20, "Client: CatalogSearch default limit == 20")

    res := intel.CatalogList("", 50, 0)
    AssertTrue(res.ok && !res.fallback, "Client: CatalogList success")
    AssertEq(mock.LastMethod(), "catalog.list", "Client: CatalogList method")
    list_params := mock.LastParams()
    AssertTrue(!list_params.Has("workbench_id"), "Client: CatalogList omits empty workbench_id")
    AssertEq(Integer(list_params["limit"]), 50, "Client: CatalogList forwards limit")
    AssertEq(Integer(list_params["offset"]), 0, "Client: CatalogList forwards offset")

    res := intel.CatalogList("PartDesign", 25, 50)
    AssertTrue(res.ok && !res.fallback, "Client: CatalogList with workbench success")
    list_wb_params := mock.LastParams()
    AssertEq(list_wb_params["workbench_id"], "PartDesign", "Client: CatalogList forwards workbench_id")
    AssertEq(Integer(list_wb_params["limit"]), 25, "Client: CatalogList forwards explicit limit")
    AssertEq(Integer(list_wb_params["offset"]), 50, "Client: CatalogList forwards explicit offset")

    res := intel.CatalogGet("CATPrtPadHdr")
    AssertTrue(res.ok, "Client: CatalogGet success")
    AssertEq(mock.LastMethod(), "catalog.get", "Client: CatalogGet method")
    AssertEq(mock.LastParams()["header_id"], "CATPrtPadHdr", "Client: CatalogGet forwards header_id")

    ; --- toolbar.* ---
    res := intel.ToolbarProbeWindow(0x1234, false, true, 64)
    AssertTrue(res.ok, "Client: ToolbarProbeWindow success")
    AssertEq(mock.LastMethod(), "toolbar.probe_window", "Client: ToolbarProbeWindow method")
    probe_params := mock.LastParams()
    AssertEq(Integer(probe_params["hwnd"]), 0x1234, "Client: ToolbarProbeWindow forwards hwnd")
    AssertTrue(probe_params["include_l2_pixels"] == JSON.false, "Client: ToolbarProbeWindow encodes include_l2_pixels")
    AssertTrue(probe_params["diff_with_last"] == JSON.true, "Client: ToolbarProbeWindow encodes diff_with_last")
    AssertEq(Integer(probe_params["max_controls"]), 64, "Client: ToolbarProbeWindow forwards max_controls")

    before_buttons := [Map("hwnd", 100, "control_id", 1, "label", "Pad", "active", false)]
    after_buttons := [Map("hwnd", 100, "control_id", 1, "label", "Pad", "active", true)]
    res := intel.ToolbarDiff(before_buttons, after_buttons)
    AssertTrue(res.ok, "Client: ToolbarDiff success")
    AssertEq(mock.LastMethod(), "toolbar.diff", "Client: ToolbarDiff method")
    diff_params := mock.LastParams()
    AssertTrue(diff_params["before"] is Map && diff_params["before"]["buttons"] is Array, "Client: ToolbarDiff wraps before buttons")
    AssertEq(diff_params["before"]["buttons"].Length, 1, "Client: ToolbarDiff before button count")
    AssertTrue(diff_params["before"]["buttons"][1]["active"] == JSON.false, "Client: ToolbarDiff encodes before active bool")
    AssertTrue(diff_params["after"]["buttons"][1]["active"] == JSON.true, "Client: ToolbarDiff encodes after active bool")

    res := intel.ToolbarDiff(Map("buttons", before_buttons), Map("buttons", after_buttons))
    AssertTrue(res.ok && mock.LastParams()["before"]["buttons"].Length == 1, "Client: ToolbarDiff accepts snapshot maps")

    plain_before := [{ hwnd: 1, control_id: 2, label: "Pad", active: false }]
    plain_after := [{ hwnd: 1, control_id: 2, label: "Pad", active: true }]
    res := intel.ToolbarDiff(plain_before, plain_after)
    AssertTrue(res.ok, "Client: ToolbarDiff accepts plain Object buttons")
    plain_params := mock.LastParams()
    AssertTrue(plain_params["before"]["buttons"][1] is Map, "Client: ToolbarDiff converts plain Object button to Map")
    AssertTrue(plain_params["before"]["buttons"][1]["active"] == JSON.false, "Client: ToolbarDiff encodes plain Object active=false as JSON.false")
    AssertTrue(plain_params["after"]["buttons"][1]["active"] == JSON.true, "Client: ToolbarDiff encodes plain Object active=true as JSON.true")

    res := intel.ToolbarClearCache(0x4321)
    AssertTrue(res.ok, "Client: ToolbarClearCache success")
    AssertEq(mock.LastMethod(), "toolbar.clear_cache", "Client: ToolbarClearCache method")
    AssertEq(Integer(mock.LastParams()["hwnd"]), 0x4321, "Client: ToolbarClearCache forwards hwnd")
    res := intel.ToolbarClearCache()
    AssertTrue(res.ok && !mock.LastParams().Has("hwnd"), "Client: ToolbarClearCache omits zero hwnd")

    ; --- capture.* ---
    res := intel.CaptureStart()
    AssertTrue(res.ok && mock.LastMethod() == "capture.start", "Client: CaptureStart")
    res := intel.CaptureStop()
    AssertTrue(res.ok && mock.LastMethod() == "capture.stop", "Client: CaptureStop")
    res := intel.CaptureClear()
    AssertTrue(res.ok && mock.LastMethod() == "capture.clear", "Client: CaptureClear")
    res := intel.CaptureStatus()
    AssertTrue(res.ok && mock.LastMethod() == "capture.status", "Client: CaptureStatus")

    res := intel.CaptureIngestSignal(Map("kind", "click", "pid", 10, "hwnd", 20, "is_catia_window", true))
    AssertTrue(res.ok && mock.LastMethod() == "capture.ingest_signal", "Client: CaptureIngestSignal")
    AssertEq(mock.LastParams()["kind"], "click", "Client: CaptureIngestSignal forwards kind")
    AssertTrue(mock.LastParams()["is_catia_window"] == JSON.true, "Client: CaptureIngestSignal encodes is_catia_window")

    res := intel.CaptureFlush(555)
    AssertTrue(res.ok && mock.LastMethod() == "capture.flush", "Client: CaptureFlush")
    AssertEq(Integer(mock.LastParams()["now_ms"]), 555, "Client: CaptureFlush forwards now_ms")

    res := intel.CapturePoll(7, 12, 900)
    AssertTrue(res.ok && mock.LastMethod() == "capture.poll", "Client: CapturePoll")
    AssertEq(Integer(mock.LastParams()["since_seq"]), 7, "Client: CapturePoll forwards since_seq")
    AssertEq(Integer(mock.LastParams()["limit"]), 12, "Client: CapturePoll forwards limit")
    AssertEq(Integer(mock.LastParams()["now_ms"]), 900, "Client: CapturePoll forwards now_ms")

    ; --- catia.* ---
    res := intel.CatiaConfigure(Map("mode", "legacy", "use_com_workbench", false))
    AssertTrue(res.ok && mock.LastMethod() == "catia.configure", "Client: CatiaConfigure")
    AssertEq(mock.LastParams()["mode"], "legacy", "Client: CatiaConfigure forwards mode")
    AssertTrue(mock.LastParams()["use_com_workbench"] == JSON.false, "Client: CatiaConfigure encodes use_com_workbench")

    res := intel.CatiaStatus()
    AssertTrue(res.ok && mock.LastMethod() == "catia.status", "Client: CatiaStatus")
    res := intel.CatiaListInstances()
    AssertTrue(res.ok && mock.LastMethod() == "catia.list_instances", "Client: CatiaListInstances")

    res := intel.CatiaGetWorkbench(111, 222)
    AssertTrue(res.ok && mock.LastMethod() == "catia.get_workbench", "Client: CatiaGetWorkbench")
    AssertEq(Integer(mock.LastParams()["pid"]), 111, "Client: CatiaGetWorkbench forwards pid")
    AssertEq(Integer(mock.LastParams()["hwnd"]), 222, "Client: CatiaGetWorkbench forwards hwnd")

    res := intel.CatiaStartCommand("CATPrtPadHdr", 111, 222)
    AssertTrue(res.ok && mock.LastMethod() == "catia.start_command", "Client: CatiaStartCommand")
    AssertEq(mock.LastParams()["header_id"], "CATPrtPadHdr", "Client: CatiaStartCommand forwards header_id")
    AssertEq(Integer(mock.LastParams()["pid"]), 111, "Client: CatiaStartCommand forwards pid")
    AssertEq(Integer(mock.LastParams()["hwnd"]), 222, "Client: CatiaStartCommand forwards hwnd")

    ; --- catalog.scan timeout_ms forwarding ---
    mock3 := MockIntelTransport3Arg()
    intel3 := CatiaIntelClient(mock3)
    res := intel3.CatalogScan(Map())
    AssertTrue(res.ok && !res.fallback, "Client timeout: CatalogScan default success")
    AssertEq(mock3.LastMethod(), "catalog.scan", "Client timeout: CatalogScan default method")
    AssertEq(Integer(mock3.calls[1]["timeout_ms"]), 60000, "Client timeout: CatalogScan default timeout_ms == 60000")
    res := intel3.CatalogScan(Map(), 15000)
    AssertTrue(res.ok && !res.fallback, "Client timeout: CatalogScan custom success")
    AssertEq(Integer(mock3.calls[2]["timeout_ms"]), 15000, "Client timeout: CatalogScan forwards custom timeout_ms == 15000")
    res := intel3.CatalogStatus()
    AssertTrue(res.ok, "Client timeout: CatalogStatus via 3-arg mock success")
    AssertEq(Integer(mock3.calls[3]["timeout_ms"]), 0, "Client timeout: non-scan RPC leaves timeout_ms at default 0")

    res := intel3.CatalogScanStart(Map())
    AssertTrue(res.ok && !res.fallback, "Client timeout: CatalogScanStart default success")
    AssertEq(mock3.LastMethod(), "catalog.scan_start", "Client timeout: CatalogScanStart default method")
    AssertEq(Integer(mock3.calls[4]["timeout_ms"]), 5000, "Client timeout: CatalogScanStart default timeout_ms == 5000")
    res := intel3.CatalogScanStart(Map(), 500)
    AssertTrue(res.ok && !res.fallback, "Client timeout: CatalogScanStart custom success")
    AssertEq(Integer(mock3.calls[5]["timeout_ms"]), 500, "Client timeout: CatalogScanStart forwards custom timeout_ms == 500")
    res := intel3.CatalogScanStatus()
    AssertTrue(res.ok && !res.fallback, "Client timeout: CatalogScanStatus default success")
    AssertEq(mock3.LastMethod(), "catalog.scan_status", "Client timeout: CatalogScanStatus default method")
    AssertEq(Integer(mock3.calls[6]["timeout_ms"]), 3000, "Client timeout: CatalogScanStatus default timeout_ms == 3000")
    res := intel3.CatalogScanStatus(2500)
    AssertTrue(res.ok && !res.fallback, "Client timeout: CatalogScanStatus custom success")
    AssertEq(Integer(mock3.calls[7]["timeout_ms"]), 2500, "Client timeout: CatalogScanStatus forwards custom timeout_ms == 2500")

    res := intel.CatalogScan(Map("scan_dlls", false), 15000)
    AssertTrue(res.ok && !res.fallback, "Client timeout: 2-arg mock still works when timeout_ms passed")

    ; --- unavailable transports ---
    unavailable := CatiaIntelClient("")
    res := unavailable.CatalogStatus()
    AssertEq(res.ok, false, "Client unavailable: ok false")
    AssertEq(res.fallback, true, "Client unavailable: fallback true")
    AssertEq(res.data, "", "Client unavailable: data empty")
    AssertEq(res.error, "transport unavailable", "Client unavailable: error message")

    non_transport := CatiaIntelClient(Map())
    res := non_transport.CatalogStatus()
    AssertEq(res.error, "transport unavailable", "Client non-transport object: error message")

    ; --- throwing transport degrades gracefully ---
    failing := MockIntelTransport()
    failing.errors["catalog.search"] := "mock search exploded"
    failing_intel := CatiaIntelClient(failing)
    res := failing_intel.CatalogSearch("Pad")
    AssertEq(res.ok, false, "Client throw: ok false")
    AssertEq(res.fallback, true, "Client throw: fallback true")
    AssertEq(res.data, "", "Client throw: data empty")
    AssertEq(res.error, "mock search exploded", "Client throw: error surfaces exception message")

    ; --- UclcCoreBridge-shaped wrapper ---
    bridge_client := MockBridgeClient()
    bridge := UclcCoreBridge({ client_factory: (opts) => bridge_client })
    AssertEq(bridge.Start(), true, "Client bridge: UclcCoreBridge starts")
    bridge_intel := CatiaIntelClient(bridge)
    res := bridge_intel.CatalogStatus()
    AssertTrue(res.ok && !res.fallback && res.error == "", "Client bridge: CatalogStatus via bridge")
    AssertEq(bridge_client.calls.Length, 1, "Client bridge: one RPC forwarded")
    AssertEq(bridge_client.calls[1]["method"], "catalog.status", "Client bridge: forwards catalog.status")

    bridge.Shutdown()
    res := bridge_intel.CatalogStatus()
    AssertEq(res.ok, false, "Client bridge unavailable: ok false")
    AssertEq(res.fallback, true, "Client bridge unavailable: fallback true")
    AssertEq(res.error, "transport unavailable", "Client bridge unavailable: error message")
    AssertEq(bridge_client.calls.Length, 1, "Client bridge unavailable: no RPC sent")

    unstarted := UclcCoreBridge({ client_factory: (opts) => bridge_client })
    unstarted_intel := CatiaIntelClient(unstarted)
    res := unstarted_intel.CatalogStatus()
    AssertEq(res.ok, false, "Client unstarted bridge: ok false")
    AssertEq(res.fallback, true, "Client unstarted bridge: fallback true")
    AssertEq(res.error, "transport unavailable", "Client unstarted bridge: error message")
    unstarted.Shutdown()
}

; =============================================================================
; 2. Offline CommandCaptureSampler tests
; =============================================================================

_RunOfflineSamplerTests() {
    clock := Map("now", 1000)
    is_catia := (hwnd) => hwnd == 0x1234
    intel := MockCaptureIntel()
    sampler := CommandCaptureSampler(intel, Map("clock_fn", () => clock["now"], "is_catia_fn", is_catia))

    ; --- stopped state ignores signals locally ---
    AssertTrue(!sampler.IsActive(), "Sampler: initially inactive")
    res := sampler.EmitClick(100, 0x1234)
    AssertTrue(_Prop(res, "skipped", false), "Sampler: stopped state skips click")
    AssertEq(intel.ingest_calls.Length, 0, "Sampler: stopped state sends no ingest RPC")

    ; --- start arms core capture ---
    AssertEq(sampler.Start(), true, "Sampler: Start returns true")
    AssertEq(intel.active_calls, 1, "Sampler: Start calls capture.start")
    AssertTrue(sampler.IsActive(), "Sampler: active after Start")

    ; --- non-CATIA HWND is filtered locally ---
    res := sampler.EmitClick(100, 0x9999)
    AssertTrue(_Prop(res, "skipped", false), "Sampler: non-CATIA hwnd skipped")
    AssertEq(intel.ingest_calls.Length, 0, "Sampler: non-CATIA hwnd sends no ingest RPC")

    ; --- active state sends exact signal payloads ---
    clock["now"] := 1000
    sampler.EmitClick(100, 0x1234, "PartDesign", "Button")
    clock["now"] := 1010
    sampler.EmitMenuOpen(100, 0x1234)
    clock["now"] := 1020
    sampler.EmitMenuItem(100, 0x1234, "凸台...", "PartDesign")
    clock["now"] := 1030
    sampler.EmitMenuClose(100, 0x1234)
    clock["now"] := 1040
    sampler.EmitDialogOpen(100, 0x1234, "Pad Definition", "PartDesign")
    clock["now"] := 1050
    sampler.EmitToolbarDiff(100, 0x1234, "Pad", "PartDesign")
    clock["now"] := 1060
    sampler.EmitPowerInput(100, 0x1234, "c:Pad", "PartDesign")
    clock["now"] := 1070
    sampler.EmitCancel(100, 0x1234)

    AssertEq(intel.ingest_calls.Length, 8, "Sampler: eight active signals emitted")

    s1 := intel.ingest_calls[1]
    AssertEq(s1["kind"], "click", "Sampler click: kind")
    AssertEq(Integer(s1["timestamp_ms"]), 1000, "Sampler click: timestamp from clock_fn")
    AssertEq(Integer(s1["pid"]), 100, "Sampler click: pid")
    AssertEq(Integer(s1["hwnd"]), 0x1234, "Sampler click: hwnd")
    AssertTrue(s1["is_catia_window"] == JSON.true, "Sampler click: is_catia_window true")
    AssertEq(s1["workbench_id"], "PartDesign", "Sampler click: workbench_id")
    AssertEq(s1["control_class"], "Button", "Sampler click: control_class")

    s2 := intel.ingest_calls[2]
    AssertEq(s2["kind"], "menu_open", "Sampler menu_open: kind")
    AssertEq(Integer(s2["timestamp_ms"]), 1010, "Sampler menu_open: timestamp")
    AssertEq(s2["control_class"], "#32768", "Sampler menu_open: default control_class #32768")

    s3 := intel.ingest_calls[3]
    AssertEq(s3["kind"], "menu_item", "Sampler menu_item: kind")
    AssertEq(Integer(s3["timestamp_ms"]), 1020, "Sampler menu_item: timestamp")
    AssertEq(s3["text"], "凸台...", "Sampler menu_item: text label")
    AssertEq(s3["workbench_id"], "PartDesign", "Sampler menu_item: workbench_id")

    s4 := intel.ingest_calls[4]
    AssertEq(s4["kind"], "menu_close", "Sampler menu_close: kind")
    AssertEq(Integer(s4["timestamp_ms"]), 1030, "Sampler menu_close: timestamp")
    AssertEq(s4["control_class"], "#32768", "Sampler menu_close: default control_class #32768")

    s5 := intel.ingest_calls[5]
    AssertEq(s5["kind"], "dialog_open", "Sampler dialog_open: kind")
    AssertEq(s5["text"], "Pad Definition", "Sampler dialog_open: title")
    AssertEq(s5["workbench_id"], "PartDesign", "Sampler dialog_open: workbench_id")

    s6 := intel.ingest_calls[6]
    AssertEq(s6["kind"], "toolbar_diff", "Sampler toolbar_diff: kind")
    AssertEq(s6["text"], "Pad", "Sampler toolbar_diff: button label")
    AssertEq(s6["workbench_id"], "PartDesign", "Sampler toolbar_diff: workbench_id")

    s7 := intel.ingest_calls[7]
    AssertEq(s7["kind"], "power_input", "Sampler power_input: kind")
    AssertEq(s7["text"], "c:Pad", "Sampler power_input: command text")
    AssertEq(s7["workbench_id"], "PartDesign", "Sampler power_input: workbench_id")

    s8 := intel.ingest_calls[8]
    AssertEq(s8["kind"], "cancel", "Sampler cancel: kind")
    AssertEq(Integer(s8["pid"]), 100, "Sampler cancel: pid")

    ; --- Stop disarms ---
    AssertEq(sampler.Stop(), true, "Sampler: Stop returns true")
    AssertEq(intel.stop_calls, 1, "Sampler: Stop calls capture.stop")
    AssertTrue(!sampler.IsActive(), "Sampler: inactive after Stop")
    res := sampler.EmitCancel(100, 0x1234)
    AssertTrue(_Prop(res, "skipped", false), "Sampler: stopped after Stop skips signal")
    AssertEq(intel.ingest_calls.Length, 8, "Sampler: no ingest RPC after Stop")

    ; --- default constructor accepts hwnd and uses default clock ---
    default_intel := MockCaptureIntel()
    default_sampler := CommandCaptureSampler(default_intel)
    AssertEq(default_sampler.Start(), true, "Sampler default: Start returns true")
    res := default_sampler.EmitClick(1, 2)
    AssertTrue(_Prop(res, "ok", false), "Sampler default: default is_catia_fn accepts hwnd")
    AssertEq(default_intel.ingest_calls.Length, 1, "Sampler default: one ingest RPC sent")
    AssertTrue(Integer(default_intel.ingest_calls[1]["timestamp_ms"]) >= 0, "Sampler default: timestamp is numeric")

    ; --- PollNewEvents advances _last_seq cursor ---
    poll_intel := MockCaptureIntel()
    poll_intel.poll_responses.Push({
        ok: true, fallback: false,
        data: Map("ok", true, "latest_seq", 2, "events", [Map("seq", 1), Map("seq", 2)]),
        error: ""
    })
    poll_intel.poll_responses.Push({
        ok: true, fallback: false,
        data: Map("ok", true, "latest_seq", 3, "events", [Map("seq", 3)]),
        error: ""
    })
    poll_intel.poll_responses.Push({
        ok: true, fallback: false,
        data: Map("ok", true, "latest_seq", 3, "events", []),
        error: ""
    })
    poll_intel.poll_responses.Push({ ok: false, fallback: true, data: "", error: "transport unavailable" })

    poll_sampler := CommandCaptureSampler(poll_intel)
    AssertEq(poll_sampler._last_seq, 0, "Sampler poll: initial cursor is 0")

    r1 := poll_sampler.PollNewEvents(10, 100)
    AssertTrue(r1.ok, "Sampler poll: first poll succeeds")
    AssertEq(r1.data["events"].Length, 2, "Sampler poll: first poll returns 2 events")
    AssertEq(Integer(poll_intel.poll_calls[1]["since_seq"]), 0, "Sampler poll: first poll since_seq == 0")
    AssertEq(Integer(poll_intel.poll_calls[1]["limit"]), 10, "Sampler poll: forwards limit")
    AssertEq(Integer(poll_intel.poll_calls[1]["now_ms"]), 100, "Sampler poll: forwards now_ms")
    AssertEq(poll_sampler._last_seq, 2, "Sampler poll: cursor advances to seq 2")

    r2 := poll_sampler.PollNewEvents(10, 200)
    AssertTrue(r2.ok, "Sampler poll: second poll succeeds")
    AssertEq(Integer(poll_intel.poll_calls[2]["since_seq"]), 2, "Sampler poll: second poll since_seq == 2")
    AssertEq(poll_sampler._last_seq, 3, "Sampler poll: cursor advances to seq 3")

    r3 := poll_sampler.PollNewEvents(5, 0)
    AssertTrue(r3.ok, "Sampler poll: third poll succeeds")
    AssertEq(Integer(poll_intel.poll_calls[3]["since_seq"]), 3, "Sampler poll: third poll since_seq == 3")
    AssertEq(poll_sampler._last_seq, 3, "Sampler poll: cursor stays at seq 3 when empty")

    r4 := poll_sampler.PollNewEvents(10, 300)
    AssertEq(r4.ok, false, "Sampler poll: failed poll returns ok false")
    AssertEq(poll_sampler._last_seq, 3, "Sampler poll: failed poll keeps cursor unchanged")

    ; --- unavailable intel client returns structured fallback without throwing ---
    unavailable_sampler := CommandCaptureSampler("")
    fallback_res := unavailable_sampler.PollNewEvents()
    AssertEq(fallback_res.ok, false, "Sampler unavailable: PollNewEvents ok false")
    AssertEq(fallback_res.fallback, true, "Sampler unavailable: PollNewEvents fallback true")
    AssertEq(fallback_res.data, "", "Sampler unavailable: PollNewEvents data empty")
    AssertEq(fallback_res.error, "intel client unavailable", "Sampler unavailable: PollNewEvents error message")

    ; --- PollNewEvents defaults now_ms from clock_fn when omitted/zero ---
    clock_intel := MockCaptureIntel()
    clock_state := Map("now", 4242)
    clock_sampler := CommandCaptureSampler(clock_intel, Map("clock_fn", () => clock_state["now"]))
    clock_intel.poll_responses.Push({ ok: true, fallback: false, data: Map("ok", true, "latest_seq", 0, "events", []), error: "" })
    clock_intel.poll_responses.Push({ ok: true, fallback: false, data: Map("ok", true, "latest_seq", 0, "events", []), error: "" })
    clock_intel.poll_responses.Push({ ok: true, fallback: false, data: Map("ok", true, "latest_seq", 0, "events", []), error: "" })
    cr1 := clock_sampler.PollNewEvents(64)
    AssertTrue(cr1.ok, "Sampler clock: default now_ms poll succeeds")
    AssertEq(Integer(clock_intel.poll_calls[1]["now_ms"]), 4242, "Sampler clock: default now_ms uses clock_fn")
    clock_state["now"] := 9001
    clock_sampler.PollNewEvents(64, 0)
    AssertEq(Integer(clock_intel.poll_calls[2]["now_ms"]), 9001, "Sampler clock: zero now_ms uses current clock_fn")
    clock_sampler.PollNewEvents(64, 777)
    AssertEq(Integer(clock_intel.poll_calls[3]["now_ms"]), 777, "Sampler clock: explicit now_ms is preserved")

    ; --- ResetSession clears cursor and native capture history ---
    reset_intel := MockCaptureIntel()
    reset_intel.poll_responses.Push({
        ok: true, fallback: false,
        data: Map("ok", true, "latest_seq", 5, "events", [Map("seq", 4), Map("seq", 5)]),
        error: ""
    })
    reset_sampler := CommandCaptureSampler(reset_intel, Map("clock_fn", () => 1234))
    reset_sampler.PollNewEvents(64)
    AssertEq(reset_sampler._last_seq, 5, "Sampler reset: cursor advanced before reset")
    reset_res := reset_sampler.ResetSession()
    AssertEq(reset_sampler._last_seq, 0, "Sampler reset: cursor resets to 0")
    AssertEq(reset_intel.clear_calls, 1, "Sampler reset: calls capture.clear")
    AssertTrue(reset_res.ok, "Sampler reset: returns capture.clear result")

    empty_reset := CommandCaptureSampler("").ResetSession()
    AssertEq(empty_reset.ok, false, "Sampler reset unavailable: ok false")
    AssertEq(empty_reset.fallback, true, "Sampler reset unavailable: fallback true")

    ; --- F2: capture.start data.ok=false keeps sampler inactive ---
    bad_start_intel := MockCaptureIntel()
    bad_start_intel.start_response := { ok: true, fallback: false, data: Map("ok", false), error: "" }
    bad_start_sampler := CommandCaptureSampler(bad_start_intel)
    AssertEq(bad_start_sampler.Start(), false, "Sampler F2: Start returns false when data.ok is false")
    AssertEq(bad_start_sampler.IsActive(), false, "Sampler F2: sampler stays inactive when data.ok is false")

    ; --- F9: failed capture.clear preserves _last_seq ---
    fail_clear_intel := MockCaptureIntel()
    fail_clear_intel.poll_responses.Push({
        ok: true, fallback: false,
        data: Map("ok", true, "latest_seq", 7, "events", [Map("seq", 6), Map("seq", 7)]),
        error: ""
    })
    fail_clear_intel.clear_response := { ok: false, fallback: true, data: "", error: "clear failed" }
    fail_clear_sampler := CommandCaptureSampler(fail_clear_intel)
    fail_clear_sampler.PollNewEvents(64)
    AssertEq(fail_clear_sampler._last_seq, 7, "Sampler F9: cursor advanced before failed reset")
    fail_clear_res := fail_clear_sampler.ResetSession()
    AssertEq(fail_clear_res.ok, false, "Sampler F9: failed ResetSession returns ok false")
    AssertEq(fail_clear_sampler._last_seq, 7, "Sampler F9: failed ResetSession preserves cursor")

    ; --- F9: capture.clear data.ok=false preserves _last_seq ---
    false_clear_intel := MockCaptureIntel()
    false_clear_intel.poll_responses.Push({
        ok: true, fallback: false,
        data: Map("ok", true, "latest_seq", 9, "events", [Map("seq", 9)]),
        error: ""
    })
    false_clear_intel.clear_response := { ok: true, fallback: false, data: Map("ok", false), error: "" }
    false_clear_sampler := CommandCaptureSampler(false_clear_intel)
    false_clear_sampler.PollNewEvents(64)
    false_clear_res := false_clear_sampler.ResetSession()
    AssertEq(false_clear_res.ok, true, "Sampler F9: data.ok=false ResetSession returns original result")
    AssertEq(false_clear_sampler._last_seq, 9, "Sampler F9: data.ok=false ResetSession preserves cursor")

    ; --- F9: throwing capture.clear preserves _last_seq ---
    throw_clear_intel := MockCaptureIntel()
    throw_clear_intel.poll_responses.Push({
        ok: true, fallback: false,
        data: Map("ok", true, "latest_seq", 4, "events", [Map("seq", 4)]),
        error: ""
    })
    throw_clear_intel.clear_throws := true
    throw_clear_sampler := CommandCaptureSampler(throw_clear_intel)
    throw_clear_sampler.PollNewEvents(64)
    throw_clear_res := throw_clear_sampler.ResetSession()
    AssertEq(throw_clear_res.ok, false, "Sampler F9: throwing ResetSession returns ok false")
    AssertEq(throw_clear_sampler._last_seq, 4, "Sampler F9: throwing ResetSession preserves cursor")
}

; =============================================================================
; 3. Live uclc-core.exe cross-process E2E
; =============================================================================

_RunLiveTests() {
    default_exe := UclcRpcClient.ResolveDefaultExePath()
    if (!FileExist(default_exe)) {
        if (EnvGet("UCLC_REQUIRE_LIVE_CORE") == "1") {
            AssertTrue(false, "UCLC_REQUIRE_LIVE_CORE=1 but bin\uclc-core.exe not found at '" . default_exe . "'")
            return
        }
        FileAppend("[SKIP] bin\uclc-core.exe not found at '" . default_exe . "'; skipping live CatiaIntelClient tests`n", "*", "UTF-8")
        return
    }

    base_dir := ""
    client := ""
    sampler := ""
    try {
        base_dir := A_Temp . "\uclc_catia_intel_live_" . DllCall("GetCurrentProcessId", "UInt") . "_" . A_TickCount
        catia_root := base_dir . "\catia"
        msg_en_dir := catia_root . "\resources\msgcatalog"
        msg_zh_dir := msg_en_dir . "\Simplified_Chinese"
        DirCreate(base_dir)
        DirCreate(catia_root)
        DirCreate(msg_en_dir)
        DirCreate(msg_zh_dir)

        en_text := "CATPartHeader.CATPrtPadHdr.Title = `"Pad`";`n"
            . "CATFileHeader.OpenInNewWnd.Title = `"Open in New Window`";`n"
        zh_text := "CATPartHeader.CATPrtPadHdr.Title = `"凸台`";`n"
        FileAppend(en_text, msg_en_dir . "\CATPartHeader.CATNls", "UTF-8-RAW")
        FileAppend(zh_text, msg_zh_dir . "\CATPartHeader.CATNls", "UTF-8-RAW")

        client := UclcRpcClient({ exe_path: default_exe, config_dir: base_dir, auto_restart: false })
        started := false
        try {
            started := client.Start()
        } catch Error as start_err {
            AssertTrue(false, "Live: uclc-core.exe failed to start: " . start_err.Message)
            return
        }
        AssertTrue(started, "Live: uclc-core.exe starts")
        if !started
            return

        intel := CatiaIntelClient(client)

        ; --- catalog.scan over synthetic CATIA install root ---
        scan_res := intel.CatalogScan(Map("install_roots", [catia_root], "scan_dlls", false))
        AssertTrue(scan_res.ok && !scan_res.fallback, "Live: catalog.scan succeeds")
        AssertTrue(_Get(scan_res.data, "ok", false), "Live: catalog.scan reports ok")
        AssertTrue(Integer(_Get(scan_res.data, "commands_total", 0)) >= 2, "Live: catalog.scan commands_total >= 2")

        ; --- catalog.scan with auto_discover=false round-trip ---
        no_disc_res := intel.CatalogScan(Map("auto_discover", false, "scan_dlls", false))
        AssertTrue(no_disc_res.ok && !no_disc_res.fallback, "Live: catalog.scan(auto_discover=false) succeeds")
        AssertEq(_Prop(no_disc_res.data, "auto_discovered", true), false, "Live: catalog.scan(auto_discover=false) reports auto_discovered == false")

        ; --- 2-char CJK short query ---
        search_zh := intel.CatalogSearch("凸台")
        AssertTrue(search_zh.ok && !search_zh.fallback, "Live: catalog.search('凸台') succeeds")
        zh_hits := _Get(search_zh.data, "hits", [])
        AssertTrue(zh_hits is Array && zh_hits.Length >= 1, "Live: catalog.search('凸台') returns a hit")
        if (zh_hits is Array && zh_hits.Length >= 1) {
            zh_cmd := _Get(zh_hits[1], "command", Map())
            AssertEq(_Get(zh_cmd, "header_id", ""), "CATPrtPadHdr", "Live: '凸台' top hit header_id == CATPrtPadHdr")
            AssertEq(_Get(zh_cmd, "title_zh", ""), "凸台", "Live: '凸台' top hit title_zh == 凸台")
        }

        ; --- exact header-id search ---
        search_en := intel.CatalogSearch("OpenInNewWnd")
        AssertTrue(search_en.ok && !search_en.fallback, "Live: catalog.search('OpenInNewWnd') succeeds")
        en_hits := _Get(search_en.data, "hits", [])
        AssertTrue(en_hits is Array && en_hits.Length >= 1, "Live: catalog.search('OpenInNewWnd') returns a hit")
        if (en_hits is Array && en_hits.Length >= 1) {
            en_cmd := _Get(en_hits[1], "command", Map())
            AssertEq(_Get(en_cmd, "header_id", ""), "OpenInNewWnd", "Live: 'OpenInNewWnd' hit header_id == OpenInNewWnd")
        }

        ; --- catalog.list pagination ---
        list_res := intel.CatalogList("", 50, 0)
        AssertTrue(list_res.ok && !list_res.fallback, "Live: catalog.list succeeds")
        AssertTrue(Integer(_Get(list_res.data, "total", 0)) >= 2, "Live: catalog.list total >= 2")
        AssertTrue(_Get(list_res.data, "items", "") is Array, "Live: catalog.list items is Array")

        ; --- toolbar.diff ---
        before_buttons := [Map("hwnd", 0x2001, "control_id", 7, "class_name", "Button", "label", "Pad", "active", false, "confidence", 0.0)]
        after_buttons := [Map("hwnd", 0x2001, "control_id", 7, "class_name", "Button", "label", "Pad", "active", true, "confidence", 1.0)]
        diff_res := intel.ToolbarDiff(before_buttons, after_buttons)
        AssertTrue(diff_res.ok && !diff_res.fallback, "Live: toolbar.diff succeeds")
        AssertTrue(_Get(diff_res.data, "ok", false), "Live: toolbar.diff reports ok")
        activated := _Get(diff_res.data, "activated", [])
        AssertTrue(activated is Array && activated.Length == 1, "Live: toolbar.diff activated has one button")
        if (activated is Array && activated.Length >= 1)
            AssertEq(_Get(activated[1], "label", ""), "Pad", "Live: toolbar.diff activated button label == Pad")

        plain_before_live := [{ hwnd: 0x2001, control_id: 7, class_name: "Button", label: "Pad", active: false, confidence: 0.0 }]
        plain_after_live := [{ hwnd: 0x2001, control_id: 7, class_name: "Button", label: "Pad", active: true, confidence: 1.0 }]
        plain_diff_res := intel.ToolbarDiff(plain_before_live, plain_after_live)
        AssertTrue(plain_diff_res.ok && !plain_diff_res.fallback, "Live: toolbar.diff accepts plain Object buttons")
        AssertTrue(_Get(plain_diff_res.data, "ok", false), "Live: plain Object toolbar.diff reports ok")

        ; --- capture.start + #32768 menu + click -> capture.poll with catalog enrichment ---
        tick := Map("now", 1000)
        sampler := CommandCaptureSampler(intel, Map("clock_fn", () => tick["now"]))
        AssertEq(sampler.Start(), true, "Live: sampler.Start() arms capture")

        tick["now"] := 1000
        sampler.EmitMenuOpen(4242, 0x32768)
        tick["now"] := 1050
        sampler.EmitMenuItem(4242, 0x32768, "凸台...")
        tick["now"] := 1100
        sampler.EmitMenuClose(4242, 0x32768)
        tick["now"] := 1500
        sampler.EmitClick(4242, 0x32768)

        poll_res := sampler.PollNewEvents(64, 1800)
        AssertTrue(poll_res.ok && !poll_res.fallback, "Live: capture.poll succeeds")
        poll_events := _Get(poll_res.data, "events", [])
        AssertTrue(poll_events is Array && poll_events.Length == 1, "Live: capture.poll emits one event")
        if (poll_events is Array && poll_events.Length >= 1) {
            ev := poll_events[1]
            AssertEq(_Get(ev, "primary_source", ""), "menu_item", "Live: captured event primary_source == menu_item")
            AssertEq(_Get(ev, "header_id", ""), "CATPrtPadHdr", "Live: captured event enriched header_id == CATPrtPadHdr")
            AssertEq(_Get(ev, "raw_label", ""), "凸台", "Live: captured event raw_label == 凸台")
            AssertEq(_Get(ev, "title_zh", ""), "凸台", "Live: captured event title_zh == 凸台")
            AssertEq(sampler._last_seq, Integer(_Get(ev, "seq", 0)), "Live: sampler cursor advances to emitted seq")
        }

        poll2 := sampler.PollNewEvents(64, 1900)
        AssertTrue(poll2.ok, "Live: second capture.poll succeeds")
        poll2_events := _Get(poll2.data, "events", [])
        AssertTrue(poll2_events is Array && poll2_events.Length == 0, "Live: second capture.poll returns no duplicate events")

        ; --- catia.configure / status / list_instances ---
        cfg_res := intel.CatiaConfigure(Map("mode", "legacy"))
        AssertTrue(cfg_res.ok && !cfg_res.fallback, "Live: catia.configure succeeds")
        AssertTrue(_Get(cfg_res.data, "ok", false), "Live: catia.configure reports ok")

        status_res := intel.CatiaStatus()
        AssertTrue(status_res.ok && !status_res.fallback, "Live: catia.status succeeds")
        AssertEq(_Get(status_res.data, "mode", ""), "legacy", "Live: catia.status mode == legacy")
        AssertTrue(_Get(status_res.data, "sta_running", false), "Live: catia.status sta_running == true")

        inst_res := intel.CatiaListInstances()
        AssertTrue(inst_res.ok && !inst_res.fallback, "Live: catia.list_instances succeeds")
        AssertTrue(_Get(inst_res.data, "instances", "") is Array, "Live: catia.list_instances instances is Array")
    } finally {
        if IsObject(sampler) {
            try {
                sampler.Stop()
            } catch Error as sampler_err {
                FileAppend("[WARN] Live CatiaIntelClient cleanup sampler.Stop() error: " . sampler_err.Message . "`n", "*", "UTF-8")
            }
        }
        if IsObject(client) {
            try {
                client.Stop(500)
            } catch Error as client_err {
                FileAppend("[WARN] Live CatiaIntelClient cleanup client.Stop() error: " . client_err.Message . "`n", "*", "UTF-8")
            }
        }
        if (base_dir != "" && DirExist(base_dir)) {
            try {
                DirDelete(base_dir, true)
            } catch Error as dir_err {
                FileAppend("[WARN] Live CatiaIntelClient cleanup DirDelete() error: " . dir_err.Message . "`n", "*", "UTF-8")
            }
        }
    }
}

; =============================================================================
; Mocks
; =============================================================================

class MockIntelTransport {
    calls := []
    responses := Map()
    errors := Map()

    __New() {
        this.calls := []
        this.responses := Map()
        this.errors := Map()
    }

    Call(method, params := "") {
        this.calls.Push(Map("method", method, "params", params))
        if this.errors.Has(method)
            throw Error(this.errors[method])
        if this.responses.Has(method)
            return this.responses[method]
        return Map("ok", true, "method", method)
    }

    LastMethod() {
        return this.calls.Length ? this.calls[this.calls.Length]["method"] : ""
    }

    LastParams() {
        return this.calls.Length ? this.calls[this.calls.Length]["params"] : ""
    }
}

class MockIntelTransport3Arg {
    calls := []

    __New() {
        this.calls := []
    }

    Call(method, params := "", timeout_ms := 0) {
        this.calls.Push(Map("method", method, "params", params, "timeout_ms", timeout_ms))
        return Map("ok", true, "method", method)
    }

    LastMethod() {
        return this.calls.Length ? this.calls[this.calls.Length]["method"] : ""
    }
}

class MockBridgeClient {
    pid := 777
    started := false
    stopped := false
    calls := []

    __New() {
        this.calls := []
    }

    Start() {
        this.started := true
        return true
    }

    Stop() {
        this.stopped := true
        return true
    }

    Ping() {
        return Map("pong", true)
    }

    Call(method, params := "") {
        this.calls.Push(Map("method", method, "params", params))
        return Map("ok", true, "method", method)
    }
}

class MockCaptureIntel {
    active_calls := 0
    stop_calls := 0
    clear_calls := 0
    ingest_calls := []
    poll_calls := []
    poll_responses := []
    start_response := ""
    clear_response := ""
    clear_throws := false

    __New() {
        this.clear_calls := 0
        this.ingest_calls := []
        this.poll_calls := []
        this.poll_responses := []
        this.start_response := ""
        this.clear_response := ""
        this.clear_throws := false
    }

    CaptureStart() {
        this.active_calls += 1
        if IsObject(this.start_response)
            return this.start_response
        return { ok: true, fallback: false, data: Map("ok", true, "active", true), error: "" }
    }

    CaptureStop() {
        this.stop_calls += 1
        return { ok: true, fallback: false, data: Map("ok", true, "active", false), error: "" }
    }

    CaptureClear() {
        this.clear_calls += 1
        if this.clear_throws
            throw Error("mock capture.clear failed")
        if IsObject(this.clear_response)
            return this.clear_response
        return { ok: true, fallback: false, data: Map("ok", true, "cleared", true), error: "" }
    }

    CaptureIngestSignal(sig) {
        this.ingest_calls.Push(sig)
        return { ok: true, fallback: false, data: Map("ok", true, "accepted", true), error: "" }
    }

    CapturePoll(since_seq, limit, now_ms) {
        this.poll_calls.Push(Map("since_seq", since_seq, "limit", limit, "now_ms", now_ms))
        idx := this.poll_calls.Length
        if (idx <= this.poll_responses.Length)
            return this.poll_responses[idx]
        return { ok: true, fallback: false, data: Map("ok", true, "latest_seq", since_seq, "events", []), error: "" }
    }
}
