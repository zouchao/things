# N48：分数排序的算术合成一份

分支 `w-n48`，基线 main `6b1ff18`，提交 `959f04e..330c4ea`（六步：`959f04e` 抽模块 + organize 接线、
`3e3467f` ops 接线、`83ef3b7` `text()` 去重、`7de149e` 模块文档写准判定、`c195835` 排序截图探针 + 亮/暗图、
`330c4ea` 后续 N48f 让等价 harness 真的守住排序算术；本文另有提交）。
**产品代码只动 Rust 核心**：FFI 契约、Swift / C# 产品代码零改动，命令行为逐位不变
（Swift 侧只新增一个测试用截图探针，env 才跑，不进 `Errand.app`；N48f 只动 `cfg(test)` 的 harness）。
行数：`ops.rs` +7/−54、`organize.rs` +6/−41（两个调用点净 −82 行），`repeat.rs` +1/−5，
新模块 `ordering.rs` 109 行实现 + 227 行单元测试。

## 先查 Things 怎么做的

N48 不改任何界面，所以没有新的 UI 设计要对照。但排序是看得见的，所以先确认「顺序」这件事在 Things 里
的判据，照 `docs/things-reference/README.md`：

| 项 | Things 怎么做 | 出处 |
|---|---|---|
| 跨窗口拖放要能落在准确的位置 | 「On iPad, with multiple Things windows open, you can drag and drop to-dos between different lists and insert them exactly in the desired spot」 | 支持文章 2803582（README §Dragging between windows） |
| 一次拖多项 | 「select multiple to-dos … all of the other to-dos you've selected will be dragged and dropped as well」 | 同上 |
| 清单里拖动 | 长按右端 ☰ 上下拖，其它项让开，卡片高度不变 | `checklist-drag-ios-poster.jpg`、`gestures-editchecklist.mp4` |
| 侧边栏拖领域/项目 | 「When dragging an Area, every Project inside of it will move with it」；3.9「拖完立刻反映到整个 UI」 | `sidebar-reorder-ios-poster.jpg`、Mac 发布说明 |

「落在准确的位置」和「一次拖多项」正是这段算术要保证的：界面只传相邻两行的 ID，核心在这两行之间给
n 行取值，谁都不许越界、也不许因为浮点精度用尽而串位。Things 的文章不写实现，所以判据只能落到顺序本身。
本次一个像素都没动，亮/暗证据仍是仓库里那三对（下面「截图」一段逐字节复核过）。

## 原来的两份副本

```
core/errand-core/src/ops.rs:1153–1357       ops::place          拖拽 / 键盘挪动（任务列表）
core/errand-core/src/organize.rs:521–565    organize::slot_values  清单、分组标题、侧边栏
```

逐行对照（`diff` 过一遍，不是凭印象）：**邻居选择完全相同**（四个分支、`checked_sub`、`then_some`、
不相邻返回 `conflict(before)` 都一样，只差 `pos(rest, …)` 与 `pos(&rest, …)` 的写法）；
**插值也完全相同**（四个分支 `(l, (h-l)/(n+1))`、`(l, 1)`、`(h-n-1, 1)`、`(0, 1)`，
取值 `start + step * k`，`k` 从 1 到 n）。`MIN_GAP` 都是 `1e-6`。真正的差别只有三处：

| # | 差别 | ops::place | organize::slot_values | 怎么处理 |
|---|---|---|---|---|
| 1 | **重排的触发条件** | 邻居**还没排过**（排序值是 NULL）**或**间隔 ≤ MIN_GAP | 只看间隔 ≤ MIN_GAP | 统一到 ops 的规则 |
| 2 | 排序值的类型 | `Option<f64>`（`sort_order` / `today_order` 可空） | `f64`（NOT NULL 列） | 一个 trait，两个实现 |
| 3 | 落库 | `ctx.set(id, &[(column, …)])`，column 是 `today_order` 或 `sort_order`；进 `ctx.touched` | `set_row(ctx, table, id, …)`，只进撤销组 | 由调用方给 `write` 闭包，各自不变 |

第 1 处是唯一的语义差别，**统一到 ops 是对的**：任务列表里「今天」组可能有还没排过的行
（`today_order` 是 NULL），拿「没有值」当列表端点插值会把新行放错位置；ops 先重排整个列表再插值。
对 organize 来说这一项**恒为假**——清单、分组标题、领域的 `sort_order` 是 NOT NULL，永远有值——
所以 organize 的行为一个字都没变。第 3 处保留各自写法：`ctx.set` 会把行记进 `ctx.touched`（通知与
搜索投影要用），`set_row` 不会，这是两种表本来的差别，不能合并。

还有一处理论上的差别，顺手记下来：`h - l` 是 NaN 时 ops 判「不够宽」（`NaN > MIN_GAP` 为假）会重排，
organize 判 `NaN <= MIN_GAP` 为假则不重排。统一后取 ops 的写法（重排，保显示顺序，更安全）。
实际到不了：SQLite 把 NaN 存成 NULL，NOT NULL 列装不下 NaN，可空列的 NULL 走第 1 条规则。

另有一处观察不到差别的先后调整：organize 原来「先改内存再落库」，现在「先落库再改内存」（跟 ops 一致）。
落库出错时整条命令回滚、`rest` 直接丢掉，所以外界看不到区别。

**没有第三份**：`containers::reorder_area` / `reorder_project` 自己不算术，转给 `organize::reorder`；
全仓库 `MIN_GAP`、`(h - l) / (n + 1)`、`checked_sub(1)` 只在这两处出现过。

## 抽出来的模块

新文件 `core/errand-core/src/ordering.rs`（`lib.rs` 加一行 `mod ordering;`），109 行实现：

```rust
pub(crate) const MIN_GAP: f64 = 1e-6;

/// 一行在内存里的排序值：f64 是 NOT NULL 的列，Option<f64> 是可能还没排过的列。
pub(crate) trait OrderValue {
    fn order(&self) -> Option<f64>;
    fn set_order(&mut self, value: f64);
}
impl OrderValue for f64 { … }          // Some(*self) / *self = value
impl OrderValue for Option<f64> { … }  // *self      / *self = Some(value)

/// 在 rest（不含被移动的行）里 after 与 before 之间给 n 行取排序值。
pub(crate) fn slot_values<V: OrderValue>(
    rest: &mut [(String, V)],
    after: Option<&str>,
    before: Option<&str>,
    n: usize,
    mut write: impl FnMut(&str, f64) -> Result<(), CoreError>,
) -> Result<Vec<f64>, CoreError>;

fn neighbours<T>(rest: &[(String, T)], after, before) -> Result<(Option<usize>, Option<usize>), CoreError>;
fn at<V: OrderValue>(rest: &[(String, V)], i: Option<usize>) -> Option<f64>;
```

几个取舍：

- **落库用闭包，不传 `Ctx` 和表名**。两边的写入语义本来不同（见上表第 3 处），把 `write` 交给调用方，
  模块里就只剩算术，不认识 `items` / `checklist_items` / `areas`，也不认识 `today_order`。
- **trait 而不是把 `f64` 转成 `Option<f64>`**。转换要么改 `checklist_order`、`containers` 里三处 SQL 行映射
  的类型，要么每次拖拽多分配一个 Vec。两个各四行的实现换来「同一套算术直接吃两种列」，调用点类型不动。
- `neighbours` 对 value 类型泛型（只用 `.0`），所以 `f64` 和 `Option<f64>` 两种 rest 都能用。
- `conflict` 复用 `ops::conflict`，不在这里第三次造 `CoreError::Conflict`。
- `MIN_GAP` 只有这一份，`ops` 和 `organize` 的常量都删了。

## 每个接线过的调用点

| 调用点 | 之前 | 之后 |
|---|---|---|
| `ops::place`（`ops.rs:1301`） | 邻居选择 + `gap_ok` 闭包 + 重排循环 + 插值 + 逐行写，55 行 | 一次 `ordering::slot_values(&mut rest, after, before, ids.len(), \|id, v\| ctx.set(id, &[(column, Value::Real(v))]))`，取回的 n 个值按 `ids` 顺序写下去 |
| `organize::slot_values`（`organize.rs:519`） | 同样的 45 行算术 | 只剩 `ordering::slot_values(rest, …, \|id, v\| set_row(ctx, table, id, &[("sort_order", Value::Real(v))]))` |

`organize::slot_values` 保留成一个三行的适配器（两个调用方 `add_checklist`、`reorder` 不用改），
所以「写这张表的 sort_order」也只说一遍。经它间接用到这套算术的命令：

经 `organize::slot_values`：

- `AddChecklist`（`organize.rs:486`，粘贴多行、清单加项，n 可以大于 1）
- `ReorderChecklist`（`organize.rs:76` → `reorder`，清单拖拽 / 键盘挪动）
- `ReorderHeading`（`organize.rs:244` → `reorder`，项目里拖分组标题）
- `ReorderArea`（`containers.rs:90` → `reorder`）、`ReorderProject`（`containers.rs:135` → `reorder`）

经 `ops::place`：

- `Reorder`（`ops.rs:543`，任务列表拖拽，含跨窗口拖放）
- `Nudge`（`ops.rs:1368`，⌘↑ ⌘↓ ⌥⌘↑ ⌥⌘↓ 末尾调 `place`）
- `Create`（`ops.rs:880` / `888`，新建时「插在选中行下面」，或选中的是分组标题时放在该组最前面）
- `DuplicateProject`（`containers.rs:339`，副本紧挨原项目）

`ops::place` 前半段那些「从别的列表拖过来先改归属/日期」的分支一行没动，`order_column`（今天用
`today_order`，T08）也没动。

## text() 去重

`ops.rs:101` 的 `pub(crate) fn text(s: &str) -> Value` 本来就已经是共享的（`organize` 从那里 import），
`repeat.rs:1074` 却又私藏了一份字节相同的副本。删掉副本，`use crate::ops::Ctx` 改成
`use crate::ops::{text, Ctx}`。`repeat/reschedule.rs` 的 `use super::{… text …}` 不用改：
私有 `use` 对子模块可见，仍解析到同一个函数（编译验证过）。
`copy_as::text`（拼复制文本）和 `views::text`（读一行的一列）同名不同物，不在去重范围。

## 测试先行，红在哪

先在 `ordering.rs` 里写 15 条单元测试，实现故意先照 **organize 的规则**（只看间隔）写，跑：

```
test result: FAILED. 12 passed; 3 failed
  ordering::tests::a_neighbour_that_was_never_ordered_renumbers_the_list
  ordering::tests::a_null_neighbour_at_the_top_renumbers_too
  ordering::tests::appending_after_a_row_that_was_never_ordered_renumbers
  三条都是 left: []  right: [("a", 1.0), ("b", 2.0), …]  —— 该重排却一行没写
```

这就是上表第 1 处差别的实证：两份副本对 NULL 邻居的处理真的不一样。补上「邻居没排过也重排」后 15/15 绿。

15 条钉住的点：空列表从 1 开始；不传邻居 = 末尾（步长 1）；只有 before 时 n 行都排在它前面
（`h-n … h-1`）；邻居之间等分 `n+1` 段；只有 after 时步长 1；间隔**正好等于** MIN_GAP 要重排而且是
**整个列表**（连远处那行也重编号）、写的顺序就是显示顺序；比 MIN_GAP 宽**一个浮点单位**就照常插值
（`f64::from_bits(MIN_GAP.to_bits() + 1)`，边界两边都钉）；极小间隔重排；NULL 邻居在中间 / 在开头 /
在末尾三种都重排；一次挪 5 行严格递增且都落在邻居之间；`f64` 与 `Option<f64>` 两种列在 7 组邻居组合下
取值与写入完全一致；过期邻居（不在列表、不相邻、上下颠倒、同一个）返回 conflict 且一行不写；
落库失败立刻停下并把错误交回去。

## revert-check：把三处判定改坏

每次改坏后跑 `cargo test -p errand-core --no-fail-fast`，跑完立刻还原（`git status` 干净）。

| 改坏什么 | 抓住它的测试 | 等价 proptest |
|---|---|---|
| A 去掉「邻居没排过也重排」 | 5 条：3 条新单元测试 + `areas_projects::duplicating_several_to_dos_is_one_undo_and_a_today_copy_sits_below_in_today` + `tasks::today_order_is_independent_from_project_order` | **仍然绿** |
| B 插值分母 `n+1` → `n` | 25 条：6 条新单元测试 + 19 条既有集成测试（含 `every_contract_fixture_replays`、`many_inserts_in_one_gap_renumber_instead_of_losing_precision`、`checklist_insert_after_and_reorder_with_neighbours`、`areas_reorder_between_neighbours_and_keep_their_projects`…） | **仍然绿** |
| C `> MIN_GAP` → `>= MIN_GAP` | 只有 2 条新单元测试（`a_gap_exactly_at_the_minimum_renumbers_the_whole_list_first`、`a_failed_write_stops_the_renumbering`） | **仍然绿** |

**一个要说清的发现**：`views/equivalence.rs` 三次都没红。它是**读路径**的差分网（旧 `load_all` vs 新
按视图 SQL），随机操作里的 `Op::Reorder` 发的是 `Nudge{list: Anytime, direction: Top}`——挪到顶端走
`(None, Some(first))` 分支，根本不碰「两个邻居之间插值」和 MIN_GAP 判定。所以它证明的是「顺序在各视图里
读出来没变」，**不是**「算术没变」。算术由新单元测试 + 19 条既有集成测试钉住；C 那种一位边界的改动，
除了新测试没人抓得住。这也是本轮加这 15 条测试的理由。

## 验证

### Rust 核心

工具链按 `core/rust-toolchain.toml` 用 rustup 的 **1.97.1**（本机 PATH 里 Homebrew 的 1.95.0 排前面，
不认工具链文件；所有 cargo 命令都把 `$HOME/.rsvm/current/cargo/bin` 放到 PATH 最前，和仓库脚本一致）。

| 命令 | 基线 `6b1ff18` | 改动后 |
|---|---|---|
| `cd core && cargo test --no-fail-fast` | 735 通过 / 0 失败 / 63 个测试目标 | **750 通过 / 0 失败 / 0 ignored**（735 + 新 15） |
| `cargo clippy --all-targets -- -D warnings` | — | 干净 |
| `cargo fmt --all --check` | — | 干净 |
| `views::equivalence::every_view_reads_the_same_as_the_load_all_path`（96 个 proptest 用例） | 绿 | 绿 |

三项都在最终 HEAD（`c195835`）上重跑过一遍：`TEST_EXIT=0`（750 通过 / 0 失败 / 0 ignored / 63 个目标）、
`CLIPPY_EXIT=0`、`FMT_EXIT=0`。

### macOS 全量（`scripts/swift-test.sh`）

| 轮次 | 结果 | 屏幕 | 跳过 |
|---|---|---|---|
| 1 | **720 个用例，0 失败**（200.5s） | 亮屏 | 66 = 64 个截图探针（要 env 才跑）+ `JumpStartScreenshot` + `DisplayGuardTests.testTheSkipCarriesTheReason`（这条要熄屏才跑） |
| 2 | **720 个用例，0 失败**（189.8s） | 中途熄屏 | 79 = 上面 64 + `JumpStartScreenshot` + **14 个量显示的用例被 N47 的 DisplayGuard 跳过** |
| 3 | **720 个用例，0 失败**（194.0s） | 仍有熄屏时段 | 79；被跳过的仍是上面那批量显示/真鼠标的用例（`ChecklistInteractionTests` 的 8 条真鼠标用例这轮也跳过） |
| 4 | **721 个用例，0 失败**（201.5s） | 有熄屏时段 | 80 = 第 3 轮的 79 + 新增的 `OrderingShotProbe`（要 env 才跑） |

第 2 轮被跳过的 14 个（跳过信息都是 `needs an awake, unlocked display: window animations do not run otherwise`）：
`CardLayoutTests` 5 个（`testACardWithTagsIsAsTallAsItsRowAndShowsThePills`、`testAnExpandedCardIsExactlyAsTallAsItsRow`、
`testExpandCollapseAndExpandAgainKeepCellsTheSizeOfTheirRows`、`testTheCardsTitleNotesAndChecklistAreInsideTheVisibleRow`、
`testWhileEditingTagsInTheCardTheCellStaysAsTallAsItsRow`）、`ThingsLayoutTests` 3 个（`testTheOpenCard`、
`testTheOpenCardMakesRoomAroundIt`、`testTheChecklistInTheCard`）、`PopoverAnchorTests` 3 个、
`GetInfoTests.testTheKeysReachTheDialog`、`NewTaskUserPathTests.testNewTasksEndedBySidebarClickOrReturnKeepTheirCellsFullHeight`、
`TagEditorTests.testApplyingATagInTheEditorShowsItInTheOpenCardRightAway`。
这 14 个在第 1 轮（亮屏）全部真跑且通过；反过来 `DisplayGuardTests.testTheSkipCarriesTheReason` 只在第 2 轮跑。
`caffeinate -u -t 1` 每 10s 一次没能撑住整轮，第 3 轮改成每 2s 一次。

四轮都包含 `AppLookTests`（`testCardsAndPopovers`、`testQuickEntry`、`testTheList`）：按 N24，
布局用例在**构建出来的 Errand.app 的外观**里再跑一遍，不只看 `swift test` 宿主的样子。四轮全通过。第 4 轮是加了新探针之后的最终 HEAD（`c195835`）：720 → 721 个用例。

### 截图：证明界面上的顺序没挪（这一步差点做成空对比）

先按惯例跑了仓库里三对「排序」截图的探针（`ChecklistDragShotProbe`、`SidebarReorderShotProbe`、
`CrossWindowShotProbe`），六张图**都和仓库里的不一样**。查清原因，两件事：

1. **committed 的图是 12-23 的旧图**（`1abbacf` / `7b325fa` / `71be64c`），之后 N40–N47 改过界面，
   探针本身 12-28 还动过（N47d）。拿今天的图去比六天前的图，差异说明不了 N48。
2. **更要紧**：这三个探针都是**拖到一半**的画面，插入线和拖动影子由探针自己画，
   **一个排序命令都不下**（`CrossWindowShotProbe` 只下了 `move(toHeading:)`）。
   也就是说：把排序算术改坏，这三对图照样一模一样——它们对这次改动**没有证明力**。

所以加了一个真的下排序命令之后再截图的探针 `OrderingShotProbe`（env `ERRAND_ORDERING_SHOTS` 才跑）：

- 项目「搬家」里 `move([通知物业], in: .project, to: .plain, after: 订车, before: 退押金)`
  → `ops::place` 的邻居插值；
- 展开的卡片里 `moveChecklist(零钱, after: 衣服, before: 充电器)` → `organize` 的清单排序；
- 两条路径（现在共用 `ordering`）在同一张图里，探针还断言两个结果顺序，改坏就红。

出图：`docs/things-reference/errand-ordering-light.png`、`docs/things-reference/errand-ordering-dark.png`
（图里：订车 → **通知物业** → 退押金；清单 衣服 → **零钱** → 充电器 → 雨伞 → 护照）。

**三组对比**（每组亮/暗，`cmp` 逐字节；每次都用 `scripts/build-xcframework.sh` 真换核心，
静态库 md5 每次都不同，确认换掉了）：

| 对比 | 结果 | 说明 |
|---|---|---|
| HEAD 第一次 vs HEAD 第二次 | **新图 2 张逐字节相同**（第二次只跑新探针） | 探针本身稳定，不是随机图 |
| HEAD vs **基线 `6b1ff18` 的核心** | **8 张全部逐字节相同**（新图 2 张 + 三对旧探针 6 张） | N48 没挪动界面上的任何一个像素 |
| HEAD vs **变异 B（插值分母 `n+1`→`n`）** | **新图两张都不同**，探针断言 4 个失败 | 对比有证明力：图里「通知物业」落到「退押金」**后面**、「零钱」落到「充电器」**后面** |

基线那一轮的做法：`git checkout 6b1ff18 -- core/errand-core/src` → 重建 xcframework → 出图 →
`git checkout HEAD -- core/errand-core/src` 还原（脚本带 EXIT trap，中途挂掉也会还原）；
`git status` 确认干净。变异那一轮同样跑完立刻还原。

顺带一个结论写进了 `docs/things-reference/README.md`：那三对旧图是拖拽**外观**的证据，
不是排序**结果**的证据；排序结果看新这一对。

### 在构建出来的 Errand.app 的外观里再跑一遍（N24）

`swift test` 的宿主和 `Errand.app` 标的 SDK 不同，画出来不一样。照 `AppLookHost` 的配方在 shell 里做了一遍：
`vtool -show-build` 取刚构建的 `Errand.app` 的 `minos=13.0 sdk=13.0`，把 `xctest` 复制一份
`vtool -set-build-version` 标成同样的版本、`codesign -f -s -` 重签，再用它跑
`ErrandAppTests.OrderingShotProbe`（带 `ERRAND_TEST_APP_LOOK=1` 和指回 Xcode 的 `DYLD_*`）：

```
Test Case '-[ErrandAppTests.OrderingShotProbe testCaptureAListAndAChecklistAfterRealReorders]' passed (3.413 seconds)
Executed 1 test, with 0 failures
```

探针里那两条顺序断言在应用外观下同样成立，出的图顺序一样（订车 → 通知物业 → 退押金；
衣服 → 零钱 → 充电器 → 雨伞 → 护照）。和 `swift test` 宿主的图逐字节不同（标题栏、侧边栏的画法不同，
正是 N24 说的那点差别），**行顺序完全一致**。仓库里提交的那一对仍用探针的常规宿主出图，
和其余探针图、以及上面基线对比的条件保持一致。

### C# 链路（`scripts/csharp-binding-smoke.sh`）

`uniffi-bindgen-cs v0.11.1+v0.31.0` 装到项目内 `.tools` → `cargo build -p errand-ffi` → 生成绑定 →
`BindingSmoke`（「C# 调用 Rust 核心成功：买猫粮 -> completed，收到 2 次变更通知」）→ `dotnet test`：

```
Total tests: 58   Passed: 58   Total time: 4.55 Seconds
```

其中 **30 个契约 fixture 重放**逐个通过，排序相关的都在里面：`sidebar_reorder`、`cross_window_drop`、
`organize`、`headings`、`grouped_lists`、`day_pages`、`notes`、`areas_projects`、`special_list`、`undo_redo`……
同一批 fixture 在 Rust（`every_contract_fixture_replays`）和 Swift（`ContractFixtureTests`）也重放，
三种语言过同一套顺序契约。（日志里那条 `Callback interface failure: … "listener bug"` 是故意的负例用例，
58 个全过。）

### 开发包冒烟（`scripts/app-smoke.sh`）

release 核心 + release 应用 + 小组件扩展，拷到临时目录、用临时数据目录跑，全程不碰
`~/Library/Application Support/Errand`，也不把窗口拉到前台：

```
codesign verify: ok
smoke: write / verify        errand: smoke ok（restored snapshot predates the to-do / restore replaced later changes / a pre-restore snapshot was kept）
后台启动                      still running after launch；widget copy published: 212992 bytes
第二个实例                    second instance exited; first still running
两个库并行                    two libraries running
重启恢复窗口                  errand: restored 1 window(s)
app smoke: ok
```

冒烟本身不下排序命令，它证明的是「换了核心的构建包照样跑」；排序在应用外观下的证据是上一段。
试用库都在临时目录、跑完随脚本清掉，没留提醒（N25 的 100 个待通知槽位没占用）。

## 结论（N48 本体）

- 分数排序的算术现在**只有一份**：`core/errand-core/src/ordering.rs`。`MIN_GAP`、邻居 `(lo, hi)` 选择、
  重排判定、插值都在里面；`ops::place` 与 `organize::slot_values` 只提供落库闭包。
  `text(&str) -> Value` 也只剩 `ops` 那一份。命令行为、FFI 契约、Swift / C# 产品代码零改动。
- 唯一的语义统一是「邻居还没排过（NULL）也重排」，取 ops 的规则；对 NOT NULL 的列恒为假，
  所以清单、分组标题、侧边栏的行为一个字没变。三条新单元测试专门钉这一条。
- **等价 proptest 原来不是排序算术的网**（三次变异它都没红）：它的 `Op::Reorder` 发的是
  `Nudge{Anytime, Top}`，走不到两邻居插值。**这一条已经在后续 N48f 里做掉了**（见文末「后续」一段）：
  操作生成器补全了八种放法，并加了绝对断言，四种算术变异现在都能被 proptest 抓红。
- 仓库里三对旧的「排序」截图是**拖拽外观**的证据，不是排序结果的证据（探针不下排序命令）。
  新增的 `errand-ordering-{light,dark}.png` 才钉排序结果，README 已写清两者的分工。
- 没有 push、没有 merge（只有协调者合并）。分支 `w-n48` 停在 `330c4ea` 加本报告的提交。
## 后续（N48f）：让等价 harness 真的守住排序算术

上一段留的那件事做掉了：`views/equivalence.rs` 的 `Reorder` 操作原来只发 `Nudge::Top`，
永远走不到「两个邻居之间插值」和重排兜底。现在走到了，而且**光加操作形状还不够**——下面先说清为什么。

### 差分对比结构上拦不住算术

`compare()` 做的是**同一个库、两条读路径**的快照对比（旧 `load_all` vs 新按视图 SQL）。
排序算术改坏之后，**存进去的排序值一样是错的**，两条路径读出来照样相等。所以无论随机操作怎么发，
差分本身都看不见算术错误。这一点是实测的，不是推理：

| 同一个变异（插值分母 `n+1` → `n`）、同一套扩展后的操作 | 结果 |
|---|---|
| 关掉新加的绝对断言，只留差分对比 | **11 个用例全绿** |
| 打开绝对断言 | **红**（proptest 和定点用例都红） |

所以这次加的是**绝对断言**：被移动的行必须真的落在指定的两个邻居之间。这也是 harness 本来的写法
（`day_clock()` 里就是拿重算的期望做 `assert_eq!`，不只做差分）。

### 改了什么（只动 `views/equivalence.rs`，生产代码零改动）

`Op::Reorder(u8)` → `Op::Reorder(u8, u8, u8)`（项、列表、放法），生成权重 1 → 4。
列表从 `snapshot` 对照的那批里选（今天、今晚、收件箱、随时、某天、随时/某天的分组、领域、项目、分组标题）。
八种放法（`how % 8`）：

| how | 放法 | 覆盖 `ordering` 的哪条路 |
|---|---|---|
| 0–3 | `Nudge` Top / Bottom / Up / Down | 两端；Up/Down 经 `nudge` 也走插值 |
| 4 | 相邻两行之间（`after`/`before` 都传） | 插值分支 |
| 5 | 列表两端（只传一个邻居） | `(Some(l), None)` / `(None, Some(h))` |
| 6 | 同一个间隔反复对半切 30–49 步 | 挤到 `MIN_GAP` 以下 → 重排兜底 |
| 7 | 今天/今晚里两个还没排过（NULL）的行之间 | ops 与 organize 原来分歧的那条规则 |

两条绝对断言，都在**两条读路径**上各核对一遍：

- `assert_placed`：被移动的行按给定顺序连成一块、紧贴在 `after` 之后 / `before` 之前、
  两个都不传就在末尾、其余行的相对顺序不变。（`Nudge` 挪一格没有指定邻居，只核对块与其余行。）
- `assert_gap`：挤过之后两侧留下的间隔都比 `1e-6` 宽。**这里的 1e-6 是写死的**，故意不 import
  生产常量 `ordering::MIN_GAP`——否则把生产常量改成 0，断言跟着变松，就白测了。

两个「难碰到」的状态怎么稳定造出来：

- **挤间隔**：两行交替往同一个间隔里塞，每步把间隔对半切；从 1.0 起第 20 步左右就低于 MIN_GAP。
  正确的实现这时重排整个列表、间隔重新变宽，于是能一直切下去；不重排的会用尽 f64 精度、出现同值。
- **NULL 邻居**：刚进今天的行 `today_order` 本来就是 NULL，且 NULL 排在今天组末尾，所以取末尾两行；
  不够两行就把两行的 `today_order` 置空（就是这个状态）。
- 随机库早期列表常常只有一两行，这两步会直接返回、什么都测不到（第一轮实测就是这样漏掉 MIN_GAP 的）。
  所以现在它们**自己把行数补够**（在随时/今天/今晚里新建几行），不再靠运气。

另加一个定点用例 `ordering_placements_tight_gaps_and_null_neighbours_hold_on_both_paths`：
四条分支各钉一遍（两邻居之间、两端、挤 60 步、两个 NULL 邻居之间），每步核对落点，最后再 `compare`。
proptest 覆盖广但每轮的随机形状不同，定点用例保证这四种形状**每轮都测到**。

### 变异矩阵（这就是上一轮缺的 revert-check）

每项改坏 `ordering.rs` → 跑 `cargo test -p errand-core --lib views::equivalence` → 立刻还原
（脚本带 EXIT trap；`proptest-regressions/views/equivalence.txt` 也一并还原，不把变异找到的种子留在仓库里）。

| 改坏什么 | proptest | 定点用例 |
|---|---|---|
| 插值分母 `n+1` → `n` | **红** | **红** |
| 同上，但**只留差分对比**（临时开关关掉两条绝对断言） | 绿 | 绿 |
| 去掉重排兜底（`if !gap_ok` 永假） | **红** | **红** |
| `MIN_GAP` = 0（永不因间隔重排） | **红** | **红** |
| 去掉「邻居没排过也重排」（organize 的老规则） | **红** | **红** |
| `MIN_GAP` = 1e-3（调大，更早重排） | 绿 | 绿 |

最后一行绿是**对的**，不是漏测：重排是保序的，`MIN_GAP` 调大只是更早重排，落点和间隔都仍然正确，
它不是正确性 bug。反过来调小才是 bug，而它只能被间隔契约抓住——落点断言看不见（值再密也还是在两邻居之间）。
「只留差分」那一行的开关是临时加的，测完就删了，不在提交里。

NULL 规则和 `MIN_GAP`=0 这两项各重复跑三轮，**3/3 轮 proptest 和定点用例都红**
（第一版靠随机库碰巧有足够行数，proptest 会漏；补足行数后稳定）。

### 核心验证

| 命令 | 结果 |
|---|---|
| `cd core && cargo test --no-fail-fast` | **751 通过 / 0 失败 / 0 ignored / 63 个目标**（上一轮 750 + 新定点用例 1） |
| 其中 15 条 `ordering::tests` | 全绿（一条没动） |
| `views::equivalence` 在正确代码上重复 5 轮 | 每轮 11 个用例全绿，17–19s，无抖动 |
| `cargo clippy --all-targets -- -D warnings` | 干净 |
| `cargo fmt --all --check` | 干净 |

`ordering.rs` 与 `d03e2a0` 逐字节相同：这一轮**只动 `cfg(test)` 的 harness**，生产代码零改动。

### 平台侧验证（N48f 之后重跑）

| 命令 | 结果 |
|---|---|
| `scripts/swift-test.sh` 第 5 轮 | **721 个用例，0 失败**（201.5s），80 跳过 |
| `scripts/swift-test.sh` 第 6 轮 | **721 个用例，0 失败**（197.9s），80 跳过 |
| `OrderingShotProbe` | 通过；出的亮/暗两张图与仓库里 `errand-ordering-{light,dark}.png` **逐字节相同** |
| `scripts/csharp-binding-smoke.sh` | **58 / 58 通过**（含 30 个契约 fixture 重放） |
| `scripts/app-smoke.sh` | `app smoke: ok`（签名、写/校验、快照恢复、后台启动、小组件副本、第二实例、两库并行、重启恢复窗口） |

两轮跳过的量显示/真鼠标用例与第 3 轮**完全是同一批**（`CardLayoutTests` 5 条、`ThingsLayoutTests` 3 条、
`PopoverAnchorTests` 3 条、`GetInfoTests` / `NewTaskUserPathTests` / `TagEditorTests` 各 1 条，
加上 `ChecklistInteractionTests` 8 条、`CardTagFieldTests` 1 条、`QuickEntryLayoutTests` 1 条真鼠标用例，
以及要 env 才跑的 `JumpStartScreenshot`）：跳过信息都是 `needs an awake, unlocked display`。
`caffeinate -u` 每 2s 一次仍撑不住整轮（见上一轮的记录），所以这两轮也是「有熄屏时段」的轮次；
第 1 轮（亮屏）这批用例全部真跑且通过。四轮都包含 `AppLookTests`，在构建出的 `Errand.app` 外观里再跑一遍布局。

排序探针的图逐字节不变，正是这一轮该有的结果：`ordering.rs` 一个字节没动，改的只有 `cfg(test)` 的 harness。

### 这一轮的边界

- 加的是**测试**：`views/equivalence.rs` 一个文件，+448/−8。生产代码、FFI、Swift/C# 产品代码零改动。
- proptest 的操作序列变长了（挤间隔一步最多 49 个命令，偶尔还补几行），`views::equivalence` 整模块
  从约 19s 变成 17–19s，没有变慢（`Reorder` 权重提高但每次命令都很轻）。
- `MIN_GAP` **调大**不会被抓红，这是对的：重排保序，调大只是更早重排。要守的是「调小」和「不重排」。
- 差分对比仍然只保证「两条读路径一致」；排序算术现在由绝对断言 + 15 条单元测试 + 19 条既有集成测试共同守着。
