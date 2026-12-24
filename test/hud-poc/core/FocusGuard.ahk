#Requires AutoHotkey v2.0

class FocusGuard {
    static demo_mode := false
    static _samples := []
    static _max_samples := 2000
    static _last_reject_key := ""
    static _last_reject_tick := 0

    static ResetSamples() {
        this._samples := []
        this._last_reject_key := ""
        this._last_reject_tick := 0
    }

    static GetSampleCount() {
        return this._samples.Length
    }

    static _Record(res, trigger_key) {
        sample := {
            tick_ms: A_TickCount,
            fg_hwnd: res.fg_hwnd,
            fg_class: res.fg_class,
            fg_title: res.fg_title,
            ctrl_hwnd: res.ctrl_hwnd,
            ctrl_class: res.ctrl_class,
            allowed: res.allowed ? 1 : 0,
            reason: res.reason,
            key: trigger_key
        }
        this._samples.Push(sample)
        while (this._samples.Length > this._max_samples)
            this._samples.RemoveAt(1)
    }

    static Evaluate(trigger_key := "", record := true, throttle_reject := false) {
        fg_hwnd := 0
        fg_class := ""
        fg_title := ""
        fg_proc := ""
        ctrl_hwnd := 0
        ctrl_class := ""

        try fg_hwnd := WinGetID("A")
        if (fg_hwnd) {
            try fg_class := StrLower(WinGetClass("ahk_id " fg_hwnd))
            try fg_title := WinGetTitle("ahk_id " fg_hwnd)
            try fg_proc := StrLower(WinGetProcessName("ahk_id " fg_hwnd))
            try ctrl_hwnd := ControlGetFocus("ahk_id " fg_hwnd)
            if (ctrl_hwnd) {
                try ctrl_class := StrLower(WinGetClass("ahk_id " ctrl_hwnd))
            }
        }

        allowed := false
        reason := ""
        if (this.demo_mode) {
            allowed := true
            reason := "DEMO_MODE"
        } else if (!fg_hwnd || fg_proc != "cnext.exe" || !InStr(fg_title, "CATIA")) {
            allowed := false
            reason := "NOT_CATIA"
        } else if (fg_class == "#32770") {
            allowed := false
            reason := "DIALOG_32770"
        } else if (ctrl_class == "edit"
            || SubStr(ctrl_class, 1, 8) == "richedit"
            || SubStr(ctrl_class, 1, 8) == "combobox"
            || ctrl_class == "combolbox") {
            allowed := false
            reason := "EDIT_CTRL"
        } else {
            allowed := true
            reason := "VIEWPORT_OK"
        }

        res := {
            allowed: allowed,
            reason: reason,
            fg_hwnd: fg_hwnd,
            fg_class: fg_class,
            fg_title: fg_title,
            ctrl_hwnd: ctrl_hwnd,
            ctrl_class: ctrl_class
        }

        if (record) {
            if (throttle_reject && !allowed) {
                key := fg_hwnd ":" ctrl_hwnd ":" reason
                now := A_TickCount
                if (key == this._last_reject_key && (now - this._last_reject_tick) < 250)
                    return res
                this._last_reject_key := key
                this._last_reject_tick := now
            }
            this._Record(res, trigger_key)
        }
        return res
    }

    static _CsvEscape(s) {
        str := String(s)
        str := StrReplace(str, '"', '""')
        str := StrReplace(str, "`r", " ")
        str := StrReplace(str, "`n", " ")
        if (InStr(str, ",") || InStr(str, '"'))
            str := '"' str '"'
        return str
    }

    static ExportCsv(path) {
        SplitPath(path, , &dir)
        if (dir != "" && !DirExist(dir))
            DirCreate(dir)

        out := "tick_ms,fg_hwnd,fg_class,fg_title,ctrl_hwnd,ctrl_class,allowed,reason,key`n"
        count := 0
        for s in this._samples {
            line := s.tick_ms "," s.fg_hwnd "," this._CsvEscape(s.fg_class) "," this._CsvEscape(s.fg_title) "," s.ctrl_hwnd "," this._CsvEscape(s.ctrl_class) "," s.allowed "," this._CsvEscape(s.reason) "," this._CsvEscape(s.key)
            out .= line "`n"
            count += 1
        }

        try {
            f := FileOpen(path, "w", "UTF-8")
            f.Write(out)
            f.Close()
        } catch {
            return 0
        }
        return count
    }
}
