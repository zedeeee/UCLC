#Requires AutoHotkey v2.0
#Include "EdgeGeometry.ahk"
#Include "CatiaEdgeCache.ahk"
#Include "CatiaEdgeBrep.ahk"
#Include "CatiaEdgeComScanner.ahk"
#Include "CatiaEdgeVbsEngine.ahk"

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

    static _cache {
        get => CatiaEdgeCache._cache
        set => CatiaEdgeCache._cache := value
    }
    static _working_edge_query {
        get => CatiaEdgeCache._working_edge_query
        set => CatiaEdgeCache._working_edge_query := value
    }
    static _working_face_query {
        get => CatiaEdgeCache._working_face_query
        set => CatiaEdgeCache._working_face_query := value
    }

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

    ; =========================================================================
    ; 向后兼容转发（拆分至 CatiaEdgeCache / CatiaEdgeBrep / CatiaEdgeComScanner / CatiaEdgeVbsEngine）
    ; =========================================================================

    static ClearCache() => CatiaEdgeCache.ClearCache()
    static GetInstanceKey(hwnd) => CatiaEdgeCache.GetInstanceKey(hwnd)
    static MakeCacheKey(inst_key, doc_name, scope, body_key, sig) => CatiaEdgeCache.MakeCacheKey(inst_key, doc_name, scope, body_key, sig)
    static ClearCacheForInstance(inst_key) => CatiaEdgeCache.ClearCacheForInstance(inst_key)
    static EvictDeadCache(alive_keys_map := "") => CatiaEdgeCache.EvictDeadCache(alive_keys_map)
    static _CacheStore(key, data) => CatiaEdgeCache._CacheStore(key, data)
    static _QueryProcessCreationTime(pid) => CatiaEdgeCache._QueryProcessCreationTime(pid)
    static _IsDialogCandidateWindow(w, root_hwnd, owner_hwnd, cls, title) => CatiaEdgeComScanner._IsDialogCandidateWindow(w, root_hwnd, owner_hwnd, cls, title)
    static _CollectSolidBodies(part) => CatiaEdgeBrep._CollectSolidBodies(part)
    static _ResolveOwningSolidBody(part, val, ref, dn := "") => CatiaEdgeBrep._ResolveOwningSolidBody(part, val, ref, dn)
    static _ExtractBodyKey(part, val, ref, dn := "") => CatiaEdgeBrep._ExtractBodyKey(part, val, ref, dn)
    static _IsBrepRefDescriptor(obj) => CatiaEdgeVbsEngine._IsBrepRefDescriptor(obj)
    static _EvalVbs(app, vbs, args) => CatiaEdgeVbsEngine._EvalVbs(app, vbs, args)
    static _ParseCsvDoubles(s) => CatiaEdgeVbsEngine._ParseCsvDoubles(s)
    static _JoinTab(items) => CatiaEdgeVbsEngine._JoinTab(items)
    static _ParseInProcessEdgePayload(payload, target_body_key) => CatiaEdgeVbsEngine._ParseInProcessEdgePayload(payload, target_body_key)
    static _ParseInProcessFacePayload(payload, face_geom_map, missing := "") => CatiaEdgeVbsEngine._ParseInProcessFacePayload(payload, face_geom_map, missing)
    static _GetApp(hwnd) => CatiaEdgeComScanner._GetApp(hwnd)

    ; =========================================================================
    ; 读取当前选择快照
    ; =========================================================================

    static ReadSelectionSnapshot(hwnd, allow_dialog_mode := false, prev_sig := "", prev_snap := "") {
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

        app := CatiaEdgeComScanner._GetApp(hwnd)
        if !IsObject(app) {
            snap.reason := "NO_APP"
            return snap
        }

        doc := CatiaEdgeComScanner._GetActiveDoc(app)
        if !IsObject(doc) {
            snap.reason := "NO_DOCUMENT"
            return snap
        }

        try {
            snap.doc_name := String(doc.Name)
        } catch Error as err { ; expected: optional document name property
            snap.doc_name := ""
        }

        wb_id := ""
        try {
            wb_id := String(app.GetWorkbenchId())
        } catch Error as err { ; expected: optional workbench id property
            wb_id := ""
        }
        snap.wb_id := wb_id
        snap.is_part_design := this.IsPartDesignWorkbench(wb_id)

        is_dialog := false
        if (allow_dialog_mode) {
            try {
                is_dialog := this.IsFilletOrChamferDialogActive(hwnd)
            } catch Error as err { ; expected: dialog probe is best-effort
                is_dialog := false
            }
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

        sel := CatiaEdgeComScanner._GetSelection(doc)
        if !IsObject(sel) {
            snap.reason := "NO_SELECTION"
            return snap
        }

        count := 0
        use_v2 := false
        try {
            count := Floor(sel.Count2 + 0.0)
            use_v2 := true
        } catch Error as err { ; expected: fallback from Selection.Count2 to Count
            try {
                count := Floor(sel.Count + 0.0)
            } catch Error as err2 { ; expected: optional selection count property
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
        collect_dn := (count <= 50)
        dn_ok := collect_dn
        dn_list := []
        Loop check_limit {
            it_chk := ""
            try {
                it_chk := use_v2 ? sel.Item2(A_Index) : sel.Item(A_Index)
            } catch Error as err { ; expected: selection item lookup fallback
                it_chk := ""
            }
            it_type := ""
            try {
                it_type := String(it_chk.Type)
            } catch Error as err { ; expected: optional selection item Type property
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
            if (collect_dn) {
                dn_chk := ""
                chk_val := ""
                chk_ref := ""
                try {
                    chk_val := it_chk.Value
                } catch Error as err { ; expected: optional selection item Value property
                    chk_val := ""
                }
                try {
                    chk_ref := it_chk.Reference
                } catch Error as err { ; expected: optional selection item Reference property
                    chk_ref := ""
                }
                if (!IsObject(chk_ref))
                    chk_ref := IsObject(chk_val) ? chk_val : it_chk
                try {
                    dn_chk := CatiaEdgeBrep._ReadDisplayName(it_chk, chk_val, chk_ref)
                } catch Error as err { ; expected: display name probe is best-effort
                    dn_chk := ""
                }
                if (dn_chk == "") {
                    dn_ok := false
                } else {
                    dn_list.Push(String(dn_chk))
                }
            }
        }
        raw_dn_sig := ""
        if (collect_dn && dn_ok && dn_list.Length == count) {
            sorted_dns := []
            for d_idx, d_val in dn_list
                sorted_dns.Push(String(d_val))
            i := 2
            while (i <= sorted_dns.Length) {
                cur_dn := sorted_dns[i]
                j := i - 1
                while (j >= 1 && StrCompare(sorted_dns[j], cur_dn, true) > 0) {
                    sorted_dns[j + 1] := sorted_dns[j]
                    j -= 1
                }
                sorted_dns[j + 1] := cur_dn
                i += 1
            }
            joined_dns := ""
            for d_idx, d_val in sorted_dns {
                if (d_idx > 1)
                    joined_dns .= "|"
                joined_dns .= d_val
            }
            raw_dn_sig := "n" . count . ":" . joined_dns
        }

        if (IsObject(prev_snap) && !(prev_snap is Array) && raw_dn_sig != "") {
            prev_ok := false
            has_raw := false
            prev_raw := ""
            try {
                prev_ok := (prev_snap.ok == true)
            } catch Error as err {
                prev_ok := false
            }
            try {
                has_raw := prev_snap.HasOwnProp("raw_dn_sig")
            } catch Error as err {
                has_raw := false
            }
            if (has_raw) {
                try {
                    prev_raw := String(prev_snap.raw_dn_sig)
                } catch Error as err {
                    prev_raw := ""
                }
            }
            if (prev_ok && has_raw && prev_raw == raw_dn_sig) {
                same_doc := false
                same_wb := false
                same_cnt := false
                prev_edges_ok := false
                try {
                    same_doc := (String(prev_snap.doc_name) == snap.doc_name)
                } catch Error as err {
                    same_doc := false
                }
                try {
                    same_wb := (String(prev_snap.wb_id) == snap.wb_id)
                } catch Error as err {
                    same_wb := false
                }
                try {
                    same_cnt := (Integer(prev_snap.count) == count)
                } catch Error as err {
                    same_cnt := false
                }
                try {
                    prev_edges_ok := (IsObject(prev_snap.all_edges) && prev_snap.all_edges.Length == count)
                } catch Error as err {
                    prev_edges_ok := false
                }
                if (same_doc && same_wb && same_cnt && prev_edges_ok) {
                    snap.all_edges := prev_snap.all_edges
                    snap.seed := prev_snap.seed
                    snap.is_single_edge := prev_snap.is_single_edge ? true : false
                    snap.sel_refs := IsObject(prev_snap.sel_refs) ? prev_snap.sel_refs : []
                    snap.raw_dn_sig := raw_dn_sig
                    snap.reused := true
                    snap.ok := true
                    snap.reason := ""
                    return snap
                }
            }
        }

        backup_refs := []
        try {
            backup_refs := CatiaEdgeComScanner._CaptureSelectionRefs(sel)
        } catch Error as err { ; expected: selection backup is best-effort
            backup_refs := []
        }
        snap.sel_refs := backup_refs

        part := CatiaEdgeComScanner._GetPart(doc)
        spa := CatiaEdgeComScanner._GetWorkbenchSpa(doc)
        all_edges := []

        Loop count {
            idx := A_Index
            item := ""
            try {
                item := use_v2 ? sel.Item2(idx) : sel.Item(idx)
            } catch Error as err { ; expected: selection item lookup fallback
                item := ""
            }
            val := ""
            ref := ""
            it_type := ""
            if IsObject(item) {
                try {
                    it_type := String(item.Type)
                } catch Error as err { ; expected: optional selection item Type property
                    it_type := ""
                }
                try {
                    val := item.Value
                } catch Error as err { ; expected: optional selection item Value property
                    val := ""
                }
                try {
                    ref := item.Reference
                } catch Error as err { ; expected: optional selection item Reference property
                    ref := ""
                }
            }
            if (!IsObject(ref))
                ref := IsObject(val) ? val : item

            dn := ""
            if (collect_dn && dn_ok && dn_list.Length == count && idx >= 1 && idx <= dn_list.Length)
                dn := String(dn_list[idx])
            if (dn == "")
                dn := CatiaEdgeBrep._ReadDisplayName(item, val, ref)
            if (count == 1) {
                body_info := ""
                try {
                    body_info := CatiaEdgeBrep._ResolveOwningSolidBody(part, val, ref, dn)
                } catch Error as err {
                    body_info := ""
                    OutputDebug("[CatiaEdgeService] ReadSelectionSnapshot: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
                }
                bk := IsObject(body_info) ? String(body_info.name) : ""
                rec := CatiaEdgeComScanner._MeasureEdgeRecord(part, spa, ref, val, idx, dn, bk, it_type)
                rec.body_key := bk
                rec.result_tag := IsObject(body_info) ? String(body_info.result_tag) : ""
                all_edges.Push(rec)
            } else {
                bk := CatiaEdgeBrep._ExtractBodyKey(part, val, ref, dn)
                rec := CatiaEdgeComScanner._BasicEdgeRecord(ref, val, idx, dn, bk)
                all_edges.Push(rec)
            }
        }

        snap.all_edges := all_edges
        snap.is_single_edge := (count == 1 && all_edges.Length == 1)
        snap.seed := snap.is_single_edge ? all_edges[1] : ""
        snap.raw_dn_sig := raw_dn_sig
        snap.reused := false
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
        } catch Error as err { ; expected: optional HasOwnProp probe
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
            if IsObject(CatiaEdgeCache._working_face_query) && CatiaEdgeCache._working_face_query.Has(inst_key) {
                wq := String(CatiaEdgeCache._working_face_query[inst_key])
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
        if IsObject(CatiaEdgeCache._working_edge_query) && CatiaEdgeCache._working_edge_query.Has(inst_key) {
            wq := String(CatiaEdgeCache._working_edge_query[inst_key])
            if (wq != "")
                queries := this._PrioritizeQuery(queries, wq)
        }
        return queries
    }

    static ScanCandidateEdges(hwnd, scope, seed_info, cfg) {
        ; 强制仅扫描所属 Body，禁止全文档 / part_visible 回退
        scope := "body"
        max_edges := CatiaEdgeCache._CfgGetNum(cfg, "max_edges", 2500)
        max_ms := CatiaEdgeCache._CfgGetNum(cfg, "max_ms", 3500)
        scan_mode := StrLower(Trim(String(CatiaEdgeCache._CfgGet(cfg, "scan_mode", ""))))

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

        app := CatiaEdgeComScanner._GetApp(hwnd)
        if !IsObject(app) {
            res.reason := "NO_APP"
            return res
        }
        doc := CatiaEdgeComScanner._GetActiveDoc(app)
        if !IsObject(doc) {
            res.reason := "NO_DOCUMENT"
            return res
        }
        doc_name := ""
        try {
            doc_name := String(doc.Name)
        } catch Error as err { ; expected: optional document name property
            doc_name := ""
        }
        wb_id := ""
        try {
            wb_id := String(app.GetWorkbenchId())
        } catch Error as err { ; expected: optional workbench id property
            wb_id := ""
        }
        if !this.IsPartDesignWorkbench(wb_id) {
            res.reason := "NOT_PART_DESIGN"
            return res
        }

        part := CatiaEdgeComScanner._GetPart(doc)
        spa := CatiaEdgeComScanner._GetWorkbenchSpa(doc)
        sel := CatiaEdgeComScanner._GetSelection(doc)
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
                seed_dn := CatiaEdgeBrep._ReadDisplayName("", seed_val, seed_ref)
            } catch Error as err { ; expected: optional display name lookup
                seed_dn := ""
            }
        }

        body_info := ""
        try {
            body_info := CatiaEdgeBrep._ResolveOwningSolidBody(part, seed_val, seed_ref, seed_dn)
        } catch Error as err {
            body_info := ""
            OutputDebug("[CatiaEdgeService] ScanCandidateEdges: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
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
        } catch Error as err { ; expected: optional Shapes.Count property
        }
        try {
            sig .= "|B" . (part.Bodies.Count + 0)
        } catch Error as err { ; expected: optional Bodies.Count property
        }
        if (target_body_key != "") {
            try {
                sig .= "|BS" . (target_body_obj.Shapes.Count + 0)
            } catch Error as err { ; expected: optional Shapes.Count property
            }
        }

        inst_key := CatiaEdgeCache.GetInstanceKey(hwnd)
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
        full_cache_key := CatiaEdgeCache.MakeCacheKey(inst_key, doc_name, "body_full", target_body_key, sig)
        bfs_cache_key := ""
        if is_local_bfs_mode
            bfs_cache_key := CatiaEdgeCache.MakeCacheKey(inst_key, doc_name, "body_bfs|" . seed_dn, target_body_key, sig)

        if (full_cache_key != "" && CatiaEdgeCache._cache.Has(full_cache_key)) {
            cached := CatiaEdgeCache._cache[full_cache_key]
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
        if (is_local_bfs_mode && bfs_cache_key != "" && CatiaEdgeCache._cache.Has(bfs_cache_key)) {
            cached := CatiaEdgeCache._cache[bfs_cache_key]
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

        t0 := CatiaEdgeCache._QPC()

        ; ---- In-process 快速路径：单次 SystemService.Evaluate 批量扫描 + 测量 ----
        ip := ""
        try {
            ip := CatiaEdgeVbsEngine._ScanBodyEdgesInProcess(app, target_body_key, seed_result_tag, max_edges, max_ms, this._BuildScopedQueries("edge", inst_key))
        } catch Error as err {
            ip := ""
            OutputDebug("[CatiaEdgeService] ScanCandidateEdges: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
        }
        if IsObject(ip) {
            if (String(ip.used_q) != "") {
                if IsObject(CatiaEdgeCache._working_edge_query)
                    CatiaEdgeCache._working_edge_query[inst_key] := String(ip.used_q)
            }
            ip_status := String(ip.status)
            if (ip_status == "OK" && ip.edges.Length > 0) {
                elapsed_ip := CatiaEdgeCache._ElapsedMs(t0)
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
                    CatiaEdgeCache._CacheStore(full_cache_key, {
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
                res.elapsed_ms := CatiaEdgeCache._ElapsedMs(t0)
                res.from_cache := false
                res.body_key := target_body_key
                return res
            }
            if (ip_status == "TIMEOUT") {
                elapsed_ip := CatiaEdgeCache._ElapsedMs(t0)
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
                res.elapsed_ms := CatiaEdgeCache._ElapsedMs(t0)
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
            backup := CatiaEdgeComScanner._CaptureSelectionRefs(sel)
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
                } catch Error as err { ; expected: unsupported query variant
                    continue
                }
                cnt := 0
                try {
                    cnt := Floor(sel.Count + 0.0)
                } catch Error as err { ; expected: optional selection count property
                    cnt := 0
                }
                if (cnt > 0) {
                    found := true
                    used_q := q
                    break
                }
            }
            if (found && used_q != "") {
                if IsObject(CatiaEdgeCache._working_edge_query)
                    CatiaEdgeCache._working_edge_query[inst_key] := used_q
            }
            elapsed := CatiaEdgeCache._ElapsedMs(t0)

            if (!found) {
                reason := "BODY_SEARCH_FAILED"
                message := "当前 Body 边线搜索失败，已中止（禁止回退全文档）"
            } else if (elapsed > max_ms) {
                reason := "TIMEOUT"
                truncated := true
                cnt_to := 0
                try {
                    cnt_to := Floor(sel.Count + 0.0)
                } catch Error as err { ; expected: optional selection count property
                    cnt_to := 0
                }
                message := Format("Body 扫描超时（{1:.0f}ms / 上限 {2:.0f}ms，已测 {3}/{4} 条）", elapsed, max_ms, 0, cnt_to)
            } else {
                cnt := 0
                try {
                    cnt := Floor(sel.Count + 0.0)
                } catch Error as err { ; expected: optional selection count property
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
                        elapsed := CatiaEdgeCache._ElapsedMs(t0)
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
                        } catch Error as err { ; expected: fallback from Selection.Item2 to Item
                            try {
                                item := sel.Item(idx)
                            } catch Error as err2 { ; expected: selection item lookup fallback
                                item := ""
                            }
                        }
                        if !IsObject(item)
                            continue
                        it_type := ""
                        try {
                            it_type := String(item.Type)
                        } catch Error as err { ; expected: optional selection item Type property
                            it_type := ""
                        }
                        ; 严格仅保留三维实体棱边：排除草图/线框 (*MonoDimFeatEdge) 与 GSD 曲面 (*BiDimFeatEdge)
                        if (!InStr(it_type, "TriDimFeatEdge"))
                            continue
                        val := ""
                        ref := ""
                        try {
                            val := item.Value
                        } catch Error as err { ; expected: optional selection item Value property
                            val := ""
                        }
                        try {
                            ref := item.Reference
                        } catch Error as err { ; expected: optional selection item Reference property
                            ref := ""
                        }
                        if (!IsObject(ref))
                            ref := IsObject(val) ? val : item
                        dn := CatiaEdgeBrep._ReadDisplayName(item, val, ref)
                        if (InStr(dn, "Selection_WireREdge:", false) || InStr(dn, "BorderREdge", false) || InStr(dn, "BEdge:", false))
                            continue
                        item_cand := EdgeGeometry.ExtractBRepFeatureCandidates(dn)
                        if (seed_result_tag != "" && item_cand.result_tag != "" && item_cand.result_tag != seed_result_tag)
                            continue
                        parsed_item := EdgeGeometry.ParseBRepDisplayName(dn)
                        rec := CatiaEdgeComScanner._BasicEdgeRecord(ref, val, raw_recs.Length + 1, dn, target_body_key)
                        rec.measured := false
                        rec.edge_type := it_type
                        rec.result_tag := item_cand.result_tag
                        rec.faces := parsed_item.faces
                        raw_recs.Push(rec)
                    }

                    if (!broken_timeout) {
                        solid_cnt := raw_recs.Length
                        elapsed := CatiaEdgeCache._ElapsedMs(t0)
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
                                elapsed := CatiaEdgeCache._ElapsedMs(t0)
                                if (elapsed > max_ms) {
                                    timed_out := true
                                    truncated := true
                                    reason := "TIMEOUT"
                                    message := Format("Body 扫描超时（{1:.0f}ms / 上限 {2:.0f}ms，已测 {3}/{4} 条）", elapsed, max_ms, measured_edges.Length, solid_cnt)
                                    break
                                }
                                r := raw_recs[bi]
                                rec_m := CatiaEdgeComScanner._MeasureEdgeRecord(part, spa, r.ref, r.value, measured_edges.Length + 1, r.display_name, target_body_key, r.edge_type)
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
                                    elapsed := CatiaEdgeCache._ElapsedMs(t0)
                                    if (elapsed > max_ms) {
                                        timed_out := true
                                        truncated := true
                                        reason := "TIMEOUT"
                                        message := Format("Body 扫描超时（{1:.0f}ms / 上限 {2:.0f}ms，已测 {3}/{4} 条）", elapsed, max_ms, measured_edges.Length, solid_cnt)
                                        break
                                    }
                                    rec_m := CatiaEdgeComScanner._MeasureEdgeRecord(part, spa, r.ref, r.value, measured_edges.Length + 1, r.display_name, target_body_key, r.edge_type)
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
                elapsed := CatiaEdgeCache._ElapsedMs(t0)
            }
        } finally {
            try {
                CatiaEdgeComScanner._RestoreSelection(sel, backup)
            } catch Error as err {
                OutputDebug("[CatiaEdgeService] ScanCandidateEdges: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
            }
            ; 交还交互前必须复位 HSO（读取原值失败时保底 true）
            try {
                app.HSOSynchronized := (prev_hso ? true : false)
            } catch Error as err {
                OutputDebug("[CatiaEdgeService] ScanCandidateEdges: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
            }
            try {
                app.RefreshDisplay := (prev_rd ? true : false)
            } catch Error as err {
                OutputDebug("[CatiaEdgeService] ScanCandidateEdges: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
            }
        }

        elapsed := CatiaEdgeCache._ElapsedMs(t0)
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
            CatiaEdgeCache._CacheStore(store_key, {
                inst_key: inst_key,
                pid: pid,
                ctime: ctime,
                edges: edges,
                truncated: truncated,
                total_seen: total_seen
            })
        return res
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
            } catch Error as err { ; expected: optional display_name property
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

        app := CatiaEdgeComScanner._GetApp(hwnd)
        if !IsObject(app)
            return face_geom_map
        doc := CatiaEdgeComScanner._GetActiveDoc(app)
        if !IsObject(doc)
            return face_geom_map
        spa := CatiaEdgeComScanner._GetWorkbenchSpa(doc)
        if !IsObject(spa)
            return face_geom_map
        part := CatiaEdgeComScanner._GetPart(doc)

        ; 解析所属实体（严格单实体归属；用于 BRep 面直接引用与 ,sel 单实体回退）
        body_info := ""
        if IsObject(part) && IsObject(first_edge) {
            e_val := ""
            e_ref := ""
            e_dn := ""
            try {
                e_val := first_edge.value
            } catch Error as err { ; expected: optional edge value property
                e_val := ""
            }
            if (!IsObject(e_val)) {
                try {
                    e_val := first_edge.val
                } catch Error as err { ; expected: optional edge val property
                    e_val := ""
                }
            }
            try {
                e_ref := first_edge.ref
            } catch Error as err { ; expected: optional edge ref property
                e_ref := ""
            }
            try {
                e_dn := String(first_edge.display_name)
            } catch Error as err { ; expected: optional edge display_name property
                e_dn := ""
            }
            try {
                body_info := CatiaEdgeBrep._ResolveOwningSolidBody(part, e_val, e_ref, e_dn)
            } catch Error as err {
                body_info := ""
                OutputDebug("[CatiaEdgeService] EnsureFaceGeoms: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
            }
        }

        ; ---- Step 0: In-process 批量面几何测量（单次 Evaluate，失败自动回退 COM） ----
        if (missing.Count > 0 && IsObject(body_info) && String(body_info.name) != "") {
            try {
                max_ms_ip := CatiaEdgeCache._CfgGetNum(cfg, "max_ms", 3500)
                max_faces_ip := CatiaEdgeCache._CfgGetNum(cfg, "max_faces", 2500)
                inst_key_ip := ""
                try inst_key_ip := CatiaEdgeCache.GetInstanceKey(hwnd)
                queries_ip := this._BuildScopedQueries("face", inst_key_ip)
                missing_keys_ip := []
                for fk_m in missing_list {
                    if (missing.Has(fk_m))
                        missing_keys_ip.Push(fk_m)
                }
                ipf := CatiaEdgeVbsEngine._EnsureFaceGeomsInProcess(app, String(body_info.name), missing_keys_ip, max_faces_ip, max_ms_ip, queries_ip, face_geom_map)
                if IsObject(ipf) {
                    if (String(ipf.used_q) != "" && IsObject(CatiaEdgeCache._working_face_query))
                        CatiaEdgeCache._working_face_query[inst_key_ip] := String(ipf.used_q)
                    if IsObject(ipf.resolved) {
                        for fk_r in ipf.resolved {
                            if missing.Has(fk_r)
                                missing.Delete(fk_r)
                        }
                    }
                }
            } catch Error as err {
                OutputDebug("[CatiaEdgeService] EnsureFaceGeoms: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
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
                } catch Error as err { ; expected: optional BRep face reference form
                    fref := ""
                }
                if !IsObject(fref) {
                    try {
                        fref := part.CreateReferenceFromBRepName("RSur:(" . frag . ");WithPermanentBody;WithoutBuildError;WithSelectingFeatureSupport;MFBRepVersion_CXR15", ctx_obj)
                    } catch Error as err { ; expected: optional BRep face reference fallback form
                        fref := ""
                    }
                }
                if !IsObject(fref)
                    continue
                meas := ""
                try {
                    meas := spa.GetMeasurable(fref)
                } catch Error as err { ; expected: optional measurable lookup
                    meas := ""
                }
                if !IsObject(meas)
                    continue
                gname := ""
                try {
                    gname := meas.GeometryName
                } catch Error as err { ; expected: optional GeometryName property
                    gname := ""
                }
                geom := CatiaEdgeComScanner._MeasureFaceGeom(meas, gname)
                if (geom.kind != "") {
                    face_geom_map[fk] := geom
                    missing.Delete(fk)
                }
            }
        }

        ; ---- Step 2: 仍缺失的面仅用单实体 ,sel 面查询回退（零 ,in / 零 ,all） ----
        if (missing.Count > 0 && IsObject(body_info) && IsObject(body_info.obj)) {
            sel := CatiaEdgeComScanner._GetSelection(doc)
            if IsObject(sel) {
                max_ms := CatiaEdgeCache._CfgGetNum(cfg, "max_ms", 3500)
                max_faces := CatiaEdgeCache._CfgGetNum(cfg, "max_faces", 2500)
                inst_key := ""
                try {
                    inst_key := CatiaEdgeCache.GetInstanceKey(hwnd)
                } catch Error as err { ; expected: optional instance key lookup
                    inst_key := ""
                }
                queries := this._BuildScopedQueries("face", inst_key)

                t0 := CatiaEdgeCache._QPC()
                backup := []
                prev_hso := true
                prev_rd := true
                try {
                    backup := CatiaEdgeComScanner._CaptureSelectionRefs(sel)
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
                        } catch Error as err { ; expected: unsupported query variant
                            continue
                        }
                        cnt_q := 0
                        try {
                            cnt_q := Floor(sel.Count + 0.0)
                        } catch Error as err { ; expected: optional selection count property
                            cnt_q := 0
                        }
                        if (cnt_q > 0) {
                            found := true
                            used_q := q
                            break
                        }
                    }
                    if (found && used_q != "") {
                        if IsObject(CatiaEdgeCache._working_face_query)
                            CatiaEdgeCache._working_face_query[inst_key] := used_q
                        cnt := 0
                        try {
                            cnt := Floor(sel.Count + 0.0)
                        } catch Error as err { ; expected: optional selection count property
                            cnt := 0
                        }
                        if (cnt > max_faces)
                            cnt := max_faces
                        Loop cnt {
                            if (missing.Count <= 0)
                                break
                            if (CatiaEdgeCache._ElapsedMs(t0) > max_ms)
                                break
                            item := ""
                            try {
                                item := sel.Item2(A_Index)
                            } catch Error as err { ; expected: fallback from Selection.Item2 to Item
                                try {
                                    item := sel.Item(A_Index)
                                } catch Error as err2 { ; expected: selection item lookup fallback
                                    item := ""
                                }
                            }
                            if !IsObject(item)
                                continue
                            val := ""
                            ref := ""
                            try {
                                val := item.Value
                            } catch Error as err { ; expected: optional selection item Value property
                                val := ""
                            }
                            try {
                                ref := item.Reference
                            } catch Error as err { ; expected: optional selection item Reference property
                                ref := ""
                            }
                            if (!IsObject(ref))
                                ref := IsObject(val) ? val : item
                            dn := CatiaEdgeBrep._ReadDisplayName(item, val, ref)
                            fk := EdgeGeometry._ExtractFaceKey(dn)
                            if (fk == "" || !missing.Has(fk) || face_geom_map.Has(fk))
                                continue
                            meas := CatiaEdgeComScanner._GetMeasurable(spa, ref, val)
                            if !IsObject(meas)
                                continue
                            gname := ""
                            try {
                                gname := meas.GeometryName
                            } catch Error as err { ; expected: optional GeometryName property
                                gname := ""
                            }
                            geom := CatiaEdgeComScanner._MeasureFaceGeom(meas, gname)
                            if (geom.kind != "") {
                                face_geom_map[fk] := geom
                                missing.Delete(fk)
                            }
                        }
                    }
                } finally {
                    try {
                        CatiaEdgeComScanner._RestoreSelection(sel, backup)
                    } catch Error as err {
                        OutputDebug("[CatiaEdgeService] EnsureFaceGeoms: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
                    }
                    try {
                        app.HSOSynchronized := (prev_hso ? true : false)
                    } catch Error as err {
                        OutputDebug("[CatiaEdgeService] EnsureFaceGeoms: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
                    }
                    try {
                        app.RefreshDisplay := (prev_rd ? true : false)
                    } catch Error as err {
                        OutputDebug("[CatiaEdgeService] EnsureFaceGeoms: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
                    }
                }
            }
        }
        return face_geom_map
    }

    ; =========================================================================
    ; 选择集应用与命令触发
    ; =========================================================================

    static ApplySelection(hwnd, edge_refs, append := false) {
        app := CatiaEdgeComScanner._GetApp(hwnd)
        if !IsObject(app)
            return false
        doc := CatiaEdgeComScanner._GetActiveDoc(app)
        if !IsObject(doc)
            return false
        sel := CatiaEdgeComScanner._GetSelection(doc)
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
                } catch Error as err { ; expected: optional HasOwnProp probe
                }
            }
            if CatiaEdgeVbsEngine._IsBrepRefDescriptor(obj) {
                has_brep := true
                bn := ""
                try {
                    bn := String(obj.body_name)
                } catch Error as err { ; expected: optional body_name property
                    bn := ""
                }
                if (body_name == "" && bn != "")
                    body_name := bn
                dn := ""
                try {
                    dn := String(obj.dn)
                } catch Error as err { ; expected: optional dn property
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
            try inst_key := CatiaEdgeCache.GetInstanceKey(hwnd)
            ok_ip := false
            try {
                ok_ip := CatiaEdgeVbsEngine._ApplyBrepSelectionInProcess(app, body_name, target_dns, append ? true : false, this._BuildScopedQueries("edge", inst_key))
            } catch Error as err {
                ok_ip := false
                OutputDebug("[CatiaEdgeService] ApplySelection: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
            }
            return ok_ip ? true : false
        }

        return CatiaEdgeComScanner._ApplySelectionOnSel(sel, edge_refs, append, app)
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
        } catch Error as err {
            rc := 0
            OutputDebug("[CatiaEdgeService] TriggerPartCommand: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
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
        } catch Error as err { ; expected: window pid lookup is best-effort
            pid := 0
        }
        if (!pid)
            return false
        root_hwnd := hwnd
        try {
            r := DllCall("GetAncestor", "Ptr", hwnd, "UInt", 2, "Ptr")
            if (r)
                root_hwnd := r
        } catch Error as err { ; expected: window ancestor lookup is best-effort
            root_hwnd := hwnd
        }
        list := []
        try {
            list := WinGetList("ahk_pid " . pid)
        } catch Error as err { ; expected: window enumeration is best-effort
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
            } catch Error as err { ; expected: window owner lookup is best-effort
                owner := 0
            }
            cls := ""
            try {
                cls := StrLower(String(WinGetClass("ahk_id " . w)))
            } catch Error as err { ; expected: window class lookup is best-effort
                cls := ""
            }
            ; 仅 owned 子窗口或 #32770 标准对话框才可能是 Fillet/Chamfer 命令对话框
            if (owner == 0 && cls != "#32770")
                continue
            title := ""
            try {
                title := WinGetTitle("ahk_id " . w)
            } catch Error as err { ; expected: window title lookup is best-effort
                title := ""
            }
            if (title == "")
                continue
            if CatiaEdgeComScanner._IsDialogCandidateWindow(w, root_hwnd, owner, cls, title)
                return true
        }
        return false
    }
}
