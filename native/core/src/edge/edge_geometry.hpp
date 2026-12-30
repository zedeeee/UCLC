#pragma once

#include <optional>
#include <string_view>
#include <unordered_map>
#include <vector>

#include "edge/edge_types.hpp"

namespace uclc::edge {

inline constexpr double kDegToRad = 0.017453292519943295;
inline constexpr double kRadToDeg = 57.29577951308232;
inline constexpr double kEps = 1.0e-12;

// =========================================================================
// Vector math and angle utilities
// =========================================================================

Vec3 VecAdd(const Vec3& a, const Vec3& b) noexcept;
Vec3 VecSub(const Vec3& a, const Vec3& b) noexcept;
Vec3 VecScale(const Vec3& v, double s) noexcept;
double VecDot(const Vec3& a, const Vec3& b) noexcept;
Vec3 VecCross(const Vec3& a, const Vec3& b) noexcept;
double VecLen(const Vec3& v) noexcept;
Vec3 VecNormalize(const Vec3& v) noexcept;
double Dist(const Vec3& a, const Vec3& b) noexcept;
double DistSq(const Vec3& a, const Vec3& b) noexcept;

// Perpendicular distance from pt to the infinite line (line_pt, line_dir).
// Returns 1.0e18 when line_dir is degenerate (length <= kEps) or inputs are non-finite.
double PointToLineDist(const Vec3& pt, const Vec3& line_pt, const Vec3& line_dir) noexcept;

double Clamp(double x, double lo, double hi) noexcept;

// Angle in degrees between two direction vectors.
// Returns 180.0 when either vector has length <= kEps.
// undirected=true returns [0, 90]; undirected=false returns [0, 180].
double AngleDegBetweenDirs(const Vec3& d1, const Vec3& d2, bool undirected = true) noexcept;

// Interior angle in degrees between two outward tangents at a shared vertex.
// Collinear continuation = 180 deg, right angle = 90 deg, acute < 90 deg.
double OutwardInteriorAngleDeg(const Vec3& t1, const Vec3& t2) noexcept;

// =========================================================================
// Face graph BFS
// =========================================================================

// Face-sharing BFS over edges (1-based seed_idx and returned indices).
BfsResult BuildFaceGraphBfsIndices(
    const std::vector<EdgeRecord>& edges,
    int seed_idx,
    int max_hops = 10,
    int max_nodes = 320);

// =========================================================================
// Surface normals and sharpness classification
// =========================================================================

// Unit surface normal at pt for kind in {"plane", "cylinder", "sphere", "cone"}.
// Returns std::nullopt when unsupported, incomplete, or degenerate.
std::optional<Vec3> EvalSurfaceNormal(const FaceGeom& face_geom, const Vec3& pt);

// Classify edge sharpness from dihedral angle between its two adjacent faces.
Sharpness ClassifySharpness(
    const EdgeRecord& edge_rec,
    const FaceGeomMap& face_geom_map,
    double sharp_tol_deg = 5.0);

// =========================================================================
// Endpoint tangent estimation
// =========================================================================

// Unit tangents pointing from each endpoint inward along the edge.
// Uses chord for lines and 3-point quadratic Lagrange derivative for curves.
EndTangents EstimateEndTangents(const EdgeRecord& edge_rec) noexcept;

// =========================================================================
// Vertex clustering and per-face loop decomposition
// =========================================================================

struct VertexClusters {
    // 0-based parallel to edges; values are 1-based vertex IDs (0 = invalid endpoints).
    std::vector<int> start_vids;
    std::vector<int> end_vids;
    // 1-based vertex ID -> deduplicated list of 1-based edge indices.
    std::unordered_map<int, std::vector<int>> vid_to_edges;
};

VertexClusters BuildVertexClusters(
    const std::vector<EdgeRecord>& edges,
    double eps = 0.01);

// Connected component of edges sharing vertices on a single face containing seed_idx.
// When all face_edges carry a canonical 1-based .index (>= 1), resolves and returns .index;
// otherwise resolves and returns 1-based positions within face_edges.
std::vector<int> FindFaceLoopEdges(
    const std::vector<EdgeRecord>& face_edges,
    int seed_idx,
    double vertex_eps = 0.01);

// =========================================================================
// Edge matching and loop selection slicing
// =========================================================================

MatchResult MatchEdges(
    const EdgeRecord& seed_edge,
    const std::vector<EdgeRecord>& all_edges,
    std::string_view mode,
    const MatchConfig& cfg = MatchConfig{},
    const FaceGeomMap& face_geom_map = FaceGeomMap{});

LoopSliceResult SliceLoopSelection(
    const MatchResult& loop_plan,
    int count_a,
    int count_b);

} // namespace uclc::edge
