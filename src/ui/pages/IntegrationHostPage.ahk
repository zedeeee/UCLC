#Requires AutoHotkey v2.0
#Include "..\UiCommon.ahk"
#Include "..\SettingsShell.ahk"

class IntegrationHostPage extends ISettingsPage {
    gui := ""
    shell := ""
    lb_integration := ""
    lbl_intTitle := ""
    sub_pages := []
    sub_titles := []
    sub_page_map := Map()
    active_sub_idx := 0
    _tab_active := false

    Meta() {
        return { id: "integration", title: "集成", order: 20 }
    }

    Build(gui_obj, shell) {
        this.gui := gui_obj
        this.shell := shell
        this.sub_pages := []
        this.sub_titles := []
        this.sub_page_map := Map()
        this.active_sub_idx := 0
        this._tab_active := false

        specs := SettingsPageRegistry.ListMergedIntegrationPages(shell.GetModuleHost())
        titles := []
        for spec in specs
            titles.Push(spec.title)
        if (titles.Length == 0)
            titles := ["暂无扩展"]

        this.lb_integration := gui_obj.Add("ListBox", "x20 y45 w180 h330 Choose1", titles)
        this.lb_integration.ToolTip := "点击左侧类别，右侧切换显示对应的配置面板"
        ; 增大列表项行高（LB_SETITEMHEIGHT），避免中文与英文混排时行距过紧
        SendMessage(0x01A0, 0, 19, this.lb_integration.Hwnd)

        this.lbl_intTitle := gui_obj.Add("Text", "x220 y45 w300 h20 c0055AA", "")
        UIFont.Apply(this.lbl_intTitle, "s9 w700")
        gui_obj.Add("Text", "x220 y67 w300 h1 0x10")

        for spec in specs {
            sub := SettingsShell._InvokeFactory(spec.factory)
            if !IsObject(sub)
                continue
            if HasMethod(sub, "Build")
                sub.Build(gui_obj, shell)
            if HasMethod(sub, "SetVisible")
                sub.SetVisible(false)
            this.sub_pages.Push(sub)
            this.sub_titles.Push(spec.title)
            this.sub_page_map[spec.id] := sub
        }
    }

    Bind(shell) {
        if IsObject(shell)
            this.shell := shell
        if IsObject(this.lb_integration)
            this.lb_integration.OnEvent("Change", ObjBindMethod(this, "OnIntegrationSelect"))
        for sub in this.sub_pages {
            if (IsObject(sub) && HasMethod(sub, "Bind"))
                sub.Bind(shell)
        }
    }

    Load(shell) {
        if (IsObject(shell))
            this.shell := shell
        for sub in this.sub_pages {
            if (IsObject(sub) && HasMethod(sub, "Load"))
                sub.Load(shell)
        }
        if (this.sub_pages.Length > 0) {
            this.SwitchIntegrationPane(1, false)
            if (this._tab_active) {
                first := this.sub_pages[1]
                if (IsObject(first) && HasMethod(first, "OnActivate"))
                    first.OnActivate(shell)
            }
        }
    }

    SwitchIntegrationPane(idx, notify_activate := true) {
        if (idx < 1 || idx > this.sub_pages.Length)
            return
        prev_idx := this.active_sub_idx
        if (prev_idx >= 1 && prev_idx <= this.sub_pages.Length && prev_idx != idx) {
            prev := this.sub_pages[prev_idx]
            if (this._tab_active && IsObject(prev) && HasMethod(prev, "OnDeactivate"))
                prev.OnDeactivate(this.shell)
            if (IsObject(prev) && HasMethod(prev, "SetVisible"))
                prev.SetVisible(false)
        }
        this.active_sub_idx := idx
        if IsObject(this.lb_integration)
            this.lb_integration.Value := idx
        next := this.sub_pages[idx]
        if IsObject(this.lbl_intTitle) {
            heading := this._ResolveHeading(idx)
            if (heading != "")
                this.lbl_intTitle.Value := "■ " . heading
        }
        if (IsObject(next) && HasMethod(next, "SetVisible"))
            next.SetVisible(true)
        if (notify_activate && this._tab_active && IsObject(next) && HasMethod(next, "OnActivate"))
            next.OnActivate(this.shell)
    }

    _ResolveHeading(idx) {
        if (idx < 1 || idx > this.sub_pages.Length)
            return ""
        next := this.sub_pages[idx]
        if (IsObject(next) && HasMethod(next, "Meta")) {
            try {
                meta := next.Meta()
                if (IsObject(meta) && HasProp(meta, "heading") && meta.heading != "")
                    return meta.heading
            } catch {
            }
        }
        title := (idx <= this.sub_titles.Length) ? this.sub_titles[idx] : ""
        if (title == "")
            return ""
        stripped := RegExReplace(title, "^\s*\d+\.\s*", "")
        return (stripped != "" ? stripped : title) . "设置"
    }

    OnIntegrationSelect(*) {
        if !IsObject(this.lb_integration)
            return
        this.SwitchIntegrationPane(this.lb_integration.Value, true)
    }

    GetSubPage(id) {
        if this.sub_page_map.Has(id)
            return this.sub_page_map[id]
        return ""
    }

    OnActivate(shell) {
        if IsObject(shell)
            this.shell := shell
        this._tab_active := true
        active := this._GetActiveSubPage()
        if (IsObject(active) && HasMethod(active, "OnActivate"))
            active.OnActivate(shell)
    }

    OnDeactivate(shell) {
        if IsObject(shell)
            this.shell := shell
        this._tab_active := false
        active := this._GetActiveSubPage()
        if (IsObject(active) && HasMethod(active, "OnDeactivate"))
            active.OnDeactivate(shell)
    }

    SetVisible(visible) {
        if !visible
            return
    }

    HasUnsavedChanges() {
        for sub in this.sub_pages {
            if (IsObject(sub) && HasMethod(sub, "HasUnsavedChanges")) {
                try {
                    if (sub.HasUnsavedChanges() == true)
                        return true
                } catch {
                }
            }
        }
        return false
    }

    GetUnsavedSummary() {
        out := ""
        for sub in this.sub_pages {
            if (!IsObject(sub) || !HasMethod(sub, "GetUnsavedSummary"))
                continue
            summary := ""
            try {
                summary := sub.GetUnsavedSummary()
            } catch {
            }
            if (summary != "")
                out .= (out == "" ? "" : "`n") . summary
        }
        return out
    }

    FlushPending() {
        ok := true
        for sub in this.sub_pages {
            if (!IsObject(sub) || !HasMethod(sub, "FlushPending"))
                continue
            try {
                if (sub.FlushPending() == false)
                    ok := false
            } catch {
                ok := false
            }
        }
        return ok
    }

    Save() {
        for sub in this.sub_pages {
            if (!IsObject(sub) || !HasMethod(sub, "Save"))
                continue
            if (sub.Save() == false)
                return false
        }
        return true
    }

    Rollback() {
        for sub in this.sub_pages {
            if (IsObject(sub) && HasMethod(sub, "Rollback")) {
                try {
                    sub.Rollback()
                } catch {
                }
            }
        }
    }

    OnKeyDown(wParam, lParam, msg, hwnd) {
        active := this._GetActiveSubPage()
        if (IsObject(active) && HasMethod(active, "OnKeyDown"))
            return active.OnKeyDown(wParam, lParam, msg, hwnd)
        return ""
    }

    OnLButtonDown(wParam, lParam, msg, hwnd) {
        active := this._GetActiveSubPage()
        if (IsObject(active) && HasMethod(active, "OnLButtonDown"))
            return active.OnLButtonDown(wParam, lParam, msg, hwnd)
        return ""
    }

    Dispose() {
        for sub in this.sub_pages {
            if (IsObject(sub) && HasMethod(sub, "Dispose")) {
                try {
                    sub.Dispose()
                } catch {
                }
            }
        }
    }

    _GetActiveSubPage() {
        if (this.active_sub_idx >= 1 && this.active_sub_idx <= this.sub_pages.Length)
            return this.sub_pages[this.active_sub_idx]
        return ""
    }
}
