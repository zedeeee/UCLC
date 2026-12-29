#Requires AutoHotkey v2.0
#Include DpiMonitorHelper.ahk
#Include "..\..\src\shell\overlay\LayeredOverlayHost.ahk"
; GdipLayeredRenderer.ahk — AHK v2 + GDI+ (DIB BitBlt) + Win11 DWM 原生圆角/阴影 + 双独立窗口
; Window A（输入框胶囊）默认 50% 不透明（input_alpha 可配，默认 128）；Window B（候选列表面板）独立整窗半透明（list_alpha 默认 13），
; 悬停时双窗同步提亮至 hover_alpha（默认 255）。零新增外部 DLL；支持 SetTextHint(2/5) 文字渲染模式；双窗均保持 100% 鼠标穿透。
; 底层 GDI+/DIB/DWM/LWA 窗口、GDI+ 资源缓存与绘制基元统一委托 LayeredOverlayHost.ahk。

class GdipLayeredRenderer {
    static LOGICAL_WIDTH := 480
    static BOTTOM_LOGICAL_WIDTH := 640
    static BOTTOM_INPUT_HEIGHT := 38
    static VISIBLE_ROWS := 8
    static ROW_H_FIRST := 23
    static ROW_H_REST := 21
    static LIST_TOP_PAD := 2
    static LIST_BOTTOM_BAR_H := 0
    static INPUT_GAP := 4

    input_render_count {
        get {
            return IsObject(this._win_in) ? this._win_in.GetRenderCount() : 0
        }
    }

    list_render_count {
        get {
            return IsObject(this._win_list) ? this._win_list.GetRenderCount() : 0
        }
    }

    input_gui {
        get {
            return IsObject(this._win_in) ? this._win_in.Gui() : ""
        }
    }

    list_gui {
        get {
            return IsObject(this._win_list) ? this._win_list.Gui() : ""
        }
    }

    __New(cfg := "") {
        this._destroyed := false
        this._visible := false
        this._input_visible := false
        this._list_visible := false

        this._win_in := ""
        this._win_list := ""
        this._res := ""

        this._last_in_rect := { x: 0, y: 0, w: 0, h: 0 }
        this._last_list_rect := { x: 0, y: 0, w: 0, h: 0 }
        this._last_list_state := ""

        this._res_scale := -1.0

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

        this._click_through := true
        this._font_size := 12
        this._text_hint := 5
        this._last_state := ""
        this._last_rect := ""
        this._last_scale := 1.0
        this._last_input_scene := ""

        this._dock_mode := "cursor"
        this._cursor_input_alpha := 128
        this._cursor_alpha_idle := 13
        this._cursor_alpha_hover := 255
        this._bottom_input_alpha := 165 ; 255 - 90
        this._bottom_alpha_idle := 55   ; 255 - 200
        this._bottom_alpha_hover := 245 ; 255 - 10
        this._last_dwm_mode := ""

        ; 输入框默认不透明 alpha 128（对应透明度 127）；列表默认 13（对应透明度 242）；移入联合包围盒 (+4px) 双窗同步升至 hover_alpha（默认 255）
        this._input_alpha := 128
        this._input_cur_alpha := 128
        this._alpha_idle := 13
        this._alpha_hover := 255
        this._cur_alpha := 13
        this._target_alpha := 13
        this._anim_start_alpha := 13
        this._anim_start_in_alpha := 128
        this._anim_target_in_alpha := 128
        this._anim_start_tick := 0
        this._anim_duration_ms := 150
        this._is_hovered := false
        this._preview_hover_forced := false
        this._hover_timer_active := false
        this._anim_timer_active := false
        this._hover_timer := WeakCallback(this, "_PollHover")
        this._anim_timer := WeakCallback(this, "_StepFade")

        ; 悬停跟随高亮回调与光标位置记忆
        this.on_hover_item := ""
        this._last_hover_pt := { x: -999999, y: -999999 }
        this._last_hover_abs := 0

        this.dwm_corner_hr := -1
        this.dwm_border_hr := -1
        this.hwnd := 0
        this.gui := ""
        this.input_hwnd := 0
        this.list_hwnd := 0

        this.ApplyAppearance(cfg)

        try {
            this._res := GdipResourceCache()
        } catch as e {
            throw Error("GdipLayeredRenderer: GDI+ 资源初始化失败: " . e.Message)
        }

        is_bottom := (this._dock_mode == "bottom")
        dwm_mode := is_bottom ? "square" : "round"
        dwm_border := is_bottom ? 0xFFFFFFFE : 0x00997D7D
        try {
            this._win_in := LayeredOverlayWindow({ present_mode: "lwa", click_through: true, alpha: this._input_alpha, dwm_mode: dwm_mode, dwm_border_color: dwm_border })
            this._win_list := LayeredOverlayWindow({ present_mode: "lwa", click_through: true, alpha: this._alpha_idle, dwm_mode: dwm_mode, dwm_border_color: dwm_border })
            this.input_hwnd := this._win_in.Hwnd()
            this.list_hwnd := this._win_list.Hwnd()
        } catch as e {
            this._DisposeAll()
            this.input_hwnd := 0
            this.list_hwnd := 0
            throw Error("GdipLayeredRenderer: 宿主窗口创建失败: " . e.Message)
        }

        ; 兼容别名：Window A 同时暴露 gui / hwnd
        this.gui := this.input_gui
        this.hwnd := this.input_hwnd

        this._SyncDwmResults()
        this._last_dwm_mode := is_bottom ? "bottom" : "cursor"

        this.SetClickThrough(true)

        this._ApplyInputAlpha()
        this._ApplyListAlpha(this._alpha_idle)
    }

    __Delete() {
        try this.Destroy()
    }

    _DisposeAll() {
        if IsObject(this._res) {
            try this._res.DisposeAll()
            this._res := ""
        }
        if IsObject(this._win_in) {
            try this._win_in.Destroy()
            this._win_in := ""
        }
        if IsObject(this._win_list) {
            try this._win_list.Destroy()
            this._win_list := ""
        }
    }

    _SyncDwmResults() {
        r := { corner: -1, border: -1 }
        if IsObject(this._win_in)
            r := this._win_in.GetDwmResults()
        this.dwm_corner_hr := r.corner
        this.dwm_border_hr := r.border
    }

    _ApplyDwmMode(is_bottom) {
        is_bottom := is_bottom ? true : false
        mode := is_bottom ? "square" : "round"
        border := is_bottom ? 0xFFFFFFFE : 0x00997D7D
        if IsObject(this._win_in)
            this._win_in.SetDwmMode(mode, border)
        if IsObject(this._win_list)
            this._win_list.SetDwmMode(mode, border)
        this._SyncDwmResults()
        this._last_dwm_mode := is_bottom ? "bottom" : "cursor"
    }

    _NormalizeDockMode(mode) {
        return (StrLower(Trim(String(mode))) == "bottom") ? "bottom" : "cursor"
    }

    GetMeta() {
        return {
            name: "GDI+ DWM-Dual",
            dock_mode: this._dock_mode,
            input_hwnd: this.input_hwnd,
            list_hwnd: this.list_hwnd,
            hwnd: this.hwnd,
            input_alpha: this._input_alpha,
            list_idle_alpha: this._alpha_idle,
            list_hover_alpha: this._alpha_hover,
            dwm_corner_hr: this.dwm_corner_hr,
            text_hint: this._text_hint,
            font_size: this._font_size,
            in_render_count: this.input_render_count,
            list_render_count: this.list_render_count
        }
    }

    GetLayoutMetrics() {
        return {
            dock_mode: this._dock_mode,
            logical_width: (this._dock_mode == "bottom") ? GdipLayeredRenderer.BOTTOM_LOGICAL_WIDTH : GdipLayeredRenderer.LOGICAL_WIDTH,
            visible_rows: GdipLayeredRenderer.VISIBLE_ROWS,
            row_h_first: GdipLayeredRenderer.ROW_H_FIRST,
            row_h_rest: GdipLayeredRenderer.ROW_H_REST,
            list_top_pad: GdipLayeredRenderer.LIST_TOP_PAD,
            list_bottom_bar_h: GdipLayeredRenderer.LIST_BOTTOM_BAR_H,
            input_gap: (this._dock_mode == "bottom") ? 0 : GdipLayeredRenderer.INPUT_GAP,
            input_height: this.ComputeInputLogicalHeight(false),
            font_scale: this._font_size / 12.0,
            input_alpha: this._input_alpha,
            list_idle_alpha: this._alpha_idle,
            hover_alpha: this._alpha_hover,
            text_hint: this._text_hint,
            hover_active: this._is_hovered ? true : false,
            anim_active: this._anim_timer_active ? true : false
        }
    }

    GetWindowRects() {
        return {
            input: {
                x: this._last_in_rect.x,
                y: this._last_in_rect.y,
                w: this._last_in_rect.w,
                h: this._last_in_rect.h,
                visible: this._input_visible
            },
            list: {
                x: this._last_list_rect.x,
                y: this._last_list_rect.y,
                w: this._last_list_rect.w,
                h: this._last_list_rect.h,
                visible: this._list_visible
            }
        }
    }

    GetTextHint() {
        return this._text_hint
    }

    SetTextHint(hint) {
        h := (Integer(hint) == 2) ? 2 : 5
        if (h == this._text_hint)
            return { hint: this._text_hint }
        this._text_hint := h
        if (this._visible)
            this._RedrawVisibleFromCache()
        return { hint: this._text_hint }
    }

    GetAlphaState() {
        return {
            cur_alpha: this._cur_alpha,
            target_alpha: this._target_alpha,
            alpha_idle: this._alpha_idle,
            alpha_hover: this._alpha_hover,
            is_hovered: this._is_hovered,
            input_cur_alpha: this._input_cur_alpha,
            input_alpha: this._input_alpha
        }
    }

    GetHwnd() {
        return this.input_hwnd
    }

    SetHoverCallback(fn) {
        this.on_hover_item := fn
    }

    _CfgGet(cfg, key, default := "") {
        if !(cfg is Object)
            return default
        if (cfg is Map) {
            if cfg.Has(key)
                return cfg[key]
            return default
        }
        if cfg.HasProp(key)
            return cfg.%key%
        return default
    }

    ApplyAppearance(cfg) {
        if (this._destroyed)
            return false
        if !(cfg is Object)
            return false

        font_size := this._font_size
        text_hint := this._text_hint
        dock_mode := this._dock_mode
        cursor_input_alpha := this._cursor_input_alpha
        cursor_alpha_idle := this._cursor_alpha_idle
        cursor_alpha_hover := this._cursor_alpha_hover
        bottom_input_alpha := this._bottom_input_alpha
        bottom_alpha_idle := this._bottom_alpha_idle
        bottom_alpha_hover := this._bottom_alpha_hover

        v := this._CfgGet(cfg, "font_size", "")
        if (v != "" && IsNumber(v))
            font_size := Max(10, Min(18, Integer(Round(v))))
        v := this._CfgGet(cfg, "dock_mode", "")
        if (Trim(String(v)) != "")
            dock_mode := this._NormalizeDockMode(v)
        v := this._CfgGet(cfg, "input_alpha", "")
        if (v != "" && IsNumber(v))
            cursor_input_alpha := Max(0, Min(255, Integer(Round(v))))
        v := this._CfgGet(cfg, "list_alpha", "")
        if (v != "" && IsNumber(v))
            cursor_alpha_idle := Max(0, Min(255, Integer(Round(v))))
        v := this._CfgGet(cfg, "hover_alpha", "")
        if (v != "" && IsNumber(v))
            cursor_alpha_hover := Max(0, Min(255, Integer(Round(v))))
        v := this._CfgGet(cfg, "bottom_input_alpha", "")
        if (v != "" && IsNumber(v))
            bottom_input_alpha := Max(0, Min(255, Integer(Round(v))))
        v := this._CfgGet(cfg, "bottom_list_alpha", "")
        if (v != "" && IsNumber(v))
            bottom_alpha_idle := Max(0, Min(255, Integer(Round(v))))
        v := this._CfgGet(cfg, "bottom_hover_alpha", "")
        if (v != "" && IsNumber(v))
            bottom_alpha_hover := Max(0, Min(255, Integer(Round(v))))
        v := this._CfgGet(cfg, "text_hint", "")
        if (v != "" && IsNumber(v))
            text_hint := (Integer(v) == 2) ? 2 : 5

        font_changed := (font_size != this._font_size)
        hint_changed := (text_hint != this._text_hint)
        dock_changed := (dock_mode != this._dock_mode)
        this._font_size := font_size
        this._text_hint := text_hint
        this._dock_mode := dock_mode
        this._cursor_input_alpha := cursor_input_alpha
        this._cursor_alpha_idle := cursor_alpha_idle
        this._cursor_alpha_hover := cursor_alpha_hover
        this._bottom_input_alpha := bottom_input_alpha
        this._bottom_alpha_idle := bottom_alpha_idle
        this._bottom_alpha_hover := bottom_alpha_hover

        ; 活动 alpha 镜像随 dock_mode 切换
        if (this._dock_mode == "bottom") {
            this._input_alpha := this._bottom_input_alpha
            this._alpha_idle := this._bottom_alpha_idle
            this._alpha_hover := this._bottom_alpha_hover
        } else {
            this._input_alpha := this._cursor_input_alpha
            this._alpha_idle := this._cursor_alpha_idle
            this._alpha_hover := this._cursor_alpha_hover
        }

        if (dock_changed && this._last_dwm_mode != this._dock_mode && this.input_hwnd)
            this._ApplyDwmMode(this._dock_mode == "bottom")

        if (font_changed)
            this._ReleaseResources()

        if (dock_changed && IsObject(this._last_list_state))
            this._last_list_state.dock_mode := this._dock_mode

        if (this._visible) {
            this._StopAnimTimer()
            if (this._is_hovered || this._preview_hover_forced) {
                this._target_alpha := this._alpha_hover
                this._anim_target_in_alpha := this._alpha_hover
                this._ApplyListAlpha(this._alpha_hover)
                this._ApplyInputAlpha(this._alpha_hover)
            } else {
                this._target_alpha := this._alpha_idle
                this._anim_target_in_alpha := this._input_alpha
                this._ApplyInputAlpha(this._input_alpha)
                this._ApplyListAlpha(this._alpha_idle)
            }
            if (font_changed || hint_changed || dock_changed)
                this._RedrawVisibleFromCache()
        }
        return true
    }

    SetPreviewHover(active, apply_now := true) {
        if (this._destroyed)
            return false
        this._preview_hover_forced := active ? true : false
        if (apply_now && this._visible) {
            this._StopAnimTimer()
            if (this._preview_hover_forced || this._is_hovered) {
                this._target_alpha := this._alpha_hover
                this._anim_target_in_alpha := this._alpha_hover
                this._anim_start_alpha := this._alpha_hover
                this._anim_start_in_alpha := this._alpha_hover
                this._ApplyInputAlpha(this._alpha_hover)
                this._ApplyListAlpha(this._alpha_hover)
            } else {
                this._target_alpha := this._alpha_idle
                this._anim_target_in_alpha := this._input_alpha
                this._anim_start_alpha := this._alpha_idle
                this._anim_start_in_alpha := this._input_alpha
                this._ApplyInputAlpha(this._input_alpha)
                this._ApplyListAlpha(this._alpha_idle)
            }
        }
        return true
    }

    ; 判定坐标是否落在可见列表窗口矩形内（无外扩，防边界误吞）
    IsPointInList(screen_x, screen_y) {
        if (this._destroyed || !this._list_visible || !this.list_hwnd)
            return false
        rc := this._win_list.GetRect()
        return (screen_x >= rc.x && screen_x < rc.x + rc.w && screen_y >= rc.y && screen_y < rc.y + rc.h)
    }

    ; 命中列表具体行，返回 1-based 绝对行号；底栏/顶部间隙/越界返回 0
    HitTestListItem(screen_x, screen_y) {
        if (this._destroyed || !this._list_visible || !this.list_hwnd)
            return 0
        if !IsObject(this._last_list_state)
            return 0
        st := this._last_list_state
        items := st.items
        n := (items is Array) ? items.Length : 0
        if (n <= 0)
            return 0
        rc := this._win_list.GetRect()
        left := rc.x
        top := rc.y
        right := rc.x + rc.w
        bottom := rc.y + rc.h
        if (screen_x < left || screen_x >= right || screen_y < top || screen_y >= bottom)
            return 0
        scale := st.scale
        if (!(scale > 0))
            scale := 1.0
        vis := Min(n, GdipLayeredRenderer.VISIBLE_ROWS)
        max_off := Max(0, n - GdipLayeredRenderer.VISIBLE_ROWS)
        off := 0
        if st.HasProp("scroll_offset")
            off := Integer(st.scroll_offset)
        if (off < 0)
            off := 0
        if (off > max_off)
            off := max_off
        is_bottom := (st.HasProp("dock_mode") && st.dock_mode == "bottom")
        if (is_bottom) {
            ; 翻转列表：从列表窗底部向上计算行号，列表填满整个窗口高度
            rel_y := (screen_y - top) / scale
            from_bottom := (st.h / scale) - GdipLayeredRenderer.LIST_TOP_PAD - rel_y
            if (from_bottom < 0)
                return 0
            row_float := from_bottom / GdipLayeredRenderer.ROW_H_FIRST
            row_idx := Integer(Floor(row_float))
            if (row_idx < 0 || row_idx >= vis)
                return 0
            in_row := from_bottom - row_idx * GdipLayeredRenderer.ROW_H_FIRST
            if (in_row < 0 || in_row > GdipLayeredRenderer.ROW_H_REST)
                return 0
            return off + row_idx + 1
        }
        rel_y := (screen_y - top) / scale
        row_float := (rel_y - GdipLayeredRenderer.LIST_TOP_PAD) / GdipLayeredRenderer.ROW_H_FIRST
        if (row_float < 0)
            return 0
        row_idx := Integer(Floor(row_float))
        if (row_idx < 0 || row_idx >= vis)
            return 0
        in_row := (rel_y - GdipLayeredRenderer.LIST_TOP_PAD) - row_idx * GdipLayeredRenderer.ROW_H_FIRST
        if (in_row < 0 || in_row > GdipLayeredRenderer.ROW_H_REST)
            return 0
        return off + row_idx + 1
    }

    IsVisible() {
        return this._visible
    }

    ; ---- 逻辑尺寸 ----

    ComputeInputLogicalHeight(status_only := false) {
        if (this._dock_mode == "bottom")
            return GdipLayeredRenderer.BOTTOM_INPUT_HEIGHT
        return status_only ? 34 : 36
    }

    ComputeListLogicalHeight(item_count) {
        if (item_count < 0)
            item_count := 0
        area_h := (item_count > 0) ? (Min(item_count, GdipLayeredRenderer.VISIBLE_ROWS) * GdipLayeredRenderer.ROW_H_FIRST + GdipLayeredRenderer.LIST_TOP_PAD * 2) : 26
        return area_h + GdipLayeredRenderer.LIST_BOTTOM_BAR_H
    }

    ComputeLogicalHeight(item_count, status_only := false) {
        if (status_only)
            return this.ComputeInputLogicalHeight(true)
        gap := (this._dock_mode == "bottom") ? 0 : GdipLayeredRenderer.INPUT_GAP
        return this.ComputeInputLogicalHeight(false) + gap + this.ComputeListLogicalHeight(item_count)
    }

    SetClickThrough(enable := true) {
        if (this._destroyed)
            return
        if IsObject(this._win_in)
            this._win_in.SetClickThrough(enable)
        if IsObject(this._win_list)
            this._win_list.SetClickThrough(enable)
        this._click_through := enable ? true : false
    }

    Hide() {
        if (this._destroyed)
            return
        this._StopHoverTimer()
        this._StopAnimTimer()
        this._is_hovered := false
        this._preview_hover_forced := false
        if IsObject(this._win_in)
            this._win_in.Hide()
        if IsObject(this._win_list)
            this._win_list.Hide()
        this._input_visible := false
        this._list_visible := false
        this._visible := false
        this._input_cur_alpha := this._input_alpha
        this._anim_target_in_alpha := this._input_alpha
        this._cur_alpha := this._alpha_idle
        this._target_alpha := this._alpha_idle
        this._anim_start_alpha := this._alpha_idle
        this._anim_start_in_alpha := this._input_alpha
        this._last_state := ""
        this._last_list_state := ""
        this._last_input_scene := ""
    }

    Destroy() {
        if (this._destroyed)
            return
        this._destroyed := true

        if IsObject(this._hover_timer)
            try this._hover_timer.Invalidate()
        if IsObject(this._anim_timer)
            try this._anim_timer.Invalidate()
        this._StopHoverTimer()
        this._StopAnimTimer()
        if IsObject(this._hover_timer)
            try SetTimer(this._hover_timer, 0)
        if IsObject(this._anim_timer)
            try SetTimer(this._anim_timer, 0)
        this._hover_timer := ""
        this._anim_timer := ""
        this.on_hover_item := ""

        this._DisposeAll()

        this.gui := ""
        this.input_hwnd := 0
        this.list_hwnd := 0
        this.hwnd := 0
        this._last_state := ""
        this._last_rect := ""
        this._last_list_state := ""
        this._last_input_scene := ""

        this._visible := false
        this._input_visible := false
        this._list_visible := false
    }

    _ApplyInputAlpha(alpha := "") {
        if (this._destroyed || !this.input_hwnd)
            return
        a := (alpha == "") ? this._input_alpha : Integer(Round(alpha))
        if (a < 0)
            a := 0
        if (a > 255)
            a := 255
        this._input_cur_alpha := a
        if IsObject(this._win_in)
            this._win_in.SetAlpha(a)
    }

    _ApplyListAlpha(alpha) {
        if (this._destroyed || !this.list_hwnd)
            return
        a := Integer(Round(alpha))
        if (a < 0)
            a := 0
        if (a > 255)
            a := 255
        this._cur_alpha := a
        if IsObject(this._win_list)
            this._win_list.SetAlpha(a)
    }

    _StartHoverTimer() {
        if (this._destroyed || this._hover_timer_active || !IsObject(this._hover_timer))
            return
        this._hover_timer_active := true
        SetTimer(this._hover_timer, 30)
    }

    _StopHoverTimer() {
        if (this._hover_timer_active) {
            if IsObject(this._hover_timer)
                try SetTimer(this._hover_timer, 0)
            this._hover_timer_active := false
        }
    }

    _StopAnimTimer() {
        if (this._anim_timer_active) {
            if IsObject(this._anim_timer)
                try SetTimer(this._anim_timer, 0)
            this._anim_timer_active := false
        }
    }

    _StartFadeTo(hovered) {
        target_list := hovered ? this._alpha_hover : this._alpha_idle
        target_in := hovered ? this._alpha_hover : this._input_alpha

        if (this._target_alpha == target_list && this._anim_target_in_alpha == target_in && this._anim_timer_active)
            return
        this._target_alpha := target_list
        this._anim_target_in_alpha := target_in
        if (this._cur_alpha == target_list && this._input_cur_alpha == target_in) {
            this._StopAnimTimer()
            return
        }
        this._anim_start_alpha := this._cur_alpha
        this._anim_start_in_alpha := this._input_cur_alpha
        this._anim_start_tick := A_TickCount
        if (!this._anim_timer_active && IsObject(this._anim_timer)) {
            this._anim_timer_active := true
            SetTimer(this._anim_timer, 16)
        }
    }

    _ApplyFadeElapsed(elapsed) {
        dur := (this._anim_duration_ms > 0) ? this._anim_duration_ms : 150
        if (elapsed >= dur) {
            this._ApplyListAlpha(this._target_alpha)
            this._ApplyInputAlpha(this._anim_target_in_alpha)
            this._anim_start_alpha := this._target_alpha
            this._anim_start_in_alpha := this._anim_target_in_alpha
            this._StopAnimTimer()
            return
        }
        if (elapsed < 0)
            elapsed := 0
        t := elapsed / dur
        ; ease-out cubic，双窗按相同进度同步过渡
        inv := 1.0 - t
        e := 1.0 - inv * inv * inv
        cur_list := this._anim_start_alpha + (this._target_alpha - this._anim_start_alpha) * e
        cur_in := this._anim_start_in_alpha + (this._anim_target_in_alpha - this._anim_start_in_alpha) * e
        this._ApplyListAlpha(cur_list)
        this._ApplyInputAlpha(cur_in)
    }

    _IsPointInHudUnion(screen_x, screen_y, pad_px := 0) {
        rects := []
        rc := Buffer(16, 0)
        for pair in [{ vis: this._input_visible, hwnd: this.input_hwnd }, { vis: this._list_visible, hwnd: this.list_hwnd }] {
            if (!pair.vis || !pair.hwnd)
                continue
            if !DllCall("GetWindowRect", "Ptr", pair.hwnd, "Ptr", rc.Ptr, "Int")
                continue
            rects.Push({
                left: NumGet(rc, 0, "Int"),
                top: NumGet(rc, 4, "Int"),
                right: NumGet(rc, 8, "Int"),
                bottom: NumGet(rc, 12, "Int")
            })
        }
        bounds := OverlayClampHelper.ComputeUnionBounds(rects)
        if (!bounds.valid)
            return false
        return OverlayClampHelper.ContainsPoint(bounds, screen_x, screen_y, pad_px)
    }

    _PollHover() {
        if (this._destroyed || !this._list_visible || !this.list_hwnd) {
            this._StopHoverTimer()
            this._StopAnimTimer()
            return
        }
        if (this._preview_hover_forced)
            return
        pt := this._GetCursorPos()
        pad := Round(4 * this._last_scale)
        ; 悬停触发热区为整个 HUD 联合包围盒（含 4 DIP 缝隙），避免跨缝隙闪暗
        hovered := this._IsPointInHudUnion(pt.x, pt.y, pad)
        if (hovered != this._is_hovered) {
            this._is_hovered := hovered
            this._StartFadeTo(hovered)
        }
        ; 悬停行高亮仍仅针对 Window B 列表内容区且指针实际移动时触发
        if (hovered && (pt.x != this._last_hover_pt.x || pt.y != this._last_hover_pt.y)) {
            this._last_hover_pt := { x: pt.x, y: pt.y }
            abs_idx := this.HitTestListItem(pt.x, pt.y)
            if (abs_idx >= 1 && abs_idx != this._last_hover_abs) {
                this._last_hover_abs := abs_idx
                if IsObject(this.on_hover_item) {
                    try this.on_hover_item.Call(abs_idx)
                }
            }
        }
    }

    _StepFade() {
        if (this._destroyed || !this._list_visible || !this.list_hwnd) {
            this._StopAnimTimer()
            return
        }
        this._ApplyFadeElapsed(A_TickCount - this._anim_start_tick)
    }

    ; 公开驱动悬停淡入淡出状态（无头测试用）；elapsed_ms >= 0 时直接应用该时刻 ease-out cubic alpha
    SetHoverForTest(active, elapsed_ms := -1) {
        if (this._destroyed)
            return
        hovered := active ? true : false
        if (hovered != this._is_hovered) {
            this._is_hovered := hovered
            this._StartFadeTo(hovered)
        }
        if (elapsed_ms >= 0)
            this._ApplyFadeElapsed(elapsed_ms)
    }

    ; ---- 渲染入口 ----

    Render(state, anchor_rect := "", only_list := false) {
        if (this._destroyed)
            return

        query_buf := String(this._StateGet(state, "query", ""))
        status_text := String(this._StateGet(state, "status_text", ""))
        active_wb := String(this._StateGet(state, "active_wb", "CATAfrGeneralWks"))
        wb_display := String(this._StateGet(state, "active_wb_display", ""))

        items_val := this._StateGet(state, "items", "")
        items := (items_val is Array) ? items_val : []

        ; selected_idx 为 1-based
        selected_idx := Integer(this._StateNum(state, "selected_idx", 1))
        if (items.Length > 0) {
            if (selected_idx < 1)
                selected_idx := 1
            if (selected_idx > items.Length)
                selected_idx := items.Length
        } else {
            selected_idx := 1
        }

        total_count := Integer(this._StateNum(state, "total_count", items.Length))
        if (total_count < items.Length)
            total_count := items.Length

        scroll_offset := Integer(this._StateNum(state, "scroll_offset", 0))
        if (scroll_offset < 0)
            scroll_offset := 0
        max_off := Max(0, items.Length - GdipLayeredRenderer.VISIBLE_ROWS)
        if (scroll_offset > max_off)
            scroll_offset := max_off

        if (query_buf == "" && status_text != "") {
            this.RenderStatusOnly(status_text, anchor_rect)
            return
        }
        if (query_buf == "" && status_text == "" && items.Length == 0) {
            this.Hide()
            return
        }

        ; 鼠标穿透按状态切换（双窗同步）
        ct_raw := this._StateGet(state, "click_through", true)
        ct := ct_raw ? true : false
        if (ct != this._click_through)
            this.SetClickThrough(ct)

        ; ---- 解析锚点 / scale / 工作区 ----
        anchor_x := 0
        anchor_y := 0
        anchor_has_pos := false
        anchor_scale := 0.0
        anchor_wa := ""
        if (anchor_rect is Object) {
            if (anchor_rect.HasProp("x") && anchor_rect.HasProp("y")) {
                anchor_x := anchor_rect.x
                anchor_y := anchor_rect.y
                anchor_has_pos := true
            }
            if (anchor_rect.HasProp("scale") && anchor_rect.scale > 0)
                anchor_scale := anchor_rect.scale
            if (anchor_rect.HasProp("work_area") && IsObject(anchor_rect.work_area))
                anchor_wa := anchor_rect.work_area
        }

        state_scale := this._StateNum(state, "scale", 0)
        state_wa := this._StateGet(state, "work_area", "")
        wa := ""
        if (IsObject(state_wa))
            wa := state_wa
        else if (IsObject(anchor_wa))
            wa := anchor_wa

        if (!anchor_has_pos) {
            pt := this._GetCursorPos()
            anchor_x := pt.x
            anchor_y := pt.y
            if !IsObject(wa)
                wa := DpiMonitorHelper.GetWorkAreaAtPoint(anchor_x, anchor_y)
            pre_scale := state_scale
            if (!(pre_scale > 0))
                pre_scale := anchor_scale
            if (!(pre_scale > 0) && IsObject(wa) && wa.scale > 0)
                pre_scale := wa.scale
            if (!(pre_scale > 0))
                pre_scale := 1.0
            anchor_x := Round(anchor_x + 16 * pre_scale)
            anchor_y := Round(anchor_y + 20 * pre_scale)
        }

        if !IsObject(wa)
            wa := DpiMonitorHelper.GetWorkAreaAtPoint(Round(anchor_x), Round(anchor_y))

        scale := state_scale
        if (!(scale > 0))
            scale := anchor_scale
        if (!(scale > 0) && IsObject(wa) && wa.scale > 0)
            scale := wa.scale
        if (!(scale > 0))
            scale := 1.0

        wa_left := 0
        wa_top := 0
        wa_right := A_ScreenWidth
        wa_bottom := A_ScreenHeight
        if IsObject(wa) {
            if wa.HasProp("left")
                wa_left := wa.left
            if wa.HasProp("top")
                wa_top := wa.top
            if wa.HasProp("right")
                wa_right := wa.right
            if wa.HasProp("bottom")
                wa_bottom := wa.bottom
        }

        is_bottom := (this._dock_mode == "bottom")
        in_h := Round(this.ComputeInputLogicalHeight(false) * scale)
        if (is_bottom) {
            if (IsObject(anchor_rect) && anchor_rect.HasProp("w") && anchor_rect.w > 0) {
                in_w := Round(anchor_rect.w)
            } else {
                wa_w := Max(1, wa_right - wa_left)
                in_w := Min(Round(GdipLayeredRenderer.BOTTOM_LOGICAL_WIDTH * scale), Max(1, wa_w - Round(24 * scale)))
            }
        } else {
            in_w := Round(GdipLayeredRenderer.LOGICAL_WIDTH * scale)
        }
        list_w := in_w
        list_h := Round(this.ComputeListLogicalHeight(items.Length) * scale)
        gap := is_bottom ? 0 : Round(GdipLayeredRenderer.INPUT_GAP * scale)

        wa_bounds := { left: wa_left, top: wa_top, right: wa_right, bottom: wa_bottom }

        in_x := Round(anchor_x)
        in_y := Round(anchor_y)
        if (is_bottom) {
            in_rect := OverlayClampHelper.ClampRectToWorkArea(in_x, in_y, in_w, in_h, wa_bounds)
            in_x := in_rect.x
            in_y := in_rect.y
        } else {
            in_x := OverlayClampHelper.ClampRectToWorkArea(in_x, in_y, in_w, in_h, wa_bounds).x
        }

        list_x := in_x
        if (is_bottom) {
            ; 底部停靠：候选列表始终紧贴输入栏上方展开，零间隙
            list_y := in_y - list_h
        } else {
            list_y := in_y + in_h + gap
            ; 底边上翻：仅列表上翻，输入框锚定不动
            if (list_y + list_h > wa_bottom)
                list_y := in_y - gap - list_h
        }
        list_rect := OverlayClampHelper.ClampRectToWorkArea(list_x, list_y, list_w, list_h, wa_bounds)
        list_x := list_rect.x
        list_y := list_rect.y

        this._last_scale := scale
        this._last_state := state
        this._last_rect := { x: in_x, y: in_y, w: in_w, h: in_h, scale: scale }
        sel_item := this._ResolveSelectedItem(items, selected_idx)

        ; ---- Window A：输入框胶囊（空闲 alpha 由 input_alpha 配置，默认 128；悬停同步升至 hover_alpha） ----
        if (!only_list) {
            was_in_visible := this._input_visible
            if (!was_in_visible)
                this._ApplyInputAlpha((this._is_hovered || this._preview_hover_forced) ? this._alpha_hover : this._input_alpha)
            this._RenderInputAt(in_x, in_y, in_w, in_h, scale, false, query_buf, status_text, wb_display, active_wb, sel_item)
            this._input_visible := true
        }

        ; ---- Window B：候选列表面板（空闲 list_alpha，默认 13；悬停同步升至 hover_alpha） ----
        this._last_list_state := {
            items: items,
            selected_idx: selected_idx,
            scroll_offset: scroll_offset,
            total_count: total_count,
            status_text: status_text,
            scale: scale,
            w: list_w,
            h: list_h,
            dock_mode: this._dock_mode
        }
        was_list_visible := this._list_visible
        if (!was_list_visible) {
            this._is_hovered := false
            this._StopAnimTimer()
            init_list_alpha := this._preview_hover_forced ? this._alpha_hover : this._alpha_idle
            init_in_alpha := this._preview_hover_forced ? this._alpha_hover : this._input_alpha
            this._cur_alpha := init_list_alpha
            this._target_alpha := init_list_alpha
            this._anim_target_in_alpha := init_in_alpha
            this._anim_start_alpha := init_list_alpha
            this._anim_start_in_alpha := init_in_alpha
            this._ApplyInputAlpha(init_in_alpha)
            this._ApplyListAlpha(init_list_alpha)
            ; 弹出瞬间记录当前光标坐标，避免刚弹出就被悬停覆盖首项
            pt0 := this._GetCursorPos()
            this._last_hover_pt := { x: pt0.x, y: pt0.y }
            this._last_hover_abs := 0
        }
        this._RenderListAt(list_x, list_y, list_w, list_h, scale, items, selected_idx, status_text, scroll_offset, total_count, is_bottom)
        if (!was_list_visible)
            this._StartHoverTimer()
        this._list_visible := true

        this._visible := (this._input_visible || this._list_visible)
    }

    ; Tab / ↑ / ↓ / 滚轮 / 悬停专用零抖动快路径：不取光标、不移动窗口、不触碰输入框
    RenderListSelection(selected_idx, scroll_offset := -1) {
        if (this._destroyed)
            return
        if (!this._list_visible || !IsObject(this._last_list_state))
            return
        st := this._last_list_state
        items := st.items
        n := (items is Array) ? items.Length : 0
        if (n <= 0)
            return
        idx := Integer(selected_idx)
        if (idx < 1)
            idx := 1
        if (idx > n)
            idx := n
        prev_sel := st.selected_idx
        st.selected_idx := idx
        if (scroll_offset != -1) {
            off := Integer(scroll_offset)
            max_off := Max(0, n - GdipLayeredRenderer.VISIBLE_ROWS)
            if (off < 0)
                off := 0
            if (off > max_off)
                off := max_off
            st.scroll_offset := off
        }
        cur_off := 0
        if st.HasProp("scroll_offset")
            cur_off := st.scroll_offset
        surf := IsObject(this._win_list) ? this._win_list.Surface() : ""
        if (!IsObject(surf) || !surf.hdc)
            return
        st_is_bottom := (st.HasProp("dock_mode") && st.dock_mode == "bottom")
        this._RenderListAt(this._last_list_rect.x, this._last_list_rect.y, st.w, st.h, st.scale, items, idx, st.status_text, cur_off, st.total_count, st_is_bottom)

        if (idx != prev_sel && this._input_visible && this.input_hwnd && IsObject(this._last_input_scene) && IsObject(this._last_in_rect) && this._last_in_rect.w > 0 && this._last_in_rect.h > 0) {
            sc := this._last_input_scene
            sel_item := this._ResolveSelectedItem(items, idx)
            this._RenderInputAt(this._last_in_rect.x, this._last_in_rect.y, this._last_in_rect.w, this._last_in_rect.h, this._last_scale, sc.status_only, sc.query_buf, sc.status_text, sc.wb_display, sc.active_wb, sel_item)
        }
    }

    RenderStatusOnly(text, anchor_rect := "") {
        if (this._destroyed)
            return

        ; 隐藏 Window B 并停止其定时器
        this._StopHoverTimer()
        this._StopAnimTimer()
        this._is_hovered := false
        if IsObject(this._win_list)
            this._win_list.Hide()
        this._list_visible := false
        this._last_list_state := ""
        this._cur_alpha := this._alpha_idle
        this._target_alpha := this._alpha_idle

        anchor_x := 0
        anchor_y := 0
        anchor_has_pos := false
        anchor_scale := 0.0
        anchor_wa := ""
        if (anchor_rect is Object) {
            if (anchor_rect.HasProp("x") && anchor_rect.HasProp("y")) {
                anchor_x := anchor_rect.x
                anchor_y := anchor_rect.y
                anchor_has_pos := true
            }
            if (anchor_rect.HasProp("scale") && anchor_rect.scale > 0)
                anchor_scale := anchor_rect.scale
            if (anchor_rect.HasProp("work_area") && IsObject(anchor_rect.work_area))
                anchor_wa := anchor_rect.work_area
        }

        wa := ""
        if (IsObject(anchor_wa))
            wa := anchor_wa

        if (!anchor_has_pos) {
            pt := this._GetCursorPos()
            anchor_x := pt.x
            anchor_y := pt.y
            if !IsObject(wa)
                wa := DpiMonitorHelper.GetWorkAreaAtPoint(anchor_x, anchor_y)
            pre_scale := anchor_scale
            if (!(pre_scale > 0) && IsObject(wa) && wa.scale > 0)
                pre_scale := wa.scale
            if (!(pre_scale > 0))
                pre_scale := 1.0
            anchor_x := Round(anchor_x + 16 * pre_scale)
            anchor_y := Round(anchor_y + 20 * pre_scale)
        }

        if !IsObject(wa)
            wa := DpiMonitorHelper.GetWorkAreaAtPoint(Round(anchor_x), Round(anchor_y))

        scale := anchor_scale
        if (!(scale > 0) && IsObject(wa) && wa.scale > 0)
            scale := wa.scale
        if (!(scale > 0))
            scale := 1.0

        wa_left := 0
        wa_top := 0
        wa_right := A_ScreenWidth
        wa_bottom := A_ScreenHeight
        if IsObject(wa) {
            if wa.HasProp("left")
                wa_left := wa.left
            if wa.HasProp("top")
                wa_top := wa.top
            if wa.HasProp("right")
                wa_right := wa.right
            if wa.HasProp("bottom")
                wa_bottom := wa.bottom
        }
        is_bottom := (this._dock_mode == "bottom")
        in_h := Round(this.ComputeInputLogicalHeight(true) * scale)
        if (is_bottom) {
            if (IsObject(anchor_rect) && anchor_rect.HasProp("w") && anchor_rect.w > 0) {
                in_w := Round(anchor_rect.w)
            } else {
                wa_w := Max(1, wa_right - wa_left)
                in_w := Min(Round(GdipLayeredRenderer.BOTTOM_LOGICAL_WIDTH * scale), Max(1, wa_w - Round(24 * scale)))
            }
        } else {
            in_w := Round(GdipLayeredRenderer.LOGICAL_WIDTH * scale)
        }
        wa_bounds := { left: wa_left, top: wa_top, right: wa_right, bottom: wa_bottom }
        in_rect := OverlayClampHelper.ClampRectToWorkArea(Round(anchor_x), Round(anchor_y), in_w, in_h, wa_bounds)
        in_x := in_rect.x
        in_y := in_rect.y

        this._last_scale := scale
        this._last_rect := { x: in_x, y: in_y, w: in_w, h: in_h, scale: scale }

        ; 错误/状态短闪卡片（无列表）保持悬停高清晰度
        this._ApplyInputAlpha(this._alpha_hover)
        this._RenderInputAt(in_x, in_y, in_w, in_h, scale, true, "", String(text), "", "")
        this._input_visible := true

        this._visible := (this._input_visible || this._list_visible)
    }

    _RedrawListFromCache() {
        if (this._destroyed || !this._list_visible || !IsObject(this._last_list_state))
            return
        st := this._last_list_state
        surf := IsObject(this._win_list) ? this._win_list.Surface() : ""
        if (!IsObject(surf) || !surf.hdc)
            return
        st_is_bottom := (st.HasProp("dock_mode") && st.dock_mode == "bottom")
        this._RenderListAt(this._last_list_rect.x, this._last_list_rect.y, st.w, st.h, st.scale, st.items, st.selected_idx, st.status_text, st.scroll_offset, st.total_count, st_is_bottom)
    }

    _RedrawVisibleFromCache() {
        if (this._destroyed)
            return
        if (this._input_visible && this.input_hwnd && IsObject(this._last_input_scene) && IsObject(this._last_in_rect) && this._last_in_rect.w > 0 && this._last_in_rect.h > 0) {
            sc := this._last_input_scene
            sel_item := sc.HasProp("selected_item") ? sc.selected_item : ""
            this._RenderInputAt(this._last_in_rect.x, this._last_in_rect.y, this._last_in_rect.w, this._last_in_rect.h, this._last_scale, sc.status_only, sc.query_buf, sc.status_text, sc.wb_display, sc.active_wb, sel_item)
        }
        if (this._list_visible && this.list_hwnd && IsObject(this._last_list_state)) {
            surf := IsObject(this._win_list) ? this._win_list.Surface() : ""
            if (IsObject(surf) && surf.hdc) {
                st := this._last_list_state
                st_is_bottom := (st.HasProp("dock_mode") && st.dock_mode == "bottom")
                this._RenderListAt(this._last_list_rect.x, this._last_list_rect.y, st.w, st.h, st.scale, st.items, st.selected_idx, st.status_text, st.scroll_offset, st.total_count, st_is_bottom)
            }
        }
    }

    ; ---- 窗口渲染（委托 LayeredOverlayWindow + GdipCanvas） ----

    _RenderInputAt(x, y, w, h, scale, status_only, query_buf, status_text, wb_display, active_wb, selected_item := "") {
        this._EnsureResources(scale)
        this._last_input_scene := {
            status_only: status_only,
            query_buf: query_buf,
            status_text: status_text,
            wb_display: wb_display,
            active_wb: active_wb,
            selected_item: selected_item
        }
        if (status_only)
            draw_fn := (canvas, cw, ch) => this._DrawStatusScene(canvas, cw, ch, scale, status_text)
        else
            draw_fn := (canvas, cw, ch) => this._DrawInputScene(canvas, cw, ch, scale, query_buf, wb_display, active_wb, selected_item)
        this._win_in.RenderAndPresent(w, h, x, y, draw_fn, this._text_hint)
        this._last_in_rect := { x: x, y: y, w: w, h: h }
        return true
    }

    _RenderListAt(x, y, w, h, scale, items, selected_idx, status_text, scroll_offset := 0, total_count := -1, is_bottom := "") {
        if (is_bottom == "")
            is_bottom := (this._dock_mode == "bottom")
        is_bottom := is_bottom ? true : false
        this._EnsureResources(scale)
        draw_fn := (canvas, cw, ch) => this._DrawListScene(canvas, cw, ch, scale, items, selected_idx, status_text, scroll_offset, total_count, is_bottom)
        this._win_list.RenderAndPresent(w, h, x, y, draw_fn, this._text_hint)
        this._last_list_rect := { x: x, y: y, w: w, h: h }
        return true
    }

    ; ---- GDI+ 资源管理（委托 GdipResourceCache） ----

    _EnsureResources(scale) {
        if (Abs(this._res_scale - scale) <= 0.001 && this._mono_fam)
            return
        this._ReleaseResources()

        mono_fam := this._res.CreateFamily(["Consolas", "Courier New"])
        ui_fam := this._res.CreateFamily(["Microsoft YaHei UI", "Microsoft YaHei", "Segoe UI"])
        if (!mono_fam || !ui_fam) {
            this._ReleaseResources()
            throw Error("GdipLayeredRenderer: 字体族创建失败")
        }
        this._mono_fam := mono_fam
        this._ui_fam := ui_fam

        font_scale := this._font_size / 12.0
        this._font_prompt := this._res.CreateFont(mono_fam, 13.5 * scale * font_scale, 1)
        this._font_buffer := this._res.CreateFont(mono_fam, 13.5 * scale * font_scale, 0)
        this._font_alias := this._res.CreateFont(mono_fam, 10.5 * scale * font_scale, 1)
        this._font_cmdid := this._res.CreateFont(mono_fam, 10 * scale * font_scale, 0)
        this._font_desc := this._res.CreateFont(ui_fam, 12 * scale * font_scale, 0)
        this._font_small := this._res.CreateFont(ui_fam, 9.5 * scale * font_scale, 0)
        this._font_small_bold := this._res.CreateFont(ui_fam, 9.5 * scale * font_scale, 1)
        this._font_status := this._res.CreateFont(ui_fam, 12 * scale * font_scale, 0)

        this._res_scale := scale
    }

    _ReleaseResources() {
        if IsObject(this._res)
            this._res.ReleaseFonts()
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
        this._res_scale := -1.0
    }

    ; ---- 场景绘制 ----

    ; CATIA V5 原生工具栏底衬（顶部 #E3E3E3 / 2px 高光白 / 上斜坡白->#CFCFE6 / 下斜坡 #CFCFE6->#A1A1B3 / 底部 #4D4C4D）
    _DrawNativeToolbarBar(canvas, x, y, w, h, scale, draw_left_sep := false, draw_borders := true) {
        if (w <= 0 || h <= 0)
            return
        b := Max(1, Round(scale))
        iy := draw_borders ? y + b : y
        ih := draw_borders ? Max(1, h - b * 2) : h

        ; 先铺平底色，避免极小高度下渐变刷产生 1px 环绕接缝
        canvas.FillRect(x, iy, w, ih, 0xFFCFCFE6, this._res)

        ; 顶部 2px 高光白带
        hl_h := Min(ih, Max(1, Round(2 * scale)))
        canvas.FillRect(x, iy, w, hl_h, 0xFFFFFFFF, this._res)

        ; 上部光泽斜坡：白 -> 浅薰衣草灰（约 25%）
        top_y := iy + hl_h
        top_ramp_h := Max(1, Round(ih * 0.25))
        if (top_y + top_ramp_h > iy + ih)
            top_ramp_h := Max(0, iy + ih - top_y)
        if (top_ramp_h > 0)
            canvas.FillRectGradient(x, top_y, w, top_ramp_h, 0xFFFFFFFF, 0xFFCFCFE6, 1, this._res)

        ; 下部阴影斜坡：浅薰衣草灰 -> 灰紫（约 22%）
        bot_ramp_h := Min(ih, Max(1, Round(ih * 0.22)))
        canvas.FillRectGradient(x, iy + ih - bot_ramp_h, w, bot_ramp_h, 0xFFCFCFE6, 0xFFA1A1B3, 1, this._res)

        if (draw_borders) {
            ; 左右 1px 侧边（位于顶/底边框之间）
            canvas.FillRect(x, iy, b, ih, 0xFFE3E3E3, this._res)
            canvas.FillRect(x + w - b, iy, b, ih, 0xFFA1A1B3, this._res)

            ; 顶/底 1px 边框
            canvas.FillRect(x, y, w, b, 0xFFE3E3E3, this._res)
            canvas.FillRect(x, y + h - b, w, b, 0xFF4D4C4D, this._res)
        }

        if (draw_left_sep) {
            ; 2px 垂直蚀刻分隔线（左深右亮）
            sx := x + Round(6 * scale)
            sy := y + Round(5 * scale)
            sh := Max(2, h - Round(10 * scale))
            canvas.FillRect(sx, sy, b, sh, 0xFF8C8CA3, this._res)
            canvas.FillRect(sx + b, sy, b, sh, 0xFFFFFFFF, this._res)
        }
    }

    _DrawInputScene(canvas, w, h, scale, query_buf, wb_display, active_wb, selected_item := "") {
        border_w := Max(1, scale)
        is_bottom := (this._dock_mode == "bottom")

        if (is_bottom) {
            ; 底部停靠：CATIA V5 原生工具栏底衬 + 左侧 2px 蚀刻分隔线
            this._DrawNativeToolbarBar(canvas, 0, 0, w, h, scale, true)
        } else {
            ; 满幅 CATIA V5 原生工具栏底衬（无边框，圆角与描边由 DWM 负责）
            this._DrawNativeToolbarBar(canvas, 0, 0, w, h, scale, false, false)
        }

        right_edge := w - 10 * scale
        wb_text := this._ResolveWbDisplay(wb_display, active_wb)
        wb_tw := canvas.MeasureText(wb_text, this._font_desc, 10000, 100, this._res.fmt_near).w
        wb_w := Max(32 * scale, Min(150 * scale, Ceil(wb_tw) + 6 * scale))
        wb_x := right_edge - wb_w
        canvas.DrawText(wb_text, this._font_desc, wb_x, 0, wb_w, h, 0xFF4F556D, this._res.fmt_far, this._res)

        ; 微凹白底输入槽（复刻 CATIA Power-Input 文本框）
        box_x := is_bottom ? 14 * scale : 8 * scale
        box_y := 6 * scale
        box_h := h - 12 * scale
        box_w := wb_x - box_x - 6 * scale
        if (box_w < 120 * scale)
            box_w := 120 * scale
        canvas.FillRoundRect(box_x, box_y, box_w, box_h, 3 * scale, 0xFFFCFDFF, this._res)
        canvas.StrokeRoundRect(box_x, box_y, box_w, box_h, 3 * scale, 0xFF8C8FA8, border_w)
        canvas.FillRect(box_x + border_w, box_y + border_w, box_w - border_w * 2, border_w, 0x245A5D78, this._res)

        canvas.DrawText(">", this._font_prompt, box_x + 7 * scale, box_y, 13 * scale, box_h, 0xFFFF7300, this._res.fmt_near, this._res)

        buf_x := box_x + 21 * scale
        buf_max_w := box_w - 30 * scale
        if (buf_max_w < 20 * scale)
            buf_max_w := 20 * scale
        canvas.DrawText(query_buf, this._font_buffer, buf_x, box_y, buf_max_w, box_h, 0xFF1A2033, this._res.fmt_near, this._res)

        buf_text_w := canvas.MeasureText(query_buf, this._font_buffer, 10000, 100, this._res.fmt_near).w
        cursor_x := buf_x + buf_text_w + 1 * scale
        if (cursor_x > buf_x + buf_max_w - 6 * scale)
            cursor_x := buf_x + buf_max_w - 6 * scale
        canvas.DrawText("|", this._font_buffer, cursor_x, box_y, 10 * scale, box_h, 0xFFFF7300, this._res.fmt_near, this._res)

        if (query_buf != "") {
            hint_left := cursor_x + 12 * scale
            hint_right := box_x + box_w - 8 * scale
            avail_w := hint_right - hint_left
            if (avail_w >= 28 * scale) {
                if (!IsObject(selected_item)) {
                    canvas.DrawText("— 无匹配", this._font_desc, hint_left, box_y, avail_w, box_h, 0xFF8C93A8, this._res.fmt_near, this._res)
                } else {
                    desc := String(this._StateGet(selected_item, "desc", ""))
                    cmd_id := String(this._StateGet(selected_item, "cmd_id", ""))
                    is_ascii := this._StateGet(selected_item, "is_ascii", true) ? true : false
                    right_used := 0
                    if (avail_w >= 110 * scale) {
                        if (!is_ascii) {
                            tag := "[待迁移]"
                            tw := Ceil(canvas.MeasureText(tag, this._font_small_bold, 10000, 100, this._res.fmt_near).w) + 2 * scale
                            cw := Min(tw, avail_w * 0.45)
                            canvas.DrawText(tag, this._font_small_bold, hint_right - cw, box_y, cw, box_h, 0xFFB82E2E, this._res.fmt_far, this._res)
                            right_used := cw + 10 * scale
                        } else if (cmd_id != "") {
                            tw := Ceil(canvas.MeasureText(cmd_id, this._font_cmdid, 10000, 100, this._res.fmt_near).w) + 2 * scale
                            cw := Min(tw, avail_w * 0.55)
                            canvas.DrawText(cmd_id, this._font_cmdid, hint_right - cw, box_y, cw, box_h, 0xFF7B829B, this._res.fmt_far, this._res)
                            right_used := cw + 10 * scale
                        }
                    }
                    desc_w := avail_w - right_used
                    if (desc != "" && desc_w >= 20 * scale) {
                        desc_fg := is_ascii ? 0xFF6B728A : 0xFFB84A4A
                        canvas.DrawText("— " . desc, this._font_desc, hint_left, box_y, desc_w, box_h, desc_fg, this._res.fmt_near, this._res)
                    }
                }
            }
        }
    }

    _DrawListScene(canvas, w, h, scale, items, selected_idx, status_text, scroll_offset := 0, total_count := -1, is_bottom := false) {
        border_w := Max(1, scale)

        ; 满幅 CATIA V5 浅薰衣草灰垂直渐变
        canvas.FillRectGradient(0, 0, w, h, 0xFFF0F0F6, 0xFFC9C9E0, 1, this._res)
        if (is_bottom) {
            ; 底部停靠 Scheme B：左右与顶部 1px 边框 + 顶部内侧白色高光（底边由 Window A 顶部高光自然衔接）
            canvas.FillRect(0, 0, border_w, h, 0xFF9F9FB9, this._res)
            canvas.FillRect(w - border_w, 0, border_w, h, 0xFF9F9FB9, this._res)
            canvas.FillRect(0, 0, w, border_w, 0xFF9F9FB9, this._res)
            canvas.FillRect(border_w, border_w, Max(0, w - border_w * 2), border_w, 0xD9FFFFFF, this._res)
        }

        total := (items is Array) ? items.Length : 0
        display_total := (total_count > total) ? total_count : total
        vis := Min(total, GdipLayeredRenderer.VISIBLE_ROWS)
        max_off := Max(0, total - GdipLayeredRenderer.VISIBLE_ROWS)
        off := Max(0, Min(Integer(scroll_offset), max_off))
        area_y := 0
        area_h := h
        if (vis == 0) {
            canvas.DrawText("无匹配命令（Esc 清空）", this._font_desc, 0, area_y, w, area_h, 0xFF565D75, this._res.fmt_center, this._res)
        } else {
            row_x := 6 * scale
            row_w := w - 12 * scale
            base_right_edge := row_x + row_w - 8 * scale
            if (display_total > GdipLayeredRenderer.VISIBLE_ROWS)
                base_right_edge -= 7 * scale ; 为右侧滚动指示条留净空
            Loop vis {
                row_idx := A_Index - 1
                abs_idx := off + row_idx + 1
                item := items[abs_idx]
                if (is_bottom)
                    row_y := area_y + area_h - GdipLayeredRenderer.LIST_TOP_PAD * scale - row_idx * GdipLayeredRenderer.ROW_H_FIRST * scale - GdipLayeredRenderer.ROW_H_REST * scale
                else
                    row_y := area_y + GdipLayeredRenderer.LIST_TOP_PAD * scale + row_idx * GdipLayeredRenderer.ROW_H_FIRST * scale
                row_h := GdipLayeredRenderer.ROW_H_REST * scale
                is_sel := (abs_idx == selected_idx)

                if (is_sel) {
                    canvas.FillRoundRectGradient(row_x, row_y, row_w, row_h, 2 * scale, 0xFF4277B8, 0xFF2D5994, 1, this._res)
                    canvas.StrokeRoundRect(row_x, row_y, row_w, row_h, 2 * scale, 0xFF244A7D, border_w)
                    canvas.FillRect(row_x + border_w, row_y + border_w, 3 * scale, row_h - border_w * 2, 0xFFFF7300, this._res)
                }

                ; 紧凑别名键帽徽章（无别名回退成 Command ID 时隐藏键帽，仅画淡短横，避免重复出现 CATAf...）
                ab_x := row_x + 7 * scale
                ab_w := 44 * scale
                ab_h := 16 * scale
                ab_y := row_y + (row_h - ab_h) / 2
                alias_str := String(item.alias)
                cmd_str := String(item.cmd_id)
                has_real_alias := (alias_str != "" && StrCompare(alias_str, cmd_str, false) != 0)
                if (has_real_alias) {
                    if (is_sel) {
                        ab_bg := 0xFFFF7300
                        ab_bd := 0xFFD95B00
                        ab_fg := 0xFFFFFFFF
                    } else {
                        ab_bg := 0xFFF5F6FB
                        ab_bd := 0xFF9C9FB8
                        ab_fg := 0xFF245291
                    }
                    canvas.FillRoundRect(ab_x, ab_y, ab_w, ab_h, 2 * scale, ab_bg, this._res)
                    canvas.StrokeRoundRect(ab_x, ab_y, ab_w, ab_h, 2 * scale, ab_bd, border_w)
                    canvas.DrawText(alias_str, this._font_alias, ab_x, ab_y, ab_w, ab_h, ab_fg, this._res.fmt_center, this._res)
                } else {
                    dash_fg := is_sel ? 0xAAFFFFFF : 0xFF8C93A8
                    canvas.DrawText("—", this._font_small, ab_x, ab_y, ab_w, ab_h, dash_fg, this._res.fmt_center, this._res)
                }

                ; 描述
                right_edge := base_right_edge
                desc_x := ab_x + ab_w + 8 * scale
                desc_w := right_edge - 205 * scale - desc_x
                if (desc_w < 80 * scale)
                    desc_w := 80 * scale
                desc_fg := is_sel ? 0xFFFFFFFF : 0xFF1C2233
                canvas.DrawText(String(item.desc), this._font_desc, desc_x, row_y, desc_w, row_h, desc_fg, this._res.fmt_near, this._res)

                ; 右侧：实底 [待迁移] 或 CommandHeader ID
                if (!item.is_ascii) {
                    bw := 58 * scale
                    bh := 15 * scale
                    bx := right_edge - bw
                    by := row_y + (row_h - bh) / 2
                    canvas.FillRoundRect(bx, by, bw, bh, 2 * scale, 0xFFFFEFEF, this._res)
                    canvas.StrokeRoundRect(bx, by, bw, bh, 2 * scale, 0xFFD04A4A, border_w)
                    canvas.DrawText("[待迁移]", this._font_small_bold, bx, by, bw, bh, 0xFFB82E2E, this._res.fmt_center, this._res)
                } else {
                    cw := 196 * scale
                    cx := right_edge - cw
                    c_fg := is_sel ? 0xFFDCEBFF : 0xFF515870
                    canvas.DrawText(cmd_str, this._font_cmdid, cx, row_y, cw, row_h, c_fg, this._res.fmt_far, this._res)
                }
            }

            ; 右侧滚动指示条（仅 total > 8）
            if (display_total > GdipLayeredRenderer.VISIBLE_ROWS) {
                track_x := w - 6 * scale
                track_w := 3 * scale
                track_y := 4 * scale
                track_h := area_h - 8 * scale
                if (track_h > 0) {
                    canvas.FillRoundRect(track_x, track_y, track_w, track_h, 1.5 * scale, 0x387D7D99, this._res)
                    thumb_h := Max(14 * scale, track_h * vis / display_total)
                    if (thumb_h > track_h)
                        thumb_h := track_h
                    if (is_bottom) {
                        ; 翻转列表：off 增大时滑块上移
                        if (max_off > 0)
                            thumb_y := track_y + (track_h - thumb_h) * (1.0 - off / max_off)
                        else
                            thumb_y := track_y + (track_h - thumb_h)
                    } else {
                        thumb_y := track_y
                        if (max_off > 0)
                            thumb_y := track_y + (track_h - thumb_h) * (off / max_off)
                    }
                    thumb_color := this._is_hovered ? 0xD83566A6 : 0xA85F6B8A
                    canvas.FillRoundRect(track_x, thumb_y, track_w, thumb_h, 1.5 * scale, thumb_color, this._res)
                }
            }
        }

        ; 顶部/底部微栏已移除：提示文字、cur/total 计数与非空查询 status_text 不再在列表窗渲染（空查询 RenderStatusOnly 不受影响）
    }

    _DrawStatusScene(canvas, w, h, scale, status_text) {
        is_bottom := (this._dock_mode == "bottom")
        if (is_bottom)
            this._DrawNativeToolbarBar(canvas, 0, 0, w, h, scale, true)
        else
            this._DrawNativeToolbarBar(canvas, 0, 0, w, h, scale, false, false)

        text := String(status_text)
        dot_color := 0xFFFF7300
        text_color := 0xFF1F2433
        if (InStr(text, "失败") || InStr(text, "无法") || InStr(text, "异常") || InStr(text, "需要") || InStr(text, "待迁移") || InStr(text, "未找到") || InStr(text, "不可") || InStr(text, "未就绪") || InStr(text, "错误")) {
            dot_color := 0xFFC93B3B
            text_color := 0xFFA62626
        } else if (InStr(text, "真实执行") || InStr(text, "成功") || InStr(text, "已执行") || InStr(text, "已发送") || InStr(text, "LIVE")) {
            dot_color := 0xFF1E824C
            text_color := 0xFF16613A
        }

        ; 底部模式下右移约 6*scale，避开左侧 2px 蚀刻分隔线
        shift_x := is_bottom ? 6 * scale : 0
        dot_r := 3.5 * scale
        dot_cx := 14 * scale + shift_x
        dot_cy := h / 2
        canvas.FillEllipse(dot_cx - dot_r, dot_cy - dot_r, dot_r * 2, dot_r * 2, dot_color, this._res)
        canvas.DrawText(text, this._font_status, 26 * scale + shift_x, 0, w - 36 * scale - shift_x, h, text_color, this._res.fmt_near, this._res)
    }

    ; ---- 辅助 ----

    _ResolveSelectedItem(items, selected_idx) {
        if ((items is Array) && items.Length >= 1 && selected_idx >= 1 && selected_idx <= items.Length)
            return items[selected_idx]
        return ""
    }

    _ResolveWbDisplay(wb_display, active_wb) {
        d := Trim(String(wb_display))
        if (d != "")
            return d
        wb := String(active_wb)
        if (wb == "")
            return ""
        if IsSet(AppSettings) {
            try {
                s := Trim(String(AppSettings.GetWbShortName(wb)))
                if (s != "")
                    return s
            } catch {
            }
        }
        return this._ShortWorkbench(wb)
    }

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

    _StateGet(state, key, default := "") {
        if !(state is Object)
            return default
        if (state is Map) {
            if state.Has(key)
                return state[key]
            return default
        }
        if state.HasProp(key)
            return state.%key%
        return default
    }

    _StateNum(state, key, default := 0) {
        v := this._StateGet(state, key, default)
        if (v == "" || !IsNumber(v))
            return default
        return v + 0
    }
}
