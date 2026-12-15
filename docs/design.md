# Daybook 技术设计（macOS + Windows）

## 1. 技术路线
**Tauri 2 + React + TypeScript + Rust + SQLite**

| 选择 | 理由 | 代价 |
|---|---|---|
| Tauri 2 | 一套代码出 Mac/Win，包体小（~10MB） | 渲染引擎两端不同（WKWebView / WebView2），需双端视觉回归 |
| React + TS | 拖拽、虚拟列表、复杂编辑器生态成熟 | — |
| Rust core | 数据、调度、平台 API 集中在一处 | 平台 API 需自写插件 |
| SQLite（rusqlite，WAL） | 离线、事务、FTS5 | — |

备选：若 M0 发现 WebView 体验无法接受，退路是 macOS 用 SwiftUI 原生、Windows 用 WinUI 3，共享 Rust core（通过 UniFFI）。数据层与 UI 解耦正是为此保留。

## 2. 架构

```text
┌───────── 主窗口 (React) ─────────┐   ┌── QuickAdd 窗口 (React, 常驻隐藏) ──┐
│ Sidebar / List / InlineEditor    │   │ 输入框 + 日期解析预览               │
└──────────────┬───────────────────┘   └──────────────┬──────────────────────┘
               │ invoke(command)      ▲ emit("changed", {ids, views})
               ▼                      │
┌──────────────────────── Rust Core ────────────────────────────────────────┐
│ CommandBus ── 每个写命令: 校验 → 事务 → 写 undo 记录 → 广播变更事件       │
│ TaskSvc  ProjectSvc  ViewQuery  RepeatEngine  SearchSvc  ReminderSvc      │
│ DayClock（跨零点/唤醒 → 广播 "day-changed"）                               │
├───────────────────────────────────────────────────────────────────────────┤
│ Repository (rusqlite)          Platform plugins: notify / hotkey / tray   │
└───────────────┬───────────────────────────────────────────────────────────┘
                ▼
         daybook.db (WAL) + backups/
```

要点：
1. **前端不持有真源**。前端用 TanStack Query 缓存视图结果；收到 `changed` 事件后按视图 key 失效重查。所有窗口自动同步。
2. **所有写操作走 CommandBus**，统一实现事务、撤销、事件广播。
3. **视图是查询，不是存储**。没有 `refresh_today()` 这类物化步骤；DayClock 只负责在日期变化时通知前端重查。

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
Rust 侧每分钟检查本地日期；同时监听系统唤醒（macOS `NSWorkspaceDidWakeNotification`，Windows `WM_POWERBROADCAST`）与时区变化。日期改变时：
1. RepeatEngine 生成到今天为止应生成的 `schedule` 模式实例。
2. 广播 `day-changed`，前端失效全部视图缓存。

### 4.3 重复任务
- **schedule**：DayClock 或启动时，对 `next_date <= today` 的规则复制模板生成实例（When=next_date），推进 `next_date`。离线很久后启动只生成最近一个未来实例 + 今天的实例，不补生成历史。
- **after_completion**：实例完成时，以完成日为起点计算下一个日期，生成新实例。
- 计划视图对 schedule 规则在内存中展开未来 N 个虚拟实例显示，不写库。
- 日期运算用 `chrono` 本地日期：按月规则遇到不存在的日期（2 月 30 日）取当月最后一天；"每月最后一天"用 `BYMONTHDAY=-1`。

### 4.4 撤销
每个写命令在同一事务内写入 `undo_log` 的逆操作；批量与拖拽共用一个 `group_id`。撤销 = 在新事务中执行逆操作并广播变更。重做栈在新写入时清空。

### 4.5 快速添加
- 启动时创建隐藏的 QuickAdd 窗口（预热 WebView），全局快捷键只做 `show + focus`，确保 200ms 内出现。
- 输入实时经前端日期解析器（`chrono-node` 英文 + 自写中文规则）高亮日期片段；回车调用 `create_todo`；Core 广播 `changed`，主窗口自动刷新。

### 4.6 提醒
- 设置/修改 `reminder_time` 时，ReminderSvc 立即向操作系统**预约**通知（应用退出也能触发），记录系统通知 ID 以便取消：
  - macOS：`UNUserNotificationCenter` + `UNCalendarNotificationTrigger`
  - Windows：`ToastNotificationManager` + `ScheduledToastNotification`（需注册 AUMID，MSI 安装时写入开始菜单快捷方式）
- 点击通知通过 deep link `daybook://item/<id>` 唤起应用并定位。
- 系统预约有数量上限（macOS 64 条），只预约未来 14 天内最近的 50 条，DayClock 每日补充。
- Tauri 官方通知插件不支持以上两点，需自写 Rust 插件（`objc2` / `windows` crate）。列为 M0 验证项。

### 4.7 搜索
FTS5 trigram 分词支持中文子串，但查询需 ≥3 字符；1–2 字符时退回 `title LIKE '%q%'`（1 万行内可接受）。结果按"标题命中 > 备注命中"、再按未完成优先排序。

### 4.8 重复规则计算
- `rrule` 只用 RFC 5545 子集：`FREQ=DAILY|WEEKLY|MONTHLY|YEARLY`、`INTERVAL`、`BYDAY`（周/每月第 N 个星期几）、`BYMONTHDAY`（含 -1）、`UNTIL`、`COUNT`。
- 每周且 INTERVAL>1：以 `anchor_date` 所在周为第 0 周，只在 `周序号 % INTERVAL == 0` 的周取 `BYDAY`。
- 每月第 N 天不存在时落到当月最后一天，但**不改变规则**（3 月仍回到 31 日）。
- 每年 2 月 29 日在非闰年落到 2 月 28 日。
- 原型 `docs/prototype.html` 的 `rpNext()` 是这套规则的参考实现，Rust 实现的单元测试用例与之对齐。

## 5. 跨平台适配

| 方面 | macOS | Windows |
|---|---|---|
| 窗口 | `titleBarStyle: Overlay`，红绿灯放在侧边栏顶部 | 自绘标题栏，右上角保留系统按钮区（支持 Snap Layouts） |
| WebView | WKWebView（系统自带） | WebView2：安装包内嵌 bootstrapper，Win10 上缺失时自动安装 |
| 快捷键 | Cmd | Ctrl；Alt 组合避开系统保留键 |
| 全局快捷键默认 | Ctrl+Space（避开 Spotlight 的 Cmd+Space） | Alt+Shift+Space |
| 通知 | UNUserNotificationCenter | Toast + AUMID |
| 托盘 | 菜单栏图标（可选） | 托盘图标（关闭窗口 = 最小化到托盘，可配置） |
| 签名 | Developer ID + notarytool + stapler | Authenticode（EV 或 Azure Trusted Signing） |
| 更新 | tauri-plugin-updater，签名校验 | 同左 |
| 数据位置 | `~/Library/Application Support/Daybook/` | `%APPDATA%\Daybook\` |

## 6. 前端结构
```text
src/
  app/            路由、主题、快捷键注册
  views/          Inbox / Today / Upcoming / Anytime / Someday / Logbook / Trash / Project / Area
  components/     Sidebar, TaskRow, InlineEditor, WhenPicker, DeadlinePicker, TagInput, Checklist, ProgressRing, QuickAdd
  data/           tauri invoke 封装 + TanStack Query hooks + changed 事件订阅
  nlp/            日期解析（中/英）
```
列表用 `@tanstack/react-virtual`；拖拽用 `dnd-kit`（支持键盘拖拽）。

## 7. 测试策略
1. **Rust 单元测试**：视图查询（用固定"今天"注入）、重复规则边界（月底、闰年、DST 切换日）、撤销逆操作。
2. **属性测试**（proptest）：随机命令序列 → 撤销全部 → 数据库与初始状态一致。
3. **E2E**：WebdriverIO + tauri-driver，在 macOS 与 Windows CI runner 上跑冒烟用例。
4. **性能基准**：1 万任务种子库，CI 记录冷启动、视图查询、搜索耗时。

## 8. 需求映射

| 需求 | 实现 |
|---|---|
| T01 | §3 数据模型 + migrations |
| T02, T04–T06, T11 | ViewQuery + DayClock |
| T03, T07, T09, T15, T16 | TaskSvc / ProjectSvc + CommandBus |
| T08 | sort_order / today_order + dnd-kit |
| T10 | CommandBus + undo_log |
| T12 | §5 签名与更新 + GitHub Actions 矩阵 |
| T13 | app/快捷键注册 + 焦点管理 |
| T14 | RepeatEngine |
| T17 | ReminderSvc + 平台通知插件 |
| T18, T19 | QuickAdd 窗口 + nlp/ |
| T20 | SearchSvc + FTS5 trigram |
| T21–T22 | ViewQuery（Trash/Logbook） |
| T23 | 主题 token + 字号档位 |
| T24 | Export/Import 命令 |
| T25 | §9.1 外部入口 |
| T26 | 前端 paste 处理 → `create_todos` 批量命令（单个 undo 组） |
| T27 | §9.2 CalendarSource |
| T28 | §9.3 TaskSource（Jira） |

### 4.9 计划视图改期与分组标题
- 计划视图的拖放目标是"日期"或"月份"，前端发送 `reschedule(ids, date)` 命令，与 Jump Start 共用一个命令和一个撤销组。
- 分组标题整组移动只改 `headings.sort_order`，组内任务的 `sort_order` 不变。
- 归档分组写 `headings.archived_at`。项目视图默认不查询已归档分组下的任务；"已归档的分组"一栏只显示数量，展开时再加载。
- 分组标题转换为项目：在同一事务内新建 `items(kind='project')`，把任务的 `project_id` 改到新项目并清空 `heading_id`，然后删除原分组。

### 4.10 多窗口（V1.1）
- 每个窗口是独立的 WebView，只订阅 Core 的 `changed` 事件（§2 第 1 点），所以不需要窗口之间直接通信。
- 跨窗口拖动：拖动开始时把任务 ID 写进拖动数据（`application/x-daybook-ids`），放下的窗口调用 `move` 命令。
- 窗口布局（打开的列表、位置、大小）存到 `window_state` 表，重启时恢复。

### 4.11 备注 Markdown（V1.1）
- `items.notes` 仍存纯文本 Markdown，同步和导出不受影响。
- 编辑器用 CodeMirror 6 加 Markdown 语法高亮，做到"边写边渲染"，不分编辑模式和预览模式。
- 粘贴带列表符号的内容转为清单项，这一步在 Markdown 解析之前完成（ui-design.md §5.19）。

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
- macOS：EventKit（需日历权限）。系统日历里已添加的 Exchange/Outlook 账号会一并显示，**Teams 会议天然覆盖**。
- Windows：没有统一的系统日历 API，提供 Microsoft Graph（OAuth，读 `/me/calendarView`，覆盖 Outlook/Teams）与 ICS 订阅链接两种。
- 事件只缓存在内存/临时表中，按"今天 ±60 天"窗口拉取，不进入 `items`、不参与同步。

### 9.3 TaskSource（V1.1，T28）
```rust
trait TaskSource {
    fn pull(&self, since: Option<DateTime<Utc>>) -> Result<Vec<RemoteTask>>;     // 增量拉取
    fn push_status(&self, ext: &ExternalLink, status: Status) -> Result<()>;    // 回写完成/取消
}
struct RemoteTask { external_id, url, title, notes, deadline: Option<NaiveDate>, remote_status, updated_at }
```
- **Jira**：`/rest/api/3/search?jql=…`，默认 JQL `assignee = currentUser() AND statusCategory != Done`；API Token 或 OAuth 存系统钥匙串。
- **字段归属**（避免冲突）：标题、备注、截止日以远端为准；When、排序、标签、清单、所属列表是本地字段，远端不覆盖。
- 远端关闭 → 本地标记完成；本地完成 → 调用流转接口到配置的完成状态；失败写入 `last_error` 并在侧边栏显示提示。
- 新导入的工单进入配置的目标列表（默认收件箱）。

### 9.4 系统集成（V2，T31）
| 能力 | macOS | Windows |
|---|---|---|
| 邮件转任务 | 邮件 App 共享扩展，或转发到本地 IMAP 规则目录 | Outlook 加载项（Office JS），调用 `daybook://add` |
| 桌面小组件 | WidgetKit（今天视图只读加完成按钮） | Windows 小组件面板（Adaptive Cards） |
| 系统搜索 | Core Spotlight 索引任务标题和备注 | Windows Search 协议处理器 |

这些都需要原生代码，不能在 Tauri WebView 里完成，所以作为独立的原生小模块，通过 §9.1 的 URL scheme 或 CLI 和主应用通信。

### 9.5 插件（V2）
- 插件为 WASM 模块，实现 TaskSource 或 CalendarSource 接口；宿主提供受限的 HTTP（域名白名单）与 KV 存储。
- manifest 声明权限（网络域名、可写列表），安装时展示给用户确认。
- V1 只需保证 §9.2/§9.3 的接口稳定，不做插件市场。

## 10. 风险与 M0 验证项

| 风险 | 验证方式 | 不通过时的备选 |
|---|---|---|
| 系统预约通知需自写插件 | 两平台各实现"预约 → 退出应用 → 到点弹出 → 点击回跳" | 常驻托盘 + 开机自启，由应用内调度 |
| 全局快捷键唤起延迟 | 隐藏窗口预热后测 show 耗时 | 用原生小窗口（NSPanel / Win32）替代 WebView |
| 中文搜索 | 1 万条中文样本测 trigram + LIKE | 引入 jieba 分词自建倒排 |
| 两端 WebView 渲染差异 | 关键页面双端截图对比 | 收敛 CSS 特性到两端都稳定的子集 |
