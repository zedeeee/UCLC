#Requires AutoHotkey v2.0
#Include "..\..\src\shell\overlay\GdipRuntime.ahk"
#Include "CatiaPathProbe.ahk"

; CATIA V5「属性 / Properties」像素风配置对话框
; 使用 class extends Gui + Win32 EnableWindow 实现 Owner 模态，零裸 Gui( / MsgBox
class CatiaPropsDialog extends Gui {
    static DEFAULT_GRAPHIC_DIR := ""
    static DIALOG_W := 548
    static DIALOG_H := 600
    static _instance := ""

    static Open(owner_hwnd := 0, cur_cfg := "", on_apply := "", on_reset := "") {
        if IsObject(this._instance) {
            try this._instance._Close(false)
        }
        this._instance := ""
        dlg := ""
        try {
            dlg := CatiaPropsDialog(owner_hwnd, cur_cfg, on_apply, on_reset)
            this._instance := dlg
            dlg._ShowDialog()
        } catch as e {
            if IsObject(dlg) {
                try dlg._Close(false)
            }
            this._instance := ""
            throw e
        }
        return dlg
    }

    __New(owner_hwnd := 0, cur_cfg := "", on_apply := "", on_reset := "") {
        opts := owner_hwnd ? ("+Owner" . owner_hwnd . " -MaximizeBox -MinimizeBox") : "-MaximizeBox -MinimizeBox"
        ; WS_CLIPCHILDREN (+0x02000000) 严禁父窗口背景擦除覆盖任何子控件
        opts .= " -Resize +0x02000000"
        super.__New(opts, "CATIA 选边智能推荐 - 属性")

        this._owner_hwnd := owner_hwnd ? Integer(owner_hwnd) : 0
        this._owner_disabled := false
        this._owner_restored := false
        this._on_apply := on_apply
        this._on_reset := on_reset
        this._destroyed := false
        this._runtime_acquired := false
        this._syncing := false
        this._graphic_dir := CatiaPathProbe.ResolveGraphicDir(CatiaPropsDialog.DEFAULT_GRAPHIC_DIR)

        this._bg_slot := { hdc: 0, hbm: 0, hbm_old: 0, p_bits: 0, w: 0, h: 0 }
        this._bg_brush := 0
        this._bg_dirty := true
        this._white_brush := 0
        this._null_brush := DllCall("GetStockObject", "Int", 5, "Ptr") ; NULL_BRUSH / HOLLOW_BRUSH
        this._label_colors := Map()
        this._white_bg_controls := Map()

        this._cb_erase := ObjBindMethod(this, "_OnEraseBkgnd")
        this._cb_ctlcolor_static := ObjBindMethod(this, "_OnCtlColorStatic")
        this._cb_ctlcolor_btn := ObjBindMethod(this, "_OnCtlColorBtn")
        this._cb_ctlcolor_edit := ObjBindMethod(this, "_OnCtlColorEdit")
        this._cb_close := ObjBindMethod(this, "_OnGuiClose")
        this._cb_escape := ObjBindMethod(this, "_OnEscape")

        ; 先禁用父窗口，任何退出路径都会在 _Close 的 finally 语义下恢复
        if (this._owner_hwnd && DllCall("IsWindow", "Ptr", this._owner_hwnd, "Int")) {
            DllCall("EnableWindow", "Ptr", this._owner_hwnd, "Int", 0)
            this._owner_disabled := true
        }

        try {
            _GdipRuntime.Acquire()
            this._runtime_acquired := true
            this._white_brush := DllCall("CreateSolidBrush", "UInt", 0x00FFFFFF, "Ptr")
            this.SetFont("s9", "Microsoft YaHei UI")
            this._BuildControls()
            this._LoadConfig(cur_cfg)
        } catch as e {
            this._Close(false)
            throw e
        }

        OnMessage(0x0014, this._cb_erase)           ; WM_ERASEBKGND
        OnMessage(0x0138, this._cb_ctlcolor_static) ; WM_CTLCOLORSTATIC
        OnMessage(0x0135, this._cb_ctlcolor_btn)    ; WM_CTLCOLORBTN
        OnMessage(0x0133, this._cb_ctlcolor_edit)   ; WM_CTLCOLOREDIT
        this.OnEvent("Close", this._cb_close)
        this.OnEvent("Escape", this._cb_escape)
    }

    __Delete() {
        try this._RestoreOwner(false)
    }

    _ShowDialog() {
        this._PaintBackground()
        this.Show("w" . CatiaPropsDialog.DIALOG_W . " h" . CatiaPropsDialog.DIALOG_H)
        this._bg_dirty := true
        this._PaintBackground()
        ; 取消顶栏 ReadOnly Edit 默认全选蓝条并把焦点移到确定按钮
        try SendMessage(0x00B1, 0, 0, this._ctl_sel_text.Hwnd)
        try this._ctl_ok.Focus()
        ; RDW_INVALIDATE(1) | RDW_ERASE(4) | RDW_ALLCHILDREN(0x80) | RDW_UPDATENOW(0x100) | RDW_FRAME(0x400)
        try DllCall("RedrawWindow", "Ptr", this.Hwnd, "Ptr", 0, "Ptr", 0, "UInt", 0x0585)
        return this
    }

    Destroy() {
        this._Close(true)
    }

    _Close(activate_owner := true) {
        if (this._destroyed)
            return
        this._destroyed := true
        try {
            if IsObject(this._cb_erase)
                OnMessage(0x0014, this._cb_erase, 0)
            if IsObject(this._cb_ctlcolor_static)
                OnMessage(0x0138, this._cb_ctlcolor_static, 0)
            if IsObject(this._cb_ctlcolor_btn)
                OnMessage(0x0135, this._cb_ctlcolor_btn, 0)
            if IsObject(this._cb_ctlcolor_edit)
                OnMessage(0x0133, this._cb_ctlcolor_edit, 0)
            if IsObject(this._cb_close)
                this.OnEvent("Close", this._cb_close, 0)
            if IsObject(this._cb_escape)
                this.OnEvent("Escape", this._cb_escape, 0)
        } catch {
        }
        try this._ReleaseBackground()
        if (this._white_brush) {
            try DllCall("DeleteObject", "Ptr", this._white_brush)
            this._white_brush := 0
        }
        if (this._runtime_acquired) {
            this._runtime_acquired := false
            try _GdipRuntime.Release()
        }
        try this._RestoreOwner(activate_owner)
        try super.Destroy()
        ; 断开 this -> _cb_* -> this 引用环，避免引用计数无法归零导致泄漏
        this._cb_erase := ""
        this._cb_ctlcolor_static := ""
        this._cb_ctlcolor_btn := ""
        this._cb_ctlcolor_edit := ""
        this._cb_close := ""
        this._cb_escape := ""
        this._label_colors := Map()
        this._white_bg_controls := Map()
        if IsObject(CatiaPropsDialog._instance) {
            if (CatiaPropsDialog._instance == this)
                CatiaPropsDialog._instance := ""
        }
    }

    _RestoreOwner(activate := true) {
        if (this._owner_restored)
            return
        this._owner_restored := true
        if (this._owner_disabled) {
            try {
                if (this._owner_hwnd && DllCall("IsWindow", "Ptr", this._owner_hwnd, "Int"))
                    DllCall("EnableWindow", "Ptr", this._owner_hwnd, "Int", 1)
            } catch {
            }
            this._owner_disabled := false
            if (activate && this._owner_hwnd && DllCall("IsWindow", "Ptr", this._owner_hwnd, "Int")) {
                try WinActivate("ahk_id " . this._owner_hwnd)
                try DllCall("SetForegroundWindow", "Ptr", this._owner_hwnd)
            }
        }
    }

    ; ---------------- 控件构建 ----------------

    _BuildControls() {
        ; 顶栏：当前选择 白底细框
        this._AddLabel("当前选择:", 20, 12, 72, 20, 0x1F2430)
        this._ctl_sel_text := this.Add("Edit", "x94 y8 w434 h22 ReadOnly -VScroll -Theme", "面/实体.1/0 —（在 CATIA 中选择边后自动识别）")
        this._white_bg_controls[this._ctl_sel_text.Hwnd] := true

        ; 单 Tab「相似边筛选」文字（底图由 GDI+ 绘制凹槽页签）
        this._AddLabel("相似边筛选", 24, 42, 100, 18, 0x223355, true)

        ; ---- 分组 1：匹配范围与触发 ----
        this._AddGroupTitle("匹配范围与触发", 20, 72)
        this._AddLabel("默认搜索范围", 28, 102, 130, 20)
        this._ctl_scope := this.Add("Edit", "x170 y97 w150 h24 ReadOnly -Theme", "当前 Body（固定）")
        this._white_bg_controls[this._ctl_scope.Hwnd] := true
        this._AddLabel("相切边过滤：始终开启（固定）", 326, 102, 200, 20, 0x4B5570)
        this._AddLabel("选区确认间隔 ms", 28, 130, 130, 20)
        this._ctl_poll := this.Add("Edit", "x170 y126 w90 h22 -Theme")
        this._AddLabel("悬停防抖 ms", 300, 130, 100, 20)
        this._ctl_debounce := this.Add("Edit", "x406 y126 w90 h22 -Theme")
        this._ctl_allow_dialog := this.Add("CheckBox", "x28 y154 w420 h22 -Theme", "启用对话框态联动 (待实机验证)")

        ; ---- 分组 2：角度与长度容差 ----
        this._AddGroupTitle("角度与长度容差", 20, 180)
        this._AddLabel("拔模角度容差", 28, 208, 130, 20)
        this._ctl_angle_slider := this.Add("Slider", "x170 y206 w170 h26 Range0-890 AltSubmit ToolTip -Theme")
        this._ctl_angle_edit := this.Add("Edit", "x350 y206 w70 h22 -Theme")
        this._AddLabel("长度容差 mm", 28, 238, 130, 20)
        this._ctl_len_tol := this.Add("Edit", "x170 y234 w90 h22 -Theme")
        this._AddLabel("严格平行容差 °", 300, 238, 100, 20)
        this._ctl_dir_tol := this.Add("Edit", "x406 y234 w90 h22 -Theme")
        this._AddLabel("严格等长容差 mm", 28, 264, 130, 20)
        this._ctl_strict_len := this.Add("Edit", "x170 y260 w90 h22 -Theme")
        this._AddLabel("长度容差：0=最高精度, -1=任意长", 266, 264, 260, 20, 0x4B5570)

        ; ---- 分组 3：非相切 (C0) 与性能保护 ----
        this._AddGroupTitle("非相切 (C0) 与性能保护", 20, 286)
        this._AddLabel("C0 折角阈值 °", 28, 316, 130, 20)
        this._ctl_c0_slider := this.Add("Slider", "x170 y314 w170 h26 Range5-890 AltSubmit ToolTip -Theme")
        this._ctl_c0_edit := this.Add("Edit", "x350 y314 w70 h22 -Theme")
        this._AddLabel("自由曲面边（未判定）策略", 28, 344, 180, 20)
        this._ctl_unknown_strategy := this.Add("DropDownList", "x210 y340 w190 h24 Choose1 AltSubmit -Theme", ["保留（默认）", "排除"])
        this._AddLabel("候选边数熔断上限", 28, 372, 130, 20)
        this._ctl_max_edges := this.Add("Edit", "x170 y368 w90 h22 -Theme")
        this._AddLabel("扫描超时熔断 ms", 300, 372, 100, 20)
        this._ctl_max_ms := this.Add("Edit", "x406 y368 w90 h22 -Theme")

        ; ---- 分组 4：CATIA 图形资源 ----
        this._AddGroupTitle("CATIA 图形资源", 20, 394)
        this._AddLabel("CATIA graphic 目录", 28, 424, 130, 20)
        this._ctl_graphic_dir := this.Add("Edit", "x170 y420 w266 h22 -Theme")
        this._ctl_browse := this.Add("Button", "x444 y419 w84 h24 -Theme", "浏览...")
        this._ctl_detect := this.Add("Button", "x444 y451 w84 h24 -Theme", "检测图标")
        this._ctl_icon_status := this._AddLabel("检测图标：待检测", 28, 453, 406, 20, 0x4B5570)

        ; 内联校验状态条（禁止弹裸 MsgBox）
        this._ctl_status := this._AddLabel("", 28, 484, 500, 22, 0x255D9E, true)

        ; 底部按钮：恢复默认（类似参考图右上排“更多...”）+ 确定 / 应用 / 关闭
        this._ctl_reset := this.Add("Button", "x444 y514 w84 h24 -Theme", "恢复默认")
        this._ctl_ok := this.Add("Button", "x270 y552 w82 h28 Default -Theme", "   确定")
        this._ctl_apply := this.Add("Button", "x358 y552 w82 h28 -Theme", "   应用")
        this._ctl_cancel := this.Add("Button", "x446 y552 w82 h28 -Theme", "   关闭")

        ; 尝试附加 CATIA 运行时按钮图标（缺失则自动跳过）
        this._AttachButtonIcon(this._ctl_ok, 270, 552, 8, 7, ["icons/PushButtonOKUp.bmp", "icons/GreenBall.bmp"])
        this._AttachButtonIcon(this._ctl_apply, 358, 552, 8, 7, ["icons/PushButtonApplyUp.bmp", "icons/GreenBall.bmp"])
        this._AttachButtonIcon(this._ctl_cancel, 446, 552, 8, 7, ["icons/PushButtonCancelUp.bmp", "icons/GreenBall.bmp"])

        ; ---- 事件绑定 ----
        this._ctl_angle_slider.OnEvent("Change", ObjBindMethod(this, "_OnAngleSlider"))
        this._ctl_angle_edit.OnEvent("Change", ObjBindMethod(this, "_OnAngleEditChange"))
        this._ctl_c0_slider.OnEvent("Change", ObjBindMethod(this, "_OnC0Slider"))
        this._ctl_c0_edit.OnEvent("Change", ObjBindMethod(this, "_OnC0EditChange"))
        this._ctl_browse.OnEvent("Click", ObjBindMethod(this, "_OnBrowse"))
        this._ctl_detect.OnEvent("Click", ObjBindMethod(this, "_OnDetectIcons"))
        this._ctl_reset.OnEvent("Click", ObjBindMethod(this, "_OnReset"))
        this._ctl_ok.OnEvent("Click", ObjBindMethod(this, "_OnOK"))
        this._ctl_apply.OnEvent("Click", ObjBindMethod(this, "_OnApplyClick"))
        this._ctl_cancel.OnEvent("Click", ObjBindMethod(this, "_OnCancelClick"))
    }

    _AddLabel(text, x, y, w, h, rgb := 0x1F2430, bold := false) {
        if (bold)
            this.SetFont("s9 bold", "Microsoft YaHei UI")
        else
            this.SetFont("s9", "Microsoft YaHei UI")
        ctl := this.Add("Text", Format("x{} y{} w{} h{} BackgroundTrans", x, y, w, h), text)
        this._label_colors[ctl.Hwnd] := rgb ? rgb : 0x1F2430
        return ctl
    }

    _AddGroupTitle(text, x, y) {
        return this._AddLabel(text, x, y, 320, 20, 0x23579B, true)
    }

    _AttachButtonIcon(btn, btn_x, btn_y, offset_x, offset_y, rel_list) {
        for rel in rel_list {
            full := RTrim(this._graphic_dir, "\/") . "\" . StrReplace(rel, "/", "\")
            if (this._graphic_dir != "" && FileExist(full)) {
                try {
                    pic := this.Add("Picture", Format("x{} y{} w15 h15 BackgroundTrans +Disabled", btn_x + offset_x, btn_y + offset_y), full)
                    return pic
                } catch {
                    return ""
                }
            }
        }
        return ""
    }

    ; ---------------- 配置读写与校验 ----------------

    _GetLimits() {
        if IsSet(AppSettings) && AppSettings.HasMethod("GetEdgeAdvisorLimits") {
            try {
                lim := AppSettings.GetEdgeAdvisorLimits()
                if IsObject(lim)
                    return lim
            }
        }
        return Map(
            "angle_tol_deg", Map("min", 0.0, "max", 89.0, "default", 5.0),
            "len_tol_mm", Map("min", -1.0, "max", 1000.0, "default", 0.1),
            "sharp_angle_tol_deg", Map("min", 0.5, "max", 89.0, "default", 5.0),
            "strict_dir_tol_deg", Map("min", 0.01, "max", 10.0, "default", 0.1),
            "strict_len_tol_mm", Map("min", 0.001, "max", 10.0, "default", 0.01),
            "debounce_ms", Map("min", 50, "max", 2000, "default", 200),
            "poll_ms", Map("min", 100, "max", 2000, "default", 200),
            "max_edges", Map("min", 50, "max", 10000, "default", 2500),
            "max_ms", Map("min", 200, "max", 20000, "default", 3500)
        )
    }

    _Defaults() {
        def := Map(
            "scope", "body",
            "angle_tol_deg", 5.0,
            "len_tol_mm", 0.1,
            "sharp_angle_tol_deg", 5.0,
            "strict_dir_tol_deg", 0.1,
            "strict_len_tol_mm", 0.01,
            "keep_unknown_sharp", true,
            "allow_dialog_mode", false,
            "debounce_ms", 200,
            "poll_ms", 200,
            "max_edges", 2500,
            "max_ms", 3500,
            "b27_graphic_dir", ""
        )
        if IsSet(AppSettings) && AppSettings.HasMethod("GetDefaultEdgeAdvisorConfig") {
            try {
                src := AppSettings.GetDefaultEdgeAdvisorConfig()
                if IsObject(src) {
                    for key, def_val in def {
                        if (key == "b27_graphic_dir")
                            continue
                        def[key] := this._CfgGet(src, key, def_val)
                    }
                }
            }
        }
        def["b27_graphic_dir"] := CatiaPathProbe.ResolveGraphicDir(CatiaPropsDialog.DEFAULT_GRAPHIC_DIR)
        return def
    }

    _CfgGet(cfg, key, default := "") {
        if !IsObject(cfg)
            return default
        if (cfg is Map)
            return cfg.Has(key) ? cfg[key] : default
        if cfg.HasProp(key)
            return cfg.%key%
        return default
    }

    _LoadConfig(cur_cfg) {
        defaults := this._Defaults()
        cfg := Map()
        for key, def_val in defaults {
            cfg[key] := this._CfgGet(cur_cfg, key, def_val)
        }
        cfg["b27_graphic_dir"] := CatiaPathProbe.ResolveGraphicDir(Trim(String(cfg["b27_graphic_dir"])))
        this._ApplyCfgToControls(cfg)
    }

    _ToBool(v) {
        if IsInteger(v) || IsFloat(v)
            return (v ? true : false)
        s := StrLower(Trim(String(v)))
        if (s == "1" || s == "true" || s == "yes" || s == "on")
            return true
        return false
    }

    _ToNum(v, default) {
        if IsNumber(v)
            return v + 0.0
        s := Trim(String(v))
        if RegExMatch(s, "^[+-]?(?:\d+(?:\.\d*)?|\.\d+)")
            return s + 0.0
        return default
    }

    _ClampNum(v, minv, maxv) {
        n := this._ToNum(v, minv)
        if (n < minv)
            return minv
        if (n > maxv)
            return maxv
        return n
    }

    _ClampInt(v, minv, maxv) {
        return Integer(Round(this._ClampNum(v, minv, maxv)))
    }

    _NormLenTol(v, default := 0.1, minv := -1.0, maxv := 1000.0) {
        if !IsNumber(v)
            return default
        n := v + 0.0
        if (n < 0)
            return minv
        if (n > maxv)
            return maxv
        return n
    }

    _FmtNum(v, max_dec := 4) {
        fmt := "{1:." . max_dec . "f}"
        s := Format(fmt, v)
        s := RTrim(s, "0")
        s := RTrim(s, ".")
        if (s == "" || s == "-")
            return "0"
        return s
    }

    _ApplyCfgToControls(cfg) {
        this._syncing := true
        try {
            lim := this._GetLimits()
            ; 范围固定为 body（不再接受 part_visible）
            poll_ms := this._ClampInt(this._CfgGet(cfg, "poll_ms", lim["poll_ms"]["default"]), lim["poll_ms"]["min"], lim["poll_ms"]["max"])
            debounce_ms := this._ClampInt(this._CfgGet(cfg, "debounce_ms", lim["debounce_ms"]["default"]), lim["debounce_ms"]["min"], lim["debounce_ms"]["max"])
            this._ctl_poll.Value := String(poll_ms)
            this._ctl_debounce.Value := String(debounce_ms)
            this._ctl_allow_dialog.Value := this._ToBool(this._CfgGet(cfg, "allow_dialog_mode", false)) ? 1 : 0

            angle := this._ClampNum(this._CfgGet(cfg, "angle_tol_deg", lim["angle_tol_deg"]["default"]), lim["angle_tol_deg"]["min"], lim["angle_tol_deg"]["max"])
            this._ctl_angle_slider.Value := Integer(Round(angle * 10))
            this._ctl_angle_edit.Value := Format("{1:.1f} °", angle)

            len_lim := lim["len_tol_mm"]
            len_tol := this._NormLenTol(this._ToNum(this._CfgGet(cfg, "len_tol_mm", len_lim["default"]), len_lim["default"]), len_lim["default"], len_lim["min"], len_lim["max"])
            dir_tol := this._ClampNum(this._CfgGet(cfg, "strict_dir_tol_deg", lim["strict_dir_tol_deg"]["default"]), lim["strict_dir_tol_deg"]["min"], lim["strict_dir_tol_deg"]["max"])
            strict_len := this._ClampNum(this._CfgGet(cfg, "strict_len_tol_mm", lim["strict_len_tol_mm"]["default"]), lim["strict_len_tol_mm"]["min"], lim["strict_len_tol_mm"]["max"])
            this._ctl_len_tol.Value := this._FmtNum(len_tol, 4)
            this._ctl_dir_tol.Value := this._FmtNum(dir_tol, 4)
            this._ctl_strict_len.Value := this._FmtNum(strict_len, 4)

            c0 := this._ClampNum(this._CfgGet(cfg, "sharp_angle_tol_deg", lim["sharp_angle_tol_deg"]["default"]), lim["sharp_angle_tol_deg"]["min"], lim["sharp_angle_tol_deg"]["max"])
            this._ctl_c0_slider.Value := Integer(Round(c0 * 10))
            this._ctl_c0_edit.Value := Format("{1:.1f} °", c0)

            keep_unknown := this._ToBool(this._CfgGet(cfg, "keep_unknown_sharp", true))
            this._ctl_unknown_strategy.Choose(keep_unknown ? 1 : 2)

            max_edges := this._ClampInt(this._CfgGet(cfg, "max_edges", lim["max_edges"]["default"]), lim["max_edges"]["min"], lim["max_edges"]["max"])
            max_ms := this._ClampInt(this._CfgGet(cfg, "max_ms", lim["max_ms"]["default"]), lim["max_ms"]["min"], lim["max_ms"]["max"])
            this._ctl_max_edges.Value := String(max_edges)
            this._ctl_max_ms.Value := String(max_ms)

            raw_graphic_dir := Trim(String(this._CfgGet(cfg, "b27_graphic_dir", "")))
            resolved_graphic_dir := CatiaPathProbe.ResolveGraphicDir(raw_graphic_dir)
            this._ctl_graphic_dir.Value := (resolved_graphic_dir != "") ? resolved_graphic_dir : raw_graphic_dir
            if (resolved_graphic_dir != this._graphic_dir) {
                this._graphic_dir := resolved_graphic_dir
                this._bg_dirty := true
            }
            this._UpdateIconStatus()
        } finally {
            this._syncing := false
        }
    }

    _ReadNumber(text, label, minv, maxv, is_int := false) {
        s := Trim(String(text))
        s := StrReplace(s, "°", "")
        s := StrReplace(s, "mm", "")
        s := Trim(s)
        if !RegExMatch(s, "^[+-]?(?:\d+(?:\.\d*)?|\.\d+)$")
            throw Error(label . " 需为数字")
        v := s + 0.0
        if (is_int)
            v := Round(v)
        else
            v := Round(v, 4)
        if (v < minv)
            v := minv
        if (v > maxv)
            v := maxv
        return v
    }

    _ReadLenTol(text, label, minv := -1.0, maxv := 1000.0) {
        s := Trim(String(text))
        s := StrReplace(s, "mm", "")
        s := Trim(s)
        if !RegExMatch(s, "^[+-]?(?:\d+(?:\.\d*)?|\.\d+)$")
            throw Error(label . " 需为数字")
        v := Round(s + 0.0, 4)
        if (v < 0)
            return minv
        if (v > maxv)
            return maxv
        return v
    }

    _BuildCfgFromControls() {
        lim := this._GetLimits()
        poll_ms := this._ReadNumber(this._ctl_poll.Value, "选区确认间隔", lim["poll_ms"]["min"], lim["poll_ms"]["max"], true)
        debounce_ms := this._ReadNumber(this._ctl_debounce.Value, "悬停防抖", lim["debounce_ms"]["min"], lim["debounce_ms"]["max"], true)
        angle := this._ReadNumber(this._ctl_angle_edit.Value, "拔模角度容差", lim["angle_tol_deg"]["min"], lim["angle_tol_deg"]["max"], false)
        len_tol := this._ReadLenTol(this._ctl_len_tol.Value, "长度容差", lim["len_tol_mm"]["min"], lim["len_tol_mm"]["max"])
        dir_tol := this._ReadNumber(this._ctl_dir_tol.Value, "严格平行容差", lim["strict_dir_tol_deg"]["min"], lim["strict_dir_tol_deg"]["max"], false)
        strict_len := this._ReadNumber(this._ctl_strict_len.Value, "严格等长容差", lim["strict_len_tol_mm"]["min"], lim["strict_len_tol_mm"]["max"], false)
        c0 := this._ReadNumber(this._ctl_c0_edit.Value, "C0 折角阈值", lim["sharp_angle_tol_deg"]["min"], lim["sharp_angle_tol_deg"]["max"], false)
        max_edges := this._ReadNumber(this._ctl_max_edges.Value, "候选边数熔断上限", lim["max_edges"]["min"], lim["max_edges"]["max"], true)
        max_ms := this._ReadNumber(this._ctl_max_ms.Value, "扫描超时熔断", lim["max_ms"]["min"], lim["max_ms"]["max"], true)

        graphic_dir := CatiaPathProbe.ResolveGraphicDir(Trim(String(this._ctl_graphic_dir.Value)))

        scope := "body"
        keep_unknown := (this._ctl_unknown_strategy.Value == 1)
        allow_dialog := (this._ctl_allow_dialog.Value != 0)

        cfg := Map(
            "scope", scope,
            "angle_tol_deg", angle,
            "len_tol_mm", len_tol,
            "sharp_angle_tol_deg", c0,
            "strict_dir_tol_deg", dir_tol,
            "strict_len_tol_mm", strict_len,
            "keep_unknown_sharp", keep_unknown,
            "allow_dialog_mode", allow_dialog,
            "debounce_ms", debounce_ms,
            "poll_ms", poll_ms,
            "max_edges", max_edges,
            "max_ms", max_ms,
            "b27_graphic_dir", graphic_dir
        )
        ; 将夹紧后的值回写控件并刷新图标检测状态
        this._ApplyCfgToControls(cfg)
        return cfg
    }

    _SetStatus(text, is_error := false) {
        if !IsObject(this._ctl_status)
            return
        this._ctl_status.Text := String(text)
        this._label_colors[this._ctl_status.Hwnd] := is_error ? 0xB03A2E : 0x255D9E
        if (this.Hwnd)
            try DllCall("RedrawWindow", "Ptr", this.Hwnd, "Ptr", 0, "Ptr", 0, "UInt", 0x0185)
    }

    _UpdateIconStatus() {
        icons := [
            "icons/normal/I_FilletEdge.bmp",
            "icons/small/I_FilletEdge.bmp",
            "icons/normal/I_Chamfer.bmp",
            "icons/small/I_Chamfer.bmp",
            "icons/normal/I_Select.bmp",
            "icons/normal/I_QsrSharpEdges.bmp",
            "icons/normal/I_Parallel.bmp",
            "icons/normal/I_Loop.bmp",
            "icons/normal/I_DesPrim2D_Ring.bmp",
            "icons/normal/I_CCVFilletRadius.bmp",
            "icons/normal/I_DesPropagation.bmp",
            "icons/normal/I_Properties.bmp",
            "icons/GreenBall.bmp"
        ]
        found := 0
        first_missing := ""
        missing_n := 0
        base := CatiaPathProbe.ResolveGraphicDir(this._graphic_dir)
        if (base == "") {
            txt := "未自动检测到 CATIA 图标目录，请手动选择 resources\graphic"
            if IsObject(this._ctl_icon_status) {
                this._ctl_icon_status.Text := txt
                this._label_colors[this._ctl_icon_status.Hwnd] := 0xB03A2E
            }
            if (this.Hwnd)
                try DllCall("InvalidateRect", "Ptr", this.Hwnd, "Ptr", 0, "Int", 1)
            return
        }
        if IsObject(this._ctl_icon_status)
            this._label_colors[this._ctl_icon_status.Hwnd] := 0x4B5570
        for rel in icons {
            full := base . "\" . StrReplace(rel, "/", "\")
            if FileExist(full) {
                found += 1
            } else {
                missing_n += 1
                if (first_missing == "")
                    first_missing := rel
            }
        }
        txt := Format("检测图标：已找到 {}/{} 项", found, icons.Length)
        if (missing_n > 0) {
            txt .= "；缺失 " . missing_n . " 项（如 " . first_missing . "）"
            if (found == 0)
                txt .= "，将使用矢量降级图标"
        }
        if IsObject(this._ctl_icon_status)
            this._ctl_icon_status.Text := txt
        if (this.Hwnd)
            try DllCall("InvalidateRect", "Ptr", this.Hwnd, "Ptr", 0, "Int", 1)
    }

    ; ---------------- 控件事件 ----------------

    _OnAngleSlider(*) {
        if (this._syncing)
            return
        val := Round(this._ctl_angle_slider.Value / 10.0, 1)
        this._syncing := true
        try {
            this._ctl_angle_edit.Value := Format("{1:.1f} °", val)
        } finally {
            this._syncing := false
        }
        this._SetStatus("")
    }

    _OnAngleEditChange(*) {
        if (this._syncing)
            return
        s := StrReplace(Trim(String(this._ctl_angle_edit.Value)), "°", "")
        s := Trim(s)
        if RegExMatch(s, "^[+-]?(?:\d+(?:\.\d*)?|\.\d+)$") {
            v := s + 0.0
            if (v < 0.0)
                v := 0.0
            if (v > 89.0)
                v := 89.0
            this._syncing := true
            try {
                this._ctl_angle_slider.Value := Integer(Round(v * 10))
            } finally {
                this._syncing := false
            }
            this._SetStatus("")
        }
    }

    _OnC0Slider(*) {
        if (this._syncing)
            return
        val := Round(this._ctl_c0_slider.Value / 10.0, 1)
        this._syncing := true
        try {
            this._ctl_c0_edit.Value := Format("{1:.1f} °", val)
        } finally {
            this._syncing := false
        }
        this._SetStatus("")
    }

    _OnC0EditChange(*) {
        if (this._syncing)
            return
        s := StrReplace(Trim(String(this._ctl_c0_edit.Value)), "°", "")
        s := Trim(s)
        if RegExMatch(s, "^[+-]?(?:\d+(?:\.\d*)?|\.\d+)$") {
            v := s + 0.0
            if (v < 0.5)
                v := 0.5
            if (v > 89.0)
                v := 89.0
            this._syncing := true
            try {
                this._ctl_c0_slider.Value := Integer(Round(v * 10))
            } finally {
                this._syncing := false
            }
            this._SetStatus("")
        }
    }

    _OnBrowse(*) {
        start_dir := Trim(String(this._ctl_graphic_dir.Value))
        if (start_dir == "" || !DirExist(start_dir))
            start_dir := "*" . this._graphic_dir
        else
            start_dir := "*" . start_dir
        picked := ""
        try picked := DirSelect(start_dir, 3, "选择 CATIA graphic 资源目录")
        if (picked == "")
            return
        picked := RTrim(picked, "\/")
        this._ctl_graphic_dir.Value := picked
        resolved := CatiaPathProbe.ResolveGraphicDir(picked)
        this._graphic_dir := resolved
        this._bg_dirty := true
        this._UpdateIconStatus()
        if (resolved == "")
            this._SetStatus("未自动检测到 CATIA 图标目录，请手动选择 resources\graphic", true)
        else
            this._SetStatus("图形资源目录已更新", false)
        try DllCall("InvalidateRect", "Ptr", this.Hwnd, "Ptr", 0, "Int", 1)
    }

    _OnDetectIcons(*) {
        raw := Trim(String(this._ctl_graphic_dir.Value))
        resolved := CatiaPathProbe.ResolveGraphicDir(raw, true)
        this._ctl_graphic_dir.Value := resolved
        this._graphic_dir := resolved
        this._bg_dirty := true
        this._UpdateIconStatus()
        if (resolved == "")
            this._SetStatus("未自动检测到 CATIA 图标目录，请手动选择 resources\graphic", true)
        else
            this._SetStatus("图标检测完成", false)
        try DllCall("InvalidateRect", "Ptr", this.Hwnd, "Ptr", 0, "Int", 1)
    }

    _OnApplyClick(*) {
        this._OnApply()
    }

    _OnOK(*) {
        if (this._OnApply()) {
            try this._Close(true)
        }
    }

    _OnCancelClick(*) {
        try this._Close(true)
    }

    _OnReset(*) {
        defaults := this._Defaults()
        if IsObject(this._on_reset) {
            try {
                res := this._on_reset.Call()
                if IsObject(res)
                    defaults := res
            } catch as e {
                this._SetStatus("恢复默认失败：" . e.Message, true)
                return
            }
            this._ApplyCfgToControls(defaults)
            this._SetStatus("已恢复默认", false)
            return
        }
        this._ApplyCfgToControls(defaults)
        if IsObject(this._on_apply) {
            try {
                cfg2 := this._BuildCfgFromControls()
                this._on_apply.Call(cfg2)
            } catch as e {
                this._SetStatus("恢复默认失败：" . e.Message, true)
                return
            }
        }
        this._SetStatus("已恢复默认", false)
    }

    _OnApply() {
        cfg := ""
        try {
            cfg := this._BuildCfgFromControls()
        } catch as e {
            this._SetStatus("输入无效：" . e.Message, true)
            return false
        }
        this._graphic_dir := String(cfg["b27_graphic_dir"])
        if IsObject(this._on_apply) {
            try {
                this._on_apply.Call(cfg)
            } catch as e {
                this._SetStatus("应用失败：" . e.Message, true)
                return false
            }
        }
        this._SetStatus("已应用", false)
        return true
    }

    _OnGuiClose(*) {
        try this._Close(true)
    }

    _OnEscape(*) {
        try this._Close(true)
    }

    ; ---------------- 像素风背景绘制 ----------------

    _OnEraseBkgnd(wParam, lParam, msg, hwnd) {
        if (this._destroyed || hwnd != this.Hwnd)
            return
        hdc := wParam
        if (!hdc)
            return 1
        this._PaintBackground()
        if (this._bg_slot.hdc && this._bg_slot.w > 0 && this._bg_slot.h > 0) {
            DllCall("BitBlt", "Ptr", hdc, "Int", 0, "Int", 0, "Int", this._bg_slot.w, "Int", this._bg_slot.h, "Ptr", this._bg_slot.hdc, "Int", 0, "Int", 0, "UInt", 0x00CC0020)
        }
        return 1
    }

    _AlignedBgBrush(hdc, ctrl_hwnd) {
        if (!this._bg_brush || !ctrl_hwnd)
            return 0
        rc := Buffer(16, 0)
        if !DllCall("GetWindowRect", "Ptr", ctrl_hwnd, "Ptr", rc.Ptr, "Int")
            return this._bg_brush
        pt := Buffer(8, 0)
        NumPut("Int", NumGet(rc, 0, "Int"), pt, 0)
        NumPut("Int", NumGet(rc, 4, "Int"), pt, 4)
        DllCall("ScreenToClient", "Ptr", this.Hwnd, "Ptr", pt.Ptr)
        cx := NumGet(pt, 0, "Int")
        cy := NumGet(pt, 4, "Int")
        DllCall("SetBrushOrgEx", "Ptr", hdc, "Int", -cx, "Int", -cy, "Ptr", 0)
        return this._bg_brush
    }

    _OnCtlColorStatic(wParam, lParam, msg, hwnd) {
        if (this._destroyed || hwnd != this.Hwnd)
            return
        hdc := wParam
        ctrl := lParam
        if (!hdc)
            return
        if (this._white_bg_controls.Has(ctrl)) {
            DllCall("SetBkMode", "Ptr", hdc, "Int", 2) ; OPAQUE
            DllCall("SetBkColor", "Ptr", hdc, "UInt", 0x00FFFFFF)
            DllCall("SetTextColor", "Ptr", hdc, "UInt", this._RGBToColorRef(0x1F2430))
            return this._white_brush ? this._white_brush : this._null_brush
        }
        rgb := this._label_colors.Has(ctrl) ? this._label_colors[ctrl] : 0x1F2430
        DllCall("SetBkMode", "Ptr", hdc, "Int", 1) ; TRANSPARENT
        DllCall("SetTextColor", "Ptr", hdc, "UInt", this._RGBToColorRef(rgb))
        br := this._AlignedBgBrush(hdc, ctrl)
        return br ? br : this._null_brush
    }

    _OnCtlColorBtn(wParam, lParam, msg, hwnd) {
        if (this._destroyed || hwnd != this.Hwnd)
            return
        hdc := wParam
        ctrl := lParam
        if (!hdc || !ctrl)
            return
        ; 仅对 CheckBox 控件用渐变底图案画刷，普通 PushButton 保持 3D 凸起样式
        style := DllCall("GetWindowLongPtr", "Ptr", ctrl, "Int", -16, "Ptr") & 0xF
        if (style != 2 && style != 3)
            return
        DllCall("SetBkMode", "Ptr", hdc, "Int", 1) ; TRANSPARENT
        DllCall("SetTextColor", "Ptr", hdc, "UInt", this._RGBToColorRef(0x1F2430))
        br := this._AlignedBgBrush(hdc, ctrl)
        return br ? br : this._null_brush
    }

    _OnCtlColorEdit(wParam, lParam, msg, hwnd) {
        if (this._destroyed || hwnd != this.Hwnd)
            return
        hdc := wParam
        if (!hdc)
            return
        DllCall("SetBkMode", "Ptr", hdc, "Int", 2)
        DllCall("SetBkColor", "Ptr", hdc, "UInt", 0x00FFFFFF)
        DllCall("SetTextColor", "Ptr", hdc, "UInt", this._RGBToColorRef(0x1F2430))
        return this._white_brush ? this._white_brush : this._null_brush
    }

    _RGBToColorRef(rgb) {
        return ((rgb & 0xFF) << 16) | (rgb & 0xFF00) | ((rgb >> 16) & 0xFF)
    }

    _GradientArgbAt(t) {
        if (t < 0.0)
            t := 0.0
        if (t > 1.0)
            t := 1.0
        r := 0
        g := 0
        b := 0
        if (t <= 0.45) {
            f := t / 0.45
            r := Round(0xC5 + (0xC9 - 0xC5) * f)
            g := Round(0xC8 + (0xCC - 0xC8) * f)
            b := Round(0xDC + (0xE0 - 0xDC) * f)
        } else if (t <= 0.70) {
            f := (t - 0.45) / 0.25
            r := Round(0xC9 + (0xDD - 0xC9) * f)
            g := Round(0xCC + (0xD3 - 0xCC) * f)
            b := Round(0xE0 + (0xCA - 0xE0) * f)
        } else {
            f := (t - 0.70) / 0.30
            r := Round(0xDD + (0xF2 - 0xDD) * f)
            g := Round(0xD3 + (0xE0 - 0xD3) * f)
            b := Round(0xCA + (0xB8 - 0xCA) * f)
        }
        return 0xFF000000 | (r << 16) | (g << 8) | b
    }

    _PaintBackground() {
        if (this._destroyed || !this.Hwnd)
            return
        rc := Buffer(16, 0)
        if !DllCall("GetClientRect", "Ptr", this.Hwnd, "Ptr", rc.Ptr, "Int")
            return
        w := NumGet(rc, 8, "Int")
        h := NumGet(rc, 12, "Int")
        if (w <= 0 || h <= 0)
            return
        if (!this._bg_dirty && this._bg_slot.w == w && this._bg_slot.h == h && this._bg_slot.hdc)
            return
        if (!this._EnsureBgDib(w, h))
            return

        pBmp := 0
        st := DllCall("gdiplus\GdipCreateBitmapFromScan0", "Int", w, "Int", h, "Int", w * 4, "Int", 0x000E200B, "Ptr", this._bg_slot.p_bits, "Ptr*", &pBmp)
        if (st == 0 && pBmp) {
            pGfx := 0
            st2 := DllCall("gdiplus\GdipGetImageGraphicsContext", "Ptr", pBmp, "Ptr*", &pGfx)
            if (st2 == 0 && pGfx) {
                try {
                    DllCall("gdiplus\GdipSetSmoothingMode", "Ptr", pGfx, "Int", 4)
                    bg_path := RTrim(this._graphic_dir, "\/") . "\icons\DialogBackgroundP2.bmp"
                    if (this._DrawOfficialBackground(pGfx, w, h, bg_path)) {
                        this._DrawBackgroundDecor(pGfx, w, h)
                    } else {
                        ; 3 段 C++ 线性渐变（代替 328,800 次 AHK 循环 NumPut，速度提升 ~1000x）
                        h1 := Round(h * 0.45)
                        h2 := Round(h * 0.70)
                        this._FillRectGradient(pGfx, 0, 0, w, h1 + 1, 0xFFC5C8DC, 0xFFC9CCE0)
                        this._FillRectGradient(pGfx, 0, h1, w, (h2 - h1) + 1, 0xFFC9CCE0, 0xFFDDD3CA)
                        this._FillRectGradient(pGfx, 0, h2, w, (h - h2) + 1, 0xFFDDD3CA, 0xFFF2E0B8)
                        this._DrawBackgroundDecor(pGfx, w, h)
                        this._DrawSplash(pGfx, w, h)
                    }
                } finally {
                    DllCall("gdiplus\GdipDeleteGraphics", "Ptr", pGfx)
                }
            }
            DllCall("gdiplus\GdipDisposeImage", "Ptr", pBmp)
        }
        if (this._bg_brush) {
            try DllCall("DeleteObject", "Ptr", this._bg_brush)
            this._bg_brush := 0
        }
        if (this._bg_slot.hbm)
            this._bg_brush := DllCall("CreatePatternBrush", "Ptr", this._bg_slot.hbm, "Ptr")
        this._bg_dirty := false
    }

    _EnsureBgDib(w, h) {
        if (this._bg_slot.hdc && this._bg_slot.w == w && this._bg_slot.h == h)
            return true
        this._ReleaseBackground()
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
        this._bg_slot.hdc := hdc
        this._bg_slot.hbm := hbm
        this._bg_slot.hbm_old := old
        this._bg_slot.p_bits := bits
        this._bg_slot.w := w
        this._bg_slot.h := h
        return true
    }

    _ReleaseBackground() {
        if (this._bg_brush) {
            try DllCall("DeleteObject", "Ptr", this._bg_brush)
            this._bg_brush := 0
        }
        slot := this._bg_slot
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

    _DrawOfficialBackground(gfx, w, h, bg_path) {
        if (bg_path == "" || !FileExist(bg_path))
            return false
        pImg := 0
        st := DllCall("gdiplus\GdipLoadImageFromFile", "WStr", bg_path, "Ptr*", &pImg)
        if (st != 0 || !pImg)
            return false
        img_w := 0
        img_h := 0
        stw := DllCall("gdiplus\GdipGetImageWidth", "Ptr", pImg, "UInt*", &img_w)
        sth := DllCall("gdiplus\GdipGetImageHeight", "Ptr", pImg, "UInt*", &img_h)
        if (stw != 0 || sth != 0 || img_w < 2 || img_h < 2) {
            DllCall("gdiplus\GdipDisposeImage", "Ptr", pImg)
            return false
        }
        pAttr := 0
        st_attr := DllCall("gdiplus\GdipCreateImageAttributes", "Ptr*", &pAttr)
        if (st_attr != 0 || !pAttr) {
            DllCall("gdiplus\GdipDisposeImage", "Ptr", pImg)
            return false
        }
        ok := false
        try {
            ; 采样官方 BMP 无地球区多列均值作为渐变锚点，消除原图抖动像素单列拉伸造成的水平条纹
            c_top := this._SampleBmpRowAvg(pImg, img_w, 2)
            c_mid := this._SampleBmpRowAvg(pImg, img_w, Integer(img_h * 0.48))
            c_bot := this._SampleBmpRowAvg(pImg, img_w, Max(0, img_h - 42))
            h_mid := Round(h * 0.48)
            this._FillRectGradient(gfx, 0, 0, w, h_mid + 1, c_top, c_mid)
            this._FillRectGradient(gfx, 0, h_mid, w, (h - h_mid) + 1, c_mid, c_bot)
            ; WrapModeTileFlipXY(3) 防边缘半像素渗色，HighQualityBicubic(7) 柔和贴底
            DllCall("gdiplus\GdipSetImageAttributesWrapMode", "Ptr", pAttr, "Int", 3, "UInt", 0, "Int", 0)
            DllCall("gdiplus\GdipSetInterpolationMode", "Ptr", gfx, "Int", 7)
            ; 左下角地球太阳原画按 1:1 比例贴底（不横向拉伸）
            globe_h := Min(img_h, 40)
            if (h < globe_h) {
                src_h := h
                src_y := img_h - h
                dst_y := 0.0
            } else {
                src_h := globe_h
                src_y := img_h - globe_h
                dst_y := h - globe_h + 0.0
            }
            if (src_h > 0) {
                st2 := DllCall("gdiplus\GdipDrawImageRectRect", "Ptr", gfx, "Ptr", pImg
                    , "Float", 0.0, "Float", dst_y, "Float", img_w + 0.0, "Float", src_h + 0.0
                    , "Float", 0.0, "Float", src_y + 0.0, "Float", img_w + 0.0, "Float", src_h + 0.0
                    , "Int", 2, "Ptr", pAttr, "Ptr", 0, "Ptr", 0)
            }
            ok := true
        } finally {
            if (pAttr)
                DllCall("gdiplus\GdipDisposeImageAttributes", "Ptr", pAttr)
            if (pImg)
                DllCall("gdiplus\GdipDisposeImage", "Ptr", pImg)
        }
        return ok
    }

    _SampleBmpRowAvg(pImg, img_w, row_y) {
        x_start := Max(0, img_w - 16)
        x_end := img_w - 1
        sum_r := 0, sum_g := 0, sum_b := 0, cnt := 0
        x := x_start
        while (x <= x_end) {
            argb := 0
            if (DllCall("gdiplus\GdipBitmapGetPixel", "Ptr", pImg, "Int", x, "Int", row_y, "UInt*", &argb) == 0) {
                sum_r += (argb >> 16) & 0xFF
                sum_g += (argb >> 8) & 0xFF
                sum_b += argb & 0xFF
                cnt += 1
            }
            x += 1
        }
        if (cnt <= 0)
            return 0xFFEFECE0
        return 0xFF000000 | (Round(sum_r / cnt) << 16) | (Round(sum_g / cnt) << 8) | Round(sum_b / cnt)
    }

    _DrawBackgroundDecor(gfx, w, h) {
        ; 经典平面凹槽页签（单 Tab「相似边筛选」）
        tx := 12.0
        ty := 38.0
        tw := 116.0
        th := 24.0
        this._FillRectGradient(gfx, tx, ty, tw, th, 0xFFF5F6FB, 0xFFD7DAE9)
        this._StrokeRect(gfx, tx, ty, tw, th, 0xFF7E84A0, 1.0)
        this._DrawLine(gfx, tx + 1, ty + 1, tx + tw - 1, ty + 1, 0xCCFFFFFF, 1.0)
        this._DrawLine(gfx, tx + 1, ty + 1, tx + 1, ty + th - 1, 0xCCFFFFFF, 1.0)

        ; 蓝色组标题下细灰双线水平分隔
        for gy in [93, 201, 307, 415] {
            if (gy + 1 >= h)
                continue
            this._DrawLine(gfx, 24, gy, w - 20, gy, 0xFF8A8DA6, 1.0)
            this._DrawLine(gfx, 24, gy + 1, w - 20, gy + 1, 0xCCFFFFFF, 1.0)
        }
    }

    _DrawSplash(gfx, w, h) {
        ; 直接使用柔和蓝灰地球弧线渐变（避免硬矩形灰褐裁切块接缝）
        this._DrawGlobeFallback(gfx, w, h)
    }

    _DrawGlobeFallback(gfx, w, h) {
        cx := 28.0
        cy := h + 18.0
        ; 蓝灰地球弧线渐替代
        this._FillEllipse(gfx, cx - 120, cy - 120, 240, 240, 0x336D8CB8)
        this._FillEllipse(gfx, cx - 88, cy - 88, 176, 176, 0x445E7EB0)
        this._FillEllipse(gfx, cx - 54, cy - 54, 108, 108, 0x225A7CB0)
        this._DrawArc(gfx, cx - 120, cy - 120, 240, 240, 200, 100, 0x998E9FC4, 2.0)
        this._DrawArc(gfx, cx - 88, cy - 88, 176, 176, 205, 95, 0xAA7D95C0, 1.6)
        this._DrawArc(gfx, cx - 54, cy - 54, 108, 108, 210, 90, 0x886F8AB8, 1.4)
    }

    _Brush(argb) {
        b := 0
        st := DllCall("gdiplus\GdipCreateSolidFill", "UInt", argb, "Ptr*", &b)
        return (st == 0 && b) ? b : 0
    }

    _FillRectGradient(gfx, x, y, w, h, top_argb, bottom_argb) {
        if (w <= 0 || h <= 0)
            return
        rect := Buffer(16, 0)
        NumPut("Float", x, rect, 0)
        NumPut("Float", y, rect, 4)
        NumPut("Float", w, rect, 8)
        NumPut("Float", h, rect, 12)
        br := 0
        st := DllCall("gdiplus\GdipCreateLineBrushFromRect", "Ptr", rect.Ptr, "UInt", top_argb, "UInt", bottom_argb, "Int", 1, "Int", 3, "Ptr*", &br)
        if (st == 0 && br) {
            DllCall("gdiplus\GdipFillRectangle", "Ptr", gfx, "Ptr", br, "Float", x, "Float", y, "Float", w, "Float", h)
            DllCall("gdiplus\GdipDeleteBrush", "Ptr", br)
        } else {
            b := this._Brush(top_argb)
            if (b) {
                DllCall("gdiplus\GdipFillRectangle", "Ptr", gfx, "Ptr", b, "Float", x, "Float", y, "Float", w, "Float", h)
                DllCall("gdiplus\GdipDeleteBrush", "Ptr", b)
            }
        }
    }

    _StrokeRect(gfx, x, y, w, h, argb, width) {
        path := 0
        DllCall("gdiplus\GdipCreatePath", "Int", 0, "Ptr*", &path)
        if (!path)
            return
        DllCall("gdiplus\GdipAddPathRectangle", "Ptr", path, "Float", x, "Float", y, "Float", w, "Float", h)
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

    _FillEllipse(gfx, x, y, w, h, argb) {
        if (w <= 0 || h <= 0)
            return
        b := this._Brush(argb)
        if (!b)
            return
        DllCall("gdiplus\GdipFillEllipse", "Ptr", gfx, "Ptr", b, "Float", x, "Float", y, "Float", w, "Float", h)
        DllCall("gdiplus\GdipDeleteBrush", "Ptr", b)
    }
}
