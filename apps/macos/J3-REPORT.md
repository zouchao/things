# J3：日期的收尾工作，照 Things 3 的 Mac 版

分支 `w-j3-dates`，从 main `af43234` 开出。没有推送，也没有合并进 main。
J1 也要改 `DaybookApp/DatePicker.swift` 里的图标那几行，按协调者的分工，这次没有动 `DatePicker.swift`。新面板放在单独的新文件 `DatePanel.swift` 里。

## Things 怎么做（查证）

| 问题 | Things | 依据 |
|---|---|---|
| 项目、领域等列表里，以后开始的任务 | 标题前有一块灰色日期块「Nov 13」 | `sidebar-project-mac.png` |
| 日志 | 每行前面是完成日期 | Mac 发布说明（文章 1100684、2409117）：「Full completion dates are now displayed in the Logbook」，还修过「日志里完成日期和标题之间多出空隙」的问题 |
| 计划 | 没有日期块：已经按天分组 | `list-upcoming.jpg` |
| 右键菜单 | When…、Move…、Tags…、Deadline…… | 文章 9651894 的 `move-mac-removing-sheet.jpg`（README「Move」一节） |
| 收起的行上 ⌘S | 选中的行下面出现一个深色的小输入框（「to\|」「tom 10」），没有箭头 | `scheduling-mac-sheet.jpg`、README「When / Deadline」 |
| 快速添加的「Inbox」按钮 | 打开同一个 Move 菜单，「所有高级操作」都能用 | 文章 9651894「Using Move in Quick Entry」 |
| 收件箱 + 截止日 | **留在收件箱** | 见下 |

收件箱 + 截止日：文章 4001304 写的是「把任务移进某个列表，或给它设了未来的日期，它就会离开收件箱」，没有提截止日。文章 2803579 写的是「带截止日的任务仍是活动的」，指的是随时里的任务。
Mac 3.15.9 的发布说明（文章 1100684）里有一条修复：「Fixed a bug where the Inbox could erroneously display a red badge when it contained no items with deadlines」。
收件箱的红色角标就是数收件箱里带截止日的项，可见 Things 里收件箱可以有带截止日的项。所以这次改了核心、契约样例和文档。
另外，文章 2803579 写着「Anytime from the Inbox, use Move → No Project」，可见在 Things 里，收件箱的任务选「无项目」就会进随时。

## 做了什么

### 1. 标题前的日期块（`TaskListModel.Row.dateChip(_:view:today:)`）
- 项目、领域、分组、随时、标签列表：开始日在今天以后的任务，标题前显示灰色日期块。一周内写星期（「周四」），否则写「1月13日」。
  随时里只有已经开始的任务，所以随时里实际不会出现日期块（以后开始的任务在计划里）。规则仍覆盖随时，以防以后随时列表包含未开始的项。
- 日志：显示关闭日（完成或取消的那一天）。当天写「今天」，以前的日子写「12月21日」，已过去的日子不写星期。`TaskRow` 新增 `closedDay`，从 FFI 已有的 `closed_day` 读，没有改 FFI。
- 重复列表照旧显示下一次出现日（I4）。计划、收件箱、今天、某天没有日期块。今天、今晚的项照旧是 ⭐ / 🌙。
- 继续搜索的结果页：任务行用同一条规则（日志里的写完成日），日期块放在标题前。`DateChipLabel` 改成 public，给结果页用。
- 读屏时先读日期块。

### 2. 右键菜单的「计划…」「截止日期…」
I2 已经把这两项加进了行菜单（`RowContextMenu`），点了就发 `when.jump_start` / `deadline.set`。这次补了测试：在多选的行上点「计划…」，打开第 3 项里的日期面板；输入「tom」后回车，两行都改了。「截止日期…」输入「17d」也能写进去。

### 3. 收起的行上的日期面板（`DaybookApp/DatePanel.swift`）
- 原来是带箭头的 NSPopover，现在换成无边框的子面板：深色圆角（和卡片里的下拉列表同一个底色），挂在行的正下方，左边和标题对齐。下面放不下时贴在行的上面，也不会伸出窗口。
- 面板是主窗口的子窗口，跟着窗口移动。它能成为 key 窗口，焦点直接在自然语言输入框里。Esc 关闭且不写入，回车选中（这部分沿用 DatePickerController 的键盘处理）。
  打字后面板会跟着变矮，只剩建议行（监听 `preferredContentSize`）。点了别处（面板不再是 key）、换列表、打开别的弹窗都会关掉面板；关掉后焦点回到主窗口。
- 锚点的算法没有变（`PopoverAnchor`、`lastPopoverAnchorForTesting`）。PopoverAnchorTests 原来的意思是「锚点贴着选中的行」，现在仍然成立。屏幕上的那条测试改名为 `testOnScreenTheDatePanelTouchesTheSelectedRow`，改成检查没有 Popover 窗口、面板上边和行下边的误差在 1pt 以内。
- 卡片里的日期输入框（I3）和别的弹窗（移动、标签、提醒、重复、快速查找）都没有改。

### 4. 快速添加的「无项目」
- 移动菜单的「快速添加」模式也列出「无项目」，放在收件箱下面。选了以后按钮显示「无项目」，存成随时、不属于任何项目。标题里的日期照样识别：「Buy wood tomorrow」会存成明天、无项目。
- 核心：quick entry 的 `list` 接受 `no_list`，和移动命令目标用同一个稳定字符串（`quick_entry::NO_LIST`），建成随时，仍是一条命令、一次撤销。
  选了收件箱或无项目时，存之前不再检查目标是否存在。

### 5. 收件箱 + 截止日（核心）
- `ops.rs set_deadline`：删掉「收件箱项设截止日转为随时」的规则。
- `views.rs`：收件箱项有截止日、还没到期时，也出现在计划里（和随时的行一样，按截止日分组）；到期时进今天，侧边栏今天的红色数字也算它。
- 新增契约样例 `core/fixtures/contract/inbox_deadline.json`，Rust、Swift、C# 三个重放器都跑它。改了 `requirements.md` §2.2 的决策表（加了两行）和「边界」那一段。
- 改了的旧测试：`views.rs` 的 `boundary_deadline_on_an_inbox_item_files_it_as_anytime` 改成 `a_deadline_on_an_inbox_item_keeps_it_in_the_inbox_like_things`；`quick_entry.rs` 的「只有截止日」那一段；Swift 的 `testDeadlineOnAnInboxTaskTurnsItIntoAnytime` 改成 `…KeepsItInTheInbox`；I3 截图探针里一句过时的注释。

## 测试（先写、看着失败、再实现）

- 新增：`DaybookListTests/DateChipRowTests`（3 个）、`DaybookAppTests/DatesThingsTests`（5 个）、Rust `quick_entry_to_no_project_goes_to_anytime`、契约样例 `inbox_deadline.json`。
- 回退检查：把核心的改动反向应用后，`inbox_deadline.json`、`explicit_fields_list_and_deadline` 失败。把面板那一支关掉（`if false, …`）后，`DatesThingsTests` 的两个面板测试失败。恢复后都通过。
- `cd core && cargo test --no-fail-fast`：395 个通过，0 失败。`cargo clippy --all-targets -- -D warnings`、`cargo fmt --check` 通过。
- `scripts/build-xcframework.sh && cd apps/macos && swift test` 跑了两遍，都是 672 个测试、0 失败，跳过 21 个：
  - 13 个截图探针（没有设置环境变量）；
  - 8 个要求屏幕亮着、没锁屏的测试（这次跑的时候屏幕锁着）：CardLayoutTests 的 5 个、`JumpStartScreenshot.testCaptureLightAndDark`、`NewTaskUserPathTests.testNewTasksEndedBySidebarClickOrReturnKeepTheirCellsFullHeight`，以及改过的 `PopoverAnchorTests.testOnScreenTheDatePanelTouchesTheSelectedRow`。最后这条在亮屏时要再跑一次。
- `scripts/csharp-binding-smoke.sh`：35 个全部通过（包括新的契约样例）。
- `scripts/app-smoke.sh`：通过（用临时目录和临时数据，`open -g -n`，没有碰 `~/Applications/Daybook.app` 和用户数据）。

## 截图（`docs/things-reference/`）

由 `Tests/DaybookAppTests/DatesShotProbe.swift` 生成（设置 `DAYBOOK_DATES_SHOTS=<目录>` 才跑），离屏绘制，子窗口按位置画进同一张图：

| 内容 | 浅色 / 深色 | 对照 |
|---|---|---|
| 项目里的「1月13日 打印讲义」「周四 彩排一遍」、⭐ 查季度数据 | `daybook-dates-1-project-light.png` / `-dark.png` | `sidebar-project-mac.png` |
| 日志：「今天」「12月21日」 | `daybook-dates-2-logbook-*.png` | 发布说明 |
| 收起的行上 ⌘S，行正下方没有箭头的面板，输入「tom」 | `daybook-dates-3-panel-*.png` | `scheduling-mac-sheet.jpg` |
| 快速添加的目标菜单：收件箱、无项目、领域、项目 | `daybook-dates-4-quickentry-*.png` | `move-mac-quickentry-sheet.jpg` |

## 留给以后

- Things 的收件箱角标在有带截止日的项时变红。Daybook 侧边栏的收件箱只有灰色计数，没有加这个红色角标（不在这次任务范围内）。
- 日志里的日期块是关闭日，和分组标题（同样是关闭日）有重复。Things 也是这样，所以保留。
