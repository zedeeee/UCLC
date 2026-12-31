#Requires AutoHotkey v2.0
; GdipRuntime.ahk — 进程级 GDI+ 引用计数生命周期（唯一启动/关闭入口）
; 仅首个 Acquire() 执行 LoadLibraryW(gdiplus.dll) + GdiplusStartup；
; 最后一个 Release() 执行 GdiplusShutdown + FreeLibrary。所有 GDI+ 句柄
; 必须在此处 Release() 触发 GdiplusShutdown 之前完成释放。

class GdipRuntime {
    static _ref_count := 0
    static _hmod := 0
    static _token := 0

    static Acquire() {
        if (this._ref_count > 0) {
            this._ref_count += 1
            return true
        }
        hmod := DllCall("LoadLibraryW", "Str", "gdiplus.dll", "Ptr")
        if (!hmod)
            throw Error("GdipRuntime: 无法加载系统 gdiplus.dll")
        startup_in := Buffer(24, 0)
        NumPut("UInt", 1, startup_in, 0) ; GdiplusVersion = 1
        token := 0
        status := DllCall("gdiplus\GdiplusStartup", "UPtr*", &token, "Ptr", startup_in.Ptr, "Ptr", 0)
        if (status != 0 || token == 0) {
            DllCall("FreeLibrary", "Ptr", hmod)
            throw Error("GdipRuntime: GdiplusStartup 失败，status=" . status)
        }
        this._hmod := hmod
        this._token := token
        this._ref_count := 1
        return true
    }

    static Release() {
        if (this._ref_count <= 0) {
            this._ref_count := 0
            return false
        }
        this._ref_count -= 1
        if (this._ref_count > 0)
            return true
        if (this._token) {
            try DllCall("gdiplus\GdiplusShutdown", "UPtr", this._token)
            this._token := 0
        }
        if (this._hmod) {
            try DllCall("FreeLibrary", "Ptr", this._hmod)
            this._hmod := 0
        }
        return true
    }

    static RefCount() => this._ref_count
    static IsActive() => (this._ref_count > 0 && this._token != 0)
}

; 向后兼容别名：CatiaPropsDialog.ahk 与 legacy 调用方直接转发到 GdipRuntime
class _GdipRuntime {
    static Acquire() => GdipRuntime.Acquire()
    static Release() => GdipRuntime.Release()
    static RefCount() => GdipRuntime.RefCount()
    static IsActive() => GdipRuntime.IsActive()
}
