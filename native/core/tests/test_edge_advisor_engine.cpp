#include "doctest.h"

#include <cstdint>
#include <memory>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include "edge/edge_advisor_engine.hpp"
#include "edge/edge_com_scanner.hpp"
#include "edge/edge_types.hpp"
#include "json_rpc.hpp"
#include "yyjson.h"

namespace {

using uclc::edge::ApplySelectionResult;
using uclc::edge::EdgeAdvisorEngine;
using uclc::edge::EdgeCache;
using uclc::edge::EdgeRecord;
using uclc::edge::FaceFetchOptions;
using uclc::edge::FaceGeom;
using uclc::edge::FaceGeomMap;
using uclc::edge::ICatiaEdgeComPort;
using uclc::edge::InstanceIdentity;
using uclc::edge::PortFaceOutput;
using uclc::edge::PortScanOutput;
using uclc::edge::ScanOptions;
using uclc::edge::SelectionSnapshot;
using uclc::edge::Vec3;
using uclc::rpc::JsonRpcDispatcher;
using uclc::rpc::RuntimeInfo;
using uclc::rpc::YyjsonDocPtr;

constexpr std::uint64_t kHwnd1 = 0x1001u;
constexpr std::uint64_t kHwnd2 = 0x2002u;
constexpr std::uint64_t kDeadHwnd = 0xDEADu;

struct MockEdgeComPort final : public ICatiaEdgeComPort {
    int snapshot_calls = 0;
    bool last_prev_snap_nonnull = false;
    int scan_calls = 0;
    std::string last_scan_mode;
    int face_calls = 0;
    int apply_calls = 0;
    std::vector<std::string> last_applied_dns;
    bool last_append = false;
    int trigger_calls = 0;
    std::string last_cmd_kind;
    int probe_calls = 0;
    std::string part_sig_override;

    SelectionSnapshot snapshot;
    PortScanOutput scan_out;
    FaceGeomMap face_geoms;
    ApplySelectionResult apply_result;
    bool trigger_result = true;

    SelectionSnapshot ReadSelectionSnapshot(
        std::uint64_t,
        bool,
        const SelectionSnapshot* prev_snap
    ) override {
        ++snapshot_calls;
        last_prev_snap_nonnull = (prev_snap != nullptr);
        return snapshot;
    }

    PortScanOutput ScanBodyEdges(
        std::uint64_t,
        const EdgeRecord&,
        const ScanOptions& opts
    ) override {
        ++scan_calls;
        last_scan_mode = opts.scan_mode;
        return scan_out;
    }

    PortFaceOutput EnsureFaceGeoms(
        std::uint64_t,
        const std::vector<EdgeRecord>&,
        const std::vector<std::string>&,
        const FaceFetchOptions&
    ) override {
        ++face_calls;
        PortFaceOutput out;
        out.ok = true;
        out.resolved = face_geoms;
        return out;
    }

    ApplySelectionResult ApplySelection(
        std::uint64_t,
        std::string_view,
        const std::vector<std::string>& target_display_names,
        bool append,
        const std::vector<std::string>&
    ) override {
        ++apply_calls;
        last_applied_dns = target_display_names;
        last_append = append;
        ApplySelectionResult out = apply_result;
        if (out.ok) {
            out.applied_count = static_cast<int>(target_display_names.size());
        }
        return out;
    }

    bool TriggerPartCommand(
        std::uint64_t,
        std::string_view cmd_kind
    ) override {
        ++trigger_calls;
        last_cmd_kind = std::string(cmd_kind);
        return trigger_result;
    }

    std::string ProbePartSignature(
        std::uint64_t,
        std::string_view
    ) override {
        ++probe_calls;
        if (!part_sig_override.empty()) {
            return part_sig_override;
        }
        return scan_out.part_signature;
    }
};

struct TestEnv {
    int dialog_probe_calls = 0;
    bool dialog_active = false;
    MockEdgeComPort* port = nullptr;
    EdgeAdvisorEngine engine;
    JsonRpcDispatcher dispatcher;

    TestEnv()
        : port(new MockEdgeComPort()),
          engine(
              std::unique_ptr<ICatiaEdgeComPort>(port),
              [](std::uint64_t hwnd) -> InstanceIdentity {
                  if (hwnd == kHwnd1) {
                      return InstanceIdentity{1001u, 100u, "1001|100"};
                  }
                  if (hwnd == kHwnd2) {
                      return InstanceIdentity{2002u, 200u, "2002|200"};
                  }
                  return InstanceIdentity{};
              },
              [this](std::uint64_t) -> bool {
                  ++dialog_probe_calls;
                  return dialog_active;
              },
              EdgeCache::CtimeLookupFn{}),
          dispatcher(RuntimeInfo{}) {
        RegisterEdgeRpcMethods(dispatcher, engine);
        port->apply_result.ok = true;
    }
};

YyjsonDocPtr DispatchJson(JsonRpcDispatcher& dispatcher, std::string_view req) {
    const uclc::rpc::DispatchResult res = dispatcher.Dispatch(req);
    REQUIRE(res.response_json.has_value());
    YyjsonDocPtr doc(yyjson_read(res.response_json->data(), res.response_json->size(), 0));
    REQUIRE(doc != nullptr);
    return doc;
}

const yyjson_val* ResultOf(const YyjsonDocPtr& doc) {
    const yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
    REQUIRE(result != nullptr);
    return result;
}

int ErrorCodeOf(const YyjsonDocPtr& doc) {
    const yyjson_val* err = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "error");
    REQUIRE(err != nullptr);
    const yyjson_val* code = yyjson_obj_get(err, "code");
    REQUIRE(code != nullptr);
    return static_cast<int>(yyjson_get_int(code));
}

bool GetBool(const yyjson_val* obj, const char* key) {
    const yyjson_val* v = yyjson_obj_get(obj, key);
    REQUIRE(v != nullptr);
    REQUIRE(yyjson_is_bool(v));
    return yyjson_get_bool(v);
}

int GetInt(const yyjson_val* obj, const char* key) {
    const yyjson_val* v = yyjson_obj_get(obj, key);
    REQUIRE(v != nullptr);
    REQUIRE(yyjson_is_int(v));
    return static_cast<int>(yyjson_get_int(v));
}

std::uint64_t GetUint(const yyjson_val* obj, const char* key) {
    const yyjson_val* v = yyjson_obj_get(obj, key);
    REQUIRE(v != nullptr);
    REQUIRE(yyjson_is_uint(v));
    return yyjson_get_uint(v);
}

std::string_view GetStr(const yyjson_val* obj, const char* key) {
    const yyjson_val* v = yyjson_obj_get(obj, key);
    REQUIRE(v != nullptr);
    REQUIRE(yyjson_is_str(v));
    return yyjson_get_str(v);
}

EdgeRecord MakeEdge(
    int index,
    std::string name,
    double len,
    Vec3 dir,
    Vec3 start,
    Vec3 end,
    std::vector<std::string> face_keys
) {
    EdgeRecord e;
    e.index = index;
    e.display_name = std::move(name);
    e.edge_kind = "REdge";
    e.body_key = "PartBody";
    e.face_keys = std::move(face_keys);
    e.is_line = true;
    e.points_ok = true;
    e.measured = true;
    e.len = len;
    e.dir = dir;
    e.has_dir = true;
    e.start = start;
    e.end = end;
    e.has_start = true;
    e.has_end = true;
    e.mid = Vec3{
        (start.x + end.x) * 0.5,
        (start.y + end.y) * 0.5,
        (start.z + end.z) * 0.5
    };
    e.has_mid = true;
    e.ref_token = static_cast<std::uint64_t>(index);
    return e;
}

FaceGeom PlaneFace(Vec3 normal) {
    FaceGeom f;
    f.kind = "plane";
    f.normal = normal;
    f.has_normal = true;
    return f;
}

SelectionSnapshot MakeSelection(const std::vector<EdgeRecord>& edges) {
    SelectionSnapshot snap;
    snap.ok = true;
    snap.doc_name = "Part1.CATPart";
    snap.is_part_design = true;
    snap.count = static_cast<int>(edges.size());
    snap.all_edges = edges;
    snap.is_single_edge = (edges.size() == 1u);
    if (!edges.empty()) {
        snap.seed = edges.front();
    }
    snap.raw_dn_sig = "raw-dn-sig-1";
    return snap;
}

PortScanOutput MakeScan(const std::vector<EdgeRecord>& edges) {
    PortScanOutput out;
    out.scan.ok = true;
    out.scan.edges = edges;
    out.scan.total_seen = static_cast<int>(edges.size());
    out.scan.body_key = "PartBody";
    out.part_signature = "part-sig-1";
    out.doc_name = "Part1.CATPart";
    return out;
}

std::vector<EdgeRecord> MakeStraightBody() {
    return {
        MakeEdge(1, "Edge1", 10.0, Vec3{1.0, 0.0, 0.0},
                 Vec3{0.0, 0.0, 0.0}, Vec3{10.0, 0.0, 0.0}, {"F1", "F2"}),
        MakeEdge(2, "Edge2", 10.0, Vec3{1.0, 0.0, 0.0},
                 Vec3{0.0, 5.0, 0.0}, Vec3{10.0, 5.0, 0.0}, {"F1", "F3"}),
        MakeEdge(3, "Edge3", 25.0, Vec3{1.0, 0.0, 0.0},
                 Vec3{0.0, 10.0, 0.0}, Vec3{25.0, 10.0, 0.0}, {"F1", "F3"})
    };
}

std::vector<EdgeRecord> MakeHexLoop() {
    // Regular hexagon in XY plane: 120 deg interior angles (> 90 deg) for closed MatchLoop.
    constexpr double kR = 10.0;
    constexpr double kPi = 3.14159265358979323846;
    std::vector<Vec3> verts;
    for (int i = 0; i < 6; ++i) {
        const double a = static_cast<double>(i) * (kPi / 3.0);
        verts.push_back(Vec3{kR * std::cos(a), kR * std::sin(a), 0.0});
    }
    std::vector<EdgeRecord> out;
    for (int i = 0; i < 6; ++i) {
        const Vec3 p0 = verts[static_cast<std::size_t>(i)];
        const Vec3 p1 = verts[static_cast<std::size_t>((i + 1) % 6)];
        const Vec3 d = Vec3{p1.x - p0.x, p1.y - p0.y, 0.0};
        const double len = std::sqrt(d.x * d.x + d.y * d.y);
        const Vec3 u = Vec3{d.x / len, d.y / len, 0.0};
        out.push_back(MakeEdge(
            i + 1,
            "HexEdge" + std::to_string(i + 1),
            len,
            u,
            p0,
            p1,
            {"F_top", "F_side" + std::to_string(i + 1)}
        ));
    }
    return out;
}

TEST_CASE("ComputeSelectionSignature is deterministic over face keys and edge direction") {
    using uclc::edge::ComputeSelectionSignature;

    SelectionSnapshot empty;
    CHECK(ComputeSelectionSignature(empty) == "");

    std::vector<EdgeRecord> edges = {
        MakeEdge(1, "Edge1", 10.0, Vec3{1.0, 0.0, 0.0},
                 Vec3{0.0, 0.0, 0.0}, Vec3{10.0, 0.0, 0.0}, {"F2", "F1"}),
        MakeEdge(2, "Edge2", 10.0, Vec3{1.0, 0.0, 0.0},
                 Vec3{0.0, 5.0, 0.0}, Vec3{10.0, 5.0, 0.0}, {"F3", "F1"}),
        MakeEdge(3, "Edge3", 25.0, Vec3{1.0, 0.0, 0.0},
                 Vec3{0.0, 10.0, 0.0}, Vec3{25.0, 10.0, 0.0}, {"F3", "F1"})
    };

    SelectionSnapshot a;
    a.all_edges = edges;
    SelectionSnapshot b;
    b.all_edges = {edges[2], edges[0], edges[1]};
    for (EdgeRecord& e : b.all_edges) {
        e.dir = Vec3{-e.dir.x, -e.dir.y, -e.dir.z};
    }
    const std::string sig = ComputeSelectionSignature(a);
    CHECK_FALSE(sig.empty());
    CHECK(ComputeSelectionSignature(b) == sig);

    SelectionSnapshot unkeyed;
    unkeyed.all_edges.push_back(EdgeRecord{});
    CHECK(ComputeSelectionSignature(unkeyed) == "n1:unkeyed");
}

TEST_CASE("edge.snapshot RPC validates params, dialog probe, and previous snapshot") {
    TestEnv env;
    const std::vector<EdgeRecord> edges = MakeStraightBody();
    env.port->snapshot = MakeSelection({edges[0]});

    const YyjsonDocPtr doc1 = DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":1,"method":"edge.snapshot","params":{"hwnd":4097,"allow_dialog_mode":false}})");
    const yyjson_val* r1 = ResultOf(doc1);
    CHECK(GetBool(r1, "ok"));
    CHECK(GetStr(r1, "inst_key") == "1001|100");
    CHECK(GetStr(r1, "doc_name") == "Part1.CATPart");
    CHECK(GetInt(r1, "count") == 1);
    CHECK(GetBool(r1, "is_single_edge"));
    CHECK(GetBool(r1, "is_line"));
    CHECK_FALSE(GetStr(r1, "sig").empty());
    const yyjson_val* seed = yyjson_obj_get(r1, "seed");
    REQUIRE(yyjson_is_obj(seed));
    CHECK(GetStr(seed, "body_key") == "PartBody");
    CHECK(env.dialog_probe_calls == 0);
    CHECK_FALSE(env.port->last_prev_snap_nonnull);

    env.dialog_active = true;
    const YyjsonDocPtr doc2 = DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":2,"method":"edge.snapshot","params":{"hwnd":4097,"allow_dialog_mode":true}})");
    CHECK(GetBool(ResultOf(doc2), "dialog_active"));
    CHECK(env.dialog_probe_calls == 1);

    const YyjsonDocPtr doc3 = DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":3,"method":"edge.snapshot","params":{"hwnd":4097,"prev_raw_dn_sig":"raw-dn-sig-1"}})");
    CHECK(GetBool(ResultOf(doc3), "ok"));
    CHECK(env.port->last_prev_snap_nonnull);

    CHECK(ErrorCodeOf(DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":4,"method":"edge.snapshot","params":{"hwnd":0}})")) == -32602);
    CHECK(ErrorCodeOf(DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":5,"method":"edge.snapshot","params":{}})")) == -32602);
    CHECK(ErrorCodeOf(DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":6,"method":"edge.snapshot","params":{"hwnd":4097,"allow_dialog_mode":"yes"}})")) == -32602);
}

TEST_CASE("edge.match straight modes reuse cached scan and session face geoms") {
    TestEnv env;
    const std::vector<EdgeRecord> edges = MakeStraightBody();
    env.port->snapshot = MakeSelection({edges[0]});
    env.port->scan_out = MakeScan(edges);
    env.port->face_geoms["F1"] = PlaneFace(Vec3{0.0, 0.0, 1.0});
    env.port->face_geoms["F2"] = PlaneFace(Vec3{0.0, 1.0, 0.0});
    env.port->face_geoms["F3"] = PlaneFace(Vec3{0.0, -1.0, 0.0});

    const YyjsonDocPtr m1 = DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":1,"method":"edge.match","params":{"hwnd":4097,"mode":"similar","apply":true,"append":false,"config":{"angle_tol_deg":5,"len_tol_mm":-1}}})");
    const yyjson_val* r1 = ResultOf(m1);
    CHECK(GetBool(r1, "ok"));
    CHECK_FALSE(GetBool(r1, "from_cache"));
    CHECK(GetInt(r1, "matched_count") == 3);
    CHECK(GetBool(r1, "applied"));
    CHECK(GetInt(r1, "applied_count") == 3);
    CHECK(env.port->scan_calls == 1);
    CHECK(env.port->face_calls == 1);
    CHECK(env.port->last_scan_mode == "similar");
    CHECK_FALSE(env.port->last_append);
    CHECK(env.port->last_applied_dns.size() == 3u);

    const YyjsonDocPtr m2 = DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":2,"method":"edge.match","params":{"hwnd":4097,"mode":"dir_and_len","apply":true,"append":false,"config":{"angle_tol_deg":5,"len_tol_mm":1}}})");
    const yyjson_val* r2 = ResultOf(m2);
    CHECK(GetBool(r2, "ok"));
    CHECK(GetBool(r2, "from_cache"));
    CHECK(GetInt(r2, "matched_count") == 2);
    CHECK(env.port->scan_calls == 1);
    CHECK(env.port->face_calls == 1);
    CHECK(env.port->last_scan_mode == "similar");

    const YyjsonDocPtr status_doc = DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":3,"method":"edge.status","params":{}})");
    const yyjson_val* status = ResultOf(status_doc);
    CHECK(GetUint(status, "cache_size") == 1u);
    CHECK(GetUint(status, "active_sessions") == 1u);
    CHECK(GetUint(status, "total_scans") == 1u);
    CHECK(GetUint(status, "cache_hits") == 1u);
}

TEST_CASE("edge.match loop, edge.slice_loop and multi-instance isolation") {
    TestEnv env;
    const std::vector<EdgeRecord> loop_edges = MakeHexLoop();
    env.port->snapshot = MakeSelection({loop_edges[0]});
    env.port->scan_out = MakeScan(loop_edges);
    env.port->face_geoms["F_top"] = PlaneFace(Vec3{0.0, 0.0, 1.0});
    for (int i = 1; i <= 6; ++i) {
        env.port->face_geoms["F_side" + std::to_string(i)] = PlaneFace(Vec3{1.0, 0.0, 0.0});
    }

    const YyjsonDocPtr m = DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":1,"method":"edge.match","params":{"hwnd":4097,"mode":"loop","apply":true}})");
    const yyjson_val* r = ResultOf(m);
    CHECK(GetBool(r, "ok"));
    CHECK(env.port->last_scan_mode == "loop");
    CHECK(GetInt(r, "matched_count") == 6);
    const yyjson_val* loop = yyjson_obj_get(r, "loop");
    REQUIRE(yyjson_is_obj(loop));
    CHECK(GetBool(loop, "is_closed"));

    const YyjsonDocPtr s = DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":2,"method":"edge.slice_loop","params":{"hwnd":4097,"count_a":1,"count_b":1,"apply":true,"append":true}})");
    const yyjson_val* sr = ResultOf(s);
    CHECK(GetBool(sr, "ok"));
    CHECK(GetBool(sr, "applied"));
    CHECK(env.port->last_append);
    CHECK(GetInt(sr, "count_a") == 1);
    CHECK(GetInt(sr, "count_b") == 1);
    const yyjson_val* indices = yyjson_obj_get(sr, "matched_indices");
    REQUIRE(yyjson_is_arr(indices));
    CHECK(yyjson_arr_size(indices) == 3u);

    const YyjsonDocPtr other = DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":3,"method":"edge.slice_loop","params":{"hwnd":8194,"count_a":1,"count_b":1,"apply":true,"append":true}})");
    CHECK_FALSE(GetBool(ResultOf(other), "ok"));
    CHECK(GetStr(ResultOf(other), "reason") == "NO_LOOP_PLAN");
}

TEST_CASE("edge.trigger_command, dialog_active, cache_clear and cache_evict_dead") {
    TestEnv env;
    const std::vector<EdgeRecord> edges = MakeStraightBody();
    env.port->snapshot = MakeSelection({edges[0]});
    env.port->scan_out = MakeScan(edges);
    env.port->face_geoms["F1"] = PlaneFace(Vec3{0.0, 0.0, 1.0});
    env.port->face_geoms["F2"] = PlaneFace(Vec3{0.0, 1.0, 0.0});
    env.port->face_geoms["F3"] = PlaneFace(Vec3{0.0, -1.0, 0.0});

    const YyjsonDocPtr ok_cmd = DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":1,"method":"edge.trigger_command","params":{"hwnd":4097,"cmd_kind":"fillet"}})");
    CHECK(GetBool(ResultOf(ok_cmd), "ok"));
    CHECK(env.port->last_cmd_kind == "fillet");
    CHECK(env.port->trigger_calls == 1);

    env.port->trigger_result = false;
    const YyjsonDocPtr bad_cmd = DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":2,"method":"edge.trigger_command","params":{"hwnd":4097,"cmd_kind":"chamfer"}})");
    CHECK_FALSE(GetBool(ResultOf(bad_cmd), "ok"));
    CHECK(GetStr(ResultOf(bad_cmd), "error") == "TRIGGER_FAILED");

    env.dialog_active = true;
    CHECK(GetBool(ResultOf(DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":3,"method":"edge.dialog_active","params":{"hwnd":4097}})")), "active"));
    env.dialog_active = false;
    CHECK_FALSE(GetBool(ResultOf(DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":4,"method":"edge.dialog_active","params":{"hwnd":4097}})")), "active"));

    const std::string match_req =
        R"({"jsonrpc":"2.0","id":5,"method":"edge.match","params":{"hwnd":)";
    CHECK(GetBool(ResultOf(DispatchJson(env.dispatcher,
        match_req + "4097,\"mode\":\"similar\",\"apply\":false}}")), "ok"));

    const YyjsonDocPtr dead_clear = DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":6,"method":"edge.cache_clear","params":{"hwnd":57005}})");
    CHECK(GetBool(ResultOf(dead_clear), "ok"));
    CHECK(GetUint(ResultOf(dead_clear), "removed") == 0u);
    CHECK(GetUint(ResultOf(DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":7,"method":"edge.status","params":{}})")), "cache_size") >= 1u);

    CHECK(GetBool(ResultOf(DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":8,"method":"edge.snapshot","params":{"hwnd":8194}})")), "ok"));
    CHECK(GetBool(ResultOf(DispatchJson(env.dispatcher,
        match_req + "8194,\"mode\":\"similar\",\"apply\":false}}")), "ok"));

    const YyjsonDocPtr evict = DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":9,"method":"edge.cache_evict_dead","params":{"alive_keys":["1001|100"]}})");
    CHECK(GetBool(ResultOf(evict), "ok"));
    CHECK(GetUint(ResultOf(evict), "evicted") >= 1u);
    const YyjsonDocPtr status_doc = DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":10,"method":"edge.status","params":{}})");
    const yyjson_val* status = ResultOf(status_doc);
    CHECK(GetUint(status, "active_sessions") == 1u);
    CHECK(GetUint(status, "cache_size") == 1u);

    const YyjsonDocPtr clear = DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":11,"method":"edge.cache_clear","params":{}})");
    CHECK(GetBool(ResultOf(clear), "ok"));
    CHECK(GetUint(ResultOf(clear), "removed") == 1u);
    CHECK(GetUint(ResultOf(DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":12,"method":"edge.status","params":{}})")), "cache_size") == 0u);
}

TEST_CASE("edge.match invalidates cache on part signature change and parametric seed edit") {
    TestEnv env;
    const std::vector<EdgeRecord> edges = MakeStraightBody();
    env.port->snapshot = MakeSelection({edges[0]});
    env.port->scan_out = MakeScan(edges);
    env.port->face_geoms["F1"] = PlaneFace(Vec3{0.0, 0.0, 1.0});
    env.port->face_geoms["F2"] = PlaneFace(Vec3{0.0, 1.0, 0.0});
    env.port->face_geoms["F3"] = PlaneFace(Vec3{0.0, -1.0, 0.0});

    const char* req =
        R"({"jsonrpc":"2.0","id":1,"method":"edge.match","params":{"hwnd":4097,"mode":"similar","apply":false,"config":{"angle_tol_deg":5,"len_tol_mm":-1}}})";

    const YyjsonDocPtr d1 = DispatchJson(env.dispatcher, req);
    const yyjson_val* r1 = ResultOf(d1);
    CHECK(GetBool(r1, "ok"));
    CHECK_FALSE(GetBool(r1, "from_cache"));
    CHECK(env.port->scan_calls == 1);
    CHECK(env.port->face_calls == 1);

    const YyjsonDocPtr d2 = DispatchJson(env.dispatcher, req);
    const yyjson_val* r2 = ResultOf(d2);
    CHECK(GetBool(r2, "ok"));
    CHECK(GetBool(r2, "from_cache"));
    CHECK(env.port->scan_calls == 1);
    CHECK(env.port->face_calls == 1);

    env.port->part_sig_override = "part-sig-2";
    env.port->scan_out.part_signature = "part-sig-2";
    const YyjsonDocPtr d3 = DispatchJson(env.dispatcher, req);
    const yyjson_val* r3 = ResultOf(d3);
    CHECK(GetBool(r3, "ok"));
    CHECK_FALSE(GetBool(r3, "from_cache"));
    CHECK(env.port->scan_calls == 2);
    CHECK(env.port->face_calls == 2);

    env.port->snapshot.seed->len = 20.0;
    env.port->snapshot.all_edges[0].len = 20.0;
    const YyjsonDocPtr d4 = DispatchJson(env.dispatcher, req);
    const yyjson_val* r4 = ResultOf(d4);
    CHECK(GetBool(r4, "ok"));
    CHECK_FALSE(GetBool(r4, "from_cache"));
    CHECK(env.port->scan_calls == 3);
}

TEST_CASE("edge.match revalidates live selection across docs and multi-edge reapply") {
    TestEnv env;
    const std::vector<EdgeRecord> loop_edges = MakeHexLoop();
    env.port->snapshot = MakeSelection({loop_edges[0]});
    env.port->scan_out = MakeScan(loop_edges);
    env.port->face_geoms["F_top"] = PlaneFace(Vec3{0.0, 0.0, 1.0});
    for (int i = 1; i <= 6; ++i) {
        env.port->face_geoms["F_side" + std::to_string(i)] = PlaneFace(Vec3{1.0, 0.0, 0.0});
    }

    const YyjsonDocPtr loop_doc = DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":1,"method":"edge.match","params":{"hwnd":4097,"mode":"loop","apply":false}})");
    const yyjson_val* loop_r = ResultOf(loop_doc);
    CHECK(GetBool(loop_r, "ok"));
    CHECK(env.port->scan_calls == 1);

    SelectionSnapshot p2 = MakeSelection({loop_edges[1]});
    p2.doc_name = "Part2.CATPart";
    p2.raw_dn_sig = "raw-dn-sig-p2";
    env.port->snapshot = p2;
    env.port->scan_out.doc_name = "Part2.CATPart";
    env.port->scan_out.part_signature = "part-sig-p2";

    // Regular hexagon: edge 2 is parallel (antiparallel) to opposite edge 5 -> 2 matches ([2, 5]).
    const YyjsonDocPtr d2 = DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":2,"method":"edge.match","params":{"hwnd":4097,"mode":"similar","apply":false,"config":{"angle_tol_deg":5,"len_tol_mm":-1}}})");
    const yyjson_val* r2 = ResultOf(d2);
    CHECK(GetBool(r2, "ok"));
    CHECK_FALSE(GetBool(r2, "from_cache"));
    CHECK(env.port->scan_calls == 2);
    CHECK(GetInt(r2, "matched_count") == 2);
    const yyjson_val* r2_indices = yyjson_obj_get(r2, "matched_indices");
    REQUIRE(yyjson_is_arr(r2_indices));
    REQUIRE(yyjson_arr_size(r2_indices) == 2u);
    CHECK(static_cast<int>(yyjson_get_int(yyjson_arr_get(r2_indices, 0u))) == 2);
    CHECK(static_cast<int>(yyjson_get_int(yyjson_arr_get(r2_indices, 1u))) == 5);

    const YyjsonDocPtr stale_doc = DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":3,"method":"edge.slice_loop","params":{"hwnd":4097,"count_a":1,"count_b":1,"apply":false}})");
    const yyjson_val* stale = ResultOf(stale_doc);
    CHECK_FALSE(GetBool(stale, "ok"));
    CHECK(GetStr(stale, "reason") == "NO_LOOP_PLAN");

    SelectionSnapshot multi_contains = MakeSelection({loop_edges[0], loop_edges[1]});
    multi_contains.doc_name = "Part2.CATPart";
    env.port->snapshot = multi_contains;
    const YyjsonDocPtr d4 = DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":4,"method":"edge.match","params":{"hwnd":4097,"mode":"similar","apply":false,"config":{"angle_tol_deg":5,"len_tol_mm":-1}}})");
    const yyjson_val* r4 = ResultOf(d4);
    CHECK(GetBool(r4, "ok"));
    const yyjson_val* r4_indices = yyjson_obj_get(r4, "matched_indices");
    REQUIRE(yyjson_is_arr(r4_indices));
    REQUIRE(yyjson_arr_size(r4_indices) == 2u);
    CHECK(static_cast<int>(yyjson_get_int(yyjson_arr_get(r4_indices, 0u))) == 2);
    CHECK(static_cast<int>(yyjson_get_int(yyjson_arr_get(r4_indices, 1u))) == 5);

    SelectionSnapshot multi_missing = MakeSelection({loop_edges[0], loop_edges[2]});
    multi_missing.doc_name = "Part2.CATPart";
    env.port->snapshot = multi_missing;
    const YyjsonDocPtr d5 = DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":5,"method":"edge.match","params":{"hwnd":4097,"mode":"similar","apply":false,"config":{"angle_tol_deg":5,"len_tol_mm":-1}}})");
    const yyjson_val* r5 = ResultOf(d5);
    CHECK_FALSE(GetBool(r5, "ok"));
    CHECK(GetStr(r5, "reason") == "NO_SEED");
}

TEST_CASE("edge.slice_loop invalidates loop plan on non-loop match, part drift, and doc switch") {
    TestEnv env;
    const std::vector<EdgeRecord> loop_edges = MakeHexLoop();
    env.port->snapshot = MakeSelection({loop_edges[0]});
    env.port->scan_out = MakeScan(loop_edges);
    env.port->face_geoms["F_top"] = PlaneFace(Vec3{0.0, 0.0, 1.0});
    for (int i = 1; i <= 6; ++i) {
        env.port->face_geoms["F_side" + std::to_string(i)] = PlaneFace(Vec3{1.0, 0.0, 0.0});
    }

    const char* loop_req =
        R"({"jsonrpc":"2.0","id":1,"method":"edge.match","params":{"hwnd":4097,"mode":"loop","apply":false}})";
    const char* similar_req =
        R"({"jsonrpc":"2.0","id":2,"method":"edge.match","params":{"hwnd":4097,"mode":"similar","apply":false,"config":{"angle_tol_deg":5,"len_tol_mm":-1}}})";
    const char* slice_req =
        R"({"jsonrpc":"2.0","id":3,"method":"edge.slice_loop","params":{"hwnd":4097,"count_a":1,"count_b":1,"apply":false}})";

    CHECK(GetBool(ResultOf(DispatchJson(env.dispatcher, loop_req)), "ok"));
    CHECK(GetBool(ResultOf(DispatchJson(env.dispatcher, slice_req)), "ok"));

    CHECK(GetBool(ResultOf(DispatchJson(env.dispatcher, similar_req)), "ok"));
    const YyjsonDocPtr no_plan_doc = DispatchJson(env.dispatcher, slice_req);
    const yyjson_val* no_plan = ResultOf(no_plan_doc);
    CHECK_FALSE(GetBool(no_plan, "ok"));
    CHECK(GetStr(no_plan, "reason") == "NO_LOOP_PLAN");

    CHECK(GetBool(ResultOf(DispatchJson(env.dispatcher, loop_req)), "ok"));
    env.port->part_sig_override = "part-sig-mutated";
    const YyjsonDocPtr stale_doc = DispatchJson(env.dispatcher, slice_req);
    const yyjson_val* stale = ResultOf(stale_doc);
    CHECK_FALSE(GetBool(stale, "ok"));
    CHECK(GetStr(stale, "reason") == "LOOP_STALE");
    const YyjsonDocPtr after_stale_doc = DispatchJson(env.dispatcher, slice_req);
    const yyjson_val* after_stale = ResultOf(after_stale_doc);
    CHECK_FALSE(GetBool(after_stale, "ok"));
    CHECK(GetStr(after_stale, "reason") == "NO_LOOP_PLAN");

    env.port->part_sig_override.clear();
    CHECK(GetBool(ResultOf(DispatchJson(env.dispatcher, loop_req)), "ok"));

    SelectionSnapshot other_doc = MakeSelection({loop_edges[0]});
    other_doc.doc_name = "Part2.CATPart";
    env.port->snapshot = other_doc;
    CHECK(GetBool(ResultOf(DispatchJson(env.dispatcher,
        R"({"jsonrpc":"2.0","id":4,"method":"edge.snapshot","params":{"hwnd":4097}})")), "ok"));
    const YyjsonDocPtr after_doc_doc = DispatchJson(env.dispatcher, slice_req);
    const yyjson_val* after_doc = ResultOf(after_doc_doc);
    CHECK_FALSE(GetBool(after_doc, "ok"));
    CHECK(GetStr(after_doc, "reason") == "NO_LOOP_PLAN");
}

} // namespace
