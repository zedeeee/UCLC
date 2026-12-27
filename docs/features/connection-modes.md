# 三种连接模式

UCLC 通过「设置 → 集成 → `5. CATIA 通信接口`」与 CATIA 建立连接，提供三种模式可选。**修改后立即自动落盘并热生效，无需点击保存按钮，也无需重启 UCLC 或 CATIA**。

三种模式各有取舍：零依赖、多开隔离、盲打 HUD 与选边推荐之间不能同时兼得，请根据工作方式选择。

## 快速对比

| 对比项 | `AHK / Power-Input 窗口通道`（默认） | `COM 接口（标准单实例）` | `Bifrost（多实例）` |
| --- | --- | --- | --- |
| 额外依赖 | 无 | 无额外 DLL，直连系统单实例 COM | 64 位 AutoHotkey v2 环境 + `Lib\Bifrost\Bifrost64.dll` + 已配置 `BifrostModule` / `BifrostSymbol` |
| 多实例行为 | 基于窗口通道，不按进程隔离 | 仅接管系统单实例 COM；多开时其余实例自动退回 Power-Input；原实例关闭后自动重探并接管新实例 | 按进程隔离，可同时连接所有多开的 CATIA 实例 |
| 工作台识别 | 依赖工作台工具栏吸附（需 CATIA 侧前置设置） | 默认优先通过 COM 自动识别工作台（无需工具栏吸附），可在界面中关闭该选项 | 强制通过 COM 识别工作台，无需工具栏吸附 |
| 盲打 HUD | 不支持 | 不支持 | 支持（解锁命令盲打 HUD） |
| CATIA 选边智能推荐 | 不支持 | 不支持 | 支持（解锁选边智能推荐） |
| 中文命令 | 支持中文命令名 | 支持中文命令名 | 仅支持 ASCII Command ID；中文命令自动退回 Power-Input |
| 稳定性 / 弹窗 | 依赖 Power-Input，切换时可能看到闪框 | 单实例下稳定直连 | 无闪框；握手失败时自动退回 Power-Input |

## 各模式说明

### `AHK / Power-Input 窗口通道`（默认）

- **适用场景**：首次使用、只想零配置体验、习惯中文命令名，或只开一个 CATIA 实例的日常建模。
- **前置要求**：CATIA 侧须完成基础设置（`工具` → `选项` → `常规` → `用户界面样式` = **P2**；`工具` → `选项` → `常规` → `搜索` → `超级输入的默认前缀` = **无**），并保证工作台工具栏处于吸附状态。
- **限制**：不支持命令盲打 HUD 与 CATIA 选边智能推荐。

### `COM 接口（标准单实例）`

- **适用场景**：希望工作台识别更可靠、不想依赖工具栏吸附，但暂时不打算配置 Bifrost。
- **依赖**：无需额外 DLL，直接使用系统自带的单实例 COM 接口。
- **工作台识别**：提供可选开关「优先通过 COM 自动识别工作台（无需工具栏吸附）」，**默认开启**。
- **多开说明**：系统 COM 只暴露一个实例，因此同时打开多个 CATIA 时，被接管的实例走 COM，其余实例自动退回 Power-Input；当原 COM 实例关闭后，UCLC 会自动重新探测并接管新的实例。
- **限制**：不支持命令盲打 HUD 与 CATIA 选边智能推荐。

### `Bifrost（多实例）`

- **适用场景**：需要同时打开多个 CATIA 实例且都要可靠响应，或需要使用命令盲打 HUD / CATIA 选边智能推荐。
- **依赖**：必须满足 64 位环境；脚本版或源码运行需要 **64 位 AutoHotkey v2**；并且已准备 `Lib\Bifrost\Bifrost64.dll` 与已配置的 `BifrostModule` / `BifrostSymbol`。详细步骤见 [Bifrost 多实例配置](/features/bifrost-setup)。
- **多开与识别**：按进程隔离每个 CATIA 实例，无闪框，并强制通过 COM 识别工作台。
- **限制**：仅支持 ASCII Command ID。遇到中文命令名，或与 CATIA 握手失败时，会自动退回 Power-Input 窗口通道完成本次操作，不会中断使用。

## 如何选择：决策树

```text
开始
 │
 ├─ 我需要命令盲打 HUD 或 CATIA 选边智能推荐吗？
 │   ├─ 是 ──► 必须使用 Bifrost（多实例）
 │   │          └─ 前往「Bifrost 多实例配置」完成 DLL 与参数设置
 │   │
 │   └─ 否 ──► 我经常同时打开多个 CATIA 实例吗？
 │              ├─ 是 ──► 推荐 Bifrost（多实例）
 │              │          · 多实例全部按进程隔离
 │              │          · 若暂不想配置 Bifrost，可先用「COM 接口（标准单实例）」
 │              │            仅主实例走 COM，其余实例自动退回 Power-Input
 │              │
 │              └─ 否 ──► 我的命令主要是中文命令名吗？
 │                          ├─ 是 ──► 保持默认「AHK / Power-Input 窗口通道」
 │                          └─ 否 ──► 推荐「COM 接口（标准单实例）」
 │                                     · 零额外依赖
 │                                     · 默认通过 COM 自动识别工作台，无需工具栏吸附
 │
 └─ 任何模式遇到异常：先确认已完成首次运行与窗口标记，再查看 FAQ 与排障
```

## 常见问题

- **切到 Bifrost 后某条中文命令没反应？** 属于预期行为：Bifrost 只识别 ASCII Command ID，中文命令会自动改走 Power-Input 通道；如需在 Bifrost 下使用，请先将命令迁移为 Command ID。
- **多开后只有一个窗口响应？** 这是 `COM 接口（标准单实例）` 的固有限制，请改用 Bifrost（多实例），详见 [Bifrost 多实例配置](/features/bifrost-setup)。
- **切换模式需要重启吗？** 不需要，在「设置 → 集成 → `5. CATIA 通信接口`」切换后立即自动落盘并热生效。

![CATIA 通信接口三种模式设置](/pic/manual/features/04-connection-modes.png)

<!-- uclc-img-todo:start features/04-connection-modes.png -->
::: info 待补截图（IMG-04 · `pic/manual/features/04-connection-modes.png`）
设置 → 集成 → `5. CATIA 通信接口` 页面截图，展示三种模式的单选框以及 `COM 接口（标准单实例）` 下的「优先通过 COM 自动识别工作台（无需工具栏吸附）」勾选项。补拍同名覆盖后运行 `python docs/scripts/clean-img-todos.py` 自动删除本框。
:::
<!-- uclc-img-todo:end features/04-connection-modes.png -->

## 延伸阅读

- [Bifrost 多实例配置](/features/bifrost-setup)
- [命令盲打 HUD](/features/hud)
- [CATIA 选边智能推荐](/features/edge-advisor)
- [首次运行与窗口识别](/getting-started/first-run-window-setup)
- [热点 FAQ](/troubleshooting/faq)
