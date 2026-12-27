#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

#Include ..\..\Lib\UCLC_PEFactoryFinder.ahk
#Include ..\..\Lib\CATIA_Connector.ahk

; Offline unit tests for PEFactoryFinder multi-instance presence, candidate sorting,
; JSON serialization, CATIAConnector.format_bifrost_error and zero-proprietary-literal guard.
; Zero GUI, zero MsgBox, zero live COM / DLL dependency.

g_failures := []
g_total := 0

TestOnError(err, mode) {
    FileAppend("UNHANDLED ERROR: " . err.Message . " (line " . err.Line . ")`n", "**")
    ExitApp(2)
}
OnError(TestOnError)

class MockModuleLister {
    static responses := ""

    static Call(pid) {
        key := 0
        try key := Integer(pid)
        if (IsObject(MockModuleLister.responses) && MockModuleLister.responses.Has(key))
            return MockModuleLister.responses[key]
        return { paths: [], err: "not found" }
    }
}

CheckTrue(cond, msg) {
    global g_failures, g_total
    g_total += 1
    if (!cond)
        g_failures.Push("FAIL: " . msg)
}

CheckEq(actual, expected, msg) {
    global g_failures, g_total
    g_total += 1
    if (actual !== expected)
        g_failures.Push(Format("FAIL: {} (expected='{}', actual='{}')", msg, String(expected), String(actual)))
}

CountSubstr(hay, needle) {
    cnt := 0
    pos := 1
    nlen := StrLen(needle)
    if (nlen <= 0)
        return 0
    while (pos := InStr(hay, needle, false, pos)) {
        cnt += 1
        pos += nlen
    }
    return cnt
}

BuildMockPresenceMap() {
    m := Map()
    m[101] := {
        paths: [
            "C:\\p\\z_core.DLL",
            "C:\\p\\m_mid.dll",
            "C:\\p\\a_lazy.dll",
            "C:\\other\\Z_CORE.dll"
        ],
        err: ""
    }
    m[102] := {
        paths: [
            "C:\\p\\Z_Core.dll",
            "C:\\p\\M_Mid.DLL"
        ],
        err: "partial"
    }
    m[103] := {
        paths: [
            "C:\\p\\z_core.dll"
        ],
        err: ""
    }
    m[104] := { paths: [], err: "access denied" }
    return m
}

TestComputeModulePresence() {
    MockModuleLister.responses := BuildMockPresenceMap()
    pres := PEFactoryFinder.ComputeModulePresence(101, [101, 102, 103, 104], MockModuleLister)

    CheckEq(pres.total_instances, 3, "ComputeModulePresence skips failed PID and counts 3 alive instances")
    CheckEq(pres.counts.Has("z_core.dll") ? pres.counts["z_core.dll"] : -1, 3, "z_core.dll coverage is 3/3 (case-insensitive)")
    CheckEq(pres.counts.Has("m_mid.dll") ? pres.counts["m_mid.dll"] : -1, 2, "m_mid.dll coverage is 2/3")
    CheckEq(pres.counts.Has("a_lazy.dll") ? pres.counts["a_lazy.dll"] : -1, 1, "a_lazy.dll coverage is 1/3")
    CheckEq(pres.sampled_pids.Length, 4, "ComputeModulePresence records sampled PIDs")
}

TestSortCandidates() {
    arr := [
        {
            module: "a_lazy.dll", path: "", symbol: "sym_a", out_type: "T",
            abi_group: "hresult_outptr", source_scope: "loaded_module",
            loaded_instances: 1, total_instances: 3, is_partial_loaded: true
        },
        {
            module: "m_mid.dll", path: "", symbol: "sym_m", out_type: "T",
            abi_group: "hresult_outptr", source_scope: "loaded_module",
            loaded_instances: 2, total_instances: 3, is_partial_loaded: true
        },
        {
            module: "z_core.dll", path: "", symbol: "sym_z", out_type: "T",
            abi_group: "hresult_outptr", source_scope: "loaded_module",
            loaded_instances: 3, total_instances: 3, is_partial_loaded: false
        },
        {
            module: "a_ret.dll", path: "", symbol: "sym_r", out_type: "T",
            abi_group: "ret_ptr_incompatible", source_scope: "loaded_module",
            loaded_instances: 3, total_instances: 3, is_partial_loaded: false
        }
    ]
    PEFactoryFinder._sort_candidates(arr)
    CheckEq(arr[1].module, "z_core.dll", "full-resident module sorts before partial-loaded modules")
    CheckEq(arr[2].module, "m_mid.dll", "higher coverage partial module sorts first")
    CheckEq(arr[3].module, "a_lazy.dll", "lower coverage partial module sorts last among compatible")
    CheckEq(arr[4].module, "a_ret.dll", "hresult_outptr still beats ret_ptr_incompatible")

    same_arr := [
        {
            module: "m_mod.dll", path: "", symbol: "s", out_type: "T",
            abi_group: "hresult_outptr", source_scope: "loaded_module",
            loaded_instances: 2, total_instances: 3, is_partial_loaded: false
        },
        {
            module: "z_mod.dll", path: "", symbol: "s", out_type: "T",
            abi_group: "hresult_outptr", source_scope: "loaded_module",
            loaded_instances: 3, total_instances: 3, is_partial_loaded: false
        }
    ]
    PEFactoryFinder._sort_candidates(same_arr)
    CheckEq(same_arr[1].module, "z_mod.dll", "same partial flag with total_instances > 1 prefers higher loaded_instances")

    old_arr := [
        { module: "z_mod.dll", symbol: "sym_b", abi_group: "hresult_outptr" },
        { module: "a_mod.dll", symbol: "sym_z", abi_group: "hresult_outptr" },
        { module: "a_mod.dll", symbol: "sym_a", abi_group: "hresult_outptr" }
    ]
    PEFactoryFinder._sort_candidates(old_arr)
    CheckEq(old_arr[1].module, "a_mod.dll", "legacy candidates missing new fields sort by module fallback")
    CheckEq(old_arr[1].symbol, "sym_a", "legacy candidates fallback to case-insensitive symbol order")
    CheckEq(old_arr[2].symbol, "sym_z", "legacy candidates second symbol order")
    CheckEq(old_arr[3].module, "z_mod.dll", "legacy candidates last module fallback")
}

TestToJson() {
    res := {
        ok: true,
        scope: "loaded_module",
        keyword_source: "keyword_arg",
        keyword_used: "Application",
        clsid: "",
        exe_path: "",
        dll_count: 1,
        read_errors: 0,
        export_total: 2,
        hresult_outptr_total: 2,
        elapsed_ms: 12,
        ownership_warning: PEFactoryFinder.OWNERSHIP_WARNING,
        err: "",
        notes: ["note1"],
        candidates: [
            {
                module: "z_core.dll", path: "C:\\p\\z_core.dll", symbol: "sym",
                out_type: "T", abi_group: "hresult_outptr", source_scope: "loaded_module",
                loaded_instances: 3, total_instances: 3, is_partial_loaded: false
            },
            {
                module: "a_lazy.dll", path: "C:\\p\\a_lazy.dll", symbol: "sym",
                out_type: "T", abi_group: "hresult_outptr", source_scope: "loaded_module",
                loaded_instances: 1, total_instances: 3, is_partial_loaded: true
            }
        ]
    }
    js := PEFactoryFinder.ToJson(res)
    CheckTrue(InStr(js, '"loaded_instances":3') > 0, "ToJson emits loaded_instances")
    CheckTrue(InStr(js, '"total_instances":3') > 0, "ToJson emits total_instances")
    CheckTrue(InStr(js, '"is_partial_loaded":false') > 0, "ToJson emits is_partial_loaded false")
    CheckTrue(InStr(js, '"is_partial_loaded":true') > 0, "ToJson emits is_partial_loaded true")
}

TestFormatBifrostError() {
    hint := "目标模块未在该实例中加载"

    r1 := CATIAConnector.format_bifrost_error("", 0x8007007E)
    CheckEq(CountSubstr(r1, "(hr=0x8007007E)"), 1, "empty err + hr appends hr suffix once")
    CheckTrue(InStr(r1, hint) > 0, "empty err + 0x8007007E appends lazy-load hint")
    CheckTrue(InStr(r1, "(hr=0x8007007E) — " . hint) > 0, "hr suffix precedes hint with separator")

    r2 := CATIAConnector.format_bifrost_error("handshake failed 0x8007007E", 0x8007007E)
    CheckEq(CountSubstr(r2, "(hr=0x8007007E)"), 0, "embedded 0x8007007E does not duplicate hr suffix")
    CheckEq(CountSubstr(r2, "0x8007007E"), 1, "embedded 0x8007007E appears only once")
    CheckTrue(InStr(r2, hint) > 0, "embedded 0x8007007E still gets lazy-load hint")

    r3 := CATIAConnector.format_bifrost_error("timeout", 0x800705B4)
    CheckTrue(InStr(r3, "(hr=0x800705B4)") > 0, "non-module hr suffix is still appended")
    CheckEq(CountSubstr(r3, hint), 0, "non-0x8007007E does not get lazy-load hint")

    r4 := CATIAConnector.format_bifrost_error("", 0x800705B4)
    CheckEq(r4, "(hr=0x800705B4)", "empty err + non-module hr formats cleanly without hint")

    r5 := CATIAConnector.format_bifrost_error("already has hint — " . hint, 0x8007007E)
    CheckEq(CountSubstr(r5, hint), 1, "existing hint is not appended twice")
}

BuildProprietaryTokens() {
    codes := [
        [67, 65, 84, 73, 65],
        [67, 78, 69, 88, 84],
        [66, 105, 102, 114, 111, 115, 116],
        [65, 117, 116, 111, 67, 65, 68],
        [83, 111, 108, 105, 100, 87, 111, 114, 107, 115],
        [73, 110, 118, 101, 110, 116, 111, 114],
        [67, 114, 101, 111]
    ]
    out := []
    for arr in codes {
        s := ""
        for c in arr
            s .= Chr(c)
        out.Push(s)
    }
    return out
}

TestGenericHygiene() {
    lib_path := A_ScriptDir . "\..\..\Lib\UCLC_PEFactoryFinder.ahk"
    CheckTrue(FileExist(lib_path) != "", "UCLC_PEFactoryFinder.ahk exists")
    content := FileRead(lib_path, "UTF-8")
    tokens := BuildProprietaryTokens()
    CheckTrue(tokens.Length >= 5, "hygiene token list built dynamically")
    for tok in tokens {
        CheckTrue(InStr(content, tok, false) == 0, "UCLC_PEFactoryFinder.ahk contains no proprietary token #" . A_Index)
    }
}

TestMain() {
    global g_failures, g_total
    TestComputeModulePresence()
    TestSortCandidates()
    TestToJson()
    TestFormatBifrostError()
    TestGenericHygiene()

    if (g_failures.Length > 0) {
        for msg in g_failures
            FileAppend(msg . "`n", "**")
        FileAppend(Format("FAIL: {1}/{2} assertions failed.`n", g_failures.Length, g_total), "**")
        ExitApp(1)
    }
    FileAppend(Format("PASS: {1}/{1} assertions passed.`n", g_total), "**")
    ExitApp(0)
}

TestMain()
