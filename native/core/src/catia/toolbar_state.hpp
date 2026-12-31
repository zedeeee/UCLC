#pragma once

#include <cstddef>
#include <cstdint>
#include <mutex>
#include <span>
#include <string>
#include <unordered_map>
#include <vector>

#include "json_rpc.hpp"

namespace uclc::catia {

struct RectI {
    std::int32_t left = 0;
    std::int32_t top = 0;
    std::int32_t right = 0;
    std::int32_t bottom = 0;
};

struct PixelClassifyOptions {
    double orange_ratio_threshold = 0.08;
    double black_frame_max_ratio = 0.02;
};

struct PixelClassifyResult {
    bool active = false;
    double orange_ratio = 0.0;
    double border_black_ratio = 0.0;
    double confidence = 0.0;
    std::uint32_t orange_pixels = 0;
    std::uint32_t total_pixels = 0;
};

// Classifies a 32-bit BGRA button bitmap as a CATIA V5 active (orange-highlighted)
// toolbar button. Pixel layout is bytes[0]=B, bytes[1]=G, bytes[2]=R, bytes[3]=A.
// The outer 1px border ring is inspected for pure/near-black framing artifacts.
PixelClassifyResult ClassifyButtonPixelsBgra(
    std::span<const std::uint8_t> bgra,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t stride_bytes = 0,
    const PixelClassifyOptions& opts = {}) noexcept;

inline PixelClassifyResult ClassifyButtonPixels(
    std::span<const std::uint8_t> bgra,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t stride_bytes = 0,
    const PixelClassifyOptions& opts = {}) noexcept {
    return ClassifyButtonPixelsBgra(bgra, width, height, stride_bytes, opts);
}

struct ButtonState {
    std::uint64_t hwnd = 0;
    std::uint32_t control_id = 0;
    std::string class_name;
    std::string label;
    RectI rect;
    bool is_owner_draw = false;
    bool l1_pressed = false;
    bool l2_msaa_checked = false;
    bool l2_pixel_active = false;
    bool active = false;
    double orange_ratio = 0.0;
    double confidence = 0.0;
    std::string source;
};

struct ToolbarSnapshot {
    std::uint64_t root_hwnd = 0;
    std::uint32_t pid = 0;
    std::uint64_t timestamp_ms = 0;
    std::vector<ButtonState> buttons;
};

struct ToolbarDiff {
    std::vector<ButtonState> activated;
    std::vector<ButtonState> deactivated;
    std::vector<ButtonState> changed;
};

ToolbarDiff DiffToolbarSnapshots(const ToolbarSnapshot& before, const ToolbarSnapshot& after);

class ToolbarStateDetector {
public:
    // L1: Win32 button state probe (BS_OWNERDRAW, BM_GETCHECK, BM_GETSTATE) using
    // bounded SendMessageTimeoutW calls so external CATIA windows never block us.
    ButtonState ProbeControlL1(std::uint64_t hwnd, std::uint32_t timeout_ms = 50) const;

    // L2 MSAA: AccessibleObjectFromWindow(OBJID_CLIENT, IID_IAccessible) probe for
    // accName and STATE_SYSTEM_CHECKED | STATE_SYSTEM_PRESSED.
    bool ProbeControlL2Msaa(std::uint64_t hwnd, std::string& out_name, bool& out_checked) const;

    // L2 pixel: bounded (128x128) GDI capture into top-down 32-bit BGRA.
    bool CaptureControlBgra(
        std::uint64_t hwnd,
        std::vector<std::uint8_t>& out_bgra,
        std::uint32_t& out_w,
        std::uint32_t& out_h) const;

    // Enumerates visible child button/toolbar controls under root_hwnd and fuses
    // L1 + L2 MSAA + optional L2 pixel classification into each ButtonState.
    ToolbarSnapshot ProbeWindow(
        std::uint64_t root_hwnd,
        bool include_l2_pixels = true,
        std::size_t max_controls = 512) const;

    // Stores current as the cached snapshot for current.root_hwnd and returns the
    // diff against the previous cached snapshot (empty diff if none existed).
    ToolbarDiff RecordAndDiff(const ToolbarSnapshot& current);

    // Clears the cached snapshot for root_hwnd, or all snapshots when root_hwnd == 0.
    void ClearCache(std::uint64_t root_hwnd = 0);

private:
    mutable std::mutex mutex_;
    std::unordered_map<std::uint64_t, ToolbarSnapshot> cache_;
};

// Registers toolbar.probe_window, toolbar.diff, toolbar.classify_pixels, and
// toolbar.clear_cache JSON-RPC 2.0 methods on dispatcher.
void RegisterToolbarRpcMethods(rpc::JsonRpcDispatcher& dispatcher, ToolbarStateDetector& detector);

} // namespace uclc::catia
