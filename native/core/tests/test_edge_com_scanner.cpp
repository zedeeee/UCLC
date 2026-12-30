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

// ============================================================================
// Offline mock IDispatch graph for Win32CatiaEdgeComPort
// ============================================================================

namespace {

static int g_mock_disp_alive = 0;

enum MockDispId : DISPID {
    kIdActiveDocument = 1,
    kIdGetWorkbenchId,
    kIdHSOSynchronized,
    kIdRefreshDisplay,
    kIdName,
    kIdSelection,
    kIdPart,
    kIdGetWorkbench,
    kIdBodies,
    kIdFindObjectByName,
    kIdCreateReferenceFromBRepName,
    kIdShapes,
    kIdTypeName,
    kIdType,
    kIdParent,
    kIdInBooleanOperation,
    kIdCount,
    kIdCount2,
    kIdItem,
    kIdItem2,
    kIdClear,
    kIdAdd,
    kIdSearch,
    kIdSelectedElement,
    kIdValue,
    kIdReference,
    kIdDisplayName,
    kIdGetMeasurable,
    kIdGeometryName,
    kIdLength,
    kIdGetPointsOnCurve,
    kIdGetPlane,
    kIdGetAxis,
    kIdGetPointsOnAxis,
    kIdMockDispIdCount
};

const wchar_t* const kMockDispNames[] = {
    L"ActiveDocument",
    L"GetWorkbenchId",
    L"HSOSynchronized",
    L"RefreshDisplay",
    L"Name",
    L"Selection",
    L"Part",
    L"GetWorkbench",
    L"Bodies",
    L"FindObjectByName",
    L"CreateReferenceFromBRepName",
    L"Shapes",
    L"TypeName",
    L"Type",
    L"Parent",
    L"InBooleanOperation",
    L"Count",
    L"Count2",
    L"Item",
    L"Item2",
    L"Clear",
    L"Add",
    L"Search",
    L"SelectedElement",
    L"Value",
    L"Reference",
    L"DisplayName",
    L"GetMeasurable",
    L"GeometryName",
    L"Length",
    L"GetPointsOnCurve",
    L"GetPlane",
    L"GetAxis",
    L"GetPointsOnAxis"
};

std::wstring MockUtf8ToWide(const std::string& s) {
    if (s.empty()) return {};
    const int n = MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, nullptr, 0);
    if (n <= 1) return {};
    std::wstring w(static_cast<std::size_t>(n), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, &w[0], n);
    w.resize(static_cast<std::size_t>(n - 1));
    return w;
}

std::string MockWideToUtf8(const wchar_t* s) {
    if (!s) return {};
    const int n = WideCharToMultiByte(CP_UTF8, 0, s, -1, nullptr, 0, nullptr, nullptr);
    if (n <= 1) return {};
    std::string out(static_cast<std::size_t>(n), '\0');
    WideCharToMultiByte(CP_UTF8, 0, s, -1, &out[0], n, nullptr, nullptr);
    out.resize(static_cast<std::size_t>(n - 1));
    return out;
}

std::string MockArgString(const VARIANT& v) {
    if (v.vt == VT_BSTR && v.bstrVal) return MockWideToUtf8(v.bstrVal);
    if (v.vt == (VT_BYREF | VT_BSTR) && v.pbstrVal && *v.pbstrVal) {
        return MockWideToUtf8(*v.pbstrVal);
    }
    return {};
}

IDispatch* MockArgDisp(const VARIANT& v) {
    return v.vt == VT_DISPATCH ? v.pdispVal : nullptr;
}

void MockSetBool(VARIANT* out, bool value) {
    if (out) {
        out->vt = VT_BOOL;
        out->boolVal = value ? VARIANT_TRUE : VARIANT_FALSE;
    }
}

void MockSetI4(VARIANT* out, LONG value) {
    if (out) {
        out->vt = VT_I4;
        out->lVal = value;
    }
}

void MockSetR8(VARIANT* out, double value) {
    if (out) {
        out->vt = VT_R8;
        out->dblVal = value;
    }
}

void MockSetBstr(VARIANT* out, const std::string& value) {
    if (out) {
        out->vt = VT_BSTR;
        out->bstrVal = SysAllocString(MockUtf8ToWide(value).c_str());
    }
}

void MockSetDisp(VARIANT* out, IDispatch* ptr) {
    if (out) {
        out->vt = VT_DISPATCH;
        out->pdispVal = ptr;
        if (ptr) ptr->AddRef();
    }
}

bool MockIsPropPut(WORD flags) {
    return (flags & (DISPATCH_PROPERTYPUT | DISPATCH_PROPERTYPUTREF)) != 0u;
}

HRESULT MockFillDoubleArray(DISPPARAMS* params, const std::vector<double>& values) {
    if (!params || params->cArgs < 1) return E_INVALIDARG;
    const VARIANT& arg = params->rgvarg[0];
    if (arg.vt != (VT_BYREF | VT_ARRAY | VT_VARIANT) || !arg.pparray || !*arg.pparray) {
        return E_INVALIDARG;
    }
    SAFEARRAY* sa = *arg.pparray;
    LONG lo = 0;
    LONG hi = -1;
    if (FAILED(SafeArrayGetLBound(sa, 1, &lo)) || FAILED(SafeArrayGetUBound(sa, 1, &hi))) {
        return E_FAIL;
    }
    VARIANT* data = nullptr;
    if (FAILED(SafeArrayAccessData(sa, reinterpret_cast<void**>(&data)))) return E_FAIL;
    const LONG capacity = hi - lo + 1;
    LONG count = static_cast<LONG>(values.size());
    if (count > capacity) count = capacity;
    for (LONG i = 0; i < count; ++i) {
        data[i].vt = VT_R8;
        data[i].dblVal = values[static_cast<std::size_t>(i)];
    }
    SafeArrayUnaccessData(sa);
    return S_OK;
}

class MockDispBase : public IDispatch {
public:
    MockDispBase() { ++g_mock_disp_alive; }
    virtual ~MockDispBase() { --g_mock_disp_alive; }

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_POINTER;
        if (IsEqualIID(riid, IID_IUnknown) || IsEqualIID(riid, IID_IDispatch)) {
            *ppv = static_cast<IDispatch*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }

    ULONG STDMETHODCALLTYPE AddRef() override { return ++ref_count_; }

    ULONG STDMETHODCALLTYPE Release() override {
        const ULONG r = --ref_count_;
        if (r == 0u) delete this;
        return r;
    }

    HRESULT STDMETHODCALLTYPE GetTypeInfoCount(UINT* pctinfo) override {
        if (pctinfo) *pctinfo = 0u;
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE GetTypeInfo(UINT, LCID, ITypeInfo**) override { return E_NOTIMPL; }

    HRESULT STDMETHODCALLTYPE GetIDsOfNames(
        REFIID, LPOLESTR* rgszNames, UINT cNames, LCID, DISPID* rgDispId
    ) override {
        if (!rgszNames || !rgDispId || cNames == 0u) return E_INVALIDARG;
        constexpr int kNameCount = static_cast<int>(kIdMockDispIdCount) - 1;
        for (UINT i = 0u; i < cNames; ++i) {
            int idx = 0;
            for (; idx < kNameCount; ++idx) {
                if (_wcsicmp(rgszNames[i], kMockDispNames[idx]) == 0) break;
            }
            if (idx == kNameCount) return DISP_E_UNKNOWNNAME;
            rgDispId[i] = idx + 1;
        }
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE Invoke(
        DISPID dispIdMember, REFIID, LCID, WORD wFlags,
        DISPPARAMS* pDispParams, VARIANT* pVarResult, EXCEPINFO*, UINT*
    ) override {
        if (pVarResult) VariantInit(pVarResult);
        return InvokeMember(dispIdMember, wFlags, pDispParams, pVarResult);
    }

protected:
    virtual HRESULT InvokeMember(
        DISPID dispid, WORD flags, DISPPARAMS* params, VARIANT* result
    ) = 0;

private:
    ULONG ref_count_ = 1u;
};

template <typename T>
class MockPtr {
public:
    MockPtr() noexcept = default;

    static MockPtr Adopt(T* p) noexcept {
        MockPtr r;
        r.p_ = p;
        return r;
    }

    explicit MockPtr(T* p) noexcept : p_(p) { if (p_) p_->AddRef(); }
    MockPtr(const MockPtr& other) noexcept : p_(other.p_) { if (p_) p_->AddRef(); }
    MockPtr(MockPtr&& other) noexcept : p_(other.p_) { other.p_ = nullptr; }
    ~MockPtr() { if (p_) p_->Release(); }

    MockPtr& operator=(const MockPtr& other) noexcept {
        if (this != &other) {
            MockPtr tmp(other);
            Swap(tmp);
        }
        return *this;
    }

    MockPtr& operator=(MockPtr&& other) noexcept {
        if (this != &other) {
            MockPtr tmp(std::move(other));
            Swap(tmp);
        }
        return *this;
    }

    void Swap(MockPtr& other) noexcept {
        T* const tmp = p_;
        p_ = other.p_;
        other.p_ = tmp;
    }

    void Reset() noexcept {
        MockPtr tmp;
        Swap(tmp);
    }

    T* Get() const noexcept { return p_; }
    T* operator->() const noexcept { return p_; }

private:
    T* p_ = nullptr;
};

template <typename T, typename... Args>
MockPtr<T> MakeMock(Args&&... args) {
    return MockPtr<T>::Adopt(new T(std::forward<Args>(args)...));
}

class MockPropDisp : public MockDispBase {
public:
    std::string name;
    std::string type_name;
    std::string type_value;
    std::string display_name;
    MockPtr<MockDispBase> parent;
    bool in_boolean_operation = false;

protected:
    HRESULT InvokeMember(DISPID dispid, WORD, DISPPARAMS*, VARIANT* result) override {
        switch (dispid) {
            case kIdName: MockSetBstr(result, name); return S_OK;
            case kIdDisplayName: MockSetBstr(result, display_name.empty() ? name : display_name); return S_OK;
            case kIdTypeName: MockSetBstr(result, type_name); return S_OK;
            case kIdType: MockSetBstr(result, type_value.empty() ? type_name : type_value); return S_OK;
            case kIdParent: MockSetDisp(result, parent.Get()); return S_OK;
            case kIdInBooleanOperation: MockSetBool(result, in_boolean_operation); return S_OK;
            default: return DISP_E_UNKNOWNNAME;
        }
    }
};

class MockMeasurable final : public MockDispBase {
public:
    std::string geometry_name;
    double length = 0.0;
    std::vector<double> curve_points;
    std::vector<double> plane;
    std::vector<double> axis;
    std::vector<double> points_on_axis;

protected:
    HRESULT InvokeMember(DISPID dispid, WORD, DISPPARAMS* params, VARIANT* result) override {
        switch (dispid) {
            case kIdGeometryName: MockSetBstr(result, geometry_name); return S_OK;
            case kIdLength: MockSetR8(result, length); return S_OK;
            case kIdGetPointsOnCurve: return MockFillDoubleArray(params, curve_points);
            case kIdGetPlane: return MockFillDoubleArray(params, plane);
            case kIdGetAxis: return MockFillDoubleArray(params, axis);
            case kIdGetPointsOnAxis: return MockFillDoubleArray(params, points_on_axis);
            default: return DISP_E_UNKNOWNNAME;
        }
    }
};

class MockSpaWorkbench final : public MockDispBase {
public:
    std::map<std::string, MockPtr<MockMeasurable>> measurables;

protected:
    HRESULT InvokeMember(DISPID dispid, WORD, DISPPARAMS* params, VARIANT* result) override {
        if (dispid == kIdGetMeasurable && params && params->cArgs >= 1) {
            if (auto* prop = dynamic_cast<MockPropDisp*>(MockArgDisp(params->rgvarg[0]))) {
                const std::string key = prop->display_name.empty() ? prop->name : prop->display_name;
                const auto it = measurables.find(key);
                if (it != measurables.end()) MockSetDisp(result, it->second.Get());
            }
            return S_OK;
        }
        return DISP_E_UNKNOWNNAME;
    }
};

class MockSelectedElement final : public MockDispBase {
public:
    std::string type_str;
    std::string name;
    std::string display_name;
    MockPtr<MockDispBase> ref;

protected:
    HRESULT InvokeMember(DISPID dispid, WORD, DISPPARAMS*, VARIANT* result) override {
        switch (dispid) {
            case kIdType: MockSetBstr(result, type_str); return S_OK;
            case kIdTypeName: MockSetBstr(result, type_str); return S_OK;
            case kIdName: MockSetBstr(result, name); return S_OK;
            case kIdDisplayName: MockSetBstr(result, display_name); return S_OK;
            case kIdSelectedElement: MockSetDisp(result, this); return S_OK;
            case kIdValue:
            case kIdReference: MockSetDisp(result, ref.Get()); return S_OK;
            default: return DISP_E_UNKNOWNNAME;
        }
    }
};

class MockBodies final : public MockPropDisp {
public:
    std::vector<MockPtr<MockDispBase>> items;

protected:
    HRESULT InvokeMember(DISPID dispid, WORD flags, DISPPARAMS* params, VARIANT* result) override {
        if (dispid == kIdCount) {
            MockSetI4(result, static_cast<LONG>(items.size()));
            return S_OK;
        }
        if (dispid == kIdItem && params && params->cArgs >= 1) {
            const VARIANT& arg = params->rgvarg[0];
            if (arg.vt == VT_I4) {
                const LONG idx = arg.lVal - 1;
                if (idx >= 0 && idx < static_cast<LONG>(items.size())) {
                    MockSetDisp(result, items[static_cast<std::size_t>(idx)].Get());
                }
            } else {
                const std::string wanted = MockArgString(arg);
                for (const auto& item : items) {
                    if (auto* prop = dynamic_cast<MockPropDisp*>(item.Get())) {
                        if (prop->name == wanted) {
                            MockSetDisp(result, item.Get());
                            break;
                        }
                    }
                }
            }
            return S_OK;
        }
        return MockPropDisp::InvokeMember(dispid, flags, params, result);
    }
};

class MockSelection final : public MockPropDisp {
public:
    std::vector<MockPtr<MockDispBase>> items;
    std::vector<MockPtr<MockDispBase>> search_results;
    std::vector<std::string> recorded_queries;
    bool replace_on_search = true;
    std::function<void(MockSelection*, const std::string&)> on_search;

    void AddObject(IDispatch* obj) {
        if (!obj) return;
        if (auto* elem = dynamic_cast<MockSelectedElement*>(obj)) {
            items.push_back(MockPtr<MockDispBase>(elem));
        } else if (auto* prop = dynamic_cast<MockPropDisp*>(obj)) {
            auto wrapper = MakeMock<MockSelectedElement>();
            wrapper->type_str = prop->type_name;
            wrapper->name = prop->name;
            wrapper->display_name = prop->display_name;
            wrapper->ref = MockPtr<MockDispBase>(prop);
            items.push_back(MockPtr<MockDispBase>(wrapper.Get()));
        }
    }

protected:
    HRESULT InvokeMember(DISPID dispid, WORD flags, DISPPARAMS* params, VARIANT* result) override {
        switch (dispid) {
            case kIdCount:
            case kIdCount2:
                MockSetI4(result, static_cast<LONG>(items.size()));
                return S_OK;
            case kIdItem:
            case kIdItem2:
                if (params && params->cArgs >= 1 && params->rgvarg[0].vt == VT_I4) {
                    const LONG idx = params->rgvarg[0].lVal - 1;
                    if (idx >= 0 && idx < static_cast<LONG>(items.size())) {
                        MockSetDisp(result, items[static_cast<std::size_t>(idx)].Get());
                    }
                }
                return S_OK;
            case kIdClear:
                items.clear();
                return S_OK;
            case kIdAdd:
                if (params && params->cArgs >= 1) AddObject(MockArgDisp(params->rgvarg[0]));
                return S_OK;
            case kIdSearch:
                if (params && params->cArgs >= 1) {
                    const std::string query = MockArgString(params->rgvarg[0]);
                    recorded_queries.push_back(query);
                    if (on_search) on_search(this, query);
                    if (replace_on_search) items = search_results;
                }
                return S_OK;
            default:
                return MockPropDisp::InvokeMember(dispid, flags, params, result);
        }
    }
};

class MockPart final : public MockPropDisp {
public:
    MockPtr<MockBodies> bodies;
    std::map<std::string, MockPtr<MockDispBase>> find_by_name;
    std::map<std::string, MockPtr<MockDispBase>> brep_to_ref;
    MockPtr<MockDispBase> last_brep_ctx;

protected:
    HRESULT InvokeMember(DISPID dispid, WORD flags, DISPPARAMS* params, VARIANT* result) override {
        if (dispid == kIdBodies || dispid == kIdShapes) {
            MockSetDisp(result, bodies.Get());
            return S_OK;
        }
        if (dispid == kIdFindObjectByName && params && params->cArgs >= 1) {
            const auto it = find_by_name.find(MockArgString(params->rgvarg[0]));
            if (it != find_by_name.end()) MockSetDisp(result, it->second.Get());
            return S_OK;
        }
        if (dispid == kIdCreateReferenceFromBRepName && params && params->cArgs >= 2) {
            const std::string brep = MockArgString(params->rgvarg[1]);
            last_brep_ctx = MockPtr<MockDispBase>(
                dynamic_cast<MockDispBase*>(MockArgDisp(params->rgvarg[0]))
            );
            if (brep.find("Pad.1;1") != std::string::npos) {
                const auto it = brep_to_ref.find("Pad.1;1");
                if (it != brep_to_ref.end()) MockSetDisp(result, it->second.Get());
            }
            return S_OK;
        }
        return MockPropDisp::InvokeMember(dispid, flags, params, result);
    }
};

class MockDocument final : public MockPropDisp {
public:
    MockPtr<MockSelection> selection;
    MockPtr<MockPart> part;
    MockPtr<MockSpaWorkbench> spa;

protected:
    HRESULT InvokeMember(DISPID dispid, WORD flags, DISPPARAMS* params, VARIANT* result) override {
        if (dispid == kIdSelection) {
            MockSetDisp(result, selection.Get());
            return S_OK;
        }
        if (dispid == kIdPart) {
            MockSetDisp(result, part.Get());
            return S_OK;
        }
        if (dispid == kIdGetWorkbench) {
            if (params && params->cArgs >= 1 && MockArgString(params->rgvarg[0]) == "SPAWorkbench") {
                MockSetDisp(result, spa.Get());
            }
            return S_OK;
        }
        return MockPropDisp::InvokeMember(dispid, flags, params, result);
    }
};

class MockApplication final : public MockDispBase {
public:
    MockPtr<MockDocument> doc;
    bool hso_synchronized = true;
    bool refresh_display = true;

protected:
    HRESULT InvokeMember(DISPID dispid, WORD flags, DISPPARAMS* params, VARIANT* result) override {
        if (dispid == kIdActiveDocument) {
            MockSetDisp(result, doc.Get());
            return S_OK;
        }
        if (dispid == kIdGetWorkbenchId) {
            MockSetBstr(result, "PartDesign");
            return S_OK;
        }
        if (dispid == kIdHSOSynchronized || dispid == kIdRefreshDisplay) {
            bool& slot = (dispid == kIdHSOSynchronized) ? hso_synchronized : refresh_display;
            if (MockIsPropPut(flags) && params && params->cArgs >= 1) {
                slot = params->rgvarg[0].boolVal != VARIANT_FALSE;
            } else {
                MockSetBool(result, slot);
            }
            return S_OK;
        }
        return DISP_E_UNKNOWNNAME;
    }
};

} // namespace

TEST_CASE("edge_com_scanner: Win32CatiaEdgeComPort::ReadSelectionSnapshot resolves solid body, reuses prev_snap, guards HybridBody collision, and rejects non-solid edges") {
    const std::string kEdgeDn =
        "Selection_REdge:(Edge:(Face:(Brp:(Pad.1;1);None:();Cf11:());"
        "None:(Limits1:();Limits2:());Cf11:());Pad.1_ResultOUT;Z0;G3563)";
    CHECK(g_mock_disp_alive == 0);
    {
        auto provider = std::make_unique<ScannerMockProcessProvider>();
        provider->instances.push_back(MakeTestInstance(1001u, 100u, 0x1001u));
        provider->hwnd_to_pid[0x1001u] = 1001u;
        auto backend = std::make_unique<ScannerMockComBackend>();
        auto* backend_ptr = backend.get();
        catia::CatiaPlatform platform(
            std::move(provider),
            std::move(backend),
            std::make_unique<ScannerMockPowerInputSender>()
        );
        REQUIRE(platform.Configure(MakeBifrostConfig()));
        edge::Win32CatiaEdgeComPort port(platform);

        auto app = MakeMock<MockApplication>();
        auto doc = MakeMock<MockDocument>();
        auto part = MakeMock<MockPart>();
        auto sel = MakeMock<MockSelection>();
        auto bodies = MakeMock<MockBodies>();
        auto spa = MakeMock<MockSpaWorkbench>();
        auto body = MakeMock<MockPropDisp>();
        auto body2 = MakeMock<MockPropDisp>();
        auto hybrid = MakeMock<MockPropDisp>();
        auto pad = MakeMock<MockPropDisp>();
        auto edge_ref = MakeMock<MockPropDisp>();
        auto elem = MakeMock<MockSelectedElement>();
        auto measurable = MakeMock<MockMeasurable>();

        backend_ptr->fake_app_ptr = app.Get();
        app->doc = MockPtr<MockDocument>(doc.Get());
        doc->name = "Part1";
        doc->selection = MockPtr<MockSelection>(sel.Get());
        doc->part = MockPtr<MockPart>(part.Get());
        doc->spa = MockPtr<MockSpaWorkbench>(spa.Get());
        part->bodies = MockPtr<MockBodies>(bodies.Get());
        bodies->items.push_back(MockPtr<MockDispBase>(body.Get()));

        body->name = "PartBody";
        body->type_name = "Body";
        body->in_boolean_operation = false;
        body2->name = "Body.2";
        body2->type_name = "Body";
        body2->in_boolean_operation = false;
        hybrid->name = "PartBody";
        hybrid->type_name = "HybridBody";
        pad->name = "Pad.1";
        pad->type_name = "Pad";
        pad->parent = MockPtr<MockDispBase>(body.Get());
        part->find_by_name["Pad.1"] = MockPtr<MockDispBase>(pad.Get());

        edge_ref->name = "Pad.1_ResultOUT";
        edge_ref->display_name = kEdgeDn;
        edge_ref->type_name = "RectilinearTriDimFeatEdge";
        edge_ref->parent = MockPtr<MockDispBase>(pad.Get());
        elem->type_str = "RectilinearTriDimFeatEdge";
        elem->name = edge_ref->name;
        elem->display_name = kEdgeDn;
        elem->ref = MockPtr<MockDispBase>(edge_ref.Get());
        sel->items.push_back(MockPtr<MockDispBase>(elem.Get()));

        measurable->geometry_name = "Line";
        measurable->length = 10.0;
        measurable->curve_points = {0.0, 0.0, 0.0, 5.0, 0.0, 0.0, 10.0, 0.0, 0.0};
        spa->measurables[kEdgeDn] = MockPtr<MockMeasurable>(measurable.Get());

        const edge::SelectionSnapshot snap = port.ReadSelectionSnapshot(0x1001u, false, nullptr);
        REQUIRE(snap.ok);
        CHECK(snap.is_single_edge);
        REQUIRE(snap.seed.has_value());
        CHECK(snap.seed->body_key == "PartBody");
        CHECK(snap.seed->len == doctest::Approx(10.0));
        CHECK_FALSE(snap.raw_dn_sig.empty());

        const edge::SelectionSnapshot snap2 = port.ReadSelectionSnapshot(0x1001u, false, &snap);
        CHECK(snap2.ok);
        CHECK(snap2.reused);

        part->find_by_name.clear();
        bodies->items.push_back(MockPtr<MockDispBase>(body2.Get()));
        edge_ref->parent = MockPtr<MockDispBase>(hybrid.Get());
        const edge::SelectionSnapshot snap_hb = port.ReadSelectionSnapshot(0x1001u, false, nullptr);
        CHECK(snap_hb.ok);
        REQUIRE(snap_hb.seed.has_value());
        CHECK(snap_hb.seed->body_key.empty());

        elem->type_str = "MonoDimFeatEdge";
        edge_ref->type_name = "MonoDimFeatEdge";
        const edge::SelectionSnapshot snap_wire = port.ReadSelectionSnapshot(0x1001u, false, nullptr);
        CHECK_FALSE(snap_wire.ok);
        CHECK(snap_wire.reason == "NON_SOLID_EDGE");
    }
    CHECK(g_mock_disp_alive == 0);
}

TEST_CASE("edge_com_scanner: Win32CatiaEdgeComPort::ScanBodyEdges enforces strict ,sel queries, filters non-solid/border edges, and restores state") {
    CHECK(g_mock_disp_alive == 0);
    {
        auto provider = std::make_unique<ScannerMockProcessProvider>();
        provider->instances.push_back(MakeTestInstance(1001u, 100u, 0x1001u));
        provider->hwnd_to_pid[0x1001u] = 1001u;
        auto backend = std::make_unique<ScannerMockComBackend>();
        auto* backend_ptr = backend.get();
        catia::CatiaPlatform platform(
            std::move(provider),
            std::move(backend),
            std::make_unique<ScannerMockPowerInputSender>()
        );
        REQUIRE(platform.Configure(MakeBifrostConfig()));
        edge::Win32CatiaEdgeComPort port(platform);

        auto app = MakeMock<MockApplication>();
        auto doc = MakeMock<MockDocument>();
        auto part = MakeMock<MockPart>();
        auto sel = MakeMock<MockSelection>();
        auto bodies = MakeMock<MockBodies>();
        auto spa = MakeMock<MockSpaWorkbench>();
        auto body = MakeMock<MockPropDisp>();
        auto pad = MakeMock<MockPropDisp>();

        backend_ptr->fake_app_ptr = app.Get();
        app->hso_synchronized = true;
        app->refresh_display = true;
        app->doc = MockPtr<MockDocument>(doc.Get());
        doc->name = "Part1";
        doc->selection = MockPtr<MockSelection>(sel.Get());
        doc->part = MockPtr<MockPart>(part.Get());
        doc->spa = MockPtr<MockSpaWorkbench>(spa.Get());
        part->bodies = MockPtr<MockBodies>(bodies.Get());
        bodies->items.push_back(MockPtr<MockDispBase>(body.Get()));
        body->name = "PartBody";
        body->type_name = "Body";
        body->in_boolean_operation = false;
        pad->name = "Pad.1";
        pad->type_name = "Pad";
        pad->parent = MockPtr<MockDispBase>(body.Get());

        auto make_edge = [&](const std::string& dn, const std::string& type, double len) {
            auto ref = MakeMock<MockPropDisp>();
            ref->name = dn;
            ref->display_name = dn;
            ref->type_name = type;
            ref->type_value = type;
            ref->parent = MockPtr<MockDispBase>(pad.Get());
            auto m = MakeMock<MockMeasurable>();
            m->geometry_name = "Line";
            m->length = len;
            m->curve_points = {0.0, 0.0, 0.0, len * 0.5, 0.0, 0.0, len, 0.0, 0.0};
            spa->measurables[dn] = MockPtr<MockMeasurable>(m.Get());
            auto elem = MakeMock<MockSelectedElement>();
            elem->type_str = type;
            elem->name = dn;
            elem->display_name = dn;
            elem->ref = MockPtr<MockDispBase>(ref.Get());
            return elem;
        };

        auto backup = make_edge(
            "Selection_REdge:(Edge:(Face:(Brp:(Pad.1;0);None:();Cf11:());None:());Pad.1_ResultOUT;Z0;G3563)",
            "RectilinearTriDimFeatEdge",
            10.0
        );
        sel->items.push_back(MockPtr<MockDispBase>(backup.Get()));
        sel->search_results = {
            MockPtr<MockDispBase>(make_edge(
                "Selection_REdge:(Edge:(Face:(Brp:(Pad.1;1);None:();Cf11:());None:());Pad.1_ResultOUT;Z0;G3563)",
                "RectilinearTriDimFeatEdge",
                10.0
            ).Get()),
            MockPtr<MockDispBase>(make_edge(
                "Selection_REdge:(Edge:(Face:(Brp:(Pad.1;2);None:();Cf11:());None:());Pad.1_ResultOUT;Z0;G3563)",
                "RectilinearTriDimFeatEdge",
                8.0
            ).Get()),
            MockPtr<MockDispBase>(make_edge(
                "Selection_REdge:(Edge:(Face:(Brp:(Pad.1;3);None:();Cf11:());None:());Pad.1_ResultOUT;Z0;G3563)",
                "MonoDimFeatEdge",
                5.0
            ).Get()),
            MockPtr<MockDispBase>(make_edge(
                "Selection_BorderREdge:(Edge:(Face:(Brp:(Pad.1;4);None:();Cf11:());None:());Pad.1_ResultOUT;Z0;G3563)",
                "TriDimFeatEdge",
                5.0
            ).Get()),
            MockPtr<MockDispBase>(make_edge(
                "Selection_WireREdge:(Edge:(Face:(Brp:(Pad.1;5);None:();Cf11:());None:());Pad.1_ResultOUT;Z0;G3563)",
                "TriDimFeatEdge",
                5.0
            ).Get()),
            MockPtr<MockDispBase>(make_edge(
                "Selection_REdge:(Edge:(Face:(Brp:(Pad.2;6);None:();Cf11:());None:());Pad.2_ResultOUT;Z0;G3563)",
                "RectilinearTriDimFeatEdge",
                6.0
            ).Get()),
        };

        edge::EdgeRecord seed;
        seed.body_key = "PartBody";
        seed.result_tag = "Pad.1_ResultOUT";
        seed.display_name = backup->display_name;

        edge::ScanOptions opts;
        opts.scan_mode = "body";
        opts.max_edges = 2500;
        opts.max_ms = 3500.0;
        opts.scoped_edge_queries = {
            "Topology.Edge,in,sel",
            "Topology.Edge,all,sel",
            "Topology.Edge,in"
        };

        const edge::PortScanOutput out = port.ScanBodyEdges(0x1001u, seed, opts);
        REQUIRE_FALSE(sel->recorded_queries.empty());
        for (const auto& q : sel->recorded_queries) {
            CHECK(q.find(",in") == std::string::npos);
            CHECK(q.find(",all") == std::string::npos);
            REQUIRE(q.size() >= 4u);
            CHECK(q.compare(q.size() - 4u, 4u, ",sel") == 0);
        }
        CHECK(out.scan.ok);
        CHECK(out.scan.edges.size() == 2u);
        CHECK(app->hso_synchronized);
        CHECK(app->refresh_display);
        REQUIRE(sel->items.size() == 1u);
        {
            auto* restored = dynamic_cast<MockSelectedElement*>(sel->items[0].Get());
            REQUIRE(restored != nullptr);
            CHECK(restored->display_name == backup->display_name);
        }

        sel->recorded_queries.clear();
        sel->search_results.clear();
        const edge::PortScanOutput out_fail = port.ScanBodyEdges(0x1001u, seed, opts);
        CHECK_FALSE(out_fail.scan.ok);
        CHECK(out_fail.scan.reason == "BODY_SEARCH_FAILED");
        CHECK(app->hso_synchronized);
        CHECK(app->refresh_display);
        REQUIRE(sel->items.size() == 1u);
        {
            auto* restored = dynamic_cast<MockSelectedElement*>(sel->items[0].Get());
            REQUIRE(restored != nullptr);
            CHECK(restored->display_name == backup->display_name);
        }
    }
    CHECK(g_mock_disp_alive == 0);
}

TEST_CASE("edge_com_scanner: Win32CatiaEdgeComPort::EnsureFaceGeoms resolves Step 1 BRep direct and Step 2 ,sel fallback") {
    const std::string kEdgeDn =
        "Selection_REdge:(Edge:(Face:(Brp:(Pad.1;1);None:();Cf11:());"
        "Face:(Brp:(Pad.1;2);None:();Cf11:());None:(Limits1:();Limits2:());Cf11:());"
        "Pad.1_ResultOUT;Z0;G3563)";
    CHECK(g_mock_disp_alive == 0);
    {
        auto provider = std::make_unique<ScannerMockProcessProvider>();
        provider->instances.push_back(MakeTestInstance(1001u, 100u, 0x1001u));
        provider->hwnd_to_pid[0x1001u] = 1001u;
        auto backend = std::make_unique<ScannerMockComBackend>();
        auto* backend_ptr = backend.get();
        catia::CatiaPlatform platform(
            std::move(provider),
            std::move(backend),
            std::make_unique<ScannerMockPowerInputSender>()
        );
        REQUIRE(platform.Configure(MakeBifrostConfig()));
        edge::Win32CatiaEdgeComPort port(platform);

        auto app = MakeMock<MockApplication>();
        auto doc = MakeMock<MockDocument>();
        auto part = MakeMock<MockPart>();
        auto sel = MakeMock<MockSelection>();
        auto bodies = MakeMock<MockBodies>();
        auto spa = MakeMock<MockSpaWorkbench>();
        auto body = MakeMock<MockPropDisp>();
        auto ref1 = MakeMock<MockPropDisp>();
        auto ref2 = MakeMock<MockPropDisp>();
        auto m1 = MakeMock<MockMeasurable>();
        auto m2 = MakeMock<MockMeasurable>();
        auto edge_ref = MakeMock<MockPropDisp>();
        auto backup = MakeMock<MockSelectedElement>();
        auto face_elem = MakeMock<MockSelectedElement>();

        backend_ptr->fake_app_ptr = app.Get();
        app->hso_synchronized = true;
        app->refresh_display = true;
        app->doc = MockPtr<MockDocument>(doc.Get());
        doc->name = "Part1";
        doc->selection = MockPtr<MockSelection>(sel.Get());
        doc->part = MockPtr<MockPart>(part.Get());
        doc->spa = MockPtr<MockSpaWorkbench>(spa.Get());
        part->bodies = MockPtr<MockBodies>(bodies.Get());
        bodies->items.push_back(MockPtr<MockDispBase>(body.Get()));
        body->name = "PartBody";
        body->type_name = "Body";
        body->in_boolean_operation = false;

        const std::string kFace1Key = "Brp:(Pad.1;1)";
        const std::string kFace2Key = "Brp:(Pad.1;2)";
        const std::string kFace2Dn =
            "Selection_RSur:(Face:(Brp:(Pad.1;2);None:();Cf11:());Pad.1_ResultOUT;Z0;G3563)";

        ref1->name = "Pad.1;1";
        ref1->display_name = "Pad.1;1";
        ref2->name = "Pad.1;2";
        ref2->display_name = kFace2Dn;
        part->brep_to_ref["Pad.1;1"] = MockPtr<MockDispBase>(ref1.Get());

        m1->geometry_name = "Plane";
        m1->plane = {1.0, 2.0, 3.0, 1.0, 0.0, 0.0, 0.0, 1.0, 0.0};
        spa->measurables["Pad.1;1"] = MockPtr<MockMeasurable>(m1.Get());
        m2->geometry_name = "Cylinder";
        m2->axis = {0.0, 0.0, 1.0};
        m2->points_on_axis = {10.0, 20.0, 0.0, 10.0, 20.0, 50.0};
        spa->measurables[kFace2Dn] = MockPtr<MockMeasurable>(m2.Get());

        edge_ref->name = "Pad.1_ResultOUT";
        edge_ref->display_name = kEdgeDn;
        edge_ref->type_name = "RectilinearTriDimFeatEdge";
        backup->type_str = "RectilinearTriDimFeatEdge";
        backup->name = edge_ref->name;
        backup->display_name = kEdgeDn;
        backup->ref = MockPtr<MockDispBase>(edge_ref.Get());
        sel->items.push_back(MockPtr<MockDispBase>(backup.Get()));

        face_elem->type_str = "TriDimFeatFace";
        face_elem->display_name = kFace2Dn;
        face_elem->ref = MockPtr<MockDispBase>(ref2.Get());
        sel->on_search = [&](MockSelection* s, const std::string&) {
            s->search_results.clear();
            s->search_results.push_back(MockPtr<MockDispBase>(face_elem.Get()));
        };

        edge::EdgeRecord target;
        target.body_key = "PartBody";
        target.result_tag = "Pad.1_ResultOUT";
        target.display_name = kEdgeDn;

        edge::FaceFetchOptions opts;
        opts.scoped_face_queries = {"Topology.Face,sel"};

        const edge::PortFaceOutput out1 = port.EnsureFaceGeoms(
            0x1001u, {target}, {kFace1Key}, opts
        );
        REQUIRE(out1.ok);
        REQUIRE(out1.resolved.count(kFace1Key) == 1u);
        CHECK(out1.resolved.at(kFace1Key).kind == "plane");
        CHECK(out1.resolved.at(kFace1Key).normal.z == doctest::Approx(1.0));
        CHECK(sel->recorded_queries.empty());

        const edge::PortFaceOutput out2 = port.EnsureFaceGeoms(
            0x1001u, {target}, {kFace1Key, kFace2Key}, opts
        );
        REQUIRE(out2.ok);
        REQUIRE_FALSE(sel->recorded_queries.empty());
        for (const auto& q : sel->recorded_queries) {
            CHECK(q.compare(q.size() - 4u, 4u, ",sel") == 0);
        }
        REQUIRE(out2.resolved.count(kFace1Key) == 1u);
        REQUIRE(out2.resolved.count(kFace2Key) == 1u);
        CHECK(out2.resolved.at(kFace1Key).kind == "plane");
        CHECK(out2.resolved.at(kFace1Key).normal.z == doctest::Approx(1.0));
        CHECK(out2.resolved.at(kFace2Key).kind == "cylinder");
        CHECK(out2.resolved.at(kFace2Key).axis.z == doctest::Approx(1.0));
        CHECK(out2.resolved.at(kFace2Key).origin.x == doctest::Approx(10.0));
        CHECK(out2.resolved.at(kFace2Key).origin.y == doctest::Approx(20.0));
        CHECK(out2.resolved.at(kFace2Key).origin.z == doctest::Approx(0.0));
        CHECK(app->hso_synchronized);
        CHECK(app->refresh_display);
        REQUIRE(sel->items.size() == 1u);
        {
            auto* restored = dynamic_cast<MockSelectedElement*>(sel->items[0].Get());
            REQUIRE(restored != nullptr);
            CHECK(restored->display_name == backup->display_name);
        }
    }
    CHECK(g_mock_disp_alive == 0);
}

TEST_CASE("edge_com_scanner: Win32CatiaEdgeComPort::ApplySelection handles replace, append, and NO_MATCHING_EDGES restore") {
    CHECK(g_mock_disp_alive == 0);
    {
        auto provider = std::make_unique<ScannerMockProcessProvider>();
        provider->instances.push_back(MakeTestInstance(1001u, 100u, 0x1001u));
        provider->hwnd_to_pid[0x1001u] = 1001u;
        auto backend = std::make_unique<ScannerMockComBackend>();
        auto* backend_ptr = backend.get();
        catia::CatiaPlatform platform(
            std::move(provider),
            std::move(backend),
            std::make_unique<ScannerMockPowerInputSender>()
        );
        REQUIRE(platform.Configure(MakeBifrostConfig()));
        edge::Win32CatiaEdgeComPort port(platform);

        auto app = MakeMock<MockApplication>();
        auto doc = MakeMock<MockDocument>();
        auto part = MakeMock<MockPart>();
        auto sel = MakeMock<MockSelection>();
        auto bodies = MakeMock<MockBodies>();
        auto spa = MakeMock<MockSpaWorkbench>();
        auto body = MakeMock<MockPropDisp>();
        auto pad = MakeMock<MockPropDisp>();

        backend_ptr->fake_app_ptr = app.Get();
        app->hso_synchronized = true;
        app->refresh_display = true;
        app->doc = MockPtr<MockDocument>(doc.Get());
        doc->name = "Part1";
        doc->selection = MockPtr<MockSelection>(sel.Get());
        doc->part = MockPtr<MockPart>(part.Get());
        doc->spa = MockPtr<MockSpaWorkbench>(spa.Get());
        part->bodies = MockPtr<MockBodies>(bodies.Get());
        bodies->items.push_back(MockPtr<MockDispBase>(body.Get()));
        body->name = "PartBody";
        body->type_name = "Body";
        body->in_boolean_operation = false;
        pad->name = "Pad.1";
        pad->type_name = "Pad";
        pad->parent = MockPtr<MockDispBase>(body.Get());

        auto make_edge = [&](const std::string& dn, double len) {
            auto ref = MakeMock<MockPropDisp>();
            ref->name = dn;
            ref->display_name = dn;
            ref->type_name = "RectilinearTriDimFeatEdge";
            ref->parent = MockPtr<MockDispBase>(pad.Get());
            auto m = MakeMock<MockMeasurable>();
            m->geometry_name = "Line";
            m->length = len;
            m->curve_points = {0.0, 0.0, 0.0, len * 0.5, 0.0, 0.0, len, 0.0, 0.0};
            spa->measurables[dn] = MockPtr<MockMeasurable>(m.Get());
            auto elem = MakeMock<MockSelectedElement>();
            elem->type_str = "RectilinearTriDimFeatEdge";
            elem->name = dn;
            elem->display_name = dn;
            elem->ref = MockPtr<MockDispBase>(ref.Get());
            return elem;
        };

        auto backup = make_edge("Selection_REdge:(Backup;Pad.1_ResultOUT)", 10.0);
        auto t1 = make_edge("Selection_REdge:(TargetA;Pad.1_ResultOUT)", 7.0);
        auto t2 = make_edge("Selection_REdge:(TargetB;Pad.1_ResultOUT)", 9.0);
        const std::vector<std::string> kQueries = {"Topology.Edge,sel"};

        sel->items.push_back(MockPtr<MockDispBase>(backup.Get()));
        std::vector<MockPtr<MockDispBase>> catalog = {
            MockPtr<MockDispBase>(backup.Get()),
            MockPtr<MockDispBase>(t1.Get()),
            MockPtr<MockDispBase>(t2.Get()),
        };
        sel->on_search = [&](MockSelection* s, const std::string&) {
            s->search_results = catalog;
        };

        const edge::ApplySelectionResult r1 = port.ApplySelection(
            0x1001u, "PartBody", {t1->display_name, t2->display_name}, false, kQueries
        );
        CHECK(r1.ok);
        CHECK(r1.applied_count == 2);
        REQUIRE(sel->items.size() == 2u);
        CHECK(app->hso_synchronized);
        CHECK(app->refresh_display);

        sel->items.clear();
        sel->items.push_back(MockPtr<MockDispBase>(backup.Get()));
        const edge::ApplySelectionResult r2 = port.ApplySelection(
            0x1001u, "PartBody", {t1->display_name}, true, kQueries
        );
        CHECK(r2.ok);
        CHECK(r2.applied_count == 1);
        REQUIRE(sel->items.size() == 2u);
        CHECK(app->hso_synchronized);
        CHECK(app->refresh_display);

        sel->items.clear();
        sel->items.push_back(MockPtr<MockDispBase>(backup.Get()));
        sel->on_search = [&](MockSelection* s, const std::string&) {
            s->search_results.clear();
            s->search_results.push_back(MockPtr<MockDispBase>(backup.Get()));
        };
        const edge::ApplySelectionResult r3 = port.ApplySelection(
            0x1001u, "PartBody", {"Selection_REdge:(Missing;NoResult)"}, false, kQueries
        );
        CHECK_FALSE(r3.ok);
        CHECK(r3.reason == "NO_MATCHING_EDGES");
        REQUIRE(sel->items.size() == 1u);
        {
            auto* restored = dynamic_cast<MockSelectedElement*>(sel->items[0].Get());
            REQUIRE(restored != nullptr);
            CHECK(restored->display_name == backup->display_name);
        }
        CHECK(app->hso_synchronized);
        CHECK(app->refresh_display);
    }
    CHECK(g_mock_disp_alive == 0);
}
