#include "parent_watchdog.hpp"

#include <utility>

namespace uclc::sys {

ParentWatchdog::~ParentWatchdog() {
    Stop();
}

bool ParentWatchdog::Start(std::uint32_t parent_pid, std::function<void()> on_parent_exit) {
    if (parent_pid == 0u || !on_parent_exit) {
        return false;
    }
    if (running_.load(std::memory_order_acquire)) {
        return false;
    }

    stop_event_ = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (stop_event_ == nullptr) {
        return false;
    }

    stop_requested_.store(false, std::memory_order_release);
    on_parent_exit_ = std::move(on_parent_exit);
    running_.store(true, std::memory_order_release);
    thread_ = std::thread(&ParentWatchdog::WatchLoop, this, parent_pid);
    return true;
}

void ParentWatchdog::Stop() {
    stop_requested_.store(true, std::memory_order_release);

    if (stop_event_ != nullptr) {
        SetEvent(stop_event_);
    }

    if (thread_.joinable() && thread_.get_id() != std::this_thread::get_id()) {
        thread_.join();
    }

    if (stop_event_ != nullptr) {
        CloseHandle(stop_event_);
        stop_event_ = nullptr;
    }

    running_.store(false, std::memory_order_release);
}

void ParentWatchdog::WatchLoop(std::uint32_t parent_pid) {
    HANDLE parent_handle = OpenProcess(SYNCHRONIZE, FALSE, static_cast<DWORD>(parent_pid));
    if (parent_handle == nullptr) {
        if (!stop_requested_.load(std::memory_order_acquire) && on_parent_exit_) {
            on_parent_exit_();
        }
        return;
    }

    HANDLE waits[2] = {stop_event_, parent_handle};
    const DWORD wr = WaitForMultipleObjects(2, waits, FALSE, INFINITE);
    CloseHandle(parent_handle);

    if (wr == WAIT_OBJECT_0 + 1 && !stop_requested_.load(std::memory_order_acquire) && on_parent_exit_) {
        on_parent_exit_();
    }
}

} // namespace uclc::sys
