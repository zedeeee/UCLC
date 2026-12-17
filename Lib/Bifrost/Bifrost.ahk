#Requires AutoHotkey v2.0
; Copyright (c) 2026 zedeeee
; SPDX-License-Identifier: Apache-2.0

/**
 * Bifrost AHK v2 Binding
 * Generic x64 STA COM apartment crossing client with per-PID singleton caching
 * (guarded against PID reuse via process CreationTime) and failure cooldown.
 */
class BifrostBridge {
    static SPEC_SIGNATURE    := 0x0054534F52464942 ; "BIFROST\0"
    static FLAG_NONE         := 0
    static FLAG_BORROWED_PTR := 1
    static FLAG_ADDREFED_PTR := 2
    static FLAG_ALLOW_LOW_IL := 4

    dll_path := ""
    h_dll := 0
    default_timeout_ms := 1500
    fail_cooldown_ms := 2000

    _fn_connect_hwnd := 0
    _fn_connect_pid  := 0
    _fn_probe_refcnt := 0
    _fn_get_last_err := 0

    _mod_buf := ""
    _sym_buf := ""
    _spec_buf := ""
    _cache := Map()
    _fail_until := Map()

    __New(dll_path, module_name, factory_symbol, flags := 1, timeout_ms := 1500, cooldown_ms := 2000) {
        if (A_PtrSize != 8)
            throw Error("Bifrost64.dll requires 64-bit AutoHotkey v2")
        if !FileExist(dll_path)
            throw Error("Bifrost64.dll not found: " . dll_path)

        this.h_dll := DllCall("LoadLibraryW", "Str", dll_path, "Ptr")
        if !this.h_dll
            throw Error("LoadLibraryW failed for " . dll_path . " (err=" . A_LastError . ")")

        this._fn_connect_hwnd := this._resolve_export("Bifrost_ConnectByHwnd")
        this._fn_connect_pid  := this._resolve_export("Bifrost_ConnectByPid")
        this._fn_probe_refcnt := this._resolve_export("Bifrost_ProbeRefCountByPid")
        this._fn_get_last_err := this._resolve_export("Bifrost_GetLastErrorMsg")

        this.dll_path := dll_path
        this.default_timeout_ms := timeout_ms > 0 ? timeout_ms : 1500
        this.fail_cooldown_ms := cooldown_ms >= 0 ? cooldown_ms : 2000
        this._cache := Map()
        this._fail_until := Map()

        ; UTF-16 moduleName buffer
        mod_bytes := StrPut(module_name, "UTF-16")
        this._mod_buf := Buffer(mod_bytes, 0)
        StrPut(module_name, this._mod_buf, "UTF-16")

        ; ASCII/ANSI factorySymbol buffer
        sym_bytes := StrPut(factory_symbol, "CP0")
        this._sym_buf := Buffer(sym_bytes, 0)
        StrPut(factory_symbol, this._sym_buf, "CP0")

        ; struct BifrostTargetSpec (x64 = 32 bytes):
        ;   0: uint64 signature ("BIFROST\0")
        ;   8: uint32 structSize (32)
        ;  12: uint32 flags
        ;  16: const wchar_t* moduleName
        ;  24: const char*    factorySymbol
        this._spec_buf := Buffer(32, 0)
        NumPut("UInt64", BifrostBridge.SPEC_SIGNATURE, this._spec_buf, 0)
        NumPut("UInt", 32, this._spec_buf, 8)
        NumPut("UInt", flags, this._spec_buf, 12)
        NumPut("Ptr", this._mod_buf.Ptr, this._spec_buf, 16)
        NumPut("Ptr", this._sym_buf.Ptr, this._spec_buf, 24)
    }

    __Delete() {
        this._cache.Clear()
        this._fail_until.Clear()
        if (this.h_dll) {
            DllCall("FreeLibrary", "Ptr", this.h_dll)
            this.h_dll := 0
        }
    }

    _resolve_export(name) {
        fn := DllCall("GetProcAddress", "Ptr", this.h_dll, "AStr", name, "Ptr")
        if !fn {
            DllCall("FreeLibrary", "Ptr", this.h_dll)
            this.h_dll := 0
            throw Error("GetProcAddress failed for " . name . " (err=" . A_LastError . ")")
        }
        return fn
    }

    _now64() {
        return DllCall("GetTickCount64", "UInt64")
    }

    _get_process_creation_time(pid) {
        if !pid
            return 0
        hProc := DllCall("OpenProcess", "UInt", 0x1000, "Int", 0, "UInt", pid, "Ptr")
        if !hProc
            return 0
        ftCreate := Buffer(8, 0)
        ftExit   := Buffer(8, 0)
        ftKernel := Buffer(8, 0)
        ftUser   := Buffer(8, 0)
        ok := DllCall("GetProcessTimes", "Ptr", hProc,
            "Ptr", ftCreate.Ptr, "Ptr", ftExit.Ptr, "Ptr", ftKernel.Ptr, "Ptr", ftUser.Ptr, "Int")
        DllCall("CloseHandle", "Ptr", hProc)
        if (!ok || NumGet(ftExit, 0, "UInt64") != 0)
            return 0
        return NumGet(ftCreate, 0, "UInt64")
    }

    get_last_error() {
        buf := Buffer(1024, 0)
        DllCall(this._fn_get_last_err, "Ptr", buf.Ptr, "Int", 512)
        return StrGet(buf.Ptr, "UTF-16")
    }

    clear_dead() {
        dead := []
        for pid, entry in this._cache {
            ctime := this._get_process_creation_time(pid)
            if (!ctime || ctime != entry.ctime || !ProcessExist(pid))
                dead.Push(pid)
        }
        for pid in dead {
            this._cache.Delete(pid)
            if this._fail_until.Has(pid)
                this._fail_until.Delete(pid)
        }
    }

    _in_cooldown(pid) {
        if !this._fail_until.Has(pid)
            return false
        if (this._now64() < this._fail_until[pid])
            return true
        this._fail_until.Delete(pid)
        return false
    }

    probe_refcount(pid, timeout_ms := 0) {
        t_ms := timeout_ms > 0 ? timeout_ms : this.default_timeout_ms
        r1 := 0, r2 := 0, r3 := 0, r4 := 0
        hr := DllCall(this._fn_probe_refcnt,
            "UInt", pid,
            "Ptr", this._spec_buf.Ptr,
            "UInt", t_ms,
            "UInt*", &r1,
            "UInt*", &r2,
            "UInt*", &r3,
            "UInt*", &r4,
            "Int")
        return { hr: hr & 0xFFFFFFFF, r1: r1, r2: r2, r3: r3, r4: r4, err: hr >= 0 ? "" : this.get_last_error() }
    }

    _connect_and_cache(pid, fn_ptr, arg_type, arg_val, timeout_ms) {
        if this._cache.Has(pid) {
            entry := this._cache[pid]
            ctime := this._get_process_creation_time(pid)
            if (ctime && ctime == entry.ctime && ProcessExist(pid))
                return entry.proxy
            this._cache.Delete(pid)
        }
        if this._in_cooldown(pid)
            return ""

        t_ms := timeout_ms > 0 ? timeout_ms : this.default_timeout_ms
        p_disp := 0
        hr := DllCall(fn_ptr,
            arg_type, arg_val,
            "Ptr", this._spec_buf.Ptr,
            "UInt", t_ms,
            "Ptr*", &p_disp,
            "Int")

        if (hr < 0 || !p_disp) {
            this._fail_until[pid] := this._now64() + this.fail_cooldown_ms
            return ""
        }

        proxy := ComValue(9, p_disp) ; VT_DISPATCH, adopts returned AddRef
        ctime := this._get_process_creation_time(pid)
        if (ctime)
            this._cache[pid] := { proxy: proxy, ctime: ctime }
        if this._fail_until.Has(pid)
            this._fail_until.Delete(pid)
        return proxy
    }

    get_by_hwnd(hwnd, timeout_ms := 0) {
        if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd, "Int"))
            return ""
        pid := 0
        tid := DllCall("GetWindowThreadProcessId", "Ptr", hwnd, "UInt*", &pid, "UInt")
        if (!tid || !pid || !ProcessExist(pid))
            return ""
        return this._connect_and_cache(pid, this._fn_connect_hwnd, "Ptr", hwnd, timeout_ms)
    }

    get_by_pid(pid, timeout_ms := 0) {
        if (!pid || !ProcessExist(pid))
            return ""
        return this._connect_and_cache(pid, this._fn_connect_pid, "UInt", pid, timeout_ms)
    }
}
