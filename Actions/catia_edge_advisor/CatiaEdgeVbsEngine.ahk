#Requires AutoHotkey v2.0

/**
 * CatiaEdgeVbsEngine.ahk
 * In-process SystemService.Evaluate 批量引擎 / VBS 编解码（CatiaEdgeService 拆分模块）
 */
class CatiaEdgeVbsEngine {
    static _vbs_cache := Map()
    static last_vbs_status := ""
    static last_vbs_error := ""

    static _IsBrepRefDescriptor(obj) {
        if !IsObject(obj)
            return false
        try {
            if obj.HasOwnProp("__uclc_brep_ref") && obj.__uclc_brep_ref
                return true
        } catch Error as err {
            ; expected: property probe on non-descriptor object
        }
        return false
    }

    static _LoadVbs(name, include_common := false) {
        cache_key := name . "|" . (include_common ? 1 : 0)
        if CatiaEdgeVbsEngine._vbs_cache.Has(cache_key)
            return CatiaEdgeVbsEngine._vbs_cache[cache_key]
        dirs := []
        if A_IsCompiled {
            dirs.Push(A_ScriptDir . "\Actions\catia_edge_advisor\vbs")
            try {
                SplitPath(A_LineFile, , &svc_dir)
                dirs.Push(svc_dir . "\vbs")
            }
        } else {
            try {
                SplitPath(A_LineFile, , &svc_dir)
                dirs.Push(svc_dir . "\vbs")
            }
            dirs.Push(A_ScriptDir . "\Actions\catia_edge_advisor\vbs")
        }
        files := [name]
        if (include_common)
            files.InsertAt(1, "common.vbs")
        contents := []
        for fname in files {
            content := ""
            load_err := ""
            for d in dirs {
                p := d . "\" . fname
                if !FileExist(p)
                    continue
                try {
                    content := FileRead(p, "UTF-8")
                } catch Error as err {
                    load_err := fname . ": " . err.Message
                    content := ""
                }
                if (content != "")
                    break
            }
            if (content == "") {
                CatiaEdgeVbsEngine.last_vbs_status := "load_error"
                CatiaEdgeVbsEngine.last_vbs_error := (load_err != "") ? load_err : "missing file: " . fname
                OutputDebug("[CatiaEdgeVbsEngine] _LoadVbs: " . CatiaEdgeVbsEngine.last_vbs_error)
                CatiaEdgeVbsEngine._vbs_cache[cache_key] := ""
                return ""
            }
            contents.Push(content)
        }
        result := ""
        for i, content in contents {
            if (i > 1)
                result .= "`r`n`r`n"
            result .= content
        }
        CatiaEdgeVbsEngine._vbs_cache[cache_key] := result
        return result
    }

    static _EvalVbs(app, vbs, args) {
        if !IsObject(app) {
            CatiaEdgeVbsEngine.last_vbs_status := "bad_app"
            CatiaEdgeVbsEngine.last_vbs_error := "app is not an object"
            return ""
        }
        res := ""
        try {
            res := app.SystemService.Evaluate(vbs, 1, "CATMain", args)
        } catch Error as err {
            CatiaEdgeVbsEngine.last_vbs_status := "eval_error"
            CatiaEdgeVbsEngine.last_vbs_error := err.Message . (err.Extra != "" ? " | " . err.Extra : "")
            OutputDebug("[CatiaEdgeVbsEngine] _EvalVbs: " . CatiaEdgeVbsEngine.last_vbs_error)
            return ""
        }
        if IsObject(res) {
            rv := ""
            try {
                rv := String(res.Value)
            } catch Error as err {
                try {
                    rv := String(res)
                } catch Error as err2 {
                    CatiaEdgeVbsEngine.last_vbs_status := "eval_error"
                    CatiaEdgeVbsEngine.last_vbs_error := err2.Message . (err2.Extra != "" ? " | " . err2.Extra : "")
                    OutputDebug("[CatiaEdgeVbsEngine] _EvalVbs: " . CatiaEdgeVbsEngine.last_vbs_error)
                    return ""
                }
            }
            CatiaEdgeVbsEngine.last_vbs_status := (rv == "" ? "empty_result" : "ok")
            CatiaEdgeVbsEngine.last_vbs_error := ""
            return rv
        }
        rv := String(res)
        CatiaEdgeVbsEngine.last_vbs_status := (rv == "" ? "empty_result" : "ok")
        CatiaEdgeVbsEngine.last_vbs_error := ""
        return rv
    }

    static _ParseCsvDoubles(s) {
        out := []
        t := Trim(String(s))
        if (t == "")
            return out
        parts := StrSplit(t, ",")
        for p in parts
            out.Push(CatiaEdgeCache._Num(Trim(p)))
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
        queries_joined := CatiaEdgeVbsEngine._JoinTab(queries)
        if (queries_joined == "")
            return ""
        vbs := CatiaEdgeVbsEngine._LoadVbs("scan_edges.vbs", true)
        if (vbs == "")
            return ""
        args := ""
        try {
            args := ComObjArray(12, 5)
            args[0] := bn
            args[1] := String(seed_result_tag)
            args[2] := Integer(Round(CatiaEdgeCache._Num(max_edges)))
            args[3] := Integer(Round(CatiaEdgeCache._Num(max_ms)))
            args[4] := queries_joined
        } catch Error as err {
            ; expected: COM array allocation/assignment probe
            return ""
        }
        res_str := CatiaEdgeVbsEngine._EvalVbs(app, vbs, args)
        if (Trim(res_str) == "")
            return ""
        return CatiaEdgeVbsEngine._ParseInProcessEdgePayload(res_str, bn)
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
                out.raw_cnt := Integer(CatiaEdgeCache._Num(hparts[3]))
            return out
        }
        if (status == "FUSED") {
            if (hparts.Length >= 2)
                out.used_q := String(hparts[2])
            if (hparts.Length >= 3)
                out.raw_cnt := Integer(CatiaEdgeCache._Num(hparts[3]))
            if (hparts.Length >= 4)
                out.solid_cnt := Integer(CatiaEdgeCache._Num(hparts[4]))
            return out
        }
        if (status == "TIMEOUT") {
            if (hparts.Length >= 2)
                out.used_q := String(hparts[2])
            if (hparts.Length >= 3)
                out.measured_cnt := Integer(CatiaEdgeCache._Num(hparts[3]))
            if (hparts.Length >= 4)
                out.solid_cnt := Integer(CatiaEdgeCache._Num(hparts[4]))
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
            out.raw_cnt := Integer(CatiaEdgeCache._Num(hparts[3]))
        if (hparts.Length >= 4)
            out.solid_cnt := Integer(CatiaEdgeCache._Num(hparts[4]))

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
            rec := CatiaEdgeComScanner._BasicEdgeRecord(brep_ref, "", edges.Length + 1, dn, target_body_key)
            rec.measured := true
            rec.edge_type := tp
            rec.result_tag := item_cand.result_tag
            rec.faces := parsed.faces

            pts := CatiaEdgeVbsEngine._ParseCsvDoubles(pts_raw)
            points_ok := CatiaEdgeComScanner._PointsLookValid(pts)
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
                    extra := CatiaEdgeVbsEngine._ParseCsvDoubles(extra_raw)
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
                extra := CatiaEdgeVbsEngine._ParseCsvDoubles(extra_raw)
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
                extra := CatiaEdgeVbsEngine._ParseCsvDoubles(extra_raw)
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
        queries_joined := CatiaEdgeVbsEngine._JoinTab(queries)
        if (queries_joined == "")
            return ""
        keys_joined := CatiaEdgeVbsEngine._JoinTab(missing_keys)
        if (keys_joined == "")
            return ""
        if (!(face_geom_map is Map))
            face_geom_map := Map()
        vbs := CatiaEdgeVbsEngine._LoadVbs("ensure_faces.vbs", true)
        if (vbs == "")
            return ""
        args := ""
        try {
            args := ComObjArray(12, 5)
            args[0] := bn
            args[1] := keys_joined
            args[2] := Integer(Round(CatiaEdgeCache._Num(max_faces)))
            args[3] := Integer(Round(CatiaEdgeCache._Num(max_ms)))
            args[4] := queries_joined
        } catch Error as err {
            ; expected: COM array allocation/assignment probe
            return ""
        }
        res_str := CatiaEdgeVbsEngine._EvalVbs(app, vbs, args)
        if (Trim(res_str) == "")
            return ""
        return CatiaEdgeVbsEngine._ParseInProcessFacePayload(res_str, face_geom_map)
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
            vals := CatiaEdgeVbsEngine._ParseCsvDoubles(csv)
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
        queries_joined := CatiaEdgeVbsEngine._JoinTab(queries)
        if (queries_joined == "")
            return false
        wrapped := Chr(10)
        for dn in target_dns {
            s := String(dn)
            if (s != "")
                wrapped .= s . Chr(10)
        }
        vbs := CatiaEdgeVbsEngine._LoadVbs("apply_selection.vbs", false)
        if (vbs == "")
            return false
        args := ""
        try {
            args := ComObjArray(12, 4)
            args[0] := bn
            args[1] := wrapped
            args[2] := append ? 1 : 0
            args[3] := queries_joined
        } catch Error as err {
            ; expected: COM array allocation/assignment probe
            return false
        }
        res_str := CatiaEdgeVbsEngine._EvalVbs(app, vbs, args)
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
            hit_cnt := Integer(CatiaEdgeCache._Num(hparts[2]))
        return (hit_cnt > 0)
    }
}
