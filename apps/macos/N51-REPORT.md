# N51：Jira 只读集成的界面＋应用接线（计划 1 的 Task 6–10）

分支 `w-n51`，基线 main `c3a184b`（N50 已合并）。这一轮把 N50 交付的数据层接进界面：
`ViewID.jira`／`ListIcon.jira`、只读的工单列表、**启用后才显示**的侧边栏入口、设置 › Jira、应用接线。
N50 的 Task 1–5 文件基本原样不动（唯一的例外见下面「与计划的差别」第 4 条）。

核心一行没改：Rust schema、FFI 契约、`CoreTaskStore`、契约样例零改动
（`git diff c3a184b..HEAD -- core/` 为空）。**`ErrandPlatform` 一个字节都没动**（N52 在那儿建 Graph/Teams 新文件，
`git diff --name-only … -- Sources/ErrandPlatform/` 为空）。外部工单不入库、不同步、不算计数/角标、不进小组件、
不进核心查询/搜索/撤销——它们连核心都进不去：`loadPage` 对 `.jira` 在碰核心之前短路。

提交（7 个，一个任务一个，另外两个是补的侧边栏外观测量和自查发现的多窗口修正）：

| 提交 | 任务 |
|---|---|
| `e57c9ca` | Task 6 `ViewID.jira` ＋ `ListIcon.jira` ＋ 只读/标题 plumbing |
| `e3de0c0` | Task 7 列表渲染（JiraPresentation／`.jira` 行／JiraIssueView／loadPage 短路） |
| `5c58941` | Task 8 侧边栏条件入口 ＋ 本地偏好→侧边栏接线（**Review Focus 5**） |
| `b1fc0f5` | Task 9 设置 › Jira（站点/邮箱/token→Keychain/JQL ＋ 本地化状态行） |
| `c722db5` | Task 10 应用接线（工厂/构造/注入/DayClock/设置页） |
| `2ad8605` | 补：在 Errand.app 的外观里量侧边栏那一项（16pt 图标、23pt 行） |
| `8faf5cd` | 修正：侧边栏改用多路订阅，不再占 `onStatus` 单槽（多窗口安全，见下） |

提交范围：`c3a184b..8faf5cd`。

## 先查 Things 怎么做的

`docs/things-reference/README.md` ＋ 参照图先看过，三处照它定：

1. **只读行的字号和行距**：Things 没有「外部工单」列表，最接近的只读行是日历事件行
   （README §Calendar events → Row look，量自 `quickfind-lists-311.png`，1px = 1pt）：
   **13pt 的字、16pt 的行距、没有复选框、不能选中**。`JiraIssueView` 照这一套，
   `TaskListModel.jiraRowHeight == eventRowHeight == 16` 由测试钉住。
2. **右边的到期**：照「有截止日期」列表（`deadlines-list-mac-user.png`，README §列表行）——
   最右边是相对日期，今天到期/已过期是红的。文案复用任务行那一套 `RowFormat.deadline`，不另写一份。
3. **侧边栏图标风格**：`sidebar-icons-colored.jpg` 里每个列表都是**单色实心的简单字形**、16pt。
   Things 没有工单/标签符号（`ThingsSymbol` 里也没有），所以 `ListIcon.jira.symbol == nil`，
   照 `ListIcons` 已有的手绘 CG 路径风格画一张**横着的标签**：左端尖、靠尖处一个镂空的孔，
   颜色取 Jira 自己的蓝 `#2684FF`（深色 `#4C9AFF`），和别的列表图标两两分得开
   （`ListIconsTests.testEveryIconIsDrawnAndLooksDifferentFromTheOthers` 会逐对比位图）。

**外观测量走 AppLookHost**（N24：`swift test` 的外观 ≠ Errand.app）：`JiraLookTests` 已登记进
`AppLookTests.testTheList`，在按刚构建的 Errand 重标 SDK 的 xctest 宿主里跑过；截图探针
`JiraShotProbe` 也自己转进那个宿主再拍。

## 各任务交付了什么

### Task 6 — `ViewID.jira`／`ListIcon.jira`／只读 plumbing

- `ErrandStore/Model.swift`：`case jira`（无参）＋ `description == "jira"` ＋ `init?(key:"jira")`；
  `allowsCreate`/`allowsManualOrder` 都是 false；`MoveDestination(.jira) == nil`（拖不进去）。
  它**不在** `ViewID.system` 里，所以 ⌘1…⌘7 轮不到它，侧边栏也不走 `system(_:)` 那条强制解包的路。
- `ErrandList/ListIcons.swift`：`case jira`（rawValue `"jira"`）＋ `init?(.jira)` ＋ `drawTicket`（手绘标签）。
- `ErrandList/Theme.swift`：`listJira` ＋ 三档状态色 `jiraStatusNew/Doing/Done` ＋ `jiraStatus(_ category:)`。
- `ErrandApp/MainWindowController.swift`：`listKind` 把 `.jira` 归 `.filtered`
  → `todo.create`/`note.create`/`edit.paste` 置灰、`todo.move_copied_here` 回 `cannotTakeItems`。
- `ErrandApp/AppCommandHandler.swift`：`takesCopiedItems(.jira) == false`（⌥⌘V 放不进来）。
- 字符串：`view.jira`（两种语言都是「Jira」）。标题由 `RowFormat.listTitle` **现有的默认分支**给出
  （`localizer["view.\(description…)"]`），所以 `RowFormat.swift` 不用改，见「与计划的差别」第 1 条。

### Task 7 — 只读工单列表

- 新建 `ErrandList/JiraRows.swift`：`JiraPresentation{issues}` ＋ `JiraRows.rows(_:section:today:)`。
  行 id `jira:<KEY>`、`kind = .jira`、`row.jira = issue`、`row.deadline` 由 `duedate` 经 `RowFormat.deadline` 算，
  `row.jiraSpoken` 是读屏文案（工单号、摘要、状态，有到期再加上到期）。
  **一条都没有时给一行 `.notice` 空态**（`jira.empty`），不是一片白。
- 新建 `ErrandList/JiraIssueView.swift`：`JiraIssueView`（只读行）＋ `JiraEmptyView`（空态那一行，
  和「移出列表」的提示条不同：**没有「好」按钮**）。
- `TaskListModel`：`Row.Kind.jira`、`Row.jira`/`Row.jiraSpoken`、`init(…jira:)`、`placeJira`、
  `jiraRowHeight = 16` 和 `height(ofRowAt:)` 的分支。
- `TaskListOrganize.loadPage`：`if view == .jira` **在查核心之前**返回空的 `ViewResult`，
  同时清掉头部（标签筛选条、以后的项、已归档分组都不属于这一页）。
- `TaskListView`：`jira: JiraIssuesProviding?`（didSet 订阅→refresh，接上时若正开着这一页就 `listOpened()`）、
  `jiraPresentation()`、cell factory 的 `.jira` 分支（`onOpen → jira?.open(issue)`）、
  `.notice` 在 `.jira` 页用 `JiraEmptyView`、`detach()` 退订、`show(.jira)` 通知 `listOpened()`。
- `PrintDocument`：`.jira` 不打印（和事件一样）。
- 只读守卫复用现成的：`shouldSelectRow` 只放 `.task`/分组标题/「显示更多」，
  `pasteboardWriterForRow` 只给 `.task`，`select.all` 拿不到工单，侧边栏计数里没有 `.jira`。

**核心不服务这个键，已验证**：`testTheTitleFallsBackToTheLocalizedListName` 先断言
`store.query(.jira)` 真的抛错（FFI 对未知视图键回 `unknown("view",…)`，不 panic），
再断言表格的读屏标题是本地化的「Jira」——也就是 `title(of:)`（TaskListView.swift:1890）
`try?` → nil → `RowFormat.listTitle` 那条回退路。**没有改 CoreTaskStore**。

### Task 8 — 侧边栏条件入口（Review Focus 5）

- `SidebarModel`：`init(…jiraEnabled: Bool = false)` ＋ `public var jiraEnabled`（变了才 rebuild）。
  `rebuild` 里 `if jiraEnabled` 时**单独构造**一个 Item 追加成 `fixed` 的最后一组：
  `Item(view: .jira, title: L10n["view.jira"], count: nil, depth: 0, progress: nil, isCollapsed: false, icon: .jira)`。
  **不走 `system(_:)`**——那条路的 `systemTitles[view]!` / `ListIcon(view)!` 只认七个系统视图。
  位置：收件箱 · 今天/计划/随时/某天 · 日志/垃圾箱 · **Jira** ──横线── 自己的项目/领域。
- `SidebarViews`：新增三成员协议 `JiraSidebarSource{isEnabled, subscribe, unsubscribe}`
  （ErrandSidebar 不依赖 ErrandApp，见「与计划的差别」第 3 条）；
  `SidebarController.init(…jira:)` ＋ `public var jira`（可后接），订阅 → `reload()`，`detach()` 按 token 退订；
  `reload()` 每次读 `jira?.isEnabled ?? false` 传给模型。
- **自查发现并修掉的一个真问题（`8faf5cd`）**：第一版按计划挂 `JiraService.onStatus`，
  那是**单槽**回调，而主窗口可以开好几个（M2）。两个窗口各挂一次就会后挂的覆盖先挂的；
  更糟的是先关的那个窗口 `detach()` 时把槽还原成自己记下的旧值，**另一个窗口的侧边栏从此不再跟着开关变**。
  改成用 N50 本来就有的多路 `subscribe`/`unsubscribe`（`setEnabled` 走 `notify()`，订阅者照样收到），
  和这里订阅数据源的方式一致，不用改 N50 的任何代码。
  `testTwoSidebarsBothFollowTheSwitchAndDetachingOneKeepsTheOther` 钉住这一条。
  设置页仍是 `onStatus` 的唯一消费者（一个应用只有一个设置窗口），那处的链式追加也就去掉了。
- 这是**本地偏好 → 侧边栏**的新接线：拨动开关只写 `JiraPreferences.enabled`，
  `testToggleRebuildsSidebar` 断言全程 `store.sidebar()` 快照相等（一个字节的核心变更都没有）。

### Task 9 — 设置 › Jira

`SettingsWindow`：`init(…jira: JiraService? = nil, secrets: SecretStore = KeychainSecretStore())`，
tab identifier `settings.tab.jira`、SF Symbol `ticket`，`jiraPane()` 照 `calendarPane` 的 stack-view 模式：

- 总开关 → `jira?.setEnabled` ＋ 落本机偏好 ＋（经 Task 8 的接线）侧边栏跟着显隐；
- 站点／邮箱 → `JiraPreferences`；JQL 是多行 `NSTextView`（等宽 12pt，关掉智能引号/破折号替换）；
- **API token → Keychain**：`secrets.set(text, service: JiraRestStore.secretService, account: JiraRestStore.secretAccount)`
  （就是 `"jira"`/`"token"`），清空就 `delete`。**不写 UserDefaults、不写核心设置表**；
  也**不把存着的 token 读回输入框**（占位文字说明它存着，秘密不进界面）；
- 「验证 / 刷新」→ `jira?.reload()`；改字段（编辑结束，不是每敲一个字）也刷一次；
- 状态行读 `service.status`，挂 `service.onStatus`（同样是追加），按 `JiraStatus`/`JiraError` 分支取本地化文案：
  `.disabled`/`.needsConfiguration`/`.loading`/`.ready(count)` 各有文案；
  `.error` 再按 `lastError` 分：401/403 凭证失效、429 限流、其他 http 带状态码、decoding/network 带细节，
  **`.http(400, msg)` 原样透传 Jira 的 `errorMessages`**（Review Focus 2 在界面这一侧也钉住了）。
  出错时状态行是红的。`select(tab:)` 和窗口重新成为 key 时都 `refreshJira()`。

### Task 10 — 应用接线

`ErrandApplication`：
- `AppServices.jira: (URL?) -> JiraService`，默认就是 N50 报告里那条构造链
  （`RetryingHTTPClient(inner: URLSessionHTTPClient())` ＋ `KeychainSecretStore()` ＋ `JiraPreferences(library:)`；
  `JiraRestStore` 认得出退避客户端，不会重复包）；
- `public private(set) var jira: JiraService?`，在 `applicationWillFinishLaunching` 的 `if !smoke` 里构造
  （`library == standard ? nil : library`）——**`--smoke` 不构造**，不读钥匙串、不出网；
- `wire(window)`：`window.list.jira = jira` ＋ `window.sidebar.jira = jira`（多开的窗口也接）；
- `dayClockEvent` → `jiraClock(event, dayChanged: report.dayChanged)`：`jira?.clock(event)`
  （服务内部判断轮询间隔，默认 300 秒；`.launch/.wake/.timeZoneChanged` 立刻取），跨日另外 `jira?.dayChanged()`；
- 设置页传 `jira: jira`；`extension JiraService: JiraSidebarSource {}`（协议在 ErrandSidebar，conformance 在这边）；
- 退出不用特别停：JiraService 没有自己的定时器，全靠 DayClock，`dayClock.stop()` 就够了。

## Review Focus 5：测试 ＋ revert-check

测试在 `Tests/ErrandSidebarTests/SidebarJiraTests.swift`（9 个），端到端那一遍在
`Tests/ErrandAppTests/JiraWiringTests.swift`，外观那一遍在 `JiraLookTests`。

| 测试 | 钉住什么 |
|---|---|
| `testJiraShownWhenEnabled` | 启用 → 侧边栏出现「Jira」（标题、`.jira` 图标、count 为 nil、depth 0） |
| `testJiraHiddenWhenDisabled` | 关着 → `items`/`rows` 里都没有它 |
| `testJiraIsOffByDefault` | 不传 `jiraEnabled` 的调用方照旧没有这一项 |
| `testToggleRebuildsSidebar` | 拨动开关 → 出现/消失/再出现，**全程核心快照相等** |
| `testTheTableReloadsWhenTheSwitchFlips` | 表格行数 +2（空行＋Jira 行）、选中跟着走；关掉后不选中任何一行 |
| `testJiraSitsAfterTheFixedListsAndBeforeOwnLists` | 在日志之后、自己的领域之前，横线还在它后面 |
| `testAttachingJiraLaterWorksAndDetachingStopsTheSubscription` | 启动后才接上也能用；`detach()` 后不再跟着变 |
| `testTheSidebarLeavesTheSettingsCallbackAlone` | 设置页挂的 `onStatus` 照样收到，侧边栏不碰那个槽 |
| `testTwoSidebarsBothFollowTheSwitchAndDetachingOneKeepsTheOther` | 多窗口：两个侧边栏都跟着变，关掉一个不影响另一个 |
| `testJiraIsNotADropTarget` | `destination(for: .jira) == nil`，拖放插不进去 |
| `JiraWiringTests.testTheSidebarEntryFollowsTheSwitchInTheRealApp` | 真的应用里拨动开关，侧边栏跟着显隐 |
| `JiraWiringTests.testSettingsGetsTheSameService` | 在设置页拨动开关 → 服务 ＋ 侧边栏一起变 |
| `JiraLookTests.testTheSidebarEntryIsASixteenPointIconOnATwentyThreePointRow` | 应用外观里量：23pt 行、15pt 空行、16pt 图标、13pt 字；关掉后那一行没了 |

**revert-check（改坏一处 → 看红 → 原样恢复 → 再看绿）**：

| 改坏什么 | 看到什么红 |
|---|---|
| `rebuild` 里去掉条件插入（`if false, jiraEnabled`） | **`testJiraShownWhenEnabled` 红**（`XCTAssertFalse failed` → `items` 里没有 `.jira`），另外 8 个用例共 11 处断言红 |
| 反过来：无条件插入（`if true \|\| jiraEnabled`） | `testJiraHiddenWhenDisabled`、`testJiraIsOffByDefault`、`testToggleRebuildsSidebar`（「关掉就消失」）红，共 7 处 |
| `wire` 里去掉 `window.sidebar.jira = jira` ＋ `dayClockEvent` 里不转给 Jira | `JiraWiringTests` 9 个里 8 处红（注入、端到端显隐、DayClock、设置页传开关） |
| `attachJira` 不订阅 | `SidebarJiraTests` 10 个里 11 处红（`subscriberCount 0 ≠ 2`、开关拨了侧边栏不动） |

每次都原样恢复并重新跑绿（`SidebarJiraTests` 10、`JiraWiringTests` 9），恢复后的绿在下面的全套里。

其他任务的 revert-check：

| 任务 | 改坏什么 | 看到什么红 |
|---|---|---|
| 6 | `allowsCreate` 的 false 列表里去掉 `.jira` | `ViewIDJiraTests.testJiraIsReadOnly` 红 |
| 7 | 去掉 `loadPage` 的 `.jira` 短路 | `JiraListControllerTests` 多处红，并且**核心报错后行数组越界崩**（`Index out of range`）——正好说明这条短路是必需的 |
| 9 | 400 那一支改成套上「Jira 返回错误（400）：…」 | `testTheBadRequestMessageIsShownVerbatim` 红（透传断言） |
| 9 | token 不写 Keychain | `testTokenGoesToKeychainNotDefaults` 红（`"saved-token" ≠ "brand-new-token"`） |

## 界面长什么样（AppLookHost 量的）

截图：`ERRAND_JIRA_SHOTS=<目录> swift test --filter JiraShotProbe`，在 AppLookHost 里拍，
浅色/深色各一张：`errand-jira-{list,empty,settings,sidebar-off}-{light,dark}.png`（共 8 张，
已按仓库惯例放进 `docs/things-reference/`，并在它的 README 里加了一节说明哪些照 Things、哪些是 Errand 自己的）。
窗口 `orderBack`，不抢前台；工单全是假的，不出网、不碰用户的钥匙串。

**列表行**（`JiraLookTests`，浅深各一遍）：

| 量到的 | 值 | 依据 |
|---|---|---|
| 行高 | **16**（`jiraRowHeight == eventRowHeight`） | Things 只读事件行 |
| 字号 | **13** | 同上 |
| 左边距 | 状态色点从 **56**（`ListMetrics.leading`，复选框那条线）开始 | `list-today.jpg` |
| 状态色点 | **6pt** 圆，离工单号 6 | Errand 自己的（Things 的事件行是时间/小竖条） |
| 工单号 → 摘要 | 6 | 事件行的时间 → 标题也是 6 |
| 摘要 → 到期 | 至少 12，摘要先截断 | Errand 自己的 |
| 右边距 | 到期右沿在 **宽 − 45**（`ListMetrics.trailing`），±2 抗锯齿容差 | 「有截止日期」列表 |
| 复选框 | 没有：线左边 4pt、20pt 处都是正文底色 | 只读 |

三档状态色（`Theme`，浅色/深色）：待办 `#6B778C`/`#8C9BAB`、进行中 `#0052CC`/`#579DFF`、完成 `#00875A`/`#4BCE97`；
列表图标 `#2684FF`/`#4C9AFF`。窄窗口（420pt）里重量一遍：到期仍靠右边距，摘要截断后两者之间留出空。

**取色踩到一个新坑**（比 `CalendarLookTests` 记的那两条更进一步，已写进 `JiraLookTests` 的注释）：
`bitmapImageRepForCachingDisplay` 给的位图带的是**这台显示器的 ICC**（`rep.colorSpace`，本机实测 "DELL U2724DE"），
饱和色画进去会换算一次——纯蓝 `#0052CC` 的红分量从 0 变成 0.18，中性色几乎不变。
所以那边比 `bg`/灰底块（近中性）能直接对上，这里比状态色对不上，`usingColorSpace(.sRGB)` 也换不回来。
**办法：期望色换算到 `rep.colorSpace` 再比**（实测差 ≤0.002）；同时把 token 的十六进制单独钉一遍，
改了 token 不会「画的和期望一起变」还照样绿。

**侧边栏**：Jira 自己一组，接在日志/垃圾箱后面、横线前面；行高 **23**、和上一组之间 **15** 的空行、
图标 **16pt**、字 **13pt**（都是 Things 侧边栏现成的节奏，没有新数值）。选中是圆角灰底，不是系统蓝。
关着的时候整组消失（`errand-jira-sidebar-off-*.png`）。

**空态**：一行 `.notice`（77pt），13pt 的淡灰说明从 56 那条线开始、离行顶 8，**没有「好」按钮**。

**设置 › Jira**：tab 在「日历事件」后面，图标 `ticket`；开关 → 说明 → 站点/邮箱/API token 三行
（标签列 96pt、输入框 320pt）→ JQL 多行框（424×72，等宽 12pt）→「验证 / 刷新」→ 状态行；
说明和状态行最宽 500pt 自动换行。token 框是 `NSSecureTextField`，存过 token 时占位文字是
「已存在钥匙串里，输入即替换」。**JQL 那个框有个坑**：裸 `NSTextView()` 的文本容器宽度是 0，
不设 `widthTracksTextView` 一个字也排不出来——第一版截图就是空的，修好后由
`testFieldsPersistToPreferences` 里的 `numberOfGlyphs > 0` 钉住。

## 加的字符串（23 个键，zh-Hans ＋ en 都有）

`view.jira`、`jira.empty`、`jira.issue.spoken`、`settings.tab.jira`、
`settings.jira.{enabled,note,site,email,token,token.saved,token.placeholder,jql,verify}`、
`settings.jira.status.{no_service,disabled,not_configured,loading,ready,credentials,rate_limited,http,decoding,network}`。

`scripts/unused-l10n-keys.py --check` 干净（无死键、两种语言键集合一致）。
**没有加 `jump.jira`**：Jira 不进 Quick Find 的特殊列表（那超出 Task 6–10 的范围），
加了会被判成死键。读屏文案复用现成的 `section.spoken_pair`，不另开一个键。

## 与计划的差别（都是建造时的判断，逐条说明）

1. **`RowFormat.swift` 没改**。`listTitle` 的默认分支已经是 `localizer["view.\(description…)"]`，
   `.jira` 直接落到 `view.jira`；再加一条 `.jira` 分支是重复代码。`ListIconJiraTests.testJiraTitleLocalized`
   钉住两种语言都回「Jira」。
2. **`KeyDispatcher.swift` 没改**。`ViewID → ListKind` 的映射其实在 `MainWindowController.listKind`
   （`KeyDispatcher` 只有 `ListKind` 枚举和 `onlyIn`/`notIn`/`cannotTakeItems` 表，`.filtered` 已在表里）。
   所以改的是 `MainWindowController`；另外 `AppCommandHandler.takesCopiedItems` 和
   `Model.MoveDestination.init?` 是对 `ViewID` 穷尽的 switch，加了 case 必须补上（都补成「不接受」）。
3. **`SidebarController` 收的是 `JiraSidebarSource`（三成员协议），不是 `JiraService`**；
   而且**用 `subscribe`/`unsubscribe`，不是计划写的 `onStatus`**。
   前半条是分层：ErrandSidebar 不能依赖 ErrandApp（会成环，`ErrandSidebarTests` 也不依赖 ErrandApp）；
   协议放在 ErrandSidebar，`extension JiraService: JiraSidebarSource {}` 放在 ErrandApp——
   三个成员 `JiraService` 本来就都有（后两个来自 `JiraIssuesProviding`），conformance 是空的。
   后半条是修 bug：`onStatus` 单槽在多窗口下会互相覆盖／抹掉，详见 Task 8 那一段。
4. **`JiraService` 加了一个 `public private(set) var lastError: JiraError?`**（成功/关着时 nil）。
   这是这一轮唯一改到 N50 文件的地方，**纯追加、不改任何既有行为**（N50 的 19 个服务用例照旧全绿）。
   原因：任务书要求设置页状态行按 `JiraStatus`/`JiraError` 分支接 en/zh-Hans，而 `status` 里的
   `.error(String)` 只有已拼好的中文兜底文案；不留结构化错误就只能拿字符串去反推分支，又脆又假。
5. **`dayClockEvent` 里抽出一个 `jiraClock(_:dayChanged:)`**。磁盘库跟着系统时钟走
   （`store.advance(to:)` 被核心拒绝：`invalid_argument: this library follows the system clock`），
   跨日那一支没法在真的应用里靠改日期测到；抽成方法后可以直接喂 `dayChanged: true`，
   并且断言「间隔没到时纯 tick 不取、跨日就取」。`dayClockEvent` 从 private 改成 internal，测试直接调。
6. **`Row` 没有 `jiraStatusColor`**：状态色由 `Theme.jiraStatus(row.jira!.statusCategory)` 在画的时候取，
   `Row` 保持 Sendable、不装 `NSColor`（计划里也允许「或 Sendable 色值」）。多了 `jiraSpoken` 给读屏。
7. **空态用 `.notice` 行 ＋ 新的 `JiraEmptyView`**，不复用 `MovedOutView`——那个带「好」按钮，
   空态没有可确认的东西。
8. **`SettingsWindowController` 多一个 `secrets: SecretStore = KeychainSecretStore()` 参数**
   （计划只写了 `jira:`）：token 要写 Keychain，得有存储对象；测试传 `InMemorySecretStore`。
9. 计划之外还动了这些文件，都是加 case/登记必须的：`PrintDocument.swift`（`.jira` 不打印）、
   `Theme.swift`（新颜色 token）、4 个已有测试里对 `Row.Kind` 穷尽的 switch
   （`GroupedListTests`/`ListTogglesTests`/`AllProjectsTests`/`AreaUpcomingTests`）、
   `ListIconsTests`（新图标要在那张对照表里有一行）、`AppLookTests`（登记 `JiraLookTests`）。

**一个观察（没有改，超出范围）**：正开着 Jira 页时把功能关掉，侧边栏入口消失，但那一页还开着，
显示空态文案（「请在设置 › Jira 里检查…」）。Things 的垃圾箱也是「正开着就留着」，
这里保持严格的「启用后才显示」，没有自动跳走。

## 测试清单（新增 57 个用例）

| 文件 | 用例数 | 覆盖 |
|---|---|---|
| `Tests/ErrandStoreTests/ViewIDJiraTests.swift` | 4 | 字符串往返、只读标志、不是系统视图、别的键照旧 |
| `Tests/ErrandListTests/ListIconJiraTests.swift` | 4 | 图标映射/颜色/无官方符号、浅深都画出东西、标题本地化、`.jira` 归 `.filtered` 且命令置灰 |
| `Tests/ErrandListTests/JiraListControllerTests.swift` | 13 | loadPage 短路、标题回退（核心真的抛错）、只读（不能选/不能拖）、key/摘要/状态/到期、过期标红、点开跳浏览器、空态、⌘A 拿不到、计数不变、变更重查、打开通知服务、别的列表不显示、退订、不打印不复制 |
| `Tests/ErrandListTests/JiraLookTests.swift` | 4 | 行高 16/字号 13、状态色点位置与颜色（浅深）、到期靠右且摘要让位（900/420pt）、侧边栏 23/15/16/13 |
| `Tests/ErrandSidebarTests/SidebarJiraTests.swift` | 10 | 见上面 Review Focus 5 那张表 |
| `Tests/ErrandAppTests/JiraSettingsTests.swift` | 12 | tab 存在、开关落盘、字段落偏好、JQL 真的排出来、token 进 Keychain 不进 defaults、token 不回显、状态行五种、400 透传、英文也本地化、验证按钮取数、改字段刷一次、没接服务也不崩 |
| `Tests/ErrandAppTests/JiraWiringTests.swift` | 9 | 工厂、注入列表＋侧边栏（含多窗口）、端到端显隐、取数后显示行、tick 间隔/wake 强制、关着不取、跨日、设置页同一个服务、`--smoke` 不构造 |
| `Tests/ErrandAppTests/JiraShotProbe.swift` | 1（探针，默认跳过） | 8 张截图 |

## 验证

全部命令都在**最终代码**（`8faf5cd`）上实际跑过。

| 命令 | 结果 |
|---|---|
| `cd core && cargo test --no-fail-fast` | **753 passed / 0 failed**（63 个测试二进制），核心零改动 |
| `cargo clippy --all-targets -- -D warnings` | 干净，无警告 |
| `cargo fmt --check` | 干净，无输出 |
| `scripts/swift-test.sh`（第 1 次） | **1759 tests, 0 failures, 68 skipped** |
| `scripts/swift-test.sh`（第 2 次） | **1759 tests, 0 failures, 68 skipped**，跳过名单与第一次逐条相同 |
| `scripts/csharp-binding-smoke.sh` | **58 passed / 58**，契约样例零改动 |
| `scripts/app-smoke.sh` | `app smoke: ok`（签名校验、写入/复跑、后台启动、第二实例交接、并排两个库、重启恢复窗口） |
| `scripts/unused-l10n-keys.py --check` | 干净（无死键，两种语言键集合一致） |

两次全套都按要求每 10 秒 `caffeinate -u -t 1` 保持显示器唤醒（`caffeinate -d` 无效这条照办）。
分目标（两次相同）：ErrandAppTests 762、ErrandListTests 493、ErrandPlatformTests 165、
ErrandCoreStoreTests 86、ErrandSidebarTests 75、ErrandIntentsTests 58、ErrandCommandsTests 46、
ErrandWidgetsTests 38、ErrandQuickFindTests 21、ErrandStoreTests 10、ErrandCoreTests 5。
基线（N50）是 1702/67，这一轮 +57 个用例、+1 个截图探针。

**跳过的 68 个（按名字）**：66 个是 `*ShotProbe` 截图探针（含这一轮新增的
`ErrandAppTests.JiraShotProbe.testCaptureLightAndDark`），只有设了对应环境变量才跑；另外两个是
`ErrandAppTests.DisplayGuardTests.testTheSkipCarriesTheReason`（**反过来**的守卫：只有显示器不可用时才检查，
这两次显示器一直醒着所以跳过）和 `ErrandAppTests.JumpStartScreenshot.testCaptureLightAndDark`（要 `ERRAND_SCREENSHOT_DIR`）。
**这两次没有任何等行高/动画的用例被跳过。**

**中间几轮的插曲（如实记一笔）**：改动过程中还跑过四轮全套，都是 0 failures，但其中三轮撞上了**锁屏**
（`caffeinate -u` 能防熄屏，防不了锁屏），`requireAwakeDisplay` 的用例按契约**自己跳过**而不是假红。
被跳过的显示用例按名字是：`ErrandAppTests.GetInfoTests.testTheKeysReachTheDialog`、
`ErrandAppTests.NewTaskUserPathTests.testNewTasksEndedBySidebarClickOrReturnKeepTheirCellsFullHeight`、
`ErrandAppTests.PopoverAnchorTests.{testOnScreenTheDatePanelTouchesTheSelectedRow,
testReminderOnTheOpenCardEditsTheCardsDateField, testTheCardDateIconsTurnIntoFieldsAndTheDropdownHangsBelowThem}`、
`ErrandAppTests.TagEditorTests.testApplyingATagInTheEditorShowsItInTheOpenCardRightAway`、
`ErrandAppTests.ThingsLayoutTests.{testTheOpenCard, testTheOpenCardMakesRoomAroundIt, testTheChecklistInTheCard}`、
`ErrandListTests.CardTagFieldTests.testTheTagIconTurnsIntoAnInlineFieldWithADropdownInsteadOfAPopover`、
`ErrandListTests.ChecklistInteractionTests`（8 个）、
`ErrandPlatformTests.QuickEntryLayoutTests.testPressingTheStripTracksUntilTheMouseIsReleased`。
屏幕恢复后重跑，上面这些全部真的跑到并通过——最后两次全绿就是在这种情况下拿到的。

### 没碰用户数据

- 没动 `~/Applications/Errand.app`、`~/Library/Application Support/Errand`、app.errand.dev defaults；
  没前置任何窗口、没开系统设置。界面测量全在 AppLookHost 里（`orderBack`），冒烟脚本用自己的临时目录。
- **没往用户的钥匙串写任何东西**：单测一律 `InMemorySecretStore`；`app-smoke` 启动的是试用库，
  `JiraPreferences.enabled` 默认 false，`JiraService.init` 走 `.disabled` 分支，连读都不读 Keychain。
- 没有新建提醒（不占那 100 个待通知名额）。
- 每次 revert-check 都当场原样恢复并重新跑绿；工作区干净，没有留下被改坏的源码。