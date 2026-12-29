#include "pipe_server.hpp"

#include <algorithm>
#include <array>
#include <chrono>
#include <cstring>
#include <utility>

#include "framing.hpp"

namespace uclc::ipc {

namespace {

constexpr std::size_t kMaxShortPipeNameLen = 200u;
constexpr std::uint32_t kShutdownWriteTimeoutMs = 5000u;
constexpr std::uint32_t kShutdownDrainTimeoutMs = 500u;

class ScopedHandle {
public:
    explicit ScopedHandle(HANDLE handle = nullptr) noexcept
        : handle_(handle) {}

    ~ScopedHandle() {
        Reset();
    }

    ScopedHandle(const ScopedHandle&) = delete;
    ScopedHandle& operator=(const ScopedHandle&) = delete;

    bool Valid() const noexcept {
        return handle_ != nullptr && handle_ != INVALID_HANDLE_VALUE;
    }

    HANDLE Get() const noexcept { return handle_; }

    void Reset(HANDLE next = nullptr) noexcept {
        if (Valid()) {
            CloseHandle(handle_);
        }
        handle_ = next;
    }

private:
    HANDLE handle_ = nullptr;
};

bool HasPipePrefixCaseInsensitive(std::string_view s) noexcept {
    constexpr std::string_view kPrefix = R"(\\.\pipe\)";
    if (s.size() < kPrefix.size()) {
        return false;
    }
    for (std::size_t i = 0; i < kPrefix.size(); ++i) {
        char a = s[i];
        const char b = kPrefix[i];
        if (a >= 'A' && a <= 'Z') {
            a = static_cast<char>(a - 'A' + 'a');
        }
        if (a != b) {
            return false;
        }
    }
    return true;
}

bool IsAllowedPipeChar(char c) noexcept {
    return (c >= 'A' && c <= 'Z') ||
           (c >= 'a' && c <= 'z') ||
           (c >= '0' && c <= '9') ||
           c == '.' || c == '_' || c == '-';
}

std::string FormatWin32Error(const char* action, DWORD code) {
    return std::string(action) + " failed (Win32 error " + std::to_string(code) + ")";
}

DWORD RemainingTimeoutMs(std::chrono::steady_clock::time_point deadline) noexcept {
    const auto now = std::chrono::steady_clock::now();
    if (now >= deadline) {
        return 0u;
    }
    const auto rem = std::chrono::duration_cast<std::chrono::milliseconds>(deadline - now).count();
    if (rem <= 0) {
        return 1u;
    }
    if (rem > static_cast<long long>(INFINITE - 1u)) {
        return INFINITE - 1u;
    }
    return static_cast<DWORD>(rem);
}

bool ReadExactServerOverlapped(
    HANDLE pipe,
    HANDLE io_event,
    HANDLE stop_event,
    std::uint8_t* dst,
    std::size_t len
) noexcept {
    std::size_t total = 0;

    while (total < len) {
        ResetEvent(io_event);
        OVERLAPPED ov{};
        ov.hEvent = io_event;

        const DWORD chunk = static_cast<DWORD>(std::min<std::size_t>(len - total, kPipeBufferBytes));
        DWORD bytes_read = 0;
        const BOOL ok = ReadFile(pipe, dst + total, chunk, nullptr, &ov);

        if (ok) {
            if (!GetOverlappedResult(pipe, &ov, &bytes_read, FALSE)) {
                return false;
            }
        } else {
            const DWORD gle = GetLastError();
            if (gle == ERROR_IO_PENDING) {
                HANDLE waits[2] = {stop_event, io_event};
                const DWORD wr = WaitForMultipleObjects(2, waits, FALSE, INFINITE);
                if (wr != WAIT_OBJECT_0 + 1) {
                    CancelIoEx(pipe, &ov);
                    DWORD dummy = 0;
                    GetOverlappedResult(pipe, &ov, &dummy, TRUE);
                    return false;
                }
                if (!GetOverlappedResult(pipe, &ov, &bytes_read, TRUE)) {
                    return false;
                }
            } else {
                return false;
            }
        }

        if (bytes_read == 0u) {
            return false;
        }
        total += bytes_read;
    }
    return true;
}

bool WriteAllServerOverlapped(
    HANDLE pipe,
    HANDLE io_event,
    HANDLE stop_event,
    const std::uint8_t* src,
    std::size_t len,
    bool ignore_stop
) noexcept {
    std::size_t total = 0;

    while (total < len) {
        ResetEvent(io_event);
        OVERLAPPED ov{};
        ov.hEvent = io_event;

        const DWORD chunk = static_cast<DWORD>(std::min<std::size_t>(len - total, kPipeBufferBytes));
        DWORD bytes_written = 0;
        const BOOL ok = WriteFile(pipe, src + total, chunk, nullptr, &ov);

        if (ok) {
            if (!GetOverlappedResult(pipe, &ov, &bytes_written, FALSE)) {
                return false;
            }
        } else {
            const DWORD gle = GetLastError();
            if (gle == ERROR_IO_PENDING) {
                DWORD wr = WAIT_FAILED;
                if (ignore_stop) {
                    wr = WaitForSingleObject(io_event, kShutdownWriteTimeoutMs);
                    if (wr != WAIT_OBJECT_0) {
                        CancelIoEx(pipe, &ov);
                        DWORD dummy = 0;
                        GetOverlappedResult(pipe, &ov, &dummy, TRUE);
                        return false;
                    }
                } else {
                    HANDLE waits[2] = {stop_event, io_event};
                    wr = WaitForMultipleObjects(2, waits, FALSE, INFINITE);
                    if (wr != WAIT_OBJECT_0 + 1) {
                        CancelIoEx(pipe, &ov);
                        DWORD dummy = 0;
                        GetOverlappedResult(pipe, &ov, &dummy, TRUE);
                        return false;
                    }
                }
                if (!GetOverlappedResult(pipe, &ov, &bytes_written, TRUE)) {
                    return false;
                }
            } else {
                return false;
            }
        }

        if (bytes_written == 0u) {
            return false;
        }
        total += bytes_written;
    }
    return true;
}

void WaitClientShutdownDrain(
    HANDLE pipe,
    HANDLE io_event,
    HANDLE stop_event,
    DWORD timeout_ms
) noexcept {
    ResetEvent(io_event);
    OVERLAPPED ov{};
    ov.hEvent = io_event;

    std::uint8_t drain_probe = 0;
    const BOOL ok = ReadFile(pipe, &drain_probe, 1u, nullptr, &ov);
    if (ok) {
        DWORD bytes_read = 0;
        GetOverlappedResult(pipe, &ov, &bytes_read, FALSE);
        return;
    }

    const DWORD gle = GetLastError();
    if (gle != ERROR_IO_PENDING) {
        // Expected ERROR_BROKEN_PIPE when client has already read response and closed handle.
        return;
    }

    HANDLE waits[2] = {stop_event, io_event};
    const DWORD wr = WaitForMultipleObjects(2, waits, FALSE, timeout_ms);
    if (wr == WAIT_OBJECT_0 + 1) {
        DWORD bytes_read = 0;
        GetOverlappedResult(pipe, &ov, &bytes_read, TRUE);
        return;
    }

    CancelIoEx(pipe, &ov);
    DWORD dummy = 0;
    GetOverlappedResult(pipe, &ov, &dummy, TRUE);
}

bool WriteAllClientOverlapped(
    HANDLE pipe,
    HANDLE io_event,
    const std::uint8_t* src,
    std::size_t len,
    std::chrono::steady_clock::time_point deadline,
    std::string* err
) {
    std::size_t total = 0;

    while (total < len) {
        const DWORD rem = RemainingTimeoutMs(deadline);
        if (rem == 0u) {
            if (err != nullptr) {
                *err = "Timed out waiting to write to named pipe";
            }
            return false;
        }

        ResetEvent(io_event);
        OVERLAPPED ov{};
        ov.hEvent = io_event;

        const DWORD chunk = static_cast<DWORD>(std::min<std::size_t>(len - total, kPipeBufferBytes));
        DWORD bytes_written = 0;
        const BOOL ok = WriteFile(pipe, src + total, chunk, nullptr, &ov);

        if (ok) {
            if (!GetOverlappedResult(pipe, &ov, &bytes_written, FALSE)) {
                if (err != nullptr) {
                    *err = FormatWin32Error("GetOverlappedResult(write)", GetLastError());
                }
                return false;
            }
        } else {
            const DWORD gle = GetLastError();
            if (gle == ERROR_IO_PENDING) {
                const DWORD wr = WaitForSingleObject(io_event, rem);
                if (wr != WAIT_OBJECT_0) {
                    const DWORD wait_err = (wr == WAIT_FAILED) ? GetLastError() : 0u;
                    CancelIoEx(pipe, &ov);
                    DWORD dummy = 0;
                    GetOverlappedResult(pipe, &ov, &dummy, TRUE);
                    if (err != nullptr) {
                        *err = (wr == WAIT_TIMEOUT)
                            ? "Timed out waiting for named pipe write completion"
                            : FormatWin32Error("WaitForSingleObject(write)", wait_err);
                    }
                    return false;
                }
                if (!GetOverlappedResult(pipe, &ov, &bytes_written, TRUE)) {
                    if (err != nullptr) {
                        *err = FormatWin32Error("GetOverlappedResult(write)", GetLastError());
                    }
                    return false;
                }
            } else {
                if (err != nullptr) {
                    *err = FormatWin32Error("WriteFile", gle);
                }
                return false;
            }
        }

        if (bytes_written == 0u) {
            if (err != nullptr) {
                *err = "Named pipe write returned zero bytes";
            }
            return false;
        }
        total += bytes_written;
    }
    return true;
}

bool ReadExactClientOverlapped(
    HANDLE pipe,
    HANDLE io_event,
    std::uint8_t* dst,
    std::size_t len,
    std::chrono::steady_clock::time_point deadline,
    std::string* err
) {
    std::size_t total = 0;

    while (total < len) {
        const DWORD rem = RemainingTimeoutMs(deadline);
        if (rem == 0u) {
            if (err != nullptr) {
                *err = "Timed out waiting to read from named pipe";
            }
            return false;
        }

        ResetEvent(io_event);
        OVERLAPPED ov{};
        ov.hEvent = io_event;

        const DWORD chunk = static_cast<DWORD>(std::min<std::size_t>(len - total, kPipeBufferBytes));
        DWORD bytes_read = 0;
        const BOOL ok = ReadFile(pipe, dst + total, chunk, nullptr, &ov);

        if (ok) {
            if (!GetOverlappedResult(pipe, &ov, &bytes_read, FALSE)) {
                if (err != nullptr) {
                    *err = FormatWin32Error("GetOverlappedResult(read)", GetLastError());
                }
                return false;
            }
        } else {
            const DWORD gle = GetLastError();
            if (gle == ERROR_IO_PENDING) {
                const DWORD wr = WaitForSingleObject(io_event, rem);
                if (wr != WAIT_OBJECT_0) {
                    const DWORD wait_err = (wr == WAIT_FAILED) ? GetLastError() : 0u;
                    CancelIoEx(pipe, &ov);
                    DWORD dummy = 0;
                    GetOverlappedResult(pipe, &ov, &dummy, TRUE);
                    if (err != nullptr) {
                        *err = (wr == WAIT_TIMEOUT)
                            ? "Timed out waiting for named pipe read completion"
                            : FormatWin32Error("WaitForSingleObject(read)", wait_err);
                    }
                    return false;
                }
                if (!GetOverlappedResult(pipe, &ov, &bytes_read, TRUE)) {
                    if (err != nullptr) {
                        *err = FormatWin32Error("GetOverlappedResult(read)", GetLastError());
                    }
                    return false;
                }
            } else {
                if (err != nullptr) {
                    *err = FormatWin32Error("ReadFile", gle);
                }
                return false;
            }
        }

        if (bytes_read == 0u) {
            if (err != nullptr) {
                *err = "Named pipe closed before full response was received";
            }
            return false;
        }
        total += bytes_read;
    }
    return true;
}

} // namespace

bool NormalizePipeName(std::string_view raw, std::wstring& out_full_pipe, std::string* err) {
    out_full_pipe.clear();

    if (raw.empty()) {
        if (err != nullptr) {
            *err = "Pipe name must not be empty";
        }
        return false;
    }

    if (raw.find("..") != std::string_view::npos) {
        if (err != nullptr) {
            *err = "Pipe name must not contain '..'";
        }
        return false;
    }

    if (raw.find('/') != std::string_view::npos) {
        if (err != nullptr) {
            *err = "Pipe name must not contain '/'";
        }
        return false;
    }

    std::string_view name = raw;
    if (HasPipePrefixCaseInsensitive(name)) {
        name.remove_prefix(9u);
    }

    if (name.empty()) {
        if (err != nullptr) {
            *err = "Pipe name after prefix must not be empty";
        }
        return false;
    }

    if (name == ".") {
        if (err != nullptr) {
            *err = "Pipe name must not be '.'";
        }
        return false;
    }

    if (name.size() > kMaxShortPipeNameLen) {
        if (err != nullptr) {
            *err = "Pipe name exceeds maximum length of " + std::to_string(kMaxShortPipeNameLen) + " characters";
        }
        return false;
    }

    for (const char c : name) {
        if (!IsAllowedPipeChar(c)) {
            if (err != nullptr) {
                *err = "Pipe name contains invalid characters (allowed: [A-Za-z0-9._-])";
            }
            return false;
        }
    }

    out_full_pipe = LR"(\\.\pipe\)";
    out_full_pipe.reserve(out_full_pipe.size() + name.size());
    for (const char c : name) {
        out_full_pipe.push_back(static_cast<wchar_t>(static_cast<unsigned char>(c)));
    }
    return true;
}

PipeServer::PipeServer(std::string pipe_name, RequestHandler handler)
    : raw_pipe_name_(std::move(pipe_name))
    , handler_(std::move(handler)) {}

PipeServer::~PipeServer() {
    Stop();
}

HANDLE PipeServer::CreatePipeInstance(bool first_instance) const noexcept {
    DWORD open_mode = PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED;
    if (first_instance) {
        open_mode |= FILE_FLAG_FIRST_PIPE_INSTANCE;
    }
    return CreateNamedPipeW(
        full_pipe_name_.c_str(),
        open_mode,
        PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
        PIPE_UNLIMITED_INSTANCES,
        kPipeBufferBytes,
        kPipeBufferBytes,
        0,
        nullptr
    );
}

void PipeServer::RegisterHandle(HANDLE handle) {
    if (handle == nullptr || handle == INVALID_HANDLE_VALUE) {
        return;
    }
    std::lock_guard<std::mutex> lock(state_mutex_);
    active_handles_.insert(handle);
}

void PipeServer::UnregisterHandle(HANDLE handle) {
    if (handle == nullptr || handle == INVALID_HANDLE_VALUE) {
        return;
    }
    std::lock_guard<std::mutex> lock(state_mutex_);
    active_handles_.erase(handle);
}

void PipeServer::ReapFinishedWorkers() {
    std::vector<std::unique_ptr<ClientWorker>> completed;
    {
        std::lock_guard<std::mutex> lock(workers_mutex_);
        auto it = workers_.begin();
        while (it != workers_.end()) {
            if ((*it)->finished.load(std::memory_order_acquire)) {
                completed.push_back(std::move(*it));
                it = workers_.erase(it);
            } else {
                ++it;
            }
        }
    }
    for (auto& w : completed) {
        if (w->thread.joinable()) {
            w->thread.join();
        }
    }
}

bool PipeServer::Start(std::string* err) {
    if (running_.load(std::memory_order_acquire)) {
        if (err != nullptr) {
            *err = "PipeServer is already running";
        }
        return false;
    }

    if (!handler_) {
        if (err != nullptr) {
            *err = "PipeServer request handler must not be empty";
        }
        return false;
    }

    if (!NormalizePipeName(raw_pipe_name_, full_pipe_name_, err)) {
        return false;
    }

    HANDLE ev = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (ev == nullptr) {
        if (err != nullptr) {
            *err = FormatWin32Error("CreateEventW(stop)", GetLastError());
        }
        return false;
    }

    HANDLE initial_pipe = CreatePipeInstance(true);
    if (initial_pipe == INVALID_HANDLE_VALUE) {
        const DWORD gle = GetLastError();
        CloseHandle(ev);
        if (err != nullptr) {
            *err = FormatWin32Error("CreateNamedPipeW", gle);
        }
        return false;
    }

    {
        std::lock_guard<std::mutex> lock(state_mutex_);
        stop_event_ = ev;
        active_handles_.clear();
        active_handles_.insert(initial_pipe);
        stop_requested_.store(false, std::memory_order_release);
        running_.store(true, std::memory_order_release);
    }

    accept_thread_ = std::thread(&PipeServer::AcceptLoop, this, initial_pipe);
    return true;
}

void PipeServer::RequestStop() noexcept {
    std::lock_guard<std::mutex> lock(state_mutex_);
    stop_requested_.store(true, std::memory_order_release);
    if (stop_event_ != nullptr) {
        SetEvent(stop_event_);
    }
    for (HANDLE h : active_handles_) {
        CancelIoEx(h, nullptr);
    }
    stop_cv_.notify_all();
}

void PipeServer::Wait() const {
    std::unique_lock<std::mutex> lock(state_mutex_);
    stop_cv_.wait(lock, [this]() {
        return !running_.load(std::memory_order_acquire) ||
               stop_requested_.load(std::memory_order_acquire);
    });
}

void PipeServer::Stop() {
    RequestStop();

    if (accept_thread_.joinable()) {
        accept_thread_.join();
    }

    std::vector<std::unique_ptr<ClientWorker>> remaining;
    {
        std::lock_guard<std::mutex> lock(workers_mutex_);
        remaining = std::move(workers_);
        workers_.clear();
    }
    for (auto& w : remaining) {
        if (w->thread.joinable()) {
            w->thread.join();
        }
    }

    HANDLE ev_to_close = nullptr;
    {
        std::lock_guard<std::mutex> lock(state_mutex_);
        ev_to_close = stop_event_;
        stop_event_ = nullptr;
        active_handles_.clear();
        running_.store(false, std::memory_order_release);
        stop_cv_.notify_all();
    }
    if (ev_to_close != nullptr) {
        CloseHandle(ev_to_close);
    }
}

void PipeServer::AcceptLoop(HANDLE initial_pipe) {
    ScopedHandle connect_event(CreateEventW(nullptr, TRUE, FALSE, nullptr));
    HANDLE listen_pipe = initial_pipe;

    if (!connect_event.Valid()) {
        if (listen_pipe != INVALID_HANDLE_VALUE) {
            UnregisterHandle(listen_pipe);
            CloseHandle(listen_pipe);
        }
        RequestStop();
        return;
    }

    while (!stop_requested_.load(std::memory_order_acquire)) {
        if (listen_pipe == INVALID_HANDLE_VALUE) {
            listen_pipe = CreatePipeInstance(false);
            if (listen_pipe == INVALID_HANDLE_VALUE) {
                WaitForSingleObject(stop_event_, 20);
                continue;
            }
            RegisterHandle(listen_pipe);
            if (stop_requested_.load(std::memory_order_acquire)) {
                break;
            }
        }

        ResetEvent(connect_event.Get());
        OVERLAPPED ov{};
        ov.hEvent = connect_event.Get();

        bool connected = false;
        const BOOL ok = ConnectNamedPipe(listen_pipe, &ov);
        if (ok) {
            connected = true;
        } else {
            const DWORD gle = GetLastError();
            if (gle == ERROR_PIPE_CONNECTED) {
                connected = true;
            } else if (gle == ERROR_IO_PENDING) {
                HANDLE waits[2] = {stop_event_, connect_event.Get()};
                const DWORD wr = WaitForMultipleObjects(2, waits, FALSE, INFINITE);
                if (wr == WAIT_OBJECT_0) {
                    CancelIoEx(listen_pipe, &ov);
                    DWORD dummy = 0;
                    GetOverlappedResult(listen_pipe, &ov, &dummy, TRUE);
                    break;
                }
                if (wr == WAIT_OBJECT_0 + 1) {
                    DWORD dummy = 0;
                    if (GetOverlappedResult(listen_pipe, &ov, &dummy, TRUE)) {
                        connected = true;
                    } else {
                        const DWORD ov_err = GetLastError();
                        if (ov_err == ERROR_OPERATION_ABORTED || stop_requested_.load(std::memory_order_acquire)) {
                            break;
                        }
                    }
                } else {
                    CancelIoEx(listen_pipe, &ov);
                    DWORD dummy = 0;
                    GetOverlappedResult(listen_pipe, &ov, &dummy, TRUE);
                    break;
                }
            } else {
                if (gle == ERROR_OPERATION_ABORTED || stop_requested_.load(std::memory_order_acquire)) {
                    break;
                }
            }
        }

        if (!connected) {
            UnregisterHandle(listen_pipe);
            CloseHandle(listen_pipe);
            listen_pipe = INVALID_HANDLE_VALUE;
            continue;
        }

        HANDLE client_pipe = listen_pipe;
        listen_pipe = INVALID_HANDLE_VALUE;

        // Pre-create the next listening instance immediately so concurrent clients
        // always see an available pipe instance.
        if (!stop_requested_.load(std::memory_order_acquire)) {
            listen_pipe = CreatePipeInstance(false);
            if (listen_pipe != INVALID_HANDLE_VALUE) {
                RegisterHandle(listen_pipe);
            }
        }

        ReapFinishedWorkers();

        auto worker = std::make_unique<ClientWorker>();
        ClientWorker* worker_raw = worker.get();
        worker->thread = std::thread(&PipeServer::HandleClient, this, client_pipe, worker_raw);
        {
            std::lock_guard<std::mutex> lock(workers_mutex_);
            workers_.push_back(std::move(worker));
        }
    }

    if (listen_pipe != INVALID_HANDLE_VALUE) {
        UnregisterHandle(listen_pipe);
        CloseHandle(listen_pipe);
    }
}

void PipeServer::HandleClient(HANDLE pipe, ClientWorker* worker) {
    ScopedHandle io_event(CreateEventW(nullptr, TRUE, FALSE, nullptr));

    if (io_event.Valid()) {
        std::array<std::uint8_t, kFrameHeaderBytes> header{};
        std::string payload;
        std::vector<std::uint8_t> out_frame;

        while (!stop_requested_.load(std::memory_order_acquire)) {
            if (!ReadExactServerOverlapped(pipe, io_event.Get(), stop_event_, header.data(), header.size())) {
                break;
            }

            const std::uint32_t payload_len = DecodeLengthPrefix(header);
            if (!ValidateFrameLength(payload_len)) {
                break;
            }

            payload.resize(payload_len);
            if (!ReadExactServerOverlapped(
                    pipe,
                    io_event.Get(),
                    stop_event_,
                    reinterpret_cast<std::uint8_t*>(payload.data()),
                    payload.size())) {
                break;
            }

            const rpc::DispatchResult result = handler_(payload);

            if (result.response_json.has_value()) {
                if (!EncodeFrame(*result.response_json, out_frame)) {
                    if (result.request_shutdown) {
                        RequestStop();
                    }
                    break;
                }
                if (!WriteAllServerOverlapped(
                        pipe,
                        io_event.Get(),
                        stop_event_,
                        out_frame.data(),
                        out_frame.size(),
                        result.request_shutdown)) {
                    if (result.request_shutdown) {
                        RequestStop();
                    }
                    break;
                }
                if (result.request_shutdown) {
                    // Wait with a bounded timeout for the client to finish reading the
                    // shutdown response and close its pipe handle without hanging on a
                    // stalled client.
                    WaitClientShutdownDrain(pipe, io_event.Get(), stop_event_, kShutdownDrainTimeoutMs);
                }
            }

            if (result.request_shutdown) {
                RequestStop();
                break;
            }
        }
    }

    DisconnectNamedPipe(pipe);
    UnregisterHandle(pipe);
    CloseHandle(pipe);

    if (worker != nullptr) {
        worker->finished.store(true, std::memory_order_release);
    }
}

bool SendFramedRequest(
    std::string_view pipe_name,
    std::string_view req_json,
    std::string& resp_json,
    std::uint32_t timeout_ms,
    std::string* err
) {
    resp_json.clear();

    std::wstring full_pipe;
    if (!NormalizePipeName(pipe_name, full_pipe, err)) {
        return false;
    }

    std::vector<std::uint8_t> out_frame;
    if (!EncodeFrame(req_json, out_frame, err)) {
        return false;
    }

    const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeout_ms);

    ScopedHandle pipe;
    while (true) {
        HANDLE h = CreateFileW(
            full_pipe.c_str(),
            GENERIC_READ | GENERIC_WRITE,
            0,
            nullptr,
            OPEN_EXISTING,
            FILE_FLAG_OVERLAPPED,
            nullptr
        );
        if (h != INVALID_HANDLE_VALUE) {
            pipe.Reset(h);
            break;
        }

        const DWORD gle = GetLastError();
        const DWORD rem = RemainingTimeoutMs(deadline);
        if (rem == 0u) {
            if (err != nullptr) {
                *err = FormatWin32Error("CreateFileW(timeout)", gle);
            }
            return false;
        }

        if (gle == ERROR_PIPE_BUSY) {
            const DWORD wait_slice = std::max<DWORD>(1u, std::min<DWORD>(rem, 100u));
            WaitNamedPipeW(full_pipe.c_str(), wait_slice);
            continue;
        }

        if (gle == ERROR_FILE_NOT_FOUND) {
            Sleep(std::min<DWORD>(rem, 10u));
            continue;
        }

        if (err != nullptr) {
            *err = FormatWin32Error("CreateFileW", gle);
        }
        return false;
    }

    ScopedHandle io_event(CreateEventW(nullptr, TRUE, FALSE, nullptr));
    if (!io_event.Valid()) {
        if (err != nullptr) {
            *err = FormatWin32Error("CreateEventW(client)", GetLastError());
        }
        return false;
    }

    if (!WriteAllClientOverlapped(pipe.Get(), io_event.Get(), out_frame.data(), out_frame.size(), deadline, err)) {
        return false;
    }

    std::array<std::uint8_t, kFrameHeaderBytes> header{};
    if (!ReadExactClientOverlapped(pipe.Get(), io_event.Get(), header.data(), header.size(), deadline, err)) {
        return false;
    }

    const std::uint32_t resp_len = DecodeLengthPrefix(header);
    if (!ValidateFrameLength(resp_len, err)) {
        return false;
    }

    resp_json.resize(resp_len);
    if (!ReadExactClientOverlapped(
            pipe.Get(),
            io_event.Get(),
            reinterpret_cast<std::uint8_t*>(resp_json.data()),
            resp_json.size(),
            deadline,
            err)) {
        resp_json.clear();
        return false;
    }

    return true;
}

} // namespace uclc::ipc
