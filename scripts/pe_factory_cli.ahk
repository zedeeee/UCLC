#Requires AutoHotkey v2.0
#Include ..\Lib\UCLC_PEFactoryFinder.ahk

; 通用 PE 导出工厂候选扫描 CLI 工具（零专有字面量；离线单测见 tests/unit/test_pe_factory_finder.ahk）
write_stdout(text) {
    FileAppend(text . "`n", "*", "UTF-8")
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

run_cli()
