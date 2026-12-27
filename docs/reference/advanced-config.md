# 进阶配置与维护工具

本页面向需要手工调整配置文件或进行批量维护的进阶用户。日常配置请优先使用 [设置中心](/reference/settings-map)。

::: warning 修改前请备份
手工编辑 `config.json` 前，建议先复制一份备份；修改时保持 JSON 语法正确（UTF-8 无 BOM）。错误的 JSON 格式可能导致配置无法读取。
:::

## 1. 手工编辑 `config.json`

以下选项当前在设置中心界面中未开放或没有对应控件，可手工编辑 `%AppData%\UCLC\config.json`（或自定义同步目录中的 `config.json`）：

| 配置项 | 可取值 | 默认行为 | 作用 |
| --- | --- | --- | --- |
| `通用.EmptySpaceMode` | 留空 / 不设置，或 `"ctrl_y"` | 空缓冲按 `Space` 重复上一条命令 | 改为 `"ctrl_y"` 后，HUD 空缓冲按 `Space` 改为发送 `Ctrl + Y` |
| `通用.DEBUG` | `"0"` / `"1"` | 关闭 | 设为 `"1"` 开启诊断提示与选边日志，日志写入 `%TEMP%\uclc_edge_advisor.log` |

### 1.1 `通用.EmptySpaceMode`

- **默认（不设置或留空）**：命令盲打 HUD 中输入框为空时按 `Space`，重复执行上一条命令。
- **设为 `"ctrl_y"`**：空缓冲按 `Space` 改为发送 `Ctrl + Y`。
- 仅影响 `Bifrost` 模式下生效的 HUD；修改后重载 UCLC（`Ctrl + Shift + R`）或重启生效。

### 1.2 `通用.DEBUG`

- 设置中心 → 高级 → `开启详细 Debug 调试日志` 当前**规划中 / 当前版本暂未开放**（按钮置灰）。
- 但手工在 `config.json` 中把 `通用.DEBUG` 设为 `"1"` **仍然有效**：会开启诊断提示，并将 CATIA 选边智能推荐的运行日志写入 `%TEMP%\uclc_edge_advisor.log`。
- 排查完成后建议改回 `"0"`，避免日志持续增长。

---

## 2. 配置文件与目录总表

默认配置目录为 `%AppData%\UCLC\`：

| 路径 | 内容 | 说明 |
| --- | --- | --- |
| `%AppData%\UCLC\config.json` | 主配置 | 设置中心与手工配置写入此文件 |
| `%AppData%\UCLC\commands.json` | 命令、别名、热键 | 首次启动自动从 `data/commands.example.json` 生成 |
| `%AppData%\UCLC\.state` | 更新检查状态 | 在线更新器每 24 小时检查一次所需的状态记录 |
| `%AppData%\UCLC\vector_nodes.json` | 窗口特征库 | **固定存放在此路径**，不随自定义同步目录迁移 |
| `%AppData%\UCLC\scratch\stuck_trace.log` | 黑匣子追踪日志 | 只读目录无法写入 `scratch\stuck_trace.log` 时的回退位置，按 2MB 轮转 |
| `%TEMP%\uclc_edge_advisor.log` | 选边智能推荐日志 | 仅在 `通用.DEBUG = "1"` 时写入 |

### 2.1 自定义同步目录

若在设置中配置了自定义同步目录（例如网盘 / 坚果云目录）：

- `config.json` 与 `commands.json` 存入同步目录，默认目录保留镜像供下次定位。
- `vector_nodes.json` **仍固定存放在 `%AppData%\UCLC\`**，不会随同步目录迁移，因此换机或换目录后仍需重新标记窗口。

### 2.2 旧版配置迁移

- 旧版 v3 根目录下的 `config.json` / `commands.json` 会在启动时自动迁移到 `%AppData%\UCLC\`，原文件重命名为 `.bak`。
- 旧版中文工作台名会自动升级为内部 ID。
- 旧版 v2 的 `config.ini` / `.ini` 自动迁移**已移除**；如仍持有旧 `.ini`，需先用 v3.2.x 过渡一次。详见 [配置目录与版本迁移](/getting-started/migration-and-config)。

---

## 3. 安全写入机制（`.tmp` / `.bak`）

UCLC 保存配置与命令时采用原子写入策略，降低崩溃或断电导致文件写坏的概率：

```text
写入新内容 -> 生成 .tmp 临时文件
           -> 将现有文件备份为 .bak
           -> 用 .tmp 替换目标文件
```

| 文件 | 作用 |
| --- | --- |
| `*.tmp` | 写入过程中的临时文件，正常情况下保存完成后自动消失 |
| `*.bak` | 上一次有效配置的备份；需要回滚时可手动用它替换目标文件 |

::: tip 异常恢复
如果怀疑配置损坏，可先关闭 UCLC，将同目录下的 `.bak` 备份复制覆盖目标文件（去掉 `.bak` 后缀），再重新启动。
:::

---

## 4. 维护脚本：`scripts/DumpAllWorkbenches.ahk`

仓库 `scripts/` 目录提供一个面向进阶维护的 AutoHotkey 脚本 `DumpAllWorkbenches.ahk`：

| 项目 | 说明 |
| --- | --- |
| 用途 | 从 CATIA 批量导出全量工作台命令为 TXT，并生成自定义映射文件 |
| 适用人群 | 仅适合需要批量整理工作台命令词典的进阶维护者 |
| 运行前提 | 需要已安装 AutoHotkey v2，且 CATIA 正在运行并处于可访问状态 |
| 普通用户 | **无需运行**；日常命令管理请直接在设置中心 → `命令` 完成，内置 92 个预设工作台词典可直接导入 |

::: info 注意
当前设置中心「导入命令 ID」弹窗中的 `从 TXT 导入`、`+`、`删除选中`、`忽略选中` 均为**规划中 / 当前版本暂未开放**，导出的 TXT 主要用于离线维护与后续版本准备。
:::

---

## 5. 相关页面

- [设置中心地图](/reference/settings-map)
- [快捷键总表](/reference/shortcuts)
- [配置目录与版本迁移](/getting-started/migration-and-config)
- [排障自查与反馈](/troubleshooting/diagnostics)
