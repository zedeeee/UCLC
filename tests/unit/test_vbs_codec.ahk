#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

#Include ..\..\Actions\catia_edge_advisor\CatiaEdgeService.ahk

; Offline unit tests for CatiaEdgeService in-process payload codec helpers:
;   - CatiaEdgeService._ParseCsvDoubles
;   - CatiaEdgeService._JoinTab
;   - CatiaEdgeService._ParseInProcessEdgePayload
;   - CatiaEdgeService._ParseInProcessFacePayload
;   - CatiaEdgeService._EvalVbs (mock app only, transparent fallback)
; Pure offline tests (no UI, no CATIA process required). Exit code: 0 = pass, 1 = fail.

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

tab := Chr(9)
lf := Chr(10)
dquote := Chr(34)

; =============================================================================
; 1. CatiaEdgeService._ParseCsvDoubles
; =============================================================================

csv_empty := CatiaEdgeService._ParseCsvDoubles("")
AssertEq(csv_empty.Length, 0, "csv empty string -> empty array")

csv_ws := CatiaEdgeService._ParseCsvDoubles("   " . tab . "  ")
AssertEq(csv_ws.Length, 0, "csv whitespace-only -> empty array")

csv_one := CatiaEdgeService._ParseCsvDoubles("5")
AssertEq(csv_one.Length, 1, "csv single value length == 1")
AssertTrue(_Approx(csv_one[1], 5.0, 1.0e-9), "csv single value == 5")

csv_pos := CatiaEdgeService._ParseCsvDoubles("1.5,2.25,3")
AssertEq(csv_pos.Length, 3, "csv positive floats length == 3")
AssertTrue(_Approx(csv_pos[1], 1.5, 1.0e-9), "csv positive float[1] == 1.5")
AssertTrue(_Approx(csv_pos[2], 2.25, 1.0e-9), "csv positive float[2] == 2.25")
AssertTrue(_Approx(csv_pos[3], 3.0, 1.0e-9), "csv integer[3] == 3.0")

csv_neg := CatiaEdgeService._ParseCsvDoubles("-2.5,-0.125,0")
AssertEq(csv_neg.Length, 3, "csv negative floats length == 3")
AssertTrue(_Approx(csv_neg[1], -2.5, 1.0e-9), "csv negative float[1] == -2.5")
AssertTrue(_Approx(csv_neg[2], -0.125, 1.0e-9), "csv negative float[2] == -0.125")
AssertTrue(_Approx(csv_neg[3], 0.0, 1.0e-9), "csv zero[3] == 0.0")

csv_spaces := CatiaEdgeService._ParseCsvDoubles(" 1.5 , -2.5 , 3 ")
AssertEq(csv_spaces.Length, 3, "csv spaces around commas length == 3")
AssertTrue(_Approx(csv_spaces[1], 1.5, 1.0e-9), "csv spaces around commas[1] == 1.5")
AssertTrue(_Approx(csv_spaces[2], -2.5, 1.0e-9), "csv spaces around commas[2] == -2.5")
AssertTrue(_Approx(csv_spaces[3], 3.0, 1.0e-9), "csv spaces around commas[3] == 3.0")

csv_lead := CatiaEdgeService._ParseCsvDoubles(",1,2")
AssertTrue(csv_lead.Length >= 2, "csv leading comma keeps following values")
AssertTrue(_Approx(csv_lead[1], 0.0, 1.0e-9), "csv leading comma empty field -> 0.0")
AssertTrue(_Approx(csv_lead[2], 1.0, 1.0e-9), "csv leading comma[2] == 1.0")
AssertTrue(_Approx(csv_lead[csv_lead.Length], 2.0, 1.0e-9), "csv leading comma last == 2.0")

csv_trail := CatiaEdgeService._ParseCsvDoubles("1,2,")
AssertTrue(csv_trail.Length >= 2, "csv trailing comma keeps preceding values")
AssertTrue(_Approx(csv_trail[1], 1.0, 1.0e-9), "csv trailing comma[1] == 1.0")
AssertTrue(_Approx(csv_trail[2], 2.0, 1.0e-9), "csv trailing comma[2] == 2.0")
AssertTrue(csv_trail.Length < 3 || _Approx(csv_trail[3], 0.0, 1.0e-9), "csv trailing comma empty field -> 0.0 if present")

csv_bad := CatiaEdgeService._ParseCsvDoubles("1,abc,3")
AssertEq(csv_bad.Length, 3, "csv malformed token keeps field count")
AssertTrue(_Approx(csv_bad[1], 1.0, 1.0e-9), "csv malformed token[1] == 1.0")
AssertTrue(_Approx(csv_bad[2], 0.0, 1.0e-9), "csv malformed token[2] -> 0.0")
AssertTrue(_Approx(csv_bad[3], 3.0, 1.0e-9), "csv malformed token[3] == 3.0")

; =============================================================================
; 2. CatiaEdgeService._JoinTab
; =============================================================================

jt_empty := CatiaEdgeService._JoinTab([])
AssertEq(jt_empty, "", "JoinTab empty array -> empty string")

jt_one := CatiaEdgeService._JoinTab(["only"])
AssertEq(jt_one, "only", "JoinTab single item -> item")

jt_multi := CatiaEdgeService._JoinTab(["a", "b", "c"])
AssertEq(jt_multi, "a" . tab . "b" . tab . "c", "JoinTab multi item is tab-separated")

jt_mixed := CatiaEdgeService._JoinTab(["a", "", 3])
AssertEq(jt_mixed, "a" . tab . tab . "3", "JoinTab stringifies items and keeps empty middle")

jt_str := CatiaEdgeService._JoinTab("not-an-array")
AssertEq(jt_str, "", "JoinTab non-object string -> empty string")

jt_num := CatiaEdgeService._JoinTab(42)
AssertEq(jt_num, "", "JoinTab non-object number -> empty string")

jt_empty_str := CatiaEdgeService._JoinTab("")
AssertEq(jt_empty_str, "", "JoinTab non-object empty string -> empty string")

; =============================================================================
; 3. CatiaEdgeService._ParseInProcessEdgePayload
; =============================================================================

target_body_a := "几何体.2"
target_body_b := "PartBody"

dn_line := "Selection_REdge:(Edge:(Face:(Brp:(Pad.1;0);None:();Cf11:());Face:(Brp:(Pad.1;1);None:();Cf11:());None:(Limits1:();Limits2:());Cf11:());Pad.1_ResultOUT;Z0;G7600)"
dn_circle := "Selection_REdge:(Edge:(Face:(Brp:(Pad.2;0);None:();Cf11:());None:();Cf11:());Pad.2_ResultOUT;Z0;G7600)"
dn_curve := "Selection_REdge:(Edge:(Face:(Brp:(Pocket.1;2);None:();Cf11:());Face:(Brp:(Pad.1;0);None:();Cf11:());None:(Limits1:();Limits2:());Cf11:());Chamfer.1_ResultOUT;Z0;G7600)"
dn_special := "Selection_REdge:(Edge:(Face:(Brp:(Pad.3;0);None:();Cf11:());None:();Cf11:());Pad.3_ResultOUT;Z0;G7600) " . dquote . "quoted" . dquote . " [bracket] 中文 边线"

row_line := "1" . tab . "RectilinearTriDimFeatEdge" . tab . "L" . tab . "0,0,0,5,0,0,10,0,0" . tab . "" . tab . dn_line
row_circle := "2" . tab . "CircleTriDimFeatEdge" . tab . "9" . tab . "10,0,0,0,10,0,-10,0,0" . tab . "62.8318,10,0,0,0,0,0,1" . tab . dn_circle
row_curve := "3" . tab . "TriDimFeatEdge" . tab . "8" . tab . "0,0,0,2,1,0,4,0,0" . tab . "12.5,0,0,0,0,0,0,0" . tab . dn_curve
row_special := "4" . tab . "TriDimFeatEdge" . tab . "8" . tab . " 0 , 0 , 0 , 1 , 0 , 0 , 2 , 0 , 0 " . tab . "3.25,0,0,0,0,0,0,0" . tab . dn_special

payload_ok := "OK" . tab . "Topology.Edge,sel" . tab . "4" . tab . "4" . lf
payload_ok .= row_line . lf . row_circle . lf . row_curve . lf . row_special

parsed_ok := CatiaEdgeService._ParseInProcessEdgePayload(payload_ok, target_body_a)
AssertEq(parsed_ok.status, "OK", "edge payload OK status")
AssertEq(parsed_ok.used_q, "Topology.Edge,sel", "edge payload OK used_q")
AssertEq(parsed_ok.raw_cnt, 4, "edge payload OK raw_cnt == 4")
AssertEq(parsed_ok.solid_cnt, 4, "edge payload OK solid_cnt == 4")
AssertEq(parsed_ok.measured_cnt, 4, "edge payload OK measured_cnt == 4")
AssertEq(parsed_ok.edges.Length, 4, "edge payload OK edges length == 4")

edge_line := parsed_ok.edges[1]
AssertEq(edge_line.index, 1, "edge line index == 1")
AssertEq(edge_line.body_key, target_body_a, "edge line body_key matches target")
AssertEq(edge_line.display_name, dn_line, "edge line display_name preserved")
AssertEq(edge_line.edge_type, "RectilinearTriDimFeatEdge", "edge line edge_type preserved")
AssertEq(edge_line.type_name, "", "edge line type_name defaults empty")
AssertTrue(edge_line.is_line == true, "edge line is_line == true")
AssertTrue(edge_line.is_circle == false, "edge line is_circle == false")
AssertTrue(edge_line.is_curve == false, "edge line is_curve == false")
AssertTrue(edge_line.measured == true, "edge line measured == true")
AssertTrue(edge_line.points_ok == true, "edge line points_ok == true")
AssertTrue(_Approx(edge_line.len, 10.0, 1.0e-6), "edge line len == 10")
AssertTrue(_Approx(edge_line.start[1], 0.0, 1.0e-6) && _Approx(edge_line.start[2], 0.0, 1.0e-6) && _Approx(edge_line.start[3], 0.0, 1.0e-6), "edge line start == [0,0,0]")
AssertTrue(_Approx(edge_line.mid[1], 5.0, 1.0e-6) && _Approx(edge_line.mid[2], 0.0, 1.0e-6) && _Approx(edge_line.mid[3], 0.0, 1.0e-6), "edge line mid == [5,0,0]")
AssertTrue(_Approx(edge_line.end[1], 10.0, 1.0e-6) && _Approx(edge_line.end[2], 0.0, 1.0e-6) && _Approx(edge_line.end[3], 0.0, 1.0e-6), "edge line end == [10,0,0]")
AssertTrue(_Approx(edge_line.dir[1], 1.0, 1.0e-6) && _Approx(edge_line.dir[2], 0.0, 1.0e-6) && _Approx(edge_line.dir[3], 0.0, 1.0e-6), "edge line dir == [1,0,0]")
AssertEq(edge_line.result_tag, "Pad.1_ResultOUT", "edge line result_tag")
AssertEq(edge_line.faces.Length, 2, "edge line faces parsed")
AssertEq(edge_line.face_keys.Length, 2, "edge line face_keys parsed")
AssertEq(edge_line.face_keys[1], "Brp:(Pad.1;0)", "edge line face_keys[1]")
AssertEq(edge_line.face_keys[2], "Brp:(Pad.1;1)", "edge line face_keys[2]")
AssertTrue(CatiaEdgeService._IsBrepRefDescriptor(edge_line.ref), "edge line ref is brep descriptor")
AssertEq(edge_line.ref.dn, dn_line, "edge line ref dn")
AssertEq(edge_line.ref.body_name, target_body_a, "edge line ref body_name matches target")
AssertEq(edge_line.ref.result_tag, "Pad.1_ResultOUT", "edge line ref result_tag")
AssertEq(edge_line.value, "", "edge line value defaults empty")

edge_circle := parsed_ok.edges[2]
AssertEq(edge_circle.index, 2, "edge circle index == 2")
AssertEq(edge_circle.body_key, target_body_a, "edge circle body_key matches target")
AssertTrue(edge_circle.is_circle == true, "edge circle is_circle == true")
AssertTrue(edge_circle.is_line == false, "edge circle is_line == false")
AssertTrue(edge_circle.is_curve == false, "edge circle is_curve == false")
AssertTrue(_Approx(edge_circle.len, 62.8318, 1.0e-6), "edge circle len == 62.8318")
AssertTrue(_Approx(edge_circle.r, 10.0, 1.0e-6), "edge circle r == 10")
AssertTrue(_Approx(edge_circle.center[1], 0.0, 1.0e-6) && _Approx(edge_circle.center[2], 0.0, 1.0e-6) && _Approx(edge_circle.center[3], 0.0, 1.0e-6), "edge circle center == [0,0,0]")
AssertTrue(_Approx(edge_circle.axis[1], 0.0, 1.0e-6) && _Approx(edge_circle.axis[2], 0.0, 1.0e-6) && _Approx(edge_circle.axis[3], 1.0, 1.0e-6), "edge circle axis normalized [0,0,1]")
AssertEq(edge_circle.edge_type, "CircleTriDimFeatEdge", "edge circle edge_type preserved")
AssertEq(edge_circle.result_tag, "Pad.2_ResultOUT", "edge circle result_tag")
AssertEq(edge_circle.ref.body_name, target_body_a, "edge circle ref body_name")

edge_curve := parsed_ok.edges[3]
AssertEq(edge_curve.index, 3, "edge curve index == 3")
AssertEq(edge_curve.body_key, target_body_a, "edge curve body_key matches target")
AssertTrue(edge_curve.is_curve == true, "edge curve is_curve == true")
AssertTrue(edge_curve.is_line == false, "edge curve is_line == false")
AssertTrue(edge_curve.is_circle == false, "edge curve is_circle == false")
AssertTrue(_Approx(edge_curve.len, 12.5, 1.0e-6), "edge curve len == 12.5")
AssertEq(edge_curve.edge_type, "TriDimFeatEdge", "edge curve edge_type preserved")
AssertEq(edge_curve.result_tag, "Chamfer.1_ResultOUT", "edge curve result_tag")
AssertEq(edge_curve.ref.dn, dn_curve, "edge curve ref dn")

edge_special := parsed_ok.edges[4]
AssertEq(edge_special.index, 4, "edge special index == 4")
AssertEq(edge_special.display_name, dn_special, "edge special display_name preserves quotes/spaces/brackets/Unicode")
AssertEq(edge_special.ref.dn, dn_special, "edge special ref dn preserves quotes/spaces/brackets/Unicode")
AssertEq(edge_special.result_tag, "Pad.3_ResultOUT", "edge special result_tag")
AssertEq(edge_special.body_key, target_body_a, "edge special body_key matches target")
AssertEq(edge_special.ref.body_name, target_body_a, "edge special ref body_name matches target")
AssertEq(edge_special.face_keys.Length, 1, "edge special face_keys count")
AssertEq(edge_special.face_keys[1], "Brp:(Pad.3;0)", "edge special face_keys[1]")
AssertTrue(edge_special.is_curve == true, "edge special is_curve == true")
AssertTrue(edge_special.points_ok == true, "edge special points_ok == true")
AssertTrue(_Approx(edge_special.len, 3.25, 1.0e-6), "edge special len == 3.25")
AssertTrue(_Approx(edge_special.end[1], 2.0, 1.0e-6), "edge special end[1] == 2 with spaced CSV")

; body-key isolation: same payload parsed for another body key
parsed_body_b := CatiaEdgeService._ParseInProcessEdgePayload(payload_ok, target_body_b)
AssertEq(parsed_body_b.status, "OK", "edge payload body B status OK")
AssertEq(parsed_body_b.edges.Length, 4, "edge payload body B edges length == 4")
AssertEq(parsed_body_b.edges[1].body_key, target_body_b, "edge payload body B edge[1] body_key == PartBody")
AssertEq(parsed_body_b.edges[1].ref.body_name, target_body_b, "edge payload body B edge[1] ref body_name == PartBody")
AssertEq(parsed_body_b.edges[4].body_key, target_body_b, "edge payload body B edge[4] body_key == PartBody")
AssertEq(parsed_body_b.edges[4].display_name, dn_special, "edge payload body B keeps special display_name")
AssertEq(parsed_ok.edges[1].body_key, target_body_a, "edge payload body A result not mutated by body B parse")
AssertTrue(parsed_ok.edges[1].body_key != target_body_b, "edge payload body A key isolated from body B")

; max-edge header counts preserved without clamping
payload_max := "OK" . tab . "Topology.Edge,sel" . tab . "3001" . tab . "2600" . lf . row_line
parsed_max := CatiaEdgeService._ParseInProcessEdgePayload(payload_max, target_body_a)
AssertEq(parsed_max.status, "OK", "edge payload max header status OK")
AssertEq(parsed_max.raw_cnt, 3001, "edge payload max header raw_cnt preserved")
AssertEq(parsed_max.solid_cnt, 2600, "edge payload max header solid_cnt preserved")
AssertEq(parsed_max.edges.Length, 1, "edge payload max header still parses provided records")
AssertEq(parsed_max.measured_cnt, 1, "edge payload max header measured_cnt == records parsed")
AssertTrue(_Approx(parsed_max.edges[1].len, 10.0, 1.0e-6), "edge payload max header record len == 10")

; L2 fallback when points are invalid
row_l2 := "1" . tab . "RectilinearTriDimFeatEdge" . tab . "L2" . tab . "" . tab . "7.5,0,0,1" . tab . dn_line
p_l2 := CatiaEdgeService._ParseInProcessEdgePayload("OK" . tab . "Q" . tab . "1" . tab . "1" . lf . row_l2, target_body_a)
AssertEq(p_l2.edges.Length, 1, "edge payload L2 fallback row parsed")
AssertTrue(p_l2.edges[1].is_line == true, "edge payload L2 is_line == true")
AssertTrue(p_l2.edges[1].points_ok == false, "edge payload L2 points_ok == false")
AssertTrue(_Approx(p_l2.edges[1].len, 7.5, 1.0e-6), "edge payload L2 len from extra == 7.5")
AssertTrue(_Approx(p_l2.edges[1].dir[3], 1.0, 1.0e-6), "edge payload L2 dir from extra == [0,0,1]")

; ERR / NOTFOUND / empty / whitespace / unknown status
p_err := CatiaEdgeService._ParseInProcessEdgePayload("ERR" . tab . "NO_BODY", target_body_a)
AssertEq(p_err.status, "ERR", "edge payload ERR NO_BODY status")
AssertEq(p_err.used_q, "", "edge payload ERR NO_BODY used_q empty")
AssertEq(p_err.raw_cnt, 0, "edge payload ERR NO_BODY raw_cnt == 0")
AssertEq(p_err.solid_cnt, 0, "edge payload ERR NO_BODY solid_cnt == 0")
AssertEq(p_err.measured_cnt, 0, "edge payload ERR NO_BODY measured_cnt == 0")
AssertEq(p_err.edges.Length, 0, "edge payload ERR NO_BODY edges empty")

p_err2 := CatiaEdgeService._ParseInProcessEdgePayload("ERR" . tab . "NO_SPA", target_body_a)
AssertEq(p_err2.status, "ERR", "edge payload ERR NO_SPA status")
AssertEq(p_err2.edges.Length, 0, "edge payload ERR NO_SPA edges empty")

p_err_bare := CatiaEdgeService._ParseInProcessEdgePayload("ERR", target_body_a)
AssertEq(p_err_bare.status, "ERR", "edge payload bare ERR status")

p_notfound := CatiaEdgeService._ParseInProcessEdgePayload("NOTFOUND", target_body_a)
AssertEq(p_notfound.status, "NOTFOUND", "edge payload NOTFOUND status")
AssertEq(p_notfound.edges.Length, 0, "edge payload NOTFOUND edges empty")

p_empty := CatiaEdgeService._ParseInProcessEdgePayload("", target_body_a)
AssertEq(p_empty.status, "ERR", "edge payload empty string status ERR")
AssertEq(p_empty.edges.Length, 0, "edge payload empty string edges empty")

p_ws := CatiaEdgeService._ParseInProcessEdgePayload("  " . tab . " ", target_body_a)
AssertEq(p_ws.status, "ERR", "edge payload whitespace-only status ERR")
AssertEq(p_ws.edges.Length, 0, "edge payload whitespace-only edges empty")

p_bogus_status := CatiaEdgeService._ParseInProcessEdgePayload("BOGUS" . tab . "x" . tab . "1" . tab . "1", target_body_a)
AssertEq(p_bogus_status.status, "ERR", "edge payload unknown status coerced to ERR")
AssertEq(p_bogus_status.edges.Length, 0, "edge payload unknown status edges empty")

; header-only and bare OK
p_hdr_only := CatiaEdgeService._ParseInProcessEdgePayload("OK" . tab . "Topology.Edge,sel", target_body_a)
AssertEq(p_hdr_only.status, "OK", "edge payload header-only status OK")
AssertEq(p_hdr_only.used_q, "Topology.Edge,sel", "edge payload header-only used_q")
AssertEq(p_hdr_only.raw_cnt, 0, "edge payload header-only raw_cnt == 0")
AssertEq(p_hdr_only.solid_cnt, 0, "edge payload header-only solid_cnt == 0")
AssertEq(p_hdr_only.edges.Length, 0, "edge payload header-only edges empty")

p_ok_bare := CatiaEdgeService._ParseInProcessEdgePayload("OK", target_body_a)
AssertEq(p_ok_bare.status, "OK", "edge payload bare OK status OK")
AssertEq(p_ok_bare.used_q, "", "edge payload bare OK used_q empty")
AssertEq(p_ok_bare.edges.Length, 0, "edge payload bare OK edges empty")

p_hdr_bad := CatiaEdgeService._ParseInProcessEdgePayload("OK" . tab . "Q" . tab . "abc" . tab . "def" . lf . row_line, target_body_a)
AssertEq(p_hdr_bad.status, "OK", "edge payload non-numeric header counts status OK")
AssertEq(p_hdr_bad.used_q, "Q", "edge payload non-numeric header counts used_q")
AssertEq(p_hdr_bad.raw_cnt, 0, "edge payload non-numeric raw_cnt coerced to 0")
AssertEq(p_hdr_bad.solid_cnt, 0, "edge payload non-numeric solid_cnt coerced to 0")
AssertEq(p_hdr_bad.edges.Length, 1, "edge payload non-numeric header still parses records")

; truncated / malformed record lines
p_trunc := CatiaEdgeService._ParseInProcessEdgePayload("OK" . tab . "Topology.Edge,sel" . tab . "2" . tab . "2" . lf . "1" . tab . "RectilinearTriDimFeatEdge" . tab . "L", target_body_a)
AssertEq(p_trunc.status, "OK", "edge payload truncated record status OK")
AssertEq(p_trunc.used_q, "Topology.Edge,sel", "edge payload truncated record used_q")
AssertEq(p_trunc.raw_cnt, 2, "edge payload truncated record raw_cnt")
AssertEq(p_trunc.edges.Length, 0, "edge payload truncated record (<5 fields) skipped")
AssertEq(p_trunc.measured_cnt, 0, "edge payload truncated record measured_cnt == 0")

p_short4 := CatiaEdgeService._ParseInProcessEdgePayload("OK" . tab . "Q" . tab . "1" . tab . "1" . lf . "1" . tab . "Edge" . tab . "L" . tab . "0,0,0", target_body_a)
AssertEq(p_short4.status, "OK", "edge payload 4-field record status OK")
AssertEq(p_short4.edges.Length, 0, "edge payload 4-field record skipped")

p_malformed := "OK" . tab . "Q" . tab . "2" . tab . "2" . lf
p_malformed .= "1" . tab . "TriDimFeatEdge" . tab . "L" . tab . "bad,csv" . tab . "" . tab . "" . lf
p_malformed .= "2" . tab . "TriDimFeatEdge" . tab . "bogus" . tab . "" . tab . "" . tab . "" . lf
p_malformed .= lf . "truncated" . lf
pm := CatiaEdgeService._ParseInProcessEdgePayload(p_malformed, target_body_a)
AssertEq(pm.status, "OK", "edge payload malformed status OK")
AssertEq(pm.edges.Length, 2, "edge payload malformed keeps only complete records")
AssertEq(pm.measured_cnt, 2, "edge payload malformed measured_cnt == 2")
AssertTrue(pm.edges[1].is_line == true, "edge payload malformed bad CSV is_line still true")
AssertTrue(pm.edges[1].points_ok == false, "edge payload malformed bad CSV points_ok false")
AssertTrue(_Approx(pm.edges[1].len, 0.0, 1.0e-9), "edge payload malformed bad CSV len stays 0")
AssertEq(pm.edges[1].display_name, "", "edge payload malformed missing dn field -> empty")
AssertTrue(pm.edges[2].is_line == false, "edge payload malformed bogus gn not line")
AssertTrue(pm.edges[2].is_circle == false, "edge payload malformed bogus gn not circle")
AssertTrue(pm.edges[2].is_curve == false, "edge payload malformed bogus gn not curve")
AssertTrue(_Approx(pm.edges[2].len, 0.0, 1.0e-9), "edge payload malformed bogus gn len stays 0")
AssertEq(pm.edges[2].display_name, "", "edge payload malformed bogus gn dn empty")
AssertEq(pm.edges[2].result_tag, "", "edge payload malformed bogus gn result_tag empty")
AssertEq(pm.edges[2].face_keys.Length, 0, "edge payload malformed bogus gn face_keys empty")

; CRLF line endings normalized
p_crlf := "OK" . tab . "Q" . tab . "1" . tab . "1" . Chr(13) . lf . row_line . Chr(13) . lf
p_crlf_res := CatiaEdgeService._ParseInProcessEdgePayload(p_crlf, target_body_a)
AssertEq(p_crlf_res.status, "OK", "edge payload CRLF status OK")
AssertEq(p_crlf_res.edges.Length, 1, "edge payload CRLF parses record")
AssertEq(p_crlf_res.edges[1].display_name, dn_line, "edge payload CRLF display_name intact")
AssertTrue(_Approx(p_crlf_res.edges[1].len, 10.0, 1.0e-6), "edge payload CRLF record len == 10")

; =============================================================================
; 4. CatiaEdgeService._ParseInProcessFacePayload
; =============================================================================

fk_plane := "Brp:(Pad.1;0)"
fk_cyl := "Brp:(Pad.1;1)"
fk_sph := "Brp:(Pad.1;2)"
fk_cone := "Brp:(Pad.1;3)"
fk_spaces := "Brp:(Pad.4;0)"
fk_unrelated := "Brp:(Pad.9;0)"

fpayload_ok := "OK" . tab . "Topology.Face,sel" . lf
fpayload_ok .= fk_plane . tab . "plane" . tab . "1,2,3,1,0,0,0,1,0" . lf
fpayload_ok .= fk_cyl . tab . "cylinder" . tab . "0,0,0,0,0,1" . lf
fpayload_ok .= fk_sph . tab . "sphere" . tab . "1,2,3" . lf
fpayload_ok .= fk_cone . tab . "cone" . tab . "0,0,0,0,1,0,15" . lf
fpayload_ok .= fk_spaces . tab . " sphere " . tab . " 4 , 5 , 6 " . lf
fpayload_ok .= lf

fg_map := Map()
f_missing := Map()
f_missing[fk_plane] := true
f_missing[fk_cyl] := true
f_missing[fk_sph] := true
f_missing[fk_cone] := true
f_missing[fk_spaces] := true
f_missing[fk_unrelated] := true

fp_ok := CatiaEdgeService._ParseInProcessFacePayload(fpayload_ok, fg_map, f_missing)
AssertEq(fp_ok.status, "OK", "face payload OK status")
AssertEq(fp_ok.used_q, "Topology.Face,sel", "face payload OK used_q")
AssertEq(fp_ok.resolved.Length, 5, "face payload OK resolved length == 5")
AssertEq(fg_map.Count, 5, "face payload OK populates face_geom_map")
AssertEq(f_missing.Count, 1, "face payload OK deletes resolved keys from missing")
AssertTrue(f_missing.Has(fk_unrelated), "face payload keeps unrelated missing key")
AssertTrue(!f_missing.Has(fk_plane), "face payload deletes plane from missing")
AssertTrue(!f_missing.Has(fk_cyl), "face payload deletes cylinder from missing")
AssertTrue(!f_missing.Has(fk_sph), "face payload deletes sphere from missing")
AssertTrue(!f_missing.Has(fk_cone), "face payload deletes cone from missing")
AssertTrue(!f_missing.Has(fk_spaces), "face payload deletes spaced sphere from missing")
AssertTrue(_ArrContains(fp_ok.resolved, fk_plane), "face payload resolved contains plane")
AssertTrue(_ArrContains(fp_ok.resolved, fk_cyl), "face payload resolved contains cylinder")
AssertTrue(_ArrContains(fp_ok.resolved, fk_sph), "face payload resolved contains sphere")
AssertTrue(_ArrContains(fp_ok.resolved, fk_cone), "face payload resolved contains cone")
AssertTrue(_ArrContains(fp_ok.resolved, fk_spaces), "face payload resolved contains spaced sphere")

g_plane := fg_map[fk_plane]
AssertEq(g_plane.kind, "plane", "face plane kind")
AssertTrue(_Approx(g_plane.origin[1], 1.0, 1.0e-6) && _Approx(g_plane.origin[2], 2.0, 1.0e-6) && _Approx(g_plane.origin[3], 3.0, 1.0e-6), "face plane origin == [1,2,3]")
AssertTrue(_Approx(g_plane.normal[1], 0.0, 1.0e-6) && _Approx(g_plane.normal[2], 0.0, 1.0e-6) && _Approx(g_plane.normal[3], 1.0, 1.0e-6), "face plane normal == normalize(u x v)")
AssertTrue(_Approx(g_plane.axis[1], 0.0, 1.0e-6) && _Approx(g_plane.axis[2], 0.0, 1.0e-6) && _Approx(g_plane.axis[3], 0.0, 1.0e-6), "face plane axis defaults to zero")
AssertEq(g_plane.half_angle_deg, "", "face plane half_angle_deg defaults empty")

g_cyl := fg_map[fk_cyl]
AssertEq(g_cyl.kind, "cylinder", "face cylinder kind")
AssertTrue(_Approx(g_cyl.origin[1], 0.0, 1.0e-6) && _Approx(g_cyl.origin[2], 0.0, 1.0e-6) && _Approx(g_cyl.origin[3], 0.0, 1.0e-6), "face cylinder origin == [0,0,0]")
AssertTrue(_Approx(g_cyl.axis[1], 0.0, 1.0e-6) && _Approx(g_cyl.axis[2], 0.0, 1.0e-6) && _Approx(g_cyl.axis[3], 1.0, 1.0e-6), "face cylinder axis normalized [0,0,1]")

g_sph := fg_map[fk_sph]
AssertEq(g_sph.kind, "sphere", "face sphere kind")
AssertTrue(_Approx(g_sph.center[1], 1.0, 1.0e-6) && _Approx(g_sph.center[2], 2.0, 1.0e-6) && _Approx(g_sph.center[3], 3.0, 1.0e-6), "face sphere center == [1,2,3]")

g_cone := fg_map[fk_cone]
AssertEq(g_cone.kind, "cone", "face cone kind")
AssertTrue(_Approx(g_cone.origin[1], 0.0, 1.0e-6) && _Approx(g_cone.origin[2], 0.0, 1.0e-6) && _Approx(g_cone.origin[3], 0.0, 1.0e-6), "face cone origin == [0,0,0]")
AssertTrue(_Approx(g_cone.axis[1], 0.0, 1.0e-6) && _Approx(g_cone.axis[2], 1.0, 1.0e-6) && _Approx(g_cone.axis[3], 0.0, 1.0e-6), "face cone axis normalized [0,1,0]")
AssertTrue(_Approx(g_cone.half_angle_deg, 15.0, 1.0e-6), "face cone half_angle_deg == 15")

g_spaces := fg_map[fk_spaces]
AssertEq(g_spaces.kind, "sphere", "face payload trims spaces around kind")
AssertTrue(_Approx(g_spaces.center[1], 4.0, 1.0e-6) && _Approx(g_spaces.center[2], 5.0, 1.0e-6) && _Approx(g_spaces.center[3], 6.0, 1.0e-6), "face payload parses CSV with spaces around commas")

; existing key in face_geom_map is skipped (not overwritten, not resolved)
fg_keep := Map()
fg_keep[fk_plane] := { kind: "sentinel", origin: [9.0, 9.0, 9.0] }
f_missing_keep := Map()
f_missing_keep[fk_plane] := true
fp_keep := CatiaEdgeService._ParseInProcessFacePayload("OK" . tab . "Q" . lf . fk_plane . tab . "plane" . tab . "1,2,3,1,0,0,0,1,0", fg_keep, f_missing_keep)
AssertEq(fp_keep.status, "OK", "face payload existing-key status OK")
AssertEq(fp_keep.used_q, "Q", "face payload existing-key used_q")
AssertEq(fp_keep.resolved.Length, 0, "face payload existing key skipped in resolved")
AssertEq(fg_keep.Count, 1, "face payload existing key not duplicated")
AssertEq(fg_keep[fk_plane].kind, "sentinel", "face payload existing key geometry not overwritten")
AssertTrue(_Approx(fg_keep[fk_plane].origin[1], 9.0, 1.0e-6), "face payload existing key origin preserved")
AssertTrue(f_missing_keep.Has(fk_plane), "face payload existing-key skip keeps missing entry")

; header-only / partial / truncated / malformed lines
fg_part := Map()
fp_hdr_only := CatiaEdgeService._ParseInProcessFacePayload("OK" . tab . "Q", fg_part)
AssertEq(fp_hdr_only.status, "OK", "face payload header-only status OK")
AssertEq(fp_hdr_only.used_q, "Q", "face payload header-only used_q")
AssertEq(fp_hdr_only.resolved.Length, 0, "face payload header-only resolved empty")
AssertEq(fg_part.Count, 0, "face payload header-only map empty")

fg_short := Map()
fp_short := CatiaEdgeService._ParseInProcessFacePayload("OK" . tab . "Q" . lf . "onlytwo" . tab . "plane", fg_short)
AssertEq(fp_short.status, "OK", "face payload short line status OK")
AssertEq(fp_short.resolved.Length, 0, "face payload skips line with fewer than 3 fields")
AssertEq(fg_short.Count, 0, "face payload short line map empty")

fg_trunc := Map()
f_missing_trunc := Map()
f_missing_trunc[fk_plane] := true
fp_trunc := CatiaEdgeService._ParseInProcessFacePayload("OK" . tab . "Q" . lf . fk_plane . tab . "plane" . tab . "1,2,3", fg_trunc, f_missing_trunc)
AssertEq(fp_trunc.status, "OK", "face payload truncated plane status OK")
AssertEq(fp_trunc.resolved.Length, 0, "face payload rejects truncated plane CSV")
AssertEq(fg_trunc.Count, 0, "face payload truncated plane not stored")
AssertTrue(f_missing_trunc.Has(fk_plane), "face payload keeps missing key for invalid geometry")

fg_zero_axis := Map()
fp_zero_axis := CatiaEdgeService._ParseInProcessFacePayload("OK" . tab . "Q" . lf . fk_cyl . tab . "cylinder" . tab . "0,0,0,0,0,0", fg_zero_axis)
AssertEq(fp_zero_axis.resolved.Length, 0, "face payload rejects cylinder with zero axis")
AssertEq(fg_zero_axis.Count, 0, "face payload zero-axis cylinder not stored")

fg_short_sph := Map()
fp_short_sph := CatiaEdgeService._ParseInProcessFacePayload("OK" . tab . "Q" . lf . fk_sph . tab . "sphere" . tab . "1,2", fg_short_sph)
AssertEq(fp_short_sph.resolved.Length, 0, "face payload rejects sphere with fewer than 3 values")
AssertEq(fg_short_sph.Count, 0, "face payload short sphere not stored")

fg_unknown := Map()
fp_unknown := CatiaEdgeService._ParseInProcessFacePayload("OK" . tab . "Q" . lf . fk_plane . tab . "bogus" . tab . "1,2,3,4,5,6,7,8,9", fg_unknown)
AssertEq(fp_unknown.resolved.Length, 0, "face payload rejects unknown geometry kind")
AssertEq(fg_unknown.Count, 0, "face payload unknown kind not stored")

fg_cone_big := Map()
fp_cone_big := CatiaEdgeService._ParseInProcessFacePayload("OK" . tab . "Q" . lf . fk_cone . tab . "cone" . tab . "0,0,0,0,1,0,120", fg_cone_big)
AssertEq(fp_cone_big.resolved.Length, 1, "face payload accepts cone with out-of-range angle")
AssertEq(fg_cone_big[fk_cone].kind, "cone", "face payload out-of-range cone kind")
AssertEq(fg_cone_big[fk_cone].half_angle_deg, "", "face payload leaves out-of-range cone angle empty")

fg_mixed := Map()
fpayload_mixed := "OK" . tab . "Q" . lf
fpayload_mixed .= "bad" . lf
fpayload_mixed .= fk_plane . tab . "plane" . tab . "1,2" . lf
fpayload_mixed .= fk_sph . tab . "sphere" . tab . "1,2,3" . lf
fpayload_mixed .= lf
fp_mixed := CatiaEdgeService._ParseInProcessFacePayload(fpayload_mixed, fg_mixed)
AssertEq(fp_mixed.status, "OK", "face payload mixed status OK")
AssertEq(fp_mixed.resolved.Length, 1, "face payload parses valid line after malformed lines")
AssertEq(fp_mixed.resolved[1], fk_sph, "face payload mixed resolves only valid sphere")
AssertEq(fg_mixed.Count, 1, "face payload mixed map count == 1")
AssertTrue(fg_mixed.Has(fk_sph), "face payload mixed map has sphere key")

; CRLF line endings normalized
fg_crlf := Map()
fp_crlf := CatiaEdgeService._ParseInProcessFacePayload("OK" . tab . "Q" . Chr(13) . lf . fk_sph . tab . "sphere" . tab . "1,2,3" . Chr(13) . lf, fg_crlf)
AssertEq(fp_crlf.status, "OK", "face payload CRLF status OK")
AssertEq(fp_crlf.resolved.Length, 1, "face payload CRLF resolves record")
AssertEq(fg_crlf[fk_sph].kind, "sphere", "face payload CRLF sphere kind")

; two-argument call (missing omitted) and non-Map map argument
fg_two_arg := Map()
fp_two_arg := CatiaEdgeService._ParseInProcessFacePayload("OK" . tab . "Q" . lf . fk_sph . tab . "sphere" . tab . "1,2,3", fg_two_arg)
AssertEq(fp_two_arg.status, "OK", "face payload works without missing map")
AssertEq(fp_two_arg.resolved.Length, 1, "face payload without missing map resolves key")
AssertEq(fg_two_arg.Count, 1, "face payload without missing map populates map")

fp_nonmap := CatiaEdgeService._ParseInProcessFacePayload("OK" . tab . "Q" . lf . fk_sph . tab . "sphere" . tab . "1,2,3", "")
AssertEq(fp_nonmap.status, "OK", "face payload accepts non-Map map argument")
AssertEq(fp_nonmap.resolved.Length, 1, "face payload non-Map map argument still resolves")

; ERR / NOTFOUND / empty / whitespace
fg_err := Map()
fp_err := CatiaEdgeService._ParseInProcessFacePayload("ERR" . tab . "NO_BODY", fg_err)
AssertEq(fp_err.status, "ERR", "face payload ERR NO_BODY status")
AssertEq(fp_err.used_q, "", "face payload ERR NO_BODY used_q empty")
AssertEq(fp_err.resolved.Length, 0, "face payload ERR NO_BODY resolved empty")
AssertEq(fg_err.Count, 0, "face payload ERR NO_BODY map unchanged")

fp_err_bare := CatiaEdgeService._ParseInProcessFacePayload("ERR", fg_err)
AssertEq(fp_err_bare.status, "ERR", "face payload bare ERR status")

fp_notfound := CatiaEdgeService._ParseInProcessFacePayload("NOTFOUND", fg_err)
AssertEq(fp_notfound.status, "NOTFOUND", "face payload NOTFOUND status")
AssertEq(fp_notfound.resolved.Length, 0, "face payload NOTFOUND resolved empty")

fp_empty := CatiaEdgeService._ParseInProcessFacePayload("", fg_err)
AssertEq(fp_empty.status, "ERR", "face payload empty string status ERR")
AssertEq(fp_empty.used_q, "", "face payload empty string used_q empty")
AssertEq(fp_empty.resolved.Length, 0, "face payload empty string resolved empty")

fp_ws := CatiaEdgeService._ParseInProcessFacePayload("  " . tab . " ", fg_err)
AssertEq(fp_ws.status, "ERR", "face payload whitespace-only status ERR")
AssertEq(fp_ws.resolved.Length, 0, "face payload whitespace-only resolved empty")

; =============================================================================
; 5. CatiaEdgeService._EvalVbs (mock app only)
; =============================================================================

vbs_code := "Function CATMain(a)" . lf . "CATMain = a" . lf . "End Function"
vbs_args := ["arg1", "arg2"]

vbs_nonobj_str := CatiaEdgeService._EvalVbs("not-an-app", vbs_code, vbs_args)
AssertEq(vbs_nonobj_str, "", "EvalVbs non-object string app -> empty string")

vbs_nonobj_num := CatiaEdgeService._EvalVbs(0, vbs_code, vbs_args)
AssertEq(vbs_nonobj_num, "", "EvalVbs non-object numeric app -> empty string")

vbs_nonobj_empty := CatiaEdgeService._EvalVbs("", vbs_code, vbs_args)
AssertEq(vbs_nonobj_empty, "", "EvalVbs empty-string app -> empty string")

mock_throw := MockVbsApp("", true)
vbs_throw := CatiaEdgeService._EvalVbs(mock_throw, vbs_code, vbs_args)
AssertEq(vbs_throw, "", "EvalVbs Evaluate throws -> transparent empty fallback")
AssertEq(mock_throw.SystemService.calls, 1, "EvalVbs calls Evaluate once on throwing mock")
AssertEq(mock_throw.SystemService.last_vbs, vbs_code, "EvalVbs passes VBS source to Evaluate")
AssertEq(mock_throw.SystemService.last_sync, 1, "EvalVbs passes sync flag 1 to Evaluate")
AssertEq(mock_throw.SystemService.last_macro, "CATMain", "EvalVbs passes CATMain macro name to Evaluate")
AssertTrue(ObjPtr(mock_throw.SystemService.last_args) == ObjPtr(vbs_args), "EvalVbs passes args object through to Evaluate")

mock_obj := MockVbsApp({ Value: "OK" . tab . "1" })
vbs_obj := CatiaEdgeService._EvalVbs(mock_obj, vbs_code, vbs_args)
AssertEq(vbs_obj, "OK" . tab . "1", "EvalVbs object result returns String(res.Value)")
AssertEq(mock_obj.SystemService.calls, 1, "EvalVbs calls Evaluate once on object-result mock")

mock_str := MockVbsApp("OK")
vbs_str := CatiaEdgeService._EvalVbs(mock_str, vbs_code, vbs_args)
AssertEq(vbs_str, "OK", "EvalVbs plain string result returns it unchanged")

mock_empty := MockVbsApp("")
vbs_empty := CatiaEdgeService._EvalVbs(mock_empty, vbs_code, vbs_args)
AssertEq(vbs_empty, "", "EvalVbs empty string result returns empty string")

mock_val_empty := MockVbsApp({ Value: "" })
vbs_val_empty := CatiaEdgeService._EvalVbs(mock_val_empty, vbs_code, vbs_args)
AssertEq(vbs_val_empty, "", "EvalVbs object with empty Value returns empty string")

mock_missing_svc := {}
vbs_missing_svc := CatiaEdgeService._EvalVbs(mock_missing_svc, vbs_code, vbs_args)
AssertEq(vbs_missing_svc, "", "EvalVbs app without SystemService -> empty fallback")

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

_ArrContains(arr, val) {
    for idx, item_val in arr {
        if (String(item_val) == String(val))
            return true
    }
    return false
}

_Approx(a, b, tol := 1.0e-6) {
    return Abs(a - b) <= tol
}

class MockVbsSystemService {
    __New(result, should_throw := false) {
        this.result := result
        this.should_throw := should_throw
        this.calls := 0
        this.last_vbs := ""
        this.last_sync := ""
        this.last_macro := ""
        this.last_args := ""
    }
    Evaluate(vbs, sync_flag, macro_name, args) {
        this.calls += 1
        this.last_vbs := vbs
        this.last_sync := sync_flag
        this.last_macro := macro_name
        this.last_args := args
        if this.should_throw
            throw Error("mock Evaluate failure")
        return this.result
    }
}

class MockVbsApp {
    __New(result, should_throw := false) {
        this.SystemService := MockVbsSystemService(result, should_throw)
    }
}
