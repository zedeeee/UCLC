#Requires AutoHotkey v2.0
#SingleInstance Force

#Include ..\..\Actions\catia_edge_advisor\EdgeGeometry.ahk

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

; --- 7. similar mode regression: precision, clamping, any-length, antiparallel, exclusions ---
e_sim_seed := { index: 1, is_line: true, dir: [0.0, 1.0, 0.0], len: 10.0, start: [0,0,0], mid: [0,5,0], end: [0,10,0], face_keys: ["f_z","f_x"], display_name: "SimSeed" }

; angle_tol_deg=0 maps to 0.01deg: 0.005deg hits, 0.05deg rejects
e_sim_ang_0005 := { index: 2, is_line: true, dir: [0.0000872664626, 0.999999996192269, 0.0], len: 10.0, start: [100,0,0], mid: [100,5,0], end: [100,10,0], face_keys: ["f_z","f_x"], display_name: "SimAng0005" }
e_sim_ang_005 := { index: 3, is_line: true, dir: [0.0008726646260, 0.999999619228249, 0.0], len: 10.0, start: [110,0,0], mid: [110,5,0], end: [110,10,0], face_keys: ["f_z","f_x"], display_name: "SimAng005" }
cand_sim_ang0 := [e_sim_seed, e_sim_ang_0005, e_sim_ang_005]
cfg_sim_ang0 := { angle_tol_deg: 0, len_tol_mm: 10.0, sharp_angle_tol_deg: 5.0, keep_unknown_sharp: true, filter_tangent: true }
res_sim_ang0 := EdgeGeometry.MatchEdges(e_sim_seed, cand_sim_ang0, "similar", cfg_sim_ang0, fmap)
AssertTrue(res_sim_ang0.ok, "similar angle_tol=0 ok")
AssertEq(res_sim_ang0.mode, "similar", "similar angle_tol=0 mode == similar")
AssertTrue(res_sim_ang0.HasOwnProp("ok") && res_sim_ang0.HasOwnProp("mode") && res_sim_ang0.HasOwnProp("matched_indices") && res_sim_ang0.HasOwnProp("unknown_count") && res_sim_ang0.HasOwnProp("message"), "similar result exposes ok/mode/matched_indices/unknown_count/message")
AssertTrue(ArrayEq(res_sim_ang0.matched_indices, [1, 2]), "similar angle_tol=0 (0.01deg): 0.005 hits, 0.05 rejects, got " . _FmtArr(res_sim_ang0.matched_indices))
AssertEq(res_sim_ang0.unknown_count, 0, "similar angle_tol=0 unknown_count == 0")

; angle_tol_deg=95 clamps to 89deg: 88 hits, 89.5 rejects
e_sim_ang_88 := { index: 2, is_line: true, dir: [0.999390827019096, 0.034899496702501, 0.0], len: 10.0, start: [120,0,0], mid: [120,5,0], end: [120,10,0], face_keys: ["f_z","f_x"], display_name: "SimAng88" }
e_sim_ang_895 := { index: 3, is_line: true, dir: [0.999961923064171, 0.008726535498374, 0.0], len: 10.0, start: [130,0,0], mid: [130,5,0], end: [130,10,0], face_keys: ["f_z","f_x"], display_name: "SimAng895" }
cand_sim_ang95 := [e_sim_seed, e_sim_ang_88, e_sim_ang_895]
cfg_sim_ang95 := { angle_tol_deg: 95, len_tol_mm: 10.0, sharp_angle_tol_deg: 5.0, keep_unknown_sharp: true, filter_tangent: true }
res_sim_ang95 := EdgeGeometry.MatchEdges(e_sim_seed, cand_sim_ang95, "similar", cfg_sim_ang95, fmap)
AssertTrue(res_sim_ang95.ok, "similar angle_tol=95 ok")
AssertTrue(ArrayEq(res_sim_ang95.matched_indices, [1, 2]), "similar angle_tol=95 clamps to 89deg: 88 hits, 89.5 rejects, got " . _FmtArr(res_sim_ang95.matched_indices))

; len_tol_mm=-1 ignores length
e_sim_anylen := { index: 2, is_line: true, dir: [0.0, 1.0, 0.0], len: 1234.5, start: [140,0,0], mid: [140,600,0], end: [140,1200,0], face_keys: ["f_z","f_x"], display_name: "SimAnyLen" }
cand_sim_anylen := [e_sim_seed, e_sim_anylen]
cfg_sim_anylen := { angle_tol_deg: 5.0, len_tol_mm: -1, sharp_angle_tol_deg: 5.0, keep_unknown_sharp: true, filter_tangent: true }
res_sim_anylen := EdgeGeometry.MatchEdges(e_sim_seed, cand_sim_anylen, "similar", cfg_sim_anylen, fmap)
AssertTrue(res_sim_anylen.ok, "similar len_tol=-1 ok")
AssertTrue(ArrayEq(res_sim_anylen.matched_indices, [1, 2]), "similar len_tol=-1 matches arbitrary length, got " . _FmtArr(res_sim_anylen.matched_indices))

; len_tol_mm=0 maps to 0.001mm: 0.0005 hits, 0.005 rejects
e_sim_len_0005 := { index: 2, is_line: true, dir: [0.0, 1.0, 0.0], len: 10.0005, start: [150,0,0], mid: [150,5,0], end: [150,10,0], face_keys: ["f_z","f_x"], display_name: "SimLen0005" }
e_sim_len_005 := { index: 3, is_line: true, dir: [0.0, 1.0, 0.0], len: 10.005, start: [160,0,0], mid: [160,5,0], end: [160,10,0], face_keys: ["f_z","f_x"], display_name: "SimLen005" }
cand_sim_len0 := [e_sim_seed, e_sim_len_0005, e_sim_len_005]
cfg_sim_len0 := { angle_tol_deg: 5.0, len_tol_mm: 0, sharp_angle_tol_deg: 5.0, keep_unknown_sharp: true, filter_tangent: true }
res_sim_len0 := EdgeGeometry.MatchEdges(e_sim_seed, cand_sim_len0, "similar", cfg_sim_len0, fmap)
AssertTrue(res_sim_len0.ok, "similar len_tol=0 ok")
AssertTrue(ArrayEq(res_sim_len0.matched_indices, [1, 2]), "similar len_tol=0 (0.001mm): 0.0005 hits, 0.005 rejects, got " . _FmtArr(res_sim_len0.matched_indices))

; antiparallel dir = -seed_dir gives undirected angle 0
e_sim_antipar := { index: 2, is_line: true, dir: [0.0, -1.0, 0.0], len: 10.0, start: [170,0,0], mid: [170,5,0], end: [170,10,0], face_keys: ["f_z","f_x"], display_name: "SimAntiParallel" }
cand_sim_antipar := [e_sim_seed, e_sim_antipar]
cfg_sim_antipar := { angle_tol_deg: 0, len_tol_mm: 10.0, sharp_angle_tol_deg: 5.0, keep_unknown_sharp: true, filter_tangent: true }
res_sim_antipar := EdgeGeometry.MatchEdges(e_sim_seed, cand_sim_antipar, "similar", cfg_sim_antipar, fmap)
AssertTrue(res_sim_antipar.ok, "similar antiparallel ok")
AssertTrue(ArrayEq(res_sim_antipar.matched_indices, [1, 2]), "similar antiparallel edge matches at undirected 0deg, got " . _FmtArr(res_sim_antipar.matched_indices))

; hardcoded exclusions still apply even with filter_tangent=false; unknown counted both ways
e_sim_sharp := { index: 2, is_line: true, dir: [0.0, 1.0, 0.0], len: 10.0, start: [180,0,0], mid: [180,5,0], end: [180,10,0], face_keys: ["f_z","f_x"], display_name: "SimSharp" }
e_sim_smooth := { index: 3, is_line: true, dir: [0.0, 1.0, 0.0], len: 10.0, start: [190,0,0], mid: [190,5,0], end: [190,10,0], face_keys: ["f_z","f_z"], display_name: "SimSmooth" }
e_sim_border := { index: 4, is_line: true, dir: [0.0, 1.0, 0.0], len: 10.0, start: [200,0,0], mid: [200,5,0], end: [200,10,0], face_keys: ["f_z","f_x"], display_name: "Selection_REdge:(BorderREdge)" }
e_sim_bedge := { index: 5, is_line: true, dir: [0.0, 1.0, 0.0], len: 10.0, start: [210,0,0], mid: [210,5,0], end: [210,10,0], face_keys: ["f_z","f_x"], display_name: "Edge:(BEdge:42)" }
e_sim_single := { index: 6, is_line: true, dir: [0.0, 1.0, 0.0], len: 10.0, start: [220,0,0], mid: [220,5,0], end: [220,10,0], face_keys: ["f_z"], display_name: "SimSingle" }
e_sim_unknown := { index: 7, is_line: true, dir: [0.0, 1.0, 0.0], len: 10.0, start: [230,0,0], mid: [230,5,0], end: [230,10,0], face_keys: ["f_z","f_cone_no_angle"], display_name: "SimUnknown" }
cand_sim_excl := [e_sim_seed, e_sim_sharp, e_sim_smooth, e_sim_border, e_sim_bedge, e_sim_single, e_sim_unknown]
cfg_sim_excl_keep := { angle_tol_deg: 5.0, len_tol_mm: 10.0, sharp_angle_tol_deg: 5.0, keep_unknown_sharp: true, filter_tangent: false }
cfg_sim_excl_drop := { angle_tol_deg: 5.0, len_tol_mm: 10.0, sharp_angle_tol_deg: 5.0, keep_unknown_sharp: false, filter_tangent: false }
res_sim_excl_keep := EdgeGeometry.MatchEdges(e_sim_seed, cand_sim_excl, "similar", cfg_sim_excl_keep, fmap)
AssertTrue(res_sim_excl_keep.ok, "similar filter_tangent=false keep_unknown ok")
AssertEq(res_sim_excl_keep.mode, "similar", "similar filter_tangent=false mode == similar")
AssertTrue(ArrayEq(res_sim_excl_keep.matched_indices, [1, 2, 7]), "similar filter_tangent=false keeps sharp+unknown, excludes smooth/BorderREdge/BEdge/single, got " . _FmtArr(res_sim_excl_keep.matched_indices))
AssertEq(res_sim_excl_keep.unknown_count, 1, "similar keep_unknown_sharp=true increments unknown_count to 1")
res_sim_excl_drop := EdgeGeometry.MatchEdges(e_sim_seed, cand_sim_excl, "similar", cfg_sim_excl_drop, fmap)
AssertTrue(res_sim_excl_drop.ok, "similar filter_tangent=false drop_unknown ok")
AssertTrue(ArrayEq(res_sim_excl_drop.matched_indices, [1, 2]), "similar keep_unknown_sharp=false excludes unknown, got " . _FmtArr(res_sim_excl_drop.matched_indices))
AssertEq(res_sim_excl_drop.unknown_count, 1, "similar keep_unknown_sharp=false still increments unknown_count to 1")

; --- 8. E1 Loop: MatchEdges("loop") + SliceLoopSelection ---
cfg_loop := { vertex_eps: 0.01, max_steps: 1000, tie_tol: 0.01, sharp_angle_tol_deg: 5.0, keep_unknown_sharp: true }

; open chain: seed + 2 edges on A side + 2 edges on B side, all interior angles 180deg (>90), all sharp
e_lp_seed := { index: 1, is_line: true, dir: [1.0, 0.0, 0.0], len: 10.0, start: [10,0,0], mid: [15,0,0], end: [20,0,0], face_keys: ["f_z","f_x"] }
e_lp_a1 := { index: 2, is_line: true, dir: [-1.0, 0.0, 0.0], len: 10.0, start: [10,0,0], mid: [5,0,0], end: [0,0,0], face_keys: ["f_z","f_x"] }
e_lp_a2 := { index: 3, is_line: true, dir: [-1.0, 0.0, 0.0], len: 10.0, start: [0,0,0], mid: [-5,0,0], end: [-10,0,0], face_keys: ["f_z","f_x"] }
e_lp_b1 := { index: 4, is_line: true, dir: [1.0, 0.0, 0.0], len: 10.0, start: [20,0,0], mid: [25,0,0], end: [30,0,0], face_keys: ["f_z","f_x"] }
e_lp_b2 := { index: 5, is_line: true, dir: [1.0, 0.0, 0.0], len: 10.0, start: [30,0,0], mid: [35,0,0], end: [40,0,0], face_keys: ["f_z","f_x"] }
cand_lp_open := [e_lp_seed, e_lp_a1, e_lp_a2, e_lp_b1, e_lp_b2]
res_lp_open := EdgeGeometry.MatchEdges(e_lp_seed, cand_lp_open, "loop", cfg_loop, fmap)
AssertTrue(res_lp_open.ok, "loop open chain ok")
AssertEq(res_lp_open.mode, "loop", "loop open chain mode == loop")
AssertTrue(res_lp_open.is_closed == false, "loop open chain is_closed == false")
AssertEq(res_lp_open.chain_a.Length, 2, "loop open chain chain_a.Length == 2")
AssertEq(res_lp_open.chain_b.Length, 2, "loop open chain chain_b.Length == 2")
AssertTrue(ArrayEq(res_lp_open.chain_a, [2, 3]), "loop open chain chain_a == [2,3], got " . _FmtArr(res_lp_open.chain_a))
AssertTrue(ArrayEq(res_lp_open.chain_b, [4, 5]), "loop open chain chain_b == [4,5], got " . _FmtArr(res_lp_open.chain_b))
AssertTrue(ArrayEq(res_lp_open.matched_indices, [1, 2, 3, 4, 5]), "loop open chain default selects all 5, got " . _FmtArr(res_lp_open.matched_indices))

sl_lp_one := EdgeGeometry.SliceLoopSelection(res_lp_open, 1, 0)
AssertTrue(sl_lp_one.ok, "SliceLoopSelection(1,0) ok")
AssertEq(sl_lp_one.count_a, 1, "SliceLoopSelection(1,0) count_a == 1")
AssertEq(sl_lp_one.count_b, 0, "SliceLoopSelection(1,0) count_b == 0")
AssertTrue(ArrayEq(sl_lp_one.matched_indices, [1, 2]), "SliceLoopSelection(1,0) yields seed + first A edge [1,2], got " . _FmtArr(sl_lp_one.matched_indices))
sl_lp_clamp := EdgeGeometry.SliceLoopSelection(res_lp_open, -1, 99)
AssertTrue(sl_lp_clamp.ok, "SliceLoopSelection(-1,99) ok")
AssertEq(sl_lp_clamp.count_a, 0, "SliceLoopSelection(-1,99) clamps count_a to 0")
AssertEq(sl_lp_clamp.count_b, 2, "SliceLoopSelection(-1,99) clamps count_b to 2")
AssertTrue(!sl_lp_clamp.can_dec_a, "SliceLoopSelection(-1,99) can_dec_a == false")
AssertTrue(!sl_lp_clamp.can_inc_b, "SliceLoopSelection(-1,99) can_inc_b == false")
AssertTrue(ArrayEq(sl_lp_clamp.matched_indices, [1, 4, 5]), "SliceLoopSelection(-1,99) yields seed + full B chain [1,4,5], got " . _FmtArr(sl_lp_clamp.matched_indices))

; closed regular hexagon: interior angles 120deg (>90), 6 edges
hx := [
    [10.0, 0.0, 0.0],
    [5.0, 8.660254037844387, 0.0],
    [-5.0, 8.660254037844386, 0.0],
    [-10.0, 0.0, 0.0],
    [-5.0, -8.660254037844386, 0.0],
    [5.0, -8.660254037844387, 0.0]
]
e_hex1 := { is_line: true, len: 10.0, start: hx[1], end: hx[2], face_keys: ["f_z","f_x"] }
e_hex2 := { is_line: true, len: 10.0, start: hx[2], end: hx[3], face_keys: ["f_z","f_x"] }
e_hex3 := { is_line: true, len: 10.0, start: hx[3], end: hx[4], face_keys: ["f_z","f_x"] }
e_hex4 := { is_line: true, len: 10.0, start: hx[4], end: hx[5], face_keys: ["f_z","f_x"] }
e_hex5 := { is_line: true, len: 10.0, start: hx[5], end: hx[6], face_keys: ["f_z","f_x"] }
e_hex6 := { is_line: true, len: 10.0, start: hx[6], end: hx[1], face_keys: ["f_z","f_x"] }
cand_lp_hex := [e_hex1, e_hex2, e_hex3, e_hex4, e_hex5, e_hex6]
res_lp_hex := EdgeGeometry.MatchEdges(e_hex1, cand_lp_hex, "loop", cfg_loop, fmap)
AssertTrue(res_lp_hex.ok, "loop hexagon ok")
AssertTrue(res_lp_hex.is_closed == true, "loop hexagon is_closed == true")
AssertEq(res_lp_hex.chain_a.Length, 3, "loop hexagon chain_a.Length == 3 (Ceil(5/2))")
AssertEq(res_lp_hex.chain_b.Length, 2, "loop hexagon chain_b.Length == 2 (Floor(5/2))")
AssertEq(res_lp_hex.matched_indices.Length, 6, "loop hexagon default selects 6 edges")
AssertTrue(ArrayEq(_SortedIntArr(res_lp_hex.matched_indices), [1, 2, 3, 4, 5, 6]), "loop hexagon matched indices unique and cover 1..6, got " . _FmtArr(res_lp_hex.matched_indices))
sl_hex_full := EdgeGeometry.SliceLoopSelection(res_lp_hex, res_lp_hex.count_a, res_lp_hex.count_b)
AssertTrue(sl_hex_full.ok, "SliceLoopSelection hexagon full ok")
AssertEq(sl_hex_full.matched_indices.Length, 6, "SliceLoopSelection hexagon full yields 6")
sl_hex_minus := EdgeGeometry.SliceLoopSelection(res_lp_hex, res_lp_hex.count_a - 1, res_lp_hex.count_b)
AssertTrue(sl_hex_minus.ok, "SliceLoopSelection hexagon minus 1 ok")
AssertEq(sl_hex_minus.matched_indices.Length, 5, "SliceLoopSelection hexagon minus 1 yields 5")
AssertTrue(sl_hex_minus.can_inc_a == true, "SliceLoopSelection hexagon minus 1 can_inc_a == true")

; tangent stop: smooth edge in the middle of an open chain, sharp edge beyond it must not be jumped to
e_ts_seed := { index: 1, is_line: true, dir: [1.0, 0.0, 0.0], len: 10.0, start: [10,0,0], mid: [15,0,0], end: [20,0,0], face_keys: ["f_z","f_x"] }
e_ts_a1 := { index: 2, is_line: true, dir: [-1.0, 0.0, 0.0], len: 10.0, start: [10,0,0], mid: [5,0,0], end: [0,0,0], face_keys: ["f_z","f_x"] }
e_ts_smooth := { index: 3, is_line: true, dir: [-1.0, 0.0, 0.0], len: 10.0, start: [0,0,0], mid: [-5,0,0], end: [-10,0,0], face_keys: ["f_z","f_z"] }
e_ts_beyond := { index: 4, is_line: true, dir: [-1.0, 0.0, 0.0], len: 10.0, start: [-10,0,0], mid: [-15,0,0], end: [-20,0,0], face_keys: ["f_z","f_x"] }
cand_lp_tan := [e_ts_seed, e_ts_a1, e_ts_smooth, e_ts_beyond]
res_lp_tan := EdgeGeometry.MatchEdges(e_ts_seed, cand_lp_tan, "loop", cfg_loop, fmap)
AssertTrue(res_lp_tan.ok, "loop tangent stop ok")
AssertTrue(res_lp_tan.stop_a == "tangent" || res_lp_tan.stop_b == "tangent", "loop stops at tangent edge (stop_a=" . res_lp_tan.stop_a . ", stop_b=" . res_lp_tan.stop_b . ")")
AssertTrue(ArrayEq(res_lp_tan.matched_indices, [1, 2]), "loop tangent stop keeps seed+first edge only, got " . _FmtArr(res_lp_tan.matched_indices))
AssertTrue(!_ArrContains(res_lp_tan.matched_indices, 3), "loop tangent edge idx 3 excluded")
AssertTrue(!_ArrContains(res_lp_tan.matched_indices, 4), "loop edge beyond tangent idx 4 not jumped to")

; origin cluster pollution: points_ok=false edge at [0,0,0] must not be chained
e_op_seed := { index: 1, is_line: true, dir: [1.0, 0.0, 0.0], len: 10.0, start: [0,0,0], mid: [5,0,0], end: [10,0,0], face_keys: ["f_z","f_x"] }
e_op_a1 := { index: 2, is_line: true, dir: [1.0, 0.0, 0.0], len: 10.0, start: [10,0,0], mid: [15,0,0], end: [20,0,0], face_keys: ["f_z","f_x"] }
e_op_bad := { index: 3, is_line: true, dir: [1.0, 0.0, 0.0], len: 10.0, start: [0,0,0], mid: [0,0,0], end: [0,0,0], face_keys: ["f_z","f_x"], points_ok: false }
cand_lp_bad := [e_op_seed, e_op_a1, e_op_bad]
res_lp_bad := EdgeGeometry.MatchEdges(e_op_seed, cand_lp_bad, "loop", cfg_loop, fmap)
AssertTrue(res_lp_bad.ok, "loop origin pollution ok")
AssertTrue(ArrayEq(res_lp_bad.matched_indices, [1, 2]), "loop points_ok=false origin edge not chained, got " . _FmtArr(res_lp_bad.matched_indices))
AssertTrue(!_ArrContains(res_lp_bad.matched_indices, 3), "loop points_ok=false edge idx 3 excluded from origin cluster")

; --- 9. E2 Ring: MatchEdges("ring") ---
fmap_ring := Map(
    "f_AB", { kind: "plane", normal: [0.0, -1.0, 0.0] },
    "f_BC", { kind: "plane", normal: [1.0, 0.0, 0.0] },
    "f_CD", { kind: "plane", normal: [0.0, 1.0, 0.0] },
    "f_DA", { kind: "plane", normal: [-1.0, 0.0, 0.0] },
    "f_s", { kind: "plane", normal: [0.0, 1.0, 0.0] },
    "f_other", { kind: "plane", normal: [1.0, 0.0, 0.0] },
    "f_a", { kind: "plane", normal: [0.0, 1.0, 0.0] },
    "f_b", { kind: "plane", normal: [1.0, 0.0, 0.0] },
    "f_x", { kind: "plane", normal: [1.0, 0.0, 0.0] }
)
cfg_ring := { ring_dir_tol_deg: 1.0, vertex_eps: 0.01, sharp_angle_tol_deg: 5.0, keep_unknown_sharp: true, max_faces: 100 }

; box: 4 side faces + 4 parallel sharp vertical edges with 2 face_keys each
e_bx1 := { is_line: true, len: 10.0, start: [0,0,0], end: [0,0,10], face_keys: ["f_AB","f_DA"] }
e_bx2 := { is_line: true, len: 10.0, start: [10,0,0], end: [10,0,10], face_keys: ["f_AB","f_BC"] }
e_bx3 := { is_line: true, len: 10.0, start: [10,10,0], end: [10,10,10], face_keys: ["f_BC","f_CD"] }
e_bx4 := { is_line: true, len: 10.0, start: [0,10,0], end: [0,10,10], face_keys: ["f_CD","f_DA"] }
e_bx5 := { is_line: true, len: 10.0, start: [0,0,0], end: [10,0,0], face_keys: ["f_AB"] }
e_bx6 := { is_line: true, len: 10.0, start: [10,0,0], end: [10,10,0], face_keys: ["f_BC"] }
e_bx7 := { is_line: true, len: 10.0, start: [10,10,0], end: [0,10,0], face_keys: ["f_CD"] }
e_bx8 := { is_line: true, len: 10.0, start: [0,10,0], end: [0,0,0], face_keys: ["f_DA"] }
e_bx9 := { is_line: true, len: 10.0, start: [0,0,10], end: [10,0,10], face_keys: ["f_AB"] }
e_bx10 := { is_line: true, len: 10.0, start: [10,0,10], end: [10,10,10], face_keys: ["f_BC"] }
e_bx11 := { is_line: true, len: 10.0, start: [10,10,10], end: [0,10,10], face_keys: ["f_CD"] }
e_bx12 := { is_line: true, len: 10.0, start: [0,10,10], end: [0,0,10], face_keys: ["f_DA"] }
cand_ring_box := [e_bx1, e_bx2, e_bx3, e_bx4, e_bx5, e_bx6, e_bx7, e_bx8, e_bx9, e_bx10, e_bx11, e_bx12]
res_ring_box := EdgeGeometry.MatchEdges(e_bx1, cand_ring_box, "ring", cfg_ring, fmap_ring)
AssertTrue(res_ring_box.ok, "ring box ok")
AssertEq(res_ring_box.mode, "ring", "ring box mode == ring")
AssertEq(res_ring_box.matched_indices.Length, 4, "ring box matches 4 vertical edges")
AssertTrue(ArrayEq(_SortedIntArr(res_ring_box.matched_indices), [1, 2, 3, 4]), "ring box matched vertical edges {1,2,3,4}, got " . _FmtArr(res_ring_box.matched_indices))

; non-line seed stops with not_line, only seed returned
e_ring_nl := { is_line: false, is_circle: true, start: [0,0,0], end: [10,0,0], face_keys: ["f_s","f_x"] }
res_ring_nl := EdgeGeometry.MatchEdges(e_ring_nl, [e_ring_nl], "ring", cfg_ring, fmap_ring)
AssertTrue(res_ring_nl.ok, "ring not_line ok")
AssertEq(res_ring_nl.stop_reason, "not_line", "ring non-line seed stop_reason == not_line")
AssertTrue(ArrayEq(res_ring_nl.matched_indices, [1]), "ring non-line seed returns only seed, got " . _FmtArr(res_ring_nl.matched_indices))

; opposite edge smooth stops with tangent_or_border and is not selected
e_rt_seed := { is_line: true, len: 10.0, start: [0,0,0], end: [0,0,10], face_keys: ["f_s","f_other"] }
e_rt_smooth := { is_line: true, len: 10.0, start: [10,0,0], end: [10,0,10], face_keys: ["f_s","f_s"] }
e_rt_bot := { is_line: true, len: 10.0, start: [0,0,0], end: [10,0,0], face_keys: ["f_s"] }
e_rt_top := { is_line: true, len: 10.0, start: [0,0,10], end: [10,0,10], face_keys: ["f_s"] }
res_ring_tan := EdgeGeometry.MatchEdges(e_rt_seed, [e_rt_seed, e_rt_smooth, e_rt_bot, e_rt_top], "ring", cfg_ring, fmap_ring)
AssertTrue(res_ring_tan.ok, "ring tangent_or_border ok")
AssertEq(res_ring_tan.stop_reason, "tangent_or_border", "ring smooth opposite stop_reason == tangent_or_border")
AssertTrue(ArrayEq(res_ring_tan.matched_indices, [1]), "ring smooth opposite not selected, got " . _FmtArr(res_ring_tan.matched_indices))
AssertTrue(!_ArrContains(res_ring_tan.matched_indices, 2), "ring tangent edge idx 2 excluded")

; two parallel sharp edges on same face -> ambiguous stop
e_ra_seed := { is_line: true, len: 10.0, start: [0,0,0], end: [0,0,10], face_keys: ["f_a"] }
e_ra_p1 := { is_line: true, len: 10.0, start: [10,0,0], end: [10,0,10], face_keys: ["f_a","f_b"] }
e_ra_p2 := { is_line: true, len: 10.0, start: [20,0,0], end: [20,0,10], face_keys: ["f_a","f_b"] }
e_ra_b1 := { is_line: true, len: 10.0, start: [0,0,0], end: [10,0,0], face_keys: ["f_a"] }
e_ra_b2 := { is_line: true, len: 10.0, start: [10,0,0], end: [20,0,0], face_keys: ["f_a"] }
e_ra_t1 := { is_line: true, len: 10.0, start: [0,0,10], end: [10,0,10], face_keys: ["f_a"] }
e_ra_t2 := { is_line: true, len: 10.0, start: [10,0,10], end: [20,0,10], face_keys: ["f_a"] }
res_ring_amb := EdgeGeometry.MatchEdges(e_ra_seed, [e_ra_seed, e_ra_p1, e_ra_p2, e_ra_b1, e_ra_b2, e_ra_t1, e_ra_t2], "ring", cfg_ring, fmap_ring)
AssertTrue(res_ring_amb.ok, "ring ambiguous ok")
AssertEq(res_ring_amb.stop_reason, "ambiguous", "ring two parallel sharp edges stop_reason == ambiguous")
AssertTrue(ArrayEq(res_ring_amb.matched_indices, [1]), "ring ambiguous selects only seed, got " . _FmtArr(res_ring_amb.matched_indices))
AssertTrue(!_ArrContains(res_ring_amb.matched_indices, 2) && !_ArrContains(res_ring_amb.matched_indices, 3), "ring ambiguous does not pick either parallel edge")

; points_ok=false edge is skipped without false match
e_rb_seed := { is_line: true, len: 10.0, start: [0,0,0], end: [0,0,10], face_keys: ["f_s"] }
e_rb_bad := { is_line: true, len: 10.0, start: [10,0,0], end: [10,0,10], face_keys: ["f_s","f_x"], points_ok: false }
e_rb_bot := { is_line: true, len: 10.0, start: [0,0,0], end: [10,0,0], face_keys: ["f_s"] }
e_rb_top := { is_line: true, len: 10.0, start: [0,0,10], end: [10,0,10], face_keys: ["f_s"] }
res_ring_bad := EdgeGeometry.MatchEdges(e_rb_seed, [e_rb_seed, e_rb_bad, e_rb_bot, e_rb_top], "ring", cfg_ring, fmap_ring)
AssertTrue(res_ring_bad.ok, "ring points_ok=false ok")
AssertTrue(ArrayEq(res_ring_bad.matched_indices, [1]), "ring points_ok=false edge skipped, matched only seed, got " . _FmtArr(res_ring_bad.matched_indices))
AssertTrue(!_ArrContains(res_ring_bad.matched_indices, 2), "ring points_ok=false edge idx 2 excluded")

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

_ArrContains(arr, val) {
    for v in arr {
        if (v == val)
            return true
    }
    return false
}

_SortedIntArr(arr) {
    out := []
    for v in arr
        out.Push(Integer(v))
    n := out.Length
    if (n > 1) {
        Loop n - 1 {
            pos := A_Index + 1
            key := out[pos]
            j := pos - 1
            while (j >= 1 && out[j] > key) {
                out[j + 1] := out[j]
                j -= 1
            }
            out[j + 1] := key
        }
    }
    return out
}
