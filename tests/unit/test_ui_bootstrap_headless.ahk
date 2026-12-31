#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

#Include "..\..\Lib\UCLC_Trace.ahk"
#Include "..\..\Lib\UCLC_System.ahk"
#Include "..\..\Lib\UCLC_WinWheel.ahk"
#Include "..\..\Lib\CATIA_Connector.ahk"
#Include "..\..\Lib\UCLC_PEFactoryFinder.ahk"
#Include "..\..\Lib\UCLC_Core.ahk"
#Include "..\..\src\shell\ShellBootstrap.ahk"
#Include "..\..\Lib\HUD\DpiMonitorHelper.ahk"
#Include "..\..\Lib\HUD\GdipLayeredRenderer.ahk"
#Include "..\..\Lib\HUD\BlindTypingInput.ahk"
#Include "..\..\Lib\UCLC_Actions.ahk"
#Include "..\..\src\ui\UiBootstrap.ahk"
#Include "..\..\Lib\UCLC_Updater.ahk"

; 仅用于满足 DesktopExtrasPages 内 UCLCApp.SyncDesktopExtras() 的静态引用，
; 避免在无头单测中引入 InputShell.ahk 的热键定义。
class UCLCApp {
    static SyncDesktopExtras() {
        return { ok: true }
    }
}

class _MockResidentTarget {
    _specs := ""

    __New(specs) {
        this._specs := specs
    }

    GetSettingsPage() {
        return this._specs
    }
}

class _MockResidentNoPage {
}

OnError(_TestOnError)

g_passed := 0
g_failed := 0
g_temp_config_dir := ""

_RunAllTests()
FileAppend(Format("[SUMMARY] test_ui_bootstrap_headless: {} passed, {} failed`n", g_passed, g_failed), "*", "UTF-8")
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
    msg := err.File . ":" . err.Line . " " . err.Message
    FileAppend("[ERROR] " . msg . "`n", "*", "UTF-8")
    ExitApp(1)
    return 1
}

_ResolveRepoRoot() {
    return RTrim(RegExReplace(A_LineFile, "\\tests\\unit\\[^\\]+$", ""), "\")
}

_JoinIds(list) {
    out := ""
    for entry in list {
        id := ""
        if (entry is Map) {
            id := entry.Has("id") ? String(entry["id"]) : ""
        } else if (IsObject(entry) && HasProp(entry, "id")) {
            id := String(entry.id)
        }
        out .= (out == "" ? "" : ",") . id
    }
    return out
}

_SetAppSetting(name, value) {
    try AppSettings.%name% := value
}

_InitAppSettingsMemory() {
    global g_temp_config_dir
    g_temp_config_dir := A_Temp . "\uclc_ui_bootstrap_headless_" . DllCall("GetCurrentProcessId", "UInt") . "_" . A_TickCount
    try DirCreate(g_temp_config_dir)

    ; 将配置根目录重定向到进程独立临时目录，绝不触碰真实 %AppData%\UCLC。
    _SetAppSetting("DefaultConfigDir", g_temp_config_dir)
    _SetAppSetting("ConfigDir", "")
    _SetAppSetting("Version", "v3.5-test")
    _SetAppSetting("commands_obj", Map())
    _SetAppSetting("config_obj", Map())
    _SetAppSetting("workbench_mapping", Map())
    _SetAppSetting("workbench_list", Map())
    _SetAppSetting("alias_obj", Map())
    _SetAppSetting("hotkey_obj", Map())

    _SetAppSetting("HUD_Enabled", 0)
    _SetAppSetting("HUD_FontSize", 12)
    _SetAppSetting("HUD_InputTransparency", 127)
    _SetAppSetting("HUD_ListTransparency", 242)
    _SetAppSetting("HUD_HoverTransparency", 0)
    _SetAppSetting("HUD_TextHint", 5)
    _SetAppSetting("HUD_DockMode", "cursor")
    _SetAppSetting("HUD_BottomInputTransparency", 90)
    _SetAppSetting("HUD_BottomListTransparency", 200)
    _SetAppSetting("HUD_BottomHoverTransparency", 10)

    _SetAppSetting("CATIA_Engine_Mode", "legacy")
    _SetAppSetting("CATIA_Use_COM", 0)
    _SetAppSetting("CATIA_COM_Workbench", 0)
    _SetAppSetting("CATIA_Bifrost_Module", "")
    _SetAppSetting("CATIA_Bifrost_Symbol", "")

    _SetAppSetting("Updater_Enabled", 0)
    _SetAppSetting("Updater_Channel", "Release")

    _SetAppSetting("AutoIME_Enabled", 0)
    _SetAppSetting("Everything_Enabled", 0)
    _SetAppSetting("Everything_Path", "")
    _SetAppSetting("Everything_Hotkey", "")
    _SetAppSetting("Calc_Enabled", 0)
    _SetAppSetting("Calc_Hotkey", "")
    _SetAppSetting("Volume_Enabled", 0)
    _SetAppSetting("DesktopShortcut_Enabled", 0)
    _SetAppSetting("Startup_Enabled", 0)
    _SetAppSetting("Debug", 0)
    _SetAppSetting("DEBUG_I", 0)
}

_CleanupTempDir() {
    global g_temp_config_dir
    try AppSettings.FlushPendingConfig()
    if (g_temp_config_dir != "" && DirExist(g_temp_config_dir))
        try DirDelete(g_temp_config_dir, true)
}

_RunAllTests() {
    _InitAppSettingsMemory()
    _TestBlueprintInvariants()
    boot := _TestUiBootstrapIntegration()
    _TestSettingsShellHeadless(boot)
    _CleanupTempDir()
}

_TestBlueprintInvariants() {
    repo_root := _ResolveRepoRoot()

    AssertTrue(FileExist(repo_root . "\Lib\UCLC_UI.ahk") == "", "retired Lib/UCLC_UI.ahk must not exist")

    ucpl_path := repo_root . "\UCLC.ahk"
    AssertTrue(FileExist(ucpl_path) != "", "UCLC.ahk exists")
    ucpl_text := FileRead(ucpl_path, "UTF-8")
    trimmed := RegExReplace(ucpl_text, "[\r\n]+$", "")
    line_count := StrLen(RegExReplace(trimmed, "[^\n]", "")) + 1
    AssertTrue(line_count > 0 && line_count < 80, "UCLC.ahk line count < 80 (actual=" . line_count . ")")
    AssertEq(InStr(ucpl_text, "UCLC_UI.ahk"), 0, "UCLC.ahk must not reference retired Lib/UCLC_UI.ahk")
    AssertEq(InStr(ucpl_text, "UiBootstrap.ahk"), 0, "UCLC.ahk must not include UiBootstrap.ahk")
    AssertEq(InStr(ucpl_text, "CatiaEdgeAdvisor.ahk"), 0, "UCLC.ahk must not include CatiaEdgeAdvisor.ahk")
    AssertTrue(InStr(ucpl_text, "SubprocessHost.ahk") > 0, "UCLC.ahk includes SubprocessHost.ahk")
    AssertTrue(InStr(ucpl_text, "InputShell.ahk") > 0, "UCLC.ahk includes InputShell.ahk")

    settings_path := repo_root . "\UCLC_Settings.ahk"
    AssertTrue(FileExist(settings_path) != "", "UCLC_Settings.ahk exists")
    if FileExist(settings_path) {
        settings_text := FileRead(settings_path, "UTF-8")
        AssertTrue(InStr(settings_text, "UiBootstrap.ahk") > 0, "UCLC_Settings.ahk includes UiBootstrap.ahk")
    }
}

_TestUiBootstrapIntegration() {
    boot := UclcShellBootstrap()
    UiBootstrap.BindDesktopExtrasPages(DesktopExtrasModule)

    host_pages := boot.host.ListSettingsPages()
    AssertEq(host_pages.Length, 1, "module host exposes DesktopExtras settings page entry")
    if (host_pages.Length >= 1) {
        AssertEq(host_pages[1].id, DesktopExtrasModule.MODULE_ID, "host settings page entry id")
        page_field := host_pages[1].page
        AssertEq(Type(page_field), "Array", "DesktopExtras GetSettingsPage returns descriptor array")
        if (Type(page_field) == "Array") {
            AssertEq(page_field.Length, 2, "DesktopExtras exposes exactly 2 page specs")
            if (page_field.Length >= 2) {
                AssertEq(page_field[1].id, "everything", "DesktopExtras first spec id")
                AssertEq(page_field[2].id, "system_hotkeys", "DesktopExtras second spec id")
            }
        }
    }

    mock_specs := [Map("id", "mock_page", "title", "Mock Page", "order", 99, "factory", (*) => "")]
    mock_target := _MockResidentTarget(mock_specs)
    adapter := ActionModuleAdapter(Map("id", "mock.resident", "name", "Mock Resident"), mock_target)
    forwarded := adapter.GetSettingsPage()
    AssertTrue(IsObject(forwarded) && ObjPtr(forwarded) == ObjPtr(mock_specs), "ActionModuleAdapter forwards target.GetSettingsPage()")
    AssertEq(forwarded.Length, 1, "forwarded specs preserved")
    AssertEq(forwarded[1]["id"], "mock_page", "forwarded spec id preserved")

    empty_adapter := ActionModuleAdapter(Map("id", "mock.nopage", "name", "No Page"), _MockResidentNoPage())
    AssertEq(empty_adapter.GetSettingsPage(), "", "ActionModuleAdapter without target page returns empty")

    tabs := SettingsPageRegistry.ListTabPages()
    AssertEq(tabs.Length, 4, "four tab pages registered")
    AssertEq(_JoinIds(tabs), "commands,integration,general,advanced", "tab pages ordered per blueprint")

    merged := SettingsPageRegistry.ListMergedIntegrationPages(boot.host)
    AssertEq(merged.Length, 7, "seven integration pages merged from registry + module host")
    AssertEq(_JoinIds(merged), "catia_mbutton,auto_ime,everything,system_hotkeys,catia_engine,hud,actions", "integration pages ordered per blueprint")

    return boot
}

_TestSettingsShellHeadless(boot) {
    shell := SettingsShell("", { headless: true, module_host: boot.host, version: "v3.5-test" })
    AssertTrue(shell.IsValid(), "headless SettingsShell is valid")
    AssertEq(shell.pages.Length, 4, "shell mounts four real tab pages")

    AssertTrue(IsObject(shell.GetPage("commands")) && (shell.GetPage("commands") is CommandsPage), "commands tab mounted (CommandsPage)")
    AssertTrue(IsObject(shell.GetPage("integration")) && (shell.GetPage("integration") is IntegrationHostPage), "integration tab mounted (IntegrationHostPage)")
    AssertTrue(IsObject(shell.GetPage("general")) && (shell.GetPage("general") is GeneralPage), "general tab mounted (GeneralPage)")
    AssertTrue(IsObject(shell.GetPage("advanced")) && (shell.GetPage("advanced") is AdvancedPage), "advanced tab mounted (AdvancedPage)")

    AssertEq(shell.SwitchTab(2), true, "SwitchTab(2) integration")
    AssertEq(shell.active_tab_idx, 2, "active tab idx 2")
    AssertEq(shell.SwitchTab(3), true, "SwitchTab(3) general")
    AssertEq(shell.active_tab_idx, 3, "active tab idx 3")
    AssertEq(shell.SwitchTab(4), true, "SwitchTab(4) advanced")
    AssertEq(shell.active_tab_idx, 4, "active tab idx 4")
    AssertEq(shell.SwitchTab(1), true, "SwitchTab(1) commands")
    AssertEq(shell.active_tab_idx, 1, "active tab idx 1")

    int_page := shell.GetPage("integration")
    AssertTrue((int_page is IntegrationHostPage), "integration page is real IntegrationHostPage")
    AssertEq(int_page.sub_pages.Length, 7, "integration host mounts seven real sub-pages")
    for sub_id in ["catia_mbutton", "auto_ime", "everything", "system_hotkeys", "catia_engine", "hud", "actions"]
        AssertTrue(IsObject(int_page.GetSubPage(sub_id)), "integration sub-page mounted: " . sub_id)

    seen_titles := Map()
    loop 7 {
        idx := A_Index
        int_page.SwitchIntegrationPane(idx)
        AssertEq(int_page.active_sub_idx, idx, "active integration pane " . idx)
        title_val := String(int_page.lbl_intTitle.Value)
        AssertTrue(SubStr(title_val, 1, 2) == "■ ", "pane " . idx . " title has heading marker prefix")
        AssertTrue(!seen_titles.Has(title_val), "pane " . idx . " title is distinct")
        seen_titles[title_val] := true
    }

    AssertTrue(HasMethod(shell.GetPage("general"), "RefreshUpdateNotice"), "GeneralPage implements RefreshUpdateNotice")
    notice_count := SettingsShell.RefreshUpdateNotice()
    AssertTrue(notice_count >= 1, "RefreshUpdateNotice routed to GeneralPage (count=" . notice_count . ")")

    AssertEq(shell.FlushAllPending(), true, "FlushAllPending succeeds")
    AssertEq(shell.SaveAllChanges(), true, "SaveAllChanges succeeds in headless mode")

    shell.Dispose()
    AssertEq(shell.IsValid(), false, "Dispose invalidates shell")
    AssertEq(SettingsShell.instance, "", "Dispose clears SettingsShell.instance")
}
