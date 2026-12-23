# N8 报告：领域页里计划中的项放在「计划」分组下面，照 Things

分支 `w-n8`，从 main `1d50ff4` 开出，中途合入了 main `e06fc4c`（N6、N7）。提交范围 `1d50ff4..` 本报告的提交，没有推送，也没有合进 main。

| 提交 | 内容 |
|---|---|
| `84c2395` | 核心：领域页的 `Upcoming`、`Someday` 两个分组，FFI（`upcoming` / `someday`）、契约样例 `area_upcoming.json`、C# 测试 |
| `4a5be62` | Mac：两组的标题（彩色列表图标 + 粗体名字 + 下面一条线），开关放到最后，拖进拖出和 ⌘↑↓ 不接受，⌘N 不落进这两组 |
| `8b51fbb` | README 的 Things 对照，`AreaUpcomingShotProbe` 和 `errand-areaupcoming-{light,dark}.png` |
| `2c4f25f` | 两组的标题用领域、项目分组标题的高度（上面多留一段空，和截图一样） |
| `2ab9931` | 合入 main（N6、N7）。冲突只在 `ffi_organize.rs` 和 README，都是两边各自追加，两边都保留。加了一条 N7 规则的断言 |
| 本报告 | `apps/macos/N8-REPORT.md` |

## Things 怎么做（2026-12-23 用 curl 取）

- **用户的截图**（`/tmp/mspec/n8-things-area-upcoming.png`，只自用，没有提交，也没有拷进仓库）：领域「Review」。
  - 最上面是现在的项目（★ weekly，剩余数 0）。
  - 下面是一个分组标题：红色的小日历（计划列表的图标）、粗体「Upcoming」，下面一条整行宽的线，和别的分组标题一样。
  - 标题下面是开始日在以后的项目：灰色日期块「18 Mar」、weekly、剩余数 5、铃铛。
  - 「Hide later items」是最后一行，在这个分组下面。
- **文章 4001304**：「Inside of projects, inactive to-dos take a back seat beneath their active counterparts」。
- **文章 2785159**（快捷键）：⇧⌘E「Show/Hide later items — Inside of projects and areas」。
- **Mac 发布说明**：
  - 3.11.2「Adjusted the spacing between Someday to-dos and projects inside areas」：领域里某天的项是单独的一块；
  - 3.5.1「Fixed an issue where Someday to-dos/projects would not be affected by tag filtering inside projects/areas」：标签筛选也筛它们；
  - 3.26「revealing a repeating to-do in an area when its Later Items section was collapsed」、3.15.8「a list's Later section wasn't automatically expanded」：以后的项是领域里的一个分组，可以收起；
  - 3.15「Fixed a bug that prevented moving a scheduled to-do to a different heading via keyboard」：项目里计划中的任务留在各自的分组标题下面。
- 文章 6037627（领域）、2803577（分组标题）没有写这件事。support 首页上没有单独的「hide later items」文章，只有快捷键和发布说明里提到。

### 由此定下的做法

1. **某天的项**：放在计划组后面的单独一组「某天」（3.11.2 说领域里某天的任务和项目是单独的一块）。哪里都没有这一块标题的图，所以它用和计划组一样的标题，换成某天的卡其色盒子图标。
2. **项目页**：不改。Things 项目里计划中的任务留在各自的分组标题下面（3.15），没有计划组。项目页照旧：以后的项排在现在的项后面，开关在第一个以后的项前面（`daybook-listlooks-4-*`）。
3. **隐藏以后的项**：显示时开关是最后一行，在两组下面（截图）。隐藏时两组连标题一起没有，开关「显示以后的 N 项」还是最后一行，和以前一样，也和 Things 的「Show N later projects」在末尾一致。
4. **拖进计划组**：文章没写。Errand 不接受，没有插入线：计划组按日子排，放进去只能理解成「设日期」，这件事由 When 做。计划组、某天组的行也不能拖出来变成现在的项，⌘↑↓、⌥⌘↑↓ 也不越过这两组的标题。两组的标题不能选中，也不是放置目标。

## 改动

### 核心
- `SectionKind::Upcoming`、`SectionKind::Someday`，只在领域视图里出现（`views::area_sections`）：
  - 普通组（现在的项，含已关闭的）总在；
  - `Upcoming`：未关闭、开始日在以后的任务和项目。按开始日排，同一天按领域里的顺序，和计划视图一样；
  - `Someday`：未关闭的某天的项；
  - 没有行的组不给。
- `list_page`：标签筛选、隐藏以后的项之后空了的两组也去掉（和分组的今天的领域、项目组同一个 `retain`）。`hidden_later` 的数照旧。
- FFI 的 kind：`upcoming`、`someday`。契约样例的 `section_kind` 跟着加。
- CLI 只往应用发 `errand://show` 链接，不打印分组，所以不用改。C# 直接拿 FFI 的 kind 字符串，加了测试 `AreaPageGroupsUpcomingAndSomeday`。

### Mac
- `TaskSection.Kind.upcoming` / `.someday`，标题文字用列表名（「计划」「某天」/「Upcoming」「Someday」，用已有的 `view.upcoming` / `view.someday`，没有加新文案）。
- `SectionHeaderView.Style.list(ListIcon, String)`：和「今晚」标题同一个排法，图标是内容区颜色的计划 / 某天图标，粗体 14pt，线在文字下面，从左到右。高度用领域、项目分组标题的 46pt。
- `TaskListModel.placeLaterToggle`：页上有这两组时，开关放到最后（已归档的项之前）。项目页的规则不变。
- `TaskListModel.insertPending`：选中的行在这两组里，或者领域里只有以后的项时，⌘N 的新任务放在现在的项的最后（新任务没有日期，不然存下来后会从计划组跳上去）。
- `TaskListController.acceptsReorder`：拖放（`validateDrop` / `acceptDrop`，含别的窗口拖来的）和 ⌘↑↓、⌥⌘↑↓ 都先问它。
- 离开的逻辑（N7）一行没改。完成计划组里最后一项时，标题照 N7 的规则留在行上面，等待结束后一起走（合入后加了断言）。

## 测试

- **核心** `tests/area_upcoming.rs`（7 个）：
  - 现在 → 计划（按开始日）→ 某天的顺序，`view` 和 `list_page` 都是；
  - 同一天按领域顺序；
  - 空组不出现；
  - 隐藏以后的项去掉两组；
  - 标签筛选筛两组，筛选条里有它们的标签；
  - 完成后回到普通组；
  - 项目页不变。
- **其他层**：契约样例 `area_upcoming.json`（Rust、Swift、C# 三处重放），FFI 的 `area_upcoming_and_someday_through_the_binding`，C# 的 `AreaPageGroupsUpcomingAndSomeday`。
- **Mac** `AreaUpcomingTests`（11 个）：
  - 现在的行 → 计划标题 → 带日期块的行 → 某天 → 开关在最后；
  - 标题的样式、图标、粗体、线在文字下面且整行宽；
  - 隐藏、显示；
  - 标题不能选中，↓ 跳过标题；
  - 拖进拖出、⌘↓ 都不接受；
  - 标签筛选；
  - 完成最后一项：次日入日志时计划组没有了；立即入日志时等待中标题还在、之后和行一起走，不留空标题；
  - ⌘N 的两种情况；
  - 项目页不变。
- **先写测试**：
  - 核心 4 个先失败（另外 3 个本来就对：隐藏、完成后、项目页）；
  - Mac 的测试是和实现一起编译通过的，所以做了还原检查（下面）。⌘N 的两个是先失败再修的。
- **还原检查**：
  - 核心：去掉 `area_sections` 后 4 个测试和契约样例失败；去掉 `retain` 里的两组后，隐藏的测试失败；
  - Mac：同时去掉开关位置、拖放判断、标题样式三处后，9 个里 6 个失败。
  - 键盘跳过标题的测试本来就通过（标题本来就不能选中），它只防回退。
- **整轮**（合入 main 之后）：
  - `cargo test --no-fail-fast` 全过，clippy `-D warnings` 干净，`fmt --check` 干净；
  - `scripts/swift-test.sh` 跑两遍：都是 348 个测试、0 失败、32 个跳过；
  - `scripts/csharp-binding-smoke.sh` 44/44 通过（合入前是 43/43），`scripts/app-smoke.sh` ok，合入前后各跑了一次。
- **跳过的测试**：只有截图探针，要设环境变量才跑（`*ShotProbe` 和 `JumpStartScreenshot`），没有因为屏幕跳过的显示测试。

## 截图

`docs/things-reference/errand-areaupcoming-light.png`、`errand-areaupcoming-dark.png`，照截图布置：
- 领域 Review；
- 今天的项目 weekly（★）；
- 计划组里 3月18日 的 weekly（剩余 5、铃铛 09:00）；
- 某天组里一个任务；
- 最后是「隐藏以后的项」。

不上屏，`ERRAND_AREAUPCOMING_SHOTS=<目录> swift test --filter AreaUpcomingShotProbe`。

## 留给以后

- 截图里 Things 的日期块写「18 Mar」。Errand 照旧用已有的日期块格式（中文「3月18日」，一周内写星期）。
- 「隐藏以后的项」仍是全局偏好（⇧⌘E，所有项目和领域共用），和以前一样。Things 是不是每个领域单独记，文章没写。
