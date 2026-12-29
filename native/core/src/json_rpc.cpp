#include "json_rpc.hpp"

#include <exception>
#include <utility>

#include "sqlite3.h"

namespace uclc::rpc {

namespace {

std::string SerializeMutDoc(yyjson_mut_doc* doc) {
    if (doc == nullptr) {
        return {};
    }
    std::size_t out_len = 0;
    YyjsonBufferPtr raw(yyjson_mut_write(doc, YYJSON_WRITE_NOFLAG, &out_len));
    if (!raw) {
        return {};
    }
    return std::string(raw.get(), out_len);
}

bool IsValidRequestId(yyjson_val* id_val) noexcept {
    if (id_val == nullptr) {
        return false;
    }
    return yyjson_is_sint(id_val) ||
           yyjson_is_uint(id_val) ||
           yyjson_is_str(id_val) ||
           yyjson_is_null(id_val);
}

yyjson_mut_val* CloneIdToMut(yyjson_mut_doc* doc, yyjson_val* id_val) noexcept {
    if (id_val == nullptr || yyjson_is_null(id_val)) {
        return yyjson_mut_null(doc);
    }
    if (yyjson_is_sint(id_val)) {
        return yyjson_mut_sint(doc, yyjson_get_sint(id_val));
    }
    if (yyjson_is_uint(id_val)) {
        return yyjson_mut_uint(doc, yyjson_get_uint(id_val));
    }
    if (yyjson_is_str(id_val)) {
        return yyjson_mut_strncpy(doc, yyjson_get_str(id_val), yyjson_get_len(id_val));
    }
    return yyjson_mut_null(doc);
}

std::string BuildErrorResponse(yyjson_val* id_val, int code, std::string_view message) {
    YyjsonMutDocPtr out_doc(yyjson_mut_doc_new(nullptr));
    if (!out_doc) {
        return R"({"jsonrpc":"2.0","error":{"code":-32603,"message":"Internal error"},"id":null})";
    }

    yyjson_mut_val* root = yyjson_mut_obj(out_doc.get());
    yyjson_mut_doc_set_root(out_doc.get(), root);

    yyjson_mut_obj_add_str(out_doc.get(), root, "jsonrpc", "2.0");

    yyjson_mut_val* err_obj = yyjson_mut_obj(out_doc.get());
    yyjson_mut_obj_add_int(out_doc.get(), err_obj, "code", code);
    yyjson_mut_obj_add_strncpy(out_doc.get(), err_obj, "message", message.data(), message.size());
    yyjson_mut_obj_add_val(out_doc.get(), root, "error", err_obj);

    yyjson_mut_obj_add_val(out_doc.get(), root, "id", CloneIdToMut(out_doc.get(), id_val));
    return SerializeMutDoc(out_doc.get());
}

std::string BuildSuccessResponse(yyjson_mut_doc* out_doc, yyjson_val* id_val, yyjson_mut_val* result_val) {
    yyjson_mut_val* root = yyjson_mut_obj(out_doc);
    yyjson_mut_doc_set_root(out_doc, root);

    yyjson_mut_obj_add_str(out_doc, root, "jsonrpc", "2.0");
    yyjson_mut_obj_add_val(
        out_doc,
        root,
        "result",
        result_val != nullptr ? result_val : yyjson_mut_null(out_doc)
    );
    yyjson_mut_obj_add_val(out_doc, root, "id", CloneIdToMut(out_doc, id_val));
    return SerializeMutDoc(out_doc);
}

bool ValidateOptionalEmptyParams(yyjson_val* params, RpcError& out_err) {
    if (params == nullptr || yyjson_is_null(params)) {
        return true;
    }
    if (yyjson_is_obj(params) || yyjson_is_arr(params)) {
        return true;
    }
    out_err.code = kInvalidParams;
    out_err.message = "Invalid params: expected object, array, or null";
    return false;
}

std::uint64_t CurrentEpochMs() noexcept {
    const auto now = std::chrono::system_clock::now().time_since_epoch();
    const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(now).count();
    return ms > 0 ? static_cast<std::uint64_t>(ms) : 0u;
}

} // namespace

const char* DetectCompilerName() noexcept {
#if defined(__clang__)
    return "Clang";
#elif defined(_MSC_VER)
    return "MSVC";
#elif defined(__MINGW32__) || defined(__MINGW64__)
    return "MinGW";
#else
    return "Unknown";
#endif
}

JsonRpcDispatcher::JsonRpcDispatcher(RuntimeInfo info)
    : info_(std::move(info)) {
    if (info_.version.empty()) {
        info_.version = kCoreVersion;
    }
    RegisterBuiltinMethods();
}

void JsonRpcDispatcher::RegisterMethod(std::string method_name, MethodHandler handler) {
    std::lock_guard<std::mutex> lock(mutex_);
    methods_.insert_or_assign(std::move(method_name), std::move(handler));
}

std::uint64_t JsonRpcDispatcher::ComputeUptimeMs() const noexcept {
    const auto elapsed = std::chrono::steady_clock::now() - info_.start_time;
    const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(elapsed).count();
    return ms > 0 ? static_cast<std::uint64_t>(ms) : 0u;
}

void JsonRpcDispatcher::RegisterBuiltinMethods() {
    RegisterMethod("sys.ping", [this](yyjson_val* params, yyjson_mut_doc* out_doc) -> MethodResponse {
        MethodResponse resp;
        RpcError err;
        if (!ValidateOptionalEmptyParams(params, err)) {
            resp.error = std::move(err);
            return resp;
        }

        yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
        yyjson_mut_obj_add_bool(out_doc, obj, "pong", true);
        yyjson_mut_obj_add_uint(out_doc, obj, "server_time_ms", CurrentEpochMs());
        yyjson_mut_obj_add_uint(out_doc, obj, "uptime_ms", ComputeUptimeMs());
        resp.result = obj;
        return resp;
    });

    RegisterMethod("sys.info", [this](yyjson_val* params, yyjson_mut_doc* out_doc) -> MethodResponse {
        MethodResponse resp;
        RpcError err;
        if (!ValidateOptionalEmptyParams(params, err)) {
            resp.error = std::move(err);
            return resp;
        }

        const bool fts5_enabled = sqlite3_compileoption_used("ENABLE_FTS5") != 0;

        yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
        yyjson_mut_obj_add_str(out_doc, obj, "name", kCoreName);
        yyjson_mut_obj_add_strncpy(out_doc, obj, "version", info_.version.data(), info_.version.size());
        yyjson_mut_obj_add_str(out_doc, obj, "protocol", "jsonrpc-2.0");
        yyjson_mut_obj_add_str(out_doc, obj, "framing", "uint32_le");
        yyjson_mut_obj_add_uint(out_doc, obj, "pid", info_.pid);
        yyjson_mut_obj_add_uint(out_doc, obj, "parent_pid", info_.parent_pid);
        yyjson_mut_obj_add_str(out_doc, obj, "compiler", DetectCompilerName());
        yyjson_mut_obj_add_str(out_doc, obj, "yyjson_version", YYJSON_VERSION_STRING);
        yyjson_mut_obj_add_str(out_doc, obj, "sqlite_version", SQLITE_VERSION);
        yyjson_mut_obj_add_bool(out_doc, obj, "fts5_enabled", fts5_enabled);
        yyjson_mut_obj_add_uint(out_doc, obj, "uptime_ms", ComputeUptimeMs());
        resp.result = obj;
        return resp;
    });

    RegisterMethod("sys.shutdown", [](yyjson_val* params, yyjson_mut_doc* out_doc) -> MethodResponse {
        MethodResponse resp;
        RpcError err;
        if (!ValidateOptionalEmptyParams(params, err)) {
            resp.error = std::move(err);
            return resp;
        }

        yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
        yyjson_mut_obj_add_bool(out_doc, obj, "shutting_down", true);
        resp.result = obj;
        resp.request_shutdown = true;
        return resp;
    });
}

DispatchResult JsonRpcDispatcher::Dispatch(std::string_view request_json) const {
    DispatchResult dispatch_result;

    yyjson_read_err read_err{};
    YyjsonDocPtr req_doc(yyjson_read_opts(
        const_cast<char*>(request_json.data()),
        request_json.size(),
        YYJSON_READ_NOFLAG,
        nullptr,
        &read_err
    ));
    if (!req_doc) {
        dispatch_result.response_json = BuildErrorResponse(nullptr, kParseError, "Parse error");
        return dispatch_result;
    }

    yyjson_val* root = yyjson_doc_get_root(req_doc.get());
    if (root == nullptr || !yyjson_is_obj(root)) {
        dispatch_result.response_json = BuildErrorResponse(nullptr, kInvalidRequest, "Invalid Request");
        return dispatch_result;
    }

    yyjson_val* id_val = yyjson_obj_get(root, "id");
    const bool has_id = (id_val != nullptr);
    if (has_id && !IsValidRequestId(id_val)) {
        dispatch_result.response_json = BuildErrorResponse(nullptr, kInvalidRequest, "Invalid Request: invalid id type");
        return dispatch_result;
    }

    yyjson_val* response_id = has_id ? id_val : nullptr;

    yyjson_val* jsonrpc_val = yyjson_obj_get(root, "jsonrpc");
    if (jsonrpc_val == nullptr || !yyjson_is_str(jsonrpc_val) ||
        std::string_view(yyjson_get_str(jsonrpc_val), yyjson_get_len(jsonrpc_val)) != "2.0") {
        dispatch_result.response_json = BuildErrorResponse(response_id, kInvalidRequest, "Invalid Request: jsonrpc must be \"2.0\"");
        return dispatch_result;
    }

    yyjson_val* method_val = yyjson_obj_get(root, "method");
    if (method_val == nullptr || !yyjson_is_str(method_val) || yyjson_get_len(method_val) == 0u) {
        dispatch_result.response_json = BuildErrorResponse(response_id, kInvalidRequest, "Invalid Request: method must be a non-empty string");
        return dispatch_result;
    }

    const std::string method_name(yyjson_get_str(method_val), yyjson_get_len(method_val));
    yyjson_val* params_val = yyjson_obj_get(root, "params");

    MethodHandler handler;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        const auto it = methods_.find(method_name);
        if (it != methods_.end()) {
            handler = it->second;
        }
    }

    if (!handler) {
        if (has_id) {
            dispatch_result.response_json = BuildErrorResponse(response_id, kMethodNotFound, "Method not found");
        }
        return dispatch_result;
    }

    YyjsonMutDocPtr out_doc(yyjson_mut_doc_new(nullptr));
    if (!out_doc) {
        if (has_id) {
            dispatch_result.response_json = BuildErrorResponse(response_id, kInternalError, "Internal error");
        }
        return dispatch_result;
    }

    try {
        MethodResponse method_resp = handler(params_val, out_doc.get());
        dispatch_result.request_shutdown = method_resp.request_shutdown;

        if (!has_id) {
            return dispatch_result;
        }

        if (method_resp.error.has_value()) {
            dispatch_result.response_json = BuildErrorResponse(
                response_id,
                method_resp.error->code,
                method_resp.error->message
            );
            return dispatch_result;
        }

        dispatch_result.response_json = BuildSuccessResponse(out_doc.get(), response_id, method_resp.result);
        return dispatch_result;
    } catch (const std::exception& ex) {
        if (has_id) {
            const std::string msg = std::string("Internal error: ") + ex.what();
            dispatch_result.response_json = BuildErrorResponse(response_id, kInternalError, msg);
        }
        return dispatch_result;
    } catch (...) {
        if (has_id) {
            dispatch_result.response_json = BuildErrorResponse(response_id, kInternalError, "Internal error");
        }
        return dispatch_result;
    }
}

} // namespace uclc::rpc
