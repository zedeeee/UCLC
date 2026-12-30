#Requires AutoHotkey v2.0
#Include "..\UiCommon.ahk"
#Include "..\Dialogs.ahk"
#Include "..\SettingsShell.ahk"

class GeneralPage extends ISettingsPage {
    gui := ""
    shell := ""
    _loading_settings := false
    chk_startup := ""
    chk_desktop_shortcut := ""
    edit_config_dir := ""
    btn_browse_config_dir := ""
    btn_reset_config_dir := ""
    btn_import_cfg := ""
    btn_export_cfg := ""
    chk_updater_enabled := ""
    ddl_updater_channel := ""
    btn_check_update := ""
    txt_update_notice := ""
    btn_view_update := ""

    Meta() {
        return { id: "general", title: "常规", order: 30 }
    }

    Build(gui_obj, shell) {
        this.gui := gui_obj
        this.shell := shell

        gui_obj.Add("GroupBox", "x20 y40 w510 h70", "启动选项")
        this.chk_startup := gui_obj.Add("Checkbox", "x40 y66 h20", "跟随系统启动")
        this.chk_desktop_shortcut := gui_obj.Add("Checkbox", "x220 y66 h20", "桌面快捷方式")
        this.chk_desktop_shortcut.Value := AppSettings.DesktopShortcut_Enabled

        gui_obj.Add("GroupBox", "x20 y125 w510 h115", "个人配置")
        gui_obj.Add("Text", "x40 y153 w65 h20", "存储路径:")
        this.edit_config_dir := gui_obj.Add("Edit", "x105 y150 w270 h24 ReadOnly", AppSettings.ConfigDir)
        this.edit_config_dir.ToolTip := "  配置文件的存放路径（只读），点击【选择...】或【恢复默认】切换目录"
        this.btn_browse_config_dir := gui_obj.Add("Button", "x382 y149 w62 h26", "选择...")
        this.btn_reset_config_dir := gui_obj.Add("Button", "x449 y149 w66 h26", "恢复默认")
        this.btn_import_cfg := gui_obj.Add("Button", "x40 y192 w140 h26", "导入备份配置")
        this.btn_export_cfg := gui_obj.Add("Button", "x190 y192 w140 h26", "导出备份配置")

        gui_obj.Add("GroupBox", "x20 y255 w510 h85", "软件更新")
        this.chk_updater_enabled := gui_obj.Add("Checkbox", "x40 y280 h20", "启用自动检查更新")
        gui_obj.Add("Text", "x220 y282 w65 h20", "更新分支:")
        choose_idx := (AppSettings.Updater_Channel == "Preview") ? 2 : 1
        this.ddl_updater_channel := gui_obj.Add("DropDownList", "x285 y279 w150 Choose" . choose_idx, ["稳定版", "预览版"])
        this.btn_check_update := gui_obj.Add("Button", "x440 y278 w65 h26", "检查更新")
        avail_ver := this._GetState("AvailableUpdateVersion", "")
        has_notice := (AppSettings.Updater_Enabled && avail_ver != "") ? true : false
        is_preview := (this._GetState("LatestIsPreview", "0") == "1")
        ver_tag := is_preview ? " [预览版]" : " [稳定版]"
        this.txt_update_notice := gui_obj.Add("Text", "x40 y311 w340 h20 cRed w700" . (has_notice ? "" : " Hidden"), has_notice ? "发现新版本 " avail_ver ver_tag "！" : "")
        this.btn_view_update := gui_obj.Add("Link", "x390 y311 w130 h20" . (has_notice ? "" : " Hidden"), '<a id="view_update">查看更新内容</a>')
    }

    Bind(shell) {
        if IsObject(shell)
            this.shell := shell
        if !IsObject(this.chk_startup)
            return
        this.chk_startup.OnEvent("Click", ObjBindMethod(this, "OnStartupClick"))
        this.chk_desktop_shortcut.OnEvent("Click", ObjBindMethod(this, "OnDesktopShortcutClick"))
        this.btn_browse_config_dir.OnEvent("Click", ObjBindMethod(this, "BrowseConfigDir"))
        this.btn_reset_config_dir.OnEvent("Click", ObjBindMethod(this, "ResetConfigDir"))
        this.btn_import_cfg.OnEvent("Click", ObjBindMethod(this, "ImportConfigFile"))
        this.btn_export_cfg.OnEvent("Click", ObjBindMethod(this, "ExportConfigFile"))
        this.chk_updater_enabled.OnEvent("Click", ObjBindMethod(this, "OnUpdaterEnabledClick"))
        this.ddl_updater_channel.OnEvent("Change", ObjBindMethod(this, "OnUpdaterChannelChange"))
        this.btn_check_update.OnEvent("Click", ObjBindMethod(this, "OnCheckUpdateClick"))
        this.btn_view_update.OnEvent("Click", ObjBindMethod(this, "OnViewUpdateClick"))
    }

    Load(shell) {
        if IsObject(shell)
            this.shell := shell
        this._loading_settings := true
        try {
            this.chk_updater_enabled.Value := AppSettings.Updater_Enabled ? 1 : 0
            this.ddl_updater_channel.Choose(AppSettings.Updater_Channel == "Preview" ? 2 : 1)

            ; 打开设置页时以系统实时状态校对，避免外部删除快捷方式/关闭自启后仍显示旧勾选
            if (!this._StartupEnabledOnSystem())
                AppSettings.Startup_Enabled := 0
            if (!FileExist(A_Desktop "\UCLC.lnk"))
                AppSettings.DesktopShortcut_Enabled := 0
            this.chk_startup.Value := AppSettings.Startup_Enabled ? 1 : 0
            this.chk_desktop_shortcut.Value := AppSettings.DesktopShortcut_Enabled ? 1 : 0
            this.edit_config_dir.Value := AppSettings.ConfigDir
        } finally {
            this._loading_settings := false
        }
        this.RefreshUpdateNotice()
    }

    OnCheckUpdateClick(*) {
        UCLCUpdater.CheckForUpdate(true, this.gui)
    }

    CreateShortcut(*) {
        ShortcutManager.CreateDesktopShortcut()
    }

    BrowseConfigDir(*) {
        path := DirSelect("*" . AppSettings.ConfigDir, 3, "请选择自定义同步/备份目录 (支持网盘文件夹)")
        if !path
            return
        this._ApplyConfigDirSwitch(path)
    }

    ResetConfigDir(*) {
        this._ApplyConfigDirSwitch(AppSettings.DefaultConfigDir)
    }

    _EnsureCommandsDraftSettledForSwitch() {
        model := this._GetShellModel()
        if !IsObject(model)
            return true
        orig_json := ""
        try {
            orig_json := model.original_json_str
        } catch {
        }
        if (orig_json == "" || !HasMethod(model, "check_dirty"))
            return true
        if (IsObject(this.shell) && HasMethod(this.shell, "FlushAllPending")) {
            try {
                this.shell.FlushAllPending()
            } catch {
            }
        }
        if (!model.check_dirty(AppSettings.commands_obj))
            return true
        ans := this._ShowModal(
            "「命令」页存在未保存的修改。切换配置目录或导入前请先处理：`n`n选择【是】保存命令修改后继续；`n选择【否】放弃未保存修改后继续；`n选择【取消】中止操作。",
            "未保存的命令修改",
            "YesNoCancel Icon?"
        )
        if (ans == "Cancel")
            return false
        if (ans == "Yes")
            return this._SaveAllPending()
        if HasMethod(model, "rollback_commands")
            model.rollback_commands()
        return true
    }

    _ApplyConfigDirSwitch(target_dir) {
        norm_target := AppSettings.NormalizeDirPath(target_dir)
        if (norm_target == "")
            norm_target := AppSettings.NormalizeDirPath(AppSettings.DefaultConfigDir)
        if (AppSettings.PathsEqual(norm_target, AppSettings.ConfigDir)) {
            this._SetStatus("目标目录与当前配置目录相同，无需切换。")
            return
        }
        AppSettings.FlushPendingConfig()
        if (!this._EnsureCommandsDraftSettledForSwitch())
            return

        existing := AppSettings.HasExistingConfigFiles(norm_target)
        conflict_mode := "migrate"
        if (existing.has_config || existing.has_commands) {
            found_desc := (existing.has_config ? "config.json" : "")
                . ((existing.has_config && existing.has_commands) ? " 与 " : "")
                . (existing.has_commands ? existing.commands_file : "")
            ans := this._ShowModal(
                "目标目录中已存在配置文件（" found_desc "）：`n" norm_target "`n`n"
                "选择【是】：加载目标目录现有配置并立即重载；`n"
                "选择【否】：用当前配置覆盖目标目录（先备份目标为 .bak）；`n"
                "选择【取消】：放弃切换。",
                "目标目录存在已有配置",
                "YesNoCancel Icon?"
            )
            if (ans == "Cancel")
                return
            conflict_mode := (ans == "Yes") ? "load" : "overwrite"
        }

        try {
            AppSettings.SaveConfigDir(norm_target, conflict_mode)
            msg := (conflict_mode == "load")
                ? "已切换并加载目标目录配置（若热键有变更请重载 UCLC 生效）。"
                : ((conflict_mode == "overwrite")
                    ? "已用当前配置覆盖目标目录并完成切换（原文件已备份为 .bak）。"
                    : "已迁移并切换至新的配置目录。")
            this._RefreshAllPages(msg)
        } catch Error as err {
            if IsObject(this.edit_config_dir)
                this.edit_config_dir.Value := AppSettings.ConfigDir
            this._ShowModal(err.Message, "切换配置目录失败", "Icon! 16")
        }
    }

    OnStartupClick(*) {
        if (this._loading_settings || !this._IsShellValid())
            return
        val := this.chk_startup.Value ? 1 : 0
        old := AppSettings.Startup_Enabled ? 1 : 0
        ok := StartupManager.SetStartup(val ? true : false)
        if (!ok) {
            this.chk_startup.Value := old
            this._ShowModal("设置开机自动启动失败，请检查系统权限或启动文件夹是否可写。", "设置失败", "Icon! 16")
            return
        }
        try {
            AppSettings.SaveConfigPatch("General", Map("Startup", val))
        } catch Error as err {
            try StartupManager.SetStartup(old ? true : false)
            this.chk_startup.Value := old
            AppSettings.Startup_Enabled := old
            this._ShowModal("保存开机自动启动设置失败：" . err.Message, "保存失败", "Icon! 16")
            return
        }
        AppSettings.Startup_Enabled := val
    }

    OnDesktopShortcutClick(*) {
        if (this._loading_settings || !this._IsShellValid())
            return
        val := this.chk_desktop_shortcut.Value ? 1 : 0
        old := AppSettings.DesktopShortcut_Enabled ? 1 : 0
        lnk_path := A_Desktop "\UCLC.lnk"
        ok := true
        if (val) {
            ok := ShortcutManager.CreateDesktopShortcut() && FileExist(lnk_path) != ""
        } else {
            if (FileExist(lnk_path)) {
                try FileDelete(lnk_path)
                catch {
                    ok := false
                }
            }
            if (ok && FileExist(lnk_path))
                ok := false
        }
        if (!ok) {
            this.chk_desktop_shortcut.Value := old
            this._ShowModal("设置桌面快捷方式失败，请检查桌面目录是否可写。", "设置失败", "Icon! 16")
            return
        }
        try {
            AppSettings.SaveConfigPatch("General", Map("DesktopShortcut", val))
        } catch Error as err {
            if (old) {
                try ShortcutManager.CreateDesktopShortcut()
            } else {
                if (FileExist(lnk_path)) {
                    try FileDelete(lnk_path)
                }
            }
            this.chk_desktop_shortcut.Value := old
            AppSettings.DesktopShortcut_Enabled := old
            this._ShowModal("保存桌面快捷方式设置失败：" . err.Message, "保存失败", "Icon! 16")
            return
        }
        AppSettings.DesktopShortcut_Enabled := val
    }

    OnUpdaterEnabledClick(*) {
        if (this._loading_settings || !this._IsShellValid())
            return
        val := this.chk_updater_enabled.Value ? 1 : 0
        old := AppSettings.Updater_Enabled ? 1 : 0
        try {
            AppSettings.SaveConfigPatch("Updater", Map("Enabled", val))
        } catch Error as err {
            this.chk_updater_enabled.Value := old
            AppSettings.Updater_Enabled := old
            this._ShowModal("保存自动更新设置失败：" . err.Message, "保存失败", "Icon! 16")
            return
        }
        AppSettings.Updater_Enabled := val
        if (!val) {
            try StateManager.Set("AvailableUpdateVersion", "")
            try StateManager.Set("LastPromptVersion", "")
            try StateManager.Set("LastPromptDate", "")
            try StateManager.Set("LastCheckTime", "")
            try SettingsController.RefreshUpdateNotice()
            if IsSet(add_coustom_tray_menu)
                try add_coustom_tray_menu()
        }
    }

    OnUpdaterChannelChange(*) {
        if (this._loading_settings || !this._IsShellValid())
            return
        new_channel := InStr(this.ddl_updater_channel.Text, "预览") ? "Preview" : "Release"
        if (new_channel != AppSettings.Updater_Channel) {
            try {
                AppSettings.SaveUpdaterConfig("Channel", new_channel)
            } catch Error as err {
                this.ddl_updater_channel.Choose(AppSettings.Updater_Channel == "Preview" ? 2 : 1)
                this._ShowModal("保存更新分支失败：" . err.Message, "保存失败", "Icon! 16")
                return
            }
            try StateManager.Set("AvailableUpdateVersion", "")
            try StateManager.Set("LastPromptVersion", "")
            try StateManager.Set("LastPromptDate", "")
            try StateManager.Set("LastCheckTime", "")
            try SettingsController.RefreshUpdateNotice()
            if (this.chk_updater_enabled.Value) {
                SetTimer(() => UCLCUpdater.CheckForUpdate(false), -100)
            }
        }
        if (new_channel == "Preview")
            this._SetStatus("  预览版 — 适合尝鲜，优先体验最新功能与修复。")
        else
            this._SetStatus("  稳定版 — 推荐日常使用。")
    }

    OnViewUpdateClick(*) {
        avail_ver := this._GetState("AvailableUpdateVersion", "")
        if (avail_ver != "") {
            ShowUpdateGUI(avail_ver, AppSettings.Version, this._GetState("LatestReleaseNotes", "暂无更新说明。"), this._GetState("LatestDownloadUrl", ""), this.gui)
        } else {
            UCLCUpdater.CheckForUpdate(true, this.gui)
        }
    }

    RefreshUpdateNotice() {
        if !IsObject(this.txt_update_notice)
            return
        avail_ver := this._GetState("AvailableUpdateVersion", "")
        has_notice := (AppSettings.Updater_Enabled && avail_ver != "") ? true : false
        try {
            is_preview := (this._GetState("LatestIsPreview", "0") == "1")
            ver_tag := is_preview ? " [预览版]" : " [稳定版]"
            this.txt_update_notice.Text := has_notice ? "发现新版本 " avail_ver ver_tag "！" : ""
            this.txt_update_notice.Opt(has_notice ? "-Hidden" : "+Hidden")
            if IsObject(this.btn_view_update) {
                this.btn_view_update.Opt(has_notice ? "-Hidden" : "+Hidden")
                if (has_notice) {
                    try this.btn_view_update.Text := '<a id="view_update">查看更新内容</a>'
                    try this.btn_view_update.Redraw()
                }
            }
        } catch {
        }
    }

    ImportConfigFile(*) {
        cmd_file := AppSettings.GetCommandsFilename()
        source_dir := DirSelect("*" . AppSettings.ConfigDir, 3, "请选择要导入的 UCLC 备份文件夹 (可含 config.json 或 " cmd_file ")")
        if !source_dir
            return
        AppSettings.FlushPendingConfig()
        if (!this._EnsureCommandsDraftSettledForSwitch())
            return
        if (this._ShowModal(
            "导入备份支持仅含 config.json 或仅含 " cmd_file " 的单文件或双文件导入。`n"
            "导入 config.json 将保留本机存储路径、启动项、Everything 路径与 B27 图标路径，原文件自动备份为 .bak。是否继续？",
            "导入确认",
            "YesNo Icon?"
        ) != "Yes")
            return
        try {
            res := AppSettings.ImportConfig(source_dir)
            imported := []
            if res.imported_config
                imported.Push("config.json")
            if res.imported_commands
                imported.Push(res.commands_file)
            label := ""
            for i, name in imported
                label .= (i > 1 ? " 与 " : "") . name
            this._RefreshAllPages("已导入 " label " 并重载设置（热键改动请重载 UCLC 生效）。")
            this._ShowModal("已成功导入：" label "。`n界面已重新载入最新设置；若快捷键有变化，请重新载入 UCLC。", "导入成功", "Iconi")
        } catch Error as e {
            this._ShowModal("导入失败: " e.Message, "错误", 16)
        }
    }

    ExportConfigFile(*) {
        AppSettings.FlushPendingConfig()
        model := this._GetShellModel()
        if (IsObject(model) && HasMethod(model, "check_dirty")) {
            orig_json := ""
            try {
                orig_json := model.original_json_str
            } catch {
            }
            if (orig_json != "") {
                if (IsObject(this.shell) && HasMethod(this.shell, "FlushAllPending")) {
                    try {
                        this.shell.FlushAllPending()
                    } catch {
                    }
                }
                if (model.check_dirty(AppSettings.commands_obj)) {
                    if (this._ShowModal(
                        "「命令」页存在未保存修改。本次导出仅包含磁盘上已落盘的配置与命令文件，不会自动保存草稿。是否继续？",
                        "导出提示",
                        "YesNo Icon?"
                    ) != "Yes")
                        return
                }
            }
        }
        target_dir := DirSelect("*" . AppSettings.ConfigDir, 3, "请选择或新建一个文件夹以保存 UCLC 配置备份")
        if !target_dir
            return
        try {
            res := AppSettings.ExportConfig(target_dir)
            items := []
            if res.exported_config
                items.Push("config.json（仅同步偏好）")
            if res.exported_commands
                items.Push(res.commands_file)
            list_str := ""
            for i, name in items
                list_str .= (i > 1 ? " 与 " : "") . name
            this._ShowModal("配置成功备份至：`n" target_dir "`n`n已导出：" list_str "。", "导出成功", "Iconi")
        } catch Error as e {
            this._ShowModal("导出失败: " e.Message, "错误", 16)
        }
    }

    _GetState(key, default_val := "") {
        try {
            return StateManager.Get(key, default_val)
        } catch {
        }
        return default_val
    }

    _StartupEnabledOnSystem() {
        try {
            return StartupManager.IsEnabled() ? true : false
        } catch {
        }
        return true
    }

    _IsShellValid() {
        if !IsObject(this.shell)
            return false
        if HasMethod(this.shell, "IsValid")
            return this.shell.IsValid() ? true : false
        return true
    }

    _GetShellModel() {
        if !IsObject(this.shell)
            return ""
        if (this.shell is Map)
            return this.shell.Has("model") ? this.shell["model"] : ""
        if ObjHasOwnProp(this.shell, "model")
            return this.shell.model
        if HasProp(this.shell, "model")
            return this.shell.model
        return ""
    }

    _SaveAllPending() {
        if (!IsObject(this.shell) || !HasMethod(this.shell, "SaveAllChanges"))
            return true
        return this.shell.SaveAllChanges() ? true : false
    }

    _RefreshAllPages(sb_msg := "") {
        if (IsObject(this.shell) && HasMethod(this.shell, "RefreshAllPages"))
            this.shell.RefreshAllPages(sb_msg)
    }

    _SetStatus(text) {
        if (IsObject(this.shell) && HasMethod(this.shell, "SetStatus")) {
            try {
                this.shell.SetStatus(text)
            } catch {
            }
        }
    }

    _ShowModal(text, title, options := "") {
        return this.shell.ShowModalMsgBox(text, title, options)
    }
}
