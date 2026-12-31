#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

#Include "..\..\src\shell\CatiaIntelClient.ahk"
#Include "..\..\src\shell\CommandCaptureHook.ahk"

; Headless unit tests for CommandCaptureHook.
; Proves Start/Stop idempotence, non-CATIA filtering, off-input-path probing,
; WinEvent dialog capture, polling delivery, and zero leftover hooks/timers.

OnError(_TestOnError)

g_passed := 0
g_failed := 0

_RunAllTests()
FileAppend(Format("[SUMMARY] test_command_capture_hook: {} passed, {} failed`n", g_passed, g_failed), "*", "UTF-8")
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

_RunAllTests() {
    _RunLifecycleTests()
    _RunStartFailureRollbackTests()
}

_BuildOpts(env, clock_holder) {
    return Map(
        "hotkey_fn", ObjBindMethod(env, "HotkeyFn"),
        "win_event_install_fn", ObjBindMethod(env, "WinEventInstall"),
        "win_event_remove_fn", ObjBindMethod(env, "WinEventRemove"),
        "timer_fn", ObjBindMethod(env, "TimerFn"),
        "window_at_cursor_fn", ObjBindMethod(env, "WindowAtCursor"),
        "is_catia_fn", ObjBindMethod(env, "IsCatia"),
        "get_window_info_fn", ObjBindMethod(env, "GetWindowInfo"),
        "clock_fn", ObjBindMethod(clock_holder, "Now")
    )
}

_RunLifecycleTests() {
    env := FakeHookEnv()
    intel := MockHookIntel()
    clock_holder := ClockHolder(5000)
    sink := EventSink()
    opts := _BuildOpts(env, clock_holder)
    hook := CommandCaptureHook(intel, ObjBindMethod(sink, "OnEvents"), opts)

    ; --- initial state: nothing installed ---
    AssertEq(hook.IsActive(), false, "Hook: initially inactive")
    AssertEq(env.ActiveHotkeyCount(), 0, "Hook: initially 0 hotkeys")
    AssertEq(env.ActiveWinEventCount(), 0, "Hook: initially 0 WinEvent hooks")
    AssertEq(env.ActiveTimerCount(), 0, "Hook: initially 0 timers")
    AssertEq(intel.clear_calls, 0, "Hook: initially no capture.clear RPC")
    AssertEq(intel.start_calls, 0, "Hook: initially no capture.start RPC")

    ; --- Start installs hotkey + WinEvent + poll timer and clears session ---
    AssertEq(hook.Start(), true, "Start: returns true")
    AssertEq(hook.IsActive(), true, "Start: active after Start")
    AssertEq(env.ActiveHotkeyCount(), 1, "Start: 1 hotkey registered")
    AssertEq(env.ActiveWinEventCount(), 3, "Start: 3 WinEvent hooks installed (0x0003/0x0010/0x8002)")
    AssertEq(env.ActiveTimerCount(), 1, "Start: 1 poll timer armed")
    AssertEq(intel.clear_calls, 1, "Start: ResetSession calls capture.clear")
    AssertEq(intel.start_calls, 1, "Start: calls capture.start")
    AssertEq(env.armed_periods[1], 120, "Start: poll timer period is 120ms")

    ; --- repeated Start is idempotent (no duplicate registrations) ---
    AssertEq(hook.Start(), true, "Repeated Start: returns true")
    AssertEq(env.ActiveHotkeyCount(), 1, "Repeated Start: still 1 hotkey")
    AssertEq(env.ActiveWinEventCount(), 3, "Repeated Start: still 3 WinEvent hooks")
    AssertEq(env.ActiveTimerCount(), 1, "Repeated Start: still 1 timer")
    AssertEq(env.hotkey_on_calls, 1, "Repeated Start: hotkey On called once")
    AssertEq(env.win_event_install_calls, 1, "Repeated Start: WinEvent installed once")
    AssertEq(env.timer_arm_calls, 1, "Repeated Start: timer armed once")
    AssertEq(intel.clear_calls, 1, "Repeated Start: clear not repeated")
    AssertEq(intel.start_calls, 1, "Repeated Start: start not repeated")

    ; --- non-CATIA click is ignored with no debounce timer and no RPC ---
    env.cursor_hwnd := 0x9999
    AssertTrue(env.TriggerHotkey(), "Non-CATIA click: hotkey callback invoked")
    AssertEq(env.ActiveTimerCount(), 1, "Non-CATIA click: no debounce timer armed")
    AssertEq(intel.probe_calls.Length, 0, "Non-CATIA click: no ToolbarProbeWindow RPC")
    AssertEq(intel.ingest_calls.Length, 0, "Non-CATIA click: no ingest RPC")

    env.cursor_hwnd := 0
    AssertTrue(env.TriggerHotkey(), "Zero-hwnd click: hotkey callback invoked")
    AssertEq(env.ActiveTimerCount(), 1, "Zero-hwnd click: no debounce timer armed")
    AssertEq(intel.probe_calls.Length, 0, "Zero-hwnd click: no probe RPC")

    ; --- CATIA click arms off-input-path debounce timer ---
    catia_child := 0x1101
    catia_root := 0x2000
    env.catia_hwnds[catia_child] := true
    env.catia_hwnds[catia_root] := true
    env.hwnd_info[catia_child] := Map(
        "hwnd", catia_child,
        "root_hwnd", catia_root,
        "pid", 4242,
        "title", "",
        "class", "Button"
    )
    env.cursor_hwnd := catia_child
    intel.probe_response := Map(
        "ok", true,
        "fallback", false,
        "error", "",
        "data", Map(
            "ok", true,
            "root_hwnd", catia_root,
            "pid", 4242,
            "buttons", [Map("label", "Pad", "active", true, "class_name", "Button", "control_id", 7)],
            "diff", Map(
                "activated", [Map("label", "Pad", "active", true, "class_name", "Button", "control_id", 7)],
                "changed", [Map("label", "Pad", "active", true, "class_name", "Button", "control_id", 7)],
                "deactivated", []
            )
        )
    )
    AssertTrue(env.TriggerHotkey(), "CATIA click: hotkey callback invoked")
    AssertEq(env.ActiveTimerCount(), 2, "CATIA click: debounce timer armed")
    AssertEq(env.armed_periods[2], -50, "CATIA click: debounce period is -50ms")
    AssertEq(intel.probe_calls.Length, 0, "CATIA click: input path sends no probe RPC")
    AssertEq(intel.ingest_calls.Length, 0, "CATIA click: input path emits no signal")

    ; --- debounce timer probes toolbar diff then emits click ---
    AssertTrue(env.FireDebounce(), "Probe timer: one-shot debounce fires")
    AssertEq(intel.probe_calls.Length, 1, "Probe timer: ToolbarProbeWindow called once")
    probe_call := intel.probe_calls[1]
    AssertEq(Integer(probe_call["hwnd"]), catia_root, "Probe timer: probes root hwnd")
    AssertEq(probe_call["include_l2_pixels"], false, "Probe timer: include_l2_pixels false")
    AssertEq(probe_call["diff_with_last"], true, "Probe timer: diff_with_last true")
    AssertEq(intel.ingest_calls.Length, 2, "Probe timer: toolbar_diff + click emitted")
    AssertEq(env.ActiveTimerCount(), 1, "Probe timer: one-shot timer cleared")

    sig_diff := intel.ingest_calls[1]
    AssertEq(sig_diff["kind"], "toolbar_diff", "Probe timer: first signal is toolbar_diff")
    AssertEq(sig_diff["text"], "Pad", "Probe timer: toolbar_diff label deduped to Pad")
    AssertEq(Integer(sig_diff["pid"]), 4242, "Probe timer: toolbar_diff pid")
    AssertEq(Integer(sig_diff["hwnd"]), catia_root, "Probe timer: toolbar_diff root hwnd")
    AssertEq(Integer(sig_diff["timestamp_ms"]), 5000, "Probe timer: signal timestamp uses clock_fn")

    sig_click := intel.ingest_calls[2]
    AssertEq(sig_click["kind"], "click", "Probe timer: second signal is click")
    AssertEq(Integer(sig_click["pid"]), 4242, "Probe timer: click pid")
    AssertEq(Integer(sig_click["hwnd"]), catia_root, "Probe timer: click root hwnd")
    AssertEq(sig_click["control_class"], "Button", "Probe timer: click control_class")

    ; --- WinEvent emits dialog_open for CATIA dialogs on 0x0003/0x8002/0x0010 ---
    dialog_hwnd := 0x3001
    env.catia_hwnds[dialog_hwnd] := true
    env.hwnd_info[dialog_hwnd] := Map(
        "hwnd", dialog_hwnd,
        "root_hwnd", dialog_hwnd,
        "pid", 4242,
        "title", "Pad Definition",
        "class", "#32770"
    )
    clock_holder.value := 5000
    AssertTrue(env.TriggerWinEvent(dialog_hwnd, 0x0003), "WinEvent 0x0003: callback available")
    AssertEq(intel.ingest_calls.Length, 3, "WinEvent 0x0003: dialog_open emitted")
    sig_dialog := intel.ingest_calls[3]
    AssertEq(sig_dialog["kind"], "dialog_open", "WinEvent 0x0003: kind dialog_open")
    AssertEq(sig_dialog["text"], "Pad Definition", "WinEvent 0x0003: dialog title forwarded")
    AssertEq(Integer(sig_dialog["pid"]), 4242, "WinEvent 0x0003: dialog pid")
    AssertEq(Integer(sig_dialog["hwnd"]), dialog_hwnd, "WinEvent 0x0003: dialog hwnd")

    AssertTrue(env.TriggerWinEvent(dialog_hwnd, 0x8002), "WinEvent 0x8002: callback available")
    AssertEq(intel.ingest_calls.Length, 3, "WinEvent 0x8002: same (hwnd,title) within 800ms deduped")
    clock_holder.value := 5800
    AssertTrue(env.TriggerWinEvent(dialog_hwnd, 0x8002), "WinEvent 0x8002: callback available at +800ms")
    AssertEq(intel.ingest_calls.Length, 4, "WinEvent 0x8002: dialog_open emitted after dedupe window")
    sig_show := intel.ingest_calls[4]
    AssertEq(sig_show["kind"], "dialog_open", "WinEvent 0x8002: kind dialog_open")
    AssertEq(sig_show["text"], "Pad Definition", "WinEvent 0x8002: dialog title forwarded")
    AssertEq(Integer(sig_show["hwnd"]), dialog_hwnd, "WinEvent 0x8002: dialog hwnd")

    AssertTrue(env.TriggerWinEvent(dialog_hwnd, 0x0010), "WinEvent 0x0010: callback available")
    AssertEq(intel.ingest_calls.Length, 5, "WinEvent 0x0010: dialog_open emitted")
    AssertEq(intel.ingest_calls[5]["kind"], "dialog_open", "WinEvent 0x0010: kind dialog_open")

    ; --- idObject / idChild must be zero ---
    env.TriggerWinEvent(dialog_hwnd, 0x0010, 1, 0)
    AssertEq(intel.ingest_calls.Length, 5, "WinEvent: idObject != 0 ignored")
    env.TriggerWinEvent(dialog_hwnd, 0x0010, 0, 1)
    AssertEq(intel.ingest_calls.Length, 5, "WinEvent: idChild != 0 ignored")
    env.TriggerWinEvent(dialog_hwnd, 0x0003, 1, 0)
    AssertEq(intel.ingest_calls.Length, 5, "WinEvent: idObject != 0 ignored for 0x0003")

    ; --- unsupported events are ignored ---
    AssertTrue(env.TriggerWinEvent(dialog_hwnd, 0x8001), "WinEvent: callback available for unsupported event")
    AssertEq(intel.ingest_calls.Length, 5, "WinEvent: unsupported event ignored")

    ; --- "CATIA V5" main frame title skipped for 0x8002/0x0003 ---
    main_hwnd := 0x3003
    env.catia_hwnds[main_hwnd] := true
    env.hwnd_info[main_hwnd] := Map(
        "hwnd", main_hwnd,
        "root_hwnd", main_hwnd,
        "pid", 4242,
        "title", "CATIA V5 - [Catia]",
        "class", "CATIAFrame"
    )
    env.TriggerWinEvent(main_hwnd, 0x8002)
    AssertEq(intel.ingest_calls.Length, 5, "WinEvent 0x8002: CATIA V5 main frame title ignored")
    env.TriggerWinEvent(main_hwnd, 0x0003)
    AssertEq(intel.ingest_calls.Length, 5, "WinEvent 0x0003: CATIA V5 main frame title ignored")

    ; --- child window (root_hwnd != hwnd) ignored for 0x8002/0x0003 ---
    child_hwnd := 0x3004
    env.catia_hwnds[child_hwnd] := true
    env.hwnd_info[child_hwnd] := Map(
        "hwnd", child_hwnd,
        "root_hwnd", main_hwnd,
        "pid", 4242,
        "title", "Child Dialog",
        "class", "#32770"
    )
    env.TriggerWinEvent(child_hwnd, 0x8002)
    AssertEq(intel.ingest_calls.Length, 5, "WinEvent 0x8002: child hwnd ignored")
    env.TriggerWinEvent(child_hwnd, 0x0003)
    AssertEq(intel.ingest_calls.Length, 5, "WinEvent 0x0003: child hwnd ignored")

    ; --- invisible window ignored for 0x8002/0x0003 ---
    hidden_hwnd := 0x3005
    env.catia_hwnds[hidden_hwnd] := true
    env.hwnd_info[hidden_hwnd] := Map(
        "hwnd", hidden_hwnd,
        "root_hwnd", hidden_hwnd,
        "pid", 4242,
        "title", "Hidden Dialog",
        "class", "#32770",
        "is_visible", false
    )
    env.TriggerWinEvent(hidden_hwnd, 0x8002)
    AssertEq(intel.ingest_calls.Length, 5, "WinEvent 0x8002: invisible window ignored")

    env.TriggerWinEvent(0x9999, 0x0010)
    AssertEq(intel.ingest_calls.Length, 5, "WinEvent: non-CATIA hwnd ignored")

    untitled_hwnd := 0x3002
    env.catia_hwnds[untitled_hwnd] := true
    env.hwnd_info[untitled_hwnd] := Map(
        "hwnd", untitled_hwnd,
        "root_hwnd", untitled_hwnd,
        "pid", 4242,
        "title", "",
        "class", "#32770"
    )
    env.TriggerWinEvent(untitled_hwnd, 0x0010)
    AssertEq(intel.ingest_calls.Length, 5, "WinEvent: empty title ignored")

    ; --- F6: present empty diff must not fall back to buttons ---
    intel.probe_response := Map(
        "ok", true,
        "fallback", false,
        "error", "",
        "data", Map(
            "ok", true,
            "root_hwnd", catia_root,
            "pid", 4242,
            "buttons", [Map("label", "Pad", "active", true, "class_name", "Button", "control_id", 7)],
            "diff", Map("activated", [], "changed", [], "deactivated", [])
        )
    )
    env.cursor_hwnd := catia_child
    AssertTrue(env.TriggerHotkey(), "F6 prep: CATIA click arms debounce")
    AssertTrue(env.FireDebounce(), "F6: debounce fires")
    AssertEq(intel.ingest_calls.Length, 6, "F6: empty diff suppresses buttons fallback; only click emitted")
    AssertEq(intel.ingest_calls[6]["kind"], "click", "F6: emitted signal is click (no toolbar_diff)")

    ; --- poll timer delivers captured events to callback ---
    intel.poll_events := [Map("seq", 11, "header_id", "CATPrtPadHdr", "raw_label", "Pad", "primary_source", "toolbar_diff")]
    clock_holder.value := 6123
    AssertTrue(env.FirePoll(), "Poll timer: periodic callback available")
    AssertEq(intel.poll_calls.Length, 1, "Poll timer: PollNewEvents called")
    AssertEq(intel.poll_calls[1]["limit"], 64, "Poll timer: limit 64")
    AssertEq(Integer(intel.poll_calls[1]["now_ms"]), 6123, "Poll timer: now_ms comes from clock_fn")
    AssertEq(sink.batches.Length, 1, "Poll timer: events delivered to callback")
    AssertEq(sink.batches[1].Length, 1, "Poll timer: one event in batch")
    AssertEq(sink.batches[1][1]["seq"], 11, "Poll timer: event seq forwarded")

    AssertTrue(env.FirePoll(), "Poll timer: second periodic tick")
    AssertEq(intel.poll_calls.Length, 2, "Poll timer: second poll sent")
    AssertEq(sink.batches.Length, 1, "Poll timer: empty poll does not invoke callback")

    ; --- Stop tears down everything, including pending debounce timer ---
    env.cursor_hwnd := catia_child
    AssertTrue(env.TriggerHotkey(), "Stop prep: CATIA click arms debounce")
    AssertEq(env.ActiveTimerCount(), 2, "Stop prep: poll + debounce timers active")
    probe_before_stop := intel.probe_calls.Length
    ingest_before_stop := intel.ingest_calls.Length
    poll_before_stop := intel.poll_calls.Length

    AssertEq(hook.Stop(), true, "Stop: returns true")
    AssertEq(hook.IsActive(), false, "Stop: inactive")
    AssertEq(env.ActiveHotkeyCount(), 0, "Stop: 0 hotkeys")
    AssertEq(env.ActiveWinEventCount(), 0, "Stop: 0 WinEvent hooks")
    AssertEq(env.win_event_removed_hooks, 3, "Stop: all 3 WinEvent hook handles unhooked")
    AssertEq(env.ActiveTimerCount(), 0, "Stop: 0 timers (poll + pending debounce cancelled)")
    AssertEq(env.hotkey_off_calls, 1, "Stop: hotkey Off called")
    AssertEq(env.win_event_remove_calls, 1, "Stop: WinEvent removed once")
    AssertEq(intel.stop_calls, 1, "Stop: sampler.Stop calls capture.stop")

    ; --- repeated Stop is idempotent ---
    hotkey_off_before := env.hotkey_off_calls
    win_remove_before := env.win_event_remove_calls
    timer_remove_before := env.timer_remove_calls
    stop_before := intel.stop_calls
    AssertEq(hook.Stop(), true, "Repeated Stop: returns true")
    AssertEq(env.ActiveHotkeyCount(), 0, "Repeated Stop: 0 hotkeys")
    AssertEq(env.ActiveWinEventCount(), 0, "Repeated Stop: 0 WinEvent hooks")
    AssertEq(env.ActiveTimerCount(), 0, "Repeated Stop: 0 timers")
    AssertEq(env.hotkey_off_calls, hotkey_off_before, "Repeated Stop: no extra hotkey Off")
    AssertEq(env.win_event_remove_calls, win_remove_before, "Repeated Stop: no extra WinEvent remove")
    AssertEq(env.timer_remove_calls, timer_remove_before, "Repeated Stop: no extra timer cancel")
    AssertEq(intel.stop_calls, stop_before, "Repeated Stop: no extra capture.stop")

    ; --- stale callbacks after Stop are no-ops ---
    saved_lbutton_cb := env.last_hotkey_cb
    saved_win_cb := env.last_win_event_cb
    saved_poll_cb := env.last_poll_cb
    saved_debounce_cb := env.last_debounce_cb
    env.cursor_hwnd := catia_child
    saved_lbutton_cb.Call()
    saved_win_cb.Call(0, 0x0010, dialog_hwnd, 0, 0, 0, 0)
    saved_poll_cb.Call()
    saved_debounce_cb.Call()
    AssertEq(intel.probe_calls.Length, probe_before_stop, "After Stop: stale callbacks send no probe RPC")
    AssertEq(intel.ingest_calls.Length, ingest_before_stop, "After Stop: stale callbacks emit no signal")
    AssertEq(intel.poll_calls.Length, poll_before_stop, "After Stop: stale poll timer sends no poll RPC")
    AssertEq(env.ActiveTimerCount(), 0, "After Stop: stale callbacks arm no timers")
    AssertEq(env.ActiveHotkeyCount(), 0, "After Stop: stale callbacks register no hotkey")
    AssertEq(env.ActiveWinEventCount(), 0, "After Stop: stale callbacks install no WinEvent")

    ; --- restart then Dispose leaves zero leftovers ---
    AssertEq(hook.Start(), true, "Restart: Start after Stop returns true")
    AssertEq(hook.IsActive(), true, "Restart: active")
    AssertEq(env.ActiveHotkeyCount(), 1, "Restart: 1 hotkey")
    AssertEq(env.ActiveWinEventCount(), 3, "Restart: 3 WinEvent hooks")
    AssertEq(env.ActiveTimerCount(), 1, "Restart: 1 poll timer")
    AssertEq(intel.clear_calls, 2, "Restart: ResetSession calls capture.clear again")
    AssertEq(intel.start_calls, 2, "Restart: calls capture.start again")

    AssertEq(hook.Dispose(), true, "Dispose: returns true")
    AssertEq(hook.IsActive(), false, "Dispose: inactive")
    AssertEq(env.ActiveHotkeyCount(), 0, "Dispose: 0 hotkeys")
    AssertEq(env.ActiveWinEventCount(), 0, "Dispose: 0 WinEvent hooks")
    AssertEq(env.ActiveTimerCount(), 0, "Dispose: 0 timers")
    AssertEq(intel.stop_calls, 2, "Dispose: sampler stopped")

    AssertEq(hook.Dispose(), true, "Repeated Dispose: returns true")
    AssertEq(env.ActiveHotkeyCount(), 0, "Repeated Dispose: 0 hotkeys")
    AssertEq(env.ActiveWinEventCount(), 0, "Repeated Dispose: 0 WinEvent hooks")
    AssertEq(env.ActiveTimerCount(), 0, "Repeated Dispose: 0 timers")
    AssertEq(intel.stop_calls, 2, "Repeated Dispose: no extra capture.stop")
}

_RunStartFailureRollbackTests() {
    ; --- WinEvent install throws -> hotkey rolled back, zero leftovers ---
    env1 := FakeHookEnv()
    env1.fail_win_event_install := true
    intel1 := MockHookIntel()
    hook1 := CommandCaptureHook(intel1, "", _BuildOpts(env1, ClockHolder(5000)))
    AssertEq(hook1.Start(), false, "Start rollback (WinEvent): returns false")
    AssertEq(hook1.IsActive(), false, "Start rollback (WinEvent): inactive")
    AssertEq(env1.ActiveHotkeyCount(), 0, "Start rollback (WinEvent): 0 hotkeys")
    AssertEq(env1.ActiveWinEventCount(), 0, "Start rollback (WinEvent): 0 WinEvent hooks")
    AssertEq(env1.ActiveTimerCount(), 0, "Start rollback (WinEvent): 0 timers")
    AssertEq(env1.hotkey_on_calls, 1, "Start rollback (WinEvent): hotkey was registered first")
    AssertEq(env1.hotkey_off_calls, 1, "Start rollback (WinEvent): hotkey Off called")
    AssertEq(intel1.start_calls, 1, "Start rollback (WinEvent): sampler started")
    AssertEq(intel1.stop_calls, 1, "Start rollback (WinEvent): sampler stopped")

    ; --- hotkey registration throws -> zero leftovers ---
    env2 := FakeHookEnv()
    env2.fail_hotkey_on := true
    intel2 := MockHookIntel()
    hook2 := CommandCaptureHook(intel2, "", _BuildOpts(env2, ClockHolder(5000)))
    AssertEq(hook2.Start(), false, "Start rollback (hotkey): returns false")
    AssertEq(hook2.IsActive(), false, "Start rollback (hotkey): inactive")
    AssertEq(env2.ActiveHotkeyCount(), 0, "Start rollback (hotkey): 0 hotkeys")
    AssertEq(env2.ActiveWinEventCount(), 0, "Start rollback (hotkey): 0 WinEvent hooks")
    AssertEq(env2.ActiveTimerCount(), 0, "Start rollback (hotkey): 0 timers")
    AssertEq(intel2.start_calls, 1, "Start rollback (hotkey): sampler started")
    AssertEq(intel2.stop_calls, 1, "Start rollback (hotkey): sampler stopped")

    ; --- poll timer throws -> hotkey + WinEvent rolled back ---
    env3 := FakeHookEnv()
    env3.fail_timer_poll := true
    intel3 := MockHookIntel()
    hook3 := CommandCaptureHook(intel3, "", _BuildOpts(env3, ClockHolder(5000)))
    AssertEq(hook3.Start(), false, "Start rollback (timer): returns false")
    AssertEq(hook3.IsActive(), false, "Start rollback (timer): inactive")
    AssertEq(env3.ActiveHotkeyCount(), 0, "Start rollback (timer): 0 hotkeys")
    AssertEq(env3.ActiveWinEventCount(), 0, "Start rollback (timer): 0 WinEvent hooks")
    AssertEq(env3.ActiveTimerCount(), 0, "Start rollback (timer): 0 timers")
    AssertEq(env3.hotkey_off_calls, 1, "Start rollback (timer): hotkey Off called")
    AssertEq(env3.win_event_remove_calls, 1, "Start rollback (timer): WinEvent removed")
    AssertEq(intel3.stop_calls, 1, "Start rollback (timer): sampler stopped")

    ; --- sampler.Start returns false -> no hooks installed ---
    env4 := FakeHookEnv()
    intel4 := MockHookIntel()
    intel4.start_ok := false
    hook4 := CommandCaptureHook(intel4, "", _BuildOpts(env4, ClockHolder(5000)))
    AssertEq(hook4.Start(), false, "Start rollback (sampler): returns false")
    AssertEq(hook4.IsActive(), false, "Start rollback (sampler): inactive")
    AssertEq(env4.ActiveHotkeyCount(), 0, "Start rollback (sampler): 0 hotkeys")
    AssertEq(env4.ActiveWinEventCount(), 0, "Start rollback (sampler): 0 WinEvent hooks")
    AssertEq(env4.ActiveTimerCount(), 0, "Start rollback (sampler): 0 timers")
    AssertEq(intel4.clear_calls, 1, "Start rollback (sampler): ResetSession still called")
    AssertEq(intel4.start_calls, 1, "Start rollback (sampler): capture.start attempted")
    AssertEq(intel4.stop_calls, 0, "Start rollback (sampler): sampler was never active")
}

class ClockHolder {
    value := 0

    __New(v) {
        this.value := v
    }

    Now() {
        return this.value
    }
}

class EventSink {
    batches := []

    __New() {
        this.batches := []
    }

    OnEvents(ev_list) {
        this.batches.Push(ev_list)
    }
}

class FakeHookEnv {
    hotkeys := Map()
    win_events := Map()
    timers := Map()
    hotkey_on_calls := 0
    hotkey_off_calls := 0
    win_event_install_calls := 0
    win_event_remove_calls := 0
    timer_arm_calls := 0
    timer_remove_calls := 0
    armed_periods := []
    fired_debounce := 0
    fired_poll := 0
    cursor_hwnd := 0
    catia_hwnds := Map()
    hwnd_info := Map()
    fail_hotkey_on := false
    fail_win_event_install := false
    fail_timer_poll := false
    last_win_event_cb := ""
    last_hotkey_cb := ""
    last_poll_cb := ""
    last_debounce_cb := ""
    win_event_removed_hooks := 0
    _next_handle := 0

    __New() {
        this.hotkeys := Map()
        this.win_events := Map()
        this.timers := Map()
        this.armed_periods := []
        this.catia_hwnds := Map()
        this.hwnd_info := Map()
    }

    ActiveHotkeyCount() {
        return this.hotkeys.Count
    }

    ActiveTimerCount() {
        return this.timers.Count
    }

    ActiveWinEventCount() {
        return this.win_events.Count
    }

    HotkeyFn(key, fn, mode) {
        if (mode == "On") {
            if this.fail_hotkey_on
                throw Error("mock hotkey registration failed")
            if !this.hotkeys.Has(key) {
                this.hotkeys[key] := fn
                this.hotkey_on_calls += 1
            }
            this.last_hotkey_cb := fn
        } else {
            this.hotkey_off_calls += 1
            if this.hotkeys.Has(key)
                this.hotkeys.Delete(key)
        }
    }

    TriggerHotkey() {
        if !this.hotkeys.Has("~*LButton")
            return false
        this.hotkeys["~*LButton"].Call()
        return true
    }

    WinEventInstall(cb) {
        if this.fail_win_event_install
            throw Error("mock WinEvent install failed")
        handle_ids := []
        for ev in [0x0003, 0x0010, 0x8002] {
            this._next_handle += 1
            h := this._next_handle
            this.win_events[h] := Map("cb", cb, "event", ev)
            handle_ids.Push(h)
        }
        this.win_event_install_calls += 1
        this.last_win_event_cb := cb
        return Map("hooks", handle_ids, "cb_ptr", 0)
    }

    WinEventRemove(handle) {
        this.win_event_remove_calls += 1
        ids := []
        if (handle is Map && handle.Has("hooks"))
            ids := handle["hooks"]
        else
            ids.Push(handle)
        for h in ids {
            if this.win_events.Has(h) {
                this.win_events.Delete(h)
                this.win_event_removed_hooks += 1
            }
        }
    }

    TriggerWinEvent(hwnd, event := 0x0003, id_object := 0, id_child := 0) {
        if !IsObject(this.last_win_event_cb)
            return false
        this.last_win_event_cb.Call(0, event, hwnd, id_object, id_child, 0, 0)
        return true
    }

    TimerFn(cb, period) {
        ptr := ObjPtr(cb)
        if (period == 0) {
            this.timer_remove_calls += 1
            if this.timers.Has(ptr)
                this.timers.Delete(ptr)
            return
        }
        if (this.fail_timer_poll && period > 0)
            throw Error("mock timer arm failed")
        this.timers[ptr] := Map("cb", cb, "period", period)
        this.timer_arm_calls += 1
        this.armed_periods.Push(period)
        if (period > 0)
            this.last_poll_cb := cb
        else
            this.last_debounce_cb := cb
    }

    FireDebounce() {
        target_ptr := 0
        target_cb := ""
        for ptr, entry in this.timers {
            if (entry["period"] < 0) {
                target_ptr := ptr
                target_cb := entry["cb"]
                break
            }
        }
        if !target_ptr
            return false
        this.timers.Delete(target_ptr)
        this.last_debounce_cb := target_cb
        this.fired_debounce += 1
        target_cb.Call()
        return true
    }

    FirePoll() {
        target_cb := ""
        for ptr, entry in this.timers {
            if (entry["period"] > 0) {
                target_cb := entry["cb"]
                break
            }
        }
        if !IsObject(target_cb)
            return false
        this.last_poll_cb := target_cb
        this.fired_poll += 1
        target_cb.Call()
        return true
    }

    WindowAtCursor() {
        return this.cursor_hwnd
    }

    IsCatia(hwnd) {
        return this.catia_hwnds.Has(hwnd)
    }

    GetWindowInfo(hwnd) {
        if this.hwnd_info.Has(hwnd)
            return this.hwnd_info[hwnd]
        return Map("hwnd", hwnd, "root_hwnd", hwnd, "pid", 0, "title", "", "class", "")
    }
}

class MockHookIntel {
    start_calls := 0
    stop_calls := 0
    clear_calls := 0
    ingest_calls := []
    probe_calls := []
    poll_calls := []
    poll_events := []
    probe_response := ""
    start_ok := true

    __New() {
        this.start_calls := 0
        this.stop_calls := 0
        this.clear_calls := 0
        this.ingest_calls := []
        this.probe_calls := []
        this.poll_calls := []
        this.poll_events := []
        this.start_ok := true
    }

    CaptureStart() {
        this.start_calls += 1
        if !this.start_ok
            return { ok: false, fallback: false, data: "", error: "mock start failed" }
        return { ok: true, fallback: false, data: Map("ok", true, "active", true), error: "" }
    }

    CaptureStop() {
        this.stop_calls += 1
        return { ok: true, fallback: false, data: Map("ok", true, "active", false), error: "" }
    }

    CaptureClear() {
        this.clear_calls += 1
        return { ok: true, fallback: false, data: Map("ok", true, "cleared", true), error: "" }
    }

    CaptureIngestSignal(sig) {
        this.ingest_calls.Push(sig)
        return { ok: true, fallback: false, data: Map("ok", true, "accepted", true), error: "" }
    }

    CapturePoll(since_seq, limit, now_ms) {
        this.poll_calls.Push(Map("since_seq", since_seq, "limit", limit, "now_ms", now_ms))
        evs := this.poll_events
        this.poll_events := []
        return { ok: true, fallback: false, data: Map("ok", true, "latest_seq", 0, "events", evs), error: "" }
    }

    ToolbarProbeWindow(hwnd, include_l2_pixels := true, diff_with_last := false, max_controls := 512) {
        this.probe_calls.Push(Map(
            "hwnd", hwnd,
            "include_l2_pixels", include_l2_pixels,
            "diff_with_last", diff_with_last,
            "max_controls", max_controls
        ))
        if IsObject(this.probe_response)
            return this.probe_response
        return {
            ok: true, fallback: false, error: "",
            data: Map("ok", true, "buttons", [], "diff", Map("activated", [], "changed", [], "deactivated", []))
        }
    }
}
