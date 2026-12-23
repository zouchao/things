# L3：列表的样子——某天的虚线饼、侧边栏截止日、分组的今天、显示 / 隐藏开关

分支 `w-l3`，从 main `57cde53` 开出；中途按协调者的消息合进了 main `78b891f`（L1，没有冲突）。没有推送，没有合进 main。

## 查证（先看 Things 怎么做）

来源：任务给的四张图（已拷到 `docs/things-reference/`：`someday-dashed-mac-dark.png`、`sidebar-deadlines-mac.png`、
`today-grouped-mac.png`、`project-completed-mac-dark.png`），已有的 `list-someday.jpg`、`list-anytime.jpg`、`all-projects-mac.jpg`、
`move-mac-basics-sheet.jpg`、`today-grouped-ios.jpg`，文章 4001304「An In-Depth Look at Today, Upcoming, Anytime, and Someday」、
2785159「Keyboard Shortcuts」、2803579「Scheduling To-Dos」、2803584（Quick Find 特殊列表），以及 Things for Mac 的发布说明
（culturedcode.com/things/releasenotes/，都用 curl 取）。

| 问题 | Things 的做法 | 依据 |
|---|---|---|
| 某天的项目图标 | 虚线圈（饼），和某天任务的虚线复选框一样 | someday-dashed-mac-dark.png「游泳」「需求开发模板」，list-someday.jpg「Create Photo Book」 |
| 侧边栏项目截止日 | 右对齐小字：今天到期红色「today」，一周内灰色「4d left」，再往后灰色短日期「5/16」 | sidebar-deadlines-mac.png；发布说明 3.1.3「Improved the display of deadlines for overdue projects in the sidebar」，3.21.14「spacing between a project’s title and deadline in the sidebar」 |
| 已过期的写法 | 图里没有；发布说明只说过期项目在侧边栏有专门的显示。Daybook 写红色「已过 N 天 / Nd ago」 | 见「判断」 |
| 「还剩 N 天」的界限 | 图里「4d left」旁边是「5/16」「5/31」，看不出界限 | 取 7 天（和计划里逐日显示的天数一样），见「判断」 |
| 分组的今天（Mac） | 绿色立方体 / 蓝色饼 + 粗体名字，**没有 ›**，名字下一条细线，组与组之间空很大；散项在最前面 | today-grouped-mac.png（› 只在 iOS 的 today-grouped-ios.jpg 里有，K4 照的是 iOS） |
| ⇧⌘E | 「Show/Hide later items — Inside of projects and areas」 | 2785159 |
| 以后的项放在哪 | 「Inside of projects, inactive to-dos take a back seat beneath their active counterparts」：在现在的项**下面** | 4001304 |
| 项目里已完成的任务 | 项目最后有「logged items」一段，开关「Show / Hide logged items」 | project-completed-mac-dark.png；发布说明「a project’s logged items section would not expand to reveal it」 |
| 某天里活动项目的任务 | 某天列表最后，开关「Hide items from active projects」，下面是活动项目的标题和它的某天任务；**默认展开、记住展开状态** | someday-dashed-mac-dark.png；发布说明 3.7.4「Someday items from active projects are now expanded by default and the expansion state is now preserved」，「the Someday list’s Active Projects section」 |
| 所有项目 | 每个领域末尾「Show N later projects」，列表最后「Show logged projects」 | all-projects-mac.jpg；发布说明「Made the Show Logged Projects toggle … keyboard selectable」 |
| 移动菜单 | 领域里**现在的项目全部列出**，以后的项目折在「Show N later projects」后面（不是按个数折） | move-mac-basics-sheet.jpg（Family 下 3 个现在的项目 + 「Show 3 later projects」）；发布说明「the “x later projects” entry」 |
| 随时「Show N more」 | 真的有：长的项目组只先显示几行，后面「Show 18 more」；发布说明「“# more items” section in Anytime」「the “Show # more items” button in the Anytime list」 | list-anytime.jpg（Vacation in Rome 显示 3 行 + Show 18 more） |

## 给用户的说明：「显示 / 隐藏以后的 x 项」这套逻辑到底是怎样的

Things 里所有「显示 / 隐藏…」都是**列表里的一行灰字**，点一下就地展开或收起，不是弹窗也不是设置。一共五种，各管各的：

1. **以后的项（⇧⌘E，只在项目和领域里）**
   「以后的项」= 还没完成、开始日在以后（在「计划」里）或放在「某天」的任务。它们总是排在现在能做的任务**下面**。
   - 显示时：现在的任务 → 一行「隐藏以后的项」→ 以后的任务（开始日在以后的在前，某天的最后）。
   - 隐藏时：现在的任务 → 最后一行「显示以后的 N 项」。
   - 这是**全局**偏好：在一个项目里隐藏了，所有项目和领域都隐藏；⇧⌘E 和点那一行是同一个开关。
2. **已归档的项（只在项目里）**
   项目里已经完成、已经移进日志的任务，排在项目最后，默认收起：最后一行「显示已归档的项」，点开后变成「隐藏已归档的项」，
   下面是这些任务（最近完成的在前，前面一个灰色日期块写完成日，比如「今天」）。只记在这次使用里，每个项目一样。
   还没移进日志（「移入日志」设成次日、手动）的已完成任务照旧留在原处、打勾，不在这一段。
3. **活动项目里的项（只在「某天」里）**
   「某天」列表先是不属于项目的某天任务、各领域里的某天任务和某天的项目（虚线饼）；
   然后一行「隐藏活动项目里的项」，下面是**现在进行中的项目**里那些单独放进某天的任务，按项目分组。
   默认展开（Things 也是），点了就收起，变成「显示活动项目里的项」，这次使用里一直记着。
4. **以后的项目 / 已归档项目（「所有项目」和移动菜单）**
   「所有项目」里每个领域末尾「显示另外 N 个以后的项目」（某天的、开始日在以后的项目），列表最后「显示已归档项目」。
   移动菜单里领域下面现在的项目全部列出，以后的项目同样折在「显示另外 N 个以后的项目」后面，点了就地展开（某天的画虚线饼）。
   侧边栏不显示以后的项目（Things 一样：「inactive projects disappear from the sidebar」）。
5. **随时的「显示另外 N 项」**
   随时里一个项目的任务很多时只先显示 3 行，后面「显示另外 N 项」；点了这个项目组就全部显示。Things 确实这样
   （list-anytime.jpg 的「Show 18 more」）。

## 做了什么

### 核心（`views.rs`、`organize.rs`、`domain.rs`，FFI 只追加）
- 侧边栏的项目带 `deadline`、`someday`；侧边栏另给 `later_projects`（以后的项目，侧边栏顺序），给移动菜单用（FFI：`FfiProject.deadline/someday`、`FfiSidebar.later_projects`）。
- 项目、领域视图里以后的项排在现在的项后面（`later_last`：开始日在以后的按开始日，某天的最后；已关闭的不动）。
- 项目的列表页最后一个 `Logged` 组：这个项目已归档的任务，按关闭时间倒序，照样按标签筛选（`logged_in_project`）。
  只在列表页里，视图查询和成员推导不变（侧边栏、通知不受影响）。
- 某天：活动项目（自己不在某天、开始日已到）的组排在最后，前面一个 `SectionKind::ActiveProjects` 标记（FFI kind `active_projects`）。
- 测试 `tests/list_looks.rs` 4 个；`grouped_lists.rs` 的两个某天断言加上了标记（行为变了，按 Things）。契约重放器认新 kind。

### Mac
1. **开关都是列表里的一行**（`TaskListModel.Row.Kind.toggle`、`ListToggle`，见上面的说明）：以后的项（改全局偏好，和 ⇧⌘E 同一个；
   列表头部原来的「隐藏以后的 N 项」按钮去掉了）、项目的已归档的项、某天的活动项目里的项。文案照 Things 改了：「隐藏以后的项」/「显示以后的 N 项」
   （en「Hide later items」/「Show %d later items」）。`ListOrganizing` 加了 `setHideLater`。
2. **某天的项目画虚线饼**（`ProgressPie.isDashed`）：某天列表的项目行、所有项目里的某天项目、移动菜单里的某天项目、打开某天项目时的标题。
   开始日在以后的项目照旧实线（Things 只有某天是虚线）。侧边栏没有某天项目（Things 也不显示），所以侧边栏没有虚线饼。
   重复项目（L4 的蓝色循环箭头）不在这些路径里改，没有覆盖。
3. **移动菜单**：不再「每个领域只显示 3 个项目」；现在的项目全部列出，以后的项目折在「显示另外 N 个以后的项目」后面，搜索也能找到它们。
   和所有项目共用 `list.show_later_projects` 文案，删掉了 `move.show_more_projects`（zh 原来少了「以后的」）。
4. **侧边栏截止日**（`RowFormat.sidebarDeadline`，`SidebarCellView.deadline`）：右对齐 12pt；今天到期红色「今天 / today」，已过期红色
   「已过 N 天 / Nd ago」，7 天内灰色「还剩 N 天 / Nd left」，再往后灰色「1月16日 / 1/16」；读屏加「，截止 …」。
5. **分组的今天**，和 today-grouped-mac.png 对比后改的：
   - 去掉名字后面的 ›（K4 照的是 iOS 图；Mac 没有），`chevron` 视图整个删掉；
   - 名字比行大一号（15pt 粗体，原来 14pt）；
   - 组标题行高 46 → 58pt（今天和今晚的组），组与组之间的空和名字到细线的距离接近 Mac 图；随时、某天的分组标题不变；
   - 没改的：立方体 / 饼的颜色（K3 已对）、细线（已对）、散项在最前面（已对）、点标题打开列表（Things 也能点）、今晚的「🌙 今晚」标题和之后的分组（Mac 图里没有今晚，保留）。

## 判断（Things 资料里没有答案的地方）
- 已过期项目在侧边栏的写法：图里没有，只知道 Things 专门改过它的显示。写红色「已过 N 天」，和卡片里的「已过期 N 天」同一个意思、更短。
- 「还剩 N 天」的界限：7 天。图里 4 天是「4d left」，再远的是日期，界限在 4 天到「5/16」之间，看不出来。
- 已归档的项在项目里的位置：列表最后（project-completed-mac-dark.png 是已完成的项目，只剩已归档的项，开关在最上面，和「在最后」一致）。
  已完成项目整页的样子归 L2（L2 来信：关闭的项目页列出它的已归档任务）；合并时这里的 `Logged` 组和 L2 的做法可能要协调者对一下。
- 已归档的项、活动项目里的项的展开状态只记在这次使用里（和随时的「显示另外 N 项」一样），没有存盘；以后的项是全局偏好（原来就有）。

## 截图（`docs/things-reference/daybook-listlooks-*-{light,dark}.png`，探针 `ListLooksShotProbe`，设 `DAYBOOK_LISTLOOKS_SHOTS` 才跑，窗口 orderBack）
| 对照 | Daybook |
|---|---|
| someday-dashed-mac-dark.png | `daybook-listlooks-1-someday-*`：虚线饼、绿色立方体、「隐藏活动项目里的项」 |
| sidebar-deadlines-mac.png | `daybook-listlooks-2-sidebar-deadlines-*`：今天（红）、已过 1 天（红）、还剩 4 天、1月16日、1月31日 |
| today-grouped-mac.png | `daybook-listlooks-3-today-grouped-*`：没有 ›、空更大，含今晚 |
| project-completed-mac-dark.png | `daybook-listlooks-4-project-later-logged-*`：现在的项 →「隐藏以后的项」→ 以后的项 →「隐藏已归档的项」→ 已归档的项（「今天」日期块） |
| move-mac-basics-sheet.jpg | `daybook-listlooks-5-move-later-*`：展开以后的项目，某天的项目虚线饼 |

## 测试
先写测试、看它失败（核心：编不过；Mac：编不过或断言失败），再实现。回退检查：
- 去掉 `later_last` 和某天的标记：`tests/list_looks.rs` 4 个里 2 个失败；
- 去掉 Mac 的开关行（以后的项、某天收起）：`ListTogglesTests` 4 个里 3 个失败；
- 去掉侧边栏截止日：`SidebarDeadlineTests` 失败；恢复后全过。
- `cd core && cargo test --no-fail-fast`：429 个全部通过；`cargo clippy --all-targets -- -D warnings`、`cargo fmt --check`：干净。
- `scripts/swift-test.sh`：跑了两次，都是 0 失败（804 个）；跳过 21 个截图探针（`*ShotProbe`、`JumpStartScreenshot`，只有设置对应的
  `DAYBOOK_*_SHOTS` 环境变量才跑，含新加的 `ListLooksShotProbe`）。新增 `ListTogglesTests`（4）、`SomedayDashedPieTests`（5）、`SidebarDeadlineTests`（2）；
  改了 `AreasThingsTests` 两个（今天没有 ›、名字 15pt、空更大）、`MoveMenuModelTests` 的数据（以后的项目才折）、`GroupedListTests` 一个、
  删掉 `OrganizeListTests.testHideLaterTogglesAndShowsTheCount`（头部按钮没了，由 `ListTogglesTests` 代替）。
- `scripts/csharp-binding-smoke.sh`：38 个全部通过。
- `scripts/app-smoke.sh`：`app smoke: ok`（临时数据目录、`open -g -n`，没碰 ~/Applications/Daybook.app 和用户数据）。

## 没做的 / 留给以后
- 侧边栏里打开的某天项目：Things 打开一个休眠项目时侧边栏也不列它，Daybook 一样，所以侧边栏没有虚线饼的用处。
- 不在领域里的以后的项目：移动菜单浏览时不列（没有领域可折），搜索能找到。
- 已完成项目整页（开关在最上面）：归 L2。

## 第二轮：合进 main（L4、L2，`987ab94`）

- 冲突在 `domain.rs` / `views.rs` / `daybook-ffi`（L2 的 `ProjectRow.closed` 和 L3 的 `deadline`、`someday` 都留下，FFI 都只追加）、
  `Model.swift`、`SidebarModel.swift`、`CoreTaskStore.swift`、`ProgressPie.swift`、`OrganizeWindows.swift`、`MainWindowController.swift`、两个文案 json。
- 侧边栏的项目：L2 让已完成、还没入日志的项目留在侧边栏（灰色的勾），L3 把休眠项目分到 `later_projects`；合起来是「入了日志、回收、模板不在；休眠的进 later_projects；其余（含刚完成的）在侧边栏」。
- **项目里已归档任务只有一套规则**：`views::logged_in_project`（入了日志、没回收、不是模板，最近关闭的在前）。
  - 已关闭的项目（L2，project-completed-mac-dark.png）：`query` 把它们放进项目的行里，打勾显示，**没有开关**；
  - 未关闭的项目（L3）：`list_page` 最后的 `Logged` 组，界面折在「显示已归档的项」后面。
  - 删掉了 L2 的 `logged_children_of_closed`（和 L3 的查询重复）。测试 `testAClosedProjectListsItsLoggedToDosTickedWithoutTheToggle`。
- **图标优先级：完成的勾 > 重复的循环箭头 > 某天的虚线饼 > 饼**：`ProgressPie.draw` 里 `isClosed` 先于 `isDashed`；重复项目（L4）在行和标题上隐藏整个饼、显示蓝色循环箭头。
  测试 `testIconPriorityIsCompletedThenRepeatThenSomedayThenPie`（某天 + 已完成 → 勾；某天 + 重复 → 循环箭头）。
- L2 的 `duplicating_a_to_do_copies_checklist_notes_tags_dates_and_sits_right_below`：原来的数据里被复制的任务在某天、邻居不在；L3 把项目里以后的项排在后面，
  邻居也放进某天后断言照旧（复制品紧跟原件）。
- 没有新加弹窗（没有 NSPopover）。
- 截图重新截了，多了 `daybook-listlooks-6-project-closed-*`（已完成的项目：打勾的任务直接列出）。
- 检查（合并后）：`cargo test --no-fail-fast` 453 个全过，clippy `-D warnings`、`fmt --check` 干净；`scripts/swift-test.sh` 两次都是 844 个、0 失败，
  跳过 23 个截图探针（要设 `DAYBOOK_*_SHOTS` 才跑）；`csharp-binding-smoke.sh` 39 个全过；`app-smoke.sh`：`app smoke: ok`。
