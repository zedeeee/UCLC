# CATIA V5 `#32768` 菜单 Command ID 零注入直读方案与 C++ 移植规范

## 1. 背景与传统 UI 通道失效根因

实机 CATIA V5R27（`B27\win_b64`）证据（见 `test/context-menu-cmd-id` 报告）：CATIA 右键上下文菜单与顶部下拉菜单（Win32 类名 `#32768`）菜单项均为 **`MFT_OWNERDRAW`（`fType = 0x100`）**。

传统 UI 文本读取通道在自绘项上全部失效：

- `GetMenuStringW`：返回空串，自绘项没有 `MIIM_STRING` 文本存储。
- `GetMenuItemInfoW(MIIM_STRING)`：`dwTypeData` 不可用，不返回菜单标题。
- `oleacc\AccessibleObjectFromEvent`：返回 `0x80070057` 或空串。
- `AccessibleObjectFromPoint`：同样无法取得有效菜单名。

`#32768` 菜单项仅有三类字段可用：

- `wID`：动态命令槽号，每次菜单构建可能变化，**不是稳定的 CommandHeader ID**。
- `hSubMenu`：子菜单句柄，仅用于判定 `MF_POPUP` 与递归结构。
- `dwItemData`：并非 `l_CATDlgMenuItem*` 本身，而是 `&l_CATDlgMenuItem->_menuTitle`（菜单项为 `l_item + 0x200`，子菜单为 `l_submenu + 0x220`）；减去 `0x200` / `0x220`（或按 `dwItemData - offset` 反向锚定）即可还原 `l_item*`（`l_CATDlgMenuItem*`），是只读内存直读的入口。

排除进程注入路线：历史 `UCLC_Probe64.dll` Hook `CATCommandHeader::ExecuteCommand` 方案存在先写补丁后赋 `g_trampoline` 的竞态、缺少 `SuspendThread`、卸载期 `VirtualFree` 导致 UAF，以及 EDR 拦截风险，不予采用。

本方案采用**纯只读跨进程内存直读（仅 `PROCESS_VM_READ` + `ReadProcessMemory`）+ PE 导出表动态 ABI 自校准**，零注入、零写内存、零线程挂起；优先直接读取原生 `CATCommandHeader::GetID()`，失败时按三级降级反推。

## 2. CATIA V5 菜单对象实锤内存布局（B27 静态反汇编核验）

### 2.1 指针链总览

```text
HWND "#32768" (CATIA 菜单窗口)
  │  SendMessageTimeoutW(hwnd, MN_GETHMENU=0x01E1, ...) 或 GetMenuItemInfoW
  ▼
HMENU / MENUITEMINFO
  ├─ fType = MFT_OWNERDRAW (0x100) / MFT_OWNERDRAW | MFT_POPUP
  ├─ wID       = 动态命令槽号（不稳定，禁止作为 Command ID）
  ├─ hSubMenu  = 子菜单句柄（非空即 submenu，早退）
  └─ dwItemData ──► &l_item->_menuTitle = l_item + 0x200（submenu 为 l_submenu + 0x220）
        │  (dwItemData - 0x200 / 0x220 或反向锚定恢复 l_item*)
        ▼
     l_item* (DI0PANV2.dll)
        ├─ [+0x00] vtable ──► l_item_vtables / l_submenu_vtables 校验集
        ├─ [+0x200] CATUnicodeString _menuTitle  (l_CATDlgMenuItem / Check / Radio)
        └─ [+0x220] CATUnicodeString _menuTitle  (l_CATDlgSubMenu)

l_CATDialog (DI0PANV2.dll)
  ├─ [+0x38]  CATString        _name        (Starter CustomerName)
  ├─ [+0x70]  CATUnicodeString _title       (原始纯净标题，无 "\tCtrl+..." 与 "&")
  ├─ [+0x158] CATUnicodeString _help        (.Help / 状态栏)
  ├─ [+0x160] CATUnicodeString _short_help  (.ShortHelp)
  ├─ [+0x168] CATUnicodeString _long_help   (.LongHelp)
  └─ [+0x1A8] CATDialog*       _dialog
                     │
                     ▼  CATCommand::GetCallbackManager (JS0FM.dll: 0x62A0)
        [dialog + 0x20] cmd_data ──► [cmd_data + 0x28] cb_mgr (CATCallbackManager*)
                                             │
                                             ▼
                                [cb_mgr + 0x20] list
                                  ├─ [list + 0x00] ptrs   (entry*[])
                                  └─ [list + 0x08] count  (int32_t)
                                       │ entry[i]
                                       ├─ [+0x08] event name   (const char*, "Delete")
                                       ├─ [+0x18] subscriber   (CATBaseUnknown*)
                                       └─ [+0x28] clientData
                                             │ event == "Delete"
                                             ▼
                            subscriber = CATCmdStarterRep*
                              ├─ [+0x00] vtable ──► rep_vtables 校验集
                              ├─ [+0x40] CATDialog* _dialog == dialog（反向指针双校验）
                              └─ [+0x60] CATCommandHeader* _header
                                             │ CATCommandHeader::GetID (0x9D750)
                                             ▼
                                  [header + 0xF0] access* (CATCmdAccess*)
                                             │ CATCmdAccess::GetName (0xC89A0)
                                             ▼
                                  [access + 0x30] CATString _name
                                             │ CATString::CastToCharPtr (0x16DE20)
                                             ▼
                                  [CATString + 0x00] const char* ──► 原生 header_id（如 OpenInNewWnd）
```

```mermaid
flowchart TD
    HWND["#32768 HWND"] --> MI["MENUITEMINFO<br/>fType=0x100, dwItemData"]
    MI --> DW["dwItemData = l_item + 0x200<br/>submenu: l_submenu + 0x220<br/>(&_menuTitle)"]
    DW -->|"dwItemData - 0x200 / 0x220"| ITEM["l_item* / l_submenu*<br/>DI0PANV2.dll"]
    ITEM --> VTABLE["vtable 校验<br/>l_item_vtables / l_submenu_vtables"]
    ITEM --> DLG["l_CATDialog*<br/>+0x1A8 CATDialog* _dialog"]
    DLG --> CMD["[dialog+0x20] cmd_data<br/>[cmd_data+0x28] cb_mgr"]
    CMD --> LIST["[cb_mgr+0x20] list<br/>ptrs + count"]
    LIST --> ENTRY["entry<br/>+0x08 event, +0x18 subscriber, +0x28 clientData"]
    ENTRY --> REP["CATCmdStarterRep*<br/>vtable + +0x40 == dialog"]
    REP --> HDR["[rep+0x60] CATCommandHeader*"]
    HDR --> ACC["[header+0xF0] CATCmdAccess*"]
    ACC --> STR["[access+0x30] CATString<br/>+0x00 const char*"]
    STR --> ID["header_id = OpenInNewWnd 等原生 ID"]
```

### 2.2 `DI0PANV2.dll` 菜单项与对话框布局

菜单项构造与自绘数据：

- `?update@l_CATDlgMenuItem@@MEAAXK@Z`（`0x817B0`）调用 `ModifyMenuW(..., MF_OWNERDRAW=0x100, lpNewItem=r14)`，其中 `r14 = l_CATDlgMenuItem* + 0x200`，即 `CATUnicodeString _menuTitle`。
- `?update@l_CATDlgSubMenu@@MEAAXK@Z`（`0xBA620`）调用 `ModifyMenuW(..., MF_OWNERDRAW | MF_POPUP, lpNewItem=r14)`，其中 `r14 = l_CATDlgSubMenu* + 0x220`。
- `l_CATDlgCheckItem` / `l_CATDlgRadioItem` 继承 `l_CATDlgMenuItem`，共享 `+0x200` 布局。

| 对象 / 字段 | 偏移 | 类型 | 来源 / 说明 |
|---|---:|---|---|
| `l_CATDlgMenuItem::_menuTitle` | `+0x200` | `CATUnicodeString` | `?update@l_CATDlgMenuItem@@MEAAXK@Z` `0x817B0`；`lpNewItem` |
| `l_CATDlgSubMenu::_menuTitle` | `+0x220` | `CATUnicodeString` | `?update@l_CATDlgSubMenu@@MEAAXK@Z` `0xBA620`；`lpNewItem` |
| `l_CATDialog::_name` | `+0x38` | `CATString` | `?GetName@l_CATDialog@@QEAAAEAVCATString@@XZ` `0x43000`；Starter `CustomerName` |
| `l_CATDialog::_title` | `+0x70` | `CATUnicodeString` | `?GetTitle@l_CATDialog@@QEAAAEAVCATUnicodeString@@XZ` `0x43410`；原始纯净标题（不含 `\tCtrl+...` 与 `&`） |
| `l_CATDialog::_help` | `+0x158` | `CATUnicodeString` | `?GetHelp@l_CATDialog@@QEAAAEAVCATUnicodeString@@XZ` `0x42C80`；状态栏 `.Help` |
| `l_CATDialog::_short_help` | `+0x160` | `CATUnicodeString` | `?GetShortHelp@l_CATDialog@@QEAAAEAVCATUnicodeString@@XZ` `0x43330`；`.ShortHelp` |
| `l_CATDialog::_long_help` | `+0x168` | `CATUnicodeString` | `?GetLongHelp@l_CATDialog@@QEAAAEAVCATUnicodeString@@XZ` `0x42E80`；`.LongHelp` |
| `l_CATDialog::_dialog` | `+0x1A8` | `CATDialog*` | `?SendNotification@l_CATDialog@@AEAAXPEAVCATNotification@@@Z` `0x45B20` |

`DI0PANV2.dll` 导出 vtable 校验集（RVA）：

| 导出符号 | RVA | 用途 |
|---|---:|---|
| `??_7l_CATDlgPushItem@@6B@` | `0xD9C50` | 菜单项 vtable 校验 |
| `??_7l_CATDlgCheckItem@@6B@` | `0xD6190` | 勾选项 vtable 校验 |
| `??_7l_CATDlgRadioItem@@6B@` | `0xDA160` | 单选项 vtable 校验 |
| `??_7l_CATDlgMenuItem@@6B@` | `0xD5FE0` | 普通菜单项 vtable 校验 |
| `??_7l_CATDlgSubMenu@@6B@` | `0xDB8E0` | 子菜单 vtable 校验（早退/递归） |

### 2.3 `JS0GROUP.dll` 字符串与回调容器布局

| 对象 / 字段 | 偏移 / 取值 | 来源 / 说明 |
|---|---|---|
| `CATString` 字符指针 | `*(const char**)this`（`+0x00`） | `?CastToCharPtr@CATString@@QEBAQEADXZ` `0x16DE20` |
| `CATUnicodeString::rep` | `*(void**)this` | `rep` 基址 |
| `CATUnicodeString` 长度 | `len = *(int32_t*)(rep + 0x3C)` | `?GetLengthInChar@CATUnicodeString@@QEBAHXZ` `0x191B40` |
| `CATUnicodeString` 宽字符指针 | `wptr = *(const wchar_t**)(rep + 0x08)` | `?ConvertToWChar@CATUnicodeString@@QEBAXPEAG@Z` `0x191A80` |
| `CATCallbackManager` 列表 | `list = *(void**)(cb_mgr + 0x20)` | `?DispatchCallbacks@CATCallbackManager@@QEAAXPEBDPEAVCATNotification@@PEAX@Z` `0x133200` |
| 回调数组指针 | `ptrs = *(void***)(list + 0x00)` | `entry*[]` |
| 回调数量 | `count = *(int32_t*)(list + 0x08)` | 遍历上限见安全红线；B27 实测容器最多按 32 条截断 |
| `entry` 事件名 | `entry + 0x08` | `const char*`，匹配 `"Delete"` |
| `entry` 订阅者 | `entry + 0x18` | `CATBaseUnknown*`，即 `CATCmdStarterRep*` |
| `entry` clientData | `entry + 0x28` | 透传给回调的客户端数据 |

### 2.4 `JS0FM.dll` 回调管理器获取

- `CATCommand::GetCallbackManager`（`0x62A0`）：`cmd_data = *(void**)(dialog + 0x20)`；`cb_mgr = *(void**)(cmd_data + 0x28)`。其中 `dialog` 为 `CATDialog*`，可由 `l_CATDialog + 0x1A8` 的 `_dialog` 取得。

### 2.5 `CATApplicationFrame.dll` Rep 与 CommandHeader 布局

`CATCmdRep::SetMember`（`0xD27A0`）在 `dialog` 的 `CATCallbackManager` 中以 `subscriber = CATCmdStarterRep*` 注册 `"Delete"` 回调。`CATCmdStarterRepMenu` / `CATCmdCheckRepMenu` / `CATCmdRadioRepMenu` / `CATFrmActivateRep` 全部继承 `CATCmdStarterRep`（构造函数 `??0CATCmdStarterRep@@...` `0xD49F0`），共享布局：

| 对象 / 字段 | 偏移 | 类型 | 来源 / 说明 |
|---|---:|---|---|
| `CATCmdStarterRep::_dialog` | `+0x40` | `CATDialog*` | 与当前 `dialog` 交叉校验：`*(rep + 0x40) == dialog` |
| `CATCmdStarterRep::_header` | `+0x60` | `CATCommandHeader*` | `?SetDialog@CATCmdStarterRepMenu@@UEAAXPEAVCATDialog@@@Z` `0xD67F0` |
| `CATCommandHeader::access` | `+0xF0` | `CATCmdAccess*` | `CATCommandHeader::GetID` `0x9D750` |
| `CATCmdAccess::_name` | `+0x30` | `CATString` | `CATCmdAccess::GetName` `0xC89A0`；`CATString` 首字段 `+0x00` 即 ASCII Command Header ID |

`CATApplicationFrame.dll` 导出 Rep vtable 校验集（RVA）：

| 导出符号 | RVA |
|---|---:|
| `??_7CATCmdStarterRepMenu@@6B@` | `0x1BE6B0` |
| `??_7CATCmdCheckRepMenu@@6B@` | `0x1BC5A0` |
| `??_7CATCmdRadioRepMenu@@6B@` | `0x1BD4E0` |
| `??_7CATFrmActivateRep@@6B@` | `0x1AE920` |
| `??_7CATCmdStarterRep@@6B@` | `0x1AE710` |

`CATCommandHeader::GetID`（`0x9D750`）→ `access = *(void**)(header + 0xF0)` → `CATCmdAccess::GetName`（`0xC89A0`）返回 `&access->_name`（`+0x30`）→ `CATString`（`+0x00`）得到原生 ASCII Command Header ID，例如 `OpenInNewWnd`。

## 3. 跨版本自校准机制（R19–R34 防漂移）

- 动态模块基址枚举：`CreateToolhelp32Snapshot(TH32CS_SNAPMODULE)` 枚举目标 PID 模块列表，取得 `DI0PANV2.dll`、`JS0GROUP.dll`、`JS0FM.dll`、`CATApplicationFrame.dll` 运行时基址。
- 读取磁盘 PE32+ 导出表计算运行时 vtable 地址：解析目标模块磁盘映像的 PE32+ Export Directory，按导出名定位上述 vtable/函数 RVA，运行时地址 = 模块基址 + RVA；结果按 PID 缓存，CATIA 重启/模块重载后失效重建。
- 极短导出函数 x64 机器码微解码：对 getter/accessor 等短函数，按其机器码指令特征提取字段偏移，覆盖 B27 基准值；微解码失败时回退 B27 基准表并记入诊断结果 `warnings[]`。

| 导出函数（去修饰名） | B27 RVA | x64 指令特征 / 微解码锚点 | 解码目标字段 |
|---|---:|---|---|
| `CATString::CastToCharPtr` | `0x16DE20` | `mov rax, [rcx]`（`48 8B 01`） | `CATString` 字符指针 `+0x00` |
| `CATUnicodeString::GetLengthInChar` | `0x191B40` | `mov rax, [rcx]`；`mov eax, [rax+0x3C]`（`8B 40 3C`） | `rep + 0x3C` 长度 |
| `CATUnicodeString::ConvertToWChar` | `0x191A80` | `mov rax, [rcx]`；取 `[rax+0x08]` 宽字符指针 | `rep + 0x08` `wchar_t*` |
| `l_CATDialog::GetName` | `0x43000` | `lea rax, [rcx+0x38]`（`48 8D 41 38`） | `l_CATDialog + 0x38` `_name` |
| `l_CATDialog::GetTitle` | `0x43410` | `lea rax, [rcx+0x70]`（`48 8D 41 70`） | `l_CATDialog + 0x70` `_title` |
| `l_CATDialog::GetHelp` | `0x42C80` | `lea rax, [rcx+0x158]`（`48 8D 81 58 01 00 00`） | `l_CATDialog + 0x158` `_help` |
| `l_CATDialog::GetShortHelp` | `0x43330` | `lea rax, [rcx+0x160]` | `l_CATDialog + 0x160` `_short_help` |
| `l_CATDialog::GetLongHelp` | `0x42E80` | `lea rax, [rcx+0x168]` | `l_CATDialog + 0x168` `_long_help` |
| `l_CATDialog::SendNotification` | `0x45B20` | 读取 `[rcx+0x1A8]` | `l_CATDialog + 0x1A8` `_dialog` |
| `l_CATDlgMenuItem::update` | `0x817B0` | `lea r14, [this+0x200]`；`ModifyMenuW(..., 0x100, ..., r14)` | `l_item + 0x200` `_menuTitle` |
| `l_CATDlgSubMenu::update` | `0xBA620` | `lea r14, [this+0x220]`；`ModifyMenuW(..., 0x100\|MF_POPUP, ..., r14)` | `l_item + 0x220` `_menuTitle` |
| `CATCallbackManager::DispatchCallbacks` | `0x133200` | `[rcx+0x20]` → `[list+0x00]` / `[list+0x08]`；entry `+0x08/+0x18/+0x28` | `cb_mgr + 0x20`、`list + 0x00/0x08`、`entry + 0x08/0x18/0x28` |
| `CATCommand::GetCallbackManager` | `0x62A0` | `mov rax, [rcx+0x20]`；`mov rax, [rax+0x28]` | `dialog + 0x20` → `cmd_data + 0x28` |
| `CATCmdRep::SetMember` | `0xD27A0` | `"Delete"` 事件注册路径；`subscriber = rep` | 回调 `entry` 事件名 `"Delete"` 与订阅者校验 |
| `CATCmdStarterRep` 构造 / `CATCmdStarterRepMenu::SetDialog` | `0xD49F0` / `0xD67F0` | 写入 `_dialog` 并访问 `_header` | `rep + 0x40` `_dialog`、`rep + 0x60` `_header` |
| `CATCommandHeader::GetID` | `0x9D750` | `mov rax, [rcx+0xF0]`；调用 `CATCmdAccess::GetName` | `header + 0xF0` `access` |
| `CATCmdAccess::GetName` | `0xC89A0` | `lea rax, [rcx+0x30]` | `access + 0x30` `_name` |

- `dwItemData -> l_item` vtable 反向锚定：主偏移（`+0x200` / `+0x220`）未命中或 vtable 校验失败时，对 `offset in [0x180..0x280]` 按 8 字节步长计算候选基址 `cand = dwItemData - offset`，读取 `*(void**)cand` 校验是否命中 `l_item_vtables` / `l_submenu_vtables`（及对应模块导出 vtable RVA）；命中后缓存该 `(module, class) -> offset` 偏移。
- 未知订阅者诊断：对回调列表中未命中 `rep_vtables` 的订阅者，读取其 vtable 指针，反查所在模块与最近导出符号名（按导出表 RVA 排序取最近符号），写入结果 `subscribers[]`，用于持续摸排非 `CATCommandHeader` 右键菜单盲区。

## 4. 三级降级状态机与安全红线

```mermaid
stateDiagram-v2
    [*] --> Classify
    Classify --> EarlyExit: separator / submenu
    Classify --> Tier0: owner-draw 菜单项
    Tier0 --> Done: 直读 header_id 成功
    Tier0 --> Tier1: 指针/vtable/回调链未命中
    Tier0 --> Tier2: OpenProcess(PROCESS_VM_READ) 返回 ERROR_ACCESS_DENIED
    Tier1 --> Done: catalog.db 联合反查命中
    Tier1 --> Tier2: 反查未命中或 catalog.db 不可用
    Tier2 --> Done: UI 通道取得标签
    EarlyExit --> [*]
    Done --> [*]
```

```text
[menu item]
   │
   ├─ MFT_SEPARATOR / hSubMenu != NULL ──► separator / submenu 早退
   │
   ├─ Tier 0: tier0_direct_id
   │     直读原生 header_id（CATCommandHeader::GetID）
   │     即使自定义命令/第三方插件 ID 不在 Catalog DB 中也原样保留
   │
   ├─ Tier 1: tier1_mem_meta
   │     直读 Title / Help / ShortHelp / StarterName
   │     联合反查 SQLite catalog.db（预留 cso_type 权重槽）
   │
   └─ Tier 2: tier2_ui
         OpenProcess(PROCESS_VM_READ) 返回 ERROR_ACCESS_DENIED（提权 CATIA）
         退化：GetMenuStringW / 安全 MSAA / 主框 msctls_statusbar32
         跨进程安全 WM_GETTEXT
```

| 层级 | 标识 | 触发条件 | 数据来源 | 输出语义 |
|---|---|---|---|---|
| 早退 | `separator` / `submenu` | `fType & MFT_SEPARATOR`，或 `hSubMenu` 非空 / 子菜单 vtable | Win32 菜单结构 | 不作为命令捕获；submenu 供子菜单递归或跳过 |
| Tier 0 | `tier0_direct_id` | 内存直读可用且完整对象链校验通过 | `rep + 0x60 -> header + 0xF0 -> access + 0x30 -> CATString + 0x00` | 原生 ASCII `header_id`；不要求存在于 `catalog.db`，未知/第三方 ID 原样保留 |
| Tier 1 | `tier1_mem_meta` | Tier 0 失败但只读内存仍可用 | `l_CATDialog` 的 `_title`(`+0x70`)、`_help`(`+0x158`)、`_short_help`(`+0x160`)、`_name`（StarterName，`+0x38`） | 联合反查 SQLite `catalog.db`；评分预留 `cso_type` 权重槽 |
| Tier 2 | `tier2_ui` | `OpenProcess(PROCESS_VM_READ)` 返回 `ERROR_ACCESS_DENIED`（提权 CATIA），或内存通道不可用 | `GetMenuStringW` / 安全 MSAA / 主框 `msctls_statusbar32` 的跨进程安全 `WM_GETTEXT` | 仅 UI 标签与置信度较低的反查结果 |

安全红线清单：

- 进程句柄仅申请 `PROCESS_VM_READ`，只调用 `ReadProcessMemory`；严禁 `PROCESS_VM_WRITE`、`PROCESS_VM_OPERATION`、`VirtualAllocEx`、`WriteProcessMemory`、`CreateRemoteThread`。
- 所有跨进程指针先做区间校验：模块范围/内存可读性/对齐校验，拒绝空指针、内核地址回绕与非可读区；读取前校验对象尺寸与字段范围。
- 遍历上限：回调数组最多遍历 32 条（`count = min(count, 32)`）；所有跨进程字符串读取上限 512 字符，超长截断并告警。
- 双校验：`l_item` / `rep` 的 vtable 必须命中导出表计算出的 vtable 校验集；`subscriber` 必须满足 `*(rep + 0x40) == dialog` 反向指针一致。
- 低级鼠键钩子零阻塞直透传：不得吞键、不得延迟透传、回调内不做阻塞 I/O 或跨进程内存读取。
- 严禁跨进程发送非封送的 `SB_GETTEXTW`（`WM_USER + 0x0D`）至 CATIA 状态栏，防止缓冲区指针在目标进程无效导致 CATIA 崩溃；只允许 `WM_GETTEXT` 等封装安全的跨进程消息。

## 5. Python 原型模块清单与使用方式（Git 分支 `test/catia-menu-direct-id`）

`test/catia-menu-direct-id` 是 Git 分支名，不是目录前缀；路径均相对于该分支根目录。模块清单与职责：

| 路径 | 职责 |
|---|---|
| `scripts/catia_menu_id/__init__.py` | 包初始化与公共导出：Tier 常量、数据结构、入口函数 |
| `scripts/catia_menu_id/pe_abi.py` | PE32+ Export Directory 解析、模块基址与运行时 vtable/函数地址计算、x64 短函数微解码规则表、B27 基准偏移表、`warnings[]` 记录、按 PID ABI 缓存 |
| `scripts/catia_menu_id/win32_mem.py` | `OpenProcess(PROCESS_VM_READ)`、`ReadProcessMemory` 安全封装、指针区间校验、`CATString`/`CATUnicodeString` 读取、512 字符上限、错误码分类（`ERROR_ACCESS_DENIED` 判定） |
| `scripts/catia_menu_id/menu_chain.py` | `#32768` HMENU/MENUITEMINFO 枚举、separator/submenu 早退、`dwItemData - offset -> l_item` vtable 反向锚定（`offset in [0x180..0x280]`，步长 8 校验 `l_item_vtables`/`l_submenu_vtables`）、`l_CATDialog -> callback manager -> rep -> header -> header_id` 主链与 `subscribers[]` 未知订阅者符号诊断 |
| `scripts/catia_menu_id/catalog_fallback.py` | Tier 1：用 `Title`/`Help`/`ShortHelp`/`StarterName` 联合反查 SQLite `catalog.db`（预留 `cso_type` 权重槽）；Tier 2：`GetMenuStringW`、安全 MSAA、`msctls_statusbar32` `WM_GETTEXT` 回退 |
| `scripts/catia_menu_id/hook_monitor.py` | 低级鼠键钩子监听与诊断：零阻塞直透传，监听右键菜单弹出时机，锁定 `menu_source`（右键上下文菜单 vs 顶部下拉菜单），不写目标进程内存 |
| `scripts/catia_menu_id/cli.py` | CLI 与诊断输出：`--check` 自检、默认实时监控输出、`--gui` 图形诊断视图，输出 `tier`/`header_id`/`title`/`help`/`warnings`/`subscribers[]` |
| `scripts/catia_menu_direct_id.py` | 原型可执行入口：加载 `catia_menu_id.cli` 并转发参数 |
| `tests/unit/test_catia_menu_direct_id.py` | 离线单元测试：PE 导出解析、微解码规则/回退、内存读取与指针区间校验、vtable 反向锚定、三级降级状态机、`catalog.db` 联合反查与 `subscribers[]` 诊断 |

运行方式：

```bash
# 离线环境与 ABI 自检
python scripts/catia_menu_direct_id.py --check

# 实时 CLI（对当前 CATIA 进程/hover 菜单项执行只读直读与降级）
python scripts/catia_menu_direct_id.py

# 图形诊断视图
python scripts/catia_menu_direct_id.py --gui

# 离线单元测试
python -m unittest tests/unit/test_catia_menu_direct_id.py -v
```

## 6. 未来集成至 `native/core` (C++) 与 AHK Shell 的 1:1 移植清单

### 6.1 Python 模块到 C++ 目标文件映射

| Python 原型模块 | C++ 目标位置 | 移植要求 |
|---|---|---|
| `pe_abi.py` | `native/core/src/catia/menu_inspector.hpp` / `native/core/src/catia/menu_inspector.cpp` | PE32+ 导出解析、`Toolhelp32` 模块枚举、运行时地址计算、x64 微解码规则表、B27 基准回退、按 PID 缓存、`warnings[]` |
| `win32_mem.py` | `native/core/src/catia/menu_inspector.hpp` / `native/core/src/catia/menu_inspector.cpp` | RAII 进程句柄（仅 `PROCESS_VM_READ`）、`ReadProcessMemory` 模板读取、指针区间校验、`CATString`/`CATUnicodeString` 读取、512 字符上限、`ERROR_ACCESS_DENIED` 识别 |
| `menu_chain.py` | `native/core/src/catia/menu_inspector.hpp` / `native/core/src/catia/menu_inspector.cpp` | `#32768` 菜单枚举、separator/submenu 早退、`dwItemData` 锚定与 `dwItemData - offset`（`offset in [0x180..0x280]`，步长 8）回扫、回调链与双校验、`subscribers[]` 未知订阅者诊断 |
| `catalog_fallback.py` | `native/core/src/catia/menu_inspector.cpp` + `native/core/src/catia/command_catalog.cpp` | Tier 1 联合反查 SQLite `catalog.db`（`title` / `help` / `short_help` / StarterName，`cso_type` 权重槽）；Tier 2 UI 回退（`GetMenuStringW`、安全 MSAA、主框 `msctls_statusbar32` `WM_GETTEXT`） |
| `hook_monitor.py` | `src/shell/CommandCaptureHook.ahk` | 低级鼠键钩子零阻塞直透传，`~*RButton` 锁定 `menu_source` |
| `cli.py` / `catia_menu_direct_id.py` | `catia.inspect_menu_item` RPC（`native/core/src/catia/menu_inspector.cpp` 注册，`native/core/src/main.cpp` 接入 dispatcher） | 暴露只读检查入口，返回完整 `tier`/`header_id`/元数据/诊断字段 |

`catia.inspect_menu_item` RPC 契约建议：

- 请求：`pid`、`hwnd`（`#32768` 菜单窗口）、`item_index` 或 `item_id`、`menu_source`（`context` / `dropdown`）、`workbench_id?`。
- 响应：`ok`、`tier`（`separator` / `submenu` / `tier0_direct_id` / `tier1_mem_meta` / `tier2_ui`）、`header_id`、`title`、`help`、`short_help`、`starter_name`、`confidence`、`evidence_sources`、`warnings[]`、`subscribers[]`、`abi` 校准摘要（模块基址/RVA 命中或 B27 回退标记）。

### 6.2 `CommandCaptureEngine` 直通原生 `header_id`

目标文件：`native/core/src/catia/command_capture.hpp`、`native/core/src/catia/command_capture.cpp`。

- `CaptureSignal` 新增直通 `header_id` 字段与 `menu_source`（右键上下文 / 顶部下拉），`capture.ingest_signal` JSON 解析同步接受这些字段。
- `PendingCandidate` 新增 `has_direct_header_id` / `direct_header_id`（及可选菜单元数据）；`IngestSignal` 的 `MenuItem` 分支接收直读结果并锁定待定候选。
- `FinalizePendingLocked()` 新增最高优先级直通分支：存在 `direct_header_id` 时直接写入 `CapturedCommandEvent.header_id`，设置 `primary_source = "menu_header_id"`、`confidence = 0.99`、`evidence_sources` 含 `"menu_header_id"` 及实际附加证据；不要求 `lookup_` 命中，绕过现有 `lookup_` 未命中时丢弃未知 `header_id` 的缺陷。
- `lookup_` 仍可用于补充 `title_zh` / `title_en` / `workbench_id`，但仅作为增益，不回退或清空直通的 `header_id`；`IsDuplicateLocked` 优先按 `header_id` 去重。

### 6.3 `CommandCatalog` 补齐 `.Help` 列与联合消歧

目标文件：`native/core/src/catia/command_catalog.hpp`、`native/core/src/catia/command_catalog.cpp`。

- `commands` 表新增独立的 `.Help` 列（`help_en` / `help_zh`，按需包含 `.LongHelp` 独立语义），不再将 `.Help` / `.LongHelp` 覆盖或并入 `short_help_en` / `short_help_zh`；同步提升 `kSchemaVersion` 并加入迁移检测。
- `CommandRecord`、`kCommandSelectCols`、`ReadCommandRow`、`kInsertCommandSql`、FTS 索引与扫描聚合逻辑补齐独立 help 字段；保留 `.ShortHelp` 与 `.Help` 的区分。
- 检索与 Tier 1 反查增加 `(title + help)` 联合消歧分：标题与帮助文本联合匹配加权，`cso_type` 预留权重槽位，用于压低声望相近命令的歧义。

### 6.4 AHK Shell 接入点

目标文件：`src/shell/CommandCaptureHook.ahk`（必要时配套 `src/shell/CatiaIntelClient.ahk`）。

- `Start()` 注册 `~*RButton`（与现有 `~*LButton` / `~*Enter` 同级，`Stop()` 对称注销），记录 `_rbutton_registered` 并在 `Stop()` 兜底释放；低级鼠键钩子零阻塞直透传。
- 右键触发时锁定 `menu_source`（右键上下文菜单标记为 `context`，顶部下拉/弹出菜单按菜单窗口归属标记为 `dropdown`），在菜单项选择/焦点事件中调用 `intel.InspectMenuItem(...)`（对应 `catia.inspect_menu_item`），将返回的 `header_id`、`menu_source`、`tier` 随 `menu_item` 信号发送至 `CommandCaptureSampler` / `CommandCaptureEngine`。
- 保留安全 `oleacc` 回退链：优先 `MN_GETHMENU`（`0x01E1`）+ `GetMenuStringW`，其次仅使用安全 `IDispatch` 方式的 `AccessibleObjectFromEvent` / `AccessibleObjectFromPoint`，严禁原始 vtable `ComCall` + `VARIANT` 缓冲区调用；Tier 2 状态栏回退只允许主框 `msctls_statusbar32` 的 `WM_GETTEXT`，严禁跨进程 `SB_GETTEXTW`。
