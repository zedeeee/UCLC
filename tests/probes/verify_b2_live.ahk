#Requires AutoHotkey v2.0
#SingleInstance Force
#Include "%A_ScriptDir%\..\..\Lib\JSON.ahk"
#Include "%A_ScriptDir%\..\..\Lib\CATIA_Connector.ahk"

/**
 * UCLC B2 实机采样诊断工具（V1-V5）
 * 独立轻量 GUI，所有结果保存在内存报告对象，可导出至 ..\..\scratch\b2_live_report.json
 */
class B2LiveVerifier {
    static report := Map()
    static active_timers := []
    static main_gui := ""
    static log_ctrl := ""
    static mode_ddl := ""
    static v1_a_edit := ""
    static v1_b_edit := ""
    static v2_cmd_edit := ""
    static v3_cmd_edit := ""
    static v5_countdown := 0
    static v5_timer_cb := ""

    static Run() {
        this.report := Map(
            "tool", "tests/probes/verify_b2_live.ahk",
            "started_at", FormatTime(A_Now, "yyyy-MM-dd HH:mm:ss"),
            "ahk_version", A_AhkVersion,
            "v1", [],
            "v2", [],
            "v3", [],
            "v4", [],
            "v5", []
        )
        cfg_src := this.configure_bifrost_from_config()
        this.report["bifrost_config_source"] := cfg_src
        this.build_gui()
        this.log_line("V1-V5 实机采样工具已启动；当前模式=" . this.mode_ddl.Text)
        if (cfg_src != "")
            this.log_line("已从配置载入 Bifrost 参数: " . cfg_src)
        else
            this.log_line("未读取到 BifrostModule/BifrostSymbol，com_bifrost 可能未就绪")
    }

    static configure_bifrost_from_config() {
        candidates := [A_AppData "\UCLC\config.json", A_ScriptDir "\..\..\config.json"]
        for path in candidates {
            if !FileExist(path)
                continue
            try {
                cfg := JSON.parse(FileRead(path, "UTF-8"))
                if (Type(cfg) != "Map" || !cfg.Has("CATIAEngine"))
                    continue
                ec := cfg["CATIAEngine"]
                if (Type(ec) != "Map")
                    continue
                mod := ec.Has("BifrostModule") ? Trim(String(ec["BifrostModule"])) : ""
                sym := ec.Has("BifrostSymbol") ? Trim(String(ec["BifrostSymbol"])) : ""
                if (mod != "" && sym != "") {
                    CATIAConnector.configure(mod, sym)
                    return path
                }
            } catch {
                continue
            }
        }
        return ""
    }

    static build_gui() {
        cls := this
        this.main_gui := Gui("+Owner", "UCLC B2 Live Verifier (V1-V5)")
        this.main_gui.Opt("-Owner")
        this.main_gui.Opt("+Disabled")
        this.main_gui.Opt("-Disabled")
        this.main_gui.SetFont("s9", "Microsoft YaHei UI")

        this.main_gui.Add("Text", "x20 y18 w90", "引擎模式:")
        this.mode_ddl := this.main_gui.Add("DropDownList", "x115 y14 w180",
            ["com_standard", "com_bifrost"])
        this.mode_ddl.Choose(2)

        btn_export := this.main_gui.Add("Button", "x700 y12 w120", "导出报告")
        btn_export.OnEvent("Click", (*) => cls.on_export())

        this.main_gui.Add("Text", "x20 y54 w105", "V1 命令 A(带Hdr):")
        this.v1_a_edit := this.main_gui.Add("Edit", "x130 y50 w230",
            "CATAifDirectManipulationHdr")
        this.main_gui.Add("Text", "x375 y54 w120", "V1 命令 B(不带Hdr):")
        this.v1_b_edit := this.main_gui.Add("Edit", "x500 y50 w200",
            "CATAifDirectManipulation")
        btn_v1 := this.main_gui.Add("Button", "x715 y48 w105", "V1 错Hdr测试")
        btn_v1.OnEvent("Click", (*) => cls.on_v1())

        this.main_gui.Add("Text", "x20 y92 w105", "V2 命令 ID:")
        this.v2_cmd_edit := this.main_gui.Add("Edit", "x130 y88 w230",
            "CATAfrRedoOrRepeatHdr")
        btn_v2 := this.main_gui.Add("Button", "x375 y86 w200", "V2 修饰键测试(延迟2s)")
        btn_v2.OnEvent("Click", (*) => cls.on_v2())

        this.main_gui.Add("Text", "x20 y130 w105", "V3 交互命令:")
        this.v3_cmd_edit := this.main_gui.Add("Edit", "x130 y126 w230",
            "CATAifDirectManipulationHdr")
        btn_v3 := this.main_gui.Add("Button", "x375 y124 w200", "V3 STA耗时测试(1500ms)")
        btn_v3.OnEvent("Click", (*) => cls.on_v3())

        btn_v4 := this.main_gui.Add("Button", "x20 y162 w200", "V4 Repeat ID 对比")
        btn_v4.OnEvent("Click", (*) => cls.on_v4())
        btn_v5 := this.main_gui.Add("Button", "x235 y162 w200", "V5 焦点采样(倒计时4s)")
        btn_v5.OnEvent("Click", (*) => cls.on_v5())

        this.log_ctrl := this.main_gui.Add("Edit", "x20 y205 w800 h400 ReadOnly VScroll")
        this.main_gui.OnEvent("Close", (*) => cls.on_gui_close())
        this.main_gui.Show("w840 h625")
    }

    static log_line(msg) {
        if (this.log_ctrl == "")
            return
        ts := FormatTime(A_Now, "HH:mm:ss")
        line := "[" . ts . "] " . msg
        cur := this.log_ctrl.Value
        this.log_ctrl.Value := (cur == "" ? "" : cur . "`r`n") . line
    }

    static start_timer(cb, period_ms) {
        this.active_timers.Push(cb)
        SetTimer(cb, period_ms)
    }

    static start_once(delay_ms, cb) {
        this.active_timers.Push(cb)
        SetTimer(cb, -delay_ms)
    }

    static on_gui_close() {
        for cb in this.active_timers {
            try SetTimer(cb, 0)
        }
        this.active_timers := []
        this.v5_timer_cb := ""
        try this.main_gui.Destroy()
        ExitApp
    }

    static get_active_catia_hwnd() {
        fg := WinExist("A")
        if !fg
            return 0
        root := DllCall("GetAncestor", "Ptr", fg, "UInt", 2, "Ptr")
        try {
            if (root && StrLower(WinGetProcessName("ahk_id " . root)) == "cnext.exe")
                return root
            if (StrLower(WinGetProcessName("ahk_id " . fg)) == "cnext.exe")
                return fg
        }
        return 0
    }

    static snapshot_modifiers() {
        keys := ["LAlt", "RAlt", "LCtrl", "RCtrl", "LShift", "RShift"]
        out := Map()
        for k in keys {
            out[k] := Map("phys", GetKeyState(k, "P"), "logic", GetKeyState(k))
        }
        return out
    }

    static snapshot_focus() {
        snap := Map(
            "fg_hwnd", 0, "fg_title", "", "fg_class", "", "fg_pid", 0,
            "focus_classnn", "", "focus_hwnd", 0, "focus_class", ""
        )
        fg := WinExist("A")
        snap["fg_hwnd"] := fg
        if fg {
            try {
                snap["fg_title"] := WinGetTitle("ahk_id " . fg)
                snap["fg_class"] := WinGetClass("ahk_id " . fg)
                snap["fg_pid"] := WinGetPID("ahk_id " . fg)
            }
        }
        classnn := ""
        try classnn := ControlGetFocus("A")
        snap["focus_classnn"] := classnn
        if (classnn != "") {
            try {
                snap["focus_hwnd"] := ControlGetHwnd(classnn, "A")
                snap["focus_class"] := WinGetClass("ahk_id " . snap["focus_hwnd"])
            }
            if (snap["focus_class"] == "")
                snap["focus_class"] := RegExReplace(classnn, "\d+$", "")
        }
        return snap
    }

    static run_start_command(hwnd, cmd_id, mode, timeout_ms := 0) {
        res := Map(
            "timestamp", FormatTime(A_Now, "yyyy-MM-dd HH:mm:ss"),
            "mode", mode,
            "hwnd", hwnd,
            "command_id", cmd_id,
            "app_acquired", false,
            "elapsed_ms", -1,
            "status", 0,
            "raw_return", "",
            "exception_thrown", false,
            "exception_text", "",
            "error", ""
        )
        if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd)) {
            res["error"] := "未检测到活动的 CATIA 窗口"
            return res
        }
        app := ""
        try app := CATIAConnector.get_app_by_hwnd(hwnd, timeout_ms, mode)
        catch Error as e {
            res["exception_thrown"] := true
            res["exception_text"] := e.Message
            res["error"] := "获取 app 异常: " . e.Message
            return res
        }
        if !app {
            res["error"] := "无法获取 CATIA Application: "
                . CATIAConnector.get_last_error(mode)
            return res
        }
        res["app_acquired"] := true
        start_tick := A_TickCount
        ret := ""
        try {
            ret := app.StartCommand(cmd_id)
            res["status"] := 1
        } catch Error as e {
            res["status"] := -1
            res["exception_thrown"] := true
            res["exception_text"] := e.Message
        }
        res["elapsed_ms"] := A_TickCount - start_tick
        try {
            res["raw_return"] := String(ret)
        }
        return res
    }

    static detect_super_input_popup(pid, wait_ms := 600) {
        deadline := A_TickCount + wait_ms
        loop {
            title := pid ? ("超级输入消息 ahk_pid " . pid) : "超级输入消息"
            hwnd := WinExist(title)
            if !hwnd
                hwnd := WinExist("超级输入消息")
            if hwnd {
                t := ""
                try t := WinGetTitle("ahk_id " . hwnd)
                return { detected: true, hwnd: hwnd, title: t }
            }
            if (A_TickCount >= deadline)
                break
            Sleep 50
        }
        return { detected: false, hwnd: 0, title: "" }
    }

    static summarize(res) {
        s := Format("cmd={1} status={2} elapsed={3}ms exc={4}",
            res["command_id"], res["status"], res["elapsed_ms"],
            res["exception_thrown"])
        if (res["exception_text"] != "")
            s .= " exc_text=" . res["exception_text"]
        if (res["error"] != "")
            s .= " error=" . res["error"]
        if (res.Has("popup_detected"))
            s .= " popup=" . res["popup_detected"]
        if (res.Has("exceeded_threshold"))
            s .= " exceeded_1500ms=" . res["exceeded_threshold"]
        return s
    }

    static v1_run_one(hwnd, cmd_id, mode, label) {
        res := this.run_start_command(hwnd, cmd_id, mode)
        res["label"] := label
        pid := 0
        if (hwnd && DllCall("IsWindow", "Ptr", hwnd)) {
            try pid := WinGetPID("ahk_id " . hwnd)
        }
        pop := this.detect_super_input_popup(pid, 600)
        res["popup_detected"] := pop.detected
        res["popup_title"] := pop.title
        if (pop.detected) {
            try WinClose("ahk_id " . pop.hwnd)
            try WinWaitClose("ahk_id " . pop.hwnd, , 1)
            res["popup_auto_closed"] := true
        }
        return res
    }

    static on_v1(*) {
        mode := this.mode_ddl.Text
        id_a := Trim(this.v1_a_edit.Value)
        id_b := Trim(this.v1_b_edit.Value)
        if (id_a == "" || id_b == "") {
            this.log_line("V1: 请输入两个命令 ID")
            return
        }
        this.log_line("V1 开始: mode=" . mode . ", A=" . id_a . ", B=" . id_b)
        hwnd := this.get_active_catia_hwnd()
        res_a := this.v1_run_one(hwnd, id_a, mode, "with_hdr_input")
        this.report["v1"].Push(res_a)
        this.log_line("V1 A -> " . this.summarize(res_a))
        Sleep 250
        res_b := this.v1_run_one(hwnd, id_b, mode, "without_hdr_input")
        this.report["v1"].Push(res_b)
        this.log_line("V1 B -> " . this.summarize(res_b))
    }

    static on_v2(*) {
        mode := this.mode_ddl.Text
        cmd_id := Trim(this.v2_cmd_edit.Value)
        if (cmd_id == "") {
            this.log_line("V2: 请输入命令 ID")
            return
        }
        cls := this
        this.log_line("V2: 2 秒后执行 " . cmd_id . "，请按住 Alt/Ctrl/Shift")
        cb := () => cls.execute_v2(cmd_id, mode)
        this.start_once(2000, cb)
    }

    static execute_v2(cmd_id, mode) {
        this.log_line("V2 触发: 开始采样修饰键与焦点")
        before_mod := this.snapshot_modifiers()
        before_focus := this.snapshot_focus()
        hwnd := this.get_active_catia_hwnd()
        res := this.run_start_command(hwnd, cmd_id, mode)
        after_mod := this.snapshot_modifiers()
        after_focus := this.snapshot_focus()
        res["before_modifiers"] := before_mod
        res["after_modifiers"] := after_mod
        res["before_focus"] := before_focus
        res["after_focus"] := after_focus
        this.report["v2"].Push(res)
        this.log_line("V2 -> " . this.summarize(res))
    }

    static on_v3(*) {
        mode := this.mode_ddl.Text
        cmd_id := Trim(this.v3_cmd_edit.Value)
        if (cmd_id == "") {
            this.log_line("V3: 请输入交互命令 ID")
            return
        }
        this.log_line("V3 开始: mode=" . mode . ", cmd=" . cmd_id)
        hwnd := this.get_active_catia_hwnd()
        res := this.run_start_command(hwnd, cmd_id, mode)
        res["threshold_ms"] := CATIAConnector.default_timeout_ms
        res["exceeded_threshold"] := (res["elapsed_ms"] > CATIAConnector.default_timeout_ms)
        this.report["v3"].Push(res)
        this.log_line("V3 -> " . this.summarize(res))
    }

    static on_v4(*) {
        mode := this.mode_ddl.Text
        this.log_line("V4 开始: mode=" . mode)
        hwnd := this.get_active_catia_hwnd()
        for id in ["CATAfrRedoOrRepeatHdr", "RedoOrRepeat"] {
            res := this.run_start_command(hwnd, id, mode)
            this.report["v4"].Push(res)
            this.log_line("V4 -> " . this.summarize(res))
            Sleep 300
        }
    }

    static on_v5(*) {
        mode := this.mode_ddl.Text
        if (this.v5_timer_cb != "") {
            try SetTimer(this.v5_timer_cb, 0)
            this.v5_timer_cb := ""
        }
        this.v5_countdown := 4
        this.log_line("V5: 4 秒后采样，请切换到目标窗口/焦点")
        cls := this
        this.v5_timer_cb := () => cls.v5_tick(mode)
        this.start_timer(this.v5_timer_cb, 1000)
    }

    static v5_tick(mode) {
        this.v5_countdown -= 1
        if (this.v5_countdown > 0) {
            this.log_line("V5: 倒计时 " . this.v5_countdown . " 秒...")
            return
        }
        if (this.v5_timer_cb != "") {
            try SetTimer(this.v5_timer_cb, 0)
            this.v5_timer_cb := ""
        }
        this.execute_v5_sample(mode)
    }

    static execute_v5_sample(mode) {
        focus := this.snapshot_focus()
        hwnd := this.get_active_catia_hwnd()
        wb := ""
        wb_err := ""
        if (!hwnd) {
            wb_err := "未检测到活动的 CATIA 窗口"
        } else {
            app := ""
            try app := CATIAConnector.get_app_by_hwnd(hwnd, 0, mode)
            catch Error as e {
                wb_err := e.Message
            }
            if (app) {
                try wb := app.GetWorkbenchId()
                catch Error as e {
                    wb_err := e.Message
                }
            } else if (wb_err == "") {
                wb_err := CATIAConnector.get_last_error(mode)
            }
        }
        sample := Map(
            "timestamp", FormatTime(A_Now, "yyyy-MM-dd HH:mm:ss"),
            "mode", mode,
            "fg_hwnd", focus["fg_hwnd"],
            "fg_title", focus["fg_title"],
            "fg_class", focus["fg_class"],
            "fg_pid", focus["fg_pid"],
            "focus_classnn", focus["focus_classnn"],
            "focus_hwnd", focus["focus_hwnd"],
            "focus_class", focus["focus_class"],
            "catia_hwnd", hwnd,
            "workbench_id", wb,
            "workbench_error", wb_err
        )
        this.report["v5"].Push(sample)
        this.log_line("V5 采样 -> fg=" . focus["fg_title"]
            . " class=" . focus["fg_class"]
            . " focus=" . focus["focus_classnn"]
            . " ctrl_hwnd=" . focus["focus_hwnd"]
            . " focus_class=" . focus["focus_class"]
            . " wb=" . wb . (wb_err != "" ? " err=" . wb_err : ""))
    }

    static on_export(*) {
        this.report["exported_at"] := FormatTime(A_Now, "yyyy-MM-dd HH:mm:ss")
        scratch_dir := A_ScriptDir "\..\..\scratch"
        if !DirExist(scratch_dir)
            DirCreate(scratch_dir)
        out_path := scratch_dir "\b2_live_report.json"
        try {
            f := FileOpen(out_path, "w", "UTF-8-RAW")
            f.Write(JSON.stringify(this.report, , "  "))
            f.Close()
            this.log_line("报告已导出: " . out_path)
        } catch Error as e {
            this.log_line("报告导出失败: " . e.Message)
        }
    }
}

B2LiveVerifier.Run()
