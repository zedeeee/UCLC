#Requires AutoHotkey v2.0

class DpiMonitorHelper {
    static BOTTOM_LOGICAL_WIDTH := 640
    static BOTTOM_FALLBACK_OFFSET := 48
    static BOTTOM_SIDE_MARGIN := 12

    static EnablePerMonitorV2() {
        try {
            ; DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = -4
            if DllCall("SetProcessDpiAwarenessContext", "Ptr", -4, "Int")
                return true
        } catch {
        }
        try {
            ; PROCESS_PER_MONITOR_DPI_AWARE = 2
            if DllCall("shcore\SetProcessDpiAwareness", "Int", 2, "Int") == 0
                return true
        } catch {
        }
        return false
    }

    static _GetDpiForMonitor(hMon) {
        dpi := 96
        if (!hMon)
            return dpi
        try {
            dpiX := 96
            dpiY := 96
            hr := DllCall("shcore\GetDpiForMonitor", "Ptr", hMon, "Int", 0, "UInt*", &dpiX, "UInt*", &dpiY, "Int")
            if (hr == 0 && dpiX > 0)
                dpi := dpiX
        } catch {
            dpi := 96
        }
        return dpi
    }

    static GetDpiAtPoint(x, y) {
        dpi := 96
        try {
            pt := Buffer(8, 0)
            NumPut("Int", Integer(x), pt, 0)
            NumPut("Int", Integer(y), pt, 4)
            hMon := DllCall("MonitorFromPoint", "Int64", NumGet(pt, 0, "Int64"), "UInt", 2, "Ptr")
            if (hMon)
                dpi := this._GetDpiForMonitor(hMon)
        } catch {
            dpi := 96
        }
        return dpi
    }

    static GetWorkAreaAtPoint(x, y) {
        left := 0
        top := 0
        right := 0
        bottom := 0
        info_ok := false
        hMon := 0
        try {
            pt := Buffer(8, 0)
            NumPut("Int", Integer(x), pt, 0)
            NumPut("Int", Integer(y), pt, 4)
            hMon := DllCall("MonitorFromPoint", "Int64", NumGet(pt, 0, "Int64"), "UInt", 2, "Ptr")
            if (hMon) {
                mi := Buffer(40, 0)
                NumPut("UInt", 40, mi, 0)
                if DllCall("GetMonitorInfoW", "Ptr", hMon, "Ptr", mi.Ptr, "Int") {
                    left := NumGet(mi, 20, "Int")
                    top := NumGet(mi, 24, "Int")
                    right := NumGet(mi, 28, "Int")
                    bottom := NumGet(mi, 32, "Int")
                    info_ok := true
                }
            }
        } catch {
        }
        if (!info_ok) {
            ; 仅在 GetMonitorInfoW 失败时退回主屏尺寸，避免返回零尺寸工作区
            left := 0
            top := 0
            right := A_ScreenWidth
            bottom := A_ScreenHeight
        }
        dpi := this._GetDpiForMonitor(hMon)
        scale := dpi / 96.0
        return {
            left: left,
            top: top,
            right: right,
            bottom: bottom,
            dpi: dpi,
            scale: scale
        }
    }

    static ComputeHudRect(cursor_x, cursor_y, logical_w, logical_h, offset_x := 16, offset_y := 20, work_area := "") {
        if !IsObject(work_area)
            work_area := this.GetWorkAreaAtPoint(cursor_x, cursor_y)
        scale := work_area.scale
        if !(scale > 0)
            scale := 1.0
        w := Round(logical_w * scale)
        h := Round(logical_h * scale)
        ox := Round(offset_x * scale)
        oy := Round(offset_y * scale)
        x := cursor_x + ox
        y := cursor_y + oy
        flipped_x := false
        flipped_y := false
        if (x + w > work_area.right) {
            x := cursor_x - ox - w
            flipped_x := true
        }
        if (y + h > work_area.bottom) {
            y := cursor_y - oy - h
            flipped_y := true
        }
        x := Max(work_area.left, Min(x, Max(work_area.left, work_area.right - w)))
        y := Max(work_area.top, Min(y, Max(work_area.top, work_area.bottom - h)))
        return {
            x: x,
            y: y,
            w: w,
            h: h,
            scale: scale,
            dpi: work_area.dpi,
            flipped_x: flipped_x,
            flipped_y: flipped_y
        }
    }

    static _GetWindowScreenRect(hwnd) {
        if (!hwnd)
            return ""
        try {
            r := Buffer(16, 0)
            if !DllCall("GetWindowRect", "Ptr", hwnd, "Ptr", r.Ptr, "Int")
                return ""
            left := NumGet(r, 0, "Int")
            top := NumGet(r, 4, "Int")
            right := NumGet(r, 8, "Int")
            bottom := NumGet(r, 12, "Int")
            return { left: left, top: top, right: right, bottom: bottom, w: right - left, h: bottom - top }
        } catch {
            return ""
        }
    }

    static _GetClientScreenRect(hwnd) {
        if (!hwnd)
            return ""
        try {
            r := Buffer(16, 0)
            if !DllCall("GetClientRect", "Ptr", hwnd, "Ptr", r.Ptr, "Int")
                return ""
            cw := NumGet(r, 8, "Int")
            ch := NumGet(r, 12, "Int")
            p1 := Buffer(8, 0)
            NumPut("Int", 0, p1, 0)
            NumPut("Int", 0, p1, 4)
            if !DllCall("ClientToScreen", "Ptr", hwnd, "Ptr", p1.Ptr, "Int")
                return ""
            p2 := Buffer(8, 0)
            NumPut("Int", cw, p2, 0)
            NumPut("Int", ch, p2, 4)
            if !DllCall("ClientToScreen", "Ptr", hwnd, "Ptr", p2.Ptr, "Int")
                return ""
            left := NumGet(p1, 0, "Int")
            top := NumGet(p1, 4, "Int")
            right := NumGet(p2, 0, "Int")
            bottom := NumGet(p2, 4, "Int")
            return { left: left, top: top, right: right, bottom: bottom, w: right - left, h: bottom - top }
        } catch {
            return ""
        }
    }

    static _IsVisibleRect(rect, min_w := 1, min_h := 1) {
        return IsObject(rect) && rect.w >= min_w && rect.h >= min_h
    }

    static FindCatiaMainHwnd(preferred_hwnd := 0) {
        if (preferred_hwnd && DllCall("IsWindow", "Ptr", preferred_hwnd, "Int")) {
            root := DllCall("GetAncestor", "Ptr", preferred_hwnd, "UInt", 2, "Ptr")
            if (!root)
                root := preferred_hwnd
            if (DllCall("IsWindowVisible", "Ptr", root, "Int")) {
                minimized := false
                try {
                    minimized := (WinGetMinMax("ahk_id " . root) == -1)
                } catch {
                    minimized := false
                }
                if (!minimized) {
                    proc := ""
                    title := ""
                    try {
                        proc := WinGetProcessName("ahk_id " . root)
                    } catch {
                    }
                    try {
                        title := WinGetTitle("ahk_id " . root)
                    } catch {
                    }
                    matched := (StrCompare(proc, "cnext.exe", true) == 0) || (InStr(title, "CATIA", true) > 0)
                    if (matched) {
                        rect := this._GetWindowScreenRect(root)
                        if (this._IsVisibleRect(rect, 1, 1))
                            return root
                    }
                }
            }
        }
        old_dhw := A_DetectHiddenWindows
        list := []
        try {
            DetectHiddenWindows(false)
            list := WinGetList("ahk_exe CNEXT.exe")
        } catch {
            list := []
        } finally {
            DetectHiddenWindows(old_dhw)
        }
        for hwnd in list {
            if (!DllCall("IsWindowVisible", "Ptr", hwnd, "Int"))
                continue
            minimized := false
            try {
                minimized := (WinGetMinMax("ahk_id " . hwnd) == -1)
            } catch {
                minimized := false
            }
            if (minimized)
                continue
            title := ""
            try {
                title := WinGetTitle("ahk_id " . hwnd)
            } catch {
                title := ""
            }
            if (InStr(title, "CATIA", true) == 0)
                continue
            rect := this._GetWindowScreenRect(hwnd)
            if (this._IsVisibleRect(rect, 1, 1))
                return hwnd
        }
        return 0
    }

    static _FindVisibleMdiClientRect(root_hwnd) {
        if (!root_hwnd)
            return ""
        mdi_hwnd := 0
        try {
            mdi_hwnd := ControlGetHwnd("MDIClient", "ahk_id " . root_hwnd)
        } catch {
            mdi_hwnd := 0
        }
        if (mdi_hwnd && DllCall("IsWindowVisible", "Ptr", mdi_hwnd, "Int")) {
            rect := this._GetClientScreenRect(mdi_hwnd)
            if (!this._IsVisibleRect(rect, 100, 100))
                rect := this._GetWindowScreenRect(mdi_hwnd)
            if (this._IsVisibleRect(rect, 100, 100))
                return rect
        }
        state := { best: "", best_area: 0 }
        cb := ""
        try {
            self := this
            cb := CallbackCreate((child_hwnd, lparam) => self._CollectMdiChildRect(child_hwnd, state), "", 2)
            DllCall("EnumChildWindows", "Ptr", root_hwnd, "Ptr", cb, "Ptr", 0, "Int")
        } catch {
        } finally {
            if (cb)
                CallbackFree(cb)
        }
        return IsObject(state.best) ? state.best : ""
    }

    static _CollectMdiChildRect(child_hwnd, state) {
        try {
            if (!DllCall("IsWindowVisible", "Ptr", child_hwnd, "Int"))
                return 1
            buf := Buffer(512, 0)
            n := DllCall("GetClassNameW", "Ptr", child_hwnd, "Ptr", buf.Ptr, "Int", 256, "Int")
            if (n <= 0)
                return 1
            if (StrCompare(StrGet(buf, n, "UTF-16"), "MDIClient", true) != 0)
                return 1
            rect := this._GetClientScreenRect(child_hwnd)
            if (!this._IsVisibleRect(rect, 100, 100))
                rect := this._GetWindowScreenRect(child_hwnd)
            if (this._IsVisibleRect(rect, 100, 100)) {
                area := rect.w * rect.h
                if (area > state.best_area) {
                    state.best_area := area
                    state.best := rect
                }
            }
        } catch {
        }
        return 1
    }

    static _FindStatusBarRect(root_hwnd) {
        if (!root_hwnd)
            return ""
        sb_hwnd := 0
        try {
            sb_hwnd := ControlGetHwnd("msctls_statusbar321", "ahk_id " . root_hwnd)
        } catch {
            sb_hwnd := 0
        }
        if (!sb_hwnd)
            return ""
        if (!DllCall("IsWindowVisible", "Ptr", sb_hwnd, "Int"))
            return ""
        rect := this._GetWindowScreenRect(sb_hwnd)
        if (IsObject(rect) && rect.w >= 100 && rect.h > 0)
            return rect
        return ""
    }

    static ComputeBottomAnchorFromBounds(bounds, work_area := "", logical_w := 640, input_h := 38, side_margin := 12, source := "") {
        left := bounds.left
        right := bounds.right
        bottom := bounds.bottom
        bounds_w := Max(0, right - left)
        if (!IsObject(work_area))
            work_area := this.GetWorkAreaAtPoint(Round((left + right) / 2), bottom)
        scale := (IsObject(work_area) && work_area.scale > 0) ? work_area.scale : 1.0
        wa_left := work_area.left
        wa_top := work_area.top
        wa_right := work_area.right
        wa_bottom := work_area.bottom
        wa_w := Max(1, wa_right - wa_left)
        margin_px := Round(side_margin * 2 * scale)
        target_w := Round(logical_w * scale)
        avail_w := (bounds_w > margin_px) ? (bounds_w - margin_px) : ((bounds_w > 0) ? bounds_w : Max(1, wa_w - margin_px))
        w := Max(1, Min(target_w, avail_w, wa_w))
        h := Max(1, Round(input_h * scale))
        anchor_bottom := Min(bottom, wa_bottom)
        raw_x := (bounds_w > 0) ? Round(left + (bounds_w - w) / 2) : Round(wa_left + (wa_w - w) / 2)
        x := Max(wa_left, Min(raw_x, Max(wa_left, wa_right - w)))
        y := Max(wa_top, Min(anchor_bottom - h, Max(wa_top, wa_bottom - h)))
        return {
            x: x,
            y: y,
            w: w,
            h: h,
            logical_w: w / scale,
            scale: scale,
            dpi: work_area.dpi,
            work_area: work_area,
            anchor_bottom: anchor_bottom,
            dock_mode: "bottom",
            source: source
        }
    }

    static ComputeCatiaBottomAnchor(preferred_hwnd := 0, logical_w := 640, input_h := 38, fallback_work_area := "") {
        root_hwnd := this.FindCatiaMainHwnd(preferred_hwnd)

        mdi := this._FindVisibleMdiClientRect(root_hwnd)
        if (IsObject(mdi)) {
            wa := this.GetWorkAreaAtPoint(Round((mdi.left + mdi.right) / 2), mdi.bottom)
            return this.ComputeBottomAnchorFromBounds({ left: mdi.left, right: mdi.right, bottom: mdi.bottom }, wa, logical_w, input_h, this.BOTTOM_SIDE_MARGIN, "mdi_client")
        }

        sb := this._FindStatusBarRect(root_hwnd)
        if (IsObject(sb)) {
            cl := this._GetClientScreenRect(root_hwnd)
            left := IsObject(cl) ? cl.left : sb.left
            right := IsObject(cl) ? cl.right : sb.right
            bottom := sb.top
            wa := this.GetWorkAreaAtPoint(Round((left + right) / 2), bottom)
            return this.ComputeBottomAnchorFromBounds({ left: left, right: right, bottom: bottom }, wa, logical_w, input_h, this.BOTTOM_SIDE_MARGIN, "status_bar")
        }

        if (root_hwnd) {
            mr := this._GetClientScreenRect(root_hwnd)
            if (!IsObject(mr))
                mr := this._GetWindowScreenRect(root_hwnd)
            if (IsObject(mr) && mr.w > 0 && mr.h > 0) {
                wa := this.GetWorkAreaAtPoint(Round((mr.left + mr.right) / 2), mr.bottom)
                scale := (IsObject(wa) && wa.scale > 0) ? wa.scale : 1.0
                bottom := mr.bottom - Round(this.BOTTOM_FALLBACK_OFFSET * scale)
                return this.ComputeBottomAnchorFromBounds({ left: mr.left, right: mr.right, bottom: bottom }, wa, logical_w, input_h, this.BOTTOM_SIDE_MARGIN, "main_window")
            }
        }

        wa := IsObject(fallback_work_area) ? fallback_work_area : ""
        if (!IsObject(wa) && preferred_hwnd) {
            wr := this._GetWindowScreenRect(preferred_hwnd)
            if (IsObject(wr) && wr.w > 0 && wr.h > 0)
                wa := this.GetWorkAreaAtPoint(Round((wr.left + wr.right) / 2), Round((wr.top + wr.bottom) / 2))
        }
        if (!IsObject(wa))
            wa := this.GetWorkAreaAtPoint(Round(A_ScreenWidth / 2), Round(A_ScreenHeight / 2))
        scale := (IsObject(wa) && wa.scale > 0) ? wa.scale : 1.0
        bottom := wa.bottom - Round(this.BOTTOM_FALLBACK_OFFSET * scale)
        return this.ComputeBottomAnchorFromBounds({ left: wa.left, right: wa.right, bottom: bottom }, wa, logical_w, input_h, this.BOTTOM_SIDE_MARGIN, "work_area")
    }
}
