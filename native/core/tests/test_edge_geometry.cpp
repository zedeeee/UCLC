#include <doctest.h>

#include <algorithm>
#include <cmath>
#include <string>
#include <vector>

#include "edge/edge_geometry.hpp"

namespace {

using namespace uclc::edge;

FaceGeom MakePlane(const Vec3& normal) {
    FaceGeom g;
    g.kind = "plane";
    g.normal = normal;
    g.has_normal = true;
    return g;
}

FaceGeom MakeCylinder(const Vec3& origin, const Vec3& axis) {
    FaceGeom g;
    g.kind = "cylinder";
    g.origin = origin;
    g.axis = axis;
    g.has_origin = true;
    g.has_axis = true;
    return g;
}

FaceGeom MakeSphere(const Vec3& center) {
    FaceGeom g;
    g.kind = "sphere";
    g.center = center;
    g.has_center = true;
    return g;
}

FaceGeom MakeCone(const Vec3& origin, const Vec3& axis, std::optional<double> half_angle_deg) {
    FaceGeom g;
    g.kind = "cone";
    g.origin = origin;
    g.axis = axis;
    g.has_origin = true;
    g.has_axis = true;
    g.half_angle_deg = half_angle_deg;
    return g;
}

EdgeRecord MakeLineEdge(
    int index,
    const Vec3& dir,
    double len,
    const Vec3& start,
    const Vec3& mid,
    const Vec3& end,
    std::vector<std::string> face_keys,
    std::string display_name = "",
    bool points_ok = true) {
    EdgeRecord e;
    e.index = index;
    e.display_name = std::move(display_name);
    e.face_keys = std::move(face_keys);
    e.is_line = true;
    e.points_ok = points_ok;
    e.len = len;
    e.dir = dir;
    e.start = start;
    e.mid = mid;
    e.end = end;
    e.has_dir = true;
    e.has_start = true;
    e.has_mid = true;
    e.has_end = true;
    return e;
}

EdgeRecord MakeLineSeg(
    int index,
    double len,
    const Vec3& start,
    const Vec3& end,
    std::vector<std::string> face_keys,
    bool points_ok = true,
    std::string display_name = "") {
    EdgeRecord e;
    e.index = index;
    e.display_name = std::move(display_name);
    e.face_keys = std::move(face_keys);
    e.is_line = true;
    e.points_ok = points_ok;
    e.len = len;
    e.start = start;
    e.end = end;
    e.has_start = true;
    e.has_end = true;
    return e;
}

EdgeRecord MakeCircleEdge(
    int index,
    std::string display_name,
    double radius,
    double len,
    const Vec3& axis,
    const Vec3& center) {
    EdgeRecord e;
    e.index = index;
    e.display_name = std::move(display_name);
    e.is_circle = true;
    e.radius = radius;
    e.len = len;
    e.axis = axis;
    e.center = center;
    e.has_axis = true;
    e.has_center = true;
    return e;
}

FaceGeomMap MakeDefaultFaceMap() {
    FaceGeomMap fmap;
    fmap["f_z"] = MakePlane({0.0, 0.0, 1.0});
    fmap["f_neg_z"] = MakePlane({0.0, 0.0, -1.0});
    fmap["f_x"] = MakePlane({1.0, 0.0, 0.0});
    // 120 deg from +Z -> 60 deg dihedral
    fmap["f_tilt60"] = MakePlane({0.8660254, 0.0, -0.5});
    fmap["f_cone_ok"] = MakeCone({0.0, 0.0, 0.0}, {0.0, 0.0, 1.0}, 30.0);
    fmap["f_cone_no_angle"] = MakeCone({0.0, 0.0, 0.0}, {0.0, 0.0, 1.0}, std::nullopt);
    return fmap;
}

std::vector<int> SortedCopy(std::vector<int> v) {
    std::sort(v.begin(), v.end());
    return v;
}

bool ContainsInt(const std::vector<int>& v, int target) {
    return std::find(v.begin(), v.end(), target) != v.end();
}

} // namespace

// =========================================================================
// Vector math, PointToLineDist, AngleDegBetweenDirs, OutwardInteriorAngleDeg
// =========================================================================

TEST_CASE("edge_geometry: vector math and angle helpers") {
    const Vec3 a{1.0, 2.0, 3.0};
    const Vec3 b{4.0, -1.0, 2.0};

    const Vec3 sum = VecAdd(a, b);
    CHECK(sum.x == doctest::Approx(5.0));
    CHECK(sum.y == doctest::Approx(1.0));
    CHECK(sum.z == doctest::Approx(5.0));

    const Vec3 diff = VecSub(a, b);
    CHECK(diff.x == doctest::Approx(-3.0));
    CHECK(diff.y == doctest::Approx(3.0));
    CHECK(diff.z == doctest::Approx(1.0));

    const Vec3 scaled = VecScale(a, 2.5);
    CHECK(scaled.x == doctest::Approx(2.5));
    CHECK(scaled.y == doctest::Approx(5.0));
    CHECK(scaled.z == doctest::Approx(7.5));

    CHECK(VecDot(a, b) == doctest::Approx(8.0));

    const Vec3 cross = VecCross({1.0, 0.0, 0.0}, {0.0, 1.0, 0.0});
    CHECK(cross.x == doctest::Approx(0.0));
    CHECK(cross.y == doctest::Approx(0.0));
    CHECK(cross.z == doctest::Approx(1.0));

    CHECK(VecLen({3.0, 4.0, 0.0}) == doctest::Approx(5.0));
    CHECK(Dist({1.0, 2.0, 3.0}, {4.0, 6.0, 3.0}) == doctest::Approx(5.0));
    CHECK(DistSq({1.0, 2.0, 3.0}, {4.0, 6.0, 3.0}) == doctest::Approx(25.0));

    const Vec3 n = VecNormalize({0.0, 3.0, 4.0});
    CHECK(n.x == doctest::Approx(0.0));
    CHECK(n.y == doctest::Approx(0.6));
    CHECK(n.z == doctest::Approx(0.8));

    const Vec3 z = VecNormalize({0.0, 0.0, 0.0});
    CHECK(z.x == doctest::Approx(0.0));
    CHECK(z.y == doctest::Approx(0.0));
    CHECK(z.z == doctest::Approx(0.0));

    CHECK(Clamp(-5.0, 0.0, 10.0) == doctest::Approx(0.0));
    CHECK(Clamp(15.0, 0.0, 10.0) == doctest::Approx(10.0));
    CHECK(Clamp(3.5, 0.0, 10.0) == doctest::Approx(3.5));

    // PointToLineDist (ported + degenerate)
    CHECK(PointToLineDist({10.0, 20.0, 15.0}, {10.0, 20.0, 0.0}, {0.0, 0.0, 1.0}) ==
          doctest::Approx(0.0).epsilon(1e-9));
    CHECK(PointToLineDist({13.0, 24.0, 5.0}, {10.0, 20.0, 0.0}, {0.0, 0.0, 1.0}) ==
          doctest::Approx(5.0).epsilon(1e-9));
    CHECK(PointToLineDist({1.0, 2.0, 3.0}, {0.0, 0.0, 0.0}, {0.0, 0.0, 0.0}) ==
          doctest::Approx(1.0e18));

    // AngleDegBetweenDirs & OutwardInteriorAngleDeg
    CHECK(AngleDegBetweenDirs({1.0, 0.0, 0.0}, {-1.0, 0.0, 0.0}, true) ==
          doctest::Approx(0.0).epsilon(1e-9));
    CHECK(AngleDegBetweenDirs({1.0, 0.0, 0.0}, {-1.0, 0.0, 0.0}, false) ==
          doctest::Approx(180.0).epsilon(1e-9));
    CHECK(AngleDegBetweenDirs({1.0, 0.0, 0.0}, {0.0, 0.0, 0.0}, true) ==
          doctest::Approx(180.0));

    CHECK(OutwardInteriorAngleDeg({1.0, 0.0, 0.0}, {-1.0, 0.0, 0.0}) ==
          doctest::Approx(180.0).epsilon(1e-9));
    CHECK(OutwardInteriorAngleDeg({1.0, 0.0, 0.0}, {0.0, 1.0, 0.0}) ==
          doctest::Approx(90.0).epsilon(1e-9));
    CHECK(OutwardInteriorAngleDeg({1.0, 0.0, 0.0}, {1.0, 0.0, 0.0}) ==
          doctest::Approx(0.0).epsilon(1e-9));
    CHECK(OutwardInteriorAngleDeg({1.0, 0.0, 0.0}, {-0.5, 0.8660254037844386, 0.0}) ==
          doctest::Approx(120.0).epsilon(1e-6));
    CHECK(OutwardInteriorAngleDeg({0.0, 0.0, 0.0}, {1.0, 0.0, 0.0}) ==
          doctest::Approx(180.0));
}

// =========================================================================
// EvalSurfaceNormal (all 4 kinds + edge cases)
// =========================================================================

TEST_CASE("edge_geometry: EvalSurfaceNormal all 4 kinds and degenerate guards") {
    SUBCASE("plane") {
        FaceGeom p = MakePlane({0.0, 0.0, 3.0});
        p.kind = "  Plane ";
        const auto n = EvalSurfaceNormal(p, {12.0, -5.0, 99.0});
        REQUIRE(n.has_value());
        CHECK(n->x == doctest::Approx(0.0));
        CHECK(n->y == doctest::Approx(0.0));
        CHECK(n->z == doctest::Approx(1.0));

        FaceGeom missing_n;
        missing_n.kind = "plane";
        CHECK_FALSE(EvalSurfaceNormal(missing_n, {0.0, 0.0, 0.0}).has_value());

        FaceGeom zero_n = MakePlane({0.0, 0.0, 0.0});
        CHECK_FALSE(EvalSurfaceNormal(zero_n, {0.0, 0.0, 0.0}).has_value());
    }

    SUBCASE("cylinder") {
        const FaceGeom cyl = MakeCylinder({0.0, 0.0, 0.0}, {0.0, 0.0, 2.0});
        const auto n = EvalSurfaceNormal(cyl, {5.0, 0.0, 12.0});
        REQUIRE(n.has_value());
        CHECK(n->x == doctest::Approx(1.0));
        CHECK(n->y == doctest::Approx(0.0));
        CHECK(n->z == doctest::Approx(0.0));

        // Point directly on axis -> degenerate radial
        CHECK_FALSE(EvalSurfaceNormal(cyl, {0.0, 0.0, 12.0}).has_value());

        FaceGeom no_origin;
        no_origin.kind = "cylinder";
        no_origin.axis = {0.0, 0.0, 1.0};
        no_origin.has_axis = true;
        CHECK_FALSE(EvalSurfaceNormal(no_origin, {5.0, 0.0, 0.0}).has_value());
    }

    SUBCASE("sphere") {
        const FaceGeom sph = MakeSphere({1.0, 2.0, 3.0});
        const auto n = EvalSurfaceNormal(sph, {1.0, 5.0, 7.0});
        REQUIRE(n.has_value());
        CHECK(n->x == doctest::Approx(0.0));
        CHECK(n->y == doctest::Approx(0.6));
        CHECK(n->z == doctest::Approx(0.8));

        // Point at sphere center -> degenerate
        CHECK_FALSE(EvalSurfaceNormal(sph, {1.0, 2.0, 3.0}).has_value());

        FaceGeom no_center;
        no_center.kind = "sphere";
        CHECK_FALSE(EvalSurfaceNormal(no_center, {1.0, 2.0, 3.0}).has_value());
    }

    SUBCASE("cone") {
        const FaceGeom cone = MakeCone({0.0, 0.0, 0.0}, {0.0, 0.0, 1.0}, 30.0);
        const auto n = EvalSurfaceNormal(cone, {10.0, 0.0, 5.0});
        REQUIRE(n.has_value());
        // u = (1,0,0), a = (0,0,1), h = 30 deg -> n = (cos 30, 0, -sin 30)
        CHECK(n->x == doctest::Approx(std::cos(30.0 * kDegToRad)));
        CHECK(n->y == doctest::Approx(0.0));
        CHECK(n->z == doctest::Approx(-std::sin(30.0 * kDegToRad)));

        // Missing half_angle_deg
        const FaceGeom cone_no_angle = MakeCone({0.0, 0.0, 0.0}, {0.0, 0.0, 1.0}, std::nullopt);
        CHECK_FALSE(EvalSurfaceNormal(cone_no_angle, {10.0, 0.0, 5.0}).has_value());

        // Point on cone axis -> degenerate radial
        CHECK_FALSE(EvalSurfaceNormal(cone, {0.0, 0.0, 5.0}).has_value());
    }

    SUBCASE("unknown kind") {
        FaceGeom g;
        g.kind = "torus";
        CHECK_FALSE(EvalSurfaceNormal(g, {1.0, 0.0, 0.0}).has_value());
    }
}

// =========================================================================
// Section 1: ClassifySharpness (6 AHK assertions + B-Rep display_name fallback)
// =========================================================================

TEST_CASE("edge_geometry: ClassifySharpness plane normals, cone half_angle_deg, and B-Rep fallback") {
    const FaceGeomMap fmap = MakeDefaultFaceMap();

    const EdgeRecord e_sharp =
        MakeLineEdge(1, {0.0, 1.0, 0.0}, 10.0, {0, 0, 0}, {0, 5, 0}, {0, 10, 0}, {"f_z", "f_x"});
    const EdgeRecord e_smooth_same =
        MakeLineEdge(2, {0.0, 1.0, 0.0}, 10.0, {1, 0, 0}, {1, 5, 0}, {1, 10, 0}, {"f_z", "f_z"});
    const EdgeRecord e_smooth_opp =
        MakeLineEdge(3, {0.0, 1.0, 0.0}, 10.0, {2, 0, 0}, {2, 5, 0}, {2, 10, 0}, {"f_z", "f_neg_z"});
    const EdgeRecord e_obtuse_60 =
        MakeLineEdge(4, {0.0, 1.0, 0.0}, 10.0, {3, 0, 0}, {3, 5, 0}, {3, 10, 0}, {"f_z", "f_tilt60"});
    const EdgeRecord e_cone_ok =
        MakeLineEdge(5, {0.0, 1.0, 0.0}, 10.0, {10, 0, 0}, {10, 5, 0}, {10, 10, 0}, {"f_z", "f_cone_ok"});
    const EdgeRecord e_cone_unk =
        MakeLineEdge(6, {0.0, 1.0, 0.0}, 10.0, {10, 0, 0}, {10, 5, 0}, {10, 10, 0}, {"f_z", "f_cone_no_angle"});

    CHECK(ClassifySharpness(e_sharp, fmap, 5.0) == Sharpness::Sharp);
    CHECK(ClassifySharpness(e_smooth_same, fmap, 5.0) == Sharpness::Smooth);
    CHECK(ClassifySharpness(e_smooth_opp, fmap, 5.0) == Sharpness::Smooth);
    CHECK(ClassifySharpness(e_obtuse_60, fmap, 5.0) == Sharpness::Sharp);
    CHECK(ClassifySharpness(e_cone_ok, fmap, 5.0) == Sharpness::Sharp);
    CHECK(ClassifySharpness(e_cone_unk, fmap, 5.0) == Sharpness::Unknown);

    // Fallback: face_keys empty, parsed from CATIA B-Rep display_name (Edge:( -> Face:( -> Brp:()
    FaceGeomMap brep_fmap;
    brep_fmap["Brp:(Pad.1;2)"] = MakePlane({0.0, 0.0, 1.0});
    brep_fmap["Brp:(Pad.1;0:(Brp:(Sketch.1;4)))"] = MakePlane({1.0, 0.0, 0.0});
    EdgeRecord e_dn_only = e_sharp;
    e_dn_only.face_keys.clear();
    e_dn_only.display_name =
        "Selection_REdge:(Edge:(Face:(Brp:(Pad.1; 2);None:();Cf11:());"
        "Face:(Brp:(Pad.1;0:(Brp:(Sketch.1;4)));None:();Cf11:());"
        "None:(Limits1:();Limits2:());Cf11:());Pad.1_ResultOUT;Z0;G4266)";
    CHECK(ClassifySharpness(e_dn_only, brep_fmap, 5.0) == Sharpness::Sharp);

    // Point fallback: no mid -> start -> end -> unknown
    EdgeRecord e_no_mid = e_sharp;
    e_no_mid.has_mid = false;
    CHECK(ClassifySharpness(e_no_mid, fmap, 5.0) == Sharpness::Sharp);
    e_no_mid.has_start = false;
    CHECK(ClassifySharpness(e_no_mid, fmap, 5.0) == Sharpness::Sharp);
    e_no_mid.has_end = false;
    CHECK(ClassifySharpness(e_no_mid, fmap, 5.0) == Sharpness::Unknown);
}

// =========================================================================
// EstimateEndTangents (line, curve, midpoint fallback, degenerate)
// =========================================================================

TEST_CASE("edge_geometry: EstimateEndTangents line, curve, and degenerate cases") {
    SUBCASE("straight line") {
        const EdgeRecord line =
            MakeLineSeg(1, 10.0, {0.0, 0.0, 0.0}, {10.0, 0.0, 0.0}, {"f_z", "f_x"});
        const EndTangents t = EstimateEndTangents(line);
        CHECK(t.start_out.x == doctest::Approx(1.0));
        CHECK(t.start_out.y == doctest::Approx(0.0));
        CHECK(t.start_out.z == doctest::Approx(0.0));
        CHECK(t.end_out.x == doctest::Approx(-1.0));
        CHECK(t.end_out.y == doctest::Approx(0.0));
        CHECK(t.end_out.z == doctest::Approx(0.0));
    }

    SUBCASE("curve 3-point quadratic Lagrange") {
        // Semicircle from (1,0,0) through (0,1,0) to (-1,0,0):
        // start_out = normalize((-2, 4, 0)), end_out = normalize((2, 4, 0))
        EdgeRecord arc;
        arc.is_line = false;
        arc.is_circle = true;
        arc.start = {1.0, 0.0, 0.0};
        arc.mid = {0.0, 1.0, 0.0};
        arc.end = {-1.0, 0.0, 0.0};
        arc.has_start = true;
        arc.has_mid = true;
        arc.has_end = true;

        const EndTangents t = EstimateEndTangents(arc);
        const double inv_len = 1.0 / std::sqrt(20.0);
        CHECK(t.start_out.x == doctest::Approx(-2.0 * inv_len));
        CHECK(t.start_out.y == doctest::Approx(4.0 * inv_len));
        CHECK(t.start_out.z == doctest::Approx(0.0));
        CHECK(t.end_out.x == doctest::Approx(2.0 * inv_len));
        CHECK(t.end_out.y == doctest::Approx(4.0 * inv_len));
        CHECK(t.end_out.z == doctest::Approx(0.0));
    }

    SUBCASE("curve degenerate Lagrange falls back to mid-start / mid-end") {
        // Choose p0=(0,0,0), p1=(1,0,0), p2=(4,0,0) -> -3*p0 + 4*p1 - p2 = (0,0,0)
        // Fallback start_out = normalize(p1 - p0) = (1,0,0)
        EdgeRecord deg;
        deg.is_line = false;
        deg.start = {0.0, 0.0, 0.0};
        deg.mid = {1.0, 0.0, 0.0};
        deg.end = {4.0, 0.0, 0.0};
        deg.has_start = true;
        deg.has_mid = true;
        deg.has_end = true;

        const EndTangents t = EstimateEndTangents(deg);
        CHECK(t.start_out.x == doctest::Approx(1.0));
        CHECK(t.start_out.y == doctest::Approx(0.0));
        CHECK(t.end_out.x == doctest::Approx(-1.0));
    }

    SUBCASE("missing endpoints return zero tangents") {
        EdgeRecord empty;
        const EndTangents t = EstimateEndTangents(empty);
        CHECK(VecLen(t.start_out) == doctest::Approx(0.0));
        CHECK(VecLen(t.end_out) == doctest::Approx(0.0));
    }
}

// =========================================================================
// BuildFaceGraphBfsIndices
// =========================================================================

TEST_CASE("edge_geometry: BuildFaceGraphBfsIndices hops, caps, and display_name fallback") {
    // Chain of faces: e1(f1,f2) - e2(f2,f3) - e3(f3,f4) - e4(f4,f5), plus disconnected e5(f9)
    std::vector<EdgeRecord> edges(5);
    edges[0].face_keys = {"f1", "f2"};
    edges[1].face_keys = {"f2", "f3"};
    edges[2].face_keys = {"f3", "f4"};
    edges[3].face_keys = {"f4", "f5"};
    edges[4].face_keys = {"f9"};

    const BfsResult invalid = BuildFaceGraphBfsIndices(edges, 0);
    CHECK(invalid.indices.empty());
    CHECK_FALSE(invalid.reached_cap);
    CHECK(invalid.hops_used == 0);

    const BfsResult hop0 = BuildFaceGraphBfsIndices(edges, 1, 0, 320);
    CHECK(hop0.indices == std::vector<int>{1});
    CHECK_FALSE(hop0.reached_cap);
    CHECK(hop0.hops_used == 0);

    const BfsResult hop1 = BuildFaceGraphBfsIndices(edges, 1, 1, 320);
    CHECK(hop1.indices == std::vector<int>{1, 2});
    CHECK_FALSE(hop1.reached_cap);
    CHECK(hop1.hops_used == 1);

    const BfsResult full = BuildFaceGraphBfsIndices(edges, 1, 10, 320);
    CHECK(full.indices == std::vector<int>{1, 2, 3, 4});
    CHECK_FALSE(full.reached_cap);
    CHECK_FALSE(ContainsInt(full.indices, 5));

    const BfsResult capped = BuildFaceGraphBfsIndices(edges, 1, 10, 3);
    CHECK(capped.indices == std::vector<int>{1, 2, 3});
    CHECK(capped.reached_cap);

    // B-Rep display_name fallback when face_keys is empty
    std::vector<EdgeRecord> dn_edges(3);
    dn_edges[0].display_name =
        "Selection_REdge:(Edge:(Face:(Brp:(Pad.1;1));Face:(Brp:(Pad.1;2))))";
    dn_edges[1].display_name =
        "Selection_REdge:(Edge:(Face:(Brp:(Pad.1;2));Face:(Brp:(Pad.1;3))))";
    dn_edges[2].display_name =
        "Selection_REdge:(Edge:(Face:(Brp:(Pad.1;9))))";
    const BfsResult dn_bfs = BuildFaceGraphBfsIndices(dn_edges, 1, 5, 320);
    CHECK(dn_bfs.indices == std::vector<int>{1, 2});
}

// =========================================================================
// BuildVertexClusters and FindFaceLoopEdges
// =========================================================================

TEST_CASE("edge_geometry: BuildVertexClusters and FindFaceLoopEdges") {
    // Outer square loop (indices 10..13) + inner hole square loop (indices 20..23) + invalid edge
    std::vector<EdgeRecord> face_edges = {
        MakeLineSeg(10, 10.0, {0, 0, 0}, {10, 0, 0}, {"f"}),
        MakeLineSeg(11, 10.0, {10, 0, 0}, {10, 10, 0}, {"f"}),
        MakeLineSeg(12, 10.0, {10, 10, 0}, {0, 10, 0}, {"f"}),
        MakeLineSeg(13, 10.0, {0, 10, 0}, {0, 0, 0}, {"f"}),
        MakeLineSeg(20, 2.0, {4, 4, 0}, {6, 4, 0}, {"f"}),
        MakeLineSeg(21, 2.0, {6, 4, 0}, {6, 6, 0}, {"f"}),
        MakeLineSeg(22, 2.0, {6, 6, 0}, {4, 6, 0}, {"f"}),
        MakeLineSeg(23, 2.0, {4, 6, 0}, {4, 4, 0}, {"f"}),
        MakeLineSeg(30, 0.0, {0, 0, 0}, {0, 0, 0}, {"f"}, false)
    };

    const VertexClusters cl = BuildVertexClusters(face_edges, 0.01);
    REQUIRE(cl.start_vids.size() == 9u);
    REQUIRE(cl.end_vids.size() == 9u);
    CHECK(cl.start_vids[8] == 0);
    CHECK(cl.end_vids[8] == 0);
    CHECK(cl.end_vids[0] == cl.start_vids[1]);
    CHECK(cl.end_vids[3] == cl.start_vids[0]);

    // Canonical .index mode
    const std::vector<int> outer = FindFaceLoopEdges(face_edges, 10, 0.01);
    CHECK(outer == std::vector<int>{10, 11, 12, 13});

    const std::vector<int> inner = FindFaceLoopEdges(face_edges, 21, 0.01);
    CHECK(inner == std::vector<int>{20, 21, 22, 23});

    // Invalid seed edge returns empty
    CHECK(FindFaceLoopEdges(face_edges, 30, 0.01).empty());

    // Position mode (when .index == 0)
    std::vector<EdgeRecord> no_idx_edges = face_edges;
    for (auto& e : no_idx_edges) {
        e.index = 0;
    }
    const std::vector<int> outer_pos = FindFaceLoopEdges(no_idx_edges, 1, 0.01);
    CHECK(outer_pos == std::vector<int>{1, 2, 3, 4});
    const std::vector<int> inner_pos = FindFaceLoopEdges(no_idx_edges, 6, 0.01);
    CHECK(inner_pos == std::vector<int>{5, 6, 7, 8});

    // Closed full circle does not duplicate edge index in vid_to_edges
    EdgeRecord full_circle;
    full_circle.is_circle = true;
    full_circle.points_ok = true;
    full_circle.start = {5.0, 0.0, 0.0};
    full_circle.end = {5.0, 0.0, 0.0};
    full_circle.has_start = true;
    full_circle.has_end = true;
    const VertexClusters cl_circle = BuildVertexClusters({full_circle}, 0.01);
    REQUIRE(cl_circle.start_vids.size() == 1u);
    CHECK(cl_circle.start_vids[0] == cl_circle.end_vids[0]);
    CHECK(cl_circle.start_vids[0] == 1);
    REQUIRE(cl_circle.vid_to_edges.at(1).size() == 1u);
    CHECK(cl_circle.vid_to_edges.at(1)[0] == 1);
}

// =========================================================================
// Section 2: parallel_sharp matching with keep_unknown_sharp true/false
// =========================================================================

TEST_CASE("edge_geometry: parallel_sharp keep/drop unknown") {
    const FaceGeomMap fmap = MakeDefaultFaceMap();
    const EdgeRecord e_sharp =
        MakeLineEdge(1, {0.0, 1.0, 0.0}, 10.0, {0, 0, 0}, {0, 5, 0}, {0, 10, 0}, {"f_z", "f_x"});
    const EdgeRecord e_smooth_same =
        MakeLineEdge(2, {0.0, 1.0, 0.0}, 10.0, {1, 0, 0}, {1, 5, 0}, {1, 10, 0}, {"f_z", "f_z"});
    const EdgeRecord e_smooth_opp =
        MakeLineEdge(3, {0.0, 1.0, 0.0}, 10.0, {2, 0, 0}, {2, 5, 0}, {2, 10, 0}, {"f_z", "f_neg_z"});
    const EdgeRecord e_obtuse_60 =
        MakeLineEdge(4, {0.0, 1.0, 0.0}, 10.0, {3, 0, 0}, {3, 5, 0}, {3, 10, 0}, {"f_z", "f_tilt60"});
    const EdgeRecord e_cone_ok =
        MakeLineEdge(5, {0.0, 1.0, 0.0}, 10.0, {10, 0, 0}, {10, 5, 0}, {10, 10, 0}, {"f_z", "f_cone_ok"});
    const EdgeRecord e_cone_unk =
        MakeLineEdge(6, {0.0, 1.0, 0.0}, 10.0, {10, 0, 0}, {10, 5, 0}, {10, 10, 0}, {"f_z", "f_cone_no_angle"});
    const EdgeRecord e_non_parallel =
        MakeLineEdge(7, {1.0, 0.0, 0.0}, 10.0, {0, 0, 0}, {5, 0, 0}, {10, 0, 0}, {"f_z", "f_x"});

    const std::vector<EdgeRecord> cand_p = {
        e_sharp, e_smooth_same, e_smooth_opp, e_obtuse_60, e_cone_ok, e_cone_unk, e_non_parallel
    };

    MatchConfig cfg_keep;
    cfg_keep.strict_dir_tol_deg = 0.1;
    cfg_keep.sharp_angle_tol_deg = 5.0;
    cfg_keep.keep_unknown_sharp = true;

    MatchConfig cfg_drop = cfg_keep;
    cfg_drop.keep_unknown_sharp = false;

    const MatchResult res_keep = MatchEdges(e_sharp, cand_p, "parallel_sharp", cfg_keep, fmap);
    CHECK(res_keep.ok);
    CHECK(res_keep.matched_indices == std::vector<int>{1, 4, 5, 6});
    CHECK(res_keep.unknown_count == 1);

    const MatchResult res_drop = MatchEdges(e_sharp, cand_p, "parallel_sharp", cfg_drop, fmap);
    CHECK(res_drop.ok);
    CHECK(res_drop.matched_indices == std::vector<int>{1, 4, 5});
    CHECK(res_drop.unknown_count == 1);

    // Non-1 seed_idx stays first, extras sorted ascending
    const MatchResult res_seed4 = MatchEdges(cand_p[3], cand_p, "parallel_sharp", cfg_drop, fmap);
    CHECK(res_seed4.ok);
    CHECK(res_seed4.matched_indices == std::vector<int>{4, 1, 5});
}

// =========================================================================
// Section 3: curve_same_radius, curve_same_radius_axis, curve_same_len
// =========================================================================

TEST_CASE("edge_geometry: curve matching modes") {
    const EdgeRecord c_seed =
        MakeCircleEdge(1, "c_seed", 5.0, 31.416, {0.0, 0.0, 1.0}, {10.0, 20.0, 0.0});
    const EdgeRecord c_coaxial =
        MakeCircleEdge(2, "c_coaxial", 5.0, 31.416, {0.0, 0.0, 1.0}, {10.0, 20.0, 15.0});
    const EdgeRecord c_shifted =
        MakeCircleEdge(3, "c_shifted", 5.0, 31.416, {0.0, 0.0, 1.0}, {30.0, 20.0, 0.0});
    // Axis tilted by 0.3 deg (sin 0.3 = 0.00523596, cos 0.3 = 0.99998629)
    const EdgeRecord c_tilted03 =
        MakeCircleEdge(4, "c_tilted03", 5.0, 31.416, {0.00523596, 0.0, 0.99998629}, {10.0, 20.0, 5.0});
    const EdgeRecord c_diff_r =
        MakeCircleEdge(5, "c_diff_r", 6.0, 37.699, {0.0, 0.0, 1.0}, {10.0, 20.0, 5.0});
    const EdgeRecord l_same_len =
        MakeLineEdge(6, {1.0, 0.0, 0.0}, 31.416, {0, 0, 0}, {15.708, 0, 0}, {31.416, 0, 0}, {"f_z", "f_x"});

    const std::vector<EdgeRecord> cand_c = {c_seed, c_coaxial, c_shifted, c_tilted03, c_diff_r};

    MatchConfig cfg_strict;
    cfg_strict.len_tol_mm = 0.1;
    cfg_strict.strict_dir_tol_deg = 0.1;
    cfg_strict.strict_len_tol_mm = 0.01;

    const MatchResult res_axis = MatchEdges(c_seed, cand_c, "curve_same_radius_axis", cfg_strict);
    CHECK(res_axis.ok);
    CHECK(res_axis.matched_indices == std::vector<int>{1, 2});

    const MatchResult res_rad = MatchEdges(c_seed, cand_c, "curve_same_radius", cfg_strict);
    CHECK(res_rad.ok);
    CHECK(res_rad.matched_indices == std::vector<int>{1, 2, 3, 4});

    const std::vector<EdgeRecord> cand_len = {c_seed, c_coaxial, c_diff_r, l_same_len};
    const MatchResult res_len = MatchEdges(c_seed, cand_len, "curve_same_len", cfg_strict);
    CHECK(res_len.ok);
    CHECK(res_len.matched_indices == std::vector<int>{1, 2});
}

// =========================================================================
// Section 5: 4 straight modes semantics
// =========================================================================

TEST_CASE("edge_geometry: 4 straight modes semantics") {
    const FaceGeomMap fmap = MakeDefaultFaceMap();
    const EdgeRecord e_sharp =
        MakeLineEdge(1, {0.0, 1.0, 0.0}, 10.0, {0, 0, 0}, {0, 5, 0}, {0, 10, 0}, {"f_z", "f_x"});
    const EdgeRecord e_mode_exact =
        MakeLineEdge(2, {0.0, 1.0, 0.0}, 10.0, {20, 0, 0}, {20, 5, 0}, {20, 10, 0}, {"f_z", "f_x"});
    // Tilt 2 deg: sin=0.0348994967, cos=0.9993908270
    const EdgeRecord e_mode_tilt2_same =
        MakeLineEdge(3, {0.0348994967, 0.9993908270, 0.0}, 10.0, {30, 0, 0}, {30, 5, 0}, {30, 10, 0}, {"f_z", "f_x"});
    const EdgeRecord e_mode_same_len05 =
        MakeLineEdge(4, {0.0, 1.0, 0.0}, 10.05, {40, 0, 0}, {40, 5, 0}, {40, 10, 0}, {"f_z", "f_x"});
    const EdgeRecord e_mode_tilt2_len05 =
        MakeLineEdge(5, {0.0348994967, 0.9993908270, 0.0}, 10.05, {50, 0, 0}, {50, 5, 0}, {50, 10, 0}, {"f_z", "f_x"});

    const std::vector<EdgeRecord> cand_modes = {
        e_sharp, e_mode_exact, e_mode_tilt2_same, e_mode_same_len05, e_mode_tilt2_len05
    };

    MatchConfig cfg_modes;
    cfg_modes.strict_dir_tol_deg = 0.1;
    cfg_modes.strict_len_tol_mm = 0.01;
    cfg_modes.angle_tol_deg = 5.0;
    cfg_modes.len_tol_mm = 0.1;
    cfg_modes.sharp_angle_tol_deg = 5.0;
    cfg_modes.keep_unknown_sharp = true;
    cfg_modes.filter_tangent = true;

    const MatchResult res_psl = MatchEdges(e_sharp, cand_modes, "parallel_same_len", cfg_modes, fmap);
    CHECK(res_psl.ok);
    CHECK(res_psl.matched_indices == std::vector<int>{1, 2});

    const MatchResult res_ps = MatchEdges(e_sharp, cand_modes, "parallel_sharp", cfg_modes, fmap);
    CHECK(res_ps.ok);
    CHECK(res_ps.matched_indices == std::vector<int>{1, 2, 4});

    const MatchResult res_da = MatchEdges(e_sharp, cand_modes, "draft_angle", cfg_modes, fmap);
    CHECK(res_da.ok);
    CHECK(res_da.matched_indices == std::vector<int>{1, 2, 3});

    const MatchResult res_dl = MatchEdges(e_sharp, cand_modes, "dir_and_len", cfg_modes, fmap);
    CHECK(res_dl.ok);
    CHECK(res_dl.matched_indices == std::vector<int>{1, 2, 3, 4, 5});

    // Non-line seed returns seed only
    const EdgeRecord non_line =
        MakeCircleEdge(1, "c1", 5.0, 10.0, {0, 0, 1}, {0, 0, 0});
    const MatchResult res_nl = MatchEdges(non_line, {non_line, e_mode_exact}, "parallel_sharp", cfg_modes, fmap);
    CHECK(res_nl.ok);
    CHECK(res_nl.matched_indices == std::vector<int>{1});
    CHECK(res_nl.message == "seed is not a line");
}

// =========================================================================
// Section 6: filter_tangent true/false & BorderREdge/BEdge/single-face
// =========================================================================

TEST_CASE("edge_geometry: filter_tangent and border/smooth/unknown exclusion") {
    const FaceGeomMap fmap = MakeDefaultFaceMap();
    const EdgeRecord e_sharp =
        MakeLineEdge(1, {0.0, 1.0, 0.0}, 10.0, {0, 0, 0}, {0, 5, 0}, {0, 10, 0}, {"f_z", "f_x"});
    const EdgeRecord e_ft_sharp =
        MakeLineEdge(2, {0.0, 1.0, 0.0}, 10.0, {60, 0, 0}, {60, 5, 0}, {60, 10, 0}, {"f_z", "f_x"}, "NormalEdge");
    const EdgeRecord e_ft_smooth =
        MakeLineEdge(3, {0.0, 1.0, 0.0}, 10.0, {70, 0, 0}, {70, 5, 0}, {70, 10, 0}, {"f_z", "f_z"}, "NormalEdge");
    const EdgeRecord e_ft_unknown =
        MakeLineEdge(4, {0.0, 1.0, 0.0}, 10.0, {80, 0, 0}, {80, 5, 0}, {80, 10, 0}, {"f_z", "f_cone_no_angle"}, "NormalEdge");
    const EdgeRecord e_ft_border =
        MakeLineEdge(5, {0.0, 1.0, 0.0}, 10.0, {90, 0, 0}, {90, 5, 0}, {90, 10, 0}, {"f_z", "f_x"}, "Selection_REdge:(BorderREdge)");
    const EdgeRecord e_ft_bedge =
        MakeLineEdge(6, {0.0, 1.0, 0.0}, 10.0, {100, 0, 0}, {100, 5, 0}, {100, 10, 0}, {"f_z", "f_x"}, "edge BEdge:42");
    const EdgeRecord e_ft_single =
        MakeLineEdge(7, {0.0, 1.0, 0.0}, 10.0, {110, 0, 0}, {110, 5, 0}, {110, 10, 0}, {"f_z"}, "NormalEdge");

    const std::vector<EdgeRecord> cand_ft = {
        e_sharp, e_ft_sharp, e_ft_smooth, e_ft_unknown, e_ft_border, e_ft_bedge, e_ft_single
    };

    MatchConfig cfg_on_keep;
    cfg_on_keep.strict_dir_tol_deg = 0.1;
    cfg_on_keep.sharp_angle_tol_deg = 5.0;
    cfg_on_keep.keep_unknown_sharp = true;
    cfg_on_keep.filter_tangent = true;

    MatchConfig cfg_on_drop = cfg_on_keep;
    cfg_on_drop.keep_unknown_sharp = false;

    MatchConfig cfg_off = cfg_on_drop;
    cfg_off.filter_tangent = false;

    const MatchResult res_on_keep = MatchEdges(e_sharp, cand_ft, "parallel_sharp", cfg_on_keep, fmap);
    CHECK(res_on_keep.ok);
    CHECK(res_on_keep.matched_indices == std::vector<int>{1, 2, 4});
    CHECK(res_on_keep.unknown_count == 1);

    const MatchResult res_on_drop = MatchEdges(e_sharp, cand_ft, "parallel_sharp", cfg_on_drop, fmap);
    CHECK(res_on_drop.ok);
    CHECK(res_on_drop.matched_indices == std::vector<int>{1, 2});
    CHECK(res_on_drop.unknown_count == 1);

    const MatchResult res_off = MatchEdges(e_sharp, cand_ft, "parallel_sharp", cfg_off, fmap);
    CHECK(res_off.ok);
    CHECK(res_off.matched_indices == std::vector<int>{1, 2, 3, 4, 5, 6, 7});
    CHECK(res_off.unknown_count == 0);
}

// =========================================================================
// Section 7: similar mode regression
// =========================================================================

TEST_CASE("edge_geometry: similar mode clamping, precision, any-length, antiparallel, exclusions") {
    const FaceGeomMap fmap = MakeDefaultFaceMap();
    const EdgeRecord e_sim_seed =
        MakeLineEdge(1, {0.0, 1.0, 0.0}, 10.0, {0, 0, 0}, {0, 5, 0}, {0, 10, 0}, {"f_z", "f_x"}, "SimSeed");

    SUBCASE("angle_tol_deg=0 maps to 0.01deg") {
        const EdgeRecord e_0005 =
            MakeLineEdge(2, {0.0000872664626, 0.999999996192269, 0.0}, 10.0, {100, 0, 0}, {100, 5, 0}, {100, 10, 0}, {"f_z", "f_x"}, "SimAng0005");
        const EdgeRecord e_005 =
            MakeLineEdge(3, {0.0008726646260, 0.999999619228249, 0.0}, 10.0, {110, 0, 0}, {110, 5, 0}, {110, 10, 0}, {"f_z", "f_x"}, "SimAng005");
        MatchConfig cfg;
        cfg.angle_tol_deg = 0.0;
        cfg.len_tol_mm = 10.0;
        const MatchResult res = MatchEdges(e_sim_seed, {e_sim_seed, e_0005, e_005}, "similar", cfg, fmap);
        CHECK(res.ok);
        CHECK(res.mode == "similar");
        CHECK(res.matched_indices == std::vector<int>{1, 2});
        CHECK(res.unknown_count == 0);
    }

    SUBCASE("angle_tol_deg=95 clamps to 89deg") {
        const EdgeRecord e_88 =
            MakeLineEdge(2, {0.999390827019096, 0.034899496702501, 0.0}, 10.0, {120, 0, 0}, {120, 5, 0}, {120, 10, 0}, {"f_z", "f_x"}, "SimAng88");
        const EdgeRecord e_895 =
            MakeLineEdge(3, {0.999961923064171, 0.008726535498374, 0.0}, 10.0, {130, 0, 0}, {130, 5, 0}, {130, 10, 0}, {"f_z", "f_x"}, "SimAng895");
        MatchConfig cfg;
        cfg.angle_tol_deg = 95.0;
        cfg.len_tol_mm = 10.0;
        const MatchResult res = MatchEdges(e_sim_seed, {e_sim_seed, e_88, e_895}, "similar", cfg, fmap);
        CHECK(res.ok);
        CHECK(res.matched_indices == std::vector<int>{1, 2});
    }

    SUBCASE("len_tol_mm=-1 ignores length") {
        const EdgeRecord e_anylen =
            MakeLineEdge(2, {0.0, 1.0, 0.0}, 1234.5, {140, 0, 0}, {140, 600, 0}, {140, 1200, 0}, {"f_z", "f_x"}, "SimAnyLen");
        MatchConfig cfg;
        cfg.angle_tol_deg = 5.0;
        cfg.len_tol_mm = -1.0;
        const MatchResult res = MatchEdges(e_sim_seed, {e_sim_seed, e_anylen}, "similar", cfg, fmap);
        CHECK(res.ok);
        CHECK(res.matched_indices == std::vector<int>{1, 2});
    }

    SUBCASE("len_tol_mm=0 maps to 0.001mm") {
        const EdgeRecord e_0005 =
            MakeLineEdge(2, {0.0, 1.0, 0.0}, 10.0005, {150, 0, 0}, {150, 5, 0}, {150, 10, 0}, {"f_z", "f_x"}, "SimLen0005");
        const EdgeRecord e_005 =
            MakeLineEdge(3, {0.0, 1.0, 0.0}, 10.005, {160, 0, 0}, {160, 5, 0}, {160, 10, 0}, {"f_z", "f_x"}, "SimLen005");
        MatchConfig cfg;
        cfg.angle_tol_deg = 5.0;
        cfg.len_tol_mm = 0.0;
        const MatchResult res = MatchEdges(e_sim_seed, {e_sim_seed, e_0005, e_005}, "similar", cfg, fmap);
        CHECK(res.ok);
        CHECK(res.matched_indices == std::vector<int>{1, 2});
    }

    SUBCASE("antiparallel dir matches at undirected 0deg") {
        const EdgeRecord e_anti =
            MakeLineEdge(2, {0.0, -1.0, 0.0}, 10.0, {170, 0, 0}, {170, 5, 0}, {170, 10, 0}, {"f_z", "f_x"}, "SimAntiParallel");
        MatchConfig cfg;
        cfg.angle_tol_deg = 0.0;
        cfg.len_tol_mm = 10.0;
        const MatchResult res = MatchEdges(e_sim_seed, {e_sim_seed, e_anti}, "similar", cfg, fmap);
        CHECK(res.ok);
        CHECK(res.matched_indices == std::vector<int>{1, 2});
    }

    SUBCASE("hardcoded exclusions apply even when filter_tangent=false") {
        const EdgeRecord e_sharp =
            MakeLineEdge(2, {0.0, 1.0, 0.0}, 10.0, {180, 0, 0}, {180, 5, 0}, {180, 10, 0}, {"f_z", "f_x"}, "SimSharp");
        const EdgeRecord e_smooth =
            MakeLineEdge(3, {0.0, 1.0, 0.0}, 10.0, {190, 0, 0}, {190, 5, 0}, {190, 10, 0}, {"f_z", "f_z"}, "SimSmooth");
        const EdgeRecord e_border =
            MakeLineEdge(4, {0.0, 1.0, 0.0}, 10.0, {200, 0, 0}, {200, 5, 0}, {200, 10, 0}, {"f_z", "f_x"}, "Selection_REdge:(BorderREdge)");
        const EdgeRecord e_bedge =
            MakeLineEdge(5, {0.0, 1.0, 0.0}, 10.0, {210, 0, 0}, {210, 5, 0}, {210, 10, 0}, {"f_z", "f_x"}, "Edge:(BEdge:42)");
        const EdgeRecord e_single =
            MakeLineEdge(6, {0.0, 1.0, 0.0}, 10.0, {220, 0, 0}, {220, 5, 0}, {220, 10, 0}, {"f_z"}, "SimSingle");
        const EdgeRecord e_unknown =
            MakeLineEdge(7, {0.0, 1.0, 0.0}, 10.0, {230, 0, 0}, {230, 5, 0}, {230, 10, 0}, {"f_z", "f_cone_no_angle"}, "SimUnknown");

        const std::vector<EdgeRecord> cand = {
            e_sim_seed, e_sharp, e_smooth, e_border, e_bedge, e_single, e_unknown
        };

        MatchConfig cfg_keep;
        cfg_keep.angle_tol_deg = 5.0;
        cfg_keep.len_tol_mm = 10.0;
        cfg_keep.sharp_angle_tol_deg = 5.0;
        cfg_keep.keep_unknown_sharp = true;
        cfg_keep.filter_tangent = false;

        MatchConfig cfg_drop = cfg_keep;
        cfg_drop.keep_unknown_sharp = false;

        const MatchResult res_keep = MatchEdges(e_sim_seed, cand, "similar", cfg_keep, fmap);
        CHECK(res_keep.ok);
        CHECK(res_keep.mode == "similar");
        CHECK(res_keep.matched_indices == std::vector<int>{1, 2, 7});
        CHECK(res_keep.unknown_count == 1);

        const MatchResult res_drop = MatchEdges(e_sim_seed, cand, "similar", cfg_drop, fmap);
        CHECK(res_drop.ok);
        CHECK(res_drop.matched_indices == std::vector<int>{1, 2});
        CHECK(res_drop.unknown_count == 1);
    }

    SUBCASE("non-line seed returns seed only") {
        const EdgeRecord circ = MakeCircleEdge(1, "c1", 5.0, 10.0, {0, 0, 1}, {0, 0, 0});
        const MatchResult res = MatchEdges(circ, {circ}, "similar", MatchConfig{}, fmap);
        CHECK(res.ok);
        CHECK(res.mode == "similar");
        CHECK(res.matched_indices == std::vector<int>{1});
    }
}

// =========================================================================
// Section 8: E1 Loop & curve_loop + SliceLoopSelection
// =========================================================================

TEST_CASE("edge_geometry: loop, curve_loop, and SliceLoopSelection") {
    const FaceGeomMap fmap = MakeDefaultFaceMap();
    MatchConfig cfg_loop;
    cfg_loop.vertex_eps = 0.01;
    cfg_loop.max_steps = 1000;
    cfg_loop.tie_tol = 0.01;
    cfg_loop.sharp_angle_tol_deg = 5.0;
    cfg_loop.keep_unknown_sharp = true;

    SUBCASE("open chain and SliceLoopSelection") {
        const EdgeRecord e_seed =
            MakeLineEdge(1, {1, 0, 0}, 10.0, {10, 0, 0}, {15, 0, 0}, {20, 0, 0}, {"f_z", "f_x"});
        const EdgeRecord e_a1 =
            MakeLineEdge(2, {-1, 0, 0}, 10.0, {10, 0, 0}, {5, 0, 0}, {0, 0, 0}, {"f_z", "f_x"});
        const EdgeRecord e_a2 =
            MakeLineEdge(3, {-1, 0, 0}, 10.0, {0, 0, 0}, {-5, 0, 0}, {-10, 0, 0}, {"f_z", "f_x"});
        const EdgeRecord e_b1 =
            MakeLineEdge(4, {1, 0, 0}, 10.0, {20, 0, 0}, {25, 0, 0}, {30, 0, 0}, {"f_z", "f_x"});
        const EdgeRecord e_b2 =
            MakeLineEdge(5, {1, 0, 0}, 10.0, {30, 0, 0}, {35, 0, 0}, {40, 0, 0}, {"f_z", "f_x"});

        const std::vector<EdgeRecord> cand = {e_seed, e_a1, e_a2, e_b1, e_b2};
        const MatchResult res = MatchEdges(e_seed, cand, "loop", cfg_loop, fmap);
        CHECK(res.ok);
        CHECK(res.mode == "loop");
        CHECK_FALSE(res.is_closed);
        CHECK(res.chain_a == std::vector<int>{2, 3});
        CHECK(res.chain_b == std::vector<int>{4, 5});
        CHECK(res.count_a == 2);
        CHECK(res.count_b == 2);
        CHECK(res.stop_a == "dead_end");
        CHECK(res.stop_b == "dead_end");
        CHECK(res.matched_indices == std::vector<int>{1, 2, 3, 4, 5});

        const LoopSliceResult sl_one = SliceLoopSelection(res, 1, 0);
        CHECK(sl_one.ok);
        CHECK(sl_one.count_a == 1);
        CHECK(sl_one.count_b == 0);
        CHECK(sl_one.max_a == 2);
        CHECK(sl_one.max_b == 2);
        CHECK(sl_one.can_dec_a);
        CHECK(sl_one.can_inc_a);
        CHECK_FALSE(sl_one.can_dec_b);
        CHECK(sl_one.can_inc_b);
        CHECK(sl_one.matched_indices == std::vector<int>{1, 2});

        const LoopSliceResult sl_clamp = SliceLoopSelection(res, -1, 99);
        CHECK(sl_clamp.ok);
        CHECK(sl_clamp.count_a == 0);
        CHECK(sl_clamp.count_b == 2);
        CHECK_FALSE(sl_clamp.can_dec_a);
        CHECK_FALSE(sl_clamp.can_inc_b);
        CHECK(sl_clamp.matched_indices == std::vector<int>{1, 4, 5});
    }

    SUBCASE("closed regular hexagon half-split") {
        const Vec3 hx[6] = {
            {10.0, 0.0, 0.0},
            {5.0, 8.660254037844387, 0.0},
            {-5.0, 8.660254037844386, 0.0},
            {-10.0, 0.0, 0.0},
            {-5.0, -8.660254037844386, 0.0},
            {5.0, -8.660254037844387, 0.0}
        };
        const std::vector<EdgeRecord> cand = {
            MakeLineSeg(0, 10.0, hx[0], hx[1], {"f_z", "f_x"}),
            MakeLineSeg(0, 10.0, hx[1], hx[2], {"f_z", "f_x"}),
            MakeLineSeg(0, 10.0, hx[2], hx[3], {"f_z", "f_x"}),
            MakeLineSeg(0, 10.0, hx[3], hx[4], {"f_z", "f_x"}),
            MakeLineSeg(0, 10.0, hx[4], hx[5], {"f_z", "f_x"}),
            MakeLineSeg(0, 10.0, hx[5], hx[0], {"f_z", "f_x"})
        };

        const MatchResult res = MatchEdges(cand[0], cand, "loop", cfg_loop, fmap);
        CHECK(res.ok);
        CHECK(res.is_closed);
        CHECK(res.stop_a == "closed");
        CHECK(res.stop_b == "closed");
        CHECK(res.chain_a.size() == 3u);
        CHECK(res.chain_b.size() == 2u);
        CHECK(res.matched_indices.size() == 6u);
        CHECK(SortedCopy(res.matched_indices) == std::vector<int>{1, 2, 3, 4, 5, 6});

        const LoopSliceResult sl_full = SliceLoopSelection(res, res.count_a, res.count_b);
        CHECK(sl_full.ok);
        CHECK(sl_full.matched_indices.size() == 6u);

        const LoopSliceResult sl_minus = SliceLoopSelection(res, res.count_a - 1, res.count_b);
        CHECK(sl_minus.ok);
        CHECK(sl_minus.matched_indices.size() == 5u);
        CHECK(sl_minus.can_inc_a);
    }

    SUBCASE("tangent stop without jumping past smooth edge") {
        const EdgeRecord e_seed =
            MakeLineEdge(1, {1, 0, 0}, 10.0, {10, 0, 0}, {15, 0, 0}, {20, 0, 0}, {"f_z", "f_x"});
        const EdgeRecord e_a1 =
            MakeLineEdge(2, {-1, 0, 0}, 10.0, {10, 0, 0}, {5, 0, 0}, {0, 0, 0}, {"f_z", "f_x"});
        const EdgeRecord e_smooth =
            MakeLineEdge(3, {-1, 0, 0}, 10.0, {0, 0, 0}, {-5, 0, 0}, {-10, 0, 0}, {"f_z", "f_z"});
        const EdgeRecord e_beyond =
            MakeLineEdge(4, {-1, 0, 0}, 10.0, {-10, 0, 0}, {-15, 0, 0}, {-20, 0, 0}, {"f_z", "f_x"});

        const MatchResult res = MatchEdges(e_seed, {e_seed, e_a1, e_smooth, e_beyond}, "loop", cfg_loop, fmap);
        CHECK(res.ok);
        CHECK((res.stop_a == "tangent" || res.stop_b == "tangent"));
        CHECK(res.matched_indices == std::vector<int>{1, 2});
        CHECK_FALSE(ContainsInt(res.matched_indices, 3));
        CHECK_FALSE(ContainsInt(res.matched_indices, 4));
    }

    SUBCASE("origin cluster pollution guard (points_ok=false)") {
        const EdgeRecord e_seed =
            MakeLineEdge(1, {1, 0, 0}, 10.0, {0, 0, 0}, {5, 0, 0}, {10, 0, 0}, {"f_z", "f_x"});
        const EdgeRecord e_a1 =
            MakeLineEdge(2, {1, 0, 0}, 10.0, {10, 0, 0}, {15, 0, 0}, {20, 0, 0}, {"f_z", "f_x"});
        const EdgeRecord e_bad =
            MakeLineEdge(3, {1, 0, 0}, 10.0, {0, 0, 0}, {0, 0, 0}, {0, 0, 0}, {"f_z", "f_x"}, "", false);

        const MatchResult res = MatchEdges(e_seed, {e_seed, e_a1, e_bad}, "loop", cfg_loop, fmap);
        CHECK(res.ok);
        CHECK(res.matched_indices == std::vector<int>{1, 2});
        CHECK_FALSE(ContainsInt(res.matched_indices, 3));
    }

    SUBCASE("right_angle, ambiguous, border, max_steps, invalid_seed, and curve_loop") {
        // Right angle stop (90 deg interior)
        const EdgeRecord r_seed = MakeLineSeg(1, 10.0, {0, 0, 0}, {10, 0, 0}, {"f_z", "f_x"});
        const EdgeRecord r_perp = MakeLineSeg(2, 10.0, {10, 0, 0}, {10, 10, 0}, {"f_z", "f_x"});
        const MatchResult r_res = MatchEdges(r_seed, {r_seed, r_perp}, "loop", cfg_loop, fmap);
        CHECK(r_res.ok);
        CHECK(r_res.stop_b == "right_angle");
        CHECK(r_res.matched_indices == std::vector<int>{1});

        // Ambiguous Y-fork (two symmetric 135 deg branches)
        const EdgeRecord y_seed = MakeLineSeg(1, 10.0, {0, 0, 0}, {10, 0, 0}, {"f_z", "f_x"});
        const EdgeRecord y_up = MakeLineSeg(2, 10.0, {10, 0, 0}, {20, 10, 0}, {"f_z", "f_x"});
        const EdgeRecord y_dn = MakeLineSeg(3, 10.0, {10, 0, 0}, {20, -10, 0}, {"f_z", "f_x"});
        const MatchResult y_res = MatchEdges(y_seed, {y_seed, y_up, y_dn}, "loop", cfg_loop, fmap);
        CHECK(y_res.ok);
        CHECK(y_res.stop_b == "ambiguous");
        CHECK(y_res.matched_indices == std::vector<int>{1});

        // Border stop
        const EdgeRecord b_seed = MakeLineSeg(1, 10.0, {0, 0, 0}, {10, 0, 0}, {"f_z", "f_x"});
        const EdgeRecord b_next = MakeLineSeg(2, 10.0, {10, 0, 0}, {20, 0, 0}, {"f_z"});
        const MatchResult b_res = MatchEdges(b_seed, {b_seed, b_next}, "loop", cfg_loop, fmap);
        CHECK(b_res.ok);
        CHECK(b_res.stop_b == "border");
        CHECK(b_res.matched_indices == std::vector<int>{1});

        // Invalid seed
        const EdgeRecord bad_seed = MakeLineSeg(1, 10.0, {0, 0, 0}, {10, 0, 0}, {"f_z", "f_x"}, false);
        const MatchResult bad_res = MatchEdges(bad_seed, {bad_seed}, "loop", cfg_loop, fmap);
        CHECK(bad_res.ok);
        CHECK(bad_res.stop_a == "invalid_seed");
        CHECK(bad_res.stop_b == "invalid_seed");
        CHECK(bad_res.matched_indices == std::vector<int>{1});

        // curve_loop mode: two tangent arcs forming a closed circle
        EdgeRecord arc1;
        arc1.index = 1;
        arc1.is_circle = true;
        arc1.points_ok = true;
        arc1.start = {10.0, 0.0, 0.0};
        arc1.mid = {0.0, 10.0, 0.0};
        arc1.end = {-10.0, 0.0, 0.0};
        arc1.has_start = true;
        arc1.has_mid = true;
        arc1.has_end = true;
        arc1.face_keys = {"f_z", "f_x"};

        EdgeRecord arc2;
        arc2.index = 2;
        arc2.is_circle = true;
        arc2.points_ok = true;
        arc2.start = {-10.0, 0.0, 0.0};
        arc2.mid = {0.0, -10.0, 0.0};
        arc2.end = {10.0, 0.0, 0.0};
        arc2.has_start = true;
        arc2.has_mid = true;
        arc2.has_end = true;
        arc2.face_keys = {"f_z", "f_x"};

        const MatchResult cl_res = MatchEdges(arc1, {arc1, arc2}, "curve_loop", cfg_loop, fmap);
        CHECK(cl_res.ok);
        CHECK(cl_res.mode == "curve_loop");
        CHECK(cl_res.is_closed);
        CHECK(cl_res.matched_indices == std::vector<int>{1, 2});
    }
}

// =========================================================================
// Section 9: E2 Ring + error/unsupported mode guards
// =========================================================================

TEST_CASE("edge_geometry: ring mode and error guards") {
    FaceGeomMap fmap_ring;
    fmap_ring["f_AB"] = MakePlane({0.0, -1.0, 0.0});
    fmap_ring["f_BC"] = MakePlane({1.0, 0.0, 0.0});
    fmap_ring["f_CD"] = MakePlane({0.0, 1.0, 0.0});
    fmap_ring["f_DA"] = MakePlane({-1.0, 0.0, 0.0});
    fmap_ring["f_s"] = MakePlane({0.0, 1.0, 0.0});
    fmap_ring["f_other"] = MakePlane({1.0, 0.0, 0.0});
    fmap_ring["f_a"] = MakePlane({0.0, 1.0, 0.0});
    fmap_ring["f_b"] = MakePlane({1.0, 0.0, 0.0});
    fmap_ring["f_x"] = MakePlane({1.0, 0.0, 0.0});

    MatchConfig cfg_ring;
    cfg_ring.ring_dir_tol_deg = 1.0;
    cfg_ring.vertex_eps = 0.01;
    cfg_ring.sharp_angle_tol_deg = 5.0;
    cfg_ring.keep_unknown_sharp = true;
    cfg_ring.max_faces = 100;

    SUBCASE("box: 4 vertical sharp edges") {
        const std::vector<EdgeRecord> cand = {
            MakeLineSeg(0, 10.0, {0, 0, 0}, {0, 0, 10}, {"f_AB", "f_DA"}),
            MakeLineSeg(0, 10.0, {10, 0, 0}, {10, 0, 10}, {"f_AB", "f_BC"}),
            MakeLineSeg(0, 10.0, {10, 10, 0}, {10, 10, 10}, {"f_BC", "f_CD"}),
            MakeLineSeg(0, 10.0, {0, 10, 0}, {0, 10, 10}, {"f_CD", "f_DA"}),
            MakeLineSeg(0, 10.0, {0, 0, 0}, {10, 0, 0}, {"f_AB"}),
            MakeLineSeg(0, 10.0, {10, 0, 0}, {10, 10, 0}, {"f_BC"}),
            MakeLineSeg(0, 10.0, {10, 10, 0}, {0, 10, 0}, {"f_CD"}),
            MakeLineSeg(0, 10.0, {0, 10, 0}, {0, 0, 0}, {"f_DA"}),
            MakeLineSeg(0, 10.0, {0, 0, 10}, {10, 0, 10}, {"f_AB"}),
            MakeLineSeg(0, 10.0, {10, 0, 10}, {10, 10, 10}, {"f_BC"}),
            MakeLineSeg(0, 10.0, {10, 10, 10}, {0, 10, 10}, {"f_CD"}),
            MakeLineSeg(0, 10.0, {0, 10, 10}, {0, 0, 10}, {"f_DA"})
        };
        const MatchResult res = MatchEdges(cand[0], cand, "ring", cfg_ring, fmap_ring);
        CHECK(res.ok);
        CHECK(res.mode == "ring");
        CHECK(res.matched_indices.size() == 4u);
        CHECK(SortedCopy(res.matched_indices) == std::vector<int>{1, 2, 3, 4});
        CHECK(res.stop_reason == "completed");
    }

    SUBCASE("open branch: dead-end first face still explores second queued face") {
        FaceGeomMap fmap_open = fmap_ring;
        fmap_open["F1"] = MakePlane({0.0, -1.0, 0.0});
        fmap_open["F2"] = MakePlane({1.0, 0.0, 0.0});
        fmap_open["F3"] = MakePlane({0.0, 1.0, 0.0});

        // Seed shares F1 (no opposite parallel edge) and F2 (opposite sharp parallel E2).
        const std::vector<EdgeRecord> cand = {
            MakeLineSeg(1, 10.0, {0, 0, 0}, {0, 0, 10}, {"F1", "F2"}),
            MakeLineSeg(2, 10.0, {10, 0, 0}, {10, 0, 10}, {"F2", "F3"}),
            MakeLineSeg(3, 10.0, {0, 0, 0}, {10, 0, 0}, {"F1", "F2"}),
            MakeLineSeg(4, 10.0, {0, 0, 10}, {10, 0, 10}, {"F2"})
        };
        const MatchResult res = MatchEdges(cand[0], cand, "ring", cfg_ring, fmap_open);
        CHECK(res.ok);
        CHECK(res.stop_reason == "completed");
        CHECK(ContainsInt(res.matched_indices, 1));
        CHECK(ContainsInt(res.matched_indices, 2));
        CHECK(SortedCopy(res.matched_indices) == std::vector<int>{1, 2});
    }

    SUBCASE("non-line seed stops with not_line") {
        EdgeRecord e_nl;
        e_nl.is_line = false;
        e_nl.is_circle = true;
        e_nl.points_ok = true;
        e_nl.start = {0, 0, 0};
        e_nl.end = {10, 0, 0};
        e_nl.has_start = true;
        e_nl.has_end = true;
        e_nl.face_keys = {"f_s", "f_x"};

        const MatchResult res = MatchEdges(e_nl, {e_nl}, "ring", cfg_ring, fmap_ring);
        CHECK(res.ok);
        CHECK(res.stop_reason == "not_line");
        CHECK(res.matched_indices == std::vector<int>{1});
    }

    SUBCASE("opposite smooth edge stops with tangent_or_border") {
        const std::vector<EdgeRecord> cand = {
            MakeLineSeg(0, 10.0, {0, 0, 0}, {0, 0, 10}, {"f_s", "f_other"}),
            MakeLineSeg(0, 10.0, {10, 0, 0}, {10, 0, 10}, {"f_s", "f_s"}),
            MakeLineSeg(0, 10.0, {0, 0, 0}, {10, 0, 0}, {"f_s"}),
            MakeLineSeg(0, 10.0, {0, 0, 10}, {10, 0, 10}, {"f_s"})
        };
        const MatchResult res = MatchEdges(cand[0], cand, "ring", cfg_ring, fmap_ring);
        CHECK(res.ok);
        CHECK(res.stop_reason == "tangent_or_border");
        CHECK(res.matched_indices == std::vector<int>{1});
        CHECK_FALSE(ContainsInt(res.matched_indices, 2));
    }

    SUBCASE("two parallel sharp edges on same face -> ambiguous") {
        const std::vector<EdgeRecord> cand = {
            MakeLineSeg(0, 10.0, {0, 0, 0}, {0, 0, 10}, {"f_a"}),
            MakeLineSeg(0, 10.0, {10, 0, 0}, {10, 0, 10}, {"f_a", "f_b"}),
            MakeLineSeg(0, 10.0, {20, 0, 0}, {20, 0, 10}, {"f_a", "f_b"}),
            MakeLineSeg(0, 10.0, {0, 0, 0}, {10, 0, 0}, {"f_a"}),
            MakeLineSeg(0, 10.0, {10, 0, 0}, {20, 0, 0}, {"f_a"}),
            MakeLineSeg(0, 10.0, {0, 0, 10}, {10, 0, 10}, {"f_a"}),
            MakeLineSeg(0, 10.0, {10, 0, 10}, {20, 0, 10}, {"f_a"})
        };
        const MatchResult res = MatchEdges(cand[0], cand, "ring", cfg_ring, fmap_ring);
        CHECK(res.ok);
        CHECK(res.stop_reason == "ambiguous");
        CHECK(res.matched_indices == std::vector<int>{1});
        CHECK_FALSE(ContainsInt(res.matched_indices, 2));
        CHECK_FALSE(ContainsInt(res.matched_indices, 3));
    }

    SUBCASE("points_ok=false edge is skipped") {
        const std::vector<EdgeRecord> cand = {
            MakeLineSeg(0, 10.0, {0, 0, 0}, {0, 0, 10}, {"f_s"}),
            MakeLineSeg(0, 10.0, {10, 0, 0}, {10, 0, 10}, {"f_s", "f_x"}, false),
            MakeLineSeg(0, 10.0, {0, 0, 0}, {10, 0, 0}, {"f_s"}),
            MakeLineSeg(0, 10.0, {0, 0, 10}, {10, 0, 10}, {"f_s"})
        };
        const MatchResult res = MatchEdges(cand[0], cand, "ring", cfg_ring, fmap_ring);
        CHECK(res.ok);
        CHECK(res.matched_indices == std::vector<int>{1});
        CHECK_FALSE(ContainsInt(res.matched_indices, 2));
    }

    SUBCASE("unsupported mode and missing seed") {
        const EdgeRecord e1 = MakeLineSeg(1, 10.0, {0, 0, 0}, {10, 0, 0}, {"f_s", "f_x"});
        const MatchResult bad_mode = MatchEdges(e1, {e1}, "bogus_mode", cfg_ring, fmap_ring);
        CHECK_FALSE(bad_mode.ok);
        CHECK(bad_mode.matched_indices == std::vector<int>{1});
        CHECK(bad_mode.message == "unsupported mode: bogus_mode");

        EdgeRecord missing;
        missing.index = 0;
        const MatchResult no_seed = MatchEdges(missing, {e1}, "parallel_sharp", cfg_ring, fmap_ring);
        CHECK_FALSE(no_seed.ok);
        CHECK(no_seed.matched_indices.empty());
        CHECK(no_seed.message == "seed edge not found");
    }
}

TEST_CASE("edge_geometry: case-insensitive B-Rep face keys with empty face_keys") {
    FaceGeomMap fmap_brep;
    fmap_brep["Brp:(Pad.1;1)"] = MakePlane({0.0, -1.0, 0.0});
    fmap_brep["Brp:(Pad.1;2)"] = MakePlane({1.0, 0.0, 0.0});
    fmap_brep["Brp:(Pad.1;3)"] = MakePlane({0.0, 1.0, 0.0});

    MatchConfig cfg_brep;
    cfg_brep.ring_dir_tol_deg = 1.0;
    cfg_brep.vertex_eps = 0.01;
    cfg_brep.sharp_angle_tol_deg = 5.0;
    cfg_brep.keep_unknown_sharp = true;
    cfg_brep.max_faces = 100;

    std::vector<EdgeRecord> edges;
    edges.push_back(MakeLineSeg(1, 10.0, {0, 0, 0}, {0, 0, 10}, {},
                                true,
                                "Selection_REdge:(edge:(face:(Brp:(Pad.1;1));face:(Brp:(Pad.1;2))))"));
    edges.push_back(MakeLineSeg(2, 10.0, {10, 0, 0}, {10, 0, 10}, {},
                                true,
                                "Selection_REdge:(EDGE:(FACE:(Brp:(Pad.1;2));FACE:(Brp:(Pad.1;3))))"));
    edges.push_back(MakeLineSeg(3, 10.0, {0, 0, 0}, {10, 0, 0}, {},
                                true,
                                "Selection_REdge:(edge:(face:(Brp:(Pad.1;1));face:(Brp:(Pad.1;2))))"));
    edges.push_back(MakeLineSeg(4, 10.0, {0, 0, 10}, {10, 0, 10}, {},
                                true,
                                "Selection_REdge:(Edge:(Face:(Brp:(Pad.1;2))))"));

    const BfsResult bfs = BuildFaceGraphBfsIndices(edges, 1, 5, 320);
    CHECK(bfs.indices.size() == 4u);
    for (int idx : {1, 2, 3, 4}) {
        CHECK(ContainsInt(bfs.indices, idx));
    }

    const MatchResult res = MatchEdges(edges[0], edges, "ring", cfg_brep, fmap_brep);
    CHECK(res.ok);
    CHECK(res.stop_reason == "completed");
    CHECK(SortedCopy(res.matched_indices) == std::vector<int>{1, 2});
}
