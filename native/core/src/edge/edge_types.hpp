#pragma once

#include <cstdint>
#include <optional>
#include <string>
#include <unordered_map>
#include <vector>

namespace uclc::edge {

struct Vec3 {
    double x = 0.0;
    double y = 0.0;
    double z = 0.0;
};

struct FaceGeom {
    std::string kind; // "plane" | "cylinder" | "sphere" | "cone" | ""
    Vec3 normal{};
    Vec3 origin{};
    Vec3 axis{};
    Vec3 center{};
    bool has_normal = false;
    bool has_origin = false;
    bool has_axis = false;
    bool has_center = false;
    std::optional<double> half_angle_deg;
};

using FaceGeomMap = std::unordered_map<std::string, FaceGeom>;

struct BRepParseResult {
    std::string edge_kind = "Other"; // "REdge" | "RSur" | "Other"
    std::vector<std::string> faces;
    std::vector<std::string> face_keys;
};

struct BRepFeatureCandidates {
    std::string result_feat;
    std::string result_tag;
    std::vector<std::string> brp_features;
};

struct EdgeRecord {
    int index = 0; // 1-based canonical index matching legacy AHK EdgeGeometry
    std::string display_name;
    std::string edge_kind = "Other"; // "REdge" | "RSur" | "Other"
    std::string edge_type;           // e.g. "TriDimFeatEdge"
    std::string body_key;
    std::string result_tag;
    std::vector<std::string> faces;
    std::vector<std::string> face_keys;

    bool is_line = false;
    bool is_circle = false;
    bool points_ok = false;
    bool measured = false;

    double len = 0.0;
    double radius = 0.0;
    Vec3 dir{};
    Vec3 axis{};
    Vec3 start{};
    Vec3 mid{};
    Vec3 end{};
    Vec3 center{};

    bool has_dir = false;
    bool has_axis = false;
    bool has_start = false;
    bool has_mid = false;
    bool has_end = false;
    bool has_center = false;

    std::uint64_t ref_token = 0;
};

enum class Sharpness {
    Sharp,
    Smooth,
    Unknown
};

inline const char* SharpnessToString(Sharpness s) noexcept {
    switch (s) {
        case Sharpness::Sharp: return "sharp";
        case Sharpness::Smooth: return "smooth";
        case Sharpness::Unknown: return "unknown";
    }
    return "unknown";
}

struct EndTangents {
    Vec3 start_out{};
    Vec3 end_out{};
};

struct BfsResult {
    std::vector<int> indices; // 1-based edge indices
    bool reached_cap = false;
    int hops_used = 0;
};

struct MatchConfig {
    double strict_dir_tol_deg = 0.1;
    double strict_len_tol_mm = 0.01;
    double angle_tol_deg = 5.0;
    double len_tol_mm = 0.1;
    double sharp_angle_tol_deg = 5.0;
    bool keep_unknown_sharp = true;
    bool filter_tangent = true;
    double vertex_eps = 0.01;
    int max_steps = 10000;
    double tie_tol = 0.01;
    double ring_dir_tol_deg = 1.0;
    int max_faces = 10000;
    int max_edges = 2500;
    double max_ms = 3500.0;
};

struct MatchResult {
    bool ok = false;
    std::string mode;
    int seed_idx = 0;
    std::vector<int> matched_indices; // 1-based, seed_idx first
    std::vector<int> chain_a;
    std::vector<int> chain_b;
    bool is_closed = false;
    std::string stop_a;
    std::string stop_b;
    std::string stop_reason;
    int count_a = 0;
    int count_b = 0;
    int unknown_count = 0;
    std::string message;
};

struct LoopSliceResult {
    bool ok = false;
    std::vector<int> matched_indices;
    int count_a = 0;
    int count_b = 0;
    int max_a = 0;
    int max_b = 0;
    bool can_dec_a = false;
    bool can_inc_a = false;
    bool can_dec_b = false;
    bool can_inc_b = false;
    bool is_closed = false;
    std::string stop_a;
    std::string stop_b;
};

struct OwningBodyInfo {
    bool resolved = false;
    std::string name;
    std::string result_tag;
    std::string match_tier;
    std::uint64_t body_token = 0;
};

struct SelectionSnapshot {
    bool ok = false;
    std::string reason;
    std::string doc_name;
    std::string wb_id;
    bool is_part_design = false;
    int count = 0;
    std::vector<EdgeRecord> all_edges;
    bool is_single_edge = false;
    std::optional<EdgeRecord> seed;
    bool is_dialog_mode = false;
    std::string raw_dn_sig;
    bool reused = false;
};

struct ScanResult {
    bool ok = false;
    std::string reason;
    std::string message;
    std::string scope = "body";
    std::vector<EdgeRecord> edges;
    bool truncated = false;
    double elapsed_ms = 0.0;
    bool from_cache = false;
    int total_seen = 0;
    std::string body_key;
    bool fused = false;
};

struct ApplySelectionResult {
    bool ok = false;
    int applied_count = 0;
    int requested_count = 0;
    std::string reason;
    std::string message;
};

} // namespace uclc::edge
