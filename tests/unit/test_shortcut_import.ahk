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
    _TestCatalogShortcutsContract()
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
