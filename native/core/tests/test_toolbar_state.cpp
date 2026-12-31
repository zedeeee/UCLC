#include "doctest.h"

#include <cstddef>
#include <cstdint>
#include <span>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include "catia/toolbar_state.hpp"
#include "json_rpc.hpp"
#include "yyjson.h"

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

namespace {

uclc::rpc::YyjsonDocPtr ParseJson(std::string_view json) {
    return uclc::rpc::YyjsonDocPtr(
        yyjson_read(json.data(), json.size(), YYJSON_READ_NOFLAG));
}

uclc::rpc::JsonRpcDispatcher MakeDispatcher() {
    uclc::rpc::RuntimeInfo info;
    info.version = uclc::rpc::kCoreVersion;
    info.pid = 4242u;
    info.parent_pid = 1337u;
    return uclc::rpc::JsonRpcDispatcher(std::move(info));
}

std::vector<std::uint8_t> MakeSolidImage(
    std::uint32_t width,
    std::uint32_t height,
    std::uint8_t r,
    std::uint8_t g,
    std::uint8_t b) {
    std::vector<std::uint8_t> px(
        static_cast<std::size_t>(width) * static_cast<std::size_t>(height) * 4u, 0u);
    for (std::size_t i = 0u; i + 4u <= px.size(); i += 4u) {
        px[i + 0u] = b;
        px[i + 1u] = g;
        px[i + 2u] = r;
        px[i + 3u] = 255u;
    }
    return px;
}

void SetPixel(
    std::vector<std::uint8_t>& img,
    std::uint32_t width,
    std::uint32_t x,
    std::uint32_t y,
    std::uint8_t r,
    std::uint8_t g,
    std::uint8_t b) {
    const std::size_t off =
        (static_cast<std::size_t>(y) * static_cast<std::size_t>(width) +
         static_cast<std::size_t>(x)) * 4u;
    img[off + 0u] = b;
    img[off + 1u] = g;
    img[off + 2u] = r;
    img[off + 3u] = 255u;
}

uclc::catia::ButtonState MakeButton(
    std::uint64_t hwnd,
    std::uint32_t control_id,
    std::string label,
    bool active) {
    uclc::catia::ButtonState button;
    button.hwnd = hwnd;
    button.control_id = control_id;
    button.label = std::move(label);
    button.active = active;
    button.source = active ? "l1" : "none";
    return button;
}

LRESULT CALLBACK ToolbarTestWndProc(HWND hwnd, UINT msg, WPARAM wparam, LPARAM lparam) {
    return DefWindowProcW(hwnd, msg, wparam, lparam);
}

HWND CreateTestRootWindow() {
    WNDCLASSEXW wc = {};
    wc.cbSize = static_cast<UINT>(sizeof(WNDCLASSEXW));
    wc.lpfnWndProc = ToolbarTestWndProc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpszClassName = L"UclcToolbarStateTestRoot";
    if (RegisterClassExW(&wc) == 0 && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
        return nullptr;
    }
    return CreateWindowExW(
        0,
        wc.lpszClassName,
        L"root",
        WS_OVERLAPPEDWINDOW | WS_VISIBLE,
        -32000,
        -32000,
        400,
        200,
        nullptr,
        nullptr,
        wc.hInstance,
        nullptr);
}

} // namespace

TEST_CASE("toolbar_state: pixel classifier handles invalid and empty inputs safely") {
    using namespace uclc::catia;

    const PixelClassifyResult empty = ClassifyButtonPixelsBgra({}, 0u, 0u);
    CHECK_FALSE(empty.active);
    CHECK(empty.total_pixels == 0u);
    CHECK(empty.orange_pixels == 0u);
    CHECK(empty.orange_ratio == doctest::Approx(0.0));
    CHECK(empty.border_black_ratio == doctest::Approx(0.0));
    CHECK(empty.confidence == doctest::Approx(0.0));

    const std::vector<std::uint8_t> orange_one = MakeSolidImage(1u, 1u, 240u, 150u, 60u);

    const PixelClassifyResult zero_width = ClassifyButtonPixelsBgra(orange_one, 0u, 1u);
    CHECK_FALSE(zero_width.active);
    CHECK(zero_width.total_pixels == 0u);

    const PixelClassifyResult zero_height = ClassifyButtonPixelsBgra(orange_one, 1u, 0u);
    CHECK_FALSE(zero_height.active);
    CHECK(zero_height.total_pixels == 0u);

    const PixelClassifyResult null_data =
        ClassifyButtonPixelsBgra(std::span<const std::uint8_t>{}, 4u, 4u);
    CHECK_FALSE(null_data.active);
    CHECK(null_data.total_pixels == 0u);

    const std::vector<std::uint8_t> truncated(10u, 0u);
    const PixelClassifyResult truncated_result =
        ClassifyButtonPixelsBgra(truncated, 4u, 4u);
    CHECK_FALSE(truncated_result.active);
    CHECK(truncated_result.total_pixels == 0u);

    const PixelClassifyResult bad_stride =
        ClassifyButtonPixelsBgra(orange_one, 1u, 1u, 3u);
    CHECK_FALSE(bad_stride.active);

    const PixelClassifyResult single = ClassifyButtonPixels(orange_one, 1u, 1u);
    CHECK(single.active);
    CHECK(single.total_pixels == 1u);
    CHECK(single.orange_pixels == 1u);
    CHECK(single.orange_ratio == doctest::Approx(1.0));
    CHECK(single.border_black_ratio == doctest::Approx(0.0));
    CHECK(single.confidence > 0.0);
}

TEST_CASE("toolbar_state: gray inactive button is not active") {
    const std::vector<std::uint8_t> gray = MakeSolidImage(16u, 16u, 128u, 128u, 128u);
    const auto res = uclc::catia::ClassifyButtonPixelsBgra(gray, 16u, 16u);
    CHECK_FALSE(res.active);
    CHECK(res.orange_pixels == 0u);
    CHECK(res.total_pixels == 256u);
    CHECK(res.orange_ratio == doctest::Approx(0.0));
    CHECK(res.border_black_ratio == doctest::Approx(0.0));
    CHECK(res.confidence == doctest::Approx(0.0));
}

TEST_CASE("toolbar_state: RGB-range pixels outside orange HSV window are rejected") {
    using namespace uclc::catia;

    // Passes RGB bounds but saturation is 0.325 (< 0.35).
    const std::vector<std::uint8_t> low_sat = MakeSolidImage(8u, 8u, 200u, 160u, 135u);
    const auto low_sat_res = ClassifyButtonPixelsBgra(low_sat, 8u, 8u);
    CHECK(low_sat_res.orange_pixels == 0u);
    CHECK_FALSE(low_sat_res.active);

    // Hue ~13.7 degrees, below the 14 degree lower bound.
    const std::vector<std::uint8_t> low_hue = MakeSolidImage(8u, 8u, 230u, 95u, 55u);
    const auto low_hue_res = ClassifyButtonPixelsBgra(low_hue, 8u, 8u);
    CHECK(low_hue_res.orange_pixels == 0u);
    CHECK_FALSE(low_hue_res.active);

    // Hue ~57.5 degrees, above the 50 degree upper bound.
    const std::vector<std::uint8_t> high_hue = MakeSolidImage(8u, 8u, 220u, 215u, 100u);
    const auto high_hue_res = ClassifyButtonPixelsBgra(high_hue, 8u, 8u);
    CHECK(high_hue_res.orange_pixels == 0u);
    CHECK_FALSE(high_hue_res.active);
}

TEST_CASE("toolbar_state: CATIA orange glow with dark icon interior is active") {
    using namespace uclc::catia;

    std::vector<std::uint8_t> img = MakeSolidImage(24u, 24u, 240u, 150u, 60u);
    for (std::uint32_t y = 7u; y <= 16u; ++y) {
        for (std::uint32_t x = 7u; x <= 16u; ++x) {
            SetPixel(img, 24u, x, y, 0u, 0u, 0u);
        }
    }
    const auto res = ClassifyButtonPixelsBgra(img, 24u, 24u);
    CHECK(res.active);
    CHECK(res.total_pixels == 576u);
    CHECK(res.orange_pixels == 476u);
    CHECK(res.orange_ratio >= 0.08);
    CHECK(res.border_black_ratio < 0.02);
    CHECK(res.border_black_ratio == doctest::Approx(0.0));
    CHECK(res.confidence >= 0.5);
    CHECK(res.confidence <= 1.0);
}

TEST_CASE("toolbar_state: outer black border blocks marginal orange false positives") {
    using namespace uclc::catia;

    // 10x10 button with a black frame and 10% orange interior.
    std::vector<std::uint8_t> img = MakeSolidImage(10u, 10u, 128u, 128u, 128u);
    for (std::uint32_t i = 0u; i < 10u; ++i) {
        SetPixel(img, 10u, i, 0u, 0u, 0u, 0u);
        SetPixel(img, 10u, i, 9u, 0u, 0u, 0u);
        SetPixel(img, 10u, 0u, i, 0u, 0u, 0u);
        SetPixel(img, 10u, 9u, i, 0u, 0u, 0u);
    }
    for (std::uint32_t y = 1u; y <= 2u; ++y) {
        for (std::uint32_t x = 1u; x <= 5u; ++x) {
            SetPixel(img, 10u, x, y, 240u, 150u, 60u);
        }
    }
    const auto blocked = ClassifyButtonPixelsBgra(img, 10u, 10u);
    CHECK(blocked.orange_pixels == 10u);
    CHECK(blocked.orange_ratio >= 0.08);
    CHECK(blocked.border_black_ratio >= 0.02);
    CHECK_FALSE(blocked.active);

    // 24x24 orange button: 1 black border pixel is below the 2% guard, 2 blocks it.
    constexpr std::uint32_t kBorderPixels24 = 4u * 24u - 4u;
    std::vector<std::uint8_t> one_black = MakeSolidImage(24u, 24u, 240u, 150u, 60u);
    SetPixel(one_black, 24u, 0u, 0u, 0u, 0u, 0u);
    const auto one_res = ClassifyButtonPixelsBgra(one_black, 24u, 24u);
    CHECK(one_res.border_black_ratio ==
          doctest::Approx(1.0 / static_cast<double>(kBorderPixels24)));
    CHECK(one_res.border_black_ratio < 0.02);
    CHECK(one_res.active);

    std::vector<std::uint8_t> two_black = MakeSolidImage(24u, 24u, 240u, 150u, 60u);
    SetPixel(two_black, 24u, 0u, 0u, 0u, 0u, 0u);
    SetPixel(two_black, 24u, 23u, 0u, 0u, 0u, 0u);
    const auto two_res = ClassifyButtonPixelsBgra(two_black, 24u, 24u);
    CHECK(two_res.border_black_ratio ==
          doctest::Approx(2.0 / static_cast<double>(kBorderPixels24)));
    CHECK(two_res.border_black_ratio >= 0.02);
    CHECK(two_res.orange_ratio >= 0.08);
    CHECK_FALSE(two_res.active);
}

TEST_CASE("toolbar_state: pixel classifier honors custom thresholds and padded stride") {
    using namespace uclc::catia;

    std::vector<std::uint8_t> img = MakeSolidImage(10u, 10u, 128u, 128u, 128u);
    for (std::uint32_t x = 0u; x < 10u; ++x) {
        SetPixel(img, 10u, x, 0u, 240u, 150u, 60u);
        SetPixel(img, 10u, x, 1u, 240u, 150u, 60u);
    }

    PixelClassifyOptions default_opts;
    const auto default_res = ClassifyButtonPixelsBgra(img, 10u, 10u, 0u, default_opts);
    CHECK(default_res.orange_ratio == doctest::Approx(0.2));
    CHECK(default_res.active);

    PixelClassifyOptions strict_opts;
    strict_opts.orange_ratio_threshold = 0.5;
    const auto strict_res = ClassifyButtonPixelsBgra(img, 10u, 10u, 0u, strict_opts);
    CHECK_FALSE(strict_res.active);

    PixelClassifyOptions relaxed_opts;
    relaxed_opts.orange_ratio_threshold = 0.19;
    relaxed_opts.black_frame_max_ratio = 0.5;
    const auto relaxed_res = ClassifyButtonPixelsBgra(img, 10u, 10u, 0u, relaxed_opts);
    CHECK(relaxed_res.active);

    constexpr std::uint32_t kWidth = 4u;
    constexpr std::uint32_t kHeight = 4u;
    constexpr std::uint32_t kStride = 20u;
    std::vector<std::uint8_t> padded(static_cast<std::size_t>(kStride) * kHeight, 0u);
    for (std::uint32_t y = 0u; y < kHeight; ++y) {
        for (std::uint32_t x = 0u; x < kWidth; ++x) {
            const std::size_t off =
                static_cast<std::size_t>(y) * kStride + static_cast<std::size_t>(x) * 4u;
            padded[off + 0u] = 60u;
            padded[off + 1u] = 150u;
            padded[off + 2u] = 240u;
            padded[off + 3u] = 255u;
        }
    }
    const auto padded_res = ClassifyButtonPixelsBgra(padded, kWidth, kHeight, kStride);
    CHECK(padded_res.active);
    CHECK(padded_res.total_pixels == 16u);
    CHECK(padded_res.orange_pixels == 16u);
    CHECK(padded_res.orange_ratio == doctest::Approx(1.0));
}

TEST_CASE("toolbar_state: DiffToolbarSnapshots reports activation, deactivation, and label changes") {
    using namespace uclc::catia;

    SUBCASE("activation") {
        ToolbarSnapshot before;
        before.buttons.push_back(MakeButton(100u, 1u, "Pad", false));
        ToolbarSnapshot after;
        after.buttons.push_back(MakeButton(100u, 1u, "Pad", true));

        const ToolbarDiff diff = DiffToolbarSnapshots(before, after);
        REQUIRE(diff.activated.size() == 1u);
        CHECK(diff.activated[0].hwnd == 100u);
        CHECK(diff.activated[0].control_id == 1u);
        CHECK(diff.activated[0].active);
        CHECK(diff.deactivated.empty());
        REQUIRE(diff.changed.size() == 1u);
        CHECK(diff.changed[0].active);
    }

    SUBCASE("deactivation") {
        ToolbarSnapshot before;
        before.buttons.push_back(MakeButton(100u, 1u, "Pad", true));
        ToolbarSnapshot after;
        after.buttons.push_back(MakeButton(100u, 1u, "Pad", false));

        const ToolbarDiff diff = DiffToolbarSnapshots(before, after);
        CHECK(diff.activated.empty());
        REQUIRE(diff.deactivated.size() == 1u);
        CHECK(diff.deactivated[0].hwnd == 100u);
        CHECK_FALSE(diff.deactivated[0].active);
        REQUIRE(diff.changed.size() == 1u);
        CHECK_FALSE(diff.changed[0].active);
    }

    SUBCASE("unchanged") {
        ToolbarSnapshot before;
        before.buttons.push_back(MakeButton(100u, 1u, "Pad", true));
        before.buttons.push_back(MakeButton(101u, 2u, "Pocket", false));
        ToolbarSnapshot after = before;

        const ToolbarDiff diff = DiffToolbarSnapshots(before, after);
        CHECK(diff.activated.empty());
        CHECK(diff.deactivated.empty());
        CHECK(diff.changed.empty());
    }

    SUBCASE("newly added active button") {
        ToolbarSnapshot before;
        before.buttons.push_back(MakeButton(100u, 1u, "Pad", false));
        ToolbarSnapshot after;
        after.buttons.push_back(MakeButton(100u, 1u, "Pad", false));
        after.buttons.push_back(MakeButton(200u, 2u, "Pocket", true));

        const ToolbarDiff diff = DiffToolbarSnapshots(before, after);
        REQUIRE(diff.activated.size() == 1u);
        CHECK(diff.activated[0].hwnd == 200u);
        CHECK(diff.activated[0].label == "Pocket");
        CHECK(diff.deactivated.empty());
        CHECK(diff.changed.empty());
    }

    SUBCASE("removed active button") {
        ToolbarSnapshot before;
        before.buttons.push_back(MakeButton(100u, 1u, "Pad", true));
        before.buttons.push_back(MakeButton(101u, 2u, "Pocket", false));
        ToolbarSnapshot after;
        after.buttons.push_back(MakeButton(101u, 2u, "Pocket", false));

        const ToolbarDiff diff = DiffToolbarSnapshots(before, after);
        CHECK(diff.activated.empty());
        REQUIRE(diff.deactivated.size() == 1u);
        CHECK(diff.deactivated[0].hwnd == 100u);
        CHECK(diff.deactivated[0].active);
        CHECK(diff.changed.empty());
    }

    SUBCASE("label change") {
        ToolbarSnapshot before;
        before.buttons.push_back(MakeButton(100u, 1u, "Pad", true));
        ToolbarSnapshot after;
        after.buttons.push_back(MakeButton(100u, 1u, "Pocket", true));

        const ToolbarDiff diff = DiffToolbarSnapshots(before, after);
        CHECK(diff.activated.empty());
        CHECK(diff.deactivated.empty());
        REQUIRE(diff.changed.size() == 1u);
        CHECK(diff.changed[0].label == "Pocket");
        CHECK(diff.changed[0].active);
    }

    SUBCASE("fallback key matches rect and label when hwnd is zero") {
        ButtonState before_button;
        before_button.hwnd = 0u;
        before_button.control_id = 7u;
        before_button.rect.left = 10;
        before_button.rect.top = 20;
        before_button.label = "Pad";
        before_button.active = false;

        ButtonState after_button = before_button;
        after_button.control_id = 99u;
        after_button.active = true;

        ToolbarSnapshot before;
        before.buttons.push_back(before_button);
        ToolbarSnapshot after;
        after.buttons.push_back(after_button);

        const ToolbarDiff diff = DiffToolbarSnapshots(before, after);
        REQUIRE(diff.activated.size() == 1u);
        CHECK(diff.activated[0].control_id == 99u);
        CHECK(diff.deactivated.empty());
        REQUIRE(diff.changed.size() == 1u);
    }
}

TEST_CASE("toolbar_state: RecordAndDiff caches per root and ClearCache resets") {
    using namespace uclc::catia;

    ToolbarStateDetector detector;

    ToolbarSnapshot first;
    first.root_hwnd = 0x1000u;
    first.buttons.push_back(MakeButton(0x2000u, 1u, "Pad", false));

    const ToolbarDiff initial = detector.RecordAndDiff(first);
    CHECK(initial.activated.empty());
    CHECK(initial.deactivated.empty());
    CHECK(initial.changed.empty());

    ToolbarSnapshot second = first;
    second.buttons[0].active = true;
    const ToolbarDiff toggled = detector.RecordAndDiff(second);
    REQUIRE(toggled.activated.size() == 1u);
    CHECK(toggled.activated[0].active);
    CHECK(toggled.deactivated.empty());
    CHECK(toggled.changed.size() == 1u);

    const ToolbarDiff unchanged = detector.RecordAndDiff(second);
    CHECK(unchanged.activated.empty());
    CHECK(unchanged.deactivated.empty());
    CHECK(unchanged.changed.empty());

    ToolbarSnapshot other;
    other.root_hwnd = 0x3000u;
    other.buttons.push_back(MakeButton(0x4000u, 5u, "Pocket", true));
    const ToolbarDiff other_initial = detector.RecordAndDiff(other);
    CHECK(other_initial.activated.empty());

    detector.ClearCache(0x1000u);
    const ToolbarDiff after_clear_one = detector.RecordAndDiff(second);
    CHECK(after_clear_one.activated.empty());
    CHECK(after_clear_one.deactivated.empty());
    const ToolbarDiff other_again = detector.RecordAndDiff(other);
    CHECK(other_again.activated.empty());
    CHECK(other_again.deactivated.empty());

    ToolbarSnapshot third = second;
    third.buttons[0].active = false;
    detector.ClearCache();
    const ToolbarDiff after_clear_all = detector.RecordAndDiff(third);
    CHECK(after_clear_all.activated.empty());
    CHECK(after_clear_all.deactivated.empty());

    ToolbarSnapshot fourth = third;
    fourth.buttons[0].active = true;
    const ToolbarDiff after_reclear = detector.RecordAndDiff(fourth);
    REQUIRE(after_reclear.activated.size() == 1u);
}

TEST_CASE("toolbar_state: probes handle invalid handles safely") {
    using namespace uclc::catia;

    ToolbarStateDetector detector;

    const ToolbarSnapshot empty = detector.ProbeWindow(0u);
    CHECK(empty.root_hwnd == 0u);
    CHECK(empty.pid == 0u);
    CHECK(empty.buttons.empty());

    const ToolbarSnapshot invalid = detector.ProbeWindow(0x7FFFFFF0ULL, true, 16u);
    CHECK(invalid.root_hwnd == 0x7FFFFFF0ULL);
    CHECK(invalid.pid == 0u);
    CHECK(invalid.buttons.empty());

    const ButtonState l1_zero = detector.ProbeControlL1(0u);
    CHECK(l1_zero.hwnd == 0u);
    CHECK_FALSE(l1_zero.active);
    CHECK_FALSE(l1_zero.l1_pressed);
    CHECK(l1_zero.source == "none");

    const ButtonState l1_invalid = detector.ProbeControlL1(0x7FFFFFF0ULL, 50u);
    CHECK_FALSE(l1_invalid.active);
    CHECK(l1_invalid.source == "none");

    std::string name = "stale";
    bool checked = true;
    CHECK_FALSE(detector.ProbeControlL2Msaa(0u, name, checked));
    CHECK(name.empty());
    CHECK_FALSE(checked);

    std::vector<std::uint8_t> bgra(4u, 1u);
    std::uint32_t width = 99u;
    std::uint32_t height = 99u;
    CHECK_FALSE(detector.CaptureControlBgra(0u, bgra, width, height));
    CHECK(bgra.empty());
    CHECK(width == 0u);
    CHECK(height == 0u);
}

TEST_CASE("toolbar_state: ProbeWindow enumerates visible button children") {
    using namespace uclc::catia;

    HWND root = CreateTestRootWindow();
    if (root == nullptr) {
        MESSAGE("Skipping window enumeration test: could not create root window");
        return;
    }

    const HMENU id1 = reinterpret_cast<HMENU>(static_cast<std::uintptr_t>(101u));
    const HMENU id2 = reinterpret_cast<HMENU>(static_cast<std::uintptr_t>(102u));
    HWND button1 = CreateWindowExW(
        0,
        L"BUTTON",
        L"Pad",
        WS_CHILD | WS_VISIBLE | BS_OWNERDRAW,
        10,
        10,
        24,
        24,
        root,
        id1,
        nullptr,
        nullptr);
    HWND button2 = CreateWindowExW(
        0,
        L"BUTTON",
        L"Pocket",
        WS_CHILD | WS_VISIBLE | BS_PUSHBUTTON,
        40,
        10,
        24,
        24,
        root,
        id2,
        nullptr,
        nullptr);
    if (button1 == nullptr || button2 == nullptr) {
        if (button1 != nullptr) {
            DestroyWindow(button1);
        }
        if (button2 != nullptr) {
            DestroyWindow(button2);
        }
        DestroyWindow(root);
        MESSAGE("Skipping window enumeration test: could not create child buttons");
        return;
    }

    const std::uint64_t root_hwnd =
        static_cast<std::uint64_t>(reinterpret_cast<std::uintptr_t>(root));
    const std::uint64_t button1_hwnd =
        static_cast<std::uint64_t>(reinterpret_cast<std::uintptr_t>(button1));
    const std::uint32_t expected_pid = static_cast<std::uint32_t>(GetCurrentProcessId());

    ToolbarStateDetector detector;
    const ToolbarSnapshot snapshot = detector.ProbeWindow(root_hwnd, false, 10u);
    const ToolbarSnapshot capped = detector.ProbeWindow(root_hwnd, false, 1u);
    const ButtonState l1 = detector.ProbeControlL1(button1_hwnd, 50u);

    auto dispatcher = MakeDispatcher();
    RegisterToolbarRpcMethods(dispatcher, detector);
    const std::string probe_req =
        std::string(R"({"jsonrpc":"2.0","method":"toolbar.probe_window","id":1,"params":{"hwnd":)") +
        std::to_string(root_hwnd) +
        R"(,"include_l2_pixels":false,"max_controls":2,"diff_with_last":true}})";
    const auto probe_res = dispatcher.Dispatch(probe_req);

    DestroyWindow(button1);
    DestroyWindow(button2);
    DestroyWindow(root);

    CHECK(snapshot.root_hwnd == root_hwnd);
    CHECK(snapshot.pid == expected_pid);
    CHECK(snapshot.timestamp_ms > 0u);
    REQUIRE(snapshot.buttons.size() == 2u);
    CHECK(capped.buttons.size() == 1u);

    bool found_pad = false;
    bool found_pocket = false;
    for (const auto& button : snapshot.buttons) {
        if (button.control_id == 101u) {
            found_pad = true;
            CHECK(button.hwnd == button1_hwnd);
            CHECK(button.class_name == "Button");
            CHECK(button.label == "Pad");
            CHECK(button.is_owner_draw);
        } else if (button.control_id == 102u) {
            found_pocket = true;
            CHECK(button.class_name == "Button");
            CHECK(button.label == "Pocket");
            CHECK_FALSE(button.is_owner_draw);
        }
    }
    CHECK(found_pad);
    CHECK(found_pocket);

    CHECK(l1.hwnd == button1_hwnd);
    CHECK(l1.control_id == 101u);
    CHECK(l1.class_name == "Button");
    CHECK(l1.label == "Pad");
    CHECK(l1.is_owner_draw);
    CHECK_FALSE(l1.active);

    REQUIRE(probe_res.response_json.has_value());
    const auto probe_doc = ParseJson(*probe_res.response_json);
    REQUIRE(probe_doc != nullptr);
    yyjson_val* probe_root = yyjson_doc_get_root(probe_doc.get());
    CHECK(yyjson_obj_get(probe_root, "error") == nullptr);
    yyjson_val* probe_result = yyjson_obj_get(probe_root, "result");
    REQUIRE(yyjson_is_obj(probe_result));
    CHECK(yyjson_is_true(yyjson_obj_get(probe_result, "ok")));
    CHECK(yyjson_get_uint(yyjson_obj_get(probe_result, "root_hwnd")) == root_hwnd);
    CHECK(yyjson_get_uint(yyjson_obj_get(probe_result, "pid")) == expected_pid);
    yyjson_val* probe_buttons = yyjson_obj_get(probe_result, "buttons");
    REQUIRE(yyjson_is_arr(probe_buttons));
    CHECK(yyjson_arr_size(probe_buttons) == 2u);
    yyjson_val* probe_diff = yyjson_obj_get(probe_result, "diff");
    REQUIRE(yyjson_is_obj(probe_diff));
    yyjson_val* probe_activated = yyjson_obj_get(probe_diff, "activated");
    REQUIRE(yyjson_is_arr(probe_activated));
    CHECK(yyjson_arr_size(probe_activated) == 0u);
}

TEST_CASE("toolbar_state: JSON-RPC toolbar.diff is stateless and returns diffs") {
    auto dispatcher = MakeDispatcher();
    uclc::catia::ToolbarStateDetector detector;
    uclc::catia::RegisterToolbarRpcMethods(dispatcher, detector);

    const auto res = dispatcher.Dispatch(
        R"({"jsonrpc":"2.0","method":"toolbar.diff","id":1,"params":{"before":{"buttons":[{"hwnd":10,"control_id":1,"label":"Pad","active":false},{"hwnd":11,"control_id":2,"label":"Pocket","active":true}]},"after":{"buttons":[{"hwnd":10,"control_id":1,"label":"Pad","active":true},{"hwnd":11,"control_id":2,"label":"Pocket","active":false}]}}})");
    REQUIRE(res.response_json.has_value());
    const auto doc = ParseJson(*res.response_json);
    REQUIRE(doc != nullptr);
    yyjson_val* root = yyjson_doc_get_root(doc.get());
    CHECK(yyjson_obj_get(root, "error") == nullptr);
    yyjson_val* result = yyjson_obj_get(root, "result");
    REQUIRE(yyjson_is_obj(result));
    CHECK(yyjson_is_true(yyjson_obj_get(result, "ok")));

    yyjson_val* activated = yyjson_obj_get(result, "activated");
    yyjson_val* deactivated = yyjson_obj_get(result, "deactivated");
    yyjson_val* changed = yyjson_obj_get(result, "changed");
    REQUIRE(yyjson_is_arr(activated));
    REQUIRE(yyjson_is_arr(deactivated));
    REQUIRE(yyjson_is_arr(changed));
    REQUIRE(yyjson_arr_size(activated) == 1u);
    REQUIRE(yyjson_arr_size(deactivated) == 1u);
    REQUIRE(yyjson_arr_size(changed) == 2u);

    yyjson_val* first_activated = yyjson_arr_get(activated, 0);
    REQUIRE(yyjson_is_obj(first_activated));
    CHECK(yyjson_get_uint(yyjson_obj_get(first_activated, "hwnd")) == 10u);
    CHECK(yyjson_get_uint(yyjson_obj_get(first_activated, "control_id")) == 1u);
    CHECK(yyjson_is_true(yyjson_obj_get(first_activated, "active")));

    yyjson_val* first_deactivated = yyjson_arr_get(deactivated, 0);
    REQUIRE(yyjson_is_obj(first_deactivated));
    CHECK(yyjson_get_uint(yyjson_obj_get(first_deactivated, "hwnd")) == 11u);

    yyjson_val* diff_obj = yyjson_obj_get(result, "diff");
    REQUIRE(yyjson_is_obj(diff_obj));
    yyjson_val* nested_activated = yyjson_obj_get(diff_obj, "activated");
    REQUIRE(yyjson_is_arr(nested_activated));
    CHECK(yyjson_arr_size(nested_activated) == 1u);
    yyjson_val* nested_deactivated = yyjson_obj_get(diff_obj, "deactivated");
    REQUIRE(yyjson_is_arr(nested_deactivated));
    CHECK(yyjson_arr_size(nested_deactivated) == 1u);
}

TEST_CASE("toolbar_state: JSON-RPC toolbar endpoints reject invalid params with -32602") {
    auto dispatcher = MakeDispatcher();
    uclc::catia::ToolbarStateDetector detector;
    uclc::catia::RegisterToolbarRpcMethods(dispatcher, detector);

    auto error_code = [&dispatcher](std::string_view request) -> std::int64_t {
        const auto res = dispatcher.Dispatch(request);
        if (!res.response_json.has_value()) {
            return 0;
        }
        const auto doc = ParseJson(*res.response_json);
        if (doc == nullptr) {
            return 0;
        }
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        yyjson_val* err = yyjson_obj_get(root, "error");
        if (err == nullptr) {
            return 0;
        }
        return yyjson_get_int(yyjson_obj_get(err, "code"));
    };

    CHECK(error_code(R"({"jsonrpc":"2.0","method":"toolbar.probe_window","id":1})") ==
          uclc::rpc::kInvalidParams);
    CHECK(error_code(R"({"jsonrpc":"2.0","method":"toolbar.probe_window","id":2,"params":{}})") ==
          uclc::rpc::kInvalidParams);
    CHECK(error_code(R"({"jsonrpc":"2.0","method":"toolbar.probe_window","id":3,"params":{"hwnd":0}})") ==
          uclc::rpc::kInvalidParams);
    CHECK(error_code(R"({"jsonrpc":"2.0","method":"toolbar.probe_window","id":4,"params":{"hwnd":999999999}})") ==
          uclc::rpc::kInvalidParams);
    CHECK(error_code(R"({"jsonrpc":"2.0","method":"toolbar.probe_window","id":5,"params":{"hwnd":"not-a-number"}})") ==
          uclc::rpc::kInvalidParams);
    CHECK(error_code(R"({"jsonrpc":"2.0","method":"toolbar.probe_window","id":6,"params":"nope"})") ==
          uclc::rpc::kInvalidParams);
    CHECK(error_code(R"({"jsonrpc":"2.0","method":"toolbar.diff","id":7})") ==
          uclc::rpc::kInvalidParams);
    CHECK(error_code(R"({"jsonrpc":"2.0","method":"toolbar.diff","id":8,"params":{"before":{}}})") ==
          uclc::rpc::kInvalidParams);
    CHECK(error_code(R"({"jsonrpc":"2.0","method":"toolbar.diff","id":9,"params":{"before":{"buttons":[]},"after":{"buttons":[123]}}})") ==
          uclc::rpc::kInvalidParams);
    CHECK(error_code(R"({"jsonrpc":"2.0","method":"toolbar.clear_cache","id":10,"params":{"hwnd":"bad"}})") ==
          uclc::rpc::kInvalidParams);
    CHECK(error_code(R"({"jsonrpc":"2.0","method":"toolbar.clear_cache","id":11,"params":[1,2]})") ==
          uclc::rpc::kInvalidParams);
    CHECK(error_code(R"({"jsonrpc":"2.0","method":"toolbar.classify_pixels","id":12,"params":{"width":1,"height":1,"pixels":[256,0,0,255]}})") ==
          uclc::rpc::kInvalidParams);
    CHECK(error_code(R"({"jsonrpc":"2.0","method":"toolbar.classify_pixels","id":13,"params":{"width":1,"height":1}})") ==
          uclc::rpc::kInvalidParams);
}

TEST_CASE("toolbar_state: JSON-RPC clear_cache and classify_pixels succeed") {
    auto dispatcher = MakeDispatcher();
    uclc::catia::ToolbarStateDetector detector;
    uclc::catia::RegisterToolbarRpcMethods(dispatcher, detector);

    const auto clear_res =
        dispatcher.Dispatch(R"({"jsonrpc":"2.0","method":"toolbar.clear_cache","id":1})");
    REQUIRE(clear_res.response_json.has_value());
    {
        const auto doc = ParseJson(*clear_res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        CHECK(yyjson_obj_get(root, "error") == nullptr);
        yyjson_val* result = yyjson_obj_get(root, "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_is_true(yyjson_obj_get(result, "ok")));
    }

    const auto clear_hwnd_res = dispatcher.Dispatch(
        R"({"jsonrpc":"2.0","method":"toolbar.clear_cache","id":2,"params":{"hwnd":12345}})");
    REQUIRE(clear_hwnd_res.response_json.has_value());
    {
        const auto doc = ParseJson(*clear_hwnd_res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        CHECK(yyjson_obj_get(root, "error") == nullptr);
        yyjson_val* result = yyjson_obj_get(root, "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_is_true(yyjson_obj_get(result, "ok")));
    }

    std::string pixel_list;
    for (std::size_t i = 0u; i < 16u; ++i) {
        if (i > 0u) {
            pixel_list.push_back(',');
        }
        pixel_list += "60,150,240,255";
    }
    const std::string classify_req =
        std::string(R"({"jsonrpc":"2.0","method":"toolbar.classify_pixels","id":3,"params":{"width":4,"height":4,"pixels":[)") +
        pixel_list + "]}}";
    const auto classify_res = dispatcher.Dispatch(classify_req);
    REQUIRE(classify_res.response_json.has_value());
    const auto classify_doc = ParseJson(*classify_res.response_json);
    REQUIRE(classify_doc != nullptr);
    yyjson_val* classify_root = yyjson_doc_get_root(classify_doc.get());
    CHECK(yyjson_obj_get(classify_root, "error") == nullptr);
    yyjson_val* classify_result = yyjson_obj_get(classify_root, "result");
    REQUIRE(yyjson_is_obj(classify_result));
    CHECK(yyjson_is_true(yyjson_obj_get(classify_result, "ok")));
    CHECK(yyjson_is_true(yyjson_obj_get(classify_result, "active")));
    CHECK(yyjson_get_real(yyjson_obj_get(classify_result, "orange_ratio")) ==
          doctest::Approx(1.0));
    CHECK(yyjson_get_real(yyjson_obj_get(classify_result, "border_black_ratio")) ==
          doctest::Approx(0.0));
    CHECK(yyjson_get_uint(yyjson_obj_get(classify_result, "orange_pixels")) == 16u);
    CHECK(yyjson_get_uint(yyjson_obj_get(classify_result, "total_pixels")) == 16u);
    CHECK(yyjson_get_real(yyjson_obj_get(classify_result, "confidence")) > 0.0);
}
