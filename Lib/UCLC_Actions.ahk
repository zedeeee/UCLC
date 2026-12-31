#Requires AutoHotkey v2.0

#Include "JSON.ahk"
#Include "UCLC_Trace.ahk"

/**
 * 官方内置 Action 定义（仅官方源码内静态 builtin 注册表）
 */
class BuiltinActions {
    static get_builtin_specs() {
        return [
            Map(
                "id", "builtin.cat_auto_graph_tree_reorder",
                "name", "装配图形树自动排序",
                "desc", "对 CATIA 装配图形树重新排序弹窗中的节点按名称升序自动排位",
                "kind", "trigger",
                "default_enabled", true,
                "workbenches", ["CATAifAssemblyWkb"],
                "pre_command", "CATPstReorderHdr",
                "default_args", Map("wait_timeout_sec", 5, "auto_confirm", false)
            ),
            Map(
                "id", "builtin.quick_manipulation",
                "name", "装配快速定向操作",
                "desc", "在 CATIA 装配操作参数弹窗中自动点击指定移动/旋转方向按钮",
                "kind", "trigger",
                "default_enabled", true,
                "workbenches", ["CATAifAssemblyWkb"],
                "pre_command", "CATAifDirectManipulationHdr",
                "default_args", Map("direction", "TransX")
            ),
            Map(
                "id", "builtin.export_workshop_exposition",
                "name", "导出工作间呈示",
                "desc", "向当前 CATIA 主窗口发送 Workshop Exposition 命令导出命令表",
                "kind", "trigger",
                "default_enabled", true,
                "workbenches", ["CATAfrGeneralWks"],
                "pre_command", "",
                "default_args", Map()
            ),
            Map(
                "id", "builtin.catia_edge_advisor",
                "name", "CATIA 选边智能推荐",
                "desc", "在 Part Design 选中棱线时于光标附近浮现倒圆角、斜角与相似边推荐（仅 com_bifrost）",
                "version", "0.1.0",
                "author", "UCLC",
                "kind", "resident",
                "runner", "builtin",
                "entry", "catia_edge_advisor",
                "source", "builtin",
                "default_enabled", false,
                "requires", ["com_bifrost"],
                "workbenches", ["PartDesign"],
                "pre_command", "",
                "default_args", Map()
            )
        ]
    }

    static dispatch(entry_name, ctx := "", args := "") {
        try {
            name := Trim(String(entry_name))
            if (name == "")
                return { ok: false, message: "缺少 Action 标识" }
            if (ActionRegistry.actions.Count == 0)
                ActionRegistry.Reload()
            key := ActionRegistry._find_registered_key(name)
            if (key == "")
                return { ok: false, message: "未找到内置 Action：" . name }
            if (ActionRegistry.GetKind(key) == "resident")
                return ActionRegistry.StartResident(key)
            return { ok: false, message: "该内置触发 Action 执行体尚未接入" }
        } catch Error as e {
            return { ok: false, message: "分发内置 Action 失败：" . e.Message }
        }
    }
}

/**
 * 官方内置 Action 静态注册表与 resident 生命周期调度
 */
class ActionRegistry {
    static actions := Map()
    static resident_targets := Map()
    static legacy_alias_map := Map(
        "cat_auto_graph_tree_reorder", "builtin.cat_auto_graph_tree_reorder",
        "quick_manipulation", "builtin.quick_manipulation",
        "export_workshop_exposition", "builtin.export_workshop_exposition"
    )

    static Init() {
        this.Reload()
    }

    static Reload() {
        this.actions := Map()
        specs := BuiltinActions.get_builtin_specs()
        for _, spec in specs {
            if !(Type(spec) == "Map" && spec.Has("id"))
                continue
            id := Trim(String(spec["id"]))
            if (id == "")
                continue
            this.actions[id] := spec
        }
        if (IsSet(EventFlightRecorder))
            EventFlightRecorder.log("ACTION_REGISTRY", Format("loaded {} builtin actions", this.actions.Count))
    }

    static ResolveActionId(raw_id) {
        key := Trim(String(raw_id))
        if (key == "")
            return ""
        lower := StrLower(key)
        for alias, canonical in this.legacy_alias_map {
            if (StrLower(alias) == lower)
                return canonical
        }
        return key
    }

    static _find_registered_key(id) {
        if (this.actions.Count == 0)
            this.Reload()
        key := this.ResolveActionId(id)
        if (key == "")
            return ""
        if this.actions.Has(key)
            return key
        lower := StrLower(key)
        for k in this.actions {
            if (StrLower(String(k)) == lower)
                return k
        }
        for k, spec in this.actions {
            if (spec.Has("entry") && StrLower(String(spec["entry"])) == lower)
                return k
            if (spec.Has("id") && StrLower(String(spec["id"])) == lower)
                return k
        }
        return ""
    }

    static Has(raw_id) {
        return this._find_registered_key(raw_id) != ""
    }

    static Get(raw_id) {
        key := this._find_registered_key(raw_id)
        if (key == "")
            return ""
        return this.actions[key]
    }

    static ListAll() {
        if (this.actions.Count == 0)
            this.Reload()
        list := []
        for _, spec in this.actions
            list.Push(spec)
        ; 按 kind 分组，再按 name/id 升序稳定排序
        i := 2
        while (i <= list.Length) {
            cur := list[i]
            j := i - 1
            while (j >= 1 && this._compare_specs(list[j], cur) > 0) {
                list[j + 1] := list[j]
                j--
            }
            list[j + 1] := cur
            i++
        }
        return list
    }

    static _compare_specs(a, b) {
        ka := this._spec_kind(a)
        kb := this._spec_kind(b)
        if (ka != kb)
            return StrCompare(ka, kb, false) > 0 ? 1 : -1
        na := a.Has("name") ? String(a["name"]) : (a.Has("id") ? String(a["id"]) : "")
        nb := b.Has("name") ? String(b["name"]) : (b.Has("id") ? String(b["id"]) : "")
        if (na == nb)
            return 0
        return StrCompare(na, nb, false) > 0 ? 1 : -1
    }

    static _spec_kind(spec) {
        if (Type(spec) == "Map" && spec.Has("kind")) {
            k := String(spec["kind"])
            if (k == "resident")
                return "resident"
        }
        return "trigger"
    }

    static IsEnabled(raw_id) {
        raw_trim := Trim(String(raw_id))
        key := this._find_registered_key(raw_id)
        if (key == "")
            key := raw_trim

        candidates := Map()
        for v in [raw_trim, String(key), this.ResolveActionId(raw_id)] {
            low := StrLower(Trim(String(v)))
            if (low != "")
                candidates[low] := true
        }

        if (IsSet(AppSettings) && HasProp(AppSettings, "Actions_States") && Type(AppSettings.Actions_States) == "Map") {
            states := AppSettings.Actions_States
            for k, v in states {
                if candidates.Has(StrLower(String(k)))
                    return v ? true : false
            }
        }

        if (IsSet(AppSettings) && HasProp(AppSettings, "Actions_Disabled") && Type(AppSettings.Actions_Disabled) == "Array") {
            for item in AppSettings.Actions_Disabled {
                if candidates.Has(StrLower(Trim(String(item))))
                    return false
            }
        }

        spec := this.Get(raw_id)
        if (Type(spec) == "Map" && spec.Has("default_enabled"))
            return spec["default_enabled"] ? true : false
        return true
    }

    static SetEnabled(raw_id, enabled) {
        try {
            key := this._find_registered_key(raw_id)
            if (key == "")
                key := this.ResolveActionId(raw_id)
            if (key == "" || !IsSet(AppSettings))
                return false

            if !(HasProp(AppSettings, "Actions_States") && Type(AppSettings.Actions_States) == "Map")
                AppSettings.Actions_States := Map()
            AppSettings.Actions_States[key] := enabled ? true : false

            if (HasProp(AppSettings, "Actions_Disabled") && Type(AppSettings.Actions_Disabled) == "Array") {
                arr := AppSettings.Actions_Disabled
                names := Map(StrLower(key), true, StrLower(Trim(String(raw_id))), true)
                i := arr.Length
                while (i >= 1) {
                    low := StrLower(Trim(String(arr[i])))
                    if names.Has(low)
                        arr.RemoveAt(i)
                    i--
                }
            }
            return true
        } catch {
            return false
        }
    }

    static GetKind(raw_id) {
        spec := this.Get(raw_id)
        if (Type(spec) == "Map" && spec.Has("kind")) {
            k := String(spec["kind"])
            if (k == "resident" || k == "trigger")
                return k
        }
        return "trigger"
    }

    static RegisterResidentTarget(raw_id, target_obj) {
        key := StrLower(this.ResolveActionId(raw_id))
        if (key == "")
            return false
        this.resident_targets[key] := target_obj
        return true
    }

    static HasConfigDialog(raw_id) {
        try {
            target := this._resolve_resident_target(raw_id)
            return (IsObject(target) && HasMethod(target, "OpenConfig")) ? true : false
        } catch {
            return false
        }
    }

    static _resolve_resident_target(canonical_id) {
        key := StrLower(this.ResolveActionId(canonical_id))
        if (key == "")
            return ""
        if this.resident_targets.Has(key)
            return this.resident_targets[key]
        if (key == "builtin.catia_edge_advisor")
            return IsSet(CatiaEdgeAdvisor) ? CatiaEdgeAdvisor : ""
        return ""
    }

    static _has_key(obj, key) {
        t := Type(obj)
        if (t == "Map")
            return obj.Has(key)
        if (t == "Object")
            return HasProp(obj, key)
        return false
    }

    static _get_field(obj, key, default := "") {
        t := Type(obj)
        if (t == "Map")
            return obj.Has(key) ? obj[key] : default
        if (t == "Object" && HasProp(obj, key))
            return obj.%key%
        return default
    }

    static _normalize_lifecycle_result(res, default_msg) {
        has_ok := this._has_key(res, "ok")
        ok := has_ok ? (this._get_field(res, "ok", false) ? true : false) : true
        msg := this._has_key(res, "message") ? String(this._get_field(res, "message", default_msg)) : default_msg
        return { ok: ok, message: msg }
    }

    static StartResident(raw_id) {
        try {
            key := this._find_registered_key(raw_id)
            if (key == "")
                return { ok: false, message: "未找到 Action：" . String(raw_id) }
            if (this.GetKind(key) != "resident")
                return { ok: false, message: "该 Action 不是 resident 类型：" . key }
            target := this._resolve_resident_target(key)
            if (target == "")
                return { ok: false, message: "resident Action 实现尚未接入：" . key }
            if HasMethod(target, "Start")
                res := target.Start()
            else if HasMethod(target, "Enable")
                res := target.Enable()
            else
                return { ok: false, message: "resident Action 缺少启动入口：" . key }
            return this._normalize_lifecycle_result(res, "已启动 resident Action：" . key)
        } catch Error as e {
            return { ok: false, message: "启动 resident Action 失败：" . e.Message }
        }
    }

    static StopResident(raw_id) {
        try {
            key := this._find_registered_key(raw_id)
            if (key == "")
                return { ok: false, message: "未找到 Action：" . String(raw_id) }
            if (this.GetKind(key) != "resident")
                return { ok: false, message: "该 Action 不是 resident 类型：" . key }
            target := this._resolve_resident_target(key)
            if (target == "")
                return { ok: false, message: "resident Action 实现尚未接入：" . key }
            if HasMethod(target, "Stop")
                res := target.Stop()
            else if HasMethod(target, "Disable")
                res := target.Disable()
            else
                return { ok: true, message: "resident Action 无可停止入口：" . key }
            return this._normalize_lifecycle_result(res, "已停止 resident Action：" . key)
        } catch Error as e {
            return { ok: false, message: "停止 resident Action 失败：" . e.Message }
        }
    }

    static ReloadResidentConfig(raw_id) {
        try {
            key := this._find_registered_key(raw_id)
            if (key == "")
                return { ok: false, message: "未找到 Action：" . String(raw_id) }
            if (this.GetKind(key) != "resident")
                return { ok: false, message: "该 Action 不是 resident 类型：" . key }
            target := this._resolve_resident_target(key)
            if (target == "")
                return { ok: false, message: "resident Action 实现尚未接入：" . key }
            if HasMethod(target, "ReloadConfig")
                res := target.ReloadConfig()
            else if HasMethod(target, "Reload")
                res := target.Reload()
            else if HasMethod(target, "ApplyConfig")
                res := target.ApplyConfig()
            else
                return { ok: false, message: "resident Action 缺少配置重载入口：" . key }
            return this._normalize_lifecycle_result(res, "已重载 resident Action 配置：" . key)
        } catch Error as e {
            return { ok: false, message: "重载 resident Action 配置失败：" . e.Message }
        }
    }

    static OpenConfig(raw_id, owner_hwnd := 0) {
        try {
            key := this._find_registered_key(raw_id)
            if (key == "")
                return { ok: false, message: "未找到 Action：" . String(raw_id) }
            if !this.HasConfigDialog(key)
                return { ok: false, message: "该 Action 暂不支持配置对话框：" . key }
            target := this._resolve_resident_target(key)
            if (target == "")
                return { ok: false, message: "resident Action 实现尚未接入：" . key }
            res := target.OpenConfig(owner_hwnd)
            return this._normalize_lifecycle_result(res, "已打开配置：" . key)
        } catch Error as e {
            return { ok: false, message: "打开 Action 配置失败：" . e.Message }
        }
    }

    static GetResidentStatus(raw_id) {
        try {
            key := this._find_registered_key(raw_id)
            if (key == "")
                return { running: false, text: "未找到 Action：" . String(raw_id) }
            if (this.GetKind(key) != "resident")
                return { running: false, text: "该 Action 不是 resident 类型：" . key }
            target := this._resolve_resident_target(key)
            if (target == "")
                return { running: false, text: "resident Action 实现尚未接入：" . key }
            if HasMethod(target, "GetStatus") {
                res := target.GetStatus()
                running := this._get_field(res, "running", false) ? true : false
                text := this._has_key(res, "text") ? String(this._get_field(res, "text", "")) : (running ? "运行中" : "已停止")
                return { running: running, text: text }
            }
            if HasMethod(target, "IsRunning") {
                running := target.IsRunning() ? true : false
                text := running ? "运行中" : "已停止"
                if HasMethod(target, "GetStatusText") {
                    try {
                        st := Trim(String(target.GetStatusText()))
                        if (st != "")
                            text := st
                    }
                }
                return { running: running, text: text }
            }
            return { running: false, text: "未提供状态接口" }
        } catch Error as e {
            return { running: false, text: "获取状态失败：" . e.Message }
        }
    }

    static SyncResidents() {
        try {
            if (this.actions.Count == 0)
                this.Reload()
            ok_all := true
            count := 0
            for key, spec in this.actions {
                if (this.GetKind(key) != "resident")
                    continue
                count++
                res := this.IsEnabled(key) ? this.StartResident(key) : this.StopResident(key)
                if (IsObject(res) && HasProp(res, "ok") && !res.ok)
                    ok_all := false
            }
            return { ok: ok_all, message: Format("已同步 {} 个 resident Action", count) }
        } catch Error as e {
            return { ok: false, message: "同步 resident Action 失败：" . e.Message }
        }
    }

    static NotifyForegroundChanged(hwnd) {
        try {
            if (this.actions.Count == 0)
                this.Reload()
            notified := 0
            errors := 0
            for key, spec in this.actions {
                if (this.GetKind(key) != "resident")
                    continue
                status := this.GetResidentStatus(key)
                if !status.running
                    continue
                target := this._resolve_resident_target(key)
                if (target == "" || !HasMethod(target, "OnForegroundChanged"))
                    continue
                try {
                    target.OnForegroundChanged(hwnd)
                    notified++
                } catch {
                    errors++
                }
            }
            return { ok: errors == 0, message: Format("已向 {} 个运行中的 resident Action 广播前台变化（失败 {} 个）", notified, errors) }
        } catch Error as e {
            return { ok: false, message: "广播前台变化失败：" . e.Message }
        }
    }

    static ShutdownResidents() {
        try {
            if (this.actions.Count == 0)
                this.Reload()
            ok_all := true
            count := 0
            for key, spec in this.actions {
                if (this.GetKind(key) != "resident")
                    continue
                count++
                res := this.StopResident(key)
                if (IsObject(res) && HasProp(res, "ok") && !res.ok)
                    ok_all := false
            }
            return { ok: ok_all, message: Format("已停止 {} 个 resident Action", count) }
        } catch Error as e {
            return { ok: false, message: "退出清理 resident Action 失败：" . e.Message }
        }
    }
}
