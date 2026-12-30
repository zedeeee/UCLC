#include "config_store.hpp"

#include <algorithm>
#include <array>
#include <charconv>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <limits>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include <windows.h>

namespace uclc::config {

namespace {

constexpr std::size_t kMaxJsonFileBytes = 64u * 1024u * 1024u; // 64 MiB safety cap

struct UniqueHandle {
    HANDLE h = INVALID_HANDLE_VALUE;

    UniqueHandle() = default;
    explicit UniqueHandle(HANDLE handle) noexcept : h(handle) {}
    ~UniqueHandle() { Reset(); }

    UniqueHandle(const UniqueHandle&) = delete;
    UniqueHandle& operator=(const UniqueHandle&) = delete;

    UniqueHandle(UniqueHandle&& other) noexcept : h(other.h) {
        other.h = INVALID_HANDLE_VALUE;
    }

    UniqueHandle& operator=(UniqueHandle&& other) noexcept {
        if (this != &other) {
            Reset();
            h = other.h;
            other.h = INVALID_HANDLE_VALUE;
        }
        return *this;
    }

    void Reset(HANDLE next = INVALID_HANDLE_VALUE) noexcept {
        if (h != INVALID_HANDLE_VALUE && h != nullptr) {
            CloseHandle(h);
        }
        h = next;
    }

    bool Valid() const noexcept {
        return h != INVALID_HANDLE_VALUE && h != nullptr;
    }
};

struct UniqueFindHandle {
    HANDLE h = INVALID_HANDLE_VALUE;

    explicit UniqueFindHandle(HANDLE handle) noexcept : h(handle) {}
    ~UniqueFindHandle() {
        if (h != INVALID_HANDLE_VALUE && h != nullptr) {
            FindClose(h);
        }
    }

    UniqueFindHandle(const UniqueFindHandle&) = delete;
    UniqueFindHandle& operator=(const UniqueFindHandle&) = delete;
};

void SetErr(std::string* err, std::string msg) {
    if (err != nullptr) {
        *err = std::move(msg);
    }
}

std::string FormatWin32Error(std::string_view context, DWORD code) {
    return std::string(context) + " (Win32 error " + std::to_string(code) + ")";
}

std::string_view TrimAsciiWs(std::string_view s) noexcept {
    while (!s.empty()) {
        const char ch = s.front();
        if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') {
            s.remove_prefix(1);
        } else {
            break;
        }
    }
    while (!s.empty()) {
        const char ch = s.back();
        if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') {
            s.remove_suffix(1);
        } else {
            break;
        }
    }
    return s;
}

std::string ToLowerAscii(std::string_view s) {
    std::string out;
    out.reserve(s.size());
    for (char ch : s) {
        if (ch >= 'A' && ch <= 'Z') {
            out.push_back(static_cast<char>(ch - 'A' + 'a'));
        } else {
            out.push_back(ch);
        }
    }
    return out;
}

bool Utf8ToWide(std::string_view utf8, std::wstring& out) {
    out.clear();
    if (utf8.empty()) {
        return true;
    }
    if (utf8.size() > static_cast<std::size_t>(std::numeric_limits<int>::max())) {
        return false;
    }
    const int needed = MultiByteToWideChar(
        CP_UTF8,
        MB_ERR_INVALID_CHARS,
        utf8.data(),
        static_cast<int>(utf8.size()),
        nullptr,
        0
    );
    if (needed <= 0) {
        return false;
    }
    out.resize(static_cast<std::size_t>(needed));
    const int written = MultiByteToWideChar(
        CP_UTF8,
        MB_ERR_INVALID_CHARS,
        utf8.data(),
        static_cast<int>(utf8.size()),
        out.data(),
        needed
    );
    if (written != needed) {
        out.clear();
        return false;
    }
    return true;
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

std::string JoinPath(std::string_view dir, std::string_view child) {
    if (dir.empty()) {
        return std::string(child);
    }
    if (child.empty()) {
        return std::string(dir);
    }
    std::string out(dir);
    if (out.back() != '\\' && out.back() != '/') {
        out.push_back('\\');
    }
    out.append(child.data(), child.size());
    return out;
}

bool FileExistsW(const std::wstring& wpath) noexcept {
    if (wpath.empty()) {
        return false;
    }
    const DWORD attr = GetFileAttributesW(wpath.c_str());
    return attr != INVALID_FILE_ATTRIBUTES && (attr & FILE_ATTRIBUTE_DIRECTORY) == 0u;
}

bool DirExistsW(const std::wstring& wpath) noexcept {
    if (wpath.empty()) {
        return false;
    }
    const DWORD attr = GetFileAttributesW(wpath.c_str());
    return attr != INVALID_FILE_ATTRIBUTES && (attr & FILE_ATTRIBUTE_DIRECTORY) != 0u;
}

bool FileExistsUtf8(const std::string& path) {
    std::wstring wpath;
    return !path.empty() && Utf8ToWide(path, wpath) && FileExistsW(wpath);
}

bool DirExistsUtf8(const std::string& path) {
    std::wstring wpath;
    return !path.empty() && Utf8ToWide(path, wpath) && DirExistsW(wpath);
}

bool IsRootDirectoryW(const std::wstring& wpath) noexcept {
    if (wpath.empty()) {
        return true;
    }
    // Drive root: "C:" or "C:\"
    if (wpath.size() == 2u && wpath[1] == L':') {
        return true;
    }
    if (wpath.size() == 3u && wpath[1] == L':' && wpath[2] == L'\\') {
        return true;
    }
    // UNC root: "\\server" or "\\server\share"
    if (wpath.size() >= 2u && wpath[0] == L'\\' && wpath[1] == L'\\') {
        std::size_t slash_count = 0u;
        for (std::size_t i = 2u; i < wpath.size(); ++i) {
            if (wpath[i] == L'\\') {
                ++slash_count;
            }
        }
        if (slash_count <= 1u) {
            return true;
        }
    }
    return false;
}

std::wstring ParentDirW(const std::wstring& wpath) {
    std::wstring s = wpath;
    for (wchar_t& ch : s) {
        if (ch == L'/') {
            ch = L'\\';
        }
    }
    while (s.size() > 3u && s.back() == L'\\') {
        s.pop_back();
    }
    if (IsRootDirectoryW(s)) {
        return {};
    }
    const std::size_t pos = s.find_last_of(L'\\');
    if (pos == std::wstring::npos) {
        return {};
    }
    if (pos == 2u && s[1] == L':') {
        return s.substr(0u, 3u);
    }
    if (pos == 0u) {
        return s.substr(0u, 1u);
    }
    return s.substr(0u, pos);
}

bool EnsureDirExistsW(const std::wstring& raw_wdir, std::string* err = nullptr) {
    std::wstring wdir = raw_wdir;
    for (wchar_t& ch : wdir) {
        if (ch == L'/') {
            ch = L'\\';
        }
    }
    while (wdir.size() > 3u && wdir.back() == L'\\') {
        wdir.pop_back();
    }
    if (wdir.empty()) {
        SetErr(err, "Directory path is empty");
        return false;
    }
    if (DirExistsW(wdir)) {
        return true;
    }
    if (FileExistsW(wdir)) {
        SetErr(err, "Path exists as a regular file, cannot create directory: " + WideToUtf8(wdir));
        return false;
    }
    if (IsRootDirectoryW(wdir)) {
        SetErr(err, "Root directory does not exist or is inaccessible: " + WideToUtf8(wdir));
        return false;
    }

    const std::wstring parent = ParentDirW(wdir);
    if (!parent.empty() && parent != wdir) {
        if (!EnsureDirExistsW(parent, err)) {
            return false;
        }
    }

    if (CreateDirectoryW(wdir.c_str(), nullptr) != FALSE) {
        return true;
    }
    const DWORD code = GetLastError();
    if (code == ERROR_ALREADY_EXISTS && DirExistsW(wdir)) {
        return true;
    }
    SetErr(err, FormatWin32Error("Failed to create directory '" + WideToUtf8(wdir) + "'", code));
    return false;
}

bool EnsureDirExistsUtf8(const std::string& dir, std::string* err = nullptr) {
    std::wstring wdir;
    if (!Utf8ToWide(dir, wdir) || wdir.empty()) {
        SetErr(err, "Invalid UTF-8 directory path");
        return false;
    }
    return EnsureDirExistsW(wdir, err);
}

bool IsDirPopulatedW(const std::wstring& wdir) noexcept {
    if (!DirExistsW(wdir)) {
        return false;
    }
    std::wstring pattern = wdir;
    if (!pattern.empty() && pattern.back() != L'\\') {
        pattern.push_back(L'\\');
    }
    pattern.push_back(L'*');

    WIN32_FIND_DATAW fd{};
    UniqueFindHandle fh(FindFirstFileW(pattern.c_str(), &fd));
    if (fh.h == INVALID_HANDLE_VALUE) {
        return false;
    }
    do {
        if (std::wstring_view(fd.cFileName) != L"." && std::wstring_view(fd.cFileName) != L"..") {
            return true;
        }
    } while (FindNextFileW(fh.h, &fd) != FALSE);
    return false;
}

bool ReadFileBytesUtf8(const std::string& path, std::string& out, std::string* err = nullptr) {
    out.clear();
    std::wstring wpath;
    if (path.empty() || !Utf8ToWide(path, wpath)) {
        SetErr(err, "Invalid file path");
        return false;
    }
    if (DirExistsW(wpath)) {
        SetErr(err, "Path is a directory, not a file: " + path);
        return false;
    }
    UniqueHandle fh(CreateFileW(
        wpath.c_str(),
        GENERIC_READ,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
        nullptr,
        OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL,
        nullptr
    ));
    if (!fh.Valid()) {
        SetErr(err, FormatWin32Error("Failed to open file '" + path + "'", GetLastError()));
        return false;
    }

    LARGE_INTEGER file_size{};
    if (GetFileSizeEx(fh.h, &file_size) == FALSE) {
        SetErr(err, FormatWin32Error("Failed to query file size '" + path + "'", GetLastError()));
        return false;
    }
    if (file_size.QuadPart < 0 || static_cast<std::uint64_t>(file_size.QuadPart) > kMaxJsonFileBytes) {
        SetErr(err, "File exceeds maximum allowed size: " + path);
        return false;
    }

    const std::size_t total_bytes = static_cast<std::size_t>(file_size.QuadPart);
    out.resize(total_bytes);
    std::size_t offset = 0u;
    while (offset < total_bytes) {
        const DWORD chunk = static_cast<DWORD>(
            std::min<std::size_t>(total_bytes - offset, static_cast<std::size_t>(1u << 20))
        );
        DWORD read_now = 0u;
        if (ReadFile(fh.h, out.data() + offset, chunk, &read_now, nullptr) == FALSE) {
            out.clear();
            SetErr(err, FormatWin32Error("Failed to read file '" + path + "'", GetLastError()));
            return false;
        }
        if (read_now == 0u) {
            break;
        }
        offset += read_now;
    }
    out.resize(offset);
    return true;
}

bool CopyFileUtf8(const std::string& src, const std::string& dst, std::string* err = nullptr) {
    std::wstring wsrc;
    std::wstring wdst;
    if (!Utf8ToWide(src, wsrc) || !Utf8ToWide(dst, wdst)) {
        SetErr(err, "Invalid UTF-8 path in CopyFile");
        return false;
    }
    const std::wstring dst_parent = ParentDirW(wdst);
    if (!dst_parent.empty() && !EnsureDirExistsW(dst_parent, err)) {
        return false;
    }
    if (CopyFileW(wsrc.c_str(), wdst.c_str(), FALSE) == FALSE) {
        SetErr(err, FormatWin32Error("Failed to copy '" + src + "' to '" + dst + "'", GetLastError()));
        return false;
    }
    return true;
}

bool MoveFileReplaceUtf8(const std::string& src, const std::string& dst, std::string* err = nullptr) {
    std::wstring wsrc;
    std::wstring wdst;
    if (!Utf8ToWide(src, wsrc) || !Utf8ToWide(dst, wdst)) {
        SetErr(err, "Invalid UTF-8 path in MoveFile");
        return false;
    }
    if (MoveFileExW(wsrc.c_str(), wdst.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) == FALSE) {
        SetErr(err, FormatWin32Error("Failed to move '" + src + "' to '" + dst + "'", GetLastError()));
        return false;
    }
    return true;
}

void DeleteFileBestEffortUtf8(const std::string& path) noexcept {
    std::wstring wpath;
    if (!path.empty() && Utf8ToWide(path, wpath)) {
        DeleteFileW(wpath.c_str());
    }
}

// Strict numeric parsers (locale-independent)
bool ParseStrictDouble(std::string_view raw, double& out) noexcept {
    std::string_view s = TrimAsciiWs(raw);
    if (s.empty()) {
        return false;
    }
    // std::from_chars does not accept leading '+'; allow it when followed by digit or '.'.
    if (s.front() == '+') {
        s.remove_prefix(1);
        if (s.empty() || !((s.front() >= '0' && s.front() <= '9') || s.front() == '.')) {
            return false;
        }
    }
    double val = 0.0;
    const char* first = s.data();
    const char* last = first + s.size();
    const auto [ptr, ec] = std::from_chars(first, last, val, std::chars_format::general);
    if (ec != std::errc{} || ptr != last || !std::isfinite(val)) {
        return false;
    }
    out = val;
    return true;
}

// Strict integer regex ^-?\d+$ matching AHK NormalizeHudConfig; clamps on int64 overflow.
bool ParseStrictInt64Digits(std::string_view raw, std::int64_t& out) noexcept {
    const std::string_view s = TrimAsciiWs(raw);
    if (s.empty()) {
        return false;
    }
    std::size_t idx = 0u;
    bool negative = false;
    if (s[0] == '-') {
        negative = true;
        idx = 1u;
    }
    if (idx >= s.size()) {
        return false;
    }
    for (std::size_t i = idx; i < s.size(); ++i) {
        if (s[i] < '0' || s[i] > '9') {
            return false;
        }
    }
    std::int64_t parsed = 0;
    const char* first = s.data();
    const char* last = first + s.size();
    const auto [ptr, ec] = std::from_chars(first, last, parsed, 10);
    if (ec == std::errc::result_out_of_range) {
        out = negative ? std::numeric_limits<std::int64_t>::min()
                       : std::numeric_limits<std::int64_t>::max();
        return true;
    }
    if (ec != std::errc{} || ptr != last) {
        return false;
    }
    out = parsed;
    return true;
}

// Unified read-only value traits for immutable (yyjson_val) and mutable (yyjson_mut_val) nodes.
template <typename ValT>
struct ValOps;

template <>
struct ValOps<const yyjson_val> {
    static bool IsNull(const yyjson_val* v) noexcept { return v == nullptr || yyjson_is_null(const_cast<yyjson_val*>(v)); }
    static bool IsBool(const yyjson_val* v) noexcept { return v != nullptr && yyjson_is_bool(const_cast<yyjson_val*>(v)); }
    static bool GetBool(const yyjson_val* v) noexcept { return yyjson_get_bool(const_cast<yyjson_val*>(v)); }
    static bool IsSint(const yyjson_val* v) noexcept { return v != nullptr && yyjson_is_sint(const_cast<yyjson_val*>(v)); }
    static std::int64_t GetSint(const yyjson_val* v) noexcept { return yyjson_get_sint(const_cast<yyjson_val*>(v)); }
    static bool IsUint(const yyjson_val* v) noexcept { return v != nullptr && yyjson_is_uint(const_cast<yyjson_val*>(v)); }
    static std::uint64_t GetUint(const yyjson_val* v) noexcept { return yyjson_get_uint(const_cast<yyjson_val*>(v)); }
    static bool IsReal(const yyjson_val* v) noexcept { return v != nullptr && yyjson_is_real(const_cast<yyjson_val*>(v)); }
    static double GetReal(const yyjson_val* v) noexcept { return yyjson_get_real(const_cast<yyjson_val*>(v)); }
    static bool IsStr(const yyjson_val* v) noexcept { return v != nullptr && yyjson_is_str(const_cast<yyjson_val*>(v)); }
    static std::string_view GetStr(const yyjson_val* v) noexcept {
        return std::string_view(yyjson_get_str(const_cast<yyjson_val*>(v)), yyjson_get_len(const_cast<yyjson_val*>(v)));
    }
    static bool IsObj(const yyjson_val* v) noexcept { return v != nullptr && yyjson_is_obj(const_cast<yyjson_val*>(v)); }
    static const yyjson_val* ObjGet(const yyjson_val* obj, const char* key) noexcept {
        return obj != nullptr ? yyjson_obj_get(const_cast<yyjson_val*>(obj), key) : nullptr;
    }
};

template <>
struct ValOps<const yyjson_mut_val> {
    static bool IsNull(const yyjson_mut_val* v) noexcept { return v == nullptr || yyjson_mut_is_null(const_cast<yyjson_mut_val*>(v)); }
    static bool IsBool(const yyjson_mut_val* v) noexcept { return v != nullptr && yyjson_mut_is_bool(const_cast<yyjson_mut_val*>(v)); }
    static bool GetBool(const yyjson_mut_val* v) noexcept { return yyjson_mut_get_bool(const_cast<yyjson_mut_val*>(v)); }
    static bool IsSint(const yyjson_mut_val* v) noexcept { return v != nullptr && yyjson_mut_is_sint(const_cast<yyjson_mut_val*>(v)); }
    static std::int64_t GetSint(const yyjson_mut_val* v) noexcept { return yyjson_mut_get_sint(const_cast<yyjson_mut_val*>(v)); }
    static bool IsUint(const yyjson_mut_val* v) noexcept { return v != nullptr && yyjson_mut_is_uint(const_cast<yyjson_mut_val*>(v)); }
    static std::uint64_t GetUint(const yyjson_mut_val* v) noexcept { return yyjson_mut_get_uint(const_cast<yyjson_mut_val*>(v)); }
    static bool IsReal(const yyjson_mut_val* v) noexcept { return v != nullptr && yyjson_mut_is_real(const_cast<yyjson_mut_val*>(v)); }
    static double GetReal(const yyjson_mut_val* v) noexcept { return yyjson_mut_get_real(const_cast<yyjson_mut_val*>(v)); }
    static bool IsStr(const yyjson_mut_val* v) noexcept { return v != nullptr && yyjson_mut_is_str(const_cast<yyjson_mut_val*>(v)); }
    static std::string_view GetStr(const yyjson_mut_val* v) noexcept {
        return std::string_view(yyjson_mut_get_str(const_cast<yyjson_mut_val*>(v)), yyjson_mut_get_len(const_cast<yyjson_mut_val*>(v)));
    }
    static bool IsObj(const yyjson_mut_val* v) noexcept { return v != nullptr && yyjson_mut_is_obj(const_cast<yyjson_mut_val*>(v)); }
    static const yyjson_mut_val* ObjGet(const yyjson_mut_val* obj, const char* key) noexcept {
        return obj != nullptr ? yyjson_mut_obj_get(const_cast<yyjson_mut_val*>(obj), key) : nullptr;
    }
};

template <typename ValT>
int ToBoolIntImpl(ValT* val, int fallback) {
    using Ops = ValOps<ValT>;
    const int fb = (fallback != 0) ? 1 : 0;
    if (Ops::IsNull(val)) {
        return fb;
    }
    if (Ops::IsBool(val)) {
        return Ops::GetBool(val) ? 1 : 0;
    }
    if (Ops::IsSint(val)) {
        return Ops::GetSint(val) != 0 ? 1 : 0;
    }
    if (Ops::IsUint(val)) {
        return Ops::GetUint(val) != 0u ? 1 : 0;
    }
    if (Ops::IsReal(val)) {
        const double d = Ops::GetReal(val);
        return (std::isfinite(d) && d != 0.0) ? 1 : 0;
    }
    if (Ops::IsStr(val)) {
        const std::string_view s = TrimAsciiWs(Ops::GetStr(val));
        if (s.empty()) {
            return fb;
        }
        const std::string low = ToLowerAscii(s);
        if (low == "true" || low == "yes" || low == "on") {
            return 1;
        }
        if (low == "false" || low == "no" || low == "off") {
            return 0;
        }
        double num = 0.0;
        if (ParseStrictDouble(s, num)) {
            return num != 0.0 ? 1 : 0;
        }
        return fb;
    }
    return fb;
}

template <typename ValT>
bool TryExtractDouble(ValT* val, double& out) noexcept {
    using Ops = ValOps<ValT>;
    if (Ops::IsNull(val) || Ops::IsBool(val)) {
        return false;
    }
    if (Ops::IsSint(val)) {
        out = static_cast<double>(Ops::GetSint(val));
        return true;
    }
    if (Ops::IsUint(val)) {
        out = static_cast<double>(Ops::GetUint(val));
        return true;
    }
    if (Ops::IsReal(val)) {
        const double d = Ops::GetReal(val);
        if (!std::isfinite(d)) {
            return false;
        }
        out = d;
        return true;
    }
    if (Ops::IsStr(val)) {
        return ParseStrictDouble(Ops::GetStr(val), out);
    }
    return false;
}

template <typename ValT>
bool TryExtractHudInt64(ValT* val, std::int64_t& out) noexcept {
    using Ops = ValOps<ValT>;
    if (Ops::IsNull(val) || Ops::IsBool(val)) {
        return false;
    }
    if (Ops::IsSint(val)) {
        out = Ops::GetSint(val);
        return true;
    }
    if (Ops::IsUint(val)) {
        const std::uint64_t u = Ops::GetUint(val);
        out = u > static_cast<std::uint64_t>(std::numeric_limits<std::int64_t>::max())
                  ? std::numeric_limits<std::int64_t>::max()
                  : static_cast<std::int64_t>(u);
        return true;
    }
    if (Ops::IsStr(val)) {
        return ParseStrictInt64Digits(Ops::GetStr(val), out);
    }
    return false;
}

template <typename ValT>
int ClampHudInt(ValT* val, int lo, int hi, int fallback) noexcept {
    std::int64_t n = 0;
    if (!TryExtractHudInt64(val, n)) {
        return fallback;
    }
    if (n < static_cast<std::int64_t>(lo)) {
        return lo;
    }
    if (n > static_cast<std::int64_t>(hi)) {
        return hi;
    }
    return static_cast<int>(n);
}

template <typename ValT>
double ClampFloat(ValT* val, double lo, double hi, double fallback) noexcept {
    double n = 0.0;
    if (!TryExtractDouble(val, n)) {
        return fallback;
    }
    if (n < lo) {
        return lo;
    }
    if (n > hi) {
        return hi;
    }
    return n;
}

template <typename ValT>
int ClampRoundedInt(ValT* val, int lo, int hi, int fallback) noexcept {
    double n = 0.0;
    if (!TryExtractDouble(val, n)) {
        return fallback;
    }
    const double rounded = std::round(n);
    if (rounded < static_cast<double>(lo)) {
        return lo;
    }
    if (rounded > static_cast<double>(hi)) {
        return hi;
    }
    return static_cast<int>(rounded);
}

template <typename ValT>
HudConfig NormalizeHudConfigImpl(ValT* raw) {
    using Ops = ValOps<ValT>;
    HudConfig cfg;
    if (!Ops::IsObj(raw)) {
        return cfg;
    }

    ValT* en_v = Ops::ObjGet(raw, "Enabled");
    if (en_v != nullptr) {
        if (Ops::IsBool(en_v)) {
            cfg.enabled = Ops::GetBool(en_v) ? 1 : 0;
        } else {
            std::int64_t en_i = 0;
            if (TryExtractHudInt64(en_v, en_i)) {
                cfg.enabled = (en_i != 0) ? 1 : 0;
            } else {
                cfg.enabled = ToBoolIntImpl(en_v, 1);
            }
        }
    }

    cfg.font_size = ClampHudInt(Ops::ObjGet(raw, "FontSize"), 10, 18, 12);
    cfg.input_transparency = ClampHudInt(Ops::ObjGet(raw, "InputTransparency"), 0, 255, 127);
    cfg.list_transparency = ClampHudInt(Ops::ObjGet(raw, "ListTransparency"), 0, 255, 242);
    cfg.hover_transparency = ClampHudInt(Ops::ObjGet(raw, "HoverTransparency"), 0, 255, 0);
    cfg.hover_transparency = std::min({cfg.hover_transparency, cfg.input_transparency, cfg.list_transparency});

    {
        std::int64_t th = 5;
        if (TryExtractHudInt64(Ops::ObjGet(raw, "TextHint"), th) && (th == 2 || th == 5)) {
            cfg.text_hint = static_cast<int>(th);
        } else {
            cfg.text_hint = 5;
        }
    }

    {
        ValT* dm_v = Ops::ObjGet(raw, "DockMode");
        if (Ops::IsStr(dm_v) && ToLowerAscii(TrimAsciiWs(Ops::GetStr(dm_v))) == "bottom") {
            cfg.dock_mode = "bottom";
        } else {
            cfg.dock_mode = "cursor";
        }
    }

    cfg.bottom_input_transparency = ClampHudInt(Ops::ObjGet(raw, "BottomInputTransparency"), 0, 255, 90);
    cfg.bottom_list_transparency = ClampHudInt(Ops::ObjGet(raw, "BottomListTransparency"), 0, 255, 200);
    cfg.bottom_hover_transparency = ClampHudInt(Ops::ObjGet(raw, "BottomHoverTransparency"), 0, 255, 10);
    cfg.bottom_hover_transparency = std::min({
        cfg.bottom_hover_transparency,
        cfg.bottom_input_transparency,
        cfg.bottom_list_transparency
    });

    return cfg;
}

template <typename ValT>
EdgeAdvisorConfig NormalizeEdgeAdvisorConfigImpl(ValT* raw) {
    using Ops = ValOps<ValT>;
    EdgeAdvisorConfig cfg;
    if (!Ops::IsObj(raw)) {
        return cfg;
    }

    cfg.scope = "body";
    cfg.angle_tol_deg = ClampFloat(Ops::ObjGet(raw, "angle_tol_deg"), 0.0, 89.0, 5.0);

    {
        double len_n = 0.0;
        if (TryExtractDouble(Ops::ObjGet(raw, "len_tol_mm"), len_n)) {
            if (len_n < 0.0) {
                cfg.len_tol_mm = -1.0;
            } else if (len_n > 1000.0) {
                cfg.len_tol_mm = 1000.0;
            } else {
                cfg.len_tol_mm = len_n;
            }
        } else {
            cfg.len_tol_mm = 0.1;
        }
    }

    cfg.sharp_angle_tol_deg = ClampFloat(Ops::ObjGet(raw, "sharp_angle_tol_deg"), 0.5, 89.0, 5.0);
    cfg.strict_dir_tol_deg = ClampFloat(Ops::ObjGet(raw, "strict_dir_tol_deg"), 0.01, 10.0, 0.1);
    cfg.strict_len_tol_mm = ClampFloat(Ops::ObjGet(raw, "strict_len_tol_mm"), 0.001, 10.0, 0.01);
    cfg.keep_unknown_sharp = (ToBoolIntImpl(Ops::ObjGet(raw, "keep_unknown_sharp"), 1) != 0);
    cfg.allow_dialog_mode = (ToBoolIntImpl(Ops::ObjGet(raw, "allow_dialog_mode"), 0) != 0);
    cfg.debounce_ms = ClampRoundedInt(Ops::ObjGet(raw, "debounce_ms"), 50, 2000, 200);
    cfg.poll_ms = ClampRoundedInt(Ops::ObjGet(raw, "poll_ms"), 100, 2000, 200);
    cfg.max_edges = ClampRoundedInt(Ops::ObjGet(raw, "max_edges"), 50, 10000, 2500);
    cfg.max_ms = ClampRoundedInt(Ops::ObjGet(raw, "max_ms"), 200, 20000, 3500);

    ValT* b27_v = Ops::ObjGet(raw, "b27_graphic_dir");
    if (Ops::IsStr(b27_v)) {
        cfg.b27_graphic_dir = std::string(TrimAsciiWs(Ops::GetStr(b27_v)));
    }
    return cfg;
}

// yyjson mutable object helpers
void MutObjPutVal(yyjson_mut_doc* doc, yyjson_mut_val* obj, std::string_view key, yyjson_mut_val* val) {
    const char* key_ptr = key.data() != nullptr ? key.data() : "";
    yyjson_mut_val* k = yyjson_mut_strncpy(doc, key_ptr, key.size());
    yyjson_mut_obj_put(obj, k, val);
}

void MutObjPutStr(yyjson_mut_doc* doc, yyjson_mut_val* obj, std::string_view key, std::string_view val) {
    const char* val_ptr = val.data() != nullptr ? val.data() : "";
    MutObjPutVal(doc, obj, key, yyjson_mut_strncpy(doc, val_ptr, val.size()));
}

void MutObjPutInt(yyjson_mut_doc* doc, yyjson_mut_val* obj, std::string_view key, std::int64_t val) {
    MutObjPutVal(doc, obj, key, yyjson_mut_sint(doc, val));
}

void MutObjPutReal(yyjson_mut_doc* doc, yyjson_mut_val* obj, std::string_view key, double val) {
    MutObjPutVal(doc, obj, key, yyjson_mut_real(doc, val));
}

void MutObjPutBool(yyjson_mut_doc* doc, yyjson_mut_val* obj, std::string_view key, bool val) {
    MutObjPutVal(doc, obj, key, yyjson_mut_bool(doc, val));
}

yyjson_mut_val* EnsureMutSubObj(yyjson_mut_doc* doc, yyjson_mut_val* parent, std::string_view key) {
    yyjson_mut_val* existing = yyjson_mut_obj_getn(parent, key.data(), key.size());
    if (existing != nullptr && yyjson_mut_is_obj(existing)) {
        return existing;
    }
    yyjson_mut_val* sub = yyjson_mut_obj(doc);
    MutObjPutVal(doc, parent, key, sub);
    return sub;
}

void WriteNormalizedHudToObj(yyjson_mut_doc* doc, yyjson_mut_val* hud_obj, const HudConfig& norm) {
    yyjson_mut_obj_remove_key(hud_obj, "InputAlpha");
    yyjson_mut_obj_remove_key(hud_obj, "ListAlpha");
    MutObjPutInt(doc, hud_obj, "Enabled", norm.enabled);
    MutObjPutInt(doc, hud_obj, "FontSize", norm.font_size);
    MutObjPutInt(doc, hud_obj, "InputTransparency", norm.input_transparency);
    MutObjPutInt(doc, hud_obj, "ListTransparency", norm.list_transparency);
    MutObjPutInt(doc, hud_obj, "HoverTransparency", norm.hover_transparency);
    MutObjPutInt(doc, hud_obj, "TextHint", norm.text_hint);
    MutObjPutStr(doc, hud_obj, "DockMode", norm.dock_mode);
    MutObjPutInt(doc, hud_obj, "BottomInputTransparency", norm.bottom_input_transparency);
    MutObjPutInt(doc, hud_obj, "BottomListTransparency", norm.bottom_list_transparency);
    MutObjPutInt(doc, hud_obj, "BottomHoverTransparency", norm.bottom_hover_transparency);
}

void WriteNormalizedEdgeAdvisorToObj(
    yyjson_mut_doc* doc,
    yyjson_mut_val* ea_obj,
    const EdgeAdvisorConfig& norm,
    bool include_b27_graphic_dir,
    std::string_view b27_dir_override
) {
    MutObjPutStr(doc, ea_obj, "scope", norm.scope);
    MutObjPutReal(doc, ea_obj, "angle_tol_deg", norm.angle_tol_deg);
    MutObjPutReal(doc, ea_obj, "len_tol_mm", norm.len_tol_mm);
    MutObjPutReal(doc, ea_obj, "sharp_angle_tol_deg", norm.sharp_angle_tol_deg);
    MutObjPutReal(doc, ea_obj, "strict_dir_tol_deg", norm.strict_dir_tol_deg);
    MutObjPutReal(doc, ea_obj, "strict_len_tol_mm", norm.strict_len_tol_mm);
    MutObjPutBool(doc, ea_obj, "keep_unknown_sharp", norm.keep_unknown_sharp);
    MutObjPutBool(doc, ea_obj, "allow_dialog_mode", norm.allow_dialog_mode);
    MutObjPutInt(doc, ea_obj, "debounce_ms", norm.debounce_ms);
    MutObjPutInt(doc, ea_obj, "poll_ms", norm.poll_ms);
    MutObjPutInt(doc, ea_obj, "max_edges", norm.max_edges);
    MutObjPutInt(doc, ea_obj, "max_ms", norm.max_ms);
    if (include_b27_graphic_dir) {
        MutObjPutStr(doc, ea_obj, "b27_graphic_dir", b27_dir_override);
    } else {
        yyjson_mut_obj_remove_key(ea_obj, "b27_graphic_dir");
    }
}

bool SerializeMutDocPretty(const yyjson_mut_doc* doc, std::string& out, std::string* err = nullptr) {
    out.clear();
    if (doc == nullptr) {
        SetErr(err, "Cannot serialize null JSON document");
        return false;
    }
    std::size_t out_len = 0u;
    yyjson_write_err write_err{};
    rpc::YyjsonBufferPtr raw(yyjson_mut_write_opts(
        doc,
        YYJSON_WRITE_PRETTY_TWO_SPACES | YYJSON_WRITE_NEWLINE_AT_END,
        nullptr,
        &out_len,
        &write_err
    ));
    if (!raw) {
        SetErr(err, std::string("Failed to serialize JSON: ") + (write_err.msg != nullptr ? write_err.msg : "unknown error"));
        return false;
    }
    out.assign(raw.get(), out_len);
    return true;
}

rpc::YyjsonMutDocPtr MakeEmptyObjectDoc() {
    rpc::YyjsonMutDocPtr doc(yyjson_mut_doc_new(nullptr));
    if (doc) {
        yyjson_mut_doc_set_root(doc.get(), yyjson_mut_obj(doc.get()));
    }
    return doc;
}

rpc::YyjsonMutDocPtr CreateDefaultSyncDoc() {
    rpc::YyjsonMutDocPtr doc = MakeEmptyObjectDoc();
    yyjson_mut_val* root = yyjson_mut_doc_get_root(doc.get());

    MutObjPutInt(doc.get(), root, "schema_version", kSchemaVersion);

    yyjson_mut_val* general = EnsureMutSubObj(doc.get(), root, "general");
    MutObjPutInt(doc.get(), general, "debug", 0);

    yyjson_mut_val* user_conf = EnsureMutSubObj(doc.get(), root, "user_conf");
    MutObjPutStr(doc.get(), user_conf, "commands_file", "commands.json");

    yyjson_mut_val* everything = EnsureMutSubObj(doc.get(), root, "Everything");
    MutObjPutInt(doc.get(), everything, "Enabled", 0);
    MutObjPutStr(doc.get(), everything, "Hotkey", "");

    yyjson_mut_val* auto_ime = EnsureMutSubObj(doc.get(), root, "AutoIME");
    MutObjPutInt(doc.get(), auto_ime, "Enabled", 1);
    MutObjPutStr(doc.get(), auto_ime, "AUTOCAD", "ACAD.exe");
    MutObjPutStr(doc.get(), auto_ime, "CATIA", "CNEXT.exe");

    yyjson_mut_val* catia_engine = EnsureMutSubObj(doc.get(), root, "CATIAEngine");
    MutObjPutStr(doc.get(), catia_engine, "Mode", "legacy");
    MutObjPutInt(doc.get(), catia_engine, "UseCOM", 0);
    MutObjPutInt(doc.get(), catia_engine, "UseCOMWorkbench", 1);
    MutObjPutStr(doc.get(), catia_engine, "BifrostModule", "");
    MutObjPutStr(doc.get(), catia_engine, "BifrostSymbol", "");

    yyjson_mut_val* catia_mbutton = EnsureMutSubObj(doc.get(), root, "CatiaMButton");
    MutObjPutInt(doc.get(), catia_mbutton, "Enabled", 0);

    yyjson_mut_val* calculator = EnsureMutSubObj(doc.get(), root, "Calculator");
    MutObjPutInt(doc.get(), calculator, "Enabled", 0);
    MutObjPutStr(doc.get(), calculator, "Hotkey", "");

    yyjson_mut_val* volume = EnsureMutSubObj(doc.get(), root, "Volume");
    MutObjPutInt(doc.get(), volume, "Enabled", 0);

    yyjson_mut_val* win_wheel = EnsureMutSubObj(doc.get(), root, "WinWheel");
    MutObjPutInt(doc.get(), win_wheel, "Enabled", 1);

    yyjson_mut_val* updater = EnsureMutSubObj(doc.get(), root, "Updater");
    MutObjPutInt(doc.get(), updater, "Enabled", 1);
    MutObjPutStr(doc.get(), updater, "Channel", "Release");
    MutObjPutStr(doc.get(), updater, "SkippedVersion", "");

    yyjson_mut_val* actions = EnsureMutSubObj(doc.get(), root, "Actions");
    MutObjPutVal(doc.get(), actions, "States", yyjson_mut_obj(doc.get()));
    MutObjPutVal(doc.get(), actions, "Disabled", yyjson_mut_arr(doc.get()));

    MutObjPutVal(doc.get(), root, "WindowRules", yyjson_mut_arr(doc.get()));

    return doc;
}

bool HasSchemaVersionAtLeast2(const yyjson_val* root) noexcept {
    if (root == nullptr || !yyjson_is_obj(const_cast<yyjson_val*>(root))) {
        return false;
    }
    yyjson_val* ver = yyjson_obj_get(const_cast<yyjson_val*>(root), "schema_version");
    if (ver == nullptr) {
        return false;
    }
    if (yyjson_is_sint(ver)) {
        return yyjson_get_sint(ver) >= kSchemaVersion;
    }
    if (yyjson_is_uint(ver)) {
        return yyjson_get_uint(ver) >= static_cast<std::uint64_t>(kSchemaVersion);
    }
    return false;
}

// Converts a scalar yyjson_val to string (used for tolerant .state / updater_state import).
bool TryConvertScalarToString(const yyjson_val* val, std::string& out) {
    out.clear();
    if (val == nullptr || yyjson_is_null(const_cast<yyjson_val*>(val))) {
        return false;
    }
    if (yyjson_is_str(const_cast<yyjson_val*>(val))) {
        out.assign(yyjson_get_str(const_cast<yyjson_val*>(val)), yyjson_get_len(const_cast<yyjson_val*>(val)));
        return !out.empty();
    }
    if (yyjson_is_bool(const_cast<yyjson_val*>(val))) {
        out = yyjson_get_bool(const_cast<yyjson_val*>(val)) ? "1" : "0";
        return true;
    }
    if (yyjson_is_sint(const_cast<yyjson_val*>(val))) {
        out = std::to_string(yyjson_get_sint(const_cast<yyjson_val*>(val)));
        return true;
    }
    if (yyjson_is_uint(const_cast<yyjson_val*>(val))) {
        out = std::to_string(yyjson_get_uint(const_cast<yyjson_val*>(val)));
        return true;
    }
    return false;
}

struct LocalPresence {
    bool has_config_dir = false;
    bool has_startup = false;
    bool has_desktop_shortcut = false;
    bool has_everything_path = false;
    bool has_b27_graphic_dir = false;
};

void ParseLocalJsonObject(
    const yyjson_val* root,
    std::string_view default_config_dir,
    LocalConfig& out_local,
    LocalPresence& out_presence
) {
    if (root == nullptr || !yyjson_is_obj(const_cast<yyjson_val*>(root))) {
        return;
    }
    yyjson_val* r = const_cast<yyjson_val*>(root);

    if (yyjson_val* v = yyjson_obj_get(r, "config_dir"); v != nullptr && yyjson_is_str(v)) {
        const std::string norm = NormalizeDirPath(std::string_view(yyjson_get_str(v), yyjson_get_len(v)));
        out_local.config_dir = (!norm.empty() && !PathsEqual(norm, default_config_dir)) ? norm : std::string{};
        out_presence.has_config_dir = !out_local.config_dir.empty();
    }
    if (yyjson_val* v = yyjson_obj_get(r, "startup"); v != nullptr) {
        out_local.startup = ToBoolInt(v, 0);
        out_presence.has_startup = true;
    }
    if (yyjson_val* v = yyjson_obj_get(r, "desktop_shortcut"); v != nullptr) {
        out_local.desktop_shortcut = ToBoolInt(v, 0);
        out_presence.has_desktop_shortcut = true;
    }
    if (yyjson_val* v = yyjson_obj_get(r, "everything_path"); v != nullptr && yyjson_is_str(v)) {
        out_local.everything_path.assign(yyjson_get_str(v), yyjson_get_len(v));
        out_presence.has_everything_path = !out_local.everything_path.empty();
    }
    if (yyjson_val* v = yyjson_obj_get(r, "b27_graphic_dir"); v != nullptr && yyjson_is_str(v)) {
        out_local.b27_graphic_dir = std::string(TrimAsciiWs(std::string_view(yyjson_get_str(v), yyjson_get_len(v))));
        out_presence.has_b27_graphic_dir = !out_local.b27_graphic_dir.empty();
    }

    // Tolerant read of updater_state (corrupt/non-object falls back to empty map).
    out_local.updater_state.clear();
    if (yyjson_val* us = yyjson_obj_get(r, "updater_state"); us != nullptr && yyjson_is_obj(us)) {
        yyjson_obj_iter iter = yyjson_obj_iter_with(us);
        yyjson_val* key = nullptr;
        while ((key = yyjson_obj_iter_next(&iter)) != nullptr) {
            yyjson_val* val = yyjson_obj_iter_get_val(key);
            const std::string_view k_sv(yyjson_get_str(key), yyjson_get_len(key));
            if (k_sv.empty()) {
                continue;
            }
            std::string v_str;
            if (TryConvertScalarToString(val, v_str)) {
                out_local.updater_state[std::string(k_sv)] = std::move(v_str);
            }
        }
    }
}

void ExtractLegacyLocalFieldsWithoutClobber(
    const yyjson_val* legacy_cfg,
    std::string_view default_config_dir,
    LocalConfig& local,
    const LocalPresence& existing_presence
) {
    if (legacy_cfg == nullptr || !yyjson_is_obj(const_cast<yyjson_val*>(legacy_cfg))) {
        return;
    }
    yyjson_val* r = const_cast<yyjson_val*>(legacy_cfg);

    // 1. config_dir: UserConf.配置目录 or user_conf.config_dir
    if (!existing_presence.has_config_dir && local.config_dir.empty()) {
        yyjson_val* cand = nullptr;
        if (yyjson_val* uc = yyjson_obj_get(r, "UserConf"); uc != nullptr && yyjson_is_obj(uc)) {
            cand = yyjson_obj_get(uc, "\xE9\x85\x8D\xE7\xBD\xAE\xE7\x9B\xAE\xE5\xBD\x95"); // 配置目录
            if (cand == nullptr) {
                cand = yyjson_obj_get(uc, "config_dir");
            }
        }
        if (cand == nullptr) {
            if (yyjson_val* uc = yyjson_obj_get(r, "user_conf"); uc != nullptr && yyjson_is_obj(uc)) {
                cand = yyjson_obj_get(uc, "config_dir");
                if (cand == nullptr) {
                    cand = yyjson_obj_get(uc, "\xE9\x85\x8D\xE7\xBD\xAE\xE7\x9B\xAE\xE5\xBD\x95"); // 配置目录
                }
            }
        }
        if (cand != nullptr && yyjson_is_str(cand)) {
            const std::string norm = NormalizeDirPath(std::string_view(yyjson_get_str(cand), yyjson_get_len(cand)));
            if (!norm.empty() && !PathsEqual(norm, default_config_dir)) {
                local.config_dir = norm;
            }
        }
    }

    // 2. startup & 3. desktop_shortcut: General.Startup / General.DesktopShortcut
    {
        yyjson_val* gen = yyjson_obj_get(r, "General");
        yyjson_val* gen_lo = yyjson_obj_get(r, "general");

        if (!existing_presence.has_startup) {
            yyjson_val* v = (gen != nullptr && yyjson_is_obj(gen)) ? yyjson_obj_get(gen, "Startup") : nullptr;
            if (v == nullptr && gen != nullptr && yyjson_is_obj(gen)) {
                v = yyjson_obj_get(gen, "startup");
            }
            if (v == nullptr && gen_lo != nullptr && yyjson_is_obj(gen_lo)) {
                v = yyjson_obj_get(gen_lo, "startup");
            }
            if (v != nullptr) {
                local.startup = ToBoolInt(v, 0);
            }
        }

        if (!existing_presence.has_desktop_shortcut) {
            yyjson_val* v = (gen != nullptr && yyjson_is_obj(gen)) ? yyjson_obj_get(gen, "DesktopShortcut") : nullptr;
            if (v == nullptr && gen != nullptr && yyjson_is_obj(gen)) {
                v = yyjson_obj_get(gen, "desktop_shortcut");
            }
            if (v == nullptr && gen_lo != nullptr && yyjson_is_obj(gen_lo)) {
                v = yyjson_obj_get(gen_lo, "desktop_shortcut");
            }
            if (v != nullptr) {
                local.desktop_shortcut = ToBoolInt(v, 0);
            }
        }
    }

    // 4. everything_path: Everything.Path
    if (!existing_presence.has_everything_path && local.everything_path.empty()) {
        if (yyjson_val* ev = yyjson_obj_get(r, "Everything"); ev != nullptr && yyjson_is_obj(ev)) {
            yyjson_val* p = yyjson_obj_get(ev, "Path");
            if (p == nullptr) {
                p = yyjson_obj_get(ev, "path");
            }
            if (p != nullptr && yyjson_is_str(p)) {
                local.everything_path.assign(yyjson_get_str(p), yyjson_get_len(p));
            }
        }
    }

    // 5. b27_graphic_dir: EdgeAdvisor.b27_graphic_dir
    if (!existing_presence.has_b27_graphic_dir && local.b27_graphic_dir.empty()) {
        if (yyjson_val* ea = yyjson_obj_get(r, "EdgeAdvisor"); ea != nullptr && yyjson_is_obj(ea)) {
            yyjson_val* b = yyjson_obj_get(ea, "b27_graphic_dir");
            if (b != nullptr && yyjson_is_str(b)) {
                local.b27_graphic_dir = std::string(TrimAsciiWs(std::string_view(yyjson_get_str(b), yyjson_get_len(b))));
            }
        }
    }
}

void ImportLegacyStateTolerant(
    const std::string& state_path,
    const yyjson_val* fallback_cfg_primary,
    const yyjson_val* fallback_cfg_secondary,
    std::map<std::string, std::string>& updater_state
) {
    if (FileExistsUtf8(state_path)) {
        std::string raw;
        if (ReadFileBytesUtf8(state_path, raw, nullptr)) {
            std::string_view sv(raw);
            if (sv.size() >= 3u &&
                static_cast<unsigned char>(sv[0]) == 0xEFu &&
                static_cast<unsigned char>(sv[1]) == 0xBBu &&
                static_cast<unsigned char>(sv[2]) == 0xBFu) {
                sv.remove_prefix(3u);
            }
            if (!TrimAsciiWs(sv).empty()) {
                yyjson_read_err rerr{};
                rpc::YyjsonDocPtr state_doc(yyjson_read_opts(
                    const_cast<char*>(sv.data()),
                    sv.size(),
                    YYJSON_READ_NOFLAG,
                    nullptr,
                    &rerr
                ));
                if (state_doc) {
                    yyjson_val* root = yyjson_doc_get_root(state_doc.get());
                    if (root != nullptr && yyjson_is_obj(root)) {
                        yyjson_obj_iter iter = yyjson_obj_iter_with(root);
                        yyjson_val* key = nullptr;
                        while ((key = yyjson_obj_iter_next(&iter)) != nullptr) {
                            yyjson_val* val = yyjson_obj_iter_get_val(key);
                            const std::string k_str(yyjson_get_str(key), yyjson_get_len(key));
                            if (k_str.empty()) {
                                continue;
                            }
                            if (updater_state.find(k_str) != updater_state.end() && !updater_state[k_str].empty()) {
                                continue;
                            }
                            std::string v_str;
                            if (TryConvertScalarToString(val, v_str)) {
                                updater_state[k_str] = std::move(v_str);
                            }
                        }
                    }
                }
            }
        }
    }

    // Fallback: import Updater.LastCheckTime from legacy config.json if .state lacked it.
    if (updater_state.find("LastCheckTime") == updater_state.end() || updater_state["LastCheckTime"].empty()) {
        auto try_extract_lct = [&](const yyjson_val* cfg) -> bool {
            if (cfg == nullptr || !yyjson_is_obj(const_cast<yyjson_val*>(cfg))) {
                return false;
            }
            yyjson_val* upd = yyjson_obj_get(const_cast<yyjson_val*>(cfg), "Updater");
            if (upd == nullptr || !yyjson_is_obj(upd)) {
                return false;
            }
            yyjson_val* lct = yyjson_obj_get(upd, "LastCheckTime");
            if (lct == nullptr) {
                lct = yyjson_obj_get(upd, "last_check_time");
            }
            std::string v_str;
            if (TryConvertScalarToString(lct, v_str)) {
                updater_state["LastCheckTime"] = std::move(v_str);
                return true;
            }
            return false;
        };
        if (!try_extract_lct(fallback_cfg_primary)) {
            try_extract_lct(fallback_cfg_secondary);
        }
    }
}

void CanonicalizeLegacyKeysInSyncObj(yyjson_mut_doc* doc, yyjson_mut_val* root, bool legacy_overrides_existing) {
    if (doc == nullptr || root == nullptr || !yyjson_mut_is_obj(root)) {
        return;
    }

    // 1. Legacy "通用" -> canonical "general"
    constexpr const char* kLegacyGeneralSection = "\xE9\x80\x9A\xE7\x94\xA8"; // 通用
    if (yyjson_mut_val* zh_gen = yyjson_mut_obj_get(root, kLegacyGeneralSection);
        zh_gen != nullptr && yyjson_mut_is_obj(zh_gen)) {
        yyjson_mut_val* gen = EnsureMutSubObj(doc, root, "general");

        struct Entry {
            std::string key;
            yyjson_mut_val* val;
        };
        std::vector<Entry> entries;
        yyjson_mut_obj_iter iter = yyjson_mut_obj_iter_with(zh_gen);
        yyjson_mut_val* k = nullptr;
        while ((k = yyjson_mut_obj_iter_next(&iter)) != nullptr) {
            yyjson_mut_val* v = yyjson_mut_obj_iter_get_val(k);
            entries.push_back(Entry{std::string(yyjson_mut_get_str(k), yyjson_mut_get_len(k)), v});
        }

        bool has_upper_debug = false;
        for (const auto& e : entries) {
            if (e.key == "DEBUG") {
                has_upper_debug = true;
                break;
            }
        }

        for (const auto& e : entries) {
            std::string target_key = e.key;
            bool is_debug = false;
            if (e.key == "DEBUG") {
                target_key = "debug";
                is_debug = true;
            } else if (e.key == "Debug") {
                if (has_upper_debug) {
                    continue; // Drop stray mixed-case duplicate; DEBUG wins.
                }
                target_key = "debug";
                is_debug = true;
            } else if (e.key == "EmptySpaceMode") {
                target_key = "empty_space_mode";
            } else if (e.key == "AntiStickyDelay") {
                target_key = "anti_sticky_delay";
            } else if (e.key == "EnterMode") {
                target_key = "enter_mode";
            }

            if (!legacy_overrides_existing &&
                yyjson_mut_obj_getn(gen, target_key.data(), target_key.size()) != nullptr) {
                continue;
            }
            if (is_debug) {
                MutObjPutInt(doc, gen, target_key, ToBoolIntMut(e.val, 0));
            } else {
                yyjson_mut_val* copied = yyjson_mut_val_mut_copy(doc, e.val);
                if (copied != nullptr) {
                    MutObjPutVal(doc, gen, target_key, copied);
                }
            }
        }
        yyjson_mut_obj_remove_key(root, kLegacyGeneralSection);
    }

    // 2. Legacy "UserConf" -> canonical "user_conf"
    constexpr const char* kLegacyCommandsKey = "\xE5\x91\xBD\xE4\xBB\xA4\xE9\x85\x8D\xE7\xBD\xAE"; // 命令配置
    constexpr const char* kLegacyConfigDirKey = "\xE9\x85\x8D\xE7\xBD\xAE\xE7\x9B\xAE\xE5\xBD\x95"; // 配置目录
    if (yyjson_mut_val* old_uc = yyjson_mut_obj_get(root, "UserConf");
        old_uc != nullptr && yyjson_mut_is_obj(old_uc)) {
        yyjson_mut_val* uc = EnsureMutSubObj(doc, root, "user_conf");

        struct Entry {
            std::string key;
            yyjson_mut_val* val;
        };
        std::vector<Entry> entries;
        yyjson_mut_obj_iter iter = yyjson_mut_obj_iter_with(old_uc);
        yyjson_mut_val* k = nullptr;
        while ((k = yyjson_mut_obj_iter_next(&iter)) != nullptr) {
            yyjson_mut_val* v = yyjson_mut_obj_iter_get_val(k);
            entries.push_back(Entry{std::string(yyjson_mut_get_str(k), yyjson_mut_get_len(k)), v});
        }

        for (const auto& e : entries) {
            if (e.key == kLegacyConfigDirKey || e.key == "config_dir") {
                continue; // local-only: never transfer to sync
            }
            std::string target_key = e.key;
            bool is_cmd_file = false;
            if (e.key == kLegacyCommandsKey || e.key == "commands_file") {
                target_key = "commands_file";
                is_cmd_file = true;
            }
            if (!legacy_overrides_existing &&
                yyjson_mut_obj_getn(uc, target_key.data(), target_key.size()) != nullptr) {
                continue;
            }
            if (is_cmd_file) {
                std::string sanitized = "commands.json";
                if (yyjson_mut_is_str(e.val)) {
                    sanitized = SanitizeCommandsFilename(
                        std::string_view(yyjson_mut_get_str(e.val), yyjson_mut_get_len(e.val))
                    );
                }
                MutObjPutStr(doc, uc, "commands_file", sanitized);
            } else {
                yyjson_mut_val* copied = yyjson_mut_val_mut_copy(doc, e.val);
                if (copied != nullptr) {
                    MutObjPutVal(doc, uc, target_key, copied);
                }
            }
        }
        yyjson_mut_obj_remove_key(root, "UserConf");
    }
}

void StripLocalAndTransientKeysFromSyncObj(yyjson_mut_val* root) {
    if (root == nullptr || !yyjson_mut_is_obj(root)) {
        return;
    }

    constexpr const char* kLegacyConfigDirKey = "\xE9\x85\x8D\xE7\xBD\xAE\xE7\x9B\xAE\xE5\xBD\x95"; // 配置目录

    if (yyjson_mut_val* uc = yyjson_mut_obj_get(root, "user_conf"); uc != nullptr && yyjson_mut_is_obj(uc)) {
        yyjson_mut_obj_remove_key(uc, "config_dir");
        yyjson_mut_obj_remove_key(uc, kLegacyConfigDirKey);
    }
    if (yyjson_mut_val* old_uc = yyjson_mut_obj_get(root, "UserConf"); old_uc != nullptr && yyjson_mut_is_obj(old_uc)) {
        yyjson_mut_obj_remove_key(old_uc, kLegacyConfigDirKey);
        yyjson_mut_obj_remove_key(old_uc, "config_dir");
        if (yyjson_mut_obj_size(old_uc) == 0u) {
            yyjson_mut_obj_remove_key(root, "UserConf");
        }
    }

    if (yyjson_mut_val* gen = yyjson_mut_obj_get(root, "general"); gen != nullptr && yyjson_mut_is_obj(gen)) {
        yyjson_mut_obj_remove_key(gen, "startup");
        yyjson_mut_obj_remove_key(gen, "Startup");
        yyjson_mut_obj_remove_key(gen, "desktop_shortcut");
        yyjson_mut_obj_remove_key(gen, "DesktopShortcut");
    }
    if (yyjson_mut_val* old_gen = yyjson_mut_obj_get(root, "General"); old_gen != nullptr && yyjson_mut_is_obj(old_gen)) {
        yyjson_mut_obj_remove_key(old_gen, "Startup");
        yyjson_mut_obj_remove_key(old_gen, "startup");
        yyjson_mut_obj_remove_key(old_gen, "DesktopShortcut");
        yyjson_mut_obj_remove_key(old_gen, "desktop_shortcut");
        if (yyjson_mut_obj_size(old_gen) == 0u) {
            yyjson_mut_obj_remove_key(root, "General");
        }
    }

    if (yyjson_mut_val* ev = yyjson_mut_obj_get(root, "Everything"); ev != nullptr && yyjson_mut_is_obj(ev)) {
        yyjson_mut_obj_remove_key(ev, "Path");
        yyjson_mut_obj_remove_key(ev, "path");
    }

    if (yyjson_mut_val* ea = yyjson_mut_obj_get(root, "EdgeAdvisor"); ea != nullptr && yyjson_mut_is_obj(ea)) {
        yyjson_mut_obj_remove_key(ea, "b27_graphic_dir");
    }

    if (yyjson_mut_val* upd = yyjson_mut_obj_get(root, "Updater"); upd != nullptr && yyjson_mut_is_obj(upd)) {
        yyjson_mut_obj_remove_key(upd, "LastCheckTime");
        yyjson_mut_obj_remove_key(upd, "last_check_time");
    }
}

void NormalizeBoolFieldMut(yyjson_mut_doc* doc, yyjson_mut_val* obj, const char* key, int default_value) {
    yyjson_mut_val* v = yyjson_mut_obj_get(obj, key);
    MutObjPutInt(doc, obj, key, v != nullptr ? ToBoolIntMut(v, default_value) : default_value);
}

void NormalizeStrFieldMut(yyjson_mut_doc* doc, yyjson_mut_val* obj, const char* key, std::string_view default_value) {
    yyjson_mut_val* v = yyjson_mut_obj_get(obj, key);
    if (v == nullptr || !yyjson_mut_is_str(v)) {
        MutObjPutStr(doc, obj, key, default_value);
    }
}

void NormalizeExtendedSyncSections(yyjson_mut_doc* doc, yyjson_mut_val* root) {
    // AutoIME: seed default rules ONLY when the section is completely absent.
    // Once AutoIME is an object, never re-inject AUTOCAD/CATIA so user deletions stick.
    if (yyjson_mut_val* auto_ime = yyjson_mut_obj_get(root, "AutoIME"); auto_ime == nullptr) {
        auto_ime = yyjson_mut_obj(doc);
        MutObjPutVal(doc, root, "AutoIME", auto_ime);
        MutObjPutInt(doc, auto_ime, "Enabled", 1);
        MutObjPutStr(doc, auto_ime, "AUTOCAD", "ACAD.exe");
        MutObjPutStr(doc, auto_ime, "CATIA", "CNEXT.exe");
    } else {
        if (!yyjson_mut_is_obj(auto_ime)) {
            auto_ime = yyjson_mut_obj(doc);
            MutObjPutVal(doc, root, "AutoIME", auto_ime);
        }
        NormalizeBoolFieldMut(doc, auto_ime, "Enabled", 1);
    }

    // CATIAEngine: preserve extra keys, normalize known fields.
    {
        yyjson_mut_val* ce = EnsureMutSubObj(doc, root, "CATIAEngine");
        NormalizeStrFieldMut(doc, ce, "Mode", "legacy");
        NormalizeBoolFieldMut(doc, ce, "UseCOM", 0);
        NormalizeBoolFieldMut(doc, ce, "UseCOMWorkbench", 1);
        NormalizeStrFieldMut(doc, ce, "BifrostModule", "");
        NormalizeStrFieldMut(doc, ce, "BifrostSymbol", "");
    }

    // CatiaMButton
    {
        yyjson_mut_val* mbutton = EnsureMutSubObj(doc, root, "CatiaMButton");
        NormalizeBoolFieldMut(doc, mbutton, "Enabled", 0);
    }

    // Calculator
    {
        yyjson_mut_val* calculator = EnsureMutSubObj(doc, root, "Calculator");
        NormalizeBoolFieldMut(doc, calculator, "Enabled", 0);
        NormalizeStrFieldMut(doc, calculator, "Hotkey", "");
    }

    // Volume
    {
        yyjson_mut_val* volume = EnsureMutSubObj(doc, root, "Volume");
        NormalizeBoolFieldMut(doc, volume, "Enabled", 0);
    }

    // WinWheel (default enabled to match ShellBootstrap)
    {
        yyjson_mut_val* win_wheel = EnsureMutSubObj(doc, root, "WinWheel");
        NormalizeBoolFieldMut(doc, win_wheel, "Enabled", 1);
    }

    // Updater
    {
        yyjson_mut_val* updater = EnsureMutSubObj(doc, root, "Updater");
        NormalizeBoolFieldMut(doc, updater, "Enabled", 1);
        NormalizeStrFieldMut(doc, updater, "Channel", "Release");
        NormalizeStrFieldMut(doc, updater, "SkippedVersion", "");
    }

    // Actions: never re-inject missing States keys; only normalize existing values.
    {
        yyjson_mut_val* actions = EnsureMutSubObj(doc, root, "Actions");
        yyjson_mut_val* states = yyjson_mut_obj_get(actions, "States");
        if (states == nullptr || !yyjson_mut_is_obj(states)) {
            MutObjPutVal(doc, actions, "States", yyjson_mut_obj(doc));
        } else {
            struct StateEntry {
                std::string key;
                int value;
            };
            std::vector<StateEntry> entries;
            yyjson_mut_obj_iter iter = yyjson_mut_obj_iter_with(states);
            yyjson_mut_val* k = nullptr;
            while ((k = yyjson_mut_obj_iter_next(&iter)) != nullptr) {
                yyjson_mut_val* v = yyjson_mut_obj_iter_get_val(k);
                entries.push_back(StateEntry{
                    std::string(yyjson_mut_get_str(k), yyjson_mut_get_len(k)),
                    ToBoolIntMut(v, 0)
                });
            }
            for (const auto& e : entries) {
                MutObjPutInt(doc, states, e.key, e.value);
            }
        }

        yyjson_mut_val* disabled = yyjson_mut_obj_get(actions, "Disabled");
        if (disabled == nullptr || !yyjson_mut_is_arr(disabled)) {
            MutObjPutVal(doc, actions, "Disabled", yyjson_mut_arr(doc));
        } else {
            yyjson_mut_val* filtered = yyjson_mut_arr(doc);
            yyjson_mut_arr_iter iter = yyjson_mut_arr_iter_with(disabled);
            yyjson_mut_val* elem = nullptr;
            while ((elem = yyjson_mut_arr_iter_next(&iter)) != nullptr) {
                if (yyjson_mut_is_str(elem)) {
                    yyjson_mut_val* copied = yyjson_mut_val_mut_copy(doc, elem);
                    if (copied != nullptr) {
                        yyjson_mut_arr_append(filtered, copied);
                    }
                }
            }
            MutObjPutVal(doc, actions, "Disabled", filtered);
        }
    }

    // WindowRules: default empty array; preserve rule objects as-is.
    {
        yyjson_mut_val* rules = yyjson_mut_obj_get(root, "WindowRules");
        if (rules == nullptr || !yyjson_mut_is_arr(rules)) {
            MutObjPutVal(doc, root, "WindowRules", yyjson_mut_arr(doc));
        }
    }
}

void NormalizeAndSanitizeSyncDoc(yyjson_mut_doc* doc) {
    if (doc == nullptr) {
        return;
    }
    yyjson_mut_val* root = yyjson_mut_doc_get_root(doc);
    if (root == nullptr || !yyjson_mut_is_obj(root)) {
        root = yyjson_mut_obj(doc);
        yyjson_mut_doc_set_root(doc, root);
    }

    CanonicalizeLegacyKeysInSyncObj(doc, root, false);
    StripLocalAndTransientKeysFromSyncObj(root);

    MutObjPutInt(doc, root, "schema_version", kSchemaVersion);

    // Ensure general.debug is normalized int 0|1 when present (or default 0).
    yyjson_mut_val* gen = EnsureMutSubObj(doc, root, "general");
    yyjson_mut_val* dbg = yyjson_mut_obj_get(gen, "debug");
    MutObjPutInt(doc, gen, "debug", dbg != nullptr ? ToBoolIntMut(dbg, 0) : 0);

    // Ensure user_conf.commands_file is sanitized.
    yyjson_mut_val* uc = EnsureMutSubObj(doc, root, "user_conf");
    std::string cmd_file = "commands.json";
    if (yyjson_mut_val* cf = yyjson_mut_obj_get(uc, "commands_file"); cf != nullptr && yyjson_mut_is_str(cf)) {
        cmd_file = SanitizeCommandsFilename(std::string_view(yyjson_mut_get_str(cf), yyjson_mut_get_len(cf)));
    }
    MutObjPutStr(doc, uc, "commands_file", cmd_file);

    // Normalize HUD if present in sync doc.
    if (yyjson_mut_val* hud = yyjson_mut_obj_get(root, "HUD"); hud != nullptr && yyjson_mut_is_obj(hud)) {
        const HudConfig norm = NormalizeHudConfigMut(hud);
        WriteNormalizedHudToObj(doc, hud, norm);
    }

    // Normalize EdgeAdvisor if present in sync doc (without b27_graphic_dir).
    if (yyjson_mut_val* ea = yyjson_mut_obj_get(root, "EdgeAdvisor"); ea != nullptr && yyjson_mut_is_obj(ea)) {
        const EdgeAdvisorConfig norm = NormalizeEdgeAdvisorConfigMut(ea);
        WriteNormalizedEdgeAdvisorToObj(doc, ea, norm, false, {});
    }

    NormalizeExtendedSyncSections(doc, root);
}

std::string ResolveCommandsFilenameFromSync(const yyjson_mut_val* sync_root) {
    if (sync_root == nullptr || !yyjson_mut_is_obj(const_cast<yyjson_mut_val*>(sync_root))) {
        return "commands.json";
    }
    yyjson_mut_val* r = const_cast<yyjson_mut_val*>(sync_root);
    if (yyjson_mut_val* uc = yyjson_mut_obj_get(r, "user_conf"); uc != nullptr && yyjson_mut_is_obj(uc)) {
        if (yyjson_mut_val* cf = yyjson_mut_obj_get(uc, "commands_file"); cf != nullptr && yyjson_mut_is_str(cf)) {
            return SanitizeCommandsFilename(std::string_view(yyjson_mut_get_str(cf), yyjson_mut_get_len(cf)));
        }
    }
    if (yyjson_mut_val* old_uc = yyjson_mut_obj_get(r, "UserConf"); old_uc != nullptr && yyjson_mut_is_obj(old_uc)) {
        constexpr const char* kLegacyCommandsKey = "\xE5\x91\xBD\xE4\xBB\xA4\xE9\x85\x8D\xE7\xBD\xAE"; // 命令配置
        if (yyjson_mut_val* cf = yyjson_mut_obj_get(old_uc, kLegacyCommandsKey); cf != nullptr && yyjson_mut_is_str(cf)) {
            return SanitizeCommandsFilename(std::string_view(yyjson_mut_get_str(cf), yyjson_mut_get_len(cf)));
        }
    }
    return "commands.json";
}

std::string ResolveCommandsFilenameFromImmut(const yyjson_val* cfg_root) {
    if (cfg_root == nullptr || !yyjson_is_obj(const_cast<yyjson_val*>(cfg_root))) {
        return "commands.json";
    }
    yyjson_val* r = const_cast<yyjson_val*>(cfg_root);
    if (yyjson_val* uc = yyjson_obj_get(r, "user_conf"); uc != nullptr && yyjson_is_obj(uc)) {
        if (yyjson_val* cf = yyjson_obj_get(uc, "commands_file"); cf != nullptr && yyjson_is_str(cf)) {
            return SanitizeCommandsFilename(std::string_view(yyjson_get_str(cf), yyjson_get_len(cf)));
        }
    }
    if (yyjson_val* old_uc = yyjson_obj_get(r, "UserConf"); old_uc != nullptr && yyjson_is_obj(old_uc)) {
        constexpr const char* kLegacyCommandsKey = "\xE5\x91\xBD\xE4\xBB\xA4\xE9\x85\x8D\xE7\xBD\xAE"; // 命令配置
        if (yyjson_val* cf = yyjson_obj_get(old_uc, kLegacyCommandsKey); cf != nullptr && yyjson_is_str(cf)) {
            return SanitizeCommandsFilename(std::string_view(yyjson_get_str(cf), yyjson_get_len(cf)));
        }
    }
    return "commands.json";
}

void DeepMergeMutObject(yyjson_mut_doc* target_doc, yyjson_mut_val* target_obj, yyjson_mut_val* patch_obj) {
    if (target_doc == nullptr || target_obj == nullptr || patch_obj == nullptr ||
        !yyjson_mut_is_obj(target_obj) || !yyjson_mut_is_obj(patch_obj)) {
        return;
    }

    yyjson_mut_obj_iter iter = yyjson_mut_obj_iter_with(patch_obj);
    yyjson_mut_val* key = nullptr;
    while ((key = yyjson_mut_obj_iter_next(&iter)) != nullptr) {
        yyjson_mut_val* val = yyjson_mut_obj_iter_get_val(key);
        const std::string_view k_sv(yyjson_mut_get_str(key), yyjson_mut_get_len(key));
        yyjson_mut_val* existing = yyjson_mut_obj_getn(target_obj, k_sv.data(), k_sv.size());
        if (yyjson_mut_is_obj(val) && existing != nullptr && yyjson_mut_is_obj(existing)) {
            DeepMergeMutObject(target_doc, existing, val);
        } else {
            yyjson_mut_val* copied = yyjson_mut_val_mut_copy(target_doc, val);
            if (copied != nullptr) {
                MutObjPutVal(target_doc, target_obj, k_sv, copied);
            }
        }
    }
}

std::string ChooseBackupDir(const std::string& default_config_dir) {
    const std::string backups_root = JoinPath(default_config_dir, "backups");
    const std::string base = JoinPath(backups_root, "v3-pre-migration");

    std::wstring wbase;
    if (Utf8ToWide(base, wbase) && !IsDirPopulatedW(wbase)) {
        return base;
    }

    SYSTEMTIME st{};
    GetLocalTime(&st);
    char ts_buf[32]{};
    std::snprintf(
        ts_buf,
        sizeof(ts_buf),
        "%04u%02u%02u-%02u%02u%02u",
        static_cast<unsigned>(st.wYear),
        static_cast<unsigned>(st.wMonth),
        static_cast<unsigned>(st.wDay),
        static_cast<unsigned>(st.wHour),
        static_cast<unsigned>(st.wMinute),
        static_cast<unsigned>(st.wSecond)
    );

    const std::string ts_base = base + "-" + ts_buf;
    std::wstring wts;
    if (Utf8ToWide(ts_base, wts) && !IsDirPopulatedW(wts)) {
        return ts_base;
    }

    for (int suffix = 1; suffix <= 9999; ++suffix) {
        const std::string cand = ts_base + "-" + std::to_string(suffix);
        std::wstring wcand;
        if (Utf8ToWide(cand, wcand) && !IsDirPopulatedW(wcand)) {
            return cand;
        }
    }
    return ts_base + "-overflow";
}

bool CreatePreMigrationBackup(
    const std::string& default_config_dir,
    const std::string& active_config_dir,
    const std::string& commands_filename,
    std::string* err = nullptr
) {
    const std::string backup_dir = ChooseBackupDir(default_config_dir);
    if (!EnsureDirExistsUtf8(backup_dir, err)) {
        return false;
    }

    bool backed_up_config = false;
    bool backed_up_commands = false;

    auto backup_if_present = [&](const std::string& src, const std::string& dst_name, bool* flag) -> bool {
        if (!FileExistsUtf8(src)) {
            return true;
        }
        if (!CopyFileUtf8(src, JoinPath(backup_dir, dst_name), err)) {
            return false;
        }
        if (flag != nullptr) {
            *flag = true;
        }
        return true;
    };

    if (!backup_if_present(JoinPath(default_config_dir, "config.json"), "config.json", &backed_up_config)) {
        return false;
    }
    if (!backup_if_present(JoinPath(default_config_dir, "local.json"), "local.json", nullptr)) {
        return false;
    }
    if (!backup_if_present(JoinPath(default_config_dir, ".state"), ".state", nullptr)) {
        return false;
    }
    if (!backup_if_present(JoinPath(default_config_dir, commands_filename), commands_filename, &backed_up_commands)) {
        return false;
    }
    if (commands_filename != "commands.json") {
        if (!backup_if_present(JoinPath(default_config_dir, "commands.json"), "commands.json", nullptr)) {
            return false;
        }
    }

    if (!PathsEqual(active_config_dir, default_config_dir)) {
        const std::string sync_cfg_dst = backed_up_config ? "sync_config.json" : "config.json";
        if (!backup_if_present(JoinPath(active_config_dir, "config.json"), sync_cfg_dst, nullptr)) {
            return false;
        }
        const std::string sync_cmd_dst = backed_up_commands ? ("sync_" + commands_filename) : commands_filename;
        if (!backup_if_present(JoinPath(active_config_dir, commands_filename), sync_cmd_dst, nullptr)) {
            return false;
        }
    }

    return true;
}

bool ValidateOptionalEmptyParams(const yyjson_val* params, rpc::RpcError& out_err) {
    if (params == nullptr || yyjson_is_null(const_cast<yyjson_val*>(params))) {
        return true;
    }
    if (yyjson_is_obj(const_cast<yyjson_val*>(params)) || yyjson_is_arr(const_cast<yyjson_val*>(params))) {
        return true;
    }
    out_err.code = rpc::kInvalidParams;
    out_err.message = "Invalid params: expected object, array, or null";
    return false;
}

bool SerializeLocalConfig(const LocalConfig& local, std::string& out, std::string* err = nullptr) {
    rpc::YyjsonMutDocPtr doc = MakeEmptyObjectDoc();
    if (!doc) {
        SetErr(err, "Out of memory allocating local.json document");
        return false;
    }
    yyjson_mut_val* root = yyjson_mut_doc_get_root(doc.get());
    MutObjPutInt(doc.get(), root, "schema_version", kSchemaVersion);
    MutObjPutStr(doc.get(), root, "config_dir", local.config_dir);
    MutObjPutInt(doc.get(), root, "startup", local.startup != 0 ? 1 : 0);
    MutObjPutInt(doc.get(), root, "desktop_shortcut", local.desktop_shortcut != 0 ? 1 : 0);
    MutObjPutStr(doc.get(), root, "everything_path", local.everything_path);
    MutObjPutStr(doc.get(), root, "b27_graphic_dir", local.b27_graphic_dir);

    yyjson_mut_val* us = yyjson_mut_obj(doc.get());
    for (const auto& [k, v] : local.updater_state) {
        if (!k.empty() && !v.empty()) {
            MutObjPutStr(doc.get(), us, k, v);
        }
    }
    MutObjPutVal(doc.get(), root, "updater_state", us);
    return SerializeMutDocPretty(doc.get(), out, err);
}

} // namespace

std::string GetDefaultAppDataConfigDir() {
    DWORD needed = GetEnvironmentVariableW(L"APPDATA", nullptr, 0);
    if (needed > 0u) {
        std::wstring buf(needed, L'\0');
        DWORD written = GetEnvironmentVariableW(L"APPDATA", buf.data(), needed);
        if (written > 0u && written < needed) {
            buf.resize(written);
            return NormalizeDirPath(JoinPath(WideToUtf8(buf), "UCLC"));
        }
    }
    DWORD prof_needed = GetEnvironmentVariableW(L"USERPROFILE", nullptr, 0);
    if (prof_needed > 0u) {
        std::wstring buf(prof_needed, L'\0');
        DWORD written = GetEnvironmentVariableW(L"USERPROFILE", buf.data(), prof_needed);
        if (written > 0u && written < prof_needed) {
            buf.resize(written);
            return NormalizeDirPath(JoinPath(WideToUtf8(buf), R"(AppData\Roaming\UCLC)"));
        }
    }
    return NormalizeDirPath("UCLC");
}

std::string NormalizeDirPath(std::string_view dir_path) {
    const std::string_view trimmed = TrimAsciiWs(dir_path);
    if (trimmed.empty()) {
        return {};
    }

    std::wstring wpath;
    if (!Utf8ToWide(trimmed, wpath) || wpath.empty()) {
        return {};
    }
    for (wchar_t& ch : wpath) {
        if (ch == L'/') {
            ch = L'\\';
        }
    }

    const DWORD needed = GetFullPathNameW(wpath.c_str(), 0u, nullptr, nullptr);
    if (needed > 0u && needed <= 32768u) {
        std::wstring full(needed, L'\0');
        const DWORD len = GetFullPathNameW(wpath.c_str(), needed, full.data(), nullptr);
        if (len > 0u && len < needed) {
            full.resize(len);
            for (wchar_t& ch : full) {
                if (ch == L'/') {
                    ch = L'\\';
                }
            }
            if (!full.empty()) {
                wpath = std::move(full);
            }
        }
    }

    while (wpath.size() > 3u && wpath.back() == L'\\') {
        wpath.pop_back();
    }
    return WideToUtf8(wpath);
}

bool PathsEqual(std::string_view p1, std::string_view p2) {
    const std::string n1 = NormalizeDirPath(p1);
    const std::string n2 = NormalizeDirPath(p2);
    if (n1.empty() && n2.empty()) {
        return true;
    }
    std::wstring w1;
    std::wstring w2;
    if (!Utf8ToWide(n1, w1) || !Utf8ToWide(n2, w2)) {
        return n1 == n2;
    }
    return CompareStringOrdinal(
               w1.c_str(),
               static_cast<int>(w1.size()),
               w2.c_str(),
               static_cast<int>(w2.size()),
               TRUE
           ) == CSTR_EQUAL;
}

std::string SanitizeCommandsFilename(std::string_view raw) {
    const std::string_view trimmed = TrimAsciiWs(raw);
    if (trimmed.empty() || trimmed == "." || trimmed == "..") {
        return "commands.json";
    }
    if (trimmed.find('\\') != std::string_view::npos ||
        trimmed.find('/') != std::string_view::npos ||
        trimmed.find(':') != std::string_view::npos ||
        trimmed.find("..") != std::string_view::npos) {
        return "commands.json";
    }
    return std::string(trimmed);
}

bool AtomicWriteUtf8NoBom(const std::string& path, std::string_view content, std::string* err) {
    const std::string_view trimmed = TrimAsciiWs(path);
    if (trimmed.empty()) {
        SetErr(err, "Atomic write failed: file path is empty");
        return false;
    }

    std::wstring target_wpath;
    if (!Utf8ToWide(trimmed, target_wpath) || target_wpath.empty()) {
        SetErr(err, "Atomic write failed: invalid UTF-8 file path");
        return false;
    }
    for (wchar_t& ch : target_wpath) {
        if (ch == L'/') {
            ch = L'\\';
        }
    }

    const std::wstring parent_wdir = ParentDirW(target_wpath);
    if (!parent_wdir.empty() && !EnsureDirExistsW(parent_wdir, err)) {
        return false;
    }

    if (DirExistsW(target_wpath)) {
        SetErr(err, "Atomic write failed: target path is a directory: " + std::string(trimmed));
        return false;
    }

    const std::wstring tmp_wpath = target_wpath + L".tmp";
    const std::wstring bak_wpath = target_wpath + L".bak";

    if (FileExistsW(tmp_wpath)) {
        DeleteFileW(tmp_wpath.c_str());
    }

    {
        UniqueHandle tmp_file(CreateFileW(
            tmp_wpath.c_str(),
            GENERIC_WRITE,
            0u,
            nullptr,
            CREATE_ALWAYS,
            FILE_ATTRIBUTE_NORMAL,
            nullptr
        ));
        if (!tmp_file.Valid()) {
            SetErr(err, FormatWin32Error("Atomic write failed: unable to create temp file", GetLastError()));
            return false;
        }

        std::size_t offset = 0u;
        while (offset < content.size()) {
            const DWORD chunk = static_cast<DWORD>(
                std::min<std::size_t>(content.size() - offset, static_cast<std::size_t>(1u << 20))
            );
            DWORD written = 0u;
            if (WriteFile(tmp_file.h, content.data() + offset, chunk, &written, nullptr) == FALSE) {
                const DWORD code = GetLastError();
                tmp_file.Reset();
                DeleteFileW(tmp_wpath.c_str());
                SetErr(err, FormatWin32Error("Atomic write failed: WriteFile error", code));
                return false;
            }
            if (written == 0u) {
                tmp_file.Reset();
                DeleteFileW(tmp_wpath.c_str());
                SetErr(err, "Atomic write failed: zero bytes written");
                return false;
            }
            offset += written;
        }

        if (FlushFileBuffers(tmp_file.h) == FALSE) {
            const DWORD code = GetLastError();
            tmp_file.Reset();
            DeleteFileW(tmp_wpath.c_str());
            SetErr(err, FormatWin32Error("Atomic write failed: FlushFileBuffers error", code));
            return false;
        }
    }

    const bool has_orig = FileExistsW(target_wpath);
    if (has_orig) {
        if (CopyFileW(target_wpath.c_str(), bak_wpath.c_str(), FALSE) == FALSE) {
            const DWORD code = GetLastError();
            DeleteFileW(tmp_wpath.c_str());
            SetErr(err, FormatWin32Error("Atomic write failed: unable to backup existing file", code));
            return false;
        }
    }

    if (MoveFileExW(
            tmp_wpath.c_str(),
            target_wpath.c_str(),
            MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH
        ) == FALSE) {
        const DWORD code = GetLastError();
        if (has_orig && FileExistsW(bak_wpath)) {
            CopyFileW(bak_wpath.c_str(), target_wpath.c_str(), FALSE);
        }
        DeleteFileW(tmp_wpath.c_str());
        SetErr(err, FormatWin32Error("Atomic write failed: MoveFileExW replace error", code));
        return false;
    }

    return true;
}

rpc::YyjsonDocPtr LoadJsonFileStrict(const std::string& path, std::string* err) {
    std::string raw;
    if (!ReadFileBytesUtf8(path, raw, err)) {
        return nullptr;
    }

    std::string_view sv(raw);
    if (sv.size() >= 3u &&
        static_cast<unsigned char>(sv[0]) == 0xEFu &&
        static_cast<unsigned char>(sv[1]) == 0xBBu &&
        static_cast<unsigned char>(sv[2]) == 0xBFu) {
        sv.remove_prefix(3u);
    }

    if (TrimAsciiWs(sv).empty()) {
        SetErr(err, "JSON file is empty: " + path);
        return nullptr;
    }

    yyjson_read_err read_err{};
    rpc::YyjsonDocPtr doc(yyjson_read_opts(
        const_cast<char*>(sv.data()),
        sv.size(),
        YYJSON_READ_NOFLAG,
        nullptr,
        &read_err
    ));
    if (!doc) {
        SetErr(
            err,
            "Strict JSON parse failed for '" + path + "' at byte " +
                std::to_string(read_err.pos) + ": " +
                (read_err.msg != nullptr ? read_err.msg : "syntax error")
        );
        return nullptr;
    }

    yyjson_val* root = yyjson_doc_get_root(doc.get());
    if (root == nullptr || !yyjson_is_obj(root)) {
        SetErr(err, "Strict JSON validation failed for '" + path + "': top-level value must be a JSON object");
        return nullptr;
    }

    return doc;
}

int ToBoolInt(const yyjson_val* val, int fallback) {
    return ToBoolIntImpl(val, fallback);
}

int ToBoolIntMut(const yyjson_mut_val* val, int fallback) {
    return ToBoolIntImpl(val, fallback);
}

HudConfig NormalizeHudConfig(const yyjson_val* raw) {
    return NormalizeHudConfigImpl(raw);
}

HudConfig NormalizeHudConfigMut(const yyjson_mut_val* raw) {
    return NormalizeHudConfigImpl(raw);
}

EdgeAdvisorConfig NormalizeEdgeAdvisorConfig(const yyjson_val* raw) {
    return NormalizeEdgeAdvisorConfigImpl(raw);
}

EdgeAdvisorConfig NormalizeEdgeAdvisorConfigMut(const yyjson_mut_val* raw) {
    return NormalizeEdgeAdvisorConfigImpl(raw);
}

void StripEmptyCommandKeys(yyjson_mut_val* commands_root) {
    if (commands_root == nullptr || !yyjson_mut_is_obj(commands_root)) {
        return;
    }

    yyjson_mut_obj_iter wb_iter = yyjson_mut_obj_iter_with(commands_root);
    yyjson_mut_val* wb_key = nullptr;
    while ((wb_key = yyjson_mut_obj_iter_next(&wb_iter)) != nullptr) {
        const std::string_view wb_name(yyjson_mut_get_str(wb_key), yyjson_mut_get_len(wb_key));
        if (wb_name == "_comment") {
            continue;
        }
        yyjson_mut_val* cmd_arr = yyjson_mut_obj_iter_get_val(wb_key);
        if (cmd_arr == nullptr || !yyjson_mut_is_arr(cmd_arr)) {
            continue;
        }

        yyjson_mut_arr_iter arr_iter = yyjson_mut_arr_iter_with(cmd_arr);
        yyjson_mut_val* cmd = nullptr;
        while ((cmd = yyjson_mut_arr_iter_next(&arr_iter)) != nullptr) {
            if (!yyjson_mut_is_obj(cmd)) {
                continue;
            }
            for (const char* arr_key : {"hotkeys", "aliases", "args"}) {
                yyjson_mut_val* v = yyjson_mut_obj_get(cmd, arr_key);
                if (v != nullptr && yyjson_mut_is_arr(v) && yyjson_mut_arr_size(v) == 0u) {
                    yyjson_mut_obj_remove_key(cmd, arr_key);
                }
            }
            yyjson_mut_val* desc = yyjson_mut_obj_get(cmd, "desc");
            if (desc != nullptr && yyjson_mut_is_str(desc)) {
                const std::string_view d_sv(yyjson_mut_get_str(desc), yyjson_mut_get_len(desc));
                if (TrimAsciiWs(d_sv).empty()) {
                    yyjson_mut_obj_remove_key(cmd, "desc");
                }
            }
        }
    }
}

ConfigStore::ConfigStore(std::string default_config_dir)
    : default_config_dir_(NormalizeDirPath(default_config_dir)),
      active_config_dir_(default_config_dir_),
      sync_doc_(CreateDefaultSyncDoc()),
      commands_doc_(MakeEmptyObjectDoc()) {
    if (default_config_dir_.empty()) {
        default_config_dir_ = GetDefaultAppDataConfigDir();
        active_config_dir_ = default_config_dir_;
    }
    local_json_path_ = JoinPath(default_config_dir_, "local.json");
    config_json_path_ = JoinPath(active_config_dir_, "config.json");
    commands_json_path_ = JoinPath(active_config_dir_, "commands.json");
}

bool ConfigStore::Load(std::string* err) {
    std::lock_guard<std::mutex> lock(mutex_);

    if (!EnsureDirExistsUtf8(default_config_dir_, err)) {
        return false;
    }

    const std::string local_path = JoinPath(default_config_dir_, "local.json");
    const std::string default_cfg_path = JoinPath(default_config_dir_, "config.json");
    const std::string legacy_state_path = JoinPath(default_config_dir_, ".state");

    const bool has_local_file = FileExistsUtf8(local_path);
    const bool has_default_cfg_file = FileExistsUtf8(default_cfg_path);
    const bool has_legacy_state_file = FileExistsUtf8(legacy_state_path);

    LocalConfig next_local;
    LocalPresence local_presence;
    rpc::YyjsonDocPtr local_doc;

    if (has_local_file) {
        local_doc = LoadJsonFileStrict(local_path, err);
        if (!local_doc) {
            return false;
        }
        ParseLocalJsonObject(yyjson_doc_get_root(local_doc.get()), default_config_dir_, next_local, local_presence);
    }

    rpc::YyjsonDocPtr default_cfg_doc;
    bool default_cfg_is_legacy = false;

    // Resolve active_config_dir from local.json first when local.json already exists.
    std::string next_active_dir = default_config_dir_;
    if (has_local_file && !next_local.config_dir.empty() && !PathsEqual(next_local.config_dir, default_config_dir_)) {
        if (DirExistsUtf8(next_local.config_dir) || EnsureDirExistsUtf8(next_local.config_dir, nullptr)) {
            next_active_dir = next_local.config_dir;
        }
    }

    // Only inspect default_config_dir/config.json if we don't have local.json yet
    // OR we are currently pointing at default_config_dir (avoid re-reading a stale v3 pointer file).
    const bool should_read_default_cfg =
        has_default_cfg_file && (!has_local_file || PathsEqual(next_active_dir, default_config_dir_));
    if (should_read_default_cfg) {
        default_cfg_doc = LoadJsonFileStrict(default_cfg_path, err);
        if (!default_cfg_doc) {
            return false;
        }
        default_cfg_is_legacy = !HasSchemaVersionAtLeast2(yyjson_doc_get_root(default_cfg_doc.get()));
    }

    // Extract legacy local-only fields from default_config_dir/config.json without clobbering
    // existing non-empty local.json values (and re-resolve custom dir if newly discovered).
    if (default_cfg_doc != nullptr && (default_cfg_is_legacy || !has_local_file)) {
        ExtractLegacyLocalFieldsWithoutClobber(
            yyjson_doc_get_root(default_cfg_doc.get()),
            default_config_dir_,
            next_local,
            local_presence
        );
        if (!next_local.config_dir.empty() && !PathsEqual(next_local.config_dir, default_config_dir_)) {
            if (DirExistsUtf8(next_local.config_dir) || EnsureDirExistsUtf8(next_local.config_dir, nullptr)) {
                next_active_dir = next_local.config_dir;
            }
        }
    }

    const bool using_custom_dir = !PathsEqual(next_active_dir, default_config_dir_);
    const std::string next_cfg_path = JoinPath(next_active_dir, "config.json");

    rpc::YyjsonDocPtr active_cfg_doc;
    const yyjson_val* active_cfg_root = nullptr;
    if (using_custom_dir) {
        if (FileExistsUtf8(next_cfg_path)) {
            active_cfg_doc = LoadJsonFileStrict(next_cfg_path, err);
            if (!active_cfg_doc) {
                return false;
            }
            active_cfg_root = yyjson_doc_get_root(active_cfg_doc.get());
        } else if (default_cfg_doc != nullptr) {
            active_cfg_root = yyjson_doc_get_root(default_cfg_doc.get());
        }
    } else if (default_cfg_doc != nullptr) {
        active_cfg_root = yyjson_doc_get_root(default_cfg_doc.get());
    }

    const bool active_cfg_is_legacy = (active_cfg_root != nullptr) && !HasSchemaVersionAtLeast2(active_cfg_root);
    const bool needs_v3_migration =
        has_legacy_state_file ||
        active_cfg_is_legacy ||
        (!using_custom_dir && default_cfg_is_legacy);

    rpc::YyjsonMutDocPtr next_sync_doc;
    if (active_cfg_root != nullptr) {
        next_sync_doc = MakeEmptyObjectDoc();
        yyjson_mut_val* copied_root = yyjson_val_mut_copy(next_sync_doc.get(), const_cast<yyjson_val*>(active_cfg_root));
        if (!copied_root || !yyjson_mut_is_obj(copied_root)) {
            SetErr(err, "Failed to clone config.json into mutable document");
            return false;
        }
        yyjson_mut_doc_set_root(next_sync_doc.get(), copied_root);
    } else {
        next_sync_doc = CreateDefaultSyncDoc();
    }

    bool next_migrated_from_v3 = false;

    if (needs_v3_migration) {
        ImportLegacyStateTolerant(
            legacy_state_path,
            default_cfg_doc != nullptr ? yyjson_doc_get_root(default_cfg_doc.get()) : nullptr,
            active_cfg_doc != nullptr ? yyjson_doc_get_root(active_cfg_doc.get()) : nullptr,
            next_local.updater_state
        );
    }

    NormalizeAndSanitizeSyncDoc(next_sync_doc.get());

    const std::string commands_filename = ResolveCommandsFilenameFromSync(yyjson_mut_doc_get_root(next_sync_doc.get()));
    const std::string next_cmd_path = JoinPath(next_active_dir, commands_filename);

    // Strictly validate commands.json BEFORE mutating any file on disk (no partial migration).
    rpc::YyjsonMutDocPtr next_cmd_doc = MakeEmptyObjectDoc();
    if (FileExistsUtf8(next_cmd_path)) {
        rpc::YyjsonDocPtr loaded_cmds = LoadJsonFileStrict(next_cmd_path, err);
        if (!loaded_cmds) {
            return false;
        }
        rpc::YyjsonMutDocPtr cloned_cmds(yyjson_doc_mut_copy(loaded_cmds.get(), nullptr));
        if (!cloned_cmds) {
            SetErr(err, "Failed to clone commands.json into mutable document");
            return false;
        }
        next_cmd_doc = std::move(cloned_cmds);
    }

    if (needs_v3_migration) {
        const std::string backup_cmd_file = ResolveCommandsFilenameFromImmut(
            active_cfg_root != nullptr
                ? active_cfg_root
                : (default_cfg_doc != nullptr ? yyjson_doc_get_root(default_cfg_doc.get()) : nullptr)
        );
        if (!CreatePreMigrationBackup(default_config_dir_, next_active_dir, backup_cmd_file, err)) {
            return false;
        }

        std::string local_json_text;
        if (!SerializeLocalConfig(next_local, local_json_text, err)) {
            return false;
        }
        std::string sync_json_text;
        if (!SerializeMutDocPretty(next_sync_doc.get(), sync_json_text, err)) {
            return false;
        }

        if (!AtomicWriteUtf8NoBom(local_path, local_json_text, err)) {
            return false;
        }
        if (!AtomicWriteUtf8NoBom(next_cfg_path, sync_json_text, err)) {
            return false;
        }

        if (has_legacy_state_file) {
            const std::string migrated_state_path = JoinPath(default_config_dir_, ".state.migrated.bak");
            if (!MoveFileReplaceUtf8(legacy_state_path, migrated_state_path, err)) {
                return false;
            }
        }
        next_migrated_from_v3 = true;
    } else {
        if (!has_local_file) {
            std::string local_json_text;
            if (!SerializeLocalConfig(next_local, local_json_text, err)) {
                return false;
            }
            if (!AtomicWriteUtf8NoBom(local_path, local_json_text, err)) {
                return false;
            }
        }
        if (!FileExistsUtf8(next_cfg_path)) {
            std::string sync_json_text;
            if (!SerializeMutDocPretty(next_sync_doc.get(), sync_json_text, err)) {
                return false;
            }
            if (!AtomicWriteUtf8NoBom(next_cfg_path, sync_json_text, err)) {
                return false;
            }
        }
    }

    // Commit in-memory state only after all I/O and validation succeeded.
    active_config_dir_ = std::move(next_active_dir);
    local_json_path_ = local_path;
    config_json_path_ = next_cfg_path;
    commands_json_path_ = next_cmd_path;
    migrated_from_v3_ = next_migrated_from_v3;
    loaded_ = true;
    local_ = std::move(next_local);
    sync_doc_ = std::move(next_sync_doc);
    commands_doc_ = std::move(next_cmd_doc);

    return true;
}

yyjson_mut_val* ConfigStore::BuildUpdaterStateObjectLocked(yyjson_mut_doc* out_doc) const {
    yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
    for (const auto& [k, v] : local_.updater_state) {
        if (!k.empty() && !v.empty()) {
            MutObjPutStr(out_doc, obj, k, v);
        }
    }
    return obj;
}

yyjson_mut_val* ConfigStore::BuildLocalObjectLocked(yyjson_mut_doc* out_doc, bool include_schema_version) const {
    yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
    if (include_schema_version) {
        MutObjPutInt(out_doc, obj, "schema_version", kSchemaVersion);
    }
    MutObjPutStr(out_doc, obj, "config_dir", local_.config_dir);
    MutObjPutInt(out_doc, obj, "startup", local_.startup != 0 ? 1 : 0);
    MutObjPutInt(out_doc, obj, "desktop_shortcut", local_.desktop_shortcut != 0 ? 1 : 0);
    MutObjPutStr(out_doc, obj, "everything_path", local_.everything_path);
    MutObjPutStr(out_doc, obj, "b27_graphic_dir", local_.b27_graphic_dir);
    MutObjPutVal(out_doc, obj, "updater_state", BuildUpdaterStateObjectLocked(out_doc));
    return obj;
}

yyjson_mut_val* ConfigStore::BuildEffectiveLocked(yyjson_mut_doc* out_doc) const {
    yyjson_mut_val* eff = nullptr;
    if (sync_doc_ && yyjson_mut_doc_get_root(sync_doc_.get()) != nullptr) {
        eff = yyjson_mut_val_mut_copy(out_doc, yyjson_mut_doc_get_root(sync_doc_.get()));
    }
    if (eff == nullptr || !yyjson_mut_is_obj(eff)) {
        eff = yyjson_mut_obj(out_doc);
    }

    StripLocalAndTransientKeysFromSyncObj(eff);
    MutObjPutInt(out_doc, eff, "schema_version", kSchemaVersion);

    // Local layer ALWAYS wins on all 5 local-only fields.
    yyjson_mut_val* user_conf = EnsureMutSubObj(out_doc, eff, "user_conf");
    const std::string cmd_file = ResolveCommandsFilenameFromSync(eff);
    MutObjPutStr(out_doc, user_conf, "commands_file", cmd_file);
    MutObjPutStr(out_doc, user_conf, "config_dir", local_.config_dir);

    yyjson_mut_val* general = EnsureMutSubObj(out_doc, eff, "general");
    if (yyjson_mut_obj_get(general, "debug") == nullptr) {
        MutObjPutInt(out_doc, general, "debug", 0);
    }
    MutObjPutInt(out_doc, general, "startup", local_.startup != 0 ? 1 : 0);
    MutObjPutInt(out_doc, general, "desktop_shortcut", local_.desktop_shortcut != 0 ? 1 : 0);

    yyjson_mut_val* everything = EnsureMutSubObj(out_doc, eff, "Everything");
    MutObjPutStr(out_doc, everything, "Path", local_.everything_path);

    yyjson_mut_val* hud = EnsureMutSubObj(out_doc, eff, "HUD");
    const HudConfig hud_norm = NormalizeHudConfigMut(hud);
    WriteNormalizedHudToObj(out_doc, hud, hud_norm);

    yyjson_mut_val* ea = EnsureMutSubObj(out_doc, eff, "EdgeAdvisor");
    const EdgeAdvisorConfig ea_norm = NormalizeEdgeAdvisorConfigMut(ea);
    WriteNormalizedEdgeAdvisorToObj(out_doc, ea, ea_norm, true, local_.b27_graphic_dir);

    return eff;
}

yyjson_mut_val* ConfigStore::BuildConfigGetResultLocked(yyjson_mut_doc* out_doc) const {
    yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
    MutObjPutInt(out_doc, obj, "schema_version", kSchemaVersion);
    MutObjPutStr(out_doc, obj, "config_dir", active_config_dir_);
    MutObjPutStr(out_doc, obj, "default_config_dir", default_config_dir_);
    MutObjPutBool(out_doc, obj, "migrated_from_v3", migrated_from_v3_);

    yyjson_mut_val* sync_copy =
        (sync_doc_ && yyjson_mut_doc_get_root(sync_doc_.get()) != nullptr)
            ? yyjson_mut_val_mut_copy(out_doc, yyjson_mut_doc_get_root(sync_doc_.get()))
            : yyjson_mut_obj(out_doc);
    MutObjPutVal(out_doc, obj, "sync", sync_copy);
    MutObjPutVal(out_doc, obj, "local", BuildLocalObjectLocked(out_doc, false));
    MutObjPutVal(out_doc, obj, "effective", BuildEffectiveLocked(out_doc));
    return obj;
}

yyjson_mut_val* ConfigStore::BuildConfigGetResult(yyjson_mut_doc* out_doc) const {
    std::lock_guard<std::mutex> lock(mutex_);
    return BuildConfigGetResultLocked(out_doc);
}

bool ConfigStore::PatchConfig(
    const yyjson_val* sync_patch,
    const yyjson_val* local_patch,
    yyjson_mut_doc* out_doc,
    yyjson_mut_val** out_result,
    int* out_rpc_error_code,
    std::string* err,
    const std::vector<std::string>& replace_sections
) {
    std::lock_guard<std::mutex> lock(mutex_);

    auto fail = [&](int rpc_code, std::string message) -> bool {
        if (out_rpc_error_code != nullptr) {
            *out_rpc_error_code = rpc_code;
        }
        SetErr(err, std::move(message));
        return false;
    };

    std::vector<std::string> normalized_replace_sections;
    normalized_replace_sections.reserve(replace_sections.size());
    for (const std::string& raw_name : replace_sections) {
        const std::string_view trimmed_name = TrimAsciiWs(raw_name);
        if (trimmed_name.empty()) {
            return fail(rpc::kInvalidParams, "Invalid params: 'replace' entries must be non-empty strings");
        }
        std::string name(trimmed_name);
        if (name == "\xE9\x80\x9A\xE7\x94\xA8") { // 通用
            name = "general";
        } else if (name == "UserConf") {
            name = "user_conf";
        }
        normalized_replace_sections.push_back(std::move(name));
    }

    const bool has_sync_patch = (sync_patch != nullptr && !yyjson_is_null(const_cast<yyjson_val*>(sync_patch)));
    const bool has_local_patch = (local_patch != nullptr && !yyjson_is_null(const_cast<yyjson_val*>(local_patch)));

    if (!has_sync_patch && !has_local_patch) {
        return fail(rpc::kInvalidParams, "Invalid params: at least one of 'sync' or 'local' object is required");
    }
    if (has_sync_patch && !yyjson_is_obj(const_cast<yyjson_val*>(sync_patch))) {
        return fail(rpc::kInvalidParams, "Invalid params: 'sync' must be a JSON object");
    }
    if (has_local_patch && !yyjson_is_obj(const_cast<yyjson_val*>(local_patch))) {
        return fail(rpc::kInvalidParams, "Invalid params: 'local' must be a JSON object");
    }

    // Clone current state for transactional mutation.
    LocalConfig next_local = local_;
    bool config_dir_changed = false;
    std::string next_active_dir = active_config_dir_;

    if (has_local_patch) {
        yyjson_val* lp = const_cast<yyjson_val*>(local_patch);
        if (yyjson_val* v = yyjson_obj_get(lp, "config_dir"); v != nullptr) {
            if (!yyjson_is_str(v)) {
                return fail(rpc::kInvalidParams, "Invalid params: 'local.config_dir' must be a string");
            }
            const std::string norm = NormalizeDirPath(std::string_view(yyjson_get_str(v), yyjson_get_len(v)));
            if (norm.empty() || PathsEqual(norm, default_config_dir_)) {
                next_local.config_dir.clear();
                next_active_dir = default_config_dir_;
            } else {
                std::string dir_err;
                if (!EnsureDirExistsUtf8(norm, &dir_err)) {
                    return fail(rpc::kInternalError, "Cannot access target config_dir: " + dir_err);
                }
                next_local.config_dir = norm;
                next_active_dir = norm;
            }
            config_dir_changed = !PathsEqual(next_active_dir, active_config_dir_);
        }
        if (yyjson_val* v = yyjson_obj_get(lp, "startup"); v != nullptr) {
            next_local.startup = ToBoolInt(v, next_local.startup);
        }
        if (yyjson_val* v = yyjson_obj_get(lp, "desktop_shortcut"); v != nullptr) {
            next_local.desktop_shortcut = ToBoolInt(v, next_local.desktop_shortcut);
        }
        if (yyjson_val* v = yyjson_obj_get(lp, "everything_path"); v != nullptr) {
            if (!yyjson_is_str(v)) {
                return fail(rpc::kInvalidParams, "Invalid params: 'local.everything_path' must be a string");
            }
            next_local.everything_path.assign(yyjson_get_str(v), yyjson_get_len(v));
        }
        if (yyjson_val* v = yyjson_obj_get(lp, "b27_graphic_dir"); v != nullptr) {
            if (!yyjson_is_str(v)) {
                return fail(rpc::kInvalidParams, "Invalid params: 'local.b27_graphic_dir' must be a string");
            }
            next_local.b27_graphic_dir = std::string(
                TrimAsciiWs(std::string_view(yyjson_get_str(v), yyjson_get_len(v)))
            );
        }
    }

    const std::string next_cfg_path = JoinPath(next_active_dir, "config.json");

    // Prepare next sync document (if switching to a directory with existing config.json, load it strictly).
    rpc::YyjsonMutDocPtr next_sync_doc;
    bool need_write_sync = has_sync_patch;

    if (config_dir_changed && FileExistsUtf8(next_cfg_path)) {
        std::string load_err;
        rpc::YyjsonDocPtr target_cfg = LoadJsonFileStrict(next_cfg_path, &load_err);
        if (!target_cfg) {
            return fail(rpc::kInternalError, load_err);
        }
        next_sync_doc.reset(yyjson_doc_mut_copy(target_cfg.get(), nullptr));
        if (!next_sync_doc) {
            return fail(rpc::kInternalError, "Out of memory cloning target config.json");
        }
        NormalizeAndSanitizeSyncDoc(next_sync_doc.get());
    } else {
        if (sync_doc_) {
            next_sync_doc.reset(yyjson_mut_doc_mut_copy(sync_doc_.get(), nullptr));
        } else {
            next_sync_doc = CreateDefaultSyncDoc();
        }
        if (!next_sync_doc) {
            return fail(rpc::kInternalError, "Out of memory cloning sync config");
        }
        if (config_dir_changed && !FileExistsUtf8(next_cfg_path)) {
            need_write_sync = true;
        }
    }

    if (has_sync_patch) {
        // Clone patch, canonicalize legacy Chinese section names, strip local-only keys BEFORE merging
        // so partial sync patches never clobber unrelated sibling fields or leak local keys.
        rpc::YyjsonMutDocPtr patch_copy_doc = MakeEmptyObjectDoc();
        yyjson_mut_val* patch_copy_root =
            yyjson_val_mut_copy(patch_copy_doc.get(), const_cast<yyjson_val*>(sync_patch));
        if (!patch_copy_root || !yyjson_mut_is_obj(patch_copy_root)) {
            return fail(rpc::kInternalError, "Out of memory cloning sync patch");
        }
        yyjson_mut_doc_set_root(patch_copy_doc.get(), patch_copy_root);

        CanonicalizeLegacyKeysInSyncObj(patch_copy_doc.get(), patch_copy_root, true);
        StripLocalAndTransientKeysFromSyncObj(patch_copy_root);

        yyjson_mut_doc* target_doc = next_sync_doc.get();
        yyjson_mut_val* target_root = yyjson_mut_doc_get_root(target_doc);
        if (target_root == nullptr || !yyjson_mut_is_obj(target_root)) {
            target_root = yyjson_mut_obj(target_doc);
            yyjson_mut_doc_set_root(target_doc, target_root);
        }

        yyjson_mut_obj_iter patch_iter = yyjson_mut_obj_iter_with(patch_copy_root);
        yyjson_mut_val* patch_key = nullptr;
        while ((patch_key = yyjson_mut_obj_iter_next(&patch_iter)) != nullptr) {
            yyjson_mut_val* patch_val = yyjson_mut_obj_iter_get_val(patch_key);
            const std::string_view key_sv(yyjson_mut_get_str(patch_key), yyjson_mut_get_len(patch_key));
            const std::string key_str(key_sv);
            const bool is_replace_section =
                std::find(normalized_replace_sections.begin(), normalized_replace_sections.end(), key_str) !=
                normalized_replace_sections.end();
            if (is_replace_section) {
                // Wholesale top-level section replacement (no deep merge with old keys).
                yyjson_mut_val* copied = yyjson_mut_val_mut_copy(target_doc, patch_val);
                if (copied != nullptr) {
                    MutObjPutVal(target_doc, target_root, key_sv, copied);
                }
            } else {
                yyjson_mut_val* existing = yyjson_mut_obj_getn(target_root, key_sv.data(), key_sv.size());
                if (yyjson_mut_is_obj(patch_val) && existing != nullptr && yyjson_mut_is_obj(existing)) {
                    DeepMergeMutObject(target_doc, existing, patch_val);
                } else {
                    yyjson_mut_val* copied = yyjson_mut_val_mut_copy(target_doc, patch_val);
                    if (copied != nullptr) {
                        MutObjPutVal(target_doc, target_root, key_sv, copied);
                    }
                }
            }
        }
        NormalizeAndSanitizeSyncDoc(next_sync_doc.get());
    }

    const std::string next_cmd_filename = ResolveCommandsFilenameFromSync(yyjson_mut_doc_get_root(next_sync_doc.get()));
    const std::string next_cmd_path = JoinPath(next_active_dir, next_cmd_filename);

    rpc::YyjsonMutDocPtr next_cmd_doc;
    const bool cmd_path_changed = !PathsEqual(next_cmd_path, commands_json_path_);
    if (cmd_path_changed) {
        if (FileExistsUtf8(next_cmd_path)) {
            std::string cmd_err;
            rpc::YyjsonDocPtr loaded_cmds = LoadJsonFileStrict(next_cmd_path, &cmd_err);
            if (!loaded_cmds) {
                return fail(rpc::kInternalError, cmd_err);
            }
            next_cmd_doc.reset(yyjson_doc_mut_copy(loaded_cmds.get(), nullptr));
            if (!next_cmd_doc) {
                return fail(rpc::kInternalError, "Out of memory cloning commands.json");
            }
        } else {
            next_cmd_doc = MakeEmptyObjectDoc();
        }
    }

    // Serialize before touching disk.
    std::string sync_json_text;
    if (need_write_sync) {
        std::string ser_err;
        if (!SerializeMutDocPretty(next_sync_doc.get(), sync_json_text, &ser_err)) {
            return fail(rpc::kInternalError, ser_err);
        }
    }

    std::string local_json_text;
    if (has_local_patch) {
        std::string ser_err;
        if (!SerializeLocalConfig(next_local, local_json_text, &ser_err)) {
            return fail(rpc::kInternalError, ser_err);
        }
    }

    // Transactional disk write: if second write fails, restore first file.
    const bool had_cfg_before = FileExistsUtf8(next_cfg_path);
    std::string prev_cfg_bytes;
    if (need_write_sync && has_local_patch && had_cfg_before) {
        std::string backup_err;
        if (!ReadFileBytesUtf8(next_cfg_path, prev_cfg_bytes, &backup_err)) {
            return fail(rpc::kInternalError, "Failed to snapshot existing config.json before write: " + backup_err);
        }
    }

    if (need_write_sync) {
        std::string io_err;
        if (!AtomicWriteUtf8NoBom(next_cfg_path, sync_json_text, &io_err)) {
            return fail(rpc::kInternalError, io_err);
        }
    }

    if (has_local_patch) {
        std::string io_err;
        if (!AtomicWriteUtf8NoBom(local_json_path_, local_json_text, &io_err)) {
            if (need_write_sync) {
                if (had_cfg_before) {
                    std::string restore_err;
                    if (!AtomicWriteUtf8NoBom(next_cfg_path, prev_cfg_bytes, &restore_err)) {
                        io_err += " (rollback restore failed: " + restore_err + ")";
                    }
                } else {
                    DeleteFileBestEffortUtf8(next_cfg_path);
                }
            }
            return fail(rpc::kInternalError, io_err);
        }
    }

    // Commit in-memory state ONLY after all disk writes succeeded.
    local_ = std::move(next_local);
    sync_doc_ = std::move(next_sync_doc);
    active_config_dir_ = std::move(next_active_dir);
    config_json_path_ = next_cfg_path;
    commands_json_path_ = next_cmd_path;
    if (cmd_path_changed && next_cmd_doc) {
        commands_doc_ = std::move(next_cmd_doc);
    }

    if (out_doc != nullptr && out_result != nullptr) {
        *out_result = BuildConfigGetResultLocked(out_doc);
    }
    return true;
}

std::string ConfigStore::GetUpdaterStateValue(std::string_view key, std::string_view default_val) const {
    std::lock_guard<std::mutex> lock(mutex_);
    const auto it = local_.updater_state.find(std::string(key));
    if (it != local_.updater_state.end() && !it->second.empty()) {
        return it->second;
    }
    return std::string(default_val);
}

yyjson_mut_val* ConfigStore::BuildUpdaterStateResult(yyjson_mut_doc* out_doc) const {
    std::lock_guard<std::mutex> lock(mutex_);
    yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
    MutObjPutVal(out_doc, obj, "updater_state", BuildUpdaterStateObjectLocked(out_doc));
    return obj;
}

bool ConfigStore::SetUpdaterState(
    std::string_view key,
    std::string_view value,
    yyjson_mut_doc* out_doc,
    yyjson_mut_val** out_result,
    std::string* err
) {
    std::lock_guard<std::mutex> lock(mutex_);

    if (key.empty()) {
        SetErr(err, "Invalid params: 'key' must be a non-empty string");
        return false;
    }

    // Clone before mutating for transactional rollback.
    LocalConfig next_local = local_;
    const std::string key_str(key);
    if (value.empty()) {
        next_local.updater_state.erase(key_str);
    } else {
        next_local.updater_state[key_str] = std::string(value);
    }

    std::string local_json_text;
    if (!SerializeLocalConfig(next_local, local_json_text, err)) {
        return false;
    }

    if (!AtomicWriteUtf8NoBom(local_json_path_, local_json_text, err)) {
        return false;
    }

    // Commit in-memory only after atomic disk write succeeds.
    local_ = std::move(next_local);

    if (out_doc != nullptr && out_result != nullptr) {
        yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
        MutObjPutVal(out_doc, obj, "updater_state", BuildUpdaterStateObjectLocked(out_doc));
        *out_result = obj;
    }
    return true;
}

yyjson_mut_val* ConfigStore::BuildCommandsGetResult(yyjson_mut_doc* out_doc) const {
    std::lock_guard<std::mutex> lock(mutex_);
    yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
    MutObjPutStr(out_doc, obj, "path", commands_json_path_);
    yyjson_mut_val* cmds_copy =
        (commands_doc_ && yyjson_mut_doc_get_root(commands_doc_.get()) != nullptr)
            ? yyjson_mut_val_mut_copy(out_doc, yyjson_mut_doc_get_root(commands_doc_.get()))
            : yyjson_mut_obj(out_doc);
    MutObjPutVal(out_doc, obj, "commands", cmds_copy);
    return obj;
}

bool ConfigStore::SaveCommands(
    const yyjson_val* commands_obj,
    yyjson_mut_doc* out_doc,
    yyjson_mut_val** out_result,
    std::string* err
) {
    std::lock_guard<std::mutex> lock(mutex_);

    if (commands_obj == nullptr || !yyjson_is_obj(const_cast<yyjson_val*>(commands_obj))) {
        SetErr(err, "Invalid params: 'commands' must be a JSON object");
        return false;
    }

    // Clone and strip empty keys on clone BEFORE disk write.
    rpc::YyjsonMutDocPtr next_cmds_doc = MakeEmptyObjectDoc();
    yyjson_mut_val* cloned_root = yyjson_val_mut_copy(next_cmds_doc.get(), const_cast<yyjson_val*>(commands_obj));
    if (!cloned_root || !yyjson_mut_is_obj(cloned_root)) {
        SetErr(err, "Failed to clone commands object");
        return false;
    }
    yyjson_mut_doc_set_root(next_cmds_doc.get(), cloned_root);

    StripEmptyCommandKeys(cloned_root);

    std::string cmds_json_text;
    if (!SerializeMutDocPretty(next_cmds_doc.get(), cmds_json_text, err)) {
        return false;
    }

    if (!AtomicWriteUtf8NoBom(commands_json_path_, cmds_json_text, err)) {
        return false;
    }

    // Commit in-memory ONLY after atomic write succeeds.
    commands_doc_ = std::move(next_cmds_doc);

    if (out_doc != nullptr && out_result != nullptr) {
        yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
        MutObjPutBool(out_doc, obj, "ok", true);
        MutObjPutStr(out_doc, obj, "path", commands_json_path_);
        yyjson_mut_val* cmds_copy =
            yyjson_mut_val_mut_copy(out_doc, yyjson_mut_doc_get_root(commands_doc_.get()));
        MutObjPutVal(out_doc, obj, "commands", cmds_copy);
        *out_result = obj;
    }
    return true;
}

std::string ConfigStore::DefaultConfigDir() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return default_config_dir_;
}

std::string ConfigStore::ActiveConfigDir() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return active_config_dir_;
}

std::string ConfigStore::LocalJsonPath() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return local_json_path_;
}

std::string ConfigStore::ConfigJsonPath() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return config_json_path_;
}

std::string ConfigStore::CommandsJsonPath() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return commands_json_path_;
}

bool ConfigStore::MigratedFromV3() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return migrated_from_v3_;
}

bool ConfigStore::IsLoaded() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return loaded_;
}

LocalConfig ConfigStore::GetLocalConfigSnapshot() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return local_;
}

void RegisterConfigRpcMethods(rpc::JsonRpcDispatcher& dispatcher, ConfigStore& store) {
    dispatcher.RegisterMethod(
        "config.get",
        [&store](yyjson_val* params, yyjson_mut_doc* out_doc) -> rpc::MethodResponse {
            rpc::MethodResponse resp;
            rpc::RpcError err;
            if (!ValidateOptionalEmptyParams(params, err)) {
                resp.error = std::move(err);
                return resp;
            }
            resp.result = store.BuildConfigGetResult(out_doc);
            return resp;
        }
    );

    dispatcher.RegisterMethod(
        "config.patch",
        [&store](yyjson_val* params, yyjson_mut_doc* out_doc) -> rpc::MethodResponse {
            rpc::MethodResponse resp;
            if (params == nullptr || !yyjson_is_obj(params)) {
                resp.error = rpc::RpcError{rpc::kInvalidParams, "Invalid params: expected JSON object"};
                return resp;
            }
            yyjson_val* sync_patch = yyjson_obj_get(params, "sync");
            yyjson_val* local_patch = yyjson_obj_get(params, "local");

            std::vector<std::string> replace_sections;
            if (yyjson_val* replace_val = yyjson_obj_get(params, "replace"); replace_val != nullptr) {
                if (!yyjson_is_arr(replace_val)) {
                    resp.error = rpc::RpcError{
                        rpc::kInvalidParams,
                        "Invalid params: 'replace' must be an array of non-empty strings"
                    };
                    return resp;
                }
                yyjson_arr_iter iter = yyjson_arr_iter_with(replace_val);
                yyjson_val* item = nullptr;
                while ((item = yyjson_arr_iter_next(&iter)) != nullptr) {
                    if (!yyjson_is_str(item)) {
                        resp.error = rpc::RpcError{
                            rpc::kInvalidParams,
                            "Invalid params: 'replace' must be an array of non-empty strings"
                        };
                        return resp;
                    }
                    const std::string_view item_sv(yyjson_get_str(item), yyjson_get_len(item));
                    if (TrimAsciiWs(item_sv).empty()) {
                        resp.error = rpc::RpcError{
                            rpc::kInvalidParams,
                            "Invalid params: 'replace' entries must be non-empty strings"
                        };
                        return resp;
                    }
                    replace_sections.emplace_back(item_sv);
                }
            }

            yyjson_mut_val* result = nullptr;
            int err_code = rpc::kInternalError;
            std::string err_msg;
            if (!store.PatchConfig(
                    sync_patch,
                    local_patch,
                    out_doc,
                    &result,
                    &err_code,
                    &err_msg,
                    replace_sections
                )) {
                resp.error = rpc::RpcError{err_code, std::move(err_msg)};
                return resp;
            }
            resp.result = result;
            return resp;
        }
    );

    dispatcher.RegisterMethod(
        "config.get_updater_state",
        [&store](yyjson_val* params, yyjson_mut_doc* out_doc) -> rpc::MethodResponse {
            rpc::MethodResponse resp;
            rpc::RpcError err;
            if (!ValidateOptionalEmptyParams(params, err)) {
                resp.error = std::move(err);
                return resp;
            }
            resp.result = store.BuildUpdaterStateResult(out_doc);
            return resp;
        }
    );

    dispatcher.RegisterMethod(
        "config.set_updater_state",
        [&store](yyjson_val* params, yyjson_mut_doc* out_doc) -> rpc::MethodResponse {
            rpc::MethodResponse resp;
            if (params == nullptr || !yyjson_is_obj(params)) {
                resp.error = rpc::RpcError{rpc::kInvalidParams, "Invalid params: expected JSON object"};
                return resp;
            }
            yyjson_val* key_val = yyjson_obj_get(params, "key");
            yyjson_val* val_val = yyjson_obj_get(params, "value");
            if (key_val == nullptr || !yyjson_is_str(key_val) || yyjson_get_len(key_val) == 0u) {
                resp.error = rpc::RpcError{rpc::kInvalidParams, "Invalid params: 'key' must be a non-empty string"};
                return resp;
            }
            if (val_val == nullptr || !yyjson_is_str(val_val)) {
                resp.error = rpc::RpcError{rpc::kInvalidParams, "Invalid params: 'value' must be a string"};
                return resp;
            }

            const std::string_view key_sv(yyjson_get_str(key_val), yyjson_get_len(key_val));
            const std::string_view val_sv(yyjson_get_str(val_val), yyjson_get_len(val_val));
            yyjson_mut_val* result = nullptr;
            std::string err_msg;
            if (!store.SetUpdaterState(key_sv, val_sv, out_doc, &result, &err_msg)) {
                resp.error = rpc::RpcError{rpc::kInternalError, std::move(err_msg)};
                return resp;
            }
            resp.result = result;
            return resp;
        }
    );

    dispatcher.RegisterMethod(
        "commands.get",
        [&store](yyjson_val* params, yyjson_mut_doc* out_doc) -> rpc::MethodResponse {
            rpc::MethodResponse resp;
            rpc::RpcError err;
            if (!ValidateOptionalEmptyParams(params, err)) {
                resp.error = std::move(err);
                return resp;
            }
            resp.result = store.BuildCommandsGetResult(out_doc);
            return resp;
        }
    );

    dispatcher.RegisterMethod(
        "commands.save",
        [&store](yyjson_val* params, yyjson_mut_doc* out_doc) -> rpc::MethodResponse {
            rpc::MethodResponse resp;
            if (params == nullptr || !yyjson_is_obj(params)) {
                resp.error = rpc::RpcError{rpc::kInvalidParams, "Invalid params: expected JSON object"};
                return resp;
            }
            yyjson_val* commands_val = yyjson_obj_get(params, "commands");
            if (commands_val == nullptr || !yyjson_is_obj(commands_val)) {
                resp.error = rpc::RpcError{rpc::kInvalidParams, "Invalid params: 'commands' must be a JSON object"};
                return resp;
            }
            yyjson_mut_val* result = nullptr;
            std::string err_msg;
            if (!store.SaveCommands(commands_val, out_doc, &result, &err_msg)) {
                resp.error = rpc::RpcError{rpc::kInternalError, std::move(err_msg)};
                return resp;
            }
            resp.result = result;
            return resp;
        }
    );
}

} // namespace uclc::config
