#Requires AutoHotkey v2.0
#Include ..\..\..\Lib\JSON.ahk

class Matcher {
    workbench_data := Map()
    source_path := ""

    __New(commands_json_path := "") {
        if (commands_json_path == "") {
            SplitPath(A_LineFile, , &coreDir)
            SplitPath(coreDir, , &hudDir)
            SplitPath(hudDir, , &testDir)
            SplitPath(testDir, , &repoRoot)
            commands_json_path := repoRoot "\data\commands.example.json"
        }
        commands_json_path := Matcher._NormalizePath(commands_json_path)
        if FileExist(commands_json_path)
            this.Load(commands_json_path)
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

    static _CompareEntries(a, b) {
        if (a.priority != b.priority)
            return a.priority < b.priority ? -1 : 1
        if (a.alias_len != b.alias_len)
            return a.alias_len < b.alias_len ? -1 : 1
        if (a.order != b.order)
            return a.order < b.order ? -1 : 1
        return 0
    }

    Match(query, active_wb := "CATAifAssemblyWkb", max_results := 8) {
        q := StrLower(Trim(String(query)))
        if (q == "")
            return []

        wbs := [active_wb]
        if (active_wb != "CATAfrGeneralWks")
            wbs.Push("CATAfrGeneralWks")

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
