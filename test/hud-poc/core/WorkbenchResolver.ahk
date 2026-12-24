#Requires AutoHotkey v2.0
#Include ..\..\..\Lib\JSON.ahk

class WorkbenchResolver {
    mapping := Map()
    com_wb_id_map := Map(
        "PrtCfg",                  "CATPcfPartWkb",
        "Assembly",                "CATAifAssemblyWkb",
        "CATShapeDesignWorkbench", "CATShapeDesignWorkbenchWkb",
        "CATSketcherWorkbench",    "CATSKUCS0WKSWks",
        "Drw",                     "CATDrwDrwWkb",
        "CATSheetMetalDesign",     "CATSmdSheetMetalDesignWkb",
        "CATGenerativeSheetMetal", "CATSmdSheetMetalDesignWkb",
        "FreeStyle",               "CATFstFreeStyleWkb",
        "DMU",                     "CATDmuDMUNavigatorWkb"
    )

    __New(mapping_json_path := "") {
        if (mapping_json_path == "") {
            SplitPath(A_LineFile, , &coreDir)
            SplitPath(coreDir, , &hudDir)
            SplitPath(hudDir, , &testDir)
            SplitPath(testDir, , &repoRoot)
            mapping_json_path := repoRoot "\data\workbench_mapping.json"
        }
        try {
            if !FileExist(mapping_json_path)
                return
            f := FileOpen(mapping_json_path, "r", "UTF-8")
            text := f.Read()
            f.Close()
            parsed := JSON.parse(text, false, true)
            if (parsed is Map && parsed.Has("mapping")) {
                mp := parsed["mapping"]
                if (mp is Map)
                    this.mapping := mp
            }
        } catch {
        }
    }

    _FindKeyCI(m, target) {
        if !(m is Map)
            return ""
        needle := String(target)
        for k in m {
            if (StrCompare(String(k), needle, false) == 0)
                return k
        }
        return ""
    }

    Resolve(raw_com_id, user_wb_map := "") {
        raw := Trim(String(raw_com_id))
        if (raw == "")
            return "CATAfrGeneralWks"

        if (user_wb_map is Map) {
            hit_user := this._FindKeyCI(user_wb_map, raw)
            if (hit_user != "")
                return hit_user
        }

        hit_std := this._FindKeyCI(this.mapping, raw)
        if (hit_std != "")
            return hit_std

        hit_com := this._FindKeyCI(this.com_wb_id_map, raw)
        if (hit_com != "") {
            mapped := this.com_wb_id_map[hit_com]
            if (user_wb_map is Map) {
                hit_mapped := this._FindKeyCI(user_wb_map, mapped)
                if (hit_mapped != "")
                    return hit_mapped
            }
            return mapped
        }

        return "CATAfrGeneralWks"
    }

    GetDisplayName(wb_id) {
        id := Trim(String(wb_id))
        if (id == "")
            return "通用"

        real_key := this._FindKeyCI(this.mapping, id)
        if (real_key != "") {
            info := this.mapping[real_key]
            if (info is Map) {
                cn_key := this._FindKeyCI(info, "Simplified_Chinese")
                if (cn_key != "") {
                    cn_name := Trim(String(info[cn_key]))
                    if (cn_name != "")
                        return cn_name
                }
            }
        }

        short := id
        if (SubStr(short, 1, 6) == "CATAfr")
            short := SubStr(short, 7)
        else if (SubStr(short, 1, 6) == "CATAif")
            short := SubStr(short, 7)
        else if (SubStr(short, 1, 3) == "CAT")
            short := SubStr(short, 4)
        if (short == "")
            short := id
        if (StrLen(short) > 16)
            short := SubStr(short, -16)
        return short
    }
}
