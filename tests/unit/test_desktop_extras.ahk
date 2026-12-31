#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

#Include "..\..\src\modules\desktop_extras\DesktopExtrasModule.ahk"

; Headless unit tests for DesktopExtrasModule (Phase 1A-3).
; Zero GUI, zero modal popups, zero real system hotkey registration or volume mutation.

OnError(_TestOnError)

g_passed := 0
g_failed := 0

_RunAllTests()
FileAppend(Format("[SUMMARY] test_desktop_extras: {} passed, {} failed`n", g_passed, g_failed), "*", "UTF-8")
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
        msg .= "unknown error"
    }
    FileAppend(msg . "`n", "*", "UTF-8")
    ExitApp(1)
    return 1
}

_ArrayContains(arr, needle) {
    for _, item in arr {
        if (item == needle)
            return true
    }
    return false
}

_CountHotkeyEvents(events, hk, state) {
    cnt := 0
    for _, ev in events {
        if (ev.hk == hk && ev.state == state)
            cnt += 1
    }
    return cnt
}

_MakeMockHarness(extra_deps := "") {
    h := {
        tick: 1000,
        hotkey_events: [],
        active_hotkeys: Map(),
        window_groups: [],
        sound_deltas: [],
        mute_calls: 0,
        tooltips: [],
        calc_calls: 0,
        everything_calls: [],
        win_wheel_calls: [],
        key_wait_calls: [],
        logs: [],
        fail_on_hotkey: ""
    }

    on_reg := (hk, fn, state) => _MockRegisterHotkey(h, hk, fn, state)
    on_grp := (grp, spec) => h.window_groups.Push({ group: grp, spec: spec })
    on_vol := (delta) => h.sound_deltas.Push(delta)
    on_mute := () => (h.mute_calls += 1)
    on_tip := (msg, ms := 1000) => h.tooltips.Push({ msg: msg, ms: ms })
    on_calc := () => (h.calc_calls += 1)
    on_ev := (cfg) => h.everything_calls.Push(cfg)
    on_ww := (dir, info := 0) => h.win_wheel_calls.Push({ dir: dir, info: info })
    on_tick := () => h.tick
    on_kw := (k) => (h.key_wait_calls.Push(k), true)
    on_log := (msg) => h.logs.Push(msg)

    deps := Map(
        "register_hotkey", on_reg,
        "add_window_group", on_grp,
        "sound_adjust", on_vol,
        "sound_toggle_mute", on_mute,
        "show_tooltip", on_tip,
        "launch_calc", on_calc,
        "launch_everything", on_ev,
        "handle_win_wheel", on_ww,
        "get_tick", on_tick,
        "key_wait", on_kw,
        "log", on_log
    )

    if (extra_deps is Map) {
        for k, v in extra_deps
            deps[k] := v
    }

    h.deps := deps
    return h
}

_MockRegisterHotkey(h, hk, fn, state) {
    if (state == "On" && h.fail_on_hotkey != "" && hk == h.fail_on_hotkey)
        throw Error("Simulated hotkey conflict: " . hk)
    h.hotkey_events.Push({ hk: hk, fn: fn, state: state })
    if (state == "On") {
        h.active_hotkeys[hk] := fn
    } else if (state == "Off") {
        if h.active_hotkeys.Has(hk)
            h.active_hotkeys.Delete(hk)
    }
}

_RunAllTests() {
    _Test1_Manifest()
    _Test2_ZeroRegistrationInvariant()
    _Test3_SelectiveSubFeatureEnable()
    _Test4_HotReloadOnConfigChanged()
    _Test5_StopAndIdempotency()
    _Test6_RControlDoubleTap()
    _Test7_ParseHotkeyAndResilience()
}

; =============================================================================
; 1. Manifest() validation
; =============================================================================
_Test1_Manifest() {
    m_static := DesktopExtrasModule.Manifest()
    AssertTrue(m_static is Map, "Static Manifest() returns Map")
    AssertEq(m_static["id"], "builtin.desktop_extras", "Manifest id == builtin.desktop_extras")
    AssertEq(m_static["name"], "桌面效率增强工具", "Manifest name matches")
    AssertEq(m_static["kind"], "resident", "Manifest kind == resident")
    AssertEq(m_static["default_enabled"], false, "Manifest default_enabled == false")
    AssertTrue(m_static["requires"] is Array && m_static["requires"].Length == 0, "Manifest requires is empty Array")
    AssertTrue(InStr(m_static["description"], "零热键注册") > 0, "Manifest description mentions zero-registration")

    h := _MakeMockHarness()
    mdl := DesktopExtrasModule(h.deps)
    m_inst := mdl.Manifest()
    AssertTrue(m_inst is Map, "Instance Manifest() returns Map")
    AssertEq(m_inst["id"], "builtin.desktop_extras", "Instance Manifest id matches")
    AssertEq(m_inst["default_enabled"], false, "Instance Manifest default_enabled == false")

    ; Mutating returned manifest must not affect future calls
    m_inst["id"] := "mutated"
    m_inst["requires"].Push("fake")
    m_fresh := mdl.Manifest()
    AssertEq(m_fresh["id"], "builtin.desktop_extras", "Manifest returns defensive copy (id)")
    AssertEq(m_fresh["requires"].Length, 0, "Manifest returns defensive copy (requires)")
}

; =============================================================================
; 2. Zero-Registration Invariant
; =============================================================================
_Test2_ZeroRegistrationInvariant() {
    ; Case A: Init() alone with all sub-features enabled in ctx registers 0 hotkeys & 0 groups
    h1 := _MakeMockHarness()
    mod1 := DesktopExtrasModule(h1.deps)
    st0 := mod1.GetStatus()
    AssertEq(st0.state, "created", "Fresh module state == created")
    AssertEq(st0.running, false, "Fresh module running == false")
    AssertEq(st0.registered_hotkeys_count, 0, "Fresh module has 0 registered hotkeys")

    init_res := mod1.Init(Map(
        "config", Map(
            "volume_enabled", true,
            "everything_enabled", true,
            "everything_hotkey", "Win+C",
            "calc_enabled", true,
            "calc_hotkey", "Ctrl+Alt+C",
            "win_wheel_enabled", true
        )
    ))
    AssertTrue(init_res.ok, "Init() returns ok == true")
    AssertEq(h1.hotkey_events.Length, 0, "Init() alone registers 0 hotkeys")
    AssertEq(h1.active_hotkeys.Count, 0, "Init() alone has 0 active hotkeys")
    AssertEq(h1.window_groups.Length, 0, "Init() alone creates 0 window groups")
    st1 := mod1.GetStatus()
    AssertEq(st1.state, "initialized", "After Init() state == initialized")
    AssertEq(st1.running, false, "After Init() running == false")
    AssertEq(st1.registered_hotkeys_count, 0, "After Init() registered_hotkeys_count == 0")

    ; Case B: Start() with all sub-features disabled (default) registers 0 hotkeys & 0 groups
    h2 := _MakeMockHarness()
    mod2 := DesktopExtrasModule(h2.deps)
    mod2.Init()
    start_res := mod2.Start()
    AssertTrue(start_res.ok, "Start() with default config succeeds")
    AssertEq(h2.hotkey_events.Length, 0, "Start() with all sub-features disabled registers 0 hotkeys")
    AssertEq(h2.window_groups.Length, 0, "Start() with all sub-features disabled creates 0 window groups")
    st2 := mod2.GetStatus()
    AssertEq(st2.state, "running", "Start() default config state == running")
    AssertEq(st2.running, true, "Start() default config running == true")
    AssertEq(st2.registered_hotkeys_count, 0, "Start() default config registered_hotkeys_count == 0")
    AssertEq(st2.active_features.Length, 0, "Start() default config active_features empty")

    ; Case C: Start() with enabled == false registers 0 hotkeys & 0 groups even if all toggles are true
    h3 := _MakeMockHarness()
    mod3 := DesktopExtrasModule(h3.deps)
    mod3.Init(Map(
        "config", Map(
            "enabled", false,
            "volume_enabled", true,
            "everything_enabled", true,
            "calc_enabled", true,
            "calc_hotkey", "Ctrl+Alt+C",
            "win_wheel_enabled", true
        )
    ))
    mod3.Start()
    AssertEq(h3.hotkey_events.Length, 0, "Start() with enabled=false registers 0 hotkeys")
    AssertEq(h3.window_groups.Length, 0, "Start() with enabled=false creates 0 window groups")
    st3 := mod3.GetStatus()
    AssertEq(st3.state, "disabled", "Start() with enabled=false state == disabled")
    AssertEq(st3.running, false, "Start() with enabled=false running == false")
    AssertEq(st3.registered_hotkeys_count, 0, "Start() with enabled=false registered_hotkeys_count == 0")
}

; =============================================================================
; 3. Selective Sub-Feature Enable
; =============================================================================
_Test3_SelectiveSubFeatureEnable() {
    ; 3a) Volume only -> exactly 3 hotkeys
    hv := _MakeMockHarness()
    mv := DesktopExtrasModule(hv.deps)
    mv.Init(Map("config", Map("volume_enabled", true)))
    mv.Start()
    AssertEq(hv.active_hotkeys.Count, 3, "volume_enabled registers exactly 3 hotkeys")
    AssertTrue(hv.active_hotkeys.Has("RAlt & WheelUp"), "volume registers RAlt & WheelUp")
    AssertTrue(hv.active_hotkeys.Has("RAlt & WheelDown"), "volume registers RAlt & WheelDown")
    AssertTrue(hv.active_hotkeys.Has("RAlt & MButton"), "volume registers RAlt & MButton")
    AssertEq(hv.window_groups.Length, 0, "volume_enabled creates 0 window groups")
    stv := mv.GetStatus()
    AssertEq(stv.registered_hotkeys_count, 3, "volume status reports 3 hotkeys")
    AssertEq(stv.active_features.Length, 1, "volume status reports 1 active feature")
    AssertEq(stv.active_features[1], "volume", "volume status active_features[1] == volume")

    ; Invoke captured volume callbacks (verify sign + speed acceleration)
    hv.tick := 2000
    hv.active_hotkeys["RAlt & WheelUp"].Call("RAlt & WheelUp")
    hv.tick := 2005 ; 5ms < 10ms -> max multiplier (7)
    hv.active_hotkeys["RAlt & WheelDown"].Call("RAlt & WheelDown")
    hv.active_hotkeys["RAlt & MButton"].Call("RAlt & MButton")
    AssertEq(hv.sound_deltas.Length, 2, "Volume wheel callbacks invoked sound_adjust twice")
    AssertTrue(hv.sound_deltas[1] > 0, "RAlt & WheelUp sends positive delta")
    AssertTrue(hv.sound_deltas[2] < 0, "RAlt & WheelDown sends negative delta")
    AssertTrue(Abs(hv.sound_deltas[2]) > Abs(hv.sound_deltas[1]), "Fast wheel scroll accelerates volume increment")
    AssertEq(hv.mute_calls, 1, "RAlt & MButton invokes sound_toggle_mute once")

    ; 3b) Calculator only -> parses "Ctrl+Alt+C" -> "^!c", creates group_calc
    hc := _MakeMockHarness()
    mc := DesktopExtrasModule(hc.deps)
    mc.Init(Map("config", Map("calc_enabled", true, "calc_hotkey", "Ctrl+Alt+C")))
    mc.Start()
    AssertEq(hc.active_hotkeys.Count, 1, "calc_enabled registers exactly 1 hotkey")
    AssertTrue(hc.active_hotkeys.Has("^!c"), "calc_enabled parses Ctrl+Alt+C to ^!c")
    AssertEq(hc.window_groups.Length, 2, "calc_enabled creates group_calc with 2 window titles")
    AssertEq(hc.window_groups[1].group, "group_calc", "group_calc entry #1 group name")
    AssertEq(hc.window_groups[1].spec, "计算器", "group_calc entry #1 spec == 计算器")
    AssertEq(hc.window_groups[2].group, "group_calc", "group_calc entry #2 group name")
    AssertEq(hc.window_groups[2].spec, "Calculator", "group_calc entry #2 spec == Calculator")
    hc.active_hotkeys["^!c"].Call("^!c")
    AssertEq(hc.calc_calls, 1, "Invoking ^!c calls launch_calc once")

    ; 3c) WinWheel only -> registers #WheelDown & #WheelUp
    hw := _MakeMockHarness()
    mw := DesktopExtrasModule(hw.deps)
    mw.Init(Map("config", Map("win_wheel_enabled", true)))
    mw.Start()
    AssertEq(hw.active_hotkeys.Count, 2, "win_wheel_enabled registers exactly 2 hotkeys")
    AssertTrue(hw.active_hotkeys.Has("#WheelDown"), "win_wheel registers #WheelDown")
    AssertTrue(hw.active_hotkeys.Has("#WheelUp"), "win_wheel registers #WheelUp")
    AssertEq(hw.window_groups.Length, 0, "win_wheel_enabled creates 0 window groups")
    hw.active_hotkeys["#WheelDown"].Call("#WheelDown")
    hw.active_hotkeys["#WheelUp"].Call("#WheelUp")
    AssertEq(hw.win_wheel_calls.Length, 2, "WinWheel callbacks invoked handle_win_wheel twice")
    AssertEq(hw.win_wheel_calls[1].dir, 1, "#WheelDown passes dir == 1")
    AssertEq(hw.win_wheel_calls[2].dir, -1, "#WheelUp passes dir == -1")

    ; 3d) Everything only -> registers ~RControl
    he := _MakeMockHarness()
    me := DesktopExtrasModule(he.deps)
    me.Init(Map("config", Map("everything_enabled", true, "everything_hotkey", "Win+C", "everything_path", "C:\Tools\Everything.exe")))
    me.Start()
    AssertEq(he.active_hotkeys.Count, 1, "everything_enabled registers exactly 1 hotkey")
    AssertTrue(he.active_hotkeys.Has("~RControl"), "everything registers ~RControl")
    AssertEq(he.window_groups.Length, 0, "everything_enabled creates 0 window groups")
}

; =============================================================================
; 4. Hot-Reload via OnConfigChanged
; =============================================================================
_Test4_HotReloadOnConfigChanged() {
    h := _MakeMockHarness()
    mdl := DesktopExtrasModule(h.deps)
    mdl.Init(Map(
        "config", Map(
            "volume_enabled", true,
            "calc_enabled", true,
            "calc_hotkey", "Ctrl+Alt+C"
        )
    ))
    mdl.Start()
    AssertEq(h.active_hotkeys.Count, 4, "Initial start has 4 hotkeys (3 volume + 1 calc)")
    AssertTrue(h.active_hotkeys.Has("^!c"), "Initial calc hotkey is ^!c")
    groups_before_reload := h.window_groups.Length

    ; Change calc_hotkey from "Ctrl+Alt+C" to "Win+Shift+C" while keeping volume_enabled=true
    events_before := h.hotkey_events.Length
    res1 := mdl.OnConfigChanged(Map(
        "volume_enabled", true,
        "calc_enabled", true,
        "calc_hotkey", "Win+Shift+C"
    ))
    AssertTrue(res1.ok, "OnConfigChanged calc_hotkey change returns ok == true")
    AssertTrue(!h.active_hotkeys.Has("^!c"), "Old calc hotkey ^!c removed from active set")
    AssertTrue(h.active_hotkeys.Has("#+c"), "New calc hotkey #+c added to active set")
    AssertEq(_CountHotkeyEvents(h.hotkey_events, "^!c", "Off"), 1, "Old calc hotkey ^!c turned Off exactly once")
    AssertEq(_CountHotkeyEvents(h.hotkey_events, "#+c", "On"), 1, "New calc hotkey #+c turned On exactly once")
    AssertEq(h.hotkey_events.Length - events_before, 2, "Hot-reload only touched changed hotkey (1 Off + 1 On, no volume churn)")
    AssertEq(h.window_groups.Length, groups_before_reload, "Hot-reload does not duplicate group_calc creation")

    ; Disable volume_enabled while keeping calc_enabled
    res2 := mdl.OnConfigChanged(Map(
        "volume_enabled", false,
        "calc_enabled", true,
        "calc_hotkey", "Win+Shift+C"
    ))
    AssertTrue(res2.ok, "OnConfigChanged disabling volume returns ok == true")
    AssertEq(_CountHotkeyEvents(h.hotkey_events, "RAlt & WheelUp", "Off"), 1, "RAlt & WheelUp turned Off")
    AssertEq(_CountHotkeyEvents(h.hotkey_events, "RAlt & WheelDown", "Off"), 1, "RAlt & WheelDown turned Off")
    AssertEq(_CountHotkeyEvents(h.hotkey_events, "RAlt & MButton", "Off"), 1, "RAlt & MButton turned Off")
    AssertEq(h.active_hotkeys.Count, 1, "Only #+c remains active after disabling volume")
    AssertTrue(h.active_hotkeys.Has("#+c"), "#+c stays active")

    ; Disable module via enabled=false while running -> unregisters #+c, then re-enable via enabled=true
    res_dis := mdl.OnConfigChanged(Map(
        "enabled", false,
        "calc_enabled", true,
        "calc_hotkey", "Win+Shift+C"
    ))
    AssertTrue(res_dis.ok, "OnConfigChanged enabled=false returns ok == true")
    AssertEq(h.active_hotkeys.Count, 0, "OnConfigChanged enabled=false turns Off all hotkeys")
    AssertEq(mdl.GetStatus().state, "disabled", "Status becomes disabled when enabled=false")
    res_reen := mdl.OnConfigChanged(Map(
        "enabled", true,
        "calc_enabled", true,
        "calc_hotkey", "Win+Shift+C"
    ))
    AssertTrue(res_reen.ok, "OnConfigChanged enabled=true re-enables cleanly")
    AssertEq(h.active_hotkeys.Count, 1, "Re-enabling restores #+c hotkey")
    AssertTrue(h.active_hotkeys.Has("#+c"), "#+c active again after re-enable")

    ; Stop module, then call OnConfigChanged -> MUST NOT register any hotkey while stopped
    mdl.Stop()
    AssertEq(h.active_hotkeys.Count, 0, "Stop() cleared all active hotkeys")
    events_after_stop := h.hotkey_events.Length
    res3 := mdl.OnConfigChanged(Map(
        "volume_enabled", true,
        "everything_enabled", true,
        "everything_hotkey", "Win+C",
        "calc_enabled", true,
        "calc_hotkey", "Ctrl+Alt+C",
        "win_wheel_enabled", true
    ))
    AssertTrue(res3.ok, "OnConfigChanged while stopped returns ok == true")
    AssertEq(h.hotkey_events.Length, events_after_stop, "OnConfigChanged while stopped registers 0 hotkeys")
    AssertEq(h.active_hotkeys.Count, 0, "Active hotkeys remain 0 while stopped")
    st_stopped := mdl.GetStatus()
    AssertEq(st_stopped.running, false, "Status running remains false after OnConfigChanged while stopped")
    AssertEq(st_stopped.registered_hotkeys_count, 0, "Status registered_hotkeys_count == 0 while stopped")

    ; Subsequent Start() applies the stored config
    mdl.Start()
    AssertEq(h.active_hotkeys.Count, 7, "Subsequent Start() applies stored config (all 7 hotkeys)")
}

; =============================================================================
; 5. Stop() clean unregister & idempotency
; =============================================================================
_Test5_StopAndIdempotency() {
    h := _MakeMockHarness()
    mdl := DesktopExtrasModule(h.deps)
    mdl.Init(Map(
        "config", Map(
            "volume_enabled", true,
            "everything_enabled", true,
            "everything_hotkey", "Win+C",
            "calc_enabled", true,
            "calc_hotkey", "Ctrl+Alt+C",
            "win_wheel_enabled", true
        )
    ))
    mdl.Start()
    AssertEq(h.active_hotkeys.Count, 7, "All 4 features register 7 hotkeys")
    st_run := mdl.GetStatus()
    AssertEq(st_run.registered_hotkeys_count, 7, "Running status count == 7")
    AssertEq(st_run.active_features.Length, 4, "Running status lists all 4 active features")
    AssertTrue(_ArrayContains(st_run.active_features, "volume"), "active_features has volume")
    AssertTrue(_ArrayContains(st_run.active_features, "everything"), "active_features has everything")
    AssertTrue(_ArrayContains(st_run.active_features, "calc"), "active_features has calc")
    AssertTrue(_ArrayContains(st_run.active_features, "win_wheel"), "active_features has win_wheel")

    ; First Stop() turns Off every registered hotkey
    stop1 := mdl.Stop()
    AssertTrue(stop1.ok, "First Stop() returns ok == true")
    AssertEq(h.active_hotkeys.Count, 0, "After Stop(), 0 hotkeys remain active")
    for _, hk in ["RAlt & WheelUp", "RAlt & WheelDown", "RAlt & MButton", "~RControl", "^!c", "#WheelDown", "#WheelUp"] {
        AssertEq(_CountHotkeyEvents(h.hotkey_events, hk, "Off"), 1, Format("Stop() turned Off '{}'", hk))
    }
    st_stop := mdl.GetStatus()
    AssertEq(st_stop.state, "stopped", "After Stop(), state == stopped")
    AssertEq(st_stop.running, false, "After Stop(), running == false")
    AssertEq(st_stop.registered_hotkeys_count, 0, "After Stop(), registered_hotkeys_count == 0")
    AssertEq(st_stop.active_features.Length, 0, "After Stop(), active_features is empty")

    ; Second Stop() is a no-op (idempotent)
    events_before_second_stop := h.hotkey_events.Length
    stop2 := mdl.Stop()
    AssertTrue(stop2.ok, "Second Stop() returns ok == true")
    AssertEq(h.hotkey_events.Length, events_before_second_stop, "Second Stop() makes 0 extra hotkey calls")
    AssertEq(mdl.GetStatus().registered_hotkeys_count, 0, "After second Stop(), count remains 0")
}

; =============================================================================
; 6. Double-tap ~RControl logic
; =============================================================================
_Test6_RControlDoubleTap() {
    h := _MakeMockHarness()
    mdl := DesktopExtrasModule(h.deps)
    mdl.Init(Map(
        "config", Map(
            "everything_enabled", true,
            "everything_hotkey", "Win+C",
            "everything_path", "C:\Apps\Everything.exe"
        )
    ))
    mdl.Start()
    AssertTrue(h.active_hotkeys.Has("~RControl"), "~RControl hotkey registered")
    rctrl_fn := h.active_hotkeys["~RControl"]

    ; 6a) Single tap at low tick (t=100 < 400) must NOT false-trigger against 0
    h.tick := 100
    rctrl_fn.Call("~RControl")
    AssertEq(h.everything_calls.Length, 0, "Single tap at t=100 is ignored")

    ; 6b) Slow double tap (> 400ms: t=100 -> t=501, delta=401ms) is ignored
    h.tick := 501
    rctrl_fn.Call("~RControl")
    AssertEq(h.everything_calls.Length, 0, "Slow double tap (401ms > 400ms) is ignored")

    ; 6c) Double tap within 400ms (t=501 -> t=750, delta=249ms) triggers launch_everything
    h.tick := 750
    rctrl_fn.Call("~RControl")
    AssertEq(h.everything_calls.Length, 1, "Double tap within 400ms (249ms) triggers launch_everything")
    ev1 := h.everything_calls[1]
    AssertEq(ev1["hotkey"], "Win+C", "launch_everything receives raw hotkey")
    AssertEq(ev1["parsed_hotkey"], "#c", "launch_everything receives parsed hotkey #c")
    AssertEq(ev1["path"], "C:\Apps\Everything.exe", "launch_everything receives configured path")

    ; 6d) Immediate 3rd tap (t=850, delta=100ms after trigger) starts fresh window, does NOT double-fire
    h.tick := 850
    rctrl_fn.Call("~RControl")
    AssertEq(h.everything_calls.Length, 1, "Third tap after trigger does not immediately fire again")

    ; 6e) Exact 400ms boundary (t=850 -> t=1250, delta=400ms <= 400ms) triggers launch_everything
    h.tick := 1250
    rctrl_fn.Call("~RControl")
    AssertEq(h.everything_calls.Length, 2, "Exact 400ms boundary double tap triggers launch_everything")

    ; 6f) Stop() resets double-tap state so tap before Stop + tap after Start does NOT trigger
    h.tick := 2000
    rctrl_fn.Call("~RControl")
    AssertEq(h.everything_calls.Length, 2, "Tap at t=2000 arms first tap")
    mdl.Stop()
    mdl.Start()
    rctrl_fn2 := h.active_hotkeys["~RControl"]
    h.tick := 2100
    rctrl_fn2.Call("~RControl")
    AssertEq(h.everything_calls.Length, 2, "Stop() resets double-tap state (tap after restart does not trigger)")
}

; =============================================================================
; 7. ParseHotkey edge cases, DI parse_hotkey & registration failure resilience
; =============================================================================
_Test7_ParseHotkeyAndResilience() {
    AssertEq(DesktopExtrasModule.ParseHotkey("Ctrl+Alt+C"), "^!c", "ParseHotkey Ctrl+Alt+C -> ^!c")
    AssertEq(DesktopExtrasModule.ParseHotkey("Ctrl + Alt + C"), "^!c", "ParseHotkey spaced Ctrl + Alt + C -> ^!c")
    AssertEq(DesktopExtrasModule.ParseHotkey("Win+C"), "#c", "ParseHotkey Win+C -> #c")
    AssertEq(DesktopExtrasModule.ParseHotkey("Win+Shift+C"), "#+c", "ParseHotkey Win+Shift+C -> #+c")
    AssertEq(DesktopExtrasModule.ParseHotkey("Ctrl+Shift+F12"), "^+F12", "ParseHotkey Ctrl+Shift+F12 -> ^+F12")
    AssertEq(DesktopExtrasModule.ParseHotkey("^!C"), "^!c", "ParseHotkey raw AHK ^!C -> ^!c")
    AssertEq(DesktopExtrasModule.ParseHotkey("^!{F12}"), "^!F12", "ParseHotkey strips braces ^!{F12} -> ^!F12")
    AssertEq(DesktopExtrasModule.ParseHotkey("Ctrl+Alt"), "", "ParseHotkey rejects modifier-only string")
    AssertEq(DesktopExtrasModule.ParseHotkey("Ctrl+"), "", "ParseHotkey rejects dangling plus")
    AssertEq(DesktopExtrasModule.ParseHotkey(""), "", "ParseHotkey empty string -> empty")

    AssertEq(DesktopExtrasModule.FormatHotkeyForSend("^!c"), "^!c", "FormatHotkeyForSend single char stays unbraced")
    AssertEq(DesktopExtrasModule.FormatHotkeyForSend("^!F12"), "^!{F12}", "FormatHotkeyForSend multi-char key wrapped in braces")
    AssertEq(DesktopExtrasModule.FormatHotkeyForSend("^!{F12}"), "^!{F12}", "FormatHotkeyForSend preserves existing braces")

    ; Custom injected parse_hotkey adapter & ctx.get_config extraction
    h_custom := _MakeMockHarness(Map("parse_hotkey", (s) => "!z"))
    mdl_custom := DesktopExtrasModule(h_custom.deps)
    mdl_custom.Init({ get_config: (id) => Map("calc_enabled", true, "calc_hotkey", "CustomSpec") })
    AssertEq(h_custom.active_hotkeys.Count, 0, "Init(ctx.get_config) registers 0 hotkeys prior to Start()")
    mdl_custom.Start()
    AssertTrue(h_custom.active_hotkeys.Has("!z"), "Injected parse_hotkey adapter is honored")

    ; Hotkey registration failure resilience: failing one hotkey does not block others or leave ghost count
    h_err := _MakeMockHarness()
    h_err.fail_on_hotkey := "^!c"
    mdl_err := DesktopExtrasModule(h_err.deps)
    mdl_err.Init(Map(
        "config", Map(
            "builtin.desktop_extras", Map(
                "calc_enabled", true,
                "calc_hotkey", "Ctrl+Alt+C",
                "win_wheel_enabled", true
            )
        )
    ))
    start_err := mdl_err.Start()
    AssertEq(start_err.ok, false, "Start() reports ok == false when a hotkey registration throws")
    AssertEq(h_err.active_hotkeys.Count, 2, "Valid win_wheel hotkeys still register when calc hotkey throws")
    AssertEq(mdl_err.GetStatus().registered_hotkeys_count, 2, "Failed hotkey is not counted in registered_hotkeys_count")
    AssertTrue(!_ArrayContains(mdl_err.GetStatus().active_features, "calc"), "Failed calc feature is not listed in active_features")
    AssertTrue(_ArrayContains(mdl_err.GetStatus().active_features, "win_wheel"), "Succeeded win_wheel feature is listed in active_features")
}
