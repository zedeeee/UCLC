#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

#Include "..\..\Lib\UCLC_Core.ahk"
#Include "..\..\src\shell\CoreBridge.ahk"

; Headless unit & live E2E tests for StateManager / AppSettings CoreBridge delegation (Phase 6B Wave 1B).
; Zero GUI / zero popups / zero real AppData dependency.
; Live tests auto-run when bin\uclc-core.exe exists (or fail closed when UCLC_REQUIRE_LIVE_CORE=1).

OnError(_TestOnError)

g_passed := 0
g_failed := 0

_RunAllTests()
FileAppend(Format("[SUMMARY] test_state_manager_bridge: {} passed, {} failed`n", g_passed, g_failed), "*", "UTF-8")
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

_ResetState(dir) {
    AppSettings.DefaultConfigDir := dir
    StateManager._initialized := false
    StateManager._data := Map()
}

_RunAllTests() {
    temp_root := A_Temp . "\uclc_state_bridge_test_" . DllCall("GetCurrentProcessId", "UInt") . "_" . A_TickCount
    orig_default_config_dir := AppSettings.DefaultConfigDir
    orig_bridge := StateManager._core_bridge
    orig_initialized := StateManager._initialized
    orig_data := StateManager._data

    orig_as_bridge := AppSettings._core_bridge
    orig_as_config_dir := AppSettings.ConfigDir
    orig_as_config_file := AppSettings.ConfigFile
    orig_as_commands_file := AppSettings.CommandsFile
    orig_as_cfg_path := AppSettings.config_json_path
    orig_as_cmd_path := AppSettings.commands_json_path
    orig_as_config_obj := AppSettings.config_obj
    orig_as_commands_obj := AppSettings.commands_obj
    orig_as_alias_obj := AppSettings.alias_obj
    orig_as_hotkey_obj := AppSettings.hotkey_obj
    orig_as_winwheel := AppSettings.WinWheel_Enabled

    try {
        DirCreate(temp_root)
        StateManager.AttachCoreBridge("")

        ; =====================================================================
        ; 1. Unattached offline in-memory state (zero .state disk I/O)
        ; =====================================================================
        dir_legacy := temp_root . "\legacy"
        DirCreate(dir_legacy)
        _ResetState(dir_legacy)
        StateManager.AttachCoreBridge("")
        AssertEq(StateManager._core_bridge, "", "Unattached: AttachCoreBridge('') clears bridge")
        AssertTrue(!StateManager.HasCoreBridge(), "Unattached: HasCoreBridge() false")

        StateManager.Set("LastCheckTime", "20261229162000")
        AssertEq(StateManager.Get("LastCheckTime"), "20261229162000", "Unattached: Set/Get round-trips in memory")
        AssertEq(StateManager._data.Has("LastCheckTime") ? StateManager._data["LastCheckTime"] : "", "20261229162000", "Unattached: Set stores value in memory Map")
        AssertEq(StateManager._initialized, false, "Unattached: Set does not call Init()")
        AssertTrue(!FileExist(dir_legacy . "\.state"), "Unattached: zero .state file created by Set")

        StateManager.Set("LastCheckTime", "")
        AssertEq(StateManager.Get("LastCheckTime", "fallback"), "fallback", "Unattached: Set empty removes key")
        AssertTrue(!StateManager._data.Has("LastCheckTime"), "Unattached: Set empty deletes memory key")
        AssertEq(StateManager.Get("MissingKey", "def"), "def", "Unattached: missing key returns default")
        StateManager.Init()
        AssertTrue(StateManager._initialized, "Unattached: Init sets _initialized true")
        AssertTrue(!FileExist(dir_legacy . "\.state"), "Unattached: zero .state file after Get/Init")

        ; =====================================================================
        ; 2a. Attached mock CoreBridge delegation (zero .state file)
        ; =====================================================================
        dir_delegate := temp_root . "\delegate"
        DirCreate(dir_delegate)
        mock_delegate := MockStateBridge()
        _ResetState(dir_delegate)
        StateManager.AttachCoreBridge(mock_delegate)
        AssertTrue(StateManager._HasLiveCoreBridge(), "Mock delegate: _HasLiveCoreBridge() is true")

        StateManager.Set("LastCheckTime", "20261229162000")
        AssertEq(mock_delegate.set_calls, 1, "Mock delegate: Set routes to bridge.SetUpdaterState")
        AssertEq(mock_delegate.store.Has("LastCheckTime") ? mock_delegate.store["LastCheckTime"] : "", "20261229162000", "Mock delegate: bridge store receives value")
        AssertEq(StateManager._initialized, false, "Mock delegate: Set does not call Init()")
        AssertEq(StateManager._data.Has("LastCheckTime") ? StateManager._data["LastCheckTime"] : "", "20261229162000", "Mock delegate: Set updates in-memory cache")

        AssertEq(StateManager.Get("LastCheckTime"), "20261229162000", "Mock delegate: Get routes to bridge.GetUpdaterState")
        AssertEq(mock_delegate.get_calls, 1, "Mock delegate: bridge.GetUpdaterState invoked once")
        AssertEq(StateManager._initialized, false, "Mock delegate: Get does not call Init()")
        AssertEq(StateManager._data.Has("LastCheckTime") ? StateManager._data["LastCheckTime"] : "", "20261229162000", "Mock delegate: Get mirrors value into memory cache")

        StateManager.Set("LatestIsPreview", "1")
        AssertEq(StateManager.Get("LatestIsPreview"), "1", "Mock delegate: second key round-trips")

        StateManager.Set("LastCheckTime", "")
        AssertTrue(!mock_delegate.store.Has("LastCheckTime"), "Mock delegate: Set empty deletes key in bridge store")
        AssertTrue(!StateManager._data.Has("LastCheckTime"), "Mock delegate: Set empty removes key from in-memory cache")
        AssertEq(StateManager.Get("LastCheckTime", "NONE"), "NONE", "Mock delegate: deleted key returns default")
        AssertEq(StateManager.Get("MissingKey", "def"), "def", "Mock delegate: missing key returns default")
        AssertTrue(!FileExist(dir_delegate . "\.state"), "Mock delegate: zero .state file created")

        ; =====================================================================
        ; 2b. Unavailable mock falls back to in-memory only (zero .state file)
        ; =====================================================================
        dir_unavail := temp_root . "\unavail"
        DirCreate(dir_unavail)
        mock_unavail := MockStateBridge()
        mock_unavail.available := false
        _ResetState(dir_unavail)
        StateManager.AttachCoreBridge(mock_unavail)
        AssertTrue(!StateManager._HasLiveCoreBridge(), "Mock unavailable: _HasLiveCoreBridge() is false")

        StateManager.Set("LegacyKey", "legacyVal")
        AssertEq(mock_unavail.set_calls, 0, "Mock unavailable: Set does not call bridge")
        AssertEq(StateManager._data.Has("LegacyKey") ? StateManager._data["LegacyKey"] : "", "legacyVal", "Mock unavailable: Set keeps value in memory")
        AssertTrue(!FileExist(dir_unavail . "\.state"), "Mock unavailable: zero .state file created")
        AssertEq(StateManager.Get("LegacyKey"), "legacyVal", "Mock unavailable: Get reads in-memory fallback")
        AssertEq(mock_unavail.get_calls, 0, "Mock unavailable: Get does not call bridge")

        ; =====================================================================
        ; 2c. RPC fallback result ({ ok: false, fallback: true }) keeps memory only
        ; =====================================================================
        dir_fallback := temp_root . "\fallback"
        DirCreate(dir_fallback)
        mock_fallback := MockStateBridge()
        mock_fallback.fallback_mode := true
        _ResetState(dir_fallback)
        StateManager.AttachCoreBridge(mock_fallback)
        AssertTrue(StateManager._HasLiveCoreBridge(), "Mock RPC fallback: bridge still live")

        StateManager.Set("FallbackKey", "fbVal")
        AssertEq(mock_fallback.set_calls, 1, "Mock RPC fallback: Set attempts bridge first")
        AssertEq(StateManager._data.Has("FallbackKey") ? StateManager._data["FallbackKey"] : "", "fbVal", "Mock RPC fallback: Set keeps value in memory")
        AssertTrue(!FileExist(dir_fallback . "\.state"), "Mock RPC fallback: zero .state file created")

        AssertEq(StateManager.Get("FallbackKey", "def"), "fbVal", "Mock RPC fallback: Get returns in-memory fallback")
        AssertEq(mock_fallback.get_calls, 1, "Mock RPC fallback: Get attempts bridge first")

        ; =====================================================================
        ; 2d. Throwing mock falls back to memory without crashing (zero .state)
        ; =====================================================================
        dir_throw := temp_root . "\throw"
        DirCreate(dir_throw)
        mock_throw := MockStateBridge()
        mock_throw.throw_get := true
        mock_throw.throw_set := true
        _ResetState(dir_throw)
        StateManager.AttachCoreBridge(mock_throw)

        StateManager.Set("ThrowKey", "throwVal")
        AssertEq(mock_throw.set_calls, 1, "Mock throw: Set attempts bridge and catches")
        AssertEq(StateManager._data.Has("ThrowKey") ? StateManager._data["ThrowKey"] : "", "throwVal", "Mock throw: Set keeps value in memory")
        AssertTrue(!FileExist(dir_throw . "\.state"), "Mock throw: zero .state file created")

        AssertEq(StateManager.Get("ThrowKey", "def"), "throwVal", "Mock throw: Get returns in-memory fallback")
        AssertEq(mock_throw.get_calls, 1, "Mock throw: Get attempts bridge and catches")
        StateManager.DetachCoreBridge()
        AssertTrue(!StateManager.HasCoreBridge(), "Mock throw: DetachCoreBridge clears bridge")

        ; =====================================================================
        ; 2e. AppSettings CoreBridge attachment, hydration & write delegation
        ; =====================================================================
        AppSettings.AttachCoreBridge("")
        AssertTrue(!AppSettings.HasCoreBridge(), "AppSettings: AttachCoreBridge('') clears bridge")
        AssertTrue(!AppSettings._CoreBridgeReady(), "AppSettings: _CoreBridgeReady() false without bridge")

        dir_app := temp_root . "\appsettings"
        DirCreate(dir_app)
        mock_cfg := MockConfigBridge()
        mock_cfg.config_data := Map(
            "schema_version", 2,
            "config_dir", dir_app,
            "default_config_dir", dir_app,
            "migrated_from_v3", false,
            "sync", Map(),
            "local", Map(
                "config_dir", dir_app,
                "startup", 1,
                "desktop_shortcut", 1,
                "everything_path", "D:\Local\Everything.exe",
                "b27_graphic_dir", "D:\Local\b27"
            ),
            "effective", Map(
                "schema_version", 2,
                "general", Map(
                    "debug", 1,
                    "empty_space_mode", 2,
                    "anti_sticky_delay", 300,
                    "enter_mode", 1,
                    "startup", 1,
                    "desktop_shortcut", 1,
                    "ExtraGeneral", "keep"
                ),
                "user_conf", Map("commands_file", "my_commands.json", "config_dir", dir_app),
                "General", Map("Theme", "sync_theme"),
                "Everything", Map("Enabled", 1, "Path", "", "Hotkey", "Alt+E"),
                "EdgeAdvisor", Map("angle_tol_deg", 7.5, "b27_graphic_dir", "Z:\foreign"),
                "WinWheel", Map("Enabled", 0),
                "Updater", Map("Enabled", 1, "Channel", "Preview"),
                "Actions", Map("States", Map("a", 1), "Disabled", ["b"]),
                "AutoIME", Map("AUTOCAD", "ACAD.exe")
            )
        )
        mock_cfg.commands_data := Map(
            "path", dir_app . "\my_commands.json",
            "commands", Map("CATPcfPartWkb", [Map("command", "CoreCmd", "hotkeys", ["F1"])])
        )

        AppSettings.DefaultConfigDir := dir_app
        AppSettings.AttachCoreBridge(mock_cfg)
        AssertTrue(AppSettings.HasCoreBridge(), "AppSettings: HasCoreBridge() true after attach")
        AssertTrue(AppSettings._CoreBridgeReady(), "AppSettings: _CoreBridgeReady() true for available mock")
        AppSettings.Init()

        AssertEq(AppSettings.ConfigDir, dir_app, "AppSettings.Init: ConfigDir from Core GetConfig")
        AssertEq(AppSettings.config_json_path, dir_app . "\config.json", "AppSettings.Init: config_json_path follows ConfigDir")
        AssertEq(AppSettings.ConfigFile, dir_app . "\config.json", "AppSettings.Init: ConfigFile follows ConfigDir")
        AssertEq(AppSettings.commands_json_path, dir_app . "\my_commands.json", "AppSettings.Init: commands path from Core GetCommands")
        AssertEq(AppSettings.CommandsFile, dir_app . "\my_commands.json", "AppSettings.Init: CommandsFile from Core GetCommands")
        AssertTrue(!AppSettings.config_obj.Has("general"), "Hydrate: raw general section dropped")
        AssertTrue(!AppSettings.config_obj.Has("user_conf"), "Hydrate: raw user_conf section dropped")
        AssertEq(AppSettings.config_obj["通用"]["DEBUG"], 1, "Hydrate: general.debug -> 通用.DEBUG")
        AssertEq(AppSettings.config_obj["通用"]["EmptySpaceMode"], 2, "Hydrate: general.empty_space_mode -> EmptySpaceMode")
        AssertEq(AppSettings.config_obj["通用"]["AntiStickyDelay"], 300, "Hydrate: general.anti_sticky_delay -> AntiStickyDelay")
        AssertEq(AppSettings.config_obj["通用"]["EnterMode"], 1, "Hydrate: general.enter_mode -> EnterMode")
        AssertEq(AppSettings.config_obj["通用"]["ExtraGeneral"], "keep", "Hydrate: extra general keys preserved")
        AssertEq(AppSettings.config_obj["UserConf"]["命令配置"], "my_commands.json", "Hydrate: user_conf.commands_file -> 命令配置")
        AssertEq(AppSettings.config_obj["UserConf"]["配置目录"], dir_app, "Hydrate: local.config_dir -> 配置目录")
        AssertEq(AppSettings.config_obj["General"]["Startup"], 1, "Hydrate: local.startup -> General.Startup")
        AssertEq(AppSettings.config_obj["General"]["DesktopShortcut"], 1, "Hydrate: local.desktop_shortcut -> General.DesktopShortcut")
        AssertEq(AppSettings.config_obj["General"]["Theme"], "sync_theme", "Hydrate: General sync keys preserved")
        AssertEq(AppSettings.config_obj["Everything"]["Path"], "D:\Local\Everything.exe", "Hydrate: local.everything_path -> Everything.Path")
        AssertEq(AppSettings.config_obj["Everything"]["Enabled"], 1, "Hydrate: Everything.Enabled preserved")
        AssertEq(AppSettings.config_obj["EdgeAdvisor"]["b27_graphic_dir"], "D:\Local\b27", "Hydrate: local.b27_graphic_dir overlay")
        AssertEq(AppSettings.EdgeAdvisor_B27GraphicDir, "D:\Local\b27", "Hydrate: EdgeAdvisor static loaded")
        AssertEq(AppSettings.DEBUG_I, 1, "Hydrate: DEBUG_I loaded")
        AssertEq(AppSettings.WinWheel_Enabled, false, "Hydrate: WinWheel_Enabled loaded from config")
        AssertTrue(AppSettings.commands_obj.Has("CATPcfPartWkb"), "AppSettings.Init: commands loaded from Core GetCommands")
        AssertTrue(!FileExist(dir_app . "\config.json"), "AppSettings.Init (bridge): zero config.json written")
        AssertTrue(!FileExist(dir_app . "\my_commands.json"), "AppSettings.Init (bridge): zero commands file written")

        ; SaveConfigPatch delegation: canonical sync/local mapping without disk dual-write
        mock_cfg.patch_calls := 0
        AppSettings.SaveConfigPatch("通用", Map("Debug", 1, "EmptySpaceMode", 3))
        AssertEq(mock_cfg.patch_calls, 1, "SaveConfigPatch(通用): PatchConfig called once")
        AssertEq(mock_cfg.last_sync["general"]["debug"], 1, "SaveConfigPatch(通用): sync.general.debug mapped")
        AssertEq(mock_cfg.last_sync["general"]["empty_space_mode"], 3, "SaveConfigPatch(通用): sync.general.empty_space_mode mapped")
        AssertEq(mock_cfg.last_local, "", "SaveConfigPatch(通用): local arg empty string")
        AssertEq(AppSettings.config_obj["通用"]["DEBUG"], 1, "SaveConfigPatch(通用): in-memory Debug normalized to DEBUG")
        AssertTrue(!FileExist(dir_app . "\config.json"), "SaveConfigPatch(通用): no config.json dual-write")

        AppSettings.SaveConfigPatch("General", Map("Startup", 1, "Theme", "dark"))
        AssertEq(mock_cfg.patch_calls, 2, "SaveConfigPatch(General): PatchConfig called")
        AssertEq(mock_cfg.last_local["startup"], 1, "SaveConfigPatch(General): local.startup mapped")
        AssertEq(mock_cfg.last_sync["General"]["Theme"], "dark", "SaveConfigPatch(General): sync.General extra key")

        AppSettings.SaveConfigPatch("Everything", Map("Path", "D:\New\Ev.exe", "Enabled", 1))
        AssertEq(mock_cfg.last_local["everything_path"], "D:\New\Ev.exe", "SaveConfigPatch(Everything): local.everything_path mapped")
        AssertEq(mock_cfg.last_sync["Everything"]["Enabled"], 1, "SaveConfigPatch(Everything): sync.Everything.Enabled mapped")

        AppSettings.SaveConfigPatch("EdgeAdvisor", Map("b27_graphic_dir", "D:\New\b27", "angle_tol_deg", 9.5))
        AssertEq(mock_cfg.last_local["b27_graphic_dir"], "D:\New\b27", "SaveConfigPatch(EdgeAdvisor): local.b27_graphic_dir mapped")
        AssertTrue(mock_cfg.last_sync["EdgeAdvisor"]["angle_tol_deg"] == 9.5, "SaveConfigPatch(EdgeAdvisor): sync.EdgeAdvisor field mapped")

        AppSettings.SaveConfigPatch("UserConf", Map("配置目录", "D:\SyncDir", "命令配置", "cmds2.json"))
        AssertEq(mock_cfg.last_local["config_dir"], "D:\SyncDir", "SaveConfigPatch(UserConf): local.config_dir mapped")
        AssertEq(mock_cfg.last_sync["user_conf"]["commands_file"], "cmds2.json", "SaveConfigPatch(UserConf): sync.user_conf.commands_file mapped")

        ; replace_section for Actions and WindowRules passes 3rd arg
        AppSettings.Actions_States := Map("a", 1, "b", 0)
        AppSettings.Actions_Disabled := ["b"]
        AppSettings.SaveActionStates()
        AssertEq(mock_cfg.patch_calls, 6, "SaveActionStates: delegated to PatchConfig")
        AssertTrue(Type(mock_cfg.last_replace) == "Array" && mock_cfg.last_replace.Length == 1 && mock_cfg.last_replace[1] == "Actions", "SaveActionStates: replace_sections == ['Actions']")
        AssertEq(mock_cfg.last_sync["Actions"]["States"]["a"], 1, "SaveActionStates: sync.Actions payload")

        AppSettings.SaveConfigPatch("WindowRules", [Map("id", "r1", "label", "L1")], true)
        AssertEq(mock_cfg.patch_calls, 7, "SaveConfigPatch(WindowRules, replace): PatchConfig called")
        AssertTrue(Type(mock_cfg.last_replace) == "Array" && mock_cfg.last_replace.Length == 1 && mock_cfg.last_replace[1] == "WindowRules", "SaveConfigPatch(WindowRules): replace_sections == ['WindowRules']")
        AssertTrue(mock_cfg.last_sync.Has("WindowRules") && mock_cfg.last_sync["WindowRules"].Length == 1, "SaveConfigPatch(WindowRules): sync.WindowRules array forwarded")

        AppSettings.SaveEdgeAdvisorConfig(Map("angle_tol_deg", 11.0, "b27_graphic_dir", "D:\EA\b27"))
        AssertEq(mock_cfg.last_local["b27_graphic_dir"], "D:\EA\b27", "SaveEdgeAdvisorConfig: b27 local mapped")
        AssertTrue(mock_cfg.last_sync["EdgeAdvisor"]["angle_tol_deg"] == 11.0, "SaveEdgeAdvisorConfig: angle sync mapped")

        AppSettings.SaveUpdaterConfig("Channel", "Preview")
        AssertEq(mock_cfg.last_sync["Updater"]["Channel"], "Preview", "SaveUpdaterConfig: sync.Updater.Channel mapped")

        FeatureMatcher.learned_vectors := [FeatureMatcher._BuildVectorRecord(Map("id", "w1", "label", "CATIA", "exe", "CNEXT.exe", "class_raw", "CATIA", "title_raw", "CATIA V5"))]
        FeatureMatcher.SaveToConfig()
        AssertTrue(Type(mock_cfg.last_replace) == "Array" && mock_cfg.last_replace.Length == 1 && mock_cfg.last_replace[1] == "WindowRules", "FeatureMatcher.SaveToConfig: replace_sections == ['WindowRules']")
        AssertTrue(mock_cfg.last_sync.Has("WindowRules") && mock_cfg.last_sync["WindowRules"].Length == 1, "FeatureMatcher.SaveToConfig: WindowRules forwarded")

        ; FlushCommands delegation without local file write
        AppSettings.commands_obj := Map("CATPcfPartWkb", [Map("command", "CoreCmd2", "hotkeys", ["F2"])])
        AssertEq(AppSettings.FlushCommands(), true, "FlushCommands (bridge): returns true")
        AssertEq(mock_cfg.save_commands_calls, 1, "FlushCommands (bridge): SaveCommands called once")
        AssertTrue(mock_cfg.last_saved_commands.Has("CATPcfPartWkb"), "FlushCommands (bridge): commands_obj forwarded")
        AssertTrue(!FileExist(dir_app . "\my_commands.json"), "FlushCommands (bridge): zero commands file dual-write")
        AssertTrue(!FileExist(dir_app . "\config.json"), "AppSettings (bridge): zero config.json written by saves")

        ; FlushConfig stays no-op on disk; FlushPendingConfig executes callbacks while live
        AppSettings.FlushConfig()
        AssertTrue(!FileExist(dir_app . "\config.json"), "FlushConfig (bridge): no direct config.json write")
        flush_probe := FlushProbe()
        AppSettings.RegisterPendingFlush("f9_pending_flush", ObjBindMethod(flush_probe, "Mark"))
        AppSettings.FlushPendingConfig()
        AssertEq(flush_probe.called, 1, "FlushPendingConfig (bridge): registered callback executed while live")
        AppSettings.UnregisterPendingFlush("f9_pending_flush")

        ; F3: SaveConfigPatch rolls back config_obj and throws when live PatchConfig fails
        mock_cfg.patch_fail := true
        prev_debug := AppSettings.config_obj["通用"]["DEBUG"]
        SaveConfigPatchThrew := false
        try {
            AppSettings.SaveConfigPatch("通用", Map("Debug", 0))
        } catch Error as patch_err {
            SaveConfigPatchThrew := true
        }
        AssertTrue(SaveConfigPatchThrew, "SaveConfigPatch (patch fail): throws when live PatchConfig fails")
        AssertEq(AppSettings.config_obj["通用"]["DEBUG"], prev_debug, "SaveConfigPatch (patch fail): rolls back existing section")
        AssertTrue(!AppSettings.config_obj.Has("F9Missing"), "SaveConfigPatch (patch fail): pre-condition new section absent")
        SaveConfigPatchThrew := false
        try {
            AppSettings.SaveConfigPatch("F9Missing", Map("X", 1))
        } catch Error as patch_err {
            SaveConfigPatchThrew := true
        }
        AssertTrue(SaveConfigPatchThrew, "SaveConfigPatch (new section, patch fail): throws")
        AssertTrue(!AppSettings.config_obj.Has("F9Missing"), "SaveConfigPatch (patch fail): deletes newly added section")
        AssertTrue(!FileExist(dir_app . "\config.json"), "SaveConfigPatch (patch fail): no disk fallback write")
        mock_cfg.patch_fail := false

        ; F5: FlushCommands throws and skips local write when live SaveCommands fails
        mock_cfg.save_commands_fail := true
        FlushCommandsThrew := false
        try {
            AppSettings.FlushCommands()
        } catch Error as cmd_flush_err {
            FlushCommandsThrew := true
        }
        AssertTrue(FlushCommandsThrew, "FlushCommands (save fail): throws when live SaveCommands fails")
        AssertTrue(!FileExist(dir_app . "\my_commands.json"), "FlushCommands (save fail): no local commands file write")
        mock_cfg.save_commands_fail := false

        ; F1: SaveConfigDir routes load mode through CoreBridge PatchConfig
        dir_switch_load := temp_root . "\switch_load"
        DirCreate(dir_switch_load)
        patch_before := mock_cfg.patch_calls
        AssertEq(AppSettings.SaveConfigDir(dir_switch_load, "load"), true, "SaveConfigDir(load, bridge): returns true")
        AssertEq(mock_cfg.patch_calls, patch_before + 1, "SaveConfigDir(load, bridge): PatchConfig called once")
        AssertEq(mock_cfg.last_sync, "", "SaveConfigDir(load, bridge): sync arg empty in load mode")
        AssertTrue(Type(mock_cfg.last_local) == "Map" && mock_cfg.last_local.Has("config_dir") && mock_cfg.last_local["config_dir"] == dir_switch_load, "SaveConfigDir(load, bridge): local config_dir forwarded")
        AssertTrue(!FileExist(dir_app . "\config.json"), "SaveConfigDir(load, bridge): zero default config.json write")
        AssertTrue(!FileExist(dir_switch_load . "\config.json"), "SaveConfigDir(load, bridge): zero target config.json write")

        ; F1: SaveConfigDir routes migrate mode through CoreBridge PatchConfig + SaveCommands
        dir_switch_migrate := temp_root . "\switch_migrate"
        DirCreate(dir_switch_migrate)
        switch_cmd_file := AppSettings.GetCommandsFilename()
        patch_before := mock_cfg.patch_calls
        save_cmd_before := mock_cfg.save_commands_calls
        AssertEq(AppSettings.SaveConfigDir(dir_switch_migrate, "migrate"), true, "SaveConfigDir(migrate, bridge): returns true")
        AssertEq(mock_cfg.patch_calls, patch_before + 1, "SaveConfigDir(migrate, bridge): PatchConfig called once")
        AssertTrue(Type(mock_cfg.last_sync) == "Map" && mock_cfg.last_sync.Has("general"), "SaveConfigDir(migrate, bridge): sync bundle includes general")
        AssertTrue(mock_cfg.last_sync.Has("user_conf"), "SaveConfigDir(migrate, bridge): sync bundle includes user_conf")
        AssertTrue(Type(mock_cfg.last_replace) == "Array" && mock_cfg.last_replace.Length > 0, "SaveConfigDir(migrate, bridge): replace sections provided")
        AssertTrue(Type(mock_cfg.last_local) == "Map" && mock_cfg.last_local.Has("config_dir") && mock_cfg.last_local["config_dir"] == dir_switch_migrate, "SaveConfigDir(migrate, bridge): local config_dir forwarded")
        AssertEq(mock_cfg.save_commands_calls, save_cmd_before + 1, "SaveConfigDir(migrate, bridge): SaveCommands called once")
        AssertTrue(!FileExist(dir_app . "\config.json"), "SaveConfigDir(migrate, bridge): zero default config.json write")
        AssertTrue(!FileExist(dir_switch_migrate . "\config.json"), "SaveConfigDir(migrate, bridge): zero target config.json write")
        AssertTrue(!FileExist(dir_switch_migrate . "\" switch_cmd_file), "SaveConfigDir(migrate, bridge): zero target commands write")

        ; F2: ImportConfig validates then routes sync config + commands through CoreBridge
        import_src_dir := temp_root . "\import_src"
        DirCreate(import_src_dir)
        import_cmd_file := AppSettings.GetCommandsFilename()
        import_src_cfg := Map(
            "通用", Map("DEBUG", 0, "EmptySpaceMode", 4),
            "UserConf", Map("命令配置", import_cmd_file, "配置目录", "D:\Ignored\LocalDir"),
            "General", Map("Startup", 1, "Theme", "imported_theme"),
            "Actions", Map("States", Map("x", 1), "Disabled", [])
        )
        import_src_cmds := Map("CATPcfPartWkb", [Map("command", "ImportedCmd", "hotkeys", ["F9"])])
        FileAppend(JSON.stringify(import_src_cfg), import_src_dir . "\config.json", "UTF-8")
        FileAppend(JSON.stringify(import_src_cmds), import_src_dir . "\" import_cmd_file, "UTF-8")
        patch_before := mock_cfg.patch_calls
        save_cmd_before := mock_cfg.save_commands_calls
        import_res := AppSettings.ImportConfig(import_src_dir)
        AssertEq(import_res.ok, true, "ImportConfig (bridge): returns ok")
        AssertEq(import_res.imported_config, true, "ImportConfig (bridge): imported_config true")
        AssertEq(import_res.imported_commands, true, "ImportConfig (bridge): imported_commands true")
        AssertEq(import_res.commands_file, import_cmd_file, "ImportConfig (bridge): commands_file preserved")
        AssertEq(mock_cfg.patch_calls, patch_before + 1, "ImportConfig (bridge): PatchConfig called once")
        AssertEq(mock_cfg.last_local, "", "ImportConfig (bridge): local arg empty string")
        AssertTrue(Type(mock_cfg.last_replace) == "Array" && mock_cfg.last_replace.Length >= 4, "ImportConfig (bridge): replace sections provided")
        AssertEq(mock_cfg.last_sync["general"]["debug"], 0, "ImportConfig (bridge): general.debug imported")
        AssertEq(mock_cfg.last_sync["general"]["empty_space_mode"], 4, "ImportConfig (bridge): general.empty_space_mode imported")
        AssertEq(mock_cfg.last_sync["user_conf"]["commands_file"], import_cmd_file, "ImportConfig (bridge): user_conf.commands_file imported")
        AssertEq(mock_cfg.last_sync["General"]["Theme"], "imported_theme", "ImportConfig (bridge): General.Theme imported")
        AssertEq(mock_cfg.last_sync["Actions"]["States"]["x"], 1, "ImportConfig (bridge): Actions.States imported")
        AssertEq(mock_cfg.save_commands_calls, save_cmd_before + 1, "ImportConfig (bridge): SaveCommands called once")
        AssertTrue(mock_cfg.last_saved_commands.Has("CATPcfPartWkb"), "ImportConfig (bridge): imported commands forwarded")
        AssertTrue(!FileExist(dir_app . "\config.json"), "ImportConfig (bridge): no direct config.json write")
        AssertTrue(!FileExist(dir_app . "\my_commands.json"), "ImportConfig (bridge): no direct commands write")

        ; F7: Init auto-detaches when GetConfig fails and falls back to offline config
        mock_cfg.get_config_fail := true
        AppSettings.Init()
        AssertEq(AppSettings.HasCoreBridge(), false, "Init (GetConfig fail): auto-detaches CoreBridge")
        AssertTrue(!AppSettings._CoreBridgeReady(), "Init (GetConfig fail): _CoreBridgeReady() false after detach")
        AssertTrue(FileExist(dir_app . "\config.json"), "Init (GetConfig fail): offline config.json exists")
        AssertTrue(Type(AppSettings.config_obj) == "Map" && AppSettings.config_obj.Has("通用"), "Init (GetConfig fail): offline config loaded cleanly")
        mock_cfg.get_config_fail := false

        AppSettings.DetachCoreBridge()
        AssertTrue(!AppSettings.HasCoreBridge(), "AppSettings: DetachCoreBridge clears bridge")
        AssertTrue(!AppSettings._CoreBridgeReady(), "AppSettings: _CoreBridgeReady() false after detach")

        ; =====================================================================
        ; 3. Live isolated uclc-core.exe E2E
        ; =====================================================================
        StateManager.AttachCoreBridge("")
        exe_path := UclcRpcClient.ResolveDefaultExePath()
        require_live := (EnvGet("UCLC_REQUIRE_LIVE_CORE") == "1")
        if (!FileExist(exe_path)) {
            if (require_live) {
                AssertTrue(false, "UCLC_REQUIRE_LIVE_CORE=1 but bin\uclc-core.exe not found at '" . exe_path . "'")
                return
            }
            FileAppend("[SKIP] bin\uclc-core.exe not found at '" . exe_path . "'; skipping live StateManager bridge tests`n", "*", "UTF-8")
            return
        }

        dir_live := temp_root . "\live"
        DirCreate(dir_live)
        unique_pipe := "uclc-state-bridge-" . DllCall("GetCurrentProcessId", "UInt") . "-" . A_TickCount
        bridge := ""
        try {
            bridge := UclcCoreBridge({ exe_path: exe_path, pipe_name: unique_pipe, config_dir: dir_live })
            AssertEq(bridge.Start(), true, "Live StateManager: UclcCoreBridge.Start() launches core")
            AssertTrue(bridge.IsAvailable(), "Live StateManager: bridge.IsAvailable() is true")

            _ResetState(dir_live)
            StateManager.AttachCoreBridge(bridge)
            AssertTrue(StateManager._HasLiveCoreBridge(), "Live StateManager: _HasLiveCoreBridge() is true")

            StateManager.Set("LastCheckTime", "20261229162000")
            StateManager.Set("AvailableUpdateVersion", "v9.9.9")
            StateManager.Set("LatestIsPreview", "1")
            AssertEq(StateManager.Get("LastCheckTime", ""), "20261229162000", "Live StateManager: LastCheckTime round-trips")
            AssertEq(StateManager.Get("AvailableUpdateVersion", ""), "v9.9.9", "Live StateManager: AvailableUpdateVersion round-trips")
            AssertEq(StateManager.Get("LatestIsPreview", "0"), "1", "Live StateManager: LatestIsPreview round-trips")

            StateManager.Set("AvailableUpdateVersion", "")
            AssertEq(StateManager.Get("AvailableUpdateVersion", "NONE"), "NONE", "Live StateManager: deleted key returns default")
            AssertEq(StateManager.Get("LastCheckTime", ""), "20261229162000", "Live StateManager: other keys preserved after delete")

            AssertTrue(!FileExist(dir_live . "\.state"), "Live StateManager: zero .state file created")
            AssertTrue(FileExist(dir_live . "\local.json") != "", "Live StateManager: local.json exists")

            local_disk := JSON.parse(FileRead(dir_live . "\local.json", "UTF-8"))
            AssertTrue(local_disk is Map && local_disk.Has("updater_state") && local_disk["updater_state"] is Map, "Live StateManager: local.json has updater_state Map")
            if (local_disk is Map && local_disk.Has("updater_state") && local_disk["updater_state"] is Map) {
                updater_state := local_disk["updater_state"]
                AssertEq(updater_state.Has("LastCheckTime") ? updater_state["LastCheckTime"] : "", "20261229162000", "Live StateManager: local.json updater_state persists LastCheckTime")
                AssertTrue(!updater_state.Has("AvailableUpdateVersion"), "Live StateManager: local.json updater_state removed AvailableUpdateVersion")
                AssertEq(updater_state.Has("LatestIsPreview") ? updater_state["LatestIsPreview"] : "", "1", "Live StateManager: local.json updater_state persists LatestIsPreview")
            }
        } finally {
            StateManager.AttachCoreBridge("")
            if (IsObject(bridge)) {
                try {
                    bridge.Shutdown()
                } catch Error as cleanup_err {
                    FileAppend("[WARN] Live StateManager cleanup Shutdown() error: " . cleanup_err.Message . "`n", "*", "UTF-8")
                }
            }
        }
    } finally {
        StateManager._core_bridge := orig_bridge
        AppSettings.DefaultConfigDir := orig_default_config_dir
        StateManager._initialized := orig_initialized
        StateManager._data := orig_data

        AppSettings._core_bridge := orig_as_bridge
        AppSettings.ConfigDir := orig_as_config_dir
        AppSettings.ConfigFile := orig_as_config_file
        AppSettings.CommandsFile := orig_as_commands_file
        AppSettings.config_json_path := orig_as_cfg_path
        AppSettings.commands_json_path := orig_as_cmd_path
        AppSettings.config_obj := orig_as_config_obj
        AppSettings.commands_obj := orig_as_commands_obj
        AppSettings.alias_obj := orig_as_alias_obj
        AppSettings.hotkey_obj := orig_as_hotkey_obj
        AppSettings.WinWheel_Enabled := orig_as_winwheel

        if DirExist(temp_root) {
            try {
                DirDelete(temp_root, true)
            } catch Error as dir_cleanup_err {
                FileAppend("[WARN] StateManager bridge cleanup DirDelete() error: " . dir_cleanup_err.Message . "`n", "*", "UTF-8")
            }
        }
    }
}

class FlushProbe {
    called := 0

    Mark() {
        this.called += 1
    }
}

class MockStateBridge {
    available := true
    fallback_mode := false
    throw_get := false
    throw_set := false
    get_calls := 0
    set_calls := 0
    store := ""

    __New() {
        this.store := Map()
    }

    IsAvailable() {
        return this.available
    }

    GetUpdaterState(key, default_val := "") {
        this.get_calls += 1
        if (this.throw_get)
            throw Error("mock GetUpdaterState failure")
        if (this.fallback_mode)
            return { ok: false, fallback: true, value: default_val, error: "mock fallback" }
        key_str := String(key)
        val := (this.store.Has(key_str) && String(this.store[key_str]) != "") ? this.store[key_str] : default_val
        return { ok: true, fallback: false, value: val, error: "" }
    }

    SetUpdaterState(key, value := "") {
        this.set_calls += 1
        if (this.throw_set)
            throw Error("mock SetUpdaterState failure")
        if (this.fallback_mode)
            return { ok: false, fallback: true, error: "mock fallback" }
        key_str := String(key)
        val_str := String(value)
        if (val_str == "") {
            if (this.store.Has(key_str))
                this.store.Delete(key_str)
        } else {
            this.store[key_str] := val_str
        }
        return { ok: true, fallback: false, error: "" }
    }
}

class MockConfigBridge {
    available := true
    fallback_mode := false
    get_config_fail := false
    patch_fail := false
    save_commands_fail := false
    config_data := ""
    commands_data := ""
    patch_calls := 0
    save_commands_calls := 0
    last_sync := ""
    last_local := ""
    last_replace := ""
    last_saved_commands := ""

    __New() {
        this.config_data := Map()
        this.commands_data := Map("path", "", "commands", Map())
    }

    IsAvailable() {
        return this.available
    }

    GetConfig() {
        if (!this.available || this.fallback_mode || this.get_config_fail)
            return { ok: false, fallback: true, data: "", error: "mock fallback" }
        return { ok: true, fallback: false, data: this.config_data, error: "" }
    }

    PatchConfig(sync_patch := "", local_patch := "", replace_sections := "") {
        this.patch_calls += 1
        this.last_sync := sync_patch
        this.last_local := local_patch
        this.last_replace := replace_sections
        if (this.patch_fail)
            return { ok: false, fallback: true, data: "", error: "core down" }
        if (!this.available || this.fallback_mode)
            return { ok: false, fallback: true, data: "", error: "mock fallback" }
        return { ok: true, fallback: false, data: Map(), error: "" }
    }

    GetCommands() {
        if (!this.available || this.fallback_mode)
            return { ok: false, fallback: true, data: "", error: "mock fallback" }
        return { ok: true, fallback: false, data: this.commands_data, error: "" }
    }

    SaveCommands(commands_map) {
        this.save_commands_calls += 1
        this.last_saved_commands := commands_map
        if (this.save_commands_fail)
            return { ok: false, fallback: true, data: "", error: "core down" }
        if (!this.available || this.fallback_mode)
            return { ok: false, fallback: true, data: "", error: "mock fallback" }
        return { ok: true, fallback: false, data: Map(), error: "" }
    }
}
