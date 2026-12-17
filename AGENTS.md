# UCLC 仓库协作与 CI/CD 规范

## 1. 分支与集成规范 (Branch & Integration Flow)

- **`v3-dev` 为唯一主干/集成分支**：`v3-dev` 是 UCLC 当前唯一主干与集成分支（同时也是 GitHub 默认分支）。所有功能、修复、重构与 CI/CD 变更均须从最新 `v3-dev` 切出独立分支（`feat/*`、`fix/*`、`test/*`、`refactor/*`）开发，通过 `git merge --no-ff -F <temp_file>` 合入 `v3-dev`。
- **`master` 已冻结归档**：`master` 冻结在 `v2.4.2` 作为历史归档分支，严禁向 `master` 合并任何 v3 改动或直接提交代码。
- **精确暂存与提交禁区**：
  - 严禁 `git add .`，始终显式指定路径 `git add <path>`。
  - 严禁对共享分支（`v3-dev` / `master`）执行 `git push --force`。
  - 严禁提交密钥、凭证或本地构建/依赖产物（`dist/`、`Lib/Bifrost/Bifrost64.dll`、`licenses/`、`.deps-cache/`）。
- **Windows Shell 消息文件约定**：执行 `git commit`、`git merge`、`git tag` 涉及多行或中文说明时，**一律使用 `-F <temp_file>`**（UTF-8 无 BOM 临时文件，执行后删除），禁止使用 `-m` 拼接导致换行异常或编码错乱：
  - `git commit -F <temp_file>`
  - `git merge --no-ff -F <temp_file>`
  - `git tag -a vX.Y.Z -F <temp_file>`

## 2. 代码质量与构建前约束 (Static Checks & Packaging Constraints)

- **AHK v2 强制语法校验**：本地提交与发版前必须执行 `AutoHotkey64.exe /validate /ErrorStdOut UCLC.ahk` 且返回码为 `0`（常见路径：`%LOCALAPPDATA%\Programs\AutoHotkey\v2\AutoHotkey64.exe` 或 `C:\Program Files\AutoHotkey\v2\AutoHotkey64.exe`）。
- **模态弹窗规范审计**：必须运行 `python scripts/check_modal_audit.py` 且零违规通过（exit code `0`）。
- **外部二进制依赖与校验**：`Bifrost64.dll` 等第三方二进制通过 `deps.lock.json` 锁定版本、下载 URL 与 SHA-256。本地及 CI 统一使用 `scripts/fetch-deps.ps1` 拉取（CI 强制启用 `-Arch win-x64 -ExportLicenses -VerifyAttestation` 进行双层 SHA-256 与 SLSA Attestation 校验），严禁手工将 `.dll` 提交至 Git。
- **版本号零钩子机制**：
  - 源码中严禁重新引入 `Lib/Version.ahk`、根目录 `VERSION` 文件或本地 Git Hook。
  - `Lib/UCLC_Core.ahk` 中的 `static _BUILD_VERSION := "" ; @CI_INJECT_VERSION` 为唯一 CI 注入锚点，严禁重复声明或破坏该锚点注释。
  - 本地开发态（`_BUILD_VERSION` 为空）通过纯文件 I/O 读取 `.git` 元数据生成 `dev/<branch>@<sha7>`（`AppSettings.IsDev == true`），不拉起 `git.exe` 子进程。

## 3. CI/CD 修改与测试验证闭环 (CI/CD Verification Loop)

- **触发规则**：`.github/workflows/release.yml` 监听以下事件：
  - `push.branches: [v3-dev]`：持续验证静态审计、依赖拉取、打包与 Attestation，不发布 GitHub Release。
  - `push.tags: ['v*']`：触发正式或预发布版发版流程。
  - `workflow_dispatch`：支持传入可选 `version` 标签进行手动打包验证（默认 `ci-<run>-<sha>`）。
- **变更与验证闭环**：
  1. 修改 `.github/workflows/release.yml` 或打包脚本前，从最新 `v3-dev` 切出 `test/*` 临时分支。
  2. 在 `test/*` 分支通过 `workflow_dispatch`（或在测试分支触发）跑通完整云端构建、打包与校验，确认绿色。
  3. 通过 `git merge --no-ff -F <temp_file>` 合入 `v3-dev`，确认主干 CI 绿灯后，清理本地与远端 `test/*` 临时分支及测试用 workflow artifact。

## 4. Release Notes 规范 (`docs/releases/vX.Y.Z.md`)

- **路径与展示用途**：正式发版前可在 `docs/releases/vX.Y.Z.md`（文件名须与 Git Tag `vX.Y.Z` 严格一致）编写面向用户的中文或双语更新日志；`UCLCUpdater` 的更新弹窗会直接展示 GitHub Release `body`。
- **自动检测与回退**：`.github/workflows/release.yml` 在 `refs/tags/v*` 发布时自动检测 `docs/releases/<tag>.md`：文件存在则传 `--notes-file`，不存在则自动回退至 `--generate-notes`。
- **Prerelease 标记**：包含 prerelease 标识（含 `-`，如 `v3.3.0-rc.1`）的 tag 会自动追加 `--prerelease`。

## 5. Tag 驱动发版 SOP (Release Procedure)

1. 确认 `v3-dev` 工作区干净，且本地已通过 AHK v2 `/validate` 语法校验与 `python scripts/check_modal_audit.py` 静态审计。**严禁在源码中手动修改版本号并提交**。
2. 若准备人工更新日志，先编写 `docs/releases/vX.Y.Z.md` 并提交至 `v3-dev`，确保目标 commit 树内已包含该文件。
3. 在 `v3-dev` HEAD 创建附注标签并推送：
   - `git tag -a vX.Y.Z -F <tag_msg_file>`
   - `git push origin vX.Y.Z`
4. 由 GitHub Actions 自动完成完整发版链路：
   - 运行静态审计与 `scripts/fetch-deps.ps1` 依赖拉取及校验；
   - 锚定注入 `_BUILD_VERSION`（仅修改 `dist/` staging 副本，匹配行数 `== 1` 硬断言）；
   - 打包 `UCLC-<version>-win-x64.zip` 并生成 `SHA256SUMS.txt`；
   - 通过 `actions/attest-build-provenance@v4` 生成 SLSA Provenance Attestation；
   - 创建或更新 GitHub Release 并上传资产。
5. **严禁本地手动打包并上传 zip 覆盖 GitHub Release**。
