#include "edge/edge_geometry.hpp"

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <string>
#include <string_view>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

namespace uclc::edge {

namespace {

bool IsFiniteVec3(const Vec3& v) noexcept {
    return std::isfinite(v.x) && std::isfinite(v.y) && std::isfinite(v.z);
}

char AsciiLower(char ch) noexcept {
    if (ch >= 'A' && ch <= 'Z') {
        return static_cast<char>(ch - 'A' + 'a');
    }
    return ch;
}

bool IsAsciiSpace(char ch) noexcept {
    return ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' || ch == '\v' || ch == '\f';
}

bool IsAsciiIdentChar(char ch) noexcept {
    return (ch >= 'A' && ch <= 'Z') ||
           (ch >= 'a' && ch <= 'z') ||
           (ch >= '0' && ch <= '9') ||
           ch == '_';
}

std::string LowerTrimmed(std::string_view sv) {
    std::size_t begin = 0u;
    std::size_t end = sv.size();
    while (begin < end && IsAsciiSpace(sv[begin])) {
        ++begin;
    }
    while (end > begin && IsAsciiSpace(sv[end - 1u])) {
        --end;
    }
    std::string out;
    out.reserve(end - begin);
    for (std::size_t i = begin; i < end; ++i) {
        out.push_back(AsciiLower(sv[i]));
    }
    return out;
}

bool ContainsInsensitive(std::string_view haystack, std::string_view needle) noexcept {
    if (needle.empty()) {
        return true;
    }
    if (needle.size() > haystack.size()) {
        return false;
    }
    const std::size_t last = haystack.size() - needle.size();
    for (std::size_t i = 0u; i <= last; ++i) {
        bool match = true;
        for (std::size_t j = 0u; j < needle.size(); ++j) {
            if (AsciiLower(haystack[i + j]) != AsciiLower(needle[j])) {
                match = false;
                break;
            }
        }
        if (match) {
            return true;
        }
    }
    return false;
}

std::size_t FindInsensitive(std::string_view haystack, std::string_view needle, std::size_t start = 0u) noexcept {
    if (needle.empty()) {
        return start <= haystack.size() ? start : std::string_view::npos;
    }
    if (start > haystack.size() || needle.size() > haystack.size() - start) {
        return std::string_view::npos;
    }
    const std::size_t last = haystack.size() - needle.size();
    for (std::size_t i = start; i <= last; ++i) {
        bool match = true;
        for (std::size_t j = 0u; j < needle.size(); ++j) {
            if (AsciiLower(haystack[i + j]) != AsciiLower(needle[j])) {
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

std::size_t FindMatchingParen(std::string_view s, std::size_t open_pos) noexcept {
    if (open_pos >= s.size() || s[open_pos] != '(') {
        return std::string_view::npos;
    }
    int depth = 0;
    for (std::size_t i = open_pos; i < s.size(); ++i) {
        if (s[i] == '(') {
            ++depth;
        } else if (s[i] == ')') {
            --depth;
            if (depth == 0) {
                return i;
            }
        }
    }
    return std::string_view::npos;
}

std::string StripWhitespace(std::string_view s) {
    std::string out;
    out.reserve(s.size());
    for (char ch : s) {
        if (!IsAsciiSpace(ch)) {
            out.push_back(ch);
        }
    }
    return out;
}

std::string ExtractFaceKeyFromFragment(std::string_view frag) {
    const std::size_t bp = FindInsensitive(frag, "Brp:(");
    if (bp != std::string_view::npos) {
        const std::size_t open_pos = bp + 4u;
        const std::size_t close_pos = FindMatchingParen(frag, open_pos);
        if (close_pos != std::string_view::npos) {
            return StripWhitespace(frag.substr(bp, close_pos - bp + 1u));
        }
    }
    return StripWhitespace(frag);
}

// Private fallback parser matching EdgeGeometry.ParseBRepDisplayName (Edge:( -> Face:( -> Brp:().
std::vector<std::string> ExtractFaceKeysFromDisplayName(std::string_view display_name) {
    std::vector<std::string> keys;
    if (display_name.empty()) {
        return keys;
    }

    // Match standalone Edge:( token, avoiding Selection_REdge:( or BorderREdge:(.
    std::size_t edge_pos = std::string_view::npos;
    std::size_t search_from = 0u;
    while (search_from < display_name.size()) {
        const std::size_t pos = FindInsensitive(display_name, "Edge:(", search_from);
        if (pos == std::string_view::npos) {
            break;
        }
        if (pos == 0u || !IsAsciiIdentChar(display_name[pos - 1u])) {
            edge_pos = pos;
            break;
        }
        search_from = pos + 1u;
    }
    if (edge_pos == std::string_view::npos) {
        return keys;
    }

    const std::size_t open_pos = edge_pos + 5u;
    const std::size_t close_pos = FindMatchingParen(display_name, open_pos);
    const std::string_view content =
        (close_pos == std::string_view::npos)
            ? display_name.substr(open_pos + 1u)
            : display_name.substr(open_pos + 1u, close_pos - open_pos - 1u);

    std::size_t i = 0u;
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
        if (depth == 0 && content.substr(i, 6u) == "Face:(") {
            const std::size_t f_open = i + 5u;
            const std::size_t f_close = FindMatchingParen(content, f_open);
            if (f_close == std::string_view::npos) {
                break;
            }
            const std::string_view frag = content.substr(i, f_close - i + 1u);
            keys.push_back(ExtractFaceKeyFromFragment(frag));
            i = f_close + 1u;
            continue;
        }
        ++i;
    }
    return keys;
}

std::vector<std::string> EnsureFaceKeys(const EdgeRecord& edge_rec) {
    if (!edge_rec.face_keys.empty()) {
        return edge_rec.face_keys;
    }
    if (edge_rec.display_name.empty()) {
        return {};
    }
    return ExtractFaceKeysFromDisplayName(edge_rec.display_name);
}

bool HasValidEndpoints(const EdgeRecord& edge_rec) noexcept {
    if (!edge_rec.points_ok) {
        return false;
    }
    if (!edge_rec.has_start || !edge_rec.has_end) {
        return false;
    }
    if (!IsFiniteVec3(edge_rec.start) || !IsFiniteVec3(edge_rec.end)) {
        return false;
    }
    const bool zero0 = (std::abs(edge_rec.start.x) <= kEps &&
                        std::abs(edge_rec.start.y) <= kEps &&
                        std::abs(edge_rec.start.z) <= kEps);
    const bool zero2 = (std::abs(edge_rec.end.x) <= kEps &&
                        std::abs(edge_rec.end.y) <= kEps &&
                        std::abs(edge_rec.end.z) <= kEps);
    if (zero0 && zero2) {
        return false;
    }
    return true;
}

struct ExclusionCheck {
    bool excluded = false;
    bool is_unknown = false;
    std::string reason; // "border" | "smooth" | "unknown" | "sharp"
};

ExclusionCheck IsExcludedNonSharpEdge(
    const EdgeRecord& edge_rec,
    const FaceGeomMap& face_geom_map,
    double sharp_tol_deg,
    bool keep_unknown_sharp) {
    if (ContainsInsensitive(edge_rec.display_name, "BorderREdge") ||
        ContainsInsensitive(edge_rec.display_name, "BEdge:")) {
        return {true, false, "border"};
    }
    if (EnsureFaceKeys(edge_rec).size() < 2u) {
        return {true, false, "border"};
    }
    const Sharpness cls = ClassifySharpness(edge_rec, face_geom_map, sharp_tol_deg);
    if (cls == Sharpness::Smooth) {
        return {true, false, "smooth"};
    }
    if (cls == Sharpness::Unknown) {
        return {!keep_unknown_sharp, true, "unknown"};
    }
    return {false, false, "sharp"};
}

Vec3 EdgeDir(const EdgeRecord& edge_rec) noexcept {
    if (edge_rec.has_dir) {
        const Vec3 u = VecNormalize(edge_rec.dir);
        if (VecLen(u) > kEps) {
            return u;
        }
    }
    if (edge_rec.has_start && edge_rec.has_end) {
        const Vec3 u = VecNormalize(VecSub(edge_rec.end, edge_rec.start));
        if (VecLen(u) > kEps) {
            return u;
        }
    }
    if (edge_rec.has_axis) {
        return VecNormalize(edge_rec.axis);
    }
    return Vec3{0.0, 0.0, 0.0};
}

double EdgeLen(const EdgeRecord& edge_rec) noexcept {
    if (std::isfinite(edge_rec.len) && edge_rec.len > 0.0) {
        return edge_rec.len;
    }
    if (edge_rec.has_start && edge_rec.has_end) {
        return Dist(edge_rec.start, edge_rec.end);
    }
    return 0.0;
}

Vec3 EdgeAxis(const EdgeRecord& edge_rec) noexcept {
    if (!edge_rec.has_axis) {
        return Vec3{0.0, 0.0, 0.0};
    }
    return VecNormalize(edge_rec.axis);
}

int EdgeIndex(const EdgeRecord& seed_edge, const std::vector<EdgeRecord>& all_edges) noexcept {
    const int n = static_cast<int>(all_edges.size());
    if (n > 0) {
        // 1. Exact pointer match
        for (int i = 0; i < n; ++i) {
            if (&all_edges[static_cast<std::size_t>(i)] == &seed_edge) {
                return i + 1;
            }
        }
        // 2. Non-zero COM reference token match
        if (seed_edge.ref_token != 0u) {
            for (int i = 0; i < n; ++i) {
                if (all_edges[static_cast<std::size_t>(i)].ref_token == seed_edge.ref_token) {
                    return i + 1;
                }
            }
        }
        // 3. DisplayName match
        if (!seed_edge.display_name.empty()) {
            for (int i = 0; i < n; ++i) {
                if (all_edges[static_cast<std::size_t>(i)].display_name == seed_edge.display_name) {
                    return i + 1;
                }
            }
        }
        // 4. Geometric signature fallback (start/end forward or reversed + length)
        if (seed_edge.has_start && seed_edge.has_end) {
            const double slen = EdgeLen(seed_edge);
            for (int i = 0; i < n; ++i) {
                const EdgeRecord& e = all_edges[static_cast<std::size_t>(i)];
                if (!e.has_start || !e.has_end) {
                    continue;
                }
                if (std::abs(EdgeLen(e) - slen) > 0.05) {
                    continue;
                }
                const bool same_dir =
                    (DistSq(seed_edge.start, e.start) <= 1.0e-4 &&
                     DistSq(seed_edge.end, e.end) <= 1.0e-4);
                const bool rev_dir =
                    (DistSq(seed_edge.start, e.end) <= 1.0e-4 &&
                     DistSq(seed_edge.end, e.start) <= 1.0e-4);
                if (same_dir || rev_dir) {
                    return i + 1;
                }
            }
        }
    }
    if (seed_edge.index >= 1 && (n == 0 || seed_edge.index <= n)) {
        return seed_edge.index;
    }
    return 0;
}

struct CellKey {
    std::int64_t x = 0;
    std::int64_t y = 0;
    std::int64_t z = 0;

    bool operator==(const CellKey& other) const noexcept = default;
};

struct CellKeyHash {
    std::size_t operator()(const CellKey& k) const noexcept {
        std::uint64_t h = static_cast<std::uint64_t>(k.x) * 73856093ULL;
        h ^= static_cast<std::uint64_t>(k.y) * 19349663ULL;
        h ^= static_cast<std::uint64_t>(k.z) * 83492791ULL;
        h ^= (h >> 33u);
        return static_cast<std::size_t>(h);
    }
};

int FindOrCreateVertex(
    const Vec3& pt,
    double eps,
    double eps2,
    std::unordered_map<CellKey, std::vector<int>, CellKeyHash>& buckets,
    std::vector<Vec3>& reps) {
    const auto ix = static_cast<std::int64_t>(std::floor(pt.x / eps));
    const auto iy = static_cast<std::int64_t>(std::floor(pt.y / eps));
    const auto iz = static_cast<std::int64_t>(std::floor(pt.z / eps));

    for (std::int64_t dx = -1; dx <= 1; ++dx) {
        for (std::int64_t dy = -1; dy <= 1; ++dy) {
            for (std::int64_t dz = -1; dz <= 1; ++dz) {
                const CellKey key{ix + dx, iy + dy, iz + dz};
                const auto it = buckets.find(key);
                if (it == buckets.end()) {
                    continue;
                }
                for (int vid : it->second) {
                    if (DistSq(reps[static_cast<std::size_t>(vid - 1)], pt) <= eps2) {
                        return vid;
                    }
                }
            }
        }
    }

    const int vid = static_cast<int>(reps.size()) + 1;
    reps.push_back(pt);
    buckets[CellKey{ix, iy, iz}].push_back(vid);
    return vid;
}

void AddVidEdge(std::unordered_map<int, std::vector<int>>& vid_to_edges, int vid, int edge_idx) {
    auto& lst = vid_to_edges[vid];
    if (std::find(lst.begin(), lst.end(), edge_idx) == lst.end()) {
        lst.push_back(edge_idx);
    }
}

int DsuFind(std::vector<int>& parent, int x) noexcept {
    int root = x;
    while (parent[static_cast<std::size_t>(root)] != root) {
        root = parent[static_cast<std::size_t>(root)];
    }
    int cur = x;
    while (parent[static_cast<std::size_t>(cur)] != root) {
        const int nxt = parent[static_cast<std::size_t>(cur)];
        parent[static_cast<std::size_t>(cur)] = root;
        cur = nxt;
    }
    return root;
}

void DsuUnion(std::vector<int>& parent, int a, int b) noexcept {
    const int ra = DsuFind(parent, a);
    const int rb = DsuFind(parent, b);
    if (ra != rb) {
        parent[static_cast<std::size_t>(rb)] = ra;
    }
}

MatchResult BuildMatchResult(
    int seed_idx,
    const std::vector<int>& extras,
    std::string_view mode,
    int unknown_count,
    std::string message) {
    std::unordered_set<int> seen;
    seen.insert(seed_idx);

    std::vector<int> others;
    others.reserve(extras.size());
    for (int v : extras) {
        if (v >= 1 && seen.insert(v).second) {
            others.push_back(v);
        }
    }
    std::sort(others.begin(), others.end());

    MatchResult res;
    res.ok = true;
    res.mode = std::string(mode);
    res.seed_idx = seed_idx;
    res.matched_indices.reserve(1u + others.size());
    res.matched_indices.push_back(seed_idx);
    for (int i : others) {
        res.matched_indices.push_back(i);
    }
    res.unknown_count = unknown_count;
    res.message = std::move(message);
    return res;
}

const EndTangents& GetEdgeTangents(
    std::unordered_map<int, EndTangents>& cache,
    const std::vector<EdgeRecord>& all_edges,
    int idx) {
    const auto it = cache.find(idx);
    if (it != cache.end()) {
        return it->second;
    }
    const auto inserted = cache.emplace(
        idx, EstimateEndTangents(all_edges[static_cast<std::size_t>(idx - 1)]));
    return inserted.first->second;
}

std::optional<Vec3> OutwardAtVertex(
    const VertexClusters& cl,
    int eidx,
    int vid,
    const EndTangents& tangents) noexcept {
    const std::size_t pos = static_cast<std::size_t>(eidx - 1);
    if (cl.start_vids[pos] == vid) {
        return tangents.start_out;
    }
    if (cl.end_vids[pos] == vid) {
        return tangents.end_out;
    }
    return std::nullopt;
}

std::string LoopStopText(std::string_view stop) {
    if (stop == "closed") {
        return "闭合";
    }
    if (stop == "tangent" || stop == "smooth") {
        return "遇相切边停止";
    }
    if (stop == "border") {
        return "遇边界边停止";
    }
    if (stop == "unknown") {
        return "遇未知锐度边停止";
    }
    if (stop == "dead_end") {
        return "到达端点停止";
    }
    if (stop == "right_angle") {
        return "遇直角停止";
    }
    if (stop == "ambiguous") {
        return "遇歧义停止";
    }
    if (stop == "max_steps") {
        return "达到步数上限停止";
    }
    if (stop == "invalid_seed") {
        return "端点无效";
    }
    return "停止";
}

struct LoopCandidate {
    int idx = 0;
    double angle = 0.0;
};

struct WalkResult {
    std::vector<int> chain;
    std::string stop = "max_steps";
    int unknown_count = 0;
    bool is_closed = false;
};

WalkResult WalkOneSide(
    int seed_idx,
    int start_vid,
    const Vec3& start_out,
    int other_seed_vid,
    const std::vector<EdgeRecord>& all_edges,
    const VertexClusters& cl,
    std::unordered_map<int, EndTangents>& tangents,
    std::vector<bool>& selected,
    const FaceGeomMap& face_geom_map,
    double sharp_tol,
    bool keep_unknown,
    int max_steps,
    double tie_tol) {
    WalkResult out;
    const int n = static_cast<int>(all_edges.size());

    int at_vid = start_vid;
    Vec3 cur_out = start_out;
    int cur_idx = seed_idx;
    int steps = 0;

    while (steps < max_steps) {
        ++steps;
        if (VecLen(cur_out) <= kEps) {
            out.stop = "dead_end";
            break;
        }

        const auto adj_it = cl.vid_to_edges.find(at_vid);
        std::vector<LoopCandidate> cand_list;
        bool had_low_angle = false;

        if (adj_it != cl.vid_to_edges.end()) {
            for (int eidx : adj_it->second) {
                if (eidx == cur_idx || eidx < 1 || eidx > n) {
                    continue;
                }
                if (selected[static_cast<std::size_t>(eidx)]) {
                    continue;
                }
                if (!HasValidEndpoints(all_edges[static_cast<std::size_t>(eidx - 1)])) {
                    continue;
                }
                const EndTangents& et = GetEdgeTangents(tangents, all_edges, eidx);
                const std::optional<Vec3> cand_out = OutwardAtVertex(cl, eidx, at_vid, et);
                if (!cand_out.has_value() || VecLen(*cand_out) <= kEps) {
                    continue;
                }
                const double ang = OutwardInteriorAngleDeg(cur_out, *cand_out);
                if (ang <= 90.0) {
                    had_low_angle = true;
                    continue;
                }
                cand_list.push_back(LoopCandidate{eidx, ang});
            }
        }

        if (cand_list.empty()) {
            out.stop = had_low_angle ? "right_angle" : "dead_end";
            break;
        }

        std::stable_sort(
            cand_list.begin(),
            cand_list.end(),
            [](const LoopCandidate& lhs, const LoopCandidate& rhs) noexcept {
                return lhs.angle > rhs.angle;
            });

        if (cand_list.size() >= 2u) {
            if ((cand_list[0].angle - cand_list[1].angle) <= tie_tol) {
                out.stop = "ambiguous";
                break;
            }
        }

        const int win = cand_list[0].idx;
        const ExclusionCheck chk = IsExcludedNonSharpEdge(
            all_edges[static_cast<std::size_t>(win - 1)],
            face_geom_map,
            sharp_tol,
            keep_unknown);
        if (chk.is_unknown) {
            ++out.unknown_count;
        }
        if (chk.excluded) {
            out.stop = (chk.reason == "smooth") ? "tangent" : chk.reason;
            break;
        }

        out.chain.push_back(win);
        selected[static_cast<std::size_t>(win)] = true;

        const int w_sv = cl.start_vids[static_cast<std::size_t>(win - 1)];
        const int w_ev = cl.end_vids[static_cast<std::size_t>(win - 1)];
        if (w_sv == w_ev) {
            out.is_closed = true;
            out.stop = "closed";
            break;
        }

        const EndTangents& wt = GetEdgeTangents(tangents, all_edges, win);
        int next_vid = 0;
        Vec3 next_out{};
        if (w_sv == at_vid) {
            next_vid = w_ev;
            next_out = wt.end_out;
        } else {
            next_vid = w_sv;
            next_out = wt.start_out;
        }

        if (next_vid == other_seed_vid) {
            out.is_closed = true;
            out.stop = "closed";
            break;
        }

        at_vid = next_vid;
        cur_out = next_out;
        cur_idx = win;
    }

    return out;
}

MatchResult MatchLoop(
    const EdgeRecord& seed_edge,
    const std::vector<EdgeRecord>& all_edges,
    std::string_view mode,
    const MatchConfig& cfg,
    const FaceGeomMap& face_geom_map) {
    MatchResult res;
    res.mode = std::string(mode);

    if (all_edges.empty()) {
        res.ok = false;
        res.seed_idx = 0;
        res.stop_a = "not_found";
        res.stop_b = "not_found";
        res.message = "边集合为空";
        return res;
    }

    const int n = static_cast<int>(all_edges.size());
    const int seed_idx = EdgeIndex(seed_edge, all_edges);
    if (seed_idx <= 0 || seed_idx > n) {
        res.ok = false;
        res.seed_idx = 0;
        res.stop_a = "not_found";
        res.stop_b = "not_found";
        res.message = "种子边不在候选边集合中";
        return res;
    }

    if (!HasValidEndpoints(seed_edge)) {
        res.ok = true;
        res.seed_idx = seed_idx;
        res.matched_indices.push_back(seed_idx);
        res.stop_a = "invalid_seed";
        res.stop_b = "invalid_seed";
        res.message = "种子边端点无效，无法串接 Loop";
        return res;
    }

    const int max_steps = (cfg.max_steps <= 0) ? 10000 : cfg.max_steps;
    const VertexClusters cl = BuildVertexClusters(all_edges, cfg.vertex_eps);
    const int seed_sv = cl.start_vids[static_cast<std::size_t>(seed_idx - 1)];
    const int seed_ev = cl.end_vids[static_cast<std::size_t>(seed_idx - 1)];
    if (seed_sv <= 0 || seed_ev <= 0) {
        res.ok = true;
        res.seed_idx = seed_idx;
        res.matched_indices.push_back(seed_idx);
        res.stop_a = "invalid_seed";
        res.stop_b = "invalid_seed";
        res.message = "种子边端点无效，无法串接 Loop";
        return res;
    }

    if (seed_sv == seed_ev) {
        res.ok = true;
        res.seed_idx = seed_idx;
        res.matched_indices.push_back(seed_idx);
        res.is_closed = true;
        res.stop_a = "closed";
        res.stop_b = "closed";
        res.message = "Loop 闭合（共 1 条边）";
        return res;
    }

    std::unordered_map<int, EndTangents> tangents;
    std::vector<bool> selected(static_cast<std::size_t>(n + 1), false);
    selected[static_cast<std::size_t>(seed_idx)] = true;

    const EndTangents& seed_t = GetEdgeTangents(tangents, all_edges, seed_idx);
    const WalkResult a = WalkOneSide(
        seed_idx,
        seed_sv,
        seed_t.start_out,
        seed_ev,
        all_edges,
        cl,
        tangents,
        selected,
        face_geom_map,
        cfg.sharp_angle_tol_deg,
        cfg.keep_unknown_sharp,
        max_steps,
        cfg.tie_tol);

    std::vector<int> chain_a;
    std::vector<int> chain_b;
    std::string stop_a = a.stop;
    std::string stop_b;
    bool is_closed = false;
    int unknown_count = a.unknown_count;

    if (a.is_closed) {
        is_closed = true;
        const std::vector<int>& full = a.chain;
        const std::size_t half = (full.size() + 1u) / 2u;
        for (std::size_t i = 0u; i < half; ++i) {
            chain_a.push_back(full[i]);
        }
        for (std::size_t i = full.size(); i > half; --i) {
            chain_b.push_back(full[i - 1u]);
        }
        stop_a = "closed";
        stop_b = "closed";
    } else {
        chain_a = a.chain;
        const WalkResult b = WalkOneSide(
            seed_idx,
            seed_ev,
            seed_t.end_out,
            seed_sv,
            all_edges,
            cl,
            tangents,
            selected,
            face_geom_map,
            cfg.sharp_angle_tol_deg,
            cfg.keep_unknown_sharp,
            max_steps,
            cfg.tie_tol);
        unknown_count += b.unknown_count;
        if (b.is_closed) {
            is_closed = true;
            const std::vector<int>& full = b.chain;
            const std::size_t half = (full.size() + 1u) / 2u;
            for (std::size_t i = 0u; i < half; ++i) {
                chain_b.push_back(full[i]);
            }
            for (std::size_t i = full.size(); i > half; --i) {
                chain_a.push_back(full[i - 1u]);
            }
            stop_a = "closed";
            stop_b = "closed";
        } else {
            chain_b = b.chain;
            stop_b = b.stop;
        }
    }

    std::vector<int> matched;
    std::unordered_set<int> seen;
    seen.insert(seed_idx);
    matched.push_back(seed_idx);
    for (int v : chain_a) {
        if (v >= 1 && seen.insert(v).second) {
            matched.push_back(v);
        }
    }
    for (int v : chain_b) {
        if (v >= 1 && seen.insert(v).second) {
            matched.push_back(v);
        }
    }

    std::string message;
    if (is_closed) {
        message = "Loop 闭合（共 " + std::to_string(matched.size()) + " 条边）";
    } else {
        message = "A 侧" + LoopStopText(stop_a) +
                  "，B 侧" + LoopStopText(stop_b) +
                  "（共 " + std::to_string(matched.size()) + " 条边）";
    }

    res.ok = true;
    res.seed_idx = seed_idx;
    res.matched_indices = std::move(matched);
    res.count_a = static_cast<int>(chain_a.size());
    res.count_b = static_cast<int>(chain_b.size());
    res.chain_a = std::move(chain_a);
    res.chain_b = std::move(chain_b);
    res.is_closed = is_closed;
    res.stop_a = std::move(stop_a);
    res.stop_b = std::move(stop_b);
    res.unknown_count = unknown_count;
    res.message = std::move(message);
    return res;
}

struct RingQueueItem {
    int cur_idx = 0;
    Vec3 dir{};
    std::string face_key;
};

MatchResult MatchRing(
    const EdgeRecord& seed_edge,
    const std::vector<EdgeRecord>& all_edges,
    const MatchConfig& cfg,
    const FaceGeomMap& face_geom_map) {
    MatchResult res;
    res.mode = "ring";

    if (all_edges.empty()) {
        res.ok = false;
        res.stop_reason = "empty_edges";
        res.message = "边集合为空";
        return res;
    }

    const int n = static_cast<int>(all_edges.size());
    const int seed_idx = EdgeIndex(seed_edge, all_edges);
    if (seed_idx <= 0 || seed_idx > n) {
        res.ok = false;
        res.stop_reason = "not_found";
        res.message = "种子边不在候选边集合中";
        return res;
    }

    res.seed_idx = seed_idx;
    if (!seed_edge.is_line) {
        res.ok = true;
        res.matched_indices.push_back(seed_idx);
        res.stop_reason = "not_line";
        res.message = "Ring 仅支持直线边";
        return res;
    }
    if (!HasValidEndpoints(seed_edge)) {
        res.ok = true;
        res.matched_indices.push_back(seed_idx);
        res.stop_reason = "invalid_seed";
        res.message = "种子边端点无效，无法串接 Ring";
        return res;
    }

    const int max_faces = (cfg.max_faces <= 0) ? 10000 : cfg.max_faces;

    std::unordered_map<std::string, std::vector<int>> face_edges_map;
    for (int i = 0; i < n; ++i) {
        const int idx = i + 1;
        const std::vector<std::string> fks = EnsureFaceKeys(all_edges[static_cast<std::size_t>(i)]);
        for (const std::string& fk : fks) {
            if (fk.empty()) {
                continue;
            }
            auto& lst = face_edges_map[fk];
            if (lst.empty() || lst.back() != idx) {
                lst.push_back(idx);
            }
        }
    }

    std::vector<bool> selected(static_cast<std::size_t>(n + 1), false);
    selected[static_cast<std::size_t>(seed_idx)] = true;
    std::unordered_set<std::string> visited_faces;
    std::vector<RingQueueItem> queue;

    const Vec3 seed_dir = EdgeDir(seed_edge);
    for (const std::string& fk : EnsureFaceKeys(seed_edge)) {
        if (!fk.empty()) {
            queue.push_back(RingQueueItem{seed_idx, seed_dir, fk});
        }
    }

    std::vector<int> extras;
    int unknown_count = 0;
    std::string stop_reason;
    std::string message;

    std::size_t head = 0u;
    int processed = 0;
    while (head < queue.size() && processed < max_faces) {
        ++processed;
        const RingQueueItem item = queue[head];
        ++head;

        if (!visited_faces.insert(item.face_key).second) {
            continue;
        }
        const auto fe_it = face_edges_map.find(item.face_key);
        if (fe_it == face_edges_map.end()) {
            continue;
        }

        const std::vector<int>& eidx_list = fe_it->second;
        std::vector<EdgeRecord> face_edges;
        face_edges.reserve(eidx_list.size());
        bool found_seed = false;
        for (int aidx : eidx_list) {
            EdgeRecord copy = all_edges[static_cast<std::size_t>(aidx - 1)];
            copy.index = aidx;
            face_edges.push_back(std::move(copy));
            if (aidx == item.cur_idx) {
                found_seed = true;
            }
        }
        if (!found_seed) {
            continue;
        }

        const std::vector<int> loop_list = FindFaceLoopEdges(face_edges, item.cur_idx, cfg.vertex_eps);

        std::vector<int> cands;
        bool saw_excluded = false;
        for (int eidx : loop_list) {
            if (eidx < 1 || eidx > n) {
                continue;
            }
            if (eidx == item.cur_idx || selected[static_cast<std::size_t>(eidx)]) {
                continue;
            }
            const EdgeRecord& e = all_edges[static_cast<std::size_t>(eidx - 1)];
            if (!e.is_line || !HasValidEndpoints(e)) {
                continue;
            }
            if (AngleDegBetweenDirs(item.dir, EdgeDir(e), true) <= cfg.ring_dir_tol_deg) {
                const ExclusionCheck chk = IsExcludedNonSharpEdge(
                    e, face_geom_map, cfg.sharp_angle_tol_deg, cfg.keep_unknown_sharp);
                if (chk.is_unknown) {
                    ++unknown_count;
                }
                if (chk.excluded) {
                    saw_excluded = true;
                    continue;
                }
                cands.push_back(eidx);
            }
        }

        if (cands.empty()) {
            if (saw_excluded) {
                stop_reason = "tangent_or_border";
                message = "对面平行边为相切/边界边，已停止";
            } else {
                stop_reason = "no_candidate";
                message = "未找到对面平行边，已停止";
            }
            break;
        }
        if (cands.size() >= 2u) {
            stop_reason = "ambiguous";
            message = "检测到歧义（同面多条平行锐边），已停止";
            break;
        }

        const int win_idx = cands[0];
        extras.push_back(win_idx);
        selected[static_cast<std::size_t>(win_idx)] = true;

        const EdgeRecord& win_edge = all_edges[static_cast<std::size_t>(win_idx - 1)];
        const Vec3 win_dir = EdgeDir(win_edge);
        for (const std::string& wfk : EnsureFaceKeys(win_edge)) {
            if (!wfk.empty() && wfk != item.face_key) {
                queue.push_back(RingQueueItem{win_idx, win_dir, wfk});
            }
        }
    }

    if (stop_reason.empty()) {
        if (head < queue.size() && processed >= max_faces) {
            stop_reason = "max_faces";
            message = "达到最大面数上限，Ring 已停止（共 " +
                      std::to_string(extras.size() + 1u) + " 条边）";
        } else {
            stop_reason = "completed";
            message = "Ring 匹配完成（共 " + std::to_string(extras.size() + 1u) + " 条边）";
        }
    }

    std::vector<int> matched;
    std::unordered_set<int> seen;
    seen.insert(seed_idx);
    matched.push_back(seed_idx);
    for (int v : extras) {
        if (v >= 1 && seen.insert(v).second) {
            matched.push_back(v);
        }
    }

    res.ok = true;
    res.matched_indices = std::move(matched);
    res.unknown_count = unknown_count;
    res.message = std::move(message);
    res.stop_reason = std::move(stop_reason);
    return res;
}

} // namespace

// =========================================================================
// Vector math and angle utilities
// =========================================================================

Vec3 VecAdd(const Vec3& a, const Vec3& b) noexcept {
    return Vec3{a.x + b.x, a.y + b.y, a.z + b.z};
}

Vec3 VecSub(const Vec3& a, const Vec3& b) noexcept {
    return Vec3{a.x - b.x, a.y - b.y, a.z - b.z};
}

Vec3 VecScale(const Vec3& v, double s) noexcept {
    return Vec3{v.x * s, v.y * s, v.z * s};
}

double VecDot(const Vec3& a, const Vec3& b) noexcept {
    return a.x * b.x + a.y * b.y + a.z * b.z;
}

Vec3 VecCross(const Vec3& a, const Vec3& b) noexcept {
    return Vec3{
        a.y * b.z - a.z * b.y,
        a.z * b.x - a.x * b.z,
        a.x * b.y - a.y * b.x
    };
}

double VecLen(const Vec3& v) noexcept {
    return std::sqrt(VecDot(v, v));
}

Vec3 VecNormalize(const Vec3& v) noexcept {
    const double l = VecLen(v);
    if (!(l > kEps)) {
        return Vec3{0.0, 0.0, 0.0};
    }
    return Vec3{v.x / l, v.y / l, v.z / l};
}

double Dist(const Vec3& a, const Vec3& b) noexcept {
    return VecLen(VecSub(a, b));
}

double DistSq(const Vec3& a, const Vec3& b) noexcept {
    const double dx = a.x - b.x;
    const double dy = a.y - b.y;
    const double dz = a.z - b.z;
    return dx * dx + dy * dy + dz * dz;
}

double PointToLineDist(const Vec3& pt, const Vec3& line_pt, const Vec3& line_dir) noexcept {
    if (!IsFiniteVec3(pt) || !IsFiniteVec3(line_pt) || !IsFiniteVec3(line_dir)) {
        return 1.0e18;
    }
    const Vec3 u = VecNormalize(line_dir);
    if (!(VecLen(u) > kEps)) {
        return 1.0e18;
    }
    return VecLen(VecCross(VecSub(pt, line_pt), u));
}

double Clamp(double x, double lo, double hi) noexcept {
    if (x < lo) {
        return lo;
    }
    if (x > hi) {
        return hi;
    }
    return x;
}

double AngleDegBetweenDirs(const Vec3& d1, const Vec3& d2, bool undirected) noexcept {
    const double l1 = VecLen(d1);
    const double l2 = VecLen(d2);
    if (!(l1 > kEps) || !(l2 > kEps)) {
        return 180.0;
    }
    double c = VecDot(d1, d2) / (l1 * l2);
    if (undirected) {
        c = std::abs(c);
    }
    c = Clamp(c, -1.0, 1.0);
    double ang = std::acos(c) * kRadToDeg;
    if (undirected && ang > 90.0) {
        ang = 180.0 - ang;
    }
    return ang;
}

double OutwardInteriorAngleDeg(const Vec3& t1, const Vec3& t2) noexcept {
    return AngleDegBetweenDirs(t1, t2, false);
}

// =========================================================================
// Face graph BFS
// =========================================================================

BfsResult BuildFaceGraphBfsIndices(
    const std::vector<EdgeRecord>& edges,
    int seed_idx,
    int max_hops,
    int max_nodes) {
    BfsResult out;
    const int n = static_cast<int>(edges.size());
    if (seed_idx < 1 || seed_idx > n) {
        return out;
    }
    if (max_hops < 0) {
        max_hops = 10;
    }
    if (max_nodes < 1) {
        max_nodes = 320;
    }

    std::unordered_map<std::string, std::vector<int>> face_to_edges;
    std::vector<std::vector<std::string>> edge_faces;
    edge_faces.reserve(edges.size());

    for (int i = 0; i < n; ++i) {
        const int idx = i + 1;
        const std::vector<std::string> fks = EnsureFaceKeys(edges[static_cast<std::size_t>(i)]);
        std::vector<std::string> clean;
        clean.reserve(fks.size());
        for (const std::string& fk : fks) {
            if (fk.empty()) {
                continue;
            }
            if (std::find(clean.begin(), clean.end(), fk) == clean.end()) {
                clean.push_back(fk);
            }
        }
        for (const std::string& fk : clean) {
            auto& lst = face_to_edges[fk];
            if (lst.empty() || lst.back() != idx) {
                lst.push_back(idx);
            }
        }
        edge_faces.push_back(std::move(clean));
    }

    std::vector<bool> visited(static_cast<std::size_t>(n + 1), false);
    visited[static_cast<std::size_t>(seed_idx)] = true;
    out.indices.push_back(seed_idx);

    if (static_cast<int>(out.indices.size()) >= max_nodes) {
        out.reached_cap = true;
        out.hops_used = 0;
        return out;
    }
    if (max_hops <= 0) {
        out.reached_cap = false;
        out.hops_used = 0;
        return out;
    }

    std::vector<std::string> frontier;
    std::unordered_set<std::string> seen_faces;
    for (const std::string& fk : edge_faces[static_cast<std::size_t>(seed_idx - 1)]) {
        if (seen_faces.insert(fk).second) {
            frontier.push_back(fk);
        }
    }

    int hops = 0;
    while (hops < max_hops && !frontier.empty() && static_cast<int>(out.indices.size()) < max_nodes) {
        ++hops;
        std::vector<std::string> next_frontier;
        std::unordered_set<std::string> next_seen;

        for (const std::string& fk : frontier) {
            const auto it = face_to_edges.find(fk);
            if (it == face_to_edges.end()) {
                continue;
            }
            for (int ei : it->second) {
                if (visited[static_cast<std::size_t>(ei)]) {
                    continue;
                }
                visited[static_cast<std::size_t>(ei)] = true;
                out.indices.push_back(ei);
                for (const std::string& efk : edge_faces[static_cast<std::size_t>(ei - 1)]) {
                    if (!seen_faces.contains(efk) && next_seen.insert(efk).second) {
                        next_frontier.push_back(efk);
                    }
                }
                if (static_cast<int>(out.indices.size()) >= max_nodes) {
                    break;
                }
            }
            if (static_cast<int>(out.indices.size()) >= max_nodes) {
                break;
            }
        }
        for (const std::string& nfk : next_frontier) {
            seen_faces.insert(nfk);
        }
        frontier = std::move(next_frontier);
    }

    out.reached_cap = (static_cast<int>(out.indices.size()) >= max_nodes);
    out.hops_used = hops;
    return out;
}

// =========================================================================
// Surface normals and sharpness classification
// =========================================================================

std::optional<Vec3> EvalSurfaceNormal(const FaceGeom& face_geom, const Vec3& pt) {
    if (!IsFiniteVec3(pt)) {
        return std::nullopt;
    }
    const std::string kind = LowerTrimmed(face_geom.kind);

    if (kind == "plane") {
        if (!face_geom.has_normal || !IsFiniteVec3(face_geom.normal)) {
            return std::nullopt;
        }
        const Vec3 u = VecNormalize(face_geom.normal);
        if (!(VecLen(u) > kEps)) {
            return std::nullopt;
        }
        return u;
    }

    if (kind == "cylinder") {
        if (!face_geom.has_origin || !face_geom.has_axis ||
            !IsFiniteVec3(face_geom.origin) || !IsFiniteVec3(face_geom.axis)) {
            return std::nullopt;
        }
        const Vec3 a = VecNormalize(face_geom.axis);
        if (!(VecLen(a) > kEps)) {
            return std::nullopt;
        }
        const Vec3 r = VecSub(pt, face_geom.origin);
        const Vec3 radial = VecSub(r, VecScale(a, VecDot(r, a)));
        const Vec3 u = VecNormalize(radial);
        if (!(VecLen(u) > kEps)) {
            return std::nullopt;
        }
        return u;
    }

    if (kind == "sphere") {
        if (!face_geom.has_center || !IsFiniteVec3(face_geom.center)) {
            return std::nullopt;
        }
        const Vec3 u = VecNormalize(VecSub(pt, face_geom.center));
        if (!(VecLen(u) > kEps)) {
            return std::nullopt;
        }
        return u;
    }

    if (kind == "cone") {
        if (!face_geom.has_origin || !face_geom.has_axis || !face_geom.half_angle_deg.has_value() ||
            !IsFiniteVec3(face_geom.origin) || !IsFiniteVec3(face_geom.axis) ||
            !std::isfinite(*face_geom.half_angle_deg)) {
            return std::nullopt;
        }
        const Vec3 a = VecNormalize(face_geom.axis);
        if (!(VecLen(a) > kEps)) {
            return std::nullopt;
        }
        const Vec3 r = VecSub(pt, face_geom.origin);
        const Vec3 radial = VecSub(r, VecScale(a, VecDot(r, a)));
        const Vec3 u = VecNormalize(radial);
        if (!(VecLen(u) > kEps)) {
            return std::nullopt;
        }
        const double h = (*face_geom.half_angle_deg) * kDegToRad;
        const Vec3 n = VecSub(VecScale(u, std::cos(h)), VecScale(a, std::sin(h)));
        const Vec3 un = VecNormalize(n);
        if (!(VecLen(un) > kEps)) {
            return std::nullopt;
        }
        return un;
    }

    return std::nullopt;
}

Sharpness ClassifySharpness(
    const EdgeRecord& edge_rec,
    const FaceGeomMap& face_geom_map,
    double sharp_tol_deg) {
    const std::vector<std::string> fks = EnsureFaceKeys(edge_rec);
    if (fks.size() < 2u) {
        return Sharpness::Unknown;
    }

    Vec3 pt{};
    if (edge_rec.has_mid) {
        pt = edge_rec.mid;
    } else if (edge_rec.has_start) {
        pt = edge_rec.start;
    } else if (edge_rec.has_end) {
        pt = edge_rec.end;
    } else {
        return Sharpness::Unknown;
    }

    const auto it1 = face_geom_map.find(fks[0]);
    const auto it2 = face_geom_map.find(fks[1]);
    if (it1 == face_geom_map.end() || it2 == face_geom_map.end()) {
        return Sharpness::Unknown;
    }

    const std::optional<Vec3> n1 = EvalSurfaceNormal(it1->second, pt);
    const std::optional<Vec3> n2 = EvalSurfaceNormal(it2->second, pt);
    if (!n1.has_value() || !n2.has_value()) {
        return Sharpness::Unknown;
    }

    const double ang = AngleDegBetweenDirs(*n1, *n2, true);
    return (ang >= sharp_tol_deg) ? Sharpness::Sharp : Sharpness::Smooth;
}

// =========================================================================
// Endpoint tangent estimation
// =========================================================================

EndTangents EstimateEndTangents(const EdgeRecord& edge_rec) noexcept {
    constexpr Vec3 kZero{0.0, 0.0, 0.0};
    if (!edge_rec.has_start || !edge_rec.has_end ||
        !IsFiniteVec3(edge_rec.start) || !IsFiniteVec3(edge_rec.end)) {
        return EndTangents{kZero, kZero};
    }

    const Vec3 p0 = edge_rec.start;
    const Vec3 p2 = edge_rec.end;
    const Vec3 p1 = (edge_rec.has_mid && IsFiniteVec3(edge_rec.mid))
                        ? edge_rec.mid
                        : VecScale(VecAdd(p0, p2), 0.5);

    if (edge_rec.is_line) {
        const Vec3 so = VecNormalize(VecSub(p2, p0));
        const Vec3 eo = VecNormalize(VecSub(p0, p2));
        return EndTangents{so, eo};
    }

    // start_out = normalize(-3*p0 + 4*p1 - p2)
    const Vec3 v0 = VecAdd(
        VecSub(VecScale(p1, 4.0), VecScale(p0, 3.0)),
        VecScale(p2, -1.0));
    Vec3 so = VecNormalize(v0);
    if (!(VecLen(so) > kEps)) {
        so = VecNormalize(VecSub(p1, p0));
        if (!(VecLen(so) > kEps)) {
            so = kZero;
        }
    }

    // end_out = normalize(-p0 + 4*p1 - 3*p2)
    const Vec3 v1 = VecAdd(
        VecSub(VecScale(p1, 4.0), VecScale(p2, 3.0)),
        VecScale(p0, -1.0));
    Vec3 eo = VecNormalize(v1);
    if (!(VecLen(eo) > kEps)) {
        eo = VecNormalize(VecSub(p1, p2));
        if (!(VecLen(eo) > kEps)) {
            eo = kZero;
        }
    }

    return EndTangents{so, eo};
}

// =========================================================================
// Vertex clustering and per-face loop decomposition
// =========================================================================

VertexClusters BuildVertexClusters(const std::vector<EdgeRecord>& edges, double eps) {
    VertexClusters out;
    if (edges.empty()) {
        return out;
    }
    if (!(eps > 0.0) || !std::isfinite(eps)) {
        eps = 1.0e-9;
    }
    const double eps2 = eps * eps;

    std::unordered_map<CellKey, std::vector<int>, CellKeyHash> buckets;
    std::vector<Vec3> reps;
    out.start_vids.reserve(edges.size());
    out.end_vids.reserve(edges.size());

    const int n = static_cast<int>(edges.size());
    for (int i = 0; i < n; ++i) {
        const int idx = i + 1;
        const EdgeRecord& e = edges[static_cast<std::size_t>(i)];
        if (!HasValidEndpoints(e)) {
            out.start_vids.push_back(0);
            out.end_vids.push_back(0);
            continue;
        }
        const int sv = FindOrCreateVertex(e.start, eps, eps2, buckets, reps);
        const int ev = FindOrCreateVertex(e.end, eps, eps2, buckets, reps);
        out.start_vids.push_back(sv);
        out.end_vids.push_back(ev);

        AddVidEdge(out.vid_to_edges, sv, idx);
        if (ev != sv) {
            AddVidEdge(out.vid_to_edges, ev, idx);
        }
    }
    return out;
}

std::vector<int> FindFaceLoopEdges(
    const std::vector<EdgeRecord>& face_edges,
    int seed_idx,
    double vertex_eps) {
    std::vector<int> result;
    const int m = static_cast<int>(face_edges.size());
    if (m == 0) {
        return result;
    }

    bool use_orig = true;
    for (const EdgeRecord& e : face_edges) {
        if (e.index < 1) {
            use_orig = false;
            break;
        }
    }

    int seed_pos = 0;
    if (use_orig) {
        for (int i = 0; i < m; ++i) {
            if (face_edges[static_cast<std::size_t>(i)].index == seed_idx) {
                seed_pos = i + 1;
                break;
            }
        }
    }
    if (seed_pos == 0) {
        if (seed_idx >= 1 && seed_idx <= m) {
            seed_pos = seed_idx;
        } else {
            return result;
        }
    }

    if (!HasValidEndpoints(face_edges[static_cast<std::size_t>(seed_pos - 1)])) {
        return result;
    }

    const VertexClusters cl = BuildVertexClusters(face_edges, vertex_eps);
    std::vector<int> parent(static_cast<std::size_t>(m + 1), 0);
    for (int i = 1; i <= m; ++i) {
        parent[static_cast<std::size_t>(i)] = i;
    }

    for (const auto& [vid, lst] : cl.vid_to_edges) {
        (void)vid;
        if (lst.size() <= 1u) {
            continue;
        }
        const int first = lst[0];
        for (std::size_t k = 1u; k < lst.size(); ++k) {
            DsuUnion(parent, first, lst[k]);
        }
    }

    const int root = DsuFind(parent, seed_pos);
    for (int pos = 1; pos <= m; ++pos) {
        const EdgeRecord& e = face_edges[static_cast<std::size_t>(pos - 1)];
        if (!HasValidEndpoints(e)) {
            continue;
        }
        if (DsuFind(parent, pos) == root) {
            result.push_back(use_orig ? e.index : pos);
        }
    }
    return result;
}

// =========================================================================
// Edge matching and loop selection slicing
// =========================================================================

MatchResult MatchEdges(
    const EdgeRecord& seed_edge,
    const std::vector<EdgeRecord>& all_edges,
    std::string_view mode,
    const MatchConfig& cfg,
    const FaceGeomMap& face_geom_map) {
    const int n = static_cast<int>(all_edges.size());
    const int seed_idx = EdgeIndex(seed_edge, all_edges);
    if (seed_idx <= 0) {
        MatchResult err;
        err.ok = false;
        err.mode = std::string(mode);
        err.seed_idx = 0;
        err.message = "seed edge not found";
        return err;
    }

    std::vector<int> extras;
    int unknown_count = 0;

    if (mode == "parallel_sharp" || mode == "parallel_same_len" ||
        mode == "draft_angle" || mode == "dir_and_len") {
        if (!seed_edge.is_line) {
            return BuildMatchResult(seed_idx, {}, mode, 0, "seed is not a line");
        }

        const Vec3 seed_dir = EdgeDir(seed_edge);
        const double seed_len = EdgeLen(seed_edge);
        const double dir_tol =
            (mode == "parallel_sharp" || mode == "parallel_same_len")
                ? cfg.strict_dir_tol_deg
                : cfg.angle_tol_deg;

        for (int i = 0; i < n; ++i) {
            const int idx = i + 1;
            if (idx == seed_idx) {
                continue;
            }
            const EdgeRecord& e = all_edges[static_cast<std::size_t>(i)];
            if (!e.is_line) {
                continue;
            }

            const double ang = AngleDegBetweenDirs(seed_dir, EdgeDir(e), true);
            if (ang > dir_tol) {
                continue;
            }

            const double len_diff = std::abs(EdgeLen(e) - seed_len);
            if (mode == "parallel_same_len" || mode == "draft_angle") {
                if (len_diff > cfg.strict_len_tol_mm) {
                    continue;
                }
            } else if (mode == "dir_and_len") {
                if (len_diff > cfg.len_tol_mm) {
                    continue;
                }
            }

            if (cfg.filter_tangent) {
                if (ContainsInsensitive(e.display_name, "BorderREdge") ||
                    ContainsInsensitive(e.display_name, "BEdge:")) {
                    continue;
                }
                if (EnsureFaceKeys(e).size() < 2u) {
                    continue;
                }
                const Sharpness cls = ClassifySharpness(e, face_geom_map, cfg.sharp_angle_tol_deg);
                if (cls == Sharpness::Smooth) {
                    continue;
                }
                if (cls == Sharpness::Unknown) {
                    ++unknown_count;
                    if (!cfg.keep_unknown_sharp) {
                        continue;
                    }
                }
            }

            extras.push_back(idx);
        }

        return BuildMatchResult(seed_idx, extras, mode, unknown_count, "");
    }

    if (mode == "similar") {
        if (!seed_edge.is_line) {
            MatchResult res;
            res.ok = true;
            res.mode = "similar";
            res.seed_idx = seed_idx;
            res.matched_indices.push_back(seed_idx);
            res.message = "相似边仅支持直线边";
            return res;
        }

        const Vec3 seed_dir = EdgeDir(seed_edge);
        if (!(VecLen(seed_dir) > kEps)) {
            return BuildMatchResult(seed_idx, {}, "similar", 0, "");
        }
        const double seed_len = EdgeLen(seed_edge);

        const double angle_tol = Clamp(cfg.angle_tol_deg, 0.0, 89.0);
        const double eff_ang = (angle_tol == 0.0) ? 0.01 : angle_tol;

        const bool ignore_len = (cfg.len_tol_mm < 0.0);
        double eff_len = -1.0;
        if (!ignore_len) {
            const double len_tol = Clamp(cfg.len_tol_mm, 0.0, 1000.0);
            eff_len = (len_tol == 0.0) ? 0.001 : len_tol;
        }

        for (int i = 0; i < n; ++i) {
            const int idx = i + 1;
            if (idx == seed_idx) {
                continue;
            }
            const EdgeRecord& e = all_edges[static_cast<std::size_t>(i)];
            if (!e.is_line) {
                continue;
            }

            const double ang = AngleDegBetweenDirs(seed_dir, EdgeDir(e), true);
            if (ang > eff_ang) {
                continue;
            }
            if (!ignore_len && std::abs(EdgeLen(e) - seed_len) > eff_len) {
                continue;
            }

            const ExclusionCheck chk = IsExcludedNonSharpEdge(
                e, face_geom_map, cfg.sharp_angle_tol_deg, cfg.keep_unknown_sharp);
            if (chk.is_unknown) {
                ++unknown_count;
            }
            if (chk.excluded) {
                continue;
            }
            extras.push_back(idx);
        }

        return BuildMatchResult(seed_idx, extras, "similar", unknown_count, "");
    }

    if (mode == "loop" || mode == "curve_loop") {
        return MatchLoop(seed_edge, all_edges, mode, cfg, face_geom_map);
    }

    if (mode == "ring") {
        return MatchRing(seed_edge, all_edges, cfg, face_geom_map);
    }

    if (mode == "curve_same_radius" || mode == "curve_same_radius_axis" || mode == "curve_same_len") {
        const bool seed_is_circle = seed_edge.is_circle;
        const double seed_r = seed_edge.radius;
        const double seed_len = EdgeLen(seed_edge);
        const Vec3 seed_axis = EdgeAxis(seed_edge);

        for (int i = 0; i < n; ++i) {
            const int idx = i + 1;
            if (idx == seed_idx) {
                continue;
            }
            const EdgeRecord& e = all_edges[static_cast<std::size_t>(i)];

            if (mode == "curve_same_radius" || mode == "curve_same_radius_axis") {
                if (!e.is_circle || !seed_is_circle) {
                    continue;
                }
                if (std::abs(e.radius - seed_r) > cfg.len_tol_mm) {
                    continue;
                }
                if (mode == "curve_same_radius_axis") {
                    if (AngleDegBetweenDirs(EdgeAxis(e), seed_axis, true) > cfg.strict_dir_tol_deg) {
                        continue;
                    }
                    if (!seed_edge.has_center || !e.has_center) {
                        continue;
                    }
                    if (PointToLineDist(e.center, seed_edge.center, seed_axis) > cfg.strict_len_tol_mm) {
                        continue;
                    }
                }
                extras.push_back(idx);
            } else {
                if (e.is_line) {
                    continue;
                }
                if (std::abs(EdgeLen(e) - seed_len) <= cfg.len_tol_mm) {
                    extras.push_back(idx);
                }
            }
        }

        return BuildMatchResult(seed_idx, extras, mode, unknown_count, "");
    }

    MatchResult unsupported;
    unsupported.ok = false;
    unsupported.mode = std::string(mode);
    unsupported.seed_idx = seed_idx;
    unsupported.matched_indices.push_back(seed_idx);
    unsupported.message = "unsupported mode: " + std::string(mode);
    return unsupported;
}

LoopSliceResult SliceLoopSelection(const MatchResult& loop_plan, int count_a, int count_b) {
    const int max_a = static_cast<int>(loop_plan.chain_a.size());
    const int max_b = static_cast<int>(loop_plan.chain_b.size());
    const int ca = std::clamp(count_a, 0, max_a);
    const int cb = std::clamp(count_b, 0, max_b);

    std::vector<int> matched;
    std::unordered_set<int> seen;
    if (loop_plan.seed_idx >= 1) {
        seen.insert(loop_plan.seed_idx);
        matched.push_back(loop_plan.seed_idx);
    }
    for (int i = 0; i < ca; ++i) {
        const int v = loop_plan.chain_a[static_cast<std::size_t>(i)];
        if (v >= 1 && seen.insert(v).second) {
            matched.push_back(v);
        }
    }
    for (int i = 0; i < cb; ++i) {
        const int v = loop_plan.chain_b[static_cast<std::size_t>(i)];
        if (v >= 1 && seen.insert(v).second) {
            matched.push_back(v);
        }
    }

    LoopSliceResult out;
    out.ok = true;
    out.matched_indices = std::move(matched);
    out.count_a = ca;
    out.count_b = cb;
    out.max_a = max_a;
    out.max_b = max_b;
    out.can_dec_a = (ca > 0);
    out.can_inc_a = (ca < max_a);
    out.can_dec_b = (cb > 0);
    out.can_inc_b = (cb < max_b);
    out.is_closed = loop_plan.is_closed;
    out.stop_a = loop_plan.stop_a;
    out.stop_b = loop_plan.stop_b;
    return out;
}

} // namespace uclc::edge
