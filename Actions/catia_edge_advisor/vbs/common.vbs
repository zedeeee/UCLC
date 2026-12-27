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
