# B3 报告：Mac 列表模块（侧边栏、任务行与卡片、拖拽、多选、移动弹窗），接内存模拟端

分支 `w-b3-mac-list`。环境：macOS 27.2（Darwin 27.2.0），arm64，Swift 6.4.4。分支已合入当前 `main`（含 B1、B4），`Package.swift` 的冲突已解决，`git merge-tree` 无冲突。

只改了 `apps/macos/`：新增 `DaybookStore`、`DaybookSidebar`、`ListDemo` 三个模块，扩展了 `DaybookList`。A1 的测试文件只改了一处（`FakeDrag` 去掉 `private`，让新测试复用）。没有改 `core/`、`scripts/`、`docs/`、`DaybookPlatform`、`DaybookCore`。

## 1. 模块与文件

| 模块 | 文件 | 内容 |
|---|---|---|
| `DaybookStore`（新，纯 Swift） | `TaskStore.swift` | 数据源协议：交给 B2/B5 的契约（§4） |
| | `Model.swift` | DTO：`LocalDay`、`When`、`Container`、`ViewID`、`TaskRow`、`TaskSection`、`ViewResult`、`MoveDestination`、`SidebarSnapshot`、`StoreChange`、`StoreError` |
| | `ViewRules.swift` | requirements §2.2 决策表的纯函数实现，还有计划视图的分组与拖放改期规则 |
| | `MockTaskStore.swift` | 内存模拟端：按决策表推导视图，入日志三种模式，排序值与今天的独立排序，变更通知 |
| `DaybookList`（扩展） | `TaskListModel.swift` | 在 A1 的基础上加了：分组标题行、键盘移动（与拖拽走同一个 `move(toIndex:)`）、编辑草稿（只提交一次）、选择、读屏位置文案 |
| | `RowFormat.swift` | 截止日文案（含“已过期”“今天到期”）和分组标题 |
| | `Theme.swift` | ui-design §4.1 的语义 token（浅色/深色动态色）和 §4.2 的字体层级 |
| | `TaskRowView.swift` | 任务行、卡片、分组标题、行背景（悬停/选中） |
| | `TaskListView.swift` | `TaskListController`：保留 A1 的用法，新增 `init(store:view:)`，接数据源 |
| `DaybookSidebar`（新） | `SidebarModel.swift` | 侧边栏模型（顺序、计数、领域折叠持久化、拖放目标）；`QuickMoveModel`（过滤、↑↓、IME） |
| | `SidebarViews.swift` | `SidebarController`、`QuickMoveController` |
| `ListDemo`（新，可执行） | `main.swift` | 手动复核用的 App：侧边栏、列表和移动弹窗，接示例数据 |

## 2. `swift test` 全过

`cd apps/macos && swift test`（先运行 `scripts/build-xcframework.sh`，B1 改了核心，需要重新生成）：

```
DaybookStoreTests.xctest     passed  Executed 41 tests, with 0 failures (0 unexpected)
DaybookSidebarTests.xctest   passed  Executed 19 tests, with 0 failures (0 unexpected)
DaybookQuickFindTests.xctest passed  Executed 16 tests, with 0 failures (0 unexpected)
DaybookPlatformTests.xctest  passed  Executed 22 tests, with 0 failures (0 unexpected)
DaybookListTests.xctest      passed  Executed 54 tests, with 0 failures (0 unexpected)
DaybookCoreTests.xctest      passed  Executed 2 tests, with 0 failures (0 unexpected)
DaybookCommandsTests.xctest  passed  Executed 35 tests, with 0 failures (0 unexpected)
```

一共 189 个：原有 84 个（A1 的 33 个，加上 B4 合入 main 的 51 个），全部继续通过；新增 105 个，分别是 Store 41、Sidebar 19、List 45（54 减去原有 9）。合并 main 之前，连续跑了三次，结果都一样，没有偶发失败。

每一步都是先写测试，后写实现。新模块的测试一开始编译失败，报 `cannot find type 'MockTaskStore'`，之后才写实现。控制器测试在真实的 `NSTableView` 上运行，不上屏。窗口只在 Tab 顺序测试里建了一个，从不显示。

## 3. 退出条件对应的测试

**键盘与拖拽等价**（`Tests/DaybookListTests/StoreListControllerTests.swift`）。每个测试都建两份相同的数据，一份用拖放回调操作，一份用按键，再比较数据源里的最终顺序、选中行和读屏播报：
- `testKeyboardMoveLeavesTheStoreExactlyAsTheEquivalentDrag`：⌘↑ 两次等价于拖到第 1 行。焦点留在原行，播报“D，第 2 项，共 5 项”。
- `testMoveToTopAndBottomMatchDraggingToTheEnds`：多选后 ⌥⌘↓ / ⌥⌘↑，等价于拖到底部 / 顶部。
- `testKeyboardIntoEveningMatchesDraggingUnderTheEveningHeader`：⌘↓ 越过“今晚”标题，等价于拖到标题下面。两种方式都把任务设为今晚，播报“今晚第 1 项”。
- `testCommandIDsDoTheSameAsTheirKeys`：用 B4 命令目录的 ID（`todo.move_up`）执行，结果和按键相同。
- 模型层：`TaskListModelSectionTests.testCommandUpIsTheSameAsDraggingAboveTheRowAbove`、`testCommandDownCrossesIntoTheNextSectionLikeADrop`。

**切列表和多选不丢编辑**（UX02）：
- `testTitleEditCommitsOnceToTheOriginalTaskWhenSwitchingListsWithin100ms`：把停输自动保存设成 10 秒，这样只有切列表这一个提交途径。在卡片里改标题后立即切到收件箱，`store.edits` 恰好只有一条，写在 B 上；收件箱不受影响。切回来能看到新标题，而且不会再提交一次。
- `testNotesEditCommitsOnceWhenExtendingTheSelection`：改备注后用 ⇧ 扩展选择。卡片收起，修改只提交一次，写到原任务，其他任务的备注不变；之后再收起、再切列表都不会重复提交。
- `testTypingPauseSavesOnceAndLaterSwitchDoesNotResave`：停输保存之后再切列表，不会再提交第二次。
- `testCardKeepsTheDraftWhenTheStoreRefreshesTheList`：编辑中途，别处的改动触发列表重查，草稿不被覆盖，也没有提前提交。
- 模型层：`testDraftCommitsOnceAndOnlyWhenChanged`、`testExpandingAnotherRowFinishesThePreviousDraft`、`testSelectingSeveralRowsCollapsesTheCardAndCommits`、`testRefreshFromStoreKeepsTheDraftAndSelection`。

“100ms 内”的做法：切列表（`show(_:)`）、改变选择、开始拖动、键盘移动、收起卡片之前，都**同步**提交草稿，不依赖定时器，所以和间隔多短没有关系。

## 4. `TaskStore` 契约（交给 B2 / B5）

约定：所有调用都在主线程。命令成功提交后才通知订阅者；失败时不通知，也不留部分结果。批量方法是一个命令、一个撤销组，任一 ID 不存在就整组失败。排序只传相邻行的 ID。

| 方法 | 作用 | 需要核心提供什么 | 当前 FFI |
|---|---|---|---|
| `today: LocalDay` | 当前本地日 | DayClock 的当前日；跨日后发变更通知（`advance` 在模拟端模拟这一步） | 没有 |
| `query(_ view: ViewID) -> ViewResult` | 一个列表的行与分组，按显示顺序 | ViewQuery：视图字符串 `inbox`/`today`/`upcoming`/`anytime`/`someday`/`logbook`/`trash`/`project:<id>`/`area:<id>`。每行需要 `id、title、notes、status、When（bucket+start_date+evening）、deadline、容器 ID 与名称、是否属于今天`。分组：今天分“普通/今晚”，计划分“未来 7 天逐日 + 按月（含当前月之后的两个空月）”，日志按关闭日倒序 | `query` 只返回 `id/title/status/closed_day`，没有分组 |
| `sidebar() -> SidebarSnapshot` | 计数、领域与项目树 | 各视图的未完成计数（今天按 design §4.1 只计 open）；领域按顺序；项目（不含休眠和已关闭的）带领域 ID、未完成数、已完成数（不含取消） | 没有 |
| `create(title:notes:in:after:) -> TaskID` | 在列表中新建；`after` 是选中行时插在它下面 | `create_todo` 加上目标视图的默认值（收件箱→inbox、今天→今天、某天→someday、项目/领域→随时+容器）和插入位置。日志、垃圾箱里拒绝 | 只有 `create_todo(title)`，进收件箱 |
| `edit(_:title:notes:)` | 改标题/备注；传 nil 的字段不变 | 字段级更新命令，带撤销 | 没有 |
| `setStatus(_ ids:, _ status:)` | 完成 / 取消 / 重开 | 批量；按 §2.3 写 `closed_day`、`log_mode`；重开清除关闭与归档字段 | 只有 `complete(ids)` |
| `setWhen(_ ids:, _ when:)` | 设排期 | 批量；`inbox` 不是排期，回收件箱请用 `move(to: .inbox)` | 没有 |
| `setDeadline(_ ids:, _ deadline:)` | 设/清截止日 | 批量；收件箱项设截止日时转为随时（§2.2 Daybook 边界） | 没有 |
| `move(_ ids:, in view:, to section:, after:, before:)` | 视图内排序，或放进同一视图的另一个分组 | 今天视图只改 `today_order`，其余改 `sort_order`（互不影响，T08）。分组为今晚时同时设 `evening`；计划视图里的某天/某月相当于 `reschedule(ids, date)`（design §4.9），月份已过则改为明天。整次放置是一个撤销组。只读列表拒绝 | 没有 |
| `move(_ ids:, to destination:)` | 移到另一个列表：拖到侧边栏、⇧⌘M | 收件箱：清容器和排期；今天/随时/某天：改 When、保留容器；项目/领域：改容器，收件箱项转为随时；垃圾箱：`trashed_at`。目标不存在时报 `not_found`，不做任何改动 | 没有 |
| `archiveCompleted()` | ⇧⌘Y | 立即归档全部待归档项，重复执行无副作用 | 没有 |
| `subscribe(_:) -> UInt64` / `unsubscribe(_:) -> Bool` | 变更通知 | `ChangeSet(revision, ids, views)`；`views` 要包含变更**前后**的所有视图，界面只重查当前列表 | 已有 `subscribe`/`unsubscribe`，`FfiChange.views` 是字符串 |
| `delete(_:)`（扩展方法） | 删除 = `move(to: .trash)` | 同上 | — |

错误类型 `StoreError(code, message, retryable)` 和 `FfiError::Failed` 同形，接真实核心时直接转换。模拟端用到的错误码是 `invalid_argument` 和 `not_found`。

**B5 接线的建议做法**：写一个 `CoreTaskStore: TaskStore`，包住 `DaybookCore`；`ChangeListener` 的回调切回主线程后转成 `StoreChange`。`DaybookStoreTests/MockTaskStoreTests.swift` 的 27 个用例可以同时当作真实实现的验收样例：把 `MockTaskStore` 换成 `CoreTaskStore`，断言应当照样成立（`advance`、`addProject`、`addArea`、`task(_:)`、`commandCount`、`edits` 是模拟端独有的辅助方法，换实现时要改成对应的核心调用）。

## 5. 逐条对照

“已实现并有测试”指有自动测试覆盖规则或控制器行为；“待人工复核”指手感、视觉、读屏这类测试无法判断的部分，复核步骤见 §6。

| ID | 状态 | 证据 / 说明 |
|---|---|---|
| T02 侧边栏 | 已实现并有测试 | 七个视图 + 领域/项目树（`testItemsFollowTheSidebarOrderWithCounts`）；领域折叠写进 UserDefaults，重建后仍然折叠（`testCollapsingAnAreaHidesItsProjectsAndPersists`、`testLeftArrowCollapsesTheSelectedAreaAndItSticks`）；计数在命令提交后的同一轮主线程里刷新（`testCountsRefreshSynchronouslyAfterACommand`）；一次点击切换列表（`testSelectingARowSwitchesTheList`）。侧边栏只给收件箱和今天显示数字，见 §7 第 2 条 |
| T03 任务 CRUD（列表这一侧） | 已实现并有测试，持久化部分不属于 B3 | 新建（⌘N/Space，插在选中项下方并展开卡片：`testCommandNCreatesBelowTheSelectionAndOpensTheCard`）、编辑（停输 300ms 或失焦保存：`testTypingPauseSavesOnce…`）、完成/取消（⌘K/⌥⌘K）、删除（⌫）。落盘、崩溃恢复、草稿恢复、保存失败重试由核心负责（B1/B2）；界面保存失败时会交给 `onError`，但还没有保留输入并提供重试的界面 |
| T04 When/Deadline 与视图推导 | 规则已实现并有测试；选择器 UI 不属于 B3 | 决策表每一行一个测试（`ViewRulesTests` 14 个）；设置后立即换到对应视图（`testSettingWhenMovesTheTaskBetweenViewsImmediately`）；跨零点（`testCrossingMidnightMovesDatedTaskIntoTodayAndNotifies`）。卡片里的芯片可以点 × 移除（`testRemovingTheWhenChipSendsTheTaskToAnytime`）。Jump Start / 截止日选择器属于 UI05，不在本包；睡眠唤醒的监听属于 DayClock（B2/B5） |
| T05 今天 + 今晚 | 已实现并有测试 | 今天/今晚可以互拖，键盘也可以（`testKeyboardIntoEveningMatches…`、`testDroppingIntoTheEveningGroupSetsEveningInOneCommand`）；完成后计数立即减一，三种入日志模式（`testNextDayModeKeeps…`、`testImmediateModeLogsOnClose`、`testArchiveCompletedTwiceHasNoSideEffect`）——这些规则在模拟端，真实规则由 B2 负责 |
| T06 计划视图 | 已实现并有测试 | 7 天逐日 + 按月 + 两个空月作为放置目标（`testUpcomingHasSevenDayGroupsThenMonthsIncludingTwoEmptyOnes`）；截止旗标；只有截止日的随时项按截止日分组。重复期次随 T14（M2） |
| T07 项目、领域、分组标题 | **部分** | 项目和领域在侧边栏里，可以作为列表打开、移入任务、显示所属项目名。**没做**：进度环（数据已经算好放在 `SidebarModel.Item.progress`，读屏会读出百分比，但没画环，图标暂时用 SF Symbol `circle`）、分组标题（整组拖动、重命名、转换为项目、归档——模拟端和契约都还没有 headings）。原因：B3 的工作包写的是 T02–T09，但分组标题需要核心的 headings 模型，先在契约里补上更合适，见 §7 |
| T08 手动排序与拖拽 | 已实现并有测试 | 列表内拖拽并写回数据源（`testKeyboardMoveLeaves…`）；拖到侧边栏的视图或项目即移动（`testDraggingTasksOntoAProjectRowMovesThemAndHighlightsTheTarget`、`testDraggingTasksOntoASidebarProjectMovesThem`）；今天的排序和项目内排序互不影响（`testTodayOrderAndProjectOrderAreIndependent`、`testReorderingTodayDoesNotChangeTheProjectOrder`）；计划视图拖到某天/某月即改期，多选一起改，算一个命令（`testDroppingIntoAnUpcomingDayReschedulesEverySelectedTask`、`testDroppingIntoAnUpcomingGroupReschedulesAllSelectedTasks`）。拖动的手感待人工复核 |
| T09 多选与批量 | 已实现并有测试（完成、删除、移动）；批量设 When 只有接口 | ⌘/⇧ 多选用的是 NSTableView 原生行为；批量完成、再按一次重开，算一个命令（`testCommandKCompletesTheWholeSelection…`）；批量删除并选中下一行（`testDeleteMovesSelectionToTrash…`）；批量移动（Quick Move）。批量设 When/Deadline 的数据源接口已有、也有测试，但 ⌘T/⌘E/⌘R/⌘O 还没接到列表上（这些键在 B4 的命令目录里，等 B5 把 `when.*` 接到 `store.setWhen(model.orderedSelection, …)`）。标签随 T16（M2） |
| T11 收件箱整理流 | **部分** | 按 §2.2 移出收件箱：移入项目/领域时转为随时，设截止日时转为随时（`testMovingAnInboxTaskIntoAProjectMakesItAnytime`、`testDeadlineOnAnInboxTaskTurnsItIntoAnytime`）。**没做**：“移出后显示临时汇总，切换列表即清除”。原因：汇总的文案和位置在 ui-design 里没有定义，见 §7 第 5 条 |
| T26b 移动弹窗 | 已实现并有测试 | ⇧⌘M 打开（`testShiftCommandMAsksForTheMovePopoverWithTheSelection`）；输入过滤、↑↓、Return，多选一起移动（`testOpenFilterArrowAndConfirmMovesEverySelectedTask`）；组字期间不过滤、不响应回车（`testCompositionNeitherFiltersNorConfirms`、`testCompositionDoesNotFilterOrConfirm`）；Esc 取消；顺序和侧边栏一致（`testTargetsComeFromTheSidebarInTheSameOrder`） |
| UI01 窗口与布局 | 待人工复核（只有演示 App） | `ListDemo` 用了全尺寸内容视图、侧边栏 200–320、最小窗口 560×420。**没做**：窗口宽度 < 760px 时自动收起侧边栏、主列表最大宽度 720 居中。这属于应用外壳（B5）；`TaskListController` 只是一个可以嵌进去的视图 |
| UI02 侧边栏 | 已实现并有测试；视觉待人工复核 | 七个视图 + 树、计数、拖放目标高亮（强调色描边，`dropRowForTesting` 有断言） |
| UI03 TaskRow 状态 | 已实现；部分有测试，视觉待人工复核 | 复选框（热区 28×28）、今天星标（只在非今天视图）、今晚月亮、标题、备注图标、截止（过期时文字是 `--deadline-text`，并写明“已过期”）、项目名（只在聚合视图）；完成时用 `--text-completed` 加删除线（`testCompletedRowUsesTheCompletedTokenAndStrikethrough`）、取消显示 ×；悬停 `--line` 30%、选中 `--select`；拖拽中由系统抬起，原位留空（`.gap`）。读屏会读出状态，不只靠颜色（`testAggregateRowShowsStarAndProjectName`）。标签和清单进度随 T15/T16 |
| UI04 TaskCard 原地编辑 | 已实现并有测试 | 双击或 Return 展开，Esc、Return、⌘Return 或点到别的行时收起；**展开/收起保持滚动位置**（`testExpandingAndCollapsingKeepsTheScrollPosition`：滚到第 640pt，展开、收起后 `clipView.bounds.origin` 不变）；Tab 顺序是 标题 → 备注 → 芯片 → 移动按钮（`testCardTabOrderIsTitleNotesChipsThenButtons`，在不上屏的窗口里实际按 Tab 检查第一响应者）。清单随 T15 再插到备注后面；卡片右下的标签、清单、截止按钮随对应功能加入。“点击外部收起”目前只处理点到列表里的其他行；点到列表外面（侧边栏、空白处）的情况待人工复核，见 §8 |
| UI06 拖拽 | 已实现并有测试 | 列表内排序、拖到侧边栏、拖入今晚；每种拖拽都有键盘等价操作（§3） |
| UI18 计划视图拖拽改期 | 已实现并有测试（额外完成） | 拖到某天/某月改期，拖动时目标分组标题变成强调色 |
| UI19 移动弹窗 | 已实现并有测试 | 同 T26b；全程键盘可以完成“打开 → 过滤 → 确认” |
| UI20 分组标题操作 | 未做 | 同 T07，需要核心的 headings |

## 6. 需要人工复核的步骤

```sh
cd apps/macos
swift run ListDemo            # 窗口只放到前面，不激活应用；在 Dock 或窗口上点一下再开始操作
swift run ListDemo -- --smoke # 不显示窗口：依次切换七个视图，打印行数后退出（已跑过，输出正常）
```

示例数据：收件箱 2 项；今天 3 项（其中“读完第 4 章”在今晚），还有一项“写发布说明”已过期，所以也进了今天；“买纸箱”排在后天；“整理读书笔记”只有 12 天后的截止日；“搬家”项目里有 40 条示例任务，可以用来试滚动。

要试的项目：
1. **拖拽手感**：在今天里拖一行到“今晚”标题下面，再拖回来；在“搬家”里多选（⌘ 点击、⇧ 点击）后拖动；把一行拖到侧边栏的“读书”或“某天”上，看目标是否高亮、松手后行是否消失。
2. **键盘等价**：选中一行，用 ⌘↑/⌘↓、⌥⌘↑/⌥⌘↓ 移动，看焦点是否留在原行。打开 VoiceOver（⌘F5）听播报，应该是“标题，今晚第 N 项，共 M 项”。
3. **卡片**：在“搬家”里滚到中间，按 Return 展开、Esc 收起，看列表有没有跳动；Tab 依次经过标题、备注、芯片、移动按钮；用中文输入法在标题里组字时按回车，应当只是选字，卡片不收起。
4. **不丢编辑**：展开一行，改标题后立刻点侧边栏的另一个列表，再点回来，标题应当是新的。
5. **移动弹窗**：多选后按 ⇧⌘M，输入“搬”（用拼音输入法，确认组字期间列表不变），用 ↑↓ 选择，按 Return 确认。
6. **深色模式**：在系统设置里切换外观，检查各个 token 的颜色和对比度（ui-design §4.1）。

这些我都**没有**亲眼看过，也没有用 VoiceOver 实际听过。我只用 `--smoke` 确认了接线，以及用 XCTest 在不上屏的 NSTableView 上检查了行为。

## 7. 未解决的问题与对文档的建议

1. **核心接口缺口**（B2 要补，FFI 要导出）：§4 表格里“当前 FFI”一列中写“没有”的那些。另外还需要：`query` 返回分组、`FfiTodoRow` 增加 `notes/when/deadline/container/container_title/in_today`、`sidebar` 查询、带分组参数的 `move`（或者 `reorder` 和 `reschedule` 分成两个命令，由 `CoreTaskStore` 根据分组选择调用哪个）。
2. **侧边栏计数**：T02 写的是“各视图计数”，ui-design §3 的草图里只有收件箱和今天带数字。我按草图做：`SidebarSnapshot.counts` 里有全部视图的计数，但界面只显示收件箱和今天。建议在 ui-design §5 里写明哪些视图显示数字。
3. **卡片阴影没有 token**：§4.3 给了阴影参数，但 §4.1 没有对应的 token，所以卡片阴影用了 `NSColor.shadowColor`（系统色，不是硬编码的颜色值）。建议在 §4.1 加 `--shadow`。这是组件里唯一一处非 token 颜色。
4. **领域视图包含什么**：模拟端的领域列表只放直接属于这个领域的任务，不包括它下面项目里的任务，也没有列出这些项目。Things 的做法是在领域页里列出项目。建议在 requirements §2.2 里补一句。
5. **T11 的“临时汇总”**：没有定义文案、位置和持续时间（是 toast，还是列表顶部的一行？）。建议在 ui-design 里补一个组件说明。
6. **读屏和按钮文案是写死的中文**：`RowFormat`、播报文案、侧边栏标题都还没走 B4 的 `Localizer`。B5 集成时，把它们换成资源键。
7. **快捷键的归属**：现在列表自己的 `keyDown` 处理 ⌘↑ 等快捷键，作为兜底。B5 装上 B4 的 `DaybookMainMenu` 以后，键位由命令目录分派，再调用 `TaskListController.perform(commandID:)`；`testEveryListCommandIDExistsInTheCoreCatalog` 保证列表认领的 ID 都在目录里。到那时可以删掉兜底，避免一个键有两处处理。
8. **点击列表外部收起卡片**：现在点到列表里的其他行会收起，切换列表也会收起；点到列表外的空白处时，焦点变化还没接到“收起”上。等 B5 搭好窗口外壳后补，可以在窗口的 `firstResponder` 变化时调用 `collapseCard()`。
9. **分组标题（T07/UI20）**：契约里还没有 headings。建议 B2 先定 `TaskSection.Kind.heading(id)` 和对应的移动、归档命令，再由 B3 的后续工作补上界面。
10. **`ListDemo` 是 SwiftPM 可执行文件，不是 .app**：没有 bundle ID，所以不涉及通知。如果要像 A1 那样组装成 .app，需要改 `scripts/build-app.sh`，这不在本包范围内。
