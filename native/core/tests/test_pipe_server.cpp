#include "doctest.h"
#include "json_rpc.hpp"
#include "parent_watchdog.hpp"
#include "pipe_server.hpp"

#include <atomic>
#include <chrono>
#include <cstdint>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

#include <windows.h>

#include "yyjson.h"

namespace {

std::string MakeUniquePipeName(std::string_view tag) {
    static std::atomic<std::uint32_t> counter{0u};
    const std::uint32_t seq = counter.fetch_add(1u, std::memory_order_relaxed);
    return "uclc-test-" + std::string(tag) + "-" +
           std::to_string(static_cast<std::uint32_t>(GetCurrentProcessId())) + "-" +
           std::to_string(seq);
}

uclc::rpc::YyjsonDocPtr ParseJson(std::string_view json) {
    return uclc::rpc::YyjsonDocPtr(
        yyjson_read(json.data(), json.size(), YYJSON_READ_NOFLAG)
    );
}

} // namespace

TEST_CASE("pipe_server: NormalizePipeName validates and normalizes pipe names") {
    std::wstring out;
    std::string err;

    REQUIRE(uclc::ipc::NormalizePipeName("uclc-core_v0.1", out, &err));
    CHECK(out == LR"(\\.\pipe\uclc-core_v0.1)");

    REQUIRE(uclc::ipc::NormalizePipeName(R"(\\.\pipe\uclc-core)", out, &err));
    CHECK(out == LR"(\\.\pipe\uclc-core)");

    REQUIRE(uclc::ipc::NormalizePipeName(R"(\\.\PIPE\UCLC_123)", out, &err));
    CHECK(out == LR"(\\.\pipe\UCLC_123)");

    CHECK_FALSE(uclc::ipc::NormalizePipeName("", out, &err));
    CHECK_FALSE(uclc::ipc::NormalizePipeName(R"(\\.\pipe\)", out, &err));
    CHECK_FALSE(uclc::ipc::NormalizePipeName(".", out, &err));
    CHECK_FALSE(uclc::ipc::NormalizePipeName("..", out, &err));
    CHECK_FALSE(uclc::ipc::NormalizePipeName("foo..bar", out, &err));
    CHECK_FALSE(uclc::ipc::NormalizePipeName("foo/bar", out, &err));
    CHECK_FALSE(uclc::ipc::NormalizePipeName(R"(foo\bar)", out, &err));
    CHECK_FALSE(uclc::ipc::NormalizePipeName(R"(\\.\pipe\foo\bar)", out, &err));
    CHECK_FALSE(uclc::ipc::NormalizePipeName("has space", out, &err));
    CHECK_FALSE(uclc::ipc::NormalizePipeName("bad:colon", out, &err));
}

TEST_CASE("pipe_server: single request over real Win32 Named Pipe") {
    uclc::rpc::RuntimeInfo info;
    info.pid = static_cast<std::uint32_t>(GetCurrentProcessId());
    info.parent_pid = 0u;
    uclc::rpc::JsonRpcDispatcher dispatcher(std::move(info));

    const std::string pipe_name = MakeUniquePipeName("single");
    uclc::ipc::PipeServer server(
        pipe_name,
        [&dispatcher](std::string_view req) { return dispatcher.Dispatch(req); }
    );

    std::string err;
    REQUIRE(server.Start(&err));
    CHECK(server.IsRunning());

    std::string resp;
    REQUIRE(uclc::ipc::SendFramedRequest(
        pipe_name,
        R"({"jsonrpc":"2.0","method":"sys.ping","id":7})",
        resp,
        5000u,
        &err
    ));

    const auto doc = ParseJson(resp);
    REQUIRE(doc != nullptr);
    yyjson_val* root = yyjson_doc_get_root(doc.get());
    CHECK(yyjson_get_uint(yyjson_obj_get(root, "id")) == 7u);
    CHECK(yyjson_is_true(yyjson_obj_get(yyjson_obj_get(root, "result"), "pong")));

    server.Stop();
    CHECK_FALSE(server.IsRunning());
}

TEST_CASE("pipe_server: concurrent 2 clients x 20 requests with zero cross-talk") {
    uclc::rpc::RuntimeInfo info;
    info.pid = static_cast<std::uint32_t>(GetCurrentProcessId());
    uclc::rpc::JsonRpcDispatcher dispatcher(std::move(info));

    dispatcher.RegisterMethod("test.echo", [](yyjson_val* params, yyjson_mut_doc* out_doc) -> uclc::rpc::MethodResponse {
        uclc::rpc::MethodResponse resp;
        if (params == nullptr || !yyjson_is_obj(params)) {
            resp.error = uclc::rpc::RpcError{uclc::rpc::kInvalidParams, "expected object"};
            return resp;
        }
        yyjson_val* client_v = yyjson_obj_get(params, "client");
        yyjson_val* seq_v = yyjson_obj_get(params, "seq");
        yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
        yyjson_mut_obj_add_uint(out_doc, obj, "client", yyjson_get_uint(client_v));
        yyjson_mut_obj_add_uint(out_doc, obj, "seq", yyjson_get_uint(seq_v));
        resp.result = obj;
        return resp;
    });

    const std::string pipe_name = MakeUniquePipeName("concurrent");
    uclc::ipc::PipeServer server(
        pipe_name,
        [&dispatcher](std::string_view req) { return dispatcher.Dispatch(req); }
    );

    std::string start_err;
    REQUIRE(server.Start(&start_err));

    constexpr int kNumClients = 2;
    constexpr int kReqsPerClient = 20;
    std::atomic<int> failures{0};
    std::vector<std::thread> threads;
    threads.reserve(kNumClients);

    for (int c = 0; c < kNumClients; ++c) {
        threads.emplace_back([&, c]() {
            for (int s = 0; s < kReqsPerClient; ++s) {
                const std::string expected_id = "c" + std::to_string(c) + "-" + std::to_string(s);
                const std::string req =
                    R"({"jsonrpc":"2.0","method":"test.echo","params":{"client":)" +
                    std::to_string(c) + R"(,"seq":)" + std::to_string(s) +
                    R"(},"id":")" + expected_id + R"("})";

                std::string resp;
                std::string req_err;
                if (!uclc::ipc::SendFramedRequest(pipe_name, req, resp, 5000u, &req_err)) {
                    failures.fetch_add(1, std::memory_order_relaxed);
                    continue;
                }

                const auto doc = ParseJson(resp);
                if (!doc) {
                    failures.fetch_add(1, std::memory_order_relaxed);
                    continue;
                }

                yyjson_val* root = yyjson_doc_get_root(doc.get());
                yyjson_val* id_v = yyjson_obj_get(root, "id");
                yyjson_val* res_v = yyjson_obj_get(root, "result");
                if (id_v == nullptr || !yyjson_is_str(id_v) ||
                    std::string_view(yyjson_get_str(id_v), yyjson_get_len(id_v)) != expected_id ||
                    res_v == nullptr || !yyjson_is_obj(res_v) ||
                    yyjson_get_uint(yyjson_obj_get(res_v, "client")) != static_cast<std::uint64_t>(c) ||
                    yyjson_get_uint(yyjson_obj_get(res_v, "seq")) != static_cast<std::uint64_t>(s)) {
                    failures.fetch_add(1, std::memory_order_relaxed);
                }
            }
        });
    }

    for (auto& t : threads) {
        t.join();
    }

    CHECK(failures.load(std::memory_order_relaxed) == 0);
    server.Stop();
}

TEST_CASE("pipe_server: sys.shutdown flushes full response before stopping server") {
    uclc::rpc::RuntimeInfo info;
    info.pid = static_cast<std::uint32_t>(GetCurrentProcessId());
    uclc::rpc::JsonRpcDispatcher dispatcher(std::move(info));

    const std::string pipe_name = MakeUniquePipeName("shutdown");
    uclc::ipc::PipeServer server(
        pipe_name,
        [&dispatcher](std::string_view req) { return dispatcher.Dispatch(req); }
    );

    std::string err;
    REQUIRE(server.Start(&err));

    std::string resp;
    REQUIRE(uclc::ipc::SendFramedRequest(
        pipe_name,
        R"({"jsonrpc":"2.0","method":"sys.shutdown","id":"bye"})",
        resp,
        5000u,
        &err
    ));

    const auto doc = ParseJson(resp);
    REQUIRE(doc != nullptr);
    yyjson_val* root = yyjson_doc_get_root(doc.get());
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(root, "id"))) == "bye");
    CHECK(yyjson_is_true(yyjson_obj_get(yyjson_obj_get(root, "result"), "shutting_down")));

    // Server should exit Wait() promptly after sys.shutdown triggers RequestStop().
    const auto t0 = std::chrono::steady_clock::now();
    server.Wait();
    const auto wait_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now() - t0
    ).count();
    CHECK(wait_ms < 2000);

    server.Stop();
    CHECK_FALSE(server.IsRunning());
}

TEST_CASE("parent_watchdog: fires callback on parent exit and unopenable pid") {
    SUBCASE("fires when watched process terminates") {
        std::wstring exe_path(4096u, L'\0');
        DWORD path_len = GetModuleFileNameW(nullptr, exe_path.data(), static_cast<DWORD>(exe_path.size()));
        REQUIRE(path_len > 0u);
        REQUIRE(path_len < exe_path.size());
        exe_path.resize(path_len);

        STARTUPINFOW si{};
        si.cb = sizeof(si);
        PROCESS_INFORMATION pi{};

        // Launch a suspended dummy child process so it never executes user code.
        REQUIRE(CreateProcessW(
            exe_path.c_str(),
            nullptr,
            nullptr,
            nullptr,
            FALSE,
            CREATE_SUSPENDED,
            nullptr,
            nullptr,
            &si,
            &pi
        ) != FALSE);

        HANDLE fired_event = CreateEventW(nullptr, TRUE, FALSE, nullptr);
        REQUIRE(fired_event != nullptr);
        std::atomic<int> fire_count{0};

        uclc::sys::ParentWatchdog watchdog;
        REQUIRE(watchdog.Start(static_cast<std::uint32_t>(pi.dwProcessId), [&]() {
            fire_count.fetch_add(1, std::memory_order_release);
            SetEvent(fired_event);
        }));

        // Must not fire while the watched process is still alive.
        CHECK(WaitForSingleObject(fired_event, 60) == WAIT_TIMEOUT);
        CHECK(fire_count.load(std::memory_order_acquire) == 0);

        // Terminate the watched process and verify callback fires promptly.
        REQUIRE(TerminateProcess(pi.hProcess, 0) != FALSE);
        WaitForSingleObject(pi.hProcess, 3000);

        CHECK(WaitForSingleObject(fired_event, 3000) == WAIT_OBJECT_0);
        CHECK(fire_count.load(std::memory_order_acquire) == 1);

        watchdog.Stop();
        CloseHandle(fired_event);
        CloseHandle(pi.hThread);
        CloseHandle(pi.hProcess);
    }

    SUBCASE("fires when parent pid cannot be opened") {
        HANDLE fired_event = CreateEventW(nullptr, TRUE, FALSE, nullptr);
        REQUIRE(fired_event != nullptr);
        std::atomic<int> fire_count{0};

        uclc::sys::ParentWatchdog watchdog;
        // 0xFFFFFFFC is guaranteed invalid/unopenable as a Windows PID.
        REQUIRE(watchdog.Start(0xFFFFFFFCu, [&]() {
            fire_count.fetch_add(1, std::memory_order_release);
            SetEvent(fired_event);
        }));

        CHECK(WaitForSingleObject(fired_event, 3000) == WAIT_OBJECT_0);
        CHECK(fire_count.load(std::memory_order_acquire) == 1);

        watchdog.Stop();
        CloseHandle(fired_event);
    }

    SUBCASE("Stop before parent exits does not fire callback") {
        std::atomic<int> fire_count{0};
        uclc::sys::ParentWatchdog watchdog;
        REQUIRE(watchdog.Start(static_cast<std::uint32_t>(GetCurrentProcessId()), [&]() {
            fire_count.fetch_add(1, std::memory_order_release);
        }));

        std::this_thread::sleep_for(std::chrono::milliseconds(30));
        watchdog.Stop();
        CHECK(fire_count.load(std::memory_order_acquire) == 0);
    }
}
