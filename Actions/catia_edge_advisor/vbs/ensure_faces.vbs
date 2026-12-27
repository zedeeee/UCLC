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
