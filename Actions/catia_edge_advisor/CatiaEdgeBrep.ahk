#Requires AutoHotkey v2.0

/**
 * CatiaEdgeBrep.ahk
 * B-Rep 显示名解析 / Body 归属解析（CatiaEdgeService 拆分模块）
 */
class CatiaEdgeBrep {
    static _ReadDisplayName(item, val, ref) {
        candidates := [ref, val, item]
        ; 先遍历所有对象的 DisplayName（避免 SelectedElement.Name = 'CATIASelectedElementXXXX' 提前截断 B-Rep 名称）
        for obj in candidates {
            if !IsObject(obj)
                continue
            dn := ""
            try {
                dn := obj.DisplayName
            } catch Error as err {
                ; expected: COM property probe (DisplayName may be absent)
                dn := ""
            }
            if IsObject(dn) {
                try {
                    dn := dn.Value
                } catch Error as err {
                    ; expected: COM property probe (Value may be absent on wrapped object)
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
            } catch Error as err {
                ; expected: COM property probe (Name may be absent)
                nm := ""
            }
            if IsObject(nm) {
                try {
                    nm := nm.Value
                } catch Error as err {
                    ; expected: COM property probe (Value may be absent on wrapped object)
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
        } catch Error as err {
            ; expected: non-COM object / ComObjValue unsupported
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
        } catch Error as err {
            ; expected: COM property probe (Name may be absent)
            nm := ""
        }
        if IsObject(nm) {
            try {
                nm := nm.Value
            } catch Error as err {
                ; expected: COM property probe (Value may be absent on wrapped object)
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
        } catch Error as err {
            ; expected: COM property probe (TypeName may be absent)
            tn := ""
        }
        if IsObject(tn) {
            try {
                tn := tn.Value
            } catch Error as err {
                ; expected: COM property probe (Value may be absent on wrapped object)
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
        } catch Error as err {
            ; expected: COM property probe (Type may be absent)
            tn := ""
        }
        if IsObject(tn) {
            try {
                tn := tn.Value
            } catch Error as err {
                ; expected: COM property probe (Value may be absent on wrapped object)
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
            } catch Error as err {
                ; expected: collection property probe (Bodies/HybridBodies may be absent)
                coll := ""
            }
            if !IsObject(coll)
                continue
            cnt := 0
            try {
                cnt := Floor(coll.Count + 0.0)
            } catch Error as err {
                ; expected: COM property probe (Count may be absent)
                cnt := 0
            }
            if (cnt <= 0 || cnt > 4096)
                continue
            i := 1
            while (i <= cnt) {
                b := ""
                try {
                    b := coll.Item(i)
                } catch Error as err {
                    OutputDebug("[CatiaEdgeBrep] _CollectBodyObjects: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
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
        } catch Error as err {
            ; expected: collection property probe (Bodies may be absent)
            coll := ""
        }
        if !IsObject(coll)
            return out
        cnt := 0
        try {
            cnt := Floor(coll.Count + 0.0)
        } catch Error as err {
            ; expected: COM property probe (Count may be absent)
            cnt := 0
        }
        if (cnt <= 0 || cnt > 4096)
            return out
        i := 1
        while (i <= cnt) {
            b := ""
            try {
                b := coll.Item(i)
            } catch Error as err {
                OutputDebug("[CatiaEdgeBrep] _CollectSolidBodies: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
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
        ptr := CatiaEdgeBrep._ComPtr(obj)
        optr := 0
        try {
            optr := ObjPtr(obj)
        } catch Error as err {
            OutputDebug("[CatiaEdgeBrep] _MatchSolidBodyByObj: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
            optr := 0
        }
        for b in bodies {
            if !IsObject(b)
                continue
            bptr := CatiaEdgeBrep._ComPtr(b)
            if (ptr != 0 && bptr != 0 && ptr == bptr)
                return b
            if (optr != 0) {
                boptr := 0
                try {
                    boptr := ObjPtr(b)
                } catch Error as err {
                    OutputDebug("[CatiaEdgeBrep] _MatchSolidBodyByObj: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
                    boptr := 0
                }
                if (boptr != 0 && boptr == optr)
                    return b
            }
        }
        cn := CatiaEdgeBrep._ObjName(obj)
        if (cn != "") {
            lcn := StrLower(cn)
            for b in bodies {
                bn := CatiaEdgeBrep._ObjName(b)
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
        } catch Error as err {
            ; expected: COM property probe (InBooleanOperation may be absent)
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
        part_ptr := CatiaEdgeBrep._ComPtr(part)
        part_optr := 0
        try {
            part_optr := ObjPtr(part)
        } catch Error as err {
            OutputDebug("[CatiaEdgeBrep] _ClimbToTopLevelBody: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
            part_optr := 0
        }
        seen := Map()
        cur := start_obj
        best_body := ""
        depth := 0
        while (IsObject(cur) && depth < 24) {
            depth += 1
            ptr := CatiaEdgeBrep._ComPtr(cur)
            oid := 0
            try {
                oid := ObjPtr(cur)
            } catch Error as err {
                OutputDebug("[CatiaEdgeBrep] _ClimbToTopLevelBody: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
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
            tn := CatiaEdgeBrep._ObjTypeName(cur)
            if (tn != "" && RegExMatch(tn, "i)^(Part|PartDocument|Application)$") > 0)
                break

            matched_b := CatiaEdgeBrep._MatchSolidBodyByObj(cur, bodies)
            is_body := IsObject(matched_b) || (tn != "" && StrLower(Trim(tn)) == "body")
            if (is_body) {
                node := IsObject(matched_b) ? matched_b : cur
                in_bool := CatiaEdgeBrep._ObjInBooleanOperation(node)
                if (!in_bool && node != cur)
                    in_bool := CatiaEdgeBrep._ObjInBooleanOperation(cur)
                best_body := node
                if (!in_bool && IsObject(matched_b)) {
                    nm := CatiaEdgeBrep._ObjName(matched_b)
                    if (nm == "")
                        nm := CatiaEdgeBrep._ObjName(cur)
                    return { obj: matched_b, name: nm }
                }
            }
            nxt := ""
            try {
                nxt := cur.Parent
            } catch Error as err {
                ; expected: COM property probe (Parent may be absent at chain end)
                nxt := ""
            }
            if !IsObject(nxt)
                break
            cur := nxt
        }
        if IsObject(best_body)
            return { obj: best_body, name: CatiaEdgeBrep._ObjName(best_body) }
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
                d := CatiaEdgeBrep._ReadDisplayName("", val, ref)
            } catch Error as err {
                OutputDebug("[CatiaEdgeBrep] _ResolveOwningSolidBody: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
                d := ""
            }
        }
        cand := EdgeGeometry.ExtractBRepFeatureCandidates(d)
        bodies := CatiaEdgeBrep._CollectSolidBodies(part)

        ; Priority 1: 外层 <Feat>_ResultOUT
        if (cand.result_feat != "") {
            feat := ""
            try {
                feat := part.FindObjectByName(cand.result_feat)
            } catch Error as err {
                ; expected: FindObjectByName probe (feature may not exist)
                feat := ""
            }
            if IsObject(feat) {
                top := ""
                try {
                    top := CatiaEdgeBrep._ClimbToTopLevelBody(part, feat, bodies)
                } catch Error as err {
                    OutputDebug("[CatiaEdgeBrep] _ResolveOwningSolidBody: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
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
            } catch Error as err {
                ; expected: FindObjectByName probe (feature may not exist)
                feat := ""
            }
            if IsObject(feat) {
                top := ""
                try {
                    top := CatiaEdgeBrep._ClimbToTopLevelBody(part, feat, bodies)
                } catch Error as err {
                    OutputDebug("[CatiaEdgeBrep] _ResolveOwningSolidBody: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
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
                top := CatiaEdgeBrep._ClimbToTopLevelBody(part, start, bodies)
            } catch Error as err {
                OutputDebug("[CatiaEdgeBrep] _ResolveOwningSolidBody: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
                top := ""
            }
            if IsObject(top) && top.name != ""
                return { obj: top.obj, name: top.name, result_tag: cand.result_tag, result_feat_obj: "", source: "com_parent" }
        }

        ; Priority 4: 仅严格单实体回退
        if (bodies.Length == 1) {
            return {
                obj: bodies[1],
                name: CatiaEdgeBrep._ObjName(bodies[1]),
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
            } catch Error as err {
                ; expected: collection property probe (Bodies/HybridBodies may be absent)
                coll := ""
            }
            if !IsObject(coll)
                continue
            try {
                b := coll.Item(k)
                if IsObject(b)
                    return b
            } catch Error as err {
                ; expected: collection name lookup (item may not exist)
            }
            cnt := 0
            try {
                cnt := Floor(coll.Count + 0.0)
            } catch Error as err {
                ; expected: COM property probe (Count may be absent)
                cnt := 0
            }
            if (cnt > 0 && cnt <= 4096) {
                i := 1
                while (i <= cnt) {
                    b := ""
                    try {
                        b := coll.Item(i)
                    } catch Error as err {
                        OutputDebug("[CatiaEdgeBrep] _FindBodyObjByKey: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
                        b := ""
                    }
                    if IsObject(b) {
                        bn := CatiaEdgeBrep._ObjName(b)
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
        bodies := CatiaEdgeBrep._CollectBodyObjects(part)
        part_ptr := CatiaEdgeBrep._ComPtr(part)
        for start in starts {
            cur := start
            seen := Map()
            depth := 0
            while IsObject(cur) && depth < 16 {
                depth += 1
                ptr := CatiaEdgeBrep._ComPtr(cur)
                id := ptr
                if (id == 0) {
                    try {
                        id := ObjPtr(cur)
                    } catch Error as err {
                        OutputDebug("[CatiaEdgeBrep] _FindOwningBodyObj: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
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
                tn := CatiaEdgeBrep._ObjTypeName(cur)
                if (tn != "" && RegExMatch(tn, "i)^(Part|PartDocument|Application)$") > 0)
                    break
                cn := CatiaEdgeBrep._ObjName(cur)

                ; 1) COM 指针匹配已知 Body
                matched := ""
                for b in bodies {
                    bptr := CatiaEdgeBrep._ComPtr(b)
                    if (ptr != 0 && bptr != 0 && ptr == bptr) {
                        matched := b
                        break
                    }
                }
                ; 2) 名称匹配 part.Bodies / part.HybridBodies
                if (!IsObject(matched) && cn != "") {
                    for b in bodies {
                        bn := CatiaEdgeBrep._ObjName(b)
                        if (bn != "" && (bn == cn || StrLower(bn) == StrLower(cn))) {
                            matched := b
                            break
                        }
                    }
                }
                if IsObject(matched) {
                    bn := CatiaEdgeBrep._ObjName(matched)
                    if (bn == "")
                        bn := cn
                    if (bn != "")
                        return { obj: matched, name: bn }
                }
                if CatiaEdgeBrep._IsBodyTypeName(tn) {
                    if (cn != "")
                        return { obj: cur, name: cn }
                }
                nxt := ""
                try {
                    nxt := cur.Parent
                } catch Error as err {
                    ; expected: COM property probe (Parent may be absent at chain end)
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
        bodies := CatiaEdgeBrep._CollectBodyObjects(part)
        for b in bodies {
            bn := CatiaEdgeBrep._ObjName(b)
            if (bn != "" && CatiaEdgeBrep._DnHasToken(d, bn))
                return bn
        }
        if RegExMatch(d, "i)(?:^|[\\/])((?:HybridBody|OrderedGeometricalSet|Body)(?:\.?\d+)?)(?=[\\/]|$)", &m) {
            tok := Trim(String(m[1]))
            if (tok == "")
                return ""
            if (bodies.Length > 0) {
                lk := StrLower(tok)
                for b in bodies {
                    bn := CatiaEdgeBrep._ObjName(b)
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
            own := CatiaEdgeBrep._ResolveOwningSolidBody(part, val, ref, dn)
        } catch Error as err {
            OutputDebug("[CatiaEdgeBrep] _ExtractBodyKey: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
            own := ""
        }
        if IsObject(own) && own.name != ""
            return own.name
        return ""
    }
}
