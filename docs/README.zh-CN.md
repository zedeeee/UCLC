<p align="center">
  <img src="../pic/brand/UCLC.jpg" alt="UCLC 横幅" width="100%" />
</p>

<h1 align="center">UCLC · 像 AutoCAD 一样使用 CATIA</h1>

<p align="center">
  <em>把 AutoCAD 式的命令输入带进 CATIA V5 —— 输入、空格、完成。</em>
</p>

<p align="center">
  <a href="https://github.com/zedeeee/UCLC/releases"><img src="https://img.shields.io/github/v/release/zedeeee/UCLC?style=flat-square&logo=github&label=version&color=2f81f7" alt="最新版本" /></a>
  <a href="../LICENSE"><img src="https://img.shields.io/github/license/zedeeee/UCLC?style=flat-square&color=3fb950" alt="许可证" /></a>
  <img src="https://img.shields.io/badge/platform-Windows%2011-0078D6?style=flat-square&logo=windows&logoColor=white" alt="平台" />
  <img src="https://img.shields.io/badge/AutoHotkey-v2.0-334455?style=flat-square&logo=autohotkey&logoColor=white" alt="AutoHotkey v2" />
  <img src="https://img.shields.io/badge/CATIA-V5-005386?style=flat-square" alt="CATIA V5" />
</p>

<p align="center">
  <a href="https://github.com/zedeeee/UCLC/stargazers"><img src="https://img.shields.io/github/stars/zedeeee/UCLC?style=flat-square&logo=github&color=e3b341" alt="GitHub Stars" /></a>
  <a href="https://github.com/zedeeee/UCLC/forks"><img src="https://img.shields.io/github/forks/zedeeee/UCLC?style=flat-square&logo=github&color=2f81f7" alt="GitHub Forks" /></a>
  <a href="https://github.com/zedeeee/UCLC/issues"><img src="https://img.shields.io/github/issues/zedeeee/UCLC?style=flat-square&color=db6d28" alt="Open Issues" /></a>
  <img src="https://img.shields.io/github/last-commit/zedeeee/UCLC?style=flat-square&logo=git&color=2f81f7" alt="最近提交" />
</p>

<p align="center">
  <a href="../README.md">English</a> · <strong>简体中文</strong>
</p>

---

## 📖 使用手册

完整**简体中文使用手册**（安装、配置、全部功能、FAQ 与排障）：

### 👉 [https://zedeeee.github.io/UCLC/](https://zedeeee.github.io/UCLC/)

常用主题直达：

| 主题 | 链接 |
| --- | --- |
| 安装与环境准备 | [安装指南](https://zedeeee.github.io/UCLC/getting-started/install) |
| 首次运行与窗口识别 | [窗口设置](https://zedeeee.github.io/UCLC/getting-started/first-run-window-setup) |
| 三种连接模式 | [连接模式](https://zedeeee.github.io/UCLC/features/connection-modes) |
| Bifrost 多实例配置 | [Bifrost 配置](https://zedeeee.github.io/UCLC/features/bifrost-setup) |
| 命令盲打 HUD | [HUD](https://zedeeee.github.io/UCLC/features/hud) |
| CATIA 选边智能推荐 | [选边推荐](https://zedeeee.github.io/UCLC/features/edge-advisor) |
| FAQ 与排障 | [热点 FAQ](https://zedeeee.github.io/UCLC/troubleshooting/faq) · [排障自查](https://zedeeee.github.io/UCLC/troubleshooting/diagnostics) |

---

## 目录

- [使用手册](#-使用手册)
- [简介](#简介)
- [核心功能特性](#核心功能特性)
  - [图形化设置中心](#-图形化设置中心)
  - [CATIA 中键快捷操作](#-catia-中键快捷操作)
  - [智能特征向量匹配引擎](#-智能特征向量匹配引擎)
  - [三模式 CATIA 通信引擎](#-三模式-catia-通信引擎)
  - [命令盲打 HUD](#-命令盲打-hud)
  - [CATIA 选边智能推荐](#-catia-选边智能推荐)
  - [内置触发动作](#-内置触发动作)
  - [实用工具与稳定性](#-实用工具与稳定性)
- [快速开始](#快速开始)
- [兼容性](#兼容性)
- [项目结构](#项目结构)
- [联系与反馈](#联系与反馈)
- [致谢](#致谢)
- [许可证](#许可证)
- [第三方依赖与许可证](#第三方依赖与许可证)

---

## 简介

**UCLC (Use CATIA Like AutoCAD)** 是采用 [AutoHotkey v2](https://www.autohotkey.com/) 编写的 CATIA 效率增强工具。旨在将 CATIA 的命令操作习惯替换为类似 AutoCAD 的 `组合字符命令` + `空格` 执行方式，大幅提升绘图与建模效率。

从 **v3.0.0** 开始，UCLC 迎来了全新的进化，全面推行**图形化配置中心**、**CATIA 中键快捷操作** 以及 **内置在线更新服务**，让软件的配置与使用体验更加直观方便。默认配置目录为 `%AppData%\UCLC\`（含 `config.json`、`commands.json` 及固定本机的 `.state`；窗口特征记录存于 `config.json` 的 `WindowRules` 节点）。

---

## 核心功能特性

### 🎨 图形化设置中心 (Settings Center)

无需手动修改复杂代码，**仅通过托盘右键菜单** `设置...` 即可唤出全新的图形界面（没有打开设置中心的全局快捷键）：

![图形化设置中心](../pic/manual/features/07-commands-tab-overview.png)

1. **别名与快捷键可视化管理**：图形化添加、修改或删除命令别名与快捷键，自适应同一类功能在不同工作台的映射（每个命令最多 3 个别名、2 个全局热键）。
2. **工作台预设命令库导入与对比**：
   - 内置 **92 个预设工作台命令词典**，可快速选择导入。
   - *说明*：从 CATIA 导出的 Workshop Exposition `.txt` 导入按钮当前**规划中 / 当前版本暂未开放**，目前仅内置预设词典可用。
3. **工作台内部 ID 智能自适应**：全面改用 CATIA 内部工作台 ID 匹配，彻底解决不同语言版本（如中文、英文版）CATIA 工作台识别与命令绑定错乱问题。
4. **AutoIME 输入法规则配置**：灵活设置在 CATIA 或其他应用中的输入法自动切换规则，避免中文输入法卡顿乱码。
5. **Everything 极速搜索集成**：一键唤醒文件检索，支持图形化选择与配置 Everything 执行路径。
6. **常规与系统辅助选项**：支持一键开启 **开机自动启动**、**创建桌面快捷方式**，以及配置快捷按键（全局音量调节、快速唤出计算器等）。
7. **草稿事务、自动保存与配置备份**：`命令` 页采用显式草稿事务（`保存全部命令修改` / `撤销全部`），`集成 / 常规 / 高级` 三页分级即时或 350ms 防抖自动落盘（已移除手动保存按钮）；常规页 `导入备份配置` / `导出备份配置` **已开放启用**，支持单/双文件导入并保留本机 5 项本地专属配置。
8. **暂未开放的置灰控件**：高级页 `开启详细 Debug 调试日志`（现已只读回显当前状态），以及「导入命令 ID」弹窗中的 `+` / `从 TXT 导入` / `删除选中` / `忽略选中` 当前均为**规划中 / 当前版本暂未开放**。详见 [设置中心地图](https://zedeeee.github.io/UCLC/reference/settings-map)。

---

### 🖱️ CATIA 中键快捷操作（v3.0.0 全新新增）

针对 CATIA 绘图与建模场景，重新设计了鼠标中键快捷响应机制：

![CATIA 中键快捷操作](../pic/manual/features/13-mbutton-dialog.png)

- **弹窗快速确认与预览**：在 CATIA 弹出命令窗口（如倒角/圆角、垫块、旋转体等）时，通过 **Alt + 中键** 快速触发“确定”，**Shift + 中键** 快速触发“预览”，无需频繁移动鼠标点击对话框按钮。
- **开关自如**：可在图形化设置中心随心开启或关闭中键快捷操作功能。
- *说明*：当前**没有** `应用 / Apply` 中键热键，也不支持长按、双击、手势、拖拽或中键菜单。

---

### 🧠 智能特征向量匹配引擎 (v3.1.0 架构演进)

针对 CATIA V5 各版本复杂多变的窗口机制，软件底层迎来了彻底重构：

- **动态窗口精准识别**：采用全新的智能文本模糊匹配算法。彻底告别过去死板的硬编码依赖，无论软件抛出多么奇葩的非标准对话框，也不管界面怎么变，引擎都能瞬间认出它，适应性极强，确保快捷键拦截百发百中。
- **越用越聪明特征识别库**：在设置中提供了“手动抓窗”功能。要是碰到系统不认识的新弹窗，鼠标点两下“教”给软件就行。只要教过一次，以后软件就全记住了，绝不掉链子！首次使用需在 设置 → 高级 完成窗口标记，点击 **`确认添加`** 即自动落盘至 `config.json`（`WindowRules`），并随同步目录跨机同步。

---

### 🔌 三模式 CATIA 通信引擎（支持 Bifrost 多实例隔离）

在设置中心「集成 -> CATIA 通信接口」中支持三种通信通道实时热切换，兼顾极致性能、多开隔离与兜底兼容：

1. **AHK / Power-Input 窗口通道**：兼容模式，通过 Power-Input 与空格键执行命令，零额外依赖。
2. **COM 接口（标准单实例）**：直连系统 ROT 标准 COM 接口，自动绑定首个注册的 CATIA 实例；多开时其余实例自动无感降级为 Power-Input 通道，原注册实例关闭后自动失效清理并重新探测接管新实例。
3. **Bifrost（多实例）**：由 [Bifrost](https://github.com/zedeeee/Bifrost) STA 桥接引擎驱动，穿透系统 ROT 单实例限制——多开 CATIA 时按 PID 精准隔离连接，直调原生接口、零闪框、不依赖 GUI；同时支持优先通过 COM 自动识别当前工作台（无需保持工作台工具栏吸附）。需 64 位 AutoHotkey v2、`Bifrost64.dll` 与已配置的模块名/符号名；仅支持 ASCII Command ID，并解锁命令盲打 HUD 与选边智能推荐。

---

### ⌨️ 命令盲打 HUD

![命令盲打 HUD](../pic/manual/features/09-hud-cursor-vs-bottom.png)

- 生效前提：必须同时满足 **`Bifrost（多实例）` 模式** 且 HUD 开关开启（默认开启），否则自动回退 Power-Input + 空格 + ToolTip。
- 直接按字母过滤候选，`Space` / `Enter` 执行，`Backspace` 退格，`Esc` / 右键 / 点击外部关闭，`Tab` / `↑` / `↓` 切换选中（底部停靠模式下方向自动翻转），滚轮翻页（每屏 8 行），左键点击直接执行。
- 支持 `光标跟随`（默认，宽 480）与 `底部`（宽 640）两种位置，可调字号、抗锯齿与三项透明度，调参时实时预览。
- 仅支持 ASCII Command ID。详见 [命令盲打 HUD](https://zedeeee.github.io/UCLC/features/hud)。

---

### 📐 CATIA 选边智能推荐

![CATIA 选边智能推荐](../pic/manual/features/11-edge-advisor-menu.png)

- 内置动作 **`builtin.catia_edge_advisor`**（默认关闭，在 设置 → 集成 → `7. 扩展 / Actions` 选中后点 `启用` 或双击）。
- 触发四要素：`Bifrost` 模式 + **Part Design 工作台** + **实体棱线** + 视口**左键单击**（非拖动/长按）。
- 一级胶囊条提供 `倒圆角` / `斜角` / `相似边 ▸`，二级菜单支持 Loop 首尾串接、Ring 对边环形、同半径 / 同轴 / 同长度等；支持 `Shift + 点击` 追加选区。
- 扫描范围固定为当前 Body。详见 [CATIA 选边智能推荐](https://zedeeee.github.io/UCLC/features/edge-advisor)。

---

### 🧩 内置触发动作

- **装配图形树自动排序**（`AGR`）：按名称升序重排装配树。
- **装配快速定向操作**：`F` / `FX` / `FY` / `FZ` / `FXY` / `FYZ` / `FZX` / `R` / `RX` / `RY` / `RZ`。
- **导出工作间呈示**：从 CATIA 导出工作间呈示内容。
- 通过命令别名与内置动作触发。详见 [其他效率亮点](https://zedeeee.github.io/UCLC/features/productivity-extras)。

---

### 🛠️ 实用工具与稳定性

- **内置 WindowSpy 侦测工具**：托盘工具菜单内置 WindowSpy 便捷入口，方便快速侦测窗口属性与控件信息。
- **虚拟桌面切换**：`左/右 Win + 滚轮上/下` 切换虚拟桌面，带边界防越界，无条件常驻启用。
- **多窗口循环切换**：`Shift + Tab` 在多个 CATIA 主窗口间循环切换并提示标题。
- **全局重载**：`Ctrl + Shift + R` 重新载入 UCLC。
- **黑匣子追踪导出**：`Ctrl + Alt + F12` 导出最近 500 条操作事件到 `scratch\stuck_trace.log`（或 `%AppData%\UCLC\scratch\stuck_trace.log`，按 2MB 轮转）。
- **CATIA 操作稳定性提升**：底层事件机制与状态捕获全面升级，进一步提高了常用快捷操作的响应速度与交互稳定性。

---

## 快速开始

### 1. 环境准备

- **操作系统**：Windows 11（x64）
- **运行环境**：
  - **便携编译版（`-exe.zip`）**：独立运行，无需安装 AutoHotkey。
  - **脚本版（`-ahk.zip`）/ 从源码运行**：需要安装 [AutoHotkey v2](https://www.autohotkey.com/download/)（Bifrost 强需 64 位）。

### 2. CATIA 基础配置 (POWER-INPUT 输入框)

- `工具` -> `选项` -> `常规` -> `常规` -> `用户界面样式` 设置为 **P2**
- `工具` -> `选项` -> `常规` -> `搜索` -> `超级输入的默认前缀` 下拉列表选择 **无**

### 3. 配置自定义方式

- **图形化设置（推荐）**：启动 UCLC 后，右键任务栏托盘图标选择 `设置...`（仅托盘菜单，无全局快捷键）。
- **默认配置目录**：`%AppData%\UCLC\`，包含 `config.json`（含 `WindowRules` 窗口特征记录）、`commands.json`（首次启动自动生成）与固定本机的 `.state`。设置自定义同步目录后，同步配置（含 `WindowRules`）与命令文件存入同步目录，但本机 5 项本地专属配置（自定义同步目录、开机自启、桌面快捷方式、Everything 路径、选边推荐本地图标目录）与 `.state` 始终留在 `%AppData%\UCLC\`。
- **首次运行**：在 设置 → 高级 → `手动标记窗口...` 分别标记绘图窗口与弹窗，点击 **`确认添加`** 即自动落盘。旧版 `vector_nodes.json` 启动时会自动迁入 `config.json`（`WindowRules`）并重命名为 `vector_nodes.json.bak`。完整步骤见 [首次运行与窗口识别](https://zedeeee.github.io/UCLC/getting-started/first-run-window-setup)。
- **旧版配置迁移与兼容**：旧版 v2 `config.ini` / `.ini` 自动迁移已移除，仅支持 JSON 与图形化设置中心；如需迁移旧 `.ini`，请先使用 v3.2.x 过渡。详见 [配置目录与版本迁移](https://zedeeee.github.io/UCLC/getting-started/migration-and-config)。

### 4. 下载与依赖准备

- **终端用户（从 [GitHub Releases](https://github.com/zedeeee/UCLC/releases) 下载预组装发行包）**：
  - **便携编译版（`UCLC-<version>-win-x64-exe.zip`，推荐）**：包含 `UCLC.exe`、`Bifrost64.dll`、预设命令库、图标及许可声明，解压后直接运行 `UCLC.exe`，无需安装 AutoHotkey v2。
    - *安全提示与完整性校验*：`UCLC.exe` 未购买商业代码签名证书，首次运行可能触发 Windows SmartScreen 拦截（点击「更多信息」→「仍要运行」即可）。两个发行包均附带 `SHA256SUMS.txt` 与 GitHub SLSA Build Provenance Attestation，可通过 `gh attestation verify <zip> --repo zedeeee/UCLC` 校验官方线上构建真伪。
  - **脚本版（`UCLC-<version>-win-x64-ahk.zip`）**：包含 `UCLC.ahk` 源码、`Bifrost64.dll`、预设命令库、图标及许可声明；需安装 [AutoHotkey v2](https://www.autohotkey.com/download/)，适合希望查看或二次定制脚本的用户。
- **从源码运行**：Git 源码库中**不包含** `Bifrost64.dll` 二进制文件。
  - 若使用 `legacy`（Power-Input）或 `com_standard`（标准 COM）模式，克隆后即可直接运行，无需额外二进制依赖。
  - 若需启用 `Bifrost` 多实例模式，克隆后请在仓库根目录的 PowerShell 中执行以下命令，自动拉取并完成 `Lib/Bifrost/Bifrost64.dll` 的双重 SHA-256 校验：

```powershell
.\scripts\fetch-deps.ps1
```

- 完整安装说明见 [安装与环境准备](https://zedeeee.github.io/UCLC/getting-started/install)。

---

## 兼容性

- **测试验证环境**：CATIA V5-6R2017 (Windows 11)
- **兼容性**：全面兼容 CATIA V5

---

## 项目结构

```text
UCLC.ahk                # 主入口（AutoHotkey v2）
Lib/                    # 核心模块（核心逻辑、UI、CATIA 连接器、更新器等）
Actions/                # 内置触发动作（如 CATIA 选边智能推荐）
icon/                   # 应用与托盘图标
data/                   # 内置命令库与工作台映射
scripts/                # 构建与维护辅助脚本
tests/                  # 离线单元测试与手动探针
docs/                   # 用户手册（VitePress）与中文 README
pic/                    # 文档所用截图
deps.lock.json          # 第三方依赖版本锁与 SHA-256 校验清单
THIRD_PARTY_NOTICES.md  # 第三方组件声明与开源许可归属
```

---

## 联系与反馈

如在使用过程中遇到任何问题或有改进建议，欢迎提交 [GitHub Issues](https://github.com/zedeeee/UCLC/issues)。提交前可先对照 [排障自查与反馈](https://zedeeee.github.io/UCLC/troubleshooting/diagnostics) 收集信息（并请去除日志中的个人路径），附上 CATIA 版本与复现步骤会更有帮助，也欢迎 Pull Request。

---

## 致谢

- [mudssky](https://github.com/mudssky/myAHKScripts)（AutoIME 参考）
- 【&杰√（结构树自动排序逻辑）
- [Bifrost](https://github.com/zedeeee/Bifrost) by zedeeee（多实例 STA COM 跨套间桥接，Apache-2.0）

---

## 许可证

本项目基于 [MIT License](../LICENSE) 开源。

---

## 第三方依赖与许可证

UCLC 自身源码采用 [MIT License](../LICENSE) 开源；GitHub Release 发行包内附带的未修改 `Bifrost64.dll` 二进制文件（及 `Lib/Bifrost/Bifrost.ahk` 绑定文件）来自 **[Bifrost](https://github.com/zedeeee/Bifrost) by zedeeee**，采用 **Apache License, Version 2.0（`Apache-2.0`）** 许可。

完整归属声明、版本锁定与 SHA-256 校验说明请参阅 [`THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md)，以及 Release 发行包内的 `licenses/bifrost/` 目录（或源码库中的 [`Lib/Bifrost/LICENSE`](../Lib/Bifrost/LICENSE) 与 [`Lib/Bifrost/NOTICE`](../Lib/Bifrost/NOTICE)）。
