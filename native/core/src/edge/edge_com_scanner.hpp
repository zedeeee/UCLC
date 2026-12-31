#pragma once

#include "edge/edge_types.hpp"

#include <cstdint>
#include <functional>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace uclc::catia {
class CatiaPlatform;
}

namespace uclc::edge {

// ============================================================================
// Pure testable helpers (header kept free of <windows.h> / <oleauto.h>)
// ============================================================================

bool IsPartDesignWorkbench(std::string_view wb_id) noexcept;

bool IsDialogCandidateWindow(
    std::uint64_t hwnd,
    std::uint64_t root_hwnd,
    std::uint64_t owner_hwnd,
    std::string_view cls,
    std::string_view title
) noexcept;

bool IsFilletOrChamferDialogActive(std::uint64_t hwnd);

bool PointsLookValid(const std::vector<double>& arr) noexcept;

FaceGeom ParseFaceGeomFromArrays(
    std::string_view geom_name,
    int geom_type_num,
    const std::vector<double>& plane_arr,
    const std::vector<double>& axis_arr,
    const std::vector<double>& points_on_axis,
    const std::vector<double>& center_arr,
    std::optional<double> cone_half_angle_deg
);

// Extracts numeric values from a Win32 SAFEARRAY* (opaque pointer so this header
// stays free of Win32/OLE headers). Supports 1D VT_R8/VT_R4/integer/VT_VARIANT
// arrays with arbitrary lLbound and guarantees SafeArrayUnaccessData on all paths.
bool ExtractSafeArrayDoubles(const void* safearray_ptr, std::vector<double>& out);

class ScopedRestoreGuard {
public:
    explicit ScopedRestoreGuard(std::function<void()> fn) noexcept
        : fn_(std::move(fn)), active_(static_cast<bool>(fn_)) {}

    ~ScopedRestoreGuard() noexcept {
        if (active_ && fn_) {
            try {
                fn_();
            } catch (...) {
            }
        }
    }

    ScopedRestoreGuard(const ScopedRestoreGuard&) = delete;
    ScopedRestoreGuard& operator=(const ScopedRestoreGuard&) = delete;

    ScopedRestoreGuard(ScopedRestoreGuard&& other) noexcept
        : fn_(std::move(other.fn_)), active_(other.active_) {
        other.active_ = false;
    }
    ScopedRestoreGuard& operator=(ScopedRestoreGuard&&) = delete;

    void Dismiss() noexcept { active_ = false; }
    bool Active() const noexcept { return active_; }

private:
    std::function<void()> fn_;
    bool active_ = false;
};

// ============================================================================
// Mockable COM port & Win32 STA Bifrost implementation
// ============================================================================

struct ScanOptions {
    std::string scan_mode;
    int max_edges = 2500;
    double max_ms = 3500.0;
    std::vector<std::string> scoped_edge_queries;
    std::function<std::vector<int>(const std::vector<EdgeRecord>&, int, int, int)> bfs_selector;
};

struct FaceFetchOptions {
    int max_faces = 5000;
    double max_ms = 3500.0;
    std::vector<std::string> scoped_face_queries;
};

struct PortScanOutput {
    ScanResult scan;
    std::string used_query;
    std::string part_signature;
    std::string doc_name;
};

struct PortFaceOutput {
    bool ok = false;
    FaceGeomMap resolved;
    std::string used_query;
    std::string error;
};

class ICatiaEdgeComPort {
public:
    virtual ~ICatiaEdgeComPort() = default;

    virtual SelectionSnapshot ReadSelectionSnapshot(
        std::uint64_t hwnd,
        bool allow_dialog_mode,
        const SelectionSnapshot* prev_snap
    ) = 0;

    virtual PortScanOutput ScanBodyEdges(
        std::uint64_t hwnd,
        const EdgeRecord& seed_info,
        const ScanOptions& opts
    ) = 0;

    virtual PortFaceOutput EnsureFaceGeoms(
        std::uint64_t hwnd,
        const std::vector<EdgeRecord>& target_edges,
        const std::vector<std::string>& missing_face_keys,
        const FaceFetchOptions& opts
    ) = 0;

    virtual ApplySelectionResult ApplySelection(
        std::uint64_t hwnd,
        std::string_view body_key,
        const std::vector<std::string>& target_display_names,
        bool append,
        const std::vector<std::string>& scoped_edge_queries
    ) = 0;

    virtual bool TriggerPartCommand(
        std::uint64_t hwnd,
        std::string_view cmd_kind
    ) = 0;

    virtual std::string ProbePartSignature(
        std::uint64_t hwnd,
        std::string_view body_key
    ) {
        (void)hwnd;
        (void)body_key;
        return {};
    }
};

class Win32CatiaEdgeComPort final : public ICatiaEdgeComPort {
public:
    explicit Win32CatiaEdgeComPort(catia::CatiaPlatform& platform) noexcept;
    ~Win32CatiaEdgeComPort() override = default;

    Win32CatiaEdgeComPort(const Win32CatiaEdgeComPort&) = delete;
    Win32CatiaEdgeComPort& operator=(const Win32CatiaEdgeComPort&) = delete;

    SelectionSnapshot ReadSelectionSnapshot(
        std::uint64_t hwnd,
        bool allow_dialog_mode,
        const SelectionSnapshot* prev_snap
    ) override;

    PortScanOutput ScanBodyEdges(
        std::uint64_t hwnd,
        const EdgeRecord& seed_info,
        const ScanOptions& opts
    ) override;

    PortFaceOutput EnsureFaceGeoms(
        std::uint64_t hwnd,
        const std::vector<EdgeRecord>& target_edges,
        const std::vector<std::string>& missing_face_keys,
        const FaceFetchOptions& opts
    ) override;

    ApplySelectionResult ApplySelection(
        std::uint64_t hwnd,
        std::string_view body_key,
        const std::vector<std::string>& target_display_names,
        bool append,
        const std::vector<std::string>& scoped_edge_queries
    ) override;

    bool TriggerPartCommand(
        std::uint64_t hwnd,
        std::string_view cmd_kind
    ) override;

    std::string ProbePartSignature(
        std::uint64_t hwnd,
        std::string_view body_key
    ) override;

private:
    catia::CatiaPlatform& platform_;
};

} // namespace uclc::edge
