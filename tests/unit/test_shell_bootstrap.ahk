#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

#Include "..\..\src\shell\ShellBootstrap.ahk"

; Headless unit tests for UclcShellBootstrap / ActionModuleAdapter (Phase 1B-2).
; Zero GUI, zero modal popups, zero real system hotkey registration or volume mutation.

OnError(_TestOnError)

g_passed := 0
g_failed := 0

_RunAllTests()
FileAppend(Format("[SUMMARY] test_shell_bootstrap: {} passed, {} failed`n", g_passed, g_failed), "*", "UTF-8")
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

_CountHotkeyEvents(events, hk, state) {
    cnt := 0
    for _, ev in events {
        if (ev.hk == hk && ev.state == state)
            cnt += 1
    }
    return cnt
}

_MockRegisterHotkey(h, hk, fn, state) {
    h.hotkey_events.Push({ hk: hk, fn: fn, state: state })
    if (state == "On") {
        h.active_hotkeys[hk] := fn
    } else if (state == "Off") {
        if h.active_hotkeys.Has(hk)
            h.active_hotkeys.Delete(hk)
    }
}

_MakeMockHarness() {
    h := {
        hotkey_events: [],
        active_hotkeys: Map(),
        window_groups: [],
        sound_deltas: [],
        mute_calls: 0,
        tooltips: [],
        calc_calls: 0,
        everything_calls: [],
        win_wheel_calls: [],
        logs: []
    }

    deps := Map(
        "register_hotkey", (hk, fn, state) => _MockRegisterHotkey(h, hk, fn, state),
        "add_window_group", (grp, spec) => h.window_groups.Push({ group: grp, spec: spec }),
        "sound_adjust", (delta) => h.sound_deltas.Push(delta),
        "sound_toggle_mute", () => (h.mute_calls += 1),
        "show_tooltip", (msg, ms := 1000) => h.tooltips.Push({ msg: msg, ms: ms }),
        "launch_calc", () => (h.calc_calls += 1),
        "launch_everything", (cfg) => h.everything_calls.Push(cfg),
        "handle_win_wheel", (dir, info := 0) => h.win_wheel_calls.Push({ dir: dir, info: info }),
        "get_tick", () => 1000,
        "key_wait", (k) => true,
        "log", (msg) => h.logs.Push(msg)
    )

    h.deps := deps
    return h
}

_AllDisabledSettings() {
    return Map(
        "Volume_Enabled", 0,
        "Everything_Enabled", 0,
        "Everything_Hotkey", "",
        "Everything_Path", "",
        "Calc_Enabled", 0,
        "Calc_Hotkey", "",
        "WinWheel_Enabled", 0
    )
}

class MockResidentAction {
    start_count := 0
    stop_count := 0
    reload_count := 0
    status_calls := 0
    foreground_hwnds := []
    running := false

    Start() {
        this.start_count += 1
        this.running := true
        return { ok: true, message: "mock started" }
    }

    Stop() {
        this.stop_count += 1
        this.running := false
        return { ok: true, message: "mock stopped" }
    }

    ReloadConfig() {
        this.reload_count += 1
        return { ok: true, message: "mock reloaded" }
    }

    GetStatus() {
        this.status_calls += 1
        return { running: this.running, text: (this.running ? "运行中" : "已停止") }
    }

    OnForegroundChanged(hwnd) {
        this.foreground_hwnds.Push(hwnd)
    }

    OpenConfig(owner_hwnd := 0) {
        return { ok: true, message: "opened:" . owner_hwnd }
    }
}

_RunAllTests() {
    _Test1_BuildDesktopExtrasConfig()
    _Test2_AllDisabledStartZeroHotkeys()
    _Test3_SelectiveEnableAndSyncDesktopExtras()
    _Test4_ActionModuleAdapterLifecycleAndEvents()
}

; =============================================================================
; 1. BuildDesktopExtrasConfig mapping semantics
; =============================================================================
_Test1_BuildDesktopExtrasConfig() {
    ; Default (empty string): WinWheel defaults to true, others false -> enabled true
    cfg_default := UclcShellBootstrap.BuildDesktopExtrasConfig("")
    AssertTrue(cfg_default is Map, "Default config returns Map")
    AssertEq(cfg_default["enabled"], true, "Default enabled true (win_wheel defaults on)")
    AssertEq(cfg_default["volume_enabled"], false, "Default volume_enabled false")
    AssertEq(cfg_default["everything_enabled"], false, "Default everything_enabled false")
    AssertEq(cfg_default["everything_hotkey"], "", "Default everything_hotkey empty")
    AssertEq(cfg_default["everything_path"], "", "Default everything_path empty")
    AssertEq(cfg_default["calc_enabled"], false, "Default calc_enabled false")
    AssertEq(cfg_default["calc_hotkey"], "", "Default calc_hotkey empty")
    AssertEq(cfg_default["win_wheel_enabled"], true, "Default win_wheel_enabled true")
    AssertEq(cfg_default["everything_double_tap_ms"], DesktopExtrasModule.DEFAULT_DOUBLE_TAP_MS, "Default double tap ms matches module default")

    ; Empty Map behaves like default
    cfg_empty := UclcShellBootstrap.BuildDesktopExtrasConfig(Map())
    AssertEq(cfg_empty["win_wheel_enabled"], true, "Empty Map win_wheel_enabled defaults true")
    AssertEq(cfg_empty["enabled"], true, "Empty Map enabled defaults true")

    ; Full enabled with AppSettings-style integer flags and padded strings
    full := Map(
        "Volume_Enabled", 1,
        "Everything_Enabled", 1,
        "Everything_Hotkey", " Win+C ",
        "Everything_Path", " C:\Tools\Everything.exe ",
        "Calc_Enabled", 1,
        "Calc_Hotkey", " Ctrl+Alt+C ",
        "WinWheel_Enabled", 1
    )
    cfg_full := UclcShellBootstrap.BuildDesktopExtrasConfig(full)
    AssertEq(cfg_full["volume_enabled"], true, "Full volume_enabled true")
    AssertEq(cfg_full["everything_enabled"], true, "Full everything_enabled true")
    AssertEq(cfg_full["everything_hotkey"], "Win+C", "Full everything_hotkey trimmed")
    AssertEq(cfg_full["everything_path"], "C:\Tools\Everything.exe", "Full everything_path trimmed")
    AssertEq(cfg_full["calc_enabled"], true, "Full calc_enabled true")
    AssertEq(cfg_full["calc_hotkey"], "Ctrl+Alt+C", "Full calc_hotkey trimmed")
    AssertEq(cfg_full["win_wheel_enabled"], true, "Full win_wheel_enabled true")
    AssertEq(cfg_full["enabled"], true, "Full enabled true")

    ; All disabled (WinWheel explicitly disabled)
    cfg_off := UclcShellBootstrap.BuildDesktopExtrasConfig(_AllDisabledSettings())
    AssertEq(cfg_off["volume_enabled"], false, "All-disabled volume_enabled false")
    AssertEq(cfg_off["everything_enabled"], false, "All-disabled everything_enabled false")
    AssertEq(cfg_off["calc_enabled"], false, "All-disabled calc_enabled false")
    AssertEq(cfg_off["win_wheel_enabled"], false, "All-disabled win_wheel_enabled false")
    AssertEq(cfg_off["enabled"], false, "All-disabled enabled false")

    ; Object-style settings (real AppSettings-like property access)
    obj := {
        Volume_Enabled: 0,
        Everything_Enabled: 1,
        Everything_Hotkey: "Win+E",
        Everything_Path: "C:\Tools\Everything.exe",
        Calc_Enabled: 0,
        Calc_Hotkey: "",
        WinWheel_Enabled: 0
    }
    cfg_obj := UclcShellBootstrap.BuildDesktopExtrasConfig(obj)
    AssertEq(cfg_obj["volume_enabled"], false, "Object volume_enabled false")
    AssertEq(cfg_obj["everything_enabled"], true, "Object everything_enabled true")
    AssertEq(cfg_obj["everything_hotkey"], "Win+E", "Object everything_hotkey read")
    AssertEq(cfg_obj["everything_path"], "C:\Tools\Everything.exe", "Object everything_path read")
    AssertEq(cfg_obj["calc_enabled"], false, "Object calc_enabled false")
    AssertEq(cfg_obj["win_wheel_enabled"], false, "Object win_wheel_enabled false when explicitly disabled")
    AssertEq(cfg_obj["enabled"], true, "Object enabled true")

    ; Object without WinWheel_Enabled: optional prop defaults to true
    obj_no_wheel := { Volume_Enabled: 0, Everything_Enabled: 0, Calc_Enabled: 0 }
    cfg_no_wheel := UclcShellBootstrap.BuildDesktopExtrasConfig(obj_no_wheel)
    AssertEq(cfg_no_wheel["win_wheel_enabled"], true, "Missing WinWheel_Enabled defaults true on Object")
    AssertEq(cfg_no_wheel["enabled"], true, "Missing WinWheel_Enabled keeps enabled true")
}

; =============================================================================
; 2. All-disabled Start registers 0 hotkeys and leaves module stopped
; =============================================================================
_Test2_AllDisabledStartZeroHotkeys() {
    h := _MakeMockHarness()
    shell := UclcShellBootstrap(Map("desktop_deps", h.deps))
    AssertEq(shell._initialized, false, "Shell not initialized before Start")

    res := shell.Start(_AllDisabledSettings())
    AssertTrue(res.ok, "All-disabled Start() returns ok")
    AssertEq(res.started.Length, 0, "All-disabled Start() starts 0 modules")
    AssertEq(res.stopped.Length, 0, "All-disabled Start() stops 0 modules")
    AssertEq(res.errors.Length, 0, "All-disabled Start() has 0 errors")
    AssertEq(h.hotkey_events.Length, 0, "All-disabled Start() emits 0 hotkey events")
    AssertEq(h.active_hotkeys.Count, 0, "All-disabled Start() has 0 active hotkeys")
    AssertEq(h.window_groups.Length, 0, "All-disabled Start() creates 0 window groups")
    AssertTrue(!shell.host.GetStatus("builtin.desktop_extras").running, "All-disabled desktop_extras not running")
    AssertTrue(shell.host.GetState("builtin.desktop_extras") != "running", "All-disabled desktop_extras host state not running")
    AssertEq(shell.desktop_extras.GetStatus().registered_hotkeys_count, 0, "All-disabled module reports 0 hotkeys")
    AssertTrue(shell._initialized, "Shell marked initialized after Start")

    ; Explicit states_map override starts host module even when config disabled (still 0 hotkeys)
    h2 := _MakeMockHarness()
    shell2 := UclcShellBootstrap(Map("desktop_deps", h2.deps))
    res2 := shell2.Start(_AllDisabledSettings(), Map("builtin.desktop_extras", true))
    AssertTrue(res2.ok, "Override Start() returns ok")
    AssertEq(res2.started.Length, 1, "Override Start() starts desktop_extras")
    AssertEq(res2.started[1], "builtin.desktop_extras", "Override started id matches")
    AssertEq(shell2.host.GetState("builtin.desktop_extras"), "running", "Override host state running")
    AssertEq(h2.hotkey_events.Length, 0, "Override disabled config emits 0 hotkey events")
    AssertEq(h2.active_hotkeys.Count, 0, "Override disabled config registers 0 hotkeys")
}

; =============================================================================
; 3. Selective enable + SyncDesktopExtras hot-reload
; =============================================================================
_Test3_SelectiveEnableAndSyncDesktopExtras() {
    h := _MakeMockHarness()
    shell := UclcShellBootstrap(Map("desktop_deps", h.deps))

    s1 := Map(
        "Volume_Enabled", 1,
        "Everything_Enabled", 0,
        "Everything_Hotkey", "",
        "Everything_Path", "",
        "Calc_Enabled", 1,
        "Calc_Hotkey", "Ctrl+Alt+C",
        "WinWheel_Enabled", 0
    )
    res1 := shell.Start(s1)
    AssertTrue(res1.ok, "Selective Start() returns ok")
    AssertEq(res1.started.Length, 1, "Selective Start() starts desktop_extras")
    AssertEq(res1.started[1], "builtin.desktop_extras", "Selective Start() started id matches")
    AssertEq(h.active_hotkeys.Count, 4, "Selective Start() registers 3 volume + 1 calc hotkey")
    AssertTrue(h.active_hotkeys.Has("RAlt & WheelUp"), "RAlt & WheelUp registered")
    AssertTrue(h.active_hotkeys.Has("RAlt & WheelDown"), "RAlt & WheelDown registered")
    AssertTrue(h.active_hotkeys.Has("RAlt & MButton"), "RAlt & MButton registered")
    AssertTrue(h.active_hotkeys.Has("^!c"), "Calc hotkey ^!c registered")
    AssertEq(h.window_groups.Length, 2, "Calc creates group_calc window groups")

    ; Toggle volume off and change calc hotkey
    s2 := Map(
        "Volume_Enabled", 0,
        "Everything_Enabled", 0,
        "Calc_Enabled", 1,
        "Calc_Hotkey", "Win+Shift+C",
        "WinWheel_Enabled", 0
    )
    res2 := shell.SyncDesktopExtras(s2)
    AssertTrue(res2.ok, "SyncDesktopExtras toggle returns ok")
    AssertEq(h.active_hotkeys.Count, 1, "After sync only new calc hotkey active")
    AssertTrue(h.active_hotkeys.Has("#+c"), "New calc hotkey #+c active")
    AssertTrue(!h.active_hotkeys.Has("^!c"), "Old calc hotkey ^!c removed")
    AssertTrue(!h.active_hotkeys.Has("RAlt & WheelUp"), "Volume WheelUp removed")
    AssertEq(_CountHotkeyEvents(h.hotkey_events, "^!c", "Off"), 1, "Old calc hotkey turned Off once")
    AssertEq(_CountHotkeyEvents(h.hotkey_events, "#+c", "On"), 1, "New calc hotkey turned On once")
    AssertEq(_CountHotkeyEvents(h.hotkey_events, "RAlt & WheelUp", "Off"), 1, "Volume WheelUp turned Off once")
    AssertEq(_CountHotkeyEvents(h.hotkey_events, "RAlt & WheelDown", "Off"), 1, "Volume WheelDown turned Off once")
    AssertEq(_CountHotkeyEvents(h.hotkey_events, "RAlt & MButton", "Off"), 1, "Volume MButton turned Off once")
    AssertEq(h.window_groups.Length, 2, "Calc group_calc not duplicated on sync")

    ; Enable Everything only, disable calc
    s3 := Map(
        "Volume_Enabled", 0,
        "Everything_Enabled", 1,
        "Everything_Hotkey", "Win+C",
        "Everything_Path", "C:\Tools\Everything.exe",
        "Calc_Enabled", 0,
        "Calc_Hotkey", "Win+Shift+C",
        "WinWheel_Enabled", 0
    )
    res3 := shell.SyncDesktopExtras(s3)
    AssertTrue(res3.ok, "SyncDesktopExtras Everything-only returns ok")
    AssertEq(h.active_hotkeys.Count, 1, "Everything-only has 1 active hotkey")
    AssertTrue(h.active_hotkeys.Has("~RControl"), "Everything hotkey ~RControl registered")
    AssertTrue(!h.active_hotkeys.Has("#+c"), "Calc hotkey removed when disabled")

    ; Enable Volume + WinWheel
    s4 := Map(
        "Volume_Enabled", 1,
        "Everything_Enabled", 0,
        "Calc_Enabled", 0,
        "WinWheel_Enabled", 1
    )
    res4 := shell.SyncDesktopExtras(s4)
    AssertTrue(res4.ok, "SyncDesktopExtras volume+winwheel returns ok")
    AssertEq(h.active_hotkeys.Count, 5, "Volume+WinWheel has 5 active hotkeys")
    AssertTrue(h.active_hotkeys.Has("#WheelDown"), "#WheelDown registered")
    AssertTrue(h.active_hotkeys.Has("#WheelUp"), "#WheelUp registered")
    AssertTrue(!h.active_hotkeys.Has("~RControl"), "Everything hotkey removed")

    ; Disable everything -> module stops with 0 active hotkeys
    res5 := shell.SyncDesktopExtras(_AllDisabledSettings())
    AssertTrue(res5.ok, "SyncDesktopExtras all-disabled returns ok")
    AssertEq(res5.stopped.Length, 1, "All-disabled sync stops desktop_extras")
    AssertEq(res5.stopped[1], "builtin.desktop_extras", "Stopped id matches")
    AssertEq(h.active_hotkeys.Count, 0, "All-disabled sync leaves 0 active hotkeys")
    AssertEq(_CountHotkeyEvents(h.hotkey_events, "#WheelDown", "Off"), 1, "#WheelDown turned Off once")
    AssertEq(_CountHotkeyEvents(h.hotkey_events, "#WheelUp", "Off"), 1, "#WheelUp turned Off once")
    AssertEq(shell.host.GetState("builtin.desktop_extras"), "stopped", "Host state stopped after disable")
    st5 := shell.desktop_extras.GetStatus()
    AssertEq(st5.state, "stopped", "Module state stopped after disable")
    AssertEq(st5.running, false, "Module running false after disable")
    AssertEq(st5.registered_hotkeys_count, 0, "Module has 0 registered hotkeys after disable")

    ; Re-enable via sync restarts module and registers hotkeys again
    s6 := Map(
        "Volume_Enabled", 0,
        "Everything_Enabled", 0,
        "Calc_Enabled", 1,
        "Calc_Hotkey", "Ctrl+Alt+K",
        "WinWheel_Enabled", 0
    )
    res6 := shell.SyncDesktopExtras(s6)
    AssertTrue(res6.ok, "SyncDesktopExtras re-enable returns ok")
    AssertEq(res6.started.Length, 1, "Re-enable starts desktop_extras")
    AssertEq(res6.started[1], "builtin.desktop_extras", "Re-enable started id matches")
    AssertEq(h.active_hotkeys.Count, 1, "Re-enable has 1 active hotkey")
    AssertTrue(h.active_hotkeys.Has("^!k"), "Re-enable parsed Ctrl+Alt+K to ^!k")
    AssertEq(shell.host.GetState("builtin.desktop_extras"), "running", "Host state running after re-enable")
}

; =============================================================================
; 4. ActionModuleAdapter: lifecycle, config reload, foreground EventBus gating
; =============================================================================
_Test4_ActionModuleAdapterLifecycleAndEvents() {
    h := _MakeMockHarness()
    shell := UclcShellBootstrap(Map("desktop_deps", h.deps))
    target := MockResidentAction()
    spec := Map(
        "id", "builtin.mock_resident",
        "name", "Mock Resident Action",
        "kind", "resident",
        "default_enabled", false,
        "requires", [],
        "desc", "Mock resident action for adapter tests"
    )

    adapter := shell.RegisterResidentAction(spec, target)
    AssertTrue(adapter is ActionModuleAdapter, "RegisterResidentAction returns ActionModuleAdapter")
    AssertTrue(adapter is IModule, "ActionModuleAdapter extends IModule")
    AssertTrue(shell.host.Has("builtin.mock_resident"), "Adapter registered into host")

    m := adapter.Manifest()
    AssertTrue(m is Map, "Adapter Manifest() returns Map")
    AssertEq(m["id"], "builtin.mock_resident", "Adapter manifest id")
    AssertEq(m["name"], "Mock Resident Action", "Adapter manifest name")
    AssertEq(m["kind"], "resident", "Adapter manifest kind")
    AssertEq(m["default_enabled"], false, "Adapter manifest default_enabled false")
    AssertTrue(m["requires"] is Array && m["requires"].Length == 0, "Adapter manifest requires empty Array")
    AssertEq(m["description"], "Mock resident action for adapter tests", "Adapter manifest description falls back to desc")
    m["id"] := "mutated"
    m["requires"].Push("mutated_dep")
    AssertEq(adapter.Manifest()["id"], "builtin.mock_resident", "Adapter Manifest() returns defensive copy (id)")
    AssertEq(adapter.Manifest()["requires"].Length, 0, "Adapter Manifest() returns defensive copy (requires)")

    ; Init via Start(): adapter subscribes to EventBus but is not running yet
    start_res := shell.Start(_AllDisabledSettings())
    AssertTrue(start_res.ok, "Shell Start with resident adapter returns ok")
    AssertEq(target.start_count, 0, "Adapter not auto-started (default_enabled false)")
    AssertEq(shell.bus.ListenerCount("catia.foreground_changed"), 1, "Adapter subscribed during Init(ctx)")
    pub_before := shell.NotifyForegroundChanged(0x1234)
    AssertEq(pub_before.delivered, 1, "EventBus delivers to subscribed adapter before start")
    AssertEq(target.foreground_hwnds.Length, 0, "Adapter not running: foreground event not forwarded")

    ; Start module -> foreground events delivered to target
    mod_start := shell.host.StartModule("builtin.mock_resident")
    AssertTrue(mod_start.ok, "Adapter module StartModule returns ok")
    AssertEq(target.start_count, 1, "Adapter Start() delegated once")
    AssertEq(target.running, true, "Mock target running after Start")

    pub_running := shell.NotifyForegroundChanged(0x1234)
    AssertEq(pub_running.delivered, 1, "EventBus delivers while adapter running")
    AssertEq(pub_running.errors.Length, 0, "EventBus publish has 0 errors while running")
    AssertEq(target.foreground_hwnds.Length, 1, "Running adapter forwards OnForegroundChanged")
    AssertEq(target.foreground_hwnds[1], 0x1234, "Foreground hwnd forwarded correctly")

    ; Config change -> ReloadConfig delegated
    cfg_res := shell.host.NotifyConfigChanged(Map("builtin.mock_resident", Map("dummy", 1)))
    AssertTrue(cfg_res.ok, "NotifyConfigChanged returns ok")
    AssertEq(cfg_res.notified.Length, 1, "NotifyConfigChanged notified adapter")
    AssertEq(cfg_res.notified[1], "builtin.mock_resident", "Notified adapter id matches")
    AssertEq(target.reload_count, 1, "Adapter OnConfigChanged delegates ReloadConfig")

    ; Status delegation
    status := shell.host.GetStatus("builtin.mock_resident")
    AssertEq(status.id, "builtin.mock_resident", "Host status id matches")
    AssertEq(status.state, "running", "Host status state running")
    AssertTrue(status.running, "Host status running true")
    AssertEq(status.message, "运行中", "Host status message from target GetStatus text")
    AssertTrue(target.status_calls >= 1, "Target GetStatus called through adapter")

    ; Shutdown stops adapter cleanly and unsubscribes from EventBus
    shut := shell.Shutdown()
    AssertTrue(shut.ok, "Shutdown returns ok")
    AssertEq(shut.stopped.Length, 1, "Shutdown stopped adapter module")
    AssertEq(shut.stopped[1], "builtin.mock_resident", "Shutdown stopped id matches")
    AssertEq(target.stop_count, 1, "Adapter Stop() delegated once")
    AssertEq(target.running, false, "Mock target stopped")
    AssertEq(shell.bus.ListenerCount("catia.foreground_changed"), 0, "Adapter unsubscribed on Stop()")

    pub_after := shell.NotifyForegroundChanged(0x5678)
    AssertEq(pub_after.delivered, 0, "No subscribers after Stop()")
    AssertEq(target.foreground_hwnds.Length, 1, "Stopped adapter receives no further foreground events")
}
