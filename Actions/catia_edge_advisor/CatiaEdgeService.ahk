#Requires AutoHotkey v2.0
#Include "EdgeGeometry.ahk"

/**
 * CatiaEdgeService.ahk
 * CATIA V5 边几何读取 / 候选扫描 / 面法向懒加载 / 选择集备份恢复（仅 com_bifrost）
 *
 * 约束：
 *   - 所有 COM 入口仅走 CATIAConnector.get_app_by_hwnd(hwnd, 0, "com_bifrost")
 *   - 任何会修改 Selection 的操作均以 try/finally 无条件恢复原 Selection
 *   - 不创建任何 GUI / MsgBox
 */
class CatiaEdgeService {
    static PART_WORKBENCHES := Map("PartDesign", 1, "CATPrtWorkbench", 1, "PrtCfg", 1)
    static _cache := Map()
    static _qpc_freq := 0

    ; =========================================================================
    ; 公共基础方法
    ; =========================================================================

    static IsPartDesignWorkbench(wb_id) {
        wb := Trim(String(wb_id))
        if (wb == "")
            return false
        if this.PART_WORKBENCHES.Has(wb)
            return true
        lw := StrLower(wb)
        for k, v in this.PART_WORKBENCHES {
            if (StrLower(k) == lw)
                return true
        }
        return false
    }

    static InvalidateCache() {
        this._cache := Map()
    }

    static ClearCache() {
        this._cache.Clear()
    }

    static _GetProcessCreationTime(pid) {
        if (!pid)
            return 0
        hProc := 0
        try {
            hProc := DllCall("OpenProcess", "UInt", 0x1000, "Int", 0, "UInt", pid, "Ptr")
            if (!hProc)
                return 0
            ftCreate := Buffer(8, 0), ftExit := Buffer(8, 0), ftKernel := Buffer(8, 0), ftUser := Buffer(8, 0)
            ok := DllCall("GetProcessTimes", "Ptr", hProc, "Ptr", ftCreate.Ptr, "Ptr", ftExit.Ptr, "Ptr", ftKernel.Ptr, "Ptr", ftUser.Ptr, "Int")
            if (!ok || NumGet(ftExit, 0, "UInt64") != 0)
                return 0
            return NumGet(ftCreate, 0, "UInt64")
        } catch {
            return 0
        } finally {
            if (hProc) {
                try DllCall("CloseHandle", "Ptr", hProc)
            }
        }
    }

    /**
     * 进程创建时间：优先走已注入的公开查询接口，否则回退 Win32 GetProcessTimes。
     */
    static _QueryProcessCreationTime(pid) {
        if (!pid)
            return 0
        ctime := 0
        if (IsSet(CATIAConnector) && CATIAConnector.HasMethod("get_process_creation_time"))
            ctime := CATIAConnector.get_process_creation_time(pid)
        else if (IsSet(BifrostBridge) && BifrostBridge.HasMethod("get_process_creation_time"))
            ctime := BifrostBridge.get_process_creation_time(pid)
        else
            ctime := this._GetProcessCreationTime(pid)
        return ctime
    }

    /**
     * 实例键：pid|ctime，用于隔离多 CATIA 实例缓存；hwnd / pid / ctime 任一不可得则返回 ""。
     */
    static GetInstanceKey(hwnd) {
        if (!hwnd)
            return ""
        pid := 0
        try {
            pid := WinGetPID("ahk_id " . hwnd)
        } catch {
            pid := 0
        }
        if (!pid)
            return ""
        ctime := 0
        try {
            ctime := this._QueryProcessCreationTime(pid)
        } catch {
            ctime := 0
        }
        if (!ctime)
            return ""
        return pid . "|" . ctime
    }

    /**
     * 缓存键：inst_key|doc_name|scope|body_key|sig（不额外触发 COM FullName）。
     */
    static MakeCacheKey(inst_key, doc_name, scope, body_key, sig) {
        if (inst_key == "")
            return ""
        return inst_key . "|" . doc_name . "|" . scope . "|" . body_key . "|" . sig
    }

    static ClearCacheForInstance(inst_key) {
        keys := []
        for k, entry in this._cache {
            if IsObject(entry) && entry.HasOwnProp("inst_key") && entry.inst_key == inst_key
                keys.Push(k)
        }
        for k in keys
            this._cache.Delete(k)
        return keys.Length
    }

    static EvictDeadCache(alive_keys_map := "") {
        keys := []
        ctime_map := Map()
        for k, entry in this._cache {
            if !IsObject(entry) {
                keys.Push(k)
                continue
            }
            inst_key := ""
            try inst_key := entry.inst_key
            if (IsObject(alive_keys_map) && alive_keys_map.Has(inst_key))
                continue
            pid := 0
            entry_ctime := ""
            try {
                pid := entry.pid
                entry_ctime := entry.ctime
            }
            pid_key := String(pid)
            ctime := 0
            if ctime_map.Has(pid_key) {
                ctime := ctime_map[pid_key]
            } else {
                try ctime := this._QueryProcessCreationTime(pid)
                ctime_map[pid_key] := ctime
            }
            if (!ctime || String(ctime) != String(entry_ctime))
                keys.Push(k)
        }
        for k in keys
            this._cache.Delete(k)
        return keys.Length
    }

    static _QPC() {
        if (this._qpc_freq == 0) {
            freq := 0
            try {
                DllCall("QueryPerformanceFrequency", "Int64*", &freq)
            } catch {
                freq := 0
            }
            if (!freq || freq <= 0)
                freq := 10000000
            this._qpc_freq := freq
        }
        cnt := 0
        try {
            DllCall("QueryPerformanceCounter", "Int64*", &cnt)
        } catch {
            cnt := 0
        }
        return cnt
    }

    static _ElapsedMs(start_tick) {
        if (this._qpc_freq <= 0)
            this._QPC()
        return (this._QPC() - start_tick) * 1000.0 / this._qpc_freq
    }

    /**
     * COM SAFEARRAY / AHK Array 统一转 1-based 数值数组。
     * 先试 sa[0..n-1]，再试 MinIndex..MaxIndex；同时兼容 AHK 数组。
     */
    static _SafeArrayToArr(sa, expected_len := 0) {
        out := []
        if (!IsObject(sa))
            return out

        if (sa is Array) {
            for v in sa
                out.Push(this._Num(v))
            return out
        }

        n := expected_len
        if (IsNumber(n) && n > 0) {
            ok0 := true
            tmp := []
            try {
                Loop n {
                    v := sa[A_Index - 1]
                    tmp.Push(this._Num(v))
                }
            } catch {
                ok0 := false
            }
            if (ok0 && tmp.Length == n)
                return tmp
        }

        min_i := ""
        max_i := ""
        try {
            min_i := sa.MinIndex()
            max_i := sa.MaxIndex()
        } catch {
            min_i := ""
            max_i := ""
        }
        if (IsNumber(min_i) && IsNumber(max_i)) {
            lo := Floor(min_i + 0.0)
            hi := Floor(max_i + 0.0)
            if (hi >= lo) {
                tmp := []
                ok := true
                i := lo
                while (i <= hi) {
                    try {
                        tmp.Push(this._Num(sa[i]))
                    } catch {
                        ok := false
                        break
                    }
                    i += 1
                }
                if (ok)
                    return tmp
            }
        }

        if (!IsNumber(n) || n <= 0) {
            tmp := []
            i := 0
            while (i < 4096) {
                ok := true
                v := ""
                try {
                    v := sa[i]
                } catch {
                    ok := false
                }
                if (!ok)
                    break
                tmp.Push(this._Num(v))
                i += 1
            }
            if (tmp.Length > 0)
                return tmp
        }
        return out
    }

    static _Num(v) {
        if IsNumber(v)
            return v + 0.0
        if IsObject(v) {
            try {
                return v.Value + 0.0
            } catch {
                try {
                    return v + 0.0
                } catch {
                    return 0.0
                }
            }
        }
        s := Trim(String(v))
        if (s != "" && IsNumber(s))
            return s + 0.0
        return 0.0
    }

    static _CfgGet(cfg, key, default) {
        if !IsObject(cfg)
            return default
        if (cfg is Map) {
            if cfg.Has(key)
                return cfg[key]
            return default
        }
        if cfg.HasOwnProp(key)
            return cfg.%key%
        return default
    }

    static _CfgGetNum(cfg, key, default) {
        v := this._CfgGet(cfg, key, default)
        if IsNumber(v)
            return v + 0.0
        return default
    }

    ; =========================================================================
    ; 读取当前选择快照
    ; =========================================================================

    static ReadSelectionSnapshot(hwnd, allow_dialog_mode := false) {
        snap := {
            ok: false,
            reason: "",
            doc_name: "",
            wb_id: "",
            is_part_design: false,
            count: 0,
            all_edges: [],
            is_single_edge: false,
            seed: "",
            is_dialog_mode: false,
            sel_refs: []
        }

        app := this._GetApp(hwnd)
        if !IsObject(app) {
            snap.reason := "NO_APP"
            return snap
        }

        doc := this._GetActiveDoc(app)
        if !IsObject(doc) {
            snap.reason := "NO_DOCUMENT"
            return snap
        }

        try {
            snap.doc_name := String(doc.Name)
        } catch {
            snap.doc_name := ""
        }

        wb_id := ""
        try {
            wb_id := String(app.GetWorkbenchId())
        } catch {
            wb_id := ""
        }
        snap.wb_id := wb_id
        snap.is_part_design := this.IsPartDesignWorkbench(wb_id)

        is_dialog := false
        try {
            is_dialog := this.IsFilletOrChamferDialogActive(hwnd)
        } catch {
            is_dialog := false
        }
        snap.is_dialog_mode := is_dialog

        if (is_dialog && !allow_dialog_mode) {
            snap.reason := "DIALOG_ACTIVE"
            return snap
        }
        if (!snap.is_part_design && !(allow_dialog_mode && is_dialog)) {
            snap.reason := "NOT_PART_DESIGN"
            return snap
        }

        sel := this._GetSelection(doc)
        if !IsObject(sel) {
            snap.reason := "NO_SELECTION"
            return snap
        }

        count := 0
        use_v2 := false
        try {
            count := Floor(sel.Count2 + 0.0)
            use_v2 := true
        } catch {
            try {
                count := Floor(sel.Count + 0.0)
            } catch {
                count := 0
            }
        }
        if (count <= 0) {
            snap.ok := true
            snap.count := 0
            return snap
        }
        snap.count := count

        ; 仅当选中对象全部为 Edge（检查前 50 项防大选区卡顿）时放行，避免选面/特征误弹推荐
        check_limit := (count > 50) ? 50 : count
        Loop check_limit {
            it_chk := ""
            try {
                it_chk := use_v2 ? sel.Item2(A_Index) : sel.Item(A_Index)
            } catch {
                it_chk := ""
            }
            it_type := ""
            try {
                it_type := String(it_chk.Type)
            } catch {
                it_type := ""
            }
            if (it_type == "" || !InStr(it_type, "Edge")) {
                snap.ok := false
                snap.reason := "NOT_ALL_EDGES"
                snap.count := 0
                return snap
            }
        }

        backup_refs := []
        try {
            backup_refs := this._CaptureSelectionRefs(sel)
        } catch {
            backup_refs := []
        }
        snap.sel_refs := backup_refs

        part := this._GetPart(doc)
        spa := this._GetWorkbenchSpa(doc)
        all_edges := []

        Loop count {
            idx := A_Index
            item := ""
            try {
                item := use_v2 ? sel.Item2(idx) : sel.Item(idx)
            } catch {
                item := ""
            }
            val := ""
            ref := ""
            if IsObject(item) {
                try {
                    val := item.Value
                } catch {
                    val := ""
                }
                try {
                    ref := item.Reference
                } catch {
                    ref := ""
                }
            }
            if (!IsObject(ref))
                ref := IsObject(val) ? val : item

            dn := this._ReadDisplayName(item, val, ref)
            if (count == 1) {
                rec := this._MeasureEdgeRecord(part, spa, ref, val, idx, dn)
                all_edges.Push(rec)
            } else {
                bk := this._ExtractBodyKey(part, val, ref, dn)
                rec := this._BasicEdgeRecord(ref, val, idx, dn, bk)
                all_edges.Push(rec)
            }
        }

        snap.all_edges := all_edges
        snap.is_single_edge := (count == 1 && all_edges.Length == 1)
        snap.seed := snap.is_single_edge ? all_edges[1] : ""
        snap.ok := true
        snap.reason := ""
        return snap
    }

    ; =========================================================================
    ; 扫描候选边（带签名缓存 + 熔断 + Selection 备份恢复）
    ; =========================================================================

    static ScanCandidateEdges(hwnd, scope, seed_info, cfg) {
        ; 强制仅扫描所属 Body，禁止全文档 / part_visible 回退
        scope := "body"
        max_edges := this._CfgGetNum(cfg, "max_edges", 800)
        max_ms := this._CfgGetNum(cfg, "max_ms", 2000)

        res := {
            ok: false,
            reason: "",
            message: "",
            scope: scope,
            edges: [],
            truncated: false,
            elapsed_ms: 0.0,
            from_cache: false,
            total_seen: 0,
            body_key: "",
            fused: false
        }

        app := this._GetApp(hwnd)
        if !IsObject(app) {
            res.reason := "NO_APP"
            return res
        }
        doc := this._GetActiveDoc(app)
        if !IsObject(doc) {
            res.reason := "NO_DOCUMENT"
            return res
        }
        doc_name := ""
        try {
            doc_name := String(doc.Name)
        } catch {
            doc_name := ""
        }
        wb_id := ""
        try {
            wb_id := String(app.GetWorkbenchId())
        } catch {
            wb_id := ""
        }
        if !this.IsPartDesignWorkbench(wb_id) {
            res.reason := "NOT_PART_DESIGN"
            return res
        }

        part := this._GetPart(doc)
        spa := this._GetWorkbenchSpa(doc)
        sel := this._GetSelection(doc)
        if !IsObject(sel) {
            res.reason := "NO_SELECTION"
            return res
        }

        ; 解析目标 Body（key + 对象）
        target_body_key := ""
        target_body_obj := ""
        seed_ref := ""
        seed_val := ""
        if IsObject(seed_info) {
            try {
                if (seed_info is Map) {
                    if (seed_info.Has("body_key") && seed_info["body_key"] != "")
                        target_body_key := String(seed_info["body_key"])
                    if seed_info.Has("ref")
                        seed_ref := seed_info["ref"]
                    if seed_info.Has("val")
                        seed_val := seed_info["val"]
                    else if seed_info.Has("value")
                        seed_val := seed_info["value"]
                } else {
                    if (seed_info.HasOwnProp("body_key") && seed_info.body_key != "")
                        target_body_key := String(seed_info.body_key)
                    try {
                        if (seed_info.HasOwnProp("ref"))
                            seed_ref := seed_info.ref
                    } catch {
                    }
                    try {
                        if (seed_info.HasOwnProp("val"))
                            seed_val := seed_info.val
                        else if (seed_info.HasOwnProp("value"))
                            seed_val := seed_info.value
                    } catch {
                    }
                }
            } catch {
            }
        }
        own := ""
        try {
            own := this._FindOwningBodyObj(part, seed_val, seed_ref)
        } catch {
            own := ""
        }
        if IsObject(own) && own.name != "" {
            if (target_body_key == "") {
                target_body_key := own.name
                if IsObject(own.obj)
                    target_body_obj := own.obj
            } else if (!IsObject(target_body_obj) && own.name == target_body_key) {
                target_body_obj := own.obj
            }
        }
        if (target_body_key == "") {
            try {
                in_obj := part.InWorkObject
                if IsObject(in_obj)
                    target_body_key := this._ObjName(in_obj)
            } catch {
                target_body_key := ""
            }
        }
        if (target_body_key == "") {
            try {
                main_body := part.MainBody
                if IsObject(main_body)
                    target_body_key := this._ObjName(main_body)
            } catch {
                target_body_key := ""
            }
        }
        if (!IsObject(target_body_obj) && target_body_key != "") {
            target_body_obj := this._FindBodyObjByKey(part, target_body_key)
        }
        body_key := target_body_key
        res.body_key := target_body_key

        ; 签名：doc_name|scope|body_key + Shapes.Count / Bodies.Count
        sig := ""
        try {
            sig .= "S" . (part.Shapes.Count + 0)
        } catch {
        }
        try {
            sig .= "|B" . (part.Bodies.Count + 0)
        } catch {
        }
        if (body_key != "") {
            try {
                if IsObject(target_body_obj)
                    sig .= "|BS" . (target_body_obj.Shapes.Count + 0)
                else {
                    body_obj := part.Bodies.Item(body_key)
                    if IsObject(body_obj)
                        sig .= "|BS" . (body_obj.Shapes.Count + 0)
                }
            } catch {
            }
        }

        inst_key := this.GetInstanceKey(hwnd)
        pid := 0
        ctime := 0
        if (inst_key != "") {
            parts := StrSplit(inst_key, "|")
            if (parts.Length >= 2) {
                try pid := Integer(parts[1])
                try ctime := Integer(parts[2])
            }
        }
        cache_key := this.MakeCacheKey(inst_key, doc_name, scope, body_key, sig)
        if (cache_key != "" && this._cache.Has(cache_key)) {
            cached := this._cache[cache_key]
            res.ok := true
            res.reason := ""
            res.message := ""
            res.edges := cached.edges
            res.truncated := cached.truncated
            res.total_seen := cached.total_seen
            res.from_cache := true
            res.elapsed_ms := 0.0
            return res
        }

        ; 严格仅 Body 内查询，严禁任何 ,all
        ; 内部语言无关类型名优先，中文本地名仅作最后兜底
        queries := ["Topology.Edge,in", "CATSearch.Topology.Edge,in", "'Topology'.'Edge',in", "'拓扑'.'边线',in"]

        t0 := this._QPC()
        backup := []
        ok := false
        reason := ""
        message := ""
        edges := []
        truncated := false
        total_seen := 0
        elapsed := 0.0
        prev_hso := true
        prev_rd := true

        try {
            backup := this._CaptureSelectionRefs(sel)
            ; 关闭扫描期间 HSO 高亮与刷新闪烁（CATalyst: 交还交互前必须复位 HSO）
            prev_hso := true
            try prev_hso := app.HSOSynchronized
            prev_rd := true
            try prev_rd := app.RefreshDisplay
            try app.HSOSynchronized := false
            try app.RefreshDisplay := false
            found := false
            if IsObject(target_body_obj) {
                for q in queries {
                    try {
                        sel.Clear()
                        sel.Add(target_body_obj)
                        sel.Search(q)
                    } catch {
                        continue
                    }
                    cnt := 0
                    try {
                        cnt := Floor(sel.Count + 0.0)
                    } catch {
                        cnt := 0
                    }
                    if (cnt > 0) {
                        found := true
                        break
                    }
                }
            } else {
                found := this._SearchSelection(sel, queries, cfg)
            }
            elapsed := this._ElapsedMs(t0)

            if (!found) {
                reason := "BODY_SEARCH_FAILED"
                message := "当前 Body 边线搜索失败，已中止（禁止回退全文档）"
            } else if (elapsed > max_ms) {
                reason := "TIMEOUT"
                truncated := true
                cnt_to := 0
                try {
                    cnt_to := Floor(sel.Count + 0.0)
                } catch {
                    cnt_to := 0
                }
                message := Format("Body 扫描超时（{1:.0f}ms / 上限 {2:.0f}ms，已测 {3}/{4} 条）", elapsed, max_ms, total_seen, cnt_to)
            } else {
                cnt := 0
                try {
                    cnt := Floor(sel.Count + 0.0)
                } catch {
                    cnt := 0
                }
                if (cnt > max_edges) {
                    total_seen := cnt
                    reason := "TOO_MANY_EDGES"
                    truncated := true
                    message := Format("Body 边数超限（{1} 条 > 上限 {2} 条）", cnt, max_edges)
                } else {
                    ; 已限定在 target_body_obj 内搜索时，直接复用 target_body_key 跳过逐边 COM .Parent 回溯
                    searched_in_body_obj := IsObject(target_body_obj)
                    broken := false
                    Loop cnt {
                        idx := A_Index
                        elapsed := this._ElapsedMs(t0)
                        if (elapsed > max_ms) {
                            broken := true
                            truncated := true
                            reason := "TIMEOUT"
                            message := Format("Body 扫描超时（{1:.0f}ms / 上限 {2:.0f}ms，已测 {3}/{4} 条）", elapsed, max_ms, total_seen, cnt)
                            break
                        }
                        item := ""
                        try {
                            item := sel.Item(idx)
                        } catch {
                            item := ""
                        }
                        if !IsObject(item)
                            continue
                        it_type := ""
                        try {
                            it_type := String(item.Type)
                        } catch {
                            it_type := ""
                        }
                        if (it_type != "" && !InStr(it_type, "Edge"))
                            continue
                        val := ""
                        ref := ""
                        try {
                            val := item.Value
                        } catch {
                            val := ""
                        }
                        try {
                            ref := item.Reference
                        } catch {
                            ref := ""
                        }
                        if (!IsObject(ref))
                            ref := IsObject(val) ? val : item
                        dn := this._ReadDisplayName(item, val, ref)
                        if (searched_in_body_obj)
                            rec := this._MeasureEdgeRecord(part, spa, ref, val, idx, dn, target_body_key)
                        else
                            rec := this._MeasureEdgeRecord(part, spa, ref, val, idx, dn)
                        if (target_body_key != "" && rec.body_key != "" && rec.body_key != target_body_key)
                            continue
                        edges.Push(rec)
                        total_seen += 1
                    }
                    if (!broken) {
                        if (edges.Length == 0) {
                            ok := false
                            reason := "BODY_SEARCH_FAILED"
                            message := "当前 Body 边线搜索失败，已中止（禁止回退全文档）"
                        } else {
                            ok := true
                            reason := ""
                            message := ""
                        }
                    }
                }
                elapsed := this._ElapsedMs(t0)
            }
        } finally {
            try {
                this._RestoreSelection(sel, backup)
            }
            ; 交还交互前必须复位 HSO（读取原值失败时保底 true）
            try app.HSOSynchronized := (prev_hso ? true : false)
            try app.RefreshDisplay := (prev_rd ? true : false)
        }

        res.ok := ok
        res.reason := reason
        res.message := message
        res.edges := edges
        res.truncated := truncated
        res.total_seen := total_seen
        res.elapsed_ms := elapsed
        res.from_cache := false
        res.body_key := target_body_key
        res.fused := false

        if (ok && cache_key != "")
            this._CacheStore(cache_key, {
                inst_key: inst_key,
                pid: pid,
                ctime: ctime,
                edges: edges,
                truncated: truncated,
                total_seen: total_seen
            })
        return res
    }

    static _CacheStore(key, data) {
        if (key == "")
            return
        if (this._cache.Count >= 16) {
            keys := []
            for k in this._cache
                keys.Push(k)
            keep := Floor(keys.Length / 2)
            if (keep < 1)
                keep := 1
            i := 1
            while (i <= keep && i <= keys.Length) {
                this._cache.Delete(keys[i])
                i += 1
            }
        }
        this._cache[key] := data
    }

    static _SearchSelection(sel, queries, cfg := "") {
        if !IsObject(sel)
            return false
        for q in queries {
            try {
                sel.Clear()
                sel.Search(q)
            } catch {
                continue
            }
            cnt := 0
            try {
                cnt := Floor(sel.Count + 0.0)
            } catch {
                cnt := 0
            }
            if (cnt > 0)
                return true
        }
        return false
    }

    ; =========================================================================
    ; 面几何懒加载（仅 parallel_sharp 需要时调用）
    ; =========================================================================

    static EnsureFaceGeoms(hwnd, matched_edges, face_geom_map, cfg) {
        if !(face_geom_map is Map)
            face_geom_map := Map()
        if !IsObject(matched_edges)
            return face_geom_map
        if !(matched_edges is Array)
            matched_edges := [matched_edges]

        missing := Map()
        missing_list := []
        for e in matched_edges {
            if !IsObject(e)
                continue
            fks := EdgeGeometry._EnsureFaceKeys(e)
            for fk in fks {
                if (fk == "" || face_geom_map.Has(fk) || missing.Has(fk))
                    continue
                missing[fk] := true
                missing_list.Push(fk)
            }
        }
        if (missing_list.Length == 0)
            return face_geom_map

        app := this._GetApp(hwnd)
        if !IsObject(app)
            return face_geom_map
        doc := this._GetActiveDoc(app)
        if !IsObject(doc)
            return face_geom_map
        spa := this._GetWorkbenchSpa(doc)
        if !IsObject(spa)
            return face_geom_map
        sel := this._GetSelection(doc)
        if !IsObject(sel)
            return face_geom_map

        max_ms := this._CfgGetNum(cfg, "max_ms", 2000)
        max_faces := this._CfgGetNum(cfg, "max_faces", 800)
        queries := [
            "'拓扑'.'面',in",
            "'Topology'.'Face',in",
            "CATSearch.Topology.Face,in",
            "Topology.Face,in",
            "'拓扑'.'面',all",
            "CATSearch.Topology.Face,all",
            "Topology.Face,all"
        ]

        t0 := this._QPC()
        backup := []
        try {
            backup := this._CaptureSelectionRefs(sel)
            found := this._SearchSelection(sel, queries, cfg)
            if (found) {
                cnt := 0
                try {
                    cnt := Floor(sel.Count + 0.0)
                } catch {
                    cnt := 0
                }
                if (cnt > max_faces)
                    cnt := max_faces
                Loop cnt {
                    if (this._ElapsedMs(t0) > max_ms)
                        break
                    item := ""
                    try {
                        item := sel.Item(A_Index)
                    } catch {
                        item := ""
                    }
                    val := ""
                    ref := ""
                    if IsObject(item) {
                        try {
                            val := item.Value
                        } catch {
                            val := ""
                        }
                        try {
                            ref := item.Reference
                        } catch {
                            ref := ""
                        }
                    }
                    if (!IsObject(ref))
                        ref := IsObject(val) ? val : item

                    dn := this._ReadDisplayName(item, val, ref)
                    fk := EdgeGeometry._ExtractFaceKey(dn)
                    if (fk == "" || !missing.Has(fk) || face_geom_map.Has(fk))
                        continue

                    meas := this._GetMeasurable(spa, ref, val)
                    if !IsObject(meas)
                        continue
                    gname := ""
                    try {
                        gname := meas.GeometryName
                    } catch {
                        gname := ""
                    }
                    geom := this._MeasureFaceGeom(meas, gname)
                    if (geom.kind != "")
                        face_geom_map[fk] := geom
                }
            }
        } finally {
            try {
                this._RestoreSelection(sel, backup)
            }
        }
        return face_geom_map
    }

    ; =========================================================================
    ; 选择集应用与命令触发
    ; =========================================================================

    static ApplySelection(hwnd, edge_refs, append := false) {
        app := this._GetApp(hwnd)
        if !IsObject(app)
            return false
        doc := this._GetActiveDoc(app)
        if !IsObject(doc)
            return false
        sel := this._GetSelection(doc)
        if !IsObject(sel)
            return false
        return this._ApplySelectionOnSel(sel, edge_refs, append, app)
    }

    static TriggerPartCommand(hwnd, cmd_kind) {
        kind := StrLower(Trim(String(cmd_kind)))
        cmd_id := ""
        if (kind == "fillet")
            cmd_id := "FilletHeader"
        else if (kind == "chamfer")
            cmd_id := "ChamferHeader"
        else
            return false

        rc := 0
        try {
            rc := CATIAConnector.start_command(hwnd, cmd_id, true, 0, "com_bifrost")
        } catch {
            rc := 0
        }
        if (rc > 0)
            return true
        return false
    }

    static IsFilletOrChamferDialogActive(hwnd) {
        if (!hwnd)
            return false
        pid := 0
        try {
            pid := WinGetPID("ahk_id " . hwnd)
        } catch {
            pid := 0
        }
        if (!pid)
            return false
        list := []
        try {
            list := WinGetList("ahk_pid " . pid)
        } catch {
            list := []
        }
        for w in list {
            if !DllCall("IsWindowVisible", "Ptr", w)
                continue
            title := ""
            try {
                title := WinGetTitle("ahk_id " . w)
            } catch {
                title := ""
            }
            if (title == "")
                continue
            low := StrLower(title)
            if (InStr(low, "fillet") || InStr(low, "chamfer") || InStr(title, "倒圆角") || InStr(title, "倒角"))
                return true
        }
        return false
    }

    ; =========================================================================
    ; 内部：通道 / Selection 工具
    ; =========================================================================

    static _GetApp(hwnd) {
        app := ""
        try {
            app := CATIAConnector.get_app_by_hwnd(hwnd, 0, "com_bifrost")
        } catch {
            app := ""
        }
        return app
    }

    static _GetActiveDoc(app) {
        if !IsObject(app)
            return ""
        doc := ""
        try {
            doc := app.ActiveDocument
        } catch {
            doc := ""
        }
        return doc
    }

    static _GetPart(doc) {
        if !IsObject(doc)
            return ""
        part := ""
        try {
            part := doc.Part
        } catch {
            part := ""
        }
        return part
    }

    static _GetWorkbenchSpa(doc) {
        if !IsObject(doc)
            return ""
        spa := ""
        try {
            spa := doc.GetWorkbench("SPAWorkbench")
        } catch {
            spa := ""
        }
        return spa
    }

    static _GetSelection(doc) {
        if !IsObject(doc)
            return ""
        sel := ""
        try {
            sel := doc.Selection
        } catch {
            sel := ""
        }
        return sel
    }

    static _GetMeasurable(spa, ref, val := "") {
        if !IsObject(spa)
            return ""
        meas := ""
        if IsObject(ref) {
            try {
                meas := spa.GetMeasurable(ref)
            } catch {
                meas := ""
            }
        }
        if (!IsObject(meas) && IsObject(val)) {
            try {
                meas := spa.GetMeasurable(val)
            } catch {
                meas := ""
            }
        }
        return meas
    }

    static _CaptureSelectionRefs(sel) {
        refs := []
        if !IsObject(sel)
            return refs
        cnt := 0
        try {
            cnt := Floor(sel.Count + 0.0)
        } catch {
            cnt := 0
        }
        Loop cnt {
            item := ""
            try {
                item := sel.Item(A_Index)
            } catch {
                item := ""
            }
            if !IsObject(item)
                continue
            ref := ""
            try {
                ref := item.Reference
            } catch {
                ref := ""
            }
            if (!IsObject(ref)) {
                val := ""
                try {
                    val := item.Value
                } catch {
                    val := ""
                }
                if IsObject(val)
                    ref := val
                else
                    ref := item
            }
            refs.Push(ref)
        }
        return refs
    }

    static _ApplySelectionOnSel(sel, refs, append := false, app := "") {
        if !IsObject(sel)
            return false
        if !IsObject(refs) {
            if (!append) {
                try {
                    sel.Clear()
                } catch {
                }
            }
            return true
        }
        if !(refs is Array)
            refs := [refs]

        ; 多边批量写入时关闭 HSO 高亮，一次刷新无闪烁
        batch_hso := (refs.Length > 1 && IsObject(app))
        prev_hso := true
        prev_rd := true
        if batch_hso {
            try prev_hso := app.HSOSynchronized
            try prev_rd := app.RefreshDisplay
            try app.HSOSynchronized := false
            try app.RefreshDisplay := false
        }

        add_ok := 0
        add_fail := 0
        try {
            if (!append) {
                try {
                    sel.Clear()
                } catch {
                }
            }
            for r in refs {
                obj := r
                ; 兼容传入 edge_rec（含 ref 字段）
                if IsObject(obj) {
                    try {
                        if obj.HasOwnProp("ref") {
                            obj := obj.ref
                        }
                    } catch {
                    }
                }
                if (!IsObject(obj)) {
                    if Trim(String(obj)) == ""
                        continue
                }
                try {
                    sel.Add(obj)
                    add_ok += 1
                } catch {
                    add_fail += 1
                }
            }
        } finally {
            if batch_hso {
                try app.HSOSynchronized := (prev_hso ? true : false)
                try app.RefreshDisplay := (prev_rd ? true : false)
            }
        }
        return (refs.Length == 0 || add_ok > 0)
    }

    static _RestoreSelection(sel, backup_refs) {
        if !IsObject(sel)
            return
        try {
            sel.Clear()
        } catch {
        }
        this._ApplySelectionOnSel(sel, backup_refs, true)
    }

    static _ReadDisplayName(item, val, ref) {
        candidates := [ref, val, item]
        ; 先遍历所有对象的 DisplayName（避免 SelectedElement.Name = 'CATIASelectedElementXXXX' 提前截断 B-Rep 名称）
        for obj in candidates {
            if !IsObject(obj)
                continue
            dn := ""
            try {
                dn := obj.DisplayName
            } catch {
                dn := ""
            }
            if IsObject(dn) {
                try {
                    dn := dn.Value
                } catch {
                    dn := ""
                }
            }
            if (!IsObject(dn) && Trim(String(dn)) != "")
                return String(dn)
        }
        for obj in candidates {
            if !IsObject(obj)
                continue
            nm := ""
            try {
                nm := obj.Name
            } catch {
                nm := ""
            }
            if IsObject(nm) {
                try {
                    nm := nm.Value
                } catch {
                    nm := ""
                }
            }
            if (!IsObject(nm) && Trim(String(nm)) != "")
                return String(nm)
        }
        return ""
    }

    ; =========================================================================
    ; 内部：Body 归属解析
    ; =========================================================================

    static _ComPtr(obj) {
        if !IsObject(obj)
            return 0
        ptr := 0
        try {
            ptr := ComObjValue(obj)
        } catch {
            ptr := 0
        }
        return ptr
    }

    static _ObjName(obj) {
        if !IsObject(obj)
            return ""
        nm := ""
        try {
            nm := obj.Name
        } catch {
            nm := ""
        }
        if IsObject(nm) {
            try {
                nm := nm.Value
            } catch {
                nm := ""
            }
        }
        if IsObject(nm)
            return ""
        return Trim(String(nm))
    }

    static _ObjTypeName(obj) {
        if !IsObject(obj)
            return ""
        tn := ""
        try {
            tn := obj.TypeName
        } catch {
            tn := ""
        }
        if IsObject(tn) {
            try {
                tn := tn.Value
            } catch {
                tn := ""
            }
        }
        if IsObject(tn)
            tn := ""
        if Trim(String(tn)) != ""
            return Trim(String(tn))
        tn := ""
        try {
            tn := obj.Type
        } catch {
            tn := ""
        }
        if IsObject(tn) {
            try {
                tn := tn.Value
            } catch {
                tn := ""
            }
        }
        if IsObject(tn)
            return ""
        return Trim(String(tn))
    }

    static _IsBodyTypeName(tn) {
        t := Trim(String(tn))
        if (t == "")
            return false
        return RegExMatch(t, "i)^(Body|HybridBody|OrderedGeometricalSet)$") > 0
    }

    static _CollectBodyObjects(part) {
        out := []
        if !IsObject(part)
            return out
        for coll_name in ["Bodies", "HybridBodies"] {
            coll := ""
            try {
                coll := part.%coll_name%
            } catch {
                coll := ""
            }
            if !IsObject(coll)
                continue
            cnt := 0
            try {
                cnt := Floor(coll.Count + 0.0)
            } catch {
                cnt := 0
            }
            if (cnt <= 0 || cnt > 4096)
                continue
            i := 1
            while (i <= cnt) {
                b := ""
                try {
                    b := coll.Item(i)
                } catch {
                    b := ""
                }
                if IsObject(b)
                    out.Push(b)
                i += 1
            }
        }
        return out
    }

    static _FindBodyObjByKey(part, key) {
        k := Trim(String(key))
        if (k == "" || !IsObject(part))
            return ""
        lk := StrLower(k)
        for coll_name in ["Bodies", "HybridBodies"] {
            coll := ""
            try {
                coll := part.%coll_name%
            } catch {
                coll := ""
            }
            if !IsObject(coll)
                continue
            try {
                b := coll.Item(k)
                if IsObject(b)
                    return b
            } catch {
            }
            cnt := 0
            try {
                cnt := Floor(coll.Count + 0.0)
            } catch {
                cnt := 0
            }
            if (cnt > 0 && cnt <= 4096) {
                i := 1
                while (i <= cnt) {
                    b := ""
                    try {
                        b := coll.Item(i)
                    } catch {
                        b := ""
                    }
                    if IsObject(b) {
                        bn := this._ObjName(b)
                        if (bn != "" && (bn == k || StrLower(bn) == lk))
                            return b
                    }
                    i += 1
                }
            }
        }
        return ""
    }

    static _FindOwningBodyObj(part, val, ref) {
        starts := []
        if IsObject(val)
            starts.Push(val)
        if IsObject(ref)
            starts.Push(ref)
        if (starts.Length == 0)
            return ""
        bodies := this._CollectBodyObjects(part)
        part_ptr := this._ComPtr(part)
        for start in starts {
            cur := start
            seen := Map()
            depth := 0
            while IsObject(cur) && depth < 16 {
                depth += 1
                ptr := this._ComPtr(cur)
                id := ptr
                if (id == 0) {
                    try {
                        id := ObjPtr(cur)
                    } catch {
                        id := 0
                    }
                }
                if (id != 0) {
                    if seen.Has(id)
                        break
                    seen[id] := true
                }
                if (part_ptr != 0 && ptr == part_ptr)
                    break
                tn := this._ObjTypeName(cur)
                if (tn != "" && RegExMatch(tn, "i)^(Part|PartDocument|Application)$") > 0)
                    break
                cn := this._ObjName(cur)

                ; 1) COM 指针匹配已知 Body
                matched := ""
                for b in bodies {
                    bptr := this._ComPtr(b)
                    if (ptr != 0 && bptr != 0 && ptr == bptr) {
                        matched := b
                        break
                    }
                }
                ; 2) 名称匹配 part.Bodies / part.HybridBodies
                if (!IsObject(matched) && cn != "") {
                    for b in bodies {
                        bn := this._ObjName(b)
                        if (bn != "" && (bn == cn || StrLower(bn) == StrLower(cn))) {
                            matched := b
                            break
                        }
                    }
                }
                if IsObject(matched) {
                    bn := this._ObjName(matched)
                    if (bn == "")
                        bn := cn
                    if (bn != "")
                        return { obj: matched, name: bn }
                }
                if this._IsBodyTypeName(tn) {
                    if (cn != "")
                        return { obj: cur, name: cn }
                }
                nxt := ""
                try {
                    nxt := cur.Parent
                } catch {
                    nxt := ""
                }
                if !IsObject(nxt)
                    break
                cur := nxt
            }
        }
        return ""
    }

    static _DnHasToken(hay, token) {
        if (token == "")
            return false
        h := StrLower(String(hay))
        t := StrLower(String(token))
        tl := StrLen(t)
        hl := StrLen(h)
        bs := Chr(92)
        pos := 1
        while (pos := InStr(h, t, true, pos)) {
            before := (pos > 1) ? SubStr(h, pos - 1, 1) : ""
            after := (pos + tl <= hl) ? SubStr(h, pos + tl, 1) : ""
            ok_b := (before == "" || before == "/" || before == bs || before == " " || before == "(")
            ok_a := (after == "" || after == "/" || after == bs || after == " " || after == ")")
            if (ok_b && ok_a)
                return true
            pos += 1
        }
        return false
    }

    static _ExtractDnBodyKey(part, dn) {
        d := Trim(String(dn))
        if (d == "")
            return ""
        bodies := this._CollectBodyObjects(part)
        for b in bodies {
            bn := this._ObjName(b)
            if (bn != "" && this._DnHasToken(d, bn))
                return bn
        }
        if RegExMatch(d, "i)(?:^|[\\/])((?:HybridBody|OrderedGeometricalSet|Body)(?:\.?\d+)?)(?=[\\/]|$)", &m) {
            tok := Trim(String(m[1]))
            if (tok == "")
                return ""
            if (bodies.Length > 0) {
                lk := StrLower(tok)
                for b in bodies {
                    bn := this._ObjName(b)
                    if (bn != "" && StrLower(bn) == lk)
                        return bn
                }
                return ""
            }
            return tok
        }
        return ""
    }

    static _ExtractBodyKey(part, val, ref, dn := "") {
        own := ""
        try {
            own := this._FindOwningBodyObj(part, val, ref)
        } catch {
            own := ""
        }
        if IsObject(own) && own.name != ""
            return own.name
        dk := ""
        try {
            dk := this._ExtractDnBodyKey(part, dn)
        } catch {
            dk := ""
        }
        if (dk != "")
            return dk
        if IsObject(part) {
            try {
                in_obj := part.InWorkObject
                if IsObject(in_obj) {
                    nm := this._ObjName(in_obj)
                    if (nm != "")
                        return nm
                }
            } catch {
            }
            try {
                main_body := part.MainBody
                if IsObject(main_body) {
                    nm := this._ObjName(main_body)
                    if (nm != "")
                        return nm
                }
            } catch {
            }
        }
        return ""
    }

    ; =========================================================================
    ; 内部：边/面测量
    ; =========================================================================

    static _BasicEdgeRecord(ref, val, idx, dn, body_key := "") {
        parsed := EdgeGeometry.ParseBRepDisplayName(dn)
        return {
            index: idx,
            ref: ref,
            value: val,
            display_name: dn,
            body_key: (body_key != "") ? String(body_key) : this._ExtractBodyKey("", val, ref, dn),
            edge_kind: parsed.edge_kind,
            face_keys: parsed.face_keys,
            is_line: false,
            is_circle: false,
            is_curve: false,
            len: 0.0,
            r: 0.0,
            dir: [0.0, 0.0, 0.0],
            axis: [0.0, 0.0, 0.0],
            start: [0.0, 0.0, 0.0],
            mid: [0.0, 0.0, 0.0],
            end: [0.0, 0.0, 0.0],
            center: [0.0, 0.0, 0.0],
            measured: false,
            points_ok: false,
            type_name: ""
        }
    }

    static _MeasureEdgeRecord(part, spa, ref, val, idx, dn, body_key := "") {
        rec := this._BasicEdgeRecord(ref, val, idx, dn, body_key)
        rec.body_key := (body_key != "") ? String(body_key) : this._ExtractBodyKey(part, val, ref, dn)
        rec.points_ok := false
        try {
            rec.type_name := String(Type(val))
        } catch {
            rec.type_name := ""
        }

        meas := this._GetMeasurable(spa, ref, val)

        if IsObject(meas) {
            rec.measured := true
            gn := ""
            try {
                gn := meas.GeometryName
            } catch {
                gn := ""
            }
            gn_int := -1
            gn_txt := ""
            if IsNumber(gn) {
                gn_int := Floor(gn + 0.0)
            } else {
                gn_txt := StrLower(Trim(String(gn)))
            }
            ; GeometryName: 10=Line, 9=Circle, 8=Curve
            if (gn_int == 10 || gn_txt == "line" || InStr(gn_txt, "line"))
                rec.is_line := true
            else if (gn_int == 9 || InStr(gn_txt, "circle"))
                rec.is_circle := true
            else if (gn_int == 8 || InStr(gn_txt, "curve"))
                rec.is_curve := true

            try {
                rec.len := this._Num(meas.Length)
            } catch {
                rec.len := 0.0
            }
            try {
                rec.r := this._Num(meas.Radius)
            } catch {
                rec.r := 0.0
            }
        }

        ; 端点与中点（9 double => start / mid / end）
        pts := this._MeasGetPointsOnCurve(meas)
        rec.points_ok := false
        if (this._PointsLookValid(pts)) {
            rec.start := [pts[1] + 0.0, pts[2] + 0.0, pts[3] + 0.0]
            rec.mid := [pts[4] + 0.0, pts[5] + 0.0, pts[6] + 0.0]
            rec.end := [pts[7] + 0.0, pts[8] + 0.0, pts[9] + 0.0]
            rec.points_ok := true
        }

        ; 方向（RectilinearTriDimFeatEdge 可直调 GetDirection）
        dir_arr := this._MeasGetDirection(meas, val)
        if (dir_arr.Length >= 3) {
            u := EdgeGeometry.VecNormalize([dir_arr[1] + 0.0, dir_arr[2] + 0.0, dir_arr[3] + 0.0])
            if (EdgeGeometry.VecLen(u) > 1.0e-12)
                rec.dir := u
        }
        if (EdgeGeometry.VecLen(rec.dir) <= 1.0e-12 && rec.is_line) {
            u := EdgeGeometry.VecNormalize(EdgeGeometry.VecSub(rec.end, rec.start))
            if (EdgeGeometry.VecLen(u) > 1.0e-12)
                rec.dir := u
        }

        ; 轴向（圆弧 / 圆）
        axis_arr := this._MeasGetAxis(meas)
        if (axis_arr.Length >= 6) {
            rec.center := [axis_arr[1] + 0.0, axis_arr[2] + 0.0, axis_arr[3] + 0.0]
            u := EdgeGeometry.VecNormalize([axis_arr[4] + 0.0, axis_arr[5] + 0.0, axis_arr[6] + 0.0])
            if (EdgeGeometry.VecLen(u) > 1.0e-12)
                rec.axis := u
        } else if (axis_arr.Length >= 3) {
            u := EdgeGeometry.VecNormalize([axis_arr[1] + 0.0, axis_arr[2] + 0.0, axis_arr[3] + 0.0])
            if (EdgeGeometry.VecLen(u) > 1.0e-12)
                rec.axis := u
        }

        if (rec.len <= 0.0 && rec.is_line) {
            d := EdgeGeometry.Dist(rec.start, rec.end)
            if (d > 0.0)
                rec.len := d
        }
        return rec
    }

    static _PointsLookValid(arr) {
        if (!IsObject(arr) || arr.Length < 9)
            return false
        s := [arr[1] + 0.0, arr[2] + 0.0, arr[3] + 0.0]
        m := [arr[4] + 0.0, arr[5] + 0.0, arr[6] + 0.0]
        e := [arr[7] + 0.0, arr[8] + 0.0, arr[9] + 0.0]
        if (EdgeGeometry.VecLen(s) <= 1.0e-12 && EdgeGeometry.VecLen(m) <= 1.0e-12 && EdgeGeometry.VecLen(e) <= 1.0e-12)
            return false
        if (EdgeGeometry.Dist(s, m) <= 1.0e-12 && EdgeGeometry.Dist(m, e) <= 1.0e-12)
            return false
        return true
    }

    static _InvokeDoubleArray(obj, method_name, alloc_len, min_len := 0) {
        if !IsObject(obj)
            return []
        need := (min_len > 0) ? min_len : alloc_len
        ; A) CATIA V5 IDispatch standard: VT_BYREF | VT_ARRAY | VT_VARIANT (0x600C) -> SAFEARRAY**
        try {
            sa := ComObjArray(12, alloc_len)
            psa := ComObjValue(sa)
            pPtr := Buffer(A_PtrSize, 0)
            NumPut("Ptr", psa, pPtr, 0)
            obj.%method_name%(ComValue(0x600C, pPtr.Ptr))
            newPsa := NumGet(pPtr, 0, "Ptr")
            if (newPsa != psa && newPsa != 0)
                sa := ComValue(0x200C, newPsa)
            arr := this._SafeArrayToArr(sa, 0)
            if (arr.Length >= need)
                return arr
        } catch {
        }
        ; B) Fallback: VT_BYREF | VT_ARRAY | VT_R8 (0x6005) -> SAFEARRAY**
        try {
            sa := ComObjArray(5, alloc_len)
            psa := ComObjValue(sa)
            pPtr := Buffer(A_PtrSize, 0)
            NumPut("Ptr", psa, pPtr, 0)
            obj.%method_name%(ComValue(0x6005, pPtr.Ptr))
            newPsa := NumGet(pPtr, 0, "Ptr")
            if (newPsa != psa && newPsa != 0)
                sa := ComValue(0x2005, newPsa)
            arr := this._SafeArrayToArr(sa, 0)
            if (arr.Length >= need)
                return arr
        } catch {
        }
        ; C) Fallback: no-arg SAFEARRAY return
        try {
            raw := obj.%method_name%()
            if IsObject(raw) {
                arr := this._SafeArrayToArr(raw, 0)
                if (arr.Length >= need)
                    return arr
            }
        } catch {
        }
        ; D) Fallback: AHK Array out parameter
        try {
            buf := []
            Loop alloc_len
                buf.Push(0.0)
            res := obj.%method_name%(buf)
            arr := this._SafeArrayToArr(IsObject(res) ? res : buf, 0)
            if (arr.Length >= need)
                return arr
        } catch {
        }
        return []
    }

    static _MeasGetPointsOnCurve(meas) {
        arr := this._InvokeDoubleArray(meas, "GetPointsOnCurve", 9, 9)
        return this._PointsLookValid(arr) ? arr : []
    }

    static _MeasGetDirection(meas, val) {
        if IsObject(val) {
            arr := this._InvokeDoubleArray(val, "GetDirection", 3, 3)
            if (arr.Length >= 3)
                return arr
        }
        if IsObject(meas) {
            arr := this._InvokeDoubleArray(meas, "GetDirection", 3, 3)
            if (arr.Length >= 3)
                return arr
        }
        return []
    }

    static _MeasGetAxis(meas) {
        arr := this._InvokeDoubleArray(meas, "GetAxis", 6, 3)
        return (arr.Length >= 3) ? arr : []
    }

    static _MeasGetPointsOnAxis(meas) {
        arr := this._InvokeDoubleArray(meas, "GetPointsOnAxis", 9, 6)
        return (arr.Length >= 6) ? arr : []
    }

    static _MeasGetCenter(meas) {
        arr := this._InvokeDoubleArray(meas, "GetCenter", 3, 3)
        return (arr.Length >= 3) ? arr : []
    }

    static _MeasGetPlane(meas) {
        arr := this._InvokeDoubleArray(meas, "GetPlane", 9, 3)
        if (arr.Length >= 3 && (EdgeGeometry.VecLen([arr[1] + 0.0, arr[2] + 0.0, arr[3] + 0.0]) > 1.0e-12))
            return arr
        return []
    }

    static _MeasureFaceGeom(meas, gname) {
        geom := {
            kind: "",
            normal: [0.0, 0.0, 0.0],
            origin: [0.0, 0.0, 0.0],
            axis: [0.0, 0.0, 0.0],
            center: [0.0, 0.0, 0.0],
            half_angle_deg: ""
        }
        if !IsObject(meas)
            return geom

        gtxt := StrLower(Trim(String(gname)))
        gn := -1
        try gn := Integer(meas.GeometryName)
        if InStr(gtxt, "plane")
            geom.kind := "plane"
        else if InStr(gtxt, "cyl")
            geom.kind := "cylinder"
        else if InStr(gtxt, "sphere")
            geom.kind := "sphere"
        else if InStr(gtxt, "cone")
            geom.kind := "cone"

        ; ---- GetPlane ----
        plan_arr := this._MeasGetPlane(meas)
        if (plan_arr.Length < 3)
            plan_arr := this._InvokeDoubleArray(meas, "GetPlane", 9, 9)
        if (plan_arr.Length >= 3) {
            nvec := [0.0, 0.0, 0.0]
            ovec := [0.0, 0.0, 0.0]
            used_cross := false
            if (plan_arr.Length >= 9) {
                d1 := [plan_arr[4] + 0.0, plan_arr[5] + 0.0, plan_arr[6] + 0.0]
                d2 := [plan_arr[7] + 0.0, plan_arr[8] + 0.0, plan_arr[9] + 0.0]
                cn := EdgeGeometry.VecCross(d1, d2)
                if (EdgeGeometry.VecLen(cn) > 1.0e-12) {
                    nvec := cn
                    ovec := [plan_arr[1] + 0.0, plan_arr[2] + 0.0, plan_arr[3] + 0.0]
                    used_cross := true
                }
            }
            if !used_cross {
                if (plan_arr.Length >= 6) {
                    v1 := [plan_arr[1] + 0.0, plan_arr[2] + 0.0, plan_arr[3] + 0.0]
                    v2 := [plan_arr[4] + 0.0, plan_arr[5] + 0.0, plan_arr[6] + 0.0]
                    l1 := EdgeGeometry.VecLen(v1)
                    l2 := EdgeGeometry.VecLen(v2)
                    if (Abs(l1 - 1.0) <= Abs(l2 - 1.0)) {
                        nvec := v1
                        ovec := v2
                    } else {
                        nvec := v2
                        ovec := v1
                    }
                } else {
                    nvec := [plan_arr[1] + 0.0, plan_arr[2] + 0.0, plan_arr[3] + 0.0]
                }
            }
            if (EdgeGeometry.VecLen(nvec) > 1.0e-12) {
                geom.normal := EdgeGeometry.VecNormalize(nvec)
                geom.origin := ovec
                if (geom.kind == "")
                    geom.kind := "plane"
            }
        }

        ; ---- GetAxis ----
        is_cyl := (InStr(gtxt, "cyl") || gn == 4)
        if is_cyl {
            axis_arr := this._InvokeDoubleArray(meas, "GetAxis", 3, 3)
            if (axis_arr.Length < 3)
                axis_arr := this._InvokeDoubleArray(meas, "GetAxis", 6, 3)
        } else {
            axis_arr := this._MeasGetAxis(meas)
        }
        if (axis_arr.Length >= 3) {
            avec := [0.0, 0.0, 0.0]
            ovec := [0.0, 0.0, 0.0]
            if (axis_arr.Length >= 6) {
                a1 := [axis_arr[1] + 0.0, axis_arr[2] + 0.0, axis_arr[3] + 0.0]
                a2 := [axis_arr[4] + 0.0, axis_arr[5] + 0.0, axis_arr[6] + 0.0]
                l1 := EdgeGeometry.VecLen(a1)
                l2 := EdgeGeometry.VecLen(a2)
                if (Abs(l1 - 1.0) <= Abs(l2 - 1.0)) {
                    avec := a1
                    ovec := a2
                } else {
                    avec := a2
                    ovec := a1
                }
            } else {
                avec := [axis_arr[1] + 0.0, axis_arr[2] + 0.0, axis_arr[3] + 0.0]
                ovec := geom.origin
            }
            if (EdgeGeometry.VecLen(avec) > 1.0e-12) {
                geom.axis := EdgeGeometry.VecNormalize(avec)
                if (EdgeGeometry.VecLen(ovec) > 1.0e-12)
                    geom.origin := ovec
                if (geom.kind == "")
                    geom.kind := "cylinder"
            }
        }

        ; ---- GetPointsOnAxis ----
        if is_cyl {
            pts_axis := this._InvokeDoubleArray(meas, "GetPointsOnAxis", 9, 3)
            if (pts_axis.Length < 3)
                pts_axis := this._InvokeDoubleArray(meas, "GetPointsOnAxis", 6, 3)
        } else {
            pts_axis := this._MeasGetPointsOnAxis(meas)
        }
        if (pts_axis.Length >= 3 && is_cyl) {
            geom.origin := [pts_axis[1] + 0.0, pts_axis[2] + 0.0, pts_axis[3] + 0.0]
            if (geom.kind == "")
                geom.kind := "cylinder"
        }
        if (pts_axis.Length >= 6) {
            p_first := [pts_axis[1] + 0.0, pts_axis[2] + 0.0, pts_axis[3] + 0.0]
            p_last := [pts_axis[pts_axis.Length - 2] + 0.0, pts_axis[pts_axis.Length - 1] + 0.0, pts_axis[pts_axis.Length] + 0.0]
            if (EdgeGeometry.VecLen(geom.origin) <= 1.0e-12 && EdgeGeometry.VecLen(geom.axis) > 1.0e-12)
                geom.origin := p_first
            if (EdgeGeometry.VecLen(geom.axis) <= 1.0e-12) {
                d := EdgeGeometry.VecSub(p_last, p_first)
                if (EdgeGeometry.VecLen(d) <= 1.0e-12) {
                    p_second := [pts_axis[4] + 0.0, pts_axis[5] + 0.0, pts_axis[6] + 0.0]
                    d := EdgeGeometry.VecSub(p_second, p_first)
                }
                u := EdgeGeometry.VecNormalize(d)
                if (EdgeGeometry.VecLen(u) > 1.0e-12) {
                    geom.axis := u
                    if (EdgeGeometry.VecLen(geom.origin) <= 1.0e-12)
                        geom.origin := p_first
                    if (geom.kind == "")
                        geom.kind := "cylinder"
                }
            }
        }

        ; ---- GetCenter ----
        center_arr := this._MeasGetCenter(meas)
        if (center_arr.Length >= 3) {
            geom.center := [center_arr[1] + 0.0, center_arr[2] + 0.0, center_arr[3] + 0.0]
            if (geom.kind == "")
                geom.kind := "sphere"
        }

        ; ---- Cone half-angle (defensive; standard Measurable does not expose it) ----
        if (geom.kind == "cone" && geom.half_angle_deg == "") {
            for prop_name in ["Angle", "HalfAngle"] {
                try {
                    ang_val := meas.%prop_name%
                    if IsNumber(ang_val) {
                        ang_f := ang_val + 0.0
                        if (ang_f > 0.0 && ang_f < 90.0) {
                            geom.half_angle_deg := ang_f
                            break
                        }
                    }
                } catch {
                }
            }
        }

        return geom
    }
}
