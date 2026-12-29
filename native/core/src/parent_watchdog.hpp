#pragma once

#include <atomic>
#include <cstdint>
#include <functional>
#include <thread>

#include <windows.h>

namespace uclc::sys {

class ParentWatchdog {
public:
    ParentWatchdog() = default;
    ~ParentWatchdog();

    ParentWatchdog(const ParentWatchdog&) = delete;
    ParentWatchdog& operator=(const ParentWatchdog&) = delete;

    // Watches parent_pid using OpenProcess(SYNCHRONIZE) + WaitForMultipleObjects.
    // Invokes on_parent_exit() cleanly if parent exits or cannot be opened.
    bool Start(std::uint32_t parent_pid, std::function<void()> on_parent_exit);

    // Signals stop_event_ and joins the watchdog thread cleanly.
    void Stop();

    bool IsRunning() const noexcept { return running_.load(std::memory_order_acquire); }

private:
    void WatchLoop(std::uint32_t parent_pid);

    HANDLE stop_event_ = nullptr;
    std::function<void()> on_parent_exit_;
    std::atomic<bool> stop_requested_{false};
    std::atomic<bool> running_{false};
    std::thread thread_;
};

} // namespace uclc::sys
