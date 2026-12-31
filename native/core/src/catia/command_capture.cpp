#include "command_capture.hpp"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace uclc::catia {

namespace {

bool IsAsciiSpace(char ch) {
    return ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' || ch == '\f' || ch == '\v';
}

std::string Trim(std::string_view input) {
    std::size_t begin = 0;
    std::size_t end = input.size();
    while (begin < end && IsAsciiSpace(input[begin])) {
        ++begin;
    }
    while (end > begin && IsAsciiSpace(input[end - 1])) {
        --end;
    }
    return std::string(input.substr(begin, end - begin));
}

bool EndsWith(std::string_view value, std::string_view suffix) {
    if (suffix.size() > value.size()) {
        return false;
    }
    return value.substr(value.size() - suffix.size()) == suffix;
}

bool LooksLikeHotkeyHint(std::string_view inner) {
    std::string lower;
    lower.reserve(inner.size());
    for (const char ch : inner) {
        if (ch >= 'A' && ch <= 'Z') {
            lower.push_back(static_cast<char>(ch - 'A' + 'a'));
        } else {
            lower.push_back(ch);
        }
    }
    if (lower.find("ctrl") != std::string::npos ||
        lower.find("alt") != std::string::npos ||
        lower.find("shift") != std::string::npos ||
        lower.find("del") != std::string::npos ||
        lower.find("esc") != std::string::npos ||
        lower.find("tab") != std::string::npos ||
        lower.find("space") != std::string::npos ||
        lower.find('+') != std::string::npos) {
        return true;
    }
    if (lower.size() >= 2 && lower[0] == 'f') {
        bool all_digits = true;
        for (std::size_t i = 1; i < lower.size(); ++i) {
            if (lower[i] < '0' || lower[i] > '9') {
                all_digits = false;
                break;
            }
        }
        if (all_digits) {
            return true;
        }
    }
    return false;
}

std::string NormalizeLabel(std::string_view raw) {
    std::string label = Trim(raw);
    bool changed = true;
    while (changed) {
        changed = false;
        label = Trim(label);
        if (EndsWith(label, "...")) {
            label.resize(label.size() - 3);
            changed = true;
            continue;
        }
        if (EndsWith(label, "\xE2\x80\xA6")) {
            label.resize(label.size() - 3);
            changed = true;
            continue;
        }
        if (!label.empty() && label.back() == ')') {
            const std::size_t open = label.rfind('(');
            if (open != std::string::npos && open + 1 < label.size()) {
                const std::string_view inner(label.data() + open + 1, label.size() - open - 2);
                if (LooksLikeHotkeyHint(inner)) {
                    label.resize(open);
                    changed = true;
                    continue;
                }
            }
        }
    }
    return Trim(label);
}

std::string ExtractPowerInputToken(std::string_view raw) {
    std::string token = Trim(raw);
    if (token.size() >= 2 && (token[0] == 'c' || token[0] == 'C') && token[1] == ':') {
        token = Trim(std::string_view(token).substr(2));
    }
    return token;
}

std::uint64_t DefaultClockMs() {
    const auto now = std::chrono::steady_clock::now().time_since_epoch();
    const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(now).count();
    return ms > 0 ? static_cast<std::uint64_t>(ms) : 0u;
}

std::string_view JsonStrView(yyjson_val* value) {
    if (value == nullptr || !yyjson_is_str(value)) {
        return {};
    }
    const char* ptr = yyjson_get_str(value);
    if (ptr == nullptr) {
        return {};
    }
    return std::string_view(ptr, yyjson_get_len(value));
}

bool ParamsNullOrObj(yyjson_val* params) {
    return params == nullptr || yyjson_is_null(params) || yyjson_is_obj(params);
}

bool ReadOptionalU64(yyjson_val* obj, const char* key, std::uint64_t& out) {
    if (obj == nullptr) {
        return true;
    }
    yyjson_val* value = yyjson_obj_get(obj, key);
    if (value == nullptr || yyjson_is_null(value)) {
        return true;
    }
    if (yyjson_is_uint(value)) {
        out = yyjson_get_uint(value);
        return true;
    }
    if (yyjson_is_sint(value)) {
        const auto signed_value = yyjson_get_sint(value);
        if (signed_value < 0) {
            return false;
        }
        out = static_cast<std::uint64_t>(signed_value);
        return true;
    }
    return false;
}

bool ReadOptionalBool(yyjson_val* obj, const char* key, bool& out) {
    if (obj == nullptr) {
        return true;
    }
    yyjson_val* value = yyjson_obj_get(obj, key);
    if (value == nullptr || yyjson_is_null(value)) {
        return true;
    }
    if (!yyjson_is_bool(value)) {
        return false;
    }
    out = yyjson_get_bool(value);
    return true;
}

bool ReadOptionalDouble(yyjson_val* obj, const char* key, double& out) {
    if (obj == nullptr) {
        return true;
    }
    yyjson_val* value = yyjson_obj_get(obj, key);
    if (value == nullptr || yyjson_is_null(value)) {
        return true;
    }
    if (yyjson_is_real(value)) {
        out = yyjson_get_real(value);
        return true;
    }
    if (yyjson_is_uint(value)) {
        out = static_cast<double>(yyjson_get_uint(value));
        return true;
    }
    if (yyjson_is_sint(value)) {
        out = static_cast<double>(yyjson_get_sint(value));
        return true;
    }
    return false;
}

bool ReadOptionalString(yyjson_val* obj, const char* key, std::string& out) {
    if (obj == nullptr) {
        return true;
    }
    yyjson_val* value = yyjson_obj_get(obj, key);
    if (value == nullptr || yyjson_is_null(value)) {
        return true;
    }
    if (!yyjson_is_str(value)) {
        return false;
    }
    const std::string_view view = JsonStrView(value);
    out.assign(view.data(), view.size());
    return true;
}

std::optional<SignalKind> ParseSignalKind(std::string_view kind) {
    if (kind == "click") {
        return SignalKind::Click;
    }
    if (kind == "hotkey") {
        return SignalKind::Hotkey;
    }
    if (kind == "menu_open") {
        return SignalKind::MenuOpen;
    }
    if (kind == "menu_close") {
        return SignalKind::MenuClose;
    }
    if (kind == "menu_item") {
        return SignalKind::MenuItem;
    }
    if (kind == "dialog_open") {
        return SignalKind::DialogOpen;
    }
    if (kind == "status_bar") {
        return SignalKind::StatusBar;
    }
    if (kind == "toolbar_diff") {
        return SignalKind::ToolbarDiff;
    }
    if (kind == "power_input") {
        return SignalKind::PowerInput;
    }
    if (kind == "cancel") {
        return SignalKind::Cancel;
    }
    return std::nullopt;
}

void AddStatusFields(yyjson_mut_doc* doc, yyjson_mut_val* obj, const CaptureStatus& status) {
    yyjson_mut_obj_add_bool(doc, obj, "active", status.active);
    yyjson_mut_obj_add_bool(doc, obj, "has_pending", status.has_pending);
    yyjson_mut_obj_add_uint(doc, obj, "latest_seq", status.latest_seq);
    yyjson_mut_obj_add_uint(doc, obj, "history_count", static_cast<std::uint64_t>(status.history_count));
    yyjson_mut_obj_add_uint(doc, obj, "signals_ingested", status.signals_ingested);
    yyjson_mut_obj_add_uint(doc, obj, "events_emitted", status.events_emitted);
    yyjson_mut_obj_add_uint(doc, obj, "events_suppressed_noise", status.events_suppressed_noise);
    yyjson_mut_obj_add_uint(doc, obj, "events_suppressed_dedup", status.events_suppressed_dedup);
    yyjson_mut_obj_add_uint(doc, obj, "pending_cancelled", status.pending_cancelled);
}

yyjson_mut_val* BuildStatusObj(yyjson_mut_doc* doc, const CaptureStatus& status) {
    yyjson_mut_val* obj = yyjson_mut_obj(doc);
    AddStatusFields(doc, obj, status);
    return obj;
}

void AddMutString(yyjson_mut_doc* doc, yyjson_mut_val* obj, const char* key, const std::string& value) {
    yyjson_mut_obj_add_strncpy(doc, obj, key, value.data(), value.size());
}

yyjson_mut_val* BuildEventObj(yyjson_mut_doc* doc, const CapturedCommandEvent& event) {
    yyjson_mut_val* obj = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_uint(doc, obj, "seq", event.seq);
    yyjson_mut_obj_add_uint(doc, obj, "timestamp_ms", event.timestamp_ms);
    yyjson_mut_obj_add_uint(doc, obj, "pid", static_cast<std::uint64_t>(event.pid));
    AddMutString(doc, obj, "workbench_id", event.workbench_id);
    AddMutString(doc, obj, "header_id", event.header_id);
    AddMutString(doc, obj, "raw_label", event.raw_label);
    AddMutString(doc, obj, "title_zh", event.title_zh);
    AddMutString(doc, obj, "title_en", event.title_en);
    AddMutString(doc, obj, "primary_source", event.primary_source);

    yyjson_mut_val* sources = yyjson_mut_arr(doc);
    for (const auto& source : event.evidence_sources) {
        yyjson_mut_arr_append(sources, yyjson_mut_strncpy(doc, source.data(), source.size()));
    }
    yyjson_mut_obj_add_val(doc, obj, "evidence_sources", sources);
    yyjson_mut_obj_add_real(doc, obj, "confidence", event.confidence);
    return obj;
}

uclc::rpc::MethodResponse MakeInvalidParams(std::string message) {
    uclc::rpc::MethodResponse resp;
    resp.error = uclc::rpc::RpcError{uclc::rpc::kInvalidParams, std::move(message)};
    return resp;
}

} // namespace

CommandCaptureEngine::CommandCaptureEngine(CaptureOptions opts, ClockFn clock_fn)
    : opts_(opts), clock_fn_(std::move(clock_fn)) {}

void CommandCaptureEngine::SetCommandLookup(CommandLookupFn fn) {
    std::lock_guard<std::mutex> lock(mutex_);
    lookup_ = std::move(fn);
}

void CommandCaptureEngine::Start() {
    std::lock_guard<std::mutex> lock(mutex_);
    active_ = true;
}

void CommandCaptureEngine::Stop() {
    std::lock_guard<std::mutex> lock(mutex_);
    active_ = false;
    menu_open_ = false;
    last_menu_label_.clear();
    last_menu_ts_ = 0;
    last_menu_pid_ = 0;
    menu_close_ts_ = 0;
    last_status_bar_.clear();
    last_status_bar_ts_ = 0;
    last_status_bar_pid_ = 0;
    if (pending_.active) {
        ++pending_cancelled_;
        ResetPendingLocked();
    }
}

void CommandCaptureEngine::Clear() {
    std::lock_guard<std::mutex> lock(mutex_);
    ResetPendingLocked();
    menu_open_ = false;
    last_menu_label_.clear();
    last_menu_ts_ = 0;
    last_menu_pid_ = 0;
    menu_close_ts_ = 0;
    last_status_bar_.clear();
    last_status_bar_ts_ = 0;
    last_status_bar_pid_ = 0;
    last_emitted_ = LastEmittedKey{};
    history_.clear();
    latest_seq_ = 0;
    signals_ingested_ = 0;
    events_emitted_ = 0;
    events_suppressed_noise_ = 0;
    events_suppressed_dedup_ = 0;
    pending_cancelled_ = 0;
}

void CommandCaptureEngine::ResetPendingLocked() {
    pending_ = PendingCandidate{};
}

std::uint64_t CommandCaptureEngine::ResolveNow(std::uint64_t explicit_ms) const {
    if (explicit_ms != 0) {
        return explicit_ms;
    }
    if (clock_fn_) {
        return clock_fn_();
    }
    return DefaultClockMs();
}

bool CommandCaptureEngine::MenuLabelRetainedAt(std::uint64_t ts) const {
    if (last_menu_label_.empty()) {
        return false;
    }
    if (ts < last_menu_ts_) {
        return false;
    }
    const std::uint64_t reference = menu_open_ ? last_menu_ts_ : std::max(menu_close_ts_, last_menu_ts_);
    if (reference > UINT64_MAX - opts_.menu_retention_ms) {
        return true;
    }
    return ts <= reference + opts_.menu_retention_ms;
}

bool CommandCaptureEngine::IsDuplicateLocked(const std::string& header_id,
                                             const std::string& raw_label,
                                             std::uint32_t pid,
                                             std::uint64_t ts) const {
    if (!last_emitted_.valid || last_emitted_.pid != pid) {
        return false;
    }
    if (ts < last_emitted_.timestamp_ms) {
        return false;
    }
    if (ts - last_emitted_.timestamp_ms > opts_.dedup_window_ms) {
        return false;
    }
    if (!header_id.empty() && !last_emitted_.header_id.empty()) {
        return header_id == last_emitted_.header_id;
    }
    if (header_id.empty() && last_emitted_.header_id.empty()) {
        return !raw_label.empty() && raw_label == last_emitted_.raw_label;
    }
    return false;
}

void CommandCaptureEngine::AppendEventLocked(CapturedCommandEvent event) {
    ++latest_seq_;
    event.seq = latest_seq_;
    last_emitted_.valid = true;
    last_emitted_.header_id = event.header_id;
    last_emitted_.raw_label = event.raw_label;
    last_emitted_.pid = event.pid;
    last_emitted_.timestamp_ms = event.timestamp_ms;
    ++events_emitted_;
    if (opts_.max_history == 0) {
        history_.clear();
        return;
    }
    history_.push_back(std::move(event));
    while (history_.size() > opts_.max_history) {
        history_.pop_front();
    }
}

std::size_t CommandCaptureEngine::EmitPowerInputLocked(std::uint64_t ts,
                                                       std::uint32_t pid,
                                                       const std::string& workbench_id,
                                                       const std::string& token) {
    const std::string label = NormalizeLabel(token);
    if (label.empty()) {
        ++events_suppressed_noise_;
        return 0;
    }

    CapturedCommandEvent event;
    event.timestamp_ms = ts;
    event.pid = pid;
    event.workbench_id = workbench_id;
    event.raw_label = label;
    event.primary_source = "power_input";
    event.evidence_sources = {"power_input"};
    event.confidence = 0.99;

    if (lookup_) {
        const auto resolved = lookup_(label, workbench_id);
        if (resolved.has_value()) {
            event.header_id = resolved->header_id;
            event.title_zh = resolved->title_zh;
            event.title_en = resolved->title_en;
            if (event.workbench_id.empty()) {
                event.workbench_id = resolved->workbench_id;
            }
        }
    }

    if (IsDuplicateLocked(event.header_id, event.raw_label, event.pid, ts)) {
        ++events_suppressed_dedup_;
        return 0;
    }

    AppendEventLocked(std::move(event));
    return 1;
}

std::size_t CommandCaptureEngine::FinalizePendingLocked() {
    if (!pending_.active) {
        return 0;
    }
    PendingCandidate candidate = std::move(pending_);
    ResetPendingLocked();

    struct Evidence {
        const char* source;
        std::string label;
        double base_confidence;
    };

    std::vector<Evidence> evidences;
    auto add_evidence = [&evidences](const char* source, const std::string& raw, double base_conf) {
        std::string normalized = NormalizeLabel(raw);
        if (normalized.empty()) {
            return;
        }
        evidences.push_back(Evidence{source, std::move(normalized), base_conf});
    };

    if (candidate.has_toolbar) {
        add_evidence("toolbar_diff", candidate.toolbar_label, 0.90);
    }
    if (candidate.has_menu) {
        add_evidence("menu_item", candidate.menu_label, 0.85);
    }
    if (candidate.has_dialog) {
        add_evidence("dialog_title", candidate.dialog_label, 0.80);
    }
    if (candidate.has_hotkey) {
        add_evidence("hotkey", candidate.hotkey_label, 0.75);
    }
    const bool has_non_status_evidence = !evidences.empty();
    if (candidate.has_status && (candidate.has_click || has_non_status_evidence)) {
        add_evidence("status_bar", candidate.status_label, 0.65);
    }

    if (evidences.empty()) {
        ++events_suppressed_noise_;
        return 0;
    }

    CapturedCommandEvent event;
    event.timestamp_ms = candidate.timestamp_ms;
    event.pid = candidate.pid;
    event.workbench_id = candidate.workbench_id;
    event.raw_label = evidences.front().label;
    event.primary_source = evidences.front().source;

    event.evidence_sources.push_back(evidences.front().source);
    for (std::size_t i = 1; i < evidences.size(); ++i) {
        event.evidence_sources.emplace_back(evidences[i].source);
    }
    if (candidate.has_click) {
        event.evidence_sources.emplace_back("click");
    }

    double confidence = evidences.front().base_confidence;
    const std::size_t extra_sources = (evidences.size() - 1) + (candidate.has_click ? 1u : 0u);
    confidence += 0.05 * static_cast<double>(extra_sources);

    if (lookup_) {
        const auto resolved = lookup_(event.raw_label, event.workbench_id);
        if (resolved.has_value()) {
            event.header_id = resolved->header_id;
            event.title_zh = resolved->title_zh;
            event.title_en = resolved->title_en;
            if (event.workbench_id.empty()) {
                event.workbench_id = resolved->workbench_id;
            }
            confidence += 0.02;
        }
    }

    if (confidence > 0.99) {
        confidence = 0.99;
    }
    event.confidence = confidence;

    const bool consumed_menu = candidate.has_menu;
    const bool consumed_status = candidate.has_status;
    if (consumed_menu) {
        last_menu_label_.clear();
        last_menu_pid_ = 0;
    }
    if (consumed_status) {
        last_status_bar_.clear();
        last_status_bar_ts_ = 0;
        last_status_bar_pid_ = 0;
    }

    if (IsDuplicateLocked(event.header_id, event.raw_label, event.pid, event.timestamp_ms)) {
        ++events_suppressed_dedup_;
        return 0;
    }

    AppendEventLocked(std::move(event));
    return 1;
}

bool CommandCaptureEngine::IngestSignal(const CaptureSignal& sig) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (!active_) {
        return false;
    }
    if (!sig.is_catia_window) {
        ++events_suppressed_noise_;
        return false;
    }
    ++signals_ingested_;

    const std::uint64_t ts = sig.timestamp_ms != 0 ? sig.timestamp_ms : ResolveNow(0);

    if (pending_.active && ts >= pending_.deadline_ms) {
        FinalizePendingLocked();
    }

    const auto same_pid = [&sig](std::uint32_t pending_pid) {
        return pending_pid == sig.pid || pending_pid == 0u || sig.pid == 0u;
    };

    switch (sig.kind) {
    case SignalKind::PowerInput: {
        if (pending_.active) {
            ++pending_cancelled_;
            ResetPendingLocked();
        }
        const std::string token = ExtractPowerInputToken(sig.text);
        EmitPowerInputLocked(ts, sig.pid, sig.workbench_id, token);
        return true;
    }
    case SignalKind::MenuOpen: {
        menu_open_ = true;
        if (sig.pid != 0u) {
            if (last_menu_pid_ != 0u && last_menu_pid_ != sig.pid) {
                last_menu_label_.clear();
                last_menu_ts_ = 0;
            }
            last_menu_pid_ = sig.pid;
        }
        return true;
    }
    case SignalKind::MenuItem: {
        menu_open_ = true;
        last_menu_label_ = sig.text;
        last_menu_ts_ = ts;
        last_menu_pid_ = sig.pid;
        if (pending_.active && same_pid(pending_.pid)) {
            pending_.has_menu = true;
            pending_.menu_label = sig.text;
        }
        return true;
    }
    case SignalKind::MenuClose: {
        menu_open_ = false;
        menu_close_ts_ = ts;
        if (pending_.active && same_pid(pending_.pid) && same_pid(last_menu_pid_) &&
            MenuLabelRetainedAt(ts)) {
            pending_.has_menu = true;
            pending_.menu_label = last_menu_label_;
        }
        return true;
    }
    case SignalKind::Click: {
        if (pending_.active && same_pid(pending_.pid) && ts < pending_.deadline_ms &&
            (pending_.has_dialog || pending_.has_toolbar)) {
            pending_.has_click = true;
            if (pending_.pid == 0u && sig.pid != 0u) {
                pending_.pid = sig.pid;
            }
            if (pending_.workbench_id.empty() && !sig.workbench_id.empty()) {
                pending_.workbench_id = sig.workbench_id;
            }
            return true;
        }
        if (pending_.active) {
            ++pending_cancelled_;
            ResetPendingLocked();
        }
        pending_.active = true;
        pending_.timestamp_ms = ts;
        pending_.deadline_ms = ts + opts_.click_delay_ms;
        pending_.pid = sig.pid;
        pending_.workbench_id = sig.workbench_id;
        pending_.has_click = true;
        if (same_pid(last_menu_pid_) && MenuLabelRetainedAt(ts)) {
            pending_.has_menu = true;
            pending_.menu_label = last_menu_label_;
        }
        if (same_pid(last_status_bar_pid_) && !last_status_bar_.empty() && last_status_bar_ts_ != 0 &&
            ts >= last_status_bar_ts_ && ts - last_status_bar_ts_ <= opts_.click_delay_ms) {
            pending_.has_status = true;
            pending_.status_label = last_status_bar_;
        }
        return true;
    }
    case SignalKind::ToolbarDiff:
    case SignalKind::DialogOpen:
    case SignalKind::Hotkey: {
        if (!pending_.active) {
            pending_.active = true;
            pending_.timestamp_ms = ts;
            pending_.deadline_ms = ts + opts_.click_delay_ms;
            pending_.pid = sig.pid;
            pending_.workbench_id = sig.workbench_id;
            if (same_pid(last_menu_pid_) && MenuLabelRetainedAt(ts)) {
                pending_.has_menu = true;
                pending_.menu_label = last_menu_label_;
            }
        } else if (!same_pid(pending_.pid)) {
            return true;
        }
        if (pending_.workbench_id.empty() && !sig.workbench_id.empty()) {
            pending_.workbench_id = sig.workbench_id;
        }
        if (pending_.pid == 0u && sig.pid != 0u) {
            pending_.pid = sig.pid;
        }
        if (sig.kind == SignalKind::ToolbarDiff) {
            pending_.has_toolbar = true;
            pending_.toolbar_label = sig.text;
        } else if (sig.kind == SignalKind::DialogOpen) {
            pending_.has_dialog = true;
            pending_.dialog_label = sig.text;
        } else {
            pending_.has_hotkey = true;
            pending_.hotkey_label = sig.text;
        }
        return true;
    }
    case SignalKind::StatusBar: {
        if (pending_.active && same_pid(pending_.pid) && ts <= pending_.deadline_ms + 50) {
            pending_.has_status = true;
            pending_.status_label = sig.text;
        }
        last_status_bar_ = sig.text;
        last_status_bar_ts_ = ts;
        last_status_bar_pid_ = sig.pid;
        return true;
    }
    case SignalKind::Cancel: {
        if (pending_.active) {
            ++pending_cancelled_;
            ResetPendingLocked();
        }
        return true;
    }
    }
    return true;
}

std::size_t CommandCaptureEngine::Tick(std::uint64_t now_ms) {
    std::lock_guard<std::mutex> lock(mutex_);
    const std::uint64_t now = ResolveNow(now_ms);
    if (pending_.active && now >= pending_.deadline_ms) {
        return FinalizePendingLocked();
    }
    return 0;
}

std::vector<CapturedCommandEvent> CommandCaptureEngine::Poll(std::uint64_t since_seq,
                                                             std::size_t limit,
                                                             std::uint64_t now_ms) {
    std::lock_guard<std::mutex> lock(mutex_);
    const std::uint64_t now = ResolveNow(now_ms);
    if (pending_.active && now >= pending_.deadline_ms) {
        FinalizePendingLocked();
    }
    std::vector<CapturedCommandEvent> out;
    if (limit == 0) {
        return out;
    }
    for (const auto& event : history_) {
        if (event.seq > since_seq) {
            out.push_back(event);
            if (out.size() >= limit) {
                break;
            }
        }
    }
    return out;
}

CaptureStatus CommandCaptureEngine::GetStatus() const {
    std::lock_guard<std::mutex> lock(mutex_);
    CaptureStatus status;
    status.active = active_;
    status.has_pending = pending_.active;
    status.latest_seq = latest_seq_;
    status.history_count = history_.size();
    status.signals_ingested = signals_ingested_;
    status.events_emitted = events_emitted_;
    status.events_suppressed_noise = events_suppressed_noise_;
    status.events_suppressed_dedup = events_suppressed_dedup_;
    status.pending_cancelled = pending_cancelled_;
    return status;
}

void RegisterCaptureRpcMethods(uclc::rpc::JsonRpcDispatcher& dispatcher, CommandCaptureEngine& engine) {
    dispatcher.RegisterMethod(
        "capture.start",
        [&engine](yyjson_val* params, yyjson_mut_doc* out_doc) -> uclc::rpc::MethodResponse {
            if (!ParamsNullOrObj(params)) {
                return MakeInvalidParams("Invalid params: expected object or null");
            }
            engine.Start();
            uclc::rpc::MethodResponse resp;
            yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
            yyjson_mut_obj_add_bool(out_doc, obj, "ok", true);
            yyjson_mut_obj_add_bool(out_doc, obj, "active", true);
            resp.result = obj;
            return resp;
        });

    dispatcher.RegisterMethod(
        "capture.stop",
        [&engine](yyjson_val* params, yyjson_mut_doc* out_doc) -> uclc::rpc::MethodResponse {
            if (!ParamsNullOrObj(params)) {
                return MakeInvalidParams("Invalid params: expected object or null");
            }
            engine.Stop();
            uclc::rpc::MethodResponse resp;
            yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
            yyjson_mut_obj_add_bool(out_doc, obj, "ok", true);
            yyjson_mut_obj_add_bool(out_doc, obj, "active", false);
            resp.result = obj;
            return resp;
        });

    dispatcher.RegisterMethod(
        "capture.clear",
        [&engine](yyjson_val* params, yyjson_mut_doc* out_doc) -> uclc::rpc::MethodResponse {
            if (!ParamsNullOrObj(params)) {
                return MakeInvalidParams("Invalid params: expected object or null");
            }
            engine.Clear();
            uclc::rpc::MethodResponse resp;
            yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
            yyjson_mut_obj_add_bool(out_doc, obj, "ok", true);
            resp.result = obj;
            return resp;
        });

    dispatcher.RegisterMethod(
        "capture.status",
        [&engine](yyjson_val* params, yyjson_mut_doc* out_doc) -> uclc::rpc::MethodResponse {
            if (!ParamsNullOrObj(params)) {
                return MakeInvalidParams("Invalid params: expected object or null");
            }
            uclc::rpc::MethodResponse resp;
            yyjson_mut_val* obj = BuildStatusObj(out_doc, engine.GetStatus());
            yyjson_mut_obj_add_bool(out_doc, obj, "ok", true);
            resp.result = obj;
            return resp;
        });

    dispatcher.RegisterMethod(
        "capture.ingest_signal",
        [&engine](yyjson_val* params, yyjson_mut_doc* out_doc) -> uclc::rpc::MethodResponse {
            if (params == nullptr || !yyjson_is_obj(params)) {
                return MakeInvalidParams("Invalid params: object required");
            }
            yyjson_val* kind_val = yyjson_obj_get(params, "kind");
            if (kind_val == nullptr || !yyjson_is_str(kind_val)) {
                return MakeInvalidParams("Invalid params: kind string required");
            }
            const auto kind = ParseSignalKind(JsonStrView(kind_val));
            if (!kind.has_value()) {
                return MakeInvalidParams("Invalid params: unknown signal kind");
            }

            CaptureSignal sig;
            sig.kind = *kind;
            if (!ReadOptionalU64(params, "timestamp_ms", sig.timestamp_ms)) {
                return MakeInvalidParams("Invalid params: timestamp_ms must be non-negative integer");
            }
            std::uint64_t pid_value = 0;
            if (!ReadOptionalU64(params, "pid", pid_value) || pid_value > 0xFFFFFFFFULL) {
                return MakeInvalidParams("Invalid params: pid out of range");
            }
            sig.pid = static_cast<std::uint32_t>(pid_value);
            if (!ReadOptionalU64(params, "hwnd", sig.hwnd)) {
                return MakeInvalidParams("Invalid params: hwnd must be non-negative integer");
            }
            if (!ReadOptionalBool(params, "is_catia_window", sig.is_catia_window)) {
                return MakeInvalidParams("Invalid params: is_catia_window must be boolean");
            }
            if (!ReadOptionalString(params, "workbench_id", sig.workbench_id) ||
                !ReadOptionalString(params, "text", sig.text) ||
                !ReadOptionalString(params, "control_class", sig.control_class)) {
                return MakeInvalidParams("Invalid params: string field expected");
            }
            if (!ReadOptionalDouble(params, "signal_confidence", sig.signal_confidence)) {
                return MakeInvalidParams("Invalid params: signal_confidence must be numeric");
            }

            const bool accepted = engine.IngestSignal(sig);
            uclc::rpc::MethodResponse resp;
            yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
            yyjson_mut_obj_add_bool(out_doc, obj, "ok", true);
            yyjson_mut_obj_add_bool(out_doc, obj, "accepted", accepted);
            yyjson_mut_obj_add_val(out_doc, obj, "status", BuildStatusObj(out_doc, engine.GetStatus()));
            resp.result = obj;
            return resp;
        });

    dispatcher.RegisterMethod(
        "capture.flush",
        [&engine](yyjson_val* params, yyjson_mut_doc* out_doc) -> uclc::rpc::MethodResponse {
            if (!ParamsNullOrObj(params)) {
                return MakeInvalidParams("Invalid params: expected object or null");
            }
            yyjson_val* obj_params = (params != nullptr && yyjson_is_obj(params)) ? params : nullptr;
            std::uint64_t now_ms = 0;
            if (!ReadOptionalU64(obj_params, "now_ms", now_ms)) {
                return MakeInvalidParams("Invalid params: now_ms must be non-negative integer");
            }
            const std::size_t emitted = engine.Tick(now_ms);
            uclc::rpc::MethodResponse resp;
            yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
            yyjson_mut_obj_add_bool(out_doc, obj, "ok", true);
            yyjson_mut_obj_add_uint(out_doc, obj, "emitted", static_cast<std::uint64_t>(emitted));
            resp.result = obj;
            return resp;
        });

    dispatcher.RegisterMethod(
        "capture.poll",
        [&engine](yyjson_val* params, yyjson_mut_doc* out_doc) -> uclc::rpc::MethodResponse {
            if (!ParamsNullOrObj(params)) {
                return MakeInvalidParams("Invalid params: expected object or null");
            }
            yyjson_val* obj_params = (params != nullptr && yyjson_is_obj(params)) ? params : nullptr;
            std::uint64_t since_seq = 0;
            std::uint64_t limit = 64;
            std::uint64_t now_ms = 0;
            if (!ReadOptionalU64(obj_params, "since_seq", since_seq) ||
                !ReadOptionalU64(obj_params, "limit", limit) ||
                !ReadOptionalU64(obj_params, "now_ms", now_ms)) {
                return MakeInvalidParams("Invalid params: numeric field expected");
            }
            const auto events = engine.Poll(since_seq, static_cast<std::size_t>(limit), now_ms);
            const CaptureStatus status = engine.GetStatus();
            uclc::rpc::MethodResponse resp;
            yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
            yyjson_mut_obj_add_bool(out_doc, obj, "ok", true);
            yyjson_mut_obj_add_uint(out_doc, obj, "latest_seq", status.latest_seq);
            yyjson_mut_val* arr = yyjson_mut_arr(out_doc);
            for (const auto& event : events) {
                yyjson_mut_arr_append(arr, BuildEventObj(out_doc, event));
            }
            yyjson_mut_obj_add_val(out_doc, obj, "events", arr);
            resp.result = obj;
            return resp;
        });
}

} // namespace uclc::catia
