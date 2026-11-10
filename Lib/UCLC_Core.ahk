#Requires AutoHotkey v2.0

#Include "JSON.ahk"
#Include "Version.ahk"
#Include "UCLC_System.ahk"

;-==== [ 状态管理模块: StateManager (.state) ] ====-
class StateManager {
    static StateFile => (AppSettings.ConfigDir != "" ? AppSettings.ConfigDir : AppSettings.DefaultConfigDir) "\.state"
    static _state_obj := Map()
    static _loaded := false

    static Init() {
        if (this._loaded)
            return
        this._loaded := true
        if FileExist(this.StateFile) {
            try {
                text := FileRead(this.StateFile, "UTF-8")
                this._state_obj := JSON.parse(text)
                if (!IsObject(this._state_obj))
                    this._state_obj := Map()
            } catch {
                this._state_obj := Map()
            }
        }
    }

    static Get(key, defaultVal := "") {
        this.Init()
        return (this._state_obj.Has(key) && this._state_obj[key] != "") ? this._state_obj[key] : defaultVal
    }

    static Set(key, value) {
        this.Init()
        if (value == "") {
            if this._state_obj.Has(key)
                this._state_obj.Delete(key)
        } else {
            this._state_obj[key] := value
        }
        try {
            dir := (AppSettings.ConfigDir != "" ? AppSettings.ConfigDir : AppSettings.DefaultConfigDir)
            if (!DirExist(dir))
                DirCreate(dir)
            if FileExist(this.StateFile . ".bak")
                try FileDelete(this.StateFile . ".bak")
            if FileExist(this.StateFile)
                FileDelete(this.StateFile)
            FileAppend(JSON.stringify(this._state_obj), this.StateFile, "UTF-8")
        } catch Error as e {
            Logger.info("保存 .state 状态文件失败: " . e.Message)
        }
    }
}

;-==== [ 原模块: AppSettings.ahk ] ====-
class AppSettings {
    static DefaultConfigDir := A_AppData "\UCLC"
    static ConfigDir := ""
    static config_json_path := ""
    static commands_json_path := ""

    static config_obj := Map()
    static commands_obj := Map()
    static alias_obj := Map()
    static hotkey_obj := Map()

    static alias_ini_path := ""
    static hotkey_ini_path := ""

    static DEBUG_I := ""
    static workbench_list := Map()
    static current_workbench := ""
    static Everything_Enabled := 0
    static AutoIME_Enabled := 1
    static Version := UCLC_VERSION
    static Everything_Path := ""
    static Everything_Hotkey := ""

    static Volume_Enabled := 0
    static Calc_Enabled := 0
    static Calc_Hotkey := ""

    static Updater_Enabled := 1
    static Updater_Channel := "Preview"
    static Updater_LastCheckTime := ""
    static Updater_SkippedVersion := ""

    static workbench_mapping := Map()

    static LoadWorkbenchMapping() {
        mapping_file := A_ScriptDir "\data\workbench_mapping.json"
        if FileExist(mapping_file) {
            try {
                text := FileRead(mapping_file, "UTF-8")
                parsed := JSON.parse(text)
                this.workbench_mapping := parsed.Has("mapping") ? parsed["mapping"] : parsed
            } catch {
                this.workbench_mapping := Map()
            }
        } else {
            this.workbench_mapping := Map()
        }
    }

    static GetWbName(id, lang := "Simplified_Chinese") {
        if this.workbench_mapping.Has(id) {
            if this.workbench_mapping[id].Has(lang) {
                return this.workbench_mapping[id][lang]
            }
            if this.workbench_mapping[id].Has("English") {
                return this.workbench_mapping[id]["English"]
            }
        }
        return id
    }

    static GetWbIdByUI(name) {
        ; 解决 CATIA 多工作台同名（如 Drafting 背景和主工作台都叫“工程制图”）导致反查 ID 不准的问题
        static canonical_map := Map(
            "工程制图", "CATDrwDrwWkb",
            "Drafting", "CATDrwDrwWkb",
            "零件设计", "CATPcfPartWkb",
            "Part Design", "CATPcfPartWkb"
        )
        if canonical_map.Has(name) {
            return canonical_map[name]
        }

        for id, langs in this.workbench_mapping {
            for lang, val in langs {
                if (val == name) {
                    return id
                }
            }
        }
        return name
    }

    static Init() {
        if !DirExist(this.DefaultConfigDir)
            try DirCreate(this.DefaultConfigDir)

        this.ConfigDir := this.DefaultConfigDir
        default_config_path := this.DefaultConfigDir "\config.json"

        ; 只要在根目录下发现 config.ini 就将其迁移到 AppData 目录下的 config.json
        if (FileExist(A_ScriptDir "\config.ini")) {
            ConfigMigrator.MigrateIniToJson(A_ScriptDir "\config.ini", default_config_path)
        }

        ; 场景 3：旧版 v3 JSON 继承（从项目根目录迁移到 AppData 目录，完成无感继承）
        old_config_path := A_ScriptDir "\config.json"
        if (FileExist(old_config_path) && old_config_path != default_config_path) {
            try {
                if (!FileExist(default_config_path))
                    FileCopy(old_config_path, default_config_path, true)
                FileMove(old_config_path, old_config_path ".bak", true)
            }
        }

        ; 读取默认目录的全局配置
        if (FileExist(default_config_path)) {
            text := FileRead(default_config_path, "UTF-8")
            this.config_obj := JSON.parse(text)
        } else {
            this.config_obj := Map(
                "通用", Map("DEBUG", "0"),
                "UserConf", Map("命令配置", "commands.json", "配置目录", ""),
                "Everything", Map("Enabled", "0", "Path", "", "Hotkey", ""),
                "AutoIME", Map(
                    "AUTOCAD", "ACAD.exe",
                    "CATIA", "CNEXT.exe"
                )
            )
            FileAppend(JSON.stringify(this.config_obj), default_config_path, "UTF-8")
        }

        ; 检查用户是否自定义了配置存储/网盘同步目录
        custom_dir := ""
        if (this.config_obj.Has("UserConf") && this.config_obj["UserConf"].Has("配置目录")) {
            custom_dir := Trim(this.config_obj["UserConf"]["配置目录"])
        }
        if (custom_dir != "" && DirExist(custom_dir)) {
            this.ConfigDir := custom_dir
        } else if (custom_dir != "") {
            try {
                DirCreate(custom_dir)
                this.ConfigDir := custom_dir
            } catch {
                this.ConfigDir := this.DefaultConfigDir
            }
        } else {
            this.ConfigDir := this.DefaultConfigDir
        }
        this.config_json_path := this.ConfigDir "\config.json"

        ; 若启用外部自定义目录且存在独立 config.json，载入该同步配置
        if (this.ConfigDir != this.DefaultConfigDir && FileExist(this.config_json_path)) {
            try {
                text := FileRead(this.config_json_path, "UTF-8")
                this.config_obj := JSON.parse(text)
            }
        }

        commands_file := "commands.json"
        if (this.config_obj.Has("UserConf") && this.config_obj["UserConf"].Has("命令配置")) {
            commands_file := this.config_obj["UserConf"]["命令配置"]
        }
        this.commands_json_path := this.ConfigDir "\" commands_file

        ; 场景 3：旧版 v3 user-config/commands.json 或旧根目录下文件继承到新目录
        old_cmd_path1 := A_ScriptDir "\user-config\" commands_file
        old_cmd_path2 := A_ScriptDir "\" commands_file
        if (!FileExist(this.commands_json_path)) {
            if (FileExist(old_cmd_path1)) {
                try {
                    FileCopy(old_cmd_path1, this.commands_json_path, true)
                    FileMove(old_cmd_path1, old_cmd_path1 ".bak", true)
                }
            } else if (FileExist(old_cmd_path2)) {
                try {
                    FileCopy(old_cmd_path2, this.commands_json_path, true)
                    FileMove(old_cmd_path2, old_cmd_path2 ".bak", true)
                }
            }
        }

        ; 场景 2：参照 v2.4.2 逻辑，根据字段动态解析旧 INI 并转译至 commands.json（保留原文件追加 .bak）
        alias_name := "alias.ini"
        hotkey_name := "hotkey.ini"
        if (this.config_obj.Has("UserConf")) {
            if (this.config_obj["UserConf"].Has("用户别名"))
                alias_name := this.config_obj["UserConf"]["用户别名"]
            if (this.config_obj["UserConf"].Has("快捷键"))
                hotkey_name := this.config_obj["UserConf"]["快捷键"]
        }
        if (alias_name = "alias.ini" && FileExist(A_ScriptDir "\config.ini.bak")) {
            try alias_name := IniRead(A_ScriptDir "\config.ini.bak", "UserConf", "用户别名", "alias.ini")
            try hotkey_name := IniRead(A_ScriptDir "\config.ini.bak", "UserConf", "快捷键", "hotkey.ini")
        }
        alias_name := StrReplace(alias_name, ".json", ".ini")
        hotkey_name := StrReplace(hotkey_name, ".json", ".ini")

        alias_ini_path := ""
        hotkey_ini_path := ""
        if FileExist(A_ScriptDir "\user-config\" alias_name)
            alias_ini_path := A_ScriptDir "\user-config\" alias_name
        else if FileExist(A_ScriptDir "\" alias_name)
            alias_ini_path := A_ScriptDir "\" alias_name

        if FileExist(A_ScriptDir "\user-config\" hotkey_name)
            hotkey_ini_path := A_ScriptDir "\user-config\" hotkey_name
        else if FileExist(A_ScriptDir "\" hotkey_name)
            hotkey_ini_path := A_ScriptDir "\" hotkey_name

        this.alias_ini_path := alias_ini_path
        this.hotkey_ini_path := hotkey_ini_path

        this.LoadWorkbenchMapping()

        if (!FileExist(this.commands_json_path) && (alias_ini_path != "" || hotkey_ini_path != "")) {
            if (ConfigMigrator.MigrateV2IniToCommandsJson(alias_ini_path, hotkey_ini_path, this.commands_json_path)) {
                if (alias_ini_path != "" && FileExist(alias_ini_path))
                    try FileMove(alias_ini_path, alias_ini_path ".bak", true)
                if (hotkey_ini_path != "" && FileExist(hotkey_ini_path))
                    try FileMove(hotkey_ini_path, hotkey_ini_path ".bak", true)
            }
        }

        ; 场景 4：开箱即用兜底 —— 若此时尚未生成 commands.json，自动自 data/ 目录复制示例模板
        if (!FileExist(this.commands_json_path) && FileExist(A_ScriptDir "\data\commands.example.json")) {
            try {
                if (!DirExist(this.ConfigDir))
                    DirCreate(this.ConfigDir)
                FileCopy(A_ScriptDir "\data\commands.example.json", this.commands_json_path, false)
            }
        }

        ; 载入 JSON 到内存树
        if (FileExist(this.commands_json_path)) {
            this.commands_obj := JSON.parse(FileRead(this.commands_json_path, "UTF-8"))
        } else {
            this.commands_obj := Map()
        }

        ; 自动升维（迁移）：将旧版中文名的 Key 替换为 Internal ID
        migrated := false
        new_commands_obj := Map()
        for k, v in this.commands_obj {
            if (k == "_comment") {
                new_commands_obj[k] := v
                continue
            }
            id := this.GetWbIdByUI(k)
            if (id != k) {
                migrated := true
            }
            new_commands_obj[id] := v
        }

        if (migrated) {
            this.commands_obj := new_commands_obj
            try {
                this.FlushCommands()
            }
        }

        ; 内存反向映射，向下兼容核心执行引擎
        this.alias_obj := Map()
        this.hotkey_obj := Map()

        for wb, cmdArray in this.commands_obj {
            this.alias_obj[wb] := Map()
            this.hotkey_obj[wb] := Map()

            for cmd in cmdArray {
                if (cmd.Has("aliases")) {

                    for alias in cmd["aliases"] {
                        this.alias_obj[wb][alias] := cmd
                    }
                }
                if (cmd.Has("hotkeys")) {
                    for hotkey in cmd["hotkeys"] {
                        this.hotkey_obj[wb][hotkey] := cmd
                    }
                }
            }
        }

        ; 读取常规设置
        this.DEBUG_I := this.config_obj.Has("通用") && this.config_obj["通用"].Has("DEBUG") ? this.config_obj["通用"]["DEBUG"
            ] : 0
        this.Everything_Enabled := this.config_obj.Has("Everything") && this.config_obj["Everything"].Has("Enabled") ?
            Integer(this.config_obj["Everything"]["Enabled"]) : 0
        this.Everything_Path := this.config_obj.Has("Everything") && this.config_obj["Everything"].Has("Path") ? this.config_obj[
            "Everything"]["Path"] : ""
        this.Everything_Hotkey := this.config_obj.Has("Everything") && this.config_obj["Everything"].Has("Hotkey") ? this.config_obj[
            "Everything"]["Hotkey"] : ""
        if (this.Everything_Path == "" || !FileExist(this.Everything_Path)) {
            auto_p := this.FindEverythingPath()
            if (auto_p != "")
                this.Everything_Path := auto_p
        }
        if (this.Everything_Hotkey == "") {
            ini_hk := this.ReadEverythingHotkeyFromIni(this.Everything_Path)
            if (ini_hk != "") {
                this.Everything_Hotkey := ini_hk
            }
        }
        this.AutoIME_Enabled := this.config_obj.Has("AutoIME") && this.config_obj["AutoIME"].Has("Enabled") ?
            this.config_obj["AutoIME"]["Enabled"] : 1

        this.Volume_Enabled := this.config_obj.Has("Volume") && this.config_obj["Volume"].Has("Enabled") ?
            Integer(this.config_obj["Volume"]["Enabled"]) : 0
        this.Calc_Enabled := this.config_obj.Has("Calculator") && this.config_obj["Calculator"].Has("Enabled") ?
            Integer(this.config_obj["Calculator"]["Enabled"]) : 0
        this.Calc_Hotkey := this.config_obj.Has("Calculator") && this.config_obj["Calculator"].Has("Hotkey") ?
            this.config_obj["Calculator"]["Hotkey"] : ""

        this.Updater_Enabled := this.config_obj.Has("Updater") && this.config_obj["Updater"].Has("Enabled") ?
            Integer(this.config_obj["Updater"]["Enabled"]) : 1
        this.Updater_Channel := this.config_obj.Has("Updater") && this.config_obj["Updater"].Has("Channel") ?
            this.config_obj["Updater"]["Channel"] : "Preview"
        this.Updater_LastCheckTime := StateManager.Get("LastCheckTime", "")
        if (this.Updater_LastCheckTime == "" && this.config_obj.Has("Updater") && this.config_obj["Updater"].Has("LastCheckTime")) {
            this.Updater_LastCheckTime := this.config_obj["Updater"]["LastCheckTime"]
        }
        this.Updater_SkippedVersion := this.config_obj.Has("Updater") && this.config_obj["Updater"].Has("SkippedVersion") ?
            this.config_obj["Updater"]["SkippedVersion"] : ""

        ; 初始化工作台列表
        this.workbench_list := Map()
        if (this.hotkey_obj != "") {
            for wb, _ in this.hotkey_obj {
                this.workbench_list[wb] := ""
            }
        }

        this.current_workbench := ""
    }

    static SaveUpdaterConfig(key, value) {
        if (key == "LastCheckTime") {
            this.Updater_LastCheckTime := value
            StateManager.Set("LastCheckTime", value)
            return
        }
        if (!this.config_obj.Has("Updater")) {
            this.config_obj["Updater"] := Map()
        }
        this.config_obj["Updater"][key] := value

        if (key == "Enabled")
            this.Updater_Enabled := Integer(value)
        else if (key == "Channel")
            this.Updater_Channel := value
        else if (key == "LastCheckTime")
            this.Updater_LastCheckTime := value
        else if (key == "SkippedVersion")
            this.Updater_SkippedVersion := value

        try {
            this.FlushConfig()
        } catch Error as e {
            Logger.info("保存 Updater 配置失败: " . e.Message)
        }
    }

    static _atomic_write(filepath, content) {
        tmp_path := filepath . ".tmp"
        bak_path := filepath . ".bak"
        if FileExist(tmp_path)
            FileDelete(tmp_path)
        f := FileOpen(tmp_path, "w", "UTF-8")
        f.Write(content)
        f.Close()
        has_orig := FileExist(filepath)
        if (has_orig)
            FileCopy(filepath, bak_path, 1)
        try {
            FileMove(tmp_path, filepath, 1)
            return true
        } catch Error as err {
            if (has_orig && FileExist(bak_path))
                FileCopy(bak_path, filepath, 1)
            throw Error("文件原子写入失败: " err.Message)
        }
    }

    static FlushConfig() {
        if (this.config_obj.Has("Updater") && IsObject(this.config_obj["Updater"]) && this.config_obj["Updater"].Has("LastCheckTime")) {
            this.config_obj["Updater"].Delete("LastCheckTime")
        }
        this._atomic_write(this.config_json_path, JSON.stringify(this.config_obj))
        if (this.ConfigDir != "" && this.ConfigDir != this.DefaultConfigDir && DirExist(this.DefaultConfigDir)) {
            try this._atomic_write(this.DefaultConfigDir "\config.json", JSON.stringify(this.config_obj))
        }
    }

    static StripEmptyCommandKeys(obj) {
        if (!IsObject(obj))
            return
        for wb, cmdArray in obj {
            if (wb == "_comment" || !IsObject(cmdArray))
                continue
            for cmd in cmdArray {
                if (IsObject(cmd)) {
                    if (cmd.Has("hotkeys") && IsObject(cmd["hotkeys"]) && cmd["hotkeys"].Length == 0)
                        cmd.Delete("hotkeys")
                    if (cmd.Has("aliases") && IsObject(cmd["aliases"]) && cmd["aliases"].Length == 0)
                        cmd.Delete("aliases")
                    if (cmd.Has("args") && IsObject(cmd["args"]) && cmd["args"].Length == 0)
                        cmd.Delete("args")
                    if (cmd.Has("desc") && Trim(cmd["desc"]) == "")
                        cmd.Delete("desc")
                }
            }
        }
    }

    static FlushCommands() {
        this.StripEmptyCommandKeys(this.commands_obj)
        this._atomic_write(this.commands_json_path, JSON.stringify(this.commands_obj))
    }

    static SaveConfigDir(new_dir) {
        new_dir := Trim(new_dir)
        if (new_dir == "")
            new_dir := this.DefaultConfigDir
        if !DirExist(new_dir) {
            try DirCreate(new_dir)
        }
        if !DirExist(new_dir)
            throw Error("无法创建自定义目标目录: " new_dir)

        if (!FileExist(new_dir "\config.json") && FileExist(this.config_json_path))
            try FileCopy(this.config_json_path, new_dir "\config.json", false)
        if (!FileExist(new_dir "\commands.json") && FileExist(this.commands_json_path))
            try FileCopy(this.commands_json_path, new_dir "\commands.json", false)

        this.ConfigDir := new_dir
        this.config_json_path := new_dir "\config.json"
        this.commands_json_path := new_dir "\commands.json"

        if !this.config_obj.Has("UserConf")
            this.config_obj["UserConf"] := Map()
        this.config_obj["UserConf"]["配置目录"] := (new_dir == this.DefaultConfigDir) ? "" : new_dir

        this._atomic_write(this.DefaultConfigDir "\config.json", JSON.stringify(this.config_obj))
        if (new_dir != this.DefaultConfigDir)
            this._atomic_write(this.config_json_path, JSON.stringify(this.config_obj))
    }

    static ExportConfig(target_dir) {
        target_dir := Trim(target_dir)
        if (target_dir == "")
            return false
        if !DirExist(target_dir) {
            try DirCreate(target_dir)
        }
        if !DirExist(target_dir)
            throw Error("无法创建或访问目标备份目录: " target_dir)

        this.FlushConfig()
        this.FlushCommands()

        if FileExist(this.config_json_path)
            FileCopy(this.config_json_path, target_dir "\config.json", true)
        if FileExist(this.commands_json_path)
            FileCopy(this.commands_json_path, target_dir "\commands.json", true)
        return true
    }

    static ImportConfig(source_dir) {
        source_dir := Trim(source_dir)
        if (source_dir == "" || !DirExist(source_dir))
            throw Error("指定的备份目录不存在！")

        has_config := FileExist(source_dir "\config.json")
        has_commands := FileExist(source_dir "\commands.json")
        if (!has_config && !has_commands)
            throw Error("在目录 [" source_dir "] 中未发现 config.json 或 commands.json！")

        if (has_config)
            FileCopy(source_dir "\config.json", this.config_json_path, true)
        if (has_commands)
            FileCopy(source_dir "\commands.json", this.commands_json_path, true)

        this.Init()
        return true
    }

    static FindEverythingPath() {
        reg_paths := [
            "HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\Everything.exe",
            "HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\Everything.exe",
            "HKLM\SOFTWARE\voidtools\Everything",
            "HKLM\SOFTWARE\WOW6432Node\voidtools\Everything"
        ]
        for reg in reg_paths {
            try {
                path := RegRead(reg, "")
                if (path != "" && FileExist(path))
                    return path
            }
            try {
                path := RegRead(reg, "InstallLocation")
                if (path != "") {
                    path := RTrim(path, "\/") "\Everything.exe"
                    if FileExist(path)
                        return path
                }
            }
        }
        file_paths := [
            A_ProgramFiles "\Everything\Everything.exe",
            "C:\Program Files (x86)\Everything\Everything.exe",
            A_ProgramFiles "\Everything 1.5a\Everything64.exe",
            A_AppData "\Local\Programs\Everything\Everything.exe",
            "D:\Program Files\Everything\Everything.exe"
        ]
        for fp in file_paths {
            if FileExist(fp)
                return fp
        }
        return ""
    }

    static ReadEverythingHotkeyFromIni(everythingPath := "") {
        ini_paths := [
            A_AppData "\Everything\Everything.ini",
            A_AppData "\Everything\Everything-1.5a.ini"
        ]
        if (everythingPath != "") {
            SplitPath(everythingPath, , &exeDir)
            ini_paths.Push(exeDir "\Everything.ini", exeDir "\Everything-1.5a.ini")
        }
        val := 0
        for path in ini_paths {
            if FileExist(path) {
                try val := Integer(IniRead(path, "Everything", "show_window_key", 0))
                if (val > 0)
                    break
            }
        }
        if (val <= 0)
            return ""

        vk := val & 0x00FF
        mods := val & 0xFF00
        if (vk == 0)
            return ""

        key_name := ""
        try key_name := GetKeyName(Format("vk{:x}", vk))
        if (key_name == "")
            return ""
        if (StrLen(key_name) == 1)
            key_name := StrUpper(key_name)

        prefix := ""
        if (mods & 0x0100) ; Ctrl = 0x01
            prefix .= "Ctrl + "
        if (mods & 0x0200) ; Alt = 0x02
            prefix .= "Alt + "
        if (mods & 0x0400) ; Shift = 0x04
            prefix .= "Shift + "
        if (mods & 0x0800) ; Win = 0x08
            prefix .= "Win + "

        return prefix . key_name
    }
}

;-==== [ 原模块: ConfigMigrator.ahk ] ====-
class ConfigMigrator {
    /**
     * 将指定的 INI 文件静默转换为 JSON 文件，并将旧文件备份（用于 config.ini）
     * @param ini_path 原始 ini 路径
     * @param json_path 新的 json 路径
     * @returns {Integer} 1 表示成功迁移，0 表示未进行迁移或失败
     */
    static MigrateIniToJson(ini_path, json_path) {
        if (!FileExist(ini_path))
            return 0

        try {
            json_obj := Map()

            ; 如果已有 json，先读入内存
            if FileExist(json_path) {
                try {
                    text := FileRead(json_path, "UTF-8")
                    json_obj := JSON.parse(text)
                }
            }

            sections_str := IniRead(ini_path)
            if (sections_str == "")
                return 0

            loop parse sections_str, "`n", "`r" {
                section := A_LoopField
                if !json_obj.Has(section)
                    json_obj[section] := Map()

                keys_str := IniRead(ini_path, section)
                loop parse keys_str, "`n", "`r" {
                    eq_pos := InStr(A_LoopField, "=")
                    if (eq_pos > 0) {
                        key := Trim(SubStr(A_LoopField, 1, eq_pos - 1))
                        val := Trim(SubStr(A_LoopField, eq_pos + 1))

                        comment := ""
                        semicolon_pos := InStr(val, ";")
                        if (semicolon_pos > 0) {
                            comment := Trim(SubStr(val, semicolon_pos + 1))
                            val := Trim(SubStr(val, 1, semicolon_pos - 1))
                        }

                        json_obj[section][key] := val
                    }
                }
            }

            ; 针对 config.ini 转换出的 config.json，增加新的 commands.json 指向，但保留旧有参数
            if (json_obj.Has("UserConf")) {
                json_obj["UserConf"]["命令配置"] := "commands.json"
            }

            ; 格式化写入 JSON (UTF-8)
            json_str := JSON.stringify(json_obj)

            ; 写入前如果有旧的先删除
            if FileExist(json_path)
                FileDelete(json_path)

            FileAppend(json_str, json_path, "UTF-8")

            ; 迁移完毕后备份，防止未来启动时不断覆盖用户在 GUI 中的修改
            bak_path := ini_path . ".bak"
            if FileExist(bak_path) {
                index := 1
                while FileExist(bak_path . "." index)
                    index++
                bak_path := bak_path . "." index
            }
            FileMove(ini_path, bak_path, true)

            return 1
        }
        catch as e {
            try {
                Logger.info("ConfigMigrator 迁移失败: " . e.Message)
            }
            return 0
        }
    }

    /**
     * 从 V2 的 alias.ini 和 hotkey.ini 合并迁移到 commands.json (Array 结构)
     */
    static MigrateV2IniToCommandsJson(alias_ini, hotkey_ini, commands_json) {
        if (!FileExist(alias_ini) && !FileExist(hotkey_ini))
            return 0

        try {
            commands_obj := Map()

            ParseIniAndMerge(ini_path, is_hotkey) {
                if (!FileExist(ini_path))
                    return

                sections_str := IniRead(ini_path)
                if (sections_str == "")
                    return

                loop parse sections_str, "`n", "`r" {
                    section := A_LoopField
                    section_id := AppSettings.GetWbIdByUI(section)
                    if !commands_obj.Has(section_id)
                        commands_obj[section_id] := []

                    keys_str := IniRead(ini_path, section)
                    loop parse keys_str, "`n", "`r" {
                        eq_pos := InStr(A_LoopField, "=")
                        if (eq_pos > 0) {
                            trigger := Trim(SubStr(A_LoopField, 1, eq_pos - 1))
                            val := Trim(SubStr(A_LoopField, eq_pos + 1))

                            comment := ""
                            semicolon_pos := InStr(val, ";")
                            if (semicolon_pos > 0) {
                                comment := Trim(SubStr(val, semicolon_pos + 1))
                                val := Trim(SubStr(val, 1, semicolon_pos - 1))
                            }

                            clean_val := StrReplace(Trim(val), "&", ",")
                            params := StrSplit(clean_val, ",")

                            cmd := Trim(params[1], " `t")
                            cb := params.Length > 1 ? Trim(params[2], " `t") : ""
                            args_arr := []
                            if (params.Length > 2) {
                                Loop params.Length - 2 {
                                    args_arr.Push(Trim(params[A_Index + 2], " `t"))
                                }
                            }

                            ; 查找同类动作是否已存在
                            found_idx := 0
                            for idx, item in commands_obj[section_id] {
                                if (item.Has("command") && item["command"] == cmd) {
                                    item_cb := item.Has("callback") ? item["callback"] : ""
                                    if (item_cb != cb)
                                        continue

                                    item_args := item.Has("args") ? item["args"] : []
                                    if (item_args.Length != args_arr.Length)
                                        continue
                                    args_match := true
                                    Loop args_arr.Length {
                                        if (item_args[A_Index] != args_arr[A_Index]) {
                                            args_match := false
                                            break
                                        }
                                    }
                                    if (!args_match)
                                        continue

                                    found_idx := idx
                                    break
                                }
                            }

                            if (found_idx > 0) {
                                target := commands_obj[section_id][found_idx]
                            } else {
                                target := Map("command", cmd, "aliases", [], "hotkeys", [])
                                if (cb != "")
                                    target["callback"] := cb
                                if (args_arr.Length > 0)
                                    target["args"] := args_arr
                                commands_obj[section_id].Push(target)
                            }

                            if (comment != "" && !target.Has("desc"))
                                target["desc"] := comment

                            if (is_hotkey) {
                                exists := false
                                for existing in target["hotkeys"] {
                                    if (existing == trigger) {
                                        exists := true
                                        break
                                    }
                                }
                                if (!exists)
                                    target["hotkeys"].Push(trigger)
                            } else {
                                exists := false
                                for existing in target["aliases"] {
                                    if (existing == trigger) {
                                        exists := true
                                        break
                                    }
                                }
                                if (!exists)
                                    target["aliases"].Push(trigger)
                            }
                        }
                    }
                }
            }

            ParseIniAndMerge(alias_ini, false)
            ParseIniAndMerge(hotkey_ini, true)

            AppSettings.StripEmptyCommandKeys(commands_obj)
            json_str := JSON.stringify(commands_obj)
            if FileExist(commands_json)
                FileDelete(commands_json)
            FileAppend(json_str, commands_json, "UTF-8")
            ; 备份原文件
            if FileExist(alias_ini) {
                bak_path := alias_ini . ".bak"
                if FileExist(bak_path) {
                    index := 1
                    while FileExist(bak_path . "." index)
                        index++
                    bak_path := bak_path . "." index
                }
                FileMove(alias_ini, bak_path, true)
            }

            if FileExist(hotkey_ini) {
                bak_path := hotkey_ini . ".bak"
                if FileExist(bak_path) {
                    index := 1
                    while FileExist(bak_path . "." index)
                        index++
                    bak_path := bak_path . "." index
                }
                FileMove(hotkey_ini, bak_path, true)
            }

            return 1
        }
        catch as e {
            try {
                Logger.info("ConfigMigrator 迁移 commands 失败: " . e.Message)
            }
            return 0
        }
    }
}


class CATIAWindow {
    /* 
    ===================================================================
    [Legacy] 硬编码识别逻辑 (主要针对 R27 环境)
    说明：目前的识别已经重构为基于特征向量匹配，但保留此处供参考。
    ===================================================================
    static catia_window_classnn_map := Map(
        "R21", "Afx:",
        "R27", "Afx:",
        "R30", "CATDlgDocument"
    )

    static is_catia_exe_and_title(obj) {
        if (StrLower(obj.exe) == "cnext.exe" and StrUpper(SubStr(obj.title, 1, 8)) == "CATIA V5") {
            return true
        }
        return false
    }

    static is_included_catia_class(obj) {
        test_class := obj.class
        for _, value in this.catia_window_classnn_map {
            if (SubStr(test_class, 1, StrLen(value)) == value) {
                return true
            }
        }
        return false
    }
    ===================================================================
    */

    static identify_window(hwnd := "A") {
        ; 极速缓存验证：如果此 hwnd 已经被归类为 CATIA，直接返回其 class，跳过向量预测
        if WinExist("ahk_group GroupCATIA ahk_id " hwnd) {
            if AppSettings.DEBUG_I {
                try {
                    cached_win := {title: WinGetTitle(hwnd), class: WinGetClass(hwnd), exe: WinGetProcessName(hwnd)}
                    pred := FeatureMatcher.predict(cached_win)
                    Logger.info("已缓存CATIA窗口 命中，得分：" . Round(pred.score, 2) . " 标签：" . pred.label)
                }
            }
            return WinGetClass(hwnd)
        }

        current_window := Object()
        try {
            current_window.title := WinGetTitle(hwnd)
            current_window.class := WinGetClass(hwnd)
            current_window.exe := WinGetProcessName(hwnd)
        }
        catch Error as err {
            Logger.info("对象获取失败")
            return false
        }

        prediction := FeatureMatcher.predict(current_window)
        
        if (prediction.label == "Main_Interface") {
            Logger.info("CATIA主窗口(特征匹配库) 命中，得分：" . Round(prediction.score, 2))
            return current_window.class
        }
        
        if (prediction.label != "Not_CATIA") {
            Logger.info("CATIA弹窗(特征匹配库) 命中：" . prediction.label . " (跳过主界面绑定)")
            return false
        }
        
        Logger.info("非CATIA窗口 未命中: " . current_window.exe)
        return false
    }

    static get_power_input_edit_hwnd() {
        try {
            status_bar_hwnd := ControlGetHwnd("msctls_statusbar321", "A")
            for ctrl in WinGetControls(status_bar_hwnd) {
                if InStr(StrLower(ctrl), "edit") {
                    return ControlGetHwnd(ctrl, status_bar_hwnd)
                }
            }
        } catch {
            ; 若当前前台焦点位于子视口或浮动面板，通过根祖先窗口严格定位当前激活的 CATIA 实例主窗口
            try {
                active_hwnd := WinExist("A")
                root_hwnd := active_hwnd ? DllCall("GetAncestor", "Ptr", active_hwnd, "UInt", 2, "Ptr") : 0 ; GA_ROOT = 2
                main_hwnd := (root_hwnd && WinExist("ahk_id " . root_hwnd . " ahk_group GroupCATIA")) ? root_hwnd : WinExist("ahk_group GroupCATIA")
                if (main_hwnd) {
                    status_bar_hwnd := ControlGetHwnd("msctls_statusbar321", main_hwnd)
                    for ctrl in WinGetControls(status_bar_hwnd) {
                        if InStr(StrLower(ctrl), "edit") {
                            return ControlGetHwnd(ctrl, status_bar_hwnd)
                        }
                    }
                }
            }
        }
        return false
    }
}

class KeyboardController {
    static modifiers := ["LAlt", "RAlt", "LCtrl", "RCtrl", "LShift", "RShift", "LWin", "RWin"]
    static is_healing := false

    /**
     * 强制释放所有修饰键（Alt/Ctrl/Shift/Win），带 vk07 掩码阻断系统菜单与开始菜单激活
     */
    static force_release_all() {
        EventFlightRecorder.log("SEND_ENTER", "force_release_all executed")
        SendInput "{Blind}{vk07}{LAlt Up}{RAlt Up}{LCtrl Up}{RCtrl Up}{LShift Up}{RShift Up}{LWin Up}{RWin Up}"
    }

    /**
     * 统一注册全局防粘滞与透传热键（纯差分检测 + 看门狗定时器）
     */
    static register_anti_sticky_hotkeys() {
        try {
            ; 修复 RAlt & RButton 未注册组合导致的 RAlt 粘滞
            Hotkey(">!RButton", (*) => SendInput("{RButton}"))

            ; 1. 物理抬起监听：延迟 10ms 进行差分校验，杜绝无脑二次虚拟 Up 冲击队列
            for k in this.modifiers {
                Hotkey("~*" . k . " Up", ObjBindMethod(this, "on_key_up", k))
            }

            ; 2. 全局状态自愈探针：在用户点击鼠标时，全盘扫描所有修饰键
            Hotkey("~*LButton", (*) => this.heal_sticky_state("LButton"))
            Hotkey("~*RButton", (*) => this.heal_sticky_state("RButton"))

            ; 3. 看门狗机制：每 3 秒检测一次异常，并强制重挂底层键盘钩子防止静默注销
            SetTimer(() => this.watchdog_check(), 3000)
        } catch Error as e {
            Logger.info("注册防粘滞热键失败：" . e.Message)
        }
    }

    /**
     * 修饰键物理抬起回调：稍作让渡给系统消息泵沉淀后触发精准自愈
     */
    static on_key_up(key, *) {
        EventFlightRecorder.log("PHYS_KEY", key . " UP detected (P=" . GetKeyState(key, "P") . ", L=" . GetKeyState(key) . ")")
        SetTimer(() => this.heal_sticky_state("KeyUp_" . key), -10)
    }

    /**
     * 安全释放单个修饰键（兼容保留）
     */
    static safe_release_key(key, mask_menu := false) {
        if (!GetKeyState(key, "P") && GetKeyState(key)) {
            mask := (mask_menu || InStr(key, "Alt") || InStr(key, "Win")) ? "{vk07}" : ""
            SendInput "{Blind}" mask "{" key " Up}"
        }
    }

    /**
     * 全局状态自愈探针：全量检测物理与逻辑状态的不一致性
     */
    static heal_sticky_state(trigger_source := "Manual") {
        if this.is_healing
            return
        this.is_healing := true
        try {
            release_str := ""
            need_mask := false
            for k in this.modifiers {
                ; 物理上已经没有按，但 Windows 逻辑状态依然处于 Down
                if (!GetKeyState(k, "P") && GetKeyState(k)) {
                    release_str .= "{" k " Up}"
                    if (InStr(k, "Alt") || InStr(k, "Win"))
                        need_mask := true
                    EventFlightRecorder.log("ANOMALY", "STUCK: " . k . " (P=0, L=1), trigger: " . trigger_source)
                }
            }
            if (release_str != "") {
                EventFlightRecorder.dump("AUTO_ANOMALY")
                mask := need_mask ? "{vk07}" : ""
                SendInput "{Blind}" mask release_str
            }
        } finally {
            this.is_healing := false
        }
    }

    /**
     * 底层钩子看门狗：定期纠正假死并重新挂载键盘钩子
     */
    static watchdog_check() {
        this.heal_sticky_state("Watchdog")
        try {
            InstallKeybdHook(true, true)
        }
    }

    /**
     * 按真实物理按压状态精准同步：
     * 1. 物理仍按住的修饰键恢复 Down（支持 Alt+Q, Q, Q 连续击发）
     * 2. 物理已松开的修饰键确保 Up（杜绝幽灵粘滞）
     */
    static restore_physical_state() {
        restore_str := ""
        need_mask := false
        for key in this.modifiers {
            if GetKeyState(key, "P") {
                restore_str .= "{" key " Down}"
            } else if GetKeyState(key) {
                restore_str .= "{" key " Up}"
                if (InStr(key, "Alt") || InStr(key, "Win"))
                    need_mask := true
            }
        }
        if (restore_str != "") {
            EventFlightRecorder.log("SEND_ENTER", "restore_physical_state: " . restore_str)
            mask := need_mask ? "{vk07}" : ""
            SendInput "{Blind}" mask restore_str
        }
    }

    /**
     * 高阶执行器：在一个安全的物理按键隔离环境内执行动作。
     * @param actionCallback 实际要执行的逻辑
     * @param preSleep 执行前强制隔离缓冲（单位：毫秒）
     * @param postSleep 恢复前执行缓冲（单位：毫秒）
     */
    static RunWithModifiersIsolated(actionCallback, preSleep := 10, postSleep := 30) {
        ; 连击极速通道：若是硬件长按连击（Typematic Repeat），延时直接归零，杜绝卡顿
        is_repeat := (A_TimeSincePriorHotkey > 0 && A_TimeSincePriorHotkey < 120 && A_PriorHotkey == A_ThisHotkey)
        if (is_repeat) {
            preSleep := 0
            postSleep := 0
        } else {
            try {
                if (AppSettings.config_obj.Has("通用") && AppSettings.config_obj["通用"].Has("AntiStickyDelay")) {
                    preSleep := Integer(AppSettings.config_obj["通用"]["AntiStickyDelay"])
                    postSleep := preSleep * 3
                }
            }
        }

        EventFlightRecorder.log("SEND_ENTER", "RunWithModifiersIsolated START (repeat=" . is_repeat . ")")
        this.force_release_all()
        if (preSleep > 0)
            Sleep preSleep

        try {
            actionCallback()
        } finally {
            if (postSleep > 0)
                Sleep postSleep
            ; 执行完毕后根据手指真实物理按压状态精准同步
            this.restore_physical_state()
            EventFlightRecorder.log("SEND_ENTER", "RunWithModifiersIsolated END")
        }
    }
}

class CATIAInstance {
    static instances := Map()
    pid := 0
    hdr_cache := Map()

    __New(pid) {
        this.pid := pid
        this.hdr_cache := Map()
    }

    static get_instance(hwnd) {
        pid := WinGetPID(hwnd)
        if !this.instances.Has(pid)
            this.instances[pid] := CATIAInstance(pid)
        return this.instances[pid]
    }

    safe_send_enter(hwnd) {
        if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd))
            return
        try {
            KeyboardController.RunWithModifiersIsolated(() => ControlSend("{Blind}{Enter}", , "ahk_id " . hwnd))
        }
    }

    static safe_send_enter_static(hwnd) {
        if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd))
            return
        try {
            KeyboardController.RunWithModifiersIsolated(() => ControlSend("{Blind}{Enter}", , "ahk_id " . hwnd))
        }
    }

    static is_catia_bindable_context() {
        if WinActive("ahk_group GroupCATIA")
            return true
        
        ; --- 旧版硬编码实现 (保留注释) ---
        ; if WinActive("ahk_class #32770 ahk_exe CNEXT.exe")
        ;     return true
        
        hwnd := WinExist("A")
        if (hwnd) {
            win_info := {
                hwnd: hwnd,
                title: WinGetTitle(hwnd),
                class: WinGetClass(hwnd),
                exe: WinGetProcessName(hwnd)
            }
            pred := FeatureMatcher.predict(win_info)
            if (pred.label != "Not_CATIA") {
                return true
            }
        }
        
        return false
    }

    static get_active_catia_dialog_hwnd() {
        try {
            hwnd := WinExist("A")
            if (hwnd) {
                active_pid := WinGetPID(hwnd)
                win_info := {
                    hwnd: hwnd,
                    title: WinGetTitle(hwnd),
                    class: WinGetClass(hwnd),
                    exe: WinGetProcessName(hwnd)
                }
                pred := FeatureMatcher.predict(win_info)
                if (pred.label == "Popup_Dialog") {
                    return hwnd
                }
                
                ; 如果前台窗口不是弹窗，按 Z-Order 遍历当前进程的所有可见 #32770 窗口
                if (active_pid) {
                    hwnd_list := WinGetList("ahk_class #32770 ahk_pid " active_pid)
                    for h in hwnd_list {
                        if !WinGetTitle(h)
                            continue
                        if !DllCall("IsWindowVisible", "Ptr", h)
                            continue
                            
                        win_info_bg := {
                            hwnd: h,
                            title: WinGetTitle(h),
                            class: WinGetClass(h),
                            exe: win_info.exe
                        }
                        pred_bg := FeatureMatcher.predict(win_info_bg)
                        if (pred_bg.label == "Popup_Dialog") {
                            return h
                        }
                    }
                }
            }
        }
        return 0
    }

    static is_catia_dialog_context() {
        if !this.is_catia_bindable_context()
            return false
        return (this.get_active_catia_dialog_hwnd() != 0)
    }

    static click_dialog_button(keywords, target_hwnd := 0) {
        if !target_hwnd {
            target_hwnd := this.get_active_catia_dialog_hwnd()
        }
        if !target_hwnd
            return false

        if (WinExist("A") != target_hwnd) {
            WinActivate(target_hwnd)
        }

        try {
            for ctrl in WinGetControls(target_hwnd) {
                if !ControlGetVisible(ctrl, target_hwnd)
                    continue
                clean_text := Trim(RegExReplace(StrReplace(ControlGetText(ctrl, target_hwnd), "&", ""), "\([a-zA-Z]\)", ""))
                for kw in keywords {
                    if (clean_text == kw) {
                        PostMessage(0x00F5, 0, 0, ctrl, target_hwnd)  ; BM_CLICK — 不走鼠标消息管道，绕过 MA_ACTIVATEANDEAT
                        SetTimer(() => KeyboardController.heal_sticky_state(), -50)
                        return true
                    }
                }
            }
        }
        return false
    }

    static click_dialog_confirm_button(hwnd := 0) => this.click_dialog_button(["确定", "OK", "是", "Yes"], hwnd)
    static click_dialog_preview_button(hwnd := 0) => this.click_dialog_button(["预览", "Preview"], hwnd)
    static click_dialog_apply_button(hwnd := 0) => this.click_dialog_button(["应用", "Apply"], hwnd)

    /**
     * GSD 模块非阻塞异步弹窗检测与纠偏守卫
     * @param original_id 原始命令标识
     * @param power_input_hwnd 超级输入框控件句柄
     * @param check_count 当前探测轮次
     */
    async_check_hdr(original_id, power_input_hwnd, check_count := 1) {
        pop_title := "超级输入消息 ahk_pid " . this.pid
        if WinExist(pop_title) {
            EventFlightRecorder.log("GSD_FLOW", "async_check_hdr: Popup detected for " . original_id)
            corrected_id := this.handle_hdr_error(power_input_hwnd)
            if corrected_id {
                this.hdr_cache[original_id] := corrected_id
                Logger.info("GSD分支: Hdr 修正成功 -> " . corrected_id)
                ControlSetText("c:" . corrected_id, power_input_hwnd)
                this.safe_send_enter(power_input_hwnd)
            }
            return
        }

        ; 首次探测未发现弹窗，延迟 80ms 再做一次二次确认（应对瞬态高负载机器）
        if (check_count < 2) {
            SetTimer(ObjBindMethod(this, "async_check_hdr", original_id, power_input_hwnd, check_count + 1), -80)
            return
        }

        ; 确认无错误弹窗，证明该命令为完全合法的正向命令，写入正向有效性缓存
        this.hdr_cache[original_id] := original_id
        EventFlightRecorder.log("GSD_FLOW", "async_check_hdr: Positive cached " . original_id)
    }

    handle_hdr_error(power_input_hwnd := 0) {
        EventFlightRecorder.log("GSD_FLOW", "handle_hdr_error: Start popup handling")
        pop_title := "超级输入消息 ahk_pid " . this.pid
        pop_hwnd := WinExist(pop_title)
        if !pop_hwnd {
            pop_hwnd := WinExist("A")
        }
        str := WindowManager.get_window_text_fast(false)

        if (pop_hwnd) {
            WinClose(pop_hwnd)
            WinWaitClose(pop_hwnd, , 2)
        }
        EventFlightRecorder.log("GSD_FLOW", "handle_hdr_error: Popup closed successfully")

        ; 关键加固：确保 CATIA 主窗口解除 Disabled 状态并稳定夺回前台焦点
        main_hwnd := WinExist("ahk_pid " . this.pid)
        if (main_hwnd) {
            WinActivate(main_hwnd)
            WinWaitActive(main_hwnd, , 0.5)
        }
        if (power_input_hwnd && ControlGetVisible(power_input_hwnd)) {
            ControlFocus(power_input_hwnd)
            Sleep 10
        }
        EventFlightRecorder.log("GSD_FLOW", "handle_hdr_error: Main window & input control restabilized")

        loop parse, str, "`n", "`r" {
            if InStr(A_LoopField, "未知命令") {
                command := Trim(SubStr(A_LoopField, InStr(A_LoopField, "：") + 1))
                corrected := (SubStr(command, -3) = "Hdr")
                    ? SubStr(command, 1, StrLen(command) - 3)
                    : command . "Hdr"
                Logger.info("Hdr 修正: " . command . " → " . corrected)
                return corrected
            }
        }
        return ""
    }
}

class CommandEngine {
    static match_current_workbench(workbench_map) {
        try {
            workbench_control_hwnd := ControlGetHwnd("WebBrowser", "A")
            for button in WinGetControls(workbench_control_hwnd) {
                button_name := ControlGetText(button, workbench_control_hwnd)
                id := AppSettings.GetWbIdByUI(button_name)
                if workbench_map.Has(id) {
                    return id
                }
            }
            return "CATAfrGeneralWks"
        }
        catch {
            active_hwnd := WinExist("A")
            MsgBox("无法识别当前工作台，请确保【工作台】工具栏为吸附状态。", "UCLC - CATIA 增强", "Icon! Owner" . active_hwnd)
            return "ERROR_NOT_DOCKED"
        }
    }

    static get_map_value_case_insensitive(m, key, &val) {
        if (Type(m) != "Map")
            return false
        if m.Has(key) {
            val := m[key]
            return true
        }
        for k, v in m {
            if StrCompare(k, key, false) == 0 {
                val := v
                return true
            }
        }
        return false
    }

    static process_config(config) {
        if (Type(config) != "Map")
            return []
        cmd := config.Get("command", "")
        if (cmd == "")
            return []
        result := [cmd]
        if (cb := config.Get("callback", "")) {
            result.Push(cb)
            if (Type(args := config.Get("args", "")) == "Array") {
                result.Push(args*)
            }
        }
        return result
    }

    static read_user_alias(dict_type, section, key) {
        target_obj := (dict_type == "alias") ? AppSettings.alias_obj : AppSettings.hotkey_obj
        try {
            Logger.info("调用 " AppSettings.GetWbName(section))
            if this.get_map_value_case_insensitive(target_obj, section, &section_map) {
                if this.get_map_value_case_insensitive(section_map, key, &config_val) {
                    return this.process_config(config_val)
                }
            }
            Logger.info("调用 " AppSettings.GetWbName("CATAfrGeneralWks"))
            if this.get_map_value_case_insensitive(target_obj, "CATAfrGeneralWks", &general_map) {
                if this.get_map_value_case_insensitive(general_map, key, &config_val) {
                    return this.process_config(config_val)
                }
            }
            Logger.tooltip(Format("没有找到与 '{1}' 对应的命令", key), 1000)
            return 0
        }
        catch Error as e {
            Logger.tooltip(Format("查找 '{1}' 出错: {2}", key, e.Message), 1000)
            return 0
        }
    }

    static execute(input_string, dict_type, power_input_hwnd) {
        current_workbench := this.match_current_workbench(AppSettings.workbench_list)
        if !current_workbench {
            return
        }

        command_id_and_cb_array := this.read_user_alias(dict_type, current_workbench, StrUpper(input_string))
        if !command_id_and_cb_array {
            Logger.tooltip(Format("没有找到与 '{1}' 对应的命令", input_string), 1000)
            return
        }

        original_id := command_id_and_cb_array[1]

        if (!power_input_hwnd || !DllCall("IsWindow", "Ptr", power_input_hwnd)) {
            power_input_hwnd := CATIAWindow.get_power_input_edit_hwnd()
        }
        if (!power_input_hwnd || !DllCall("IsWindow", "Ptr", power_input_hwnd)) {
            return
        }

        if (current_workbench == "CATShapeDesignWorkbenchWkb" || current_workbench == "CATLogicalShapeDesignWorkbench") {
            instance := CATIAInstance.get_instance(power_input_hwnd)
            command_id := instance.hdr_cache.Has(original_id) ? instance.hdr_cache[original_id] : original_id

            ControlSetText("c:" . command_id, power_input_hwnd)
            instance.safe_send_enter(power_input_hwnd)

            ; 纯异步非阻塞守卫：主线程 0ms 瞬间交还控制权，绝不挂起死等！
            if !instance.hdr_cache.Has(original_id) {
                SetTimer(ObjBindMethod(instance, "async_check_hdr", original_id, power_input_hwnd, 1), -60)
            }
        } else {
            ControlSetText("c:" . original_id, power_input_hwnd)
            CATIAInstance.safe_send_enter_static(power_input_hwnd)
        }

        if command_id_and_cb_array.Length >= 2 {
            params := []
            loop command_id_and_cb_array.Length - 2 {
                params.Push(command_id_and_cb_array[A_Index + 2])
            }
            callback_func := command_id_and_cb_array[2]
            if HasMethod(Utilities, callback_func) {
                Utilities.%callback_func%(params*)
            } else if IsSet(%callback_func%) {
                %callback_func%(params*)
            }
        }
    }

    static register_command(ThisHotkey) {
        edit_hwnd := CATIAWindow.get_power_input_edit_hwnd()
        this.execute(ThisHotkey, "hotkey", edit_hwnd)
    }
}

class Utilities {
    static read_all_section_from_ini(ini_path, dict) {
        section_array := StrSplit(IniRead(ini_path), "`n")
        for section in section_array {
            if !dict.Has(section) {
                dict.Set(section, "")
            }
        }
    }

    static export_workshop_exposition() {
        hwnd := WinExist("A")
        catia_class := CATIAWindow.identify_window(hwnd)
        if !catia_class {
            MsgBox("未检测到活动的 CATIA 窗口，请先激活 CATIA。", "UCLC - CATIA 增强", "Icon!")
            return false
        }

        power_input_hwnd := CATIAWindow.get_power_input_edit_hwnd()
        if !power_input_hwnd {
            MsgBox("未找到 CATIA 超级输入框。", "UCLC - CATIA 增强", "Iconx")
            return false
        }

        ControlSetText("c:Workshop Exposition", power_input_hwnd)
        instance := CATIAInstance.get_instance(power_input_hwnd)
        instance.safe_send_enter(power_input_hwnd)
        return true
    }

    static cat_auto_graph_tree_reorder() {
        GroupAdd "ReorderTree", "Graph tree reordering"
        GroupAdd "ReorderTree", "图形树重新排序"
        raw_lists_string := ""

        dialogbox_hwnd := WinWait("ahk_group ReorderTree", , 5)
        if dialogbox_hwnd == 0 {
            Exit
        }

        Listbox_items := ControlGetItems("ListBox1", dialogbox_hwnd)
        for item in Listbox_items {
            raw_lists_string .= item ","
        }

        sorted_lists_string := Sort(raw_lists_string, "D,")
        refrence_lists_array := StrSplit(SubStr(sorted_lists_string, 1, StrLen(sorted_lists_string) - 1), ',')

        listbox_classnn := "ListBox1"
        free_move_button := ControlGetHwnd("自由移动", dialogbox_hwnd)

        listbox_items := ControlGetItems(listbox_classnn, dialogbox_hwnd)

        loop listbox_items.Length {
            if (listbox_items[A_Index] == refrence_lists_array[A_Index]) {
                if (A_Index == listbox_items.Length) {
                    Logger.tooltip("已排序完成, 不用继续排序", 3000)
                    Sleep 1000
                    PostMessage(0x10, 0, , , dialogbox_hwnd)
                    Exit
                }
                continue
            }
            else {
                break
            }
        }

        try {
            refrence_item_index := 0
            for item in refrence_lists_array {
                refrence_item_index += 1
                ControlChooseString(refrence_lists_array[A_Index], listbox_classnn, dialogbox_hwnd)
                if (ControlGetIndex(listbox_classnn, dialogbox_hwnd) == A_Index) {
                    continue
                }
                SendMessage(0xF5, 0, 0, free_move_button, dialogbox_hwnd)
                ControlChooseIndex(A_Index, listbox_classnn, dialogbox_hwnd)

                while ControlChooseString(item, listbox_classnn, dialogbox_hwnd) != refrence_item_index {
                    Sleep 1
                }
            }
        }
        catch Error as e {
            Logger.info(Format("函数: {1} 执行失败`n错误信息: {2} on Line {3} `n 文件: {4}", e.What, e.Message, e.Line, e.File))
            Exit
        }

        Logger.tooltip("结构树排序完成", 2000)
    }

    static quick_manipulation(diraction) {
        GroupAdd "Manipulation", "操作参数"
        manipulation_hwnd := WinWait("ahk_group Manipulation", , 5)
        if manipulation_hwnd == 0
            Exit
        diract_button := ControlGetHwnd(diraction, manipulation_hwnd)
        SendMessage(0xF5, 0, 0, diract_button, manipulation_hwnd)
    }
}


class WinEventHook {
    static hook_ptr := 0
    static cb_ptr := 0

    static Start() {
        if (this.hook_ptr)
            return

        this.cb_ptr := CallbackCreate(ObjBindMethod(this, "OnWinEvent"), "F", 7)
        this.hook_ptr := DllCall("SetWinEventHook"
            , "UInt", 0x0003
            , "UInt", 0x0003
            , "Ptr", 0
            , "Ptr", this.cb_ptr
            , "UInt", 0
            , "UInt", 0
            , "UInt", 0
            , "Ptr")

        ; 脚本重载时如果已经在 CATIA 内部，系统不会触发焦点切换事件
        ; 因此挂载后主动检查一次当前的前台窗口，并模拟一次事件推送
        active_hwnd := WinExist("A")
        if (active_hwnd) {
            this.OnWinEvent(0, 3, active_hwnd, 0, 0, 0, 0)
        }
    }

    static Stop() {
        if (this.hook_ptr) {
            DllCall("UnhookWinEvent", "Ptr", this.hook_ptr)
            this.hook_ptr := 0
        }
        if (this.cb_ptr) {
            CallbackFree(this.cb_ptr)
            this.cb_ptr := 0
        }
    }

    static OnWinEvent(hHook, event, hwnd, idObject, idChild, dwEventThread, dwmsEventTime) {
        if (event != 3)
            return

        ; 焦点窗口切换瞬时自愈，杜绝跨窗口修饰键脱节
        KeyboardController.heal_sticky_state("WinEventHook")
        try {
            EventFlightRecorder.log("WIN_FOCUS", "Foreground changed: HWND=" . hwnd . " Title=" . SubStr(WinGetTitle(hwnd), 1, 30))
        }

        try {
            global CATIAWindow
            catia_window_class := CATIAWindow.identify_window(hwnd)

            if catia_window_class {
                exe_name := WinGetProcessName(hwnd)
                GroupAdd("GroupCATIA", "ahk_class " catia_window_class " ahk_exe " exe_name)
            }

            if (AppSettings.AutoIME_Enabled && WinActive("ahk_group group_autoime")) {
                IMEController.switch_ime(IMEController.ime_map["en"])
                SetTimer(ObjBindMethod(IMEController, "confirm_ime"), -5000)
            }
        }
        catch Error as err {
            Logger.info("WinEventHook: 处理前台切换事件失败")
        }
    }
}

; =========================================
; VectorSpaceMatcher & ImageCapture
; =========================================

class FeatureMatcher {
    static learned_vectors := []
    static json_path := ""

    static Init(storage_path) {
        this.json_path := storage_path
        this.load_knowledge()
    }

    static load_knowledge() {
        if !FileExist(this.json_path) {
            this.learned_vectors := []
            return
        }
        try {
            json_str := FileRead(this.json_path, "UTF-8")
            if (json_str != "") {
                raw_list := JSON.parse(json_str)
                this.learned_vectors := []
                ; 启动时直接预计算向量空间 (Pre-compute vectors at load time)
                for item in raw_list {
                    item["class_vec"] := this.get_ngrams(item["class_raw"])
                    item["title_vec"] := this.get_ngrams(item["title_raw"])
                    
                    ; 预计算分母 (Magnitude squared sum) 避免每次 predict 重复计算
                    sum_c := 0.0
                    for k, v in item["class_vec"]
                        sum_c += v ** 2
                    item["class_mag"] := Sqrt(sum_c)
                    
                    sum_t := 0.0
                    for k, v in item["title_vec"]
                        sum_t += v ** 2
                    item["title_mag"] := Sqrt(sum_t)
                    
                    this.learned_vectors.Push(item)
                }
            }
        } catch Error as e {
            Logger.info("解析向量知识库失败：" . e.Message)
            this.learned_vectors := []
        }
    }

    static save_knowledge() {
        try {
            ; 剔除预计算的复杂对象以保证 JSON 纯净
            export_list := []
            for item in this.learned_vectors {
                clean_item := Map(
                    "id", item["id"],
                    "label", item["label"],
                    "exe", item["exe"],
                    "class_raw", item["class_raw"],
                    "title_raw", item["title_raw"]
                )
                export_list.Push(clean_item)
            }
            json_str := JSON.stringify(export_list)
            
            SplitPath this.json_path, &name, &dir
            if !DirExist(dir) {
                DirCreate dir
            }

            file_obj := FileOpen(this.json_path, "w", "UTF-8")
            file_obj.Write(json_str)
            file_obj.Close()
        } catch Error as e {
            Logger.info("保存向量知识库失败：" . e.Message)
        }
    }

    static learn_sample(window_info, label) {
        ; 重复数据过滤
        for existing in this.learned_vectors {
            if (existing["class_raw"] = window_info.class && existing["title_raw"] = window_info.title) {
                if (existing["label"] != label) {
                    existing["label"] := label
                }
                return existing["id"]
            }
        }

        new_record := Map(
            "id", A_Now,
            "label", label,
            "exe", StrLower(window_info.exe),
            "class_raw", window_info.class,
            "title_raw", window_info.title
        )
        ; 手动预计算放入内存
        new_record["class_vec"] := this.get_ngrams(new_record["class_raw"])
        new_record["title_vec"] := this.get_ngrams(new_record["title_raw"])
        
        sum_c := 0.0
        for k, v in new_record["class_vec"]
            sum_c += v ** 2
        new_record["class_mag"] := Sqrt(sum_c)
        
        sum_t := 0.0
        for k, v in new_record["title_vec"]
            sum_t += v ** 2
        new_record["title_mag"] := Sqrt(sum_t)

        this.learned_vectors.Push(new_record)
        return new_record["id"]
    }

    static predict(window_info) {
        if (this.learned_vectors.Length == 0) {
            return {label: "Not_CATIA", score: 0}
        }

        exe := StrLower(window_info.exe)
        
        ; 目标窗口只计算一次向量
        target_class_vec := this.get_ngrams(window_info.class)
        target_title_vec := this.get_ngrams(window_info.title)
        
        target_class_mag := 0.0
        for k, v in target_class_vec
            target_class_mag += v ** 2
        target_class_mag := Sqrt(target_class_mag)
        
        target_title_mag := 0.0
        for k, v in target_title_vec
            target_title_mag += v ** 2
        target_title_mag := Sqrt(target_title_mag)

        best_score := 0.0
        best_label := "Not_CATIA"

        for base in this.learned_vectors {
            if (exe != base["exe"]) {
                continue
            }

            score_class := this.fast_cosine(base["class_vec"], base["class_mag"], target_class_vec, target_class_mag)
            score_title := this.fast_cosine(base["title_vec"], base["title_mag"], target_title_vec, target_title_mag)

            total_score := (score_class * 0.7) + (score_title * 0.3)

            if (total_score > best_score) {
                best_score := total_score
                best_label := base["label"]
            }
        }

        if (best_score > 0.60) {
            return {label: best_label, score: best_score}
        }
        
        return {label: "Not_CATIA", score: best_score}
    }

    static get_ngrams(text, n:=3) {
        grams := Map()
        len := StrLen(text)
        if (len < n) {
            grams[text] := 1
            return grams
        }
        
        Loop (len - n + 1) {
            frag := SubStr(text, A_Index, n)
            if (grams.Has(frag)) {
                grams[frag] += 1
            } else {
                grams[frag] := 1
            }
        }
        return grams
    }

    static fast_cosine(vec1, mag1, vec2, mag2) {
        if (mag1 == 0 or mag2 == 0) {
            return 0.0
        }
        
        numerator := 0.0
        for k, v1 in vec1 {
            if (vec2.Has(k)) {
                numerator += v1 * vec2[k]
            }
        }
        return numerator / (mag1 * mag2)
    }
}

