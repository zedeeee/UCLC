#pragma once

#include <map>
#include <mutex>
#include <string>
#include <string_view>
#include <vector>

#include "json_rpc.hpp"
#include "yyjson.h"

namespace uclc::config {

inline constexpr int kSchemaVersion = 2;

struct HudConfig {
    int enabled = 1;
    int font_size = 12;
    int input_transparency = 127;
    int list_transparency = 242;
    int hover_transparency = 0;
    int text_hint = 5;
    std::string dock_mode = "cursor";
    int bottom_input_transparency = 90;
    int bottom_list_transparency = 200;
    int bottom_hover_transparency = 10;
};

struct EdgeAdvisorConfig {
    std::string scope = "body";
    double angle_tol_deg = 5.0;
    double len_tol_mm = 0.1;
    double sharp_angle_tol_deg = 5.0;
    double strict_dir_tol_deg = 0.1;
    double strict_len_tol_mm = 0.01;
    bool keep_unknown_sharp = true;
    bool allow_dialog_mode = false;
    int debounce_ms = 200;
    int poll_ms = 200;
    int max_edges = 2500;
    int max_ms = 3500;
    std::string b27_graphic_dir;
};

struct LocalConfig {
    std::string config_dir;       // Normalized custom sync dir, or "" when using default
    int startup = 0;              // 0 | 1
    int desktop_shortcut = 0;     // 0 | 1
    std::string everything_path;  // Machine-local Everything executable path
    std::string b27_graphic_dir;  // Machine-local B27 graphic directory (trimmed)
    std::map<std::string, std::string> updater_state;
};

// Path & environment helpers
std::string GetDefaultAppDataConfigDir();
std::string NormalizeDirPath(std::string_view dir_path);
bool PathsEqual(std::string_view p1, std::string_view p2);
std::string SanitizeCommandsFilename(std::string_view raw);

// Atomic file I/O & strict JSON loading
bool AtomicWriteUtf8NoBom(const std::string& path, std::string_view content, std::string* err = nullptr);
rpc::YyjsonDocPtr LoadJsonFileStrict(const std::string& path, std::string* err = nullptr);

// Normalization helpers (parity with legacy AppSettings)
int ToBoolInt(const yyjson_val* val, int fallback = 0);
int ToBoolIntMut(const yyjson_mut_val* val, int fallback = 0);
HudConfig NormalizeHudConfig(const yyjson_val* raw);
HudConfig NormalizeHudConfigMut(const yyjson_mut_val* raw);
EdgeAdvisorConfig NormalizeEdgeAdvisorConfig(const yyjson_val* raw);
EdgeAdvisorConfig NormalizeEdgeAdvisorConfigMut(const yyjson_mut_val* raw);
void StripEmptyCommandKeys(yyjson_mut_val* commands_root);

class ConfigStore {
public:
    explicit ConfigStore(std::string default_config_dir);

    ConfigStore(const ConfigStore&) = delete;
    ConfigStore& operator=(const ConfigStore&) = delete;

    // Loads three-file layout (local.json, config.json, commands.json), performing
    // lossless v3 auto-migration + pre-migration backup when legacy state is detected.
    bool Load(std::string* err = nullptr);

    // Builds the config.get result object inside out_doc.
    yyjson_mut_val* BuildConfigGetResult(yyjson_mut_doc* out_doc) const;

    // Patches sync and/or local layers with normalization, anti-backflow enforcement,
    // optional wholesale top-level sync section replacement ('replace_sections'),
    // atomic disk writes, and transactional rollback on failure.
    bool PatchConfig(
        const yyjson_val* sync_patch,
        const yyjson_val* local_patch,
        yyjson_mut_doc* out_doc,
        yyjson_mut_val** out_result,
        int* out_rpc_error_code = nullptr,
        std::string* err = nullptr,
        const std::vector<std::string>& replace_sections = {}
    );

    // Updater state (replaces legacy .state; persisted under local.json["updater_state"]).
    std::string GetUpdaterStateValue(std::string_view key, std::string_view default_val = "") const;
    yyjson_mut_val* BuildUpdaterStateResult(yyjson_mut_doc* out_doc) const;
    bool SetUpdaterState(
        std::string_view key,
        std::string_view value,
        yyjson_mut_doc* out_doc,
        yyjson_mut_val** out_result,
        std::string* err = nullptr
    );

    // Commands management
    yyjson_mut_val* BuildCommandsGetResult(yyjson_mut_doc* out_doc) const;
    bool SaveCommands(
        const yyjson_val* commands_obj,
        yyjson_mut_doc* out_doc,
        yyjson_mut_val** out_result,
        std::string* err = nullptr
    );

    // Thread-safe accessors
    std::string DefaultConfigDir() const;
    std::string ActiveConfigDir() const;
    std::string LocalJsonPath() const;
    std::string ConfigJsonPath() const;
    std::string CommandsJsonPath() const;
    bool MigratedFromV3() const;
    bool IsLoaded() const;
    LocalConfig GetLocalConfigSnapshot() const;

private:
    yyjson_mut_val* BuildConfigGetResultLocked(yyjson_mut_doc* out_doc) const;
    yyjson_mut_val* BuildEffectiveLocked(yyjson_mut_doc* out_doc) const;
    yyjson_mut_val* BuildLocalObjectLocked(yyjson_mut_doc* out_doc, bool include_schema_version) const;
    yyjson_mut_val* BuildUpdaterStateObjectLocked(yyjson_mut_doc* out_doc) const;

    std::string default_config_dir_;
    std::string active_config_dir_;
    std::string local_json_path_;
    std::string config_json_path_;
    std::string commands_json_path_;
    bool migrated_from_v3_ = false;
    bool loaded_ = false;

    rpc::YyjsonMutDocPtr sync_doc_;
    rpc::YyjsonMutDocPtr commands_doc_;
    LocalConfig local_;

    mutable std::mutex mutex_;
};

// Registers config.* and commands.* JSON-RPC 2.0 methods on dispatcher.
void RegisterConfigRpcMethods(rpc::JsonRpcDispatcher& dispatcher, ConfigStore& store);

} // namespace uclc::config
