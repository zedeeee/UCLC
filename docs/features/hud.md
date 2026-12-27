# 命令盲打 HUD

命令盲打 HUD 是一个悬浮在 CATIA 上方的快速命令输入面板：直接敲字母即可实时筛选并执行命令，无需离开建模视图。它需要 `Bifrost（多实例）` 模式才能生效。

## 生效前提

HUD 必须**同时满足**以下两个条件才会启用：

1. 「设置 → 集成 → `5. CATIA 通信接口`」选择了 `Bifrost（多实例）`（即 `com_bifrost`）；
2. 「设置 → 集成 → `6. HUD`」中的 HUD 开关已开启（**默认开启**）。

只要其中任意一个条件不满足（例如仍在使用 `AHK / Power-Input 窗口通道` 或 `COM 接口（标准单实例）`，或手动关闭了 HUD 开关），输入时就会**自动回退到传统方式**：Power-Input + 空格 + ToolTip 提示，不会出现 HUD 面板。

若开启后不弹出输入框，请先核对以上两项设置，详见 [热点 FAQ](/troubleshooting/faq)。

## 触发与缓冲控制

| 操作 | 效果 |
| --- | --- |
| 直接按字母 | 触发 HUD 并开始输入缓冲；若该单字母已被绑定为全局热键，则**自动避让**，直接执行该热键对应命令而不进入 HUD |
| `Space` / `Enter` | 执行当前选中的命令 |
| `Backspace` | 退格删除；缓冲删空后 HUD 自动隐藏 |
| `Esc` / 右键 / 点击面板外部 / 切换窗口 | 关闭 HUD 并放弃本次输入 |
| `Tab` / `↑` / `↓` | 切换选中项（**底部停靠模式下 `↑` / `↓` 方向自动翻转**，以匹配从底向上展开的列表） |
| 鼠标滚轮 | 翻页，每屏 **8 行** |
| 左键点击列表项 | 直接执行该命令 |
| 鼠标悬停列表项 | 高亮并淡入提亮 |
| 空缓冲时按 `Space` | 默认**重复上一条命令**；若在 `config.json` 中将 `通用.EmptySpaceMode` 手工设为 `"ctrl_y"`，则改为发送 `Ctrl+Y` |

> 说明：底部停靠模式下列表从底部向上展开，因此 `↑` / `↓` 的视觉方向与光标跟随模式相反，这是刻意设计，并非故障。

## 停靠模式

| 模式 | 宽度 | 说明 |
| --- | --- | --- |
| `光标跟随`（默认） | 480 | 面板跟随鼠标光标附近弹出 |
| `底部` | 640 | 贴合 CATIA 状态栏上方居中显示，列表**向上展开** |

## 视觉设置

### 字体与渲染

| 设置项 | 可选值 | 默认 |
| --- | --- | --- |
| 字号 | `10~18 pt` | `12` |
| 渲染方式 | `抗锯齿` / `无抗锯齿` | `抗锯齿` |

### 透明度

HUD 提供三个独立的透明度滑块，数值范围为 `0~255`，其中 **0 = 完全不透明，255 = 完全透明**。

| 停靠模式 | 输入框默认 | 列表默认 | 悬停默认 |
| --- | --- | --- | --- |
| `光标跟随` | 127 | 242 | 0 |
| `底部` | 90 | 200 | 10 |

调节时请遵守一条约束：**鼠标悬停时的透明度不能大于输入框或列表的透明度**（即悬停项应比未悬停时更醒目）。

### 实时预览与自动保存

调整字号、抗锯齿或透明度时，桌面会**实时弹出预览窗**展示效果，无需手动点击保存按钮（新版已移除「保存集成设置」按钮）。其中 HUD 开关、停靠模式与抗锯齿切换会**立即自动落盘**；字号与透明度滑块/数值框会按 **350ms 防抖**或失焦 / `Enter` 自动提交落盘，切页、关闭窗口或退出时也会兜底强制落盘。

![HUD 参数设置面板](/pic/manual/features/08-hud-settings-panel.png)

<!-- uclc-img-todo:start features/08-hud-settings-panel.png -->
::: info 待补截图（IMG-08 · `pic/manual/features/08-hud-settings-panel.png`）
`设置 → 集成 → 6. HUD` 设置页截图，展示 HUD 开关、停靠模式、字号、抗锯齿以及三项透明度滑块。补拍同名覆盖后运行 `python docs/scripts/clean-img-todos.py` 自动删除本框。
:::
<!-- uclc-img-todo:end features/08-hud-settings-panel.png -->

![命令盲打 HUD 光标跟随与底部停靠效果对比](/pic/manual/features/09-hud-cursor-vs-bottom.png)

<!-- uclc-img-todo:start features/09-hud-cursor-vs-bottom.png -->
::: info 待补截图（IMG-09 · `pic/manual/features/09-hud-cursor-vs-bottom.png`）
命令盲打 HUD 实际弹出效果截图（含光标跟随与底部停靠两种形态，以及输入筛选后的列表）。补拍同名覆盖后运行 `python docs/scripts/clean-img-todos.py` 自动删除本框。
:::
<!-- uclc-img-todo:end features/09-hud-cursor-vs-bottom.png -->

## 使用限制

- **仅支持 ASCII Command ID**：HUD 按命令的 ASCII Command ID 进行匹配与执行。
- **中文命令名不可用**：当匹配到中文命令名并尝试执行时，HUD 会提示「**这条命令需要先迁移为 Command ID**」。请先在命令管理中将其迁移或替换为 Command ID，再通过 HUD 调用。

## 延伸阅读

- [三种连接模式](/features/connection-modes)
- [Bifrost 多实例配置](/features/bifrost-setup)
- [命令、别名与预设词典](/features/commands-and-presets)
- [热点 FAQ](/troubleshooting/faq)
