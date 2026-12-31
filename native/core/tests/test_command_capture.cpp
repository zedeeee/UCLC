#include "doctest.h"

#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include "catia/command_capture.hpp"
#include "json_rpc.hpp"
#include "yyjson.h"

namespace {

using uclc::catia::CapturedCommandEvent;
using uclc::catia::CaptureOptions;
using uclc::catia::CaptureSignal;
using uclc::catia::CaptureStatus;
using uclc::catia::CommandCaptureEngine;
using uclc::catia::ResolvedCommandInfo;
using uclc::catia::SignalKind;

uclc::rpc::YyjsonDocPtr ParseJson(std::string_view json) {
    return uclc::rpc::YyjsonDocPtr(yyjson_read(json.data(), json.size(), YYJSON_READ_NOFLAG));
}

uclc::rpc::JsonRpcDispatcher MakeDispatcher() {
    uclc::rpc::RuntimeInfo info;
    info.version = uclc::rpc::kCoreVersion;
    info.pid = 4242u;
    info.parent_pid = 1337u;
    return uclc::rpc::JsonRpcDispatcher(std::move(info));
}

CaptureSignal MakeSignal(SignalKind kind, std::uint64_t ts, std::uint32_t pid, std::string text = {}) {
    CaptureSignal sig;
    sig.kind = kind;
    sig.timestamp_ms = ts;
    sig.pid = pid;
    sig.text = std::move(text);
    return sig;
}

std::optional<ResolvedCommandInfo> LookupPad(std::string_view label, std::string_view workbench_id) {
    (void)workbench_id;
    if (label == "凸台" || label == "CATPrtPadHdr" || label == "Pad") {
        ResolvedCommandInfo info;
        info.header_id = "CATPrtPadHdr";
        info.title_zh = "凸台";
        info.title_en = "Pad";
        info.workbench_id = "PartDesign";
        info.score = 0.98;
        return info;
    }
    return std::nullopt;
}

bool ContainsSource(const CapturedCommandEvent& event, std::string_view source) {
    for (const auto& item : event.evidence_sources) {
        if (item == source) {
            return true;
        }
    }
    return false;
}

std::string GetJsonStr(yyjson_val* obj, const char* key) {
    yyjson_val* value = yyjson_obj_get(obj, key);
    if (value == nullptr || !yyjson_is_str(value)) {
        return {};
    }
    return std::string(yyjson_get_str(value), yyjson_get_len(value));
}

} // namespace

TEST_CASE("command_capture: bare viewport click is suppressed as noise after 180ms") {
    CommandCaptureEngine engine;
    engine.Start();

    CHECK(engine.IngestSignal(MakeSignal(SignalKind::Click, 1000, 100)));
    CHECK(engine.GetStatus().has_pending);

    CHECK(engine.Tick(1179) == 0u);
    CHECK(engine.GetStatus().has_pending);
    CHECK(engine.GetStatus().events_emitted == 0u);

    CHECK(engine.Tick(1180) == 0u);
    const CaptureStatus status = engine.GetStatus();
    CHECK_FALSE(status.has_pending);
    CHECK(status.events_suppressed_noise == 1u);
    CHECK(status.events_emitted == 0u);
    CHECK(engine.Poll(0, 64, 5000).empty());
}

TEST_CASE("command_capture: non-CATIA window signals are rejected and counted as noise") {
    CommandCaptureEngine engine;
    engine.Start();

    CaptureSignal foreign = MakeSignal(SignalKind::ToolbarDiff, 1000, 100, "Pad");
    foreign.is_catia_window = false;
    CHECK_FALSE(engine.IngestSignal(foreign));

    CaptureStatus status = engine.GetStatus();
    CHECK(status.events_suppressed_noise == 1u);
    CHECK(status.signals_ingested == 0u);
    CHECK_FALSE(status.has_pending);

    CommandCaptureEngine stopped;
    CHECK_FALSE(stopped.IngestSignal(MakeSignal(SignalKind::Click, 1000, 100)));
    CHECK(stopped.GetStatus().signals_ingested == 0u);

    CommandCaptureEngine stopped_after_start;
    stopped_after_start.Start();
    stopped_after_start.Stop();
    CHECK_FALSE(stopped_after_start.IngestSignal(MakeSignal(SignalKind::Click, 1000, 100)));
}

TEST_CASE("command_capture: click + toolbar diff waits for 180ms then emits with catalog enrichment") {
    CommandCaptureEngine engine;
    engine.SetCommandLookup(LookupPad);
    engine.Start();

    CaptureSignal click = MakeSignal(SignalKind::Click, 1000, 100);
    click.workbench_id = "PartDesign";
    CHECK(engine.IngestSignal(click));

    CaptureSignal toolbar = MakeSignal(SignalKind::ToolbarDiff, 1050, 100, "凸台");
    toolbar.workbench_id = "PartDesign";
    CHECK(engine.IngestSignal(toolbar));

    CHECK(engine.Tick(1100) == 0u);
    CHECK(engine.Tick(1179) == 0u);
    CHECK(engine.GetStatus().has_pending);

    CHECK(engine.Tick(1180) == 1u);
    const auto events = engine.Poll(0, 64, 1180);
    REQUIRE(events.size() == 1u);

    const CapturedCommandEvent& event = events[0];
    CHECK(event.seq == 1u);
    CHECK(event.timestamp_ms == 1000u);
    CHECK(event.pid == 100u);
    CHECK(event.workbench_id == "PartDesign");
    CHECK(event.primary_source == "toolbar_diff");
    CHECK(event.raw_label == "凸台");
    CHECK(event.header_id == "CATPrtPadHdr");
    CHECK(event.title_zh == "凸台");
    CHECK(event.title_en == "Pad");
    CHECK(event.confidence == doctest::Approx(0.97).epsilon(0.0001));
    CHECK(ContainsSource(event, "toolbar_diff"));
    CHECK(ContainsSource(event, "click"));

    const CaptureStatus status = engine.GetStatus();
    CHECK(status.events_emitted == 1u);
    CHECK(status.latest_seq == 1u);
    CHECK(status.history_count == 1u);
    CHECK(status.events_suppressed_noise == 0u);
}

TEST_CASE("command_capture: rapid double click within 180ms cancels the first pending click") {
    CommandCaptureEngine engine;
    engine.Start();

    CHECK(engine.IngestSignal(MakeSignal(SignalKind::Click, 1000, 100)));
    CHECK(engine.IngestSignal(MakeSignal(SignalKind::Click, 1100, 100)));
    CHECK(engine.GetStatus().pending_cancelled == 1u);

    CHECK(engine.IngestSignal(MakeSignal(SignalKind::ToolbarDiff, 1120, 100, "Pad")));
    CHECK(engine.Tick(1180) == 0u);
    CHECK(engine.Tick(1279) == 0u);
    CHECK(engine.Tick(1280) == 1u);

    const auto events = engine.Poll(0, 64, 1280);
    REQUIRE(events.size() == 1u);
    CHECK(events[0].seq == 1u);
    CHECK(events[0].timestamp_ms == 1100u);
    CHECK(events[0].raw_label == "Pad");
    CHECK(events[0].primary_source == "toolbar_diff");

    const CaptureStatus status = engine.GetStatus();
    CHECK(status.events_emitted == 1u);
    CHECK(status.pending_cancelled == 1u);
    CHECK(status.events_suppressed_noise == 0u);
}

TEST_CASE("command_capture: explicit cancel signal cancels pending click without emitting") {
    CommandCaptureEngine engine;
    engine.Start();

    CHECK(engine.IngestSignal(MakeSignal(SignalKind::Click, 1000, 100)));
    CHECK(engine.GetStatus().has_pending);

    CHECK(engine.IngestSignal(MakeSignal(SignalKind::Cancel, 1050, 100)));
    const CaptureStatus after_cancel = engine.GetStatus();
    CHECK_FALSE(after_cancel.has_pending);
    CHECK(after_cancel.pending_cancelled == 1u);

    CHECK(engine.Tick(5000) == 0u);
    CHECK(engine.Poll(0, 64, 5000).empty());
    const CaptureStatus status = engine.GetStatus();
    CHECK(status.events_emitted == 0u);
    CHECK(status.events_suppressed_noise == 0u);
    CHECK(status.pending_cancelled == 1u);
}

TEST_CASE("command_capture: #32768 menu retention fuses within 1500ms and expires after") {
    SUBCASE("click within 1500ms window reuses menu label") {
        CommandCaptureEngine engine;
        engine.SetCommandLookup(LookupPad);
        engine.Start();

        CaptureSignal open = MakeSignal(SignalKind::MenuOpen, 1000, 100);
        open.control_class = "#32768";
        CHECK(engine.IngestSignal(open));

        CaptureSignal item = MakeSignal(SignalKind::MenuItem, 1010, 100, "凸台...");
        item.control_class = "#32768";
        CHECK(engine.IngestSignal(item));

        CaptureSignal close = MakeSignal(SignalKind::MenuClose, 1020, 100);
        close.control_class = "#32768";
        CHECK(engine.IngestSignal(close));

        CHECK(engine.IngestSignal(MakeSignal(SignalKind::Click, 2220, 100)));
        CHECK(engine.Tick(2399) == 0u);
        CHECK(engine.Tick(2400) == 1u);

        const auto events = engine.Poll(0, 64, 2400);
        REQUIRE(events.size() == 1u);
        CHECK(events[0].primary_source == "menu_item");
        CHECK(events[0].raw_label == "凸台");
        CHECK(events[0].header_id == "CATPrtPadHdr");
        CHECK(events[0].confidence > 0.85);
    }

    SUBCASE("click after 1500ms window does not reuse stale menu label") {
        CommandCaptureEngine engine;
        engine.SetCommandLookup(LookupPad);
        engine.Start();

        CHECK(engine.IngestSignal(MakeSignal(SignalKind::MenuOpen, 1000, 100)));
        CHECK(engine.IngestSignal(MakeSignal(SignalKind::MenuItem, 1010, 100, "凸台...")));
        CHECK(engine.IngestSignal(MakeSignal(SignalKind::MenuClose, 1020, 100)));

        CHECK(engine.IngestSignal(MakeSignal(SignalKind::Click, 2620, 100)));
        CHECK(engine.Tick(2800) == 0u);

        CHECK(engine.Poll(0, 64, 2800).empty());
        const CaptureStatus status = engine.GetStatus();
        CHECK(status.events_emitted == 0u);
        CHECK(status.events_suppressed_noise == 1u);
    }
}

TEST_CASE("command_capture: menu and status bar labels do not cross-fuse across PIDs") {
    SUBCASE("PID 2002 click does not inherit PID 1001 menu label") {
        CommandCaptureEngine engine;
        engine.SetCommandLookup(LookupPad);
        engine.Start();

        CaptureSignal open = MakeSignal(SignalKind::MenuOpen, 1000, 1001);
        open.control_class = "#32768";
        CHECK(engine.IngestSignal(open));

        CaptureSignal item = MakeSignal(SignalKind::MenuItem, 1010, 1001, "凸台...");
        item.control_class = "#32768";
        CHECK(engine.IngestSignal(item));

        CaptureSignal close = MakeSignal(SignalKind::MenuClose, 1020, 1001);
        close.control_class = "#32768";
        CHECK(engine.IngestSignal(close));

        CHECK(engine.IngestSignal(MakeSignal(SignalKind::Click, 1500, 2002)));
        CHECK(engine.Tick(1680) == 0u);
        CHECK(engine.Poll(0, 64, 1680).empty());
        CHECK(engine.GetStatus().events_emitted == 0u);
        CHECK(engine.GetStatus().events_suppressed_noise == 1u);
    }

    SUBCASE("PID 2002 click does not fuse PID 1001 status bar prompt") {
        CommandCaptureEngine engine;
        engine.Start();

        CHECK(engine.IngestSignal(MakeSignal(SignalKind::StatusBar, 1000, 1001, "Select a face")));
        CHECK(engine.IngestSignal(MakeSignal(SignalKind::Click, 1050, 2002)));
        CHECK(engine.IngestSignal(MakeSignal(SignalKind::ToolbarDiff, 1060, 2002, "Pad")));
        CHECK(engine.Tick(1230) == 1u);

        const auto events = engine.Poll(0, 64, 1230);
        REQUIRE(events.size() == 1u);
        CHECK(events[0].primary_source == "toolbar_diff");
        CHECK_FALSE(ContainsSource(events[0], "status_bar"));
    }

    SUBCASE("PID 2002 toolbar diff does not inherit PID 1001 menu label") {
        CommandCaptureEngine engine;
        engine.Start();

        CHECK(engine.IngestSignal(MakeSignal(SignalKind::MenuItem, 1000, 1001, "凸台")));
        CHECK(engine.IngestSignal(MakeSignal(SignalKind::ToolbarDiff, 1100, 2002, "Pad")));
        CHECK(engine.Tick(1280) == 1u);

        const auto events = engine.Poll(0, 64, 1280);
        REQUIRE(events.size() == 1u);
        CHECK(events[0].primary_source == "toolbar_diff");
        CHECK(events[0].raw_label == "Pad");
        CHECK_FALSE(ContainsSource(events[0], "menu_item"));
    }
}

TEST_CASE("command_capture: power input emits immediately at 0.99 and cancels stale pending click") {
    CommandCaptureEngine engine;
    engine.SetCommandLookup(LookupPad);
    engine.Start();

    CHECK(engine.IngestSignal(MakeSignal(SignalKind::Click, 1000, 100)));
    CHECK(engine.GetStatus().has_pending);

    CaptureSignal power = MakeSignal(SignalKind::PowerInput, 1050, 100, "c:CATPrtPadHdr");
    power.workbench_id = "PartDesign";
    CHECK(engine.IngestSignal(power));

    CaptureStatus status = engine.GetStatus();
    CHECK(status.pending_cancelled == 1u);
    CHECK_FALSE(status.has_pending);
    CHECK(status.events_emitted == 1u);
    CHECK(status.latest_seq == 1u);

    CHECK(engine.Tick(5000) == 0u);
    const auto events = engine.Poll(0, 64, 5000);
    REQUIRE(events.size() == 1u);
    CHECK(events[0].primary_source == "power_input");
    CHECK(events[0].confidence == doctest::Approx(0.99).epsilon(0.0001));
    CHECK(events[0].raw_label == "CATPrtPadHdr");
    CHECK(events[0].header_id == "CATPrtPadHdr");
    CHECK(events[0].timestamp_ms == 1050u);
    CHECK(events[0].evidence_sources.size() == 1u);
    CHECK(events[0].evidence_sources[0] == "power_input");

    CaptureSignal power_trimmed = MakeSignal(SignalKind::PowerInput, 6000, 100, "  C:Pad  ");
    power_trimmed.workbench_id = "PartDesign";
    CHECK(engine.IngestSignal(power_trimmed));
    const auto events2 = engine.Poll(1, 64, 6000);
    REQUIRE(events2.size() == 1u);
    CHECK(events2[0].raw_label == "Pad");
    CHECK(events2[0].header_id == "CATPrtPadHdr");
}

TEST_CASE("command_capture: multi-signal priority fusion and confidence ordering") {
    SUBCASE("all five evidence tiers fuse with toolbar_diff primary and capped confidence") {
        CommandCaptureEngine engine;
        engine.Start();

        CHECK(engine.IngestSignal(MakeSignal(SignalKind::Click, 1000, 100)));
        CHECK(engine.IngestSignal(MakeSignal(SignalKind::MenuOpen, 1005, 100)));
        CHECK(engine.IngestSignal(MakeSignal(SignalKind::MenuItem, 1010, 100, "MenuLabel")));
        CHECK(engine.IngestSignal(MakeSignal(SignalKind::ToolbarDiff, 1020, 100, "ToolbarLabel")));
        CHECK(engine.IngestSignal(MakeSignal(SignalKind::DialogOpen, 1030, 100, "DialogTitle")));
        CHECK(engine.IngestSignal(MakeSignal(SignalKind::Hotkey, 1040, 100, "Ctrl+S")));
        CHECK(engine.IngestSignal(MakeSignal(SignalKind::StatusBar, 1050, 100, "StatusPrompt")));

        CHECK(engine.Tick(1180) == 1u);
        const auto events = engine.Poll(0, 64, 1180);
        REQUIRE(events.size() == 1u);
        const CapturedCommandEvent& event = events[0];
        CHECK(event.primary_source == "toolbar_diff");
        CHECK(event.raw_label == "ToolbarLabel");
        CHECK(event.confidence == doctest::Approx(0.99).epsilon(0.0001));
        CHECK(ContainsSource(event, "toolbar_diff"));
        CHECK(ContainsSource(event, "menu_item"));
        CHECK(ContainsSource(event, "dialog_title"));
        CHECK(ContainsSource(event, "hotkey"));
        CHECK(ContainsSource(event, "status_bar"));
        CHECK(ContainsSource(event, "click"));
    }

    SUBCASE("individual tiers follow toolbar_diff > menu_item > dialog_title > hotkey > status_bar") {
        struct Case {
            SignalKind kind;
            const char* text;
            const char* expected_source;
            double expected_confidence;
        };
        const Case cases[] = {
            {SignalKind::ToolbarDiff, "ToolbarLabel", "toolbar_diff", 0.95},
            {SignalKind::MenuItem, "MenuLabel", "menu_item", 0.90},
            {SignalKind::DialogOpen, "DialogTitle", "dialog_title", 0.85},
            {SignalKind::Hotkey, "Ctrl+S", "hotkey", 0.80},
            {SignalKind::StatusBar, "StatusPrompt", "status_bar", 0.70},
        };

        for (const auto& item : cases) {
            CommandCaptureEngine engine;
            engine.Start();
            CHECK(engine.IngestSignal(MakeSignal(SignalKind::Click, 1000, 100)));
            CHECK(engine.IngestSignal(MakeSignal(item.kind, 1020, 100, item.text)));
            CHECK(engine.Tick(1180) == 1u);
            const auto events = engine.Poll(0, 64, 1180);
            REQUIRE(events.size() == 1u);
            CHECK(events[0].primary_source == item.expected_source);
            CHECK(events[0].raw_label == item.text);
            CHECK(events[0].confidence == doctest::Approx(item.expected_confidence).epsilon(0.0001));
            CHECK(ContainsSource(events[0], "click"));
        }
    }

    SUBCASE("hotkey triggered without click still produces a candidate on Tick") {
        CommandCaptureEngine engine;
        engine.Start();

        CHECK(engine.IngestSignal(MakeSignal(SignalKind::Hotkey, 1000, 100, "Ctrl+S")));
        CHECK(engine.GetStatus().has_pending);
        CHECK(engine.Tick(1180) == 1u);
        const auto events = engine.Poll(0, 64, 1180);
        REQUIRE(events.size() == 1u);
        CHECK(events[0].primary_source == "hotkey");
        CHECK(events[0].raw_label == "Ctrl+S");
    }
}

TEST_CASE("command_capture: passive status bar alone never emits or spams captures") {
    CommandCaptureEngine engine;
    engine.Start();

    CHECK(engine.IngestSignal(MakeSignal(SignalKind::StatusBar, 1000, 100, "Select a face")));
    CHECK(engine.IngestSignal(MakeSignal(SignalKind::StatusBar, 1500, 100, "Hovering")));

    CHECK(engine.Tick(5000) == 0u);
    CHECK(engine.Poll(0, 64, 5000).empty());
    const CaptureStatus status = engine.GetStatus();
    CHECK_FALSE(status.has_pending);
    CHECK(status.events_emitted == 0u);
    CHECK(status.events_suppressed_noise == 0u);
}

TEST_CASE("command_capture: 300ms duplicate suppression then re-emission after window") {
    CommandCaptureEngine engine;
    engine.SetCommandLookup(LookupPad);
    engine.Start();

    CHECK(engine.IngestSignal(MakeSignal(SignalKind::PowerInput, 1000, 100, "c:CATPrtPadHdr")));
    CHECK(engine.GetStatus().events_emitted == 1u);

    CHECK(engine.IngestSignal(MakeSignal(SignalKind::PowerInput, 1200, 100, "c:CATPrtPadHdr")));
    CaptureStatus status = engine.GetStatus();
    CHECK(status.events_emitted == 1u);
    CHECK(status.events_suppressed_dedup == 1u);

    CHECK(engine.IngestSignal(MakeSignal(SignalKind::PowerInput, 1350, 100, "c:CATPrtPadHdr")));
    status = engine.GetStatus();
    CHECK(status.events_emitted == 2u);
    CHECK(status.events_suppressed_dedup == 1u);
    CHECK(status.latest_seq == 2u);

    // Different PID is not deduplicated even within the window.
    CHECK(engine.IngestSignal(MakeSignal(SignalKind::PowerInput, 1400, 200, "c:CATPrtPadHdr")));
    CHECK(engine.GetStatus().events_emitted == 3u);
    CHECK(engine.GetStatus().events_suppressed_dedup == 1u);
}

TEST_CASE("command_capture: ring buffer wraps around and Poll returns monotonic seq window") {
    CaptureOptions opts;
    opts.max_history = 4;
    CommandCaptureEngine engine(opts);
    engine.Start();

    for (int i = 1; i <= 7; ++i) {
        const std::uint64_t ts = 1000u + static_cast<std::uint64_t>(i - 1) * 400u;
        CHECK(engine.IngestSignal(
            MakeSignal(SignalKind::PowerInput, ts, 100, "Cmd" + std::to_string(i))
        ));
    }

    CaptureStatus status = engine.GetStatus();
    CHECK(status.latest_seq == 7u);
    CHECK(status.history_count == 4u);
    CHECK(status.events_emitted == 7u);

    const auto all = engine.Poll(0, 64, 0);
    REQUIRE(all.size() == 4u);
    CHECK(all[0].seq == 4u);
    CHECK(all[1].seq == 5u);
    CHECK(all[2].seq == 6u);
    CHECK(all[3].seq == 7u);
    CHECK(all[0].raw_label == "Cmd4");
    CHECK(all[3].raw_label == "Cmd7");

    const auto limited = engine.Poll(0, 2, 0);
    REQUIRE(limited.size() == 2u);
    CHECK(limited[0].seq == 4u);
    CHECK(limited[1].seq == 5u);

    const auto after5 = engine.Poll(5, 64, 0);
    REQUIRE(after5.size() == 2u);
    CHECK(after5[0].seq == 6u);
    CHECK(after5[1].seq == 7u);
}

TEST_CASE("command_capture: injectable clock drives timestamps and Poll auto-flush") {
    std::uint64_t fake_now = 5000;
    CommandCaptureEngine engine(CaptureOptions{}, [&fake_now]() { return fake_now; });
    engine.Start();

    CaptureSignal click = MakeSignal(SignalKind::Click, 0, 100);
    CHECK(engine.IngestSignal(click));

    fake_now = 5050;
    CaptureSignal toolbar = MakeSignal(SignalKind::ToolbarDiff, 0, 100, "Pad");
    CHECK(engine.IngestSignal(toolbar));

    fake_now = 5179;
    CHECK(engine.Poll(0, 64, 0).empty());
    CHECK(engine.GetStatus().has_pending);

    fake_now = 5180;
    const auto events = engine.Poll(0, 64, 0);
    REQUIRE(events.size() == 1u);
    CHECK(events[0].timestamp_ms == 5000u);
    CHECK(events[0].raw_label == "Pad");
    CHECK(events[0].primary_source == "toolbar_diff");
}

TEST_CASE("command_capture: JSON-RPC endpoints capture.start/stop/status/ingest_signal/flush/poll/clear") {
    CommandCaptureEngine engine;
    engine.SetCommandLookup(LookupPad);
    uclc::rpc::JsonRpcDispatcher dispatcher = MakeDispatcher();
    uclc::catia::RegisterCaptureRpcMethods(dispatcher, engine);

    auto dispatch_result = [&](std::string_view request) {
        const auto res = dispatcher.Dispatch(request);
        REQUIRE(res.response_json.has_value());
        return ParseJson(*res.response_json);
    };

    {
        const auto doc = dispatch_result(R"({"jsonrpc":"2.0","method":"capture.status","id":1})");
        REQUIRE(doc != nullptr);
        yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_is_true(yyjson_obj_get(result, "ok")));
        CHECK_FALSE(yyjson_get_bool(yyjson_obj_get(result, "active")));
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "latest_seq")) == 0u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "history_count")) == 0u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "events_emitted")) == 0u);
    }

    {
        const auto doc = dispatch_result(R"({"jsonrpc":"2.0","method":"capture.start","id":2})");
        REQUIRE(doc != nullptr);
        yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_is_true(yyjson_obj_get(result, "ok")));
        CHECK(yyjson_is_true(yyjson_obj_get(result, "active")));
        CHECK(engine.GetStatus().active);
    }

    {
        const auto doc = dispatch_result(
            R"({"jsonrpc":"2.0","method":"capture.ingest_signal","id":3,"params":{"kind":"click","timestamp_ms":1000,"pid":7,"workbench_id":"PartDesign"}})"
        );
        REQUIRE(doc != nullptr);
        yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_is_true(yyjson_obj_get(result, "ok")));
        CHECK(yyjson_is_true(yyjson_obj_get(result, "accepted")));
        yyjson_val* status = yyjson_obj_get(result, "status");
        REQUIRE(yyjson_is_obj(status));
        CHECK(yyjson_is_true(yyjson_obj_get(status, "has_pending")));
        CHECK(yyjson_get_uint(yyjson_obj_get(status, "signals_ingested")) == 1u);
    }

    {
        const auto doc = dispatch_result(
            R"({"jsonrpc":"2.0","method":"capture.ingest_signal","id":4,"params":{"kind":"toolbar_diff","timestamp_ms":1050,"pid":7,"text":"凸台","workbench_id":"PartDesign"}})"
        );
        REQUIRE(doc != nullptr);
        yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_is_true(yyjson_obj_get(result, "accepted")));
    }

    {
        const auto doc = dispatch_result(
            R"({"jsonrpc":"2.0","method":"capture.flush","id":5,"params":{"now_ms":1180}})"
        );
        REQUIRE(doc != nullptr);
        yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_is_true(yyjson_obj_get(result, "ok")));
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "emitted")) == 1u);
    }

    {
        const auto doc = dispatch_result(
            R"({"jsonrpc":"2.0","method":"capture.poll","id":6,"params":{"since_seq":0,"limit":10}})"
        );
        REQUIRE(doc != nullptr);
        yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_is_true(yyjson_obj_get(result, "ok")));
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "latest_seq")) == 1u);
        yyjson_val* events = yyjson_obj_get(result, "events");
        REQUIRE(yyjson_is_arr(events));
        CHECK(yyjson_arr_size(events) == 1u);
        yyjson_val* event = yyjson_arr_get_first(events);
        REQUIRE(yyjson_is_obj(event));
        CHECK(yyjson_get_uint(yyjson_obj_get(event, "seq")) == 1u);
        CHECK(yyjson_get_uint(yyjson_obj_get(event, "timestamp_ms")) == 1000u);
        CHECK(GetJsonStr(event, "header_id") == "CATPrtPadHdr");
        CHECK(GetJsonStr(event, "raw_label") == "凸台");
        CHECK(GetJsonStr(event, "primary_source") == "toolbar_diff");
        CHECK(GetJsonStr(event, "title_zh") == "凸台");
        CHECK(GetJsonStr(event, "title_en") == "Pad");
        CHECK(yyjson_is_arr(yyjson_obj_get(event, "evidence_sources")));
        CHECK(yyjson_is_num(yyjson_obj_get(event, "confidence")));
    }

    {
        const auto doc = dispatch_result(
            R"({"jsonrpc":"2.0","method":"capture.ingest_signal","id":7,"params":{"kind":"bogus"}})"
        );
        REQUIRE(doc != nullptr);
        yyjson_val* err = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "error");
        REQUIRE(yyjson_is_obj(err));
        CHECK(yyjson_get_int(yyjson_obj_get(err, "code")) == uclc::rpc::kInvalidParams);
    }

    {
        const auto doc = dispatch_result(
            R"({"jsonrpc":"2.0","method":"capture.ingest_signal","id":8})"
        );
        REQUIRE(doc != nullptr);
        yyjson_val* err = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "error");
        REQUIRE(yyjson_is_obj(err));
        CHECK(yyjson_get_int(yyjson_obj_get(err, "code")) == uclc::rpc::kInvalidParams);
    }

    {
        const auto doc = dispatch_result(
            R"({"jsonrpc":"2.0","method":"capture.ingest_signal","id":9,"params":{"kind":"click","timestamp_ms":2000,"pid":7,"is_catia_window":false}})"
        );
        REQUIRE(doc != nullptr);
        yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK_FALSE(yyjson_get_bool(yyjson_obj_get(result, "accepted")));
        yyjson_val* status = yyjson_obj_get(result, "status");
        REQUIRE(yyjson_is_obj(status));
        CHECK(yyjson_get_uint(yyjson_obj_get(status, "events_suppressed_noise")) == 1u);
    }

    {
        const auto doc = dispatch_result(R"({"jsonrpc":"2.0","method":"capture.stop","id":10})");
        REQUIRE(doc != nullptr);
        yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_is_true(yyjson_obj_get(result, "ok")));
        CHECK_FALSE(yyjson_get_bool(yyjson_obj_get(result, "active")));
        CHECK_FALSE(engine.GetStatus().active);
    }

    {
        const auto doc = dispatch_result(R"({"jsonrpc":"2.0","method":"capture.clear","id":11})");
        REQUIRE(doc != nullptr);
        yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_is_true(yyjson_obj_get(result, "ok")));
    }

    {
        const auto doc = dispatch_result(R"({"jsonrpc":"2.0","method":"capture.status","id":12})");
        REQUIRE(doc != nullptr);
        yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "latest_seq")) == 0u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "history_count")) == 0u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "events_emitted")) == 0u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "events_suppressed_noise")) == 0u);
    }

    {
        const auto doc = dispatch_result(R"({"jsonrpc":"2.0","method":"capture.flush","id":13})");
        REQUIRE(doc != nullptr);
        yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "emitted")) == 0u);
    }

    {
        const auto doc = dispatch_result(
            R"({"jsonrpc":"2.0","method":"capture.poll","id":14,"params":{"since_seq":0,"limit":10}})"
        );
        REQUIRE(doc != nullptr);
        yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "latest_seq")) == 0u);
        CHECK(yyjson_arr_size(yyjson_obj_get(result, "events")) == 0u);
    }
}

TEST_CASE("command_capture: click after dialog open preserves pending dialog evidence") {
    CommandCaptureEngine engine;
    engine.Start();

    CHECK(engine.IngestSignal(MakeSignal(SignalKind::DialogOpen, 1000, 100, "DialogTitle")));
    CHECK(engine.GetStatus().has_pending);

    CHECK(engine.IngestSignal(MakeSignal(SignalKind::Click, 1050, 100)));
    CaptureStatus after_click = engine.GetStatus();
    CHECK(after_click.pending_cancelled == 0u);
    CHECK(after_click.has_pending);

    CHECK(engine.Tick(1179) == 0u);
    CHECK(engine.Tick(1180) == 1u);

    const auto events = engine.Poll(0, 64, 1180);
    REQUIRE(events.size() == 1u);
    CHECK(events[0].timestamp_ms == 1000u);
    CHECK(events[0].pid == 100u);
    CHECK(events[0].primary_source == "dialog_title");
    CHECK(events[0].raw_label == "DialogTitle");
    CHECK(events[0].confidence == doctest::Approx(0.85).epsilon(0.0001));
    CHECK(ContainsSource(events[0], "dialog_title"));
    CHECK(ContainsSource(events[0], "click"));

    const CaptureStatus status = engine.GetStatus();
    CHECK(status.events_emitted == 1u);
    CHECK(status.pending_cancelled == 0u);
}
