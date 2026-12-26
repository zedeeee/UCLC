#Requires AutoHotkey v2.0
#SingleInstance Force

#Include ..\Actions\catia_edge_advisor\EdgeGeometry.ahk

; Pure offline unit tests for EdgeGeometry matching logic.
; Exit code: 0 = all pass, 1 = one or more failures.

failures := []
total := 0

AssertTrue(cond, msg) {
    global failures, total
    total += 1
    if (!cond)
        failures.Push("FAIL: " . msg)
}

AssertEq(actual, expected, msg) {
    global failures, total
    total += 1
    if (actual !== expected)
        failures.Push(Format("FAIL: {} (expected='{}', actual='{}')", msg, String(expected), String(actual)))
}

AssertNear(actual, expected, tol, msg) {
    global failures, total
    total += 1
    if (Abs(actual - expected) > tol)
        failures.Push(Format("FAIL: {} (expected={}, actual={}, tol={})", msg, expected, actual, tol))
}

ArrayEq(a, b) {
    if (a.Length != b.Length)
        return false
    for i, v in a {
        if (v !== b[i])
            return false
    }
    return true
}

; --- 1. ClassifySharpness: plane normals & cone half_angle_deg ---
fmap := Map(
    "f_z", { kind: "plane", normal: [0.0, 0.0, 1.0] },
    "f_neg_z", { kind: "plane", normal: [0.0, 0.0, -1.0] },
    "f_x", { kind: "plane", normal: [1.0, 0.0, 0.0] },
    "f_tilt60", { kind: "plane", normal: [0.8660254, 0.0, -0.5] }, ; 120 deg from +Z -> 60 deg dihedral
    "f_cone_ok", { kind: "cone", origin: [0.0, 0.0, 0.0], axis: [0.0, 0.0, 1.0], half_angle_deg: 30.0 },
    "f_cone_no_angle", { kind: "cone", origin: [0.0, 0.0, 0.0], axis: [0.0, 0.0, 1.0], half_angle_deg: "" }
)

e_sharp := { index: 1, is_line: true, dir: [0.0, 1.0, 0.0], len: 10.0, start: [0,0,0], mid: [0,5,0], end: [0,10,0], face_keys: ["f_z", "f_x"] }
e_smooth_same := { index: 2, is_line: true, dir: [0.0, 1.0, 0.0], len: 10.0, start: [1,0,0], mid: [1,5,0], end: [1,10,0], face_keys: ["f_z", "f_z"] }
e_smooth_opp := { index: 3, is_line: true, dir: [0.0, 1.0, 0.0], len: 10.0, start: [2,0,0], mid: [2,5,0], end: [2,10,0], face_keys: ["f_z", "f_neg_z"] }
e_obtuse_60 := { index: 4, is_line: true, dir: [0.0, 1.0, 0.0], len: 10.0, start: [3,0,0], mid: [3,5,0], end: [3,10,0], face_keys: ["f_z", "f_tilt60"] }
e_cone_ok := { index: 5, is_line: true, dir: [0.0, 1.0, 0.0], len: 10.0, start: [10,0,0], mid: [10,5,0], end: [10,10,0], face_keys: ["f_z", "f_cone_ok"] }
e_cone_unk := { index: 6, is_line: true, dir: [0.0, 1.0, 0.0], len: 10.0, start: [10,0,0], mid: [10,5,0], end: [10,10,0], face_keys: ["f_z", "f_cone_no_angle"] }
e_non_parallel := { index: 7, is_line: true, dir: [1.0, 0.0, 0.0], len: 10.0, start: [0,0,0], mid: [5,0,0], end: [10,0,0], face_keys: ["f_z", "f_x"] }

AssertEq(EdgeGeometry.ClassifySharpness(e_sharp, fmap, 5.0), "sharp", "90deg plane edge should be sharp")
AssertEq(EdgeGeometry.ClassifySharpness(e_smooth_same, fmap, 5.0), "smooth", "coplanar same normal should be smooth")
AssertEq(EdgeGeometry.ClassifySharpness(e_smooth_opp, fmap, 5.0), "smooth", "coplanar opposite normal should be smooth")
AssertEq(EdgeGeometry.ClassifySharpness(e_obtuse_60, fmap, 5.0), "sharp", "120deg opposing normal (60deg dihedral) should be sharp")
AssertEq(EdgeGeometry.ClassifySharpness(e_cone_ok, fmap, 5.0), "sharp", "cone with half_angle_deg vs plane should be sharp")
AssertEq(EdgeGeometry.ClassifySharpness(e_cone_unk, fmap, 5.0), "unknown", "cone without half_angle_deg should be unknown")

; --- 2. parallel_sharp matching with keep_unknown_sharp true/false ---
cand_p := [e_sharp, e_smooth_same, e_smooth_opp, e_obtuse_60, e_cone_ok, e_cone_unk, e_non_parallel]
cfg_keep := { strict_dir_tol_deg: 0.1, sharp_angle_tol_deg: 5.0, keep_unknown_sharp: true }
cfg_drop := { strict_dir_tol_deg: 0.1, sharp_angle_tol_deg: 5.0, keep_unknown_sharp: false }

res_keep := EdgeGeometry.MatchEdges(e_sharp, cand_p, "parallel_sharp", cfg_keep, fmap)
AssertTrue(res_keep.ok, "parallel_sharp keep_unknown ok")
AssertTrue(ArrayEq(res_keep.matched_indices, [1, 4, 5, 6]), "parallel_sharp keep_unknown matches [1,4,5,6], got " . _FmtArr(res_keep.matched_indices))
AssertEq(res_keep.unknown_count, 1, "parallel_sharp unknown_count == 1")

res_drop := EdgeGeometry.MatchEdges(e_sharp, cand_p, "parallel_sharp", cfg_drop, fmap)
AssertTrue(res_drop.ok, "parallel_sharp drop_unknown ok")
AssertTrue(ArrayEq(res_drop.matched_indices, [1, 4, 5]), "parallel_sharp drop_unknown matches [1,4,5], got " . _FmtArr(res_drop.matched_indices))

; --- 3. curve_same_radius_axis: coaxial distance + strict_dir_tol < 0.5 ---
c_seed := { index: 1, display_name: "c_seed", is_circle: true, radius: 5.0, len: 31.416, axis: [0.0, 0.0, 1.0], center: [10.0, 20.0, 0.0] }
c_coaxial := { index: 2, display_name: "c_coaxial", is_circle: true, radius: 5.0, len: 31.416, axis: [0.0, 0.0, 1.0], center: [10.0, 20.0, 15.0] }
c_shifted := { index: 3, display_name: "c_shifted", is_circle: true, radius: 5.0, len: 31.416, axis: [0.0, 0.0, 1.0], center: [30.0, 20.0, 0.0] }
; axis tilted by 0.3 deg (sin 0.3 deg = 0.00523596, cos 0.3 deg = 0.99998629)
c_tilted03 := { index: 4, display_name: "c_tilted03", is_circle: true, radius: 5.0, len: 31.416, axis: [0.00523596, 0.0, 0.99998629], center: [10.0, 20.0, 5.0] }
c_diff_r := { index: 5, display_name: "c_diff_r", is_circle: true, radius: 6.0, len: 37.699, axis: [0.0, 0.0, 1.0], center: [10.0, 20.0, 5.0] }

cand_c := [c_seed, c_coaxial, c_shifted, c_tilted03, c_diff_r]
cfg_strict := { len_tol_mm: 0.1, strict_dir_tol_deg: 0.1, strict_len_tol_mm: 0.01 }
res_axis := EdgeGeometry.MatchEdges(c_seed, cand_c, "curve_same_radius_axis", cfg_strict)
AssertTrue(res_axis.ok, "curve_same_radius_axis ok")
AssertTrue(ArrayEq(res_axis.matched_indices, [1, 2]), "curve_same_radius_axis should match only coaxial [1,2], got " . _FmtArr(res_axis.matched_indices))

; --- 4. PointToLineDist helper ---
if (HasMethod(EdgeGeometry, "PointToLineDist")) {
    AssertNear(EdgeGeometry.PointToLineDist([10, 20, 15], [10, 20, 0], [0, 0, 1]), 0.0, 1e-9, "on-axis dist == 0")
    AssertNear(EdgeGeometry.PointToLineDist([13, 24, 5], [10, 20, 0], [0, 0, 1]), 5.0, 1e-9, "off-axis 3-4-5 dist == 5")
} else {
    failures.Push("FAIL: EdgeGeometry.PointToLineDist method missing")
    total += 1
}

; --- 5. 4 straight modes semantics (all sharp, filter_tangent default true) ---
e_mode_exact := { index: 2, is_line: true, dir: [0.0, 1.0, 0.0], len: 10.0, start: [20,0,0], mid: [20,5,0], end: [20,10,0], face_keys: ["f_z","f_x"] }
; tilt 2 deg: sin=0.0348994967, cos=0.9993908270
e_mode_tilt2_same := { index: 3, is_line: true, dir: [0.0348994967, 0.9993908270, 0.0], len: 10.0, start: [30,0,0], mid: [30,5,0], end: [30,10,0], face_keys: ["f_z","f_x"] }
e_mode_same_len05 := { index: 4, is_line: true, dir: [0.0, 1.0, 0.0], len: 10.05, start: [40,0,0], mid: [40,5,0], end: [40,10,0], face_keys: ["f_z","f_x"] }
e_mode_tilt2_len05 := { index: 5, is_line: true, dir: [0.0348994967, 0.9993908270, 0.0], len: 10.05, start: [50,0,0], mid: [50,5,0], end: [50,10,0], face_keys: ["f_z","f_x"] }

cand_modes := [e_sharp, e_mode_exact, e_mode_tilt2_same, e_mode_same_len05, e_mode_tilt2_len05]
cfg_modes := { strict_dir_tol_deg: 0.1, strict_len_tol_mm: 0.01, angle_tol_deg: 5.0, len_tol_mm: 0.1, sharp_angle_tol_deg: 5.0, keep_unknown_sharp: true, filter_tangent: true }

res_psl := EdgeGeometry.MatchEdges(e_sharp, cand_modes, "parallel_same_len", cfg_modes, fmap)
AssertTrue(res_psl.ok, "parallel_same_len ok")
AssertTrue(ArrayEq(res_psl.matched_indices, [1, 2]), "parallel_same_len matches [1,2], got " . _FmtArr(res_psl.matched_indices))

res_ps := EdgeGeometry.MatchEdges(e_sharp, cand_modes, "parallel_sharp", cfg_modes, fmap)
AssertTrue(res_ps.ok, "parallel_sharp ok")
AssertTrue(ArrayEq(res_ps.matched_indices, [1, 2, 4]), "parallel_sharp ignores len matches [1,2,4], got " . _FmtArr(res_ps.matched_indices))

res_da := EdgeGeometry.MatchEdges(e_sharp, cand_modes, "draft_angle", cfg_modes, fmap)
AssertTrue(res_da.ok, "draft_angle ok")
AssertTrue(ArrayEq(res_da.matched_indices, [1, 2, 3]), "draft_angle strict len + angle_tol matches [1,2,3], got " . _FmtArr(res_da.matched_indices))

res_dl := EdgeGeometry.MatchEdges(e_sharp, cand_modes, "dir_and_len", cfg_modes, fmap)
AssertTrue(res_dl.ok, "dir_and_len ok")
AssertTrue(ArrayEq(res_dl.matched_indices, [1, 2, 3, 4, 5]), "dir_and_len angle_tol + len_tol matches [1,2,3,4,5], got " . _FmtArr(res_dl.matched_indices))

; --- 6. filter_tangent true/false, BorderREdge/BEdge/single-face exclusion, sharp vs tangent ---
e_ft_sharp := { index: 2, is_line: true, dir: [0.0, 1.0, 0.0], len: 10.0, start: [60,0,0], mid: [60,5,0], end: [60,10,0], face_keys: ["f_z","f_x"], display_name: "NormalEdge" }
e_ft_smooth := { index: 3, is_line: true, dir: [0.0, 1.0, 0.0], len: 10.0, start: [70,0,0], mid: [70,5,0], end: [70,10,0], face_keys: ["f_z","f_z"], display_name: "NormalEdge" }
e_ft_unknown := { index: 4, is_line: true, dir: [0.0, 1.0, 0.0], len: 10.0, start: [80,0,0], mid: [80,5,0], end: [80,10,0], face_keys: ["f_z","f_cone_no_angle"], display_name: "NormalEdge" }
e_ft_border := { index: 5, is_line: true, dir: [0.0, 1.0, 0.0], len: 10.0, start: [90,0,0], mid: [90,5,0], end: [90,10,0], face_keys: ["f_z","f_x"], display_name: "Selection_REdge:(BorderREdge)" }
e_ft_bedge := { index: 6, is_line: true, dir: [0.0, 1.0, 0.0], len: 10.0, start: [100,0,0], mid: [100,5,0], end: [100,10,0], face_keys: ["f_z","f_x"], display_name: "edge BEdge:42" }
e_ft_single := { index: 7, is_line: true, dir: [0.0, 1.0, 0.0], len: 10.0, start: [110,0,0], mid: [110,5,0], end: [110,10,0], face_keys: ["f_z"], display_name: "NormalEdge" }

cand_ft := [e_sharp, e_ft_sharp, e_ft_smooth, e_ft_unknown, e_ft_border, e_ft_bedge, e_ft_single]
cfg_ft_on_keep := { strict_dir_tol_deg: 0.1, sharp_angle_tol_deg: 5.0, keep_unknown_sharp: true, filter_tangent: true }
cfg_ft_on_drop := { strict_dir_tol_deg: 0.1, sharp_angle_tol_deg: 5.0, keep_unknown_sharp: false, filter_tangent: true }
cfg_ft_off := { strict_dir_tol_deg: 0.1, sharp_angle_tol_deg: 5.0, keep_unknown_sharp: false, filter_tangent: false }

res_ft_on_keep := EdgeGeometry.MatchEdges(e_sharp, cand_ft, "parallel_sharp", cfg_ft_on_keep, fmap)
AssertTrue(res_ft_on_keep.ok, "filter_tangent on keep_unknown ok")
AssertTrue(ArrayEq(res_ft_on_keep.matched_indices, [1, 2, 4]), "filter_tangent on keeps sharp+unknown, excludes smooth/border/BEdge/single, got " . _FmtArr(res_ft_on_keep.matched_indices))
AssertEq(res_ft_on_keep.unknown_count, 1, "filter_tangent on unknown_count == 1 (keep)")

res_ft_on_drop := EdgeGeometry.MatchEdges(e_sharp, cand_ft, "parallel_sharp", cfg_ft_on_drop, fmap)
AssertTrue(res_ft_on_drop.ok, "filter_tangent on drop_unknown ok")
AssertTrue(ArrayEq(res_ft_on_drop.matched_indices, [1, 2]), "filter_tangent on keeps sharp only, got " . _FmtArr(res_ft_on_drop.matched_indices))
AssertEq(res_ft_on_drop.unknown_count, 1, "filter_tangent on unknown_count == 1 (drop)")

res_ft_off := EdgeGeometry.MatchEdges(e_sharp, cand_ft, "parallel_sharp", cfg_ft_off, fmap)
AssertTrue(res_ft_off.ok, "filter_tangent off ok")
AssertTrue(ArrayEq(res_ft_off.matched_indices, [1, 2, 3, 4, 5, 6, 7]), "filter_tangent off matches all parallel lines, got " . _FmtArr(res_ft_off.matched_indices))
AssertEq(res_ft_off.unknown_count, 0, "filter_tangent off does not count unknown")

; --- Summary ---
if (failures.Length > 0) {
    for _, line in failures
        FileAppend(line . "`n", "*")
    FileAppend(Format("FAILED: {}/{} assertions failed.`n", failures.Length, total), "*")
    ExitApp(1)
}
FileAppend(Format("PASS: {}/{} assertions passed.`n", total, total), "*")
ExitApp(0)

_FmtArr(arr) {
    s := "["
    for i, v in arr {
        if (i > 1)
            s .= ","
        s .= String(v)
    }
    return s . "]"
}
