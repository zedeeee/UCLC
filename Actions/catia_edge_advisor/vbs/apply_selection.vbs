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
