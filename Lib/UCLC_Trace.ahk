#Requires AutoHotkey v2.0

/**
 * 键盘输入与状态时序黑匣子 (Event Flight Recorder)
 * 采用轻量内存环形队列，零磁盘 I/O，杜绝主线程卡顿
 */
class EventFlightRecorder {
    static buffer := []
    static max_size := 500

    /**
     * 记录一条毫秒级时序事件
     * @param category 类别 (PHYS_KEY | GSD_FLOW | WIN_FOCUS | SEND_ENTER | ANOMALY)
     * @param details 详细参数
     */
    static log(category, details) {
        ts := Format("{:02}:{:02}:{:02}.{:03}", A_Hour, A_Min, A_Sec, A_MSec)
        entry := Format("[{}] [{:-10}] {}", ts, category, details)
        this.buffer.Push(entry)
        if (this.buffer.Length > this.max_size)
            this.buffer.RemoveAt(1)
    }

    /**
     * 导出当前内存中的全量 Trace 到文件
     * @param reason 导出原因 (AUTO_ANOMALY | MANUAL_KEY)
     */
    static dump(reason := "MANUAL") {
        dir := A_ScriptDir "\scratch"
        if !DirExist(dir)
            DirCreate(dir)
        file := dir "\stuck_trace.log"
        out := "============================================================`n"
        out .= "=== STUCK TRACE DUMP: " . reason . " ===`n"
        out .= "Dump Timestamp: " . A_Now . "`n"
        try {
            out .= "Active Window: " . WinGetTitle("A") . " (Class: " . WinGetClass("A") . " PID: " . WinGetPID("A") . ")`n"
        }
        out .= "Modifiers State Snapshot:`n"
        for k in ["LCtrl", "RCtrl", "LAlt", "RAlt", "LShift", "RShift", "LWin", "RWin"] {
            out .= Format("  {}: Phys={} Logic={}`n", k, GetKeyState(k, "P"), GetKeyState(k))
        }
        out .= "---------------- Chronological Events ----------------`n"
        for item in this.buffer {
            out .= item . "`n"
        }
        out .= "======================= END DUMP =======================`n`n"
        try {
            FileAppend(out, file, "UTF-8")
            Logger.tooltip("时序黑匣子已导出至 scratch\stuck_trace.log", 2000)
        }
    }
}
