#include "doctest.h"

#include "catia/catia_platform.hpp"
#include "json_rpc.hpp"
#include "yyjson.h"

#include <cstddef>
#include <cstdint>
#include <initializer_list>
#include <map>
#include <memory>
#include <stdexcept>
#include <string>
#include <string_view>
#include <thread>
#include <utility>
#include <vector>

namespace catia = uclc::catia;

namespace {

uclc::rpc::YyjsonDocPtr ParseJson(std::string_view json) {
    return uclc::rpc::YyjsonDocPtr(
        yyjson_read(json.data(), json.size(), YYJSON_READ_NOFLAG)
    );
}

class MockProcessProvider final : public catia::IProcessProvider {
public:
    std::vector<catia::CatiaInstanceInfo> instances;
    std::map<std::uint64_t, std::uint32_t> hwnd_to_pid;
    std::uint64_t now_ms = 1000u;

    std::vector<catia::CatiaInstanceInfo> EnumerateCatiaInstances() const override {
        return instances;
    }

    std::uint64_t GetProcessCreationTime(std::uint32_t pid) const override {
        for (const auto& inst : instances) {
            if (inst.pid == pid) {
                return inst.creation_time;
            }
        }
        return 0u;
    }

    std::uint32_t ResolvePidFromHwnd(std::uint64_t hwnd) const override {
        const auto it = hwnd_to_pid.find(hwnd);
        return it != hwnd_to_pid.end() ? it->second : 0u;
    }

    std::uint64_t NowMs() const override {
        return now_ms;
    }
};

class MockComBackend final : public catia::IComSessionBackend {
public:
    bool configure_result = true;
    std::string configure_error;
    bool bifrost_loaded = false;
    catia::CatiaConfig last_cfg;
    int configure_calls = 0;
    int get_wb_rot_calls = 0;
    int start_cmd_rot_calls = 0;
    int get_wb_bifrost_calls = 0;
    int start_cmd_bifrost_calls = 0;
    int invalidate_calls = 0;
    int clear_calls = 0;

    std::uint32_t last_rot_pid = 0u;
    std::uint32_t last_bifrost_get_pid = 0u;
    std::uint64_t last_bifrost_get_hwnd = 0u;
    std::uint32_t last_bifrost_start_pid = 0u;
    std::uint64_t last_bifrost_start_hwnd = 0u;
    std::string last_rot_header;
    std::string last_bifrost_header;
    std::vector<std::uint32_t> invalidated_pids;

    bool fail_get_wb_rot = false;
    bool fail_start_rot = false;
    bool fail_get_wb_bifrost_all = false;
    std::uint32_t fail_get_wb_bifrost_pid = 0u;
    bool fail_start_bifrost_all = false;
    std::uint32_t fail_start_bifrost_pid = 0u;
    std::string failure_error = "simulated COM failure";
    std::uint32_t failure_hresult = 0x80070005u;
    std::string workbench_id = "PartDesign";

    bool Configure(const catia::CatiaConfig& cfg, std::string* out_error) override {
        ++configure_calls;
        last_cfg = cfg;
        if (!configure_result) {
            if (out_error != nullptr) {
                *out_error = configure_error;
            }
            bifrost_loaded = false;
            return false;
        }
        bifrost_loaded = (cfg.mode == catia::EngineMode::ComBifrost);
        return true;
    }

    bool IsBifrostLoaded() const override {
        return bifrost_loaded;
    }

    catia::ComCallResult GetWorkbenchIdRot(std::uint32_t pid) override {
        ++get_wb_rot_calls;
        last_rot_pid = pid;
        if (fail_get_wb_rot) {
            return catia::ComCallResult{false, "", failure_hresult, failure_error};
        }
        return catia::ComCallResult{true, workbench_id, 0u, ""};
    }

    catia::ComCallResult StartCommandRot(
        std::uint32_t pid,
        std::string_view header_id
    ) override {
        ++start_cmd_rot_calls;
        last_rot_pid = pid;
        last_rot_header.assign(header_id);
        if (fail_start_rot) {
            return catia::ComCallResult{false, "", failure_hresult, failure_error};
        }
        return catia::ComCallResult{true, "", 0u, ""};
    }

    catia::ComCallResult GetWorkbenchIdBifrost(
        std::uint32_t pid,
        std::uint64_t hwnd
    ) override {
        ++get_wb_bifrost_calls;
        last_bifrost_get_pid = pid;
        last_bifrost_get_hwnd = hwnd;
        const bool should_fail =
            fail_get_wb_bifrost_all ||
            (fail_get_wb_bifrost_pid != 0u && fail_get_wb_bifrost_pid == pid);
        if (should_fail) {
            return catia::ComCallResult{false, "", failure_hresult, failure_error};
        }
        return catia::ComCallResult{true, workbench_id, 0u, ""};
    }

    catia::ComCallResult StartCommandBifrost(
        std::uint32_t pid,
        std::uint64_t hwnd,
        std::string_view header_id
    ) override {
        ++start_cmd_bifrost_calls;
        last_bifrost_start_pid = pid;
        last_bifrost_start_hwnd = hwnd;
        last_bifrost_header.assign(header_id);
        const bool should_fail =
            fail_start_bifrost_all ||
            (fail_start_bifrost_pid != 0u && fail_start_bifrost_pid == pid);
        if (should_fail) {
            return catia::ComCallResult{false, "", failure_hresult, failure_error};
        }
        return catia::ComCallResult{true, "", 0u, ""};
    }

    void InvalidatePid(std::uint32_t pid) override {
        ++invalidate_calls;
        invalidated_pids.push_back(pid);
    }

    void ClearAll() override {
        ++clear_calls;
    }
};

class MockPowerInputSender final : public catia::IPowerInputSender {
public:
    mutable std::vector<std::pair<std::uint64_t, std::string>> calls;
    bool result = true;
    std::string error = "simulated power-input failure";

    bool SubmitCommand(
        std::uint64_t power_input_hwnd,
        std::string_view header_id,
        std::string* out_error
    ) const override {
        calls.emplace_back(power_input_hwnd, std::string(header_id));
        if (!result) {
            if (out_error != nullptr) {
                *out_error = error;
            }
            return false;
        }
        return true;
    }
};

catia::CatiaInstanceInfo MakeInstance(
    std::uint32_t pid,
    std::uint64_t creation_time,
    std::uint64_t main_hwnd,
    std::uint64_t power_input_hwnd,
    std::string title
) {
    catia::CatiaInstanceInfo info;
    info.pid = pid;
    info.creation_time = creation_time;
    info.main_hwnd = main_hwnd;
    info.power_input_hwnd = power_input_hwnd;
    info.window_title = std::move(title);
    info.exe_path = "C:\\Program Files\\Dassault Systemes\\B27\\win_b64\\code\\bin\\CNEXT.exe";
    info.install_root = catia::DeriveCatiaInstallRootFromExePath(info.exe_path);
    info.channel = "Power-Input";
    return info;
}

catia::CatiaConfig MakeConfig(catia::EngineMode mode, std::uint32_t cooldown_ms = 2000u) {
    catia::CatiaConfig cfg;
    cfg.mode = mode;
    cfg.bifrost_dll_path = "C:\\fake\\Bifrost64.dll";
    cfg.bifrost_module = "CATIA";
    cfg.bifrost_symbol = "GetCATIA";
    cfg.timeout_ms = 1500u;
    cfg.fail_cooldown_ms = cooldown_ms;
    cfg.use_com_workbench = true;
    return cfg;
}

struct TestHarness {
    MockProcessProvider* provider = nullptr;
    MockComBackend* backend = nullptr;
    MockPowerInputSender* sender = nullptr;
    std::unique_ptr<catia::CatiaPlatform> platform;
};

TestHarness MakeHarness() {
    auto provider = std::make_unique<MockProcessProvider>();
    provider->instances.push_back(MakeInstance(1001u, 100u, 0x1001u, 0x2001u, "CATIA V5 - [Part1]"));
    provider->instances.push_back(MakeInstance(2002u, 200u, 0x1002u, 0x2002u, "CATIA V5 - [Part2]"));
    provider->hwnd_to_pid[0x2001u] = 1001u;
    provider->hwnd_to_pid[0x2002u] = 2002u;

    auto backend = std::make_unique<MockComBackend>();
    auto sender = std::make_unique<MockPowerInputSender>();

    TestHarness harness;
    harness.provider = provider.get();
    harness.backend = backend.get();
    harness.sender = sender.get();
    harness.platform = std::make_unique<catia::CatiaPlatform>(
        std::move(provider),
        std::move(backend),
        std::move(sender)
    );
    return harness;
}

} // namespace

TEST_CASE("catia: BifrostTargetSpec matches verified x64 C ABI layout") {
    static_assert(sizeof(catia::BifrostTargetSpec) == 32);
    static_assert(offsetof(catia::BifrostTargetSpec, signature) == 0);
    static_assert(offsetof(catia::BifrostTargetSpec, struct_size) == 8);
    static_assert(offsetof(catia::BifrostTargetSpec, flags) == 12);
    static_assert(offsetof(catia::BifrostTargetSpec, module_name) == 16);
    static_assert(offsetof(catia::BifrostTargetSpec, factory_symbol) == 24);

    CHECK(sizeof(catia::BifrostTargetSpec) == static_cast<std::size_t>(32));
    CHECK(catia::kBifrostSpecSignature == 0x0054534F52464942ULL);
    CHECK(catia::kBifrostFlagNone == 0u);
    CHECK(catia::kBifrostFlagBorrowedPtr == 1u);
    CHECK(catia::kBifrostFlagAddRefedPtr == 2u);
    CHECK(catia::kBifrostFlagAllowLowIl == 4u);

    const catia::BifrostTargetSpec spec;
    CHECK(spec.signature == 0x0054534F52464942ULL);
    CHECK(spec.struct_size == 32u);
    CHECK(spec.flags == catia::kBifrostFlagBorrowedPtr);
    CHECK(spec.module_name == nullptr);
    CHECK(spec.factory_symbol == nullptr);
}

TEST_CASE("catia: DeriveCatiaInstallRootFromExePath derives win_b64 root") {
    CHECK(
        catia::DeriveCatiaInstallRootFromExePath(
            "C:\\Program Files\\Dassault Systemes\\B27\\win_b64\\code\\bin\\CNEXT.exe"
        ) == "C:\\Program Files\\Dassault Systemes\\B27\\win_b64"
    );
    CHECK(
        catia::DeriveCatiaInstallRootFromExePath(
            "C:/Program Files/Dassault Systemes/B27/win_b64/code/bin/CNEXT.exe"
        ) == "C:\\Program Files\\Dassault Systemes\\B27\\win_b64"
    );
    CHECK(
        catia::DeriveCatiaInstallRootFromExePath(
            "C:\\CATIA\\WIN_B64\\CODE\\BIN\\CNEXT.EXE"
        ) == "C:\\CATIA\\WIN_B64"
    );
    CHECK(catia::DeriveCatiaInstallRootFromExePath("").empty());
    CHECK(catia::DeriveCatiaInstallRootFromExePath("CNEXT.exe").empty());
}

TEST_CASE("catia: EngineMode parsing and formatting are case-insensitive") {
    CHECK(catia::ParseEngineMode("legacy") == catia::EngineMode::Legacy);
    CHECK(catia::ParseEngineMode("COM_STANDARD") == catia::EngineMode::ComStandard);
    CHECK(catia::ParseEngineMode("  Com_Bifrost \t") == catia::EngineMode::ComBifrost);
    CHECK(
        catia::ParseEngineMode("unknown", catia::EngineMode::ComStandard) ==
        catia::EngineMode::ComStandard
    );
    CHECK(std::string_view(catia::EngineModeToString(catia::EngineMode::Legacy)) == "legacy");
    CHECK(
        std::string_view(catia::EngineModeToString(catia::EngineMode::ComStandard)) ==
        "com_standard"
    );
    CHECK(
        std::string_view(catia::EngineModeToString(catia::EngineMode::ComBifrost)) ==
        "com_bifrost"
    );
}

TEST_CASE("catia: StaComExecutor runs on dedicated STA thread with nested invoke and restart") {
    catia::StaComExecutor executor;
    CHECK_FALSE(executor.IsRunning());
    CHECK(executor.ThreadId() == 0u);
    CHECK_THROWS_AS(executor.Invoke([]() { return 1; }), std::runtime_error);

    REQUIRE(executor.Start());
    CHECK(executor.IsRunning());
    const std::uint32_t sta_thread_id = executor.ThreadId();
    CHECK(sta_thread_id != 0u);

    const std::thread::id caller_thread_id = std::this_thread::get_id();
    const auto worker_info = executor.Invoke([&executor]() {
        return std::make_pair(std::this_thread::get_id(), executor.ThreadId());
    });
    CHECK(worker_info.first != caller_thread_id);
    CHECK(worker_info.second == sta_thread_id);

    const int nested = executor.Invoke([&executor]() {
        return executor.Invoke([]() { return 42; });
    });
    CHECK(nested == 42);

    int counter = 0;
    executor.Invoke([&counter]() { counter = 7; });
    CHECK(counter == 7);

    executor.Stop();
    CHECK_FALSE(executor.IsRunning());
    CHECK(executor.ThreadId() == 0u);
    executor.Stop();
    CHECK_FALSE(executor.IsRunning());
    CHECK_THROWS_AS(executor.Invoke([]() { return 1; }), std::runtime_error);

    REQUIRE(executor.Start());
    CHECK(executor.IsRunning());
    CHECK(executor.Invoke([]() { return 9; }) == 9);
    executor.Stop();
    CHECK_FALSE(executor.IsRunning());
}

TEST_CASE("catia: legacy mode always routes to Power-Input") {
    auto harness = MakeHarness();
    REQUIRE(harness.platform->Configure(MakeConfig(catia::EngineMode::Legacy)));

    const auto wb = harness.platform->GetWorkbenchId(1001u);
    CHECK_FALSE(wb.ok);
    CHECK(wb.channel == "Power-Input");
    CHECK(wb.pid == 1001u);
    CHECK(wb.error == "COM disabled in legacy mode");
    CHECK(harness.backend->get_wb_rot_calls == 0);
    CHECK(harness.backend->get_wb_bifrost_calls == 0);

    const auto cmd = harness.platform->StartCommand("CATPad", 1001u);
    CHECK(cmd.ok);
    CHECK(cmd.channel == "Power-Input");
    CHECK(cmd.header_id == "CATPad");
    CHECK(cmd.pid == 1001u);
    REQUIRE(harness.sender->calls.size() == 1u);
    CHECK(harness.sender->calls[0].first == std::uint64_t{0x2001});
    CHECK(harness.sender->calls[0].second == "CATPad");
    CHECK(harness.backend->start_cmd_rot_calls == 0);
    CHECK(harness.backend->start_cmd_bifrost_calls == 0);

    const auto empty = harness.platform->StartCommand("", 1001u);
    CHECK_FALSE(empty.ok);
    CHECK(harness.sender->calls.size() == 1u);

    const auto instances = harness.platform->ListInstances();
    REQUIRE(instances.size() == 2u);
    CHECK(instances[0].pid == 1001u);
    CHECK(instances[0].channel == "Power-Input");
    CHECK(instances[1].pid == 2002u);
    CHECK(instances[1].channel == "Power-Input");
}

TEST_CASE("catia: use_com_workbench=false disables COM workbench query without invoking backend") {
    for (const auto mode : {catia::EngineMode::ComBifrost, catia::EngineMode::ComStandard}) {
        auto harness = MakeHarness();
        catia::CatiaConfig cfg = MakeConfig(mode);
        cfg.use_com_workbench = false;
        REQUIRE(harness.platform->Configure(cfg));

        const auto wb = harness.platform->GetWorkbenchId(1001u);
        CHECK_FALSE(wb.ok);
        CHECK(wb.channel == "Power-Input");
        CHECK(wb.pid == 1001u);
        CHECK(wb.error == "COM workbench query disabled by config");
        CHECK(harness.backend->get_wb_rot_calls == 0);
        CHECK(harness.backend->get_wb_bifrost_calls == 0);
    }
}

TEST_CASE("catia: com_standard routes oldest instance to ROT and secondary to Power-Input") {
    auto harness = MakeHarness();
    harness.provider->instances = {
        MakeInstance(2002u, 200u, 0x1002u, 0x2002u, "CATIA V5 - [Part2]"),
        MakeInstance(1001u, 100u, 0x1001u, 0x2001u, "CATIA V5 - [Part1]")
    };
    REQUIRE(harness.platform->Configure(MakeConfig(catia::EngineMode::ComStandard)));

    const auto wb_primary = harness.platform->GetWorkbenchId(1001u);
    CHECK(wb_primary.ok);
    CHECK(wb_primary.channel == "ROT");
    CHECK(wb_primary.workbench_id == "PartDesign");
    CHECK(wb_primary.pid == 1001u);
    CHECK(harness.backend->get_wb_rot_calls == 1);
    CHECK(harness.backend->last_rot_pid == 1001u);

    const auto wb_secondary = harness.platform->GetWorkbenchId(2002u);
    CHECK_FALSE(wb_secondary.ok);
    CHECK(wb_secondary.channel == "Power-Input");
    CHECK(wb_secondary.pid == 2002u);
    CHECK_FALSE(wb_secondary.error.empty());
    CHECK(harness.backend->get_wb_rot_calls == 1);

    const auto cmd_secondary = harness.platform->StartCommand("CATPocket", 2002u);
    CHECK(cmd_secondary.ok);
    CHECK(cmd_secondary.channel == "Power-Input");
    CHECK(harness.backend->start_cmd_rot_calls == 0);
    REQUIRE(harness.sender->calls.size() == 1u);
    CHECK(harness.sender->calls[0].first == std::uint64_t{0x2002});
    CHECK(harness.sender->calls[0].second == "CATPocket");

    const auto cmd_primary = harness.platform->StartCommand("CATPad", 1001u);
    CHECK(cmd_primary.ok);
    CHECK(cmd_primary.channel == "ROT");
    CHECK(harness.backend->start_cmd_rot_calls == 1);
    CHECK(harness.backend->last_rot_header == "CATPad");

    const auto instances = harness.platform->ListInstances();
    REQUIRE(instances.size() == 2u);
    CHECK(instances[0].pid == 1001u);
    CHECK(instances[0].channel == "ROT");
    CHECK(instances[1].pid == 2002u);
    CHECK(instances[1].channel == "Power-Input");

    harness.backend->fail_start_rot = true;
    const auto cmd_fallback = harness.platform->StartCommand("CATFillet", 1001u);
    CHECK(cmd_fallback.ok);
    CHECK(cmd_fallback.channel == "Power-Input");
    CHECK(harness.backend->start_cmd_rot_calls == 2);
    REQUIRE(harness.sender->calls.size() == 2u);
    CHECK(harness.sender->calls[1].second == "CATFillet");
}

TEST_CASE("catia: com_bifrost routes each PID independently through Bifrost") {
    auto harness = MakeHarness();
    REQUIRE(harness.platform->Configure(MakeConfig(catia::EngineMode::ComBifrost)));

    const auto wb1 = harness.platform->GetWorkbenchId(1001u);
    CHECK(wb1.ok);
    CHECK(wb1.channel == "Bifrost");
    CHECK(wb1.workbench_id == "PartDesign");
    CHECK(wb1.pid == 1001u);
    CHECK(harness.backend->get_wb_bifrost_calls == 1);
    CHECK(harness.backend->last_bifrost_get_pid == 1001u);
    CHECK(harness.backend->last_bifrost_get_hwnd == std::uint64_t{0x1001});

    const auto wb2 = harness.platform->GetWorkbenchId(2002u);
    CHECK(wb2.ok);
    CHECK(wb2.channel == "Bifrost");
    CHECK(wb2.pid == 2002u);
    CHECK(harness.backend->get_wb_bifrost_calls == 2);
    CHECK(harness.backend->last_bifrost_get_pid == 2002u);
    CHECK(harness.backend->last_bifrost_get_hwnd == std::uint64_t{0x1002});

    const auto wb_hwnd = harness.platform->GetWorkbenchId(0u, 0x2002u);
    CHECK(wb_hwnd.ok);
    CHECK(wb_hwnd.channel == "Bifrost");
    CHECK(wb_hwnd.pid == 2002u);
    CHECK(harness.backend->get_wb_bifrost_calls == 3);
    CHECK(harness.backend->last_bifrost_get_pid == 2002u);

    const auto cmd1 = harness.platform->StartCommand("CATPad", 1001u);
    CHECK(cmd1.ok);
    CHECK(cmd1.channel == "Bifrost");
    CHECK(cmd1.pid == 1001u);
    CHECK(harness.backend->start_cmd_bifrost_calls == 1);
    CHECK(harness.backend->last_bifrost_start_pid == 1001u);
    CHECK(harness.backend->last_bifrost_header == "CATPad");

    const auto cmd2 = harness.platform->StartCommand("CATPocket", 2002u);
    CHECK(cmd2.ok);
    CHECK(cmd2.channel == "Bifrost");
    CHECK(cmd2.pid == 2002u);
    CHECK(harness.backend->start_cmd_bifrost_calls == 2);
    CHECK(harness.backend->last_bifrost_start_pid == 2002u);
    CHECK(harness.backend->last_bifrost_header == "CATPocket");

    CHECK(harness.sender->calls.empty());
    CHECK(harness.backend->get_wb_rot_calls == 0);
    CHECK(harness.backend->start_cmd_rot_calls == 0);

    const auto instances = harness.platform->ListInstances();
    REQUIRE(instances.size() == 2u);
    CHECK(instances[0].channel == "Bifrost");
    CHECK(instances[1].channel == "Bifrost");
}

TEST_CASE("catia: com_bifrost failure enters cooldown, expires, and retries") {
    auto harness = MakeHarness();
    REQUIRE(harness.platform->Configure(MakeConfig(catia::EngineMode::ComBifrost, 2000u)));
    harness.provider->now_ms = 10000u;

    harness.backend->fail_get_wb_bifrost_pid = 1001u;
    const auto failed = harness.platform->GetWorkbenchId(1001u);
    CHECK_FALSE(failed.ok);
    CHECK(failed.channel == "Power-Input");
    CHECK(failed.pid == 1001u);
    CHECK(failed.error.find("simulated COM failure") != std::string::npos);
    CHECK(failed.error.find("0x80070005") != std::string::npos);
    CHECK(harness.backend->get_wb_bifrost_calls == 1);
    CHECK(harness.platform->GetStatus().cooldown_entries == 1u);

    harness.backend->fail_get_wb_bifrost_pid = 0u;
    const auto cooled = harness.platform->GetWorkbenchId(1001u);
    CHECK_FALSE(cooled.ok);
    CHECK(cooled.channel == "Power-Input");
    CHECK(cooled.error.find("cooldown") != std::string::npos);
    CHECK(harness.backend->get_wb_bifrost_calls == 1);

    const auto other = harness.platform->GetWorkbenchId(2002u);
    CHECK(other.ok);
    CHECK(other.channel == "Bifrost");
    CHECK(harness.backend->get_wb_bifrost_calls == 2);

    const auto cmd = harness.platform->StartCommand("CATPad", 1001u);
    CHECK(cmd.ok);
    CHECK(cmd.channel == "Power-Input");
    CHECK(harness.backend->start_cmd_bifrost_calls == 0);
    REQUIRE(harness.sender->calls.size() == 1u);
    CHECK(harness.sender->calls[0].first == std::uint64_t{0x2001});

    const auto instances = harness.platform->ListInstances();
    REQUIRE(instances.size() == 2u);
    CHECK(instances[0].pid == 1001u);
    CHECK(instances[0].channel == "Power-Input");
    CHECK(instances[1].pid == 2002u);
    CHECK(instances[1].channel == "Bifrost");

    harness.provider->now_ms += 2001u;
    const auto retried = harness.platform->GetWorkbenchId(1001u);
    CHECK(retried.ok);
    CHECK(retried.channel == "Bifrost");
    CHECK(retried.workbench_id == "PartDesign");
    CHECK(harness.backend->get_wb_bifrost_calls == 3);
    CHECK(harness.platform->GetStatus().cooldown_entries == 0u);
}

TEST_CASE("catia: com_bifrost StartCommand failure falls back and cools down") {
    auto harness = MakeHarness();
    REQUIRE(harness.platform->Configure(MakeConfig(catia::EngineMode::ComBifrost, 2000u)));
    harness.provider->now_ms = 5000u;

    harness.backend->fail_start_bifrost_pid = 1001u;
    const auto first = harness.platform->StartCommand("CATPad", 1001u);
    CHECK(first.ok);
    CHECK(first.channel == "Power-Input");
    CHECK(first.pid == 1001u);
    CHECK(first.header_id == "CATPad");
    CHECK(harness.backend->start_cmd_bifrost_calls == 1);
    REQUIRE(harness.sender->calls.size() == 1u);
    CHECK(harness.sender->calls[0].second == "CATPad");
    CHECK(harness.platform->GetStatus().cooldown_entries == 1u);

    harness.backend->fail_start_bifrost_pid = 0u;
    const auto second = harness.platform->StartCommand("CATPocket", 1001u);
    CHECK(second.ok);
    CHECK(second.channel == "Power-Input");
    CHECK(harness.backend->start_cmd_bifrost_calls == 1);
    REQUIRE(harness.sender->calls.size() == 2u);
    CHECK(harness.sender->calls[1].second == "CATPocket");

    harness.provider->now_ms += 2001u;
    const auto third = harness.platform->StartCommand("CATFillet", 1001u);
    CHECK(third.ok);
    CHECK(third.channel == "Bifrost");
    CHECK(harness.backend->start_cmd_bifrost_calls == 2);
    CHECK(harness.sender->calls.size() == 2u);
}

TEST_CASE("catia: com_bifrost PID reuse immediately evicts cooldown and reconnects") {
    auto harness = MakeHarness();
    REQUIRE(harness.platform->Configure(MakeConfig(catia::EngineMode::ComBifrost, 5000u)));
    harness.provider->now_ms = 5000u;

    harness.backend->fail_get_wb_bifrost_pid = 1001u;
    const auto failed = harness.platform->GetWorkbenchId(1001u);
    CHECK_FALSE(failed.ok);
    CHECK(harness.backend->get_wb_bifrost_calls == 1);
    CHECK(harness.platform->GetStatus().cooldown_entries == 1u);

    for (auto& inst : harness.provider->instances) {
        if (inst.pid == 1001u) {
            inst.creation_time = 999u;
        }
    }
    harness.backend->fail_get_wb_bifrost_pid = 0u;
    const auto reconnected = harness.platform->GetWorkbenchId(1001u);
    CHECK(reconnected.ok);
    CHECK(reconnected.channel == "Bifrost");
    CHECK(reconnected.pid == 1001u);
    CHECK(harness.backend->get_wb_bifrost_calls == 2);
    CHECK(harness.platform->GetStatus().cooldown_entries == 0u);
    REQUIRE(harness.backend->invalidated_pids.size() == 1u);
    CHECK(harness.backend->invalidated_pids[0] == 1001u);

    harness.platform->InvalidatePid(1001u);
    CHECK(harness.backend->invalidated_pids.size() == 2u);
}

TEST_CASE("catia: real Win32ComSessionBackend degrades gracefully when Bifrost DLL is absent") {
    auto provider = std::make_unique<MockProcessProvider>();
    MockProcessProvider* provider_ptr = provider.get();
    provider_ptr->instances.push_back(
        MakeInstance(1001u, 100u, 0x1001u, 0x2001u, "CATIA V5 - [Part1]")
    );
    auto sender = std::make_unique<MockPowerInputSender>();
    MockPowerInputSender* sender_ptr = sender.get();

    catia::CatiaPlatform platform(std::move(provider), nullptr, std::move(sender));

    catia::CatiaConfig cfg;
    cfg.mode = catia::EngineMode::ComBifrost;
    cfg.bifrost_dll_path = "C:\\nonexistent_uclc_test_dir\\Bifrost64.dll";
    cfg.bifrost_module = "CATIA";
    cfg.bifrost_symbol = "GetCATIA";
    cfg.timeout_ms = 100u;
    cfg.fail_cooldown_ms = 2000u;

    std::string configure_error;
    const bool configured = platform.Configure(cfg, &configure_error);
    CHECK_FALSE(configured);
    CHECK_FALSE(configure_error.empty());

    const auto status = platform.GetStatus();
    CHECK(status.mode == catia::EngineMode::ComBifrost);
    CHECK(status.sta_running);
    CHECK_FALSE(status.bifrost_loaded);
    CHECK(status.bifrost_dll_path == cfg.bifrost_dll_path);

    const auto wb = platform.GetWorkbenchId(1001u);
    CHECK_FALSE(wb.ok);
    CHECK(wb.channel == "Power-Input");
    CHECK(wb.pid == 1001u);
    CHECK_FALSE(wb.error.empty());

    const auto cmd = platform.StartCommand("CATPad", 1001u);
    CHECK(cmd.ok);
    CHECK(cmd.channel == "Power-Input");
    REQUIRE(sender_ptr->calls.size() == 1u);
    CHECK(sender_ptr->calls[0].first == std::uint64_t{0x2001});
    CHECK(sender_ptr->calls[0].second == "CATPad");
}

TEST_CASE("catia: JSON-RPC endpoints configure, status, list_instances, get_workbench, start_command") {
    auto harness = MakeHarness();
    uclc::rpc::RuntimeInfo info;
    info.version = uclc::rpc::kCoreVersion;
    uclc::rpc::JsonRpcDispatcher dispatcher(std::move(info));
    catia::RegisterCatiaRpcMethods(dispatcher, *harness.platform);

    auto dispatch = [&dispatcher](std::string_view request) -> uclc::rpc::YyjsonDocPtr {
        const auto res = dispatcher.Dispatch(request);
        REQUIRE(res.response_json.has_value());
        return ParseJson(*res.response_json);
    };

    {
        const auto doc = dispatch(
            R"({"jsonrpc":"2.0","id":1,"method":"catia.configure","params":{"mode":"com_bifrost","bifrost_dll_path":"C:\\fake\\Bifrost64.dll","bifrost_module":"CATIA","bifrost_symbol":"GetCATIA","timeout_ms":800,"fail_cooldown_ms":1200,"use_com_workbench":false}})"
        );
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        CHECK(yyjson_obj_get(root, "error") == nullptr);
        yyjson_val* result = yyjson_obj_get(root, "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_is_true(yyjson_obj_get(result, "ok")));
        yyjson_val* status = yyjson_obj_get(result, "status");
        REQUIRE(yyjson_is_obj(status));
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(status, "mode"))) == "com_bifrost");
        CHECK(yyjson_is_true(yyjson_obj_get(status, "sta_running")));
        CHECK(yyjson_is_true(yyjson_obj_get(status, "bifrost_loaded")));
        CHECK(yyjson_get_uint(yyjson_obj_get(status, "cooldown_entries")) == 0u);
        CHECK(
            std::string_view(yyjson_get_str(yyjson_obj_get(status, "bifrost_dll_path"))) ==
            "C:\\fake\\Bifrost64.dll"
        );
        CHECK(harness.backend->last_cfg.timeout_ms == 800u);
        CHECK(harness.backend->last_cfg.fail_cooldown_ms == 1200u);
        CHECK_FALSE(harness.backend->last_cfg.use_com_workbench);
    }

    {
        const auto doc = dispatch(R"({"jsonrpc":"2.0","id":2,"method":"catia.status"})");
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        CHECK(yyjson_obj_get(root, "error") == nullptr);
        yyjson_val* result = yyjson_obj_get(root, "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(result, "mode"))) == "com_bifrost");
        CHECK(yyjson_is_true(yyjson_obj_get(result, "sta_running")));
        CHECK(yyjson_is_true(yyjson_obj_get(result, "bifrost_loaded")));
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "cooldown_entries")) == 0u);
        CHECK(
            std::string_view(yyjson_get_str(yyjson_obj_get(result, "bifrost_dll_path"))) ==
            "C:\\fake\\Bifrost64.dll"
        );
    }

    {
        const auto doc = dispatch(R"({"jsonrpc":"2.0","id":3,"method":"catia.list_instances"})");
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        CHECK(yyjson_obj_get(root, "error") == nullptr);
        yyjson_val* result = yyjson_obj_get(root, "result");
        REQUIRE(yyjson_is_obj(result));
        yyjson_val* instances = yyjson_obj_get(result, "instances");
        REQUIRE(yyjson_is_arr(instances));
        CHECK(yyjson_arr_size(instances) == static_cast<std::size_t>(2));
        yyjson_val* first = yyjson_arr_get(instances, 0);
        REQUIRE(yyjson_is_obj(first));
        CHECK(yyjson_get_uint(yyjson_obj_get(first, "pid")) == 1001u);
        CHECK(yyjson_get_uint(yyjson_obj_get(first, "creation_time")) == 100u);
        CHECK(yyjson_get_uint(yyjson_obj_get(first, "main_hwnd")) == 0x1001u);
        CHECK(yyjson_get_uint(yyjson_obj_get(first, "power_input_hwnd")) == 0x2001u);
        CHECK(
            std::string_view(yyjson_get_str(yyjson_obj_get(first, "window_title"))) ==
            "CATIA V5 - [Part1]"
        );
        CHECK(
            std::string_view(yyjson_get_str(yyjson_obj_get(first, "install_root"))) ==
            "C:\\Program Files\\Dassault Systemes\\B27\\win_b64"
        );
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(first, "channel"))) == "Bifrost");
    }

    {
        const auto doc = dispatch(
            R"({"jsonrpc":"2.0","id":40,"method":"catia.get_workbench","params":{"pid":2002}})"
        );
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        CHECK(yyjson_obj_get(root, "error") == nullptr);
        yyjson_val* result = yyjson_obj_get(root, "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_is_false(yyjson_obj_get(result, "ok")));
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(result, "channel"))) == "Power-Input");
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "pid")) == 2002u);
    }

    {
        const auto doc = dispatch(
            R"({"jsonrpc":"2.0","id":41,"method":"catia.configure","params":{"use_com_workbench":true}})"
        );
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        CHECK(yyjson_obj_get(root, "error") == nullptr);
        yyjson_val* result = yyjson_obj_get(root, "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_is_true(yyjson_obj_get(result, "ok")));
        CHECK(harness.backend->last_cfg.use_com_workbench);
    }

    {
        const auto doc = dispatch(
            R"({"jsonrpc":"2.0","id":4,"method":"catia.get_workbench","params":{"pid":2002}})"
        );
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        CHECK(yyjson_obj_get(root, "error") == nullptr);
        yyjson_val* result = yyjson_obj_get(root, "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_is_true(yyjson_obj_get(result, "ok")));
        CHECK(
            std::string_view(yyjson_get_str(yyjson_obj_get(result, "workbench_id"))) ==
            "PartDesign"
        );
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(result, "channel"))) == "Bifrost");
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "pid")) == 2002u);
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(result, "error"))).empty());
    }

    {
        const auto doc = dispatch(
            R"({"jsonrpc":"2.0","id":5,"method":"catia.start_command","params":{"header_id":"CATPad","pid":1001}})"
        );
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        CHECK(yyjson_obj_get(root, "error") == nullptr);
        yyjson_val* result = yyjson_obj_get(root, "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_is_true(yyjson_obj_get(result, "ok")));
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(result, "channel"))) == "Bifrost");
        CHECK(
            std::string_view(yyjson_get_str(yyjson_obj_get(result, "header_id"))) == "CATPad"
        );
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "pid")) == 1001u);
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(result, "error"))).empty());
    }

    {
        const auto doc = dispatch(
            R"({"jsonrpc":"2.0","id":6,"method":"catia.start_command","params":{"header_id":"","pid":1001}})"
        );
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        yyjson_val* error = yyjson_obj_get(root, "error");
        REQUIRE(yyjson_is_obj(error));
        CHECK(yyjson_get_int(yyjson_obj_get(error, "code")) == uclc::rpc::kInvalidParams);
    }

    {
        const auto doc = dispatch(
            R"({"jsonrpc":"2.0","id":7,"method":"catia.start_command","params":{"pid":1001}})"
        );
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        yyjson_val* error = yyjson_obj_get(root, "error");
        REQUIRE(yyjson_is_obj(error));
        CHECK(yyjson_get_int(yyjson_obj_get(error, "code")) == uclc::rpc::kInvalidParams);
    }

    {
        const auto doc = dispatch(
            R"({"jsonrpc":"2.0","id":8,"method":"catia.get_workbench","params":{"pid":"bad"}})"
        );
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        yyjson_val* error = yyjson_obj_get(root, "error");
        REQUIRE(yyjson_is_obj(error));
        CHECK(yyjson_get_int(yyjson_obj_get(error, "code")) == uclc::rpc::kInvalidParams);
    }
}
