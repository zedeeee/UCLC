#include <atomic>
#include <charconv>
#include <chrono>
#include <cstdint>
#include <iostream>
#include <memory>
#include <optional>
#include <string>
#include <string_view>

#include <windows.h>

#include "catia/catia_platform.hpp"
#include "catia/command_capture.hpp"
#include "catia/command_catalog.hpp"
#include "catia/toolbar_state.hpp"
#include "config_store.hpp"
#include "edge/edge_advisor_engine.hpp"
#include "json_rpc.hpp"
#include "parent_watchdog.hpp"
#include "pipe_server.hpp"
#include "sqlite3.h"
#include "yyjson.h"

namespace {

std::atomic<uclc::ipc::PipeServer*> g_active_server{nullptr};

BOOL WINAPI ConsoleCtrlHandler(DWORD ctrl_type) noexcept {
    switch (ctrl_type) {
    case CTRL_C_EVENT:
    case CTRL_BREAK_EVENT:
    case CTRL_CLOSE_EVENT:
    case CTRL_LOGOFF_EVENT:
    case CTRL_SHUTDOWN_EVENT: {
        uclc::ipc::PipeServer* server = g_active_server.load(std::memory_order_acquire);
        if (server != nullptr) {
            server->RequestStop();
        }
        return TRUE;
    }
    default:
        return FALSE;
    }
}

void PrintVersion() {
    std::cout << uclc::rpc::kCoreName << ' ' << uclc::rpc::kCoreVersion
              << " (sqlite " << SQLITE_VERSION
              << ", yyjson " << YYJSON_VERSION_STRING << ")\n";
}

void PrintUsage(std::ostream& os) {
    os << "Usage: uclc-core --pipe <name> [--parent-pid <pid>] [--config-dir <path>] [--enable-default-config] [--catalog-db <path>] | --version\n";
}

bool ParseUint32Strict(std::string_view text, std::uint32_t& out) noexcept {
    if (text.empty()) {
        return false;
    }
    const char* first = text.data();
    const char* last = first + text.size();
    std::uint32_t value = 0;
    const auto [ptr, ec] = std::from_chars(first, last, value, 10);
    if (ec != std::errc{} || ptr != last) {
        return false;
    }
    out = value;
    return true;
}

} // namespace

int main(int argc, char* argv[]) {
    std::string pipe_name;
    std::string config_dir;
    std::string catalog_db;
    bool has_catalog_db = false;
    std::uint32_t parent_pid = 0;
    bool enable_default_config = false;
    bool show_version = false;
    bool show_help = false;

    for (int i = 1; i < argc; ++i) {
        const std::string_view arg(argv[i]);
        if (arg == "--version") {
            show_version = true;
        } else if (arg == "--help" || arg == "-h") {
            show_help = true;
        } else if (arg == "--pipe") {
            if (i + 1 >= argc) {
                std::cerr << "Error: --pipe requires a value\n";
                PrintUsage(std::cerr);
                return 2;
            }
            pipe_name = argv[++i];
        } else if (arg == "--parent-pid") {
            if (i + 1 >= argc) {
                std::cerr << "Error: --parent-pid requires a value\n";
                PrintUsage(std::cerr);
                return 2;
            }
            const std::string_view pid_arg(argv[++i]);
            if (!ParseUint32Strict(pid_arg, parent_pid) || parent_pid == 0u) {
                std::cerr << "Error: invalid --parent-pid value '" << pid_arg << "'\n";
                return 2;
            }
        } else if (arg == "--config-dir") {
            if (i + 1 >= argc) {
                std::cerr << "Error: --config-dir requires a value\n";
                PrintUsage(std::cerr);
                return 2;
            }
            config_dir = argv[++i];
            if (config_dir.empty()) {
                std::cerr << "Error: --config-dir requires a non-empty path\n";
                PrintUsage(std::cerr);
                return 2;
            }
        } else if (arg == "--catalog-db") {
            if (i + 1 >= argc) {
                std::cerr << "Error: --catalog-db requires a value\n";
                PrintUsage(std::cerr);
                return 2;
            }
            catalog_db = argv[++i];
            if (catalog_db.empty()) {
                std::cerr << "Error: --catalog-db requires a non-empty path\n";
                PrintUsage(std::cerr);
                return 2;
            }
            has_catalog_db = true;
        } else if (arg == "--enable-default-config") {
            enable_default_config = true;
        } else {
            std::cerr << "Error: unknown argument '" << arg << "'\n";
            PrintUsage(std::cerr);
            return 2;
        }
    }

    if (show_version) {
        PrintVersion();
        return 0;
    }

    if (show_help) {
        PrintUsage(std::cout);
        return 0;
    }

    if (pipe_name.empty()) {
        std::cerr << "Error: --pipe <name> is required\n";
        PrintUsage(std::cerr);
        return 2;
    }

    const bool load_config_store = !config_dir.empty() || enable_default_config;
    std::string resolved_config_dir;
    std::unique_ptr<uclc::config::ConfigStore> config_store;
    if (load_config_store) {
        resolved_config_dir =
            config_dir.empty() ? uclc::config::GetDefaultAppDataConfigDir() : config_dir;

        config_store = std::make_unique<uclc::config::ConfigStore>(resolved_config_dir);
        std::string config_err;
        if (!config_store->Load(&config_err)) {
            std::cerr << "Error: failed to load ConfigStore from '" << resolved_config_dir
                      << "': " << config_err << '\n';
            return 1;
        }
    }

    std::string catalog_db_path;
    if (has_catalog_db) {
        catalog_db_path = catalog_db;
    } else if (load_config_store) {
        catalog_db_path = resolved_config_dir;
        if (!catalog_db_path.empty() && catalog_db_path.back() != '\\' && catalog_db_path.back() != '/') {
            catalog_db_path.push_back('\\');
        }
        catalog_db_path += "catalog.db";
    } else {
        catalog_db_path = ":memory:";
    }

    uclc::catia::CommandCatalog command_catalog(catalog_db_path);
    {
        std::string catalog_err;
        if (!command_catalog.Open(&catalog_err)) {
            std::cerr << "Error: failed to open CommandCatalog at '" << catalog_db_path
                      << "': " << catalog_err << '\n';
            return 1;
        }
    }

    uclc::catia::ToolbarStateDetector toolbar_detector;
    uclc::catia::CommandCaptureEngine command_capture;
    command_capture.SetCommandLookup(
        [&command_catalog](std::string_view label, std::string_view workbench_id)
            -> std::optional<uclc::catia::ResolvedCommandInfo> {
            const auto hits = command_catalog.Search(label, workbench_id, 1u);
            if (hits.empty()) {
                return std::nullopt;
            }
            uclc::catia::ResolvedCommandInfo resolved;
            resolved.header_id = hits[0].cmd.header_id;
            resolved.title_zh = hits[0].cmd.title_zh;
            resolved.title_en = hits[0].cmd.title_en;
            resolved.workbench_id = hits[0].cmd.workbench_id;
            resolved.score = hits[0].score;
            return resolved;
        }
    );
    uclc::catia::CatiaPlatform catia_platform;
    uclc::edge::EdgeAdvisorEngine edge_advisor_engine(catia_platform);

    uclc::rpc::RuntimeInfo info;
    info.version = uclc::rpc::kCoreVersion;
    info.pid = static_cast<std::uint32_t>(GetCurrentProcessId());
    info.parent_pid = parent_pid;
    info.start_time = std::chrono::steady_clock::now();

    uclc::rpc::JsonRpcDispatcher dispatcher(std::move(info));
    if (config_store) {
        uclc::config::RegisterConfigRpcMethods(dispatcher, *config_store);
    }
    uclc::catia::RegisterCatalogRpcMethods(dispatcher, command_catalog);
    uclc::catia::RegisterToolbarRpcMethods(dispatcher, toolbar_detector);
    uclc::catia::RegisterCaptureRpcMethods(dispatcher, command_capture);
    uclc::catia::RegisterCatiaRpcMethods(dispatcher, catia_platform);
    uclc::edge::RegisterEdgeRpcMethods(dispatcher, edge_advisor_engine);

    uclc::ipc::PipeServer server(
        pipe_name,
        [&dispatcher](std::string_view req_json) {
            return dispatcher.Dispatch(req_json);
        }
    );

    std::string err;
    if (!server.Start(&err)) {
        std::cerr << "Error: failed to start PipeServer: " << err << '\n';
        return 1;
    }

    g_active_server.store(&server, std::memory_order_release);
    SetConsoleCtrlHandler(ConsoleCtrlHandler, TRUE);

    uclc::sys::ParentWatchdog watchdog;
    if (parent_pid != 0u) {
        if (!watchdog.Start(parent_pid, [&server]() { server.RequestStop(); })) {
            std::cerr << "Error: failed to start ParentWatchdog for pid " << parent_pid << '\n';
            SetConsoleCtrlHandler(ConsoleCtrlHandler, FALSE);
            g_active_server.store(nullptr, std::memory_order_release);
            server.Stop();
            return 1;
        }
    }

    server.Wait();

    watchdog.Stop();
    SetConsoleCtrlHandler(ConsoleCtrlHandler, FALSE);
    g_active_server.store(nullptr, std::memory_order_release);
    server.Stop();
    command_catalog.Close();

    return 0;
}
