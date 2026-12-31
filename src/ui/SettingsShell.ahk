#Requires AutoHotkey v2.0
#Include "UiCommon.ahk"
#Include "SettingsModel.ahk"

class ISettingsPage {
    Meta() {
        return { id: "", title: "", order: 100 }
    }

    Build(gui_obj, shell) {
    }

    Bind(shell) {
    }

    Load(shell) {
    }

    OnActivate(shell) {
    }

    OnDeactivate(shell) {
    }

    SetVisible(visible) {
    }

    HasUnsavedChanges() {
        return false
    }

    GetUnsavedSummary() {
        return ""
    }

    FlushPending() {
    }

    Rollback() {
    }

    OnKeyDown(wParam, lParam, msg, hwnd) {
        return ""
    }

    OnLButtonDown(wParam, lParam, msg, hwnd) {
        return ""
    }

    Dispose() {
    }
}

class SettingsPageRegistry {
    static _tab_pages := []
    static _integration_pages := []

    static RegisterTabPage(entry) {
        SettingsPageRegistry._Register(SettingsPageRegistry._tab_pages, entry)
    }

    static RegisterIntegrationPage(entry) {
        SettingsPageRegistry._Register(SettingsPageRegistry._integration_pages, entry)
    }

    static ListTabPages() {
        out := []
        for entry in SettingsPageRegistry._tab_pages
            out.Push(entry)
        return out
    }

    static ListIntegrationPages() {
        out := []
        for entry in SettingsPageRegistry._integration_pages
            out.Push(entry)
        return out
    }

    static ListMergedIntegrationPages(module_host := "") {
        merged := SettingsPageRegistry.ListIntegrationPages()
        if (!IsObject(module_host) && IsSet(SettingsShell)) {
            try {
                static_host := SettingsShell.GetModuleHost()
                if IsObject(static_host)
                    module_host := static_host
            }
        }
        if (!IsObject(module_host) || !HasMethod(module_host, "ListSettingsPages"))
            return merged
        items := ""
        try items := module_host.ListSettingsPages()
        if (Type(items) != "Array")
            return merged
        for item in items {
            page_field := SettingsPageRegistry._ReadField(item, "page", "")
            if (!IsObject(page_field)) {
                probe_factory := SettingsPageRegistry._ReadField(item, "factory", "")
                if (!IsObject(probe_factory) && probe_factory == "")
                    continue
                page_field := item
            }
            descriptors := []
            if (Type(page_field) == "Array") {
                for desc in page_field
                    descriptors.Push(desc)
            } else {
                descriptors.Push(page_field)
            }
            for desc in descriptors {
                if !IsObject(desc)
                    continue
                desc_id := SettingsPageRegistry._ReadField(desc, "id", "")
                desc_factory := SettingsPageRegistry._ReadField(desc, "factory", "")
                if (desc_id == "" || (!IsObject(desc_factory) && desc_factory == ""))
                    continue
                norm := SettingsPageRegistry._NormalizeEntry(desc)
                replaced := false
                for idx, existing in merged {
                    if (existing.id == norm.id) {
                        merged[idx] := norm
                        replaced := true
                        break
                    }
                }
                if (!replaced)
                    merged.Push(norm)
            }
        }
        SettingsPageRegistry._Sort(merged)
        return merged
    }

    static Reset() {
        SettingsPageRegistry._tab_pages := []
        SettingsPageRegistry._integration_pages := []
    }

    static _Register(list, entry) {
        norm := SettingsPageRegistry._NormalizeEntry(entry)
        if (norm.id == "")
            return
        replaced := false
        for idx, existing in list {
            if (existing.id == norm.id) {
                list[idx] := norm
                replaced := true
                break
            }
        }
        if (!replaced)
            list.Push(norm)
        SettingsPageRegistry._Sort(list)
    }

    static _NormalizeEntry(entry) {
        id := SettingsPageRegistry._ReadField(entry, "id", "")
        title := SettingsPageRegistry._ReadField(entry, "title", id)
        order := SettingsPageRegistry._ReadField(entry, "order", 0)
        factory := SettingsPageRegistry._ReadField(entry, "factory", "")
        return { id: id, title: title, order: order, factory: factory }
    }

    static _ReadField(entry, key, default_val := "") {
        if !IsObject(entry)
            return default_val
        if (entry is Map)
            return entry.Has(key) ? entry[key] : default_val
        if ObjHasOwnProp(entry, key)
            return entry.%key%
        if HasProp(entry, key)
            return entry.%key%
        return default_val
    }

    static _Sort(list) {
        n := list.Length
        i := 2
        while (i <= n) {
            key := list[i]
            j := i - 1
            while (j >= 1 && SettingsPageRegistry._EntryLess(key, list[j])) {
                list[j + 1] := list[j]
                j -= 1
            }
            list[j + 1] := key
            i += 1
        }
    }

    static _EntryLess(a, b) {
        if (a.order != b.order)
            return a.order < b.order
        return StrCompare(a.id, b.id) < 0
    }
}

class SettingsShellGui extends Gui {
    _icon_sm := 0
    _icon_lg := 0

    __New(tab_titles, version_str := "") {
        super.__New("-Resize -MaximizeBox", "UCLC 配置管理")
        this._ApplyWindowIcon()
        UIFont.Apply(this)

        titles := tab_titles
        if (!IsObject(titles) || titles.Length == 0)
            titles := ["空"]
        this.tabs := this.Add("Tab3", "x10 y10 w530 h460", titles)
        this.SB := this.Add("StatusBar")

        ver_str := String(version_str)
        ; 动态计算分段位置（同旧版 SettingsView：中文按双宽度折算，英文约 7.5px 字宽 + 20px 边距）
        part1_width := 550 - (StrLen(RegExReplace(ver_str, "[^\x00-\xff]", "xx")) * 7.5 + 20)
        this.SB.SetParts(part1_width)
        this.SB.SetText(ver_str, 2)
    }

    _ApplyWindowIcon() {
        icon_path := A_ScriptDir . "\icon\UCLC.ico"
        if !FileExist(icon_path)
            return
        sm_cx := DllCall("GetSystemMetrics", "Int", 49, "Int")
        sm_cy := DllCall("GetSystemMetrics", "Int", 50, "Int")
        lg_cx := DllCall("GetSystemMetrics", "Int", 11, "Int")
        lg_cy := DllCall("GetSystemMetrics", "Int", 12, "Int")
        if (sm_cx <= 0 || sm_cy <= 0) {
            sm_cx := 16
            sm_cy := 16
        }
        if (lg_cx <= 0 || lg_cy <= 0) {
            lg_cx := 32
            lg_cy := 32
        }
        h_sm := DllCall("LoadImageW", "Ptr", 0, "Str", icon_path, "UInt", 1, "Int", sm_cx, "Int", sm_cy, "UInt", 0x0010, "Ptr")
        h_lg := DllCall("LoadImageW", "Ptr", 0, "Str", icon_path, "UInt", 1, "Int", lg_cx, "Int", lg_cy, "UInt", 0x0010, "Ptr")
        if (h_sm) {
            this._icon_sm := h_sm
            try DllCall("SendMessageW", "Ptr", this.Hwnd, "UInt", 0x0080, "Ptr", 0, "Ptr", h_sm)
        }
        if (h_lg) {
            this._icon_lg := h_lg
            try DllCall("SendMessageW", "Ptr", this.Hwnd, "UInt", 0x0080, "Ptr", 1, "Ptr", h_lg)
        }
    }

    ReleaseIcons() {
        if (this._icon_sm) {
            try DllCall("DestroyIcon", "Ptr", this._icon_sm)
            this._icon_sm := 0
        }
        if (this._icon_lg) {
            try DllCall("DestroyIcon", "Ptr", this._icon_lg)
            this._icon_lg := 0
        }
    }

    __Delete() {
        try this.ReleaseIcons()
    }
}

class SettingsShell {
    static instance := ""
    static _core_bridge := ""
    static _intel_client := ""
    static _edge_client := ""
    static _module_host := ""
    static OnConfigSaved := ""

    static SetCoreBridge(bridge) {
        SettingsShell._core_bridge := bridge
    }

    static SetIntelClient(intel) {
        SettingsShell._intel_client := intel
    }

    static SetEdgeClient(edge) {
        SettingsShell._edge_client := edge
    }

    static SetModuleHost(host) {
        SettingsShell._module_host := host
    }

    static GetCoreBridge() {
        return SettingsShell._core_bridge
    }

    static GetIntelClient() {
        return SettingsShell._intel_client
    }

    static GetEdgeClient() {
        return SettingsShell._edge_client
    }

    static GetModuleHost() {
        return SettingsShell._module_host
    }

    static _NotifyConfigSaved() {
        if IsObject(SettingsShell.OnConfigSaved) {
            try SettingsShell.OnConfigSaved.Call()
        }
    }

    static GetActiveHwnd() {
        try {
            if (IsObject(SettingsShell.instance) && SettingsShell.instance.IsValid() && IsObject(SettingsShell.instance.gui))
                return SettingsShell.instance.gui.Hwnd
        } catch {
        }
        return 0
    }

    static Show() {
        if (!IsObject(SettingsShell.instance) || !SettingsShell.instance.IsValid())
            SettingsShell.instance := SettingsShell()
        SettingsShell.instance.ShowWindow()
    }

    static RefreshUpdateNotice() {
        if (!IsObject(SettingsShell.instance) || !SettingsShell.instance.IsValid())
            return 0
        return SettingsShell.instance._RefreshUpdateNoticePages()
    }

    __New(model := "", opts := "") {
        this._core_bridge := SettingsShell._GetOpt(opts, "core_bridge", "")
        if (!IsObject(this._core_bridge))
            this._core_bridge := SettingsShell.GetCoreBridge()
        this._intel_client := SettingsShell._GetOpt(opts, "intel_client", "")
        if (!IsObject(this._intel_client))
            this._intel_client := SettingsShell.GetIntelClient()
        this._edge_client := SettingsShell._GetOpt(opts, "edge_client", "")
        if (!IsObject(this._edge_client))
            this._edge_client := SettingsShell.GetEdgeClient()
        this._module_host := SettingsShell._GetOpt(opts, "module_host", "")
        if (!IsObject(this._module_host))
            this._module_host := SettingsShell.GetModuleHost()

        this.model := IsObject(model) ? model : SettingsModel(this.GetCoreBridge(), ObjBindMethod(this, "GetHwnd"))
        this.pages := []
        this.page_map := Map()
        this.active_tab_idx := 1
        this.active_modal_hwnd := 0
        this._disposed := false
        this._hooks_bound := false
        this._is_valid := true
        this._closed_via_on_close := false

        headless := SettingsShell._GetOpt(opts, "headless", false) ? true : false
        reload_from_disk := SettingsShell._GetOpt(opts, "reload_from_disk", true)
        ver_str := SettingsShell._GetOpt(opts, "version", "")
        if (ver_str == "" && IsSet(AppSettings) && HasProp(AppSettings, "Version"))
            try ver_str := AppSettings.Version

        tab_specs := SettingsPageRegistry.ListTabPages()
        tab_titles := []
        for spec in tab_specs
            tab_titles.Push(spec.title != "" ? spec.title : spec.id)

        this.gui := SettingsShellGui(tab_titles, ver_str)
        this.view := this.gui

        try {
            if (!headless) {
                if (IsSet(AppSettings) && HasMethod(AppSettings, "Init") && IsObject(this.model) && HasMethod(this.model, "init"))
                    this.model.init(reload_from_disk ? true : false)
            }

            for idx, spec in tab_specs {
                page := SettingsShell._InvokeFactory(spec.factory)
                this.pages.Push(page)
                this.page_map[spec.id] := page
                this.gui.tabs.UseTab(idx)
                if (IsObject(page) && HasMethod(page, "Build"))
                    page.Build(this.gui, this)
                if (IsObject(page) && HasMethod(page, "Bind"))
                    page.Bind(this)
                if (IsObject(page) && HasMethod(page, "Load"))
                    page.Load(this)
            }

            this.gui.tabs.UseTab()
            this.gui.tabs.OnEvent("Change", ObjBindMethod(this, "OnTabChange"))
            this.gui.OnEvent("Close", ObjBindMethod(this, "OnClose"))
            SettingsShell.instance := this
        } catch Error as e {
            this.Dispose()
            throw e
        }
    }

    static _GetOpt(opts, key, default_val := "") {
        if !IsObject(opts)
            return default_val
        if (opts is Map)
            return opts.Has(key) ? opts[key] : default_val
        if ObjHasOwnProp(opts, key)
            return opts.%key%
        if HasProp(opts, key)
            return opts.%key%
        return default_val
    }

    static _InvokeFactory(factory) {
        if IsObject(factory) && HasMethod(factory, "Call")
            return factory.Call()
        return factory()
    }

    IsValid() {
        return (this.HasProp("_is_valid") && this._is_valid && !this._disposed) ? true : false
    }

    GetHwnd() {
        if (!this.IsValid())
            return 0
        try {
            if IsObject(this.gui)
                return this.gui.Hwnd
        } catch {
        }
        return 0
    }

    GetCoreBridge() {
        if (this.HasProp("_core_bridge") && IsObject(this._core_bridge))
            return this._core_bridge
        return SettingsShell.GetCoreBridge()
    }

    GetIntelClient() {
        if (this.HasProp("_intel_client") && IsObject(this._intel_client))
            return this._intel_client
        return SettingsShell.GetIntelClient()
    }

    GetEdgeClient() {
        if (this.HasProp("_edge_client") && IsObject(this._edge_client))
            return this._edge_client
        return SettingsShell.GetEdgeClient()
    }

    GetModuleHost() {
        if (this.HasProp("_module_host") && IsObject(this._module_host))
            return this._module_host
        return SettingsShell.GetModuleHost()
    }

    GetPage(id) {
        return this.page_map.Has(id) ? this.page_map[id] : ""
    }

    GetActivePage() {
        idx := this.active_tab_idx
        if (idx >= 1 && idx <= this.pages.Length)
            return this.pages[idx]
        return ""
    }

    SetStatus(text) {
        if (!this.IsValid())
            return
        try {
            if IsObject(this.gui) && this.gui.HasProp("SB")
                this.gui.SB.SetText(text)
        } catch {
        }
    }

    GetActiveModalOwner() {
        if (this.active_modal_hwnd)
            return this.active_modal_hwnd
        return this.GetHwnd()
    }

    RegisterActiveModal(hwnd) {
        this.active_modal_hwnd := hwnd ? hwnd : 0
    }

    ClearActiveModal(hwnd := 0) {
        if (!hwnd || hwnd == this.active_modal_hwnd)
            this.active_modal_hwnd := 0
    }

    ShowModalMsgBox(text, title, options := "", owner_hwnd := 0) {
        target_owner := owner_hwnd ? owner_hwnd : this.GetActiveModalOwner()
        return UiModalHelper.ShowModalMsgBox(text, title, options, target_owner)
    }

    ShowWindow() {
        if (!this.IsValid())
            return
        if (!this._hooks_bound) {
            this._on_key_down_bound := ObjBindMethod(this, "OnKeyDown")
            this._on_lbutton_down_bound := ObjBindMethod(this, "OnLButtonDown")
            this._on_mouse_move_bound := ObjBindMethod(this, "OnMouseMove")
            OnMessage(0x0100, this._on_key_down_bound)
            OnMessage(0x0201, this._on_lbutton_down_bound)
            OnMessage(0x0200, this._on_mouse_move_bound)
            this._hooks_bound := true
        }
        this.gui.Show("w550 h495")
        try WinActivate(this.gui.Hwnd)
        page := this.GetActivePage()
        if (IsObject(page) && HasMethod(page, "OnActivate"))
            page.OnActivate(this)
    }

    SwitchTab(idx) {
        try {
            idx := Integer(idx)
        } catch Error {
            return false
        }
        if (idx < 1 || idx > this.pages.Length)
            return false
        if (idx == this.active_tab_idx) {
            if IsObject(this.gui) {
                try this.gui.tabs.Value := idx
            }
            return true
        }
        prev_idx := this.active_tab_idx
        prev_page := (prev_idx >= 1 && prev_idx <= this.pages.Length) ? this.pages[prev_idx] : ""
        next_page := this.pages[idx]
        this.active_tab_idx := idx
        if IsObject(this.gui) {
            try this.gui.tabs.Value := idx
        }
        if (IsObject(prev_page) && HasMethod(prev_page, "OnDeactivate"))
            prev_page.OnDeactivate(this)
        if (IsObject(next_page) && HasMethod(next_page, "OnActivate"))
            next_page.OnActivate(this)
        return true
    }

    OnTabChange(*) {
        new_idx := this.gui.tabs.Value
        this.SwitchTab(new_idx)
    }

    HasUnsavedChanges() {
        if (IsSet(AppSettings)) {
            try {
                if (HasProp(AppSettings, "commands_obj") && IsObject(this.model) && HasMethod(this.model, "check_dirty")) {
                    has_baseline := !HasProp(this.model, "original_json_str") || this.model.original_json_str != ""
                    if (has_baseline && this.model.check_dirty(AppSettings.commands_obj))
                        return true
                }
            } catch {
            }
        }
        for page in this.pages {
            if (IsObject(page) && HasMethod(page, "HasUnsavedChanges")) {
                try {
                    if (page.HasUnsavedChanges() == true)
                        return true
                }
            }
        }
        return false
    }

    GetUnsavedSummary() {
        parts := []
        for page in this.pages {
            if (IsObject(page) && HasMethod(page, "GetUnsavedSummary")) {
                summary := ""
                try summary := page.GetUnsavedSummary()
                if (summary != "")
                    parts.Push(summary)
            }
        }
        if (IsSet(AppSettings) && IsObject(this.model) && HasMethod(this.model, "get_unsaved_changes_summary")) {
            try {
                if (HasProp(AppSettings, "commands_obj") && HasMethod(this.model, "check_dirty")) {
                    has_baseline := !HasProp(this.model, "original_json_str") || this.model.original_json_str != ""
                    if (has_baseline && this.model.check_dirty(AppSettings.commands_obj)) {
                        model_summary := this.model.get_unsaved_changes_summary(AppSettings.commands_obj)
                        if (model_summary != "")
                            parts.Push(model_summary)
                    }
                }
            } catch {
            }
        }
        out := ""
        for part in parts
            out .= (out == "" ? "" : "`n") . part
        return out
    }

    FlushAllPending(notify := true) {
        ok := true
        for page in this.pages {
            if (IsObject(page) && HasMethod(page, "FlushPending")) {
                try {
                    if (page.FlushPending() == false)
                        ok := false
                } catch {
                    ok := false
                }
            }
        }
        if (ok && notify)
            SettingsShell._NotifyConfigSaved()
        return ok
    }

    SaveAllChanges() {
        if (!this.FlushAllPending(false))
            return false
        for page in this.pages {
            if (IsObject(page) && HasMethod(page, "Save")) {
                if (page.Save() == false)
                    return false
            }
        }
        if (IsSet(AppSettings) && HasProp(AppSettings, "commands_obj") && IsObject(this.model) && HasMethod(this.model, "check_dirty")) {
            has_baseline := !HasProp(this.model, "original_json_str") || this.model.original_json_str != ""
            if (has_baseline && this.model.check_dirty(AppSettings.commands_obj)) {
                if (!HasMethod(this.model, "flush_commands_json") || !this.model.flush_commands_json(AppSettings.commands_obj))
                    return false
                this.model.reset_commands_baseline()
            }
        }
        SettingsShell._NotifyConfigSaved()
        return true
    }

    RefreshAllPages(sb_msg := "") {
        if (IsObject(this.model) && HasMethod(this.model, "reset_commands_baseline"))
            this.model.reset_commands_baseline()
        for page in this.pages {
            if (IsObject(page) && HasMethod(page, "Load"))
                page.Load(this)
        }
        if (sb_msg != "")
            this.SetStatus(sb_msg)
    }

    _RefreshUpdateNoticePages() {
        count := 0
        for page in this.pages {
            if (IsObject(page) && HasMethod(page, "RefreshUpdateNotice")) {
                try page.RefreshUpdateNotice()
                count += 1
            }
        }
        return count
    }

    OnKeyDown(wParam, lParam, msg, hwnd) {
        if (!this.IsValid())
            return ""
        page := this.GetActivePage()
        if (IsObject(page) && HasMethod(page, "OnKeyDown"))
            return page.OnKeyDown(wParam, lParam, msg, hwnd)
        return ""
    }

    OnLButtonDown(wParam, lParam, msg, hwnd) {
        if (!this.IsValid())
            return ""
        page := this.GetActivePage()
        if (IsObject(page) && HasMethod(page, "OnLButtonDown"))
            return page.OnLButtonDown(wParam, lParam, msg, hwnd)
        return ""
    }

    OnMouseMove(wParam, lParam, msg, hwnd) {
        if (!this.IsValid())
            return
        static prev_hwnd := 0
        static last_tip := ""
        if (hwnd == prev_hwnd)
            return
        prev_hwnd := hwnd
        try {
            gui_ctrl := GuiCtrlFromHwnd(hwnd)
            if (gui_ctrl && gui_ctrl.HasProp("ToolTip") && gui_ctrl.ToolTip != "") {
                this.SetStatus(gui_ctrl.ToolTip)
                last_tip := gui_ctrl.ToolTip
            } else if (last_tip != "") {
                this.SetStatus("")
                last_tip := ""
            }
        } catch {
            if (last_tip != "") {
                this.SetStatus("")
                last_tip := ""
            }
        }
    }

    OnClose(*) {
        if (this._disposed)
            return false
        for page in this.pages {
            if (IsObject(page) && HasMethod(page, "SyncDraft"))
                try page.SyncDraft()
        }
        if (this.HasUnsavedChanges()) {
            summary := this.GetUnsavedSummary()
            result := this.ShowModalMsgBox("当前配置有未保存的修改：`n`n" summary "`n`n是否在退出前保存？", "未保存的修改", "YesNoCancel Icon?")
            if (result == "Cancel")
                return true
            if (result == "Yes") {
                if (!this.SaveAllChanges())
                    return true
            } else if (result == "No") {
                if (IsObject(this.model) && HasMethod(this.model, "rollback_commands"))
                    this.model.rollback_commands()
                for page in this.pages {
                    if (IsObject(page) && HasMethod(page, "Rollback"))
                        try page.Rollback()
                }
            } else {
                return true
            }
        } else {
            if (!this.FlushAllPending(false))
                return true
        }
        this._closed_via_on_close := true
        this.Dispose()
        return false
    }

    Dispose() {
        if (this._disposed)
            return
        this._disposed := true
        this._is_valid := false
        if (this.HasProp("_hooks_bound") && this._hooks_bound) {
            if (this.HasProp("_on_key_down_bound") && this._on_key_down_bound)
                try OnMessage(0x0100, this._on_key_down_bound, 0)
            if (this.HasProp("_on_lbutton_down_bound") && this._on_lbutton_down_bound)
                try OnMessage(0x0201, this._on_lbutton_down_bound, 0)
            if (this.HasProp("_on_mouse_move_bound") && this._on_mouse_move_bound)
                try OnMessage(0x0200, this._on_mouse_move_bound, 0)
            this._hooks_bound := false
        }
        for page in this.pages {
            if IsObject(page) {
                if (!this._closed_via_on_close && HasMethod(page, "FlushPending"))
                    try page.FlushPending()
                if HasMethod(page, "Dispose")
                    try page.Dispose()
            }
        }
        if IsObject(this.gui) {
            try this.gui.Destroy()
            if HasMethod(this.gui, "ReleaseIcons")
                try this.gui.ReleaseIcons()
        }
        if (SettingsShell.instance == this)
            SettingsShell.instance := ""
    }
}

show_settings_gui(*) => SettingsShell.Show()
ShowSettingsGUI(*) => SettingsShell.Show()

class SettingsController {
    static instance {
        get {
            return SettingsShell.instance
        }
        set {
            SettingsShell.instance := value
        }
    }

    static RefreshUpdateNotice() {
        return SettingsShell.RefreshUpdateNotice()
    }
}
