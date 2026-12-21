# F1 报告：随时、某天按领域 / 项目分组，计划的标题像 Things

分支 `f1-group-headers`，从 main `059d9be`（已含 F2 标签栏）开出。没有推送，没有合并到 main。

对照：`docs/things-reference/list-anytime.jpg`、`list-anytime-tag-filter.jpg`、`list-someday.jpg`、`list-upcoming.jpg`。
新截图：`docs/things-reference/daybook-anytime-grouped-{light,dark}.png`、`daybook-upcoming-{light,dark}.png`。

## 1. 随时、某天按领域和项目分组

**核心**（`core/daybook-core/src/views.rs` 的 `grouped`）
- 在 `SectionKind` 末尾加了 `Container { kind: Area | Project, id, title }`，新类型 `ContainerKind`。
- 分组顺序：最前面是不属于任何领域或项目的项（普通组，没有标题，总是有这一组，可能为空）；然后是不在领域里的项目；再按侧边栏顺序列出每个领域，后面紧跟它的项目（领域按 `areas.sort_order`，项目按自己的 `sort_order`）。没有行的领域、项目不出现。
- 归组规则：项目里的任务归项目，领域里的任务和项目行归领域，其余归普通组。组内按 `sort_order`，所以随时里某个项目组的顺序就是项目视图里的顺序。
- 排序：新增 `OrderList::AnytimeGroup(Option<ListKey>)` / `SomedayGroup(..)`，FFI 字符串是 `anytime:none`、`anytime:area:<id>`、`someday:project:<id>`。邻居只在这一组里找，邻居在别的组就返回 `conflict`。
- **拖到别的组 = 移到那个领域或项目**：`Reorder` 发现被拖的项不在目标组里，会在同一个命令里先 `move_to` 那个领域、项目（普通组就是「无项目」），再排序。只占一个撤销步骤。某天里的项移过去后还是某天。
- 在随时、某天里「在选中行下面新建」：新任务进那一行所在的领域或项目（选中的是领域里的项目行时，进这个领域）。
- 今天、收件箱、计划、日志这些聚合列表不变，行里照旧带 `container_title`。

**FFI**（只追加字段）：`FfiSection` 末尾加了 `container_id`、`container_title`；`kind` 多了 `area`、`project` 两种取值。Swift（`CoreTaskStore.section`）、C# 回放器都已对应。

**契约样例**：新的 `core/fixtures/contract/grouped_lists.json` 覆盖分组形状、组内排序、邻居跨组冲突、拖进别的项目（`expect_change` 带 `project:$rome`）、撤销、某天分组。Rust、Swift、C# 三个回放器都加了 `area.create`、`when.someday`、`todo.reorder`，并比较 `container_id` / `container_title`。`trash_restore.json` 里有一步原来期望随时只有一个普通组，现在项目任务在项目组里，按新形状更新了。

**Mac**
- `TaskSection.Kind.container(.area|.project, id:, title:)`；`CoreTaskStore.move` 把随时、某天的普通组和领域 / 项目组映射成上面的分组排序目标。
- 分组标题（`SectionHeaderView` 重写）：图标（领域 `shippingbox` 绿色，项目 `circle.lefthalf.filled` 强调色）+ 14pt 粗体名字 + 下面一条细灰线（`Theme.line`），不再用强调色粗线。
- 组内的行不显示第二行的项目 / 领域名（分组标题就是它）；今天、收件箱、计划、日志照旧显示。
- **显示另外 N 项**：随时里任务超过 3 个的项目组只显示前 3 个，后面一行灰字「显示另外 N 项 / Show N more」，点它展开。展开记在列表控制器里（本次会话有效，切到别的列表再回来还展开着，新开窗口又折起来）。领域组和某天不折叠。读屏念「罗马度假：显示另外 1 项」。
- 拖动：组内拖动是排序；拖进别的组就移到那个领域或项目（`GroupedListTests` 里测了「拖进项目」和「拖进普通组 = 离开领域」）。

## 2. 计划的标题像 Things

- 某一天：大号日子数字（24pt 粗体）+ 灰色「明天」/ 星期（「19 明天」「20 周日」），右边接一条细灰线，和 Things 一样，不再用蓝色粗线。
- 某一月：「2027年1月」同样的样式，没有大数字。
- 间距收紧：空的日子只有一行标题（34pt），**保留下来作为拖放目标**；有任务的那一组后面，下一个标题上面留 16pt 空。
- 拖到空的日子会把开始日期设成那一天（`testDroppingOntoAnEmptyDaySetsThatDate`）。
- 读屏：「12月20日，周日，没有任务」「明天，12月19日，没有任务」「12月20日，周日，1 项」；领域 / 项目标题念「家庭，领域，2 项」「罗马度假，项目，4 项」。
- 右边重复的日期：行上没有和标题重复的日期（计划里行右侧只有截止日），没有需要删的东西。

## 3. 测试

先写测试，再改代码，关键测试都做过回退检查：

- 核心 `core/daybook-core/tests/grouped_lists.rs`（12 条）。去掉分组分派后 9 条失败；把跨组移动换成空操作后 3 条失败（拖进项目、拖进普通组、某天拖进领域）。
- Mac `Tests/DaybookListTests/GroupedListTests.swift`（12 条）：分组行、组内不显示第二行、显示另外 N 项（展开且在会话内保持，短组和某天不折）、组内拖动排序、跨组拖动、日 / 月标题样式和读屏、空日子的拖放、领域 / 项目标题的图标和细灰线。同时撤掉「不显示第二行」、折叠、跨组映射，再把线改回强调色，12 条里有 9 条失败。
- 改了三条旧测试，它们原来期望随时的行带项目名，这正是 F1 要改的：`RowFormatTests.testStarOnlyOutsideTodayAndProjectNameOnlyInAggregateViews`、`StoreListControllerTests.testAggregateRowShowsStarAndProjectName`（现在分两部分：随时只有星标，今天带项目名）、`ThingsRowTests.testAggregatedListsShowTheProjectAsAGreySecondLineAndTheRowGrows`（只测今天）。

全部运行结果：
- `cd core && cargo test --no-fail-fast`：357 条通过，0 失败；`cargo clippy --all-targets -- -D warnings` 和 `cargo fmt --check` 都通过。
- `scripts/build-xcframework.sh && cd apps/macos && swift test`：连跑两次，8 个测试包都是绿的（522 条，0 失败）。**两次都是锁屏状态**（`CGSSessionScreenIsLocked=true`，显示器睡眠），所以每次跳过 11 条：5 条需要亮屏的测试（`CardLayoutTests` 3 条、`NewTaskUserPathTests` 1 条、`PopoverAnchorTests.testOnScreenThePopoverTouchesTheSelectedRow`）和 6 个截图探针（含新的 `GroupShotProbe`）。这些需要屏幕的测试这次没有真跑，建议亮屏时再跑一次。
- `scripts/csharp-binding-smoke.sh`：30/30 通过（含 `grouped_lists.json`）。
- `scripts/app-smoke.sh`：ok。

截图：`DAYBOOK_GROUP_SHOTS=<目录> swift test --filter GroupShotProbe`（新文件 `Tests/DaybookAppTests/GroupShotProbe.swift`，平时跳过）。锁屏时 `screencapture` 截不到窗口，探针会改成离屏绘制窗口内容，所以这次的四张图没有窗口阴影和圆角。

## 4. 和 Things 还不一样的地方 / 留给后面

1. **领域组里还列着项目行**。Things 的随时里，有自己分组的项目不会在领域组里再列一行。我试过把它们藏起来，但这会改变「项目在不在随时里」的含义：成员推导、侧栏计数和几条视图规则测试都把项目行算在随时里（`views.rs` 的决策表测试、`quick_entry` 的计数）。这超出了 F1 的范围，所以退回了，留给后面决定。
2. 某天里的项目行还没有 Things 那种「饼图 + 剩余数量小框」，现在仍是普通行。
3. `TaskListView` 里原来有一个分支永远走不到：项目里的分组标题（`HeadingHeaderView`，带 ··· 和归档按钮）排在通用标题后面判断，所以项目视图里显示的一直是通用标题。这次保留了原来的判断顺序（通用标题先判断），没有改项目视图的行为。如果想让 ··· 菜单出现，需要另开任务，把 `.heading` 的判断移到前面并补测试。
4. 按要求没有改 `ListHeaderBar`（F2 的标签栏）。
5. 截图探针建窗口时有一条 AppKit「Conflicting constraints」警告，出现在 `MainWindowController.swift:118`，F1 之前的 `ThingsRowShotProbe` 也有，和这次的改动无关。
