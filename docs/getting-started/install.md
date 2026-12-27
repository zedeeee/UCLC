# 安装与前置设置

本页说明 UCLC 的运行环境、发行包选择、下载校验方法，以及首次使用前必须在 CATIA 中完成的设置。

## 运行环境要求

| 项目 | 要求 |
| --- | --- |
| 操作系统 | Windows x64（主要测试环境为 Windows 11） |
| CATIA | CATIA V5（主要测试环境为 V5-6R2017），其他版本通常也可使用 |
| AutoHotkey | 使用 `-exe.zip` 无需安装；使用 `-ahk.zip` 或源码运行需自行安装 AutoHotkey v2 |
| Bifrost 多实例 | 必须使用 64 位 AutoHotkey v2 环境，并具备 `Lib/Bifrost/Bifrost64.dll` |

## 选择适合你的版本

| 对比项 | `UCLC-<version>-win-x64-exe.zip`（推荐） | `UCLC-<version>-win-x64-ahk.zip` | 源码克隆 |
| --- | --- | --- | --- |
| 适合人群 | 绝大多数终端用户，开箱即用 | 已安装 AutoHotkey v2、希望直接看脚本运行的用户 | 开发者或需要自行修改脚本的进阶用户 |
| 是否需要 AutoHotkey | 不需要，已打包为可执行程序 | 需要 AutoHotkey v2 | 需要 AutoHotkey v2 |
| Bifrost 依赖文件 | 包内已附带 `Lib/Bifrost/Bifrost64.dll` | 启用 Bifrost 需 64 位 AutoHotkey v2 | 仓库不跟踪 DLL；仅 `legacy` 与 `com_standard` 可直接运行，启用 Bifrost 需先拉取依赖 |
| 升级方式 | 下载新版压缩包替换 | 下载新版压缩包替换 | 拉取最新代码后重新载入 |

发行包内还包含 `data/`、`icon/`、`LICENSE`、`THIRD_PARTY_NOTICES.md`、`licenses/` 以及 `Actions/catia_edge_advisor/vbs/` 等运行所需资源，请保持目录结构完整，不要单独移动其中的文件。

### 源码运行补充说明

如果你选择从源码运行，并且要启用 Bifrost 多实例模式，请先在仓库根目录打开 PowerShell 执行：

```powershell
.\scripts\fetch-deps.ps1
```

该脚本会自动按照依赖锁定文件下载 `Bifrost64.dll`，并执行双层 SHA-256 校验。只使用窗口通道或标准 COM 模式时，无需执行此步骤。

## 下载后的安全提示与完整性校验

### Windows SmartScreen 提示

UCLC 发行包未进行商业代码签名，首次运行 `UCLC.exe` 时 Windows 可能弹出「Windows 已保护你的电脑」提示。确认压缩包来自官方发布页后，点击「更多信息」→「仍要运行」即可。

### 校验文件完整性

每次发布都会提供统一的 `SHA256SUMS.txt`，可用于核对下载的压缩包是否完整、未被篡改：

1. 从同一发布页面下载 `SHA256SUMS.txt`。
2. 将文件中的校验值与本地压缩包的计算结果逐一比对，确认完全一致。

如果本机安装了 GitHub CLI，还可以直接校验发布来源证明：

```powershell
gh attestation verify UCLC-<version>-win-x64-exe.zip --repo zedeeee/UCLC
```

校验通过后再解压使用；若校验不通过，请重新下载，不要继续运行。

## CATIA 前置设置（必做）

UCLC 的默认窗口通道依赖 CATIA 的 Power-Input 输入框，首次使用前请在 CATIA 中完成以下两项设置：

1. 打开 `工具` → `选项` → `常规` → `常规`，将 `用户界面样式` 设置为 **P2**。
2. 打开 `工具` → `选项` → `常规` → `搜索`，将 `超级输入的默认前缀` 设置为 **无**。

| 设置位置 | 选项 | 目标值 |
| --- | --- | --- |
| `工具 → 选项 → 常规 → 常规` | 用户界面样式 | P2 |
| `工具 → 选项 → 常规 → 搜索` | 超级输入的默认前缀 | 无 |

![CATIA P2 界面样式与超级输入前缀「无」](/pic/manual/getting-started/01-catia-power-input-p2.png)

<!-- uclc-img-todo:start getting-started/01-catia-power-input-p2.png -->
::: info 待补截图（IMG-01 · `pic/manual/getting-started/01-catia-power-input-p2.png`）
CATIA「选项 → 常规」界面截图，标注「用户界面样式 = P2」与「搜索 → 超级输入的默认前缀 = 无」两处设置位置。补拍同名覆盖后运行 `python docs/scripts/clean-img-todos.py` 自动删除本框。
:::
<!-- uclc-img-todo:end getting-started/01-catia-power-input-p2.png -->

完成以上设置后，重启 CATIA 使界面样式生效，再启动 UCLC。

## 下一步

安装并完成 CATIA 前置设置后，请继续阅读[首次运行与窗口标记](/getting-started/first-run-window-setup)，学习如何让 UCLC 识别你的 CATIA 窗口。

更多连接模式说明见[三模式连接与 Bifrost](/features/connection-modes)与[Bifrost 配置](/features/bifrost-setup)，常见问题见[热点 FAQ](/troubleshooting/faq)。
