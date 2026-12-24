#Requires AutoHotkey v2.0

class PerfMetrics {
    _freq := 0
    _samples := []
    _max_samples := 2000
    focus_steal_count := 0
    focus_steal_events := []
    snapshots := []

    __New() {
        f := 0
        try DllCall("QueryPerformanceFrequency", "Int64*", &f)
        if (f > 0)
            this._freq := f
        else
            this._freq := 1
    }

    BeginTick() {
        t := 0
        try DllCall("QueryPerformanceCounter", "Int64*", &t)
        return t
    }

    ElapsedUs(start_tick) {
        now := this.BeginTick()
        if (!this._freq)
            return 0.0
        return (now - start_tick) * 1000000.0 / this._freq
    }

    RecordFrame(match_us, render_us, fg_before := 0, fg_after := 0) {
        this._samples.Push({ match_us: match_us + 0.0, render_us: render_us + 0.0 })
        while (this._samples.Length > this._max_samples)
            this._samples.RemoveAt(1)
        if (fg_before && fg_after && fg_before != fg_after) {
            this.focus_steal_count += 1
            this.focus_steal_events.Push({ tick_ms: A_TickCount, fg_before: fg_before, fg_after: fg_after })
            while (this.focus_steal_events.Length > this._max_samples)
                this.focus_steal_events.RemoveAt(1)
        }
    }

    static GetProcessCounters() {
        hProc := DllCall("GetCurrentProcess", "Ptr")
        gdi := 0
        user := 0
        try gdi := DllCall("GetGuiResources", "Ptr", hProc, "UInt", 0, "UInt")
        try user := DllCall("GetGuiResources", "Ptr", hProc, "UInt", 1, "UInt")

        ws_kb := 0
        ; PROCESS_MEMORY_COUNTERS：x64 cb=72 / WorkingSetSize 偏移 16；x86 cb=40 / 偏移 12
        if (A_PtrSize == 8) {
            cb := 72
            ws_off := 16
        } else {
            cb := 40
            ws_off := 12
        }
        pmc := Buffer(cb, 0)
        NumPut("UInt", cb, pmc, 0)
        ok := 0
        try ok := DllCall("psapi\GetProcessMemoryInfo", "Ptr", hProc, "Ptr", pmc.Ptr, "UInt", cb, "Int")
        if (!ok) {
            try ok := DllCall("K32GetProcessMemoryInfo", "Ptr", hProc, "Ptr", pmc.Ptr, "UInt", cb, "Int")
        }
        if (ok)
            ws_kb := NumGet(pmc, ws_off, "UPtr") // 1024
        return { gdi: gdi, user: user, ws_kb: ws_kb }
    }

    SnapshotMemory(label) {
        snap := {
            label: label,
            tick_ms: A_TickCount,
            counters: PerfMetrics.GetProcessCounters()
        }
        this.snapshots.Push(snap)
        return snap
    }

    static _SortedCopy(arr) {
        out := []
        for v in arr
            out.Push(v + 0.0)
        n := out.Length
        if (n > 1) {
            Loop (n - 1) {
                i := A_Index + 1
                cur := out[i]
                j := i - 1
                while (j >= 1 && out[j] > cur) {
                    out[j + 1] := out[j]
                    j -= 1
                }
                out[j + 1] := cur
            }
        }
        return out
    }

    static _Percentile(sorted_arr, p) {
        n := sorted_arr.Length
        if (n == 0)
            return 0.0
        if (p <= 0)
            return sorted_arr[1] + 0.0
        if (p >= 100)
            return sorted_arr[n] + 0.0
        idx := p / 100.0 * (n - 1) + 1
        lo := Floor(idx)
        hi := Ceil(idx)
        if (lo < 1)
            lo := 1
        if (hi > n)
            hi := n
        if (lo == hi)
            return sorted_arr[lo] + 0.0
        frac := idx - lo
        return sorted_arr[lo] + (sorted_arr[hi] - sorted_arr[lo]) * frac
    }

    GetSummary() {
        match_arr := []
        render_arr := []
        for s in this._samples {
            match_arr.Push(s.match_us)
            render_arr.Push(s.render_us)
        }
        match_sorted := PerfMetrics._SortedCopy(match_arr)
        render_sorted := PerfMetrics._SortedCopy(render_arr)
        count := this._samples.Length
        match_max := count > 0 ? match_sorted[count] : 0.0
        render_max := count > 0 ? render_sorted[count] : 0.0
        counters := PerfMetrics.GetProcessCounters()

        delta_gdi := 0
        delta_user := 0
        delta_ws_kb := 0
        if (this.snapshots.Length > 0) {
            base := this.snapshots[1].counters
            delta_gdi := counters.gdi - base.gdi
            delta_user := counters.user - base.user
            delta_ws_kb := counters.ws_kb - base.ws_kb
        }

        return {
            count: count,
            match_p50: PerfMetrics._Percentile(match_sorted, 50),
            match_p95: PerfMetrics._Percentile(match_sorted, 95),
            match_max: match_max,
            render_p50: PerfMetrics._Percentile(render_sorted, 50),
            render_p95: PerfMetrics._Percentile(render_sorted, 95),
            render_max: render_max,
            focus_steal_count: this.focus_steal_count,
            counters: counters,
            delta_gdi: delta_gdi,
            delta_user: delta_user,
            delta_ws_kb: delta_ws_kb
        }
    }

    ExportReport(path) {
        SplitPath(path, , &dir)
        if (dir != "" && !DirExist(dir))
            DirCreate(dir)

        s := this.GetSummary()
        lines := []
        lines.Push("=== HUD Perf Report ===")
        lines.Push("time: " FormatTime(A_Now, "yyyy-MM-dd HH:mm:ss"))
        lines.Push("samples: " s.count)
        lines.Push("")
        lines.Push("[Match Latency us]")
        lines.Push("  p50: " Format("{:.1f}", s.match_p50))
        lines.Push("  p95: " Format("{:.1f}", s.match_p95))
        lines.Push("  max: " Format("{:.1f}", s.match_max))
        lines.Push("")
        lines.Push("[Render Latency us]")
        lines.Push("  p50: " Format("{:.1f}", s.render_p50))
        lines.Push("  p95: " Format("{:.1f}", s.render_p95))
        lines.Push("  max: " Format("{:.1f}", s.render_max))
        lines.Push("")
        lines.Push("[Focus Steal]")
        lines.Push("  count: " s.focus_steal_count)
        lines.Push("")
        lines.Push("[Process Counters]")
        lines.Push("  gdi: " s.counters.gdi " (delta " s.delta_gdi ")")
        lines.Push("  user: " s.counters.user " (delta " s.delta_user ")")
        lines.Push("  ws_kb: " s.counters.ws_kb " (delta " s.delta_ws_kb ")")

        text := ""
        for line in lines
            text .= line "`n"

        try {
            f := FileOpen(path, "w", "UTF-8")
            f.Write(text)
            f.Close()
        } catch {
        }
        return text
    }
}
