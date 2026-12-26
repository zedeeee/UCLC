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
    static _working_edge_query := Map()
    static _working_face_query := Map()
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
        this._working_edge_query := Map()
        this._working_face_query := Map()
    }

    static ClearCache() {
        this._cache.Clear()
        if IsObject(this._working_edge_query)
            this._working_edge_query.Clear()
        if IsObject(this._working_face_query)
            this._working_face_query.Clear()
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
        if IsObject(this._working_edge_query) && this._working_edge_query.Has(inst_key)
            this._working_edge_query.Delete(inst_key)
        if IsObject(this._working_face_query) && this._working_face_query.Has(inst_key)
            this._working_face_query.Delete(inst_key)
        return keys.Length
    }

    static EvictDeadCache(alive_keys_map := "") {
        keys := []
        dead_inst := Map()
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
            if (!ctime || String(ctime) != String(entry_ctime)) {
                keys.Push(k)
                alive_ik := ""
                try alive_ik := entry.inst_key
                if (alive_ik != "")
                    dead_inst[alive_ik] := true
            }
        }
        for k in keys
            this._cache.Delete(k)

        if IsObject(this._working_edge_query) {
            if IsObject(alive_keys_map) {
                qkeys := []
                for qk, qv in this._working_edge_query {
                    if !alive_keys_map.Has(qk)
                        qkeys.Push(qk)
                }
                for qk in qkeys
                    this._working_edge_query.Delete(qk)
            } else {
                for ik, _v in dead_inst {
                    if this._working_edge_query.Has(ik)
                        this._working_edge_query.Delete(ik)
                }
            }
        }
        if IsObject(this._working_face_query) {
            if IsObject(alive_keys_map) {
                qkeys := []
                for qk, qv in this._working_face_query {
                    if !alive_keys_map.Has(qk)
                        qkeys.Push(qk)
                }
                for qk in qkeys
                    this._working_face_query.Delete(qk)
            } else {
                for ik, _v in dead_inst {
                    if this._working_face_query.Has(ik)
                        this._working_face_query.Delete(ik)
                }
            }
        }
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
            if (!InStr(it_type, "TriDimFeatEdge")) {
                snap.ok := false
                snap.reason := "NON_SOLID_EDGE"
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
            it_type := ""
            if IsObject(item) {
                try {
                    it_type := String(item.Type)
                } catch {
                    it_type := ""
                }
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
                body_info := ""
                try {
                    body_info := this._ResolveOwningSolidBody(part, val, ref, dn)
                } catch {
                    body_info := ""
                }
                bk := IsObject(body_info) ? String(body_info.name) : ""
                rec := this._MeasureEdgeRecord(part, spa, ref, val, idx, dn, bk, it_type)
                rec.body_key := bk
                rec.result_tag := IsObject(body_info) ? String(body_info.result_tag) : ""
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

    static _SeedGet(seed_info, key, default := "") {
        if !IsObject(seed_info)
            return default
        if (seed_info is Map) {
            if seed_info.Has(key)
                return seed_info[key]
            return default
        }
        try {
            if seed_info.HasOwnProp(key)
                return seed_info.%key%
        } catch {
        }
        return default
    }

    static _PrioritizeQuery(queries, working_q) {
        out := [working_q]
        for q in queries {
            if (q != working_q)
                out.Push(q)
        }
        return out
    }

    /**
     * 严格限定于 ,sel（当前 Selection 内）的查询串，零 ,in / 零 ,all。
     * 已命中的工作查询按 inst_key 记忆并提升到第 1 位（中文 CATIA 首次即命中）。
     */
    static _BuildScopedQueries(kind, inst_key := "") {
        k := StrLower(Trim(String(kind)))
        if (k == "face") {
            queries := [
                "Topology.Face,sel",
                "CATSearch.Topology.Face,sel",
                "'Topology'.'Face',sel",
                "'拓扑'.'面',sel"
            ]
            if IsObject(this._working_face_query) && this._working_face_query.Has(inst_key) {
                wq := String(this._working_face_query[inst_key])
                if (wq != "")
                    queries := this._PrioritizeQuery(queries, wq)
            }
            return queries
        }
        queries := [
            "Topology.Edge,sel",
            "CATSearch.Topology.Edge,sel",
            "'Topology'.'Edge',sel",
            "'拓扑'.'边线',sel"
        ]
        if IsObject(this._working_edge_query) && this._working_edge_query.Has(inst_key) {
            wq := String(this._working_edge_query[inst_key])
            if (wq != "")
                queries := this._PrioritizeQuery(queries, wq)
        }
        return queries
    }

    static ScanCandidateEdges(hwnd, scope, seed_info, cfg) {
        ; 强制仅扫描所属 Body，禁止全文档 / part_visible 回退
        scope := "body"
        max_edges := this._CfgGetNum(cfg, "max_edges", 2500)
        max_ms := this._CfgGetNum(cfg, "max_ms", 3500)
        scan_mode := StrLower(Trim(String(this._CfgGet(cfg, "scan_mode", ""))))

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

        ; 解析目标 Body（key + 对象），严格由 B-Rep 特征归属解析，禁止 MainBody / InWorkObject 兜底
        seed_ref := this._SeedGet(seed_info, "ref", "")
        seed_val := this._SeedGet(seed_info, "val", "")
        if (!IsObject(seed_val))
            seed_val := this._SeedGet(seed_info, "value", "")
        seed_dn := String(this._SeedGet(seed_info, "display_name", ""))
        seed_result_tag_hint := String(this._SeedGet(seed_info, "result_tag", ""))
        if (seed_dn == "") {
            try {
                seed_dn := this._ReadDisplayName("", seed_val, seed_ref)
            } catch {
                seed_dn := ""
            }
        }

        body_info := ""
        try {
            body_info := this._ResolveOwningSolidBody(part, seed_val, seed_ref, seed_dn)
        } catch {
            body_info := ""
        }
        if (!IsObject(body_info) || !IsObject(body_info.obj)) {
            res.ok := false
            res.reason := "BODY_RESOLVE_FAILED"
            res.message := "无法识别选中边所属实体，已中止"
            return res
        }
        target_body_key := String(body_info.name)
        target_body_obj := body_info.obj
        seed_result_tag := String(body_info.result_tag)
        if (seed_result_tag == "")
            seed_result_tag := seed_result_tag_hint
        res.body_key := target_body_key

        ; 签名：Shapes.Count / Bodies.Count / target Body Shapes.Count
        sig := ""
        try {
            sig .= "S" . (part.Shapes.Count + 0)
        } catch {
        }
        try {
            sig .= "|B" . (part.Bodies.Count + 0)
        } catch {
        }
        if (target_body_key != "") {
            try {
                sig .= "|BS" . (target_body_obj.Shapes.Count + 0)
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

        is_local_bfs_mode := (scan_mode == "loop" || scan_mode == "curve_loop" || scan_mode == "ring")
        full_cache_key := this.MakeCacheKey(inst_key, doc_name, "body_full", target_body_key, sig)
        bfs_cache_key := ""
        if is_local_bfs_mode
            bfs_cache_key := this.MakeCacheKey(inst_key, doc_name, "body_bfs|" . seed_dn, target_body_key, sig)

        if (full_cache_key != "" && this._cache.Has(full_cache_key)) {
            cached := this._cache[full_cache_key]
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
        if (is_local_bfs_mode && bfs_cache_key != "" && this._cache.Has(bfs_cache_key)) {
            cached := this._cache[bfs_cache_key]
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

        t0 := this._QPC()

        ; ---- In-process 快速路径：单次 SystemService.Evaluate 批量扫描 + 测量 ----
        ip := ""
        try {
            ip := this._ScanBodyEdgesInProcess(app, target_body_key, seed_result_tag, max_edges, max_ms, this._BuildScopedQueries("edge", inst_key))
        } catch {
            ip := ""
        }
        if IsObject(ip) {
            if (String(ip.used_q) != "") {
                if IsObject(this._working_edge_query)
                    this._working_edge_query[inst_key] := String(ip.used_q)
            }
            ip_status := String(ip.status)
            if (ip_status == "OK" && ip.edges.Length > 0) {
                elapsed_ip := this._ElapsedMs(t0)
                res.ok := true
                res.reason := ""
                res.message := ""
                res.edges := ip.edges
                res.truncated := false
                res.total_seen := ip.solid_cnt
                res.from_cache := false
                res.elapsed_ms := elapsed_ip
                res.body_key := target_body_key
                res.fused := false
                if (full_cache_key != "") {
                    this._CacheStore(full_cache_key, {
                        inst_key: inst_key,
                        pid: pid,
                        ctime: ctime,
                        edges: ip.edges,
                        truncated: false,
                        total_seen: ip.solid_cnt
                    })
                }
                return res
            }
            if (ip_status == "FUSED") {
                res.ok := false
                res.reason := "TOO_MANY_EDGES"
                res.message := Format("单实体棱边超限（{1} 条 > 上限 {2} 条）", ip.solid_cnt, max_edges)
                res.truncated := true
                res.fused := true
                res.total_seen := ip.solid_cnt
                res.elapsed_ms := this._ElapsedMs(t0)
                res.from_cache := false
                res.body_key := target_body_key
                return res
            }
            if (ip_status == "TIMEOUT") {
                elapsed_ip := this._ElapsedMs(t0)
                res.ok := false
                res.reason := "TIMEOUT"
                res.message := Format("Body 扫描超时（{1:.0f}ms / 上限 {2:.0f}ms，已测 {3}/{4} 条）", elapsed_ip, max_ms, ip.measured_cnt, ip.solid_cnt)
                res.truncated := true
                res.fused := true
                res.total_seen := ip.solid_cnt
                res.elapsed_ms := elapsed_ip
                res.from_cache := false
                res.body_key := target_body_key
                return res
            }
            if (ip_status == "EMPTY") {
                res.ok := false
                res.reason := "BODY_SEARCH_FAILED"
                res.message := "当前实体未搜到有效棱边"
                res.elapsed_ms := this._ElapsedMs(t0)
                res.from_cache := false
                res.body_key := target_body_key
                return res
            }
            ; ERR / NOTFOUND / 其它异常状态：透明回退纯 COM 路径
        }

        backup := []
        ok := false
        reason := ""
        message := ""
        edges := []
        truncated := false
        fused_result := false
        total_seen := 0
        elapsed := 0.0
        prev_hso := true
        prev_rd := true
        store_key := ""

        try {
            backup := this._CaptureSelectionRefs(sel)
            ; 关闭扫描期间 HSO 高亮与刷新闪烁（CATalyst: 交还交互前必须复位 HSO）
            prev_hso := true
            try prev_hso := app.HSOSynchronized
            prev_rd := true
            try prev_rd := app.RefreshDisplay
            try app.HSOSynchronized := false
            try app.RefreshDisplay := false

            ; 严格限定单实体：sel.Clear -> sel.Add(target_body_obj) -> sel.Search(q)
            found := false
            used_q := ""
            queries := this._BuildScopedQueries("edge", inst_key)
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
                    used_q := q
                    break
                }
            }
            if (found && used_q != "") {
                if IsObject(this._working_edge_query)
                    this._working_edge_query[inst_key] := used_q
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
                message := Format("Body 扫描超时（{1:.0f}ms / 上限 {2:.0f}ms，已测 {3}/{4} 条）", elapsed, max_ms, 0, cnt_to)
            } else {
                cnt := 0
                try {
                    cnt := Floor(sel.Count + 0.0)
                } catch {
                    cnt := 0
                }
                raw_cap := Max(max_edges * 4, 12000)
                if (cnt > raw_cap) {
                    total_seen := cnt
                    reason := "TOO_MANY_EDGES"
                    truncated := true
                    fused_result := true
                    message := Format("Body 边数超限（{1} 条 > 上限 {2} 条）", cnt, max_edges)
                } else {
                    ; ---- Pass 1: 零 SPA 元数据过滤（TriDimFeatEdge 硬过滤 + 线框/边界排除 + ResultOUT 标签一致性） ----
                    raw_recs := []
                    broken_timeout := false
                    Loop cnt {
                        idx := A_Index
                        elapsed := this._ElapsedMs(t0)
                        if (elapsed > max_ms) {
                            broken_timeout := true
                            truncated := true
                            reason := "TIMEOUT"
                            message := Format("Body 扫描超时（{1:.0f}ms / 上限 {2:.0f}ms，已测 {3}/{4} 条）", elapsed, max_ms, raw_recs.Length, cnt)
                            break
                        }
                        item := ""
                        try {
                            item := sel.Item2(idx)
                        } catch {
                            try {
                                item := sel.Item(idx)
                            } catch {
                                item := ""
                            }
                        }
                        if !IsObject(item)
                            continue
                        it_type := ""
                        try {
                            it_type := String(item.Type)
                        } catch {
                            it_type := ""
                        }
                        ; 严格仅保留三维实体棱边：排除草图/线框 (*MonoDimFeatEdge) 与 GSD 曲面 (*BiDimFeatEdge)
                        if (!InStr(it_type, "TriDimFeatEdge"))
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
                        if (InStr(dn, "Selection_WireREdge:", false) || InStr(dn, "BorderREdge", false) || InStr(dn, "BEdge:", false))
                            continue
                        item_cand := EdgeGeometry.ExtractBRepFeatureCandidates(dn)
                        if (seed_result_tag != "" && item_cand.result_tag != "" && item_cand.result_tag != seed_result_tag)
                            continue
                        parsed_item := EdgeGeometry.ParseBRepDisplayName(dn)
                        rec := this._BasicEdgeRecord(ref, val, raw_recs.Length + 1, dn, target_body_key)
                        rec.measured := false
                        rec.edge_type := it_type
                        rec.result_tag := item_cand.result_tag
                        rec.faces := parsed_item.faces
                        raw_recs.Push(rec)
                    }

                    if (!broken_timeout) {
                        solid_cnt := raw_recs.Length
                        elapsed := this._ElapsedMs(t0)
                        if (solid_cnt == 0) {
                            ok := false
                            reason := "BODY_SEARCH_FAILED"
                            message := "当前实体未搜到有效棱边"
                        } else if (is_local_bfs_mode && solid_cnt > 250) {
                            ; ---- Branch A: 局部面图 BFS 懒测量（loop/curve_loop/ring 大实体） ----
                            seed_idx := 0
                            if (seed_dn != "") {
                                Loop solid_cnt {
                                    r_tmp := raw_recs[A_Index]
                                    if (String(r_tmp.display_name) == seed_dn) {
                                        seed_idx := A_Index
                                        break
                                    }
                                }
                            }
                            if (seed_idx == 0)
                                seed_idx := 1
                            bfs_max_hops := (scan_mode == "ring") ? 48 : 10
                            bfs_max_nodes := (scan_mode == "ring") ? 280 : 320
                            bfs := EdgeGeometry.BuildFaceGraphBfsIndices(raw_recs, seed_idx, bfs_max_hops, bfs_max_nodes)
                            measured_edges := []
                            timed_out := false
                            for bi in bfs.indices {
                                if (bi < 1 || bi > solid_cnt)
                                    continue
                                elapsed := this._ElapsedMs(t0)
                                if (elapsed > max_ms) {
                                    timed_out := true
                                    truncated := true
                                    reason := "TIMEOUT"
                                    message := Format("Body 扫描超时（{1:.0f}ms / 上限 {2:.0f}ms，已测 {3}/{4} 条）", elapsed, max_ms, measured_edges.Length, solid_cnt)
                                    break
                                }
                                r := raw_recs[bi]
                                rec_m := this._MeasureEdgeRecord(part, spa, r.ref, r.value, measured_edges.Length + 1, r.display_name, target_body_key, r.edge_type)
                                rec_m.result_tag := r.result_tag
                                rec_m.faces := r.faces
                                measured_edges.Push(rec_m)
                            }
                            edges := measured_edges
                            total_seen := solid_cnt
                            if (!timed_out) {
                                if (edges.Length == 0) {
                                    ok := false
                                    reason := "BODY_SEARCH_FAILED"
                                    message := "当前实体未搜到有效棱边"
                                } else {
                                    ok := true
                                    reason := ""
                                    message := ""
                                    store_key := bfs_cache_key
                                }
                            }
                        } else {
                            ; ---- Branch B: 全单实体测量 ----
                            if (solid_cnt > max_edges) {
                                ok := false
                                truncated := true
                                fused_result := true
                                reason := "TOO_MANY_EDGES"
                                total_seen := solid_cnt
                                message := Format("单实体棱边超限（{1} 条 > 上限 {2} 条）", solid_cnt, max_edges)
                            } else {
                                measured_edges := []
                                timed_out := false
                                Loop solid_cnt {
                                    r := raw_recs[A_Index]
                                    elapsed := this._ElapsedMs(t0)
                                    if (elapsed > max_ms) {
                                        timed_out := true
                                        truncated := true
                                        reason := "TIMEOUT"
                                        message := Format("Body 扫描超时（{1:.0f}ms / 上限 {2:.0f}ms，已测 {3}/{4} 条）", elapsed, max_ms, measured_edges.Length, solid_cnt)
                                        break
                                    }
                                    rec_m := this._MeasureEdgeRecord(part, spa, r.ref, r.value, measured_edges.Length + 1, r.display_name, target_body_key, r.edge_type)
                                    rec_m.result_tag := r.result_tag
                                    rec_m.faces := r.faces
                                    measured_edges.Push(rec_m)
                                }
                                edges := measured_edges
                                total_seen := solid_cnt
                                if (!timed_out) {
                                    if (edges.Length == 0) {
                                        ok := false
                                        reason := "BODY_SEARCH_FAILED"
                                        message := "当前实体未搜到有效棱边"
                                    } else {
                                        ok := true
                                        reason := ""
                                        message := ""
                                        store_key := full_cache_key
                                    }
                                }
                            }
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

        elapsed := this._ElapsedMs(t0)
        res.ok := ok
        res.reason := reason
        res.message := message
        res.edges := edges
        res.truncated := truncated
        res.total_seen := total_seen
        res.elapsed_ms := elapsed
        res.from_cache := false
        res.body_key := target_body_key
        res.fused := fused_result

        if (ok && store_key != "")
            this._CacheStore(store_key, {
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
        missing_frags := Map()
        first_edge := ""
        for e in matched_edges {
            if !IsObject(e)
                continue
            if !IsObject(first_edge)
                first_edge := e
            fks := EdgeGeometry._EnsureFaceKeys(e)
            dn_e := ""
            try {
                dn_e := String(e.display_name)
            } catch {
                dn_e := ""
            }
            faces_e := []
            if (dn_e != "") {
                parsed_e := EdgeGeometry.ParseBRepDisplayName(dn_e)
                if IsObject(parsed_e) && (parsed_e.faces is Array)
                    faces_e := parsed_e.faces
            }
            for i, fk in fks {
                if (fk == "")
                    continue
                if (face_geom_map.Has(fk))
                    continue
                if (!missing.Has(fk)) {
                    missing[fk] := true
                    missing_list.Push(fk)
                }
                if (!missing_frags.Has(fk) && i <= faces_e.Length && String(faces_e[i]) != "")
                    missing_frags[fk] := String(faces_e[i])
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
        part := this._GetPart(doc)

        ; 解析所属实体（严格单实体归属；用于 BRep 面直接引用与 ,sel 单实体回退）
        body_info := ""
        if IsObject(part) && IsObject(first_edge) {
            e_val := ""
            e_ref := ""
            e_dn := ""
            try {
                e_val := first_edge.value
            } catch {
                e_val := ""
            }
            if (!IsObject(e_val)) {
                try {
                    e_val := first_edge.val
                } catch {
                    e_val := ""
                }
            }
            try {
                e_ref := first_edge.ref
            } catch {
                e_ref := ""
            }
            try {
                e_dn := String(first_edge.display_name)
            } catch {
                e_dn := ""
            }
            try {
                body_info := this._ResolveOwningSolidBody(part, e_val, e_ref, e_dn)
            } catch {
                body_info := ""
            }
        }

        ; ---- Step 0: In-process 批量面几何测量（单次 Evaluate，失败自动回退 COM） ----
        if (missing.Count > 0 && IsObject(body_info) && String(body_info.name) != "") {
            try {
                max_ms_ip := this._CfgGetNum(cfg, "max_ms", 3500)
                max_faces_ip := this._CfgGetNum(cfg, "max_faces", 2500)
                inst_key_ip := ""
                try inst_key_ip := this.GetInstanceKey(hwnd)
                queries_ip := this._BuildScopedQueries("face", inst_key_ip)
                missing_keys_ip := []
                for fk_m in missing_list {
                    if (missing.Has(fk_m))
                        missing_keys_ip.Push(fk_m)
                }
                ipf := this._EnsureFaceGeomsInProcess(app, String(body_info.name), missing_keys_ip, max_faces_ip, max_ms_ip, queries_ip, face_geom_map)
                if IsObject(ipf) {
                    if (String(ipf.used_q) != "" && IsObject(this._working_face_query))
                        this._working_face_query[inst_key_ip] := String(ipf.used_q)
                    if IsObject(ipf.resolved) {
                        for fk_r in ipf.resolved {
                            if missing.Has(fk_r)
                                missing.Delete(fk_r)
                        }
                    }
                }
            } catch {
            }
        }

        ; ---- Step 1: 直接 BRep 面引用（零 Selection 搜索、零 SPA 全文档扫描） ----
        if IsObject(part) && IsObject(body_info) && IsObject(body_info.obj) {
            ctx_obj := IsObject(body_info.result_feat_obj) ? body_info.result_feat_obj : body_info.obj
            for fk, frag in missing_frags {
                if (fk == "" || frag == "" || !missing.Has(fk) || face_geom_map.Has(fk))
                    continue
                fref := ""
                try {
                    fref := part.CreateReferenceFromBRepName("RSur:(" . frag . ";WithPermanentBody;WithoutBuildError;WithSelectingFeatureSupport;MFBRepVersion_CXR15)", ctx_obj)
                } catch {
                    fref := ""
                }
                if !IsObject(fref) {
                    try {
                        fref := part.CreateReferenceFromBRepName("RSur:(" . frag . ");WithPermanentBody;WithoutBuildError;WithSelectingFeatureSupport;MFBRepVersion_CXR15", ctx_obj)
                    } catch {
                        fref := ""
                    }
                }
                if !IsObject(fref)
                    continue
                meas := ""
                try {
                    meas := spa.GetMeasurable(fref)
                } catch {
                    meas := ""
                }
                if !IsObject(meas)
                    continue
                gname := ""
                try {
                    gname := meas.GeometryName
                } catch {
                    gname := ""
                }
                geom := this._MeasureFaceGeom(meas, gname)
                if (geom.kind != "") {
                    face_geom_map[fk] := geom
                    missing.Delete(fk)
                }
            }
        }

        ; ---- Step 2: 仍缺失的面仅用单实体 ,sel 面查询回退（零 ,in / 零 ,all） ----
        if (missing.Count > 0 && IsObject(body_info) && IsObject(body_info.obj)) {
            sel := this._GetSelection(doc)
            if IsObject(sel) {
                max_ms := this._CfgGetNum(cfg, "max_ms", 3500)
                max_faces := this._CfgGetNum(cfg, "max_faces", 2500)
                inst_key := ""
                try {
                    inst_key := this.GetInstanceKey(hwnd)
                } catch {
                    inst_key := ""
                }
                queries := this._BuildScopedQueries("face", inst_key)

                t0 := this._QPC()
                backup := []
                prev_hso := true
                prev_rd := true
                try {
                    backup := this._CaptureSelectionRefs(sel)
                    prev_hso := true
                    try prev_hso := app.HSOSynchronized
                    prev_rd := true
                    try prev_rd := app.RefreshDisplay
                    try app.HSOSynchronized := false
                    try app.RefreshDisplay := false

                    found := false
                    used_q := ""
                    for q in queries {
                        try {
                            sel.Clear()
                            sel.Add(body_info.obj)
                            sel.Search(q)
                        } catch {
                            continue
                        }
                        cnt_q := 0
                        try {
                            cnt_q := Floor(sel.Count + 0.0)
                        } catch {
                            cnt_q := 0
                        }
                        if (cnt_q > 0) {
                            found := true
                            used_q := q
                            break
                        }
                    }
                    if (found && used_q != "") {
                        if IsObject(this._working_face_query)
                            this._working_face_query[inst_key] := used_q
                        cnt := 0
                        try {
                            cnt := Floor(sel.Count + 0.0)
                        } catch {
                            cnt := 0
                        }
                        if (cnt > max_faces)
                            cnt := max_faces
                        Loop cnt {
                            if (missing.Count <= 0)
                                break
                            if (this._ElapsedMs(t0) > max_ms)
                                break
                            item := ""
                            try {
                                item := sel.Item2(A_Index)
                            } catch {
                                try {
                                    item := sel.Item(A_Index)
                                } catch {
                                    item := ""
                                }
                            }
                            if !IsObject(item)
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
                            if (geom.kind != "") {
                                face_geom_map[fk] := geom
                                missing.Delete(fk)
                            }
                        }
                    }
                } finally {
                    try {
                        this._RestoreSelection(sel, backup)
                    }
                    try app.HSOSynchronized := (prev_hso ? true : false)
                    try app.RefreshDisplay := (prev_rd ? true : false)
                }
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

        ; ---- In-process 应用：识别 __uclc_brep_ref 描述符（单次 Evaluate 恢复/追加选择） ----
        scan_list := (edge_refs is Array) ? edge_refs : [edge_refs]
        has_brep := false
        body_name := ""
        target_dns := []
        seen_dn := Map()
        for item in scan_list {
            obj := item
            if IsObject(obj) {
                try {
                    if obj.HasOwnProp("ref")
                        obj := obj.ref
                } catch {
                }
            }
            if this._IsBrepRefDescriptor(obj) {
                has_brep := true
                bn := ""
                try {
                    bn := String(obj.body_name)
                } catch {
                    bn := ""
                }
                if (body_name == "" && bn != "")
                    body_name := bn
                dn := ""
                try {
                    dn := String(obj.dn)
                } catch {
                    dn := ""
                }
                if (dn != "" && !seen_dn.Has(dn)) {
                    seen_dn[dn] := true
                    target_dns.Push(dn)
                }
            }
        }
        if (has_brep && body_name != "") {
            inst_key := ""
            try inst_key := this.GetInstanceKey(hwnd)
            ok_ip := false
            try {
                ok_ip := this._ApplyBrepSelectionInProcess(app, body_name, target_dns, append ? true : false, this._BuildScopedQueries("edge", inst_key))
            } catch {
                ok_ip := false
            }
            return ok_ip ? true : false
        }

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
        root_hwnd := hwnd
        try {
            r := DllCall("GetAncestor", "Ptr", hwnd, "UInt", 2, "Ptr")
            if (r)
                root_hwnd := r
        } catch {
            root_hwnd := hwnd
        }
        list := []
        try {
            list := WinGetList("ahk_pid " . pid)
        } catch {
            list := []
        }
        for w in list {
            if (!w)
                continue
            if !DllCall("IsWindowVisible", "Ptr", w)
                continue
            ; 主 CATIA 根窗口（标题常含当前文档名）绝不可能作为命令对话框匹配
            if (w == root_hwnd)
                continue
            owner := 0
            try {
                owner := DllCall("GetWindow", "Ptr", w, "UInt", 4, "Ptr")
            } catch {
                owner := 0
            }
            cls := ""
            try {
                cls := StrLower(String(WinGetClass("ahk_id " . w)))
            } catch {
                cls := ""
            }
            ; 仅 owned 子窗口或 #32770 标准对话框才可能是 Fillet/Chamfer 命令对话框
            if (owner == 0 && cls != "#32770")
                continue
            title := ""
            try {
                title := WinGetTitle("ahk_id " . w)
            } catch {
                title := ""
            }
            if (title == "")
                continue
            if this._IsDialogCandidateWindow(w, root_hwnd, owner, cls, title)
                return true
        }
        return false
    }

    /**
     * 纯判定：仅 owned 子窗口 / #32770 对话框才可能是倒圆角/倒角命令对话框；
     * 根主窗口（标题可能含文档名）与无主非对话框顶层窗口一律排除。
     */
    static _IsDialogCandidateWindow(w, root_hwnd, owner_hwnd, cls, title) {
        if (!w)
            return false
        if (root_hwnd && w == root_hwnd)
            return false
        lcls := StrLower(Trim(String(cls)))
        if (!owner_hwnd && lcls != "#32770")
            return false
        t := String(title)
        if (t == "")
            return false
        low := StrLower(t)
        if (InStr(low, "fillet") || InStr(low, "chamfer") || InStr(t, "倒圆角") || InStr(t, "倒角"))
            return true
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

    /**
     * 仅收集 part.Bodies（三维实体 Body），严禁包含 part.HybridBodies。
     */
    static _CollectSolidBodies(part) {
        out := []
        if !IsObject(part)
            return out
        coll := ""
        try {
            coll := part.Bodies
        } catch {
            coll := ""
        }
        if !IsObject(coll)
            return out
        cnt := 0
        try {
            cnt := Floor(coll.Count + 0.0)
        } catch {
            cnt := 0
        }
        if (cnt <= 0 || cnt > 4096)
            return out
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
        return out
    }

    /**
     * 将节点匹配到 part.Bodies 中的实体（COM 指针 / 对象指针 / 名称大小写不敏感）。
     */
    static _MatchSolidBodyByObj(obj, bodies) {
        if (!IsObject(obj) || !(bodies is Array))
            return ""
        ptr := this._ComPtr(obj)
        optr := 0
        try {
            optr := ObjPtr(obj)
        } catch {
            optr := 0
        }
        for b in bodies {
            if !IsObject(b)
                continue
            bptr := this._ComPtr(b)
            if (ptr != 0 && bptr != 0 && ptr == bptr)
                return b
            if (optr != 0) {
                boptr := 0
                try {
                    boptr := ObjPtr(b)
                } catch {
                    boptr := 0
                }
                if (boptr != 0 && boptr == optr)
                    return b
            }
        }
        cn := this._ObjName(obj)
        if (cn != "") {
            lcn := StrLower(cn)
            for b in bodies {
                bn := this._ObjName(b)
                if (bn != "" && StrLower(bn) == lcn)
                    return b
            }
        }
        return ""
    }

    static _ObjInBooleanOperation(obj) {
        in_bool := false
        if !IsObject(obj)
            return false
        try {
            in_bool := obj.InBooleanOperation ? true : false
        } catch {
            in_bool := false
        }
        return in_bool
    }

    /**
     * 沿 .Parent 向上攀爬（最多 24 步，环保护）：
     *   - 遇到 Body（COM 指针 / Bodies 名称匹配 / _ObjTypeName == "Body"）时记录为 best_body；
     *   - InBooleanOperation == true 的子实体（布尔装配子 Body）继续向上穿透布尔特征链；
     *   - InBooleanOperation == false 且命中 part.Bodies 的顶层实体立即返回；
     *   - 遇到 Part / 循环 / 链尾则返回 best_body 或 ""。
     */
    static _ClimbToTopLevelBody(part, start_obj, bodies) {
        if !IsObject(start_obj)
            return ""
        if !(bodies is Array)
            bodies := []
        part_ptr := this._ComPtr(part)
        part_optr := 0
        try {
            part_optr := ObjPtr(part)
        } catch {
            part_optr := 0
        }
        seen := Map()
        cur := start_obj
        best_body := ""
        depth := 0
        while (IsObject(cur) && depth < 24) {
            depth += 1
            ptr := this._ComPtr(cur)
            oid := 0
            try {
                oid := ObjPtr(cur)
            } catch {
                oid := 0
            }
            id := (ptr != 0) ? ptr : oid
            if (id != 0) {
                if seen.Has(id)
                    break
                seen[id] := true
            }
            if ((part_ptr != 0 && ptr != 0 && ptr == part_ptr) || (part_optr != 0 && oid != 0 && oid == part_optr))
                break
            tn := this._ObjTypeName(cur)
            if (tn != "" && RegExMatch(tn, "i)^(Part|PartDocument|Application)$") > 0)
                break

            matched_b := this._MatchSolidBodyByObj(cur, bodies)
            is_body := IsObject(matched_b) || (tn != "" && StrLower(Trim(tn)) == "body")
            if (is_body) {
                node := IsObject(matched_b) ? matched_b : cur
                in_bool := this._ObjInBooleanOperation(node)
                if (!in_bool && node != cur)
                    in_bool := this._ObjInBooleanOperation(cur)
                best_body := node
                if (!in_bool && IsObject(matched_b)) {
                    nm := this._ObjName(matched_b)
                    if (nm == "")
                        nm := this._ObjName(cur)
                    return { obj: matched_b, name: nm }
                }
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
        if IsObject(best_body)
            return { obj: best_body, name: this._ObjName(best_body) }
        return ""
    }

    /**
     * 解析棱边所属顶层实体（严格归属，绝不回退 MainBody / InWorkObject / 全文档）：
     *   1) 外层 _ResultOUT 特征 -> FindObjectByName -> .Parent 上溯（穿透布尔子实体）
     *   2) 内层 Brp:(Feat;...) 特征 -> FindObjectByName -> .Parent 上溯
     *   3) COM .Parent 上溯（仅匹配 part.Bodies）
     *   4) 仅当 part.Bodies.Length == 1 时回退单实体；多实体歧义返回 ""
     */
    static _ResolveOwningSolidBody(part, val, ref, dn := "") {
        if !IsObject(part)
            return ""
        d := String(dn)
        if (d == "") {
            try {
                d := this._ReadDisplayName("", val, ref)
            } catch {
                d := ""
            }
        }
        cand := EdgeGeometry.ExtractBRepFeatureCandidates(d)
        bodies := this._CollectSolidBodies(part)

        ; Priority 1: 外层 <Feat>_ResultOUT
        if (cand.result_feat != "") {
            feat := ""
            try {
                feat := part.FindObjectByName(cand.result_feat)
            } catch {
                feat := ""
            }
            if IsObject(feat) {
                top := ""
                try {
                    top := this._ClimbToTopLevelBody(part, feat, bodies)
                } catch {
                    top := ""
                }
                if IsObject(top) && top.name != ""
                    return { obj: top.obj, name: top.name, result_tag: cand.result_tag, result_feat_obj: feat, source: "result_out" }
            }
        }

        ; Priority 2: 内层 Brp:(Feat;...) 特征
        for fname in cand.brp_features {
            if (fname == "")
                continue
            feat := ""
            try {
                feat := part.FindObjectByName(fname)
            } catch {
                feat := ""
            }
            if IsObject(feat) {
                top := ""
                try {
                    top := this._ClimbToTopLevelBody(part, feat, bodies)
                } catch {
                    top := ""
                }
                if IsObject(top) && top.name != ""
                    return { obj: top.obj, name: top.name, result_tag: cand.result_tag, result_feat_obj: feat, source: "brp_feature" }
            }
        }

        ; Priority 3: COM .Parent 上溯（仅 val / ref）
        starts := []
        if IsObject(val)
            starts.Push(val)
        if IsObject(ref)
            starts.Push(ref)
        for start in starts {
            top := ""
            try {
                top := this._ClimbToTopLevelBody(part, start, bodies)
            } catch {
                top := ""
            }
            if IsObject(top) && top.name != ""
                return { obj: top.obj, name: top.name, result_tag: cand.result_tag, result_feat_obj: "", source: "com_parent" }
        }

        ; Priority 4: 仅严格单实体回退
        if (bodies.Length == 1) {
            return {
                obj: bodies[1],
                name: this._ObjName(bodies[1]),
                result_tag: cand.result_tag,
                result_feat_obj: "",
                source: "single_body_fallback"
            }
        }
        return ""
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
            own := this._ResolveOwningSolidBody(part, val, ref, dn)
        } catch {
            own := ""
        }
        if IsObject(own) && own.name != ""
            return own.name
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

    static _MeasureEdgeRecord(part, spa, ref, val, idx, dn, body_key := "", edge_type := "") {
        rec := this._BasicEdgeRecord(ref, val, idx, dn, body_key)
        rec.body_key := (body_key != "") ? String(body_key) : this._ExtractBodyKey(part, val, ref, dn)
        rec.points_ok := false
        try {
            rec.type_name := String(Type(val))
        } catch {
            rec.type_name := ""
        }

        meas := this._GetMeasurable(spa, ref, val)
        if !IsObject(meas)
            return rec

        rec.measured := true

        ; ---- 快路径：已知直线实体边（RectilinearTriDimFeatEdge） ----
        is_rect := (InStr(String(edge_type), "Rectilinear") > 0)
        if is_rect {
            rec.is_line := true
            pts := this._MeasGetPointsOnCurve(meas)
            if (this._PointsLookValid(pts)) {
                rec.start := [pts[1] + 0.0, pts[2] + 0.0, pts[3] + 0.0]
                rec.mid := [pts[4] + 0.0, pts[5] + 0.0, pts[6] + 0.0]
                rec.end := [pts[7] + 0.0, pts[8] + 0.0, pts[9] + 0.0]
                rec.points_ok := true
                u := EdgeGeometry.VecNormalize(EdgeGeometry.VecSub(rec.end, rec.start))
                if (EdgeGeometry.VecLen(u) > 1.0e-12)
                    rec.dir := u
                d := EdgeGeometry.Dist(rec.start, rec.end)
                if (d > 0.0)
                    rec.len := d
            }
            if (!rec.points_ok || EdgeGeometry.VecLen(rec.dir) <= 1.0e-12) {
                if (rec.len <= 0.0) {
                    try {
                        rec.len := this._Num(meas.Length)
                    } catch {
                        rec.len := 0.0
                    }
                }
                dir_arr := this._MeasGetDirection(meas, val)
                if (dir_arr.Length >= 3) {
                    u2 := EdgeGeometry.VecNormalize([dir_arr[1] + 0.0, dir_arr[2] + 0.0, dir_arr[3] + 0.0])
                    if (EdgeGeometry.VecLen(u2) > 1.0e-12)
                        rec.dir := u2
                }
            }
            return rec
        }

        ; ---- 通用路径 ----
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

        ; 端点与中点（9 double => start / mid / end）
        pts := this._MeasGetPointsOnCurve(meas)
        if (this._PointsLookValid(pts)) {
            rec.start := [pts[1] + 0.0, pts[2] + 0.0, pts[3] + 0.0]
            rec.mid := [pts[4] + 0.0, pts[5] + 0.0, pts[6] + 0.0]
            rec.end := [pts[7] + 0.0, pts[8] + 0.0, pts[9] + 0.0]
            rec.points_ok := true
        }

        if (rec.is_line) {
            if (rec.points_ok) {
                u := EdgeGeometry.VecNormalize(EdgeGeometry.VecSub(rec.end, rec.start))
                if (EdgeGeometry.VecLen(u) > 1.0e-12)
                    rec.dir := u
                d := EdgeGeometry.Dist(rec.start, rec.end)
                if (d > 0.0)
                    rec.len := d
            }
            if (!rec.points_ok || rec.len <= 0.0 || EdgeGeometry.VecLen(rec.dir) <= 1.0e-12) {
                if (rec.len <= 0.0) {
                    try {
                        rec.len := this._Num(meas.Length)
                    } catch {
                        rec.len := 0.0
                    }
                }
                dir_arr := this._MeasGetDirection(meas, val)
                if (dir_arr.Length >= 3) {
                    u2 := EdgeGeometry.VecNormalize([dir_arr[1] + 0.0, dir_arr[2] + 0.0, dir_arr[3] + 0.0])
                    if (EdgeGeometry.VecLen(u2) > 1.0e-12)
                        rec.dir := u2
                }
                if (rec.len <= 0.0 && rec.points_ok) {
                    dd := EdgeGeometry.Dist(rec.start, rec.end)
                    if (dd > 0.0)
                        rec.len := dd
                }
            }
        } else if (rec.is_circle) {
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
        } else {
            try {
                rec.len := this._Num(meas.Length)
            } catch {
                rec.len := 0.0
            }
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

    ; =========================================================================
    ; In-process SystemService.Evaluate 批量引擎（零 SPA 往返，失败透明回退 COM）
    ; =========================================================================

    static _IsBrepRefDescriptor(obj) {
        if !IsObject(obj)
            return false
        try {
            if obj.HasOwnProp("__uclc_brep_ref") && obj.__uclc_brep_ref
                return true
        } catch {
        }
        return false
    }

    static _EvalVbs(app, vbs, args) {
        if !IsObject(app)
            return ""
        res := ""
        try {
            res := app.SystemService.Evaluate(vbs, 1, "CATMain", args)
        } catch {
            return ""
        }
        if IsObject(res) {
            rv := ""
            try {
                rv := String(res.Value)
            } catch {
                try {
                    rv := String(res)
                } catch {
                    return ""
                }
            }
            return rv
        }
        return String(res)
    }

    static _ParseCsvDoubles(s) {
        out := []
        t := Trim(String(s))
        if (t == "")
            return out
        parts := StrSplit(t, ",")
        for p in parts
            out.Push(this._Num(Trim(p)))
        return out
    }

    static _JoinTab(items) {
        out := ""
        if !IsObject(items)
            return out
        for i, v in items {
            if (i > 1)
                out .= Chr(9)
            out .= String(v)
        }
        return out
    }

    static _ScanBodyEdgesInProcess(app, body_name, seed_result_tag, max_edges, max_ms, queries) {
        bn := Trim(String(body_name))
        if (!IsObject(app) || bn == "")
            return ""
        queries_joined := this._JoinTab(queries)
        if (queries_joined == "")
            return ""
        vbs := '
(
Function FmtNum(v)
    On Error Resume Next
    FmtNum = Replace(CStr(v), Chr(44), Chr(46))
End Function

Sub RestoreEnv(sel, backupRefs, backupCount, prevHso, prevRd)
    On Error Resume Next
    sel.Clear
    Dim j, o
    For j = 0 To backupCount - 1
        If IsObject(backupRefs(j)) Then
            Set o = backupRefs(j)
            If Not (o Is Nothing) Then
                sel.Add o
            End If
        End If
    Next
    CATIA.HSOSynchronized = prevHso
    CATIA.RefreshDisplay = prevRd
End Sub

Function CATMain(bodyName, seedTag, maxEdges, maxMs, queriesJoined)
    On Error Resume Next
    Dim doc, part, sel, body
    Dim backupRefs(), backupCount, c0, bi, it, r, rf
    Dim prevHso, prevRd, tStart, dtMs
    Dim qList, qi, q, usedQ, cnt
    Dim i, tp, dn, solidCnt, skip
    Dim keptRefs(), keptTypes(), keptDns()
    Dim spa, meas, pts(8), outLines(), k, ln, gn, rad, ptsOk, ptsCsv, extraCsv
    Dim ctr(2), ax(2), dir3(2)

    Set doc = CATIA.ActiveDocument
    Set part = doc.Part
    Set sel = doc.Selection

    Set body = Nothing
    Err.Clear
    Set body = part.Bodies.Item(bodyName)
    If Err.Number <> 0 Then
        CATMain = "ERR" & Chr(9) & "NO_BODY"
        Exit Function
    End If
    If Not IsObject(body) Then
        CATMain = "ERR" & Chr(9) & "NO_BODY"
        Exit Function
    End If
    If body Is Nothing Then
        CATMain = "ERR" & Chr(9) & "NO_BODY"
        Exit Function
    End If

    c0 = 0
    Err.Clear
    c0 = sel.Count2
    If Err.Number <> 0 Then c0 = 0
    ReDim backupRefs(0)
    If c0 > 0 Then ReDim backupRefs(c0 - 1)
    backupCount = c0
    For bi = 1 To c0
        Set it = Nothing
        Err.Clear
        Set it = sel.Item2(bi)
        If Err.Number = 0 And IsObject(it) Then
            Set r = Nothing
            Err.Clear
            Set r = it.Reference
            If Err.Number <> 0 Or Not IsObject(r) Then
                Err.Clear
                Set r = Nothing
                Set r = it.Value
            End If
            If Err.Number = 0 And IsObject(r) Then
                If Not (r Is Nothing) Then
                    Set backupRefs(bi - 1) = r
                End If
            End If
        End If
    Next

    prevHso = True
    Err.Clear
    prevHso = CATIA.HSOSynchronized
    If Err.Number <> 0 Then prevHso = True
    prevRd = True
    Err.Clear
    prevRd = CATIA.RefreshDisplay
    If Err.Number <> 0 Then prevRd = True
    Err.Clear
    CATIA.HSOSynchronized = False
    CATIA.RefreshDisplay = False

    tStart = Timer

    usedQ = ""
    qList = Split(queriesJoined, Chr(9))
    For qi = 0 To UBound(qList)
        q = qList(qi)
        If Len(q) > 0 Then
            Err.Clear
            sel.Clear
            sel.Add body
            Err.Clear
            sel.Search q
            If Err.Number = 0 Then
                cnt = 0
                Err.Clear
                cnt = sel.Count2
                If Err.Number = 0 And cnt > 0 Then
                    usedQ = q
                    Exit For
                End If
            End If
        End If
    Next

    If usedQ = "" Then
        RestoreEnv sel, backupRefs, backupCount, prevHso, prevRd
        CATMain = "NOTFOUND"
        Exit Function
    End If

    cnt = 0
    Err.Clear
    cnt = sel.Count2
    If Err.Number <> 0 Then cnt = 0
    If cnt <= 0 Then
        RestoreEnv sel, backupRefs, backupCount, prevHso, prevRd
        CATMain = "EMPTY" & Chr(9) & usedQ & Chr(9) & CStr(cnt)
        Exit Function
    End If

    ReDim keptRefs(cnt)
    ReDim keptTypes(cnt)
    ReDim keptDns(cnt)
    solidCnt = 0

    For i = 1 To cnt
        If (i Mod 64) = 1 Then
            dtMs = (Timer - tStart) * 1000
            If dtMs < 0 Then dtMs = dtMs + 86400000
            If dtMs > maxMs Then
                RestoreEnv sel, backupRefs, backupCount, prevHso, prevRd
                CATMain = "TIMEOUT" & Chr(9) & usedQ & Chr(9) & CStr(solidCnt) & Chr(9) & CStr(cnt)
                Exit Function
            End If
        End If
        Set it = Nothing
        Err.Clear
        Set it = sel.Item2(i)
        If Err.Number = 0 And IsObject(it) Then
            tp = ""
            Err.Clear
            tp = it.Type
            If Err.Number <> 0 Then tp = ""
            If InStr(1, tp, "TriDimFeatEdge", 1) > 0 Then
                Set rf = Nothing
                Err.Clear
                Set rf = it.Reference
                If Err.Number <> 0 Or Not IsObject(rf) Then
                    Err.Clear
                    Set rf = Nothing
                    Set rf = it.Value
                End If
                If Err.Number = 0 And IsObject(rf) Then
                    dn = ""
                    Err.Clear
                    dn = rf.DisplayName
                    If Err.Number <> 0 Then dn = ""
                    If Len(dn) = 0 Then
                        Err.Clear
                        dn = it.Name
                        If Err.Number <> 0 Then dn = ""
                    End If
                    skip = False
                    If Len(dn) = 0 Then skip = True
                    If InStr(1, dn, "Selection_WireREdge:", 1) > 0 Then skip = True
                    If InStr(1, dn, "BorderREdge", 1) > 0 Then skip = True
                    If InStr(1, dn, "BEdge:", 1) > 0 Then skip = True
                    If seedTag <> "" Then
                        If InStr(1, dn, "_ResultOUT", 1) > 0 Then
                            If InStr(1, dn, seedTag, 0) = 0 Then skip = True
                        End If
                    End If
                    If Not skip Then
                        solidCnt = solidCnt + 1
                        Set keptRefs(solidCnt) = rf
                        keptTypes(solidCnt) = tp
                        keptDns(solidCnt) = dn
                    End If
                End If
            End If
        End If
    Next

    If solidCnt = 0 Then
        RestoreEnv sel, backupRefs, backupCount, prevHso, prevRd
        CATMain = "EMPTY" & Chr(9) & usedQ & Chr(9) & CStr(cnt)
        Exit Function
    End If
    If solidCnt > maxEdges Then
        RestoreEnv sel, backupRefs, backupCount, prevHso, prevRd
        CATMain = "FUSED" & Chr(9) & usedQ & Chr(9) & CStr(cnt) & Chr(9) & CStr(solidCnt)
        Exit Function
    End If

    Set spa = Nothing
    Err.Clear
    Set spa = doc.GetWorkbench("SPAWorkbench")
    If Err.Number <> 0 Or Not IsObject(spa) Then
        RestoreEnv sel, backupRefs, backupCount, prevHso, prevRd
        CATMain = "ERR" & Chr(9) & "NO_SPA"
        Exit Function
    End If

    ReDim outLines(solidCnt - 1)

    For k = 1 To solidCnt
        If (k Mod 32) = 1 Then
            dtMs = (Timer - tStart) * 1000
            If dtMs < 0 Then dtMs = dtMs + 86400000
            If dtMs > maxMs Then
                RestoreEnv sel, backupRefs, backupCount, prevHso, prevRd
                CATMain = "TIMEOUT" & Chr(9) & usedQ & Chr(9) & CStr(k - 1) & Chr(9) & CStr(solidCnt)
                Exit Function
            End If
        End If
        Set meas = Nothing
        Err.Clear
        Set meas = spa.GetMeasurable(keptRefs(k))
        If Err.Number = 0 And IsObject(meas) Then
            If InStr(1, keptTypes(k), "Rectilinear", 1) > 0 Then
                Err.Clear
                meas.GetPointsOnCurve pts
                If Err.Number = 0 Then
                    outLines(k - 1) = CStr(k) & Chr(9) & keptTypes(k) & Chr(9) & "L" & Chr(9) & FmtNum(pts(0)) & Chr(44) & FmtNum(pts(1)) & Chr(44) & FmtNum(pts(2)) & Chr(44) & FmtNum(pts(3)) & Chr(44) & FmtNum(pts(4)) & Chr(44) & FmtNum(pts(5)) & Chr(44) & FmtNum(pts(6)) & Chr(44) & FmtNum(pts(7)) & Chr(44) & FmtNum(pts(8)) & Chr(9) & "" & Chr(9) & keptDns(k)
                Else
                    ln = 0
                    Err.Clear
                    ln = meas.Length
                    If Err.Number <> 0 Then ln = 0
                    dir3(0) = 0
                    dir3(1) = 0
                    dir3(2) = 0
                    Err.Clear
                    meas.GetDirection dir3
                    If Err.Number <> 0 Then
                        dir3(0) = 0
                        dir3(1) = 0
                        dir3(2) = 0
                    End If
                    outLines(k - 1) = CStr(k) & Chr(9) & keptTypes(k) & Chr(9) & "L2" & Chr(9) & "" & Chr(9) & FmtNum(ln) & Chr(44) & FmtNum(dir3(0)) & Chr(44) & FmtNum(dir3(1)) & Chr(44) & FmtNum(dir3(2)) & Chr(9) & keptDns(k)
                End If
            Else
                gn = -1
                Err.Clear
                gn = meas.GeometryName
                If Err.Number <> 0 Then gn = -1
                Err.Clear
                meas.GetPointsOnCurve pts
                ptsOk = (Err.Number = 0)
                ln = 0
                Err.Clear
                ln = meas.Length
                If Err.Number <> 0 Then ln = 0
                rad = 0
                ctr(0) = 0
                ctr(1) = 0
                ctr(2) = 0
                ax(0) = 0
                ax(1) = 0
                ax(2) = 0
                If gn = 9 Then
                    Err.Clear
                    rad = meas.Radius
                    If Err.Number <> 0 Then rad = 0
                    Err.Clear
                    meas.GetCenter ctr
                    If Err.Number <> 0 Then
                        ctr(0) = 0
                        ctr(1) = 0
                        ctr(2) = 0
                    End If
                    Err.Clear
                    meas.GetAxis ax
                    If Err.Number <> 0 Then
                        ax(0) = 0
                        ax(1) = 0
                        ax(2) = 0
                    End If
                End If
                ptsCsv = ""
                If ptsOk Then
                    ptsCsv = FmtNum(pts(0)) & Chr(44) & FmtNum(pts(1)) & Chr(44) & FmtNum(pts(2)) & Chr(44) & FmtNum(pts(3)) & Chr(44) & FmtNum(pts(4)) & Chr(44) & FmtNum(pts(5)) & Chr(44) & FmtNum(pts(6)) & Chr(44) & FmtNum(pts(7)) & Chr(44) & FmtNum(pts(8))
                End If
                extraCsv = FmtNum(ln) & Chr(44) & FmtNum(rad) & Chr(44) & FmtNum(ctr(0)) & Chr(44) & FmtNum(ctr(1)) & Chr(44) & FmtNum(ctr(2)) & Chr(44) & FmtNum(ax(0)) & Chr(44) & FmtNum(ax(1)) & Chr(44) & FmtNum(ax(2))
                outLines(k - 1) = CStr(k) & Chr(9) & keptTypes(k) & Chr(9) & CStr(gn) & Chr(9) & ptsCsv & Chr(9) & extraCsv & Chr(9) & keptDns(k)
            End If
        Else
            outLines(k - 1) = CStr(k) & Chr(9) & keptTypes(k) & Chr(9) & "-1" & Chr(9) & "" & Chr(9) & "0,0,0,0,0,0,0,0" & Chr(9) & keptDns(k)
        End If
    Next

    RestoreEnv sel, backupRefs, backupCount, prevHso, prevRd
    CATMain = "OK" & Chr(9) & usedQ & Chr(9) & CStr(cnt) & Chr(9) & CStr(solidCnt) & Chr(10) & Join(outLines, Chr(10))
End Function
)'
        args := ""
        try {
            args := ComObjArray(12, 5)
            args[0] := bn
            args[1] := String(seed_result_tag)
            args[2] := Integer(Round(this._Num(max_edges)))
            args[3] := Integer(Round(this._Num(max_ms)))
            args[4] := queries_joined
        } catch {
            return ""
        }
        res_str := this._EvalVbs(app, vbs, args)
        if (Trim(res_str) == "")
            return ""
        return this._ParseInProcessEdgePayload(res_str, bn)
    }

    static _ParseInProcessEdgePayload(payload, target_body_key) {
        out := {
            status: "ERR",
            used_q: "",
            raw_cnt: 0,
            solid_cnt: 0,
            measured_cnt: 0,
            edges: []
        }
        text := String(payload)
        if (Trim(text) == "")
            return out
        text := StrReplace(text, "`r`n", "`n")
        text := StrReplace(text, "`r", "`n")
        lines := StrSplit(text, "`n")
        if (lines.Length == 0)
            return out
        hparts := StrSplit(String(lines[1]), Chr(9))
        status := Trim(String(hparts[1]))
        out.status := status
        if (status == "ERR" || status == "NOTFOUND")
            return out
        if (status == "EMPTY") {
            if (hparts.Length >= 2)
                out.used_q := String(hparts[2])
            if (hparts.Length >= 3)
                out.raw_cnt := Integer(this._Num(hparts[3]))
            return out
        }
        if (status == "FUSED") {
            if (hparts.Length >= 2)
                out.used_q := String(hparts[2])
            if (hparts.Length >= 3)
                out.raw_cnt := Integer(this._Num(hparts[3]))
            if (hparts.Length >= 4)
                out.solid_cnt := Integer(this._Num(hparts[4]))
            return out
        }
        if (status == "TIMEOUT") {
            if (hparts.Length >= 2)
                out.used_q := String(hparts[2])
            if (hparts.Length >= 3)
                out.measured_cnt := Integer(this._Num(hparts[3]))
            if (hparts.Length >= 4)
                out.solid_cnt := Integer(this._Num(hparts[4]))
            out.raw_cnt := out.solid_cnt
            return out
        }
        if (status != "OK") {
            out.status := "ERR"
            return out
        }
        if (hparts.Length >= 2)
            out.used_q := String(hparts[2])
        if (hparts.Length >= 3)
            out.raw_cnt := Integer(this._Num(hparts[3]))
        if (hparts.Length >= 4)
            out.solid_cnt := Integer(this._Num(hparts[4]))

        edges := []
        i := 2
        while (i <= lines.Length) {
            line := String(lines[i])
            i += 1
            if (Trim(line) == "")
                continue
            fields := StrSplit(line, Chr(9))
            if (fields.Length < 5)
                continue
            tp := String(fields[2])
            gn := Trim(String(fields[3]))
            pts_raw := String(fields[4])
            extra_raw := (fields.Length >= 5) ? String(fields[5]) : ""
            dn := (fields.Length >= 6) ? String(fields[6]) : ""

            item_cand := EdgeGeometry.ExtractBRepFeatureCandidates(dn)
            parsed := EdgeGeometry.ParseBRepDisplayName(dn)
            brep_ref := {
                __uclc_brep_ref: true,
                dn: dn,
                body_name: String(target_body_key),
                result_tag: item_cand.result_tag
            }
            rec := this._BasicEdgeRecord(brep_ref, "", edges.Length + 1, dn, target_body_key)
            rec.measured := true
            rec.edge_type := tp
            rec.result_tag := item_cand.result_tag
            rec.faces := parsed.faces

            pts := this._ParseCsvDoubles(pts_raw)
            points_ok := this._PointsLookValid(pts)
            rec.points_ok := points_ok
            if (points_ok) {
                rec.start := [pts[1] + 0.0, pts[2] + 0.0, pts[3] + 0.0]
                rec.mid := [pts[4] + 0.0, pts[5] + 0.0, pts[6] + 0.0]
                rec.end := [pts[7] + 0.0, pts[8] + 0.0, pts[9] + 0.0]
            }

            gn_num := -1
            if IsNumber(gn)
                gn_num := Integer(gn + 0.0)
            if (gn == "L" || gn == "L2" || gn_num == 10) {
                rec.is_line := true
                if (points_ok) {
                    u := EdgeGeometry.VecNormalize(EdgeGeometry.VecSub(rec.end, rec.start))
                    if (EdgeGeometry.VecLen(u) > 1.0e-12)
                        rec.dir := u
                    dlen := EdgeGeometry.Dist(rec.start, rec.end)
                    if (dlen > 0.0)
                        rec.len := dlen
                } else {
                    extra := this._ParseCsvDoubles(extra_raw)
                    if (gn == "L2") {
                        if (extra.Length >= 1)
                            rec.len := extra[1] + 0.0
                        if (extra.Length >= 4) {
                            u2 := EdgeGeometry.VecNormalize([extra[2] + 0.0, extra[3] + 0.0, extra[4] + 0.0])
                            if (EdgeGeometry.VecLen(u2) > 1.0e-12)
                                rec.dir := u2
                        }
                    } else {
                        if (extra.Length >= 1)
                            rec.len := extra[1] + 0.0
                    }
                }
            } else if (gn_num == 9) {
                rec.is_circle := true
                extra := this._ParseCsvDoubles(extra_raw)
                if (extra.Length >= 1)
                    rec.len := extra[1] + 0.0
                if (extra.Length >= 2)
                    rec.r := extra[2] + 0.0
                if (extra.Length >= 5)
                    rec.center := [extra[3] + 0.0, extra[4] + 0.0, extra[5] + 0.0]
                if (extra.Length >= 8) {
                    u3 := EdgeGeometry.VecNormalize([extra[6] + 0.0, extra[7] + 0.0, extra[8] + 0.0])
                    if (EdgeGeometry.VecLen(u3) > 1.0e-12)
                        rec.axis := u3
                }
            } else {
                rec.is_curve := (gn_num == 8)
                extra := this._ParseCsvDoubles(extra_raw)
                if (extra.Length >= 1)
                    rec.len := extra[1] + 0.0
            }
            edges.Push(rec)
        }
        out.edges := edges
        out.measured_cnt := edges.Length
        return out
    }

    static _EnsureFaceGeomsInProcess(app, body_name, missing_keys, max_faces, max_ms, queries, face_geom_map := "") {
        bn := Trim(String(body_name))
        if (!IsObject(app) || bn == "")
            return ""
        if (!IsObject(missing_keys) || !(missing_keys is Array) || missing_keys.Length == 0)
            return ""
        queries_joined := this._JoinTab(queries)
        if (queries_joined == "")
            return ""
        keys_joined := this._JoinTab(missing_keys)
        if (keys_joined == "")
            return ""
        if (!(face_geom_map is Map))
            face_geom_map := Map()
        vbs := '
(
Function FmtNum(v)
    On Error Resume Next
    FmtNum = Replace(CStr(v), Chr(44), Chr(46))
End Function

Sub RestoreEnv(sel, backupRefs, backupCount, prevHso, prevRd)
    On Error Resume Next
    sel.Clear
    Dim j, o
    For j = 0 To backupCount - 1
        If IsObject(backupRefs(j)) Then
            Set o = backupRefs(j)
            If Not (o Is Nothing) Then
                sel.Add o
            End If
        End If
    Next
    CATIA.HSOSynchronized = prevHso
    CATIA.RefreshDisplay = prevRd
End Sub

Function CATMain(bodyName, missingKeysJoined, maxFaces, maxMs, queriesJoined)
    On Error Resume Next
    Dim doc, part, sel, body
    Dim backupRefs(), backupCount, c0, bi, it, r, rf
    Dim prevHso, prevRd, tStart, dtMs
    Dim qList, qi, q, usedQ, cnt, maxCnt
    Dim missingArr, found(), remaining, mi, fk, i, dn, line
    Dim spa, meas, gn, pl(8), ax(2), poa(8), ctr(2), ang
    Dim outLines(), outCount

    Set doc = CATIA.ActiveDocument
    Set part = doc.Part
    Set sel = doc.Selection

    Set body = Nothing
    Err.Clear
    Set body = part.Bodies.Item(bodyName)
    If Err.Number <> 0 Or Not IsObject(body) Then
        CATMain = "ERR" & Chr(9) & "NO_BODY"
        Exit Function
    End If
    If body Is Nothing Then
        CATMain = "ERR" & Chr(9) & "NO_BODY"
        Exit Function
    End If

    c0 = 0
    Err.Clear
    c0 = sel.Count2
    If Err.Number <> 0 Then c0 = 0
    ReDim backupRefs(0)
    If c0 > 0 Then ReDim backupRefs(c0 - 1)
    backupCount = c0
    For bi = 1 To c0
        Set it = Nothing
        Err.Clear
        Set it = sel.Item2(bi)
        If Err.Number = 0 And IsObject(it) Then
            Set r = Nothing
            Err.Clear
            Set r = it.Reference
            If Err.Number <> 0 Or Not IsObject(r) Then
                Err.Clear
                Set r = Nothing
                Set r = it.Value
            End If
            If Err.Number = 0 And IsObject(r) Then
                If Not (r Is Nothing) Then
                    Set backupRefs(bi - 1) = r
                End If
            End If
        End If
    Next

    prevHso = True
    Err.Clear
    prevHso = CATIA.HSOSynchronized
    If Err.Number <> 0 Then prevHso = True
    prevRd = True
    Err.Clear
    prevRd = CATIA.RefreshDisplay
    If Err.Number <> 0 Then prevRd = True
    Err.Clear
    CATIA.HSOSynchronized = False
    CATIA.RefreshDisplay = False

    tStart = Timer

    usedQ = ""
    qList = Split(queriesJoined, Chr(9))
    For qi = 0 To UBound(qList)
        q = qList(qi)
        If Len(q) > 0 Then
            Err.Clear
            sel.Clear
            sel.Add body
            Err.Clear
            sel.Search q
            If Err.Number = 0 Then
                cnt = 0
                Err.Clear
                cnt = sel.Count2
                If Err.Number = 0 And cnt > 0 Then
                    usedQ = q
                    Exit For
                End If
            End If
        End If
    Next

    If usedQ = "" Then
        RestoreEnv sel, backupRefs, backupCount, prevHso, prevRd
        CATMain = "NOTFOUND"
        Exit Function
    End If

    Set spa = Nothing
    Err.Clear
    Set spa = doc.GetWorkbench("SPAWorkbench")
    If Err.Number <> 0 Or Not IsObject(spa) Then
        RestoreEnv sel, backupRefs, backupCount, prevHso, prevRd
        CATMain = "ERR" & Chr(9) & "NO_SPA"
        Exit Function
    End If

    missingArr = Split(missingKeysJoined, Chr(9))
    ReDim found(UBound(missingArr))
    remaining = 0
    For mi = 0 To UBound(missingArr)
        found(mi) = False
        If Len(missingArr(mi)) > 0 Then remaining = remaining + 1
    Next
    ReDim outLines(UBound(missingArr))
    outCount = 0

    cnt = 0
    Err.Clear
    cnt = sel.Count2
    If Err.Number <> 0 Then cnt = 0
    maxCnt = cnt
    If maxCnt > maxFaces Then maxCnt = maxFaces

    For i = 1 To maxCnt
        If remaining <= 0 Then Exit For
        If (i Mod 32) = 1 Then
            dtMs = (Timer - tStart) * 1000
            If dtMs < 0 Then dtMs = dtMs + 86400000
            If dtMs > maxMs Then Exit For
        End If
        Set it = Nothing
        Err.Clear
        Set it = sel.Item2(i)
        If Err.Number = 0 And IsObject(it) Then
            Set rf = Nothing
            Err.Clear
            Set rf = it.Reference
            If Err.Number <> 0 Or Not IsObject(rf) Then
                Err.Clear
                Set rf = Nothing
                Set rf = it.Value
            End If
            If Err.Number = 0 And IsObject(rf) Then
                dn = ""
                Err.Clear
                dn = rf.DisplayName
                If Err.Number <> 0 Then dn = ""
                If Len(dn) = 0 Then
                    Err.Clear
                    dn = it.Name
                    If Err.Number <> 0 Then dn = ""
                End If
                If Len(dn) > 0 Then
                    For mi = 0 To UBound(missingArr)
                        If found(mi) = False Then
                            fk = missingArr(mi)
                            If Len(fk) > 0 Then
                                If InStr(1, dn, fk, 0) > 0 Then
                                    line = ""
                                    Set meas = Nothing
                                    Err.Clear
                                    Set meas = spa.GetMeasurable(rf)
                                    If Err.Number = 0 And IsObject(meas) Then
                                        gn = -1
                                        Err.Clear
                                        gn = meas.GeometryName
                                        If Err.Number <> 0 Then gn = -1
                                        If gn = 7 Then
                                            Err.Clear
                                            meas.GetPlane pl
                                            If Err.Number = 0 Then
                                                line = fk & Chr(9) & "plane" & Chr(9) & FmtNum(pl(0)) & Chr(44) & FmtNum(pl(1)) & Chr(44) & FmtNum(pl(2)) & Chr(44) & FmtNum(pl(3)) & Chr(44) & FmtNum(pl(4)) & Chr(44) & FmtNum(pl(5)) & Chr(44) & FmtNum(pl(6)) & Chr(44) & FmtNum(pl(7)) & Chr(44) & FmtNum(pl(8))
                                            End If
                                        ElseIf gn = 4 Then
                                            Err.Clear
                                            meas.GetAxis ax
                                            If Err.Number = 0 Then
                                                Err.Clear
                                                meas.GetPointsOnAxis poa
                                                If Err.Number = 0 Then
                                                    line = fk & Chr(9) & "cylinder" & Chr(9) & FmtNum(poa(0)) & Chr(44) & FmtNum(poa(1)) & Chr(44) & FmtNum(poa(2)) & Chr(44) & FmtNum(ax(0)) & Chr(44) & FmtNum(ax(1)) & Chr(44) & FmtNum(ax(2))
                                                End If
                                            End If
                                        ElseIf gn = 5 Then
                                            Err.Clear
                                            meas.GetCenter ctr
                                            If Err.Number = 0 Then
                                                line = fk & Chr(9) & "sphere" & Chr(9) & FmtNum(ctr(0)) & Chr(44) & FmtNum(ctr(1)) & Chr(44) & FmtNum(ctr(2))
                                            End If
                                        ElseIf gn = 6 Then
                                            Err.Clear
                                            meas.GetAxis ax
                                            If Err.Number = 0 Then
                                                Err.Clear
                                                meas.GetPointsOnAxis poa
                                                If Err.Number = 0 Then
                                                    ang = 0
                                                    Err.Clear
                                                    ang = meas.Angle
                                                    If Err.Number <> 0 Then ang = 0
                                                    line = fk & Chr(9) & "cone" & Chr(9) & FmtNum(poa(0)) & Chr(44) & FmtNum(poa(1)) & Chr(44) & FmtNum(poa(2)) & Chr(44) & FmtNum(ax(0)) & Chr(44) & FmtNum(ax(1)) & Chr(44) & FmtNum(ax(2)) & Chr(44) & FmtNum(ang)
                                                End If
                                            End If
                                        End If
                                    End If
                                    If Len(line) > 0 Then
                                        outLines(outCount) = line
                                        outCount = outCount + 1
                                        found(mi) = True
                                        remaining = remaining - 1
                                        Exit For
                                    End If
                                End If
                            End If
                        End If
                    Next
                End If
            End If
        End If
    Next

    RestoreEnv sel, backupRefs, backupCount, prevHso, prevRd
    If outCount > 0 Then
        ReDim Preserve outLines(outCount - 1)
        CATMain = "OK" & Chr(9) & usedQ & Chr(10) & Join(outLines, Chr(10))
    Else
        CATMain = "OK" & Chr(9) & usedQ
    End If
End Function
)'
        args := ""
        try {
            args := ComObjArray(12, 5)
            args[0] := bn
            args[1] := keys_joined
            args[2] := Integer(Round(this._Num(max_faces)))
            args[3] := Integer(Round(this._Num(max_ms)))
            args[4] := queries_joined
        } catch {
            return ""
        }
        res_str := this._EvalVbs(app, vbs, args)
        if (Trim(res_str) == "")
            return ""
        return this._ParseInProcessFacePayload(res_str, face_geom_map)
    }

    static _ParseInProcessFacePayload(payload, face_geom_map, missing := "") {
        out := {
            status: "ERR",
            used_q: "",
            resolved: []
        }
        if !(face_geom_map is Map)
            face_geom_map := Map()
        text := String(payload)
        if (Trim(text) == "")
            return out
        text := StrReplace(text, "`r`n", "`n")
        text := StrReplace(text, "`r", "`n")
        lines := StrSplit(text, "`n")
        if (lines.Length == 0)
            return out
        hparts := StrSplit(String(lines[1]), Chr(9))
        status := Trim(String(hparts[1]))
        out.status := status
        if (status != "OK")
            return out
        if (hparts.Length >= 2)
            out.used_q := String(hparts[2])

        resolved := []
        i := 2
        while (i <= lines.Length) {
            line := String(lines[i])
            i += 1
            if (Trim(line) == "")
                continue
            fields := StrSplit(line, Chr(9))
            if (fields.Length < 3)
                continue
            fk := String(fields[1])
            kind := StrLower(Trim(String(fields[2])))
            csv := String(fields[3])
            if (fk == "" || face_geom_map.Has(fk))
                continue
            vals := this._ParseCsvDoubles(csv)
            geom := {
                kind: "",
                normal: [0.0, 0.0, 0.0],
                origin: [0.0, 0.0, 0.0],
                axis: [0.0, 0.0, 0.0],
                center: [0.0, 0.0, 0.0],
                half_angle_deg: ""
            }
            valid := false
            if (kind == "plane" && vals.Length >= 9) {
                origin := [vals[1] + 0.0, vals[2] + 0.0, vals[3] + 0.0]
                u := [vals[4] + 0.0, vals[5] + 0.0, vals[6] + 0.0]
                v := [vals[7] + 0.0, vals[8] + 0.0, vals[9] + 0.0]
                cn := EdgeGeometry.VecCross(u, v)
                if (EdgeGeometry.VecLen(cn) > 1.0e-12) {
                    geom.kind := "plane"
                    geom.origin := origin
                    geom.normal := EdgeGeometry.VecNormalize(cn)
                    valid := true
                }
            } else if (kind == "cylinder" && vals.Length >= 6) {
                origin := [vals[1] + 0.0, vals[2] + 0.0, vals[3] + 0.0]
                ax := [vals[4] + 0.0, vals[5] + 0.0, vals[6] + 0.0]
                ua := EdgeGeometry.VecNormalize(ax)
                if (EdgeGeometry.VecLen(ua) > 1.0e-12) {
                    geom.kind := "cylinder"
                    geom.origin := origin
                    geom.axis := ua
                    valid := true
                }
            } else if (kind == "sphere" && vals.Length >= 3) {
                geom.kind := "sphere"
                geom.center := [vals[1] + 0.0, vals[2] + 0.0, vals[3] + 0.0]
                valid := true
            } else if (kind == "cone" && vals.Length >= 7) {
                origin := [vals[1] + 0.0, vals[2] + 0.0, vals[3] + 0.0]
                ax := [vals[4] + 0.0, vals[5] + 0.0, vals[6] + 0.0]
                ua := EdgeGeometry.VecNormalize(ax)
                if (EdgeGeometry.VecLen(ua) > 1.0e-12) {
                    geom.kind := "cone"
                    geom.origin := origin
                    geom.axis := ua
                    ang := vals[7] + 0.0
                    if (ang > 0.0 && ang < 90.0)
                        geom.half_angle_deg := ang
                    valid := true
                }
            }
            if (valid) {
                face_geom_map[fk] := geom
                resolved.Push(fk)
                if (IsObject(missing) && (missing is Map) && missing.Has(fk))
                    missing.Delete(fk)
            }
        }
        out.resolved := resolved
        return out
    }

    static _ApplyBrepSelectionInProcess(app, body_name, target_dns, append, queries) {
        bn := Trim(String(body_name))
        if (!IsObject(app) || bn == "")
            return false
        if (!IsObject(target_dns) || !(target_dns is Array) || target_dns.Length == 0)
            return true
        queries_joined := this._JoinTab(queries)
        if (queries_joined == "")
            return false
        wrapped := Chr(10)
        for dn in target_dns {
            s := String(dn)
            if (s != "")
                wrapped .= s . Chr(10)
        }
        vbs := '
(
Function CATMain(bodyName, wrappedTargets, appendFlag, queriesJoined)
    On Error Resume Next
    Dim doc, part, sel, body
    Dim keepRefs(), keepCount, c0, bi, it, r
    Dim prevHso, prevRd
    Dim qList, qi, q, usedQ, cnt
    Dim hitRefs(), hitCount, i, tp, dn, ki, hi, o

    Set doc = CATIA.ActiveDocument
    Set part = doc.Part
    Set sel = doc.Selection

    Set body = Nothing
    Err.Clear
    Set body = part.Bodies.Item(bodyName)
    If Err.Number <> 0 Or Not IsObject(body) Then
        CATMain = "ERR" & Chr(9) & "NO_BODY"
        Exit Function
    End If
    If body Is Nothing Then
        CATMain = "ERR" & Chr(9) & "NO_BODY"
        Exit Function
    End If

    ReDim keepRefs(0)
    keepCount = 0
    If appendFlag <> 0 Then
        c0 = 0
        Err.Clear
        c0 = sel.Count2
        If Err.Number <> 0 Then c0 = 0
        If c0 > 0 Then
            ReDim keepRefs(c0 - 1)
            For bi = 1 To c0
                Set it = Nothing
                Err.Clear
                Set it = sel.Item2(bi)
                If Err.Number = 0 And IsObject(it) Then
                    Set r = Nothing
                    Err.Clear
                    Set r = it.Reference
                    If Err.Number <> 0 Or Not IsObject(r) Then
                        Err.Clear
                        Set r = Nothing
                        Set r = it.Value
                    End If
                    If Err.Number = 0 And IsObject(r) Then
                        If Not (r Is Nothing) Then
                            Set keepRefs(keepCount) = r
                            keepCount = keepCount + 1
                        End If
                    End If
                End If
            Next
        End If
    End If

    prevHso = True
    Err.Clear
    prevHso = CATIA.HSOSynchronized
    If Err.Number <> 0 Then prevHso = True
    prevRd = True
    Err.Clear
    prevRd = CATIA.RefreshDisplay
    If Err.Number <> 0 Then prevRd = True
    Err.Clear
    CATIA.HSOSynchronized = False
    CATIA.RefreshDisplay = False

    usedQ = ""
    qList = Split(queriesJoined, Chr(9))
    For qi = 0 To UBound(qList)
        q = qList(qi)
        If Len(q) > 0 Then
            Err.Clear
            sel.Clear
            sel.Add body
            Err.Clear
            sel.Search q
            If Err.Number = 0 Then
                cnt = 0
                Err.Clear
                cnt = sel.Count2
                If Err.Number = 0 And cnt > 0 Then
                    usedQ = q
                    Exit For
                End If
            End If
        End If
    Next

    ReDim hitRefs(0)
    hitCount = 0
    If usedQ <> "" Then
        cnt = 0
        Err.Clear
        cnt = sel.Count2
        If Err.Number <> 0 Then cnt = 0
        If cnt > 0 Then ReDim hitRefs(cnt - 1)
        For i = 1 To cnt
            Set it = Nothing
            Err.Clear
            Set it = sel.Item2(i)
            If Err.Number = 0 And IsObject(it) Then
                tp = ""
                Err.Clear
                tp = it.Type
                If Err.Number <> 0 Then tp = ""
                If InStr(1, tp, "TriDimFeatEdge", 1) > 0 Then
                    Set r = Nothing
                    Err.Clear
                    Set r = it.Reference
                    If Err.Number = 0 And IsObject(r) Then
                        dn = ""
                        Err.Clear
                        dn = r.DisplayName
                        If Err.Number <> 0 Then dn = ""
                        If Len(dn) > 0 Then
                            If InStr(1, wrappedTargets, Chr(10) & dn & Chr(10), 0) > 0 Then
                                Set hitRefs(hitCount) = r
                                hitCount = hitCount + 1
                            End If
                        End If
                    End If
                End If
            End If
        Next
    End If

    Err.Clear
    sel.Clear
    If appendFlag <> 0 Then
        For ki = 0 To keepCount - 1
            Set o = Nothing
            Err.Clear
            Set o = keepRefs(ki)
            If Err.Number = 0 And IsObject(o) Then
                If Not (o Is Nothing) Then
                    sel.Add o
                End If
            End If
        Next
    End If
    For hi = 0 To hitCount - 1
        Set o = Nothing
        Err.Clear
        Set o = hitRefs(hi)
        If Err.Number = 0 And IsObject(o) Then
            If Not (o Is Nothing) Then
                sel.Add o
            End If
        End If
    Next

    Err.Clear
    CATIA.HSOSynchronized = prevHso
    CATIA.RefreshDisplay = prevRd

    CATMain = "OK" & Chr(9) & CStr(hitCount)
End Function
)'
        args := ""
        try {
            args := ComObjArray(12, 4)
            args[0] := bn
            args[1] := wrapped
            args[2] := append ? 1 : 0
            args[3] := queries_joined
        } catch {
            return false
        }
        res_str := this._EvalVbs(app, vbs, args)
        if (Trim(res_str) == "")
            return false
        lines := StrSplit(StrReplace(StrReplace(res_str, "`r`n", "`n"), "`r", "`n"), "`n")
        if (lines.Length == 0)
            return false
        hparts := StrSplit(String(lines[1]), Chr(9))
        if (Trim(String(hparts[1])) != "OK")
            return false
        hit_cnt := 0
        if (hparts.Length >= 2)
            hit_cnt := Integer(this._Num(hparts[2]))
        return (hit_cnt > 0)
    }
}
