#Requires AutoHotkey v2.0

#Include "UiCommon.ahk"
#Include "Dialogs.ahk"
#Include "SettingsModel.ahk"
#Include "SettingsShell.ahk"
#Include "..\shell\TrayShell.ahk"
#Include "pages\CmdImportModal.ahk"
#Include "pages\ShortcutImportModal.ahk"
#Include "pages\CommandsPage.ahk"
#Include "pages\IntegrationHostPage.ahk"
#Include "pages\GeneralPage.ahk"
#Include "pages\AdvancedPage.ahk"
#Include "pages\integration\CatiaMButtonPage.ahk"
#Include "pages\integration\AutoImePage.ahk"
#Include "pages\integration\DesktopExtrasPages.ahk"
#Include "pages\integration\CatiaEnginePage.ahk"
#Include "pages\integration\HudSettingsPage.ahk"
#Include "pages\integration\ActionsPage.ahk"

class UiBootstrap {
    static BuildDesktopExtrasPageSpecs() {
        return [
            { id: "everything", title: "3. Everything 快速呼出", order: 30, factory: () => EverythingSettingsPage() },
            { id: "system_hotkeys", title: "4. 系统快捷键", order: 40, factory: () => SystemHotkeysSettingsPage() }
        ]
    }

    static BindDesktopExtrasPages(desktop_module_cls) {
        if (IsObject(desktop_module_cls) && HasMethod(desktop_module_cls, "SetSettingsPageSpecs"))
            desktop_module_cls.SetSettingsPageSpecs(UiBootstrap.BuildDesktopExtrasPageSpecs())
    }

    static RegisterAllPages(desktop_module_cls := "") {
        SettingsPageRegistry.RegisterTabPage({ id: "commands", title: "命令", order: 10, factory: () => CommandsPage() })
        SettingsPageRegistry.RegisterTabPage({ id: "integration", title: "集成", order: 20, factory: () => IntegrationHostPage() })
        SettingsPageRegistry.RegisterTabPage({ id: "general", title: "常规", order: 30, factory: () => GeneralPage() })
        SettingsPageRegistry.RegisterTabPage({ id: "advanced", title: "高级", order: 40, factory: () => AdvancedPage() })

        SettingsPageRegistry.RegisterIntegrationPage({ id: "catia_mbutton", title: "1. CATIA 中键增强", order: 10, factory: () => CatiaMButtonPage() })
        SettingsPageRegistry.RegisterIntegrationPage({ id: "auto_ime", title: "2. 输入法自动切换", order: 20, factory: () => AutoImePage() })
        SettingsPageRegistry.RegisterIntegrationPage({ id: "everything", title: "3. Everything 快速呼出", order: 30, factory: () => EverythingSettingsPage() })
        SettingsPageRegistry.RegisterIntegrationPage({ id: "system_hotkeys", title: "4. 系统快捷键", order: 40, factory: () => SystemHotkeysSettingsPage() })
        SettingsPageRegistry.RegisterIntegrationPage({ id: "catia_engine", title: "5. CATIA 通信接口", order: 50, factory: () => CatiaEnginePage() })
        SettingsPageRegistry.RegisterIntegrationPage({ id: "hud", title: "6. HUD", order: 60, factory: () => HudSettingsPage() })
        SettingsPageRegistry.RegisterIntegrationPage({ id: "actions", title: "7. 扩展 / Actions", order: 70, factory: () => ActionsPage() })

        if IsObject(desktop_module_cls)
            UiBootstrap.BindDesktopExtrasPages(desktop_module_cls)
    }
}

UiBootstrap.RegisterAllPages()
