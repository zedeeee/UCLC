#Requires AutoHotKey v2.0
#SingleInstance Force
SetTitleMatchMode 2
A_MaxHotkeysPerInterval := 1000
A_MenuMaskKey := "vkE8"
try ProcessSetPriority("High")

;@Ahk2Exe-SetName UCLC
;@Ahk2Exe-SetDescription UCLC - Use CATIA Like AutoCAD
;@Ahk2Exe-SetProductName UCLC
;@Ahk2Exe-SetCopyright Copyright (c) zedeeee (MIT License)
;@Ahk2Exe-SetOrigFilename UCLC.exe

; === UCLC 核心基础库 ===
#Include Lib\UCLC_Trace.ahk
#Include Lib\UCLC_System.ahk
#Include Lib\UCLC_WinWheel.ahk
#Include Lib\CATIA_Connector.ahk
#Include Lib\UCLC_PEFactoryFinder.ahk
#Include Lib\UCLC_Core.ahk
#Include src\shell\CoreBridge.ahk
#Include src\shell\CatiaIntelClient.ahk
#Include src\shell\CommandCaptureHook.ahk
#Include src\shell\EdgeAdvisorClient.ahk
#Include src\shell\ShellBootstrap.ahk
#Include Lib\HUD\DpiMonitorHelper.ahk
#Include Lib\HUD\GdipLayeredRenderer.ahk
#Include Lib\HUD\BlindTypingInput.ahk
#Include Lib\UCLC_Actions.ahk
#Include Actions\catia_edge_advisor\CatiaEdgeAdvisor.ahk
#Include src\shell\TrayShell.ahk
#Include src\shell\SubprocessHost.ahk
#Include Lib\UCLC_Updater.ahk
#Include src\shell\InputShell.ahk
; === UCLC 核心基础库 ===

app := UCLCApp()
app.Run()
