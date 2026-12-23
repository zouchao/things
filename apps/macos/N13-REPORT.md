# N13 报告：重复任务照 Things 3.23 显示，对照文章 2803564 检查重复功能

## 1. 结论先说

- 用户问的「重复任务现在是用外框来区分的吗」：是的。计划里还没生成的期次画虚线框，生成的副本画实线框。这是 Errand 自己加的，Things 没有。**这次去掉了外框。**
- 用户的截图（复选框的位置是灰色循环箭头）是 **Things 3.23 以前**的样子。Things 3.23（2026-08-21）改了，现在重复任务和普通任务一样有复选框，标题前多一个小图标。协调者确认按 3.23 做（2026-12-23 的回复：「Implement current Things 3.23」）。
- 文章 2803564 里的功能 Errand 基本都有（L4 逐条查过一次）。这次补了两处：
  - 行右键菜单的「重复 ›」子菜单；
  - 「重复」列表也列出提前生成的副本。

## 2. Things 怎么显示（每条带出处）

| 出处 | 原文 / 画面 | 说明 |
|---|---|---|
| 博客「Repeating To-Dos, Refined」，2026-08-19，culturedcode.com/things/blog/2026/08/repeating-to-dos-refined/ | 「Repeating to-dos now show a regular checkbox, just like any other to-do – simply click or tap it to complete the repeating to-do early.」 | 计划里的期次、模板：普通复选框，可以勾 |
| 同上，Before / Now 两张图（`docs/things-reference/repeat-upcoming-before-323.png`、`repeat-upcoming-since-323.png`） | Before：「Previously, repeating to-dos could not be completed before they arrived in Today.」复选框的位置是深灰的循环箭头。Now：普通复选框，标题前是浅蓝圆底、深蓝箭头的小徽章 | Before 和用户截图（`upcoming-repeat-mac-user.png`）一模一样，所以用户截图是 3.23 以前的。取色：圆底 #CCDFFF，箭头 #1C60C2 |
| 同上 | 「All generated copies of repeating to-dos now show a little grey repeat icon, so you can tell where they came from.」 | 副本：标题前一个小灰箭头 |
| Mac 发布说明 3.23（culturedcode.com/things/releasenotes/） | 「Added support for completing a repeating to-do early: it now shows a normal checkbox」「Added a small gray repeat icon to a copy of a repeating to-do」「Control-click the to-do and choose Repeat → Create Next Copy」「pausing, resuming, and stopping multiple repeating to-dos at once」 | 和博客一致；右键菜单里有「Repeat ›」子菜单 |
| 博客的 Repeating 列表图（`repeating-list-323.png`）、文章配图（`repeating-list-mac.jpg`） | 复选框 + 灰色日期块 + 蓝色徽章 + 标题 | 「重复」列表里的模板 |
| 博客 | 「The list will show the repeating to-dos themselves, and also any upcoming copies they've generated.」 | 「重复」列表也列提前生成的副本 |
| 文章 2803564 | 「Templates and their copies appear in the Repeating list」「view repeating templates and their copies in the Upcoming list or their parent project or area」「check off its template or scheduled copy in Upcoming」 | 同上；勾选可提前完成 |
| `list-upcoming.jpg`（文章 4001304 的配图，2026-08 更新过） | 「Practice Italian for 10 minutes」：复选框 + 蓝徽章 | 计划里的期次，3.23 的样子 |
| 博客的改期图（`repeat-reschedule-323.png`） | 拖动时、选中时：普通的选中蓝底，没有框 | 悬停、选中、拖动的样子和普通行一样 |

**没找到的**：
- 暂停或等待中的模板在计划、项目里是什么样，Things 没有图。Errand 的处理：暂停的模板不生成期次，所以计划里没有它；在所属项目里和其他模板一样是蓝徽章。
- 重复项目的副本、期次是什么样，也没有图。Errand 的处理：项目行照旧（L4：重复项目的模板用蓝箭头代替饼图）。
- 深色模式下徽章的颜色没有官方图，是我按浅色的比例调暗的。

## 3. Errand 现在的样子

| 哪种行 | 复选框 | 标题前 | 外框 |
|---|---|---|---|
| 模板（所属项目、领域，「重复」列表） | 普通复选框，勾了就提前完成最近一期（原来就是这样） | 蓝徽章：`repeat-badge` 圆底 + `on-repeat-badge` 箭头，16pt | 无 |
| 计划里还没生成的期次 | 普通复选框，勾了就提前完成这一期，提示「已提前完成 12月24日这一期」，可撤销（原来就是这样） | 蓝徽章 | 无（原来是虚线框） |
| 生成的副本（今天、计划、项目、随时，「重复」列表） | 普通复选框 | 小灰箭头：`repeat-copy-icon`，Things 官方符号 | 无（原来是实线框） |
| 重复项目的模板 | 蓝箭头代替饼图（L4，没改） | — | 无 |

其他说明：
- 深色模式：徽章的圆底变暗（#2C3F63），箭头变亮（#9DBEFF）；灰箭头也换成深色模式的灰。
- 悬停、选中、展开成卡片：和普通行一样，选中是蓝底，卡片里不画这个图标。
- 点复选框：照 Things，提前完成。没有加别的点击动作，因为徽章在标题前，不是按钮。
- 读屏（中文 / 英文）：
  - 模板：「重复，下一次 周四」/「repeats, next on Thu」；没有下一次时是「重复任务」/「repeating to-do」；
  - 期次：「重复任务，12月24日这一期」/「repeating to-do, the 12/24 occurrence」；
  - 副本：「重复任务的副本」/「copy of a repeating to-do」。

截图（`docs/things-reference/`，`ERRAND_REPEATLOOK_SHOTS=<目录> swift test --filter RepeatLookShotProbe`）：

| 文件 | 内容 |
|---|---|
| `errand-repeatlook-upcoming-light/dark.png` | 计划：普通任务、期次（蓝徽章）、提前生成的副本「交水电费」（灰箭头） |
| `errand-repeatlook-today-light/dark.png` | 今天：副本「浇花」（灰箭头，选中）、普通任务 |
| `errand-repeatlook-repeating-light/dark.png` | 「重复」列表：模板（蓝徽章）和提前生成的副本（灰箭头），按日期排在一起 |

## 4. 对照文章 2803564 逐条检查

| 功能 | 状态 | 在哪里 |
|---|---|---|
| 文件 › 新建重复任务 | ✅ | `MainWindowController.newRepeatingToDo`；`RepeatThingsTests.testFileNewRepeatingToDo…` |
| 事项 › 重复…（⇧⌘R），给已有的任务设重复 | ✅ | `repeat.set`；`testCommandShiftROpensTheThingsDialog…` |
| 重复项目（项目 ··· › 重复） | ✅ | `testTheProjectMoreMenuHasRepeat`；核心 `a_repeating_project_copies_its_subtree_with_new_ids` |
| 完成后 / 每天 / 每周 / 每月 / 每年 | ✅ | `RepeatPickerController`；`repeat_rules.rs` |
| 指定日子（＋ 按钮、多个星期几、每月第三个周二） | ✅ | `testMonthlyThirdTuesdayWithDeadlines…` |
| 模板上设提醒 | ✅ | 对话框里的「提醒」；`copies_take_the_reminder_from_the_template…` |
| 添加截止日期 +「提前 N 天」 | ✅ | `lead_days_make_the_repeat_day_the_deadline` |
| 副本里的「这是重复任务的一份副本」，点了跳到模板 | ✅ | `testACopyCardSaysItIsACopyAndJumpsToTheTemplate` |
| 规则菜单：修改规则…、创建下一份、显示上一份、暂停、恢复、停止（停止后变成普通任务） | ✅ | 卡片的规则行 `TaskListController.ruleMenu`；`testTheTemplateRuleMenuHas…`、`stop_turns_the_template_into_a_plain_item…` |
| 同上，从右键菜单进（Things 3.23：「Control-click → Repeat → Create Next Copy」） | ✅ **这次补上** | 原来只有一项「重复…」。现在模板和期次上是「重复 ›」子菜单，选了几项时只有暂停 / 恢复 / 停止；`RepeatRowMenuTests` |
| 多选后一起暂停、恢复、停止，不能一起改规则 | ✅ | `testBatchPauseResumeStop…`、`pause_resume_and_stop_work_on_a_selection…` |
| 「重复」列表分组：不属于项目、领域的在前，其余在所属下面 | ✅ | `the_repeating_list_groups_like_anytime…` |
| 按下一次出现排序 | ✅ | 同上 |
| 暂停的、等待中的放在最后 | ✅ | 同上（「已暂停」组） |
| 「重复」列表里也有副本（Templates and their copies appear in the Repeating list） | ✅ **这次补上** | 原来只有模板。现在加上排在以后、还没完成的副本，和模板一起按日期排。今天的副本在今天里，已完成的和停止的规则的副本不在。核心 `the_repeating_list_also_shows_upcoming_copies_by_date`，Mac `testAnUpcomingCopyIsListedInTheRepeatingList…` |
| 快速查找输入「repeat」/「repeating」/「重复」，找到「重复」列表 | ✅ | `QuickFindModel` 的 `.repeating`；`testQuickFindRepeatingOpensTheRepeatingList` |
| 计划里有模板（的期次）和副本 | ✅ | 期次是 `模板ID@日期` 的预测行（C1）；这次换了样子 |
| 所属项目、领域里有模板和副本 | ✅ | 模板蓝徽章，副本灰箭头 |
| 勾模板或计划里排好的副本，提前完成 | ✅ | `completing_the_template_completes_the_nearest_occurrence`、`checking_a_scheduled_copy_in_upcoming…`、`testClickingTheCheckboxOfAnUpcomingOccurrenceCompletesItEarly` |
| 模板里的清单不能勾 | ✅ | `testChecklistItemsInATemplateCannotBeTicked`；核心拒绝 |
| 副本、重复项目里的任务没有「重复」（置灰） | ✅ | `testRepeatIsDisabledForCopiesForecasts…`、`testCopiesAndPlainToDosKeepRepeatEllipsis` |
| 模板和副本的样子 | ✅ **这次改了** | 见第 3 节 |

**文章以外、3.23 新加的，这次没做**：
- **改期选择**：博客写固定日程的任务挪到别的日子时，会问「Make Exception」（只改这一份）还是「Update Rule」（以后都按新日子）。Errand 现在：改副本的日期就是只改这一份（UX17），不问；计划里的期次不能直接改日期（悬停的日历不出现）。
  - 要照做，需要：核心新加一条「按某一期改规则」的命令；期次的日期命令先落实副本；再加一个询问框。比这次的范围大。
- **重复项目提前开始**：「as soon as you edit its to-dos, Things offers to create the next copy of the project ahead of time」，也没做。现在手动「创建下一份」可以达到同样效果。

## 5. 测试

先写测试，看它失败，再实现；关键的测试做了还原检查。

| 测试 | 测什么 | 失败过吗 |
|---|---|---|
| `RepeatLookTests`（新增 9 个） | 期次、副本、模板：可见可点的普通复选框；标题前的标记种类和位置；浅色和深色下行背景都没有框（检查原来画框的位置是透明的）；期次点复选框就提前完成并有提示；徽章跟着外观变色；中英文读屏；「重复」列表里的副本 | 实现前编译不过（没有 `repeatMark`、`RepeatMarkImage`、`repeatCopyIcon`）。还原检查：把画框的代码放回去，「no frame」的断言变红 |
| `RepeatRowMenuTests`（新增 3 个） | 模板的「重复 ›」子菜单（创建下一份、暂停后变成恢复）；期次的子菜单作用到它的模板（停止）；副本、普通任务还是「重复…」 | 实现后才写，所以做了还原检查：关掉子菜单的分支，3 个全红 |
| `tests/repeat.rs::the_repeating_list_also_shows_upcoming_copies_by_date`（新增） | 副本按日期排在模板中间；今天的副本、停止的规则的副本、已完成的副本不在 | 实现前失败（列表里没有副本） |
| `RepeatRowTests.testTemplatesHaveABlueCircleArrowBeforeTheTitleAndCopiesAGreyOne`（**改了**） | 原来断言「副本是普通的一行，没有图标」。这条和 Things 3.23 相反，改成断言副本有灰箭头 | 改之前，新实现让它失败了，这是预期的 |

### 命令和结果

```
cd core && cargo test --no-fail-fast      passed 518 failed 0 ignored 4
cargo clippy --all-targets -- -D warnings 无警告
cargo fmt --check                         通过
scripts/swift-test.sh 第一遍               Executed 360 tests, 34 skipped, 0 failures
scripts/swift-test.sh 第二遍               Executed 360 tests, 34 skipped, 0 failures
scripts/csharp-binding-smoke.sh           Total 44, Passed 44
scripts/app-smoke.sh                      app smoke: ok
```

- **跳过的 34 个全是截图探针**，要设置环境变量才跑。新加的一个是 `RepeatLookShotProbe`，其余是已有的：AllProjects、AnchoredPopover、AreasProjects、Areas、AreaUpcoming、CardDateInline、CardTagsInline、CardTags、ChecklistDrag、Checklist、ContinueSearch、CrossWindow、DarkPanels、Dates、Errand、EveningLeave、Group、InPlace、JumpStartScreenshot、L4、ListIcons、ListLooks、MoveMenu、NotesMarkdown、Reminder、Repeat、SidebarReorder、Sidebar、SlimMode、TagBar、ThingsRow、ThingsSymbol、Windows。没有跳过的显示测试。
- 第一次跑全套时 `ThingsSymbolWiringTests.testRowIconsAreThingsSymbols`（J1）失败了：它断言模板箭头是用 `repeatArrow` 着色的 Things 符号。改法：徽章图仍然标记为 Things 的 repeat 符号，测试改成断言不靠 tint 着色（颜色画在图里）。改完以后两遍都全绿。

## 6. 改了哪些文件

| 文件 | 改了什么 |
|---|---|
| `ErrandList/TaskRowView.swift` | 删掉 `drawRepeatFrame` 和行视图的 `repeatStyle`；标题前的 `repeatIcon` 按种类显示蓝徽章或灰箭头（`repeatMark`）；读屏文字 |
| `ErrandList/RowBadges.swift` | `RepeatMark`、`RepeatMarkImage.badge`（每次绘制时按外观取色，不缓存） |
| `ErrandList/Theme.swift` | 新 token：`repeat-badge`、`on-repeat-badge`、`repeat-copy-icon` |
| `ErrandList/TaskListView.swift` | 行视图不再传 `repeatStyle`；右键菜单的「重复 ›」子菜单 |
| `ErrandList/TaskListModel.swift` | `Row.occurrence`（读屏用） |
| `ErrandApp/MainWindowController.swift` | `selectionIsAllTemplates` 把期次也算进去，期次的「修改规则…」作用到模板 |
| `ErrandCommands/Localization/*.json` | 新增 `repeat.spoken.*` 四条；删掉不再用的 `repeat.badge.copy`、`repeat.badge.forecast` |
| 核心 `repeat.rs` | `repeating_list` 加上以后的副本（`upcoming_copies`）。FFI 没变 |
| `docs/ui-design.md` §5.1、`docs/things-reference/README.md` | 写明新的样子和出处 |
| 参照图（只供对照，不打包） | `upcoming-repeat-mac-user.png`（用户截图）、`repeat-upcoming-before-323.png`、`repeat-upcoming-since-323.png`、`repeat-reschedule-323.png`、`repeating-list-323.png`（博客配图） |

和别的任务可能冲突的地方：`TaskRowView.swift` 的 `configure`（N12 如果改了行菜单或行），`TaskListView.swift` 的 `contextMenu(forRow:)`（N12 的「转为项目」可能也加在行菜单里）。
