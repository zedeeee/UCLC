#Requires AutoHotkey v2.0

class UIFont {
    static NAME := "Microsoft YaHei UI"

    static Apply(target, opts := "s9") {
        target.SetFont(opts, UIFont.NAME)
    }
}

is_array_equal(arr1, arr2) {
    if (arr1.Length != arr2.Length)
        return false
    for idx, item in arr1 {
        if (item != arr2[idx])
            return false
    }
    return true
}

format_hotkey_for_display(hk) {
    if (hk == "")
        return ""
    display := ""
    if InStr(hk, "^")
        display .= "Ctrl + "
    if InStr(hk, "!")
        display .= "Alt + "
    if InStr(hk, "+")
        display .= "Shift + "
    if InStr(hk, "#")
        display .= "Win + "
    key := RegExReplace(hk, "[\^!\+#]", "")
    display .= StrUpper(key)
    return display
}

parse_hotkey_from_display(display) {
    if (display == "")
        return ""
    hk := ""
    if InStr(display, "Ctrl + ")
        hk .= "^"
    if InStr(display, "Alt + ")
        hk .= "!"
    if InStr(display, "Shift + ")
        hk .= "+"
    if InStr(display, "Win + ")
        hk .= "#"
    key := StrReplace(display, "Ctrl + ", "")
    key := StrReplace(key, "Alt + ", "")
    key := StrReplace(key, "Shift + ", "")
    key := StrReplace(key, "Win + ", "")
    if (StrLen(key) > 1 && !InStr(key, "{"))
        key := "{" . key . "}"
    hk .= key
    return hk
}

normalize_hotkey_for_cmp(hk) {
    if (hk == "")
        return ""
    if (InStr(hk, " + ") || InStr(hk, "Ctrl") || InStr(hk, "Alt") || InStr(hk, "Shift") || InStr(hk, "Win"))
        hk := parse_hotkey_from_display(hk)
    return StrLower(parse_hotkey_from_display(format_hotkey_for_display(hk)))
}

class UiModalHelper {
    static ShowModalMsgBox(text, title, options := "", owner_hwnd := 0) {
        opt_str := Trim(String(options))
        if (owner_hwnd > 0 && !InStr(opt_str, "Owner"))
            opt_str := Trim(opt_str . " Owner" . owner_hwnd)
        return MsgBox(text, title, opt_str)
    }
}
