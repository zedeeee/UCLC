#Requires AutoHotkey v2.0

class DpiMonitorHelper {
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
}
