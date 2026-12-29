#include "toolbar_state.hpp"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <functional>
#include <limits>
#include <string>
#include <string_view>
#include <unordered_map>
#include <utility>
#include <vector>

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <objbase.h>
#include <oleauto.h>
#include <oleacc.h>

#ifndef PW_RENDERFULLCONTENT
#define PW_RENDERFULLCONTENT 0x00000002
#endif

namespace uclc::catia {

namespace {

constexpr std::size_t kMaxCaptureDim = 128u;

const IID kIidIAccessible = {
    0x618736e0UL,
    static_cast<unsigned short>(0x3c3d),
    static_cast<unsigned short>(0x11cf),
    {0x81, 0x0c, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}
};

std::uint64_t CurrentEpochMs() noexcept {
    const auto now = std::chrono::system_clock::now().time_since_epoch();
    const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(now).count();
    return ms > 0 ? static_cast<std::uint64_t>(ms) : 0u;
}

std::string WideToUtf8(std::wstring_view wide) {
    if (wide.empty()) {
        return {};
    }
    if (wide.size() > static_cast<std::size_t>(std::numeric_limits<int>::max())) {
        return {};
    }
    const int needed = WideCharToMultiByte(
        CP_UTF8,
        0,
        wide.data(),
        static_cast<int>(wide.size()),
        nullptr,
        0,
        nullptr,
        nullptr);
    if (needed <= 0) {
        return {};
    }
    std::string out(static_cast<std::size_t>(needed), '\0');
    const int written = WideCharToMultiByte(
        CP_UTF8,
        0,
        wide.data(),
        static_cast<int>(wide.size()),
        out.data(),
        needed,
        nullptr,
        nullptr);
    if (written != needed) {
        return {};
    }
    return out;
}

std::string BstrToUtf8(BSTR bstr) {
    if (bstr == nullptr) {
        return {};
    }
    const UINT len = SysStringLen(bstr);
    if (len == 0u) {
        return {};
    }
    return WideToUtf8(std::wstring_view(bstr, static_cast<std::size_t>(len)));
}

std::wstring ToLowerAsciiWide(std::wstring_view input) {
    std::wstring out;
    out.reserve(input.size());
    for (const wchar_t ch : input) {
        if (ch >= L'A' && ch <= L'Z') {
            out.push_back(static_cast<wchar_t>(ch - L'A' + L'a'));
        } else {
            out.push_back(ch);
        }
    }
    return out;
}

bool MatchesControlClass(const std::wstring& lower_class) {
    if (lower_class == L"button") {
        return true;
    }
    if (lower_class.rfind(L"afx:", 0) == 0u) {
        return true;
    }
    if (lower_class.rfind(L"cat", 0) == 0u) {
        return true;
    }
    if (lower_class == L"toolbarwindow32") {
        return true;
    }
    if (lower_class.rfind(L"toolbar", 0) == 0u) {
        return true;
    }
    return false;
}

struct MemDcGuard {
    HDC hdc = nullptr;

    explicit MemDcGuard(HDC handle = nullptr) noexcept : hdc(handle) {}
    ~MemDcGuard() {
        if (hdc != nullptr) {
            DeleteDC(hdc);
        }
    }

    MemDcGuard(const MemDcGuard&) = delete;
    MemDcGuard& operator=(const MemDcGuard&) = delete;

    HDC get() const noexcept { return hdc; }
    explicit operator bool() const noexcept { return hdc != nullptr; }
};

struct WindowDcGuard {
    HWND hwnd = nullptr;
    HDC hdc = nullptr;

    WindowDcGuard(HWND window, HDC handle) noexcept : hwnd(window), hdc(handle) {}
    ~WindowDcGuard() {
        if (hdc != nullptr && hwnd != nullptr) {
            ReleaseDC(hwnd, hdc);
        }
    }

    WindowDcGuard(const WindowDcGuard&) = delete;
    WindowDcGuard& operator=(const WindowDcGuard&) = delete;

    explicit operator bool() const noexcept { return hdc != nullptr; }
};

struct BitmapGuard {
    HBITMAP bmp = nullptr;

    explicit BitmapGuard(HBITMAP handle = nullptr) noexcept : bmp(handle) {}
    ~BitmapGuard() {
        if (bmp != nullptr) {
            DeleteObject(static_cast<HGDIOBJ>(bmp));
        }
    }

    BitmapGuard(const BitmapGuard&) = delete;
    BitmapGuard& operator=(const BitmapGuard&) = delete;
};

struct SelectRestoreGuard {
    HDC hdc = nullptr;
    HGDIOBJ old_obj = nullptr;

    SelectRestoreGuard(HDC dc, HGDIOBJ previous) noexcept : hdc(dc), old_obj(previous) {}
    ~SelectRestoreGuard() {
        if (hdc != nullptr && old_obj != nullptr && old_obj != HGDI_ERROR) {
            SelectObject(hdc, old_obj);
        }
    }

    SelectRestoreGuard(const SelectRestoreGuard&) = delete;
    SelectRestoreGuard& operator=(const SelectRestoreGuard&) = delete;
};

struct ComInitGuard {
    bool should_uninit = false;

    ComInitGuard() noexcept {
        const HRESULT hr = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
        if (SUCCEEDED(hr)) {
            should_uninit = true;
        }
    }

    ~ComInitGuard() {
        if (should_uninit) {
            CoUninitialize();
        }
    }

    ComInitGuard(const ComInitGuard&) = delete;
    ComInitGuard& operator=(const ComInitGuard&) = delete;
};

struct AccessibleGuard {
    IAccessible* ptr = nullptr;

    explicit AccessibleGuard(IAccessible* value = nullptr) noexcept : ptr(value) {}
    ~AccessibleGuard() {
        if (ptr != nullptr) {
            ptr->Release();
        }
    }

    AccessibleGuard(const AccessibleGuard&) = delete;
    AccessibleGuard& operator=(const AccessibleGuard&) = delete;

    IAccessible* get() const noexcept { return ptr; }
};

struct BstrGuard {
    BSTR bstr = nullptr;

    explicit BstrGuard(BSTR value = nullptr) noexcept : bstr(value) {}
    ~BstrGuard() {
        if (bstr != nullptr) {
            SysFreeString(bstr);
        }
    }

    BstrGuard(const BstrGuard&) = delete;
    BstrGuard& operator=(const BstrGuard&) = delete;
};

struct ButtonKey {
    std::uint64_t hwnd = 0;
    std::uint32_t control_id = 0;
    std::int32_t left = 0;
    std::int32_t top = 0;
    std::string label;

    bool operator==(const ButtonKey& other) const noexcept {
        return hwnd == other.hwnd && control_id == other.control_id &&
               left == other.left && top == other.top && label == other.label;
    }
};

struct ButtonKeyHash {
    std::size_t operator()(const ButtonKey& key) const noexcept {
        std::size_t h = std::hash<std::uint64_t>{}(key.hwnd);
        auto combine = [&h](std::size_t v) noexcept {
            h ^= v + static_cast<std::size_t>(0x9e3779b9UL) + (h << 6) + (h >> 2);
        };
        combine(std::hash<std::uint32_t>{}(key.control_id));
        combine(std::hash<std::int32_t>{}(key.left));
        combine(std::hash<std::int32_t>{}(key.top));
        combine(std::hash<std::string>{}(key.label));
        return h;
    }
};

ButtonKey MakeButtonKey(const ButtonState& button) {
    ButtonKey key;
    if (button.hwnd != 0u) {
        key.hwnd = button.hwnd;
        key.control_id = button.control_id;
    } else {
        key.hwnd = 0;
        key.control_id = 0;
        key.left = button.rect.left;
        key.top = button.rect.top;
        key.label = button.label;
    }
    return key;
}

yyjson_mut_val* ButtonStateToJson(yyjson_mut_doc* doc, const ButtonState& button) {
    yyjson_mut_val* obj = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_uint(doc, obj, "hwnd", button.hwnd);
    yyjson_mut_obj_add_uint(doc, obj, "control_id", button.control_id);
    yyjson_mut_obj_add_strncpy(
        doc, obj, "class_name", button.class_name.data(), button.class_name.size());
    yyjson_mut_obj_add_strncpy(doc, obj, "label", button.label.data(), button.label.size());

    yyjson_mut_val* rect_obj = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_int(doc, rect_obj, "left", static_cast<std::int64_t>(button.rect.left));
    yyjson_mut_obj_add_int(doc, rect_obj, "top", static_cast<std::int64_t>(button.rect.top));
    yyjson_mut_obj_add_int(doc, rect_obj, "right", static_cast<std::int64_t>(button.rect.right));
    yyjson_mut_obj_add_int(doc, rect_obj, "bottom", static_cast<std::int64_t>(button.rect.bottom));
    yyjson_mut_obj_add_val(doc, obj, "rect", rect_obj);

    yyjson_mut_obj_add_bool(doc, obj, "is_owner_draw", button.is_owner_draw);
    yyjson_mut_obj_add_bool(doc, obj, "l1_pressed", button.l1_pressed);
    yyjson_mut_obj_add_bool(doc, obj, "l2_msaa_checked", button.l2_msaa_checked);
    yyjson_mut_obj_add_bool(doc, obj, "l2_pixel_active", button.l2_pixel_active);
    yyjson_mut_obj_add_bool(doc, obj, "active", button.active);
    yyjson_mut_obj_add_real(doc, obj, "orange_ratio", button.orange_ratio);
    yyjson_mut_obj_add_real(doc, obj, "confidence", button.confidence);
    yyjson_mut_obj_add_strncpy(doc, obj, "source", button.source.data(), button.source.size());
    return obj;
}

yyjson_mut_val* ButtonArrayToJson(yyjson_mut_doc* doc, const std::vector<ButtonState>& buttons) {
    yyjson_mut_val* arr = yyjson_mut_arr(doc);
    for (const auto& button : buttons) {
        yyjson_mut_arr_append(arr, ButtonStateToJson(doc, button));
    }
    return arr;
}

bool GetUint64(yyjson_val* val, std::uint64_t& out) noexcept {
    if (val == nullptr) {
        return false;
    }
    if (yyjson_is_uint(val)) {
        out = yyjson_get_uint(val);
        return true;
    }
    if (yyjson_is_sint(val)) {
        const std::int64_t signed_val = yyjson_get_sint(val);
        if (signed_val < 0) {
            return false;
        }
        out = static_cast<std::uint64_t>(signed_val);
        return true;
    }
    return false;
}

bool GetInt32(yyjson_val* val, std::int32_t& out) noexcept {
    if (val == nullptr) {
        return false;
    }
    if (yyjson_is_sint(val)) {
        const std::int64_t signed_val = yyjson_get_sint(val);
        if (signed_val < static_cast<std::int64_t>(std::numeric_limits<std::int32_t>::min()) ||
            signed_val > static_cast<std::int64_t>(std::numeric_limits<std::int32_t>::max())) {
            return false;
        }
        out = static_cast<std::int32_t>(signed_val);
        return true;
    }
    if (yyjson_is_uint(val)) {
        const std::uint64_t unsigned_val = yyjson_get_uint(val);
        if (unsigned_val >
            static_cast<std::uint64_t>(std::numeric_limits<std::int32_t>::max())) {
            return false;
        }
        out = static_cast<std::int32_t>(unsigned_val);
        return true;
    }
    return false;
}

bool GetDouble(yyjson_val* val, double& out) noexcept {
    if (val == nullptr) {
        return false;
    }
    if (yyjson_is_real(val)) {
        out = yyjson_get_real(val);
        return true;
    }
    if (yyjson_is_uint(val)) {
        out = static_cast<double>(yyjson_get_uint(val));
        return true;
    }
    if (yyjson_is_sint(val)) {
        out = static_cast<double>(yyjson_get_sint(val));
        return true;
    }
    return false;
}

bool ParseButtonState(yyjson_val* val, ButtonState& out) {
    if (val == nullptr || !yyjson_is_obj(val)) {
        return false;
    }
    ButtonState button;

    if (yyjson_val* v = yyjson_obj_get(val, "hwnd")) {
        if (!GetUint64(v, button.hwnd)) {
            return false;
        }
    }
    if (yyjson_val* v = yyjson_obj_get(val, "control_id")) {
        std::uint64_t tmp = 0;
        if (!GetUint64(v, tmp) ||
            tmp > static_cast<std::uint64_t>(std::numeric_limits<std::uint32_t>::max())) {
            return false;
        }
        button.control_id = static_cast<std::uint32_t>(tmp);
    }
    if (yyjson_val* v = yyjson_obj_get(val, "class_name")) {
        if (!yyjson_is_str(v)) {
            return false;
        }
        button.class_name.assign(yyjson_get_str(v), yyjson_get_len(v));
    }
    if (yyjson_val* v = yyjson_obj_get(val, "label")) {
        if (!yyjson_is_str(v)) {
            return false;
        }
        button.label.assign(yyjson_get_str(v), yyjson_get_len(v));
    }
    if (yyjson_val* v = yyjson_obj_get(val, "rect")) {
        if (yyjson_is_obj(v)) {
            if (yyjson_val* left = yyjson_obj_get(v, "left")) {
                if (!GetInt32(left, button.rect.left)) {
                    return false;
                }
            }
            if (yyjson_val* top = yyjson_obj_get(v, "top")) {
                if (!GetInt32(top, button.rect.top)) {
                    return false;
                }
            }
            if (yyjson_val* right = yyjson_obj_get(v, "right")) {
                if (!GetInt32(right, button.rect.right)) {
                    return false;
                }
            }
            if (yyjson_val* bottom = yyjson_obj_get(v, "bottom")) {
                if (!GetInt32(bottom, button.rect.bottom)) {
                    return false;
                }
            }
        } else if (!yyjson_is_null(v)) {
            return false;
        }
    }

    auto read_bool = [&val](const char* name, bool& target) -> bool {
        yyjson_val* v = yyjson_obj_get(val, name);
        if (v == nullptr) {
            return true;
        }
        if (!yyjson_is_bool(v)) {
            return false;
        }
        target = yyjson_get_bool(v);
        return true;
    };
    if (!read_bool("is_owner_draw", button.is_owner_draw)) {
        return false;
    }
    if (!read_bool("l1_pressed", button.l1_pressed)) {
        return false;
    }
    if (!read_bool("l2_msaa_checked", button.l2_msaa_checked)) {
        return false;
    }
    if (!read_bool("l2_pixel_active", button.l2_pixel_active)) {
        return false;
    }
    if (!read_bool("active", button.active)) {
        return false;
    }

    auto read_double = [&val](const char* name, double& target) -> bool {
        yyjson_val* v = yyjson_obj_get(val, name);
        if (v == nullptr) {
            return true;
        }
        return GetDouble(v, target);
    };
    if (!read_double("orange_ratio", button.orange_ratio)) {
        return false;
    }
    if (!read_double("confidence", button.confidence)) {
        return false;
    }

    if (yyjson_val* v = yyjson_obj_get(val, "source")) {
        if (!yyjson_is_str(v)) {
            return false;
        }
        button.source.assign(yyjson_get_str(v), yyjson_get_len(v));
    }

    out = std::move(button);
    return true;
}

bool ParseSnapshotButtons(yyjson_val* snapshot_val, std::vector<ButtonState>& out) {
    out.clear();
    if (snapshot_val == nullptr) {
        return false;
    }
    yyjson_val* arr = nullptr;
    if (yyjson_is_arr(snapshot_val)) {
        arr = snapshot_val;
    } else if (yyjson_is_obj(snapshot_val)) {
        arr = yyjson_obj_get(snapshot_val, "buttons");
    } else {
        return false;
    }
    if (arr == nullptr || !yyjson_is_arr(arr)) {
        return false;
    }
    std::size_t idx = 0;
    std::size_t max = 0;
    yyjson_val* item = nullptr;
    yyjson_arr_foreach(arr, idx, max, item) {
        ButtonState button;
        if (!ParseButtonState(item, button)) {
            return false;
        }
        out.push_back(std::move(button));
    }
    return true;
}

struct EnumContext {
    const ToolbarStateDetector* detector = nullptr;
    bool include_l2_pixels = true;
    std::size_t max_controls = 512u;
    std::vector<ButtonState>* buttons = nullptr;
};

BOOL CALLBACK EnumToolbarChildProc(HWND child, LPARAM lparam) {
    auto* ctx = reinterpret_cast<EnumContext*>(lparam);
    if (ctx == nullptr || ctx->detector == nullptr || ctx->buttons == nullptr) {
        return FALSE;
    }
    if (ctx->buttons->size() >= ctx->max_controls) {
        return FALSE;
    }
    if (IsWindowVisible(child) == FALSE) {
        return TRUE;
    }

    wchar_t cls_buf[256] = {};
    const int cls_len = GetClassNameW(
        child, cls_buf, static_cast<int>(sizeof(cls_buf) / sizeof(cls_buf[0])));
    if (cls_len <= 0) {
        return TRUE;
    }
    const std::wstring lower_class = ToLowerAsciiWide(
        std::wstring_view(cls_buf, static_cast<std::size_t>(cls_len)));
    if (!MatchesControlClass(lower_class)) {
        return TRUE;
    }

    const std::uint64_t child_hwnd =
        static_cast<std::uint64_t>(reinterpret_cast<std::uintptr_t>(child));
    ButtonState button = ctx->detector->ProbeControlL1(child_hwnd, 50u);

    std::string msaa_name;
    bool msaa_checked = false;
    if (ctx->detector->ProbeControlL2Msaa(child_hwnd, msaa_name, msaa_checked)) {
        button.l2_msaa_checked = msaa_checked;
        if (!msaa_name.empty()) {
            button.label = msaa_name;
        }
    }

    bool pixel_ran = false;
    PixelClassifyResult pixel_result;
    if (ctx->include_l2_pixels) {
        std::vector<std::uint8_t> bgra;
        std::uint32_t capture_w = 0;
        std::uint32_t capture_h = 0;
        if (ctx->detector->CaptureControlBgra(child_hwnd, bgra, capture_w, capture_h)) {
            pixel_result = ClassifyButtonPixelsBgra(
                bgra, capture_w, capture_h, capture_w * 4u);
            button.l2_pixel_active = pixel_result.active;
            button.orange_ratio = pixel_result.orange_ratio;
            pixel_ran = true;
        }
    }

    button.active = button.l1_pressed || button.l2_msaa_checked || button.l2_pixel_active;
    if (button.l1_pressed) {
        button.source = "l1";
    } else if (button.l2_msaa_checked) {
        button.source = "l2_msaa";
    } else if (button.l2_pixel_active) {
        button.source = "l2_pixel";
    } else {
        button.source = "none";
    }

    double confidence = pixel_ran ? pixel_result.confidence : 0.0;
    if (button.l1_pressed) {
        confidence = 1.0;
    } else if (button.l2_msaa_checked) {
        confidence = std::max(confidence, 0.9);
    }
    button.confidence = confidence;

    ctx->buttons->push_back(std::move(button));
    return ctx->buttons->size() < ctx->max_controls ? TRUE : FALSE;
}

} // namespace

PixelClassifyResult ClassifyButtonPixelsBgra(
    std::span<const std::uint8_t> bgra,
    std::uint32_t width,
    std::uint32_t height,
    std::uint32_t stride_bytes,
    const PixelClassifyOptions& opts) noexcept {
    PixelClassifyResult result;
    if (width == 0u || height == 0u) {
        return result;
    }
    const std::uint64_t total64 =
        static_cast<std::uint64_t>(width) * static_cast<std::uint64_t>(height);
    if (total64 == 0u ||
        total64 > static_cast<std::uint64_t>(std::numeric_limits<std::uint32_t>::max())) {
        return result;
    }
    const std::uint64_t min_stride = static_cast<std::uint64_t>(width) * 4u;
    const std::uint64_t stride =
        stride_bytes == 0u ? min_stride : static_cast<std::uint64_t>(stride_bytes);
    if (stride < min_stride) {
        return result;
    }
    if (stride > 0u &&
        (static_cast<std::uint64_t>(height) - 1u) >
            (std::numeric_limits<std::uint64_t>::max() - min_stride) / stride) {
        return result;
    }
    const std::uint64_t required =
        (static_cast<std::uint64_t>(height) - 1u) * stride + min_stride;
    if (required > static_cast<std::uint64_t>(std::numeric_limits<std::size_t>::max()) ||
        bgra.size() < static_cast<std::size_t>(required)) {
        return result;
    }

    std::uint32_t orange_pixels = 0;
    std::uint32_t border_pixels = 0;
    std::uint32_t border_black_pixels = 0;

    for (std::uint32_t y = 0u; y < height; ++y) {
        const std::uint8_t* row = bgra.data() + static_cast<std::size_t>(
            static_cast<std::uint64_t>(y) * stride);
        for (std::uint32_t x = 0u; x < width; ++x) {
            const std::uint8_t* px = row + static_cast<std::size_t>(x) * 4u;
            const int b = static_cast<int>(px[0]);
            const int g = static_cast<int>(px[1]);
            const int r = static_cast<int>(px[2]);

            const bool is_border =
                (x == 0u) || (y == 0u) || (x + 1u == width) || (y + 1u == height);
            if (is_border) {
                ++border_pixels;
                if (r <= 20 && g <= 20 && b <= 20) {
                    ++border_black_pixels;
                }
            }

            if (r >= 180 && g >= 85 && g <= 225 && b <= 145 && (r - b) >= 65 && r >= g) {
                const double rf = static_cast<double>(r) / 255.0;
                const double gf = static_cast<double>(g) / 255.0;
                const double bf = static_cast<double>(b) / 255.0;
                const double cmax = std::max(rf, std::max(gf, bf));
                const double cmin = std::min(rf, std::min(gf, bf));
                const double delta = cmax - cmin;
                const double v = cmax;
                const double s = cmax > 0.0 ? delta / cmax : 0.0;
                double h = 0.0;
                if (delta > 0.0) {
                    if (cmax == rf) {
                        h = 60.0 * std::fmod((gf - bf) / delta, 6.0);
                    } else if (cmax == gf) {
                        h = 60.0 * (((bf - rf) / delta) + 2.0);
                    } else {
                        h = 60.0 * (((rf - gf) / delta) + 4.0);
                    }
                    if (h < 0.0) {
                        h += 360.0;
                    }
                    if (h >= 360.0) {
                        h -= 360.0;
                    }
                }
                if (h >= 14.0 && h <= 50.0 && s >= 0.35 && v >= 0.65) {
                    ++orange_pixels;
                }
            }
        }
    }

    result.total_pixels = static_cast<std::uint32_t>(total64);
    result.orange_pixels = orange_pixels;
    result.orange_ratio =
        static_cast<double>(orange_pixels) / static_cast<double>(total64);
    result.border_black_ratio = border_pixels > 0u
        ? static_cast<double>(border_black_pixels) / static_cast<double>(border_pixels)
        : 0.0;

    const bool black_frame_blocked = result.border_black_ratio >= opts.black_frame_max_ratio;
    result.active =
        (result.orange_ratio >= opts.orange_ratio_threshold) && !black_frame_blocked;

    const double threshold =
        opts.orange_ratio_threshold > 0.0 ? opts.orange_ratio_threshold : 1e-9;
    const double progress = result.orange_ratio / threshold;
    if (result.active) {
        const double ratio_conf = std::clamp(progress / 2.0, 0.5, 1.0);
        double border_conf = 1.0;
        if (opts.black_frame_max_ratio > 0.0) {
            border_conf = 1.0 -
                0.5 * std::clamp(result.border_black_ratio / opts.black_frame_max_ratio, 0.0, 1.0);
        }
        result.confidence = std::clamp(ratio_conf * border_conf, 0.0, 1.0);
    } else {
        const double penalty = black_frame_blocked ? 0.1 : 0.4;
        result.confidence = std::clamp(progress, 0.0, 1.0) * penalty;
    }

    return result;
}

ToolbarDiff DiffToolbarSnapshots(const ToolbarSnapshot& before, const ToolbarSnapshot& after) {
    ToolbarDiff diff;
    std::unordered_map<ButtonKey, const ButtonState*, ButtonKeyHash> before_map;
    before_map.reserve(before.buttons.size());
    for (const auto& button : before.buttons) {
        before_map.emplace(MakeButtonKey(button), &button);
    }

    std::unordered_map<ButtonKey, bool, ButtonKeyHash> matched_keys;
    matched_keys.reserve(after.buttons.size());
    for (const auto& after_button : after.buttons) {
        const ButtonKey key = MakeButtonKey(after_button);
        const auto it = before_map.find(key);
        if (it == before_map.end()) {
            if (after_button.active) {
                diff.activated.push_back(after_button);
            }
            continue;
        }
        const ButtonState& before_button = *it->second;
        if (!before_button.active && after_button.active) {
            diff.activated.push_back(after_button);
        } else if (before_button.active && !after_button.active) {
            diff.deactivated.push_back(after_button);
        }
        if (before_button.active != after_button.active ||
            before_button.label != after_button.label) {
            diff.changed.push_back(after_button);
        }
        matched_keys.emplace(key, true);
    }

    for (const auto& before_button : before.buttons) {
        const ButtonKey key = MakeButtonKey(before_button);
        if (matched_keys.find(key) == matched_keys.end() && before_button.active) {
            diff.deactivated.push_back(before_button);
        }
    }

    return diff;
}

ButtonState ToolbarStateDetector::ProbeControlL1(
    std::uint64_t hwnd,
    std::uint32_t timeout_ms) const {
    ButtonState state;
    state.hwnd = hwnd;
    state.source = "none";
    if (hwnd == 0u) {
        return state;
    }
    const HWND h = reinterpret_cast<HWND>(static_cast<std::uintptr_t>(hwnd));
    if (IsWindow(h) == FALSE) {
        return state;
    }

    const int ctrl_id = GetDlgCtrlID(h);
    state.control_id = ctrl_id >= 0 ? static_cast<std::uint32_t>(ctrl_id) : 0u;

    wchar_t cls_buf[256] = {};
    const int cls_len = GetClassNameW(
        h, cls_buf, static_cast<int>(sizeof(cls_buf) / sizeof(cls_buf[0])));
    if (cls_len > 0) {
        state.class_name = WideToUtf8(std::wstring_view(cls_buf, static_cast<std::size_t>(cls_len)));
    }

    wchar_t text_buf[256] = {};
    const int text_len = GetWindowTextW(
        h, text_buf, static_cast<int>(sizeof(text_buf) / sizeof(text_buf[0])));
    if (text_len > 0) {
        state.label = WideToUtf8(std::wstring_view(text_buf, static_cast<std::size_t>(text_len)));
    }

    RECT rc = {};
    if (GetWindowRect(h, &rc) != FALSE) {
        state.rect.left = static_cast<std::int32_t>(rc.left);
        state.rect.top = static_cast<std::int32_t>(rc.top);
        state.rect.right = static_cast<std::int32_t>(rc.right);
        state.rect.bottom = static_cast<std::int32_t>(rc.bottom);
    }

    const LONG_PTR style = GetWindowLongPtrW(h, GWL_STYLE);
    state.is_owner_draw =
        ((style & static_cast<LONG_PTR>(BS_TYPEMASK)) == static_cast<LONG_PTR>(BS_OWNERDRAW));

    const UINT timeout = timeout_ms == 0u ? 1u : timeout_ms;
    const UINT flags = static_cast<UINT>(SMTO_ABORTIFHUNG | SMTO_BLOCK);

    DWORD_PTR check_result = 0;
    const LRESULT check_ok =
        SendMessageTimeoutW(h, BM_GETCHECK, 0, 0, flags, timeout, &check_result);
    const bool checked =
        (check_ok != 0) &&
        ((check_result & static_cast<DWORD_PTR>(BST_CHECKED)) != 0u);

    DWORD_PTR state_result = 0;
    const LRESULT state_ok =
        SendMessageTimeoutW(h, BM_GETSTATE, 0, 0, flags, timeout, &state_result);
    const bool pushed =
        (state_ok != 0) &&
        ((state_result & static_cast<DWORD_PTR>(BST_PUSHED | BST_CHECKED)) != 0u);

    state.l1_pressed = checked || pushed;
    state.active = state.l1_pressed;
    state.source = state.l1_pressed ? "l1" : "none";
    state.confidence = state.l1_pressed ? 1.0 : 0.0;
    return state;
}

bool ToolbarStateDetector::ProbeControlL2Msaa(
    std::uint64_t hwnd,
    std::string& out_name,
    bool& out_checked) const {
    out_name.clear();
    out_checked = false;
    if (hwnd == 0u) {
        return false;
    }
    const HWND h = reinterpret_cast<HWND>(static_cast<std::uintptr_t>(hwnd));
    if (IsWindow(h) == FALSE) {
        return false;
    }

    ComInitGuard com;
    IAccessible* raw_acc = nullptr;
    const HRESULT hr = AccessibleObjectFromWindow(
        h,
        static_cast<DWORD>(OBJID_CLIENT),
        kIidIAccessible,
        reinterpret_cast<void**>(&raw_acc));
    if (FAILED(hr) || raw_acc == nullptr) {
        return false;
    }
    AccessibleGuard acc(raw_acc);
    bool any = false;

    VARIANT self;
    VariantInit(&self);
    self.vt = VT_I4;
    self.lVal = CHILDID_SELF;

    BSTR raw_name = nullptr;
    const HRESULT name_hr = acc.get()->get_accName(self, &raw_name);
    BstrGuard name_guard(raw_name);
    if (SUCCEEDED(name_hr) && raw_name != nullptr) {
        out_name = BstrToUtf8(raw_name);
        any = true;
    }

    VARIANT state_var;
    VariantInit(&state_var);
    const HRESULT state_hr = acc.get()->get_accState(self, &state_var);
    if (SUCCEEDED(state_hr)) {
        long state_bits = 0;
        if (state_var.vt == VT_I4) {
            state_bits = state_var.lVal;
        } else if (state_var.vt == VT_I2) {
            state_bits = static_cast<long>(state_var.iVal);
        } else if (state_var.vt == VT_UI4) {
            state_bits = static_cast<long>(state_var.ulVal);
        } else if (state_var.vt == VT_UI2) {
            state_bits = static_cast<long>(state_var.uiVal);
        }
        const long active_mask =
            static_cast<long>(STATE_SYSTEM_CHECKED | STATE_SYSTEM_PRESSED);
        out_checked = (state_bits & active_mask) != 0;
        any = true;
    }
    VariantClear(&state_var);
    VariantClear(&self);

    return any;
}

bool ToolbarStateDetector::CaptureControlBgra(
    std::uint64_t hwnd,
    std::vector<std::uint8_t>& out_bgra,
    std::uint32_t& out_w,
    std::uint32_t& out_h) const {
    out_bgra.clear();
    out_w = 0;
    out_h = 0;
    if (hwnd == 0u) {
        return false;
    }
    const HWND h = reinterpret_cast<HWND>(static_cast<std::uintptr_t>(hwnd));
    if (IsWindow(h) == FALSE) {
        return false;
    }
    RECT rc = {};
    if (GetWindowRect(h, &rc) == FALSE) {
        return false;
    }
    const long raw_w = rc.right - rc.left;
    const long raw_h = rc.bottom - rc.top;
    if (raw_w <= 0 || raw_h <= 0) {
        return false;
    }
    const std::uint32_t cap_w = std::min<std::uint32_t>(
        static_cast<std::uint32_t>(raw_w), static_cast<std::uint32_t>(kMaxCaptureDim));
    const std::uint32_t cap_h = std::min<std::uint32_t>(
        static_cast<std::uint32_t>(raw_h), static_cast<std::uint32_t>(kMaxCaptureDim));
    if (cap_w == 0u || cap_h == 0u) {
        return false;
    }

    MemDcGuard mem_dc(CreateCompatibleDC(nullptr));
    if (!mem_dc) {
        return false;
    }

    BITMAPINFO bmi = {};
    bmi.bmiHeader.biSize = static_cast<DWORD>(sizeof(BITMAPINFOHEADER));
    bmi.bmiHeader.biWidth = static_cast<LONG>(cap_w);
    bmi.bmiHeader.biHeight = -static_cast<LONG>(cap_h);
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 32;
    bmi.bmiHeader.biCompression = BI_RGB;

    void* bits = nullptr;
    HBITMAP dib = CreateDIBSection(mem_dc.get(), &bmi, DIB_RGB_COLORS, &bits, nullptr, 0);
    if (dib == nullptr || bits == nullptr) {
        return false;
    }
    BitmapGuard bmp_guard(dib);

    const HGDIOBJ old_obj = SelectObject(mem_dc.get(), static_cast<HGDIOBJ>(dib));
    if (old_obj == nullptr || old_obj == HGDI_ERROR) {
        return false;
    }
    SelectRestoreGuard restore_guard(mem_dc.get(), old_obj);

    BOOL captured = PrintWindow(h, mem_dc.get(), PW_RENDERFULLCONTENT);
    if (captured == FALSE) {
        HDC window_dc = GetWindowDC(h);
        if (window_dc == nullptr) {
            return false;
        }
        WindowDcGuard window_dc_guard(h, window_dc);
        captured = BitBlt(
            mem_dc.get(),
            0,
            0,
            static_cast<int>(cap_w),
            static_cast<int>(cap_h),
            window_dc,
            0,
            0,
            SRCCOPY);
    }
    if (captured == FALSE) {
        return false;
    }

    const std::size_t byte_count =
        static_cast<std::size_t>(cap_w) * static_cast<std::size_t>(cap_h) * 4u;
    const auto* raw = static_cast<const std::uint8_t*>(bits);
    out_bgra.assign(raw, raw + byte_count);
    out_w = cap_w;
    out_h = cap_h;
    return true;
}

ToolbarSnapshot ToolbarStateDetector::ProbeWindow(
    std::uint64_t root_hwnd,
    bool include_l2_pixels,
    std::size_t max_controls) const {
    ToolbarSnapshot snapshot;
    snapshot.root_hwnd = root_hwnd;
    if (root_hwnd == 0u) {
        return snapshot;
    }
    const HWND root = reinterpret_cast<HWND>(static_cast<std::uintptr_t>(root_hwnd));
    if (IsWindow(root) == FALSE) {
        return snapshot;
    }

    DWORD pid = 0;
    GetWindowThreadProcessId(root, &pid);
    snapshot.pid = static_cast<std::uint32_t>(pid);
    snapshot.timestamp_ms = CurrentEpochMs();
    if (max_controls == 0u) {
        return snapshot;
    }

    EnumContext ctx;
    ctx.detector = this;
    ctx.include_l2_pixels = include_l2_pixels;
    ctx.max_controls = max_controls;
    ctx.buttons = &snapshot.buttons;
    snapshot.buttons.reserve(std::min<std::size_t>(max_controls, 64u));

    EnumChildWindows(root, EnumToolbarChildProc, reinterpret_cast<LPARAM>(&ctx));
    return snapshot;
}

ToolbarDiff ToolbarStateDetector::RecordAndDiff(const ToolbarSnapshot& current) {
    std::lock_guard<std::mutex> lock(mutex_);
    ToolbarDiff diff;
    const auto it = cache_.find(current.root_hwnd);
    if (it != cache_.end()) {
        diff = DiffToolbarSnapshots(it->second, current);
    }
    cache_[current.root_hwnd] = current;
    return diff;
}

void ToolbarStateDetector::ClearCache(std::uint64_t root_hwnd) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (root_hwnd == 0u) {
        cache_.clear();
    } else {
        cache_.erase(root_hwnd);
    }
}

void RegisterToolbarRpcMethods(
    rpc::JsonRpcDispatcher& dispatcher,
    ToolbarStateDetector& detector) {
    dispatcher.RegisterMethod(
        "toolbar.probe_window",
        [&detector](yyjson_val* params, yyjson_mut_doc* out_doc) -> rpc::MethodResponse {
            rpc::MethodResponse resp;
            if (params == nullptr || !yyjson_is_obj(params)) {
                resp.error =
                    rpc::RpcError{rpc::kInvalidParams, "Invalid params: expected JSON object"};
                return resp;
            }

            std::uint64_t hwnd = 0;
            if (!GetUint64(yyjson_obj_get(params, "hwnd"), hwnd) || hwnd == 0u) {
                resp.error = rpc::RpcError{
                    rpc::kInvalidParams,
                    "Invalid params: 'hwnd' must be a non-zero unsigned integer"};
                return resp;
            }
            const HWND h = reinterpret_cast<HWND>(static_cast<std::uintptr_t>(hwnd));
            if (IsWindow(h) == FALSE) {
                resp.error = rpc::RpcError{
                    rpc::kInvalidParams,
                    "Invalid params: 'hwnd' is not a valid window handle"};
                return resp;
            }

            bool include_l2_pixels = true;
            if (yyjson_val* v = yyjson_obj_get(params, "include_l2_pixels")) {
                if (!yyjson_is_bool(v)) {
                    resp.error = rpc::RpcError{
                        rpc::kInvalidParams,
                        "Invalid params: 'include_l2_pixels' must be a boolean"};
                    return resp;
                }
                include_l2_pixels = yyjson_get_bool(v);
            }

            std::size_t max_controls = 512u;
            if (yyjson_val* v = yyjson_obj_get(params, "max_controls")) {
                std::uint64_t max_controls_u64 = 0;
                if (!GetUint64(v, max_controls_u64) ||
                    max_controls_u64 >
                        static_cast<std::uint64_t>(std::numeric_limits<std::uint32_t>::max())) {
                    resp.error = rpc::RpcError{
                        rpc::kInvalidParams,
                        "Invalid params: 'max_controls' must be an unsigned integer"};
                    return resp;
                }
                max_controls = static_cast<std::size_t>(max_controls_u64);
            }

            bool diff_with_last = false;
            if (yyjson_val* v = yyjson_obj_get(params, "diff_with_last")) {
                if (!yyjson_is_bool(v)) {
                    resp.error = rpc::RpcError{
                        rpc::kInvalidParams,
                        "Invalid params: 'diff_with_last' must be a boolean"};
                    return resp;
                }
                diff_with_last = yyjson_get_bool(v);
            }

            const ToolbarSnapshot snapshot =
                detector.ProbeWindow(hwnd, include_l2_pixels, max_controls);

            yyjson_mut_val* result = yyjson_mut_obj(out_doc);
            yyjson_mut_obj_add_bool(out_doc, result, "ok", true);
            yyjson_mut_obj_add_uint(out_doc, result, "root_hwnd", snapshot.root_hwnd);
            yyjson_mut_obj_add_uint(out_doc, result, "pid", snapshot.pid);
            yyjson_mut_obj_add_uint(out_doc, result, "timestamp_ms", snapshot.timestamp_ms);
            yyjson_mut_obj_add_val(
                out_doc, result, "buttons", ButtonArrayToJson(out_doc, snapshot.buttons));

            if (diff_with_last) {
                const ToolbarDiff diff = detector.RecordAndDiff(snapshot);
                yyjson_mut_val* diff_obj = yyjson_mut_obj(out_doc);
                yyjson_mut_obj_add_val(
                    out_doc, diff_obj, "activated", ButtonArrayToJson(out_doc, diff.activated));
                yyjson_mut_obj_add_val(
                    out_doc,
                    diff_obj,
                    "deactivated",
                    ButtonArrayToJson(out_doc, diff.deactivated));
                yyjson_mut_obj_add_val(
                    out_doc, diff_obj, "changed", ButtonArrayToJson(out_doc, diff.changed));
                yyjson_mut_obj_add_val(out_doc, result, "diff", diff_obj);
            }

            resp.result = result;
            return resp;
        });

    dispatcher.RegisterMethod(
        "toolbar.diff",
        [](yyjson_val* params, yyjson_mut_doc* out_doc) -> rpc::MethodResponse {
            rpc::MethodResponse resp;
            if (params == nullptr || !yyjson_is_obj(params)) {
                resp.error =
                    rpc::RpcError{rpc::kInvalidParams, "Invalid params: expected JSON object"};
                return resp;
            }

            std::vector<ButtonState> before_buttons;
            if (!ParseSnapshotButtons(yyjson_obj_get(params, "before"), before_buttons)) {
                resp.error = rpc::RpcError{
                    rpc::kInvalidParams,
                    "Invalid params: 'before' must be an object with a 'buttons' array"};
                return resp;
            }
            std::vector<ButtonState> after_buttons;
            if (!ParseSnapshotButtons(yyjson_obj_get(params, "after"), after_buttons)) {
                resp.error = rpc::RpcError{
                    rpc::kInvalidParams,
                    "Invalid params: 'after' must be an object with a 'buttons' array"};
                return resp;
            }

            ToolbarSnapshot before;
            before.buttons = std::move(before_buttons);
            ToolbarSnapshot after;
            after.buttons = std::move(after_buttons);
            const ToolbarDiff diff = DiffToolbarSnapshots(before, after);

            yyjson_mut_val* result = yyjson_mut_obj(out_doc);
            yyjson_mut_obj_add_bool(out_doc, result, "ok", true);
            yyjson_mut_obj_add_val(
                out_doc, result, "activated", ButtonArrayToJson(out_doc, diff.activated));
            yyjson_mut_obj_add_val(
                out_doc, result, "deactivated", ButtonArrayToJson(out_doc, diff.deactivated));
            yyjson_mut_obj_add_val(
                out_doc, result, "changed", ButtonArrayToJson(out_doc, diff.changed));

            yyjson_mut_val* diff_obj = yyjson_mut_obj(out_doc);
            yyjson_mut_obj_add_val(
                out_doc, diff_obj, "activated", ButtonArrayToJson(out_doc, diff.activated));
            yyjson_mut_obj_add_val(
                out_doc, diff_obj, "deactivated", ButtonArrayToJson(out_doc, diff.deactivated));
            yyjson_mut_obj_add_val(
                out_doc, diff_obj, "changed", ButtonArrayToJson(out_doc, diff.changed));
            yyjson_mut_obj_add_val(out_doc, result, "diff", diff_obj);

            resp.result = result;
            return resp;
        });

    dispatcher.RegisterMethod(
        "toolbar.classify_pixels",
        [](yyjson_val* params, yyjson_mut_doc* out_doc) -> rpc::MethodResponse {
            rpc::MethodResponse resp;
            if (params == nullptr || !yyjson_is_obj(params)) {
                resp.error =
                    rpc::RpcError{rpc::kInvalidParams, "Invalid params: expected JSON object"};
                return resp;
            }

            std::uint64_t width64 = 0;
            std::uint64_t height64 = 0;
            if (!GetUint64(yyjson_obj_get(params, "width"), width64) ||
                width64 > static_cast<std::uint64_t>(std::numeric_limits<std::uint32_t>::max())) {
                resp.error = rpc::RpcError{
                    rpc::kInvalidParams,
                    "Invalid params: 'width' must be an unsigned integer"};
                return resp;
            }
            if (!GetUint64(yyjson_obj_get(params, "height"), height64) ||
                height64 > static_cast<std::uint64_t>(std::numeric_limits<std::uint32_t>::max())) {
                resp.error = rpc::RpcError{
                    rpc::kInvalidParams,
                    "Invalid params: 'height' must be an unsigned integer"};
                return resp;
            }

            yyjson_val* pixels_val = yyjson_obj_get(params, "pixels");
            if (pixels_val == nullptr) {
                pixels_val = yyjson_obj_get(params, "bgra");
            }
            if (pixels_val == nullptr || !yyjson_is_arr(pixels_val)) {
                resp.error = rpc::RpcError{
                    rpc::kInvalidParams,
                    "Invalid params: 'pixels' must be an array of BGRA byte values"};
                return resp;
            }

            std::vector<std::uint8_t> bytes;
            bytes.reserve(yyjson_arr_size(pixels_val));
            std::size_t idx = 0;
            std::size_t max = 0;
            yyjson_val* item = nullptr;
            yyjson_arr_foreach(pixels_val, idx, max, item) {
                std::uint64_t byte_val = 0;
                if (!GetUint64(item, byte_val) || byte_val > 255u) {
                    resp.error = rpc::RpcError{
                        rpc::kInvalidParams,
                        "Invalid params: 'pixels' elements must be integers in [0, 255]"};
                    return resp;
                }
                bytes.push_back(static_cast<std::uint8_t>(byte_val));
            }

            std::uint32_t stride_bytes = 0;
            if (yyjson_val* v = yyjson_obj_get(params, "stride_bytes")) {
                std::uint64_t stride64 = 0;
                if (!GetUint64(v, stride64) ||
                    stride64 > static_cast<std::uint64_t>(std::numeric_limits<std::uint32_t>::max())) {
                    resp.error = rpc::RpcError{
                        rpc::kInvalidParams,
                        "Invalid params: 'stride_bytes' must be an unsigned integer"};
                    return resp;
                }
                stride_bytes = static_cast<std::uint32_t>(stride64);
            }

            PixelClassifyOptions opts;
            if (yyjson_val* v = yyjson_obj_get(params, "orange_ratio_threshold")) {
                if (!GetDouble(v, opts.orange_ratio_threshold)) {
                    resp.error = rpc::RpcError{
                        rpc::kInvalidParams,
                        "Invalid params: 'orange_ratio_threshold' must be a number"};
                    return resp;
                }
            }
            if (yyjson_val* v = yyjson_obj_get(params, "black_frame_max_ratio")) {
                if (!GetDouble(v, opts.black_frame_max_ratio)) {
                    resp.error = rpc::RpcError{
                        rpc::kInvalidParams,
                        "Invalid params: 'black_frame_max_ratio' must be a number"};
                    return resp;
                }
            }

            const PixelClassifyResult classified = ClassifyButtonPixelsBgra(
                bytes,
                static_cast<std::uint32_t>(width64),
                static_cast<std::uint32_t>(height64),
                stride_bytes,
                opts);

            yyjson_mut_val* result = yyjson_mut_obj(out_doc);
            yyjson_mut_obj_add_bool(out_doc, result, "ok", true);
            yyjson_mut_obj_add_bool(out_doc, result, "active", classified.active);
            yyjson_mut_obj_add_real(out_doc, result, "orange_ratio", classified.orange_ratio);
            yyjson_mut_obj_add_real(
                out_doc, result, "border_black_ratio", classified.border_black_ratio);
            yyjson_mut_obj_add_real(out_doc, result, "confidence", classified.confidence);
            yyjson_mut_obj_add_uint(
                out_doc, result, "orange_pixels", classified.orange_pixels);
            yyjson_mut_obj_add_uint(out_doc, result, "total_pixels", classified.total_pixels);
            resp.result = result;
            return resp;
        });

    dispatcher.RegisterMethod(
        "toolbar.clear_cache",
        [&detector](yyjson_val* params, yyjson_mut_doc* out_doc) -> rpc::MethodResponse {
            rpc::MethodResponse resp;
            std::uint64_t hwnd = 0;
            if (params != nullptr && !yyjson_is_null(params)) {
                if (!yyjson_is_obj(params)) {
                    resp.error = rpc::RpcError{
                        rpc::kInvalidParams, "Invalid params: expected JSON object"};
                    return resp;
                }
                if (yyjson_val* v = yyjson_obj_get(params, "hwnd")) {
                    if (!yyjson_is_null(v) && !GetUint64(v, hwnd)) {
                        resp.error = rpc::RpcError{
                            rpc::kInvalidParams,
                            "Invalid params: 'hwnd' must be an unsigned integer"};
                        return resp;
                    }
                }
            }

            detector.ClearCache(hwnd);
            yyjson_mut_val* result = yyjson_mut_obj(out_doc);
            yyjson_mut_obj_add_bool(out_doc, result, "ok", true);
            resp.result = result;
            return resp;
        });
}

} // namespace uclc::catia
