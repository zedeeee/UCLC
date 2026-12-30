#include "doctest.h"
#include "config_store.hpp"
#include "json_rpc.hpp"
#include "pipe_server.hpp"

#include <atomic>
#include <cmath>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <memory>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

#include <windows.h>

#include "yyjson.h"

namespace {

namespace fs = std::filesystem;

std::wstring Utf8ToWideTest(std::string_view utf8) {
    if (utf8.empty()) {
        return {};
    }
    const int needed = MultiByteToWideChar(
        CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0
    );
    std::wstring out(static_cast<std::size_t>(needed), L'\0');
    MultiByteToWideChar(
        CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), out.data(), needed
    );
    return out;
}

std::string WideToUtf8Test(std::wstring_view wide) {
    if (wide.empty()) {
        return {};
    }
    const int needed = WideCharToMultiByte(
        CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()), nullptr, 0, nullptr, nullptr
    );
    std::string out(static_cast<std::size_t>(needed), '\0');
    WideCharToMultiByte(
        CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()), out.data(), needed, nullptr, nullptr
    );
    return out;
}

fs::path Utf8Path(std::string_view p) {
    return fs::path(Utf8ToWideTest(p));
}

struct TempDirGuard {
    fs::path root;
    std::string root_utf8;

    explicit TempDirGuard(std::string_view tag) {
        static std::atomic<std::uint32_t> seq{0u};
        const std::uint32_t id = seq.fetch_add(1u, std::memory_order_relaxed);
        const std::wstring name =
            L"uclc_cfg_test_" +
            std::to_wstring(static_cast<std::uint32_t>(GetCurrentProcessId())) + L"_" +
            std::to_wstring(id) + L"_" + Utf8ToWideTest(tag);
        root = fs::temp_directory_path() / name;
        std::error_code ec;
        fs::remove_all(root, ec);
        fs::create_directories(root, ec);
        root_utf8 = uclc::config::NormalizeDirPath(WideToUtf8Test(root.wstring()));
    }

    ~TempDirGuard() {
        std::error_code ec;
        fs::remove_all(root, ec);
    }

    std::string SubPath(std::string_view rel) const {
        return root_utf8 + "\\" + std::string(rel);
    }
};

std::string ReadRawBytes(std::string_view path) {
    std::ifstream ifs(Utf8Path(path), std::ios::binary);
    REQUIRE(ifs.is_open());
    return std::string(std::istreambuf_iterator<char>(ifs), std::istreambuf_iterator<char>());
}

void WriteRawBytes(std::string_view path, std::string_view data) {
    const fs::path p = Utf8Path(path);
    std::error_code ec;
    fs::create_directories(p.parent_path(), ec);
    std::ofstream ofs(p, std::ios::binary | std::ios::trunc);
    REQUIRE(ofs.is_open());
    ofs.write(data.data(), static_cast<std::streamsize>(data.size()));
    REQUIRE(ofs.good());
}

bool HasNoUtf8Bom(std::string_view bytes) {
    return !(bytes.size() >= 3u &&
             static_cast<unsigned char>(bytes[0]) == 0xEFu &&
             static_cast<unsigned char>(bytes[1]) == 0xBBu &&
             static_cast<unsigned char>(bytes[2]) == 0xBFu);
}

bool PathExists(std::string_view path) {
    std::error_code ec;
    return fs::exists(Utf8Path(path), ec);
}

uclc::rpc::YyjsonDocPtr ParseJson(std::string_view json) {
    return uclc::rpc::YyjsonDocPtr(
        yyjson_read(json.data(), json.size(), YYJSON_READ_NOFLAG)
    );
}

std::unique_ptr<uclc::rpc::JsonRpcDispatcher> MakeDispatcherWithStore(uclc::config::ConfigStore& store) {
    uclc::rpc::RuntimeInfo info;
    info.version = uclc::rpc::kCoreVersion;
    info.pid = static_cast<std::uint32_t>(GetCurrentProcessId());
    auto dispatcher = std::make_unique<uclc::rpc::JsonRpcDispatcher>(std::move(info));
    uclc::config::RegisterConfigRpcMethods(*dispatcher, store);
    return dispatcher;
}

std::string MakeUniquePipeName(std::string_view tag) {
    static std::atomic<std::uint32_t> counter{0u};
    const std::uint32_t seq = counter.fetch_add(1u, std::memory_order_relaxed);
    return "uclc-cfg-test-" + std::string(tag) + "-" +
           std::to_string(static_cast<std::uint32_t>(GetCurrentProcessId())) + "-" +
           std::to_string(seq);
}

struct ExclusiveFileLock {
    HANDLE h = INVALID_HANDLE_VALUE;

    explicit ExclusiveFileLock(std::string_view path) {
        const std::wstring wpath = Utf8ToWideTest(path);
        h = CreateFileW(
            wpath.c_str(),
            GENERIC_READ | GENERIC_WRITE,
            0u, // Exclusive lock: blocks both CopyFileW and MoveFileExW replace
            nullptr,
            OPEN_EXISTING,
            FILE_ATTRIBUTE_NORMAL,
            nullptr
        );
    }

    ~ExclusiveFileLock() {
        if (h != INVALID_HANDLE_VALUE) {
            CloseHandle(h);
        }
    }

    bool Locked() const noexcept { return h != INVALID_HANDLE_VALUE; }
};

} // namespace

TEST_CASE("config_store: AtomicWriteUtf8NoBom parent creation, UTF-8 no BOM, .bak, rollback") {
    TempDirGuard tmp("atomic");
    const std::string nested_path = tmp.SubPath(R"(nested\中文目录\data.json)");
    const std::string content_v1 = "{\"text\":\"\xE4\xB8\xAD\xE6\x96\x87\xE6\xB5\x8B\xE8\xAF\x95\"}";
    const std::string content_v2 = R"({"text":"v2"})";

    std::string err;
    REQUIRE(uclc::config::AtomicWriteUtf8NoBom(nested_path, content_v1, &err));
    CHECK(PathExists(nested_path));
    CHECK_FALSE(PathExists(nested_path + ".tmp"));
    CHECK_FALSE(PathExists(nested_path + ".bak")); // NO .bak on initial creation!

    const std::string raw_v1 = ReadRawBytes(nested_path);
    CHECK(HasNoUtf8Bom(raw_v1));
    CHECK(raw_v1 == content_v1);

    REQUIRE(uclc::config::AtomicWriteUtf8NoBom(nested_path, content_v2, &err));
    CHECK(PathExists(nested_path + ".bak"));
    CHECK_FALSE(PathExists(nested_path + ".tmp"));

    const std::string raw_v2 = ReadRawBytes(nested_path);
    const std::string raw_bak = ReadRawBytes(nested_path + ".bak");
    CHECK(HasNoUtf8Bom(raw_v2));
    CHECK(HasNoUtf8Bom(raw_bak));
    CHECK(raw_v2 == content_v2);
    CHECK(raw_bak == content_v1);

    // Reject empty and blank paths
    CHECK_FALSE(uclc::config::AtomicWriteUtf8NoBom("", "x", &err));
    CHECK_FALSE(uclc::config::AtomicWriteUtf8NoBom("   \t\r\n", "x", &err));

    // Reject blocked parent path (regular file acting as parent directory)
    const std::string blocker = tmp.SubPath("blocker_file");
    WriteRawBytes(blocker, "file");
    CHECK_FALSE(uclc::config::AtomicWriteUtf8NoBom(blocker + R"(\child.json)", "x", &err));
    CHECK_FALSE(PathExists(blocker + R"(\child.json.tmp)"));

    // Locked target file: fails cleanly, preserves original content, never leaves .tmp
    {
        ExclusiveFileLock lock(nested_path);
        REQUIRE(lock.Locked());
        CHECK_FALSE(uclc::config::AtomicWriteUtf8NoBom(nested_path, R"({"text":"v3"})", &err));
        CHECK_FALSE(PathExists(nested_path + ".tmp"));
    }
    CHECK(ReadRawBytes(nested_path) == content_v2);
}

TEST_CASE("config_store: NormalizeDirPath, PathsEqual, and SanitizeCommandsFilename") {
    TempDirGuard tmp("norm");

    const std::string expected_sub = tmp.root_utf8 + R"(\sub)";
    CHECK(uclc::config::PathsEqual(
        uclc::config::NormalizeDirPath("  " + expected_sub + R"(\  )"),
        expected_sub
    ));

    std::string slash_path = expected_sub;
    for (char& ch : slash_path) {
        if (ch == '\\') {
            ch = '/';
        }
    }
    CHECK(uclc::config::PathsEqual(uclc::config::NormalizeDirPath(slash_path), expected_sub));

    CHECK(uclc::config::NormalizeDirPath(R"(C:\)") == R"(C:\)");
    CHECK(uclc::config::NormalizeDirPath("C:/") == R"(C:\)");
    CHECK(uclc::config::NormalizeDirPath("   \t\r\n  ").empty());

    std::string upper_root = tmp.root_utf8;
    for (char& ch : upper_root) {
        if (ch >= 'a' && ch <= 'z') {
            ch = static_cast<char>(ch - 'a' + 'A');
        }
    }
    CHECK(uclc::config::PathsEqual(tmp.root_utf8 + R"(\Sub\)", upper_root + R"(\sub)"));
    CHECK_FALSE(uclc::config::PathsEqual(tmp.root_utf8 + R"(\a)", tmp.root_utf8 + R"(\b)"));

    // SanitizeCommandsFilename
    CHECK(uclc::config::SanitizeCommandsFilename("commands.json") == "commands.json");
    CHECK(uclc::config::SanitizeCommandsFilename("  custom_cmds.json  ") == "custom_cmds.json");
    CHECK(uclc::config::SanitizeCommandsFilename("") == "commands.json");
    CHECK(uclc::config::SanitizeCommandsFilename(".") == "commands.json");
    CHECK(uclc::config::SanitizeCommandsFilename("..") == "commands.json");
    CHECK(uclc::config::SanitizeCommandsFilename(R"(..\evil.json)") == "commands.json");
    CHECK(uclc::config::SanitizeCommandsFilename("../evil.json") == "commands.json");
    CHECK(uclc::config::SanitizeCommandsFilename(R"(sub\cmds.json)") == "commands.json");
    CHECK(uclc::config::SanitizeCommandsFilename("sub/cmds.json") == "commands.json");
    CHECK(uclc::config::SanitizeCommandsFilename("C:cmds.json") == "commands.json");
    CHECK(uclc::config::SanitizeCommandsFilename("foo..bar.json") == "commands.json");
}

TEST_CASE("config_store: ToBoolInt parity with legacy AppSettings") {
    auto eval_bool = [](std::string_view json_literal, int fallback = 0) -> int {
        const auto doc = ParseJson(json_literal);
        REQUIRE(doc != nullptr);
        return uclc::config::ToBoolInt(yyjson_doc_get_root(doc.get()), fallback);
    };

    CHECK(eval_bool("1") == 1);
    CHECK(eval_bool("0") == 0);
    CHECK(eval_bool("42") == 1);
    CHECK(eval_bool("-1") == 1);
    CHECK(eval_bool("0.0") == 0);
    CHECK(eval_bool("1.5") == 1);
    CHECK(eval_bool("true") == 1);
    CHECK(eval_bool("false") == 0);
    CHECK(eval_bool(R"("0")") == 0);
    CHECK(eval_bool(R"("1")") == 1);
    CHECK(eval_bool(R"("true")") == 1);
    CHECK(eval_bool(R"("TRUE")") == 1);
    CHECK(eval_bool(R"("false")") == 0);
    CHECK(eval_bool(R"("yes")") == 1);
    CHECK(eval_bool(R"("no")") == 0);
    CHECK(eval_bool(R"("on")") == 1);
    CHECK(eval_bool(R"("off")") == 0);
    CHECK(eval_bool(R"(" 2 ")") == 1);
    CHECK(eval_bool(R"("0.0")") == 0);
    CHECK(eval_bool(R"("")", 0) == 0);
    CHECK(eval_bool(R"("")", 1) == 1);
    CHECK(eval_bool(R"("garbage")", 0) == 0);
    CHECK(eval_bool(R"("garbage")", 1) == 1);
    CHECK(eval_bool(R"("1abc")", 0) == 0);
    CHECK(eval_bool("null", 1) == 1);
    CHECK(eval_bool("[]", 1) == 1);
    CHECK(eval_bool("{}", 0) == 0);
    CHECK(uclc::config::ToBoolInt(nullptr, 1) == 1);
}

TEST_CASE("config_store: NormalizeHudConfig clamps ranges, enforces hover invariant, normalizes dock/hint") {
    SUBCASE("defaults on empty object") {
        const auto doc = ParseJson("{}");
        const auto h = uclc::config::NormalizeHudConfig(yyjson_doc_get_root(doc.get()));
        CHECK(h.enabled == 1);
        CHECK(h.font_size == 12);
        CHECK(h.input_transparency == 127);
        CHECK(h.list_transparency == 242);
        CHECK(h.hover_transparency == 0);
        CHECK(h.text_hint == 5);
        CHECK(h.dock_mode == "cursor");
        CHECK(h.bottom_input_transparency == 90);
        CHECK(h.bottom_list_transparency == 200);
        CHECK(h.bottom_hover_transparency == 10);
    }

    SUBCASE("clamps high/low and enforces HoverTransparency <= min(Input, List)") {
        const auto doc = ParseJson(R"({
            "Enabled": 0,
            "FontSize": 99,
            "InputTransparency": 80,
            "ListTransparency": 300,
            "HoverTransparency": 150,
            "TextHint": 2,
            "DockMode": "  BOTTOM  ",
            "BottomInputTransparency": 5,
            "BottomListTransparency": 200,
            "BottomHoverTransparency": 50
        })");
        const auto h = uclc::config::NormalizeHudConfig(yyjson_doc_get_root(doc.get()));
        CHECK(h.enabled == 0);
        CHECK(h.font_size == 18);
        CHECK(h.input_transparency == 80);
        CHECK(h.list_transparency == 255);
        CHECK(h.hover_transparency == 80);
        CHECK(h.text_hint == 2);
        CHECK(h.dock_mode == "bottom");
        CHECK(h.bottom_input_transparency == 5);
        CHECK(h.bottom_list_transparency == 200);
        CHECK(h.bottom_hover_transparency == 5);
    }

    SUBCASE("rejects invalid text_hint, invalid dock_mode, and non-integer strings") {
        const auto doc = ParseJson(R"({
            "FontSize": "4",
            "InputTransparency": "-10",
            "ListTransparency": "abc",
            "TextHint": 3,
            "DockMode": "top",
            "BottomInputTransparency": "12.5",
            "BottomListTransparency": "4",
            "BottomHoverTransparency": "9999999999999999999999"
        })");
        const auto h = uclc::config::NormalizeHudConfig(yyjson_doc_get_root(doc.get()));
        CHECK(h.font_size == 10);
        CHECK(h.input_transparency == 0);
        CHECK(h.list_transparency == 242);
        CHECK(h.hover_transparency == 0);
        CHECK(h.text_hint == 5);
        CHECK(h.dock_mode == "cursor");
        CHECK(h.bottom_input_transparency == 90);
        CHECK(h.bottom_list_transparency == 4);
        CHECK(h.bottom_hover_transparency == 4);
    }
}

TEST_CASE("config_store: NormalizeEdgeAdvisorConfig parity with legacy AppSettings") {
    SUBCASE("defaults") {
        const auto doc = ParseJson("{}");
        const auto ea = uclc::config::NormalizeEdgeAdvisorConfig(yyjson_doc_get_root(doc.get()));
        CHECK(ea.scope == "body");
        CHECK(ea.angle_tol_deg == doctest::Approx(5.0));
        CHECK(ea.len_tol_mm == doctest::Approx(0.1));
        CHECK(ea.sharp_angle_tol_deg == doctest::Approx(5.0));
        CHECK(ea.strict_dir_tol_deg == doctest::Approx(0.1));
        CHECK(ea.strict_len_tol_mm == doctest::Approx(0.01));
        CHECK(ea.keep_unknown_sharp == true);
        CHECK(ea.allow_dialog_mode == false);
        CHECK(ea.debounce_ms == 200);
        CHECK(ea.poll_ms == 200);
        CHECK(ea.max_edges == 2500);
        CHECK(ea.max_ms == 3500);
        CHECK(ea.b27_graphic_dir.empty());
    }

    SUBCASE("high clamping") {
        const auto doc = ParseJson(R"({
            "scope": "part",
            "angle_tol_deg": 999,
            "len_tol_mm": 99999,
            "sharp_angle_tol_deg": 999,
            "strict_dir_tol_deg": 999,
            "strict_len_tol_mm": 999,
            "debounce_ms": 99999,
            "poll_ms": 99999,
            "max_edges": 99999,
            "max_ms": 99999,
            "keep_unknown_sharp": 1,
            "allow_dialog_mode": 0
        })");
        const auto ea = uclc::config::NormalizeEdgeAdvisorConfig(yyjson_doc_get_root(doc.get()));
        CHECK(ea.scope == "body");
        CHECK(ea.angle_tol_deg == doctest::Approx(89.0));
        CHECK(ea.len_tol_mm == doctest::Approx(1000.0));
        CHECK(ea.sharp_angle_tol_deg == doctest::Approx(89.0));
        CHECK(ea.strict_dir_tol_deg == doctest::Approx(10.0));
        CHECK(ea.strict_len_tol_mm == doctest::Approx(10.0));
        CHECK(ea.debounce_ms == 2000);
        CHECK(ea.poll_ms == 2000);
        CHECK(ea.max_edges == 10000);
        CHECK(ea.max_ms == 20000);
        CHECK(ea.keep_unknown_sharp == true);
        CHECK(ea.allow_dialog_mode == false);
    }

    SUBCASE("low clamping including len_tol_mm < 0 -> -1.0") {
        const auto doc = ParseJson(R"({
            "angle_tol_deg": -5,
            "len_tol_mm": -0.01,
            "sharp_angle_tol_deg": 0.01,
            "strict_dir_tol_deg": 0.0001,
            "strict_len_tol_mm": 0.00001,
            "debounce_ms": 1,
            "poll_ms": 1,
            "max_edges": 1,
            "max_ms": 1
        })");
        const auto ea = uclc::config::NormalizeEdgeAdvisorConfig(yyjson_doc_get_root(doc.get()));
        CHECK(ea.angle_tol_deg == doctest::Approx(0.0));
        CHECK(ea.len_tol_mm == doctest::Approx(-1.0));
        CHECK(ea.sharp_angle_tol_deg == doctest::Approx(0.5));
        CHECK(ea.strict_dir_tol_deg == doctest::Approx(0.01));
        CHECK(ea.strict_len_tol_mm == doctest::Approx(0.001));
        CHECK(ea.debounce_ms == 50);
        CHECK(ea.poll_ms == 100);
        CHECK(ea.max_edges == 50);
        CHECK(ea.max_ms == 200);
        CHECK(ea.keep_unknown_sharp == true);
        CHECK(ea.allow_dialog_mode == false);
    }

    SUBCASE("invalid strings fall back, valid strings and rounding accepted") {
        const auto doc = ParseJson(R"({
            "angle_tol_deg": "abc",
            "len_tol_mm": "",
            "debounce_ms": "bad",
            "poll_ms": 150.6,
            "max_edges": "10000",
            "max_ms": "20000",
            "keep_unknown_sharp": "no",
            "allow_dialog_mode": "yes",
            "b27_graphic_dir": "  D:\\b27\\dir  "
        })");
        const auto ea = uclc::config::NormalizeEdgeAdvisorConfig(yyjson_doc_get_root(doc.get()));
        CHECK(ea.angle_tol_deg == doctest::Approx(5.0));
        CHECK(ea.len_tol_mm == doctest::Approx(0.1));
        CHECK(ea.debounce_ms == 200);
        CHECK(ea.poll_ms == 151);
        CHECK(ea.max_edges == 10000);
        CHECK(ea.max_ms == 20000);
        CHECK(ea.keep_unknown_sharp == false);
        CHECK(ea.allow_dialog_mode == true);
        CHECK(ea.b27_graphic_dir == R"(D:\b27\dir)");
    }
}

TEST_CASE("config_store: LoadJsonFileStrict strips optional BOM and rejects malformed JSON without touching disk") {
    TempDirGuard tmp("strict_json");
    std::string err;

    // Valid object with UTF-8 BOM
    const std::string bom_path = tmp.SubPath("with_bom.json");
    WriteRawBytes(bom_path, "\xEF\xBB\xBF{\"ok\":1}");
    {
        const auto doc = uclc::config::LoadJsonFileStrict(bom_path, &err);
        REQUIRE(doc != nullptr);
        CHECK(yyjson_get_int(yyjson_obj_get(yyjson_doc_get_root(doc.get()), "ok")) == 1);
    }

    struct BadCase {
        const char* name;
        std::string content;
    };
    const std::vector<BadCase> bad_cases = {
        {"malformed.json", "{ broken json"},
        {"trailing_comma.json", R"({"a": 1,})"},
        {"comment_block.json", R"(/* comment */ {"a": 1})"},
        {"comment_line.json", "{\"a\": 1} // trailing comment\n"},
        {"mismatched.json", R"({"a": [1, 2})"},
        {"unterminated.json", R"({"a": 1)"},
        {"trailing_garbage.json", R"({"a": 1} extra)"},
        {"ctrl_char.json", std::string("{\"a\":\"x") + std::string(1, '\x01') + "y\"}"},
        {"empty.json", "   \n\t "},
        {"bom_only.json", "\xEF\xBB\xBF   "},
        {"top_array.json", "[1, 2, 3]"},
        {"top_string.json", R"("hello")"},
    };

    for (const auto& tc : bad_cases) {
        const std::string p = tmp.SubPath(tc.name);
        WriteRawBytes(p, tc.content);
        const auto doc = uclc::config::LoadJsonFileStrict(p, &err);
        CHECK_MESSAGE(doc == nullptr, "Expected failure for ", tc.name);
        CHECK(PathExists(p));
        CHECK(ReadRawBytes(p) == tc.content);
    }
}

TEST_CASE("config_store: fresh install creates v2 local.json + config.json without .state or .bak") {
    TempDirGuard tmp("fresh");
    const std::string cfg_dir = tmp.SubPath("app_data");

    uclc::config::ConfigStore store(cfg_dir);
    std::string err;
    REQUIRE(store.Load(&err));
    CHECK(store.IsLoaded());
    CHECK_FALSE(store.MigratedFromV3());

    CHECK(PathExists(store.LocalJsonPath()));
    CHECK(PathExists(store.ConfigJsonPath()));
    CHECK_FALSE(PathExists(store.LocalJsonPath() + ".bak"));
    CHECK_FALSE(PathExists(store.ConfigJsonPath() + ".bak"));
    CHECK_FALSE(PathExists(cfg_dir + R"(\.state)"));

    CHECK(HasNoUtf8Bom(ReadRawBytes(store.LocalJsonPath())));
    CHECK(HasNoUtf8Bom(ReadRawBytes(store.ConfigJsonPath())));

    const auto cfg_disk = uclc::config::LoadJsonFileStrict(store.ConfigJsonPath(), &err);
    REQUIRE(cfg_disk != nullptr);
    yyjson_val* cfg_root = yyjson_doc_get_root(cfg_disk.get());
    CHECK(yyjson_get_int(yyjson_obj_get(cfg_root, "schema_version")) == 2);
    CHECK(yyjson_obj_get(cfg_root, "General") == nullptr);
    CHECK(yyjson_obj_get(cfg_root, "UserConf") == nullptr);
    CHECK(yyjson_obj_get(yyjson_obj_get(cfg_root, "Everything"), "Path") == nullptr);

    // Reloading must remain idempotent
    uclc::config::ConfigStore store2(cfg_dir);
    REQUIRE(store2.Load(&err));
    CHECK_FALSE(store2.MigratedFromV3());
}

TEST_CASE("config_store: custom config_dir anti-backflow and inaccessible fallback") {
    TempDirGuard tmp("anti_backflow");
    const std::string def_dir = tmp.SubPath("default");
    const std::string sync_dir = tmp.SubPath("sync_cloud");
    fs::create_directories(Utf8Path(def_dir));
    fs::create_directories(Utf8Path(sync_dir));

    // Machine-local layer in default/local.json
    WriteRawBytes(def_dir + R"(\local.json)", std::string(R"({
        "schema_version": 2,
        "config_dir": ")") + [&]() {
            std::string esc;
            for (char c : sync_dir) {
                if (c == '\\') esc += "\\\\";
                else esc += c;
            }
            return esc;
        }() + R"(",
        "startup": 1,
        "desktop_shortcut": 1,
        "everything_path": "D:\\local\\Everything.exe",
        "b27_graphic_dir": "  D:\\local\\b27  ",
        "updater_state": {
            "LastCheckTime": "20261229010101"
        }
    })");

    // Foreign sync config containing conflicting/empty/0 local fields + LastCheckTime + unknown section
    WriteRawBytes(sync_dir + R"(\config.json)", R"({
        "schema_version": 2,
        "general": { "debug": 1, "startup": 0, "desktop_shortcut": 0 },
        "General": { "Startup": 0, "DesktopShortcut": 0, "Theme": "sync_theme" },
        "user_conf": { "commands_file": "commands.json", "config_dir": "\\\\foreign\\share\\UCLC" },
        "Everything": { "Enabled": 1, "Path": "", "Hotkey": "Alt+F" },
        "EdgeAdvisor": { "angle_tol_deg": 12.0, "b27_graphic_dir": "Z:\\foreign\\b27" },
        "Updater": { "Enabled": 1, "Channel": "Preview", "LastCheckTime": "20200101000000" },
        "CustomSection": { "answer": 42 }
    })");

    uclc::config::ConfigStore store(def_dir);
    std::string err;
    REQUIRE(store.Load(&err));
    CHECK_FALSE(store.MigratedFromV3());
    CHECK(uclc::config::PathsEqual(store.ActiveConfigDir(), sync_dir));
    CHECK(uclc::config::PathsEqual(store.ConfigJsonPath(), sync_dir + R"(\config.json)"));

    auto dispatcher = MakeDispatcherWithStore(store);
    const auto get_res = dispatcher->Dispatch(R"({"jsonrpc":"2.0","method":"config.get","id":1})");
    REQUIRE(get_res.response_json.has_value());
    const auto resp_doc = ParseJson(*get_res.response_json);
    REQUIRE(resp_doc != nullptr);
    yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(resp_doc.get()), "result");
    REQUIRE(yyjson_is_obj(result));

    // Verify local ALWAYS wins on all 5 fields in effective
    yyjson_val* eff = yyjson_obj_get(result, "effective");
    REQUIRE(yyjson_is_obj(eff));
    CHECK(uclc::config::PathsEqual(
        yyjson_get_str(yyjson_obj_get(yyjson_obj_get(eff, "user_conf"), "config_dir")),
        sync_dir
    ));
    CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(eff, "general"), "startup")) == 1);
    CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(eff, "general"), "desktop_shortcut")) == 1);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(yyjson_obj_get(eff, "Everything"), "Path"))) ==
          R"(D:\local\Everything.exe)");
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(yyjson_obj_get(eff, "EdgeAdvisor"), "b27_graphic_dir"))) ==
          R"(D:\local\b27)");

    // Sync values preserved
    CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(eff, "general"), "debug")) == 1);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(yyjson_obj_get(eff, "General"), "Theme"))) == "sync_theme");
    CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(eff, "Everything"), "Enabled")) == 1);
    CHECK(yyjson_get_real(yyjson_obj_get(yyjson_obj_get(eff, "EdgeAdvisor"), "angle_tol_deg")) ==
          doctest::Approx(12.0));
    CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(eff, "CustomSection"), "answer")) == 42);

    // Patch sync attempting to inject local fields & LastCheckTime: MUST be stripped on disk!
    const auto patch_res = dispatcher->Dispatch(R"({
        "jsonrpc": "2.0",
        "method": "config.patch",
        "params": {
            "sync": {
                "Everything": { "Hotkey": "Ctrl+Alt+E", "Path": "Z:\\backflow.exe" },
                "EdgeAdvisor": { "angle_tol_deg": 18.5, "b27_graphic_dir": "Z:\\backflow_b27" },
                "General": { "Startup": 0, "DesktopShortcut": 0 },
                "user_conf": { "config_dir": "Z:\\backflow_dir" },
                "Updater": { "LastCheckTime": "20990101" },
                "HUD": { "FontSize": 25, "InputTransparency": 60, "HoverTransparency": 100, "InputAlpha": 123, "ListAlpha": 45 }
            }
        },
        "id": 2
    })");
    REQUIRE(patch_res.response_json.has_value());
    const auto patch_doc = ParseJson(*patch_res.response_json);
    REQUIRE(yyjson_obj_get(yyjson_doc_get_root(patch_doc.get()), "error") == nullptr);

    // Inspect sync config.json on disk
    const auto sync_disk = uclc::config::LoadJsonFileStrict(sync_dir + R"(\config.json)", &err);
    REQUIRE(sync_disk != nullptr);
    yyjson_val* sd = yyjson_doc_get_root(sync_disk.get());
    CHECK(yyjson_get_int(yyjson_obj_get(sd, "schema_version")) == 2);
    CHECK(yyjson_obj_get(yyjson_obj_get(sd, "user_conf"), "config_dir") == nullptr);
    CHECK(yyjson_obj_get(yyjson_obj_get(sd, "general"), "startup") == nullptr);
    CHECK(yyjson_obj_get(yyjson_obj_get(sd, "general"), "desktop_shortcut") == nullptr);
    CHECK(yyjson_obj_get(yyjson_obj_get(sd, "General"), "Startup") == nullptr);
    CHECK(yyjson_obj_get(yyjson_obj_get(sd, "General"), "DesktopShortcut") == nullptr);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(yyjson_obj_get(sd, "General"), "Theme"))) == "sync_theme");
    CHECK(yyjson_obj_get(yyjson_obj_get(sd, "Everything"), "Path") == nullptr);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(yyjson_obj_get(sd, "Everything"), "Hotkey"))) == "Ctrl+Alt+E");
    CHECK(yyjson_obj_get(yyjson_obj_get(sd, "EdgeAdvisor"), "b27_graphic_dir") == nullptr);
    CHECK(yyjson_get_real(yyjson_obj_get(yyjson_obj_get(sd, "EdgeAdvisor"), "angle_tol_deg")) == doctest::Approx(18.5));
    CHECK(yyjson_obj_get(yyjson_obj_get(sd, "Updater"), "LastCheckTime") == nullptr);
    CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(sd, "CustomSection"), "answer")) == 42);

    // Verify HUD normalized and legacy alpha keys deleted on disk
    yyjson_val* hud_disk = yyjson_obj_get(sd, "HUD");
    REQUIRE(yyjson_is_obj(hud_disk));
    CHECK(yyjson_get_int(yyjson_obj_get(hud_disk, "FontSize")) == 18);
    CHECK(yyjson_get_int(yyjson_obj_get(hud_disk, "InputTransparency")) == 60);
    CHECK(yyjson_get_int(yyjson_obj_get(hud_disk, "HoverTransparency")) == 60);
    CHECK(yyjson_obj_get(hud_disk, "InputAlpha") == nullptr);
    CHECK(yyjson_obj_get(hud_disk, "ListAlpha") == nullptr);

    // Local values completely untouched
    const auto local_snap = store.GetLocalConfigSnapshot();
    CHECK(local_snap.startup == 1);
    CHECK(local_snap.desktop_shortcut == 1);
    CHECK(local_snap.everything_path == R"(D:\local\Everything.exe)");
    CHECK(local_snap.b27_graphic_dir == R"(D:\local\b27)");

    // Inaccessible config_dir falls back silently to default_config_dir
    const std::string fallback_dir = tmp.SubPath("inaccessible_test");
    const std::string blocker_file = tmp.SubPath("not_a_dir");
    WriteRawBytes(blocker_file, "blocker");
    std::string escaped_bad;
    for (char c : (blocker_file + R"(\nested)")) {
        if (c == '\\') escaped_bad += "\\\\";
        else escaped_bad += c;
    }
    WriteRawBytes(fallback_dir + R"(\local.json)", std::string(R"({"schema_version":2,"config_dir":")") + escaped_bad + R"("})");
    uclc::config::ConfigStore fallback_store(fallback_dir);
    REQUIRE(fallback_store.Load(&err));
    CHECK(uclc::config::PathsEqual(fallback_store.ActiveConfigDir(), fallback_dir));
}

TEST_CASE("config_store: lossless v3 auto-migration, pre-migration backup, and idempotency") {
    TempDirGuard tmp("v3_migrate");
    const std::string cfg_dir = tmp.SubPath("legacy_v3");

    const std::string legacy_config_raw =
        "{\n"
        "  \"\xE9\x80\x9A\xE7\x94\xA8\": {\n"
        "    \"DEBUG\": \"yes\",\n"
        "    \"EmptySpaceMode\": \"ctrl_y\",\n"
        "    \"AntiStickyDelay\": 25,\n"
        "    \"EnterMode\": \"scheme_b\",\n"
        "    \"CustomFlag\": \"keep_me\"\n"
        "  },\n"
        "  \"UserConf\": {\n"
        "    \"\xE5\x91\xBD\xE4\xBB\xA4\xE9\x85\x8D\xE7\xBD\xAE\": \"my_cmds.json\",\n"
        "    \"\xE9\x85\x8D\xE7\xBD\xAE\xE7\x9B\xAE\xE5\xBD\x95\": \"\",\n"
        "    \"extra_uc\": 99\n"
        "  },\n"
        "  \"General\": { \"Startup\": 1, \"DesktopShortcut\": \"true\", \"Theme\": \"dark\" },\n"
        "  \"Everything\": { \"Enabled\": 1, \"Path\": \"D:\\\\Tools\\\\Everything.exe\", \"Hotkey\": \"Alt+Space\" },\n"
        "  \"EdgeAdvisor\": { \"angle_tol_deg\": 9.5, \"b27_graphic_dir\": \"  D:\\\\b27_dir  \" },\n"
        "  \"HUD\": { \"FontSize\": 24, \"InputTransparency\": 75, \"HoverTransparency\": 120, \"InputAlpha\": 100, \"ListAlpha\": 50 },\n"
        "  \"Updater\": { \"Enabled\": 1, \"Channel\": \"Preview\", \"LastCheckTime\": \"20251225120000\" },\n"
        "  \"UnknownPlugin\": { \"items\": [1, 2, 3] }\n"
        "}\n";

    const std::string legacy_state_raw =
        "{\n"
        "  \"AvailableUpdateVersion\": \"v3.9.0\",\n"
        "  \"LatestReleaseNotes\": \"Big update\",\n"
        "  \"LatestDownloadUrl\": \"https://example.invalid/uclc.zip\",\n"
        "  \"LatestIsPreview\": \"1\",\n"
        "  \"LastPromptVersion\": \"v3.8.0\",\n"
        "  \"LastPromptDate\": \"2026-12-28\"\n"
        "}\n";

    const std::string legacy_cmds_raw =
        R"({"CATPcfPartWkb":[{"command":"CATPcfPadHdr","aliases":["P"],"desc":"Pad"}]})";

    WriteRawBytes(cfg_dir + R"(\config.json)", legacy_config_raw);
    WriteRawBytes(cfg_dir + R"(\.state)", legacy_state_raw);
    WriteRawBytes(cfg_dir + R"(\my_cmds.json)", legacy_cmds_raw);

    uclc::config::ConfigStore store(cfg_dir);
    std::string err;
    REQUIRE(store.Load(&err));
    CHECK(store.MigratedFromV3());

    // 1. Pre-migration backup exists with exact raw originals
    const std::string backup_dir = cfg_dir + R"(\backups\v3-pre-migration)";
    CHECK(PathExists(backup_dir + R"(\config.json)"));
    CHECK(PathExists(backup_dir + R"(\.state)"));
    CHECK(PathExists(backup_dir + R"(\my_cmds.json)"));
    CHECK(ReadRawBytes(backup_dir + R"(\config.json)") == legacy_config_raw);
    CHECK(ReadRawBytes(backup_dir + R"(\.state)") == legacy_state_raw);
    CHECK(ReadRawBytes(backup_dir + R"(\my_cmds.json)") == legacy_cmds_raw);

    // 2. .state renamed to .state.migrated.bak; no .state exists
    CHECK_FALSE(PathExists(cfg_dir + R"(\.state)"));
    CHECK(PathExists(cfg_dir + R"(\.state.migrated.bak)"));

    // 3. local.json has all 5 local fields + all 7 updater_state keys (including LastCheckTime fallback!)
    const auto local_disk = uclc::config::LoadJsonFileStrict(cfg_dir + R"(\local.json)", &err);
    REQUIRE(local_disk != nullptr);
    yyjson_val* lr = yyjson_doc_get_root(local_disk.get());
    CHECK(yyjson_get_int(yyjson_obj_get(lr, "schema_version")) == 2);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(lr, "config_dir"))).empty());
    CHECK(yyjson_get_int(yyjson_obj_get(lr, "startup")) == 1);
    CHECK(yyjson_get_int(yyjson_obj_get(lr, "desktop_shortcut")) == 1);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(lr, "everything_path"))) == R"(D:\Tools\Everything.exe)");
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(lr, "b27_graphic_dir"))) == R"(D:\b27_dir)");

    CHECK(store.GetUpdaterStateValue("LastCheckTime") == "20251225120000");
    CHECK(store.GetUpdaterStateValue("AvailableUpdateVersion") == "v3.9.0");
    CHECK(store.GetUpdaterStateValue("LatestReleaseNotes") == "Big update");
    CHECK(store.GetUpdaterStateValue("LatestDownloadUrl") == "https://example.invalid/uclc.zip");
    CHECK(store.GetUpdaterStateValue("LatestIsPreview") == "1");
    CHECK(store.GetUpdaterStateValue("LastPromptVersion") == "v3.8.0");
    CHECK(store.GetUpdaterStateValue("LastPromptDate") == "2026-12-28");

    // 4. config.json is canonical v2 with all local fields & LastCheckTime stripped, unknown keys intact
    const auto sync_disk = uclc::config::LoadJsonFileStrict(cfg_dir + R"(\config.json)", &err);
    REQUIRE(sync_disk != nullptr);
    yyjson_val* sr = yyjson_doc_get_root(sync_disk.get());
    CHECK(yyjson_get_int(yyjson_obj_get(sr, "schema_version")) == 2);
    CHECK(yyjson_obj_get(sr, "\xE9\x80\x9A\xE7\x94\xA8") == nullptr);
    CHECK(yyjson_obj_get(sr, "UserConf") == nullptr);

    yyjson_val* gen = yyjson_obj_get(sr, "general");
    REQUIRE(yyjson_is_obj(gen));
    CHECK(yyjson_get_int(yyjson_obj_get(gen, "debug")) == 1);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(gen, "empty_space_mode"))) == "ctrl_y");
    CHECK(yyjson_get_int(yyjson_obj_get(gen, "anti_sticky_delay")) == 25);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(gen, "enter_mode"))) == "scheme_b");
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(gen, "CustomFlag"))) == "keep_me");
    CHECK(yyjson_obj_get(gen, "startup") == nullptr);
    CHECK(yyjson_obj_get(gen, "desktop_shortcut") == nullptr);

    yyjson_val* uc = yyjson_obj_get(sr, "user_conf");
    REQUIRE(yyjson_is_obj(uc));
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(uc, "commands_file"))) == "my_cmds.json");
    CHECK(yyjson_get_int(yyjson_obj_get(uc, "extra_uc")) == 99);
    CHECK(yyjson_obj_get(uc, "config_dir") == nullptr);

    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(yyjson_obj_get(sr, "General"), "Theme"))) == "dark");
    CHECK(yyjson_obj_get(yyjson_obj_get(sr, "General"), "Startup") == nullptr);
    CHECK(yyjson_obj_get(yyjson_obj_get(sr, "Everything"), "Path") == nullptr);
    CHECK(yyjson_obj_get(yyjson_obj_get(sr, "EdgeAdvisor"), "b27_graphic_dir") == nullptr);
    CHECK(yyjson_obj_get(yyjson_obj_get(sr, "Updater"), "LastCheckTime") == nullptr);
    CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(sr, "HUD"), "FontSize")) == 18);
    CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(sr, "HUD"), "HoverTransparency")) == 75);
    CHECK(yyjson_obj_get(yyjson_obj_get(sr, "HUD"), "InputAlpha") == nullptr);
    CHECK(yyjson_obj_get(yyjson_obj_get(sr, "HUD"), "ListAlpha") == nullptr);
    CHECK(yyjson_arr_size(yyjson_obj_get(yyjson_obj_get(sr, "UnknownPlugin"), "items")) == 3u);
    CHECK(uclc::config::PathsEqual(store.CommandsJsonPath(), cfg_dir + R"(\my_cmds.json)"));

    // 5. Second Load() does NOT re-migrate
    uclc::config::ConfigStore store2(cfg_dir);
    REQUIRE(store2.Load(&err));
    CHECK_FALSE(store2.MigratedFromV3());
    CHECK(store2.GetUpdaterStateValue("AvailableUpdateVersion") == "v3.9.0");
}

TEST_CASE("config_store: v3 migration preserves existing backup dir, non-empty local.json, and tolerates corrupt .state") {
    TempDirGuard tmp("v3_edges");

    SUBCASE("already-populated backup directory is never overwritten (uses timestamp suffix)") {
        const std::string cfg_dir = tmp.SubPath("bak_collision");
        const std::string existing_bak = cfg_dir + R"(\backups\v3-pre-migration\sentinel.txt)";
        WriteRawBytes(existing_bak, "do-not-overwrite");
        WriteRawBytes(cfg_dir + R"(\config.json)", "{\"General\":{\"Startup\":1}}");

        uclc::config::ConfigStore store(cfg_dir);
        std::string err;
        REQUIRE(store.Load(&err));
        CHECK(store.MigratedFromV3());
        CHECK(ReadRawBytes(existing_bak) == "do-not-overwrite");

        int ts_backup_dirs = 0;
        for (const auto& entry : fs::directory_iterator(Utf8Path(cfg_dir + R"(\backups)"))) {
            if (entry.is_directory()) {
                const std::string name = WideToUtf8Test(entry.path().filename().wstring());
                if (name.rfind("v3-pre-migration-", 0) == 0) {
                    ++ts_backup_dirs;
                    CHECK(fs::exists(entry.path() / L"config.json"));
                }
            }
        }
        CHECK(ts_backup_dirs == 1);
    }

    SUBCASE("does not clobber existing non-empty local.json values during migration") {
        const std::string cfg_dir = tmp.SubPath("no_clobber");
        WriteRawBytes(cfg_dir + R"(\local.json)", R"({
            "schema_version": 2,
            "startup": 1,
            "everything_path": "D:\\keep\\Everything.exe",
            "updater_state": { "LastCheckTime": "20261229999999" }
        })");
        WriteRawBytes(cfg_dir + R"(\config.json)", R"({
            "General": { "Startup": 0, "DesktopShortcut": 1 },
            "Everything": { "Path": "C:\\old\\Everything.exe" },
            "EdgeAdvisor": { "b27_graphic_dir": "C:\\legacy_b27" },
            "Updater": { "LastCheckTime": "20200101000000" }
        })");

        uclc::config::ConfigStore store(cfg_dir);
        std::string err;
        REQUIRE(store.Load(&err));
        CHECK(store.MigratedFromV3());
        const auto local = store.GetLocalConfigSnapshot();
        CHECK(local.startup == 1);
        CHECK(local.desktop_shortcut == 1);
        CHECK(local.everything_path == R"(D:\keep\Everything.exe)");
        CHECK(local.b27_graphic_dir == R"(C:\legacy_b27)");
        CHECK(store.GetUpdaterStateValue("LastCheckTime") == "20261229999999");
    }

    SUBCASE("corrupt .state and corrupt updater_state fall back tolerantly to empty state") {
        const std::string cfg_dir = tmp.SubPath("corrupt_state");
        WriteRawBytes(cfg_dir + R"(\.state)", "{ broken state json");
        WriteRawBytes(cfg_dir + R"(\local.json)", R"({"schema_version":2,"updater_state":"not-an-object"})");
        WriteRawBytes(cfg_dir + R"(\config.json)", R"({"schema_version":2})");

        uclc::config::ConfigStore store(cfg_dir);
        std::string err;
        REQUIRE(store.Load(&err));
        CHECK(store.MigratedFromV3());
        CHECK(store.GetUpdaterStateValue("LastCheckTime", "def") == "def");
        CHECK_FALSE(PathExists(cfg_dir + R"(\.state)"));
        CHECK(PathExists(cfg_dir + R"(\.state.migrated.bak)"));
    }

    SUBCASE("dual-dir v3 migration keeps default local fields and syncs custom dir cleanly") {
        const std::string def_dir = tmp.SubPath("dual_v3_def");
        const std::string custom_dir = tmp.SubPath("dual_v3_custom");
        fs::create_directories(Utf8Path(def_dir));
        fs::create_directories(Utf8Path(custom_dir));

        std::string esc_custom;
        for (char c : custom_dir) {
            if (c == '\\') esc_custom += "\\\\";
            else esc_custom += c;
        }
        WriteRawBytes(def_dir + R"(\config.json)", std::string(R"({
            "UserConf": { ")") + "\xE9\x85\x8D\xE7\xBD\xAE\xE7\x9B\xAE\xE5\xBD\x95" + R"(": ")" + esc_custom + R"(" },
            "General": { "Startup": 1 },
            "Everything": { "Path": "D:\\my_pc\\Everything.exe" },
            "EdgeAdvisor": { "b27_graphic_dir": "D:\\my_pc\\b27" }
        })");
        WriteRawBytes(custom_dir + R"(\config.json)", R"({
            "General": { "Startup": 0, "Theme": "cloud_theme" },
            "Everything": { "Enabled": 1, "Path": "Z:\\other_pc\\Everything.exe" },
            "EdgeAdvisor": { "angle_tol_deg": 14.0, "b27_graphic_dir": "Z:\\other_pc\\b27" }
        })");

        uclc::config::ConfigStore store(def_dir);
        std::string err;
        REQUIRE(store.Load(&err));
        CHECK(store.MigratedFromV3());
        CHECK(uclc::config::PathsEqual(store.ActiveConfigDir(), custom_dir));
        CHECK(store.GetLocalConfigSnapshot().everything_path == R"(D:\my_pc\Everything.exe)");
        CHECK(store.GetLocalConfigSnapshot().b27_graphic_dir == R"(D:\my_pc\b27)");
        CHECK(store.GetLocalConfigSnapshot().startup == 1);

        // Clear everything_path via patch, then reload: must NOT re-import from stale default config.json!
        auto dispatcher = MakeDispatcherWithStore(store);
        const auto res = dispatcher->Dispatch(
            R"({"jsonrpc":"2.0","method":"config.patch","params":{"local":{"everything_path":""}},"id":1})"
        );
        REQUIRE(res.response_json.has_value());
        CHECK(yyjson_obj_get(yyjson_doc_get_root(ParseJson(*res.response_json).get()), "error") == nullptr);

        uclc::config::ConfigStore reloaded(def_dir);
        REQUIRE(reloaded.Load(&err));
        CHECK_FALSE(reloaded.MigratedFromV3());
        CHECK(reloaded.GetLocalConfigSnapshot().everything_path.empty());
    }
}

TEST_CASE("config_store: updater_state RPC, commands.save stripping, and transactional rollback") {
    TempDirGuard tmp("rpc_and_rollback");
    const std::string cfg_dir = tmp.SubPath("store");

    uclc::config::ConfigStore store(cfg_dir);
    std::string err;
    REQUIRE(store.Load(&err));
    auto dispatcher = MakeDispatcherWithStore(store);

    // 1. config.set_updater_state + config.get_updater_state (NO .state written)
    {
        const auto set1 = dispatcher->Dispatch(R"({
            "jsonrpc":"2.0",
            "method":"config.set_updater_state",
            "params":{"key":"LastCheckTime","value":"20261229050000"},
            "id":10
        })");
        REQUIRE(set1.response_json.has_value());
        const auto doc = ParseJson(*set1.response_json);
        yyjson_val* us = yyjson_obj_get(yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result"), "updater_state");
        REQUIRE(yyjson_is_obj(us));
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(us, "LastCheckTime"))) == "20261229050000");
        CHECK_FALSE(PathExists(cfg_dir + R"(\.state)"));

        // Setting empty value deletes the key
        const auto del1 = dispatcher->Dispatch(R"({
            "jsonrpc":"2.0",
            "method":"config.set_updater_state",
            "params":{"key":"LastCheckTime","value":""},
            "id":11
        })");
        REQUIRE(del1.response_json.has_value());
        const auto del_doc = ParseJson(*del1.response_json);
        yyjson_val* us2 = yyjson_obj_get(yyjson_obj_get(yyjson_doc_get_root(del_doc.get()), "result"), "updater_state");
        CHECK(yyjson_obj_get(us2, "LastCheckTime") == nullptr);
        CHECK(store.GetUpdaterStateValue("LastCheckTime", "missing") == "missing");

        // Invalid params rejected with -32602
        const auto bad_key = dispatcher->Dispatch(R"({
            "jsonrpc":"2.0",
            "method":"config.set_updater_state",
            "params":{"key":"","value":"x"},
            "id":12
        })");
        const auto bad_doc = ParseJson(*bad_key.response_json);
        CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(yyjson_doc_get_root(bad_doc.get()), "error"), "code")) ==
              uclc::rpc::kInvalidParams);
    }

    // 2. commands.save strips empty aliases/hotkeys/args/desc on clone & writes atomically
    {
        const auto save_res = dispatcher->Dispatch(R"({
            "jsonrpc":"2.0",
            "method":"commands.save",
            "params":{
                "commands":{
                    "_comment":"keep comment",
                    "CATPcfPartWkb":[
                        {"command":"CmdClean","aliases":[],"hotkeys":[],"args":[],"desc":"   "},
                        {"command":"CmdKeep","aliases":["P"],"hotkeys":["!P"],"args":["arg1"],"desc":"Pad"}
                    ]
                }
            },
            "id":20
        })");
        REQUIRE(save_res.response_json.has_value());
        const auto doc = ParseJson(*save_res.response_json);
        REQUIRE(yyjson_obj_get(yyjson_doc_get_root(doc.get()), "error") == nullptr);

        const auto disk_cmds = uclc::config::LoadJsonFileStrict(store.CommandsJsonPath(), &err);
        REQUIRE(disk_cmds != nullptr);
        yyjson_val* root = yyjson_doc_get_root(disk_cmds.get());
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(root, "_comment"))) == "keep comment");
        yyjson_val* arr = yyjson_obj_get(root, "CATPcfPartWkb");
        REQUIRE(yyjson_is_arr(arr));
        REQUIRE(yyjson_arr_size(arr) == 2u);

        yyjson_val* c0 = yyjson_arr_get(arr, 0);
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(c0, "command"))) == "CmdClean");
        CHECK(yyjson_obj_get(c0, "aliases") == nullptr);
        CHECK(yyjson_obj_get(c0, "hotkeys") == nullptr);
        CHECK(yyjson_obj_get(c0, "args") == nullptr);
        CHECK(yyjson_obj_get(c0, "desc") == nullptr);

        yyjson_val* c1 = yyjson_arr_get(arr, 1);
        CHECK(yyjson_arr_size(yyjson_obj_get(c1, "aliases")) == 1u);
        CHECK(yyjson_arr_size(yyjson_obj_get(c1, "hotkeys")) == 1u);
        CHECK(yyjson_arr_size(yyjson_obj_get(c1, "args")) == 1u);
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(c1, "desc"))) == "Pad");
    }

    // 3. Transactional rollback on write failures (locked config.json, local.json, commands.json)
    {
        // 3a. Lock config.json -> config.patch fails and rolls back memory
        {
            ExclusiveFileLock lock(store.ConfigJsonPath());
            REQUIRE(lock.Locked());
            const auto res = dispatcher->Dispatch(R"({
                "jsonrpc":"2.0",
                "method":"config.patch",
                "params":{"sync":{"general":{"debug":1}},"local":{"startup":1}},
                "id":30
            })");
            const auto doc = ParseJson(*res.response_json);
            CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(yyjson_doc_get_root(doc.get()), "error"), "code")) ==
                  uclc::rpc::kInternalError);
        }
        // In-memory state must still reflect pre-patch values
        CHECK(store.GetLocalConfigSnapshot().startup == 0);
        {
            const auto get_doc = ParseJson(*dispatcher->Dispatch(R"({"jsonrpc":"2.0","method":"config.get","id":31})").response_json);
            yyjson_val* eff = yyjson_obj_get(yyjson_obj_get(yyjson_doc_get_root(get_doc.get()), "result"), "effective");
            CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(eff, "general"), "debug")) == 0);
        }

        // 3b. Lock local.json -> dual sync+local patch fails AND rolls back config.json on disk & memory
        {
            ExclusiveFileLock lock(store.LocalJsonPath());
            REQUIRE(lock.Locked());
            const auto res = dispatcher->Dispatch(R"({
                "jsonrpc":"2.0",
                "method":"config.patch",
                "params":{"sync":{"general":{"debug":1}},"local":{"startup":1}},
                "id":32
            })");
            const auto doc = ParseJson(*res.response_json);
            CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(yyjson_doc_get_root(doc.get()), "error"), "code")) ==
                  uclc::rpc::kInternalError);
        }
        CHECK(store.GetLocalConfigSnapshot().startup == 0);
        const auto disk_cfg_after_rb = uclc::config::LoadJsonFileStrict(store.ConfigJsonPath(), &err);
        REQUIRE(disk_cfg_after_rb != nullptr);
        CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(yyjson_doc_get_root(disk_cfg_after_rb.get()), "general"), "debug")) == 0);

        // 3c. Lock local.json -> set_updater_state fails and rolls back memory
        {
            ExclusiveFileLock lock(store.LocalJsonPath());
            REQUIRE(lock.Locked());
            const auto res = dispatcher->Dispatch(R"({
                "jsonrpc":"2.0",
                "method":"config.set_updater_state",
                "params":{"key":"AvailableUpdateVersion","value":"v9.9.9"},
                "id":33
            })");
            const auto doc = ParseJson(*res.response_json);
            CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(yyjson_doc_get_root(doc.get()), "error"), "code")) ==
                  uclc::rpc::kInternalError);
        }
        CHECK(store.GetUpdaterStateValue("AvailableUpdateVersion", "") == "");

        // 3d. Lock commands.json -> commands.save fails and preserves previous in-memory commands
        {
            ExclusiveFileLock lock(store.CommandsJsonPath());
            REQUIRE(lock.Locked());
            const auto res = dispatcher->Dispatch(R"({
                "jsonrpc":"2.0",
                "method":"commands.save",
                "params":{"commands":{"CATPcfPartWkb":[]}},
                "id":34
            })");
            const auto doc = ParseJson(*res.response_json);
            CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(yyjson_doc_get_root(doc.get()), "error"), "code")) ==
                  uclc::rpc::kInternalError);
        }
        {
            const auto get_cmds = ParseJson(*dispatcher->Dispatch(R"({"jsonrpc":"2.0","method":"commands.get","id":35})").response_json);
            yyjson_val* cmds = yyjson_obj_get(yyjson_obj_get(yyjson_doc_get_root(get_cmds.get()), "result"), "commands");
            CHECK(yyjson_arr_size(yyjson_obj_get(cmds, "CATPcfPartWkb")) == 2u);
        }
    }
}

TEST_CASE("config_store: rollback restores pre-existing 0-byte config.json when local.json write fails") {
    TempDirGuard tmp("rollback_zero_byte_cfg");
    const std::string def_dir = tmp.SubPath("default");
    const std::string target_dir = tmp.SubPath("custom_target");
    fs::create_directories(Utf8Path(def_dir));
    fs::create_directories(Utf8Path(target_dir));

    std::string escaped_target;
    for (char c : target_dir) {
        if (c == '\\') escaped_target += "\\\\";
        else escaped_target += c;
    }
    WriteRawBytes(
        def_dir + R"(\local.json)",
        std::string(R"({"schema_version":2,"config_dir":")") + escaped_target + R"("})"
    );
    WriteRawBytes(target_dir + R"(\config.json)", R"({"schema_version":2,"general":{"debug":1}})");

    uclc::config::ConfigStore store(def_dir);
    std::string err;
    REQUIRE(store.Load(&err));
    CHECK(uclc::config::PathsEqual(store.ActiveConfigDir(), target_dir));

    // Truncate the custom target's config.json to 0 bytes before the patch.
    WriteRawBytes(store.ConfigJsonPath(), "");

    {
        ExclusiveFileLock lock(store.LocalJsonPath());
        REQUIRE(lock.Locked());
        auto dispatcher = MakeDispatcherWithStore(store);
        const auto res = dispatcher->Dispatch(R"({
            "jsonrpc":"2.0",
            "method":"config.patch",
            "params":{"sync":{"general":{"debug":0}},"local":{"startup":1}},
            "id":40
        })");
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(yyjson_doc_get_root(doc.get()), "error"), "code")) ==
              uclc::rpc::kInternalError);
    }

    CHECK(store.GetLocalConfigSnapshot().startup == 0);
    CHECK(PathExists(store.ConfigJsonPath()));
    CHECK(ReadRawBytes(store.ConfigJsonPath()).empty());
}

TEST_CASE("config_store: end-to-end JSON-RPC over real PipeServer with concurrent clients") {
    TempDirGuard tmp("pipe_e2e");
    const std::string cfg_dir = tmp.SubPath("pipe_store");

    uclc::config::ConfigStore store(cfg_dir);
    std::string err;
    REQUIRE(store.Load(&err));
    auto dispatcher = MakeDispatcherWithStore(store);

    const std::string pipe_name = MakeUniquePipeName("e2e");
    uclc::ipc::PipeServer server(
        pipe_name,
        [&dispatcher](std::string_view req) { return dispatcher->Dispatch(req); }
    );
    REQUIRE(server.Start(&err));

    std::string resp;
    REQUIRE(uclc::ipc::SendFramedRequest(
        pipe_name,
        R"({"jsonrpc":"2.0","method":"config.patch","params":{"sync":{"general":{"debug":1}},"local":{"startup":1,"everything_path":"C:\\Ev.exe"}},"id":1})",
        resp,
        5000u,
        &err
    ));
    {
        const auto doc = ParseJson(resp);
        REQUIRE(doc != nullptr);
        yyjson_val* eff = yyjson_obj_get(yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result"), "effective");
        CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(eff, "general"), "debug")) == 1);
        CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(eff, "general"), "startup")) == 1);
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(yyjson_obj_get(eff, "Everything"), "Path"))) == R"(C:\Ev.exe)");
    }

    // Concurrent readers + updater_state writers over real pipe
    std::atomic<int> failures{0};
    std::vector<std::thread> workers;
    for (int t = 0; t < 4; ++t) {
        workers.emplace_back([&, t]() {
            for (int i = 0; i < 8; ++i) {
                std::string r;
                std::string rerr;
                const std::string req = (t % 2 == 0)
                    ? R"({"jsonrpc":"2.0","method":"config.get","id":)" + std::to_string(t * 100 + i) + "}"
                    : R"({"jsonrpc":"2.0","method":"config.set_updater_state","params":{"key":"LastPromptDate","value":"2026-12-29"},"id":)" +
                          std::to_string(t * 100 + i) + "}";
                if (!uclc::ipc::SendFramedRequest(pipe_name, req, r, 5000u, &rerr)) {
                    failures.fetch_add(1, std::memory_order_relaxed);
                    continue;
                }
                const auto d = ParseJson(r);
                if (!d || yyjson_obj_get(yyjson_doc_get_root(d.get()), "error") != nullptr) {
                    failures.fetch_add(1, std::memory_order_relaxed);
                }
            }
        });
    }
    for (auto& w : workers) {
        w.join();
    }
    CHECK(failures.load(std::memory_order_relaxed) == 0);

    REQUIRE(uclc::ipc::SendFramedRequest(
        pipe_name,
        R"({"jsonrpc":"2.0","method":"config.get_updater_state","id":999})",
        resp,
        5000u,
        &err
    ));
    {
        const auto doc = ParseJson(resp);
        REQUIRE(doc != nullptr);
        yyjson_val* us = yyjson_obj_get(yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result"), "updater_state");
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(us, "LastPromptDate"))) == "2026-12-29");
    }

    server.Stop();
}

TEST_CASE("config_store: corrupt commands.json aborts v3 migration cleanly without partial writes") {
    TempDirGuard tmp("corrupt_cmds_abort");
    const std::string cfg_dir = tmp.SubPath("v3_corrupt_cmd");
    const std::string raw_cfg = R"({"General":{"Startup":1}})";
    const std::string raw_state = R"({"LastCheckTime":"20261229"})";
    const std::string raw_bad_cmds = "{ broken commands json";

    WriteRawBytes(cfg_dir + R"(\config.json)", raw_cfg);
    WriteRawBytes(cfg_dir + R"(\.state)", raw_state);
    WriteRawBytes(cfg_dir + R"(\commands.json)", raw_bad_cmds);

    uclc::config::ConfigStore store(cfg_dir);
    std::string err;
    CHECK_FALSE(store.Load(&err));
    CHECK_FALSE(store.IsLoaded());
    // Original files untouched; no partial local.json or .state rename
    CHECK(ReadRawBytes(cfg_dir + R"(\config.json)") == raw_cfg);
    CHECK(ReadRawBytes(cfg_dir + R"(\.state)") == raw_state);
    CHECK(ReadRawBytes(cfg_dir + R"(\commands.json)") == raw_bad_cmds);
    CHECK_FALSE(PathExists(cfg_dir + R"(\local.json)"));
    CHECK_FALSE(PathExists(cfg_dir + R"(\.state.migrated.bak)"));
}

TEST_CASE("config_store: config.patch switches config_dir and sanitizes unsafe commands_file") {
    TempDirGuard tmp("patch_switch_dir");
    const std::string def_dir = tmp.SubPath("default");
    const std::string target_dir = tmp.SubPath("cloud_target");
    fs::create_directories(Utf8Path(target_dir));
    WriteRawBytes(target_dir + R"(\config.json)", R"({"schema_version":2,"general":{"debug":1},"user_conf":{"commands_file":"cloud_cmds.json"}})");
    WriteRawBytes(target_dir + R"(\cloud_cmds.json)", R"({"CATPcfPartWkb":[{"command":"CloudPad","aliases":["CP"]}]})");

    uclc::config::ConfigStore store(def_dir);
    std::string err;
    REQUIRE(store.Load(&err));
    auto dispatcher = MakeDispatcherWithStore(store);

    // 1. Unsafe commands_file path traversal rejected -> sanitized to commands.json
    {
        const auto res = dispatcher->Dispatch(R"({
            "jsonrpc":"2.0",
            "method":"config.patch",
            "params":{"sync":{"user_conf":{"commands_file":"..\\escape.json"}}},
            "id":1
        })");
        const auto doc = ParseJson(*res.response_json);
        yyjson_val* eff = yyjson_obj_get(yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result"), "effective");
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(yyjson_obj_get(eff, "user_conf"), "commands_file"))) ==
              "commands.json");
    }

    // 2. Switch local.config_dir to existing cloud_target -> adopts cloud config & cloud_cmds.json without overwriting
    std::string esc_target;
    for (char c : target_dir) {
        if (c == '\\') esc_target += "\\\\";
        else esc_target += c;
    }
    {
        const auto res = dispatcher->Dispatch(
            std::string(R"({"jsonrpc":"2.0","method":"config.patch","params":{"local":{"config_dir":")") +
            esc_target + R"(","startup":1}},"id":2})"
        );
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(yyjson_obj_get(yyjson_doc_get_root(doc.get()), "error") == nullptr);
        CHECK(uclc::config::PathsEqual(store.ActiveConfigDir(), target_dir));
        CHECK(uclc::config::PathsEqual(store.CommandsJsonPath(), target_dir + R"(\cloud_cmds.json)"));

        yyjson_val* eff = yyjson_obj_get(yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result"), "effective");
        CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(eff, "general"), "debug")) == 1);
        CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(eff, "general"), "startup")) == 1);
    }

    {
        const auto cmds_res = dispatcher->Dispatch(R"({"jsonrpc":"2.0","method":"commands.get","id":3})");
        const auto doc = ParseJson(*cmds_res.response_json);
        yyjson_val* cmds = yyjson_obj_get(yyjson_obj_get(yyjson_doc_get_root(doc.get()), "result"), "commands");
        yyjson_val* arr = yyjson_obj_get(cmds, "CATPcfPartWkb");
        REQUIRE(yyjson_is_arr(arr));
        REQUIRE(yyjson_arr_size(arr) == 1u);
        CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(yyjson_arr_get(arr, 0), "command"))) == "CloudPad");
    }
}

TEST_CASE("config_store: fresh config seeds all Phase 6B sections with schema defaults") {
    TempDirGuard tmp("defaults_6b");
    const std::string cfg_dir = tmp.SubPath("store");

    uclc::config::ConfigStore store(cfg_dir);
    std::string err;
    REQUIRE(store.Load(&err));
    CHECK_FALSE(store.MigratedFromV3());

    const auto doc = uclc::config::LoadJsonFileStrict(store.ConfigJsonPath(), &err);
    REQUIRE(doc != nullptr);
    yyjson_val* root = yyjson_doc_get_root(doc.get());
    CHECK(yyjson_get_int(yyjson_obj_get(root, "schema_version")) == 2);

    yyjson_val* auto_ime = yyjson_obj_get(root, "AutoIME");
    REQUIRE(yyjson_is_obj(auto_ime));
    CHECK(yyjson_get_int(yyjson_obj_get(auto_ime, "Enabled")) == 1);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(auto_ime, "AUTOCAD"))) == "ACAD.exe");
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(auto_ime, "CATIA"))) == "CNEXT.exe");

    yyjson_val* catia_engine = yyjson_obj_get(root, "CATIAEngine");
    REQUIRE(yyjson_is_obj(catia_engine));
    CHECK(yyjson_obj_size(catia_engine) == 5u);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(catia_engine, "Mode"))) == "legacy");
    CHECK(yyjson_get_int(yyjson_obj_get(catia_engine, "UseCOM")) == 0);
    CHECK(yyjson_get_int(yyjson_obj_get(catia_engine, "UseCOMWorkbench")) == 1);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(catia_engine, "BifrostModule"))).empty());
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(catia_engine, "BifrostSymbol"))).empty());

    yyjson_val* mbutton = yyjson_obj_get(root, "CatiaMButton");
    REQUIRE(yyjson_is_obj(mbutton));
    CHECK(yyjson_get_int(yyjson_obj_get(mbutton, "Enabled")) == 0);

    yyjson_val* calculator = yyjson_obj_get(root, "Calculator");
    REQUIRE(yyjson_is_obj(calculator));
    CHECK(yyjson_obj_size(calculator) == 2u);
    CHECK(yyjson_get_int(yyjson_obj_get(calculator, "Enabled")) == 0);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(calculator, "Hotkey"))).empty());

    yyjson_val* volume = yyjson_obj_get(root, "Volume");
    REQUIRE(yyjson_is_obj(volume));
    CHECK(yyjson_get_int(yyjson_obj_get(volume, "Enabled")) == 0);

    yyjson_val* win_wheel = yyjson_obj_get(root, "WinWheel");
    REQUIRE(yyjson_is_obj(win_wheel));
    CHECK(yyjson_get_int(yyjson_obj_get(win_wheel, "Enabled")) == 1);

    yyjson_val* updater = yyjson_obj_get(root, "Updater");
    REQUIRE(yyjson_is_obj(updater));
    CHECK(yyjson_get_int(yyjson_obj_get(updater, "Enabled")) == 1);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(updater, "Channel"))) == "Release");
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(updater, "SkippedVersion"))).empty());

    yyjson_val* actions = yyjson_obj_get(root, "Actions");
    REQUIRE(yyjson_is_obj(actions));
    yyjson_val* states = yyjson_obj_get(actions, "States");
    REQUIRE(yyjson_is_obj(states));
    CHECK(yyjson_obj_size(states) == 0u);
    yyjson_val* disabled = yyjson_obj_get(actions, "Disabled");
    REQUIRE(yyjson_is_arr(disabled));
    CHECK(yyjson_arr_size(disabled) == 0u);

    yyjson_val* window_rules = yyjson_obj_get(root, "WindowRules");
    REQUIRE(yyjson_is_arr(window_rules));
    CHECK(yyjson_arr_size(window_rules) == 0u);

    // Reload keeps the same defaults without re-migrating.
    uclc::config::ConfigStore store2(cfg_dir);
    REQUIRE(store2.Load(&err));
    CHECK_FALSE(store2.MigratedFromV3());
    const auto doc2 = uclc::config::LoadJsonFileStrict(store2.ConfigJsonPath(), &err);
    REQUIRE(doc2 != nullptr);
    yyjson_val* root2 = yyjson_doc_get_root(doc2.get());
    CHECK(yyjson_obj_size(yyjson_obj_get(root2, "CATIAEngine")) == 5u);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(yyjson_obj_get(root2, "Updater"), "SkippedVersion"))).empty());
}

TEST_CASE("config_store: Phase 6B section values round-trip through config.patch and reload") {
    TempDirGuard tmp("roundtrip_6b");
    const std::string cfg_dir = tmp.SubPath("store");

    uclc::config::ConfigStore store(cfg_dir);
    std::string err;
    REQUIRE(store.Load(&err));
    auto dispatcher = MakeDispatcherWithStore(store);

    const auto patch_res = dispatcher->Dispatch(R"({
        "jsonrpc":"2.0",
        "method":"config.patch",
        "params":{
            "sync":{
                "AutoIME":{"Enabled":0,"CUSTOM":"custom.exe"},
                "CATIAEngine":{"Mode":"com","UseCOM":1,"UseCOMWorkbench":0,"BifrostModule":"bifrost.dll","BifrostSymbol":"Run"},
                "CatiaMButton":{"Enabled":1},
                "Calculator":{"Enabled":1,"Hotkey":"Ctrl+Alt+C"},
                "Volume":{"Enabled":1},
                "WinWheel":{"Enabled":0},
                "Updater":{"SkippedVersion":"v3.3.0"},
                "Actions":{"States":{"CmdA":1,"CmdB":0},"Disabled":["CmdB"]},
                "WindowRules":[{"id":"r1","label":"Rule 1","exe":"app.exe","class_raw":"Cls","title_raw":"Title"}]
            }
        },
        "id":100
    })");
    REQUIRE(patch_res.response_json.has_value());
    const auto patch_doc = ParseJson(*patch_res.response_json);
    REQUIRE(yyjson_obj_get(yyjson_doc_get_root(patch_doc.get()), "error") == nullptr);

    uclc::config::ConfigStore reloaded(cfg_dir);
    REQUIRE(reloaded.Load(&err));
    const auto disk = uclc::config::LoadJsonFileStrict(reloaded.ConfigJsonPath(), &err);
    REQUIRE(disk != nullptr);
    yyjson_val* root = yyjson_doc_get_root(disk.get());

    yyjson_val* auto_ime = yyjson_obj_get(root, "AutoIME");
    REQUIRE(yyjson_is_obj(auto_ime));
    CHECK(yyjson_get_int(yyjson_obj_get(auto_ime, "Enabled")) == 0);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(auto_ime, "CUSTOM"))) == "custom.exe");
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(auto_ime, "AUTOCAD"))) == "ACAD.exe");

    yyjson_val* catia_engine = yyjson_obj_get(root, "CATIAEngine");
    REQUIRE(yyjson_is_obj(catia_engine));
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(catia_engine, "Mode"))) == "com");
    CHECK(yyjson_get_int(yyjson_obj_get(catia_engine, "UseCOM")) == 1);
    CHECK(yyjson_get_int(yyjson_obj_get(catia_engine, "UseCOMWorkbench")) == 0);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(catia_engine, "BifrostModule"))) == "bifrost.dll");
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(catia_engine, "BifrostSymbol"))) == "Run");

    CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(root, "CatiaMButton"), "Enabled")) == 1);
    yyjson_val* calculator = yyjson_obj_get(root, "Calculator");
    CHECK(yyjson_get_int(yyjson_obj_get(calculator, "Enabled")) == 1);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(calculator, "Hotkey"))) == "Ctrl+Alt+C");
    CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(root, "Volume"), "Enabled")) == 1);
    CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(root, "WinWheel"), "Enabled")) == 0);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(yyjson_obj_get(root, "Updater"), "SkippedVersion"))) == "v3.3.0");

    yyjson_val* actions = yyjson_obj_get(root, "Actions");
    REQUIRE(yyjson_is_obj(actions));
    yyjson_val* states = yyjson_obj_get(actions, "States");
    CHECK(yyjson_get_int(yyjson_obj_get(states, "CmdA")) == 1);
    CHECK(yyjson_get_int(yyjson_obj_get(states, "CmdB")) == 0);
    yyjson_val* disabled = yyjson_obj_get(actions, "Disabled");
    REQUIRE(yyjson_is_arr(disabled));
    REQUIRE(yyjson_arr_size(disabled) == 1u);
    CHECK(std::string_view(yyjson_get_str(yyjson_arr_get(disabled, 0))) == "CmdB");

    yyjson_val* rules = yyjson_obj_get(root, "WindowRules");
    REQUIRE(yyjson_is_arr(rules));
    REQUIRE(yyjson_arr_size(rules) == 1u);
    yyjson_val* rule = yyjson_arr_get(rules, 0);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(rule, "id"))) == "r1");
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(rule, "label"))) == "Rule 1");
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(rule, "exe"))) == "app.exe");
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(rule, "class_raw"))) == "Cls");
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(rule, "title_raw"))) == "Title");
}

TEST_CASE("config_store: v3 migration maps stray Debug and preserves Phase 6B sections without resurrecting rules") {
    TempDirGuard tmp("v3_6b");
    const std::string cfg_dir = tmp.SubPath("legacy");

    const std::string legacy_config_raw =
        "{\n"
        "  \"\xE9\x80\x9A\xE7\x94\xA8\": {\n"
        "    \"Debug\": 1,\n"
        "    \"EmptySpaceMode\": \"ctrl_y\",\n"
        "    \"AntiStickyDelay\": 20,\n"
        "    \"EnterMode\": \"scheme_b\"\n"
        "  },\n"
        "  \"CATIAEngine\": {\n"
        "    \"Mode\": \"com\",\n"
        "    \"UseCOM\": 1,\n"
        "    \"UseCOMWorkbench\": 0,\n"
        "    \"BifrostModule\": \"mod.dll\",\n"
        "    \"BifrostSymbol\": \"Sym\",\n"
        "    \"ExtraKey\": 42\n"
        "  },\n"
        "  \"Actions\": { \"States\": { \"CmdA\": 1, \"CmdB\": 0 }, \"Disabled\": [\"CmdB\"] },\n"
        "  \"WindowRules\": [ { \"id\": \"r1\", \"label\": \"Rule\", \"exe\": \"x.exe\", \"class_raw\": \"C\", \"title_raw\": \"T\" } ],\n"
        "  \"AutoIME\": { \"Enabled\": 0, \"AUTOCAD\": \"MYACAD.EXE\" }\n"
        "}\n";
    WriteRawBytes(cfg_dir + R"(\config.json)", legacy_config_raw);

    uclc::config::ConfigStore store(cfg_dir);
    std::string err;
    REQUIRE(store.Load(&err));
    CHECK(store.MigratedFromV3());

    const auto disk = uclc::config::LoadJsonFileStrict(cfg_dir + R"(\config.json)", &err);
    REQUIRE(disk != nullptr);
    yyjson_val* root = yyjson_doc_get_root(disk.get());

    CHECK(yyjson_obj_get(root, "\xE9\x80\x9A\xE7\x94\xA8") == nullptr);
    yyjson_val* general = yyjson_obj_get(root, "general");
    REQUIRE(yyjson_is_obj(general));
    CHECK(yyjson_get_int(yyjson_obj_get(general, "debug")) == 1);
    CHECK(yyjson_obj_get(general, "Debug") == nullptr);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(general, "empty_space_mode"))) == "ctrl_y");
    CHECK(yyjson_get_int(yyjson_obj_get(general, "anti_sticky_delay")) == 20);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(general, "enter_mode"))) == "scheme_b");

    yyjson_val* catia_engine = yyjson_obj_get(root, "CATIAEngine");
    REQUIRE(yyjson_is_obj(catia_engine));
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(catia_engine, "Mode"))) == "com");
    CHECK(yyjson_get_int(yyjson_obj_get(catia_engine, "UseCOM")) == 1);
    CHECK(yyjson_get_int(yyjson_obj_get(catia_engine, "UseCOMWorkbench")) == 0);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(catia_engine, "BifrostModule"))) == "mod.dll");
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(catia_engine, "BifrostSymbol"))) == "Sym");
    CHECK(yyjson_get_int(yyjson_obj_get(catia_engine, "ExtraKey")) == 42);

    yyjson_val* actions = yyjson_obj_get(root, "Actions");
    REQUIRE(yyjson_is_obj(actions));
    CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(actions, "States"), "CmdA")) == 1);
    CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(actions, "States"), "CmdB")) == 0);
    yyjson_val* disabled = yyjson_obj_get(actions, "Disabled");
    REQUIRE(yyjson_is_arr(disabled));
    REQUIRE(yyjson_arr_size(disabled) == 1u);
    CHECK(std::string_view(yyjson_get_str(yyjson_arr_get(disabled, 0))) == "CmdB");

    yyjson_val* rules = yyjson_obj_get(root, "WindowRules");
    REQUIRE(yyjson_is_arr(rules));
    REQUIRE(yyjson_arr_size(rules) == 1u);
    yyjson_val* rule = yyjson_arr_get(rules, 0);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(rule, "id"))) == "r1");
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(rule, "label"))) == "Rule");
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(rule, "exe"))) == "x.exe");

    yyjson_val* auto_ime = yyjson_obj_get(root, "AutoIME");
    REQUIRE(yyjson_is_obj(auto_ime));
    CHECK(yyjson_get_int(yyjson_obj_get(auto_ime, "Enabled")) == 0);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(auto_ime, "AUTOCAD"))) == "MYACAD.EXE");
    CHECK(yyjson_obj_get(auto_ime, "CATIA") == nullptr);
}

TEST_CASE("config_store: config.patch canonicalizes legacy 通用 and UserConf aliases") {
    TempDirGuard tmp("patch_legacy_alias");
    const std::string cfg_dir = tmp.SubPath("store");

    uclc::config::ConfigStore store(cfg_dir);
    std::string err;
    REQUIRE(store.Load(&err));
    auto dispatcher = MakeDispatcherWithStore(store);

    const std::string req = std::string(R"({"jsonrpc":"2.0","method":"config.patch","params":{"sync":{)") +
        "\"\xE9\x80\x9A\xE7\x94\xA8\":{\"Debug\":1,\"EmptySpaceMode\":\"ctrl_y\",\"AntiStickyDelay\":15,\"EnterMode\":\"scheme_c\"}," +
        "\"UserConf\":{\"\xE5\x91\xBD\xE4\xBB\xA4\xE9\x85\x8D\xE7\xBD\xAE\":\"my_cmds.json\"}" +
        R"(}},"id":1})";
    const auto patch_res = dispatcher->Dispatch(req);
    REQUIRE(patch_res.response_json.has_value());
    const auto patch_doc = ParseJson(*patch_res.response_json);
    REQUIRE(yyjson_obj_get(yyjson_doc_get_root(patch_doc.get()), "error") == nullptr);

    uclc::config::ConfigStore reloaded(cfg_dir);
    REQUIRE(reloaded.Load(&err));
    const auto disk = uclc::config::LoadJsonFileStrict(reloaded.ConfigJsonPath(), &err);
    REQUIRE(disk != nullptr);
    yyjson_val* root = yyjson_doc_get_root(disk.get());

    CHECK(yyjson_obj_get(root, "\xE9\x80\x9A\xE7\x94\xA8") == nullptr);
    CHECK(yyjson_obj_get(root, "UserConf") == nullptr);
    yyjson_val* general = yyjson_obj_get(root, "general");
    REQUIRE(yyjson_is_obj(general));
    CHECK(yyjson_get_int(yyjson_obj_get(general, "debug")) == 1);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(general, "empty_space_mode"))) == "ctrl_y");
    CHECK(yyjson_get_int(yyjson_obj_get(general, "anti_sticky_delay")) == 15);
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(general, "enter_mode"))) == "scheme_c");
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(yyjson_obj_get(root, "user_conf"), "commands_file"))) ==
          "my_cmds.json");
}

TEST_CASE("config_store: config.patch replace AutoIME deletes rules permanently across reload") {
    TempDirGuard tmp("replace_autoime");
    const std::string cfg_dir = tmp.SubPath("store");

    uclc::config::ConfigStore store(cfg_dir);
    std::string err;
    REQUIRE(store.Load(&err));
    auto dispatcher = MakeDispatcherWithStore(store);

    const auto patch_res = dispatcher->Dispatch(R"({
        "jsonrpc":"2.0",
        "method":"config.patch",
        "params":{"sync":{"AutoIME":{"Enabled":1}},"replace":["AutoIME"]},
        "id":1
    })");
    REQUIRE(patch_res.response_json.has_value());
    const auto patch_doc = ParseJson(*patch_res.response_json);
    REQUIRE(yyjson_obj_get(yyjson_doc_get_root(patch_doc.get()), "error") == nullptr);
    yyjson_val* result = yyjson_obj_get(yyjson_doc_get_root(patch_doc.get()), "result");
    yyjson_val* sync_obj = yyjson_obj_get(result, "sync");
    yyjson_val* auto_ime = yyjson_obj_get(sync_obj, "AutoIME");
    REQUIRE(yyjson_is_obj(auto_ime));
    CHECK(yyjson_get_int(yyjson_obj_get(auto_ime, "Enabled")) == 1);
    CHECK(yyjson_obj_get(auto_ime, "AUTOCAD") == nullptr);
    CHECK(yyjson_obj_get(auto_ime, "CATIA") == nullptr);

    uclc::config::ConfigStore reloaded(cfg_dir);
    REQUIRE(reloaded.Load(&err));
    CHECK_FALSE(reloaded.MigratedFromV3());
    const auto disk = uclc::config::LoadJsonFileStrict(reloaded.ConfigJsonPath(), &err);
    REQUIRE(disk != nullptr);
    yyjson_val* root = yyjson_doc_get_root(disk.get());
    yyjson_val* disk_auto = yyjson_obj_get(root, "AutoIME");
    REQUIRE(yyjson_is_obj(disk_auto));
    CHECK(yyjson_get_int(yyjson_obj_get(disk_auto, "Enabled")) == 1);
    CHECK(yyjson_obj_get(disk_auto, "AUTOCAD") == nullptr);
    CHECK(yyjson_obj_get(disk_auto, "CATIA") == nullptr);
    // Unrelated sections remain intact.
    CHECK(std::string_view(yyjson_get_str(yyjson_obj_get(yyjson_obj_get(root, "CATIAEngine"), "Mode"))) == "legacy");
}

TEST_CASE("config_store: config.patch replace Actions deletes omitted States keys and persists") {
    TempDirGuard tmp("replace_actions");
    const std::string cfg_dir = tmp.SubPath("store");

    uclc::config::ConfigStore store(cfg_dir);
    std::string err;
    REQUIRE(store.Load(&err));
    auto dispatcher = MakeDispatcherWithStore(store);

    // Seed two action states.
    {
        const auto res = dispatcher->Dispatch(R"({
            "jsonrpc":"2.0",
            "method":"config.patch",
            "params":{"sync":{"Actions":{"States":{"CmdA":1,"CmdB":1},"Disabled":["CmdB"]}}},
            "id":1
        })");
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(yyjson_obj_get(yyjson_doc_get_root(doc.get()), "error") == nullptr);
    }

    // Replace Actions wholesale; CmdB is omitted and must be deleted.
    {
        const auto res = dispatcher->Dispatch(R"({
            "jsonrpc":"2.0",
            "method":"config.patch",
            "params":{"sync":{"Actions":{"States":{"CmdA":1}}},"replace":["Actions"]},
            "id":2
        })");
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(yyjson_obj_get(yyjson_doc_get_root(doc.get()), "error") == nullptr);
    }

    uclc::config::ConfigStore reloaded(cfg_dir);
    REQUIRE(reloaded.Load(&err));
    const auto disk = uclc::config::LoadJsonFileStrict(reloaded.ConfigJsonPath(), &err);
    REQUIRE(disk != nullptr);
    yyjson_val* root = yyjson_doc_get_root(disk.get());
    yyjson_val* actions = yyjson_obj_get(root, "Actions");
    REQUIRE(yyjson_is_obj(actions));
    yyjson_val* states = yyjson_obj_get(actions, "States");
    REQUIRE(yyjson_is_obj(states));
    CHECK(yyjson_get_int(yyjson_obj_get(states, "CmdA")) == 1);
    CHECK(yyjson_obj_get(states, "CmdB") == nullptr);
    CHECK(yyjson_obj_size(states) == 1u);
    yyjson_val* disabled = yyjson_obj_get(actions, "Disabled");
    REQUIRE(yyjson_is_arr(disabled));
    CHECK(yyjson_arr_size(disabled) == 0u);
}

TEST_CASE("config_store: config.patch rejects invalid replace params and leaves disk untouched") {
    TempDirGuard tmp("replace_invalid");
    const std::string cfg_dir = tmp.SubPath("store");

    uclc::config::ConfigStore store(cfg_dir);
    std::string err;
    REQUIRE(store.Load(&err));
    auto dispatcher = MakeDispatcherWithStore(store);

    const std::string before = ReadRawBytes(store.ConfigJsonPath());
    const std::vector<std::string> bad_requests = {
        R"({"jsonrpc":"2.0","method":"config.patch","params":{"sync":{"general":{"debug":1}},"replace":"AutoIME"},"id":1})",
        R"({"jsonrpc":"2.0","method":"config.patch","params":{"sync":{"general":{"debug":1}},"replace":{"AutoIME":true}},"id":2})",
        R"({"jsonrpc":"2.0","method":"config.patch","params":{"sync":{"general":{"debug":1}},"replace":["AutoIME",""]},"id":3})",
        R"({"jsonrpc":"2.0","method":"config.patch","params":{"sync":{"general":{"debug":1}},"replace":["AutoIME",5]},"id":4})",
        R"({"jsonrpc":"2.0","method":"config.patch","params":{"sync":{"general":{"debug":1}},"replace":["   "]},"id":5})"
    };
    for (const auto& req : bad_requests) {
        const auto res = dispatcher->Dispatch(req);
        REQUIRE(res.response_json.has_value());
        const auto doc = ParseJson(*res.response_json);
        REQUIRE(doc != nullptr);
        yyjson_val* root = yyjson_doc_get_root(doc.get());
        yyjson_val* error = yyjson_obj_get(root, "error");
        REQUIRE(yyjson_is_obj(error));
        CHECK(yyjson_get_int(yyjson_obj_get(error, "code")) == uclc::rpc::kInvalidParams);
        CHECK(yyjson_obj_get(root, "result") == nullptr);
        CHECK(ReadRawBytes(store.ConfigJsonPath()) == before);
    }

    // In-memory state is also untouched.
    const auto get_res = dispatcher->Dispatch(R"({"jsonrpc":"2.0","method":"config.get","id":6})");
    REQUIRE(get_res.response_json.has_value());
    const auto get_doc = ParseJson(*get_res.response_json);
    yyjson_val* eff = yyjson_obj_get(yyjson_obj_get(yyjson_doc_get_root(get_doc.get()), "result"), "effective");
    CHECK(yyjson_get_int(yyjson_obj_get(yyjson_obj_get(eff, "general"), "debug")) == 0);
}

