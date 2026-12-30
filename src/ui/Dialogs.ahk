#Requires AutoHotkey v2.0
#Include "UiCommon.ahk"

class UpdateGUI extends Gui {
    __New(latestVersion, currentVersion, releaseNotes, downloadUrl, parentGui := "") {
        super.__New("-MinimizeBox +MaximizeBox +Resize" . (parentGui ? " +Owner" . parentGui.Hwnd : ""), "UCLC 软件更新")
        this.Opt("+MinSize500x380")

        this.parentGui := parentGui
        this.latestVersion := latestVersion
        this.downloadUrl := downloadUrl

        is_preview := (StateManager.Get("LatestIsPreview", "0") == "1")
        ver_tag := is_preview ? " [预览版]" : " [稳定版]"
        UIFont.Apply(this, "s13 bold c0078D7")
        this.txt_latest := this.Add("Text", "x25 y20 w470 h26", "发现新版本 " latestVersion ver_tag)
        UIFont.Apply(this, "s9.5 norm c666666")
        this.txt_current := this.Add("Text", "x25 y48 w470 h20", "当前版本: " currentVersion)
        UIFont.Apply(this, "s9 norm cDefault")

        this.gb_notes := this.Add("GroupBox", "x20 y78 w480 h245", " 版本更新说明与日志 ")
        this.edit_notes := this.Add("Edit", "x32 y102 w456 h208 ReadOnly Multi +VScroll -E0x200 -Tabstop", releaseNotes)

        this.btn_skip := this.Add("Button", "x20 y338 w100 h34", "跳过此版本")
        this.btn_cancel := this.Add("Button", "x245 y338 w100 h34", "暂不更新")
        UIFont.Apply(this, "s9 bold")
        this.btn_download := this.Add("Button", "x355 y338 w145 h34 Default", "前往下载更新")
        UIFont.Apply(this, "s9 norm")

        this.btn_download.OnEvent("Click", ObjBindMethod(this, "OnDownload"))
        this.btn_skip.OnEvent("Click", ObjBindMethod(this, "OnSkip"))
        this.btn_cancel.OnEvent("Click", ObjBindMethod(this, "OnCancel"))
        this.OnEvent("Close", ObjBindMethod(this, "OnCancel"))
        this.OnEvent("Escape", ObjBindMethod(this, "OnCancel"))
        this.OnEvent("Size", ObjBindMethod(this, "OnSize"))
    }

    UpdateData(latestVersion, currentVersion, releaseNotes, downloadUrl) {
        this.latestVersion := latestVersion
        this.downloadUrl := downloadUrl
        is_preview := (StateManager.Get("LatestIsPreview", "0") == "1")
        ver_tag := is_preview ? " [预览版]" : " [稳定版]"
        this.txt_latest.Value := "发现新版本 " latestVersion ver_tag
        this.txt_current.Value := "当前版本: " currentVersion
        this.edit_notes.Value := releaseNotes
    }

    OnSize(guiObj, minMax, width, height, *) {
        if (minMax == -1)
            return
        try {
            this.txt_latest.Move(, , width - 50)
            this.txt_current.Move(, , width - 50)
            this.gb_notes.Move(, , width - 40, height - 145)
            this.edit_notes.Move(, , width - 64, height - 182)
            btnY := height - 52
            this.btn_skip.Move(, btnY)
            this.btn_cancel.Move(width - 275, btnY)
            this.btn_download.Move(width - 165, btnY)
        }
    }

    CloseModal() {
        if (this.HasProp("parentGui") && this.parentGui) {
            try this.parentGui.Opt("-Disabled")
            try WinActivate(this.parentGui.Hwnd)
        }
        this.Destroy()
        UpdateGUI.instance := ""
    }

    OnDownload(*) {
        if (this.downloadUrl != "")
            Run(this.downloadUrl)
        this.CloseModal()
    }

    OnSkip(*) {
        try {
            AppSettings.SaveUpdaterConfig("SkippedVersion", this.latestVersion)
        } catch Error as err {
            MsgBox("保存跳过版本失败：" . err.Message, "保存失败", "Owner" this.Hwnd)
            return
        }
        this.CloseModal()
    }

    OnCancel(*) {
        this.CloseModal()
    }

    static instance := ""
}

ShowUpdateGUI(latestVersion, currentVersion, releaseNotes, downloadUrl, parentGui := "") {
    if (UpdateGUI.instance && WinExist(UpdateGUI.instance.Hwnd)) {
        UpdateGUI.instance.UpdateData(latestVersion, currentVersion, releaseNotes, downloadUrl)
        if (UpdateGUI.instance.HasProp("parentGui") && UpdateGUI.instance.parentGui)
            try UpdateGUI.instance.parentGui.Opt("+Disabled")
        UpdateGUI.instance.Show()
        try UpdateGUI.instance.btn_download.Focus()
        try SendMessage(0x00B1, 0, 0, UpdateGUI.instance.edit_notes.Hwnd)
        return
    }
    dlg := UpdateGUI(latestVersion, currentVersion, releaseNotes, downloadUrl, parentGui)
    if (parentGui)
        try parentGui.Opt("+Disabled")
    UpdateGUI.instance := dlg
    try {
        dlg.Show("w660 h500 Center")
        try dlg.btn_download.Focus()
        try SendMessage(0x00B1, 0, 0, dlg.edit_notes.Hwnd)
    } catch Error as err {
        if (parentGui)
            try parentGui.Opt("-Disabled")
        UpdateGUI.instance := ""
        try dlg.Destroy()
        throw err
    }
}

class ManualMarkGUI extends Gui {
    __New(parentGui := "") {
        super.__New("-MinimizeBox -MaximizeBox +AlwaysOnTop +Owner" (parentGui ? parentGui.Hwnd : ""), "手动标记 CATIA 窗口")
        UIFont.Apply(this)
        this.parentGui := parentGui
        this.OnEvent("Close", ObjBindMethod(this, "OnClose"))
        this.OnEvent("Escape", ObjBindMethod(this, "OnClose"))

        this.Add("Text", "x20 y15 w340 h20", "先选择窗口类型，再点击对应的 CATIA 窗口：")

        this.radio_main := this.Add("Radio", "x20 y45 w100 h22 Checked", "绘图窗口")
        this.radio_popup := this.Add("Radio", "x140 y45 w150 h22", "弹窗")

        this.Add("GroupBox", "x20 y80 w340 h130", "获取到的窗口信息")

        this.Add("Text", "x35 y105 w40 h20", "程序:")
        this.edit_exe := this.Add("Edit", "x80 y102 w260 ReadOnly", "")

        this.Add("Text", "x35 y135 w40 h20", "类名:")
        this.edit_class := this.Add("Edit", "x80 y132 w260 ReadOnly", "")

        this.Add("Text", "x35 y165 w40 h20", "标题:")
        this.edit_title := this.Add("Edit", "x80 y162 w260 ReadOnly", "")

        this.btn_confirm := this.Add("Button", "x200 y225 w80 h30 +Disabled", "确认添加")
        this.btn_confirm.OnEvent("Click", ObjBindMethod(this, "OnConfirm"))

        this.btn_cancel := this.Add("Button", "x285 y225 w75 h30", "取消")
        this.btn_cancel.OnEvent("Click", ObjBindMethod(this, "OnClose"))

        this.captured_window := ""

        this.update_func := ObjBindMethod(this, "OnUpdate")
        SetTimer(this.update_func, 200)
    }

    OnUpdate() {
        try {
            hwnd := WinGetID("A")
            if (!hwnd || hwnd == this.Hwnd) {
                return
            }

            process_name := WinGetProcessName(hwnd)
            if (StrLower(process_name) == "cnext.exe") {
                win_info := Object()
                win_info.title := WinGetTitle(hwnd)
                win_info.class := WinGetClass(hwnd)
                win_info.exe := process_name
                win_info.hwnd := hwnd

                if (!this.captured_window || this.captured_window.hwnd != hwnd) {
                    this.captured_window := win_info
                    this.edit_exe.Value := win_info.exe
                    this.edit_class.Value := win_info.class
                    this.edit_title.Value := win_info.title
                    this.btn_confirm.Opt("-Disabled")
                }
            }
        }
    }

    OnConfirm(*) {
        if (!this.captured_window)
            return

        label := this.radio_main.Value ? "Main_Interface" : "Popup_Dialog"

        prev_vectors := AppSettings._DeepClone(FeatureMatcher.learned_vectors)
        FeatureMatcher.learn_sample(this.captured_window, label)
        try {
            FeatureMatcher.SaveToConfig()
        } catch Error as err {
            FeatureMatcher.learned_vectors := prev_vectors
            MsgBox("保存窗口规则失败：" . err.Message, "保存失败", 16 " Owner" this.Hwnd)
            return
        }

        Logger.tooltip("窗口规则已保存！", 1500)
        this.OnClose()
    }

    OnClose(*) {
        if (this.HasProp("update_func")) {
            SetTimer(this.update_func, 0)
        }
        if (this.HasProp("parentGui") && this.parentGui) {
            try WinShow(this.parentGui.Hwnd)
        }
        this.Destroy()
        ManualMarkGUI.instance := ""
    }

    static instance := ""
}

ShowManualMarkGUI(parentGui := "") {
    if (ManualMarkGUI.instance && WinExist(ManualMarkGUI.instance.Hwnd)) {
        ManualMarkGUI.instance.Show()
        return
    }
    if (parentGui)
        try WinHide(parentGui.Hwnd)

    ManualMarkGUI.instance := ManualMarkGUI(parentGui)
    ManualMarkGUI.instance.Show("w380 h280 Center")
}

class KnowledgeManagerGUI extends Gui {
    __New(parentGui := "") {
        super.__New("+Resize +MaximizeBox -MinimizeBox +MinSize400x200 +Owner" (parentGui ? parentGui.Hwnd : ""), "管理已标记的窗口")
        UIFont.Apply(this)
        this.parentGui := parentGui
        this.OnEvent("Close", ObjBindMethod(this, "OnClose"))
        this.OnEvent("Escape", ObjBindMethod(this, "OnClose"))
        this.OnEvent("Size", ObjBindMethod(this, "OnSize"))

        this.Add("Text", "x20 y20 w560 h20", "以下是 UCLC 已经认识的 CATIA 窗口。如果标记错误，您可以右键点击某项进行删除。")
        this.lv := this.Add("ListView", "x20 y50 w560 h280 +Grid", ["内部ID", "窗口类型", "程序", "类名", "标题"])

        this.lv.ModifyCol(1, 100)
        this.lv.ModifyCol(2, 100)
        this.lv.ModifyCol(3, 80)
        this.lv.ModifyCol(4, 120)
        this.lv.ModifyCol(5, 160)

        this.context_menu := Menu()
        this.context_menu.Add("删除选中的窗口记录", ObjBindMethod(this, "DeleteSelected"))

        this.lv.OnEvent("ContextMenu", ObjBindMethod(this, "ShowContextMenu"))

        this.LoadData()
    }

    OnSize(guiObj, minMax, width, height) {
        if (minMax == -1)
            return

        try {
            this.lv.Move(, , width - 40, height - 70)
        }
    }

    LoadData() {
        this.lv.Delete()

        for idx, base in FeatureMatcher.learned_vectors {
            this.lv.Add("", base["id"], base["label"], base["exe"], base["class_raw"], base["title_raw"])
        }
    }

    ShowContextMenu(GuiCtrlObj, Item, IsRightClick, X, Y) {
        if (Item = 0)
            return
        this.context_menu.Show(X, Y)
    }

    DeleteSelected(*) {
        selected_row := this.lv.GetNext(0, "F")
        if (!selected_row)
            return

        id_to_delete := this.lv.GetText(selected_row, 1)
        result := MsgBox("确定要删除 ID 为 " id_to_delete " 的特征锚点吗？`n删除后立即生效，且不可恢复。", "确认删除", 36 " Owner" this.Hwnd)
        if (result != "Yes")
            return

        new_vectors := []
        for base in FeatureMatcher.learned_vectors {
            if (base["id"] != id_to_delete) {
                new_vectors.Push(base)
            }
        }

        prev_vectors := FeatureMatcher.learned_vectors
        FeatureMatcher.learned_vectors := new_vectors
        try {
            FeatureMatcher.SaveToConfig()
        } catch Error as err {
            FeatureMatcher.learned_vectors := prev_vectors
            MsgBox("保存窗口记录删除失败：" . err.Message, "保存失败", 16 " Owner" this.Hwnd)
            return
        }
        this.LoadData()
        Logger.tooltip("窗口记录已删除并保存！", 1000)
    }

    OnClose(*) {
        if (this.parentGui)
            try this.parentGui.Opt("-Disabled")
        this.Destroy()
        KnowledgeManagerGUI.instance := ""
    }

    static instance := ""
}

ShowKnowledgeManagerGUI(parentGui := "") {
    if (KnowledgeManagerGUI.instance && WinExist(KnowledgeManagerGUI.instance.Hwnd)) {
        KnowledgeManagerGUI.instance.LoadData()
        if (parentGui)
            try parentGui.Opt("+Disabled")
        KnowledgeManagerGUI.instance.Show()
        return
    }
    dlg := KnowledgeManagerGUI(parentGui)
    if (parentGui)
        try parentGui.Opt("+Disabled")
    KnowledgeManagerGUI.instance := dlg
    try {
        dlg.Show("w600 h350 Center")
    } catch Error as err {
        if (parentGui)
            try parentGui.Opt("-Disabled")
        KnowledgeManagerGUI.instance := ""
        try dlg.Destroy()
        throw err
    }
}
