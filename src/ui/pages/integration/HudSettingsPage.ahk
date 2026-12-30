#Requires AutoHotkey v2.0
#Include "..\..\UiCommon.ahk"
#Include "..\..\SettingsShell.ahk"

class HudSettingsPage extends ISettingsPage {
    gui := ""
    shell := ""
    view := ""
    controls := []
    _controls_ready := false
    _is_active := false
    _loading_settings := false
    _hud_ui_loading := false
    _hud_transparency_syncing := false
    _hud_preview_hover := false
    _hud_editing_mode := "cursor"
    _hud_drafts := ""
    _hud_saved_state := ""
    _hud_save_timer_fn := ""
    _hud_save_pending := false
    _hover_slider_cb := 0
    _hover_slider_hwnd := 0

    __New() {
        this.controls := []
        this._controls_ready := false
        this._is_active := false
        this._loading_settings := false
        this._hud_ui_loading := false
        this._hud_transparency_syncing := false
        this._hud_preview_hover := false
        this._hud_editing_mode := "cursor"
        this._hud_drafts := { cursor: { input: 127, list: 242, hover: 0 }, bottom: { input: 90, list: 200, hover: 10 } }
        this._hud_saved_state := ""
        this._hud_save_timer_fn := ""
        this._hud_save_pending := false
        this._hover_slider_cb := 0
        this._hover_slider_hwnd := 0
    }

    Meta() {
        return { id: "hud", title: "6. HUD", heading: "HUD 设置", order: 60 }
    }

    Build(gui_obj, shell) {
        this.gui := gui_obj
        this.view := gui_obj
        this.shell := shell
        this.controls := []

        ; [6] HUD 面板
        c6_chk := this._AddCtrl("Checkbox", "x225 y82 w290 h20", "启用 HUD（仅 Bifrost 模式生效）")
        this.view.Chk_HudEnabled := c6_chk
        c6_desc := this._AddCtrl("Text", "x243 y104 w272 h34 c666666", "仅在 Bifrost 多实例模式下接管命令输入并显示光标 HUD；关闭后回退 Power-Input 与 ToolTip。")
        this.view.Txt_HudDesc := c6_desc
        c6_div := this._AddCtrl("Text", "x225 y144 w290 h1 0x10")
        c6_lblDock := this._AddCtrl("Text", "x225 y156 w65 h20", "显示位置:")
        c6_ddlDock := this._AddCtrl("DropDownList", "x295 y152 w220 Choose1", ["光标跟随", "底部"])
        this.view.Ddl_HudDockMode := c6_ddlDock
        c6_lblFont := this._AddCtrl("Text", "x225 y188 w58 h20", "字体大小:")
        c6_editFont := this._AddCtrl("Edit", "x285 y184 w50 h24 Number", "")
        this.view.Edit_HudFontSize := c6_editFont
        c6_updown := this._AddCtrl("UpDown", "Range10-18")
        c6_lblPt := this._AddCtrl("Text", "x339 y188 w18 h20 c666666", "pt")
        c6_lblHint := this._AddCtrl("Text", "x368 y188 w38 h20", "渲染:")
        c6_ddlHint := this._AddCtrl("DropDownList", "x408 y184 w107 Choose1", ["抗锯齿", "无抗锯齿"])
        this.view.Ddl_HudTextHint := c6_ddlHint
        c6_div2 := this._AddCtrl("Text", "x225 y220 w290 h1 0x10")
        ; 透明度区块：单字独立 Text 控件像素级分散对齐（首字 x225，末字 x279，冒号 x295）
        c6_in1 := this._AddCtrl("Text", "x225 y238 w14 h20", "输")
        c6_in2 := this._AddCtrl("Text", "x252 y238 w14 h20", "入")
        c6_in3 := this._AddCtrl("Text", "x279 y238 w14 h20", "框")
        c6_inCol := this._AddCtrl("Text", "x295 y238 w8 h20", ":")
        c6_sldInput := this._AddCtrl("Slider", "x305 y233 w170 h26 Range0-255 AltSubmit ToolTip")
        this.view.Slider_HudInputTransparency := c6_sldInput
        c6_txtInput := this._AddCtrl("Edit", "x480 y236 w35 h20 Number Limit3 -E0x200 -Border BackgroundFFFFFF c666666", String(AppSettings.HUD_InputTransparency))
        this.view.Txt_HudInputTransparencyVal := c6_txtInput
        c6_txtInput.ToolTip := "点击直接输入 0~255 精确透明度值"
        c6_li1 := this._AddCtrl("Text", "x225 y270 w14 h20", "列")
        c6_li2 := this._AddCtrl("Text", "x279 y270 w14 h20", "表")
        c6_liCol := this._AddCtrl("Text", "x295 y270 w8 h20", ":")
        c6_sldList := this._AddCtrl("Slider", "x305 y265 w170 h26 Range0-255 AltSubmit ToolTip")
        this.view.Slider_HudListTransparency := c6_sldList
        c6_txtList := this._AddCtrl("Edit", "x480 y268 w35 h20 Number Limit3 -E0x200 -Border BackgroundFFFFFF c666666", String(AppSettings.HUD_ListTransparency))
        this.view.Txt_HudListTransparencyVal := c6_txtList
        c6_txtList.ToolTip := "点击直接输入 0~255 精确透明度值"
        c6_hv1 := this._AddCtrl("Text", "x225 y302 w14 h20", "鼠")
        c6_hv2 := this._AddCtrl("Text", "x243 y302 w14 h20", "标")
        c6_hv3 := this._AddCtrl("Text", "x261 y302 w14 h20", "悬")
        c6_hv4 := this._AddCtrl("Text", "x279 y302 w14 h20", "浮")
        c6_hvCol := this._AddCtrl("Text", "x295 y302 w8 h20", ":")
        c6_sldHover := this._AddCtrl("Slider", "x305 y297 w170 h26 Range0-255 AltSubmit ToolTip")
        this.view.Slider_HudHoverTransparency := c6_sldHover
        c6_txtHover := this._AddCtrl("Edit", "x480 y300 w35 h20 Number Limit3 -E0x200 -Border BackgroundFFFFFF c666666", String(AppSettings.HUD_HoverTransparency))
        this.view.Txt_HudHoverTransparencyVal := c6_txtHover
        c6_txtHover.ToolTip := "点击直接输入 0~255 精确透明度值（不可高于输入框与列表的最小值）"
        c6_scope := this._AddCtrl("Text", "x225 y330 w290 h20 c666666", "当前编辑：光标跟随透明度")
        this.view.Txt_HudTransparencyScope := c6_scope
        c6_inactive := this._AddCtrl("Text", "x225 y352 w290 h36 c888888", "提示：HUD 仅在同时开启「启用 HUD」开关且通信接口为 Bifrost 时生效。")
        this.view.Txt_HudInactiveTip := c6_inactive

        this._controls_ready := true
    }

    Bind(shell) {
        if IsObject(shell)
            this.shell := shell
        if !this._controls_ready
            return
        this.view.Chk_HudEnabled.OnEvent("Click", ObjBindMethod(this, "OnHudEnabledClick"))
        this.view.Ddl_HudDockMode.OnEvent("Change", ObjBindMethod(this, "OnHudDockModeChange"))
        this.view.Edit_HudFontSize.OnEvent("Change", ObjBindMethod(this, "OnHudFontSizeChange"))
        this.view.Edit_HudFontSize.OnEvent("LoseFocus", ObjBindMethod(this, "OnHudFontSizeCommit"))
        this.view.Ddl_HudTextHint.OnEvent("Change", ObjBindMethod(this, "OnHudTextHintChange"))
        this.view.Slider_HudInputTransparency.OnEvent("Change", ObjBindMethod(this, "OnHudTransparencyChange", "input"))
        this.view.Slider_HudListTransparency.OnEvent("Change", ObjBindMethod(this, "OnHudTransparencyChange", "list"))
        this.view.Slider_HudHoverTransparency.OnEvent("Change", ObjBindMethod(this, "OnHudTransparencyChange", "hover"))
        this.view.Txt_HudInputTransparencyVal.OnEvent("Change", ObjBindMethod(this, "OnHudTransparencyEditChange", "input"))
        this.view.Txt_HudListTransparencyVal.OnEvent("Change", ObjBindMethod(this, "OnHudTransparencyEditChange", "list"))
        this.view.Txt_HudHoverTransparencyVal.OnEvent("Change", ObjBindMethod(this, "OnHudTransparencyEditChange", "hover"))
        this.view.Txt_HudInputTransparencyVal.OnEvent("LoseFocus", ObjBindMethod(this, "OnHudTransparencyEditCommit", "input"))
        this.view.Txt_HudListTransparencyVal.OnEvent("LoseFocus", ObjBindMethod(this, "OnHudTransparencyEditCommit", "list"))
        this.view.Txt_HudHoverTransparencyVal.OnEvent("LoseFocus", ObjBindMethod(this, "OnHudTransparencyEditCommit", "hover"))
    }

    Load(shell) {
        if IsObject(shell)
            this.shell := shell
        if !this._controls_ready
            return
        this._hud_ui_loading := true
        try {
            this.view.Chk_HudEnabled.Value := AppSettings.HUD_Enabled ? 1 : 0
            this.view.Edit_HudFontSize.Value := String(AppSettings.HUD_FontSize)
            this._hud_drafts.cursor := { input: AppSettings.HUD_InputTransparency, list: AppSettings.HUD_ListTransparency, hover: AppSettings.HUD_HoverTransparency }
            this._hud_drafts.bottom := { input: AppSettings.HUD_BottomInputTransparency, list: AppSettings.HUD_BottomListTransparency, hover: AppSettings.HUD_BottomHoverTransparency }
            this._hud_editing_mode := AppSettings.NormalizeHudDockMode(AppSettings.HUD_DockMode)
            this.view.Ddl_HudDockMode.Choose(this._hud_editing_mode == "bottom" ? 2 : 1)
            this._ApplyHudDraftToControls(this._hud_editing_mode)
            this.view.Ddl_HudTextHint.Choose(AppSettings.HUD_TextHint == 2 ? 2 : 1)
            this._hud_preview_hover := false
            this._hud_saved_state := this._CaptureHudState()
        } finally {
            this._hud_ui_loading := false
        }
        this.SyncEngineDependency()
    }

    OnActivate(shell) {
        if IsObject(shell)
            this.shell := shell
        this._is_active := true
        this._InstallHoverSliderClamp()
        this._UpdateHudPreview()
    }

    OnDeactivate(shell) {
        if IsObject(shell)
            this.shell := shell
        this._is_active := false
        this._FlushHudConfig()
        this._HideHudPreview()
        this._RemoveHoverSliderClamp()
    }

    SetVisible(visible) {
        for ctrl in this.controls {
            if IsObject(ctrl) {
                try ctrl.Visible := visible ? true : false
            }
        }
    }

    FlushPending() {
        try {
            return this._FlushHudConfig() ? true : false
        } catch {
            return false
        }
    }

    HasUnsavedChanges() {
        return (this.HasProp("_hud_save_pending") && this._hud_save_pending) ? true : false
    }

    Rollback() {
        if (this.HasProp("_hud_save_timer_fn") && this._hud_save_timer_fn)
            try SetTimer(this._hud_save_timer_fn, 0)
        try AppSettings.UnregisterPendingFlush("ui_hud_cfg")
        this._hud_save_pending := false
        if (this.HasProp("_hud_saved_state") && IsObject(this._hud_saved_state))
            this._RestoreHudState(this._hud_saved_state)
        if IsSet(HudRuntime)
            try HudRuntime.SyncWithSettings()
        try this._RefreshHudPreviewAfterStateChange()
    }

    Dispose() {
        this._is_active := false
        if (this.HasProp("_hud_save_timer_fn") && this._hud_save_timer_fn) {
            try SetTimer(this._hud_save_timer_fn, 0)
        }
        try AppSettings.UnregisterPendingFlush("ui_hud_cfg")
        try this._FlushHudConfig()
        try this._HideHudPreview()
        try this._RemoveHoverSliderClamp()
        this._hud_save_timer_fn := ""
        this._controls_ready := false
    }

    ShowModalMsgBox(text, title, options := "", owner_hwnd := 0) {
        if (IsObject(this.shell) && HasMethod(this.shell, "ShowModalMsgBox"))
            return this.shell.ShowModalMsgBox(text, title, options, owner_hwnd)
        return ""
    }

    is_valid() {
        return (this._controls_ready && IsObject(this.shell)) ? true : false
    }

    _IsHudPaneActive() {
        return this._is_active && this.is_valid()
    }

    SyncEngineDependency() {
        if (!IsObject(this.view) || !ObjHasOwnProp(this.view, "Txt_HudInactiveTip"))
            return
        mode := "legacy"
        try mode := AppSettings.NormalizeEngineMode(AppSettings.CATIA_Engine_Mode)
        if (mode == "com_bifrost") {
            this.view.Txt_HudInactiveTip.Text := "提示：HUD 仅在同时开启「启用 HUD」开关且通信接口为 Bifrost 时生效。"
        } else {
            this.view.Txt_HudInactiveTip.Text := "提示：当前通信接口不是 Bifrost 模式，HUD 不会生效；请在「CATIA 通信接口」中切换为 Bifrost。"
        }
        if IsSet(HudRuntime)
            try HudRuntime.SyncWithSettings()
        if (this._is_active && this._controls_ready) {
            if (mode == "com_bifrost" && this.view.Chk_HudEnabled.Value)
                this._UpdateHudPreview()
            else
                this._HideHudPreview()
        }
    }

    _AddCtrl(ctrl_type, options, text := "") {
        if (text == "")
            ctrl := this.gui.Add(ctrl_type, options)
        else
            ctrl := this.gui.Add(ctrl_type, options, text)
        this.controls.Push(ctrl)
        return ctrl
    }

    _HideHudPreview() {
        if IsSet(HudRuntime)
            try HudRuntime.HidePreview()
        this._hud_preview_hover := false
    }

    _ComputeHudPreviewAnchor(dock_mode := "cursor") {
        sx := 0, sy := 0, sw := 0, sh := 0
        if (this.is_valid())
            WinGetPos(&sx, &sy, &sw, &sh, this.view.Hwnd)
        fb_cx := (sw > 0) ? Round(sx + sw / 2) : Round(A_ScreenWidth / 2)
        fb_cy := (sh > 0) ? Round(sy + sh / 2) : Round(A_ScreenHeight / 2)
        fb_wa := DpiMonitorHelper.GetWorkAreaAtPoint(fb_cx, fb_cy)
        if (dock_mode == "bottom")
            return DpiMonitorHelper.ComputeCatiaBottomAnchor(0, DpiMonitorHelper.BOTTOM_LOGICAL_WIDTH, GdipLayeredRenderer.BOTTOM_INPUT_HEIGHT, fb_wa)

        prev := DetectHiddenWindows(false)
        target_rect := ""
        try {
            for hwnd in WinGetList("ahk_exe CNEXT.exe") {
                try {
                    if !DllCall("IsWindowVisible", "Ptr", hwnd)
                        continue
                    if (WinGetMinMax(hwnd) == -1)
                        continue
                    title := WinGetTitle(hwnd)
                    if !InStr(title, "CATIA")
                        continue
                    wx := 0, wy := 0, ww := 0, wh := 0
                    WinGetPos(&wx, &wy, &ww, &wh, hwnd)
                    if (ww > 0 && wh > 0) {
                        target_rect := { x: wx, y: wy, w: ww, h: wh }
                        break
                    }
                } catch {
                    continue
                }
            }
        } finally {
            DetectHiddenWindows(prev)
        }

        if !IsObject(target_rect) {
            target_rect := { x: fb_wa.left, y: fb_wa.top, w: fb_wa.right - fb_wa.left, h: fb_wa.bottom - fb_wa.top }
        }

        cx := Round(target_rect.x + target_rect.w / 2)
        cy := Round(target_rect.y + target_rect.h / 2)
        wa := DpiMonitorHelper.GetWorkAreaAtPoint(cx, cy)
        scale := (IsObject(wa) && wa.scale > 0) ? wa.scale : 1.0
        logical_w := GdipLayeredRenderer.LOGICAL_WIDTH
        logical_h := 36 + GdipLayeredRenderer.INPUT_GAP + (8 * GdipLayeredRenderer.ROW_H_FIRST + GdipLayeredRenderer.LIST_TOP_PAD * 2 + GdipLayeredRenderer.LIST_BOTTOM_BAR_H)
        total_w := Round(logical_w * scale)
        total_h := Round(logical_h * scale)
        ax := Max(wa.left, Min(Round(cx - total_w / 2), Max(wa.left, wa.right - total_w)))
        ay := Max(wa.top, Min(Round(cy - total_h / 2), Max(wa.top, wa.bottom - total_h)))
        return { x: ax, y: ay, scale: scale, work_area: wa }
    }

    _BuildHudPreviewState() {
        items := [{ alias: "L", desc: "直线", cmd_id: "CATLineHdr", is_ascii: true }, { alias: "P", desc: "点", cmd_id: "CATPointHdr", is_ascii: true }, { alias: "SK", desc: "草图", cmd_id: "CATSketcherHdr", is_ascii: true }, { alias: "PAD", desc: "凸台", cmd_id: "CATPrtPadHdr", is_ascii: true }, { alias: "PK", desc: "凹槽", cmd_id: "CATPrtPocketHdr", is_ascii: true }, { alias: "F", desc: "沿指定轴移动", cmd_id: "CATAifDirectManipulationHdr", is_ascii: true }, { alias: "GZ", desc: "等轴测视图", cmd_id: "CATAfrIsoViewHdr", is_ascii: true }, { alias: "M", desc: "测量间距", cmd_id: "CATMeasureBetweenHdr", is_ascii: false }
        ]
        return {
            query: "p",
            items: items,
            selected_idx: 1,
            scroll_offset: 0,
            total_count: 8,
            active_wb: "CATPrtWkb",
            active_wb_display: "PartDesign",
            status_text: "预览模式 · 保存后正式生效",
            click_through: true
        }
    }

    _UpdateHudPreview() {
        if (!this._IsHudPaneActive() || !this.view.Chk_HudEnabled.Value || !IsSet(HudRuntime))
            return
        this._SaveControlsToHudDraft(this._hud_editing_mode)
        dock_mode := this._GetSelectedHudDockMode()
        cur := this._hud_drafts.cursor
        bot := this._hud_drafts.bottom
        hint := this.view.Ddl_HudTextHint.Value == 2 ? 2 : 5
        norm := AppSettings.NormalizeHudConfig(
            1,
            this.view.Edit_HudFontSize.Value,
            cur.input, cur.list, cur.hover,
            hint,
            dock_mode,
            bot.input, bot.list, bot.hover
        )
        cfg := {
            dock_mode: norm.dock_mode,
            font_size: norm.font_size,
            input_alpha: 255 - norm.input_transparency,
            list_alpha: 255 - norm.list_transparency,
            hover_alpha: 255 - norm.hover_transparency,
            bottom_input_alpha: 255 - norm.bottom_input_transparency,
            bottom_list_alpha: 255 - norm.bottom_list_transparency,
            bottom_hover_alpha: 255 - norm.bottom_hover_transparency,
            text_hint: norm.text_hint
        }
        anchor := this._ComputeHudPreviewAnchor(dock_mode)
        state := this._BuildHudPreviewState()
        HudRuntime.ShowPreview(cfg, state, anchor, this._hud_preview_hover)
    }

    _InstallHoverSliderClamp() {
        if (!IsObject(this.view) || !ObjHasOwnProp(this.view, "Slider_HudHoverTransparency"))
            return
        hwnd := this.view.Slider_HudHoverTransparency.Hwnd
        if (!hwnd || this._hover_slider_cb)
            return
        cb := CallbackCreate(ObjBindMethod(this, "_HoverSliderSubclassProc"), "", 6)
        if (!cb)
            return
        if DllCall("comctl32\SetWindowSubclass", "Ptr", hwnd, "Ptr", cb, "UPtr", 1, "UPtr", 0, "Int") {
            this._hover_slider_cb := cb
            this._hover_slider_hwnd := hwnd
        } else {
            CallbackFree(cb)
        }
    }

    _RemoveHoverSliderClamp() {
        hwnd := this.HasProp("_hover_slider_hwnd") ? this._hover_slider_hwnd : 0
        cb := this.HasProp("_hover_slider_cb") ? this._hover_slider_cb : 0
        if (hwnd && cb)
            try DllCall("comctl32\RemoveWindowSubclass", "Ptr", hwnd, "Ptr", cb, "UPtr", 1, "Int")
        if (cb)
            try CallbackFree(cb)
        this._hover_slider_hwnd := 0
        this._hover_slider_cb := 0
    }

    _GetHoverSliderMax() {
        if (!IsObject(this.view))
            return 255
        it := Integer(this.view.Slider_HudInputTransparency.Value)
        lt := Integer(this.view.Slider_HudListTransparency.Value)
        return Max(0, Min(255, Min(it, lt)))
    }

    _GetSliderMaxPixelX(hwnd, max_val) {
        ; 直接复用达到 min(input, list) 的那根滑块的真实拇指中心像素，避免 DPI/主题舍入差 1px
        it := Integer(this.view.Slider_HudInputTransparency.Value)
        lt := Integer(this.view.Slider_HudListTransparency.Value)
        ref_hwnd := (it <= lt) ? this.view.Slider_HudInputTransparency.Hwnd : this.view.Slider_HudListTransparency.Hwnd
        th := Buffer(16, 0)
        if (ref_hwnd) {
            SendMessage(0x0419, 0, th.Ptr, ref_hwnd) ; TBM_GETTHUMBRECT
            if (NumGet(th, 8, "Int") > NumGet(th, 0, "Int"))
                return Ceil((NumGet(th, 0, "Int") + NumGet(th, 8, "Int")) / 2.0)
        }
        ch := Buffer(16, 0)
        SendMessage(0x041A, 0, ch.Ptr, hwnd) ; TBM_GETCHANNELRECT
        SendMessage(0x0419, 0, th.Ptr, hwnd)
        ch_left := NumGet(ch, 0, "Int")
        ch_right := NumGet(ch, 8, "Int")
        thumb_w := Max(0, NumGet(th, 8, "Int") - NumGet(th, 0, "Int"))
        usable := Max(0, (ch_right - ch_left) - thumb_w)
        return Ceil(ch_left + thumb_w / 2.0 + usable * max_val / 255.0)
    }

    _HoverSliderSubclassProc(hwnd, msg, wParam, lParam, uIdSubclass, dwRefData) {
        if (msg == 0x0082) { ; WM_NCDESTROY：仅摘除子类化，回调由 Dispose/_RemoveHoverSliderClamp 释放
            cb := this.HasProp("_hover_slider_cb") ? this._hover_slider_cb : 0
            if (cb)
                try DllCall("comctl32\RemoveWindowSubclass", "Ptr", hwnd, "Ptr", cb, "UPtr", uIdSubclass, "Int")
            this._hover_slider_hwnd := 0
            return DllCall("comctl32\DefSubclassProc", "Ptr", hwnd, "UInt", msg, "UPtr", wParam, "Ptr", lParam, "Ptr")
        }
        if (msg == 0x0201 || (msg == 0x0200 && (wParam & 1))) { ; WM_LBUTTONDOWN 或左键拖拽 WM_MOUSEMOVE
            max_val := this._GetHoverSliderMax()
            if (max_val < 255) {
                x := (lParam << 48) >> 48
                y := lParam >> 16
                max_x := this._GetSliderMaxPixelX(hwnd, max_val)
                if (x > max_x)
                    lParam := ((y & 0xFFFF) << 16) | (max_x & 0xFFFF)
            }
            res := DllCall("comctl32\DefSubclassProc", "Ptr", hwnd, "UInt", msg, "UPtr", wParam, "Ptr", lParam, "Ptr")
            if (SendMessage(0x0400, 0, 0, hwnd) > max_val) { ; TBM_GETPOS 兜底截断
                SendMessage(0x0405, 1, max_val, hwnd) ; TBM_SETPOS
                this.OnHudTransparencyChange("hover")
            }
            return res
        }
        if (msg == 0x0100) { ; WM_KEYDOWN：右/下/PageUp/PageDown/End 超限时直接阻断
            max_val := this._GetHoverSliderMax()
            if (wParam == 0x27 || wParam == 0x28 || wParam == 0x22 || wParam == 0x23) {
                if (SendMessage(0x0400, 0, 0, hwnd) >= max_val)
                    return 0
            }
            res := DllCall("comctl32\DefSubclassProc", "Ptr", hwnd, "UInt", msg, "UPtr", wParam, "Ptr", lParam, "Ptr")
            if (SendMessage(0x0400, 0, 0, hwnd) > max_val) {
                SendMessage(0x0405, 1, max_val, hwnd) ; TBM_SETPOS
                this._QueueHoverTransparencySync(max_val)
            }
            return res
        }
        if (msg == 0x020A) { ; WM_MOUSEWHEEL：滚轮改变后立刻截断
            max_val := this._GetHoverSliderMax()
            res := DllCall("comctl32\DefSubclassProc", "Ptr", hwnd, "UInt", msg, "UPtr", wParam, "Ptr", lParam, "Ptr")
            if (SendMessage(0x0400, 0, 0, hwnd) > max_val) {
                SendMessage(0x0405, 1, max_val, hwnd) ; TBM_SETPOS
                this._QueueHoverTransparencySync(max_val)
            }
            return res
        }
        return DllCall("comctl32\DefSubclassProc", "Ptr", hwnd, "UInt", msg, "UPtr", wParam, "Ptr", lParam, "Ptr")
    }

    _QueueHoverTransparencySync(max_val) {
        was_syncing := this._hud_transparency_syncing
        this._hud_transparency_syncing := true
        try {
            if (IsObject(this.view) && ObjHasOwnProp(this.view, "Txt_HudHoverTransparencyVal"))
                this.view.Txt_HudHoverTransparencyVal.Value := String(max_val)
        } catch {
        } finally {
            this._hud_transparency_syncing := was_syncing
        }
        SetTimer(() => this.OnHudTransparencyChange("hover"), -1)
    }

    _GetTransparencyControls(source) {
        if (source == "input")
            return { sld: this.view.Slider_HudInputTransparency, edt: this.view.Txt_HudInputTransparencyVal }
        if (source == "list")
            return { sld: this.view.Slider_HudListTransparency, edt: this.view.Txt_HudListTransparencyVal }
        return { sld: this.view.Slider_HudHoverTransparency, edt: this.view.Txt_HudHoverTransparencyVal }
    }

    _GetSelectedHudDockMode() {
        return (this.view.Ddl_HudDockMode.Value == 2) ? "bottom" : "cursor"
    }

    _SaveControlsToHudDraft(mode) {
        mode := (mode == "bottom") ? "bottom" : "cursor"
        it := Integer(this.view.Slider_HudInputTransparency.Value)
        lt := Integer(this.view.Slider_HudListTransparency.Value)
        ht := Integer(this.view.Slider_HudHoverTransparency.Value)
        max_hover := Min(it, lt)
        if (ht > max_hover)
            ht := max_hover
        draft := this._hud_drafts.%mode%
        draft.input := it
        draft.list := lt
        draft.hover := ht
    }

    _ApplyHudDraftToControls(mode) {
        mode := (mode == "bottom") ? "bottom" : "cursor"
        draft := this._hud_drafts.%mode%
        it := Integer(draft.input)
        lt := Integer(draft.list)
        ht := Integer(draft.hover)
        max_hover := Min(it, lt)
        if (ht > max_hover)
            ht := max_hover
        was_loading := this._loading_settings
        this._loading_settings := true
        this._hud_transparency_syncing := true
        try {
            this.view.Slider_HudInputTransparency.Value := it
            this.view.Slider_HudListTransparency.Value := lt
            this.view.Slider_HudHoverTransparency.Value := ht
            this.view.Txt_HudInputTransparencyVal.Value := String(it)
            this.view.Txt_HudListTransparencyVal.Value := String(lt)
            this.view.Txt_HudHoverTransparencyVal.Value := String(ht)
            this.view.Txt_HudTransparencyScope.Text := (mode == "bottom") ? "当前编辑：贴边底边透明度" : "当前编辑：光标跟随透明度"
        } finally {
            this._hud_transparency_syncing := false
            this._loading_settings := was_loading
        }
    }

    _CaptureHudState() {
        return {
            enabled: this.view.Chk_HudEnabled.Value ? 1 : 0,
            font: String(this.view.Edit_HudFontSize.Value),
            dock_mode: this._hud_editing_mode,
            hint_idx: this.view.Ddl_HudTextHint.Value,
            drafts: {
                cursor: { input: this._hud_drafts.cursor.input, list: this._hud_drafts.cursor.list, hover: this._hud_drafts.cursor.hover },
                bottom: { input: this._hud_drafts.bottom.input, list: this._hud_drafts.bottom.list, hover: this._hud_drafts.bottom.hover }
            },
            statics: {
                enabled: AppSettings.HUD_Enabled,
                font_size: AppSettings.HUD_FontSize,
                input_transparency: AppSettings.HUD_InputTransparency,
                list_transparency: AppSettings.HUD_ListTransparency,
                hover_transparency: AppSettings.HUD_HoverTransparency,
                text_hint: AppSettings.HUD_TextHint,
                dock_mode: AppSettings.HUD_DockMode,
                bottom_input_transparency: AppSettings.HUD_BottomInputTransparency,
                bottom_list_transparency: AppSettings.HUD_BottomListTransparency,
                bottom_hover_transparency: AppSettings.HUD_BottomHoverTransparency
            }
        }
    }

    _RestoreHudState(snap) {
        if (!IsObject(snap) || !this.is_valid())
            return
        st := snap.statics
        AppSettings.HUD_Enabled := st.enabled
        AppSettings.HUD_FontSize := st.font_size
        AppSettings.HUD_InputTransparency := st.input_transparency
        AppSettings.HUD_ListTransparency := st.list_transparency
        AppSettings.HUD_HoverTransparency := st.hover_transparency
        AppSettings.HUD_TextHint := st.text_hint
        AppSettings.HUD_DockMode := st.dock_mode
        AppSettings.HUD_BottomInputTransparency := st.bottom_input_transparency
        AppSettings.HUD_BottomListTransparency := st.bottom_list_transparency
        AppSettings.HUD_BottomHoverTransparency := st.bottom_hover_transparency
        this._hud_drafts.cursor := { input: snap.drafts.cursor.input, list: snap.drafts.cursor.list, hover: snap.drafts.cursor.hover }
        this._hud_drafts.bottom := { input: snap.drafts.bottom.input, list: snap.drafts.bottom.list, hover: snap.drafts.bottom.hover }
        this._hud_editing_mode := snap.dock_mode
        was_loading := this._loading_settings
        this._loading_settings := true
        try {
            this.view.Chk_HudEnabled.Value := snap.enabled
            this.view.Edit_HudFontSize.Value := snap.font
            this.view.Ddl_HudDockMode.Choose(snap.dock_mode == "bottom" ? 2 : 1)
            this.view.Ddl_HudTextHint.Choose(snap.hint_idx)
            this._ApplyHudDraftToControls(snap.dock_mode)
        } finally {
            this._loading_settings := was_loading
        }
    }

    _BuildHudSettingsMap() {
        this._SaveControlsToHudDraft(this._hud_editing_mode)
        dock_mode := this._GetSelectedHudDockMode()
        cur := this._hud_drafts.cursor
        bot := this._hud_drafts.bottom
        hint := this.view.Ddl_HudTextHint.Value == 2 ? 2 : 5
        norm := AppSettings.NormalizeHudConfig(
            this.view.Chk_HudEnabled.Value ? 1 : 0,
            this.view.Edit_HudFontSize.Value,
            cur.input, cur.list, cur.hover,
            hint,
            dock_mode,
            bot.input, bot.list, bot.hover
        )
        return {
            norm: norm,
            map: Map(
                "Enabled", norm.enabled ? 1 : 0,
                "FontSize", Integer(norm.font_size),
                "InputTransparency", Integer(norm.input_transparency),
                "ListTransparency", Integer(norm.list_transparency),
                "HoverTransparency", Integer(norm.hover_transparency),
                "TextHint", Integer(norm.text_hint),
                "DockMode", String(norm.dock_mode),
                "BottomInputTransparency", Integer(norm.bottom_input_transparency),
                "BottomListTransparency", Integer(norm.bottom_list_transparency),
                "BottomHoverTransparency", Integer(norm.bottom_hover_transparency)
            )
        }
    }

    _ApplyHudNormToSettings(norm) {
        AppSettings.HUD_Enabled := norm.enabled ? 1 : 0
        AppSettings.HUD_FontSize := norm.font_size
        AppSettings.HUD_InputTransparency := norm.input_transparency
        AppSettings.HUD_ListTransparency := norm.list_transparency
        AppSettings.HUD_HoverTransparency := norm.hover_transparency
        AppSettings.HUD_TextHint := norm.text_hint
        AppSettings.HUD_DockMode := norm.dock_mode
        AppSettings.HUD_BottomInputTransparency := norm.bottom_input_transparency
        AppSettings.HUD_BottomListTransparency := norm.bottom_list_transparency
        AppSettings.HUD_BottomHoverTransparency := norm.bottom_hover_transparency
    }

    _RefreshHudPreviewAfterStateChange() {
        if (!this.is_valid())
            return
        if (this._IsHudPaneActive() && this.view.Chk_HudEnabled.Value)
            this._UpdateHudPreview()
        else
            this._HideHudPreview()
    }

    _PersistHudSettings(err_title := "HUD 设置") {
        built := this._BuildHudSettingsMap()
        norm := built.norm
        hud_map := built.map
        has_legacy_input := false
        has_legacy_list := false
        legacy_input := ""
        legacy_list := ""
        if (Type(AppSettings.config_obj) == "Map" && AppSettings.config_obj.Has("HUD") && Type(AppSettings.config_obj["HUD"]) == "Map") {
            hud_obj := AppSettings.config_obj["HUD"]
            if hud_obj.Has("InputAlpha") {
                has_legacy_input := true
                legacy_input := hud_obj["InputAlpha"]
                hud_obj.Delete("InputAlpha")
            }
            if hud_obj.Has("ListAlpha") {
                has_legacy_list := true
                legacy_list := hud_obj["ListAlpha"]
                hud_obj.Delete("ListAlpha")
            }
        }
        try {
            AppSettings.SaveConfigPatch("HUD", hud_map)
        } catch Error as err {
            if (Type(AppSettings.config_obj) == "Map" && AppSettings.config_obj.Has("HUD") && Type(AppSettings.config_obj["HUD"]) == "Map") {
                if has_legacy_input
                    AppSettings.config_obj["HUD"]["InputAlpha"] := legacy_input
                if has_legacy_list
                    AppSettings.config_obj["HUD"]["ListAlpha"] := legacy_list
            }
            if (this.HasProp("_hud_saved_state") && this._hud_saved_state) {
                this._RestoreHudState(this._hud_saved_state)
                this._RefreshHudPreviewAfterStateChange()
            }
            this.ShowModalMsgBox("保存 HUD 设置失败：" . err.Message, err_title, "Icon! 16")
            return false
        }
        this._ApplyHudNormToSettings(norm)
        this._hud_save_pending := false
        if (this.HasProp("_hud_save_timer_fn") && this._hud_save_timer_fn)
            try SetTimer(this._hud_save_timer_fn, 0)
        try AppSettings.UnregisterPendingFlush("ui_hud_cfg")
        if (this.is_valid())
            this._hud_saved_state := this._CaptureHudState()
        if IsSet(HudRuntime)
            try HudRuntime.SyncWithSettings()
        this._RefreshHudPreviewAfterStateChange()
        return true
    }

    _ScheduleHudSave() {
        if (this._loading_settings || this._hud_ui_loading || !this.is_valid())
            return
        this._hud_save_pending := true
        if (!this._hud_save_timer_fn)
            this._hud_save_timer_fn := ObjBindMethod(this, "_FlushHudConfig")
        AppSettings.RegisterPendingFlush("ui_hud_cfg", this._hud_save_timer_fn)
        SetTimer(this._hud_save_timer_fn, -350)
    }

    _FlushHudConfig() {
        try AppSettings.UnregisterPendingFlush("ui_hud_cfg")
        if (this.HasProp("_hud_save_timer_fn") && this._hud_save_timer_fn)
            try SetTimer(this._hud_save_timer_fn, 0)
        if (this._loading_settings || !this.is_valid()) {
            this._hud_save_pending := false
            return true
        }
        ok := false
        try {
            ok := this._PersistHudSettings("HUD 设置") ? true : false
        } catch {
            ok := false
        }
        this._hud_save_pending := false
        return ok
    }

    OnHudDockModeChange(*) {
        if (this._hud_ui_loading || this._loading_settings || !this.is_valid())
            return
        this._SaveControlsToHudDraft(this._hud_editing_mode)
        new_mode := this._GetSelectedHudDockMode()
        this._hud_editing_mode := new_mode
        this._ApplyHudDraftToControls(new_mode)
        this._hud_preview_hover := false
        this._PersistHudSettings("HUD 设置")
    }

    OnHudTransparencyChange(source, *) {
        if (this._hud_transparency_syncing || this._loading_settings)
            return
        it := Integer(this.view.Slider_HudInputTransparency.Value)
        lt := Integer(this.view.Slider_HudListTransparency.Value)
        ht := Integer(this.view.Slider_HudHoverTransparency.Value)
        max_hover := Min(it, lt)
        this._hud_transparency_syncing := true
        try {
            if (ht > max_hover) {
                ht := max_hover
                this.view.Slider_HudHoverTransparency.Value := ht
            }
            this.view.Txt_HudInputTransparencyVal.Value := String(it)
            this.view.Txt_HudListTransparencyVal.Value := String(lt)
            this.view.Txt_HudHoverTransparencyVal.Value := String(ht)
        } finally {
            this._hud_transparency_syncing := false
        }
        this._SaveControlsToHudDraft(this._hud_editing_mode)
        if (!this._hud_ui_loading && this._IsHudPaneActive()) {
            if (source == "hover")
                this._hud_preview_hover := true
            else if (source == "input" || source == "list")
                this._hud_preview_hover := false
            this._UpdateHudPreview()
        }
        this._ScheduleHudSave()
    }

    OnHudTransparencyEditChange(source, *) {
        if (this._hud_transparency_syncing || this._hud_ui_loading || this._loading_settings)
            return
        pair := this._GetTransparencyControls(source)
        raw := Trim(String(pair.edt.Value))
        if (raw == "" || !RegExMatch(raw, "^\d+$"))
            return
        val := Integer(raw)
        if (val < 0 || val > 255)
            return
        it := Integer(this.view.Slider_HudInputTransparency.Value)
        lt := Integer(this.view.Slider_HudListTransparency.Value)
        if (source == "hover") {
            if (val > Min(it, lt))
                return
        }
        this._hud_transparency_syncing := true
        try {
            pair.sld.Value := val
            if (source == "input")
                it := val
            else if (source == "list")
                lt := val
            max_hover := Min(it, lt)
            if (Integer(this.view.Slider_HudHoverTransparency.Value) > max_hover) {
                this.view.Slider_HudHoverTransparency.Value := max_hover
                this.view.Txt_HudHoverTransparencyVal.Value := String(max_hover)
            }
        } finally {
            this._hud_transparency_syncing := false
        }
        this._SaveControlsToHudDraft(this._hud_editing_mode)
        if (this._IsHudPaneActive()) {
            if (source == "hover")
                this._hud_preview_hover := true
            else
                this._hud_preview_hover := false
            this._UpdateHudPreview()
        }
        this._ScheduleHudSave()
    }

    OnHudTransparencyEditCommit(source, *) {
        if (this._hud_transparency_syncing || this._hud_ui_loading || this._loading_settings || !this.is_valid())
            return
        pair := this._GetTransparencyControls(source)
        raw := Trim(String(pair.edt.Value))
        if (raw == "" || !RegExMatch(raw, "^\d+$"))
            val := Integer(pair.sld.Value)
        else
            val := Max(0, Min(255, Integer(raw)))
        it := Integer(this.view.Slider_HudInputTransparency.Value)
        lt := Integer(this.view.Slider_HudListTransparency.Value)
        ht := Integer(this.view.Slider_HudHoverTransparency.Value)
        if (source == "input")
            it := val
        else if (source == "list")
            lt := val
        else
            ht := val
        max_hover := Min(it, lt)
        if (ht > max_hover)
            ht := max_hover
        this._hud_transparency_syncing := true
        try {
            this.view.Slider_HudInputTransparency.Value := it
            this.view.Slider_HudListTransparency.Value := lt
            this.view.Slider_HudHoverTransparency.Value := ht
            this.view.Txt_HudInputTransparencyVal.Value := String(it)
            this.view.Txt_HudListTransparencyVal.Value := String(lt)
            this.view.Txt_HudHoverTransparencyVal.Value := String(ht)
        } finally {
            this._hud_transparency_syncing := false
        }
        this._SaveControlsToHudDraft(this._hud_editing_mode)
        if (this._IsHudPaneActive()) {
            if (source == "hover")
                this._hud_preview_hover := true
            else
                this._hud_preview_hover := false
        }
        this._FlushHudConfig()
    }

    OnHudEnabledClick(*) {
        if (this._hud_ui_loading || this._loading_settings || !this.is_valid())
            return
        this._PersistHudSettings("HUD 设置")
    }

    OnHudTextHintChange(*) {
        if (this._hud_ui_loading || this._loading_settings || !this.is_valid())
            return
        this._PersistHudSettings("HUD 设置")
    }

    OnHudFontSizeChange(*) {
        if (this._hud_ui_loading || this._loading_settings || !this.is_valid())
            return
        if (this._IsHudPaneActive())
            this._UpdateHudPreview()
        this._ScheduleHudSave()
    }

    OnHudFontSizeCommit(*) {
        if (this._hud_ui_loading || this._loading_settings || !this.is_valid())
            return
        this._FlushHudConfig()
    }
}
