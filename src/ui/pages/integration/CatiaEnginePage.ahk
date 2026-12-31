#Requires AutoHotkey v2.0
#Include "..\..\UiCommon.ahk"
#Include "..\..\SettingsModel.ahk"
#Include "..\..\SettingsShell.ahk"

class CatiaEnginePage extends ISettingsPage {
    gui := ""
    shell := ""
    view := ""
    model := ""
    controls := []
    _controls_ready := false
    _loading_settings := false

    __New() {
        this.controls := []
        this._controls_ready := false
        this._loading_settings := false
    }

    Meta() {
        return { id: "catia_engine", title: "5. CATIA 通信接口", heading: "CATIA 通信接口设置", order: 50 }
    }

    Build(gui_obj, shell) {
        this.gui := gui_obj
        this.view := gui_obj
        this.shell := shell
        this.model := ""
        if IsObject(shell)
            try this.model := shell.model
        this.controls := []

        ; [5] CATIA 通信接口面板（3 个 Radio 必须连续创建以满足 Win32 WS_GROUP 互斥规则）
        c5_radLegacy := this._AddCtrl("Radio", "x225 y78 w290 h20 Group", "- AHK / Power-Input 窗口通道")
        c5_radStdCom := this._AddCtrl("Radio", "x225 y134 w290 h20", "- COM 接口（标准单实例）")
        c5_radBifrost := this._AddCtrl("Radio", "x225 y208 w290 h20", "- Bifrost（多实例）")
        this.view.Rad_CatiaLegacy := c5_radLegacy
        this.view.Rad_CatiaStdCOM := c5_radStdCom
        this.view.Rad_CatiaBifrost := c5_radBifrost

        c5_desc1 := this._AddCtrl("Text", "x243 y98 w272 h34 c666666", "兼容模式：通过 Power-Input 与 空格键 执行命令。")
        c5_desc2 := this._AddCtrl("Text", "x243 y154 w272 h51 c666666", "直连系统 ROT 标准 COM 接口；受系统机制限制仅可控制首个注册的 CATIA 实例，其余自动降级 Power-Input。")
        c5_desc3 := this._AddCtrl("Text", "x243 y228 w272 h51 c666666", "由 Bifrost STA 桥接引擎驱动，穿透 ROT 单实例限制：多开按 PID 精准隔离连接，直调原生接口、零闪框不依赖 GUI；")
        c5_div1 := this._AddCtrl("Text", "x225 y283 w290 h1 0x10")
        c5_chkWb := this._AddCtrl("Checkbox", "x225 y289 w300 h20", "优先通过 COM 自动识别工作台（无需工具栏吸附）")
        c5_chkWb.ToolTip := "COM 模式下优先调用 app.GetWorkbenchId() 识别当前工作台，无需工作台工具栏保持吸附；Bifrost 模式强制启用。"
        this.view.Chk_CatiaComWb := c5_chkWb
        c5_div2 := this._AddCtrl("Text", "x225 y313 w290 h1 0x10")
        c5_status := this._AddCtrl("Text", "x225 y319 w290 h34 c666666", "接口状态：待检测")
        this.view.Txt_CatiaComStatus := c5_status
        c5_btnCfg := this._AddCtrl("Button", "x325 y359 w92 h26", "配置参数...")
        c5_btnCfg.ToolTip := "手动配置 Bifrost 连接所需的目标模块名与工厂符号名"
        this.view.Btn_ConfigBifrost := c5_btnCfg
        c5_btnTest := this._AddCtrl("Button", "x425 y359 w92 h26", "测试连接")
        c5_btnTest.ToolTip := "检测当前运行中的 CATIA 实例并验证所选通信接口状态"
        this.view.Btn_TestCatiaCom := c5_btnTest

        this._controls_ready := true
    }

    Bind(shell) {
        if IsObject(shell) {
            this.shell := shell
            try this.model := shell.model
        }
        if !this._controls_ready
            return
        this.view.Rad_CatiaLegacy.OnEvent("Click", ObjBindMethod(this, "OnToggleCatiaEngine"))
        this.view.Rad_CatiaStdCOM.OnEvent("Click", ObjBindMethod(this, "OnToggleCatiaEngine"))
        this.view.Rad_CatiaBifrost.OnEvent("Click", ObjBindMethod(this, "OnToggleCatiaEngine"))
        this.view.Chk_CatiaComWb.OnEvent("Click", ObjBindMethod(this, "OnToggleCatiaEngine"))
        this.view.Btn_ConfigBifrost.OnEvent("Click", ObjBindMethod(this, "OnOpenBifrostConfigModal"))
        this.view.Btn_TestCatiaCom.OnEvent("Click", ObjBindMethod(this, "OnTestCatiaCom"))
    }

    Load(shell) {
        if IsObject(shell) {
            this.shell := shell
            try this.model := shell.model
        }
        if !this._controls_ready
            return
        mode := "legacy"
        try mode := AppSettings.NormalizeEngineMode(AppSettings.CATIA_Engine_Mode)
        this._loading_settings := true
        try {
            this.view.Rad_CatiaLegacy.Value := (mode == "legacy") ? 1 : 0
            this.view.Rad_CatiaStdCOM.Value := (mode == "com_standard") ? 1 : 0
            this.view.Rad_CatiaBifrost.Value := (mode == "com_bifrost") ? 1 : 0
            this.view.Chk_CatiaComWb.Value := AppSettings.CATIA_COM_Workbench ? 1 : 0
        } finally {
            this._loading_settings := false
        }
        this._SyncCatiaEngineUi()
        this._SyncNativeCatiaConfig()
    }

    OnActivate(shell) {
        if IsObject(shell) {
            this.shell := shell
            try this.model := shell.model
        }
        if this._controls_ready
            this._SyncCatiaEngineUi()
    }

    SetVisible(visible) {
        for ctrl in this.controls {
            if IsObject(ctrl) {
                try ctrl.Visible := visible ? true : false
            }
        }
    }

    ShowModalMsgBox(text, title, options := "", owner_hwnd := 0) {
        if (IsObject(this.shell) && HasMethod(this.shell, "ShowModalMsgBox"))
            return this.shell.ShowModalMsgBox(text, title, options, owner_hwnd)
        return ""
    }

    is_valid() {
        if !this._controls_ready
            return false
        if !IsObject(this.shell)
            return false
        if HasMethod(this.shell, "IsValid")
            return this.shell.IsValid() ? true : false
        return true
    }

    _AddCtrl(ctrl_type, options, text := "") {
        if (text == "")
            ctrl := this.gui.Add(ctrl_type, options)
        else
            ctrl := this.gui.Add(ctrl_type, options, text)
        this.controls.Push(ctrl)
        return ctrl
    }

    _ReadField(obj, key, default_val := "") {
        if !IsObject(obj)
            return default_val
        if (obj is Map)
            return obj.Has(key) ? obj[key] : default_val
        if ObjHasOwnProp(obj, key)
            return obj.%key%
        if HasProp(obj, key)
            return obj.%key%
        return default_val
    }

    _GetIntelClient() {
        if (!IsObject(this.shell) || !HasMethod(this.shell, "GetIntelClient"))
            return ""
        try {
            return this.shell.GetIntelClient()
        } catch {
            return ""
        }
    }

    _SyncNativeCatiaConfig() {
        intel := this._GetIntelClient()
        if (!IsObject(intel) || !HasMethod(intel, "CatiaConfigure"))
            return false
        try {
            dll_path := ""
            timeout_ms := 1500
            fail_cooldown_ms := 2000
            try {
                if IsSet(CATIAConnector) {
                    if CATIAConnector.HasMethod("_resolve_dll_path")
                        dll_path := String(CATIAConnector._resolve_dll_path())
                    timeout_ms := Integer(CATIAConnector.default_timeout_ms)
                    fail_cooldown_ms := Integer(CATIAConnector.fail_cooldown_ms)
                }
            } catch {
            }
            use_com_workbench := (AppSettings.CATIA_Engine_Mode == "com_bifrost" || AppSettings.CATIA_COM_Workbench) ? true : false
            res := intel.CatiaConfigure(Map(
                "mode", AppSettings.CATIA_Engine_Mode,
                "use_com_workbench", use_com_workbench,
                "bifrost_dll_path", dll_path,
                "bifrost_module", AppSettings.CATIA_Bifrost_Module,
                "bifrost_symbol", AppSettings.CATIA_Bifrost_Symbol,
                "timeout_ms", timeout_ms,
                "fail_cooldown_ms", fail_cooldown_ms
            ))
            if (!IsObject(res) || !this._ReadField(res, "ok", false))
                return false
            data := this._ReadField(res, "data", "")
            is_domain_reject := false
            if (data is Map) {
                is_domain_reject := data.Has("ok") && !data["ok"]
            } else if (IsObject(data) && HasProp(data, "ok")) {
                is_domain_reject := !data.ok
            }
            if (is_domain_reject) {
                err_msg := ""
                if (data is Map)
                    err_msg := data.Has("error") ? String(data["error"]) : "catia.configure rejected"
                else
                    err_msg := HasProp(data, "error") ? String(data.error) : "catia.configure rejected"
                if (err_msg == "")
                    err_msg := "catia.configure rejected"
                if (IsObject(this.shell) && HasMethod(this.shell, "SetStatus"))
                    try this.shell.SetStatus("Core 配置同步失败：" . err_msg)
                if IsSet(EventFlightRecorder) {
                    try EventFlightRecorder.log("SETTINGS_CORE_SYNC", err_msg)
                }
                return { ok: false, error: err_msg }
            }
            return true
        } catch {
            return false
        }
    }

    _NotifyHudDependency() {
        if (!IsObject(this.shell) || !HasMethod(this.shell, "GetPage"))
            return
        int_host := ""
        try int_host := this.shell.GetPage("integration")
        if (!IsObject(int_host) || !HasMethod(int_host, "GetSubPage"))
            return
        hud := ""
        try hud := int_host.GetSubPage("hud")
        if (IsObject(hud) && HasMethod(hud, "SyncEngineDependency"))
            try hud.SyncEngineDependency()
    }

    _NotifyActionsRefresh() {
        if (!IsObject(this.shell) || !HasMethod(this.shell, "GetPage"))
            return
        int_host := ""
        try int_host := this.shell.GetPage("integration")
        if (!IsObject(int_host) || !HasMethod(int_host, "GetSubPage"))
            return
        actions := ""
        try actions := int_host.GetSubPage("actions")
        if (IsObject(actions) && HasMethod(actions, "RefreshActionsList"))
            try actions.RefreshActionsList()
    }

    GetSelectedCatiaMode() {
        if (this.view.Rad_CatiaBifrost.Value)
            return "com_bifrost"
        if (this.view.Rad_CatiaStdCOM.Value)
            return "com_standard"
        return "legacy"
    }

    _SyncCatiaEngineUi() {
        mode := this.GetSelectedCatiaMode()
        is_bifrost := (mode == "com_bifrost")

        ; Bifrost 强制启用、AHK 模式不适用，均置灰并固定勾选态；仅标准 COM 可编辑
        ; 进入不可编辑模式前先记住用户偏好，切回标准 COM 时恢复
        if (mode != "com_standard" && !this.HasProp("comWbPref"))
            this.comWbPref := this.view.Chk_CatiaComWb.Value
        if (mode == "com_standard") {
            if this.HasProp("comWbPref") {
                this.view.Chk_CatiaComWb.Value := this.comWbPref
                this.DeleteProp("comWbPref")
            }
            this.view.Chk_CatiaComWb.Opt("-Disabled")
        } else {
            this.view.Chk_CatiaComWb.Value := is_bifrost ? 1 : 0
            this.view.Chk_CatiaComWb.Opt("+Disabled")
        }
        this.view.Btn_ConfigBifrost.Opt(is_bifrost ? "-Disabled" : "+Disabled")

        detail := CATIAConnector.get_status_detail(mode)
        this.view.Txt_CatiaComStatus.Text := detail.text
        if ObjHasOwnProp(this.view, "Txt_HudInactiveTip")
            this.view.Txt_HudInactiveTip.Text := "提示：HUD 仅在同时开启「启用 HUD」开关且通信接口为 Bifrost 时生效。"

        can_test := (mode == "com_standard") || (is_bifrost && A_PtrSize == 8 && CATIAConnector.get_bifrost_version() != "")
        this.view.Btn_TestCatiaCom.Opt(can_test ? "-Disabled" : "+Disabled")
    }

    _CaptureCatiaEngineUiState() {
        old_mode := AppSettings.CATIA_Engine_Mode
        return {
            mode: old_mode,
            use_com: AppSettings.CATIA_Use_COM,
            com_wb: AppSettings.CATIA_COM_Workbench,
            wb_enabled: (old_mode == "com_standard"),
            cfg_btn_enabled: (old_mode == "com_bifrost"),
            test_btn_enabled: (old_mode == "com_standard") || (old_mode == "com_bifrost" && A_PtrSize == 8 && CATIAConnector.get_bifrost_version() != ""),
            status_text: this.view.Txt_CatiaComStatus.Text,
            hud_tip_text: ObjHasOwnProp(this.view, "Txt_HudInactiveTip") ? this.view.Txt_HudInactiveTip.Text : "",
            has_pref: this.HasProp("comWbPref"),
            pref: this.HasProp("comWbPref") ? this.comWbPref : ""
        }
    }

    _RestoreCatiaEngineUiState(snap) {
        AppSettings.CATIA_Engine_Mode := snap.mode
        AppSettings.CATIA_Use_COM := snap.use_com
        AppSettings.CATIA_COM_Workbench := snap.com_wb
        this.view.Rad_CatiaLegacy.Value := (snap.mode == "legacy") ? 1 : 0
        this.view.Rad_CatiaStdCOM.Value := (snap.mode == "com_standard") ? 1 : 0
        this.view.Rad_CatiaBifrost.Value := (snap.mode == "com_bifrost") ? 1 : 0
        if (snap.mode == "com_standard")
            this.view.Chk_CatiaComWb.Value := snap.com_wb ? 1 : 0
        else
            this.view.Chk_CatiaComWb.Value := (snap.mode == "com_bifrost") ? 1 : 0
        this.view.Chk_CatiaComWb.Opt(snap.wb_enabled ? "-Disabled" : "+Disabled")
        this.view.Btn_ConfigBifrost.Opt(snap.cfg_btn_enabled ? "-Disabled" : "+Disabled")
        this.view.Btn_TestCatiaCom.Opt(snap.test_btn_enabled ? "-Disabled" : "+Disabled")
        this.view.Txt_CatiaComStatus.Text := snap.status_text
        if (ObjHasOwnProp(this.view, "Txt_HudInactiveTip") && snap.hud_tip_text != "")
            this.view.Txt_HudInactiveTip.Text := snap.hud_tip_text
        if snap.has_pref
            this.comWbPref := snap.pref
        else if this.HasProp("comWbPref")
            this.DeleteProp("comWbPref")
    }

    OnToggleCatiaEngine(*) {
        should_save := !this._loading_settings && this.is_valid()
        snap := should_save ? this._CaptureCatiaEngineUiState() : ""
        this._SyncCatiaEngineUi()
        if (!should_save)
            return

        mode := this.GetSelectedCatiaMode()
        norm_mode := AppSettings.NormalizeEngineMode(mode)
        use_com_flag := (norm_mode == "com_standard" || norm_mode == "com_bifrost") ? 1 : 0
        ; Bifrost 强制启用；AHK 模式不适用，保留原偏好值；标准 COM 采用勾选值
        if (norm_mode == "com_bifrost")
            wb_flag := 1
        else if (norm_mode == "legacy")
            wb_flag := AppSettings.CATIA_COM_Workbench ? 1 : 0
        else
            wb_flag := this.view.Chk_CatiaComWb.Value ? 1 : 0

        try {
            AppSettings.SaveConfigPatch("CATIAEngine", Map("Mode", norm_mode, "UseCOM", use_com_flag, "UseCOMWorkbench", wb_flag))
        } catch Error as err {
            this._RestoreCatiaEngineUiState(snap)
            this.ShowModalMsgBox("保存 CATIA 通信接口设置失败：" . err.Message, "保存失败", "Icon! 16")
            return
        }
        AppSettings.CATIA_Engine_Mode := norm_mode
        AppSettings.CATIA_Use_COM := use_com_flag
        AppSettings.CATIA_COM_Workbench := wb_flag
        if IsSet(HudRuntime)
            try HudRuntime.SyncWithSettings()
        this._SyncNativeCatiaConfig()
        this._NotifyHudDependency()
    }

    OnOpenBifrostConfigModal(*) {
        dlg := Gui("+Owner" . this.view.Hwnd . " -MinimizeBox -MaximizeBox", "Bifrost 桥接参数配置")
        this.view.Opt("+Disabled")
        if (IsObject(this.shell) && HasMethod(this.shell, "RegisterActiveModal"))
            try this.shell.RegisterActiveModal(dlg.Hwnd)

        edit_mod := ""
        edit_sym := ""
        closed := false
        close_modal(*) {
            if (closed)
                return
            closed := true
            try this.view.Opt("-Disabled")
            if (IsObject(this.shell) && HasMethod(this.shell, "ClearActiveModal"))
                try this.shell.ClearActiveModal(dlg.Hwnd)
            try dlg.Destroy()
            try WinActivate(this.view.Hwnd)
        }
        on_save(*) {
            mod_val := Trim(edit_mod.Value)
            sym_val := Trim(edit_sym.Value)
            if ((mod_val == "") != (sym_val == "")) {
                this.ShowModalMsgBox("请完整填写目标模块名与工厂符号名。", "Bifrost 参数配置", 48, dlg.Hwnd)
                if (mod_val == "")
                    edit_mod.Focus()
                else
                    edit_sym.Focus()
                return
            }
            is_clearing := (mod_val == "" && sym_val == "")
            if (IsObject(this.model) && this.model.save_bifrost_params(mod_val, sym_val)) {
                this._SyncNativeCatiaConfig()
                close_modal()
                this._SyncCatiaEngineUi()
                this._NotifyActionsRefresh()
                if (is_clearing)
                    this.shell.SetStatus("Bifrost 目标参数已清空，配置文件已覆盖为空。")
                else
                    this.shell.SetStatus("Bifrost 目标参数已保存并即时生效。")
            }
        }

        try {
            UIFont.Apply(dlg)

            ver := CATIAConnector.get_bifrost_version()
            ver_line := ver != "" ? "Bifrost 版本：v" . ver : "未检测到 Bifrost64.dll"
            dlg.Add("Text", "x20 y16 w380 c0055AA", ver_line)
            dlg.Add("Text", "x20 y40 w380 c666666", "请输入目标进程内的 COM 工厂定位参数：")

            dlg.Add("Text", "x20 y68 w380", "目标模块名 (Target Module):")
            edit_mod := dlg.Add("Edit", "x20 y88 w380 h24", AppSettings.CATIA_Bifrost_Module)

            dlg.Add("Text", "x20 y122 w380", "工厂符号名 (Factory Symbol):")
            edit_sym := dlg.Add("Edit", "x20 y142 w380 h24", AppSettings.CATIA_Bifrost_Symbol)

            btn_scan := dlg.Add("Button", "x20 y182 w110 h28", "查找参数...")
            btn_scan.ToolTip := "从本机运行中的程序或文件夹中只读查找候选模块名与符号名"
            btn_save := dlg.Add("Button", "x220 y182 w85 h28 Default", "保存")
            btn_cancel := dlg.Add("Button", "x315 y182 w85 h28", "取消")

            btn_scan.OnEvent("Click", (*) => (
                insts := CATIAConnector.enumerate_catia_instances(),
                this.OnOpenPEFactoryFinderModal(dlg, edit_mod, edit_sym, insts.Length > 0 ? insts[1].pid : 0)
            ))
            btn_save.OnEvent("Click", on_save)
            btn_cancel.OnEvent("Click", close_modal)
            dlg.OnEvent("Close", close_modal)
            dlg.OnEvent("Escape", close_modal)

            dlg.Show("w420 h226")
            edit_mod.Focus()
        } catch Error as err {
            try this.view.Opt("-Disabled")
            if (IsObject(this.shell) && HasMethod(this.shell, "ClearActiveModal"))
                try this.shell.ClearActiveModal(dlg.Hwnd)
            try dlg.Destroy()
            this.ShowModalMsgBox("打开 Bifrost 参数配置窗口失败：" . err.Message, "错误", "Icon! 16", this.view.Hwnd)
        }
    }

    OnOpenPEFactoryFinderModal(parent_dlg, edit_mod, edit_sym, preferred_pid := 0) {
        dlg := Gui("+Owner" . parent_dlg.Hwnd . " -MinimizeBox -MaximizeBox", "查找连接参数")
        parent_dlg.Opt("+Disabled")
        if (IsObject(this.shell) && HasMethod(this.shell, "RegisterActiveModal"))
            try this.shell.RegisterActiveModal(dlg.Hwnd)

        try {
            UIFont.Apply(dlg)

            ; 顶部引导语：关联上一层参数配置窗口
            dlg.Add("Text", "x16 y12 w788 h18 c555555", "从本机查找「目标模块名」与「工厂符号名」，选中后自动填回「Bifrost 桥接参数配置」。")

            ; 条件区统一 3 列垂直对齐网格：标签 x16 | 输入 x118..702 | 操作按钮 x710..804
            ; 同行控件统一 y 与 h24（Text 加 +0x200 垂直居中，Radio 显式 h24 与输入框中线对齐）
            ; 两个 Radio 必须连续创建以归入同一 Win32 互斥组（紧随其后的控件加 Group 收尾）
            rad_pid := dlg.Add("Radio", "x16 y40 w96 h24 Group Checked", "运行中的程序")
            rad_offline := dlg.Add("Radio", "x16 y74 w96 h24", "本地文件夹")

            ddl_proc := dlg.Add("DropDownList", "x118 y40 w486 Group Choose0")
            edit_pid := dlg.Add("Edit", "x612 y40 w90 h24 Number", "")
            edit_pid.ToolTip := "当前选中程序的进程号 (PID)，也可手动输入"
            btn_refresh := dlg.Add("Button", "x710 y40 w94 h24", "刷新")

            edit_dir := dlg.Add("Edit", "x118 y74 w584 h24", "")
            btn_browse := dlg.Add("Button", "x710 y74 w94 h24", "浏览...")

            dlg.Add("Text", "x34 y108 w78 h24 +0x200", "筛选词")
            edit_kw := dlg.Add("Edit", "x118 y108 w160 h24", "Application")
            edit_kw.ToolTip := "按接口类型名筛选，留空显示全部兼容项（默认通用词 Application）"
            dlg.Add("Text", "x294 y108 w94 h24 +0x200", "组件名 (可选)")
            edit_progid := dlg.Add("Edit", "x394 y108 w308 h24", "")
            edit_progid.ToolTip := "仅离线模式可用：填写系统组件注册名 (ProgID)，未选文件夹时可自动定位"
            btn_scan := dlg.Add("Button", "x710 y108 w94 h24 Default", "开始扫描")

            ; 细灰分隔线（SS_ETCHEDHORZ）划分条件区与结果区
            dlg.Add("Text", "x16 y146 w788 h1 0x10")

            status_txt := dlg.Add("Text", "x16 y156 w788 h18 c444444", "点击「开始扫描」，从所选程序或文件夹中只读查找候选参数。")

            lv := dlg.Add("ListView", "x16 y180 w788 h220 Grid -Multi", ["模块名", "常驻", "接口类型", "符号名"])
            lv.ModifyCol(1, 135)
            lv.ModifyCol(2, 86)
            lv.ModifyCol(3, 130)
            lv.ModifyCol(4, 430)

            dlg.Add("Text", "x16 y416 w466 h18 cB00020", "扫描本身仅只读；点「测试选中项」会在目标进程内调用所选符号。")

            btn_test := dlg.Add("Button", "x490 y410 w104 h28", "测试选中项")
            btn_apply := dlg.Add("Button", "x602 y410 w100 h28", "填入并关闭")
            btn_close := dlg.Add("Button", "x710 y410 w94 h28", "取消")
        } catch Error as err {
            try parent_dlg.Opt("-Disabled")
            if (IsObject(this.shell) && HasMethod(this.shell, "ClearActiveModal"))
                try this.shell.ClearActiveModal(dlg.Hwnd)
            try dlg.Destroy()
            this.ShowModalMsgBox("打开连接参数查找窗口失败：" . err.Message, "错误", "Icon! 16", parent_dlg.Hwnd)
            return
        }

        proc_list := []
        last_candidates := []
        scanning := false
        closed := false

        sync_source_state(*) {
            use_pid := (rad_pid.Value == 1)
            ddl_proc.Enabled := use_pid && !scanning
            btn_refresh.Enabled := use_pid && !scanning
            edit_pid.Enabled := use_pid && !scanning
            edit_dir.Enabled := !use_pid && !scanning
            btn_browse.Enabled := !use_pid && !scanning
            edit_progid.Enabled := !use_pid && !scanning
            btn_test.Enabled := !scanning && last_candidates.Length > 0
        }

        populate_procs(*) {
            keep_pid := preferred_pid
            cur_pid_str := Trim(edit_pid.Value)
            if (cur_pid_str != "") {
                try keep_pid := Integer(cur_pid_str)
            }
            proc_list := PEFactoryFinder.ListCandidateProcesses()
            items := []
            selected_idx := 0
            for idx, p in proc_list {
                short_title := StrLen(p.title) > 36 ? SubStr(p.title, 1, 36) . "..." : p.title
                items.Push(Format("{} [{}] - {}", p.exe_name != "" ? p.exe_name : "PID", p.pid, short_title))
                if (keep_pid > 0 && p.pid == keep_pid && selected_idx == 0)
                    selected_idx := idx
            }
            ddl_proc.Delete()
            if (items.Length > 0)
                ddl_proc.Add(items)
            if (selected_idx > 0) {
                ddl_proc.Choose(selected_idx)
                edit_pid.Value := String(proc_list[selected_idx].pid)
            }
        }

        on_proc_change(*) {
            idx := ddl_proc.Value
            if (idx >= 1 && idx <= proc_list.Length)
                edit_pid.Value := String(proc_list[idx].pid)
        }

        on_browse(*) {
            picked := DirSelect(edit_dir.Value, 0, "选择要查找的本地文件夹")
            if (picked != "")
                edit_dir.Value := picked
        }

        close_modal(*) {
            if (closed || scanning)
                return
            closed := true
            try parent_dlg.Opt("-Disabled")
            if (IsObject(this.shell) && HasMethod(this.shell, "ClearActiveModal"))
                try this.shell.ClearActiveModal(dlg.Hwnd)
            try dlg.Destroy()
            try WinActivate(parent_dlg.Hwnd)
        }

        apply_selected(*) {
            if (scanning)
                return
            row := lv.GetNext(0)
            if (!row || row > last_candidates.Length) {
                this.ShowModalMsgBox("请先在列表中选中一行结果。", "查找连接参数", 48, dlg.Hwnd)
                return
            }
            cand := last_candidates[row]
            if (cand.abi_group != "hresult_outptr") {
                this.ShowModalMsgBox("所选结果不兼容当前接口，无法填入。", "查找连接参数", 48, dlg.Hwnd)
                return
            }
            edit_mod.Value := cand.module
            edit_sym.Value := cand.symbol
            close_modal()
        }

        on_scan(*) {
            if (scanning)
                return
            opts := {
                pid: 0,
                exe_path: "",
                dir: "",
                progid: "",
                keyword: Trim(edit_kw.Value),
                include_incompatible: false
            }
            if (rad_pid.Value == 1) {
                pid_str := Trim(edit_pid.Value)
                if (pid_str == "") {
                    this.ShowModalMsgBox("请选择运行中的程序或填写进程号。", "查找连接参数", 48, dlg.Hwnd)
                    edit_pid.Focus()
                    return
                }
                try opts.pid := Integer(pid_str)
                if (opts.pid <= 0) {
                    this.ShowModalMsgBox("进程号必须为正整数。", "查找连接参数", 48, dlg.Hwnd)
                    edit_pid.Focus()
                    return
                }
            } else {
                opts.dir := Trim(edit_dir.Value)
                opts.progid := Trim(edit_progid.Value)
                if (opts.dir == "" && opts.progid == "") {
                    this.ShowModalMsgBox("请选择本地文件夹，或填写可选的组件名 (ProgID)。", "查找连接参数", 48, dlg.Hwnd)
                    edit_dir.Focus()
                    return
                }
            }

            scanning := true
            btn_scan.Enabled := false
            btn_apply.Enabled := false
            btn_close.Enabled := false
            sync_source_state()
            lv.Delete()
            last_candidates := []
            status_txt.Value := "正在只读查找，请稍候..."
            Sleep(-1)

            res := ""
            try {
                res := PEFactoryFinder.Scan(opts, (idx, total, dll_name) => (
                    status_txt.Value := Format("正在检查 ({}/{})：{}", idx, total, dll_name),
                    Sleep(-1)
                ))
            } finally {
                scanning := false
                btn_scan.Enabled := true
                btn_apply.Enabled := true
                btn_close.Enabled := true
                sync_source_state()
            }

            if !IsObject(res) || !res.ok {
                err_msg := IsObject(res) ? res.err : "扫描异常"
                status_txt.Value := "查找失败：" . err_msg
                this.ShowModalMsgBox("查找失败：" . err_msg, "查找连接参数", 48, dlg.Hwnd)
                return
            }

            last_candidates := res.candidates
            lv.Opt("-Redraw")
            has_partial := false
            for c in last_candidates {
                if (c.total_instances > 1 && c.is_partial_loaded)
                    resident_txt := Format("{}/{} 延迟", c.loaded_instances, c.total_instances)
                else if (c.total_instances > 1)
                    resident_txt := Format("{}/{} 常驻", c.loaded_instances, c.total_instances)
                else if (c.total_instances == 1)
                    resident_txt := "单实例"
                else
                    resident_txt := "离线"
                if (c.is_partial_loaded)
                    has_partial := true
                lv.Add(, c.module, resident_txt, c.out_type, c.symbol)
            }
            lv.Opt("+Redraw")

            scope_label := (res.scope == "loaded_module") ? "当前程序" : "本地文件夹"
            sec_str := Format("{:.2f}", res.elapsed_ms / 1000.0)
            summary := Format("已查找{} · 检查 {} 个文件（跳过 {} 个），共 {} 项，找到 {} 个结果 · 耗时 {} 秒",
                scope_label, res.dll_count, res.read_errors, res.export_total, last_candidates.Length, sec_str)
            if (res.keyword_source == "rot_gettypeinfo")
                summary .= " · 已自动识别类型: " . res.keyword_used
            if (has_partial)
                summary .= " · 全实例常驻模块已置顶"
            status_txt.Value := summary
            sync_source_state()
        }

        on_test_selected(*) {
            if (scanning)
                return
            if (A_PtrSize != 8) {
                this.ShowModalMsgBox("测试连接需要 64 位运行环境。", "测试选中项", 48, dlg.Hwnd)
                return
            }
            row := lv.GetNext(0)
            if (!row || row > last_candidates.Length) {
                this.ShowModalMsgBox("请先在列表中选中要测试的一行结果。", "测试选中项", 48, dlg.Hwnd)
                return
            }
            cand := last_candidates[row]
            if (cand.abi_group != "hresult_outptr") {
                this.ShowModalMsgBox("所选结果不兼容，无法测试。", "测试选中项", 48, dlg.Hwnd)
                return
            }
            dll_path := CATIAConnector._resolve_dll_path()
            if (dll_path == "") {
                this.ShowModalMsgBox("未找到 Bifrost64.dll，无法执行测试。", "测试选中项", 48, dlg.Hwnd)
                return
            }
            instances := CATIAConnector.enumerate_catia_instances()
            if (instances.Length == 0) {
                this.ShowModalMsgBox("未检测到运行中的目标实例。", "测试选中项", 48, dlg.Hwnd)
                return
            }

            warn := Format("即将尝试用以下参数连接程序（共 {} 个实例）：`n`n模块：{}`n符号：{}`n`n如果不匹配，可能导致程序异常或闪退。请先保存重要文件，是否继续？",
                instances.Length, cand.module, cand.symbol)
            if (this.ShowModalMsgBox(warn, "确认测试选中项", "YesNo Icon? Default2", dlg.Hwnd) != "Yes")
                return

            scanning := true
            btn_scan.Enabled := false
            btn_apply.Enabled := false
            btn_close.Enabled := false
            sync_source_state()
            status_txt.Value := Format("正在测试 {}（共 {} 个实例）...", cand.module, instances.Length)
            Sleep(-1)

            res := ""
            try {
                res := this._run_bifrost_instances_test(cand.module, cand.symbol, true, dlg.Hwnd, instances)
            } finally {
                scanning := false
                btn_scan.Enabled := true
                btn_apply.Enabled := true
                btn_close.Enabled := true
                sync_source_state()
            }
            if IsObject(res)
                status_txt.Value := Format("测试完成：成功 {} / {} 个实例", res.ok_count, res.total)
        }

        try {
            rad_pid.OnEvent("Click", sync_source_state)
            rad_offline.OnEvent("Click", sync_source_state)
            btn_refresh.OnEvent("Click", populate_procs)
            ddl_proc.OnEvent("Change", on_proc_change)
            btn_browse.OnEvent("Click", on_browse)
            btn_scan.OnEvent("Click", on_scan)
            btn_test.OnEvent("Click", on_test_selected)
            btn_apply.OnEvent("Click", apply_selected)
            lv.OnEvent("DoubleClick", apply_selected)
            btn_close.OnEvent("Click", close_modal)
            dlg.OnEvent("Close", close_modal)
            dlg.OnEvent("Escape", close_modal)

            populate_procs()
            sync_source_state()
            dlg.Show("w820 h452")
        } catch Error as err {
            try parent_dlg.Opt("-Disabled")
            if (IsObject(this.shell) && HasMethod(this.shell, "ClearActiveModal"))
                try this.shell.ClearActiveModal(dlg.Hwnd)
            try dlg.Destroy()
            this.ShowModalMsgBox("打开连接参数查找窗口失败：" . err.Message, "错误", "Icon! 16", parent_dlg.Hwnd)
        }
    }

    _run_bifrost_instances_test(module_name := "", factory_symbol := "", use_temp_bridge := false, owner_hwnd := 0, instances := "") {
        ver := CATIAConnector.get_bifrost_version()
        ver_header := "模式：Bifrost（多实例）`nBifrost DLL 版本：" . (ver != "" ? "v" . ver : "未知") . "`n"
        if (!use_temp_bridge) {
            if (!CATIAConnector.has_bifrost_config()) {
                this.ShowModalMsgBox(ver_header . "`n尚未配置 Bifrost 目标参数，请先点击【配置参数...】完成填写。", "CATIA 通信接口测试（Bifrost）", 48, owner_hwnd)
                return { ok_count: 0, total: 0 }
            }
            if !CATIAConnector.is_available("com_bifrost") {
                this.ShowModalMsgBox(ver_header . "`nBifrost 组件未就绪：" . CATIAConnector.get_last_error("com_bifrost"), "CATIA 通信接口测试（Bifrost）", 48, owner_hwnd)
                return { ok_count: 0, total: 0 }
            }
        }

        if !IsObject(instances)
            instances := CATIAConnector.enumerate_catia_instances()
        if (instances.Length == 0) {
            this.ShowModalMsgBox(ver_header . "`n未检测到运行中的 CATIA 实例。", "CATIA 通信接口测试（Bifrost）", 48, owner_hwnd)
            return { ok_count: 0, total: 0 }
        }

        bridge := ""
        app := ""
        ok_count := 0
        lines := ver_header . "检测到 " . instances.Length . " 个 CATIA 实例：`n"
        try {
            if (use_temp_bridge) {
                dll_path := CATIAConnector._resolve_dll_path()
                if (dll_path == "") {
                    this.ShowModalMsgBox(ver_header . "`n未找到 Bifrost64.dll。", "CATIA 通信接口测试（Bifrost）", 48, owner_hwnd)
                    return { ok_count: 0, total: instances.Length }
                }
                bridge := BifrostBridge(dll_path, module_name, factory_symbol, BifrostBridge.FLAG_BORROWED_PTR, 1500, 0)
            }
            for inst in instances {
                app := use_temp_bridge ? bridge.get_by_pid(inst.pid, 1500) : CATIAConnector.get_app_by_hwnd(inst.hwnd, 0, "com_bifrost")
                if (!app) {
                    err_txt := use_temp_bridge ? CATIAConnector.format_bifrost_error(bridge.get_last_error(inst.pid), bridge.get_last_hr(inst.pid)) : CATIAConnector.get_last_error("com_bifrost")
                    lines .= Format("`n• PID {}：连接失败（{}）", inst.pid, err_txt)
                    continue
                }
                ok_count++
                wb := ""
                doc := "<无活动文档>"
                try wb := app.GetWorkbenchId()
                try doc := app.ActiveDocument.Name
                lines .= Format("`n• PID {}：[Bifrost] 已连通 | 工作台={} | 文档={}", inst.pid, wb != "" ? wb : "-", doc)
                app := ""
            }
        } catch Error as e {
            lines .= "`n• 测试异常：" . e.Message
        } finally {
            ; 先释放 COM 代理再释放临时 BifrostBridge，防止提前卸载 DLL
            app := ""
            bridge := ""
        }
        if (use_temp_bridge)
            lines .= "`n`n提示：本次测试未保存配置；如需使用，请点「填入并关闭」并回上一窗口保存。"
        this.ShowModalMsgBox(lines, "CATIA 通信接口测试（Bifrost）", 64, owner_hwnd)
        return { ok_count: ok_count, total: instances.Length }
    }

    _TryNativeCatiaDiagnostics(mode) {
        result := { reported: false, text: "" }
        intel := this._GetIntelClient()
        if (!IsObject(intel) || !HasMethod(intel, "CatiaListInstances"))
            return result
        inst_res := ""
        try inst_res := intel.CatiaListInstances()
        if (!IsObject(inst_res) || !this._ReadField(inst_res, "ok", false))
            return result
        data := this._ReadField(inst_res, "data", "")
        instances := this._ReadField(data, "instances", "")
        if !(instances is Array)
            return result
        if (instances.Length == 0) {
            result.text := "uclc-core 原生内核：在线，未检测到运行中的 CATIA 实例。"
            return result
        }
        mode_label := (mode == "com_bifrost") ? "Bifrost（多实例）" : "COM 接口（标准单实例）"
        lines := "模式：" . mode_label . "`nuclc-core 原生内核诊断：在线，检测到 " . instances.Length . " 个 CATIA 实例：`n"
        ok_count := 0
        for inst in instances {
            pid := this._ReadField(inst, "pid", 0)
            hwnd := this._ReadField(inst, "main_hwnd", 0)
            title := String(this._ReadField(inst, "window_title", ""))
            channel := String(this._ReadField(inst, "channel", ""))
            wb_res := ""
            if HasMethod(intel, "CatiaGetWorkbench")
                try wb_res := intel.CatiaGetWorkbench(pid, hwnd)
            wb_data := IsObject(wb_res) ? this._ReadField(wb_res, "data", "") : ""
            wb_ok := (IsObject(wb_res) && this._ReadField(wb_res, "ok", false) && IsObject(wb_data) && this._ReadField(wb_data, "ok", false)) ? true : false
            if (wb_ok) {
                ok_count++
                wb_id := String(this._ReadField(wb_data, "workbench_id", ""))
                wb_channel := String(this._ReadField(wb_data, "channel", channel))
                lines .= Format("`n• PID {}：[{}] 已连通 | 工作台={} | 窗口={}", pid, (wb_channel != "" ? wb_channel : "uclc-core"), (wb_id != "" ? wb_id : "-"), (title != "" ? title : "-"))
            } else {
                err_msg := ""
                if IsObject(wb_res)
                    err_msg := String(this._ReadField(wb_res, "error", ""))
                if (err_msg == "" && IsObject(wb_data))
                    err_msg := String(this._ReadField(wb_data, "error", ""))
                if (err_msg == "")
                    err_msg := "工作台探测失败"
                lines .= Format("`n• PID {}：原生内核探测失败（{}）", pid, err_msg)
            }
        }
        result.text := lines
        if (instances.Length > 0 && ok_count == instances.Length) {
            result.reported := true
            title := "CATIA 通信接口测试（" . (mode == "com_bifrost" ? "Bifrost" : "标准 COM") . " · uclc-core）"
            this.ShowModalMsgBox(lines, title, 64)
        }
        return result
    }

    OnTestCatiaCom(*) {
        mode := this.GetSelectedCatiaMode()
        if (mode == "legacy") {
            this.ShowModalMsgBox("当前选择的是 AHK / Power-Input 窗口通道，无需 COM 握手。", "CATIA 通信接口测试", 64)
            return
        }

        native_note := this._TryNativeCatiaDiagnostics(mode)
        if (native_note.reported)
            return

        if (mode == "com_standard") {
            res := CATIAConnector.inspect_standard_instances()
            if (res.instances.Length == 0) {
                msg := "未检测到运行中的 CATIA 实例。"
                if (native_note.text != "")
                    msg := native_note.text . "`n`n" . msg
                this.ShowModalMsgBox(msg, "CATIA 通信接口测试（标准 COM）", 48)
                return
            }
            lines := "模式：COM 接口（标准单实例）`n检测到 " . res.instances.Length . " 个 CATIA 实例：`n"
            for item in res.instances {
                if (item.channel == "COM") {
                    lines .= Format("`n• PID {}：[COM] 已连通 | 工作台={} | 文档={}", item.pid, item.wb != "" ? item.wb : "-", item.doc)
                } else {
                    lines .= Format("`n• PID {}：[Power-Input 降级] 非 ROT 注册实例，自动回退传统通道", item.pid)
                }
            }
            if (res.err != "") {
                lines .= "`n`nROT 状态：" . res.err
                lines .= "`n提示：当前已全部自动降级为 Power-Input；当新 CATIA 实例注册进 ROT 后将自动接管 COM。"
            } else if (res.instances.Length > 1) {
                lines .= "`n`n说明：仅首个注册实例走 COM，其余实例自动降级 Power-Input；原注册实例关闭后将自动失效并重探测新注册实例。如需全实例隔离请切换至 Bifrost。"
            }
            if (native_note.text != "")
                lines := native_note.text . "`n`n" . lines
            this.ShowModalMsgBox(lines, "CATIA 通信接口测试（标准 COM）", 64)
            return
        }

        ; 模式 3：Bifrost（多实例）：临时参数测试不走已保存配置，回退 legacy Bifrost 测试
        this._run_bifrost_instances_test()
    }
}
