#include "edge/edge_com_scanner.hpp"

#include "catia/catia_platform.hpp"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <limits>
#include <string>
#include <string_view>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0601
#endif
#ifndef WINVER
#define WINVER 0x0601
#endif

#include <windows.h>
#include <oaidl.h>
#include <objbase.h>
#include <oleauto.h>

namespace uclc::edge {

namespace {

constexpr double kEps = 1.0e-12;

// ============================================================================
// String / vector math helpers (standalone, no dependency on edge_brep.hpp)
// ============================================================================

char LowerAscii(char ch) noexcept {
    if (ch >= 'A' && ch <= 'Z') {
        return static_cast<char>(ch - 'A' + 'a');
    }
    return ch;
}

bool IsAsciiSpace(char ch) noexcept {
    return ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' || ch == '\f' || ch == '\v';
}

bool IsIdentChar(char ch) noexcept {
    return (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') ||
           (ch >= '0' && ch <= '9') || ch == '_';
}

std::string_view TrimAscii(std::string_view s) noexcept {
    while (!s.empty() && IsAsciiSpace(s.front())) {
        s.remove_prefix(1u);
    }
    while (!s.empty() && IsAsciiSpace(s.back())) {
        s.remove_suffix(1u);
    }
    return s;
}

std::string ToLowerAscii(std::string_view s) {
    std::string out;
    out.reserve(s.size());
    for (char ch : s) {
        out.push_back(LowerAscii(ch));
    }
    return out;
}

bool EqualsIgnoreCaseAscii(std::string_view a, std::string_view b) noexcept {
    if (a.size() != b.size()) {
        return false;
    }
    for (std::size_t i = 0u; i < a.size(); ++i) {
        if (LowerAscii(a[i]) != LowerAscii(b[i])) {
            return false;
        }
    }
    return true;
}

bool ContainsIgnoreCaseAscii(std::string_view haystack, std::string_view needle) noexcept {
    if (needle.empty()) {
        return true;
    }
    if (needle.size() > haystack.size()) {
        return false;
    }
    for (std::size_t i = 0u; i + needle.size() <= haystack.size(); ++i) {
        bool match = true;
        for (std::size_t j = 0u; j < needle.size(); ++j) {
            if (LowerAscii(haystack[i + j]) != LowerAscii(needle[j])) {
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

bool EndsWithIgnoreCaseAscii(std::string_view s, std::string_view suffix) noexcept {
    if (suffix.size() > s.size()) {
        return false;
    }
    return EqualsIgnoreCaseAscii(s.substr(s.size() - suffix.size()), suffix);
}

std::string StripWhitespace(std::string_view s) {
    std::string out;
    out.reserve(s.size());
    for (char ch : s) {
        if (!IsAsciiSpace(ch)) {
            out.push_back(ch);
        }
    }
    return out;
}

double VecLen(const Vec3& v) noexcept {
    return std::sqrt(v.x * v.x + v.y * v.y + v.z * v.z);
}

Vec3 VecSub(const Vec3& a, const Vec3& b) noexcept {
    return Vec3{a.x - b.x, a.y - b.y, a.z - b.z};
}

Vec3 VecCross(const Vec3& a, const Vec3& b) noexcept {
    return Vec3{
        a.y * b.z - a.z * b.y,
        a.z * b.x - a.x * b.z,
        a.x * b.y - a.y * b.x
    };
}

Vec3 VecNormalize(const Vec3& v) noexcept {
    const double l = VecLen(v);
    if (!std::isfinite(l) || l <= kEps) {
        return Vec3{0.0, 0.0, 0.0};
    }
    return Vec3{v.x / l, v.y / l, v.z / l};
}

double VecDist(const Vec3& a, const Vec3& b) noexcept {
    return VecLen(VecSub(a, b));
}

// ============================================================================
// Minimal B-Rep parse helpers (standalone parity with EdgeGeometry.ahk)
// ============================================================================

std::size_t FindMatchingParen(std::string_view s, std::size_t open_pos) noexcept {
    if (open_pos >= s.size() || s[open_pos] != '(') {
        return std::string_view::npos;
    }
    int depth = 0;
    for (std::size_t i = open_pos; i < s.size(); ++i) {
        if (s[i] == '(') {
            ++depth;
        } else if (s[i] == ')') {
            --depth;
            if (depth == 0) {
                return i;
            }
        }
    }
    return std::string_view::npos;
}

std::size_t FindTokenPrefixBoundaryIgnoreCase(
    std::string_view s,
    std::string_view token,
    std::size_t start = 0u
) noexcept {
    if (token.empty() || token.size() > s.size()) {
        return std::string_view::npos;
    }
    for (std::size_t i = start; i + token.size() <= s.size(); ++i) {
        if (i > 0u && IsIdentChar(s[i - 1u])) {
            continue;
        }
        if (EqualsIgnoreCaseAscii(s.substr(i, token.size()), token)) {
            return i;
        }
    }
    return std::string_view::npos;
}

std::size_t FindIgnoreCaseAscii(
    std::string_view s,
    std::string_view needle,
    std::size_t start = 0u
) noexcept {
    if (needle.empty() || needle.size() > s.size()) {
        return std::string_view::npos;
    }
    for (std::size_t i = start; i + needle.size() <= s.size(); ++i) {
        if (EqualsIgnoreCaseAscii(s.substr(i, needle.size()), needle)) {
            return i;
        }
    }
    return std::string_view::npos;
}

std::string ExtractFaceKeyLocal(std::string_view fragment) {
    const std::size_t bp = FindIgnoreCaseAscii(fragment, "Brp:(");
    if (bp != std::string_view::npos) {
        const std::size_t open_pos = bp + 4u;
        const std::size_t close_pos = FindMatchingParen(fragment, open_pos);
        if (close_pos != std::string_view::npos) {
            return StripWhitespace(fragment.substr(bp, close_pos - bp + 1u));
        }
    }
    return StripWhitespace(fragment);
}

BRepParseResult ParseBRepDisplayNameLocal(std::string_view display_name) {
    BRepParseResult res;

    // 1) edge_kind: Selection_(REdge|RSur)\s*: or standalone (REdge|RSur):(
    auto match_selection_kind = [&](std::string_view tok) -> bool {
        std::size_t pos = 0u;
        while ((pos = FindTokenPrefixBoundaryIgnoreCase(display_name, tok, pos)) !=
               std::string_view::npos) {
            std::size_t after = pos + tok.size();
            while (after < display_name.size() && IsAsciiSpace(display_name[after])) {
                ++after;
            }
            if (after < display_name.size() && display_name[after] == ':') {
                return true;
            }
            pos += 1u;
        }
        return false;
    };

    if (match_selection_kind("Selection_REdge")) {
        res.edge_kind = "REdge";
    } else if (match_selection_kind("Selection_RSur")) {
        res.edge_kind = "RSur";
    } else if (FindTokenPrefixBoundaryIgnoreCase(display_name, "REdge:(") !=
               std::string_view::npos) {
        res.edge_kind = "REdge";
    } else if (FindTokenPrefixBoundaryIgnoreCase(display_name, "RSur:(") !=
               std::string_view::npos) {
        res.edge_kind = "RSur";
    }

    // 2) Independent Edge:( token (do not match Selection_REdge:()
    const std::size_t edge_pos = FindTokenPrefixBoundaryIgnoreCase(display_name, "Edge:(");
    if (edge_pos == std::string_view::npos) {
        return res;
    }
    const std::size_t open_pos = edge_pos + 5u;
    const std::size_t close_pos = FindMatchingParen(display_name, open_pos);
    const std::string_view content = (close_pos == std::string_view::npos)
        ? display_name.substr(open_pos + 1u)
        : display_name.substr(open_pos + 1u, close_pos - open_pos - 1u);

    int depth = 0;
    std::size_t i = 0u;
    while (i < content.size()) {
        const char ch = content[i];
        if (ch == '(') {
            ++depth;
            ++i;
            continue;
        }
        if (ch == ')') {
            --depth;
            ++i;
            continue;
        }
        if (depth == 0 && i + 6u <= content.size() && content.substr(i, 6u) == "Face:(") {
            const std::size_t f_open = i + 5u;
            const std::size_t f_close = FindMatchingParen(content, f_open);
            if (f_close == std::string_view::npos) {
                break;
            }
            const std::string_view frag = content.substr(i, f_close - i + 1u);
            res.faces.emplace_back(frag);
            res.face_keys.push_back(ExtractFaceKeyLocal(frag));
            i = f_close + 1u;
            continue;
        }
        ++i;
    }
    return res;
}

bool IsSketchLikeFeatureName(std::string_view name) noexcept {
    static constexpr std::string_view kPrefixes[] = {
        "Sketch", "Profile", "Axis", "Plane", "Point", "Line"
    };
    for (std::string_view p : kPrefixes) {
        if (name.size() >= p.size() && EqualsIgnoreCaseAscii(name.substr(0u, p.size()), p)) {
            if (name.size() == p.size() || !IsIdentChar(name[p.size()])) {
                return true;
            }
        }
    }
    return false;
}

BRepFeatureCandidates ExtractBRepFeatureCandidatesLocal(std::string_view display_name) {
    BRepFeatureCandidates res;
    if (display_name.empty()) {
        return res;
    }

    std::string_view tail;
    if (const std::size_t edge_pos = FindTokenPrefixBoundaryIgnoreCase(display_name, "Edge:(");
        edge_pos != std::string_view::npos) {
        const std::size_t close_pos = FindMatchingParen(display_name, edge_pos + 5u);
        if (close_pos != std::string_view::npos) {
            tail = display_name.substr(close_pos + 1u);
        }
    }
    if (tail.empty()) {
        if (const std::size_t face_pos = FindTokenPrefixBoundaryIgnoreCase(display_name, "Face:(");
            face_pos != std::string_view::npos) {
            const std::size_t close_pos = FindMatchingParen(display_name, face_pos + 5u);
            if (close_pos != std::string_view::npos) {
                tail = display_name.substr(close_pos + 1u);
            }
        }
    }

    // Match ;([^;()\s]+)_ResultOUT(?=;|\)|$)
    if (!tail.empty()) {
        constexpr std::string_view kResultSuffix = "_ResultOUT";
        std::size_t pos = 0u;
        while ((pos = tail.find(';', pos)) != std::string_view::npos) {
            std::size_t tok_start = pos + 1u;
            std::size_t tok_end = tok_start;
            while (tok_end < tail.size() &&
                   tail[tok_end] != ';' &&
                   tail[tok_end] != '(' &&
                   tail[tok_end] != ')' &&
                   !IsAsciiSpace(tail[tok_end])) {
                ++tok_end;
            }
            const bool valid_after =
                (tok_end == tail.size() || tail[tok_end] == ';' || tail[tok_end] == ')');
            const std::string_view tok = tail.substr(tok_start, tok_end - tok_start);
            if (valid_after && tok.size() > kResultSuffix.size() &&
                EndsWithIgnoreCaseAscii(tok, kResultSuffix)) {
                const std::string_view feat =
                    TrimAscii(tok.substr(0u, tok.size() - kResultSuffix.size()));
                if (!feat.empty()) {
                    res.result_feat.assign(feat);
                    res.result_tag = res.result_feat + "_ResultOUT";
                    break;
                }
            }
            pos = tok_start;
        }
    }

    // Scan Brp:(\s*([^;()\s]+)
    std::vector<std::string> non_sketch;
    std::vector<std::string> sketch_like;
    std::unordered_set<std::string> seen;
    constexpr std::string_view kBrpPrefix = "Brp:(";
    constexpr std::string_view kResultSuffix = "_ResultOUT";
    std::size_t pos = 0u;
    while ((pos = FindIgnoreCaseAscii(display_name, kBrpPrefix, pos)) != std::string_view::npos) {
        std::size_t i = pos + kBrpPrefix.size();
        pos += 1u;
        while (i < display_name.size() && IsAsciiSpace(display_name[i])) {
            ++i;
        }
        std::size_t end = i;
        while (end < display_name.size() &&
               display_name[end] != ';' &&
               display_name[end] != '(' &&
               display_name[end] != ')' &&
               !IsAsciiSpace(display_name[end])) {
            ++end;
        }
        std::string_view fname = TrimAscii(display_name.substr(i, end - i));
        if (fname.size() >= kResultSuffix.size() &&
            EndsWithIgnoreCaseAscii(fname, kResultSuffix)) {
            fname = fname.substr(0u, fname.size() - kResultSuffix.size());
        }
        if (fname.empty()) {
            continue;
        }
        std::string fname_str(fname);
        if (!seen.insert(fname_str).second) {
            continue;
        }
        if (IsSketchLikeFeatureName(fname_str)) {
            sketch_like.push_back(std::move(fname_str));
        } else {
            non_sketch.push_back(std::move(fname_str));
        }
    }
    res.brp_features.reserve(non_sketch.size() + sketch_like.size());
    for (auto& f : non_sketch) {
        res.brp_features.push_back(std::move(f));
    }
    for (auto& f : sketch_like) {
        res.brp_features.push_back(std::move(f));
    }
    return res;
}

// ============================================================================
// UTF-8 <-> UTF-16 helpers
// ============================================================================

std::wstring Utf8ToWide(std::string_view utf8) {
    if (utf8.empty()) {
        return {};
    }
    if (utf8.size() > static_cast<std::size_t>(std::numeric_limits<int>::max())) {
        return {};
    }
    const int needed = MultiByteToWideChar(
        CP_UTF8,
        0,
        utf8.data(),
        static_cast<int>(utf8.size()),
        nullptr,
        0
    );
    if (needed <= 0) {
        return {};
    }
    std::wstring out(static_cast<std::size_t>(needed), L'\0');
    const int written = MultiByteToWideChar(
        CP_UTF8,
        0,
        utf8.data(),
        static_cast<int>(utf8.size()),
        out.data(),
        needed
    );
    if (written != needed) {
        return {};
    }
    return out;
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
        nullptr
    );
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
        nullptr
    );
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

// ============================================================================
// COM RAII guards & IDispatch helpers
// ============================================================================

bool IsDisconnectHresult(HRESULT hr) noexcept {
    const std::uint32_t u = static_cast<std::uint32_t>(hr);
    return u == 0x80010108u || u == 0x800706BAu || u == 0x800401FDu;
}

class DispPtr {
public:
    DispPtr() noexcept = default;
    explicit DispPtr(IDispatch* ptr, bool add_ref = false) noexcept : ptr_(ptr) {
        if (add_ref && ptr_ != nullptr) {
            ptr_->AddRef();
        }
    }
    ~DispPtr() { Reset(); }

    DispPtr(const DispPtr& other) noexcept : ptr_(other.ptr_) {
        if (ptr_ != nullptr) {
            ptr_->AddRef();
        }
    }
    DispPtr& operator=(const DispPtr& other) noexcept {
        if (this != &other) {
            if (other.ptr_ != nullptr) {
                other.ptr_->AddRef();
            }
            Reset();
            ptr_ = other.ptr_;
        }
        return *this;
    }

    DispPtr(DispPtr&& other) noexcept : ptr_(other.ptr_) {
        other.ptr_ = nullptr;
    }
    DispPtr& operator=(DispPtr&& other) noexcept {
        if (this != &other) {
            Reset();
            ptr_ = other.ptr_;
            other.ptr_ = nullptr;
        }
        return *this;
    }

    IDispatch* Get() const noexcept { return ptr_; }
    explicit operator bool() const noexcept { return ptr_ != nullptr; }

    void Reset(IDispatch* ptr = nullptr, bool add_ref = false) noexcept {
        if (add_ref && ptr != nullptr) {
            ptr->AddRef();
        }
        if (ptr_ != nullptr) {
            ptr_->Release();
        }
        ptr_ = ptr;
    }

private:
    IDispatch* ptr_ = nullptr;
};

struct VariantGuard {
    VARIANT v;

    VariantGuard() noexcept { VariantInit(&v); }
    ~VariantGuard() { VariantClear(&v); }

    VariantGuard(const VariantGuard&) = delete;
    VariantGuard& operator=(const VariantGuard&) = delete;

    VARIANT* get() noexcept { return &v; }
};

class SafeArrayGuard {
public:
    explicit SafeArrayGuard(SAFEARRAY* sa = nullptr) noexcept : sa_(sa) {}
    ~SafeArrayGuard() { Reset(); }

    SafeArrayGuard(const SafeArrayGuard&) = delete;
    SafeArrayGuard& operator=(const SafeArrayGuard&) = delete;

    SAFEARRAY* get() const noexcept { return sa_; }
    void Reset(SAFEARRAY* sa = nullptr) noexcept {
        if (sa_ != nullptr && sa_ != sa) {
            SafeArrayDestroy(sa_);
        }
        sa_ = sa;
    }

private:
    SAFEARRAY* sa_ = nullptr;
};

class SafeArrayAccessGuard {
public:
    explicit SafeArrayAccessGuard(SAFEARRAY* sa) noexcept : sa_(sa) {
        if (sa_ != nullptr) {
            locked_ = SUCCEEDED(SafeArrayAccessData(sa_, &data_));
        }
    }
    ~SafeArrayAccessGuard() {
        if (locked_ && sa_ != nullptr) {
            SafeArrayUnaccessData(sa_);
        }
    }

    SafeArrayAccessGuard(const SafeArrayAccessGuard&) = delete;
    SafeArrayAccessGuard& operator=(const SafeArrayAccessGuard&) = delete;

    bool Locked() const noexcept { return locked_; }
    const void* Data() const noexcept { return data_; }

private:
    SAFEARRAY* sa_ = nullptr;
    void* data_ = nullptr;
    bool locked_ = false;
};

struct ExcepInfoGuard {
    EXCEPINFO excep{};

    ExcepInfoGuard() noexcept = default;
    ~ExcepInfoGuard() {
        if (excep.bstrSource != nullptr) {
            SysFreeString(excep.bstrSource);
        }
        if (excep.bstrDescription != nullptr) {
            SysFreeString(excep.bstrDescription);
        }
        if (excep.bstrHelpFile != nullptr) {
            SysFreeString(excep.bstrHelpFile);
        }
    }

    ExcepInfoGuard(const ExcepInfoGuard&) = delete;
    ExcepInfoGuard& operator=(const ExcepInfoGuard&) = delete;
};

std::uint64_t GetComIdentity(IDispatch* disp) noexcept {
    if (disp == nullptr) {
        return 0u;
    }
    void* raw_unk = nullptr;
    if (SUCCEEDED(disp->QueryInterface(IID_IUnknown, &raw_unk)) && raw_unk != nullptr) {
        auto* unk = static_cast<IUnknown*>(raw_unk);
        const auto id = static_cast<std::uint64_t>(reinterpret_cast<std::uintptr_t>(unk));
        unk->Release();
        return id;
    }
    return static_cast<std::uint64_t>(reinterpret_cast<std::uintptr_t>(disp));
}

bool ResolveDispId(IDispatch* obj, const wchar_t* name, DISPID& out_id, HRESULT* out_hr = nullptr) {
    out_id = DISPID_UNKNOWN;
    if (obj == nullptr || name == nullptr) {
        if (out_hr != nullptr) {
            *out_hr = E_POINTER;
        }
        return false;
    }
    LPOLESTR name_ptr = const_cast<LPOLESTR>(name);
    const HRESULT hr = obj->GetIDsOfNames(IID_NULL, &name_ptr, 1u, LOCALE_USER_DEFAULT, &out_id);
    if (out_hr != nullptr) {
        *out_hr = hr;
    }
    return SUCCEEDED(hr) && out_id != DISPID_UNKNOWN;
}

bool Invoke0(
    IDispatch* obj,
    const wchar_t* name,
    VARIANT& out_result,
    HRESULT* out_hr = nullptr,
    WORD flags = DISPATCH_PROPERTYGET | DISPATCH_METHOD
) {
    DISPID dispid = DISPID_UNKNOWN;
    if (!ResolveDispId(obj, name, dispid, out_hr)) {
        return false;
    }
    DISPPARAMS params{};
    ExcepInfoGuard excep;
    UINT arg_err = 0u;
    const HRESULT hr = obj->Invoke(
        dispid,
        IID_NULL,
        LOCALE_USER_DEFAULT,
        flags,
        &params,
        &out_result,
        &excep.excep,
        &arg_err
    );
    if (out_hr != nullptr) {
        *out_hr = hr;
    }
    return SUCCEEDED(hr);
}

bool Invoke1(
    IDispatch* obj,
    const wchar_t* name,
    VARIANT& arg0,
    VARIANT* out_result,
    HRESULT* out_hr = nullptr,
    WORD flags = DISPATCH_METHOD | DISPATCH_PROPERTYGET
) {
    DISPID dispid = DISPID_UNKNOWN;
    if (!ResolveDispId(obj, name, dispid, out_hr)) {
        return false;
    }
    DISPPARAMS params{};
    params.rgvarg = &arg0;
    params.cArgs = 1u;
    ExcepInfoGuard excep;
    UINT arg_err = 0u;
    const HRESULT hr = obj->Invoke(
        dispid,
        IID_NULL,
        LOCALE_USER_DEFAULT,
        flags,
        &params,
        out_result,
        &excep.excep,
        &arg_err
    );
    if (out_hr != nullptr) {
        *out_hr = hr;
    }
    return SUCCEEDED(hr);
}

bool Invoke2(
    IDispatch* obj,
    const wchar_t* name,
    const VARIANT& first_arg,
    const VARIANT& second_arg,
    VARIANT* out_result,
    HRESULT* out_hr = nullptr
) {
    DISPID dispid = DISPID_UNKNOWN;
    if (!ResolveDispId(obj, name, dispid, out_hr)) {
        return false;
    }
    // IDispatch::Invoke takes arguments in reverse order.
    VARIANT args[2]{second_arg, first_arg};
    DISPPARAMS params{};
    params.rgvarg = args;
    params.cArgs = 2u;
    ExcepInfoGuard excep;
    UINT arg_err = 0u;
    const HRESULT hr = obj->Invoke(
        dispid,
        IID_NULL,
        LOCALE_USER_DEFAULT,
        DISPATCH_METHOD,
        &params,
        out_result,
        &excep.excep,
        &arg_err
    );
    if (out_hr != nullptr) {
        *out_hr = hr;
    }
    return SUCCEEDED(hr);
}

bool PutPropBool(IDispatch* obj, const wchar_t* name, bool value, HRESULT* out_hr = nullptr) {
    DISPID dispid = DISPID_UNKNOWN;
    if (!ResolveDispId(obj, name, dispid, out_hr)) {
        return false;
    }
    VARIANT arg;
    VariantInit(&arg);
    arg.vt = VT_BOOL;
    arg.boolVal = value ? VARIANT_TRUE : VARIANT_FALSE;
    DISPID put_id = DISPID_PROPERTYPUT;
    DISPPARAMS params{};
    params.rgvarg = &arg;
    params.cArgs = 1u;
    params.rgdispidNamedArgs = &put_id;
    params.cNamedArgs = 1u;
    ExcepInfoGuard excep;
    UINT arg_err = 0u;
    const HRESULT hr = obj->Invoke(
        dispid,
        IID_NULL,
        LOCALE_USER_DEFAULT,
        DISPATCH_PROPERTYPUT,
        &params,
        nullptr,
        &excep.excep,
        &arg_err
    );
    if (out_hr != nullptr) {
        *out_hr = hr;
    }
    return SUCCEEDED(hr);
}

DispPtr VariantToDisp(const VARIANT& v) {
    if (v.vt == VT_DISPATCH && v.pdispVal != nullptr) {
        return DispPtr(v.pdispVal, true);
    }
    if (v.vt == (VT_BYREF | VT_DISPATCH) && v.ppdispVal != nullptr && *v.ppdispVal != nullptr) {
        return DispPtr(*v.ppdispVal, true);
    }
    if (v.vt == VT_UNKNOWN && v.punkVal != nullptr) {
        void* raw = nullptr;
        if (SUCCEEDED(v.punkVal->QueryInterface(IID_IDispatch, &raw)) && raw != nullptr) {
            return DispPtr(static_cast<IDispatch*>(raw), false);
        }
    }
    if (v.vt == (VT_BYREF | VT_UNKNOWN) && v.ppunkVal != nullptr && *v.ppunkVal != nullptr) {
        void* raw = nullptr;
        if (SUCCEEDED((*v.ppunkVal)->QueryInterface(IID_IDispatch, &raw)) && raw != nullptr) {
            return DispPtr(static_cast<IDispatch*>(raw), false);
        }
    }
    if (v.vt == (VT_BYREF | VT_VARIANT) && v.pvarVal != nullptr) {
        return VariantToDisp(*v.pvarVal);
    }
    return {};
}

bool VariantToDouble(const VARIANT& raw, double& out) noexcept {
    const VARIANT* vp = &raw;
    if (vp->vt == (VT_BYREF | VT_VARIANT) && vp->pvarVal != nullptr) {
        vp = vp->pvarVal;
    }
    switch (vp->vt) {
    case VT_R8:
        out = vp->dblVal;
        return std::isfinite(out);
    case VT_R4:
        out = static_cast<double>(vp->fltVal);
        return std::isfinite(out);
    case VT_I4:
        out = static_cast<double>(vp->lVal);
        return true;
    case VT_I2:
        out = static_cast<double>(vp->iVal);
        return true;
    case VT_UI4:
        out = static_cast<double>(vp->ulVal);
        return true;
    case VT_UI2:
        out = static_cast<double>(vp->uiVal);
        return true;
    case VT_INT:
        out = static_cast<double>(vp->intVal);
        return true;
    case VT_UINT:
        out = static_cast<double>(vp->uintVal);
        return true;
    case VT_I8:
        out = static_cast<double>(vp->llVal);
        return true;
    case VT_UI8:
        out = static_cast<double>(vp->ullVal);
        return true;
    case VT_I1:
        out = static_cast<double>(vp->cVal);
        return true;
    case VT_UI1:
        out = static_cast<double>(vp->bVal);
        return true;
    case VT_BOOL:
        out = (vp->boolVal != VARIANT_FALSE) ? 1.0 : 0.0;
        return true;
    case VT_BYREF | VT_R8:
        if (vp->pdblVal != nullptr) {
            out = *vp->pdblVal;
            return std::isfinite(out);
        }
        return false;
    case VT_BYREF | VT_R4:
        if (vp->pfltVal != nullptr) {
            out = static_cast<double>(*vp->pfltVal);
            return std::isfinite(out);
        }
        return false;
    case VT_BYREF | VT_I4:
        if (vp->plVal != nullptr) {
            out = static_cast<double>(*vp->plVal);
            return true;
        }
        return false;
    case VT_EMPTY:
    case VT_NULL:
        out = 0.0;
        return false;
    default:
        break;
    }

    if (vp->vt == VT_DISPATCH && vp->pdispVal != nullptr) {
        VariantGuard inner;
        if (Invoke0(vp->pdispVal, L"Value", inner.v)) {
            return VariantToDouble(inner.v, out);
        }
        return false;
    }

    VariantGuard converted;
    if (SUCCEEDED(VariantChangeType(converted.get(), const_cast<VARIANT*>(vp), 0, VT_R8)) &&
        converted.v.vt == VT_R8) {
        out = converted.v.dblVal;
        return std::isfinite(out);
    }
    return false;
}

std::string VariantToUtf8(const VARIANT& raw) {
    const VARIANT* vp = &raw;
    if (vp->vt == (VT_BYREF | VT_VARIANT) && vp->pvarVal != nullptr) {
        vp = vp->pvarVal;
    }
    if (vp->vt == VT_EMPTY || vp->vt == VT_NULL) {
        return {};
    }
    if (vp->vt == VT_BSTR) {
        return BstrToUtf8(vp->bstrVal);
    }
    if (vp->vt == (VT_BYREF | VT_BSTR) && vp->pbstrVal != nullptr) {
        return BstrToUtf8(*vp->pbstrVal);
    }
    if (vp->vt == VT_DISPATCH && vp->pdispVal != nullptr) {
        VariantGuard inner;
        if (Invoke0(vp->pdispVal, L"Value", inner.v) && inner.v.vt != VT_DISPATCH) {
            return VariantToUtf8(inner.v);
        }
        return {};
    }
    VariantGuard converted;
    if (SUCCEEDED(VariantChangeType(converted.get(), const_cast<VARIANT*>(vp), 0, VT_BSTR)) &&
        converted.v.vt == VT_BSTR) {
        return BstrToUtf8(converted.v.bstrVal);
    }
    return {};
}

DispPtr GetPropDisp(IDispatch* obj, const wchar_t* name, HRESULT* out_hr = nullptr) {
    VariantGuard res;
    if (!Invoke0(obj, name, res.v, out_hr)) {
        return {};
    }
    return VariantToDisp(res.v);
}

std::string GetPropStr(IDispatch* obj, const wchar_t* name, HRESULT* out_hr = nullptr) {
    VariantGuard res;
    if (!Invoke0(obj, name, res.v, out_hr)) {
        return {};
    }
    return VariantToUtf8(res.v);
}

bool GetPropBool(IDispatch* obj, const wchar_t* name, bool default_val) {
    VariantGuard res;
    if (!Invoke0(obj, name, res.v)) {
        return default_val;
    }
    if (res.v.vt == VT_BOOL) {
        return res.v.boolVal != VARIANT_FALSE;
    }
    double num = 0.0;
    if (VariantToDouble(res.v, num)) {
        return num != 0.0;
    }
    return default_val;
}

bool GetPropInt(IDispatch* obj, const wchar_t* name, int& out_val) {
    VariantGuard res;
    if (!Invoke0(obj, name, res.v)) {
        return false;
    }
    double num = 0.0;
    if (!VariantToDouble(res.v, num)) {
        return false;
    }
    out_val = static_cast<int>(std::floor(num));
    return true;
}

bool GetPropDouble(IDispatch* obj, const wchar_t* name, double& out_val) {
    VariantGuard res;
    if (!Invoke0(obj, name, res.v)) {
        return false;
    }
    return VariantToDouble(res.v, out_val);
}

DispPtr Invoke1StrDisp(IDispatch* obj, const wchar_t* name, std::string_view arg_utf8) {
    const std::wstring wide = Utf8ToWide(arg_utf8);
    if (wide.size() > static_cast<std::size_t>(std::numeric_limits<UINT>::max())) {
        return {};
    }
    BSTR bstr = SysAllocStringLen(wide.data(), static_cast<UINT>(wide.size()));
    if (bstr == nullptr) {
        return {};
    }
    VariantGuard arg;
    arg.v.vt = VT_BSTR;
    arg.v.bstrVal = bstr;
    VariantGuard res;
    if (!Invoke1(obj, name, arg.v, res.get())) {
        return {};
    }
    return VariantToDisp(res.v);
}

bool Invoke1StrVoid(IDispatch* obj, const wchar_t* name, std::string_view arg_utf8) {
    const std::wstring wide = Utf8ToWide(arg_utf8);
    if (wide.size() > static_cast<std::size_t>(std::numeric_limits<UINT>::max())) {
        return false;
    }
    BSTR bstr = SysAllocStringLen(wide.data(), static_cast<UINT>(wide.size()));
    if (bstr == nullptr) {
        return false;
    }
    VariantGuard arg;
    arg.v.vt = VT_BSTR;
    arg.v.bstrVal = bstr;
    VariantGuard res;
    return Invoke1(obj, name, arg.v, res.get(), nullptr, DISPATCH_METHOD);
}

DispPtr Invoke1IntDisp(IDispatch* obj, const wchar_t* name, int idx) {
    VariantGuard arg;
    arg.v.vt = VT_I4;
    arg.v.lVal = static_cast<LONG>(idx);
    VariantGuard res;
    if (!Invoke1(obj, name, arg.v, res.get())) {
        return {};
    }
    return VariantToDisp(res.v);
}

DispPtr Invoke1DispDisp(IDispatch* obj, const wchar_t* name, IDispatch* arg_obj) {
    if (arg_obj == nullptr) {
        return {};
    }
    VariantGuard arg;
    arg.v.vt = VT_DISPATCH;
    arg.v.pdispVal = arg_obj;
    arg_obj->AddRef();
    VariantGuard res;
    if (!Invoke1(obj, name, arg.v, res.get())) {
        return {};
    }
    return VariantToDisp(res.v);
}

bool Invoke1DispVoid(IDispatch* obj, const wchar_t* name, IDispatch* arg_obj) {
    if (arg_obj == nullptr) {
        return false;
    }
    VariantGuard arg;
    arg.v.vt = VT_DISPATCH;
    arg.v.pdispVal = arg_obj;
    arg_obj->AddRef();
    VariantGuard res;
    return Invoke1(obj, name, arg.v, res.get(), nullptr, DISPATCH_METHOD);
}

bool Invoke0Void(IDispatch* obj, const wchar_t* name) {
    VariantGuard res;
    return Invoke0(obj, name, res.v, nullptr, DISPATCH_METHOD);
}

std::vector<double> InvokeDoubleArray(
    IDispatch* obj,
    const wchar_t* method_name,
    std::size_t alloc_len,
    std::size_t min_len = 0u
) {
    if (obj == nullptr || alloc_len == 0u) {
        return {};
    }
    DISPID dispid = DISPID_UNKNOWN;
    if (!ResolveDispId(obj, method_name, dispid)) {
        return {};
    }
    const std::size_t need = (min_len > 0u) ? min_len : alloc_len;

    // A) CATIA V5 IDispatch standard: VT_BYREF | VT_ARRAY | VT_VARIANT
    {
        SAFEARRAY* psa = SafeArrayCreateVector(VT_VARIANT, 0, static_cast<ULONG>(alloc_len));
        if (psa != nullptr) {
            VARIANT arg;
            VariantInit(&arg);
            arg.vt = static_cast<VARTYPE>(VT_BYREF | VT_ARRAY | VT_VARIANT);
            arg.pparray = &psa;
            DISPPARAMS params{};
            params.rgvarg = &arg;
            params.cArgs = 1u;
            VariantGuard ret;
            ExcepInfoGuard excep;
            UINT arg_err = 0u;
            const HRESULT hr = obj->Invoke(
                dispid,
                IID_NULL,
                LOCALE_USER_DEFAULT,
                DISPATCH_METHOD,
                &params,
                ret.get(),
                &excep.excep,
                &arg_err
            );
            SafeArrayGuard guard(psa);
            if (SUCCEEDED(hr) && psa != nullptr) {
                std::vector<double> out;
                if (ExtractSafeArrayDoubles(psa, out) && out.size() >= need) {
                    return out;
                }
            }
        }
    }

    // B) Fallback: VT_BYREF | VT_ARRAY | VT_R8
    {
        SAFEARRAY* psa = SafeArrayCreateVector(VT_R8, 0, static_cast<ULONG>(alloc_len));
        if (psa != nullptr) {
            VARIANT arg;
            VariantInit(&arg);
            arg.vt = static_cast<VARTYPE>(VT_BYREF | VT_ARRAY | VT_R8);
            arg.pparray = &psa;
            DISPPARAMS params{};
            params.rgvarg = &arg;
            params.cArgs = 1u;
            VariantGuard ret;
            ExcepInfoGuard excep;
            UINT arg_err = 0u;
            const HRESULT hr = obj->Invoke(
                dispid,
                IID_NULL,
                LOCALE_USER_DEFAULT,
                DISPATCH_METHOD,
                &params,
                ret.get(),
                &excep.excep,
                &arg_err
            );
            SafeArrayGuard guard(psa);
            if (SUCCEEDED(hr) && psa != nullptr) {
                std::vector<double> out;
                if (ExtractSafeArrayDoubles(psa, out) && out.size() >= need) {
                    return out;
                }
            }
        }
    }

    // C) Fallback: direct no-arg SAFEARRAY return
    {
        DISPPARAMS params{};
        VariantGuard ret;
        ExcepInfoGuard excep;
        UINT arg_err = 0u;
        const HRESULT hr = obj->Invoke(
            dispid,
            IID_NULL,
            LOCALE_USER_DEFAULT,
            DISPATCH_METHOD | DISPATCH_PROPERTYGET,
            &params,
            ret.get(),
            &excep.excep,
            &arg_err
        );
        if (SUCCEEDED(hr) && (ret.v.vt & VT_ARRAY) != 0) {
            SAFEARRAY* psa = (ret.v.vt & VT_BYREF) != 0
                ? (ret.v.pparray != nullptr ? *ret.v.pparray : nullptr)
                : ret.v.parray;
            std::vector<double> out;
            if (psa != nullptr && ExtractSafeArrayDoubles(psa, out) && out.size() >= need) {
                return out;
            }
        }
    }

    return {};
}

// ============================================================================
// CATIA Selection / B-Rep / Solid Body Ownership helpers (STA thread only)
// ============================================================================

std::vector<std::string> DefaultEdgeQueries() {
    return {
        "Topology.Edge,sel",
        "CATSearch.Topology.Edge,sel",
        "'Topology'.'Edge',sel",
        "'拓扑'.'边线',sel"
    };
}

std::vector<std::string> DefaultFaceQueries() {
    return {
        "Topology.Face,sel",
        "CATSearch.Topology.Face,sel",
        "'Topology'.'Face',sel",
        "'拓扑'.'面',sel"
    };
}

std::vector<std::string> SanitizeScopedQueries(
    const std::vector<std::string>& input,
    const std::vector<std::string>& defaults
) {
    if (input.empty()) {
        return defaults;
    }
    std::vector<std::string> out;
    out.reserve(input.size());
    for (const std::string& raw : input) {
        const std::string_view trimmed = TrimAscii(raw);
        if (!trimmed.empty() && EndsWithIgnoreCaseAscii(trimmed, ",sel")) {
            out.emplace_back(trimmed);
        }
    }
    return out.empty() ? defaults : out;
}

int ReadSelectionCount(IDispatch* sel, bool& out_use_v2) {
    out_use_v2 = false;
    int cnt = 0;
    if (GetPropInt(sel, L"Count2", cnt)) {
        out_use_v2 = true;
        return std::max(0, cnt);
    }
    if (GetPropInt(sel, L"Count", cnt)) {
        return std::max(0, cnt);
    }
    return 0;
}

DispPtr ReadSelectionItem(IDispatch* sel, int idx, bool use_v2) {
    if (use_v2) {
        if (DispPtr it = Invoke1IntDisp(sel, L"Item2", idx)) {
            return it;
        }
    }
    return Invoke1IntDisp(sel, L"Item", idx);
}

std::string ReadDisplayName(IDispatch* item, IDispatch* val, IDispatch* ref) {
    IDispatch* candidates[3] = {ref, val, item};
    for (IDispatch* obj : candidates) {
        if (obj == nullptr) {
            continue;
        }
        std::string dn = GetPropStr(obj, L"DisplayName");
        if (!TrimAscii(dn).empty()) {
            return dn;
        }
    }
    for (IDispatch* obj : candidates) {
        if (obj == nullptr) {
            continue;
        }
        std::string nm = GetPropStr(obj, L"Name");
        if (!TrimAscii(nm).empty()) {
            return nm;
        }
    }
    return {};
}

std::string ObjName(IDispatch* obj) {
    if (obj == nullptr) {
        return {};
    }
    return std::string(TrimAscii(GetPropStr(obj, L"Name")));
}

std::string ObjTypeName(IDispatch* obj) {
    if (obj == nullptr) {
        return {};
    }
    std::string tn = std::string(TrimAscii(GetPropStr(obj, L"TypeName")));
    if (!tn.empty()) {
        return tn;
    }
    return std::string(TrimAscii(GetPropStr(obj, L"Type")));
}

bool ObjInBooleanOperation(IDispatch* obj) {
    if (obj == nullptr) {
        return false;
    }
    return GetPropBool(obj, L"InBooleanOperation", false);
}

struct SolidBodyEntry {
    DispPtr disp;
    std::uint64_t com_id = 0u;
    std::string name;
    std::string lower_name;
};

// Strictly collects ONLY part.Bodies (solid bodies). NEVER touches part.HybridBodies.
std::vector<SolidBodyEntry> CollectSolidBodies(IDispatch* part) {
    std::vector<SolidBodyEntry> out;
    if (part == nullptr) {
        return out;
    }
    DispPtr coll = GetPropDisp(part, L"Bodies");
    if (!coll) {
        return out;
    }
    int cnt = 0;
    if (!GetPropInt(coll.Get(), L"Count", cnt) || cnt <= 0 || cnt > 4096) {
        return out;
    }
    out.reserve(static_cast<std::size_t>(cnt));
    for (int i = 1; i <= cnt; ++i) {
        DispPtr b = Invoke1IntDisp(coll.Get(), L"Item", i);
        if (!b) {
            continue;
        }
        SolidBodyEntry entry;
        entry.com_id = GetComIdentity(b.Get());
        entry.name = ObjName(b.Get());
        entry.lower_name = ToLowerAscii(entry.name);
        entry.disp = std::move(b);
        out.push_back(std::move(entry));
    }
    return out;
}

const SolidBodyEntry* MatchSolidBodyByObj(
    IDispatch* obj,
    const std::vector<SolidBodyEntry>& bodies
) {
    if (obj == nullptr || bodies.empty()) {
        return nullptr;
    }
    const std::uint64_t id = GetComIdentity(obj);
    if (id != 0u) {
        for (const SolidBodyEntry& b : bodies) {
            if (b.com_id != 0u && b.com_id == id) {
                return &b;
            }
        }
    }
    const std::string cn = ObjName(obj);
    if (!cn.empty()) {
        const std::string lcn = ToLowerAscii(cn);
        for (const SolidBodyEntry& b : bodies) {
            if (!b.lower_name.empty() && b.lower_name == lcn) {
                return &b;
            }
        }
    }
    return nullptr;
}

const SolidBodyEntry* FindSolidBodyByName(
    std::string_view key,
    const std::vector<SolidBodyEntry>& bodies
) {
    const std::string_view trimmed = TrimAscii(key);
    if (trimmed.empty()) {
        return nullptr;
    }
    const std::string lk = ToLowerAscii(trimmed);
    for (const SolidBodyEntry& b : bodies) {
        if (!b.name.empty() && (b.name == trimmed || b.lower_name == lk)) {
            return &b;
        }
    }
    return nullptr;
}

DispPtr FindSolidBodyDirect(IDispatch* part, std::string_view key) {
    const std::string_view trimmed = TrimAscii(key);
    if (part == nullptr || trimmed.empty()) {
        return {};
    }
    DispPtr coll = GetPropDisp(part, L"Bodies");
    if (!coll) {
        return {};
    }
    if (DispPtr b = Invoke1StrDisp(coll.Get(), L"Item", trimmed)) {
        return b;
    }
    const std::vector<SolidBodyEntry> bodies = CollectSolidBodies(part);
    if (const SolidBodyEntry* matched = FindSolidBodyByName(trimmed, bodies)) {
        return matched->disp;
    }
    return {};
}

struct TopLevelBodyMatch {
    DispPtr obj;
    std::string name;
};

TopLevelBodyMatch ClimbToTopLevelBody(
    std::uint64_t part_id,
    IDispatch* start_obj,
    const std::vector<SolidBodyEntry>& bodies
) {
    TopLevelBodyMatch result;
    if (start_obj == nullptr) {
        return result;
    }
    std::unordered_set<std::uint64_t> seen;
    DispPtr cur(start_obj, true);
    DispPtr best_body;
    std::string best_name;

    for (int depth = 0; cur && depth < 24; ++depth) {
        const std::uint64_t id = GetComIdentity(cur.Get());
        if (id != 0u) {
            if (!seen.insert(id).second) {
                break;
            }
            if (part_id != 0u && id == part_id) {
                break;
            }
        }
        const std::string tn = ObjTypeName(cur.Get());
        if (EqualsIgnoreCaseAscii(tn, "Part") ||
            EqualsIgnoreCaseAscii(tn, "PartDocument") ||
            EqualsIgnoreCaseAscii(tn, "Application")) {
            break;
        }

        const SolidBodyEntry* matched_b = MatchSolidBodyByObj(cur.Get(), bodies);
        const bool is_body = (matched_b != nullptr) || EqualsIgnoreCaseAscii(tn, "Body");
        if (is_body) {
            DispPtr node = (matched_b != nullptr) ? matched_b->disp : cur;
            bool in_bool = ObjInBooleanOperation(node.Get());
            if (!in_bool && matched_b != nullptr && node.Get() != cur.Get()) {
                in_bool = ObjInBooleanOperation(cur.Get());
            }
            best_body = node;
            best_name = (matched_b != nullptr && !matched_b->name.empty())
                ? matched_b->name
                : ObjName(cur.Get());
            if (!in_bool && matched_b != nullptr) {
                result.obj = matched_b->disp;
                result.name = best_name;
                return result;
            }
        }

        DispPtr nxt = GetPropDisp(cur.Get(), L"Parent");
        if (!nxt) {
            break;
        }
        cur = std::move(nxt);
    }

    if (best_body) {
        result.obj = std::move(best_body);
        result.name = best_name.empty() ? ObjName(result.obj.Get()) : best_name;
    }
    return result;
}

struct ResolvedSolidBody {
    bool resolved = false;
    DispPtr obj;
    std::string name;
    std::string result_tag;
    DispPtr result_feat_obj;
    std::string match_tier;
};

// 4-tier strict solid body resolution (NEVER touches HybridBodies, MainBody, or InWorkObject).
ResolvedSolidBody ResolveOwningSolidBody(
    IDispatch* part,
    IDispatch* val,
    IDispatch* ref,
    std::string_view dn,
    std::string_view body_key_hint = {}
) {
    ResolvedSolidBody out;
    if (part == nullptr) {
        return out;
    }
    std::string d(dn);
    if (d.empty()) {
        d = ReadDisplayName(nullptr, val, ref);
    }
    const BRepFeatureCandidates cand = ExtractBRepFeatureCandidatesLocal(d);
    const std::vector<SolidBodyEntry> bodies = CollectSolidBodies(part);
    const std::uint64_t part_id = GetComIdentity(part);

    // Tier 1: Outer <Feat>_ResultOUT -> FindObjectByName -> .Parent climb
    if (!cand.result_feat.empty()) {
        if (DispPtr feat = Invoke1StrDisp(part, L"FindObjectByName", cand.result_feat)) {
            TopLevelBodyMatch top = ClimbToTopLevelBody(part_id, feat.Get(), bodies);
            if (top.obj && !top.name.empty()) {
                out.resolved = true;
                out.obj = std::move(top.obj);
                out.name = std::move(top.name);
                out.result_tag = cand.result_tag;
                out.result_feat_obj = std::move(feat);
                out.match_tier = "result_out";
                return out;
            }
        }
    }

    // Tier 2: Inner Brp:(<Feat>;...) -> FindObjectByName -> .Parent climb
    for (const std::string& fname : cand.brp_features) {
        if (fname.empty()) {
            continue;
        }
        if (DispPtr feat = Invoke1StrDisp(part, L"FindObjectByName", fname)) {
            TopLevelBodyMatch top = ClimbToTopLevelBody(part_id, feat.Get(), bodies);
            if (top.obj && !top.name.empty()) {
                out.resolved = true;
                out.obj = std::move(top.obj);
                out.name = std::move(top.name);
                out.result_tag = cand.result_tag;
                out.result_feat_obj = std::move(feat);
                out.match_tier = "brp_feature";
                return out;
            }
        }
    }

    // Tier 3: COM .Parent climb (val / ref) against part.Bodies
    IDispatch* starts[2] = {val, ref};
    for (IDispatch* start : starts) {
        if (start == nullptr) {
            continue;
        }
        TopLevelBodyMatch top = ClimbToTopLevelBody(part_id, start, bodies);
        if (top.obj && !top.name.empty()) {
            out.resolved = true;
            out.obj = std::move(top.obj);
            out.name = std::move(top.name);
            out.result_tag = cand.result_tag;
            out.match_tier = "com_parent";
            return out;
        }
    }

    // Tier 3b: Previously resolved solid body_key hint (strictly verified in part.Bodies)
    if (!body_key_hint.empty()) {
        if (const SolidBodyEntry* hinted = FindSolidBodyByName(body_key_hint, bodies)) {
            out.resolved = true;
            out.obj = hinted->disp;
            out.name = hinted->name;
            out.result_tag = cand.result_tag;
            out.match_tier = "body_key_hint";
            return out;
        }
    }

    // Tier 4: Strict single-body fallback ONLY when part.Bodies.Count == 1
    if (bodies.size() == 1u) {
        out.resolved = true;
        out.obj = bodies[0].disp;
        out.name = bodies[0].name;
        out.result_tag = cand.result_tag;
        out.match_tier = "single_body_fallback";
        return out;
    }

    // Multi-body ambiguous: refuse to guess MainBody / InWorkObject.
    return out;
}

std::vector<DispPtr> CaptureSelectionRefs(IDispatch* sel) {
    std::vector<DispPtr> refs;
    if (sel == nullptr) {
        return refs;
    }
    bool use_v2 = false;
    const int cnt = ReadSelectionCount(sel, use_v2);
    if (cnt <= 0) {
        return refs;
    }
    refs.reserve(static_cast<std::size_t>(cnt));
    for (int i = 1; i <= cnt; ++i) {
        DispPtr item = ReadSelectionItem(sel, i, use_v2);
        if (!item) {
            continue;
        }
        DispPtr ref = GetPropDisp(item.Get(), L"Reference");
        if (!ref) {
            ref = GetPropDisp(item.Get(), L"Value");
        }
        if (!ref) {
            ref = item;
        }
        refs.push_back(std::move(ref));
    }
    return refs;
}

void RestoreSelectionRefs(IDispatch* sel, const std::vector<DispPtr>& backup_refs) {
    if (sel == nullptr) {
        return;
    }
    Invoke0Void(sel, L"Clear");
    for (const DispPtr& ref : backup_refs) {
        if (ref) {
            Invoke1DispVoid(sel, L"Add", ref.Get());
        }
    }
}

DispPtr GetMeasurable(IDispatch* spa, IDispatch* ref, IDispatch* val) {
    if (spa == nullptr) {
        return {};
    }
    if (ref != nullptr) {
        if (DispPtr meas = Invoke1DispDisp(spa, L"GetMeasurable", ref)) {
            return meas;
        }
    }
    if (val != nullptr) {
        if (DispPtr meas = Invoke1DispDisp(spa, L"GetMeasurable", val)) {
            return meas;
        }
    }
    return {};
}

std::vector<double> MeasGetPointsOnCurve(IDispatch* meas) {
    std::vector<double> arr = InvokeDoubleArray(meas, L"GetPointsOnCurve", 9u, 9u);
    return PointsLookValid(arr) ? arr : std::vector<double>{};
}

std::vector<double> MeasGetDirection(IDispatch* meas, IDispatch* val) {
    if (val != nullptr) {
        std::vector<double> arr = InvokeDoubleArray(val, L"GetDirection", 3u, 3u);
        if (arr.size() >= 3u) {
            return arr;
        }
    }
    if (meas != nullptr) {
        std::vector<double> arr = InvokeDoubleArray(meas, L"GetDirection", 3u, 3u);
        if (arr.size() >= 3u) {
            return arr;
        }
    }
    return {};
}

EdgeRecord BuildBasicEdgeRecord(
    int idx,
    std::string_view dn,
    std::string_view body_key,
    std::string_view edge_type,
    std::string_view result_tag,
    std::uint64_t ref_token
) {
    const BRepParseResult parsed = ParseBRepDisplayNameLocal(dn);
    EdgeRecord rec;
    rec.index = idx;
    rec.display_name.assign(dn);
    rec.edge_kind = parsed.edge_kind;
    rec.edge_type.assign(edge_type);
    rec.body_key.assign(body_key);
    rec.result_tag.assign(result_tag);
    rec.faces = parsed.faces;
    rec.face_keys = parsed.face_keys;
    rec.ref_token = ref_token;
    return rec;
}

EdgeRecord MeasureEdgeRecord(
    IDispatch* spa,
    IDispatch* ref,
    IDispatch* val,
    int idx,
    std::string_view dn,
    std::string_view body_key,
    std::string_view edge_type,
    std::string_view result_tag
) {
    const std::uint64_t token = GetComIdentity(ref != nullptr ? ref : val);
    EdgeRecord rec = BuildBasicEdgeRecord(idx, dn, body_key, edge_type, result_tag, token);
    DispPtr meas = GetMeasurable(spa, ref, val);
    if (!meas) {
        return rec;
    }
    rec.measured = true;

    auto assign_points = [&](const std::vector<double>& pts) {
        if (!PointsLookValid(pts)) {
            return;
        }
        rec.start = Vec3{pts[0], pts[1], pts[2]};
        rec.mid = Vec3{pts[3], pts[4], pts[5]};
        rec.end = Vec3{pts[6], pts[7], pts[8]};
        rec.has_start = true;
        rec.has_mid = true;
        rec.has_end = true;
        rec.points_ok = true;
    };

    auto fill_line_geometry = [&]() {
        if (rec.points_ok) {
            const Vec3 u = VecNormalize(VecSub(rec.end, rec.start));
            if (VecLen(u) > kEps) {
                rec.dir = u;
                rec.has_dir = true;
            }
            const double d = VecDist(rec.start, rec.end);
            if (d > 0.0) {
                rec.len = d;
            }
        }
        if (!rec.points_ok || rec.len <= 0.0 || !rec.has_dir) {
            if (rec.len <= 0.0) {
                double length_val = 0.0;
                if (GetPropDouble(meas.Get(), L"Length", length_val) && length_val > 0.0) {
                    rec.len = length_val;
                }
            }
            const std::vector<double> dir_arr = MeasGetDirection(meas.Get(), val);
            if (dir_arr.size() >= 3u) {
                const Vec3 u2 = VecNormalize(Vec3{dir_arr[0], dir_arr[1], dir_arr[2]});
                if (VecLen(u2) > kEps) {
                    rec.dir = u2;
                    rec.has_dir = true;
                }
            }
            if (rec.len <= 0.0 && rec.points_ok) {
                const double dd = VecDist(rec.start, rec.end);
                if (dd > 0.0) {
                    rec.len = dd;
                }
            }
        }
    };

    // Fast path: RectilinearTriDimFeatEdge
    if (edge_type.find("Rectilinear") != std::string_view::npos) {
        rec.is_line = true;
        assign_points(MeasGetPointsOnCurve(meas.Get()));
        fill_line_geometry();
        return rec;
    }

    // General path
    int gn_int = -1;
    std::string gn_txt;
    {
        VariantGuard gn_var;
        if (Invoke0(meas.Get(), L"GeometryName", gn_var.v)) {
            double num = 0.0;
            if (VariantToDouble(gn_var.v, num)) {
                gn_int = static_cast<int>(std::floor(num));
            } else {
                gn_txt = ToLowerAscii(TrimAscii(VariantToUtf8(gn_var.v)));
            }
        }
    }
    if (gn_int == 10 || gn_txt == "line" || gn_txt.find("line") != std::string::npos) {
        rec.is_line = true;
    } else if (gn_int == 9 || gn_txt.find("circle") != std::string::npos) {
        rec.is_circle = true;
    }

    assign_points(MeasGetPointsOnCurve(meas.Get()));

    if (rec.is_line) {
        fill_line_geometry();
    } else if (rec.is_circle) {
        double length_val = 0.0;
        if (GetPropDouble(meas.Get(), L"Length", length_val)) {
            rec.len = length_val;
        }
        double radius_val = 0.0;
        if (GetPropDouble(meas.Get(), L"Radius", radius_val)) {
            rec.radius = radius_val;
        }
        const std::vector<double> axis_arr = InvokeDoubleArray(meas.Get(), L"GetAxis", 6u, 3u);
        if (axis_arr.size() >= 6u) {
            rec.center = Vec3{axis_arr[0], axis_arr[1], axis_arr[2]};
            rec.has_center = true;
            const Vec3 u = VecNormalize(Vec3{axis_arr[3], axis_arr[4], axis_arr[5]});
            if (VecLen(u) > kEps) {
                rec.axis = u;
                rec.has_axis = true;
            }
        } else if (axis_arr.size() >= 3u) {
            const Vec3 u = VecNormalize(Vec3{axis_arr[0], axis_arr[1], axis_arr[2]});
            if (VecLen(u) > kEps) {
                rec.axis = u;
                rec.has_axis = true;
            }
        }
    } else {
        double length_val = 0.0;
        if (GetPropDouble(meas.Get(), L"Length", length_val)) {
            rec.len = length_val;
        }
    }

    return rec;
}

FaceGeom MeasureFaceGeom(IDispatch* meas) {
    if (meas == nullptr) {
        return FaceGeom{};
    }
    int gn_int = -1;
    std::string gname;
    {
        VariantGuard gn_var;
        if (Invoke0(meas, L"GeometryName", gn_var.v)) {
            double num = 0.0;
            if (VariantToDouble(gn_var.v, num)) {
                gn_int = static_cast<int>(std::floor(num));
            }
            gname = VariantToUtf8(gn_var.v);
        }
    }
    const bool is_cyl = ContainsIgnoreCaseAscii(gname, "cyl") || (gn_int == 4);

    // GetPlane: 9-double form first, accepting non-zero first triple or full 9-double fallback
    std::vector<double> plane_arr = InvokeDoubleArray(meas, L"GetPlane", 9u, 3u);
    if (plane_arr.size() < 3u ||
        VecLen(Vec3{plane_arr[0], plane_arr[1], plane_arr[2]}) <= kEps) {
        std::vector<double> plane_full = InvokeDoubleArray(meas, L"GetPlane", 9u, 9u);
        if (plane_full.size() >= 3u) {
            plane_arr = std::move(plane_full);
        } else if (plane_arr.size() < 9u) {
            plane_arr.clear();
        }
    }

    // GetAxis
    std::vector<double> axis_arr;
    if (is_cyl) {
        axis_arr = InvokeDoubleArray(meas, L"GetAxis", 3u, 3u);
        if (axis_arr.size() < 3u) {
            axis_arr = InvokeDoubleArray(meas, L"GetAxis", 6u, 3u);
        }
    } else {
        axis_arr = InvokeDoubleArray(meas, L"GetAxis", 6u, 3u);
    }

    // GetPointsOnAxis
    std::vector<double> pts_axis;
    if (is_cyl) {
        pts_axis = InvokeDoubleArray(meas, L"GetPointsOnAxis", 9u, 3u);
        if (pts_axis.size() < 3u) {
            pts_axis = InvokeDoubleArray(meas, L"GetPointsOnAxis", 6u, 3u);
        }
    } else {
        pts_axis = InvokeDoubleArray(meas, L"GetPointsOnAxis", 9u, 6u);
    }

    // GetCenter
    const std::vector<double> center_arr = InvokeDoubleArray(meas, L"GetCenter", 3u, 3u);

    // Defensive cone half-angle probe
    std::optional<double> cone_half_angle_deg;
    if (ContainsIgnoreCaseAscii(gname, "cone")) {
        for (const wchar_t* prop : {L"Angle", L"HalfAngle"}) {
            double ang = 0.0;
            if (GetPropDouble(meas, prop, ang) && ang > 0.0 && ang < 90.0) {
                cone_half_angle_deg = ang;
                break;
            }
        }
    }

    return ParseFaceGeomFromArrays(
        gname,
        gn_int,
        plane_arr,
        axis_arr,
        pts_axis,
        center_arr,
        cone_half_angle_deg
    );
}

std::string BuildPartSignature(IDispatch* part, IDispatch* target_body) {
    std::string sig;
    if (part == nullptr) {
        return sig;
    }
    if (DispPtr shapes = GetPropDisp(part, L"Shapes")) {
        int cnt = 0;
        if (GetPropInt(shapes.Get(), L"Count", cnt)) {
            sig += "S" + std::to_string(cnt);
        }
    }
    if (DispPtr bodies = GetPropDisp(part, L"Bodies")) {
        int cnt = 0;
        if (GetPropInt(bodies.Get(), L"Count", cnt)) {
            sig += "|B" + std::to_string(cnt);
        }
    }
    if (target_body != nullptr) {
        if (DispPtr bshapes = GetPropDisp(target_body, L"Shapes")) {
            int cnt = 0;
            if (GetPropInt(bshapes.Get(), L"Count", cnt)) {
                sig += "|BS" + std::to_string(cnt);
            }
        }
    }
    return sig;
}

double ElapsedMs(std::chrono::steady_clock::time_point t0) noexcept {
    const auto now = std::chrono::steady_clock::now();
    return std::chrono::duration<double, std::milli>(now - t0).count();
}

std::string FormatTimeoutMessage(double elapsed_ms, double max_ms, std::size_t done, int total) {
    char buf[256]{};
    std::snprintf(
        buf,
        sizeof(buf),
        "Body 扫描超时（%.0fms / 上限 %.0fms，已测 %zu/%d 条）",
        elapsed_ms,
        max_ms,
        done,
        total
    );
    return std::string(buf);
}

std::string FormatTooManyEdgesMessage(int seen, int max_edges, bool solid_only) {
    char buf[256]{};
    std::snprintf(
        buf,
        sizeof(buf),
        solid_only ? "单实体棱边超限（%d 条 > 上限 %d 条）"
                   : "Body 边数超限（%d 条 > 上限 %d 条）",
        seen,
        max_edges
    );
    return std::string(buf);
}

// ============================================================================
// Dialog detection EnumWindows callback
// ============================================================================

struct DialogProbeContext {
    DWORD pid = 0u;
    std::uint64_t root_hwnd = 0u;
    bool found = false;
};

BOOL CALLBACK EnumDialogWindowsProc(HWND hwnd, LPARAM lparam) {
    auto* ctx = reinterpret_cast<DialogProbeContext*>(lparam);
    if (ctx == nullptr || ctx->found) {
        return FALSE;
    }
    DWORD wpid = 0u;
    if (GetWindowThreadProcessId(hwnd, &wpid) == 0u || wpid != ctx->pid) {
        return TRUE;
    }
    if (IsWindowVisible(hwnd) == FALSE) {
        return TRUE;
    }
    const auto w_u64 = static_cast<std::uint64_t>(reinterpret_cast<std::uintptr_t>(hwnd));
    if (ctx->root_hwnd != 0u && w_u64 == ctx->root_hwnd) {
        return TRUE;
    }
    HWND owner = GetWindow(hwnd, GW_OWNER);
    const auto owner_u64 = static_cast<std::uint64_t>(reinterpret_cast<std::uintptr_t>(owner));

    wchar_t cls_buf[256]{};
    const int cls_len = GetClassNameW(hwnd, cls_buf, 256);
    const std::string cls = (cls_len > 0)
        ? WideToUtf8(std::wstring_view(cls_buf, static_cast<std::size_t>(cls_len)))
        : std::string{};
    if (owner_u64 == 0u && !EqualsIgnoreCaseAscii(TrimAscii(cls), "#32770")) {
        return TRUE;
    }

    const int title_len = GetWindowTextLengthW(hwnd);
    if (title_len <= 0) {
        return TRUE;
    }
    std::wstring title_w(static_cast<std::size_t>(title_len) + 1u, L'\0');
    const int copied = GetWindowTextW(hwnd, title_w.data(), title_len + 1);
    if (copied <= 0) {
        return TRUE;
    }
    title_w.resize(static_cast<std::size_t>(copied));
    const std::string title = WideToUtf8(title_w);

    if (IsDialogCandidateWindow(w_u64, ctx->root_hwnd, owner_u64, cls, title)) {
        ctx->found = true;
        return FALSE;
    }
    return TRUE;
}

} // namespace

// ============================================================================
// Pure testable helpers
// ============================================================================

bool IsPartDesignWorkbench(std::string_view wb_id) noexcept {
    const std::string_view wb = TrimAscii(wb_id);
    if (wb.empty()) {
        return false;
    }
    return EqualsIgnoreCaseAscii(wb, "PartDesign") ||
           EqualsIgnoreCaseAscii(wb, "CATPrtWorkbench") ||
           EqualsIgnoreCaseAscii(wb, "PrtCfg");
}

bool IsDialogCandidateWindow(
    std::uint64_t hwnd,
    std::uint64_t root_hwnd,
    std::uint64_t owner_hwnd,
    std::string_view cls,
    std::string_view title
) noexcept {
    if (hwnd == 0u) {
        return false;
    }
    if (root_hwnd != 0u && hwnd == root_hwnd) {
        return false;
    }
    const std::string_view trimmed_cls = TrimAscii(cls);
    if (owner_hwnd == 0u && !EqualsIgnoreCaseAscii(trimmed_cls, "#32770")) {
        return false;
    }
    if (title.empty()) {
        return false;
    }
    if (ContainsIgnoreCaseAscii(title, "fillet") ||
        ContainsIgnoreCaseAscii(title, "chamfer") ||
        title.find("倒圆角") != std::string_view::npos ||
        title.find("倒角") != std::string_view::npos) {
        return true;
    }
    return false;
}

bool IsFilletOrChamferDialogActive(std::uint64_t hwnd) {
    if (hwnd == 0u) {
        return false;
    }
    HWND win = reinterpret_cast<HWND>(static_cast<std::uintptr_t>(hwnd));
    DWORD pid = 0u;
    if (GetWindowThreadProcessId(win, &pid) == 0u || pid == 0u) {
        return false;
    }
    HWND root = GetAncestor(win, GA_ROOT);
    if (root == nullptr) {
        root = win;
    }
    DialogProbeContext ctx;
    ctx.pid = pid;
    ctx.root_hwnd = static_cast<std::uint64_t>(reinterpret_cast<std::uintptr_t>(root));
    ctx.found = false;
    EnumWindows(EnumDialogWindowsProc, reinterpret_cast<LPARAM>(&ctx));
    return ctx.found;
}

bool PointsLookValid(const std::vector<double>& arr) noexcept {
    if (arr.size() < 9u) {
        return false;
    }
    for (std::size_t i = 0u; i < 9u; ++i) {
        if (!std::isfinite(arr[i])) {
            return false;
        }
    }
    const Vec3 s{arr[0], arr[1], arr[2]};
    const Vec3 m{arr[3], arr[4], arr[5]};
    const Vec3 e{arr[6], arr[7], arr[8]};
    if (VecLen(s) <= kEps && VecLen(m) <= kEps && VecLen(e) <= kEps) {
        return false;
    }
    if (VecDist(s, m) <= kEps && VecDist(m, e) <= kEps) {
        return false;
    }
    return true;
}

FaceGeom ParseFaceGeomFromArrays(
    std::string_view geom_name,
    int geom_type_num,
    const std::vector<double>& plane_arr,
    const std::vector<double>& axis_arr,
    const std::vector<double>& points_on_axis,
    const std::vector<double>& center_arr,
    std::optional<double> cone_half_angle_deg
) {
    FaceGeom geom;
    const std::string gtxt = ToLowerAscii(TrimAscii(geom_name));
    if (gtxt.find("plane") != std::string::npos) {
        geom.kind = "plane";
    } else if (gtxt.find("cyl") != std::string::npos) {
        geom.kind = "cylinder";
    } else if (gtxt.find("sphere") != std::string::npos) {
        geom.kind = "sphere";
    } else if (gtxt.find("cone") != std::string::npos) {
        geom.kind = "cone";
    }

    // ---- Plane ----
    if (plane_arr.size() >= 3u) {
        Vec3 nvec{};
        Vec3 ovec{};
        bool used_cross = false;
        bool have_origin = false;
        if (plane_arr.size() >= 9u) {
            const Vec3 d1{plane_arr[3], plane_arr[4], plane_arr[5]};
            const Vec3 d2{plane_arr[6], plane_arr[7], plane_arr[8]};
            const Vec3 cn = VecCross(d1, d2);
            if (VecLen(cn) > kEps) {
                nvec = cn;
                ovec = Vec3{plane_arr[0], plane_arr[1], plane_arr[2]};
                used_cross = true;
                have_origin = true;
            }
        }
        if (!used_cross) {
            if (plane_arr.size() >= 6u) {
                const Vec3 v1{plane_arr[0], plane_arr[1], plane_arr[2]};
                const Vec3 v2{plane_arr[3], plane_arr[4], plane_arr[5]};
                const double l1 = VecLen(v1);
                const double l2 = VecLen(v2);
                if (std::abs(l1 - 1.0) <= std::abs(l2 - 1.0)) {
                    nvec = v1;
                    ovec = v2;
                } else {
                    nvec = v2;
                    ovec = v1;
                }
                have_origin = true;
            } else {
                nvec = Vec3{plane_arr[0], plane_arr[1], plane_arr[2]};
            }
        }
        if (VecLen(nvec) > kEps) {
            geom.normal = VecNormalize(nvec);
            geom.has_normal = true;
            if (have_origin) {
                geom.origin = ovec;
                geom.has_origin = true;
            }
            if (geom.kind.empty()) {
                geom.kind = "plane";
            }
        }
    }

    // ---- Axis ----
    const bool is_cyl = (gtxt.find("cyl") != std::string::npos) || (geom_type_num == 4);
    if (axis_arr.size() >= 3u) {
        Vec3 avec{};
        Vec3 ovec{};
        bool have_ovec = false;
        if (axis_arr.size() >= 6u) {
            const Vec3 a1{axis_arr[0], axis_arr[1], axis_arr[2]};
            const Vec3 a2{axis_arr[3], axis_arr[4], axis_arr[5]};
            const double l1 = VecLen(a1);
            const double l2 = VecLen(a2);
            if (std::abs(l1 - 1.0) <= std::abs(l2 - 1.0)) {
                avec = a1;
                ovec = a2;
            } else {
                avec = a2;
                ovec = a1;
            }
            have_ovec = true;
        } else {
            avec = Vec3{axis_arr[0], axis_arr[1], axis_arr[2]};
            ovec = geom.origin;
            have_ovec = geom.has_origin;
        }
        if (VecLen(avec) > kEps) {
            geom.axis = VecNormalize(avec);
            geom.has_axis = true;
            if (have_ovec && (VecLen(ovec) > kEps || axis_arr.size() >= 6u)) {
                geom.origin = ovec;
                geom.has_origin = true;
            }
            if (geom.kind.empty()) {
                geom.kind = "cylinder";
            }
        }
    }

    // ---- PointsOnAxis ----
    if (points_on_axis.size() >= 3u && is_cyl) {
        geom.origin = Vec3{points_on_axis[0], points_on_axis[1], points_on_axis[2]};
        geom.has_origin = true;
        if (geom.kind.empty()) {
            geom.kind = "cylinder";
        }
    }
    if (points_on_axis.size() >= 6u) {
        const Vec3 p_first{points_on_axis[0], points_on_axis[1], points_on_axis[2]};
        const std::size_t n = points_on_axis.size();
        const Vec3 p_last{points_on_axis[n - 3u], points_on_axis[n - 2u], points_on_axis[n - 1u]};
        if ((!geom.has_origin || VecLen(geom.origin) <= kEps) &&
            geom.has_axis && VecLen(geom.axis) > kEps) {
            geom.origin = p_first;
            geom.has_origin = true;
        }
        if (!geom.has_axis || VecLen(geom.axis) <= kEps) {
            Vec3 d = VecSub(p_last, p_first);
            if (VecLen(d) <= kEps) {
                const Vec3 p_second{points_on_axis[3], points_on_axis[4], points_on_axis[5]};
                d = VecSub(p_second, p_first);
            }
            const Vec3 u = VecNormalize(d);
            if (VecLen(u) > kEps) {
                geom.axis = u;
                geom.has_axis = true;
                if (!geom.has_origin || VecLen(geom.origin) <= kEps) {
                    geom.origin = p_first;
                    geom.has_origin = true;
                }
                if (geom.kind.empty()) {
                    geom.kind = "cylinder";
                }
            }
        }
    }

    // ---- Center ----
    if (center_arr.size() >= 3u) {
        geom.center = Vec3{center_arr[0], center_arr[1], center_arr[2]};
        geom.has_center = true;
        if (geom.kind.empty()) {
            geom.kind = "sphere";
        }
    }

    // ---- Cone half-angle ----
    if (geom.kind == "cone" && cone_half_angle_deg.has_value()) {
        const double ang = *cone_half_angle_deg;
        if (std::isfinite(ang) && ang > 0.0 && ang < 90.0) {
            geom.half_angle_deg = ang;
        }
    }

    return geom;
}

bool ExtractSafeArrayDoubles(const void* safearray_ptr, std::vector<double>& out) {
    out.clear();
    if (safearray_ptr == nullptr) {
        return false;
    }
    SAFEARRAY* sa = const_cast<SAFEARRAY*>(static_cast<const SAFEARRAY*>(safearray_ptr));
    if (SafeArrayGetDim(sa) != 1u) {
        return false;
    }
    LONG lbound = 0;
    LONG ubound = -1;
    if (FAILED(SafeArrayGetLBound(sa, 1u, &lbound)) ||
        FAILED(SafeArrayGetUBound(sa, 1u, &ubound))) {
        return false;
    }
    if (ubound < lbound) {
        return true;
    }
    const std::int64_t diff = static_cast<std::int64_t>(ubound) - static_cast<std::int64_t>(lbound);
    if (diff < 0 || diff >= 1048576) {
        return false;
    }
    const std::size_t count = static_cast<std::size_t>(diff) + 1u;

    VARTYPE vt = VT_EMPTY;
    if (FAILED(SafeArrayGetVartype(sa, &vt))) {
        if ((sa->fFeatures & FADF_VARIANT) != 0u) {
            vt = VT_VARIANT;
        } else {
            return false;
        }
    }

    SafeArrayAccessGuard access(sa);
    if (!access.Locked() || access.Data() == nullptr) {
        return false;
    }
    out.reserve(count);

    switch (vt) {
    case VT_R8: {
        const auto* p = static_cast<const double*>(access.Data());
        for (std::size_t i = 0u; i < count; ++i) {
            out.push_back(p[i]);
        }
        return true;
    }
    case VT_R4: {
        const auto* p = static_cast<const float*>(access.Data());
        for (std::size_t i = 0u; i < count; ++i) {
            out.push_back(static_cast<double>(p[i]));
        }
        return true;
    }
    case VT_I4:
    case VT_INT: {
        const auto* p = static_cast<const LONG*>(access.Data());
        for (std::size_t i = 0u; i < count; ++i) {
            out.push_back(static_cast<double>(p[i]));
        }
        return true;
    }
    case VT_I2: {
        const auto* p = static_cast<const SHORT*>(access.Data());
        for (std::size_t i = 0u; i < count; ++i) {
            out.push_back(static_cast<double>(p[i]));
        }
        return true;
    }
    case VT_UI4:
    case VT_UINT: {
        const auto* p = static_cast<const ULONG*>(access.Data());
        for (std::size_t i = 0u; i < count; ++i) {
            out.push_back(static_cast<double>(p[i]));
        }
        return true;
    }
    case VT_UI2: {
        const auto* p = static_cast<const USHORT*>(access.Data());
        for (std::size_t i = 0u; i < count; ++i) {
            out.push_back(static_cast<double>(p[i]));
        }
        return true;
    }
    case VT_I8: {
        const auto* p = static_cast<const LONGLONG*>(access.Data());
        for (std::size_t i = 0u; i < count; ++i) {
            out.push_back(static_cast<double>(p[i]));
        }
        return true;
    }
    case VT_UI8: {
        const auto* p = static_cast<const ULONGLONG*>(access.Data());
        for (std::size_t i = 0u; i < count; ++i) {
            out.push_back(static_cast<double>(p[i]));
        }
        return true;
    }
    case VT_VARIANT: {
        const auto* p = static_cast<const VARIANT*>(access.Data());
        for (std::size_t i = 0u; i < count; ++i) {
            double val = 0.0;
            if (VariantToDouble(p[i], val)) {
                out.push_back(val);
            } else {
                out.push_back(0.0);
            }
        }
        return true;
    }
    default:
        return false;
    }
}

// ============================================================================
// Win32CatiaEdgeComPort
// ============================================================================

Win32CatiaEdgeComPort::Win32CatiaEdgeComPort(catia::CatiaPlatform& platform) noexcept
    : platform_(platform) {}

SelectionSnapshot Win32CatiaEdgeComPort::ReadSelectionSnapshot(
    std::uint64_t hwnd,
    bool allow_dialog_mode,
    const SelectionSnapshot* prev_snap
) {
    SelectionSnapshot snap;
    const bool is_dialog = allow_dialog_mode ? IsFilletOrChamferDialogActive(hwnd) : false;
    snap.is_dialog_mode = is_dialog;

    const std::uint32_t pid = platform_.ResolvePidFromHwnd(hwnd);
    const catia::ComCallResult call = platform_.InvokeWithBifrostApp(
        pid,
        hwnd,
        [&](void* app_ptr) -> catia::ComCallResult {
            catia::ComCallResult com_ok;
            com_ok.ok = true;

            auto* app = static_cast<IDispatch*>(app_ptr);
            if (app == nullptr) {
                snap.reason = "NO_APP";
                com_ok.ok = false;
                com_ok.error = "Null CATIA IDispatch";
                return com_ok;
            }

            HRESULT hr = S_OK;
            DispPtr doc = GetPropDisp(app, L"ActiveDocument", &hr);
            if (!doc) {
                snap.reason = "NO_DOCUMENT";
                if (IsDisconnectHresult(hr)) {
                    com_ok.ok = false;
                    com_ok.hresult = static_cast<std::uint32_t>(hr);
                    com_ok.error = "CATIA disconnected reading ActiveDocument";
                }
                return com_ok;
            }

            snap.doc_name = GetPropStr(doc.Get(), L"Name");
            snap.wb_id = GetPropStr(app, L"GetWorkbenchId", &hr);
            if (IsDisconnectHresult(hr)) {
                snap.reason = "NO_APP";
                com_ok.ok = false;
                com_ok.hresult = static_cast<std::uint32_t>(hr);
                com_ok.error = "CATIA disconnected reading GetWorkbenchId";
                return com_ok;
            }
            snap.is_part_design = IsPartDesignWorkbench(snap.wb_id);

            if (!snap.is_part_design && !(allow_dialog_mode && is_dialog)) {
                snap.reason = "NOT_PART_DESIGN";
                return com_ok;
            }

            DispPtr sel = GetPropDisp(doc.Get(), L"Selection");
            if (!sel) {
                snap.reason = "NO_SELECTION";
                return com_ok;
            }

            bool use_v2 = false;
            const int count = ReadSelectionCount(sel.Get(), use_v2);
            if (count <= 0) {
                snap.ok = true;
                snap.count = 0;
                return com_ok;
            }
            snap.count = count;

            const int check_limit = (count > 50) ? 50 : count;
            const bool collect_dn = (count <= 50);
            bool dn_ok = collect_dn;
            std::vector<std::string> dn_list;
            if (collect_dn) {
                dn_list.reserve(static_cast<std::size_t>(count));
            }

            for (int i = 1; i <= check_limit; ++i) {
                DispPtr it_chk = ReadSelectionItem(sel.Get(), i, use_v2);
                const std::string it_type = it_chk ? GetPropStr(it_chk.Get(), L"Type") : std::string{};
                if (it_type.empty() || it_type.find("Edge") == std::string::npos) {
                    snap.ok = false;
                    snap.reason = "NOT_ALL_EDGES";
                    snap.count = 0;
                    return com_ok;
                }
                if (it_type.find("TriDimFeatEdge") == std::string::npos) {
                    snap.ok = false;
                    snap.reason = "NON_SOLID_EDGE";
                    snap.count = 0;
                    return com_ok;
                }
                if (collect_dn) {
                    DispPtr chk_val = GetPropDisp(it_chk.Get(), L"Value");
                    DispPtr chk_ref = GetPropDisp(it_chk.Get(), L"Reference");
                    if (!chk_ref) {
                        chk_ref = chk_val ? chk_val : it_chk;
                    }
                    std::string dn_chk = ReadDisplayName(it_chk.Get(), chk_val.Get(), chk_ref.Get());
                    if (dn_chk.empty()) {
                        dn_ok = false;
                    } else {
                        dn_list.push_back(std::move(dn_chk));
                    }
                }
            }

            std::string raw_dn_sig;
            if (collect_dn && dn_ok && static_cast<int>(dn_list.size()) == count) {
                std::vector<std::string> sorted_dns = dn_list;
                std::sort(sorted_dns.begin(), sorted_dns.end());
                raw_dn_sig = "n" + std::to_string(count) + ":";
                for (std::size_t i = 0u; i < sorted_dns.size(); ++i) {
                    if (i > 0u) {
                        raw_dn_sig.push_back('|');
                    }
                    raw_dn_sig += sorted_dns[i];
                }
            }

            if (prev_snap != nullptr && !raw_dn_sig.empty() && prev_snap->ok &&
                prev_snap->raw_dn_sig == raw_dn_sig &&
                prev_snap->doc_name == snap.doc_name &&
                prev_snap->wb_id == snap.wb_id &&
                prev_snap->count == count &&
                static_cast<int>(prev_snap->all_edges.size()) == count) {
                snap.all_edges = prev_snap->all_edges;
                snap.seed = prev_snap->seed;
                snap.is_single_edge = prev_snap->is_single_edge;
                snap.raw_dn_sig = std::move(raw_dn_sig);
                snap.reused = true;
                snap.ok = true;
                snap.reason.clear();
                return com_ok;
            }

            DispPtr part = GetPropDisp(doc.Get(), L"Part");
            DispPtr spa = Invoke1StrDisp(doc.Get(), L"GetWorkbench", "SPAWorkbench");

            snap.all_edges.reserve(static_cast<std::size_t>(count));
            for (int idx = 1; idx <= count; ++idx) {
                DispPtr item = ReadSelectionItem(sel.Get(), idx, use_v2);
                const std::string it_type = item ? GetPropStr(item.Get(), L"Type") : std::string{};
                DispPtr val = item ? GetPropDisp(item.Get(), L"Value") : DispPtr{};
                DispPtr ref = item ? GetPropDisp(item.Get(), L"Reference") : DispPtr{};
                if (!ref) {
                    ref = val ? val : item;
                }
                std::string dn;
                if (collect_dn && dn_ok && static_cast<int>(dn_list.size()) == count) {
                    dn = dn_list[static_cast<std::size_t>(idx - 1)];
                }
                if (dn.empty()) {
                    dn = ReadDisplayName(item.Get(), val.Get(), ref.Get());
                }

                const ResolvedSolidBody body_info =
                    ResolveOwningSolidBody(part.Get(), val.Get(), ref.Get(), dn);
                if (count == 1) {
                    EdgeRecord rec = MeasureEdgeRecord(
                        spa.Get(),
                        ref.Get(),
                        val.Get(),
                        idx,
                        dn,
                        body_info.name,
                        it_type,
                        body_info.result_tag
                    );
                    snap.all_edges.push_back(std::move(rec));
                } else {
                    const std::uint64_t token =
                        GetComIdentity(ref ? ref.Get() : (val ? val.Get() : item.Get()));
                    EdgeRecord rec = BuildBasicEdgeRecord(
                        idx,
                        dn,
                        body_info.name,
                        it_type,
                        body_info.result_tag,
                        token
                    );
                    snap.all_edges.push_back(std::move(rec));
                }
            }

            snap.is_single_edge = (count == 1 && snap.all_edges.size() == 1u);
            if (snap.is_single_edge) {
                snap.seed = snap.all_edges[0];
            }
            snap.raw_dn_sig = std::move(raw_dn_sig);
            snap.reused = false;
            snap.ok = true;
            snap.reason.clear();
            return com_ok;
        }
    );

    if (!call.ok && !snap.ok && snap.reason.empty()) {
        snap.reason = "NO_APP";
    }
    return snap;
}

PortScanOutput Win32CatiaEdgeComPort::ScanBodyEdges(
    std::uint64_t hwnd,
    const EdgeRecord& seed_info,
    const ScanOptions& opts
) {
    PortScanOutput out;
    out.scan.scope = "body";

    const int max_edges = opts.max_edges > 0 ? opts.max_edges : 2500;
    const double max_ms = opts.max_ms > 0.0 ? opts.max_ms : 3500.0;
    const std::string scan_mode = ToLowerAscii(TrimAscii(opts.scan_mode));
    const bool is_local_bfs_mode =
        (scan_mode == "loop" || scan_mode == "curve_loop" || scan_mode == "ring");
    const std::vector<std::string> queries =
        SanitizeScopedQueries(opts.scoped_edge_queries, DefaultEdgeQueries());

    const std::uint32_t pid = platform_.ResolvePidFromHwnd(hwnd);
    const catia::ComCallResult call = platform_.InvokeWithBifrostApp(
        pid,
        hwnd,
        [&](void* app_ptr) -> catia::ComCallResult {
            catia::ComCallResult com_ok;
            com_ok.ok = true;

            auto* app = static_cast<IDispatch*>(app_ptr);
            if (app == nullptr) {
                out.scan.reason = "NO_APP";
                com_ok.ok = false;
                com_ok.error = "Null CATIA IDispatch";
                return com_ok;
            }

            const auto t0 = std::chrono::steady_clock::now();
            HRESULT hr = S_OK;
            DispPtr doc = GetPropDisp(app, L"ActiveDocument", &hr);
            if (!doc) {
                out.scan.reason = "NO_DOCUMENT";
                if (IsDisconnectHresult(hr)) {
                    com_ok.ok = false;
                    com_ok.hresult = static_cast<std::uint32_t>(hr);
                    com_ok.error = "CATIA disconnected reading ActiveDocument";
                }
                return com_ok;
            }
            out.doc_name = GetPropStr(doc.Get(), L"Name");

            const std::string wb_id = GetPropStr(app, L"GetWorkbenchId", &hr);
            if (IsDisconnectHresult(hr)) {
                out.scan.reason = "NO_APP";
                com_ok.ok = false;
                com_ok.hresult = static_cast<std::uint32_t>(hr);
                com_ok.error = "CATIA disconnected reading GetWorkbenchId";
                return com_ok;
            }
            if (!IsPartDesignWorkbench(wb_id)) {
                out.scan.reason = "NOT_PART_DESIGN";
                return com_ok;
            }

            DispPtr part = GetPropDisp(doc.Get(), L"Part");
            DispPtr spa = Invoke1StrDisp(doc.Get(), L"GetWorkbench", "SPAWorkbench");
            DispPtr sel = GetPropDisp(doc.Get(), L"Selection");
            if (!sel) {
                out.scan.reason = "NO_SELECTION";
                return com_ok;
            }

            // Before touching Selection, see if the seed edge is currently selected so Tier-3
            // COM .Parent climb can inspect its live Value/Reference on this STA thread.
            DispPtr seed_val;
            DispPtr seed_ref;
            if (!seed_info.display_name.empty()) {
                bool cur_v2 = false;
                const int cur_cnt = ReadSelectionCount(sel.Get(), cur_v2);
                const int probe_cnt = std::min(cur_cnt, 16);
                for (int i = 1; i <= probe_cnt; ++i) {
                    DispPtr item = ReadSelectionItem(sel.Get(), i, cur_v2);
                    if (!item) {
                        continue;
                    }
                    DispPtr val = GetPropDisp(item.Get(), L"Value");
                    DispPtr ref = GetPropDisp(item.Get(), L"Reference");
                    if (!ref) {
                        ref = val ? val : item;
                    }
                    if (ReadDisplayName(item.Get(), val.Get(), ref.Get()) == seed_info.display_name) {
                        seed_val = std::move(val);
                        seed_ref = std::move(ref);
                        break;
                    }
                }
            }

            const ResolvedSolidBody body_info = ResolveOwningSolidBody(
                part.Get(),
                seed_val.Get(),
                seed_ref.Get(),
                seed_info.display_name,
                seed_info.body_key
            );
            if (!body_info.resolved || !body_info.obj) {
                out.scan.ok = false;
                out.scan.reason = "BODY_RESOLVE_FAILED";
                out.scan.message = "无法识别选中边所属实体，已中止";
                out.scan.elapsed_ms = ElapsedMs(t0);
                return com_ok;
            }

            const std::string& target_body_key = body_info.name;
            const std::string seed_result_tag =
                !body_info.result_tag.empty() ? body_info.result_tag : seed_info.result_tag;
            out.scan.body_key = target_body_key;
            out.part_signature = BuildPartSignature(part.Get(), body_info.obj.Get());

            // Backup Selection and display flags, then install unconditional RAII restore guard.
            const std::vector<DispPtr> backup_refs = CaptureSelectionRefs(sel.Get());
            const bool prev_hso = GetPropBool(app, L"HSOSynchronized", true);
            const bool prev_rd = GetPropBool(app, L"RefreshDisplay", true);

            ScopedRestoreGuard restore_guard([&]() {
                RestoreSelectionRefs(sel.Get(), backup_refs);
                PutPropBool(app, L"HSOSynchronized", prev_hso);
                PutPropBool(app, L"RefreshDisplay", prev_rd);
            });

            PutPropBool(app, L"HSOSynchronized", false);
            PutPropBool(app, L"RefreshDisplay", false);

            // Strictly single-body ,sel search (never ,in / ,all)
            bool found = false;
            bool sel_v2 = false;
            int cnt = 0;
            for (const std::string& q : queries) {
                Invoke0Void(sel.Get(), L"Clear");
                if (!Invoke1DispVoid(sel.Get(), L"Add", body_info.obj.Get())) {
                    continue;
                }
                if (!Invoke1StrVoid(sel.Get(), L"Search", q)) {
                    continue;
                }
                cnt = ReadSelectionCount(sel.Get(), sel_v2);
                if (cnt > 0) {
                    found = true;
                    out.used_query = q;
                    break;
                }
            }

            double elapsed = ElapsedMs(t0);
            if (!found) {
                out.scan.reason = "BODY_SEARCH_FAILED";
                out.scan.message = "当前 Body 边线搜索失败，已中止（禁止回退全文档）";
                out.scan.elapsed_ms = elapsed;
                return com_ok;
            }
            if (elapsed > max_ms) {
                out.scan.reason = "TIMEOUT";
                out.scan.truncated = true;
                out.scan.message = FormatTimeoutMessage(elapsed, max_ms, 0u, cnt);
                out.scan.elapsed_ms = elapsed;
                return com_ok;
            }

            const int raw_cap = std::max(max_edges * 4, 12000);
            if (cnt > raw_cap) {
                out.scan.total_seen = cnt;
                out.scan.reason = "TOO_MANY_EDGES";
                out.scan.truncated = true;
                out.scan.fused = true;
                out.scan.message = FormatTooManyEdgesMessage(cnt, max_edges, false);
                out.scan.elapsed_ms = ElapsedMs(t0);
                return com_ok;
            }

            // Pass 1: Zero-SPA metadata filter
            struct RawEdgeItem {
                DispPtr ref;
                DispPtr val;
                EdgeRecord rec;
            };
            std::vector<RawEdgeItem> raw_recs;
            raw_recs.reserve(static_cast<std::size_t>(std::min(cnt, max_edges + 256)));
            bool broken_timeout = false;

            for (int idx = 1; idx <= cnt; ++idx) {
                elapsed = ElapsedMs(t0);
                if (elapsed > max_ms) {
                    broken_timeout = true;
                    out.scan.truncated = true;
                    out.scan.reason = "TIMEOUT";
                    out.scan.message = FormatTimeoutMessage(elapsed, max_ms, raw_recs.size(), cnt);
                    break;
                }
                DispPtr item = ReadSelectionItem(sel.Get(), idx, sel_v2);
                if (!item) {
                    continue;
                }
                const std::string it_type = GetPropStr(item.Get(), L"Type");
                // Hard solid edge filter: reject wireframe (*MonoDimFeatEdge) & surface (*BiDimFeatEdge)
                if (it_type.find("TriDimFeatEdge") == std::string::npos) {
                    continue;
                }
                DispPtr val = GetPropDisp(item.Get(), L"Value");
                DispPtr ref = GetPropDisp(item.Get(), L"Reference");
                if (!ref) {
                    ref = val ? val : item;
                }
                const std::string dn = ReadDisplayName(item.Get(), val.Get(), ref.Get());
                if (ContainsIgnoreCaseAscii(dn, "Selection_WireREdge:") ||
                    ContainsIgnoreCaseAscii(dn, "BorderREdge") ||
                    ContainsIgnoreCaseAscii(dn, "BEdge:")) {
                    continue;
                }
                const BRepFeatureCandidates item_cand = ExtractBRepFeatureCandidatesLocal(dn);
                if (!seed_result_tag.empty() && !item_cand.result_tag.empty() &&
                    item_cand.result_tag != seed_result_tag) {
                    continue;
                }

                RawEdgeItem entry;
                const std::uint64_t token = GetComIdentity(ref ? ref.Get() : val.Get());
                entry.rec = BuildBasicEdgeRecord(
                    static_cast<int>(raw_recs.size()) + 1,
                    dn,
                    target_body_key,
                    it_type,
                    item_cand.result_tag,
                    token
                );
                entry.ref = std::move(ref);
                entry.val = std::move(val);
                raw_recs.push_back(std::move(entry));
            }

            if (broken_timeout) {
                out.scan.elapsed_ms = ElapsedMs(t0);
                return com_ok;
            }

            const int solid_cnt = static_cast<int>(raw_recs.size());
            if (solid_cnt == 0) {
                out.scan.ok = false;
                out.scan.reason = "BODY_SEARCH_FAILED";
                out.scan.message = "当前实体未搜到有效棱边";
                out.scan.elapsed_ms = ElapsedMs(t0);
                return com_ok;
            }

            // Branch A: Local face-graph BFS lazy measurement for large loop/curve_loop/ring bodies
            if (is_local_bfs_mode && solid_cnt > 250 && opts.bfs_selector) {
                int seed_idx = 0;
                if (!seed_info.display_name.empty()) {
                    for (int i = 0; i < solid_cnt; ++i) {
                        if (raw_recs[static_cast<std::size_t>(i)].rec.display_name ==
                            seed_info.display_name) {
                            seed_idx = i + 1;
                            break;
                        }
                    }
                }
                if (seed_idx == 0) {
                    seed_idx = 1;
                }
                const int bfs_max_hops = (scan_mode == "ring") ? 48 : 10;
                const int bfs_max_nodes = (scan_mode == "ring") ? 280 : 320;
                std::vector<EdgeRecord> raw_edge_views;
                raw_edge_views.reserve(raw_recs.size());
                for (const RawEdgeItem& item : raw_recs) {
                    raw_edge_views.push_back(item.rec);
                }
                const std::vector<int> bfs_indices =
                    opts.bfs_selector(raw_edge_views, seed_idx, bfs_max_hops, bfs_max_nodes);

                std::vector<EdgeRecord> measured_edges;
                measured_edges.reserve(bfs_indices.size());
                bool timed_out = false;
                for (int bi : bfs_indices) {
                    if (bi < 1 || bi > solid_cnt) {
                        continue;
                    }
                    elapsed = ElapsedMs(t0);
                    if (elapsed > max_ms) {
                        timed_out = true;
                        out.scan.truncated = true;
                        out.scan.reason = "TIMEOUT";
                        out.scan.message =
                            FormatTimeoutMessage(elapsed, max_ms, measured_edges.size(), solid_cnt);
                        break;
                    }
                    const RawEdgeItem& r = raw_recs[static_cast<std::size_t>(bi - 1)];
                    EdgeRecord rec_m = MeasureEdgeRecord(
                        spa.Get(),
                        r.ref.Get(),
                        r.val.Get(),
                        static_cast<int>(measured_edges.size()) + 1,
                        r.rec.display_name,
                        target_body_key,
                        r.rec.edge_type,
                        r.rec.result_tag
                    );
                    measured_edges.push_back(std::move(rec_m));
                }
                out.scan.edges = std::move(measured_edges);
                out.scan.total_seen = solid_cnt;
                if (!timed_out) {
                    if (out.scan.edges.empty()) {
                        out.scan.ok = false;
                        out.scan.reason = "BODY_SEARCH_FAILED";
                        out.scan.message = "当前实体未搜到有效棱边";
                    } else {
                        out.scan.ok = true;
                        out.scan.reason.clear();
                        out.scan.message.clear();
                    }
                }
                out.scan.elapsed_ms = ElapsedMs(t0);
                return com_ok;
            }

            // Branch B: Full solid-body measurement
            if (solid_cnt > max_edges) {
                out.scan.ok = false;
                out.scan.truncated = true;
                out.scan.fused = true;
                out.scan.reason = "TOO_MANY_EDGES";
                out.scan.total_seen = solid_cnt;
                out.scan.message = FormatTooManyEdgesMessage(solid_cnt, max_edges, true);
                out.scan.elapsed_ms = ElapsedMs(t0);
                return com_ok;
            }

            std::vector<EdgeRecord> measured_edges;
            measured_edges.reserve(raw_recs.size());
            bool timed_out = false;
            for (const RawEdgeItem& r : raw_recs) {
                elapsed = ElapsedMs(t0);
                if (elapsed > max_ms) {
                    timed_out = true;
                    out.scan.truncated = true;
                    out.scan.reason = "TIMEOUT";
                    out.scan.message =
                        FormatTimeoutMessage(elapsed, max_ms, measured_edges.size(), solid_cnt);
                    break;
                }
                EdgeRecord rec_m = MeasureEdgeRecord(
                    spa.Get(),
                    r.ref.Get(),
                    r.val.Get(),
                    static_cast<int>(measured_edges.size()) + 1,
                    r.rec.display_name,
                    target_body_key,
                    r.rec.edge_type,
                    r.rec.result_tag
                );
                measured_edges.push_back(std::move(rec_m));
            }
            out.scan.edges = std::move(measured_edges);
            out.scan.total_seen = solid_cnt;
            if (!timed_out) {
                if (out.scan.edges.empty()) {
                    out.scan.ok = false;
                    out.scan.reason = "BODY_SEARCH_FAILED";
                    out.scan.message = "当前实体未搜到有效棱边";
                } else {
                    out.scan.ok = true;
                    out.scan.reason.clear();
                    out.scan.message.clear();
                }
            }
            out.scan.elapsed_ms = ElapsedMs(t0);
            return com_ok;
        }
    );

    if (!call.ok && !out.scan.ok && out.scan.reason.empty()) {
        out.scan.reason = "NO_APP";
        out.scan.message = call.error;
    }
    return out;
}

PortFaceOutput Win32CatiaEdgeComPort::EnsureFaceGeoms(
    std::uint64_t hwnd,
    const std::vector<EdgeRecord>& target_edges,
    const std::vector<std::string>& missing_face_keys,
    const FaceFetchOptions& opts
) {
    PortFaceOutput out;

    std::unordered_set<std::string> missing;
    for (const std::string& fk : missing_face_keys) {
        if (!fk.empty()) {
            missing.insert(fk);
        }
    }
    if (missing.empty()) {
        out.ok = true;
        return out;
    }

    // Collect face B-Rep fragments (Face:(...)) for direct CreateReferenceFromBRepName lookup
    std::unordered_map<std::string, std::string> missing_frags;
    for (const EdgeRecord& e : target_edges) {
        BRepParseResult parsed;
        const std::vector<std::string>* faces_ptr = &e.faces;
        const std::vector<std::string>* keys_ptr = &e.face_keys;
        if ((faces_ptr->empty() || keys_ptr->empty()) && !e.display_name.empty()) {
            parsed = ParseBRepDisplayNameLocal(e.display_name);
            if (faces_ptr->empty()) {
                faces_ptr = &parsed.faces;
            }
            if (keys_ptr->empty()) {
                keys_ptr = &parsed.face_keys;
            }
        }
        const std::size_t n = std::min(faces_ptr->size(), keys_ptr->size());
        for (std::size_t i = 0u; i < n; ++i) {
            const std::string& fk = (*keys_ptr)[i];
            const std::string& frag = (*faces_ptr)[i];
            if (!fk.empty() && !frag.empty() && missing.count(fk) != 0u &&
                missing_frags.find(fk) == missing_frags.end()) {
                missing_frags.emplace(fk, frag);
            }
        }
    }

    const int max_faces = opts.max_faces > 0 ? opts.max_faces : 5000;
    const double max_ms = opts.max_ms > 0.0 ? opts.max_ms : 3500.0;
    const std::vector<std::string> queries =
        SanitizeScopedQueries(opts.scoped_face_queries, DefaultFaceQueries());

    const std::uint32_t pid = platform_.ResolvePidFromHwnd(hwnd);
    const catia::ComCallResult call = platform_.InvokeWithBifrostApp(
        pid,
        hwnd,
        [&](void* app_ptr) -> catia::ComCallResult {
            catia::ComCallResult com_ok;
            com_ok.ok = true;

            auto* app = static_cast<IDispatch*>(app_ptr);
            if (app == nullptr) {
                out.error = "NO_APP";
                com_ok.ok = false;
                com_ok.error = "Null CATIA IDispatch";
                return com_ok;
            }

            HRESULT hr = S_OK;
            DispPtr doc = GetPropDisp(app, L"ActiveDocument", &hr);
            if (!doc) {
                out.error = "NO_DOCUMENT";
                if (IsDisconnectHresult(hr)) {
                    com_ok.ok = false;
                    com_ok.hresult = static_cast<std::uint32_t>(hr);
                    com_ok.error = "CATIA disconnected reading ActiveDocument";
                }
                return com_ok;
            }
            DispPtr spa = Invoke1StrDisp(doc.Get(), L"GetWorkbench", "SPAWorkbench");
            if (!spa) {
                out.error = "NO_SPA_WORKBENCH";
                return com_ok;
            }
            DispPtr part = GetPropDisp(doc.Get(), L"Part");

            ResolvedSolidBody body_info;
            if (part && !target_edges.empty()) {
                body_info = ResolveOwningSolidBody(
                    part.Get(),
                    nullptr,
                    nullptr,
                    target_edges[0].display_name,
                    target_edges[0].body_key
                );
            }

            // Step 1: Direct B-Rep face reference (zero Selection search)
            if (part && body_info.resolved && body_info.obj) {
                IDispatch* ctx_obj =
                    body_info.result_feat_obj ? body_info.result_feat_obj.Get() : body_info.obj.Get();
                for (const auto& kv : missing_frags) {
                    const std::string& fk = kv.first;
                    const std::string& frag = kv.second;
                    if (missing.count(fk) == 0u || out.resolved.count(fk) != 0u) {
                        continue;
                    }
                    auto make_brep_ref = [&](const std::string& brep_name) -> DispPtr {
                        const std::wstring wide = Utf8ToWide(brep_name);
                        BSTR bstr = SysAllocStringLen(wide.data(), static_cast<UINT>(wide.size()));
                        if (bstr == nullptr) {
                            return {};
                        }
                        VariantGuard arg_name;
                        arg_name.v.vt = VT_BSTR;
                        arg_name.v.bstrVal = bstr;
                        VariantGuard arg_ctx;
                        arg_ctx.v.vt = VT_DISPATCH;
                        arg_ctx.v.pdispVal = ctx_obj;
                        ctx_obj->AddRef();
                        VariantGuard res;
                        if (!Invoke2(
                                part.Get(),
                                L"CreateReferenceFromBRepName",
                                arg_name.v,
                                arg_ctx.v,
                                res.get()
                            )) {
                            return {};
                        }
                        return VariantToDisp(res.v);
                    };

                    DispPtr fref = make_brep_ref(
                        "RSur:(" + frag +
                        ";WithPermanentBody;WithoutBuildError;WithSelectingFeatureSupport;MFBRepVersion_CXR15)"
                    );
                    if (!fref) {
                        fref = make_brep_ref(
                            "RSur:(" + frag +
                            ");WithPermanentBody;WithoutBuildError;WithSelectingFeatureSupport;MFBRepVersion_CXR15"
                        );
                    }
                    if (!fref) {
                        continue;
                    }
                    DispPtr meas = Invoke1DispDisp(spa.Get(), L"GetMeasurable", fref.Get());
                    if (!meas) {
                        continue;
                    }
                    FaceGeom geom = MeasureFaceGeom(meas.Get());
                    if (!geom.kind.empty()) {
                        out.resolved.emplace(fk, std::move(geom));
                        missing.erase(fk);
                    }
                }
            }

            // Step 2: Single-body ,sel face query fallback (never ,in / ,all)
            if (!missing.empty() && body_info.resolved && body_info.obj) {
                DispPtr sel = GetPropDisp(doc.Get(), L"Selection");
                if (sel) {
                    const auto t0 = std::chrono::steady_clock::now();
                    const std::vector<DispPtr> backup_refs = CaptureSelectionRefs(sel.Get());
                    const bool prev_hso = GetPropBool(app, L"HSOSynchronized", true);
                    const bool prev_rd = GetPropBool(app, L"RefreshDisplay", true);

                    ScopedRestoreGuard restore_guard([&]() {
                        RestoreSelectionRefs(sel.Get(), backup_refs);
                        PutPropBool(app, L"HSOSynchronized", prev_hso);
                        PutPropBool(app, L"RefreshDisplay", prev_rd);
                    });

                    PutPropBool(app, L"HSOSynchronized", false);
                    PutPropBool(app, L"RefreshDisplay", false);

                    bool found = false;
                    bool sel_v2 = false;
                    int cnt = 0;
                    for (const std::string& q : queries) {
                        Invoke0Void(sel.Get(), L"Clear");
                        if (!Invoke1DispVoid(sel.Get(), L"Add", body_info.obj.Get())) {
                            continue;
                        }
                        if (!Invoke1StrVoid(sel.Get(), L"Search", q)) {
                            continue;
                        }
                        cnt = ReadSelectionCount(sel.Get(), sel_v2);
                        if (cnt > 0) {
                            found = true;
                            out.used_query = q;
                            break;
                        }
                    }

                    if (found) {
                        const int limit = std::min(cnt, max_faces);
                        for (int idx = 1; idx <= limit; ++idx) {
                            if (missing.empty() || ElapsedMs(t0) > max_ms) {
                                break;
                            }
                            DispPtr item = ReadSelectionItem(sel.Get(), idx, sel_v2);
                            if (!item) {
                                continue;
                            }
                            DispPtr val = GetPropDisp(item.Get(), L"Value");
                            DispPtr ref = GetPropDisp(item.Get(), L"Reference");
                            if (!ref) {
                                ref = val ? val : item;
                            }
                            const std::string dn = ReadDisplayName(item.Get(), val.Get(), ref.Get());
                            const std::string fk = ExtractFaceKeyLocal(dn);
                            if (fk.empty() || missing.count(fk) == 0u ||
                                out.resolved.count(fk) != 0u) {
                                continue;
                            }
                            DispPtr meas = GetMeasurable(spa.Get(), ref.Get(), val.Get());
                            if (!meas) {
                                continue;
                            }
                            FaceGeom geom = MeasureFaceGeom(meas.Get());
                            if (!geom.kind.empty()) {
                                out.resolved.emplace(fk, std::move(geom));
                                missing.erase(fk);
                            }
                        }
                    }
                }
            }

            out.ok = true;
            return com_ok;
        }
    );

    if (!call.ok && !out.ok && out.error.empty()) {
        out.error = call.error;
    }
    return out;
}

ApplySelectionResult Win32CatiaEdgeComPort::ApplySelection(
    std::uint64_t hwnd,
    std::string_view body_key,
    const std::vector<std::string>& target_display_names,
    bool append,
    const std::vector<std::string>& scoped_edge_queries
) {
    ApplySelectionResult res;
    std::unordered_set<std::string> target_set;
    target_set.reserve(target_display_names.size());
    for (const std::string& dn : target_display_names) {
        if (!dn.empty()) {
            target_set.insert(dn);
        }
    }
    res.requested_count = static_cast<int>(target_set.size());

    const std::vector<std::string> queries =
        SanitizeScopedQueries(scoped_edge_queries, DefaultEdgeQueries());

    const std::uint32_t pid = platform_.ResolvePidFromHwnd(hwnd);
    const catia::ComCallResult call = platform_.InvokeWithBifrostApp(
        pid,
        hwnd,
        [&](void* app_ptr) -> catia::ComCallResult {
            catia::ComCallResult com_ok;
            com_ok.ok = true;

            auto* app = static_cast<IDispatch*>(app_ptr);
            if (app == nullptr) {
                res.reason = "NO_APP";
                com_ok.ok = false;
                com_ok.error = "Null CATIA IDispatch";
                return com_ok;
            }

            HRESULT hr = S_OK;
            DispPtr doc = GetPropDisp(app, L"ActiveDocument", &hr);
            if (!doc) {
                res.reason = "NO_DOCUMENT";
                if (IsDisconnectHresult(hr)) {
                    com_ok.ok = false;
                    com_ok.hresult = static_cast<std::uint32_t>(hr);
                    com_ok.error = "CATIA disconnected reading ActiveDocument";
                }
                return com_ok;
            }
            DispPtr sel = GetPropDisp(doc.Get(), L"Selection");
            if (!sel) {
                res.reason = "NO_SELECTION";
                return com_ok;
            }

            if (target_set.empty()) {
                if (!append) {
                    Invoke0Void(sel.Get(), L"Clear");
                }
                res.ok = true;
                res.applied_count = 0;
                return com_ok;
            }

            DispPtr part = GetPropDisp(doc.Get(), L"Part");
            if (!part) {
                res.reason = "NO_PART";
                return com_ok;
            }
            DispPtr target_body = FindSolidBodyDirect(part.Get(), body_key);
            if (!target_body) {
                res.ok = false;
                res.reason = "NO_BODY";
                res.message = "无法定位目标实体";
                return com_ok;
            }

            const std::vector<DispPtr> backup_refs = CaptureSelectionRefs(sel.Get());
            const bool prev_hso = GetPropBool(app, L"HSOSynchronized", true);
            const bool prev_rd = GetPropBool(app, L"RefreshDisplay", true);

            // Outer guard unconditionally restores HSO & RefreshDisplay on every exit path.
            ScopedRestoreGuard display_guard([&]() {
                PutPropBool(app, L"HSOSynchronized", prev_hso);
                PutPropBool(app, L"RefreshDisplay", prev_rd);
            });
            // Inner guard restores the user's previous Selection unless new selection commits cleanly.
            ScopedRestoreGuard sel_restore_guard([&]() {
                RestoreSelectionRefs(sel.Get(), backup_refs);
            });

            PutPropBool(app, L"HSOSynchronized", false);
            PutPropBool(app, L"RefreshDisplay", false);

            bool found = false;
            bool sel_v2 = false;
            int cnt = 0;
            for (const std::string& q : queries) {
                Invoke0Void(sel.Get(), L"Clear");
                if (!Invoke1DispVoid(sel.Get(), L"Add", target_body.Get())) {
                    continue;
                }
                if (!Invoke1StrVoid(sel.Get(), L"Search", q)) {
                    continue;
                }
                cnt = ReadSelectionCount(sel.Get(), sel_v2);
                if (cnt > 0) {
                    found = true;
                    break;
                }
            }

            std::vector<DispPtr> hit_refs;
            if (found) {
                std::unordered_set<std::string> matched_dns;
                matched_dns.reserve(target_set.size());
                hit_refs.reserve(target_set.size());
                for (int idx = 1; idx <= cnt; ++idx) {
                    DispPtr item = ReadSelectionItem(sel.Get(), idx, sel_v2);
                    if (!item) {
                        continue;
                    }
                    const std::string it_type = GetPropStr(item.Get(), L"Type");
                    if (it_type.find("TriDimFeatEdge") == std::string::npos) {
                        continue;
                    }
                    DispPtr val = GetPropDisp(item.Get(), L"Value");
                    DispPtr ref = GetPropDisp(item.Get(), L"Reference");
                    if (!ref) {
                        ref = val ? val : item;
                    }
                    const std::string dn = ReadDisplayName(item.Get(), val.Get(), ref.Get());
                    if (!dn.empty() && target_set.count(dn) != 0u &&
                        matched_dns.insert(dn).second) {
                        hit_refs.push_back(std::move(ref));
                        if (matched_dns.size() == target_set.size()) {
                            break;
                        }
                    }
                }
            }

            if (hit_refs.empty()) {
                res.ok = false;
                res.applied_count = 0;
                res.reason = "NO_MATCHING_EDGES";
                return com_ok;
            }

            Invoke0Void(sel.Get(), L"Clear");
            if (append) {
                for (const DispPtr& keep : backup_refs) {
                    if (keep) {
                        Invoke1DispVoid(sel.Get(), L"Add", keep.Get());
                    }
                }
            }
            int add_ok = 0;
            for (const DispPtr& hit : hit_refs) {
                if (hit && Invoke1DispVoid(sel.Get(), L"Add", hit.Get())) {
                    ++add_ok;
                }
            }

            if (add_ok > 0) {
                sel_restore_guard.Dismiss();
                res.ok = true;
                res.applied_count = add_ok;
            } else {
                res.ok = false;
                res.applied_count = 0;
                res.reason = "ADD_FAILED";
            }
            return com_ok;
        }
    );

    if (!call.ok && !res.ok && res.reason.empty()) {
        res.reason = "NO_APP";
        res.message = call.error;
    }
    return res;
}

bool Win32CatiaEdgeComPort::TriggerPartCommand(
    std::uint64_t hwnd,
    std::string_view cmd_kind
) {
    const std::string kind = ToLowerAscii(TrimAscii(cmd_kind));
    std::string_view header_id;
    if (kind == "fillet") {
        header_id = "FilletHeader";
    } else if (kind == "chamfer") {
        header_id = "ChamferHeader";
    } else {
        return false;
    }
    const catia::CatiaPlatform::CommandExecResult cmd_res =
        platform_.StartCommand(header_id, 0u, hwnd);
    return cmd_res.ok;
}

} // namespace uclc::edge
