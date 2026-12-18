# Daybook 技术设计（macOS + Windows）

> 架构决策：Rust 共享核心 + 各平台原生界面（macOS：SwiftUI + AppKit；Windows：WinUI 3）。2026-12-18 确定。

## 1. 技术路线

**Rust 共享核心 + 各平台原生界面**：业务逻辑只写一份，界面在每个平台上都用系统自己的框架，以获得和系统完全一致的手感（滚动、文字选择、输入法、右键菜单、读屏、窗口材质）。

| 层 | macOS | Windows | 说明 |
|---|---|---|---|
| 界面 | Swift · SwiftUI + AppKit | C# · WinUI 3（Windows App SDK） | 各自原生；列表、拖拽等关键控件用平台最成熟的组件 |
| 绑定 | UniFFI 生成 Swift 接口 | UniFFI 的 C# 绑定生成器（备选：C ABI + P/Invoke） | 界面层像调用本地库一样调用核心 |
| 核心 | Rust 库（`core/`） | 同一份 | 数据、视图规则、重复规则、撤销、提醒排期、搜索、同步 |
| 存储 | SQLite（rusqlite，WAL，FTS5） | 同一份 | 一个本地文件，离线可用 |

**交付顺序**：先做 macOS（M0–M3），Mac 版稳定后再做 Windows 界面。Windows 版复用核心，不改核心接口。

**整个应用在用户电脑本地运行，V1 没有任何服务器。** 核心层是编译进应用的库，不是网络服务；界面调用核心是进程内的函数调用。

## 2. 架构

```text
┌──── macOS 界面（Swift） ────┐        ┌──── Windows 界面（C#） ─────┐
│ SwiftUI 外壳：侧边栏、弹窗   │        │ WinUI 3：侧边栏、弹窗        │
│ AppKit：任务列表 NSTableView │        │ ListView / ItemsRepeater     │
│ NSPanel：快速添加            │        │ 置顶小窗：快速添加           │
│ 平台服务：通知、全局快捷键、  │        │ 平台服务：Toast、全局快捷键、 │
│ 菜单栏、EventKit、Spotlight  │        │ 托盘、Graph 日历、Windows 搜索│
└──────────────┬──────────────┘        └──────────────┬──────────────┘
               │ UniFFI 生成的 Swift 接口               │ C# 绑定
               │ 调用：core.complete(ids)               │
               │ 回调：onChanged(ChangeSet)             │
               ▼                                        ▼
┌──────────────────────────── Rust Core（core/）────────────────────────────┐
│ CommandBus ── 每个写命令：校验 → 事务 → 写 undo 记录 → 发出变更通知        │
│ ViewQuery  RepeatEngine  SearchSvc  ReminderPlanner  NlpDate  Importer    │
│ DayClock（界面层转交系统的唤醒、时区、跨零点事件 → 发出 day-changed）     │
├───────────────────────────────────────────────────────────────────────────┤
│ Repository（rusqlite）                                                    │
└───────────────┬───────────────────────────────────────────────────────────┘
                ▼
         daybook.db（WAL）+ backups/
```

要点：
1. **核心是唯一的数据来源**。界面层只持有视图结果的缓存；核心通过回调发出 `ChangeSet`（受影响的任务 ID 和视图），界面据此刷新。同一进程里的多个窗口都订阅这个回调，自动保持一致。
2. **所有写操作走 CommandBus**，统一实现事务、撤销和变更通知。界面层不直接写库。
3. **视图是查询，不是存储**。没有 `refresh_today()` 这类物化步骤；DayClock 只负责在日期变化时通知界面重查。
4. **平台能力放在界面层，核心保持纯粹**。凡是要调用系统 API 的能力（通知、全局快捷键、日历读取、钥匙串），都由各平台的 Swift / C# 代码实现。核心只负责"算出该做什么"，比如 ReminderPlanner 算出未来要预约哪些通知，由界面层交给系统执行。这样核心可以在任何机器上做单元测试。
5. **核心接口（UDL / proc-macro 导出）是两个界面的唯一契约**，变更时两端在同一个提交里同步。

## 3. 数据模型

ID 统一为 UUIDv7 文本（有序、可同步）。日期型字段为 `TEXT 'YYYY-MM-DD'`（本地日历日）；时间点字段为 UTC 毫秒整数。

```sql
CREATE TABLE areas (
  id TEXT PRIMARY KEY, title TEXT NOT NULL,
  sort_order REAL NOT NULL, collapsed INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, deleted_at INTEGER
);

-- 任务与项目共用一张表：二者字段几乎相同（When/Deadline/备注/标签/重复）
CREATE TABLE items (
  id TEXT PRIMARY KEY,
  kind TEXT NOT NULL CHECK (kind IN ('todo','project')),
  title TEXT NOT NULL, notes TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','completed','canceled')),
  -- 容器：todo 可属于 project 或 area（二选一）；project 只能属于 area
  project_id TEXT REFERENCES items(id),
  heading_id TEXT REFERENCES headings(id),
  area_id TEXT REFERENCES areas(id),
  -- When
  start_bucket TEXT NOT NULL DEFAULT 'inbox' CHECK (start_bucket IN ('inbox','anytime','someday','dated')),
  start_date TEXT,                 -- 仅 bucket='dated' 时非空
  evening INTEGER NOT NULL DEFAULT 0,
  reminder_time TEXT,              -- 'HH:MM'，需 start_date 非空
  deadline TEXT,
  -- 排序
  sort_order REAL NOT NULL,        -- 容器内顺序
  today_order REAL,                -- 今天视图独立顺序
  -- 重复
  repeat_rule_id TEXT REFERENCES repeat_rules(id),
  completed_at INTEGER, trashed_at INTEGER,
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
  deleted_at INTEGER,              -- 墓碑（彻底删除），为同步保留
  CHECK (NOT (project_id IS NOT NULL AND area_id IS NOT NULL)),
  CHECK (kind = 'todo' OR project_id IS NULL),
  CHECK ((start_bucket = 'dated') = (start_date IS NOT NULL)),
  CHECK (reminder_time IS NULL OR start_date IS NOT NULL)
);

CREATE TABLE headings (
  id TEXT PRIMARY KEY, project_id TEXT NOT NULL REFERENCES items(id),
  title TEXT NOT NULL, sort_order REAL NOT NULL, archived_at INTEGER,
  updated_at INTEGER NOT NULL, deleted_at INTEGER
);

CREATE TABLE checklist_items (
  id TEXT PRIMARY KEY, item_id TEXT NOT NULL REFERENCES items(id),
  title TEXT NOT NULL, done INTEGER NOT NULL DEFAULT 0, sort_order REAL NOT NULL,
  updated_at INTEGER NOT NULL, deleted_at INTEGER
);

CREATE TABLE tags (
  id TEXT PRIMARY KEY, title TEXT NOT NULL UNIQUE, parent_id TEXT REFERENCES tags(id),
  shortcut TEXT, sort_order REAL NOT NULL, updated_at INTEGER NOT NULL, deleted_at INTEGER
);
CREATE TABLE item_tags (item_id TEXT NOT NULL, tag_id TEXT NOT NULL, PRIMARY KEY (item_id, tag_id));

-- 重复规则作为"模板"：模板本身不显示，按规则生成实例
CREATE TABLE repeat_rules (
  id TEXT PRIMARY KEY,
  template_item_id TEXT NOT NULL REFERENCES items(id),
  mode TEXT NOT NULL CHECK (mode IN ('schedule','after_completion')),
  rrule TEXT NOT NULL,             -- RFC 5545 子集，如 FREQ=WEEKLY;BYDAY=MO
  anchor_date TEXT NOT NULL,       -- 规则起点（本地日期）
  deadline_offset_days INTEGER,    -- 实例截止日 = 实例 When + N 天
  reminder_time TEXT,
  until_date TEXT, remaining_count INTEGER,
  next_date TEXT,                  -- 下一个待生成实例的日期
  updated_at INTEGER NOT NULL, deleted_at INTEGER
);

CREATE TABLE undo_log (           -- 仅本次运行有效，启动时清空
  seq INTEGER PRIMARY KEY AUTOINCREMENT, group_id TEXT NOT NULL,
  label TEXT NOT NULL, inverse_ops TEXT NOT NULL  -- JSON：逆操作
);

-- 外部来源映射：防重复导入、回跳原始链接、双向同步依据
CREATE TABLE external_links (
  item_id TEXT NOT NULL REFERENCES items(id),
  source TEXT NOT NULL,            -- 'jira' | 'github' | ...
  account_id TEXT NOT NULL,        -- 同一来源可配置多个账号/站点
  external_id TEXT NOT NULL,       -- 如 EDT-142
  url TEXT NOT NULL,
  remote_updated_at INTEGER,       -- 远端最后修改时间，用于增量与冲突判断
  etag TEXT, last_synced_at INTEGER,
  PRIMARY KEY (source, account_id, external_id)
);
CREATE TABLE connector_accounts (
  id TEXT PRIMARY KEY, source TEXT NOT NULL, display_name TEXT NOT NULL,
  config TEXT NOT NULL,            -- JSON：站点、JQL、目标列表、完成状态映射；凭据存系统钥匙串，不入库
  enabled INTEGER NOT NULL DEFAULT 1, last_run_at INTEGER, last_error TEXT
);

CREATE VIRTUAL TABLE items_fts USING fts5(title, notes, content='items', tokenize='trigram');
```

索引：`(status, trashed_at, start_bucket, start_date)`、`(status, deadline)`、`(project_id, sort_order)`、`(area_id, sort_order)`、`(completed_at)`。

排序值用 REAL 分数插值（插在 a、b 之间取 (a+b)/2），精度不足时整列重排。

## 4. 关键流程

### 4.1 视图查询
以今天视图为例（`:today` 为本地日期字符串）：
```sql
SELECT * FROM items
WHERE kind='todo' AND trashed_at IS NULL AND deleted_at IS NULL
  AND (status='open' OR (status!='open' AND completed_at >= :today_start_utc))
  AND ((start_bucket='dated' AND start_date <= :today) OR deadline <= :today)
ORDER BY evening, today_order IS NULL, today_order, sort_order;
```
完成的任务当天仍显示（划线），次日自然落出。父项目处于某天/已完成时，其子任务不进入今天。

### 4.2 DayClock
核心每分钟检查本地日期；界面层监听系统唤醒（macOS `NSWorkspaceDidWakeNotification`，Windows `PowerManager` / `WM_POWERBROADCAST`）与时区变化，并转交给核心。日期改变时：
1. RepeatEngine 生成到今天为止应生成的 `schedule` 模式实例。
2. 发出 `day-changed`，界面层刷新全部视图。

系统事件（唤醒、时区变化）由界面层监听后调用 `core.notify_system_event()` 转交给核心，核心本身不直接依赖系统 API。

### 4.3 重复任务
- **schedule**：DayClock 或启动时，对 `next_date <= today` 的规则复制模板生成实例（When=next_date），推进 `next_date`。离线很久后启动只生成最近一个未来实例 + 今天的实例，不补生成历史。
- **after_completion**：实例完成时，以完成日为起点计算下一个日期，生成新实例。
- 计划视图对 schedule 规则在内存中展开未来 N 个虚拟实例显示，不写库。
- 日期运算用 `chrono` 本地日期：按月规则遇到不存在的日期（2 月 30 日）取当月最后一天；"每月最后一天"用 `BYMONTHDAY=-1`。

### 4.4 撤销
每个写命令在同一事务内写入 `undo_log` 的逆操作；批量与拖拽共用一个 `group_id`。撤销 = 在新事务中执行逆操作并广播变更。重做栈在新写入时清空。

### 4.5 快速添加
- macOS 用启动时预先创建的 `NSPanel`（非激活浮动面板），全局快捷键只做显示和聚焦，不切换当前应用；Windows 用预先创建的置顶小窗。目标 100ms 内可输入。
- 每次输入都调用核心的 `NlpDate.parse()`，高亮识别出的日期片段；回车调用 `create_todo`，核心发出变更通知，主窗口自动刷新。

### 4.6 提醒
- 设置或修改 `reminder_time` 后，核心的 ReminderPlanner 算出需要新增和取消的预约，界面层的平台代码把它们**预约**给操作系统（应用退出也能触发），并记录系统通知 ID 以便取消：
  - macOS：`UNUserNotificationCenter` + `UNCalendarNotificationTrigger`
  - Windows：`ToastNotificationManager` + `ScheduledToastNotification`（需注册 AUMID，MSI 安装时写入开始菜单快捷方式）
- 点击通知通过 deep link `daybook://item/<id>` 唤起应用并定位。
- 系统预约有数量上限（macOS 64 条），只预约未来 14 天内最近的 50 条，DayClock 每日补充。

### 4.7 搜索
FTS5 trigram 分词支持中文子串，但查询需 ≥3 字符；1–2 字符时退回 `title LIKE '%q%'`（1 万行内可接受）。结果按"标题命中 > 备注命中"、再按未完成优先排序。

### 4.8 重复规则计算
- `rrule` 只用 RFC 5545 子集：`FREQ=DAILY|WEEKLY|MONTHLY|YEARLY`、`INTERVAL`、`BYDAY`（周/每月第 N 个星期几）、`BYMONTHDAY`（含 -1）、`UNTIL`、`COUNT`。
- 每周且 INTERVAL>1：以 `anchor_date` 所在周为第 0 周，只在 `周序号 % INTERVAL == 0` 的周取 `BYDAY`。
- 每月第 N 天不存在时落到当月最后一天，但**不改变规则**（3 月仍回到 31 日）。
- 每年 2 月 29 日在非闰年落到 2 月 28 日。
- 原型 `docs/prototype.html` 的 `rpNext()` 是这套规则的参考实现，Rust 实现的单元测试用例与之对齐。

### 4.9 计划视图改期与分组标题
- 计划视图的拖放目标是"日期"或"月份"，界面层调用 `reschedule(ids, date)` 命令，与 Jump Start 共用一个命令和一个撤销组。
- 分组标题整组移动只改 `headings.sort_order`，组内任务的 `sort_order` 不变。
- 归档分组写 `headings.archived_at`。项目视图默认不查询已归档分组下的任务；"已归档的分组"一栏只显示数量，展开时再加载。
- 分组标题转换为项目：在同一事务内新建 `items(kind='project')`，把任务的 `project_id` 改到新项目并清空 `heading_id`，然后删除原分组。

### 4.10 多窗口（V1.1）
- 所有窗口在同一个进程里，各自订阅核心的变更回调（§2 第 1 点），所以不需要窗口之间直接通信。
- 跨窗口拖动：拖动开始时把任务 ID 写进系统拖放数据（macOS `NSPasteboard` 自定义类型 `app.daybook.ids`，Windows `DataPackage` 自定义格式），放下的窗口调用 `move` 命令。
- 窗口布局（打开的列表、位置、大小）存到 `window_state` 表，重启时恢复。

### 4.11 备注 Markdown（V1.1）
- `items.notes` 仍存纯文本 Markdown，同步和导出不受影响。
- macOS 用 `NSTextView` + TextKit 2 做"边写边渲染"（按 Markdown 语法设置文字属性），不分编辑模式和预览模式；Windows 用 `RichEditBox` 实现同样的效果。Markdown 解析放在核心里（`pulldown-cmark`），两端共用。
- 粘贴带列表符号的内容转为清单项，这一步在 Markdown 解析之前完成（ui-design.md §5.19）。

## 5. 跨平台适配

| 方面 | macOS | Windows |
|---|---|---|
| 最低系统 | macOS 13 | Windows 10 21H2（WinUI 3 / Windows App SDK） |
| 窗口 | 全尺寸内容视图，红绿灯放在侧边栏顶部；侧边栏用 `NSVisualEffectView` | 扩展到标题栏，右上角保留系统按钮区（支持 Snap Layouts）；侧边栏用 Mica |
| 任务列表 | `NSTableView`（经 `NSViewRepresentable` 嵌入 SwiftUI），原生拖拽、多选、键盘导航 | `ListView`，大数据量时改用 `ItemsRepeater` |
| 快捷键 | Cmd | Ctrl；Alt 组合避开系统保留键（ui-design.md §7） |
| 全局快捷键 | ⌃Space，Carbon `RegisterEventHotKey` | Alt+Shift+Space，`RegisterHotKey` |
| 通知 | `UNUserNotificationCenter` | `ToastNotificationManager` + AUMID |
| 菜单栏 / 托盘 | `NSStatusItem`（可选） | 托盘图标（关闭窗口 = 最小化到托盘，可配置） |
| 签名 | Developer ID + notarytool + stapler | Authenticode（EV 或 Azure Trusted Signing），MSIX 或 MSI |
| 更新 | Sparkle 2（EdDSA 签名） | MSIX 自动更新，或 Velopack |
| 数据位置 | `~/Library/Application Support/Daybook/` | `%APPDATA%\Daybook\` |

## 6. 仓库结构

两个平台放在同一个仓库，核心接口一变，两端可以在同一个提交里一起改。

```text
core/                    Rust 工作区
  daybook-core/          领域模型、CommandBus、ViewQuery、RepeatEngine、NlpDate……
  daybook-ffi/           UniFFI 导出层，只做类型转换，不放业务逻辑
  daybook-cli/           命令行工具（§9.1），与应用共用核心
apps/
  macos/                 Xcode 工程
    Daybook/             SwiftUI App、各视图、组件
    DaybookList/         基于 NSTableView 的任务列表
    Platform/            通知、全局快捷键、EventKit、Spotlight
    Generated/           UniFFI 生成的 Swift 代码（构建时生成，不提交）
  windows/               Visual Studio 解决方案（Mac 版稳定后再建）
docs/
scripts/                 构建核心、生成绑定、打包
```

macOS 构建：`cargo build` 为 arm64 和 x86_64 分别编译，合并成 XCFramework，并运行 `uniffi-bindgen` 生成 Swift 代码；Xcode 工程把这一步作为构建前脚本执行。

自然语言日期解析（`NlpDate`）放在核心里，快速添加和 Jump Start 两个平台共用。原型 `prototype.html` 里的 `nlp()` 是它的参考实现。

## 7. 测试策略
1. **Rust 单元测试**：视图查询（注入固定的"今天"）、重复规则边界（月底、闰年、夏令时切换日）、撤销逆操作、自然语言日期解析。
2. **属性测试**（proptest）：随机命令序列 → 撤销全部 → 数据库与初始状态一致。
3. **绑定测试**：在 Swift 侧（XCTest）调用 UniFFI 接口，跑一组核心冒烟用例，确保类型转换和回调正确。
4. **界面测试**：macOS 用 XCUITest，Windows 用 WinAppDriver（或 Appium），各跑冒烟用例。
5. **性能基准**：1 万任务种子库，CI 记录冷启动、视图查询、搜索耗时。

## 8. 需求映射

| 需求 | 实现 |
|---|---|
| T01 | §3 数据模型 + migrations |
| T02, T04–T06, T11 | ViewQuery + DayClock |
| T03, T07, T09, T15, T16 | TaskSvc / ProjectSvc + CommandBus |
| T08 | sort_order / today_order + 平台原生拖放（NSTableView / ListView） |
| T10 | CommandBus + undo_log |
| T12 | §5 签名与更新 + GitHub Actions 矩阵 |
| T13 | 平台菜单与快捷键（macOS 主菜单 / Windows KeyboardAccelerator）+ 焦点管理 |
| T14 | RepeatEngine |
| T17 | ReminderPlanner（核心）+ 平台通知预约（界面层） |
| T18, T19 | 快速添加面板（NSPanel / 置顶窗口）+ NlpDate（核心） |
| T20 | SearchSvc + FTS5 trigram |
| T21–T22 | ViewQuery（Trash/Logbook） |
| T23 | 主题 token + 字号档位 |
| T24 | Export/Import 命令 |
| T25 | §9.1 外部入口 |
| T26 | 界面层粘贴处理 → `create_todos` 批量命令（单个 undo 组） |
| T27 | §9.2 CalendarSource |
| T28 | §9.3 TaskSource（Jira） |

## 9. 集成与插件（V1 预留，V1.1 实现）

```text
                 ┌──────── 外部入口（V1） ────────┐
 脚本/自动化 ──▶ │ daybook:// URL scheme          │
 n8n/Shortcuts ─▶│ daybook CLI（本地 socket）     │──┐
                 └────────────────────────────────┘  │
                 ┌──────── 连接器（V1.1） ────────┐  ▼
 Jira REST  ◀──▶ │ TaskSource: JiraSource         │─▶ CommandBus（与 UI 同一套命令、撤销、事件）
 Graph/ICS  ───▶ │ CalendarSource: EventKit/Graph │─▶ 只读事件缓存（不进 items 表）
 EventKit   ───▶ └────────────────────────────────┘
                 ┌──────── 插件（V2） ────────────┐
                 │ WASM（wasmtime）沙箱，声明权限  │
                 └────────────────────────────────┘
```

### 9.1 外部入口（V1，T25）
| 入口 | 示例 |
|---|---|
| URL scheme | `daybook://add?title=写周报&when=friday&deadline=2027-01-08&list=工作&tags=写作` |
|  | `daybook://show?id=<uuid>` / `daybook://show?view=today` |
| CLI | `daybook add "写周报" --when fri --list 工作`、`daybook list today --json` |

- CLI 通过本地 Unix socket / Windows 命名管道连接正在运行的应用；应用未运行时直接写库（加文件锁）。
- 所有入口最终调用 CommandBus，因此拥有撤销与变更广播。
- URL scheme 的写操作默认需要用户在设置中打开"允许外部添加"，防止网页任意注入任务。

### 9.2 CalendarSource（V1.1，T27）
```rust
trait CalendarSource {
    fn list_calendars(&self) -> Result<Vec<CalendarInfo>>;
    fn events(&self, from: NaiveDate, to: NaiveDate) -> Result<Vec<CalendarEvent>>; // 只读
}
```
接口定义在核心里，具体实现分两类：
- **调用系统 API 的来源放在界面层**，通过 UniFFI 回调接口（callback interface）注册给核心：
  - macOS：EventKit（需日历权限）。系统日历里已添加的 Exchange/Outlook 账号会一并显示，**Teams 会议天然覆盖**。
- **纯网络来源放在核心里**（`reqwest`），两端共用：
  - Microsoft Graph（OAuth，读 `/me/calendarView`，覆盖 Outlook/Teams），主要给 Windows 用，因为 Windows 没有统一的系统日历 API。
  - ICS 订阅链接。
- 事件只缓存在内存/临时表中，按"今天 ±60 天"窗口拉取，不进入 `items`、不参与同步。

### 9.3 TaskSource（V1.1，T28）
```rust
trait TaskSource {
    fn pull(&self, since: Option<DateTime<Utc>>) -> Result<Vec<RemoteTask>>;     // 增量拉取
    fn push_status(&self, ext: &ExternalLink, status: Status) -> Result<()>;    // 回写完成/取消
}
struct RemoteTask { external_id, url, title, notes, deadline: Option<NaiveDate>, remote_status, updated_at }
```
- **Jira** 是纯网络来源，实现放在核心里，两端共用：`/rest/api/3/search?jql=…`，默认 JQL `assignee = currentUser() AND statusCategory != Done`。
- 凭据（API Token 或 OAuth）存在系统钥匙串（macOS Keychain / Windows Credential Manager）。读写由界面层完成，用时传给核心，核心不落盘。
- **字段归属**（避免冲突）：标题、备注、截止日以远端为准；When、排序、标签、清单、所属列表是本地字段，远端不覆盖。
- 远端关闭 → 本地标记完成；本地完成 → 调用流转接口到配置的完成状态；失败写入 `last_error` 并在侧边栏显示提示。
- 新导入的工单进入配置的目标列表（默认收件箱）。

### 9.4 系统集成（V2，T31）
| 能力 | macOS | Windows |
|---|---|---|
| 邮件转任务 | 邮件 App 共享扩展，或转发到本地 IMAP 规则目录 | Outlook 加载项（Office JS），调用 `daybook://add` |
| 桌面小组件 | WidgetKit（今天视图只读加完成按钮） | Windows 小组件面板（Adaptive Cards） |
| 系统搜索 | Core Spotlight 索引任务标题和备注 | Windows Search 协议处理器 |

这些由各平台界面工程里的独立扩展实现（如 macOS 的 Widget Extension、Share Extension），通过 §9.1 的 URL scheme 或共享的数据库文件与主应用通信。

### 9.5 插件（V2）
- 插件为 WASM 模块，实现 TaskSource 或 CalendarSource 接口；宿主提供受限的 HTTP（域名白名单）与 KV 存储。
- manifest 声明权限（网络域名、可写列表），安装时展示给用户确认。
- V1 只需保证 §9.2/§9.3 的接口稳定，不做插件市场。

## 10. 风险与 M0 验证项

| 风险 | 验证方式 | 不通过时的处理 |
|---|---|---|
| Rust 核心 + UniFFI + Xcode 的构建链 | 跑通"Rust 函数 → XCFramework → Swift 调用 → 回调回到主线程" | 改为手写 C ABI 加 Swift 包装 |
| `NSTableView` 嵌入 SwiftUI 的拖拽、多选、原地展开卡片 | 做出包含 1 万行、可拖拽排序、能展开编辑卡片的列表 | 卡片展开改为行内高度动画加独立编辑视图 |
| 系统预约通知 | 预约 → 退出应用 → 到点弹出 → 点击回跳到任务 | 常驻菜单栏加开机自启，由应用内调度 |
| 全局快捷键唤起延迟 | `NSPanel` 预先创建，测从按键到可输入的时间（目标 < 100ms） | — |
| 中文搜索 | 1 万条中文样本测 trigram + LIKE | 引入 jieba 分词，自建倒排索引 |
| Windows 端的 C# 绑定（Mac 版稳定后验证） | 用同一个核心跑通 WinUI 3 的最小列表 | 改用 C ABI + P/Invoke |
