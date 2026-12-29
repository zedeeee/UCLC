#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

#Include "..\..\src\kernel\ModuleHost.ahk"

; Offline unit tests for UclcEventBus and UclcModuleHost (Phase 1A-2).
; Zero GUI, zero MsgBox, zero external dependencies.

OnError(_TestOnError)

g_passed := 0
g_failed := 0

_RunAllTests()
FileAppend(Format("[SUMMARY] test_module_host: {} passed, {} failed`n", g_passed, g_failed), "*", "UTF-8")
ExitApp(g_failed > 0 ? 1 : 0)

AssertTrue(cond, msg) {
    global g_passed, g_failed
    if (cond) {
        g_passed += 1
    } else {
        g_failed += 1
        FileAppend("[FAIL] " . msg . "`n", "*", "UTF-8")
    }
}

AssertEq(actual, expected, msg) {
    global g_passed, g_failed
    if (Type(actual) == Type(expected) && actual == expected) {
        g_passed += 1
    } else {
        g_failed += 1
        FileAppend(Format("[FAIL] {} (expected='{}' [{}], actual='{}' [{}])`n", msg, String(expected), Type(expected), String(actual), Type(actual)), "*", "UTF-8")
    }
}

AssertThrows(fn, msg, expected_type := "Error") {
    global g_passed, g_failed
    threw := false
    matched_type := false
    actual_type := ""
    try {
        fn()
    } catch Error as caught_err {
        threw := true
        actual_type := Type(caught_err)
        matched_type := (expected_type == "Error") || (actual_type == expected_type)
    }
    if (threw && matched_type) {
        g_passed += 1
    } else if (!threw) {
        g_failed += 1
        FileAppend("[FAIL] " . msg . " (did not throw)`n", "*", "UTF-8")
    } else {
        g_failed += 1
        FileAppend(Format("[FAIL] {} (expected throw {}, got {})`n", msg, expected_type, actual_type), "*", "UTF-8")
    }
}

AssertArrayEq(actual, expected, msg) {
    if !(actual is Array) || !(expected is Array) {
        AssertTrue(false, msg . " (both must be Arrays)")
        return
    }
    AssertEq(actual.Length, expected.Length, msg . " length")
    min_len := Min(actual.Length, expected.Length)
    loop min_len {
        idx := A_Index
        AssertEq(actual[idx], expected[idx], Format("{} [{}]", msg, idx))
    }
}

_TestOnError(err, mode) {
    msg := "[ERROR] "
    try {
        msg .= String(err.Message)
    } catch Error as fmt_err {
        msg .= "unknown error"
    }
    FileAppend(msg . "`n", "*", "UTF-8")
    ExitApp(1)
    return 1
}

; =============================================================================
; Test fixtures & mock modules
; =============================================================================

class FunctorListener {
    received := ""

    __New() {
        this.received := []
    }

    Call(payload) {
        this.received.Push(payload)
    }
}

class MockModule extends IModule {
    _manifest := ""
    _log := ""
    _init_ctx := ""
    _init_throw := ""
    _start_throw := ""
    _stop_throw := ""
    _start_return := ""
    _stop_return := ""
    _cfg_throw := ""
    _cfg_return := ""
    _page_val := ""
    _page_throw := ""
    _cmd_throw := ""
    _running := false
    _init_count := 0
    _start_count := 0
    _stop_count := 0
    _cfg_history := ""

    __New(manifest, call_log := "", opts := "") {
        this._manifest := manifest
        this._log := IsObject(call_log) ? call_log : []
        this._cfg_history := []
        if IsObject(opts) {
            if HasProp(opts, "init_throw")
                this._init_throw := opts.init_throw
            if HasProp(opts, "start_throw")
                this._start_throw := opts.start_throw
            if HasProp(opts, "stop_throw")
                this._stop_throw := opts.stop_throw
            if HasProp(opts, "start_return")
                this._start_return := opts.start_return
            if HasProp(opts, "stop_return")
                this._stop_return := opts.stop_return
            if HasProp(opts, "cfg_throw")
                this._cfg_throw := opts.cfg_throw
            if HasProp(opts, "cfg_return")
                this._cfg_return := opts.cfg_return
            if HasProp(opts, "page_val")
                this._page_val := opts.page_val
            if HasProp(opts, "page_throw")
                this._page_throw := opts.page_throw
            if HasProp(opts, "cmd_throw")
                this._cmd_throw := opts.cmd_throw
        }
    }

    _Id() {
        if (this._manifest is Map)
            return this._manifest["id"]
        return this._manifest.id
    }

    Manifest() {
        return this._manifest
    }

    Init(ctx) {
        this._init_count += 1
        this._init_ctx := ctx
        this._log.Push("init:" . this._Id())
        if (this._init_throw != "")
            throw Error(this._init_throw, -1)
    }

    Start() {
        this._start_count += 1
        this._log.Push("start:" . this._Id())
        if (this._start_throw != "")
            throw Error(this._start_throw, -1)
        if (this._start_return != "") {
            if IsObject(this._start_return) && HasProp(this._start_return, "ok") && this._start_return.ok
                this._running := true
            return this._start_return
        }
        this._running := true
        return { ok: true, message: "started:" . this._Id() }
    }

    Stop() {
        this._stop_count += 1
        this._log.Push("stop:" . this._Id())
        if (this._stop_throw != "")
            throw Error(this._stop_throw, -1)
        if (this._stop_return != "") {
            if IsObject(this._stop_return) && HasProp(this._stop_return, "ok") && this._stop_return.ok
                this._running := false
            return this._stop_return
        }
        this._running := false
        return { ok: true, message: "stopped:" . this._Id() }
    }

    GetStatus() {
        return {
            state: this._running ? "running" : "stopped",
            running: this._running,
            message: "status:" . this._Id()
        }
    }

    OnConfigChanged(module_cfg) {
        this._log.Push("cfg:" . this._Id())
        if (this._cfg_throw != "")
            throw Error(this._cfg_throw, -1)
        this._cfg_history.Push(module_cfg)
        if (this._cfg_return != "")
            return this._cfg_return
    }

    GetSettingsPage() {
        if (this._page_throw != "")
            throw Error(this._page_throw, -1)
        return this._page_val
    }

    OnCommand(cmd, args := "") {
        if (this._cmd_throw != "")
            throw Error(this._cmd_throw, -1)
        return { id: this._Id(), cmd: cmd, args: args }
    }
}

class MinimalDuckModule {
    _id := ""
    _running := false

    __New(id) {
        this._id := id
    }

    Manifest() {
        return Map("id", this._id, "name", "Minimal " . this._id, "kind", "trigger")
    }

    Init(ctx) {
    }

    Start() {
        this._running := true
    }

    Stop() {
        this._running := false
    }

    GetStatus() {
        return { state: this._running ? "running" : "stopped", running: this._running, message: "" }
    }
}

class IncompleteIModule extends IModule {
    Manifest() {
        return { id: "incomplete", name: "Incomplete", kind: "resident" }
    }
    Init(ctx) {
    }
    Start() {
    }
    ; Deliberately omits Stop() and GetStatus()
}

class MissingStartModule {
    Manifest() {
        return { id: "no_start", name: "No Start", kind: "resident" }
    }
    Init(ctx) {
    }
    Stop() {
    }
    GetStatus() {
        return { state: "stopped", running: false, message: "" }
    }
}

class ThrowingManifestModule {
    Manifest() {
        throw Error("manifest exploded", -1)
    }
    Init(ctx) {
    }
    Start() {
    }
    Stop() {
    }
    GetStatus() {
        return { state: "stopped", running: false, message: "" }
    }
}

; =============================================================================
; Main test suite
; =============================================================================

_RunAllTests() {
    _TestEventBus()
    _TestHostContractValidation()
    _TestHostTopologicalLifecycle()
    _TestHostMissingDepAndCycles()
    _TestHostErrorIsolation()
    _TestHostConfigPagesCommandsAndEvents()
}

; -----------------------------------------------------------------------------
; 1. UclcEventBus tests
; -----------------------------------------------------------------------------
_TestEventBus() {
    bus := UclcEventBus()

    ; Input validation
    AssertThrows(() => bus.Subscribe("", (p) => 0), "EventBus rejects empty topic", "ValueError")
    AssertThrows(() => bus.Subscribe("   ", (p) => 0), "EventBus rejects whitespace-only topic", "ValueError")
    AssertThrows(() => bus.Subscribe(123, (p) => 0), "EventBus rejects non-string topic", "ValueError")
    AssertThrows(() => bus.Subscribe("a", ""), "EventBus rejects empty callback", "ValueError")
    AssertThrows(() => bus.Subscribe("a", 42), "EventBus rejects integer callback", "ValueError")
    AssertThrows(() => bus.Subscribe("a", {}), "EventBus rejects non-callable object", "ValueError")
    AssertThrows(() => bus.Publish(""), "EventBus Publish rejects empty topic", "ValueError")
    AssertThrows(() => bus.Publish("*"), "EventBus Publish rejects wildcard '*' topic", "ValueError")
    AssertThrows(() => bus.ListenerCount(99), "EventBus ListenerCount rejects non-string topic", "ValueError")

    ; Subscribe, Publish, ordering, topic isolation, ListenerCount
    seen_a := []
    seen_b := []
    t1 := bus.Subscribe("alpha", (p) => seen_a.Push("1:" . p))
    t2 := bus.Subscribe("alpha", (p) => seen_a.Push("2:" . p))
    t3 := bus.Subscribe("beta", (p) => seen_b.Push("b:" . p))

    AssertTrue(t1 is Integer && t2 > t1 && t3 > t2, "Subscribe returns monotonically increasing integer tokens")
    AssertEq(bus.ListenerCount(), 3, "ListenerCount() returns total across all topics")
    AssertEq(bus.ListenerCount("alpha"), 2, "ListenerCount('alpha') == 2")
    AssertEq(bus.ListenerCount("beta"), 1, "ListenerCount('beta') == 1")
    AssertEq(bus.ListenerCount("missing"), 0, "ListenerCount('missing') == 0")

    res_a := bus.Publish("alpha", "hello")
    AssertEq(res_a.delivered, 2, "Publish('alpha') delivers to 2 listeners")
    AssertEq(res_a.errors.Length, 0, "Publish('alpha') reports 0 errors")
    AssertArrayEq(seen_a, ["1:hello", "2:hello"], "Publish invokes listeners in registration order")
    AssertEq(seen_b.Length, 0, "Topic isolation: beta listener not invoked for alpha")

    ; Functor object subscriber & ObjBindMethod subscriber
    functor := FunctorListener()
    tf := bus.Subscribe("functor.topic", functor)
    bound_rec := FunctorListener()
    tb := bus.Subscribe("functor.topic", ObjBindMethod(bound_rec, "Call"))
    res_f := bus.Publish("functor.topic", "倒圆角")
    AssertEq(res_f.delivered, 2, "Functor and ObjBindMethod listeners both receive event")
    AssertArrayEq(functor.received, ["倒圆角"], "Functor preserves UTF-8 payload")
    AssertArrayEq(bound_rec.received, ["倒圆角"], "ObjBindMethod preserves UTF-8 payload")
    AssertTrue(bus.Unsubscribe(tf), "Unsubscribe functor token succeeds")
    AssertTrue(bus.Unsubscribe(tb), "Unsubscribe ObjBindMethod token succeeds")

    ; Unsubscribe edge cases
    AssertTrue(bus.Unsubscribe(t1), "Unsubscribe existing token returns true")
    AssertTrue(!bus.Unsubscribe(t1), "Unsubscribe already-removed token returns false")
    AssertTrue(!bus.Unsubscribe(999999), "Unsubscribe unknown token returns false")
    AssertTrue(!bus.Unsubscribe("not-an-int"), "Unsubscribe non-integer returns false")
    AssertTrue(!bus.Unsubscribe({}), "Unsubscribe object returns false")
    AssertEq(bus.ListenerCount("alpha"), 1, "ListenerCount('alpha') == 1 after unsubscribe")

    seen_a := []
    res_a2 := bus.Publish("alpha", "next")
    AssertEq(res_a2.delivered, 1, "Only remaining subscriber receives event after unsubscribe")
    AssertArrayEq(seen_a, ["2:next"], "Remaining subscriber payload matches")

    ; Self-unsubscribe during Publish + newly-subscribed during Publish snapshot safety
    bus.Clear()
    AssertEq(bus.ListenerCount(), 0, "Clear() resets all listeners")

    self_log := []
    self_tok := 0
    late_tok := 0
    self_tok := bus.Subscribe("reenter", (p) => (
        self_log.Push("first:" . p),
        bus.Unsubscribe(self_tok),
        late_tok := bus.Subscribe("reenter", (p2) => self_log.Push("late:" . p2))
    ))
    bus.Subscribe("reenter", (p) => self_log.Push("second:" . p))

    r1 := bus.Publish("reenter", "v1")
    AssertEq(r1.delivered, 2, "Self-unsubscribe during Publish still delivers to second snapshotted listener")
    AssertArrayEq(self_log, ["first:v1", "second:v1"], "Newly added listener does not fire during in-progress Publish")
    AssertTrue(late_tok > 0, "Late subscriber registered during Publish")

    self_log := []
    r2 := bus.Publish("reenter", "v2")
    AssertEq(r2.delivered, 2, "Next Publish delivers to second and newly-added late subscriber")
    AssertArrayEq(self_log, ["second:v2", "late:v2"], "Self-unsubscribed listener no longer fires")

    ; Cross-unsubscribe during Publish skips unsubscribed peer
    bus.Clear()
    cross_log := []
    peer_tok := 0
    bus.Subscribe("cross", (p) => (cross_log.Push("killer"), bus.Unsubscribe(peer_tok)))
    peer_tok := bus.Subscribe("cross", (p) => cross_log.Push("victim"))
    bus.Subscribe("cross", (p) => cross_log.Push("survivor"))
    rc := bus.Publish("cross", "")
    AssertEq(rc.delivered, 2, "Cross-unsubscribed listener is skipped cleanly")
    AssertArrayEq(cross_log, ["killer", "survivor"], "Killer and survivor execute; victim skipped")

    ; Wildcard "*" + Exception isolation
    bus.Clear()
    iso_log := []
    wc_log := []
    bad_tok := bus.Subscribe("fault", (p) => _ThrowMsg("listener-1-boom"))
    bus.Subscribe("fault", (p) => iso_log.Push("ok2:" . p))
    bus.Subscribe("*", (topic, payload) => wc_log.Push(topic . "=" . payload))
    bad_wc_tok := bus.Subscribe("*", (topic, payload) => _ThrowMsg("wildcard-boom"))

    AssertEq(bus.ListenerCount("*"), 2, "ListenerCount('*') == 2")
    res_iso := bus.Publish("fault", "payload42")
    AssertEq(res_iso.delivered, 2, "Exception isolation: 2 healthy listeners (1 exact + 1 wildcard) succeed")
    AssertEq(res_iso.errors.Length, 2, "Exception isolation: 2 errors captured")
    AssertEq(res_iso.errors[1].token, bad_tok, "Error #1 records failing exact token")
    AssertEq(res_iso.errors[1].topic, "fault", "Error #1 records published topic")
    AssertEq(res_iso.errors[1].message, "listener-1-boom", "Error #1 records exception message")
    AssertEq(res_iso.errors[2].token, bad_wc_tok, "Error #2 records failing wildcard token")
    AssertEq(res_iso.errors[2].topic, "fault", "Error #2 records published topic")
    AssertEq(res_iso.errors[2].message, "wildcard-boom", "Error #2 records wildcard message")
    AssertArrayEq(iso_log, ["ok2:payload42"], "Subsequent exact listener still received payload")
    AssertArrayEq(wc_log, ["fault=payload42"], "Wildcard listener received (topic, payload)")

    ; Clear inside Publish aborts remaining snapshotted listeners safely
    bus.Clear()
    clr_log := []
    bus.Subscribe("wipe", (p) => (clr_log.Push("clearing"), bus.Clear()))
    bus.Subscribe("wipe", (p) => clr_log.Push("should-not-run"))
    rw := bus.Publish("wipe", "")
    AssertEq(rw.delivered, 1, "Clear() inside Publish stops remaining listeners")
    AssertArrayEq(clr_log, ["clearing"], "Only clearing listener ran")
    AssertEq(bus.ListenerCount(), 0, "Bus empty after Clear()")
}

_ThrowMsg(msg) {
    throw Error(msg, -1)
}

; -----------------------------------------------------------------------------
; 2. UclcModuleHost contract validation tests
; -----------------------------------------------------------------------------
_TestHostContractValidation() {
    host := UclcModuleHost()
    AssertTrue(host.bus is UclcEventBus, "ModuleHost auto-creates UclcEventBus when omitted")

    ; Reject bad module shapes
    AssertThrows(() => host.Register("not-an-object"), "Register rejects String", "ValueError")
    AssertThrows(() => host.Register(123), "Register rejects Integer", "ValueError")
    AssertThrows(() => host.Register({}), "Register rejects empty object missing methods", "ValueError")
    AssertThrows(() => host.Register(MissingStartModule()), "Register rejects module missing Start()", "ValueError")
    AssertThrows(() => host.Register(IncompleteIModule()), "Register rejects unoverridden IModule subclass", "ValueError")
    AssertThrows(() => host.Register(ThrowingManifestModule()), "Register wraps Manifest() exception as ValueError", "ValueError")

    ; Reject invalid manifests
    bad_manifests := [
        "not-an-object",
        { name: "No ID", kind: "resident" },
        { id: "", name: "Empty ID", kind: "resident" },
        { id: "Upper_Case", name: "Upper", kind: "resident" },
        { id: "bad space", name: "Space", kind: "resident" },
        { id: "bad/slash", name: "Slash", kind: "resident" },
        { id: "good.id", name: "", kind: "resident" },
        { id: "good.id", name: "   ", kind: "resident" },
        { id: "good.id", name: "Good", kind: "invalid_kind" },
        { id: "good.id", name: "Good", kind: "Resident" },
        { id: "good.id", name: "Good", kind: "resident", default_enabled: "true" },
        { id: "good.id", name: "Good", kind: "resident", requires: "not-an-array" },
        { id: "good.id", name: "Good", kind: "resident", requires: ["BAD_DEP"] },
        { id: "good.id", name: "Good", kind: "resident", description: 123 }
    ]
    for idx, bm in bad_manifests {
        m := MockModule(bm)
        AssertThrows(() => host.Register(m), Format("Register rejects invalid manifest #{}", idx), "ValueError")
    }

    ; Valid registrations (Object manifest, Map manifest, duck-typed minimal module)
    m_res := MockModule({ id: "core.a-1_z", name: "Core A", kind: "resident", description: "desc A" })
    m_hyb := MockModule(Map("id", "core.b", "name", "Core B", "kind", "hybrid", "default_enabled", true, "requires", ["core.a-1_z", "core.a-1_z"]))
    m_duck := MinimalDuckModule("duck.c")

    norm_a := host.Register(m_res)
    norm_b := host.Register(m_hyb)
    norm_c := host.Register(m_duck)

    AssertEq(norm_a.id, "core.a-1_z", "Register returns normalized manifest id")
    AssertEq(norm_a.default_enabled, false, "default_enabled defaults to false")
    AssertEq(norm_a.requires.Length, 0, "requires defaults to empty Array")
    AssertEq(norm_b.default_enabled, true, "Map manifest default_enabled true preserved")
    AssertArrayEq(norm_b.requires, ["core.a-1_z"], "Duplicate entries in requires are deduplicated")
    AssertEq(norm_c.kind, "trigger", "Duck-typed module without extending IModule is accepted")

    AssertTrue(host.Has("core.a-1_z"), "Has() returns true for registered id")
    AssertTrue(!host.Has("nonexistent"), "Has() returns false for unknown id")
    AssertTrue(host.Get("core.a-1_z") == m_res, "Get() returns registered module instance")
    AssertEq(host.Get("nonexistent"), "", "Get() returns empty string for unknown id")
    AssertEq(host.GetState("core.a-1_z"), "registered", "Initial module state is 'registered'")

    ; Duplicate id rejected
    AssertThrows(() => host.Register(MockModule({ id: "core.a-1_z", name: "Dup", kind: "resident" })), "Register rejects duplicate id", "ValueError")

    ; ListManifests returns defensive clones
    manifests := host.ListManifests()
    AssertEq(manifests.Length, 3, "ListManifests returns all 3 manifests")
    manifests[2].requires.Push("tampered")
    manifests_again := host.ListManifests()
    AssertEq(manifests_again[2].requires.Length, 1, "Mutating ListManifests result does not mutate host state")
}

; -----------------------------------------------------------------------------
; 3. Topological dependency order, read-only ctx, SyncEnabled & ShutdownAll
; -----------------------------------------------------------------------------
_TestHostTopologicalLifecycle() {
    bus := UclcEventBus()
    svc := Map("rpc", "mock-rpc-service")
    host := UclcModuleHost(bus, svc)
    call_log := []

    ; Register intentionally OUT OF dependency order: C -> B -> A
    mod_c := MockModule({ id: "mod.c", name: "Mod C", kind: "hybrid", default_enabled: true, requires: ["mod.b"] }, call_log)
    mod_b := MockModule({ id: "mod.b", name: "Mod B", kind: "resident", default_enabled: true, requires: ["mod.a"] }, call_log)
    mod_a := MockModule({ id: "mod.a", name: "Mod A", kind: "resident", default_enabled: false }, call_log)
    mod_d := MockModule({ id: "mod.d", name: "Mod D", kind: "trigger", default_enabled: false }, call_log)

    host.Register(mod_c)
    host.Register(mod_b)
    host.Register(mod_a)
    host.Register(mod_d)

    ; InitAll executes in topological order: A -> B -> C (D independent after)
    cfg_map := Map(
        "mod.a", { threshold: 10 },
        "mod.b", { mode: "fast" }
    )
    init_res := host.InitAll(cfg_map)
    AssertTrue(init_res.ok, "InitAll succeeds on valid DAG")
    AssertEq(init_res.errors.Length, 0, "InitAll reports 0 errors")
    AssertArrayEq(init_res.initialized, ["mod.a", "mod.d", "mod.b", "mod.c"], "InitAll follows topological order with registration tie-break")
    AssertEq(host.GetState("mod.a"), "initialized", "State transitions to 'initialized' after InitAll")

    ; Verify read-only ctx contents and immutability
    ctx_a := mod_a._init_ctx
    AssertTrue(ctx_a.host == host, "ctx.host matches host instance")
    AssertTrue(ctx_a.bus == bus, "ctx.bus matches host bus")
    AssertTrue(ctx_a.services == svc, "ctx.services matches host services")
    AssertEq(ctx_a.config.threshold, 10, "ctx.config receives module-specific config slice")
    AssertTrue(mod_c._init_ctx.config is Map && mod_c._init_ctx.config.Count == 0, "Unconfigured module receives empty Map config")
    AssertThrows(() => (ctx_a.host := ""), "ctx.host is read-only")
    AssertThrows(() => (ctx_a.bus := ""), "ctx.bus is read-only")
    AssertThrows(() => (ctx_a.services := ""), "ctx.services is read-only")
    AssertThrows(() => (ctx_a.config := ""), "ctx.config is read-only")
    AssertThrows(() => (ctx_a.injected := 1), "ctx rejects setting new properties")

    ; StartModule enforces requires are running
    bad_start := host.StartModule("mod.b")
    AssertTrue(!bad_start.ok, "StartModule('mod.b') rejected when dependency 'mod.a' is not running")
    AssertEq(host.GetState("mod.b"), "error", "Failed dependency precondition sets state to 'error'")

    ; SyncEnabled starts A, B, C in dependency order (overrides mod.a default_enabled=false)
    call_log.Length := 0
    sync1 := host.SyncEnabled(Map("mod.a", true))
    AssertTrue(sync1.ok, "SyncEnabled succeeds when A, B, C enabled")
    AssertArrayEq(sync1.started, ["mod.a", "mod.b", "mod.c"], "SyncEnabled starts A then B then C")
    AssertEq(sync1.stopped.Length, 0, "SyncEnabled stops 0 modules initially")
    AssertArrayEq(call_log, ["start:mod.a", "start:mod.b", "start:mod.c"], "Actual Start() call sequence is A -> B -> C")
    AssertEq(host.GetState("mod.a"), "running", "mod.a is running")
    AssertEq(host.GetState("mod.b"), "running", "mod.b is running")
    AssertEq(host.GetState("mod.c"), "running", "mod.c is running")
    AssertEq(host.GetState("mod.d"), "initialized", "mod.d remains not running (default_enabled=false)")

    ; StartModule idempotency
    prev_starts := mod_a._start_count
    idem := host.StartModule("mod.a")
    AssertTrue(idem.ok, "StartModule on already running module returns ok")
    AssertEq(mod_a._start_count, prev_starts, "Idempotent StartModule does not invoke Start() twice")

    ; SyncEnabled stops disabled modules in reverse dependency order and starts newly enabled D
    call_log.Length := 0
    sync2 := host.SyncEnabled(Map("mod.a", true, "mod.b", false, "mod.c", false, "mod.d", true))
    AssertTrue(sync2.ok, "SyncEnabled mixed stop/start succeeds")
    AssertArrayEq(sync2.stopped, ["mod.c", "mod.b"], "SyncEnabled stops C then B in reverse dependency order")
    AssertArrayEq(sync2.started, ["mod.d"], "SyncEnabled starts newly enabled D")
    AssertArrayEq(call_log, ["stop:mod.c", "stop:mod.b", "start:mod.d"], "SyncEnabled stops disabled before starting enabled")

    ; Re-enable B and C, then verify ShutdownAll stops in exact reverse dependency/registration order
    host.SyncEnabled(Map("mod.a", true, "mod.b", true, "mod.c", true, "mod.d", true))
    call_log.Length := 0
    shut := host.ShutdownAll()
    AssertTrue(shut.ok, "ShutdownAll succeeds cleanly")
    AssertArrayEq(shut.stopped, ["mod.c", "mod.b", "mod.d", "mod.a"], "ShutdownAll stops in reverse dependency/registration order")
    AssertArrayEq(call_log, ["stop:mod.c", "stop:mod.b", "stop:mod.d", "stop:mod.a"], "Actual Stop() calls match reverse order")
    AssertEq(host.GetState("mod.a"), "stopped", "mod.a state is 'stopped'")
    AssertEq(host.GetState("mod.b"), "stopped", "mod.b state is 'stopped'")
    AssertEq(host.GetState("mod.c"), "stopped", "mod.c state is 'stopped'")
    AssertEq(host.GetState("mod.d"), "stopped", "mod.d state is 'stopped'")

    ; Unknown module StartModule / StopModule fail safely without throwing
    unk_start := host.StartModule("ghost")
    unk_stop := host.StopModule("ghost")
    AssertTrue(!unk_start.ok, "StartModule unknown id returns ok=false")
    AssertTrue(!unk_stop.ok, "StopModule unknown id returns ok=false")
}

; -----------------------------------------------------------------------------
; 4. Missing dependency rejection & cycle detection
; -----------------------------------------------------------------------------
_TestHostMissingDepAndCycles() {
    ; Missing dependency + transitive dependent + healthy sibling
    host1 := UclcModuleHost()
    host1.Register(MockModule({ id: "healthy", name: "Healthy", kind: "resident", default_enabled: true }))
    host1.Register(MockModule({ id: "broken", name: "Broken", kind: "resident", default_enabled: true, requires: ["ghost.dep"] }))
    host1.Register(MockModule({ id: "child_of_broken", name: "Child", kind: "resident", default_enabled: true, requires: ["broken"] }))

    init1 := host1.InitAll()
    AssertTrue(!init1.ok, "InitAll reports ok=false when missing dependency exists")
    AssertArrayEq(init1.initialized, ["healthy"], "Healthy sibling still initializes despite missing dep")
    AssertEq(host1.GetState("healthy"), "initialized", "Healthy state is initialized")
    AssertEq(host1.GetState("broken"), "error", "Module with missing dep marked 'error'")
    AssertEq(host1.GetState("child_of_broken"), "error", "Transitive dependent of missing dep marked 'error'")
    AssertTrue(InStr(host1.GetLastError("broken"), "ghost.dep") > 0, "Missing dep error names missing module")

    sync1 := host1.SyncEnabled()
    AssertTrue(!sync1.ok, "SyncEnabled reports ok=false when desired module has missing dep")
    AssertArrayEq(sync1.started, ["healthy"], "SyncEnabled still starts healthy module")
    AssertEq(host1.GetState("healthy"), "running", "Healthy module reaches running state")
    AssertEq(host1.GetState("broken"), "error", "Broken module remains in error state")

    ; 2-node cycle + self-cycle + healthy sibling
    host2 := UclcModuleHost()
    host2.Register(MockModule({ id: "cyc.a", name: "Cyc A", kind: "resident", default_enabled: true, requires: ["cyc.b"] }))
    host2.Register(MockModule({ id: "cyc.b", name: "Cyc B", kind: "resident", default_enabled: true, requires: ["cyc.a"] }))
    host2.Register(MockModule({ id: "self.cyc", name: "Self Cyc", kind: "resident", default_enabled: true, requires: ["self.cyc"] }))
    host2.Register(MockModule({ id: "ok.mod", name: "OK", kind: "resident", default_enabled: true }))

    init2 := host2.InitAll()
    AssertTrue(!init2.ok, "InitAll detects cycles without crashing")
    AssertArrayEq(init2.initialized, ["ok.mod"], "Non-cyclic module initializes cleanly")
    AssertEq(host2.GetState("cyc.a"), "error", "cyc.a marked 'error'")
    AssertEq(host2.GetState("cyc.b"), "error", "cyc.b marked 'error'")
    AssertEq(host2.GetState("self.cyc"), "error", "self.cyc marked 'error'")
    AssertTrue(InStr(host2.GetLastError("cyc.a"), "Circular") > 0, "cyc.a error mentions Circular dependency")
    AssertTrue(InStr(host2.GetLastError("self.cyc"), "Circular") > 0, "self.cyc error mentions Circular dependency")

    sync2 := host2.SyncEnabled()
    AssertTrue(!sync2.ok, "SyncEnabled reports error for cyclic enabled modules")
    AssertArrayEq(sync2.started, ["ok.mod"], "SyncEnabled starts non-cyclic module")
    AssertEq(host2.GetState("ok.mod"), "running", "Non-cyclic module is running")
}

; -----------------------------------------------------------------------------
; 5. Error isolation in Init(), Start(), and Stop()
; -----------------------------------------------------------------------------
_TestHostErrorIsolation() {
    ; Init error isolation + downstream propagation
    host_init := UclcModuleHost()
    host_init.Register(MockModule({ id: "bad.init", name: "Bad Init", kind: "resident" }, "", { init_throw: "init-boom" }))
    host_init.Register(MockModule({ id: "dep.on.bad", name: "Dep Bad", kind: "resident", requires: ["bad.init"] }))
    host_init.Register(MockModule({ id: "good.init", name: "Good Init", kind: "resident" }))

    r_init := host_init.InitAll()
    AssertTrue(!r_init.ok, "InitAll reports ok=false when a module throws in Init()")
    AssertArrayEq(r_init.initialized, ["good.init"], "Healthy module initializes despite sibling Init() throw")
    AssertEq(host_init.GetState("bad.init"), "error", "Throwing Init() module marked 'error'")
    AssertEq(host_init.GetLastError("bad.init"), "init-boom", "Throwing Init() captures error message")
    AssertEq(host_init.GetState("dep.on.bad"), "error", "Dependent of failed-init module marked 'error'")
    AssertTrue(!host_init.StartModule("bad.init").ok, "StartModule rejects module that failed Init()")

    ; Start error isolation (both throw and { ok: false })
    host_start := UclcModuleHost()
    host_start.Register(MockModule({ id: "s.throw", name: "S Throw", kind: "resident", default_enabled: true }, "", { start_throw: "start-boom" }))
    host_start.Register(MockModule({ id: "s.false", name: "S False", kind: "resident", default_enabled: true }, "", { start_return: { ok: false, message: "denied" } }))
    host_start.Register(MockModule({ id: "s.good", name: "S Good", kind: "resident", default_enabled: true }))
    host_start.InitAll()

    r_sync := host_start.SyncEnabled()
    AssertTrue(!r_sync.ok, "SyncEnabled reports ok=false when a module fails Start()")
    AssertArrayEq(r_sync.started, ["s.good"], "Healthy module still starts when siblings fail Start()")
    AssertEq(r_sync.errors.Length, 2, "SyncEnabled captures both start failures")
    AssertEq(host_start.GetState("s.throw"), "error", "Start() throw sets state to 'error'")
    AssertEq(host_start.GetLastError("s.throw"), "start-boom", "Start() throw message captured")
    AssertEq(host_start.GetState("s.false"), "error", "Start() returning ok=false sets state to 'error'")
    AssertEq(host_start.GetLastError("s.false"), "denied", "Start() ok=false message captured")
    AssertEq(host_start.GetState("s.good"), "running", "Healthy sibling is running")

    ; Stop error isolation during ShutdownAll
    stop_log := []
    host_stop := UclcModuleHost()
    host_stop.Register(MockModule({ id: "first", name: "First", kind: "resident", default_enabled: true }, stop_log))
    host_stop.Register(MockModule({ id: "middle.throw", name: "Middle Throw", kind: "resident", default_enabled: true, requires: ["first"] }, stop_log, { stop_throw: "stop-boom" }))
    host_stop.Register(MockModule({ id: "last", name: "Last", kind: "resident", default_enabled: true, requires: ["middle.throw"] }, stop_log))
    host_stop.InitAll()
    host_stop.SyncEnabled()

    stop_log.Length := 0
    r_shut := host_stop.ShutdownAll()
    AssertTrue(!r_shut.ok, "ShutdownAll reports ok=false when a module throws in Stop()")
    AssertArrayEq(stop_log, ["stop:last", "stop:middle.throw", "stop:first"], "ShutdownAll attempts Stop() on all running modules in reverse order despite middle throw")
    AssertArrayEq(r_shut.stopped, ["last", "first"], "Healthy modules before and after throwing module are cleanly stopped")
    AssertEq(r_shut.errors.Length, 1, "ShutdownAll records exact Stop() failure")
    AssertEq(r_shut.errors[1].id, "middle.throw", "ShutdownAll error identifies failing module")
    AssertEq(r_shut.errors[1].message, "stop-boom", "ShutdownAll error preserves exception message")
    AssertEq(host_stop.GetState("last"), "stopped", "Module before throw is stopped")
    AssertEq(host_stop.GetState("middle.throw"), "error", "Throwing Stop() module marked 'error'")
    AssertEq(host_stop.GetState("first"), "stopped", "Base module after throw is STILL stopped (guaranteed cleanup)")
}

; -----------------------------------------------------------------------------
; 6. OnConfigChanged, ListSettingsPages, DispatchCommand & EventBus emissions
; -----------------------------------------------------------------------------
_TestHostConfigPagesCommandsAndEvents() {
    bus := UclcEventBus()
    host := UclcModuleHost(bus)
    events := []

    bus.Subscribe("module.started", (p) => events.Push("started:" . p.id))
    bus.Subscribe("module.stopped", (p) => events.Push("stopped:" . p.id))
    bus.Subscribe("module.error", (p) => events.Push("error:" . p.id . ":" . p.phase . ":" . p.message))

    wc_events := []
    bus.Subscribe("*", (topic, p) => wc_events.Push(topic . ":" . p.id))

    m1 := MockModule({ id: "m1", name: "Module One", kind: "resident" }, "", { page_val: { tab: "General", order: 1 } })
    m2 := MockModule({ id: "m2", name: "Module Two", kind: "hybrid" }, "", { cfg_throw: "bad-cfg", page_val: "" })
    m3 := MockModule({ id: "m3", name: "Module Three", kind: "resident" }, "", { page_throw: "page-boom" })
    m4 := MinimalDuckModule("m4") ; no OnConfigChanged, no GetSettingsPage, no OnCommand
    m5 := MockModule({ id: "m5", name: "Module Five", kind: "trigger" }, "", { page_val: { tab: "Extra", order: 5 } })

    host.Register(m1)
    host.Register(m2)
    host.Register(m3)
    host.Register(m4)
    host.Register(m5)
    host.InitAll()

    ; ListSettingsPages discovery & error isolation
    pages := host.ListSettingsPages()
    AssertEq(pages.Length, 2, "ListSettingsPages returns only non-empty pages (skips empty, missing method, and throwing)")
    AssertEq(pages[1].id, "m1", "Page #1 id == m1")
    AssertEq(pages[1].name, "Module One", "Page #1 name == Module One")
    AssertEq(pages[1].page.tab, "General", "Page #1 descriptor preserved")
    AssertEq(pages[2].id, "m5", "Page #2 id == m5")
    AssertEq(pages[2].page.tab, "Extra", "Page #2 descriptor preserved")

    ; NotifyConfigChanged routing & error isolation
    events.Length := 0
    cfg_res := host.NotifyConfigChanged(Map(
        "m1", { enabled: true, delay: 50 },
        "m2", { broken: true },
        "m4", { ignored_no_handler: true },
        "m5", { label: "倒角" }
    ))
    AssertTrue(!cfg_res.ok, "NotifyConfigChanged reports ok=false when one handler throws")
    AssertArrayEq(cfg_res.notified, ["m1", "m5"], "NotifyConfigChanged delivers to m1 and m5 despite m2 throwing")
    AssertEq(cfg_res.errors.Length, 1, "NotifyConfigChanged captures m2 exception")
    AssertEq(cfg_res.errors[1].id, "m2", "Config error reports id m2")
    AssertEq(cfg_res.errors[1].message, "bad-cfg", "Config error reports exception message")
    AssertEq(m1._cfg_history.Length, 1, "m1 received exactly 1 config update")
    AssertEq(m1._cfg_history[1].delay, 50, "m1 received exact config slice")
    AssertEq(m3._cfg_history.Length, 0, "m3 (absent from cfg map) was not notified")
    AssertEq(m5._cfg_history.Length, 1, "m5 received config update after m2 threw")
    AssertEq(m5._cfg_history[1].label, "倒角", "m5 received UTF-8 config slice intact")
    AssertArrayEq(events, ["error:m2:config:bad-cfg"], "NotifyConfigChanged failure publishes module.error")

    ; NotifyConfigChanged returning { ok: false } (non-throwing failure contract, e.g. DesktopExtrasModule)
    m6 := MockModule({ id: "m6", name: "Module Six", kind: "resident" }, "", { cfg_return: { ok: false, message: "hotkey-conflict" } })
    host.Register(m6)
    host.InitAll()
    events.Length := 0
    cfg_fail_res := host.NotifyConfigChanged(Map(
        "m1", { delay: 80 },
        "m6", { calc_hotkey: "invalid" }
    ))
    AssertTrue(!cfg_fail_res.ok, "NotifyConfigChanged reports ok=false when handler returns { ok: false }")
    AssertArrayEq(cfg_fail_res.notified, ["m1"], "NotifyConfigChanged excludes non-throwing failed module from notified")
    AssertEq(cfg_fail_res.errors.Length, 1, "NotifyConfigChanged records { ok: false } error")
    AssertEq(cfg_fail_res.errors[1].id, "m6", "Non-throwing config error reports id m6")
    AssertEq(cfg_fail_res.errors[1].message, "hotkey-conflict", "Non-throwing config error reports returned message")
    AssertArrayEq(events, ["error:m6:config:hotkey-conflict"], "Non-throwing config failure publishes module.error")

    ; DispatchCommand
    cmd_ok := host.DispatchCommand("m1", "ping", { n: 7 })
    AssertTrue(cmd_ok.ok && cmd_ok.result.cmd == "ping" && cmd_ok.result.args.n == 7, "DispatchCommand invokes OnCommand and returns result")
    cmd_missing := host.DispatchCommand("m4", "ping")
    AssertTrue(!cmd_missing.ok, "DispatchCommand cleanly reports module without OnCommand")

    ; Lifecycle EventBus emission verification
    events.Length := 0
    wc_events.Length := 0
    host.StartModule("m1")
    host.StopModule("m1")

    m_err := MockModule({ id: "m.fail", name: "Fail", kind: "resident" }, "", { start_throw: "kaboom" })
    host.Register(m_err)
    host.StartModule("m.fail")

    AssertArrayEq(events, ["started:m1", "stopped:m1", "error:m.fail:start:kaboom"], "EventBus receives module.started, module.stopped, module.error in order")
    AssertArrayEq(wc_events, ["module.started:m1", "module.stopped:m1", "module.error:m.fail"], "Wildcard listener observes all lifecycle events with exact topic names")

    ; GetStatus integration
    st1 := host.GetStatus("m1")
    AssertEq(st1.id, "m1", "GetStatus returns id")
    AssertEq(st1.state, "stopped", "GetStatus reflects host state")
    AssertEq(st1.running, false, "GetStatus running is false when stopped")
    AssertEq(st1.message, "status:m1", "GetStatus surfaces module status message")
}
