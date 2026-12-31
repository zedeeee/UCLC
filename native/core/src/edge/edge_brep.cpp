#include "edge/edge_brep.hpp"

#include <algorithm>
#include <array>
#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <unordered_set>
#include <utility>
#include <vector>

namespace uclc::edge {

namespace {

inline bool IsAsciiSpace(char ch) noexcept {
    return ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' || ch == '\v' || ch == '\f';
}

inline char ToLowerAsciiChar(char ch) noexcept {
    if (ch >= 'A' && ch <= 'Z') {
        return static_cast<char>(ch - 'A' + 'a');
    }
    return ch;
}

inline bool IsAsciiIdentChar(char ch) noexcept {
    return (ch >= 'A' && ch <= 'Z') ||
           (ch >= 'a' && ch <= 'z') ||
           (ch >= '0' && ch <= '9') ||
           ch == '_';
}

inline std::string_view TrimAscii(std::string_view s) noexcept {
    std::size_t start = 0;
    while (start < s.size() && IsAsciiSpace(s[start])) {
        ++start;
    }
    std::size_t end = s.size();
    while (end > start && IsAsciiSpace(s[end - 1])) {
        --end;
    }
    return s.substr(start, end - start);
}

std::string ToLowerAscii(std::string_view s) {
    std::string out;
    out.reserve(s.size());
    for (char ch : s) {
        out.push_back(ToLowerAsciiChar(ch));
    }
    return out;
}

bool EqualsIgnoreCase(std::string_view a, std::string_view b) noexcept {
    if (a.size() != b.size()) {
        return false;
    }
    for (std::size_t i = 0; i < a.size(); ++i) {
        if (ToLowerAsciiChar(a[i]) != ToLowerAsciiChar(b[i])) {
            return false;
        }
    }
    return true;
}

bool StartsWithIgnoreCase(std::string_view s, std::string_view prefix) noexcept {
    if (s.size() < prefix.size()) {
        return false;
    }
    return EqualsIgnoreCase(s.substr(0, prefix.size()), prefix);
}

bool EndsWithIgnoreCase(std::string_view s, std::string_view suffix) noexcept {
    if (s.size() < suffix.size()) {
        return false;
    }
    return EqualsIgnoreCase(s.substr(s.size() - suffix.size()), suffix);
}

std::size_t FindIgnoreCase(std::string_view haystack, std::string_view needle, std::size_t start = 0) noexcept {
    if (needle.empty()) {
        return start <= haystack.size() ? start : std::string_view::npos;
    }
    if (start >= haystack.size() || needle.size() > haystack.size() - start) {
        return std::string_view::npos;
    }
    const std::size_t last = haystack.size() - needle.size();
    const char first_low = ToLowerAsciiChar(needle[0]);
    for (std::size_t i = start; i <= last; ++i) {
        if (ToLowerAsciiChar(haystack[i]) != first_low) {
            continue;
        }
        bool match = true;
        for (std::size_t j = 1; j < needle.size(); ++j) {
            if (ToLowerAsciiChar(haystack[i + j]) != ToLowerAsciiChar(needle[j])) {
                match = false;
                break;
            }
        }
        if (match) {
            return i;
        }
    }
    return std::string_view::npos;
}

std::string StripAsciiWhitespace(std::string_view s) {
    std::string out;
    out.reserve(s.size());
    for (char ch : s) {
        if (!IsAsciiSpace(ch)) {
            out.push_back(ch);
        }
    }
    return out;
}

// Finds first standalone case-insensitive token (preceded by start or non-[A-Za-z0-9_]).
std::size_t FindStandaloneTokenICase(std::string_view s, std::string_view token, std::size_t start = 0) noexcept {
    std::size_t pos = start;
    while (pos < s.size()) {
        const std::size_t found = FindIgnoreCase(s, token, pos);
        if (found == std::string_view::npos) {
            return std::string_view::npos;
        }
        if (found == 0 || !IsAsciiIdentChar(s[found - 1])) {
            return found;
        }
        pos = found + 1;
    }
    return std::string_view::npos;
}

// Detects edge kind:
//   1) \bSelection_(REdge|RSur)\s*:  (case-insensitive)
//   2) (?:^|[^A-Za-z0-9_])(REdge|RSur):\(  (case-insensitive)
std::string DetectEdgeKind(std::string_view s) {
    constexpr std::string_view kSelPrefix = "Selection_";
    constexpr std::string_view kREdge = "REdge";
    constexpr std::string_view kRSur = "RSur";

    std::size_t pos = 0;
    while (pos < s.size()) {
        const std::size_t found = FindStandaloneTokenICase(s, kSelPrefix, pos);
        if (found == std::string_view::npos) {
            break;
        }
        const std::size_t after_prefix = found + kSelPrefix.size();
        const std::string_view rem = s.substr(after_prefix);
        std::size_t kind_len = 0;
        bool is_redge = false;
        if (StartsWithIgnoreCase(rem, kREdge)) {
            kind_len = kREdge.size();
            is_redge = true;
        } else if (StartsWithIgnoreCase(rem, kRSur)) {
            kind_len = kRSur.size();
            is_redge = false;
        }
        if (kind_len > 0) {
            std::size_t q = after_prefix + kind_len;
            while (q < s.size() && IsAsciiSpace(s[q])) {
                ++q;
            }
            if (q < s.size() && s[q] == ':') {
                return is_redge ? "REdge" : "RSur";
            }
        }
        pos = found + 1;
    }

    const std::size_t redge_pos = FindStandaloneTokenICase(s, "REdge:(");
    const std::size_t rsur_pos = FindStandaloneTokenICase(s, "RSur:(");
    if (redge_pos != std::string_view::npos || rsur_pos != std::string_view::npos) {
        if (rsur_pos == std::string_view::npos ||
            (redge_pos != std::string_view::npos && redge_pos < rsur_pos)) {
            return "REdge";
        }
        return "RSur";
    }
    return "Other";
}

bool IsSketchLikeFeature(std::string_view fname) noexcept {
    static constexpr std::array<std::string_view, 6> kPrefixes = {
        "Sketch", "Profile", "Axis", "Plane", "Point", "Line"
    };
    for (std::string_view kw : kPrefixes) {
        if (StartsWithIgnoreCase(fname, kw)) {
            if (fname.size() == kw.size() || !IsAsciiIdentChar(fname[kw.size()])) {
                return true;
            }
        }
    }
    return false;
}

std::optional<std::string> LookupMapCI(
    const std::unordered_map<std::string, std::string>& m,
    std::string_view key
) {
    const std::string_view trimmed = TrimAscii(key);
    if (trimmed.empty()) {
        return std::nullopt;
    }
    if (auto it = m.find(std::string(trimmed)); it != m.end()) {
        return it->second;
    }
    for (const auto& [k, v] : m) {
        if (EqualsIgnoreCase(TrimAscii(k), trimmed)) {
            return v;
        }
    }
    return std::nullopt;
}

int FindSolidBodyByToken(const std::vector<SolidBodyDescriptor>& solid_bodies, std::uint64_t token) noexcept {
    if (token == 0) {
        return -1;
    }
    for (std::size_t i = 0; i < solid_bodies.size(); ++i) {
        if (solid_bodies[i].token != 0 && solid_bodies[i].token == token) {
            return static_cast<int>(i);
        }
    }
    return -1;
}

int FindSolidBodyByName(const std::vector<SolidBodyDescriptor>& solid_bodies, std::string_view name) noexcept {
    const std::string_view trimmed = TrimAscii(name);
    if (trimmed.empty()) {
        return -1;
    }
    for (std::size_t i = 0; i < solid_bodies.size(); ++i) {
        const std::string_view bname = TrimAscii(solid_bodies[i].name);
        if (!bname.empty() && EqualsIgnoreCase(bname, trimmed)) {
            return static_cast<int>(i);
        }
    }
    return -1;
}

bool IsHybridBodyType(std::string_view type_name) noexcept {
    const std::string_view t = TrimAscii(type_name);
    return EqualsIgnoreCase(t, "HybridBody") || EqualsIgnoreCase(t, "OrderedGeometricalSet");
}

bool IsRootBoundaryType(std::string_view type_name) noexcept {
    const std::string_view t = TrimAscii(type_name);
    return EqualsIgnoreCase(t, "Part") ||
           EqualsIgnoreCase(t, "PartDocument") ||
           EqualsIgnoreCase(t, "Application");
}

int ClimbBooleanParent(
    const std::vector<SolidBodyDescriptor>& solid_bodies,
    int start_idx,
    const OwnershipProbeInput& input
) {
    if (start_idx < 0 || static_cast<std::size_t>(start_idx) >= solid_bodies.size()) {
        return -1;
    }
    if (!solid_bodies[static_cast<std::size_t>(start_idx)].in_boolean_operation) {
        return start_idx;
    }

    int best_idx = start_idx;
    std::string cur_key = solid_bodies[static_cast<std::size_t>(start_idx)].name;
    std::unordered_set<std::string> visited;

    for (int depth = 0; depth < 24; ++depth) {
        const std::string low_key = ToLowerAscii(TrimAscii(cur_key));
        if (low_key.empty() || !visited.insert(low_key).second) {
            break;
        }
        const auto parent_opt = LookupMapCI(input.boolean_child_to_parent_body, cur_key);
        if (!parent_opt.has_value()) {
            break;
        }
        const std::string_view next_sv = TrimAscii(*parent_opt);
        if (next_sv.empty()) {
            break;
        }
        const int next_body_idx = FindSolidBodyByName(solid_bodies, next_sv);
        if (next_body_idx >= 0) {
            best_idx = next_body_idx;
            if (!solid_bodies[static_cast<std::size_t>(next_body_idx)].in_boolean_operation) {
                return next_body_idx;
            }
            cur_key = solid_bodies[static_cast<std::size_t>(next_body_idx)].name;
        } else {
            // Intermediate boolean feature node (e.g. Assemble.1 / Add.1); keep climbing.
            cur_key = std::string(next_sv);
        }
    }
    return best_idx;
}

int ResolveMappedTargetToSolidBody(
    const std::vector<SolidBodyDescriptor>& solid_bodies,
    std::string_view mapped_name,
    const OwnershipProbeInput& input
) {
    const std::string_view trimmed = TrimAscii(mapped_name);
    if (trimmed.empty()) {
        return -1;
    }
    const int direct = FindSolidBodyByName(solid_bodies, trimmed);
    if (direct >= 0) {
        return ClimbBooleanParent(solid_bodies, direct, input);
    }

    // If mapped_name is an intermediate boolean node, climb until a solid body is reached.
    std::string cur_key(trimmed);
    std::unordered_set<std::string> visited;
    for (int depth = 0; depth < 24; ++depth) {
        const std::string low_key = ToLowerAscii(TrimAscii(cur_key));
        if (low_key.empty() || !visited.insert(low_key).second) {
            break;
        }
        const auto parent_opt = LookupMapCI(input.boolean_child_to_parent_body, cur_key);
        if (!parent_opt.has_value()) {
            break;
        }
        const std::string_view next_sv = TrimAscii(*parent_opt);
        if (next_sv.empty()) {
            break;
        }
        const int next_body_idx = FindSolidBodyByName(solid_bodies, next_sv);
        if (next_body_idx >= 0) {
            return ClimbBooleanParent(solid_bodies, next_body_idx, input);
        }
        cur_key = std::string(next_sv);
    }
    return -1;
}

int ResolveFeatureToSolidBody(
    const std::vector<SolidBodyDescriptor>& solid_bodies,
    std::string_view feature_name,
    const OwnershipProbeInput& input
) {
    const std::string_view feat = TrimAscii(feature_name);
    if (feat.empty()) {
        return -1;
    }

    // 1) Explicit feature -> body mapping (mirrors part.FindObjectByName -> parent climb).
    if (const auto mapped = LookupMapCI(input.feature_to_body_name, feat); mapped.has_value()) {
        return ResolveMappedTargetToSolidBody(solid_bodies, *mapped, input);
    }

    // 2) Fallback to SolidBodyDescriptor::shape_names (strictly solid bodies only).
    int resolved_idx = -1;
    for (std::size_t i = 0; i < solid_bodies.size(); ++i) {
        for (const std::string& shape_name : solid_bodies[i].shape_names) {
            if (EqualsIgnoreCase(TrimAscii(shape_name), feat)) {
                const int top_idx = ClimbBooleanParent(solid_bodies, static_cast<int>(i), input);
                if (top_idx < 0) {
                    continue;
                }
                if (resolved_idx < 0) {
                    resolved_idx = top_idx;
                } else if (resolved_idx != top_idx) {
                    // Ambiguous shape ownership across multiple top-level solid bodies.
                    return -1;
                }
                break;
            }
        }
    }
    return resolved_idx;
}

OwningBodyInfo MakeResolvedInfo(
    const SolidBodyDescriptor& body,
    std::string result_tag,
    std::string match_tier
) {
    OwningBodyInfo info;
    info.resolved = true;
    info.name = body.name;
    info.result_tag = std::move(result_tag);
    info.match_tier = std::move(match_tier);
    info.body_token = body.token;
    return info;
}

} // namespace

std::size_t FindMatchingParen(std::string_view s, std::size_t open_pos) noexcept {
    if (open_pos >= s.size() || s[open_pos] != '(') {
        return std::string_view::npos;
    }
    int depth = 0;
    for (std::size_t i = open_pos; i < s.size(); ++i) {
        const char ch = s[i];
        if (ch == '(') {
            ++depth;
        } else if (ch == ')') {
            --depth;
            if (depth == 0) {
                return i;
            }
        }
    }
    return std::string_view::npos;
}

std::string ExtractFaceKey(std::string_view fragment) {
    const std::size_t bp = FindIgnoreCase(fragment, "Brp:(");
    if (bp != std::string_view::npos) {
        const std::size_t open_pos = bp + 4;
        const std::size_t close_pos = FindMatchingParen(fragment, open_pos);
        if (close_pos != std::string_view::npos) {
            return StripAsciiWhitespace(fragment.substr(bp, close_pos - bp + 1));
        }
    }
    return StripAsciiWhitespace(fragment);
}

BRepParseResult ParseBRepDisplayName(std::string_view display_name) {
    BRepParseResult res;
    res.edge_kind = DetectEdgeKind(display_name);

    const std::size_t edge_pos = FindStandaloneTokenICase(display_name, "Edge:(");
    if (edge_pos == std::string_view::npos) {
        return res;
    }

    const std::size_t open_pos = edge_pos + 5;
    const std::size_t close_pos = FindMatchingParen(display_name, open_pos);
    const std::string_view content =
        (close_pos == std::string_view::npos)
            ? display_name.substr(open_pos + 1)
            : display_name.substr(open_pos + 1, close_pos - open_pos - 1);

    std::size_t i = 0;
    int depth = 0;
    while (i < content.size()) {
        const char ch = content[i];
        if (ch == '(') {
            ++depth;
            ++i;
            continue;
        }
        if (ch == ')') {
            --depth;
            ++i;
            continue;
        }
        if (depth == 0 &&
            content.size() - i >= 6 &&
            (i == 0 || !IsAsciiIdentChar(content[i - 1])) &&
            EqualsIgnoreCase(content.substr(i, 6), "Face:(")) {
            const std::size_t f_open = i + 5;
            const std::size_t f_close = FindMatchingParen(content, f_open);
            if (f_close == std::string_view::npos) {
                break;
            }
            const std::string_view frag = content.substr(i, f_close - i + 1);
            res.faces.emplace_back(frag);
            res.face_keys.push_back(ExtractFaceKey(frag));
            i = f_close + 1;
            continue;
        }
        ++i;
    }
    return res;
}

BRepFeatureCandidates ExtractBRepFeatureCandidates(std::string_view display_name) {
    BRepFeatureCandidates res;
    if (display_name.empty()) {
        return res;
    }

    std::string_view tail;
    if (const std::size_t edge_pos = FindStandaloneTokenICase(display_name, "Edge:(");
        edge_pos != std::string_view::npos) {
        const std::size_t close_pos = FindMatchingParen(display_name, edge_pos + 5);
        if (close_pos != std::string_view::npos) {
            tail = display_name.substr(close_pos + 1);
        }
    }
    if (tail.empty()) {
        if (const std::size_t face_pos = FindStandaloneTokenICase(display_name, "Face:(");
            face_pos != std::string_view::npos) {
            const std::size_t close_pos = FindMatchingParen(display_name, face_pos + 5);
            if (close_pos != std::string_view::npos) {
                tail = display_name.substr(close_pos + 1);
            }
        }
    }

    constexpr std::string_view kResultSuffix = "_ResultOUT";
    if (!tail.empty()) {
        std::size_t search_pos = 0;
        while (search_pos < tail.size()) {
            const std::size_t semi = tail.find(';', search_pos);
            if (semi == std::string_view::npos) {
                break;
            }
            std::size_t tok_end = semi + 1;
            while (tok_end < tail.size()) {
                const char c = tail[tok_end];
                if (c == ';' || c == '(' || c == ')' || IsAsciiSpace(c)) {
                    break;
                }
                ++tok_end;
            }
            const bool valid_boundary =
                (tok_end == tail.size() || tail[tok_end] == ';' || tail[tok_end] == ')');
            if (valid_boundary && tok_end > semi + 1) {
                const std::string_view token = tail.substr(semi + 1, tok_end - (semi + 1));
                if (token.size() > kResultSuffix.size() && EndsWithIgnoreCase(token, kResultSuffix)) {
                    const std::string_view feat =
                        TrimAscii(token.substr(0, token.size() - kResultSuffix.size()));
                    if (!feat.empty()) {
                        res.result_feat = std::string(feat);
                        res.result_tag = res.result_feat + "_ResultOUT";
                        break;
                    }
                }
            }
            search_pos = semi + 1;
        }
    }

    std::vector<std::string> non_sketch;
    std::vector<std::string> sketch_like;
    std::unordered_set<std::string> seen;

    std::size_t pos = 0;
    while (pos < display_name.size()) {
        const std::size_t m = FindIgnoreCase(display_name, "Brp:(", pos);
        if (m == std::string_view::npos) {
            break;
        }
        pos = m + 1;

        std::size_t start = m + 5;
        while (start < display_name.size() && IsAsciiSpace(display_name[start])) {
            ++start;
        }
        std::size_t end = start;
        while (end < display_name.size()) {
            const char c = display_name[end];
            if (c == ';' || c == '(' || c == ')' || IsAsciiSpace(c)) {
                break;
            }
            ++end;
        }
        std::string_view fname = TrimAscii(display_name.substr(start, end - start));
        if (EndsWithIgnoreCase(fname, kResultSuffix)) {
            fname = TrimAscii(fname.substr(0, fname.size() - kResultSuffix.size()));
        }
        if (fname.empty()) {
            continue;
        }
        std::string fname_str(fname);
        if (!seen.insert(fname_str).second) {
            continue;
        }
        if (IsSketchLikeFeature(fname_str)) {
            sketch_like.push_back(std::move(fname_str));
        } else {
            non_sketch.push_back(std::move(fname_str));
        }
    }

    res.brp_features.reserve(non_sketch.size() + sketch_like.size());
    for (std::string& f : non_sketch) {
        res.brp_features.push_back(std::move(f));
    }
    for (std::string& f : sketch_like) {
        res.brp_features.push_back(std::move(f));
    }
    return res;
}

bool IsExcludedEdgeDisplayName(std::string_view dn) noexcept {
    return FindIgnoreCase(dn, "Selection_WireREdge:") != std::string_view::npos ||
           FindIgnoreCase(dn, "BorderREdge") != std::string_view::npos ||
           FindIgnoreCase(dn, "BEdge:") != std::string_view::npos;
}

bool IsSolidEdgeType(std::string_view edge_type) noexcept {
    return FindIgnoreCase(edge_type, "TriDimFeatEdge") != std::string_view::npos;
}

bool IsBodyTypeName(std::string_view type_name) noexcept {
    const std::string_view t = TrimAscii(type_name);
    if (t.empty()) {
        return false;
    }
    return EqualsIgnoreCase(t, "Body") ||
           EqualsIgnoreCase(t, "HybridBody") ||
           EqualsIgnoreCase(t, "OrderedGeometricalSet");
}

void PopulateEdgeBRepFields(EdgeRecord& rec) {
    BRepParseResult parsed = ParseBRepDisplayName(rec.display_name);
    rec.edge_kind = std::move(parsed.edge_kind);
    rec.faces = std::move(parsed.faces);
    rec.face_keys = std::move(parsed.face_keys);
    if (rec.result_tag.empty()) {
        BRepFeatureCandidates cand = ExtractBRepFeatureCandidates(rec.display_name);
        rec.result_tag = std::move(cand.result_tag);
    }
}

std::string BuildRawDisplayNameSignature(const std::vector<std::string>& display_names) {
    if (display_names.empty()) {
        return {};
    }
    for (const std::string& dn : display_names) {
        if (dn.empty()) {
            return {};
        }
    }

    std::vector<std::string> sorted = display_names;
    std::sort(sorted.begin(), sorted.end());

    std::size_t total_len = 16;
    for (const std::string& dn : sorted) {
        total_len += dn.size() + 1;
    }
    std::string out;
    out.reserve(total_len);
    out.push_back('n');
    out += std::to_string(sorted.size());
    out.push_back(':');
    for (std::size_t i = 0; i < sorted.size(); ++i) {
        if (i > 0) {
            out.push_back('|');
        }
        out += sorted[i];
    }
    return out;
}

OwningBodyInfo ResolveOwningSolidBody(
    const std::vector<SolidBodyDescriptor>& solid_bodies,
    const OwnershipProbeInput& input
) {
    if (solid_bodies.empty()) {
        return {};
    }

    const BRepFeatureCandidates cand = ExtractBRepFeatureCandidates(input.display_name);

    // Tier 1: Outer <Feat>_ResultOUT
    if (!cand.result_feat.empty()) {
        const int idx = ResolveFeatureToSolidBody(solid_bodies, cand.result_feat, input);
        if (idx >= 0 && !TrimAscii(solid_bodies[static_cast<std::size_t>(idx)].name).empty()) {
            return MakeResolvedInfo(
                solid_bodies[static_cast<std::size_t>(idx)],
                cand.result_tag,
                "result_out"
            );
        }
    }

    // Tier 2: Inner Brp:(<Feat>;...) features (non-sketch first)
    for (const std::string& fname : cand.brp_features) {
        if (fname.empty()) {
            continue;
        }
        const int idx = ResolveFeatureToSolidBody(solid_bodies, fname, input);
        if (idx >= 0 && !TrimAscii(solid_bodies[static_cast<std::size_t>(idx)].name).empty()) {
            return MakeResolvedInfo(
                solid_bodies[static_cast<std::size_t>(idx)],
                cand.result_tag,
                "brp_feature"
            );
        }
    }

    // Tier 3: COM .Parent chain walk (strictly solid_bodies only, max 24 hops, cycle-guarded)
    const std::size_t chain_len = std::max({
        input.parent_chain_names.size(),
        input.parent_chain_types.size(),
        input.parent_chain_tokens.size()
    });
    if (chain_len > 0) {
        const std::size_t limit = std::min<std::size_t>(chain_len, 24);
        std::unordered_set<std::uint64_t> seen_tokens;
        int best_body_idx = -1;

        for (std::size_t i = 0; i < limit; ++i) {
            const std::string_view name =
                (i < input.parent_chain_names.size()) ? TrimAscii(input.parent_chain_names[i]) : std::string_view{};
            const std::string_view type =
                (i < input.parent_chain_types.size()) ? TrimAscii(input.parent_chain_types[i]) : std::string_view{};
            const std::uint64_t token =
                (i < input.parent_chain_tokens.size()) ? input.parent_chain_tokens[i] : 0;

            if (token != 0 && !seen_tokens.insert(token).second) {
                break;
            }
            if (!type.empty() && IsRootBoundaryType(type)) {
                break;
            }
            // Strictly exclude HybridBody / OrderedGeometricalSet nodes.
            if (!type.empty() && IsHybridBodyType(type)) {
                continue;
            }

            int matched_idx = FindSolidBodyByToken(solid_bodies, token);
            if (matched_idx < 0 && !name.empty()) {
                matched_idx = FindSolidBodyByName(solid_bodies, name);
            }
            if (matched_idx >= 0) {
                best_body_idx = matched_idx;
                if (!solid_bodies[static_cast<std::size_t>(matched_idx)].in_boolean_operation) {
                    if (!TrimAscii(solid_bodies[static_cast<std::size_t>(matched_idx)].name).empty()) {
                        return MakeResolvedInfo(
                            solid_bodies[static_cast<std::size_t>(matched_idx)],
                            cand.result_tag,
                            "com_parent"
                        );
                    }
                }
            }
        }

        if (best_body_idx >= 0) {
            const int climbed = ClimbBooleanParent(solid_bodies, best_body_idx, input);
            if (climbed >= 0 && !TrimAscii(solid_bodies[static_cast<std::size_t>(climbed)].name).empty()) {
                return MakeResolvedInfo(
                    solid_bodies[static_cast<std::size_t>(climbed)],
                    cand.result_tag,
                    "com_parent"
                );
            }
        }
    }

    // Tier 4: Strict single-body fallback ONLY when part.Bodies.Count == 1.
    // NEVER fall back to MainBody or InWorkObject on multi-body ambiguity.
    if (solid_bodies.size() == 1 && !TrimAscii(solid_bodies[0].name).empty()) {
        return MakeResolvedInfo(
            solid_bodies[0],
            cand.result_tag,
            "single_body_fallback"
        );
    }

    return {};
}

} // namespace uclc::edge
