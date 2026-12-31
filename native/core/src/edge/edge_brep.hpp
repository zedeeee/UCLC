#pragma once

#include "edge/edge_types.hpp"

#include <cstddef>
#include <cstdint>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>

namespace uclc::edge {

struct SolidBodyDescriptor {
    std::string name;
    std::uint64_t token = 0;
    bool in_boolean_operation = false;
    std::vector<std::string> shape_names;
    std::vector<std::string> hybrid_body_names_ignored;
};

struct OwnershipProbeInput {
    std::string display_name;
    std::vector<std::string> parent_chain_names;
    std::vector<std::string> parent_chain_types;
    std::vector<std::uint64_t> parent_chain_tokens;
    std::unordered_map<std::string, std::string> feature_to_body_name;
    std::unordered_map<std::string, std::string> boolean_child_to_parent_body;
};

// Finds the closing ')' matching '(' at open_pos, or std::string_view::npos.
std::size_t FindMatchingParen(std::string_view s, std::size_t open_pos) noexcept;

// Extracts balanced Brp:(...) core with whitespace stripped, else whole fragment stripped.
std::string ExtractFaceKey(std::string_view fragment);

// Parses B-Rep display name into edge_kind ("REdge"|"RSur"|"Other"), faces, and face_keys.
BRepParseResult ParseBRepDisplayName(std::string_view display_name);

// Extracts outer <Feat>_ResultOUT and deduplicated Brp:(<Feat>;...) candidates
// (non-sketch features ordered before Sketch|Profile|Axis|Plane|Point|Line).
BRepFeatureCandidates ExtractBRepFeatureCandidates(std::string_view display_name);

// Case-insensitive exclusion check for Selection_WireREdge:, BorderREdge, BEdge:.
bool IsExcludedEdgeDisplayName(std::string_view dn) noexcept;

// Returns true iff edge_type represents a 3D solid edge (contains TriDimFeatEdge).
bool IsSolidEdgeType(std::string_view edge_type) noexcept;

// Matches legacy CatiaEdgeBrep._IsBodyTypeName (Body|HybridBody|OrderedGeometricalSet).
bool IsBodyTypeName(std::string_view type_name) noexcept;

// Populates edge_kind, faces, face_keys, and result_tag (only if currently empty).
void PopulateEdgeBRepFields(EdgeRecord& rec);

// Builds "n<count>:<sorted_joined_by_|>" (case-sensitive ordinal sort).
// Returns empty string if display_names is empty or any element is empty.
std::string BuildRawDisplayNameSignature(const std::vector<std::string>& display_names);

// Pure 4-tier solid body ownership resolver matching CatiaEdgeBrep._ResolveOwningSolidBody:
//   1) result_out    : outer <Feat>_ResultOUT -> top-level solid body (with boolean climb)
//   2) brp_feature   : inner Brp:(<Feat>;...) -> top-level solid body (with boolean climb)
//   3) com_parent    : parent chain walk matching strictly solid_bodies (never HybridBodies)
//   4) single_body_fallback : only when solid_bodies.size() == 1; ambiguous multi-body -> unresolved
OwningBodyInfo ResolveOwningSolidBody(
    const std::vector<SolidBodyDescriptor>& solid_bodies,
    const OwnershipProbeInput& input
);

} // namespace uclc::edge
