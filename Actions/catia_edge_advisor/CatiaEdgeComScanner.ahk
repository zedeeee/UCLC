#Requires AutoHotkey v2.0

/**
 * CatiaEdgeComScanner.ahk
 * COM 通道 / Selection 工具 / 边面测量（CatiaEdgeService 拆分模块）
 */
class CatiaEdgeComScanner {
    static _SearchSelection(sel, queries, cfg := "") {
        if !IsObject(sel)
            return false
        for q in queries {
            try {
                sel.Clear()
                sel.Search(q)
            } catch Error as err {
                ; expected: query not supported by current selection
                continue
            }
            cnt := 0
            try {
                cnt := Floor(sel.Count + 0.0)
            } catch Error as err {
                ; expected: selection Count unavailable
                cnt := 0
            }
            if (cnt > 0)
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
        } catch Error as err {
            OutputDebug("[CatiaEdgeComScanner] _GetApp: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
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
        } catch Error as err {
            OutputDebug("[CatiaEdgeComScanner] _GetActiveDoc: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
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
        } catch Error as err {
            ; expected: document has no Part (non-part document)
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
        } catch Error as err {
            ; expected: SPAWorkbench unavailable in current workbench context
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
        } catch Error as err {
            ; expected: document exposes no Selection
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
            } catch Error as err {
                ; expected: reference is not measurable (unsupported interface)
                meas := ""
            }
        }
        if (!IsObject(meas) && IsObject(val)) {
            try {
                meas := spa.GetMeasurable(val)
            } catch Error as err {
                ; expected: value is not measurable (unsupported interface)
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
        } catch Error as err {
            OutputDebug("[CatiaEdgeComScanner] _CaptureSelectionRefs: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
            cnt := 0
        }
        Loop cnt {
            item := ""
            try {
                item := sel.Item(A_Index)
            } catch Error as err {
                OutputDebug("[CatiaEdgeComScanner] _CaptureSelectionRefs: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
                item := ""
            }
            if !IsObject(item)
                continue
            ref := ""
            try {
                ref := item.Reference
            } catch Error as err {
                ; expected: selection item may expose Value instead of Reference
                OutputDebug("[CatiaEdgeComScanner] _CaptureSelectionRefs: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
                ref := ""
            }
            if (!IsObject(ref)) {
                val := ""
                try {
                    val := item.Value
                } catch Error as err {
                    ; expected: selection item may expose Reference only
                    OutputDebug("[CatiaEdgeComScanner] _CaptureSelectionRefs: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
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
                } catch Error as err {
                    OutputDebug("[CatiaEdgeComScanner] _ApplySelectionOnSel: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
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
                } catch Error as err {
                    OutputDebug("[CatiaEdgeComScanner] _ApplySelectionOnSel: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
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
                    } catch Error as err {
                        ; expected: COM reference has no HasOwnProp
                    }
                }
                if (!IsObject(obj)) {
                    if Trim(String(obj)) == ""
                        continue
                }
                try {
                    sel.Add(obj)
                    add_ok += 1
                } catch Error as err {
                    OutputDebug("[CatiaEdgeComScanner] _ApplySelectionOnSel: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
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
        } catch Error as err {
            OutputDebug("[CatiaEdgeComScanner] _RestoreSelection: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
        }
        CatiaEdgeComScanner._ApplySelectionOnSel(sel, backup_refs, true)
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
            body_key: (body_key != "") ? String(body_key) : CatiaEdgeBrep._ExtractBodyKey("", val, ref, dn),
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
        rec := CatiaEdgeComScanner._BasicEdgeRecord(ref, val, idx, dn, body_key)
        rec.body_key := (body_key != "") ? String(body_key) : CatiaEdgeBrep._ExtractBodyKey(part, val, ref, dn)
        rec.points_ok := false
        try {
            rec.type_name := String(Type(val))
        } catch Error as err {
            ; expected: COM value may not expose a type name
            OutputDebug("[CatiaEdgeComScanner] _MeasureEdgeRecord: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
            rec.type_name := ""
        }

        meas := CatiaEdgeComScanner._GetMeasurable(spa, ref, val)
        if !IsObject(meas)
            return rec

        rec.measured := true

        ; ---- 快路径：已知直线实体边（RectilinearTriDimFeatEdge） ----
        is_rect := (InStr(String(edge_type), "Rectilinear") > 0)
        if is_rect {
            rec.is_line := true
            pts := CatiaEdgeComScanner._MeasGetPointsOnCurve(meas)
            if (CatiaEdgeComScanner._PointsLookValid(pts)) {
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
                        rec.len := CatiaEdgeCache._Num(meas.Length)
                    } catch Error as err {
                        ; expected: Length unavailable on this measurable
                        OutputDebug("[CatiaEdgeComScanner] _MeasureEdgeRecord: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
                        rec.len := 0.0
                    }
                }
                dir_arr := CatiaEdgeComScanner._MeasGetDirection(meas, val)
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
        } catch Error as err {
            ; expected: GeometryName unavailable on this measurable
            OutputDebug("[CatiaEdgeComScanner] _MeasureEdgeRecord: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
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
        pts := CatiaEdgeComScanner._MeasGetPointsOnCurve(meas)
        if (CatiaEdgeComScanner._PointsLookValid(pts)) {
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
                        rec.len := CatiaEdgeCache._Num(meas.Length)
                    } catch Error as err {
                        ; expected: Length unavailable on this measurable
                        OutputDebug("[CatiaEdgeComScanner] _MeasureEdgeRecord: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
                        rec.len := 0.0
                    }
                }
                dir_arr := CatiaEdgeComScanner._MeasGetDirection(meas, val)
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
                rec.len := CatiaEdgeCache._Num(meas.Length)
            } catch Error as err {
                ; expected: Length unavailable on circular measurable
                OutputDebug("[CatiaEdgeComScanner] _MeasureEdgeRecord: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
                rec.len := 0.0
            }
            try {
                rec.r := CatiaEdgeCache._Num(meas.Radius)
            } catch Error as err {
                ; expected: Radius only exposed by circular measurable
                OutputDebug("[CatiaEdgeComScanner] _MeasureEdgeRecord: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
                rec.r := 0.0
            }
            axis_arr := CatiaEdgeComScanner._MeasGetAxis(meas)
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
                rec.len := CatiaEdgeCache._Num(meas.Length)
            } catch Error as err {
                ; expected: Length unavailable on curve measurable
                OutputDebug("[CatiaEdgeComScanner] _MeasureEdgeRecord: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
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
            arr := CatiaEdgeCache._SafeArrayToArr(sa, 0)
            if (arr.Length >= need)
                return arr
        } catch Error as err {
            ; expected: VT_BYREF|VT_ARRAY|VT_VARIANT invoke unsupported
            OutputDebug("[CatiaEdgeComScanner] _InvokeDoubleArray: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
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
            arr := CatiaEdgeCache._SafeArrayToArr(sa, 0)
            if (arr.Length >= need)
                return arr
        } catch Error as err {
            ; expected: VT_BYREF|VT_ARRAY|VT_R8 invoke unsupported
            OutputDebug("[CatiaEdgeComScanner] _InvokeDoubleArray: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
        }
        ; C) Fallback: no-arg SAFEARRAY return
        try {
            raw := obj.%method_name%()
            if IsObject(raw) {
                arr := CatiaEdgeCache._SafeArrayToArr(raw, 0)
                if (arr.Length >= need)
                    return arr
            }
        } catch Error as err {
            ; expected: no-arg SAFEARRAY return unsupported
            OutputDebug("[CatiaEdgeComScanner] _InvokeDoubleArray: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
        }
        ; D) Fallback: AHK Array out parameter
        try {
            buf := []
            Loop alloc_len
                buf.Push(0.0)
            res := obj.%method_name%(buf)
            arr := CatiaEdgeCache._SafeArrayToArr(IsObject(res) ? res : buf, 0)
            if (arr.Length >= need)
                return arr
        } catch Error as err {
            ; expected: AHK Array out-parameter invoke unsupported
            OutputDebug("[CatiaEdgeComScanner] _InvokeDoubleArray: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
        }
        return []
    }

    static _MeasGetPointsOnCurve(meas) {
        arr := CatiaEdgeComScanner._InvokeDoubleArray(meas, "GetPointsOnCurve", 9, 9)
        return CatiaEdgeComScanner._PointsLookValid(arr) ? arr : []
    }

    static _MeasGetDirection(meas, val) {
        if IsObject(val) {
            arr := CatiaEdgeComScanner._InvokeDoubleArray(val, "GetDirection", 3, 3)
            if (arr.Length >= 3)
                return arr
        }
        if IsObject(meas) {
            arr := CatiaEdgeComScanner._InvokeDoubleArray(meas, "GetDirection", 3, 3)
            if (arr.Length >= 3)
                return arr
        }
        return []
    }

    static _MeasGetAxis(meas) {
        arr := CatiaEdgeComScanner._InvokeDoubleArray(meas, "GetAxis", 6, 3)
        return (arr.Length >= 3) ? arr : []
    }

    static _MeasGetPointsOnAxis(meas) {
        arr := CatiaEdgeComScanner._InvokeDoubleArray(meas, "GetPointsOnAxis", 9, 6)
        return (arr.Length >= 6) ? arr : []
    }

    static _MeasGetCenter(meas) {
        arr := CatiaEdgeComScanner._InvokeDoubleArray(meas, "GetCenter", 3, 3)
        return (arr.Length >= 3) ? arr : []
    }

    static _MeasGetPlane(meas) {
        arr := CatiaEdgeComScanner._InvokeDoubleArray(meas, "GetPlane", 9, 3)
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
        plan_arr := CatiaEdgeComScanner._MeasGetPlane(meas)
        if (plan_arr.Length < 3)
            plan_arr := CatiaEdgeComScanner._InvokeDoubleArray(meas, "GetPlane", 9, 9)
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
            axis_arr := CatiaEdgeComScanner._InvokeDoubleArray(meas, "GetAxis", 3, 3)
            if (axis_arr.Length < 3)
                axis_arr := CatiaEdgeComScanner._InvokeDoubleArray(meas, "GetAxis", 6, 3)
        } else {
            axis_arr := CatiaEdgeComScanner._MeasGetAxis(meas)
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
            pts_axis := CatiaEdgeComScanner._InvokeDoubleArray(meas, "GetPointsOnAxis", 9, 3)
            if (pts_axis.Length < 3)
                pts_axis := CatiaEdgeComScanner._InvokeDoubleArray(meas, "GetPointsOnAxis", 6, 3)
        } else {
            pts_axis := CatiaEdgeComScanner._MeasGetPointsOnAxis(meas)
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
        center_arr := CatiaEdgeComScanner._MeasGetCenter(meas)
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
                } catch Error as err {
                    ; expected: standard Measurable exposes no cone angle property
                    OutputDebug("[CatiaEdgeComScanner] _MeasureFaceGeom: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
                }
            }
        }

        return geom
    }
}
