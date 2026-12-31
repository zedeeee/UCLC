#include <doctest.h>

#include "edge/edge_brep.hpp"
#include "edge/edge_cache.hpp"

#include <algorithm>
#include <atomic>
#include <cstddef>
#include <cstdint>
#include <string>
#include <string_view>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace {

using namespace uclc::edge;

bool VecContains(const std::vector<std::string>& v, std::string_view target) {
    return std::find(v.begin(), v.end(), target) != v.end();
}

std::size_t VecIndexOf(const std::vector<std::string>& v, std::string_view target) {
    const auto it = std::find(v.begin(), v.end(), target);
    return (it == v.end()) ? std::string_view::npos
                           : static_cast<std::size_t>(it - v.begin());
}

CachedScanEntry MakeDummyEntry(std::string inst_key, std::uint32_t pid, std::uint64_t ctime, int total_seen = 0) {
    CachedScanEntry e;
    e.inst_key = std::move(inst_key);
    e.pid = pid;
    e.ctime = ctime;
    e.total_seen = total_seen;
    return e;
}

} // namespace

TEST_CASE("edge_brep: FindMatchingParen handles balanced, nested, and invalid positions") {
    CHECK(FindMatchingParen("(abc)", 0) == 4);
    CHECK(FindMatchingParen("a(b(c(d)e)f)g", 1) == 11);
    CHECK(FindMatchingParen("a(b(c(d)e)f)g", 3) == 9);
    CHECK(FindMatchingParen("a(b(c(d)e)f)g", 5) == 7);
    CHECK(FindMatchingParen("(unclosed", 0) == std::string_view::npos);
    CHECK(FindMatchingParen("abc(def)", 0) == std::string_view::npos);
    CHECK(FindMatchingParen("", 0) == std::string_view::npos);
    CHECK(FindMatchingParen("()", 2) == std::string_view::npos);
}

TEST_CASE("edge_brep: ExtractFaceKey extracts balanced Brp core or strips whitespace fallback") {
    const std::string_view nested_face =
        "Face:(Brp:(EdgeFillet.1_ResultOUT; (Brp:(Pocket.1; 0:(Brp:(Profile.4;1))); Brp:(Solid.1;%2)));None:();Cf11:())";
    CHECK(ExtractFaceKey(nested_face) ==
          "Brp:(EdgeFillet.1_ResultOUT;(Brp:(Pocket.1;0:(Brp:(Profile.4;1)));Brp:(Solid.1;%2)))");

    CHECK(ExtractFaceKey("Face:(brp:(Pad.1; 2); None:())") == "brp:(Pad.1;2)");
    CHECK(ExtractFaceKey("Face:( NoBrpHere ; 123 )") == "Face:(NoBrpHere;123)");
    // Balanced Brp:(...) inside an unclosed Face:( still extracts Brp:(...) core
    CHECK(ExtractFaceKey("Face:(Brp:(Balanced; 1)") == "Brp:(Balanced;1)");
    // Truly unbalanced Brp:( falls back to whole fragment with whitespace stripped
    CHECK(ExtractFaceKey("Face:(Brp:(Unbalanced; 1") == "Face:(Brp:(Unbalanced;1");
}

TEST_CASE("edge_brep: ParseBRepDisplayName parses edge_kind, standalone Edge:(, and balanced Face:(") {
    const std::string_view dn_pad =
        "Selection_REdge:(Edge:(Face:(Brp:(Pocket.1;2);None:();Cf11:());"
        "Face:(Brp:(Pad.1;0:(Brp:(Sketch.1;2)));None:();Cf11:());"
        "None:(Limits1:();Limits2:());Cf11:());Pad.2_ResultOUT;Z0;G7600)";
    const BRepParseResult p_pad = ParseBRepDisplayName(dn_pad);
    CHECK(p_pad.edge_kind == "REdge");
    REQUIRE(p_pad.faces.size() == 2);
    REQUIRE(p_pad.face_keys.size() == 2);
    CHECK(p_pad.faces[0] == "Face:(Brp:(Pocket.1;2);None:();Cf11:())");
    CHECK(p_pad.faces[1] == "Face:(Brp:(Pad.1;0:(Brp:(Sketch.1;2)));None:();Cf11:())");
    CHECK(p_pad.face_keys[0] == "Brp:(Pocket.1;2)");
    CHECK(p_pad.face_keys[1] == "Brp:(Pad.1;0:(Brp:(Sketch.1;2)))");

    // Case-insensitive Selection_RSur with whitespace before ':'
    const BRepParseResult p_rsur = ParseBRepDisplayName(
        "selection_rsur :(Face:(Brp:(Pad.2;0);None:();Cf11:());Pad.2_ResultOUT;Z0;G7600)");
    CHECK(p_rsur.edge_kind == "RSur");
    CHECK(p_rsur.faces.empty());
    CHECK(p_rsur.face_keys.empty());

    // Shorthand REdge:( and RSur:( without Selection_ prefix
    const BRepParseResult p_short_edge = ParseBRepDisplayName(
        "REdge:(Edge:(Face:(Brp:(Pad.1;1);None:());None:()))");
    CHECK(p_short_edge.edge_kind == "REdge");
    REQUIRE(p_short_edge.face_keys.size() == 1);
    CHECK(p_short_edge.face_keys[0] == "Brp:(Pad.1;1)");

    const BRepParseResult p_short_sur = ParseBRepDisplayName("prefix/rsur:(Face:(Brp:(Pad.1;0)))");
    CHECK(p_short_sur.edge_kind == "RSur");

    // Must NOT match Selection_REdge:( as standalone Edge:(
    const BRepParseResult p_no_edge_token = ParseBRepDisplayName(
        "Selection_REdge:(Face:(Brp:(Pad.1;0);None:()))");
    CHECK(p_no_edge_token.edge_kind == "REdge");
    CHECK(p_no_edge_token.faces.empty());

    // Wireframe Selection_WireREdge must remain Other
    const BRepParseResult p_wire = ParseBRepDisplayName("Selection_WireREdge:(MonoDimFeatEdge;Sketch.1;1)");
    CHECK(p_wire.edge_kind == "Other");
    CHECK(p_wire.faces.empty());

    // Unclosed outer Edge:( still extracts balanced Face:(...) fragments
    const BRepParseResult p_unclosed = ParseBRepDisplayName(
        "Selection_REdge:(Edge:(Face:(Brp:(F1;1));Face:(Brp:(F2;2));None:()");
    CHECK(p_unclosed.edge_kind == "REdge");
    REQUIRE(p_unclosed.face_keys.size() == 2);
    CHECK(p_unclosed.face_keys[0] == "Brp:(F1;1)");
    CHECK(p_unclosed.face_keys[1] == "Brp:(F2;2)");
}

TEST_CASE("edge_brep: ExtractBRepFeatureCandidates matches all legacy test_edge_single_body_isolation cases") {
    // 1. Real CATIA V5 B27 solid edge (Pad.2 terminal)
    const std::string_view dn_pad =
        "Selection_REdge:(Edge:(Face:(Brp:(Pocket.1;2);None:();Cf11:());"
        "Face:(Brp:(Pad.1;0:(Brp:(Sketch.1;2)));None:();Cf11:());"
        "None:(Limits1:();Limits2:());Cf11:());Pad.2_ResultOUT;Z0;G7600)";
    const BRepFeatureCandidates r_pad = ExtractBRepFeatureCandidates(dn_pad);
    CHECK(r_pad.result_feat == "Pad.2");
    CHECK(r_pad.result_tag == "Pad.2_ResultOUT");
    REQUIRE(r_pad.brp_features.size() == 3);
    CHECK(VecContains(r_pad.brp_features, "Pocket.1"));
    CHECK(VecContains(r_pad.brp_features, "Pad.1"));
    CHECK(VecContains(r_pad.brp_features, "Sketch.1"));
    CHECK(VecIndexOf(r_pad.brp_features, "Pocket.1") < VecIndexOf(r_pad.brp_features, "Sketch.1"));
    CHECK(VecIndexOf(r_pad.brp_features, "Pad.1") < VecIndexOf(r_pad.brp_features, "Sketch.1"));
    CHECK(r_pad.brp_features[2] == "Sketch.1");

    // 2. Real CATIA V5 B27 boolean-assembled child body + fillet + chamfer
    const std::string_view dn_chamfer =
        "Selection_REdge:(Edge:(Face:(Brp:(Pocket.1;0:(Brp:(Profile.4;1)));None:();Cf11:());"
        "Face:(Brp:(EdgeFillet.1_ResultOUT;(Brp:(Pocket.1;0:(Brp:(Profile.4;1)));Brp:(Solid.1;%2)));None:();Cf11:());"
        "None:(Limits1:();Limits2:());Cf11:());Chamfer.1_ResultOUT;Z0;G7600)";
    const BRepFeatureCandidates r_chamfer = ExtractBRepFeatureCandidates(dn_chamfer);
    CHECK(r_chamfer.result_feat == "Chamfer.1");
    CHECK(r_chamfer.result_tag == "Chamfer.1_ResultOUT");
    CHECK(VecContains(r_chamfer.brp_features, "Pocket.1"));
    CHECK(VecContains(r_chamfer.brp_features, "EdgeFillet.1"));
    CHECK_FALSE(VecContains(r_chamfer.brp_features, "EdgeFillet.1_ResultOUT"));
    CHECK(VecContains(r_chamfer.brp_features, "Solid.1"));
    CHECK(VecContains(r_chamfer.brp_features, "Profile.4"));
    REQUIRE(r_chamfer.brp_features.size() == 4);
    CHECK(r_chamfer.brp_features[3] == "Profile.4");
    CHECK(VecIndexOf(r_chamfer.brp_features, "Solid.1") < VecIndexOf(r_chamfer.brp_features, "Profile.4"));

    // 3. Datum Solid.1 without _ResultOUT
    const std::string_view dn_datum =
        "Selection_REdge:(Edge:(Face:(Brp:(Solid.1;%2));None:();Cf11:());None:(Limits1:();Limits2:());Cf11:());Z0;G7600)";
    const BRepFeatureCandidates r_datum = ExtractBRepFeatureCandidates(dn_datum);
    CHECK(r_datum.result_feat.empty());
    CHECK(r_datum.result_tag.empty());
    CHECK(VecContains(r_datum.brp_features, "Solid.1"));

    // 4. Wireframe edge (MonoDimFeatEdge)
    const BRepFeatureCandidates r_wire = ExtractBRepFeatureCandidates("Selection_WireREdge:(MonoDimFeatEdge;Sketch.1;1)");
    CHECK(r_wire.result_feat.empty());
    CHECK(r_wire.brp_features.empty());

    // 5. RSur / Face-only display name tail
    const std::string_view dn_rsur =
        "Selection_RSur:(Face:(Brp:(Pad.2;0);None:();Cf11:());Pad.2_ResultOUT;Z0;G7600)";
    const BRepFeatureCandidates r_rsur = ExtractBRepFeatureCandidates(dn_rsur);
    CHECK(r_rsur.result_feat == "Pad.2");
    CHECK(r_rsur.result_tag == "Pad.2_ResultOUT");

    // 6. Dedup preserving first occurrence
    const std::string_view dn_dup =
        "Selection_REdge:(Edge:(Face:(Brp:(Pocket.1;2);None:();Cf11:());"
        "Face:(Brp:(Pocket.1;2);None:();Cf11:());None:(Limits1:();Limits2:());Cf11:());Pad.2_ResultOUT;Z0;G7600)";
    const BRepFeatureCandidates r_dup = ExtractBRepFeatureCandidates(dn_dup);
    REQUIRE(r_dup.brp_features.size() == 1);
    CHECK(r_dup.brp_features[0] == "Pocket.1");

    // 7. Word boundary on sketch-like names: LinearPattern.1 is non-sketch, Line.2 is sketch-like
    const std::string_view dn_wb =
        "Selection_REdge:(Edge:(Face:(Brp:(Line.2;1));Face:(Brp:(LinearPattern.1;2));"
        "Face:(Brp:(Axis.1;0));Face:(Brp:(Plane.3;0));Face:(Brp:(Point.5;0)));pad.9_resultout)";
    const BRepFeatureCandidates r_wb = ExtractBRepFeatureCandidates(dn_wb);
    CHECK(r_wb.result_feat == "pad.9");
    CHECK(r_wb.result_tag == "pad.9_ResultOUT");
    REQUIRE(r_wb.brp_features.size() == 5);
    CHECK(r_wb.brp_features[0] == "LinearPattern.1");

    // 8. Empty input
    const BRepFeatureCandidates r_empty = ExtractBRepFeatureCandidates("");
    CHECK(r_empty.result_feat.empty());
    CHECK(r_empty.result_tag.empty());
    CHECK(r_empty.brp_features.empty());
}

TEST_CASE("edge_brep: predicates, PopulateEdgeBRepFields, and BuildRawDisplayNameSignature") {
    // IsExcludedEdgeDisplayName
    CHECK(IsExcludedEdgeDisplayName("Selection_WireREdge:(MonoDimFeatEdge;Sketch.1;1)"));
    CHECK(IsExcludedEdgeDisplayName("selection_wireredge:(x)"));
    CHECK(IsExcludedEdgeDisplayName("Selection_REdge:(BorderREdge)"));
    CHECK(IsExcludedEdgeDisplayName("Selection_REdge:(borderredge;1)"));
    CHECK(IsExcludedEdgeDisplayName("Edge:(BEdge:42)"));
    CHECK(IsExcludedEdgeDisplayName("edge bedge:99"));
    CHECK_FALSE(IsExcludedEdgeDisplayName("Selection_REdge:(Edge:(Face:(Brp:(Pad.1;0))))"));

    // IsSolidEdgeType
    CHECK(IsSolidEdgeType("TriDimFeatEdge"));
    CHECK(IsSolidEdgeType("RectilinearTriDimFeatEdge"));
    CHECK(IsSolidEdgeType("CircleTriDimFeatEdge"));
    CHECK(IsSolidEdgeType("tridimfeatedge"));
    CHECK_FALSE(IsSolidEdgeType("MonoDimFeatEdge"));
    CHECK_FALSE(IsSolidEdgeType("BiDimFeatEdge"));
    CHECK_FALSE(IsSolidEdgeType(""));

    // IsBodyTypeName
    CHECK(IsBodyTypeName("Body"));
    CHECK(IsBodyTypeName("  body  "));
    CHECK(IsBodyTypeName("HybridBody"));
    CHECK(IsBodyTypeName("OrderedGeometricalSet"));
    CHECK(IsBodyTypeName("orderedgeometricalset"));
    CHECK_FALSE(IsBodyTypeName("Part"));
    CHECK_FALSE(IsBodyTypeName("PartBody"));
    CHECK_FALSE(IsBodyTypeName("Shapes"));
    CHECK_FALSE(IsBodyTypeName(""));

    // PopulateEdgeBRepFields fills empty result_tag and preserves existing non-empty result_tag
    EdgeRecord rec;
    rec.display_name =
        "Selection_REdge:(Edge:(Face:(Brp:(Pad.1;0);None:());Face:(Brp:(Pad.1;1);None:()));Pad.1_ResultOUT;Z0)";
    PopulateEdgeBRepFields(rec);
    CHECK(rec.edge_kind == "REdge");
    REQUIRE(rec.faces.size() == 2);
    REQUIRE(rec.face_keys.size() == 2);
    CHECK(rec.face_keys[0] == "Brp:(Pad.1;0)");
    CHECK(rec.face_keys[1] == "Brp:(Pad.1;1)");
    CHECK(rec.result_tag == "Pad.1_ResultOUT");

    EdgeRecord rec_keep;
    rec_keep.display_name = rec.display_name;
    rec_keep.result_tag = "Explicit_ResultOUT";
    PopulateEdgeBRepFields(rec_keep);
    CHECK(rec_keep.result_tag == "Explicit_ResultOUT");

    // BuildRawDisplayNameSignature: exact legacy format + case-sensitive ordinal sort
    CHECK(BuildRawDisplayNameSignature({}).empty());
    CHECK(BuildRawDisplayNameSignature({"EdgeA", ""}).empty());
    CHECK(BuildRawDisplayNameSignature({""}).empty());
    CHECK(BuildRawDisplayNameSignature({"EdgeOnly"}) == "n1:EdgeOnly");

    const std::string sig1 = BuildRawDisplayNameSignature({"edge_b", "Edge_A", "Edge_B"});
    const std::string sig2 = BuildRawDisplayNameSignature({"Edge_B", "edge_b", "Edge_A"});
    CHECK(sig1 == "n3:Edge_A|Edge_B|edge_b");
    CHECK(sig1 == sig2);
}

TEST_CASE("edge_brep: ResolveOwningSolidBody 4-tier isolation, boolean climb, and HybridBody exclusion") {
    const std::string dn_pad3 =
        "Selection_REdge:(Edge:(Face:(Brp:(Pad.1;0:(Brp:(Sketch.1;2)));None:();Cf11:());"
        "Face:(Brp:(Pad.1;0);None:();Cf11:());None:(Limits1:();Limits2:());Cf11:());Pad.3_ResultOUT;Z0;G7600)";

    // 4a. Tier 1: _ResultOUT resolves Body[2] ("几何体.2"), NOT MainBody ("PartBody")
    {
        std::vector<SolidBodyDescriptor> bodies = {
            SolidBodyDescriptor{"PartBody", 101, false, {"Pad.1"}, {}},
            SolidBodyDescriptor{"几何体.2", 102, false, {"Pad.3"}, {}}
        };
        OwnershipProbeInput in;
        in.display_name = dn_pad3;
        in.feature_to_body_name["Pad.3"] = "几何体.2";

        const OwningBodyInfo own = ResolveOwningSolidBody(bodies, in);
        CHECK(own.resolved);
        CHECK(own.name == "几何体.2");
        CHECK(own.body_token == 102);
        CHECK(own.result_tag == "Pad.3_ResultOUT");
        CHECK(own.match_tier == "result_out");

        // Also resolves purely via SolidBodyDescriptor::shape_names when feature_to_body_name is empty
        OwnershipProbeInput in_shapes;
        in_shapes.display_name = dn_pad3;
        const OwningBodyInfo own_shapes = ResolveOwningSolidBody(bodies, in_shapes);
        CHECK(own_shapes.resolved);
        CHECK(own_shapes.name == "几何体.2");
        CHECK(own_shapes.match_tier == "result_out");
    }

    // 4b. Tier 2: outer _ResultOUT unresolved, inner Brp feature resolves, preserving result_tag
    {
        std::vector<SolidBodyDescriptor> bodies = {
            SolidBodyDescriptor{"PartBody", 101, false, {}, {}},
            SolidBodyDescriptor{"几何体.2", 102, false, {"Pocket.7"}, {}}
        };
        OwnershipProbeInput in;
        in.display_name =
            "Selection_REdge:(Edge:(Face:(Brp:(Pocket.7;0);None:();Cf11:());"
            "Face:(Brp:(Pad.1;0);None:();Cf11:());None:(Limits1:();Limits2:());Cf11:());"
            "Pad.Unknown_ResultOUT;Z0;G7600)";
        in.feature_to_body_name["Pocket.7"] = "几何体.2";

        const OwningBodyInfo own = ResolveOwningSolidBody(bodies, in);
        CHECK(own.resolved);
        CHECK(own.name == "几何体.2");
        CHECK(own.body_token == 102);
        CHECK(own.match_tier == "brp_feature");
        CHECK(own.result_tag == "Pad.Unknown_ResultOUT");
    }

    // 4c. Tier 3: COM .Parent walk resolves by name or token
    {
        std::vector<SolidBodyDescriptor> bodies = {
            SolidBodyDescriptor{"PartBody", 101, false, {}, {}},
            SolidBodyDescriptor{"几何体.2", 102, false, {}, {}}
        };
        OwnershipProbeInput in;
        in.parent_chain_names = {"SelectedEdgeValue", "Shapes", "几何体.2", "Part1"};
        in.parent_chain_types = {"", "Shapes", "Body", "Part"};
        in.parent_chain_tokens = {1, 2, 102, 3};

        const OwningBodyInfo own = ResolveOwningSolidBody(bodies, in);
        CHECK(own.resolved);
        CHECK(own.name == "几何体.2");
        CHECK(own.body_token == 102);
        CHECK(own.match_tier == "com_parent");

        // Token-only match even if chain name is empty
        OwnershipProbeInput in_tok;
        in_tok.parent_chain_names = {"", ""};
        in_tok.parent_chain_types = {"", "Body"};
        in_tok.parent_chain_tokens = {11, 102};
        const OwningBodyInfo own_tok = ResolveOwningSolidBody(bodies, in_tok);
        CHECK(own_tok.resolved);
        CHECK(own_tok.name == "几何体.2");
        CHECK(own_tok.match_tier == "com_parent");
    }

    // 4d. Boolean child body (InBooleanOperation == true) climbs to top-level body
    {
        const std::string dn_chamfer =
            "Selection_REdge:(Edge:(Face:(Brp:(Pocket.1;0:(Brp:(Profile.4;1)));None:();Cf11:());"
            "Face:(Brp:(EdgeFillet.1_ResultOUT;(Brp:(Pocket.1;0:(Brp:(Profile.4;1)));Brp:(Solid.1;%2)));None:();Cf11:());"
            "None:(Limits1:();Limits2:());Cf11:());Chamfer.1_ResultOUT;Z0;G7600)";

        std::vector<SolidBodyDescriptor> bodies = {
            SolidBodyDescriptor{"PartBody", 201, false, {}, {}},
            SolidBodyDescriptor{"几何体.2", 202, true, {"Chamfer.1"}, {}}
        };
        OwnershipProbeInput in;
        in.display_name = dn_chamfer;
        in.feature_to_body_name["Chamfer.1"] = "几何体.2";
        in.boolean_child_to_parent_body["几何体.2"] = "PartBody";

        const OwningBodyInfo own = ResolveOwningSolidBody(bodies, in);
        CHECK(own.resolved);
        CHECK(own.name == "PartBody");
        CHECK(own.body_token == 201);
        CHECK(own.match_tier == "result_out");
        CHECK(own.result_tag == "Chamfer.1_ResultOUT");

        // Multi-hop climb through intermediate boolean feature node (Assemble.1)
        OwnershipProbeInput in_hop;
        in_hop.display_name = dn_chamfer;
        in_hop.feature_to_body_name["Chamfer.1"] = "几何体.2";
        in_hop.boolean_child_to_parent_body["几何体.2"] = "Assemble.1";
        in_hop.boolean_child_to_parent_body["Assemble.1"] = "PartBody";
        const OwningBodyInfo own_hop = ResolveOwningSolidBody(bodies, in_hop);
        CHECK(own_hop.resolved);
        CHECK(own_hop.name == "PartBody");
        CHECK(own_hop.body_token == 201);

        // Tier 3 parent chain climb through boolean child to top-level body
        OwnershipProbeInput in_pchain;
        in_pchain.parent_chain_names = {"Chamfer.1", "Shapes", "几何体.2", "Assemble.1", "PartBody"};
        in_pchain.parent_chain_types = {"Chamfer", "Shapes", "Body", "Assemble", "Body"};
        in_pchain.parent_chain_tokens = {301, 302, 202, 303, 201};
        const OwningBodyInfo own_pchain = ResolveOwningSolidBody(bodies, in_pchain);
        CHECK(own_pchain.resolved);
        CHECK(own_pchain.name == "PartBody");
        CHECK(own_pchain.body_token == 201);
        CHECK(own_pchain.match_tier == "com_parent");

        // Cycle protection in boolean_child_to_parent_body must terminate cleanly
        std::vector<SolidBodyDescriptor> cyclic_bodies = {
            SolidBodyDescriptor{"Body.A", 401, true, {"Pad.A"}, {}},
            SolidBodyDescriptor{"Body.B", 402, true, {}, {}}
        };
        OwnershipProbeInput in_cyc;
        in_cyc.display_name = "Selection_REdge:(Edge:(Face:(Brp:(Pad.A;0)));Pad.A_ResultOUT)";
        in_cyc.feature_to_body_name["Pad.A"] = "Body.A";
        in_cyc.boolean_child_to_parent_body["Body.A"] = "Body.B";
        in_cyc.boolean_child_to_parent_body["Body.B"] = "Body.A";
        const OwningBodyInfo own_cyc = ResolveOwningSolidBody(cyclic_bodies, in_cyc);
        CHECK(own_cyc.resolved);
        CHECK(own_cyc.match_tier == "result_out");
    }

    // 4e. Tier 4: Single-body part safely falls back to solid_bodies[0]
    {
        std::vector<SolidBodyDescriptor> bodies = {
            SolidBodyDescriptor{"PartBody", 501, false, {}, {}}
        };
        OwnershipProbeInput in;
        in.display_name = "Selection_REdge:(unparsable)";

        const OwningBodyInfo own = ResolveOwningSolidBody(bodies, in);
        CHECK(own.resolved);
        CHECK(own.name == "PartBody");
        CHECK(own.body_token == 501);
        CHECK(own.match_tier == "single_body_fallback");
        CHECK(own.result_tag.empty());
        // Single-body fallback preserves parsed result_tag when present
        OwnershipProbeInput in_tagged;
        in_tagged.display_name = "Selection_REdge:(Edge:(Face:(Brp:(Unknown.1;0)));Unknown.1_ResultOUT)";
        const OwningBodyInfo own_tagged = ResolveOwningSolidBody(bodies, in_tagged);
        CHECK(own_tagged.resolved);
        CHECK(own_tagged.name == "PartBody");
        CHECK(own_tagged.match_tier == "single_body_fallback");
        CHECK(own_tagged.result_tag == "Unknown.1_ResultOUT");
    }

    // 4f. Multi-body ambiguity MUST refuse fallback (never MainBody / InWorkObject)
    {
        std::vector<SolidBodyDescriptor> bodies = {
            SolidBodyDescriptor{"PartBody", 601, false, {}, {}},
            SolidBodyDescriptor{"几何体.2", 602, false, {}, {}}
        };
        OwnershipProbeInput in;
        in.display_name = "Selection_REdge:(unparsable)";

        const OwningBodyInfo own = ResolveOwningSolidBody(bodies, in);
        CHECK_FALSE(own.resolved);
        CHECK(own.name.empty());
        CHECK(own.match_tier.empty());
    }

    // 4g. NEVER returns a HybridBody (GSD) object or name
    {
        std::vector<SolidBodyDescriptor> bodies = {
            SolidBodyDescriptor{"PartBody", 701, false, {}, {"HybridBody.1"}},
            SolidBodyDescriptor{"几何体.2", 702, false, {}, {"OrderedGeometricalSet.1"}}
        };
        OwnershipProbeInput in;
        in.display_name =
            "Selection_REdge:(Edge:(Face:(Brp:(PadHy.1;0);None:();Cf11:());None:();Cf11:());PadHy.1_ResultOUT;Z0;G7600)";
        in.feature_to_body_name["PadHy.1"] = "HybridBody.1";
        in.parent_chain_names = {"PadHy.1", "Shapes", "HybridBody.1", "Part1"};
        in.parent_chain_types = {"GSDFeature", "Shapes", "HybridBody", "Part"};
        in.parent_chain_tokens = {901, 902, 903, 904};

        const OwningBodyInfo own = ResolveOwningSolidBody(bodies, in);
        CHECK_FALSE(own.resolved);
        CHECK(own.name != "HybridBody.1");
        CHECK(own.name.empty());

        // Even if a HybridBody node in parent_chain shares a solid body's name, type HybridBody is skipped
        OwnershipProbeInput in_collide;
        in_collide.parent_chain_names = {"GsdCurve.1", "PartBody", "Part1"};
        in_collide.parent_chain_types = {"GSDFeature", "HybridBody", "Part"};
        in_collide.parent_chain_tokens = {951, 952, 953};
        const OwningBodyInfo own_collide = ResolveOwningSolidBody(bodies, in_collide);
        CHECK_FALSE(own_collide.resolved);
    }

    // Empty solid_bodies list always unresolved
    {
        const OwningBodyInfo own = ResolveOwningSolidBody({}, OwnershipProbeInput{});
        CHECK_FALSE(own.resolved);
    }
}

TEST_CASE("edge_cache: instance keys, cache keys, capacity-16 half-eviction, and per-instance clear") {
    CHECK(EdgeCache::MakeInstanceKey(0, 111).empty());
    CHECK(EdgeCache::MakeInstanceKey(100, 0).empty());
    CHECK(EdgeCache::MakeInstanceKey(0, 0).empty());
    CHECK(EdgeCache::MakeInstanceKey(100, 111) == "100|111");

    const std::string k_a = EdgeCache::MakeCacheKey("100|111", "Part1.CATPart", "body", "PartBody", "S1|B1");
    const std::string k_b = EdgeCache::MakeCacheKey("200|222", "Part1.CATPart", "body", "PartBody", "S1|B1");
    CHECK(k_a != k_b);
    CHECK(k_a == "100|111|Part1.CATPart|body|PartBody|S1|B1");
    CHECK(EdgeCache::MakeCacheKey("", "Part1.CATPart", "body", "PartBody", "S1|B1").empty());

    EdgeCache cache;
    // Empty key ignored
    cache.Put("", MakeDummyEntry("100|111", 100, 111));
    CHECK(cache.Size() == 0);
    CHECK_FALSE(cache.Get("").has_value());

    // ClearForInstance isolation (port of test_edge_advisor_multi_instance.ahk)
    cache.Put("100|111", MakeDummyEntry("100|111", 100, 111, 5));
    cache.Put("200|222", MakeDummyEntry("200|222", 200, 222, 9));
    cache.RecordWorkingQuery("edge", "100|111", "'拓扑'.'边线',sel");
    cache.RecordWorkingQuery("face", "100|111", "'拓扑'.'面',sel");
    cache.RecordWorkingQuery("edge", "200|222", "'Topology'.'Edge',sel");

    const std::size_t removed = cache.ClearForInstance("100|111");
    CHECK(removed == 1);
    CHECK_FALSE(cache.Get("100|111").has_value());
    REQUIRE(cache.Get("200|222").has_value());
    CHECK(cache.Get("200|222")->total_seen == 9);
    CHECK(cache.Size() == 1);
    CHECK(cache.BuildScopedQueries("edge", "100|111")[0] == "Topology.Edge,sel");
    CHECK(cache.BuildScopedQueries("face", "100|111")[0] == "Topology.Face,sel");
    CHECK(cache.BuildScopedQueries("edge", "200|222")[0] == "'Topology'.'Edge',sel");

    // Capacity 16 + half-eviction on 17th unique insert
    cache.Clear();
    for (int i = 0; i < 16; ++i) {
        cache.Put("k" + std::to_string(i), MakeDummyEntry("100|111", 100, 111, i));
    }
    CHECK(cache.Size() == 16);

    // Updating an existing key at capacity 16 refreshes in-place without evicting
    cache.Put("k15", MakeDummyEntry("100|111", 100, 111, 150));
    CHECK(cache.Size() == 16);
    REQUIRE(cache.Get("k15").has_value());
    CHECK(cache.Get("k15")->total_seen == 150);

    // Inserting 17th unique key evicts oldest half (k0..k7), keeping k8..k15 + k16 => size 9
    cache.Put("k16", MakeDummyEntry("100|111", 100, 111, 16));
    CHECK(cache.Size() == 9);
    for (int i = 0; i < 8; ++i) {
        CHECK_FALSE(cache.Get("k" + std::to_string(i)).has_value());
    }
    for (int i = 8; i <= 16; ++i) {
        CHECK(cache.Get("k" + std::to_string(i)).has_value());
    }
}

TEST_CASE("edge_cache: EvictDead handles alive-set fast path, PID reuse ctime mismatch, and query pruning") {
    EdgeCache cache;

    const std::uint32_t alive_pid = 1001;
    const std::uint64_t alive_ct = 555000;
    const std::uint32_t dead_pid = 0xFFFFFFFEu;

    const std::string alive_ik = EdgeCache::MakeInstanceKey(alive_pid, alive_ct);
    const std::string wrong_ct_ik = EdgeCache::MakeInstanceKey(alive_pid, alive_ct + 1);
    const std::string dead_ik = EdgeCache::MakeInstanceKey(dead_pid, 123);

    cache.Put("alive_key", MakeDummyEntry(alive_ik, alive_pid, alive_ct, 1));
    cache.Put("wrong_ct_key", MakeDummyEntry(wrong_ct_ik, alive_pid, alive_ct + 1, 2));
    cache.Put("dead_pid_key", MakeDummyEntry(dead_ik, dead_pid, 123, 3));
    cache.RecordWorkingQuery("edge", alive_ik, "'拓扑'.'边线',sel");
    cache.RecordWorkingQuery("edge", wrong_ct_ik, "'拓扑'.'边线',sel");
    cache.RecordWorkingQuery("face", dead_ik, "'拓扑'.'面',sel");

    std::unordered_map<std::uint32_t, int> lookup_calls;
    auto lookup = [&](std::uint32_t pid) -> std::uint64_t {
        lookup_calls[pid] += 1;
        if (pid == alive_pid) {
            return alive_ct;
        }
        return 0;
    };

    // Fast path with alive_keys set
    const std::unordered_set<std::string> alive_set = {alive_ik};
    const std::size_t evicted = cache.EvictDead(&alive_set, lookup);
    CHECK(evicted == 2);
    CHECK(cache.Get("alive_key").has_value());
    CHECK_FALSE(cache.Get("wrong_ct_key").has_value());
    CHECK_FALSE(cache.Get("dead_pid_key").has_value());
    CHECK(cache.Size() == 1);
    // Working queries pruned for dead/wrong-ctime instances, preserved for alive instance
    CHECK(cache.BuildScopedQueries("edge", alive_ik)[0] == "'拓扑'.'边线',sel");
    CHECK(cache.BuildScopedQueries("edge", wrong_ct_ik)[0] == "Topology.Edge,sel");
    CHECK(cache.BuildScopedQueries("face", dead_ik)[0] == "Topology.Face,sel");

    // Path without alive_keys (nullptr): pure ctime probe + per-PID memoization
    cache.Clear();
    lookup_calls.clear();
    cache.Put("alive_1", MakeDummyEntry(alive_ik, alive_pid, alive_ct));
    cache.Put("alive_2", MakeDummyEntry(alive_ik, alive_pid, alive_ct));
    cache.Put("reused_pid", MakeDummyEntry(wrong_ct_ik, alive_pid, alive_ct + 1));
    cache.Put("dead_pid", MakeDummyEntry(dead_ik, dead_pid, 123));
    cache.RecordWorkingQuery("edge", alive_ik, "'拓扑'.'边线',sel");
    cache.RecordWorkingQuery("edge", wrong_ct_ik, "'拓扑'.'边线',sel");
    cache.RecordWorkingQuery("face", "8888|999", "'拓扑'.'面',sel"); // orphaned dead query

    const std::size_t evicted2 = cache.EvictDead(nullptr, lookup);
    CHECK(evicted2 == 2);
    CHECK(cache.Size() == 2);
    CHECK(cache.Get("alive_1").has_value());
    CHECK(cache.Get("alive_2").has_value());
    CHECK_FALSE(cache.Get("reused_pid").has_value());
    CHECK_FALSE(cache.Get("dead_pid").has_value());
    CHECK(lookup_calls[alive_pid] == 1); // memoized across 3 entries sharing alive_pid
    CHECK(cache.BuildScopedQueries("edge", alive_ik)[0] == "'拓扑'.'边线',sel");
    CHECK(cache.BuildScopedQueries("edge", wrong_ct_ik)[0] == "Topology.Edge,sel");
    CHECK(cache.BuildScopedQueries("face", "8888|999")[0] == "Topology.Face,sel");
}

TEST_CASE("edge_cache: BuildScopedQueries enforces strict ,sel only and per-instance prioritization") {
    EdgeCache cache;

    const auto eq = cache.BuildScopedQueries("edge", "inst_test_q");
    REQUIRE(eq.size() == 4);
    CHECK(eq[0] == "Topology.Edge,sel");
    CHECK(eq[1] == "CATSearch.Topology.Edge,sel");
    CHECK(eq[2] == "'Topology'.'Edge',sel");
    CHECK(eq[3] == "'拓扑'.'边线',sel");
    // Verify exact UTF-8 byte sequence for "'拓扑'.'边线',sel"
    CHECK(eq[3] == "'\xE6\x8B\x93\xE6\x89\x91'.'\xE8\xBE\xB9\xE7\xBA\xBF',sel");
    for (const std::string& q : eq) {
        REQUIRE(q.size() >= 4);
        CHECK(q.substr(q.size() - 4) == ",sel");
        CHECK(q.find(",in") == std::string::npos);
        CHECK(q.find(",all") == std::string::npos);
    }

    cache.RecordWorkingQuery("edge", "inst_test_q", "'拓扑'.'边线',sel");
    const auto eq_cached = cache.BuildScopedQueries("edge", "inst_test_q");
    REQUIRE(eq_cached.size() == 4);
    CHECK(eq_cached[0] == "'拓扑'.'边线',sel");
    CHECK(eq_cached[1] == "Topology.Edge,sel");

    const auto eq_other = cache.BuildScopedQueries("edge", "inst_other_q");
    CHECK(eq_other[0] == "Topology.Edge,sel");

    const auto fq = cache.BuildScopedQueries("face", "inst_test_f");
    REQUIRE(fq.size() == 4);
    CHECK(fq[0] == "Topology.Face,sel");
    CHECK(fq[1] == "CATSearch.Topology.Face,sel");
    CHECK(fq[2] == "'Topology'.'Face',sel");
    CHECK(fq[3] == "'拓扑'.'面',sel");
    CHECK(fq[3] == "'\xE6\x8B\x93\xE6\x89\x91'.'\xE9\x9D\xA2',sel");
    for (const std::string& q : fq) {
        REQUIRE(q.size() >= 4);
        CHECK(q.substr(q.size() - 4) == ",sel");
        CHECK(q.find(",in") == std::string::npos);
        CHECK(q.find(",all") == std::string::npos);
    }

    cache.RecordWorkingQuery("FACE", "inst_test_f", "'拓扑'.'面',sel");
    const auto fq_cached = cache.BuildScopedQueries("face", "inst_test_f");
    REQUIRE(fq_cached.size() == 4);
    CHECK(fq_cached[0] == "'拓扑'.'面',sel");

    // Unsafe non-,sel / ,in / ,all queries MUST be rejected by RecordWorkingQuery
    cache.RecordWorkingQuery("edge", "inst_unsafe", "Topology.Edge,in");
    cache.RecordWorkingQuery("edge", "inst_unsafe", "Topology.Edge,all");
    cache.RecordWorkingQuery("edge", "inst_unsafe", "Topology.Edge,in,sel");
    cache.RecordWorkingQuery("edge", "inst_unsafe", "Topology.Edge");
    CHECK(cache.BuildScopedQueries("edge", "inst_unsafe")[0] == "Topology.Edge,sel");

    cache.Clear();
    CHECK(cache.BuildScopedQueries("edge", "inst_test_q")[0] == "Topology.Edge,sel");
    CHECK(cache.BuildScopedQueries("face", "inst_test_f")[0] == "Topology.Face,sel");
}

TEST_CASE("edge_cache: concurrent access remains thread-safe") {
    EdgeCache cache;
    std::atomic<bool> stop{false};
    std::atomic<bool> reader_ok{true};
    std::atomic<int> reader_iters{0};

    std::thread writer([&] {
        for (int i = 0; i < 200; ++i) {
            const std::string ik = EdgeCache::MakeInstanceKey(static_cast<std::uint32_t>(100 + (i % 4)), 999);
            const std::string key = EdgeCache::MakeCacheKey(ik, "Doc.CATPart", "body", "PartBody", std::to_string(i));
            cache.Put(key, MakeDummyEntry(ik, static_cast<std::uint32_t>(100 + (i % 4)), 999, i));
            cache.RecordWorkingQuery("edge", ik, "'拓扑'.'边线',sel");
        }
        stop.store(true);
    });

    std::thread reader([&] {
        while (!stop.load()) {
            const std::size_t sz = cache.Size();
            const auto qs = cache.BuildScopedQueries("edge", "100|999");
            if (sz > EdgeCache::kCapacity || qs.size() != 4) {
                reader_ok.store(false);
            }
            (void)cache.Get("100|999|Doc.CATPart|body|PartBody|0");
            reader_iters.fetch_add(1);
        }
    });

    writer.join();
    reader.join();
    CHECK(reader_ok.load());
    CHECK(cache.Size() <= EdgeCache::kCapacity);
}
