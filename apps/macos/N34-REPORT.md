# N34 报告：明天、任意一天的页、笔记页，以及特殊列表的图标

分支 `w-n34`，从 main `ba8ae23` 开出。没有推送，也没有合进 main。

## 哪些是 Things 的，哪些是 Errand 自己的

| | Things | Errand |
|---|---|---|
| 明天 | 有（3.11 起） | 照着做 |
| 任意一天的页 | 没有 | **Errand 自己的** |
| 笔记页 | 没有（Things 没有笔记这种项） | **Errand 自己的** |
| 明天、有截止日期、重复任务、所有项目、已归档项目的图标 | 标题和 Quick Find 里有 | 照着画 |
| 某一天、笔记的图标 | 没有 | **自己设计的**，用 Things 的画法 |
| 「前往」菜单里的图标 | 不知道：没有一页展示打开的菜单 | 有 |

## Things 怎么做（2026-12-27 用 curl 取）

支持文章 2803584、2803579、2785159，Mac 发布说明，博客「The Quick Find Update」的配图，2803584 的视频。细节和原文在 `docs/things-reference/README.md` 的 Go To 一节。

- **明天**：「everything scheduled for the next day」。不能固定在侧边栏，没有快捷键。
- **不分组**：配图（`quickfind-lists-311.png`）里依次是计划的粉色日历图标和标题、日历事件、标签栏，然后是一个平的列表，项目名用灰字写在任务下面。任务书说按项目、领域分组，但 Things 不是这样；只有今天有分组的设置。所以这里没有分组。
- **可以编辑**：发布说明有「Improved drag & drop behavior in the Tomorrow list」（3.15.8），另一条提到在明天和计划里拖重复任务。
- **图标**（视频截图 `quickfind-special-icons-2026.png`）：重复任务是浅蓝圆底加深蓝箭头；已归档项目是一叠加一个打勾的实心圆；有截止日期是红旗；设置是灰色齿轮。

## 1. 明天

- 成员和顺序跟计划里那一天的分组一样：笔记在内，重复任务的预测期次排在最后。平的列表，有标签栏。
- 可以编辑。⌘N、⌘V、⌥⌘V、从别的窗口拖进来，都会给上明天的日期，一步撤销。拖动和 ⌘↑/⌘↓ 改顺序，计划里跟着变。
- 预测的期次在这里不能拖，因为它还不是真的任务。
- 过了零点自动换到新的明天，窗口不用重开。
- 没有日历事件：Errand 没有接日历。
- 入口：显示 › 前往（特殊列表的第一个）、Quick Find、`errand://show?id=tomorrow`。窗口会记住它。以前 Quick Find 和链接里的「明天」打开的是计划。

## 2. 任意一天的页

- 在 Quick Find 里输入 "12/31"、「周五」、"next friday"、"in 3 days"，第一行是「前往 1月1日 周五」。用的是核心里 When 输入框的那个解析。只输入一个数字不算日期。
- 用法和明天一样。标题是「1月1日 周五」/「Friday, Jan 1」，12 个月以后的加上年份。
- 今天的日期打开今天，明天的日期打开明天。
- 链接 `errand://show?id=2027-01-01`；窗口会记住。
- **过去的日子没有页**（任务书让我决定）。过去安排的任务，没做完的都在今天，做完的在日志里按日期排，再做一页只是重复日志。
  - Quick Find 对过去的日期不给这一行，链接报 `invalid_argument`。
  - 开着的某一天到了，窗口自动换到今天；关着的窗口恢复时也一样。

## 3. 笔记页

- 全部没有归档、不在垃圾箱里的笔记，**不看 When**：某天的、以后的、休眠项目里的都在。只看随时的话，会漏掉这些，而这一页是用来找笔记的。随项目或分组归档的、重复项目模板里的不在。
- **像随时那样按领域、项目分组**：笔记多半没有日期，人记得的是它属于哪个项目。定在以后的笔记带灰色日期。
- 不能在这里新建、粘贴或移动进来，和别的特殊列表一样。
- 入口：Quick Find、显示 › 前往（最后一个）、`errand://show?id=notes`。不在侧边栏。

## 4. 图标

- 标题、Quick Find 的行、「前往」菜单三处用同一套图标。测试检查每一种 `ListIcon` 都画得出来、互不相同、边上没有被切掉。
- 自己设计的两个：某一天是 Things 的日历框，里面一格填实；笔记是橙色的纸，折一个角，三道横线。颜色在 `Theme.listNotes`，浅色深色各一个。
- 所有项目图标的圆弧缩小了一点，原来边上被切掉一点。

## 顺带修好的错误

- **直接打字搜索时，第一个字不显示在查找框里**（只在和 Errand.app 一样的外观下出现）。
- **打开侧边栏里没有的列表时，侧边栏还亮着「今天」**，这时点「今天」没有反应。现在什么都不选。
- **只读的列表里，「新建任务」「新建笔记」「粘贴」没有置灰**，以前只有重复任务页置灰。现在标签页、有截止日期、所有项目、已归档项目、笔记都置灰。
- VoiceOver 念特殊列表的名字时，念的是文案的键名。

## 合并时要看的地方

- 核心新增 `CreateTarget::On`、`OrderList::On`、`day_page`；命令目录新增 `nav.tomorrow`、`nav.notes`；契约样例新增 `day_pages.json`。没有改表。
- 删掉了没用的 `FocusContext.isRepeatingList`、`notInRepeatingList` 和对应的文案。

## 测试

先写测试、看着失败，再实现。

- **核心** `day_pages.rs`，19 个：成员、月末、闰日、很远的预测、跳过和暂停的期次、零点、标签、新建、排序、从别处拖进来、链接、窗口恢复、输入日期、笔记页。
- **Mac**：新文件 `DayPageStoreTests` 10 个、`DayPageListTests` 7 个、`SpecialListsWindowTests` 11 个；`GoToMenu`、`ItemLink`、`ListIcons`、`QuickFindModel`、`QuickFindController` 的测试也加了。
- **撤回检查**：核心 14 处，Mac 16 处，每一处都有测试失败，放回来通过。核心有一处（从计划的另一天拖进来）第一次没有测试失败，补了测试再查，能抓住了。

## 跑过的检查

- `cargo test --no-fail-fast`：664 个通过，0 失败，4 个忽略（原来就有的）。clippy `-D warnings`、fmt `--check` 干净。
- `scripts/swift-test.sh` 两遍：每遍 1291 个，1224 个通过，0 失败，67 个跳过。其中 55 个是截图探针；**12 个因为屏幕锁着而跳过**（N34b 时在解锁的屏幕上补跑，都通过，见最后一节）：
  - `CardLayoutTests` 5 个、`NewTaskUserPathTests` 1 个（窗口动画）；
  - `ChecklistInteractionTests` 3 个、`QuickEntryLayoutTests` 1 个（鼠标跟踪）；
  - `GetInfoTests.testTheKeysReachTheDialog`、`PopoverAnchorTests.testOnScreenTheDatePanelTouchesTheSelectedRow`。
- `scripts/csharp-binding-smoke.sh`：53 个通过。`scripts/app-smoke.sh`：通过。`scripts/unused-l10n-keys.py --check`：没有多余的键。

## 截图

`docs/things-reference/`，浅色、深色各一张，在和 Errand.app 外观一样的宿主里画（AppLookHost）：

- `errand-tomorrow-*`：明天；
- `errand-datepage-1-quickfind-*`、`-2-page-*`：输入日期，打开那一天；
- `errand-notespage-*`：笔记；
- `errand-specialicons-1-quickfind-*`、`-2-goto-*`、`-3-titles-*`：三处的图标。

重新生成：`ERRAND_SPECIAL_SHOTS=<目录> swift test --filter SpecialListsShotProbe`。

# N34b：已归档项目按月分组

接在 `9f177c8` 后面。

## Things 怎么做

2803584 的 Mac 视频（2026 年 8 月）里有这一页，截图存成 `docs/things-reference/logged-projects-mac.png`，iPhone 的视频里一样。

- 标题下面是标签栏，然后按月分组，新的在前：「August」「July」「June」「April」「February」。没有项目的月份不出现。分组标题是普通粗体字加一条细线。
- 每一行：打勾的实心圆、蓝色的完成日期（「Aug 13」）、标题、下面灰色的领域名。
- **两件事没有图能看到**：更早年份的标题怎么写，同一个月里几个项目怎么排。

## Errand 现在的做法

- **分组**：今年写「8月」/「August」，别的年份写「2025年12月」/「December 2025」，和「有截止日期」用同一个函数。更早年份的写法是我定的。
- **排序**：组内按完成时间，新的在前，和月份的方向、日志的顺序一致。
- **按完成的那一天归月，不按归档的那一天**：11 月 30 日 23:59 完成、零点以后才归档的，在 11 月。已取消的项目也在里面，和以前一样。
- 重新打开的项目离开它的月份，空了的月份一起消失；撤销后回到原来的位置。
- 照 Things 一起补上的：标签栏，每行的完成日期和领域名。以前这一页是一个平的列表，这三样都没有。
- 页面开着过年，「12月」会变成「2026年12月」。

**和任务书说的不一样**：Errand 的日志是**按天**分组，不是按月，没有现成的按月分组可以直接用。我把日志的排序和分组提成一个函数 `by_closing`，日志一天一组，已归档项目一个月一组，没有写第二份。

**和 Things 还不一样的**：日期是灰色块，标题有删除线。这是 Errand 日志里现在的样子，这里保持一致，没有单独改。Things 的日志从发布说明看也有月份分组（「empty Today/month sections could appear in the Logbook」），Errand 的日志要不要改，请你决定。（N34c 已经改了，见下一节。）

## 合并时要看的地方

- 核心新增 `PageKey::LoggedProjects`，FFI 的 `list_page` 认 `logged_projects`；契约样例新增 `logged_projects.json`，三边都重放。没有改表。
- `RowFormat.deadlinesTitle` 改名为 `plainTitle`，因为两个列表都用它。
- 「所有项目」最后的「显示已归档项目」没有动，还是不分组。

## 测试和检查

先写测试、看着失败，再实现。

- **核心** `all_projects.rs` 加 5 个：每个月的成员和顺序、跨年、零点前完成、重新打开和撤销、标签筛选。
- **Mac** `AllProjectsTests` 加 4 个：标题和行、重新打开和撤销、开着过年、标签筛选。
- **撤回检查** 13 处（核心 8，Mac 5），每一处都有测试失败，放回来通过。
- `cargo test --no-fail-fast`：669 个通过，0 失败，4 个忽略。clippy、fmt 干净。
- `scripts/swift-test.sh` 两遍，屏幕解锁：每遍 1295 个，1240 个通过，0 失败，55 个跳过，全部是截图探针。**上次跳过的 12 个显示测试两遍都跑了，都通过。**
- C# 54 个通过，`app-smoke.sh` 通过，没有多余的文案键。

截图：`docs/things-reference/errand-loggedprojects-{light,dark}.png`，还是用 `SpecialListsShotProbe` 生成。

# N34c：日志照 Things 分组

接在 `20fed31` 后面。

## Things 怎么做

官方文章和博客里没有日志的图，这次用的是发布说明和用户截图（来源写在 `docs/things-reference/README.md`）。

- **分组**：「Today」「Yesterday」，然后一个月一组（「July」「June」），新的在前。中文版是「今天」「昨天」。标题是普通粗体小字加细线，没有内容的组不出现。
- **日期**：和打勾的方框一样的蓝字，没有灰色底。今天写「today」，今年写「Jul 4」，别的年份写全（「04/30/2024」）。
- **标题**：正文色，**不划线**。只有取消的划线（发布说明：「Canceled to-dos now show strikethrough, as on the Mac」）。
- **项目、领域名**：在标题下面，和标题对齐，不是和日期对齐。
- **没有图能看到**：更早年份的分组标题怎么写。沿用 N34b 的「2025年12月」/「December 2025」。

参考图：`logbook-mac-months.png`（fortelabs.com，只留了不含私人内容的上半部分）、`logbook-mac-lognow.png`（原作者已经涂掉内容）。

## Errand 现在的做法

- 日志分「今天」「昨天」「12月」「10月」「2025年12月」。按完成的那一天算，不按归档的那一天。昨天是上个月或去年的最后一天时，仍然是「昨天」。
- 行的样子照上面改了：蓝字日期、不划线、领域名和标题对齐、别的年份写全。
- **同样的行也用在**：已归档项目、项目页里已归档的项、「继续搜索」的日志结果。项目页里的标题是灰的，Things 的图里也是。
- 日志开着过零点会重新分组。以前跨日的通知里没有日志，现在有了。
- 按标签筛选后不留空的组。**这是原来就有的问题**：以前筛选后会留下空的日期标题。
- 关闭日在今天以后的项（往西飞过时区、日期回拨）放在「今天」里。

**没有改的**：已完成但还没归档的项，在原来的列表里照旧划线。垃圾箱的样子也没变。

## 和 Things 还不一样的

两样 Things 有、Errand 没有，任务书没有要求，我没有加：

- 有待归档的项时，日志顶上的蓝色「Log Now」按钮。Errand 用 ⇧⌘Y。
- 日志很长时底部的「More items」。Errand 一次列出全部。

## 合并时要看的地方

- 没有改表，也没有改 FFI 的函数和字段。日志的分组除了 `closed_on`（现在只有今天、昨天），还会有 `month`。Windows 版以后画日志时要处理这两种。
- 跨日的变更通知（`ChangeSet.views`）总是带上 `logbook`。并行的分支如果有测试写死了跨日通知的视图列表，要加上它。
- `RowFormat.spokenHeader` 多了一个 `title` 参数，读屏念的和画出来的一样。以前英文界面里「December」会念成「Month 12」，「有截止日期」「已归档项目」也有这个问题，一起好了。
- `Row.dateChip` 不再管关闭日，关闭日是新的 `Row.closedDate`。

## 测试和检查

先写测试、看着失败，再实现。

- **核心** `logbook_trash_dayclock.rs`：原来「按天分组」的 1 个测试换成 6 个（今天、昨天、各月；昨天跨月跨年；零点前完成；关闭日在以后；标签筛选；零点通知）。契约样例 `log_modes.json` 加了跨到第三天的一步，三边都重放。
- **Mac** 新的 `LogbookListTests` 11 个；`DateChipRowTests`、`AllProjectsTests`、`ListTogglesTests`、`DatesThingsTests`、`CoreTaskStoreAcceptanceTests` 里原来断言灰色块或按天分组的，改成新的样子。
- **撤回检查** 22 处（核心 6，Mac 16），每一处都有测试失败，放回来通过。
- `cargo test --no-fail-fast`：674 个通过，0 失败，4 个忽略。clippy、fmt 干净。
- `scripts/swift-test.sh` 两遍：每遍 1306 个，1239 个通过，0 失败，67 个跳过。其中 55 个是截图探针，**12 个因为屏幕锁着而跳过，两遍都没有跑到**：`CardLayoutTests` 5 个、`ChecklistInteractionTests` 3 个，`NewTaskUserPathTests`、`QuickEntryLayoutTests`、`GetInfoTests`、`PopoverAnchorTests` 各 1 个。这次改了行里标题的约束，**请合并后在解锁的屏幕上补跑 `CardLayoutTests` 和 `NewTaskUserPathTests`**。
- C# 54 个通过，`app-smoke.sh` 通过，没有多余的文案键。

截图（浅色、深色，AppLookHost）：`errand-logbook-months-*`、`errand-logbook-project-*`（项目页里已归档的项）是新的；`errand-loggedprojects-*`、`errand-continuesearch-2-results-*` 重拍了。
