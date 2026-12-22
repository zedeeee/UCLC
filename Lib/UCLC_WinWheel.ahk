#Requires AutoHotkey v2.0

; Win + 滚轮监控与分发模块（无外部依赖、无全局污染）
class WinWheelMonitor {
    static notch_delta := 120
    static cooldown_ms := 200
    static idle_reset_ms := 600
    static _on_notch := ""
    static _on_delta := ""
    static _on_release := ""
    static _delta_accum := 0
    static _last_fire_tick := 0
    static _has_fired := false
    static _last_input_tick := 0
    static _session_active := false
    static _poll_fn := ""
    static _default_notch_cb := ""
    static _exit_registered := false

    static Configure(on_notch := "", cooldown_ms := 200, notch_delta := 120,
            on_delta := "", on_release := "", idle_reset_ms := 600) {
        prev := Critical("On")
        this._on_notch := on_notch
        this._on_delta := on_delta
        this._on_release := on_release
        this.cooldown_ms := Max(0, Min(2000, Integer(cooldown_ms)))
        this.notch_delta := Max(1, Min(1200, Integer(notch_delta)))
        this.idle_reset_ms := Max(100, Min(5000, Integer(idle_reset_ms)))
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
        this._poll_fn := ""
        this._default_notch_cb := ""
        this._delta_accum := 0
        this._last_fire_tick := 0
        this._has_fired := false
        this._last_input_tick := 0
        this._session_active := false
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
        this._last_fire_tick := 0
        this._has_fired := false
        this._last_input_tick := 0
        this._session_active := false
        Critical(prev)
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
        notch_cb := ""
        notch_steps := 0
        if !IsObject(delta_cb) {
            if (this._delta_accum != 0 && ((this._delta_accum > 0) != (signed_delta > 0)))
                this._delta_accum := 0
            this._delta_accum += signed_delta
            if (Abs(this._delta_accum) >= this.notch_delta) {
                if (this._delta_accum > 0)
                    steps := this._delta_accum // this.notch_delta
                else
                    steps := -((-this._delta_accum) // this.notch_delta)
                this._delta_accum -= steps * this.notch_delta
                if (this._has_fired)
                    elapsed := now - this._last_fire_tick
                else
                    elapsed := this.cooldown_ms
                if (!this._has_fired || elapsed >= this.cooldown_ms) {
                    this._last_fire_tick := now
                    this._has_fired := true
                    notch_steps := steps
                    if IsObject(this._on_notch)
                        notch_cb := this._on_notch
                    else
                        notch_cb := this._default_notch_cb
                } else {
                    ; 冷却期内的多余整格直接丢弃，并清掉同向残余防抖
                    this._delta_accum := 0
                }
            }
        }
        Critical(prev)

        if IsObject(delta_cb) {
            delta_cb.Call(signed_delta)
        } else if (notch_steps != 0 && IsObject(notch_cb)) {
            notch_cb.Call(notch_steps)
        }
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
        win_down := this.IsWinPhysicallyDown()
        idle := (A_TickCount - this._last_input_tick) >= this.idle_reset_ms
        release_cb := ""
        if !win_down {
            if IsObject(this._poll_fn) {
                try SetTimer(this._poll_fn, 0)
            }
            this._session_active := false
            this._delta_accum := 0
            release_cb := this._on_release
        } else if (idle && !IsObject(this._on_delta)) {
            ; 离散模式下按住 Win 长时间未滚动，清空陈旧残余 delta
            this._delta_accum := 0
        }
        Critical(prev)
        if IsObject(release_cb)
            release_cb.Call()
    }
}
