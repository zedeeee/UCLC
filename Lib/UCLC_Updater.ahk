#Requires AutoHotkey v2.0
#Include "UCLC_Core.ahk"
#Include "..\src\ui\UiBootstrap.ahk"

class UCLCUpdater {
    static isChecking := false

    static CheckForUpdate(isManual := false, parentGui := "") {
        if (this.isChecking)
            return
        if (!isManual && AppSettings.IsDev)
            return
        if (!AppSettings.Updater_Enabled && !isManual)
            return

        ; 判断是否满足24小时检查间隔
        if (!isManual) {
            last_time := StateManager.Get("LastCheckTime", "")
            if (last_time == "" && AppSettings.Updater_LastCheckTime != "")
                last_time := AppSettings.Updater_LastCheckTime
            if (last_time != "") {
                try {
                    diff := DateDiff(A_Now, last_time, "Hours")
                    if (diff < 24)
                        return
                }
            }
        }

        ; 如果静默检查满足条件，更新 LastCheckTime
        if (!isManual) {
            AppSettings.SaveUpdaterConfig("LastCheckTime", FormatTime(A_Now, "yyyyMMddHHmmss"))
        }

        this.SendAsyncRequest(isManual, parentGui)
    }

    static SendAsyncRequest(isManual, parentGui) {
        this.isChecking := true
        if (isManual) {
            try Logger.tooltip("正在检查新版本...", 1500)
        }
        try {
            req := ComObject("Msxml2.XMLHTTP")
            ; 根据 Channel 决定 API 接口
            if (AppSettings.Updater_Channel != "Preview") {
                url := "https://api.github.com/repos/zedeeee/UCLC/releases/latest"
            } else {
                url := "https://api.github.com/repos/zedeeee/UCLC/releases"
            }
            
            req.open("GET", url, true) 
            req.setRequestHeader("User-Agent", "UCLC-Updater/" . AppSettings.Version)
            req.setRequestHeader("Cache-Control", "no-cache")
            req.onreadystatechange := ObjBindMethod(this, "OnResponse", req, isManual, parentGui)
            req.send()
        } catch Error as e {
            this.isChecking := false
            if (isManual) {
                if (parentGui)
                    try parentGui.Opt("+OwnDialogs")
                MsgBox("创建网络请求失败: " . e.Message, "检查更新", "IconX")
            }
        }
    }

    static OnResponse(req, isManual, parentGui) {
        if (req.readyState != 4)
            return

        this.isChecking := false

        ; 清理 COM 对象回调引用，防止内存泄漏
        try req.onreadystatechange := ""

        if (req.status == 200) {
            try {
                response := JSON.parse(req.responseText)
                
                latestVersion := ""
                releaseNotes := ""
                downloadUrl := ""
                is_preview := false

                if (AppSettings.Updater_Channel == "Preview") {
                    ; 取返回数组的第一个元素
                    if (Type(response) == "Array" && response.Length > 0) {
                        target := response[1]
                        latestVersion := target.Has("tag_name") ? target["tag_name"] : ""
                        releaseNotes := (target.Has("body") && target["body"] != "") ? target["body"] : "暂无更新说明。"
                        downloadUrl := target.Has("html_url") ? target["html_url"] : ""
                        is_preview := target.Has("prerelease") ? target["prerelease"] : false
                    } else {
                        throw(Error("无法解析 Releases 数组"))
                    }
                } else {
                    ; Stable 直接返回的是单一 Object
                    latestVersion := response.Has("tag_name") ? response["tag_name"] : ""
                    releaseNotes := (response.Has("body") && response["body"] != "") ? response["body"] : "暂无更新说明。"
                    downloadUrl := response.Has("html_url") ? response["html_url"] : ""
                    is_preview := response.Has("prerelease") ? response["prerelease"] : false
                }
                
                ; 判断是否跳过该版本
                if (!isManual && latestVersion == AppSettings.Updater_SkippedVersion) 
                    return

                if ((isManual && AppSettings.IsDev) || this.CompareVersion(latestVersion, AppSettings.Version) > 0) {
                    StateManager.Set("AvailableUpdateVersion", latestVersion)
                    StateManager.Set("LatestReleaseNotes", releaseNotes)
                    StateManager.Set("LatestDownloadUrl", downloadUrl)
                    StateManager.Set("LatestIsPreview", is_preview ? "1" : "0")
                    if IsSet(add_coustom_tray_menu)
                        try add_coustom_tray_menu()
                    if IsSet(SettingsController)
                        try SettingsController.RefreshUpdateNotice()
                    
                    if (!isManual) {
                        lastVer := StateManager.Get("LastPromptVersion", "")
                        lastDate := StateManager.Get("LastPromptDate", "")
                        today := FormatTime(A_Now, "yyyyMMdd")
                        if (latestVersion == lastVer && today == lastDate)
                            return
                        StateManager.Set("LastPromptVersion", latestVersion)
                        StateManager.Set("LastPromptDate", today)
                        ver_tag := is_preview ? " [预览版]" : " [稳定版]"
                        try TrayTip("✨ 发现新版本 " latestVersion ver_tag, "【UCLC】更新提醒", "Iconi")
                    } else {
                        if IsSet(ShowUpdateGUI)
                            try ShowUpdateGUI(latestVersion, AppSettings.Version, releaseNotes, downloadUrl, parentGui)
                    }
                } else {
                    StateManager.Set("AvailableUpdateVersion", "")
                    if IsSet(add_coustom_tray_menu)
                        try add_coustom_tray_menu()
                    if IsSet(SettingsController)
                        try SettingsController.RefreshUpdateNotice()
                    if (isManual) {
                        if (parentGui)
                            try parentGui.Opt("+OwnDialogs")
                        MsgBox("当前已经是最新版本。", "检查更新", "Iconi")
                    }
                }
            } catch Error as e {
                if (isManual) {
                    if (parentGui)
                        try parentGui.Opt("+OwnDialogs")
                    MsgBox("解析更新数据失败: " . e.Message, "检查更新", "IconX")
                }
            }
        } else if (isManual) {
            if (parentGui)
                try parentGui.Opt("+OwnDialogs")
            MsgBox("网络请求失败，无法连接到 GitHub。状态码: " . req.status, "检查更新", "IconX")
        }
    }

    static CompareVersion(v1, v2) {
        static semverRe := "^v?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$"

        s1 := ""
        s2 := ""
        try s1 := Trim(String(v1), " `t`r`n")
        try s2 := Trim(String(v2), " `t`r`n")

        ok1 := RegExMatch(s1, semverRe, &m1)
        ok2 := RegExMatch(s2, semverRe, &m2)

        if (!ok1 && !ok2)
            return 0
        if (ok1 && !ok2)
            return 1
        if (!ok1 && ok2)
            return -1

        ; 1. 比较 Major / Minor / Patch
        loop 3 {
            cmp := this._CompareNumericStrings(m1[A_Index], m2[A_Index])
            if (cmp != 0)
                return cmp
        }

        ; 2. 比较 Prerelease（忽略 +build 元数据）
        pre1 := (m1.Count >= 4) ? m1[4] : ""
        pre2 := (m2.Count >= 4) ? m2[4] : ""

        if (pre1 == "" && pre2 == "")
            return 0
        if (pre1 == "" && pre2 != "")
            return 1
        if (pre1 != "" && pre2 == "")
            return -1

        arr1 := StrSplit(pre1, ".")
        arr2 := StrSplit(pre2, ".")
        minLen := Min(arr1.Length, arr2.Length)

        loop minLen {
            id1 := arr1[A_Index]
            id2 := arr2[A_Index]
            if (id1 == id2)
                continue

            isNum1 := RegExMatch(id1, "^\d+$")
            isNum2 := RegExMatch(id2, "^\d+$")

            if (isNum1 && isNum2) {
                cmp := this._CompareNumericStrings(id1, id2)
                if (cmp != 0)
                    return cmp
            } else if (isNum1 && !isNum2) {
                return -1
            } else if (!isNum1 && isNum2) {
                return 1
            } else {
                ; 兼容无点号连接的 <alpha-prefix><digits>（例如 rc10 > rc2）
                if (RegExMatch(id1, "^([A-Za-z-]+)(\d+)$", &p1)
                    && RegExMatch(id2, "^([A-Za-z-]+)(\d+)$", &p2)
                    && p1[1] == p2[1]) {
                    cmp := this._CompareNumericStrings(p1[2], p2[2])
                    if (cmp != 0)
                        return cmp
                } else {
                    cmp := StrCompare(id1, id2, 1)
                    if (cmp != 0)
                        return cmp > 0 ? 1 : -1
                }
            }
        }

        return arr1.Length > arr2.Length ? 1 : (arr1.Length < arr2.Length ? -1 : 0)
    }

    static _CompareNumericStrings(a, b) {
        try {
            ia := Integer(a)
            ib := Integer(b)
            return ia > ib ? 1 : (ia < ib ? -1 : 0)
        } catch {
            na := LTrim(a, "0")
            nb := LTrim(b, "0")
            la := StrLen(na)
            lb := StrLen(nb)
            if (la != lb)
                return la > lb ? 1 : -1
            cmp := StrCompare(na, nb, 1)
            return cmp > 0 ? 1 : (cmp < 0 ? -1 : 0)
        }
    }
}
