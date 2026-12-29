#pragma once

#include <cstddef>
#include <cstdint>
#include <deque>
#include <functional>
#include <mutex>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include "../json_rpc.hpp"

namespace uclc::catia {

enum class SignalKind {
    Click,
    Hotkey,
    MenuOpen,
    MenuClose,
    MenuItem,
    DialogOpen,
    StatusBar,
    ToolbarDiff,
    PowerInput,
    Cancel
};

struct CaptureSignal {
    SignalKind kind = SignalKind::Click;
    std::uint64_t timestamp_ms = 0;
    std::uint32_t pid = 0;
    std::uint64_t hwnd = 0;
    bool is_catia_window = true;
    std::string workbench_id;
    std::string text;
    std::string control_class;
    double signal_confidence = 0.0;
};

struct ResolvedCommandInfo {
    std::string header_id;
    std::string title_zh;
    std::string title_en;
    std::string workbench_id;
    double score = 0.0;
};

using CommandLookupFn =
    std::function<std::optional<ResolvedCommandInfo>(std::string_view label, std::string_view workbench_id)>;
using ClockFn = std::function<std::uint64_t()>;

struct CaptureOptions {
    std::uint64_t click_delay_ms = 180;
    std::uint64_t menu_retention_ms = 1500;
    std::uint64_t dedup_window_ms = 300;
    std::size_t max_history = 256;
};

struct CapturedCommandEvent {
    std::uint64_t seq = 0;
    std::uint64_t timestamp_ms = 0;
    std::uint32_t pid = 0;
    std::string workbench_id;
    std::string header_id;
    std::string raw_label;
    std::string title_zh;
    std::string title_en;
    std::string primary_source;
    std::vector<std::string> evidence_sources;
    double confidence = 0.0;
};

struct CaptureStatus {
    bool active = false;
    bool has_pending = false;
    std::uint64_t latest_seq = 0;
    std::size_t history_count = 0;
    std::uint64_t signals_ingested = 0;
    std::uint64_t events_emitted = 0;
    std::uint64_t events_suppressed_noise = 0;
    std::uint64_t events_suppressed_dedup = 0;
    std::uint64_t pending_cancelled = 0;
};

class CommandCaptureEngine {
public:
    explicit CommandCaptureEngine(CaptureOptions opts = {}, ClockFn clock_fn = nullptr);

    void SetCommandLookup(CommandLookupFn fn);
    void Start();
    void Stop();
    void Clear();

    bool IngestSignal(const CaptureSignal& sig);
    std::size_t Tick(std::uint64_t now_ms = 0);
    std::vector<CapturedCommandEvent> Poll(std::uint64_t since_seq = 0,
                                           std::size_t limit = 64,
                                           std::uint64_t now_ms = 0);
    CaptureStatus GetStatus() const;

private:
    struct PendingCandidate {
        bool active = false;
        std::uint64_t timestamp_ms = 0;
        std::uint64_t deadline_ms = 0;
        std::uint32_t pid = 0;
        std::string workbench_id;
        bool has_click = false;
        bool has_toolbar = false;
        std::string toolbar_label;
        bool has_menu = false;
        std::string menu_label;
        bool has_dialog = false;
        std::string dialog_label;
        bool has_hotkey = false;
        std::string hotkey_label;
        bool has_status = false;
        std::string status_label;
    };

    struct LastEmittedKey {
        bool valid = false;
        std::string header_id;
        std::string raw_label;
        std::uint32_t pid = 0;
        std::uint64_t timestamp_ms = 0;
    };

    std::uint64_t ResolveNow(std::uint64_t explicit_ms) const;
    bool MenuLabelRetainedAt(std::uint64_t ts) const;
    bool IsDuplicateLocked(const std::string& header_id,
                           const std::string& raw_label,
                           std::uint32_t pid,
                           std::uint64_t ts) const;
    void AppendEventLocked(CapturedCommandEvent event);
    std::size_t FinalizePendingLocked();
    std::size_t EmitPowerInputLocked(std::uint64_t ts,
                                     std::uint32_t pid,
                                     const std::string& workbench_id,
                                     const std::string& token);
    void ResetPendingLocked();

    CaptureOptions opts_;
    ClockFn clock_fn_;
    mutable std::mutex mutex_;
    CommandLookupFn lookup_;
    bool active_ = false;

    PendingCandidate pending_;
    bool menu_open_ = false;
    std::string last_menu_label_;
    std::uint64_t last_menu_ts_ = 0;
    std::uint32_t last_menu_pid_ = 0;
    std::uint64_t menu_close_ts_ = 0;
    std::string last_status_bar_;
    std::uint64_t last_status_bar_ts_ = 0;
    std::uint32_t last_status_bar_pid_ = 0;

    LastEmittedKey last_emitted_;
    std::deque<CapturedCommandEvent> history_;
    std::uint64_t latest_seq_ = 0;
    std::uint64_t signals_ingested_ = 0;
    std::uint64_t events_emitted_ = 0;
    std::uint64_t events_suppressed_noise_ = 0;
    std::uint64_t events_suppressed_dedup_ = 0;
    std::uint64_t pending_cancelled_ = 0;
};

void RegisterCaptureRpcMethods(uclc::rpc::JsonRpcDispatcher& dispatcher, CommandCaptureEngine& engine);

} // namespace uclc::catia
