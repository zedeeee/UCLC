#Requires AutoHotkey v2.0
#Include ..\Lib\UCLC_PEFactoryFinder.ahk

; 通用 PE 导出工厂候选扫描自检与 CLI 工具（零专有字面量）
write_stdout(text) {
    FileAppend(text . "`n", "*", "UTF-8")
}

run_self_tests() {
    failed := 0
    assert_ok(cond, label, detail := "") {
        if (cond) {
            write_stdout("[PASS] " . label . (detail != "" ? " | " . detail : ""))
        } else {
            failed++
            write_stdout("[FAIL] " . label . (detail != "" ? " | " . detail : ""))
        }
    }

    ; 1. kernel32.dll 导出解析
    k32 := A_WinDir . "\System32\kernel32.dll"
    exps := PEFactoryFinder.ListPEExports(k32)
    has_tick := false
    for s in exps {
        if (s == "GetTickCount64") {
            has_tick := true
            break
        }
    }
    assert_ok(exps is Array && exps.Length > 500 && has_tick,
        "ListPEExports(kernel32.dll)",
        "count=" . exps.Length . ", has_GetTickCount64=" . (has_tick ? "true" : "false"))

    ; 2. 自身进程已加载模块枚举
    my_pid := DllCall("GetCurrentProcessId", "UInt")
    mod_res := PEFactoryFinder.ListLoadedModules(my_pid)
    assert_ok(mod_res.err == "" && mod_res.paths.Length >= 5,
        "ListLoadedModules(self)",
        "count=" . mod_res.paths.Length . ", err=" . mod_res.err)

    ; 3. 缺失文件不抛异常
    missing_res := PEFactoryFinder.ListPEExports(A_Temp . "\__nonexistent_pe_test__.dll")
    assert_ok(missing_res is Array && missing_res.Length == 0,
        "ListPEExports(missing_file)",
        "count=" . missing_res.Length)

    ; 4. 损坏文件不抛异常
    bad_file := A_Temp . "\__malformed_pe_test_" . my_pid . ".dll"
    bad_res := []
    try {
        FileAppend("NOT_A_PE", bad_file, "RAW")
        bad_res := PEFactoryFinder.ListPEExports(bad_file)
    } finally {
        if FileExist(bad_file)
            FileDelete(bad_file)
    }
    assert_ok(bad_res is Array && bad_res.Length == 0,
        "ListPEExports(malformed_file)",
        "count=" . bad_res.Length)

    ; 5. 自身进程 Scan 全流程
    scan_res := PEFactoryFinder.Scan({ pid: my_pid, keyword: "Application" })
    assert_ok(scan_res.ok && scan_res.scope == "loaded_module" && scan_res.dll_count >= 5 && scan_res.export_total > 1000,
        "Scan(self_pid)",
        Format("scope={}, dlls={}, exports={}, elapsed={}ms", scan_res.scope, scan_res.dll_count, scan_res.export_total, scan_res.elapsed_ms))

    ; 6. ABI 签名正则校验（纯合成占位符号）
    m_ok1 := RegExMatch("?f@C@@SAJAEAPEAVFooApp@@@Z", PEFactoryFinder.PAT_HRESULT_OUTPTR)
    m_ok2 := RegExMatch("?g@@YAJPEAPEAVBarApp@@@Z", PEFactoryFinder.PAT_HRESULT_OUTPTR)
    m_bad := RegExMatch("?h@C@@SAPEAVFooApp@@XZ", PEFactoryFinder.PAT_HRESULT_OUTPTR)
    m_incompat := RegExMatch("?h@C@@SAPEAVFooApp@@XZ", PEFactoryFinder.PAT_RET_PTR_INCOMPAT)
    assert_ok(m_ok1 && m_ok2 && !m_bad && m_incompat,
        "Regex ABI isolation",
        Format("ok1={}, ok2={}, bad={}, incompat={}", !!m_ok1, !!m_ok2, !!m_bad, !!m_incompat))

    ; 7. 多候选字符串排序校验（防止 AHK v2 误用 > 比较字符串）
    unsorted := [
        { module: "z.dll", abi_group: "ret_ptr_incompatible", symbol: "b" },
        { module: "b.dll", abi_group: "hresult_outptr", symbol: "y" },
        { module: "B.dll", abi_group: "hresult_outptr", symbol: "a" },
        { module: "a.dll", abi_group: "hresult_outptr", symbol: "z" }
    ]
    PEFactoryFinder._sort_candidates(unsorted)
    sort_ok := (unsorted[1].module == "a.dll"
        && unsorted[2].symbol == "a"
        && unsorted[3].symbol == "y"
        && unsorted[4].abi_group == "ret_ptr_incompatible")
    assert_ok(sort_ok, "Sort multi candidates",
        Format("{},{},{},{}", unsorted[1].module, unsorted[2].symbol, unsorted[3].symbol, unsorted[4].abi_group))

    write_stdout(failed == 0 ? "[SUMMARY] ALL TESTS PASSED" : ("[SUMMARY] FAILED=" . failed))
    ExitApp(failed == 0 ? 0 : 1)
}

run_cli() {
    opts := {
        pid: 0,
        dir: "",
        exe_path: "",
        progid: "",
        keyword: "Application",
        include_incompatible: false
    }
    emit_json := false

    i := 1
    while (i <= A_Args.Length) {
        arg := A_Args[i]
        switch arg {
            case "--pid":
                i++
                if (i <= A_Args.Length)
                    opts.pid := Integer(A_Args[i])
            case "--dir":
                i++
                if (i <= A_Args.Length)
                    opts.dir := A_Args[i]
            case "--exe":
                i++
                if (i <= A_Args.Length)
                    opts.exe_path := A_Args[i]
            case "--progid":
                i++
                if (i <= A_Args.Length)
                    opts.progid := A_Args[i]
            case "--keyword":
                i++
                if (i <= A_Args.Length)
                    opts.keyword := A_Args[i]
            case "--include-incompatible":
                opts.include_incompatible := true
            case "--json":
                emit_json := true
        }
        i++
    }

    res := PEFactoryFinder.Scan(opts)
    if (emit_json) {
        write_stdout(PEFactoryFinder.ToJson(res))
    } else {
        write_stdout("ok=" . (res.ok ? "true" : "false") . " scope=" . res.scope . " keyword=" . res.keyword_used . " (" . res.keyword_source . ")")
        write_stdout(Format("dll_count={} read_errors={} export_total={} hresult_outptr_total={} candidates={} elapsed_ms={}",
            res.dll_count, res.read_errors, res.export_total, res.hresult_outptr_total, res.candidates.Length, res.elapsed_ms))
        for n in res.notes
            write_stdout("note: " . n)
        if (res.err != "")
            write_stdout("err: " . res.err)
        for c in res.candidates
            write_stdout("[" . c.abi_group . "] " . c.module . " :: " . c.symbol)
        write_stdout("warning: " . res.ownership_warning)
    }
    ExitApp(res.ok ? 0 : 1)
}

if (A_Args.Length == 0)
    run_self_tests()
else
    run_cli()
