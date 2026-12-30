#include "catia_platform.hpp"

#include <algorithm>
#include <cstdio>
#include <cstring>
#include <exception>
#include <limits>
#include <string>
#include <utility>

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
#include <objbase.h>
#include <oleauto.h>
#include <tlhelp32.h>

#include "json_rpc.hpp"
#include "yyjson.h"

#if defined(_MSC_VER)
#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "oleaut32.lib")
#endif

namespace uclc::catia {

namespace {

void SetErr(std::string* err, std::string msg) {
    if (err != nullptr) {
        *err = std::move(msg);
    }
}

std::string_view TrimAsciiWs(std::string_view s) noexcept {
    while (!s.empty()) {
        const char ch = s.front();
        if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') {
            s.remove_prefix(1u);
        } else {
            break;
        }
    }
    while (!s.empty()) {
        const char ch = s.back();
        if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') {
            s.remove_suffix(1u);
        } else {
            break;
        }
    }
    return s;
}

bool EqualsIgnoreCaseAscii(std::string_view a, std::string_view b) noexcept {
    if (a.size() != b.size()) {
        return false;
    }
    for (std::size_t i = 0u; i < a.size(); ++i) {
        char ca = a[i];
        if (ca >= 'A' && ca <= 'Z') {
            ca = static_cast<char>(ca - 'A' + 'a');
        }
        char cb = b[i];
        if (cb >= 'A' && cb <= 'Z') {
            cb = static_cast<char>(cb - 'A' + 'a');
        }
        if (ca != cb) {
            return false;
        }
    }
    return true;
}

bool TryParseEngineModeStrict(std::string_view raw, EngineMode& out) noexcept {
    const std::string_view s = TrimAsciiWs(raw);
    if (EqualsIgnoreCaseAscii(s, "legacy")) {
        out = EngineMode::Legacy;
        return true;
    }
    if (EqualsIgnoreCaseAscii(s, "com_standard")) {
        out = EngineMode::ComStandard;
        return true;
    }
    if (EqualsIgnoreCaseAscii(s, "com_bifrost")) {
        out = EngineMode::ComBifrost;
        return true;
    }
    return false;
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

std::string FormatHResultHex(std::uint32_t hresult) {
    char buf[16]{};
    std::snprintf(buf, sizeof(buf), "0x%08X", static_cast<unsigned int>(hresult));
    return std::string(buf);
}

std::string FormatComError(std::string_view error, std::uint32_t hresult) {
    std::string msg(error.empty() ? "COM call failed" : std::string(error));
    if (hresult != 0u) {
        const std::string hex = FormatHResultHex(hresult);
        if (msg.find(hex) == std::string::npos) {
            msg += " (hr=" + hex + ")";
        }
    }
    return msg;
}

std::string FormatCooldownError(std::uint32_t pid, std::string_view last_error) {
    std::string msg = "PID " + std::to_string(pid) + " is in COM failure cooldown";
    if (!last_error.empty()) {
        msg += ": ";
        msg.append(last_error.data(), last_error.size());
    }
    return msg;
}

bool IsDisconnectHresult(std::uint32_t hresult) noexcept {
    return hresult == 0x80010108u || hresult == 0x800706BAu || hresult == 0x800401FDu;
}

std::uint64_t GetProcessCreationTimeWin(std::uint32_t pid) {
    if (pid == 0u) {
        return 0u;
    }
    HANDLE process = OpenProcess(
        PROCESS_QUERY_LIMITED_INFORMATION,
        FALSE,
        static_cast<DWORD>(pid)
    );
    if (process == nullptr) {
        return 0u;
    }
    FILETIME create_ft{};
    FILETIME exit_ft{};
    FILETIME kernel_ft{};
    FILETIME user_ft{};
    const BOOL ok = GetProcessTimes(process, &create_ft, &exit_ft, &kernel_ft, &user_ft);
    CloseHandle(process);
    if (ok == FALSE) {
        return 0u;
    }
    ULARGE_INTEGER exit_u{};
    exit_u.LowPart = exit_ft.dwLowDateTime;
    exit_u.HighPart = exit_ft.dwHighDateTime;
    if (exit_u.QuadPart != 0u) {
        return 0u;
    }
    ULARGE_INTEGER create_u{};
    create_u.LowPart = create_ft.dwLowDateTime;
    create_u.HighPart = create_ft.dwHighDateTime;
    return static_cast<std::uint64_t>(create_u.QuadPart);
}

class UniqueWinHandle {
public:
    explicit UniqueWinHandle(HANDLE handle = nullptr) noexcept : handle_(handle) {}
    ~UniqueWinHandle() {
        if (handle_ != nullptr && handle_ != INVALID_HANDLE_VALUE) {
            CloseHandle(handle_);
        }
    }

    UniqueWinHandle(const UniqueWinHandle&) = delete;
    UniqueWinHandle& operator=(const UniqueWinHandle&) = delete;

    HANDLE get() const noexcept { return handle_; }
    bool valid() const noexcept { return handle_ != nullptr && handle_ != INVALID_HANDLE_VALUE; }

private:
    HANDLE handle_;
};

wchar_t LowerWChar(wchar_t ch) noexcept {
    if (ch >= L'A' && ch <= L'Z') {
        return static_cast<wchar_t>(ch - L'A' + L'a');
    }
    return ch;
}

bool ContainsIgnoreCaseW(std::wstring_view haystack, std::wstring_view needle) noexcept {
    if (needle.empty()) {
        return true;
    }
    if (needle.size() > haystack.size()) {
        return false;
    }
    for (std::size_t i = 0u; i + needle.size() <= haystack.size(); ++i) {
        bool match = true;
        for (std::size_t j = 0u; j < needle.size(); ++j) {
            if (LowerWChar(haystack[i + j]) != LowerWChar(needle[j])) {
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

bool EqualsIgnoreCaseW(std::wstring_view a, std::wstring_view b) noexcept {
    if (a.size() != b.size()) {
        return false;
    }
    for (std::size_t i = 0u; i < a.size(); ++i) {
        if (LowerWChar(a[i]) != LowerWChar(b[i])) {
            return false;
        }
    }
    return true;
}

struct WindowCandidate {
    HWND main_hwnd = nullptr;
    std::wstring title;
    bool has_catia_title = false;
};

BOOL CALLBACK EnumTopLevelWindowsProc(HWND hwnd, LPARAM lparam) {
    auto* candidates = reinterpret_cast<std::unordered_map<DWORD, WindowCandidate>*>(lparam);
    if (candidates == nullptr) {
        return TRUE;
    }
    if (IsWindowVisible(hwnd) == FALSE) {
        return TRUE;
    }
    DWORD pid = 0u;
    if (GetWindowThreadProcessId(hwnd, &pid) == 0u || pid == 0u) {
        return TRUE;
    }
    int title_len = GetWindowTextLengthW(hwnd);
    std::wstring title;
    if (title_len > 0) {
        title.resize(static_cast<std::size_t>(title_len) + 1u);
        const int copied = GetWindowTextW(hwnd, title.data(), title_len + 1);
        if (copied > 0) {
            title.resize(static_cast<std::size_t>(copied));
        } else {
            title.clear();
        }
    }
    const bool has_catia = ContainsIgnoreCaseW(title, L"CATIA");
    auto it = candidates->find(pid);
    if (it == candidates->end()) {
        WindowCandidate cand;
        cand.main_hwnd = hwnd;
        cand.title = title;
        cand.has_catia_title = has_catia;
        candidates->emplace(pid, std::move(cand));
    } else if (has_catia && !it->second.has_catia_title) {
        it->second.main_hwnd = hwnd;
        it->second.title = title;
        it->second.has_catia_title = true;
    }
    return TRUE;
}

struct FindDescendantContext {
    std::wstring_view needle;
    HWND found = nullptr;
};

BOOL CALLBACK EnumChildWindowsProc(HWND hwnd, LPARAM lparam) {
    auto* ctx = reinterpret_cast<FindDescendantContext*>(lparam);
    if (ctx == nullptr) {
        return TRUE;
    }
    wchar_t class_name[256]{};
    const int len = GetClassNameW(hwnd, class_name, 256);
    if (len > 0 &&
        ContainsIgnoreCaseW(std::wstring_view(class_name, static_cast<std::size_t>(len)), ctx->needle)) {
        ctx->found = hwnd;
        return FALSE;
    }
    return TRUE;
}

HWND FindDescendantByClassContains(HWND parent, std::wstring_view needle) {
    if (parent == nullptr) {
        return nullptr;
    }
    FindDescendantContext ctx;
    ctx.needle = needle;
    EnumChildWindows(parent, EnumChildWindowsProc, reinterpret_cast<LPARAM>(&ctx));
    return ctx.found;
}

HWND FindPowerInputEdit(HWND main_hwnd) {
    if (main_hwnd == nullptr) {
        return nullptr;
    }
    HWND status = FindWindowExW(main_hwnd, nullptr, L"msctls_statusbar321", nullptr);
    if (status == nullptr) {
        status = FindDescendantByClassContains(main_hwnd, L"statusbar");
    }
    if (status == nullptr) {
        return nullptr;
    }
    return FindDescendantByClassContains(status, L"edit");
}

template <typename T>
class ComPtr {
public:
    ComPtr() noexcept = default;
    explicit ComPtr(T* ptr) noexcept : ptr_(ptr) {}
    ~ComPtr() { Reset(); }

    ComPtr(const ComPtr&) = delete;
    ComPtr& operator=(const ComPtr&) = delete;

    T* get() const noexcept { return ptr_; }
    explicit operator bool() const noexcept { return ptr_ != nullptr; }

    void Reset(T* ptr = nullptr) noexcept {
        if (ptr_ != nullptr) {
            ptr_->Release();
        }
        ptr_ = ptr;
    }

private:
    T* ptr_ = nullptr;
};

struct VariantGuard {
    VARIANT v;

    VariantGuard() noexcept { VariantInit(&v); }
    ~VariantGuard() { VariantClear(&v); }

    VariantGuard(const VariantGuard&) = delete;
    VariantGuard& operator=(const VariantGuard&) = delete;

    VARIANT* get() noexcept { return &v; }
};

void ClearExcepInfo(EXCEPINFO& excep) noexcept {
    if (excep.bstrSource != nullptr) {
        SysFreeString(excep.bstrSource);
        excep.bstrSource = nullptr;
    }
    if (excep.bstrDescription != nullptr) {
        SysFreeString(excep.bstrDescription);
        excep.bstrDescription = nullptr;
    }
    if (excep.bstrHelpFile != nullptr) {
        SysFreeString(excep.bstrHelpFile);
        excep.bstrHelpFile = nullptr;
    }
}

ComCallResult MakeDispatchError(const wchar_t* method_name, HRESULT hr, const EXCEPINFO& excep) {
    std::string detail;
    if (excep.bstrDescription != nullptr) {
        detail = BstrToUtf8(excep.bstrDescription);
    } else if (excep.bstrSource != nullptr) {
        detail = BstrToUtf8(excep.bstrSource);
    }
    ComCallResult res;
    res.ok = false;
    res.hresult = static_cast<std::uint32_t>(hr);
    std::string msg = std::string("IDispatch::Invoke(") + WideToUtf8(method_name) + ") failed";
    if (!detail.empty()) {
        msg = detail + " (" + msg + ")";
    }
    res.error = FormatComError(msg, res.hresult);
    return res;
}

bool ResolveDispId(IDispatch* app, const wchar_t* name, DISPID& out_dispid, ComCallResult& out_err) {
    out_dispid = DISPID_UNKNOWN;
    LPOLESTR name_ptr = const_cast<LPOLESTR>(name);
    const HRESULT hr = app->GetIDsOfNames(IID_NULL, &name_ptr, 1, LOCALE_USER_DEFAULT, &out_dispid);
    if (FAILED(hr) || out_dispid == DISPID_UNKNOWN) {
        out_err.ok = false;
        out_err.hresult = static_cast<std::uint32_t>(hr);
        out_err.error = FormatComError(
            std::string("GetIDsOfNames failed for ") + WideToUtf8(name),
            out_err.hresult
        );
        return false;
    }
    return true;
}

ComCallResult InvokeGetWorkbenchId(IDispatch* app) {
    ComCallResult err;
    if (app == nullptr) {
        err.error = "Null IDispatch";
        return err;
    }
    DISPID dispid = DISPID_UNKNOWN;
    if (!ResolveDispId(app, L"GetWorkbenchId", dispid, err)) {
        return err;
    }
    DISPPARAMS params{};
    VariantGuard result;
    EXCEPINFO excep{};
    UINT arg_err = 0u;
    const HRESULT hr = app->Invoke(
        dispid,
        IID_NULL,
        LOCALE_USER_DEFAULT,
        DISPATCH_METHOD | DISPATCH_PROPERTYGET,
        &params,
        result.get(),
        &excep,
        &arg_err
    );
    if (FAILED(hr)) {
        ComCallResult fail = MakeDispatchError(L"GetWorkbenchId", hr, excep);
        ClearExcepInfo(excep);
        return fail;
    }
    ClearExcepInfo(excep);
    ComCallResult ok;
    ok.ok = true;
    if (result.v.vt == VT_BSTR) {
        ok.value = BstrToUtf8(result.v.bstrVal);
    } else if (result.v.vt == VT_EMPTY || result.v.vt == VT_NULL) {
        ok.value.clear();
    } else {
        VariantGuard converted;
        const HRESULT conv_hr = VariantChangeType(converted.get(), result.get(), 0, VT_BSTR);
        if (FAILED(conv_hr)) {
            ComCallResult fail;
            fail.hresult = static_cast<std::uint32_t>(conv_hr);
            fail.error = FormatComError("GetWorkbenchId returned a non-string value", fail.hresult);
            return fail;
        }
        if (converted.v.vt == VT_BSTR) {
            ok.value = BstrToUtf8(converted.v.bstrVal);
        }
    }
    return ok;
}

ComCallResult InvokeStartCommand(IDispatch* app, std::string_view header_id) {
    ComCallResult err;
    if (app == nullptr) {
        err.error = "Null IDispatch";
        return err;
    }
    DISPID dispid = DISPID_UNKNOWN;
    if (!ResolveDispId(app, L"StartCommand", dispid, err)) {
        return err;
    }
    std::wstring wide;
    if (!Utf8ToWide(header_id, wide)) {
        err.error = "Invalid UTF-8 header_id";
        return err;
    }
    if (wide.size() > static_cast<std::size_t>(std::numeric_limits<UINT>::max())) {
        err.error = "header_id is too long";
        return err;
    }
    BSTR bstr = SysAllocStringLen(wide.data(), static_cast<UINT>(wide.size()));
    if (bstr == nullptr) {
        err.error = "Out of memory allocating BSTR";
        return err;
    }
    VariantGuard arg;
    arg.v.vt = VT_BSTR;
    arg.v.bstrVal = bstr;
    DISPPARAMS params{};
    params.rgvarg = arg.get();
    params.cArgs = 1u;
    params.rgdispidNamedArgs = nullptr;
    params.cNamedArgs = 0u;
    VariantGuard result;
    EXCEPINFO excep{};
    UINT arg_err = 0u;
    const HRESULT hr = app->Invoke(
        dispid,
        IID_NULL,
        LOCALE_USER_DEFAULT,
        DISPATCH_METHOD | DISPATCH_PROPERTYGET,
        &params,
        result.get(),
        &excep,
        &arg_err
    );
    if (FAILED(hr)) {
        ComCallResult fail = MakeDispatchError(L"StartCommand", hr, excep);
        ClearExcepInfo(excep);
        return fail;
    }
    ClearExcepInfo(excep);
    ComCallResult ok;
    ok.ok = true;
    return ok;
}

template <typename Fn>
Fn ResolveExport(HMODULE mod, const char* name) {
    FARPROC proc = GetProcAddress(mod, name);
    Fn fn = nullptr;
    static_assert(sizeof(Fn) == sizeof(proc), "function pointer sizes must match FARPROC");
    std::memcpy(&fn, &proc, sizeof(fn));
    return fn;
}

using BifrostConnectByHwndFn = HRESULT (*)(HWND, const BifrostTargetSpec*, std::uint32_t, IDispatch**);
using BifrostConnectByPidFn = HRESULT (*)(std::uint32_t, const BifrostTargetSpec*, std::uint32_t, IDispatch**);
using BifrostProbeRefCountFn = HRESULT (*)(
    std::uint32_t,
    const BifrostTargetSpec*,
    std::uint32_t,
    std::uint32_t*,
    std::uint32_t*,
    std::uint32_t*,
    std::uint32_t*
);
using BifrostGetLastErrorMsgFn = void (*)(wchar_t*, int);

class Win32ProcessProvider final : public IProcessProvider {
public:
    std::vector<CatiaInstanceInfo> EnumerateCatiaInstances() const override;
    std::uint64_t GetProcessCreationTime(std::uint32_t pid) const override {
        return GetProcessCreationTimeWin(pid);
    }
    std::uint32_t ResolvePidFromHwnd(std::uint64_t hwnd) const override;
    std::uint64_t NowMs() const override {
        return static_cast<std::uint64_t>(GetTickCount64());
    }
};

std::vector<CatiaInstanceInfo> Win32ProcessProvider::EnumerateCatiaInstances() const {
    std::vector<CatiaInstanceInfo> result;
    UniqueWinHandle snapshot(CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0));
    if (!snapshot.valid()) {
        return result;
    }

    std::unordered_map<DWORD, WindowCandidate> windows;
    EnumWindows(EnumTopLevelWindowsProc, reinterpret_cast<LPARAM>(&windows));

    PROCESSENTRY32W pe{};
    pe.dwSize = static_cast<DWORD>(sizeof(pe));
    if (Process32FirstW(snapshot.get(), &pe) == FALSE) {
        return result;
    }
    do {
        if (!EqualsIgnoreCaseW(std::wstring_view(pe.szExeFile), L"CNEXT.exe")) {
            continue;
        }
        CatiaInstanceInfo info;
        info.pid = static_cast<std::uint32_t>(pe.th32ProcessID);
        info.creation_time = GetProcessCreationTimeWin(info.pid);

        std::string exe_path;
        {
            UniqueWinHandle proc(OpenProcess(
                PROCESS_QUERY_LIMITED_INFORMATION,
                FALSE,
                pe.th32ProcessID
            ));
            if (proc.valid()) {
                std::wstring path_buf(32768u, L'\0');
                DWORD path_len = static_cast<DWORD>(path_buf.size());
                if (QueryFullProcessImageNameW(proc.get(), 0, path_buf.data(), &path_len) != FALSE &&
                    path_len > 0u) {
                    path_buf.resize(static_cast<std::size_t>(path_len));
                    exe_path = WideToUtf8(path_buf);
                }
            }
        }
        info.exe_path = exe_path;
        info.install_root = DeriveCatiaInstallRootFromExePath(exe_path);

        auto wit = windows.find(pe.th32ProcessID);
        if (wit != windows.end()) {
            info.main_hwnd = static_cast<std::uint64_t>(
                reinterpret_cast<std::uintptr_t>(wit->second.main_hwnd)
            );
            info.window_title = WideToUtf8(wit->second.title);
            info.power_input_hwnd = static_cast<std::uint64_t>(
                reinterpret_cast<std::uintptr_t>(FindPowerInputEdit(wit->second.main_hwnd))
            );
        }
        info.channel = "Power-Input";
        result.push_back(std::move(info));
    } while (Process32NextW(snapshot.get(), &pe) != FALSE);
    return result;
}

std::uint32_t Win32ProcessProvider::ResolvePidFromHwnd(std::uint64_t hwnd) const {
    if (hwnd == 0u) {
        return 0u;
    }
    HWND win = reinterpret_cast<HWND>(static_cast<std::uintptr_t>(hwnd));
    DWORD pid = 0u;
    const DWORD tid = GetWindowThreadProcessId(win, &pid);
    if (tid == 0u || pid == 0u) {
        return 0u;
    }
    return static_cast<std::uint32_t>(pid);
}

class Win32ComSessionBackend final : public IComSessionBackend {
public:
    explicit Win32ComSessionBackend(StaComExecutor* executor) : executor_(executor) {}
    ~Win32ComSessionBackend() override {
        try {
            if (executor_ != nullptr && executor_->IsRunning()) {
                executor_->Invoke([this]() { CleanupOnSta(); });
                return;
            }
        } catch (...) {
        }
        CleanupOnSta();
    }

    bool Configure(const CatiaConfig& cfg, std::string* out_error) override;
    bool IsBifrostLoaded() const override;
    ComCallResult GetWorkbenchIdRot(std::uint32_t pid) override;
    ComCallResult StartCommandRot(std::uint32_t pid, std::string_view header_id) override;
    ComCallResult GetWorkbenchIdBifrost(std::uint32_t pid, std::uint64_t hwnd) override;
    ComCallResult StartCommandBifrost(
        std::uint32_t pid,
        std::uint64_t hwnd,
        std::string_view header_id
    ) override;
    ComCallResult InvokeBifrostRaw(
        std::uint32_t pid,
        std::uint64_t hwnd,
        const RawComCallback& callback
    ) override;
    void InvalidatePid(std::uint32_t pid) override;
    void ClearAll() override;

private:
    struct CacheEntry {
        IDispatch* disp = nullptr;
        std::uint64_t creation_time = 0;
    };

    struct AppHandle {
        IDispatch* disp = nullptr;
        bool owned = false;
    };

    template <typename Fn>
    ComCallResult RunCom(Fn&& fn) {
        try {
            if (executor_ == nullptr || !executor_->IsRunning()) {
                ComCallResult res;
                res.error = "STA COM executor is not running";
                return res;
            }
            return executor_->Invoke(std::forward<Fn>(fn));
        } catch (const std::exception& ex) {
            ComCallResult res;
            res.error = ex.what();
            return res;
        } catch (...) {
            ComCallResult res;
            res.error = "Unknown STA COM error";
            return res;
        }
    }

    bool ConfigureOnSta(const CatiaConfig& cfg, std::string* out_error);
    void CleanupOnSta() noexcept;
    ComCallResult GetWorkbenchIdRotOnSta(std::uint32_t pid);
    ComCallResult StartCommandRotOnSta(std::uint32_t pid, std::string_view header_id);
    ComCallResult GetWorkbenchIdBifrostOnSta(std::uint32_t pid, std::uint64_t hwnd);
    ComCallResult StartCommandBifrostOnSta(
        std::uint32_t pid,
        std::uint64_t hwnd,
        std::string_view header_id
    );
    ComCallResult InvokeBifrostRawOnSta(
        std::uint32_t pid,
        std::uint64_t hwnd,
        const RawComCallback& callback
    );
    bool AcquireRotApp(ComPtr<IDispatch>& out_app, ComCallResult& out_err);
    bool AcquireBifrostApp(
        std::uint32_t pid,
        std::uint64_t hwnd,
        AppHandle& out_handle,
        ComCallResult& out_err
    );
    BifrostTargetSpec BuildTargetSpec() const noexcept;
    std::string ReadBifrostLastError() const;
    void EvictCachedByPid(std::uint32_t pid) noexcept;
    void InvalidatePidOnSta(std::uint32_t pid) noexcept;
    void ClearAllOnSta() noexcept;

    StaComExecutor* executor_ = nullptr;
    CatiaConfig cfg_;
    HMODULE hmod_ = nullptr;
    BifrostConnectByHwndFn connect_by_hwnd_ = nullptr;
    BifrostConnectByPidFn connect_by_pid_ = nullptr;
    BifrostProbeRefCountFn probe_refcount_ = nullptr;
    BifrostGetLastErrorMsgFn get_last_error_msg_ = nullptr;
    std::wstring module_wide_;
    std::string symbol_ascii_;
    std::unordered_map<std::uint32_t, CacheEntry> cache_;
    std::string last_bifrost_error_;
    std::atomic<bool> bifrost_loaded_{false};
};

bool Win32ComSessionBackend::Configure(const CatiaConfig& cfg, std::string* out_error) {
    try {
        if (executor_ == nullptr || !executor_->IsRunning()) {
            SetErr(out_error, "STA COM executor is not running");
            return false;
        }
        return executor_->Invoke([this, &cfg, out_error]() {
            return ConfigureOnSta(cfg, out_error);
        });
    } catch (const std::exception& ex) {
        SetErr(out_error, ex.what());
        return false;
    } catch (...) {
        SetErr(out_error, "Unknown error configuring COM backend");
        return false;
    }
}

bool Win32ComSessionBackend::IsBifrostLoaded() const {
    return bifrost_loaded_.load(std::memory_order_acquire);
}

void Win32ComSessionBackend::CleanupOnSta() noexcept {
    ClearAllOnSta();
    if (hmod_ != nullptr) {
        FreeLibrary(hmod_);
        hmod_ = nullptr;
    }
    connect_by_hwnd_ = nullptr;
    connect_by_pid_ = nullptr;
    probe_refcount_ = nullptr;
    get_last_error_msg_ = nullptr;
    module_wide_.clear();
    symbol_ascii_.clear();
    last_bifrost_error_.clear();
    bifrost_loaded_.store(false, std::memory_order_release);
}

void Win32ComSessionBackend::ClearAllOnSta() noexcept {
    for (auto& kv : cache_) {
        if (kv.second.disp != nullptr) {
            kv.second.disp->Release();
        }
    }
    cache_.clear();
}

void Win32ComSessionBackend::EvictCachedByPid(std::uint32_t pid) noexcept {
    auto it = cache_.find(pid);
    if (it != cache_.end()) {
        if (it->second.disp != nullptr) {
            it->second.disp->Release();
        }
        cache_.erase(it);
    }
}

void Win32ComSessionBackend::InvalidatePidOnSta(std::uint32_t pid) noexcept {
    EvictCachedByPid(pid);
}

bool Win32ComSessionBackend::ConfigureOnSta(const CatiaConfig& cfg, std::string* out_error) {
    CleanupOnSta();
    cfg_ = cfg;
    if (cfg_.mode != EngineMode::ComBifrost) {
        return true;
    }

    auto fail = [&](std::string message) -> bool {
        last_bifrost_error_ = std::move(message);
        SetErr(out_error, last_bifrost_error_);
        bifrost_loaded_.store(false, std::memory_order_release);
        return false;
    };

    if (cfg_.bifrost_dll_path.empty()) {
        return fail("Bifrost DLL path is not configured");
    }
    std::wstring dll_wide;
    if (!Utf8ToWide(cfg_.bifrost_dll_path, dll_wide) || dll_wide.empty()) {
        return fail("Invalid UTF-8 Bifrost DLL path");
    }
    HMODULE mod = LoadLibraryW(dll_wide.c_str());
    if (mod == nullptr) {
        const DWORD code = GetLastError();
        return fail(
            "Failed to load Bifrost DLL '" + cfg_.bifrost_dll_path +
            "' (Win32 error " + std::to_string(code) + ")"
        );
    }
    hmod_ = mod;
    connect_by_hwnd_ = ResolveExport<BifrostConnectByHwndFn>(hmod_, "Bifrost_ConnectByHwnd");
    connect_by_pid_ = ResolveExport<BifrostConnectByPidFn>(hmod_, "Bifrost_ConnectByPid");
    probe_refcount_ = ResolveExport<BifrostProbeRefCountFn>(hmod_, "Bifrost_ProbeRefCountByPid");
    get_last_error_msg_ = ResolveExport<BifrostGetLastErrorMsgFn>(hmod_, "Bifrost_GetLastErrorMsg");
    if (connect_by_hwnd_ == nullptr || connect_by_pid_ == nullptr ||
        probe_refcount_ == nullptr || get_last_error_msg_ == nullptr) {
        std::string missing;
        auto append_missing = [&missing](const char* name, bool present) {
            if (!present) {
                if (!missing.empty()) {
                    missing += ", ";
                }
                missing += name;
            }
        };
        append_missing("Bifrost_ConnectByHwnd", connect_by_hwnd_ != nullptr);
        append_missing("Bifrost_ConnectByPid", connect_by_pid_ != nullptr);
        append_missing("Bifrost_ProbeRefCountByPid", probe_refcount_ != nullptr);
        append_missing("Bifrost_GetLastErrorMsg", get_last_error_msg_ != nullptr);
        CleanupOnSta();
        return fail("Bifrost DLL is missing required export(s): " + missing);
    }
    if (!Utf8ToWide(cfg_.bifrost_module, module_wide_)) {
        CleanupOnSta();
        return fail("Invalid UTF-8 Bifrost module name");
    }
    symbol_ascii_ = cfg_.bifrost_symbol;
    last_bifrost_error_.clear();
    bifrost_loaded_.store(true, std::memory_order_release);
    return true;
}

bool Win32ComSessionBackend::AcquireRotApp(ComPtr<IDispatch>& out_app, ComCallResult& out_err) {
    CLSID clsid{};
    HRESULT hr = CLSIDFromProgID(L"CATIA.Application", &clsid);
    if (FAILED(hr)) {
        out_err.ok = false;
        out_err.hresult = static_cast<std::uint32_t>(hr);
        out_err.error = FormatComError("CLSIDFromProgID(CATIA.Application) failed", out_err.hresult);
        return false;
    }
    IUnknown* raw_unknown = nullptr;
    hr = GetActiveObject(clsid, nullptr, &raw_unknown);
    if (FAILED(hr) || raw_unknown == nullptr) {
        if (raw_unknown != nullptr) {
            raw_unknown->Release();
        }
        out_err.ok = false;
        out_err.hresult = static_cast<std::uint32_t>(hr);
        out_err.error = FormatComError("No active CATIA.Application in ROT", out_err.hresult);
        return false;
    }
    ComPtr<IUnknown> unknown(raw_unknown);
    void* disp_void = nullptr;
    hr = unknown.get()->QueryInterface(IID_IDispatch, &disp_void);
    if (FAILED(hr) || disp_void == nullptr) {
        out_err.ok = false;
        out_err.hresult = static_cast<std::uint32_t>(hr);
        out_err.error = FormatComError("CATIA.Application does not expose IDispatch", out_err.hresult);
        return false;
    }
    out_app.Reset(static_cast<IDispatch*>(disp_void));
    return true;
}

ComCallResult Win32ComSessionBackend::GetWorkbenchIdRotOnSta(std::uint32_t pid) {
    static_cast<void>(pid);
    ComPtr<IDispatch> app;
    ComCallResult err;
    if (!AcquireRotApp(app, err)) {
        return err;
    }
    return InvokeGetWorkbenchId(app.get());
}

ComCallResult Win32ComSessionBackend::StartCommandRotOnSta(
    std::uint32_t pid,
    std::string_view header_id
) {
    static_cast<void>(pid);
    ComPtr<IDispatch> app;
    ComCallResult err;
    if (!AcquireRotApp(app, err)) {
        return err;
    }
    return InvokeStartCommand(app.get(), header_id);
}

ComCallResult Win32ComSessionBackend::GetWorkbenchIdRot(std::uint32_t pid) {
    return RunCom([this, pid]() { return GetWorkbenchIdRotOnSta(pid); });
}

ComCallResult Win32ComSessionBackend::StartCommandRot(
    std::uint32_t pid,
    std::string_view header_id
) {
    std::string header_copy(header_id);
    return RunCom([this, pid, header_copy]() {
        return StartCommandRotOnSta(pid, header_copy);
    });
}

BifrostTargetSpec Win32ComSessionBackend::BuildTargetSpec() const noexcept {
    BifrostTargetSpec spec;
    spec.signature = kBifrostSpecSignature;
    spec.struct_size = 32u;
    spec.flags = kBifrostFlagBorrowedPtr;
    spec.module_name = module_wide_.c_str();
    spec.factory_symbol = symbol_ascii_.c_str();
    return spec;
}

std::string Win32ComSessionBackend::ReadBifrostLastError() const {
    if (get_last_error_msg_ == nullptr) {
        return {};
    }
    wchar_t buf[1024]{};
    get_last_error_msg_(buf, 512);
    buf[1023] = L'\0';
    return WideToUtf8(std::wstring_view(buf));
}

bool Win32ComSessionBackend::AcquireBifrostApp(
    std::uint32_t pid,
    std::uint64_t hwnd,
    AppHandle& out_handle,
    ComCallResult& out_err
) {
    out_handle = AppHandle{};
    if (!bifrost_loaded_.load(std::memory_order_acquire) || hmod_ == nullptr) {
        out_err.ok = false;
        out_err.hresult = 0u;
        out_err.error = last_bifrost_error_.empty()
            ? "Bifrost backend is not loaded"
            : last_bifrost_error_;
        return false;
    }

    std::uint64_t creation_time = 0u;
    if (pid != 0u) {
        creation_time = GetProcessCreationTimeWin(pid);
        if (creation_time == 0u) {
            EvictCachedByPid(pid);
            out_err.ok = false;
            out_err.hresult = 0x80070006u;
            out_err.error = "Target process is not alive (pid=" + std::to_string(pid) + ")";
            return false;
        }
        auto it = cache_.find(pid);
        if (it != cache_.end()) {
            if (it->second.creation_time == creation_time && it->second.disp != nullptr) {
                out_handle.disp = it->second.disp;
                out_handle.owned = false;
                return true;
            }
            if (it->second.disp != nullptr) {
                it->second.disp->Release();
            }
            cache_.erase(it);
        }
    }

    BifrostTargetSpec spec = BuildTargetSpec();
    const std::uint32_t timeout_ms = cfg_.timeout_ms > 0u ? cfg_.timeout_ms : 1500u;
    IDispatch* raw_disp = nullptr;
    HRESULT hr = E_FAIL;
    if (pid != 0u && connect_by_pid_ != nullptr) {
        hr = connect_by_pid_(pid, &spec, timeout_ms, &raw_disp);
    } else if (hwnd != 0u && connect_by_hwnd_ != nullptr) {
        HWND win = reinterpret_cast<HWND>(static_cast<std::uintptr_t>(hwnd));
        hr = connect_by_hwnd_(win, &spec, timeout_ms, &raw_disp);
    } else {
        out_err.ok = false;
        out_err.hresult = static_cast<std::uint32_t>(E_INVALIDARG);
        out_err.error = "No valid PID/HWND for Bifrost connect";
        return false;
    }
    if (FAILED(hr) || raw_disp == nullptr) {
        if (raw_disp != nullptr) {
            raw_disp->Release();
        }
        std::string detail = ReadBifrostLastError();
        if (detail.empty()) {
            detail = "Bifrost connect failed";
        }
        out_err.ok = false;
        out_err.hresult = static_cast<std::uint32_t>(hr);
        out_err.error = FormatComError(detail, out_err.hresult);
        return false;
    }

    if (pid != 0u) {
        const std::uint64_t after_time = GetProcessCreationTimeWin(pid);
        if (after_time == 0u || after_time != creation_time) {
            raw_disp->Release();
            out_err.ok = false;
            out_err.hresult = 0x80070006u;
            out_err.error = "Target process exited during Bifrost connect";
            return false;
        }
        CacheEntry entry;
        entry.disp = raw_disp;
        entry.creation_time = creation_time;
        cache_[pid] = entry;
        out_handle.disp = raw_disp;
        out_handle.owned = false;
        return true;
    }

    out_handle.disp = raw_disp;
    out_handle.owned = true;
    return true;
}

ComCallResult Win32ComSessionBackend::GetWorkbenchIdBifrostOnSta(
    std::uint32_t pid,
    std::uint64_t hwnd
) {
    AppHandle handle;
    ComCallResult err;
    if (!AcquireBifrostApp(pid, hwnd, handle, err)) {
        return err;
    }
    ComCallResult res = InvokeGetWorkbenchId(handle.disp);
    if (handle.owned) {
        if (handle.disp != nullptr) {
            handle.disp->Release();
        }
    } else if (!res.ok && pid != 0u && IsDisconnectHresult(res.hresult)) {
        EvictCachedByPid(pid);
    }
    return res;
}

ComCallResult Win32ComSessionBackend::StartCommandBifrostOnSta(
    std::uint32_t pid,
    std::uint64_t hwnd,
    std::string_view header_id
) {
    AppHandle handle;
    ComCallResult err;
    if (!AcquireBifrostApp(pid, hwnd, handle, err)) {
        return err;
    }
    ComCallResult res = InvokeStartCommand(handle.disp, header_id);
    if (handle.owned) {
        if (handle.disp != nullptr) {
            handle.disp->Release();
        }
    } else if (!res.ok && pid != 0u && IsDisconnectHresult(res.hresult)) {
        EvictCachedByPid(pid);
    }
    return res;
}

ComCallResult Win32ComSessionBackend::GetWorkbenchIdBifrost(
    std::uint32_t pid,
    std::uint64_t hwnd
) {
    return RunCom([this, pid, hwnd]() { return GetWorkbenchIdBifrostOnSta(pid, hwnd); });
}

ComCallResult Win32ComSessionBackend::StartCommandBifrost(
    std::uint32_t pid,
    std::uint64_t hwnd,
    std::string_view header_id
) {
    std::string header_copy(header_id);
    return RunCom([this, pid, hwnd, header_copy]() {
        return StartCommandBifrostOnSta(pid, hwnd, header_copy);
    });
}

ComCallResult Win32ComSessionBackend::InvokeBifrostRawOnSta(
    std::uint32_t pid,
    std::uint64_t hwnd,
    const RawComCallback& callback
) {
    if (!callback) {
        ComCallResult err;
        err.ok = false;
        err.error = "Null RawComCallback";
        return err;
    }
    AppHandle handle;
    ComCallResult err;
    if (!AcquireBifrostApp(pid, hwnd, handle, err)) {
        return err;
    }
    ComCallResult res;
    try {
        res = callback(static_cast<void*>(handle.disp));
    } catch (const std::exception& ex) {
        res.ok = false;
        res.error = ex.what();
    } catch (...) {
        res.ok = false;
        res.error = "Unknown exception in RawComCallback";
    }
    if (handle.owned) {
        if (handle.disp != nullptr) {
            handle.disp->Release();
        }
    } else if (!res.ok && pid != 0u && IsDisconnectHresult(res.hresult)) {
        EvictCachedByPid(pid);
    }
    return res;
}

ComCallResult Win32ComSessionBackend::InvokeBifrostRaw(
    std::uint32_t pid,
    std::uint64_t hwnd,
    const RawComCallback& callback
) {
    if (!callback) {
        ComCallResult err;
        err.ok = false;
        err.error = "Null RawComCallback";
        return err;
    }
    return RunCom([this, pid, hwnd, &callback]() {
        return InvokeBifrostRawOnSta(pid, hwnd, callback);
    });
}

void Win32ComSessionBackend::InvalidatePid(std::uint32_t pid) {
    try {
        if (executor_ != nullptr && executor_->IsRunning()) {
            executor_->Invoke([this, pid]() { InvalidatePidOnSta(pid); });
            return;
        }
    } catch (...) {
    }
    InvalidatePidOnSta(pid);
}

void Win32ComSessionBackend::ClearAll() {
    try {
        if (executor_ != nullptr && executor_->IsRunning()) {
            executor_->Invoke([this]() { ClearAllOnSta(); });
            return;
        }
    } catch (...) {
    }
    ClearAllOnSta();
}

class Win32PowerInputSender final : public IPowerInputSender {
public:
    bool SubmitCommand(
        std::uint64_t power_input_hwnd,
        std::string_view header_id,
        std::string* out_error
    ) const override;
};

bool Win32PowerInputSender::SubmitCommand(
    std::uint64_t power_input_hwnd,
    std::string_view header_id,
    std::string* out_error
) const {
    if (power_input_hwnd == 0u) {
        SetErr(out_error, "Invalid Power-Input HWND");
        return false;
    }
    HWND hwnd = reinterpret_cast<HWND>(static_cast<std::uintptr_t>(power_input_hwnd));
    if (IsWindow(hwnd) == FALSE) {
        SetErr(out_error, "Power-Input HWND is not a valid window");
        return false;
    }
    std::string text = "c:";
    text.append(header_id.data(), header_id.size());
    std::wstring wide;
    if (!Utf8ToWide(text, wide)) {
        SetErr(out_error, "Invalid UTF-8 in Power-Input command");
        return false;
    }
    DWORD_PTR result = 0u;
    const LRESULT set_ok = SendMessageTimeoutW(
        hwnd,
        WM_SETTEXT,
        0u,
        reinterpret_cast<LPARAM>(wide.c_str()),
        SMTO_ABORTIFHUNG,
        static_cast<UINT>(1000),
        &result
    );
    if (set_ok == 0) {
        SetErr(
            out_error,
            "SendMessageTimeoutW(WM_SETTEXT) failed (Win32 error " +
                std::to_string(GetLastError()) + ")"
        );
        return false;
    }
    if (PostMessageW(hwnd, WM_KEYDOWN, static_cast<WPARAM>(VK_RETURN), static_cast<LPARAM>(1)) == FALSE) {
        SetErr(
            out_error,
            "PostMessageW(WM_KEYDOWN) failed (Win32 error " +
                std::to_string(GetLastError()) + ")"
        );
        return false;
    }
    if (PostMessageW(
            hwnd,
            WM_KEYUP,
            static_cast<WPARAM>(VK_RETURN),
            static_cast<LPARAM>(static_cast<std::uintptr_t>(0xC0000001u))
        ) == FALSE) {
        SetErr(
            out_error,
            "PostMessageW(WM_KEYUP) failed (Win32 error " +
                std::to_string(GetLastError()) + ")"
        );
        return false;
    }
    return true;
}

void AddStrVal(yyjson_mut_doc* doc, yyjson_mut_val* obj, const char* key, std::string_view value) {
    const char* data = value.data() != nullptr ? value.data() : "";
    yyjson_mut_val* val = yyjson_mut_strncpy(doc, data, value.size());
    yyjson_mut_obj_add_val(doc, obj, key, val);
}

void AddBoolVal(yyjson_mut_doc* doc, yyjson_mut_val* obj, const char* key, bool value) {
    yyjson_mut_obj_add_bool(doc, obj, key, value);
}

void AddUintVal(yyjson_mut_doc* doc, yyjson_mut_val* obj, const char* key, std::uint64_t value) {
    yyjson_mut_obj_add_uint(doc, obj, key, value);
}

yyjson_mut_val* BuildStatusJson(yyjson_mut_doc* doc, const CatiaPlatform::PlatformStatus& status) {
    yyjson_mut_val* obj = yyjson_mut_obj(doc);
    AddStrVal(doc, obj, "mode", EngineModeToString(status.mode));
    AddBoolVal(doc, obj, "sta_running", status.sta_running);
    AddBoolVal(doc, obj, "bifrost_loaded", status.bifrost_loaded);
    AddUintVal(doc, obj, "cooldown_entries", static_cast<std::uint64_t>(status.cooldown_entries));
    AddStrVal(doc, obj, "bifrost_dll_path", status.bifrost_dll_path);
    return obj;
}

bool ValidateOptionalEmptyParams(yyjson_val* params, rpc::RpcError& out_err) {
    if (params == nullptr || yyjson_is_null(params)) {
        return true;
    }
    if (yyjson_is_obj(params) || yyjson_is_arr(params)) {
        return true;
    }
    out_err.code = rpc::kInvalidParams;
    out_err.message = "Invalid params: expected object, array, or null";
    return false;
}

bool ReadUint64Val(yyjson_val* val, std::uint64_t& out) noexcept {
    if (val == nullptr || yyjson_is_null(val)) {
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

bool ReadOptionalUint32(
    yyjson_val* obj,
    const char* key,
    std::uint32_t& out,
    std::string& error
) {
    yyjson_val* val = yyjson_obj_get(obj, key);
    if (val == nullptr || yyjson_is_null(val)) {
        return true;
    }
    std::uint64_t parsed = 0u;
    if (!ReadUint64Val(val, parsed) ||
        parsed > static_cast<std::uint64_t>(std::numeric_limits<std::uint32_t>::max())) {
        error = std::string("Invalid params: '") + key + "' must be a uint32";
        return false;
    }
    out = static_cast<std::uint32_t>(parsed);
    return true;
}

bool ReadOptionalUint64(
    yyjson_val* obj,
    const char* key,
    std::uint64_t& out,
    std::string& error
) {
    yyjson_val* val = yyjson_obj_get(obj, key);
    if (val == nullptr || yyjson_is_null(val)) {
        return true;
    }
    if (!ReadUint64Val(val, out)) {
        error = std::string("Invalid params: '") + key + "' must be a uint64";
        return false;
    }
    return true;
}

bool ReadOptionalString(
    yyjson_val* obj,
    const char* key,
    std::string& out,
    std::string& error
) {
    yyjson_val* val = yyjson_obj_get(obj, key);
    if (val == nullptr || yyjson_is_null(val)) {
        return true;
    }
    if (!yyjson_is_str(val)) {
        error = std::string("Invalid params: '") + key + "' must be a string";
        return false;
    }
    out.assign(yyjson_get_str(val), yyjson_get_len(val));
    return true;
}

bool ReadOptionalBool(
    yyjson_val* obj,
    const char* key,
    bool& out,
    std::string& error
) {
    yyjson_val* val = yyjson_obj_get(obj, key);
    if (val == nullptr || yyjson_is_null(val)) {
        return true;
    }
    if (yyjson_is_bool(val)) {
        out = yyjson_get_bool(val);
        return true;
    }
    if (yyjson_is_uint(val)) {
        out = yyjson_get_uint(val) != 0u;
        return true;
    }
    if (yyjson_is_sint(val)) {
        out = yyjson_get_sint(val) != 0;
        return true;
    }
    error = std::string("Invalid params: '") + key + "' must be a boolean";
    return false;
}

} // namespace

EngineMode ParseEngineMode(std::string_view raw, EngineMode fallback) noexcept {
    EngineMode parsed = fallback;
    if (TryParseEngineModeStrict(raw, parsed)) {
        return parsed;
    }
    return fallback;
}

const char* EngineModeToString(EngineMode mode) noexcept {
    switch (mode) {
    case EngineMode::Legacy:
        return "legacy";
    case EngineMode::ComStandard:
        return "com_standard";
    case EngineMode::ComBifrost:
        return "com_bifrost";
    default:
        return "legacy";
    }
}

std::string DeriveCatiaInstallRootFromExePath(std::string_view exe_path) {
    const std::string_view trimmed = TrimAsciiWs(exe_path);
    if (trimmed.empty()) {
        return {};
    }
    std::string normalized(trimmed);
    for (char& ch : normalized) {
        if (ch == '/') {
            ch = '\\';
        }
    }
    while (normalized.size() > 1u && normalized.back() == '\\') {
        normalized.pop_back();
    }
    const std::size_t last_sep = normalized.find_last_of('\\');
    if (last_sep == std::string::npos) {
        return {};
    }
    std::string parent = normalized.substr(0u, last_sep);
    if (parent.empty()) {
        return {};
    }
    constexpr std::string_view kCodeBinSuffix = "\\code\\bin";
    if (parent.size() >= kCodeBinSuffix.size()) {
        const std::string_view tail(parent.data() + (parent.size() - kCodeBinSuffix.size()), kCodeBinSuffix.size());
        if (EqualsIgnoreCaseAscii(tail, kCodeBinSuffix)) {
            return parent.substr(0u, parent.size() - kCodeBinSuffix.size());
        }
    }
    return parent;
}

StaComExecutor::~StaComExecutor() {
    Stop();
}

bool StaComExecutor::Start() {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (running_.load(std::memory_order_acquire)) {
            return true;
        }
    }
    Stop();

    std::unique_lock<std::mutex> lock(mutex_);
    if (running_.load(std::memory_order_acquire)) {
        return true;
    }
    stop_requested_ = false;
    initialized_ = false;
    running_.store(true, std::memory_order_release);
    try {
        thread_ = std::thread(&StaComExecutor::ThreadMain, this);
    } catch (...) {
        running_.store(false, std::memory_order_release);
        stop_requested_ = true;
        return false;
    }
    cv_.wait(lock, [this]() {
        return initialized_ || !running_.load(std::memory_order_acquire);
    });
    return running_.load(std::memory_order_acquire);
}

void StaComExecutor::Stop() {
    std::thread worker;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        running_.store(false, std::memory_order_release);
        stop_requested_ = true;
        worker = std::move(thread_);
    }
    cv_.notify_all();
    if (worker.joinable()) {
        if (worker.get_id() == std::this_thread::get_id()) {
            worker.detach();
        } else {
            worker.join();
        }
    }
    {
        std::lock_guard<std::mutex> lock(mutex_);
        std::queue<std::function<void()>> empty;
        tasks_.swap(empty);
        worker_id_ = std::thread::id{};
        thread_id_.store(0u, std::memory_order_release);
        initialized_ = false;
    }
}

bool StaComExecutor::IsRunning() const noexcept {
    return running_.load(std::memory_order_acquire);
}

std::uint32_t StaComExecutor::ThreadId() const noexcept {
    return thread_id_.load(std::memory_order_acquire);
}

bool StaComExecutor::PostTask(std::function<void()> fn) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (!running_.load(std::memory_order_acquire) || stop_requested_) {
        return false;
    }
    tasks_.push(std::move(fn));
    cv_.notify_one();
    return true;
}

bool StaComExecutor::IsCurrentThreadSta() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return worker_id_ != std::thread::id{} && worker_id_ == std::this_thread::get_id();
}

void StaComExecutor::ThreadMain() {
    const HRESULT init_hr = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    const bool com_initialized = SUCCEEDED(init_hr);
    {
        std::lock_guard<std::mutex> lock(mutex_);
        worker_id_ = std::this_thread::get_id();
        thread_id_.store(
            static_cast<std::uint32_t>(GetCurrentThreadId()),
            std::memory_order_release
        );
        initialized_ = true;
    }
    cv_.notify_all();

    for (;;) {
        std::function<void()> task;
        {
            std::unique_lock<std::mutex> lock(mutex_);
            cv_.wait(lock, [this]() { return stop_requested_ || !tasks_.empty(); });
            if (tasks_.empty()) {
                if (stop_requested_) {
                    break;
                }
                continue;
            }
            task = std::move(tasks_.front());
            tasks_.pop();
        }
        try {
            task();
        } catch (...) {
        }
    }

    {
        std::lock_guard<std::mutex> lock(mutex_);
        worker_id_ = std::thread::id{};
        thread_id_.store(0u, std::memory_order_release);
    }
    if (com_initialized) {
        CoUninitialize();
    }
}

CatiaPlatform::CatiaPlatform(
    std::unique_ptr<IProcessProvider> process_provider,
    std::unique_ptr<IComSessionBackend> com_backend,
    std::unique_ptr<IPowerInputSender> power_input_sender
)
    : process_provider_(
          process_provider ? std::move(process_provider) : std::make_unique<Win32ProcessProvider>()
      ),
      power_input_sender_(
          power_input_sender ? std::move(power_input_sender)
                             : std::make_unique<Win32PowerInputSender>()
      ) {
    if (com_backend) {
        com_backend_ = std::move(com_backend);
    } else {
        com_backend_ = std::make_unique<Win32ComSessionBackend>(&executor_);
    }
    executor_.Start();
}

CatiaPlatform::~CatiaPlatform() {
    com_backend_.reset();
    power_input_sender_.reset();
    process_provider_.reset();
    executor_.Stop();
}

bool CatiaPlatform::Configure(const CatiaConfig& cfg, std::string* out_error) {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        config_ = cfg;
        cooldown_.clear();
    }
    if (!executor_.IsRunning()) {
        if (!executor_.Start()) {
            SetErr(out_error, "Failed to start STA COM executor");
            return false;
        }
    }
    if (!com_backend_) {
        SetErr(out_error, "COM session backend is unavailable");
        return false;
    }
    std::string err;
    const bool ok = com_backend_->Configure(cfg, &err);
    if (!ok) {
        SetErr(out_error, err);
    }
    return ok;
}

CatiaConfig CatiaPlatform::GetConfig() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return config_;
}

bool CatiaPlatform::ResolveTargetInstance(
    std::uint32_t pid,
    std::uint64_t hwnd,
    std::vector<CatiaInstanceInfo>& all,
    CatiaInstanceInfo& target,
    std::string& error
) const {
    all.clear();
    if (process_provider_) {
        all = process_provider_->EnumerateCatiaInstances();
    }
    std::sort(all.begin(), all.end(), [](const CatiaInstanceInfo& a, const CatiaInstanceInfo& b) {
        if (a.creation_time != b.creation_time) {
            return a.creation_time < b.creation_time;
        }
        return a.pid < b.pid;
    });

    std::uint32_t resolved_pid = pid;
    if (resolved_pid == 0u && hwnd != 0u) {
        resolved_pid = process_provider_ ? process_provider_->ResolvePidFromHwnd(hwnd) : 0u;
        if (resolved_pid == 0u) {
            error = "Failed to resolve PID from HWND";
            return false;
        }
    }
    if (resolved_pid == 0u) {
        if (all.empty()) {
            error = "No running CATIA instance found";
            return false;
        }
        target = all.front();
        if (hwnd != 0u && target.main_hwnd == 0u) {
            target.main_hwnd = hwnd;
        }
        return true;
    }
    for (const CatiaInstanceInfo& inst : all) {
        if (inst.pid == resolved_pid) {
            target = inst;
            if (target.creation_time == 0u && process_provider_) {
                target.creation_time = process_provider_->GetProcessCreationTime(resolved_pid);
            }
            if (hwnd != 0u && target.main_hwnd == 0u) {
                target.main_hwnd = hwnd;
            }
            return true;
        }
    }
    target = CatiaInstanceInfo{};
    target.pid = resolved_pid;
    target.creation_time = process_provider_
        ? process_provider_->GetProcessCreationTime(resolved_pid)
        : 0u;
    target.main_hwnd = hwnd;
    target.channel = "Power-Input";
    return true;
}

CatiaPlatform::CooldownState CatiaPlatform::EvaluateCooldown(
    const CatiaInstanceInfo& target,
    std::uint64_t now_ms,
    CooldownEntry* out_entry
) {
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = cooldown_.find(target.pid);
    if (it == cooldown_.end()) {
        return CooldownState::None;
    }
    if (it->second.creation_time != target.creation_time) {
        cooldown_.erase(it);
        return CooldownState::Reused;
    }
    if (now_ms < it->second.fail_until_ms) {
        if (out_entry != nullptr) {
            *out_entry = it->second;
        }
        return CooldownState::Active;
    }
    cooldown_.erase(it);
    return CooldownState::None;
}

void CatiaPlatform::RecordCooldown(
    const CatiaInstanceInfo& target,
    const ComCallResult& result,
    const CatiaConfig& cfg
) {
    if (cfg.fail_cooldown_ms == 0u) {
        return;
    }
    const std::uint64_t now_ms = process_provider_ ? process_provider_->NowMs() : 0u;
    CooldownEntry entry;
    entry.creation_time = target.creation_time;
    entry.fail_until_ms = now_ms + static_cast<std::uint64_t>(cfg.fail_cooldown_ms);
    entry.hresult = result.hresult;
    entry.error = FormatComError(result.error, result.hresult);
    std::lock_guard<std::mutex> lock(mutex_);
    cooldown_[target.pid] = std::move(entry);
}

CatiaPlatform::CommandExecResult CatiaPlatform::ExecutePowerInputFallback(
    const CatiaInstanceInfo& target,
    std::string_view header_id,
    std::string com_error
) const {
    CommandExecResult res;
    res.header_id = std::string(header_id);
    res.pid = target.pid;
    res.channel = "Power-Input";
    if (target.power_input_hwnd == 0u) {
        res.ok = false;
        res.error = com_error.empty()
            ? ("Power-Input window not available for PID " + std::to_string(target.pid))
            : (com_error + "; Power-Input window not available for PID " +
               std::to_string(target.pid));
        return res;
    }
    std::string send_error;
    const bool sent = power_input_sender_ != nullptr &&
                      power_input_sender_->SubmitCommand(
                          target.power_input_hwnd,
                          header_id,
                          &send_error
                      );
    if (sent) {
        res.ok = true;
        res.error.clear();
        return res;
    }
    res.ok = false;
    res.error = send_error.empty() ? "Power-Input submission failed" : send_error;
    if (!com_error.empty()) {
        res.error += " (COM fallback reason: " + com_error + ")";
    }
    return res;
}

std::vector<CatiaInstanceInfo> CatiaPlatform::ListInstances() const {
    CatiaConfig cfg;
    std::unordered_map<std::uint32_t, CooldownEntry> cooldown_snapshot;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        cfg = config_;
        cooldown_snapshot = cooldown_;
    }
    std::vector<CatiaInstanceInfo> instances;
    if (process_provider_) {
        instances = process_provider_->EnumerateCatiaInstances();
    }
    std::sort(
        instances.begin(),
        instances.end(),
        [](const CatiaInstanceInfo& a, const CatiaInstanceInfo& b) {
            if (a.creation_time != b.creation_time) {
                return a.creation_time < b.creation_time;
            }
            return a.pid < b.pid;
        }
    );
    const bool bifrost_loaded = com_backend_ ? com_backend_->IsBifrostLoaded() : false;
    const std::uint64_t now_ms = process_provider_ ? process_provider_->NowMs() : 0u;
    const std::uint32_t primary_pid = instances.empty() ? 0u : instances.front().pid;
    auto is_in_active_cooldown = [&](const CatiaInstanceInfo& inst) -> bool {
        auto it = cooldown_snapshot.find(inst.pid);
        return it != cooldown_snapshot.end() &&
               it->second.creation_time == inst.creation_time &&
               now_ms < it->second.fail_until_ms;
    };
    for (CatiaInstanceInfo& inst : instances) {
        if (cfg.mode == EngineMode::Legacy) {
            inst.channel = "Power-Input";
        } else if (cfg.mode == EngineMode::ComStandard) {
            inst.channel = (inst.pid == primary_pid && !is_in_active_cooldown(inst))
                ? "ROT"
                : "Power-Input";
        } else {
            inst.channel = (bifrost_loaded && !is_in_active_cooldown(inst))
                ? "Bifrost"
                : "Power-Input";
        }
    }
    return instances;
}

CatiaPlatform::WorkbenchResult CatiaPlatform::GetWorkbenchId(
    std::uint32_t pid,
    std::uint64_t hwnd
) {
    CatiaConfig cfg;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        cfg = config_;
    }
    if (cfg.mode == EngineMode::Legacy) {
        WorkbenchResult res;
        res.ok = false;
        res.channel = "Power-Input";
        res.pid = pid;
        res.error = "COM disabled in legacy mode";
        return res;
    }
    if (!cfg.use_com_workbench) {
        WorkbenchResult res;
        res.ok = false;
        res.channel = "Power-Input";
        res.pid = pid;
        res.error = "COM workbench query disabled by config";
        return res;
    }
    std::vector<CatiaInstanceInfo> all;
    CatiaInstanceInfo target;
    std::string resolve_error;
    if (!ResolveTargetInstance(pid, hwnd, all, target, resolve_error)) {
        WorkbenchResult res;
        res.ok = false;
        res.channel = "Power-Input";
        res.pid = pid;
        res.error = resolve_error;
        return res;
    }
    const std::uint32_t primary_pid = all.empty() ? target.pid : all.front().pid;
    if (cfg.mode == EngineMode::ComStandard && target.pid != primary_pid) {
        WorkbenchResult res;
        res.ok = false;
        res.channel = "Power-Input";
        res.pid = target.pid;
        res.error = "Secondary CATIA instance has no ROT binding; using Power-Input fallback";
        return res;
    }

    const std::uint64_t now_ms = process_provider_ ? process_provider_->NowMs() : 0u;
    CooldownEntry entry;
    const CooldownState state = EvaluateCooldown(target, now_ms, &entry);
    if (state == CooldownState::Reused) {
        if (com_backend_) {
            com_backend_->InvalidatePid(target.pid);
        }
    } else if (state == CooldownState::Active) {
        WorkbenchResult res;
        res.ok = false;
        res.channel = "Power-Input";
        res.pid = target.pid;
        res.error = FormatCooldownError(target.pid, entry.error);
        return res;
    }

    ComCallResult call;
    if (cfg.mode == EngineMode::ComStandard) {
        if (com_backend_) {
            call = com_backend_->GetWorkbenchIdRot(target.pid);
        } else {
            call.error = "COM session backend is unavailable";
        }
    } else {
        const std::uint64_t target_hwnd = hwnd != 0u ? hwnd : target.main_hwnd;
        if (com_backend_) {
            call = com_backend_->GetWorkbenchIdBifrost(target.pid, target_hwnd);
        } else {
            call.error = "COM session backend is unavailable";
        }
    }
    if (call.ok) {
        WorkbenchResult res;
        res.ok = true;
        res.workbench_id = call.value;
        res.channel = (cfg.mode == EngineMode::ComStandard) ? "ROT" : "Bifrost";
        res.pid = target.pid;
        return res;
    }
    RecordCooldown(target, call, cfg);
    WorkbenchResult res;
    res.ok = false;
    res.channel = "Power-Input";
    res.pid = target.pid;
    res.error = FormatComError(call.error, call.hresult);
    return res;
}

CatiaPlatform::CommandExecResult CatiaPlatform::StartCommand(
    std::string_view header_id,
    std::uint32_t pid,
    std::uint64_t hwnd
) {
    CommandExecResult res;
    res.header_id = std::string(header_id);
    res.pid = pid;
    if (header_id.empty()) {
        res.ok = false;
        res.error = "header_id must not be empty";
        return res;
    }
    CatiaConfig cfg;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        cfg = config_;
    }
    std::vector<CatiaInstanceInfo> all;
    CatiaInstanceInfo target;
    std::string resolve_error;
    if (!ResolveTargetInstance(pid, hwnd, all, target, resolve_error)) {
        res.ok = false;
        res.channel = "Power-Input";
        res.error = resolve_error;
        return res;
    }
    res.pid = target.pid;
    if (cfg.mode == EngineMode::Legacy) {
        return ExecutePowerInputFallback(target, header_id, {});
    }
    if (cfg.mode == EngineMode::ComStandard) {
        const std::uint32_t primary_pid = all.empty() ? target.pid : all.front().pid;
        if (target.pid != primary_pid) {
            return ExecutePowerInputFallback(target, header_id, {});
        }
    }

    const std::uint64_t now_ms = process_provider_ ? process_provider_->NowMs() : 0u;
    CooldownEntry entry;
    const CooldownState state = EvaluateCooldown(target, now_ms, &entry);
    if (state == CooldownState::Reused) {
        if (com_backend_) {
            com_backend_->InvalidatePid(target.pid);
        }
    } else if (state == CooldownState::Active) {
        return ExecutePowerInputFallback(
            target,
            header_id,
            FormatCooldownError(target.pid, entry.error)
        );
    }

    ComCallResult call;
    if (cfg.mode == EngineMode::ComStandard) {
        if (com_backend_) {
            call = com_backend_->StartCommandRot(target.pid, header_id);
        } else {
            call.error = "COM session backend is unavailable";
        }
    } else {
        const std::uint64_t target_hwnd = hwnd != 0u ? hwnd : target.main_hwnd;
        if (com_backend_) {
            call = com_backend_->StartCommandBifrost(target.pid, target_hwnd, header_id);
        } else {
            call.error = "COM session backend is unavailable";
        }
    }
    if (call.ok) {
        res.ok = true;
        res.channel = (cfg.mode == EngineMode::ComStandard) ? "ROT" : "Bifrost";
        res.error.clear();
        return res;
    }
    RecordCooldown(target, call, cfg);
    return ExecutePowerInputFallback(target, header_id, FormatComError(call.error, call.hresult));
}

ComCallResult CatiaPlatform::InvokeWithBifrostApp(
    std::uint32_t pid,
    std::uint64_t hwnd,
    const RawComCallback& callback
) {
    if (!callback) {
        ComCallResult res;
        res.ok = false;
        res.error = "Null RawComCallback";
        return res;
    }
    CatiaConfig cfg;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        cfg = config_;
    }
    if (cfg.mode != EngineMode::ComBifrost) {
        ComCallResult res;
        res.ok = false;
        res.error = "Bifrost COM mode is not active";
        return res;
    }

    std::vector<CatiaInstanceInfo> all;
    CatiaInstanceInfo target;
    std::string resolve_error;
    const bool resolved = ResolveTargetInstance(pid, hwnd, all, target, resolve_error);
    if (!resolved) {
        if (pid == 0u && hwnd == 0u) {
            ComCallResult res;
            res.ok = false;
            res.error = resolve_error;
            return res;
        }
        target = CatiaInstanceInfo{};
        target.pid = pid;
        target.creation_time = (pid != 0u && process_provider_)
            ? process_provider_->GetProcessCreationTime(pid)
            : 0u;
        target.main_hwnd = hwnd;
    }

    if (target.pid != 0u) {
        const std::uint64_t now_ms = process_provider_ ? process_provider_->NowMs() : 0u;
        CooldownEntry entry;
        const CooldownState state = EvaluateCooldown(target, now_ms, &entry);
        if (state == CooldownState::Reused) {
            if (com_backend_) {
                com_backend_->InvalidatePid(target.pid);
            }
        } else if (state == CooldownState::Active) {
            ComCallResult res;
            res.ok = false;
            res.hresult = entry.hresult;
            res.error = FormatCooldownError(target.pid, entry.error);
            return res;
        }
    }

    const std::uint64_t target_hwnd = hwnd != 0u ? hwnd : target.main_hwnd;
    ComCallResult call;
    if (com_backend_) {
        call = com_backend_->InvokeBifrostRaw(target.pid, target_hwnd, callback);
    } else {
        call.ok = false;
        call.error = "COM session backend is unavailable";
    }
    if (!call.ok) {
        if (target.pid != 0u) {
            RecordCooldown(target, call, cfg);
        }
        call.error = FormatComError(call.error, call.hresult);
    }
    return call;
}

std::uint64_t CatiaPlatform::GetProcessCreationTime(std::uint32_t pid) const {
    if (pid == 0u || !process_provider_) {
        return 0u;
    }
    return process_provider_->GetProcessCreationTime(pid);
}

std::uint32_t CatiaPlatform::ResolvePidFromHwnd(std::uint64_t hwnd) const {
    if (hwnd == 0u || !process_provider_) {
        return 0u;
    }
    return process_provider_->ResolvePidFromHwnd(hwnd);
}

CatiaPlatform::PlatformStatus CatiaPlatform::GetStatus() const {
    PlatformStatus status;
    const std::uint64_t now_ms = process_provider_ ? process_provider_->NowMs() : 0u;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        status.mode = config_.mode;
        status.bifrost_dll_path = config_.bifrost_dll_path;
        std::size_t active = 0u;
        for (const auto& kv : cooldown_) {
            if (now_ms < kv.second.fail_until_ms) {
                ++active;
            }
        }
        status.cooldown_entries = active;
    }
    status.sta_running = executor_.IsRunning();
    status.bifrost_loaded = com_backend_ ? com_backend_->IsBifrostLoaded() : false;
    return status;
}

void CatiaPlatform::InvalidatePid(std::uint32_t pid) {
    if (pid == 0u) {
        return;
    }
    {
        std::lock_guard<std::mutex> lock(mutex_);
        cooldown_.erase(pid);
    }
    if (com_backend_) {
        com_backend_->InvalidatePid(pid);
    }
}

void RegisterCatiaRpcMethods(rpc::JsonRpcDispatcher& dispatcher, CatiaPlatform& platform) {
    dispatcher.RegisterMethod(
        "catia.configure",
        [&platform](yyjson_val* params, yyjson_mut_doc* out_doc) -> rpc::MethodResponse {
            rpc::MethodResponse resp;
            if (params != nullptr && !yyjson_is_null(params) && !yyjson_is_obj(params)) {
                resp.error = rpc::RpcError{rpc::kInvalidParams, "Invalid params: expected JSON object"};
                return resp;
            }
            CatiaConfig cfg = platform.GetConfig();
            if (params != nullptr && yyjson_is_obj(params)) {
                if (yyjson_val* mode_val = yyjson_obj_get(params, "mode");
                    mode_val != nullptr && !yyjson_is_null(mode_val)) {
                    if (!yyjson_is_str(mode_val)) {
                        resp.error = rpc::RpcError{
                            rpc::kInvalidParams,
                            "Invalid params: 'mode' must be a string"
                        };
                        return resp;
                    }
                    const std::string_view mode_sv(yyjson_get_str(mode_val), yyjson_get_len(mode_val));
                    EngineMode parsed = EngineMode::Legacy;
                    if (!TryParseEngineModeStrict(mode_sv, parsed)) {
                        resp.error = rpc::RpcError{
                            rpc::kInvalidParams,
                            "Invalid params: unknown 'mode'"
                        };
                        return resp;
                    }
                    cfg.mode = parsed;
                }
                std::string parse_error;
                if (!ReadOptionalString(params, "bifrost_dll_path", cfg.bifrost_dll_path, parse_error) ||
                    !ReadOptionalString(params, "bifrost_module", cfg.bifrost_module, parse_error) ||
                    !ReadOptionalString(params, "bifrost_symbol", cfg.bifrost_symbol, parse_error) ||
                    !ReadOptionalUint32(params, "timeout_ms", cfg.timeout_ms, parse_error) ||
                    !ReadOptionalUint32(
                        params,
                        "fail_cooldown_ms",
                        cfg.fail_cooldown_ms,
                        parse_error
                    ) ||
                    !ReadOptionalBool(
                        params,
                        "use_com_workbench",
                        cfg.use_com_workbench,
                        parse_error
                    )) {
                    resp.error = rpc::RpcError{rpc::kInvalidParams, parse_error};
                    return resp;
                }
            }
            std::string err;
            const bool ok = platform.Configure(cfg, &err);
            yyjson_mut_val* result = yyjson_mut_obj(out_doc);
            AddBoolVal(out_doc, result, "ok", ok);
            yyjson_mut_obj_add_val(
                out_doc,
                result,
                "status",
                BuildStatusJson(out_doc, platform.GetStatus())
            );
            if (!ok && !err.empty()) {
                AddStrVal(out_doc, result, "error", err);
            }
            resp.result = result;
            return resp;
        }
    );

    dispatcher.RegisterMethod(
        "catia.status",
        [&platform](yyjson_val* params, yyjson_mut_doc* out_doc) -> rpc::MethodResponse {
            rpc::MethodResponse resp;
            rpc::RpcError err;
            if (!ValidateOptionalEmptyParams(params, err)) {
                resp.error = std::move(err);
                return resp;
            }
            resp.result = BuildStatusJson(out_doc, platform.GetStatus());
            return resp;
        }
    );

    dispatcher.RegisterMethod(
        "catia.list_instances",
        [&platform](yyjson_val* params, yyjson_mut_doc* out_doc) -> rpc::MethodResponse {
            rpc::MethodResponse resp;
            rpc::RpcError err;
            if (!ValidateOptionalEmptyParams(params, err)) {
                resp.error = std::move(err);
                return resp;
            }
            const std::vector<CatiaInstanceInfo> instances = platform.ListInstances();
            yyjson_mut_val* arr = yyjson_mut_arr(out_doc);
            for (const CatiaInstanceInfo& inst : instances) {
                yyjson_mut_val* item = yyjson_mut_obj(out_doc);
                AddUintVal(out_doc, item, "pid", inst.pid);
                AddUintVal(out_doc, item, "creation_time", inst.creation_time);
                AddUintVal(out_doc, item, "main_hwnd", inst.main_hwnd);
                AddUintVal(out_doc, item, "power_input_hwnd", inst.power_input_hwnd);
                AddStrVal(out_doc, item, "window_title", inst.window_title);
                AddStrVal(out_doc, item, "exe_path", inst.exe_path);
                AddStrVal(out_doc, item, "install_root", inst.install_root);
                AddStrVal(out_doc, item, "channel", inst.channel);
                yyjson_mut_arr_add_val(arr, item);
            }
            yyjson_mut_val* result = yyjson_mut_obj(out_doc);
            yyjson_mut_obj_add_val(out_doc, result, "instances", arr);
            resp.result = result;
            return resp;
        }
    );

    dispatcher.RegisterMethod(
        "catia.get_workbench",
        [&platform](yyjson_val* params, yyjson_mut_doc* out_doc) -> rpc::MethodResponse {
            rpc::MethodResponse resp;
            if (params != nullptr && !yyjson_is_null(params) && !yyjson_is_obj(params)) {
                resp.error = rpc::RpcError{rpc::kInvalidParams, "Invalid params: expected JSON object"};
                return resp;
            }
            std::uint32_t pid = 0u;
            std::uint64_t hwnd = 0u;
            std::string parse_error;
            if (params != nullptr && yyjson_is_obj(params)) {
                if (!ReadOptionalUint32(params, "pid", pid, parse_error) ||
                    !ReadOptionalUint64(params, "hwnd", hwnd, parse_error)) {
                    resp.error = rpc::RpcError{rpc::kInvalidParams, parse_error};
                    return resp;
                }
            }
            const CatiaPlatform::WorkbenchResult wb = platform.GetWorkbenchId(pid, hwnd);
            yyjson_mut_val* result = yyjson_mut_obj(out_doc);
            AddBoolVal(out_doc, result, "ok", wb.ok);
            AddStrVal(out_doc, result, "workbench_id", wb.workbench_id);
            AddStrVal(out_doc, result, "channel", wb.channel);
            AddUintVal(out_doc, result, "pid", wb.pid);
            AddStrVal(out_doc, result, "error", wb.error);
            resp.result = result;
            return resp;
        }
    );

    dispatcher.RegisterMethod(
        "catia.start_command",
        [&platform](yyjson_val* params, yyjson_mut_doc* out_doc) -> rpc::MethodResponse {
            rpc::MethodResponse resp;
            if (params == nullptr || !yyjson_is_obj(params)) {
                resp.error = rpc::RpcError{rpc::kInvalidParams, "Invalid params: expected JSON object"};
                return resp;
            }
            yyjson_val* header_val = yyjson_obj_get(params, "header_id");
            if (header_val == nullptr || !yyjson_is_str(header_val) ||
                yyjson_get_len(header_val) == 0u) {
                resp.error = rpc::RpcError{
                    rpc::kInvalidParams,
                    "Invalid params: 'header_id' must be a non-empty string"
                };
                return resp;
            }
            const std::string_view header_sv(yyjson_get_str(header_val), yyjson_get_len(header_val));
            std::uint32_t pid = 0u;
            std::uint64_t hwnd = 0u;
            std::string parse_error;
            if (!ReadOptionalUint32(params, "pid", pid, parse_error) ||
                !ReadOptionalUint64(params, "hwnd", hwnd, parse_error)) {
                resp.error = rpc::RpcError{rpc::kInvalidParams, parse_error};
                return resp;
            }
            const CatiaPlatform::CommandExecResult cmd = platform.StartCommand(
                header_sv,
                pid,
                hwnd
            );
            yyjson_mut_val* result = yyjson_mut_obj(out_doc);
            AddBoolVal(out_doc, result, "ok", cmd.ok);
            AddStrVal(out_doc, result, "channel", cmd.channel);
            AddStrVal(out_doc, result, "header_id", cmd.header_id);
            AddUintVal(out_doc, result, "pid", cmd.pid);
            AddStrVal(out_doc, result, "error", cmd.error);
            resp.result = result;
            return resp;
        }
    );
}

} // namespace uclc::catia
