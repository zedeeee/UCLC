#include "command_catalog.hpp"

#include <algorithm>
#include <cctype>
#include <chrono>
#include <cstdint>
#include <ctime>
#include <filesystem>
#include <fstream>
#include <limits>
#include <map>
#include <set>
#include <string>
#include <string_view>
#include <system_error>
#include <tuple>
#include <utility>
#include <vector>

#include <windows.h>
#include <tlhelp32.h>

#include "sqlite3.h"
#include "yyjson.h"

namespace uclc::catia {

namespace {

constexpr std::size_t kMaxTextFileBytes = 64u * 1024u * 1024u;
constexpr int kMaxEnvExpansionDepth = 16;

constexpr const char* kLayerCatNls = "catnls";
constexpr const char* kLayerCatRsc = "catrsc";
constexpr const char* kLayerDic = "dic";
constexpr const char* kLayerDll = "dll";

constexpr int kPriorityCatNls = 4;
constexpr int kPriorityCatRsc = 3;
constexpr int kPriorityDic = 2;
constexpr int kPriorityDll = 1;

constexpr double kConfidenceCatNls = 0.95;
constexpr double kConfidenceCatRsc = 0.85;
constexpr double kConfidenceDic = 0.6;
constexpr double kConfidenceDll = 0.4;

constexpr const char* kSchemaVersion = "2";

constexpr const char* kCommandSelectCols =
    "c.header_id, c.title_en, c.title_zh, c.short_help_en, c.short_help_zh, "
    "c.icon_name, c.workbench_id, c.accelerator, c.source_layer, "
    "CASE WHEN c.source_file_name <> '' THEN COALESCE(sd.dir_path, '') || c.source_file_name "
    "ELSE c.source_file END, "
    "c.confidence, "
    "CASE WHEN c.icon_file <> '' THEN "
    "CASE WHEN COALESCE(idir.dir_path, '') <> '' THEN idir.dir_path || '/' || c.icon_file "
    "ELSE c.icon_file END ELSE '' END";

constexpr const char* kCommandJoins =
    " LEFT JOIN source_dirs sd ON sd.id = c.source_dir_id"
    " LEFT JOIN icon_dirs idir ON idir.id = c.icon_dir_id";

constexpr const char* kSchemaSql =
    "CREATE TABLE IF NOT EXISTS catalog_meta ("
    "  key TEXT PRIMARY KEY,"
    "  value TEXT NOT NULL"
    ");"
    "CREATE TABLE IF NOT EXISTS catalog_files ("
    "  path TEXT PRIMARY KEY,"
    "  mtime_ns INTEGER NOT NULL,"
    "  size INTEGER NOT NULL"
    ");"
    "CREATE TABLE IF NOT EXISTS icon_dirs ("
    "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
    "  dir_path TEXT NOT NULL UNIQUE"
    ");"
    "CREATE TABLE IF NOT EXISTS source_dirs ("
    "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
    "  dir_path TEXT NOT NULL UNIQUE"
    ");"
    "CREATE TABLE IF NOT EXISTS commands ("
    "  header_id TEXT PRIMARY KEY,"
    "  title_en TEXT NOT NULL DEFAULT '',"
    "  title_zh TEXT NOT NULL DEFAULT '',"
    "  short_help_en TEXT NOT NULL DEFAULT '',"
    "  short_help_zh TEXT NOT NULL DEFAULT '',"
    "  icon_name TEXT NOT NULL DEFAULT '',"
    "  icon_dir_id INTEGER NOT NULL DEFAULT 0,"
    "  icon_file TEXT NOT NULL DEFAULT '',"
    "  workbench_id TEXT NOT NULL DEFAULT '',"
    "  accelerator TEXT NOT NULL DEFAULT '',"
    "  source_layer TEXT NOT NULL DEFAULT '',"
    "  source_file TEXT NOT NULL DEFAULT '',"
    "  source_dir_id INTEGER NOT NULL DEFAULT 0,"
    "  source_file_name TEXT NOT NULL DEFAULT '',"
    "  confidence REAL NOT NULL DEFAULT 0.0"
    ");"
    "CREATE TABLE IF NOT EXISTS command_aliases ("
    "  header_id TEXT NOT NULL,"
    "  alias TEXT NOT NULL,"
    "  PRIMARY KEY (header_id, alias),"
    "  FOREIGN KEY (header_id) REFERENCES commands(header_id) ON DELETE CASCADE"
    ");"
    "CREATE TABLE IF NOT EXISTS user_shortcuts ("
    "  header_id TEXT NOT NULL,"
    "  accelerator TEXT NOT NULL,"
    "  source_file TEXT NOT NULL DEFAULT '',"
    "  PRIMARY KEY (header_id, accelerator, source_file)"
    ");"
    "CREATE VIRTUAL TABLE IF NOT EXISTS commands_fts USING fts5("
    "  header_id, title_en, title_zh, short_help_en, short_help_zh, aliases, workbench_id, tokenize='trigram'"
    ");"
    "INSERT OR IGNORE INTO icon_dirs(id, dir_path) VALUES(0, '');"
    "INSERT OR IGNORE INTO source_dirs(id, dir_path) VALUES(0, '');"
    "INSERT INTO catalog_meta(key, value) VALUES('schema_version', '2')"
    " ON CONFLICT(key) DO UPDATE SET value = excluded.value;";

constexpr const char* kInsertCommandSql =
    "INSERT INTO commands(header_id, title_en, title_zh, short_help_en, short_help_zh, icon_name, "
    "  workbench_id, accelerator, source_layer, source_file, confidence, icon_dir_id, icon_file, "
    "  source_dir_id, source_file_name)"
    " VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
    " ON CONFLICT(header_id) DO UPDATE SET"
    " title_en = CASE WHEN excluded.title_en <> '' THEN excluded.title_en ELSE commands.title_en END,"
    " title_zh = CASE WHEN excluded.title_zh <> '' THEN excluded.title_zh ELSE commands.title_zh END,"
    " short_help_en = CASE WHEN excluded.short_help_en <> '' THEN excluded.short_help_en ELSE commands.short_help_en END,"
    " short_help_zh = CASE WHEN excluded.short_help_zh <> '' THEN excluded.short_help_zh ELSE commands.short_help_zh END,"
    " icon_name = CASE WHEN excluded.icon_name <> '' THEN excluded.icon_name ELSE commands.icon_name END,"
    " workbench_id = CASE WHEN excluded.workbench_id <> '' THEN excluded.workbench_id ELSE commands.workbench_id END,"
    " accelerator = CASE WHEN excluded.accelerator <> '' THEN excluded.accelerator ELSE commands.accelerator END,"
    " confidence = MAX(commands.confidence, excluded.confidence),"
    " source_layer = CASE WHEN excluded.confidence >= commands.confidence THEN excluded.source_layer ELSE commands.source_layer END,"
    " source_file = CASE WHEN excluded.confidence >= commands.confidence THEN excluded.source_file ELSE commands.source_file END,"
    " icon_file = CASE WHEN excluded.icon_file <> '' AND excluded.confidence >= commands.confidence THEN excluded.icon_file ELSE commands.icon_file END,"
    " icon_dir_id = CASE WHEN excluded.icon_file <> '' AND excluded.confidence >= commands.confidence THEN excluded.icon_dir_id ELSE commands.icon_dir_id END,"
    " source_file_name = CASE WHEN excluded.source_file_name <> '' AND excluded.confidence >= commands.confidence THEN excluded.source_file_name ELSE commands.source_file_name END,"
    " source_dir_id = CASE WHEN excluded.source_file_name <> '' AND excluded.confidence >= commands.confidence THEN excluded.source_dir_id ELSE commands.source_dir_id END;";

constexpr const char* kInsertAliasSql =
    "INSERT OR IGNORE INTO command_aliases(header_id, alias) VALUES(?, ?);";

constexpr const char* kInsertShortcutSql =
    "INSERT OR IGNORE INTO user_shortcuts(header_id, accelerator, source_file) VALUES(?, ?, ?);";

constexpr const char* kRebuildFtsSql =
    "DELETE FROM commands_fts;"
    "INSERT INTO commands_fts(header_id, title_en, title_zh, short_help_en, short_help_zh, aliases, workbench_id)"
    " SELECT c.header_id, c.title_en, c.title_zh, c.short_help_en, c.short_help_zh,"
    " COALESCE((SELECT group_concat(a.alias, ' ') FROM command_aliases a WHERE a.header_id = c.header_id), ''),"
    " c.workbench_id FROM commands c;";

constexpr const char* kUpsertMetaSql =
    "INSERT INTO catalog_meta(key, value) VALUES(?, ?)"
    " ON CONFLICT(key) DO UPDATE SET value = excluded.value;";

void SetError(std::string* out_error, std::string message) {
    if (out_error != nullptr) {
        *out_error = std::move(message);
    }
}

bool IsAsciiSpace(char ch) noexcept {
    return ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' || ch == '\f' || ch == '\v';
}

std::string_view TrimAsciiWs(std::string_view s) noexcept {
    while (!s.empty() && IsAsciiSpace(s.front())) {
        s.remove_prefix(1);
    }
    while (!s.empty() && IsAsciiSpace(s.back())) {
        s.remove_suffix(1);
    }
    return s;
}

std::string TrimCopy(std::string_view s) {
    return std::string(TrimAsciiWs(s));
}

std::string ToLowerAscii(std::string_view s) {
    std::string out;
    out.reserve(s.size());
    for (char ch : s) {
        if (ch >= 'A' && ch <= 'Z') {
            out.push_back(static_cast<char>(ch - 'A' + 'a'));
        } else {
            out.push_back(ch);
        }
    }
    return out;
}

std::string ToUpperAscii(std::string_view s) {
    std::string out;
    out.reserve(s.size());
    for (char ch : s) {
        if (ch >= 'a' && ch <= 'z') {
            out.push_back(static_cast<char>(ch - 'a' + 'A'));
        } else {
            out.push_back(ch);
        }
    }
    return out;
}

bool EndsWith(std::string_view s, std::string_view suffix) noexcept {
    return s.size() >= suffix.size() && s.ends_with(suffix);
}

bool StartsWithAscii(std::string_view s, std::string_view prefix) noexcept {
    if (prefix.size() > s.size()) {
        return false;
    }
    for (std::size_t i = 0; i < prefix.size(); ++i) {
        char a = s[i];
        char b = prefix[i];
        if (a >= 'A' && a <= 'Z') {
            a = static_cast<char>(a - 'A' + 'a');
        }
        if (b >= 'A' && b <= 'Z') {
            b = static_cast<char>(b - 'A' + 'a');
        }
        if (a != b) {
            return false;
        }
    }
    return true;
}

bool IEqualsAscii(std::string_view a, std::string_view b) noexcept {
    return a.size() == b.size() && StartsWithAscii(a, b);
}

bool IsGeneralWorkbench(std::string_view wb) noexcept {
    return IEqualsAscii(wb, "CATAfrGeneralWks") || IEqualsAscii(wb, "CATAfrGeneral");
}

bool Utf8ToWide(std::string_view utf8, std::wstring& out) {
    out.clear();
    if (utf8.empty()) {
        return true;
    }
    if (utf8.size() > static_cast<std::size_t>(std::numeric_limits<int>::max())) {
        return false;
    }
    const int needed = MultiByteToWideChar(
        CP_UTF8,
        MB_ERR_INVALID_CHARS,
        utf8.data(),
        static_cast<int>(utf8.size()),
        nullptr,
        0
    );
    if (needed <= 0) {
        return false;
    }
    out.resize(static_cast<std::size_t>(needed));
    const int written = MultiByteToWideChar(
        CP_UTF8,
        MB_ERR_INVALID_CHARS,
        utf8.data(),
        static_cast<int>(utf8.size()),
        out.data(),
        needed
    );
    if (written != needed) {
        out.clear();
        return false;
    }
    return true;
}

std::string WideToUtf8(std::wstring_view wide) {
    if (wide.empty()) {
        return {};
    }
    if (wide.size() > static_cast<std::size_t>(std::numeric_limits<int>::max())) {
        return {};
    }
    const int needed = WideCharToMultiByte(
        CP_UTF8,
        0,
        wide.data(),
        static_cast<int>(wide.size()),
        nullptr,
        0,
        nullptr,
        nullptr
    );
    if (needed <= 0) {
        return {};
    }
    std::string out(static_cast<std::size_t>(needed), '\0');
    const int written = WideCharToMultiByte(
        CP_UTF8,
        0,
        wide.data(),
        static_cast<int>(wide.size()),
        out.data(),
        needed,
        nullptr,
        nullptr
    );
    if (written != needed) {
        return {};
    }
    return out;
}

std::filesystem::path PathFromUtf8(std::string_view utf8) {
    std::wstring wide;
    if (!Utf8ToWide(utf8, wide) || wide.empty()) {
        return {};
    }
    return std::filesystem::path(wide);
}

bool ConvertWithCodePage(UINT code_page, DWORD flags, std::string_view raw, std::string& out) {
    out.clear();
    if (raw.empty()) {
        return true;
    }
    if (raw.size() > static_cast<std::size_t>(std::numeric_limits<int>::max())) {
        return false;
    }
    const int needed = MultiByteToWideChar(
        code_page,
        flags,
        raw.data(),
        static_cast<int>(raw.size()),
        nullptr,
        0
    );
    if (needed <= 0) {
        return false;
    }
    std::wstring wide(static_cast<std::size_t>(needed), L'\0');
    const int written = MultiByteToWideChar(
        code_page,
        flags,
        raw.data(),
        static_cast<int>(raw.size()),
        wide.data(),
        needed
    );
    if (written != needed) {
        return false;
    }
    out = WideToUtf8(wide);
    return true;
}

bool IsPrintableAsciiByte(std::uint8_t value) noexcept {
    return value >= 0x20u && value <= 0x7Eu;
}

bool IsHeaderChar(char ch) noexcept {
    const unsigned char uc = static_cast<unsigned char>(ch);
    const bool alnum = (uc >= 'A' && uc <= 'Z') ||
                       (uc >= 'a' && uc <= 'z') ||
                       (uc >= '0' && uc <= '9');
    return alnum || ch == '_' || ch == '-' || ch == '.';
}

bool LooksLikeCatiaHeader(std::string_view s) noexcept {
    if (s.size() < 6u || s.size() > 80u) {
        return false;
    }
    for (char ch : s) {
        if (!IsHeaderChar(ch)) {
            return false;
        }
    }
    if (s.starts_with("CAT") && s.ends_with("Hdr")) {
        return true;
    }
    if (s.ends_with("CmdHdr")) {
        return true;
    }
    if (s.ends_with("CommandHeader")) {
        return true;
    }
    return false;
}

bool IsShortcutToken(std::string_view token) {
    const std::string_view s = TrimAsciiWs(token);
    if (s.empty() || s.size() > 64u) {
        return false;
    }
    const std::string lower = ToLowerAscii(s);
    if (lower.size() >= 2u && lower[0] == 'f') {
        bool all_digits = true;
        for (std::size_t i = 1; i < lower.size(); ++i) {
            if (lower[i] < '0' || lower[i] > '9') {
                all_digits = false;
                break;
            }
        }
        if (all_digits) {
            int number = 0;
            for (std::size_t i = 1; i < lower.size(); ++i) {
                number = number * 10 + (lower[i] - '0');
            }
            if (number >= 1 && number <= 12) {
                return true;
            }
        }
    }
    const bool has_modifier = lower.rfind("ctrl+", 0) == 0 ||
                              lower.rfind("alt+", 0) == 0 ||
                              lower.rfind("shift+", 0) == 0 ||
                              lower.rfind("control+", 0) == 0;
    if (has_modifier) {
        return s.back() != '+';
    }
    return false;
}

std::string_view StripCatalogPrefix(std::string_view raw) {
    const std::size_t dot = raw.rfind('.');
    if (dot != std::string_view::npos && dot + 1u < raw.size()) {
        return raw.substr(dot + 1u);
    }
    return raw;
}

bool StripKeySuffix(std::string_view key, std::string_view suffix, std::string& out_header) {
    if (key.size() <= suffix.size()) {
        return false;
    }
    if (!key.ends_with(suffix)) {
        return false;
    }
    const std::string_view stripped = StripCatalogPrefix(key.substr(0, key.size() - suffix.size()));
    out_header.assign(stripped.data(), stripped.size());
    return !out_header.empty();
}

std::string EscapeLike(std::string_view s) {
    std::string out;
    out.reserve(s.size() + 4u);
    for (char ch : s) {
        if (ch == '\\' || ch == '%' || ch == '_') {
            out.push_back('\\');
        }
        out.push_back(ch);
    }
    return out;
}

std::string NowUtcIso8601() {
    const std::time_t now = std::time(nullptr);
    std::tm tm_value{};
#if defined(_WIN32)
    gmtime_s(&tm_value, &now);
#else
    gmtime_r(&now, &tm_value);
#endif
    char buffer[32] = {};
    if (std::strftime(buffer, sizeof(buffer), "%Y-%m-%dT%H:%M:%SZ", &tm_value) == 0u) {
        return {};
    }
    return std::string(buffer);
}

// ---------------------------------------------------------------------------
// SQLite helpers
// ---------------------------------------------------------------------------

class SqliteStmt {
public:
    SqliteStmt() = default;
    ~SqliteStmt() { Reset(); }

    SqliteStmt(const SqliteStmt&) = delete;
    SqliteStmt& operator=(const SqliteStmt&) = delete;

    bool Prepare(sqlite3* db, const char* sql, std::string* out_error = nullptr) {
        Reset();
        const int rc = sqlite3_prepare_v2(db, sql, -1, &stmt_, nullptr);
        if (rc != SQLITE_OK) {
            if (out_error != nullptr) {
                *out_error = sqlite3_errmsg(db);
            }
            return false;
        }
        return true;
    }

    sqlite3_stmt* get() const noexcept { return stmt_; }

    void Reset() noexcept {
        if (stmt_ != nullptr) {
            sqlite3_finalize(stmt_);
            stmt_ = nullptr;
        }
    }

private:
    sqlite3_stmt* stmt_ = nullptr;
};

void BindText(sqlite3_stmt* stmt, int index, std::string_view value) {
    static const char kEmpty[] = "";
    const char* data = value.data() != nullptr ? value.data() : kEmpty;
    sqlite3_bind_text(stmt, index, data, static_cast<int>(value.size()), SQLITE_TRANSIENT);
}

std::string ColText(sqlite3_stmt* stmt, int column) {
    const unsigned char* text = sqlite3_column_text(stmt, column);
    if (text == nullptr) {
        return {};
    }
    const int bytes = sqlite3_column_bytes(stmt, column);
    if (bytes <= 0) {
        return {};
    }
    return std::string(reinterpret_cast<const char*>(text), static_cast<std::size_t>(bytes));
}

CommandRecord ReadCommandRow(sqlite3_stmt* stmt) {
    CommandRecord rec;
    rec.header_id = ColText(stmt, 0);
    rec.title_en = ColText(stmt, 1);
    rec.title_zh = ColText(stmt, 2);
    rec.short_help_en = ColText(stmt, 3);
    rec.short_help_zh = ColText(stmt, 4);
    rec.icon_name = ColText(stmt, 5);
    rec.workbench_id = ColText(stmt, 6);
    rec.accelerator = ColText(stmt, 7);
    rec.source_layer = ColText(stmt, 8);
    rec.source_file = ColText(stmt, 9);
    rec.confidence = sqlite3_column_double(stmt, 10);
    rec.icon_path = ColText(stmt, 11);
    return rec;
}

bool ExecSql(sqlite3* db, const char* sql, std::string* out_error = nullptr) {
    char* error_message = nullptr;
    const int rc = sqlite3_exec(db, sql, nullptr, nullptr, &error_message);
    if (rc != SQLITE_OK) {
        if (out_error != nullptr) {
            *out_error = error_message != nullptr ? std::string(error_message) : std::string(sqlite3_errmsg(db));
        }
        if (error_message != nullptr) {
            sqlite3_free(error_message);
        }
        return false;
    }
    if (error_message != nullptr) {
        sqlite3_free(error_message);
    }
    return true;
}

std::size_t QueryCount(sqlite3* db, const char* sql) {
    SqliteStmt stmt;
    if (!stmt.Prepare(db, sql)) {
        return 0;
    }
    if (sqlite3_step(stmt.get()) != SQLITE_ROW) {
        return 0;
    }
    const sqlite3_int64 value = sqlite3_column_int64(stmt.get(), 0);
    return value > 0 ? static_cast<std::size_t>(value) : 0u;
}

std::string QueryMeta(sqlite3* db, std::string_view key) {
    SqliteStmt stmt;
    if (!stmt.Prepare(db, "SELECT value FROM catalog_meta WHERE key = ? LIMIT 1;")) {
        return {};
    }
    BindText(stmt.get(), 1, key);
    if (sqlite3_step(stmt.get()) != SQLITE_ROW) {
        return {};
    }
    return ColText(stmt.get(), 0);
}

bool TableExists(sqlite3* db, const char* table_name) {
    SqliteStmt stmt;
    if (!stmt.Prepare(db, "SELECT 1 FROM sqlite_master WHERE type='table' AND name=? LIMIT 1;")) {
        return false;
    }
    BindText(stmt.get(), 1, table_name);
    return sqlite3_step(stmt.get()) == SQLITE_ROW;
}

bool TableHasColumn(sqlite3* db, const char* table_name, const char* column_name) {
    const std::string sql = std::string("PRAGMA table_info(") + table_name + ");";
    SqliteStmt stmt;
    if (!stmt.Prepare(db, sql.c_str())) {
        return false;
    }
    while (sqlite3_step(stmt.get()) == SQLITE_ROW) {
        if (ColText(stmt.get(), 1) == column_name) {
            return true;
        }
    }
    return false;
}

bool CatalogSchemaNeedsMigration(sqlite3* db) {
    if (!TableExists(db, "catalog_meta")) {
        return false;
    }
    if (!TableExists(db, "icon_dirs") || !TableExists(db, "source_dirs")) {
        return true;
    }
    if (!TableHasColumn(db, "commands", "icon_dir_id") ||
        !TableHasColumn(db, "commands", "icon_file") ||
        !TableHasColumn(db, "commands", "source_dir_id") ||
        !TableHasColumn(db, "commands", "source_file_name")) {
        return true;
    }
    return QueryMeta(db, "schema_version") != kSchemaVersion;
}

bool WriteMeta(sqlite3_stmt* stmt, std::string_view key, std::string_view value) {
    sqlite3_reset(stmt);
    sqlite3_clear_bindings(stmt);
    BindText(stmt, 1, key);
    BindText(stmt, 2, value);
    return sqlite3_step(stmt) == SQLITE_DONE;
}

std::vector<std::string> FetchAliases(sqlite3* db, std::string_view header_id) {
    std::vector<std::string> aliases;
    SqliteStmt stmt;
    if (!stmt.Prepare(db, "SELECT alias FROM command_aliases WHERE header_id = ? ORDER BY alias;")) {
        return aliases;
    }
    BindText(stmt.get(), 1, header_id);
    while (sqlite3_step(stmt.get()) == SQLITE_ROW) {
        aliases.push_back(ColText(stmt.get(), 0));
    }
    return aliases;
}

// ---------------------------------------------------------------------------
// File & aggregation helpers
// ---------------------------------------------------------------------------

bool ReadFileBytes(
    const std::string& utf8_path,
    std::size_t max_bytes,
    std::vector<std::uint8_t>& out,
    std::string* out_error
) {
    out.clear();
    std::wstring wide_path;
    if (!Utf8ToWide(utf8_path, wide_path)) {
        if (out_error != nullptr) {
            *out_error = "invalid UTF-8 path";
        }
        return false;
    }
    std::ifstream in(std::filesystem::path(wide_path), std::ios::binary);
    if (!in.is_open()) {
        if (out_error != nullptr) {
            *out_error = "failed to open file";
        }
        return false;
    }
    in.seekg(0, std::ios::end);
    const std::streamoff end_pos = in.tellg();
    if (end_pos < 0) {
        if (out_error != nullptr) {
            *out_error = "failed to determine file size";
        }
        return false;
    }
    const std::uint64_t file_size = static_cast<std::uint64_t>(end_pos);
    if (file_size > static_cast<std::uint64_t>(max_bytes)) {
        if (out_error != nullptr) {
            *out_error = "file exceeds size limit";
        }
        return false;
    }
    in.seekg(0, std::ios::beg);
    out.resize(static_cast<std::size_t>(file_size));
    if (!out.empty()) {
        in.read(reinterpret_cast<char*>(out.data()), static_cast<std::streamsize>(out.size()));
        if (!in) {
            if (out_error != nullptr) {
                *out_error = "failed to read file";
            }
            out.clear();
            return false;
        }
    }
    return true;
}

std::vector<std::string> SplitPathComponents(const std::string& path) {
    std::vector<std::string> components;
    std::size_t start = 0;
    for (std::size_t i = 0; i <= path.size(); ++i) {
        if (i == path.size() || path[i] == '/' || path[i] == '\\') {
            if (i > start) {
                components.push_back(path.substr(start, i - start));
            }
            start = i + 1;
        }
    }
    return components;
}

std::string FileNameFromPath(const std::string& path) {
    const std::size_t slash = path.find_last_of("/\\");
    return slash == std::string::npos ? path : path.substr(slash + 1);
}

void SplitSourcePath(const std::string& path, std::string& out_dir, std::string& out_name) {
    const std::size_t slash = path.find_last_of("/\\");
    if (slash == std::string::npos) {
        out_dir.clear();
        out_name = path;
    } else {
        out_dir = path.substr(0, slash + 1u);
        out_name = path.substr(slash + 1u);
    }
}

bool PathHasComponent(std::string_view path, std::string_view target_lower) {
    std::size_t pos = 0;
    while (pos < path.size()) {
        const std::size_t sep = path.find_first_of("/\\", pos);
        const std::size_t end = sep == std::string_view::npos ? path.size() : sep;
        if (end > pos && IEqualsAscii(path.substr(pos, end - pos), target_lower)) {
            return true;
        }
        if (sep == std::string_view::npos) {
            break;
        }
        pos = sep + 1u;
    }
    return false;
}

std::string IconLookupKey(std::string_view raw) {
    const std::string_view trimmed = TrimAsciiWs(raw);
    const std::size_t slash = trimmed.find_last_of("/\\");
    std::string_view name = slash == std::string_view::npos ? trimmed : trimmed.substr(slash + 1u);
    const std::size_t dot = name.find_last_of('.');
    if (dot != std::string_view::npos && dot > 0u) {
        name = name.substr(0u, dot);
    }
    return ToLowerAscii(name);
}

bool IsChineseDirPath(const std::string& utf8_path) {
    const std::vector<std::string> components = SplitPathComponents(utf8_path);
    if (components.size() < 2u) {
        return false;
    }
    for (std::size_t i = 0; i + 1u < components.size(); ++i) {
        const std::string lower = ToLowerAscii(components[i]);
        if (lower == "zh" || lower == "chs" || lower == "zh-cn" || lower == "zh_cn" ||
            lower == "zh-tw" || lower == "zh_tw" || lower == "zh-hk" || lower == "zh_hk" ||
            lower.find("chinese") != std::string::npos) {
            return true;
        }
    }
    return false;
}

bool IsSkippedLanguageSubdir(std::string_view dir_name) {
    const std::string lower = ToLowerAscii(dir_name);
    return lower == "french" ||
           lower == "german" ||
           lower == "italian" ||
           lower == "japanese" ||
           lower == "korean" ||
           lower == "russian" ||
           lower == "czech" ||
           lower == "polish" ||
           lower == "spanish" ||
           lower == "portuguese" ||
           lower == "brazilian_portuguese" ||
           lower == "traditional_chinese" ||
           lower == "hungarian" ||
           lower == "swedish" ||
           lower == "turkish" ||
           lower == "dutch" ||
           lower == "norwegian" ||
           lower == "finnish" ||
           lower == "danish";
}

std::string WorkbenchFromPath(const std::string& utf8_path) {
    std::string stem = FileNameFromPath(utf8_path);
    const std::size_t dot = stem.find_last_of('.');
    if (dot != std::string::npos) {
        stem.resize(dot);
    }
    std::string lower = ToLowerAscii(stem);
    if (lower.size() > 5u && lower.ends_with("alias")) {
        stem.resize(stem.size() - 5u);
        while (!stem.empty() && (stem.back() == '_' || stem.back() == '-' || stem.back() == ' ')) {
            stem.pop_back();
        }
        lower = ToLowerAscii(stem);
    }
    if (stem.empty() || lower == "catia" || lower == "msgcatalog" || lower == "resources") {
        return {};
    }
    return stem;
}

bool IsCodeBinDllPath(const std::string& utf8_path) {
    const std::vector<std::string> components = SplitPathComponents(utf8_path);
    if (components.size() < 3u) {
        return false;
    }
    const std::string& parent = components[components.size() - 2u];
    const std::string& grandparent = components[components.size() - 3u];
    return ToLowerAscii(parent) == "bin" && ToLowerAscii(grandparent) == "code";
}

struct AggregatedCommand {
    CommandRecord rec;
    int priority = 0;
    std::set<std::string> aliases;
};

using AggMap = std::map<std::string, AggregatedCommand>;

AggregatedCommand& TouchCommand(
    AggMap& agg,
    const std::string& header_id,
    const char* layer,
    double confidence,
    const std::string& source_file,
    const std::string& workbench_id,
    int priority,
    int& out_prev_priority
) {
    const auto it = agg.find(header_id);
    if (it == agg.end()) {
        AggregatedCommand item;
        item.rec.header_id = header_id;
        item.rec.source_layer = layer;
        item.rec.source_file = source_file;
        item.rec.confidence = confidence;
        item.rec.workbench_id = workbench_id;
        item.priority = priority;
        out_prev_priority = 0;
        const auto inserted = agg.emplace(header_id, std::move(item));
        return inserted.first->second;
    }
    AggregatedCommand& item = it->second;
    out_prev_priority = item.priority;
    if (item.rec.workbench_id.empty() && !workbench_id.empty()) {
        item.rec.workbench_id = workbench_id;
    }
    if (priority > item.priority) {
        item.rec.source_layer = layer;
        item.rec.source_file = source_file;
        item.priority = priority;
    } else if (item.rec.source_file.empty() && !source_file.empty()) {
        item.rec.source_file = source_file;
    }
    if (confidence > item.rec.confidence) {
        item.rec.confidence = confidence;
    }
    return item;
}

void SetField(
    std::string& field,
    const std::string& value,
    int priority,
    int prev_priority,
    bool force = false
) {
    if (value.empty()) {
        return;
    }
    if (field.empty() || priority > prev_priority || (force && priority >= prev_priority)) {
        field = value;
    }
}

void ApplyCatalogEntries(
    AggMap& agg,
    std::string_view text,
    bool is_chinese,
    const std::string& source_file,
    const std::string& workbench_id,
    const char* layer,
    double confidence,
    int priority,
    bool is_alias_file
) {
    const std::vector<CatKvEntry> entries = ParseCatKvText(text);
    for (const CatKvEntry& entry : entries) {
        std::string header;
        if (StripKeySuffix(entry.key, ".Icon.Normal", header)) {
            int prev = 0;
            AggregatedCommand& item = TouchCommand(agg, header, layer, confidence, source_file, workbench_id, priority, prev);
            SetField(item.rec.icon_name, entry.value, priority, prev);
        } else if (StripKeySuffix(entry.key, ".Title", header)) {
            int prev = 0;
            AggregatedCommand& item = TouchCommand(agg, header, layer, confidence, source_file, workbench_id, priority, prev);
            if (is_chinese) {
                SetField(item.rec.title_zh, entry.value, priority, prev);
            } else {
                SetField(item.rec.title_en, entry.value, priority, prev);
            }
        } else if (StripKeySuffix(entry.key, ".ShortHelp", header)) {
            int prev = 0;
            AggregatedCommand& item = TouchCommand(agg, header, layer, confidence, source_file, workbench_id, priority, prev);
            if (is_chinese) {
                SetField(item.rec.short_help_zh, entry.value, priority, prev, true);
            } else {
                SetField(item.rec.short_help_en, entry.value, priority, prev, true);
            }
        } else if (StripKeySuffix(entry.key, ".LongHelp", header) || StripKeySuffix(entry.key, ".Help", header)) {
            int prev = 0;
            AggregatedCommand& item = TouchCommand(agg, header, layer, confidence, source_file, workbench_id, priority, prev);
            if (is_chinese) {
                SetField(item.rec.short_help_zh, entry.value, priority, prev);
            } else {
                SetField(item.rec.short_help_en, entry.value, priority, prev);
            }
        } else if (StripKeySuffix(entry.key, ".Accelerator", header)) {
            int prev = 0;
            AggregatedCommand& item = TouchCommand(agg, header, layer, confidence, source_file, workbench_id, priority, prev);
            SetField(item.rec.accelerator, entry.value, priority, prev);
        } else if (StripKeySuffix(entry.key, ".Alias", header)) {
            const std::string alias = TrimCopy(entry.value);
            if (!alias.empty()) {
                int prev = 0;
                AggregatedCommand& item = TouchCommand(agg, header, layer, confidence, source_file, workbench_id, priority, prev);
                item.aliases.insert(alias);
            }
        } else if (is_alias_file) {
            const std::string_view stripped_key = StripCatalogPrefix(entry.key);
            if (LooksLikeCatiaHeader(stripped_key)) {
                const std::string alias = TrimCopy(entry.value);
                if (!alias.empty()) {
                    int prev = 0;
                    AggregatedCommand& item = TouchCommand(
                        agg,
                        std::string(stripped_key),
                        layer,
                        confidence,
                        source_file,
                        workbench_id,
                        priority,
                        prev
                    );
                    item.aliases.insert(alias);
                }
            }
        }
    }
}

bool TryReadLenString(
    const std::uint8_t* data,
    std::size_t size,
    std::size_t& pos,
    std::size_t width,
    std::string& out
) {
    if (width == 0 || width > 4u || pos + width > size) {
        return false;
    }
    std::uint32_t len = 0;
    for (std::size_t i = 0; i < width; ++i) {
        len |= static_cast<std::uint32_t>(data[pos + i]) << (8u * i);
    }
    if (len == 0u || len > 256u) {
        return false;
    }
    const std::size_t payload_pos = pos + width;
    if (payload_pos + static_cast<std::size_t>(len) > size) {
        return false;
    }
    const std::uint8_t* payload = data + payload_pos;
    const std::size_t byte_len = static_cast<std::size_t>(len);

    bool all_ascii = true;
    for (std::size_t i = 0; i < byte_len; ++i) {
        if (!IsPrintableAsciiByte(payload[i])) {
            all_ascii = false;
            break;
        }
    }
    if (all_ascii) {
        out.assign(reinterpret_cast<const char*>(payload), byte_len);
        pos = payload_pos + byte_len;
        return true;
    }

    if ((byte_len % 2u) == 0u) {
        bool ok = true;
        std::string decoded;
        decoded.reserve(byte_len / 2u);
        for (std::size_t i = 0; i < byte_len; i += 2u) {
            if (payload[i + 1u] != 0u || !IsPrintableAsciiByte(payload[i])) {
                ok = false;
                break;
            }
            decoded.push_back(static_cast<char>(payload[i]));
        }
        if (ok && !decoded.empty()) {
            out = std::move(decoded);
            pos = payload_pos + byte_len;
            return true;
        }
    }
    return false;
}

bool TryReadMarkerRecord(
    const std::uint8_t* data,
    std::size_t size,
    std::size_t& pos,
    std::string& out_header,
    std::string& out_accel
) {
    static const std::size_t kWidths[3] = {2u, 4u, 1u};
    for (std::size_t width : kWidths) {
        std::size_t cursor = pos;
        std::string header;
        std::string accel;
        if (!TryReadLenString(data, size, cursor, width, header)) {
            continue;
        }
        if (!TryReadLenString(data, size, cursor, width, accel)) {
            continue;
        }
        header = TrimCopy(header);
        accel = TrimCopy(accel);
        if (!LooksLikeCatiaHeader(header) || !IsShortcutToken(accel)) {
            continue;
        }
        pos = cursor;
        out_header = std::move(header);
        out_accel = std::move(accel);
        return true;
    }
    return false;
}

// ---------------------------------------------------------------------------
// JSON helpers for RPC
// ---------------------------------------------------------------------------

void AddJsonStr(yyjson_mut_doc* doc, yyjson_mut_val* obj, const char* key, std::string_view value) {
    static const char kEmpty[] = "";
    const char* data = value.data() != nullptr ? value.data() : kEmpty;
    yyjson_mut_obj_add_strncpy(doc, obj, key, data, value.size());
}

yyjson_mut_val* BuildJsonStringArray(yyjson_mut_doc* doc, const std::vector<std::string>& items) {
    yyjson_mut_val* arr = yyjson_mut_arr(doc);
    for (const std::string& item : items) {
        static const char kEmpty[] = "";
        const char* data = item.data() != nullptr ? item.data() : kEmpty;
        yyjson_mut_val* str = yyjson_mut_strncpy(doc, data, item.size());
        yyjson_mut_arr_add_val(arr, str);
    }
    return arr;
}

yyjson_mut_val* BuildCommandJson(yyjson_mut_doc* doc, const CommandRecord& cmd) {
    yyjson_mut_val* obj = yyjson_mut_obj(doc);
    AddJsonStr(doc, obj, "header_id", cmd.header_id);
    AddJsonStr(doc, obj, "title_en", cmd.title_en);
    AddJsonStr(doc, obj, "title_zh", cmd.title_zh);
    AddJsonStr(doc, obj, "short_help_en", cmd.short_help_en);
    AddJsonStr(doc, obj, "short_help_zh", cmd.short_help_zh);
    AddJsonStr(doc, obj, "icon_name", cmd.icon_name);
    AddJsonStr(doc, obj, "icon_path", cmd.icon_path);
    AddJsonStr(doc, obj, "workbench_id", cmd.workbench_id);
    AddJsonStr(doc, obj, "accelerator", cmd.accelerator);
    AddJsonStr(doc, obj, "source_layer", cmd.source_layer);
    AddJsonStr(doc, obj, "source_file", cmd.source_file);
    yyjson_mut_obj_add_val(doc, obj, "confidence", yyjson_mut_real(doc, cmd.confidence));
    yyjson_mut_obj_add_val(doc, obj, "aliases", BuildJsonStringArray(doc, cmd.aliases));
    return obj;
}

yyjson_mut_val* BuildScanResultJson(yyjson_mut_doc* doc, const ScanStats& stats) {
    yyjson_mut_val* obj = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_bool(doc, obj, "ok", true);
    yyjson_mut_obj_add_uint(doc, obj, "files_scanned", static_cast<std::uint64_t>(stats.files_scanned));
    yyjson_mut_obj_add_uint(doc, obj, "commands_total", static_cast<std::uint64_t>(stats.commands_total));
    yyjson_mut_obj_add_uint(doc, obj, "aliases_total", static_cast<std::uint64_t>(stats.aliases_total));
    yyjson_mut_obj_add_uint(doc, obj, "shortcuts_total", static_cast<std::uint64_t>(stats.shortcuts_total));
    yyjson_mut_obj_add_uint(doc, obj, "elapsed_ms", stats.elapsed_ms);
    yyjson_mut_obj_add_bool(doc, obj, "auto_discovered", stats.auto_discovered);
    yyjson_mut_obj_add_bool(doc, obj, "cache_hit", stats.cache_hit);
    yyjson_mut_obj_add_val(doc, obj, "scanned_roots", BuildJsonStringArray(doc, stats.scanned_roots));
    yyjson_mut_obj_add_val(doc, obj, "warnings", BuildJsonStringArray(doc, stats.warnings));
    return obj;
}

void AddScanStatusCommonJson(
    yyjson_mut_doc* doc,
    yyjson_mut_val* obj,
    const ScanProgressSnapshot& status
) {
    yyjson_mut_obj_add_uint(doc, obj, "job_id", status.job_id);
    AddJsonStr(doc, obj, "state", status.state);
    yyjson_mut_obj_add_bool(doc, obj, "running", status.running);
    AddJsonStr(doc, obj, "phase", status.phase);
    yyjson_mut_obj_add_uint(doc, obj, "files_scanned", static_cast<std::uint64_t>(status.files_scanned));
    yyjson_mut_obj_add_uint(doc, obj, "files_total", static_cast<std::uint64_t>(status.files_total));
    yyjson_mut_obj_add_uint(doc, obj, "elapsed_ms", status.elapsed_ms);
    if (status.result.has_value()) {
        yyjson_mut_obj_add_val(doc, obj, "result", BuildScanResultJson(doc, *status.result));
    } else {
        yyjson_mut_obj_add_val(doc, obj, "result", yyjson_mut_null(doc));
    }
    AddJsonStr(doc, obj, "error", status.error);
}

bool IsOptionalParamsValid(yyjson_val* params) noexcept {
    return params == nullptr || yyjson_is_null(params) || yyjson_is_obj(params) || yyjson_is_arr(params);
}

bool ReadOptionalStringArray(
    yyjson_val* params_obj,
    const char* key,
    std::vector<std::string>& out,
    std::string& out_error
) {
    yyjson_val* val = yyjson_obj_get(params_obj, key);
    if (val == nullptr || yyjson_is_null(val)) {
        return true;
    }
    if (!yyjson_is_arr(val)) {
        out_error = std::string("Invalid params: '") + key + "' must be an array of strings";
        return false;
    }
    std::size_t idx = 0;
    std::size_t max = 0;
    yyjson_val* item = nullptr;
    yyjson_arr_foreach(val, idx, max, item) {
        if (!yyjson_is_str(item)) {
            out_error = std::string("Invalid params: '") + key + "' must be an array of strings";
            return false;
        }
        out.emplace_back(yyjson_get_str(item), yyjson_get_len(item));
    }
    return true;
}

bool ReadOptionalBool(
    yyjson_val* params_obj,
    const char* key,
    bool default_value,
    bool& out,
    std::string& out_error
) {
    yyjson_val* val = yyjson_obj_get(params_obj, key);
    if (val == nullptr || yyjson_is_null(val)) {
        out = default_value;
        return true;
    }
    if (!yyjson_is_bool(val)) {
        out_error = std::string("Invalid params: '") + key + "' must be a boolean";
        return false;
    }
    out = yyjson_get_bool(val);
    return true;
}

bool ReadOptionalString(
    yyjson_val* params_obj,
    const char* key,
    std::string& out,
    std::string& out_error
) {
    yyjson_val* val = yyjson_obj_get(params_obj, key);
    if (val == nullptr || yyjson_is_null(val)) {
        out.clear();
        return true;
    }
    if (!yyjson_is_str(val)) {
        out_error = std::string("Invalid params: '") + key + "' must be a string";
        return false;
    }
    out.assign(yyjson_get_str(val), yyjson_get_len(val));
    return true;
}

bool ReadOptionalIntParam(
    yyjson_val* params,
    const char* key,
    std::uint64_t default_value,
    std::uint64_t min_value,
    std::uint64_t max_value,
    std::uint64_t& out,
    std::string& out_error
) {
    out = default_value;
    if (params == nullptr || !yyjson_is_obj(params)) {
        return true;
    }
    yyjson_val* val = yyjson_obj_get(params, key);
    if (val == nullptr || yyjson_is_null(val)) {
        return true;
    }
    if (yyjson_is_uint(val)) {
        out = yyjson_get_uint(val);
    } else if (yyjson_is_sint(val)) {
        const std::int64_t raw = yyjson_get_sint(val);
        out = raw < 0 ? min_value : static_cast<std::uint64_t>(raw);
    } else {
        out_error = std::string("Invalid params: '") + key + "' must be an integer";
        return false;
    }
    if (out < min_value) {
        out = min_value;
    } else if (out > max_value) {
        out = max_value;
    }
    return true;
}

std::string NormalizePathKey(const std::string& utf8_path) {
    std::string norm;
    const std::filesystem::path path = PathFromUtf8(utf8_path);
    if (!path.empty()) {
        norm = WideToUtf8(path.lexically_normal().wstring());
    }
    if (norm.empty()) {
        norm = utf8_path;
    }
    std::replace(norm.begin(), norm.end(), '\\', '/');
    return ToLowerAscii(norm);
}

struct FileFingerprint {
    std::int64_t mtime_ns = 0;
    std::int64_t size = 0;
};

bool StatFileFingerprint(
    const std::string& utf8_path,
    FileFingerprint& out,
    std::string& out_error
) {
    out = FileFingerprint{};
    const std::filesystem::path path = PathFromUtf8(utf8_path);
    if (path.empty()) {
        out_error = "invalid UTF-8 path";
        return false;
    }
    std::error_code ec;
    const std::filesystem::file_status status = std::filesystem::status(path, ec);
    if (ec) {
        out_error = ec.message();
        return false;
    }
    if (!std::filesystem::exists(status)) {
        out_error = "file does not exist";
        return false;
    }
    if (!std::filesystem::is_regular_file(status)) {
        out_error = "not a regular file";
        return false;
    }
    const std::filesystem::file_time_type mtime = std::filesystem::last_write_time(path, ec);
    if (ec) {
        out_error = ec.message();
        return false;
    }
    const std::uintmax_t size = std::filesystem::file_size(path, ec);
    if (ec) {
        out_error = ec.message();
        return false;
    }
    out.mtime_ns = static_cast<std::int64_t>(
        std::chrono::duration_cast<std::chrono::nanoseconds>(mtime.time_since_epoch()).count()
    );
    out.size = static_cast<std::int64_t>(size);
    return true;
}

std::string JoinSignatureList(const std::string& label, std::vector<std::string> values) {
    for (std::string& value : values) {
        value = NormalizePathKey(value);
    }
    std::sort(values.begin(), values.end());
    values.erase(std::unique(values.begin(), values.end()), values.end());
    std::string out = label + "=";
    for (std::size_t i = 0; i < values.size(); ++i) {
        if (i > 0u) {
            out.push_back('\x1f');
        }
        out.append(values[i]);
    }
    out.push_back('\n');
    return out;
}

std::string BuildScanSignature(
    bool scan_dlls,
    std::size_t max_dll_bytes,
    const std::vector<std::string>& install_roots,
    const std::vector<std::string>& msg_catalog_paths,
    const std::vector<std::string>& dict_paths,
    const std::vector<std::string>& settings_dirs,
    const std::vector<std::string>& env_files
) {
    std::string out = "v1\n";
    out += "scan_dlls=";
    out.push_back(scan_dlls ? '1' : '0');
    out.push_back('\n');
    out += "max_dll_bytes=" + std::to_string(static_cast<std::uint64_t>(max_dll_bytes)) + "\n";
    out += JoinSignatureList("install_roots", install_roots);
    out += JoinSignatureList("msg_catalog_paths", msg_catalog_paths);
    out += JoinSignatureList("dict_paths", dict_paths);
    out += JoinSignatureList("settings_dirs", settings_dirs);
    out += JoinSignatureList("env_files", env_files);
    return out;
}

bool CatalogFilesMatchSnapshot(
    sqlite3* db,
    const std::map<std::string, FileFingerprint>& snapshot
) {
    SqliteStmt stmt;
    if (!stmt.Prepare(db, "SELECT path, mtime_ns, size FROM catalog_files;")) {
        return false;
    }
    std::size_t row_count = 0u;
    while (sqlite3_step(stmt.get()) == SQLITE_ROW) {
        ++row_count;
        const std::string path = ColText(stmt.get(), 0);
        const sqlite3_int64 mtime_ns = sqlite3_column_int64(stmt.get(), 1);
        const sqlite3_int64 size = sqlite3_column_int64(stmt.get(), 2);
        const auto it = snapshot.find(path);
        if (it == snapshot.end()) {
            return false;
        }
        if (it->second.mtime_ns != static_cast<std::int64_t>(mtime_ns) ||
            it->second.size != static_cast<std::int64_t>(size)) {
            return false;
        }
    }
    return row_count == snapshot.size();
}

bool ParseScanOptionsFromJson(yyjson_val* params, ScanOptions& opts, std::string& out_error) {
    if (params == nullptr || yyjson_is_null(params)) {
        return true;
    }
    if (!yyjson_is_obj(params)) {
        out_error = "Invalid params: expected JSON object";
        return false;
    }
    if (!ReadOptionalStringArray(params, "install_roots", opts.install_roots, out_error) ||
        !ReadOptionalStringArray(params, "env_files", opts.env_files, out_error) ||
        !ReadOptionalStringArray(params, "settings_dirs", opts.settings_dirs, out_error) ||
        !ReadOptionalBool(params, "auto_discover", true, opts.auto_discover, out_error) ||
        !ReadOptionalBool(params, "full_rebuild", false, opts.full_rebuild, out_error) ||
        !ReadOptionalBool(params, "scan_dlls", true, opts.scan_dlls, out_error)) {
        return false;
    }
    return true;
}

} // namespace

// ---------------------------------------------------------------------------
// Pure helper implementations
// ---------------------------------------------------------------------------

std::string DecodeCatiaTextToUtf8(std::string_view raw_bytes) {
    std::string_view text = raw_bytes;
    bool has_utf8_bom = false;
    if (text.size() >= 3u &&
        static_cast<unsigned char>(text[0]) == 0xEFu &&
        static_cast<unsigned char>(text[1]) == 0xBBu &&
        static_cast<unsigned char>(text[2]) == 0xBFu) {
        text.remove_prefix(3u);
        has_utf8_bom = true;
    }
    if (text.empty()) {
        return {};
    }

    {
        std::wstring wide;
        if (Utf8ToWide(text, wide)) {
            if (has_utf8_bom) {
                return std::string(text);
            }
            const auto is_cjk = [](wchar_t ch) noexcept {
                return (ch >= 0x4E00 && ch <= 0x9FFF) ||
                       (ch >= 0x3400 && ch <= 0x4DBF) ||
                       (ch >= 0x3000 && ch <= 0x303F) ||
                       (ch >= 0xFF00 && ch <= 0xFFEF);
            };
            std::size_t non_ascii = 0;
            std::size_t cjk = 0;
            std::size_t suspicious_2byte = 0;
            for (wchar_t ch : wide) {
                if (ch >= 0x0080) {
                    ++non_ascii;
                }
                if (is_cjk(ch)) {
                    ++cjk;
                }
                if ((ch >= 0x0080 && ch <= 0x009F) ||
                    (ch >= 0x0250 && ch <= 0x052F)) {
                    ++suspicious_2byte;
                }
            }
            if (non_ascii > 0 && cjk == 0 && suspicious_2byte > 0) {
                std::string gbk_utf8;
                if (ConvertWithCodePage(936u, MB_ERR_INVALID_CHARS, text, gbk_utf8)) {
                    std::wstring gbk_wide;
                    if (Utf8ToWide(gbk_utf8, gbk_wide)) {
                        std::size_t gbk_cjk = 0;
                        for (wchar_t ch : gbk_wide) {
                            if (is_cjk(ch)) {
                                ++gbk_cjk;
                            }
                        }
                        if (gbk_cjk > 0) {
                            return gbk_utf8;
                        }
                    }
                }
            }
            return std::string(text);
        }
    }

    std::string out;
    if (ConvertWithCodePage(936u, MB_ERR_INVALID_CHARS, text, out)) {
        return out;
    }
    if (ConvertWithCodePage(932u, MB_ERR_INVALID_CHARS, text, out)) {
        return out;
    }
    if (ConvertWithCodePage(1252u, 0u, text, out)) {
        return out;
    }
    return std::string(text);
}

CatEnvPaths ParseCatEnvText(std::string_view text) {
    CatEnvPaths result;
    std::map<std::string, std::string> raw_env;

    std::size_t pos = 0;
    while (pos <= text.size()) {
        std::size_t line_end = text.find('\n', pos);
        if (line_end == std::string_view::npos) {
            line_end = text.size();
        }
        std::string_view line = text.substr(pos, line_end - pos);
        if (!line.empty() && line.back() == '\r') {
            line.remove_suffix(1u);
        }
        const std::string_view trimmed = TrimAsciiWs(line);
        if (!trimmed.empty() && trimmed.front() != '#' && trimmed.front() != '!') {
            const std::size_t eq = trimmed.find('=');
            if (eq != std::string_view::npos) {
                const std::string key = TrimCopy(trimmed.substr(0, eq));
                std::string value = TrimCopy(trimmed.substr(eq + 1u));
                if (value.size() >= 2u && value.front() == '"' && value.back() == '"') {
                    value = value.substr(1u, value.size() - 2u);
                }
                if (!key.empty()) {
                    raw_env[ToUpperAscii(key)] = std::move(value);
                }
            }
        }
        if (line_end == text.size()) {
            break;
        }
        pos = line_end + 1u;
    }

    auto lookup_env_value = [&](const std::string& name, bool& found) -> std::string {
        found = false;
        const std::string upper_name = ToUpperAscii(name);
        const auto env_it = raw_env.find(upper_name);
        if (env_it != raw_env.end()) {
            found = true;
            return env_it->second;
        }
        std::wstring wide_name;
        if (Utf8ToWide(name, wide_name)) {
            const DWORD needed = GetEnvironmentVariableW(wide_name.c_str(), nullptr, 0);
            if (needed > 0) {
                std::wstring buffer(static_cast<std::size_t>(needed), L'\0');
                const DWORD written = GetEnvironmentVariableW(wide_name.c_str(), buffer.data(), needed);
                if (written > 0 && written < needed) {
                    buffer.resize(static_cast<std::size_t>(written));
                    found = true;
                    return WideToUtf8(buffer);
                }
            }
        }
        return {};
    };

    auto resolve_csidl_token = [&](std::string_view token, std::string& out) -> bool {
        std::string env_name;
        std::string suffix;
        if (IEqualsAscii(token, "CSIDL_APPDATA")) {
            env_name = "APPDATA";
        } else if (IEqualsAscii(token, "CSIDL_LOCAL_APPDATA")) {
            env_name = "LOCALAPPDATA";
        } else if (IEqualsAscii(token, "CSIDL_COMMON_APPDATA")) {
            env_name = "ProgramData";
        } else if (IEqualsAscii(token, "CSIDL_PERSONAL")) {
            env_name = "USERPROFILE";
            suffix = "\\Documents";
        } else {
            return false;
        }
        bool found = false;
        const std::string base = lookup_env_value(env_name, found);
        if (!found || base.empty()) {
            return false;
        }
        out = base + suffix;
        return true;
    };

    auto expand = [&](auto&& self, std::string_view value, int depth) -> std::string {
        if (depth >= kMaxEnvExpansionDepth) {
            return std::string(value);
        }
        std::string out;
        std::size_t i = 0;
        while (i < value.size()) {
            if (value[i] != '%') {
                const bool at_segment_start =
                    i == 0u || value[i - 1u] == '\\' || value[i - 1u] == '/' ||
                    value[i - 1u] == ';' || value[i - 1u] == ' ' || value[i - 1u] == '\t';
                if (at_segment_start && StartsWithAscii(value.substr(i), "CSIDL_")) {
                    std::size_t token_end = i;
                    while (token_end < value.size()) {
                        const char c = value[token_end];
                        const bool ok = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
                                        (c >= '0' && c <= '9') || c == '_';
                        if (!ok) {
                            break;
                        }
                        ++token_end;
                    }
                    const bool boundary_ok =
                        token_end == value.size() ||
                        value[token_end] == '\\' || value[token_end] == '/' ||
                        value[token_end] == ';' || value[token_end] == '"';
                    std::string replacement;
                    if (boundary_ok &&
                        resolve_csidl_token(value.substr(i, token_end - i), replacement)) {
                        out.append(self(self, replacement, depth + 1));
                        i = token_end;
                        continue;
                    }
                }
                out.push_back(value[i]);
                ++i;
                continue;
            }
            const std::size_t close = value.find('%', i + 1u);
            if (close == std::string_view::npos) {
                out.append(value.substr(i));
                break;
            }
            if (close == i + 1u) {
                out.push_back('%');
                i = close + 1u;
                continue;
            }
            const std::string name(value.substr(i + 1u, close - i - 1u));
            bool found = false;
            const std::string replacement = lookup_env_value(name, found);
            if (found) {
                out.append(self(self, replacement, depth + 1));
            } else {
                out.append(value.substr(i, close - i + 1u));
            }
            i = close + 1u;
        }
        return out;
    };

    auto split_paths = [&](const char* key_upper) {
        std::vector<std::string> paths;
        const auto it = raw_env.find(key_upper);
        if (it == raw_env.end()) {
            return paths;
        }
        const std::string expanded = expand(expand, it->second, 0);
        std::size_t start = 0;
        while (start <= expanded.size()) {
            std::size_t semi = expanded.find(';', start);
            if (semi == std::string::npos) {
                semi = expanded.size();
            }
            std::string_view piece = TrimAsciiWs(std::string_view(expanded).substr(start, semi - start));
            if (piece.size() >= 2u && piece.front() == '"' && piece.back() == '"') {
                piece = piece.substr(1u, piece.size() - 2u);
            }
            if (!piece.empty()) {
                paths.emplace_back(piece);
            }
            if (semi == expanded.size()) {
                break;
            }
            start = semi + 1u;
        }
        return paths;
    };

    result.install_roots = split_paths("CATINSTALLPATH");
    result.msg_catalog_paths = split_paths("CATMSGCATALOGPATH");
    result.dict_paths = split_paths("CATDICTIONARYPATH");
    result.user_setting_paths = split_paths("CATUSERSETTINGPATH");
    return result;
}

std::vector<CatKvEntry> ParseCatKvText(std::string_view utf8_text) {
    std::vector<CatKvEntry> entries;
    const std::size_t size = utf8_text.size();
    std::size_t i = 0;

    auto skip_ws = [&]() {
        while (i < size && IsAsciiSpace(utf8_text[i])) {
            ++i;
        }
    };
    auto skip_line_comment = [&]() {
        while (i < size && utf8_text[i] != '\n') {
            ++i;
        }
    };
    auto skip_block_comment = [&]() {
        i += 2u;
        while (i + 1u < size && !(utf8_text[i] == '*' && utf8_text[i + 1u] == '/')) {
            ++i;
        }
        if (i + 1u < size) {
            i += 2u;
        } else {
            i = size;
        }
    };

    while (i < size) {
        skip_ws();
        if (i >= size) {
            break;
        }
        if (utf8_text[i] == '/' && i + 1u < size && utf8_text[i + 1u] == '/') {
            skip_line_comment();
            continue;
        }
        if (utf8_text[i] == '/' && i + 1u < size && utf8_text[i + 1u] == '*') {
            skip_block_comment();
            continue;
        }
        if (utf8_text[i] == ';') {
            ++i;
            continue;
        }

        const std::size_t key_start = i;
        while (i < size) {
            const char ch = utf8_text[i];
            if (ch == '=' || ch == ';' || IsAsciiSpace(ch)) {
                break;
            }
            if (ch == '/' && i + 1u < size && (utf8_text[i + 1u] == '/' || utf8_text[i + 1u] == '*')) {
                break;
            }
            ++i;
        }
        const std::string key = TrimCopy(utf8_text.substr(key_start, i - key_start));
        skip_ws();
        if (i >= size || utf8_text[i] != '=') {
            while (i < size && utf8_text[i] != ';' && utf8_text[i] != '\n') {
                ++i;
            }
            if (i < size && utf8_text[i] == ';') {
                ++i;
            }
            continue;
        }
        ++i; // consume '='

        std::string value;
        while (i < size) {
            skip_ws();
            if (i >= size) {
                break;
            }
            const char ch = utf8_text[i];
            if (ch == ';') {
                ++i;
                break;
            }
            if (ch == '/' && i + 1u < size && utf8_text[i + 1u] == '/') {
                skip_line_comment();
                continue;
            }
            if (ch == '/' && i + 1u < size && utf8_text[i + 1u] == '*') {
                skip_block_comment();
                continue;
            }
            if (ch == '"') {
                ++i;
                while (i < size) {
                    const char cur = utf8_text[i];
                    if (cur == '\\' && i + 1u < size) {
                        const char esc = utf8_text[i + 1u];
                        i += 2u;
                        switch (esc) {
                        case 'n':
                            value.push_back('\n');
                            break;
                        case 't':
                            value.push_back('\t');
                            break;
                        case 'r':
                            value.push_back('\r');
                            break;
                        case '"':
                            value.push_back('"');
                            break;
                        case '\\':
                            value.push_back('\\');
                            break;
                        default:
                            value.push_back(esc);
                            break;
                        }
                        continue;
                    }
                    if (cur == '"') {
                        ++i;
                        break;
                    }
                    value.push_back(cur);
                    ++i;
                }
                continue;
            }

            const std::size_t token_start = i;
            while (i < size) {
                const char cur = utf8_text[i];
                if (cur == ';' || IsAsciiSpace(cur)) {
                    break;
                }
                if (cur == '/' && i + 1u < size && (utf8_text[i + 1u] == '/' || utf8_text[i + 1u] == '*')) {
                    break;
                }
                ++i;
            }
            if (i > token_start) {
                value.append(utf8_text.substr(token_start, i - token_start));
            }
            while (i < size && utf8_text[i] != ';' && utf8_text[i] != '\n') {
                ++i;
            }
            if (i < size && utf8_text[i] == ';') {
                ++i;
            }
            break;
        }

        if (!key.empty()) {
            entries.push_back(CatKvEntry{key, value});
        }
    }
    return entries;
}

std::vector<ExtractedShortcut> ParseBinaryCatSettingsAccelerators(std::span<const std::uint8_t> bytes) {
    std::vector<ExtractedShortcut> results;
    std::set<std::pair<std::string, std::string>> seen;

    const std::uint8_t* data = bytes.data();
    const std::size_t size = bytes.size();

    static const std::uint8_t kMarker1[6] = {0xE0u, 0x02u, 0x00u, 0x00u, 0x00u, 0x00u};
    static const std::uint8_t kMarker2[6] = {0xA0u, 0x02u, 0x00u, 0x00u, 0x00u, 0x00u};

    std::size_t i = 0;
    while (i + 6u <= size) {
        bool is_marker = true;
        for (std::size_t k = 0; k < 6u; ++k) {
            const std::uint8_t value = data[i + k];
            if (value != kMarker1[k] && value != kMarker2[k]) {
                is_marker = false;
                break;
            }
        }
        if (is_marker) {
            std::size_t cursor = i + 6u;
            std::string header;
            std::string accel;
            if (TryReadMarkerRecord(data, size, cursor, header, accel)) {
                if (seen.emplace(header, accel).second) {
                    results.push_back(ExtractedShortcut{std::move(header), std::move(accel)});
                }
                i = cursor;
                continue;
            }
        }
        ++i;
    }

    struct PrintableRun {
        std::size_t start = 0;
        std::size_t end = 0;
        std::string text;
    };
    std::vector<PrintableRun> runs;
    std::size_t j = 0;
    while (j < size) {
        if (!IsPrintableAsciiByte(data[j])) {
            ++j;
            continue;
        }
        const std::size_t start = j;
        while (j < size && IsPrintableAsciiByte(data[j])) {
            ++j;
        }
        const std::size_t len = j - start;
        if (len >= 6u && len <= 80u) {
            runs.push_back(PrintableRun{start, j, std::string(reinterpret_cast<const char*>(data + start), len)});
        }
    }
    for (std::size_t r = 0; r < runs.size(); ++r) {
        if (!LooksLikeCatiaHeader(runs[r].text)) {
            continue;
        }
        for (std::size_t q = r + 1u; q < runs.size() && q <= r + 4u; ++q) {
            const std::size_t gap = runs[q].start - runs[r].end;
            if (gap > 96u) {
                break;
            }
            if (IsShortcutToken(runs[q].text)) {
                if (seen.emplace(runs[r].text, runs[q].text).second) {
                    results.push_back(ExtractedShortcut{runs[r].text, runs[q].text});
                }
                break;
            }
        }
    }
    return results;
}

std::vector<std::string> ExtractDicHeaders(std::string_view text) {
    std::vector<std::string> headers;
    std::set<std::string> seen;

    std::size_t pos = 0;
    while (pos <= text.size()) {
        std::size_t line_end = text.find('\n', pos);
        if (line_end == std::string_view::npos) {
            line_end = text.size();
        }
        std::string_view line = text.substr(pos, line_end - pos);
        if (!line.empty() && line.back() == '\r') {
            line.remove_suffix(1u);
        }
        const std::size_t line_comment = line.find("//");
        if (line_comment != std::string_view::npos) {
            line = line.substr(0, line_comment);
        }
        const std::size_t hash_comment = line.find('#');
        if (hash_comment != std::string_view::npos) {
            line = line.substr(0, hash_comment);
        }

        std::size_t i = 0;
        while (i < line.size()) {
            while (i < line.size() && !IsHeaderChar(line[i])) {
                ++i;
            }
            const std::size_t token_start = i;
            while (i < line.size() && IsHeaderChar(line[i])) {
                ++i;
            }
            if (i > token_start) {
                const std::string_view token = line.substr(token_start, i - token_start);
                if (LooksLikeCatiaHeader(token)) {
                    std::string value(token);
                    if (seen.insert(value).second) {
                        headers.push_back(std::move(value));
                    }
                }
            }
        }

        if (line_end == text.size()) {
            break;
        }
        pos = line_end + 1u;
    }
    return headers;
}

std::vector<std::string> ExtractDllAsciiHeaders(std::span<const std::uint8_t> bytes) {
    std::vector<std::string> headers;
    std::set<std::string> seen;
    const std::uint8_t* data = bytes.data();
    const std::size_t size = bytes.size();

    std::size_t i = 0;
    while (i < size) {
        if (!IsPrintableAsciiByte(data[i])) {
            ++i;
            continue;
        }
        const std::size_t start = i;
        while (i < size && IsPrintableAsciiByte(data[i])) {
            ++i;
        }
        const std::size_t len = i - start;
        if (len >= 6u && len <= 80u) {
            const std::string_view token(reinterpret_cast<const char*>(data + start), len);
            if (LooksLikeCatiaHeader(token)) {
                std::string value(token);
                if (seen.insert(value).second) {
                    headers.push_back(std::move(value));
                }
            }
        }
    }
    return headers;
}

std::size_t CountUtf8Codepoints(std::string_view s) {
    std::size_t count = 0;
    for (char ch : s) {
        if ((static_cast<unsigned char>(ch) & 0xC0u) != 0x80u) {
            ++count;
        }
    }
    return count;
}

std::string QuoteFts5Term(std::string_view s) {
    std::string out;
    out.reserve(s.size() + 2u);
    out.push_back('"');
    for (char ch : s) {
        if (ch == '"') {
            out.push_back('"');
        }
        out.push_back(ch);
    }
    out.push_back('"');
    return out;
}

bool IsCatiaDocumentationPath(std::string_view path) {
    std::size_t pos = 0;
    while (pos < path.size()) {
        const std::size_t sep = path.find_first_of("\\/", pos);
        const std::size_t end = sep == std::string_view::npos ? path.size() : sep;
        const std::string_view component = path.substr(pos, end - pos);
        if (component.size() >= 5u &&
            (component.front() == 'B' || component.front() == 'b') &&
            IEqualsAscii(component.substr(component.size() - 3u), "doc")) {
            bool digits_only = true;
            for (std::size_t i = 1; i + 3u < component.size(); ++i) {
                if (!std::isdigit(static_cast<unsigned char>(component[i]))) {
                    digits_only = false;
                    break;
                }
            }
            if (digits_only) {
                return true;
            }
        }
        if (sep == std::string_view::npos) {
            break;
        }
        pos = sep + 1u;
    }
    return false;
}

// ---------------------------------------------------------------------------
// CommandCatalog
// ---------------------------------------------------------------------------

namespace {

std::string EnvVarToString(const wchar_t* name) {
    const DWORD needed = GetEnvironmentVariableW(name, nullptr, 0);
    if (needed == 0) {
        return {};
    }
    std::wstring buffer(static_cast<std::size_t>(needed), L'\0');
    const DWORD written = GetEnvironmentVariableW(name, buffer.data(), needed);
    if (written == 0 || written >= needed) {
        return {};
    }
    buffer.resize(static_cast<std::size_t>(written));
    return WideToUtf8(buffer);
}

std::string JoinPathUtf8(const std::string& base, const wchar_t* child1, const wchar_t* child2) {
    std::wstring base_wide;
    if (!Utf8ToWide(base, base_wide) || base_wide.empty()) {
        return {};
    }
    std::filesystem::path path(base_wide);
    if (child1 != nullptr) {
        path /= child1;
    }
    if (child2 != nullptr) {
        path /= child2;
    }
    return WideToUtf8(path.wstring());
}

void AddUniquePath(std::vector<std::string>& list, std::set<std::string>& seen, std::string value) {
    if (value.empty()) {
        return;
    }
    if (seen.insert(ToLowerAscii(value)).second) {
        list.push_back(std::move(value));
    }
}

struct UniqueWinHandle {
    HANDLE handle = nullptr;

    UniqueWinHandle() = default;
    explicit UniqueWinHandle(HANDLE h) : handle(h) {}
    ~UniqueWinHandle() {
        if (handle != nullptr && handle != INVALID_HANDLE_VALUE) {
            CloseHandle(handle);
        }
    }

    UniqueWinHandle(const UniqueWinHandle&) = delete;
    UniqueWinHandle& operator=(const UniqueWinHandle&) = delete;

    HANDLE get() const { return handle; }
};

} // namespace

DiscoverySources CollectDefaultDiscoverySources() {
    DiscoverySources sources;

    UniqueWinHandle snapshot(CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0));
    if (snapshot.get() != INVALID_HANDLE_VALUE) {
        std::set<std::string> seen_exe;
        PROCESSENTRY32W entry{};
        entry.dwSize = sizeof(entry);
        if (Process32FirstW(snapshot.get(), &entry)) {
            do {
                if (!IEqualsAscii(WideToUtf8(entry.szExeFile), "CNEXT.exe")) {
                    continue;
                }
                UniqueWinHandle process(OpenProcess(
                    PROCESS_QUERY_LIMITED_INFORMATION,
                    FALSE,
                    entry.th32ProcessID
                ));
                if (process.get() == nullptr) {
                    continue;
                }
                std::wstring image(32768u, L'\0');
                DWORD size = static_cast<DWORD>(image.size());
                if (QueryFullProcessImageNameW(process.get(), 0, image.data(), &size)) {
                    image.resize(static_cast<std::size_t>(size));
                    std::string utf8 = WideToUtf8(image);
                    if (!utf8.empty() && seen_exe.insert(ToLowerAscii(utf8)).second) {
                        sources.catia_exe_paths.push_back(std::move(utf8));
                    }
                }
            } while (Process32NextW(snapshot.get(), &entry));
        }
    }

    std::set<std::string> seen_catenv;
    const wchar_t* const catenv_vars[] = {L"ProgramData", L"APPDATA"};
    for (const wchar_t* var : catenv_vars) {
        const std::string base = EnvVarToString(var);
        if (base.empty()) {
            continue;
        }
        AddUniquePath(
            sources.catenv_dirs,
            seen_catenv,
            JoinPathUtf8(base, L"DassaultSystemes", L"CATEnv")
        );
    }

    const std::string appdata_base = EnvVarToString(L"APPDATA");
    if (!appdata_base.empty()) {
        const std::string settings_dir =
            JoinPathUtf8(appdata_base, L"DassaultSystemes", L"CATSettings");
        if (!settings_dir.empty()) {
            sources.settings_dirs.push_back(settings_dir);
        }
    }

    std::set<std::string> seen_program_files;
    const wchar_t* const program_files_vars[] = {L"ProgramFiles", L"ProgramFiles(x86)"};
    for (const wchar_t* var : program_files_vars) {
        const std::string base = EnvVarToString(var);
        if (base.empty()) {
            continue;
        }
        AddUniquePath(
            sources.program_files_dirs,
            seen_program_files,
            JoinPathUtf8(base, L"Dassault Systemes", nullptr)
        );
    }

    return sources;
}

void DiscoverLocalCatiaSources(
    const DiscoverySources& src,
    ScanOptions& out,
    std::vector<std::string>& warnings
) {
    for (const std::string& raw_exe : src.catia_exe_paths) {
        const std::string exe = TrimCopy(raw_exe);
        if (exe.empty()) {
            continue;
        }
        bool recognized = false;
        std::filesystem::path arch_dir;
        const std::filesystem::path exe_path = PathFromUtf8(exe);
        if (!exe_path.empty()) {
            const std::filesystem::path bin_dir = exe_path.parent_path();
            const std::filesystem::path code_dir = bin_dir.parent_path();
            arch_dir = code_dir.parent_path();
            recognized =
                IEqualsAscii(WideToUtf8(exe_path.filename().wstring()), "CNEXT.exe") &&
                IEqualsAscii(WideToUtf8(bin_dir.filename().wstring()), "bin") &&
                IEqualsAscii(WideToUtf8(code_dir.filename().wstring()), "code") &&
                (IEqualsAscii(WideToUtf8(arch_dir.filename().wstring()), "win_b64") ||
                 IEqualsAscii(WideToUtf8(arch_dir.filename().wstring()), "intel_a"));
        }
        if (recognized && !arch_dir.empty()) {
            const std::string arch_utf8 = WideToUtf8(arch_dir.wstring());
            if (!arch_utf8.empty()) {
                out.install_roots.push_back(arch_utf8);
                continue;
            }
        }
        warnings.push_back("Unrecognized CNEXT.exe layout: " + exe);
    }

    for (const std::string& raw_dir : src.catenv_dirs) {
        const std::string dir = TrimCopy(raw_dir);
        if (dir.empty()) {
            continue;
        }
        const std::filesystem::path dir_path = PathFromUtf8(dir);
        if (dir_path.empty()) {
            continue;
        }
        std::error_code ec;
        const bool is_dir = std::filesystem::is_directory(dir_path, ec);
        if (ec) {
            if (ec != std::errc::no_such_file_or_directory) {
                warnings.push_back("Failed to inspect CATEnv directory '" + dir + "': " + ec.message());
            }
            continue;
        }
        if (!is_dir) {
            continue;
        }
        std::filesystem::directory_iterator it(dir_path, ec);
        if (ec) {
            warnings.push_back("Failed to enumerate CATEnv directory '" + dir + "': " + ec.message());
            continue;
        }
        const std::filesystem::directory_iterator end;
        while (it != end) {
            std::error_code entry_ec;
            const std::filesystem::directory_entry& entry = *it;
            if (entry.is_regular_file(entry_ec) && !entry_ec) {
                const std::filesystem::path entry_path = entry.path();
                const std::string ext = WideToUtf8(entry_path.extension().wstring());
                if (IEqualsAscii(ext, ".txt")) {
                    const std::string file_utf8 = WideToUtf8(entry_path.wstring());
                    if (!file_utf8.empty()) {
                        out.env_files.push_back(file_utf8);
                    }
                }
            }
            it.increment(ec);
            if (ec) {
                warnings.push_back("Failed to enumerate CATEnv directory '" + dir + "': " + ec.message());
                break;
            }
        }
    }

    for (const std::string& raw_dir : src.settings_dirs) {
        const std::string dir = TrimCopy(raw_dir);
        if (dir.empty()) {
            continue;
        }
        const std::filesystem::path dir_path = PathFromUtf8(dir);
        if (dir_path.empty()) {
            continue;
        }
        std::error_code ec;
        if (std::filesystem::is_directory(dir_path, ec) && !ec) {
            out.settings_dirs.push_back(dir);
        }
    }

    const wchar_t* const arch_names[] = {L"win_b64", L"intel_a"};
    for (const std::string& raw_dir : src.program_files_dirs) {
        const std::string dir = TrimCopy(raw_dir);
        if (dir.empty()) {
            continue;
        }
        const std::filesystem::path dir_path = PathFromUtf8(dir);
        if (dir_path.empty()) {
            continue;
        }
        std::error_code ec;
        const bool is_dir = std::filesystem::is_directory(dir_path, ec);
        if (ec) {
            if (ec != std::errc::no_such_file_or_directory) {
                warnings.push_back("Failed to inspect Program Files directory '" + dir + "': " + ec.message());
            }
            continue;
        }
        if (!is_dir) {
            continue;
        }
        std::filesystem::directory_iterator it(dir_path, ec);
        if (ec) {
            warnings.push_back("Failed to enumerate Program Files directory '" + dir + "': " + ec.message());
            continue;
        }
        const std::filesystem::directory_iterator end;
        while (it != end) {
            std::error_code entry_ec;
            const std::filesystem::directory_entry& entry = *it;
            if (entry.is_directory(entry_ec) && !entry_ec) {
                const std::filesystem::path subdir = entry.path();
                const std::string subdir_name = WideToUtf8(subdir.filename().wstring());
                if (!EndsWith(ToLowerAscii(subdir_name), "doc")) {
                    for (const wchar_t* arch : arch_names) {
                        const std::filesystem::path arch_dir = subdir / arch;
                        std::error_code candidate_ec;
                        if (std::filesystem::is_directory(
                                arch_dir / L"resources" / L"msgcatalog",
                                candidate_ec
                            ) && !candidate_ec) {
                            const std::string arch_utf8 = WideToUtf8(arch_dir.wstring());
                            if (!arch_utf8.empty()) {
                                out.install_roots.push_back(arch_utf8);
                            }
                        }
                    }
                }
            }
            it.increment(ec);
            if (ec) {
                warnings.push_back(
                    "Failed to enumerate Program Files directory '" + dir + "': " + ec.message()
                );
                break;
            }
        }
    }
}

CommandCatalog::CommandCatalog(std::string db_path)
    : db_path_(std::move(db_path)) {}

CommandCatalog::~CommandCatalog() {
    Close();
}

bool CommandCatalog::Open(std::string* out_error) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (open_ && db_ != nullptr) {
        return true;
    }
    if (db_path_.empty()) {
        SetError(out_error, "Catalog database path is empty");
        return false;
    }

    if (db_path_ != ":memory:") {
        const std::filesystem::path db_file = PathFromUtf8(db_path_);
        if (db_file.empty()) {
            SetError(out_error, "Invalid catalog database path");
            return false;
        }
        const std::filesystem::path parent = db_file.parent_path();
        if (!parent.empty()) {
            std::error_code ec;
            std::filesystem::create_directories(parent, ec);
            if (ec) {
                SetError(out_error, "Failed to create catalog database directory: " + ec.message());
                return false;
            }
        }
    }

    sqlite3* db = nullptr;
    const int open_rc = sqlite3_open_v2(
        db_path_.c_str(),
        &db,
        SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX,
        nullptr
    );
    if (open_rc != SQLITE_OK) {
        const std::string message = db != nullptr ? std::string(sqlite3_errmsg(db)) : std::string("sqlite3_open_v2 failed");
        if (db != nullptr) {
            sqlite3_close(db);
        }
        SetError(out_error, "Failed to open catalog database: " + message);
        return false;
    }
    db_ = db;

    static const char* const kPragmas[] = {
        "PRAGMA journal_mode = WAL;",
        "PRAGMA synchronous = NORMAL;",
        "PRAGMA cache_size = -1024;",
        "PRAGMA temp_store = MEMORY;",
        "PRAGMA foreign_keys = ON;",
    };
    for (const char* pragma_sql : kPragmas) {
        std::string pragma_error;
        if (!ExecSql(db_, pragma_sql, &pragma_error)) {
            sqlite3_close(db_);
            db_ = nullptr;
            open_ = false;
            SetError(out_error, "Failed to configure catalog database: " + pragma_error);
            return false;
        }
    }

    if (CatalogSchemaNeedsMigration(db_)) {
        // Best-effort cleanup of an older catalog layout; the next scan rebuilds it.
        static const char* const kMigrateDropSql =
            "DROP TABLE IF EXISTS commands_fts;"
            "DROP TABLE IF EXISTS command_aliases;"
            "DROP TABLE IF EXISTS user_shortcuts;"
            "DROP TABLE IF EXISTS commands;"
            "DROP TABLE IF EXISTS catalog_files;"
            "DROP TABLE IF EXISTS icon_dirs;"
            "DROP TABLE IF EXISTS source_dirs;"
            "DELETE FROM catalog_meta WHERE key = 'scan_signature';";
        std::string migration_error;
        ExecSql(db_, kMigrateDropSql, &migration_error);
    }

    std::string schema_error;
    if (!ExecSql(db_, kSchemaSql, &schema_error)) {
        sqlite3_close(db_);
        db_ = nullptr;
        open_ = false;
        SetError(out_error, "Failed to initialize catalog schema: " + schema_error);
        return false;
    }

    open_ = true;
    return true;
}

void CommandCatalog::Close() {
    std::thread to_join;
    {
        std::lock_guard<std::mutex> state_lock(scan_state_mutex_);
        if (scan_thread_.joinable()) {
            to_join = std::move(scan_thread_);
        }
    }
    if (to_join.joinable()) {
        to_join.join();
    }
    std::lock_guard<std::mutex> lock(mutex_);
    if (db_ != nullptr) {
        sqlite3_close(db_);
        db_ = nullptr;
    }
    open_ = false;
}

ScanProgressSnapshot CommandCatalog::BuildScanStatusLocked() const {
    ScanProgressSnapshot status;
    status.state = scan_state_;
    status.running = scan_running_.load(std::memory_order_acquire);
    status.job_id = scan_job_id_;
    status.phase = scan_phase_;
    status.files_scanned = scan_files_scanned_.load(std::memory_order_relaxed);
    status.files_total = scan_files_total_.load(std::memory_order_relaxed);
    status.result = scan_last_result_;
    status.error = scan_last_error_;
    if (status.running && status.job_id > 0u) {
        const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
            std::chrono::steady_clock::now() - scan_start_steady_
        ).count();
        status.elapsed_ms = elapsed > 0 ? static_cast<std::uint64_t>(elapsed) : 0u;
    } else if (status.result.has_value()) {
        status.elapsed_ms = status.result->elapsed_ms;
    } else if (status.job_id > 0u && status.state == "error") {
        const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
            std::chrono::steady_clock::now() - scan_start_steady_
        ).count();
        status.elapsed_ms = elapsed > 0 ? static_cast<std::uint64_t>(elapsed) : 0u;
    } else {
        status.elapsed_ms = 0u;
    }
    return status;
}

void CommandCatalog::ReportScanPhase(std::string phase) {
    std::lock_guard<std::mutex> state_lock(scan_state_mutex_);
    scan_phase_ = std::move(phase);
}

ScanProgressSnapshot CommandCatalog::GetScanStatus() const {
    std::lock_guard<std::mutex> state_lock(scan_state_mutex_);
    return BuildScanStatusLocked();
}

AsyncScanStartResult CommandCatalog::StartAsyncScan(const ScanOptions& opts) {
    std::lock_guard<std::mutex> state_lock(scan_state_mutex_);
    if (scan_running_.load(std::memory_order_acquire)) {
        AsyncScanStartResult result;
        result.started = false;
        result.already_running = true;
        result.status = BuildScanStatusLocked();
        return result;
    }
    if (scan_thread_.joinable()) {
        scan_thread_.join();
    }

    ++scan_job_id_;
    scan_state_ = "running";
    scan_phase_ = "discovering";
    scan_last_error_.clear();
    scan_last_result_.reset();
    scan_start_steady_ = std::chrono::steady_clock::now();
    scan_files_scanned_.store(0u, std::memory_order_relaxed);
    scan_files_total_.store(0u, std::memory_order_relaxed);
    scan_running_.store(true, std::memory_order_release);

    scan_thread_ = std::thread([this, opts]() {
        ScanStats stats;
        std::string error;
        const bool ok = Scan(opts, &stats, &error);
        std::lock_guard<std::mutex> finish_lock(scan_state_mutex_);
        if (ok) {
            scan_state_ = "done";
            scan_phase_ = "done";
            scan_last_result_ = std::move(stats);
        } else {
            scan_state_ = "error";
            scan_phase_ = "error";
            scan_last_error_ = error.empty() ? std::string("catalog scan failed") : std::move(error);
            scan_last_result_.reset();
        }
        scan_running_.store(false, std::memory_order_release);
    });

    AsyncScanStartResult result;
    result.started = true;
    result.already_running = false;
    result.status = BuildScanStatusLocked();
    return result;
}

bool CommandCatalog::Scan(const ScanOptions& opts, ScanStats* out_stats, std::string* out_error) {
    const auto start_time = std::chrono::steady_clock::now();
    scan_files_scanned_.store(0u, std::memory_order_relaxed);
    scan_files_total_.store(0u, std::memory_order_relaxed);
    ReportScanPhase("discovering");

    const bool run_auto_discovery =
        opts.auto_discover && opts.install_roots.empty() && opts.env_files.empty();
    ScanOptions discovered;
    std::vector<std::string> discovery_warnings;
    if (run_auto_discovery) {
        const DiscoverySources src = opts.discovery_override
            ? *opts.discovery_override
            : CollectDefaultDiscoverySources();
        DiscoverLocalCatiaSources(src, discovered, discovery_warnings);
    }

    std::lock_guard<std::mutex> lock(mutex_);
    if (!open_ || db_ == nullptr) {
        ReportScanPhase("error");
        SetError(out_error, "Catalog is not open");
        return false;
    }

    ScanStats stats;
    std::vector<std::string> install_roots = opts.install_roots;
    std::vector<std::string> msg_catalog_paths;
    std::vector<std::string> dict_paths;
    std::vector<std::string> settings_dirs = opts.settings_dirs;
    std::map<std::string, FileFingerprint> snapshot_files;
    std::vector<std::string> env_file_signature_paths;
    std::set<std::string> seen_env_signature;

    auto record_env_signature = [&](const std::string& env_file) {
        const std::string key = NormalizePathKey(env_file);
        if (seen_env_signature.insert(key).second) {
            env_file_signature_paths.push_back(key);
        }
    };

    auto process_env_file = [&](const std::string& raw_env_file) {
        const std::string env_file = TrimCopy(raw_env_file);
        if (env_file.empty()) {
            return;
        }
        record_env_signature(env_file);
        if (IsCatiaDocumentationPath(env_file)) {
            stats.warnings.push_back("Skipped documentation path (compliance): " + env_file);
            return;
        }
        FileFingerprint fingerprint;
        std::string stat_error;
        if (!StatFileFingerprint(env_file, fingerprint, stat_error)) {
            stats.warnings.push_back("Skipped env file '" + env_file + "': " + stat_error);
            return;
        }
        snapshot_files.emplace(NormalizePathKey(env_file), fingerprint);
        scan_files_total_.store(snapshot_files.size(), std::memory_order_relaxed);
        std::vector<std::uint8_t> bytes;
        std::string read_error;
        if (!ReadFileBytes(env_file, kMaxTextFileBytes, bytes, &read_error)) {
            stats.warnings.push_back("Skipped env file '" + env_file + "': " + read_error);
            return;
        }
        ++stats.files_scanned;
        scan_files_scanned_.store(stats.files_scanned, std::memory_order_relaxed);
        std::string_view raw;
        if (!bytes.empty()) {
            raw = std::string_view(reinterpret_cast<const char*>(bytes.data()), bytes.size());
        }
        const std::string text = DecodeCatiaTextToUtf8(raw);
        const CatEnvPaths env_paths = ParseCatEnvText(text);
        install_roots.insert(install_roots.end(), env_paths.install_roots.begin(), env_paths.install_roots.end());
        msg_catalog_paths.insert(msg_catalog_paths.end(), env_paths.msg_catalog_paths.begin(), env_paths.msg_catalog_paths.end());
        dict_paths.insert(dict_paths.end(), env_paths.dict_paths.begin(), env_paths.dict_paths.end());
        settings_dirs.insert(settings_dirs.end(), env_paths.user_setting_paths.begin(), env_paths.user_setting_paths.end());
    };

    for (const std::string& raw_env_file : opts.env_files) {
        process_env_file(raw_env_file);
    }

    if (run_auto_discovery) {
        stats.auto_discovered = true;
        stats.warnings.insert(
            stats.warnings.end(),
            discovery_warnings.begin(),
            discovery_warnings.end()
        );
        install_roots.insert(
            install_roots.end(),
            discovered.install_roots.begin(),
            discovered.install_roots.end()
        );
        settings_dirs.insert(
            settings_dirs.end(),
            discovered.settings_dirs.begin(),
            discovered.settings_dirs.end()
        );
        for (const std::string& env_file : discovered.env_files) {
            process_env_file(env_file);
        }
        if (discovered.install_roots.empty() && discovered.env_files.empty()) {
            stats.warnings.push_back("Auto-discovery found no local CATIA installation");
        }
    }

    auto normalize_list = [](const std::vector<std::string>& input) {
        std::vector<std::string> out;
        std::set<std::string> seen;
        for (const std::string& raw_item : input) {
            std::string item = TrimCopy(raw_item);
            if (item.size() >= 2u && item.front() == '"' && item.back() == '"') {
                item = item.substr(1u, item.size() - 2u);
            }
            item = TrimCopy(item);
            if (item.empty()) {
                continue;
            }
            if (seen.insert(ToLowerAscii(item)).second) {
                out.push_back(std::move(item));
            }
        }
        return out;
    };

    install_roots = normalize_list(install_roots);
    msg_catalog_paths = normalize_list(msg_catalog_paths);
    dict_paths = normalize_list(dict_paths);
    settings_dirs = normalize_list(settings_dirs);

    auto drop_documentation_paths = [&](std::vector<std::string>& paths) {
        std::vector<std::string> kept;
        kept.reserve(paths.size());
        for (std::string& path : paths) {
            if (IsCatiaDocumentationPath(path)) {
                stats.warnings.push_back("Skipped documentation path (compliance): " + path);
            } else {
                kept.push_back(std::move(path));
            }
        }
        paths = std::move(kept);
    };
    drop_documentation_paths(install_roots);
    drop_documentation_paths(msg_catalog_paths);
    drop_documentation_paths(dict_paths);
    drop_documentation_paths(settings_dirs);

    ReportScanPhase("enumerating");
    scan_files_total_.store(snapshot_files.size(), std::memory_order_relaxed);

    AggMap agg;
    std::vector<std::tuple<std::string, std::string, std::string>> shortcuts;
    std::set<std::tuple<std::string, std::string, std::string>> seen_shortcuts;
    std::set<std::string> seen_files;
    std::set<std::string> seen_roots;
    std::set<std::string> seen_walked_dirs;

    struct IconEntry {
        std::string dir_path;
        std::string file_name;
        int score = 0;
        std::string full_lower;
    };
    std::map<std::string, IconEntry> icon_index;

    auto index_icon_file = [&](const std::string& file_utf8) {
        if (IsCatiaDocumentationPath(file_utf8)) {
            return;
        }
        const std::string file_name = FileNameFromPath(file_utf8);
        const std::string lower_name = ToLowerAscii(file_name);
        int ext_score = 0;
        std::size_t ext_len = 0;
        if (EndsWith(lower_name, ".bmp")) {
            ext_score = 3;
            ext_len = 4u;
        } else if (EndsWith(lower_name, ".gif")) {
            ext_score = 2;
            ext_len = 4u;
        } else if (EndsWith(lower_name, ".png")) {
            ext_score = 2;
            ext_len = 4u;
        } else {
            return;
        }
        if (!PathHasComponent(file_utf8, "graphic") || !PathHasComponent(file_utf8, "icons")) {
            return;
        }
        if (file_name.size() <= ext_len) {
            return;
        }
        std::string dir_path;
        std::string base_name;
        SplitSourcePath(file_utf8, dir_path, base_name);
        while (!dir_path.empty() && (dir_path.back() == '/' || dir_path.back() == '\\')) {
            dir_path.pop_back();
        }
        std::replace(dir_path.begin(), dir_path.end(), '\\', '/');
        const std::string key = ToLowerAscii(file_name.substr(0u, file_name.size() - ext_len));
        const bool in_normal = PathHasComponent(dir_path, "normal");
        const int score = (in_normal ? 100 : 0) + ext_score;
        const std::string full_lower = ToLowerAscii(file_utf8);
        const auto it = icon_index.find(key);
        if (it == icon_index.end() || score > it->second.score ||
            (score == it->second.score && full_lower < it->second.full_lower)) {
            IconEntry entry;
            entry.dir_path = std::move(dir_path);
            entry.file_name = file_name;
            entry.score = score;
            entry.full_lower = full_lower;
            icon_index[key] = std::move(entry);
        }
    };

    auto process_file = [&](const std::string& path_utf8) {
        const std::string file_name = FileNameFromPath(path_utf8);
        const std::string lower_name = ToLowerAscii(file_name);
        const bool is_catnls = EndsWith(lower_name, ".catnls");
        const bool is_catrsc = EndsWith(lower_name, ".catrsc");
        const bool is_dic = EndsWith(lower_name, ".dic");
        const bool is_settings = EndsWith(lower_name, ".catsettings");
        const bool is_dll = EndsWith(lower_name, ".dll");
        if (!is_catnls && !is_catrsc && !is_dic && !is_settings && !is_dll) {
            return;
        }
        if (is_dll) {
            if (!opts.scan_dlls || !IsCodeBinDllPath(path_utf8)) {
                return;
            }
        }

        std::vector<std::uint8_t> bytes;
        std::string read_error;
        if (is_dll) {
            if (!ReadFileBytes(path_utf8, opts.max_dll_bytes, bytes, &read_error)) {
                stats.warnings.push_back("Skipped DLL '" + path_utf8 + "': " + read_error);
                return;
            }
            ++stats.files_scanned;
            const std::vector<std::string> headers =
                ExtractDllAsciiHeaders(std::span<const std::uint8_t>(bytes.data(), bytes.size()));
            for (const std::string& header : headers) {
                int prev = 0;
                TouchCommand(agg, header, kLayerDll, kConfidenceDll, path_utf8, std::string(), kPriorityDll, prev);
            }
            return;
        }

        if (!ReadFileBytes(path_utf8, kMaxTextFileBytes, bytes, &read_error)) {
            stats.warnings.push_back("Skipped file '" + path_utf8 + "': " + read_error);
            return;
        }
        ++stats.files_scanned;

        if (is_settings) {
            const std::vector<ExtractedShortcut> parsed = ParseBinaryCatSettingsAccelerators(
                std::span<const std::uint8_t>(bytes.data(), bytes.size())
            );
            for (const ExtractedShortcut& shortcut : parsed) {
                if (shortcut.header_id.empty() || shortcut.accelerator.empty()) {
                    continue;
                }
                auto key = std::make_tuple(shortcut.header_id, shortcut.accelerator, path_utf8);
                if (seen_shortcuts.insert(key).second) {
                    shortcuts.push_back(std::move(key));
                }
            }
            return;
        }

        std::string_view raw;
        if (!bytes.empty()) {
            raw = std::string_view(reinterpret_cast<const char*>(bytes.data()), bytes.size());
        }
        const std::string text = DecodeCatiaTextToUtf8(raw);

        if (is_catnls) {
            ApplyCatalogEntries(
                agg,
                text,
                IsChineseDirPath(path_utf8),
                path_utf8,
                WorkbenchFromPath(path_utf8),
                kLayerCatNls,
                kConfidenceCatNls,
                kPriorityCatNls,
                false
            );
        } else if (is_catrsc) {
            const bool is_alias_file = EndsWith(lower_name, "alias.catrsc");
            ApplyCatalogEntries(
                agg,
                text,
                IsChineseDirPath(path_utf8),
                path_utf8,
                WorkbenchFromPath(path_utf8),
                kLayerCatRsc,
                kConfidenceCatRsc,
                kPriorityCatRsc,
                is_alias_file
            );
        } else if (is_dic) {
            const std::vector<std::string> headers = ExtractDicHeaders(text);
            for (const std::string& header : headers) {
                int prev = 0;
                TouchCommand(agg, header, kLayerDic, kConfidenceDic, path_utf8, std::string(), kPriorityDic, prev);
            }
        }
    };

    std::vector<std::string> candidate_files;

    auto consider_candidate = [&](const std::string& path_utf8) {
        const std::string file_name = FileNameFromPath(path_utf8);
        const std::string lower_name = ToLowerAscii(file_name);
        const bool is_catnls = EndsWith(lower_name, ".catnls");
        const bool is_catrsc = EndsWith(lower_name, ".catrsc");
        const bool is_dic = EndsWith(lower_name, ".dic");
        const bool is_settings = EndsWith(lower_name, ".catsettings");
        const bool is_dll = EndsWith(lower_name, ".dll");
        if (!is_catnls && !is_catrsc && !is_dic && !is_settings && !is_dll) {
            return;
        }
        if (is_dll) {
            if (!opts.scan_dlls || !IsCodeBinDllPath(path_utf8)) {
                return;
            }
        }
        if (!seen_files.insert(ToLowerAscii(path_utf8)).second) {
            return;
        }
        candidate_files.push_back(path_utf8);
        scan_files_total_.fetch_add(1u, std::memory_order_relaxed);
    };

    std::vector<std::string> readable_candidates;
    auto consider_candidate_with_fp = [&](const std::string& path_utf8, const FileFingerprint& fp) {
        const std::string file_name = FileNameFromPath(path_utf8);
        const std::string lower_name = ToLowerAscii(file_name);
        const bool is_catnls = EndsWith(lower_name, ".catnls");
        const bool is_catrsc = EndsWith(lower_name, ".catrsc");
        const bool is_dic = EndsWith(lower_name, ".dic");
        const bool is_settings = EndsWith(lower_name, ".catsettings");
        const bool is_dll = EndsWith(lower_name, ".dll");
        if (!is_catnls && !is_catrsc && !is_dic && !is_settings && !is_dll) {
            return;
        }
        if (is_dll && (!opts.scan_dlls || !IsCodeBinDllPath(path_utf8))) {
            return;
        }
        if (!seen_files.insert(ToLowerAscii(path_utf8)).second) {
            return;
        }
        snapshot_files.emplace(NormalizePathKey(path_utf8), fp);
        readable_candidates.push_back(path_utf8);
        scan_files_total_.store(readable_candidates.size(), std::memory_order_relaxed);
    };
    (void)consider_candidate;

    auto scan_root = [&](const std::string& root) {
        if (root.empty()) {
            return;
        }
        if (!seen_roots.insert(ToLowerAscii(root)).second) {
            return;
        }
        const std::filesystem::path root_path = PathFromUtf8(root);
        std::error_code ec;
        if (root_path.empty() || !std::filesystem::is_directory(root_path, ec) || ec) {
            stats.warnings.push_back("Root not found or not a directory: " + root);
            return;
        }
        stats.scanned_roots.push_back(root);

        auto walk_dir = [&](const std::filesystem::path& start_dir) {
            std::vector<std::wstring> dir_stack;
            dir_stack.push_back(start_dir.lexically_normal().wstring());
            while (!dir_stack.empty()) {
                std::wstring cur_dir = std::move(dir_stack.back());
                dir_stack.pop_back();
                while (!cur_dir.empty() && (cur_dir.back() == L'\\' || cur_dir.back() == L'/')) {
                    cur_dir.pop_back();
                }
                if (cur_dir.empty()) {
                    continue;
                }
                std::string norm_dir = WideToUtf8(cur_dir);
                if (!norm_dir.empty()) {
                    std::replace(norm_dir.begin(), norm_dir.end(), '\\', '/');
                    norm_dir = ToLowerAscii(norm_dir);
                    if (!seen_walked_dirs.insert(norm_dir).second) {
                        continue;
                    }
                }
                const std::wstring pattern = cur_dir + L"\\*";
                WIN32_FIND_DATAW fd{};
                HANDLE h_find = FindFirstFileExW(
                    pattern.c_str(),
                    FindExInfoBasic,
                    &fd,
                    FindExSearchNameMatch,
                    nullptr,
                    FIND_FIRST_EX_LARGE_FETCH
                );
                if (h_find == INVALID_HANDLE_VALUE) {
                    const DWORD err = GetLastError();
                    if (err != ERROR_FILE_NOT_FOUND && err != ERROR_ACCESS_DENIED) {
                        stats.warnings.push_back("Failed to enumerate root '" + root + "': Win32 error " + std::to_string(err));
                    }
                    continue;
                }
                do {
                    const wchar_t* name = fd.cFileName;
                    if (name[0] == L'.' && (name[1] == L'\0' || (name[1] == L'.' && name[2] == L'\0'))) {
                        continue;
                    }
                    std::wstring full_wide = cur_dir;
                    full_wide.push_back(L'\\');
                    full_wide.append(name);
                    if ((fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
                        const std::string dir_utf8 = WideToUtf8(full_wide);
                        if (!dir_utf8.empty() && IsCatiaDocumentationPath(dir_utf8)) {
                            stats.warnings.push_back("Skipped documentation path (compliance): " + dir_utf8);
                            continue;
                        }
                        const std::string leaf_name = WideToUtf8(name);
                        if (IsSkippedLanguageSubdir(leaf_name)) {
                            continue;
                        }
                        if ((fd.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
                            continue;
                        }
                        dir_stack.push_back(std::move(full_wide));
                        continue;
                    }
                    const std::string file_utf8 = WideToUtf8(full_wide);
                    if (file_utf8.empty()) {
                        continue;
                    }
                    index_icon_file(file_utf8);
                    ULARGE_INTEGER ft_val{};
                    ft_val.LowPart = fd.ftLastWriteTime.dwLowDateTime;
                    ft_val.HighPart = fd.ftLastWriteTime.dwHighDateTime;
                    ULARGE_INTEGER sz_val{};
                    sz_val.LowPart = fd.nFileSizeLow;
                    sz_val.HighPart = fd.nFileSizeHigh;
                    FileFingerprint fp{};
                    fp.mtime_ns = static_cast<std::int64_t>(ft_val.QuadPart) * 100LL;
                    fp.size = static_cast<std::int64_t>(sz_val.QuadPart);
                    consider_candidate_with_fp(file_utf8, fp);
                } while (FindNextFileW(h_find, &fd));
                FindClose(h_find);
            }
        };

        const std::filesystem::path msgcatalog_dir = root_path / L"resources" / L"msgcatalog";
        const std::filesystem::path dictionary_dir = root_path / L"code" / L"dictionary";
        std::error_code dir_ec;
        const bool has_msgcatalog = std::filesystem::is_directory(msgcatalog_dir, dir_ec) && !dir_ec;
        dir_ec.clear();
        const bool has_dictionary = std::filesystem::is_directory(dictionary_dir, dir_ec) && !dir_ec;
        if (has_msgcatalog || has_dictionary) {
            if (has_msgcatalog) {
                walk_dir(msgcatalog_dir);
            }
            if (has_dictionary) {
                walk_dir(dictionary_dir);
            }
            if (opts.scan_dlls) {
                const std::filesystem::path bin_dir = root_path / L"code" / L"bin";
                std::error_code bin_ec;
                if (std::filesystem::is_directory(bin_dir, bin_ec) && !bin_ec) {
                    walk_dir(bin_dir);
                }
            }
        } else {
            walk_dir(root_path);
        }

        const std::filesystem::path graphic_dir = root_path / L"resources" / L"graphic";
        std::error_code graphic_ec;
        if (std::filesystem::is_directory(graphic_dir, graphic_ec) && !graphic_ec) {
            walk_dir(graphic_dir);
        }
    };

    for (const std::string& root : install_roots) {
        scan_root(root);
    }
    for (const std::string& root : msg_catalog_paths) {
        scan_root(root);
    }
    for (const std::string& root : dict_paths) {
        scan_root(root);
    }
    for (const std::string& root : settings_dirs) {
        scan_root(root);
    }

    scan_files_total_.store(snapshot_files.size(), std::memory_order_relaxed);

    const std::string scan_signature = BuildScanSignature(
        opts.scan_dlls,
        opts.max_dll_bytes,
        install_roots,
        msg_catalog_paths,
        dict_paths,
        settings_dirs,
        env_file_signature_paths
    );

    const std::string prev_scan_signature = QueryMeta(db_, "scan_signature");
    const std::size_t existing_commands = QueryCount(db_, "SELECT COUNT(*) FROM commands;");
    if (!opts.full_rebuild &&
        existing_commands > 0u &&
        prev_scan_signature == scan_signature &&
        CatalogFilesMatchSnapshot(db_, snapshot_files)) {
        stats.cache_hit = true;
        stats.files_scanned = 0u;
        scan_files_scanned_.store(0u, std::memory_order_relaxed);
        stats.commands_total = QueryCount(db_, "SELECT COUNT(*) FROM commands;");
        stats.aliases_total = QueryCount(db_, "SELECT COUNT(*) FROM command_aliases;");
        stats.shortcuts_total = QueryCount(db_, "SELECT COUNT(*) FROM user_shortcuts;");
        ReportScanPhase("done");
        const auto end_time = std::chrono::steady_clock::now();
        const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(end_time - start_time).count();
        stats.elapsed_ms = elapsed > 0 ? static_cast<std::uint64_t>(elapsed) : 0u;
        if (out_stats != nullptr) {
            *out_stats = std::move(stats);
        }
        return true;
    }

    if (!opts.full_rebuild &&
        existing_commands > 0u &&
        snapshot_files.empty() &&
        install_roots.empty() &&
        msg_catalog_paths.empty() &&
        dict_paths.empty() &&
        settings_dirs.empty() &&
        prev_scan_signature != scan_signature) {
        stats.cache_hit = false;
        stats.files_scanned = 0u;
        scan_files_scanned_.store(0u, std::memory_order_relaxed);
        stats.commands_total = existing_commands;
        stats.aliases_total = QueryCount(db_, "SELECT COUNT(*) FROM command_aliases;");
        stats.shortcuts_total = QueryCount(db_, "SELECT COUNT(*) FROM user_shortcuts;");
        ReportScanPhase("done");
        const auto end_time = std::chrono::steady_clock::now();
        const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(end_time - start_time).count();
        stats.elapsed_ms = elapsed > 0 ? static_cast<std::uint64_t>(elapsed) : 0u;
        if (out_stats != nullptr) {
            *out_stats = std::move(stats);
        }
        return true;
    }

    ReportScanPhase("scanning");
    for (const std::string& candidate : readable_candidates) {
        process_file(candidate);
        scan_files_scanned_.store(stats.files_scanned, std::memory_order_relaxed);
    }

    ReportScanPhase("committing");

    const std::string last_scan_utc = NowUtcIso8601();
    std::string install_roots_joined;
    for (std::size_t i = 0; i < install_roots.size(); ++i) {
        if (i > 0u) {
            install_roots_joined.push_back('\n');
        }
        install_roots_joined.append(install_roots[i]);
    }

    std::string tx_error;
    if (!ExecSql(db_, "BEGIN IMMEDIATE;", &tx_error)) {
        ReportScanPhase("error");
        SetError(out_error, "Failed to begin catalog transaction: " + tx_error);
        return false;
    }

    bool tx_ok = true;
    {
        if (!ExecSql(
                db_,
                "DELETE FROM commands; DELETE FROM command_aliases; DELETE FROM user_shortcuts; DELETE FROM commands_fts;"
                " DELETE FROM icon_dirs; DELETE FROM source_dirs;"
                " INSERT OR IGNORE INTO icon_dirs(id, dir_path) VALUES(0, '');"
                " INSERT OR IGNORE INTO source_dirs(id, dir_path) VALUES(0, '');",
                &tx_error)) {
            tx_ok = false;
        }

        SqliteStmt command_stmt;
        SqliteStmt icon_dir_insert_stmt;
        SqliteStmt icon_dir_select_stmt;
        SqliteStmt source_dir_insert_stmt;
        SqliteStmt source_dir_select_stmt;
        if (tx_ok && !command_stmt.Prepare(db_, kInsertCommandSql, &tx_error)) {
            tx_ok = false;
        }
        if (tx_ok &&
            (!icon_dir_insert_stmt.Prepare(db_, "INSERT OR IGNORE INTO icon_dirs(dir_path) VALUES(?);", &tx_error) ||
             !icon_dir_select_stmt.Prepare(db_, "SELECT id FROM icon_dirs WHERE dir_path = ? LIMIT 1;", &tx_error) ||
             !source_dir_insert_stmt.Prepare(db_, "INSERT OR IGNORE INTO source_dirs(dir_path) VALUES(?);", &tx_error) ||
             !source_dir_select_stmt.Prepare(db_, "SELECT id FROM source_dirs WHERE dir_path = ? LIMIT 1;", &tx_error))) {
            tx_ok = false;
        }

        std::map<std::string, sqlite3_int64> icon_dir_ids;
        std::map<std::string, sqlite3_int64> source_dir_ids;
        icon_dir_ids.emplace("", 0);
        source_dir_ids.emplace("", 0);

        auto get_or_create_dir_id = [&](SqliteStmt& insert_stmt,
                                        SqliteStmt& select_stmt,
                                        std::map<std::string, sqlite3_int64>& cache,
                                        const std::string& dir_path) -> sqlite3_int64 {
            if (dir_path.empty()) {
                return 0;
            }
            const auto cached = cache.find(dir_path);
            if (cached != cache.end()) {
                return cached->second;
            }
            sqlite3_stmt* ins = insert_stmt.get();
            sqlite3_reset(ins);
            sqlite3_clear_bindings(ins);
            BindText(ins, 1, dir_path);
            if (sqlite3_step(ins) != SQLITE_DONE) {
                return -1;
            }
            sqlite3_stmt* sel = select_stmt.get();
            sqlite3_reset(sel);
            sqlite3_clear_bindings(sel);
            BindText(sel, 1, dir_path);
            sqlite3_int64 id = -1;
            if (sqlite3_step(sel) == SQLITE_ROW) {
                id = sqlite3_column_int64(sel, 0);
            }
            sqlite3_reset(sel);
            if (id >= 0) {
                cache.emplace(dir_path, id);
            }
            return id;
        };

        if (tx_ok) {
            for (const auto& kv : agg) {
                const AggregatedCommand& item = kv.second;

                std::string source_dir;
                std::string source_file_name;
                SplitSourcePath(item.rec.source_file, source_dir, source_file_name);
                sqlite3_int64 source_dir_id = 0;
                if (!source_file_name.empty()) {
                    source_dir_id = get_or_create_dir_id(
                        source_dir_insert_stmt,
                        source_dir_select_stmt,
                        source_dir_ids,
                        source_dir
                    );
                    if (source_dir_id < 0) {
                        tx_error = sqlite3_errmsg(db_);
                        tx_ok = false;
                        break;
                    }
                }

                sqlite3_int64 icon_dir_id = 0;
                std::string icon_file;
                const std::string icon_key = IconLookupKey(item.rec.icon_name);
                if (!icon_key.empty()) {
                    const auto icon_it = icon_index.find(icon_key);
                    if (icon_it != icon_index.end()) {
                        const sqlite3_int64 dir_id = get_or_create_dir_id(
                            icon_dir_insert_stmt,
                            icon_dir_select_stmt,
                            icon_dir_ids,
                            icon_it->second.dir_path
                        );
                        if (dir_id < 0) {
                            tx_error = sqlite3_errmsg(db_);
                            tx_ok = false;
                            break;
                        }
                        icon_dir_id = dir_id;
                        icon_file = icon_it->second.file_name;
                    }
                }

                sqlite3_stmt* stmt = command_stmt.get();
                sqlite3_reset(stmt);
                sqlite3_clear_bindings(stmt);
                BindText(stmt, 1, item.rec.header_id);
                BindText(stmt, 2, item.rec.title_en);
                BindText(stmt, 3, item.rec.title_zh);
                BindText(stmt, 4, item.rec.short_help_en);
                BindText(stmt, 5, item.rec.short_help_zh);
                BindText(stmt, 6, item.rec.icon_name);
                BindText(stmt, 7, item.rec.workbench_id);
                BindText(stmt, 8, item.rec.accelerator);
                BindText(stmt, 9, item.rec.source_layer);
                BindText(stmt, 10, "");
                sqlite3_bind_double(stmt, 11, item.rec.confidence);
                sqlite3_bind_int64(stmt, 12, icon_dir_id);
                BindText(stmt, 13, icon_file);
                sqlite3_bind_int64(stmt, 14, source_dir_id);
                BindText(stmt, 15, source_file_name);
                if (sqlite3_step(stmt) != SQLITE_DONE) {
                    tx_error = sqlite3_errmsg(db_);
                    tx_ok = false;
                    break;
                }
            }
        }

        SqliteStmt alias_stmt;
        if (tx_ok && !alias_stmt.Prepare(db_, kInsertAliasSql, &tx_error)) {
            tx_ok = false;
        }
        if (tx_ok) {
            for (const auto& kv : agg) {
                const AggregatedCommand& item = kv.second;
                for (const std::string& alias : item.aliases) {
                    sqlite3_stmt* stmt = alias_stmt.get();
                    sqlite3_reset(stmt);
                    sqlite3_clear_bindings(stmt);
                    BindText(stmt, 1, item.rec.header_id);
                    BindText(stmt, 2, alias);
                    if (sqlite3_step(stmt) != SQLITE_DONE) {
                        tx_error = sqlite3_errmsg(db_);
                        tx_ok = false;
                        break;
                    }
                }
                if (!tx_ok) {
                    break;
                }
            }
        }

        SqliteStmt shortcut_stmt;
        if (tx_ok && !shortcut_stmt.Prepare(db_, kInsertShortcutSql, &tx_error)) {
            tx_ok = false;
        }
        if (tx_ok) {
            for (const auto& shortcut : shortcuts) {
                sqlite3_stmt* stmt = shortcut_stmt.get();
                sqlite3_reset(stmt);
                sqlite3_clear_bindings(stmt);
                BindText(stmt, 1, std::get<0>(shortcut));
                BindText(stmt, 2, std::get<1>(shortcut));
                BindText(stmt, 3, std::get<2>(shortcut));
                if (sqlite3_step(stmt) != SQLITE_DONE) {
                    tx_error = sqlite3_errmsg(db_);
                    tx_ok = false;
                    break;
                }
            }
        }

        if (tx_ok && !ExecSql(db_, kRebuildFtsSql, &tx_error)) {
            tx_ok = false;
        }

        if (tx_ok && !ExecSql(db_, "DELETE FROM catalog_files;", &tx_error)) {
            tx_ok = false;
        }
        SqliteStmt files_stmt;
        if (tx_ok &&
            !files_stmt.Prepare(
                db_,
                "INSERT INTO catalog_files(path, mtime_ns, size) VALUES(?, ?, ?);",
                &tx_error
            )) {
            tx_ok = false;
        }
        if (tx_ok) {
            for (const auto& kv : snapshot_files) {
                sqlite3_stmt* stmt = files_stmt.get();
                sqlite3_reset(stmt);
                sqlite3_clear_bindings(stmt);
                BindText(stmt, 1, kv.first);
                sqlite3_bind_int64(stmt, 2, static_cast<sqlite3_int64>(kv.second.mtime_ns));
                sqlite3_bind_int64(stmt, 3, static_cast<sqlite3_int64>(kv.second.size));
                if (sqlite3_step(stmt) != SQLITE_DONE) {
                    tx_error = sqlite3_errmsg(db_);
                    tx_ok = false;
                    break;
                }
            }
        }

        SqliteStmt meta_stmt;
        if (tx_ok && !meta_stmt.Prepare(db_, kUpsertMetaSql, &tx_error)) {
            tx_ok = false;
        }
        if (tx_ok) {
            if (!WriteMeta(meta_stmt.get(), "last_scan_utc", last_scan_utc) ||
                !WriteMeta(meta_stmt.get(), "install_roots", install_roots_joined) ||
                !WriteMeta(meta_stmt.get(), "scan_signature", scan_signature)) {
                tx_error = sqlite3_errmsg(db_);
                tx_ok = false;
            }
        }

        if (tx_ok) {
            stats.commands_total = QueryCount(db_, "SELECT COUNT(*) FROM commands;");
            stats.aliases_total = QueryCount(db_, "SELECT COUNT(*) FROM command_aliases;");
            stats.shortcuts_total = QueryCount(db_, "SELECT COUNT(*) FROM user_shortcuts;");
        }
    }

    if (!tx_ok) {
        ExecSql(db_, "ROLLBACK;");
        ReportScanPhase("error");
        SetError(out_error, "Catalog scan failed: " + tx_error);
        return false;
    }
    if (!ExecSql(db_, "COMMIT;", &tx_error)) {
        ExecSql(db_, "ROLLBACK;");
        ReportScanPhase("error");
        SetError(out_error, "Failed to commit catalog scan: " + tx_error);
        return false;
    }

    {
        std::string vacuum_error;
        if (!ExecSql(db_, "VACUUM;", &vacuum_error)) {
            stats.warnings.push_back("VACUUM failed: " + vacuum_error);
        }
    }

    ReportScanPhase("done");
    const auto end_time = std::chrono::steady_clock::now();
    const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(end_time - start_time).count();
    stats.elapsed_ms = elapsed > 0 ? static_cast<std::uint64_t>(elapsed) : 0u;

    if (out_stats != nullptr) {
        *out_stats = std::move(stats);
    }
    return true;
}

std::optional<CommandRecord> CommandCatalog::GetByHeaderId(std::string_view header_id) const {
    std::lock_guard<std::mutex> lock(mutex_);
    if (!open_ || db_ == nullptr || header_id.empty()) {
        return std::nullopt;
    }
    const std::string sql =
        std::string("SELECT ") + kCommandSelectCols +
        " FROM commands c" + kCommandJoins + " WHERE c.header_id = ? COLLATE NOCASE LIMIT 1;";
    SqliteStmt stmt;
    if (!stmt.Prepare(db_, sql.c_str())) {
        return std::nullopt;
    }
    BindText(stmt.get(), 1, header_id);
    if (sqlite3_step(stmt.get()) != SQLITE_ROW) {
        return std::nullopt;
    }
    CommandRecord rec = ReadCommandRow(stmt.get());
    rec.aliases = FetchAliases(db_, rec.header_id);
    return rec;
}

std::vector<SearchHit> CommandCatalog::Search(
    std::string_view query,
    std::string_view active_workbench,
    std::size_t limit
) const {
    std::lock_guard<std::mutex> lock(mutex_);
    std::vector<SearchHit> hits;
    if (!open_ || db_ == nullptr || limit == 0u) {
        return hits;
    }
    const std::string trimmed(TrimAsciiWs(query));
    if (trimmed.empty()) {
        return hits;
    }

    const std::size_t fetch_cap = (limit > 400u) ? 2000u : (limit * 5u + 50u);
    const int fetch_limit = static_cast<int>(fetch_cap);

    struct Candidate {
        CommandRecord rec;
        bool via_fts = false;
        bool via_like = false;
    };
    std::map<std::string, Candidate> candidates;

    auto add_row = [&candidates](sqlite3_stmt* stmt, bool via_fts, bool via_like) {
        CommandRecord rec = ReadCommandRow(stmt);
        const auto it = candidates.find(rec.header_id);
        if (it == candidates.end()) {
            Candidate candidate;
            candidate.rec = std::move(rec);
            candidate.via_fts = via_fts;
            candidate.via_like = via_like;
            candidates.emplace(candidate.rec.header_id, std::move(candidate));
        } else {
            if (via_fts) {
                it->second.via_fts = true;
            }
            if (via_like) {
                it->second.via_like = true;
            }
        }
    };

    auto exec_query = [&](const std::string& sql, const std::vector<std::string>& binds, int int_limit, bool via_fts, bool via_like) {
        SqliteStmt stmt;
        if (!stmt.Prepare(db_, sql.c_str())) {
            return;
        }
        int bind_index = 1;
        for (const std::string& value : binds) {
            BindText(stmt.get(), bind_index, value);
            ++bind_index;
        }
        if (int_limit > 0) {
            sqlite3_bind_int(stmt.get(), bind_index, int_limit);
        }
        while (sqlite3_step(stmt.get()) == SQLITE_ROW) {
            add_row(stmt.get(), via_fts, via_like);
        }
    };

    const std::string cols(kCommandSelectCols);
    const std::string active_wb(active_workbench);
    const std::size_t exact_fetch_cap = std::max<std::size_t>(limit * 4u, 20u);
    const int exact_fetch_limit = static_cast<int>(exact_fetch_cap);
    const std::string workbench_pref_order =
        " ORDER BY CASE WHEN ? <> '' AND LOWER(c.workbench_id) = LOWER(?) THEN 0"
        " WHEN LOWER(c.workbench_id) IN ('catafrgeneralwks', 'catafrgeneral') THEN 1 ELSE 2 END,"
        " c.confidence DESC, c.header_id ASC";

    exec_query(
        "SELECT " + cols + " FROM commands c" + kCommandJoins +
            " WHERE c.header_id = ? COLLATE NOCASE LIMIT ?",
        {trimmed},
        5,
        false,
        false
    );

    exec_query(
        "SELECT " + cols +
            " FROM commands c" + kCommandJoins +
            " WHERE c.title_zh = ? COLLATE NOCASE OR c.title_en = ? COLLATE NOCASE"
            " OR EXISTS (SELECT 1 FROM command_aliases a WHERE a.header_id = c.header_id AND a.alias = ? COLLATE NOCASE)" +
            workbench_pref_order + " LIMIT ?",
        {trimmed, trimmed, trimmed, active_wb, active_wb},
        exact_fetch_limit,
        false,
        false
    );

    const std::string prefix_pattern = EscapeLike(trimmed) + "%";
    exec_query(
        "SELECT " + cols +
            " FROM commands c" + kCommandJoins +
            " WHERE c.header_id LIKE ? ESCAPE '\\'"
            " OR c.title_zh LIKE ? ESCAPE '\\'"
            " OR c.title_en LIKE ? ESCAPE '\\'"
            " OR EXISTS (SELECT 1 FROM command_aliases a WHERE a.header_id = c.header_id AND a.alias LIKE ? ESCAPE '\\')" +
            workbench_pref_order + " LIMIT ?",
        {prefix_pattern, prefix_pattern, prefix_pattern, prefix_pattern, active_wb, active_wb},
        fetch_limit,
        false,
        false
    );

    if (CountUtf8Codepoints(trimmed) >= 3u) {
        const std::string fts_term = QuoteFts5Term(trimmed);
        exec_query(
            "SELECT " + cols +
                " FROM commands_fts JOIN commands c ON c.header_id = commands_fts.header_id" +
                kCommandJoins +
                " WHERE commands_fts MATCH ? ORDER BY bm25(commands_fts) LIMIT ?",
            {fts_term},
            fetch_limit,
            true,
            false
        );
    } else {
        const std::string like_pattern = "%" + EscapeLike(trimmed) + "%";
        exec_query(
            "SELECT " + cols +
                " FROM commands c" + kCommandJoins +
                " WHERE c.header_id LIKE ? ESCAPE '\\'"
                " OR c.title_zh LIKE ? ESCAPE '\\'"
                " OR c.title_en LIKE ? ESCAPE '\\'"
                " OR c.short_help_zh LIKE ? ESCAPE '\\'"
                " OR c.short_help_en LIKE ? ESCAPE '\\'"
                " OR EXISTS (SELECT 1 FROM command_aliases a WHERE a.header_id = c.header_id AND a.alias LIKE ? ESCAPE '\\')" +
                workbench_pref_order + " LIMIT ?",
            {like_pattern, like_pattern, like_pattern, like_pattern, like_pattern, like_pattern, active_wb, active_wb},
            fetch_limit,
            false,
            true
        );
    }

    for (auto& kv : candidates) {
        Candidate& candidate = kv.second;
        CommandRecord& rec = candidate.rec;
        rec.aliases = FetchAliases(db_, rec.header_id);

        int tier = 300;
        const char* reason = candidate.via_like ? "like_substring" : "substring_match";
        if (IEqualsAscii(rec.header_id, trimmed)) {
            tier = 1000;
            reason = "exact_header_id";
        } else {
            bool exact_title_or_alias = IEqualsAscii(rec.title_zh, trimmed) || IEqualsAscii(rec.title_en, trimmed);
            if (!exact_title_or_alias) {
                for (const std::string& alias : rec.aliases) {
                    if (IEqualsAscii(alias, trimmed)) {
                        exact_title_or_alias = true;
                        break;
                    }
                }
            }
            if (exact_title_or_alias) {
                tier = 800;
                reason = "exact_title_or_alias";
            } else {
                bool prefix = StartsWithAscii(rec.header_id, trimmed) ||
                              StartsWithAscii(rec.title_zh, trimmed) ||
                              StartsWithAscii(rec.title_en, trimmed);
                if (!prefix) {
                    for (const std::string& alias : rec.aliases) {
                        if (StartsWithAscii(alias, trimmed)) {
                            prefix = true;
                            break;
                        }
                    }
                }
                if (prefix) {
                    tier = 600;
                    reason = "prefix_match";
                } else if (candidate.via_fts) {
                    tier = 400;
                    reason = "fts5_match";
                }
            }
        }

        const bool workbench_match = !active_workbench.empty() && IEqualsAscii(rec.workbench_id, active_workbench);
        SearchHit hit;
        hit.score = static_cast<double>(tier) +
                    (workbench_match ? 150.0
                                     : (IsGeneralWorkbench(rec.workbench_id) ? 75.0 : 0.0)) +
                    rec.confidence;
        hit.match_reason = reason;
        hit.cmd = std::move(rec);
        hits.push_back(std::move(hit));
    }

    std::sort(hits.begin(), hits.end(), [](const SearchHit& a, const SearchHit& b) {
        if (a.score != b.score) {
            return a.score > b.score;
        }
        return a.cmd.header_id < b.cmd.header_id;
    });
    if (hits.size() > limit) {
        hits.resize(limit);
    }
    return hits;
}

std::vector<CommandRecord> CommandCatalog::List(
    std::string_view workbench_id,
    std::size_t limit,
    std::size_t offset,
    std::size_t* out_total
) const {
    if (out_total != nullptr) {
        *out_total = 0u;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    std::vector<CommandRecord> items;
    if (!open_ || db_ == nullptr) {
        return items;
    }
    if (limit < 1u) {
        limit = 1u;
    } else if (limit > 2000u) {
        limit = 2000u;
    }

    const bool filter_workbench = !workbench_id.empty();
    const std::string count_sql = filter_workbench
        ? "SELECT COUNT(*) FROM commands WHERE workbench_id = ?;"
        : "SELECT COUNT(*) FROM commands;";
    {
        SqliteStmt count_stmt;
        if (count_stmt.Prepare(db_, count_sql.c_str())) {
            if (filter_workbench) {
                BindText(count_stmt.get(), 1, workbench_id);
            }
            if (sqlite3_step(count_stmt.get()) == SQLITE_ROW) {
                const sqlite3_int64 count = sqlite3_column_int64(count_stmt.get(), 0);
                if (out_total != nullptr && count > 0) {
                    *out_total = static_cast<std::size_t>(count);
                }
            }
        }
    }

    const std::string sql =
        std::string("SELECT ") + kCommandSelectCols +
        " FROM commands c" + kCommandJoins +
        (filter_workbench ? " WHERE c.workbench_id = ?" : "") +
        " ORDER BY c.header_id ASC LIMIT ? OFFSET ?;";
    SqliteStmt stmt;
    if (!stmt.Prepare(db_, sql.c_str())) {
        return items;
    }
    int bind_index = 1;
    if (filter_workbench) {
        BindText(stmt.get(), bind_index, workbench_id);
        ++bind_index;
    }
    const sqlite3_int64 limit64 = static_cast<sqlite3_int64>(limit);
    const sqlite3_int64 offset64 =
        offset > static_cast<std::size_t>(std::numeric_limits<sqlite3_int64>::max())
            ? std::numeric_limits<sqlite3_int64>::max()
            : static_cast<sqlite3_int64>(offset);
    sqlite3_bind_int64(stmt.get(), bind_index, limit64);
    sqlite3_bind_int64(stmt.get(), bind_index + 1, offset64);

    while (sqlite3_step(stmt.get()) == SQLITE_ROW) {
        CommandRecord rec = ReadCommandRow(stmt.get());
        rec.aliases = FetchAliases(db_, rec.header_id);
        items.push_back(std::move(rec));
    }
    return items;
}

std::vector<CatalogShortcutRecord> CommandCatalog::ListShortcuts(
    std::string_view source,
    std::size_t limit,
    std::size_t offset,
    std::size_t* out_total,
    std::size_t* out_user_count,
    std::size_t* out_default_count
) const {
    if (out_total != nullptr) {
        *out_total = 0u;
    }
    if (out_user_count != nullptr) {
        *out_user_count = 0u;
    }
    if (out_default_count != nullptr) {
        *out_default_count = 0u;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    std::vector<CatalogShortcutRecord> items;
    if (!open_ || db_ == nullptr) {
        return items;
    }
    if (limit < 1u) {
        limit = 1u;
    } else if (limit > 2000u) {
        limit = 2000u;
    }

    std::map<std::pair<std::string, std::string>, CatalogShortcutRecord> merged;

    {
        SqliteStmt stmt;
        const std::string shortcut_sql =
            std::string("SELECT c.header_id, c.accelerator, ") +
            "CASE WHEN c.source_file_name <> '' THEN COALESCE(sd.dir_path, '') || c.source_file_name "
            "ELSE c.source_file END, "
            "c.title_zh, c.title_en, c.workbench_id"
            " FROM commands c" + kCommandJoins +
            " WHERE TRIM(c.accelerator) <> '';";
        if (stmt.Prepare(db_, shortcut_sql.c_str())) {
            while (sqlite3_step(stmt.get()) == SQLITE_ROW) {
                CatalogShortcutRecord rec;
                rec.header_id = ColText(stmt.get(), 0);
                rec.accelerator = ColText(stmt.get(), 1);
                rec.source = "default";
                rec.source_file = ColText(stmt.get(), 2);
                rec.title_zh = ColText(stmt.get(), 3);
                rec.title_en = ColText(stmt.get(), 4);
                rec.workbench_id = ColText(stmt.get(), 5);
                if (rec.header_id.empty() || rec.accelerator.empty()) {
                    continue;
                }
                auto key = std::make_pair(ToLowerAscii(rec.header_id), ToLowerAscii(rec.accelerator));
                merged.emplace(std::move(key), std::move(rec));
            }
        }
    }
    {
        SqliteStmt stmt;
        if (stmt.Prepare(
                db_,
                "SELECT s.header_id, s.accelerator, s.source_file,"
                " COALESCE(c.title_zh,''), COALESCE(c.title_en,''), COALESCE(c.workbench_id,'')"
                " FROM user_shortcuts s"
                " LEFT JOIN commands c ON c.header_id = s.header_id COLLATE NOCASE;"
            )) {
            while (sqlite3_step(stmt.get()) == SQLITE_ROW) {
                CatalogShortcutRecord rec;
                rec.header_id = ColText(stmt.get(), 0);
                rec.accelerator = ColText(stmt.get(), 1);
                rec.source = "user";
                rec.source_file = ColText(stmt.get(), 2);
                rec.title_zh = ColText(stmt.get(), 3);
                rec.title_en = ColText(stmt.get(), 4);
                rec.workbench_id = ColText(stmt.get(), 5);
                if (rec.header_id.empty() || rec.accelerator.empty()) {
                    continue;
                }
                auto key = std::make_pair(ToLowerAscii(rec.header_id), ToLowerAscii(rec.accelerator));
                merged[std::move(key)] = std::move(rec);
            }
        }
    }

    std::vector<CatalogShortcutRecord> all;
    all.reserve(merged.size());
    std::size_t user_count = 0u;
    std::size_t default_count = 0u;
    for (auto& kv : merged) {
        if (kv.second.source == "user") {
            ++user_count;
        } else {
            ++default_count;
        }
        all.push_back(std::move(kv.second));
    }
    std::sort(all.begin(), all.end(), [](const CatalogShortcutRecord& a, const CatalogShortcutRecord& b) {
        const bool a_user = a.source == "user";
        const bool b_user = b.source == "user";
        if (a_user != b_user) {
            return a_user;
        }
        if (a.header_id != b.header_id) {
            return a.header_id < b.header_id;
        }
        return a.accelerator < b.accelerator;
    });

    if (out_user_count != nullptr) {
        *out_user_count = user_count;
    }
    if (out_default_count != nullptr) {
        *out_default_count = default_count;
    }

    const std::string filter = ToLowerAscii(source);
    std::vector<CatalogShortcutRecord> filtered;
    filtered.reserve(all.size());
    for (CatalogShortcutRecord& rec : all) {
        if (filter == "user" && rec.source != "user") {
            continue;
        }
        if (filter == "default" && rec.source != "default") {
            continue;
        }
        filtered.push_back(std::move(rec));
    }
    if (out_total != nullptr) {
        *out_total = filtered.size();
    }
    if (offset >= filtered.size()) {
        return items;
    }
    const std::size_t count = std::min(limit, filtered.size() - offset);
    items.reserve(count);
    for (std::size_t i = 0; i < count; ++i) {
        items.push_back(std::move(filtered[offset + i]));
    }
    return items;
}

CatalogStatus CommandCatalog::GetStatus() const {
    std::lock_guard<std::mutex> lock(mutex_);
    CatalogStatus status;
    status.db_path = db_path_;
    if (!open_ || db_ == nullptr) {
        return status;
    }
    status.open = true;
    status.commands_count = QueryCount(db_, "SELECT COUNT(*) FROM commands;");
    status.shortcuts_count = QueryCount(db_, "SELECT COUNT(*) FROM user_shortcuts;");
    status.last_scan_utc = QueryMeta(db_, "last_scan_utc");
    const std::string roots = QueryMeta(db_, "install_roots");
    if (!roots.empty()) {
        std::size_t start = 0;
        while (start <= roots.size()) {
            std::size_t newline = roots.find('\n', start);
            if (newline == std::string::npos) {
                newline = roots.size();
            }
            std::string item = roots.substr(start, newline - start);
            if (!item.empty()) {
                status.install_roots.push_back(std::move(item));
            }
            if (newline == roots.size()) {
                break;
            }
            start = newline + 1u;
        }
    }
    return status;
}

// ---------------------------------------------------------------------------
// JSON-RPC registration
// ---------------------------------------------------------------------------

void RegisterCatalogRpcMethods(rpc::JsonRpcDispatcher& dispatcher, CommandCatalog& catalog) {
    dispatcher.RegisterMethod(
        "catalog.status",
        [&catalog](yyjson_val* params, yyjson_mut_doc* out_doc) -> rpc::MethodResponse {
            rpc::MethodResponse resp;
            if (!IsOptionalParamsValid(params)) {
                resp.error = rpc::RpcError{rpc::kInvalidParams, "Invalid params: expected object, array, or null"};
                return resp;
            }
            const CatalogStatus status = catalog.GetStatus();
            yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
            yyjson_mut_obj_add_bool(out_doc, obj, "open", status.open);
            AddJsonStr(out_doc, obj, "db_path", status.db_path);
            yyjson_mut_obj_add_uint(out_doc, obj, "commands_count", static_cast<std::uint64_t>(status.commands_count));
            yyjson_mut_obj_add_uint(out_doc, obj, "shortcuts_count", static_cast<std::uint64_t>(status.shortcuts_count));
            AddJsonStr(out_doc, obj, "last_scan_utc", status.last_scan_utc);
            yyjson_mut_obj_add_val(out_doc, obj, "install_roots", BuildJsonStringArray(out_doc, status.install_roots));
            resp.result = obj;
            return resp;
        }
    );

    dispatcher.RegisterMethod(
        "catalog.scan",
        [&catalog](yyjson_val* params, yyjson_mut_doc* out_doc) -> rpc::MethodResponse {
            rpc::MethodResponse resp;
            ScanOptions opts;
            std::string param_error;
            if (!ParseScanOptionsFromJson(params, opts, param_error)) {
                resp.error = rpc::RpcError{rpc::kInvalidParams, std::move(param_error)};
                return resp;
            }
            ScanStats stats;
            std::string scan_error;
            if (!catalog.Scan(opts, &stats, &scan_error)) {
                resp.error = rpc::RpcError{
                    rpc::kInternalError,
                    scan_error.empty() ? std::string("catalog scan failed") : std::move(scan_error)
                };
                return resp;
            }
            resp.result = BuildScanResultJson(out_doc, stats);
            return resp;
        }
    );

    dispatcher.RegisterMethod(
        "catalog.scan_start",
        [&catalog](yyjson_val* params, yyjson_mut_doc* out_doc) -> rpc::MethodResponse {
            rpc::MethodResponse resp;
            ScanOptions opts;
            std::string param_error;
            if (!ParseScanOptionsFromJson(params, opts, param_error)) {
                resp.error = rpc::RpcError{rpc::kInvalidParams, std::move(param_error)};
                return resp;
            }
            const AsyncScanStartResult started = catalog.StartAsyncScan(opts);
            yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
            yyjson_mut_obj_add_bool(out_doc, obj, "started", started.started);
            yyjson_mut_obj_add_bool(out_doc, obj, "already_running", started.already_running);
            AddScanStatusCommonJson(out_doc, obj, started.status);
            resp.result = obj;
            return resp;
        }
    );

    dispatcher.RegisterMethod(
        "catalog.scan_status",
        [&catalog](yyjson_val* params, yyjson_mut_doc* out_doc) -> rpc::MethodResponse {
            rpc::MethodResponse resp;
            if (!IsOptionalParamsValid(params)) {
                resp.error = rpc::RpcError{rpc::kInvalidParams, "Invalid params: expected object, array, or null"};
                return resp;
            }
            const ScanProgressSnapshot status = catalog.GetScanStatus();
            yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
            AddScanStatusCommonJson(out_doc, obj, status);
            resp.result = obj;
            return resp;
        }
    );

    dispatcher.RegisterMethod(
        "catalog.search",
        [&catalog](yyjson_val* params, yyjson_mut_doc* out_doc) -> rpc::MethodResponse {
            rpc::MethodResponse resp;
            if (params == nullptr || !yyjson_is_obj(params)) {
                resp.error = rpc::RpcError{rpc::kInvalidParams, "Invalid params: expected JSON object"};
                return resp;
            }
            yyjson_val* query_val = yyjson_obj_get(params, "query");
            if (query_val == nullptr || !yyjson_is_str(query_val) || yyjson_get_len(query_val) == 0u) {
                resp.error = rpc::RpcError{rpc::kInvalidParams, "Invalid params: 'query' must be a non-empty string"};
                return resp;
            }
            const std::string_view query(yyjson_get_str(query_val), yyjson_get_len(query_val));

            std::string workbench;
            std::string param_error;
            if (!ReadOptionalString(params, "workbench_id", workbench, param_error)) {
                resp.error = rpc::RpcError{rpc::kInvalidParams, std::move(param_error)};
                return resp;
            }

            std::size_t limit = 20u;
            yyjson_val* limit_val = yyjson_obj_get(params, "limit");
            if (limit_val != nullptr && !yyjson_is_null(limit_val)) {
                if (yyjson_is_uint(limit_val)) {
                    const std::uint64_t raw_limit = yyjson_get_uint(limit_val);
                    if (raw_limit < 1u) {
                        limit = 1u;
                    } else if (raw_limit > 100u) {
                        limit = 100u;
                    } else {
                        limit = static_cast<std::size_t>(raw_limit);
                    }
                } else if (yyjson_is_sint(limit_val)) {
                    const std::int64_t raw_limit = yyjson_get_sint(limit_val);
                    if (raw_limit < 1) {
                        limit = 1u;
                    } else if (raw_limit > 100) {
                        limit = 100u;
                    } else {
                        limit = static_cast<std::size_t>(raw_limit);
                    }
                } else {
                    resp.error = rpc::RpcError{rpc::kInvalidParams, "Invalid params: 'limit' must be an integer"};
                    return resp;
                }
            }

            const std::vector<SearchHit> hits = catalog.Search(query, workbench, limit);
            yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
            AddJsonStr(out_doc, obj, "query", query);
            yyjson_mut_val* hits_arr = yyjson_mut_arr(out_doc);
            for (const SearchHit& hit : hits) {
                yyjson_mut_val* hit_obj = yyjson_mut_obj(out_doc);
                yyjson_mut_obj_add_val(out_doc, hit_obj, "command", BuildCommandJson(out_doc, hit.cmd));
                yyjson_mut_obj_add_val(out_doc, hit_obj, "score", yyjson_mut_real(out_doc, hit.score));
                AddJsonStr(out_doc, hit_obj, "match_reason", hit.match_reason);
                yyjson_mut_arr_add_val(hits_arr, hit_obj);
            }
            yyjson_mut_obj_add_val(out_doc, obj, "hits", hits_arr);
            resp.result = obj;
            return resp;
        }
    );

    dispatcher.RegisterMethod(
        "catalog.list",
        [&catalog](yyjson_val* params, yyjson_mut_doc* out_doc) -> rpc::MethodResponse {
            rpc::MethodResponse resp;
            if (params != nullptr && !yyjson_is_null(params) && !yyjson_is_obj(params)) {
                resp.error = rpc::RpcError{rpc::kInvalidParams, "Invalid params: expected JSON object"};
                return resp;
            }

            std::string workbench;
            std::string param_error;
            if (params != nullptr && yyjson_is_obj(params)) {
                if (!ReadOptionalString(params, "workbench_id", workbench, param_error)) {
                    resp.error = rpc::RpcError{rpc::kInvalidParams, std::move(param_error)};
                    return resp;
                }
            }

            const auto read_int_param = [&](const char* key,
                                            std::uint64_t default_value,
                                            std::uint64_t min_value,
                                            std::uint64_t max_value,
                                            std::uint64_t& out,
                                            std::string& error) -> bool {
                out = default_value;
                if (params == nullptr || !yyjson_is_obj(params)) {
                    return true;
                }
                yyjson_val* val = yyjson_obj_get(params, key);
                if (val == nullptr || yyjson_is_null(val)) {
                    return true;
                }
                if (yyjson_is_uint(val)) {
                    out = yyjson_get_uint(val);
                } else if (yyjson_is_sint(val)) {
                    const std::int64_t raw = yyjson_get_sint(val);
                    out = raw < 0 ? min_value : static_cast<std::uint64_t>(raw);
                } else {
                    error = std::string("Invalid params: '") + key + "' must be an integer";
                    return false;
                }
                if (out < min_value) {
                    out = min_value;
                } else if (out > max_value) {
                    out = max_value;
                }
                return true;
            };

            std::uint64_t limit_raw = 500u;
            std::uint64_t offset_raw = 0u;
            if (!read_int_param("limit", 500u, 1u, 2000u, limit_raw, param_error) ||
                !read_int_param(
                    "offset",
                    0u,
                    0u,
                    static_cast<std::uint64_t>(std::numeric_limits<std::size_t>::max()),
                    offset_raw,
                    param_error
                )) {
                resp.error = rpc::RpcError{rpc::kInvalidParams, std::move(param_error)};
                return resp;
            }

            const std::size_t limit = static_cast<std::size_t>(limit_raw);
            const std::size_t offset = static_cast<std::size_t>(offset_raw);
            std::size_t total = 0u;
            const std::vector<CommandRecord> items = catalog.List(workbench, limit, offset, &total);

            yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
            yyjson_mut_obj_add_uint(out_doc, obj, "total", static_cast<std::uint64_t>(total));
            yyjson_mut_obj_add_uint(out_doc, obj, "offset", static_cast<std::uint64_t>(offset));
            yyjson_mut_obj_add_uint(out_doc, obj, "limit", static_cast<std::uint64_t>(limit));
            yyjson_mut_val* items_arr = yyjson_mut_arr(out_doc);
            for (const CommandRecord& cmd : items) {
                yyjson_mut_arr_add_val(items_arr, BuildCommandJson(out_doc, cmd));
            }
            yyjson_mut_obj_add_val(out_doc, obj, "items", items_arr);
            resp.result = obj;
            return resp;
        }
    );

    dispatcher.RegisterMethod(
        "catalog.shortcuts",
        [&catalog](yyjson_val* params, yyjson_mut_doc* out_doc) -> rpc::MethodResponse {
            rpc::MethodResponse resp;
            if (params != nullptr && !yyjson_is_null(params) && !yyjson_is_obj(params)) {
                resp.error = rpc::RpcError{rpc::kInvalidParams, "Invalid params: expected JSON object"};
                return resp;
            }

            std::string source = "all";
            std::string param_error;
            if (params != nullptr && yyjson_is_obj(params)) {
                std::string raw_source;
                if (!ReadOptionalString(params, "source", raw_source, param_error)) {
                    resp.error = rpc::RpcError{rpc::kInvalidParams, std::move(param_error)};
                    return resp;
                }
                if (!raw_source.empty()) {
                    const std::string lower_source = ToLowerAscii(raw_source);
                    if (lower_source != "all" && lower_source != "user" && lower_source != "default") {
                        resp.error = rpc::RpcError{
                            rpc::kInvalidParams,
                            "Invalid params: 'source' must be one of \"\", \"all\", \"user\", or \"default\""
                        };
                        return resp;
                    }
                    source = lower_source;
                }
            }

            std::uint64_t limit_raw = 500u;
            std::uint64_t offset_raw = 0u;
            if (!ReadOptionalIntParam(params, "limit", 500u, 1u, 2000u, limit_raw, param_error) ||
                !ReadOptionalIntParam(
                    params,
                    "offset",
                    0u,
                    0u,
                    static_cast<std::uint64_t>(std::numeric_limits<std::size_t>::max()),
                    offset_raw,
                    param_error
                )) {
                resp.error = rpc::RpcError{rpc::kInvalidParams, std::move(param_error)};
                return resp;
            }

            const std::size_t limit = static_cast<std::size_t>(limit_raw);
            const std::size_t offset = static_cast<std::size_t>(offset_raw);
            std::size_t total = 0u;
            std::size_t user_count = 0u;
            std::size_t default_count = 0u;
            const std::vector<CatalogShortcutRecord> items = catalog.ListShortcuts(
                source,
                limit,
                offset,
                &total,
                &user_count,
                &default_count
            );

            yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
            yyjson_mut_obj_add_uint(out_doc, obj, "total", static_cast<std::uint64_t>(total));
            yyjson_mut_obj_add_uint(out_doc, obj, "user_count", static_cast<std::uint64_t>(user_count));
            yyjson_mut_obj_add_uint(out_doc, obj, "default_count", static_cast<std::uint64_t>(default_count));
            yyjson_mut_obj_add_uint(out_doc, obj, "offset", static_cast<std::uint64_t>(offset));
            yyjson_mut_obj_add_uint(out_doc, obj, "limit", static_cast<std::uint64_t>(limit));
            yyjson_mut_val* items_arr = yyjson_mut_arr(out_doc);
            for (const CatalogShortcutRecord& rec : items) {
                yyjson_mut_val* item_obj = yyjson_mut_obj(out_doc);
                AddJsonStr(out_doc, item_obj, "header_id", rec.header_id);
                AddJsonStr(out_doc, item_obj, "accelerator", rec.accelerator);
                AddJsonStr(out_doc, item_obj, "source", rec.source);
                AddJsonStr(out_doc, item_obj, "source_file", rec.source_file);
                AddJsonStr(out_doc, item_obj, "title_zh", rec.title_zh);
                AddJsonStr(out_doc, item_obj, "title_en", rec.title_en);
                AddJsonStr(out_doc, item_obj, "workbench_id", rec.workbench_id);
                yyjson_mut_arr_add_val(items_arr, item_obj);
            }
            yyjson_mut_obj_add_val(out_doc, obj, "items", items_arr);
            resp.result = obj;
            return resp;
        }
    );

    dispatcher.RegisterMethod(
        "catalog.get",
        [&catalog](yyjson_val* params, yyjson_mut_doc* out_doc) -> rpc::MethodResponse {
            rpc::MethodResponse resp;
            if (params == nullptr || !yyjson_is_obj(params)) {
                resp.error = rpc::RpcError{rpc::kInvalidParams, "Invalid params: expected JSON object"};
                return resp;
            }
            yyjson_val* header_val = yyjson_obj_get(params, "header_id");
            if (header_val == nullptr || !yyjson_is_str(header_val) || yyjson_get_len(header_val) == 0u) {
                resp.error = rpc::RpcError{rpc::kInvalidParams, "Invalid params: 'header_id' must be a non-empty string"};
                return resp;
            }
            const std::string_view header_id(yyjson_get_str(header_val), yyjson_get_len(header_val));
            const std::optional<CommandRecord> record = catalog.GetByHeaderId(header_id);

            yyjson_mut_val* obj = yyjson_mut_obj(out_doc);
            yyjson_mut_obj_add_bool(out_doc, obj, "found", record.has_value());
            if (record.has_value()) {
                yyjson_mut_obj_add_val(out_doc, obj, "command", BuildCommandJson(out_doc, *record));
            }
            resp.result = obj;
            return resp;
        }
    );
}

} // namespace uclc::catia
