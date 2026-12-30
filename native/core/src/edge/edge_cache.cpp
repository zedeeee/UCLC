#include "edge/edge_cache.hpp"

#include <algorithm>
#include <array>
#include <charconv>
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

inline bool IsAsciiSpace(char ch) noexcept {
    return ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' || ch == '\v' || ch == '\f';
}

inline char ToLowerAsciiChar(char ch) noexcept {
    if (ch >= 'A' && ch <= 'Z') {
        return static_cast<char>(ch - 'A' + 'a');
    }
    return ch;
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

bool ContainsIgnoreCase(std::string_view haystack, std::string_view needle) noexcept {
    if (needle.empty() || needle.size() > haystack.size()) {
        return false;
    }
    const std::size_t last = haystack.size() - needle.size();
    const char first_low = ToLowerAsciiChar(needle[0]);
    for (std::size_t i = 0; i <= last; ++i) {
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
            return true;
        }
    }
    return false;
}

bool IsStrictSelQuery(std::string_view query) noexcept {
    if (query.size() < 4) {
        return false;
    }
    if (query.substr(query.size() - 4) != ",sel") {
        return false;
    }
    if (ContainsIgnoreCase(query, ",in") || ContainsIgnoreCase(query, ",all")) {
        return false;
    }
    return true;
}

bool IsFaceKind(std::string_view kind) noexcept {
    return EqualsIgnoreCase(TrimAscii(kind), "face");
}

std::vector<std::string> PrioritizeQuery(
    const std::array<std::string_view, 4>& base_queries,
    std::string_view working_q
) {
    std::vector<std::string> out;
    out.reserve(base_queries.size() + 1);
    if (!working_q.empty()) {
        out.emplace_back(working_q);
    }
    for (std::string_view q : base_queries) {
        if (working_q.empty() || q != working_q) {
            out.emplace_back(q);
        }
    }
    return out;
}

bool TryParseInstanceKey(std::string_view inst_key, std::uint32_t& pid_out, std::uint64_t& ctime_out) noexcept {
    const std::size_t sep = inst_key.find('|');
    if (sep == std::string_view::npos || sep == 0 || sep + 1 >= inst_key.size()) {
        return false;
    }
    const std::string_view pid_sv = inst_key.substr(0, sep);
    const std::string_view ctime_sv = inst_key.substr(sep + 1);

    std::uint32_t pid = 0;
    const auto pid_res = std::from_chars(pid_sv.data(), pid_sv.data() + pid_sv.size(), pid);
    if (pid_res.ec != std::errc{} || pid_res.ptr != pid_sv.data() + pid_sv.size() || pid == 0) {
        return false;
    }

    std::uint64_t ctime = 0;
    const auto ctime_res = std::from_chars(ctime_sv.data(), ctime_sv.data() + ctime_sv.size(), ctime);
    if (ctime_res.ec != std::errc{} || ctime_res.ptr != ctime_sv.data() + ctime_sv.size() || ctime == 0) {
        return false;
    }

    pid_out = pid;
    ctime_out = ctime;
    return true;
}

} // namespace

std::string EdgeCache::MakeInstanceKey(std::uint32_t pid, std::uint64_t ctime) {
    if (pid == 0 || ctime == 0) {
        return {};
    }
    return std::to_string(pid) + "|" + std::to_string(ctime);
}

std::string EdgeCache::MakeCacheKey(
    std::string_view inst_key,
    std::string_view doc_name,
    std::string_view scope,
    std::string_view body_key,
    std::string_view sig
) {
    if (inst_key.empty()) {
        return {};
    }
    std::string out;
    out.reserve(inst_key.size() + doc_name.size() + scope.size() + body_key.size() + sig.size() + 4);
    out.append(inst_key);
    out.push_back('|');
    out.append(doc_name);
    out.push_back('|');
    out.append(scope);
    out.push_back('|');
    out.append(body_key);
    out.push_back('|');
    out.append(sig);
    return out;
}

std::optional<CachedScanEntry> EdgeCache::Get(std::string_view key) const {
    if (key.empty()) {
        return std::nullopt;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    const auto it = entries_.find(std::string(key));
    if (it == entries_.end()) {
        return std::nullopt;
    }
    return it->second.entry;
}

void EdgeCache::Put(std::string key, CachedScanEntry entry) {
    if (key.empty()) {
        return;
    }
    std::lock_guard<std::mutex> lock(mutex_);

    if (const auto existing = entries_.find(key); existing != entries_.end()) {
        order_.splice(order_.end(), order_, existing->second.order_it);
        existing->second.entry = std::move(entry);
        return;
    }

    if (entries_.size() >= kCapacity) {
        const std::size_t evict_count = std::max<std::size_t>(1, entries_.size() / 2);
        for (std::size_t i = 0; i < evict_count && !order_.empty(); ++i) {
            const std::string oldest_key = std::move(order_.front());
            order_.pop_front();
            entries_.erase(oldest_key);
        }
    }

    order_.push_back(key);
    auto order_it = std::prev(order_.end());
    entries_.emplace(std::move(key), CacheSlot{std::move(entry), order_it});
}

std::size_t EdgeCache::Size() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return entries_.size();
}

void EdgeCache::Clear() {
    std::lock_guard<std::mutex> lock(mutex_);
    entries_.clear();
    order_.clear();
    working_edge_query_.clear();
    working_face_query_.clear();
}

std::size_t EdgeCache::ClearForInstance(std::string_view inst_key) {
    std::lock_guard<std::mutex> lock(mutex_);
    std::vector<std::string> keys_to_remove;
    for (const auto& [k, slot] : entries_) {
        if (slot.entry.inst_key == inst_key) {
            keys_to_remove.push_back(k);
        }
    }
    for (const std::string& k : keys_to_remove) {
        if (const auto it = entries_.find(k); it != entries_.end()) {
            order_.erase(it->second.order_it);
            entries_.erase(it);
        }
    }

    const std::string inst_str(inst_key);
    working_edge_query_.erase(inst_str);
    working_face_query_.erase(inst_str);
    return keys_to_remove.size();
}

std::size_t EdgeCache::EvictDead(
    const std::unordered_set<std::string>* alive_keys,
    const CtimeLookupFn& lookup_ctime
) {
    std::lock_guard<std::mutex> lock(mutex_);

    std::unordered_map<std::uint32_t, std::uint64_t> ctime_cache;
    auto query_ctime = [&](std::uint32_t pid) -> std::uint64_t {
        if (pid == 0 || !lookup_ctime) {
            return 0;
        }
        if (const auto it = ctime_cache.find(pid); it != ctime_cache.end()) {
            return it->second;
        }
        const std::uint64_t ct = lookup_ctime(pid);
        ctime_cache.emplace(pid, ct);
        return ct;
    };

    std::vector<std::string> keys_to_remove;
    std::unordered_set<std::string> dead_inst;

    for (const auto& [k, slot] : entries_) {
        const CachedScanEntry& entry = slot.entry;
        if (alive_keys != nullptr && alive_keys->contains(entry.inst_key)) {
            continue;
        }
        const std::uint64_t current_ctime = query_ctime(entry.pid);
        if (current_ctime == 0 || current_ctime != entry.ctime) {
            keys_to_remove.push_back(k);
            if (!entry.inst_key.empty()) {
                dead_inst.insert(entry.inst_key);
            }
        }
    }

    for (const std::string& k : keys_to_remove) {
        if (const auto it = entries_.find(k); it != entries_.end()) {
            order_.erase(it->second.order_it);
            entries_.erase(it);
        }
    }

    auto prune_query_map = [&](std::unordered_map<std::string, std::string>& qmap) {
        if (alive_keys != nullptr) {
            std::erase_if(qmap, [&](const auto& kv) {
                return !alive_keys->contains(kv.first);
            });
            return;
        }
        std::erase_if(qmap, [&](const auto& kv) {
            if (dead_inst.contains(kv.first)) {
                return true;
            }
            std::uint32_t pid = 0;
            std::uint64_t ctime = 0;
            if (TryParseInstanceKey(kv.first, pid, ctime)) {
                const std::uint64_t current_ctime = query_ctime(pid);
                if (current_ctime == 0 || current_ctime != ctime) {
                    return true;
                }
            }
            return false;
        });
    };

    prune_query_map(working_edge_query_);
    prune_query_map(working_face_query_);

    return keys_to_remove.size();
}

std::vector<std::string> EdgeCache::BuildScopedQueries(
    std::string_view kind,
    std::string_view inst_key
) const {
    // Strictly ,sel queries only (ZERO ,in / ZERO ,all).
    // UTF-8 Chinese locale queries: "'拓扑'.'Face/Edge',sel".
    static constexpr std::array<std::string_view, 4> kFaceQueries = {
        "Topology.Face,sel",
        "CATSearch.Topology.Face,sel",
        "'Topology'.'Face',sel",
        "'拓扑'.'面',sel"
    };
    static constexpr std::array<std::string_view, 4> kEdgeQueries = {
        "Topology.Edge,sel",
        "CATSearch.Topology.Edge,sel",
        "'Topology'.'Edge',sel",
        "'拓扑'.'边线',sel"
    };

    const bool is_face = IsFaceKind(kind);
    const auto& base = is_face ? kFaceQueries : kEdgeQueries;

    std::string memorized;
    if (!inst_key.empty()) {
        std::lock_guard<std::mutex> lock(mutex_);
        const auto& qmap = is_face ? working_face_query_ : working_edge_query_;
        if (const auto it = qmap.find(std::string(inst_key)); it != qmap.end()) {
            memorized = it->second;
        }
    }
    return PrioritizeQuery(base, memorized);
}

void EdgeCache::RecordWorkingQuery(
    std::string_view kind,
    std::string_view inst_key,
    std::string query
) {
    if (inst_key.empty()) {
        return;
    }
    const std::string_view trimmed_q = TrimAscii(query);
    if (!IsStrictSelQuery(trimmed_q)) {
        return;
    }
    const bool is_face = IsFaceKind(kind);
    std::lock_guard<std::mutex> lock(mutex_);
    auto& qmap = is_face ? working_face_query_ : working_edge_query_;
    qmap[std::string(inst_key)] = std::string(trimmed_q);
}

} // namespace uclc::edge
