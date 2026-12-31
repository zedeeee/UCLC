#Requires AutoHotkey v2.0

#Include "JSON.ahk"
#Include "UCLC_System.ahk"

;-==== [ 状态管理模块: StateManager (内存缓存 + CoreBridge) ] ====-
class StateManager {
    static _data := Map()
    static _initialized := false
    static _core_bridge := ""

    static AttachCoreBridge(bridge := "") {
        this._core_bridge := IsObject(bridge) ? bridge : ""
    }

    static DetachCoreBridge() {
        this._core_bridge := ""
    }

    static HasCoreBridge() {
        return IsObject(this._core_bridge)
    }

    static _HasLiveCoreBridge() {
        if !IsObject(this._core_bridge)
            return false
        if !HasMethod(this._core_bridge, "IsAvailable")
            return false
        try {
            return this._core_bridge.IsAvailable() ? true : false
        } catch Error as e {
            return false
        }
    }

    static Init() {
        if (Type(this._data) != "Map")
            this._data := Map()
        this._initialized := true
    }

    static Get(key, defaultVal := "") {
        k := String(key)
        if this._HasLiveCoreBridge() && HasMethod(this._core_bridge, "GetUpdaterState") {
            try {
                res := this._core_bridge.GetUpdaterState(k, defaultVal)
                if IsObject(res) && HasProp(res, "ok") && res.ok && !(HasProp(res, "fallback") && res.fallback) {
                    val := HasProp(res, "value") ? res.value : defaultVal
                    if (String(val) == "") {
                        if this._data.Has(k)
                            this._data.Delete(k)
                    } else {
                        this._data[k] := val
                    }
                    return (String(val) != "") ? val : defaultVal
                }
            } catch Error as e {
                ; keep in-memory cache fallback
            }
        }
        return (this._data.Has(k) && String(this._data[k]) != "") ? this._data[k] : defaultVal
    }

    static Set(key, value := "") {
        k := String(key)
        v := String(value)
        if (v == "") {
            if this._data.Has(k)
                this._data.Delete(k)
        } else {
            this._data[k] := v
        }
        if this._HasLiveCoreBridge() && HasMethod(this._core_bridge, "SetUpdaterState") {
            try {
                res := this._core_bridge.SetUpdaterState(k, v)
                if IsObject(res) && HasProp(res, "ok") && res.ok && !(HasProp(res, "fallback") && res.fallback)
                    return true
            } catch Error as e {
                ; keep in-memory value, never touch disk
            }
        }
        return true
    }
}

;-==== [ 原模块: AppSettings.ahk ] ====-
class AppSettings {
    static DefaultConfigDir := A_AppData "\UCLC"
    static ConfigDir := ""
    static ConfigFile := ""
    static CommandsFile := ""
    static config_json_path := ""
    static commands_json_path := ""

    static config_obj := Map()
    static commands_obj := Map()
    static alias_obj := Map()
    static hotkey_obj := Map()
    static _pending_flushes := Map()
    static _core_bridge := ""

    static DEBUG_I := ""
    static workbench_list := Map()
    static current_workbench := ""
    static Everything_Enabled := 0
    static AutoIME_Enabled := 1
    static WinWheel_Enabled := true
    static _BUILD_VERSION := "" ; @CI_INJECT_VERSION
    static Version := ""
    static IsDev := true

    static AttachCoreBridge(bridge := "") {
        this._core_bridge := IsObject(bridge) ? bridge : ""
    }

    static DetachCoreBridge() {
        this._core_bridge := ""
    }

    static HasCoreBridge() {
        return IsObject(this._core_bridge)
    }

    static _CoreBridgeReady() {
        if !IsObject(this._core_bridge)
            return false
        if !HasMethod(this._core_bridge, "IsAvailable")
            return false
        try {
            return this._core_bridge.IsAvailable() ? true : false
        } catch Error as e {
            return false
        }
    }

    static _HydrateConfigFromCore(core_data) {
        out := Map()
        if !IsObject(core_data) || Type(core_data) != "Map"
            return out
        effective := (core_data.Has("effective") && Type(core_data["effective"]) == "Map")
            ? core_data["effective"] : Map()
        local_map := (core_data.Has("local") && Type(core_data["local"]) == "Map")
            ? core_data["local"] : Map()

        for sec, val in effective {
            if (sec == "schema_version" || sec == "general" || sec == "user_conf")
                continue
            out[sec] := this._DeepClone(val)
        }

        ; canonical general -> 通用
        general := Map()
        if effective.Has("general") && Type(effective["general"]) == "Map" {
            for k, v in effective["general"] {
                key := String(k)
                if (key == "startup" || key == "desktop_shortcut")
                    continue
                if (key == "debug")
                    general["DEBUG"] := this.ToBoolInt(v, 0)
                else if (key == "empty_space_mode")
                    general["EmptySpaceMode"] := this._DeepClone(v)
                else if (key == "anti_sticky_delay")
                    general["AntiStickyDelay"] := this._DeepClone(v)
                else if (key == "enter_mode")
                    general["EnterMode"] := this._DeepClone(v)
                else
                    general[key] := this._DeepClone(v)
            }
        }
        if !general.Has("DEBUG")
            general["DEBUG"] := 0
        out["通用"] := general

        ; canonical user_conf -> UserConf
        user_conf := Map()
        commands_file := "commands.json"
        if effective.Has("user_conf") && Type(effective["user_conf"]) == "Map" {
            uc := effective["user_conf"]
            if (uc.Has("commands_file") && Trim(String(uc["commands_file"])) != "")
                commands_file := Trim(String(uc["commands_file"]))
            for k, v in uc {
                key := String(k)
                if (key == "commands_file" || key == "config_dir")
                    continue
                user_conf[key] := this._DeepClone(v)
            }
        }
        user_conf["命令配置"] := commands_file
        config_dir := local_map.Has("config_dir") ? Trim(String(local_map["config_dir"])) : ""
        if (config_dir == "" && effective.Has("user_conf") && Type(effective["user_conf"]) == "Map" && effective["user_conf"].Has("config_dir"))
            config_dir := Trim(String(effective["user_conf"]["config_dir"]))
        user_conf["配置目录"] := config_dir
        out["UserConf"] := user_conf

        ; local overlay fields
        if (!out.Has("General") || Type(out["General"]) != "Map")
            out["General"] := Map()
        if (local_map.Has("startup"))
            out["General"]["Startup"] := this.ToBoolInt(local_map["startup"], 0)
        if (local_map.Has("desktop_shortcut"))
            out["General"]["DesktopShortcut"] := this.ToBoolInt(local_map["desktop_shortcut"], 0)

        if (local_map.Has("everything_path")) {
            if (!out.Has("Everything") || Type(out["Everything"]) != "Map")
                out["Everything"] := Map()
            out["Everything"]["Path"] := String(local_map["everything_path"])
        }
        if (local_map.Has("b27_graphic_dir")) {
            if (!out.Has("EdgeAdvisor") || Type(out["EdgeAdvisor"]) != "Map")
                out["EdgeAdvisor"] := Map()
            out["EdgeAdvisor"]["b27_graphic_dir"] := String(local_map["b27_graphic_dir"])
        }
        return out
    }

    static __New() {
        this._InitVersionInfo()
        this._ApplyEdgeAdvisorNorm(this.GetDefaultEdgeAdvisorConfig())
    }

    static _InitVersionInfo() {
        buildVer := Trim(String(this._BUILD_VERSION), " `t`r`n")
        if (buildVer != "") {
            this.Version := buildVer
            this.IsDev := !RegExMatch(buildVer, "^v?\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$")
            return
        }
        this.IsDev := true
        this.Version := this._ResolveDevVersion()
    }

    static _ResolveGitPath(baseDir, rawPath) {
        p := StrReplace(Trim(String(rawPath), " `t`r`n"), "/", "\")
        if (p == "")
            return ""

        if (RegExMatch(p, "^(?:[A-Za-z]:\\|\\\\)")) {
            full := p
        } else if (SubStr(p, 1, 1) == "\") {
            if (RegExMatch(baseDir, "^([A-Za-z]:)", &drv))
                full := drv[1] . p
            else
                full := RTrim(baseDir, "\/") . p
        } else {
            full := RTrim(StrReplace(baseDir, "/", "\"), "\") . "\" . p
        }

        if (RegExMatch(full, "^([A-Za-z]:\\)(.*)$", &mRoot)) {
            prefix := mRoot[1]
            rest := mRoot[2]
        } else if (RegExMatch(full, "^(\\\\[^\\]+\\[^\\]+\\?)(.*)$", &mUnc)) {
            prefix := RTrim(mUnc[1], "\") . "\"
            rest := mUnc[2]
        } else {
            return RTrim(full, "\")
        }

        parts := []
        for seg in StrSplit(rest, "\") {
            if (seg == "" || seg == ".")
                continue
            if (seg == "..") {
                if (parts.Length > 0)
                    parts.Pop()
                continue
            }
            parts.Push(seg)
        }

        if (parts.Length == 0)
            return prefix

        joined := ""
        for idx, seg in parts
            joined .= (idx > 1 ? "\" : "") . seg
        return prefix . joined
    }

    static _ResolveDevVersion(baseDir := "") {
        try {
            rootDir := (baseDir != "") ? baseDir : A_ScriptDir
            rootDir := StrReplace(Trim(String(rootDir), " `t`r`n"), "/", "\")
            if (rootDir == "")
                return "dev-src"

            gitMeta := this._ResolveGitPath(rootDir, ".git")
            if (gitMeta == "" || !FileExist(gitMeta))
                return "dev-src"

            gitDir := ""
            if (DirExist(gitMeta)) {
                gitDir := gitMeta
            } else {
                metaText := StrReplace(StrReplace(FileRead(gitMeta, "UTF-8"), "`r`n", "`n"), "`r", "`n")
                if (RegExMatch(metaText, "im)^gitdir:\s*([^\n]+)$", &mGitDir))
                    gitDir := this._ResolveGitPath(rootDir, mGitDir[1])
            }
            if (gitDir == "" || !DirExist(gitDir))
                return "dev-src"

            commonDir := gitDir
            commonDirFile := this._ResolveGitPath(gitDir, "commondir")
            if (commonDirFile != "" && FileExist(commonDirFile) && !DirExist(commonDirFile)) {
                commonRaw := Trim(StrReplace(StrReplace(FileRead(commonDirFile, "UTF-8"), "`r`n", "`n"), "`r", "`n"), " `t`n")
                if (commonRaw != "") {
                    resolvedCommon := this._ResolveGitPath(gitDir, commonRaw)
                    if (resolvedCommon != "" && DirExist(resolvedCommon))
                        commonDir := resolvedCommon
                }
            }

            headPath := this._ResolveGitPath(gitDir, "HEAD")
            if (headPath == "" || !FileExist(headPath) || DirExist(headPath))
                return "dev-src"

            headText := Trim(StrReplace(StrReplace(FileRead(headPath, "UTF-8"), "`r`n", "`n"), "`r", "`n"), " `t`n")
            if (nlPos := InStr(headText, "`n"))
                headText := Trim(SubStr(headText, 1, nlPos - 1), " `t")
            if (headText == "")
                return "dev-src"

            branch := ""
            sha := ""
            if (RegExMatch(headText, "^ref:\s*(.+)$", &mHead)) {
                refName := Trim(mHead[1], " `t`n")
                if (refName == "")
                    return "dev-src"
                branch := RegExReplace(refName, "^refs/heads/", "")

                refPath := this._ResolveGitPath(commonDir, StrReplace(refName, "/", "\"))
                if (refPath != "" && FileExist(refPath) && !DirExist(refPath)) {
                    refVal := Trim(StrReplace(StrReplace(FileRead(refPath, "UTF-8"), "`r`n", "`n"), "`r", "`n"), " `t`n")
                    if (RegExMatch(refVal, "^([0-9a-fA-F]{7,40})$", &mSha))
                        sha := mSha[1]
                }

                if (sha == "") {
                    packedPath := this._ResolveGitPath(commonDir, "packed-refs")
                    if (packedPath != "" && FileExist(packedPath) && !DirExist(packedPath)) {
                        packedText := FileRead(packedPath, "UTF-8")
                        loop parse, packedText, "`n", "`r" {
                            line := Trim(A_LoopField, " `t")
                            if (line == "")
                                continue
                            firstCh := SubStr(line, 1, 1)
                            if (firstCh == "#" || firstCh == "^")
                                continue
                            if (RegExMatch(line, "^([0-9a-fA-F]{7,40})\s+(.+)$", &mPack)) {
                                if (Trim(mPack[2], " `t") == refName) {
                                    sha := mPack[1]
                                    break
                                }
                            }
                        }
                    }
                }
            } else if (RegExMatch(headText, "^([0-9a-fA-F]{7,40})$", &mDetached)) {
                sha := mDetached[1]
            } else {
                return "dev-src"
            }

            shortSha := (sha != "") ? StrLower(SubStr(sha, 1, 7)) : ""

            if (branch != "") {
                dispBranch := RegExReplace(Trim(branch, " `t`r`n"), "[\x00-\x1f\x7f\s]+", "-")
                if (dispBranch != "") {
                    if (StrLen(dispBranch) > 18 && InStr(dispBranch, "/")) {
                        segs := StrSplit(dispBranch, "/")
                        lastSeg := segs[segs.Length]
                        if (lastSeg != "")
                            dispBranch := lastSeg
                    }
                    if (StrLen(dispBranch) > 18)
                        dispBranch := SubStr(dispBranch, 1, 18)
                    return shortSha != "" ? ("dev/" . dispBranch . "@" . shortSha) : ("dev/" . dispBranch)
                }
            }

            return shortSha != "" ? ("dev@" . shortSha) : "dev-src"
        } catch {
            return "dev-src"
        }
    }
    static Everything_Path := ""
    static Everything_Hotkey := ""

    static Volume_Enabled := 0
    static Calc_Enabled := 0
    static Calc_Hotkey := ""

    static CATIA_Engine_Mode := "legacy" ; "legacy" | "com_standard" | "com_bifrost"
    static CATIA_Use_COM := 0
    static CATIA_COM_Workbench := 1
    static CATIA_Bifrost_Module := ""
    static CATIA_Bifrost_Symbol := ""

    static HUD_Enabled := 1
    static HUD_FontSize := 12
    static HUD_InputTransparency := 127
    static HUD_ListTransparency := 242
    static HUD_HoverTransparency := 0
    static HUD_TextHint := 5
    static HUD_DockMode := "cursor" ; "cursor" | "bottom"
    static HUD_BottomInputTransparency := 90
    static HUD_BottomListTransparency := 200
    static HUD_BottomHoverTransparency := 10
    static hud_index := []

    static Actions_States := Map()
    static Actions_Disabled := []
    static EdgeAdvisor_Scope := ""
    static EdgeAdvisor_AngleTolDeg := 0
    static EdgeAdvisor_LenTolMm := 0
    static EdgeAdvisor_SharpAngleTolDeg := 0
    static EdgeAdvisor_StrictDirTolDeg := 0
    static EdgeAdvisor_StrictLenTolMm := 0
    static EdgeAdvisor_KeepUnknownSharp := 0
    static EdgeAdvisor_AllowDialogMode := 0
    static EdgeAdvisor_DebounceMs := 0
    static EdgeAdvisor_PollMs := 0
    static EdgeAdvisor_MaxEdges := 0
    static EdgeAdvisor_MaxMs := 0
    static EdgeAdvisor_B27GraphicDir := ""

    static GetEdgeAdvisorLimits() {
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

    static ToBoolInt(val, fallback := 0) {
        t := Type(val)
        if (t == "Integer")
            return val != 0 ? 1 : 0
        if (t == "Float")
            return val != 0 ? 1 : 0
        if (t == "String") {
            s := Trim(val, " `t`r`n")
            if (s == "")
                return fallback ? 1 : 0
            low := StrLower(s)
            if (low == "true" || low == "yes" || low == "on")
                return 1
            if (low == "false" || low == "no" || low == "off")
                return 0
            if IsNumber(s)
                return Number(s) != 0 ? 1 : 0
            return fallback ? 1 : 0
        }
        return fallback ? 1 : 0
    }

    static NormalizeDirPath(dir_path) {
        s := Trim(String(dir_path), " `t`r`n")
        if (s == "")
            return ""
        s := StrReplace(s, "/", "\")
        try {
            capacity := 32768
            buf := Buffer(capacity * 2, 0)
            len := DllCall("GetFullPathNameW", "Str", s, "UInt", capacity, "Ptr", buf.Ptr, "Ptr", 0, "UInt")
            if (len > 0 && len < capacity) {
                full := StrGet(buf.Ptr, len, "UTF-16")
                if (full != "")
                    s := StrReplace(full, "/", "\")
            }
        } catch Error as err {
            ; GetFullPathNameW unavailable: keep normalized input path
        }
        while (StrLen(s) > 3 && SubStr(s, -1) == "\")
            s := SubStr(s, 1, StrLen(s) - 1)
        return s
    }

    static PathsEqual(p1, p2) {
        return StrCompare(this.NormalizeDirPath(p1), this.NormalizeDirPath(p2), false) == 0
    }

    static IsUsingCustomConfigDir() {
        return this.ConfigDir != "" && !this.PathsEqual(this.ConfigDir, this.DefaultConfigDir)
    }

    static _DeepClone(val) {
        t := Type(val)
        if (t == "Map") {
            out := Map()
            for k, v in val
                out[k] := this._DeepClone(v)
            return out
        }
        if (t == "Array") {
            out := []
            for _, v in val
                out.Push(this._DeepClone(v))
            return out
        }
        if (t == "Object") {
            out := {}
            for k, v in val.OwnProps()
                out.%k% := this._DeepClone(v)
            return out
        }
        return val
    }

    static _ExtractLocalConfig(cfg) {
        local_cfg := Map()
        if (Type(cfg) != "Map")
            return local_cfg
        if (cfg.Has("UserConf") && Type(cfg["UserConf"]) == "Map" && cfg["UserConf"].Has("配置目录"))
            local_cfg["UserConf"] := Map("配置目录", this._DeepClone(cfg["UserConf"]["配置目录"]))
        if (cfg.Has("General") && Type(cfg["General"]) == "Map") {
            gen_local := Map()
            if cfg["General"].Has("Startup")
                gen_local["Startup"] := this._DeepClone(cfg["General"]["Startup"])
            if cfg["General"].Has("DesktopShortcut")
                gen_local["DesktopShortcut"] := this._DeepClone(cfg["General"]["DesktopShortcut"])
            if (gen_local.Count > 0)
                local_cfg["General"] := gen_local
        }
        if (cfg.Has("Everything") && Type(cfg["Everything"]) == "Map" && cfg["Everything"].Has("Path"))
            local_cfg["Everything"] := Map("Path", this._DeepClone(cfg["Everything"]["Path"]))
        if (cfg.Has("EdgeAdvisor") && Type(cfg["EdgeAdvisor"]) == "Map" && cfg["EdgeAdvisor"].Has("b27_graphic_dir"))
            local_cfg["EdgeAdvisor"] := Map("b27_graphic_dir", this._DeepClone(cfg["EdgeAdvisor"]["b27_graphic_dir"]))
        return local_cfg
    }

    static _ExtractSyncConfig(cfg) {
        sync := Map()
        if (Type(cfg) != "Map")
            return sync
        local_keys := Map(
            "UserConf", ["配置目录"],
            "General", ["Startup", "DesktopShortcut"],
            "Everything", ["Path"],
            "EdgeAdvisor", ["b27_graphic_dir"]
        )
        for section, val in cfg {
            if (Type(val) != "Map" || !local_keys.Has(section)) {
                sync[section] := this._DeepClone(val)
                continue
            }
            skip := Map()
            for k in local_keys[section]
                skip[k] := true
            copy := Map()
            for k, v in val {
                if (!skip.Has(k))
                    copy[k] := this._DeepClone(v)
            }
            if (copy.Count > 0)
                sync[section] := copy
        }
        return sync
    }

    static _MergeConfigLayers(sync_cfg, local_cfg) {
        result := this._ExtractSyncConfig(sync_cfg)
        local_layer := this._ExtractLocalConfig(local_cfg)
        for section, local_section in local_layer {
            if (result.Has(section) && Type(result[section]) == "Map" && Type(local_section) == "Map") {
                target := result[section]
                for k, v in local_section
                    target[k] := this._DeepClone(v)
                result[section] := target
            } else {
                result[section] := this._DeepClone(local_section)
            }
        }
        return result
    }

    static _CreateDefaultConfig() {
        return Map(
            "通用", Map("DEBUG", 0),
            "UserConf", Map("命令配置", "commands.json", "配置目录", ""),
            "Everything", Map("Enabled", 0, "Path", "", "Hotkey", ""),
            "AutoIME", Map(
                "AUTOCAD", "ACAD.exe",
                "CATIA", "CNEXT.exe"
            ),
            "General", Map("Startup", 0, "DesktopShortcut", 0),
            "Updater", Map("Enabled", 1, "Channel", "Release")
        )
    }

    static _IsCorruptResetResult(val) {
        return IsObject(val) && Type(val) == "Object" && val.HasOwnProp("__corrupt_reset") && val.__corrupt_reset
    }

    static _ValidateJsonSyntax(text) {
        s := String(text)
        len := StrLen(s)
        pos := 1
        quote := Chr(34)
        bslash := Chr(92)

        if (len > 0 && Ord(SubStr(s, 1, 1)) == 0xFEFF)
            pos := 2

        is_digit(ch) {
            return InStr("0123456789", ch) > 0
        }

        skip_ws() {
            while (pos <= len) {
                ch := SubStr(s, pos, 1)
                if (ch == " " || ch == "`t" || ch == "`r" || ch == "`n")
                    pos += 1
                else
                    break
            }
        }

        parse_string() {
            pos += 1
            while (pos <= len) {
                ch := SubStr(s, pos, 1)
                if (ch == quote) {
                    pos += 1
                    return
                }
                if (ch == bslash) {
                    pos += 1
                    if (pos > len)
                        throw Error("JSON 语法错误，位置 " pos)
                    esc := SubStr(s, pos, 1)
                    if (esc == quote || esc == bslash || esc == "/" || esc == "b" || esc == "f" || esc == "n" || esc == "r" || esc == "t") {
                        pos += 1
                        continue
                    }
                    if (esc == "u") {
                        if (pos + 4 > len)
                            throw Error("JSON 语法错误，位置 " pos)
                        Loop 4 {
                            hch := SubStr(s, pos + A_Index, 1)
                            if (InStr("0123456789abcdefABCDEF", hch) == 0)
                                throw Error("JSON 语法错误，位置 " (pos + A_Index))
                        }
                        pos += 5
                        continue
                    }
                    throw Error("JSON 语法错误，位置 " pos)
                }
                if (Ord(ch) < 0x20)
                    throw Error("JSON 语法错误，位置 " pos)
                pos += 1
            }
            throw Error("JSON 语法错误，位置 " pos)
        }

        parse_number() {
            if (pos <= len && SubStr(s, pos, 1) == "-")
                pos += 1
            if (pos > len)
                throw Error("JSON 语法错误，位置 " pos)
            ch := SubStr(s, pos, 1)
            if (ch == "0") {
                pos += 1
            } else if (is_digit(ch)) {
                pos += 1
                while (pos <= len && is_digit(SubStr(s, pos, 1)))
                    pos += 1
            } else {
                throw Error("JSON 语法错误，位置 " pos)
            }
            if (pos <= len && SubStr(s, pos, 1) == ".") {
                pos += 1
                if (pos > len || !is_digit(SubStr(s, pos, 1)))
                    throw Error("JSON 语法错误，位置 " pos)
                while (pos <= len && is_digit(SubStr(s, pos, 1)))
                    pos += 1
            }
            if (pos <= len) {
                e := SubStr(s, pos, 1)
                if (e == "e" || e == "E") {
                    pos += 1
                    if (pos <= len) {
                        sign := SubStr(s, pos, 1)
                        if (sign == "+" || sign == "-")
                            pos += 1
                    }
                    if (pos > len || !is_digit(SubStr(s, pos, 1)))
                        throw Error("JSON 语法错误，位置 " pos)
                    while (pos <= len && is_digit(SubStr(s, pos, 1)))
                        pos += 1
                }
            }
        }

        parse_literal(word) {
            wlen := StrLen(word)
            if (pos + wlen - 1 > len || SubStr(s, pos, wlen) !== word)
                throw Error("JSON 语法错误，位置 " pos)
            pos += wlen
        }

        parse_object() {
            pos += 1
            skip_ws()
            if (pos <= len && SubStr(s, pos, 1) == "}") {
                pos += 1
                return
            }
            loop {
                skip_ws()
                if (pos > len || SubStr(s, pos, 1) != quote)
                    throw Error("JSON 语法错误，位置 " pos)
                parse_string()
                skip_ws()
                if (pos > len || SubStr(s, pos, 1) != ":")
                    throw Error("JSON 语法错误，位置 " pos)
                pos += 1
                skip_ws()
                parse_value()
                skip_ws()
                if (pos > len)
                    throw Error("JSON 语法错误，位置 " pos)
                ch := SubStr(s, pos, 1)
                if (ch == "}") {
                    pos += 1
                    return
                }
                if (ch != ",")
                    throw Error("JSON 语法错误，位置 " pos)
                pos += 1
            }
        }

        parse_array() {
            pos += 1
            skip_ws()
            if (pos <= len && SubStr(s, pos, 1) == "]") {
                pos += 1
                return
            }
            loop {
                skip_ws()
                parse_value()
                skip_ws()
                if (pos > len)
                    throw Error("JSON 语法错误，位置 " pos)
                ch := SubStr(s, pos, 1)
                if (ch == "]") {
                    pos += 1
                    return
                }
                if (ch != ",")
                    throw Error("JSON 语法错误，位置 " pos)
                pos += 1
            }
        }

        parse_value() {
            skip_ws()
            if (pos > len)
                throw Error("JSON 语法错误，位置 " pos)
            ch := SubStr(s, pos, 1)
            if (ch == "{") {
                parse_object()
            } else if (ch == "[") {
                parse_array()
            } else if (ch == quote) {
                parse_string()
            } else if (ch == "t") {
                parse_literal("true")
            } else if (ch == "f") {
                parse_literal("false")
            } else if (ch == "n") {
                parse_literal("null")
            } else if (ch == "-" || is_digit(ch)) {
                parse_number()
            } else {
                throw Error("JSON 语法错误，位置 " pos)
            }
        }

        skip_ws()
        parse_value()
        skip_ws()
        if (pos <= len)
            throw Error("JSON 语法错误，位置 " pos)
        return true
    }

    static _LoadJsonFileStrict(filepath, label, allow_prompt := true, expected_type := "Map") {
        try {
            if (!FileExist(filepath))
                throw Error("文件不存在")
            text := FileRead(filepath, "UTF-8")
            if (Trim(text) == "")
                throw Error("文件内容为空")
            this._ValidateJsonSyntax(text)
            parsed := JSON.parse(text)
            actual_type := Type(parsed)
            if (expected_type == "Array") {
                if (actual_type != "Array")
                    throw Error("顶层类型应为 Array，实际为 " actual_type)
            } else {
                if (actual_type != "Map")
                    throw Error("顶层类型应为 Map，实际为 " actual_type)
            }
            return parsed
        } catch Error as err {
            err_msg := err.Message
            if (!allow_prompt)
                throw Error("解析 " label " 失败 (" filepath "): " err_msg)
            backup_path := filepath ".corrupt." FormatTime(A_Now, "yyyyMMddHHmmss")
            prompt := label " 配置文件已损坏，无法解析：`n" filepath "`n`n错误信息：" err_msg "`n`n是否将损坏文件备份为：`n" backup_path "`n并重置为默认配置？`n`n选择“是”备份并重置；选择“否”退出程序。"
            res := MsgBox(prompt, "UCLC - 配置文件损坏", "YesNo Icon!")
            if (res == "Yes") {
                if FileExist(filepath) {
                    try {
                        FileCopy(filepath, backup_path, true)
                    } catch Error as bak_err {
                        MsgBox("备份损坏文件失败：" bak_err.Message "`n`n为避免覆盖原始文件，程序将退出。", "UCLC - 配置文件损坏", "Iconx")
                        ExitApp
                    }
                }
                return {__corrupt_reset: true, filepath: filepath, backup_path: backup_path}
            }
            ExitApp
        }
    }

    static _MakeCommandDedupeKey(cmd) {
        if (!IsObject(cmd))
            return "||"
        command := ""
        callback := ""
        args_val := ""
        if (cmd is Map) {
            if cmd.Has("command")
                command := cmd["command"]
            if cmd.Has("callback")
                callback := cmd["callback"]
            if cmd.Has("args")
                args_val := cmd["args"]
        } else {
            if cmd.HasOwnProp("command")
                command := cmd.command
            if cmd.HasOwnProp("callback")
                callback := cmd.callback
            if cmd.HasOwnProp("args")
                args_val := cmd.args
        }
        args_key := ""
        if (Type(args_val) == "Array") {
            if (args_val.Length > 0)
                args_key := JSON.stringify(args_val)
        } else if IsObject(args_val) {
            args_key := JSON.stringify(args_val)
        } else if (args_val != "") {
            args_key := String(args_val)
        }
        return Trim(String(command)) . "|" . args_key . "|" . Trim(String(callback))
    }

    static MigrateLegacyChineseWorkbenches(cmd_obj) {
        new_obj := Map()
        migrated := false
        merged_count := 0
        if (Type(cmd_obj) != "Map")
            return {obj: new_obj, migrated: false, merged_count: 0}
        for k, v in cmd_obj {
            if (k == "_comment") {
                new_obj[k] := v
                continue
            }
            id := this.GetWbIdByUI(k)
            if (id != k)
                migrated := true
            if (new_obj.Has(id) && Type(new_obj[id]) == "Array" && Type(v) == "Array") {
                target := new_obj[id]
                if (id == k) {
                    ; 目标 ID 原生数组优先，先前由中文键迁入的命令随后去重追加
                    merged := []
                    for existing in v
                        merged.Push(existing)
                    existing_keys := Map()
                    for existing in merged
                        existing_keys[this._MakeCommandDedupeKey(existing)] := true
                    for old_cmd in target {
                        dk := this._MakeCommandDedupeKey(old_cmd)
                        if (!existing_keys.Has(dk)) {
                            merged.Push(old_cmd)
                            existing_keys[dk] := true
                            merged_count += 1
                        }
                    }
                    new_obj[id] := merged
                } else {
                    existing_keys := Map()
                    for existing in target
                        existing_keys[this._MakeCommandDedupeKey(existing)] := true
                    for cmd in v {
                        dk := this._MakeCommandDedupeKey(cmd)
                        if (!existing_keys.Has(dk)) {
                            target.Push(cmd)
                            existing_keys[dk] := true
                            merged_count += 1
                        }
                    }
                    new_obj[id] := target
                }
            } else {
                new_obj[id] := v
            }
        }
        return {obj: new_obj, migrated: migrated, merged_count: merged_count}
    }

    static RebuildCommandIndexes() {
        this.alias_obj := Map()
        this.hotkey_obj := Map()
        this.workbench_list := Map()
        if (Type(this.commands_obj) == "Map") {
            for wb, cmdArray in this.commands_obj {
                if (wb == "_comment" || Type(cmdArray) != "Array")
                    continue
                this.alias_obj[wb] := Map()
                this.hotkey_obj[wb] := Map()
                this.workbench_list[wb] := ""
                for cmd in cmdArray {
                    if !IsObject(cmd)
                        continue
                    aliases := []
                    hotkeys := []
                    if (cmd is Map) {
                        if (cmd.Has("aliases") && Type(cmd["aliases"]) == "Array")
                            aliases := cmd["aliases"]
                        if (cmd.Has("hotkeys") && Type(cmd["hotkeys"]) == "Array")
                            hotkeys := cmd["hotkeys"]
                    } else {
                        if (cmd.HasOwnProp("aliases") && Type(cmd.aliases) == "Array")
                            aliases := cmd.aliases
                        if (cmd.HasOwnProp("hotkeys") && Type(cmd.hotkeys) == "Array")
                            hotkeys := cmd.hotkeys
                    }
                    for alias in aliases
                        this.alias_obj[wb][alias] := cmd
                    for hotkey in hotkeys
                        this.hotkey_obj[wb][hotkey] := cmd
                }
            }
        }
        this.BuildHudIndex()
    }

    static MigrateLegacyVectorNodes() {
        if (Type(this.config_obj) != "Map")
            this.config_obj := Map()
        legacy_path := this.DefaultConfigDir "\vector_nodes.json"
        if (!FileExist(legacy_path) || this.config_obj.Has("WindowRules"))
            return false
        raw_list := ""
        try {
            raw_list := this._LoadJsonFileStrict(legacy_path, "vector_nodes.json", false, "Array")
        } catch Error as err {
            Logger.info("迁移旧版 vector_nodes.json 失败，保留原文件: " . err.Message)
            return false
        }
        sanitized := []
        for item in raw_list {
            if !IsObject(item)
                continue
            rec := Map()
            for field in ["id", "label", "exe", "class_raw", "title_raw"] {
                val := ""
                if (item is Map) {
                    if item.Has(field)
                        val := item[field]
                } else if item.HasOwnProp(field) {
                    val := item.%field%
                }
                rec[field] := val
            }
            sanitized.Push(rec)
        }
        this.config_obj["WindowRules"] := sanitized
        this.FlushConfig()
        bak_path := legacy_path ".bak"
        try {
            FileMove(legacy_path, bak_path, 1)
        } catch Error as err {
            Logger.info("重命名旧版 vector_nodes.json 失败: " . err.Message)
        }
        return true
    }

    static GetDefaultEdgeAdvisorConfig() {
        lim := this.GetEdgeAdvisorLimits()
        return {
            scope: "body",
            angle_tol_deg: lim["angle_tol_deg"]["default"],
            len_tol_mm: lim["len_tol_mm"]["default"],
            sharp_angle_tol_deg: lim["sharp_angle_tol_deg"]["default"],
            strict_dir_tol_deg: lim["strict_dir_tol_deg"]["default"],
            strict_len_tol_mm: lim["strict_len_tol_mm"]["default"],
            keep_unknown_sharp: true,
            allow_dialog_mode: false,
            debounce_ms: lim["debounce_ms"]["default"],
            poll_ms: lim["poll_ms"]["default"],
            max_edges: lim["max_edges"]["default"],
            max_ms: lim["max_ms"]["default"],
            b27_graphic_dir: ""
        }
    }

    static _ClampFloat(val, lo, hi, fallback) {
        s := Trim(String(val))
        if (s == "" || !IsNumber(s))
            return fallback
        n := Number(s)
        if (n < lo)
            return lo
        if (n > hi)
            return hi
        return n
    }

    static _ClampInt(val, lo, hi, fallback) {
        s := Trim(String(val))
        if (s == "" || !IsNumber(s))
            return fallback
        n := Integer(Round(Number(s)))
        if (n < lo)
            return lo
        if (n > hi)
            return hi
        return n
    }

    static NormalizeEdgeAdvisorConfig(raw) {
        d := this.GetDefaultEdgeAdvisorConfig()
        lim := this.GetEdgeAdvisorLimits()
        getv := (k, fb) => (Type(raw) == "Map" ? (raw.Has(k) ? raw[k] : fb) : (IsObject(raw) && HasProp(raw, k) ? raw.%k% : fb))
        scope := "body"
        keep_unknown := this.ToBoolInt(getv("keep_unknown_sharp", d.keep_unknown_sharp), 1) ? true : false
        allow_dlg := this.ToBoolInt(getv("allow_dialog_mode", d.allow_dialog_mode), 0) ? true : false
        len_lim := lim["len_tol_mm"]
        len_raw := Trim(String(getv("len_tol_mm", len_lim["default"])))
        len_tol := len_lim["default"]
        if (len_raw != "" && IsNumber(len_raw)) {
            len_n := Number(len_raw)
            if (len_n < 0)
                len_tol := len_lim["min"]
            else if (len_n > len_lim["max"])
                len_tol := len_lim["max"]
            else
                len_tol := len_n
        }
        b27_dir := Trim(String(getv("b27_graphic_dir", d.b27_graphic_dir)))
        return {
            scope: scope,
            angle_tol_deg: this._ClampFloat(getv("angle_tol_deg", lim["angle_tol_deg"]["default"]), lim["angle_tol_deg"]["min"], lim["angle_tol_deg"]["max"], lim["angle_tol_deg"]["default"]),
            len_tol_mm: len_tol,
            sharp_angle_tol_deg: this._ClampFloat(getv("sharp_angle_tol_deg", lim["sharp_angle_tol_deg"]["default"]), lim["sharp_angle_tol_deg"]["min"], lim["sharp_angle_tol_deg"]["max"], lim["sharp_angle_tol_deg"]["default"]),
            strict_dir_tol_deg: this._ClampFloat(getv("strict_dir_tol_deg", lim["strict_dir_tol_deg"]["default"]), lim["strict_dir_tol_deg"]["min"], lim["strict_dir_tol_deg"]["max"], lim["strict_dir_tol_deg"]["default"]),
            strict_len_tol_mm: this._ClampFloat(getv("strict_len_tol_mm", lim["strict_len_tol_mm"]["default"]), lim["strict_len_tol_mm"]["min"], lim["strict_len_tol_mm"]["max"], lim["strict_len_tol_mm"]["default"]),
            keep_unknown_sharp: keep_unknown,
            allow_dialog_mode: allow_dlg,
            debounce_ms: this._ClampInt(getv("debounce_ms", lim["debounce_ms"]["default"]), lim["debounce_ms"]["min"], lim["debounce_ms"]["max"], lim["debounce_ms"]["default"]),
            poll_ms: this._ClampInt(getv("poll_ms", lim["poll_ms"]["default"]), lim["poll_ms"]["min"], lim["poll_ms"]["max"], lim["poll_ms"]["default"]),
            max_edges: this._ClampInt(getv("max_edges", lim["max_edges"]["default"]), lim["max_edges"]["min"], lim["max_edges"]["max"], lim["max_edges"]["default"]),
            max_ms: this._ClampInt(getv("max_ms", lim["max_ms"]["default"]), lim["max_ms"]["min"], lim["max_ms"]["max"], lim["max_ms"]["default"]),
            b27_graphic_dir: b27_dir
        }
    }

    static GetEdgeAdvisorConfig() {
        return {
            scope: this.EdgeAdvisor_Scope,
            angle_tol_deg: this.EdgeAdvisor_AngleTolDeg,
            len_tol_mm: this.EdgeAdvisor_LenTolMm,
            sharp_angle_tol_deg: this.EdgeAdvisor_SharpAngleTolDeg,
            strict_dir_tol_deg: this.EdgeAdvisor_StrictDirTolDeg,
            strict_len_tol_mm: this.EdgeAdvisor_StrictLenTolMm,
            keep_unknown_sharp: this.EdgeAdvisor_KeepUnknownSharp ? true : false,
            allow_dialog_mode: this.EdgeAdvisor_AllowDialogMode ? true : false,
            debounce_ms: this.EdgeAdvisor_DebounceMs,
            poll_ms: this.EdgeAdvisor_PollMs,
            max_edges: this.EdgeAdvisor_MaxEdges,
            max_ms: this.EdgeAdvisor_MaxMs,
            b27_graphic_dir: this.EdgeAdvisor_B27GraphicDir
        }
    }

    static _ApplyEdgeAdvisorNorm(norm) {
        this.EdgeAdvisor_Scope := norm.scope
        this.EdgeAdvisor_AngleTolDeg := norm.angle_tol_deg
        this.EdgeAdvisor_LenTolMm := norm.len_tol_mm
        this.EdgeAdvisor_SharpAngleTolDeg := norm.sharp_angle_tol_deg
        this.EdgeAdvisor_StrictDirTolDeg := norm.strict_dir_tol_deg
        this.EdgeAdvisor_StrictLenTolMm := norm.strict_len_tol_mm
        this.EdgeAdvisor_KeepUnknownSharp := norm.keep_unknown_sharp ? 1 : 0
        this.EdgeAdvisor_AllowDialogMode := norm.allow_dialog_mode ? 1 : 0
        this.EdgeAdvisor_DebounceMs := norm.debounce_ms
        this.EdgeAdvisor_PollMs := norm.poll_ms
        this.EdgeAdvisor_MaxEdges := norm.max_edges
        this.EdgeAdvisor_MaxMs := norm.max_ms
        this.EdgeAdvisor_B27GraphicDir := norm.b27_graphic_dir
    }

    static SaveEdgeAdvisorConfig(new_cfg) {
        if (Type(this.config_obj) != "Map")
            this.config_obj := Map()
        had_ea := this.config_obj.Has("EdgeAdvisor")
        prev_ea := had_ea ? this._DeepClone(this.config_obj["EdgeAdvisor"]) : ""
        prev_scope := this.EdgeAdvisor_Scope
        prev_angle := this.EdgeAdvisor_AngleTolDeg
        prev_len := this.EdgeAdvisor_LenTolMm
        prev_sharp := this.EdgeAdvisor_SharpAngleTolDeg
        prev_strict_dir := this.EdgeAdvisor_StrictDirTolDeg
        prev_strict_len := this.EdgeAdvisor_StrictLenTolMm
        prev_keep := this.EdgeAdvisor_KeepUnknownSharp
        prev_dialog := this.EdgeAdvisor_AllowDialogMode
        prev_debounce := this.EdgeAdvisor_DebounceMs
        prev_poll := this.EdgeAdvisor_PollMs
        prev_max_edges := this.EdgeAdvisor_MaxEdges
        prev_max_ms := this.EdgeAdvisor_MaxMs
        prev_b27 := this.EdgeAdvisor_B27GraphicDir
        norm := this.NormalizeEdgeAdvisorConfig(new_cfg)
        this._ApplyEdgeAdvisorNorm(norm)
        this.config_obj["EdgeAdvisor"] := Map(
            "scope", norm.scope,
            "angle_tol_deg", norm.angle_tol_deg,
            "len_tol_mm", norm.len_tol_mm,
            "sharp_angle_tol_deg", norm.sharp_angle_tol_deg,
            "strict_dir_tol_deg", norm.strict_dir_tol_deg,
            "strict_len_tol_mm", norm.strict_len_tol_mm,
            "keep_unknown_sharp", norm.keep_unknown_sharp ? 1 : 0,
            "allow_dialog_mode", norm.allow_dialog_mode ? 1 : 0,
            "debounce_ms", norm.debounce_ms,
            "poll_ms", norm.poll_ms,
            "max_edges", norm.max_edges,
            "max_ms", norm.max_ms,
            "b27_graphic_dir", norm.b27_graphic_dir
        )
        try {
            if (this._CoreBridgeReady())
                this.SaveConfigPatch("EdgeAdvisor", this._DeepClone(this.config_obj["EdgeAdvisor"]))
            else
                this.FlushConfig()
        } catch Error as err {
            if (had_ea)
                this.config_obj["EdgeAdvisor"] := prev_ea
            else
                this.config_obj.Delete("EdgeAdvisor")
            this.EdgeAdvisor_Scope := prev_scope
            this.EdgeAdvisor_AngleTolDeg := prev_angle
            this.EdgeAdvisor_LenTolMm := prev_len
            this.EdgeAdvisor_SharpAngleTolDeg := prev_sharp
            this.EdgeAdvisor_StrictDirTolDeg := prev_strict_dir
            this.EdgeAdvisor_StrictLenTolMm := prev_strict_len
            this.EdgeAdvisor_KeepUnknownSharp := prev_keep
            this.EdgeAdvisor_AllowDialogMode := prev_dialog
            this.EdgeAdvisor_DebounceMs := prev_debounce
            this.EdgeAdvisor_PollMs := prev_poll
            this.EdgeAdvisor_MaxEdges := prev_max_edges
            this.EdgeAdvisor_MaxMs := prev_max_ms
            this.EdgeAdvisor_B27GraphicDir := prev_b27
            throw err
        }
        return true
    }

    static SaveActionStates() {
        states_copy := Map()
        for k, v in this.Actions_States
            states_copy[String(k)] := v ? 1 : 0
        actions_payload := Map(
            "States", states_copy,
            "Disabled", this._DeepClone(this.Actions_Disabled)
        )
        if (this._CoreBridgeReady())
            return this.SaveConfigPatch("Actions", actions_payload, true)
        if (Type(this.config_obj) != "Map")
            this.config_obj := Map()
        had_actions := this.config_obj.Has("Actions")
        prev_actions := had_actions ? this._DeepClone(this.config_obj["Actions"]) : ""
        this.config_obj["Actions"] := actions_payload
        try {
            this.FlushConfig()
        } catch Error as err {
            if (had_actions)
                this.config_obj["Actions"] := prev_actions
            else
                this.config_obj.Delete("Actions")
            throw err
        }
        return true
    }

    static _BuildCorePatchFromLegacy(section, patch_map) {
        sync := Map()
        local_map := Map()
        sec := String(section)
        canonical := sec

        if (sec == "通用" || sec == "general") {
            canonical := "general"
            gen := Map()
            if (patch_map is Map) {
                for k, v in patch_map {
                    key := String(k)
                    if (key == "DEBUG" || key == "Debug" || key == "debug")
                        gen["debug"] := this.ToBoolInt(v, 0)
                    else if (key == "EmptySpaceMode")
                        gen["empty_space_mode"] := this._DeepClone(v)
                    else if (key == "AntiStickyDelay")
                        gen["anti_sticky_delay"] := this._DeepClone(v)
                    else if (key == "EnterMode")
                        gen["enter_mode"] := this._DeepClone(v)
                    else
                        gen[key] := this._DeepClone(v)
                }
            } else if (Type(patch_map) == "Object") {
                for k, v in patch_map.OwnProps() {
                    key := String(k)
                    if (key == "DEBUG" || key == "Debug" || key == "debug")
                        gen["debug"] := this.ToBoolInt(v, 0)
                    else if (key == "EmptySpaceMode")
                        gen["empty_space_mode"] := this._DeepClone(v)
                    else if (key == "AntiStickyDelay")
                        gen["anti_sticky_delay"] := this._DeepClone(v)
                    else if (key == "EnterMode")
                        gen["enter_mode"] := this._DeepClone(v)
                    else
                        gen[key] := this._DeepClone(v)
                }
            }
            if (gen.Count > 0)
                sync["general"] := gen
        } else if (sec == "UserConf" || sec == "user_conf") {
            canonical := "user_conf"
            uc := Map()
            if (patch_map is Map) {
                for k, v in patch_map {
                    key := String(k)
                    if (key == "配置目录" || key == "config_dir")
                        local_map["config_dir"] := String(v)
                    else if (key == "命令配置" || key == "commands_file")
                        uc["commands_file"] := String(v)
                    else
                        uc[key] := this._DeepClone(v)
                }
            } else if (Type(patch_map) == "Object") {
                for k, v in patch_map.OwnProps() {
                    key := String(k)
                    if (key == "配置目录" || key == "config_dir")
                        local_map["config_dir"] := String(v)
                    else if (key == "命令配置" || key == "commands_file")
                        uc["commands_file"] := String(v)
                    else
                        uc[key] := this._DeepClone(v)
                }
            }
            if (uc.Count > 0)
                sync["user_conf"] := uc
        } else if (sec == "General") {
            gen_sync := Map()
            if (patch_map is Map) {
                for k, v in patch_map {
                    key := String(k)
                    if (key == "Startup")
                        local_map["startup"] := this.ToBoolInt(v, 0)
                    else if (key == "DesktopShortcut")
                        local_map["desktop_shortcut"] := this.ToBoolInt(v, 0)
                    else
                        gen_sync[key] := this._DeepClone(v)
                }
            } else if (Type(patch_map) == "Object") {
                for k, v in patch_map.OwnProps() {
                    key := String(k)
                    if (key == "Startup")
                        local_map["startup"] := this.ToBoolInt(v, 0)
                    else if (key == "DesktopShortcut")
                        local_map["desktop_shortcut"] := this.ToBoolInt(v, 0)
                    else
                        gen_sync[key] := this._DeepClone(v)
                }
            }
            if (gen_sync.Count > 0)
                sync["General"] := gen_sync
        } else if (sec == "Everything") {
            ev_sync := Map()
            if (patch_map is Map) {
                for k, v in patch_map {
                    key := String(k)
                    if (key == "Path")
                        local_map["everything_path"] := String(v)
                    else
                        ev_sync[key] := this._DeepClone(v)
                }
            } else if (Type(patch_map) == "Object") {
                for k, v in patch_map.OwnProps() {
                    key := String(k)
                    if (key == "Path")
                        local_map["everything_path"] := String(v)
                    else
                        ev_sync[key] := this._DeepClone(v)
                }
            }
            if (ev_sync.Count > 0)
                sync["Everything"] := ev_sync
        } else if (sec == "EdgeAdvisor") {
            ea_sync := Map()
            if (patch_map is Map) {
                for k, v in patch_map {
                    key := String(k)
                    if (key == "b27_graphic_dir")
                        local_map["b27_graphic_dir"] := String(v)
                    else
                        ea_sync[key] := this._DeepClone(v)
                }
            } else if (Type(patch_map) == "Object") {
                for k, v in patch_map.OwnProps() {
                    key := String(k)
                    if (key == "b27_graphic_dir")
                        local_map["b27_graphic_dir"] := String(v)
                    else
                        ea_sync[key] := this._DeepClone(v)
                }
            }
            if (ea_sync.Count > 0)
                sync["EdgeAdvisor"] := ea_sync
        } else if (sec == "WindowRules") {
            sync["WindowRules"] := patch_map
        } else {
            sync[sec] := patch_map
        }
        return { sync: sync, local_patch: local_map, canonical_section: canonical }
    }

    static _BuildCoreSyncBundleFromLegacy(legacy_cfg) {
        sync_map := Map()
        replace_arr := []
        seen := Map()
        if (Type(legacy_cfg) != "Map")
            return { sync: sync_map, replace: replace_arr }
        for sec, val in legacy_cfg {
            built := this._BuildCorePatchFromLegacy(sec, val)
            for k, v in built.sync
                sync_map[k] := v
            if (built.canonical_section != "" && !seen.Has(built.canonical_section)) {
                seen[built.canonical_section] := true
                replace_arr.Push(built.canonical_section)
            }
        }
        return { sync: sync_map, replace: replace_arr }
    }

    static SaveConfigPatch(section, updates_map, replace_section := false) {
        if (Type(this.config_obj) != "Map")
            this.config_obj := Map()
        sec := String(section)
        had_section := this.config_obj.Has(sec)
        prev_section := had_section ? this._DeepClone(this.config_obj[sec]) : ""
        if (replace_section) {
            if (sec == "通用" && (updates_map is Map)) {
                normalized := Map()
                for k, v in updates_map {
                    key := String(k)
                    if (key == "Debug")
                        key := "DEBUG"
                    normalized[key] := this._DeepClone(v)
                }
                this.config_obj[sec] := normalized
            } else {
                this.config_obj[sec] := this._DeepClone(updates_map)
            }
        } else {
            if (!this.config_obj.Has(sec) || Type(this.config_obj[sec]) != "Map")
                this.config_obj[sec] := Map()
            if (Type(updates_map) == "Map") {
                for k, v in updates_map {
                    key := k
                    if (sec == "通用" && String(k) == "Debug")
                        key := "DEBUG"
                    this.config_obj[sec][key] := this._DeepClone(v)
                }
            } else if (Type(updates_map) == "Object") {
                for k, v in updates_map.OwnProps() {
                    key := k
                    if (sec == "通用" && String(k) == "Debug")
                        key := "DEBUG"
                    this.config_obj[sec][key] := this._DeepClone(v)
                }
            }
        }
        if (this._CoreBridgeReady() && HasMethod(this._core_bridge, "PatchConfig")) {
            built := this._BuildCorePatchFromLegacy(sec, updates_map)
            sync_arg := built.sync.Count > 0 ? built.sync : ""
            local_arg := built.local_patch.Count > 0 ? built.local_patch : ""
            res := ""
            bridge_err_msg := ""
            try {
                if (replace_section && built.sync.Count > 0)
                    res := this._core_bridge.PatchConfig(sync_arg, local_arg, [built.canonical_section])
                else
                    res := this._core_bridge.PatchConfig(sync_arg, local_arg)
            } catch Error as bridge_err {
                bridge_err_msg := bridge_err.Message
            }
            if IsObject(res) && HasProp(res, "ok") && res.ok && !(HasProp(res, "fallback") && res.fallback)
                return true
            if (had_section)
                this.config_obj[sec] := prev_section
            else
                this.config_obj.Delete(sec)
            err_msg := bridge_err_msg
            if (err_msg == "" && IsObject(res) && HasProp(res, "error"))
                err_msg := String(res.error)
            if (err_msg == "")
                err_msg := "CoreBridge PatchConfig failed"
            throw Error("核心保存配置失败: " . err_msg)
        }
        try {
            this.FlushConfig()
        } catch Error as err {
            if (had_section)
                this.config_obj[sec] := prev_section
            else
                this.config_obj.Delete(sec)
            throw err
        }
        return true
    }

    static RegisterPendingFlush(key, fn) {
        if (Type(this._pending_flushes) != "Map")
            this._pending_flushes := Map()
        this._pending_flushes[String(key)] := fn
    }

    static UnregisterPendingFlush(key) {
        if (Type(this._pending_flushes) != "Map")
            return
        k := String(key)
        if (this._pending_flushes.Has(k))
            this._pending_flushes.Delete(k)
    }

    static FlushPendingConfig() {
        if (Type(this._pending_flushes) != "Map")
            return
        keys := []
        for k, _ in this._pending_flushes
            keys.Push(k)
        for k in keys {
            if (!this._pending_flushes.Has(k))
                continue
            fn := this._pending_flushes[k]
            try {
                fn.Call()
            } catch Error as err {
                Logger.info("刷新待保存配置失败 (" . k . "): " . err.Message)
            }
        }
    }

    static IsComMode() {
        return this.CATIA_Engine_Mode == "com_standard" || this.CATIA_Engine_Mode == "com_bifrost"
    }

    static IsHudActive() {
        return (this.CATIA_Engine_Mode == "com_bifrost" && this.HUD_Enabled)
    }

    static NormalizeHudDockMode(dock_mode) {
        m := StrLower(Trim(String(dock_mode)))
        if (m == "bottom")
            return "bottom"
        return "cursor"
    }

    static NormalizeHudConfig(enabled, font_size, input_transparency, list_transparency, hover_transparency, text_hint, dock_mode := "cursor", bottom_input_transparency := 90, bottom_list_transparency := 200, bottom_hover_transparency := 10) {
        en := 1
        en_str := Trim(String(enabled))
        if (en_str != "" && RegExMatch(en_str, "^-?\d+$"))
            en := Integer(en_str) ? 1 : 0

        fs := 12
        fs_str := Trim(String(font_size))
        if (fs_str != "" && RegExMatch(fs_str, "^-?\d+$")) {
            fs := Integer(fs_str)
            if (fs < 10)
                fs := 10
            else if (fs > 18)
                fs := 18
        }

        it := 127
        it_str := Trim(String(input_transparency))
        if (it_str != "" && RegExMatch(it_str, "^-?\d+$")) {
            it := Integer(it_str)
            if (it < 0)
                it := 0
            else if (it > 255)
                it := 255
        }

        lt := 242
        lt_str := Trim(String(list_transparency))
        if (lt_str != "" && RegExMatch(lt_str, "^-?\d+$")) {
            lt := Integer(lt_str)
            if (lt < 0)
                lt := 0
            else if (lt > 255)
                lt := 255
        }

        ht := 0
        ht_str := Trim(String(hover_transparency))
        if (ht_str != "" && RegExMatch(ht_str, "^-?\d+$")) {
            ht := Integer(ht_str)
            if (ht < 0)
                ht := 0
            else if (ht > 255)
                ht := 255
        }
        ht := Min(ht, it, lt)

        th := 5
        th_str := Trim(String(text_hint))
        if (th_str != "" && RegExMatch(th_str, "^-?\d+$")) {
            th_val := Integer(th_str)
            if (th_val == 2 || th_val == 5)
                th := th_val
        }

        dm := this.NormalizeHudDockMode(dock_mode)

        bit := 90
        bit_str := Trim(String(bottom_input_transparency))
        if (bit_str != "" && RegExMatch(bit_str, "^-?\d+$")) {
            bit := Integer(bit_str)
            if (bit < 0)
                bit := 0
            else if (bit > 255)
                bit := 255
        }

        blt := 200
        blt_str := Trim(String(bottom_list_transparency))
        if (blt_str != "" && RegExMatch(blt_str, "^-?\d+$")) {
            blt := Integer(blt_str)
            if (blt < 0)
                blt := 0
            else if (blt > 255)
                blt := 255
        }

        bht := 10
        bht_str := Trim(String(bottom_hover_transparency))
        if (bht_str != "" && RegExMatch(bht_str, "^-?\d+$")) {
            bht := Integer(bht_str)
            if (bht < 0)
                bht := 0
            else if (bht > 255)
                bht := 255
        }
        bht := Min(bht, bit, blt)

        return {enabled: en, font_size: fs, input_transparency: it, list_transparency: lt, hover_transparency: ht, text_hint: th, dock_mode: dm, bottom_input_transparency: bit, bottom_list_transparency: blt, bottom_hover_transparency: bht}
    }

    static GetHudConfig() {
        return {
            enabled: this.HUD_Enabled,
            font_size: this.HUD_FontSize,
            input_transparency: this.HUD_InputTransparency,
            list_transparency: this.HUD_ListTransparency,
            hover_transparency: this.HUD_HoverTransparency,
            input_alpha: 255 - this.HUD_InputTransparency,
            list_alpha: 255 - this.HUD_ListTransparency,
            hover_alpha: 255 - this.HUD_HoverTransparency,
            text_hint: this.HUD_TextHint,
            dock_mode: this.HUD_DockMode,
            bottom_input_transparency: this.HUD_BottomInputTransparency,
            bottom_list_transparency: this.HUD_BottomListTransparency,
            bottom_hover_transparency: this.HUD_BottomHoverTransparency,
            bottom_input_alpha: 255 - this.HUD_BottomInputTransparency,
            bottom_list_alpha: 255 - this.HUD_BottomListTransparency,
            bottom_hover_alpha: 255 - this.HUD_BottomHoverTransparency
        }
    }

    static NormalizeEngineMode(mode_val, legacy_use_com := 0) {
        m := StrLower(Trim(String(mode_val)))
        if (m == "legacy" || m == "com_standard" || m == "com_bifrost")
            return m
        return Integer(legacy_use_com) ? "com_bifrost" : "legacy"
    }

    ; 开箱默认：跟随系统启动、桌面快捷方式均关闭；软件更新默认开启并走稳定版分支
    static Startup_Enabled := 0
    static DesktopShortcut_Enabled := 0
    static Updater_Enabled := 1
    static Updater_Channel := "Release"
    static Updater_LastCheckTime := ""
    static Updater_SkippedVersion := ""

    static workbench_mapping := Map()
    static general_headers := Map()
    static gsd_headers := Map()
    static com_wb_id_map := Map()

    static ResolveComWorkbenchId(com_id, workbench_map) {
        if (com_id == "")
            return ""
        if (Type(workbench_map) == "Map") {
            if (workbench_map.Has(com_id))
                return com_id
            for k, _ in workbench_map {
                if (StrCompare(k, com_id, false) == 0)
                    return k
            }
        }
        for k, mapped in this.com_wb_id_map {
            if (StrCompare(k, com_id, false) == 0)
                return mapped
        }
        if (Type(this.workbench_mapping) == "Map") {
            for k, _ in this.workbench_mapping {
                if (StrCompare(k, com_id, false) == 0)
                    return k
            }
        }
        return ""
    }

    static LoadWorkbenchMapping() {
        mapping_file := A_ScriptDir "\data\workbench_mapping.json"
        if FileExist(mapping_file) {
            try {
                text := FileRead(mapping_file, "UTF-8")
                parsed := JSON.parse(text)
                this.workbench_mapping := parsed.Has("mapping") ? parsed["mapping"] : parsed
                this.com_wb_id_map := (parsed.Has("com_id_map") && Type(parsed["com_id_map"]) == "Map")
                    ? parsed["com_id_map"] : Map()
            } catch {
                this.workbench_mapping := Map()
                this.com_wb_id_map := Map()
            }
        } else {
            this.workbench_mapping := Map()
            this.com_wb_id_map := Map()
        }
    }

    static _load_header_ids_from_file(file_path, target_map) {
        if !FileExist(file_path)
            return
        try {
            content := FileRead(file_path, "UTF-8")
            pos := 1
            while (pos := RegExMatch(content, "m)^\s*Id\s*=\s*([A-Za-z0-9_]+)", &m, pos)) {
                target_map[StrLower(m[1])] := m[1]
                pos += StrLen(m[0])
            }
        }
    }

    static LoadStaticHeaderDictionaries() {
        this.general_headers := Map()
        this.gsd_headers := Map()
        this._load_header_ids_from_file(A_ScriptDir "\data\command-id\CATAfrGeneralWks.txt", this.general_headers)
        this._load_header_ids_from_file(A_ScriptDir "\data\command-id\CATShapeDesignWorkbenchWkb.txt", this.gsd_headers)
    }

    static IsGeneralHeader(cmd_id) {
        return (cmd_id != "" && this.general_headers.Has(StrLower(cmd_id)))
    }

    static ResolveGsdHeader(cmd_id) {
        if (cmd_id == "" || this.gsd_headers.Count == 0)
            return cmd_id
        low := StrLower(cmd_id)
        if this.gsd_headers.Has(low)
            return this.gsd_headers[low]
        flipped := (SubStr(cmd_id, -3) = "Hdr") ? SubStr(cmd_id, 1, StrLen(cmd_id) - 3) : (cmd_id . "Hdr")
        low_flipped := StrLower(flipped)
        if this.gsd_headers.Has(low_flipped)
            return this.gsd_headers[low_flipped]
        return cmd_id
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

    static GetWbShortName(wb_id) {
        id := String(wb_id)
        name := ""
        try name := this.GetWbName(id, "Simplified_Chinese")
        if (name != "" && name != id)
            return name
        short := id
        if (SubStr(short, 1, 6) == "CATAfr")
            short := SubStr(short, 7)
        else if (SubStr(short, 1, 6) == "CATAif")
            short := SubStr(short, 7)
        else if (SubStr(short, 1, 3) == "CAT")
            short := SubStr(short, 4)
        if (short == "")
            return "通用"
        if (StrLen(short) > 16)
            short := SubStr(short, -16)
        return short
    }

    static BuildHudIndex() {
        this.hud_index := []
        if !IsObject(this.commands_obj)
            return
        order := 0
        for wb, cmdArray in this.commands_obj {
            if (wb == "_comment" || Type(cmdArray) != "Array")
                continue
            wb_str := String(wb)
            wb_low := StrLower(wb_str)
            for cmd in cmdArray {
                if !IsObject(cmd)
                    continue
                cmd_id := ""
                desc := ""
                cb := ""
                args := []
                aliases := []
                if (cmd is Map) {
                    if cmd.Has("command")
                        cmd_id := String(cmd["command"])
                    if cmd.Has("desc")
                        desc := String(cmd["desc"])
                    if cmd.Has("callback")
                        cb := cmd["callback"]
                    if (cmd.Has("args") && Type(cmd["args"]) == "Array")
                        args := cmd["args"]
                    if (cmd.Has("aliases") && Type(cmd["aliases"]) == "Array")
                        aliases := cmd["aliases"]
                } else {
                    if cmd.HasOwnProp("command")
                        cmd_id := String(cmd.command)
                    if cmd.HasOwnProp("desc")
                        desc := String(cmd.desc)
                    if cmd.HasOwnProp("callback")
                        cb := cmd.callback
                    if (cmd.HasOwnProp("args") && Type(cmd.args) == "Array")
                        args := cmd.args
                    if (cmd.HasOwnProp("aliases") && Type(cmd.aliases) == "Array")
                        aliases := cmd.aliases
                }
                if (aliases.Length == 0)
                    continue
                is_ascii := RegExMatch(cmd_id, "^[\x21-\x7E]+$") ? true : false
                for alias in aliases {
                    alias_str := String(alias)
                    if (Trim(alias_str) == "")
                        continue
                    alias_low := StrLower(alias_str)
                    entry := {wb: wb_str, alias: alias_str, cmd_id: cmd_id, desc: desc, is_ascii: is_ascii, callback: cb, args: args}
                    this.hud_index.Push({
                        wb: wb_str,
                        wb_low: wb_low,
                        cmd_id: cmd_id,
                        cmd_id_low: StrLower(cmd_id),
                        is_ascii: is_ascii,
                        alias: alias_str,
                        alias_low: alias_low,
                        alias_len: StrLen(alias_low),
                        desc: desc,
                        order: order,
                        entry: entry
                    })
                    order += 1
                }
            }
        }
    }

    static MatchHud(query, active_wb := "CATAfrGeneralWks", max_results := 50) {
        q := StrLower(Trim(String(query)))
        if (q == "")
            return []
        active_low := StrLower(String(active_wb))
        general_low := "catafrgeneralwks"
        candidates := Map()
        for item in this.hud_index {
            if (item.wb_low != active_low && item.wb_low != general_low)
                continue
            priority := -1
            if (item.alias_low == q)
                priority := 0
            else if (InStr(item.alias_low, q) == 1)
                priority := 1
            else if (item.is_ascii && InStr(item.cmd_id_low, q) > 0)
                priority := 2
            if (priority < 0)
                continue
            key := item.cmd_id_low "|" item.alias_low
            is_active := (item.wb_low == active_low)
            cand := {
                alias: item.alias,
                cmd_id: item.cmd_id,
                desc: item.desc,
                is_ascii: item.is_ascii,
                entry: item.entry,
                wb: item.wb,
                priority: priority,
                alias_len: item.alias_len,
                order: item.order
            }
            if !candidates.Has(key) {
                candidates[key] := cand
                continue
            }
            prev := candidates[key]
            prev_active := (StrLower(prev.wb) == active_low)
            keep_new := false
            if (is_active && !prev_active) {
                keep_new := true
            } else if (is_active == prev_active) {
                if (priority < prev.priority)
                    keep_new := true
                else if (priority == prev.priority && item.alias_len < prev.alias_len)
                    keep_new := true
                else if (priority == prev.priority && item.alias_len == prev.alias_len && item.order < prev.order)
                    keep_new := true
            }
            if keep_new
                candidates[key] := cand
        }
        results := []
        for _, c in candidates
            results.Push(c)
        if (results.Length > 1) {
            Loop (results.Length - 1) {
                i := A_Index + 1
                cur := results[i]
                cur_active := (StrLower(cur.wb) == active_low) ? 0 : 1
                j := i - 1
                while (j >= 1) {
                    prev := results[j]
                    prev_active := (StrLower(prev.wb) == active_low) ? 0 : 1
                    is_greater := false
                    if (prev.priority != cur.priority)
                        is_greater := (prev.priority > cur.priority)
                    else if (prev_active != cur_active)
                        is_greater := (prev_active > cur_active)
                    else if (prev.alias_len != cur.alias_len)
                        is_greater := (prev.alias_len > cur.alias_len)
                    else
                        is_greater := (prev.order > cur.order)
                    if !is_greater
                        break
                    results[j + 1] := prev
                    j -= 1
                }
                results[j + 1] := cur
            }
        }
        if (max_results <= 0)
            return []
        if (results.Length <= max_results)
            return results
        trimmed := []
        Loop max_results
            trimmed.Push(results[A_Index])
        return trimmed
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
        if (this._CoreBridgeReady()) {
            if (this._InitFromCoreBridge())
                return
            this.DetachCoreBridge()
        }
        if !DirExist(this.DefaultConfigDir)
            try DirCreate(this.DefaultConfigDir)

        this.ConfigDir := this.DefaultConfigDir
        default_config_path := this.DefaultConfigDir "\config.json"

        ; 场景 3：旧版 v3 JSON 继承（从项目根目录迁移到 AppData 目录，完成无感继承）
        old_config_path := A_ScriptDir "\config.json"
        if (FileExist(old_config_path) && old_config_path != default_config_path) {
            try {
                if (!FileExist(default_config_path))
                    FileCopy(old_config_path, default_config_path, true)
                FileMove(old_config_path, old_config_path ".bak", true)
            }
        }

        ; 读取默认目录的全局配置（严格校验，损坏时备份后重置）
        if (FileExist(default_config_path)) {
            default_loaded := this._LoadJsonFileStrict(default_config_path, "config.json", true)
            if (this._IsCorruptResetResult(default_loaded)) {
                this.config_obj := this._CreateDefaultConfig()
                this._atomic_write(default_config_path, JSON.stringify(this.config_obj))
            } else {
                this.config_obj := default_loaded
            }
        } else {
            this.config_obj := this._CreateDefaultConfig()
            this._atomic_write(default_config_path, JSON.stringify(this.config_obj))
        }

        ; 检查用户是否自定义了配置存储/网盘同步目录
        custom_dir := ""
        if (this.config_obj.Has("UserConf") && Type(this.config_obj["UserConf"]) == "Map" && this.config_obj["UserConf"].Has("配置目录")) {
            custom_dir := Trim(String(this.config_obj["UserConf"]["配置目录"]))
        }
        custom_dir := this.NormalizeDirPath(custom_dir)
        if (custom_dir != "" && !this.PathsEqual(custom_dir, this.DefaultConfigDir)) {
            if !DirExist(custom_dir) {
                try {
                    DirCreate(custom_dir)
                } catch Error as err {
                    Logger.info("创建自定义配置目录失败: " . err.Message)
                    custom_dir := ""
                }
            }
            if (custom_dir != "" && !DirExist(custom_dir))
                custom_dir := ""
        }
        if (custom_dir != "" && !this.PathsEqual(custom_dir, this.DefaultConfigDir))
            this.ConfigDir := custom_dir
        else
            this.ConfigDir := this.DefaultConfigDir
        this.ConfigDir := this.NormalizeDirPath(this.ConfigDir)
        this.config_json_path := this.ConfigDir "\config.json"
        this.ConfigFile := this.config_json_path

        ; 若启用外部自定义目录且存在独立 config.json，载入该同步配置并与本地配置层合并（本地字段永不回灌）
        if (this.IsUsingCustomConfigDir() && FileExist(this.config_json_path)) {
            sync_loaded := this._LoadJsonFileStrict(this.config_json_path, "config.json", true)
            if (this._IsCorruptResetResult(sync_loaded)) {
                default_sync := this._ExtractSyncConfig(this._CreateDefaultConfig())
                this.config_obj := this._MergeConfigLayers(default_sync, this.config_obj)
                this._atomic_write(this.config_json_path, JSON.stringify(this._ExtractSyncConfig(this.config_obj)))
            } else {
                this.config_obj := this._MergeConfigLayers(sync_loaded, this.config_obj)
            }
        }

        commands_file := "commands.json"
        if (this.config_obj.Has("UserConf") && Type(this.config_obj["UserConf"]) == "Map" && this.config_obj["UserConf"].Has("命令配置")) {
            cf := Trim(String(this.config_obj["UserConf"]["命令配置"]))
            if (cf != "")
                commands_file := cf
        }
        this.commands_json_path := this.ConfigDir "\" commands_file
        this.CommandsFile := this.commands_json_path

        ; 场景 3：旧版 v3 根目录 commands.json 继承到新目录
        old_cmd_path := A_ScriptDir "\" commands_file
        if (!FileExist(this.commands_json_path) && FileExist(old_cmd_path)) {
            try {
                FileCopy(old_cmd_path, this.commands_json_path, true)
                FileMove(old_cmd_path, old_cmd_path ".bak", true)
            }
        }

        this.LoadWorkbenchMapping()
        this.LoadStaticHeaderDictionaries()

        ; 场景 4：开箱即用兜底 —— 若此时尚未生成 commands.json，自动自 data/ 目录复制示例模板
        if (!FileExist(this.commands_json_path) && FileExist(A_ScriptDir "\data\commands.example.json")) {
            try {
                if (!DirExist(this.ConfigDir))
                    DirCreate(this.ConfigDir)
                FileCopy(A_ScriptDir "\data\commands.example.json", this.commands_json_path, false)
            }
        }

        ; 载入 JSON 到内存树（严格校验，损坏时备份后仅重置命令层）
        if (FileExist(this.commands_json_path)) {
            cmds_loaded := this._LoadJsonFileStrict(this.commands_json_path, commands_file, true)
            if (this._IsCorruptResetResult(cmds_loaded)) {
                this.commands_obj := Map()
                this._atomic_write(this.commands_json_path, JSON.stringify(this.commands_obj))
            } else {
                this.commands_obj := cmds_loaded
            }
        } else {
            this.commands_obj := Map()
        }

        ; 自动升维（迁移）：将旧版中文名的 Key 替换为 Internal ID，并合并重复工作台命令
        mig := this.MigrateLegacyChineseWorkbenches(this.commands_obj)
        this.commands_obj := mig.obj
        if (mig.migrated) {
            try {
                this.FlushCommands()
            } catch Error as err {
                Logger.info("迁移旧版中文工作台命令失败: " . err.Message)
            }
        }

        this._LoadSettingsFromConfigObj()

        this.current_workbench := ""
        this.RebuildCommandIndexes()
        this.MigrateLegacyVectorNodes()
    }

    static _InitFromCoreBridge() {
        if !this._CoreBridgeReady()
            return false
        if !HasMethod(this._core_bridge, "GetConfig")
            return false
        cfg_res := ""
        try {
            cfg_res := this._core_bridge.GetConfig()
        } catch Error as cfg_err {
            return false
        }
        if !(IsObject(cfg_res) && HasProp(cfg_res, "ok") && cfg_res.ok && !(HasProp(cfg_res, "fallback") && cfg_res.fallback) && HasProp(cfg_res, "data") && IsObject(cfg_res.data) && Type(cfg_res.data) == "Map")
            return false

        data := cfg_res.data
        cfg_dir := data.Has("config_dir") ? Trim(String(data["config_dir"])) : ""
        if (cfg_dir == "")
            cfg_dir := this.DefaultConfigDir
        this.ConfigDir := this.NormalizeDirPath(cfg_dir)
        this.config_json_path := this.ConfigDir "\config.json"
        this.ConfigFile := this.config_json_path
        this.config_obj := this._HydrateConfigFromCore(data)

        commands_file := "commands.json"
        if (this.config_obj.Has("UserConf") && Type(this.config_obj["UserConf"]) == "Map" && this.config_obj["UserConf"].Has("命令配置")) {
            cf := Trim(String(this.config_obj["UserConf"]["命令配置"]))
            if (cf != "")
                commands_file := cf
        }
        this.commands_json_path := this.ConfigDir "\" commands_file
        this.CommandsFile := this.commands_json_path
        this.commands_obj := Map()

        if HasMethod(this._core_bridge, "GetCommands") {
            try {
                cmd_res := this._core_bridge.GetCommands()
                if (IsObject(cmd_res) && HasProp(cmd_res, "ok") && cmd_res.ok && !(HasProp(cmd_res, "fallback") && cmd_res.fallback) && HasProp(cmd_res, "data") && IsObject(cmd_res.data) && Type(cmd_res.data) == "Map") {
                    cdata := cmd_res.data
                    if (cdata.Has("path") && Trim(String(cdata["path"])) != "") {
                        this.commands_json_path := String(cdata["path"])
                        this.CommandsFile := this.commands_json_path
                    }
                    if (cdata.Has("commands"))
                        this.commands_obj := (Type(cdata["commands"]) == "Map") ? cdata["commands"] : Map()
                }
            } catch Error as cmd_err {
                this.commands_obj := Map()
            }
        }

        this.LoadWorkbenchMapping()
        this.LoadStaticHeaderDictionaries()

        mig := this.MigrateLegacyChineseWorkbenches(this.commands_obj)
        this.commands_obj := mig.obj
        if (mig.migrated) {
            try {
                this.FlushCommands()
            } catch Error as err {
                Logger.info("迁移旧版中文工作台命令失败: " . err.Message)
            }
        }

        this._LoadSettingsFromConfigObj()
        this.current_workbench := ""
        this.RebuildCommandIndexes()
        this.MigrateLegacyVectorNodes()
        return true
    }

    static _LoadSettingsFromConfigObj() {
        ; 读取常规设置
        debug_cfg := (this.config_obj.Has("通用") && Type(this.config_obj["通用"]) == "Map") ? this.config_obj["通用"] : Map()
        this.DEBUG_I := debug_cfg.Has("DEBUG") ? this.ToBoolInt(debug_cfg["DEBUG"], 0) : 0
        everything_cfg := (this.config_obj.Has("Everything") && Type(this.config_obj["Everything"]) == "Map") ? this.config_obj["Everything"] : Map()
        this.Everything_Enabled := everything_cfg.Has("Enabled") ? this.ToBoolInt(everything_cfg["Enabled"], 0) : 0
        this.Everything_Path := everything_cfg.Has("Path") ? String(everything_cfg["Path"]) : ""
        this.Everything_Hotkey := everything_cfg.Has("Hotkey") ? String(everything_cfg["Hotkey"]) : ""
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
        autoime_cfg := (this.config_obj.Has("AutoIME") && Type(this.config_obj["AutoIME"]) == "Map") ? this.config_obj["AutoIME"] : Map()
        this.AutoIME_Enabled := autoime_cfg.Has("Enabled") ? this.ToBoolInt(autoime_cfg["Enabled"], 1) : 1

        volume_cfg := (this.config_obj.Has("Volume") && Type(this.config_obj["Volume"]) == "Map") ? this.config_obj["Volume"] : Map()
        this.Volume_Enabled := volume_cfg.Has("Enabled") ? this.ToBoolInt(volume_cfg["Enabled"], 0) : 0
        calc_cfg := (this.config_obj.Has("Calculator") && Type(this.config_obj["Calculator"]) == "Map") ? this.config_obj["Calculator"] : Map()
        this.Calc_Enabled := calc_cfg.Has("Enabled") ? this.ToBoolInt(calc_cfg["Enabled"], 0) : 0
        this.Calc_Hotkey := calc_cfg.Has("Hotkey") ? String(calc_cfg["Hotkey"]) : ""
        winwheel_cfg := (this.config_obj.Has("WinWheel") && Type(this.config_obj["WinWheel"]) == "Map") ? this.config_obj["WinWheel"] : Map()
        this.WinWheel_Enabled := winwheel_cfg.Has("Enabled") ? (this.ToBoolInt(winwheel_cfg["Enabled"], 1) ? true : false) : true

        engine_cfg := this.config_obj.Has("CATIAEngine") && Type(this.config_obj["CATIAEngine"]) == "Map"
            ? this.config_obj["CATIAEngine"] : Map()
        legacy_use_com := engine_cfg.Has("UseCOM") ? this.ToBoolInt(engine_cfg["UseCOM"], 0) : 0
        raw_mode := engine_cfg.Has("Mode") ? engine_cfg["Mode"] : ""
        this.CATIA_Engine_Mode := this.NormalizeEngineMode(raw_mode, legacy_use_com)
        this.CATIA_Use_COM := this.IsComMode() ? 1 : 0
        this.CATIA_COM_Workbench := engine_cfg.Has("UseCOMWorkbench") ?
            this.ToBoolInt(engine_cfg["UseCOMWorkbench"], 1) : 1
        this.CATIA_Bifrost_Module := engine_cfg.Has("BifrostModule") ?
            Trim(String(engine_cfg["BifrostModule"])) : ""
        this.CATIA_Bifrost_Symbol := engine_cfg.Has("BifrostSymbol") ?
            Trim(String(engine_cfg["BifrostSymbol"])) : ""
        if IsSet(CATIAConnector)
            CATIAConnector.configure(this.CATIA_Bifrost_Module, this.CATIA_Bifrost_Symbol)

        hud_cfg := (this.config_obj.Has("HUD") && Type(this.config_obj["HUD"]) == "Map")
            ? this.config_obj["HUD"] : Map()
        hud_norm := this.NormalizeHudConfig(
            hud_cfg.Has("Enabled") ? hud_cfg["Enabled"] : 1,
            hud_cfg.Has("FontSize") ? hud_cfg["FontSize"] : 12,
            hud_cfg.Has("InputTransparency") ? hud_cfg["InputTransparency"] : 127,
            hud_cfg.Has("ListTransparency") ? hud_cfg["ListTransparency"] : 242,
            hud_cfg.Has("HoverTransparency") ? hud_cfg["HoverTransparency"] : 0,
            hud_cfg.Has("TextHint") ? hud_cfg["TextHint"] : 5,
            hud_cfg.Has("DockMode") ? hud_cfg["DockMode"] : "cursor",
            hud_cfg.Has("BottomInputTransparency") ? hud_cfg["BottomInputTransparency"] : 90,
            hud_cfg.Has("BottomListTransparency") ? hud_cfg["BottomListTransparency"] : 200,
            hud_cfg.Has("BottomHoverTransparency") ? hud_cfg["BottomHoverTransparency"] : 10
        )
        this.HUD_Enabled := hud_norm.enabled
        this.HUD_FontSize := hud_norm.font_size
        this.HUD_InputTransparency := hud_norm.input_transparency
        this.HUD_ListTransparency := hud_norm.list_transparency
        this.HUD_HoverTransparency := hud_norm.hover_transparency
        this.HUD_TextHint := hud_norm.text_hint
        this.HUD_DockMode := hud_norm.dock_mode
        this.HUD_BottomInputTransparency := hud_norm.bottom_input_transparency
        this.HUD_BottomListTransparency := hud_norm.bottom_list_transparency
        this.HUD_BottomHoverTransparency := hud_norm.bottom_hover_transparency

        updater_cfg := (this.config_obj.Has("Updater") && Type(this.config_obj["Updater"]) == "Map")
            ? this.config_obj["Updater"] : Map()
        this.Updater_Enabled := updater_cfg.Has("Enabled") ? this.ToBoolInt(updater_cfg["Enabled"], 1) : 1
        this.Updater_Channel := updater_cfg.Has("Channel") ? String(updater_cfg["Channel"]) : "Release"

        ; 启动选项：全新配置默认关闭；并以系统实时状态兜底（外部删除快捷方式/关闭自启后自动视为未开启）
        gen_cfg := this.config_obj.Has("General") && Type(this.config_obj["General"]) == "Map"
            ? this.config_obj["General"] : Map()
        startup_cfg_on := gen_cfg.Has("Startup") ? this.ToBoolInt(gen_cfg["Startup"], 0) : 0
        desktop_cfg_on := gen_cfg.Has("DesktopShortcut") ? this.ToBoolInt(gen_cfg["DesktopShortcut"], 0) : 0
        this.Startup_Enabled := (startup_cfg_on && StartupManager.IsEnabled()) ? 1 : 0
        this.DesktopShortcut_Enabled := (desktop_cfg_on && FileExist(A_Desktop "\UCLC.lnk")) ? 1 : 0
        this.Updater_LastCheckTime := StateManager.Get("LastCheckTime", "")
        if (this.Updater_LastCheckTime == "" && updater_cfg.Has("LastCheckTime")) {
            this.Updater_LastCheckTime := updater_cfg["LastCheckTime"]
        }
        this.Updater_SkippedVersion := updater_cfg.Has("SkippedVersion") ?
            String(updater_cfg["SkippedVersion"]) : ""

        actions_cfg := (this.config_obj.Has("Actions") && Type(this.config_obj["Actions"]) == "Map")
            ? this.config_obj["Actions"] : Map()
        this.Actions_States := Map()
        if (actions_cfg.Has("States") && Type(actions_cfg["States"]) == "Map") {
            for ak, av in actions_cfg["States"]
                this.Actions_States[String(ak)] := this.ToBoolInt(av, 0)
        }
        this.Actions_Disabled := []
        if (actions_cfg.Has("Disabled") && Type(actions_cfg["Disabled"]) == "Array") {
            for item in actions_cfg["Disabled"] {
                if !IsObject(item) && Trim(String(item)) != ""
                    this.Actions_Disabled.Push(Trim(String(item)))
            }
        }
        ea_cfg := (this.config_obj.Has("EdgeAdvisor") && Type(this.config_obj["EdgeAdvisor"]) == "Map")
            ? this.config_obj["EdgeAdvisor"] : Map()
        this._ApplyEdgeAdvisorNorm(this.NormalizeEdgeAdvisorConfig(ea_cfg))
    }

    static SaveUpdaterConfig(key, value) {
        if (key == "LastCheckTime") {
            this.Updater_LastCheckTime := value
            StateManager.Set("LastCheckTime", value)
            return
        }
        if (Type(this.config_obj) != "Map")
            this.config_obj := Map()
        had_updater := this.config_obj.Has("Updater")
        prev_updater := had_updater ? this._DeepClone(this.config_obj["Updater"]) : ""
        prev_enabled := this.Updater_Enabled
        prev_channel := this.Updater_Channel
        prev_skipped := this.Updater_SkippedVersion
        if (!this.config_obj.Has("Updater") || Type(this.config_obj["Updater"]) != "Map")
            this.config_obj["Updater"] := Map()
        this.config_obj["Updater"][key] := value

        if (key == "Enabled")
            this.Updater_Enabled := this.ToBoolInt(value, 0)
        else if (key == "Channel")
            this.Updater_Channel := value
        else if (key == "SkippedVersion")
            this.Updater_SkippedVersion := value

        try {
            if (this._CoreBridgeReady())
                this.SaveConfigPatch("Updater", Map(key, value))
            else
                this.FlushConfig()
        } catch Error as err {
            if (had_updater)
                this.config_obj["Updater"] := prev_updater
            else
                this.config_obj.Delete("Updater")
            this.Updater_Enabled := prev_enabled
            this.Updater_Channel := prev_channel
            this.Updater_SkippedVersion := prev_skipped
            throw err
        }
        return true
    }

    static _atomic_write(filepath, content) {
        if (Trim(String(filepath)) == "")
            throw Error("文件原子写入失败: 文件路径为空")
        SplitPath(String(filepath), , &parent_dir)
        if (parent_dir != "" && !DirExist(parent_dir)) {
            try {
                DirCreate(parent_dir)
            } catch Error as err {
                throw Error("文件原子写入失败: 无法创建目录 " parent_dir " - " err.Message)
            }
        }
        tmp_path := filepath . ".tmp"
        bak_path := filepath . ".bak"
        if FileExist(tmp_path) {
            try FileDelete(tmp_path)
        }
        f := 0
        write_ok := false
        try {
            try {
                f := FileOpen(tmp_path, "w", "UTF-8-RAW")
                if (!IsObject(f))
                    throw Error("无法打开临时文件: " tmp_path)
                f.Write(content)
                f.Close()
                f := 0
                write_ok := true
            } finally {
                if IsObject(f) {
                    try f.Close()
                }
                if (!write_ok && FileExist(tmp_path)) {
                    try FileDelete(tmp_path)
                }
            }
        } catch Error as err {
            throw Error("文件原子写入失败: " err.Message)
        }
        has_orig := FileExist(filepath) ? true : false
        if (has_orig) {
            try {
                FileCopy(filepath, bak_path, 1)
            } catch Error as err {
                if FileExist(tmp_path) {
                    try FileDelete(tmp_path)
                }
                throw Error("文件原子写入失败: 无法备份原文件 - " err.Message)
            }
        }
        try {
            FileMove(tmp_path, filepath, 1)
            return true
        } catch Error as err {
            if (has_orig && FileExist(bak_path)) {
                try FileCopy(bak_path, filepath, 1)
            }
            if FileExist(tmp_path) {
                try FileDelete(tmp_path)
            }
            throw Error("文件原子写入失败: " err.Message)
        }
    }

    static FlushConfig() {
        if (this._CoreBridgeReady())
            return true
        if (this.config_obj.Has("Updater") && Type(this.config_obj["Updater"]) == "Map" && this.config_obj["Updater"].Has("LastCheckTime")) {
            this.config_obj["Updater"].Delete("LastCheckTime")
        }
        if (this.IsUsingCustomConfigDir()) {
            sync_path := this.config_json_path
            if (sync_path == "")
                sync_path := this.ConfigDir "\config.json"
            this._atomic_write(sync_path, JSON.stringify(this._ExtractSyncConfig(this.config_obj)))
            this._atomic_write(this.DefaultConfigDir "\config.json", JSON.stringify(this._ExtractLocalConfig(this.config_obj)))
        } else {
            this._atomic_write(this.DefaultConfigDir "\config.json", JSON.stringify(this.config_obj))
        }
        return true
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
        if (this._CoreBridgeReady() && HasMethod(this._core_bridge, "SaveCommands")) {
            res := ""
            bridge_err_msg := ""
            try {
                res := this._core_bridge.SaveCommands(this.commands_obj)
            } catch Error as bridge_err {
                bridge_err_msg := bridge_err.Message
            }
            if IsObject(res) && HasProp(res, "ok") && res.ok && !(HasProp(res, "fallback") && res.fallback) {
                this.StripEmptyCommandKeys(this.commands_obj)
                this.RebuildCommandIndexes()
                return true
            }
            err_msg := bridge_err_msg
            if (err_msg == "" && IsObject(res) && HasProp(res, "error"))
                err_msg := String(res.error)
            if (err_msg == "")
                err_msg := "CoreBridge SaveCommands failed"
            throw Error("核心保存命令失败: " . err_msg)
        }
        payload := this._DeepClone(this.commands_obj)
        this.StripEmptyCommandKeys(payload)
        this._atomic_write(this.commands_json_path, JSON.stringify(payload))
        this.StripEmptyCommandKeys(this.commands_obj)
        this.RebuildCommandIndexes()
        return true
    }

    static GetCommandsFilename(cfg := "") {
        target_cfg := (Type(cfg) == "Map") ? cfg : this.config_obj
        name := "commands.json"
        if (Type(target_cfg) == "Map" && target_cfg.Has("UserConf") && Type(target_cfg["UserConf"]) == "Map" && target_cfg["UserConf"].Has("命令配置")) {
            cand := Trim(String(target_cfg["UserConf"]["命令配置"]))
            cand := StrReplace(cand, "/", "\")
            if (cand != "" && !InStr(cand, "\") && !InStr(cand, ":") && !InStr(cand, ".."))
                name := cand
        }
        return name
    }

    static HasExistingConfigFiles(dir_path) {
        norm := this.NormalizeDirPath(dir_path)
        cmd_file := this.GetCommandsFilename()
        has_cfg := (norm != "" && FileExist(norm "\config.json")) ? true : false
        has_cmd := (norm != "" && FileExist(norm "\" cmd_file)) ? true : false
        if (!has_cmd && cmd_file != "commands.json" && norm != "" && FileExist(norm "\commands.json"))
            has_cmd := true
        return {has_config: has_cfg, has_commands: has_cmd, commands_file: cmd_file}
    }

    static SaveConfigDir(new_dir, conflict_mode := "load") {
        new_dir := this.NormalizeDirPath(new_dir)
        if (new_dir == "")
            new_dir := this.NormalizeDirPath(this.DefaultConfigDir)
        if !DirExist(new_dir) {
            try DirCreate(new_dir)
        }
        if !DirExist(new_dir)
            throw Error("无法创建自定义目标目录: " new_dir)

        old_dir := this.ConfigDir
        old_cfg_path := this.config_json_path
        old_cmd_path := this.commands_json_path
        old_cfg_obj := this._DeepClone(this.config_obj)
        old_cmd_obj := this._DeepClone(this.commands_obj)

        if (old_dir != "" && this.PathsEqual(new_dir, old_dir))
            return true

        is_default := this.PathsEqual(new_dir, this.DefaultConfigDir)
        cmd_file := this.GetCommandsFilename()
        target_cfg_path := new_dir "\config.json"
        target_cmd_path := new_dir "\" cmd_file
        existing := this.HasExistingConfigFiles(new_dir)

        try {
            if (Type(this.config_obj) != "Map")
                this.config_obj := Map()
            if (!this.config_obj.Has("UserConf") || Type(this.config_obj["UserConf"]) != "Map")
                this.config_obj["UserConf"] := Map()

            mode := StrLower(Trim(String(conflict_mode)))
            if (mode == "auto")
                mode := (existing.has_config || existing.has_commands) ? "load" : "migrate"

            if (this._CoreBridgeReady() && HasMethod(this._core_bridge, "PatchConfig")) {
                if (mode == "load") {
                    res := ""
                    bridge_err_msg := ""
                    try {
                        res := this._core_bridge.PatchConfig("", Map("config_dir", is_default ? "" : new_dir))
                    } catch Error as bridge_err {
                        bridge_err_msg := bridge_err.Message
                    }
                    if (!IsObject(res) || !(HasProp(res, "ok") && res.ok) || (HasProp(res, "fallback") && res.fallback)) {
                        err_msg := bridge_err_msg
                        if (err_msg == "" && IsObject(res) && HasProp(res, "error"))
                            err_msg := String(res.error)
                        if (err_msg == "")
                            err_msg := "CoreBridge PatchConfig failed"
                        throw Error("核心切换配置目录失败: " . err_msg)
                    }
                    this.Init()
                    if IsSet(FeatureMatcher)
                        FeatureMatcher.InitFromConfig()
                    return true
                }
                bundle := this._BuildCoreSyncBundleFromLegacy(this._ExtractSyncConfig(this.config_obj))
                res := ""
                bridge_err_msg := ""
                try {
                    res := this._core_bridge.PatchConfig(bundle.sync, Map("config_dir", is_default ? "" : new_dir), bundle.replace)
                } catch Error as bridge_err {
                    bridge_err_msg := bridge_err.Message
                }
                if (!IsObject(res) || !(HasProp(res, "ok") && res.ok) || (HasProp(res, "fallback") && res.fallback)) {
                    err_msg := bridge_err_msg
                    if (err_msg == "" && IsObject(res) && HasProp(res, "error"))
                        err_msg := String(res.error)
                    if (err_msg == "")
                        err_msg := "CoreBridge PatchConfig failed"
                    throw Error("核心切换配置目录失败: " . err_msg)
                }
                if (Type(this.commands_obj) == "Map" && HasMethod(this._core_bridge, "SaveCommands")) {
                    cmd_res := ""
                    cmd_err_msg := ""
                    try {
                        cmd_res := this._core_bridge.SaveCommands(this.commands_obj)
                    } catch Error as cmd_err {
                        cmd_err_msg := cmd_err.Message
                    }
                    if (!IsObject(cmd_res) || !(HasProp(cmd_res, "ok") && cmd_res.ok) || (HasProp(cmd_res, "fallback") && cmd_res.fallback)) {
                        err_msg := cmd_err_msg
                        if (err_msg == "" && IsObject(cmd_res) && HasProp(cmd_res, "error"))
                            err_msg := String(cmd_res.error)
                        if (err_msg == "")
                            err_msg := "CoreBridge SaveCommands failed"
                        throw Error("核心切换配置目录失败: " . err_msg)
                    }
                }
                this.Init()
                if IsSet(FeatureMatcher)
                    FeatureMatcher.InitFromConfig()
                return true
            }

            if (mode == "migrate" || mode == "overwrite") {
                ; 写目标目录配置与命令（目标已存在时 _atomic_write 自动保留 .bak）
                if (is_default) {
                    full_cfg := this._DeepClone(this.config_obj)
                    full_cfg["UserConf"]["配置目录"] := ""
                    this._atomic_write(target_cfg_path, JSON.stringify(full_cfg))
                } else {
                    sync_cfg := this._ExtractSyncConfig(this.config_obj)
                    this._atomic_write(target_cfg_path, JSON.stringify(sync_cfg))
                }

                if (old_cmd_path != "" && !this.PathsEqual(old_cmd_path, target_cmd_path)) {
                    if FileExist(old_cmd_path) {
                        cmd_text := FileRead(old_cmd_path, "UTF-8")
                        this._atomic_write(target_cmd_path, cmd_text)
                    } else if (Type(this.commands_obj) == "Map") {
                        this._atomic_write(target_cmd_path, JSON.stringify(this.commands_obj))
                    }
                }

                this.config_obj["UserConf"]["配置目录"] := is_default ? "" : new_dir
                this.ConfigDir := new_dir
                this.config_json_path := target_cfg_path
                this.commands_json_path := target_cmd_path
                this.FlushConfig()
                this.RebuildCommandIndexes()
                if IsSet(FeatureMatcher)
                    FeatureMatcher.InitFromConfig()
            } else {
                ; load 模式：不覆盖目标目录现有文件，仅更新本机指针后完整重载
                local_cfg := this._ExtractLocalConfig(this.config_obj)
                if (!local_cfg.Has("UserConf") || Type(local_cfg["UserConf"]) != "Map")
                    local_cfg["UserConf"] := Map()
                local_cfg["UserConf"]["配置目录"] := is_default ? "" : new_dir
                if (is_default) {
                    full_local := this._DeepClone(this.config_obj)
                    full_local["UserConf"]["配置目录"] := ""
                    this._atomic_write(this.DefaultConfigDir "\config.json", JSON.stringify(full_local))
                } else {
                    this._atomic_write(this.DefaultConfigDir "\config.json", JSON.stringify(local_cfg))
                }
                this.ConfigDir := new_dir
                this.config_json_path := target_cfg_path
                this.commands_json_path := target_cmd_path
                this.Init()
                if IsSet(FeatureMatcher)
                    FeatureMatcher.InitFromConfig()
            }
            return true
        } catch Error as err {
            this.ConfigDir := old_dir
            this.config_json_path := old_cfg_path
            this.commands_json_path := old_cmd_path
            this.config_obj := old_cfg_obj
            this.commands_obj := old_cmd_obj
            try this.RebuildCommandIndexes()
            throw Error("切换配置目录失败: " err.Message)
        }
    }

    static ExportConfig(target_dir) {
        target_dir := this.NormalizeDirPath(target_dir)
        if (target_dir == "")
            return false
        if (this.ConfigDir != "" && this.PathsEqual(target_dir, this.ConfigDir))
            throw Error("不能导出到当前配置目录本身！")
        if !DirExist(target_dir) {
            try DirCreate(target_dir)
        }
        if !DirExist(target_dir)
            throw Error("无法创建或访问目标备份目录: " target_dir)

        cmd_file := this.GetCommandsFilename()
        exported_cfg := false
        exported_cmd := false

        ; 绝不强刷活内存：仅导出已落盘内容（config 剥离本机专属字段）
        if (this.config_json_path != "" && FileExist(this.config_json_path)) {
            src_cfg := this._LoadJsonFileStrict(this.config_json_path, "config.json", false, "Map")
            sync_cfg := this._ExtractSyncConfig(src_cfg)
            this._atomic_write(target_dir "\config.json", JSON.stringify(sync_cfg))
            exported_cfg := true
        }
        if (this.commands_json_path != "" && FileExist(this.commands_json_path)) {
            cmd_text := FileRead(this.commands_json_path, "UTF-8")
            this._atomic_write(target_dir "\" cmd_file, cmd_text)
            exported_cmd := true
        }
        if (!exported_cfg && !exported_cmd)
            throw Error("当前配置目录中没有可导出的已落盘配置文件！")
        return {ok: true, exported_config: exported_cfg, exported_commands: exported_cmd, commands_file: cmd_file}
    }

    static ImportConfig(source_dir) {
        source_dir := this.NormalizeDirPath(source_dir)
        if (source_dir == "" || !DirExist(source_dir))
            throw Error("指定的备份目录不存在！")
        if (this.ConfigDir != "" && this.PathsEqual(source_dir, this.ConfigDir))
            throw Error("不能从当前配置目录本身导入！")

        cmd_file := this.GetCommandsFilename()
        src_cfg_path := source_dir "\config.json"
        src_cmd_path := source_dir "\" cmd_file
        if (!FileExist(src_cmd_path) && cmd_file != "commands.json" && FileExist(source_dir "\commands.json"))
            src_cmd_path := source_dir "\commands.json"

        has_config := FileExist(src_cfg_path) ? true : false
        has_commands := FileExist(src_cmd_path) ? true : false
        if (!has_config && !has_commands)
            throw Error("在目录 [" source_dir "] 中未发现 config.json 或 " cmd_file "！")

        ; 先全量严格校验再落盘，避免半覆盖或损坏现场
        src_cfg := ""
        src_cmds := ""
        if (has_config)
            src_cfg := this._LoadJsonFileStrict(src_cfg_path, "导入的 config.json", false, "Map")
        if (has_commands)
            src_cmds := this._LoadJsonFileStrict(src_cmd_path, "导入的 " cmd_file, false, "Map")

        if (this._CoreBridgeReady() && HasMethod(this._core_bridge, "PatchConfig")) {
            if (has_config) {
                bundle := this._BuildCoreSyncBundleFromLegacy(this._ExtractSyncConfig(src_cfg))
                res := ""
                bridge_err_msg := ""
                try {
                    res := this._core_bridge.PatchConfig(bundle.sync, "", bundle.replace)
                } catch Error as bridge_err {
                    bridge_err_msg := bridge_err.Message
                }
                if (!IsObject(res) || !(HasProp(res, "ok") && res.ok) || (HasProp(res, "fallback") && res.fallback)) {
                    err_msg := bridge_err_msg
                    if (err_msg == "" && IsObject(res) && HasProp(res, "error"))
                        err_msg := String(res.error)
                    if (err_msg == "")
                        err_msg := "CoreBridge PatchConfig failed"
                    throw Error("导入配置写入核心失败: " . err_msg)
                }
            }
            if (has_commands && HasMethod(this._core_bridge, "SaveCommands")) {
                cmd_res := ""
                cmd_err_msg := ""
                try {
                    cmd_res := this._core_bridge.SaveCommands(src_cmds)
                } catch Error as cmd_err {
                    cmd_err_msg := cmd_err.Message
                }
                if (!IsObject(cmd_res) || !(HasProp(cmd_res, "ok") && cmd_res.ok) || (HasProp(cmd_res, "fallback") && cmd_res.fallback)) {
                    err_msg := cmd_err_msg
                    if (err_msg == "" && IsObject(cmd_res) && HasProp(cmd_res, "error"))
                        err_msg := String(cmd_res.error)
                    if (err_msg == "")
                        err_msg := "CoreBridge SaveCommands failed"
                    throw Error("导入命令写入核心失败: " . err_msg)
                }
            }
            this.Init()
            if IsSet(FeatureMatcher)
                FeatureMatcher.InitFromConfig()
            return {ok: true, imported_config: has_config, imported_commands: has_commands, commands_file: cmd_file}
        }

        merged_cfg_text := ""
        cmd_text := ""
        if (has_config) {
            if (this.IsUsingCustomConfigDir()) {
                merged_cfg_text := JSON.stringify(this._ExtractSyncConfig(src_cfg))
            } else {
                local_layer := this._ExtractLocalConfig(this.config_obj)
                merged_cfg := this._MergeConfigLayers(src_cfg, local_layer)
                merged_cfg_text := JSON.stringify(merged_cfg)
            }
        }
        if (has_commands)
            cmd_text := FileRead(src_cmd_path, "UTF-8")

        wrote_cfg := false
        try {
            if (has_config) {
                this._atomic_write(this.config_json_path, merged_cfg_text)
                wrote_cfg := true
            }
            if (has_commands) {
                this._atomic_write(this.commands_json_path, cmd_text)
            }
        } catch Error as err {
            if (wrote_cfg && FileExist(this.config_json_path ".bak")) {
                try FileCopy(this.config_json_path ".bak", this.config_json_path, 1)
            }
            throw Error("导入配置写入失败: " err.Message)
        }

        this.Init()
        if IsSet(FeatureMatcher)
            FeatureMatcher.InitFromConfig()
        return {ok: true, imported_config: has_config, imported_commands: has_commands, commands_file: cmd_file}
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

    static _power_input_cache := Map()

    static _find_edit_in_window(win_hwnd) {
        try {
            status_bar_hwnd := ControlGetHwnd("msctls_statusbar321", win_hwnd)
            for ctrl in WinGetControls(status_bar_hwnd) {
                if InStr(StrLower(ctrl), "edit") {
                    return ControlGetHwnd(ctrl, status_bar_hwnd)
                }
            }
        }
        return 0
    }

    static get_power_input_edit_hwnd() {
        active_hwnd := WinExist("A")
        if (!active_hwnd)
            return false

        root_hwnd := DllCall("GetAncestor", "Ptr", active_hwnd, "UInt", 2, "Ptr") ; GA_ROOT = 2
        if (!root_hwnd)
            root_hwnd := active_hwnd

        ; O(1) 句柄缓存命中：避免每次按空格枚举全部状态栏子控件
        if (this._power_input_cache.Has(root_hwnd)) {
            cached := this._power_input_cache[root_hwnd]
            if (cached && DllCall("IsWindow", "Ptr", cached) && DllCall("IsWindowVisible", "Ptr", cached)) {
                return cached
            }
            this._power_input_cache.Delete(root_hwnd)
        }

        edit_hwnd := this._find_edit_in_window(active_hwnd)
        if (!edit_hwnd && root_hwnd != active_hwnd && WinExist("ahk_id " . root_hwnd . " ahk_group GroupCATIA")) {
            edit_hwnd := this._find_edit_in_window(root_hwnd)
        }

        ; 严格按同进程 PID 回退，杜绝双开 CATIA 实例串台
        if (!edit_hwnd) {
            try {
                active_pid := WinGetPID(active_hwnd)
                if (active_pid) {
                    main_hwnd := WinExist("ahk_group GroupCATIA ahk_pid " . active_pid)
                    if (main_hwnd)
                        edit_hwnd := this._find_edit_in_window(main_hwnd)
                }
            }
        }

        if (edit_hwnd) {
            if (this._power_input_cache.Count > 16)
                this._power_input_cache.Clear()
            this._power_input_cache[root_hwnd] := edit_hwnd
            return edit_hwnd
        }
        return false
    }

    /**
     * 检查键盘焦点是否位于非 Power-Input 的其他编辑框（如结构树重命名、内嵌搜索框）
     */
    static is_focus_in_other_edit(power_input_hwnd) {
        try {
            focused_hwnd := ControlGetFocus("A")
            if (!focused_hwnd || focused_hwnd == power_input_hwnd)
                return false
            cls := StrLower(WinGetClass("ahk_id " . focused_hwnd))
            return (cls == "edit" || InStr(cls, "richedit"))
        }
        return false
    }
}

class KeyboardController {
    static modifiers := ["LAlt", "RAlt", "LCtrl", "RCtrl", "LShift", "RShift", "LWin", "RWin"]
    static modifier_vks := [0x10, 0x11, 0x12, 0xA0, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5, 0x5B, 0x5C]
    static is_healing := false
    static _stripped_session_active := false
    static _self_elevated := -1

    /**
     * 判断当前 UCLC 进程是否处于管理员权限（缓存结果）
     */
    static _is_self_elevated() {
        if (this._self_elevated != -1)
            return this._self_elevated
        this._self_elevated := A_IsAdmin ? 1 : 0
        return this._self_elevated
    }

    /**
     * UIPI 守卫：检测当前前台窗口是否属于高权限（管理员）进程
     * 低权限进程向高权限前台窗口发 SendInput 会被系统静默丢弃，跳过无效自愈与刷盘
     */
    static is_foreground_elevated() {
        if (this._is_self_elevated())
            return false
        try {
            pid := WinGetPID("A")
            if (!pid)
                return false
            ; PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
            hProc := DllCall("OpenProcess", "UInt", 0x1000, "Int", 0, "UInt", pid, "Ptr")
            if (!hProc) {
                return (A_LastError == 5) ; ERROR_ACCESS_DENIED => 高完整性受保护进程
            }
            try {
                hToken := 0
                ; TOKEN_QUERY = 0x0008
                if DllCall("Advapi32\OpenProcessToken", "Ptr", hProc, "UInt", 0x0008, "Ptr*", &hToken, "Int") {
                    try {
                        buf := Buffer(4, 0)
                        retLen := 0
                        ; TokenElevation = 20
                        if DllCall("Advapi32\GetTokenInformation", "Ptr", hToken, "Int", 20, "Ptr", buf.Ptr, "UInt", 4, "UInt*", &retLen, "Int") {
                            return (NumGet(buf, 0, "UInt") != 0)
                        }
                    } finally {
                        DllCall("CloseHandle", "Ptr", hToken)
                    }
                }
            } finally {
                DllCall("CloseHandle", "Ptr", hProc)
            }
        }
        return false
    }

    /**
     * 获取当前物理或逻辑处于按下态的修饰键列表
     */
    static get_active_modifiers() {
        active := []
        for k in this.modifiers {
            if (GetKeyState(k, "P") || GetKeyState(k))
                active.Push(k)
        }
        return active
    }

    /**
     * 快速判定当前是否存在任意激活态修饰键
     */
    static has_any_active_modifier() {
        for k in this.modifiers {
            if (GetKeyState(k, "P") || GetKeyState(k))
                return true
        }
        return false
    }

    /**
     * 精准按需释放指定修饰键集合（绝不无脑广播无关修饰键）
     */
    static release_modifiers_targeted(keys) {
        if (keys.Length == 0)
            return
        release_str := ""
        need_mask := false
        for k in keys {
            release_str .= "{" . k . " Up}"
            if (InStr(k, "Alt") || InStr(k, "Win"))
                need_mask := true
        }
        EventFlightRecorder.log("SEND_ENTER", "release_targeted: " . release_str)
        mask := need_mask ? "{vk07}" : ""
        SendInput "{Blind}" mask release_str
    }

    /**
     * 强制释放所有修饰键（兼容保留，仅用于紧急手动清场）
     */
    static force_release_all() {
        EventFlightRecorder.log("SEND_ENTER", "force_release_all executed")
        SendInput "{Blind}{vk07}{LAlt Up}{RAlt Up}{LCtrl Up}{RCtrl Up}{LShift Up}{RShift Up}{LWin Up}{RWin Up}"
    }

    /**
     * 统一注册全局防粘滞与透传热键（移除周期性强制重挂钩子致盲）
     */
    static register_anti_sticky_hotkeys() {
        try {
            ; 修复 RAlt & RButton 未注册组合导致的 RAlt 粘滞
            Hotkey(">!RButton", (*) => SendInput("{RButton}"))

            ; 1. 物理抬起监听：记录隔离期中断屏障并延迟 10ms 做差分自愈
            for k in this.modifiers {
                Hotkey("~*" . k . " Up", ObjBindMethod(this, "on_key_up", k))
            }

            ; 2. 全局状态自愈探针：在用户点击鼠标时扫描物理/逻辑不一致状态
            Hotkey("~*LButton", (*) => this.heal_sticky_state("LButton"))
            Hotkey("~*RButton", (*) => this.heal_sticky_state("RButton"))

            ; 3. 轻量化只读状态看门狗：每 5 秒仅做差分自愈，严禁调用 InstallKeybdHook(true, true) 强拆重挂
            SetTimer(() => this.watchdog_check(), 5000)
        } catch Error as e {
            Logger.info("注册防粘滞热键失败：" . e.Message)
        }
    }

    /**
     * 修饰键物理抬起回调：刷新物理剥离会话标志 + 10ms 沉淀后差分自愈
     */
    static on_key_up(key, *) {
        if (this._stripped_session_active)
            this.is_stripped_modifier_held()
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
     * 全局状态自愈探针：全量检测物理与逻辑状态的不一致性（含 UIPI 权限守卫）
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
                }
            }
            if (release_str != "") {
                ; 若当前前台为高权限管理员窗口，低权限 SendInput 会被 UIPI 静默丢弃，跳过无效自愈与刷盘
                if (this.is_foreground_elevated()) {
                    EventFlightRecorder.log("ANOMALY", "DEFERRED_UIPI: " . release_str . ", trigger: " . trigger_source)
                    return
                }
                EventFlightRecorder.log("ANOMALY", "STUCK: " . release_str . ", trigger: " . trigger_source)
                EventFlightRecorder.dump("AUTO_ANOMALY")
                mask := need_mask ? "{vk07}" : ""
                SendInput "{Blind}" mask release_str
            }
        } finally {
            this.is_healing := false
        }
    }

    /**
     * 轻量看门狗：仅执行差分自愈，严禁强拆重挂底层钩子
     */
    static watchdog_check() {
        if A_IsSuspended
            return
        this.heal_sticky_state("Watchdog")
    }

    /**
     * 判定当前是否处于“逻辑修饰键已被单向剥离、但手指仍物理按住修饰键”的连击会话中
     * 平时 _stripped_session_active == false，单次布尔短路零开销
     */
    static is_stripped_modifier_held() {
        if (!this._stripped_session_active)
            return false
        for k in this.modifiers {
            if GetKeyState(k, "P")
                return true
        }
        this._stripped_session_active := false
        return false
    }

    /**
     * 单向修饰键剥离器（Never-Synthesize-Down + QS_INPUT 防超车排空）：
     * 1. 仅对当前逻辑处于按下态的修饰键发送 {Up}，全生命周期严禁向系统注入任何合成 {Mod Down}！
     * 2. 消除 Win32 GetMessage 优先级倒挂：QS_POSTMESSAGE (优先级 2) 高于 QS_INPUT (SendInput, 优先级 3)。
     *    仅在首发实际剥离了修饰键时，让渡 12ms 供 CATIA 泵出 QS_INPUT 中的 {Mod Up}，并同步抹零线程局部 afKeyState，
     *    彻底杜绝 PostMessageW(VK_RETURN) 插队超车被识别为 Alt+Enter。
     * 3. Space 别名模式、单键热键及物理死按修饰键的第 2~N 次连击，因 logic_down 为 0，0ms 零 SendInput 直接瞬发！
     */
    static strip_active_modifiers_unidirectional(target_hwnd := 0) {
        logic_down := []
        any_phys := false
        release_str := ""
        need_mask := false

        for k in this.modifiers {
            p := GetKeyState(k, "P")
            l := GetKeyState(k)
            if (p)
                any_phys := true
            if (l) {
                logic_down.Push(k)
                release_str .= "{" . k . " Up}"
                if (InStr(k, "Alt") || InStr(k, "Win"))
                    need_mask := true
            }
        }

        if (any_phys)
            this._stripped_session_active := true

        if (logic_down.Length == 0)
            return 0

        mask := need_mask ? "{vk07}" : ""
        SendInput "{Blind}" . mask . release_str

        ; 1. 等待全局 AsyncKeyState 清零
        t0 := A_TickCount
        loop {
            still_down := false
            for k in logic_down {
                if GetKeyState(k) {
                    still_down := true
                    break
                }
            }
            if (!still_down || (A_TickCount - t0) >= 25)
                break
            Sleep 1
        }

        ; 2. 队列排空让渡：防止随后 PostMessageW (QS_POSTMESSAGE) 超车抢在 QS_INPUT 的 {Mod Up} 之前被 CATIA GetMessage 取出
        drain_ms := 15
        try {
            if (AppSettings.config_obj.Has("通用") && AppSettings.config_obj["通用"].Has("AntiStickyDelay")) {
                cfg_ms := Integer(AppSettings.config_obj["通用"]["AntiStickyDelay"])
                if (cfg_ms > 0)
                    drain_ms := cfg_ms
            }
        }
        Sleep drain_ms

        ; 3. 双保险：此时全局逻辑位已归 0，同步将目标 UI 线程局部 256B afKeyState 修饰位强制抹零
        if (target_hwnd) {
            ahk_tid := DllCall("GetCurrentThreadId", "UInt")
            catia_tid := DllCall("GetWindowThreadProcessId", "Ptr", target_hwnd, "UInt*", 0, "UInt")
            if (catia_tid && ahk_tid != catia_tid) {
                if DllCall("AttachThreadInput", "UInt", ahk_tid, "UInt", catia_tid, "Int", 1, "Int") {
                    try {
                        clean_state := Buffer(256, 0)
                        DllCall("GetKeyboardState", "Ptr", clean_state.Ptr, "Int")
                        for vk in this.modifier_vks {
                            NumPut("UChar", NumGet(clean_state, vk, "UChar") & 0x7F, clean_state, vk)
                        }
                        DllCall("SetKeyboardState", "Ptr", clean_state.Ptr, "Int")
                    } finally {
                        DllCall("AttachThreadInput", "UInt", ahk_tid, "UInt", catia_tid, "Int", 0, "Int")
                    }
                }
            }
        }

        elapsed := A_TickCount - t0
        EventFlightRecorder.log("SEND_ENTER", "StripUnidirectional: " . release_str . " total_drain=" . elapsed . "ms")
        return logic_down.Length
    }

    /**
     * [备选留存 · 方案 B] 同队列原子 FIFO 提交引擎（默认未启用，仅当 config.json -> 通用 -> EnterMode = "scheme_b" 时激活）：
     * - ControlFocus 聚焦输入框后，通过单次 SendInput 将 {Mod Up} 与 {Enter} 压入同一 QS_INPUT 硬件队列，内核级 FIFO 绝对保序
     * - 实测因跨进程 ControlFocus 含 WM_KILLFOCUS/WM_SETFOCUS 同步往返（~20ms+），作为备选架构留存，默认实装更快的方案 A
     */
    static send_enter_same_queue_fifo(hwnd) {
        if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd))
            return false

        rel_str := ""
        need_mask := false
        stripped := 0

        for k in this.modifiers {
            if GetKeyState(k, "P")
                this._stripped_session_active := true
            if GetKeyState(k) {
                rel_str .= "{" . k . " Up}"
                stripped += 1
                if (InStr(k, "Alt") || InStr(k, "Win"))
                    need_mask := true
            }
        }

        try ControlFocus(hwnd)
        SendInput "{Blind}" . (need_mask ? "{vk07}" : "") . rel_str . "{Enter}"
        EventFlightRecorder.log("SEND_ENTER", "SameQueueFIFO_SchemeB(stripped=" . stripped . ")")
        return true
    }

    /**
     * [默认实装 · 方案 A] 零粘滞 Power-Input 回车直驱引擎：
     * - 单向剥离逻辑修饰键 + QS_INPUT 排空防超车（杜绝 Alt+Enter 属性弹窗，不切焦点，首发 ~15ms，Space/连击 ~1ms）
     * - 纯 PostMessageW 投递 VK_RETURN（0ms postSleep，永不回补 {Mod Down}，物理法则级 0% 粘滞）
     */
    static send_enter_direct_zero_global(hwnd) {
        if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd))
            return false

        ; 默认 100% 实装方案 A；仅当显式配置 EnterMode="scheme_b" 时路由至留存的方案 B
        try {
            if (AppSettings.config_obj.Has("通用") && AppSettings.config_obj["通用"].Has("EnterMode")
                && StrLower(AppSettings.config_obj["通用"]["EnterMode"]) == "scheme_b") {
                return this.send_enter_same_queue_fifo(hwnd)
            }
        }

        static LPARAM_ENTER_DOWN := 0x001C0001
        static LPARAM_ENTER_UP   := 0xC01C0001

        stripped := this.strip_active_modifiers_unidirectional(hwnd)

        ok1 := DllCall("PostMessageW", "Ptr", hwnd, "UInt", 0x0100, "UPtr", 0x0D, "Ptr", LPARAM_ENTER_DOWN, "Int")
        ok2 := DllCall("PostMessageW", "Ptr", hwnd, "UInt", 0x0101, "UPtr", 0x0D, "Ptr", LPARAM_ENTER_UP,   "Int")
        EventFlightRecorder.log("SEND_ENTER", "DirectPostEnter_SchemeA(stripped=" . stripped . ") ok=" . (ok1 && ok2))
        return (ok1 && ok2)
    }
}

/**
 * 物理修饰态热键路由器（适配 commands.json 的 AHK 标准热键串）：
 * 当组合热键（如 !Q）首发单向剥离逻辑修饰键后，用户保持物理按住 Alt 连击 Q, Q, Q 时，
 * 基于真实硬件状态 GetKeyState(..., "P") 进行 O(1) 主键分发，无需回补任何合成 {Mod Down}。
 */
class PhysicalHotkeyRouter {
    static base_map := Map()

    static parse_hotkey(hk_str) {
        s := Trim(hk_str)
        if (s == "" || InStr(s, "&") || InStr(StrLower(s), " up"))
            return false

        req := {
            raw: hk_str,
            alt: 0,   ; 0=禁止, 1=任意Alt, 2=LAlt, 3=RAlt
            ctrl: 0,  ; 0=禁止, 1=任意Ctrl, 2=LCtrl, 3=RCtrl
            shift: 0, ; 0=禁止, 1=任意Shift, 2=LShift, 3=RShift
            win: 0,   ; 0=禁止, 1=任意Win, 2=LWin, 3=RWin
            base_key: "",
            mod_count: 0
        }

        i := 1
        len := StrLen(s)
        side := 0 ; 0=any, 2=left(<), 3=right(>)
        while (i <= len) {
            ch := SubStr(s, i, 1)
            if (ch == "$" || ch == "~" || ch == "*") {
                i += 1
            } else if (ch == "<") {
                side := 2
                i += 1
            } else if (ch == ">") {
                side := 3
                i += 1
            } else if (ch == "!") {
                req.alt := side ? side : 1
                req.mod_count += 1
                side := 0
                i += 1
            } else if (ch == "^") {
                req.ctrl := side ? side : 1
                req.mod_count += 1
                side := 0
                i += 1
            } else if (ch == "+") {
                req.shift := side ? side : 1
                req.mod_count += 1
                side := 0
                i += 1
            } else if (ch == "#") {
                req.win := side ? side : 1
                req.mod_count += 1
                side := 0
                i += 1
            } else {
                break
            }
        }

        req.base_key := Trim(SubStr(s, i))
        if (req.mod_count == 0 || req.base_key == "")
            return false
        return req
    }

    static _match_mod_group(req_mode, left_key, right_key) {
        pL := GetKeyState(left_key, "P")
        pR := GetKeyState(right_key, "P")
        if (req_mode == 0)
            return (!pL && !pR)
        if (req_mode == 1)
            return (pL || pR)
        if (req_mode == 2)
            return pL
        if (req_mode == 3)
            return pR
        return false
    }

    static matches_physical(rule) {
        return this._match_mod_group(rule.alt, "LAlt", "RAlt")
            && this._match_mod_group(rule.ctrl, "LCtrl", "RCtrl")
            && this._match_mod_group(rule.shift, "LShift", "RShift")
            && this._match_mod_group(rule.win, "LWin", "RWin")
    }

    static register_physical_fallbacks(hotkey_dict) {
        this.base_map := Map()
        for hk_str, _ in hotkey_dict {
            rule := this.parse_hotkey(hk_str)
            if (!rule)
                continue
            low_base := StrLower(rule.base_key)
            if !this.base_map.Has(low_base)
                this.base_map[low_base] := []
            ; 左右精确限定（如 <!Q）优先于通用修饰符（!Q）
            if (rule.alt >= 2 || rule.ctrl >= 2 || rule.shift >= 2 || rule.win >= 2)
                this.base_map[low_base].InsertAt(1, rule)
            else
                this.base_map[low_base].Push(rule)
        }

        HotIf((*) => WinActive("ahk_group GroupCATIA") && KeyboardController.is_stripped_modifier_held())
        for low_base, rules in this.base_map {
            try {
                Hotkey("*" . rules[1].base_key, ObjBindMethod(this, "on_physical_key", low_base), "On")
            } catch Error as e {
                Logger.info("物理连击路由绑定失败 (" . low_base . "): " . e.Message)
            }
        }
        HotIf()
    }

    static on_physical_key(low_base, *) {
        if this.base_map.Has(low_base) {
            for rule in this.base_map[low_base] {
                if this.matches_physical(rule) {
                    CommandEngine.register_command(rule.raw)
                    return
                }
            }
            ; 当前物理按下的修饰组合未绑定此主键：原样补发该单键避免吞键
            raw_base := this.base_map[low_base][1].base_key
            SendInput "{Blind}{" . raw_base . "}"
        }
    }
}

class CATIAInstance {
    static instances := Map()
    static _last_prune_tick := 0
    static PRUNE_INTERVAL_MS := 30000
    pid := 0
    ctime := 0
    hdr_cache := Map()

    __New(pid, ctime := 0) {
        this.pid := pid
        this.ctime := ctime
        this.hdr_cache := Map()
    }

    static _get_process_creation_time(pid) {
        if (pid <= 0)
            return 0
        if (IsSet(CATIAConnector) && HasMethod(CATIAConnector, "get_process_creation_time")) {
            try {
                return CATIAConnector.get_process_creation_time(pid)
            }
        }
        hProc := DllCall("OpenProcess", "UInt", 0x1000, "Int", 0, "UInt", pid, "Ptr")
        if !hProc
            return 0
        try {
            ftCreate := Buffer(8, 0)
            ftExit := Buffer(8, 0)
            ftKernel := Buffer(8, 0)
            ftUser := Buffer(8, 0)
            ok := DllCall("GetProcessTimes", "Ptr", hProc,
                "Ptr", ftCreate.Ptr, "Ptr", ftExit.Ptr, "Ptr", ftKernel.Ptr, "Ptr", ftUser.Ptr, "Int")
            if (!ok || NumGet(ftExit, 0, "UInt64") != 0)
                return 0
            return NumGet(ftCreate, 0, "UInt64")
        } finally {
            DllCall("CloseHandle", "Ptr", hProc)
        }
    }

    static prune_dead(force := false) {
        now := A_TickCount
        if (!force && (now - this._last_prune_tick) < this.PRUNE_INTERVAL_MS)
            return
        this._last_prune_tick := now
        dead := []
        for p, inst in this.instances {
            if !ProcessExist(p) {
                dead.Push(p)
                continue
            }
            if (inst.ctime > 0) {
                cur_ct := this._get_process_creation_time(p)
                if (cur_ct > 0 && cur_ct != inst.ctime)
                    dead.Push(p)
            }
        }
        for p in dead
            this.instances.Delete(p)
    }

    static get_instance(hwnd) {
        pid := WinGetPID(hwnd)
        this.prune_dead(false)
        ctime := this._get_process_creation_time(pid)
        if this.instances.Has(pid) {
            inst := this.instances[pid]
            if (ctime > 0 && (inst.ctime == 0 || inst.ctime != ctime))
                this.instances.Delete(pid)
        }
        if !this.instances.Has(pid)
            this.instances[pid] := CATIAInstance(pid, ctime)
        return this.instances[pid]
    }

    get_com_app(timeout_ms := 1500) {
        return CATIAConnector.get_app_by_pid(this.pid, timeout_ms)
    }

    safe_send_enter(hwnd) {
        if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd))
            return
        try {
            KeyboardController.send_enter_direct_zero_global(hwnd)
        }
    }

    static safe_send_enter_static(hwnd) {
        if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd))
            return
        try {
            KeyboardController.send_enter_direct_zero_global(hwnd)
        }
    }

    /**
     * 统一零全局污染 Power-Input 命令提交入口（供 Space 空框重复命令与引擎共用）
     */
    static submit_power_input_command(cmd_id, power_input_hwnd) {
        if (!power_input_hwnd || !DllCall("IsWindow", "Ptr", power_input_hwnd))
            return false
        try {
            ControlSetText("c:" . cmd_id, power_input_hwnd)
            return KeyboardController.send_enter_direct_zero_global(power_input_hwnd)
        }
        return false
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
    async_check_hdr(original_id, power_input_hwnd, check_count := 1, tried_id := "") {
        effective_id := (tried_id != "") ? tried_id : original_id
        pop_title := "超级输入消息 ahk_pid " . this.pid
        if WinExist(pop_title) {
            EventFlightRecorder.log("GSD_FLOW", "async_check_hdr: Popup detected for " . effective_id)
            corrected_id := this.handle_hdr_error(power_input_hwnd)
            if corrected_id {
                this.hdr_cache[original_id] := corrected_id
                Logger.info("GSD分支: Hdr 修正成功 -> " . corrected_id)
                retry_handled := false
                if (AppSettings.IsComMode() && this.pid) {
                    retry_res := CommandEngine.ExecuteCatiaCommand(corrected_id, 0, this.pid)
                    if IsObject(retry_res)
                        retry_handled := (retry_res.handled || retry_res.sent) ? true : false
                }
                if (!retry_handled && power_input_hwnd && DllCall("IsWindow", "Ptr", power_input_hwnd)) {
                    ControlSetText("c:" . corrected_id, power_input_hwnd)
                    this.safe_send_enter(power_input_hwnd)
                }
            }
            return
        }

        ; 首次探测未发现弹窗，延迟 80ms 再做一次二次确认（应对瞬态高负载机器）
        if (check_count < 2) {
            SetTimer(ObjBindMethod(this, "async_check_hdr", original_id, power_input_hwnd, check_count + 1, effective_id), -80)
            return
        }

        ; 确认无错误弹窗，证明本次实际下发的 effective_id 完全合法，写入正向有效性缓存
        this.hdr_cache[original_id] := effective_id
        EventFlightRecorder.log("GSD_FLOW", "async_check_hdr: Positive cached " . original_id . " -> " . effective_id)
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
    static _intel_client := ""

    static SetIntelClient(client := "") {
        this._intel_client := IsObject(client) ? client : ""
    }

    static GetIntelClient() {
        return this._intel_client
    }

    static _HasIntelClient() {
        return IsObject(this._intel_client)
            && HasMethod(this._intel_client, "CatiaStartCommand")
            && HasMethod(this._intel_client, "CatiaGetWorkbench")
    }

    static _ReadField(obj, key, default_val := "") {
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

    static _IsTransportUnavailable(res) {
        if !IsObject(res)
            return false
        return (this._ReadField(res, "fallback", false) ? true : false)
            && String(this._ReadField(res, "error", "")) == "transport unavailable"
    }

    static _ResolveRootAndPid(target_hwnd, explicit_pid := 0) {
        root_hwnd := 0
        pid := 0
        if (target_hwnd) {
            try {
                if DllCall("IsWindow", "Ptr", target_hwnd) {
                    root_hwnd := DllCall("user32\GetAncestor", "Ptr", target_hwnd, "UInt", 2, "Ptr")
                    if !root_hwnd
                        root_hwnd := target_hwnd
                    pid := WinGetPID(root_hwnd)
                }
            } catch Error as e {
                root_hwnd := 0
                pid := 0
            }
        }
        if (explicit_pid) {
            try pid := Integer(explicit_pid)
            catch Error as e
                pid := 0
        }
        return { pid: pid, hwnd: root_hwnd }
    }

    static _DispatchNativeCommand(header_id, target_hwnd := 0, explicit_pid := 0) {
        if (!this._HasIntelClient())
            return { handled: false, sent: false, channel: "", error: "", retry_legacy: true }
        rp := this._ResolveRootAndPid(target_hwnd, explicit_pid)
        res := ""
        try {
            res := this._intel_client.CatiaStartCommand(header_id, rp.pid, rp.hwnd)
        } catch Error as e {
            return { handled: true, sent: false, channel: "", error: e.Message, retry_legacy: false }
        }
        if (IsObject(res) && this._ReadField(res, "fallback", false) && String(this._ReadField(res, "error", "")) == "transport unavailable")
            return { handled: false, sent: false, channel: "", error: String(this._ReadField(res, "error", "")), retry_legacy: true }
        if (!IsObject(res) || !this._ReadField(res, "ok", false) || this._ReadField(res, "fallback", false)) {
            err_msg := IsObject(res) ? String(this._ReadField(res, "error", "")) : "invalid native response"
            if (err_msg == "")
                err_msg := "native RPC failed"
            return { handled: true, sent: false, channel: "", error: err_msg, retry_legacy: false }
        }
        data := this._ReadField(res, "data", "")
        dom_ok := this._ReadField(data, "ok", false) ? true : false
        channel := String(this._ReadField(data, "channel", ""))
        dom_err := String(this._ReadField(data, "error", ""))
        return { handled: true, sent: dom_ok, channel: channel, error: dom_err, retry_legacy: false }
    }

    static ExecuteCatiaCommand(header_id, target_hwnd := 0, explicit_pid := 0) {
        result := this._DispatchNativeCommand(header_id, target_hwnd, explicit_pid)
        if (!result.retry_legacy)
            return result
        rp := this._ResolveRootAndPid(target_hwnd, explicit_pid)
        status := 0
        try {
            if (rp.hwnd)
                status := CATIAConnector.start_command(rp.hwnd, header_id, true)
            else if (rp.pid)
                status := CATIAConnector.start_command(rp.pid, header_id, false)
        } catch Error as e {
            status := -1
        }
        return {
            handled: false,
            sent: status != 0,
            channel: "",
            error: "",
            retry_legacy: false,
            legacy_attempted: true,
            legacy_status: status
        }
    }

    static resolve_com_target_hwnd(power_input_hwnd := 0) {
        active_hwnd := WinExist("A")
        root_hwnd := active_hwnd ? DllCall("GetAncestor", "Ptr", active_hwnd, "UInt", 2, "Ptr") : 0
        if (root_hwnd && WinExist("ahk_id " . root_hwnd . " ahk_group GroupCATIA"))
            return root_hwnd
        if (power_input_hwnd && DllCall("IsWindow", "Ptr", power_input_hwnd))
            return power_input_hwnd
        return WinExist("ahk_group GroupCATIA")
    }

    static _MatchComWorkbenchLegacy(com_hwnd, workbench_map) {
        try {
            if (com_hwnd) {
                app := CATIAConnector.get_app_by_hwnd(com_hwnd)
                if (app) {
                    raw_wb := app.GetWorkbenchId()
                    if (raw_wb != "") {
                        mapped_wb := AppSettings.ResolveComWorkbenchId(raw_wb, workbench_map)
                        if (mapped_wb != "") {
                            return workbench_map.Has(mapped_wb) ? mapped_wb : "CATAfrGeneralWks"
                        }
                        EventFlightRecorder.log("COM_FLOW", "GetWorkbenchId 未命中映射表，回退 WebBrowser: " . raw_wb)
                    }
                }
            }
        } catch Error as e {
            if (AppSettings.CATIA_Engine_Mode == "com_standard")
                CATIAConnector._invalidate_standard_cache("GetWorkbenchId 异常")
            EventFlightRecorder.log("COM_FLOW", "GetWorkbenchId 异常，回退 WebBrowser: " . e.Message)
        }
        return ""
    }

    static match_current_workbench(workbench_map, target_hwnd := 0) {
        ; COM 模式优先通过 native/Core 或旧 app.GetWorkbenchId() 识别工作台（无需工作台工具栏保持吸附）
        ; Bifrost 模式强制启用 COM 工作台识别，不受 UseCOMWorkbench 旧配置影响
        if (AppSettings.IsComMode() && (AppSettings.CATIA_Engine_Mode == "com_bifrost" || AppSettings.CATIA_COM_Workbench)) {
            com_hwnd := target_hwnd ? target_hwnd : this.resolve_com_target_hwnd()
            if (this._HasIntelClient()) {
                res := ""
                try {
                    rp := this._ResolveRootAndPid(com_hwnd)
                    res := this._intel_client.CatiaGetWorkbench(rp.pid, rp.hwnd)
                } catch Error as e {
                    res := { ok: false, fallback: true, data: "", error: e.Message }
                }
                if (this._IsTransportUnavailable(res)) {
                    legacy_wb := this._MatchComWorkbenchLegacy(com_hwnd, workbench_map)
                    if (legacy_wb != "")
                        return legacy_wb
                } else if (IsObject(res) && this._ReadField(res, "ok", false) && !this._ReadField(res, "fallback", false)) {
                    data := this._ReadField(res, "data", "")
                    dom_ok := this._ReadField(data, "ok", false) ? true : false
                    raw_wb := String(this._ReadField(data, "workbench_id", ""))
                    if (dom_ok && raw_wb != "") {
                        mapped_wb := AppSettings.ResolveComWorkbenchId(raw_wb, workbench_map)
                        if (mapped_wb != "") {
                            return workbench_map.Has(mapped_wb) ? mapped_wb : "CATAfrGeneralWks"
                        }
                        EventFlightRecorder.log("COM_FLOW", "CatiaGetWorkbench 未命中映射表，回退 WebBrowser: " . raw_wb)
                    }
                } else if IsObject(res) {
                    EventFlightRecorder.log("COM_FLOW", "CatiaGetWorkbench 失败，回退 WebBrowser: " . String(this._ReadField(res, "error", "")))
                }
            } else {
                legacy_wb := this._MatchComWorkbenchLegacy(com_hwnd, workbench_map)
                if (legacy_wb != "")
                    return legacy_wb
            }
        }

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
            ; 禁止弹模态 MsgBox 吞掉正在抬起的物理修饰键 KEYUP，改为非阻塞气泡提示
            Logger.tooltip("无法识别当前工作台：请保持【工作台】工具栏为吸附状态", 2500)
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
            return 0
        }
        catch Error as e {
            Logger.tooltip(Format("查找 '{1}' 出错: {2}", key, e.Message), 1000)
            return 0
        }
    }

    static execute(input_string, dict_type, power_input_hwnd) {
        com_target_hwnd := AppSettings.IsComMode() ? this.resolve_com_target_hwnd(power_input_hwnd) : 0
        current_workbench := this.match_current_workbench(AppSettings.workbench_list, com_target_hwnd)
        if (!current_workbench || current_workbench == "ERROR_NOT_DOCKED") {
            return
        }

        command_id_and_cb_array := this.read_user_alias(dict_type, current_workbench, StrUpper(input_string))
        if !command_id_and_cb_array {
            Logger.tooltip(Format("没有找到与 '{1}' 对应的命令", input_string), 1000)
            ; 别名未命中时清空 Power-Input 残留脏文本，防止下次输入粘连报错
            if (dict_type == "alias" && power_input_hwnd && DllCall("IsWindow", "Ptr", power_input_hwnd)) {
                try ControlSetText("", power_input_hwnd)
            }
            return
        }

        original_id := command_id_and_cb_array[1]

        ; 解析目标命令 ID（保留 GSD 工作台预校准与缓存语义）
        is_gsd := (current_workbench == "CATShapeDesignWorkbenchWkb" || current_workbench == "CATLogicalShapeDesignWorkbench")
        is_general_hdr := is_gsd && AppSettings.IsGeneralHeader(original_id)
        gsd_instance := ""
        target_cmd_id := original_id
        if (is_gsd && !is_general_hdr) {
            inst_hwnd := (power_input_hwnd && DllCall("IsWindow", "Ptr", power_input_hwnd))
                ? power_input_hwnd
                : (com_target_hwnd ? com_target_hwnd : WinExist("A"))
            if (inst_hwnd) {
                gsd_instance := CATIAInstance.get_instance(inst_hwnd)
            }
            if (gsd_instance && gsd_instance.hdr_cache.Has(original_id)) {
                target_cmd_id := gsd_instance.hdr_cache[original_id]
            } else {
                target_cmd_id := AppSettings.ResolveGsdHeader(original_id)
            }
        }

        com_status := 0
        if (AppSettings.IsComMode()) {
            if (!com_target_hwnd)
                com_target_hwnd := this.resolve_com_target_hwnd(power_input_hwnd)
            dispatch := this._DispatchNativeCommand(target_cmd_id, com_target_hwnd)
            if (dispatch.handled) {
                if (dispatch.sent)
                    com_status := 1
            } else if (dispatch.retry_legacy) {
                com_status := com_target_hwnd ? CATIAConnector.start_command(com_target_hwnd, target_cmd_id, true) : 0
            }

            ; COM 模式下别名命令不向 Power-Input 发回车，必须主动清框防止残留文本粘连
            if (dict_type == "alias" && com_status != 0 && power_input_hwnd && DllCall("IsWindow", "Ptr", power_input_hwnd)) {
                try ControlSetText("", power_input_hwnd)
            }

            if (dispatch.handled && !dispatch.sent) {
                EventFlightRecorder.log("COM_FLOW", "native StartCommand 失败 (fail-closed): " . target_cmd_id . " | " . dispatch.error)
                return
            }

            if (com_status == -1) {
                EventFlightRecorder.log("COM_FLOW", "StartCommand 异常 (com_status=-1)，阻断关联回调: " . target_cmd_id)
                return
            }
        }

        ; 旧接口模式，或 COM 模式未发射 (com_status == 0：非 ASCII 中文命令 / 冷却 / DLL 缺失) 时走 Power-Input 通道
        ; com_status == -1 表示已发射但抛出异常，严禁二次重发导致重入踩踏
        if (com_status == 0) {
            if (!power_input_hwnd || !DllCall("IsWindow", "Ptr", power_input_hwnd)) {
                power_input_hwnd := CATIAWindow.get_power_input_edit_hwnd()
            }
            if (!power_input_hwnd || !DllCall("IsWindow", "Ptr", power_input_hwnd)) {
                return
            }

            if (is_gsd && !is_general_hdr) {
                if (!gsd_instance)
                    gsd_instance := CATIAInstance.get_instance(power_input_hwnd)
                ControlSetText("c:" . target_cmd_id, power_input_hwnd)
                gsd_instance.safe_send_enter(power_input_hwnd)

                if !gsd_instance.hdr_cache.Has(original_id) {
                    SetTimer(ObjBindMethod(gsd_instance, "async_check_hdr", original_id, power_input_hwnd, 1, target_cmd_id), -60)
                }
            } else {
                ControlSetText("c:" . target_cmd_id, power_input_hwnd)
                CATIAInstance.safe_send_enter_static(power_input_hwnd)
            }
        } else if (com_status == 1 && is_gsd && !is_general_hdr && gsd_instance && !gsd_instance.hdr_cache.Has(original_id)) {
            SetTimer(ObjBindMethod(gsd_instance, "async_check_hdr", original_id, power_input_hwnd, 1, target_cmd_id), -60)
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

    static _ResolveHudWorkbenchWebBrowser(com_hwnd) {
        try {
            wb_ctrl := ControlGetHwnd("WebBrowser", "ahk_id " . com_hwnd)
            for button in WinGetControls(wb_ctrl) {
                button_name := ControlGetText(button, wb_ctrl)
                if (button_name == "")
                    continue
                id := AppSettings.GetWbIdByUI(button_name)
                if (id != "" && (AppSettings.workbench_list.Has(id) || AppSettings.workbench_mapping.Has(id)))
                    return {id: id, display: AppSettings.GetWbShortName(id)}
            }
            EventFlightRecorder.log("COM_FLOW", "HUD WebBrowser 未命中工作台，回退通用工作台")
        } catch Error as wb_err {
            EventFlightRecorder.log("COM_FLOW", "HUD WebBrowser 回退异常，回退通用工作台: " . wb_err.Message)
        }
        return ""
    }

    static resolve_hud_workbench(target_hwnd := 0) {
        fallback := {id: "CATAfrGeneralWks", display: AppSettings.GetWbShortName("CATAfrGeneralWks")}
        com_hwnd := target_hwnd ? target_hwnd : this.resolve_com_target_hwnd()
        if (!com_hwnd) {
            EventFlightRecorder.log("COM_FLOW", "HUD 工作台识别失败：无目标窗口，回退通用工作台")
            return fallback
        }
        if (this._HasIntelClient()) {
            res := ""
            try {
                rp := this._ResolveRootAndPid(com_hwnd)
                res := this._intel_client.CatiaGetWorkbench(rp.pid, rp.hwnd)
            } catch Error as e {
                res := { ok: false, fallback: true, data: "", error: e.Message }
            }
            if (!this._IsTransportUnavailable(res)) {
                if (IsObject(res) && this._ReadField(res, "ok", false) && !this._ReadField(res, "fallback", false)) {
                    data := this._ReadField(res, "data", "")
                    dom_ok := this._ReadField(data, "ok", false) ? true : false
                    raw_wb := String(this._ReadField(data, "workbench_id", ""))
                    if (dom_ok && raw_wb != "") {
                        mapped := AppSettings.ResolveComWorkbenchId(raw_wb, AppSettings.workbench_list)
                        if (mapped != "")
                            return {id: mapped, display: AppSettings.GetWbShortName(mapped)}
                        EventFlightRecorder.log("COM_FLOW", "HUD CatiaGetWorkbench 未命中映射表，回退 WebBrowser: " . raw_wb)
                        wb_res := this._ResolveHudWorkbenchWebBrowser(com_hwnd)
                        if IsObject(wb_res)
                            return wb_res
                    } else if (!dom_ok) {
                        EventFlightRecorder.log("COM_FLOW", "HUD CatiaGetWorkbench 失败，回退通用工作台: " . String(this._ReadField(data, "error", "")))
                    } else {
                        EventFlightRecorder.log("COM_FLOW", "HUD GetWorkbenchId 返回空，回退通用工作台")
                    }
                } else if IsObject(res) {
                    EventFlightRecorder.log("COM_FLOW", "HUD CatiaGetWorkbench 异常，回退通用工作台: " . String(this._ReadField(res, "error", "")))
                }
                return fallback
            }
            ; 仅在核心传输不可用时降级到传统 CATIAConnector 路径
        }
        try {
            app := CATIAConnector.get_app_by_hwnd(com_hwnd)
            if (!app) {
                EventFlightRecorder.log("COM_FLOW", "HUD 工作台识别失败：get_app_by_hwnd 未连接，回退通用工作台")
                return fallback
            }
            raw_wb := app.GetWorkbenchId()
            if (raw_wb != "") {
                mapped := AppSettings.ResolveComWorkbenchId(raw_wb, AppSettings.workbench_list)
                if (mapped != "")
                    return {id: mapped, display: AppSettings.GetWbShortName(mapped)}
                EventFlightRecorder.log("COM_FLOW", "HUD 工作台识别未命中映射表，回退 WebBrowser: " . raw_wb)
                wb_res := this._ResolveHudWorkbenchWebBrowser(com_hwnd)
                if IsObject(wb_res)
                    return wb_res
            } else {
                EventFlightRecorder.log("COM_FLOW", "HUD GetWorkbenchId 返回空，回退通用工作台")
            }
        } catch Error as e {
            EventFlightRecorder.log("COM_FLOW", "HUD GetWorkbenchId 异常，回退通用工作台: " . e.Message)
        }
        return fallback
    }

    static execute_hud_entry(entry, target_hwnd := 0) {
        cmd_id := ""
        if IsObject(entry) {
            if (entry is Map) {
                if entry.Has("cmd_id")
                    cmd_id := entry["cmd_id"]
            } else if entry.HasOwnProp("cmd_id") {
                cmd_id := entry.cmd_id
            }
        }
        cmd_id := String(cmd_id)
        if (cmd_id == "" || !target_hwnd)
            return {ok: false, code: "INVALID", silent: false, msg: "无法执行命令：目标窗口无效"}
        if !RegExMatch(cmd_id, "^[\x21-\x7E]+$")
            return {ok: false, code: "NON_ASCII", silent: false, msg: "这条命令需要先迁移为 Command ID"}

        wb := this.resolve_hud_workbench(target_hwnd).id
        is_gsd := (wb == "CATShapeDesignWorkbenchWkb" || wb == "CATLogicalShapeDesignWorkbench")
        is_general_hdr := is_gsd && AppSettings.IsGeneralHeader(cmd_id)
        target_cmd_id := cmd_id
        if (is_gsd && !is_general_hdr) {
            gsd_instance := ""
            try gsd_instance := CATIAInstance.get_instance(target_hwnd)
            if (gsd_instance && gsd_instance.hdr_cache.Has(cmd_id))
                target_cmd_id := gsd_instance.hdr_cache[cmd_id]
            else
                target_cmd_id := AppSettings.ResolveGsdHeader(cmd_id)
        }

        callback_func := ""
        callback_args := []
        if IsObject(entry) {
            if (entry is Map) {
                if entry.Has("callback")
                    callback_func := entry["callback"]
                if entry.Has("args")
                    callback_args := entry["args"]
            } else {
                if entry.HasOwnProp("callback")
                    callback_func := entry.callback
                if entry.HasOwnProp("args")
                    callback_args := entry.args
            }
        }
        if (callback_func == "" && IsObject(entry)) {
            nested_entry := ""
            if (entry is Map) {
                if entry.Has("entry")
                    nested_entry := entry["entry"]
            } else if entry.HasOwnProp("entry") {
                nested_entry := entry.entry
            }
            if IsObject(nested_entry) {
                if (nested_entry is Map) {
                    if nested_entry.Has("callback")
                        callback_func := nested_entry["callback"]
                    if nested_entry.Has("args")
                        callback_args := nested_entry["args"]
                } else {
                    if nested_entry.HasOwnProp("callback")
                        callback_func := nested_entry.callback
                    if nested_entry.HasOwnProp("args")
                        callback_args := nested_entry.args
                }
            }
        }
        callback_func := String(callback_func)

        dispatch := this._DispatchNativeCommand(target_cmd_id, target_hwnd)
        if (dispatch.handled) {
            if (!dispatch.sent) {
                code := (dispatch.channel == "" && dispatch.error == "") ? "NOT_READY" : "COM_ERR"
                EventFlightRecorder.log("HUD", "native StartCommand 失败: " . target_cmd_id . " | " . dispatch.error)
                return {ok: false, code: code, silent: false, msg: dispatch.error}
            }
            if (callback_func != "") {
                params := []
                if (Type(callback_args) == "Array") {
                    for arg in callback_args
                        params.Push(arg)
                }
                if HasMethod(Utilities, callback_func) {
                    Utilities.%callback_func%(params*)
                } else if IsSet(%callback_func%) {
                    %callback_func%(params*)
                }
            }
            EventFlightRecorder.log("HUD", "执行成功: " . target_cmd_id . " (wb=" . wb . ", channel=" . dispatch.channel . ")")
            return {ok: true, code: "OK", silent: true, msg: ""}
        }

        com_status := 0
        try {
            com_status := CATIAConnector.start_command(target_hwnd, target_cmd_id, true)
        } catch Error as e {
            EventFlightRecorder.log("HUD", "StartCommand 异常: " . target_cmd_id . " | " . e.Message)
            return {ok: false, code: "COM_ERR", silent: false, msg: "命令执行失败，请检查 CATIA 状态"}
        }

        if (com_status == 1) {
            if (callback_func != "") {
                params := []
                if (Type(callback_args) == "Array") {
                    for arg in callback_args
                        params.Push(arg)
                }
                if HasMethod(Utilities, callback_func) {
                    Utilities.%callback_func%(params*)
                } else if IsSet(%callback_func%) {
                    %callback_func%(params*)
                }
            }
            EventFlightRecorder.log("HUD", "执行成功: " . target_cmd_id . " (wb=" . wb . ")")
            return {ok: true, code: "OK", silent: true, msg: ""}
        }
        if (com_status == 0) {
            err := ""
            try err := CATIAConnector.get_last_error("com_bifrost")
            EventFlightRecorder.log("HUD", "接口未就绪: " . target_cmd_id . (err != "" ? " | " . err : ""))
            msg := (err != "") ? ("CATIA 接口未就绪：" . err) : "CATIA 接口未就绪，请检查 Bifrost 连接"
            return {ok: false, code: "NOT_READY", silent: false, msg: msg}
        }
        EventFlightRecorder.log("HUD", "StartCommand 异常 (com_status=-1): " . target_cmd_id)
        return {ok: false, code: "COM_ERR", silent: false, msg: "命令执行失败，请检查 CATIA 状态"}
    }

    static repeat_last_hud(target_hwnd := 0) {
        return this.execute_hud_entry({cmd_id: "CATAfrRedoOrRepeatHdr", callback: "", args: []}, target_hwnd)
    }

    static register_command(ThisHotkey) {
        edit_hwnd := AppSettings.IsComMode() ? 0 : CATIAWindow.get_power_input_edit_hwnd()
        this.execute(ThisHotkey, "hotkey", edit_hwnd)
    }
}

class Utilities {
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
                    if WinExist(dialogbox_hwnd) {
                        try PostMessage(0x10, 0, , , dialogbox_hwnd)
                    }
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
    static foreground_listeners := []
    static _skip_auto_ime_once := false

    static AddForegroundListener(fn) {
        if !IsObject(fn)
            return
        for existing in this.foreground_listeners {
            if (existing == fn)
                return
        }
        this.foreground_listeners.Push(fn)
    }

    static Start(skip_auto_ime := false) {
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
            prev_skip := this._skip_auto_ime_once
            this._skip_auto_ime_once := skip_auto_ime
            try {
                this.OnWinEvent(0, 3, active_hwnd, 0, 0, 0, 0)
            } finally {
                this._skip_auto_ime_once := prev_skip
            }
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
        if (event != 3 || A_IsSuspended)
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

            for fn in this.foreground_listeners {
                try fn.Call(hwnd)
            }

            if (!this._skip_auto_ime_once && AppSettings.AutoIME_Enabled && WinActive("ahk_group group_autoime")) {
                IMEController.switch_ime(IMEController.ime_map["en"])
                IMEController.schedule_confirm(5000)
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

    static Init(storage_path := "") {
        if (Trim(String(storage_path)) == "") {
            this.InitFromConfig()
            return
        }
        this.json_path := storage_path
        this.load_knowledge()
    }

    static InitFromConfig() {
        this.json_path := ""
        this.learned_vectors := []
        if (Type(AppSettings.config_obj) != "Map")
            return
        if (!AppSettings.config_obj.Has("WindowRules"))
            return
        rules := AppSettings.config_obj["WindowRules"]
        if (Type(rules) != "Array")
            return
        for item in rules {
            if !IsObject(item)
                continue
            this.learned_vectors.Push(this._BuildVectorRecord(item))
        }
    }

    static _RecordGet(rec, key, default := "") {
        if (!IsObject(rec))
            return default
        if (rec is Map)
            return rec.Has(key) ? rec[key] : default
        if (rec.HasOwnProp(key))
            return rec.%key%
        return default
    }

    static _BuildVectorRecord(raw) {
        rec := Map(
            "id", this._RecordGet(raw, "id", ""),
            "label", this._RecordGet(raw, "label", ""),
            "exe", this._RecordGet(raw, "exe", ""),
            "class_raw", this._RecordGet(raw, "class_raw", ""),
            "title_raw", this._RecordGet(raw, "title_raw", "")
        )
        rec["class_vec"] := this.get_ngrams(String(rec["class_raw"]))
        rec["title_vec"] := this.get_ngrams(String(rec["title_raw"]))
        sum_c := 0.0
        for k, v in rec["class_vec"]
            sum_c += v ** 2
        rec["class_mag"] := Sqrt(sum_c)
        sum_t := 0.0
        for k, v in rec["title_vec"]
            sum_t += v ** 2
        rec["title_mag"] := Sqrt(sum_t)
        return rec
    }

    static _BuildCleanVectorList() {
        export_list := []
        for item in this.learned_vectors {
            if !IsObject(item)
                continue
            export_list.Push(Map(
                "id", this._RecordGet(item, "id", ""),
                "label", this._RecordGet(item, "label", ""),
                "exe", this._RecordGet(item, "exe", ""),
                "class_raw", this._RecordGet(item, "class_raw", ""),
                "title_raw", this._RecordGet(item, "title_raw", "")
            ))
        }
        return export_list
    }

    static load_knowledge() {
        if (this.json_path == "") {
            this.InitFromConfig()
            return
        }
        if !FileExist(this.json_path) {
            this.learned_vectors := []
            return
        }
        try {
            json_str := FileRead(this.json_path, "UTF-8")
            this.learned_vectors := []
            if (json_str != "") {
                raw_list := JSON.parse(json_str)
                if (Type(raw_list) == "Array") {
                    for item in raw_list {
                        if !IsObject(item)
                            continue
                        this.learned_vectors.Push(this._BuildVectorRecord(item))
                    }
                }
            }
        } catch Error as e {
            Logger.info("解析向量知识库失败：" . e.Message)
            this.learned_vectors := []
        }
    }

    static SaveToConfig() {
        export_list := this._BuildCleanVectorList()
        if (AppSettings._CoreBridgeReady())
            return AppSettings.SaveConfigPatch("WindowRules", export_list, true)
        if (Type(AppSettings.config_obj) != "Map")
            AppSettings.config_obj := Map()
        had_rules := AppSettings.config_obj.Has("WindowRules")
        prev_rules := had_rules ? AppSettings._DeepClone(AppSettings.config_obj["WindowRules"]) : ""
        AppSettings.config_obj["WindowRules"] := export_list
        try {
            AppSettings.FlushConfig()
        } catch Error as err {
            if (had_rules)
                AppSettings.config_obj["WindowRules"] := prev_rules
            else
                AppSettings.config_obj.Delete("WindowRules")
            throw err
        }
        return true
    }

    static save_knowledge() {
        if (this.json_path == "") {
            try {
                this.SaveToConfig()
            } catch Error as e {
                Logger.info("保存向量知识库失败：" . e.Message)
            }
            return
        }
        try {
            json_str := JSON.stringify(this._BuildCleanVectorList())
            AppSettings._atomic_write(this.json_path, json_str)
        } catch Error as e {
            Logger.info("保存向量知识库失败：" . e.Message)
        }
    }

    static learn_sample(window_info, label) {
        ; 重复数据过滤
        for existing in this.learned_vectors {
            if (this._RecordGet(existing, "class_raw") = window_info.class && this._RecordGet(existing, "title_raw") = window_info.title) {
                if (this._RecordGet(existing, "label") != label) {
                    existing["label"] := label
                }
                return this._RecordGet(existing, "id")
            }
        }

        raw := Map(
            "id", A_Now,
            "label", label,
            "exe", StrLower(window_info.exe),
            "class_raw", window_info.class,
            "title_raw", window_info.title
        )
        new_record := this._BuildVectorRecord(raw)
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

