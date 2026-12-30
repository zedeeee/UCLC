#include "edge/edge_advisor_engine.hpp"

#include <algorithm>
#include <cctype>
#include <charconv>
#include <cmath>
#include <cstdio>
#include <limits>
#include <string>
#include <utility>
#include <vector>

#include "catia/catia_platform.hpp"
#include "edge/edge_brep.hpp"
#include "edge/edge_geometry.hpp"
#include "json_rpc.hpp"
#include "yyjson.h"

namespace uclc::edge {
namespace {

std::string FormatFixed(double value, int decimals) {
    char buf[64];
    if (decimals == 3) {
        std::snprintf(buf, sizeof(buf), "%.3f", value);
    } else {
        std::snprintf(buf, sizeof(buf), "%.2f", value);
    }
    return std::string(buf);
}

std::string StripAsciiWhitespace(std::string_view s) {
    std::string out;
    out.reserve(s.size());
    for (unsigned char ch : s) {
        if (std::isspace(ch) == 0) {
            out.push_back(static_cast<char>(ch));
        }
    }
    return out;
}

std::string NormalizeMode(std::string_view mode) {
    std::size_t begin = 0;
    std::size_t end = mode.size();
    while (begin < end && std::isspace(static_cast<unsigned char>(mode[begin])) != 0) {
        ++begin;
    }
    while (end > begin && std::isspace(static_cast<unsigned char>(mode[end - 1])) != 0) {
        --end;
    }
    std::string out;
    out.reserve(end - begin);
    for (std::size_t i = begin; i < end; ++i) {
        out.push_back(static_cast<char>(std::tolower(static_cast<unsigned char>(mode[i]))));
    }
    return out;
}

bool IsStraightMode(std::string_view mode) {
    return mode == "similar" || mode == "parallel_sharp" || mode == "parallel_same_len" ||
           mode == "draft_angle" || mode == "dir_and_len";
}

bool IsLoopMode(std::string_view mode) {
    return mode == "loop" || mode == "curve_loop" || mode == "ring";
}

bool SeedContainedInEdges(const std::vector<EdgeRecord>& edges, const EdgeRecord& seed) {
    if (seed.display_name.empty()) {
        return true;
    }
    for (const EdgeRecord& e : edges) {
        if (e.display_name != seed.display_name) {
            continue;
        }
        if (e.measured && seed.measured) {
            if (std::fabs(e.len - seed.len) > 1.0e-3) {
                continue;
            }
            if (e.has_start && seed.has_start && e.has_end && seed.has_end) {
                const bool same_dir =
                    Dist(e.start, seed.start) <= 1.0e-2 &&
                    Dist(e.end, seed.end) <= 1.0e-2;
                const bool swapped =
                    Dist(e.start, seed.end) <= 1.0e-2 &&
                    Dist(e.end, seed.start) <= 1.0e-2;
                if (!same_dir && !swapped) {
                    continue;
                }
            }
        }
        return true;
    }
    return false;
}

std::vector<std::string> DisplayNamesForIndices(
    const std::vector<EdgeRecord>& edges,
    const std::vector<int>& indices
) {
    std::vector<std::string> dns;
    dns.reserve(indices.size());
    for (int idx : indices) {
        if (idx >= 1 && static_cast<std::size_t>(idx) <= edges.size()) {
            dns.push_back(edges[static_cast<std::size_t>(idx - 1)].display_name);
        }
    }
    return dns;
}

void AddStrVal(yyjson_mut_doc* doc, yyjson_mut_val* obj, const char* key, std::string_view value) {
    const char* data = value.data() != nullptr ? value.data() : "";
    yyjson_mut_val* val = yyjson_mut_strncpy(doc, data, value.size());
    yyjson_mut_obj_add_val(doc, obj, key, val);
}

void AddBoolVal(yyjson_mut_doc* doc, yyjson_mut_val* obj, const char* key, bool value) {
    yyjson_mut_obj_add_bool(doc, obj, key, value);
}

void AddIntVal(yyjson_mut_doc* doc, yyjson_mut_val* obj, const char* key, int value) {
    yyjson_mut_obj_add_int(doc, obj, key, static_cast<std::int64_t>(value));
}

void AddUintVal(yyjson_mut_doc* doc, yyjson_mut_val* obj, const char* key, std::uint64_t value) {
    yyjson_mut_obj_add_uint(doc, obj, key, value);
}

void AddRealVal(yyjson_mut_doc* doc, yyjson_mut_val* obj, const char* key, double value) {
    yyjson_mut_obj_add_real(doc, obj, key, value);
}

yyjson_mut_val* BuildIntArrayJson(yyjson_mut_doc* doc, const std::vector<int>& values) {
    yyjson_mut_val* arr = yyjson_mut_arr(doc);
    for (int v : values) {
        yyjson_mut_arr_add_int(doc, arr, static_cast<std::int64_t>(v));
    }
    return arr;
}

yyjson_mut_val* BuildStrArrayJson(yyjson_mut_doc* doc, const std::vector<std::string>& values) {
    yyjson_mut_val* arr = yyjson_mut_arr(doc);
    for (const std::string& v : values) {
        yyjson_mut_arr_add_val(arr, yyjson_mut_strncpy(doc, v.data(), v.size()));
    }
    return arr;
}

yyjson_mut_val* BuildSeedJson(yyjson_mut_doc* doc, const EdgeRecord& edge) {
    yyjson_mut_val* obj = yyjson_mut_obj(doc);
    AddIntVal(doc, obj, "index", edge.index);
    AddStrVal(doc, obj, "display_name", edge.display_name);
    AddStrVal(doc, obj, "edge_kind", edge.edge_kind);
    AddStrVal(doc, obj, "edge_type", edge.edge_type);
    AddStrVal(doc, obj, "body_key", edge.body_key);
    AddStrVal(doc, obj, "result_tag", edge.result_tag);
    AddBoolVal(doc, obj, "is_line", edge.is_line);
    AddBoolVal(doc, obj, "is_circle", edge.is_circle);
    AddBoolVal(doc, obj, "measured", edge.measured);
    AddRealVal(doc, obj, "len", edge.len);
    AddRealVal(doc, obj, "radius", edge.radius);
    yyjson_mut_obj_add_val(doc, obj, "face_keys", BuildStrArrayJson(doc, edge.face_keys));
    return obj;
}

yyjson_mut_val* BuildLoopSliceJson(yyjson_mut_doc* doc, const LoopSliceResult& slice) {
    yyjson_mut_val* obj = yyjson_mut_obj(doc);
    AddBoolVal(doc, obj, "ok", slice.ok);
    yyjson_mut_obj_add_val(doc, obj, "matched_indices", BuildIntArrayJson(doc, slice.matched_indices));
    AddIntVal(doc, obj, "count_a", slice.count_a);
    AddIntVal(doc, obj, "count_b", slice.count_b);
    AddIntVal(doc, obj, "max_a", slice.max_a);
    AddIntVal(doc, obj, "max_b", slice.max_b);
    AddBoolVal(doc, obj, "can_dec_a", slice.can_dec_a);
    AddBoolVal(doc, obj, "can_inc_a", slice.can_inc_a);
    AddBoolVal(doc, obj, "can_dec_b", slice.can_dec_b);
    AddBoolVal(doc, obj, "can_inc_b", slice.can_inc_b);
    AddBoolVal(doc, obj, "is_closed", slice.is_closed);
    AddStrVal(doc, obj, "stop_a", slice.stop_a);
    AddStrVal(doc, obj, "stop_b", slice.stop_b);
    return obj;
}

rpc::MethodResponse InvalidParams(std::string message) {
    rpc::MethodResponse resp;
    resp.error = rpc::RpcError{rpc::kInvalidParams, std::move(message)};
    return resp;
}

bool ParseParamsObject(yyjson_val* params, yyjson_val*& obj) noexcept {
    if (params == nullptr || yyjson_is_null(params)) {
        obj = nullptr;
        return true;
    }
    if (!yyjson_is_obj(params)) {
        return false;
    }
    obj = params;
    return true;
}

bool ReadUint64(yyjson_val* obj, const char* key, std::uint64_t& out) noexcept {
    if (obj == nullptr) {
        return false;
    }
    yyjson_val* v = yyjson_obj_get(obj, key);
    if (yyjson_is_uint(v)) {
        out = yyjson_get_uint(v);
        return true;
    }
    if (yyjson_is_sint(v)) {
        const std::int64_t s = yyjson_get_sint(v);
        if (s < 0) {
            return false;
        }
        out = static_cast<std::uint64_t>(s);
        return true;
    }
    return false;
}

bool ReadInt(yyjson_val* obj, const char* key, int& out) noexcept {
    if (obj == nullptr) {
        return false;
    }
    yyjson_val* v = yyjson_obj_get(obj, key);
    if (yyjson_is_sint(v)) {
        const std::int64_t s = yyjson_get_sint(v);
        if (s < std::numeric_limits<int>::min() || s > std::numeric_limits<int>::max()) {
            return false;
        }
        out = static_cast<int>(s);
        return true;
    }
    if (yyjson_is_uint(v)) {
        const std::uint64_t u = yyjson_get_uint(v);
        if (u > static_cast<std::uint64_t>(std::numeric_limits<int>::max())) {
            return false;
        }
        out = static_cast<int>(u);
        return true;
    }
    return false;
}

bool ReadBoolOpt(yyjson_val* obj, const char* key, bool def, bool& out) noexcept {
    if (obj == nullptr) {
        out = def;
        return true;
    }
    yyjson_val* v = yyjson_obj_get(obj, key);
    if (v == nullptr || yyjson_is_null(v)) {
        out = def;
        return true;
    }
    if (!yyjson_is_bool(v)) {
        return false;
    }
    out = yyjson_get_bool(v);
    return true;
}

bool ReadStringOpt(yyjson_val* obj, const char* key, std::string& out) {
    if (obj == nullptr) {
        out.clear();
        return true;
    }
    yyjson_val* v = yyjson_obj_get(obj, key);
    if (v == nullptr || yyjson_is_null(v)) {
        out.clear();
        return true;
    }
    if (!yyjson_is_str(v)) {
        return false;
    }
    out.assign(yyjson_get_str(v), yyjson_get_len(v));
    return true;
}

bool ReadDoubleInto(yyjson_val* obj, const char* key, double& target) noexcept {
    yyjson_val* v = yyjson_obj_get(obj, key);
    if (v == nullptr || yyjson_is_null(v)) {
        return true;
    }
    if (!yyjson_is_num(v)) {
        return false;
    }
    const double val = yyjson_get_num(v);
    if (!std::isfinite(val)) {
        return false;
    }
    target = val;
    return true;
}

bool ReadIntInto(yyjson_val* obj, const char* key, int& target) noexcept {
    yyjson_val* v = yyjson_obj_get(obj, key);
    if (v == nullptr || yyjson_is_null(v)) {
        return true;
    }
    if (yyjson_is_sint(v)) {
        const std::int64_t s = yyjson_get_sint(v);
        if (s < std::numeric_limits<int>::min() || s > std::numeric_limits<int>::max()) {
            return false;
        }
        target = static_cast<int>(s);
        return true;
    }
    if (yyjson_is_uint(v)) {
        const std::uint64_t u = yyjson_get_uint(v);
        if (u > static_cast<std::uint64_t>(std::numeric_limits<int>::max())) {
            return false;
        }
        target = static_cast<int>(u);
        return true;
    }
    return false;
}

bool ReadBoolInto(yyjson_val* obj, const char* key, bool& target) noexcept {
    yyjson_val* v = yyjson_obj_get(obj, key);
    if (v == nullptr || yyjson_is_null(v)) {
        return true;
    }
    if (!yyjson_is_bool(v)) {
        return false;
    }
    target = yyjson_get_bool(v);
    return true;
}

bool ParseMatchConfig(yyjson_val* params, MatchConfig& cfg) noexcept {
    yyjson_val* c = yyjson_obj_get(params, "config");
    if (c == nullptr || yyjson_is_null(c)) {
        return true;
    }
    if (!yyjson_is_obj(c)) {
        return false;
    }
    return ReadDoubleInto(c, "strict_dir_tol_deg", cfg.strict_dir_tol_deg) &&
           ReadDoubleInto(c, "strict_len_tol_mm", cfg.strict_len_tol_mm) &&
           ReadDoubleInto(c, "angle_tol_deg", cfg.angle_tol_deg) &&
           ReadDoubleInto(c, "len_tol_mm", cfg.len_tol_mm) &&
           ReadDoubleInto(c, "sharp_angle_tol_deg", cfg.sharp_angle_tol_deg) &&
           ReadBoolInto(c, "keep_unknown_sharp", cfg.keep_unknown_sharp) &&
           ReadBoolInto(c, "filter_tangent", cfg.filter_tangent) &&
           ReadDoubleInto(c, "vertex_eps", cfg.vertex_eps) &&
           ReadIntInto(c, "max_steps", cfg.max_steps) &&
           ReadDoubleInto(c, "tie_tol", cfg.tie_tol) &&
           ReadDoubleInto(c, "ring_dir_tol_deg", cfg.ring_dir_tol_deg) &&
           ReadIntInto(c, "max_faces", cfg.max_faces) &&
           ReadIntInto(c, "max_edges", cfg.max_edges) &&
           ReadDoubleInto(c, "max_ms", cfg.max_ms);
}

bool ParseAliveKeys(
    yyjson_val* params,
    std::optional<std::unordered_set<std::string>>& alive_keys
) {
    if (params == nullptr) {
        alive_keys.reset();
        return true;
    }
    yyjson_val* v = yyjson_obj_get(params, "alive_keys");
    if (v == nullptr || yyjson_is_null(v)) {
        alive_keys.reset();
        return true;
    }
    if (!yyjson_is_arr(v)) {
        return false;
    }
    std::unordered_set<std::string> keys;
    const std::size_t n = yyjson_arr_size(v);
    for (std::size_t i = 0; i < n; ++i) {
        yyjson_val* item = yyjson_arr_get(v, i);
        if (!yyjson_is_str(item)) {
            return false;
        }
        keys.emplace(yyjson_get_str(item), yyjson_get_len(item));
    }
    alive_keys = std::move(keys);
    return true;
}

bool ParseUint64Pair(std::string_view inst_key, std::uint32_t& pid, std::uint64_t& ctime) noexcept {
    const std::size_t sep = inst_key.find('|');
    if (sep == std::string_view::npos) {
        return false;
    }
    std::uint32_t parsed_pid = 0;
    std::uint64_t parsed_ctime = 0;
    const auto pid_res = std::from_chars(
        inst_key.data(), inst_key.data() + sep, parsed_pid, 10
    );
    if (pid_res.ec != std::errc{} || pid_res.ptr != inst_key.data() + sep) {
        return false;
    }
    const char* ctime_first = inst_key.data() + sep + 1;
    const char* ctime_last = inst_key.data() + inst_key.size();
    const auto ctime_res = std::from_chars(ctime_first, ctime_last, parsed_ctime, 10);
    if (ctime_res.ec != std::errc{} || ctime_res.ptr != ctime_last) {
        return false;
    }
    if (parsed_pid == 0 || parsed_ctime == 0) {
        return false;
    }
    pid = parsed_pid;
    ctime = parsed_ctime;
    return true;
}

} // namespace

std::string ComputeSelectionSignature(const SelectionSnapshot& snap) {
    if (snap.all_edges.empty()) {
        return "";
    }

    std::vector<std::string> keys;
    keys.reserve(snap.all_edges.size());
    for (const EdgeRecord& e : snap.all_edges) {
        std::vector<std::string> face_keys = e.face_keys;
        std::string edge_kind = e.edge_kind;
        if (face_keys.empty() || edge_kind.empty()) {
            const BRepParseResult parsed = ParseBRepDisplayName(e.display_name);
            if (face_keys.empty()) {
                face_keys = parsed.face_keys;
            }
            if (edge_kind.empty()) {
                edge_kind = parsed.edge_kind;
            }
        }
        if (edge_kind.empty()) {
            edge_kind = "Other";
        }

        if (!face_keys.empty()) {
            std::sort(face_keys.begin(), face_keys.end());
            std::string key = edge_kind + "(";
            for (std::size_t i = 0; i < face_keys.size(); ++i) {
                if (i != 0) {
                    key += ',';
                }
                key += face_keys[i];
            }
            key += ')';

            if (e.measured || e.has_mid || e.has_dir || e.len > 0.0) {
                key += '#';
                key += FormatFixed(e.len, 2);

                Vec3 mid = e.mid;
                if (!e.has_mid && e.has_start && e.has_end) {
                    mid.x = (e.start.x + e.end.x) * 0.5;
                    mid.y = (e.start.y + e.end.y) * 0.5;
                    mid.z = (e.start.z + e.end.z) * 0.5;
                }
                key += '@';
                key += FormatFixed(mid.x, 2);
                key += ',';
                key += FormatFixed(mid.y, 2);
                key += ',';
                key += FormatFixed(mid.z, 2);

                Vec3 dir = e.dir;
                const double dir_len = VecLen(dir);
                if (dir_len > kEps) {
                    dir = VecScale(dir, 1.0 / dir_len);
                }
                double comps[3] = {dir.x, dir.y, dir.z};
                bool flip = false;
                for (double c : comps) {
                    if (std::fabs(c) <= 1.0e-9) {
                        continue;
                    }
                    if (c < 0.0) {
                        flip = true;
                    }
                    break;
                }
                if (flip) {
                    for (double& c : comps) {
                        c = -c;
                    }
                }
                for (double& c : comps) {
                    if (std::fabs(c) <= 1.0e-9) {
                        c = 0.0;
                    }
                }
                key += '~';
                key += FormatFixed(comps[0], 3);
                key += ',';
                key += FormatFixed(comps[1], 3);
                key += ',';
                key += FormatFixed(comps[2], 3);
            }
            keys.push_back(std::move(key));
        } else if (!e.display_name.empty()) {
            keys.push_back(StripAsciiWhitespace(e.display_name));
        } else {
            return "n" + std::to_string(snap.all_edges.size()) + ":unkeyed";
        }
    }

    std::sort(keys.begin(), keys.end());
    std::string joined;
    for (std::size_t i = 0; i < keys.size(); ++i) {
        if (i != 0) {
            joined += '|';
        }
        joined += keys[i];
    }
    return "n" + std::to_string(keys.size()) + ":" + joined;
}

EdgeAdvisorEngine::EdgeAdvisorEngine(catia::CatiaPlatform& platform)
    : com_port_(std::make_unique<Win32CatiaEdgeComPort>(platform)),
      instance_resolver_([&platform](std::uint64_t hwnd) -> InstanceIdentity {
          InstanceIdentity ident;
          ident.pid = platform.ResolvePidFromHwnd(hwnd);
          if (ident.pid != 0u) {
              ident.ctime = platform.GetProcessCreationTime(ident.pid);
              ident.inst_key = EdgeCache::MakeInstanceKey(ident.pid, ident.ctime);
          }
          return ident;
      }),
      dialog_probe_([](std::uint64_t hwnd) {
          return IsFilletOrChamferDialogActive(hwnd);
      }),
      ctime_lookup_([&platform](std::uint32_t pid) {
          return platform.GetProcessCreationTime(pid);
      }) {}

EdgeAdvisorEngine::EdgeAdvisorEngine(
    std::unique_ptr<ICatiaEdgeComPort> com_port,
    InstanceResolverFn instance_resolver,
    DialogProbeFn dialog_probe,
    EdgeCache::CtimeLookupFn ctime_lookup
)
    : com_port_(std::move(com_port)),
      instance_resolver_(std::move(instance_resolver)),
      dialog_probe_(std::move(dialog_probe)),
      ctime_lookup_(std::move(ctime_lookup)) {}

InstanceIdentity EdgeAdvisorEngine::ResolveInstance(std::uint64_t hwnd) const {
    if (instance_resolver_) {
        return instance_resolver_(hwnd);
    }
    return InstanceIdentity{};
}

SnapshotOutput EdgeAdvisorEngine::Snapshot(
    std::uint64_t hwnd,
    bool allow_dialog_mode,
    std::string_view prev_raw_dn_sig
) {
    SnapshotOutput out;
    const InstanceIdentity ident = ResolveInstance(hwnd);
    out.pid = ident.pid;
    out.ctime = ident.ctime;
    out.inst_key = ident.inst_key;
    if (ident.inst_key.empty()) {
        out.reason = "NO_APP";
        return out;
    }

    const bool dialog_active = (allow_dialog_mode && dialog_probe_) ? dialog_probe_(hwnd) : false;
    out.dialog_active = dialog_active;

    std::optional<SelectionSnapshot> prev_copy;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        const auto it = sessions_.find(ident.inst_key);
        if (it != sessions_.end() && it->second.last_snapshot.has_value()) {
            const SelectionSnapshot& last = *it->second.last_snapshot;
            if (prev_raw_dn_sig.empty() || last.raw_dn_sig == prev_raw_dn_sig) {
                prev_copy = last;
            }
        }
    }

    const SelectionSnapshot snap = com_port_->ReadSelectionSnapshot(
        hwnd, allow_dialog_mode, prev_copy.has_value() ? &*prev_copy : nullptr
    );

    out.ok = snap.ok;
    out.reason = snap.reason;
    out.doc_name = snap.doc_name;
    out.wb_id = snap.wb_id;
    out.is_part_design = snap.is_part_design;
    out.count = snap.count;
    out.is_single_edge = snap.is_single_edge;
    out.is_dialog_mode = snap.is_dialog_mode;
    out.raw_dn_sig = snap.raw_dn_sig;
    out.reused = snap.reused;
    out.seed = snap.seed;
    out.sig = ComputeSelectionSignature(snap);

    bool is_line = true;
    for (const EdgeRecord& e : snap.all_edges) {
        if (!e.is_line) {
            is_line = false;
            break;
        }
    }
    out.is_line = is_line;

    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (!snap.ok || snap.count == 0) {
            const auto it = sessions_.find(ident.inst_key);
            if (it != sessions_.end()) {
                SessionState& sess = it->second;
                sess.last_seed.reset();
                sess.last_seed_doc_name.clear();
                ClearLoopState(sess);
            }
        }
        if (snap.ok) {
            SessionState& sess = sessions_[ident.inst_key];
            sess.pid = ident.pid;
            sess.ctime = ident.ctime;
            if (!snap.doc_name.empty() && snap.doc_name != sess.last_doc_name) {
                sess.face_geoms.clear();
                sess.last_part_sig.clear();
                sess.last_body_key.clear();
                sess.last_seed.reset();
                sess.last_seed_doc_name.clear();
                ClearLoopState(sess);
                sess.last_doc_name = snap.doc_name;
            }
            if (snap.is_single_edge && snap.seed.has_value()) {
                sess.last_seed = *snap.seed;
                sess.last_seed_doc_name = snap.doc_name;
            }
            if (snap.seed.has_value() && !sess.last_body_key.empty() &&
                !snap.seed->body_key.empty() &&
                snap.seed->body_key != sess.last_body_key) {
                ClearLoopState(sess);
            }
            sess.last_snapshot = snap;
        }
    }
    return out;
}

MatchOutput EdgeAdvisorEngine::Match(
    std::uint64_t hwnd,
    std::string_view mode,
    bool apply,
    bool append,
    const MatchConfig& cfg
) {
    MatchOutput out;
    const InstanceIdentity ident = ResolveInstance(hwnd);
    if (ident.inst_key.empty()) {
        out.reason = "NO_APP";
        return out;
    }

    const std::string mode_norm = NormalizeMode(mode);
    if (mode_norm.empty()) {
        out.reason = "INVALID_MODE";
        return out;
    }
    out.mode = mode_norm;

    std::optional<SelectionSnapshot> prev_copy;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        const auto it = sessions_.find(ident.inst_key);
        if (it != sessions_.end() && it->second.last_snapshot.has_value()) {
            prev_copy = it->second.last_snapshot;
        }
    }

    const SelectionSnapshot fresh = com_port_->ReadSelectionSnapshot(
        hwnd, false, prev_copy.has_value() ? &*prev_copy : nullptr
    );

    if (!fresh.ok || fresh.count <= 0) {
        {
            std::lock_guard<std::mutex> lock(mutex_);
            SessionState& sess = sessions_[ident.inst_key];
            sess.pid = ident.pid;
            sess.ctime = ident.ctime;
            sess.last_seed.reset();
            sess.last_seed_doc_name.clear();
            ClearLoopState(sess);
        }
        out.reason = "NO_SEED";
        out.message = "未读取到种子边";
        return out;
    }

    std::optional<EdgeRecord> resolved_seed;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        SessionState& sess = sessions_[ident.inst_key];
        sess.pid = ident.pid;
        sess.ctime = ident.ctime;
        if (!fresh.doc_name.empty() && fresh.doc_name != sess.last_doc_name) {
            sess.face_geoms.clear();
            sess.last_part_sig.clear();
            sess.last_body_key.clear();
            sess.last_seed.reset();
            sess.last_seed_doc_name.clear();
            ClearLoopState(sess);
            sess.last_doc_name = fresh.doc_name;
        }
        if (fresh.is_single_edge && fresh.seed.has_value()) {
            resolved_seed = *fresh.seed;
            sess.last_seed = *fresh.seed;
            sess.last_seed_doc_name = fresh.doc_name;
        } else if (fresh.count > 1 && sess.last_seed.has_value() &&
                   sess.last_seed_doc_name == fresh.doc_name) {
            for (const EdgeRecord& e : fresh.all_edges) {
                if (e.display_name == sess.last_seed->display_name) {
                    resolved_seed = *sess.last_seed;
                    break;
                }
            }
        }
        if (resolved_seed.has_value()) {
            sess.last_snapshot = fresh;
            if (mode_norm != "loop" && mode_norm != "curve_loop") {
                ClearLoopState(sess);
            }
            if (!sess.loop_body_key.empty() && !resolved_seed->body_key.empty() &&
                resolved_seed->body_key != sess.loop_body_key) {
                ClearLoopState(sess);
            }
        }
    }
    if (!resolved_seed.has_value()) {
        out.reason = "NO_SEED";
        out.message = "未读取到种子边";
        return out;
    }
    const EdgeRecord seed = *resolved_seed;

    std::string last_doc_name;
    std::string last_part_sig;
    FaceGeomMap face_geoms;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        const auto it = sessions_.find(ident.inst_key);
        if (it != sessions_.end()) {
            last_doc_name = it->second.last_doc_name;
            last_part_sig = it->second.last_part_sig;
            face_geoms = it->second.face_geoms;
        }
    }

    std::string doc_name = !fresh.doc_name.empty() ? fresh.doc_name : last_doc_name;
    std::string body_key = seed.body_key;
    std::vector<EdgeRecord> cand_edges;
    int total_seen = 0;
    double elapsed_ms = 0.0;
    bool truncated = false;
    bool fused = false;
    std::string scan_reason;
    std::string scan_message;

    const std::string live_part_sig = com_port_->ProbePartSignature(hwnd, seed.body_key);
    if (!live_part_sig.empty() && !last_part_sig.empty() &&
        live_part_sig != last_part_sig) {
        {
            std::lock_guard<std::mutex> lock(mutex_);
            SessionState& sess = sessions_[ident.inst_key];
            sess.face_geoms.clear();
            sess.last_part_sig.clear();
            ClearLoopState(sess);
        }
        face_geoms.clear();
        last_part_sig.clear();
    }

    if (!live_part_sig.empty() && live_part_sig == last_part_sig &&
        !seed.body_key.empty() && !doc_name.empty()) {
        const std::string ck = EdgeCache::MakeCacheKey(
            ident.inst_key, doc_name, "body", seed.body_key, live_part_sig
        );
        const auto cached = cache_.Get(ck);
        if (cached.has_value() && !cached->truncated &&
            SeedContainedInEdges(cached->edges, seed)) {
            cand_edges = cached->edges;
            total_seen = cached->total_seen;
            truncated = cached->truncated;
            out.from_cache = true;
            {
                std::lock_guard<std::mutex> lock(mutex_);
                ++cache_hits_;
            }
        }
    }

    if (!out.from_cache) {
        ScanOptions scan_opts;
        scan_opts.scan_mode = mode_norm;
        scan_opts.max_edges = cfg.max_edges;
        scan_opts.max_ms = cfg.max_ms;
        scan_opts.scoped_edge_queries = cache_.BuildScopedQueries("edge", ident.inst_key);
        scan_opts.bfs_selector = [](
            const std::vector<EdgeRecord>& edges,
            int seed_idx,
            int max_hops,
            int max_nodes
        ) {
            return BuildFaceGraphBfsIndices(edges, seed_idx, max_hops, max_nodes).indices;
        };

        const PortScanOutput scan_out = com_port_->ScanBodyEdges(hwnd, seed, scan_opts);
        {
            std::lock_guard<std::mutex> lock(mutex_);
            ++total_scans_;
        }
        if (!scan_out.used_query.empty()) {
            cache_.RecordWorkingQuery("edge", ident.inst_key, scan_out.used_query);
        }

        total_seen = scan_out.scan.total_seen;
        elapsed_ms = scan_out.scan.elapsed_ms;
        truncated = scan_out.scan.truncated;
        fused = scan_out.scan.fused;
        scan_reason = scan_out.scan.reason;
        scan_message = scan_out.scan.message;
        if (!scan_out.scan.body_key.empty()) {
            body_key = scan_out.scan.body_key;
        }

        if (!scan_out.scan.ok) {
            out.ok = false;
            out.reason = scan_reason;
            out.message = scan_message;
            out.total_seen = total_seen;
            out.elapsed_ms = elapsed_ms;
            out.truncated = truncated;
            out.fused = fused;
            out.body_key = body_key;
            return out;
        }

        cand_edges = scan_out.scan.edges;
        const std::string part_signature = scan_out.part_signature;
        const std::string scan_doc = !scan_out.doc_name.empty() ? scan_out.doc_name : doc_name;
        const bool full_body = !scan_out.scan.truncated && !part_signature.empty() &&
                               static_cast<int>(cand_edges.size()) >= scan_out.scan.total_seen;
        if (full_body) {
            CachedScanEntry entry;
            entry.inst_key = ident.inst_key;
            entry.pid = ident.pid;
            entry.ctime = ident.ctime;
            entry.edges = cand_edges;
            entry.truncated = false;
            entry.total_seen = scan_out.scan.total_seen;
            const std::string ck = EdgeCache::MakeCacheKey(
                ident.inst_key, scan_doc, "body", body_key, part_signature
            );
            cache_.Put(ck, std::move(entry));
        }
        {
            std::lock_guard<std::mutex> lock(mutex_);
            SessionState& sess = sessions_[ident.inst_key];
            sess.pid = ident.pid;
            sess.ctime = ident.ctime;
            if (part_signature != sess.last_part_sig) {
                sess.face_geoms.clear();
                face_geoms.clear();
            }
            sess.last_part_sig = part_signature;
            sess.last_doc_name = scan_doc;
            sess.last_body_key = body_key;
        }
        last_part_sig = part_signature;
        doc_name = scan_doc;
    }

    out.total_seen = total_seen;
    out.elapsed_ms = elapsed_ms;
    out.truncated = truncated;
    out.fused = fused;
    out.body_key = body_key;

    // Lazy face geometry fetch for straight/loop modes.
    std::vector<EdgeRecord> face_targets;
    std::vector<std::string> needed_face_keys;
    if (IsStraightMode(mode_norm)) {
        double eff_angle = cfg.angle_tol_deg;
        double eff_len = cfg.len_tol_mm;
        if (mode_norm == "parallel_sharp") {
            eff_angle = cfg.strict_dir_tol_deg;
            eff_len = -1.0;
        } else if (mode_norm == "parallel_same_len") {
            eff_angle = cfg.strict_dir_tol_deg;
            eff_len = cfg.strict_len_tol_mm;
        } else if (mode_norm == "draft_angle") {
            eff_angle = cfg.angle_tol_deg;
            eff_len = cfg.strict_len_tol_mm;
        }
        if (eff_angle == 0.0) {
            eff_angle = 0.01;
        }
        if (eff_len == 0.0) {
            eff_len = 0.001;
        }

        auto append_edge_face_keys = [&](const EdgeRecord& rec) {
            if (!rec.face_keys.empty()) {
                for (const std::string& fk : rec.face_keys) {
                    if (!fk.empty()) {
                        needed_face_keys.push_back(fk);
                    }
                }
            } else if (!rec.display_name.empty()) {
                const BRepParseResult parsed = ParseBRepDisplayName(rec.display_name);
                for (const std::string& fk : parsed.face_keys) {
                    if (!fk.empty()) {
                        needed_face_keys.push_back(fk);
                    }
                }
            }
        };

        for (const EdgeRecord& e : cand_edges) {
            if (!e.is_line) {
                continue;
            }
            if (eff_angle > 0.0 && e.has_dir && seed.has_dir &&
                AngleDegBetweenDirs(e.dir, seed.dir, true) > eff_angle) {
                continue;
            }
            if (eff_len >= 0.0 && e.measured && seed.measured &&
                std::fabs(e.len - seed.len) > eff_len) {
                continue;
            }
            face_targets.push_back(e);
            append_edge_face_keys(e);
        }
    } else if (IsLoopMode(mode_norm)) {
        for (const EdgeRecord& e : cand_edges) {
            if (!e.measured) {
                continue;
            }
            if (!e.face_keys.empty()) {
                face_targets.push_back(e);
                for (const std::string& fk : e.face_keys) {
                    if (!fk.empty()) {
                        needed_face_keys.push_back(fk);
                    }
                }
            } else if (!e.display_name.empty()) {
                const BRepParseResult parsed = ParseBRepDisplayName(e.display_name);
                if (!parsed.face_keys.empty()) {
                    face_targets.push_back(e);
                    for (const std::string& fk : parsed.face_keys) {
                        if (!fk.empty()) {
                            needed_face_keys.push_back(fk);
                        }
                    }
                }
            }
        }
    }

    std::vector<std::string> missing_keys;
    if (!needed_face_keys.empty()) {
        std::sort(needed_face_keys.begin(), needed_face_keys.end());
        needed_face_keys.erase(
            std::unique(needed_face_keys.begin(), needed_face_keys.end()),
            needed_face_keys.end()
        );
        for (const std::string& fk : needed_face_keys) {
            if (face_geoms.find(fk) == face_geoms.end()) {
                missing_keys.push_back(fk);
            }
        }
    }

    if (!missing_keys.empty()) {
        FaceFetchOptions face_opts;
        face_opts.max_faces = cfg.max_faces;
        face_opts.max_ms = cfg.max_ms;
        face_opts.scoped_face_queries = cache_.BuildScopedQueries("face", ident.inst_key);
        const PortFaceOutput face_out = com_port_->EnsureFaceGeoms(
            hwnd, face_targets, missing_keys, face_opts
        );
        if (!face_out.used_query.empty()) {
            cache_.RecordWorkingQuery("face", ident.inst_key, face_out.used_query);
        }
        for (const auto& [key, geom] : face_out.resolved) {
            face_geoms[key] = geom;
        }
        std::lock_guard<std::mutex> lock(mutex_);
        SessionState& sess = sessions_[ident.inst_key];
        sess.face_geoms = face_geoms;
    }

    MatchConfig eff_cfg = cfg;
    eff_cfg.filter_tangent = true;
    if (mode_norm == "dir_and_len") {
        if (eff_cfg.angle_tol_deg == 0.0) {
            eff_cfg.angle_tol_deg = 0.01;
        }
        if (eff_cfg.len_tol_mm < 0.0) {
            eff_cfg.len_tol_mm = 1.0e9;
        } else if (eff_cfg.len_tol_mm == 0.0) {
            eff_cfg.len_tol_mm = 0.001;
        }
    }

    const MatchResult match_res = MatchEdges(seed, cand_edges, mode_norm, eff_cfg, face_geoms);
    if (!match_res.ok) {
        out.ok = false;
        out.reason = "MATCH_FAILED";
        out.message = match_res.message;
        return out;
    }

    out.ok = true;
    out.message = match_res.message;
    out.matched_count = static_cast<int>(match_res.matched_indices.size());
    out.matched_indices = match_res.matched_indices;
    out.unknown_count = match_res.unknown_count;

    if (mode_norm == "loop" || mode_norm == "curve_loop") {
        out.loop = SliceLoopSelection(match_res, match_res.count_a, match_res.count_b);
        std::lock_guard<std::mutex> lock(mutex_);
        SessionState& sess = sessions_[ident.inst_key];
        sess.loop_plan = match_res;
        sess.loop_edges = cand_edges;
        sess.loop_body_key = body_key;
        sess.loop_doc_name = doc_name;
        sess.loop_part_sig = last_part_sig;
        sess.loop_count_a = match_res.count_a;
        sess.loop_count_b = match_res.count_b;
    }

    if (apply && !match_res.matched_indices.empty()) {
        const std::vector<std::string> dns =
            DisplayNamesForIndices(cand_edges, match_res.matched_indices);
        const ApplySelectionResult apply_res = com_port_->ApplySelection(
            hwnd, body_key, dns, append, cache_.BuildScopedQueries("edge", ident.inst_key)
        );
        out.applied = apply_res.ok;
        out.applied_count = apply_res.applied_count;
        if (!apply_res.ok) {
            out.reason = apply_res.reason;
            out.message = apply_res.message;
        }
    }
    return out;
}

SliceLoopOutput EdgeAdvisorEngine::SliceLoop(
    std::uint64_t hwnd,
    int count_a,
    int count_b,
    bool apply,
    bool append
) {
    SliceLoopOutput out;
    const InstanceIdentity ident = ResolveInstance(hwnd);
    std::optional<MatchResult> plan;
    std::vector<EdgeRecord> loop_edges;
    std::string loop_body_key;
    std::string loop_part_sig;
    if (!ident.inst_key.empty()) {
        std::lock_guard<std::mutex> lock(mutex_);
        const auto it = sessions_.find(ident.inst_key);
        if (it != sessions_.end()) {
            plan = it->second.loop_plan;
            loop_edges = it->second.loop_edges;
            loop_body_key = it->second.loop_body_key;
            loop_part_sig = it->second.loop_part_sig;
        }
    }
    if (!plan.has_value() || loop_edges.empty()) {
        out.ok = false;
        out.reason = "NO_LOOP_PLAN";
        return out;
    }
    if (!loop_part_sig.empty()) {
        const std::string live_sig = com_port_->ProbePartSignature(hwnd, loop_body_key);
        if (!live_sig.empty() && live_sig != loop_part_sig) {
            {
                std::lock_guard<std::mutex> lock(mutex_);
                const auto it = sessions_.find(ident.inst_key);
                if (it != sessions_.end()) {
                    ClearLoopState(it->second);
                }
            }
            out.ok = false;
            out.reason = "LOOP_STALE";
            out.message = "模型已变更，请重新触发 Loop";
            return out;
        }
    }

    const LoopSliceResult slice = SliceLoopSelection(*plan, count_a, count_b);
    if (!slice.ok) {
        out.ok = false;
        out.reason = "SLICE_FAILED";
        return out;
    }
    out.ok = true;
    out.slice = slice;

    {
        std::lock_guard<std::mutex> lock(mutex_);
        const auto it = sessions_.find(ident.inst_key);
        if (it != sessions_.end()) {
            it->second.loop_count_a = slice.count_a;
            it->second.loop_count_b = slice.count_b;
        }
    }

    if (apply && !slice.matched_indices.empty()) {
        const std::vector<std::string> dns =
            DisplayNamesForIndices(loop_edges, slice.matched_indices);
        const ApplySelectionResult apply_res = com_port_->ApplySelection(
            hwnd, loop_body_key, dns, append, cache_.BuildScopedQueries("edge", ident.inst_key)
        );
        out.applied = apply_res.ok;
        out.applied_count = apply_res.applied_count;
        if (!apply_res.ok) {
            out.reason = apply_res.reason;
            out.message = apply_res.message;
        }
    }
    return out;
}

TriggerCommandOutput EdgeAdvisorEngine::TriggerCommand(
    std::uint64_t hwnd,
    std::string_view cmd_kind
) {
    TriggerCommandOutput out;
    out.cmd_kind = std::string(cmd_kind);
    out.ok = com_port_->TriggerPartCommand(hwnd, cmd_kind);
    if (!out.ok) {
        out.error = "TRIGGER_FAILED";
    }
    return out;
}

bool EdgeAdvisorEngine::IsDialogActive(std::uint64_t hwnd) const {
    return dialog_probe_ ? dialog_probe_(hwnd) : false;
}

std::size_t EdgeAdvisorEngine::ClearCache(std::uint64_t hwnd, std::string_view inst_key) {
    std::string key(inst_key);
    const bool scoped_request = !key.empty() || hwnd != 0u;
    if (key.empty() && hwnd != 0u) {
        key = ResolveInstance(hwnd).inst_key;
        if (key.empty()) {
            return 0;
        }
    }
    std::size_t removed = 0;
    if (!scoped_request) {
        removed = cache_.Size();
        cache_.Clear();
        std::lock_guard<std::mutex> lock(mutex_);
        for (auto& entry : sessions_) {
            entry.second.face_geoms.clear();
            entry.second.last_part_sig.clear();
            ClearLoopState(entry.second);
        }
    } else {
        removed = cache_.ClearForInstance(key);
        std::lock_guard<std::mutex> lock(mutex_);
        const auto it = sessions_.find(key);
        if (it != sessions_.end()) {
            it->second.face_geoms.clear();
            it->second.last_part_sig.clear();
            ClearLoopState(it->second);
        }
    }
    return removed;
}

std::size_t EdgeAdvisorEngine::EvictDead(const std::unordered_set<std::string>* alive_keys) {
    const std::size_t evicted = cache_.EvictDead(alive_keys, ctime_lookup_);
    std::lock_guard<std::mutex> lock(mutex_);
    for (auto it = sessions_.begin(); it != sessions_.end();) {
        bool dead = false;
        if (alive_keys != nullptr) {
            dead = alive_keys->find(it->first) == alive_keys->end();
        } else if (ctime_lookup_) {
            std::uint32_t pid = 0;
            std::uint64_t ctime = 0;
            if (!ParseUint64Pair(it->first, pid, ctime)) {
                dead = true;
            } else {
                dead = ctime_lookup_(pid) != ctime;
            }
        }
        if (dead) {
            it = sessions_.erase(it);
        } else {
            ++it;
        }
    }
    return evicted;
}

EngineStatus EdgeAdvisorEngine::GetStatus() const {
    EngineStatus status;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        status.active_sessions = sessions_.size();
        status.total_scans = total_scans_;
        status.cache_hits = cache_hits_;
    }
    status.cache_size = cache_.Size();
    return status;
}

void RegisterEdgeRpcMethods(rpc::JsonRpcDispatcher& dispatcher, EdgeAdvisorEngine& engine) {
    dispatcher.RegisterMethod("edge.snapshot", [&engine](yyjson_val* params, yyjson_mut_doc* out_doc) {
        yyjson_val* obj = nullptr;
        if (!ParseParamsObject(params, obj)) {
            return InvalidParams("edge.snapshot: params must be an object");
        }
        std::uint64_t hwnd = 0;
        bool allow_dialog_mode = false;
        std::string prev_raw_dn_sig;
        if (!ReadUint64(obj, "hwnd", hwnd) || hwnd == 0u) {
            return InvalidParams("edge.snapshot: hwnd must be a positive uint64");
        }
        if (!ReadBoolOpt(obj, "allow_dialog_mode", false, allow_dialog_mode)) {
            return InvalidParams("edge.snapshot: allow_dialog_mode must be a bool");
        }
        if (!ReadStringOpt(obj, "prev_raw_dn_sig", prev_raw_dn_sig)) {
            return InvalidParams("edge.snapshot: prev_raw_dn_sig must be a string");
        }

        const SnapshotOutput out = engine.Snapshot(hwnd, allow_dialog_mode, prev_raw_dn_sig);
        yyjson_mut_val* result = yyjson_mut_obj(out_doc);
        AddBoolVal(out_doc, result, "ok", out.ok);
        AddStrVal(out_doc, result, "reason", out.reason);
        AddStrVal(out_doc, result, "inst_key", out.inst_key);
        AddUintVal(out_doc, result, "pid", out.pid);
        AddUintVal(out_doc, result, "ctime", out.ctime);
        AddStrVal(out_doc, result, "doc_name", out.doc_name);
        AddStrVal(out_doc, result, "wb_id", out.wb_id);
        AddBoolVal(out_doc, result, "is_part_design", out.is_part_design);
        AddIntVal(out_doc, result, "count", out.count);
        AddBoolVal(out_doc, result, "is_single_edge", out.is_single_edge);
        AddBoolVal(out_doc, result, "is_line", out.is_line);
        AddBoolVal(out_doc, result, "is_dialog_mode", out.is_dialog_mode);
        AddBoolVal(out_doc, result, "dialog_active", out.dialog_active);
        AddStrVal(out_doc, result, "raw_dn_sig", out.raw_dn_sig);
        AddStrVal(out_doc, result, "sig", out.sig);
        AddBoolVal(out_doc, result, "reused", out.reused);
        if (out.seed.has_value()) {
            yyjson_mut_obj_add_val(out_doc, result, "seed", BuildSeedJson(out_doc, *out.seed));
        } else {
            yyjson_mut_obj_add_null(out_doc, result, "seed");
        }
        rpc::MethodResponse resp;
        resp.result = result;
        return resp;
    });

    dispatcher.RegisterMethod("edge.match", [&engine](yyjson_val* params, yyjson_mut_doc* out_doc) {
        yyjson_val* obj = nullptr;
        if (!ParseParamsObject(params, obj)) {
            return InvalidParams("edge.match: params must be an object");
        }
        std::uint64_t hwnd = 0;
        std::string mode;
        bool apply = true;
        bool append = false;
        MatchConfig cfg;
        if (!ReadUint64(obj, "hwnd", hwnd) || hwnd == 0u) {
            return InvalidParams("edge.match: hwnd must be a positive uint64");
        }
        if (!ReadStringOpt(obj, "mode", mode) || mode.empty()) {
            return InvalidParams("edge.match: mode must be a non-empty string");
        }
        if (!ReadBoolOpt(obj, "apply", true, apply)) {
            return InvalidParams("edge.match: apply must be a bool");
        }
        if (!ReadBoolOpt(obj, "append", false, append)) {
            return InvalidParams("edge.match: append must be a bool");
        }
        if (!ParseMatchConfig(obj, cfg)) {
            return InvalidParams("edge.match: config has an invalid field type");
        }

        const MatchOutput out = engine.Match(hwnd, mode, apply, append, cfg);
        yyjson_mut_val* result = yyjson_mut_obj(out_doc);
        AddBoolVal(out_doc, result, "ok", out.ok);
        AddStrVal(out_doc, result, "reason", out.reason);
        AddStrVal(out_doc, result, "message", out.message);
        AddStrVal(out_doc, result, "mode", out.mode);
        AddIntVal(out_doc, result, "matched_count", out.matched_count);
        yyjson_mut_obj_add_val(
            out_doc, result, "matched_indices", BuildIntArrayJson(out_doc, out.matched_indices)
        );
        AddIntVal(out_doc, result, "unknown_count", out.unknown_count);
        AddBoolVal(out_doc, result, "from_cache", out.from_cache);
        AddIntVal(out_doc, result, "total_seen", out.total_seen);
        AddRealVal(out_doc, result, "elapsed_ms", out.elapsed_ms);
        AddBoolVal(out_doc, result, "truncated", out.truncated);
        AddBoolVal(out_doc, result, "fused", out.fused);
        AddStrVal(out_doc, result, "body_key", out.body_key);
        AddBoolVal(out_doc, result, "applied", out.applied);
        AddIntVal(out_doc, result, "applied_count", out.applied_count);
        if (out.loop.has_value()) {
            yyjson_mut_obj_add_val(
                out_doc, result, "loop", BuildLoopSliceJson(out_doc, *out.loop)
            );
        } else {
            yyjson_mut_obj_add_null(out_doc, result, "loop");
        }
        rpc::MethodResponse resp;
        resp.result = result;
        return resp;
    });

    dispatcher.RegisterMethod("edge.slice_loop", [&engine](yyjson_val* params, yyjson_mut_doc* out_doc) {
        yyjson_val* obj = nullptr;
        if (!ParseParamsObject(params, obj)) {
            return InvalidParams("edge.slice_loop: params must be an object");
        }
        std::uint64_t hwnd = 0;
        int count_a = 0;
        int count_b = 0;
        bool apply = true;
        bool append = false;
        if (!ReadUint64(obj, "hwnd", hwnd) || hwnd == 0u) {
            return InvalidParams("edge.slice_loop: hwnd must be a positive uint64");
        }
        if (!ReadInt(obj, "count_a", count_a)) {
            return InvalidParams("edge.slice_loop: count_a must be an int");
        }
        if (!ReadInt(obj, "count_b", count_b)) {
            return InvalidParams("edge.slice_loop: count_b must be an int");
        }
        if (!ReadBoolOpt(obj, "apply", true, apply)) {
            return InvalidParams("edge.slice_loop: apply must be a bool");
        }
        if (!ReadBoolOpt(obj, "append", false, append)) {
            return InvalidParams("edge.slice_loop: append must be a bool");
        }

        const SliceLoopOutput out = engine.SliceLoop(hwnd, count_a, count_b, apply, append);
        yyjson_mut_val* result = yyjson_mut_obj(out_doc);
        AddBoolVal(out_doc, result, "ok", out.ok);
        AddStrVal(out_doc, result, "reason", out.reason);
        AddStrVal(out_doc, result, "message", out.message);
        AddBoolVal(out_doc, result, "applied", out.applied);
        AddIntVal(out_doc, result, "applied_count", out.applied_count);
        yyjson_mut_obj_add_val(
            out_doc, result, "matched_indices", BuildIntArrayJson(out_doc, out.slice.matched_indices)
        );
        AddIntVal(out_doc, result, "count_a", out.slice.count_a);
        AddIntVal(out_doc, result, "count_b", out.slice.count_b);
        AddIntVal(out_doc, result, "max_a", out.slice.max_a);
        AddIntVal(out_doc, result, "max_b", out.slice.max_b);
        AddBoolVal(out_doc, result, "can_dec_a", out.slice.can_dec_a);
        AddBoolVal(out_doc, result, "can_inc_a", out.slice.can_inc_a);
        AddBoolVal(out_doc, result, "can_dec_b", out.slice.can_dec_b);
        AddBoolVal(out_doc, result, "can_inc_b", out.slice.can_inc_b);
        AddBoolVal(out_doc, result, "is_closed", out.slice.is_closed);
        AddStrVal(out_doc, result, "stop_a", out.slice.stop_a);
        AddStrVal(out_doc, result, "stop_b", out.slice.stop_b);
        rpc::MethodResponse resp;
        resp.result = result;
        return resp;
    });

    dispatcher.RegisterMethod(
        "edge.trigger_command",
        [&engine](yyjson_val* params, yyjson_mut_doc* out_doc) {
            yyjson_val* obj = nullptr;
            if (!ParseParamsObject(params, obj)) {
                return InvalidParams("edge.trigger_command: params must be an object");
            }
            std::uint64_t hwnd = 0;
            std::string cmd_kind;
            if (!ReadUint64(obj, "hwnd", hwnd) || hwnd == 0u) {
                return InvalidParams("edge.trigger_command: hwnd must be a positive uint64");
            }
            if (!ReadStringOpt(obj, "cmd_kind", cmd_kind) || cmd_kind.empty()) {
                return InvalidParams("edge.trigger_command: cmd_kind must be a non-empty string");
            }
            const TriggerCommandOutput out = engine.TriggerCommand(hwnd, cmd_kind);
            yyjson_mut_val* result = yyjson_mut_obj(out_doc);
            AddBoolVal(out_doc, result, "ok", out.ok);
            AddStrVal(out_doc, result, "cmd_kind", out.cmd_kind);
            AddStrVal(out_doc, result, "error", out.error);
            rpc::MethodResponse resp;
            resp.result = result;
            return resp;
        }
    );

    dispatcher.RegisterMethod("edge.dialog_active", [&engine](yyjson_val* params, yyjson_mut_doc* out_doc) {
        yyjson_val* obj = nullptr;
        if (!ParseParamsObject(params, obj)) {
            return InvalidParams("edge.dialog_active: params must be an object");
        }
        std::uint64_t hwnd = 0;
        if (!ReadUint64(obj, "hwnd", hwnd) || hwnd == 0u) {
            return InvalidParams("edge.dialog_active: hwnd must be a positive uint64");
        }
        yyjson_mut_val* result = yyjson_mut_obj(out_doc);
        AddBoolVal(out_doc, result, "active", engine.IsDialogActive(hwnd));
        rpc::MethodResponse resp;
        resp.result = result;
        return resp;
    });

    dispatcher.RegisterMethod("edge.cache_clear", [&engine](yyjson_val* params, yyjson_mut_doc* out_doc) {
        yyjson_val* obj = nullptr;
        if (!ParseParamsObject(params, obj)) {
            return InvalidParams("edge.cache_clear: params must be an object");
        }
        std::uint64_t hwnd = 0;
        std::string inst_key;
        if (obj != nullptr) {
            yyjson_val* hwnd_v = yyjson_obj_get(obj, "hwnd");
            if (hwnd_v != nullptr && !yyjson_is_null(hwnd_v) &&
                !ReadUint64(obj, "hwnd", hwnd)) {
                return InvalidParams("edge.cache_clear: hwnd must be a uint64");
            }
        }
        if (!ReadStringOpt(obj, "inst_key", inst_key)) {
            return InvalidParams("edge.cache_clear: inst_key must be a string");
        }
        const std::size_t removed = engine.ClearCache(hwnd, inst_key);
        yyjson_mut_val* result = yyjson_mut_obj(out_doc);
        AddBoolVal(out_doc, result, "ok", true);
        AddUintVal(out_doc, result, "removed", static_cast<std::uint64_t>(removed));
        rpc::MethodResponse resp;
        resp.result = result;
        return resp;
    });

    dispatcher.RegisterMethod(
        "edge.cache_evict_dead",
        [&engine](yyjson_val* params, yyjson_mut_doc* out_doc) {
            yyjson_val* obj = nullptr;
            if (!ParseParamsObject(params, obj)) {
                return InvalidParams("edge.cache_evict_dead: params must be an object");
            }
            std::optional<std::unordered_set<std::string>> alive_keys;
            if (!ParseAliveKeys(obj, alive_keys)) {
                return InvalidParams("edge.cache_evict_dead: alive_keys must be an array of strings");
            }
            const std::size_t evicted = engine.EvictDead(alive_keys.has_value() ? &*alive_keys : nullptr);
            yyjson_mut_val* result = yyjson_mut_obj(out_doc);
            AddBoolVal(out_doc, result, "ok", true);
            AddUintVal(out_doc, result, "evicted", static_cast<std::uint64_t>(evicted));
            rpc::MethodResponse resp;
            resp.result = result;
            return resp;
        }
    );

    dispatcher.RegisterMethod("edge.status", [&engine](yyjson_val* params, yyjson_mut_doc* out_doc) {
        yyjson_val* obj = nullptr;
        if (!ParseParamsObject(params, obj)) {
            return InvalidParams("edge.status: params must be an object or null");
        }
        const EngineStatus status = engine.GetStatus();
        yyjson_mut_val* result = yyjson_mut_obj(out_doc);
        AddUintVal(out_doc, result, "cache_size", static_cast<std::uint64_t>(status.cache_size));
        AddUintVal(out_doc, result, "active_sessions", static_cast<std::uint64_t>(status.active_sessions));
        AddUintVal(out_doc, result, "total_scans", status.total_scans);
        AddUintVal(out_doc, result, "cache_hits", status.cache_hits);
        rpc::MethodResponse resp;
        resp.result = result;
        return resp;
    });
}

} // namespace uclc::edge
