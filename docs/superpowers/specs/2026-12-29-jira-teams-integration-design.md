# Jira / Teams 只读集成设计

日期：2026-12-29
状态：待批准
作者：协调者（与用户对齐后）

## 意图与为什么

用户希望把 **Jira 工单**（自己填 JQL）和 **Teams 会议**（Microsoft Graph）以**只读**方式聚合进 Errand，"就和日历是一样的"。Errand 是用户的任务中枢；把外部工单和会议显示进来，不用来回切工具就能看见今天要做什么、有哪些会。用户已明确选 **A 只读聚合**（不是导入成任务、不是双向同步）。

参照 N45 日历事件的核心原则（`apps/macos/Sources/ErrandStore/CalendarEvents.swift:1-3`）：**核心库不碰外部数据——外部项只活在应用这一侧，不入库、不同步、不参与计数、不进小组件、不算角标；只读显示，点开跳回原工具。**

## 目标

- Jira：设置里填站点 URL＋邮箱＋API token＋JQL；Errand 跑 JQL，结果在一个**专门的只读智能列表**（侧边栏「Jira」）里显示为只读行（key＋摘要＋状态＋到期），点开跳浏览器 `https://<site>.atlassian.net/browse/<KEY>`。
- Teams：Graph OAuth 登录后拉 `/me/calendarView` 的会议，映射成 `CalendarEvent`，**复用日历事件行**显示在 Today／Upcoming 的事件块里，点开跳 Teams／Outlook。
- 只读、不入库、不同步、不算角标；已取消／已拒绝的会议隐藏（和日历一致）。
- 定时刷新＋打开列表时刷新＋手动刷新；无权限／无凭证／出错有清楚的设置态。

## 非目标

- 不做双向同步、不回写 Jira 状态、不在 Errand 里完成/编辑外部项（那是 B/C，将来另议）。
- 不把外部项写进核心 DB、不进核心查询/搜索/撤销、不进小组件、不算角标。
- 不做 Jira OAuth 3LO（个人工具用 API token；**正式上架分发需改 3LO**，见约束）。
- 不做 Teams 多日历选择（先 `/me` 默认日历；可后加）。
- 不做 Jira issue 详情面板（先列表行＋点开跳浏览器）。

## 反目标（做了就算失败）

- 外部项进了核心 DB 或参与了计数/角标/小组件——违背"和日历一样"。
- 在 Errand 里能编辑/完成外部项却 silently 不回写——误导用户以为改了源头。
- 把 API token / OAuth token 明文写进会同步/备份的核心设置表。
- 网络请求阻塞主线程（契约是 `@MainActor` 同步读，必须异步 fetch 进缓存、读缓存）。

## 约束

- **架构纪律**：核心/FFI/界面分层；外部数据只在应用层（ErrandPlatform 数据源＋ErrandApp 服务＋ErrandList 渲染＋ErrandStore 契约）。不改核心 schema、不改 FFI 契约。
- **Jira API**（已查官方 OpenAPI 规范）：`POST /rest/api/3/search/jql`（旧 `/search` 已废弃 CHANGE-2046）；请求体 `{jql, maxResults, fields, nextPageToken}`；**`fields` 必须显式列**（默认只回 id）；JQL 必须 bounded；响应 `issues[].key/fields{summary,status.name/statusCategory.key,assignee.displayName,duedate,priority.name,issuetype.name,project.key}`，翻页靠 `nextPageToken`（7 天过期）＋`isLast`，**没有 total**。认证 API token Basic（`base64(email:token)`，preemptive，无 WWW-Authenticate 挑战；连续失败触发 CAPTCHA）。429＋Retry-After 退避。
- **Jira 政策**：面向客户分发、收集用户 API token 不符合 Atlassian 云应用安全要求；个人/内部工具用 token 没问题。**正式上架前必须改 OAuth 3LO**（`read:jira-work`+`read:jira-user`+`offline_access`，走 `api.atlassian.com/ex/jira/{cloudId}/…`）。本设计按个人工具 token 实现，把 3LO 列为发布前待办。
- **Graph API**：`GET /me/calendarView?startDateTime&endDateTime`（展开后的实例，日期范围视图正确选择；`/me/events` 给 seriesMaster 不合用）；ISO8601，带偏移按偏移否则 UTC；`Prefer: outlook.timezone` 指定返回时区；分页 `@odata.nextLink`；`$top`≤1000。delegated scope **`Calendars.Read`**（Teams 会议就在 calendarView，**不需要 OnlineMeetings.Read**）。event 字段 `subject/start{dateTime,timeZone}/end/isAllDay/isCancelled/responseStatus.response/onlineMeeting.joinUrl/webLink/organizer`。过滤 `responseStatus/response ne 'declined'`＋`isCancelled eq false`。`webLink` 是旧版 OWA 格式需转换；`onlineMeeting.joinUrl` 是 https Teams 链接。限流 10000 次/10 分钟/邮箱、4 并发，429 退避。
- **Graph macOS 认证**：OAuth2 auth code＋PKCE(S256)，public client 无 secret。**authority＝`common`**（用户选定：工作/学校＋个人 Microsoft 账号都要能登）；Entra 注册「Mobile and desktop applications」，supported account types 选「任何组织目录＋个人 Microsoft 账号」，redirect 自定义 scheme（`msauth.<bundle-id>://auth`）或 `http://localhost`。手动 PKCE＋`ASWebAuthenticationSession`（系统浏览器、可 SSO）对只读小工具比 MSAL 轻（MSAL macOS 用内嵌 WKWebView、需代码签名否则 keychain 每次要密码）。token 端点 `login.microsoftonline.com/common/oauth2/v2.0/token`，`offline_access` 才发 refresh_token。
- **凭证存储**：API token / OAuth token 是秘密，存 **Keychain**（这是对日历偏好 UserDefaults 模式的**有意偏离**——日历没有秘密；token 不能进 UserDefaults 明文，更不能进会同步的核心设置表）。非秘密偏好（enabled/site/email/jql）照 `CalendarPreferences` 模式（`ErrandPlatform/SystemCalendarStore.swift:117-153`，UserDefaults.standard＋自定义库 SHA256 前缀）。
- **Strings**：zh-Hans＋en。
- **测试外观**：`swift test` 外观 ≠ Errand.app（N24），UI 测量走 AppLookHost。

## 方案（考虑过的路与选择）

- **方案 1（选定）：照搬日历模式，全在应用层。** 契约在 ErrandStore、数据源在 ErrandPlatform、服务在 ErrandApp、渲染复用 ErrandList。Teams 映射成 CalendarEvent 复用事件行；Jira 走应用层智能列表缝。轻、与"和日历一样"一致、不动核心/FFI。
- 方案 2（否）：核心层外部 ID 映射表＋轮询写者＋外部项入库。那是 B/C 双向同步才需要，改核心 schema＋FFI、要冲突策略、和 UI 争 `Mutex<Core>`。对只读 A 过度设计，违背"和日历一样"。
- 方案 3（否）：混合（Teams 应用层、Jira 入核心）。不一致、更复杂，A 不需要。

用户已选 A（只读、照日历、Graph），即方案 1。

## 设计（how）

### A. Teams 会议（复用事件行）

1. **契约**（ErrandStore）：Teams 会议映射成现有 `CalendarEvent`（`CalendarEvents.swift:44`）。新增 `TeamsEventsProviding`（或直接复用 `CalendarEventsProviding`）。`CalendarEvent.id` 用 Graph event id（occurrence 各不相同），`calendarID="teams"`、`calendarTitle="Teams"`、color 用 Teams 紫或兜底灰；`isDeclined`←`responseStatus.response=="declined"`，`isCancelled`←`isCancelled`。
2. **数据源**（ErrandPlatform）：`TeamsGraphStore`，形状照 `SystemCalendarStore`（`CalendarEventStore` 五成员，`SystemCalendarStore.swift:16-99`），但 `access`＝凭证有无/有效（无系统弹窗），`requestAccess`＝触发 OAuth 流程，`events(from:to:)`＝**从缓存读**（异步 fetch `/me/calendarView` 进缓存），`onChange`＝轮询定时器触发。Graph 客户端：手动 PKCE＋ASWebAuthenticationSession，token 存 Keychain，刷新用 refresh_token。
3. **服务**（ErrandApp）：`TeamsService: CalendarEventsProviding`，照 `CalendarService`（`CalendarService.swift`）：按天缓存、subscribe/unsubscribe、`open(event)` 跳 Teams（默认 `onlineMeeting.joinUrl` https；可选 msteams:// 改写＋失败回退）、`dayChanged()`、`reload()`、`setEnabled`。
4. **合并点**（唯一渲染改动）：新增 `CombinedEventsProvider: CalendarEventsProviding`，聚合 Apple CalendarService＋TeamsService 的 `events(on:)`（按天合并、排序照 `CalendarDay.events`），`open(event)` 按 event-id 来源路由到对应服务，subscribe 两者。`TaskListView.calendar` 接 composite（注入链 `ErrandApplication.swift:496`）。下游行/块/高度/点击全复用（`CalendarRows.swift`、`CalendarEventView.swift`、`TaskListModel.swift:362-406`）。
   - 备选：不建 composite，给 `TaskListController` 加第二个 provider 属性、在 `calendarPresentation`（`TaskListView.swift:382-394`）合并字典。**选 composite**：TaskListView 仍只有一个 provider，改动最小、可扩展。
5. **设置页**：照 `calendarPane()`（`SettingsWindow.swift:445-487`）加 Teams 页：enable 开关＋「登录 Microsoft」按钮＋账号/状态行＋刷新。tab 加在 `SettingsWindow.swift:120` 后，service 经 init 注入（照 `calendar:` :97）。
6. **偏好**：`TeamsPreferences` 照 `CalendarPreferences`（enabled 等非秘密）；token 在 Keychain。

### B. Jira 工单（应用层智能列表）

Jira 工单不绑日期，不能复用事件行；走应用层列表缝（侦察推荐的 seam 2，每块都有日历/特殊列表类比）：

1. **契约**（ErrandStore）：新值类型 `JiraIssue{id,key,summary,statusName,statusCategory,assignee,duedate,priority,issueType,projectKey}`；`JiraIssuesProviding` 协议（`issues()->[JiraIssue]`、subscribe/unsubscribe、`open(issue)`、`reload()`、状态）。
2. **数据源**（ErrandPlatform）：`JiraRestStore`，`POST /rest/api/3/search/jql`，显式 `fields=[summary,status,assignee,duedate,priority,issuetype,project]`，`nextPageToken` 翻页（设上限，如最多 200 条），异步 fetch 进缓存、同步读缓存。`access`＝token 有无/有效（用一次轻量请求验证；注意 CAPTCHA 风险，失败不要狂重试）。
3. **服务**（ErrandApp）：`JiraService: JiraIssuesProviding`，照 CalendarService：缓存、订阅、`open(issue)` 跳 `https://<site>.atlassian.net/browse/<KEY>`、`reload()`、`setEnabled`、错误态。
4. **UI 列表键**：新增 `ViewID.jira`（`ErrandStore/Model.swift:96-118`）**仅作 UI 键**，parse/description/只读标志照特殊列表；**核心不服务它**。
5. **loadPage 短路**：`TaskListOrganize.swift:44` 在查核心前对 `.jira` 返回合成的空 `ViewResult`，再经 `TaskListModel.init` 的新 `JiraPresentation` 参数注入 Jira 行（照 `placeEvents` `TaskListModel.swift:362-379`）。
6. **行/单元格**：新增 `.jira` row kind（`TaskListModel.swift:52`）＋`JiraIssueView`（照 `CalendarEventView.swift`，只读、无复选框、无选中；显示 key＋摘要＋状态色点＋到期）。cell factory 注册（`TaskListView.swift:553-561` 旁）。复用只读守卫（`shouldSelectRow` :441-445、`pasteboardWriterForRow` :1807-1810 已排除非 task）。
7. **侧边栏（用户选定：启用后才显示）**：`SidebarModel.rebuild`（:276-280）**多收一个应用层输入 `jiraEnabled: Bool`**（仍是纯函数，只是输入多了核心快照之外的一项），仅当 enabled 时插入「Jira」组＋`ListIcon` case（`ListIcons.swift:49-54`，注意 `SidebarModel.swift:259` 强制解包）。`JiraPreferences.enabled` 切换时触发侧边栏重建（照现有偏好变更→重建的接线）。`MainWindowController.show`（:456-465）、`listKind`（:312-326，`.jira` 归 `.filtered`）照旧；`title(of:)` 核心查询被绕过、回退 `RowFormat.listTitle`。未启用时侧边栏无 Jira 入口（和回收站按状态显隐一致）。
8. **设置页**：Jira 页＝站点 URL＋邮箱＋API token（密码框）＋JQL（多行）＋「验证/刷新」＋状态行（token 有效/无效/JQL 错误）。照 calendarPane 结构。
9. **偏好**：`JiraPreferences`（enabled/site/email/jql 非秘密，UserDefaults）；token 在 Keychain。

### C. 刷新（复用 DayClock）

`DayClockDriver` 每 60s `.tick`、`.wake`、`.timeZoneChanged`（`DayClockDriver.swift:23-38`）。在 `dayClockEvent`（`ErrandApplication.swift:642-664`，:652 旁）加 `jira?.tick(event)`/`teams?.tick(event)`：服务内部判断是否到了轮询间隔（**默认 5 分钟**），`.wake`/`.timeZoneChanged` 强制刷新（照 :652 日历语义）。手动刷新按钮＋设置改动＋打开列表时刷新。服务生命周期照 `dayClock.stop()`（:709）。

### D. 错误 / 空 / 无权限态

- 未启用：列表/事件块不显示外部项（和日历关着一样）。
- 无凭证/未登录：设置页说明＋登录/填 token 入口；列表空态文案。
- token 失效/JQL 错误/网络错：设置页状态行显示错误（JQL 错误显示 Jira 返回的消息）。429 按 Retry-After 退避，不狂重试（Jira CAPTCHA 风险）。
- 已取消/已拒绝会议隐藏（照日历）。

### F. 建造者审查后的决定（协调者拍板，可被用户推翻）

- **F1 Teams 显示范围＝与日历完全一致**（Today／Upcoming／明天／任意 `.day` 页，含 Jump Start 跳到的过去日期）。抓取窗口默认滚动 today-1 … today+8（覆盖 Today/明天/Upcoming 的 7 天）；**打开窗口外的日子→按需 fetch 该范围→完成后经订阅刷新**（照日历对任意日期可读的语义）。缓存按天，范围扩展时只补 fetch 缺的天。
- **F2 Teams 登录只能由设置页按钮显式触发**，不在 `setEnabled`/`dayListOpened` 自动弹 OAuth（这是对 CalendarService 自动 requestIfNeeded 的**有意偏离**：OAuth 浏览器弹窗比系统权限弹窗更打扰， merely 打开「今天」不该突然弹浏览器）。开着但未登录/token 过期时，列表空态＋设置页报错并给「重新登录」入口，不自动弹。
- **F3 出错保留上次缓存**＋设置页报错；**仅当无缓存时才空态**＋重试。token 过期是最常见失败，旧数据照常显示但设置页明确报错（不误导：设置页状态行是真相来源）。不在行上加陈旧标记（保持只读行简洁）。

### E. 测试

- 假数据源 `FakeJiraStore`/`FakeTeamsStore`（照 `FakeCalendarStore`）：映射、翻页、过滤已拒绝/已取消、错误态单测。
- 服务测试：缓存作废、订阅、open 路由（注入 openURL，不真启动别的应用）、tick 轮询间隔、setEnabled。
- 设置页测试：tab 存在、字段、状态切换。
- Look 测试：JiraIssueView 行高/对齐、Teams 事件块并入日历块，走 AppLookHost（N24）。
- 契约/核心不变：cargo＋csharp-binding-smoke＋app-smoke 全绿（外部项不进核心）。
- 认证流程：PKCE 生成/回调/token 刷新单测（mock URLProtocol）；不真登录。

## 留给建造者

- composite provider 的具体合并/排序/路由实现细节。
- JiraIssueView 的精确视觉（行高、状态色点、到期排版）——照 Things 风格与 CalendarEventView，先量 AppLookHost。
- Keychain 存取封装、ASWebAuthenticationSession 回调接线。
- 轮询间隔/翻页上限的具体常量。
- 本地化文案 zh-Hans＋en。
- Entra 应用注册（client_id、redirect scheme、authority＝common、支持组织＋个人账号）由用户在 Azure 门户配置；设计假定一个已注册的 public client。**真实登录端到端验证依赖用户提供 client_id**；建造期用 mock URLProtocol 测 PKCE/回调/刷新，不真登录。

## 发布前待办（非本设计范围）

- Jira 改 OAuth 3LO（分发安全要求）。
- Teams Entra 应用正式注册与签名。