#pragma once

#include <atomic>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <functional>
#include <future>
#include <memory>
#include <mutex>
#include <queue>
#include <stdexcept>
#include <string>
#include <string_view>
#include <thread>
#include <type_traits>
#include <unordered_map>
#include <utility>
#include <vector>

namespace uclc::rpc {
class JsonRpcDispatcher;
}

namespace uclc::catia {

inline constexpr std::uint64_t kBifrostSpecSignature = 0x0054534F52464942ULL; // "BIFROST\0"
inline constexpr std::uint32_t kBifrostFlagNone = 0u;
inline constexpr std::uint32_t kBifrostFlagBorrowedPtr = 1u;
inline constexpr std::uint32_t kBifrostFlagAddRefedPtr = 2u;
inline constexpr std::uint32_t kBifrostFlagAllowLowIl = 4u;

struct BifrostTargetSpec {
    std::uint64_t signature = kBifrostSpecSignature;
    std::uint32_t struct_size = 32u;
    std::uint32_t flags = kBifrostFlagBorrowedPtr;
    const wchar_t* module_name = nullptr;
    const char* factory_symbol = nullptr;
};
static_assert(sizeof(BifrostTargetSpec) == 32, "BifrostTargetSpec x64 ABI size must be 32");
static_assert(offsetof(BifrostTargetSpec, struct_size) == 8);
static_assert(offsetof(BifrostTargetSpec, flags) == 12);
static_assert(offsetof(BifrostTargetSpec, module_name) == 16);
static_assert(offsetof(BifrostTargetSpec, factory_symbol) == 24);

enum class EngineMode {
    Legacy,
    ComStandard,
    ComBifrost
};

EngineMode ParseEngineMode(std::string_view raw, EngineMode fallback = EngineMode::Legacy) noexcept;
const char* EngineModeToString(EngineMode mode) noexcept;

// Derives the CATIA install root from a CNEXT.exe path:
//   ...\win_b64\code\bin\CNEXT.exe -> ...\win_b64
std::string DeriveCatiaInstallRootFromExePath(std::string_view exe_path);

struct CatiaConfig {
    EngineMode mode = EngineMode::Legacy;
    std::string bifrost_dll_path;
    std::string bifrost_module;
    std::string bifrost_symbol;
    std::uint32_t timeout_ms = 1500;
    std::uint32_t fail_cooldown_ms = 2000;
    bool use_com_workbench = true;
};

struct CatiaInstanceInfo {
    std::uint32_t pid = 0;
    std::uint64_t creation_time = 0;
    std::uint64_t main_hwnd = 0;
    std::uint64_t power_input_hwnd = 0;
    std::string window_title;
    std::string exe_path;
    std::string install_root;
    std::string channel;
};

class StaComExecutor {
public:
    StaComExecutor() = default;
    ~StaComExecutor();

    StaComExecutor(const StaComExecutor&) = delete;
    StaComExecutor& operator=(const StaComExecutor&) = delete;
    StaComExecutor(StaComExecutor&&) = delete;
    StaComExecutor& operator=(StaComExecutor&&) = delete;

    bool Start();
    void Stop();
    bool IsRunning() const noexcept;
    std::uint32_t ThreadId() const noexcept;

    template <typename Fn>
    auto Invoke(Fn&& fn) -> decltype(fn()) {
        using Result = decltype(fn());
        if (IsCurrentThreadSta()) {
            return std::forward<Fn>(fn)();
        }
        auto task = std::make_shared<std::packaged_task<Result()>>(std::forward<Fn>(fn));
        std::future<Result> future = task->get_future();
        if (!PostTask([task]() { (*task)(); })) {
            throw std::runtime_error("StaComExecutor is not running");
        }
        return future.get();
    }

private:
    void ThreadMain();
    bool PostTask(std::function<void()> fn);
    bool IsCurrentThreadSta() const;

    mutable std::mutex mutex_;
    std::condition_variable cv_;
    std::queue<std::function<void()>> tasks_;
    std::thread thread_;
    std::thread::id worker_id_{};
    std::atomic<std::uint32_t> thread_id_{0u};
    std::atomic<bool> running_{false};
    bool stop_requested_ = false;
    bool initialized_ = false;
};

class IProcessProvider {
public:
    virtual ~IProcessProvider() = default;
    virtual std::vector<CatiaInstanceInfo> EnumerateCatiaInstances() const = 0;
    virtual std::uint64_t GetProcessCreationTime(std::uint32_t pid) const = 0;
    virtual std::uint32_t ResolvePidFromHwnd(std::uint64_t hwnd) const = 0;
    virtual std::uint64_t NowMs() const = 0;
};

struct ComCallResult {
    bool ok = false;
    std::string value;
    std::uint32_t hresult = 0;
    std::string error;
};

using RawComCallback = std::function<ComCallResult(void* app_idispatch)>;

class IComSessionBackend {
public:
    virtual ~IComSessionBackend() = default;
    virtual bool Configure(const CatiaConfig& cfg, std::string* out_error) = 0;
    virtual bool IsBifrostLoaded() const = 0;
    virtual ComCallResult GetWorkbenchIdRot(std::uint32_t pid) = 0;
    virtual ComCallResult StartCommandRot(std::uint32_t pid, std::string_view header_id) = 0;
    virtual ComCallResult GetWorkbenchIdBifrost(std::uint32_t pid, std::uint64_t hwnd) = 0;
    virtual ComCallResult StartCommandBifrost(std::uint32_t pid, std::uint64_t hwnd, std::string_view header_id) = 0;
    virtual ComCallResult InvokeBifrostRaw(
        std::uint32_t pid,
        std::uint64_t hwnd,
        const RawComCallback& callback
    ) {
        (void)pid;
        (void)hwnd;
        (void)callback;
        ComCallResult r;
        r.ok = false;
        r.error = "InvokeBifrostRaw not supported by this backend";
        return r;
    }
    virtual void InvalidatePid(std::uint32_t pid) = 0;
    virtual void ClearAll() = 0;
};

class IPowerInputSender {
public:
    virtual ~IPowerInputSender() = default;
    virtual bool SubmitCommand(std::uint64_t power_input_hwnd, std::string_view header_id, std::string* out_error) const = 0;
};

class CatiaPlatform {
public:
    explicit CatiaPlatform(
        std::unique_ptr<IProcessProvider> process_provider = nullptr,
        std::unique_ptr<IComSessionBackend> com_backend = nullptr,
        std::unique_ptr<IPowerInputSender> power_input_sender = nullptr
    );
    ~CatiaPlatform();

    CatiaPlatform(const CatiaPlatform&) = delete;
    CatiaPlatform& operator=(const CatiaPlatform&) = delete;

    bool Configure(const CatiaConfig& cfg, std::string* out_error = nullptr);
    CatiaConfig GetConfig() const;
    std::vector<CatiaInstanceInfo> ListInstances() const;

    struct CommandExecResult {
        bool ok = false;
        std::string channel;
        std::string header_id;
        std::uint32_t pid = 0;
        std::string error;
    };

    struct WorkbenchResult {
        bool ok = false;
        std::string workbench_id;
        std::string channel;
        std::uint32_t pid = 0;
        std::string error;
    };

    WorkbenchResult GetWorkbenchId(std::uint32_t pid = 0, std::uint64_t hwnd = 0);
    CommandExecResult StartCommand(std::string_view header_id, std::uint32_t pid = 0, std::uint64_t hwnd = 0);
    ComCallResult InvokeWithBifrostApp(
        std::uint32_t pid,
        std::uint64_t hwnd,
        const RawComCallback& callback
    );
    std::uint64_t GetProcessCreationTime(std::uint32_t pid) const;
    std::uint32_t ResolvePidFromHwnd(std::uint64_t hwnd) const;

    struct PlatformStatus {
        EngineMode mode = EngineMode::Legacy;
        bool sta_running = false;
        bool bifrost_loaded = false;
        std::size_t cooldown_entries = 0;
        std::string bifrost_dll_path;
    };

    PlatformStatus GetStatus() const;
    void InvalidatePid(std::uint32_t pid);

private:
    struct CooldownEntry {
        std::uint64_t creation_time = 0;
        std::uint64_t fail_until_ms = 0;
        std::uint32_t hresult = 0;
        std::string error;
    };

    enum class CooldownState {
        None,
        Active,
        Reused
    };

    bool ResolveTargetInstance(
        std::uint32_t pid,
        std::uint64_t hwnd,
        std::vector<CatiaInstanceInfo>& all,
        CatiaInstanceInfo& target,
        std::string& error
    ) const;
    CooldownState EvaluateCooldown(
        const CatiaInstanceInfo& target,
        std::uint64_t now_ms,
        CooldownEntry* out_entry
    );
    void RecordCooldown(
        const CatiaInstanceInfo& target,
        const ComCallResult& result,
        const CatiaConfig& cfg
    );
    CommandExecResult ExecutePowerInputFallback(
        const CatiaInstanceInfo& target,
        std::string_view header_id,
        std::string com_error
    ) const;

    mutable std::mutex mutex_;
    CatiaConfig config_;
    StaComExecutor executor_;
    std::unique_ptr<IProcessProvider> process_provider_;
    std::unique_ptr<IComSessionBackend> com_backend_;
    std::unique_ptr<IPowerInputSender> power_input_sender_;
    std::unordered_map<std::uint32_t, CooldownEntry> cooldown_;
};

void RegisterCatiaRpcMethods(rpc::JsonRpcDispatcher& dispatcher, CatiaPlatform& platform);

} // namespace uclc::catia
