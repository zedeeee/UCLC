#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

#Include "..\..\src\ui\pages\ShortcutImportModal.ahk"
#Include "..\..\src\shell\CatiaIntelClient.ahk"

; Unit tests for ShortcutImportModal.CatiaAcceleratorToAhk and the
; CatiaIntelClient.CatalogShortcuts RPC contract. Zero GUI / zero MsgBox.

OnError(_TestOnError)

g_passed := 0
g_failed := 0

_RunAllTests()
FileAppend(Format("[SUMMARY] test_shortcut_import: {} passed, {} failed`n", g_passed, g_failed), "*", "UTF-8")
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
    _TestAcceleratorConverter()
    _TestAliasAndSourceHelpers()
    _TestFallbackImportHelper()
    _TestCatalogShortcutsContract()
}

_JoinList(arr, sep := "|") {
    out := ""
    for item in arr
        out .= (out == "" ? "" : sep) . String(item)
    return out
}

_TestAliasAndSourceHelpers() {
    P(s) => _JoinList(ShortcutImportModal.ParseAliasesInput(s))

    AssertEq(P(""), "", "ParseAliasesInput empty")
    AssertEq(P("   "), "", "ParseAliasesInput whitespace only")
    AssertEq(P("aa, bb"), "AA|BB", "ParseAliasesInput comma split + uppercase")
    AssertEq(P("aa，bb"), "AA|BB", "ParseAliasesInput Chinese comma split")
    AssertEq(P(" aa   bb`tcc "), "AA|BB|CC", "ParseAliasesInput whitespace split + trim")
    AssertEq(P("aa, BB，cc dd"), "AA|BB|CC", "ParseAliasesInput mixed delimiters capped at 3")
    AssertEq(P("aa, AA, bb, Bb, cc"), "AA|BB|CC", "ParseAliasesInput case-insensitive dedupe")
    AssertEq(P("a1, b2, c3, d4, e5"), "A1|B2|C3", "ParseAliasesInput caps at 3 aliases")
    AssertEq(P("x，y z"), "X|Y|Z", "ParseAliasesInput Chinese comma + spaces")

    AssertEq(_JoinList(ShortcutImportModal.NormalizeAliases(["a", "A", "b", "c", "d"])), "A|B|C", "NormalizeAliases max 3 + dedupe")
    AssertEq(_JoinList(ShortcutImportModal.NormalizeAliases(["a", "b", "c"], 2)), "A|B", "NormalizeAliases respects max_count")
    AssertEq(_JoinList(ShortcutImportModal.NormalizeAliases("not-an-array")), "", "NormalizeAliases non-array returns empty")

    AssertEq(ShortcutImportModal.JoinAliasesDisplay(["AA", "BB"]), "AA, BB", "JoinAliasesDisplay joins with comma-space")
    AssertEq(ShortcutImportModal.JoinAliasesDisplay([]), "", "JoinAliasesDisplay empty array")

    AssertEq(ShortcutImportModal.SourceDisplayLabel("user"), "自定义", "SourceDisplayLabel user")
    AssertEq(ShortcutImportModal.SourceDisplayLabel("default"), "默认", "SourceDisplayLabel default")
    AssertEq(ShortcutImportModal.SourceDisplayLabel("USER"), "自定义", "SourceDisplayLabel case-insensitive user")
    AssertEq(ShortcutImportModal.SourceDisplayLabel("other"), "other", "SourceDisplayLabel unknown passthrough")
}

_TestFallbackImportHelper() {
    AssertTrue(ShortcutImportModal.IsFallbackStatus("热键冲突: Pad"), "IsFallbackStatus hotkey conflict prefix")
    AssertTrue(ShortcutImportModal.IsFallbackStatus("已满(2个)"), "IsFallbackStatus hotkeys full")
    AssertTrue(ShortcutImportModal.IsFallbackStatus("无法转换"), "IsFallbackStatus unconvertible")
    AssertTrue(!ShortcutImportModal.IsFallbackStatus("可导入"), "IsFallbackStatus rejects importable")
    AssertTrue(!ShortcutImportModal.IsFallbackStatus("待新增命令"), "IsFallbackStatus rejects new command")
    AssertTrue(!ShortcutImportModal.IsFallbackStatus("已存在"), "IsFallbackStatus rejects existing")
    AssertTrue(!ShortcutImportModal.IsFallbackStatus(""), "IsFallbackStatus rejects empty")

    cmds := Map()
    rows := [
        Map("header_id", "H1", "title", "Title 1", "workbench_id", "WB_A"),
        Map("header_id", "H2", "title", "", "workbench_id", "")
    ]
    added := ShortcutImportModal.AddFallbackCommandsTo(cmds, rows)
    AssertEq(added, 2, "AddFallbackCommandsTo adds both commands")
    AssertTrue(cmds.Has("WB_A") && cmds["WB_A"].Length == 1, "AddFallbackCommandsTo targets workbench_id")
    cmd1 := cmds["WB_A"][1]
    AssertEq(cmd1["desc"], "Title 1", "fallback command desc from title")
    AssertEq(cmd1["command"], "H1", "fallback command id preserved")
    AssertEq(cmd1["hotkeys"].Length, 0, "fallback command hotkeys empty")
    AssertEq(cmd1["aliases"].Length, 0, "fallback command aliases empty")
    AssertTrue(cmds.Has("CATAfrGeneralWks") && cmds["CATAfrGeneralWks"].Length == 1, "AddFallbackCommandsTo empty workbench defaults")
    cmd2 := cmds["CATAfrGeneralWks"][1]
    AssertEq(cmd2["desc"], "H2", "fallback missing title falls back to command id")
    AssertEq(cmd2["command"], "H2", "fallback default workbench command id")

    more := [
        Map("header_id", "H1", "title", "Dup", "workbench_id", "WB_B"),
        Map("header_id", "H3", "title", "Title 3", "workbench_id", "WB_A")
    ]
    added2 := ShortcutImportModal.AddFallbackCommandsTo(cmds, more)
    AssertEq(added2, 1, "AddFallbackCommandsTo skips existing command ids")
    AssertTrue(!cmds.Has("WB_B"), "AddFallbackCommandsTo does not re-add existing command")
    AssertEq(cmds["WB_A"].Length, 2, "AddFallbackCommandsTo appends new command to existing workbench")

    AssertEq(ShortcutImportModal.AddFallbackCommandsTo("not-a-map", rows), 0, "AddFallbackCommandsTo invalid commands_obj")
    AssertEq(ShortcutImportModal.AddFallbackCommandsTo(cmds, "not-an-array"), 0, "AddFallbackCommandsTo invalid rows")
}

_TestAcceleratorConverter() {
    Conv(s) => ShortcutImportModal.CatiaAcceleratorToAhk(s)

    ; --- required core cases ---
    AssertEq(Conv("Ctrl+X"), "^x", "Ctrl+X -> ^x")
    AssertEq(Conv("Control+Shift+S"), "^+s", "Control+Shift+S -> ^+s")
    AssertEq(Conv("Alt+Enter"), "!Enter", "Alt+Enter -> !Enter")
    AssertEq(Conv("Ctrl+Alt+Del"), "^!Delete", "Ctrl+Alt+Del -> ^!Delete")
    AssertEq(Conv("F3"), "F3", "F3 -> F3")
    AssertEq(Conv("Shift+F12"), "+F12", "Shift+F12 -> +F12")
    AssertEq(Conv("Win+Tab"), "#Tab", "Win+Tab -> #Tab")
    AssertEq(Conv("Ctrl+PgUp"), "^PgUp", "Ctrl+PgUp -> ^PgUp")
    AssertEq(Conv("Ctrl+Spc"), "^Space", "Ctrl+Spc -> ^Space")
    AssertEq(Conv("Del"), "Delete", "Del -> Delete")
    AssertEq(Conv(""), "", "empty -> empty")
    AssertEq(Conv("a"), "", "bare alpha rejected")
    AssertEq(Conv("Ctrl+"), "", "trailing plus with no key -> empty")
    AssertEq(Conv("Ctrl+UnknownKey"), "", "unknown multi-char token -> empty")
    AssertEq(Conv("Ctrl+Ctrl"), "", "modifier-only -> empty")
    AssertEq(Conv("Ctrl+Control+S"), "^s", "duplicate modifier deduped -> ^s")

    ; --- modifiers: aliases, case-insensitivity, canonical order ---
    AssertEq(Conv("ctrl+x"), "^x", "lowercase ctrl -> ^x")
    AssertEq(Conv("CONTROL+S"), "^s", "uppercase CONTROL -> ^s")
    AssertEq(Conv("Super+Tab"), "#Tab", "Super -> Win modifier")
    AssertEq(Conv("Meta+Esc"), "#Escape", "Meta -> Win modifier")
    AssertEq(Conv("Win+Shift+Alt+Ctrl+F1"), "^!+#F1", "modifiers canonical order ^!+#")
    AssertEq(Conv("  Ctrl +  X  "), "^x", "whitespace trimmed around tokens")

    ; --- special keys ---
    AssertEq(Conv("Ctl"), "", "unknown modifier token rejected")
    AssertEq(Conv("Ins"), "Insert", "Ins -> Insert")
    AssertEq(Conv("Insert"), "Insert", "Insert -> Insert")
    AssertEq(Conv("Ret"), "Enter", "Ret -> Enter")
    AssertEq(Conv("Return"), "Enter", "Return -> Enter")
    AssertEq(Conv("Enter"), "Enter", "Enter -> Enter")
    AssertEq(Conv("Esc"), "Escape", "Esc -> Escape")
    AssertEq(Conv("Escape"), "Escape", "Escape -> Escape")
    AssertEq(Conv("Space"), "Space", "Space -> Space")
    AssertEq(Conv("Back"), "Backspace", "Back -> Backspace")
    AssertEq(Conv("Backspace"), "Backspace", "Backspace -> Backspace")
    AssertEq(Conv("PageUp"), "PgUp", "PageUp -> PgUp")
    AssertEq(Conv("Prior"), "PgUp", "Prior -> PgUp")
    AssertEq(Conv("PgDn"), "PgDn", "PgDn -> PgDn")
    AssertEq(Conv("PageDown"), "PgDn", "PageDown -> PgDn")
    AssertEq(Conv("Next"), "PgDn", "Next -> PgDn")
    AssertEq(Conv("Tab"), "Tab", "Tab -> Tab")
    AssertEq(Conv("Home"), "Home", "Home -> Home")
    AssertEq(Conv("End"), "End", "End -> End")
    AssertEq(Conv("Left"), "Left", "Left -> Left")
    AssertEq(Conv("Right"), "Right", "Right -> Right")
    AssertEq(Conv("Up"), "Up", "Up -> Up")
    AssertEq(Conv("Down"), "Down", "Down -> Down")
    AssertEq(Conv("F1"), "F1", "F1 -> F1")
    AssertEq(Conv("f12"), "F12", "f12 -> F12")
    AssertEq(Conv("F13"), "", "F13 rejected")
    AssertEq(Conv("F0"), "", "F0 rejected")

    ; --- single printable chars ---
    AssertEq(Conv("Ctrl+;"), "^;", "Ctrl+; -> ^;")
    AssertEq(Conv("Ctrl+="), "^=", "Ctrl+= -> ^=")
    AssertEq(Conv("Ctrl+["), "^[", "Ctrl+[ -> ^[")
    AssertEq(Conv("Ctrl+/"), "^/", "Ctrl+/ -> ^/")
    AssertEq(Conv("Ctrl+A"), "^a", "Ctrl+A lowercases alpha")
    AssertEq(Conv("Ctrl+1"), "^1", "Ctrl+1 -> ^1")
    AssertEq(Conv("Del+Ins"), "", "two key tokens rejected")
    AssertEq(Conv("Ctrl+Del+X"), "", "extra key token rejected")

    ; --- literal plus edge cases ---
    AssertEq(Conv("Ctrl++"), "^vkBB", "Ctrl++ trailing literal plus handled")
    AssertEq(Conv("+"), "", "bare plus rejected")
}

_TestCatalogShortcutsContract() {
    mock := ShortcutImportMockTransport()
    intel := CatiaIntelClient(mock)

    res := intel.CatalogShortcuts()
    AssertTrue(res.ok && !res.fallback && res.error == "", "CatalogShortcuts default success shape")
    AssertEq(mock.LastMethod(), "catalog.shortcuts", "CatalogShortcuts default method")
    p := mock.LastParams()
    AssertTrue(p is Map, "CatalogShortcuts default params is Map")
    AssertEq(p["source"], "all", "CatalogShortcuts default source == all")
    AssertEq(Integer(p["limit"]), 500, "CatalogShortcuts default limit == 500")
    AssertEq(Integer(p["offset"]), 0, "CatalogShortcuts default offset == 0")

    res := intel.CatalogShortcuts("user", 100, 50)
    AssertTrue(res.ok && !res.fallback, "CatalogShortcuts custom success")
    AssertEq(mock.LastMethod(), "catalog.shortcuts", "CatalogShortcuts custom method")
    p2 := mock.LastParams()
    AssertEq(p2["source"], "user", "CatalogShortcuts custom source forwarded")
    AssertEq(Integer(p2["limit"]), 100, "CatalogShortcuts custom limit forwarded")
    AssertEq(Integer(p2["offset"]), 50, "CatalogShortcuts custom offset forwarded")

    res := intel.CatalogShortcuts("default")
    AssertTrue(res.ok, "CatalogShortcuts source-only call success")
    p3 := mock.LastParams()
    AssertEq(p3["source"], "default", "CatalogShortcuts source-only forwards source")
    AssertEq(Integer(p3["limit"]), 500, "CatalogShortcuts source-only keeps default limit")
    AssertEq(Integer(p3["offset"]), 0, "CatalogShortcuts source-only keeps default offset")

    ; --- unavailable transport degrades gracefully ---
    unavailable := CatiaIntelClient("")
    res := unavailable.CatalogShortcuts()
    AssertEq(res.ok, false, "CatalogShortcuts unavailable: ok false")
    AssertEq(res.fallback, true, "CatalogShortcuts unavailable: fallback true")
    AssertEq(res.error, "transport unavailable", "CatalogShortcuts unavailable: error message")

    ; --- old core (-32601) surfaces error message ---
    failing := ShortcutImportMockTransport()
    failing.errors["catalog.shortcuts"] := "JSON-RPC error -32601: method not found"
    failing_intel := CatiaIntelClient(failing)
    res := failing_intel.CatalogShortcuts()
    AssertEq(res.ok, false, "CatalogShortcuts -32601: ok false")
    AssertTrue(InStr(res.error, "-32601") > 0, "CatalogShortcuts -32601: error surfaces -32601")
}

class ShortcutImportMockTransport {
    calls := []
    errors := Map()

    __New() {
        this.calls := []
        this.errors := Map()
    }

    Call(method, params := "") {
        this.calls.Push(Map("method", method, "params", params))
        if this.errors.Has(method)
            throw Error(this.errors[method])
        return Map("data", Map("total", 0, "user_count", 0, "default_count", 0, "items", []))
    }

    LastMethod() {
        return this.calls.Length ? this.calls[this.calls.Length]["method"] : ""
    }

    LastParams() {
        return this.calls.Length ? this.calls[this.calls.Length]["params"] : ""
    }
}
