# N56 / Stage 1：forecast 行合成移进 Rust core（增量 FFI）

基线 main `03d0bbb`（N55 已落地）。FFI 契约彻底类型化重构的第一阶段：增量、独立、低风险。
设计与主计划本轮一并提进仓库（`docs/superpowers/specs/2026-12-29-ffi-typed-contract-design.md`、
`docs/superpowers/plans/2026-12-29-ffi-typed-contract.md`，内容照搬 coordinator 的原文）。

**一句话**：预测行（`模板ID@期次`）的合成从 Swift 桥搬进核心，Swift 不再自己算 lead-day/deadline/reminder；
FFI 只加方法不改既有；产品行为零变化（逐字段核对 ＋ revert-check）。

---

## 改了什么

### Task 1 — core（`core/errand-core/src/repeat.rs`、`lib.rs`）

- 抽出 `forecast_of(template: &ItemRow, row: &RuleRow, key: Day) -> ItemRow`：一期的预测行合成。
  `forecast_rows`（计划视图、某一天的页）现在调它，新的单行读法也调它。
- `repeat::forecast_row(conn, id, today) -> Result<Option<ItemRow>, CoreError>`：用既有
  `forecast_key` 解析 `模板ID@期次`，取模板与它的规则，交给 `forecast_of`。
  不是预测 ID、模板不存在或已彻底删除、模板没有规则 → `Ok(None)`。
- `Core::item_or_forecast(id) -> Result<ItemRow, CoreError>`：`Some` 就是合成行；`None` 委托原 `item()`
  （于是非法/不存在照既有约定报 `not_found`）。**`item()` 一行没动。**
- `repeat::next_appear(conn, id, today)` ＋ `Core::next_appear(id) -> Result<Option<String>, CoreError>`：
  模板下一期的出现日，走既有 `occurrence_dates(conn, rule_id, None)`（**只读一条规则**），
  暂停、等待中（完成后模式）、停止、没有下一期 → `None`。这是消掉 Swift 性能 smell 的那 half。

**为什么是 `Result` 而不是计划里写的 `Option<ItemRow>`**：brief 允许「或等价、照 core 风格」。
core 的单行读法（`item`、`item_info`、`repeat_rule`）一律 `Result<_, CoreError>` ＋ `NotFound`；
沿用同一种约定，Swift 侧照旧抛 `StoreError`，错误码与搬走之前相同（`not_found`），
不必在桥里新加一层「None → 错误」的映射。`Option` 留在内部 helper `forecast_row` 上。
（错误 message 里的 ID 从模板 ID 变成用户问的那个预测 ID——码是契约，message 是给人看的说明。）

**为什么不加「必须是未落实的未来期次」这类校验**：搬走之前 Swift 对任何
「模板存在 ＋ 有规则」的 `x@日期` 都合成行（不看规则状态、模式、期次是否已落实）。
新读法照同样的宽松度，才能做到产品行为零变化；期次的合法性校验本来就在写路径
（`reschedule::resolve` / `ensure_pending_key`）上，读路径不该抢先改判定。

### Task 2 — FFI（`core/errand-ffi/src/lib.rs`）

只加两个方法，既有方法的语义与形状一律不动；`ItemRow → FfiItemRow` 用既有 `From`，转换留在 ffi crate
（errand-core 仍免 UniFFI，分层没有反转）。

### Task 3 — Swift（`apps/macos/Sources/ErrandCoreStore/CoreTaskStore.swift`）

`row(of:)` 的函数体从 15 行（含三处业务数学、一次全表查询）塌成 6 行：调 `core.itemOrForecast(id:)` ＋ 既有转换；
模板分支的 `nextAppear` 改成 `core.nextAppear(id:)`（一条规则），不再 `query(.repeating)` 整张表。
预测行的 lead-day/deadline/reminder 计算、`repeatBadge` 手工拼装全部删除。

---

## 数学单一来源的证据

| 值 | 唯一出处 | 谁在用 |
| --- | --- | --- |
| 出现日 = 期次 − 提前天数 | `RuleRow::appear`（repeat.rs:744） | `forecast_of`、`occurrence_dates`、`occurrences`、`repeating_list` |
| 截止日 = 有提前天数时的期次 | `RuleRow::deadline`（repeat.rs:748） | 同上 |
| 提醒时间 | `RuleRow.reminder_time` | `forecast_of` 直接取规则的值 |
| 预测行的整行拼装 | `forecast_of`（新抽出） | `forecast_rows`（列表）＋ `forecast_row`（单行） |

- 核心测试 `item_or_forecast_matches_the_plan_row_field_for_field`：
  `item_or_forecast(fid) == 计划视图里同一期的行`（`ItemRow` 整体相等，不是挑几个字段），
  再与另一条走同一套 `RuleRow` 数学的公开读法 `occurrences_between` 的出现日/截止日/提醒逐值一致。
- FFI 测试 `item_or_forecast_and_next_appear_read_one_row`：`FfiItemRow` 整体相等。
- C# 测试 `ItemOrForecastSynthesisesThePlanRow`：`Assert.Equivalent(plan, got)` 逐成员相等。
- Swift 测试 `testRowOfAForecastRowIsTheCoreRowFieldForField`：`TaskRow` 整体相等（`Hashable`）。

（`RepeatPicker` 的实时预览 `repeat::preview` 仍按 `RepeatSpec` 自己算提前天数——那是既有代码、
输入是还没入库的 spec 而不是 `RuleRow`，不在本阶段范围，也没有第二个预测行合成点。）

---

## revert-check（还原 Swift 数学，对照核心结果）

`testRowOfAForecastRowKeepsTheMathsSwiftUsedToDo` 把**搬走之前 Swift 的那三行公式原样写在测试里**，
对 `leadDays = 5 / 0 / nil` 三种规则逐个对照新读法的结果：

```swift
let setting = try store.repeatRule(t).setting
XCTAssertEqual(row.when, .on(key.adding(days: -(setting.leadDays ?? 0)), evening: false))
XCTAssertEqual(row.deadline, setting.leadDays == nil ? nil : key)
XCTAssertEqual(row.reminderTime, setting.reminderTime)
```

外加模板内容字段（title/notes/tagIDs/container/checklist）与 `store.task(template)` 一致。
这条测试在改动前后都绿：改动前它对照的是 Swift 自己算的值，改动后对照的是核心算的值，
两边相同即证明「数学搬家、结果不变」。

---

## 性能 smell 消除

`CoreTaskStore.row(of:)` 旧第 292 行：为读一个模板的 `nextAppear`，`query(.repeating)` 把整张
「重复」列表查出来（模板全表 ＋ 每个模板的规则 ＋ 提前生成的副本 ＋ 分组），再 `first(where:)` 挑一行。
现在改成 `core.nextAppear(id:)` → `occurrence_dates(conn, rule_id, None)`：一条规则、一次
`next_unconsumed`。测试 `testRowOfATemplateShowsItsNextOccurrence` 钉住结果与「重复」列表行首的
日期块一致，并在「落实下一期」「跳过一期」后都往后走一期（不是规则游标 `next_date`）。

---

## `forecastKey` / `neighbour` / `setStatus`：核实使用点后的处置

brief 要求「先核实所有使用点，只删确实冗余的」。逐个核实结果：

| 位置 | 处置 | 理由 |
| --- | --- | --- |
| `row(of:)` 的 forecast 分支（旧 288–304） | **删**（改调 `item_or_forecast`） | 数学与核心重复，是唯一真正冗余的一处 |
| `row(of:)` 的 `query(.repeating)`（292） | **删**（改调 `next_appear`） | 为一行重查整表 |
| `setStatus` 的 forecast 特例（旧 143–148） | **改判定方式**：`Self.repeatBadge(core.itemOrForecast(id:))` 的 `.forecast(templateID:occurrence:)`，不再解析 ID | 命令本身仍必须是 `CompleteOccurrence`（核心 `Complete` 不认预测 ID，`ops::targets` 还把预测 ID 排除在作用项之外），但「是不是预测行、是哪一期」交给核心的行说。单项完成时多一次单行读（`item_or_forecast`），模板那条规则不读 |
| `neighbour`（124–126） | **保留** | 非抛错、纯 ID 决策：预测行不能当邻居。改成读行要给每次新建/拖动加一次查库，且得处理抛错 |
| `CoreTaskStore.forecastKey`（旧 682–685，现 677–680） | **保留**（仍是 public） | ErrandApp 有 13 处只用 ID 的判定在用（见下），删掉会把这些判定变成逐行查库 |
| `MainWindowController` 280/303/497/1249、`AppCommandHandler` 221/258/262/281/299/317/414/508/519 | **不动** | 菜单可用性、复制/粘贴过滤、弹层锚点、改期后选中行映射：都只有 ID 在手。`MainWindowController` 292 的注释写明了这条约定——「看列表已有的行，不逐个查库：行菜单每一项都要问一遍，全选时可能有上千行」 |

`forecastKey` 的其余使用者还包括 4 个测试文件（PrintTests、CopyAsTests、GetInfoTests、ItemLinkTests），
它们靠它从列表里挑预测行，属于测试对 ID 约定的正常依赖。

### `row(of:)` 现在由核心给的字段（消费点已逐个核实）

合成行的 `id` 是预测 ID（旧 Swift 给的是模板 ID）、`version = 0`、`status = open`、
`closedDay/isLogged/trashed/isInToday/overdue` 归零——这些正是计划视图里那一行的值。
`row(of:)` 在 Sources 里只有三个消费点，逐个核实都不读这些字段：

- `MainWindowController.makeWhenPicker`（740）：读 `when`、`isNote`、`reminderTime`。
- `MainWindowController.apply(_:toWhenOf:)`（779）：读 `reminderTime`。
- `AppCommandHandler.repeating`（465）：读 `repeatBadge?.templateID ?? id`、`repeatBadge?.occurrence`
  ——预测行的 badge 非空，走 `templateID`，`id` 不参与。

`TaskRow.version` 在整个 Sources 里没有任何读取点（只在构造时赋值）。

---

## FFI 增量面（新方法签名）

```rust
// core/errand-core/src/lib.rs（impl Core）
pub fn item_or_forecast(&self, id: &str) -> Result<ItemRow, CoreError>;
pub fn next_appear(&self, id: &str) -> Result<Option<String>, CoreError>;

// core/errand-ffi/src/lib.rs（impl ErrandCore，uniffi::export）
pub fn item_or_forecast(&self, id: String) -> Result<FfiItemRow, FfiError>;
pub fn next_appear(&self, id: String) -> Result<Option<String>, FfiError>;
```

生成的绑定：Swift `ErrandCore.itemOrForecast(id:)` / `nextAppear(id:)`；
C# `ErrandCore.ItemOrForecast(string)` / `NextAppear(string)`。既有方法一个没改。

---

## 测试（TDD：先红后绿）

| 层 | 新测试 | 先看它红 |
| --- | --- | --- |
| core | `repeat.rs` 6 个（合成行逐字段、无提前天数、非预测 ID 委托、非法 ID、next_appear 两个） | `todo!()` 桩：6 个全部 `not yet implemented` 失败 |
| FFI | `ffi_repeat.rs` 1 个 | 同上，1 failed |
| C# | `DomainTests.ItemOrForecastSynthesisesThePlanRow` | 同一趟 `csharp-binding-smoke.sh`：**58 passed / 1 failed**，红的只有新用例（`PanicException: not yet implemented`） |
| Swift | `CoreTaskStoreRepeatTests` 5 个 | `--filter CoreTaskStoreRepeatTests`：**12 executed / 2 failures**，红的正是两条逐字段相等 |

（Swift 侧的 revert-check 与模板 nextAppear 两条是**特征测试**：改动前就该绿、改动后必须还绿，
它们的作用是钉住「行为不变」，不是钉住新功能。改动前那趟它们确实绿。）

### Swift 红的那两行说明了什么

改动前 `row(of: 预测ID)` 与计划视图里同一期的行相比，**只有两个字段不同**（其余全部相同，
包括 when/deadline/reminderTime/repeatBadge/title/notes/container/checklist/tagIDs）：

| 字段 | 旧 Swift 给的 | 核心给的（＝计划视图那一行） |
| --- | --- | --- |
| `id` | 模板 ID | 预测 ID `模板ID@期次` |
| `version` | 模板的版本号（2） | 0（预测行不是库里的行） |

塌缩后 `12 executed / 0 failures`。这两个字段的消费点已逐个核实（见上一节），产品行为不受影响。

## 验证

### Rust（`cd core`）

| 命令 | 结果 |
| --- | --- |
| `cargo test --no-fail-fast` | exit 0：**63 个 target 全 ok，760 passed / 0 failed / 4 ignored**（4 个 ignored 是既有的 bench 类，本轮没动）。新增 7 个用例：core 6 ＋ ffi 1 |
| `cargo clippy --all-targets -- -D warnings` | exit 0，0 条 warning/error |
| `cargo fmt --check` | exit 0，无 diff |

### C#（`scripts/csharp-binding-smoke.sh`，含 ContractFixtureTests）

| 趟 | 结果 |
| --- | --- |
| 实现前（桩） | **58 passed / 1 failed**——红的只有新用例 `ItemOrForecastSynthesisesThePlanRow`（`PanicException: not yet implemented`） |
| 实现后 | **59 passed / 0 failed**；其中 ContractFixtureTests 30、DomainTests 16、CallbackTests 6、DisposalTests 4、ErrorTests 3 |

绑定由 `uniffi-bindgen-cs v0.11.1+v0.31.0` 重新生成（`apps/windows/Generated/`，不提交）。
既有 C# 用例一条没改、一条没红。

### Swift（`scripts/swift-test.sh`）

caffeinate 热身配方照办：开跑前 12 秒热身（`-u -t 3` 脉冲），整轮压一个 `caffeinate -u -t 1800`
长断言（覆盖全程、不留空档），另有 `-u -t 3` 脉冲循环；`caffeinate -d` 无效这条照办，没有用它。
每遍开跑前后各采一次屏幕状态（`CGSessionScreenIsLocked` / `CGDisplayIsAsleep` / `backingScaleFactor`）。

| 遍次 | 命令 | 墙钟 | 结果 |
| --- | --- | --- | --- |
| 先红 | `--filter CoreTaskStoreRepeatTests`（塌缩前） | — | 12 executed / **2 failures**（两条逐字段相等，只差 id 与 version） |
| 转绿 | `--filter CoreTaskStoreRepeatTests`（塌缩后） | — | 12 executed / **0 failures** |
| 1 | `scripts/swift-test.sh`（并行 8 worker ＋ 串行补跑） | **154s** | exit 0，1909 并行 ＋ 15 串行 = **1924** 用例，**0 failures**（当天 2026-12-29） |
| 2 | `SWIFT_TEST_SERIAL=1 scripts/swift-test.sh`（逐用例日志） | **243s** | 1924 用例、91 skipped、**3 failures**——全部在 `TeamsWiringTests`，跨午夜的既有 fixture 日期问题，已证明与本轮无关（见附录） |

第 2 遍逐 target（串行日志）：

| target | 用例 | skipped | failures |
| --- | --- | --- | --- |
| ErrandAppTests | 828 | 81 | 3（TeamsWiringTests，见附录） |
| ErrandListTests | 496 | 9 | 0 |
| ErrandPlatformTests | 253 | 1 | 0 |
| ErrandCoreStoreTests | **91**（N55 是 86，＋5 新增） | 0 | 0 |
| ErrandSidebarTests | 75 | 0 | 0 |
| ErrandIntentsTests | 58 | 0 | 0 |
| ErrandCommandsTests | 46 | 0 | 0 |
| ErrandWidgetsTests | 38 | 0 | 0 |
| ErrandQuickFindTests | 21 | 0 | 0 |
| ErrandStoreTests | 13 | 0 | 0 |
| ErrandCoreTests | 5 | 0 | 0 |
| 合计 | **1924** | **91** | **3** |

### 跳过用例（91 个）

- **67 个截图探针**（`*ShotProbe` / `*Screenshot`）：默认跳过，与 N54/N55 醒屏基线一字不差，不是本轮引入。
- **24 个量显示器的用例**：锁屏 → `requireAwakeDisplay` 自跳过。分布：
  ChecklistInteractionTests 8、CardLayoutTests 5、PopoverAnchorTests 3、ThingsLayoutTests 3、
  GetInfoTests 1、NewTaskUserPathTests 1、TagEditorTests 1、CardTagFieldTests 1、QuickEntryLayoutTests 1。
- N55 醒屏时跳过的 `DisplayGuardTests.testTheSkipCarriesTheReason` 这次**真跑并通过**（锁屏正好是它要的场景），
  所以 67 ＋ 24 = 91。

### 应用冒烟（`scripts/app-smoke.sh`）

exit 0，`app smoke: ok`。release 核心＋release 应用＋小组件扩展重新构建、ad-hoc 签名校验通过；
临时目录 ＋ `ERRAND_DATA_DIR` / `ERRAND_WIDGET_DIR` 跑写入、重开核对、快照恢复、后台启动
（`open -g -n`，不抢前台）、同库第二个实例交接退出、换库并排、重启恢复窗口布局，全部通过。
其中 `--smoke=write` 会走 `store.setStatus([单项], .completed)`——正好覆盖本轮改过的完成路径。
冒烟只调核心的提醒规划，不碰通知中心（`SmokeRun.reminders` 的注释），不占 N25 的 100 个待通知槽位。
没碰 ~/Applications 的正式包、真实库与 app.errand.dev 偏好，没开系统设置。

### 屏幕状态：本轮全程锁屏（如实报告）

两遍开跑前后各采一次：**四次都是 `locked=true`**（第 1 遍开跑前 `asleep=1`，其余三次 `asleep=0`——
caffeinate 把显示器唤醒了，但锁屏解不开：那要用户的密码，本轮不碰系统设置）。
`scale` 锁屏下报 1.0（`NSScreen.main` 的兜底值），不是真的换了非 Retina 显示器。
于是量显示器的用例按 N54 的契约**自己跳过**（`requireAwakeDisplay`），不是假红、也不是把断言放宽。

**因此「行高/动画至少一遍真跑」这一条本轮没能满足**：需要醒屏＋解锁的那批用例全程 skipped。
按 brief「合并检查 coordinator 走串行」，请在醒屏解锁的机器上过一遍合并检查再合。
本轮改动不碰任何布局/绘制代码（只有 CoreTaskStore 的读法与核心合成），量显示器的用例与它无关。

---

## 附：本轮发现的一个既有测试脆弱点（不是 N56 引起的）

第 2 遍（串行）跨过午夜：开跑时是 2026-12-29，跑到 `ErrandAppTests` 时系统日期已变成 **2026-12-30**。
`TeamsWiringTests` 三条用例随之红：

```
TeamsWiringTests.swift:173 testAppleEventsStillShowWhileTeamsIsOff   [] ≠ ["苹果的会"]
TeamsWiringTests.swift:247 testSettingsGetsTheSameService            [] ≠ ["Teams 周会", "苹果的会"]
TeamsWiringTests.swift:161 testTeamsMeetingsMergeIntoTheCalendarBlock [] ≠ ["Teams 周会", "苹果的会"]（另 3 条连带断言）
```

**根因**（按 systematic-debugging 走查证，不是猜）：

- 该文件的 fixture 把日子写死：`TeamsWiringTests.swift:22  private let d = LocalDay(year: 2026, month: 12, day: 29)`，
  事件都造在 `at(d, 9/10/11/12)`。
- 但它 `launched()` 起的是**真实应用**（临时目录、真启动路径），今天由核心时钟给：
  失败用例自己的日志写着 `errand: opened /tmp/n53-078FC02C/errand.sqlite today=2026-12-30`。
- 今天页的事件按显示的那天取（`TaskListView.swift:407  presentation.events[day] = calendar.events(on: day)`），
  12-29 的事件在 12-30 的今天页里当然一条都不剩，于是 `[]`。
- 同文件里不依赖「今天有事件」的用例（`testCrossDayTellsTeams` 等）全绿；
  第 1 遍（12-29 当天）这三条也全绿。
- 同目录的 `CalendarSettingsTests`、`LifecycleTests` 用的是 `LocalDay.today()`——那才是这种「起真应用」的
  fixture 该有的写法。`JiraWiringTests` 同样写死 12-29，但它的断言不看今天页的事件，所以没被咬到。

**对照实验（证明与 N56 无关）**：把 `CoreTaskStore.swift` 还原成基线 `03d0bbb` 的那一份
（`git checkout 03d0bbb -- …`，桥里 0 处 `itemOrForecast`），只跑 `--filter TeamsWiringTests`：
**同样这 3 个用例红、同样 6 条断言、同样行号（173 / 247 / 161–164）**。随后把桥恢复成本轮的版本。

**正向验证（证明就是日期）**：桥保持本轮版本，只把 fixture 的日子临时改成 `LocalDay.today()`
（**诊断用，跑完已 `git checkout HEAD --` 撤回，没有提交**），再跑同一个 filter：
**12 executed / 0 failures**。日期跟着时钟走，三条立刻全绿。

| 实验 | Swift 桥 | fixture 日子 | 结果 |
| --- | --- | --- | --- |
| 第 2 遍全套（跨午夜） | N56 | 写死 2026-12-29 | 3 个用例红（6 条断言） |
| 对照 | **基线 03d0bbb** | 写死 2026-12-29 | **同样 3 个用例红、同样 6 条断言、同样行号** |
| 正向 | N56 | `LocalDay.today()`（诊断） | **12 / 0，全绿** |

**coordinator 已批准并落地**（第二个任务，单独一个 `N56:` 提交）：`TeamsWiringTests.swift:22`
`private let d = LocalDay(year: 2026, month: 12, day: 29)` → `private let d = LocalDay.today()`。
**只改这一行**（`git diff --stat`：1 insertion / 1 deletion）：所有断言、期望值、造事件的
`at(d, 9/10/11/12)` 结构、用例意图一律没动——修法是让 fixture 的日子跟着应用时钟走，不是削弱测试。
归类与 N54 同：既有测试的环境依赖修复，测试 only，产品零变化。

落地当天（2026-12-30）的验证：

| 步骤 | 结果 |
| --- | --- |
| 改之前 `--filter TeamsWiringTests`（HEAD `5124e15`） | 12 executed / **3 个用例红、6 条断言**（与附录里的对照实验一致） |
| 改之后 `--filter TeamsWiringTests` | **12 executed / 0 failures** |
| 改之后全套 `SWIFT_TEST_SERIAL=1 scripts/swift-test.sh` | exit 0，**245s，1924 用例 / 91 skipped / 0 failures**；其中 TeamsWiringTests 12 个全过、JiraWiringTests 10 个全过 |
| 改之后 `scripts/app-smoke.sh` | exit 0，`app smoke: ok` |

全套那一遍的跳过仍是 **91 = 67 个截图探针（默认跳过）＋ 24 个锁屏自跳过**，与修法前一模一样；
逐 target 与上面第 2 遍的表一致，只有 ErrandAppTests 的 failures 从 3 变成 **0**。
屏幕仍是锁屏（开跑前 `locked=true asleep=1`、跑完 `locked=true asleep=0`），
所以「行高/动画真跑一遍」依旧留给醒屏的合并检查。
core / ffi / C# 这次一行没动（本次提交只有那一个测试文件＋本报告），按 brief 没重跑 cargo / csharp。

**JiraWiringTests 没有动**（brief 要求）：顺手核实它确实与日期无关——`private let d`（第 30 行）
在整个文件里**没有任何使用点**（没有 `at(d, …)`，也不看今天页的事件），且 12-30 那趟全套里
它的 10 个用例全绿、0 红。没有失败测试就不改绿测试。

---

## 硬约束核对

| 约束 | 怎么满足的 |
| --- | --- |
| 增量 FFI：只加方法 | 新增 2 个方法，既有方法的签名、语义、返回形状一处没动；C# 既有 58 个用例全绿 |
| 产品行为零变化 | 三层逐字段相等 ＋ revert-check；`row(of:)` 唯一变化的两个字段（id/version）逐个核实无消费点 |
| 不削弱断言、不删测试、不改跳过 | 只加测试（core 6、ffi 1、C# 1、Swift 5）；既有一条没改。附录里的一行修法**没有**动 |
| 模块无环 / 免 FFI 分层 | `Package.swift` 没动；只改 ErrandCoreStore（本来就依赖 FFI 的适配器）＋测试。ErrandStore/ErrandCommands/UI 模块一行没动 |
| core 免 UniFFI | 新方法都在 `errand-core` 里用普通 Rust 类型；`FfiItemRow` 转换仍只在 ffi crate |
| 死代码 | 核实 `forecastKey`（neighbour ＋ ErrandApp 13 处 ＋ 4 个测试文件）、`repeatRule`（CoreTaskStore+Reminders、TaskListView 两处、MainWindowController、CoreTaskStore 内部）都还在用，没有因本轮变死的代码 |
| 本地化 | 没有新增界面文字，zh-Hans / en 都不需要改 |
| 试用只经 app-smoke | 临时目录 ＋ `ERRAND_DATA_DIR`，`open -g -n` 不抢前台；没碰 ~/Applications 的正式包、真实库与偏好；没开系统设置 |

## 结论

forecast 行的合成现在只有一处（core 的 `forecast_of`，数学走 `RuleRow::appear/deadline`），
Swift 桥只做「调读法 ＋ 类型转换」。FFI 面纯增量，两端绑定与测试同步验证。
Stage 2（命令入参类型化）可以从这个 main 起步。

**留给 coordinator 的一件事**：合并检查请在**醒屏解锁**的机器上跑（本轮全程锁屏，
24 个量显示器的用例自跳过）。

附录里那个既有测试脆弱点（`TeamsWiringTests` 写死 12-29 撞跨午夜）**已按 coordinator 批准落地**，
不再阻塞合并；证据与落地当天的验证见附录。

---

## 提交（前缀 N56:，分步，未 push / 未 merge）

基线 main `03d0bbb`。

| commit | 内容 |
| --- | --- |
| `095d102` | core：`forecast_of` 抽出 ＋ `item_or_forecast` ＋ `next_appear`，6 个新测试 |
| `bfc0425` | 设计与主计划提进 `docs/superpowers/`（照搬，`diff -q` 无差异） |
| `a7d1f2c` | FFI 增量两个方法 ＋ C# 核对测试 |
| `bc12bad` | Swift `row(of:)` 塌缩、`setStatus` 改看 badge，5 个新测试 |
| `5124e15` | 本报告 `apps/macos/N56-REPORT.md` |
| （本次修法） | `TeamsWiringTests.swift:22` 改 `LocalDay.today()`（一行）＋ 本附录更新为「已批准并落地」 |
