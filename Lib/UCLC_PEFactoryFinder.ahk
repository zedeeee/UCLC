#Requires AutoHotkey v2.0

; 通用零专有字面量 PE/PE32+ 导出表工厂候选扫描模块（纯只读、零 LoadLibrary、零目标调用）
class PEFactoryFinder {
    ; 通用 MSVC 修饰签名（仅基于编译器 ABI 规则）
    ; 兼容 HRESULT (*)(T*&) 与 HRESULT (*)(T**)：static 成员或自由函数
    static PAT_HRESULT_OUTPTR := "@@[SY]AJ(?:AE|PE)APEAV([^@]+)@@@Z$"
    ; 不兼容：返回值直返指针（默认隔离，防止误选引发 ABI 错配崩溃）
    static PAT_RET_PTR_INCOMPAT := "@@[SY]APEAV([^@]+)@@XZ$"
    static MAX_EXPORT_NAMES := 200000
    static MAX_SECTION_CACHE_BYTES := 16777216 ; 16 MB
    static MAX_SYMBOL_READ_BYTES := 512
    static OWNERSHIP_WARNING := "静态 PE 导出解析无法区分 FLAG_BORROWED_PTR 与 FLAG_ADDREFED_PTR 或运行态有效性，禁止盲调，请人工确认。"

    static _get_opt(opts, key, default_val := "") {
        if IsObject(opts) {
            if (opts is Map) {
                return opts.Has(key) ? opts[key] : default_val
            }
            if opts.HasOwnProp(key)
                return opts.%key%
        }
        return default_val
    }

    static _strip_cmd_exe_path(raw) {
        s := Trim(String(raw))
        if (s == "")
            return ""
        if (SubStr(s, 1, 1) == '"') {
            end_pos := InStr(s, '"', , 2)
            if (end_pos > 2)
                return SubStr(s, 2, end_pos - 2)
        }
        if RegExMatch(s, "i)^(.*?\.exe)(?:\s|$)", &m)
            return m[1]
        return s
    }

    static _dir_of(path) {
        s := Trim(String(path))
        if (s == "")
            return ""
        SplitPath(s, , &out_dir)
        return out_dir
    }

    static _json_escape(str) {
        s := String(str)
        s := StrReplace(s, "\", "\\")
        s := StrReplace(s, '"', '\"')
        s := StrReplace(s, "`r", "\r")
        s := StrReplace(s, "`n", "\n")
        s := StrReplace(s, "`t", "\t")
        return s
    }

    ; 通过标准公开注册表键解析 ProgID -> CLSID -> LocalServer32 可执行文件路径
    static ResolveLocalServerFromProgId(progid) {
        p := Trim(String(progid))
        if (p == "")
            return { clsid: "", exe_path: "" }

        clsid := ""
        try clsid := Trim(String(RegRead("HKCR\" . p . "\CLSID", "")))
        if (clsid == "")
            return { clsid: "", exe_path: "" }

        exe_path := ""
        try {
            raw := RegRead("HKCR\CLSID\" . clsid . "\LocalServer32", "")
            exe_path := this._strip_cmd_exe_path(raw)
        }
        return { clsid: clsid, exe_path: exe_path }
    }

    ; 通过公开 COM API 从活跃 ROT 实例读取默认接口名：IDispatch::GetTypeInfo -> ITypeInfo::GetDocumentation
    static GetTypeNameFromROT(progid) {
        p := Trim(String(progid))
        if (p == "")
            return { type_name: "", err: "ProgID 为空" }

        disp := ""
        try {
            disp := ComObjActive(p)
        } catch Error as e {
            return { type_name: "", err: "未找到活跃 ROT 实例: " . e.Message }
        }

        pDisp := 0
        pTI := 0
        bstrName := 0
        try {
            pDisp := ComObjValue(disp)
            if (!pDisp)
                return { type_name: "", err: "ComObjValue 返回空指针" }
            ; IDispatch::GetTypeInfo (slot 4)
            hr := ComCall(4, pDisp, "UInt", 0, "UInt", 0x0409, "Ptr*", &pTI, "Int")
            if (hr < 0 || !pTI)
                return { type_name: "", err: Format("IDispatch::GetTypeInfo 失败 (HRESULT=0x{:08X})", hr & 0xFFFFFFFF) }

            ; ITypeInfo::GetDocumentation (slot 12), MEMBERID_NIL = -1
            hr2 := ComCall(12, pTI, "Int", -1, "Ptr*", &bstrName, "Ptr", 0, "Ptr", 0, "Ptr", 0, "Int")
            if (hr2 < 0 || !bstrName)
                return { type_name: "", err: Format("ITypeInfo::GetDocumentation 失败 (HRESULT=0x{:08X})", hr2 & 0xFFFFFFFF) }

            type_name := Trim(StrGet(bstrName, "UTF-16"))
            if (type_name == "")
                return { type_name: "", err: "ITypeInfo::GetDocumentation 返回空名称" }
            return { type_name: type_name, err: "" }
        } catch Error as e {
            return { type_name: "", err: "ROT 类型查询异常: " . e.Message }
        } finally {
            if (bstrName)
                DllCall("oleaut32\SysFreeString", "Ptr", bstrName)
            if (pTI)
                ObjRelease(pTI)
        }
    }

    ; 通过 CreateToolhelp32Snapshot 枚举目标进程已加载的 DLL 路径（只读，不注入）
    static ListLoadedModules(pid) {
        pid_u := 0
        try pid_u := Integer(pid)
        if (pid_u <= 0)
            return { paths: [], err: "无效 PID" }

        ; TH32CS_SNAPMODULE (0x08) | TH32CS_SNAPMODULE32 (0x10)
        snap := DllCall("CreateToolhelp32Snapshot", "UInt", 0x18, "UInt", pid_u, "Ptr")
        if (!snap || snap == -1)
            return { paths: [], err: Format("CreateToolhelp32Snapshot 失败 (PID={}, err={})", pid_u, A_LastError) }

        paths := []
        seen := Map()
        try {
            cb := (A_PtrSize == 8) ? 1080 : 1064
            off_exe := (A_PtrSize == 8) ? 560 : 544
            me := Buffer(cb, 0)
            NumPut("UInt", cb, me, 0)

            ok := DllCall("Module32FirstW", "Ptr", snap, "Ptr", me.Ptr, "Int")
            while (ok) {
                mod_path := StrGet(me.Ptr + off_exe, 260, "UTF-16")
                if (mod_path != "" && SubStr(StrLower(mod_path), -4) == ".dll") {
                    key := StrLower(mod_path)
                    if !seen.Has(key) {
                        seen[key] := true
                        paths.Push(mod_path)
                    }
                }
                ok := DllCall("Module32NextW", "Ptr", snap, "Ptr", me.Ptr, "Int")
            }
            return { paths: paths, err: "" }
        } finally {
            DllCall("CloseHandle", "Ptr", snap)
        }
    }

    ; 枚举同可执行文件名的所有存活进程 PID（纯只读，不注入）
    static ListSameExePids(pid) {
        pid_u := 0
        try pid_u := Integer(pid)
        exe_name := ""
        if (pid_u > 0) {
            try exe_name := Trim(String(ProcessGetName(pid_u)))
        }
        if (exe_name == "")
            return { exe_name: "", pids: pid_u > 0 ? [pid_u] : [] }

        pids := []
        seen := Map()
        if (pid_u > 0) {
            seen[pid_u] := true
            pids.Push(pid_u)
        }
        target_lower := StrLower(exe_name)
        snap := DllCall("CreateToolhelp32Snapshot", "UInt", 0x02, "UInt", 0, "Ptr")
        if (snap && snap != -1) {
            try {
                cb := (A_PtrSize == 8) ? 568 : 556
                off_pid := 8
                off_exe := (A_PtrSize == 8) ? 44 : 36
                me := Buffer(cb, 0)
                NumPut("UInt", cb, me, 0)
                ok := DllCall("Process32FirstW", "Ptr", snap, "Ptr", me.Ptr, "Int")
                while (ok) {
                    p := NumGet(me, off_pid, "UInt")
                    name := StrGet(me.Ptr + off_exe, 260, "UTF-16")
                    if (p > 0 && StrLower(name) == target_lower && !seen.Has(p)) {
                        seen[p] := true
                        pids.Push(p)
                    }
                    ok := DllCall("Process32NextW", "Ptr", snap, "Ptr", me.Ptr, "Int")
                }
            } finally {
                DllCall("CloseHandle", "Ptr", snap)
            }
        } else {
            try {
                for hwnd in WinGetList() {
                    p := 0
                    try p := WinGetPID("ahk_id " . hwnd)
                    if (!p || seen.Has(p))
                        continue
                    nm := ""
                    try nm := ProcessGetName(p)
                    if (nm != "" && StrLower(nm) == target_lower) {
                        seen[p] := true
                        pids.Push(p)
                    }
                }
            }
        }

        n := pids.Length
        Loop n - 1 {
            i := A_Index + 1
            cur := pids[i]
            j := i - 1
            while (j >= 1 && pids[j] > cur) {
                pids[j + 1] := pids[j]
                j--
            }
            pids[j + 1] := cur
        }
        return { exe_name: exe_name, pids: pids }
    }

    ; 统计同类实例中每个模块的常驻覆盖率（可按传入枚举函数离线测试）
    static ComputeModulePresence(target_pid, peer_pids := "", list_modules_fn := "") {
        if !IsObject(list_modules_fn)
            list_modules_fn := ObjBindMethod(this, "ListLoadedModules")

        peers := []
        if (peer_pids is Array) {
            for p in peer_pids
                peers.Push(p)
        }
        if (peers.Length == 0) {
            same := this.ListSameExePids(target_pid)
            for p in same.pids
                peers.Push(p)
        }

        counts := Map()
        total_instances := 0
        sampled_pids := []
        for p in peers {
            pid_u := 0
            try pid_u := Integer(p)
            if (pid_u <= 0)
                continue
            sampled_pids.Push(pid_u)
            res := ""
            try res := list_modules_fn.Call(pid_u)
            if !IsObject(res)
                continue
            paths := []
            if (res is Map)
                paths := res.Has("paths") ? res["paths"] : []
            else if res.HasOwnProp("paths")
                paths := res.paths
            if !(paths is Array) || paths.Length == 0
                continue
            total_instances++
            seen_in_pid := Map()
            for path in paths {
                fname := ""
                SplitPath(String(path), &fname)
                if (fname == "")
                    continue
                key := StrLower(fname)
                if (seen_in_pid.Has(key))
                    continue
                seen_in_pid[key] := true
                counts[key] := counts.Has(key) ? counts[key] + 1 : 1
            }
        }
        return {
            total_instances: total_instances,
            counts: counts,
            sampled_pids: sampled_pids
        }
    }

    ; 通用可见顶层窗口进程枚举（零进程名过滤）
    static ListCandidateProcesses() {
        list := []
        seen := Map()
        for hwnd in WinGetList() {
            pid := 0
            try pid := WinGetPID("ahk_id " . hwnd)
            if (!pid || seen.Has(pid))
                continue
            title := ""
            try title := Trim(WinGetTitle("ahk_id " . hwnd))
            if (title == "")
                continue
            exe_name := ""
            try exe_name := ProcessGetName(pid)
            seen[pid] := true
            list.Push({ pid: pid, exe_name: exe_name, title: title })
        }

        n := list.Length
        Loop n {
            i := A_Index
            Loop n - i {
                j := A_Index
                a := list[j], b := list[j + 1]
                c := StrCompare(a.exe_name, b.exe_name)
                if (c > 0 || (c == 0 && a.pid > b.pid)) {
                    list[j] := b
                    list[j + 1] := a
                }
            }
        }
        return list
    }

    static _read_exact(f, offset, size, file_size) {
        if (offset < 0 || size <= 0 || offset + size > file_size)
            return ""
        f.Seek(offset, 0)
        buf := Buffer(size, 0)
        got := f.RawRead(buf, size)
        if (got != size)
            return ""
        return buf
    }

    static _find_section(secs, rva) {
        for sec in secs {
            if (sec.raw > 0 && sec.rsize > 0 && rva >= sec.va && rva < sec.va + sec.span) {
                rel := rva - sec.va
                if (rel < sec.rsize)
                    return sec
            }
        }
        return ""
    }

    static _read_cstr_from_buf(buf, rel, buf_len) {
        if (rel < 0 || rel >= buf_len)
            return ""
        start_ptr := buf.Ptr + rel
        max_scan := buf_len - rel
        nul_ptr := DllCall("msvcrt\memchr", "Ptr", start_ptr, "Int", 0, "UPtr", max_scan, "Ptr")
        if (!nul_ptr)
            return ""
        nul_pos := nul_ptr - start_ptr
        if (nul_pos <= 0)
            return ""
        return StrGet(start_ptr, nul_pos, "CP0")
    }

    static _read_cstr_from_file(f, offset, file_size, max_bytes) {
        if (offset < 0 || offset >= file_size)
            return ""
        remain := file_size - offset
        to_read := Min(remain, max_bytes)
        if (to_read <= 0)
            return ""
        f.Seek(offset, 0)
        buf := Buffer(to_read, 0)
        got := f.RawRead(buf, to_read)
        if (got <= 0)
            return ""
        return this._read_cstr_from_buf(buf, 0, got)
    }

    ; 纯磁盘字节解析 PE/PE32+ 导出名称表（按需 Seek/RawRead，绝不 LoadLibrary）
    static ListPEExports(dll_path) {
        if (!dll_path || !FileExist(dll_path))
            return []

        f := ""
        try {
            f := FileOpen(dll_path, "r")
            if !IsObject(f)
                return []
            file_size := f.Length
            if (file_size < 0x40)
                return []

            dos := this._read_exact(f, 0, 0x40, file_size)
            if !IsObject(dos)
                return []
            if (NumGet(dos, 0, "UShort") != 0x5A4D) ; "MZ"
                return []
            pe_off := NumGet(dos, 0x3C, "UInt")
            if (pe_off < 0x40 || pe_off + 24 > file_size)
                return []

            pe_hdr := this._read_exact(f, pe_off, 24, file_size)
            if !IsObject(pe_hdr)
                return []
            if (NumGet(pe_hdr, 0, "UInt") != 0x00004550) ; "PE\0\0"
                return []

            num_sec := NumGet(pe_hdr, 6, "UShort")
            opt_size := NumGet(pe_hdr, 20, "UShort")
            if (num_sec == 0 || num_sec > 128 || opt_size < 104)
                return []

            opt_off := pe_off + 24
            opt := this._read_exact(f, opt_off, opt_size, file_size)
            if !IsObject(opt)
                return []

            magic := NumGet(opt, 0, "UShort")
            dd_rel := (magic == 0x20B) ? 112 : ((magic == 0x10B) ? 96 : -1)
            if (dd_rel < 0 || dd_rel + 8 > opt_size)
                return []

            exp_rva := NumGet(opt, dd_rel, "UInt")
            if (!exp_rva)
                return []

            sec_off := opt_off + opt_size
            sec_table := this._read_exact(f, sec_off, num_sec * 40, file_size)
            if !IsObject(sec_table)
                return []

            secs := []
            Loop num_sec {
                base := (A_Index - 1) * 40
                vsize := NumGet(sec_table, base + 8, "UInt")
                va := NumGet(sec_table, base + 12, "UInt")
                rsize := NumGet(sec_table, base + 16, "UInt")
                raw := NumGet(sec_table, base + 20, "UInt")
                secs.Push({ va: va, span: Max(vsize, rsize), rsize: rsize, raw: raw })
            }

            exp_sec := this._find_section(secs, exp_rva)
            if !IsObject(exp_sec)
                return []
            exp_off := exp_sec.raw + (exp_rva - exp_sec.va)
            exp_dir := this._read_exact(f, exp_off, 40, file_size)
            if !IsObject(exp_dir)
                return []

            num_names := NumGet(exp_dir, 24, "UInt")
            names_rva := NumGet(exp_dir, 32, "UInt")
            if (num_names == 0 || num_names > this.MAX_EXPORT_NAMES || !names_rva)
                return []

            names_sec := this._find_section(secs, names_rva)
            if !IsObject(names_sec)
                return []
            names_off := names_sec.raw + (names_rva - names_sec.va)
            table_bytes := num_names * 4
            if (names_off + table_bytes > file_size)
                return []

            names_tbl := this._read_exact(f, names_off, table_bytes, file_size)
            if !IsObject(names_tbl)
                return []

            ; 单段缓存：大多数 DLL 的导出名称字符串位于同一节内，避免上万次小 RawRead
            cached_sec := ""
            cached_buf := ""
            cached_len := 0
            out := []

            Loop num_names {
                str_rva := NumGet(names_tbl, (A_Index - 1) * 4, "UInt")
                if (!str_rva)
                    continue

                if (IsObject(cached_sec) && str_rva >= cached_sec.va && (str_rva - cached_sec.va) < cached_len) {
                    name := this._read_cstr_from_buf(cached_buf, str_rva - cached_sec.va, cached_len)
                    if (name != "")
                        out.Push(name)
                    continue
                }

                str_sec := this._find_section(secs, str_rva)
                if !IsObject(str_sec)
                    continue

                if (str_sec.rsize <= this.MAX_SECTION_CACHE_BYTES && str_sec.raw + str_sec.rsize <= file_size) {
                    buf := this._read_exact(f, str_sec.raw, str_sec.rsize, file_size)
                    if IsObject(buf) {
                        cached_sec := str_sec
                        cached_buf := buf
                        cached_len := str_sec.rsize
                        name := this._read_cstr_from_buf(cached_buf, str_rva - cached_sec.va, cached_len)
                        if (name != "")
                            out.Push(name)
                        continue
                    }
                }

                str_off := str_sec.raw + (str_rva - str_sec.va)
                name := this._read_cstr_from_file(f, str_off, file_size, this.MAX_SYMBOL_READ_BYTES)
                if (name != "")
                    out.Push(name)
            }
            return out
        } catch {
            return []
        } finally {
            if IsObject(f)
                f.Close()
        }
    }

    static _cmp_candidates(a, b) {
        c_abi := StrCompare(a.abi_group, b.abi_group, true)
        if (c_abi != 0)
            return c_abi

        a_partial := this._get_opt(a, "is_partial_loaded", false) ? 1 : 0
        b_partial := this._get_opt(b, "is_partial_loaded", false) ? 1 : 0
        if (a_partial != b_partial)
            return a_partial - b_partial

        a_total := this._get_opt(a, "total_instances", 0)
        b_total := this._get_opt(b, "total_instances", 0)
        if (a_partial || (a_total > 1 && b_total > 1)) {
            a_loaded := this._get_opt(a, "loaded_instances", 0)
            b_loaded := this._get_opt(b, "loaded_instances", 0)
            if (a_loaded != b_loaded)
                return (a_loaded < b_loaded) ? 1 : -1
        }

        c_mod := StrCompare(a.module, b.module)
        if (c_mod != 0)
            return c_mod
        return StrCompare(a.symbol, b.symbol, true)
    }

    static _sort_candidates(arr) {
        n := arr.Length
        if (n <= 1)
            return arr
        ; 插入排序：候选集通常为个位数到数十条；AHK v2 字符串比较必须用 StrCompare
        Loop n - 1 {
            i := A_Index + 1
            cur := arr[i]
            j := i - 1
            while (j >= 1 && this._cmp_candidates(arr[j], cur) > 0) {
                arr[j + 1] := arr[j]
                j--
            }
            arr[j + 1] := cur
        }
        return arr
    }

    static Scan(opts, progress_cb := "") {
        t0 := DllCall("GetTickCount64", "UInt64")

        pid := 0
        try pid := Integer(this._get_opt(opts, "pid", 0))
        exe_path := Trim(String(this._get_opt(opts, "exe_path", "")))
        scan_dir := Trim(String(this._get_opt(opts, "dir", "")))
        progid := Trim(String(this._get_opt(opts, "progid", "")))
        keyword := Trim(String(this._get_opt(opts, "keyword", "Application")))
        include_incompat := !!this._get_opt(opts, "include_incompatible", false)
        opt_peer_pids := this._get_opt(opts, "peer_pids", "")
        opt_list_modules_fn := this._get_opt(opts, "list_modules_fn", "")

        notes := []
        clsid := ""
        rot_type_name := ""

        if (progid != "") {
            reg_info := this.ResolveLocalServerFromProgId(progid)
            clsid := reg_info.clsid
            if (clsid != "")
                notes.Push("ProgID CLSID=" . clsid)
            if (reg_info.exe_path != "") {
                notes.Push("LocalServer32=" . reg_info.exe_path)
                if (exe_path == "")
                    exe_path := reg_info.exe_path
            }
            rot_info := this.GetTypeNameFromROT(progid)
            if (rot_info.type_name != "") {
                rot_type_name := rot_info.type_name
                notes.Push("ROT GetTypeInfo=" . rot_type_name)
            } else if (rot_info.err != "") {
                notes.Push("ROT 跳过: " . rot_info.err)
            }
        }

        effective_keyword := (rot_type_name != "") ? rot_type_name : keyword
        keyword_source := (rot_type_name != "") ? "rot_gettypeinfo" : "keyword_arg"

        dll_paths := []
        scope := "none"
        err := ""
        presence := { total_instances: 0, counts: Map() }

        if (pid > 0) {
            mod_res := this.ListLoadedModules(pid)
            if (mod_res.paths.Length > 0) {
                dll_paths := mod_res.paths
                scope := "loaded_module"
            } else if (mod_res.err != "") {
                notes.Push(mod_res.err)
            }
        }

        if (scope == "loaded_module" && pid > 0) {
            presence := this.ComputeModulePresence(pid, opt_peer_pids, opt_list_modules_fn)
            if (presence.total_instances > 1)
                notes.Push(Format("同类实例共 {} 个，已按多实例常驻覆盖率优先排序", presence.total_instances))
        }

        if (dll_paths.Length == 0) {
            target_dir := (scan_dir != "") ? scan_dir : this._dir_of(exe_path)
            if (target_dir != "" && DirExist(target_dir)) {
                scope := "directory_scan"
                Loop Files target_dir . "\*.dll", "F" {
                    dll_paths.Push(A_LoopFileFullPath)
                }
            } else {
                err := (target_dir != "") ? ("目录不存在或不可访问: " . target_dir) : "未提供有效 PID 或可扫描目录"
                if (notes.Length > 0 && pid > 0)
                    err := notes[notes.Length] . "；" . err
            }
        }

        if (dll_paths.Length == 0) {
            elapsed := DllCall("GetTickCount64", "UInt64") - t0
            return {
                ok: false,
                scope: scope,
                keyword_source: keyword_source,
                keyword_used: effective_keyword,
                clsid: clsid,
                exe_path: exe_path,
                dll_count: 0,
                read_errors: 0,
                export_total: 0,
                hresult_outptr_total: 0,
                candidates: [],
                elapsed_ms: elapsed,
                notes: notes,
                ownership_warning: this.OWNERSHIP_WARNING,
                err: err != "" ? err : "未找到可扫描的 DLL"
            }
        }

        kw_lower := StrLower(effective_keyword)
        export_total := 0
        hresult_total := 0
        read_errors := 0
        candidates := []
        total_dlls := dll_paths.Length
        has_cb := IsObject(progress_cb)

        for idx, dll_path in dll_paths {
            SplitPath(dll_path, &dll_name)
            if (has_cb && (idx == 1 || Mod(idx, 50) == 0 || idx == total_dlls))
                progress_cb(idx, total_dlls, dll_name)

            loaded_instances := 0
            total_instances := 0
            is_partial_loaded := false
            if (scope == "loaded_module") {
                lower_mod := StrLower(dll_name)
                loaded_instances := presence.counts.Has(lower_mod) ? presence.counts[lower_mod] : 1
                total_instances := Max(1, presence.total_instances)
                is_partial_loaded := (total_instances > 1 && loaded_instances < total_instances)
            }

            exps := []
            try {
                exps := this.ListPEExports(dll_path)
            } catch {
                read_errors++
                continue
            }

            export_total += exps.Length
            for sym in exps {
                ; 预过滤：两个 MSVC 签名均含 "APEAV" 且以 "Z" 结尾（@@@Z 或 @@XZ），避开 90%+ 无效正则调用
                if (SubStr(sym, -1) != "Z" || !InStr(sym, "APEAV"))
                    continue
                if RegExMatch(sym, this.PAT_HRESULT_OUTPTR, &m) {
                    hresult_total++
                    out_type := m[1]
                    if (kw_lower == "" || InStr(out_type, kw_lower)) {
                        candidates.Push({
                            module: dll_name,
                            path: dll_path,
                            symbol: sym,
                            out_type: out_type,
                            abi_group: "hresult_outptr",
                            source_scope: scope,
                            loaded_instances: loaded_instances,
                            total_instances: total_instances,
                            is_partial_loaded: is_partial_loaded
                        })
                    }
                    continue
                }
                if (include_incompat && RegExMatch(sym, this.PAT_RET_PTR_INCOMPAT, &m2)) {
                    out_type := m2[1]
                    if (kw_lower == "" || InStr(out_type, kw_lower)) {
                        candidates.Push({
                            module: dll_name,
                            path: dll_path,
                            symbol: sym,
                            out_type: out_type,
                            abi_group: "ret_ptr_incompatible",
                            source_scope: scope,
                            loaded_instances: loaded_instances,
                            total_instances: total_instances,
                            is_partial_loaded: is_partial_loaded
                        })
                    }
                }
            }
        }

        this._sort_candidates(candidates)
        elapsed := DllCall("GetTickCount64", "UInt64") - t0

        return {
            ok: true,
            scope: scope,
            keyword_source: keyword_source,
            keyword_used: effective_keyword,
            clsid: clsid,
            exe_path: exe_path,
            dll_count: total_dlls,
            read_errors: read_errors,
            export_total: export_total,
            hresult_outptr_total: hresult_total,
            candidates: candidates,
            elapsed_ms: elapsed,
            notes: notes,
            ownership_warning: this.OWNERSHIP_WARNING,
            err: ""
        }
    }

    static ToJson(res) {
        j := "{"
        j .= '"ok":' . (res.ok ? "true" : "false")
        j .= ',"scope":"' . this._json_escape(res.scope) . '"'
        j .= ',"keyword_source":"' . this._json_escape(res.keyword_source) . '"'
        j .= ',"keyword_used":"' . this._json_escape(res.keyword_used) . '"'
        j .= ',"clsid":"' . this._json_escape(res.clsid) . '"'
        j .= ',"exe_path":"' . this._json_escape(res.exe_path) . '"'
        j .= ',"dll_count":' . res.dll_count
        j .= ',"read_errors":' . res.read_errors
        j .= ',"export_total":' . res.export_total
        j .= ',"hresult_outptr_total":' . res.hresult_outptr_total
        j .= ',"candidate_count":' . res.candidates.Length
        j .= ',"elapsed_ms":' . res.elapsed_ms
        j .= ',"ownership_warning":"' . this._json_escape(res.ownership_warning) . '"'
        j .= ',"err":"' . this._json_escape(res.err) . '"'

        j .= ',"notes":['
        for i, n in res.notes {
            if (i > 1)
                j .= ","
            j .= '"' . this._json_escape(n) . '"'
        }
        j .= "]"

        j .= ',"candidates":['
        for i, c in res.candidates {
            if (i > 1)
                j .= ","
            j .= "{"
            j .= '"module":"' . this._json_escape(c.module) . '"'
            j .= ',"path":"' . this._json_escape(c.path) . '"'
            j .= ',"symbol":"' . this._json_escape(c.symbol) . '"'
            j .= ',"out_type":"' . this._json_escape(c.out_type) . '"'
            j .= ',"abi_group":"' . this._json_escape(c.abi_group) . '"'
            j .= ',"source_scope":"' . this._json_escape(c.source_scope) . '"'
            j .= ',"loaded_instances":' . this._get_opt(c, "loaded_instances", 0)
            j .= ',"total_instances":' . this._get_opt(c, "total_instances", 0)
            j .= ',"is_partial_loaded":' . (this._get_opt(c, "is_partial_loaded", false) ? "true" : "false")
            j .= "}"
        }
        j .= "]}"
        return j
    }
}
