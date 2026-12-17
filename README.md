<p align="center">
  <img src="pic/UCLC.jpg" alt="UCLC banner" width="100%" />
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
  <a href="https://github.com/zedeeee/UCLC/issues"><img src="https://img.shields.io/github/issues/zedeeee/UCLC?style=flat-square&logo=github&color=db6d28" alt="Open issues" /></a>
  <img src="https://img.shields.io/github/last-commit/zedeeee/UCLC?style=flat-square&logo=git&color=2f81f7" alt="Last commit" />
</p>

<p align="center">
  <strong>English</strong> · <a href="docs/README.zh-CN.md">简体中文</a>
</p>

---

## Table of Contents

- [Introduction](#introduction)
- [Core Features](#core-features)
  - [Graphical Settings Center](#-graphical-settings-center)
  - [Middle-Click Shortcuts in CATIA](#-middle-click-shortcuts-in-catia)
  - [Smart Feature-Vector Matching Engine](#-smart-feature-vector-matching-engine)
  - [Three-Mode CATIA Communication Engine](#-three-mode-catia-communication-engine)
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

Since **v3.0.0**, UCLC has evolved with a brand-new **graphical Settings Center**, **middle-click shortcuts inside CATIA**, and a **built-in online updater** — making configuration and daily use far more intuitive.

---

## Core Features

### 🎨 Graphical Settings Center

No more hand-editing configuration files. Open **Settings** from the tray menu (or via hotkey) to launch the new graphical interface:

![Graphical Settings Center](pic/settings_gui.jpg)

1. **Visual alias & hotkey management**: add, edit, and delete command aliases and shortcuts in a GUI, with automatic mapping across different workbenches.
2. **Workbench preset library import & diff**:
   - Built-in preset command libraries for quick import.
   - Supports CATIA Workshop Exposition `.txt` exports, automatically diffs additions, updates, and removals, and applies changes in one click.
3. **Workbench internal-ID auto-adaptation**: switches to CATIA's internal workbench IDs, eliminating command-binding mismatches across localized CATIA versions (Chinese, English, etc.).
4. **AutoIME rule configuration**: flexible input-method switching rules for CATIA and other applications, avoiding Chinese IME lag and garbled input.
5. **Everything search integration**: one-click file search with a GUI picker for the Everything executable path.
6. **General & system helpers**: launch at startup, create desktop shortcuts, and configure global hotkeys (volume control, calculator pop-up, etc.).

---

### 🖱️ Middle-Click Shortcuts in CATIA

A redesigned middle-click response mechanism tailored for sketching and modeling:

![CATIA middle-click shortcuts](pic/mbutton_feature.jpg)

- **Instant confirm & preview**: when CATIA opens a command dialog (Chamfer/Fillet, Pad, Shaft, etc.), press **Alt + Middle Click** to confirm and **Shift + Middle Click** to preview — no more chasing dialog buttons with the mouse.
- **Toggle on demand**: enable or disable middle-click shortcuts at any time in the Settings Center.

---

### 🧠 Smart Feature-Vector Matching Engine

Introduced in **v3.1.0**, the underlying window-recognition layer was rebuilt for CATIA V5's ever-changing dialogs:

- **Dynamic window recognition**: a new fuzzy text-matching algorithm removes brittle hard-coded dependencies. Even non-standard, oddly named dialogs are recognized instantly, keeping hotkey interception reliable.
- **Self-learning feature library**: a manual "window capture" tool lets you teach UCLC any unfamiliar popup with a couple of clicks. Teach it once and it remembers.

---

### 🔌 Three-Mode CATIA Communication Engine

In **Settings → Integration → CATIA Communication Interface**, switch between three communication channels at runtime, balancing performance, multi-instance isolation, and compatibility:

1. **AHK / Power-Input window channel**: compatibility mode that drives commands through Power-Input and the Space key — zero extra dependencies.
2. **COM interface (standard single instance)**: connects directly to the system ROT COM interface and binds to the first registered CATIA instance. Additional instances transparently fall back to Power-Input; when the registered instance closes, the binding is cleaned up and a new instance is detected automatically.
3. **Bifrost (multi-instance)**: powered by the [Bifrost](https://github.com/zedeeee/Bifrost) STA bridge engine, bypassing the ROT single-instance limit. Multiple CATIA instances are isolated by PID and called natively — no window flashing, no GUI dependency — and the active workbench can be detected automatically via COM (no need to keep the workbench toolbar docked).

---

### 🛠️ Utilities & Stability

- **Built-in WindowSpy**: quick access from the tray Tools menu to inspect window properties and control information.
- **Improved CATIA stability**: upgraded low-level event handling and state capture for faster, more reliable responses during common shortcut operations.

---

## Quick Start

### 1. Requirements

- **OS**: Windows 11
- **Runtime**:
  - **Portable compiled package (`-exe.zip`)**: standalone — no AutoHotkey installation required.
  - **Script package (`-ahk.zip`) / Running from source**: [AutoHotkey v2](https://www.autohotkey.com/download/).

### 2. CATIA Configuration (Power-Input)

For UCLC's command input to work, configure CATIA as follows:

- `Tools` → `Options` → `General` → `General` → **User Interface Style**: set to **P2**
- `Tools` → `Options` → `General` → `Search` → **Default prefix for Power-Input**: select **None**

### 3. Configuration

- **Graphical settings (recommended)**: launch UCLC, then right-click the tray icon and choose `Settings...`.
- **Legacy migration**: copy your old `config.ini` and `.ini` files from `./user-config/` into the corresponding v3.0 directories before first launch — they are migrated automatically. Legacy config files remain supported in 3.0 but are **planned for deprecation in 2027**; the Settings Center is the recommended way forward.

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

---

## Compatibility

- **Tested environment**: CATIA V5-6R2017 (Windows 11)
- **Compatibility**: broadly compatible with CATIA V5

---

## Project Structure

```text
UCLC.ahk                # Main entry point (AutoHotkey v2)
Lib/                    # Core modules (core logic, UI, CATIA connector, updater, ...)
data/                   # Built-in command libraries & workbench mappings
user-config/            # User aliases & hotkeys (git submodule)
scripts/                # Build / maintenance helper scripts
docs/                   # Additional documentation (incl. Chinese README)
pic/                    # Screenshots used in documentation
deps.lock.json          # Pinned third-party dependency versions & SHA-256 checksums
THIRD_PARTY_NOTICES.md  # Third-party dependency notices & license attribution
```

---

## Feedback & Contributing

Found a bug or have an idea? Open an [issue](https://github.com/zedeeee/UCLC/issues) — bug reports with your CATIA version and steps to reproduce are especially helpful. Pull requests are welcome.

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
