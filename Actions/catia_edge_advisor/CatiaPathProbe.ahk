#Requires AutoHotkey v2.0

; CATIA 图形资源目录自动探测（纯 AHK v2，零 UI / 零 COM / 零 AppSettings 依赖）
class CatiaPathProbe {
    static _cached_dir := ""
    static _cached_done := false
    static _exe_dir_cache := Map()

    static IsValidGraphicDir(dir) {
        d := this._CleanDir(dir)
        if (d == "")
            return false
        if FileExist(d . "\icons\normal\I_FilletEdge.bmp")
            return true
        if DirExist(d . "\icons")
            return true
        return false
    }

    static ClearCaches() {
        this._exe_dir_cache := Map()
        this._cached_dir := ""
        this._cached_done := false
    }

    static _GraphicDirFromExePath(exe_path) {
        p := String(exe_path)
        if (p == "")
            return ""
        if !RegExMatch(p, "(?i)^(.*)\\code\\bin\\CNEXT\.exe$", &mExe)
            return ""
        base := this._CleanDir(mExe[1])
        if (base == "")
            return ""
        cand := base . "\resources\graphic"
        if this.IsValidGraphicDir(cand)
            return this._CleanDir(cand)
        return ""
    }

    static _DetectByHwnd(target_hwnd, force_refresh := false) {
        if (!target_hwnd || !DllCall("IsWindow", "Ptr", target_hwnd, "Int"))
            return ""
        p_exe := ""
        try p_exe := WinGetProcessPath("ahk_id " . target_hwnd)
        if (p_exe == "")
            return ""
        k := StrLower(String(p_exe))
        if (!force_refresh && this._exe_dir_cache.Has(k))
            return this._exe_dir_cache[k]
        found := this._GraphicDirFromExePath(p_exe)
        this._exe_dir_cache[k] := found
        return found
    }

    static ResolveGraphicDir(configured_dir := "", force_refresh := false, target_hwnd := 0) {
        if (target_hwnd) {
            hit := this._DetectByHwnd(target_hwnd, force_refresh)
            if (hit != "")
                return hit
        }
        cfg := this._CleanDir(configured_dir)
        if (cfg != "" && this.IsValidGraphicDir(cfg))
            return cfg
        return this.AutoDetectGraphicDir(force_refresh)
    }

    static AutoDetectGraphicDir(force_refresh := false) {
        if (!force_refresh && this._cached_done)
            return this._cached_dir
        found := this._DetectOnce()
        this._cached_dir := found
        this._cached_done := true
        return found
    }

    static _CleanDir(p) {
        return RTrim(Trim(String(p), " `t`r`n"), "\/")
    }

    static _DetectOnce() {
        ; a) 注册表扫描：HKLM\SOFTWARE\Dassault Systemes 与 WOW6432Node
        cands := []
        for root in ["HKLM\SOFTWARE\Dassault Systemes", "HKLM\SOFTWARE\WOW6432Node\Dassault Systemes"]
            this._ScanRegTree(root, 0, cands)
        hit := this._PickFirstValid(cands)
        if (hit != "")
            return hit

        ; b) 环境变量
        cands := []
        for name in ["CATInstallPath", "CATDLLPath", "CATIA_DIR", "CNEXTPATH"] {
            val := ""
            try val := EnvGet(name)
            if (val == "")
                continue
            for part in StrSplit(String(val), ";") {
                p := this._CleanDir(StrReplace(part, '"', ""))
                if (p == "")
                    continue
                cands.Push(p)
                this._AddResourceCandidates(p, cands)
            }
        }
        hit := this._PickFirstValid(cands)
        if (hit != "")
            return hit

        ; c) 运行中的 CNEXT.exe
        cands := []
        p_exe := ""
        try p_exe := WinGetProcessPath("ahk_exe CNEXT.exe")
        if (p_exe != "" && RegExMatch(p_exe, "(?i)^(.*)\\code\\bin\\CNEXT\.exe$", &mExe)) {
            base := this._CleanDir(mExe[1])
            if (base != "")
                cands.Push(base . "\resources\graphic")
        }
        hit := this._PickFirstValid(cands)
        if (hit != "")
            return hit

        ; d) 磁盘目录扫描
        cands := []
        for root in ["C:\Program Files\Dassault Systemes", "D:\Program Files\Dassault Systemes", "C:\Program Files (x86)\Dassault Systemes", "D:\Program Files (x86)\Dassault Systemes"] {
            if !DirExist(root)
                continue
            Loop Files, root . "\*", "D"
                this._AddDiskDirCandidates(A_LoopFilePath, cands)
        }
        for root in ["C:\Program Files", "D:\Program Files"] {
            if !DirExist(root)
                continue
            Loop Files, root . "\*", "D" {
                nm := A_LoopFileName
                if RegExMatch(nm, "(?i)(^B\d+|CATIA|Dassault)")
                    this._AddDiskDirCandidates(A_LoopFilePath, cands)
            }
        }
        return this._PickFirstValid(cands)
    }

    static _ScanRegTree(key_path, depth, cands) {
        if (depth > 3)
            return
        try {
            Loop Reg, key_path, "V" {
                vn := A_LoopRegName
                if (vn != "Dest" && vn != "InstallPath" && vn != "InstallDir" && vn != "Path")
                    continue
                val := ""
                try val := RegRead(key_path, vn)
                if (val == "")
                    continue
                s := this._CleanDir(StrReplace(String(val), '"', ""))
                if (s == "")
                    continue
                cands.Push(s)
                this._AddResourceCandidates(s, cands)
            }
        } catch {
        }
        subkeys := []
        try {
            Loop Reg, key_path, "K"
                subkeys.Push(A_LoopRegName)
        } catch {
        }
        if (depth >= 3)
            return
        for sk in subkeys
            this._ScanRegTree(key_path . "\" . sk, depth + 1, cands)
    }

    static _AddResourceCandidates(p, cands) {
        base := this._CleanDir(p)
        if (base == "")
            return
        if RegExMatch(base, "(?i)\\resources\\graphic$") {
            cands.Push(base)
            return
        }
        lpos := InStr(StrLower(base), "\code\bin")
        if (lpos > 0)
            base := this._CleanDir(SubStr(base, 1, lpos - 1))
        if (base == "")
            return
        cands.Push(base . "\win_b64\resources\graphic")
        cands.Push(base . "\intel_a\resources\graphic")
        cands.Push(base . "\resources\graphic")
    }

    static _AddDiskDirCandidates(d, cands) {
        dd := this._CleanDir(d)
        if (dd == "")
            return
        cands.Push(dd . "\win_b64\resources\graphic")
        cands.Push(dd . "\intel_a\resources\graphic")
        cands.Push(dd . "\resources\graphic")
    }

    static _PickFirstValid(cands) {
        sorted := this._SortByVersionDesc(cands)
        for c in sorted {
            if (this.IsValidGraphicDir(c))
                return this._CleanDir(c)
        }
        return ""
    }

    static _SortByVersionDesc(cands) {
        items := []
        seen := Map()
        for c in cands {
            p := this._CleanDir(c)
            if (p == "")
                continue
            key := StrLower(p)
            if (seen.Has(key))
                continue
            seen[key] := true
            ver := -1
            if RegExMatch(p, "(?i)B(\d+)", &mVer)
                ver := Integer(mVer[1])
            items.Push({ path: p, ver: ver })
        }
        i := 2
        while (i <= items.Length) {
            cur := items[i]
            j := i - 1
            while (j >= 1 && items[j].ver < cur.ver) {
                items[j + 1] := items[j]
                j -= 1
            }
            items[j + 1] := cur
            i += 1
        }
        out := []
        for it in items
            out.Push(it.path)
        return out
    }
}
