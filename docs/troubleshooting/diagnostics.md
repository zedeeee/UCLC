# 排障自查与反馈

遇到问题时，先按本页的决策树逐层排查，再使用内置诊断工具收集证据。若仍未解决，按最后的清单提交 Issue。

## 1. 症状 → 解决方向决策树

```text
问题现象
├─ A. CATIA 窗口完全没被识别（热键/命令无反应）
│  ├─ 是否首次使用且未标记窗口？ ── 是 → 高级 → 手动标记窗口...（绘图窗口 + 弹窗，确认添加即自动落盘）
│  ├─ 重启后标记丢失？ ────────── 是 → 检查目录写入权限、写盘失败弹窗或是否存在 *.corrupt.* 备份
│  ├─ 刚换了 CATIA 版本/语言？ ── 是 → 重新标记一次新版本弹窗
│  ├─ 自定义同步目录换机？ ────── 是 → 确认切换目录时选了「加载目标配置」（WindowRules 已随目录同步）；若版本/弹窗不同再补标
│  └─ 仍无效 → 托盘 工具 → Windows Spy 确认目标窗口标题/类名 → Ctrl + Alt + F12 导出追踪日志
│
├─ B. 窗口已识别，但命令执行失败
│  ├─ CATIA 是否 P2 + 超级输入默认前缀=无？ ── 否 → 先改 CATIA 选项
│  ├─ 当前连接模式？ 
│  │  ├─ Power-Input → 检查工作台工具栏是否吸附
│  │  ├─ COM 标准单实例 → 是否多开？多开仅首实例走 COM，其余退回 Power-Input
│  │  └─ Bifrost → 转 C 分支检查连接
│  ├─ 中文命令名在 Bifrost 下失败？ ── 是 → Bifrost 仅支持 ASCII Command ID
│  ├─ 命令别名/热键是否绑定到当前工作台？ ── 否 → 命令页按工作台筛选后重新绑定
│  └─ 仍无效 → 命令页核对别名与冲突 → Ctrl + Alt + F12 导出日志
│
├─ C. Bifrost 连接失败 / 报错
│  ├─ 64 位环境？ ──────────────── 否 → Bifrost 强需 64 位 AutoHotkey v2
│  ├─ 存在 Lib\Bifrost\Bifrost64.dll？ ── 否 → 源码运行执行 .\scripts\fetch-deps.ps1
│  ├─ 错误码 0x8007007E？ ──────── 是 → 选到了未加载/延迟模块，改选常驻核心模块
│  ├─ 配置参数... 中点「测试连接」：
│  │  ├─ 显示工作台/文档状态 → 连接正常，排查命令/热键绑定
│  │  └─ 显示错误码或失败 → 重新「查找参数...」选常驻核心模块 → 测试选中项（先保存 CATIA 文件）
│  └─ 仅单个实例成功 → 标准 COM 单实例限制，多开需 Bifrost
│
├─ D. HUD 不显示 / 不弹出
│  ├─ 连接模式是 Bifrost？ ──────── 否 → 仅 Bifrost 支持 HUD，其余模式回退 Power-Input
│  ├─ 设置 → 集成 → 6. HUD 开关开启？ ── 否 → 打开开关
│  ├─ 单字母被绑定为全局热键？ ─── 是 → HUD 自动避让，热键直接触发；取消单字母热键
│  ├─ 提示「需先迁移为 Command ID」？ ── 是 → HUD 仅支持 ASCII Command ID
│  └─ 位置/透明度看不清？ ──────── 是 → 调整显示位置、字号与透明度（实时预览）
│
└─ E. 选边智能推荐（Edge Advisor）不出现
   ├─ 连接模式是 Bifrost？ ──────── 否 → 仅 Bifrost 支持
   ├─ 扩展 / Actions 中已启用？ ─── 否 → 选中后点「启用」（或双击），默认关闭
   ├─ 工作台是 Part Design？ ────── 否 → 仅 Part Design 工作台支持
   ├─ 点的是实体棱线且为左键单击？ ── 否 → 需单击（拖动 ≤12px、按住 ≤900ms）
   ├─ 刚移远又点同一条边？ ──────── 是 → 260px 抑制，清空选择或换边恢复
   ├─ 对话框态联动异常？ ────────── 是 → 该选项待实机验证，建议关闭
   └─ 仍无推荐 → 手工设 通用.DEBUG="1" → 查看 %TEMP%\uclc_edge_advisor.log
```

## 2. 三个内置诊断工具

| 工具 | 入口 | 用途 | 关注点 |
| --- | --- | --- | --- |
| `测试连接` | 设置 → 集成 → `5. CATIA 通信接口` → `配置参数...` | 逐个检查所有运行中的 `CNEXT.exe` 实例 | 显示每个实例的工作台 / 文档状态或错误码，用于确认 Bifrost 是否连通 |
| `Windows Spy` | 托盘右键 → `工具` → `Windows Spy` | 侦测目标窗口的属性与控件信息 | 确认 CATIA 绘图窗口 / 弹窗的标题、类名是否与已标记样本一致；编译版在未安装 AutoHotkey v2 时会给出引导提示 |
| `Ctrl + Alt + F12` | 任意时刻在 CATIA 中按下 | 手动导出最近 **500 条**黑匣子操作日志 | 日志写入 `scratch\stuck_trace.log`；只读目录下自动回退至 `%AppData%\UCLC\scratch\stuck_trace.log`；单文件按 2MB 轮转 |

::: tip 关于「测试选中项」
在 Bifrost 参数配置窗口点击 `测试选中项` 前，会先提示保存当前 CATIA 文件，请先保存再测试。
:::

## 3. 日志文件速查

| 日志 / 文件 | 生成方式 | 用途 |
| --- | --- | --- |
| `scratch\stuck_trace.log` | 按 `Ctrl + Alt + F12` 手动导出 | 最近 500 条操作事件，定位卡住 / 无响应 |
| `%AppData%\UCLC\scratch\stuck_trace.log` | 只读目录下自动回退生成 | 同上；便携版放在只读目录时常见 |
| `%TEMP%\uclc_edge_advisor.log` | 手工把 `config.json` 的 `通用.DEBUG` 设为 `"1"` | 选边智能推荐的诊断提示与运行日志；设置中心里的 Debug 开关仍置灰（只读回显当前状态） |
| `*.corrupt.<时间戳>` | 启动时检测到损坏的 JSON 并选择备份重置 | 被隔离的原配置文件，便于手工排查修复 |
| `vector_nodes.json.bak` | 旧版升级自动迁移完成后生成 | 已迁入 `config.json` 的 `WindowRules` 节点，保留原文件备份 |

> 排查结束后建议把 `通用.DEBUG` 改回 `"0"`，避免日志持续写入。

## 4. 提交 GitHub Issue 的最小清单

提交到 [GitHub Issues](https://github.com/zedeeee/UCLC/issues) 时，请尽量附上以下信息，便于快速复现：

- [ ] **UCLC 版本**：设置 → 关于 / 托盘 `关于 UCLC`，或 Release 文件名（如 `v3.2.1`）
- [ ] **CATIA 版本与语言**：例如 CATIA V5-6R2017 中文版
- [ ] **运行方式**：便携编译版 `-exe.zip` / 脚本版 `-ahk.zip` / 源码运行；AutoHotkey 位数（32 / 64）
- [ ] **当前连接模式**：`Power-Input` / `COM 标准单实例` / `Bifrost`
- [ ] **复现步骤**：做了什么操作、期望结果、实际结果
- [ ] **相关日志**：`Ctrl + Alt + F12` 导出的 `stuck_trace.log`，或 `%TEMP%\uclc_edge_advisor.log`（如已开启 Debug）
- [ ] **诊断结果**：`测试连接` 输出、必要的 `Windows Spy` 窗口信息

::: warning 提交前请脱敏
日志与截图中可能包含你的**本机用户名、个人目录路径（如 `C:\Users\你的名字\...`）、公司 / 项目文件名**。上传前请手动删除或替换为占位符（如 `<用户名>`、`<路径>`），并避免附带含敏感信息的图纸或截图。
:::

## 相关页面

- [热点 FAQ](/troubleshooting/faq)
- [快捷键总表](/reference/shortcuts)
- [设置中心地图](/reference/settings-map)
- [进阶配置与维护工具](/reference/advanced-config)
- [首次运行与窗口识别](/getting-started/first-run-window-setup)
- [Bifrost 多实例配置](/features/bifrost-setup)
