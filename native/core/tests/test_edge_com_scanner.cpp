#include "doctest.h"

#include "catia/catia_platform.hpp"
#include "edge/edge_com_scanner.hpp"

#include <cmath>
#include <cstdint>
#include <limits>
#include <map>
#include <memory>
#include <optional>
#include <stdexcept>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <oleauto.h>

namespace catia = uclc::catia;
namespace edge = uclc::edge;

namespace {

class ScannerMockProcessProvider final : public catia::IProcessProvider {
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

class ScannerMockComBackend final : public catia::IComSessionBackend {
public:
    bool bifrost_loaded = false;
    int invoke_raw_calls = 0;
    int start_cmd_bifrost_calls = 0;
    std::uint32_t last_raw_pid = 0u;
    std::uint64_t last_raw_hwnd = 0u;
    std::string last_start_header;
    std::vector<std::uint32_t> invalidated_pids;

    void* fake_app_ptr = reinterpret_cast<void*>(static_cast<std::uintptr_t>(0x12345678u));
    bool fail_raw = false;
    std::uint32_t fail_hresult = 0x80010108u;
    std::string fail_error = "simulated raw bifrost error";

    bool Configure(const catia::CatiaConfig& cfg, std::string* out_error) override {
        (void)out_error;
        bifrost_loaded = (cfg.mode == catia::EngineMode::ComBifrost);
        return true;
    }

    bool IsBifrostLoaded() const override {
        return bifrost_loaded;
    }

    catia::ComCallResult GetWorkbenchIdRot(std::uint32_t pid) override {
        (void)pid;
        return catia::ComCallResult{false, "", 0u, "unused"};
    }

    catia::ComCallResult StartCommandRot(std::uint32_t pid, std::string_view header_id) override {
        (void)pid;
        (void)header_id;
        return catia::ComCallResult{false, "", 0u, "unused"};
    }

    catia::ComCallResult GetWorkbenchIdBifrost(std::uint32_t pid, std::uint64_t hwnd) override {
        (void)pid;
        (void)hwnd;
        return catia::ComCallResult{true, "PartDesign", 0u, ""};
    }

    catia::ComCallResult StartCommandBifrost(
        std::uint32_t pid,
        std::uint64_t hwnd,
        std::string_view header_id
    ) override {
        (void)pid;
        (void)hwnd;
        ++start_cmd_bifrost_calls;
        last_start_header.assign(header_id);
        return catia::ComCallResult{true, "", 0u, ""};
    }

    catia::ComCallResult InvokeBifrostRaw(
        std::uint32_t pid,
        std::uint64_t hwnd,
        const catia::RawComCallback& callback
    ) override {
        ++invoke_raw_calls;
        last_raw_pid = pid;
        last_raw_hwnd = hwnd;
        if (fail_raw) {
            return catia::ComCallResult{false, "", fail_hresult, fail_error};
        }
        return callback(fake_app_ptr);
    }

    void InvalidatePid(std::uint32_t pid) override {
        invalidated_pids.push_back(pid);
    }

    void ClearAll() override {}
};

class ScannerMockPowerInputSender final : public catia::IPowerInputSender {
public:
    bool SubmitCommand(
        std::uint64_t power_input_hwnd,
        std::string_view header_id,
        std::string* out_error
    ) const override {
        (void)power_input_hwnd;
        (void)header_id;
        (void)out_error;
        return true;
    }
};

catia::CatiaInstanceInfo MakeTestInstance(
    std::uint32_t pid,
    std::uint64_t ctime,
    std::uint64_t main_hwnd
) {
    catia::CatiaInstanceInfo info;
    info.pid = pid;
    info.creation_time = ctime;
    info.main_hwnd = main_hwnd;
    info.power_input_hwnd = main_hwnd + 0x1000u;
    info.window_title = "CATIA V5 - [Part1]";
    return info;
}

catia::CatiaConfig MakeBifrostConfig(std::uint32_t cooldown_ms = 2000u) {
    catia::CatiaConfig cfg;
    cfg.mode = catia::EngineMode::ComBifrost;
    cfg.bifrost_dll_path = "C:\\fake\\Bifrost64.dll";
    cfg.bifrost_module = "CATIA";
    cfg.bifrost_symbol = "GetCATIA";
    cfg.timeout_ms = 1500u;
    cfg.fail_cooldown_ms = cooldown_ms;
    return cfg;
}

} // namespace

TEST_CASE("edge_com_scanner: IsPartDesignWorkbench matches PartDesign aliases case-insensitively") {
    CHECK(edge::IsPartDesignWorkbench("PartDesign"));
    CHECK(edge::IsPartDesignWorkbench("CATPrtWorkbench"));
    CHECK(edge::IsPartDesignWorkbench("PrtCfg"));
    CHECK(edge::IsPartDesignWorkbench("partdesign"));
    CHECK(edge::IsPartDesignWorkbench("  catprtworkbench \t\r\n"));
    CHECK(edge::IsPartDesignWorkbench("PRTCFG"));

    CHECK_FALSE(edge::IsPartDesignWorkbench(""));
    CHECK_FALSE(edge::IsPartDesignWorkbench("   "));
    CHECK_FALSE(edge::IsPartDesignWorkbench("Assembly"));
    CHECK_FALSE(edge::IsPartDesignWorkbench("CATShapeDesignWorkbench"));
    CHECK_FALSE(edge::IsPartDesignWorkbench("PartDesignExtra"));
}

TEST_CASE("edge_com_scanner: IsDialogCandidateWindow enforces root, owner/class, and title rules") {
    constexpr std::uint64_t kRoot = 0x1000u;
    constexpr std::uint64_t kChild = 0x2000u;

    // Root window is rejected even when title contains Fillet / 倒圆角
    CHECK_FALSE(edge::IsDialogCandidateWindow(kRoot, kRoot, 0u, "#32770", "Edge Fillet Definition"));
    CHECK_FALSE(edge::IsDialogCandidateWindow(kRoot, kRoot, 0x999u, "#32770", "倒圆角定义"));

    // Zero hwnd or empty title rejected
    CHECK_FALSE(edge::IsDialogCandidateWindow(0u, kRoot, kRoot, "#32770", "Edge Fillet"));
    CHECK_FALSE(edge::IsDialogCandidateWindow(kChild, kRoot, kRoot, "#32770", ""));

    // Unowned non-#32770 top-level window rejected
    CHECK_FALSE(edge::IsDialogCandidateWindow(kChild, kRoot, 0u, "AfxFrameOrView", "Edge Fillet"));
    CHECK_FALSE(edge::IsDialogCandidateWindow(kChild, kRoot, 0u, "CATIA_MAIN", "Chamfer Definition"));

    // #32770 dialog accepted even without owner
    CHECK(edge::IsDialogCandidateWindow(kChild, kRoot, 0u, "#32770", "Edge Fillet Definition"));
    CHECK(edge::IsDialogCandidateWindow(kChild, kRoot, 0u, " #32770 ", "CHAMFER Definition"));

    // Owned child window with custom class accepted
    CHECK(edge::IsDialogCandidateWindow(kChild, kRoot, kRoot, "Afx:00400000:8", "Variable Fillet"));
    CHECK(edge::IsDialogCandidateWindow(kChild, kRoot, kRoot, "CustomDlg", "Chamfer"));

    // Chinese titles accepted
    CHECK(edge::IsDialogCandidateWindow(kChild, kRoot, kRoot, "AfxWnd", "倒圆角定义"));
    CHECK(edge::IsDialogCandidateWindow(kChild, kRoot, 0u, "#32770", "倒角定义"));

    // Non-fillet/chamfer dialog rejected
    CHECK_FALSE(edge::IsDialogCandidateWindow(kChild, kRoot, kRoot, "#32770", "Pad Definition"));
    CHECK_FALSE(edge::IsDialogCandidateWindow(kChild, kRoot, 0u, "#32770", "凸台定义"));
}

TEST_CASE("edge_com_scanner: ScopedRestoreGuard runs on normal exit, unwinds on exception, and supports Dismiss") {
    int count = 0;
    {
        edge::ScopedRestoreGuard g([&]() { ++count; });
        CHECK(g.Active());
    }
    CHECK(count == 1);

    try {
        edge::ScopedRestoreGuard g([&]() { count += 10; });
        throw std::runtime_error("boom");
    } catch (const std::runtime_error&) {
    }
    CHECK(count == 11);

    {
        edge::ScopedRestoreGuard g([&]() { count += 100; });
        g.Dismiss();
        CHECK_FALSE(g.Active());
    }
    CHECK(count == 11);

    // Move transfers ownership without double-firing
    {
        edge::ScopedRestoreGuard g1([&]() { count += 5; });
        edge::ScopedRestoreGuard g2(std::move(g1));
        CHECK_FALSE(g1.Active());
        CHECK(g2.Active());
    }
    CHECK(count == 16);
}

TEST_CASE("edge_com_scanner: PointsLookValid validates 9-double curve point triples") {
    // Valid non-degenerate line/curve points
    CHECK(edge::PointsLookValid({0.0, 0.0, 0.0, 5.0, 0.0, 0.0, 10.0, 0.0, 0.0}));
    CHECK(edge::PointsLookValid({1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 1.0, 2.0, 3.0})); // closed circle: s==e != m

    // Too short
    CHECK_FALSE(edge::PointsLookValid({}));
    CHECK_FALSE(edge::PointsLookValid({1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0}));

    // All zeros
    CHECK_FALSE(edge::PointsLookValid({0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0}));

    // Degenerate s == m == e (non-zero)
    CHECK_FALSE(edge::PointsLookValid({5.0, 6.0, 7.0, 5.0, 6.0, 7.0, 5.0, 6.0, 7.0}));

    // Non-finite values rejected
    CHECK_FALSE(edge::PointsLookValid({
        0.0, 0.0, 0.0,
        std::numeric_limits<double>::quiet_NaN(), 0.0, 0.0,
        10.0, 0.0, 0.0
    }));
}

TEST_CASE("edge_com_scanner: ParseFaceGeomFromArrays matches CATIA plane, cylinder, sphere, and cone rules") {
    SUBCASE("plane with 9 doubles uses cross(d1, d2) as normal and first triple as origin") {
        const edge::FaceGeom g = edge::ParseFaceGeomFromArrays(
            "Plane",
            3,
            {10.0, 20.0, 30.0, 2.0, 0.0, 0.0, 0.0, 3.0, 0.0},
            {},
            {},
            {},
            std::nullopt
        );
        CHECK(g.kind == "plane");
        CHECK(g.has_normal);
        CHECK(g.has_origin);
        CHECK(g.normal.x == doctest::Approx(0.0));
        CHECK(g.normal.y == doctest::Approx(0.0));
        CHECK(g.normal.z == doctest::Approx(1.0));
        CHECK(g.origin.x == doctest::Approx(10.0));
        CHECK(g.origin.y == doctest::Approx(20.0));
        CHECK(g.origin.z == doctest::Approx(30.0));
    }

    SUBCASE("plane with 6 doubles uses unit-norm heuristic to pick normal vs origin") {
        // First triple is origin (len=50), second triple is unit normal (0, 1, 0)
        const edge::FaceGeom g1 = edge::ParseFaceGeomFromArrays(
            "",
            -1,
            {30.0, 40.0, 0.0, 0.0, 1.0, 0.0},
            {},
            {},
            {},
            std::nullopt
        );
        CHECK(g1.kind == "plane");
        CHECK(g1.has_normal);
        CHECK(g1.has_origin);
        CHECK(g1.normal.x == doctest::Approx(0.0));
        CHECK(g1.normal.y == doctest::Approx(1.0));
        CHECK(g1.normal.z == doctest::Approx(0.0));
        CHECK(g1.origin.x == doctest::Approx(30.0));
        CHECK(g1.origin.y == doctest::Approx(40.0));
        CHECK(g1.origin.z == doctest::Approx(0.0));

        // First triple is unit normal (1, 0, 0), second triple is origin (10, 20, 30)
        const edge::FaceGeom g2 = edge::ParseFaceGeomFromArrays(
            "",
            -1,
            {1.0, 0.0, 0.0, 10.0, 20.0, 30.0},
            {},
            {},
            {},
            std::nullopt
        );
        CHECK(g2.kind == "plane");
        CHECK(g2.normal.x == doctest::Approx(1.0));
        CHECK(g2.origin.x == doctest::Approx(10.0));
        CHECK(g2.origin.y == doctest::Approx(20.0));
        CHECK(g2.origin.z == doctest::Approx(30.0));
    }

    SUBCASE("cylinder GetAxis 3-double plus GetPointsOnAxis origin") {
        const edge::FaceGeom g = edge::ParseFaceGeomFromArrays(
            "Cylinder",
            4,
            {},
            {0.0, 0.0, 2.0},
            {15.0, 25.0, 0.0, 15.0, 25.0, 50.0, 15.0, 25.0, 100.0},
            {},
            std::nullopt
        );
        CHECK(g.kind == "cylinder");
        CHECK(g.has_axis);
        CHECK(g.has_origin);
        CHECK(g.axis.x == doctest::Approx(0.0));
        CHECK(g.axis.y == doctest::Approx(0.0));
        CHECK(g.axis.z == doctest::Approx(1.0));
        CHECK(g.origin.x == doctest::Approx(15.0));
        CHECK(g.origin.y == doctest::Approx(25.0));
        CHECK(g.origin.z == doctest::Approx(0.0));
    }

    SUBCASE("cylinder with empty GetAxis derives axis and origin from GetPointsOnAxis fallback") {
        const edge::FaceGeom g = edge::ParseFaceGeomFromArrays(
            "",
            4,
            {},
            {},
            {1.0, 2.0, 3.0, 1.0, 12.0, 3.0},
            {},
            std::nullopt
        );
        CHECK(g.kind == "cylinder");
        CHECK(g.has_axis);
        CHECK(g.has_origin);
        CHECK(g.axis.x == doctest::Approx(0.0));
        CHECK(g.axis.y == doctest::Approx(1.0));
        CHECK(g.axis.z == doctest::Approx(0.0));
        CHECK(g.origin.x == doctest::Approx(1.0));
        CHECK(g.origin.y == doctest::Approx(2.0));
        CHECK(g.origin.z == doctest::Approx(3.0));
    }

    SUBCASE("sphere derives center and kind") {
        const edge::FaceGeom g = edge::ParseFaceGeomFromArrays(
            "",
            -1,
            {},
            {},
            {},
            {7.5, -2.5, 11.0},
            std::nullopt
        );
        CHECK(g.kind == "sphere");
        CHECK(g.has_center);
        CHECK(g.center.x == doctest::Approx(7.5));
        CHECK(g.center.y == doctest::Approx(-2.5));
        CHECK(g.center.z == doctest::Approx(11.0));
    }

    SUBCASE("cone handles valid, missing, and out-of-range half_angle_deg") {
        const edge::FaceGeom g_with = edge::ParseFaceGeomFromArrays(
            "Cone",
            -1,
            {},
            {0.0, 0.0, 1.0, 5.0, 6.0, 7.0},
            {},
            {},
            30.0
        );
        CHECK(g_with.kind == "cone");
        CHECK(g_with.has_axis);
        CHECK(g_with.has_origin);
        REQUIRE(g_with.half_angle_deg.has_value());
        CHECK(*g_with.half_angle_deg == doctest::Approx(30.0));

        const edge::FaceGeom g_without = edge::ParseFaceGeomFromArrays(
            "Cone",
            -1,
            {},
            {0.0, 0.0, 1.0, 5.0, 6.0, 7.0},
            {},
            {},
            std::nullopt
        );
        CHECK(g_without.kind == "cone");
        CHECK_FALSE(g_without.half_angle_deg.has_value());

        const edge::FaceGeom g_invalid = edge::ParseFaceGeomFromArrays(
            "Cone",
            -1,
            {},
            {0.0, 0.0, 1.0, 5.0, 6.0, 7.0},
            {},
            {},
            95.0
        );
        CHECK(g_invalid.kind == "cone");
        CHECK_FALSE(g_invalid.half_angle_deg.has_value());
    }
}

TEST_CASE("edge_com_scanner: CatiaPlatform::InvokeWithBifrostApp handles STA hook, cooldown, PID reuse, and process helpers") {
    auto provider = std::make_unique<ScannerMockProcessProvider>();
    auto* provider_ptr = provider.get();
    provider_ptr->instances.push_back(MakeTestInstance(1001u, 100u, 0x1001u));
    provider_ptr->hwnd_to_pid[0x1001u] = 1001u;
    provider_ptr->hwnd_to_pid[0x1999u] = 1001u;
    provider_ptr->now_ms = 5000u;

    auto backend = std::make_unique<ScannerMockComBackend>();
    auto* backend_ptr = backend.get();
    auto sender = std::make_unique<ScannerMockPowerInputSender>();

    catia::CatiaPlatform platform(std::move(provider), std::move(backend), std::move(sender));

    // Process provider delegation helpers
    CHECK(platform.GetProcessCreationTime(1001u) == 100u);
    CHECK(platform.GetProcessCreationTime(9999u) == 0u);
    CHECK(platform.GetProcessCreationTime(0u) == 0u);
    CHECK(platform.ResolvePidFromHwnd(0x1999u) == 1001u);
    CHECK(platform.ResolvePidFromHwnd(0xDEADu) == 0u);
    CHECK(platform.ResolvePidFromHwnd(0u) == 0u);

    // Rejects when mode is not ComBifrost
    {
        const auto res = platform.InvokeWithBifrostApp(
            1001u,
            0x1001u,
            [](void*) { return catia::ComCallResult{true, "ok", 0u, ""}; }
        );
        CHECK_FALSE(res.ok);
        CHECK(backend_ptr->invoke_raw_calls == 0);
    }

    REQUIRE(platform.Configure(MakeBifrostConfig(2000u)));

    // Successful invocation receives fake_app_ptr and resolves PID from HWND
    {
        void* received = nullptr;
        const auto res = platform.InvokeWithBifrostApp(
            0u,
            0x1999u,
            [&](void* app_ptr) {
                received = app_ptr;
                return catia::ComCallResult{true, "scanned", 0u, ""};
            }
        );
        CHECK(res.ok);
        CHECK(res.value == "scanned");
        CHECK(received == backend_ptr->fake_app_ptr);
        CHECK(backend_ptr->invoke_raw_calls == 1);
        CHECK(backend_ptr->last_raw_pid == 1001u);
        CHECK(backend_ptr->last_raw_hwnd == 0x1999u);
    }

    // Failure triggers cooldown and blocks immediate retry
    backend_ptr->fail_raw = true;
    {
        const auto failed = platform.InvokeWithBifrostApp(
            1001u,
            0x1001u,
            [](void*) { return catia::ComCallResult{true, "", 0u, ""}; }
        );
        CHECK_FALSE(failed.ok);
        CHECK(failed.hresult == 0x80010108u);
        CHECK(backend_ptr->invoke_raw_calls == 2);
        CHECK(platform.GetStatus().cooldown_entries == 1u);
    }

    backend_ptr->fail_raw = false;
    {
        const auto cooled = platform.InvokeWithBifrostApp(
            1001u,
            0x1001u,
            [](void*) { return catia::ComCallResult{true, "should_not_run", 0u, ""}; }
        );
        CHECK_FALSE(cooled.ok);
        CHECK(cooled.error.find("cooldown") != std::string::npos);
        CHECK(backend_ptr->invoke_raw_calls == 2);
    }

    // PID reuse (creation_time changed) immediately resets cooldown and invalidates cached PID
    provider_ptr->instances[0].creation_time = 777u;
    CHECK(platform.GetProcessCreationTime(1001u) == 777u);
    {
        const auto recovered = platform.InvokeWithBifrostApp(
            1001u,
            0x1001u,
            [](void*) { return catia::ComCallResult{true, "reused_ok", 0u, ""}; }
        );
        CHECK(recovered.ok);
        CHECK(recovered.value == "reused_ok");
        CHECK(backend_ptr->invoke_raw_calls == 3);
        REQUIRE(backend_ptr->invalidated_pids.size() == 1u);
        CHECK(backend_ptr->invalidated_pids[0] == 1001u);
        CHECK(platform.GetStatus().cooldown_entries == 0u);
    }

    // Win32CatiaEdgeComPort::TriggerPartCommand maps fillet/chamfer cleanly through CatiaPlatform
    edge::Win32CatiaEdgeComPort port(platform);
    CHECK(port.TriggerPartCommand(0x1001u, "fillet"));
    CHECK(backend_ptr->start_cmd_bifrost_calls == 1);
    CHECK(backend_ptr->last_start_header == "FilletHeader");
    CHECK(port.TriggerPartCommand(0x1001u, "  CHAMFER "));
    CHECK(backend_ptr->start_cmd_bifrost_calls == 2);
    CHECK(backend_ptr->last_start_header == "ChamferHeader");
    CHECK_FALSE(port.TriggerPartCommand(0x1001u, "unknown_cmd"));
    CHECK(backend_ptr->start_cmd_bifrost_calls == 2);
}

TEST_CASE("edge_com_scanner: ExtractSafeArrayDoubles handles VT_R8, VT_VARIANT, and non-zero lLbound with zero lock leaks") {
    SUBCASE("VT_R8 0-based SAFEARRAY") {
        SAFEARRAY* sa = SafeArrayCreateVector(VT_R8, 0, 9);
        REQUIRE(sa != nullptr);
        double* data = nullptr;
        REQUIRE(SUCCEEDED(SafeArrayAccessData(sa, reinterpret_cast<void**>(&data))));
        for (int i = 0; i < 9; ++i) {
            data[i] = static_cast<double>(i) * 1.5;
        }
        REQUIRE(SUCCEEDED(SafeArrayUnaccessData(sa)));

        std::vector<double> out;
        CHECK(edge::ExtractSafeArrayDoubles(sa, out));
        REQUIRE(out.size() == static_cast<std::size_t>(9));
        for (int i = 0; i < 9; ++i) {
            CHECK(out[static_cast<std::size_t>(i)] == doctest::Approx(static_cast<double>(i) * 1.5));
        }
        // SafeArrayDestroy returns S_OK only when lock count is 0 (no dangling SafeArrayAccessData).
        CHECK(SafeArrayDestroy(sa) == S_OK);
    }

    SUBCASE("VT_VARIANT 0-based SAFEARRAY with mixed numeric types") {
        SAFEARRAY* sa = SafeArrayCreateVector(VT_VARIANT, 0, 4);
        REQUIRE(sa != nullptr);
        VARIANT* data = nullptr;
        REQUIRE(SUCCEEDED(SafeArrayAccessData(sa, reinterpret_cast<void**>(&data))));
        data[0].vt = VT_R8;
        data[0].dblVal = 12.25;
        data[1].vt = VT_I4;
        data[1].lVal = -7;
        data[2].vt = VT_R4;
        data[2].fltVal = 3.5f;
        data[3].vt = VT_BSTR;
        data[3].bstrVal = SysAllocString(L"42.5");
        REQUIRE(SUCCEEDED(SafeArrayUnaccessData(sa)));

        std::vector<double> out;
        CHECK(edge::ExtractSafeArrayDoubles(sa, out));
        REQUIRE(out.size() == static_cast<std::size_t>(4));
        CHECK(out[0] == doctest::Approx(12.25));
        CHECK(out[1] == doctest::Approx(-7.0));
        CHECK(out[2] == doctest::Approx(3.5));
        CHECK(out[3] == doctest::Approx(42.5));
        CHECK(SafeArrayDestroy(sa) == S_OK);
    }

    SUBCASE("Non-zero lower bound lLbound = 1") {
        SAFEARRAYBOUND bound{};
        bound.cElements = 3;
        bound.lLbound = 1;
        SAFEARRAY* sa = SafeArrayCreate(VT_R8, 1, &bound);
        REQUIRE(sa != nullptr);
        for (LONG idx = 1; idx <= 3; ++idx) {
            double val = static_cast<double>(idx) * 10.0;
            REQUIRE(SUCCEEDED(SafeArrayPutElement(sa, &idx, &val)));
        }

        std::vector<double> out;
        CHECK(edge::ExtractSafeArrayDoubles(sa, out));
        REQUIRE(out.size() == static_cast<std::size_t>(3));
        CHECK(out[0] == doctest::Approx(10.0));
        CHECK(out[1] == doctest::Approx(20.0));
        CHECK(out[2] == doctest::Approx(30.0));
        CHECK(SafeArrayDestroy(sa) == S_OK);
    }

    SUBCASE("Null SAFEARRAY returns false safely") {
        std::vector<double> out = {1.0, 2.0};
        CHECK_FALSE(edge::ExtractSafeArrayDoubles(nullptr, out));
        CHECK(out.empty());
    }
}
