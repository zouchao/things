# N53：Teams 只读集成的服务＋合并＋接线（计划 2 的 Task 5–7）

分支 `w-n53`，基线 main `0fbc725`（N51 的 Jira UI＋接线、N52 的 Teams 数据层都已合并）。
这一轮把 N52 的数据层接进应用：**Teams 会议现在真的出现在「今天／计划／明天／任意日期页」的事件块里**，
和 Apple 日历事件同一块、同一种行，点开跳 Teams。只读，不入库。

核心一行没改：Rust schema、FFI 契约、`CoreTaskStore`、契约样例零改动。
**N52 的五个 `ErrandPlatform` 文件一个字节都没动**（`GraphAuth`/`GraphAuthenticator`/`TeamsPreferences`/
`GraphEventMapping`/`TeamsGraphStore`），只按它的「给 N53 的接口约定」消费。
**N51 的 Jira 接线照旧**：`window.list.jira`、`window.sidebar.jira`、`jiraClock`、设置页 Jira 页都在，
Teams 是加上去的一页、一条工厂、一个属性，不是替换。

提交（3 个，一个任务一个）：

| 提交 | 任务 |
|---|---|
| `bc772b9` | Task 5 TeamsService（F1 窗口外按需抓／F2 不自动登录／F3 保留缓存） |
| `01e08ca` | Task 6 CombinedEventsProvider（Apple＋Teams 合并、点击路由、订阅 fan-in） |
| `2696aca` | Task 7 设置页 Teams 页＋应用接线＋本地化＋回调 scheme 注册＋Look |

范围：`bc772b9..2696aca`（基线 `0fbc725`）。报告本身是紧随其后的一个提交。

## 先查 Things 怎么做的

`docs/things-reference/README.md` 的「Calendar events (N45)」一节已经把所有判据钉过了
（2803583「Connecting Your Calendars」、2978194、4001304、3340494，Mac 发布说明 3.0.0 / 3.0.3；
图 `list-today.jpg`、`list-upcoming.jpg`、`quickfind-lists-311.png`，最后一张 1px = 1pt）：

- 今天／明天：**一整块**浅灰圆角底（`#F6F7F8`）在任务上面；计划里**没有块**，事件直接挂在每天标题下。
- 一行 **13pt 字、16pt 行距**，块上下各 **8pt** 内边距，块下面到任务 **28pt**。
- 左边是**日历颜色**的开始时间，右边灰色标题；全天画 3×8 的小竖条（也是日历颜色），全天/跨天续日在前。
- 没有复选框、不能选、不能拖；不算进侧边栏数字和角标、不进小组件；已拒绝的事件不显示。

**Teams 会议照抄这一整套，不新造一种行。** Things 没有 Teams／外部日历的界面可对照（它只读 Apple 日历，
Google/Exchange/Outlook 要先同步进 Apple 日历），所以「Teams 会议和 Apple 事件混在同一个块里」这件事
没有 Things 的图可依；Errand 自己的决定是：**同块同行，来源只靠日历颜色区分**（Teams 紫
`GraphCalendar.color` = 0.38/0.40/0.78，sRGB `#6166C7`），不加徽章、不加图标、不改行高。
设置页那一页 Things 也没有图（2803583 只有文字），结构照 Errand 自己的 `calendarPane`／`jiraPane`。
量出来的值见下面「合并后的事件块长什么样」。

## 各任务交付了什么

### Task 5 — `ErrandApp/TeamsService.swift`

```swift
public enum TeamsStatus: Equatable { case disabled, needsLogin, loading, ready, error(String) }

/// 服务要的两个缝：真实实现就是 N52 的 TeamsGraphStore / GraphAuthenticator（extension 认下来，不改它们）。
@MainActor public protocol TeamsEventStoring: CalendarEventStore {
    func fetch(from: Date, to: Date) async throws
    func joinURL(for eventID: String) -> URL?
}
@MainActor public protocol TeamsAuthenticating: AnyObject {
    var isLoggedIn: Bool { get }
    func login() async throws
}
extension TeamsGraphStore: TeamsEventStoring {}
extension GraphAuthenticator: TeamsAuthenticating {}

@MainActor public final class TeamsService: CalendarEventsProviding {
    public init(store: TeamsEventStoring, auth: TeamsAuthenticating, preferences: TeamsPreferences,
                now: @escaping () -> Date = Date.init, pollInterval: TimeInterval = 300,
                window: (before: Int, after: Int) = (1, 8))
    public func events(on day: LocalDay) -> [CalendarEvent]
    public func subscribe(_:) -> UInt64;  public func unsubscribe(_:)
    public func open(_ event: CalendarEvent)          // store.joinURL → openURL，只跟 https
    public func dayListOpened()                        // 确保窗口抓过；**不登录**
    public var isEnabled: Bool;  public func setEnabled(_ on: Bool)   // **不登录**
    public var isSignedIn: Bool                        // 计划外新增：设置页的账号行
    public func login() async                          // 唯一的浏览器入口（设置页按钮）
    public func reload();  public func reloadAndWait() async
    public func clock(_ event: SystemEvent);  public func dayChanged()
    public private(set) var status: TeamsStatus
    public private(set) var lastError: Error?          // 计划外新增：设置页按分支接 en/zh-Hans
    public var onStatus: (() -> Void)?
    public var openURL: (URL) -> Bool;  public var log: (String) -> Void
}
```

**与计划的签名差别（建造者决定）**：计划写 `init(store: TeamsGraphStore, auth: GraphAuthenticator, …)`。
两个都是 `final class`，直接收具体类型的话测试必须造整条真链（假 http＋真 GraphAuthenticator＋
InMemorySecretStore），设置页和接线的测试也要各造一遍。这里改成两个小协议（各 2–3 个成员），
`TeamsGraphStore`/`GraphAuthenticator` 用 extension 认下来——**调用方一个字都不用改**（Task 7 的工厂
就是 N52 约定里那段代码），而测试能用 `FakeTeamsStore`（照 `FakeCalendarStore`）＋`FakeTeamsAuth`。
这也和仓库既有的缝一致（`CalendarEventStore`、`JiraIssueStore` 都是协议）。

三个计划外新增，都是必需的：
- `lastError: Error?`：`status` 里的 `.error(String)` 只有拼好的兜底文案（中文），设置页要按
  `TeamsGraphError` / `GraphAuthError` 分支接两种语言，所以结构化的错误也留着（照 `JiraService.lastError`）。
- `isSignedIn`：账号行要显示「已登录／未登录」。**它就是 `auth.isLoggedIn`**，只表示「有凭证可试」，
  刷新失败后仍是 true（N52 的有意设计），所以按钮给「重新登录」而不是从零开始。
- `reloadAndWait()`：`reload()` 只排一个 Task 就返回（界面不阻塞），测试和登录成功那一支要能等它取完。

**F1 的两条路各管一段**（这一条是建造时查出来的，见下面「建造中发现并修掉的两个问题」）：
- **窗口里的天**（today-1 … today+8）由窗口取数负责：`reload()` / 轮询 / 打开列表 / 跨日。
- **窗口外的天**由 `events(on:)` 按需补抓（该天 ±1 天），抓完数据源 fire `onChange` → 服务作废按天缓存
  → 通知订阅者 → 列表重查就读到了。防重入三本账：`inFlight`（**await 之前**就记）、`fetchedDays`、
  `failedDays`。

**F3**：`store.fetch` 失败时缓存一个字节不动（N52 保证），服务只设 `status = .error` ＋ `lastError`，
再作废「按天算出来的那一份」并重读——读到的还是上次抓到的会议。只有从来没抓成功过才是空态。
失败**不**调 `auth.login()`、**不**调 `store.requestAccess()`。

### Task 6 — `ErrandApp/CombinedEventsProvider.swift`

```swift
@MainActor public final class CombinedEventsProvider: CalendarEventsProviding {
    public init(apple: CalendarEventsProviding, teams: CalendarEventsProviding?)
    public func events(on day: LocalDay) -> [CalendarEvent]   // CalendarDay.events(apple + teams, on: day)
    public func subscribe(_:) -> UInt64                       // 一个父 token → 两侧子订阅
    public func unsubscribe(_:)                               // 取消该父 token 的**全部**子订阅
    public func open(_ event: CalendarEvent)                  // calendarID == GraphCalendar.id → teams，否则 apple
    public func dayListOpened()                               // 两侧都调
}
```

`teams == nil` 时行为与只有 Apple 完全一样；这时 Teams 会议也不会被塞给 Apple 日历（那边没有这个事件）。
合并后**再排一次序、再过滤一次**：不信任来源已经排好（有测试专门喂没排没过滤的原始行）。

### Task 7 — 设置页 ＋ 应用接线 ＋ 本地化 ＋ 回调 scheme

**`SettingsWindow.swift`**：`init` 多一个 `teams: TeamsService? = nil`；tab `settings.tab.teams`
（SF Symbol `video`）加在 Jira 后面；`teamsPane()` ＝ 总开关 ＋ 说明 ＋ 账号行 ＋「登录 Microsoft／重新登录」
＋「刷新」＋ 状态行；`refreshTeams()` 随 `onStatus`、切页、窗口成为 key、`showWindow` 重画。
登录按钮 → `Task { await teams.login() }`（**唯一**开浏览器的地方）；拨开关只 `setEnabled`。
状态行按 `TeamsStatus` / `lastError` 分支取文案：401/403 与 `noRefreshToken` → **需要重新登录**（标红），
429 → 限流，别的状态码 → **原样透传 Graph 自己的话**，`URLError` → 连不上，
`GraphAuthError.tokenExchange/.callbackError` → 带 Entra 自己的话（AADSTS 码对排错有用）。

**`ErrandApplication.swift`**：
- `AppServices.teams: (URL?, @escaping () -> NSWindow?) -> TeamsService`。**计划写的是 `(URL?)`**，
  多一个参数是建造者决定：`ASWebAuthenticationSession` 在 macOS 上必须挂在窗口上（计划「留给建造者」
  里就列着这条），而工厂是个静态默认闭包，拿不到应用实例。第二个参数是**懒取**的 anchor 闭包，
  应用传 `{ [weak self] in self?.settings?.window }`，登录按钮就在设置页里，点的时候窗口一定在。
  取不到时退回 `NSApp.keyWindow ?? NSApp.windows.first`。
- 构造链照 N52 的约定一字不改：`OAuthConfig(clientID:)` → `RetryingHTTPClient(inner: URLSessionHTTPClient())`
  → `GraphAuthenticator(tokenClient:web:secrets:config:)` → `TeamsGraphStore(http:auth:zone:)`（不重复包退避）
  → `TeamsService(store:auth:preferences:)`。
- `combinedCalendars: CalendarEventsProviding?`：构造时建**一个** composite，全部窗口共用
  （各自向它订阅，`unsubscribe` 只取消自己那份）。没有日历时（理论上）至少接 Teams。
- `wire`：**`window.list.calendar = combinedCalendars` 替换了原来的 `= calendar`**。Jira 的两行照旧。
- `teamsClock(_:dayChanged:)`（照 `jiraClock`）在 `dayClockEvent` 里调；跨日那一支能单独测。
- `--smoke` 不构造 Teams（和日历、Jira、提醒一样）：不读钥匙串、不出网、不开浏览器。
- 退出没有 Teams 专属的收尾：它没有自己的计时器（轮询挂在 DayClock 上，`dayClock.stop()` 已经停了），
  也没有长连接或后台任务，所以 `shutdown()` 不用改。

**`scripts/build-errand-app.sh`**：`CFBundleURLTypes` 多一个 dict 注册 `msauth.$BUNDLE_ID`
（＝`msauth.app.errand.dev`，和 `OAuthConfig.defaultRedirectURI` 一致）。N52 明确留了这一条：
不注册它 `ASWebAuthenticationSession` 收不到回调，登录永远回不来。
`scripts/app-smoke.sh` 顺手加了一句断言（`plutil -extract CFBundleURLTypes` 里必须有这个 scheme），
免得以后改脚本时静默丢掉。

## Review Focus 4 / 5：测试钉在哪、revert-check 看到了什么

做法都是：改坏一处 → 跑 → 看红 → 原样恢复 → 再看绿（恢复后 `diff` 过，工作区没留改坏的源码）。

| # | 风险 | 测试 | 改坏什么 → 看到什么红 |
|---|---|---|---|
| 4a | 同一天正在抓时重复发请求 | `TeamsServiceTests.testASecondReadWhileTheFetchIsRunningDoesNotStartAnother`、`testTheRefreshAfterAFetchDoesNotFetchTheSameDayAgain` | 去掉 `inFlight` 守卫 → **3 条断言红**：挂起的那次 fetch 期间三次读变成 4 次 fetch（期望 2）；抓完刷新那一遍也多抓一次（3 ≠ 2） |
| 4b | 抓过的天在 later 刷新里被反复抓 | `TeamsServiceTests.testADayFetchedOnDemandIsNotFetchedAgainOnLaterRefreshes` | 去掉 `fetchedDays` 守卫 → 1 条红（3 ≠ 2：列表因别的原因重查一次就又抓一遍） |
| 4c | 窗口里的天被两条路各抓一次 | `TeamsServiceTests.testTheDefaultWindowCoversTodayMinusOneThroughTodayPlusEight`、`testRepeatedReadsOfTheSameDayUseTheCache`；`TeamsWiringTests.testCrossDayTellsTeams` | 去掉「窗口里的天不在 `events(on:)` 里抓」这一条 → 2 条红（读 10 个窗口内的天变成 6 次 fetch；同一天重复读 2 ≠ 1）。**这一条最初就是被 `testCrossDayTellsTeams` 抓出来的**（跨日 6 ≠ 5），见下 |
| 4d | 窗口外一直空 | `TeamsServiceTests.testOutOfWindowDayTriggersOnDemandFetchThenRefreshesSubscribers`、`testPastDayOutsideTheWindowIsFetchedToo` | 去掉 `fetchIfNeeded(day)` → **13 条断言红**（today+30 和 today-40 都不再补抓，订阅者也没被通知） |
| 5a | 点击路由 | `CombinedEventsProviderTests.testOpenRoutesByCalendarID`、`testATeamsEventIsNotHandedToAppleWhenTeamsIsAbsent` | `open` 一律给 `apple` → **5 条红**（Teams 会议没交给 Teams、Apple 那边多了一条、没接 Teams 时会议被塞给日历） |
| 5b | 合并排序/过滤 | `CombinedEventsProviderTests.testMergesAndSorts`、`testTheCompositeSortsAndFiltersEvenWhenASourceDoesNot` | 合起来直接拼接（不过 `CalendarDay.events`）→ **2 条红**（交错顺序错；已拒绝/已取消露出来、全天没排在最前） |
| 5c | 订阅 fan-in | `CombinedEventsProviderTests.testSubscribeFanIn`、`testTwoSubscribersAreIndependent` | ① 只取消第一个子订阅 → 3 条红（Teams 侧留下悬挂订阅，取消后仍被通知）；② 只订阅 Apple → 6 条红（Teams 那边变了列表不知道） |

另外几个 revert-check（钉住 F2/F3 和 Task 7 的硬约束）：

- **F2**：`setEnabled` 里加自动 `auth.login()` → `testNotLoggedInReturnsEmptyAndNeverOpensTheBrowser` 红（logins 1 ≠ 0）；
  设置页 `teamsEnabledChanged` 里加 `teams.login()` → `TeamsSettingsTests.testEnabledDoesNotAutoLogin` 2 条红
  ＋ `TeamsWiringTests.testSettingsGetsTheSameService` 1 条红。
- **F3**：`events(on:)` 在 `lastError != nil` 时返回 `[]`（出错就空态）→ **4 条红**
  （`testFailureKeepsTheCacheAndReportsError`、`testLoginFailureIsReportedAndKeepsTheCache`、
  `testAFailedOnDemandFetchDoesNotHammerTheServer` 两条）。
- **Task 7 注入**：`wire` 改回 `window.list.calendar = calendar` → **8 条红**
  （composite 身份、多窗口共用、今天页少了 Teams 行、块从 `.first/.last` 变成 `.single`、颜色不是 Teams 紫）。
- **Task 7 DayClock**：注掉 `teamsClock(event, …)` → `testDayClockTickDrivesTeams` 2 条红。

## 建造中发现并修掉的两个问题

1. **同一次取数通知了两遍订阅者**。`store.fetch` 成功时自己 fire 一次 `onChange`（N52 的约定），
   服务在 `reloadAndWait` 末尾又 `invalidate()` 一次 → 列表重查两遍。
   改成：成功那一支只 `onStatus?()`（设置页重画），订阅者由数据源那一次通知；失败那一支才补一次通知
   （数据源失败时不通知）。`testSubscribeAndUnsubscribe` 抓到的（2 ≠ 1）。
2. **窗口取数和按需补抓抢同一天**。原来 `events(on:)` 对任何没抓过的天都补抓，包括窗口里的天：
   跨日时 `dayChanged()` 先作废缓存通知列表，列表读今天 → 触发一次补抓，紧接着 `reload()` 又抓一次窗口
   → 一次跨日两个请求。改成**窗口里的天只由窗口取数负责**，`events(on:)` 只管窗口外的天（F1 的原话就是
   「窗口外按需补抓」）。`TeamsWiringTests.testCrossDayTellsTeams` 抓到的（6 ≠ 5）。
   顺带把窗口的天数从 `inFlight/fetchedDays/failedDays` 里去掉——那三本账现在只记窗口外的天，每个都有人读。

## F1 / F2 / F3 的实际行为

- **F1**：默认抓 `today-1 … today+8`（Today／明天／计划的七天全覆盖）。Jump Start 跳到 today+30 或
  today-40：先显示当前缓存（多半空），同时补抓该天 ±1；抓完 `onChange` → 订阅刷新 → 会议出现。
  数据源按范围合并缓存（N52），所以补抓不会清掉已抓的窗口。同一天不会并发抓两遍、抓过不会反复抓、
  抓失败不自己狂重试（等打开列表／手动刷新／轮询）。
- **F2**：`setEnabled` / `dayListOpened` / `events(on:)` / `clock` / `dayChanged` 都不调 `auth.login()`、
  不调 `store.requestAccess()`。开着但没登录 → 列表空态，设置页状态行「还没登录。点『登录 Microsoft』
  就能看到会议。」；token 过期 → 旧会议照常显示，状态行「Microsoft 登录已过期或权限不足，请重新登录。」
  ＋按钮变「重新登录」。用户取消登录窗口不是错误：回到登录前的状态，不再自己弹第二次。
- **F3**：取数失败保留上次缓存 ＋ `status = .error`；只有从来没成功过才空态。行上不加陈旧标记。

## 合并后的事件块长什么样（AppLookHost 量的）

`Tests/ErrandListTests/TeamsLookTests.swift`，已加进 `AppLookTests.testTheList`，
所以它在**Errand.app 得到的系统外观**里也跑一遍（N24：`swift test` 的宿主 SDK 和 app 的不一样）。
今天页：一个任务「买牛奶」＋三行事件（Teams 全天「外出」、Teams 09:00「周会」、Apple 11:00「晨会」）。

| 量到的 | 值 | 判据 |
|---|---|---|
| 三行的顺序 | 外出（全天）→ 周会 09:00 → 晨会 11:00 | 全天在前，其余按开始时间；两边**交错**在一段里 |
| 三行的 `eventBlock` | `.first` / `.middle` / `.last` | **一整块**灰底，不是三块 |
| 第 0 行行高 | 16 + 8 = **24pt** | 行距 16 ＋ 块上内边距 8 |
| 第 1 行行高 | **16pt** | 行距 16 |
| 第 2 行行高 | 16 + 8 + 28 = **52pt** | 行距 16 ＋ 块下内边距 8 ＋ 块到任务 28 |
| 事件块起点 | 表格第 0 行，`minY = 0` | 事件在任务上面 |
| 任务行行高 | **28pt** | 任务行没被动过 |
| 三行的视图类 | 都是 `CalendarEventView` | **没有为 Teams 另做一种行** |
| 全天小竖条 | 块左边内缩 10，宽 3、垂直居中在 16pt 行里 | 照 `CalendarEventView` |
| 小竖条颜色（浅色） | sRGB `#6166C7`（0.38/0.40/0.78），±0.005 | Teams 紫；和这个 Apple 日历的红明显不同 |
| 小竖条颜色（深色） | `Theme.calendarInk(Teams 紫)`（往白里调三成），±0.02 | 深色下提亮，和 Apple 日历同一条规则 |
| 竖条左右各 3–4pt | 块底色 | 竖条只有 3pt 宽，没有变成别的东西 |
| 块左右边 | `ListMetrics.leading`(56) / 宽 − `trailing`(45) | 和复选框那条线、右边距对齐（照 CalendarLookTests） |
| 计划页 | Teams「明天的会」挂在 `day(today+1)` 标题下，`eventBlock == nil` | 计划里没有灰底块 |

取色照 `JiraLookTests` 记下的坑：位图带的是**这台显示器的 ICC**，期望色要换算到 `rep.colorSpace` 再比；
期望色在窗口真正绘制用的外观里解析（`performAsCurrentDrawingAppearance`）；色标本身另外在 sRGB 里
和十六进制钉一遍，改了 `GraphCalendar.color` 不会两边一起变还照样绿。浅色、深色各量一遍。

## 本地化（zh-Hans ＋ en，21 个键）

`settings.tab.teams`、`settings.teams.enabled`、`settings.teams.note`、`settings.teams.account`、
`settings.teams.account.signed_in`、`settings.teams.account.signed_out`、`settings.teams.login`、
`settings.teams.relogin`、`settings.teams.reload`、`settings.teams.status.no_service`、
`settings.teams.status.disabled`、`settings.teams.status.needs_login`、`settings.teams.status.loading`、
`settings.teams.status.ready`、`settings.teams.status.credentials`、`settings.teams.status.rate_limited`、
`settings.teams.status.http`、`settings.teams.status.decoding`、`settings.teams.status.network`、
`settings.teams.status.token_exchange`、`settings.teams.status.callback`。

`scripts/unused-l10n-keys.py --check` 干净（没有死键，两种语言键集合一致）。
事件行本身**没有新字符串**：复用 `calendar.all_day`／`calendar.continues`／`calendar.event.spoken`／
`calendar.from_calendar`（Teams 那一行的 `calendarTitle` 就是 "Teams"，VoiceOver 读「日历：Teams」）。

## client_id：占位 ＋ 注入点

```swift
AppServices.teamsClientIDPlaceholder = "00000000-0000-0000-0000-000000000000"
AppServices.teamsClientID(environment:)   // 读 ERRAND_TEAMS_CLIENT_ID，空/全空白就用占位
```

- 真实值由**用户的 Entra 应用注册**提供，经环境变量 `ERRAND_TEAMS_CLIENT_ID` 注入。
  **不硬编码进任何会同步的表**，也不写 UserDefaults（它不是秘密，但不该跟着用户的库跑）。
- 占位值登录会被 Entra 拒绝（AADSTS700016 之类），服务端的话会原样显示在设置页状态行上——
  这是有意的：用户看得出没配置，而不是一个静默失败的空列表。
- **发布前待办（不在这一轮范围）**：Entra 应用正式注册（public client、authority `common`、
  redirect `msauth.app.errand.dev://auth`、delegated `Calendars.Read` ＋ `offline_access`）、
  正式签名与公证，以及把 client_id 从环境变量改成正式的发布配置。

## 真实登录端到端还差什么

这一轮**没有真的登录过 Microsoft**，也做不了：需要用户的 Entra `client_id` 和一次真人授权。
已经验到的：
- 工厂的整条构造链在真实启动路径里跑通（`app-smoke.sh` 的后台启动会构造 Teams，读一次钥匙串、不出网）；
- 回调 scheme 真的进了包的 `Info.plist`（`app-smoke.sh` 里新加的断言）；
- `ASWebAuthenticator(anchor:)` 拿到的就是设置窗口（`TeamsWiringTests.testTheSettingsWindowAnchorsTheMicrosoftSignIn`
  造一个 `ASWebAuthenticationSession` 但**不 start()**：不开浏览器、不抢前台，
  断言 `presentationAnchor(for:) === settings.window`，并钉住 callbackScheme／authority／scopes）。

还没验的（留给有 client_id 之后）：系统浏览器真的弹出来 → Microsoft 登录页 → 授权 → 自定义 scheme 回调
被 app 收到 → 换取真 token 存进真钥匙串 → `/me/calendarView` 真的回会议 → 会议出现在今天页。
`GraphAuthenticator` 的静默刷新、429 退避在 N52 已用假 http 钉住，真服务端行为仍未验。
## 验证

全部命令都实际跑过。**最终代码上两次全套 Swift 测试都绿**（第 2、3 次；第 1 次是加最后一条
anchor 用例之前的那一版，也绿，但开头有 9 个量显示器的用例被跳过，见下）。

| 命令 | 结果 |
|---|---|
| `cd core && cargo test --no-fail-fast` | **753 passed / 0 failed**（60 个测试二进制），核心零改动 |
| `cargo clippy --all-targets -- -D warnings` | 干净，无警告 |
| `cargo fmt --check` | 干净，无输出 |
| `scripts/swift-test.sh`（第 1 次） | **1917 tests, 0 failures, 77 skipped**（最长目标 ErrandAppTests 237.8s） |
| `scripts/swift-test.sh`（第 2 次） | **1918 tests, 0 failures, 68 skipped**（最长目标 229.7s） |
| `scripts/swift-test.sh`（第 3 次） | **1918 tests, 0 failures, 68 skipped**（最长目标 230.8s） |
| `scripts/csharp-binding-smoke.sh` | **58 passed / 58**，契约样例零改动 |
| `scripts/app-smoke.sh` | `app smoke: ok`（签名校验、**回调 scheme 在 Info.plist 里**、写入/复跑、后台启动、第二实例交接、并排两个库、重启恢复窗口） |
| `scripts/unused-l10n-keys.py --check` | 干净（无死键，两种语言键集合一致） |

1918 = 基线 1847（1918 − 71，按新增用例数倒推）＋ 这一轮的 **71** 个用例：`TeamsServiceTests` 27、`CombinedEventsProviderTests` 12、
`TeamsSettingsTests` 17、`TeamsWiringTests` 12、`TeamsLookTests` 3。第 1 次少一个（1917）是因为
`testTheSettingsWindowAnchorsTheMicrosoftSignIn` 是那一轮开跑之后才加的。
`TeamsLookTests` 在 AppLookHost 里也真的跑过并通过：`AppLookTests.testTheList` 通过，
而那个 runner 会断言 `Test Suite 'TeamsLookTests' passed` 出现在嵌套宿主的输出里（名字写错会跑 0 个）。

### 跳过的用例（按名字）

**第 2、3 次各跳过 68 个，两次完全一样**：66 个 `*ShotProbe` 截图探针（只有设了对应环境变量才跑，
本来就不在常规轮次里）＋ `ErrandAppTests.JumpStartScreenshot.testCaptureLightAndDark`（要 `ERRAND_SCREENSHOT_DIR`）
＋ `ErrandAppTests.DisplayGuardTests.testTheSkipCarriesTheReason`（**反过来**的守卫：只有显示器不可用时才检查，
这两次显示器一直醒着所以跳过）。**没有任何等行高/动画的用例被跳过。**

这两次里它们真的跑了并通过（按名字数）：`ErrandListTests.ChecklistInteractionTests` 8 条、
`ErrandAppTests.CardLayoutTests` 5 条、`ErrandPlatformTests.QuickEntryLayoutTests` 13 条，
`CardTagFieldTests`／`GetInfoTests` 也在内，0 skipped。

**第 1 次跳过 77 个**：同样的 66 个探针 ＋ `JumpStartScreenshot` ＋ `DisplayGuardTests`，
另外 **9 个量显示器的用例被 DisplayGuard 跳过**——跑到它们的时候（17:26:12 和 17:26:22，整轮刚开头）
屏幕还没醒过来。按名字：

- `ErrandPlatformTests.QuickEntryLayoutTests.testPressingTheStripTracksUntilTheMouseIsReleased`
- `ErrandListTests.ChecklistInteractionTests.testADoneItemIsGreyWithoutStrikethroughAndAnOpenItemUsesTheTextColour`
- `ErrandListTests.ChecklistInteractionTests.testAMouseDownAnywhereInTheChecklistGoesToTheChecklistNotTheTable`
- `ErrandListTests.ChecklistInteractionTests.testDraggingOverAnItemsTextDoesNotStartARowDrag`
- `ErrandListTests.ChecklistInteractionTests.testDraggingTheHandleReordersTheChecklistAndNeverStartsARowDrag`
- `ErrandListTests.ChecklistInteractionTests.testEditingADoneItemKeepsItGreyWhileEditingAfterLeavingAfterUndoAndAfterReopening`
- `ErrandListTests.ChecklistInteractionTests.testEscapeDuringARealDragPutsTheItemBackWithoutACommand`
- `ErrandListTests.ChecklistInteractionTests.testTheTableRefusesARowDragThatStartsInsideTheChecklist`
- `ErrandListTests.ChecklistInteractionTests.testTickingAnItemWhileEditingItTurnsTheEditorGreyAndUntickingTurnsItBack`

对策：第 1 次用的是「每 1 秒起一个 `caffeinate -u -t 3`（后台，断言互相重叠）」，整轮期间没有空档，
但**开跑那一刻屏幕本来就是睡着的**，`-u` 的断言要几秒才把它唤回来，头几个量显示器的用例已经跑过去了。
第 2、3 次在开跑前**先热身 12 秒**（同样的重叠脉冲），另外再压一个 `caffeinate -u -t 1200` 的长断言，
上面 9 个用例全部真跑并通过。`caffeinate -d` 无效这条照办，没有用它。

### 没碰用户数据

- 没动 `~/Applications/Errand.app`、`~/Applications/Daybook.app`、`~/Library/Application Support/Errand`，
  也没读写 `app.errand.dev` / `app.daybook.dev` 的偏好（测试全用 `scratchDefaults()` 的内存偏好）。
- 试用运行只经 `scripts/app-smoke.sh`：临时目录 ＋ `ERRAND_DATA_DIR`/`ERRAND_WIDGET_DIR`，
  `open -g -n`（不激活、不抢前台），跑完注销 LaunchServices 并删掉临时副本。没有开系统设置。
- 没有真的登录 Microsoft，所以钥匙串里**没有** `teams` 项（跑完 `security find-generic-password -s teams`
  回「item could not be found」）。构造 `ASWebAuthenticationSession` 的那条用例**不 `start()`**：
  没弹浏览器、没弹钥匙串授权框。
- 没有新建提醒（这一轮不碰提醒），N25 的 100 个待通知槽位一个没占。

## 这一轮明确没做的

- **没有 Teams 侧边栏入口**：会议进的是日历事件块，不是新的智能列表（设计如此，和 Jira 不同）。
  `onStatus` 因此只有设置页一个消费者，不会重演 N51 的多窗口单槽问题（列表走 composite 的多路订阅）。
- **没有「退出登录」按钮**：计划的设置页只列了开关＋登录＋账号/状态行＋刷新。
  `GraphAuthenticator.logout()` 已经存在（N52），但没接界面——换账号目前只能再点一次登录，
  而 `prefersEphemeralWebBrowserSession = false` 会 SSO 回同一个账号。要换账号得先加退出登录，留给下一轮。
- **没有 TeamsShotProbe 截图探针**：计划没要求，外观是 AppLookHost 量的（`TeamsLookTests`）。
- **没有改 `docs/things-reference/README.md`**：Teams 复用 N45「Calendar events」那一节的判据，
  没有新的 Things 判据要记（Things 没有外部日历界面）；Errand 自己的那点决定记在上面「先查 Things」里。
- **Entra 应用正式注册、正式签名与公证**：发布前待办，依赖用户提供 client_id。
