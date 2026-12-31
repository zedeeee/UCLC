#pragma once

#include <atomic>
#include <chrono>
#include <cstddef>
#include <cstdint>
#include <mutex>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

#include "../json_rpc.hpp"

struct sqlite3;

namespace uclc::catia {

struct CommandRecord {
    std::string header_id;
    std::string title_en;
    std::string title_zh;
    std::string short_help_en;
    std::string short_help_zh;
    std::string icon_name;
    std::string icon_path;
    std::string workbench_id;
    std::string accelerator;
    std::string source_layer;
    std::string source_file;
    double confidence = 0.0;
    std::vector<std::string> aliases;
};

struct SearchHit {
    CommandRecord cmd;
    double score = 0.0;
    std::string match_reason;
};

struct CatalogListResult {
    std::size_t total = 0;
    std::vector<CommandRecord> items;
};

struct CatalogShortcutRecord {
    std::string header_id;
    std::string accelerator;
    std::string source;       // "user" or "default"
    std::string source_file;
    std::string title_zh;
    std::string title_en;
    std::string workbench_id;
};

// Candidate local sources for CATIA discovery, collected from the OS or injected by tests.
struct DiscoverySources {
    std::vector<std::string> catia_exe_paths;
    std::vector<std::string> catenv_dirs;
    std::vector<std::string> program_files_dirs;
    std::vector<std::string> settings_dirs;
};

struct ScanOptions {
    std::vector<std::string> install_roots;
    std::vector<std::string> env_files;
    std::vector<std::string> settings_dirs;
    bool auto_discover = true;
    bool full_rebuild = false;
    bool scan_dlls = true;
    std::size_t max_dll_bytes = 32u * 1024u * 1024u;
    // When set, Scan uses these sources instead of CollectDefaultDiscoverySources().
    std::optional<DiscoverySources> discovery_override;
};

struct ScanStats {
    std::size_t files_scanned = 0;
    std::size_t commands_total = 0;
    std::size_t aliases_total = 0;
    std::size_t shortcuts_total = 0;
    std::uint64_t elapsed_ms = 0;
    bool auto_discovered = false;
    bool cache_hit = false;
    std::vector<std::string> scanned_roots;
    std::vector<std::string> warnings;
};

struct ScanProgressSnapshot {
    std::string state = "idle";
    bool running = false;
    std::uint64_t job_id = 0;
    std::string phase = "idle";
    std::size_t files_scanned = 0;
    std::size_t files_total = 0;
    std::uint64_t elapsed_ms = 0;
    std::optional<ScanStats> result;
    std::string error;
};

struct AsyncScanStartResult {
    bool started = false;
    bool already_running = false;
    ScanProgressSnapshot status;
};

struct CatalogStatus {
    bool open = false;
    std::string db_path;
    std::size_t commands_count = 0;
    std::size_t shortcuts_count = 0;
    std::string last_scan_utc;
    std::vector<std::string> install_roots;
};

// ---------------------------------------------------------------------------
// Pure helper functions (exposed for direct unit testing)
// ---------------------------------------------------------------------------

// Decodes CATIA text bytes to UTF-8: strips UTF-8 BOM, returns valid UTF-8
// as-is, otherwise falls back through CP936 (GBK), CP932 (Shift-JIS), CP1252.
std::string DecodeCatiaTextToUtf8(std::string_view raw_bytes);

struct CatEnvPaths {
    std::vector<std::string> install_roots;
    std::vector<std::string> msg_catalog_paths;
    std::vector<std::string> dict_paths;
    std::vector<std::string> user_setting_paths;
};

// Parses .CATEnv KEY=VALUE lines, expanding %VAR% recursively (max depth 16).
CatEnvPaths ParseCatEnvText(std::string_view text);

struct CatKvEntry {
    std::string key;
    std::string value;
};

// Parses .CATNls / .CATRsc / *Alias.CATRsc KEY = "Val1" "Val2"; entries.
std::vector<CatKvEntry> ParseCatKvText(std::string_view utf8_text);

struct ExtractedShortcut {
    std::string header_id;
    std::string accelerator;
};

// Bounds-safe parser for binary CATSettings accelerator records.
std::vector<ExtractedShortcut> ParseBinaryCatSettingsAccelerators(std::span<const std::uint8_t> bytes);

// Extracts CATIA header identifiers from .dic text lines.
std::vector<std::string> ExtractDicHeaders(std::string_view text);

// Bounded single-pass scan extracting CATIA header identifiers from DLL bytes.
std::vector<std::string> ExtractDllAsciiHeaders(std::span<const std::uint8_t> bytes);

std::size_t CountUtf8Codepoints(std::string_view s);
std::string QuoteFts5Term(std::string_view s);

// True when any path component looks like a CATIA documentation dir (e.g. B27doc).
bool IsCatiaDocumentationPath(std::string_view path);

// Real system query for local CATIA sources: running CNEXT.exe processes,
// user/program CATEnv directories, and Dassault Systemes Program Files dirs.
DiscoverySources CollectDefaultDiscoverySources();

// Populates out.install_roots / out.env_files from src without throwing;
// missing directories are skipped silently, failures are reported in warnings.
void DiscoverLocalCatiaSources(
    const DiscoverySources& src,
    ScanOptions& out,
    std::vector<std::string>& warnings
);

// ---------------------------------------------------------------------------
// CommandCatalog: pure-local SQLite FTS5 scanner & search engine
// ---------------------------------------------------------------------------

class CommandCatalog {
public:
    explicit CommandCatalog(std::string db_path);
    ~CommandCatalog();

    CommandCatalog(const CommandCatalog&) = delete;
    CommandCatalog& operator=(const CommandCatalog&) = delete;

    bool Open(std::string* out_error = nullptr);
    void Close();

    bool Scan(const ScanOptions& opts, ScanStats* out_stats = nullptr, std::string* out_error = nullptr);

    AsyncScanStartResult StartAsyncScan(const ScanOptions& opts);
    ScanProgressSnapshot GetScanStatus() const;

    std::optional<CommandRecord> GetByHeaderId(std::string_view header_id) const;

    std::vector<SearchHit> Search(
        std::string_view query,
        std::string_view active_workbench = "",
        std::size_t limit = 20
    ) const;

    std::vector<CommandRecord> List(
        std::string_view workbench_id,
        std::size_t limit,
        std::size_t offset,
        std::size_t* out_total = nullptr
    ) const;

    std::vector<CatalogShortcutRecord> ListShortcuts(
        std::string_view source = "all",
        std::size_t limit = 500,
        std::size_t offset = 0,
        std::size_t* out_total = nullptr,
        std::size_t* out_user_count = nullptr,
        std::size_t* out_default_count = nullptr
    ) const;

    CatalogStatus GetStatus() const;

private:
    ScanProgressSnapshot BuildScanStatusLocked() const;
    void ReportScanPhase(std::string phase);

    std::string db_path_;
    mutable std::mutex mutex_;
    sqlite3* db_ = nullptr;
    bool open_ = false;

    mutable std::mutex scan_state_mutex_;
    std::thread scan_thread_;
    std::atomic<bool> scan_running_{false};
    std::atomic<std::size_t> scan_files_scanned_{0};
    std::atomic<std::size_t> scan_files_total_{0};
    std::uint64_t scan_job_id_ = 0;
    std::string scan_state_ = "idle";
    std::string scan_phase_ = "idle";
    std::chrono::steady_clock::time_point scan_start_steady_{};
    std::optional<ScanStats> scan_last_result_;
    std::string scan_last_error_;
};

// Registers catalog.status/scan/scan_start/scan_status/search/get/list.
void RegisterCatalogRpcMethods(rpc::JsonRpcDispatcher& dispatcher, CommandCatalog& catalog);

} // namespace uclc::catia
