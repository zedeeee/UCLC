# 首次运行与窗口标记

安装完成后第一次启动 UCLC，最常见的问题是「按了没反应」。绝大多数情况下并不是程序没生效，而是还没有告诉 UCLC 哪个窗口是 CATIA 的绘图窗口、哪个是弹窗。本页带你完成首次窗口标记，并解释背后的识别逻辑。

## 先理解一个简单的思路

你可以把 UCLC 想象成一个需要你「教一次」的助手：

- UCLC 不会写死任何 CATIA 版本号，也不会预设你的界面布局。
- 它只记住你亲自标记过的窗口样本特征，之后根据这些样本自动认出 CATIA 的窗口。
- 因此新机器、新安装第一次使用时，窗口特征库是空的，需要你手动标记一次。
- 标记完成后会写入本机的窗口特征库，日常使用无需重复标记；即使以后升级 CATIA 版本或切换界面语言，也通常能自动适配。

::: warning 新安装不预置窗口特征库
无论使用发行包还是从源码运行，新安装都不会自带预置的窗口特征记录（`config.json` 的 `WindowRules` 节点为空）。首次使用必须按下面的步骤手动标记窗口，否则热键与中键增强都不会在 CATIA 中生效。
:::

## 第一步：手动标记窗口

请先启动 CATIA 并打开至少一个绘图窗口（需要中键增强时，再准备一个 CATIA 弹窗，例如保存确认对话框）。然后按以下路径操作：

1. 在系统托盘中找到 UCLC 图标，右键点击。
2. 选择 `设置...`，打开设置中心。
3. 切换到 `高级` 页。
4. 点击 `手动标记窗口...`。
5. 在弹出的标记界面中，分别对绘图窗口与弹窗进行标记。

![手动标记窗口弹窗](/pic/manual/getting-started/02-manual-mark-window.png)

<!-- uclc-img-todo:start getting-started/02-manual-mark-window.png -->
::: info 待补截图（IMG-02 · `pic/manual/getting-started/02-manual-mark-window.png`）
设置中心「高级」页中「手动标记窗口...」按钮位置，以及手动标记窗口界面的操作画面（标注如何选择并标记绘图窗口与弹窗）。补拍同名覆盖后运行 `python docs/scripts/clean-img-todos.py` 自动删除本框。
:::
<!-- uclc-img-todo:end getting-started/02-manual-mark-window.png -->

### 绘图窗口与弹窗要分开标记

两类窗口承担的功能不同，请分别标记，不要混用：

| 窗口类型 | 对应界面 | 负责的功能 | 说明 |
| --- | --- | --- | --- |
| 绘图窗口 | CATIA 主绘图界面（含工作台工具栏与视口） | 命令别名热键、`Space` 执行、Power-Input 输入与命令盲打 HUD | 热键与空格执行只在这个窗口中生效 |
| 弹窗 | CATIA 弹出的对话框，如确认、保存、预览等 | 中键增强（`Alt + 中键` 确认、`Shift + 中键` 预览） | 中键增强仅在已标记的弹窗内生效，不会影响其他程序 |

建议至少各标记一个绘图窗口和一个常用弹窗；如果日常会同时使用多个不同用途的弹窗，也应按需补充标记。

## 第二步：确认即自动落盘

在 `手动标记窗口...` 中点击 **`确认添加`** 后，窗口特征记录会**立即自动写入** `config.json` 的 `WindowRules` 节点，无需再点击任何额外保存按钮（新版已移除「保存高级设置」按钮）。如果写盘失败，UCLC 会自动回滚并弹窗提示。

::: tip 升级提示
如果你从旧版升级，启动时若检测到旧版 `%AppData%\UCLC\vector_nodes.json` 且当前 `config.json` 尚无 `WindowRules`，UCLC 会自动迁移并将其重命名为 `vector_nodes.json.bak`。详见[迁移与配置说明](/getting-started/migration-and-config)。
:::

![高级标签页全貌](/pic/manual/getting-started/03-advanced-tab-overview.png)

<!-- uclc-img-todo:start getting-started/03-advanced-tab-overview.png -->
::: info 待补截图（IMG-03 · `pic/manual/getting-started/03-advanced-tab-overview.png`）
高级页「管理已标记的窗口...」与只读 Debug 状态框（已移除手动「保存高级设置」按钮）。补拍同名覆盖后运行 `python docs/scripts/clean-img-todos.py` 自动删除本框。
:::
<!-- uclc-img-todo:end getting-started/03-advanced-tab-overview.png -->

## 哪些内容会自动适配

标记一次窗口后，以下识别与适配由 UCLC 自动完成，一般不需要额外配置：

| 适配项 | 说明 |
| --- | --- |
| 多语言工作台识别 | 内置工作台内部 ID 映射，支持中文、英文、法文、德文、日文、韩文、俄文等多种界面语言的工作台名称 |
| CATIA 版本变化 | 依据已标记窗口的样本特征识别，不写死版本号，更换或升级 CATIA 版本后通常可直接识别 |
| GSD 工作台命令 | GSD 工作台自带命令后缀容错，命令名称存在后缀差异时也能匹配 |
| 选边推荐图标目录 | 选边智能推荐会自动探测 CATIA 的图标目录，无需手动指定 |

如果更换 CATIA 版本或语言后个别工作台识别不理想，重新按上文步骤补充标记即可。

## 管理与删除已标记的窗口

如果标记错了窗口（例如误把非 CATIA 窗口标记为弹窗，或某个旧窗口已不再使用），可以随时清理：

1. 托盘右键 → `设置...` → `高级`。
2. 点击 `管理已标记的窗口...`。
3. 在列表中右键点击要删除的记录，选择删除。
4. 删除操作同样会**立即自动落盘**，无需额外点击保存按钮。

## 下一步

窗口标记完成后，建议继续阅读：

- [三模式连接与 Bifrost](/features/connection-modes)：了解窗口通道、标准 COM 与 Bifrost 多实例的区别与选择建议。
- [Bifrost 配置](/features/bifrost-setup)：需要多开或盲打 HUD 时如何查找参数并测试连接。
- [迁移与配置说明](/getting-started/migration-and-config)：了解 `%AppData%\UCLC\` 下的配置文件与同步目录行为。
- [热点 FAQ](/troubleshooting/faq)：遇到「装完没反应」「换电脑后不生效」等问题时的快速排查。
