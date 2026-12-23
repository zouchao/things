# N17 报告：「有截止日期」列表，搜索也能找到它

分支 `w-n17`，从 main `84108b2` 开出。提交范围 `84108b2..` 本报告的提交，没有推送，也没有合进 main。

| 提交 | 内容 |
|---|---|
| `cbfcce2` | 用户的 Things 截图拷进 `docs/things-reference/deadlines-list-mac-user.png`（只自用） |
| `0a1eeaa` | 核心：`views::deadlines`，`Core::deadlines()`、`PageKey::Deadlines`（标签筛选）、FFI `deadlines()` / `list_page("deadlines")`、`errand show deadlines`、URL scheme、窗口恢复、C# 测试、契约样例 `deadlines.json` |
| `ec05f12` | Quick Find：跳转「有截止日期」也认 `ddl` |
| `4095812` | 核心：标签筛选后空了的组不要 |
| `187a29b` | Mac：真正的 `.deadlines` 页（红旗标题、标签筛选条、普通小标题的分组、右边倒数），Quick Find 打开它，重启后窗口还原它 |
| `bcdafa2` | `DeadlinesShotProbe`，`errand-deadlines-{light,dark}.png` |
| `5564ead` | C# 测试的编译错误修正 |
| 本报告 | `apps/macos/N17-REPORT.md`、README 的 Things 对照 |

## Things 怎么做（2026-12-23 用 curl 取）

- 文章 2803579「Special Lists」：「**Deadlines** shows all items with a deadline, in chronological order. To access these lists, just type their name into Quick Find. You can also create a widget for them, or access them through a custom Shortcut.」
- 文章 2803584：「Deadlines – everything with a deadline」，Mac / iPad 窗口模式下 **View → Go To** 也能去；「At this time, these lists can't be pinned to the sidebar」。
- 文章 9596775（快捷指令）：列在「Built-in lists that are hidden, but can be navigated to via Quick Find」里。
- 快捷键文章 2785159：「Deadlines list ⌘F + "Dead…"」。
- Mac 发布说明：
  - 「New list: search for "Deadlines" – all your upcoming (**or passed!**) deadlines, neatly sorted.」→ 已过期的也在。
  - 「Fixed a bug that caused **repeating items' templates** to show in the Deadlines list.」→ 模板不在；副本（有截止日）在。
  - 「Fixed a bug that prevented repeating items' instances from showing in the Deadlines widget.」→ 副本在。
  - 「Fixed a bug in the Deadlines list where the year of a to-do's deadline would be shown even in a section that already showed the year.」→ 远的分组是按年的。
- 用户截图：红旗 +「Deadlines」，标签条 All / Podcast / Video / ···；分组标题是普通粗体小标题「Today」「Tomorrow」「April」（不是计划页的大号日期）；行有任务（复选框、⭐、清单数、标签）和项目（进度饼、未完成数），所属领域或项目灰字在标题下；右边到期是红旗红字「today」，其余灰旗灰字「1 day left」「2 days left」。

### 没找到答案的，我的取舍

| 问题 | Things 资料 | Errand |
|---|---|---|
| 已过期组叫什么 | 截图里没有已过期项，文章也没写 | 「已过期 / Overdue」一组，排最前 |
| 已完成的项 | 没写 | 和别的列表一样：勾掉后到入日志之前还在（打勾），入了日志就不在 |
| 某天的项、某天项目里的任务 | 没写；文章只说「all items with a deadline」 | 都在（截止日和 When 无关） |
| 重复模板、预测行 | 模板不在（发布说明） | 模板和模板子树（重复项目里的任务）不在，预测行不在，已生成的副本在 |
| 垃圾箱 | 没写 | 不在 |
| 别的入口 | Quick Find、View → Go To、小组件、快捷指令；不能固定到侧边栏 | Quick Find、`errand://show?view=deadlines`、`errand show deadlines`；不在侧边栏。Errand 还没有 View → Go To 菜单，没加 |

## 做了什么

### 核心（`core/errand-core/src/views.rs` 的 `deadlines`，约 45 行）

- 成员规则复用全应用标签页的那一份（`membership` 不为空、不在垃圾箱、不在日志），再去掉模板和模板子树（模板留在所属容器的列表里，`membership` 不为空，所以要单独去掉——有测试证明）。
- 顺序：截止日，同一天按容器顺序（`sort_rows` 后稳定排序）。
- 分组：已过期 `SectionKind::Overdue`；今天起 7 天逐日 `Day`（和计划用同一个 `UPCOMING_DAYS`）；之后本月起 12 个月内按月 `Month`；再往后按年，新的 `SectionKind::Year(1 月 1 日)`。只有有行的组。
- 标签筛选：`ListQuery { key: PageKey::Deadlines, .. }` 走 `organize::list_page` 现成的筛选，筛完空了的组去掉。
- 只动了 `views.rs`（新函数，没改 `load_all`）、`domain.rs`（两个枚举值）、`organize.rs` 两处、`lib.rs`、`window_state.rs` 一处，方便和 N11 的 `load_all` 重写合并。
- FFI：`deadlines()`；`list_page("deadlines", tag, false)`；分组 kind `overdue`、`year`（`date` 是那年 1 月 1 日）。CLI 用法里加了 `deadlines`。契约回放（Rust、Swift、C# 三处）认 `"view": "deadlines"`。

### Mac

- `ViewID.deadlines`（键 `deadlines`），只读：不能新建、不能手动排序、不是侧边栏放置目标、⌥⌘V 不能放进来（和「所有项目」一样）。
- 标题：`ListIcon.deadlines`，Things 的截止旗标符号，`--deadline-icon` 红色；文字 `jump.deadlines`（「有截止日期 / Deadlines」）。
- 标签筛选条：数据来自核心的 `list_page`，界面不用改。
- 分组标题（`RowFormat.deadlinesTitle`）：已过期、今天、明天，一周内写星期全名（「周二 / Tuesday」），今年的月份写月名（「十二月」是 `12月` / 「December」），明年的「2027年4月 / April 2027」，12 个月后「2028年 / 2028」；样式都是普通粗体小标题。
- 行：所属项目或领域灰字在标题下（和别的聚合列表一样）；右边 `RowFormat.deadlineCountdown`：今天红字「今天」，过期红字「已过期 N 天」，其余灰字「还剩 N 天」，复用卡片和侧边栏已有的文案；未到期的旗是灰色（只在这页，别的列表的旗还是红的）。
- 刷新：这一页没有核心的视图键，和标签视图一样任何提交都重查（截止日可能刚设在不在这页上的任务上）。
- Quick Find 的跳转 `case .deadlines: show(.deadlines)`（以前是 `show(.upcoming)`）。导航弹窗、窗口布局保存和恢复都认它（核心 `can_show` 加了 `deadlines`）。

### 搜索

- 原来的匹配：跳转项按名字的中英文两份资源折叠后（大小写、全角、重音不论）做包含匹配。所以「deadline」「deadlines」「截止」「截止日期」「有截止日期」本来就能找到，只缺「ddl」。
- 加了 `QuickJump.aliases`（只有 deadlines 有 `["ddl"]`），和名字走同一个 `matches`；界面不用特殊处理。`DDL`、全角 `ｄｄｌ` 也行。
- 拼音：跳转列表现在不支持拼音（只匹配中英文名），所以没有加。
- 继续搜索的结果页：只列核心搜索的任务、项目、领域等命中，不列跳转，所以不需要改。

### 字符串

- 新增 `section.overdue`（已过期 / Overdue）、`date.year`（%d年 / %d）、`section.month_year`（%2$d年%1$@ / %@ %d），中英文都有。

### Windows

- C# 端只有绑定和测试，没有界面，也就没有「重复」列表。加了 `DeadlinesGroupsByDeadlineAndIncludesProjects` 绑定测试，契约回放认 `deadlines`。界面等 Windows 应用有了列表页以后照 Mac 做。

## 测试

先写测试、看它失败，再实现。

- 核心 `tests/deadlines.rs` 8 个：分组（已过期、逐日、第 8 天进月、12 个月内按月、之后按年）；同一天按容器顺序并跟手动排序走；没有截止日的不在；项目、收件箱、某天、以后开始、某天项目里的任务都在，所属标题对；完成当天在、入日志后不在，垃圾箱、被删项目的子项、模板不在；重复副本在；项目里的模板和重复项目的子项不在；标签筛选（含筛完不留空组）；URL scheme 和窗口恢复。契约样例 `fixtures/contract/deadlines.json`（Rust、Swift、C# 都回放）。FFI `deadlines_through_the_binding`。CLI `show deadlines`。
- 回改检验：去掉已过期分支、去掉按截止日排序、去掉模板过滤、去掉筛选后清空组，对应测试都失败；改回后通过。Mac 端：分组标题恢复成计划样式、旗总是红色、去掉刷新规则、跳转改回 `show(.upcoming)`，对应测试都失败。
- Swift：`DeadlinesListTests`（8 个：分组映射、只读、标签筛选、标题、英文标题和倒数、行的右侧和所属、别的列表不变、跟着提交刷新）、`DeadlinesWindowTests`（3 个：Quick Find 打开、标签条筛选、重启后还原）、`QuickFindModelTests` 新增 2 个（各种说法都能找到、别名不串到别的跳转）、`CrossWindowDragTests` 里不能拖进来的列表加了它、`ListIconsTests` 的符号表加了它。

| 检查 | 结果 |
|---|---|
| `cd core && cargo test --no-fail-fast` | 526 通过，0 失败 |
| `cargo clippy --all-targets -- -D warnings`、`cargo fmt --check` | 干净 |
| `scripts/swift-test.sh` 第一轮 | 359 个，0 失败，跳过 35 |
| `scripts/swift-test.sh` 第二轮 | 359 个，0 失败，跳过 33 |
| `scripts/csharp-binding-smoke.sh` | 46 通过 |
| `scripts/app-smoke.sh` | ok（临时库，`open -n -g`） |

跳过的：32 个截图探针（要设环境变量，含新的 `DeadlinesShotProbe`）；`JumpStartScreenshot`（要 `ERRAND_SCREENSHOT_DIR`）；要亮屏的显示测试 `NewTaskUserPathTests.testNewTasksEndedBySidebarClickOrReturnKeepTheirCellsFullHeight`、`PopoverAnchorTests.testOnScreenTheDatePanelTouchesTheSelectedRow` 第一轮跳过（屏幕没亮），第二轮跑了并通过。

## 截图

`docs/things-reference/errand-deadlines-light.png`、`errand-deadlines-dark.png`：已过期、今天（两项，带清单和 Video 标签，⭐，所属 SWM）、明天（项目「Things：搞定」里的任务）、周二（Podcast 标签）、2027年4月的项目「更新 PWI」（进度饼、未完成数 7、所属「研究」）。重拍：`ERRAND_DEADLINES_SHOTS=<目录> swift test --filter DeadlinesShotProbe`。探针不让窗口上屏（不 orderFront / orderBack），直接 `cacheDisplay`。

## 留给以后

- Things 的 View → Go To 菜单（Errand 还没有这个菜单）。
- 小组件、快捷指令入口。
- 已过期组的名字是我定的，Things 资料没写；用户如果有 Things 里带过期项的截图可以对一下。
- 和 N11 的合并：我的代码只调用 `load_all` 和 `membership`，没改它们；N11 换了 `load_all` 的签名的话，`views::deadlines` 第一行跟着改即可。
