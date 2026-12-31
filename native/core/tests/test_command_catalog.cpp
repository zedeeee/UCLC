#include "doctest.h"

#include "catia/command_catalog.hpp"
#include "json_rpc.hpp"

#include <chrono>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <span>
#include <string>
#include <string_view>
#include <system_error>
#include <thread>
#include <utility>
#include <vector>

#include <windows.h>

#include "yyjson.h"
#include "sqlite3.h"

namespace {

std::string WideToUtf8Test(std::wstring_view wide) {
    if (wide.empty()) {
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

std::string EncodeWithCodePage(UINT code_page, std::wstring_view wide) {
    if (wide.empty()) {
        return {};
    }
    const int needed = WideCharToMultiByte(
        code_page,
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
        code_page,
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

void WriteBytes(const std::filesystem::path& path, std::string_view data) {
    std::ofstream out(path, std::ios::binary | std::ios::trunc);
    if (!data.empty()) {
        out.write(data.data(), static_cast<std::streamsize>(data.size()));
    }
}

void ExecRawSql(const std::string& db_path, const std::string& sql) {
    sqlite3* db = nullptr;
    REQUIRE(sqlite3_open_v2(db_path.c_str(), &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nullptr) == SQLITE_OK);
    char* error_message = nullptr;
    const int rc = sqlite3_exec(db, sql.c_str(), nullptr, nullptr, &error_message);
    if (error_message != nullptr) {
        const std::string message = error_message;
        sqlite3_free(error_message);
        sqlite3_close(db);
        INFO(message);
        REQUIRE(rc == SQLITE_OK);
        return;
    }
    sqlite3_close(db);
    REQUIRE(rc == SQLITE_OK);
}

long long QueryRawInt(const std::string& db_path, const std::string& sql) {
    sqlite3* db = nullptr;
    if (sqlite3_open_v2(db_path.c_str(), &db, SQLITE_OPEN_READWRITE, nullptr) != SQLITE_OK) {
        if (db != nullptr) {
            sqlite3_close(db);
        }
        return -1;
    }
    sqlite3_stmt* stmt = nullptr;
    if (sqlite3_prepare_v2(db, sql.c_str(), -1, &stmt, nullptr) != SQLITE_OK) {
        sqlite3_close(db);
        return -1;
    }
    long long value = -1;
    if (sqlite3_step(stmt) == SQLITE_ROW) {
        value = sqlite3_column_int64(stmt, 0);
    }
    sqlite3_finalize(stmt);
    sqlite3_close(db);
    return value;
}

std::string QueryRawText(const std::string& db_path, const std::string& sql) {
    sqlite3* db = nullptr;
    if (sqlite3_open_v2(db_path.c_str(), &db, SQLITE_OPEN_READWRITE, nullptr) != SQLITE_OK) {
        if (db != nullptr) {
            sqlite3_close(db);
        }
        return {};
    }
    sqlite3_stmt* stmt = nullptr;
    if (sqlite3_prepare_v2(db, sql.c_str(), -1, &stmt, nullptr) != SQLITE_OK) {
        sqlite3_close(db);
        return {};
    }
    std::string value;
    if (sqlite3_step(stmt) == SQLITE_ROW) {
        const unsigned char* text = sqlite3_column_text(stmt, 0);
        if (text != nullptr) {
            value.assign(
                reinterpret_cast<const char*>(text),
                static_cast<std::size_t>(sqlite3_column_bytes(stmt, 0))
            );
        }
    }
    sqlite3_finalize(stmt);
    sqlite3_close(db);
    return value;
}

void AppendU16Le(std::vector<std::uint8_t>& out, std::uint16_t value) {
    out.push_back(static_cast<std::uint8_t>(value & 0xFFu));
    out.push_back(static_cast<std::uint8_t>((value >> 8) & 0xFFu));
}

void AppendAsciiBytes(std::vector<std::uint8_t>& out, std::string_view text) {
    for (char ch : text) {
        out.push_back(static_cast<std::uint8_t>(static_cast<unsigned char>(ch)));
    }
}

void AppendMarker(std::vector<std::uint8_t>& out, std::uint8_t first) {
    out.push_back(first);
    out.push_back(0x02u);
    out.push_back(0x00u);
    out.push_back(0x00u);
    out.push_back(0x00u);
    out.push_back(0x00u);
}

void AppendLenAscii(std::vector<std::uint8_t>& out, std::string_view text) {
    AppendU16Le(out, static_cast<std::uint16_t>(text.size()));
    AppendAsciiBytes(out, text);
}

void AppendLenUtf16(std::vector<std::uint8_t>& out, std::wstring_view wide) {
    std::vector<std::uint8_t> bytes;
    bytes.reserve(wide.size() * 2u);
    for (wchar_t ch : wide) {
        const std::uint16_t value = static_cast<std::uint16_t>(ch);
        bytes.push_back(static_cast<std::uint8_t>(value & 0xFFu));
        bytes.push_back(static_cast<std::uint8_t>((value >> 8) & 0xFFu));
    }
    AppendU16Le(out, static_cast<std::uint16_t>(bytes.size()));
    out.insert(out.end(), bytes.begin(), bytes.end());
}

std::span<const std::uint8_t> SpanOf(const std::vector<std::uint8_t>& bytes) {
    return std::span<const std::uint8_t>(bytes.data(), bytes.size());
}

std::string JsonEscape(std::string_view s) {
    std::string out;
    out.reserve(s.size() + 8u);
    for (char ch : s) {
        switch (ch) {
        case '\\':
            out += "\\\\";
            break;
        case '"':
            out += "\\\"";
            break;
        case '\n':
            out += "\\n";
            break;
        case '\r':
            out += "\\r";
            break;
        case '\t':
            out += "\\t";
            break;
        default:
            out.push_back(ch);
            break;
        }
    }
    return out;
}

uclc::rpc::YyjsonDocPtr ParseJson(std::string_view json) {
    return uclc::rpc::YyjsonDocPtr(yyjson_read(json.data(), json.size(), YYJSON_READ_NOFLAG));
}

bool HasString(const std::vector<std::string>& values, std::string_view target) {
    for (const std::string& value : values) {
        if (std::string_view(value) == target) {
            return true;
        }
    }
    return false;
}

bool HasWarningContaining(const std::vector<std::string>& warnings, std::string_view needle) {
    for (const std::string& warning : warnings) {
        if (warning.find(needle) != std::string::npos) {
            return true;
        }
    }
    return false;
}

void WriteMinimalMsgCatalog(const std::filesystem::path& arch_dir, const std::wstring& header_id) {
    const std::filesystem::path msg = arch_dir / L"resources" / L"msgcatalog";
    std::error_code ec;
    std::filesystem::create_directories(msg, ec);
    const std::wstring content =
        header_id + L".Title = \"Pad\";\n" + header_id + L".ShortHelp = \"Create a pad\";\n";
    WriteBytes(msg / L"PartDesign.CATNls", WideToUtf8Test(content));
}

bool HasShortcut(
    const std::vector<uclc::catia::ExtractedShortcut>& list,
    std::string_view header,
    std::string_view accel
) {
    for (const auto& item : list) {
        if (std::string_view(item.header_id) == header && std::string_view(item.accelerator) == accel) {
            return true;
        }
    }
    return false;
}

bool HitHasHeader(const std::vector<uclc::catia::SearchHit>& hits, std::string_view header) {
    for (const auto& hit : hits) {
        if (std::string_view(hit.cmd.header_id) == header) {
            return true;
        }
    }
    return false;
}

std::string KvValue(const std::vector<uclc::catia::CatKvEntry>& entries, std::string_view key) {
    for (const auto& entry : entries) {
        if (std::string_view(entry.key) == key) {
            return entry.value;
        }
    }
    return {};
}

struct TempDir {
    std::filesystem::path path;

    TempDir() {
        std::error_code ec;
        const std::filesystem::path base = std::filesystem::temp_directory_path(ec);
        const auto stamp = static_cast<long long>(
            std::chrono::steady_clock::now().time_since_epoch().count()
        );
        const auto pid = static_cast<unsigned long>(GetCurrentProcessId());
        const std::wstring name =
            L"uclc_cmd_catalog_test_" + std::to_wstring(pid) + L"_" + std::to_wstring(stamp);
        path = base / name;
        std::filesystem::create_directories(path, ec);
    }

    ~TempDir() {
        std::error_code ec;
        std::filesystem::remove_all(path, ec);
    }

    TempDir(const TempDir&) = delete;
    TempDir& operator=(const TempDir&) = delete;
};

struct SyntheticTree {
    std::string install_root_utf8;
    std::string settings_dir_utf8;
    std::string db_path_utf8;
};

SyntheticTree BuildSyntheticTree(const std::filesystem::path& base) {
    const std::filesystem::path install = base / L"install";
    const std::filesystem::path msg = install / L"win_b64" / L"resources" / L"msgcatalog";
    const std::filesystem::path zh = msg / L"Simplified_Chinese";
    const std::filesystem::path en = msg / L"English";
    const std::filesystem::path dict = install / L"win_b64" / L"dictionary";
    const std::filesystem::path bin = install / L"win_b64" / L"code" / L"bin";
    const std::filesystem::path settings = base / L"settings";

    std::error_code ec;
    std::filesystem::create_directories(zh, ec);
    std::filesystem::create_directories(en, ec);
    std::filesystem::create_directories(dict, ec);
    std::filesystem::create_directories(bin, ec);
    std::filesystem::create_directories(settings, ec);

    WriteBytes(
        zh / L"PartDesign.CATNls",
        EncodeWithCodePage(
            936u,
            L"CATPadHdr.Title = \"拉伸凸台\";\n"
            L"CATPadHdr.ShortHelp = \"创建拉伸凸台特征\";\n"
            L"CATPocketHdr.Title = \"凹槽\";\n"
            L"CATPocketHdr.ShortHelp = \"切除材料形成凹槽\";\n"
            L"CATFilletHdr.Title = \"倒圆角\";\n"
            L"CATFilletHdr.ShortHelp = \"对边进行圆角处理\";\n"
        )
    );
    WriteBytes(
        en / L"PartDesign.CATNls",
        "CATPadHdr.Title = \"Pad\";\n"
        "CATPadHdr.ShortHelp = \"Create a pad\";\n"
        "CATPocketHdr.Title = \"Pocket\";\n"
        "CATPocketHdr.ShortHelp = \"Pocket cut profile\";\n"
        "CATFilletHdr.Title = \"Edge Fillet\";\n"
    );
    WriteBytes(
        zh / L"PartDesign.CATRsc",
        "CATPadHdr.Icon.Normal = \"I_Pad\";\n"
        "CATPadHdr.Accelerator = \"Ctrl+U\";\n"
        "CATPadHdr.Alias = \"PadExtrude\";\n"
    );
    WriteBytes(
        en / L"PartDesignAlias.CATRsc",
        "CATPadHdr = \"PadAlias\";\n"
    );
    WriteBytes(
        en / L"Sketcher.CATNls",
        "CATSketchHdr.Title = \"Sketch\";\n"
        "CATSketchHdr.ShortHelp = \"Create a sketch profile\";\n"
        "OpenInNewWnd.Title = \"Open in New Window\";\n"
        "OpenInNewWnd.ShortHelp = \"Open document in a new window\";\n"
    );
    WriteBytes(
        dict / L"commands.dic",
        "// local command dictionary\n"
        "CATDicOnlyHdr\n"
    );

    std::string dll;
    dll.push_back('M');
    dll.push_back('Z');
    dll.push_back(static_cast<char>(0x90));
    dll.push_back('\0');
    dll += "CATPadHdr";
    dll.push_back('\0');
    dll += "CATDllOnlyHdr";
    dll.push_back('\0');
    dll += "CATDllOnlyHdr";
    dll.push_back('\0');
    dll += "CATDicOnlyHdr";
    dll.push_back('\0');
    dll += "unrelated_ascii_blob";
    std::vector<std::uint8_t> dll_bytes;
    AppendAsciiBytes(dll_bytes, dll);
    WriteBytes(
        bin / L"PartDesign.dll",
        std::string_view(reinterpret_cast<const char*>(dll_bytes.data()), dll_bytes.size())
    );

    std::vector<std::uint8_t> settings_bytes;
    AppendMarker(settings_bytes, 0xE0u);
    AppendLenAscii(settings_bytes, "CATPadHdr");
    AppendLenAscii(settings_bytes, "Ctrl+U");
    AppendMarker(settings_bytes, 0xA0u);
    AppendLenUtf16(settings_bytes, L"CATSketchHdr");
    AppendLenUtf16(settings_bytes, L"Ctrl+Shift+S");
    WriteBytes(
        settings / L"user.CATSettings",
        std::string_view(
            reinterpret_cast<const char*>(settings_bytes.data()),
            settings_bytes.size()
        )
    );

    SyntheticTree tree;
    tree.install_root_utf8 = WideToUtf8Test(install.wstring());
    tree.settings_dir_utf8 = WideToUtf8Test(settings.wstring());
    tree.db_path_utf8 = WideToUtf8Test((base / L"db" / L"catalog.sqlite").wstring());
    return tree;
}

uclc::catia::ScanProgressSnapshot WaitForScanCompletion(
    uclc::catia::CommandCatalog& catalog,
    std::uint64_t expected_job_id,
    int timeout_ms = 10000
) {
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeout_ms);
    while (std::chrono::steady_clock::now() < deadline) {
        const uclc::catia::ScanProgressSnapshot status = catalog.GetScanStatus();
        if (!status.running && status.job_id == expected_job_id &&
            (status.state == "done" || status.state == "error")) {
            return status;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
    return catalog.GetScanStatus();
}

} // namespace

TEST_CASE("command_catalog: DecodeCatiaTextToUtf8 handles BOM, UTF-8, CP936, CP1252") {
    using uclc::catia::DecodeCatiaTextToUtf8;

    CHECK(DecodeCatiaTextToUtf8("").empty());
    CHECK(DecodeCatiaTextToUtf8("\xEF\xBB\xBF").empty());
    CHECK(DecodeCatiaTextToUtf8("\xEF\xBB\xBF" "Hello") == "Hello");
    CHECK(DecodeCatiaTextToUtf8("\xEF\xBB\xBF" "凸台") == "凸台");
    CHECK(DecodeCatiaTextToUtf8("凸台") == "凸台");
    CHECK(DecodeCatiaTextToUtf8("plain ascii") == "plain ascii");

    const std::string gbk_fillet = EncodeWithCodePage(936u, L"倒圆角");
    REQUIRE_FALSE(gbk_fillet.empty());
    CHECK(DecodeCatiaTextToUtf8(gbk_fillet) == "倒圆角");

    const std::string gbk_pad = EncodeWithCodePage(936u, L"拉伸凸台");
    REQUIRE_FALSE(gbk_pad.empty());
    CHECK(DecodeCatiaTextToUtf8(gbk_pad) == "拉伸凸台");

    std::string cp1252 = "caf";
    cp1252.push_back(static_cast<char>(0xE9));
    CHECK(DecodeCatiaTextToUtf8(cp1252) == "café");
}

TEST_CASE("command_catalog: ParseCatEnvText expands %VAR% recursively and splits roots") {
    SetEnvironmentVariableW(L"UCLC_CAT_ENV_TEST", L"C:\\FromWinEnv");

    const std::string env_text =
        "# comment line\n"
        "! bang comment\n"
        "MYROOT=C:\\CATIA\\B29\n"
        "OTHER=C:\\Other\n"
        "CATInstallPath=%MYROOT%\\win_b64;%OTHER%\\x;\n"
        "CATMsgCatalogPath=%MYROOT%\\msg\n"
        "CATDictionaryPath=%UCLC_CAT_ENV_TEST%\\dict\n"
        "CATUserSettingPath=%CYCLE_A%\n"
        "CYCLE_A=%CYCLE_B%\n"
        "CYCLE_B=%CYCLE_A%\n";

    const uclc::catia::CatEnvPaths paths = uclc::catia::ParseCatEnvText(env_text);
    SetEnvironmentVariableW(L"UCLC_CAT_ENV_TEST", nullptr);

    REQUIRE(paths.install_roots.size() == 2u);
    CHECK(paths.install_roots[0] == "C:\\CATIA\\B29\\win_b64");
    CHECK(paths.install_roots[1] == "C:\\Other\\x");

    REQUIRE(paths.msg_catalog_paths.size() == 1u);
    CHECK(paths.msg_catalog_paths[0] == "C:\\CATIA\\B29\\msg");

    REQUIRE(paths.dict_paths.size() == 1u);
    CHECK(paths.dict_paths[0] == "C:\\FromWinEnv\\dict");

    REQUIRE(paths.user_setting_paths.size() == 1u);
    CHECK(paths.user_setting_paths[0].find("CYCLE") != std::string::npos);
}

TEST_CASE("command_catalog: ParseCatKvText handles comments, escapes, concat, unquoted") {
    const std::string text =
        "// line comment\n"
        "/* block\n"
        "   comment */\n"
        "CATPadHdr.Title = \"Pad\" \" \";\n"
        "CATPadHdr.ShortHelp = \"Create a pad\\nfeature\";\n"
        "CATPadHdr.Icon.Normal = \"I_Pad\";\n"
        "CATMulti.Title = \"line one \"\n"
        "  \"line two\";\n"
        "CATEscaped.Title = \"say \\\"hi\\\" \\\\ done\";\n"
        "CATUnquoted.Title = SimpleToken;\n"
        "CATEmpty.Title = \"\";\n";

    const auto entries = uclc::catia::ParseCatKvText(text);
    REQUIRE(entries.size() == 7u);
    CHECK(KvValue(entries, "CATPadHdr.Title") == "Pad ");
    CHECK(KvValue(entries, "CATPadHdr.ShortHelp") == "Create a pad\nfeature");
    CHECK(KvValue(entries, "CATPadHdr.Icon.Normal") == "I_Pad");
    CHECK(KvValue(entries, "CATMulti.Title") == "line one line two");
    CHECK(KvValue(entries, "CATEscaped.Title") == "say \"hi\" \\ done");
    CHECK(KvValue(entries, "CATUnquoted.Title") == "SimpleToken");
    CHECK(KvValue(entries, "CATEmpty.Title").empty());
}

TEST_CASE("command_catalog: ParseBinaryCatSettingsAccelerators is bounds-safe and parses markers") {
    using uclc::catia::ParseBinaryCatSettingsAccelerators;

    std::vector<std::uint8_t> buffer;
    AppendMarker(buffer, 0xE0u);
    AppendLenAscii(buffer, "CATPadHdr");
    AppendLenAscii(buffer, "Ctrl+U");
    AppendMarker(buffer, 0xA0u);
    AppendLenUtf16(buffer, L"CATSketchHdr");
    AppendLenUtf16(buffer, L"F2");
    buffer.push_back(0xFFu);
    buffer.push_back(0x00u);
    buffer.push_back(0x00u);
    AppendAsciiBytes(buffer, "CATFilletHdr");
    buffer.push_back(0x00u);
    buffer.push_back(0x00u);
    buffer.push_back(0x00u);
    buffer.push_back(0x00u);
    AppendAsciiBytes(buffer, "Ctrl+Shift+F");

    const auto parsed = ParseBinaryCatSettingsAccelerators(SpanOf(buffer));
    REQUIRE(parsed.size() == 3u);
    CHECK(HasShortcut(parsed, "CATPadHdr", "Ctrl+U"));
    CHECK(HasShortcut(parsed, "CATSketchHdr", "F2"));
    CHECK(HasShortcut(parsed, "CATFilletHdr", "Ctrl+Shift+F"));

    CHECK(ParseBinaryCatSettingsAccelerators(std::span<const std::uint8_t>()).empty());

    for (std::size_t cut = 0; cut <= buffer.size(); ++cut) {
        const auto partial = ParseBinaryCatSettingsAccelerators(
            std::span<const std::uint8_t>(buffer.data(), cut)
        );
        CHECK(partial.size() <= 3u);
    }

    std::vector<std::uint8_t> corrupt = {0xE0u, 0x02u, 0x00u, 0x00u, 0x00u, 0x00u, 0xFFu, 0xFFu};
    CHECK(ParseBinaryCatSettingsAccelerators(SpanOf(corrupt)).empty());

    std::uint32_t state = 0x12345678u;
    for (int iter = 0; iter < 200; ++iter) {
        state = state * 1664525u + 1013904223u;
        const std::size_t len = static_cast<std::size_t>(state % 257u);
        std::vector<std::uint8_t> junk(len, 0u);
        for (std::size_t i = 0; i < len; ++i) {
            state = state * 1664525u + 1013904223u;
            junk[i] = static_cast<std::uint8_t>((state >> 16) & 0xFFu);
        }
        if (len >= 8u && (iter % 3) == 0) {
            junk[0] = 0xE0u;
            junk[1] = 0x02u;
            junk[2] = 0x00u;
            junk[3] = 0x00u;
            junk[4] = 0x00u;
            junk[5] = 0x00u;
        }
        const auto junk_parsed = ParseBinaryCatSettingsAccelerators(
            std::span<const std::uint8_t>(junk.data(), junk.size())
        );
        CHECK(junk_parsed.size() <= 16u);
    }
}

TEST_CASE("command_catalog: ExtractDicHeaders, ExtractDllAsciiHeaders, codepoints, FTS quoting") {
    const std::string dic =
        "// comment CATIgnoredHdr\n"
        "CATPadHdr\n"
        "MySketchCmdHdr \"description\"\n"
        "# hash comment\n"
        "PadCommandHeader\n"
        "not_a_header\n";
    const auto dic_headers = uclc::catia::ExtractDicHeaders(dic);
    REQUIRE(dic_headers.size() == 3u);
    CHECK(dic_headers[0] == "CATPadHdr");
    CHECK(dic_headers[1] == "MySketchCmdHdr");
    CHECK(dic_headers[2] == "PadCommandHeader");

    std::string dll;
    dll.push_back('M');
    dll.push_back('Z');
    dll.push_back(static_cast<char>(0x90));
    dll.push_back('\0');
    dll += "CATPadHdr";
    dll.push_back('\0');
    dll += "CATPadHdr";
    dll.push_back('\0');
    dll += "CATDllOnlyHdr";
    dll.push_back('\0');
    dll += "plain text noise";
    std::vector<std::uint8_t> dll_bytes;
    AppendAsciiBytes(dll_bytes, dll);
    const auto dll_headers = uclc::catia::ExtractDllAsciiHeaders(SpanOf(dll_bytes));
    REQUIRE(dll_headers.size() == 2u);
    CHECK(dll_headers[0] == "CATPadHdr");
    CHECK(dll_headers[1] == "CATDllOnlyHdr");

    CHECK(uclc::catia::CountUtf8Codepoints("") == 0u);
    CHECK(uclc::catia::CountUtf8Codepoints("abc") == 3u);
    CHECK(uclc::catia::CountUtf8Codepoints("凸台") == 2u);
    CHECK(uclc::catia::CountUtf8Codepoints("a凸") == 2u);

    CHECK(uclc::catia::QuoteFts5Term("Pad") == "\"Pad\"");
    CHECK(uclc::catia::QuoteFts5Term("foo\"bar*OR") == "\"foo\"\"bar*OR\"");
}

TEST_CASE("command_catalog: synthetic CATIA tree scan persists and searches") {
    TempDir temp;
    const SyntheticTree tree = BuildSyntheticTree(temp.path);
    const std::string& db_path = tree.db_path_utf8;

    uclc::catia::CommandCatalog catalog(db_path);
    std::string error;
    REQUIRE(catalog.Open(&error));
    CHECK(error.empty());

    const auto initial_status = catalog.GetStatus();
    CHECK(initial_status.open);
    CHECK(initial_status.db_path == db_path);
    CHECK(initial_status.commands_count == 0u);

    uclc::catia::ScanOptions opts;
    opts.install_roots = {tree.install_root_utf8};
    opts.settings_dirs = {tree.settings_dir_utf8};
    opts.full_rebuild = true;
    opts.scan_dlls = true;

    uclc::catia::ScanStats stats;
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK(error.empty());
    CHECK(stats.files_scanned == 8u);
    CHECK(stats.commands_total == 7u);
    CHECK(stats.aliases_total == 2u);
    CHECK(stats.shortcuts_total == 2u);
    REQUIRE(stats.scanned_roots.size() == 2u);
    CHECK(stats.warnings.empty());

    const auto status = catalog.GetStatus();
    CHECK(status.open);
    CHECK(status.commands_count == 7u);
    CHECK(status.shortcuts_count == 2u);
    CHECK_FALSE(status.last_scan_utc.empty());
    REQUIRE(status.install_roots.size() == 1u);
    CHECK(status.install_roots[0] == tree.install_root_utf8);

    catalog.Close();
    CHECK_FALSE(catalog.GetStatus().open);

    uclc::catia::CommandCatalog reopened(db_path);
    std::string reopen_error;
    REQUIRE(reopened.Open(&reopen_error));
    CHECK(reopen_error.empty());

    const auto pad = reopened.GetByHeaderId("CATPadHdr");
    REQUIRE(pad.has_value());
    CHECK(pad->header_id == "CATPadHdr");
    CHECK(pad->title_zh == "拉伸凸台");
    CHECK(pad->short_help_zh == "创建拉伸凸台特征");
    CHECK(pad->title_en == "Pad");
    CHECK(pad->short_help_en == "Create a pad");
    CHECK(pad->icon_name == "I_Pad");
    CHECK(pad->accelerator == "Ctrl+U");
    CHECK(pad->workbench_id == "PartDesign");
    CHECK(pad->source_layer == "catnls");
    CHECK(pad->confidence == doctest::Approx(0.95));
    REQUIRE(pad->aliases.size() == 2u);
    CHECK(HasString(pad->aliases, "PadExtrude"));
    CHECK(HasString(pad->aliases, "PadAlias"));

    const auto fillet = reopened.GetByHeaderId("CATFilletHdr");
    REQUIRE(fillet.has_value());
    CHECK(fillet->title_zh == "倒圆角");
    CHECK(fillet->title_en == "Edge Fillet");
    CHECK(fillet->workbench_id == "PartDesign");

    const auto sketch = reopened.GetByHeaderId("CATSketchHdr");
    REQUIRE(sketch.has_value());
    CHECK(sketch->title_en == "Sketch");
    CHECK(sketch->workbench_id == "Sketcher");

    const auto dic_only = reopened.GetByHeaderId("CATDicOnlyHdr");
    REQUIRE(dic_only.has_value());
    CHECK(dic_only->source_layer == "dic");
    CHECK(dic_only->confidence == doctest::Approx(0.6));

    const auto dll_only = reopened.GetByHeaderId("CATDllOnlyHdr");
    REQUIRE(dll_only.has_value());
    CHECK(dll_only->source_layer == "dll");
    CHECK(dll_only->confidence == doctest::Approx(0.4));

    CHECK_FALSE(reopened.GetByHeaderId("NoSuchHeaderHdr").has_value());

    {
        const auto hits = reopened.Search("OpenInNewWnd");
        REQUIRE_FALSE(hits.empty());
        CHECK(hits[0].cmd.header_id == "OpenInNewWnd");
        CHECK(hits[0].match_reason == "exact_header_id");
    }
    {
        const auto hits = reopened.Search("openinnew");
        REQUIRE_FALSE(hits.empty());
        CHECK(hits[0].cmd.header_id == "OpenInNewWnd");
    }
    {
        const auto hits = reopened.Search("Sketch");
        REQUIRE_FALSE(hits.empty());
        CHECK(hits[0].cmd.header_id == "CATSketchHdr");
        CHECK(hits[0].match_reason == "exact_title_or_alias");
    }
    {
        const auto hits = reopened.Search("拉伸凸台");
        REQUIRE_FALSE(hits.empty());
        CHECK(hits[0].cmd.header_id == "CATPadHdr");
        CHECK(hits[0].match_reason == "exact_title_or_alias");
    }
    {
        const auto hits = reopened.Search("凸台");
        REQUIRE_FALSE(hits.empty());
        CHECK(hits[0].cmd.header_id == "CATPadHdr");
        CHECK(hits[0].match_reason == "like_substring");
    }
    {
        const auto hits = reopened.Search("圆");
        REQUIRE_FALSE(hits.empty());
        CHECK(hits[0].cmd.header_id == "CATFilletHdr");
        CHECK(hits[0].match_reason == "like_substring");
    }
    {
        const auto hits = reopened.Search("F", "", 10);
        REQUIRE_FALSE(hits.empty());
        CHECK(hits[0].cmd.header_id == "CATFilletHdr");
        CHECK(HitHasHeader(hits, "CATFilletHdr"));
        const auto limited = reopened.Search("F", "", 2);
        CHECK(limited.size() == 2u);
    }
    {
        const auto hits = reopened.Search("PadExtrude");
        REQUIRE_FALSE(hits.empty());
        CHECK(hits[0].cmd.header_id == "CATPadHdr");
        CHECK(hits[0].match_reason == "exact_title_or_alias");
    }
    {
        const auto quoted = reopened.Search("foo\"bar*OR");
        CHECK(quoted.empty());
        CHECK(reopened.Search("\"").empty());
        CHECK(reopened.Search("%").empty());
        CHECK(reopened.Search("_").empty());
        CHECK(reopened.Search("\\").empty());
        CHECK(reopened.Search("").empty());
        CHECK(reopened.Search("   ").empty());
    }
    {
        const auto neutral = reopened.Search("profile", "", 10);
        REQUIRE(neutral.size() == 2u);
        CHECK(neutral[0].cmd.header_id == "CATPocketHdr");

        const auto sketch_wb = reopened.Search("profile", "Sketcher", 10);
        REQUIRE(sketch_wb.size() == 2u);
        CHECK(sketch_wb[0].cmd.header_id == "CATSketchHdr");

        const auto part_wb = reopened.Search("profile", "PartDesign", 10);
        REQUIRE(part_wb.size() == 2u);
        CHECK(part_wb[0].cmd.header_id == "CATPocketHdr");
    }
}

TEST_CASE("command_catalog: prefixed CATNls and alias CATRsc entries strip catalog prefix") {
    TempDir temp;
    const std::filesystem::path install = temp.path / L"install";
    const std::filesystem::path msg = install / L"win_b64" / L"resources" / L"msgcatalog";
    const std::filesystem::path zh = msg / L"Simplified_Chinese";
    const std::filesystem::path en = msg / L"English";

    std::error_code ec;
    std::filesystem::create_directories(zh, ec);
    std::filesystem::create_directories(en, ec);

    WriteBytes(
        en / L"CATPartHeader.CATNls",
        "CATPartHeader.CATPrtPadHdr.Title = \"Pad\";\n"
        "CATFileHeader.OpenInNewWnd.Title = \"Open in New Window\";\n"
        "CATPadHdr.Title = \"Unprefixed Pad\";\n"
    );
    WriteBytes(
        zh / L"CATPartHeader.CATNls",
        EncodeWithCodePage(936u, L"CATPartHeader.CATPrtPadHdr.Title = \"凸台\";\n")
    );
    WriteBytes(
        en / L"CATPartHeaderAlias.CATRsc",
        "CATPartHeader.CATPrtPadHdr.Alias = \"PAD_ALIAS\";\n"
        "CATPartHeader.CATPrtPadHdr = \"PAD_FALLBACK\";\n"
    );

    const std::string install_root_utf8 = WideToUtf8Test(install.wstring());
    const std::string db_path_utf8 = WideToUtf8Test((temp.path / L"db" / L"catalog.sqlite").wstring());

    uclc::catia::CommandCatalog catalog(db_path_utf8);
    std::string error;
    REQUIRE(catalog.Open(&error));
    CHECK(error.empty());

    uclc::catia::ScanOptions opts;
    opts.install_roots = {install_root_utf8};
    opts.full_rebuild = true;
    opts.scan_dlls = false;

    uclc::catia::ScanStats stats;
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK(error.empty());
    CHECK(stats.warnings.empty());

    const auto pad = catalog.GetByHeaderId("CATPrtPadHdr");
    REQUIRE(pad.has_value());
    CHECK(pad->header_id == "CATPrtPadHdr");
    CHECK(pad->title_en == "Pad");
    CHECK(pad->title_zh == "凸台");
    CHECK(HasString(pad->aliases, "PAD_ALIAS"));
    CHECK(HasString(pad->aliases, "PAD_FALLBACK"));
    CHECK_FALSE(catalog.GetByHeaderId("CATPartHeader.CATPrtPadHdr").has_value());

    const auto open_in_new = catalog.GetByHeaderId("OpenInNewWnd");
    REQUIRE(open_in_new.has_value());
    CHECK(open_in_new->header_id == "OpenInNewWnd");
    CHECK(open_in_new->title_en == "Open in New Window");
    CHECK_FALSE(catalog.GetByHeaderId("CATFileHeader.OpenInNewWnd").has_value());

    const auto plain_pad = catalog.GetByHeaderId("CATPadHdr");
    REQUIRE(plain_pad.has_value());
    CHECK(plain_pad->header_id == "CATPadHdr");
    CHECK(plain_pad->title_en == "Unprefixed Pad");
}

TEST_CASE("command_catalog: JSON-RPC catalog.status/scan/search/get") {
    TempDir temp;
    const SyntheticTree tree = BuildSyntheticTree(temp.path);

    uclc::catia::CommandCatalog catalog(tree.db_path_utf8);
    std::string error;
    REQUIRE(catalog.Open(&error));

    uclc::rpc::RuntimeInfo info;
    info.pid = 4242u;
    info.parent_pid = 1337u;
    uclc::rpc::JsonRpcDispatcher dispatcher(std::move(info));
    uclc::catia::RegisterCatalogRpcMethods(dispatcher, catalog);

    const std::string scan_req =
        std::string("{\"jsonrpc\":\"2.0\",\"method\":\"catalog.scan\",\"params\":{") +
        "\"install_roots\":[\"" + JsonEscape(tree.install_root_utf8) + "\"]," +
        "\"settings_dirs\":[\"" + JsonEscape(tree.settings_dir_utf8) + "\"]," +
        "\"full_rebuild\":true,\"scan_dlls\":true},\"id\":1}";
    {
        const auto res = dispatcher.Dispatch(scan_req);
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        CHECK(yyjson_obj_get(root, "error") == nullptr);
        yyjson_val* result = yyjson_obj_get(root, "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_is_true(yyjson_obj_get(result, "ok")));
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "files_scanned")) == 8u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "commands_total")) == 7u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "aliases_total")) == 2u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "shortcuts_total")) == 2u);
        CHECK(yyjson_is_false(yyjson_obj_get(result, "auto_discovered")));
        yyjson_val* roots = yyjson_obj_get(result, "scanned_roots");
        REQUIRE(yyjson_is_arr(roots));
        CHECK(yyjson_arr_size(roots) == 2u);
        yyjson_val* warnings = yyjson_obj_get(result, "warnings");
        REQUIRE(yyjson_is_arr(warnings));
        CHECK(yyjson_arr_size(warnings) == 0u);
    }
    {
        const auto res = dispatcher.Dispatch(R"({"jsonrpc":"2.0","method":"catalog.status","id":2})");
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        CHECK(yyjson_obj_get(root, "error") == nullptr);
        yyjson_val* result = yyjson_obj_get(root, "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_is_true(yyjson_obj_get(result, "open")));
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(result, "db_path"))) == std::string_view(tree.db_path_utf8));
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "commands_count")) == 7u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "shortcuts_count")) == 2u);
        CHECK(yyjson_is_str(yyjson_obj_get(result, "last_scan_utc")));
        yyjson_val* roots = yyjson_obj_get(result, "install_roots");
        REQUIRE(yyjson_is_arr(roots));
        CHECK(yyjson_arr_size(roots) == 1u);
    }
    {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"catalog.search","params":{"query":"凸台","limit":5},"id":3})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        CHECK(yyjson_obj_get(root, "error") == nullptr);
        yyjson_val* result = yyjson_obj_get(root, "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(result, "query"))) == "凸台");
        yyjson_val* hits = yyjson_obj_get(result, "hits");
        REQUIRE(yyjson_is_arr(hits));
        REQUIRE(yyjson_arr_size(hits) == 1u);
        yyjson_val* first = yyjson_arr_get(hits, 0);
        REQUIRE(yyjson_is_obj(first));
        yyjson_val* cmd = yyjson_obj_get(first, "command");
        REQUIRE(yyjson_is_obj(cmd));
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(cmd, "header_id"))) == "CATPadHdr");
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(cmd, "title_zh"))) == "拉伸凸台");
        CHECK(yyjson_get_real(yyjson_obj_get(first, "score")) > 0.0);
        CHECK(yyjson_is_str(yyjson_obj_get(first, "match_reason")));
    }
    {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"catalog.search","params":{"query":"profile","workbench_id":"Sketcher"},"id":4})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
        REQUIRE(yyjson_is_obj(result));
        yyjson_val* hits = yyjson_obj_get(result, "hits");
        REQUIRE(yyjson_is_arr(hits));
        REQUIRE(yyjson_arr_size(hits) == 2u);
        yyjson_val* first_cmd = yyjson_obj_get(yyjson_arr_get(hits, 0), "command");
        REQUIRE(yyjson_is_obj(first_cmd));
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(first_cmd, "header_id"))) == "CATSketchHdr");
    }
    {
        const auto res0 = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"catalog.search","params":{"query":"F","limit":0},"id":5})"
        );
        REQUIRE(res0.response_json.has_value());
        const auto doc0 = ParseJson(*res0.response_json);
        REQUIRE(doc0 != nullptr);
        yyjson_val* result0 = yyjson_obj_get(yyjson_doc_get_root(doc0.get()), "result");
        yyjson_val* hits0 = yyjson_obj_get(result0, "hits");
        REQUIRE(yyjson_is_arr(hits0));
        CHECK(yyjson_arr_size(hits0) == 1u);

        const auto res_big = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"catalog.search","params":{"query":"F","limit":1000},"id":6})"
        );
        REQUIRE(res_big.response_json.has_value());
        const auto doc_big = ParseJson(*res_big.response_json);
        REQUIRE(doc_big != nullptr);
        yyjson_val* result_big = yyjson_obj_get(yyjson_doc_get_root(doc_big.get()), "result");
        yyjson_val* hits_big = yyjson_obj_get(result_big, "hits");
        REQUIRE(yyjson_is_arr(hits_big));
        CHECK(yyjson_arr_size(hits_big) == 3u);
    }
    {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"catalog.search","params":{},"id":7})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* err = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "error");
        REQUIRE(yyjson_is_obj(err));
        CHECK(yyjson_get_int(yyjson_obj_get(err, "code")) == uclc::rpc::kInvalidParams);
    }
    {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"catalog.get","params":{"header_id":"CATPadHdr"},"id":8})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_is_true(yyjson_obj_get(result, "found")));
        yyjson_val* cmd = yyjson_obj_get(result, "command");
        REQUIRE(yyjson_is_obj(cmd));
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(cmd, "header_id"))) == "CATPadHdr");
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(cmd, "title_en"))) == "Pad");
        yyjson_val* aliases = yyjson_obj_get(cmd, "aliases");
        REQUIRE(yyjson_is_arr(aliases));
        CHECK(yyjson_arr_size(aliases) == 2u);
    }
    {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"catalog.get","params":{"header_id":"MissingHdr"},"id":9})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK_FALSE(yyjson_is_true(yyjson_obj_get(result, "found")));
        CHECK(yyjson_obj_get(result, "command") == nullptr);
    }
    {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"catalog.get","params":{},"id":10})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* err = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "error");
        REQUIRE(yyjson_is_obj(err));
        CHECK(yyjson_get_int(yyjson_obj_get(err, "code")) == uclc::rpc::kInvalidParams);
    }
}

TEST_CASE("command_catalog: List pagination and JSON-RPC catalog.list") {
    TempDir temp;
    const SyntheticTree tree = BuildSyntheticTree(temp.path);

    uclc::catia::CommandCatalog catalog(tree.db_path_utf8);
    std::string error;
    REQUIRE(catalog.Open(&error));

    uclc::rpc::RuntimeInfo info;
    info.pid = 4343u;
    info.parent_pid = 1338u;
    uclc::rpc::JsonRpcDispatcher dispatcher(std::move(info));
    uclc::catia::RegisterCatalogRpcMethods(dispatcher, catalog);

    // Empty DB: List and catalog.list both report zero total and empty items.
    {
        std::size_t total = 123u;
        const auto empty_items = catalog.List("", 500, 0, &total);
        CHECK(total == 0u);
        CHECK(empty_items.empty());

        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"catalog.list","params":{},"id":1})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        CHECK(yyjson_obj_get(root, "error") == nullptr);
        yyjson_val* result = yyjson_obj_get(root, "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "total")) == 0u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "offset")) == 0u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "limit")) == 500u);
        yyjson_val* items = yyjson_obj_get(result, "items");
        REQUIRE(yyjson_is_arr(items));
        CHECK(yyjson_arr_size(items) == 0u);
    }

    uclc::catia::ScanOptions opts;
    opts.install_roots = {tree.install_root_utf8};
    opts.settings_dirs = {tree.settings_dir_utf8};
    opts.full_rebuild = true;
    opts.scan_dlls = true;
    uclc::catia::ScanStats stats;
    REQUIRE(catalog.Scan(opts, &stats, &error));
    REQUIRE(stats.commands_total == 7u);

    // Full pagination across multiple pages.
    {
        std::size_t total = 0u;
        const auto page1 = catalog.List("", 2, 0, &total);
        CHECK(total == 7u);
        REQUIRE(page1.size() == 2u);
        CHECK(page1[0].header_id == "CATDicOnlyHdr");
        CHECK(page1[1].header_id == "CATDllOnlyHdr");

        std::size_t total2 = 0u;
        const auto page2 = catalog.List("", 2, 2, &total2);
        CHECK(total2 == 7u);
        REQUIRE(page2.size() == 2u);
        CHECK(page2[0].header_id == "CATFilletHdr");
        CHECK(page2[1].header_id == "CATPadHdr");
        CHECK(page2[0].header_id != page1[0].header_id);
        CHECK(page2[0].header_id != page1[1].header_id);
        CHECK(page2[1].header_id != page1[0].header_id);
        CHECK(page2[1].header_id != page1[1].header_id);
        REQUIRE(page2[1].aliases.size() == 2u);
        CHECK(HasString(page2[1].aliases, "PadExtrude"));
        CHECK(HasString(page2[1].aliases, "PadAlias"));
    }

    // workbench_id filtering.
    {
        std::size_t total = 0u;
        const auto sketch_items = catalog.List("Sketcher", 500, 0, &total);
        CHECK(total == 2u);
        REQUIRE(sketch_items.size() == 2u);
        CHECK(sketch_items[0].header_id == "CATSketchHdr");
        CHECK(sketch_items[1].header_id == "OpenInNewWnd");
        CHECK(sketch_items[0].workbench_id == "Sketcher");
        CHECK(sketch_items[1].workbench_id == "Sketcher");

        std::size_t missing_total = 99u;
        CHECK(catalog.List("NoSuchWorkbench", 500, 0, &missing_total).empty());
        CHECK(missing_total == 0u);
    }

    // Limit clamping: 0 -> 1, oversized -> 2000.
    {
        std::size_t total = 0u;
        const auto clamped_low = catalog.List("", 0, 0, &total);
        CHECK(total == 7u);
        CHECK(clamped_low.size() == 1u);
        const auto clamped_high = catalog.List("", 100000, 0, &total);
        CHECK(clamped_high.size() == 7u);
        const auto past_end = catalog.List("", 500, 100, &total);
        CHECK(past_end.empty());
        CHECK(total == 7u);
    }

    // RPC catalog.list: pagination, filtering, clamping.
    {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"catalog.list","params":{"limit":2,"offset":2},"id":2})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        CHECK(yyjson_obj_get(root, "error") == nullptr);
        yyjson_val* result = yyjson_obj_get(root, "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "total")) == 7u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "offset")) == 2u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "limit")) == 2u);
        yyjson_val* items = yyjson_obj_get(result, "items");
        REQUIRE(yyjson_is_arr(items));
        REQUIRE(yyjson_arr_size(items) == 2u);
        yyjson_val* first = yyjson_arr_get(items, 0);
        REQUIRE(yyjson_is_obj(first));
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(first, "header_id"))) == "CATFilletHdr");
        yyjson_val* second = yyjson_arr_get(items, 1);
        REQUIRE(yyjson_is_obj(second));
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(second, "header_id"))) == "CATPadHdr");
        yyjson_val* aliases = yyjson_obj_get(second, "aliases");
        REQUIRE(yyjson_is_arr(aliases));
        CHECK(yyjson_arr_size(aliases) == 2u);
    }
    {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"catalog.list","params":{"workbench_id":"Sketcher"},"id":3})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "total")) == 2u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "limit")) == 500u);
        yyjson_val* items = yyjson_obj_get(result, "items");
        REQUIRE(yyjson_is_arr(items));
        REQUIRE(yyjson_arr_size(items) == 2u);
        yyjson_val* first = yyjson_arr_get(items, 0);
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(first, "header_id"))) == "CATSketchHdr");
    }
    {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"catalog.list","params":{"limit":0},"id":4})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "limit")) == 1u);
        yyjson_val* items = yyjson_obj_get(result, "items");
        REQUIRE(yyjson_is_arr(items));
        CHECK(yyjson_arr_size(items) == 1u);
    }
    {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"catalog.list","params":{"limit":999999},"id":5})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "limit")) == 2000u);
        yyjson_val* items = yyjson_obj_get(result, "items");
        REQUIRE(yyjson_is_arr(items));
        CHECK(yyjson_arr_size(items) == 7u);
    }
}

TEST_CASE("command_catalog: auto_discover=false with empty lists keeps scan empty") {
    using namespace uclc::catia;

    TempDir temp;
    const std::string db_path = WideToUtf8Test((temp.path / L"db" / L"catalog.sqlite").wstring());
    CommandCatalog catalog(db_path);
    std::string error;
    REQUIRE(catalog.Open(&error));

    ScanOptions opts;
    opts.auto_discover = false;
    opts.full_rebuild = true;

    ScanStats stats;
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK(error.empty());
    CHECK(stats.commands_total == 0u);
    CHECK_FALSE(stats.auto_discovered);
    CHECK(stats.scanned_roots.empty());
    CHECK_FALSE(HasWarningContaining(stats.warnings, "Auto-discovery"));
    CHECK(stats.warnings.empty());
}

TEST_CASE("command_catalog: auto-discovery finds msgcatalog under Program Files root") {
    using namespace uclc::catia;

    TempDir temp;
    const std::filesystem::path ds = temp.path / L"DS";
    const std::filesystem::path arch = ds / L"B28" / L"win_b64";
    WriteMinimalMsgCatalog(arch, L"CATPadHdr");

    DiscoverySources sources;
    sources.program_files_dirs = {WideToUtf8Test(ds.wstring())};

    const std::string db_path = WideToUtf8Test((temp.path / L"db" / L"catalog.sqlite").wstring());
    CommandCatalog catalog(db_path);
    std::string error;
    REQUIRE(catalog.Open(&error));

    ScanOptions opts;
    opts.full_rebuild = true;
    opts.scan_dlls = false;
    opts.discovery_override = sources;

    ScanStats stats;
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK(error.empty());
    CHECK(stats.auto_discovered);
    CHECK(stats.commands_total >= 1u);
    const std::string arch_utf8 = WideToUtf8Test(arch.wstring());
    CHECK(HasString(stats.scanned_roots, arch_utf8));
    CHECK(stats.warnings.empty());
}

TEST_CASE("command_catalog: auto-discovery dedupes CNEXT.exe layout and Program Files root") {
    using namespace uclc::catia;

    TempDir temp;
    const std::filesystem::path ds = temp.path / L"DS";
    const std::filesystem::path arch = ds / L"B28" / L"win_b64";
    WriteMinimalMsgCatalog(arch, L"CATPadHdr");

    DiscoverySources sources;
    sources.program_files_dirs = {WideToUtf8Test(ds.wstring())};
    sources.catia_exe_paths = {
        WideToUtf8Test((arch / L"code" / L"bin" / L"CNEXT.exe").wstring())
    };

    const std::string db_path = WideToUtf8Test((temp.path / L"db" / L"catalog.sqlite").wstring());
    CommandCatalog catalog(db_path);
    std::string error;
    REQUIRE(catalog.Open(&error));

    ScanOptions opts;
    opts.full_rebuild = true;
    opts.scan_dlls = false;
    opts.discovery_override = sources;

    ScanStats stats;
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK(error.empty());
    CHECK(stats.auto_discovered);
    CHECK(stats.commands_total >= 1u);

    const std::string arch_utf8 = WideToUtf8Test(arch.wstring());
    std::size_t occurrences = 0u;
    for (const std::string& root : stats.scanned_roots) {
        if (root == arch_utf8) {
            ++occurrences;
        }
    }
    CHECK(occurrences == 1u);
}

TEST_CASE("command_catalog: auto-discovery reads CATEnv .txt and scans its install root") {
    using namespace uclc::catia;

    TempDir temp;
    const std::filesystem::path ds = temp.path / L"DS";
    const std::filesystem::path arch = ds / L"B28" / L"win_b64";
    WriteMinimalMsgCatalog(arch, L"CATPadHdr");
    const std::string arch_utf8 = WideToUtf8Test(arch.wstring());

    const std::filesystem::path catenv = temp.path / L"CATEnv";
    std::error_code ec;
    std::filesystem::create_directories(catenv, ec);
    WriteBytes(catenv / L"B28.txt", "CATInstallPath=" + arch_utf8 + "\n");

    DiscoverySources sources;
    sources.catenv_dirs = {WideToUtf8Test(catenv.wstring())};

    const std::string db_path = WideToUtf8Test((temp.path / L"db" / L"catalog.sqlite").wstring());
    CommandCatalog catalog(db_path);
    std::string error;
    REQUIRE(catalog.Open(&error));

    ScanOptions opts;
    opts.full_rebuild = true;
    opts.scan_dlls = false;
    opts.discovery_override = sources;

    ScanStats stats;
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK(error.empty());
    CHECK(stats.auto_discovered);
    CHECK(HasString(stats.scanned_roots, arch_utf8));
    CHECK(stats.files_scanned == 2u);
    CHECK(stats.commands_total >= 1u);
}

TEST_CASE("command_catalog: auto-discovery warns on unrecognized CNEXT.exe layout") {
    using namespace uclc::catia;

    TempDir temp;
    const std::filesystem::path bad_exe = temp.path / L"foo" / L"CNEXT.exe";

    DiscoverySources sources;
    sources.catia_exe_paths = {WideToUtf8Test(bad_exe.wstring())};

    const std::string db_path = WideToUtf8Test((temp.path / L"db" / L"catalog.sqlite").wstring());
    CommandCatalog catalog(db_path);
    std::string error;
    REQUIRE(catalog.Open(&error));

    ScanOptions opts;
    opts.full_rebuild = true;
    opts.scan_dlls = false;
    opts.discovery_override = sources;

    ScanStats stats;
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK(error.empty());
    CHECK(stats.auto_discovered);
    CHECK(HasWarningContaining(stats.warnings, "Unrecognized CNEXT.exe layout"));
    CHECK(stats.commands_total == 0u);
}

TEST_CASE("command_catalog: explicit install_roots skips auto-discovery override") {
    using namespace uclc::catia;

    TempDir temp;
    const std::filesystem::path explicit_arch = temp.path / L"explicit" / L"win_b64";
    WriteMinimalMsgCatalog(explicit_arch, L"CATExplicitHdr");

    const std::filesystem::path override_ds = temp.path / L"override";
    WriteMinimalMsgCatalog(override_ds / L"B28" / L"win_b64", L"CATOverrideHdr");

    DiscoverySources sources;
    sources.program_files_dirs = {WideToUtf8Test(override_ds.wstring())};

    const std::string db_path = WideToUtf8Test((temp.path / L"db" / L"catalog.sqlite").wstring());
    CommandCatalog catalog(db_path);
    std::string error;
    REQUIRE(catalog.Open(&error));

    const std::string explicit_utf8 = WideToUtf8Test(explicit_arch.wstring());
    ScanOptions opts;
    opts.install_roots = {explicit_utf8};
    opts.full_rebuild = true;
    opts.scan_dlls = false;
    opts.discovery_override = sources;

    ScanStats stats;
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK(error.empty());
    CHECK_FALSE(stats.auto_discovered);
    REQUIRE(stats.scanned_roots.size() == 1u);
    CHECK(stats.scanned_roots[0] == explicit_utf8);
    CHECK(stats.commands_total == 1u);
    CHECK(catalog.GetByHeaderId("CATExplicitHdr").has_value());
    CHECK_FALSE(catalog.GetByHeaderId("CATOverrideHdr").has_value());
}

TEST_CASE("command_catalog: DiscoverLocalCatiaSources skips nonexistent catenv dir silently") {
    using namespace uclc::catia;

    TempDir temp;
    DiscoverySources sources;
    sources.catenv_dirs = {WideToUtf8Test((temp.path / L"NoSuchCATEnv").wstring())};

    ScanOptions out;
    std::vector<std::string> warnings;
    CHECK_NOTHROW(DiscoverLocalCatiaSources(sources, out, warnings));
    CHECK(out.install_roots.empty());
    CHECK(out.env_files.empty());
    CHECK(warnings.empty());
}

TEST_CASE("command_catalog: IsCatiaDocumentationPath detects B27doc-style components") {
    using uclc::catia::IsCatiaDocumentationPath;

    CHECK(IsCatiaDocumentationPath("C:/DS/B27doc/win_b64"));
    CHECK(IsCatiaDocumentationPath("C:/DS/B33doc/win_b64"));
    CHECK(IsCatiaDocumentationPath("C:/DS/b27DOC/win_b64"));
    CHECK(IsCatiaDocumentationPath("C:\\DS\\B27doc\\win_b64"));
    CHECK_FALSE(IsCatiaDocumentationPath("C:/DS/B27/win_b64"));
    CHECK_FALSE(IsCatiaDocumentationPath("C:/docs/B27/win_b64"));
    CHECK_FALSE(IsCatiaDocumentationPath("C:/DS/Bxdoc/win_b64"));
    CHECK_FALSE(IsCatiaDocumentationPath("C:/DS/Bdoc/win_b64"));
    CHECK_FALSE(IsCatiaDocumentationPath("C:/DS/BDOC/win_b64"));
    CHECK_FALSE(IsCatiaDocumentationPath(""));
}

TEST_CASE("command_catalog: auto-discovery skips B27doc documentation subdirs") {
    using namespace uclc::catia;

    TempDir temp;
    const std::filesystem::path ds = temp.path / L"DS";
    const std::filesystem::path doc_arch = ds / L"B27doc" / L"win_b64";
    const std::filesystem::path doc_catnls =
        doc_arch / L"resources" / L"msgcatalog" / L"x.CATNls";
    std::error_code ec;
    std::filesystem::create_directories(doc_catnls.parent_path(), ec);
    WriteBytes(doc_catnls, "CATPadHdr.Title = \"Pad\";\n");

    DiscoverySources sources;
    sources.program_files_dirs = {WideToUtf8Test(ds.wstring())};

    const std::string db_path = WideToUtf8Test((temp.path / L"db" / L"catalog.sqlite").wstring());
    CommandCatalog catalog(db_path);
    std::string error;
    REQUIRE(catalog.Open(&error));

    ScanOptions opts;
    opts.full_rebuild = true;
    opts.scan_dlls = false;
    opts.discovery_override = sources;

    ScanStats stats;
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK(error.empty());
    CHECK(stats.auto_discovered);
    CHECK(stats.commands_total == 0u);
    const std::string doc_root_utf8 = WideToUtf8Test(doc_arch.wstring());
    CHECK_FALSE(HasString(stats.scanned_roots, doc_root_utf8));
    for (const std::string& root : stats.scanned_roots) {
        CHECK(root.find("B27doc") == std::string::npos);
    }
}

TEST_CASE("command_catalog: nested B27doc sibling pruned while B28 index remains") {
    using namespace uclc::catia;

    TempDir temp;
    const std::filesystem::path ds = temp.path / L"DS";
    const std::filesystem::path b28_msg =
        ds / L"B28" / L"win_b64" / L"resources" / L"msgcatalog";
    const std::filesystem::path b27_msg =
        ds / L"B27doc" / L"win_b64" / L"resources" / L"msgcatalog";
    std::error_code ec;
    std::filesystem::create_directories(b28_msg, ec);
    std::filesystem::create_directories(b27_msg, ec);
    WriteBytes(b28_msg / L"a.CATNls", "CATAlphaHdr.Title = \"Alpha\";\n");
    WriteBytes(b27_msg / L"doc_cmd.CATNls", "CATDocCmdHdr.Title = \"Doc\";\n");

    const std::string db_path = WideToUtf8Test((temp.path / L"db" / L"catalog.sqlite").wstring());
    CommandCatalog catalog(db_path);
    std::string error;
    REQUIRE(catalog.Open(&error));

    ScanOptions opts;
    opts.install_roots = {WideToUtf8Test(ds.wstring())};
    opts.auto_discover = false;
    opts.full_rebuild = true;
    opts.scan_dlls = false;

    ScanStats stats;
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK(error.empty());
    CHECK(catalog.GetByHeaderId("CATAlphaHdr").has_value());
    CHECK_FALSE(catalog.GetByHeaderId("CATDocCmdHdr").has_value());
    CHECK(HasWarningContaining(stats.warnings, "Skipped documentation path (compliance)"));
}

TEST_CASE("command_catalog: explicit env_files under B27doc rejected before read") {
    using namespace uclc::catia;

    TempDir temp;
    const std::filesystem::path doc_dir = temp.path / L"DS" / L"B27doc";
    std::error_code ec;
    std::filesystem::create_directories(doc_dir, ec);
    const std::filesystem::path env_file = doc_dir / L"env.txt";
    WriteBytes(env_file, "CATInstallPath=C:/nowhere\n");

    const std::string db_path = WideToUtf8Test((temp.path / L"db" / L"catalog.sqlite").wstring());
    CommandCatalog catalog(db_path);
    std::string error;
    REQUIRE(catalog.Open(&error));

    ScanOptions opts;
    opts.env_files = {WideToUtf8Test(env_file.wstring())};
    opts.auto_discover = false;
    opts.full_rebuild = true;
    opts.scan_dlls = false;

    ScanStats stats;
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK(error.empty());
    CHECK(stats.files_scanned == 0u);
    CHECK(stats.commands_total == 0u);
    CHECK(HasWarningContaining(stats.warnings, "Skipped documentation path (compliance)"));
}

TEST_CASE("command_catalog: CNEXT.exe-only discovery finds msgcatalog under win_b64") {
    using namespace uclc::catia;

    TempDir temp;
    const std::filesystem::path ds = temp.path / L"DS";
    const std::filesystem::path arch = ds / L"B28" / L"win_b64";
    WriteMinimalMsgCatalog(arch, L"CATPadHdr");

    DiscoverySources sources;
    sources.catia_exe_paths = {
        WideToUtf8Test((arch / L"code" / L"bin" / L"CNEXT.exe").wstring())
    };

    const std::string db_path = WideToUtf8Test((temp.path / L"db" / L"catalog.sqlite").wstring());
    CommandCatalog catalog(db_path);
    std::string error;
    REQUIRE(catalog.Open(&error));

    ScanOptions opts;
    opts.full_rebuild = true;
    opts.scan_dlls = false;
    opts.discovery_override = sources;

    ScanStats stats;
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK(error.empty());
    CHECK(stats.auto_discovered);
    CHECK(stats.commands_total >= 1u);
    CHECK(HasString(stats.scanned_roots, WideToUtf8Test(arch.wstring())));
    CHECK(catalog.GetByHeaderId("CATPadHdr").has_value());
}

TEST_CASE("command_catalog: JSON-RPC catalog.scan auto_discover=false returns empty stats") {
    using namespace uclc::catia;

    TempDir temp;
    const std::string db_path = WideToUtf8Test((temp.path / L"db" / L"catalog.sqlite").wstring());
    CommandCatalog catalog(db_path);
    std::string error;
    REQUIRE(catalog.Open(&error));

    uclc::rpc::RuntimeInfo info;
    info.pid = 4243u;
    info.parent_pid = 1338u;
    uclc::rpc::JsonRpcDispatcher dispatcher(std::move(info));
    RegisterCatalogRpcMethods(dispatcher, catalog);

    const auto res = dispatcher.Dispatch(
        R"({"jsonrpc":"2.0","method":"catalog.scan","params":{"auto_discover":false},"id":1})"
    );
    REQUIRE(res.response_json.has_value());
    const auto doc = ParseJson(*res.response_json);
    REQUIRE(doc != nullptr);
    yyjson_val* root = yyjson_doc_get_root(doc.get());
    CHECK(yyjson_obj_get(root, "error") == nullptr);
    yyjson_val* result = yyjson_obj_get(root, "result");
    REQUIRE(yyjson_is_obj(result));
    CHECK(yyjson_is_true(yyjson_obj_get(result, "ok")));
    CHECK(yyjson_get_uint(yyjson_obj_get(result, "commands_total")) == 0u);
    CHECK(yyjson_is_false(yyjson_obj_get(result, "auto_discovered")));
}

TEST_CASE("command_catalog: prunes non-EN/ZH language subdirs under msgcatalog") {
    using namespace uclc::catia;

    TempDir temp;
    const std::filesystem::path arch = temp.path / L"B27" / L"win_b64";
    const std::filesystem::path msg = arch / L"resources" / L"msgcatalog";
    const std::filesystem::path zh = msg / L"Simplified_Chinese";
    const std::filesystem::path fr = msg / L"French";
    const std::filesystem::path jp = msg / L"Japanese";
    std::error_code ec;
    std::filesystem::create_directories(zh, ec);
    std::filesystem::create_directories(fr, ec);
    std::filesystem::create_directories(jp, ec);
    std::filesystem::create_directories(arch / L"code" / L"dictionary", ec);

    WriteBytes(msg / L"CATTestHeader.CATNls", "CATTestHeader.Title = \"Pad\";\n");
    WriteBytes(zh / L"CATTestHeader.CATNls", "CATTestHeader.Title = \"凸台\";\n");
    WriteBytes(fr / L"CATTestHeader.CATNls", "CATTestHeader.Title = \"Extrusion\";\n");
    WriteBytes(jp / L"CATJapaneseOnlyHeader.CATNls", "CATJapaneseOnlyHeader.Title = \"日本\";\n");

    const std::string db_path = WideToUtf8Test((temp.path / L"db" / L"catalog.sqlite").wstring());
    CommandCatalog catalog(db_path);
    std::string error;
    REQUIRE(catalog.Open(&error));

    ScanOptions opts;
    opts.install_roots = {WideToUtf8Test(arch.wstring())};
    opts.auto_discover = false;
    opts.full_rebuild = true;
    opts.scan_dlls = false;

    ScanStats stats;
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK(error.empty());
    CHECK(stats.warnings.empty());
    CHECK(stats.files_scanned == 2u);

    const auto header = catalog.GetByHeaderId("CATTestHeader");
    REQUIRE(header.has_value());
    CHECK(header->title_en == "Pad");
    CHECK(header->title_zh == "凸台");
    CHECK_FALSE(catalog.GetByHeaderId("CATJapaneseOnlyHeader").has_value());

    // CATEnv pointing at the same install root/msgcatalog must not walk it twice.
    const std::filesystem::path env_file = temp.path / L"CATEnv" / L"B27.txt";
    std::filesystem::create_directories(env_file.parent_path(), ec);
    WriteBytes(
        env_file,
        "CATInstallPath=" + WideToUtf8Test(arch.wstring()) + "\n" +
            "CATMsgCatalogPath=" + WideToUtf8Test(msg.wstring()) + "\n" +
            "CATDictionaryPath=" + WideToUtf8Test((arch / L"code" / L"dictionary").wstring()) + "\n"
    );

    ScanOptions env_opts;
    env_opts.install_roots = opts.install_roots;
    env_opts.env_files = {WideToUtf8Test(env_file.wstring())};
    env_opts.auto_discover = false;
    env_opts.full_rebuild = true;
    env_opts.scan_dlls = false;

    ScanStats env_stats;
    REQUIRE(catalog.Scan(env_opts, &env_stats, &error));
    CHECK(error.empty());
    CHECK(env_stats.warnings.empty());
    CHECK(env_stats.files_scanned == 3u);  // 2 CATNls + CATEnv txt

    const auto env_header = catalog.GetByHeaderId("CATTestHeader");
    REQUIRE(env_header.has_value());
    CHECK(env_header->title_en == "Pad");
    CHECK(env_header->title_zh == "凸台");
    CHECK_FALSE(catalog.GetByHeaderId("CATJapaneseOnlyHeader").has_value());
}

TEST_CASE("command_catalog: whole-fileset cache hit skips parsing on unchanged rescan") {
    using namespace uclc::catia;

    TempDir temp;
    const SyntheticTree tree = BuildSyntheticTree(temp.path);

    CommandCatalog catalog(tree.db_path_utf8);
    std::string error;
    REQUIRE(catalog.Open(&error));
    CHECK(error.empty());

    ScanOptions opts;
    opts.install_roots = {tree.install_root_utf8};
    opts.settings_dirs = {tree.settings_dir_utf8};
    opts.auto_discover = false;
    opts.full_rebuild = false;
    opts.scan_dlls = true;

    ScanStats first;
    REQUIRE(catalog.Scan(opts, &first, &error));
    CHECK(error.empty());
    CHECK_FALSE(first.cache_hit);
    CHECK(first.files_scanned == 8u);
    CHECK(first.commands_total == 7u);
    CHECK(first.aliases_total == 2u);
    CHECK(first.shortcuts_total == 2u);
    REQUIRE(first.scanned_roots.size() == 2u);
    CHECK(first.warnings.empty());

    const std::string last_scan_before = catalog.GetStatus().last_scan_utc;

    ScanStats second;
    REQUIRE(catalog.Scan(opts, &second, &error));
    CHECK(error.empty());
    CHECK(second.cache_hit);
    CHECK(second.files_scanned == 0u);
    CHECK(second.commands_total == 7u);
    CHECK(second.aliases_total == 2u);
    CHECK(second.shortcuts_total == 2u);
    REQUIRE(second.scanned_roots.size() == 2u);
    CHECK(second.scanned_roots[0] == first.scanned_roots[0]);
    CHECK(second.scanned_roots[1] == first.scanned_roots[1]);
    CHECK(second.warnings.empty());
    CHECK(catalog.GetStatus().last_scan_utc == last_scan_before);

    const auto pad = catalog.GetByHeaderId("CATPadHdr");
    REQUIRE(pad.has_value());
    CHECK(pad->title_zh == "拉伸凸台");
    const auto hits = catalog.Search("PadExtrude");
    REQUIRE_FALSE(hits.empty());
    CHECK(hits[0].cmd.header_id == "CATPadHdr");
}

TEST_CASE("command_catalog: cache invalidates on modified, added, deleted files and option changes") {
    using namespace uclc::catia;

    TempDir temp;
    const SyntheticTree tree = BuildSyntheticTree(temp.path);
    const std::filesystem::path install = temp.path / L"install";
    const std::filesystem::path en =
        install / L"win_b64" / L"resources" / L"msgcatalog" / L"English";

    CommandCatalog catalog(tree.db_path_utf8);
    std::string error;
    REQUIRE(catalog.Open(&error));

    ScanOptions opts;
    opts.install_roots = {tree.install_root_utf8};
    opts.settings_dirs = {tree.settings_dir_utf8};
    opts.auto_discover = false;
    opts.full_rebuild = false;
    opts.scan_dlls = true;

    ScanStats stats;
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK_FALSE(stats.cache_hit);
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK(stats.cache_hit);

    WriteBytes(
        en / L"Sketcher.CATNls",
        "CATSketchHdr.Title = \"Sketch Pro\";\n"
        "CATSketchHdr.ShortHelp = \"Create a sketch profile in depth\";\n"
        "CATSketchExtraHdr.Title = \"Sketch Extra\";\n"
        "OpenInNewWnd.Title = \"Open in New Window\";\n"
        "OpenInNewWnd.ShortHelp = \"Open document in a new window\";\n"
    );
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK_FALSE(stats.cache_hit);
    REQUIRE(catalog.GetByHeaderId("CATSketchExtraHdr").has_value());
    const auto sketch = catalog.GetByHeaderId("CATSketchHdr");
    REQUIRE(sketch.has_value());
    CHECK(sketch->title_en == "Sketch Pro");

    WriteBytes(en / L"Extra.CATNls", "CATAddedFileHdr.Title = \"Added From New File\";\n");
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK_FALSE(stats.cache_hit);
    REQUIRE(catalog.GetByHeaderId("CATAddedFileHdr").has_value());

    std::error_code ec;
    std::filesystem::remove(en / L"Sketcher.CATNls", ec);
    REQUIRE_FALSE(ec);
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK_FALSE(stats.cache_hit);
    CHECK_FALSE(catalog.GetByHeaderId("CATSketchHdr").has_value());
    CHECK_FALSE(catalog.GetByHeaderId("CATSketchExtraHdr").has_value());
    CHECK(catalog.GetByHeaderId("CATAddedFileHdr").has_value());

    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK(stats.cache_hit);
    opts.scan_dlls = false;
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK_FALSE(stats.cache_hit);
    CHECK_FALSE(catalog.GetByHeaderId("CATDllOnlyHdr").has_value());
    CHECK(catalog.GetByHeaderId("CATPadHdr").has_value());
}

TEST_CASE("command_catalog: full_rebuild bypasses cache hit") {
    using namespace uclc::catia;

    TempDir temp;
    const SyntheticTree tree = BuildSyntheticTree(temp.path);

    CommandCatalog catalog(tree.db_path_utf8);
    std::string error;
    REQUIRE(catalog.Open(&error));

    ScanOptions opts;
    opts.install_roots = {tree.install_root_utf8};
    opts.settings_dirs = {tree.settings_dir_utf8};
    opts.auto_discover = false;
    opts.full_rebuild = false;
    opts.scan_dlls = true;

    ScanStats stats;
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK_FALSE(stats.cache_hit);
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK(stats.cache_hit);

    opts.full_rebuild = true;
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK_FALSE(stats.cache_hit);
    CHECK(stats.files_scanned == 8u);
    CHECK(stats.commands_total == 7u);
    CHECK(stats.aliases_total == 2u);
    CHECK(stats.shortcuts_total == 2u);
}

TEST_CASE("command_catalog: async scan_start and scan_status lifecycle") {
    using namespace uclc::catia;

    TempDir temp;
    const SyntheticTree tree = BuildSyntheticTree(temp.path);

    CommandCatalog catalog(tree.db_path_utf8);
    std::string error;
    REQUIRE(catalog.Open(&error));

    uclc::rpc::RuntimeInfo info;
    info.pid = 4545u;
    info.parent_pid = 1440u;
    uclc::rpc::JsonRpcDispatcher dispatcher(std::move(info));
    RegisterCatalogRpcMethods(dispatcher, catalog);

    {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"catalog.scan_status","params":null,"id":1})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        CHECK(yyjson_obj_get(root, "error") == nullptr);
        yyjson_val* result = yyjson_obj_get(root, "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(result, "state"))) == "idle");
        CHECK(yyjson_is_false(yyjson_obj_get(result, "running")));
        CHECK(yyjson_is_null(yyjson_obj_get(result, "result")));
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "job_id")) == 0u);
        CHECK(yyjson_is_str(yyjson_obj_get(result, "phase")));
        CHECK(yyjson_is_str(yyjson_obj_get(result, "error")));
        CHECK(yyjson_is_uint(yyjson_obj_get(result, "files_scanned")));
        CHECK(yyjson_is_uint(yyjson_obj_get(result, "files_total")));
        CHECK(yyjson_is_uint(yyjson_obj_get(result, "elapsed_ms")));
    }

    {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"catalog.scan_status","params":[1],"id":2})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        CHECK(yyjson_obj_get(root, "error") == nullptr);
        yyjson_val* result = yyjson_obj_get(root, "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(result, "state"))) == "idle");
    }

    const std::string start_req =
        std::string("{\"jsonrpc\":\"2.0\",\"method\":\"catalog.scan_start\",\"params\":{") +
        "\"install_roots\":[\"" + JsonEscape(tree.install_root_utf8) + "\"]," +
        "\"settings_dirs\":[\"" + JsonEscape(tree.settings_dir_utf8) + "\"]," +
        "\"auto_discover\":false,\"scan_dlls\":true},\"id\":3}";

    std::uint64_t job_id = 0;
    {
        const auto res = dispatcher.Dispatch(start_req);
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        CHECK(yyjson_obj_get(root, "error") == nullptr);
        yyjson_val* result = yyjson_obj_get(root, "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_is_true(yyjson_obj_get(result, "started")));
        CHECK(yyjson_is_false(yyjson_obj_get(result, "already_running")));
        CHECK(yyjson_is_true(yyjson_obj_get(result, "running")));
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(result, "state"))) == "running");
        job_id = yyjson_get_uint(yyjson_obj_get(result, "job_id"));
        CHECK(job_id >= 1u);
        CHECK(yyjson_is_uint(yyjson_obj_get(result, "files_scanned")));
        CHECK(yyjson_is_uint(yyjson_obj_get(result, "files_total")));
        CHECK(yyjson_is_uint(yyjson_obj_get(result, "elapsed_ms")));
        CHECK(yyjson_is_null(yyjson_obj_get(result, "result")));
        CHECK(yyjson_is_str(yyjson_obj_get(result, "error")));
    }

    std::string final_state;
    for (int attempt = 0; attempt < 5000; ++attempt) {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"catalog.scan_status","params":{},"id":4})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        CHECK(yyjson_obj_get(root, "error") == nullptr);
        yyjson_val* result = yyjson_obj_get(root, "result");
        REQUIRE(yyjson_is_obj(result));
        const std::string_view state(yyjson_get_str(yyjson_obj_get(result, "state")));
        if (state == "done" || state == "error") {
            CHECK(yyjson_get_uint(yyjson_obj_get(result, "job_id")) == job_id);
            CHECK(yyjson_is_false(yyjson_obj_get(result, "running")));
            CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(result, "phase"))) == "done");
            CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(result, "error"))).empty());
            yyjson_val* scan_result = yyjson_obj_get(result, "result");
            REQUIRE(yyjson_is_obj(scan_result));
            CHECK(yyjson_is_true(yyjson_obj_get(scan_result, "ok")));
            CHECK(yyjson_get_uint(yyjson_obj_get(scan_result, "files_scanned")) == 8u);
            CHECK(yyjson_get_uint(yyjson_obj_get(scan_result, "commands_total")) == 7u);
            CHECK(yyjson_get_uint(yyjson_obj_get(scan_result, "aliases_total")) == 2u);
            CHECK(yyjson_get_uint(yyjson_obj_get(scan_result, "shortcuts_total")) == 2u);
            CHECK(yyjson_is_false(yyjson_obj_get(scan_result, "cache_hit")));
            yyjson_val* roots = yyjson_obj_get(scan_result, "scanned_roots");
            REQUIRE(yyjson_is_arr(roots));
            CHECK(yyjson_arr_size(roots) == 2u);
            CHECK(yyjson_is_arr(yyjson_obj_get(scan_result, "warnings")));
            final_state = std::string(state);
            break;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
    CHECK(final_state == "done");

    std::uint64_t second_job_id = 0;
    {
        const auto res = dispatcher.Dispatch(start_req);
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_is_true(yyjson_obj_get(result, "started")));
        CHECK(yyjson_is_false(yyjson_obj_get(result, "already_running")));
        second_job_id = yyjson_get_uint(yyjson_obj_get(result, "job_id"));
        CHECK(second_job_id == job_id + 1u);
    }
    {
        const ScanProgressSnapshot done = WaitForScanCompletion(catalog, second_job_id);
        REQUIRE(done.state == "done");
        REQUIRE(done.result.has_value());
        CHECK(done.result->cache_hit);
        CHECK(done.result->files_scanned == 0u);
        CHECK(done.result->commands_total == 7u);
    }

    // Concurrent start while running (or immediately after finish) stays clean.
    ScanOptions opts;
    opts.install_roots = {tree.install_root_utf8};
    opts.settings_dirs = {tree.settings_dir_utf8};
    opts.auto_discover = false;
    opts.scan_dlls = true;
    const AsyncScanStartResult first = catalog.StartAsyncScan(opts);
    REQUIRE(first.started);
    const AsyncScanStartResult second = catalog.StartAsyncScan(opts);
    CHECK((second.started || second.already_running));
    std::uint64_t latest_job = 0;
    if (second.already_running) {
        CHECK_FALSE(second.started);
        CHECK(second.status.running);
        CHECK(second.status.job_id == first.status.job_id);
        latest_job = first.status.job_id;
    } else {
        CHECK(second.started);
        CHECK(second.status.job_id == first.status.job_id + 1u);
        latest_job = second.status.job_id;
    }
    const ScanProgressSnapshot done = WaitForScanCompletion(catalog, latest_job);
    CHECK(done.state == "done");
    CHECK_FALSE(done.running);
    REQUIRE(done.result.has_value());
    CHECK(done.result->commands_total == 7u);
}

TEST_CASE("command_catalog: ParseCatEnvText expands CSIDL_* tokens case-insensitively") {
    using uclc::catia::ParseCatEnvText;

    const auto get_env = [](const wchar_t* name) -> std::wstring {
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
        return buffer;
    };
    const auto set_env = [](const wchar_t* name, const std::wstring& value) {
        SetEnvironmentVariableW(name, value.empty() ? nullptr : value.c_str());
    };

    const std::wstring saved_appdata = get_env(L"APPDATA");
    const std::wstring saved_local_appdata = get_env(L"LOCALAPPDATA");
    const std::wstring saved_program_data = get_env(L"ProgramData");
    const std::wstring saved_user_profile = get_env(L"USERPROFILE");

    set_env(L"APPDATA", L"C:\\UclcTest\\Roaming");
    set_env(L"LOCALAPPDATA", L"C:\\UclcTest\\Local");
    set_env(L"ProgramData", L"C:\\UclcTest\\ProgramData");
    set_env(L"USERPROFILE", L"C:\\UclcTest\\Profile");

    const std::string env_text =
        "CATUserSettingPath=CSIDL_APPDATA\\DassaultSystemes\\CATSettings\n"
        "CATMsgCatalogPath=csidl_local_appdata\\DS\\msg\n"
        "CATDictionaryPath=CSIDL_PERSONAL\\dict\n"
        "CATInstallPath=CSIDL_COMMON_APPDATA\\DS\\win_b64\n";

    const uclc::catia::CatEnvPaths paths = ParseCatEnvText(env_text);
    REQUIRE(paths.user_setting_paths.size() == 1u);
    CHECK(paths.user_setting_paths[0] == "C:\\UclcTest\\Roaming\\DassaultSystemes\\CATSettings");
    REQUIRE(paths.msg_catalog_paths.size() == 1u);
    CHECK(paths.msg_catalog_paths[0] == "C:\\UclcTest\\Local\\DS\\msg");
    REQUIRE(paths.dict_paths.size() == 1u);
    CHECK(paths.dict_paths[0] == "C:\\UclcTest\\Profile\\Documents\\dict");
    REQUIRE(paths.install_roots.size() == 1u);
    CHECK(paths.install_roots[0] == "C:\\UclcTest\\ProgramData\\DS\\win_b64");

    set_env(L"APPDATA", L"");
    const uclc::catia::CatEnvPaths untouched =
        ParseCatEnvText("CATUserSettingPath=CSIDL_APPDATA\\DassaultSystemes\\CATSettings\n");
    REQUIRE(untouched.user_setting_paths.size() == 1u);
    CHECK(untouched.user_setting_paths[0] == "CSIDL_APPDATA\\DassaultSystemes\\CATSettings");

    set_env(L"APPDATA", saved_appdata);
    set_env(L"LOCALAPPDATA", saved_local_appdata);
    set_env(L"ProgramData", saved_program_data);
    set_env(L"USERPROFILE", saved_user_profile);
}

TEST_CASE("command_catalog: DiscoverLocalCatiaSources populates settings_dirs for existing dirs") {
    using namespace uclc::catia;

    TempDir temp;
    const std::filesystem::path settings = temp.path / L"CATSettings";
    std::error_code ec;
    std::filesystem::create_directories(settings, ec);

    DiscoverySources sources;
    const std::string existing = WideToUtf8Test(settings.wstring());
    const std::string missing = WideToUtf8Test((temp.path / L"NoSuchCATSettings").wstring());
    sources.settings_dirs = {existing, missing};

    ScanOptions out;
    std::vector<std::string> warnings;
    DiscoverLocalCatiaSources(sources, out, warnings);
    REQUIRE(out.settings_dirs.size() == 1u);
    CHECK(out.settings_dirs[0] == existing);
    CHECK(out.install_roots.empty());
    CHECK(out.env_files.empty());
    CHECK(warnings.empty());
}

TEST_CASE("command_catalog: ListShortcuts merges user and default shortcuts with dedup") {
    using namespace uclc::catia;

    TempDir temp;
    const SyntheticTree tree = BuildSyntheticTree(temp.path);
    const std::filesystem::path en =
        temp.path / L"install" / L"win_b64" / L"resources" / L"msgcatalog" / L"English";
    WriteBytes(
        en / L"PartDesign.CATRsc",
        "CATPocketHdr.Accelerator = \"Ctrl+P\";\n"
    );

    CommandCatalog catalog(tree.db_path_utf8);
    std::string error;
    REQUIRE(catalog.Open(&error));

    ScanOptions opts;
    opts.install_roots = {tree.install_root_utf8};
    opts.settings_dirs = {tree.settings_dir_utf8};
    opts.full_rebuild = true;
    opts.scan_dlls = false;
    ScanStats stats;
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK(error.empty());

    std::size_t total = 0u;
    std::size_t user_count = 0u;
    std::size_t default_count = 0u;
    const auto all = catalog.ListShortcuts("all", 500, 0, &total, &user_count, &default_count);
    CHECK(total == 3u);
    CHECK(user_count == 2u);
    CHECK(default_count == 1u);
    REQUIRE(all.size() == 3u);
    CHECK(all[0].header_id == "CATPadHdr");
    CHECK(all[0].accelerator == "Ctrl+U");
    CHECK(all[0].source == "user");
    CHECK_FALSE(all[0].source_file.empty());
    CHECK(all[0].title_zh == "拉伸凸台");
    CHECK(all[0].title_en == "Pad");
    CHECK(all[0].workbench_id == "PartDesign");
    CHECK(all[1].header_id == "CATSketchHdr");
    CHECK(all[1].accelerator == "Ctrl+Shift+S");
    CHECK(all[1].source == "user");
    CHECK(all[1].title_en == "Sketch");
    CHECK(all[1].workbench_id == "Sketcher");
    CHECK(all[2].header_id == "CATPocketHdr");
    CHECK(all[2].accelerator == "Ctrl+P");
    CHECK(all[2].source == "default");
    CHECK_FALSE(all[2].source_file.empty());
    CHECK(all[2].title_zh == "凹槽");
    CHECK(all[2].title_en == "Pocket");
    CHECK(all[2].workbench_id == "PartDesign");

    std::size_t filtered_total = 0u;
    std::size_t filtered_user = 0u;
    std::size_t filtered_default = 0u;
    const auto users = catalog.ListShortcuts("user", 500, 0, &filtered_total, &filtered_user, &filtered_default);
    CHECK(filtered_total == 2u);
    CHECK(filtered_user == 2u);
    CHECK(filtered_default == 1u);
    REQUIRE(users.size() == 2u);
    CHECK(users[0].source == "user");
    CHECK(users[1].source == "user");

    const auto defaults = catalog.ListShortcuts("default", 500, 0, &filtered_total, &filtered_user, &filtered_default);
    CHECK(filtered_total == 1u);
    CHECK(filtered_user == 2u);
    CHECK(filtered_default == 1u);
    REQUIRE(defaults.size() == 1u);
    CHECK(defaults[0].header_id == "CATPocketHdr");
    CHECK(defaults[0].source == "default");

    const auto page = catalog.ListShortcuts("all", 1, 1, &total, &user_count, &default_count);
    CHECK(total == 3u);
    REQUIRE(page.size() == 1u);
    CHECK(page[0].header_id == "CATSketchHdr");

    const auto clamped = catalog.ListShortcuts("all", 0, 0, &total, &user_count, &default_count);
    CHECK(total == 3u);
    CHECK(clamped.size() == 1u);
}

TEST_CASE("command_catalog: JSON-RPC catalog.shortcuts filtering, pagination, validation") {
    using namespace uclc::catia;

    TempDir temp;
    const SyntheticTree tree = BuildSyntheticTree(temp.path);
    const std::filesystem::path en =
        temp.path / L"install" / L"win_b64" / L"resources" / L"msgcatalog" / L"English";
    WriteBytes(
        en / L"PartDesign.CATRsc",
        "CATPocketHdr.Accelerator = \"Ctrl+P\";\n"
    );

    CommandCatalog catalog(tree.db_path_utf8);
    std::string error;
    REQUIRE(catalog.Open(&error));

    ScanOptions opts;
    opts.install_roots = {tree.install_root_utf8};
    opts.settings_dirs = {tree.settings_dir_utf8};
    opts.full_rebuild = true;
    opts.scan_dlls = false;
    ScanStats stats;
    REQUIRE(catalog.Scan(opts, &stats, &error));

    uclc::rpc::RuntimeInfo info;
    info.pid = 4646u;
    info.parent_pid = 1441u;
    uclc::rpc::JsonRpcDispatcher dispatcher(std::move(info));
    RegisterCatalogRpcMethods(dispatcher, catalog);

    {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"catalog.shortcuts","params":{},"id":1})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        CHECK(yyjson_obj_get(root, "error") == nullptr);
        yyjson_val* result = yyjson_obj_get(root, "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "total")) == 3u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "user_count")) == 2u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "default_count")) == 1u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "offset")) == 0u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "limit")) == 500u);
        yyjson_val* items = yyjson_obj_get(result, "items");
        REQUIRE(yyjson_is_arr(items));
        REQUIRE(yyjson_arr_size(items) == 3u);
        yyjson_val* first = yyjson_arr_get(items, 0);
        REQUIRE(yyjson_is_obj(first));
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(first, "header_id"))) == "CATPadHdr");
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(first, "accelerator"))) == "Ctrl+U");
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(first, "source"))) == "user");
        CHECK(yyjson_is_str(yyjson_obj_get(first, "source_file")));
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(first, "title_zh"))) == "拉伸凸台");
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(first, "title_en"))) == "Pad");
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(first, "workbench_id"))) == "PartDesign");
        yyjson_val* third = yyjson_arr_get(items, 2);
        REQUIRE(yyjson_is_obj(third));
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(third, "header_id"))) == "CATPocketHdr");
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(third, "source"))) == "default");
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(third, "accelerator"))) == "Ctrl+P");
    }
    {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"catalog.shortcuts","params":{"source":"user"},"id":2})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "total")) == 2u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "user_count")) == 2u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "default_count")) == 1u);
        yyjson_val* items = yyjson_obj_get(result, "items");
        REQUIRE(yyjson_is_arr(items));
        REQUIRE(yyjson_arr_size(items) == 2u);
        for (std::size_t i = 0; i < 2u; ++i) {
            yyjson_val* item = yyjson_arr_get(items, i);
            REQUIRE(yyjson_is_obj(item));
            CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(item, "source"))) == "user");
        }
    }
    {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"catalog.shortcuts","params":{"source":"default"},"id":3})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "total")) == 1u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "user_count")) == 2u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "default_count")) == 1u);
        yyjson_val* items = yyjson_obj_get(result, "items");
        REQUIRE(yyjson_is_arr(items));
        REQUIRE(yyjson_arr_size(items) == 1u);
        yyjson_val* item = yyjson_arr_get(items, 0);
        REQUIRE(yyjson_is_obj(item));
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(item, "header_id"))) == "CATPocketHdr");
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(item, "source"))) == "default");
    }
    {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"catalog.shortcuts","params":{"source":"all","limit":2,"offset":1},"id":4})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "total")) == 3u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "offset")) == 1u);
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "limit")) == 2u);
        yyjson_val* items = yyjson_obj_get(result, "items");
        REQUIRE(yyjson_is_arr(items));
        REQUIRE(yyjson_arr_size(items) == 2u);
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(yyjson_arr_get(items, 0), "header_id"))) == "CATSketchHdr");
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(yyjson_arr_get(items, 1), "header_id"))) == "CATPocketHdr");
    }
    {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"catalog.shortcuts","params":{"source":""},"id":5})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        CHECK(yyjson_obj_get(root, "error") == nullptr);
        yyjson_val* result = yyjson_obj_get(root, "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "total")) == 3u);
    }
    {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"catalog.shortcuts","params":{"source":"bogus"},"id":6})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* err = yyjson_obj_get(yyjson_doc_get_root(doc.get()), "error");
        REQUIRE(yyjson_is_obj(err));
        CHECK(yyjson_get_int(yyjson_obj_get(err, "code")) == uclc::rpc::kInvalidParams);
    }
    {
        const auto res = dispatcher.Dispatch(
            R"({"jsonrpc":"2.0","method":"catalog.shortcuts","params":null,"id":7})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        CHECK(yyjson_obj_get(root, "error") == nullptr);
        yyjson_val* result = yyjson_obj_get(root, "result");
        REQUIRE(yyjson_is_obj(result));
        CHECK(yyjson_get_uint(yyjson_obj_get(result, "total")) == 3u);
    }
}

TEST_CASE("command_catalog: Close during and after async scan does not deadlock") {
    using namespace uclc::catia;

    TempDir temp;
    const SyntheticTree tree = BuildSyntheticTree(temp.path);

    CommandCatalog catalog(tree.db_path_utf8);
    std::string error;
    REQUIRE(catalog.Open(&error));

    ScanOptions opts;
    opts.install_roots = {tree.install_root_utf8};
    opts.settings_dirs = {tree.settings_dir_utf8};
    opts.auto_discover = false;
    opts.scan_dlls = true;

    const AsyncScanStartResult started = catalog.StartAsyncScan(opts);
    REQUIRE(started.started);
    const auto begin = std::chrono::steady_clock::now();
    catalog.Close();
    const auto elapsed_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now() - begin
    ).count();
    CHECK(elapsed_ms < 5000);
    CHECK_FALSE(catalog.GetStatus().open);
    CHECK_FALSE(catalog.GetScanStatus().running);

    {
        CommandCatalog scoped(tree.db_path_utf8);
        std::string scoped_error;
        REQUIRE(scoped.Open(&scoped_error));
        const AsyncScanStartResult scoped_start = scoped.StartAsyncScan(opts);
        REQUIRE(scoped_start.started);
    }
}

TEST_CASE("command_catalog: icon/source dirs dedupe, icon_path resolution, reconstructed source_file") {
    using namespace uclc::catia;

    TempDir temp;
    const SyntheticTree tree = BuildSyntheticTree(temp.path);
    const std::filesystem::path install = temp.path / L"install" / L"win_b64";
    const std::filesystem::path msg_en = install / L"resources" / L"msgcatalog" / L"English";
    const std::filesystem::path icon_normal = install / L"resources" / L"graphic" / L"icons" / L"normal";
    const std::filesystem::path icon_large = install / L"resources" / L"graphic" / L"icons" / L"large";
    std::error_code ec;
    std::filesystem::create_directories(icon_normal, ec);
    std::filesystem::create_directories(icon_large, ec);
    WriteBytes(icon_large / L"I_Pad.gif", "GIF89a");
    WriteBytes(icon_normal / L"I_Pad.bmp", "BM");
    WriteBytes(icon_normal / L"I_Pocket.png", "PNG");
    WriteBytes(msg_en / L"More.CATRsc", "CATPocketHdr.Icon.Normal = \"I_Pocket\";\n");

    CommandCatalog catalog(tree.db_path_utf8);
    std::string error;
    REQUIRE(catalog.Open(&error));
    CHECK(error.empty());

    ScanOptions opts;
    opts.install_roots = {tree.install_root_utf8};
    opts.settings_dirs = {tree.settings_dir_utf8};
    opts.full_rebuild = true;
    opts.scan_dlls = true;
    ScanStats stats;
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK(error.empty());
    CHECK(stats.warnings.empty());
    CHECK(stats.commands_total == 7u);

    // icons: normal subdir + .bmp preferred over gif elsewhere.
    const auto pad = catalog.GetByHeaderId("CATPadHdr");
    REQUIRE(pad.has_value());
    CHECK(pad->icon_name == "I_Pad");
    CHECK(pad->icon_path.find("resources/graphic/icons/normal/I_Pad.bmp") != std::string::npos);
    CHECK(pad->icon_path.find('\\') == std::string::npos);

    const auto pocket = catalog.GetByHeaderId("CATPocketHdr");
    REQUIRE(pocket.has_value());
    CHECK(pocket->icon_path.find("resources/graphic/icons/normal/I_Pocket.png") != std::string::npos);

    // source_file is reconstructed identically across APIs.
    CHECK(pad->source_file.find("resources") != std::string::npos);
    CHECK(pad->source_file.find("PartDesign.CATNls") != std::string::npos);
    CHECK(pad->source_file.ends_with("PartDesign.CATNls"));

    const auto list_items = catalog.List("", 100, 0);
    bool found_list_pad = false;
    for (const CommandRecord& rec : list_items) {
        if (rec.header_id == "CATPadHdr") {
            found_list_pad = true;
            CHECK(rec.source_file == pad->source_file);
            CHECK(rec.icon_path == pad->icon_path);
        }
    }
    CHECK(found_list_pad);

    const auto hits = catalog.Search("CATPadHdr");
    REQUIRE_FALSE(hits.empty());
    CHECK(hits[0].cmd.header_id == "CATPadHdr");
    CHECK(hits[0].cmd.source_file == pad->source_file);
    CHECK(hits[0].cmd.icon_path == pad->icon_path);

    // On-disk schema: commands.source_file is always empty.
    CHECK(QueryRawInt(
              tree.db_path_utf8,
              "SELECT COUNT(*) FROM commands WHERE source_file <> '';"
          ) == 0);
    CHECK(QueryRawInt(
              tree.db_path_utf8,
              "SELECT COUNT(*) FROM commands WHERE source_file_name = '';"
          ) == 0);

    // Deduplication: multiple commands share the same source_dir / icon_dir rows.
    CHECK(QueryRawInt(
              tree.db_path_utf8,
              "SELECT COUNT(*) FROM commands WHERE header_id IN ('CATPadHdr','CATPocketHdr','CATFilletHdr')"
              " AND source_dir_id = (SELECT source_dir_id FROM commands WHERE header_id = 'CATPadHdr');"
          ) == 3);
    CHECK(QueryRawInt(tree.db_path_utf8, "SELECT COUNT(*) FROM source_dirs WHERE dir_path <> '';") ==
          QueryRawInt(
              tree.db_path_utf8,
              "SELECT COUNT(DISTINCT source_dir_id) FROM commands WHERE source_dir_id <> 0;"
          ));
    CHECK(QueryRawInt(tree.db_path_utf8, "SELECT COUNT(*) FROM icon_dirs WHERE dir_path <> '';") == 1);
    CHECK(QueryRawInt(
              tree.db_path_utf8,
              "SELECT COUNT(DISTINCT icon_dir_id) FROM commands WHERE icon_file <> '';"
          ) == 1);
    CHECK(QueryRawInt(
              tree.db_path_utf8,
              "SELECT COUNT(*) FROM commands WHERE header_id IN ('CATPadHdr','CATPocketHdr') AND icon_file <> '';"
          ) == 2);
}

TEST_CASE("command_catalog: opening an old v1 schema database migrates cleanly") {
    using namespace uclc::catia;

    TempDir temp;
    const std::filesystem::path db_dir = temp.path / L"db";
    std::error_code ec;
    std::filesystem::create_directories(db_dir, ec);
    const std::string db_path = WideToUtf8Test((db_dir / L"catalog.sqlite").wstring());

    ExecRawSql(
        db_path,
        "CREATE TABLE catalog_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);"
        "CREATE TABLE catalog_files(path TEXT PRIMARY KEY, mtime_ns INTEGER NOT NULL, size INTEGER NOT NULL);"
        "CREATE TABLE commands(header_id TEXT PRIMARY KEY, title_en TEXT NOT NULL DEFAULT '',"
        " title_zh TEXT NOT NULL DEFAULT '', short_help_en TEXT NOT NULL DEFAULT '',"
        " short_help_zh TEXT NOT NULL DEFAULT '', icon_name TEXT NOT NULL DEFAULT '',"
        " workbench_id TEXT NOT NULL DEFAULT '', accelerator TEXT NOT NULL DEFAULT '',"
        " source_layer TEXT NOT NULL DEFAULT '', source_file TEXT NOT NULL DEFAULT '',"
        " confidence REAL NOT NULL DEFAULT 0.0);"
        "CREATE TABLE command_aliases(header_id TEXT NOT NULL, alias TEXT NOT NULL,"
        " PRIMARY KEY(header_id, alias));"
        "CREATE TABLE user_shortcuts(header_id TEXT NOT NULL, accelerator TEXT NOT NULL,"
        " source_file TEXT NOT NULL DEFAULT '', PRIMARY KEY(header_id, accelerator, source_file));"
        "CREATE VIRTUAL TABLE commands_fts USING fts5("
        " header_id, title_en, title_zh, short_help_en, short_help_zh, aliases, workbench_id,"
        " tokenize='trigram');"
        "INSERT INTO catalog_meta(key, value) VALUES('schema_version', '1');"
        "INSERT INTO catalog_meta(key, value) VALUES('scan_signature', 'v1');"
        "INSERT INTO catalog_files(path, mtime_ns, size) VALUES('C:/old/a.CATNls', 1, 2);"
        "INSERT INTO commands(header_id, title_en, source_file)"
        " VALUES('CATOldHdr', 'Old', 'C:/old/a.CATNls');"
    );

    CommandCatalog catalog(db_path);
    std::string error;
    REQUIRE(catalog.Open(&error));
    CHECK(error.empty());

    const CatalogStatus status = catalog.GetStatus();
    CHECK(status.open);
    CHECK(status.commands_count == 0u);
    CHECK_FALSE(catalog.GetByHeaderId("CATOldHdr").has_value());

    CHECK(QueryRawText(db_path, "SELECT value FROM catalog_meta WHERE key = 'schema_version';") == "2");
    CHECK(QueryRawText(db_path, "SELECT value FROM catalog_meta WHERE key = 'scan_signature';").empty());
    CHECK(QueryRawInt(db_path, "SELECT COUNT(*) FROM catalog_files;") == 0);
    CHECK(QueryRawInt(db_path, "SELECT COUNT(*) FROM icon_dirs WHERE id = 0 AND dir_path = '';") == 1);
    CHECK(QueryRawInt(db_path, "SELECT COUNT(*) FROM source_dirs WHERE id = 0 AND dir_path = '';") == 1);
    CHECK(QueryRawInt(
              db_path,
              "SELECT COUNT(*) FROM pragma_table_info('commands') WHERE name IN "
              "('icon_dir_id','icon_file','source_dir_id','source_file_name');"
          ) == 4);

    // Re-running an empty scan after migration also succeeds.
    ScanOptions opts;
    opts.auto_discover = false;
    opts.full_rebuild = true;
    ScanStats stats;
    REQUIRE(catalog.Scan(opts, &stats, &error));
    CHECK(error.empty());
    CHECK(stats.commands_total == 0u);

    // Re-open after migration is stable.
    catalog.Close();
    CommandCatalog reopened(db_path);
    std::string reopen_error;
    REQUIRE(reopened.Open(&reopen_error));
    CHECK(reopen_error.empty());
}

TEST_CASE("command_catalog: duplicate title search prefers active then general workbench") {
    using namespace uclc::catia;

    TempDir temp;
    const std::string db_path = WideToUtf8Test((temp.path / L"db" / L"catalog.sqlite").wstring());
    CommandCatalog catalog(db_path);
    std::string error;
    REQUIRE(catalog.Open(&error));
    CHECK(error.empty());

    // Ten commands with the same exact title; CAT001AttrPsp sorts first alphabetically
    // in CATPspAttrQuery, so an unordered LIMIT would truncate the preferred matches.
    ExecRawSql(
        db_path,
        "INSERT INTO commands(header_id, title_zh, workbench_id, source_layer, confidence) VALUES"
        "('CAT001AttrPsp', '属性', 'CATPspAttrQuery', 'catnls', 0.95),"
        "('CAT002AttrGeneral', '属性', 'CATAfrGeneralWks', 'catnls', 0.95),"
        "('CAT003AttrPart', '属性', 'CATPcfPartWkb', 'catnls', 0.95),"
        "('CAT004AttrOther', '属性', 'CATAssemblyWkb', 'catnls', 0.95),"
        "('CAT005AttrOther', '属性', 'CATDraftingWkb', 'catnls', 0.95),"
        "('CAT006AttrOther', '属性', 'CATGenerativeWkb', 'catnls', 0.95),"
        "('CAT007AttrOther', '属性', 'CATKinematicsWkb', 'catnls', 0.95),"
        "('CAT008AttrOther', '属性', 'CATManufacturingWkb', 'catnls', 0.95),"
        "('CAT009AttrOther', '属性', 'CATSurfacingWkb', 'catnls', 0.95),"
        "('CAT010AttrOther', '属性', 'CATTolerancingWkb', 'catnls', 0.95);"
    );

    {
        const auto hits = catalog.Search("属性", "CATPcfPartWkb", 1);
        REQUIRE_FALSE(hits.empty());
        CHECK(hits[0].cmd.header_id == "CAT003AttrPart");
        CHECK(hits[0].cmd.workbench_id == "CATPcfPartWkb");
    }
    {
        const auto hits = catalog.Search("属性", "CATShapeDesignWorkbenchWkb", 1);
        REQUIRE_FALSE(hits.empty());
        CHECK(hits[0].cmd.header_id == "CAT002AttrGeneral");
        CHECK(hits[0].cmd.workbench_id == "CATAfrGeneralWks");
    }
    {
        const auto hits = catalog.Search("属性", "", 1);
        REQUIRE_FALSE(hits.empty());
        CHECK(hits[0].cmd.header_id == "CAT002AttrGeneral");
        CHECK(hits[0].cmd.workbench_id == "CATAfrGeneralWks");
    }
}

