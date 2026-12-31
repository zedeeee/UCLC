#Requires AutoHotkey v2.0
#SingleInstance Force

#Include ..\..\Lib\UCLC_Trace.ahk
#Include ..\..\Lib\CATIA_Connector.ahk
#Include ..\..\Lib\UCLC_Core.ahk

; Offline unit tests for PR 1 core settings persistence hardening.
; Zero GUI / MsgBox / CATIA / real AppData dependency. Exit code: 0 = pass, 1 = fail.

OnError(_TestOnError)

failures := []
total := 0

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

AssertNear(actual, expected, tol, msg) {
    global failures, total
    total += 1
    if (Abs(Number(actual) - Number(expected)) > tol)
        failures.Push(Format("FAIL: {} (expected={}, actual={}, tol={})", msg, expected, actual, tol))
}

_TestOnError(err, mode) {
    msg := "ERROR: "
    try msg .= String(err.Message)
    FileAppend(msg . "`n", "*")
    ExitApp(1)
    return 1
}

_ReadBytes(path, count := 3) {
    bytes := []
    f := FileOpen(path, "r")
    try {
        buf := Buffer(count, 0)
        n := f.RawRead(buf, count)
        Loop n
            bytes.Push(NumGet(buf, A_Index - 1, "UChar"))
    } finally {
        f.Close()
    }
    return bytes
}

_HasNoBom(path) {
    b := _ReadBytes(path, 3)
    if (b.Length >= 3 && b[1] == 0xEF && b[2] == 0xBB && b[3] == 0xBF)
        return false
    return true
}

_WriteText(path, text) {
    SplitPath(path, , &parent)
    if (parent != "" && !DirExist(parent))
        DirCreate(parent)
    f := FileOpen(path, "w", "UTF-8-RAW")
    try {
        f.Write(text)
    } finally {
        f.Close()
    }
}

_SetupIsolatedDir(root, name) {
    dir := root "\" name
    if DirExist(dir)
        DirDelete(dir, true)
    DirCreate(dir)
    AppSettings.DefaultConfigDir := dir
    AppSettings.ConfigDir := dir
    AppSettings.config_json_path := dir "\config.json"
    AppSettings.commands_json_path := dir "\commands.json"
    AppSettings.config_obj := Map()
    AppSettings.commands_obj := Map()
    AppSettings.alias_obj := Map()
    AppSettings.hotkey_obj := Map()
    AppSettings.workbench_list := Map()
    AppSettings.hud_index := []
    AppSettings.Actions_States := Map()
    AppSettings.Actions_Disabled := []
    AppSettings.DEBUG_I := 0
    AppSettings._pending_flushes := Map()
    StateManager._initialized := false
    StateManager._data := Map()
    return dir
}

class _MockConfigBridge {
    static available := true
    static calls := []
    static result := { ok: true }
    IsAvailable() {
        return _MockConfigBridge.available
    }
    PatchConfig(sync_map, local_map, replace_sections := "") {
        _MockConfigBridge.calls.Push({ sync: sync_map, local: local_map, replace: replace_sections })
        return _MockConfigBridge.result
    }
}

temp_root := A_Temp "\uclc_test_persistence_" DllCall("GetCurrentProcessId") "_" A_TickCount

try {
    ; -------------------------------------------------------------------------
    ; 1. _atomic_write: parent dir creation, UTF-8 no BOM, .bak, empty path
    ; -------------------------------------------------------------------------
    dir_atomic := _SetupIsolatedDir(temp_root, "atomic")
    p_nested := dir_atomic "\nested\deep\data.txt"
    content_v1 := "{`"text`":`"中文测试`"}"
    content_v2 := "{`"text`":`"v2`"}"
    write_ok := AppSettings._atomic_write(p_nested, content_v1)
    AssertEq(write_ok, true, "_atomic_write returns true")
    AssertTrue(DirExist(dir_atomic "\nested\deep"), "_atomic_write creates missing parent dir")
    AssertTrue(FileExist(p_nested), "_atomic_write creates target file")
    AssertTrue(_HasNoBom(p_nested), "_atomic_write writes UTF-8 without BOM")
    raw3 := _ReadBytes(p_nested, 3)
    AssertTrue(raw3.Length == 3 && !(raw3[1] == 0xEF && raw3[2] == 0xBB && raw3[3] == 0xBF), "_atomic_write raw first bytes are not EF BB BF")
    AssertEq(FileRead(p_nested, "UTF-8"), content_v1, "_atomic_write content readable as UTF-8")
    AssertTrue(!FileExist(p_nested ".tmp"), "_atomic_write leaves no .tmp file")
    AssertTrue(!FileExist(p_nested ".bak"), "_atomic_write does not create .bak for new file")

    AppSettings._atomic_write(p_nested, content_v2)
    AssertTrue(FileExist(p_nested ".bak"), "_atomic_write creates .bak on overwrite")
    AssertEq(FileRead(p_nested, "UTF-8"), content_v2, "_atomic_write overwrites existing content")
    AssertEq(FileRead(p_nested ".bak", "UTF-8"), content_v1, "_atomic_write .bak keeps previous content")
    AssertTrue(_HasNoBom(p_nested ".bak"), "_atomic_write .bak also has no BOM")
    AssertTrue(!FileExist(p_nested ".tmp"), "_atomic_write leaves no .tmp after overwrite")

    empty_threw := false
    try {
        AppSettings._atomic_write("", "x")
    } catch Error as err {
        empty_threw := true
    }
    AssertTrue(empty_threw, "_atomic_write rejects empty filepath with Error")

    ; -------------------------------------------------------------------------
    ; 2. NormalizeDirPath / PathsEqual
    ; -------------------------------------------------------------------------
    dir_norm := _SetupIsolatedDir(temp_root, "norm")
    norm_trailing := AppSettings.NormalizeDirPath("  " dir_norm "\sub\  ")
    AssertTrue(StrCompare(norm_trailing, dir_norm "\sub", false) == 0, "NormalizeDirPath trims and strips trailing backslash")
    norm_slashes := AppSettings.NormalizeDirPath(StrReplace(dir_norm "\sub", "\", "/"))
    AssertTrue(StrCompare(norm_slashes, dir_norm "\sub", false) == 0, "NormalizeDirPath converts forward slashes to backslashes")
    AssertEq(AppSettings.NormalizeDirPath("C:\"), "C:\", "NormalizeDirPath preserves drive root")
    AssertEq(AppSettings.NormalizeDirPath("   "), "", "NormalizeDirPath returns empty for blank input")
    AssertTrue(AppSettings.PathsEqual(dir_norm "\Sub\", StrUpper(dir_norm) "\sub"), "PathsEqual is case-insensitive and ignores trailing slash")
    AssertTrue(!AppSettings.PathsEqual(dir_norm "\a", dir_norm "\b"), "PathsEqual distinguishes different paths")

    ; -------------------------------------------------------------------------
    ; 3. ToBoolInt with Integer / Float / String
    ; -------------------------------------------------------------------------
    AssertEq(AppSettings.ToBoolInt(1), 1, "ToBoolInt Integer 1")
    AssertEq(AppSettings.ToBoolInt(0), 0, "ToBoolInt Integer 0")
    AssertEq(AppSettings.ToBoolInt(42), 1, "ToBoolInt Integer non-zero")
    AssertEq(AppSettings.ToBoolInt(0.0), 0, "ToBoolInt Float 0.0")
    AssertEq(AppSettings.ToBoolInt(1.5), 1, "ToBoolInt Float non-zero")
    AssertEq(AppSettings.ToBoolInt("0"), 0, "ToBoolInt string '0'")
    AssertEq(AppSettings.ToBoolInt("1"), 1, "ToBoolInt string '1'")
    AssertEq(AppSettings.ToBoolInt("true"), 1, "ToBoolInt string 'true'")
    AssertEq(AppSettings.ToBoolInt("TRUE"), 1, "ToBoolInt string 'TRUE'")
    AssertEq(AppSettings.ToBoolInt("false"), 0, "ToBoolInt string 'false'")
    AssertEq(AppSettings.ToBoolInt("yes"), 1, "ToBoolInt string 'yes'")
    AssertEq(AppSettings.ToBoolInt("no"), 0, "ToBoolInt string 'no'")
    AssertEq(AppSettings.ToBoolInt(" 2 "), 1, "ToBoolInt numeric string ' 2 '")
    AssertEq(AppSettings.ToBoolInt(""), 0, "ToBoolInt empty string fallback 0")
    AssertEq(AppSettings.ToBoolInt("", 1), 1, "ToBoolInt empty string fallback 1")
    AssertEq(AppSettings.ToBoolInt("garbage", 1), 1, "ToBoolInt garbage fallback 1")
    AssertEq(AppSettings.ToBoolInt("garbage"), 0, "ToBoolInt garbage fallback 0")
    AssertEq(Type(AppSettings.ToBoolInt("yes")), "Integer", "ToBoolInt returns Integer")

    ; -------------------------------------------------------------------------
    ; 4. GetEdgeAdvisorLimits & NormalizeEdgeAdvisorConfig
    ; -------------------------------------------------------------------------
    lim := AppSettings.GetEdgeAdvisorLimits()
    AssertEq(lim.Count, 9, "GetEdgeAdvisorLimits exposes 9 numeric parameters")
    AssertNear(lim["angle_tol_deg"]["min"], 0.0, 0.000001, "limit angle_tol_deg min")
    AssertNear(lim["angle_tol_deg"]["max"], 89.0, 0.000001, "limit angle_tol_deg max")
    AssertNear(lim["angle_tol_deg"]["default"], 5.0, 0.000001, "limit angle_tol_deg default")
    AssertNear(lim["len_tol_mm"]["min"], -1.0, 0.000001, "limit len_tol_mm min")
    AssertNear(lim["len_tol_mm"]["max"], 1000.0, 0.000001, "limit len_tol_mm max")
    AssertNear(lim["len_tol_mm"]["default"], 0.1, 0.000001, "limit len_tol_mm default")
    AssertNear(lim["sharp_angle_tol_deg"]["min"], 0.5, 0.000001, "limit sharp_angle_tol_deg min")
    AssertNear(lim["sharp_angle_tol_deg"]["max"], 89.0, 0.000001, "limit sharp_angle_tol_deg max")
    AssertNear(lim["sharp_angle_tol_deg"]["default"], 5.0, 0.000001, "limit sharp_angle_tol_deg default")
    AssertNear(lim["strict_dir_tol_deg"]["min"], 0.01, 0.000001, "limit strict_dir_tol_deg min")
    AssertNear(lim["strict_dir_tol_deg"]["max"], 10.0, 0.000001, "limit strict_dir_tol_deg max")
    AssertNear(lim["strict_dir_tol_deg"]["default"], 0.1, 0.000001, "limit strict_dir_tol_deg default")
    AssertNear(lim["strict_len_tol_mm"]["min"], 0.001, 0.000001, "limit strict_len_tol_mm min")
    AssertNear(lim["strict_len_tol_mm"]["max"], 10.0, 0.000001, "limit strict_len_tol_mm max")
    AssertNear(lim["strict_len_tol_mm"]["default"], 0.01, 0.000001, "limit strict_len_tol_mm default")
    AssertEq(lim["debounce_ms"]["min"], 50, "limit debounce_ms min")
    AssertEq(lim["debounce_ms"]["max"], 2000, "limit debounce_ms max")
    AssertEq(lim["debounce_ms"]["default"], 200, "limit debounce_ms default")
    AssertEq(lim["poll_ms"]["min"], 100, "limit poll_ms min")
    AssertEq(lim["poll_ms"]["max"], 2000, "limit poll_ms max")
    AssertEq(lim["poll_ms"]["default"], 200, "limit poll_ms default")
    AssertEq(lim["max_edges"]["min"], 50, "limit max_edges min")
    AssertEq(lim["max_edges"]["max"], 10000, "limit max_edges max")
    AssertEq(lim["max_edges"]["default"], 2500, "limit max_edges default")
    AssertEq(lim["max_ms"]["min"], 200, "limit max_ms min")
    AssertEq(lim["max_ms"]["max"], 20000, "limit max_ms max")
    AssertEq(lim["max_ms"]["default"], 3500, "limit max_ms default")

    n_hi := AppSettings.NormalizeEdgeAdvisorConfig(Map(
        "angle_tol_deg", 999,
        "len_tol_mm", 99999,
        "sharp_angle_tol_deg", 999,
        "strict_dir_tol_deg", 999,
        "strict_len_tol_mm", 999,
        "debounce_ms", 99999,
        "poll_ms", 99999,
        "max_edges", 99999,
        "max_ms", 99999,
        "keep_unknown_sharp", 1,
        "allow_dialog_mode", 0
    ))
    AssertNear(n_hi.angle_tol_deg, 89.0, 0.000001, "normalize angle_tol_deg clamps high")
    AssertNear(n_hi.len_tol_mm, 1000.0, 0.000001, "normalize len_tol_mm clamps high")
    AssertNear(n_hi.sharp_angle_tol_deg, 89.0, 0.000001, "normalize sharp_angle_tol_deg clamps high")
    AssertNear(n_hi.strict_dir_tol_deg, 10.0, 0.000001, "normalize strict_dir_tol_deg clamps high")
    AssertNear(n_hi.strict_len_tol_mm, 10.0, 0.000001, "normalize strict_len_tol_mm clamps high")
    AssertEq(n_hi.debounce_ms, 2000, "normalize debounce_ms clamps high")
    AssertEq(n_hi.poll_ms, 2000, "normalize poll_ms clamps high")
    AssertEq(n_hi.max_edges, 10000, "normalize max_edges allows up to 10000")
    AssertEq(n_hi.max_ms, 20000, "normalize max_ms allows up to 20000")
    AssertEq(n_hi.keep_unknown_sharp, true, "normalize keep_unknown_sharp true")
    AssertEq(n_hi.allow_dialog_mode, false, "normalize allow_dialog_mode false")

    n_lo := AppSettings.NormalizeEdgeAdvisorConfig(Map(
        "angle_tol_deg", -5,
        "len_tol_mm", -0.01,
        "sharp_angle_tol_deg", 0.01,
        "strict_dir_tol_deg", 0.0001,
        "strict_len_tol_mm", 0.00001,
        "debounce_ms", 1,
        "poll_ms", 1,
        "max_edges", 1,
        "max_ms", 1
    ))
    AssertNear(n_lo.angle_tol_deg, 0.0, 0.000001, "normalize angle_tol_deg clamps low")
    AssertNear(n_lo.len_tol_mm, -1.0, 0.000001, "normalize len_tol_mm < 0 -> -1.0")
    AssertNear(n_lo.sharp_angle_tol_deg, 0.5, 0.000001, "normalize sharp_angle_tol_deg clamps low")
    AssertNear(n_lo.strict_dir_tol_deg, 0.01, 0.000001, "normalize strict_dir_tol_deg clamps low")
    AssertNear(n_lo.strict_len_tol_mm, 0.001, 0.000001, "normalize strict_len_tol_mm clamps low")
    AssertEq(n_lo.debounce_ms, 50, "normalize debounce_ms clamps low")
    AssertEq(n_lo.poll_ms, 100, "normalize poll_ms clamps low")
    AssertEq(n_lo.max_edges, 50, "normalize max_edges clamps low")
    AssertEq(n_lo.max_ms, 200, "normalize max_ms clamps low")
    AssertEq(n_lo.keep_unknown_sharp, true, "normalize keep_unknown_sharp defaults true")
    AssertEq(n_lo.allow_dialog_mode, false, "normalize allow_dialog_mode defaults false")

    n_bad := AppSettings.NormalizeEdgeAdvisorConfig(Map(
        "angle_tol_deg", "abc",
        "len_tol_mm", "",
        "debounce_ms", "bad",
        "max_edges", "10000",
        "max_ms", "20000"
    ))
    AssertNear(n_bad.angle_tol_deg, 5.0, 0.000001, "normalize invalid angle falls back to default")
    AssertNear(n_bad.len_tol_mm, 0.1, 0.000001, "normalize empty len_tol_mm falls back to default")
    AssertEq(n_bad.debounce_ms, 200, "normalize invalid debounce_ms falls back to default")
    AssertEq(n_bad.max_edges, 10000, "normalize max_edges accepts 10000 string")
    AssertEq(n_bad.max_ms, 20000, "normalize max_ms accepts 20000 string")

    n_def := AppSettings.NormalizeEdgeAdvisorConfig(Map())
    AssertNear(n_def.angle_tol_deg, 5.0, 0.000001, "normalize default angle_tol_deg")
    AssertNear(n_def.len_tol_mm, 0.1, 0.000001, "normalize default len_tol_mm")
    AssertNear(n_def.sharp_angle_tol_deg, 5.0, 0.000001, "normalize default sharp_angle_tol_deg")
    AssertNear(n_def.strict_dir_tol_deg, 0.1, 0.000001, "normalize default strict_dir_tol_deg")
    AssertNear(n_def.strict_len_tol_mm, 0.01, 0.000001, "normalize default strict_len_tol_mm")
    AssertEq(n_def.debounce_ms, 200, "normalize default debounce_ms")
    AssertEq(n_def.poll_ms, 200, "normalize default poll_ms")
    AssertEq(n_def.max_edges, 2500, "normalize default max_edges")
    AssertEq(n_def.max_ms, 3500, "normalize default max_ms")

    n_obj := AppSettings.NormalizeEdgeAdvisorConfig({angle_tol_deg: 12.5, max_edges: 777, keep_unknown_sharp: "no"})
    AssertNear(n_obj.angle_tol_deg, 12.5, 0.000001, "normalize accepts Object input angle_tol_deg")
    AssertEq(n_obj.max_edges, 777, "normalize accepts Object input max_edges")
    AssertEq(n_obj.keep_unknown_sharp, false, "normalize accepts Object input keep_unknown_sharp")

    ; -------------------------------------------------------------------------
    ; 5. Local/Sync config layers & anti-backflow
    ; -------------------------------------------------------------------------
    dir_layers := _SetupIsolatedDir(temp_root, "layers")
    full_cfg := Map(
        "UserConf", Map("命令配置", "commands.json", "配置目录", "D:\custom_cfg"),
        "General", Map("Startup", 1, "DesktopShortcut", 1, "Theme", "dark"),
        "Everything", Map("Enabled", 1, "Path", "D:\Everything\Everything.exe", "Hotkey", "Alt+Space"),
        "EdgeAdvisor", Map("angle_tol_deg", 5.0, "b27_graphic_dir", "D:\b27"),
        "通用", Map("DEBUG", 0),
        "Updater", Map("Enabled", 1, "Channel", "Release"),
        "WindowRules", [Map("id", "w1")]
    )
    local_cfg := AppSettings._ExtractLocalConfig(full_cfg)
    AssertTrue(local_cfg.Has("UserConf") && local_cfg["UserConf"]["配置目录"] == "D:\custom_cfg", "local extract keeps UserConf 配置目录")
    AssertEq(local_cfg["UserConf"].Count, 1, "local extract drops sync UserConf keys")
    AssertEq(local_cfg["General"]["Startup"], 1, "local extract keeps General.Startup")
    AssertEq(local_cfg["General"]["DesktopShortcut"], 1, "local extract keeps General.DesktopShortcut")
    AssertTrue(!local_cfg["General"].Has("Theme"), "local extract drops General.Theme")
    AssertEq(local_cfg["Everything"]["Path"], "D:\Everything\Everything.exe", "local extract keeps Everything.Path")
    AssertTrue(!local_cfg["Everything"].Has("Enabled"), "local extract drops Everything.Enabled")
    AssertEq(local_cfg["EdgeAdvisor"]["b27_graphic_dir"], "D:\b27", "local extract keeps EdgeAdvisor.b27_graphic_dir")
    AssertTrue(!local_cfg["EdgeAdvisor"].Has("angle_tol_deg"), "local extract drops EdgeAdvisor sync keys")
    AssertTrue(!local_cfg.Has("通用") && !local_cfg.Has("WindowRules"), "local extract drops sync-only sections")

    sync_cfg := AppSettings._ExtractSyncConfig(full_cfg)
    AssertTrue(!sync_cfg["UserConf"].Has("配置目录"), "sync extract excludes UserConf 配置目录")
    AssertEq(sync_cfg["UserConf"]["命令配置"], "commands.json", "sync extract keeps UserConf 命令配置")
    AssertTrue(!sync_cfg["General"].Has("Startup") && !sync_cfg["General"].Has("DesktopShortcut"), "sync extract excludes General local flags")
    AssertEq(sync_cfg["General"]["Theme"], "dark", "sync extract keeps General.Theme")
    AssertTrue(!sync_cfg["Everything"].Has("Path"), "sync extract excludes Everything.Path")
    AssertEq(sync_cfg["Everything"]["Enabled"], 1, "sync extract keeps Everything.Enabled")
    AssertTrue(!sync_cfg["EdgeAdvisor"].Has("b27_graphic_dir"), "sync extract excludes EdgeAdvisor.b27_graphic_dir")
    AssertNear(sync_cfg["EdgeAdvisor"]["angle_tol_deg"], 5.0, 0.000001, "sync extract keeps EdgeAdvisor sync keys")
    AssertTrue(sync_cfg.Has("WindowRules"), "sync extract keeps WindowRules")

    local_cfg["Everything"]["Path"] := "X:\mutated"
    AssertEq(full_cfg["Everything"]["Path"], "D:\Everything\Everything.exe", "local extract deep clones values")
    sync_cfg["WindowRules"][1]["id"] := "mutated"
    AssertEq(full_cfg["WindowRules"][1]["id"], "w1", "sync extract deep clones nested values")

    sync_ext := Map(
        "UserConf", Map("命令配置", "remote_commands.json", "配置目录", "\\server\share\foreign"),
        "General", Map("Startup", 0, "DesktopShortcut", 0, "Theme", "from_sync"),
        "Everything", Map("Enabled", 1, "Path", "Z:\foreign\Everything.exe", "Hotkey", "Ctrl+Alt+E"),
        "EdgeAdvisor", Map("angle_tol_deg", 9.0, "b27_graphic_dir", "Z:\foreign\b27"),
        "通用", Map("DEBUG", 1)
    )
    local_layer := Map(
        "UserConf", Map("配置目录", "D:\local_cfg"),
        "General", Map("Startup", 1, "DesktopShortcut", 1),
        "Everything", Map("Path", "D:\local\Everything.exe"),
        "EdgeAdvisor", Map("b27_graphic_dir", "D:\local\b27")
    )
    merged := AppSettings._MergeConfigLayers(sync_ext, local_layer)
    AssertEq(merged["UserConf"]["配置目录"], "D:\local_cfg", "merge local 配置目录 wins over foreign sync value")
    AssertEq(merged["UserConf"]["命令配置"], "remote_commands.json", "merge keeps sync UserConf 命令配置")
    AssertEq(merged["General"]["Startup"], 1, "merge local General.Startup wins")
    AssertEq(merged["General"]["DesktopShortcut"], 1, "merge local General.DesktopShortcut wins")
    AssertEq(merged["General"]["Theme"], "from_sync", "merge keeps sync General.Theme")
    AssertEq(merged["Everything"]["Path"], "D:\local\Everything.exe", "merge local Everything.Path wins")
    AssertEq(merged["Everything"]["Enabled"], 1, "merge keeps sync Everything.Enabled")
    AssertEq(merged["Everything"]["Hotkey"], "Ctrl+Alt+E", "merge keeps sync Everything.Hotkey")
    AssertEq(merged["EdgeAdvisor"]["b27_graphic_dir"], "D:\local\b27", "merge local b27_graphic_dir wins")
    AssertNear(merged["EdgeAdvisor"]["angle_tol_deg"], 9.0, 0.000001, "merge keeps sync EdgeAdvisor angle")
    AssertEq(merged["通用"]["DEBUG"], 1, "merge keeps sync-only section")
    AssertEq(sync_ext["UserConf"]["配置目录"], "\\server\share\foreign", "merge does not mutate sync_cfg input")

    merged_empty := AppSettings._MergeConfigLayers(
        Map("UserConf", Map("配置目录", ""), "General", Map("Startup", 0)),
        Map("UserConf", Map("配置目录", "D:\keep_me"), "General", Map("Startup", 1))
    )
    AssertEq(merged_empty["UserConf"]["配置目录"], "D:\keep_me", "merge empty sync 配置目录 does not overwrite local")
    AssertEq(merged_empty["General"]["Startup"], 1, "merge sync Startup=0 does not overwrite local Startup=1")

    ; End-to-end Init + FlushConfig anti-backflow
    dir_e2e_default := temp_root "\e2e_default"
    dir_e2e_custom := temp_root "\e2e_custom"
    if DirExist(dir_e2e_default)
        DirDelete(dir_e2e_default, true)
    if DirExist(dir_e2e_custom)
        DirDelete(dir_e2e_custom, true)
    DirCreate(dir_e2e_default)
    DirCreate(dir_e2e_custom)
    norm_custom := AppSettings.NormalizeDirPath(dir_e2e_custom)
    default_local := Map(
        "UserConf", Map("命令配置", "commands.json", "配置目录", norm_custom),
        "General", Map("Startup", 1, "DesktopShortcut", 1, "Theme", "local_default_theme"),
        "Everything", Map("Enabled", 0, "Path", "D:\local\Everything.exe", "Hotkey", ""),
        "EdgeAdvisor", Map("angle_tol_deg", 5.0, "b27_graphic_dir", "D:\local\b27"),
        "通用", Map("DEBUG", 0)
    )
    _WriteText(dir_e2e_default "\config.json", JSON.stringify(default_local))
    _WriteText(dir_e2e_custom "\commands.json", "{}")
    foreign_sync := Map(
        "UserConf", Map("命令配置", "commands.json", "配置目录", "\\foreign-server\share\UCLC"),
        "General", Map("Startup", 0, "DesktopShortcut", 0, "Theme", "sync_theme"),
        "Everything", Map("Enabled", 1, "Path", "Z:\foreign\Everything.exe", "Hotkey", "Alt+F"),
        "EdgeAdvisor", Map("angle_tol_deg", 12.0, "b27_graphic_dir", "Z:\foreign\b27"),
        "通用", Map("DEBUG", 1)
    )
    _WriteText(dir_e2e_custom "\config.json", JSON.stringify(foreign_sync))

    AppSettings.DefaultConfigDir := dir_e2e_default
    AppSettings.ConfigDir := ""
    AppSettings.config_json_path := ""
    AppSettings.commands_json_path := ""
    AppSettings.config_obj := Map()
    AppSettings.commands_obj := Map()
    StateManager._initialized := false
    StateManager._data := Map()
    AppSettings.Init()

    AssertTrue(AppSettings.IsUsingCustomConfigDir(), "Init activates custom config dir")
    AssertEq(AppSettings.ConfigDir, norm_custom, "Init sets ConfigDir to normalized custom dir")
    AssertEq(AppSettings.config_json_path, norm_custom "\config.json", "Init sets config_json_path in custom dir")
    AssertEq(AppSettings.config_obj["UserConf"]["配置目录"], norm_custom, "Init keeps local 配置目录 over foreign sync value")
    AssertEq(AppSettings.config_obj["General"]["Startup"], 1, "Init keeps local General.Startup over sync")
    AssertEq(AppSettings.config_obj["General"]["DesktopShortcut"], 1, "Init keeps local General.DesktopShortcut over sync")
    AssertEq(AppSettings.config_obj["General"]["Theme"], "sync_theme", "Init takes sync General.Theme")
    AssertEq(AppSettings.config_obj["Everything"]["Path"], "D:\local\Everything.exe", "Init keeps local Everything.Path over sync")
    AssertEq(AppSettings.Everything_Enabled, 1, "Init applies sync Everything.Enabled")
    AssertEq(AppSettings.EdgeAdvisor_B27GraphicDir, "D:\local\b27", "Init keeps local EdgeAdvisor.b27_graphic_dir over sync")
    AssertNear(AppSettings.EdgeAdvisor_AngleTolDeg, 12.0, 0.000001, "Init applies sync EdgeAdvisor angle")
    AssertEq(AppSettings.DEBUG_I, 1, "Init applies sync DEBUG")

    AppSettings.FlushConfig()
    local_disk := JSON.parse(FileRead(dir_e2e_default "\config.json", "UTF-8"))
    sync_disk := JSON.parse(FileRead(dir_e2e_custom "\config.json", "UTF-8"))
    AssertEq(local_disk["UserConf"]["配置目录"], norm_custom, "default config.json retains local 配置目录 after flush")
    AssertEq(local_disk["General"]["Startup"], 1, "default config.json retains local Startup after flush")
    AssertEq(local_disk["General"]["DesktopShortcut"], 1, "default config.json retains local DesktopShortcut after flush")
    AssertEq(local_disk["Everything"]["Path"], "D:\local\Everything.exe", "default config.json retains local Everything.Path after flush")
    AssertEq(local_disk["EdgeAdvisor"]["b27_graphic_dir"], "D:\local\b27", "default config.json retains local b27_graphic_dir after flush")
    AssertTrue(!local_disk.Has("通用"), "default config.json local layer excludes sync-only section 通用")
    AssertTrue(!local_disk["General"].Has("Theme"), "default config.json local layer excludes General.Theme")
    AssertTrue(!local_disk["Everything"].Has("Enabled"), "default config.json local layer excludes Everything.Enabled")

    AssertTrue(!sync_disk["UserConf"].Has("配置目录"), "custom sync config.json excludes 配置目录")
    AssertTrue(!sync_disk["General"].Has("Startup") && !sync_disk["General"].Has("DesktopShortcut"), "custom sync config.json excludes General local flags")
    AssertTrue(!sync_disk["Everything"].Has("Path"), "custom sync config.json excludes Everything.Path")
    AssertTrue(!sync_disk["EdgeAdvisor"].Has("b27_graphic_dir"), "custom sync config.json excludes EdgeAdvisor.b27_graphic_dir")
    AssertEq(sync_disk["General"]["Theme"], "sync_theme", "custom sync config.json keeps General.Theme")
    AssertEq(sync_disk["Everything"]["Enabled"], 1, "custom sync config.json keeps Everything.Enabled")
    AssertEq(sync_disk["UserConf"]["命令配置"], "commands.json", "custom sync config.json keeps UserConf 命令配置")
    AssertTrue(_HasNoBom(dir_e2e_default "\config.json"), "default config.json no BOM after flush")
    AssertTrue(_HasNoBom(dir_e2e_custom "\config.json"), "custom sync config.json no BOM after flush")

    ; -------------------------------------------------------------------------
    ; 6. MigrateLegacyVectorNodes
    ; -------------------------------------------------------------------------
    dir_vec := _SetupIsolatedDir(temp_root, "vec")
    legacy_vec_path := dir_vec "\vector_nodes.json"
    legacy_rules := [
        Map("id", "1", "label", "CATIA", "exe", "cnext.exe", "class_raw", "Afx:", "title_raw", "CATIA V5", "extra", "drop"),
        Map("id", "2", "label", "Other", "exe", "other.exe", "class_raw", "Cls", "title_raw", "Title")
    ]
    _WriteText(legacy_vec_path, JSON.stringify(legacy_rules))
    AppSettings.config_obj := Map()
    migrated_vec := AppSettings.MigrateLegacyVectorNodes()
    AssertEq(migrated_vec, true, "MigrateLegacyVectorNodes returns true when migrated")
    AssertTrue(AppSettings.config_obj.Has("WindowRules"), "MigrateLegacyVectorNodes adds WindowRules")
    rules := AppSettings.config_obj["WindowRules"]
    AssertEq(Type(rules), "Array", "WindowRules is Array")
    AssertEq(rules.Length, 2, "MigrateLegacyVectorNodes migrates 2 rules")
    AssertEq(rules[1].Count, 5, "migrated rule sanitized to 5 fields")
    AssertEq(rules[1]["id"], "1", "migrated rule id")
    AssertEq(rules[1]["label"], "CATIA", "migrated rule label")
    AssertEq(rules[1]["exe"], "cnext.exe", "migrated rule exe")
    AssertEq(rules[1]["class_raw"], "Afx:", "migrated rule class_raw")
    AssertEq(rules[1]["title_raw"], "CATIA V5", "migrated rule title_raw")
    AssertTrue(!rules[1].Has("extra"), "migrated rule drops extra fields")
    AssertTrue(FileExist(dir_vec "\config.json"), "MigrateLegacyVectorNodes flushes config.json")
    disk_vec_cfg := JSON.parse(FileRead(dir_vec "\config.json", "UTF-8"))
    AssertTrue(disk_vec_cfg.Has("WindowRules") && disk_vec_cfg["WindowRules"].Length == 2, "config.json persists WindowRules")
    AssertTrue(!FileExist(legacy_vec_path), "MigrateLegacyVectorNodes removes legacy vector_nodes.json")
    AssertTrue(FileExist(legacy_vec_path ".bak"), "MigrateLegacyVectorNodes creates vector_nodes.json.bak")
    AssertEq(JSON.parse(FileRead(legacy_vec_path ".bak", "UTF-8")).Length, 2, "vector_nodes.json.bak preserves original array")

    dir_vec_keep := _SetupIsolatedDir(temp_root, "vec_keep")
    _WriteText(dir_vec_keep "\vector_nodes.json", JSON.stringify([Map("id", "legacy")]))
    AppSettings.config_obj := Map("WindowRules", [Map("id", "keep")])
    migrated_keep := AppSettings.MigrateLegacyVectorNodes()
    AssertEq(migrated_keep, false, "MigrateLegacyVectorNodes skips when WindowRules exists")
    AssertEq(AppSettings.config_obj["WindowRules"].Length, 1, "existing WindowRules count preserved")
    AssertEq(AppSettings.config_obj["WindowRules"][1]["id"], "keep", "existing WindowRules content preserved")
    AssertTrue(FileExist(dir_vec_keep "\vector_nodes.json"), "legacy vector file untouched when WindowRules exists")

    dir_vec_bad := _SetupIsolatedDir(temp_root, "vec_bad")
    _WriteText(dir_vec_bad "\vector_nodes.json", "{ not valid json")
    AppSettings.config_obj := Map()
    migrated_bad := AppSettings.MigrateLegacyVectorNodes()
    AssertEq(migrated_bad, false, "MigrateLegacyVectorNodes returns false on corrupt legacy file")
    AssertTrue(!AppSettings.config_obj.Has("WindowRules"), "corrupt legacy file does not add WindowRules")
    AssertTrue(FileExist(dir_vec_bad "\vector_nodes.json"), "corrupt legacy vector file preserved on disk")
    AssertEq(FileRead(dir_vec_bad "\vector_nodes.json", "UTF-8"), "{ not valid json", "corrupt legacy vector file content unchanged")

    ; -------------------------------------------------------------------------
    ; 7. MigrateLegacyChineseWorkbenches
    ; -------------------------------------------------------------------------
    prev_wb_map := AppSettings.workbench_mapping
    AppSettings.workbench_mapping := Map(
        "CATShapeDesignWorkbenchWkb", Map("Simplified_Chinese", "创成式外形设计", "English", "Generative Shape Design"),
        "CATPcfPartWkb", Map("Simplified_Chinese", "零件设计", "English", "Part Design")
    )
    legacy_cmds := Map(
        "创成式外形设计", [
            Map("command", "Pad", "args", ["a"], "callback", "RunCmd", "aliases", ["legacy_pad"]),
            Map("command", "Pocket", "callback", "RunPocket", "aliases", ["legacy_pocket"])
        ],
        "CATShapeDesignWorkbenchWkb", [
            Map("command", "Pad", "args", ["a"], "callback", "RunCmd", "aliases", ["canonical_pad"]),
            Map("command", "Shaft", "callback", "RunShaft", "aliases", ["canonical_shaft"])
        ],
        "_comment", "keep-me"
    )
    mig_res := AppSettings.MigrateLegacyChineseWorkbenches(legacy_cmds)
    AssertEq(mig_res.migrated, true, "MigrateLegacyChineseWorkbenches reports migrated")
    AssertTrue(!mig_res.obj.Has("创成式外形设计"), "legacy Chinese key removed")
    AssertTrue(mig_res.obj.Has("CATShapeDesignWorkbenchWkb"), "Internal ID key present")
    merged_cmds := mig_res.obj["CATShapeDesignWorkbenchWkb"]
    AssertEq(merged_cmds.Length, 3, "same-ID merge dedupes by command|args|callback")
    AssertEq(merged_cmds[1]["command"], "Pad", "existing canonical command comes first")
    AssertEq(merged_cmds[1]["aliases"][1], "canonical_pad", "existing canonical command not overwritten")
    AssertEq(merged_cmds[2]["command"], "Shaft", "existing second canonical command kept")
    AssertEq(merged_cmds[3]["command"], "Pocket", "non-duplicate legacy command appended")
    AssertEq(merged_cmds[3]["aliases"][1], "legacy_pocket", "appended legacy command keeps aliases")
    AssertEq(mig_res.merged_count, 1, "merged_count reports appended legacy command count")
    AssertEq(mig_res.obj["_comment"], "keep-me", "_comment preserved")

    args_cmds := Map(
        "创成式外形设计", [
            Map("command", "Pad", "args", ["b"], "callback", "RunCmd", "aliases", ["legacy_b"]),
            Map("command", "Pad", "args", ["a"], "callback", "RunCmd", "aliases", ["legacy_a_dup"])
        ],
        "CATShapeDesignWorkbenchWkb", [
            Map("command", "Pad", "args", ["a"], "callback", "RunCmd", "aliases", ["canonical_a"])
        ]
    )
    args_res := AppSettings.MigrateLegacyChineseWorkbenches(args_cmds)
    AssertEq(args_res.obj["CATShapeDesignWorkbenchWkb"].Length, 2, "different args produce distinct dedupe keys")
    AssertEq(args_res.obj["CATShapeDesignWorkbenchWkb"][1]["aliases"][1], "canonical_a", "canonical command first in args merge")
    AssertEq(args_res.obj["CATShapeDesignWorkbenchWkb"][2]["aliases"][1], "legacy_b", "legacy command with different args appended")
    AssertEq(args_res.merged_count, 1, "args dedupe merged_count == 1")

    already_canonical := Map("CATPcfPartWkb", [Map("command", "Part", "callback", "CB", "aliases", ["p"])])
    already_res := AppSettings.MigrateLegacyChineseWorkbenches(already_canonical)
    AssertEq(already_res.migrated, false, "canonical-only commands report migrated=false")
    AssertEq(already_res.merged_count, 0, "canonical-only commands merged_count=0")
    AssertEq(already_res.obj["CATPcfPartWkb"].Length, 1, "canonical-only commands preserved")
    AppSettings.workbench_mapping := prev_wb_map

    ; -------------------------------------------------------------------------
    ; 8. SaveActionStates: no aliasing of Actions_Disabled
    ; -------------------------------------------------------------------------
    dir_act := _SetupIsolatedDir(temp_root, "actions")
    AppSettings.config_obj := Map()
    AppSettings.Actions_States := Map("a", 1, "b", 0)
    AppSettings.Actions_Disabled := ["cmd1", "cmd2"]
    saved_act := AppSettings.SaveActionStates()
    AssertEq(saved_act, true, "SaveActionStates returns true")
    saved_disabled := AppSettings.config_obj["Actions"]["Disabled"]
    AssertEq(saved_disabled.Length, 2, "Actions.Disabled has 2 entries")
    AssertEq(saved_disabled[1], "cmd1", "Actions.Disabled[1]")
    AssertEq(saved_disabled[2], "cmd2", "Actions.Disabled[2]")
    AppSettings.Actions_Disabled.Push("cmd3")
    AssertEq(saved_disabled.Length, 2, "mutating Actions_Disabled does not mutate saved config array")
    AssertEq(AppSettings.config_obj["Actions"]["Disabled"].Length, 2, "saved config Disabled unchanged after source mutation")
    AssertEq(AppSettings.config_obj["Actions"]["States"]["a"], 1, "Actions.States a == 1")
    AssertEq(AppSettings.config_obj["Actions"]["States"]["b"], 0, "Actions.States b == 0")
    disk_act := JSON.parse(FileRead(dir_act "\config.json", "UTF-8"))
    AssertEq(disk_act["Actions"]["Disabled"].Length, 2, "Actions.Disabled persisted with 2 entries")

    ; -------------------------------------------------------------------------
    ; 9. SaveConfigPatch: success, deep clone, rollback on write failure
    ; -------------------------------------------------------------------------
    dir_patch := _SetupIsolatedDir(temp_root, "patch")
    AppSettings.config_obj := Map(
        "General", Map("Theme", "light", "Nested", Map("k", "v")),
        "Other", Map("x", 1)
    )
    patch_ok := AppSettings.SaveConfigPatch("General", Map("Theme", "dark", "NewArr", [1, 2]))
    AssertEq(patch_ok, true, "SaveConfigPatch returns true on success")
    AssertEq(AppSettings.config_obj["General"]["Theme"], "dark", "SaveConfigPatch updates section key")
    AssertEq(AppSettings.config_obj["General"]["NewArr"].Length, 2, "SaveConfigPatch stores array value")
    disk_patch := JSON.parse(FileRead(dir_patch "\config.json", "UTF-8"))
    AssertEq(disk_patch["General"]["Theme"], "dark", "SaveConfigPatch persists to config.json")
    AssertEq(disk_patch["Other"]["x"], 1, "SaveConfigPatch preserves other sections")

    patch_new := AppSettings.SaveConfigPatch("BrandNew", Map("flag", 1))
    AssertEq(patch_new, true, "SaveConfigPatch creates missing section")
    AssertEq(AppSettings.config_obj["BrandNew"]["flag"], 1, "SaveConfigPatch new section value")

    upd_arr := ["x"]
    patch_clone := AppSettings.SaveConfigPatch("CloneSec", Map("arr", upd_arr))
    upd_arr.Push("y")
    AssertEq(AppSettings.config_obj["CloneSec"]["arr"].Length, 1, "SaveConfigPatch deep clones updates_map")

    blocker_file := dir_patch "\blocker"
    _WriteText(blocker_file, "i am a file")
    AppSettings.ConfigDir := dir_patch "\custom_bad"
    AppSettings.config_json_path := blocker_file "\config.json"
    patch_threw := false
    try {
        AppSettings.SaveConfigPatch("General", Map("Theme", "broken", "Extra", "should_rollback"))
    } catch Error as err {
        patch_threw := true
    }
    AssertTrue(patch_threw, "SaveConfigPatch throws on write failure")
    AssertEq(AppSettings.config_obj["General"]["Theme"], "dark", "SaveConfigPatch restores previous section value on failure")
    AssertTrue(!AppSettings.config_obj["General"].Has("Extra"), "SaveConfigPatch removes newly added key on rollback")
    AssertEq(AppSettings.config_obj["General"]["Nested"]["k"], "v", "SaveConfigPatch restores nested map on rollback")

    patch_new_threw := false
    try {
        AppSettings.SaveConfigPatch("RollbackNewSec", Map("flag", 1))
    } catch Error as err {
        patch_new_threw := true
    }
    AssertTrue(patch_new_threw, "SaveConfigPatch throws on failure when creating section")
    AssertTrue(!AppSettings.config_obj.Has("RollbackNewSec"), "SaveConfigPatch removes newly created section on rollback")
    AppSettings.ConfigDir := dir_patch
    AppSettings.config_json_path := dir_patch "\config.json"

    ; -------------------------------------------------------------------------
    ; 10. _LoadJsonFileStrict(path, label, false)
    ; -------------------------------------------------------------------------
    dir_strict := _SetupIsolatedDir(temp_root, "strict")
    malformed_path := dir_strict "\malformed.json"
    malformed_text := "{ broken json"
    _WriteText(malformed_path, malformed_text)
    malformed_threw := false
    try {
        AppSettings._LoadJsonFileStrict(malformed_path, "test.json", false)
    } catch Error as err {
        malformed_threw := true
    }
    AssertTrue(malformed_threw, "_LoadJsonFileStrict throws on malformed JSON when allow_prompt=false")
    AssertTrue(FileExist(malformed_path), "_LoadJsonFileStrict leaves malformed file on disk")
    AssertEq(FileRead(malformed_path, "UTF-8"), malformed_text, "_LoadJsonFileStrict leaves malformed content untouched")

    syntax_cases := [
        ["trailing comma in object", "{`"a`": 1,}"],
        ["mismatched brackets", "{`"a`": [1, 2}"],
        ["unterminated object", "{`"a`": 1"],
        ["trailing garbage", "{`"a`": 1} extra"]
    ]
    for idx, tc in syntax_cases {
        case_name := tc[1]
        case_text := tc[2]
        case_path := dir_strict "\syntax_" idx ".json"
        _WriteText(case_path, case_text)
        case_threw := false
        try {
            AppSettings._LoadJsonFileStrict(case_path, "test.json", false)
        } catch Error as err {
            case_threw := true
        }
        AssertTrue(case_threw, "_LoadJsonFileStrict throws on " case_name)
        AssertTrue(FileExist(case_path), "_LoadJsonFileStrict leaves " case_name " file on disk")
        AssertEq(FileRead(case_path, "UTF-8"), case_text, "_LoadJsonFileStrict leaves " case_name " content untouched")
    }

    array_path := dir_strict "\array_top.json"
    array_text := JSON.stringify([1, 2, 3])
    _WriteText(array_path, array_text)
    array_threw := false
    try {
        AppSettings._LoadJsonFileStrict(array_path, "test.json", false)
    } catch Error as err {
        array_threw := true
    }
    AssertTrue(array_threw, "_LoadJsonFileStrict throws on Array top-level when expecting Map")
    AssertEq(FileRead(array_path, "UTF-8"), array_text, "_LoadJsonFileStrict leaves Array file untouched")

    map_path := dir_strict "\map_top.json"
    map_text := JSON.stringify(Map("ok", 1))
    _WriteText(map_path, map_text)
    map_threw := false
    try {
        AppSettings._LoadJsonFileStrict(map_path, "test.json", false, "Array")
    } catch Error as err {
        map_threw := true
    }
    AssertTrue(map_threw, "_LoadJsonFileStrict throws on Map top-level when expecting Array")
    AssertEq(FileRead(map_path, "UTF-8"), map_text, "_LoadJsonFileStrict leaves Map file untouched")

    valid_path := dir_strict "\valid.json"
    _WriteText(valid_path, map_text)
    parsed_valid := AppSettings._LoadJsonFileStrict(valid_path, "test.json", false)
    AssertEq(Type(parsed_valid), "Map", "_LoadJsonFileStrict returns Map for valid Map JSON")
    AssertEq(parsed_valid["ok"], 1, "_LoadJsonFileStrict parsed content")
    valid_arr_path := dir_strict "\valid_arr.json"
    _WriteText(valid_arr_path, array_text)
    parsed_arr := AppSettings._LoadJsonFileStrict(valid_arr_path, "test.json", false, "Array")
    AssertEq(Type(parsed_arr), "Array", "_LoadJsonFileStrict returns Array when expected Array")
    AssertEq(parsed_arr.Length, 3, "_LoadJsonFileStrict parsed array length")

    ; -------------------------------------------------------------------------
    ; 11. StateManager in-memory state (no .state file on disk)
    ; -------------------------------------------------------------------------
    dir_state_default := temp_root "\state_default"
    dir_state_other := temp_root "\state_other"
    if DirExist(dir_state_default)
        DirDelete(dir_state_default, true)
    if DirExist(dir_state_other)
        DirDelete(dir_state_other, true)
    DirCreate(dir_state_default)
    DirCreate(dir_state_other)
    AppSettings.DefaultConfigDir := dir_state_default
    AppSettings.ConfigDir := dir_state_other
    AppSettings.config_json_path := dir_state_other "\config.json"
    AppSettings.commands_json_path := dir_state_other "\commands.json"
    StateManager.DetachCoreBridge()
    StateManager._initialized := false
    StateManager._data := Map()
    StateManager.Init()
    AssertTrue(StateManager._initialized, "StateManager.Init marks initialized")
    AssertTrue((StateManager._data is Map), "StateManager keeps in-memory map")
    StateManager.Set("LastCheckTime", "20261227010101")
    AssertEq(StateManager.Get("LastCheckTime"), "20261227010101", "StateManager stores and reads value in memory")
    AssertEq(StateManager._data["LastCheckTime"], "20261227010101", "StateManager caches value in memory")
    AssertTrue(!FileExist(dir_state_default "\.state"), "StateManager.Set never creates .state under DefaultConfigDir")
    AssertTrue(!FileExist(dir_state_other "\.state"), "StateManager.Set never creates .state under custom ConfigDir")
    StateManager.Set("LastCheckTime", "")
    AssertEq(StateManager.Get("LastCheckTime", "fallback"), "fallback", "StateManager.Set empty removes key")
    AssertTrue(!StateManager._data.Has("LastCheckTime"), "StateManager empty value deletes key from memory")
    StateManager._initialized := false
    StateManager._data := Map()
    StateManager.Init()
    AssertEq(StateManager.Get("anything", "def"), "def", "StateManager.Init starts with empty memory state")
    AssertTrue(!FileExist(temp_root "\.state"), "StateManager never writes .state in temp root")

    ; -------------------------------------------------------------------------
    ; 12. RebuildCommandIndexes & FlushCommands
    ; -------------------------------------------------------------------------
    dir_idx := _SetupIsolatedDir(temp_root, "indexes")
    AppSettings.commands_obj := Map(
        "WB1", [
            Map("command", "Cmd1", "desc", "D1", "callback", "CB1", "aliases", ["al1", "al2"], "hotkeys", ["Ctrl+1"]),
            Map("command", "Cmd2", "desc", "D2", "callback", "CB2", "aliases", ["al3"], "hotkeys", [])
        ],
        "_comment", "note",
        "WB2", [
            Map("command", "Cmd3", "desc", "D3", "callback", "CB3", "aliases", ["b1"], "hotkeys", ["Alt+2"])
        ]
    )
    AppSettings.RebuildCommandIndexes()
    AssertTrue(AppSettings.alias_obj.Has("WB1"), "RebuildCommandIndexes creates alias_obj WB1")
    AssertEq(AppSettings.alias_obj["WB1"]["al1"]["command"], "Cmd1", "alias_obj maps al1 to Cmd1")
    AssertEq(AppSettings.alias_obj["WB1"]["al2"]["command"], "Cmd1", "alias_obj maps al2 to Cmd1")
    AssertEq(AppSettings.alias_obj["WB1"]["al3"]["command"], "Cmd2", "alias_obj maps al3 to Cmd2")
    AssertTrue(AppSettings.alias_obj.Has("WB2") && AppSettings.alias_obj["WB2"]["b1"]["command"] == "Cmd3", "alias_obj maps WB2 b1 to Cmd3")
    AssertTrue(!AppSettings.alias_obj.Has("_comment"), "alias_obj skips _comment")
    AssertEq(AppSettings.hotkey_obj["WB1"]["Ctrl+1"]["command"], "Cmd1", "hotkey_obj maps Ctrl+1 to Cmd1")
    AssertEq(AppSettings.hotkey_obj["WB2"]["Alt+2"]["command"], "Cmd3", "hotkey_obj maps Alt+2 to Cmd3")
    AssertTrue(AppSettings.workbench_list.Has("WB1") && AppSettings.workbench_list.Has("WB2"), "workbench_list includes WB1 and WB2")
    AssertTrue(!AppSettings.workbench_list.Has("_comment"), "workbench_list skips _comment")
    AssertEq(AppSettings.hud_index.Length, 4, "hud_index built with 4 aliases")
    AssertEq(AppSettings.hud_index[1].wb, "WB1", "hud_index[1] wb WB1")
    AssertEq(AppSettings.hud_index[1].alias, "al1", "hud_index[1] alias al1")
    AssertEq(AppSettings.hud_index[1].cmd_id, "Cmd1", "hud_index[1] cmd_id Cmd1")

    AppSettings.commands_obj := Map("WB1", [
        Map("command", "CmdEmpty", "desc", "", "callback", "", "aliases", [], "hotkeys", [])
    ])
    AppSettings.commands_json_path := dir_idx "\commands.json"
    flush_ok := AppSettings.FlushCommands()
    AssertEq(flush_ok, true, "FlushCommands returns true")
    disk_cmds := JSON.parse(FileRead(dir_idx "\commands.json", "UTF-8"))
    cmd_disk := disk_cmds["WB1"][1]
    AssertTrue(!cmd_disk.Has("aliases") && !cmd_disk.Has("hotkeys") && !cmd_disk.Has("desc"), "FlushCommands strips empty keys in written JSON")
    AssertTrue(!AppSettings.commands_obj["WB1"][1].Has("aliases"), "FlushCommands strips empty keys in memory after success")
    AssertEq(AppSettings.hud_index.Length, 0, "FlushCommands rebuilds hud_index")

    AppSettings.commands_obj := Map("WB1", [Map("command", "KeepDesc", "desc", "", "hotkeys", [])])
    AppSettings.alias_obj := Map("sentinel", Map())
    blocker2 := dir_idx "\blocker_file"
    _WriteText(blocker2, "file")
    AppSettings.commands_json_path := blocker2 "\commands.json"
    flush_threw := false
    try {
        AppSettings.FlushCommands()
    } catch Error as err {
        flush_threw := true
    }
    AssertTrue(flush_threw, "FlushCommands throws on write failure")
    AssertTrue(AppSettings.commands_obj["WB1"][1].Has("desc"), "FlushCommands failure leaves original commands_obj unstripped")
    AssertTrue(AppSettings.alias_obj.Has("sentinel"), "FlushCommands failure does not rebuild indexes")

    ; -------------------------------------------------------------------------
    ; 13. FeatureMatcher.InitFromConfig / SaveToConfig round-trip
    ; -------------------------------------------------------------------------
    dir_fm := _SetupIsolatedDir(temp_root, "featurematcher")
    AppSettings.config_obj := Map(
        "WindowRules", [
            Map("id", "r1", "label", "CATIA", "exe", "cnext.exe", "class_raw", "Afx:Main", "title_raw", "CATIA V5"),
            Map("id", "r2", "label", "NotCATIA", "exe", "notepad.exe", "class_raw", "Notepad", "title_raw", "Untitled - Notepad")
        ]
    )
    FeatureMatcher.InitFromConfig()
    AssertEq(FeatureMatcher.json_path, "", "InitFromConfig clears json_path")
    AssertEq(FeatureMatcher.learned_vectors.Length, 2, "InitFromConfig loads 2 learned vectors")
    AssertEq(FeatureMatcher.learned_vectors[1]["id"], "r1", "InitFromConfig vector id")
    AssertEq(FeatureMatcher.learned_vectors[1]["label"], "CATIA", "InitFromConfig vector label")
    AssertTrue(FeatureMatcher.learned_vectors[1].Has("class_vec"), "InitFromConfig builds class_vec")
    AssertTrue(FeatureMatcher.learned_vectors[1].Has("title_vec"), "InitFromConfig builds title_vec")

    FeatureMatcher.learn_sample({exe: "acad.exe", class: "AcadMain", title: "AutoCAD 2024"}, "AutoCAD")
    AssertEq(FeatureMatcher.learned_vectors.Length, 3, "learn_sample appends vector")
    saved_fm := FeatureMatcher.SaveToConfig()
    AssertEq(saved_fm, true, "SaveToConfig returns true")
    rules_saved := AppSettings.config_obj["WindowRules"]
    AssertEq(rules_saved.Length, 3, "SaveToConfig writes 3 WindowRules")
    AssertEq(rules_saved[3]["label"], "AutoCAD", "SaveToConfig persists new label")
    AssertEq(rules_saved[3]["exe"], "acad.exe", "SaveToConfig persists new exe")
    AssertTrue(!rules_saved[3].Has("class_vec"), "SaveToConfig exports only 5 clean fields")
    disk_fm := JSON.parse(FileRead(dir_fm "\config.json", "UTF-8"))
    AssertEq(disk_fm["WindowRules"].Length, 3, "SaveToConfig flushes WindowRules to config.json")
    AssertEq(disk_fm["WindowRules"][3]["label"], "AutoCAD", "config.json WindowRules round-trip label")

    FeatureMatcher.learn_sample({exe: "acad.exe", class: "AcadMain2", title: "AutoCAD 2025"}, "AutoCAD2")
    FeatureMatcher.save_knowledge()
    AssertEq(AppSettings.config_obj["WindowRules"].Length, 4, "save_knowledge delegates to SaveToConfig when json_path empty")
    disk_fm2 := JSON.parse(FileRead(dir_fm "\config.json", "UTF-8"))
    AssertEq(disk_fm2["WindowRules"].Length, 4, "save_knowledge persists WindowRules")

    fallback_path := dir_fm "\legacy_vectors.json"
    FeatureMatcher.Init(fallback_path)
    AssertEq(FeatureMatcher.learned_vectors.Length, 0, "Init(file) on missing file starts empty")
    FeatureMatcher.learn_sample({exe: "acad.exe", class: "AcadMain", title: "AutoCAD 2024"}, "AutoCAD")
    FeatureMatcher.save_knowledge()
    AssertTrue(FileExist(fallback_path), "save_knowledge with explicit path writes file")
    AssertTrue(_HasNoBom(fallback_path), "save_knowledge explicit file has no BOM")
    fallback_list := JSON.parse(FileRead(fallback_path, "UTF-8"))
    AssertEq(fallback_list.Length, 1, "save_knowledge explicit file contains 1 rule")
    FeatureMatcher.Init(fallback_path)
    AssertEq(FeatureMatcher.learned_vectors.Length, 1, "FeatureMatcher.Init(file) loads rule")
    AssertEq(FeatureMatcher.learned_vectors[1]["label"], "AutoCAD", "FeatureMatcher file load label")

    AppSettings.config_obj := Map("WindowRules", [Map("id", "r3", "label", "X", "exe", "x.exe", "class_raw", "C", "title_raw", "T")])
    FeatureMatcher.Init()
    AssertEq(FeatureMatcher.learned_vectors.Length, 1, "FeatureMatcher.Init() delegates to InitFromConfig")
    AssertEq(FeatureMatcher.learned_vectors[1]["id"], "r3", "FeatureMatcher.Init() loaded config rule")

    ; -------------------------------------------------------------------------
    ; 14. Init fresh config creation & boolean normalization
    ; -------------------------------------------------------------------------
    dir_init := temp_root "\init_fresh"
    if DirExist(dir_init)
        DirDelete(dir_init, true)
    AppSettings.DefaultConfigDir := dir_init
    AppSettings.ConfigDir := ""
    AppSettings.config_json_path := ""
    AppSettings.commands_json_path := ""
    AppSettings.config_obj := Map()
    AppSettings.commands_obj := Map()
    StateManager._initialized := false
    StateManager._data := Map()
    AppSettings.Init()
    AssertTrue(DirExist(dir_init), "Init creates DefaultConfigDir")
    AssertTrue(FileExist(dir_init "\config.json"), "Init creates default config.json")
    AssertTrue(_HasNoBom(dir_init "\config.json"), "Init first-time config.json has no BOM")
    fresh_cfg := JSON.parse(FileRead(dir_init "\config.json", "UTF-8"))
    AssertEq(fresh_cfg["General"]["Startup"], 0, "fresh config General.Startup == 0")
    AssertEq(fresh_cfg["General"]["DesktopShortcut"], 0, "fresh config General.DesktopShortcut == 0")
    AssertEq(Type(fresh_cfg["General"]["Startup"]), "Integer", "fresh config General.Startup is Integer")
    AssertEq(Type(fresh_cfg["Updater"]["Enabled"]), "Integer", "fresh config Updater.Enabled is Integer")
    AssertEq(fresh_cfg["Updater"]["Enabled"], 1, "fresh config Updater.Enabled == 1")
    AssertEq(AppSettings.DEBUG_I, 0, "fresh config DEBUG_I == 0")
    AssertEq(AppSettings.Updater_Enabled, 1, "fresh config Updater_Enabled == 1")
    AssertEq(AppSettings.CATIA_COM_Workbench, 1, "fresh config CATIA_COM_Workbench == 1")

    dir_init_bool := temp_root "\init_bool"
    if DirExist(dir_init_bool)
        DirDelete(dir_init_bool, true)
    DirCreate(dir_init_bool)
    bool_cfg := Map(
        "通用", Map("DEBUG", "yes"),
        "Everything", Map("Enabled", "true", "Path", "", "Hotkey", ""),
        "AutoIME", Map("Enabled", "false"),
        "Volume", Map("Enabled", "1"),
        "Calculator", Map("Enabled", "0"),
        "CATIAEngine", Map("Mode", "com_standard", "UseCOM", "1", "UseCOMWorkbench", "0"),
        "Updater", Map("Enabled", "off", "Channel", "Beta"),
        "General", Map("Startup", "1", "DesktopShortcut", "1"),
        "Actions", Map("States", Map("a", "true", "b", "0"), "Disabled", [" c1 ", "", 123, "c2"])
    )
    _WriteText(dir_init_bool "\config.json", JSON.stringify(bool_cfg))
    AppSettings.DefaultConfigDir := dir_init_bool
    AppSettings.ConfigDir := ""
    AppSettings.config_json_path := ""
    AppSettings.commands_json_path := ""
    AppSettings.config_obj := Map()
    AppSettings.commands_obj := Map()
    StateManager._initialized := false
    StateManager._data := Map()
    AppSettings.Init()
    AssertEq(AppSettings.DEBUG_I, 1, "Init normalizes DEBUG 'yes' -> 1")
    AssertEq(AppSettings.Everything_Enabled, 1, "Init normalizes Everything.Enabled 'true' -> 1")
    AssertEq(AppSettings.AutoIME_Enabled, 0, "Init normalizes AutoIME.Enabled 'false' -> 0")
    AssertEq(AppSettings.Volume_Enabled, 1, "Init normalizes Volume.Enabled '1' -> 1")
    AssertEq(AppSettings.Calc_Enabled, 0, "Init normalizes Calculator.Enabled '0' -> 0")
    AssertEq(AppSettings.CATIA_Engine_Mode, "com_standard", "Init preserves CATIAEngine.Mode")
    AssertEq(AppSettings.CATIA_Use_COM, 1, "Init derives CATIA_Use_COM")
    AssertEq(AppSettings.CATIA_COM_Workbench, 0, "Init normalizes UseCOMWorkbench '0' -> 0")
    AssertEq(AppSettings.Updater_Enabled, 0, "Init normalizes Updater.Enabled 'off' -> 0")
    AssertEq(AppSettings.Updater_Channel, "Beta", "Init reads Updater.Channel")
    AssertEq(AppSettings.Actions_States["a"], 1, "Init normalizes Actions.States a")
    AssertEq(AppSettings.Actions_States["b"], 0, "Init normalizes Actions.States b")
    AssertEq(AppSettings.Actions_Disabled.Length, 3, "Init sanitizes Actions.Disabled entries")
    AssertEq(AppSettings.Actions_Disabled[1], "c1", "Init trims Actions.Disabled entry")
    AssertEq(AppSettings.Actions_Disabled[2], "123", "Init stringifies Actions.Disabled numeric entry")
    AssertEq(AppSettings.Actions_Disabled[3], "c2", "Init keeps Actions.Disabled entry 3")

    ; -------------------------------------------------------------------------
    ; 15. PR 4: SaveConfigDir conflict modes, ExportConfig (no flush), ImportConfig
    ; -------------------------------------------------------------------------
    dir_p4_def := temp_root "\p4_default"
    dir_p4_mig := temp_root "\p4_migrate"
    dir_p4_exist := temp_root "\p4_existing"
    dir_p4_exp := temp_root "\p4_export"
    DirCreate(dir_p4_def)
    DirCreate(dir_p4_mig)
    DirCreate(dir_p4_exist)
    DirCreate(dir_p4_exp)

    p4_init_cfg := Map(
        "UserConf", Map("命令配置", "custom_cmds.json", "配置目录", ""),
        "General", Map("Startup", 1, "DesktopShortcut", 0, "Theme", "orig"),
        "Everything", Map("Enabled", 1, "Path", "D:\local\Ev.exe", "Hotkey", "Win+]"),
        "EdgeAdvisor", Map("angle_tol_deg", 7.0, "b27_graphic_dir", "D:\b27_local"),
        "Updater", Map("Enabled", 1, "Channel", "Release")
    )
    p4_init_cmd := Map("CATPcfPartWkb", [Map("command", "DiskCmd", "aliases", ["d1"])])
    _WriteText(dir_p4_def "\config.json", JSON.stringify(p4_init_cfg))
    _WriteText(dir_p4_def "\custom_cmds.json", JSON.stringify(p4_init_cmd))

    AppSettings.DefaultConfigDir := dir_p4_def
    AppSettings.ConfigDir := ""
    AppSettings.config_json_path := ""
    AppSettings.commands_json_path := ""
    AppSettings.config_obj := Map()
    AppSettings.commands_obj := Map()
    StateManager._initialized := false
    StateManager._data := Map()
    AppSettings.Init()

    ; 15a. ExportConfig does NOT flush dirty in-memory commands & respects custom commands filename
    AppSettings.commands_obj["CATPcfPartWkb"].Push(Map("command", "UnsavedDraft", "aliases", ["u1"]))
    exp_res := AppSettings.ExportConfig(dir_p4_exp)
    AssertEq(exp_res.exported_config, true, "ExportConfig exports config.json")
    AssertEq(exp_res.exported_commands, true, "ExportConfig exports custom commands file")
    AssertEq(exp_res.commands_file, "custom_cmds.json", "ExportConfig respects UserConf 命令配置")
    exp_cfg := JSON.parse(FileRead(dir_p4_exp "\config.json", "UTF-8"))
    AssertTrue(!exp_cfg["UserConf"].Has("配置目录") && !exp_cfg["Everything"].Has("Path"), "ExportConfig strips local-only fields")
    exp_cmd := JSON.parse(FileRead(dir_p4_exp "\custom_cmds.json", "UTF-8"))
    AssertEq(exp_cmd["CATPcfPartWkb"].Length, 1, "ExportConfig does NOT flush unsaved memory commands")
    AssertEq(exp_cmd["CATPcfPartWkb"][1]["command"], "DiskCmd", "ExportConfig exports on-disk command")

    self_exp_threw := false
    try AppSettings.ExportConfig(dir_p4_def)
    catch Error as err
        self_exp_threw := true
    AssertTrue(self_exp_threw, "ExportConfig rejects exporting into active ConfigDir")

    ; 15b. SaveConfigDir migrate to empty dir
    AppSettings.commands_obj := JSON.parse(FileRead(dir_p4_def "\custom_cmds.json", "UTF-8"))
    AppSettings.SaveConfigDir(dir_p4_mig, "migrate")
    AssertTrue(AppSettings.PathsEqual(AppSettings.ConfigDir, dir_p4_mig), "SaveConfigDir migrate updates ConfigDir")
    AssertTrue(FileExist(dir_p4_mig "\config.json"), "SaveConfigDir migrate creates sync config.json")
    AssertTrue(FileExist(dir_p4_mig "\custom_cmds.json"), "SaveConfigDir migrate copies custom commands file")
    mig_sync := JSON.parse(FileRead(dir_p4_mig "\config.json", "UTF-8"))
    AssertTrue(!mig_sync["UserConf"].Has("配置目录") && !mig_sync["General"].Has("Startup"), "migrated sync config excludes local fields")
    mig_local := JSON.parse(FileRead(dir_p4_def "\config.json", "UTF-8"))
    AssertTrue(AppSettings.PathsEqual(mig_local["UserConf"]["配置目录"], dir_p4_mig), "local pointer updated on migrate")

    ; 15c. SaveConfigDir load existing dir without overwriting target or clobbering local fields
    exist_sync := Map(
        "UserConf", Map("命令配置", "custom_cmds.json", "配置目录", "\\foreign\bad"),
        "General", Map("Startup", 0, "Theme", "existing_theme"),
        "Everything", Map("Enabled", 0, "Path", "Z:\bad.exe"),
        "EdgeAdvisor", Map("angle_tol_deg", 15.0, "b27_graphic_dir", "Z:\bad_b27"),
        "Updater", Map("Enabled", 1, "Channel", "Preview")
    )
    exist_cmd := Map("CATPcfPartWkb", [Map("command", "ExistCmd", "aliases", ["e1"])])
    _WriteText(dir_p4_exist "\config.json", JSON.stringify(exist_sync))
    _WriteText(dir_p4_exist "\custom_cmds.json", JSON.stringify(exist_cmd))
    AppSettings.SaveConfigDir(dir_p4_exist, "load")
    AssertEq(AppSettings.config_obj["General"]["Theme"], "existing_theme", "SaveConfigDir load adopts target sync theme")
    AssertEq(AppSettings.config_obj["Everything"]["Path"], "D:\local\Ev.exe", "SaveConfigDir load preserves local Everything.Path")
    AssertEq(AppSettings.config_obj["EdgeAdvisor"]["b27_graphic_dir"], "D:\b27_local", "SaveConfigDir load preserves local b27_graphic_dir")
    AssertEq(AppSettings.commands_obj["CATPcfPartWkb"][1]["command"], "ExistCmd", "SaveConfigDir load reloads target commands")
    AssertTrue(AppSettings.PathsEqual(AppSettings.config_obj["UserConf"]["配置目录"], dir_p4_exist), "SaveConfigDir load ignores foreign 配置目录")
    disk_exist_after_load := JSON.parse(FileRead(dir_p4_exist "\config.json", "UTF-8"))
    AssertEq(disk_exist_after_load["General"]["Theme"], "existing_theme", "SaveConfigDir load does not overwrite target config")

    ; 15d. SaveConfigDir overwrite creates .bak and replaces target
    AppSettings.config_obj["General"]["Theme"] := "from_current"
    AppSettings.SaveConfigDir(dir_p4_mig, "overwrite")
    AssertTrue(FileExist(dir_p4_mig "\config.json.bak"), "SaveConfigDir overwrite creates target .bak")
    over_disk := JSON.parse(FileRead(dir_p4_mig "\config.json", "UTF-8"))
    AssertEq(over_disk["General"]["Theme"], "from_current", "SaveConfigDir overwrite replaces target sync config")

    ; 15e. ImportConfig: rejects corrupt without destroying current, single-file & self-copy guards
    dir_p4_bad_imp := temp_root "\p4_bad_imp"
    DirCreate(dir_p4_bad_imp)
    _WriteText(dir_p4_bad_imp "\config.json", "{ bad json")
    imp_bad_threw := false
    try AppSettings.ImportConfig(dir_p4_bad_imp)
    catch Error as err
        imp_bad_threw := true
    AssertTrue(imp_bad_threw, "ImportConfig rejects malformed config.json")
    AssertEq(AppSettings.config_obj["General"]["Theme"], "from_current", "ImportConfig failure keeps current config intact")

    self_imp_threw := false
    try AppSettings.ImportConfig(AppSettings.ConfigDir)
    catch Error as err
        self_imp_threw := true
    AssertTrue(self_imp_threw, "ImportConfig rejects importing from active ConfigDir")

    dir_p4_single := temp_root "\p4_single_imp"
    DirCreate(dir_p4_single)
    _WriteText(dir_p4_single "\custom_cmds.json", JSON.stringify(Map("CATPcfPartWkb", [Map("command", "ImportedCmd", "aliases", ["i1"])])))
    imp_res := AppSettings.ImportConfig(dir_p4_single)
    AssertEq(imp_res.imported_config, false, "ImportConfig single-file reports imported_config=false")
    AssertEq(imp_res.imported_commands, true, "ImportConfig single-file reports imported_commands=true")
    AssertEq(AppSettings.commands_obj["CATPcfPartWkb"][1]["command"], "ImportedCmd", "ImportConfig reloads imported commands")
    AssertTrue(FileExist(AppSettings.commands_json_path ".bak"), "ImportConfig creates .bak for replaced commands file")
    AssertEq(AppSettings.config_obj["Everything"]["Path"], "D:\local\Ev.exe", "ImportConfig keeps local Everything.Path")

    ; -------------------------------------------------------------------------
    ; 16. AppSettings SaveConfigPatch via mock CoreBridge (no local config.json)
    ; -------------------------------------------------------------------------
    dir_core_patch := temp_root "\core_patch"
    if DirExist(dir_core_patch)
        DirDelete(dir_core_patch, true)
    DirCreate(dir_core_patch)
    AppSettings.DefaultConfigDir := dir_core_patch
    AppSettings.ConfigDir := ""
    AppSettings.config_json_path := dir_core_patch "\config.json"
    AppSettings.commands_json_path := dir_core_patch "\commands.json"
    AppSettings.config_obj := Map()
    AppSettings.DetachCoreBridge()
    _MockConfigBridge.available := true
    _MockConfigBridge.calls := []
    _MockConfigBridge.result := { ok: true }
    AppSettings.AttachCoreBridge(_MockConfigBridge())
    AssertTrue(AppSettings.HasCoreBridge(), "AttachCoreBridge registers mock bridge")

    AssertEq(AppSettings.SaveConfigPatch("General", Map("Theme", "dark", "Startup", 1)), true, "core SaveConfigPatch returns true")
    AssertEq(_MockConfigBridge.calls.Length, 1, "core PatchConfig invoked once")
    call1 := _MockConfigBridge.calls[1]
    AssertTrue((call1.sync is Map) && call1.sync["General"]["Theme"] == "dark", "sync routing carries General.Theme")
    AssertTrue(!call1.sync["General"].Has("Startup"), "sync routing excludes General.Startup local field")
    AssertTrue((call1.local is Map) && call1.local["startup"] == 1, "local routing carries General.Startup")
    AssertTrue(!call1.local.Has("Theme"), "local routing excludes General.Theme sync field")
    AssertEq(call1.replace, "", "non-replace patch passes no replace_sections")
    AssertEq(AppSettings.config_obj["General"]["Theme"], "dark", "core SaveConfigPatch updates config_obj sync field")
    AssertEq(AppSettings.config_obj["General"]["Startup"], 1, "core SaveConfigPatch updates config_obj local field")
    AssertTrue(!FileExist(dir_core_patch "\config.json"), "core SaveConfigPatch does not write local config.json")

    AppSettings.config_obj := Map("AutoIME", Map("OldRule", "old.exe", "Enabled", 1))
    _MockConfigBridge.calls := []
    AssertEq(AppSettings.SaveConfigPatch("AutoIME", Map("Enabled", 1, "CAD", "acad.exe"), true), true, "replace SaveConfigPatch returns true")
    AssertEq(_MockConfigBridge.calls.Length, 1, "replace PatchConfig invoked once")
    call2 := _MockConfigBridge.calls[1]
    AssertTrue((call2.sync is Map) && call2.sync["AutoIME"]["CAD"] == "acad.exe", "replace sync routing carries AutoIME section")
    AssertEq(call2.local, "", "replace AutoIME patch has no local fields")
    AssertTrue((call2.replace is Array) && call2.replace.Length == 1 && call2.replace[1] == "AutoIME", "replace_section passes canonical replace_sections")
    AssertEq(AppSettings.config_obj["AutoIME"]["CAD"], "acad.exe", "replace updates config_obj AutoIME")
    AssertTrue(!AppSettings.config_obj["AutoIME"].Has("OldRule"), "replace_section drops removed AutoIME rule in memory")
    AssertTrue(!FileExist(dir_core_patch "\config.json"), "replace SaveConfigPatch does not write local config.json")

    _MockConfigBridge.calls := []
    AssertEq(AppSettings.SaveConfigPatch("通用", Map("DEBUG", 1)), true, "core DEBUG patch returns true")
    AssertEq(_MockConfigBridge.calls.Length, 1, "core DEBUG PatchConfig invoked once")
    AssertEq(_MockConfigBridge.calls[1].sync["general"]["debug"], 1, "DEBUG routes to canonical general.debug")
    AssertEq(AppSettings.config_obj["通用"]["DEBUG"], 1, "DEBUG stored uppercase in config_obj")
    AssertTrue(!AppSettings.config_obj["通用"].Has("Debug"), "DEBUG patch leaves no stray Debug key")
    AssertTrue(!FileExist(dir_core_patch "\config.json"), "DEBUG patch does not write local config.json")

    AppSettings.DetachCoreBridge()
    AssertTrue(!AppSettings.HasCoreBridge(), "DetachCoreBridge clears mock bridge")
} catch Error as err {
    failures.Push("ERROR: " . err.Message)
} finally {
    try DirDelete(temp_root, true)
}

; --- Summary ---
if (failures.Length > 0) {
    for _, line in failures
        FileAppend(line . "`n", "*")
    FileAppend(Format("FAILED: {}/{} assertions failed.`n", failures.Length, total), "*")
    ExitApp(1)
}
FileAppend(Format("PASS: {}/{} assertions passed.`n", total, total), "*")
ExitApp(0)
