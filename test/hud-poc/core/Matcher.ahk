#Requires AutoHotkey v2.0
#Include ..\..\..\Lib\JSON.ahk

class Matcher {
    workbench_data := Map()
    source_path := ""
    source_kind := "EXAMPLE"

    __New(commands_json_path := "") {
        if (commands_json_path == "") {
            r := Matcher.ResolveCommandsPath()
            this.source_kind := r.kind
            this.Load(r.path)
        } else {
            this.source_kind := "CUSTOM"
            this.Load(Matcher._NormalizePath(commands_json_path))
        }
    }

    static _NormalizePath(p) {
        try {
            buf := Buffer(8192, 0)
            len := DllCall("GetFullPathNameW", "Str", p, "UInt", 4096, "Ptr", buf.Ptr, "Ptr", 0, "UInt")
            if (len > 0 && len < 4096)
                return StrGet(buf.Ptr, len, "UTF-16")
        } catch {
        }
        return p
    }

    static _DefaultExamplePath() {
        SplitPath(A_LineFile, , &coreDir)
        SplitPath(coreDir, , &hudDir)
        SplitPath(hudDir, , &testDir)
        SplitPath(testDir, , &repoRoot)
        return Matcher._NormalizePath(repoRoot "\data\commands.example.json")
    }

    static ResolveCommandsPath() {
        config_dir := A_AppData "\UCLC"
        commands_file := "commands.json"
        try {
            cfg_path := A_AppData "\UCLC\config.json"
            if FileExist(cfg_path) {
                cfg := JSON.parse(FileRead(cfg_path, "UTF-8"), false, true)
                if (cfg is Map && cfg.Has("UserConf")) {
                    user_conf := cfg["UserConf"]
                    if (user_conf is Map) {
                        if user_conf.Has("配置目录") {
                            custom_dir := Trim(String(user_conf["配置目录"]))
                            if (custom_dir != "" && DirExist(custom_dir))
                                config_dir := custom_dir
                        }
                        if user_conf.Has("命令配置") {
                            custom_file := Trim(String(user_conf["命令配置"]))
                            if (custom_file != "")
                                commands_file := custom_file
                        }
                    }
                }
            }
        } catch {
        }

        candidate := Matcher._NormalizePath(config_dir "\" commands_file)
        if FileExist(candidate) {
            try {
                text := FileRead(candidate, "UTF-8")
                parsed := JSON.parse(text, false, true)
                if (parsed is Map && parsed.Count > 0)
                    return { path: candidate, kind: "USER" }
            } catch {
            }
        }
        return { path: Matcher._DefaultExamplePath(), kind: "EXAMPLE" }
    }

    static _FindKeyCI(data_map, target) {
        if !(data_map is Map)
            return ""
        needle := String(target)
        for k in data_map {
            if (StrCompare(String(k), needle, false) == 0)
                return k
        }
        return ""
    }

    static IsAsciiCommandId(cmd_id) {
        return cmd_id != "" && RegExMatch(cmd_id, "^[\x21-\x7E]+$") != 0
    }

    Load(commands_json_path) {
        this.workbench_data := Map()
        this.source_path := commands_json_path
        text := ""
        try {
            if !FileExist(commands_json_path)
                return 0
            f := FileOpen(commands_json_path, "r", "UTF-8")
            text := f.Read()
            f.Close()
        } catch {
            return 0
        }
        data := ""
        try {
            data := JSON.parse(text, false, true)
        } catch {
            return 0
        }
        if (IsObject(data) && Type(data) == "Map")
            this.workbench_data := data
        return this.workbench_data.Count
    }

    GetWorkbenches() {
        arr := []
        for k in this.workbench_data
            arr.Push(k)
        return arr
    }

    HasWorkbench(wb_id) {
        id := Trim(String(wb_id))
        if (id == "")
            return false
        return Matcher._FindKeyCI(this.workbench_data, id) != ""
    }

    static _CompareEntries(a, b) {
        if (a.priority != b.priority)
            return a.priority < b.priority ? -1 : 1
        if (a.alias_len != b.alias_len)
            return a.alias_len < b.alias_len ? -1 : 1
        if (a.order != b.order)
            return a.order < b.order ? -1 : 1
        return 0
    }

    Match(query, active_wb := "CATAfrGeneralWks", max_results := 8) {
        q := StrLower(Trim(String(query)))
        if (q == "")
            return []

        wbs := []
        wb_real := Matcher._FindKeyCI(this.workbench_data, active_wb)
        if (wb_real != "")
            wbs.Push(wb_real)
        gen_real := Matcher._FindKeyCI(this.workbench_data, "CATAfrGeneralWks")
        if (gen_real != "" && gen_real != wb_real)
            wbs.Push(gen_real)

        seen := Map()
        results := []
        seq := 0

        for wb_name in wbs {
            if !this.workbench_data.Has(wb_name)
                continue
            entries := this.workbench_data[wb_name]
            if !IsObject(entries) || !(entries is Array)
                continue

            for entry in entries {
                if !IsObject(entry) || !(entry is Map)
                    continue
                cmd_id := entry.Has("command") ? String(entry["command"]) : ""
                if (cmd_id == "")
                    continue
                aliases := entry.Has("aliases") && IsObject(entry["aliases"]) ? entry["aliases"] : []
                if !(aliases is Array)
                    aliases := []
                primary_alias := aliases.Length > 0 ? String(aliases[1]) : ""

                dedup_key := cmd_id "|" primary_alias
                if (seen.Has(dedup_key))
                    continue
                seen[dedup_key] := true

                best_p := 99
                best_len := 0
                hit_alias := ""
                qlen := StrLen(q)
                for a in aliases {
                    al := StrLower(String(a))
                    if (al == "")
                        continue
                    if (al == q) {
                        if (best_p > 0 || (best_p == 0 && (best_len == 0 || StrLen(al) < best_len))) {
                            best_p := 0
                            best_len := StrLen(al)
                            hit_alias := String(a)
                        }
                    } else if (SubStr(al, 1, qlen) == q) {
                        if (best_p > 1 || (best_p == 1 && (best_len == 0 || StrLen(al) < best_len))) {
                            best_p := 1
                            best_len := StrLen(al)
                            hit_alias := String(a)
                        }
                    }
                }
                if (best_p == 99 && Matcher.IsAsciiCommandId(cmd_id) && InStr(StrLower(cmd_id), q)) {
                    best_p := 2
                    hit_alias := ""
                }
                if (best_p == 99)
                    continue

                out_alias := hit_alias != "" ? hit_alias : (primary_alias != "" ? primary_alias : cmd_id)
                if (best_p == 2)
                    best_len := StrLen(out_alias)

                desc_raw := entry.Has("desc") ? String(entry["desc"]) : ""
                desc_out := desc_raw != "" ? desc_raw : cmd_id

                results.Push({
                    alias: out_alias,
                    desc: desc_out,
                    cmd_id: cmd_id,
                    wb: wb_name,
                    is_ascii: Matcher.IsAsciiCommandId(cmd_id),
                    priority: best_p,
                    alias_len: best_len,
                    order: seq
                })
                seq += 1
            }
        }

        n := results.Length
        if (n > 1) {
            Loop (n - 1) {
                i := A_Index + 1
                cur := results[i]
                j := i - 1
                while (j >= 1 && Matcher._CompareEntries(results[j], cur) > 0) {
                    results[j + 1] := results[j]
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
}
