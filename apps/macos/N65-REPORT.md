# N65：侧边栏去 Jira 独立组＋搜索三页（Jira／Teams／日历）

用户拍板：**Jira／Teams 不在侧边栏单独放图标**；快速查找里各有单独一页；日历也要单独一页。
Base `59b8b2f`（已含 N66／N63／N62）。核心（Rust `core/`）**零改动**，绑定零改动。

提交（分步，未 push／未 merge）：

| 提交 | 内容 |
| --- | --- |
| `a0640a3` | 先红：19 个用例（经现有 API，能编译、真的断言失败） |
| `0900d5d` | 第一批转绿：侧边栏去组＋QuickJump／ViewID／图标／loadPage 短路 |
| `3759ed6` | 先红：26 个用例（新 API 未实现，两个测试目标编译失败） |
| `b73c0f2` | 第二批转绿：三页呈现＋页内筛选＋未启用空态＋点开路由 |
| `941d142` | 快速查找行的图标清单补三页（加断言） |
| `d6632b3` | 变异 M2 发现的覆盖缺口：Jira 页折叠的正向命中也钉住（加断言） |

---

## 1. 现状复核（动手前）

任务给的锚点逐条核对，两处与描述不同，按实际代码走：

- 侧边栏 Jira 组在 `SidebarModel.swift:289–294`，`jiraEnabled` 门控 87–98 —— 与描述一致。
  **另外**还有整套接线：`SidebarViews.swift` 的 `JiraSidebarSource` 协议、`SidebarController.jira`
  属性、`attachJira/detachJira`、`reload()` 里每次读开关，以及 `ErrandApplication` 的
  `extension JiraService: JiraSidebarSource {}` 和 `window.sidebar.jira = jira`。去掉那一组之后这些全成死代码，一起删。
- Teams 本来就没有侧边栏条目 —— 确认（会议以虚拟日历 `GraphCalendar.id` 进今天／计划）。
- **主窗口原先没有「按列表的搜索/过滤框」**：`NSSearchField` 全仓只有两处，都在「继续搜索」结果页
  （`OrganizeWindows.swift:300`）。列表头部 `ListHeaderBar` 只有标签筛选条、已归档分组、清空垃圾箱。
  所以「页内搜索」是**新加**一个框，放在这一行里，只在这三页出现（见 §4）。
- `CombinedEventsProvider` **自己没有窗口**：它只有 `events(on day:)`，窗口在两个服务里
  （`TeamsService` 滚动窗口 `today-1…today+8`；`CalendarService` 按天读 ±1 天）。窗口选择见 §3。

## 2. 侧边栏前后对照

`SidebarModel.rebuild()` 里固定那部分：

```
前（jiraEnabled == true）  [收件箱] · [今天 计划 随时 某天] · [日志 (垃圾箱)] · [Jira] │ 自己的列表
前（jiraEnabled == false） [收件箱] · [今天 计划 随时 某天] · [日志 (垃圾箱)] │ 自己的列表
后（无论开关）             [收件箱] · [今天 计划 随时 某天] · [日志 (垃圾箱)] │ 自己的列表
```

`│` 是 N22 那条横线。Jira 那一组带一个组间空行，所以**启用时行数少 2**：

| 库的形状 | 前（Jira 开） | 后 |
| --- | --- | --- |
| 只有收件箱一条任务（`JiraLookTests` 的库） | 10 行 | **8 行** |
| 一个领域＋一个项目（`SidebarJiraTests` 的库） | 13 行 | **11 行** |

钉住的地方：
- `SidebarJiraTests.testOwnListsComeRightAfterTheSeparator`：横线**前一行直接是日志**（不再是空行＋Jira），
  后一行直接是第一个自己的列表；横线只有一条；总行数 `6 + 2 + 1 + 2 = 11`。
- `JiraLookTests.testTheSidebarHasNoJiraEntryAndKeepsItsRhythm`（应用外观里）：8 行，
  第 1、6 行是 15pt 空行，其余 23pt、图标 16pt、字 13pt，标题逐个对上；拨开关行数不变。
- `ExternalPagesWiringTests.testTheSidebarRowsDoNotChangeWithTheJiraSwitch`（真实启动路径）：
  开关 off→on→off，`table.numberOfRows` 与 `items.map(\.view)` **逐字不变**。

删掉的死代码（`git show 0900d5d`）：`SidebarModel.jiraEnabled`（属性＋init 参数＋rebuild 里那 5 行）、
`JiraSidebarSource` 协议、`SidebarController.jira`／`jiraToken`／`attachJira`／`detachJira`、
`reload()` 里读开关那两行、`ErrandApplication` 的 conformance 与 `window.sidebar.jira = jira`。
**`JiraPreferences.enabled` 保留**，设置页照旧用（`JiraSettingsTests` 全绿）。
`ErrandSidebar` 现在整个模块 `grep -i jira` 零命中。

## 3. 三页的数据窗口

新加 `ExternalEventWindow`（`ErrandStore/CalendarEvents.swift`）：

```swift
public static let before = 1
public static let after  = 8
public static func days(today:) -> [LocalDay]   // 昨天、今天、往后八天，共 10 天
```

**为什么选这个范围**：`TeamsService` 的默认滚动窗口就是 `(before: 1, after: 8)`，窗口里的天由窗口取数负责，
窗口外的天才走按需补抓（`fetchIfNeeded`，Review Focus 4 的防重入）。两页复用同一个范围 ⇒
**打开这两页不会多发一次网络请求**。为了不让两处各写一份数字，`TeamsService.init` 的默认参数改成
引用 `ExternalEventWindow.before/after`——一处改，两边一起动。Apple 日历按天读本来就支持任意一天。

钉住的地方：
- `ExternalPagesRowsTests.testTheWindowIsYesterdayThroughEightDaysOut`：`before == 1`、`after == 8`、
  `days(today:)` 逐个等于 `-1…8`；窗口前（`d-2`）和窗口外（`d+9`）的事件一律不出现。
- `ExternalPagesWiringTests.testOpeningTheTeamsPageReusesTheWarmWindow`（真实启动路径）：
  启动抓暖后 `show(.teams)`，`FakeTeamsStore.fetches` **一次都不涨**。
- `TeamsServiceTests.testTheDefaultWindowCoversTodayMinusOneThroughTodayPlusEight`（老用例）照旧绿。

**按天分组的形状照计划页**：每一天的日标题（`.header(.day(d))`，39pt，前面有行时 +40 间距）下面接那天的
事件行（`.event`，16pt），**没有灰底块**（`block: false`，今天页才有块）；一天最后一行下面 `eventGroupGap = 8`
到下一天（`CalendarRows` 的 `eventEndsGroup` 现成）。天内排序、已取消／已拒绝不显示，全走 `CalendarDay.events`。

**一处按搜索页收窄**：只列**有事件的那几天**。计划页是「看一周日程」，空的日子也要出现；
这是搜索里的一页，10 个空日标题会占满一屏。一条都没有时给一行空态说明，不是一片白。

## 4. 页内筛选

- 折叠收在一处：新加 `ErrandCommands.TextMatch.fold/matches`（全角→半角、大小写、重音、宽度），
  `QuickFindModel.fold/matches` 改成转发。**不是各写一份**。
  `ExternalPagesWiringTests.testTheFilterFoldsExactlyLikeQuickFind` 对 7 个字符串逐个比两边 `fold` 的结果、
  3 组（标题, needle）比两边 `matches` 的判定。
- 框在 `ListHeaderBar`（列表标题下方那一行）最左边，宽 220，占位「按标题筛选」/「Filter by title」。
  **只在这三页在视图层级里**；别的列表 `searchFieldForTesting == nil`，头部一个字节没动。
- 重画这一行时**把框留在原位**（`stack.arrangedSubviews.filter { $0 !== searchField }` 才移除），
  外面的值和框里不一样、而且没人在框里打字时才写回去——重查会走到这里，不能打断光标。
  输入法组字期间不筛（`hasMarkedText()`），Esc 清空。
- 过滤对象：Teams／日历按**事件标题**，Jira 按**已取回工单的 summary**（服务端 JQL text 搜索不在这一轮）。
- 空掉的整天连日标题一起消失；一条不剩时一行「没有匹配「…」的项。」（`external.no_matches`）。
- 换列表清空（和标签筛选同一条规矩）：`show()` 里 `externalFilter = ""`。

证据：`testFilterKeepsOnlyMatchingTitles`（「会」→ 3 行 3 个日标题，昨天复盘那组整组消失）、
`testTheFilterFoldsLikeQuickFind`（standup／STANDUP／ｓｔａｎｄｕｐ／带空格 四种写法都命中）、
`testJiraFilterMatchesTheSummary`（中文命中＋英文 summary 的 login/LOGIN/ｌｏｇｉｎ/带空格 四种写法）、
`testNoMatchesShowsANotice`（三页各一行 notice，id `…:no_matches`，不能选）、
`testTheFilterResetsWhenLeavingThePage`、`ExternalPagesLookTests.testTheFilterFieldAppearsOnlyOnThesePagesAndFilters`
（三页有框、六个系统列表没有；打字后行数真的变少）。

## 5. 未启用空态（可发现性）

三项**启用与否都显示**在快速查找里。未启用时页内是引导去设置的一行：

| 页 | 未启用（`…:disabled`） | 开着但空（`…:empty`） |
| --- | --- | --- |
| Jira | `jira.disabled`「Jira 还没打开。在设置 › Jira 里打开它…」 | `jira.empty`（原有） |
| Teams | `teams.disabled`「…在设置 › Teams 里打开它并登录 Microsoft。」 | `teams.empty`「昨天到往后八天里没有 Teams 会议。」 |
| 日历 | `calendar.disabled`「…在设置 › 日历事件里打开它。」 | `calendar.empty` |

- 启用状态从来源读：两个 provider 协议各加 `var isEnabled: Bool`，**带默认实现 `true`**，
  所以老测试里的假来源一个字节都不用改；真的 `CalendarService`／`TeamsService`／`JiraService`
  本来就有 `isEnabled`，自动满足。`CombinedEventsProvider.isEnabled` = 两侧任一开着。
- **没接来源**（列表演示、冒烟）也算未启用 → 同一行引导，不是一片白（`testAnUnwiredPageShowsTheSameNotice`）。
- 未启用时筛选不改这一行：没打开就是没打开。
- 空态行仍是只读的 `.notice`（77pt），单元格沿用 `JiraEmptyView`（那一行的注释已改成「三个外部页」）。

## 6. 点开与只读

点开按**当前页**路由（`eventOpener(for:)`）：

| 页 | 交给谁 | 最终动作 |
| --- | --- | --- |
| Teams | `list.teams`（`TeamsService`） | `store.joinURL` → joinUrl，没有就 Outlook webLink，只 https |
| 日历 | `list.appleCalendar`（`CalendarService`） | `ical://ekevent/…`，系统不认就打开 Calendar.app |
| Jira | `list.jira`（`JiraService`） | `browseURL`（N63 后仍是用户配置的自定义域名） |
| 今天／计划／某一天 | `list.calendar`（合并源） | 按 `calendarID` 路由（照旧） |

`testClickingRoutesToTheOwningSource`：Teams 页点第一行 → `teams.opened == ["t-1"]` 且
`apple.opened` 为空；日历页 → `apple.opened == ["a0"]` 且 `teams.opened` 为空；Jira 页 → `["PROJ-1"]`；
三页点完 `selection` 都是空的。

只读（照 `.jira` 守卫，`ViewID.isExternalPage` 统一 `loadPage` 短路）：
- `ViewIDExternalPagesTests`：`allowsCreate == false`、`allowsManualOrder == false`、`MoveDestination(view) == nil`、
  `day(today:) == nil`、`hasLaterItems == false`；`ViewID.system` 仍是那七个，`teams:x`／`calendar:x` 不解析。
- `ExternalPagesListTests.testTheCoreIsNeverAskedForEitherPage`：`loadPage` 返回空 `ViewResult`，
  `header == ListHeader()`，核心任务 0 行；`store.query(view)` 仍然抛（核心不服务这两个键）。
- `testRowsUseTheReadOnlyEventRowAndItsMetrics`：每行 `shouldSelectRow == false`、
  `pasteboardWriterForRow == nil`，⌘A 选不到东西，`printDocument.blocks.count == 0`。
- `ExternalPagesWiringTests.testTheThreePagesAreFilteredReadOnlyLists`：`listKind == .filtered`，
  `todo.create`／`edit.paste` → `.notInThisView`，`todo.move_copied_here` → `.cannotTakeItems`。
- `testTheSevenShortcutsAreUntouched`：⌘1…⌘7 仍是那七个，⌘8 没有。

## 7. 图标与文案

- `ListIcon` 加 `.teams`（SF `video`）、`.calendar`（SF `calendar`），与设置页那两栏**同一个 symbol**
  （设置：Jira `ticket`／Teams `video`／日历 `calendar`）。Jira 保留 N51 自己画的票据（同族，老像素用例不动）。
  新加 `ListIcon.systemSymbol`，画法：字形按比例缩放居中、四周留 1/8 边距，染色在**另一张图**里做
  （`sourceAtop` 只染画到的像素，不把目标上下文里已有的东西一起染）。
- 新 token `Theme.listTeams`（#6166C7／#8A8FE0，和会议行的 Teams 紫同源）、
  `Theme.listCalendar`（#E03B30／#FF6F66，Apple 日历的红）。
  `ListIconsTests` 的三个全表用例照旧绿：两两分得开、浅深色不同、自画图标不贴边。
- 文案 zh-Hans＋en 各 **12 个新键**（`jump.jira/teams/calendar`、`view.teams/calendar`、
  `jira.disabled`、`teams.empty/disabled`、`calendar.empty/disabled`、`external.filter_placeholder`、
  `external.no_matches`）。`QuickJumpKeys.all` 补三项，`LocalizerTests` 的两语言覆盖照旧绿。
  `scripts/unused-l10n-keys.py --check`：**零未用键、两语言键集一致**。
- 快速查找三项接在「笔记」后、「设置」前（设置仍最后）；别名 `jira: 工单/issue`、`teams: 会议/meeting`、
  `calendar: 事件/event`，`QuickFindExternalPagesTests` 还钉住「别名不能是名字里已有的一段」。

## 8. 测试（先红后绿）

**新增 45 个用例**（6 个新文件），`SidebarJiraTests` 10 个原地改写（10 → 10）。

| 测试类 | 个数 | 钉住的东西 |
| --- | --- | --- |
| `ErrandStoreTests.ViewIDExternalPagesTests` | 4 | 两个键往返、只读标志、不进 system 表、别的键照旧 |
| `ErrandQuickFindTests.QuickFindExternalPagesTests` | 6 | 空查询三项的位置与两语言名字、7 种写法命中、6 个别名、折叠、回车 destination、老七项不动 |
| `ErrandListTests.ExternalPagesListTests` | 4 | 不查核心、标题本地化回退、只读、别的列表不受影响 |
| `ErrandListTests.ExternalPagesRowsTests` | 17 | 按天分组、只列有事件的天、窗口 −1…+8、天内排序、只读行与行高、筛选＋折叠、Jira summary、无匹配、换页清空、未启用／未接线／开着但空、点开路由、只通知自己的来源、订阅与退订、别的列表不受影响 |
| `ErrandListTests.ExternalPagesLookTests` | 4 | 三页 light/dark 行高与单元格、全天竖条颜色＋无灰底块、筛选框只在这三页、未启用空态行高 |
| `ErrandAppTests.ExternalPagesWiringTests` | 10 | 侧边栏无 Jira（全开）／开关不动侧边栏、⌘1…7、三项跳转、只读 filtered、两页数据源接线、真应用各显示自己那侧、窗口复用不多抓、筛选框只在这三页、折叠与快速查找逐字一致 |

- **第一批红**（`a0640a3`，实现前）：`15 failed / 4 passed`（19 个用例，日志 `/tmp/n65-red1.log`）。
  4 个先绿的钉的都是「原来的东西没动」：七个系统视图与 ⌘1…7、原来的七个快速跳转、别的列表不受影响。
- **第一批绿**（`0900d5d`）：连带跑 SidebarModel／SidebarController／QuickFindModel／ListIcons／
  JiraListController／JiraWiring／TeamsWiring／GoToMenu／Localizer，**137 用例 0 失败**。
- **第二批红**（`3759ed6`，实现前）：新 API 还没有，两个测试目标**编译失败**——
  缺 `TaskListController.teams`／`.appleCalendar`、`ListHeaderBar.onSearch`／`.searchFieldForTesting`、
  `TextMatch`、`ExternalEventWindow`（清单 `/tmp/n65-red2.txt`、`/tmp/n65-red2-list.txt`）。
  这一批的红是编译红，不是断言红，如实记在这里。
- **第二批绿**（`b73c0f2`）：`ExternalPages` 全组 **46 用例 0 失败 0 跳过**。

**老用例一条没删、断言一条没削弱。** 因为设计改了而必须改的老用例，逐条列在这里（全部是「反向钉住新行为」或「加断言」）：

| 文件 | 改了什么 | 为什么不是削弱 |
| --- | --- | --- |
| `SidebarJiraTests`（10→10） | 「启用后出现 Jira」整组反向；原来钉 Jira 订阅的三条改成钉核心订阅 | 每条都换成更强的对照：整表行数＋`items.map(\.view)` 逐字相等，不只是「没有 Jira」 |
| `JiraWiringTests` | `testWireInjectsListAndSidebar` → `…TheListOnly`；`testTheSidebarEntryFollowsTheSwitch…` → `testTheSwitchLeavesTheSidebarAlone…`；`testSettingsGetsTheSameService` | `sidebar.jira` 属性已删，改成断言侧边栏**整个视图列表不变**，并补「页仍然开得了」 |
| `TeamsWiringTests` | 一行 `sidebar.jira === …` → 侧边栏无 Jira | 同上 |
| `JiraLookTests` | 侧边栏那条 look 用例反向 | 从「有 Jira 那一行」变成「8 行、逐行标题/行高/图标/字号全钉」，钉得更多 |
| `JiraShotProbe` | 截图名 `…-sidebar-off-…` → `…-off-…` | 探针截图，不是断言；侧边栏已无入口，改成截「功能关着时这一页」 |
| `ListIconsTests` / `ListIconWiringTests` / `QuickFindModelTests` | 期望表**加**三项 | 加断言 |

## 9. look

`ExternalPagesLookTests` 已登记进 `AppLookTests.testTheListAndTheOpenCard`（ErrandListTests 那一个 bundle，
一次嵌套宿主），四条都 light／dark 各一遍：

1. `testTheThreePagesKeepTheReadOnlyRowMetricsInBothAppearances`：三页的行种类序列、
   事件行 16（一天最后一行 +8）、日标题 39（前面有行时 +40）、Jira 行 16、单元格类型、表格读屏标题。
2. `testTheAllDayBarIsTheOwningCalendarColourAndThereIsNoBlock`：全天小竖条＝那一侧日历的颜色
   （Teams 紫／工作红），线左边什么都不画、没有复选框、竖条上面是正文底**不是灰底块**。
   取色照 JiraLookTests／TeamsLookTests 的两条教训：期望色换算到 `rep.colorSpace` 再比；
   点坐标乘 `sx/sy` 换到像素（Retina 2×；1× 时是恒等）。
3. `testTheFilterFieldAppearsOnlyOnThesePagesAndFilters`：三页有框（占位文案、宽高 > 0），
   六个系统列表没有；打字后行数真的变少，清空后回来。
4. `testDisabledPagesShowTheSettingsNoticeInBothAppearances`：三页各一行 77pt 的说明。

`JiraLookTests` 的侧边栏那条也在同一趟里反向钉住（8 行、15/23pt 节奏）。

## 10. 变异（5 处，全部先红后还原绿）

| 变异 | 改法 | 红 |
| --- | --- | --- |
| **M1** 侧边栏组复活 | `rebuild()` 里无条件 `fixed.append([Jira 那一行])` | **12 红**：SidebarJiraTests 4、SidebarModelTests 5、SidebarControllerTests 1、JiraLookTests 1、ExternalPagesWiringTests 1 |
| **M2** 筛选不折叠 | 两页与 Jira 都改成 `filter` 原样 `contains`（不 fold） | 第一次只 **1 红** → 发现覆盖缺口，补断言后 **2 红**（Jira 与 Teams 各一） |
| **M3** Teams 页误走核心 loadPage | `isExternalPage` 去掉 `.teams` | **10 红** ＋ ErrandListTests 进程 signal 5（`Index out of range`：页空了，`testClickingRoutesToTheOwningSource` 取第 1 行崩），后面的用例没跑到 |
| **M4** 日历页误用合并源 | `calendarPagePresentation` 改读 `calendar` | **7 红**：Teams 会议混进日历页，行序列／颜色／点开路由／未启用空态／换页清空全对不上 |
| **M5** 窗口少一天 | `ExternalEventWindow.after = 7` | **6 红**：窗口用例、按天分组、筛选、订阅刷新、真应用「不多抓」，以及老的 `TeamsServiceTests` 默认窗口用例 |

M2 的那一处是**变异发现的真实覆盖缺口**：原来 `testJiraFilterMatchesTheSummary` 只钉了
「全角 ＤＯＣ 不匹配」，不折叠时照样绿。`d6632b3` 补了英文 summary ＋ login/LOGIN/ｌｏｇｉｎ/带空格
四种写法**要真的命中**（加断言，不是改断言），重跑 M2 得到 2 红。

全部还原后重跑 22 个相关测试类：**202 用例 0 失败 0 跳过**，`git status` 干净。
日志：`/tmp/n65-m1.log`、`/tmp/n65-m2.log`、`/tmp/n65-m2b.log`、`/tmp/n65-m3.log`、`/tmp/n65-m4.log`、`/tmp/n65-m5.log`。

## 11. Verification

| 项 | 结果 |
| --- | --- |
| `core` `cargo test --no-fail-fast` | **870 passed / 0 failed** |
| `core` `cargo clippy --all-targets -- -D warnings` | 干净 |
| `core` `cargo fmt --check` | 干净 |
| `core/` 改动 | **零**（`git status --short core/` 空） |
| `scripts/csharp-binding-smoke.sh` | **99 passed** |
| `scripts/swift-binding-smoke.sh` | 绿（买猫粮 → completed，2 次变更通知） |
| `scripts/app-smoke.sh` | 绿（多实例交接、两库并行、重启恢复窗口） |
| `scripts/unused-l10n-keys.py --check` | 零未用键、两语言键集一致 |

**整趟串行**：`SWIFT_TEST_SERIAL=1 SWIFT_TEST_TIMEOUT=900 scripts/swift-test.sh`
→ **2016 用例：1948 passed / 68 skipped / 0 failed**（14:44:34 → 14:50:45，约 371s；日志 `/tmp/n65-serial.log`）。

- **真实跳过数 68**，逐条看过：**67 个是 `*ShotProbe` 截图探针**（要 `ERRAND_*_SHOTS` 环境变量才跑）
  ＋ 1 个 `DisplayGuardTests.testTheSkipCarriesTheReason`（它本身就在验证「跳过带原因」）。
  **没有一条是屏幕不可用造成的跳过**——这一趟全程醒屏未锁。
  （N66 那趟报 91 skipped 是**锁屏**跑的，比这趟多 23 条；差的正是 `requireAwakeDisplay` 那批
  显示相关用例——本轮醒屏，它们真的跑了，没有一条被跳过。）
- 屏幕状态探针 `/tmp/lockcheck2`（直接执行）：跑前 `dict_locked=0 asleep=0`，跑后 `dict_locked=0 asleep=0`
  ——**全程未锁屏、屏幕亮着**，所以 look 用例量到的是真界面。
- `AppLookTests` 四条全绿，其中 `testTheListAndTheOpenCard`（18.2s）在嵌套的 Errand.app 外观宿主里
  真的跑了 `ExternalPagesLookTests`（`run()` 会断言 `Test Suite '…' passed` 出现，名字写错或没跑会红）。

**另跑并行确认无红**：`scripts/swift-test.sh`（默认并行 8 worker ＋ 串行补跑 MultiTagFilterTests）
→ **2001 ＋ 15 = 2016，0 失败**（日志 `/tmp/n65-par4.log`）。

并行那趟中间出现过一次**与本改动无关的计时抖动**：
`RunLoopWaitTests.testRowsSettledReturnsPromptlyWhenEverythingAlreadyMatches` 断言「已经稳定就不长等」
用了 0.5s 的墙钟预算，满载那次实测 0.5094s 而红（`/tmp/n65-par2.txt`）。
单独重跑 8/8 绿，随后整趟并行两次全绿。该用例与本轮改动无关（`RunLoopWait` 未被碰过），
**没有放宽它的断言**。

## 12. 硬约束核对

- 没碰 `~/Applications/Errand.app`、`~/Library/Application Support/Errand`、`app.errand.dev` 偏好、钥匙串。
  app-smoke 只用临时目录＋`ERRAND_DATA_DIR`；测试里的库都在 `/tmp/n65-*`、`/tmp/n51-*`、`/tmp/n53-*`。
- 所有构造 `SettingsWindowController` 的测试照旧注入 `InMemorySecretStore`（N66 规矩，本轮没新增构造点）。
- 假 http／假 store／假登录：不出网、不开浏览器、不读真钥匙串、不请求系统日历权限
  （新 look 用例的事件库 `access` 直接是 `.granted`）。
- 没开系统设置、没改外观（look 用例只在 `NSApp.appearance` 上临时设，`defer` 还原）。
- 字符串 zh-Hans＋en 齐全；核心零改动；不 push／不 merge（只有 coordinator 能 merge）。

## 13. 明确没做的

- **服务端 JQL text 搜索**：任务写明「后续可选，不在本轮」。Jira 页只过滤已取回工单的 summary。
- 三页没有 ⌘ 数字快捷键（⌘1…⌘7 不变），也不进侧边栏、不进 system 表。
- 三页不支持新建／排序／完成／拖入（只读），打印与 ⌘C 不带它们。