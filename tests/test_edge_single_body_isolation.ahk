#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

#Include ..\Actions\catia_edge_advisor\CatiaEdgeService.ahk

; Offline unit tests for:
;   - EdgeGeometry.ExtractBRepFeatureCandidates
;   - EdgeGeometry.BuildFaceGraphBfsIndices
;   - CatiaEdgeService._BuildScopedQueries (strict ,sel only)
;   - CatiaEdgeService._ResolveOwningSolidBody (single-body hard isolation + boolean climb)
;   - CatiaEdgeService.IsFilletOrChamferDialogActive window classifier
; Zero GUI / MsgBox / CATIA dependency. Exit code: 0 = pass, 1 = fail.

OnError(_TestOnError)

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

; =============================================================================
; 1. EdgeGeometry.ExtractBRepFeatureCandidates
; =============================================================================

; Real CATIA V5 B27 solid edge (simple Pad.2 terminal)
dn_pad := "Selection_REdge:(Edge:(Face:(Brp:(Pocket.1;2);None:();Cf11:());Face:(Brp:(Pad.1;0:(Brp:(Sketch.1;2)));None:();Cf11:());None:(Limits1:();Limits2:());Cf11:());Pad.2_ResultOUT;Z0;G7600)"
r_pad := EdgeGeometry.ExtractBRepFeatureCandidates(dn_pad)
AssertEq(r_pad.result_feat, "Pad.2", "Pad.2 DN result_feat == Pad.2")
AssertEq(r_pad.result_tag, "Pad.2_ResultOUT", "Pad.2 DN result_tag == Pad.2_ResultOUT")
AssertEq(r_pad.brp_features.Length, 3, "Pad.2 DN has 3 unique brp features")
AssertTrue(_ArrContains(r_pad.brp_features, "Pocket.1"), "Pad.2 DN brp includes Pocket.1")
AssertTrue(_ArrContains(r_pad.brp_features, "Pad.1"), "Pad.2 DN brp includes Pad.1")
AssertTrue(_ArrContains(r_pad.brp_features, "Sketch.1"), "Pad.2 DN brp includes Sketch.1")
AssertTrue(_ArrIndexOf(r_pad.brp_features, "Pocket.1") < _ArrIndexOf(r_pad.brp_features, "Sketch.1"), "Pad.2 DN Pocket.1 before Sketch.1")
AssertTrue(_ArrIndexOf(r_pad.brp_features, "Pad.1") < _ArrIndexOf(r_pad.brp_features, "Sketch.1"), "Pad.2 DN Pad.1 before Sketch.1")
AssertEq(r_pad.brp_features[3], "Sketch.1", "Pad.2 DN sketch/profile sorted last")

; Real CATIA V5 B27 solid edge (boolean-assembled child body + fillet, exact live sample)
dn_chamfer := "Selection_REdge:(Edge:(Face:(Brp:(Pocket.1;0:(Brp:(Profile.4;1)));None:();Cf11:());Face:(Brp:(EdgeFillet.1_ResultOUT;(Brp:(Pocket.1;0:(Brp:(Profile.4;1)));Brp:(Solid.1;%2)));None:();Cf11:());None:(Limits1:();Limits2:());Cf11:());Chamfer.1_ResultOUT;Z0;G7600)"
r_chamfer := EdgeGeometry.ExtractBRepFeatureCandidates(dn_chamfer)
AssertEq(r_chamfer.result_feat, "Chamfer.1", "Chamfer.1 DN result_feat == Chamfer.1")
AssertEq(r_chamfer.result_tag, "Chamfer.1_ResultOUT", "Chamfer.1 DN result_tag == Chamfer.1_ResultOUT")
AssertTrue(_ArrContains(r_chamfer.brp_features, "Pocket.1"), "Chamfer.1 DN brp includes Pocket.1")
AssertTrue(_ArrContains(r_chamfer.brp_features, "EdgeFillet.1"), "Chamfer.1 DN brp strips _ResultOUT -> EdgeFillet.1")
AssertTrue(!_ArrContains(r_chamfer.brp_features, "EdgeFillet.1_ResultOUT"), "Chamfer.1 DN does not keep _ResultOUT suffix")
AssertTrue(_ArrContains(r_chamfer.brp_features, "Solid.1"), "Chamfer.1 DN brp includes Solid.1")
AssertTrue(_ArrContains(r_chamfer.brp_features, "Profile.4"), "Chamfer.1 DN brp includes Profile.4")
AssertEq(r_chamfer.brp_features.Length, 4, "Chamfer.1 DN unique brp feature count == 4")
AssertEq(r_chamfer.brp_features[4], "Profile.4", "Chamfer.1 DN profile sorted last")
AssertTrue(_ArrIndexOf(r_chamfer.brp_features, "Solid.1") < _ArrIndexOf(r_chamfer.brp_features, "Profile.4"), "Chamfer.1 DN Solid.1 before Profile.4")

; Datum Solid.1 without _ResultOUT
dn_datum := "Selection_REdge:(Edge:(Face:(Brp:(Solid.1;%2));None:();Cf11:());None:(Limits1:();Limits2:());Cf11:());Z0;G7600)"
r_datum := EdgeGeometry.ExtractBRepFeatureCandidates(dn_datum)
AssertEq(r_datum.result_feat, "", "Datum DN without _ResultOUT -> result_feat empty")
AssertEq(r_datum.result_tag, "", "Datum DN without _ResultOUT -> result_tag empty")
AssertTrue(_ArrContains(r_datum.brp_features, "Solid.1"), "Datum DN brp includes Solid.1")

; Wireframe edge (MonoDimFeatEdge)
dn_wire := "Selection_WireREdge:(MonoDimFeatEdge;Sketch.1;1)"
r_wire := EdgeGeometry.ExtractBRepFeatureCandidates(dn_wire)
AssertEq(r_wire.result_feat, "", "WireREdge DN -> result_feat empty")
AssertEq(r_wire.brp_features.Length, 0, "WireREdge DN -> no brp features")

; RSur / Face-only display name tail
dn_rsur := "Selection_RSur:(Face:(Brp:(Pad.2;0);None:();Cf11:());Pad.2_ResultOUT;Z0;G7600)"
r_rsur := EdgeGeometry.ExtractBRepFeatureCandidates(dn_rsur)
AssertEq(r_rsur.result_feat, "Pad.2", "RSur Face-only DN result_feat == Pad.2")
AssertEq(r_rsur.result_tag, "Pad.2_ResultOUT", "RSur Face-only DN result_tag == Pad.2_ResultOUT")

; Dedup preserving first occurrence
dn_dup := "Selection_REdge:(Edge:(Face:(Brp:(Pocket.1;2);None:();Cf11:());Face:(Brp:(Pocket.1;2);None:();Cf11:());None:(Limits1:();Limits2:());Cf11:());Pad.2_ResultOUT;Z0;G7600)"
r_dup := EdgeGeometry.ExtractBRepFeatureCandidates(dn_dup)
AssertEq(r_dup.brp_features.Length, 1, "Duplicate Brp features deduplicated")
AssertEq(r_dup.brp_features[1], "Pocket.1", "Duplicate Brp keeps Pocket.1")

; Empty input
r_empty := EdgeGeometry.ExtractBRepFeatureCandidates("")
AssertEq(r_empty.result_feat, "", "Empty DN result_feat empty")
AssertEq(r_empty.brp_features.Length, 0, "Empty DN brp empty")

; =============================================================================
; 2. EdgeGeometry.BuildFaceGraphBfsIndices
; =============================================================================

; Disconnected 2-component graph: A = 5 edges (1..5), B = 10 edges (6..15)
all_edges_bfs := []
Loop 5 {
    ci := A_Index
    ci_next := (ci < 5) ? (ci + 1) : 1
    all_edges_bfs.Push({ face_keys: ["fa" . ci, "fa" . ci_next] })
}
Loop 10 {
    ci2 := A_Index
    all_edges_bfs.Push({ face_keys: ["fb" . ci2, "fb" . (ci2 + 1)] })
}
bfs_a := EdgeGeometry.BuildFaceGraphBfsIndices(all_edges_bfs, 2, 20, 100)
AssertEq(bfs_a.indices.Length, 5, "Disconnected BFS stays inside component A (5 edges)")
AssertTrue(_ArrContains(bfs_a.indices, 1), "BFS A contains edge 1")
AssertTrue(_ArrContains(bfs_a.indices, 2), "BFS A contains seed edge 2")
AssertTrue(_ArrContains(bfs_a.indices, 3), "BFS A contains edge 3")
AssertTrue(_ArrContains(bfs_a.indices, 4), "BFS A contains edge 4")
AssertTrue(_ArrContains(bfs_a.indices, 5), "BFS A contains edge 5")
leaked_b := false
Loop 10 {
    if (_ArrContains(bfs_a.indices, 5 + A_Index))
        leaked_b := true
}
AssertTrue(!leaked_b, "BFS A leaked zero edges from component B (6..15)")
AssertTrue(bfs_a.reached_cap == false, "BFS A reached_cap == false")
AssertTrue(bfs_a.hops_used > 0, "BFS A used at least 1 hop")

; Chain of 20 edges sharing faces c1..c21
chain20 := []
Loop 20 {
    ci3 := A_Index
    chain20.Push({ face_keys: ["c" . ci3, "c" . (ci3 + 1)] })
}
bfs_h := EdgeGeometry.BuildFaceGraphBfsIndices(chain20, 1, 3, 100)
AssertEq(bfs_h.indices.Length, 4, "Chain BFS max_hops=3 expands seed + 3 hops (4 edges)")
AssertEq(bfs_h.hops_used, 3, "Chain BFS hops_used == 3")
AssertTrue(bfs_h.reached_cap == false, "Chain BFS hop-limited not cap-limited")
AssertTrue(!_ArrContains(bfs_h.indices, 5), "Chain BFS hop-limited excludes edge 5")

bfs_cap := EdgeGeometry.BuildFaceGraphBfsIndices(chain20, 1, 100, 6)
AssertEq(bfs_cap.indices.Length, 6, "Chain BFS max_nodes=6 caps at 6 edges")
AssertTrue(bfs_cap.reached_cap == true, "Chain BFS max_nodes cap sets reached_cap == true")
AssertTrue(_ArrContains(bfs_cap.indices, 6), "Capped BFS includes edge 6")

; Invalid seed / zero-hop behavior
bfs_bad := EdgeGeometry.BuildFaceGraphBfsIndices(chain20, 0, 10, 100)
AssertEq(bfs_bad.indices.Length, 0, "Invalid seed 0 -> empty indices")
AssertTrue(bfs_bad.reached_cap == false, "Invalid seed reached_cap == false")
bfs_zero := EdgeGeometry.BuildFaceGraphBfsIndices(chain20, 1, 0, 100)
AssertEq(bfs_zero.indices.Length, 1, "max_hops=0 returns only seed")
AssertEq(bfs_zero.hops_used, 0, "max_hops=0 hops_used == 0")

; face_keys derived from display_name when record has no face_keys
dn_face_a := "Selection_REdge:(Edge:(Face:(Brp:(F1;1);None:();Cf11:());Face:(Brp:(F2;1);None:();Cf11:());None:(Limits1:();Limits2:());Cf11:());Pad.1_ResultOUT;Z0;G7600)"
dn_face_b := "Selection_REdge:(Edge:(Face:(Brp:(F2;1);None:();Cf11:());Face:(Brp:(F3;1);None:();Cf11:());None:(Limits1:();Limits2:());Cf11:());Pad.1_ResultOUT;Z0;G7600)"
dn_face_c := "Selection_REdge:(Edge:(Face:(Brp:(F9;1);None:();Cf11:());Face:(Brp:(F10;1);None:();Cf11:());None:(Limits1:();Limits2:());Cf11:());Pad.1_ResultOUT;Z0;G7600)"
dn_edges := [{ display_name: dn_face_a }, { display_name: dn_face_b }, { display_name: dn_face_c }]
bfs_dn := EdgeGeometry.BuildFaceGraphBfsIndices(dn_edges, 1, 10, 50)
AssertEq(bfs_dn.indices.Length, 2, "BFS parses face_keys from display_name and joins shared face")
AssertTrue(_ArrContains(bfs_dn.indices, 2), "BFS display_name adjacency reaches edge 2")
AssertTrue(!_ArrContains(bfs_dn.indices, 3), "BFS display_name adjacency excludes unrelated edge 3")

; =============================================================================
; 3. CatiaEdgeService._BuildScopedQueries: strict ,sel only + working cache
; =============================================================================

CatiaEdgeService.ClearCache()

eq := CatiaEdgeService._BuildScopedQueries("edge", "inst_test_q")
AssertEq(eq.Length, 4, "edge scoped queries count == 4")
AssertEq(eq[1], "Topology.Edge,sel", "edge default query index 1 == Topology.Edge,sel")
eq_sel_ok := true
eq_forbid_ok := true
for qq in eq {
    if (SubStr(qq, -4) != ",sel")
        eq_sel_ok := false
    if (InStr(qq, ",in") || InStr(qq, ",all"))
        eq_forbid_ok := false
}
AssertTrue(eq_sel_ok, "all edge queries end with ,sel")
AssertTrue(eq_forbid_ok, "edge queries contain zero ,in and zero ,all")
AssertTrue(InStr(eq[4], "拓扑") > 0, "edge query fallback list keeps Chinese locale query")

CatiaEdgeService._working_edge_query["inst_test_q"] := "'拓扑'.'边线',sel"
eq_cached := CatiaEdgeService._BuildScopedQueries("edge", "inst_test_q")
AssertEq(eq_cached[1], "'拓扑'.'边线',sel", "cached edge query prioritized to index 1")
AssertEq(eq_cached[2], "Topology.Edge,sel", "remaining edge queries preserved after cached one")
AssertEq(eq_cached.Length, 4, "cached edge query list length still 4")
eq_other := CatiaEdgeService._BuildScopedQueries("edge", "inst_other_q")
AssertEq(eq_other[1], "Topology.Edge,sel", "per-instance edge cache isolated")

fq := CatiaEdgeService._BuildScopedQueries("face", "inst_test_f")
AssertEq(fq.Length, 4, "face scoped queries count == 4")
AssertEq(fq[1], "Topology.Face,sel", "face default query index 1 == Topology.Face,sel")
fq_sel_ok := true
fq_forbid_ok := true
for qq in fq {
    if (SubStr(qq, -4) != ",sel")
        fq_sel_ok := false
    if (InStr(qq, ",in") || InStr(qq, ",all"))
        fq_forbid_ok := false
}
AssertTrue(fq_sel_ok, "all face queries end with ,sel")
AssertTrue(fq_forbid_ok, "face queries contain zero ,in and zero ,all")
AssertTrue(InStr(fq[4], "拓扑") > 0, "face query fallback list keeps Chinese locale query")

CatiaEdgeService._working_face_query["inst_test_f"] := "'拓扑'.'面',sel"
fq_cached := CatiaEdgeService._BuildScopedQueries("face", "inst_test_f")
AssertEq(fq_cached[1], "'拓扑'.'面',sel", "cached face query prioritized to index 1")
AssertEq(fq_cached.Length, 4, "cached face query list length still 4")

CatiaEdgeService.ClearCache()
AssertTrue(!CatiaEdgeService._working_edge_query.Has("inst_test_q"), "ClearCache clears working edge query")
AssertTrue(!CatiaEdgeService._working_face_query.Has("inst_test_f"), "ClearCache clears working face query")

; =============================================================================
; 4. CatiaEdgeService._ResolveOwningSolidBody (mock Part / Bodies / Shapes)
; =============================================================================

; 4a. _ResultOUT -> FindObjectByName -> Body[2] (not MainBody)
body1 := MockBody("PartBody", false)
body2 := MockBody("几何体.2", false)
shapes1 := MockNode("Shapes", "Shapes", body1)
shapes2 := MockNode("Shapes", "Shapes", body2)
pad3 := MockNode("Pad.3", "Pad", shapes2)
part1 := MockPart([body1, body2], [], Map("Pad.3", pad3))
part1.MainBody := body1
part1.InWorkObject := body1
dn_pad3 := "Selection_REdge:(Edge:(Face:(Brp:(Pad.1;0:(Brp:(Sketch.1;2)));None:();Cf11:());Face:(Brp:(Pad.1;0);None:();Cf11:());None:(Limits1:();Limits2:());Cf11:());Pad.3_ResultOUT;Z0;G7600)"
own1 := CatiaEdgeService._ResolveOwningSolidBody(part1, "", "", dn_pad3)
AssertTrue(IsObject(own1), "result_out resolves an owning body object")
AssertEq(own1.name, "几何体.2", "result_out resolves Body[2] 几何体.2 (not MainBody PartBody)")
AssertTrue(ObjPtr(own1.obj) == ObjPtr(body2), "result_out obj is Body[2]")
AssertEq(own1.result_tag, "Pad.3_ResultOUT", "result_out preserves result_tag")
AssertEq(own1.source, "result_out", "result_out source == result_out")
AssertTrue(IsObject(own1.result_feat_obj) && ObjPtr(own1.result_feat_obj) == ObjPtr(pad3), "result_out carries result_feat_obj")
AssertEq(CatiaEdgeService._ExtractBodyKey(part1, "", "", dn_pad3), "几何体.2", "_ExtractBodyKey delegates to resolver")

; 4b. Priority 2: outer _ResultOUT unresolved, inner Brp feature resolves
pocket7 := MockNode("Pocket.7", "Pocket", shapes2)
part1.objects["Pocket.7"] := pocket7
dn_brp := "Selection_REdge:(Edge:(Face:(Brp:(Pocket.7;0);None:();Cf11:());Face:(Brp:(Pad.1;0);None:();Cf11:());None:(Limits1:();Limits2:());Cf11:());Pad.Unknown_ResultOUT;Z0;G7600)"
own2 := CatiaEdgeService._ResolveOwningSolidBody(part1, "", "", dn_brp)
AssertTrue(IsObject(own2), "brp_feature fallback resolves body object")
AssertEq(own2.name, "几何体.2", "brp_feature resolves 几何体.2")
AssertEq(own2.source, "brp_feature", "brp_feature source == brp_feature")
AssertEq(own2.result_tag, "Pad.Unknown_ResultOUT", "brp_feature preserves parsed result_tag")

; 4c. Priority 3: COM .Parent walk on val
val_node := MockNode("SelectedEdgeValue", "", shapes2)
own3 := CatiaEdgeService._ResolveOwningSolidBody(part1, val_node, "", "")
AssertTrue(IsObject(own3), "com_parent fallback resolves body object")
AssertEq(own3.name, "几何体.2", "com_parent resolves 几何体.2")
AssertEq(own3.source, "com_parent", "com_parent source == com_parent")

; 4d. Boolean child body (InBooleanOperation == true) penetrates upward to top-level body
top_b := MockBody("PartBody", false)
child_b := MockBody("几何体.2", true)
bool_feat := MockNode("Assemble.1", "Assemble")
bool_feat.Parent := top_b
child_b.Parent := bool_feat
child_shapes := MockNode("Shapes", "Shapes", child_b)
chamfer1 := MockNode("Chamfer.1", "Chamfer", child_shapes)
part_b := MockPart([top_b, child_b], [], Map("Chamfer.1", chamfer1))
part_b.MainBody := top_b
own_b := CatiaEdgeService._ResolveOwningSolidBody(part_b, "", "", dn_chamfer)
AssertTrue(IsObject(own_b), "boolean child body resolves top-level object")
AssertEq(own_b.name, "PartBody", "boolean child body climbs to top-level PartBody")
AssertTrue(ObjPtr(own_b.obj) == ObjPtr(top_b), "boolean child body returns top-level body object")
AssertEq(own_b.source, "result_out", "boolean child body source == result_out")
AssertEq(own_b.result_tag, "Chamfer.1_ResultOUT", "boolean child body preserves Chamfer.1_ResultOUT")

; 4e. Single-body part safely falls back to Bodies.Item(1)
single_b := MockBody("PartBody", false)
part_s := MockPart([single_b], [], Map())
part_s.MainBody := single_b
part_s.InWorkObject := single_b
own_s := CatiaEdgeService._ResolveOwningSolidBody(part_s, "", "", "Selection_REdge:(unparsable)")
AssertTrue(IsObject(own_s), "single-body fallback returns object")
AssertEq(own_s.name, "PartBody", "single-body fallback returns Bodies.Item(1)")
AssertEq(own_s.source, "single_body_fallback", "single-body fallback source == single_body_fallback")
AssertEq(own_s.result_tag, "", "single-body fallback result_tag empty")
AssertEq(CatiaEdgeService._ExtractBodyKey(part_s, "", "", "Selection_REdge:(unparsable)"), "PartBody", "single-body _ExtractBodyKey returns single body")

; 4f. Multi-body ambiguity refuses blind MainBody / InWorkObject fallback
mb1 := MockBody("PartBody", false)
mb2 := MockBody("几何体.2", false)
part_m := MockPart([mb1, mb2], [], Map())
part_m.MainBody := mb1
part_m.InWorkObject := mb1
own_m := CatiaEdgeService._ResolveOwningSolidBody(part_m, "", "", "Selection_REdge:(unparsable)")
AssertTrue(!IsObject(own_m) && own_m == "", "multi-body ambiguity returns empty string")
AssertEq(own_m, "", "multi-body resolution result is empty")
AssertEq(CatiaEdgeService._ExtractBodyKey(part_m, "", "", "Selection_REdge:(unparsable)"), "", "multi-body _ExtractBodyKey refuses blind fallback")

; 4g. Never returns a HybridBody (GSD) object or name
hb_s1 := MockBody("PartBody", false)
hb_s2 := MockBody("几何体.2", false)
hybrid := MockNode("HybridBody.1", "HybridBody")
hybrid_shapes := MockNode("Shapes", "Shapes", hybrid)
hybrid_feat := MockNode("PadHy.1", "GSDFeature", hybrid_shapes)
part_h := MockPart([hb_s1, hb_s2], [hybrid], Map("PadHy.1", hybrid_feat))
part_h.MainBody := hb_s1
dn_hy := "Selection_REdge:(Edge:(Face:(Brp:(PadHy.1;0);None:();Cf11:());None:();Cf11:());PadHy.1_ResultOUT;Z0;G7600)"
own_h := CatiaEdgeService._ResolveOwningSolidBody(part_h, "", "", dn_hy)
AssertTrue(!IsObject(own_h), "hybrid body feature in multi-solid part refuses resolution")
AssertEq(own_h, "", "never returns HybridBody (returns empty)")
solid_bodies := CatiaEdgeService._CollectSolidBodies(part_h)
AssertEq(solid_bodies.Length, 2, "_CollectSolidBodies excludes HybridBodies")
AssertTrue(CatiaEdgeService._ExtractBodyKey(part_h, "", "", dn_hy) != "HybridBody.1", "never returns HybridBody name")

; =============================================================================
; 5. IsFilletOrChamferDialogActive window classifier
; =============================================================================

root_win := 100
AssertTrue(CatiaEdgeService._IsDialogCandidateWindow(100, root_win, 0, "CATIAWindowClass", "CATIA V5 R27 - [Bracket_Fillet.CATPart]") == false, "main window Fillet filename excluded")
AssertTrue(CatiaEdgeService._IsDialogCandidateWindow(100, root_win, 0, "CATIAWindowClass", "[倒圆角零件.CATPart]") == false, "main window 倒圆角 filename excluded")
AssertTrue(CatiaEdgeService._IsDialogCandidateWindow(100, root_win, 0, "CATIAWindowClass", "[倒角零件.CATPart]") == false, "main window 倒角 filename excluded")
AssertTrue(CatiaEdgeService._IsDialogCandidateWindow(101, root_win, 0, "CATIAWindowClass", "Edge Fillet Definition") == false, "unowned non-dialog window Fillet title excluded")
AssertTrue(CatiaEdgeService._IsDialogCandidateWindow(102, root_win, 0, "CATIAWindowClass", "倒圆角定义") == false, "unowned non-dialog window Chinese title excluded")
AssertTrue(CatiaEdgeService._IsDialogCandidateWindow(103, root_win, 0, "#32770", "Edge Fillet Definition") == true, "unowned #32770 Fillet dialog included")
AssertTrue(CatiaEdgeService._IsDialogCandidateWindow(104, root_win, 0, "#32770", "倒圆角定义") == true, "unowned #32770 倒圆角 dialog included")
AssertTrue(CatiaEdgeService._IsDialogCandidateWindow(105, root_win, 0, "#32770", "倒角定义") == true, "unowned #32770 倒角 dialog included")
AssertTrue(CatiaEdgeService._IsDialogCandidateWindow(106, root_win, root_win, "CATDlgClass", "Chamfer Definition") == true, "owned child dialog Chamfer included")
AssertTrue(CatiaEdgeService._IsDialogCandidateWindow(107, root_win, root_win, "CATDlgClass", "倒圆角定义") == true, "owned child dialog 倒圆角 included")
AssertTrue(CatiaEdgeService._IsDialogCandidateWindow(108, root_win, root_win, "CATDlgClass", "倒角定义") == true, "owned child dialog 倒角 included")
AssertTrue(CatiaEdgeService._IsDialogCandidateWindow(109, root_win, root_win, "CATDlgClass", "Save As") == false, "owned child dialog unrelated title excluded")
AssertTrue(CatiaEdgeService._IsDialogCandidateWindow(0, root_win, root_win, "#32770", "Fillet") == false, "zero hwnd excluded")
AssertTrue(CatiaEdgeService._IsDialogCandidateWindow(100, root_win, root_win, "#32770", "Fillet") == false, "root hwnd never matched even as #32770")
AssertTrue(CatiaEdgeService._IsDialogCandidateWindow(110, root_win, root_win, "CATDlgClass", "") == false, "empty title excluded")

; =============================================================================
; Summary
; =============================================================================

if (failures.Length > 0) {
    for _, line in failures
        FileAppend(line . "`n", "*")
    FileAppend(Format("FAILED: {}/{} assertions failed.`n", failures.Length, total), "*")
    ExitApp(1)
}
FileAppend(Format("PASS: {}/{} assertions passed.`n", total, total), "*")
ExitApp(0)

; =============================================================================
; Helpers / Mocks
; =============================================================================

_TestOnError(err, mode) {
    msg := "ERROR: "
    try msg .= String(err.Message)
    FileAppend(msg . "`n", "*")
    ExitApp(1)
    return 1
}

_ArrIndexOf(arr, val) {
    for i, v in arr {
        if (String(v) == String(val))
            return i
    }
    return 0
}

_ArrContains(arr, val) {
    return _ArrIndexOf(arr, val) > 0
}

class MockCollection {
    __New(items := "") {
        this.items := IsObject(items) ? items : []
        this.Count := this.items.Length
    }
    Item(i) {
        return this.items[i]
    }
}

class MockPart {
    __New(bodies, hybrids := "", objects := "") {
        this.Bodies := MockCollection(bodies)
        this.HybridBodies := MockCollection(hybrids)
        this.Shapes := MockCollection([])
        this.objects := Map()
        if IsObject(objects) {
            for k, v in objects
                this.objects[k] := v
        }
        this.TypeName := "Part"
    }
    FindObjectByName(name) {
        if this.objects.Has(name)
            return this.objects[name]
        throw Error("FindObjectByName failed: " . String(name))
    }
}

class MockBody {
    __New(name, in_bool := false) {
        this.Name := name
        this.TypeName := "Body"
        this.InBooleanOperation := in_bool ? true : false
        this.Shapes := MockCollection([])
        this.Parent := ""
    }
}

class MockNode {
    __New(name, type_name := "", parent := "") {
        this.Name := name
        if (type_name != "")
            this.TypeName := type_name
        this.Parent := parent
    }
}
