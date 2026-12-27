<p align="center">
  <img src="pic/brand/UCLC.jpg" alt="UCLC banner" width="100%" />
</p>

<h1 align="center">UCLC · Use CATIA Like AutoCAD</h1>

<p align="center">
  <em>Bring AutoCAD-style command input to CATIA V5 — type, press Space, done.</em>
</p>

<p align="center">
  <a href="https://github.com/zedeeee/UCLC/releases"><img src="https://img.shields.io/github/v/release/zedeeee/UCLC?style=flat-square&logo=github&label=version&color=2f81f7" alt="Latest release" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/zedeeee/UCLC?style=flat-square&color=3fb950" alt="License" /></a>
  <img src="https://img.shields.io/badge/platform-Windows%2011-0078D6?style=flat-square&logo=windows&logoColor=white" alt="Platform" />
  <img src="https://img.shields.io/badge/AutoHotkey-v2.0-334455?style=flat-square&logo=autohotkey&logoColor=white" alt="AutoHotkey v2" />
  <img src="https://img.shields.io/badge/CATIA-V5-005386?style=flat-square" alt="CATIA V5" />
</p>

<p align="center">
  <a href="https://github.com/zedeeee/UCLC/stargazers"><img src="https://img.shields.io/github/stars/zedeeee/UCLC?style=flat-square&logo=github&color=e3b341" alt="GitHub stars" /></a>
  <a href="https://github.com/zedeeee/UCLC/forks"><img src="https://img.shields.io/github/forks/zedeeee/UCLC?style=flat-square&logo=github&color=2f81f7" alt="GitHub forks" /></a>
  <a href="https://github.com/zedeeee/UCLC/issues"><img src="https://img.shields.io/github/issues/zedeeee/UCLC?style=flat-square&color=db6d28" alt="Open issues" /></a>
  <img src="https://img.shields.io/github/last-commit/zedeeee/UCLC?style=flat-square&logo=git&color=2f81f7" alt="Last commit" />
</p>

<p align="center">
  <strong>English</strong> · <a href="docs/README.zh-CN.md">简体中文</a>
</p>

---

## 📖 User Manual

Full **Simplified Chinese User Manual** (install, configuration, every feature, FAQ and diagnostics):

### 👉 [https://zedeeee.github.io/UCLC/](https://zedeeee.github.io/UCLC/)

Quick topic links:

| Topic | Link |
| --- | --- |
| Install & Requirements | [Install](https://zedeeee.github.io/UCLC/getting-started/install) |
| First Run & Window Setup | [Window Setup](https://zedeeee.github.io/UCLC/getting-started/first-run-window-setup) |
| Connection Modes | [Connection Modes](https://zedeeee.github.io/UCLC/features/connection-modes) |
| Bifrost Multi-Instance Setup | [Bifrost Setup](https://zedeeee.github.io/UCLC/features/bifrost-setup) |
| Blind-typing HUD | [HUD](https://zedeeee.github.io/UCLC/features/hud) |
| Edge Advisor | [Edge Advisor](https://zedeeee.github.io/UCLC/features/edge-advisor) |
| FAQ & Troubleshooting | [FAQ](https://zedeeee.github.io/UCLC/troubleshooting/faq) · [Diagnostics](https://zedeeee.github.io/UCLC/troubleshooting/diagnostics) |

---

## Table of Contents

- [User Manual](#-user-manual)
- [Introduction](#introduction)
- [Core Features](#core-features)
  - [Graphical Settings Center](#-graphical-settings-center)
  - [Middle-Click Shortcuts in CATIA](#-middle-click-shortcuts-in-catia)
  - [Smart Feature-Vector Matching Engine](#-smart-feature-vector-matching-engine)
  - [Three-Mode CATIA Communication Engine](#-three-mode-catia-communication-engine)
  - [Blind-typing Command HUD](#-blind-typing-command-hud)
  - [CATIA Edge Advisor](#-catia-edge-advisor)
  - [Built-in Actions](#-built-in-actions)
  - [Utilities & Stability](#-utilities--stability)
- [Quick Start](#quick-start)
- [Compatibility](#compatibility)
- [Project Structure](#project-structure)
- [Feedback & Contributing](#feedback--contributing)
- [Acknowledgements](#acknowledgements)
- [License](#license)
- [Third-Party Dependencies & Licensing](#third-party-dependencies--licensing)

---

## Introduction

**UCLC (Use CATIA Like AutoCAD)** is a productivity tool for CATIA V5 written in [AutoHotkey v2](https://www.autohotkey.com/). It replaces CATIA's native command workflow with an AutoCAD-like **command alias + `Space` to execute** interaction, making sketching and modeling significantly faster.

Since **v3.0.0**, UCLC has evolved with a brand-new **graphical Settings Center**, **middle-click shortcuts inside CATIA**, and a **built-in online updater** — making configuration and daily use far more intuitive. Configuration lives in `%AppData%\UCLC\` by default (`config.json` including `WindowRules`, `commands.json`, and `.state`).

---

## Core Features

### 🎨 Graphical Settings Center

No more hand-editing configuration files. Open **Settings** from the tray menu only (right-click the tray icon → `Settings...`); there is **no global hotkey** to open Settings:

![Graphical Settings Center](pic/manual/features/07-commands-tab-overview.png)

1. **Visual alias & hotkey management**: add, edit, and delete command aliases and shortcuts in a GUI, with automatic mapping across different workbenches (up to 3 aliases and 2 global hotkeys per command).
2. **Workbench preset library import & diff**:
   - Built-in **92 preset workbench command dictionaries** for one-click import.
   - *Note*: the Workshop Exposition `.txt` import button in the UI is currently **planned / not available in this version**; only the built-in preset dictionaries are active.
3. **Workbench internal-ID auto-adaptation**: switches to CATIA's internal workbench IDs, eliminating command-binding mismatches across localized CATIA versions (Chinese, English, etc.).
4. **AutoIME rule configuration**: flexible input-method switching rules for CATIA and other applications, avoiding Chinese IME lag and garbled input.
5. **Everything search integration**: one-click file search with a GUI picker for the Everything executable path.
6. **General & system helpers**: launch at startup, create desktop shortcuts, and configure global hotkeys (volume control, calculator pop-up, etc.).
7. **Draft saving, auto-save & backup**: the **Commands** tab uses an explicit draft transaction (`Save All Command Changes` / `Revert All`), while **Integration / General / Advanced** auto-save immediately or with a 350 ms debounce (manual tab save buttons removed). **`Import backup config` / `Export backup config`** in General are now enabled and preserve 5 local-only settings.
8. **Planned / disabled controls**: `Enable detailed Debug log` (Advanced, now read-only reflecting the current `DEBUG` state) and `+` / `Import from TXT` / `Delete selected` / `Ignore selected` (Import Command ID dialog) are not yet available in this version. See the [Settings Map](https://zedeeee.github.io/UCLC/reference/settings-map).

---

### 🖱️ Middle-Click Shortcuts in CATIA

A redesigned middle-click response mechanism tailored for sketching and modeling:

![CATIA middle-click shortcuts](pic/manual/features/13-mbutton-dialog.png)

- **Instant confirm & preview**: when CATIA opens a command dialog (Chamfer/Fillet, Pad, Shaft, etc.), press **Alt + Middle Click** to confirm and **Shift + Middle Click** to preview — no more chasing dialog buttons with the mouse.
- **Toggle on demand**: enable or disable middle-click shortcuts at any time in the Settings Center.
- *Note*: there is currently **no `Apply` middle-click hotkey**, and no long-press / double-click / gesture / drag / middle-click menu.

---

### 🧠 Smart Feature-Vector Matching Engine

Introduced in **v3.1.0**, the underlying window-recognition layer was rebuilt for CATIA V5's ever-changing dialogs:

- **Dynamic window recognition**: a new fuzzy text-matching algorithm removes brittle hard-coded dependencies. Even non-standard, oddly named dialogs are recognized instantly, keeping hotkey interception reliable.
- **Self-learning feature library**: a manual "window capture" tool lets you teach UCLC any unfamiliar popup with a couple of clicks. Teach it once and it remembers. First-run window marking is required (Settings → Advanced); clicking **Confirm Add** persists immediately to `config.json` (`WindowRules`) and syncs with your custom sync directory.

---

### 🔌 Three-Mode CATIA Communication Engine

In **Settings → Integration → CATIA Communication Interface**, switch between three communication channels at runtime, balancing performance, multi-instance isolation, and compatibility:

1. **AHK / Power-Input window channel**: compatibility mode that drives commands through Power-Input and the Space key — zero extra dependencies.
2. **COM interface (standard single instance)**: connects directly to the system ROT COM interface and binds to the first registered CATIA instance. Additional instances transparently fall back to Power-Input; when the registered instance closes, the binding is cleaned up and a new instance is detected automatically.
3. **Bifrost (multi-instance)**: powered by the [Bifrost](https://github.com/zedeeee/Bifrost) STA bridge engine, bypassing the ROT single-instance limit. Multiple CATIA instances are isolated by PID and called natively — no window flashing, no GUI dependency — and the active workbench can be detected automatically via COM (no need to keep the workbench toolbar docked). Requires 64-bit AutoHotkey v2, `Bifrost64.dll`, and a configured module/symbol; supports ASCII Command IDs only, and unlocks the Blind-typing HUD and Edge Advisor.

---

### ⌨️ Blind-typing Command HUD

![Blind-typing Command HUD](pic/manual/features/09-hud-cursor-vs-bottom.png)

- Available when **Bifrost** mode is active and the HUD switch is on (enabled by default); otherwise UCLC automatically falls back to Power-Input + `Space` + ToolTip.
- Type letters directly to filter commands, `Space` / `Enter` to execute, `Backspace` to delete, `Esc` / right-click / click outside to close, `Tab` / `↑` / `↓` to move selection (direction flips in bottom-dock mode), mouse wheel to page (8 rows per screen), left-click to execute.
- Two positions: follow cursor (default, width 480) or bottom dock (width 640), with font size, anti-aliasing, and opacity tuning with live preview.
- ASCII Command IDs only. See the [HUD manual](https://zedeeee.github.io/UCLC/features/hud).

---

### 📐 CATIA Edge Advisor

![CATIA Edge Advisor](pic/manual/features/11-edge-advisor-menu.png)

- Built-in Action **`builtin.catia_edge_advisor`** (off by default; enable it in Settings → Integration → `7. Extensions / Actions`).
- Triggers with four conditions: `Bifrost` mode + **Part Design** workbench + **solid edge** + viewport **left-click** (not drag/long-press).
- Offers a capsule bar for Fillet / Chamfer / Similar Edges, with secondary menus for Loop chains, Ring opposite edges, same-radius / coaxial / same-length edges, tolerance inputs, and `Shift + Click` to append to the selection.
- Scans the current Body only. See the [Edge Advisor manual](https://zedeeee.github.io/UCLC/features/edge-advisor).

---

### 🧩 Built-in Actions

- **Assembly graphical tree auto-sort (`AGR`)**: reorders the assembly tree by name in ascending order.
- **Assembly quick manipulation**: `F` / `FX` / `FY` / `FZ` / `FXY` / `FYZ` / `FZX` / `R` / `RX` / `RY` / `RZ`.
- **Export workshop exposition**: export workshop commands from CATIA.
- Managed via command aliases / Actions. See the [Productivity Extras manual](https://zedeeee.github.io/UCLC/features/productivity-extras).

---

### 🛠️ Utilities & Stability

- **Built-in WindowSpy**: quick access from the tray Tools menu to inspect window properties and control information.
- **Virtual desktops**: `Win + Wheel` (left or right Win) switches virtual desktops with boundary protection, always on with no UI switch.
- **Multi-window cycling**: `Shift + Tab` cycles through multiple CATIA main windows and shows the target window title.
- **Reload on the fly**: `Ctrl + Shift + R` reloads UCLC globally.
- **Trace dump**: `Ctrl + Alt + F12` exports the latest 500 events to `scratch\stuck_trace.log` (or `%AppData%\UCLC\scratch\stuck_trace.log`, 2 MB rotation).
- **Improved CATIA stability**: upgraded low-level event handling and state capture for faster, more reliable responses during common shortcut operations.

---

## Quick Start

### 1. Requirements

- **OS**: Windows 11 (x64)
- **Runtime**:
  - **Portable compiled package (`-exe.zip`)**: standalone — no AutoHotkey installation required.
  - **Script package (`-ahk.zip`) / Running from source**: [AutoHotkey v2](https://www.autohotkey.com/download/) (64-bit required for Bifrost).

### 2. CATIA Configuration (Power-Input)

- `Tools` → `Options` → `General` → `General` → **User Interface Style**: set to **P2**
- `Tools` → `Options` → `General` → `Search` → **Default prefix for Power-Input**: select **None**

### 3. Configuration

- **Graphical settings (recommended)**: launch UCLC, then right-click the tray icon and choose `Settings...` (tray menu only — no hotkey).
- **Default config directory**: `%AppData%\UCLC\` — holds `config.json` (including `WindowRules`), `commands.json` (auto-generated on first launch), and `.state` (always stored locally). A custom sync directory moves sync-layer settings (including `WindowRules`) and commands, while 5 local-only settings (sync directory, startup, desktop shortcut, Everything path, Edge Advisor local CATIA graphic directory) and `.state` remain in `%AppData%\UCLC\`.
- **First run**: mark the drawing window and dialogs under Settings → Advanced → `Mark windows manually...`; clicking **Confirm Add** saves immediately. Old `vector_nodes.json` files are automatically migrated to `config.json` (`WindowRules`) and renamed to `vector_nodes.json.bak`. Full steps: [Window Setup](https://zedeeee.github.io/UCLC/getting-started/first-run-window-setup).
- **Legacy migration**: legacy v2 `config.ini` / `.ini` auto-migration has been removed; only JSON configuration and the Settings Center are supported. If you still need to migrate old `.ini` files, use a v3.2.x release as a bridge first. Details: [Migration & Config](https://zedeeee.github.io/UCLC/getting-started/migration-and-config).

### 4. Download & Dependency Setup

- **End users (pre-assembled packages from [GitHub Releases](https://github.com/zedeeee/UCLC/releases))**:
  - **Portable compiled package (`UCLC-<version>-win-x64-exe.zip`, recommended)**: includes `UCLC.exe`, `Bifrost64.dll`, preset command libraries, icons, and license notices — extract and run `UCLC.exe` directly with no AutoHotkey v2 installation required.
    - *Security & verification*: `UCLC.exe` is unsigned and may trigger Windows SmartScreen on first launch (click **More info** → **Run anyway**). Both release archives ship with `SHA256SUMS.txt` and GitHub SLSA Build Provenance Attestation (`gh attestation verify <zip> --repo zedeeee/UCLC`).
  - **Script package (`UCLC-<version>-win-x64-ahk.zip`)**: includes `UCLC.ahk` source, `Bifrost64.dll`, preset command libraries, icons, and license notices; requires [AutoHotkey v2](https://www.autohotkey.com/download/) and suits users who want to inspect or customize scripts.
- **Running from source**: this repository does **not** track the `Bifrost64.dll` binary.
  - `legacy` (Power-Input) and `com_standard` modes work out of the box with no extra binary dependencies.
  - To enable the `Bifrost` multi-instance mode after cloning, run the dependency script in PowerShell from the repository root to download and dual SHA-256 verify `Lib/Bifrost/Bifrost64.dll`:

```powershell
.\scripts\fetch-deps.ps1
```

- Full installation guide: [Install & Requirements](https://zedeeee.github.io/UCLC/getting-started/install).

---

## Compatibility

- **Tested environment**: CATIA V5-6R2017 (Windows 11)
- **Compatibility**: broadly compatible with CATIA V5

---

## Project Structure

```text
UCLC.ahk                # Main entry point (AutoHotkey v2)
Lib/                    # Core modules (core logic, UI, CATIA connector, updater, ...)
Actions/                # Built-in Actions (e.g. CATIA Edge Advisor)
icon/                   # Application & tray icons
data/                   # Built-in command libraries & workbench mappings
scripts/                # Build / maintenance helper scripts
tests/                  # Offline unit tests & manual probes
docs/                   # User manual (VitePress) & Chinese README
pic/                    # Screenshots used in documentation
deps.lock.json          # Pinned third-party dependency versions & SHA-256 checksums
THIRD_PARTY_NOTICES.md  # Third-party dependency notices & license attribution
```

---

## Feedback & Contributing

Found a bug or have an idea? Open an [issue](https://github.com/zedeeee/UCLC/issues) — bug reports with your CATIA version and steps to reproduce are especially helpful. See the [Diagnostics & Reporting checklist](https://zedeeee.github.io/UCLC/troubleshooting/diagnostics) before posting (strip personal paths from logs). Pull requests are welcome.

---

## Acknowledgements

- [mudssky](https://github.com/mudssky/myAHKScripts) — AutoIME reference
- 【&杰√ — structure-tree auto-sorting logic
- [Bifrost](https://github.com/zedeeee/Bifrost) by zedeeee — multi-instance STA COM cross-apartment bridge (Apache-2.0)

---

## License

Licensed under the [MIT License](LICENSE).

---

## Third-Party Dependencies & Licensing

UCLC's own source code is licensed under the [MIT License](LICENSE). Pre-assembled Release packages also bundle the unmodified `Bifrost64.dll` binary (and `Lib/Bifrost/Bifrost.ahk` binding) from **[Bifrost](https://github.com/zedeeee/Bifrost) by zedeeee**, licensed under the **Apache License, Version 2.0 (`Apache-2.0`)**.

See [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) for full attribution and checksum details, as well as `licenses/bifrost/` inside the Release package (or [`Lib/Bifrost/LICENSE`](Lib/Bifrost/LICENSE) and [`Lib/Bifrost/NOTICE`](Lib/Bifrost/NOTICE) in this repository).
