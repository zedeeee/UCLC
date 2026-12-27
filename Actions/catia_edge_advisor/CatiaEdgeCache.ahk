#Requires AutoHotkey v2.0

/**
 * CatiaEdgeCache.ahk
 * 缓存 / 实例键 / 计时 / 配置读取（CatiaEdgeService 拆分模块）
 */
class CatiaEdgeCache {
    static _cache := Map()
    static _working_edge_query := Map()
    static _working_face_query := Map()
    static _qpc_freq := 0

    static ClearCache() {
        if IsObject(CatiaEdgeCache._cache)
            CatiaEdgeCache._cache.Clear()
        else
            CatiaEdgeCache._cache := Map()
        if IsObject(CatiaEdgeCache._working_edge_query)
            CatiaEdgeCache._working_edge_query.Clear()
        else
            CatiaEdgeCache._working_edge_query := Map()
        if IsObject(CatiaEdgeCache._working_face_query)
            CatiaEdgeCache._working_face_query.Clear()
        else
            CatiaEdgeCache._working_face_query := Map()
    }

    /**
     * 进程创建时间：严格复用已注入的 CATIAConnector / BifrostBridge 公开查询接口，均不可用时返回 0。
     */
    static _QueryProcessCreationTime(pid) {
        if (!pid)
            return 0
        ctime := 0
        if (IsSet(CATIAConnector) && CATIAConnector.HasMethod("get_process_creation_time"))
            ctime := CATIAConnector.get_process_creation_time(pid)
        else if (IsSet(BifrostBridge) && BifrostBridge.HasMethod("get_process_creation_time"))
            ctime := BifrostBridge.get_process_creation_time(pid)
        return ctime
    }

    /**
     * 实例键：pid|ctime，用于隔离多 CATIA 实例缓存；hwnd / pid / ctime 任一不可得则返回 ""。
     */
    static GetInstanceKey(hwnd) {
        if (!hwnd)
            return ""
        pid := 0
        try {
            pid := WinGetPID("ahk_id " . hwnd)
        } catch Error as err { ; expected: window may not exist
            pid := 0
        }
        if (!pid)
            return ""
        ctime := 0
        try {
            ctime := CatiaEdgeCache._QueryProcessCreationTime(pid)
        } catch Error as err {
            OutputDebug("[CatiaEdgeCache] GetInstanceKey: " . err.Message . (err.Extra != "" ? " | " . err.Extra : ""))
            ctime := 0
        }
        if (!ctime)
            return ""
        return pid . "|" . ctime
    }

    /**
     * 缓存键：inst_key|doc_name|scope|body_key|sig（不额外触发 COM FullName）。
     */
    static MakeCacheKey(inst_key, doc_name, scope, body_key, sig) {
        if (inst_key == "")
            return ""
        return inst_key . "|" . doc_name . "|" . scope . "|" . body_key . "|" . sig
    }

    static ClearCacheForInstance(inst_key) {
        keys := []
        for k, entry in CatiaEdgeCache._cache {
            if IsObject(entry) && entry.HasOwnProp("inst_key") && entry.inst_key == inst_key
                keys.Push(k)
        }
        for k in keys
            CatiaEdgeCache._cache.Delete(k)
        if IsObject(CatiaEdgeCache._working_edge_query) && CatiaEdgeCache._working_edge_query.Has(inst_key)
            CatiaEdgeCache._working_edge_query.Delete(inst_key)
        if IsObject(CatiaEdgeCache._working_face_query) && CatiaEdgeCache._working_face_query.Has(inst_key)
            CatiaEdgeCache._working_face_query.Delete(inst_key)
        return keys.Length
    }

    static EvictDeadCache(alive_keys_map := "") {
        keys := []
        dead_inst := Map()
        ctime_map := Map()
        for k, entry in CatiaEdgeCache._cache {
            if !IsObject(entry) {
                keys.Push(k)
                continue
            }
            inst_key := ""
            try inst_key := entry.inst_key
            if (IsObject(alive_keys_map) && alive_keys_map.Has(inst_key))
                continue
            pid := 0
            entry_ctime := ""
            try {
                pid := entry.pid
                entry_ctime := entry.ctime
            }
            pid_key := String(pid)
            ctime := 0
            if ctime_map.Has(pid_key) {
                ctime := ctime_map[pid_key]
            } else {
                try ctime := CatiaEdgeCache._QueryProcessCreationTime(pid)
                ctime_map[pid_key] := ctime
            }
            if (!ctime || String(ctime) != String(entry_ctime)) {
                keys.Push(k)
                alive_ik := ""
                try alive_ik := entry.inst_key
                if (alive_ik != "")
                    dead_inst[alive_ik] := true
            }
        }
        for k in keys
            CatiaEdgeCache._cache.Delete(k)

        if IsObject(CatiaEdgeCache._working_edge_query) {
            if IsObject(alive_keys_map) {
                qkeys := []
                for qk, qv in CatiaEdgeCache._working_edge_query {
                    if !alive_keys_map.Has(qk)
                        qkeys.Push(qk)
                }
                for qk in qkeys
                    CatiaEdgeCache._working_edge_query.Delete(qk)
            } else {
                for ik, _v in dead_inst {
                    if CatiaEdgeCache._working_edge_query.Has(ik)
                        CatiaEdgeCache._working_edge_query.Delete(ik)
                }
            }
        }
        if IsObject(CatiaEdgeCache._working_face_query) {
            if IsObject(alive_keys_map) {
                qkeys := []
                for qk, qv in CatiaEdgeCache._working_face_query {
                    if !alive_keys_map.Has(qk)
                        qkeys.Push(qk)
                }
                for qk in qkeys
                    CatiaEdgeCache._working_face_query.Delete(qk)
            } else {
                for ik, _v in dead_inst {
                    if CatiaEdgeCache._working_face_query.Has(ik)
                        CatiaEdgeCache._working_face_query.Delete(ik)
                }
            }
        }
        return keys.Length
    }

    static _CacheStore(key, data) {
        if (key == "")
            return
        if (CatiaEdgeCache._cache.Count >= 16) {
            keys := []
            for k in CatiaEdgeCache._cache
                keys.Push(k)
            keep := Floor(keys.Length / 2)
            if (keep < 1)
                keep := 1
            i := 1
            while (i <= keep && i <= keys.Length) {
                CatiaEdgeCache._cache.Delete(keys[i])
                i += 1
            }
        }
        CatiaEdgeCache._cache[key] := data
    }

    static _QPC() {
        if (CatiaEdgeCache._qpc_freq == 0) {
            freq := 0
            try {
                DllCall("QueryPerformanceFrequency", "Int64*", &freq)
            } catch Error as err { ; expected: QPC unavailable, fall back to default
                freq := 0
            }
            if (!freq || freq <= 0)
                freq := 10000000
            CatiaEdgeCache._qpc_freq := freq
        }
        cnt := 0
        try {
            DllCall("QueryPerformanceCounter", "Int64*", &cnt)
        } catch Error as err { ; expected: QPC unavailable
            cnt := 0
        }
        return cnt
    }

    static _ElapsedMs(start_tick) {
        if (CatiaEdgeCache._qpc_freq <= 0)
            CatiaEdgeCache._QPC()
        return (CatiaEdgeCache._QPC() - start_tick) * 1000.0 / CatiaEdgeCache._qpc_freq
    }

    /**
     * COM SAFEARRAY / AHK Array 统一转 1-based 数值数组。
     * 先试 sa[0..n-1]，再试 MinIndex..MaxIndex；同时兼容 AHK 数组。
     */
    static _SafeArrayToArr(sa, expected_len := 0) {
        out := []
        if (!IsObject(sa))
            return out

        if (sa is Array) {
            for v in sa
                out.Push(CatiaEdgeCache._Num(v))
            return out
        }

        n := expected_len
        if (IsNumber(n) && n > 0) {
            ok0 := true
            tmp := []
            try {
                Loop n {
                    v := sa[A_Index - 1]
                    tmp.Push(CatiaEdgeCache._Num(v))
                }
            } catch Error as err { ; expected: 0-based SAFEARRAY access not supported
                ok0 := false
            }
            if (ok0 && tmp.Length == n)
                return tmp
        }

        min_i := ""
        max_i := ""
        try {
            min_i := sa.MinIndex()
            max_i := sa.MaxIndex()
        } catch Error as err { ; expected: object lacks MinIndex/MaxIndex
            min_i := ""
            max_i := ""
        }
        if (IsNumber(min_i) && IsNumber(max_i)) {
            lo := Floor(min_i + 0.0)
            hi := Floor(max_i + 0.0)
            if (hi >= lo) {
                tmp := []
                ok := true
                i := lo
                while (i <= hi) {
                    try {
                        tmp.Push(CatiaEdgeCache._Num(sa[i]))
                    } catch Error as err { ; expected: index out of range
                        ok := false
                        break
                    }
                    i += 1
                }
                if (ok)
                    return tmp
            }
        }

        if (!IsNumber(n) || n <= 0) {
            tmp := []
            i := 0
            while (i < 4096) {
                ok := true
                v := ""
                try {
                    v := sa[i]
                } catch Error as err { ; expected: index out of range ends probe
                    ok := false
                }
                if (!ok)
                    break
                tmp.Push(CatiaEdgeCache._Num(v))
                i += 1
            }
            if (tmp.Length > 0)
                return tmp
        }
        return out
    }

    static _Num(v) {
        if IsNumber(v)
            return v + 0.0
        if IsObject(v) {
            try {
                return v.Value + 0.0
            } catch Error as err { ; expected: object has no Value property
                try {
                    return v + 0.0
                } catch Error as err { ; expected: object not numeric
                    return 0.0
                }
            }
        }
        s := Trim(String(v))
        if (s != "" && IsNumber(s))
            return s + 0.0
        return 0.0
    }

    static _CfgGet(cfg, key, default) {
        if !IsObject(cfg)
            return default
        if (cfg is Map) {
            if cfg.Has(key)
                return cfg[key]
            return default
        }
        if cfg.HasOwnProp(key)
            return cfg.%key%
        return default
    }

    static _CfgGetNum(cfg, key, default) {
        v := CatiaEdgeCache._CfgGet(cfg, key, default)
        if IsNumber(v)
            return v + 0.0
        return default
    }
}
