; GdipLayeredRenderer.ahk — 纯 AHK v2 + 系统 gdiplus.dll 分层透明 HUD 渲染器
; 零新增外部 DLL；单例 GdiplusStartup/Shutdown；DIB 与字体按尺寸/scale 缓存。

class _HudLayeredHost extends Gui {
    __New(options := "") {
        super.__New(options)
    }
}

class GdipLayeredRenderer {
    __New() {
        this._destroyed := false
        this._visible := false
        this.LOGICAL_WIDTH := 520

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
        this.hwnd := 0
        this.gui := ""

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
    }

    GetMeta() {
        return { name: "GDI+ Layered", dll_deps: "gdiplus.dll (system)" }
    }

    GetHwnd() {
        return this.hwnd
    }

    IsVisible() {
        return this._visible
    }

    ComputeLogicalHeight(item_count, status_only := false) {
        PAD := 10
        if (status_only)
            return PAD * 2 + 42
        if (item_count < 0)
            item_count := 0
        area_h := (item_count > 0) ? (Min(item_count, 8) * 32 + 8) : 34
        return 44 + 1 + area_h + 22 + PAD * 2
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
        DllCall("ShowWindow", "Ptr", this.hwnd, "Int", 4) ; SW_SHOWNOACTIVATE
        this._visible := true
    }

    Hide() {
        if (this._destroyed || !this.hwnd)
            return
        DllCall("ShowWindow", "Ptr", this.hwnd, "Int", 0)
        this._visible := false
    }

    Destroy() {
        if (this._destroyed)
            return
        this._destroyed := true

        this._ReleaseResources()
        this._ReleaseBrushes()
        this._ReleaseDib()

        try {
            if (this.gui != "" && IsObject(this.gui))
                this.gui.Destroy()
        }
        this.gui := ""
        this.hwnd := 0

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
                ; ShowStatusFlash 传入的 rect 按普通高度计算，这里收紧为短卡片高度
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
        ; 分层透明窗口使用 AntiAliasGridFit，避免 ClearType 产生黑边
        DllCall("gdiplus\GdipSetTextRenderingHint", "Ptr", pGfx, "Int", 4)
        DllCall("gdiplus\GdipGraphicsClear", "Ptr", pGfx, "UInt", 0)

        try {
            this._DrawScene(pGfx, w, h, scale, status_only, query_buf, items, selected, status_text, mode_tag, active_wb)
        } finally {
            DllCall("gdiplus\GdipDeleteGraphics", "Ptr", pGfx)
            DllCall("gdiplus\GdipDisposeImage", "Ptr", pBmp)
        }

        ptDst := Buffer(8, 0)
        NumPut("Int", dst_x, ptDst, 0)
        NumPut("Int", dst_y, ptDst, 4)
        sz := Buffer(8, 0)
        NumPut("Int", w, sz, 0)
        NumPut("Int", h, sz, 4)
        ptSrc := Buffer(8, 0)
        blend := Buffer(4, 0)
        NumPut("UChar", 0, blend, 0)   ; BlendOp = AC_SRC_OVER
        NumPut("UChar", 0, blend, 1)   ; BlendFlags
        NumPut("UChar", 255, blend, 2) ; SourceConstantAlpha
        NumPut("UChar", 1, blend, 3)   ; AlphaFormat = AC_SRC_ALPHA

        DllCall("UpdateLayeredWindow", "Ptr", this.hwnd, "Ptr", 0, "Ptr", ptDst.Ptr, "Ptr", sz.Ptr, "Ptr", this._hdc_mem, "Ptr", ptSrc.Ptr, "UInt", 0, "Ptr", blend.Ptr, "UInt", 2)

        if (!this._visible) {
            DllCall("ShowWindow", "Ptr", this.hwnd, "Int", 4) ; SW_SHOWNOACTIVATE
            this._visible := true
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

        this._font_prompt := this._CreateFont(mono_fam, 16 * scale, 1)
        this._font_buffer := this._CreateFont(mono_fam, 16 * scale, 0)
        this._font_alias := this._CreateFont(mono_fam, 11 * scale, 1)
        this._font_cmdid := this._CreateFont(mono_fam, 10.5 * scale, 0)
        this._font_desc := this._CreateFont(ui_fam, 12.5 * scale, 0)
        this._font_small := this._CreateFont(ui_fam, 10 * scale, 0)
        this._font_small_bold := this._CreateFont(ui_fam, 10 * scale, 1)
        this._font_status := this._CreateFont(ui_fam, 13 * scale, 0)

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
        ; LinearGradientModeVertical = 1, WrapModeTileFlipXY = 3（避免边缘 1px 回绕伪影）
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

    ; ---- 场景绘制（CATIA V5 浅薰衣草灰工业风，精确吸色：#F0F0F0 / #DBDBEC / #CFCFE6 / #ADADC1 / #FF7300） ----

    _DrawScene(gfx, w, h, scale, status_only, query_buf, items, selected, status_text, mode_tag, active_wb) {
        pad := 10 * scale
        panel_x := pad
        panel_y := pad
        panel_w := w - pad * 2
        panel_h := h - pad * 2
        if (panel_w <= 0 || panel_h <= 0)
            return

        r_panel := 4 * scale
        border_w := Max(1, scale)

        ; 轻薄冷灰阴影（2 层，保持 CATIA 利落工业感）
        this._FillRoundRect(gfx, panel_x - 3 * scale, panel_y - 2 * scale, panel_w + 6 * scale, panel_h + 6 * scale, r_panel + 3 * scale, 0x1A1E2238)
        this._FillRoundRect(gfx, panel_x - 1 * scale, panel_y, panel_w + 2 * scale, panel_h + 3 * scale, r_panel + 1 * scale, 0x2A1E2238)

        ; 主底板：CATIA V5 标志性垂直浅薰衣草灰渐变（95% 不透明微透视口）
        this._FillRoundRectGradient(gfx, panel_x, panel_y, panel_w, panel_h, r_panel, 0xF5F0F0F6, 0xF0C9C9E0)
        ; 3D 浮雕双边框：内层白高光 + 外层冷灰紫硬边
        this._StrokeRoundRect(gfx, panel_x + border_w, panel_y + border_w, panel_w - border_w * 2, panel_h - border_w * 2, Max(1, r_panel - border_w), 0xCCFFFFFF, border_w)
        this._StrokeRoundRect(gfx, panel_x, panel_y, panel_w, panel_h, r_panel, 0xFF7D7D99, border_w)

        if (status_only) {
            this._DrawStatusOnly(gfx, panel_x, panel_y, panel_w, panel_h, scale, status_text)
            return
        }

        ; 顶栏：左侧内凹白底输入框槽 + 右侧工作台与模式徽章
        top_h := 44 * scale
        this._FillRoundRectGradient(gfx, panel_x + border_w, panel_y + border_w, panel_w - border_w * 2, top_h - border_w, Max(1, r_panel - border_w), 0xF5F2F2F7, 0xF2DBDBEC)

        badge_w := 46 * scale
        badge_h := 20 * scale
        badge_x := panel_x + panel_w - 12 * scale - badge_w
        badge_y := panel_y + (top_h - badge_h) / 2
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
        wb_w := 112 * scale
        wb_x := badge_x - wb_w - 8 * scale
        this._DrawText(gfx, wb_short, this._font_small, wb_x, panel_y, wb_w, top_h, this._fmt_far, 0xFF4F556D)

        ; 微凹命令输入槽（模拟 CATIA Power-Input 文本框）
        box_x := panel_x + 10 * scale
        box_y := panel_y + 8 * scale
        box_h := top_h - 16 * scale
        box_w := wb_x - box_x - 8 * scale
        if (box_w < 120 * scale)
            box_w := 120 * scale
        this._FillRoundRect(gfx, box_x, box_y, box_w, box_h, 3 * scale, 0xFFFCFDFF)
        this._StrokeRoundRect(gfx, box_x, box_y, box_w, box_h, 3 * scale, 0xFF8C8FA8, border_w)
        ; 顶内侧微阴影强调凹槽感
        this._FillRect(gfx, box_x + border_w, box_y + border_w, box_w - border_w * 2, border_w, 0x285A5D78)

        this._DrawText(gfx, ">", this._font_prompt, box_x + 8 * scale, box_y, 14 * scale, box_h, this._fmt_near, 0xFFFF7300)

        buf_x := box_x + 24 * scale
        buf_max_w := box_w - 34 * scale
        this._DrawText(gfx, query_buf, this._font_buffer, buf_x, box_y, buf_max_w, box_h, this._fmt_near, 0xFF1A2033)

        buf_text_w := this._MeasureText(gfx, query_buf, this._font_buffer, this._fmt_near)
        cursor_x := buf_x + buf_text_w + 1 * scale
        if (cursor_x > buf_x + buf_max_w - 6 * scale)
            cursor_x := buf_x + buf_max_w - 6 * scale
        this._DrawText(gfx, "|", this._font_buffer, cursor_x, box_y, 10 * scale, box_h, this._fmt_near, 0xFFFF7300)

        ; 经典浮雕双分隔线（深冷灰紫 + 高光白）
        sep_y := panel_y + top_h
        this._FillRect(gfx, panel_x + border_w, sep_y, panel_w - border_w * 2, border_w, 0xFF9F9FB9)
        this._FillRect(gfx, panel_x + border_w, sep_y + border_w, panel_w - border_w * 2, border_w, 0xF0FFFFFF)

        ; 候选区（底色承接主渐变 #CFCFE6）
        area_y := sep_y + border_w * 2
        rows := Min(items.Length, 8)
        area_h := ((rows > 0) ? (rows * 32 + 8) : 34) * scale
        if (rows == 0) {
            this._DrawText(gfx, "无匹配命令（Esc 清空）", this._font_desc, panel_x, area_y, panel_w, area_h, this._fmt_center, 0xFF565D75)
        } else {
            row_x := panel_x + 7 * scale
            row_w := panel_w - 14 * scale
            idx := 0
            for i, item in items {
                if (i > rows)
                    break
                idx := i - 1
                row_y := area_y + 4 * scale + idx * 32 * scale
                row_h := 29 * scale
                is_sel := (idx == selected)

                if (is_sel) {
                    ; 经典 CATIA 工业湛蓝渐变高亮 + 左侧亮橙 #FF7300 强调竖条
                    this._FillRoundRectGradient(gfx, row_x, row_y, row_w, row_h, 3 * scale, 0xFF4277B8, 0xFF2D5994)
                    this._StrokeRoundRect(gfx, row_x, row_y, row_w, row_h, 3 * scale, 0xFF244A7D, border_w)
                    this._FillRect(gfx, row_x + border_w, row_y + border_w, 3 * scale, row_h - border_w * 2, 0xFFFF7300)
                }

                ; 别名键帽徽章
                ab_x := row_x + 9 * scale
                ab_w := 54 * scale
                ab_h := 20 * scale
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
                this._FillRoundRect(gfx, ab_x, ab_y, ab_w, ab_h, 3 * scale, ab_bg)
                this._StrokeRoundRect(gfx, ab_x, ab_y, ab_w, ab_h, 3 * scale, ab_bd, border_w)
                this._DrawText(gfx, String(item.alias), this._font_alias, ab_x, ab_y, ab_w, ab_h, this._fmt_center, ab_fg)

                ; 描述
                right_edge := row_x + row_w - 10 * scale
                desc_x := ab_x + ab_w + 10 * scale
                desc_w := right_edge - 220 * scale - desc_x
                if (desc_w < 80 * scale)
                    desc_w := 80 * scale
                desc_fg := is_sel ? 0xFFFFFFFF : 0xFF1C2233
                this._DrawText(gfx, String(item.desc), this._font_desc, desc_x, row_y, desc_w, row_h, this._fmt_near, desc_fg)

                ; 右侧：待迁移徽章（实底高对比）或命令 ID
                if (!item.is_ascii) {
                    bw := 62 * scale
                    bh := 19 * scale
                    bx := right_edge - bw
                    by := row_y + (row_h - bh) / 2
                    this._FillRoundRect(gfx, bx, by, bw, bh, 3 * scale, 0xFFFFEFEF)
                    this._StrokeRoundRect(gfx, bx, by, bw, bh, 3 * scale, 0xFFD04A4A, border_w)
                    this._DrawText(gfx, "[待迁移]", this._font_small_bold, bx, by, bw, bh, this._fmt_center, 0xFFB82E2E)
                } else {
                    cw := 210 * scale
                    cx := right_edge - cw
                    c_fg := is_sel ? 0xFFDCEBFF : 0xFF515870
                    this._DrawText(gfx, String(item.cmd_id), this._font_cmdid, cx, row_y, cw, row_h, this._fmt_far, c_fg)
                }
            }
        }

        ; 底部微栏：CATIA 底部沉色 #C0C0D8 + 浮雕顶线
        footer_h := 22 * scale
        footer_y := panel_y + panel_h - footer_h
        this._FillRect(gfx, panel_x + border_w, footer_y, panel_w - border_w * 2, footer_h - border_w, 0xE8C2C2DA)
        this._FillRect(gfx, panel_x + border_w, footer_y, panel_w - border_w * 2, border_w, 0xFF9F9FB9)
        this._FillRect(gfx, panel_x + border_w, footer_y + border_w, panel_w - border_w * 2, border_w, 0xCCFFFFFF)
        footer_text := (status_text != "") ? status_text : "Space/Enter 执行 · Tab/↑↓ 选候选 · Esc 清空"
        this._DrawText(gfx, footer_text, this._font_small, panel_x + 12 * scale, footer_y + border_w, panel_w - 24 * scale, footer_h - border_w, this._fmt_near, 0xFF454B63)
    }

    _DrawStatusOnly(gfx, panel_x, panel_y, panel_w, panel_h, scale, status_text) {
        dot_color := 0xFFFF7300
        text_color := 0xFF1F2433
        if (InStr(status_text, "Fail-Fast") || InStr(status_text, "待迁移")) {
            dot_color := 0xFFC93B3B
            text_color := 0xFFA62626
        } else if (InStr(status_text, "[LIVE]")) {
            dot_color := 0xFF1E824C
            text_color := 0xFF16613A
        }

        dot_r := 4 * scale
        dot_cx := panel_x + 18 * scale
        dot_cy := panel_y + panel_h / 2
        this._FillEllipse(gfx, dot_cx - dot_r, dot_cy - dot_r, dot_r * 2, dot_r * 2, dot_color)

        this._DrawText(gfx, status_text, this._font_status, panel_x + 32 * scale, panel_y, panel_w - 46 * scale, panel_h, this._fmt_near, text_color)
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
