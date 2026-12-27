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
