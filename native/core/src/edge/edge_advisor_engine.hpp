#pragma once

#include <cstddef>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <string_view>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#include "edge/edge_cache.hpp"
#include "edge/edge_com_scanner.hpp"
#include "edge/edge_types.hpp"

namespace uclc::rpc {
class JsonRpcDispatcher;
}

namespace uclc::catia {
class CatiaPlatform;
}

namespace uclc::edge {

struct InstanceIdentity {
    std::uint32_t pid = 0;
    std::uint64_t ctime = 0;
    std::string inst_key;
};

using InstanceResolverFn = std::function<InstanceIdentity(std::uint64_t hwnd)>;
using DialogProbeFn = std::function<bool(std::uint64_t hwnd)>;

struct SnapshotOutput {
    bool ok = false;
    std::string reason;
    std::string inst_key;
    std::uint32_t pid = 0;
    std::uint64_t ctime = 0;
    std::string doc_name;
    std::string wb_id;
    bool is_part_design = false;
    int count = 0;
    bool is_single_edge = false;
    bool is_line = true;
    bool is_dialog_mode = false;
    bool dialog_active = false;
    std::string raw_dn_sig;
    std::string sig;
    bool reused = false;
    std::optional<EdgeRecord> seed;
};

struct MatchOutput {
    bool ok = false;
    std::string reason;
    std::string message;
    std::string mode;
    int matched_count = 0;
    std::vector<int> matched_indices;
    int unknown_count = 0;
    bool from_cache = false;
    int total_seen = 0;
    double elapsed_ms = 0.0;
    bool truncated = false;
    bool fused = false;
    std::string body_key;
    bool applied = false;
    int applied_count = 0;
    std::optional<LoopSliceResult> loop;
};

struct SliceLoopOutput {
    bool ok = false;
    std::string reason;
    std::string message;
    LoopSliceResult slice;
    bool applied = false;
    int applied_count = 0;
};

struct TriggerCommandOutput {
    bool ok = false;
    std::string cmd_kind;
    std::string error;
};

struct EngineStatus {
    std::size_t cache_size = 0;
    std::size_t active_sessions = 0;
    std::uint64_t total_scans = 0;
    std::uint64_t cache_hits = 0;
};

// Pure signature over canonical edge geometry / B-Rep face keys.
std::string ComputeSelectionSignature(const SelectionSnapshot& snap);

class EdgeAdvisorEngine {
public:
    explicit EdgeAdvisorEngine(catia::CatiaPlatform& platform);
    EdgeAdvisorEngine(
        std::unique_ptr<ICatiaEdgeComPort> com_port,
        InstanceResolverFn instance_resolver,
        DialogProbeFn dialog_probe,
        EdgeCache::CtimeLookupFn ctime_lookup
    );
    ~EdgeAdvisorEngine() = default;

    EdgeAdvisorEngine(const EdgeAdvisorEngine&) = delete;
    EdgeAdvisorEngine& operator=(const EdgeAdvisorEngine&) = delete;

    SnapshotOutput Snapshot(
        std::uint64_t hwnd,
        bool allow_dialog_mode = false,
        std::string_view prev_raw_dn_sig = {}
    );

    MatchOutput Match(
        std::uint64_t hwnd,
        std::string_view mode,
        bool apply = true,
        bool append = false,
        const MatchConfig& cfg = MatchConfig{}
    );

    SliceLoopOutput SliceLoop(
        std::uint64_t hwnd,
        int count_a,
        int count_b,
        bool apply = true,
        bool append = false
    );

    TriggerCommandOutput TriggerCommand(std::uint64_t hwnd, std::string_view cmd_kind);

    bool IsDialogActive(std::uint64_t hwnd) const;

    std::size_t ClearCache(std::uint64_t hwnd = 0, std::string_view inst_key = {});

    std::size_t EvictDead(const std::unordered_set<std::string>* alive_keys = nullptr);

    EngineStatus GetStatus() const;

private:
    struct SessionState {
        std::uint32_t pid = 0;
        std::uint64_t ctime = 0;
        std::optional<SelectionSnapshot> last_snapshot;
        std::string last_doc_name;
        std::string last_body_key;
        std::string last_part_sig;
        std::optional<EdgeRecord> last_seed;
        std::string last_seed_doc_name;
        FaceGeomMap face_geoms;
        std::optional<MatchResult> loop_plan;
        std::vector<EdgeRecord> loop_edges;
        std::string loop_body_key;
        std::string loop_doc_name;
        std::string loop_part_sig;
        int loop_count_a = 0;
        int loop_count_b = 0;
    };

    static void ClearLoopState(SessionState& sess) {
        sess.loop_plan.reset();
        sess.loop_edges.clear();
        sess.loop_body_key.clear();
        sess.loop_doc_name.clear();
        sess.loop_part_sig.clear();
        sess.loop_count_a = 0;
        sess.loop_count_b = 0;
    }

    InstanceIdentity ResolveInstance(std::uint64_t hwnd) const;

    mutable std::mutex mutex_;
    std::unique_ptr<ICatiaEdgeComPort> com_port_;
    InstanceResolverFn instance_resolver_;
    DialogProbeFn dialog_probe_;
    EdgeCache::CtimeLookupFn ctime_lookup_;
    EdgeCache cache_;
    std::unordered_map<std::string, SessionState> sessions_;
    std::uint64_t total_scans_ = 0;
    std::uint64_t cache_hits_ = 0;
};

void RegisterEdgeRpcMethods(rpc::JsonRpcDispatcher& dispatcher, EdgeAdvisorEngine& engine);

} // namespace uclc::edge
