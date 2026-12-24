#Requires AutoHotkey v2.0

; Win + 滚轮监控与分发模块（无外部依赖、无全局污染）
class WinWheelMonitor {
    static notch_delta := 120
    static cooldown_ms := 260
    static idle_reset_ms := 600
    static flight_timeout_ms := 500
    static stop_clear_ms := 220
    static max_pending_steps := 16
    static _on_notch := ""
    static _on_delta := ""
    static _on_release := ""
    static _desktop_reader := ""
    static _delta_accum := 0
    static _pending_steps := 0
    static _last_fire_tick := 0
    static _has_fired := false
    static _last_input_tick := 0
    static _session_active := false
    static _in_flight := false
    static _flight_origin_id := ""
    static _flight_dir := 0
    static _flight_use_probe := false
    static _session_id := -1
    static _poll_fn := ""
    static _default_notch_cb := ""
    static _exit_registered := false

    static Configure(on_notch := "", cooldown_ms := 260, notch_delta := 120,
            on_delta := "", on_release := "", idle_reset_ms := 600,
            flight_timeout_ms := 500, stop_clear_ms := 220, desktop_reader := "") {
        prev := Critical("On")
        this._on_notch := on_notch
        this._on_delta := on_delta
        this._on_release := on_release
        this.cooldown_ms := Max(0, Min(2000, Integer(cooldown_ms)))
        this.notch_delta := Max(1, Min(1200, Integer(notch_delta)))
        this.idle_reset_ms := Max(100, Min(5000, Integer(idle_reset_ms)))
        this.flight_timeout_ms := Max(this.cooldown_ms, Min(5000, Integer(flight_timeout_ms)))
        this.stop_clear_ms := Max(0, Min(5000, Integer(stop_clear_ms)))
        this._desktop_reader := desktop_reader
        this._ensure_initialized()
        Critical(prev)
    }

    static _ensure_initialized() {
        if !this._exit_registered {
            OnExit(ObjBindMethod(this, "Dispose"))
            this._exit_registered := true
        }
        if !IsObject(this._poll_fn)
            this._poll_fn := ObjBindMethod(this, "_poll_release")
        if !IsObject(this._default_notch_cb)
            this._default_notch_cb := ObjBindMethod(this, "SendDesktopSwitchHotkey")
    }

    static Dispose(*) {
        prev := Critical("On")
        if IsObject(this._poll_fn) {
            try SetTimer(this._poll_fn, 0)
        }
        this._on_notch := ""
        this._on_delta := ""
        this._on_release := ""
        this._desktop_reader := ""
        this._poll_fn := ""
        this._default_notch_cb := ""
        this._delta_accum := 0
        this._pending_steps := 0
        this._in_flight := false
        this._flight_origin_id := ""
        this._flight_dir := 0
        this._flight_use_probe := false
        this._last_fire_tick := 0
        this._has_fired := false
        this._last_input_tick := 0
        this._session_active := false
        this._session_id := -1
        Critical(prev)
        return 0
    }

    static IsWinPhysicallyDown() {
        return GetKeyState("LWin", "P") || GetKeyState("RWin", "P")
    }

    static SendDesktopSwitchHotkey(steps) {
        if (steps == 0)
            return
        dir := (steps > 0) ? "Right" : "Left"
        ; 物理 Win 已按下时仅补 Ctrl+方向键，避免额外合成 LWin Down（兼容 LWin/RWin）
        if this.IsWinPhysicallyDown()
            SendInput("{Blind}^{" . dir . "}")
        else
            SendInput("{Blind}^#{" . dir . "}")
    }

    static ResetState() {
        prev := Critical("On")
        if IsObject(this._poll_fn) {
            try SetTimer(this._poll_fn, 0)
        }
        this._delta_accum := 0
        this._pending_steps := 0
        this._session_active := false
        this._last_input_tick := 0
        Critical(prev)
    }

    static ResetAll() {
        prev := Critical("On")
        if IsObject(this._poll_fn) {
            try SetTimer(this._poll_fn, 0)
        }
        this._delta_accum := 0
        this._pending_steps := 0
        this._in_flight := false
        this._flight_origin_id := ""
        this._flight_dir := 0
        this._flight_use_probe := false
        this._last_fire_tick := 0
        this._has_fired := false
        this._last_input_tick := 0
        this._session_active := false
        Critical(prev)
    }

    ; 读取当前虚拟桌面状态：{id, idx, count}
    static _read_desktop_state() {
        if IsObject(this._desktop_reader) {
            st := ""
            try st := this._desktop_reader.Call()
            catch
                return {id: "", idx: -1, count: 0}
            id := "", idx := -1, count := 0
            if IsObject(st) {
                if (st is Map) {
                    if st.Has("id")
                        id := st["id"]
                    if st.Has("idx")
                        idx := st["idx"]
                    if st.Has("count")
                        count := st["count"]
                } else {
                    try id := st.id
                    try idx := st.idx
                    try count := st.count
                }
            }
            try {
                return {id: ("" . id), idx: Integer(idx), count: Integer(count)}
            } catch {
                return {id: "", idx: -1, count: 0}
            }
        }
        try {
            cur_hex := ""
            try {
                cur_hex := StrUpper(Trim(RegRead("HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\VirtualDesktops", "CurrentVirtualDesktop")))
            } catch {
                cur_hex := ""
            }
            if (cur_hex == "") {
                ; 旧版 Windows 10 回退：SessionInfo\<sid>\VirtualDesktops
                sid := this._session_id
                if (sid < 0) {
                    if DllCall("ProcessIdToSessionId", "UInt", DllCall("GetCurrentProcessId", "UInt"), "UInt*", &sid := 0)
                        this._session_id := sid
                }
                cur_hex := StrUpper(Trim(RegRead("HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\SessionInfo\" . sid . "\VirtualDesktops", "CurrentVirtualDesktop")))
            }
            ids_hex := StrUpper(Trim(RegRead("HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\VirtualDesktops", "VirtualDesktopIDs")))
            count := 0
            idx := -1
            if (StrLen(ids_hex) >= 32 && Mod(StrLen(ids_hex), 32) == 0 && StrLen(cur_hex) == 32) {
                count := StrLen(ids_hex) // 32
                Loop count {
                    if (SubStr(ids_hex, (A_Index - 1) * 32 + 1, 32) == cur_hex) {
                        idx := A_Index - 1
                        break
                    }
                }
            }
            return {id: cur_hex, idx: idx, count: count}
        } catch {
            return {id: "", idx: -1, count: 0}
        }
    }

    ; 判断单次切换是否完成；完成则释放 in_flight
    static _evaluate_flight_done(now, state) {
        if !this._in_flight
            return
        elapsed := now - this._last_fire_tick
        done := false
        if this._flight_use_probe {
            state_id := IsObject(state) ? state.id : ""
            if (elapsed >= this.cooldown_ms && state_id != "" && this._flight_origin_id != "" && state_id != this._flight_origin_id)
                done := true
            else if (elapsed >= this.flight_timeout_ms)
                done := true
        } else {
            if (elapsed >= this.cooldown_ms)
                done := true
        }
        if done {
            this._in_flight := false
            this._flight_origin_id := ""
            this._flight_dir := 0
            this._flight_use_probe := false
        }
    }

    ; 在 Critical 内准备一步切换，回调由调用方在 Critical 外执行
    static _prepare_dispatch(now, state, use_desktop_probe) {
        if (this._in_flight || this._pending_steps == 0)
            return ""
        dir := (this._pending_steps > 0) ? 1 : -1
        if (use_desktop_probe && IsObject(state) && state.count > 0 && state.idx >= 0) {
            if ((dir < 0 && state.idx <= 0) || (dir > 0 && state.idx >= state.count - 1)) {
                ; 已到桌面边界：清空队列并放弃发送
                this._pending_steps := 0
                this._delta_accum := 0
                return ""
            }
            max_dist := (dir > 0) ? (state.count - 1 - state.idx) : state.idx
            if (Abs(this._pending_steps) > max_dist)
                this._pending_steps := dir * max_dist
        }
        this._pending_steps -= dir
        this._in_flight := true
        this._flight_dir := dir
        this._last_fire_tick := now
        this._has_fired := true
        state_id := IsObject(state) ? state.id : ""
        if (use_desktop_probe && state_id != "") {
            this._flight_origin_id := state_id
            this._flight_use_probe := true
        } else {
            this._flight_origin_id := ""
            this._flight_use_probe := false
        }
        cb := IsObject(this._on_notch) ? this._on_notch : this._default_notch_cb
        return {cb: cb, step: dir}
    }

    static Handle(direction, raw_delta := 120) {
        if !this.IsWinPhysicallyDown()
            return
        dir := (direction >= 0) ? 1 : -1
        abs_delta := Abs(Integer(raw_delta))
        if (abs_delta == 0)
            abs_delta := this.notch_delta
        signed_delta := dir * abs_delta

        prev := Critical("On")
        this._ensure_initialized()
        now := A_TickCount
        this._last_input_tick := now
        if !this._session_active {
            this._session_active := true
            SetTimer(this._poll_fn, 16)
        }

        delta_cb := this._on_delta
        if IsObject(delta_cb) {
            ; 连续模式保持原有行为
            Critical(prev)
            delta_cb.Call(signed_delta)
            return
        }

        ; 离散模式：先计算本事件是否会产生整格（暂不修改累积值）
        temp_accum := (this._delta_accum != 0 && ((this._delta_accum > 0) != (signed_delta > 0))) ? 0 : this._delta_accum
        would_notch := (Abs(temp_accum + signed_delta) >= this.notch_delta)
        use_desktop_probe := (!IsObject(this._on_notch) || IsObject(this._desktop_reader))
        need_read := use_desktop_probe && ((this._in_flight && (now - this._last_fire_tick) >= this.cooldown_ms)
            || (!this._in_flight && would_notch))
        Critical(prev)

        state := ""
        if need_read
            state := this._read_desktop_state()

        ; 解锁读取后重新进入临界区，二次校验状态
        disp := ""
        prev := Critical("On")
        now := A_TickCount
        if (!this.IsWinPhysicallyDown() || IsObject(this._on_delta)) {
            Critical(prev)
            return
        }
        this._evaluate_flight_done(now, state)
        if this._in_flight {
            ; 仍在切换飞行中：完全丢弃本次输入，避免形成隐藏积压
            this._delta_accum := 0
            this._pending_steps := 0
            Critical(prev)
            return
        }
        if (this._delta_accum != 0 && ((this._delta_accum > 0) != (signed_delta > 0)))
            this._delta_accum := 0
        this._delta_accum += signed_delta
        if (Abs(this._delta_accum) >= this.notch_delta) {
            if (this._delta_accum > 0)
                steps := this._delta_accum // this.notch_delta
            else
                steps := -((-this._delta_accum) // this.notch_delta)
            this._delta_accum -= steps * this.notch_delta
            if (steps != 0) {
                use_probe_now := (!IsObject(this._on_notch) || IsObject(this._desktop_reader))
                this._pending_steps := (steps > 0) ? 1 : -1
                disp := this._prepare_dispatch(now, state, use_probe_now)
                this._pending_steps := 0
            }
        }
        Critical(prev)

        if IsObject(disp) && IsObject(disp.cb)
            disp.cb.Call(disp.step)
    }

    static _poll_release(*) {
        prev := Critical("On")
        if !this._session_active {
            if IsObject(this._poll_fn) {
                try SetTimer(this._poll_fn, 0)
            }
            Critical(prev)
            return
        }
        if !this.IsWinPhysicallyDown() {
            if IsObject(this._poll_fn) {
                try SetTimer(this._poll_fn, 0)
            }
            this._session_active := false
            this._delta_accum := 0
            this._pending_steps := 0
            ; 保留 in_flight / 飞行态，防止快速松按叠加新一轮切换
            release_cb := this._on_release
            Critical(prev)
            if IsObject(release_cb)
                release_cb.Call()
            return
        }
        if !IsObject(this._on_delta) {
            now := A_TickCount
            input_idle := now - this._last_input_tick
            if (input_idle >= this.idle_reset_ms)
                this._delta_accum := 0
            if (input_idle >= this.stop_clear_ms)
                this._pending_steps := 0
        }
        Critical(prev)
    }
}
