#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

#Include ..\..\Actions\catia_edge_advisor\CatiaEdgeService.ahk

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
; 6. In-process SystemService.Evaluate payload parsers (offline)
; =============================================================================

TAB := Chr(9)
LF := Chr(10)
target_body := "几何体.2"
dn_line := "Selection_REdge:(Edge:(Face:(Brp:(Pad.1;0);None:();Cf11:());Face:(Brp:(Pad.1;1);None:();Cf11:());None:(Limits1:();Limits2:());Cf11:());Pad.1_ResultOUT;Z0;G7600)"
dn_circle := "Selection_REdge:(Edge:(Face:(Brp:(Pad.2;0);None:();Cf11:());None:();Cf11:());Pad.2_ResultOUT;Z0;G7600)"
dn_curve := "Selection_REdge:(Edge:(Face:(Brp:(Pocket.1;2);None:();Cf11:());Face:(Brp:(Pad.1;0);None:();Cf11:());None:(Limits1:();Limits2:());Cf11:());Chamfer.1_ResultOUT;Z0;G7600)"

row_line := "1" . TAB . "RectilinearTriDimFeatEdge" . TAB . "L" . TAB . "0,0,0,5,0,0,10,0,0" . TAB . "" . TAB . dn_line
row_circle := "2" . TAB . "CircleTriDimFeatEdge" . TAB . "9" . TAB . "10,0,0,0,10,0,-10,0,0" . TAB . "62.8318,10,0,0,0,0,0,1" . TAB . dn_circle
row_curve := "3" . TAB . "TriDimFeatEdge" . TAB . "8" . TAB . "0,0,0,2,1,0,4,0,0" . TAB . "12.5,0,0,0,0,0,0,0" . TAB . dn_curve
payload_ok := "OK" . TAB . "Topology.Edge,sel" . TAB . "3" . TAB . "3" . LF . row_line . LF . row_circle . LF . row_curve

parsed_ok := CatiaEdgeService._ParseInProcessEdgePayload(payload_ok, target_body)
AssertEq(parsed_ok.status, "OK", "edge payload OK status")
AssertEq(parsed_ok.used_q, "Topology.Edge,sel", "edge payload OK used_q")
AssertEq(parsed_ok.raw_cnt, 3, "edge payload OK raw_cnt")
AssertEq(parsed_ok.solid_cnt, 3, "edge payload OK solid_cnt")
AssertEq(parsed_ok.edges.Length, 3, "edge payload OK edges length")
e_line := parsed_ok.edges[1]
AssertTrue(e_line.is_line == true, "edge payload line is_line")
AssertTrue(_Approx(e_line.len, 10.0, 1.0e-6), "edge payload line len == 10")
AssertTrue(_Approx(e_line.dir[1], 1.0, 1.0e-6) && _Approx(e_line.dir[3], 0.0, 1.0e-6), "edge payload line dir derived from start/end")
AssertTrue(e_line.points_ok == true, "edge payload line points_ok")
AssertTrue(e_line.measured == true, "edge payload line measured")
AssertEq(e_line.edge_type, "RectilinearTriDimFeatEdge", "edge payload line edge_type")
AssertEq(e_line.result_tag, "Pad.1_ResultOUT", "edge payload line result_tag")
AssertEq(e_line.faces.Length, 2, "edge payload line faces parsed")
AssertTrue(CatiaEdgeService._IsBrepRefDescriptor(e_line.ref), "edge payload line ref is brep descriptor")
AssertEq(e_line.ref.dn, dn_line, "edge payload line ref dn")
AssertEq(e_line.ref.body_name, target_body, "edge payload line ref body_name")
AssertEq(e_line.ref.result_tag, "Pad.1_ResultOUT", "edge payload line ref result_tag")
e_circle := parsed_ok.edges[2]
AssertTrue(e_circle.is_circle == true, "edge payload circle is_circle")
AssertTrue(_Approx(e_circle.r, 10.0, 1.0e-6), "edge payload circle radius == 10")
AssertTrue(_Approx(e_circle.len, 62.8318, 1.0e-6), "edge payload circle len")
AssertTrue(_Approx(e_circle.center[1], 0.0, 1.0e-6) && _Approx(e_circle.center[2], 0.0, 1.0e-6) && _Approx(e_circle.center[3], 0.0, 1.0e-6), "edge payload circle center")
AssertTrue(_Approx(e_circle.axis[1], 0.0, 1.0e-6) && _Approx(e_circle.axis[2], 0.0, 1.0e-6) && _Approx(e_circle.axis[3], 1.0, 1.0e-6), "edge payload circle axis normalized")
AssertEq(e_circle.ref.body_name, target_body, "edge payload circle ref body_name")
AssertEq(e_circle.result_tag, "Pad.2_ResultOUT", "edge payload circle result_tag")
e_curve := parsed_ok.edges[3]
AssertTrue(e_curve.is_curve == true, "edge payload curve is_curve")
AssertTrue(_Approx(e_curve.len, 12.5, 1.0e-6), "edge payload curve len")
AssertEq(e_curve.ref.dn, dn_curve, "edge payload curve ref dn")
AssertEq(e_curve.ref.result_tag, "Chamfer.1_ResultOUT", "edge payload curve ref result_tag")

payload_fused := "FUSED" . TAB . "'拓扑'.'边线',sel" . TAB . "3001" . TAB . "2600"
p_fused := CatiaEdgeService._ParseInProcessEdgePayload(payload_fused, target_body)
AssertEq(p_fused.status, "FUSED", "edge payload FUSED status")
AssertEq(p_fused.used_q, "'拓扑'.'边线',sel", "edge payload FUSED used_q")
AssertEq(p_fused.raw_cnt, 3001, "edge payload FUSED raw_cnt")
AssertEq(p_fused.solid_cnt, 2600, "edge payload FUSED solid_cnt")
AssertEq(p_fused.edges.Length, 0, "edge payload FUSED no edges")

payload_timeout := "TIMEOUT" . TAB . "Topology.Edge,sel" . TAB . "120" . TAB . "174"
p_timeout := CatiaEdgeService._ParseInProcessEdgePayload(payload_timeout, target_body)
AssertEq(p_timeout.status, "TIMEOUT", "edge payload TIMEOUT status")
AssertEq(p_timeout.measured_cnt, 120, "edge payload TIMEOUT measured_cnt")
AssertEq(p_timeout.solid_cnt, 174, "edge payload TIMEOUT solid_cnt")

payload_empty := "EMPTY" . TAB . "Topology.Edge,sel" . TAB . "42"
p_empty := CatiaEdgeService._ParseInProcessEdgePayload(payload_empty, target_body)
AssertEq(p_empty.status, "EMPTY", "edge payload EMPTY status")
AssertEq(p_empty.raw_cnt, 42, "edge payload EMPTY raw_cnt")

p_err := CatiaEdgeService._ParseInProcessEdgePayload("ERR" . TAB . "NO_BODY", target_body)
AssertEq(p_err.status, "ERR", "edge payload ERR status")
p_notfound := CatiaEdgeService._ParseInProcessEdgePayload("NOTFOUND", target_body)
AssertEq(p_notfound.status, "NOTFOUND", "edge payload NOTFOUND status")

row_l2 := "1" . TAB . "RectilinearTriDimFeatEdge" . TAB . "L2" . TAB . "" . TAB . "7.5,0,0,1" . TAB . dn_line
payload_l2 := "OK" . TAB . "Topology.Edge,sel" . TAB . "1" . TAB . "1" . LF . row_l2
p_l2 := CatiaEdgeService._ParseInProcessEdgePayload(payload_l2, target_body)
AssertEq(p_l2.edges.Length, 1, "edge payload L2 row count")
AssertTrue(p_l2.edges[1].is_line == true, "edge payload L2 is_line")
AssertTrue(_Approx(p_l2.edges[1].len, 7.5, 1.0e-6), "edge payload L2 len")
AssertTrue(_Approx(p_l2.edges[1].dir[3], 1.0, 1.0e-6), "edge payload L2 dir")

; ---- Face geometry payload ----
fk_plane := "Brp:(Pad.1;0)"
fk_cyl := "Brp:(Pad.1;1)"
fk_sph := "Brp:(Pad.1;2)"
fk_cone := "Brp:(Pad.1;3)"
frow_plane := fk_plane . TAB . "plane" . TAB . "1,2,3,1,0,0,0,1,0"
frow_cyl := fk_cyl . TAB . "cylinder" . TAB . "0,0,0,0,0,1"
frow_sph := fk_sph . TAB . "sphere" . TAB . "1,2,3"
frow_cone := fk_cone . TAB . "cone" . TAB . "0,0,0,0,1,0,15"
fpayload := "OK" . TAB . "Topology.Face,sel" . LF . frow_plane . LF . frow_cyl . LF . frow_sph . LF . frow_cone
fg_map := Map()
fmissing := Map()
fmissing[fk_plane] := true
fmissing[fk_cyl] := true
fmissing[fk_sph] := true
fmissing[fk_cone] := true
fp := CatiaEdgeService._ParseInProcessFacePayload(fpayload, fg_map, fmissing)
AssertEq(fp.status, "OK", "face payload OK status")
AssertEq(fp.used_q, "Topology.Face,sel", "face payload used_q")
AssertEq(fg_map.Count, 4, "face payload resolved all 4 faces")
AssertEq(fp.resolved.Length, 4, "face payload resolved list length")
AssertEq(fmissing.Count, 0, "face payload deletes resolved keys from missing")
g_plane := fg_map[fk_plane]
AssertEq(g_plane.kind, "plane", "face plane kind")
AssertTrue(_Approx(g_plane.origin[1], 1.0, 1.0e-6) && _Approx(g_plane.origin[2], 2.0, 1.0e-6) && _Approx(g_plane.origin[3], 3.0, 1.0e-6), "face plane origin")
AssertTrue(_Approx(g_plane.normal[1], 0.0, 1.0e-6) && _Approx(g_plane.normal[2], 0.0, 1.0e-6) && _Approx(g_plane.normal[3], 1.0, 1.0e-6), "face plane normal = normalize(u x v)")
g_cyl := fg_map[fk_cyl]
AssertEq(g_cyl.kind, "cylinder", "face cylinder kind")
AssertTrue(_Approx(g_cyl.origin[1], 0.0, 1.0e-6) && _Approx(g_cyl.origin[3], 0.0, 1.0e-6), "face cylinder origin")
AssertTrue(_Approx(g_cyl.axis[3], 1.0, 1.0e-6), "face cylinder axis normalized")
g_sph := fg_map[fk_sph]
AssertEq(g_sph.kind, "sphere", "face sphere kind")
AssertTrue(_Approx(g_sph.center[1], 1.0, 1.0e-6) && _Approx(g_sph.center[2], 2.0, 1.0e-6) && _Approx(g_sph.center[3], 3.0, 1.0e-6), "face sphere center")
g_cone := fg_map[fk_cone]
AssertEq(g_cone.kind, "cone", "face cone kind")
AssertTrue(_Approx(g_cone.axis[2], 1.0, 1.0e-6), "face cone axis normalized")
AssertTrue(_Approx(g_cone.half_angle_deg, 15.0, 1.0e-6), "face cone half_angle_deg")

; ---- BRep ref descriptor detection ----
AssertTrue(CatiaEdgeService._IsBrepRefDescriptor({ __uclc_brep_ref: true, dn: "x", body_name: "b" }) == true, "_IsBrepRefDescriptor true for descriptor")
AssertTrue(CatiaEdgeService._IsBrepRefDescriptor({ dn: "x", body_name: "b" }) == false, "_IsBrepRefDescriptor false for plain object")
AssertTrue(CatiaEdgeService._IsBrepRefDescriptor("Selection_REdge:(x)") == false, "_IsBrepRefDescriptor false for string")
AssertTrue(CatiaEdgeService._IsBrepRefDescriptor({ __uclc_brep_ref: false }) == false, "_IsBrepRefDescriptor false when flag false")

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

_Approx(a, b, tol := 1.0e-6) {
    return Abs(a - b) <= tol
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
