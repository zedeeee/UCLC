#Requires AutoHotkey v2.0

/**
 * EdgeGeometry.ahk
 * 纯 AHK v2 数学与拓扑工具库（零 COM / 零 UI 依赖）
 *
 * 统一约定：
 *   - 所有三维向量使用 1-based 数组 [x, y, z]
 *   - 所有边索引（edge index / matched_indices / vid）均为 1-based
 *   - edge_rec 字段：
 *       index, ref, display_name, edge_kind, face_keys,
 *       is_line, is_circle, len, r, dir, axis,
 *       start, mid, end, center
 */
class EdgeGeometry {
    static DEG_TO_RAD := 0.017453292519943295
    static RAD_TO_DEG := 57.29577951308232
    static _EPS := 1.0e-12

    ; =========================================================================
    ; 基础向量运算
    ; =========================================================================

    static VecAdd(a, b) {
        return [a[1] + b[1] + 0.0, a[2] + b[2] + 0.0, a[3] + b[3] + 0.0]
    }

    static VecSub(a, b) {
        return [a[1] - b[1] + 0.0, a[2] - b[2] + 0.0, a[3] - b[3] + 0.0]
    }

    static VecScale(v, s) {
        return [v[1] * s + 0.0, v[2] * s + 0.0, v[3] * s + 0.0]
    }

    static VecDot(a, b) {
        return a[1] * b[1] + a[2] * b[2] + a[3] * b[3]
    }

    static VecCross(a, b) {
        return [
            a[2] * b[3] - a[3] * b[2] + 0.0,
            a[3] * b[1] - a[1] * b[3] + 0.0,
            a[1] * b[2] - a[2] * b[1] + 0.0
        ]
    }

    static VecLen(v) {
        return Sqrt(this.VecDot(v, v))
    }

    static VecNormalize(v) {
        l := this.VecLen(v)
        if (l <= this._EPS)
            return [0.0, 0.0, 0.0]
        return [v[1] / l + 0.0, v[2] / l + 0.0, v[3] / l + 0.0]
    }

    static Dist(a, b) {
        return this.VecLen(this.VecSub(a, b))
    }

    static DistSq(a, b) {
        dx := a[1] - b[1]
        dy := a[2] - b[2]
        dz := a[3] - b[3]
        return dx * dx + dy * dy + dz * dz
    }

    /**
     * 点 pt 到过 line_pt、方向 line_dir 的直线的垂直距离。
     * 任一输入无效或 line_dir 为零向量时返回 1.0e18。
     */
    static PointToLineDist(pt, line_pt, line_dir) {
        p := this._ToVec3(pt)
        o := this._ToVec3(line_pt)
        d := this._ToVec3(line_dir)
        if (!p || !o || !d)
            return 1.0e18
        u := this.VecNormalize(d)
        if (this.VecLen(u) <= this._EPS)
            return 1.0e18
        return this.VecLen(this.VecCross(this.VecSub(p, o), u))
    }

    static Clamp(x, lo, hi) {
        if (x < lo)
            return lo
        if (x > hi)
            return hi
        return x
    }

    ; =========================================================================
    ; 角度计算
    ; =========================================================================

    /**
     * 两方向夹角（度）。
     * 零向量返回 180.0；undirected=true 返回 [0,90]；false 返回 [0,180]。
     */
    static AngleDegBetweenDirs(d1, d2, undirected := true) {
        if (!IsObject(d1) || !IsObject(d2))
            return 180.0
        l1 := this.VecLen(d1)
        l2 := this.VecLen(d2)
        if (l1 <= this._EPS || l2 <= this._EPS)
            return 180.0
        c := this.VecDot(d1, d2) / (l1 * l2)
        if (undirected)
            c := Abs(c)
        c := this.Clamp(c, -1.0, 1.0)
        ang := ACos(c) * this.RAD_TO_DEG
        if (undirected && ang > 90.0)
            ang := 180.0 - ang
        return ang
    }

    /**
     * 共享顶点处两条边“从顶点向外发散”的内夹角（度）。
     * 直走共线 = 180°，直角 = 90°，锐角 < 90°。
     */
    static OutwardInteriorAngleDeg(t1, t2) {
        return this.AngleDegBetweenDirs(t1, t2, false)
    }

    ; =========================================================================
    ; B-Rep 显示名解析（括号深度计数，禁用非贪婪正则）
    ; =========================================================================

    static ParseBRepDisplayName(display_name) {
        res := { edge_kind: "Other", faces: [], face_keys: [] }
        s := String(display_name)
        if RegExMatch(s, "i)\bSelection_(REdge|RSur)\s*:", &km)
            res.edge_kind := (StrLower(km[1]) == "redge") ? "REdge" : "RSur"
        else if RegExMatch(s, "i)(?:^|[^A-Za-z0-9_])(REdge|RSur):\(", &km)
            res.edge_kind := (StrLower(km[1]) == "redge") ? "REdge" : "RSur"

        ; 仅匹配独立的 Edge:( 令牌，避免误命中 Selection_REdge:( 中的子串
        if !RegExMatch(s, "i)(?:^|[^A-Za-z0-9_])(Edge:\()", &em)
            return res
        edge_pos := em.Pos(1)
        if (edge_pos == 0)
            return res

        open_pos := edge_pos + 5
        close_pos := this._FindMatchingParen(s, open_pos)
        if (close_pos == 0)
            content := SubStr(s, open_pos + 1)
        else
            content := SubStr(s, open_pos + 1, close_pos - open_pos - 1)

        clen := StrLen(content)
        i := 1
        depth := 0
        while (i <= clen) {
            ch := SubStr(content, i, 1)
            if (ch == "(") {
                depth += 1
                i += 1
                continue
            }
            if (ch == ")") {
                depth -= 1
                i += 1
                continue
            }
            if (depth == 0 && SubStr(content, i, 6) == "Face:(") {
                f_open := i + 5
                f_close := this._FindMatchingParen(content, f_open)
                if (f_close == 0)
                    break
                frag := SubStr(content, i, f_close - i + 1)
                res.faces.Push(frag)
                res.face_keys.Push(this._ExtractFaceKey(frag))
                i := f_close + 1
                continue
            }
            i += 1
        }
        return res
    }

    /** 返回 str 中 open_pos 处 '(' 对应的配平 ')' 位置，未找到返回 0 */
    static _FindMatchingParen(str, open_pos) {
        slen := StrLen(str)
        if (open_pos < 1 || open_pos > slen)
            return 0
        depth := 0
        i := open_pos
        while (i <= slen) {
            ch := SubStr(str, i, 1)
            if (ch == "(") {
                depth += 1
            } else if (ch == ")") {
                depth -= 1
                if (depth == 0)
                    return i
            }
            i += 1
        }
        return 0
    }

    /** 提取 Face:(...) 片段核心键：优先配平 Brp:(...)，否则整段去空白 */
    static _ExtractFaceKey(fragment) {
        frag := String(fragment)
        bp := InStr(frag, "Brp:(", false)
        if (bp > 0) {
            open_pos := bp + 4
            close_pos := this._FindMatchingParen(frag, open_pos)
            if (close_pos > 0) {
                core := SubStr(frag, bp, close_pos - bp + 1)
                return RegExReplace(core, "\s+", "")
            }
        }
        return RegExReplace(frag, "\s+", "")
    }

    ; =========================================================================
    ; B-Rep 特征归属候选解析 / 面图 BFS（纯函数，零 COM）
    ; =========================================================================

    /**
     * 从 B-Rep DisplayName 提取特征归属候选：
     *   result_feat / result_tag : Edge:(...) 或 Face:(...) 外层闭合后紧跟的 <Feat>_ResultOUT
     *   brp_features             : 所有 Brp:(<Feat>;...) 内部特征名（去重，非草图特征在前）
     */
    static ExtractBRepFeatureCandidates(display_name) {
        res := { result_feat: "", result_tag: "", brp_features: [] }
        s := String(display_name)
        if (s == "")
            return res

        tail := ""
        if RegExMatch(s, "i)(?:^|[^A-Za-z0-9_])(Edge:\()", &em) {
            edge_pos := em.Pos(1)
            if (edge_pos > 0) {
                open_pos := edge_pos + 5
                close_pos := this._FindMatchingParen(s, open_pos)
                if (close_pos > 0)
                    tail := SubStr(s, close_pos + 1)
            }
        }
        if (tail == "") {
            if RegExMatch(s, "i)(?:^|[^A-Za-z0-9_])(Face:\()", &fm) {
                face_pos := fm.Pos(1)
                if (face_pos > 0) {
                    open_pos := face_pos + 5
                    close_pos := this._FindMatchingParen(s, open_pos)
                    if (close_pos > 0)
                        tail := SubStr(s, close_pos + 1)
                }
            }
        }
        if (tail != "") {
            if RegExMatch(tail, "i);([^;()\s]+)_ResultOUT(?=;|\)|$)", &mm) {
                feat := Trim(String(mm[1]))
                if (feat != "") {
                    res.result_feat := feat
                    res.result_tag := feat . "_ResultOUT"
                }
            }
        }

        non_sketch := []
        sketch_like := []
        seen := Map()
        pos := 1
        while true {
            m := RegExMatch(s, "i)Brp:\(\s*([^;()\s]+)", &bm, pos)
            if (m == 0)
                break
            fname := Trim(String(bm[1]))
            pos := m + 1
            fname := RegExReplace(fname, "i)_ResultOUT$", "")
            if (fname == "" || seen.Has(fname))
                continue
            seen[fname] := true
            if RegExMatch(fname, "i)^(Sketch|Profile|Axis|Plane|Point|Line)\b")
                sketch_like.Push(fname)
            else
                non_sketch.Push(fname)
        }
        for f in non_sketch
            res.brp_features.Push(f)
        for f in sketch_like
            res.brp_features.Push(f)
        return res
    }

    /**
     * 基于 face_key 面共享邻接的 BFS（仅用于 loop/ring 局部候选裁剪）。
     * @param edges     边记录数组（1-based），每条含 face_keys 或 display_name
     * @param seed_idx  种子边 1-based 索引
     * @return { indices: [...], reached_cap: bool, hops_used: int }
     */
    static BuildFaceGraphBfsIndices(edges, seed_idx, max_hops := 10, max_nodes := 320) {
        result := []
        if !(edges is Array)
            return { indices: result, reached_cap: false, hops_used: 0 }
        n := edges.Length
        if (!IsNumber(seed_idx))
            return { indices: result, reached_cap: false, hops_used: 0 }
        si := Floor(seed_idx + 0.0)
        if (si < 1 || si > n)
            return { indices: result, reached_cap: false, hops_used: 0 }

        if (!IsNumber(max_hops) || max_hops < 0)
            max_hops := 10
        if (!IsNumber(max_nodes) || max_nodes < 1)
            max_nodes := 320
        max_hops := Floor(max_hops + 0.0)
        max_nodes := Floor(max_nodes + 0.0)

        ; 邻接表：face_key -> 关联边索引数组；同时缓存每条边的去重 face_keys
        face_to_edges := Map()
        edge_faces := []
        Loop n {
            idx := A_Index
            e := edges[idx]
            fks := this._EnsureFaceKeys(e)
            clean := []
            for fk in fks {
                if (fk == "")
                    continue
                dup := false
                for c in clean {
                    if (c == fk) {
                        dup := true
                        break
                    }
                }
                if (!dup)
                    clean.Push(fk)
            }
            edge_faces.Push(clean)
            for fk in clean {
                if !face_to_edges.Has(fk)
                    face_to_edges[fk] := []
                lst := face_to_edges[fk]
                if (lst.Length == 0 || lst[lst.Length] != idx)
                    lst.Push(idx)
            }
        }

        visited := Map()
        visited[si] := true
        result.Push(si)
        if (result.Length >= max_nodes)
            return { indices: result, reached_cap: true, hops_used: 0 }
        if (max_hops <= 0)
            return { indices: result, reached_cap: false, hops_used: 0 }

        frontier := []
        seen_faces := Map()
        for fk in edge_faces[si] {
            if (!seen_faces.Has(fk)) {
                seen_faces[fk] := true
                frontier.Push(fk)
            }
        }

        hops := 0
        while (hops < max_hops && frontier.Length > 0 && result.Length < max_nodes) {
            hops += 1
            next_frontier := []
            next_seen := Map()
            for fk in frontier {
                if !face_to_edges.Has(fk)
                    continue
                for ei in face_to_edges[fk] {
                    if visited.Has(ei)
                        continue
                    visited[ei] := true
                    result.Push(ei)
                    for efk in edge_faces[ei] {
                        if (!seen_faces.Has(efk) && !next_seen.Has(efk)) {
                            next_seen[efk] := true
                            next_frontier.Push(efk)
                        }
                    }
                    if (result.Length >= max_nodes)
                        break
                }
                if (result.Length >= max_nodes)
                    break
            }
            for nfk in next_frontier
                seen_faces[nfk] := true
            frontier := next_frontier
        }

        return {
            indices: result,
            reached_cap: (result.Length >= max_nodes),
            hops_used: hops
        }
    }

    ; =========================================================================
    ; 面法向与锐边判定
    ; =========================================================================

    /**
     * 计算面在点 pt 处的单位法向；不支持或退化返回 ""。
     * face_geom.kind => "plane" | "cylinder" | "sphere" | "cone"
     */
    static EvalSurfaceNormal(face_geom, pt) {
        if !IsObject(face_geom)
            return ""
        kind := StrLower(Trim(String(this._PropGet(face_geom, "kind", ""))))
        if (kind == "")
            kind := StrLower(Trim(String(this._PropGet(face_geom, "type", ""))))
        p := this._ToVec3(pt)
        if (!p)
            return ""

        if (kind == "plane") {
            if !this._PropHas(face_geom, "normal")
                return ""
            n := this._ToVec3(this._PropGet(face_geom, "normal", ""))
            if (!n)
                return ""
            u := this.VecNormalize(n)
            if (this.VecLen(u) <= this._EPS)
                return ""
            return u
        }

        if (kind == "cylinder") {
            if (!this._PropHas(face_geom, "origin") || !this._PropHas(face_geom, "axis"))
                return ""
            o := this._ToVec3(this._PropGet(face_geom, "origin", ""))
            ax := this._ToVec3(this._PropGet(face_geom, "axis", ""))
            if (!o || !ax)
                return ""
            a := this.VecNormalize(ax)
            if (this.VecLen(a) <= this._EPS)
                return ""
            r := this.VecSub(p, o)
            radial := this.VecSub(r, this.VecScale(a, this.VecDot(r, a)))
            u := this.VecNormalize(radial)
            if (this.VecLen(u) <= this._EPS)
                return ""
            return u
        }

        if (kind == "sphere") {
            if !this._PropHas(face_geom, "center")
                return ""
            c := this._ToVec3(this._PropGet(face_geom, "center", ""))
            if (!c)
                return ""
            u := this.VecNormalize(this.VecSub(p, c))
            if (this.VecLen(u) <= this._EPS)
                return ""
            return u
        }

        if (kind == "cone") {
            if (!this._PropHas(face_geom, "origin") || !this._PropHas(face_geom, "axis") || !this._PropHas(face_geom, "half_angle_deg"))
                return ""
            o := this._ToVec3(this._PropGet(face_geom, "origin", ""))
            ax := this._ToVec3(this._PropGet(face_geom, "axis", ""))
            hdeg := this._PropGet(face_geom, "half_angle_deg", "")
            if (!o || !ax || !IsNumber(hdeg))
                return ""
            a := this.VecNormalize(ax)
            if (this.VecLen(a) <= this._EPS)
                return ""
            r := this.VecSub(p, o)
            radial := this.VecSub(r, this.VecScale(a, this.VecDot(r, a)))
            u := this.VecNormalize(radial)
            if (this.VecLen(u) <= this._EPS)
                return ""
            h := (hdeg + 0.0) * this.DEG_TO_RAD
            n := this.VecSub(this.VecScale(u, Cos(h)), this.VecScale(a, Sin(h)))
            un := this.VecNormalize(n)
            if (this.VecLen(un) <= this._EPS)
                return ""
            return un
        }

        return ""
    }

    /**
     * 通过两面在边中点处的法向夹角判定锐边。
     * @return "sharp" | "smooth" | "unknown"
     */
    static ClassifySharpness(edge_rec, face_geom_map, sharp_tol_deg := 5.0) {
        if (!IsObject(edge_rec) || !IsObject(face_geom_map))
            return "unknown"
        fks := this._EnsureFaceKeys(edge_rec)
        if (fks.Length < 2)
            return "unknown"

        pt := this._ToVec3(this._PropGet(edge_rec, "mid", ""))
        if (!pt)
            pt := this._ToVec3(this._PropGet(edge_rec, "start", ""))
        if (!pt)
            pt := this._ToVec3(this._PropGet(edge_rec, "end", ""))
        if (!pt)
            return "unknown"

        g1 := this._FaceGeomGet(face_geom_map, fks[1])
        g2 := this._FaceGeomGet(face_geom_map, fks[2])
        if (!IsObject(g1) || !IsObject(g2))
            return "unknown"

        n1 := this.EvalSurfaceNormal(g1, pt)
        n2 := this.EvalSurfaceNormal(g2, pt)
        if (!IsObject(n1) || !IsObject(n2))
            return "unknown"

        ang := this.AngleDegBetweenDirs(n1, n2, true)
        if (ang >= sharp_tol_deg)
            return "sharp"
        return "smooth"
    }

    ; =========================================================================
    ; 端点切向估计
    ; =========================================================================

    /**
     * 返回 { start_out, end_out }：由端点指向边内部的单位向量。
     * 直线用 end-start / start-end；曲线用三点二次 Lagrange 导数，
     * 退化时回退 mid-start / mid-end。
     */
    static EstimateEndTangents(edge_rec) {
        zero := [0.0, 0.0, 0.0]
        if !IsObject(edge_rec)
            return { start_out: zero, end_out: zero }
        p0 := this._ToVec3(this._PropGet(edge_rec, "start", ""))
        p2 := this._ToVec3(this._PropGet(edge_rec, "end", ""))
        if (!p0 || !p2)
            return { start_out: zero, end_out: zero }
        p1 := this._ToVec3(this._PropGet(edge_rec, "mid", ""))
        if (!p1)
            p1 := this.VecScale(this.VecAdd(p0, p2), 0.5)

        if this._PropGet(edge_rec, "is_line", false) {
            so := this.VecNormalize(this.VecSub(p2, p0))
            eo := this.VecNormalize(this.VecSub(p0, p2))
            return { start_out: so, end_out: eo }
        }

        ; start_out = normalize(-3*p0 + 4*p1 - p2)
        v0 := this.VecAdd(
            this.VecSub(this.VecScale(p1, 4.0), this.VecScale(p0, 3.0)),
            this.VecScale(p2, -1.0)
        )
        so := this.VecNormalize(v0)
        if (this.VecLen(so) <= this._EPS) {
            so := this.VecNormalize(this.VecSub(p1, p0))
            if (this.VecLen(so) <= this._EPS)
                so := zero
        }

        ; end_out = normalize(-p0 + 4*p1 - 3*p2)
        v1 := this.VecAdd(
            this.VecSub(this.VecScale(p1, 4.0), this.VecScale(p2, 3.0)),
            this.VecScale(p0, -1.0)
        )
        eo := this.VecNormalize(v1)
        if (this.VecLen(eo) <= this._EPS) {
            eo := this.VecNormalize(this.VecSub(p1, p2))
            if (this.VecLen(eo) <= this._EPS)
                eo := zero
        }

        return { start_out: so, end_out: eo }
    }

    ; =========================================================================
    ; 顶点聚类与单面同环分解
    ; =========================================================================

    /**
     * 端点有效性校验（防止 [0,0,0] 原点簇污染）。
     * 无效情形：points_ok 为假；缺少 start/end；起终点均为原点且非圆且长度为零。
     */
    static _HasValidEndpoints(edge_rec) {
        if (!IsObject(edge_rec))
            return false
        if (this._PropHas(edge_rec, "points_ok") && !this._PropGet(edge_rec, "points_ok", true))
            return false
        if (!this._PropHas(edge_rec, "start") || !this._PropHas(edge_rec, "end"))
            return false
        p0 := this._ToVec3(this._PropGet(edge_rec, "start", ""))
        p2 := this._ToVec3(this._PropGet(edge_rec, "end", ""))
        if (!p0 || !p2)
            return false
        zero0 := (Abs(p0[1]) <= this._EPS && Abs(p0[2]) <= this._EPS && Abs(p0[3]) <= this._EPS)
        zero2 := (Abs(p2[1]) <= this._EPS && Abs(p2[2]) <= this._EPS && Abs(p2[3]) <= this._EPS)
        if (zero0 && zero2)
            return false
        return true
    }

    /**
     * 写死排除相切/边界/非锐边（BorderREdge、BEdge:、面数<2、smooth）。
     * @return { excluded: bool, is_unknown: bool, reason: "border"|"smooth"|"unknown"|"sharp" }
     */
    static _IsExcludedNonSharpEdge(edge_rec, face_geom_map, sharp_tol_deg := 5.0, keep_unknown_sharp := true) {
        dn := String(this._PropGet(edge_rec, "display_name", ""))
        if (InStr(dn, "BorderREdge", false) || InStr(dn, "BEdge:", false))
            return { excluded: true, is_unknown: false, reason: "border" }
        if (this._EnsureFaceKeys(edge_rec).Length < 2)
            return { excluded: true, is_unknown: false, reason: "border" }
        cls := this.ClassifySharpness(edge_rec, face_geom_map, sharp_tol_deg)
        if (cls == "smooth")
            return { excluded: true, is_unknown: false, reason: "smooth" }
        if (cls == "unknown")
            return { excluded: !keep_unknown_sharp, is_unknown: true, reason: "unknown" }
        return { excluded: false, is_unknown: false, reason: "sharp" }
    }

    /**
     * 网格桶（Floor(coord/eps)）+ 27 邻格精确 DistSq<=eps^2 聚类。
     * 返回 { start_vids, end_vids, vid_to_edges }
     * 无效边（_HasValidEndpoints 为假）保留索引占位 0，不参与聚类也不进入 vid_to_edges。
     * 闭合整圆（start 与 end 同簇）在 vid_to_edges 中只出现一次，不产生自环重复。
     */
    static BuildVertexClusters(edges, eps := 0.01) {
        start_vids := []
        end_vids := []
        vid_to_edges := Map()
        if (!IsObject(edges) || edges.Length == 0)
            return { start_vids: start_vids, end_vids: end_vids, vid_to_edges: vid_to_edges }

        if (eps <= 0)
            eps := 1.0e-9
        eps2 := eps * eps
        buckets := Map()
        reps := []

        n := edges.Length
        Loop n {
            idx := A_Index
            e := edges[idx]
            if (!this._HasValidEndpoints(e)) {
                start_vids.Push(0)
                end_vids.Push(0)
                continue
            }
            p_start := this._ToVec3(this._PropGet(e, "start", ""))
            p_end := this._ToVec3(this._PropGet(e, "end", ""))
            if (!p_start)
                p_start := [0.0, 0.0, 0.0]
            if (!p_end)
                p_end := p_start

            sv := this._FindOrCreateVertex(p_start, eps, eps2, buckets, reps)
            ev := this._FindOrCreateVertex(p_end, eps, eps2, buckets, reps)
            start_vids.Push(sv)
            end_vids.Push(ev)

            this._AddVidEdge(vid_to_edges, sv, idx)
            if (ev != sv)
                this._AddVidEdge(vid_to_edges, ev, idx)
        }

        return { start_vids: start_vids, end_vids: end_vids, vid_to_edges: vid_to_edges }
    }

    static _FindOrCreateVertex(pt, eps, eps2, buckets, reps) {
        ix := Floor(pt[1] / eps)
        iy := Floor(pt[2] / eps)
        iz := Floor(pt[3] / eps)
        ; 27 邻格精确判定
        dx := -1
        while (dx <= 1) {
            dy := -1
            while (dy <= 1) {
                dz := -1
                while (dz <= 1) {
                    key := (ix + dx) . "|" . (iy + dy) . "|" . (iz + dz)
                    if buckets.Has(key) {
                        for vid in buckets[key] {
                            if (this.DistSq(reps[vid], pt) <= eps2)
                                return vid
                        }
                    }
                    dz += 1
                }
                dy += 1
            }
            dx += 1
        }
        vid := reps.Length + 1
        reps.Push([pt[1] + 0.0, pt[2] + 0.0, pt[3] + 0.0])
        key := ix . "|" . iy . "|" . iz
        if !buckets.Has(key)
            buckets[key] := []
        buckets[key].Push(vid)
        return vid
    }

    static _AddVidEdge(vid_to_edges, vid, edge_idx) {
        if !vid_to_edges.Has(vid)
            vid_to_edges[vid] := []
        lst := vid_to_edges[vid]
        for existing in lst {
            if (existing == edge_idx)
                return
        }
        lst.Push(edge_idx)
    }

    /**
     * 在单面边集内按共享顶点做连通分量分解，返回含 seed_idx 的同环边索引数组。
     * face_edges: 该面边记录数组（1-based），记录带 .index 时按原边索引解析与返回，
     *             否则按 face_edges 的 1-based 位置解析与返回。
     */
    static FindFaceLoopEdges(face_edges, seed_idx, vertex_eps := 0.01) {
        result := []
        if (!IsObject(face_edges))
            return result
        m := face_edges.Length
        if (m == 0)
            return result

        use_orig := true
        Loop m {
            e := face_edges[A_Index]
            if (!IsObject(e) || !this._PropHas(e, "index") || !IsNumber(this._PropGet(e, "index", ""))) {
                use_orig := false
                break
            }
        }

        seed_pos := 0
        if (use_orig) {
            Loop m {
                if (Floor(this._PropGet(face_edges[A_Index], "index", 0) + 0.0) == seed_idx) {
                    seed_pos := A_Index
                    break
                }
            }
        }
        if (seed_pos == 0) {
            if (seed_idx >= 1 && seed_idx <= m)
                seed_pos := seed_idx
            else
                return result
        }
        if (!this._HasValidEndpoints(face_edges[seed_pos]))
            return result

        cl := this.BuildVertexClusters(face_edges, vertex_eps)
        parent := []
        Loop m
            parent.Push(A_Index)

        for vid, lst in cl.vid_to_edges {
            if (lst.Length <= 1)
                continue
            first := lst[1]
            i := 2
            while (i <= lst.Length) {
                this._DsuUnion(parent, first, lst[i])
                i += 1
            }
        }

        root := this._DsuFind(parent, seed_pos)
        Loop m {
            pos := A_Index
            if !this._HasValidEndpoints(face_edges[pos])
                continue
            if (this._DsuFind(parent, pos) == root) {
                if (use_orig)
                    result.Push(Floor(this._PropGet(face_edges[pos], "index", pos) + 0.0))
                else
                    result.Push(pos)
            }
        }
        return result
    }

    static _DsuFind(parent, x) {
        root := x
        while (parent[root] != root)
            root := parent[root]
        cur := x
        while (parent[cur] != root) {
            nxt := parent[cur]
            parent[cur] := root
            cur := nxt
        }
        return root
    }

    static _DsuUnion(parent, a, b) {
        ra := this._DsuFind(parent, a)
        rb := this._DsuFind(parent, b)
        if (ra != rb)
            parent[rb] := ra
    }

    ; =========================================================================
    ; 边匹配主入口
    ; =========================================================================

    /**
     * @param seed_edge     种子边记录
     * @param all_edges     候选边记录数组（1-based）
     * @param mode          匹配模式
     * @param cfg           Map 或 Object（可缺省为空）；filter_tangent 默认 true
     * @param face_geom_map face_key -> face_geom（直线模式判定锐边/相切边使用）
     * @return { ok, mode, matched_indices, unknown_count, message }
     */
    static MatchEdges(seed_edge, all_edges, mode, cfg, face_geom_map := "") {
        mode := String(mode)
        n := IsObject(all_edges) ? all_edges.Length : 0
        seed_idx := this._EdgeIndex(seed_edge, all_edges)
        if (seed_idx <= 0)
            return { ok: false, mode: mode, matched_indices: [], unknown_count: 0, message: "seed edge not found" }

        extras := []
        unknown_count := 0

        if (mode == "parallel_sharp" || mode == "parallel_same_len" || mode == "draft_angle" || mode == "dir_and_len") {
            if !this._PropGet(seed_edge, "is_line", false)
                return this._BuildMatchResult(seed_idx, [], mode, 0, "seed is not a line")

            seed_dir := this._EdgeDir(seed_edge)
            seed_len := this._EdgeLen(seed_edge)
            strict_dir_tol := this._CfgGet(cfg, "strict_dir_tol_deg", 0.1)
            strict_len_tol := this._CfgGet(cfg, "strict_len_tol_mm", 0.01)
            angle_tol := this._CfgGet(cfg, "angle_tol_deg", 5.0)
            len_tol := this._CfgGet(cfg, "len_tol_mm", 0.1)
            sharp_tol := this._CfgGet(cfg, "sharp_angle_tol_deg", this._CfgGet(cfg, "sharp_tol_deg", 5.0))
            keep_unknown := this._CfgGet(cfg, "keep_unknown_sharp", true)
            filter_tangent := this._CfgGet(cfg, "filter_tangent", true)

            Loop n {
                idx := A_Index
                if (idx == seed_idx)
                    continue
                e := all_edges[idx]
                if !IsObject(e)
                    continue
                if !this._PropGet(e, "is_line", false)
                    continue

                dir_tol := (mode == "parallel_sharp" || mode == "parallel_same_len") ? strict_dir_tol : angle_tol
                ang := this.AngleDegBetweenDirs(seed_dir, this._EdgeDir(e), true)
                if (ang > dir_tol)
                    continue

                len_diff := Abs(this._EdgeLen(e) - seed_len)
                if (mode == "parallel_same_len" || mode == "draft_angle") {
                    if (len_diff > strict_len_tol)
                        continue
                } else if (mode == "dir_and_len") {
                    if (len_diff > len_tol)
                        continue
                }

                if (filter_tangent) {
                    dn := String(this._PropGet(e, "display_name", ""))
                    if (InStr(dn, "BorderREdge", false) || InStr(dn, "BEdge:", false))
                        continue
                    if (this._EnsureFaceKeys(e).Length < 2)
                        continue
                    cls := this.ClassifySharpness(e, face_geom_map, sharp_tol)
                    if (cls == "smooth") {
                        continue
                    } else if (cls == "unknown") {
                        unknown_count += 1
                        if (!keep_unknown)
                            continue
                    }
                }
                extras.Push(idx)
            }
        } else if (mode == "similar") {
            if !this._PropGet(seed_edge, "is_line", false)
                return { ok: true, mode: "similar", matched_indices: [seed_idx], unknown_count: 0, message: "相似边仅支持直线边" }

            seed_dir := this._EdgeDir(seed_edge)
            if (this.VecLen(seed_dir) <= this._EPS)
                return this._BuildMatchResult(seed_idx, [], "similar", 0, "")
            seed_len := this._EdgeLen(seed_edge)

            raw_ang := this._CfgGet(cfg, "angle_tol_deg", 5.0)
            angle_tol := this.Clamp(Number(raw_ang + 0.0), 0.0, 89.0)
            eff_ang := (angle_tol == 0.0) ? 0.01 : angle_tol

            raw_len := this._CfgGet(cfg, "len_tol_mm", 0.1)
            raw_len_num := Number(raw_len + 0.0)
            ignore_len := false
            eff_len := -1.0
            if (raw_len_num < 0) {
                ignore_len := true
                eff_len := -1.0
            } else {
                len_tol := this.Clamp(raw_len_num, 0.0, 1000.0)
                eff_len := (len_tol == 0.0) ? 0.001 : len_tol
            }

            sharp_tol := this._CfgGet(cfg, "sharp_angle_tol_deg", this._CfgGet(cfg, "sharp_tol_deg", 5.0))
            keep_unknown := this._CfgGet(cfg, "keep_unknown_sharp", true)

            Loop n {
                idx := A_Index
                if (idx == seed_idx)
                    continue
                e := all_edges[idx]
                if !IsObject(e)
                    continue
                if !this._PropGet(e, "is_line", false)
                    continue

                ang := this.AngleDegBetweenDirs(seed_dir, this._EdgeDir(e), true)
                if (ang > eff_ang)
                    continue

                if (!ignore_len && Abs(this._EdgeLen(e) - seed_len) > eff_len)
                    continue

                chk := this._IsExcludedNonSharpEdge(e, face_geom_map, sharp_tol, keep_unknown)
                if (chk.is_unknown)
                    unknown_count += 1
                if (chk.excluded)
                    continue

                extras.Push(idx)
            }
        } else if (mode == "loop") {
            res := this._MatchLoop(seed_edge, all_edges, cfg, face_geom_map)
            res.mode := "loop"
            return res
        } else if (mode == "ring") {
            return this._MatchRing(seed_edge, all_edges, cfg, face_geom_map)
        } else if (mode == "curve_same_radius" || mode == "curve_same_radius_axis" || mode == "curve_same_len") {
            len_tol := this._CfgGet(cfg, "len_tol_mm", 0.1)
            strict_dir_tol := this._CfgGet(cfg, "strict_dir_tol_deg", 0.1)
            strict_len_tol := this._CfgGet(cfg, "strict_len_tol_mm", 0.01)
            seed_is_circle := this._PropGet(seed_edge, "is_circle", false)
            seed_r := this._PropHas(seed_edge, "radius") ? this._PropGet(seed_edge, "radius", 0) : this._PropGet(seed_edge, "r", 0)
            seed_len := this._EdgeLen(seed_edge)
            seed_axis := this._EdgeAxis(seed_edge)
            seed_center := this._ToVec3(this._PropGet(seed_edge, "center", ""))

            Loop n {
                idx := A_Index
                if (idx == seed_idx)
                    continue
                e := all_edges[idx]
                if !IsObject(e)
                    continue

                if (mode == "curve_same_radius" || mode == "curve_same_radius_axis") {
                    if (!this._PropGet(e, "is_circle", false) || !seed_is_circle)
                        continue
                    r := this._PropHas(e, "radius") ? this._PropGet(e, "radius", 0) : this._PropGet(e, "r", 0)
                    if (Abs(r - seed_r) > len_tol)
                        continue
                    if (mode == "curve_same_radius_axis") {
                        if (this.AngleDegBetweenDirs(this._EdgeAxis(e), seed_axis, true) > strict_dir_tol)
                            continue
                        e_center := this._ToVec3(this._PropGet(e, "center", ""))
                        if (!seed_center || !e_center)
                            continue
                        if (this.PointToLineDist(e_center, seed_center, seed_axis) > strict_len_tol)
                            continue
                    }
                    extras.Push(idx)
                } else { ; curve_same_len
                    if (this._PropGet(e, "is_line", false))
                        continue
                    if (Abs(this._EdgeLen(e) - seed_len) <= len_tol)
                        extras.Push(idx)
                }
            }
        } else if (mode == "curve_loop") {
            res := this._MatchLoop(seed_edge, all_edges, cfg, face_geom_map)
            res.mode := "curve_loop"
            return res
        } else {
            return { ok: false, mode: mode, matched_indices: [seed_idx], unknown_count: 0, message: "unsupported mode: " . mode }
        }

        return this._BuildMatchResult(seed_idx, extras, mode, unknown_count, "")
    }

    static _BuildMatchResult(seed_idx, extras, mode, unknown_count, message := "") {
        seen := Map()
        seen[seed_idx] := true
        others := []
        if IsObject(extras) {
            for v in extras {
                i := Floor(v + 0.0)
                if (i >= 1 && !seen.Has(i)) {
                    seen[i] := true
                    others.Push(i)
                }
            }
        }
        ; 插入排序升序
        m := others.Length
        if (m > 1) {
            Loop m - 1 {
                pos := A_Index + 1
                key := others[pos]
                j := pos - 1
                while (j >= 1 && others[j] > key) {
                    others[j + 1] := others[j]
                    j -= 1
                }
                others[j + 1] := key
            }
        }
        matched := [seed_idx]
        for i in others
            matched.Push(i)
        return { ok: true, mode: mode, matched_indices: matched, unknown_count: unknown_count, message: message }
    }

    ; =========================================================================
    ; Loop 模式（两端迭代推进，内夹角 > 90 且严格唯一胜出）
    ; =========================================================================

    static _MatchLoop(seed_edge, all_edges, cfg, face_geom_map := "") {
        if (!IsObject(all_edges) || all_edges.Length == 0)
            return { ok: false, mode: "loop", seed_idx: 0, matched_indices: [], chain_a: [], chain_b: [], is_closed: false, stop_a: "not_found", stop_b: "not_found", count_a: 0, count_b: 0, unknown_count: 0, message: "边集合为空" }
        seed_idx := this._EdgeIndex(seed_edge, all_edges)
        if (seed_idx <= 0 || seed_idx > all_edges.Length)
            return { ok: false, mode: "loop", seed_idx: 0, matched_indices: [], chain_a: [], chain_b: [], is_closed: false, stop_a: "not_found", stop_b: "not_found", count_a: 0, count_b: 0, unknown_count: 0, message: "种子边不在候选边集合中" }

        if (!this._HasValidEndpoints(seed_edge))
            return { ok: true, mode: "loop", seed_idx: seed_idx, matched_indices: [seed_idx], chain_a: [], chain_b: [], is_closed: false, stop_a: "invalid_seed", stop_b: "invalid_seed", count_a: 0, count_b: 0, unknown_count: 0, message: "种子边端点无效，无法串接 Loop" }

        vertex_eps := this._CfgGet(cfg, "vertex_eps", 0.01)
        max_steps := this._CfgGet(cfg, "max_steps", 10000)
        if (!IsNumber(max_steps) || max_steps <= 0)
            max_steps := 10000
        tie_tol := this._CfgGet(cfg, "tie_tol", 0.01)
        sharp_tol := this._CfgGet(cfg, "sharp_angle_tol_deg", this._CfgGet(cfg, "sharp_tol_deg", 5.0))
        keep_unknown := this._CfgGet(cfg, "keep_unknown_sharp", true)

        cl := this.BuildVertexClusters(all_edges, vertex_eps)
        tangents := Map()
        selected := Map()
        selected[seed_idx] := true

        seed_sv := cl.start_vids[seed_idx]
        seed_ev := cl.end_vids[seed_idx]
        if (seed_sv == seed_ev) {
            ; 种子边自身为闭合整圆
            return { ok: true, mode: "loop", seed_idx: seed_idx, matched_indices: [seed_idx], chain_a: [], chain_b: [], is_closed: true, stop_a: "closed", stop_b: "closed", count_a: 0, count_b: 0, unknown_count: 0, message: "Loop 闭合（共 1 条边）" }
        }

        seed_t := this._EdgeTangents(tangents, all_edges, seed_idx)

        a := this._WalkOneSide(seed_idx, seed_sv, seed_t.start_out, seed_ev, all_edges, cl, tangents, selected, face_geom_map, sharp_tol, keep_unknown, max_steps, tie_tol)
        chain_a := []
        chain_b := []
        stop_a := a.stop
        stop_b := ""
        is_closed := false
        unknown_count := a.unknown_count

        if (a.is_closed) {
            is_closed := true
            full := a.chain
            half := Ceil(full.Length / 2)
            i := 1
            while (i <= half) {
                chain_a.Push(full[i])
                i += 1
            }
            i := full.Length
            while (i > half) {
                chain_b.Push(full[i])
                i -= 1
            }
            stop_a := "closed"
            stop_b := "closed"
        } else {
            chain_a := a.chain
            b := this._WalkOneSide(seed_idx, seed_ev, seed_t.end_out, seed_sv, all_edges, cl, tangents, selected, face_geom_map, sharp_tol, keep_unknown, max_steps, tie_tol)
            unknown_count += b.unknown_count
            if (b.is_closed) {
                is_closed := true
                full := b.chain
                half := Ceil(full.Length / 2)
                i := 1
                while (i <= half) {
                    chain_b.Push(full[i])
                    i += 1
                }
                i := full.Length
                while (i > half) {
                    chain_a.Push(full[i])
                    i -= 1
                }
                stop_a := "closed"
                stop_b := "closed"
            } else {
                chain_b := b.chain
                stop_b := b.stop
            }
        }

        matched := []
        seen := Map()
        seen[seed_idx] := true
        matched.Push(seed_idx)
        for v in chain_a {
            i := Floor(v + 0.0)
            if (i >= 1 && !seen.Has(i)) {
                seen[i] := true
                matched.Push(i)
            }
        }
        for v in chain_b {
            i := Floor(v + 0.0)
            if (i >= 1 && !seen.Has(i)) {
                seen[i] := true
                matched.Push(i)
            }
        }

        if (is_closed) {
            message := Format("Loop 闭合（共 {} 条边）", matched.Length)
        } else {
            message := Format("A 侧{}，B 侧{}（共 {} 条边）", this._LoopStopText(stop_a), this._LoopStopText(stop_b), matched.Length)
        }

        return {
            ok: true,
            mode: "loop",
            seed_idx: seed_idx,
            matched_indices: matched,
            chain_a: chain_a,
            chain_b: chain_b,
            is_closed: is_closed,
            stop_a: stop_a,
            stop_b: stop_b,
            count_a: chain_a.Length,
            count_b: chain_b.Length,
            unknown_count: unknown_count,
            message: message
        }
    }

    /**
     * 从指定一侧沿顶点推进：每条边内夹角 > 90 且严格唯一胜出；
     * 胜出候选若为相切/边界/被排除边则立即停止在该边之前。
     * other_seed_vid 为种子边另一端 vid，其他端回到此处即判定闭合环。
     */
    static _WalkOneSide(seed_idx, start_vid, start_out, other_seed_vid, all_edges, cl, tangents, selected, face_geom_map, sharp_tol, keep_unknown, max_steps, tie_tol) {
        chain := []
        stop := "max_steps"
        unknown_count := 0
        is_closed := false

        at_vid := start_vid
        cur_out := start_out
        cur_idx := seed_idx
        steps := 0

        while (steps < max_steps) {
            steps += 1
            if (this.VecLen(cur_out) <= this._EPS) {
                stop := "dead_end"
                break
            }
            adj := cl.vid_to_edges.Has(at_vid) ? cl.vid_to_edges[at_vid] : []
            cand_list := []
            had_low_angle := false
            for eidx in adj {
                if (eidx == cur_idx || selected.Has(eidx))
                    continue
                if (eidx < 1 || eidx > all_edges.Length)
                    continue
                if (!this._HasValidEndpoints(all_edges[eidx]))
                    continue
                et := this._EdgeTangents(tangents, all_edges, eidx)
                cand_out := this._OutwardAtVertex(cl, eidx, at_vid, et)
                if (!IsObject(cand_out))
                    continue
                if (this.VecLen(cand_out) <= this._EPS)
                    continue
                ang := this.OutwardInteriorAngleDeg(cur_out, cand_out)
                if (ang <= 90.0) {
                    had_low_angle := true
                    continue
                }
                cand_list.Push({ idx: eidx, angle: ang })
            }
            if (cand_list.Length == 0) {
                stop := had_low_angle ? "right_angle" : "dead_end"
                break
            }
            this._SortCandsDesc(cand_list)
            if (cand_list.Length >= 2) {
                if ((cand_list[1].angle - cand_list[2].angle) <= tie_tol) {
                    stop := "ambiguous"
                    break
                }
            }
            win := Floor(cand_list[1].idx + 0.0)
            chk := this._IsExcludedNonSharpEdge(all_edges[win], face_geom_map, sharp_tol, keep_unknown)
            if (chk.is_unknown)
                unknown_count += 1
            if (chk.excluded) {
                ; 遇相切/边界/排除边立即停止在该边之前，不跳过它继续向后找
                stop := (chk.reason == "smooth") ? "tangent" : chk.reason
                break
            }
            chain.Push(win)
            selected[win] := true

            w_sv := cl.start_vids[win]
            w_ev := cl.end_vids[win]
            if (w_sv == w_ev) {
                ; 胜出边自身为闭合整圆
                is_closed := true
                stop := "closed"
                break
            }
            wt := this._EdgeTangents(tangents, all_edges, win)
            if (w_sv == at_vid) {
                next_vid := w_ev
                next_out := wt.end_out
            } else {
                next_vid := w_sv
                next_out := wt.start_out
            }
            if (next_vid == other_seed_vid) {
                ; 另一侧回到种子边另一端 -> 闭合成环
                is_closed := true
                stop := "closed"
                break
            }
            at_vid := next_vid
            cur_out := next_out
            cur_idx := win
        }

        return { chain: chain, stop: stop, unknown_count: unknown_count, is_closed: is_closed }
    }

    static _LoopStopText(stop) {
        st := String(stop)
        switch st {
            case "closed": return "闭合"
            case "tangent": return "遇相切边停止"
            case "smooth": return "遇相切边停止"
            case "border": return "遇边界边停止"
            case "unknown": return "遇未知锐度边停止"
            case "dead_end": return "到达端点停止"
            case "right_angle": return "遇直角停止"
            case "ambiguous": return "遇歧义停止"
            case "max_steps": return "达到步数上限停止"
            case "invalid_seed": return "端点无效"
            default: return "停止"
        }
    }

    /**
     * 按 count_a / count_b 从 loop_plan 截取去重匹配结果（夹紧到链长范围）。
     */
    static SliceLoopSelection(loop_plan, count_a, count_b) {
        chain_a := this._PropGet(loop_plan, "chain_a", [])
        chain_b := this._PropGet(loop_plan, "chain_b", [])
        if !(chain_a is Array)
            chain_a := []
        if !(chain_b is Array)
            chain_b := []
        max_a := chain_a.Length
        max_b := chain_b.Length

        ca_raw := IsNumber(count_a) ? count_a : 0
        cb_raw := IsNumber(count_b) ? count_b : 0
        ca := this.Clamp(Floor(ca_raw + 0.0), 0, max_a)
        cb := this.Clamp(Floor(cb_raw + 0.0), 0, max_b)

        matched := []
        seen := Map()
        seed_raw := this._PropGet(loop_plan, "seed_idx", 0)
        if (IsNumber(seed_raw)) {
            si := Floor(seed_raw + 0.0)
            if (si >= 1) {
                seen[si] := true
                matched.Push(si)
            }
        }
        i := 1
        while (i <= ca) {
            v := Floor(chain_a[i] + 0.0)
            if (v >= 1 && !seen.Has(v)) {
                seen[v] := true
                matched.Push(v)
            }
            i += 1
        }
        i := 1
        while (i <= cb) {
            v := Floor(chain_b[i] + 0.0)
            if (v >= 1 && !seen.Has(v)) {
                seen[v] := true
                matched.Push(v)
            }
            i += 1
        }

        return {
            ok: true,
            matched_indices: matched,
            count_a: ca,
            count_b: cb,
            max_a: max_a,
            max_b: max_b,
            can_dec_a: (ca > 0),
            can_inc_a: (ca < max_a),
            can_dec_b: (cb > 0),
            can_inc_b: (cb < max_b),
            is_closed: this._PropGet(loop_plan, "is_closed", false),
            stop_a: this._PropGet(loop_plan, "stop_a", ""),
            stop_b: this._PropGet(loop_plan, "stop_b", "")
        }
    }

    static _OutwardAtVertex(cl, eidx, vid, tangents) {
        if (cl.start_vids[eidx] == vid)
            return tangents.start_out
        if (cl.end_vids[eidx] == vid)
            return tangents.end_out
        return ""
    }

    static _EdgeTangents(cache, all_edges, idx) {
        if cache.Has(idx)
            return cache[idx]
        t := this.EstimateEndTangents(all_edges[idx])
        cache[idx] := t
        return t
    }

    static _SortCandsDesc(list) {
        n := list.Length
        if (n <= 1)
            return
        Loop n - 1 {
            pos := A_Index + 1
            key := list[pos]
            j := pos - 1
            while (j >= 1 && list[j].angle < key.angle) {
                list[j + 1] := list[j]
                j -= 1
            }
            list[j + 1] := key
        }
    }

    ; =========================================================================
    ; Ring 模式（队列跨未访问 face_key，同环内唯一平行边）
    ; =========================================================================

    static _MatchRing(seed_edge, all_edges, cfg, face_geom_map := "") {
        if (!IsObject(all_edges) || all_edges.Length == 0)
            return { ok: false, mode: "ring", matched_indices: [], unknown_count: 0, message: "边集合为空", stop_reason: "empty_edges" }
        seed_idx := this._EdgeIndex(seed_edge, all_edges)
        if (seed_idx <= 0)
            return { ok: false, mode: "ring", matched_indices: [], unknown_count: 0, message: "种子边不在候选边集合中", stop_reason: "not_found" }

        if (!this._PropGet(seed_edge, "is_line", false))
            return { ok: true, mode: "ring", matched_indices: [seed_idx], unknown_count: 0, message: "Ring 仅支持直线边", stop_reason: "not_line" }
        if (!this._HasValidEndpoints(seed_edge))
            return { ok: true, mode: "ring", matched_indices: [seed_idx], unknown_count: 0, message: "种子边端点无效，无法串接 Ring", stop_reason: "invalid_seed" }

        ring_tol := this._CfgGet(cfg, "ring_dir_tol_deg", 1.0)
        vertex_eps := this._CfgGet(cfg, "vertex_eps", 0.01)
        max_faces := this._CfgGet(cfg, "max_faces", 10000)
        if (!IsNumber(max_faces) || max_faces <= 0)
            max_faces := 10000
        sharp_tol := this._CfgGet(cfg, "sharp_angle_tol_deg", this._CfgGet(cfg, "sharp_tol_deg", 5.0))
        keep_unknown := this._CfgGet(cfg, "keep_unknown_sharp", true)

        extras := []
        unknown_count := 0
        stop_reason := ""
        message := ""
        saw_excluded := false

        ; face_key -> all_edges 索引数组
        face_edges_map := Map()
        n := all_edges.Length
        Loop n {
            idx := A_Index
            e := all_edges[idx]
            if !IsObject(e)
                continue
            fks := this._EnsureFaceKeys(e)
            for fk in fks {
                if (fk == "")
                    continue
                if !face_edges_map.Has(fk)
                    face_edges_map[fk] := []
                lst := face_edges_map[fk]
                if (lst.Length == 0 || lst[lst.Length] != idx)
                    lst.Push(idx)
            }
        }

        selected := Map()
        selected[seed_idx] := true
        visited_faces := Map()
        queue := []
        seed_dir := this._EdgeDir(seed_edge)
        for fk in this._EnsureFaceKeys(seed_edge) {
            if (fk != "")
                queue.Push({ cur_idx: seed_idx, dir: seed_dir, face_key: fk })
        }

        head := 1
        processed := 0
        while (head <= queue.Length && processed < max_faces) {
            processed += 1
            item := queue[head]
            head += 1
            fk := item.face_key
            if (visited_faces.Has(fk))
                continue
            visited_faces[fk] := true
            if !face_edges_map.Has(fk)
                continue

            eidx_list := face_edges_map[fk]
            face_edges := []
            seed_pos := 0
            all_have_idx := true
            for pos_in_list, aidx in eidx_list {
                e := all_edges[aidx]
                face_edges.Push(e)
                if (aidx == item.cur_idx)
                    seed_pos := pos_in_list
                if (!IsObject(e) || !this._PropHas(e, "index") || !IsNumber(this._PropGet(e, "index", "")))
                    all_have_idx := false
            }
            if (seed_pos == 0)
                continue

            loop_list := []
            if (all_have_idx)
                loop_list := this.FindFaceLoopEdges(face_edges, item.cur_idx, vertex_eps)
            else
                loop_list := this.FindFaceLoopEdges(face_edges, seed_pos, vertex_eps)

            cands := []
            saw_excluded := false
            for lv in loop_list {
                if (all_have_idx) {
                    eidx := Floor(lv + 0.0)
                } else {
                    pos := Floor(lv + 0.0)
                    if (pos < 1 || pos > eidx_list.Length)
                        continue
                    eidx := eidx_list[pos]
                }
                if (eidx < 1 || eidx > all_edges.Length)
                    continue
                if (eidx == item.cur_idx || selected.Has(eidx))
                    continue
                e := all_edges[eidx]
                if (!IsObject(e) || !this._PropGet(e, "is_line", false))
                    continue
                if (!this._HasValidEndpoints(e))
                    continue
                if (this.AngleDegBetweenDirs(item.dir, this._EdgeDir(e), true) <= ring_tol) {
                    chk := this._IsExcludedNonSharpEdge(e, face_geom_map, sharp_tol, keep_unknown)
                    if (chk.is_unknown)
                        unknown_count += 1
                    if (chk.excluded) {
                        saw_excluded := true
                        continue
                    }
                    cands.Push({ idx: eidx, edge: e })
                }
            }
            ; 0 / >=2（歧义）即停，不做跳过或猜测
            if (cands.Length == 0) {
                if (saw_excluded) {
                    stop_reason := "tangent_or_border"
                    message := "对面平行边为相切/边界边，已停止"
                } else {
                    stop_reason := "no_candidate"
                    message := "未找到对面平行边，已停止"
                }
                break
            }
            if (cands.Length >= 2) {
                stop_reason := "ambiguous"
                message := "检测到歧义（同面多条平行锐边），已停止"
                break
            }

            win := cands[1]
            win_idx := Floor(win.idx + 0.0)
            extras.Push(win_idx)
            selected[win_idx] := true

            win_dir := this._EdgeDir(win.edge)
            for wfk in this._EnsureFaceKeys(win.edge) {
                if (wfk != "" && wfk != fk)
                    queue.Push({ cur_idx: win_idx, dir: win_dir, face_key: wfk })
            }
        }

        if (stop_reason == "") {
            if (head <= queue.Length && processed >= max_faces) {
                stop_reason := "max_faces"
                message := Format("达到最大面数上限，Ring 已停止（共 {} 条边）", extras.Length + 1)
            } else {
                stop_reason := "completed"
                message := Format("Ring 匹配完成（共 {} 条边）", extras.Length + 1)
            }
        }

        matched := [seed_idx]
        seen := Map()
        seen[seed_idx] := true
        for v in extras {
            i := Floor(v + 0.0)
            if (i >= 1 && !seen.Has(i)) {
                seen[i] := true
                matched.Push(i)
            }
        }
        return { ok: true, mode: "ring", matched_indices: matched, unknown_count: unknown_count, message: message, stop_reason: stop_reason }
    }

    ; =========================================================================
    ; 内部工具
    ; =========================================================================

    static _ToVec3(v) {
        if !IsObject(v)
            return 0
        if (v is Array) {
            if (v.Length < 3)
                return 0
            return [v[1] + 0.0, v[2] + 0.0, v[3] + 0.0]
        }
        if v.HasOwnProp("x") && v.HasOwnProp("y") && v.HasOwnProp("z")
            return [v.x + 0.0, v.y + 0.0, v.z + 0.0]
        return 0
    }

    static _PropGet(obj, key, default := "") {
        if !IsObject(obj)
            return default
        if (obj is Map) {
            if obj.Has(key)
                return obj[key]
            return default
        }
        if obj.HasOwnProp(key)
            return obj.%key%
        return default
    }

    static _PropHas(obj, key) {
        if !IsObject(obj)
            return false
        if (obj is Map)
            return obj.Has(key)
        return obj.HasOwnProp(key)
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

    static _FaceGeomGet(face_geom_map, key) {
        if !IsObject(face_geom_map)
            return ""
        if (face_geom_map is Map) {
            if face_geom_map.Has(key)
                return face_geom_map[key]
            return ""
        }
        if face_geom_map.HasOwnProp(key)
            return face_geom_map.%key%
        return ""
    }

    static _EnsureFaceKeys(edge_rec) {
        if !IsObject(edge_rec)
            return []
        keys := this._PropGet(edge_rec, "face_keys", "")
        if ((keys is Array) && keys.Length > 0)
            return keys
        parsed_obj := this._PropGet(edge_rec, "parsed", "")
        if IsObject(parsed_obj) {
            pkeys := this._PropGet(parsed_obj, "face_keys", "")
            if ((pkeys is Array) && pkeys.Length > 0)
                return pkeys
        }
        dn := String(this._PropGet(edge_rec, "display_name", ""))
        if (dn == "")
            dn := String(this._PropGet(edge_rec, "name", ""))
        if (dn == "")
            return []
        parsed := this.ParseBRepDisplayName(dn)
        return parsed.face_keys
    }

    static _EdgeIndex(edge_rec, all_edges) {
        if !IsObject(edge_rec)
            return 0
        n := IsObject(all_edges) ? all_edges.Length : 0
        if (n > 0) {
            ; 1. 对象指针精确匹配
            Loop n {
                e := all_edges[A_Index]
                if (IsObject(e) && ObjPtr(e) == ObjPtr(edge_rec))
                    return A_Index
            }
            ; 2. DisplayName 匹配（避免不同调用方对象各自携带 index=1 误撞 all_edges[1]）
            seed_dn := String(this._PropGet(edge_rec, "display_name", ""))
            if (seed_dn != "") {
                Loop n {
                    e := all_edges[A_Index]
                    if (IsObject(e) && String(this._PropGet(e, "display_name", "")) == seed_dn)
                        return A_Index
                }
            }
            ; 3. 几何签名兜底（start/end 或反向匹配 + 长度相容）
            sp0 := this._ToVec3(this._PropGet(edge_rec, "start", ""))
            sp2 := this._ToVec3(this._PropGet(edge_rec, "end", ""))
            slen := this._EdgeLen(edge_rec)
            if (sp0 && sp2) {
                Loop n {
                    e := all_edges[A_Index]
                    if !IsObject(e)
                        continue
                    ep0 := this._ToVec3(this._PropGet(e, "start", ""))
                    ep2 := this._ToVec3(this._PropGet(e, "end", ""))
                    if (!ep0 || !ep2)
                        continue
                    if (Abs(this._EdgeLen(e) - slen) > 0.05)
                        continue
                    same_dir := (this.DistSq(sp0, ep0) <= 1e-4 && this.DistSq(sp2, ep2) <= 1e-4)
                    rev_dir := (this.DistSq(sp0, ep2) <= 1e-4 && this.DistSq(sp2, ep0) <= 1e-4)
                    if (same_dir || rev_dir)
                        return A_Index
                }
            }
        }
        idx := this._PropHas(edge_rec, "index") ? this._PropGet(edge_rec, "index", "") : this._PropGet(edge_rec, "idx", "")
        if IsNumber(idx) {
            i := Floor(idx + 0.0)
            if (i >= 1 && (n == 0 || i <= n))
                return i
        }
        return 0
    }

    static _EdgeDir(edge_rec) {
        if !IsObject(edge_rec)
            return [0.0, 0.0, 0.0]
        dir := this._ToVec3(this._PropGet(edge_rec, "dir", ""))
        if (dir) {
            u := this.VecNormalize(dir)
            if (this.VecLen(u) > this._EPS)
                return u
        }
        p0 := this._ToVec3(this._PropGet(edge_rec, "start", ""))
        p2 := this._ToVec3(this._PropGet(edge_rec, "end", ""))
        if (p0 && p2) {
            u := this.VecNormalize(this.VecSub(p2, p0))
            if (this.VecLen(u) > this._EPS)
                return u
        }
        ax := this._ToVec3(this._PropGet(edge_rec, "axis", ""))
        if (ax)
            return this.VecNormalize(ax)
        return [0.0, 0.0, 0.0]
    }

    static _EdgeLen(edge_rec) {
        if !IsObject(edge_rec)
            return 0.0
        v := this._PropHas(edge_rec, "length") ? this._PropGet(edge_rec, "length", "") : this._PropGet(edge_rec, "len", "")
        if IsNumber(v)
            return v + 0.0
        p0 := this._ToVec3(this._PropGet(edge_rec, "start", ""))
        p2 := this._ToVec3(this._PropGet(edge_rec, "end", ""))
        if (p0 && p2)
            return this.Dist(p0, p2)
        return 0.0
    }

    static _EdgeAxis(edge_rec) {
        if !IsObject(edge_rec)
            return [0.0, 0.0, 0.0]
        ax := this._ToVec3(this._PropGet(edge_rec, "axis", ""))
        if (!ax)
            return [0.0, 0.0, 0.0]
        return this.VecNormalize(ax)
    }
}
