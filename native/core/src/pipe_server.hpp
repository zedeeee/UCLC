#pragma once

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <string_view>
#include <thread>
#include <unordered_set>
#include <vector>

#include <windows.h>

#include "json_rpc.hpp"

namespace uclc::ipc {

inline constexpr std::uint32_t kPipeBufferBytes = 64u * 1024u; // 64 KiB
inline constexpr std::uint32_t kDefaultClientTimeoutMs = 5000u;

// Validates and normalizes a pipe name into L"\\\\.\\pipe\\<name>".
// Rejects empty names, "..", "/", backslashes outside the optional "\\.\pipe\" prefix,
// and any character outside [A-Za-z0-9._-].
bool NormalizePipeName(std::string_view raw, std::wstring& out_full_pipe, std::string* err = nullptr);

using RequestHandler = std::function<rpc::DispatchResult(std::string_view)>;

class PipeServer {
public:
    PipeServer(std::string pipe_name, RequestHandler handler);
    ~PipeServer();

    PipeServer(const PipeServer&) = delete;
    PipeServer& operator=(const PipeServer&) = delete;

    // Creates the initial listening pipe instance synchronously before starting the accept thread.
    bool Start(std::string* err = nullptr);

    // Thread-safe stop trigger: sets stop state, wakes waiters, and cancels active I/O.
    void RequestStop() noexcept;

    // Blocks until stop is requested (or returns immediately if not running).
    void Wait() const;

    // Requests stop, joins accept and client threads, and closes kernel handles.
    void Stop();

    bool IsRunning() const noexcept { return running_.load(std::memory_order_acquire); }
    const std::wstring& FullPipeName() const noexcept { return full_pipe_name_; }

private:
    struct ClientWorker {
        std::atomic<bool> finished{false};
        std::thread thread;
    };

    HANDLE CreatePipeInstance(bool first_instance) const noexcept;
    void RegisterHandle(HANDLE handle);
    void UnregisterHandle(HANDLE handle);
    void ReapFinishedWorkers();
    void AcceptLoop(HANDLE initial_pipe);
    void HandleClient(HANDLE pipe, ClientWorker* worker);

    std::string raw_pipe_name_;
    std::wstring full_pipe_name_;
    RequestHandler handler_;

    mutable std::mutex state_mutex_;
    mutable std::condition_variable stop_cv_;
    HANDLE stop_event_ = nullptr;
    std::unordered_set<HANDLE> active_handles_;

    std::atomic<bool> running_{false};
    std::atomic<bool> stop_requested_{false};

    std::thread accept_thread_;
    std::mutex workers_mutex_;
    std::vector<std::unique_ptr<ClientWorker>> workers_;
};

// Client helper for tests and diagnostics: connects, sends a length-prefixed JSON request,
// and reads the length-prefixed JSON response within timeout_ms.
bool SendFramedRequest(
    std::string_view pipe_name,
    std::string_view req_json,
    std::string& resp_json,
    std::uint32_t timeout_ms = kDefaultClientTimeoutMs,
    std::string* err = nullptr
);

} // namespace uclc::ipc
