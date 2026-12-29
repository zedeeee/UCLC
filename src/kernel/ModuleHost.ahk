#Requires AutoHotkey v2.0
#Include "EventBus.ahk"

; UCLC Microkernel IModule contract and static UclcModuleHost lifecycle manager.
; Zero GUI / zero MsgBox; enforces manifest/interface contracts, dependency-ordered
; init/start and reverse-ordered stop/shutdown with strict error isolation.

class IModule {
    Manifest() {
        throw Error("IModule.Manifest() must be implemented", -1)
    }

    Init(ctx) {
        throw Error("IModule.Init(ctx) must be implemented", -1)
    }

    Start() {
        throw Error("IModule.Start() must be implemented", -1)
    }

    Stop() {
        throw Error("IModule.Stop() must be implemented", -1)
    }

    GetStatus() {
        throw Error("IModule.GetStatus() must be implemented", -1)
    }
}

class UclcModuleContext {
    __New(host, bus, services, config := "") {
        this.DefineProp("host", { Get: (*) => host })
        this.DefineProp("bus", { Get: (*) => bus })
        this.DefineProp("services", { Get: (*) => services })
        this.DefineProp("config", { Get: (*) => config })
    }

    __Set(name, params, value) {
        throw Error(Format("ModuleContext is read-only; cannot set '{}'", name), -1)
    }
}

class UclcModuleHost {
    static REQUIRED_METHODS := ["Manifest", "Init", "Start", "Stop", "GetStatus"]
    static ID_PATTERN := "\A[a-z0-9._-]+\z"

    bus := ""
    services := ""
    _records := ""
    _reg_order := ""
    _dep_order := ""

    __New(bus := "", services := "") {
        if (bus == "") {
            this.bus := UclcEventBus()
        } else {
            if !IsObject(bus) || !HasMethod(bus, "Publish") || !HasMethod(bus, "Subscribe")
                throw ValueError("ModuleHost bus must be a UclcEventBus-compatible object", -1)
            this.bus := bus
        }
        this.services := (services == "") ? Map() : services
        this._records := Map()
        this._reg_order := []
        this._dep_order := []
    }

    ; -------------------------------------------------------------------------
    ; Registration & discovery
    ; -------------------------------------------------------------------------

    Register(module_instance) {
        if !IsObject(module_instance)
            throw ValueError("Module instance must be an Object", -1)

        for method_name in UclcModuleHost.REQUIRED_METHODS {
            if !HasMethod(module_instance, method_name)
                throw ValueError(Format("Module missing required method '{}'", method_name), -1)
            if (module_instance is IModule) {
                if (module_instance.GetMethod(method_name) == IModule.Prototype.GetMethod(method_name))
                    throw ValueError(Format("Module must override abstract IModule method '{}'", method_name), -1)
            }
        }

        try {
            raw_manifest := module_instance.Manifest()
        } catch Error as e {
            throw ValueError("Module Manifest() failed: " . e.Message, -1)
        } catch Any as raw_err {
            throw ValueError("Module Manifest() failed: " . (IsObject(raw_err) ? Type(raw_err) : String(raw_err)), -1)
        }

        manifest := UclcModuleHost._ValidateAndNormalizeManifest(raw_manifest)
        if this._records.Has(manifest.id)
            throw ValueError(Format("Duplicate module id '{}'", manifest.id), -1)

        rec := {
            id: manifest.id,
            instance: module_instance,
            manifest: manifest,
            state: "registered",
            initialized: false,
            dep_error: "",
            last_error: "",
            config: Map()
        }
        this._records[manifest.id] := rec
        this._reg_order.Push(manifest.id)
        return UclcModuleHost._CloneManifest(manifest)
    }

    Has(id) {
        return (id is String) && this._records.Has(id)
    }

    Get(id) {
        return this.Has(id) ? this._records[id].instance : ""
    }

    GetState(id) {
        return this.Has(id) ? this._records[id].state : ""
    }

    GetLastError(id) {
        return this.Has(id) ? this._records[id].last_error : ""
    }

    GetStatus(id) {
        if !this.Has(id)
            return { id: IsObject(id) ? "" : String(id), state: "", running: false, message: "Unknown module" }

        rec := this._records[id]
        mod_status := ""
        try {
            mod_status := rec.instance.GetStatus()
        } catch Error as e {
            return {
                id: rec.id,
                state: rec.state,
                running: (rec.state == "running"),
                message: "GetStatus() failed: " . e.Message
            }
        } catch Any as raw_err {
            return {
                id: rec.id,
                state: rec.state,
                running: (rec.state == "running"),
                message: "GetStatus() failed: " . (IsObject(raw_err) ? Type(raw_err) : String(raw_err))
            }
        }

        msg := rec.last_error
        if IsObject(mod_status) {
            has_msg := false
            mod_msg := UclcModuleHost._ReadField(mod_status, "message", &has_msg)
            if (has_msg && !IsObject(mod_msg) && String(mod_msg) != "")
                msg := String(mod_msg)
        }

        return {
            id: rec.id,
            state: rec.state,
            running: (rec.state == "running"),
            message: msg,
            module_status: mod_status
        }
    }

    ListManifests() {
        out := []
        for id in this._reg_order
            out.Push(UclcModuleHost._CloneManifest(this._records[id].manifest))
        return out
    }

    ListSettingsPages() {
        pages := []
        for id in this._reg_order {
            rec := this._records[id]
            if !HasMethod(rec.instance, "GetSettingsPage")
                continue
            try {
                page := rec.instance.GetSettingsPage()
            } catch Error as e {
                this._EmitModuleError(id, "settings_page", e.Message)
                continue
            } catch Any as raw_err {
                this._EmitModuleError(id, "settings_page", IsObject(raw_err) ? Type(raw_err) : String(raw_err))
                continue
            }
            if UclcModuleHost._IsNonEmptyValue(page) {
                pages.Push({
                    id: rec.id,
                    name: rec.manifest.name,
                    page: page
                })
            }
        }
        return pages
    }

    ; -------------------------------------------------------------------------
    ; Lifecycle orchestration
    ; -------------------------------------------------------------------------

    InitAll(config_map := "") {
        plan := this._ResolveDependencyPlan()
        this._dep_order := plan.ordered

        initialized := []
        errors := []

        for id in this._reg_order {
            if !plan.errors.Has(id)
                continue
            rec := this._records[id]
            err_msg := plan.errors[id]
            rec.state := "error"
            rec.initialized := false
            rec.dep_error := err_msg
            rec.last_error := err_msg
            this._EmitModuleError(id, "init", err_msg)
            errors.Push({ id: id, message: err_msg })
        }

        for id in plan.ordered {
            rec := this._records[id]
            rec.dep_error := ""
            if (rec.initialized)
                continue

            dep_failed_msg := ""
            for dep in rec.manifest.requires {
                dep_rec := this._records[dep]
                if (!dep_rec.initialized || dep_rec.state == "error") {
                    dep_failed_msg := Format("Required dependency '{}' failed to initialize", dep)
                    break
                }
            }
            if (dep_failed_msg != "") {
                rec.state := "error"
                rec.initialized := false
                rec.last_error := dep_failed_msg
                this._EmitModuleError(id, "init", dep_failed_msg)
                errors.Push({ id: id, message: dep_failed_msg })
                continue
            }

            has_cfg := false
            slice := UclcModuleHost._ReadField(config_map, id, &has_cfg)
            mod_cfg := has_cfg ? slice : Map()
            rec.config := mod_cfg

            init_res := this._InitSingle(rec, mod_cfg)
            if (init_res.ok) {
                initialized.Push(id)
            } else {
                errors.Push({ id: id, message: init_res.message })
            }
        }

        return { ok: (errors.Length == 0), initialized: initialized, errors: errors }
    }

    StartModule(id) {
        if !this.Has(id) {
            id_desc := IsObject(id) ? ("<" . Type(id) . ">") : String(id)
            return { ok: false, id: id_desc, state: "", message: Format("Unknown module '{}'", id_desc) }
        }

        rec := this._records[id]
        if (rec.state == "running")
            return { ok: true, id: id, state: "running", message: "Already running" }

        if (rec.dep_error != "") {
            rec.state := "error"
            rec.last_error := rec.dep_error
            this._EmitModuleError(id, "start", rec.last_error)
            return { ok: false, id: id, state: "error", message: rec.last_error }
        }

        for dep in rec.manifest.requires {
            if !this._records.Has(dep) {
                msg := Format("Cannot start '{}': missing required module '{}'", id, dep)
                rec.state := "error"
                rec.last_error := msg
                this._EmitModuleError(id, "start", msg)
                return { ok: false, id: id, state: "error", message: msg }
            }
            dep_rec := this._records[dep]
            if (dep_rec.state != "running") {
                msg := Format("Cannot start '{}': required module '{}' is not running (state={})", id, dep, dep_rec.state)
                rec.state := "error"
                rec.last_error := msg
                this._EmitModuleError(id, "start", msg)
                return { ok: false, id: id, state: "error", message: msg }
            }
        }

        if (!rec.initialized) {
            if (rec.state == "error") {
                msg := Format("Cannot start '{}': module failed initialization ({})", id, rec.last_error)
                this._EmitModuleError(id, "start", msg)
                return { ok: false, id: id, state: "error", message: msg }
            }
            init_res := this._InitSingle(rec, rec.config)
            if (!init_res.ok)
                return { ok: false, id: id, state: "error", message: init_res.message }
        }

        raw_res := ""
        try {
            raw_res := rec.instance.Start()
        } catch Error as e {
            rec.state := "error"
            rec.last_error := e.Message
            this._EmitModuleError(id, "start", e.Message)
            return { ok: false, id: id, state: "error", message: e.Message }
        } catch Any as raw_err {
            err_msg := IsObject(raw_err) ? Type(raw_err) : String(raw_err)
            rec.state := "error"
            rec.last_error := err_msg
            this._EmitModuleError(id, "start", err_msg)
            return { ok: false, id: id, state: "error", message: err_msg }
        }

        outcome := UclcModuleHost._ParseLifecycleResult(raw_res, Format("Module '{}' Start() returned failure", id))
        if (!outcome.ok) {
            rec.state := "error"
            rec.last_error := outcome.message
            this._EmitModuleError(id, "start", outcome.message)
            return { ok: false, id: id, state: "error", message: outcome.message }
        }

        rec.state := "running"
        rec.last_error := ""
        this.bus.Publish("module.started", {
            id: id,
            name: rec.manifest.name,
            kind: rec.manifest.kind,
            message: outcome.message
        })
        return { ok: true, id: id, state: "running", message: outcome.message }
    }

    StopModule(id) {
        if !this.Has(id) {
            id_desc := IsObject(id) ? ("<" . Type(id) . ">") : String(id)
            return { ok: false, id: id_desc, state: "", message: Format("Unknown module '{}'", id_desc) }
        }

        rec := this._records[id]
        if (rec.state != "running")
            return { ok: true, id: id, state: rec.state, message: "Not running" }

        raw_res := ""
        try {
            raw_res := rec.instance.Stop()
        } catch Error as e {
            rec.state := "error"
            rec.last_error := e.Message
            this._EmitModuleError(id, "stop", e.Message)
            return { ok: false, id: id, state: "error", message: e.Message }
        } catch Any as raw_err {
            err_msg := IsObject(raw_err) ? Type(raw_err) : String(raw_err)
            rec.state := "error"
            rec.last_error := err_msg
            this._EmitModuleError(id, "stop", err_msg)
            return { ok: false, id: id, state: "error", message: err_msg }
        }

        outcome := UclcModuleHost._ParseLifecycleResult(raw_res, Format("Module '{}' Stop() returned failure", id))
        if (!outcome.ok) {
            rec.state := "error"
            rec.last_error := outcome.message
            this._EmitModuleError(id, "stop", outcome.message)
            return { ok: false, id: id, state: "error", message: outcome.message }
        }

        rec.state := "stopped"
        rec.last_error := ""
        this.bus.Publish("module.stopped", {
            id: id,
            name: rec.manifest.name,
            kind: rec.manifest.kind,
            message: outcome.message
        })
        return { ok: true, id: id, state: "stopped", message: outcome.message }
    }

    SyncEnabled(states_map := "") {
        plan := this._ResolveDependencyPlan()
        this._dep_order := plan.ordered

        desired := Map()
        for id in this._reg_order {
            rec := this._records[id]
            has_state := false
            raw_enabled := UclcModuleHost._ReadField(states_map, id, &has_state)
            desired[id] := has_state ? (raw_enabled ? true : false) : rec.manifest.default_enabled
        }

        started := []
        stopped := []
        errors := []

        ; Stop disabled modules in reverse dependency order.
        stop_order := this._BuildShutdownOrder(plan.ordered)
        for id in stop_order {
            rec := this._records[id]
            if (!desired[id] && rec.state == "running") {
                stop_res := this.StopModule(id)
                if (stop_res.ok)
                    stopped.Push(id)
                else
                    errors.Push({ id: id, action: "stop", message: stop_res.message })
            }
        }

        ; Report dependency-errored modules that are desired enabled.
        for id in this._reg_order {
            if !plan.errors.Has(id)
                continue
            rec := this._records[id]
            err_msg := plan.errors[id]
            rec.dep_error := err_msg
            rec.state := "error"
            rec.last_error := err_msg
            if (desired[id]) {
                this._EmitModuleError(id, "start", err_msg)
                errors.Push({ id: id, action: "start", message: err_msg })
            }
        }

        ; Start enabled modules in topological dependency order.
        for id in plan.ordered {
            rec := this._records[id]
            rec.dep_error := ""
            if (desired[id] && rec.state != "running") {
                start_res := this.StartModule(id)
                if (start_res.ok)
                    started.Push(id)
                else
                    errors.Push({ id: id, action: "start", message: start_res.message })
            }
        }

        return { ok: (errors.Length == 0), started: started, stopped: stopped, errors: errors }
    }

    NotifyConfigChanged(all_modules_cfg) {
        notified := []
        errors := []
        if !IsObject(all_modules_cfg)
            return { ok: true, notified: notified, errors: errors }

        plan := this._ResolveDependencyPlan()
        dispatch_order := this._BuildForwardOrder(plan.ordered)

        for id in dispatch_order {
            has_cfg := false
            slice := UclcModuleHost._ReadField(all_modules_cfg, id, &has_cfg)
            if (!has_cfg)
                continue

            rec := this._records[id]
            rec.config := slice
            if !HasMethod(rec.instance, "OnConfigChanged")
                continue

            try {
                raw_res := rec.instance.OnConfigChanged(slice)
                outcome := UclcModuleHost._ParseLifecycleResult(raw_res, Format("Module '{}' OnConfigChanged() returned failure", id))
                if (outcome.ok) {
                    notified.Push(id)
                } else {
                    this._EmitModuleError(id, "config", outcome.message)
                    errors.Push({ id: id, message: outcome.message })
                }
            } catch Error as e {
                this._EmitModuleError(id, "config", e.Message)
                errors.Push({ id: id, message: e.Message })
            } catch Any as raw_err {
                err_msg := IsObject(raw_err) ? Type(raw_err) : String(raw_err)
                this._EmitModuleError(id, "config", err_msg)
                errors.Push({ id: id, message: err_msg })
            }
        }

        return { ok: (errors.Length == 0), notified: notified, errors: errors }
    }

    DispatchCommand(id, cmd, args := "") {
        if !this.Has(id)
            return { ok: false, message: Format("Unknown module '{}'", IsObject(id) ? Type(id) : String(id)) }
        rec := this._records[id]
        if !HasMethod(rec.instance, "OnCommand")
            return { ok: false, message: Format("Module '{}' does not implement OnCommand", id) }

        try {
            res := rec.instance.OnCommand(cmd, args)
            return { ok: true, result: res, message: "" }
        } catch Error as e {
            this._EmitModuleError(id, "command", e.Message)
            return { ok: false, result: "", message: e.Message }
        } catch Any as raw_err {
            err_msg := IsObject(raw_err) ? Type(raw_err) : String(raw_err)
            this._EmitModuleError(id, "command", err_msg)
            return { ok: false, result: "", message: err_msg }
        }
    }

    ShutdownAll() {
        plan := this._ResolveDependencyPlan()
        stop_order := this._BuildShutdownOrder(plan.ordered)

        stopped := []
        errors := []

        for id in stop_order {
            rec := this._records[id]
            if (rec.state != "running")
                continue
            stop_res := this.StopModule(id)
            if (stop_res.ok)
                stopped.Push(id)
            else
                errors.Push({ id: id, message: stop_res.message })
        }

        return { ok: (errors.Length == 0), stopped: stopped, errors: errors }
    }

    ; -------------------------------------------------------------------------
    ; Internal helpers
    ; -------------------------------------------------------------------------

    _InitSingle(rec, mod_cfg) {
        ctx := UclcModuleContext(this, this.bus, this.services, mod_cfg)
        raw_res := ""
        try {
            raw_res := rec.instance.Init(ctx)
        } catch Error as e {
            rec.state := "error"
            rec.initialized := false
            rec.last_error := e.Message
            this._EmitModuleError(rec.id, "init", e.Message)
            return { ok: false, message: e.Message }
        } catch Any as raw_err {
            err_msg := IsObject(raw_err) ? Type(raw_err) : String(raw_err)
            rec.state := "error"
            rec.initialized := false
            rec.last_error := err_msg
            this._EmitModuleError(rec.id, "init", err_msg)
            return { ok: false, message: err_msg }
        }

        outcome := UclcModuleHost._ParseLifecycleResult(raw_res, Format("Module '{}' Init() returned failure", rec.id))
        if (!outcome.ok) {
            rec.state := "error"
            rec.initialized := false
            rec.last_error := outcome.message
            this._EmitModuleError(rec.id, "init", outcome.message)
            return { ok: false, message: outcome.message }
        }

        rec.initialized := true
        rec.state := "initialized"
        rec.last_error := ""
        return { ok: true, message: outcome.message }
    }

    _EmitModuleError(id, phase, message) {
        this.bus.Publish("module.error", {
            id: id,
            phase: phase,
            message: message
        })
    }

    _ResolveDependencyPlan() {
        ordered := []
        errors := Map()
        missing := Map()
        in_degree := Map()
        dependents := Map()

        for id in this._reg_order {
            in_degree[id] := 0
            dependents[id] := []
        }

        for id in this._reg_order {
            reqs := this._records[id].manifest.requires
            for dep in reqs {
                if !this._records.Has(dep) {
                    if !missing.Has(id)
                        missing[id] := Format("Missing required dependency '{}'", dep)
                    in_degree[id] += 1
                } else {
                    dependents[dep].Push(id)
                    in_degree[id] += 1
                }
            }
        }

        if (missing.Count > 0) {
            prop_queue := []
            for id in this._reg_order {
                if missing.Has(id)
                    prop_queue.Push(id)
            }
            q_idx := 1
            while (q_idx <= prop_queue.Length) {
                bad_id := prop_queue[q_idx]
                q_idx += 1
                for child_id in dependents[bad_id] {
                    if !missing.Has(child_id) {
                        missing[child_id] := Format("Dependency '{}' is unavailable ({})", bad_id, missing[bad_id])
                        prop_queue.Push(child_id)
                    }
                }
            }
        }

        ready := []
        for id in this._reg_order {
            if (in_degree[id] == 0 && !missing.Has(id))
                ready.Push(id)
        }

        r_idx := 1
        while (r_idx <= ready.Length) {
            curr := ready[r_idx]
            r_idx += 1
            ordered.Push(curr)
            for child_id in dependents[curr] {
                in_degree[child_id] -= 1
                if (in_degree[child_id] == 0 && !missing.Has(child_id))
                    ready.Push(child_id)
            }
        }

        ordered_set := Map()
        for id in ordered
            ordered_set[id] := true

        for id in this._reg_order {
            if ordered_set.Has(id)
                continue
            if missing.Has(id)
                errors[id] := missing[id]
            else
                errors[id] := Format("Circular dependency detected involving '{}'", id)
        }

        return { ordered: ordered, errors: errors }
    }

    _BuildForwardOrder(ordered) {
        out := []
        seen := Map()
        for id in ordered {
            out.Push(id)
            seen[id] := true
        }
        for id in this._reg_order {
            if !seen.Has(id)
                out.Push(id)
        }
        return out
    }

    _BuildShutdownOrder(ordered) {
        forward := this._BuildForwardOrder(ordered)
        rev := []
        idx := forward.Length
        while (idx >= 1) {
            rev.Push(forward[idx])
            idx -= 1
        }
        return rev
    }

    static _ValidateAndNormalizeManifest(raw) {
        if !IsObject(raw)
            throw ValueError("Module Manifest() must return a Map or Object", -1)

        has_id := false
        id := UclcModuleHost._ReadField(raw, "id", &has_id)
        if (!has_id || !(id is String) || id == "" || !RegExMatch(id, UclcModuleHost.ID_PATTERN))
            throw ValueError("Module manifest 'id' must be a non-empty lowercase string matching [a-z0-9._-]+", -1)

        has_name := false
        name := UclcModuleHost._ReadField(raw, "name", &has_name)
        if (!has_name || !(name is String) || Trim(name) == "")
            throw ValueError(Format("Module '{}' manifest 'name' must be a non-empty String", id), -1)

        has_kind := false
        kind := UclcModuleHost._ReadField(raw, "kind", &has_kind)
        if (!has_kind || !(kind is String) || (kind !== "resident" && kind !== "trigger" && kind !== "hybrid"))
            throw ValueError(Format("Module '{}' manifest 'kind' must be 'resident', 'trigger', or 'hybrid'", id), -1)

        default_enabled := false
        has_default := false
        raw_default := UclcModuleHost._ReadField(raw, "default_enabled", &has_default)
        if (has_default) {
            if !(raw_default is Integer) || (raw_default != 0 && raw_default != 1)
                throw ValueError(Format("Module '{}' manifest 'default_enabled' must be a boolean", id), -1)
            default_enabled := raw_default ? true : false
        }

        requires := []
        has_req := false
        raw_req := UclcModuleHost._ReadField(raw, "requires", &has_req)
        if (has_req) {
            if !(raw_req is Array)
                throw ValueError(Format("Module '{}' manifest 'requires' must be an Array", id), -1)
            seen_dep := Map()
            for dep in raw_req {
                if !(dep is String) || dep == "" || !RegExMatch(dep, UclcModuleHost.ID_PATTERN)
                    throw ValueError(Format("Module '{}' manifest 'requires' contains invalid dependency id", id), -1)
                if !seen_dep.Has(dep) {
                    seen_dep[dep] := true
                    requires.Push(dep)
                }
            }
        }

        description := ""
        has_desc := false
        raw_desc := UclcModuleHost._ReadField(raw, "description", &has_desc)
        if (has_desc) {
            if !(raw_desc is String)
                throw ValueError(Format("Module '{}' manifest 'description' must be a String", id), -1)
            description := raw_desc
        }

        return {
            id: id,
            name: name,
            kind: kind,
            default_enabled: default_enabled,
            requires: requires,
            description: description
        }
    }

    static _CloneManifest(m) {
        req_copy := []
        for dep in m.requires
            req_copy.Push(dep)
        return {
            id: m.id,
            name: m.name,
            kind: m.kind,
            default_enabled: m.default_enabled,
            requires: req_copy,
            description: m.description
        }
    }

    static _ReadField(container, key, &found) {
        found := false
        if !IsObject(container)
            return ""
        if (container is Map) {
            if container.Has(key) {
                found := true
                return container[key]
            }
            return ""
        }
        if HasProp(container, key) {
            found := true
            return container.%key%
        }
        return ""
    }

    static _ParseLifecycleResult(res, default_fail_msg) {
        if (res == "")
            return { ok: true, message: "" }
        if IsObject(res) {
            has_ok := false
            ok_val := UclcModuleHost._ReadField(res, "ok", &has_ok)
            has_msg := false
            msg_val := UclcModuleHost._ReadField(res, "message", &has_msg)
            ok := has_ok ? (ok_val ? true : false) : true
            msg := (has_msg && !IsObject(msg_val)) ? String(msg_val) : ""
            if (!ok && msg == "")
                msg := default_fail_msg
            return { ok: ok, message: msg }
        }
        ok := res ? true : false
        return { ok: ok, message: ok ? "" : default_fail_msg }
    }

    static _IsNonEmptyValue(val) {
        if IsObject(val)
            return true
        return (val != "" && val != 0)
    }
}
