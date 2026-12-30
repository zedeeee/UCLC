#pragma once

#include "edge/edge_types.hpp"

#include <cstddef>
#include <cstdint>
#include <functional>
#include <list>
#include <mutex>
#include <optional>
#include <string>
#include <string_view>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace uclc::edge {

struct CachedScanEntry {
    std::string inst_key;
    std::uint32_t pid = 0;
    std::uint64_t ctime = 0;
    std::vector<EdgeRecord> edges;
    bool truncated = false;
    int total_seen = 0;
};

class EdgeCache {
public:
    static constexpr std::size_t kCapacity = 16;

    using CtimeLookupFn = std::function<std::uint64_t(std::uint32_t)>;

    EdgeCache() = default;
    ~EdgeCache() = default;

    EdgeCache(const EdgeCache&) = delete;
    EdgeCache& operator=(const EdgeCache&) = delete;

    // Returns "<pid>|<ctime>", or "" if pid == 0 or ctime == 0.
    static std::string MakeInstanceKey(std::uint32_t pid, std::uint64_t ctime);

    // Returns "<inst_key>|<doc_name>|<scope>|<body_key>|<sig>", or "" if inst_key is empty.
    static std::string MakeCacheKey(
        std::string_view inst_key,
        std::string_view doc_name,
        std::string_view scope,
        std::string_view body_key,
        std::string_view sig
    );

    std::optional<CachedScanEntry> Get(std::string_view key) const;

    // Capacity 16: when inserting a new key at size >= 16, evicts the oldest half first.
    void Put(std::string key, CachedScanEntry entry);

    std::size_t Size() const;

    // Clears all cached scan entries and all per-instance memorized working queries.
    void Clear();

    // Clears all entries and memorized queries belonging to inst_key; returns removed entry count.
    std::size_t ClearForInstance(std::string_view inst_key);

    // Evicts entries whose process died or was reused (ctime mismatch), using optional
    // alive_keys fast path and lookup_ctime probe; also prunes dead instances' working queries.
    std::size_t EvictDead(
        const std::unordered_set<std::string>* alive_keys,
        const CtimeLookupFn& lookup_ctime
    );

    // Strictly ,sel queries only (ZERO ,in / ZERO ,all), with per-instance memorized query at index 0.
    std::vector<std::string> BuildScopedQueries(
        std::string_view kind,
        std::string_view inst_key = {}
    ) const;

    // Records a working ,sel query for (kind, inst_key). Rejects empty or non-,sel / ,in / ,all queries.
    void RecordWorkingQuery(
        std::string_view kind,
        std::string_view inst_key,
        std::string query
    );

private:
    struct CacheSlot {
        CachedScanEntry entry;
        std::list<std::string>::iterator order_it;
    };

    mutable std::mutex mutex_;
    std::list<std::string> order_;
    std::unordered_map<std::string, CacheSlot> entries_;
    std::unordered_map<std::string, std::string> working_edge_query_;
    std::unordered_map<std::string, std::string> working_face_query_;
};

} // namespace uclc::edge
