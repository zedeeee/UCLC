# Third-Party Notices

UCLC's own source code and documentation are licensed under the **MIT License**. See [LICENSE](LICENSE) for the full license text.

This repository and its GitHub Release packages also incorporate or distribute the third-party components listed below.

---

## Bifrost by zedeeee

- **Component**: Bifrost by zedeeee (`Bifrost64.dll` and `Lib/Bifrost/Bifrost.ahk`)
- **Pinned Version**: `v0.2.2`
- **Upstream Repository**: <https://github.com/zedeeee/Bifrost>
- **License**: Apache License, Version 2.0 (`Apache-2.0`)
- **Distribution Scope**:
  - `Lib/Bifrost/Bifrost.ahk` is included in the source repository and Release packages.
  - `Bifrost64.dll` is **not** committed to the source repository; it is fetched and dual SHA-256 verified by `scripts/fetch-deps.ps1` for local development and bundled into pre-assembled GitHub Release `.zip` packages.
- **Modification Statement**: Both `Bifrost64.dll` and `Lib/Bifrost/Bifrost.ahk` are obtained directly from the official upstream `v0.2.2` release without any modifications. Their SHA-256 checksums are recorded in [`deps.lock.json`](deps.lock.json).
- **License & Notice File Locations**:
  - **Release package**: `licenses/bifrost/LICENSE.txt` and `licenses/bifrost/NOTICE.txt`
  - **Source repository**: [`Lib/Bifrost/LICENSE`](Lib/Bifrost/LICENSE) and [`Lib/Bifrost/NOTICE`](Lib/Bifrost/NOTICE)

### Upstream Attribution & NOTICE (Apache-2.0 Section 4(d))

In accordance with Section 4(d) of the Apache License, Version 2.0, visible attribution to **"Bifrost by zedeeee"** and the upstream `NOTICE` text are preserved below:

```text
Bifrost
Copyright 2026 zedeeee

This product includes software developed by zedeeee
(https://github.com/zedeeee/Bifrost).

Licensed under the Apache License, Version 2.0 (the "License").
Official binary distribution enforces the exact module filename `Bifrost64.dll`
at load time. When redistributing Bifrost (in source or binary form, including
`Bifrost64.dll`, headers, or language bindings), you must retain this NOTICE file
and provide visible attribution to "Bifrost by zedeeee" in accordance with
Section 4(d) of the Apache License, Version 2.0.
```

---

## yyjson

- **Component**: yyjson (`yyjson.c` and `yyjson.h`, statically compiled into `bin/uclc-core.exe`)
- **Pinned Version**: `0.13.0`
- **Upstream Repository**: <https://github.com/ibireme/yyjson>
- **License**: MIT License (`MIT`)
- **Distribution Scope**: Source files are **not** committed to the source repository; they are fetched and dual SHA-256 verified via `scripts/fetch-deps.ps1 -LockFile native/deps.lock.json` and statically compiled into `bin/uclc-core.exe` for GitHub Release packages.
- **Modification Statement**: Obtained directly from the official upstream `0.13.0` release without any modifications. SHA-256 checksums are recorded in [`native/deps.lock.json`](native/deps.lock.json).
- **License File Location**:
  - **Release package**: `licenses/yyjson/LICENSE.txt`

---

## SQLite

- **Component**: SQLite Amalgamation (`sqlite3.c` and `sqlite3.h`, statically compiled into `bin/uclc-core.exe`)
- **Pinned Version**: `3.55.0`
- **Upstream Website**: <https://www.sqlite.org/>
- **License**: Public Domain (<https://www.sqlite.org/copyright.html>)
- **Distribution Scope**: Source files are **not** committed to the source repository; they are fetched and dual SHA-256 verified via `scripts/fetch-deps.ps1 -LockFile native/deps.lock.json` and statically compiled into `bin/uclc-core.exe` for GitHub Release packages.
- **Modification Statement**: Obtained directly from the official upstream `3.55.0` amalgamation release without any modifications. SHA-256 checksums are recorded in [`native/deps.lock.json`](native/deps.lock.json).
- **License Note**: Dedicated to the public domain by its authors; no separate license file is required in release packages.
