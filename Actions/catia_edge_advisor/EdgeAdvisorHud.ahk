#Requires AutoHotkey v2.0
#Include "..\..\Lib\HUD\DpiMonitorHelper.ahk"
#Include "..\..\Lib\HUD\GdipLayeredRenderer.ahk"

; 备用宿主：当 _HudLayeredHost 不可用时使用（绝不裸调 Gui(）
class _AdvisorLayeredHost extends Gui {
    __New(options := "") {
        super.__New(options)
    }
}

; CATIA 选边智能推荐一级浮窗 + 二级相似边菜单
; 全程 WS_EX_LAYERED + WS_EX_NOACTIVATE + SWP_NOACTIVATE + SW_SHOWNOACTIVATE，零焦点抢占
class EdgeAdvisorHud {
    static DEFAULT_GRAPHIC_DIR := "C:\Program Files\Dassault Systemes\B27\win_b64\resources\graphic"
    static MAIN_H := 38.0
    static SUB_W := 268.0

    __New(callbacks := "", cfg := "") {
        this._callbacks := callbacks
        this._destroyed := false
        this._released := false
        this._runtime_acquired := false
        this._visible := false
        this._main_shown := false
        this._submenu_visible := false
        this._submenu_shown := false
        this._submenu_pinned := false
        this._sub_hide_pending := false
        this._sub_hide_timer_fn := ObjBindMethod(this, "_OnSubHideTimer")
        this._similar_btn_rect := { x: 0, y: 0, w: 0, h: 0 }
        this._mode := "single_edge"
        this._scope := "body"
        this._is_line := true
        this._status_text := ""
        this._angle_tol_deg := 5.0
        this._len_tol_mm := 0.1
        this._filter_tangent := true
        this._edit_popup := ""
        this._edit_edit := ""
        this._edit_ctrl := 0
        this._edit_field := ""
        this._graphic_dir := EdgeAdvisorHud.DEFAULT_GRAPHIC_DIR
        if IsObject(cfg) {
            gd := this._CfgVal(cfg, "b27_graphic_dir", EdgeAdvisorHud.DEFAULT_GRAPHIC_DIR)
            if (Trim(String(gd)) != "")
                this._graphic_dir := String(gd)
            a := this._CfgVal(cfg, "angle_tol_deg", 5.0)
            if IsNumber(a)
                this._angle_tol_deg := a + 0.0
            l := this._CfgVal(cfg, "len_tol_mm", 0.1)
            if IsNumber(l)
                this._len_tol_mm := l + 0.0
            ft := this._CfgVal(cfg, "filter_tangent", true)
            this._filter_tangent := ft ? true : false
        } else if (!IsObject(cfg) && Trim(String(cfg)) != "") {
            this._graphic_dir := Trim(String(cfg))
        }

        this._icon_cache := Map()
        this._main_hover := ""
        this._sub_hover := ""
        this._main_hits := []
        this._sub_hits := []
        this._main_rect := { x: 0, y: 0, w: 0, h: 0, scale: 1.0 }
        this._sub_rect := { x: 0, y: 0, w: 0, h: 0, scale: 1.0 }
        this._anchor := { x: 0, y: 0 }
        this._work_area := ""
        this._scale := 1.0

        this._font_scale := -1.0
        this._font_family := 0
        this._font_text := 0
        this._font_bold := 0
        this._font_small := 0
        this._fmt_near := 0
        this._fmt_center := 0
        this._fmt_far := 0

        this._main_gui := ""
        this._sub_gui := ""
        this._main_hwnd := 0
        this._sub_hwnd := 0
        this._dib_main := this._NewDibSlot()
        this._dib_sub := this._NewDibSlot()

        this._cb_down := ObjBindMethod(this, "_OnLButtonDown")
        this._cb_move := ObjBindMethod(this, "_OnMouseMove")
        this._cb_leave := ObjBindMethod(this, "_OnMouseLeave")
        this._cb_edit_key := ObjBindMethod(this, "_OnEditKeyDown")
        this._cb_edit_blur := ObjBindMethod(this, "_OnEditBlur")

        _GdipRuntime.Acquire()
        this._runtime_acquired := true
        try {
            this._InitFormats()
            this._CreateHosts()
        } catch as e {
            this._ReleaseAll()
            throw Error("EdgeAdvisorHud 初始化失败: " . e.Message)
        }
    }

    __Delete() {
        try this._ReleaseAll()
    }

    ; ---------------- 生命周期与公开接口 ----------------

    Show(anchor_x, anchor_y, view_state := "") {
        if (this._destroyed)
            return false
        x := Integer(Round(anchor_x))
        y := Integer(Round(anchor_y))
        this._anchor := { x: x, y: y }

        if IsObject(view_state)
            this._ApplyViewState(view_state)

        wa := ""
        if IsObject(view_state)
            wa := this._StateVal(view_state, "work_area", "")
        if !IsObject(wa)
            wa := DpiMonitorHelper.GetWorkAreaAtPoint(x, y)
        this._work_area := wa

        main_w := this._MainLogicalWidth()
        rect := DpiMonitorHelper.ComputeHudRect(x, y, main_w, EdgeAdvisorHud.MAIN_H, 14, 20, wa)
        this._main_rect := rect
        this._scale := (rect.scale > 0) ? rect.scale : 1.0

        this._RenderMain(rect.w, rect.h, this._scale)
        this._PresentLayered(this._main_hwnd, this._dib_main, rect.x, rect.y, rect.w, rect.h, this._main_shown)
        this._main_shown := true
        this._visible := true

        if (this._submenu_visible) {
            this._ShowSubmenuAtCurrent()
        } else {
            this._HideSubWindowOnly()
        }
        return true
    }

    Hide() {
        if (this._destroyed)
            return
        this._CancelSubHide()
        this._CloseEditPopup()
        if (this._main_hwnd)
            try DllCall("ShowWindow", "Ptr", this._main_hwnd, "Int", 0)
        if (this._sub_hwnd)
            try DllCall("ShowWindow", "Ptr", this._sub_hwnd, "Int", 0)
        this._visible := false
        this._main_shown := false
        this._submenu_shown := false
        this._submenu_visible := false
        this._submenu_pinned := false
        this._main_hover := ""
        this._sub_hover := ""
    }

    IsSubmenuPinned() {
        return (this._submenu_shown && this._submenu_pinned) ? true : false
    }

    _ScheduleSubHide(delay_ms := 350) {
        if (this._destroyed || this._submenu_pinned || !this._submenu_shown)
            return
        this._sub_hide_pending := true
        try SetTimer(this._sub_hide_timer_fn, -Max(100, delay_ms))
    }

    _CancelSubHide() {
        this._sub_hide_pending := false
        try SetTimer(this._sub_hide_timer_fn, 0)
    }

    _OnSubHideTimer() {
        this._sub_hide_pending := false
        if (this._destroyed || this._submenu_pinned || !this._visible || !this._submenu_shown)
            return
        pt := this._CursorPos()
        pad := Round(10 * ((this._scale > 0) ? this._scale : 1.0))
        if (this._IsPointInSubmenuZone(pt.x, pt.y, pad))
            return
        this.SetSubmenuVisible(false)
    }

    IsVisible() {
        return this._visible ? true : false
    }

    IsSubmenuVisible() {
        return this._submenu_shown ? true : false
    }

    IsEditPopupActive() {
        return IsObject(this._edit_popup) ? true : false
    }

    IsSubmenuHovered() {
        if (!this._visible || !this._submenu_shown)
            return false
        pt := this._CursorPos()
        pad := Round(8 * ((this._scale > 0) ? this._scale : 1.0))
        return this._IsPointInSubmenuZone(pt.x, pt.y, pad) || (this._sub_hover != "")
    }

    _IsPointInSubmenuZone(sx, sy, pad := 0) {
        if (!this._visible || !this._submenu_shown)
            return false
        sr := this._sub_rect
        if this._IsScreenPointInRectPad(sx, sy, sr, pad)
            return true
        if (this._similar_btn_rect.w > 0) {
            mr := this._main_rect
            sbr := this._similar_btn_rect
            sim_screen := { x: mr.x + sbr.x, y: mr.y + sbr.y, w: sbr.w, h: sbr.h }
            if this._IsScreenPointInRectPad(sx, sy, sim_screen, pad)
                return true
            below := (sr.y >= sim_screen.y + sim_screen.h - pad)
            above := (sr.y + sr.h <= sim_screen.y + pad)
            if (below || above) {
                inter_lo := Max(sim_screen.x, sr.x)
                inter_hi := Min(sim_screen.x + sim_screen.w, sr.x + sr.w)
                if (inter_hi >= inter_lo) {
                    x_lo := inter_lo - pad
                    x_hi := inter_hi + pad
                    if (below) {
                        y_lo := sim_screen.y + sim_screen.h - pad
                        y_hi := sr.y + pad
                    } else {
                        y_lo := sr.y + sr.h - pad
                        y_hi := sim_screen.y + pad
                    }
                    if (sx >= x_lo && sx <= x_hi && sy >= y_lo && sy <= y_hi)
                        return true
                }
            }
        }
        return false
    }

    IsPointInside(screen_x, screen_y) {
        if (!this._visible)
            return false
        if this._IsScreenPointInRect(screen_x, screen_y, this._main_rect)
            return true
        if (this._submenu_shown && this._IsScreenPointInRect(screen_x, screen_y, this._sub_rect))
            return true
        return false
    }

    GetAnchorScreenPos() {
        return {
            x: this._anchor.x,
            y: this._anchor.y,
            main_x: this._main_rect.x,
            main_y: this._main_rect.y,
            main_w: this._main_rect.w,
            main_h: this._main_rect.h,
            sub_x: this._sub_rect.x,
            sub_y: this._sub_rect.y,
            sub_w: this._sub_rect.w,
            sub_h: this._sub_rect.h
        }
    }

    SetStatus(text) {
        this._status_text := String(text)
        if (this._visible && this._submenu_shown)
            this._RedrawSubOnly()
    }

    SetParams(angle_deg, len_mm, filter_tangent) {
        if IsNumber(angle_deg)
            this._angle_tol_deg := angle_deg + 0.0
        if IsNumber(len_mm)
            this._len_tol_mm := len_mm + 0.0
        this._filter_tangent := filter_tangent ? true : false
        if (this._visible && this._submenu_shown)
            this._RedrawSubOnly()
    }

    SetScope(scope) {
        s := StrLower(Trim(String(scope)))
        this._scope := (s == "part_visible") ? "part_visible" : "body"
        if (this._visible && this._submenu_shown)
            this._RedrawSubOnly()
    }

    SetMode(mode) {
        this._mode := this._NormalizeMode(mode)
        if (this._visible) {
            ; 模式变化会改变一级条宽度，按当前锚点重排
            wa := this._work_area
            if !IsObject(wa)
                wa := DpiMonitorHelper.GetWorkAreaAtPoint(this._anchor.x, this._anchor.y)
            rect := DpiMonitorHelper.ComputeHudRect(this._anchor.x, this._anchor.y, this._MainLogicalWidth(), EdgeAdvisorHud.MAIN_H, 14, 20, wa)
            this._main_rect := rect
            this._scale := (rect.scale > 0) ? rect.scale : 1.0
            this._RenderMain(rect.w, rect.h, this._scale)
            this._PresentLayered(this._main_hwnd, this._dib_main, rect.x, rect.y, rect.w, rect.h, this._main_shown)
            if (this._submenu_visible)
                this._ShowSubmenuAtCurrent()
        }
    }

    SetGraphicDir(dir) {
        d := Trim(String(dir))
        if (d == "")
            return
        if (d == this._graphic_dir)
            return
        this._graphic_dir := d
        this._ReleaseIconCache()
        if (this._visible) {
            this._RedrawMainOnly()
            if (this._submenu_shown)
                this._RedrawSubOnly()
        }
    }

    SetSubmenuVisible(flag) {
        if (this._destroyed)
            return
        show := flag ? true : false
        this._submenu_visible := show
        if (!show) {
            this._CancelSubHide()
            this._CloseEditPopup()
            this._sub_hover := ""
            this._HideSubWindowOnly()
            return
        }
        if (this._visible)
            this._ShowSubmenuAtCurrent()
    }

    UnpinAndHideSubmenu() {
        if (this._destroyed)
            return
        this._CancelSubHide()
        this._submenu_pinned := false
        this.SetSubmenuVisible(false)
    }

    Destroy() {
        this._destroyed := true
        this._ReleaseAll()
    }

    ; ---------------- 内部状态解析 ----------------

    _ApplyViewState(view_state) {
        mode := this._StateVal(view_state, "mode", "")
        if (mode == "")
            mode := this._StateVal(view_state, "selection_mode", "")
        if (mode == "")
            mode := this._StateVal(view_state, "mode_filter", "")
        if (mode != "")
            this._mode := this._NormalizeMode(mode)

        scope := this._StateVal(view_state, "scope", "")
        if (scope == "")
            scope := this._StateVal(view_state, "match_scope", "")
        if (scope != "") {
            s := StrLower(Trim(String(scope)))
            this._scope := (s == "part_visible") ? "part_visible" : "body"
        }

        if this._HasStateKey(view_state, "is_line") {
            v := this._StateVal(view_state, "is_line", true)
            this._is_line := v ? true : false
        }

        st := this._StateVal(view_state, "status", "")
        if (st == "")
            st := this._StateVal(view_state, "status_text", "")
        if (st != "")
            this._status_text := String(st)

        if this._HasStateKey(view_state, "submenu_visible") {
            v := this._StateVal(view_state, "submenu_visible", false)
            this._submenu_visible := v ? true : false
        }
    }

    _NormalizeMode(mode) {
        m := StrLower(Trim(String(mode)))
        if (m == "multi_edge" || m == "multi")
            return "multi_edge"
        if (m == "dialog_edge" || m == "dialog")
            return "dialog_edge"
        return "single_edge"
    }

    _CfgVal(cfg, key, default := "") {
        if !IsObject(cfg)
            return default
        if (cfg is Map)
            return cfg.Has(key) ? cfg[key] : default
        if cfg.HasProp(key)
            return cfg.%key%
        return default
    }

    _StateVal(state, key, default := "") {
        if !IsObject(state)
            return default
        if (state is Map)
            return state.Has(key) ? state[key] : default
        if state.HasProp(key)
            return state.%key%
        return default
    }

    _HasStateKey(state, key) {
        if !IsObject(state)
            return false
        if (state is Map)
            return state.Has(key)
        return state.HasProp(key)
    }

    ; ---------------- 布局数据 ----------------

    _VisibleButtons() {
        all := [
            { id: "fillet", label: "倒圆角", icon: "icons/normal/I_FilletEdge.bmp", fallback: "fillet", w: 86.0 },
            { id: "chamfer", label: "斜角", icon: "icons/normal/I_Chamfer.bmp", fallback: "chamfer", w: 78.0 },
            { id: "similar", label: "相似边 ▸", icon: "icons/normal/I_Select.bmp", fallback: "similar", w: 98.0 },
            { id: "config", label: "", icon: "icons/normal/I_Properties.bmp", fallback: "config", w: 36.0 }
        ]
        out := []
        for btn in all {
            if (this._mode == "multi_edge") {
                if (btn.id != "fillet" && btn.id != "chamfer" && btn.id != "config")
                    continue
            } else if (this._mode == "dialog_edge") {
                if (btn.id != "similar" && btn.id != "config")
                    continue
            }
            out.Push(btn)
        }
        return out
    }

    _MainLogicalWidth() {
        btns := this._VisibleButtons()
        w := 7.0 * 2
        for idx, btn in btns {
            if (idx > 1)
                w += 4.0
            w += btn.w
        }
        return w
    }

    _SubmenuItems() {
        if (this._is_line) {
            return [
                { id: "parallel_same_len", label: "a. 同向同长", icon: "icons/normal/I_Parallel.bmp", fallback: "parallel_same_len" },
                { id: "parallel_sharp", label: "b. 同向任意长", icon: "icons/normal/I_QsrSharpEdges.bmp", fallback: "parallel_sharp" },
                { id: "draft_angle", label: "c. 同长近平行", icon: "icons/normal/I_DesPropagation.bmp", fallback: "draft_angle" },
                { id: "dir_and_len", label: "d. 方向 + 长度阈值", icon: "icons/normal/I_Parallel.bmp", fallback: "dir_and_len" },
                { id: "loop", label: "e1. Loop 首尾串接 (>90°)", icon: "icons/normal/I_Loop.bmp", fallback: "loop" },
                { id: "ring", label: "e2. Ring 对边环形", icon: "icons/normal/I_DesPrim2D_Ring.bmp", fallback: "ring" }
            ]
        }
        return [
            { id: "curve_same_radius", label: "同半径", icon: "icons/normal/I_CCVFilletRadius.bmp", fallback: "curve_same_radius" },
            { id: "curve_same_radius_axis", label: "同半径 + 同轴", icon: "icons/normal/I_CCVFilletRadius.bmp", fallback: "curve_same_radius_axis" },
            { id: "curve_same_len", label: "同长度", icon: "icons/normal/I_DesPropagation.bmp", fallback: "curve_same_len" },
            { id: "curve_loop", label: "Loop 顺接", icon: "icons/normal/I_Loop.bmp", fallback: "curve_loop" }
        ]
    }

    _SubLayout() {
        items := this._SubmenuItems()
        n := items.Length
        param_y := 58.0
        param_h := 22.0
        rows_y := 86.0
        step := 27.0
        row_h := 26.0
        last_bottom := rows_y + (n > 0 ? ((n - 1) * step + row_h) : 0.0)
        hint_y := last_bottom + 6.0
        status_y := hint_y + 20.0
        total_h := status_y + 20.0 + 7.0
        return {
            items: items,
            scope_y: 8.0,
            scope_h: 28.0,
            section_y: 40.0,
            param_y: param_y,
            param_h: param_h,
            angle_x: 8.0,
            angle_w: 82.0,
            len_x: 94.0,
            len_w: 82.0,
            toggle_x: 180.0,
            toggle_w: 72.0,
            rows_y: rows_y,
            step: step,
            row_h: row_h,
            hint_y: hint_y,
            status_y: status_y,
            h: total_h
        }
    }

    ; ---------------- 渲染主流程 ----------------

    _ComputeSubmenuRect(sub_w, sub_h, scale) {
        wa := this._work_area
        if !IsObject(wa)
            wa := DpiMonitorHelper.GetWorkAreaAtPoint(this._main_rect.x, this._main_rect.y)
        mr := this._main_rect
        gap := Round(2 * scale)
        margin := Round(2 * scale)
        ; 优先对齐到「相似边 ▸」按钮正下方贴边展开，不被右侧 ⚙ 按钮阻挡
        anchor_x := (this._similar_btn_rect.w > 0) ? (mr.x + this._similar_btn_rect.x) : mr.x
        x := anchor_x
        y := mr.y + mr.h + gap
        if (y + sub_h > wa.bottom - margin) {
            y := mr.y - gap - sub_h
        }
        x := Max(wa.left + margin, Min(x, Max(wa.left + margin, wa.right - margin - sub_w)))
        y := Max(wa.top + margin, Min(y, Max(wa.top + margin, wa.bottom - margin - sub_h)))
        return { x: x, y: y, w: sub_w, h: sub_h, scale: scale }
    }

    _ShowSubmenuAtCurrent() {
        if (!this._visible)
            return
        scale := (this._scale > 0) ? this._scale : 1.0
        lay := this._SubLayout()
        sw := Round(EdgeAdvisorHud.SUB_W * scale)
        sh := Round(lay.h * scale)
        rect := this._ComputeSubmenuRect(sw, sh, scale)
        this._sub_rect := rect
        this._RenderSub(sw, sh, scale)
        this._PresentLayered(this._sub_hwnd, this._dib_sub, rect.x, rect.y, sw, sh, this._submenu_shown)
        this._submenu_shown := true
        this._submenu_visible := true
    }

    _HideSubWindowOnly() {
        if (this._sub_hwnd)
            try DllCall("ShowWindow", "Ptr", this._sub_hwnd, "Int", 0)
        this._submenu_shown := false
    }

    _RedrawMainOnly() {
        if (!this._main_shown || this._destroyed)
            return
        r := this._main_rect
        if (r.w <= 0 || r.h <= 0)
            return
        this._RenderMain(r.w, r.h, this._scale)
        this._PresentLayered(this._main_hwnd, this._dib_main, r.x, r.y, r.w, r.h, true)
    }

    _RedrawSubOnly() {
        if (!this._submenu_shown || this._destroyed)
            return
        r := this._sub_rect
        if (r.w <= 0 || r.h <= 0)
            return
        this._RenderSub(r.w, r.h, this._scale)
        this._PresentLayered(this._sub_hwnd, this._dib_sub, r.x, r.y, r.w, r.h, true)
    }

    _RenderMain(w, h, scale) {
        if (!this._EnsureDib(this._dib_main, w, h))
            return
        pBmp := 0
        st := DllCall("gdiplus\GdipCreateBitmapFromScan0", "Int", w, "Int", h, "Int", w * 4, "Int", 0x000E200B, "Ptr", this._dib_main.p_bits, "Ptr*", &pBmp)
        if (st != 0 || !pBmp)
            return
        pGfx := 0
        st := DllCall("gdiplus\GdipGetImageGraphicsContext", "Ptr", pBmp, "Ptr*", &pGfx)
        if (st != 0 || !pGfx) {
            DllCall("gdiplus\GdipDisposeImage", "Ptr", pBmp)
            return
        }
        try {
            DllCall("gdiplus\GdipGraphicsClear", "Ptr", pGfx, "UInt", 0)
            DllCall("gdiplus\GdipSetSmoothingMode", "Ptr", pGfx, "Int", 4)
            DllCall("gdiplus\GdipSetTextRenderingHint", "Ptr", pGfx, "Int", 5)
            this._EnsureFonts(scale)
            this._PaintMain(pGfx, w, h, scale)
        } finally {
            DllCall("gdiplus\GdipDeleteGraphics", "Ptr", pGfx)
            DllCall("gdiplus\GdipDisposeImage", "Ptr", pBmp)
        }
    }

    _RenderSub(w, h, scale) {
        if (!this._EnsureDib(this._dib_sub, w, h))
            return
        pBmp := 0
        st := DllCall("gdiplus\GdipCreateBitmapFromScan0", "Int", w, "Int", h, "Int", w * 4, "Int", 0x000E200B, "Ptr", this._dib_sub.p_bits, "Ptr*", &pBmp)
        if (st != 0 || !pBmp)
            return
        pGfx := 0
        st := DllCall("gdiplus\GdipGetImageGraphicsContext", "Ptr", pBmp, "Ptr*", &pGfx)
        if (st != 0 || !pGfx) {
            DllCall("gdiplus\GdipDisposeImage", "Ptr", pBmp)
            return
        }
        try {
            DllCall("gdiplus\GdipGraphicsClear", "Ptr", pGfx, "UInt", 0)
            DllCall("gdiplus\GdipSetSmoothingMode", "Ptr", pGfx, "Int", 4)
            DllCall("gdiplus\GdipSetTextRenderingHint", "Ptr", pGfx, "Int", 5)
            this._EnsureFonts(scale)
            this._PaintSub(pGfx, w, h, scale)
        } finally {
            DllCall("gdiplus\GdipDeleteGraphics", "Ptr", pGfx)
            DllCall("gdiplus\GdipDisposeImage", "Ptr", pBmp)
        }
    }

    _PaintMain(gfx, w, h, scale) {
        this._main_hits := []
        r := Round(6 * scale)
        ; 半透明圆角底板 + CATIA 浅蓝灰渐变
        this._FillRoundRectGradient(gfx, 0, 0, w, h, r, 0xF2F6F8FD, 0xF3C6CCE3)
        this._StrokeRoundRect(gfx, 0.5, 0.5, w - 1, h - 1, r, 0xFF7F86A4, Max(1, 1 * scale))
        this._FillRoundRect(gfx, 1 * scale, 1 * scale, w - 2 * scale, Max(1, 1 * scale), 2 * scale, 0x88FFFFFF)

        btns := this._VisibleButtons()
        pad := Round(7 * scale)
        gap := Round(4 * scale)
        bx := pad
        by := Round(5 * scale)
        bh := Round(28 * scale)

        for btn in btns {
            bw := Round(btn.w * scale)
            hovered := (this._main_hover == btn.id)
            if (hovered) {
                this._FillRoundRectGradient(gfx, bx, by, bw, bh, Round(4 * scale), 0xFF4B82C4, 0xFF2D5C9B)
                this._StrokeRoundRect(gfx, bx, by, bw, bh, Round(4 * scale), 0xFF234A7D, Max(1, Round(1 * scale)))
                fg := 0xFFFFFFFF
            } else {
                this._FillRoundRect(gfx, bx, by, bw, bh, Round(4 * scale), 0x66FFFFFF)
                this._StrokeRoundRect(gfx, bx, by, bw, bh, Round(4 * scale), 0x55A6ADC4, Max(1, Round(1 * scale)))
                fg := 0xFF22304F
            }

            icon_size := Round(20 * scale)
            if (btn.id == "config") {
                ix := bx + Round((bw - icon_size) / 2)
                iy := by + Round((bh - icon_size) / 2)
                this._DrawIcon(gfx, btn.icon, btn.fallback, ix, iy, icon_size, fg)
            } else {
                ix := bx + Round(6 * scale)
                iy := by + Round((bh - icon_size) / 2)
                this._DrawIcon(gfx, btn.icon, btn.fallback, ix, iy, icon_size, fg)
                tx := bx + Round(30 * scale)
                tw := bw - Round(34 * scale)
                this._DrawText(gfx, btn.label, this._font_text, tx, by, tw, bh, this._fmt_near, fg)
            }
            this._main_hits.Push({ id: btn.id, x: bx, y: by, w: bw, h: bh })
            if (btn.id == "similar")
                this._similar_btn_rect := { x: bx, y: by, w: bw, h: bh }
            bx += bw + gap
        }
    }

    _PaintSub(gfx, w, h, scale) {
        this._sub_hits := []
        lay := this._SubLayout()
        r := Round(6 * scale)
        this._FillRoundRectGradient(gfx, 0, 0, w, h, r, 0xF6F8FAFF, 0xF5C8CEE5)
        this._StrokeRoundRect(gfx, 0.5, 0.5, w - 1, h - 1, r, 0xFF7F86A4, Max(1, Round(1 * scale)))
        this._FillRoundRect(gfx, 1 * scale, 1 * scale, w - 2 * scale, Max(1, Round(1 * scale)), 2 * scale, 0x88FFFFFF)

        ; 顶部作用域切换行
        sx := Round(8 * scale)
        sy := Round(lay.scope_y * scale)
        sw := Round((EdgeAdvisorHud.SUB_W - 16) * scale)
        sh := Round(lay.scope_h * scale)
        hovered_scope := (this._sub_hover == "scope:scope")
        this._FillRoundRect(gfx, sx, sy, sw, sh, Round(4 * scale), hovered_scope ? 0x99E4EEFB : 0x55FFFFFF)
        this._StrokeRoundRect(gfx, sx, sy, sw, sh, Round(4 * scale), hovered_scope ? 0xFF6F93C4 : 0x66A6ADC4, Max(1, Round(1 * scale)))
        this._DrawText(gfx, "范围:", this._font_bold, sx + Round(7 * scale), sy, Round(40 * scale), sh, this._fmt_near, 0xFF2A3555)

        ; 两个分段 Pill
        pill_y := sy + Round((sh - 20 * scale) / 2)
        pill_h := Round(20 * scale)
        pill1_x := sx + Round(46 * scale)
        pill1_w := Round(86 * scale)
        pill2_x := sx + Round(136 * scale)
        pill2_w := Round(74 * scale)
        is_body := (this._scope == "body")
        this._DrawScopePill(gfx, pill1_x, pill_y, pill1_w, pill_h, "当前 Body", is_body, scale)
        this._DrawScopePill(gfx, pill2_x, pill_y, pill2_w, pill_h, "全部可见", !is_body, scale)
        this._sub_hits.Push({ kind: "scope", id: "scope", x: sx, y: sy, w: sw, h: sh })

        ; 分区标题
        sec_y := Round(lay.section_y * scale)
        sec_text := this._is_line ? "直线边" : "非直边（曲面/曲线）"
        this._DrawText(gfx, sec_text, this._font_small, Round(18 * scale), sec_y, Round(200 * scale), Round(16 * scale), this._fmt_near, 0xFF5D6785)

        ; 阈值/相切过滤参数胶囊
        py := Round(lay.param_y * scale)
        ph := Round(lay.param_h * scale)
        chip_specs := [
            { id: "angle", x: lay.angle_x, w: lay.angle_w, text: "∠" . Format("{:.1f}°", this._angle_tol_deg) },
            { id: "len", x: lay.len_x, w: lay.len_w, text: "L" . this._FormatLenTol(this._len_tol_mm) . "mm" },
            { id: "toggle", x: lay.toggle_x, w: lay.toggle_w, text: this._filter_tangent ? "过滤相切:开" : "过滤相切:关" }
        ]
        for spec in chip_specs {
            cx := Round(spec.x * scale)
            cw := Round(spec.w * scale)
            hov := (this._sub_hover == ("param:" . spec.id))
            active := (spec.id == "toggle") ? this._filter_tangent : (this._edit_field == spec.id)
            this._DrawParamChip(gfx, cx, py, cw, ph, spec.text, hov, active, scale)
            this._sub_hits.Push({ kind: "param", id: spec.id, x: cx, y: py, w: cw, h: ph })
        }

        ; 模式行
        row_x := Round(8 * scale)
        row_w := Round((EdgeAdvisorHud.SUB_W - 16) * scale)
        row_h := Round(lay.row_h * scale)
        for idx, item in lay.items {
            ry := Round((lay.rows_y + (idx - 1) * lay.step) * scale)
            hov := (this._sub_hover == ("mode:" . item.id))
            if (hov) {
                this._FillRoundRectGradient(gfx, row_x, ry, row_w, row_h, Round(3 * scale), 0xFF4B82C4, 0xFF2D5C9B)
                this._StrokeRoundRect(gfx, row_x, ry, row_w, row_h, Round(3 * scale), 0xFF234A7D, Max(1, Round(1 * scale)))
                this._FillRect(gfx, row_x + Round(1 * scale), ry + Round(1 * scale), Round(3 * scale), row_h - Round(2 * scale), 0xFFFF7300)
                fg := 0xFFFFFFFF
            } else {
                this._FillRoundRect(gfx, row_x, ry, row_w, row_h, Round(3 * scale), 0x22FFFFFF)
                fg := 0xFF1E2940
            }
            isz := Round(18 * scale)
            ix := row_x + Round(8 * scale)
            iy := ry + Round((row_h - isz) / 2)
            this._DrawIcon(gfx, item.icon, item.fallback, ix, iy, isz, fg)
            tx := row_x + Round(32 * scale)
            tw := row_w - Round(38 * scale)
            this._DrawText(gfx, item.label, this._font_text, tx, ry, tw, row_h, this._fmt_near, fg)
            this._sub_hits.Push({ kind: "mode", id: item.id, x: row_x, y: ry, w: row_w, h: row_h })
        }

        ; 底部提示 + 动态状态行
        hint_y := Round(lay.hint_y * scale)
        this._DrawText(gfx, "点击替换选区 | Shift+点击追加", this._font_small, Round(12 * scale), hint_y, Round(244 * scale), Round(16 * scale), this._fmt_near, 0xFF59627E)

        status := (this._status_text != "") ? this._status_text : "请选择相似边匹配模式"
        status_fg := 0xFF255D9E
        if (InStr(status, "失败") || InStr(status, "超限") || InStr(status, "超时") || InStr(status, "异常"))
            status_fg := 0xFFB03A2E
        status_y := Round(lay.status_y * scale)
        this._DrawText(gfx, "● " . status, this._font_bold, Round(12 * scale), status_y, Round(246 * scale), Round(20 * scale), this._fmt_near, status_fg)
    }

    _DrawParamChip(gfx, x, y, w, h, text, hovered, active, scale) {
        pr := Round(h / 2)
        if (active) {
            this._FillRoundRectGradient(gfx, x, y, w, h, pr, 0xFF4B82C4, 0xFF2D5C9B)
            this._StrokeRoundRect(gfx, x, y, w, h, pr, 0xFF234A7D, Max(1, Round(1 * scale)))
            fg := 0xFFFFFFFF
        } else if (hovered) {
            this._FillRoundRectGradient(gfx, x, y, w, h, pr, 0xFF6E9FD8, 0xFF4072B0)
            this._StrokeRoundRect(gfx, x, y, w, h, pr, 0xFF2D5C9B, Max(1, Round(1 * scale)))
            fg := 0xFFFFFFFF
        } else {
            this._FillRoundRect(gfx, x, y, w, h, pr, 0xFFEDF0F7)
            this._StrokeRoundRect(gfx, x, y, w, h, pr, 0xFFA7AEC4, Max(1, Round(1 * scale)))
            fg := 0xFF33405F
        }
        this._DrawText(gfx, text, this._font_small, x, y, w, h, this._fmt_center, fg)
    }

    _FormatLenTol(v) {
        s := Format("{:.2f}", v + 0.0)
        s := RTrim(s, "0")
        if (SubStr(s, -1) == ".")
            s := SubStr(s, 1, -1)
        return s
    }

    _DrawScopePill(gfx, x, y, w, h, text, active, scale) {
        pr := Round(3 * scale)
        if (active) {
            this._FillRoundRectGradient(gfx, x, y, w, h, pr, 0xFF4B82C4, 0xFF2D5C9B)
            this._StrokeRoundRect(gfx, x, y, w, h, pr, 0xFF234A7D, Max(1, Round(1 * scale)))
            this._DrawText(gfx, text, this._font_bold, x, y, w, h, this._fmt_center, 0xFFFFFFFF)
        } else {
            this._FillRoundRect(gfx, x, y, w, h, pr, 0xFFEDF0F7)
            this._StrokeRoundRect(gfx, x, y, w, h, pr, 0xFFA7AEC4, Max(1, Round(1 * scale)))
            this._DrawText(gfx, text, this._font_small, x, y, w, h, this._fmt_center, 0xFF33405F)
        }
    }

    ; ---------------- GDI+ 绘制基元 ----------------

    _NewDibSlot() {
        return { hdc: 0, hbm: 0, hbm_old: 0, p_bits: 0, w: 0, h: 0 }
    }

    _EnsureDib(slot, w, h) {
        if (slot.w == w && slot.h == h && slot.hdc && slot.hbm)
            return true
        this._ReleaseDib(slot)
        hdc := DllCall("CreateCompatibleDC", "Ptr", 0, "Ptr")
        if (!hdc)
            return false
        bi := Buffer(40, 0)
        NumPut("UInt", 40, bi, 0)
        NumPut("Int", w, bi, 4)
        NumPut("Int", -h, bi, 8)
        NumPut("UShort", 1, bi, 12)
        NumPut("UShort", 32, bi, 14)
        NumPut("UInt", 0, bi, 16)
        bits := 0
        hbm := DllCall("CreateDIBSection", "Ptr", hdc, "Ptr", bi.Ptr, "UInt", 0, "Ptr*", &bits, "Ptr", 0, "UInt", 0, "Ptr")
        if (!hbm || !bits) {
            DllCall("DeleteDC", "Ptr", hdc)
            return false
        }
        old := DllCall("SelectObject", "Ptr", hdc, "Ptr", hbm, "Ptr")
        slot.hdc := hdc
        slot.hbm := hbm
        slot.hbm_old := old
        slot.p_bits := bits
        slot.w := w
        slot.h := h
        return true
    }

    _ReleaseDib(slot) {
        if !IsObject(slot)
            return
        if (slot.hbm) {
            if (slot.hdc && slot.hbm_old)
                try DllCall("SelectObject", "Ptr", slot.hdc, "Ptr", slot.hbm_old, "Ptr")
            try DllCall("DeleteObject", "Ptr", slot.hbm)
            slot.hbm := 0
            slot.hbm_old := 0
        }
        if (slot.hdc) {
            try DllCall("DeleteDC", "Ptr", slot.hdc)
            slot.hdc := 0
        }
        slot.p_bits := 0
        slot.w := 0
        slot.h := 0
    }

    _PresentLayered(hwnd, slot, x, y, w, h, was_visible) {
        if (!hwnd || !IsObject(slot) || !slot.hdc)
            return
        pt_dst := Buffer(8, 0)
        NumPut("Int", x, pt_dst, 0)
        NumPut("Int", y, pt_dst, 4)
        sz := Buffer(8, 0)
        NumPut("Int", w, sz, 0)
        NumPut("Int", h, sz, 4)
        pt_src := Buffer(8, 0)
        blend := Buffer(4, 0)
        NumPut("UChar", 0, blend, 0)
        NumPut("UChar", 0, blend, 1)
        NumPut("UChar", 255, blend, 2)
        NumPut("UChar", 1, blend, 3)
        ; 禁止激活（SWP_NOACTIVATE=0x10），并保持置顶
        DllCall("SetWindowPos", "Ptr", hwnd, "Ptr", -1, "Int", x, "Int", y, "Int", w, "Int", h, "UInt", 0x0010)
        DllCall("UpdateLayeredWindow", "Ptr", hwnd, "Ptr", 0, "Ptr", pt_dst.Ptr, "Ptr", sz.Ptr, "Ptr", slot.hdc, "Ptr", pt_src.Ptr, "UInt", 0, "Ptr", blend.Ptr, "UInt", 2)
        if (!was_visible)
            DllCall("ShowWindow", "Ptr", hwnd, "Int", 4) ; SW_SHOWNOACTIVATE
    }

    _Brush(argb) {
        b := 0
        st := DllCall("gdiplus\GdipCreateSolidFill", "UInt", argb, "Ptr*", &b)
        return (st == 0 && b) ? b : 0
    }

    _FillRect(gfx, x, y, w, h, argb) {
        if (w <= 0 || h <= 0)
            return
        b := this._Brush(argb)
        if (!b)
            return
        DllCall("gdiplus\GdipFillRectangle", "Ptr", gfx, "Ptr", b, "Float", x, "Float", y, "Float", w, "Float", h)
        DllCall("gdiplus\GdipDeleteBrush", "Ptr", b)
    }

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

    _FillRoundRect(gfx, x, y, w, h, r, argb) {
        if (w <= 0 || h <= 0)
            return
        path := this._CreateRoundRectPath(x, y, w, h, r)
        if (!path)
            return
        b := this._Brush(argb)
        if (b) {
            DllCall("gdiplus\GdipFillPath", "Ptr", gfx, "Ptr", b, "Ptr", path)
            DllCall("gdiplus\GdipDeleteBrush", "Ptr", b)
        }
        DllCall("gdiplus\GdipDeletePath", "Ptr", path)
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
        br := 0
        st := DllCall("gdiplus\GdipCreateLineBrushFromRect", "Ptr", rect.Ptr, "UInt", argb_top, "UInt", argb_bottom, "Int", 1, "Int", 3, "Ptr*", &br)
        if (st == 0 && br) {
            DllCall("gdiplus\GdipFillPath", "Ptr", gfx, "Ptr", br, "Ptr", path)
            DllCall("gdiplus\GdipDeleteBrush", "Ptr", br)
        } else {
            b := this._Brush(argb_top)
            if (b) {
                DllCall("gdiplus\GdipFillPath", "Ptr", gfx, "Ptr", b, "Ptr", path)
                DllCall("gdiplus\GdipDeleteBrush", "Ptr", b)
            }
        }
        DllCall("gdiplus\GdipDeletePath", "Ptr", path)
    }

    _StrokeRoundRect(gfx, x, y, w, h, r, argb, width) {
        if (w <= 0 || h <= 0)
            return
        path := this._CreateRoundRectPath(x, y, w, h, r)
        if (!path)
            return
        pen := 0
        st := DllCall("gdiplus\GdipCreatePen1", "UInt", argb, "Float", width, "Int", 2, "Ptr*", &pen)
        if (st == 0 && pen) {
            DllCall("gdiplus\GdipDrawPath", "Ptr", gfx, "Ptr", pen, "Ptr", path)
            DllCall("gdiplus\GdipDeletePen", "Ptr", pen)
        }
        DllCall("gdiplus\GdipDeletePath", "Ptr", path)
    }

    _DrawLine(gfx, x1, y1, x2, y2, argb, width) {
        pen := 0
        st := DllCall("gdiplus\GdipCreatePen1", "UInt", argb, "Float", width, "Int", 2, "Ptr*", &pen)
        if (st == 0 && pen) {
            DllCall("gdiplus\GdipDrawLine", "Ptr", gfx, "Ptr", pen, "Float", x1, "Float", y1, "Float", x2, "Float", y2)
            DllCall("gdiplus\GdipDeletePen", "Ptr", pen)
        }
    }

    _DrawArc(gfx, x, y, w, h, start_deg, sweep_deg, argb, width) {
        pen := 0
        st := DllCall("gdiplus\GdipCreatePen1", "UInt", argb, "Float", width, "Int", 2, "Ptr*", &pen)
        if (st == 0 && pen) {
            DllCall("gdiplus\GdipDrawArc", "Ptr", gfx, "Ptr", pen, "Float", x, "Float", y, "Float", w, "Float", h, "Float", start_deg, "Float", sweep_deg)
            DllCall("gdiplus\GdipDeletePen", "Ptr", pen)
        }
    }

    _DrawEllipse(gfx, x, y, w, h, argb, width) {
        pen := 0
        st := DllCall("gdiplus\GdipCreatePen1", "UInt", argb, "Float", width, "Int", 2, "Ptr*", &pen)
        if (st == 0 && pen) {
            DllCall("gdiplus\GdipDrawEllipse", "Ptr", gfx, "Ptr", pen, "Float", x, "Float", y, "Float", w, "Float", h)
            DllCall("gdiplus\GdipDeletePen", "Ptr", pen)
        }
    }

    _DrawText(gfx, text, font, x, y, w, h, fmt, argb) {
        if (text == "" || !font)
            return
        b := this._Brush(argb)
        if (!b)
            return
        rect := Buffer(16, 0)
        NumPut("Float", x, rect, 0)
        NumPut("Float", y, rect, 4)
        NumPut("Float", w, rect, 8)
        NumPut("Float", h, rect, 12)
        DllCall("gdiplus\GdipDrawString", "Ptr", gfx, "Str", text, "Int", -1, "Ptr", font, "Ptr", rect.Ptr, "Ptr", fmt, "Ptr", b)
        DllCall("gdiplus\GdipDeleteBrush", "Ptr", b)
    }

    ; ---------------- GDI+ 字体与格式 ----------------

    _InitFormats() {
        this._fmt_near := this._CreateFormat(0)
        this._fmt_center := this._CreateFormat(1)
        this._fmt_far := this._CreateFormat(2)
    }

    _CreateFormat(align) {
        fmt := 0
        st := DllCall("gdiplus\GdipCreateStringFormat", "Int", 0, "Int", 0, "Ptr*", &fmt)
        if (st != 0 || !fmt)
            return 0
        DllCall("gdiplus\GdipSetStringFormatAlign", "Ptr", fmt, "Int", align)
        DllCall("gdiplus\GdipSetStringFormatLineAlign", "Ptr", fmt, "Int", 1)
        DllCall("gdiplus\GdipSetStringFormatTrimming", "Ptr", fmt, "Int", 3)
        DllCall("gdiplus\GdipSetStringFormatFlags", "Ptr", fmt, "Int", 0x1000)
        return fmt
    }

    _ReleaseFormats() {
        for key in ["_fmt_near", "_fmt_center", "_fmt_far"] {
            p := this.%key%
            if (p) {
                try DllCall("gdiplus\GdipDeleteStringFormat", "Ptr", p)
                this.%key% := 0
            }
        }
    }

    _EnsureFonts(scale) {
        if (Abs(this._font_scale - scale) <= 0.001 && this._font_family != 0)
            return
        this._ReleaseFonts()
        fam := 0
        for name in ["Microsoft YaHei UI", "Microsoft YaHei", "Segoe UI"] {
            f := 0
            st := DllCall("gdiplus\GdipCreateFontFamilyFromName", "WStr", name, "Ptr", 0, "Ptr*", &f)
            if (st == 0 && f) {
                fam := f
                break
            }
        }
        if (!fam) {
            st := DllCall("gdiplus\GdipGetGenericFontFamilySansSerif", "Ptr*", &fam)
            if (st != 0)
                fam := 0
        }
        if (!fam)
            return
        this._font_family := fam
        this._font_text := this._CreateFont(fam, 12.0 * scale, 0)
        this._font_bold := this._CreateFont(fam, 11.5 * scale, 1)
        this._font_small := this._CreateFont(fam, 9.5 * scale, 0)
        this._font_scale := scale
    }

    _CreateFont(family, size_px, style) {
        font := 0
        st := DllCall("gdiplus\GdipCreateFont", "Ptr", family, "Float", size_px, "Int", style, "Int", 2, "Ptr*", &font)
        return (st == 0 && font) ? font : 0
    }

    _ReleaseFonts() {
        if (this._font_text) {
            try DllCall("gdiplus\GdipDeleteFont", "Ptr", this._font_text)
            this._font_text := 0
        }
        if (this._font_bold) {
            try DllCall("gdiplus\GdipDeleteFont", "Ptr", this._font_bold)
            this._font_bold := 0
        }
        if (this._font_small) {
            try DllCall("gdiplus\GdipDeleteFont", "Ptr", this._font_small)
            this._font_small := 0
        }
        if (this._font_family) {
            try DllCall("gdiplus\GdipDeleteFontFamily", "Ptr", this._font_family)
            this._font_family := 0
        }
        this._font_scale := -1.0
    }

    ; ---------------- 图标（B27 BMP 缓存 + 矢量降级） ----------------

    _ResolveRelPath(rel) {
        return StrReplace(String(rel), "/", "\")
    }

    _GetIcon(rel) {
        if (rel == "")
            return ""
        if (this._icon_cache.Has(rel))
            return this._icon_cache[rel]
        entry := { bmp: 0, attrs: 0, w: 0, h: 0, ok: false }
        candidates := [rel]
        if (InStr(rel, "/normal/"))
            candidates.Push(StrReplace(rel, "/normal/", "/small/"))
        for cand in candidates {
            full := RTrim(this._graphic_dir, "\/") . "\" . this._ResolveRelPath(cand)
            if (this._graphic_dir == "" || !FileExist(full))
                continue
            bmp := 0
            st := DllCall("gdiplus\GdipCreateBitmapFromFile", "WStr", full, "Ptr*", &bmp)
            if (st != 0 || !bmp)
                continue
            w := 0
            h := 0
            DllCall("gdiplus\GdipGetImageWidth", "Ptr", bmp, "UInt*", &w)
            DllCall("gdiplus\GdipGetImageHeight", "Ptr", bmp, "UInt*", &h)
            attrs := 0
            key_argb := 0
            if (w > 0 && h > 0) {
                st_px := DllCall("gdiplus\GdipBitmapGetPixel", "Ptr", bmp, "Int", 0, "Int", 0, "UInt*", &key_argb)
                if (st_px == 0) {
                    st_attr := DllCall("gdiplus\GdipCreateImageAttributes", "Ptr*", &attrs)
                    if (st_attr == 0 && attrs) {
                        DllCall("gdiplus\GdipSetImageAttributesWrapMode", "Ptr", attrs, "Int", 3, "UInt", 0, "Int", 0)
                        st_key := DllCall("gdiplus\GdipSetImageAttributesColorKeys", "Ptr", attrs, "Int", 1, "Int", 1, "UInt", key_argb, "UInt", key_argb)
                        if (st_key != 0) {
                            DllCall("gdiplus\GdipDisposeImageAttributes", "Ptr", attrs)
                            attrs := 0
                        }
                    }
                }
            }
            entry := { bmp: bmp, attrs: attrs, w: w, h: h, ok: true }
            break
        }
        this._icon_cache[rel] := entry
        return entry
    }

    _ReleaseIconCache() {
        for rel, entry in this._icon_cache {
            if IsObject(entry) {
                if (entry.attrs)
                    try DllCall("gdiplus\GdipDisposeImageAttributes", "Ptr", entry.attrs)
                if (entry.bmp)
                    try DllCall("gdiplus\GdipDisposeImage", "Ptr", entry.bmp)
            }
        }
        this._icon_cache := Map()
    }

    _DrawIcon(gfx, rel, fallback_key, x, y, size, color_argb) {
        ; Ring 原生 BMP 前景过于浅淡，易被透明色键吃掉，直接绘高对比度双环矢量图标
        if (fallback_key == "ring") {
            this._DrawVectorIcon(gfx, fallback_key, x, y, size, color_argb)
            return
        }
        entry := this._GetIcon(rel)
        if IsObject(entry) && entry.ok && entry.bmp {
            if (entry.attrs)
                DllCall("gdiplus\GdipDrawImageRectRectI", "Ptr", gfx, "Ptr", entry.bmp, "Int", Round(x), "Int", Round(y), "Int", Round(size), "Int", Round(size), "Int", 0, "Int", 0, "Int", entry.w, "Int", entry.h, "Int", 2, "Ptr", entry.attrs, "Ptr", 0, "Ptr", 0)
            else
                DllCall("gdiplus\GdipDrawImageRectI", "Ptr", gfx, "Ptr", entry.bmp, "Int", Round(x), "Int", Round(y), "Int", Round(size), "Int", Round(size))
            return
        }
        this._DrawVectorIcon(gfx, fallback_key, x, y, size, color_argb)
    }

    _DrawVectorIcon(gfx, key, x, y, size, color) {
        pad := size * 0.16
        lw := Max(1.2, size * 0.085)
        l := x + pad
        t := y + pad
        r := x + size - pad
        b := y + size - pad
        mx := x + size * 0.5
        my := y + size * 0.5
        switch key {
            case "fillet":
                this._DrawLine(gfx, l, b, l, t + size * 0.30, color, lw)
                this._DrawArc(gfx, l, t, size * 0.72, size * 0.72, 180, 90, color, lw)
                this._DrawLine(gfx, l + size * 0.30, t, r, t, color, lw)
            case "chamfer":
                this._DrawLine(gfx, l, b, l, t + size * 0.34, color, lw)
                this._DrawLine(gfx, l, t + size * 0.34, l + size * 0.34, t, color, lw)
                this._DrawLine(gfx, l + size * 0.34, t, r, t, color, lw)
            case "similar":
                this._DrawLine(gfx, l + size * 0.14, t, r, t, color, lw)
                this._DrawLine(gfx, l, b - size * 0.14, r - size * 0.14, b - size * 0.14, color, lw)
                this._DrawLine(gfx, l + size * 0.32, t + size * 0.20, l + size * 0.32, b - size * 0.34, color, lw * 0.8)
                this._DrawLine(gfx, r - size * 0.18, t + size * 0.20, r - size * 0.18, b - size * 0.34, color, lw * 0.8)
            case "config":
                this._DrawEllipse(gfx, x + size * 0.28, y + size * 0.28, size * 0.44, size * 0.44, color, lw)
                Loop 8 {
                    a := (A_Index - 1) * 45 * 3.1415926535 / 180
                    x1 := mx + Cos(a) * size * 0.27
                    y1 := my + Sin(a) * size * 0.27
                    x2 := mx + Cos(a) * size * 0.40
                    y2 := my + Sin(a) * size * 0.40
                    this._DrawLine(gfx, x1, y1, x2, y2, color, lw)
                }
            case "parallel_sharp", "parallel_same_len", "dir_and_len":
                this._DrawLine(gfx, l, b, r, t, color, lw)
                this._DrawLine(gfx, l, t, r, b, color, lw * 0.82)
                if (key == "dir_and_len") {
                    this._DrawLine(gfx, l, my, r, my, color, lw * 0.8)
                    this._DrawLine(gfx, l, my - size * 0.12, l + size * 0.12, my, color, lw * 0.7)
                    this._DrawLine(gfx, l, my + size * 0.12, l + size * 0.12, my, color, lw * 0.7)
                }
            case "draft_angle":
                this._DrawLine(gfx, l, b, r, b, color, lw)
                this._DrawLine(gfx, l, b, r, t, color, lw)
                this._DrawArc(gfx, l - size * 0.30, b - size * 0.58, size * 0.95, size * 0.95, 270, 45, color, lw * 0.8)
            case "loop", "curve_loop":
                this._DrawArc(gfx, x + size * 0.16, y + size * 0.16, size * 0.68, size * 0.68, 35, 290, color, lw)
                this._DrawLine(gfx, x + size * 0.68, y + size * 0.24, x + size * 0.86, y + size * 0.20, color, lw * 0.85)
            case "ring":
                this._DrawEllipse(gfx, x + size * 0.18, y + size * 0.18, size * 0.64, size * 0.64, color, lw)
                this._DrawEllipse(gfx, x + size * 0.36, y + size * 0.36, size * 0.28, size * 0.28, color, lw * 0.8)
            case "curve_same_radius", "curve_same_radius_axis":
                this._DrawArc(gfx, l, t + size * 0.16, size * 0.78, size * 0.78, 180, 90, color, lw)
                this._DrawLine(gfx, mx, my, r, t, color, lw * 0.8)
                this._DrawLine(gfx, mx, my, mx, t, color, lw * 0.65)
            case "curve_same_len":
                this._DrawArc(gfx, l, t + size * 0.20, size * 0.82, size * 0.82, 190, 150, color, lw)
                this._DrawLine(gfx, l, b, r, b, color, lw * 0.75)
            default:
                this._DrawLine(gfx, l, b, r, t, color, lw)
                this._DrawLine(gfx, l, t, r, b, color, lw)
        }
    }

    ; ---------------- 命中与鼠标交互 ----------------

    _IsRectHit(hit, px, py) {
        return (px >= hit.x && px < hit.x + hit.w && py >= hit.y && py < hit.y + hit.h)
    }

    _HitTestMain(px, py) {
        for hit in this._main_hits {
            if this._IsRectHit(hit, px, py)
                return hit.id
        }
        return ""
    }

    _HitTestSub(px, py) {
        for hit in this._sub_hits {
            if this._IsRectHit(hit, px, py)
                return hit
        }
        return ""
    }

    _IsScreenPointInRect(sx, sy, rect) {
        if !IsObject(rect)
            return false
        return (sx >= rect.x && sx < rect.x + rect.w && sy >= rect.y && sy < rect.y + rect.h)
    }

    _IsScreenPointInRectPad(sx, sy, rect, pad) {
        if !IsObject(rect)
            return false
        return (sx >= rect.x - pad && sx < rect.x + rect.w + pad && sy >= rect.y - pad && sy < rect.y + rect.h + pad)
    }

    _ClientXYFromLParam(lParam) {
        v := Integer(lParam)
        x := v & 0xFFFF
        y := (v >> 16) & 0xFFFF
        if (x >= 0x8000)
            x -= 0x10000
        if (y >= 0x8000)
            y -= 0x10000
        return { x: x, y: y }
    }

    _CursorPos() {
        pt := Buffer(8, 0)
        if DllCall("GetCursorPos", "Ptr", pt.Ptr, "Int") {
            return { x: NumGet(pt, 0, "Int"), y: NumGet(pt, 4, "Int") }
        }
        return { x: 0, y: 0 }
    }

    _TrackMouseLeave(hwnd) {
        tet := Buffer(24, 0)
        NumPut("UInt", 24, tet, 0)
        NumPut("UInt", 0x00000002, tet, 4)
        NumPut("Ptr", hwnd, tet, 8)
        DllCall("TrackMouseEvent", "Ptr", tet.Ptr)
    }

    _OnLButtonDown(wParam, lParam, msg, hwnd) {
        if (this._destroyed)
            return
        if (hwnd == this._main_hwnd) {
            this._CloseEditPopup()
            pt := this._ClientXYFromLParam(lParam)
            hit := this._HitTestMain(pt.x, pt.y)
            if (hit == "")
                return 0
            if (hit == "similar") {
                this._CancelSubHide()
                if (this._submenu_pinned && this._submenu_shown) {
                    this._submenu_pinned := false
                    this.SetSubmenuVisible(false)
                } else {
                    this._submenu_pinned := true
                    this.SetSubmenuVisible(true)
                }
            } else if (hit == "config") {
                this._CancelSubHide()
                this._submenu_pinned := false
                this._InvokeCallback("on_open_config")
            } else {
                this._CancelSubHide()
                this._submenu_pinned := false
                this._InvokeCallback("on_command", hit)
            }
            return 1
        }
        if (hwnd == this._sub_hwnd) {
            this._CloseEditPopup()
            pt := this._ClientXYFromLParam(lParam)
            hit := this._HitTestSub(pt.x, pt.y)
            if !IsObject(hit)
                return 0
            if (hit.kind == "scope") {
                this._scope := (this._scope == "body") ? "part_visible" : "body"
                this._InvokeCallback("on_scope_toggle")
                if (this._visible && this._submenu_shown)
                    this._RedrawSubOnly()
            } else if (hit.kind == "mode") {
                is_shift := ((Integer(wParam) & 0x0004) != 0)
                this._InvokeCallback("on_similar_mode", hit.id, is_shift)
            } else if (hit.kind == "param") {
                if (hit.id == "toggle") {
                    this._filter_tangent := !this._filter_tangent
                    this._InvokeCallback("on_param_change", "filter_tangent", this._filter_tangent)
                    if (this._visible && this._submenu_shown)
                        this._RedrawSubOnly()
                } else if (hit.id == "angle") {
                    this._BeginParamEdit("angle", hit, Format("{:.2f}", this._angle_tol_deg))
                } else if (hit.id == "len") {
                    this._BeginParamEdit("len", hit, Format("{:.2f}", this._len_tol_mm))
                }
            }
            return 1
        }
        return
    }

    _OnMouseMove(wParam, lParam, msg, hwnd) {
        if (this._destroyed)
            return
        if (hwnd == this._main_hwnd) {
            this._TrackMouseLeave(hwnd)
            pt := this._ClientXYFromLParam(lParam)
            hit := this._HitTestMain(pt.x, pt.y)
            if (hit != this._main_hover) {
                this._main_hover := hit
                if (this._visible)
                    this._RedrawMainOnly()
                if (hit == "similar") {
                    this._CancelSubHide()
                    if (!this._submenu_visible) {
                        this._submenu_visible := true
                        if (this._visible)
                            this._ShowSubmenuAtCurrent()
                    }
                } else if (!this._submenu_pinned && this._submenu_visible) {
                    this._ScheduleSubHide(350)
                }
            } else if (hit == "similar") {
                this._CancelSubHide()
                if (!this._submenu_visible) {
                    this._submenu_visible := true
                    if (this._visible)
                        this._ShowSubmenuAtCurrent()
                }
            }
            return 0
        }
        if (hwnd == this._sub_hwnd) {
            this._CancelSubHide()
            this._TrackMouseLeave(hwnd)
            pt := this._ClientXYFromLParam(lParam)
            hit := this._HitTestSub(pt.x, pt.y)
            new_hover := IsObject(hit) ? (hit.kind . ":" . hit.id) : ""
            if (new_hover != this._sub_hover) {
                this._sub_hover := new_hover
                if (this._visible && this._submenu_shown)
                    this._RedrawSubOnly()
            }
            return 0
        }
        return
    }

    _OnMouseLeave(wParam, lParam, msg, hwnd) {
        if (this._destroyed)
            return
        if (hwnd == this._main_hwnd) {
            if (this._main_hover != "") {
                this._main_hover := ""
                if (this._visible)
                    this._RedrawMainOnly()
            }
        } else if (hwnd == this._sub_hwnd) {
            if (this._sub_hover != "") {
                this._sub_hover := ""
                if (this._visible && this._submenu_shown)
                    this._RedrawSubOnly()
            }
        } else {
            return
        }
        if (this._visible && this._submenu_shown && !this._submenu_pinned) {
            this._ScheduleSubHide(350)
        }
        return 0
    }

    ; ---------------- 阈值输入弹窗（无边框 Gui + Edit，仅临时获焦） ----------------

    _BeginParamEdit(field, chip, initial_text) {
        if (this._destroyed)
            return
        this._CloseEditPopup()
        sr := this._sub_rect
        sw := Max(88, Integer(chip.w))
        sh := Max(26, Integer(chip.h))
        sx := sr.x + Integer(chip.x)
        sy := sr.y + Integer(chip.y)
        if (sx + sw > sr.x + sr.w)
            sx := Max(sr.x, sr.x + sr.w - sw)
        opts := "-Caption +ToolWindow +AlwaysOnTop +Owner" . this._main_hwnd . " -DPIScale"
        try {
            pop := _AdvisorLayeredHost(opts)
            pop.MarginX := 0
            pop.MarginY := 0
            ed := pop.Add("Edit", "x0 y0 w" . sw . " h" . sh, initial_text)
            ed.SetFont("s10", "Microsoft YaHei UI")
            this._edit_popup := pop
            this._edit_edit := ed
            this._edit_ctrl := ed.Hwnd
            this._edit_field := field
            pop.Show("x" . sx . " y" . sy . " w" . sw . " h" . sh)
            try ed.Focus()
            try DllCall("SendMessage", "Ptr", ed.Hwnd, "UInt", 0x00B1, "Ptr", 0, "Ptr", -1)
            OnMessage(0x0100, this._cb_edit_key)
            OnMessage(0x0008, this._cb_edit_blur)
        } catch as e {
            this._CloseEditPopup()
        }
    }

    _CloseEditPopup() {
        try OnMessage(0x0100, this._cb_edit_key, 0)
        try OnMessage(0x0008, this._cb_edit_blur, 0)
        pop := this._edit_popup
        this._edit_popup := ""
        this._edit_edit := ""
        this._edit_ctrl := 0
        this._edit_field := ""
        if IsObject(pop)
            try pop.Destroy()
    }

    _CommitEditPopup() {
        if !IsObject(this._edit_popup)
            return
        field := this._edit_field
        txt := ""
        try txt := Trim(String(this._edit_edit.Value))
        this._CloseEditPopup()
        if !RegExMatch(txt, "^[+-]?(?:\d+(?:\.\d*)?|\.\d+)$")
            return
        val := txt + 0.0
        if (field == "angle") {
            val := Max(0.0, Min(45.0, val))
            this._angle_tol_deg := val
            this._InvokeCallback("on_param_change", "angle_tol_deg", val)
        } else if (field == "len") {
            val := Max(0.0, Min(100.0, val))
            this._len_tol_mm := val
            this._InvokeCallback("on_param_change", "len_tol_mm", val)
        } else {
            return
        }
        if (this._visible && this._submenu_shown)
            this._RedrawSubOnly()
    }

    _OnEditKeyDown(wParam, lParam, msg, hwnd) {
        if (this._destroyed || !IsObject(this._edit_popup))
            return
        pop_hwnd := this._edit_popup.Hwnd
        if (hwnd != this._edit_ctrl && hwnd != pop_hwnd)
            return
        vk := Integer(wParam)
        if (vk == 0x0D) {
            this._CommitEditPopup()
            return 1
        }
        if (vk == 0x1B) {
            this._CloseEditPopup()
            return 1
        }
    }

    _OnEditBlur(wParam, lParam, msg, hwnd) {
        if (this._destroyed || !IsObject(this._edit_popup))
            return
        pop_hwnd := this._edit_popup.Hwnd
        lost := Integer(wParam)
        if (lost != this._edit_ctrl && lost != pop_hwnd)
            return
        nf := Integer(lParam)
        if (nf == this._edit_ctrl || nf == pop_hwnd)
            return
        this._CloseEditPopup()
    }

    _InvokeCallback(name, args*) {
        cb := this._callbacks
        if !IsObject(cb)
            return
        fn := ""
        if (cb is Map) {
            if cb.Has(name)
                fn := cb[name]
        } else if cb.HasProp(name) {
            fn := cb.%name%
        } else if cb.HasMethod(name) {
            fn := ObjBindMethod(cb, name)
        }
        if !IsObject(fn)
            return
        try {
            fn.Call(args*)
        } catch as e {
        }
    }

    ; ---------------- 宿主窗口与资源清理 ----------------

    _CreateHosts() {
        opts := "-Caption +ToolWindow +AlwaysOnTop +E0x80000 +E0x08000000 -DPIScale"
        this._main_gui := this._NewHost(opts)
        this._sub_gui := this._NewHost(opts)
        this._main_hwnd := this._main_gui.Hwnd
        this._sub_hwnd := this._sub_gui.Hwnd
        OnMessage(0x0201, this._cb_down)
        OnMessage(0x0200, this._cb_move)
        OnMessage(0x02A3, this._cb_leave)
    }

    _NewHost(options) {
        try {
            return _HudLayeredHost(options)
        } catch {
            return _AdvisorLayeredHost(options)
        }
    }

    _ReleaseAll() {
        if (this._released)
            return
        this._released := true
        this._CancelSubHide()
        try this._CloseEditPopup()
        try OnMessage(0x0201, this._cb_down, 0)
        try OnMessage(0x0200, this._cb_move, 0)
        try OnMessage(0x02A3, this._cb_leave, 0)
        if (this._main_hwnd)
            try DllCall("ShowWindow", "Ptr", this._main_hwnd, "Int", 0)
        if (this._sub_hwnd)
            try DllCall("ShowWindow", "Ptr", this._sub_hwnd, "Int", 0)
        try this._ReleaseFonts()
        try this._ReleaseFormats()
        try this._ReleaseIconCache()
        try this._ReleaseDib(this._dib_main)
        try this._ReleaseDib(this._dib_sub)
        if IsObject(this._main_gui) {
            try this._main_gui.Destroy()
        }
        if IsObject(this._sub_gui) {
            try this._sub_gui.Destroy()
        }
        this._main_gui := ""
        this._sub_gui := ""
        this._main_hwnd := 0
        this._sub_hwnd := 0
        if (this._runtime_acquired) {
            this._runtime_acquired := false
            try _GdipRuntime.Release()
        }
        this._visible := false
        this._main_shown := false
        this._submenu_shown := false
        this._submenu_visible := false
        this._main_hover := ""
        this._sub_hover := ""
    }
}
