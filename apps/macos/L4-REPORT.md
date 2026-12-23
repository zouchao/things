# L4 报告：没有箭头的弹窗、勾选后稍等再消失、重复任务对照检查

分支 `w-l4`，从 main `57cde53` 开出。中途 L1 合进了 main（`78b891f`），我已经把 main 合进来（`99b9d7b`），没有冲突，之后的检查都在合并后跑。
我的提交是 `57cde53..` 本报告的提交，L1 以外的 8 个（下表，最后一个是这份报告），没有推送，也没有合进 main。

| 提交 | 内容 |
|---|---|
| `e0f520f` | 所有弹窗换成没有箭头的面板（AnchoredPanel），删掉 NSPopover 和 PopoverCloser |
| `8781030` | 「移入日志：立即」时，勾上的行先留一会儿，再淡出、收起 |
| `0ad8121` | 重复对照：补两条核心测试（副本带模板的提醒；副本不能再设重复） |
| `99b9d7b` | 合并 main（L1） |
| `4e88ae4` | 重复项目：蓝色循环箭头代替进度饼 |
| `a660ecd` | 截图发现的两个问题（面板外观、应用里的完成路径没有等待），加 L4 截图探针和 12 张截图 |
| `12644e9` | cargo fmt |
| 本报告 | `apps/macos/L4-REPORT.md` |

参考资料（都先看了再做界面）：
- Things 支持文章 2803564「Using Repeating To-Dos」、3743733「Choosing a Repeat Pattern」，2026-12-22 用 curl 读的全文。文章配图 `repeating-support-hero.jpg` 和仓库里已有的 `docs/things-reference/repeating-list-mac.jpg` 是同一张图（md5 相同），所以没有再拷一份；
- README「Repeating」一节、`docs/things-reference/README.md`；
- 已有的 `DatePanel.swift`（J3 的 Jump Start 面板），这次推广成所有弹窗共用的面板；
- `move-mac-basics-sheet.jpg`、`move-and-dates-mac-detail.jpg`：Things 的移动菜单、日期面板都是没有箭头的圆角方块。

## 1. 弹窗没有箭头

**Things 的做法**：移动菜单、Jump Start、截止日都是一个没有箭头的圆角方块，挂在选中的行（或按钮）正下方，左边和标题对齐。

**改动**：J3 的 `DatePanel` 移到 `DaybookList/AnchoredPanel.swift`，改名 `AnchoredPanel`，所有弹窗都用它。放在 DaybookList 里，是为了让快速添加和 ListDemo 也能用。

| 弹窗 | 原来 | 现在 |
|---|---|---|
| ⇧⌘M 移动、卡片的移动按钮、行菜单的「移动…」 | NSPopover（带箭头） | 深色面板，挂在行下面，左边和标题对齐 |
| 分组 ··· 的「移动」、项目 ··· 的「移动」 | NSPopover | 深色面板，挂在 ··· 按钮下面，左边对齐 |
| ⇧⌘R 重复对话框 | NSPopover | 面板，跟着系统的浅色 / 深色外观，日期规则加减时跟着变高变矮 |
| ⇧⌘T 标签编辑 | NSPopover | 面板，跟着系统外观 |
| 快速查找、继续搜索的结果页 | NSPopover | 面板，在列表顶部正中 |
| 快速添加的目标按钮（收件箱 ▾） | NSPopover | 深色面板，挂在按钮下面、左边对齐，不超出屏幕（快速添加的面板很矮，菜单要伸到它外面） |
| ListDemo 的移动弹窗 | NSPopover | 面板 |
| Jump Start、截止日、导航（⇧⌘O） | 已经是 DatePanel | 不变，用同一个面板 |

摆放规则都一样：
- 优先放在锚点下面，面板上边贴着锚点下边；下面放不下时贴在锚点上面；左右不超出窗口；
- 面板是发起它的窗口的子窗口，跟着窗口移动；
- 能成为 key 窗口，显示后焦点进面板里的输入框（新的 `AnchoredPanelContent.focusInitialResponder()`）；
- Esc 关闭：内容自己处理，焦点不在输入框里时由面板处理；点到别处（面板不再是 key 窗口）也关闭，都不写任何东西；
- 深色面板（移动、日期、导航）照 Things，浅色外观下也是深色。对话框类（重复、标签、查找）跟着系统外观。

`NSPopover` 在 Sources 里已经没有了。`PopoverCloser`、`PopoverAnchor.edge`、`RepeatPickerController.onResize` 随之变成死代码，已经删掉。

## 2. 勾选后稍等再消失

**Things 的做法**：支持文章里没有写具体时间。任务单给的是 Things 的表现：勾上后显示勾，大约 1 秒后这一行收起；这期间取消勾选，这一行就留下。我按任务单做，延迟是 1 秒。

**改动**（`TaskListController`、`TaskListModel`）：
- 设置里「移入日志」是「立即」时，勾上（⌘K、复选框、⌥⌘K 取消）的行在原位置停留 `logDelay`（默认 1 秒），显示勾和划线；之后淡出并向上收起（`removeRows`，`.effectFade` + `.slideUp`，0.25 秒）；
- 核心是立刻写入的，所以撤销、日志列表都和以前一样，只是界面晚一点把这一行拿掉；
- 停留期间再点一下（重开），这一行就留在原处；
- 连着勾几项时，从最后一项重新计时，几行一起离开；
- 停留期间列表因为别的修改重查，这一行仍放在原来的位置，不会提前消失；
- 切换列表时立刻结束停留，不会在别的列表里留下勾上的行；
- 系统设置里打开了「减弱动态效果」：到时间直接拿掉，不淡出、不收起；
- 「次日移入」「手动移入」时，行本来就留在列表里，和以前一样。

延迟可以注入，测试用 30–300 毫秒，所以整轮测试没有变慢（见第 5 节）。

## 3. 重复任务对照检查（文章 2803564、3743733 逐条）

「已有」表示 I4 或更早已经做了。这次我又看了一遍实现和测试，确认是对的。

| 规则（文章原文） | 状态 | 在哪里、怎么验证 |
|---|---|---|
| 完成后（after completion）：完成当前副本后才出现下一份，间隔从完成那天算 | 已有 | `after_completion_creates_the_first_copy_today_and_the_next_from_the_close_day` |
| 完成后模式的第一份立刻出现在今天，可以改到以后（Start the repeat schedule later） | 已有 | 同上；副本可以 ⌘S 改期 |
| 固定日程：不管完成没有都按日程生成；漏了每天的会在今天积压 | 已有 | `ux17_backlog_is_caught_up_in_order_and_rescheduling_does_not_regenerate` |
| 每周 / 每月 / 每年用 ＋ 选具体的日子（周一到周五、每月第三个周二） | 已有 | I4 的对话框和 `repeat_rules.rs`；`RepeatThingsTests.testCommandShiftR…` |
| 结束日期（只在固定日程里有） | 已有 | `count_and_until_end_the_series`；`testAfterCompletionHidesDayRulesEndAndDeadlines` |
| Add deadlines + N days earlier（15 号截止、提前 5 天，10 号出现） | 已有 | `lead_days_make_the_repeat_day_the_deadline` |
| 提醒来自模板；改模板只影响以后的副本 | 已有，**这次补了测试** | 核心 `materialise` 本来就复制规则的提醒，但没有专门的测试。新测试 `copies_take_the_reminder_from_the_template_and_edits_apply_to_later_copies` |
| Create Next Copy | 已有 | `create_next_materialises_the_nearest_occurrence_once`；规则菜单测试 |
| Show Previous Copy | 已有 | 规则菜单测试（还没有副本时不能点） |
| Pause / Resume / Stop；Stop 后模板变成普通任务，已有副本保留 | 已有 | `stop_turns_the_template_into_a_plain_item_and_keeps_copies`、`paused_rules_do_not_catch_up…` |
| 多选后一起暂停、恢复、停止，不能一起改规则 | 已有 | `pause_resume_and_stop_work_on_a_selection_as_one_undo_step`；`testBatchPauseResumeStop…` |
| 副本里的「This is a copy of a repeating to-do」，点了跳到模板 | 已有 | `testACopyCardSaysItIsACopyAndJumpsToTheTemplate` |
| 快速查找输入「repeat」/「重复」打开「重复」列表 | 已有 | `testQuickFindRepeatingOpensTheRepeatingList`（测的是快速查找里「重复任务」这一项跳到列表；按字匹配到这一项由 QuickFind 的模型测） |
| 「重复」列表：不在项目、领域里的在最前，其余按所属分组；按下一次出现排；暂停的、等待中的放在最后 | 已有 | `the_repeating_list_groups_like_anytime_orders_by_next_occurrence_and_puts_paused_last` |
| 模板里的清单不能勾，只能在副本里勾 | 已有 | 核心拒绝（`organize.rs` 的 `in_template`）；界面上复选框不可用（`RepeatRowTests`） |
| 副本不能再设重复 | 已有，**这次补了核心测试** | 界面上「重复…」不可用（I4）；核心也拒绝，新测试 `a_copy_cannot_be_made_to_repeat` |
| 重复项目里的任务不能单独重复 | 已有 | `templates_reject_date_commands_and_tasks_under_repeating_projects_cannot_repeat`；界面上不可用 |
| 提前完成：勾选模板，或者勾选计划视图里排好的副本 | 已有 | `completing_the_template_completes_the_nearest_occurrence`、`checking_a_scheduled_copy_in_upcoming_completes_that_occurrence_early` |
| 模板标题前有蓝色的循环箭头 | 已有（重复任务）；**重复项目这次补上** | 见下面 |
| 模板也能在计划视图和所属的项目、领域里看到（Of course you can also view repeating templates and their copies in the Upcoming list or their parent project or area） | 部分有 | 所属的项目、领域里能看到模板；计划视图里看到的是副本和预测行，不是模板本身。和 Things 有出入，这次没改（见第 6 节第 2 条） |

**这次的结论**：文章里的规则都已经实现。缺的是两条测试（提醒、副本不能重复，已补上）和重复项目的图标（已补上）。

### 重复项目的图标

用户原话「项目的repeat 图标应该是」后面断掉了，协调者问了用户，回复是：**重复项目（模板）在它出现的每个地方，都用蓝色循环箭头代替进度饼**。又补充了一条：模板出现在哪里保持现状，不往侧边栏里加（Things 也不把模板放进侧边栏，放进去的是副本）。

我对照了文章。文章只写了「The template has a blue circle arrow in front of the title」，没有单独说项目。`repeating-list-mac.jpg` 里只有重复任务，没有重复项目。所以项目用什么图标是用户定的，不是从 Things 抄的。

现在模板项目出现的地方，以及显示的图标：

| 位置 | 显示 |
|---|---|
| 所属领域的列表里那一行 | 蓝色循环箭头代替进度饼，标题粗体，后面是未完成数。标题前不再另画一个箭头 |
| 「重复」列表里那一行 | 同上 |
| 项目自己的标题（打开模板项目） | 蓝色循环箭头代替进度饼，和「重复」列表的标题是同一个图标。停止重复后回到进度饼 |
| 侧边栏、所有项目、移动菜单 | 模板项目本来就不在这里面（核心过滤掉了，I4 之前就是这样），按协调者的回复保持不变。生成的副本是普通项目，照常用进度饼 |

截图：`daybook-l4-5-repeating-project-*.png`、`daybook-l4-6-repeating-project-header-*.png`。

## 4. 截图（`docs/things-reference/`）

由 `Tests/DaybookAppTests/L4ShotProbe.swift` 生成，设置 `DAYBOOK_L4_SHOTS=<目录>` 才跑。它用 cacheDisplay 画窗口，面板按它在屏幕上的位置叠上去，再加一圈近似的阴影（系统阴影画在窗口外面，截不到）。

| 文件（浅色 / 深色） | 内容 |
|---|---|
| `daybook-l4-1-repeat-*.png` | ⇧⌘R：重复对话框挂在选中的行下面，没有箭头，跟着窗口的浅色 / 深色 |
| `daybook-l4-2-tags-*.png` | ⇧⌘T：标签编辑，同样的面板 |
| `daybook-l4-3-move-*.png` | ⇧⌘M：深色移动菜单，对照 `move-mac-basics-sheet.jpg` |
| `daybook-l4-4-completing-*.png` | 立即移入日志时刚勾上的一行：蓝色的勾加划线，还在原处（随后淡出收起） |
| `daybook-l4-5-repeating-project-*.png` | 领域「家庭」里：普通项目「罗马度假」是进度饼，重复项目「每月家庭账单」是蓝色循环箭头 |
| `daybook-l4-6-repeating-project-header-*.png` | 重复项目自己的标题 |

**截图发现了两个问题，已经修好**（`a660ecd`）：
1. 子窗口不继承父窗口的外观：窗口设成浅色时，重复对话框却是深色的。现在面板显示时取父窗口的外观，并加了测试，确认它会失败、修好后通过。
2. 应用里完成任务走的是 `onConfirmClose`（先查还有没有没完成的子项，必要时询问，再发命令）。这条路径漏掉了等待：单元测试里没有设置 `onConfirmClose`，所以没测到，截图里那一行直接消失了。现在两条路径都会等，另外加了测试 `testTheAppsConfirmClosePathWaitsToo`；在询问框里点了取消的话，什么都不写，这一行也不离开。

## 5. 测试

```
$ cd core && cargo test --no-fail-fast
passed 427 failed 0 ignored 3          # 新增 2 个（tests/repeat.rs）
$ cargo clippy --all-targets -- -D warnings   → 0 条
$ cargo fmt --check                            → 无差异

$ scripts/swift-test.sh    # 跑了两次，都在合并 L1 之后
8 个测试包全部通过，两次都是：通过 815，跳过 21，失败 0
  DaybookAppTests 248（第一次 24.4 秒，第二次 29.0 秒）、DaybookListTests 315、DaybookPlatformTests 93、
  DaybookCoreStoreTests 68、DaybookCommandsTests 43、DaybookSidebarTests 30、DaybookQuickFindTests 16、DaybookCoreTests 2
  整轮约 55 秒（K5 之后的水平）；新加的完成延迟测试一共约 2 秒。

$ scripts/csharp-binding-smoke.sh   → Total tests: 38, Passed: 38
$ scripts/app-smoke.sh              → app smoke: ok（临时目录、临时数据目录，不拉到前台）
```

**跳过的 21 个全是截图探针**，要设置环境变量才跑：AllProjects、AnchoredPopover、Areas、CardDateInline、CardTagsInline、CardTags、Checklist、Dates、Group、JumpStartScreenshot、ListIcons、MoveMenu、NotesMarkdown、Reminder、Repeat、Sidebar、SlimMode、TagBar、ThingsRow、ThingsSymbol，加上这次的 L4ShotProbe。
**要屏幕的显示测试这次都跑了，没有跳过**：`CardLayoutTests`、`NewTaskUserPathTests`、`PopoverAnchorTests.testOnScreenTheDatePanelTouchesTheSelectedRow`。跑测试时屏幕亮着、没有锁。

**先写测试，确认它失败，再实现：**

| 测试 | 内容 | 实现前 |
|---|---|---|
| `ArrowlessPanelTests`（新增 9 个） | 移动、标签、重复挂在行下面，左边和标题对齐；移动菜单是深色的，回车选、Esc 关闭不写；重复对话框跟着窗口外观，加日期规则时变高；标签、快速查找、继续搜索、导航都是面板；项目的移动挂在 ··· 下面；点到别处、Esc 关闭；快速添加的目标菜单；下面放不下时翻到上面 | 对着 main 的代码编译不过（没有 `AnchoredPanel`）；外观那条单独做了还原检查 |
| `CompletionDelayTests`（新增 9 个） | 勾上的行先留着再离开；停留期间重开就留下；别的修改不会让它提前离开；连着勾几项一起离开；切换列表时立刻结束；不是立即移入时和以前一样；减弱动态效果时没有动画；行上显示蓝色的勾和划线；应用的 onConfirmClose 路径也会等 | 去掉等待：6 个变红（另外 2 个是保护性的，本来就该通过） |
| `RepeatingProjectIconTests`（新增 2 个）、`RepeatThingsTests.testARepeatingProjectsHeader…` | 领域和「重复」列表里的重复项目是箭头不是饼图，位置就在饼图那里；普通项目还是饼图；重复任务还是复选框加标题前的箭头；项目标题是箭头，停止重复后回到饼图 | 实现前失败 |
| `tests/repeat.rs`（新增 2 个） | 副本带着模板的提醒，改规则只影响以后的副本；副本不能再设重复 | 核心本来就对，这两个测试第一次跑就通过。它们是这次对照检查补的测试，不是驱动实现的测试 |

**还原检查**（故意改坏，确认测试变红，之后已经改回）：
- 不让勾上的行等待：6 个变红；
- 重查时不把离开的行放回去：6 个变红；
- 减弱动态效果时也做动画：`testReduceMotion…` 变红；
- 重开时不取消离开：一开始**没有变红**。原因是 `cancelLeaving` 本身就是多余的：重开以后，重查结果里又有这一行，而且是未完成，`restoreLeaving` 已经把它从离开列表里拿掉了。所以删掉了 `cancelLeaving`。改成去掉 `restoreLeaving` 里的那一行之后，`testUntickingDuringTheWaitKeepsIt` 变红；
- 应用的 onConfirmClose 路径不等待：用这一步之前的 TaskListView 跑，新测试变红；
- 面板不取父窗口的外观：`testTheRepeatDialog…` 变红；
- 项目行不换成箭头：`testATemplateProjectRow…` 变红（6 条断言）；
- 项目标题不换成箭头：`testARepeatingProjectsHeader…` 变红。

**改了别人的测试**（接口变了，测的东西没变）：
- `PopoverAnchorTests`：删掉了两条 `anchor.edge == .maxY` 的断言。面板没有「边」的概念了，放在下面还是上面由 `AnchoredPanel.frame` 决定，新测试 `testThePanelFlipsAboveTheAnchorWhenThereIsNoRoomBelow` 测这一点；
- `MoveMenuTests`、`DatesThingsTests`、`DatesShotProbe`：`quick.destinationMenu?.contentViewController` 改成 `.controller`，`close()` 改成 `hide()`；
- `JumpStartScreenshot`：原来把日期选择器放进一个真的 NSPopover 再截图，现在放进 AnchoredPanel，和产品里一样；
- `SlimModeTests`、`PopoverAnchorTests`：只改了注释。

## 6. 和 Things 不一样、或者没做的

1. **延迟时间**：支持文章里没有写 Things 等多久。我按任务单写的约 1 秒，淡出加收起 0.25 秒。需要的话可以改 `logDelay`。
2. **计划视图里的模板**：文章说「也可以在计划视图……里看到模板和它的副本」。Daybook 的计划视图里是副本和虚线框的预测行（C1 的设计），不是模板这一行本身。没改，请协调者决定要不要改。
3. **侧边栏、所有项目、移动菜单里没有模板项目**：按协调者的回复保持现状。如果以后要放进去，核心的 `sidebar()`、`all_projects()` 要放开 `!p.template` 的过滤，行这边已经会画箭头。
4. **对话框类的面板（重复、标签、查找）是浅色的**：跟着系统外观，Things 的 Repeat 是一个窗口式的对话框，没有深色要求，所以没有强制深色。如果希望和移动菜单一样一律深色，把 `MainWindowController.present` 里的 `style` 改一行就行。
5. **右键菜单、项目 ··· 菜单、分组 ··· 菜单**还是系统的 NSMenu。NSMenu 本来就没有箭头，不算弹窗，没有动。
6. **截图里的阴影是画上去的**：面板的系统阴影在窗口外面，cacheDisplay 截不到，探针画了一圈近似的阴影。屏幕上的阴影是系统画的。

## 7. 对共享位置的改动（合并时请看一下）

| 文件 | 改了什么 |
|---|---|
| `MainWindowController.swift` | `present` / `closePopover` 换成一个 `AnchoredPanel`；删掉 `popover`、`PopoverCloser`，`PopoverAnchor` 去掉 `edge`；`refreshHeader` 多传一个 `repeating`。测试接口 `datePanelForTesting` 保留，新增 `panelForTesting` |
| `TaskRowView.swift` | 加了 `projectRepeatIcon`，和 `projectPie` 放在同一个位置；`configure` 里加了 3 行。L1 在这个文件里改的是清单部分，合并时没有冲突 |
| `TaskListView.swift`、`TaskListModel.swift` | `toggleStatus` 里的离开逻辑、`logDelay`、`leaving`；`refresh` 里给离开的行留着 `tasks` 记录 |
| `OrganizeWindows.swift` | `ListTitleView.update` 加了 `repeating` 参数（有默认值）；`TagEditorController`、`SearchResultsController` 设置了 `preferredContentSize` |
| `DaybookStore/TaskStore.swift` | 新协议 `LogModeReading`，`CoreTaskStore` 实现了它 |
| `SidebarViews.swift` | `QuickMoveController.focusField()` 改名为 `focusInitialResponder()`（实现 `AnchoredPanelContent`），只有导航弹窗用它 |
| 中英文文案 | 没有新增，也没有修改 |
| 核心 | 只加了测试（`tests/repeat.rs`），没有改代码，FFI 没变 |

## 8. 需要人工确认的（没有做过）

- 在真实的应用里打开「移入日志：立即」，勾一项，看停留和淡出的节奏是不是合适；
- 在系统设置里打开「减弱动态效果」，勾一项，看是不是直接拿掉；
- 快速添加的目标菜单放在屏幕最下方时，确认它翻到按钮上面；
- 用户确认重复项目的图标（蓝色循环箭头代替进度饼）是不是他想要的那一句。
