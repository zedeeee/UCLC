#include "doctest.h"
#include "json_rpc.hpp"

#include <cstdint>
#include <stdexcept>
#include <string>
#include <string_view>
#include <vector>

#include "sqlite3.h"
#include "yyjson.h"

namespace {

uclc::rpc::YyjsonDocPtr ParseJson(std::string_view json) {
    return uclc::rpc::YyjsonDocPtr(
        yyjson_read(json.data(), json.size(), YYJSON_READ_NOFLAG)
    );
}

uclc::rpc::JsonRpcDispatcher MakeDispatcher() {
    uclc::rpc::RuntimeInfo info;
    info.version = uclc::rpc::kCoreVersion;
    info.pid = 4242u;
    info.parent_pid = 1337u;
    return uclc::rpc::JsonRpcDispatcher(std::move(info));
}

} // namespace

TEST_CASE("json_rpc: sys.ping returns pong, server_time_ms, and uptime_ms") {
    const auto dispatcher = MakeDispatcher();
    const auto res = dispatcher.Dispatch(R"({"jsonrpc":"2.0","method":"sys.ping","id":1})");

    CHECK_FALSE(res.request_shutdown);
    REQUIRE(res.response_json.has_value());

    const auto doc = ParseJson(*res.response_json);
    REQUIRE(doc != nullptr);

    yyjson_val* root = yyjson_doc_get_root(doc.get());
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(root, "jsonrpc"))) == "2.0");
    CHECK(yyjson_obj_get(root, "error") == nullptr);

    yyjson_val* id = yyjson_obj_get(root, "id");
    REQUIRE(id != nullptr);
    CHECK(yyjson_is_uint(id));
    CHECK(yyjson_get_uint(id) == 1u);

    yyjson_val* result = yyjson_obj_get(root, "result");
    REQUIRE(yyjson_is_obj(result));
    CHECK(yyjson_is_true(yyjson_obj_get(result, "pong")));
    CHECK(yyjson_is_uint(yyjson_obj_get(result, "server_time_ms")));
    CHECK(yyjson_get_uint(yyjson_obj_get(result, "server_time_ms")) > 0u);
    CHECK(yyjson_is_uint(yyjson_obj_get(result, "uptime_ms")));
}

TEST_CASE("json_rpc: sys.info reports metadata, versions, and FTS5 status") {
    const auto dispatcher = MakeDispatcher();
    const auto res = dispatcher.Dispatch(R"({"jsonrpc":"2.0","method":"sys.info","id":"info-1"})");

    CHECK_FALSE(res.request_shutdown);
    REQUIRE(res.response_json.has_value());

    const auto doc = ParseJson(*res.response_json);
    REQUIRE(doc != nullptr);

    yyjson_val* root = yyjson_doc_get_root(doc.get());
    yyjson_val* result = yyjson_obj_get(root, "result");
    REQUIRE(yyjson_is_obj(result));

    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(result, "name"))) == "uclc-core");
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(result, "version"))) == "0.1.0-p0");
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(result, "protocol"))) == "jsonrpc-2.0");
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(result, "framing"))) == "uint32_le");
    CHECK(yyjson_get_uint(yyjson_obj_get(result, "pid")) == 4242u);
    CHECK(yyjson_get_uint(yyjson_obj_get(result, "parent_pid")) == 1337u);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(result, "yyjson_version"))) == YYJSON_VERSION_STRING);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(result, "sqlite_version"))) == SQLITE_VERSION);
    CHECK(yyjson_is_true(yyjson_obj_get(result, "fts5_enabled")));
    CHECK(yyjson_is_uint(yyjson_obj_get(result, "uptime_ms")));

    const std::string_view compiler(yyjson_get_str(yyjson_obj_get(result, "compiler")));
    const bool known_compiler =
        (compiler == "MSVC" || compiler == "MinGW" || compiler == "Clang" || compiler == "Unknown");
    CHECK(known_compiler);
}

TEST_CASE("json_rpc: sys.shutdown sets request_shutdown and returns shutting_down=true") {
    const auto dispatcher = MakeDispatcher();
    const auto res = dispatcher.Dispatch(R"({"jsonrpc":"2.0","method":"sys.shutdown","id":99})");

    CHECK(res.request_shutdown);
    REQUIRE(res.response_json.has_value());

    const auto doc = ParseJson(*res.response_json);
    REQUIRE(doc != nullptr);
    yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
    REQUIRE(yyjson_is_obj(result));
    CHECK(yyjson_is_true(yyjson_obj_get(result, "shutting_down")));
}

TEST_CASE("json_rpc: preserves id types verbatim (int64, uint64, string, null)") {
    const auto dispatcher = MakeDispatcher();

    SUBCASE("negative int64 id") {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"sys.ping","id":-9007199254740993})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        yyjson_val* id = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "id");
        REQUIRE(yyjson_is_sint(id));
        CHECK(yyjson_get_sint(id) == -9007199254740993LL);
    }

    SUBCASE("large uint64 id") {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"sys.ping","id":18446744073709551615})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        yyjson_val* id = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "id");
        REQUIRE(yyjson_is_uint(id));
        CHECK(yyjson_get_uint(id) == 18446744073709551615ULL);
    }

    SUBCASE("string id stays string") {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"sys.ping","id":"42"})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        yyjson_val* id = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "id");
        REQUIRE(yyjson_is_str(id));
        CHECK(std::string_view(yyjson_get_str(id), yyjson_get_len(id)) == "42");
    }

    SUBCASE("null id stays null") {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"sys.ping","id":null})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        yyjson_val* id = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "id");
        REQUIRE(id != nullptr);
        CHECK(yyjson_is_null(id));
    }
}

TEST_CASE("json_rpc: notifications omit response") {
    const auto dispatcher = MakeDispatcher();

    const auto ping_notif = dispatcher.Dispatch(R"({"jsonrpc":"2.0","method":"sys.ping"})");
    CHECK_FALSE(ping_notif.response_json.has_value());
    CHECK_FALSE(ping_notif.request_shutdown);

    const auto missing_notif = dispatcher.Dispatch(R"({"jsonrpc":"2.0","method":"missing.fn"})");
    CHECK_FALSE(missing_notif.response_json.has_value());
    CHECK_FALSE(missing_notif.request_shutdown);

    const auto shutdown_notif = dispatcher.Dispatch(R"({"jsonrpc":"2.0","method":"sys.shutdown"})");
    CHECK_FALSE(shutdown_notif.response_json.has_value());
    CHECK(shutdown_notif.request_shutdown);
}

TEST_CASE("json_rpc: standard JSON-RPC 2.0 error codes (-32700..-32603)") {
    auto dispatcher = MakeDispatcher();
    dispatcher.RegisterMethod("test.boom", [](yyjson_val*, yyjson_mut_doc*) -> uclc::rpc::MethodResponse {
        throw std::runtime_error("simulated boom");
    });
    dispatcher.RegisterMethod("test.require_obj", [](yyjson_val* params, yyjson_mut_doc* out_doc) -> uclc::rpc::MethodResponse {
        uclc::rpc::MethodResponse resp;
        if (params == nullptr || !yyjson_is_obj(params)) {
            resp.error = uclc::rpc::RpcError{uclc::rpc::kInvalidParams, "object params required"};
            return resp;
        }
        resp.result = yyjson_mut_bool(out_doc, true);
        return resp;
    });

    auto check_error = [&](std::string_view req, int expected_code) {
        const auto res = dispatcher.Dispatch(req);
        REQUIRE(res.response_json.has_value());
        auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        yyjson_val* err = yyjson_obj_get(root, "error");
        REQUIRE(yyjson_is_obj(err));
        CHECK(yyjson_get_int(yyjson_obj_get(err, "code")) == expected_code);
        return doc;
    };

    // -32700 Parse error
    check_error(R"({"jsonrpc":"2.0", invalid)", uclc::rpc::kParseError);
    check_error("", uclc::rpc::kParseError);
    check_error(std::string_view{}, uclc::rpc::kParseError);

    // -32600 Invalid Request
    check_error(R"([1,2,3])", uclc::rpc::kInvalidRequest);
    check_error(R"({"jsonrpc":"1.0","method":"sys.ping","id":1})", uclc::rpc::kInvalidRequest);
    check_error(R"({"jsonrpc":"2.0","method":"","id":1})", uclc::rpc::kInvalidRequest);
    check_error(R"({"jsonrpc":"2.0","method":"sys.ping","id":true})", uclc::rpc::kInvalidRequest);

    // -32601 Method not found
    {
        const auto doc = check_error(
            R"({"jsonrpc":"2.0","method":"no.such.method","id":"req-404"})",
            uclc::rpc::kMethodNotFound
        );
        yyjson_val* id = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "id");
        REQUIRE(yyjson_is_str(id));
        CHECK(std::string_view(yyjson_get_str(id)) == "req-404");
    }

    // -32602 Invalid params (both builtin primitive params and custom handler validation)
    check_error(R"({"jsonrpc":"2.0","method":"sys.ping","params":123,"id":2})", uclc::rpc::kInvalidParams);
    check_error(R"({"jsonrpc":"2.0","method":"test.require_obj","params":[1,2],"id":3})", uclc::rpc::kInvalidParams);

    // -32603 Internal error
    check_error(R"({"jsonrpc":"2.0","method":"test.boom","id":4})", uclc::rpc::kInternalError);
}

TEST_CASE("sqlite: FTS5 trigram Chinese and English CATIA command search smoke test") {
    REQUIRE(sqlite3_compileoption_used("ENABLE_FTS5") == 1);

    sqlite3* db = nullptr;
    REQUIRE(sqlite3_open(":memory:", &db) == SQLITE_OK);
    REQUIRE(db != nullptr);

    const char* ddl =
        "CREATE VIRTUAL TABLE catia_cmds USING fts5("
        "  cmd_id UNINDEXED,"
        "  title_zh,"
        "  title_en,"
        "  tokenize='trigram'"
        ");";
    char* err_msg = nullptr;
    REQUIRE(sqlite3_exec(db, ddl, nullptr, nullptr, &err_msg) == SQLITE_OK);
    if (err_msg != nullptr) {
        sqlite3_free(err_msg);
        err_msg = nullptr;
    }

    const char* seed_sql =
        "INSERT INTO catia_cmds(cmd_id, title_zh, title_en) VALUES "
        "('cat_pad', '凸台 拉伸实体', 'Pad Extrude Solid'),"
        "('cat_pocket', '凹槽 切除特征', 'Pocket Cut Feature'),"
        "('cat_fillet', '倒圆角 边倒圆特征', 'Edge Fillet Round'),"
        "('cat_sketch', '草图 绘制轮廓线', 'Sketch Profile Drawing');";
    REQUIRE(sqlite3_exec(db, seed_sql, nullptr, nullptr, &err_msg) == SQLITE_OK);
    if (err_msg != nullptr) {
        sqlite3_free(err_msg);
        err_msg = nullptr;
    }

    auto query_cmd_ids = [&](const char* match_expr) -> std::vector<std::string> {
        std::vector<std::string> ids;
        sqlite3_stmt* stmt = nullptr;
        const char* sql = "SELECT cmd_id FROM catia_cmds WHERE catia_cmds MATCH ? ORDER BY rank;";
        REQUIRE(sqlite3_prepare_v2(db, sql, -1, &stmt, nullptr) == SQLITE_OK);
        REQUIRE(sqlite3_bind_text(stmt, 1, match_expr, -1, SQLITE_STATIC) == SQLITE_OK);
        while (true) {
            const int rc = sqlite3_step(stmt);
            if (rc == SQLITE_ROW) {
                const unsigned char* text = sqlite3_column_text(stmt, 0);
                if (text != nullptr) {
                    ids.emplace_back(reinterpret_cast<const char*>(text));
                }
            } else {
                CHECK(rc == SQLITE_DONE);
                break;
            }
        }
        sqlite3_finalize(stmt);
        return ids;
    };

    // Chinese trigram substring queries
    const auto zh_fillet = query_cmd_ids("倒圆角");
    REQUIRE(zh_fillet.size() == 1u);
    CHECK(zh_fillet[0] == "cat_fillet");

    const auto zh_extrude = query_cmd_ids("拉伸实");
    REQUIRE(zh_extrude.size() == 1u);
    CHECK(zh_extrude[0] == "cat_pad");

    // English case-insensitive trigram substring queries
    const auto en_pocket = query_cmd_ids("pocket");
    REQUIRE(en_pocket.size() == 1u);
    CHECK(en_pocket[0] == "cat_pocket");

    const auto en_fillet = query_cmd_ids("Fillet");
    REQUIRE(en_fillet.size() == 1u);
    CHECK(en_fillet[0] == "cat_fillet");

    CHECK(sqlite3_close(db) == SQLITE_OK);
}
