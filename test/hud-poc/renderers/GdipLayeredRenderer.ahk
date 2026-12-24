#Requires AutoHotkey v2.0
; GdipLayeredRenderer.ahk — AHK v2 + GDI+ (DIB BitBlt) + Win11 DWM 原生圆角/阴影 + 整窗半透明
; 零新增外部 DLL；支持 NoAA (2) / ClearType (5) A/B 热切与鼠标移入平滑透明度过渡（保持 100% 鼠标穿透）。

class _HudLayeredHost extends Gui {
    __New(options := "") {
        super.__New(options)
    }
}

class GdipLayeredRenderer {
    __New() {
        this._destroyed := false
        this._visible := false
        this.LOGICAL_WIDTH := 480

        this._hdc_mem := 0
        this._hbm := 0
        this._hbm_old := 0
        this._p_bits := 0
        this._dib_w := 0
        this._dib_h := 0

        this._res_scale := -1.0
        this._gdi_res := []
        this._brush_cache := Map()

        this._mono_fam := 0
        this._ui_fam := 0
        this._font_prompt := 0
        this._font_buffer := 0
        this._font_alias := 0
        this._font_cmdid := 0
        this._font_desc := 0
        this._font_small := 0
        this._font_small_bold := 0
        this._font_status := 0
        this._fmt_near := 0
        this._fmt_center := 0
        this._fmt_far := 0

        this._gdiplus_token := 0
        this._hmod := 0
        this._click_through := true
        this._text_hint := 2 ; 默认 SingleBitPerPixelGridFit (2)，F8 热切 ClearTypeGridFit (5)
        this._last_state := ""
        this._last_rect := ""
        this._last_scale := 1.0
        this._win_x := -999999
        this._win_y := -999999
        this._win_w := 0
        this._win_h := 0

        ; 整窗半透明：默认 55% (140) -> 鼠标移入矩形 (+4px) 平滑升至 96% (245)
        this._alpha_idle := 140
        this._alpha_hover := 245
        this._cur_alpha := 140
        this._target_alpha := 140
        this._anim_start_alpha := 140
        this._anim_start_tick := 0
        this._anim_duration_ms := 150
        this._is_hovered := false
        this._hover_timer_active := false
        this._anim_timer_active := false
        this._hover_timer := ObjBindMethod(this, "_PollHover")
        this._anim_timer := ObjBindMethod(this, "_StepFade")

        this.dwm_corner_hr := -1
        this.dwm_border_hr := -1
        this.hwnd := 0
        this.gui := ""
        this._cb_paint := ObjBindMethod(this, "_OnPaint")
        this._cb_erase := ObjBindMethod(this, "_OnEraseBkgnd")

        this._hmod := DllCall("LoadLibraryW", "Str", "gdiplus.dll", "Ptr")
        if (!this._hmod)
            throw Error("GdipLayeredRenderer: 无法加载系统 gdiplus.dll")

        input := Buffer(24, 0)
        NumPut("UInt", 1, input, 0) ; GdiplusVersion = 1
        token := 0
        status := DllCall("gdiplus\GdiplusStartup", "UPtr*", &token, "Ptr", input.Ptr, "Ptr", 0)
        if (status != 0 || token == 0) {
            DllCall("FreeLibrary", "Ptr", this._hmod)
            this._hmod := 0
            throw Error("GdipLayeredRenderer: GdiplusStartup 失败，status=" . status)
        }
        this._gdiplus_token := token

        try {
            ; WS_EX_LAYERED (0x80000) + WS_EX_NOACTIVATE (0x08000000)
            this.gui := _HudLayeredHost("-Caption +ToolWindow +AlwaysOnTop +E0x80000 +E0x08000000 -DPIScale")
            this.hwnd := this.gui.Hwnd
        } catch as e {
            DllCall("gdiplus\GdiplusShutdown", "UPtr", this._gdiplus_token)
            this._gdiplus_token := 0
            DllCall("FreeLibrary", "Ptr", this._hmod)
            this._hmod := 0
            throw Error("GdipLayeredRenderer: 宿主窗口创建失败: " . e.Message)
        }

        this.SetClickThrough(true)
        this._InitDwmAttributes()
        this._ApplyAlpha(this._alpha_idle)
        OnMessage(0x000F, this._cb_paint) ; WM_PAINT
        OnMessage(0x0014, this._cb_erase) ; WM_ERASEBKGND
    }

    _InitDwmAttributes() {
        try {
            ; DWMWA_WINDOW_CORNER_PREFERENCE = 33, DWMWCP_ROUND = 2 (Win11 8 DIP 原生圆角 + 阴影)
            pref := Buffer(4, 0)
            NumPut("Int", 2, pref, 0)
            this.dwm_corner_hr := DllCall("dwmapi\DwmSetWindowAttribute", "Ptr", this.hwnd, "UInt", 33, "Ptr", pref.Ptr, "UInt", 4, "Int")
        } catch {
            this.dwm_corner_hr := -1
        }
        try {
            ; DWMWA_BORDER_COLOR = 34, COLORREF = 0x00BBGGRR (#7D7D99 冷灰紫)
            bd := Buffer(4, 0)
            NumPut("UInt", 0x00997D7D, bd, 0)
            this.dwm_border_hr := DllCall("dwmapi\DwmSetWindowAttribute", "Ptr", this.hwnd, "UInt", 34, "Ptr", bd.Ptr, "UInt", 4, "Int")
        } catch {
            this.dwm_border_hr := -1
        }
    }

    GetMeta() {
        return {
            name: "GDI+ DWM-Rounded",
            dll_deps: "gdiplus.dll, dwmapi.dll (system)",
            text_hint: this._text_hint,
            text_hint_tag: this.GetTextHintTag(),
            dwm_corner_hr: this.dwm_corner_hr,
            dwm_border_hr: this.dwm_border_hr,
            alpha_idle: this._alpha_idle,
            alpha_hover: this._alpha_hover,
            cur_alpha: this._cur_alpha
        }
    }

    GetTextHint() {
        return this._text_hint
    }

    GetTextHintTag() {
        return (this._text_hint == 2) ? "NoAA" : "CT"
    }

    SetTextHint(hint) {
        h := (hint == 5) ? 5 : 2
        if (h == this._text_hint)
            return { hint: this._text_hint, tag: this.GetTextHintTag() }
        this._text_hint := h
        if (this._visible && IsObject(this._last_state) && IsObject(this._last_rect))
            this.Render(this._last_state, this._last_rect)
        return { hint: this._text_hint, tag: this.GetTextHintTag() }
    }

    ToggleTextHint() {
        next_hint := (this._text_hint == 2) ? 5 : 2
        return this.SetTextHint(next_hint)
    }

    GetAlphaState() {
        return {
            cur_alpha: this._cur_alpha,
            target_alpha: this._target_alpha,
            alpha_idle: this._alpha_idle,
            alpha_hover: this._alpha_hover,
            is_hovered: this._is_hovered
        }
    }

    GetHwnd() {
        return this.hwnd
    }

    IsVisible() {
        return this._visible
    }

    ; 紧凑布局（PAD=0，圆角与硬件阴影交由 Win11 DWM 原生处理）
    ComputeLogicalHeight(item_count, status_only := false) {
        if (status_only)
            return 34
        if (item_count < 0)
            item_count := 0
        area_h := (item_count > 0) ? (Min(item_count, 8) * 23 + 4) : 26
        return 36 + 2 + area_h + 20
    }

    SetClickThrough(enable := true) {
        if (this._destroyed || !this.hwnd)
            return
        ex := DllCall("GetWindowLongPtrW", "Ptr", this.hwnd, "Int", -20, "Ptr")
        if (enable)
            ex := ex | 0x20
        else
            ex := ex & ~0x20
        DllCall("SetWindowLongPtrW", "Ptr", this.hwnd, "Int", -20, "Ptr", ex, "Ptr")
        this._click_through := enable ? true : false
    }

    Show() {
        if (this._destroyed || !this.hwnd)
            return
        if (!this._visible) {
            this._is_hovered := false
            this._StopAnimTimer()
            this._ApplyAlpha(this._alpha_idle)
            DllCall("ShowWindow", "Ptr", this.hwnd, "Int", 4) ; SW_SHOWNOACTIVATE
            this._visible := true
            this._StartHoverTimer()
        }
    }

    Hide() {
        if (this._destroyed || !this.hwnd)
            return
        this._StopHoverTimer()
        this._StopAnimTimer()
        this._is_hovered := false
        DllCall("ShowWindow", "Ptr", this.hwnd, "Int", 0)
        this._visible := false
        this._cur_alpha := this._alpha_idle
        this._target_alpha := this._alpha_idle
    }

    Destroy() {
        if (this._destroyed)
            return
        this._destroyed := true

        this._StopHoverTimer()
        this._StopAnimTimer()
        try OnMessage(0x000F, this._cb_paint, 0)
        try OnMessage(0x0014, this._cb_erase, 0)

        this._ReleaseResources()
        this._ReleaseBrushes()
        this._ReleaseDib()

        try {
            if (this.gui != "" && IsObject(this.gui))
                this.gui.Destroy()
        }
        this.gui := ""
        this.hwnd := 0
        this._last_state := ""
        this._last_rect := ""

        if (this._gdiplus_token) {
            DllCall("gdiplus\GdiplusShutdown", "UPtr", this._gdiplus_token)
            this._gdiplus_token := 0
        }
        if (this._hmod) {
            DllCall("FreeLibrary", "Ptr", this._hmod)
            this._hmod := 0
        }
        this._visible := false
    }

    _ApplyAlpha(alpha) {
        if (this._destroyed || !this.hwnd)
            return
        a := Integer(Round(alpha))
        if (a < 0)
            a := 0
        if (a > 255)
            a := 255
        this._cur_alpha := a
        DllCall("SetLayeredWindowAttributes", "Ptr", this.hwnd, "UInt", 0, "UChar", a, "UInt", 2) ; LWA_ALPHA = 2
    }

    _StartHoverTimer() {
        if (this._destroyed || this._hover_timer_active)
            return
        this._hover_timer_active := true
        SetTimer(this._hover_timer, 30)
    }

    _StopHoverTimer() {
        if (this._hover_timer_active) {
            try SetTimer(this._hover_timer, 0)
            this._hover_timer_active := false
        }
    }

    _StopAnimTimer() {
        if (this._anim_timer_active) {
            try SetTimer(this._anim_timer, 0)
            this._anim_timer_active := false
        }
    }

    _StartFadeTo(target_alpha) {
        if (this._target_alpha == target_alpha && this._anim_timer_active)
            return
        this._target_alpha := target_alpha
        if (this._cur_alpha == target_alpha) {
            this._StopAnimTimer()
            return
        }
        this._anim_start_alpha := this._cur_alpha
        this._anim_start_tick := A_TickCount
        if (!this._anim_timer_active) {
            this._anim_timer_active := true
            SetTimer(this._anim_timer, 16)
        }
    }

    _PollHover() {
        if (this._destroyed || !this._visible || !this.hwnd) {
            this._StopHoverTimer()
            this._StopAnimTimer()
            return
        }
        pt := this._GetCursorPos()
        rc := Buffer(16, 0)
        if !DllCall("GetWindowRect", "Ptr", this.hwnd, "Ptr", rc.Ptr, "Int")
            return
        pad := Round(4 * this._last_scale)
        left := NumGet(rc, 0, "Int") - pad
        top := NumGet(rc, 4, "Int") - pad
        right := NumGet(rc, 8, "Int") + pad
        bottom := NumGet(rc, 12, "Int") + pad
        hovered := (pt.x >= left && pt.x <= right && pt.y >= top && pt.y <= bottom)
        if (hovered != this._is_hovered) {
            this._is_hovered := hovered
            this._StartFadeTo(hovered ? this._alpha_hover : this._alpha_idle)
        }
    }

    _StepFade() {
        if (this._destroyed || !this._visible || !this.hwnd) {
            this._StopAnimTimer()
            return
        }
        elapsed := A_TickCount - this._anim_start_tick
        t := (this._anim_duration_ms > 0) ? (elapsed / this._anim_duration_ms) : 1.0
        if (t >= 1.0) {
            this._ApplyAlpha(this._target_alpha)
            this._StopAnimTimer()
            return
        }
        if (t < 0.0)
            t := 0.0
        ; ease-out cubic，过渡更跟手
        inv := 1.0 - t
        e := 1.0 - inv * inv * inv
        cur := this._anim_start_alpha + (this._target_alpha - this._anim_start_alpha) * e
        this._ApplyAlpha(cur)
    }

    _OnEraseBkgnd(wParam, lParam, msg, hwnd) {
        if (hwnd == this.hwnd)
            return 1 ; 禁止系统擦背景造成白闪
    }

    _OnPaint(wParam, lParam, msg, hwnd) {
        if (hwnd != this.hwnd || this._destroyed || !this._hdc_mem || !this._dib_w || !this._dib_h)
            return
        ps := Buffer(72, 0) ; PAINTSTRUCT x64 = 72 bytes
        hdc := DllCall("BeginPaint", "Ptr", hwnd, "Ptr", ps.Ptr, "Ptr")
        if (hdc) {
            DllCall("BitBlt", "Ptr", hdc, "Int", 0, "Int", 0, "Int", this._dib_w, "Int", this._dib_h, "Ptr", this._hdc_mem, "Int", 0, "Int", 0, "UInt", 0x00CC0020)
            DllCall("EndPaint", "Ptr", hwnd, "Ptr", ps.Ptr)
        }
        return 0
    }

    _BlitToWindow() {
        if (this._destroyed || !this.hwnd || !this._hdc_mem)
            return
        hdc := DllCall("GetDC", "Ptr", this.hwnd, "Ptr")
        if (hdc) {
            DllCall("BitBlt", "Ptr", hdc, "Int", 0, "Int", 0, "Int", this._dib_w, "Int", this._dib_h, "Ptr", this._hdc_mem, "Int", 0, "Int", 0, "UInt", 0x00CC0020)
            DllCall("ReleaseDC", "Ptr", this.hwnd, "Ptr", hdc)
        }
    }

    Render(state, arg2 := "", arg3 := "") {
        if (this._destroyed)
            return

        query_buf := String(this._StateGet(state, ["buffer", "query", "text"], ""))
        status_text := String(this._StateGet(state, ["status_text", "statusText", "status"], ""))
        mode_tag := String(this._StateGet(state, ["mode_tag", "modeTag", "mode", "tag"], "DRY"))
        active_wb := String(this._StateGet(state, ["wb_tag", "wbTag", "active_wb", "activeWb", "workbench", "wb"], "CATAifAssemblyWkb"))

        items_val := this._StateGet(state, ["items", "results", "candidates"], "")
        items := (items_val is Array) ? items_val : []

        ; selected_idx 为 1-based（BlindTypingInput 约定），其余字段按 0-based 兼容
        if this._StateHas(state, ["selected_idx", "selectedIdx"])
            selected := Integer(this._StateNum(state, ["selected_idx", "selectedIdx"], 1)) - 1
        else
            selected := Integer(this._StateNum(state, ["selected_index", "selectedIndex", "sel_index", "selIndex", "selected", "index"], 0))
        if (items.Length > 0) {
            if (selected < 0)
                selected := 0
            if (selected >= items.Length)
                selected := items.Length - 1
        } else {
            selected := 0
        }

        if (query_buf == "" && status_text == "" && items.Length == 0) {
            this.Hide()
            return
        }

        ; 鼠标穿透按状态切换
        ct_raw := this._StateGet(state, ["click_through", "clickThrough"], true)
        ct := ct_raw ? true : false
        if (ct != this._click_through)
            this.SetClickThrough(ct)

        status_only := (query_buf == "" && status_text != "")
        logical_h := this.ComputeLogicalHeight(items.Length, status_only)
        logical_w := this.LOGICAL_WIDTH

        rect := ""
        rect_provided := false
        cursor_x := ""
        cursor_y := ""
        if (arg2 is Object) {
            if (arg2.HasProp("w") && arg2.HasProp("h")) {
                rect := arg2
                rect_provided := true
            } else if (arg2.HasProp("x") && arg2.HasProp("y")) {
                cursor_x := arg2.x
                cursor_y := arg2.y
            }
        } else if (arg2 != "" && arg3 != "") {
            cursor_x := arg2
            cursor_y := arg3
        }

        if (!rect_provided) {
            if (cursor_x == "" || cursor_y == "") {
                pt := this._GetCursorPos()
                cursor_x := pt.x
                cursor_y := pt.y
            }
            rect := DpiMonitorHelper.ComputeHudRect(cursor_x, cursor_y, logical_w, logical_h, 16, 20)
        }

        scale := rect.scale
        if (!(scale > 0))
            scale := 1.0
        override_scale := this._StateNum(state, ["scale", "dpi_scale"], 0)
        if (override_scale > 0)
            scale := override_scale

        dst_x := Round(rect.x)
        dst_y := Round(rect.y)
        if (rect_provided) {
            w := Round(rect.w)
            h := Round(rect.h)
            if (override_scale > 0) {
                base_scale := rect.scale
                if (!(base_scale > 0))
                    base_scale := 1.0
                logical_w := rect.w / base_scale
                w := Round(logical_w * scale)
                h := Round(logical_h * scale)
            } else if (status_only) {
                new_h := Round(logical_h * scale)
                if (rect.HasProp("flipped_y") && rect.flipped_y)
                    dst_y += Round(rect.h) - new_h
                h := new_h
            }
        } else {
            w := Round(logical_w * scale)
            h := Round(logical_h * scale)
        }
        if (w < 1)
            w := 1
        if (h < 1)
            h := 1

        this._last_state := state
        this._last_rect := { x: dst_x, y: dst_y, w: w, h: h, scale: scale, dpi: (rect.HasProp("dpi") ? rect.dpi : Round(scale * 96)), flipped_x: (rect.HasProp("flipped_x") ? rect.flipped_x : false), flipped_y: (rect.HasProp("flipped_y") ? rect.flipped_y : false) }
        this._last_scale := scale

        this._EnsureDib(w, h)
        this._EnsureResources(scale)

        pBmp := 0
        status := DllCall("gdiplus\GdipCreateBitmapFromScan0", "Int", w, "Int", h, "Int", w * 4, "Int", 0x000E200B, "Ptr", this._p_bits, "Ptr*", &pBmp)
        if (status != 0 || !pBmp)
            throw Error("GdipLayeredRenderer: GdipCreateBitmapFromScan0 失败，status=" . status)

        pGfx := 0
        status := DllCall("gdiplus\GdipGetImageGraphicsContext", "Ptr", pBmp, "Ptr*", &pGfx)
        if (status != 0 || !pGfx) {
            DllCall("gdiplus\GdipDisposeImage", "Ptr", pBmp)
            throw Error("GdipLayeredRenderer: GdipGetImageGraphicsContext 失败，status=" . status)
        }

        DllCall("gdiplus\GdipSetSmoothingMode", "Ptr", pGfx, "Int", 4)
        ; 不透明画布 + 整窗 LWA_ALPHA，因此 ClearType (5) 与 NoAA (2) 均零黑边/零彩边
        DllCall("gdiplus\GdipSetTextRenderingHint", "Ptr", pGfx, "Int", this._text_hint)
        DllCall("gdiplus\GdipGraphicsClear", "Ptr", pGfx, "UInt", 0xFFCFCFE6)

        try {
            this._DrawScene(pGfx, w, h, scale, status_only, query_buf, items, selected, status_text, mode_tag, active_wb)
        } finally {
            DllCall("gdiplus\GdipDeleteGraphics", "Ptr", pGfx)
            DllCall("gdiplus\GdipDisposeImage", "Ptr", pBmp)
        }

        was_visible := this._visible
        if (!was_visible) {
            ; 弹出初始严格设为默认 55% 半透明，待鼠标移入矩形 (+4px) 再平滑升至 96%
            this._is_hovered := false
            this._StopAnimTimer()
            this._ApplyAlpha(this._alpha_idle)
        }

        if (!was_visible || dst_x != this._win_x || dst_y != this._win_y || w != this._win_w || h != this._win_h) {
            flags := 0x0010 | 0x0004 ; SWP_NOACTIVATE | SWP_NOZORDER
            if (!was_visible)
                flags := flags | 0x0040 ; SWP_SHOWWINDOW
            DllCall("SetWindowPos", "Ptr", this.hwnd, "Ptr", -1, "Int", dst_x, "Int", dst_y, "Int", w, "Int", h, "UInt", flags)
            this._win_x := dst_x
            this._win_y := dst_y
            this._win_w := w
            this._win_h := h
        }

        this._BlitToWindow()

        if (!was_visible) {
            this._visible := true
            this._StartHoverTimer()
        }
    }

    ; ---- 兼容别名 ----
    RenderState(state, cursor_x := "", cursor_y := "") {
        this.Render(state, cursor_x, cursor_y)
    }

    Update(state, cursor_x := "", cursor_y := "") {
        this.Render(state, cursor_x, cursor_y)
    }

    ; ---- GDI+ 资源管理 ----

    _EnsureDib(w, h) {
        if (this._dib_w == w && this._dib_h == h && this._hdc_mem && this._hbm)
            return
        this._ReleaseDib()

        hdc := DllCall("CreateCompatibleDC", "Ptr", 0, "Ptr")
        if (!hdc)
            throw Error("GdipLayeredRenderer: CreateCompatibleDC 失败")

        bi := Buffer(40, 0)
        NumPut("UInt", 40, bi, 0)
        NumPut("Int", w, bi, 4)
        NumPut("Int", -h, bi, 8) ; top-down DIB
        NumPut("UShort", 1, bi, 12)
        NumPut("UShort", 32, bi, 14)
        NumPut("UInt", 0, bi, 16)

        bits := 0
        hbm := DllCall("CreateDIBSection", "Ptr", hdc, "Ptr", bi.Ptr, "UInt", 0, "Ptr*", &bits, "Ptr", 0, "UInt", 0, "Ptr")
        if (!hbm || !bits) {
            DllCall("DeleteDC", "Ptr", hdc)
            throw Error("GdipLayeredRenderer: CreateDIBSection 失败")
        }

        old := DllCall("SelectObject", "Ptr", hdc, "Ptr", hbm, "Ptr")
        this._hdc_mem := hdc
        this._hbm := hbm
        this._hbm_old := old
        this._p_bits := bits
        this._dib_w := w
        this._dib_h := h
    }

    _ReleaseDib() {
        if (this._hbm) {
            if (this._hdc_mem && this._hbm_old)
                DllCall("SelectObject", "Ptr", this._hdc_mem, "Ptr", this._hbm_old, "Ptr")
            DllCall("DeleteObject", "Ptr", this._hbm)
            this._hbm := 0
            this._hbm_old := 0
        }
        if (this._hdc_mem) {
            DllCall("DeleteDC", "Ptr", this._hdc_mem)
            this._hdc_mem := 0
        }
        this._p_bits := 0
        this._dib_w := 0
        this._dib_h := 0
    }

    _EnsureResources(scale) {
        if (Abs(this._res_scale - scale) <= 0.001 && this._gdi_res.Length > 0)
            return
        this._ReleaseResources()

        mono_fam := this._CreateFamily(["Consolas", "Courier New"])
        ui_fam := this._CreateFamily(["Microsoft YaHei UI", "Microsoft YaHei", "Segoe UI"])
        if (!mono_fam || !ui_fam) {
            this._ReleaseResources()
            throw Error("GdipLayeredRenderer: 字体族创建失败")
        }
        this._mono_fam := mono_fam
        this._ui_fam := ui_fam

        ; 紧凑字号比例
        this._font_prompt := this._CreateFont(mono_fam, 13.5 * scale, 1)
        this._font_buffer := this._CreateFont(mono_fam, 13.5 * scale, 0)
        this._font_alias := this._CreateFont(mono_fam, 10.5 * scale, 1)
        this._font_cmdid := this._CreateFont(mono_fam, 10 * scale, 0)
        this._font_desc := this._CreateFont(ui_fam, 12 * scale, 0)
        this._font_small := this._CreateFont(ui_fam, 9.5 * scale, 0)
        this._font_small_bold := this._CreateFont(ui_fam, 9.5 * scale, 1)
        this._font_status := this._CreateFont(ui_fam, 12 * scale, 0)

        this._fmt_near := this._CreateFormat(0)
        this._fmt_center := this._CreateFormat(1)
        this._fmt_far := this._CreateFormat(2)

        this._res_scale := scale
    }

    _ReleaseResources() {
        i := this._gdi_res.Length
        while (i >= 1) {
            obj := this._gdi_res[i]
            switch obj.kind {
                case "font":
                    DllCall("gdiplus\GdipDeleteFont", "Ptr", obj.ptr)
                case "format":
                    DllCall("gdiplus\GdipDeleteStringFormat", "Ptr", obj.ptr)
                case "family":
                    DllCall("gdiplus\GdipDeleteFontFamily", "Ptr", obj.ptr)
            }
            i--
        }
        this._gdi_res := []
        this._mono_fam := 0
        this._ui_fam := 0
        this._font_prompt := 0
        this._font_buffer := 0
        this._font_alias := 0
        this._font_cmdid := 0
        this._font_desc := 0
        this._font_small := 0
        this._font_small_bold := 0
        this._font_status := 0
        this._fmt_near := 0
        this._fmt_center := 0
        this._fmt_far := 0
        this._res_scale := -1.0
    }

    _ReleaseBrushes() {
        for k, ptr in this._brush_cache
            DllCall("gdiplus\GdipDeleteBrush", "Ptr", ptr)
        this._brush_cache := Map()
    }

    _CreateFamily(names) {
        for name in names {
            fam := 0
            status := DllCall("gdiplus\GdipCreateFontFamilyFromName", "Str", name, "Ptr", 0, "Ptr*", &fam)
            if (status == 0 && fam) {
                this._gdi_res.Push({ kind: "family", ptr: fam })
                return fam
            }
        }
        fam := 0
        status := DllCall("gdiplus\GdipGetGenericFontFamilySansSerif", "Ptr*", &fam)
        if (status == 0 && fam) {
            this._gdi_res.Push({ kind: "family", ptr: fam })
            return fam
        }
        return 0
    }

    _CreateFont(family, size_px, style) {
        font := 0
        status := DllCall("gdiplus\GdipCreateFont", "Ptr", family, "Float", size_px, "Int", style, "Int", 2, "Ptr*", &font)
        if (status != 0 || !font)
            throw Error("GdipLayeredRenderer: GdipCreateFont 失败，status=" . status)
        this._gdi_res.Push({ kind: "font", ptr: font })
        return font
    }

    _CreateFormat(align) {
        fmt := 0
        status := DllCall("gdiplus\GdipCreateStringFormat", "Int", 0, "Int", 0, "Ptr*", &fmt)
        if (status != 0 || !fmt)
            throw Error("GdipLayeredRenderer: GdipCreateStringFormat 失败，status=" . status)
        DllCall("gdiplus\GdipSetStringFormatAlign", "Ptr", fmt, "Int", align)
        DllCall("gdiplus\GdipSetStringFormatLineAlign", "Ptr", fmt, "Int", 1) ; Center
        DllCall("gdiplus\GdipSetStringFormatTrimming", "Ptr", fmt, "Int", 3)   ; EllipsisCharacter
        DllCall("gdiplus\GdipSetStringFormatFlags", "Ptr", fmt, "Int", 0x1000) ; NoWrap
        this._gdi_res.Push({ kind: "format", ptr: fmt })
        return fmt
    }

    _Brush(argb) {
        if (this._brush_cache.Has(argb))
            return this._brush_cache[argb]
        brush := 0
        status := DllCall("gdiplus\GdipCreateSolidFill", "UInt", argb, "Ptr*", &brush)
        if (status != 0 || !brush)
            throw Error("GdipLayeredRenderer: GdipCreateSolidFill 失败，status=" . status)
        this._brush_cache[argb] := brush
        return brush
    }

    ; ---- 绘图基元 ----

    _CreateRoundRectPath(x, y, w, h, r) {
        path := 0
        DllCall("gdiplus\GdipCreatePath", "Int", 0, "Ptr*", &path)
        if (!path || w <= 0 || h <= 0)
            return path
        r := Min(r, Min(w, h) / 2)
        if (r <= 0) {
            DllCall("gdiplus\GdipAddPathRectangle", "Ptr", path, "Float", x, "Float", y, "Float", w, "Float", h)
            return path
        }
        d := r * 2
        DllCall("gdiplus\GdipAddPathArc", "Ptr", path, "Float", x, "Float", y, "Float", d, "Float", d, "Float", 180, "Float", 90)
        DllCall("gdiplus\GdipAddPathArc", "Ptr", path, "Float", x + w - d, "Float", y, "Float", d, "Float", d, "Float", 270, "Float", 90)
        DllCall("gdiplus\GdipAddPathArc", "Ptr", path, "Float", x + w - d, "Float", y + h - d, "Float", d, "Float", d, "Float", 0, "Float", 90)
        DllCall("gdiplus\GdipAddPathArc", "Ptr", path, "Float", x, "Float", y + h - d, "Float", d, "Float", d, "Float", 90, "Float", 90)
        DllCall("gdiplus\GdipClosePathFigure", "Ptr", path)
        return path
    }

    _FillRectGradient(gfx, x, y, w, h, argb_top, argb_bottom) {
        if (w <= 0 || h <= 0)
            return
        rect := Buffer(16, 0)
        NumPut("Float", x, rect, 0)
        NumPut("Float", y, rect, 4)
        NumPut("Float", w, rect, 8)
        NumPut("Float", h, rect, 12)
        brush := 0
        status := DllCall("gdiplus\GdipCreateLineBrushFromRect", "Ptr", rect.Ptr, "UInt", argb_top, "UInt", argb_bottom, "Int", 1, "Int", 3, "Ptr*", &brush)
        if (status == 0 && brush) {
            DllCall("gdiplus\GdipFillRectangle", "Ptr", gfx, "Ptr", brush, "Float", x, "Float", y, "Float", w, "Float", h)
            DllCall("gdiplus\GdipDeleteBrush", "Ptr", brush)
        } else {
            this._FillRect(gfx, x, y, w, h, argb_top)
        }
    }

    _FillRoundRectGradient(gfx, x, y, w, h, r, argb_top, argb_bottom) {
        if (w <= 0 || h <= 0)
            return
        path := this._CreateRoundRectPath(x, y, w, h, r)
        if (!path)
            return
        rect := Buffer(16, 0)
        NumPut("Float", x, rect, 0)
        NumPut("Float", y, rect, 4)
        NumPut("Float", w, rect, 8)
        NumPut("Float", h, rect, 12)
        brush := 0
        status := DllCall("gdiplus\GdipCreateLineBrushFromRect", "Ptr", rect.Ptr, "UInt", argb_top, "UInt", argb_bottom, "Int", 1, "Int", 3, "Ptr*", &brush)
        if (status == 0 && brush) {
            DllCall("gdiplus\GdipFillPath", "Ptr", gfx, "Ptr", brush, "Ptr", path)
            DllCall("gdiplus\GdipDeleteBrush", "Ptr", brush)
        } else {
            DllCall("gdiplus\GdipFillPath", "Ptr", gfx, "Ptr", this._Brush(argb_top), "Ptr", path)
        }
        DllCall("gdiplus\GdipDeletePath", "Ptr", path)
    }

    _FillRoundRect(gfx, x, y, w, h, r, argb) {
        if (w <= 0 || h <= 0)
            return
        path := this._CreateRoundRectPath(x, y, w, h, r)
        if (!path)
            return
        DllCall("gdiplus\GdipFillPath", "Ptr", gfx, "Ptr", this._Brush(argb), "Ptr", path)
        DllCall("gdiplus\GdipDeletePath", "Ptr", path)
    }

    _StrokeRoundRect(gfx, x, y, w, h, r, argb, width) {
        if (w <= 0 || h <= 0)
            return
        path := this._CreateRoundRectPath(x, y, w, h, r)
        if (!path)
            return
        pen := 0
        status := DllCall("gdiplus\GdipCreatePen1", "UInt", argb, "Float", width, "Int", 2, "Ptr*", &pen)
        if (status == 0 && pen) {
            DllCall("gdiplus\GdipDrawPath", "Ptr", gfx, "Ptr", pen, "Ptr", path)
            DllCall("gdiplus\GdipDeletePen", "Ptr", pen)
        }
        DllCall("gdiplus\GdipDeletePath", "Ptr", path)
    }

    _FillRect(gfx, x, y, w, h, argb) {
        if (w <= 0 || h <= 0)
            return
        DllCall("gdiplus\GdipFillRectangle", "Ptr", gfx, "Ptr", this._Brush(argb), "Float", x, "Float", y, "Float", w, "Float", h)
    }

    _FillEllipse(gfx, x, y, w, h, argb) {
        if (w <= 0 || h <= 0)
            return
        path := 0
        DllCall("gdiplus\GdipCreatePath", "Int", 0, "Ptr*", &path)
        if (!path)
            return
        DllCall("gdiplus\GdipAddPathEllipse", "Ptr", path, "Float", x, "Float", y, "Float", w, "Float", h)
        DllCall("gdiplus\GdipFillPath", "Ptr", gfx, "Ptr", this._Brush(argb), "Ptr", path)
        DllCall("gdiplus\GdipDeletePath", "Ptr", path)
    }

    _DrawText(gfx, text, font, x, y, w, h, fmt, argb) {
        if (text == "" || !font)
            return
        rect := Buffer(16, 0)
        NumPut("Float", x, rect, 0)
        NumPut("Float", y, rect, 4)
        NumPut("Float", w, rect, 8)
        NumPut("Float", h, rect, 12)
        DllCall("gdiplus\GdipDrawString", "Ptr", gfx, "Str", text, "Int", -1, "Ptr", font, "Ptr", rect.Ptr, "Ptr", fmt, "Ptr", this._Brush(argb))
    }

    _MeasureText(gfx, text, font, fmt) {
        if (text == "" || !font)
            return 0
        layout := Buffer(16, 0)
        NumPut("Float", 0, layout, 0)
        NumPut("Float", 0, layout, 4)
        NumPut("Float", 10000, layout, 8)
        NumPut("Float", 100, layout, 12)
        bounds := Buffer(16, 0)
        cp := 0
        lf := 0
        DllCall("gdiplus\GdipMeasureString", "Ptr", gfx, "Str", text, "Int", -1, "Ptr", font, "Ptr", layout.Ptr, "Ptr", fmt, "Ptr", bounds.Ptr, "Int*", &cp, "Int*", &lf)
        return NumGet(bounds, 8, "Float")
    }

    ; ---- 场景绘制（满幅不透明画布；圆角/外框/阴影交由 Win11 DWM DWMWCP_ROUND 处理） ----

    _DrawScene(gfx, w, h, scale, status_only, query_buf, items, selected, status_text, mode_tag, active_wb) {
        border_w := Max(1, scale)

        ; 满幅 CATIA V5 浅薰衣草灰垂直渐变（100% 不透明，整窗透明度由 LWA_ALPHA 零重绘控制）
        this._FillRectGradient(gfx, 0, 0, w, h, 0xFFF2F2F8, 0xFFC9C9E0)

        if (status_only) {
            this._DrawStatusOnly(gfx, w, h, scale, status_text)
            return
        }

        ; 顶栏（36 DIP）
        top_h := 36 * scale
        this._FillRectGradient(gfx, 0, 0, w, top_h, 0xFFF4F4F9, 0xFFDBDBEC)

        badge_w := 40 * scale
        badge_h := 18 * scale
        badge_x := w - 10 * scale - badge_w
        badge_y := (top_h - badge_h) / 2
        is_live := InStr(StrUpper(mode_tag), "LIVE") ? true : false
        if (is_live) {
            badge_bg := 0xFFE4F7EB
            badge_bd := 0xFF2E9B5B
            badge_fg := 0xFF196B3A
            badge_text := "LIVE"
        } else {
            badge_bg := 0xFFFFF4DC
            badge_bd := 0xFFD98200
            badge_fg := 0xFF9C5900
            badge_text := "DRY"
        }
        this._FillRoundRect(gfx, badge_x, badge_y, badge_w, badge_h, 3 * scale, badge_bg)
        this._StrokeRoundRect(gfx, badge_x, badge_y, badge_w, badge_h, 3 * scale, badge_bd, border_w)
        this._DrawText(gfx, badge_text, this._font_small_bold, badge_x, badge_y, badge_w, badge_h, this._fmt_center, badge_fg)

        wb_short := this._ShortWorkbench(active_wb)
        wb_w := 98 * scale
        wb_x := badge_x - wb_w - 6 * scale
        this._DrawText(gfx, wb_short, this._font_small, wb_x, 0, wb_w, top_h, this._fmt_far, 0xFF4F556D)

        ; 微凹白底输入槽（模拟 CATIA Power-Input 文本框）
        box_x := 8 * scale
        box_y := 6 * scale
        box_h := top_h - 12 * scale
        box_w := wb_x - box_x - 6 * scale
        if (box_w < 120 * scale)
            box_w := 120 * scale
        this._FillRoundRect(gfx, box_x, box_y, box_w, box_h, 3 * scale, 0xFFFCFDFF)
        this._StrokeRoundRect(gfx, box_x, box_y, box_w, box_h, 3 * scale, 0xFF8C8FA8, border_w)
        this._FillRect(gfx, box_x + border_w, box_y + border_w, box_w - border_w * 2, border_w, 0x245A5D78)

        this._DrawText(gfx, ">", this._font_prompt, box_x + 7 * scale, box_y, 13 * scale, box_h, this._fmt_near, 0xFFFF7300)

        buf_x := box_x + 21 * scale
        buf_max_w := box_w - 30 * scale
        this._DrawText(gfx, query_buf, this._font_buffer, buf_x, box_y, buf_max_w, box_h, this._fmt_near, 0xFF1A2033)

        buf_text_w := this._MeasureText(gfx, query_buf, this._font_buffer, this._fmt_near)
        cursor_x := buf_x + buf_text_w + 1 * scale
        if (cursor_x > buf_x + buf_max_w - 6 * scale)
            cursor_x := buf_x + buf_max_w - 6 * scale
        this._DrawText(gfx, "|", this._font_buffer, cursor_x, box_y, 10 * scale, box_h, this._fmt_near, 0xFFFF7300)

        ; 经典浮雕双分隔线（2 DIP）
        sep_y := top_h
        this._FillRect(gfx, 0, sep_y, w, border_w, 0xFF9F9FB9)
        this._FillRect(gfx, 0, sep_y + border_w, w, border_w, 0xF0FFFFFF)

        ; 紧凑候选区（每行 23 DIP）
        area_y := sep_y + 2 * scale
        rows := Min(items.Length, 8)
        area_h := ((rows > 0) ? (rows * 23 + 4) : 26) * scale
        if (rows == 0) {
            this._DrawText(gfx, "无匹配命令（Esc 清空）", this._font_desc, 0, area_y, w, area_h, this._fmt_center, 0xFF565D75)
        } else {
            row_x := 6 * scale
            row_w := w - 12 * scale
            idx := 0
            for i, item in items {
                if (i > rows)
                    break
                idx := i - 1
                row_y := area_y + 2 * scale + idx * 23 * scale
                row_h := 21 * scale
                is_sel := (idx == selected)

                if (is_sel) {
                    this._FillRoundRectGradient(gfx, row_x, row_y, row_w, row_h, 2 * scale, 0xFF4277B8, 0xFF2D5994)
                    this._StrokeRoundRect(gfx, row_x, row_y, row_w, row_h, 2 * scale, 0xFF244A7D, border_w)
                    this._FillRect(gfx, row_x + border_w, row_y + border_w, 3 * scale, row_h - border_w * 2, 0xFFFF7300)
                }

                ; 紧凑别名键帽徽章
                ab_x := row_x + 7 * scale
                ab_w := 44 * scale
                ab_h := 16 * scale
                ab_y := row_y + (row_h - ab_h) / 2
                if (is_sel) {
                    ab_bg := 0xFFFF7300
                    ab_bd := 0xFFD95B00
                    ab_fg := 0xFFFFFFFF
                } else {
                    ab_bg := 0xFFF5F6FB
                    ab_bd := 0xFF9C9FB8
                    ab_fg := 0xFF245291
                }
                this._FillRoundRect(gfx, ab_x, ab_y, ab_w, ab_h, 2 * scale, ab_bg)
                this._StrokeRoundRect(gfx, ab_x, ab_y, ab_w, ab_h, 2 * scale, ab_bd, border_w)
                this._DrawText(gfx, String(item.alias), this._font_alias, ab_x, ab_y, ab_w, ab_h, this._fmt_center, ab_fg)

                ; 描述
                right_edge := row_x + row_w - 8 * scale
                desc_x := ab_x + ab_w + 8 * scale
                desc_w := right_edge - 205 * scale - desc_x
                if (desc_w < 80 * scale)
                    desc_w := 80 * scale
                desc_fg := is_sel ? 0xFFFFFFFF : 0xFF1C2233
                this._DrawText(gfx, String(item.desc), this._font_desc, desc_x, row_y, desc_w, row_h, this._fmt_near, desc_fg)

                ; 右侧：实底 [待迁移] 或 CommandHeader ID
                if (!item.is_ascii) {
                    bw := 58 * scale
                    bh := 15 * scale
                    bx := right_edge - bw
                    by := row_y + (row_h - bh) / 2
                    this._FillRoundRect(gfx, bx, by, bw, bh, 2 * scale, 0xFFFFEFEF)
                    this._StrokeRoundRect(gfx, bx, by, bw, bh, 2 * scale, 0xFFD04A4A, border_w)
                    this._DrawText(gfx, "[待迁移]", this._font_small_bold, bx, by, bw, bh, this._fmt_center, 0xFFB82E2E)
                } else {
                    cw := 196 * scale
                    cx := right_edge - cw
                    c_fg := is_sel ? 0xFFDCEBFF : 0xFF515870
                    this._DrawText(gfx, String(item.cmd_id), this._font_cmdid, cx, row_y, cw, row_h, this._fmt_far, c_fg)
                }
            }
        }

        ; 底部微栏（20 DIP，含 F8 字体模式标签）
        footer_h := 20 * scale
        footer_y := h - footer_h
        this._FillRect(gfx, 0, footer_y, w, footer_h, 0xFFC2C2DA)
        this._FillRect(gfx, 0, footer_y, w, border_w, 0xFF9F9FB9)
        this._FillRect(gfx, 0, footer_y + border_w, w, border_w, 0xCCFFFFFF)
        footer_text := (status_text != "") ? status_text : "Space/Enter 执行 · Tab/↑↓ 候选 · Esc 清空 · F8 字体"
        hint_tag := this.GetTextHintTag()
        this._DrawText(gfx, footer_text, this._font_small, 10 * scale, footer_y + border_w, w - 62 * scale, footer_h - border_w, this._fmt_near, 0xFF454B63)
        this._DrawText(gfx, hint_tag, this._font_small_bold, w - 50 * scale, footer_y + border_w, 40 * scale, footer_h - border_w, this._fmt_far, 0xFF245291)
    }

    _DrawStatusOnly(gfx, w, h, scale, status_text) {
        dot_color := 0xFFFF7300
        text_color := 0xFF1F2433
        if (InStr(status_text, "Fail-Fast") || InStr(status_text, "待迁移")) {
            dot_color := 0xFFC93B3B
            text_color := 0xFFA62626
        } else if (InStr(status_text, "[LIVE]")) {
            dot_color := 0xFF1E824C
            text_color := 0xFF16613A
        }

        dot_r := 3.5 * scale
        dot_cx := 14 * scale
        dot_cy := h / 2
        this._FillEllipse(gfx, dot_cx - dot_r, dot_cy - dot_r, dot_r * 2, dot_r * 2, dot_color)

        this._DrawText(gfx, status_text, this._font_status, 26 * scale, 0, w - 36 * scale, h, this._fmt_near, text_color)
    }

    ; ---- 辅助 ----

    _ShortWorkbench(wb) {
        short := wb
        if (SubStr(short, 1, 6) == "CATAfr")
            short := SubStr(short, 7)
        else if (SubStr(short, 1, 6) == "CATAif")
            short := SubStr(short, 7)
        else if (SubStr(short, 1, 3) == "CAT")
            short := SubStr(short, 4)
        if (short == "")
            short := wb
        if (StrLen(short) > 16)
            short := SubStr(short, -16)
        return short
    }

    _GetCursorPos() {
        pt := Buffer(8, 0)
        if DllCall("GetCursorPos", "Ptr", pt.Ptr)
            return { x: NumGet(pt, 0, "Int"), y: NumGet(pt, 4, "Int") }
        return { x: 0, y: 0 }
    }

    _StateHas(state, names) {
        if !(state is Object)
            return false
        if (state is Map) {
            for n in names {
                if state.Has(n)
                    return true
            }
            return false
        }
        for n in names {
            if state.HasProp(n)
                return true
        }
        return false
    }

    _StateGet(state, names, default := "") {
        if !(state is Object)
            return default
        if (state is Map) {
            for n in names {
                if state.Has(n)
                    return state[n]
            }
            return default
        }
        for n in names {
            if state.HasProp(n)
                return state.%n%
        }
        return default
    }

    _StateNum(state, names, default := 0) {
        v := this._StateGet(state, names, default)
        if (v == "" || !IsNumber(v))
            return default
        return v + 0
    }
}
