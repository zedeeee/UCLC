#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

#Include "..\..\Lib\JSON.ahk"

class AppSettings {
    static Version := "v9.9.9-test"
    static commands_obj := Map()
    static workbench_mapping := Map()
    static CATIA_Bifrost_Module := ""
    static CATIA_Bifrost_Symbol := ""
    static Init_calls := 0
    static Flush_calls := 0
    static Rebuild_calls := 0
    static SaveConfigPatch_calls := 0
    static Flush_should_throw := false
    static SaveConfigPatch_should_throw := false
    static config_obj := Map()
    static DEBUG_I := 0
    static last_patch_section := ""
    static last_patch_map := ""
    static last_patch_replace := false

    static Init() {
        AppSettings.Init_calls += 1
    }

    static _DeepClone(val) {
        t := Type(val)
        if (t == "Map") {
            out := Map()
            for k, v in val
                out[k] := AppSettings._DeepClone(v)
            return out
        }
        if (t == "Array") {
            out := []
            for _, v in val
                out.Push(AppSettings._DeepClone(v))
            return out
        }
        if (t == "Object") {
            out := {}
            for k, v in val.OwnProps()
                out.%k% := AppSettings._DeepClone(v)
            return out
        }
        return val
    }

    static StripEmptyCommandKeys(obj) {
        if (!IsObject(obj))
            return
        for wb, cmdArray in obj {
            if (wb == "_comment" || !IsObject(cmdArray))
                continue
            for cmd in cmdArray {
                if (IsObject(cmd)) {
                    if (cmd.Has("hotkeys") && IsObject(cmd["hotkeys"]) && cmd["hotkeys"].Length == 0)
                        cmd.Delete("hotkeys")
                    if (cmd.Has("aliases") && IsObject(cmd["aliases"]) && cmd["aliases"].Length == 0)
                        cmd.Delete("aliases")
                    if (cmd.Has("args") && IsObject(cmd["args"]) && cmd["args"].Length == 0)
                        cmd.Delete("args")
                    if (cmd.Has("desc") && Trim(cmd["desc"]) == "")
                        cmd.Delete("desc")
                }
            }
        }
    }

    static GetWbName(id, lang := "Simplified_Chinese") {
        if AppSettings.workbench_mapping.Has(id)
            return AppSettings.workbench_mapping[id]
        return id
    }

    static FlushCommands() {
        AppSettings.Flush_calls += 1
        if (AppSettings.Flush_should_throw)
            throw Error("simulated write failure")
        return true
    }

    static RebuildCommandIndexes() {
        AppSettings.Rebuild_calls += 1
    }

    static SaveConfigPatch(section, updates_map, replace_section := false) {
        AppSettings.SaveConfigPatch_calls += 1
        if (AppSettings.SaveConfigPatch_should_throw)
            throw Error("simulated save failure")
        AppSettings.last_patch_section := section
        AppSettings.last_patch_map := AppSettings._DeepClone(updates_map)
        AppSettings.last_patch_replace := replace_section
        if (Type(AppSettings.config_obj) != "Map")
            AppSettings.config_obj := Map()
        sec := String(section)
        if (replace_section) {
            AppSettings.config_obj[sec] := AppSettings._DeepClone(updates_map)
        } else {
            if (!AppSettings.config_obj.Has(sec) || Type(AppSettings.config_obj[sec]) != "Map")
                AppSettings.config_obj[sec] := Map()
            if (Type(updates_map) == "Map") {
                for k, v in updates_map
                    AppSettings.config_obj[sec][k] := AppSettings._DeepClone(v)
            }
        }
        return true
    }
}

class CATIAConnector {
    static configured := ""
    static configure(mod_name, sym_name) {
        CATIAConnector.configured := mod_name . "|" . sym_name
    }
}

#Include "..\..\src\ui\UiCommon.ahk"
#Include "..\..\src\ui\SettingsModel.ahk"
#Include "..\..\src\ui\SettingsShell.ahk"
#Include "..\..\src\ui\pages\AdvancedPage.ahk"

class _MockCoreBridge {
    static available := true
    static saved := []
    static save_result := true
    IsAvailable() {
        return _MockCoreBridge.available
    }
    SaveCommands(cmds) {
        _MockCoreBridge.saved.Push(cmds)
        return _MockCoreBridge.save_result
    }
}

class _MockModuleHost {
    pages := []
    __New(pages_list := "") {
        this.pages := IsObject(pages_list) ? pages_list : []
    }
    ListSettingsPages() {
        return this.pages
    }
}

class _MockSettingsPage extends ISettingsPage {
    page_id := ""
    events := ""
    unsaved := false
    summary := ""
    save_result := true
    flush_result := true
    build_calls := 0
    bind_calls := 0
    load_calls := 0
    activate_calls := 0
    deactivate_calls := 0
    save_calls := 0
    flush_calls := 0
    dispose_calls := 0
    refresh_calls := 0
    rollback_calls := 0
    built_gui := ""
    last_shell := ""

    __New(page_id, events) {
        this.page_id := page_id
        this.events := events
    }

    Build(gui_obj, shell) {
        this.build_calls += 1
        this.built_gui := gui_obj
        this.last_shell := shell
        this.events.Push("build:" . this.page_id)
    }

    Bind(shell) {
        this.bind_calls += 1
        this.last_shell := shell
        this.events.Push("bind:" . this.page_id)
    }

    Load(shell) {
        this.load_calls += 1
        this.last_shell := shell
        this.events.Push("load:" . this.page_id)
    }

    OnActivate(shell) {
        this.activate_calls += 1
        this.events.Push("activate:" . this.page_id)
    }

    OnDeactivate(shell) {
        this.deactivate_calls += 1
        this.events.Push("deactivate:" . this.page_id)
    }

    HasUnsavedChanges() {
        return this.unsaved
    }

    GetUnsavedSummary() {
        return this.summary
    }

    FlushPending() {
        this.flush_calls += 1
        this.events.Push("flush:" . this.page_id)
        return this.flush_result
    }

    Save() {
        this.save_calls += 1
        this.events.Push("save:" . this.page_id)
        return this.save_result
    }

    Rollback() {
        this.rollback_calls += 1
        this.unsaved := false
        this.events.Push("rollback:" . this.page_id)
    }

    Dispose() {
        this.dispose_calls += 1
        this.events.Push("dispose:" . this.page_id)
    }

    RefreshUpdateNotice() {
        this.refresh_calls += 1
        this.events.Push("refresh:" . this.page_id)
    }
}

class _ThrowingBuildPage extends _MockSettingsPage {
    captured_hwnd := 0

    Build(gui_obj, shell) {
        this.build_calls += 1
        this.built_gui := gui_obj
        this.last_shell := shell
        this.captured_hwnd := gui_obj.Hwnd
        this.events.Push("build:" . this.page_id)
        throw Error("simulated Build failure")
    }
}

OnError(_TestOnError)

g_passed := 0
g_failed := 0

_RunAllTests()
FileAppend(Format("[SUMMARY] test_settings_ui_shell: {} passed, {} failed`n", g_passed, g_failed), "*", "UTF-8")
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

_MockFactoryFn() {
    return "factory-result"
}

_CreateMockPage(pages_out, events, page_id) {
    p := _MockSettingsPage(page_id, events)
    pages_out.Push(p)
    return p
}

_MakePageFactory(pages_out, events, page_id) {
    return (*) => _CreateMockPage(pages_out, events, page_id)
}

_CreateThrowingPage(pages_out, events, page_id) {
    p := _ThrowingBuildPage(page_id, events)
    pages_out.Push(p)
    return p
}

_MakeThrowingPageFactory(pages_out, events, page_id) {
    return (*) => _CreateThrowingPage(pages_out, events, page_id)
}

_RunAllTests() {
    _TestUiCommon()
    _TestUiWindowIcon()
    _TestRegistry()
    _TestSettingsModel()
    _TestAdvancedPageDebugKey()
    _TestSettingsShell()
}

_TestUiCommon() {
    AssertEq(format_hotkey_for_display(""), "", "format empty hotkey")
    AssertEq(format_hotkey_for_display("^a"), "Ctrl + A", "format ctrl hotkey")
    AssertEq(format_hotkey_for_display("!+^#f"), "Ctrl + Alt + Shift + Win + F", "format all modifiers")
    AssertEq(format_hotkey_for_display("{F4}"), "{F4}", "format bare key token")

    AssertEq(parse_hotkey_from_display(""), "", "parse empty display")
    AssertEq(parse_hotkey_from_display("Ctrl + A"), "^A", "parse ctrl display")
    AssertEq(parse_hotkey_from_display("Ctrl + Shift + A"), "^+A", "parse ctrl shift display")
    AssertEq(parse_hotkey_from_display("Alt + F4"), "!{F4}", "parse alt multi-char key")
    AssertEq(parse_hotkey_from_display("Win + E"), "#E", "parse win single key")
    AssertEq(parse_hotkey_from_display("Shift + Tab"), "+{Tab}", "parse shift named key")
    AssertEq(parse_hotkey_from_display("Ctrl + {LEFT}"), "^{LEFT}", "parse explicit key token")

    AssertEq(normalize_hotkey_for_cmp(""), "", "normalize empty hotkey")
    AssertEq(normalize_hotkey_for_cmp("^a"), "^a", "normalize symbol hotkey")
    AssertEq(normalize_hotkey_for_cmp("Ctrl + A"), "^a", "normalize display hotkey")
    AssertEq(normalize_hotkey_for_cmp("!+{F4}"), "!+{f4}", "normalize compound hotkey")
    AssertEq(normalize_hotkey_for_cmp("Alt + Shift + F4"), "!+{f4}", "normalize compound display hotkey")
    AssertTrue(normalize_hotkey_for_cmp("^a") != normalize_hotkey_for_cmp("^b"), "distinct hotkeys normalize differently")

    AssertTrue(is_array_equal([], []), "array equal empty")
    AssertTrue(is_array_equal([1, 2, 3], [1, 2, 3]), "array equal ints")
    AssertTrue(!is_array_equal([1, 2], [1, 2, 3]), "array unequal length")
    AssertTrue(!is_array_equal(["a", "b"], ["a", "c"]), "array unequal values")
}

_TestUiWindowIcon() {
    missing_path := A_Temp . "\uclc_no_such_icon_" . DllCall("GetCurrentProcessId", "UInt") . ".ico"
    missing := UiWindowIcon.Apply({ Hwnd: 0 }, missing_path)
    AssertTrue(IsObject(missing) && missing.HasProp("sm") && missing.HasProp("lg"), "UiWindowIcon.Apply returns {sm,lg}")
    AssertEq(missing.sm, 0, "UiWindowIcon.Apply missing icon sm=0")
    AssertEq(missing.lg, 0, "UiWindowIcon.Apply missing icon lg=0")
    UiWindowIcon.Release(missing)
    AssertEq(missing.sm, 0, "UiWindowIcon.Release zeroes sm")
    AssertEq(missing.lg, 0, "UiWindowIcon.Release zeroes lg")

    map_handles := Map("sm", 0, "lg", 0)
    UiWindowIcon.Release(map_handles)
    AssertEq(map_handles["sm"], 0, "UiWindowIcon.Release Map zeroes sm")
    AssertEq(map_handles["lg"], 0, "UiWindowIcon.Release Map zeroes lg")
    UiWindowIcon.Release("")
    AssertTrue(true, "UiWindowIcon.Release non-object safe")

    repo_root := RTrim(RegExReplace(A_LineFile, "\\tests\\unit\\[^\\]+$", ""), "\")
    icon_path := repo_root . "\icon\UCLC.ico"
    AssertTrue(FileExist(icon_path) != "", "UiWindowIcon repo icon exists")
    handles := UiWindowIcon.Apply({ Hwnd: 0 }, icon_path)
    AssertTrue(IsObject(handles) && handles.HasProp("sm") && handles.HasProp("lg"), "UiWindowIcon.Apply real icon returns {sm,lg}")
    AssertTrue(handles.sm != 0, "UiWindowIcon.Apply real icon loads small icon")
    AssertTrue(handles.lg != 0, "UiWindowIcon.Apply real icon loads large icon")
    UiWindowIcon.Release(handles)
    AssertEq(handles.sm, 0, "UiWindowIcon.Release real icon zeroes sm")
    AssertEq(handles.lg, 0, "UiWindowIcon.Release real icon zeroes lg")

    def_handles := UiWindowIcon.Apply({ Hwnd: 0 })
    AssertTrue(IsObject(def_handles) && def_handles.HasProp("sm") && def_handles.HasProp("lg"), "UiWindowIcon.Apply default path returns {sm,lg}")
    UiWindowIcon.Release(def_handles)
    AssertEq(def_handles.sm, 0, "UiWindowIcon default handles sm zeroed")
    AssertEq(def_handles.lg, 0, "UiWindowIcon default handles lg zeroed")

    shell_src := FileRead(repo_root . "\src\ui\SettingsShell.ahk", "UTF-8")
    AssertTrue(InStr(shell_src, "Add(`"Tab3`", `"x10 y10 w530 h405`"") > 0, "SettingsShell Tab3 uses h405")
    AssertTrue(InStr(shell_src, "this.gui.Show(`"w550 h440`")") > 0, "SettingsShell shows at w550 h440")
    AssertTrue(InStr(shell_src, "UiWindowIcon.Apply(this)") > 0, "SettingsShell delegates icon apply to UiWindowIcon")
    AssertTrue(InStr(shell_src, "UiWindowIcon.Release(handles)") > 0, "SettingsShell delegates icon release to UiWindowIcon")
}

_TestRegistry() {
    SettingsPageRegistry.Reset()
    factory := _MockFactoryFn

    SettingsPageRegistry.RegisterTabPage(Map("id", "zeta", "title", "Zeta", "order", 20, "factory", factory))
    SettingsPageRegistry.RegisterTabPage({ id: "beta", title: "Beta", order: 10, factory: factory })
    SettingsPageRegistry.RegisterTabPage({ id: "alpha", title: "Alpha", order: 10, factory: factory })

    tabs := SettingsPageRegistry.ListTabPages()
    AssertEq(tabs.Length, 3, "registry tab count")
    AssertEq(tabs[1].id, "alpha", "registry sorted first by order and id")
    AssertEq(tabs[2].id, "beta", "registry sorted second")
    AssertEq(tabs[3].id, "zeta", "registry sorted third")
    AssertEq(tabs[1].title, "Alpha", "registry keeps title")
    AssertEq(tabs[1].order, 10, "registry keeps order")
    factory_fn := tabs[1].factory
    AssertEq(factory_fn.Call(), "factory-result", "registry keeps callable factory")

    tabs_copy := SettingsPageRegistry.ListTabPages()
    tabs_copy[1] := "mutated"
    tabs_copy.Push("extra")
    tabs_again := SettingsPageRegistry.ListTabPages()
    AssertEq(tabs_again.Length, 3, "registry list returns shallow copy array")
    AssertEq(tabs_again[1].id, "alpha", "registry internal entries unaffected by copy mutation")

    SettingsPageRegistry.RegisterTabPage({ id: "alpha", title: "Alpha Replaced", order: 5, factory: factory })
    tabs_repl := SettingsPageRegistry.ListTabPages()
    AssertEq(tabs_repl.Length, 3, "duplicate id replaces instead of appending")
    AssertEq(tabs_repl[1].id, "alpha", "replaced entry resorted first")
    AssertEq(tabs_repl[1].title, "Alpha Replaced", "replaced entry title updated")
    AssertEq(tabs_repl[1].order, 5, "replaced entry order updated")
    AssertEq(tabs_repl[2].id, "beta", "second entry stable after replacement")
    AssertEq(tabs_repl[3].id, "zeta", "third entry stable after replacement")

    SettingsPageRegistry.RegisterIntegrationPage(Map("id", "int_b", "title", "Int B", "order", 30, "factory", factory))
    SettingsPageRegistry.RegisterIntegrationPage({ id: "int_a", title: "Int A", order: 10, factory: factory })
    ints := SettingsPageRegistry.ListIntegrationPages()
    AssertEq(ints.Length, 2, "integration registry count")
    AssertEq(ints[1].id, "int_a", "integration sorted first")
    AssertEq(ints[2].id, "int_b", "integration sorted second")
    AssertEq(SettingsPageRegistry.ListTabPages().Length, 3, "integration registration does not alter tab registry")

    SettingsPageRegistry.RegisterIntegrationPage({ id: "alpha", title: "Int Alpha", order: 40, factory: factory })
    AssertEq(SettingsPageRegistry.ListTabPages().Length, 3, "same id in integration does not affect tabs")
    AssertEq(SettingsPageRegistry.ListTabPages()[1].title, "Alpha Replaced", "tab alpha stays unchanged")

    SettingsPageRegistry.Reset()
    AssertEq(SettingsPageRegistry.ListTabPages().Length, 0, "Reset clears tab pages")
    AssertEq(SettingsPageRegistry.ListIntegrationPages().Length, 0, "Reset clears integration pages")

    SettingsPageRegistry.RegisterIntegrationPage(Map("id", "int_b", "title", "Int B", "order", 30, "factory", factory))
    SettingsPageRegistry.RegisterIntegrationPage(Map("id", "int_a", "title", "Int A", "order", 10, "factory", factory))
    host_pages := [
        { id: "ext_single", name: "Ext", page: Map("id", "p_single", "title", "Single", "order", 20, "factory", factory) },
        { id: "ext_multi", name: "Multi", page: [
            Map("id", "p_multi_a", "title", "Multi A", "order", 5, "factory", factory),
            { id: "p_multi_b", title: "Multi B", order: 15, factory: factory }
        ] },
        { id: "ext_no_id", name: "Skip", page: Map("title", "NoId", "order", 1, "factory", factory) },
        { id: "ext_no_factory", name: "Skip2", page: Map("id", "p_nofactory", "title", "NoFactory", "order", 2) },
        { id: "ext_repl", name: "Repl", page: Map("id", "int_a", "title", "Replaced A", "order", 7, "factory", factory) }
    ]
    mock_host := _MockModuleHost(host_pages)
    merged := SettingsPageRegistry.ListMergedIntegrationPages(mock_host)
    AssertEq(merged.Length, 5, "merged integration count includes single and array descriptors")
    AssertEq(merged[1].id, "p_multi_a", "merged sorted first")
    AssertEq(merged[2].id, "int_a", "merged replaces matching id")
    AssertEq(merged[2].title, "Replaced A", "merged replacement keeps new title")
    AssertEq(merged[2].order, 7, "merged replacement keeps new order")
    AssertEq(merged[3].id, "p_multi_b", "merged array descriptor included")
    AssertEq(merged[4].id, "p_single", "merged single descriptor included")
    AssertEq(merged[5].id, "int_b", "merged original integration page retained")
    AssertEq(SettingsPageRegistry.ListIntegrationPages().Length, 2, "merged result does not mutate integration registry")
    AssertEq(SettingsPageRegistry.ListIntegrationPages()[1].title, "Int A", "existing integration entry unchanged")
    AssertEq(SettingsPageRegistry.ListMergedIntegrationPages("").Length, 2, "empty module host returns registry pages only")
    AssertEq(SettingsPageRegistry.ListMergedIntegrationPages({ name: "no-method" }).Length, 2, "host without ListSettingsPages ignored")

    SettingsPageRegistry.Reset()
    AssertEq(SettingsPageRegistry.ListTabPages().Length, 0, "final Reset clears tabs")
    AssertEq(SettingsPageRegistry.ListIntegrationPages().Length, 0, "final Reset clears integrations")
}

_TestSettingsModel() {
    AppSettings.commands_obj := Map()
    AppSettings.workbench_mapping := Map("WB1", "零件设计")
    AppSettings.Init_calls := 0
    AppSettings.Flush_calls := 0
    AppSettings.Rebuild_calls := 0
    AppSettings.SaveConfigPatch_calls := 0
    AppSettings.Flush_should_throw := false
    AppSettings.SaveConfigPatch_should_throw := false
    AppSettings.CATIA_Bifrost_Module := ""
    AppSettings.CATIA_Bifrost_Symbol := ""
    _MockCoreBridge.available := true
    _MockCoreBridge.saved := []
    _MockCoreBridge.save_result := true
    CATIAConnector.configured := ""

    AssertEq(SettingsModel.GetCommandSignature("not-an-object"), "", "signature non-object")
    AssertEq(SettingsModel.GetCommandSignature(Map()), "", "signature empty map")
    AssertEq(SettingsModel.GetCommandSignature(Map("command", "Pad")), "Pad", "signature command only")
    AssertEq(SettingsModel.GetCommandSignature(Map("command", "Pad", "args", ["a", "b"])), "Pad|a,b,", "signature with args")
    AssertEq(SettingsModel.GetCommandSignature(Map("command", "Pad", "args", ["a"], "callback", "OnCb")), "Pad|a,|cb:OnCb", "signature args and callback")
    AssertEq(SettingsModel.GetCommandSignature(Map("command", "Pad", "args", [], "callback", "")), "Pad", "signature ignores empty args and callback")
    AssertEq(SettingsModel.GetCommandSignature({ command: "ObjCmd", args: ["x"] }), "ObjCmd|x,", "signature object command")

    m_default := SettingsModel()
    AssertEq(m_default.core_bridge, "", "model default bridge empty")
    AssertEq(m_default.owner_hwnd_fn, "", "model default owner fn empty")
    AssertEq(m_default.original_json_str, "", "model default baseline json empty")
    AssertEq(m_default.original_commands_obj, "", "model default baseline obj empty")
    AssertEq(Type(m_default.parsed_import_data), "Map", "model default import data map")
    AssertEq(m_default.parsed_import_wb_id, "", "model default import wb id empty")
    AssertEq(m_default.import_items.Length, 0, "model default import items empty")
    AssertEq(m_default.GetOwnerHwnd(), 0, "model default owner hwnd 0")

    bridge_obj := { tag: "b" }
    owner_model := SettingsModel(bridge_obj, (*) => 4321)
    AssertEq(owner_model.GetOwnerHwnd(), 4321, "model uses owner hwnd fn")
    AssertEq(owner_model.core_bridge.tag, "b", "model stores core bridge")

    AppSettings.commands_obj := Map("WB1", [Map("command", "Pad", "desc", "Pad Desc", "aliases", ["p"], "hotkeys", ["^1"])])
    m := SettingsModel()
    m.init(false)
    AssertEq(AppSettings.Init_calls, 0, "init(false) does not reload disk")
    AssertTrue(m.original_json_str != "", "baseline json populated")
    AssertEq(Type(m.original_commands_obj), "Map", "baseline object parsed")
    AssertEq(m.check_dirty(AppSettings.commands_obj), false, "clean after init")
    m.init(true)
    AssertEq(AppSettings.Init_calls, 1, "init(true) reloads disk")

    mut := AppSettings._DeepClone(AppSettings.commands_obj)
    mut["WB1"][1]["desc"] := "Pad New"
    AssertEq(m.check_dirty(mut), true, "dirty after desc change")
    sum_mod := m.get_unsaved_changes_summary(mut)
    AssertTrue(InStr(sum_mod, "【工作台: 零件设计】") > 0, "summary has translated wb name")
    AssertTrue(InStr(sum_mod, "* 修改: Pad New") > 0, "summary shows modification")

    added := AppSettings._DeepClone(AppSettings.commands_obj)
    added["WB1"].Push(Map("command", "Pocket", "desc", "Pocket Desc"))
    sum_add := m.get_unsaved_changes_summary(added)
    AssertTrue(InStr(sum_add, "+ 新增: Pocket Desc") > 0, "summary shows addition")

    removed_cmd := Map("WB1", [])
    sum_rm_cmd := m.get_unsaved_changes_summary(removed_cmd)
    AssertTrue(InStr(sum_rm_cmd, "- 删除: Pad Desc") > 0, "summary shows command deletion")

    removed_wb := AppSettings._DeepClone(AppSettings.commands_obj)
    removed_wb.Delete("WB1")
    sum_rm_wb := m.get_unsaved_changes_summary(removed_wb)
    AssertTrue(InStr(sum_rm_wb, "- 整个工作台被移除") > 0, "summary shows workbench removal")

    AppSettings.commands_obj := added
    AssertEq(m.check_dirty(AppSettings.commands_obj), true, "dirty before rollback")
    rebuild_before := AppSettings.Rebuild_calls
    m.rollback_commands()
    AssertEq(AppSettings.Rebuild_calls, rebuild_before + 1, "rollback rebuilds indexes")
    AssertEq(m.check_dirty(AppSettings.commands_obj), false, "rollback restores baseline content")
    AssertEq(AppSettings.commands_obj["WB1"].Length, 1, "rollback restores original command count")

    AppSettings.commands_obj := added
    m.reset_commands_baseline()
    AssertEq(m.check_dirty(AppSettings.commands_obj), false, "reset baseline adopts current object")
    AssertEq(m.original_commands_obj["WB1"].Length, 2, "reset baseline stores new object")

    AppSettings.commands_obj := Map("WB1", [Map("command", "EmptyDesc", "desc", "", "aliases", [])])
    m.reset_commands_baseline()
    AssertEq(m.check_dirty(AppSettings.commands_obj), false, "empty keys stripped in dirty comparison")

    m_empty := SettingsModel()
    AppSettings.commands_obj := Map("WB1", [Map("command", "Keep")])
    m_empty.rollback_commands()
    AssertTrue(AppSettings.commands_obj.Has("WB1"), "rollback without baseline leaves commands untouched")

    alias_obj := Map("WB1", [
        Map("command", "C1", "desc", "First", "aliases", ["AA"]),
        Map("command", "C2", "desc", "Second", "aliases", [" aa "])
    ])
    conflict := "sentinel"
    alias_ok := m.validate_no_duplicates(alias_obj, true, &conflict)
    AssertEq(alias_ok, false, "duplicate alias detected silently")
    AssertTrue(IsObject(conflict), "alias conflict object populated")
    AssertEq(conflict.type, "alias", "alias conflict type")
    AssertEq(conflict.wb_name, "零件设计", "alias conflict wb name")
    AssertEq(conflict.value, "aa", "alias conflict value")
    AssertEq(conflict.first, "First", "alias conflict first command")
    AssertEq(conflict.second, "Second", "alias conflict second command")

    cross_obj := Map(
        "WB1", [Map("command", "C1", "desc", "First", "aliases", ["AA"])],
        "WB2", [Map("command", "C2", "desc", "Second", "aliases", ["AA"])]
    )
    AssertEq(m.validate_no_duplicates(cross_obj, true, &conflict), true, "duplicate alias across workbenches allowed")
    AssertEq(conflict, "", "conflict reset to empty on success")

    empty_alias_obj := Map("WB1", [
        Map("command", "C1", "desc", "First", "aliases", ["", "   "]),
        Map("command", "C2", "desc", "Second", "aliases", [" ", ""])
    ])
    AssertEq(m.validate_no_duplicates(empty_alias_obj, true, &conflict), true, "empty aliases ignored")

    hk_obj := Map("WB1", [
        Map("command", "H1", "desc", "Hot1", "hotkeys", ["Ctrl + A"]),
        Map("command", "H2", "desc", "Hot2", "hotkeys", ["^a"])
    ])
    hk_conflict := ""
    hk_ok := m.validate_no_duplicates(hk_obj, true, &hk_conflict)
    AssertEq(hk_ok, false, "normalized duplicate hotkey detected silently")
    AssertEq(hk_conflict.type, "hotkey", "hotkey conflict type")
    AssertEq(hk_conflict.wb_name, "零件设计", "hotkey conflict wb name")
    AssertEq(hk_conflict.value, "Ctrl + A", "hotkey conflict display value")
    AssertEq(hk_conflict.first, "Hot1", "hotkey conflict first command")
    AssertEq(hk_conflict.second, "Hot2", "hotkey conflict second command")

    hk_distinct_obj := Map("WB1", [
        Map("command", "H1", "desc", "Hot1", "hotkeys", ["^a"]),
        Map("command", "H2", "desc", "Hot2", "hotkeys", ["^b"])
    ])
    AssertEq(m.validate_no_duplicates(hk_distinct_obj, true, &conflict), true, "distinct hotkeys accepted")

    bridge_model := SettingsModel(_MockCoreBridge())
    flush_before := AppSettings.Flush_calls
    rebuild_before := AppSettings.Rebuild_calls
    new_cmds := Map("WB1", [Map("command", "SavedCmd", "desc", "Saved")])
    AssertEq(bridge_model.flush_commands_json(new_cmds, true), true, "flush_commands_json succeeds")
    AssertEq(AppSettings.Flush_calls, flush_before, "successful core bridge save skips AppSettings.FlushCommands dual-write")
    AssertEq(AppSettings.Rebuild_calls, rebuild_before + 1, "successful core bridge save refreshes command indexes")
    AssertTrue(AppSettings.commands_obj.Has("WB1"), "flush assigns AppSettings.commands_obj")
    AssertEq(_MockCoreBridge.saved.Length, 1, "core bridge SaveCommands mirrored")
    AssertTrue(_MockCoreBridge.saved[1].Has("WB1"), "core bridge received commands object")
    AssertEq(bridge_model.GetLastCoreSyncError(), "", "core sync error empty on successful sync")

    _MockCoreBridge.save_result := { ok: false, fallback: true, error: "disk full" }
    flush_before_fb := AppSettings.Flush_calls
    AssertEq(bridge_model.flush_commands_json(new_cmds, true), true, "flush keeps local success when core sync falls back")
    AssertEq(AppSettings.Flush_calls, flush_before_fb + 1, "fallback core sync writes via AppSettings.FlushCommands")
    AssertEq(bridge_model.GetLastCoreSyncError(), "disk full", "flush captures core sync failure error")
    _MockCoreBridge.save_result := true
    flush_before_restore := AppSettings.Flush_calls
    AssertEq(bridge_model.flush_commands_json(new_cmds, true), true, "flush succeeds after core sync restored")
    AssertEq(AppSettings.Flush_calls, flush_before_restore, "restored core sync skips local FlushCommands")
    AssertEq(bridge_model.GetLastCoreSyncError(), "", "core sync error clears on next successful flush")

    _MockCoreBridge.available := false
    saved_before := _MockCoreBridge.saved.Length
    flush_before_unavail := AppSettings.Flush_calls
    AssertEq(bridge_model.flush_commands_json(new_cmds, true), true, "flush succeeds when bridge unavailable")
    AssertEq(AppSettings.Flush_calls, flush_before_unavail + 1, "unavailable bridge falls back to AppSettings.FlushCommands")
    AssertEq(_MockCoreBridge.saved.Length, saved_before, "unavailable bridge not called")
    _MockCoreBridge.available := true

    flush_before2 := AppSettings.Flush_calls
    dup_obj := Map("WB1", [
        Map("command", "D1", "aliases", ["dup"]),
        Map("command", "D2", "aliases", ["dup"])
    ])
    AssertEq(m.flush_commands_json(dup_obj, true), false, "flush rejects duplicates silently")
    AssertEq(AppSettings.Flush_calls, flush_before2, "duplicate flush does not call FlushCommands")

    AppSettings.Flush_should_throw := true
    flush_before3 := AppSettings.Flush_calls
    AssertEq(m.flush_commands_json(new_cmds, true), false, "flush write error returns false silently")
    AssertEq(AppSettings.Flush_calls, flush_before3 + 1, "flush attempted write before error")
    AppSettings.Flush_should_throw := false

    AppSettings.CATIA_Bifrost_Module := "OldMod"
    AppSettings.CATIA_Bifrost_Symbol := "OldSym"
    AppSettings.SaveConfigPatch_calls := 0
    AssertEq(m.save_bifrost_params("  NewMod  ", " NewSym ", true), true, "save_bifrost_params succeeds")
    AssertEq(AppSettings.CATIA_Bifrost_Module, "NewMod", "bifrost module trimmed and saved")
    AssertEq(AppSettings.CATIA_Bifrost_Symbol, "NewSym", "bifrost symbol trimmed and saved")
    AssertEq(CATIAConnector.configured, "NewMod|NewSym", "bifrost connector configured")
    AssertEq(AppSettings.SaveConfigPatch_calls, 1, "bifrost config patch called")
    AppSettings.SaveConfigPatch_should_throw := true
    AssertEq(m.save_bifrost_params("BadMod", "BadSym", true), false, "save_bifrost_params failure returns false silently")
    AssertEq(AppSettings.CATIA_Bifrost_Module, "NewMod", "bifrost failure restores module")
    AssertEq(AppSettings.CATIA_Bifrost_Symbol, "NewSym", "bifrost failure restores symbol")
    AppSettings.SaveConfigPatch_should_throw := false

    AppSettings.commands_obj := Map("WBT", [
        Map("command", "CmdEq", "desc", "SameTitle"),
        Map("command", "CmdTitle", "desc", "OldTitle"),
        Map("command", "OldCmd", "desc", "TitleForCopy"),
        Map("command", "CompositeArgs", "desc", "CompArgs", "args", ["a", "b"]),
        Map("command", "CompositeCb", "desc", "CompCb", "callback", "OnCb")
    ])
    m.parsed_import_data := Map(
        "CmdEq", "SameTitle",
        "CmdTitle", "NewTitle",
        "NewId", "TitleForCopy",
        "BrandNew", "FreshTitle",
        "CompositeArgs", "CompArgs",
        "CompositeCb", "CompCb",
        "AnotherId", "CompArgs"
    )
    items := m.calculate_import_diff("WBT")
    AssertEq(items.Length, 7, "import diff emits all parsed commands")
    AssertEq(m.import_items.Length, 7, "import items stored on model")
    by_imp := Map()
    for item in items
        by_imp[item.imported_id] := item
    AssertEq(by_imp["CmdEq"].action, "=", "diff action = for same id and title")
    AssertEq(by_imp["CmdEq"].local_id, "CmdEq", "diff = local id")
    AssertEq(by_imp["CmdEq"].title, "SameTitle", "diff = title")
    AssertEq(by_imp["CmdTitle"].action, "T", "diff action T for title change")
    AssertEq(by_imp["CmdTitle"].local_id, "CmdTitle", "diff T local id")
    AssertEq(by_imp["CmdTitle"].title, "NewTitle", "diff T imported title")
    AssertEq(by_imp["NewId"].action, "C", "diff action C for copied command")
    AssertEq(by_imp["NewId"].local_id, "OldCmd", "diff C local id")
    AssertEq(by_imp["NewId"].title, "TitleForCopy", "diff C title")
    AssertEq(by_imp["BrandNew"].action, "+", "diff action + for new command")
    AssertEq(by_imp["BrandNew"].local_id, "", "diff + local id empty")
    AssertEq(by_imp["BrandNew"].title, "FreshTitle", "diff + title")
    AssertEq(by_imp["CompositeArgs"].action, "+", "composite command with args protected from id match")
    AssertEq(by_imp["CompositeArgs"].local_id, "", "composite id mismatch has empty local id")
    AssertEq(by_imp["CompositeCb"].action, "+", "composite command with callback protected from id match")
    AssertEq(by_imp["AnotherId"].action, "+", "composite command protected from title match")
    AssertEq(by_imp["AnotherId"].local_id, "", "composite title mismatch has empty local id")

    tmp_path := A_Temp . "\uclc_settings_ui_import_" . DllCall("GetCurrentProcessId", "UInt") . "_" . A_TickCount . ".txt"
    f := FileOpen(tmp_path, "w", "UTF-8-RAW")
    f.Write("Workshop Exposition of WBX`nTitle=Pad`nId=123`nTitle=Pocket`nId = 456`n")
    f.Close()
    try {
        parsed_res := m.parse_import_file(tmp_path)
        AssertEq(parsed_res.wb_id, "WBX", "parse_import_file wb id")
        AssertEq(m.parsed_import_wb_id, "WBX", "parse_import_file stores wb id")
        AssertTrue(parsed_res.data.Has("123") && parsed_res.data["123"] == "Pad", "parse_import_file first command")
        AssertTrue(parsed_res.data.Has("456") && parsed_res.data["456"] == "Pocket", "parse_import_file second command")
    } finally {
        try FileDelete(tmp_path)
    }

    m.parsed_import_data := Map()
    empty_items := m.calculate_import_diff("WBT")
    AssertEq(empty_items.Length, 0, "import diff empty data returns empty")
    AssertEq(m.import_items.Length, 0, "import diff empty clears import_items")
}

_TestAdvancedPageDebugKey() {
    AppSettings.config_obj := Map("通用", Map("Debug", 0))
    AppSettings.DEBUG_I := 0
    AppSettings.SaveConfigPatch_calls := 0
    AppSettings.SaveConfigPatch_should_throw := false
    AppSettings.last_patch_section := ""
    AppSettings.last_patch_map := ""
    AppSettings.last_patch_replace := false

    page := AdvancedPage()
    page._loading_settings := false
    page.shell := { IsValid: (*) => true, ShowModalMsgBox: (*) => "OK" }
    page.chk_debug := { Value: 1 }
    page.OnDebugClick()

    AssertEq(AppSettings.SaveConfigPatch_calls, 1, "AdvancedPage OnDebugClick calls SaveConfigPatch once")
    AssertEq(AppSettings.last_patch_section, "通用", "AdvancedPage patches 通用 section")
    AssertTrue((AppSettings.last_patch_map is Map) && AppSettings.last_patch_map.Has("DEBUG"), "AdvancedPage patches uppercase DEBUG key")
    AssertTrue(!AppSettings.last_patch_map.Has("Debug"), "AdvancedPage patch does not use stray Debug key")
    AssertEq(AppSettings.last_patch_map["DEBUG"], 1, "AdvancedPage DEBUG patch value")
    AssertTrue(AppSettings.config_obj["通用"].Has("DEBUG") && AppSettings.config_obj["通用"]["DEBUG"] == 1, "AdvancedPage updates config_obj DEBUG via SaveConfigPatch")
    AssertEq(AppSettings.DEBUG_I, 1, "AdvancedPage updates DEBUG_I scalar")
    AssertEq(AppSettings.last_patch_replace, false, "AdvancedPage DEBUG patch is incremental")
}

_TestSettingsShell() {
    AppSettings.commands_obj := Map()
    AppSettings.workbench_mapping := Map()
    AppSettings.Init_calls := 0
    AppSettings.Flush_calls := 0
    AppSettings.Flush_should_throw := false
    SettingsPageRegistry.Reset()
    SettingsShell.instance := ""
    SettingsShell.SetCoreBridge("")
    SettingsShell.SetIntelClient("")
    SettingsShell.SetEdgeClient("")
    SettingsShell.SetModuleHost("")

    mock_bridge := { name: "bridge" }
    mock_intel := { name: "intel" }
    mock_edge := { name: "edge" }
    mock_host := _MockModuleHost([])
    SettingsShell.SetCoreBridge(mock_bridge)
    SettingsShell.SetIntelClient(mock_intel)
    SettingsShell.SetEdgeClient(mock_edge)
    SettingsShell.SetModuleHost(mock_host)
    AssertEq(SettingsShell.GetCoreBridge().name, "bridge", "static core bridge getter")
    AssertEq(SettingsShell.GetIntelClient().name, "intel", "static intel client getter")
    AssertEq(SettingsShell.GetEdgeClient().name, "edge", "static edge client getter")
    AssertTrue(HasMethod(SettingsShell.GetModuleHost(), "ListSettingsPages"), "static module host getter")

    events := []
    created := []
    SettingsPageRegistry.RegisterTabPage(Map("id", "p1", "title", "Page One", "order", 10, "factory", _MakePageFactory(created, events, "p1")))
    SettingsPageRegistry.RegisterTabPage({ id: "p2", title: "Page Two", order: 20, factory: _MakePageFactory(created, events, "p2") })
    shell := SettingsShell("", { headless: true, version: "vtest" })

    AssertTrue(shell.IsValid(), "shell valid after headless construction")
    AssertTrue(IsObject(shell.gui) && IsObject(shell.view), "shell exposes gui and view alias")
    AssertEq(shell.GetHwnd(), shell.gui.Hwnd, "GetHwnd returns gui hwnd")
    AssertEq(SettingsShell.GetActiveHwnd(), shell.GetHwnd(), "GetActiveHwnd returns shell hwnd")
    AssertTrue(IsObject(SettingsShell.instance), "shell self-registers as instance")
    AssertEq(SettingsShell.instance.GetHwnd(), shell.GetHwnd(), "static instance matches shell")
    AssertEq(shell.GetCoreBridge().name, "bridge", "shell inherits static core bridge")
    AssertEq(shell.GetIntelClient().name, "intel", "shell inherits static intel client")
    AssertEq(shell.GetEdgeClient().name, "edge", "shell inherits static edge client")
    AssertTrue(IsObject(shell.GetModuleHost()) && HasMethod(shell.GetModuleHost(), "ListSettingsPages"), "shell inherits static module host")
    AssertEq(shell.model.GetOwnerHwnd(), shell.GetHwnd(), "model owner hwnd bound to shell")
    AssertEq(shell.model.original_json_str, "", "headless shell skips model baseline init")
    AssertEq(AppSettings.Init_calls, 0, "headless shell does not call AppSettings.Init")

    AssertEq(events.Length, 6, "two pages emit build/bind/load events")
    AssertEq(events[1], "build:p1", "page1 build first")
    AssertEq(events[2], "bind:p1", "page1 bind second")
    AssertEq(events[3], "load:p1", "page1 load third")
    AssertEq(events[4], "build:p2", "page2 build fourth")
    AssertEq(events[5], "bind:p2", "page2 bind fifth")
    AssertEq(events[6], "load:p2", "page2 load sixth")
    AssertEq(created.Length, 2, "two pages instantiated")
    page1 := created[1]
    page2 := created[2]
    AssertEq(shell.pages.Length, 2, "shell pages mounted")
    AssertEq(shell.GetPage("p1").page_id, "p1", "GetPage p1")
    AssertEq(shell.GetPage("p2").page_id, "p2", "GetPage p2")
    AssertEq(shell.GetPage("missing"), "", "GetPage missing returns empty")
    AssertEq(page1.build_calls, 1, "page1 Build called once")
    AssertEq(page1.bind_calls, 1, "page1 Bind called once")
    AssertEq(page1.load_calls, 1, "page1 Load called once")
    AssertEq(page1.built_gui.Hwnd, shell.gui.Hwnd, "page Build receives gui")
    AssertEq(page1.last_shell.GetHwnd(), shell.GetHwnd(), "page methods receive shell")
    AssertEq(shell.active_tab_idx, 1, "initial active tab is 1")

    while (events.Length > 0)
        events.Pop()
    AssertEq(shell.SwitchTab(2), true, "SwitchTab(2) succeeds")
    AssertEq(shell.active_tab_idx, 2, "active tab updated to 2")
    AssertEq(shell.GetActivePage().page_id, "p2", "active page is p2")
    AssertEq(events.Length, 2, "SwitchTab emits deactivate and activate")
    AssertEq(events[1], "deactivate:p1", "previous page deactivated first")
    AssertEq(events[2], "activate:p2", "next page activated second")
    AssertEq(page1.deactivate_calls, 1, "page1 OnDeactivate count")
    AssertEq(page2.activate_calls, 1, "page2 OnActivate count")
    AssertEq(shell.SwitchTab(99), false, "SwitchTab out of range fails")
    AssertEq(shell.active_tab_idx, 2, "out of range keeps active tab")
    AssertEq(shell.SwitchTab(0), false, "SwitchTab zero fails")
    while (events.Length > 0)
        events.Pop()
    AssertEq(shell.SwitchTab(1), true, "SwitchTab(1) succeeds")
    AssertEq(events.Length, 2, "switch back emits two events")
    AssertEq(events[1], "deactivate:p2", "p2 deactivated on switch back")
    AssertEq(events[2], "activate:p1", "p1 activated on switch back")
    AssertEq(page1.activate_calls, 1, "page1 OnActivate count")
    AssertEq(page2.deactivate_calls, 1, "page2 OnDeactivate count")

    shell.model.reset_commands_baseline()
    AssertEq(shell.HasUnsavedChanges(), false, "clean shell not dirty")
    page1.unsaved := true
    page1.summary := "page1 modified"
    AssertEq(shell.HasUnsavedChanges(), true, "page1 dirty triggers HasUnsavedChanges")
    AssertTrue(InStr(shell.GetUnsavedSummary(), "page1 modified") > 0, "page1 summary included")
    page1.unsaved := false
    page1.summary := ""
    page2.unsaved := true
    page2.summary := "page2 modified"
    AssertEq(shell.HasUnsavedChanges(), true, "page2 dirty triggers HasUnsavedChanges")
    AssertTrue(InStr(shell.GetUnsavedSummary(), "page2 modified") > 0, "page2 summary included")
    page2.unsaved := false
    page2.summary := ""
    AssertEq(shell.HasUnsavedChanges(), false, "clean pages not dirty")
    AppSettings.commands_obj := Map("WB1", [Map("command", "NewCmd", "desc", "New Cmd")])
    AssertEq(shell.HasUnsavedChanges(), true, "model dirty triggers HasUnsavedChanges")
    AssertTrue(InStr(shell.GetUnsavedSummary(), "新增: New Cmd") > 0, "model summary included")

    AppSettings.commands_obj := Map("WB1", [Map("command", "OrigCmd", "desc", "Orig")])
    shell.model.reset_commands_baseline()
    AssertEq(shell.HasUnsavedChanges(), false, "baseline reset clears dirty state")
    while (events.Length > 0)
        events.Pop()
    flush_before := AppSettings.Flush_calls
    AssertEq(shell.SaveAllChanges(), true, "SaveAllChanges clean succeeds")
    AssertEq(events.Length, 4, "SaveAllChanges emits flush then save per page")
    AssertEq(events[1], "flush:p1", "flush p1 first")
    AssertEq(events[2], "flush:p2", "flush p2 second")
    AssertEq(events[3], "save:p1", "save p1 third")
    AssertEq(events[4], "save:p2", "save p2 fourth")
    AssertEq(AppSettings.Flush_calls, flush_before, "clean SaveAllChanges skips command flush")
    AssertEq(page1.save_calls, 1, "page1 Save called")
    AssertEq(page2.save_calls, 1, "page2 Save called")

    AppSettings.commands_obj := Map("WB1", [Map("command", "ChangedCmd", "desc", "Changed")])
    AssertEq(shell.HasUnsavedChanges(), true, "dirty commands detected before save")
    flush_before2 := AppSettings.Flush_calls
    AssertEq(shell.SaveAllChanges(), true, "SaveAllChanges flushes dirty commands")
    AssertEq(AppSettings.Flush_calls, flush_before2 + 1, "commands flushed to AppSettings")
    AssertEq(shell.model.check_dirty(AppSettings.commands_obj), false, "baseline reset after dirty save")
    AssertEq(shell.HasUnsavedChanges(), false, "no unsaved changes after save")
    AssertEq(page1.save_calls, 2, "page1 Save called again")
    AssertEq(page2.save_calls, 2, "page2 Save called again")

    page1.flush_result := false
    save_before := page1.save_calls
    AssertEq(shell.SaveAllChanges(), false, "SaveAllChanges fails when FlushPending false")
    AssertEq(page1.save_calls, save_before, "page Save not called after FlushPending failure")
    page1.flush_result := true
    page2.save_result := false
    AssertEq(shell.SaveAllChanges(), false, "SaveAllChanges fails when page Save false")
    page2.save_result := true

    r1_before := page1.refresh_calls
    r2_before := page2.refresh_calls
    AssertEq(SettingsShell.RefreshUpdateNotice(), 2, "RefreshUpdateNotice routes to both pages")
    AssertEq(page1.refresh_calls, r1_before + 1, "page1 RefreshUpdateNotice called")
    AssertEq(page2.refresh_calls, r2_before + 1, "page2 RefreshUpdateNotice called")
    AssertEq(SettingsController.RefreshUpdateNotice(), 2, "compat controller forwards RefreshUpdateNotice")
    AssertEq(page1.refresh_calls, r1_before + 2, "page1 RefreshUpdateNotice compat count")

    SettingsController.instance := shell
    AssertTrue(IsObject(SettingsShell.instance) && SettingsShell.instance.GetHwnd() == shell.GetHwnd(), "SettingsController.instance setter syncs shell")
    AssertTrue(IsObject(SettingsController.instance) && SettingsController.instance.GetHwnd() == shell.GetHwnd(), "SettingsController.instance getter reads shell")

    p1_flush_before := page1.flush_calls
    p2_flush_before := page2.flush_calls
    p1_dispose_before := page1.dispose_calls
    p2_dispose_before := page2.dispose_calls
    shell.Dispose()
    AssertEq(shell.IsValid(), false, "Dispose invalidates shell")
    AssertEq(shell.GetHwnd(), 0, "disposed shell GetHwnd is 0")
    AssertEq(page1.flush_calls, p1_flush_before + 1, "Dispose flushes pending page1")
    AssertEq(page2.flush_calls, p2_flush_before + 1, "Dispose flushes pending page2")
    AssertEq(page1.dispose_calls, p1_dispose_before + 1, "Dispose calls page1 Dispose")
    AssertEq(page2.dispose_calls, p2_dispose_before + 1, "Dispose calls page2 Dispose")
    AssertEq(SettingsShell.GetActiveHwnd(), 0, "GetActiveHwnd 0 after dispose")
    AssertEq(SettingsShell.instance, "", "Dispose clears static instance")
    shell.Dispose()
    AssertEq(page1.flush_calls, p1_flush_before + 1, "second Dispose does not flush page1 again")
    AssertEq(page2.flush_calls, p2_flush_before + 1, "second Dispose does not flush page2 again")
    AssertEq(page1.dispose_calls, p1_dispose_before + 1, "second Dispose does not dispose page1 again")
    AssertEq(page2.dispose_calls, p2_dispose_before + 1, "second Dispose does not dispose page2 again")

    SettingsPageRegistry.Reset()
    opt_bridge := { name: "opt_bridge" }
    opt_intel := { name: "opt_intel" }
    opt_edge := { name: "opt_edge" }
    opt_host := _MockModuleHost([
        { id: "opt", name: "Opt", page: Map("id", "opt_page", "title", "Opt Page", "order", 1, "factory", _MockFactoryFn) }
    ])
    shell2 := SettingsShell("", { headless: true, core_bridge: opt_bridge, intel_client: opt_intel, edge_client: opt_edge, module_host: opt_host, version: "vopt" })
    AssertTrue(shell2.IsValid(), "second shell valid")
    AssertEq(shell2.pages.Length, 0, "empty registry yields zero pages")
    AssertEq(shell2.GetCoreBridge().name, "opt_bridge", "opts core bridge overrides static")
    AssertEq(shell2.GetIntelClient().name, "opt_intel", "opts intel client overrides static")
    AssertEq(shell2.GetEdgeClient().name, "opt_edge", "opts edge client overrides static")
    AssertTrue(IsObject(shell2.GetModuleHost()) && HasMethod(shell2.GetModuleHost(), "ListSettingsPages"), "opts module host propagated")
    AssertEq(shell2.GetModuleHost().ListSettingsPages().Length, 1, "opts module host callable")
    AssertEq(shell2.model.GetOwnerHwnd(), shell2.GetHwnd(), "second model owner bound to shell")
    hwnd2 := shell2.GetHwnd()
    shell2.Dispose()
    AssertEq(shell2.IsValid(), false, "second shell disposed")
    AssertEq(SettingsShell.instance, "", "second shell clears instance")
    AssertTrue(hwnd2 != 0, "second shell had valid hwnd before dispose")

    SettingsPageRegistry.Reset()
    SettingsShell.instance := ""
    fail_events := []
    fail_created := []
    SettingsPageRegistry.RegisterTabPage({ id: "fail_ok", title: "Fail OK", order: 10, factory: _MakePageFactory(fail_created, fail_events, "fail_ok") })
    SettingsPageRegistry.RegisterTabPage({ id: "fail_bad", title: "Fail Bad", order: 20, factory: _MakeThrowingPageFactory(fail_created, fail_events, "fail_bad") })
    fail_threw := false
    try {
        SettingsShell("", { headless: true, version: "vfail" })
    } catch {
        fail_threw := true
    }
    AssertEq(fail_threw, true, "shell constructor rethrows page Build failure")
    AssertEq(SettingsShell.instance, "", "failed shell construction does not leave dangling instance")
    AssertEq(SettingsShell.GetActiveHwnd(), 0, "failed shell construction leaves no active window")
    AssertEq(fail_created.Length, 2, "failing shell instantiated pages before abort")
    if (fail_created.Length >= 2) {
        AssertTrue(fail_created[2].captured_hwnd != 0, "failing shell created GUI before Build failure")
        AssertEq(WinExist("ahk_id " . fail_created[2].captured_hwnd), 0, "failed shell destroys partially created GUI")
        AssertEq(fail_created[1].dispose_calls, 1, "failed shell disposes already built page")
    }

    SettingsPageRegistry.Reset()
    SettingsShell.instance := ""
    closed_events := []
    closed_created := []
    SettingsPageRegistry.RegisterTabPage({ id: "close1", title: "Close1", order: 10, factory: _MakePageFactory(closed_created, closed_events, "close1") })
    shell3 := SettingsShell("", { headless: true, version: "vclose" })
    cpage := closed_created[1]
    shell3._closed_via_on_close := true
    c_flush_before := cpage.flush_calls
    c_dispose_before := cpage.dispose_calls
    shell3.Dispose()
    AssertEq(cpage.flush_calls, c_flush_before, "_closed_via_on_close Dispose does not double-flush")
    AssertEq(cpage.dispose_calls, c_dispose_before + 1, "_closed_via_on_close Dispose still calls page Dispose")
    AssertEq(SettingsShell.instance, "", "_closed_via_on_close Dispose clears instance")

    SettingsPageRegistry.Reset()
    SettingsShell.instance := ""
    oc_events := []
    oc_created := []
    SettingsPageRegistry.RegisterTabPage({ id: "close2", title: "Close2", order: 10, factory: _MakePageFactory(oc_created, oc_events, "close2") })
    shell4 := SettingsShell("", { headless: true, version: "vclose2" })
    ocpage := oc_created[1]
    oc_flush_before := ocpage.flush_calls
    oc_dispose_before := ocpage.dispose_calls
    AssertEq(shell4.OnClose(), false, "clean OnClose allows close")
    AssertEq(ocpage.flush_calls, oc_flush_before + 1, "clean OnClose flushes pending once")
    AssertEq(ocpage.dispose_calls, oc_dispose_before + 1, "clean OnClose disposes page")
    AssertEq(shell4._closed_via_on_close, true, "OnClose marks closed_via_on_close")
    AssertEq(SettingsShell.instance, "", "OnClose clears static instance")
    SettingsPageRegistry.Reset()
}
