#Requires AutoHotkey v2.0
#SingleInstance Force

; Standalone COM probe: select all PARALLEL SHARP edges (excluding tangent edges).
; Zero dependency on HUD / ActionRegistry / cache / hooks.
; Output: stdout + %TEMP%\uclc_parallel_sharp_test.log

#Include ..\..\Lib\JSON.ahk
#Include ..\..\Lib\Bifrost\Bifrost.ahk
#Include ..\..\Lib\CATIA_Connector.ahk

DIR_TOL_DEG := 1.0
SHARP_TOL_DEG := 5.0
MAX_EDGES := 1200
MAX_FACES := 1200
LOG_PATH := A_Temp . "\uclc_parallel_sharp_test.log"

try FileDelete(LOG_PATH)
Log(Format("START dir_tol={} sharp_tol={}", DIR_TOL_DEG, SHARP_TOL_DEG))

; Load Bifrost target params from local config (no hardcoded values)
for cfgPath in [A_AppData . "\UCLC\config.json", A_ScriptDir . "\..\..\config.json", A_ScriptDir . "\..\..\data\config.json"] {
    if FileExist(cfgPath) {
        try {
            raw := JSON.parse(FileRead(cfgPath, "UTF-8"))
            if (IsObject(raw) && raw is Map && raw.Has("CATIAEngine")) {
                ec := raw["CATIAEngine"]
                if (IsObject(ec) && ec is Map) {
                    bmod := ec.Has("BifrostModule") ? Trim(String(ec["BifrostModule"])) : ""
                    bsym := ec.Has("BifrostSymbol") ? Trim(String(ec["BifrostSymbol"])) : ""
                    if (bmod != "" && bsym != "") {
                        CATIAConnector.configure(bmod, bsym)
                        break
                    }
                }
            }
        }
    }
}

; Pick the CNEXT instance with ActiveDocument & Selection.Count >= 1
doc := "", sel := ""
for hwnd in WinGetList("ahk_exe CNEXT.exe") {
    try {
        candApp := CATIAConnector.get_app_by_hwnd(hwnd, 1500, "com_bifrost")
        if !IsObject(candApp)
            continue
        candDoc := ""
        try candDoc := candApp.ActiveDocument
        if !IsObject(candDoc)
            continue
        candSel := candDoc.Selection
        if (candSel.Count >= 1) {
            doc := candDoc, sel := candSel
            break
        }
    }
}
if !IsObject(doc) {
    Log("FAIL No CATIA instance with ActiveDocument + selected edge found.")
    ExitApp(1)
}
Log("DOC=" . doc.Name . " sel_count=" . sel.Count)

spa := doc.GetWorkbench("SPAWorkbench")
seedItem := sel.Item(1)
seedVal := "", seedRef := ""
try seedVal := seedItem.Value
try seedRef := seedItem.Reference
if !IsObject(seedRef)
    seedRef := seedVal

seedDn := GetDisplayName(seedItem, seedVal, seedRef)
seedInfo := MeasureEdge(spa, seedRef, seedVal)
Log(Format("SEED geom={} len={:.4f} dir=[{:.4f},{:.4f},{:.4f}] dn='{}'",
    seedInfo.geom, seedInfo.len, seedInfo.dir[1], seedInfo.dir[2], seedInfo.dir[3], seedDn))
if !seedInfo.has_dir {
    Log("FAIL Seed edge has no direction.")
    ExitApp(1)
}

; 1) Search edges
edgeQueries := ["'拓扑'.'边线',all", "'Topology'.'Edge',all", "CATSearch.Topology.Edge,all"]
edgeCnt := 0
for q in edgeQueries {
    try {
        sel.Clear()
        sel.Search(q)
        edgeCnt := sel.Count
        Log(Format("EDGE_SEARCH '{}' -> count={}", q, edgeCnt))
        if (edgeCnt > 0)
            break
    } catch Error as e {
        Log(Format("EDGE_SEARCH '{}' ERR: {}", q, e.Message))
    }
}
if (edgeCnt <= 0 || edgeCnt > MAX_EDGES) {
    Log("FAIL edgeCnt=" . edgeCnt)
    ExitApp(1)
}

; 2) Filter parallel straight edges & collect needed face keys
parallelCands := []
needFaces := Map()
t0 := A_TickCount

Loop edgeCnt {
    idx := A_Index
    item := "", val := "", ref := ""
    try item := sel.Item(idx)
    if !IsObject(item)
        continue
    try val := item.Value
    try ref := item.Reference
    if !IsObject(ref)
        ref := val

    info := MeasureEdge(spa, ref, val)
    if (info.geom != 10 || !info.has_dir)
        continue
    ang := AngleDegUndirected(seedInfo.dir, info.dir)
    if (ang > DIR_TOL_DEG)
        continue

    dn := GetDisplayName(item, val, ref)
    fks := ExtractFaceKeys(dn)
    for fk in fks
        needFaces[fk] := true
    parallelCands.Push({
        idx: idx,
        obj: IsObject(ref) ? ref : val,
        dn: dn,
        len: info.len,
        mid: info.mid,
        has_mid: info.has_mid,
        fks: fks,
        is_border: (InStr(dn, "BorderREdge") > 0 || InStr(dn, "BEdge:") > 0)
    })
}
Log(Format("PARALLEL count={} need_faces={} ms={}", parallelCands.Length, needFaces.Count, A_TickCount - t0))

; 3) Search faces & measure ONLY needed face keys
faceQueries := ["'拓扑'.'面',all", "'Topology'.'Face',all", "CATSearch.Topology.Face,all"]
faceCnt := 0
for q in faceQueries {
    try {
        sel.Clear()
        sel.Search(q)
        faceCnt := sel.Count
        Log(Format("FACE_SEARCH '{}' -> count={}", q, faceCnt))
        if (faceCnt > 0)
            break
    } catch Error as e {
        Log(Format("FACE_SEARCH '{}' ERR: {}", q, e.Message))
    }
}

faceGeoms := Map()
if (faceCnt > 0 && faceCnt <= MAX_FACES) {
    Loop faceCnt {
        if (faceGeoms.Count >= needFaces.Count)
            break
        item := "", val := "", ref := ""
        try item := sel.Item(A_Index)
        if !IsObject(item)
            continue
        try val := item.Value
        try ref := item.Reference
        if !IsObject(ref)
            ref := val
        dn := GetDisplayName(item, val, ref)
        fk := ExtractSingleFaceKey(dn)
        if (fk == "" || !needFaces.Has(fk) || faceGeoms.Has(fk))
            continue
        meas := GetMeas(spa, ref, val)
        if !IsObject(meas)
            continue
        g := MeasureFace(meas)
        if (g.kind != "") {
            faceGeoms[fk] := g
            Log(Format("  FACE '{}' -> kind={} n=[{:.3f},{:.3f},{:.3f}] o=[{:.2f},{:.2f},{:.2f}] ax=[{:.3f},{:.3f},{:.3f}]",
                fk, g.kind, g.normal[1], g.normal[2], g.normal[3],
                g.origin[1], g.origin[2], g.origin[3],
                g.axis[1], g.axis[2], g.axis[3]))
        } else {
            gn := ""
            try gn := meas.GeometryName
            Log(Format("  FACE '{}' -> UNMEASURED geom={}", fk, gn))
        }
    }
}
Log(Format("FACES resolved={}/{}", faceGeoms.Count, needFaces.Count))

; 4) Classify each parallel edge: sharp vs tangent vs border/unknown
keepObjs := []
sharpCnt := 0, tangentCnt := 0, borderCnt := 0, unkCnt := 0
for ce in parallelCands {
    if (ce.is_border || ce.fks.Length < 2) {
        borderCnt += 1
        Log(Format("  DROP(border) idx={} len={:.2f} fks={}", ce.idx, ce.len, ce.fks.Length))
        continue
    }
    if (!ce.has_mid) {
        unkCnt += 1
        Log(Format("  DROP(no_mid) idx={} len={:.2f}", ce.idx, ce.len))
        continue
    }
    fk1 := ce.fks[1], fk2 := ce.fks[2]
    if (!faceGeoms.Has(fk1) || !faceGeoms.Has(fk2)) {
        unkCnt += 1
        Log(Format("  DROP(missing_face) idx={} len={:.2f} f1='{}'({}) f2='{}'({})",
            ce.idx, ce.len, fk1, faceGeoms.Has(fk1) ? "ok" : "miss", fk2, faceGeoms.Has(fk2) ? "ok" : "miss"))
        continue
    }
    n1 := EvalNormal(faceGeoms[fk1], ce.mid)
    n2 := EvalNormal(faceGeoms[fk2], ce.mid)
    if (!IsObject(n1) || !IsObject(n2)) {
        unkCnt += 1
        Log(Format("  DROP(no_normal) idx={} len={:.2f} f1={} f2={}", ce.idx, ce.len, faceGeoms[fk1].kind, faceGeoms[fk2].kind))
        continue
    }
    angN := AngleDegUndirected(n1, n2)
    if (angN >= SHARP_TOL_DEG) {
        sharpCnt += 1
        keepObjs.Push(ce.obj)
        Log(Format("  KEEP(sharp)  idx={} len={:.2f} angN={:.2f} {}x{}", ce.idx, ce.len, angN, faceGeoms[fk1].kind, faceGeoms[fk2].kind))
    } else {
        tangentCnt += 1
        Log(Format("  DROP(tang)   idx={} len={:.2f} angN={:.2f} {}x{}", ce.idx, ce.len, angN, faceGeoms[fk1].kind, faceGeoms[fk2].kind))
    }
}

; 5) Apply selection
sel.Clear()
addOk := 0, addFail := 0
for obj in keepObjs {
    try {
        sel.Add(obj)
        addOk += 1
    } catch Error as e {
        addFail += 1
    }
}
Log(Format("DONE sharp={} tangent={} border={} unk={} add_ok={} add_fail={} final_sel={}",
    sharpCnt, tangentCnt, borderCnt, unkCnt, addOk, addFail, sel.Count))
ExitApp(addOk > 0 ? 0 : 1)

; ---------------------------------------------------------------------------
; Helpers
; ---------------------------------------------------------------------------

Log(msg) {
    global LOG_PATH
    line := msg . "`n"
    try FileAppend(line, LOG_PATH, "UTF-8")
    try FileAppend(line, "*")
}

GetDisplayName(item, val, ref) {
    for o in [item, val, ref] {
        if !IsObject(o)
            continue
        try {
            dn := o.DisplayName
            if (!IsObject(dn) && Trim(String(dn)) != "")
                return String(dn)
        }
    }
    return ""
}

GetMeas(spa, ref, val) {
    meas := ""
    if IsObject(ref)
        try meas := spa.GetMeasurable(ref)
    if (!IsObject(meas) && IsObject(val))
        try meas := spa.GetMeasurable(val)
    return meas
}

ExtractFaceKeys(dn) {
    keys := []
    seen := Map()
    pos := 1
    while (p := InStr(dn, "Face:(", , pos)) {
        innerStart := p + 6
        depth := 1
        i := innerStart
        len := StrLen(dn)
        while (i <= len && depth > 0) {
            ch := SubStr(dn, i, 1)
            if (ch == "(")
                depth += 1
            else if (ch == ")")
                depth -= 1
            i += 1
        }
        frag := SubStr(dn, innerStart, i - innerStart - 1)
        ; Extract Brp:(...) key
        fk := ExtractSingleFaceKey(frag)
        if (fk != "" && !seen.Has(fk)) {
            seen[fk] := true
            keys.Push(fk)
        }
        pos := i
    }
    return keys
}

ExtractSingleFaceKey(txt) {
    p := InStr(txt, "Brp:(")
    if (!p)
        return ""
    innerStart := p + 5
    depth := 1
    i := innerStart
    len := StrLen(txt)
    while (i <= len && depth > 0) {
        ch := SubStr(txt, i, 1)
        if (ch == "(")
            depth += 1
        else if (ch == ")")
            depth -= 1
        i += 1
    }
    return RegExReplace(SubStr(txt, innerStart, i - innerStart - 1), "\s+", "")
}

MeasureEdge(spa, ref, val) {
    res := { geom: -1, len: 0.0, dir: [0.0, 0.0, 0.0], has_dir: false, mid: [0.0, 0.0, 0.0], has_mid: false }
    meas := GetMeas(spa, ref, val)
    if !IsObject(meas)
        return res
    try res.geom := Integer(meas.GeometryName)
    try res.len := meas.Length + 0.0

    ; Direction
    for o in [val, meas] {
        if !IsObject(o)
            continue
        arr := InvokeDoubleArray(o, "GetDirection", 3, 3)
        if (arr.Length >= 3) {
            u := VecNorm([arr[1], arr[2], arr[3]])
            if (VecLen(u) > 1.0e-12) {
                res.dir := u
                res.has_dir := true
                break
            }
        }
    }
    ; PointsOnCurve (start, mid, end)
    pts := InvokeDoubleArray(meas, "GetPointsOnCurve", 9, 9)
    if (pts.Length >= 9) {
        res.mid := [pts[4], pts[5], pts[6]]
        res.has_mid := true
        if (!res.has_dir) {
            u := VecNorm([pts[7] - pts[1], pts[8] - pts[2], pts[9] - pts[3]])
            if (VecLen(u) > 1.0e-12) {
                res.dir := u
                res.has_dir := true
            }
        }
    }
    return res
}

MeasureFace(meas) {
    g := { kind: "", normal: [0.0, 0.0, 0.0], origin: [0.0, 0.0, 0.0], axis: [0.0, 0.0, 0.0], center: [0.0, 0.0, 0.0] }
    gn := -1
    try gn := Integer(meas.GeometryName)

    ; GetPlane returns 9 doubles: origin(3), firstDir(3), secondDir(3) in CATIA V5!
    ; Normal = cross(firstDir, secondDir)
    pl := InvokeDoubleArray(meas, "GetPlane", 9, 9)
    if (pl.Length >= 9) {
        d1 := [pl[4], pl[5], pl[6]]
        d2 := [pl[7], pl[8], pl[9]]
        n := VecNorm(VecCross(d1, d2))
        if (VecLen(n) > 1.0e-12) {
            g.kind := "plane"
            g.origin := [pl[1], pl[2], pl[3]]
            g.normal := n
            return g
        }
    }
    ; GetAxis on cylinder (geom=4) expects 3 doubles (direction) and GetPointsOnAxis returns 9 (or 6)
    if (gn == 4 || gn == 2 || gn == 5) {
        ax := InvokeDoubleArray(meas, "GetAxis", 3, 3)
        if (ax.Length < 3)
            ax := InvokeDoubleArray(meas, "GetAxis", 6, 3)
        poa := InvokeDoubleArray(meas, "GetPointsOnAxis", 9, 3)
        if (poa.Length < 3)
            poa := InvokeDoubleArray(meas, "GetPointsOnAxis", 6, 3)
        if (ax.Length >= 3) {
            g.axis := VecNorm([ax[1], ax[2], ax[3]])
            if (poa.Length >= 3)
                g.origin := [poa[1], poa[2], poa[3]]
            if (VecLen(g.axis) > 1.0e-12) {
                g.kind := "cylinder"
                return g
            }
        } else if (poa.Length >= 6) {
            g.origin := [poa[1], poa[2], poa[3]]
            g.axis := VecNorm(VecSub([poa[4], poa[5], poa[6]], g.origin))
            if (VecLen(g.axis) > 1.0e-12) {
                g.kind := "cylinder"
                return g
            }
        }
    }
    ct := InvokeDoubleArray(meas, "GetCenter", 3, 3)
    if (ct.Length >= 3) {
        g.kind := "sphere"
        g.center := [ct[1], ct[2], ct[3]]
        return g
    }
    return g
}

EvalNormal(fg, pt) {
    if (fg.kind == "plane")
        return VecNorm(fg.normal)
    if (fg.kind == "cylinder") {
        r := VecSub(pt, fg.origin)
        radial := VecSub(r, VecScale(fg.axis, VecDot(r, fg.axis)))
        u := VecNorm(radial)
        return (VecLen(u) > 1.0e-12) ? u : ""
    }
    if (fg.kind == "sphere") {
        u := VecNorm(VecSub(pt, fg.center))
        return (VecLen(u) > 1.0e-12) ? u : ""
    }
    return ""
}

InvokeDoubleArray(obj, method_name, alloc_len, min_len := 0) {
    if !IsObject(obj)
        return []
    need := (min_len > 0) ? min_len : alloc_len
    try {
        sa := ComObjArray(12, alloc_len)
        psa := ComObjValue(sa)
        pPtr := Buffer(A_PtrSize, 0)
        NumPut("Ptr", psa, pPtr, 0)
        obj.%method_name%(ComValue(0x600C, pPtr.Ptr))
        newPsa := NumGet(pPtr, 0, "Ptr")
        if (newPsa != psa && newPsa != 0)
            sa := ComValue(0x200C, newPsa)
        arr := SafeArrToDoubles(sa)
        if (arr.Length >= need)
            return arr
    }
    try {
        sa := ComObjArray(5, alloc_len)
        psa := ComObjValue(sa)
        pPtr := Buffer(A_PtrSize, 0)
        NumPut("Ptr", psa, pPtr, 0)
        obj.%method_name%(ComValue(0x6005, pPtr.Ptr))
        newPsa := NumGet(pPtr, 0, "Ptr")
        if (newPsa != psa && newPsa != 0)
            sa := ComValue(0x2005, newPsa)
        arr := SafeArrToDoubles(sa)
        if (arr.Length >= need)
            return arr
    }
    return []
}

SafeArrToDoubles(raw) {
    out := []
    if !IsObject(raw)
        return out
    try {
        lo := raw.MinIndex()
        hi := raw.MaxIndex()
        Loop (hi - lo + 1) {
            v := raw[lo + A_Index - 1]
            if !IsNumber(v)
                return []
            out.Push(v + 0.0)
        }
        return out
    }
    return []
}

VecDot(a, b) => a[1]*b[1] + a[2]*b[2] + a[3]*b[3]
VecSub(a, b) => [a[1]-b[1], a[2]-b[2], a[3]-b[3]]
VecScale(v, s) => [v[1]*s, v[2]*s, v[3]*s]
VecCross(a, b) => [a[2]*b[3]-a[3]*b[2], a[3]*b[1]-a[1]*b[3], a[1]*b[2]-a[2]*b[1]]
VecLen(v) => Sqrt(VecDot(v, v))
VecNorm(v) {
    l := VecLen(v)
    return (l <= 1.0e-12) ? [0.0, 0.0, 0.0] : [v[1]/l, v[2]/l, v[3]/l]
}
AngleDegUndirected(a, b) {
    c := Abs(VecDot(a, b))
    if (c > 1.0)
        c := 1.0
    return ACos(c) * 57.29577951308232
}
