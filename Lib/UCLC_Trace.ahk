#Requires AutoHotkey v2.0

/**
 * 键盘输入与状态时序黑匣子 (Event Flight Recorder)
 * 采用轻量内存环形队列，零磁盘 I/O，杜绝主线程卡顿
 */
class EventFlightRecorder {
    static buffer := []
    static max_size := 500
    static last_auto_dump_tick := 0
    static auto_dump_cooldown_ms := 10000
    static max_log_bytes := 2097152 ; 2MB 轮转阈值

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
     * @param reason 导出原因 (AUTO_ANOMALY | MANUAL_HOTKEY)
     */
    static dump(reason := "MANUAL") {
        is_auto := (reason == "AUTO_ANOMALY")
        if (is_auto) {
            now := A_TickCount
            if (this.last_auto_dump_tick > 0 && (now - this.last_auto_dump_tick) < this.auto_dump_cooldown_ms)
                return
            this.last_auto_dump_tick := now
        }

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

        primary_dir := A_ScriptDir "\scratch"
        candidate_dirs := [primary_dir]
        fallback_base := ""
        if (IsSet(AppSettings)) {
            if (AppSettings.ConfigDir != "")
                fallback_base := AppSettings.ConfigDir
            else if (AppSettings.DefaultConfigDir != "")
                fallback_base := AppSettings.DefaultConfigDir
        }
        if (fallback_base == "")
            fallback_base := A_AppData "\UCLC"
        fallback_dir := RTrim(fallback_base, "\/") . "\scratch"
        if (StrLower(fallback_dir) != StrLower(primary_dir))
            candidate_dirs.Push(fallback_dir)

        for idx, dir in candidate_dirs {
            try {
                if !DirExist(dir)
                    DirCreate(dir)
                file := dir "\stuck_trace.log"

                ; 超过 2MB 自动轮转，杜绝历史日志无限膨胀引发主线程磁盘 I/O 卡顿
                try {
                    if (FileExist(file) && FileGetSize(file) >= this.max_log_bytes) {
                        old_file := dir "\stuck_trace.old.log"
                        if FileExist(old_file)
                            FileDelete(old_file)
                        FileMove(file, old_file, 1)
                    }
                }

                FileAppend(out, file, "UTF-8")
                if (!is_auto || (IsSet(AppSettings) && AppSettings.DEBUG_I)) {
                    tip_path := (idx == 1) ? "scratch\stuck_trace.log" : file
                    Logger.tooltip("时序黑匣子已导出至 " . tip_path, 2000)
                }
                return
            } catch {
                continue
            }
        }
    }
}
