# Errand 技术设计（macOS + Windows）

> 架构决策：Rust 共享核心 + 各平台原生界面（macOS：SwiftUI + AppKit；Windows：WinUI 3）。2026-12-18 确定。

## 1. 技术路线

**Rust 共享核心 + 各平台原生界面**：业务逻辑只写一份，界面在每个平台上都用系统自己的框架，以获得和系统完全一致的手感（滚动、文字选择、输入法、右键菜单、读屏、窗口材质）。

| 层 | macOS | Windows | 说明 |
|---|---|---|---|
| 界面 | Swift · SwiftUI + AppKit | C# · WinUI 3（Windows App SDK） | 各自原生；列表、拖拽等关键控件用平台最成熟的组件 |
| 绑定 | UniFFI 生成 Swift 接口 | UniFFI 的 C# 绑定生成器 NordSecurity `uniffi-bindgen-cs`，版本随 UniFFI 小版本锁定（备选：C ABI + P/Invoke） | 界面层像调用本地库一样调用核心 |
| 核心 | Rust 库（`core/`） | 同一份 | 数据、视图规则、重复规则、撤销、提醒排期、搜索、同步 |
| 存储 | SQLite（rusqlite，WAL，FTS5） | 同一份 | 一个本地文件，离线可用 |

**交付顺序**：Mac 先发布；M0 同时验证 Swift / C# 绑定（C# 绑定在 macOS 上用 .NET 验证），Windows 界面在有 Windows 机器后并行。依赖和验收按 [工作包](requirements.md#7-里程碑与可派发工作包)，行为以 requirements.md §2 为准。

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
         errand.db（WAL）+ backups/
```

要点：
1. **核心是唯一的数据来源**。界面层只持有视图结果的缓存；核心通过回调发出 `ChangeSet`（受影响的任务 ID 和视图），界面据此刷新。同一进程里的多个窗口都订阅这个回调，自动保持一致。
2. **所有写操作走 CommandBus**，统一实现事务、撤销和变更通知。界面层不直接写库。
3. **视图是查询，不是存储**。没有 `refresh_today()` 这类物化步骤；DayClock 只负责在日期变化时通知界面重查。
4. **平台能力放在界面层，核心保持纯粹**。凡是要调用系统 API 的能力（通知、全局快捷键、日历读取、钥匙串），都由各平台的 Swift / C# 代码实现。核心只负责"算出该做什么"，比如 ReminderPlanner 算出未来要预约哪些通知，由界面层交给系统执行。这样核心可以在任何机器上做单元测试。
5. **核心接口是两个界面的唯一契约**。只导出版本化 DTO、稳定命令 ID 和结构化错误（错误码、参数、可否重试），不暴露 SQL、平台对象或翻译文案。破坏性变化必须同时更新两端绑定及契约样例。UniFFI 升级受 Swift 与 C# 两个生成器共同约束：`uniffi-bindgen-cs` 每个版本只对应一个 UniFFI 小版本，要等它发版才能升。

### 2.1 并发与生命周期

- 变更通知在命令提交、释放核心锁之后，于发命令的线程上同步调用；界面层自行切回主线程。监听器出错（Swift / C# 抛出的异常在 Rust 侧表现为 panic）只记日志，**不改变已提交命令的结果**，也不影响其他监听器，否则界面会把成功当失败而重试。`subscribe` 返回令牌，窗口销毁时 `unsubscribe(token)`，重复取消返回 false。
- 每库一个写队列，读操作使用独立短快照；FFI 异步提交，主线程只应用结果。命令带 `command_id`、来源和期望对象版本；旧版本写返回冲突与最新值，不覆盖未保存输入。相同命令重试返回原结果。
- 同一事务校验、更新领域数据与索引、写用户撤销组及递增 `revision`；提交成功才在锁外发布 `ChangeSet(revision, ids, invalidations)`，回滚不广播。回调投递主线程，窗口销毁取消订阅；漏版本重查，旧快照丢弃。搜索另带窗口内请求序号，取消慢请求，迟到结果不可覆盖新查询。
- 原生编辑器维护草稿。停输 300ms、失焦、正常退出提交，连续输入每 2 秒保存本地恢复草稿，组合输入不提交半成品。写入失败保留草稿和错误，提供重试/另存；成功提交后才清草稿。崩溃保证已提交数据，未落盘字符不作承诺。

### 2.2 同步边界

V1 为本地模块化单体，不同步 SQLite 文件。业务模块只依赖仓储、时钟与事务接口；平台服务、网络传输和存储可替换。V1 只要求稳定实体/关系身份、版本化迁移、写入来源、墓碑和事务边界。UI 通知不是同步日志，短期撤销栈也不是。

V1.1 开启同步时以一致快照和同一水位初始化，在写事务追加持久发件箱（操作 ID、设备、基线版本、实体、字段变更、协议版本）。远端批次按操作 ID 去重，在同一事务落地并推进游标；不回发、不进入用户撤销栈。网络失败可重试，离线不阻塞编辑。不同字段合并，同字段并发保留冲突版本供选择；删除胜过旧编辑，恢复须显式操作。标签关系独立处理增删，排序冲突按稳定 ID 破同值，重复实例按业务键合并。墓碑等所有有效设备确认水位后清理，过期设备重新取快照。

同步前必须跑双副本乱序重放：A 改标题、B 改截止日均保留；同字段冲突不静默丢失；删除后迟到编辑不复活；两端生成同一期只有一份。恢复旧备份先隔离旧游标和发件箱，重新对账，不把恢复直接解释为全量删除。FTS、系统预约、窗口、草稿、凭据和撤销历史不跨设备同步。

## 3. 数据模型

领域 ID 为 UUIDv7 文本；本地索引使用独立整数键。日期为 `TEXT 'YYYY-MM-DD'`（本地日）；时间点为 UTC 毫秒整数。以下是核心约束示例，不是完整迁移；每个连接启用 `foreign_keys=ON`、有限 `busy_timeout`，建库启用 WAL。迁移按 `schema_migrations` 事务执行。

```sql
CREATE TABLE areas (
  id TEXT PRIMARY KEY, title TEXT NOT NULL,
  sort_order REAL NOT NULL, collapsed INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, deleted_at INTEGER
);

-- 任务、项目和列表里的笔记（N31）共用一张表：字段几乎相同（When/Deadline/备注/标签/重复）
CREATE TABLE items (
  id TEXT PRIMARY KEY,
  kind TEXT NOT NULL CHECK (kind IN ('todo','project','note')),
  title TEXT NOT NULL, notes TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','completed','canceled')),
  -- 容器：todo 可属于 project 或 area（二选一）；project 只能属于 area
  project_id TEXT REFERENCES items(id),
  heading_id TEXT REFERENCES headings(id),
  area_id TEXT REFERENCES areas(id),
  -- When
  start_bucket TEXT NOT NULL DEFAULT 'inbox' CHECK (start_bucket IN ('inbox','anytime','someday','dated')),
  start_date TEXT,                 -- 仅 bucket='dated' 时非空
  evening INTEGER NOT NULL DEFAULT 0 CHECK (evening IN (0,1)),
  reminder_time TEXT,              -- 'HH:MM'，需 start_date 非空
  deadline TEXT,
  -- 排序
  sort_order REAL NOT NULL,        -- 容器内顺序
  today_order REAL,                -- 今天视图独立顺序
  -- 重复
  is_template INTEGER NOT NULL DEFAULT 0 CHECK (is_template IN (0,1)),
  repeat_rule_id TEXT REFERENCES repeat_rules(id), -- 仅副本
  occurrence_date TEXT,             -- 原始期次，不随改期改变
  closed_at INTEGER, closed_day TEXT, logged_at INTEGER,
  log_mode TEXT CHECK (log_mode IN ('immediate','next_day','manual')),
  trashed_at INTEGER, version INTEGER NOT NULL DEFAULT 1,
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
  deleted_at INTEGER,              -- 墓碑（彻底删除），为同步保留
  CHECK (NOT (project_id IS NOT NULL AND area_id IS NOT NULL)),
  CHECK (kind != 'project' OR (project_id IS NULL AND heading_id IS NULL)),
  -- 笔记没有完成状态、截止日期、提醒和重复
  CHECK (kind != 'note' OR (status = 'open' AND deadline IS NULL AND reminder_time IS NULL
         AND is_template = 0 AND repeat_rule_id IS NULL)),
  CHECK (heading_id IS NULL OR project_id IS NOT NULL),
  FOREIGN KEY (heading_id, project_id) REFERENCES headings(id, project_id),
  CHECK (start_bucket != 'inbox' OR (project_id IS NULL AND area_id IS NULL AND kind != 'project')),
  CHECK (evening = 0 OR start_date IS NOT NULL),
  CHECK ((repeat_rule_id IS NULL) = (occurrence_date IS NULL)),
  CHECK (is_template = 0 OR repeat_rule_id IS NULL),
  UNIQUE (repeat_rule_id, occurrence_date),
  CHECK ((status='open') = (closed_at IS NULL)),
  CHECK ((closed_day IS NULL) = (closed_at IS NULL)),
  CHECK ((log_mode IS NULL) = (closed_at IS NULL)),
  CHECK (logged_at IS NULL OR closed_at IS NOT NULL),
  CHECK ((start_bucket = 'dated') = (start_date IS NOT NULL)),
  CHECK (reminder_time IS NULL OR start_date IS NOT NULL)
);

CREATE TABLE headings (
  id TEXT PRIMARY KEY, project_id TEXT NOT NULL REFERENCES items(id),
  title TEXT NOT NULL, sort_order REAL NOT NULL, archived_at INTEGER,
  updated_at INTEGER NOT NULL, deleted_at INTEGER,
  UNIQUE (id, project_id)
);

CREATE TABLE checklist_items (
  id TEXT PRIMARY KEY, item_id TEXT NOT NULL REFERENCES items(id),
  title TEXT NOT NULL, done INTEGER NOT NULL DEFAULT 0, sort_order REAL NOT NULL,
  updated_at INTEGER NOT NULL, deleted_at INTEGER
);

CREATE TABLE tags (
  id TEXT PRIMARY KEY, title TEXT NOT NULL, parent_id TEXT REFERENCES tags(id),
  shortcut TEXT, sort_order REAL NOT NULL, updated_at INTEGER NOT NULL, deleted_at INTEGER
);
CREATE UNIQUE INDEX live_tag_name ON tags(title) WHERE deleted_at IS NULL;
CREATE TABLE item_tags (
  item_id TEXT NOT NULL REFERENCES items(id), tag_id TEXT NOT NULL REFERENCES tags(id),
  updated_at INTEGER NOT NULL, deleted_at INTEGER, PRIMARY KEY (item_id, tag_id)
);

-- 模板可在重复列表、计划或所属容器编辑，不计为普通待办
CREATE TABLE repeat_rules (
  id TEXT PRIMARY KEY,
  template_item_id TEXT NOT NULL REFERENCES items(id),
  state TEXT NOT NULL CHECK (state IN ('active','waiting','paused','stopped')),
  mode TEXT NOT NULL CHECK (mode IN ('schedule','after_completion')),
  rrule TEXT NOT NULL,             -- RFC 5545 子集，如 FREQ=WEEKLY;BYDAY=MO
  anchor_date TEXT NOT NULL,       -- 规则起点（本地日期）
  lead_days INTEGER CHECK (lead_days >= 0), -- NULL 不设截止日，0 表示当天截止
  reminder_time TEXT,
  until_date TEXT, remaining_count INTEGER,
  next_date TEXT,                  -- 下一个名义重复日，出现日需减提前天数
  updated_at INTEGER NOT NULL, deleted_at INTEGER
);

CREATE TABLE skipped_occurrences (
  rule_id TEXT NOT NULL REFERENCES repeat_rules(id), occurrence_date TEXT NOT NULL,
  updated_at INTEGER NOT NULL, deleted_at INTEGER, PRIMARY KEY(rule_id, occurrence_date)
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
  external_id TEXT NOT NULL,       -- 稳定 issue ID
  display_key TEXT,                -- 如 EDT-142，可改变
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

CREATE TABLE search_docs (
  doc_id INTEGER PRIMARY KEY, entity_id TEXT NOT NULL, kind TEXT NOT NULL,
  title TEXT NOT NULL, body TEXT NOT NULL, UNIQUE(kind, entity_id)
);
CREATE VIRTUAL TABLE items_fts USING fts5(
  title, body, content='search_docs', content_rowid='doc_id',
  tokenize='trigram case_sensitive 1'  -- 大小写折叠已在 Rust 侧按 §4.7 完成，trigram 不再二次折叠
);
-- meta.search_norm_version 记录规范化版本，与代码不一致时打开库即重建投影和 FTS
```

索引：`(status, trashed_at, start_bucket, start_date)`、`(status, deadline)`、`(project_id, sort_order)`、`(area_id, sort_order)`、`(logged_at, closed_at)`。写命令还要校验引用对象类型、模板身份、真实日历日与时刻、标签层级和无环关系，导入与同步不绕过。

排序模块用 REAL 插值，精度不足仅重排当前容器或今天分组，同值按稳定 ID 排序。UI 传相邻 ID，不计算排序值。同步引入前以离线并发插入样例决定是否换成字符串位置键。

## 4. 关键流程

### 4.1 视图查询
按 requirements.md §2 推导。以下为今天的普通项查询，关闭未归档的项冻结在关闭日，模板子树由模板编辑器单独读取：
```sql
SELECT i.* FROM items AS i
LEFT JOIN items AS p ON p.id=i.project_id
WHERE i.trashed_at IS NULL AND i.deleted_at IS NULL AND i.logged_at IS NULL
  AND i.is_template=0
  AND (i.project_id IS NULL OR (p.kind='project' AND p.status='open'
       AND p.trashed_at IS NULL AND p.deleted_at IS NULL AND p.is_template=0))
  AND (i.start_date <= COALESCE(i.closed_day, :today)
       OR i.deadline <= COALESCE(i.closed_day, :today))
ORDER BY CASE WHEN i.evening=1 AND i.start_date=:today THEN 1 ELSE 0 END,
         i.today_order IS NULL, i.today_order, i.sort_order, i.id;
```
今天计数只计上述结果中 `status='open'` 的项。其他视图共用可见性与日期判定，计划视图包含两类行：开始日 > D 的任务按开始日分组；随时项（无开始日）有截止日 > D 时，按截止日分组并带截止旗标。同一任务在计划中只出现一行，开始日优先。

### 4.2 DayClock
核心每分钟检查本地日期；界面层监听系统唤醒（macOS `NSWorkspaceDidWakeNotification`，Windows `PowerManager` / `WM_POWERBROADCAST`）与时区变化，并转交给核心。日期改变时：
1. 补归档 `log_mode='next_day' AND closed_day < today` 的未归档关闭项，按出现日补生成固定日程实例。
2. 提交后通知刷新视图和预约。启动亦执行；时区变化或唤醒即使未跨日也重新对账提醒，日期回拨不撤销已归档记录。

系统事件（唤醒、时区变化）由界面层监听后调用 `core.notify_system_event()` 转交给核心，核心本身不直接依赖系统 API。

### 4.3 重复任务
- **schedule**：名义期次 R，出现日 `R - coalesce(lead_days, 0)`，有提前量时截止日为 R。启动和跨日按出现日分批补齐到今天，不跳过积压。副本、子树新 ID、计数与游标同事务提交。提前生成、改期、关闭或删除后仍保留原期次键，重跑不可重生；跳过写独立例外。暂停期间不补，恢复从未过去的出现日继续。
- **after_completion**：首份在今天生成，规则等待完成。完成时以 `closed_day` 加间隔生成下一份；提前天数仅用于固定日程。取消后暂停，恢复时显式选择下一日。撤销完成同组回滚新副本、计数、规则状态及预约意图；若下一份已被独立修改则提示冲突，不能直接丢弃。
- 计划按窗口展开，排除已落实和跳过的键。提前完成是「按键取或建副本 + 完成」原子命令。界面上直接勾选计划中的副本或模板即可：勾选模板等于完成最近一期，模板本身不被标为完成。复制项目时重映射分组和任务归属、保留标签关系、清空清单勾选。停止重复保留规则历史，解除模板标识。
- **改期**（N27）：日期命令（SetWhen、ShiftWhen、JumpStart）作用于预测行或模板时，先落实那一期（模板取最近一期）再改日期，规则不变，同一撤销组，即「仅此一次」。`repeat.reschedule` 是「更新规则」：
  - 只读查询 `reschedule_question` 决定要不要问：恰好一个固定日程的预测行或模板（可以和普通项一起选），目标是今天或以后的某一天，和原来不同，且不在日程里。每天重复、完成后重复、已生成的副本、某天 / 随时、过去的日子、选了几个重复任务都不问，按仅此一次处理。
  - 只改产生这一期的那个日子：周几换周几，第 N 个周几换第 N 个周几（第 5 个算最后一个），几号换几号，每年换月和日；其他日子和间隔不变，提前天数不变。
  - 这一期之前还没生成的期次先落实成副本，留在原日子；挪到今天时当场生成。总次数不变，结束日不够时延到新日子。已完成或跳过的期次不会再出现。
- 日期运算用 `chrono` 本地日期：按月规则遇到不存在的日期（2 月 30 日）取当月最后一天；"每月最后一天"用 `BYMONTHDAY=-1`。

### 4.4 撤销
用户命令在写事务记录逆操作，保留最近 50 个 `group_id`；批量、拖拽、派生副本及关联变更同组。撤销事务中记录对应重做操作；新的用户修改清空重做。系统维护不占用户历史；冲突时不覆盖其他窗口/远端的新值。重启与恢复清空两栈。编辑器有焦点先走原生文本撤销，合并连续输入，退出编辑后才由应用撤销。

### 4.5 快速添加
- macOS 用启动时预先创建的 `NSPanel`（非激活浮动面板），全局快捷键只做显示和聚焦，不切换当前应用；Windows 用预先创建的置顶小窗。目标 100ms 内可输入，定义为：从快捷键事件时间戳到面板成为 key、输入框持有字段编辑器。面板须为 `.nonactivatingPanel`、重写 `canBecomeKey`（无边框面板默认不能成为 key）、`hidesOnDeactivate = false`。M0 实测：中位数 4ms，首次显示 28ms（不含按键到 Carbon 回调这一段）。
- 每次输入都调用核心的 `NlpDate.parse()`，高亮识别出的日期片段；回车调用 `create_todo`，核心发出变更通知，主窗口自动刷新。

### 4.6 提醒
- 设置或修改 `reminder_time` 后，核心的 ReminderPlanner 算出需要新增和取消的预约，界面层的平台代码把它们**预约**给操作系统（应用退出也能触发），并记录系统通知 ID 以便取消：
  - macOS：`UNUserNotificationCenter` + `UNCalendarNotificationTrigger`
  - Windows：`ToastNotificationManager` + `ScheduledToastNotification`（需注册 AUMID，MSI 安装时写入开始菜单快捷方式）
- 点击入口用 `UNUserNotificationCenterDelegate.didReceive`；代理必须在 `applicationWillFinishLaunching` 之前设置，否则冷启动时这次点击会丢。userInfo 同时带 `errand://show?id=`，与 §9.1 外部入口共用解析。
- 权限：`notDetermined` 时的请求可能无限期挂起，界面显示「等待授权」；`denied` 时显示未覆盖并引导去系统设置。触发分量用不带时区的本地墙钟 `DateComponents`，时区变化由对账重算。
- 点击通知通过 `errand://show?id=<uuid>` 定位；预测期次用规则和原始期次定位，先按键落实副本。
- 期望集合包括开放任务与未来重复期次，使用稳定实体/期次键。按最近时间填充平台实测容量，不按固定 14 天截断；与系统实际预约做差，取消失效项、补缺、更新变更。写入、撤销、权限变化、启动、跨日、唤醒、时区变化和恢复后均对账，失败可重试。只承诺系统已接受的预约；显示未覆盖数量与最早未覆盖时间，长期不启动无法补位。
- macOS 的容量（N25，macOS 27.2.1 实测）：系统按 bundle ID 一共留 100 条，满了以后每加一条就悄悄丢掉一条已有的，`add` 不报错；所以加完必须回读，少了的再交（有上限）。Errand 一次最多交最近的 64 条。补不齐才按实际持有数暂时收紧，启动、跨日、唤醒、重试、手动对账和权限变化时按 64 重新测。
- 系统按代码签名的指定要求认「来源」，一个来源看不见也取消不了另一个来源的预约。ad-hoc 签名默认的要求是 cdhash，每次构建都变，所以打包脚本写明 `designated => identifier "<bundle ID>"`。
- 提示条只在真的缺了、用户又能处理时出现，并写明原因：没授权、权限关掉、系统没有收下（自动重试用完以后）。自己关掉通知、超过 64 条轮候的只在设置里说明。每次对账写一行到数据目录的 `errand.log`（512 KB 轮换，不含任务标题）。
- 按本地墙钟时间重算；夏令时缺失时刻顺延至首个有效分钟，重叠只触发第一次。已错过项汇总提示，不重复轰炸。M0 记录各平台版本、权限、容量和退出后的实际结果。

### 4.7 搜索
Quick Find 默认查导航别名、项目、领域、分组标题、标签和活动标题，最多 8 条任务；继续搜索才包含备注、清单与日志。按标题优先、开放优先、稳定 ID 排序；垃圾箱和墓碑不进入结果。Quick Find 用 FTS 列过滤 `title : "…"`；继续搜索的 body = 备注 + 清单（日志接入后追加）；单次搜索最多返回 200 行。

- 保留原文，索引和查询同用版本化 `NFKC → Unicode full case folding → NFC`，不依赖 SQLite ASCII `NOCASE`。按规范化后 Unicode 标量数分流：≥3 用 FTS5 trigram 参数化字面短语（转义引号），1–2 用 `instr` 字面匹配；两者同一字段范围和可见性，特殊字符不当通配符。高亮回映原文的字素边界。
- `search_docs` 每个实体一行，整数键稳定。领域写事务维护投影，外部内容表用 INSERT/UPDATE/DELETE 触发器同步 FTS（先移除旧词），关联变更同时失效。迁移、恢复、规范化版本改变或索引不一致时从领域表重建投影并执行 FTS `rebuild`，完成前回退到等价扫描。索引可丢弃，不导出。
- UI 用稳定资源键和本地复数/日期格式；语言按 BCP 47 具体区域→语言→英文回退。语言切换只刷新文案和导航别名，不重写任务或日期。自然语言解析按 locale 注册词典和规则，返回日期值和原文范围；歧义先预览再确认。检索默认跨语言，分词、重音折叠、读音检索作为独立可选策略，不能破坏基础子串匹配。

### 4.8 重复规则计算
- `rrule` 借用 RFC 5545 语法：`FREQ=DAILY|WEEKLY|MONTHLY|YEARLY`、`INTERVAL`、`BYDAY`、`BYMONTHDAY`。导入时将互斥的 `UNTIL`（含当日）或 `COUNT` 提取到列，不维护两份来源。按名义期次计数，提前完成和跳过只消费一次；每月不存在的第 N 个星期几跳过该月。月末回落是产品扩展，不声称严格兼容 RFC。
- 每周且 INTERVAL>1：以 `anchor_date` 所在周为第 0 周，只在 `周序号 % INTERVAL == 0` 的周取 `BYDAY`。
- 每月第 N 天不存在时落到当月最后一天，但**不改变规则**（3 月仍回到 31 日）。
- 每年 2 月 29 日在非闰年落到 2 月 28 日。
- 预览、通知和实际生成复用同一纯函数；以 requirements.md §2 和 ui-design.md §11 为准，不以原型算法为准。

### 4.9 计划视图改期与分组标题
- 计划视图的拖放目标是"日期"或"月份"，界面层调用 `reschedule(ids, date)` 命令，与 Jump Start 共用一个命令和一个撤销组。
- 分组标题整组移动只改 `headings.sort_order`，组内任务的 `sort_order` 不变。
- 归档分组写 `headings.archived_at`。项目视图默认不查询已归档分组下的任务；"已归档的分组"一栏只显示数量，展开时再加载。
- 列表里的笔记（N31，`kind='note'`）：和任务在同样的视图里、同样排序，但不算任务——侧边栏的数量、应用图标上的数字、项目进度、「还剩几个任务」都不数它。项目移入日志或分组归档后，里面的笔记跟着收起来，自己不进日志。`todo.convert_to_note` 同一行原地变：清掉截止日期和提醒，清单按 `- [ ]` / `- [x]` 接在备注后面；`note.convert_to_todo` 变回未完成的任务，备注不拆。
- 分组标题转换为项目：在同一事务内新建 `items(kind='project')`，把任务的 `project_id` 改到新项目并清空 `heading_id`，然后删除原分组。

### 4.10 多窗口（M2 交付窗口本身，N2 恢复窗口布局，N3 交付跨窗口拖动）
- 所有窗口在同一个进程里，各自订阅核心的变更回调（§2 第 1 点），所以不需要窗口之间直接通信。
- 跨窗口拖动：拖动开始时把任务 ID 写进系统拖放数据（macOS `NSPasteboard` 自定义类型 `app.errand.ids`，每个拖动的行一项；Windows `DataPackage` 自定义格式）。放到列表两行之间：放下的窗口发和列表内拖动同一条 `todo.reorder`，核心把不在这个列表里的任务先收进来（收件箱、项目、分组标题、领域、随时、某天照移动菜单或日期命令；今天、今晚、计划的某天照旧改日期），一个命令、一个撤销组（N3）。放到侧边栏上调用 `move` 命令。
- 窗口布局（N2）存到 `window_state` 表（第 7 号迁移），重启时恢复：每个主窗口一行，`position` 是叠放顺序（从后到前，key 窗口最后），
  加上视图键（同 `errand://show?view=`）、位置大小（macOS 是 AppKit 屏幕坐标）、屏幕标识、Slim Mode、侧边栏宽度。
  - 核心 `save_window_layout`（整表替换，一个事务）/ `window_layout`（列表不在了——项目进垃圾箱或删除、领域、分组标题、标签删除、
    认不出的键——读回来是 `today`，别的字段不变）；FFI `FfiWindowState`，CLI `errand windows`（只读），契约样例 `window_layout.json`。
  - 本机的界面状态：不经命令管线，不进撤销栈、不递增 revision、不发变更通知、不进搜索；`DEVICE_LOCAL_TABLES` 列出它，将来的同步不带它。
    存在库里，所以 `ERRAND_DATA_DIR` 的试用库各有各的布局。
  - macOS：开关、隐藏、移动、缩放、换列表、收起或拖侧边栏后合并 0.5 秒写一次，退出时（关库之前）再写一次。只由 Errand 恢复：
    主窗口 `isRestorable = false`，系统的窗口恢复不建主窗口。第一个窗口照旧有 `ErrandMain` 自动保存；有布局时用布局的位置覆盖它，
    AppKit 随后把同样的位置写回 `ErrandMain`，两边一致（没有布局时，例如上次都关了，就用 `ErrandMain`）。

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
| 全局快捷键 | 首次启用录制，Carbon `RegisterEventHotKey` | Alt+Shift+Space，`RegisterHotKey` |
| 通知 | `UNUserNotificationCenter` | `ToastNotificationManager` + AUMID |
| 菜单栏 / 托盘 | `NSStatusItem`（可选） | 托盘图标（关闭窗口 = 最小化到托盘，可配置） |
| 签名 | Developer ID + notarytool + stapler | Authenticode（EV 或 Azure Trusted Signing），MSI |
| 更新 | Sparkle 2（EdDSA 签名） | 校验发布清单和 MSI 签名后升级，失败回滚 |
| 数据位置 | `~/Library/Application Support/Errand/`（`errand.sqlite`；改名前的 `Daybook/` 首次启动时整个搬过来，见 README） | `%APPDATA%\Errand\` |

## 6. 仓库结构

两个平台放在同一个仓库，核心接口一变，两端可以在同一个提交里一起改。

```text
core/                    Rust 工作区
  errand-core/          领域模型、CommandBus、ViewQuery、RepeatEngine、NlpDate……
  errand-ffi/           UniFFI 导出层，只做类型转换，不放业务逻辑
  errand-cli/           命令行工具（§9.1），与应用共用核心
apps/
  macos/                 Swift 包（Package.swift）；正式发布时再生成 Xcode 工程
    Sources/ErrandCore/      UniFFI 生成的 Swift 绑定（符号链接到 Generated/）
    Sources/ErrandList/      基于 NSTableView 的任务列表
    Sources/ErrandPlatform/  快速添加面板、全局快捷键、通知预约
    Generated/                XCFramework 与生成的 Swift 代码（构建时生成，不提交）
  windows/               Errand.Core（C# 绑定）、BindingSmoke、xUnit 测试；WinUI 3 解决方案在有 Windows 机器后加入
docs/
scripts/                 构建核心、生成绑定、打包
  windows/               Windows 上的引导脚本（bootstrap.ps1）和说明
```

macOS 构建：`cargo build` 为 arm64 和 x86_64 分别编译，合并成 XCFramework，并运行 `uniffi-bindgen` 生成 Swift 代码（`scripts/build-xcframework.sh`，`universal` 参数出双架构）。`MACOSX_DEPLOYMENT_TARGET=13.0` 与 Package.swift 一致。Rust 固定用 rustup 的工具链（`core/rust-toolchain.toml`），脚本把 rustup 的 cargo 放到 PATH 最前，避免误用 Homebrew 的 rust（不认工具链文件、不能交叉编译 x86_64、标准库按更新的 macOS 编译）。生成的 Swift 绑定过不了 Swift 6 严格并发检查，只有这个模块用 Swift 5 语言模式。`scripts/build-app.sh` 用手写 Info.plist 组装 ad-hoc 签名的 .app，供需要 bundle ID 的验证（通知权限）使用。

自然语言日期解析（`NlpDate`）放在核心里，快速添加和 Jump Start 两个平台共用，原型仅展示交互。

### 6.1 备份与恢复

每日首次运行/跨日用 SQLite Online Backup API 创建一致性快照，临时文件通过 `integrity_check`、`foreign_key_check` 后原子发布，附应用版本、schema 版本和时间；仅成功后轮换最近 7 份。迁移前、恢复前另作独立快照。空间不足提示并保留旧副本，迁移前备份失败则停止迁移。

恢复先在独立路径校验、迁移、试开，拒绝不可读或过新版本。暂停写队列、排空读者、关闭连接，隔离原库及 WAL/SHM，切换至候选库；保留切换标记以便中断恢复，失败重新打开原库。成功后清会话历史、重建索引、对账预约并全窗口重载。备份不是 JSON 导出，也不是同步。

## 7. 测试策略
1. **Rust 单元测试**：视图查询（注入固定的"今天"）、重复规则边界（月底、闰年、夏令时切换日）、撤销逆操作、自然语言日期解析。
2. **属性测试**（proptest）：不超过 50 组随机可撤销命令 → 撤销全部 → 业务投影还原（不比较版本和索引）；另测超限淘汰、撤销后分叉。
3. **绑定测试**：Swift（XCTest）与 C#（xUnit，`scripts/csharp-binding-smoke.sh`）都重放 `core/fixtures/contract/*.json`，和 Rust 的契约测试读同一批文件，确保类型转换、错误码和回调一致。
4. **界面测试**：macOS 用 XCUITest，Windows 用 WinAppDriver（或 Appium），各跑冒烟用例。
5. **性能基准**：固定硬件/系统标识、Release、1 万任务和 50 项目多语言种子，冷热分测；记录 p50/p95，按 p95 验收。Quick Find 从输入提交到结果绘制 <50ms，继续搜索 <150ms。核心查询基准：`cargo test --release -p errand-core --test search_bench -- --ignored --nocapture`，种子号 20261218。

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
| T20b、T26b–d | §4.7 + ui-design.md §5.13–5.18 |
| T29、T30、T31 | §4.10、§4.11、§9.4 |
| T32 | ui-design.md §5.20 |

## 9. 集成与插件（V1 预留，V1.1 实现）

```text
                 ┌──────── 外部入口（V1） ────────┐
 脚本/自动化 ──▶ │ errand:// URL scheme          │
 n8n/Shortcuts ─▶│ errand CLI（本地 socket）     │──┐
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
| URL scheme | `errand://add?title=写周报&when=friday&deadline=2027-01-08&list=工作&tags=写作` |
|  | `errand://show?id=<id>` / `errand://show?view=today`；`id` 是任务、项目、领域、标签的 ID，或内置列表的名字（`inbox`、`today`、`tomorrow`、`all-projects`…，和 Things 一样；`notes` 和日期 `2027-01-01` 是 Errand 自己的，N34）。界面里的「拷贝链接」给出前一种（N26、N30） |
| CLI | `errand add "写周报" --when fri --list 工作`、`errand show today`、`errand copy text today`、`errand copy json --id <id>` |

- CLI 通过本地 Unix socket / Windows 命名管道连接应用；未运行时启动同一写入宿主，握手失败返回错误，不另开写者。
- Windows 的管道名是 `\\.\pipe\errand-<哈希>`，由数据目录的规范路径派生，不同的 `ERRAND_DATA_DIR` 互不相通；ACL 只给当前用户，客户端连上后核对管道属于自己再发请求（W0，`core/errand-cli/src/transport/`）。
- `errand copy <text|json|link>`（N37，只读）把一项、一个项目或整个列表写到标准输出，和界面里的「拷贝为」逐字节一样；请求是 `errand://copy?as=…&id=…`，`id` 同 `show?id=`，只有 socket 答它，从网页点开的链接不认。
- socket 协议：一行请求，一行 JSON 回复，用 `kind` 区分种类；新的种类加新的 `kind`（`windows` 带布局，`text` 带一段文字），已有的字段不改。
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
- **Jira Cloud** 使用适配层的增强 JQL 搜索 `/rest/api/3/search/jql`。默认 `assignee = currentUser() AND statusCategory != Done` 只发现新工单；对已关联 ID 另行增量查询并周期全量对账，不过滤 Done。按账号和稳定 issue ID 去重；改号仅更新显示键与链接。分页全部成功才推进水位，重叠窗口去重。缺失或失权不推断为完成。
- 凭据（API Token 或 OAuth）存在系统钥匙串（macOS Keychain / Windows Credential Manager）。读写由界面层完成，用时传给核心，核心不落盘。
- **字段归属**（避免冲突）：标题、备注、截止日以远端为准；When、排序、标签、清单、所属列表是本地字段，远端不覆盖。
- 远端关闭 → 本地完成，不反向回写；本地完成 → 同事务写持久回写队列，按账号、工单和操作 ID 去重。发送前核对最新本地意图与远端状态，已经达到目标即确认；超时先查再重试，限流退避，权限或流转错误保留本地状态并提示。区分待发送、已确认和失败，撤销时取消尚未发送的旧意图，已发出的状态差异明确告知。
- 新导入的工单进入配置的目标列表（默认收件箱）。

### 9.4 系统集成（V2，T31）
| 能力 | macOS | Windows |
|---|---|---|
| 邮件转任务 | 邮件 App 共享扩展，或转发到本地 IMAP 规则目录 | Outlook 加载项（Office JS），调用 `errand://add` |
| 桌面小组件 | WidgetKit（今天视图只读加完成按钮） | Windows 小组件面板（Adaptive Cards） |
| 系统搜索 | Core Spotlight 索引任务标题和备注 | Windows Search 协议处理器 |

这些由各平台界面工程里的独立扩展实现（如 macOS 的 Widget Extension、Share Extension），通过 §9.1 的入口提交命令，只读展示使用宿主发布的快照，扩展不直接写库。

### 9.5 插件（V2）
- 插件为 WASM 模块，实现 TaskSource 或 CalendarSource 接口；宿主提供受限的 HTTP（域名白名单）与 KV 存储。
- manifest 声明权限（网络域名、可写列表），安装时展示给用户确认。
- V1 只需保证 §9.2/§9.3 的接口稳定，不做插件市场。

## 10. 风险与 M0 验证项

M0 结论（2026-12-19，Apple M5 Pro，macOS 27.2）。详细证据见 `apps/macos/A1-SPIKE-REPORT.md`、`apps/windows/A2-SPIKE-REPORT.md`、`core/A3-SPIKE-REPORT.md`。

| 风险 | 验证方式 | 结论 | 不通过时的处理 |
|---|---|---|---|
| Rust 核心 + UniFFI + Xcode 的构建链 | 跑通"Rust 函数 → XCFramework → Swift 调用 → 回调" | ✅ 双架构 XCFramework；Swift 重放契约样例通过 | 改为手写 C ABI 加 Swift 包装 |
| `NSTableView` 嵌入 SwiftUI 的拖拽、多选、原地展开卡片 | 1 万行、可拖拽排序、能展开编辑卡片 | ✅ 只为可见行建视图（<40）；拖放、多选、展开有真实 NSTableView 测试。拖拽手感待 B3 人工复核 | 卡片展开改为行内高度动画加独立编辑视图 |
| 系统预约通知 | 预约 → 退出应用 → 到点弹出 → 点击回跳 | ✅ 已人工验证：退出后到点弹出，点击冷启动并读到同一任务 ID。需要人工授权和点击，不能进 CI；CI 只跑请求构建与权限映射的单测 | 常驻菜单栏加开机自启，由应用内调度 |
| 全局快捷键唤起延迟 | `NSPanel` 预先创建，测到可输入的时间（目标 < 100ms） | ✅ 中位数 4ms，首次 28ms | — |
| 中文搜索 | 1 万条中英文样本测 trigram + instr | ✅ Quick Find p95 1.5ms，继续搜索 p95 2.9ms；不需要 jieba | 引入 jieba 分词，自建倒排索引 |
| C# 绑定（A2） | 在 macOS 上用 .NET 跑通契约样例、错误、回调、释放 | ✅ macOS + .NET 11，`uniffi-bindgen-cs v0.11.1+v0.31.0`；1000 次创建/释放无泄漏 | 生成器停更或跟不上 UniFFI 时改用 C ABI + P/Invoke |
| WinUI 3 集成（A2w） | 在 Windows 上用同一核心跑通最小列表与回调 | ⏳ 待 Windows 机器 | Windows 线顺延，Mac 线不受影响 |
