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

class UiWindowIcon {
    static Apply(gui_obj, icon_path := "") {
        if (icon_path == "")
            icon_path := A_ScriptDir . "\icon\UCLC.ico"
        if !FileExist(icon_path)
            return { sm: 0, lg: 0 }
        sm_cx := DllCall("GetSystemMetrics", "Int", 49, "Int")
        sm_cy := DllCall("GetSystemMetrics", "Int", 50, "Int")
        lg_cx := DllCall("GetSystemMetrics", "Int", 11, "Int")
        lg_cy := DllCall("GetSystemMetrics", "Int", 12, "Int")
        if (sm_cx <= 0 || sm_cy <= 0) {
            sm_cx := 16
            sm_cy := 16
        }
        if (lg_cx <= 0 || lg_cy <= 0) {
            lg_cx := 32
            lg_cy := 32
        }
        h_sm := DllCall("LoadImageW", "Ptr", 0, "Str", icon_path, "UInt", 1, "Int", sm_cx, "Int", sm_cy, "UInt", 0x0010, "Ptr")
        h_lg := DllCall("LoadImageW", "Ptr", 0, "Str", icon_path, "UInt", 1, "Int", lg_cx, "Int", lg_cy, "UInt", 0x0010, "Ptr")
        hwnd := 0
        try hwnd := Integer(gui_obj.Hwnd)
        if (h_sm && hwnd)
            try DllCall("SendMessageW", "Ptr", hwnd, "UInt", 0x0080, "Ptr", 0, "Ptr", h_sm)
        if (h_lg && hwnd)
            try DllCall("SendMessageW", "Ptr", hwnd, "UInt", 0x0080, "Ptr", 1, "Ptr", h_lg)
        return { sm: h_sm, lg: h_lg }
    }

    static Release(handles) {
        if !IsObject(handles)
            return
        for key in ["sm", "lg"] {
            h := 0
            try {
                if (handles is Map) {
                    if handles.Has(key)
                        h := Integer(handles[key])
                } else if (ObjHasOwnProp(handles, key) || HasProp(handles, key)) {
                    h := Integer(handles.%key%)
                }
            } catch {
                h := 0
            }
            if !h
                continue
            try DllCall("DestroyIcon", "Ptr", h)
            try {
                if (handles is Map)
                    handles[key] := 0
                else
                    handles.%key% := 0
            }
        }
    }
}

class UiModalHelper {
    static ShowModalMsgBox(text, title, options := "", owner_hwnd := 0) {
        opt_str := Trim(String(options))
        if (owner_hwnd > 0 && !InStr(opt_str, "Owner"))
            opt_str := Trim(opt_str . " Owner" . owner_hwnd)
        return MsgBox(text, title, opt_str)
    }
}
