#pragma once

#include <chrono>
#include <cstdint>
#include <cstdlib>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <string_view>
#include <unordered_map>

#include "yyjson.h"

namespace uclc::rpc {

inline constexpr const char* kCoreName = "uclc-core";
inline constexpr const char* kCoreVersion = "0.1.0-p0";

inline constexpr int kParseError = -32700;
inline constexpr int kInvalidRequest = -32600;
inline constexpr int kMethodNotFound = -32601;
inline constexpr int kInvalidParams = -32602;
inline constexpr int kInternalError = -32603;

struct YyjsonDocDeleter {
    void operator()(yyjson_doc* doc) const noexcept {
        if (doc != nullptr) {
            yyjson_doc_free(doc);
        }
    }
};

struct YyjsonMutDocDeleter {
    void operator()(yyjson_mut_doc* doc) const noexcept {
        if (doc != nullptr) {
            yyjson_mut_doc_free(doc);
        }
    }
};

struct YyjsonBufferDeleter {
    void operator()(char* ptr) const noexcept {
        if (ptr != nullptr) {
            std::free(ptr);
        }
    }
};

using YyjsonDocPtr = std::unique_ptr<yyjson_doc, YyjsonDocDeleter>;
using YyjsonMutDocPtr = std::unique_ptr<yyjson_mut_doc, YyjsonMutDocDeleter>;
using YyjsonBufferPtr = std::unique_ptr<char, YyjsonBufferDeleter>;

struct RuntimeInfo {
    std::string version = kCoreVersion;
    std::uint32_t pid = 0;
    std::uint32_t parent_pid = 0;
    std::chrono::steady_clock::time_point start_time = std::chrono::steady_clock::now();
};

struct RpcError {
    int code = kInternalError;
    std::string message;
};

struct MethodResponse {
    yyjson_mut_val* result = nullptr;
    std::optional<RpcError> error;
    bool request_shutdown = false;
};

using MethodHandler = std::function<MethodResponse(yyjson_val* params, yyjson_mut_doc* out_doc)>;

struct DispatchResult {
    std::optional<std::string> response_json;
    bool request_shutdown = false;
};

const char* DetectCompilerName() noexcept;

class JsonRpcDispatcher {
public:
    explicit JsonRpcDispatcher(RuntimeInfo info);

    void RegisterMethod(std::string method_name, MethodHandler handler);

    DispatchResult Dispatch(std::string_view request_json) const;

    const RuntimeInfo& runtime_info() const noexcept { return info_; }

private:
    std::uint64_t ComputeUptimeMs() const noexcept;
    void RegisterBuiltinMethods();

    RuntimeInfo info_;
    mutable std::mutex mutex_;
    std::unordered_map<std::string, MethodHandler> methods_;
};

} // namespace uclc::rpc
