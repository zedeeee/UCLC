#Requires AutoHotkey v2.0

/**
 * Bifrost AHK v2 Binding
 * Generic x64 STA COM apartment crossing client with per-PID singleton caching
 * and transient failure cooldown.
 */
class BifrostBridge {
    static SPEC_SIGNATURE    := 0x0054534F52464942 ; "BIFROST\0"
    static FLAG_NONE         := 0
    static FLAG_BORROWED_PTR := 1
    static FLAG_ADDREFED_PTR := 2

    dll_path := ""
    h_dll := 0
    default_timeout_ms := 1500
    fail_cooldown_ms := 2000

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

    get_last_error() {
        buf := Buffer(1024, 0)
        DllCall(this.dll_path . "\Bifrost_GetLastErrorMsg", "Ptr", buf.Ptr, "Int", 512)
        return StrGet(buf.Ptr, "UTF-16")
    }

    clear_dead() {
        dead := []
        for pid, _ in this._cache {
            if !ProcessExist(pid)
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
        if (A_TickCount < this._fail_until[pid])
            return true
        this._fail_until.Delete(pid)
        return false
    }

    _resolve_root_hwnd(hwnd) {
        if (!hwnd || !DllCall("IsWindow", "Ptr", hwnd))
            return 0
        root := DllCall("GetAncestor", "Ptr", hwnd, "UInt", 3, "Ptr") ; GA_ROOTOWNER
        if !root
            root := DllCall("GetAncestor", "Ptr", hwnd, "UInt", 2, "Ptr") ; GA_ROOT
        return root ? root : hwnd
    }

    probe_refcount(pid, timeout_ms := 0) {
        t_ms := timeout_ms > 0 ? timeout_ms : this.default_timeout_ms
        r1 := 0, r2 := 0, r3 := 0, r4 := 0
        hr := DllCall(this.dll_path . "\Bifrost_ProbeRefCountByPid",
            "UInt", pid,
            "Ptr", this._spec_buf.Ptr,
            "UInt", t_ms,
            "UInt*", &r1,
            "UInt*", &r2,
            "UInt*", &r3,
            "UInt*", &r4,
            "Int")
        return { hr: hr & 0xFFFFFFFF, r1: r1, r2: r2, r3: r3, r4: r4, err: hr == 0 ? "" : this.get_last_error() }
    }

    get_by_hwnd(hwnd, timeout_ms := 0) {
        root := this._resolve_root_hwnd(hwnd)
        if !root
            return ""
        pid := WinGetPID("ahk_id " . root)
        if (!pid || !ProcessExist(pid))
            return ""

        if this._cache.Has(pid) {
            if ProcessExist(pid)
                return this._cache[pid]
            this._cache.Delete(pid)
        }
        if this._in_cooldown(pid)
            return ""

        t_ms := timeout_ms > 0 ? timeout_ms : this.default_timeout_ms
        p_disp := 0
        hr := DllCall(this.dll_path . "\Bifrost_ConnectByHwnd",
            "Ptr", root,
            "Ptr", this._spec_buf.Ptr,
            "UInt", t_ms,
            "Ptr*", &p_disp,
            "Int")

        if (hr != 0 || !p_disp) {
            this._fail_until[pid] := A_TickCount + this.fail_cooldown_ms
            return ""
        }

        proxy := ComValue(9, p_disp) ; VT_DISPATCH, adopts returned AddRef
        this._cache[pid] := proxy
        if this._fail_until.Has(pid)
            this._fail_until.Delete(pid)
        return proxy
    }

    get_by_pid(pid, timeout_ms := 0) {
        if (!pid || !ProcessExist(pid))
            return ""

        if this._cache.Has(pid) {
            if ProcessExist(pid)
                return this._cache[pid]
            this._cache.Delete(pid)
        }
        if this._in_cooldown(pid)
            return ""

        t_ms := timeout_ms > 0 ? timeout_ms : this.default_timeout_ms
        p_disp := 0
        hr := DllCall(this.dll_path . "\Bifrost_ConnectByPid",
            "UInt", pid,
            "Ptr", this._spec_buf.Ptr,
            "UInt", t_ms,
            "Ptr*", &p_disp,
            "Int")

        if (hr != 0 || !p_disp) {
            this._fail_until[pid] := A_TickCount + this.fail_cooldown_ms
            return ""
        }

        proxy := ComValue(9, p_disp)
        this._cache[pid] := proxy
        if this._fail_until.Has(pid)
            this._fail_until.Delete(pid)
        return proxy
    }
}
