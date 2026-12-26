#Requires AutoHotkey v2.0
#Include "..\..\Lib\HUD\DpiMonitorHelper.ahk"
#Include "..\..\Lib\HUD\GdipLayeredRenderer.ahk"
#Include "CatiaPathProbe.ahk"

; 备用宿主：当 _HudLayeredHost 不可用时使用（绝不裸调 Gui(）
class _AdvisorLayeredHost extends Gui {
    __New(options := "") {
        super.__New(options)
    }
}

; CATIA 选边智能推荐一级浮窗 + 二级相似边菜单
; 全程 WS_EX_LAYERED + WS_EX_NOACTIVATE + SWP_NOACTIVATE + SW_SHOWNOACTIVATE，零焦点抢占
class EdgeAdvisorHud {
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
        this._tip_active := false
        this._tip_last := ""
        this._mode := "single_edge"
        this._scope := "body"
        this._is_line := true
        this._status_text := ""
        this._angle_tol_deg := 5.0
        this._len_tol_mm := 0.1
        this._loop_state := { active: false, count_a: 0, max_a: 0, count_b: 0, max_b: 0, is_closed: false, stop_a: false, stop_b: false }
        this._edit_popup := ""
        this._edit_edit := ""
        this._edit_ctrl := 0
        this._edit_field := ""
        this._edit_pending := ""
        this._edit_open_timer_fn := ObjBindMethod(this, "_OpenEditPopupDeferred")
        this._graphic_dir := ""
        cfg_dir := ""
        if IsObject(cfg) {
            gd := this._CfgVal(cfg, "b27_graphic_dir", "")
            if (Trim(String(gd)) != "")
                cfg_dir := Trim(String(gd))
            a := this._CfgVal(cfg, "angle_tol_deg", 5.0)
            if IsNumber(a)
                this._angle_tol_deg := this._NormAngle(a, 5.0)
            l := this._CfgVal(cfg, "len_tol_mm", 0.1)
            if IsNumber(l)
                this._len_tol_mm := this._NormLen(l, 0.1)
        } else if (!IsObject(cfg) && Trim(String(cfg)) != "") {
            cfg_dir := Trim(String(cfg))
        }
        this._graphic_dir := CatiaPathProbe.ResolveGraphicDir(cfg_dir)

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
        this._cb_mouseact := ObjBindMethod(this, "_OnMouseActivate")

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
        this._ClearTip()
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
        return (IsObject(this._edit_popup) || IsObject(this._edit_pending)) ? true : false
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

    SetParams(angle_deg, len_mm, _unused := true) {
        if IsNumber(angle_deg)
            this._angle_tol_deg := this._NormAngle(angle_deg, this._angle_tol_deg)
        if IsNumber(len_mm)
            this._len_tol_mm := this._NormLen(len_mm, this._len_tol_mm)
        if (this._visible && this._submenu_shown)
            this._RedrawSubOnly()
    }

    SetLoopState(state_obj) {
        this._loop_state := this._NormLoopState(state_obj)
        if (this._visible && this._submenu_shown)
            this._RedrawSubOnly()
    }

    ClearSessionVisualState() {
        this._status_text := ""
        this._loop_state := this._NormLoopState("")
        if (this._visible && this._submenu_shown)
            this._RedrawSubOnly()
    }

    SetScope(_) {
        ; 兼容旧调用：范围切换 UI 已移除
        return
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
        d := CatiaPathProbe.ResolveGraphicDir(dir)
        if (d == "" || d == this._graphic_dir)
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
            this._ClearTip()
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

    _BoolVal(v, default := false) {
        if IsNumber(v)
            return v ? true : false
        if IsObject(v)
            return default
        s := StrLower(Trim(String(v)))
        if (s == "1" || s == "true" || s == "yes" || s == "on")
            return true
        if (s == "0" || s == "false" || s == "no" || s == "off" || s == "")
            return false
        return default
    }

    _NumVal(v, default := 0.0) {
        if IsNumber(v)
            return v + 0.0
        if IsObject(v)
            return default
        s := Trim(String(v))
        if RegExMatch(s, "^[+-]?(?:\d+(?:\.\d*)?|\.\d+)", &m)
            return m[0] + 0.0
        return default
    }

    _NormAngle(v, fallback := 5.0) {
        n := this._NumVal(v, fallback)
        if (n < 0)
            return 0.0
        if (n > 89)
            return 89.0
        return n
    }

    _NormLen(v, fallback := 0.1) {
        n := this._NumVal(v, fallback)
        if (n < 0)
            return -1
        if (n > 1000)
            return 1000.0
        return n
    }

    _NormLoopState(s) {
        out := { active: false, count_a: 0, max_a: 0, count_b: 0, max_b: 0, is_closed: false, stop_a: false, stop_b: false }
        if !IsObject(s) || (s is Array)
            return out
        out.active := this._BoolVal(this._StateVal(s, "active", false), false)
        out.count_a := Integer(Round(this._NumVal(this._StateVal(s, "count_a", 0), 0)))
        out.max_a := Integer(Round(this._NumVal(this._StateVal(s, "max_a", 0), 0)))
        out.count_b := Integer(Round(this._NumVal(this._StateVal(s, "count_b", 0), 0)))
        out.max_b := Integer(Round(this._NumVal(this._StateVal(s, "max_b", 0), 0)))
        out.is_closed := this._BoolVal(this._StateVal(s, "is_closed", false), false)
        out.stop_a := this._BoolVal(this._StateVal(s, "stop_a", false), false)
        out.stop_b := this._BoolVal(this._StateVal(s, "stop_b", false), false)
        if (out.count_a < 0)
            out.count_a := 0
        if (out.count_b < 0)
            out.count_b := 0
        if (out.max_a < 0)
            out.max_a := 0
        if (out.max_b < 0)
            out.max_b := 0
        return out
    }

    _MainTipFor(hit) {
        if (hit == "fillet")
            return "倒圆角"
        if (hit == "chamfer")
            return "斜角"
        return ""
    }

    _SetTip(text) {
        t := String(text)
        if (t == "")
            return
        if (this._tip_active && this._tip_last == t)
            return
        this._tip_active := true
        this._tip_last := t
        try ToolTip(t)
    }

    _ClearTip() {
        if (!this._tip_active)
            return
        this._tip_active := false
        this._tip_last := ""
        try ToolTip()
    }

    _UpdateTip(text) {
        if (text == "")
            this._ClearTip()
        else
            this._SetTip(text)
    }

    ; ---------------- 布局数据 ----------------

    _VisibleButtons() {
        all := [
            { id: "fillet", label: "", icon: "icons/normal/I_FilletEdge.bmp", fallback: "fillet", w: 34.0 },
            { id: "chamfer", label: "", icon: "icons/normal/I_Chamfer.bmp", fallback: "chamfer", w: 34.0 },
            { id: "similar", label: "相似边 ▸", icon: "icons/normal/I_Select.bmp", fallback: "similar", w: 98.0 }
        ]
        out := []
        for btn in all {
            if (this._mode == "multi_edge") {
                if (btn.id != "fillet" && btn.id != "chamfer")
                    continue
            } else if (this._mode == "dialog_edge") {
                if (btn.id != "similar")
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
                { id: "similar", label: "相似边", icon: "icons/normal/I_Parallel.bmp", fallback: "similar" },
                { id: "loop", label: "e1. Loop 首尾串接", icon: "icons/normal/I_Loop.bmp", fallback: "loop" },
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
        row_x := 8.0
        row_w := EdgeAdvisorHud.SUB_W - 16.0
        row_h := 26.0
        ctrl_x := 8.0
        ctrl_w := EdgeAdvisorHud.SUB_W - 16.0
        ctrl_h := 24.0
        group_gap := 6.0
        group_w := (ctrl_w - group_gap) / 2.0
        lay := {
            items: items,
            item_ys: [],
            row_x: row_x,
            row_w: row_w,
            row_h: row_h,
            ctrl_x: ctrl_x,
            ctrl_w: ctrl_w,
            ctrl_h: ctrl_h,
            group_w: group_w,
            group_gap: group_gap,
            show_params: this._is_line ? true : false,
            param_y: 0.0,
            loop_ctrl_y: 0.0,
            hint_y: 0.0,
            status_y: 0.0,
            h: 0.0
        }
        y := 8.0
        if (this._is_line) {
            ; 相似边主行
            lay.item_ys.Push(y)
            y += row_h + 4.0
            ; 阈值调节行（∠ / L）
            lay.param_y := y
            y += ctrl_h + 5.0
            ; e1 Loop 行
            lay.item_ys.Push(y)
            y += row_h + 4.0
            ; Loop A侧/B侧 控制行
            lay.loop_ctrl_y := y
            y += ctrl_h + 5.0
            ; e2 Ring 行
            lay.item_ys.Push(y)
            y += row_h + 5.0
        } else {
            for idx, item in items {
                lay.item_ys.Push(y)
                y += row_h + 4.0
            }
            ; curve_loop 行下方的 A侧/B侧 控制行
            lay.loop_ctrl_y := y
            y += ctrl_h + 5.0
        }
        lay.hint_y := y
        y += 16.0
        lay.status_y := y + 3.0
        y += 20.0
        lay.h := y + 8.0
        return lay
    }

    ; ---------------- 渲染主流程 ----------------

    _ComputeSubmenuRect(sub_w, sub_h, scale) {
        wa := this._work_area
        if !IsObject(wa)
            wa := DpiMonitorHelper.GetWorkAreaAtPoint(this._main_rect.x, this._main_rect.y)
        mr := this._main_rect
        gap := Round(2 * scale)
        margin := Round(2 * scale)
        ; 优先对齐到「相似边 ▸」按钮正下方贴边展开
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
        this._similar_btn_rect := { x: 0, y: 0, w: 0, h: 0 }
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
            if (btn.label == "") {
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

        row_x := Round(lay.row_x * scale)
        row_w := Round(lay.row_w * scale)
        row_h := Round(lay.row_h * scale)
        isz := Round(18 * scale)

        for idx, item in lay.items {
            ry := Round(lay.item_ys[idx] * scale)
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
            ix := row_x + Round(8 * scale)
            iy := ry + Round((row_h - isz) / 2)
            this._DrawIcon(gfx, item.icon, item.fallback, ix, iy, isz, fg)
            tx := row_x + Round(32 * scale)
            tw := row_w - Round(38 * scale)
            this._DrawText(gfx, item.label, this._font_text, tx, ry, tw, row_h, this._fmt_near, fg)
            this._sub_hits.Push({ kind: "mode", id: item.id, x: row_x, y: ry, w: row_w, h: row_h })
        }

        if (lay.show_params) {
            py := Round(lay.param_y * scale)
            ph := Round(lay.ctrl_h * scale)
            this._PaintParamGroup(gfx, lay, lay.ctrl_x, py, ph, scale, "angle", "∠")
            this._PaintParamGroup(gfx, lay, lay.ctrl_x + lay.group_w + lay.group_gap, py, ph, scale, "len", "L")
        }

        lpy := Round(lay.loop_ctrl_y * scale)
        lph := Round(lay.ctrl_h * scale)
        this._PaintLoopGroup(gfx, lay, lay.ctrl_x, lpy, lph, scale, "a", "A侧")
        this._PaintLoopGroup(gfx, lay, lay.ctrl_x + lay.group_w + lay.group_gap, lpy, lph, scale, "b", "B侧")

        ; 底部提示 + 动态状态行
        hint_y := Round(lay.hint_y * scale)
        this._DrawText(gfx, "点击替换选区 | Shift+点击追加", this._font_small, Round(12 * scale), hint_y, Round((EdgeAdvisorHud.SUB_W - 24) * scale), Round(16 * scale), this._fmt_near, 0xFF59627E)

        status := (this._status_text != "") ? this._status_text : "请选择相似边匹配模式"
        status_fg := 0xFF255D9E
        if (InStr(status, "失败") || InStr(status, "超限") || InStr(status, "超时") || InStr(status, "异常"))
            status_fg := 0xFFB03A2E
        status_y := Round(lay.status_y * scale)
        this._DrawText(gfx, "● " . status, this._font_bold, Round(12 * scale), status_y, Round((EdgeAdvisorHud.SUB_W - 22) * scale), Round(20 * scale), this._fmt_near, status_fg)
    }

    _PaintParamGroup(gfx, lay, gx_logical, py, ph, scale, field, label) {
        gx := Round(gx_logical * scale)
        gw := Round(lay.group_w * scale)
        lbl_w := Round(18 * scale)
        btn_w := Round(20 * scale)
        gap := Round(2 * scale)
        dec_x := gx + lbl_w
        plus_x := gx + gw - btn_w
        val_x := dec_x + btn_w + gap
        val_w := Max(Round(20 * scale), plus_x - gap - val_x)
        is_angle := (field == "angle")

        this._DrawText(gfx, label, this._font_bold, gx, py, lbl_w, ph, this._fmt_center, 0xFF2A3555)

        dec_enabled := true
        inc_enabled := true
        if (is_angle) {
            dec_enabled := (this._angle_tol_deg > 0)
            inc_enabled := (this._angle_tol_deg < 89)
        } else {
            dec_enabled := (this._len_tol_mm >= 0)
            inc_enabled := (this._len_tol_mm < 1000)
        }
        dec_tip := ""
        inc_tip := ""
        if (is_angle) {
            dec_tip := dec_enabled ? "∠ −1°" : "已是最小值 0°"
            inc_tip := inc_enabled ? "∠ +1°" : "已达上限 89°"
        } else {
            dec_tip := dec_enabled ? "L −1mm" : "已是不限长度"
            inc_tip := inc_enabled ? "L +1mm" : "已达上限 1000mm"
        }
        dec_hov := (this._sub_hover == ("param:" . field . "_dec"))
        inc_hov := (this._sub_hover == ("param:" . field . "_inc"))
        this._DrawMiniBtn(gfx, dec_x, py, btn_w, ph, "−", dec_hov, dec_enabled, false, scale)
        this._DrawMiniBtn(gfx, plus_x, py, btn_w, ph, "+", inc_hov, inc_enabled, false, scale)

        val_text := ""
        val_tip := ""
        if (is_angle) {
            val_text := this._FormatNumShort(this._angle_tol_deg) . "°"
            val_tip := "∠: 0=最高精度, 上限89°"
        } else {
            if (this._len_tol_mm < 0)
                val_text := "不限"
            else
                val_text := this._FormatNumShort(this._len_tol_mm) . "mm"
            val_tip := "L: -1=不限, 0=最高精度, 上限1000mm"
        }
        val_hov := (this._sub_hover == ("param:" . field . "_val"))
        editing := (this._edit_field == field && IsObject(this._edit_popup))
        this._DrawValueCapsule(gfx, val_x, py, val_w, ph, val_text, val_hov, editing, true, scale)

        this._sub_hits.Push({ kind: "param", id: field . "_dec", enabled: dec_enabled, x: dec_x, y: py, w: btn_w, h: ph, tip: dec_tip })
        this._sub_hits.Push({ kind: "param", id: field . "_val", enabled: true, x: val_x, y: py, w: val_w, h: ph, tip: val_tip })
        this._sub_hits.Push({ kind: "param", id: field . "_inc", enabled: inc_enabled, x: plus_x, y: py, w: btn_w, h: ph, tip: inc_tip })
    }

    _PaintLoopGroup(gfx, lay, gx_logical, py, ph, scale, side, label) {
        gx := Round(gx_logical * scale)
        gw := Round(lay.group_w * scale)
        lbl_w := Round(26 * scale)
        btn_w := Round(20 * scale)
        gap := Round(2 * scale)
        dec_x := gx + lbl_w
        plus_x := gx + gw - btn_w
        cnt_x := dec_x + btn_w + gap
        cnt_w := Max(Round(24 * scale), plus_x - gap - cnt_x)

        info := this._LoopSideInfo(side)
        active := info.active ? true : false
        closed_full := info.closed_full ? true : false
        lbl_fg := active ? 0xFF2A3555 : 0xFF9AA3B8
        this._DrawText(gfx, label, this._font_small, gx, py, lbl_w, ph, this._fmt_center, lbl_fg)

        dec_hov := (this._sub_hover == ("loop:" . side . "_dec"))
        inc_hov := (this._sub_hover == ("loop:" . side . "_inc"))
        this._DrawMiniBtn(gfx, dec_x, py, btn_w, ph, "−", dec_hov, info.can_dec, active && info.can_dec, scale)
        this._DrawMiniBtn(gfx, plus_x, py, btn_w, ph, "+", inc_hov, info.can_inc, active && info.can_inc, scale)

        cnt_text := ""
        if (!active)
            cnt_text := "-/-"
        else if (closed_full)
            cnt_text := "闭环 " . info.count . "/" . info.max
        else
            cnt_text := info.count . "/" . info.max
        pr := Round(ph / 2)
        if (!active) {
            this._FillRoundRect(gfx, cnt_x, py, cnt_w, ph, pr, 0xFFF1F3F8)
            this._StrokeRoundRect(gfx, cnt_x, py, cnt_w, ph, pr, 0xFFC4C9D7, Max(1, Round(1 * scale)))
            cnt_fg := 0xFF9AA3B8
        } else if (closed_full) {
            this._FillRoundRect(gfx, cnt_x, py, cnt_w, ph, pr, 0xFFFFF3DA)
            this._StrokeRoundRect(gfx, cnt_x, py, cnt_w, ph, pr, 0xFFD79A3A, Max(1, Round(1 * scale)))
            cnt_fg := 0xFF8A5A10
        } else if (info.count > 0) {
            this._FillRoundRect(gfx, cnt_x, py, cnt_w, ph, pr, 0xFFDCE9FB)
            this._StrokeRoundRect(gfx, cnt_x, py, cnt_w, ph, pr, 0xFF6F93C4, Max(1, Round(1 * scale)))
            cnt_fg := 0xFF1F4E8C
        } else {
            this._FillRoundRect(gfx, cnt_x, py, cnt_w, ph, pr, 0xFFEDF0F7)
            this._StrokeRoundRect(gfx, cnt_x, py, cnt_w, ph, pr, 0xFFA7AEC4, Max(1, Round(1 * scale)))
            cnt_fg := 0xFF33405F
        }
        this._DrawText(gfx, cnt_text, this._font_small, cnt_x, py, cnt_w, ph, this._fmt_center, cnt_fg)

        dec_tip := ""
        if (!active)
            dec_tip := "Loop 未激活"
        else if (info.count <= 0)
            dec_tip := "已是最小（0）"
        this._sub_hits.Push({ kind: "loop", id: side . "_dec", side: side, delta: -1, enabled: info.can_dec, x: dec_x, y: py, w: btn_w, h: ph, tip: dec_tip })
        this._sub_hits.Push({ kind: "loop", id: side . "_inc", side: side, delta: 1, enabled: info.can_inc, x: plus_x, y: py, w: btn_w, h: ph, tip: info.inc_tip })
    }

    _DrawMiniBtn(gfx, x, y, w, h, label, hovered, enabled, emphasis, scale) {
        pr := Round(3 * scale)
        if (!enabled) {
            this._FillRoundRect(gfx, x, y, w, h, pr, 0xFFF1F3F8)
            this._StrokeRoundRect(gfx, x, y, w, h, pr, 0xFFC4C9D7, Max(1, Round(1 * scale)))
            fg := 0xFFA6AEC0
        } else if (hovered) {
            this._FillRoundRectGradient(gfx, x, y, w, h, pr, 0xFF4B82C4, 0xFF2D5C9B)
            this._StrokeRoundRect(gfx, x, y, w, h, pr, 0xFF234A7D, Max(1, Round(1 * scale)))
            fg := 0xFFFFFFFF
        } else if (emphasis) {
            this._FillRoundRectGradient(gfx, x, y, w, h, pr, 0xFFE1EDFB, 0xFFCEDBEF)
            this._StrokeRoundRect(gfx, x, y, w, h, pr, 0xFF7A9CCB, Max(1, Round(1 * scale)))
            fg := 0xFF1F4E8C
        } else {
            this._FillRoundRect(gfx, x, y, w, h, pr, 0xFFEDF0F7)
            this._StrokeRoundRect(gfx, x, y, w, h, pr, 0xFFA7AEC4, Max(1, Round(1 * scale)))
            fg := 0xFF33405F
        }
        this._DrawText(gfx, label, this._font_text, x, y, w, h, this._fmt_center, fg)
    }

    _DrawValueCapsule(gfx, x, y, w, h, text, hovered, active, enabled, scale) {
        pr := Round(h / 2)
        if (!enabled) {
            this._FillRoundRect(gfx, x, y, w, h, pr, 0xFFF1F3F8)
            this._StrokeRoundRect(gfx, x, y, w, h, pr, 0xFFC4C9D7, Max(1, Round(1 * scale)))
            fg := 0xFF9AA3B8
        } else if (active) {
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

    _LoopActive() {
        st := this._loop_state
        if !IsObject(st)
            return false
        if !st.active
            return false
        if (st.max_a <= 0 || st.max_b <= 0)
            return false
        return true
    }

    _LoopSideInfo(side) {
        st := this._loop_state
        active := this._LoopActive()
        maxv := 0
        cnt := 0
        stop := false
        if IsObject(st) {
            if (side == "a") {
                maxv := st.max_a
                cnt := st.count_a
                stop := st.stop_a
            } else {
                maxv := st.max_b
                cnt := st.count_b
                stop := st.stop_b
            }
        }
        if (cnt < 0)
            cnt := 0
        closed_full := (active && st.is_closed && cnt >= maxv) ? true : false
        can_dec := (active && cnt > 0) ? true : false
        can_inc := false
        inc_tip := ""
        if (!active) {
            inc_tip := "Loop 未激活"
        } else if (cnt >= maxv) {
            can_inc := false
            inc_tip := st.is_closed ? "闭环：不可继续 +" : "已达最大延伸数"
        } else if (stop) {
            can_inc := false
            inc_tip := "该侧已停止扩展"
        } else {
            can_inc := true
        }
        return { active: active, count: cnt, max: maxv, stop: stop, can_dec: can_dec, can_inc: can_inc, closed_full: closed_full, inc_tip: inc_tip }
    }

    _FormatNumShort(v) {
        s := Format("{:.4f}", v + 0.0)
        s := RTrim(s, "0")
        if (SubStr(s, -1) == ".")
            s := SubStr(s, 1, -1)
        if (s == "-0" || s == "")
            s := "0"
        return s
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

    ; ---------------- 图标（CATIA BMP 缓存 + 精确透明抠色 + 矢量降级） ----------------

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
            if (this._graphic_dir == "")
                break
            full := RTrim(this._graphic_dir, "\/") . "\" . this._ResolveRelPath(cand)
            if !FileExist(full)
                continue
            bmp := 0
            st := DllCall("gdiplus\GdipCreateBitmapFromFile", "WStr", full, "Ptr*", &bmp)
            if (st != 0 || !bmp)
                continue
            w := 0
            h := 0
            DllCall("gdiplus\GdipGetImageWidth", "Ptr", bmp, "UInt*", &w)
            DllCall("gdiplus\GdipGetImageHeight", "Ptr", bmp, "UInt*", &h)
            if (w <= 0 || h <= 0) {
                try DllCall("gdiplus\GdipDisposeImage", "Ptr", bmp)
                continue
            }
            key_argb := 0
            st_px := DllCall("gdiplus\GdipBitmapGetPixel", "Ptr", bmp, "Int", 0, "Int", 0, "UInt*", &key_argb)
            if (st_px != 0) {
                try DllCall("gdiplus\GdipDisposeImage", "Ptr", bmp)
                continue
            }
            ; 采样校验：若整张图只剩 (0,0) 底色（空白/全透明键色），视为无效并尝试下一候选/矢量兜底
            if this._IsBlankKeyedBitmap(bmp, w, h, key_argb) {
                try DllCall("gdiplus\GdipDisposeImage", "Ptr", bmp)
                continue
            }
            attrs := 0
            st_attr := DllCall("gdiplus\GdipCreateImageAttributes", "Ptr*", &attrs)
            if (st_attr == 0 && attrs) {
                DllCall("gdiplus\GdipSetImageAttributesWrapMode", "Ptr", attrs, "Int", 3, "UInt", 0, "Int", 0)
                ; 精确单色透明：low == high == (0,0) 像素色，仅抠除背景底色，不吞掉浅色前景
                st_key := DllCall("gdiplus\GdipSetImageAttributesColorKeys", "Ptr", attrs, "Int", 1, "Int", 1, "UInt", key_argb, "UInt", key_argb)
                if (st_key != 0) {
                    try DllCall("gdiplus\GdipDisposeImageAttributes", "Ptr", attrs)
                    attrs := 0
                }
            }
            entry := { bmp: bmp, attrs: attrs, w: w, h: h, ok: true }
            break
        }
        this._icon_cache[rel] := entry
        return entry
    }

    _IsBlankKeyedBitmap(bmp, w, h, key_argb) {
        if (w < 2 || h < 2)
            return true
        if (w * h <= 4096) {
            y := 0
            while (y < h) {
                x := 0
                while (x < w) {
                    c := 0
                    st := DllCall("gdiplus\GdipBitmapGetPixel", "Ptr", bmp, "Int", x, "Int", y, "UInt*", &c)
                    if (st != 0)
                        return false
                    if (c != key_argb)
                        return false
                    x += 1
                }
                y += 1
            }
            return true
        }
        grid := 17
        Loop grid {
            iy := A_Index - 1
            py := Integer(Round(iy * (h - 1) / (grid - 1)))
            Loop grid {
                ix := A_Index - 1
                px := Integer(Round(ix * (w - 1) / (grid - 1)))
                c := 0
                st := DllCall("gdiplus\GdipBitmapGetPixel", "Ptr", bmp, "Int", px, "Int", py, "UInt*", &c)
                if (st != 0)
                    return false
                if (c != key_argb)
                    return false
            }
        }
        return true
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

    _OnMouseActivate(wParam, lParam, msg, hwnd) {
        if (this._destroyed)
            return
        if (hwnd == this._main_hwnd || hwnd == this._sub_hwnd)
            return 3
        return
    }

    _OnLButtonDown(wParam, lParam, msg, hwnd) {
        if (this._destroyed)
            return
        if (hwnd != this._main_hwnd && hwnd != this._sub_hwnd)
            return
        if (hwnd == this._main_hwnd) {
            this._CloseEditPopup()
            this._ClearTip()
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
            } else {
                this._CancelSubHide()
                this._submenu_pinned := false
                this._InvokeCallback("on_command", hit)
            }
            return 1
        }
        if (hwnd == this._sub_hwnd) {
            this._CloseEditPopup()
            this._ClearTip()
            pt := this._ClientXYFromLParam(lParam)
            hit := this._HitTestSub(pt.x, pt.y)
            if !IsObject(hit)
                return 0
            if (hit.kind == "mode") {
                is_shift := ((Integer(wParam) & 0x0004) != 0)
                this._InvokeCallback("on_similar_mode", hit.id, is_shift)
            } else if (hit.kind == "param") {
                this._OnParamHitClick(hit)
            } else if (hit.kind == "loop") {
                enabled := this._BoolVal(this._StateVal(hit, "enabled", false), false)
                delta := Integer(this._NumVal(this._StateVal(hit, "delta", 0), 0))
                side := String(this._StateVal(hit, "side", ""))
                if (enabled && delta != 0 && (side == "a" || side == "b"))
                    this._InvokeCallback("on_loop_step", side, delta)
            }
            return 1
        }
        return
    }

    _OnParamHitClick(hit) {
        if !this._BoolVal(this._StateVal(hit, "enabled", true), true)
            return
        id := String(this._StateVal(hit, "id", ""))
        if (id == "angle_dec") {
            this._StepAngle(-1)
        } else if (id == "angle_inc") {
            this._StepAngle(1)
        } else if (id == "angle_val") {
            this._BeginParamEdit("angle", hit, this._FormatNumShort(this._angle_tol_deg))
        } else if (id == "len_dec") {
            this._StepLen(-1)
        } else if (id == "len_inc") {
            this._StepLen(1)
        } else if (id == "len_val") {
            this._BeginParamEdit("len", hit, this._FormatNumShort(this._len_tol_mm))
        }
    }

    _StepAngle(delta) {
        cur := this._angle_tol_deg + 0.0
        nxt := cur + delta
        if (nxt < 0)
            nxt := 0.0
        else if (nxt > 89)
            nxt := 89.0
        nxt := Round(nxt, 6)
        if (nxt == cur)
            return
        this._angle_tol_deg := nxt
        this._InvokeCallback("on_param_change", "angle_tol_deg", nxt)
        if (this._visible && this._submenu_shown)
            this._RedrawSubOnly()
    }

    _StepLen(delta) {
        cur := this._len_tol_mm + 0.0
        nxt := cur
        if (delta < 0) {
            if (cur <= 0)
                nxt := -1
            else {
                nxt := cur - 1
                if (nxt < 0)
                    nxt := -1
            }
        } else {
            if (cur < 0)
                nxt := 0.0
            else {
                nxt := cur + 1
                if (nxt > 1000)
                    nxt := 1000.0
            }
        }
        if IsFloat(nxt)
            nxt := Round(nxt, 6)
        if (nxt == cur)
            return
        this._len_tol_mm := nxt
        this._InvokeCallback("on_param_change", "len_tol_mm", nxt)
        if (this._visible && this._submenu_shown)
            this._RedrawSubOnly()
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
                this._UpdateTip(this._MainTipFor(hit))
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
                tip := IsObject(hit) ? String(this._StateVal(hit, "tip", "")) : ""
                this._UpdateTip(tip)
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
            this._ClearTip()
            if (this._main_hover != "") {
                this._main_hover := ""
                if (this._visible)
                    this._RedrawMainOnly()
            }
        } else if (hwnd == this._sub_hwnd) {
            this._ClearTip()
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
        this._edit_pending := { field: field, chip: chip, text: initial_text }
        try SetTimer(this._edit_open_timer_fn, -1)
    }

    _OpenEditPopupDeferred() {
        pending := this._edit_pending
        this._edit_pending := ""
        if !IsObject(pending)
            return
        if (this._destroyed || !this._visible || !this._submenu_shown)
            return
        this._CloseEditPopup()
        sr := this._sub_rect
        chip := pending.chip
        sw := Max(50, Integer(chip.w))
        sh := Max(24, Integer(chip.h))
        sx := sr.x + Integer(chip.x)
        sy := sr.y + Integer(chip.y)
        if (sx + sw > sr.x + sr.w)
            sx := Max(sr.x, sr.x + sr.w - sw)
        opts := "-Caption +ToolWindow +AlwaysOnTop +Border -DPIScale"
        try {
            pop := _AdvisorLayeredHost(opts)
            pop.MarginX := 0
            pop.MarginY := 0
            ed := pop.Add("Edit", "x0 y0 w" . sw . " h" . sh . " -WantReturn -Multi Center", pending.text)
            ed.SetFont("s10", "Microsoft YaHei UI")
            this._edit_popup := pop
            this._edit_edit := ed
            this._edit_ctrl := ed.Hwnd
            this._edit_field := pending.field
            pop.Show("x" . sx . " y" . sy . " w" . sw . " h" . sh)
            try WinActivate("ahk_id " . pop.Hwnd)
            try DllCall("SetForegroundWindow", "Ptr", pop.Hwnd)
            try ed.Focus()
            try DllCall("SetFocus", "Ptr", ed.Hwnd)
            try DllCall("SendMessage", "Ptr", ed.Hwnd, "UInt", 0x00B1, "Ptr", 0, "Ptr", -1)
            OnMessage(0x0100, this._cb_edit_key)
            OnMessage(0x0008, this._cb_edit_blur)
        } catch as e {
            this._CloseEditPopup()
        }
    }

    _CloseEditPopup() {
        had_field := (this._edit_field != "")
        try SetTimer(this._edit_open_timer_fn, 0)
        this._edit_pending := ""
        try OnMessage(0x0100, this._cb_edit_key, 0)
        try OnMessage(0x0008, this._cb_edit_blur, 0)
        pop := this._edit_popup
        this._edit_popup := ""
        this._edit_edit := ""
        this._edit_ctrl := 0
        this._edit_field := ""
        if IsObject(pop)
            try pop.Destroy()
        if (had_field && !this._destroyed && !this._released && this._visible && this._submenu_shown)
            this._RedrawSubOnly()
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
            if (val < 0)
                return
            if (val > 89)
                val := 89.0
            this._angle_tol_deg := val
            this._InvokeCallback("on_param_change", "angle_tol_deg", val)
        } else if (field == "len") {
            if (val < 0)
                val := -1
            else if (val > 1000)
                val := 1000.0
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
        if (hwnd != this._edit_ctrl && hwnd != pop_hwnd)
            return
        nf := Integer(wParam)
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
        OnMessage(0x0021, this._cb_mouseact)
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
        try SetTimer(this._edit_open_timer_fn, 0)
        this._edit_pending := ""
        try this._CloseEditPopup()
        try this._ClearTip()
        try OnMessage(0x0201, this._cb_down, 0)
        try OnMessage(0x0200, this._cb_move, 0)
        try OnMessage(0x02A3, this._cb_leave, 0)
        try OnMessage(0x0021, this._cb_mouseact, 0)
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
