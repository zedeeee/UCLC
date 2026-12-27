# UCLC 仓库协作与 CI/CD 规范

## 1. 分支与集成规范 (Branch & Integration Flow)

- **分支与合并模型**：遵循 `ai-brain` 双层合并规范——`v3-dev` 为唯一集成分支及 GitHub 默认分支；`feat/*`、`fix/*`、`test/*`、`refactor/*`、`chore/*` 合入 `v3-dev` 保留 `git merge --no-ff -F <temp_file>`（标题格式 `merge(<scope>): <branch> -> v3-dev`），合入后立即删除短命分支；`agmux/*` 子任务分支一律以 `rebase`/`--ff-only` 或 `squash` 线性合入特性分支。
- **`master` 已冻结**：冻结在 `v2.4.2` 作历史归档，严禁合入 v3 改动或直接提交。
- **暂存与禁区**：严禁 `git add .`（显式指定路径）、对共享分支 `git push --force`、提交密钥或构建/依赖产物（`dist/`、`Lib/Bifrost/Bifrost64.dll`、`licenses/`、`.deps-cache/`）。
- **消息与正文**：`git commit` / `merge` / `tag` 含多行或中文时一律用 `-F <temp_file>`（UTF-8 无 BOM，用后删除），禁用 `-m`；`non-merge` 实质提交正文须含 `Why / Changes / Verified` 与 Task/Issue 引用。
- **行尾与编码**：仓库通过 `.gitattributes` 锁死行尾（`*.ahk` 为 `LF`，`*.vbs`/`*.ps1` 为 `CRLF`），严禁引入 `\r\r\n` 或非法编码导致文件被识别为二进制。

## 2. 代码质量与构建前约束 (Static Checks & Packaging Constraints)

- **统一门禁（本地与 CI 共用）**：合入前须通过 `scripts/verify.ps1`（串联 `scripts/check_text_hygiene.py`、`scripts/check_modal_audit.py`、`AutoHotkey64.exe /validate /ErrorStdOut=UTF-8 UCLC.ahk` 及 `tests/unit/**/test_*.ahk` 离线单测；`tests/probes/` 仅存手动 live COM 探针，CI 显式跳过）。
- **外部依赖**：`Bifrost64.dll` 等通过 `deps.lock.json` 锁定，统一用 `scripts/fetch-deps.ps1` 拉取（CI 启用 `-Arch win-x64 -ExportLicenses -VerifyAttestation` 做双层 SHA-256 与 SLSA Attestation 校验），严禁将 `.dll` 提交至 Git；**严禁单独同步未发版 `dev@SHA` 的 `Lib/Bifrost/Bifrost.ahk`**，binding 与锁定二进制必须原子升级。
- **版本号零钩子**：
  - 严禁重新引入 `Lib/Version.ahk`、`VERSION` 文件或本地 Git Hook。
  - `Lib/UCLC_Core.ahk` 的 `static _BUILD_VERSION := "" ; @CI_INJECT_VERSION` 为唯一 CI 注入锚点，严禁重复或破坏；开发态通过纯文件 I/O 读 `.git` 生成 `dev/<branch>@<sha7>`（`AppSettings.IsDev == true`），不拉起 `git.exe`。

## 3. CI/CD 修改与测试验证闭环 (CI/CD Verification Loop)

- **触发规则**（`.github/workflows/release.yml`，逻辑拆至 `scripts/ci/release-meta.ps1` 与 `scripts/ci/package.ps1`）：
  - `push.branches: [v3-dev]`：持续验证 `scripts/verify.ps1`（含离线单测）、依赖校验、双包构建（`-exe.zip` / `-ahk.zip`）与 Attestation，不发 Release。
  - `push.tags: ['v*']`：触发正式或预发布版发版；`schedule`/`workflow_dispatch` 的 `auto-dev` 预发布使用 `v<next>-0.dev.<ahead>.g<sha7>`（`git rev-list --count <last_stable>..HEAD`）并走 `--generate-notes`；`workflow_dispatch` 支持可选 `version`。
- **验证闭环**：改 `release.yml` 或打包脚本前从 `v3-dev` 切 `test/*` 跑通云端 `workflow_dispatch` 绿灯 -> `--no-ff` 合入 `v3-dev` 确认主干绿灯 -> 清理本地/远端 `test/*` 及测试 artifact。

## 4. Release Notes 规范 (`docs/releases/vX.Y.Z.md`)

- 文件名须与 Tag `vX.Y.Z` 严格一致，由 `UCLCUpdater` 更新弹窗直接展示；`refs/tags/v*` 存在则传 `--notes-file`，否则回退 `--generate-notes`；含 `-` 的 tag（如 `v3.3.0-rc.1`）自动追加 `--prerelease`。

## 5. Tag 驱动发版 SOP (Release Procedure)

1. 确认 `v3-dev` 干净且通过 `/validate` 与 `check_modal_audit.py`；**严禁在源码中手动修改版本号并提交**。
2. 如需人工更新日志，先将 `docs/releases/vX.Y.Z.md` 提交至 `v3-dev`。
3. 在 `v3-dev` HEAD 打附注标签并推送：`git tag -a vX.Y.Z -F <tag_msg_file>` 与 `git push origin vX.Y.Z`。
4. GitHub Actions 自动执行发版链路：
   - 运行固定版本 AutoHotkey v2 `/validate`、`python scripts/check_modal_audit.py` 与 `scripts/fetch-deps.ps1` 校验；
   - 仅在 `dist/` staging 副本注入 `_BUILD_VERSION`（匹配行数 `== 1` 硬断言）；
   - 通过固定版本 `Ahk2Exe` 编译 `UCLC-<version>-win-x64-exe.zip` 并组装 `UCLC-<version>-win-x64-ahk.zip`，生成统一 `SHA256SUMS.txt`；
   - 通过 `actions/attest-build-provenance@v4` 为两个 zip 包生成 SLSA Provenance Attestation；
   - 创建或更新 GitHub Release 并上传资产。
5. **严禁本地手动打包并上传 zip 覆盖 GitHub Release**。
