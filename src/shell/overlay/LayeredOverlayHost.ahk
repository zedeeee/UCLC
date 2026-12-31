#Requires AutoHotkey v2.0
#Include "GdipRuntime.ahk"
; LayeredOverlayHost.ahk — 统一 GDI+ 分层叠加窗口基座（Phase 3 Wave 1）
; 提供 RAII 32-bit DIBSection、GDI+ 资源缓存、GDI+ 画布基元、LWA/ULW 双呈现模式
; 分层窗口宿主、命中区域注册表与工作区夹取辅助。
; 全程零焦点抢占：WS_EX_LAYERED + WS_EX_NOACTIVATE + SWP_NOACTIVATE + SW_SHOWNOACTIVATE，
; 交互式窗口通过 WM_MOUSEACTIVATE 返回 MA_NOACTIVATE(3) 拒绝激活。

; 模态审计合规：绝不裸调 Gui()，统一通过该子类实例化宿主窗口
class _LayeredGuiHost extends Gui {
    __New(options := "") {
        super.__New(options)
    }
}

; ---------------------------------------------------------------------------
; WeakCallback — 弱引用回调分发器（打破 OnMessage / SetTimer / 子窗口回调循环引用）
; ---------------------------------------------------------------------------
class WeakCallback {
    _ptr := 0
    _method := ""

    __New(target, method_name) {
        this._ptr := IsObject(target) ? ObjPtr(target) : 0
        this._method := String(method_name)
    }

    Invalidate() {
        this._ptr := 0
    }

    Call(args*) {
        if (!this._ptr)
            return
        obj := ObjFromPtrAddRef(this._ptr)
        return obj.%this._method%(args*)
    }
}

; ---------------------------------------------------------------------------
; DibSurface — RAII 32-bit top-down DIBSection
; ---------------------------------------------------------------------------
class DibSurface {
    hdc := 0
    hbm := 0
    hbm_old := 0
    p_bits := 0
    w := 0
    h := 0

    Ensure(w, h) {
        wi := Integer(w)
        hi := Integer(h)
        if (wi <= 0 || hi <= 0)
            throw Error("DibSurface: 无效尺寸 " . wi . "x" . hi)
        if (this.w == wi && this.h == hi && this.hdc && this.hbm && this.p_bits)
            return true
        this.Release()

        hdc := DllCall("CreateCompatibleDC", "Ptr", 0, "Ptr")
        if (!hdc)
            throw Error("DibSurface: CreateCompatibleDC 失败")

        bi := Buffer(40, 0)
        NumPut("UInt", 40, bi, 0)
        NumPut("Int", wi, bi, 4)
        NumPut("Int", -hi, bi, 8) ; top-down DIB
        NumPut("UShort", 1, bi, 12)
        NumPut("UShort", 32, bi, 14)
        NumPut("UInt", 0, bi, 16)

        bits := 0
        hbm := DllCall("CreateDIBSection", "Ptr", hdc, "Ptr", bi.Ptr, "UInt", 0, "Ptr*", &bits, "Ptr", 0, "UInt", 0, "Ptr")
        if (!hbm || !bits) {
            DllCall("DeleteDC", "Ptr", hdc)
            throw Error("DibSurface: CreateDIBSection 失败")
        }

        old := DllCall("SelectObject", "Ptr", hdc, "Ptr", hbm, "Ptr")
        if (!old) {
            DllCall("DeleteObject", "Ptr", hbm)
            DllCall("DeleteDC", "Ptr", hdc)
            throw Error("DibSurface: SelectObject 失败")
        }

        this.hdc := hdc
        this.hbm := hbm
        this.hbm_old := old
        this.p_bits := bits
        this.w := wi
        this.h := hi
        return true
    }

    Release() {
        if (this.hbm) {
            if (this.hdc && this.hbm_old)
                DllCall("SelectObject", "Ptr", this.hdc, "Ptr", this.hbm_old, "Ptr")
            DllCall("DeleteObject", "Ptr", this.hbm)
        }
        if (this.hdc)
            DllCall("DeleteDC", "Ptr", this.hdc)
        this.hdc := 0
        this.hbm := 0
        this.hbm_old := 0
        this.p_bits := 0
        this.w := 0
        this.h := 0
    }

    __Delete() {
        try this.Release()
    }
}

; ---------------------------------------------------------------------------
; GdipResourceCache — 可复用 GDI+ 资源缓存
; 持有 GdipRuntime 引用，DisposeAll() 保证先删除全部 GDI+ 对象再释放运行时。
; ---------------------------------------------------------------------------
class GdipResourceCache {
    static MAX_GRADIENT_CACHE := 256

    fmt_near := 0
    fmt_center := 0
    fmt_far := 0

    __New() {
        this.fmt_near := 0
        this.fmt_center := 0
        this.fmt_far := 0
        this._formats := []
        this._font_res := []
        this._solid_cache := Map()
        this._grad_cache := Map()
        this._runtime_held := false
        this._disposed := false

        GdipRuntime.Acquire()
        this._runtime_held := true
        try {
            this.InitFormats()
        } catch as e {
            this.DisposeAll()
            throw e
        }
    }

    InitFormats() {
        if (this.fmt_near && this.fmt_center && this.fmt_far)
            return true
        if (!this.fmt_near)
            this.fmt_near := this.CreateStringFormat(0)
        if (!this.fmt_center)
            this.fmt_center := this.CreateStringFormat(1)
        if (!this.fmt_far)
            this.fmt_far := this.CreateStringFormat(2)
        return true
    }

    CreateStringFormat(align := 0, line_align := 1, trimming := 3, flags := 0x1000) {
        fmt := 0
        status := DllCall("gdiplus\GdipCreateStringFormat", "Int", 0, "Int", 0, "Ptr*", &fmt)
        if (status != 0 || !fmt)
            throw Error("GdipResourceCache: GdipCreateStringFormat 失败，status=" . status)
        DllCall("gdiplus\GdipSetStringFormatAlign", "Ptr", fmt, "Int", Integer(align))
        DllCall("gdiplus\GdipSetStringFormatLineAlign", "Ptr", fmt, "Int", Integer(line_align))
        DllCall("gdiplus\GdipSetStringFormatTrimming", "Ptr", fmt, "Int", Integer(trimming))
        DllCall("gdiplus\GdipSetStringFormatFlags", "Ptr", fmt, "Int", Integer(flags))
        this._formats.Push(fmt)
        return fmt
    }

    GetSolidBrush(argb) {
        key := Integer(argb)
        if this._solid_cache.Has(key)
            return this._solid_cache[key]
        brush := 0
        status := DllCall("gdiplus\GdipCreateSolidFill", "UInt", key, "Ptr*", &brush)
        if (status != 0 || !brush)
            throw Error("GdipResourceCache: GdipCreateSolidFill 失败，status=" . status)
        this._solid_cache[key] := brush
        return brush
    }

    GetGradientBrush(x, y, w, h, argb1, argb2, mode := 1) {
        c1 := Integer(argb1)
        c2 := Integer(argb2)
        m := Integer(mode)
        key := x "|" y "|" w "|" h "|" c1 "|" c2 "|" m
        if this._grad_cache.Has(key)
            return this._grad_cache[key]
        brush := _LOH_CreateGradientBrush(x, y, w, h, c1, c2, m)
        if (!brush)
            return 0
        if (this._grad_cache.Count >= GdipResourceCache.MAX_GRADIENT_CACHE)
            this.ReleaseGradients()
        this._grad_cache[key] := brush
        return brush
    }

    CreateFamily(names) {
        if !(names is Array)
            names := [names]
        for name in names {
            fam := 0
            status := DllCall("gdiplus\GdipCreateFontFamilyFromName", "Str", String(name), "Ptr", 0, "Ptr*", &fam)
            if (status == 0 && fam) {
                this._font_res.Push({ kind: "family", ptr: fam })
                return fam
            }
        }
        fam := 0
        status := DllCall("gdiplus\GdipGetGenericFontFamilySansSerif", "Ptr*", &fam)
        if (status == 0 && fam) {
            this._font_res.Push({ kind: "family", ptr: fam })
            return fam
        }
        return 0
    }

    CreateFont(family, px_size, style := 0) {
        if (!family)
            throw Error("GdipResourceCache: CreateFont 需要有效 FontFamily")
        font := 0
        status := DllCall("gdiplus\GdipCreateFont", "Ptr", family, "Float", px_size, "Int", Integer(style), "Int", 2, "Ptr*", &font)
        if (status != 0 || !font)
            throw Error("GdipResourceCache: GdipCreateFont 失败，status=" . status)
        this._font_res.Push({ kind: "font", ptr: font })
        return font
    }

    ReleaseGradients() {
        for k, ptr in this._grad_cache {
            try DllCall("gdiplus\GdipDeleteBrush", "Ptr", ptr)
        }
        this._grad_cache := Map()
    }

    ReleaseFonts() {
        i := this._font_res.Length
        while (i >= 1) {
            obj := this._font_res[i]
            try {
                if (obj.kind == "font")
                    DllCall("gdiplus\GdipDeleteFont", "Ptr", obj.ptr)
                else if (obj.kind == "family")
                    DllCall("gdiplus\GdipDeleteFontFamily", "Ptr", obj.ptr)
            }
            i--
        }
        this._font_res := []
        this.ReleaseGradients()
    }

    DisposeAll() {
        if (this._disposed)
            return
        this._disposed := true
        try this.ReleaseFonts()
        try this._ReleaseSolidBrushes()
        try this._ReleaseFormats()
        if (this._runtime_held) {
            this._runtime_held := false
            try GdipRuntime.Release()
        }
    }

    _ReleaseGradientBrushes() {
        this.ReleaseGradients()
    }

    _ReleaseSolidBrushes() {
        for k, ptr in this._solid_cache {
            try DllCall("gdiplus\GdipDeleteBrush", "Ptr", ptr)
        }
        this._solid_cache := Map()
    }

    _ReleaseFormats() {
        i := this._formats.Length
        while (i >= 1) {
            ptr := this._formats[i]
            try DllCall("gdiplus\GdipDeleteStringFormat", "Ptr", ptr)
            i--
        }
        this._formats := []
        this.fmt_near := 0
        this.fmt_center := 0
        this.fmt_far := 0
    }

    __Delete() {
        try this.DisposeAll()
    }
}

; ---------------------------------------------------------------------------
; GdipCanvas — RAII 每帧 GDI+ 图形上下文（包裹 DibSurface）
; 实例方法使用 this.gfx；同名静态方法通过文件末尾 DefineProp 绑定，
; 静态签名在首位额外接收 gfx 指针（例如 GdipCanvas.FillRect(gfx, ...)）。
; ---------------------------------------------------------------------------
class GdipCanvas {
    gfx := 0
    bmp := 0
    w := 0
    h := 0
    _disposed := true

    __New(dib_surface, clear_argb := "", text_hint := 5, smoothing := 4) {
        this.gfx := 0
        this.bmp := 0
        this.w := 0
        this.h := 0
        this._disposed := true
        if !IsObject(dib_surface)
            throw Error("GdipCanvas: 需要有效 DibSurface")
        w := Integer(dib_surface.w)
        h := Integer(dib_surface.h)
        if (w <= 0 || h <= 0 || !dib_surface.p_bits)
            throw Error("GdipCanvas: DibSurface 尚未分配")

        pBmp := 0
        status := DllCall("gdiplus\GdipCreateBitmapFromScan0", "Int", w, "Int", h, "Int", w * 4, "Int", 0x000E200B, "Ptr", dib_surface.p_bits, "Ptr*", &pBmp)
        if (status != 0 || !pBmp)
            throw Error("GdipCanvas: GdipCreateBitmapFromScan0 失败，status=" . status)

        pGfx := 0
        status := DllCall("gdiplus\GdipGetImageGraphicsContext", "Ptr", pBmp, "Ptr*", &pGfx)
        if (status != 0 || !pGfx) {
            DllCall("gdiplus\GdipDisposeImage", "Ptr", pBmp)
            throw Error("GdipCanvas: GdipGetImageGraphicsContext 失败，status=" . status)
        }

        this.gfx := pGfx
        this.bmp := pBmp
        this.w := w
        this.h := h
        this._disposed := false

        DllCall("gdiplus\GdipSetSmoothingMode", "Ptr", pGfx, "Int", Integer(smoothing))
        DllCall("gdiplus\GdipSetTextRenderingHint", "Ptr", pGfx, "Int", Integer(text_hint))
        if (clear_argb != "")
            DllCall("gdiplus\GdipGraphicsClear", "Ptr", pGfx, "UInt", Integer(clear_argb))
    }

    Dispose() {
        if (this.gfx) {
            try DllCall("gdiplus\GdipDeleteGraphics", "Ptr", this.gfx)
            this.gfx := 0
        }
        if (this.bmp) {
            try DllCall("gdiplus\GdipDisposeImage", "Ptr", this.bmp)
            this.bmp := 0
        }
        this._disposed := true
    }

    FillRect(x, y, w, h, argb, cache := "") {
        return _LOH_FillRect(this.gfx, x, y, w, h, argb, cache)
    }

    FillRectGradient(x, y, w, h, argb1, argb2, mode := 1, cache := "") {
        return _LOH_FillRectGradient(this.gfx, x, y, w, h, argb1, argb2, mode, cache)
    }

    CreateRoundRectPath(x, y, w, h, radius) {
        return _LOH_CreateRoundRectPath(x, y, w, h, radius)
    }

    FillRoundRect(x, y, w, h, radius, argb, cache := "") {
        return _LOH_FillRoundRect(this.gfx, x, y, w, h, radius, argb, cache)
    }

    FillRoundRectGradient(x, y, w, h, radius, argb1, argb2, mode := 1, cache := "") {
        return _LOH_FillRoundRectGradient(this.gfx, x, y, w, h, radius, argb1, argb2, mode, cache)
    }

    StrokeRoundRect(x, y, w, h, radius, argb, pen_w := 1.0) {
        return _LOH_StrokeRoundRect(this.gfx, x, y, w, h, radius, argb, pen_w)
    }

    FillEllipse(x, y, w, h, argb, cache := "") {
        return _LOH_FillEllipse(this.gfx, x, y, w, h, argb, cache)
    }

    DrawEllipse(x, y, w, h, argb, pen_w := 1.0) {
        return _LOH_DrawEllipse(this.gfx, x, y, w, h, argb, pen_w)
    }

    DrawLine(x1, y1, x2, y2, argb, pen_w := 1.0) {
        return _LOH_DrawLine(this.gfx, x1, y1, x2, y2, argb, pen_w)
    }

    DrawArc(x, y, w, h, start_angle, sweep_angle, argb, pen_w := 1.0) {
        return _LOH_DrawArc(this.gfx, x, y, w, h, start_angle, sweep_angle, argb, pen_w)
    }

    DrawText(text, font, x, y, w, h, argb, fmt, cache := "") {
        return _LOH_DrawText(this.gfx, text, font, x, y, w, h, argb, fmt, cache)
    }

    MeasureText(text, font, max_w := 10000, max_h := 1000, fmt := 0) {
        return _LOH_MeasureText(this.gfx, text, font, max_w, max_h, fmt)
    }

    __Delete() {
        try this.Dispose()
    }
}

; ---------------------------------------------------------------------------
; LayeredOverlayWindow — 可复用单分层 HWND 宿主（lwa / ulw 双模式）
; ---------------------------------------------------------------------------
class LayeredOverlayWindow {
    _destroyed := true
    _runtime_acquired := false
    _visible := false
    _render_count := 0
    _present_mode := "lwa"
    _click_through := true
    _alpha := 255
    _dwm_mode := "none"
    _dwm_border_color := 0x0044403E
    _dwm_corner_hr := -1
    _dwm_border_hr := -1
    _gui := ""
    _hwnd := 0
    _dib := ""
    _hooks := ""
    _rect := ""
    _on_mouse_down := ""
    _on_mouse_move := ""
    _on_mouse_leave := ""
    _cb_paint := ""
    _cb_erase := ""
    _cb_mouseact := ""
    _cb_down := ""
    _cb_move := ""
    _cb_leave := ""

    __New(opts := "") {
        this._destroyed := false
        this._runtime_acquired := false
        this._visible := false
        this._render_count := 0
        this._gui := ""
        this._hwnd := 0
        this._dib := ""
        this._hooks := Map()
        this._rect := { x: 0, y: 0, w: 0, h: 0 }
        this._dwm_corner_hr := -1
        this._dwm_border_hr := -1

        pm := StrLower(Trim(String(_LOH_OptGet(opts, "present_mode", "lwa"))))
        if (pm != "ulw")
            pm := "lwa"
        this._present_mode := pm

        ct_default := (pm == "lwa")
        ct_raw := _LOH_OptGet(opts, "click_through", ct_default)
        this._click_through := ct_raw ? true : false

        alpha_raw := _LOH_OptGet(opts, "alpha", 255)
        this._alpha := Max(0, Min(255, Integer(Round(_LOH_Num(alpha_raw, 255)))))

        dm := StrLower(Trim(String(_LOH_OptGet(opts, "dwm_mode", "none"))))
        if (dm != "round" && dm != "square")
            dm := "none"
        this._dwm_mode := dm

        bc_raw := _LOH_OptGet(opts, "dwm_border_color", 0x0044403E)
        this._dwm_border_color := Integer(_LOH_Num(bc_raw, 0x0044403E))

        this._on_mouse_down := _LOH_CbOrEmpty(_LOH_OptGet(opts, "on_mouse_down", ""))
        this._on_mouse_move := _LOH_CbOrEmpty(_LOH_OptGet(opts, "on_mouse_move", ""))
        this._on_mouse_leave := _LOH_CbOrEmpty(_LOH_OptGet(opts, "on_mouse_leave", ""))

        this._cb_paint := WeakCallback(this, "_OnPaint")
        this._cb_erase := WeakCallback(this, "_OnEraseBkgnd")
        this._cb_mouseact := WeakCallback(this, "_OnMouseActivate")
        this._cb_down := WeakCallback(this, "_OnLButtonDown")
        this._cb_move := WeakCallback(this, "_OnMouseMove")
        this._cb_leave := WeakCallback(this, "_OnMouseLeave")

        try {
            GdipRuntime.Acquire()
            this._runtime_acquired := true
            this._dib := DibSurface()
            this._gui := _LayeredGuiHost("-Caption +ToolWindow +AlwaysOnTop +E0x80000 +E0x08000000 -DPIScale")
            this._hwnd := this._gui.Hwnd
            this.SetClickThrough(this._click_through)
            if (this._dwm_mode != "none")
                this.SetDwmMode(this._dwm_mode, this._dwm_border_color)
            if (this._present_mode == "lwa") {
                this._HookMessage(0x000F, this._cb_paint)
                this._HookMessage(0x0014, this._cb_erase)
                DllCall("SetLayeredWindowAttributes", "Ptr", this._hwnd, "UInt", 0, "UChar", this._alpha, "UInt", 2)
            }
        } catch as e {
            try this.Destroy()
            throw Error("LayeredOverlayWindow: 初始化失败: " . e.Message)
        }
    }

    Hwnd() => this._hwnd
    Gui() => this._gui
    Surface() => this._dib
    IsVisible() => this._visible
    GetAlpha() => this._alpha
    GetRenderCount() => this._render_count

    GetRect() {
        if !IsObject(this._rect)
            return { x: 0, y: 0, w: 0, h: 0 }
        return { x: this._rect.x, y: this._rect.y, w: this._rect.w, h: this._rect.h }
    }

    GetDwmResults() {
        return { corner: this._dwm_corner_hr, border: this._dwm_border_hr }
    }

    SetClickThrough(enable := true) {
        if (this._destroyed || !this._hwnd)
            return false
        ct := enable ? true : false
        ex := DllCall("GetWindowLongPtrW", "Ptr", this._hwnd, "Int", -20, "Ptr")
        if (ct)
            ex := ex | 0x20 ; WS_EX_TRANSPARENT
        else
            ex := ex & ~0x20
        DllCall("SetWindowLongPtrW", "Ptr", this._hwnd, "Int", -20, "Ptr", ex, "Ptr")
        this._click_through := ct
        this._SetMouseHooks(!ct)
        return true
    }

    SetDwmMode(dwm_mode, border_color := "") {
        mode := StrLower(Trim(String(dwm_mode)))
        if (mode != "round" && mode != "square") {
            this._dwm_mode := "none"
            this._dwm_corner_hr := -1
            this._dwm_border_hr := -1
            return { corner: -1, border: -1 }
        }
        this._dwm_mode := mode
        bc := this._dwm_border_color
        if (Trim(String(border_color)) != "")
            bc := Integer(_LOH_Num(border_color, this._dwm_border_color))
        this._dwm_border_color := bc

        corner_hr := -1
        border_hr := -1
        if (this._hwnd) {
            pref_val := (mode == "round") ? 2 : 1
            try {
                pref := Buffer(4, 0)
                NumPut("Int", pref_val, pref, 0)
                corner_hr := DllCall("dwmapi\DwmSetWindowAttribute", "Ptr", this._hwnd, "UInt", 33, "Ptr", pref.Ptr, "UInt", 4, "Int")
            } catch as e {
                corner_hr := -1
            }
            try {
                bd := Buffer(4, 0)
                NumPut("UInt", bc & 0xFFFFFFFF, bd, 0)
                border_hr := DllCall("dwmapi\DwmSetWindowAttribute", "Ptr", this._hwnd, "UInt", 34, "Ptr", bd.Ptr, "UInt", 4, "Int")
            } catch as e {
                border_hr := -1
            }
        }
        this._dwm_corner_hr := corner_hr
        this._dwm_border_hr := border_hr
        return { corner: corner_hr, border: border_hr }
    }

    SetAlpha(alpha) {
        if (this._destroyed)
            return false
        a := Integer(Round(_LOH_Num(alpha, this._alpha)))
        if (a < 0)
            a := 0
        if (a > 255)
            a := 255
        this._alpha := a
        if (this._present_mode == "lwa" && this._hwnd) {
            DllCall("SetLayeredWindowAttributes", "Ptr", this._hwnd, "UInt", 0, "UChar", a, "UInt", 2) ; LWA_ALPHA = 2
        } else if (this._present_mode == "ulw" && this._visible && this._hwnd && IsObject(this._dib) && this._dib.hdc && this._dib.w > 0 && this._dib.h > 0) {
            sz := Buffer(8, 0)
            NumPut("Int", this._dib.w, sz, 0)
            NumPut("Int", this._dib.h, sz, 4)
            pt_src := Buffer(8, 0)
            blend := Buffer(4, 0)
            NumPut("UChar", 0, blend, 0)            ; BlendOp = AC_SRC_OVER
            NumPut("UChar", 0, blend, 1)            ; BlendFlags = 0
            NumPut("UChar", this._alpha, blend, 2)  ; SourceConstantAlpha
            NumPut("UChar", 1, blend, 3)            ; AlphaFormat = AC_SRC_ALPHA
            DllCall("UpdateLayeredWindow", "Ptr", this._hwnd, "Ptr", 0, "Ptr", 0, "Ptr", sz.Ptr, "Ptr", this._dib.hdc, "Ptr", pt_src.Ptr, "UInt", 0, "Ptr", blend.Ptr, "UInt", 2)
        }
        return true
    }

    RenderAndPresent(w, h, x, y, draw_fn, text_hint := 5, clear_argb := "") {
        if (this._destroyed || !this._hwnd)
            return false
        wi := Integer(Round(_LOH_Num(w, 0)))
        hi := Integer(Round(_LOH_Num(h, 0)))
        xi := Integer(Round(_LOH_Num(x, 0)))
        yi := Integer(Round(_LOH_Num(y, 0)))
        if (wi <= 0 || hi <= 0)
            return false

        this._dib.Ensure(wi, hi)

        clear := clear_argb
        if (clear == "" && this._present_mode == "ulw")
            clear := 0

        canvas := GdipCanvas(this._dib, clear, text_hint, 4)
        try {
            if IsObject(draw_fn)
                draw_fn.Call(canvas, wi, hi)
        } finally {
            canvas.Dispose()
        }
        this._render_count += 1

        flags := 0x0010 ; SWP_NOACTIVATE
        if (this._visible)
            flags |= 0x0004 ; SWP_NOZORDER
        DllCall("SetWindowPos", "Ptr", this._hwnd, "Ptr", -1, "Int", xi, "Int", yi, "Int", wi, "Int", hi, "UInt", flags)

        if (this._present_mode == "ulw") {
            pt_dst := Buffer(8, 0)
            NumPut("Int", xi, pt_dst, 0)
            NumPut("Int", yi, pt_dst, 4)
            sz := Buffer(8, 0)
            NumPut("Int", wi, sz, 0)
            NumPut("Int", hi, sz, 4)
            pt_src := Buffer(8, 0)
            blend := Buffer(4, 0)
            NumPut("UChar", 0, blend, 0)            ; BlendOp = AC_SRC_OVER
            NumPut("UChar", 0, blend, 1)            ; BlendFlags = 0
            NumPut("UChar", this._alpha, blend, 2)  ; SourceConstantAlpha
            NumPut("UChar", 1, blend, 3)            ; AlphaFormat = AC_SRC_ALPHA
            DllCall("UpdateLayeredWindow", "Ptr", this._hwnd, "Ptr", 0, "Ptr", pt_dst.Ptr, "Ptr", sz.Ptr, "Ptr", this._dib.hdc, "Ptr", pt_src.Ptr, "UInt", 0, "Ptr", blend.Ptr, "UInt", 2)
            if (!this._visible) {
                DllCall("ShowWindow", "Ptr", this._hwnd, "Int", 4) ; SW_SHOWNOACTIVATE
                this._visible := true
            }
        } else {
            if (!this._visible) {
                DllCall("ShowWindow", "Ptr", this._hwnd, "Int", 4) ; SW_SHOWNOACTIVATE
                this._visible := true
            }
            this.BlitSurface()
        }

        this._rect := { x: xi, y: yi, w: wi, h: hi }
        return true
    }

    BlitSurface() {
        if (this._destroyed || !this._hwnd)
            return false
        if (!IsObject(this._dib) || !this._dib.hdc || this._dib.w <= 0 || this._dib.h <= 0)
            return false
        hdc := DllCall("GetDC", "Ptr", this._hwnd, "Ptr")
        if (!hdc)
            return false
        try {
            DllCall("BitBlt", "Ptr", hdc, "Int", 0, "Int", 0, "Int", this._dib.w, "Int", this._dib.h, "Ptr", this._dib.hdc, "Int", 0, "Int", 0, "UInt", 0x00CC0020)
        } finally {
            DllCall("ReleaseDC", "Ptr", this._hwnd, "Ptr", hdc)
        }
        return true
    }

    MoveNoActivate(x, y, w := "", h := "") {
        if (this._destroyed || !this._hwnd)
            return false
        xi := Integer(Round(_LOH_Num(x, 0)))
        yi := Integer(Round(_LOH_Num(y, 0)))
        cur := this.GetRect()
        wi := cur.w
        hi := cur.h
        if !(w == "")
            wi := Integer(Round(_LOH_Num(w, wi)))
        if !(h == "")
            hi := Integer(Round(_LOH_Num(h, hi)))
        flags := 0x0010 ; SWP_NOACTIVATE
        if (this._visible)
            flags |= 0x0004 ; SWP_NOZORDER
        if (wi <= 0 || hi <= 0)
            flags |= 0x0001 ; SWP_NOSIZE
        DllCall("SetWindowPos", "Ptr", this._hwnd, "Ptr", -1, "Int", xi, "Int", yi, "Int", Max(wi, 0), "Int", Max(hi, 0), "UInt", flags)
        if (wi > 0 && hi > 0)
            this._rect := { x: xi, y: yi, w: wi, h: hi }
        else
            this._rect := { x: xi, y: yi, w: cur.w, h: cur.h }
        if (this._present_mode == "lwa" && this._visible)
            this.BlitSurface()
        return true
    }

    Hide() {
        if (this._destroyed)
            return false
        if (this._hwnd)
            DllCall("ShowWindow", "Ptr", this._hwnd, "Int", 0)
        this._visible := false
        if IsObject(this._dib)
            try this._dib.Release()
        return true
    }

    Destroy() {
        if (this._destroyed)
            return false
        this._destroyed := true
        for cb in [this._cb_paint, this._cb_erase, this._cb_mouseact, this._cb_down, this._cb_move, this._cb_leave] {
            if IsObject(cb)
                try cb.Invalidate()
        }
        if IsObject(this._hooks) {
            for msg, cb in this._hooks {
                if IsObject(cb)
                    try cb.Invalidate()
                try OnMessage(msg, cb, 0)
            }
            this._hooks := Map()
        }
        this._cb_paint := ""
        this._cb_erase := ""
        this._cb_mouseact := ""
        this._cb_down := ""
        this._cb_move := ""
        this._cb_leave := ""
        this._on_mouse_down := ""
        this._on_mouse_move := ""
        this._on_mouse_leave := ""
        if (this._hwnd) {
            try DllCall("ShowWindow", "Ptr", this._hwnd, "Int", 0)
        }
        if IsObject(this._gui) {
            try this._gui.Destroy()
        }
        this._gui := ""
        this._hwnd := 0
        this._visible := false
        if IsObject(this._dib) {
            try this._dib.Release()
        }
        this._dib := ""
        if (this._runtime_acquired) {
            this._runtime_acquired := false
            try GdipRuntime.Release()
        }
        return true
    }

    _HookMessage(msg, cb) {
        if !IsObject(this._hooks)
            this._hooks := Map()
        if (this._hooks.Has(msg))
            return
        OnMessage(msg, cb)
        this._hooks[msg] := cb
    }

    _UnhookMessage(msg) {
        if !IsObject(this._hooks)
            return
        if (!this._hooks.Has(msg))
            return
        cb := this._hooks[msg]
        this._hooks.Delete(msg)
        try OnMessage(msg, cb, 0)
    }

    _SetMouseHooks(enable) {
        defs := [
            [0x0021, this._cb_mouseact],
            [0x0201, this._cb_down],
            [0x0200, this._cb_move],
            [0x02A3, this._cb_leave]
        ]
        for d in defs {
            if (enable)
                this._HookMessage(d[1], d[2])
            else
                this._UnhookMessage(d[1])
        }
    }

    _OnPaint(wParam, lParam, msg, hwnd) {
        if (hwnd != this._hwnd)
            return
        if (this._destroyed)
            return
        ps := Buffer(72, 0) ; PAINTSTRUCT x64 = 72 bytes
        hdc := DllCall("BeginPaint", "Ptr", hwnd, "Ptr", ps.Ptr, "Ptr")
        if (hdc) {
            try {
                if (IsObject(this._dib) && this._dib.hdc && this._dib.w > 0 && this._dib.h > 0)
                    DllCall("BitBlt", "Ptr", hdc, "Int", 0, "Int", 0, "Int", this._dib.w, "Int", this._dib.h, "Ptr", this._dib.hdc, "Int", 0, "Int", 0, "UInt", 0x00CC0020)
            } finally {
                DllCall("EndPaint", "Ptr", hwnd, "Ptr", ps.Ptr)
            }
        }
        return 0
    }

    _OnEraseBkgnd(wParam, lParam, msg, hwnd) {
        if (hwnd != this._hwnd)
            return
        if (this._destroyed)
            return
        return 1
    }

    _OnMouseActivate(wParam, lParam, msg, hwnd) {
        if (hwnd != this._hwnd)
            return
        if (this._destroyed)
            return
        return 3 ; MA_NOACTIVATE
    }

    _OnLButtonDown(wParam, lParam, msg, hwnd) {
        if (hwnd != this._hwnd)
            return
        if (this._destroyed)
            return
        if !IsObject(this._on_mouse_down)
            return
        pt := _LOH_ClientXYFromLParam(lParam)
        try this._on_mouse_down.Call(pt.x, pt.y, wParam)
        return 1
    }

    _OnMouseMove(wParam, lParam, msg, hwnd) {
        if (hwnd != this._hwnd)
            return
        if (this._destroyed)
            return
        this._TrackMouseLeave(hwnd)
        if IsObject(this._on_mouse_move) {
            pt := _LOH_ClientXYFromLParam(lParam)
            try this._on_mouse_move.Call(pt.x, pt.y)
        }
        return
    }

    _OnMouseLeave(wParam, lParam, msg, hwnd) {
        if (hwnd != this._hwnd)
            return
        if (this._destroyed)
            return
        if IsObject(this._on_mouse_leave)
            try this._on_mouse_leave.Call()
        return
    }

    _TrackMouseLeave(hwnd) {
        tet := Buffer(24, 0)
        NumPut("UInt", 24, tet, 0)
        NumPut("UInt", 0x00000002, tet, 4) ; TME_LEAVE
        NumPut("Ptr", hwnd, tet, 8)
        DllCall("TrackMouseEvent", "Ptr", tet.Ptr)
    }

    __Delete() {
        try this.Destroy()
    }
}

; ---------------------------------------------------------------------------
; HitRegionRegistry — 命中区域注册表（后添加者优先）
; ---------------------------------------------------------------------------
class HitRegionRegistry {
    _regions := []

    __New() {
        this._regions := []
    }

    Clear() {
        this._regions := []
    }

    Add(region) {
        if !IsObject(region)
            return false
        this._regions.Push(region)
        return true
    }

    Count() => this._regions.Length

    Regions() => this._regions.Clone()

    HitTestClient(px, py) {
        i := this._regions.Length
        while (i >= 1) {
            r := this._regions[i]
            if HitRegionRegistry.IsPointInRect(px, py, r, 0)
                return r
            i--
        }
        return ""
    }

    HitTestScreen(sx, sy, win_rect) {
        if !IsObject(win_rect)
            return ""
        ox := _LOH_Num(_LOH_RectGet(win_rect, "x", 0), 0)
        oy := _LOH_Num(_LOH_RectGet(win_rect, "y", 0), 0)
        return this.HitTestClient(sx - ox, sy - oy)
    }

    static IsPointInRect(px, py, rect, pad := 0) {
        if !IsObject(rect)
            return false
        p := _LOH_Num(pad, 0)
        if (_LOH_RectHasKey(rect, "x") && _LOH_RectHasKey(rect, "y")) {
            x := _LOH_Num(_LOH_RectGet(rect, "x", 0), 0)
            y := _LOH_Num(_LOH_RectGet(rect, "y", 0), 0)
            w := _LOH_Num(_LOH_RectGet(rect, "w", 0), 0)
            h := _LOH_Num(_LOH_RectGet(rect, "h", 0), 0)
            return (px >= x - p && px < x + w + p && py >= y - p && py < y + h + p)
        }
        l := _LOH_Num(_LOH_RectGet(rect, "left", 0), 0)
        t := _LOH_Num(_LOH_RectGet(rect, "top", 0), 0)
        r := _LOH_Num(_LOH_RectGet(rect, "right", 0), 0)
        b := _LOH_Num(_LOH_RectGet(rect, "bottom", 0), 0)
        return (px >= l - p && px < r + p && py >= t - p && py < b + p)
    }
}

; ---------------------------------------------------------------------------
; OverlayClampHelper — 工作区夹取 / 联合包围盒 / 命中辅助
; ---------------------------------------------------------------------------
class OverlayClampHelper {
    static ClampRectToWorkArea(x, y, w, h, work_area, margin := 0) {
        xi := Integer(Round(_LOH_Num(x, 0)))
        yi := Integer(Round(_LOH_Num(y, 0)))
        wi := Max(1, Integer(Round(_LOH_Num(w, 1))))
        hi := Max(1, Integer(Round(_LOH_Num(h, 1))))
        m := Integer(Round(_LOH_Num(margin, 0)))
        if !IsObject(work_area)
            return { x: xi, y: yi, w: wi, h: hi }

        left := _LOH_Num(_LOH_RectGet(work_area, "left", 0), 0) + m
        top := _LOH_Num(_LOH_RectGet(work_area, "top", 0), 0) + m
        right := _LOH_Num(_LOH_RectGet(work_area, "right", A_ScreenWidth), A_ScreenWidth) - m
        bottom := _LOH_Num(_LOH_RectGet(work_area, "bottom", A_ScreenHeight), A_ScreenHeight) - m

        max_x := Max(left, right - wi)
        max_y := Max(top, bottom - hi)
        cx := Max(left, Min(xi, max_x))
        cy := Max(top, Min(yi, max_y))
        return { x: Integer(Round(cx)), y: Integer(Round(cy)), w: wi, h: hi }
    }

    static ComputeUnionBounds(rects) {
        left := 0
        top := 0
        right := 0
        bottom := 0
        valid := false
        if (rects is Array) {
            for r in rects {
                if !IsObject(r)
                    continue
                b := _LOH_RectToLTRB(r)
                if (!valid) {
                    left := b.left
                    top := b.top
                    right := b.right
                    bottom := b.bottom
                    valid := true
                } else {
                    if (b.left < left)
                        left := b.left
                    if (b.top < top)
                        top := b.top
                    if (b.right > right)
                        right := b.right
                    if (b.bottom > bottom)
                        bottom := b.bottom
                }
            }
        }
        return { left: left, top: top, right: right, bottom: bottom, valid: valid }
    }

    static ContainsPoint(bounds, sx, sy, pad := 0) {
        if !IsObject(bounds)
            return false
        if (_LOH_RectHasKey(bounds, "valid")) {
            if (!_LOH_RectGet(bounds, "valid", true))
                return false
        }
        l := _LOH_Num(_LOH_RectGet(bounds, "left", 0), 0)
        t := _LOH_Num(_LOH_RectGet(bounds, "top", 0), 0)
        r := _LOH_Num(_LOH_RectGet(bounds, "right", 0), 0)
        b := _LOH_Num(_LOH_RectGet(bounds, "bottom", 0), 0)
        p := _LOH_Num(pad, 0)
        return (sx >= l - p && sx <= r + p && sy >= t - p && sy <= b + p)
    }
}

; ---------------------------------------------------------------------------
; GdipCanvas 静态同名入口（通过 DefineProp 挂到类对象，不污染实例原型）
; ---------------------------------------------------------------------------
GdipCanvas.DefineProp("FillRect", { Call: _LOH_StaticFillRect })
GdipCanvas.DefineProp("FillRectGradient", { Call: _LOH_StaticFillRectGradient })
GdipCanvas.DefineProp("CreateRoundRectPath", { Call: _LOH_StaticCreateRoundRectPath })
GdipCanvas.DefineProp("FillRoundRect", { Call: _LOH_StaticFillRoundRect })
GdipCanvas.DefineProp("FillRoundRectGradient", { Call: _LOH_StaticFillRoundRectGradient })
GdipCanvas.DefineProp("StrokeRoundRect", { Call: _LOH_StaticStrokeRoundRect })
GdipCanvas.DefineProp("FillEllipse", { Call: _LOH_StaticFillEllipse })
GdipCanvas.DefineProp("DrawEllipse", { Call: _LOH_StaticDrawEllipse })
GdipCanvas.DefineProp("DrawLine", { Call: _LOH_StaticDrawLine })
GdipCanvas.DefineProp("DrawArc", { Call: _LOH_StaticDrawArc })
GdipCanvas.DefineProp("DrawText", { Call: _LOH_StaticDrawText })
GdipCanvas.DefineProp("MeasureText", { Call: _LOH_StaticMeasureText })

; ---------------------------------------------------------------------------
; 内部辅助函数
; ---------------------------------------------------------------------------
_LOH_OptGet(opts, key, default := "") {
    if !IsObject(opts)
        return default
    if (opts is Map)
        return opts.Has(key) ? opts[key] : default
    if opts.HasProp(key)
        return opts.%key%
    return default
}

_LOH_CbOrEmpty(v) {
    if IsObject(v)
        return v
    return ""
}

_LOH_Num(v, default := 0) {
    t := Type(v)
    if (t == "Integer" || t == "Float")
        return v + 0
    if (t == "String") {
        s := Trim(v)
        if (s == "")
            return default
        try {
            return s + 0
        } catch as e {
            return default
        }
    }
    return default
}

_LOH_RectHasKey(rect, key) {
    if !IsObject(rect)
        return false
    if (rect is Map)
        return rect.Has(key)
    return rect.HasProp(key)
}

_LOH_RectGet(rect, key, default := 0) {
    if !IsObject(rect)
        return default
    if (rect is Map)
        return rect.Has(key) ? rect[key] : default
    if rect.HasProp(key)
        return rect.%key%
    return default
}

_LOH_RectToLTRB(r) {
    if (_LOH_RectHasKey(r, "left") || _LOH_RectHasKey(r, "right")) {
        return {
            left: _LOH_Num(_LOH_RectGet(r, "left", 0), 0),
            top: _LOH_Num(_LOH_RectGet(r, "top", 0), 0),
            right: _LOH_Num(_LOH_RectGet(r, "right", 0), 0),
            bottom: _LOH_Num(_LOH_RectGet(r, "bottom", 0), 0)
        }
    }
    x := _LOH_Num(_LOH_RectGet(r, "x", 0), 0)
    y := _LOH_Num(_LOH_RectGet(r, "y", 0), 0)
    w := _LOH_Num(_LOH_RectGet(r, "w", 0), 0)
    h := _LOH_Num(_LOH_RectGet(r, "h", 0), 0)
    return { left: x, top: y, right: x + w, bottom: y + h }
}

_LOH_ClientXYFromLParam(lParam) {
    v := Integer(lParam)
    x := v & 0xFFFF
    y := (v >> 16) & 0xFFFF
    if (x >= 0x8000)
        x -= 0x10000
    if (y >= 0x8000)
        y -= 0x10000
    return { x: x, y: y }
}

_LOH_CreatePen(argb, pen_w) {
    pen := 0
    status := DllCall("gdiplus\GdipCreatePen1", "UInt", Integer(argb), "Float", pen_w, "Int", 2, "Ptr*", &pen)
    if (status != 0 || !pen)
        return 0
    return pen
}

_LOH_CreateGradientBrush(x, y, w, h, argb1, argb2, mode) {
    rect := Buffer(16, 0)
    NumPut("Float", x, rect, 0)
    NumPut("Float", y, rect, 4)
    NumPut("Float", w, rect, 8)
    NumPut("Float", h, rect, 12)
    brush := 0
    status := DllCall("gdiplus\GdipCreateLineBrushFromRect", "Ptr", rect.Ptr, "UInt", Integer(argb1), "UInt", Integer(argb2), "Int", Integer(mode), "Int", 3, "Ptr*", &brush)
    if (status != 0 || !brush)
        return 0
    return brush
}

_LOH_FillRect(gfx, x, y, w, h, argb, cache) {
    if (!gfx || !(w > 0) || !(h > 0))
        return
    if IsObject(cache) {
        brush := cache.GetSolidBrush(argb)
        DllCall("gdiplus\GdipFillRectangle", "Ptr", gfx, "Ptr", brush, "Float", x, "Float", y, "Float", w, "Float", h)
        return
    }
    brush := 0
    status := DllCall("gdiplus\GdipCreateSolidFill", "UInt", Integer(argb), "Ptr*", &brush)
    if (status != 0 || !brush)
        return
    DllCall("gdiplus\GdipFillRectangle", "Ptr", gfx, "Ptr", brush, "Float", x, "Float", y, "Float", w, "Float", h)
    DllCall("gdiplus\GdipDeleteBrush", "Ptr", brush)
}

_LOH_FillRectGradient(gfx, x, y, w, h, argb1, argb2, mode, cache) {
    if (!gfx || !(w > 0) || !(h > 0))
        return
    brush := 0
    temp := false
    if IsObject(cache) {
        brush := cache.GetGradientBrush(x, y, w, h, argb1, argb2, mode)
    } else {
        brush := _LOH_CreateGradientBrush(x, y, w, h, argb1, argb2, mode)
        temp := (brush != 0)
    }
    if (brush) {
        DllCall("gdiplus\GdipFillRectangle", "Ptr", gfx, "Ptr", brush, "Float", x, "Float", y, "Float", w, "Float", h)
        if (temp)
            DllCall("gdiplus\GdipDeleteBrush", "Ptr", brush)
    } else {
        _LOH_FillRect(gfx, x, y, w, h, argb1, cache)
    }
}

_LOH_CreateRoundRectPath(x, y, w, h, radius) {
    path := 0
    status := DllCall("gdiplus\GdipCreatePath", "Int", 0, "Ptr*", &path)
    if (status != 0 || !path)
        return 0
    if (w <= 0 || h <= 0)
        return path
    r := Min(radius, Min(w, h) / 2)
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

_LOH_FillPathSolid(gfx, path, argb, cache) {
    if IsObject(cache) {
        DllCall("gdiplus\GdipFillPath", "Ptr", gfx, "Ptr", cache.GetSolidBrush(argb), "Ptr", path)
        return
    }
    brush := 0
    status := DllCall("gdiplus\GdipCreateSolidFill", "UInt", Integer(argb), "Ptr*", &brush)
    if (status != 0 || !brush)
        return
    DllCall("gdiplus\GdipFillPath", "Ptr", gfx, "Ptr", brush, "Ptr", path)
    DllCall("gdiplus\GdipDeleteBrush", "Ptr", brush)
}

_LOH_FillPathGradient(gfx, path, x, y, w, h, argb1, argb2, mode, cache) {
    brush := 0
    temp := false
    if IsObject(cache) {
        brush := cache.GetGradientBrush(x, y, w, h, argb1, argb2, mode)
    } else {
        brush := _LOH_CreateGradientBrush(x, y, w, h, argb1, argb2, mode)
        temp := (brush != 0)
    }
    if (brush) {
        DllCall("gdiplus\GdipFillPath", "Ptr", gfx, "Ptr", brush, "Ptr", path)
        if (temp)
            DllCall("gdiplus\GdipDeleteBrush", "Ptr", brush)
    } else {
        _LOH_FillPathSolid(gfx, path, argb1, cache)
    }
}

_LOH_FillRoundRect(gfx, x, y, w, h, radius, argb, cache) {
    if (!gfx || !(w > 0) || !(h > 0))
        return
    path := _LOH_CreateRoundRectPath(x, y, w, h, radius)
    if (!path)
        return
    try {
        _LOH_FillPathSolid(gfx, path, argb, cache)
    } finally {
        DllCall("gdiplus\GdipDeletePath", "Ptr", path)
    }
}

_LOH_FillRoundRectGradient(gfx, x, y, w, h, radius, argb1, argb2, mode, cache) {
    if (!gfx || !(w > 0) || !(h > 0))
        return
    path := _LOH_CreateRoundRectPath(x, y, w, h, radius)
    if (!path)
        return
    try {
        _LOH_FillPathGradient(gfx, path, x, y, w, h, argb1, argb2, mode, cache)
    } finally {
        DllCall("gdiplus\GdipDeletePath", "Ptr", path)
    }
}

_LOH_StrokeRoundRect(gfx, x, y, w, h, radius, argb, pen_w) {
    if (!gfx || !(w > 0) || !(h > 0))
        return
    path := _LOH_CreateRoundRectPath(x, y, w, h, radius)
    if (!path)
        return
    pen := 0
    try {
        pen := _LOH_CreatePen(argb, pen_w)
        if (pen)
            DllCall("gdiplus\GdipDrawPath", "Ptr", gfx, "Ptr", pen, "Ptr", path)
    } finally {
        if (pen)
            DllCall("gdiplus\GdipDeletePen", "Ptr", pen)
        DllCall("gdiplus\GdipDeletePath", "Ptr", path)
    }
}

_LOH_FillEllipse(gfx, x, y, w, h, argb, cache) {
    if (!gfx || !(w > 0) || !(h > 0))
        return
    if IsObject(cache) {
        DllCall("gdiplus\GdipFillEllipse", "Ptr", gfx, "Ptr", cache.GetSolidBrush(argb), "Float", x, "Float", y, "Float", w, "Float", h)
        return
    }
    brush := 0
    status := DllCall("gdiplus\GdipCreateSolidFill", "UInt", Integer(argb), "Ptr*", &brush)
    if (status != 0 || !brush)
        return
    DllCall("gdiplus\GdipFillEllipse", "Ptr", gfx, "Ptr", brush, "Float", x, "Float", y, "Float", w, "Float", h)
    DllCall("gdiplus\GdipDeleteBrush", "Ptr", brush)
}

_LOH_DrawEllipse(gfx, x, y, w, h, argb, pen_w) {
    if (!gfx || !(w > 0) || !(h > 0))
        return
    pen := _LOH_CreatePen(argb, pen_w)
    if (!pen)
        return
    DllCall("gdiplus\GdipDrawEllipse", "Ptr", gfx, "Ptr", pen, "Float", x, "Float", y, "Float", w, "Float", h)
    DllCall("gdiplus\GdipDeletePen", "Ptr", pen)
}

_LOH_DrawLine(gfx, x1, y1, x2, y2, argb, pen_w) {
    if (!gfx)
        return
    pen := _LOH_CreatePen(argb, pen_w)
    if (!pen)
        return
    DllCall("gdiplus\GdipDrawLine", "Ptr", gfx, "Ptr", pen, "Float", x1, "Float", y1, "Float", x2, "Float", y2)
    DllCall("gdiplus\GdipDeletePen", "Ptr", pen)
}

_LOH_DrawArc(gfx, x, y, w, h, start_angle, sweep_angle, argb, pen_w) {
    if (!gfx)
        return
    pen := _LOH_CreatePen(argb, pen_w)
    if (!pen)
        return
    DllCall("gdiplus\GdipDrawArc", "Ptr", gfx, "Ptr", pen, "Float", x, "Float", y, "Float", w, "Float", h, "Float", start_angle, "Float", sweep_angle)
    DllCall("gdiplus\GdipDeletePen", "Ptr", pen)
}

_LOH_DrawText(gfx, text, font, x, y, w, h, argb, fmt, cache) {
    if (!gfx || !font)
        return
    s := String(text)
    if (s == "")
        return
    rect := Buffer(16, 0)
    NumPut("Float", x, rect, 0)
    NumPut("Float", y, rect, 4)
    NumPut("Float", w, rect, 8)
    NumPut("Float", h, rect, 12)

    fmt_ptr := fmt
    temp_fmt := false
    if (!fmt_ptr) {
        f := 0
        st := DllCall("gdiplus\GdipCreateStringFormat", "Int", 0, "Int", 0, "Ptr*", &f)
        if (st == 0 && f) {
            fmt_ptr := f
            temp_fmt := true
        }
    }

    try {
        if IsObject(cache) {
            brush := cache.GetSolidBrush(argb)
            DllCall("gdiplus\GdipDrawString", "Ptr", gfx, "Str", s, "Int", -1, "Ptr", font, "Ptr", rect.Ptr, "Ptr", fmt_ptr, "Ptr", brush)
        } else {
            brush := 0
            st := DllCall("gdiplus\GdipCreateSolidFill", "UInt", Integer(argb), "Ptr*", &brush)
            if (st == 0 && brush) {
                DllCall("gdiplus\GdipDrawString", "Ptr", gfx, "Str", s, "Int", -1, "Ptr", font, "Ptr", rect.Ptr, "Ptr", fmt_ptr, "Ptr", brush)
                DllCall("gdiplus\GdipDeleteBrush", "Ptr", brush)
            }
        }
    } finally {
        if (temp_fmt)
            DllCall("gdiplus\GdipDeleteStringFormat", "Ptr", fmt_ptr)
    }
}

_LOH_MeasureText(gfx, text, font, max_w, max_h, fmt) {
    if (!gfx || !font)
        return { w: 0, h: 0 }
    s := String(text)
    if (s == "")
        return { w: 0, h: 0 }
    layout := Buffer(16, 0)
    NumPut("Float", 0, layout, 0)
    NumPut("Float", 0, layout, 4)
    NumPut("Float", max_w, layout, 8)
    NumPut("Float", max_h, layout, 12)
    bounds := Buffer(16, 0)
    cp := 0
    lf := 0

    fmt_ptr := fmt
    temp_fmt := false
    if (!fmt_ptr) {
        f := 0
        st := DllCall("gdiplus\GdipCreateStringFormat", "Int", 0, "Int", 0, "Ptr*", &f)
        if (st == 0 && f) {
            fmt_ptr := f
            temp_fmt := true
        }
    }

    try {
        DllCall("gdiplus\GdipMeasureString", "Ptr", gfx, "Str", s, "Int", -1, "Ptr", font, "Ptr", layout.Ptr, "Ptr", fmt_ptr, "Ptr", bounds.Ptr, "Int*", &cp, "Int*", &lf)
        return { w: NumGet(bounds, 8, "Float"), h: NumGet(bounds, 12, "Float") }
    } finally {
        if (temp_fmt)
            DllCall("gdiplus\GdipDeleteStringFormat", "Ptr", fmt_ptr)
    }
}

; ---------------------------------------------------------------------------
; 静态转发桩（首个参数 cls 为类对象自身，随后 gfx + 实例参数）
; ---------------------------------------------------------------------------
_LOH_StaticFillRect(cls, gfx, x, y, w, h, argb, cache := "") {
    _LOH_FillRect(gfx, x, y, w, h, argb, cache)
}

_LOH_StaticFillRectGradient(cls, gfx, x, y, w, h, argb1, argb2, mode := 1, cache := "") {
    _LOH_FillRectGradient(gfx, x, y, w, h, argb1, argb2, mode, cache)
}

_LOH_StaticCreateRoundRectPath(cls, x, y, w, h, radius) {
    return _LOH_CreateRoundRectPath(x, y, w, h, radius)
}

_LOH_StaticFillRoundRect(cls, gfx, x, y, w, h, radius, argb, cache := "") {
    _LOH_FillRoundRect(gfx, x, y, w, h, radius, argb, cache)
}

_LOH_StaticFillRoundRectGradient(cls, gfx, x, y, w, h, radius, argb1, argb2, mode := 1, cache := "") {
    _LOH_FillRoundRectGradient(gfx, x, y, w, h, radius, argb1, argb2, mode, cache)
}

_LOH_StaticStrokeRoundRect(cls, gfx, x, y, w, h, radius, argb, pen_w := 1.0) {
    _LOH_StrokeRoundRect(gfx, x, y, w, h, radius, argb, pen_w)
}

_LOH_StaticFillEllipse(cls, gfx, x, y, w, h, argb, cache := "") {
    _LOH_FillEllipse(gfx, x, y, w, h, argb, cache)
}

_LOH_StaticDrawEllipse(cls, gfx, x, y, w, h, argb, pen_w := 1.0) {
    _LOH_DrawEllipse(gfx, x, y, w, h, argb, pen_w)
}

_LOH_StaticDrawLine(cls, gfx, x1, y1, x2, y2, argb, pen_w := 1.0) {
    _LOH_DrawLine(gfx, x1, y1, x2, y2, argb, pen_w)
}

_LOH_StaticDrawArc(cls, gfx, x, y, w, h, start_angle, sweep_angle, argb, pen_w := 1.0) {
    _LOH_DrawArc(gfx, x, y, w, h, start_angle, sweep_angle, argb, pen_w)
}

_LOH_StaticDrawText(cls, gfx, text, font, x, y, w, h, argb, fmt, cache := "") {
    _LOH_DrawText(gfx, text, font, x, y, w, h, argb, fmt, cache)
}

_LOH_StaticMeasureText(cls, gfx, text, font, max_w := 10000, max_h := 1000, fmt := 0) {
    return _LOH_MeasureText(gfx, text, font, max_w, max_h, fmt)
}
