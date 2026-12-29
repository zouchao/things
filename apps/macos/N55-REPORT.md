# N55：Swift-only 契约整理（两处快速清理）

基线 main `39812ed`（N54 已合并）。提交范围 **`39812ed..HEAD`**，两个代码提交 ＋ 一个报告提交，
前缀 `N55:`，未 push、未 merge。

**结论：Task 1 做完（纯重构）；Task 2 调查后按 coordinator 定的方案 B 做——模块图一条边不加，
改用九字段硬一致性测试。Rust 核心、`core/errand-ffi/src/lib.rs`、C#、脚本、产品行为零改动。**

| 提交 | 内容 |
| --- | --- |
| `1ccb39d` | Task 1：`ProjectSummary.progress` 计算属性，三处 open/done 拼装改用它 ＋ 3 条新测试 |
| `56d104f` | Task 2：目录一致性测试扩成九字段逐条全比＋顺序＋条数（取值与比较分离） |

改动面（`git diff 39812ed..HEAD --stat`）：

```
 apps/macos/Sources/ErrandList/MoveMenu.swift                    |  2 +-
 apps/macos/Sources/ErrandList/TaskListView.swift                |  2 +-
 apps/macos/Sources/ErrandSidebar/SidebarModel.swift             |  2 +-
 apps/macos/Sources/ErrandStore/Model.swift                      |  3 ++
 apps/macos/Tests/ErrandAppTests/AppCommandTests.swift           | 56 ++++++++++++--
 apps/macos/Tests/ErrandStoreTests/ProjectSummaryProgressTests.swift | 35 ++++++++
```

`git diff 39812ed..HEAD -- core/ apps/windows/ scripts/ docs/` 为空。

---

## Task 1 — `ProjectSummary.progress` 计算属性

### 改了什么

`ErrandStore/Model.swift` 的 `ProjectSummary` 加一个计算属性：

```swift
/// 侧边栏、项目行、移动弹窗都从这里取进度，别再各自拼 open/done（口径见 ProjectProgress）。
public var progress: ProjectProgress { ProjectProgress(open: openCount, done: doneCount) }
```

三处调用点改用它：

| 文件:行 | 改前 | 改后 |
| --- | --- | --- |
| `ErrandSidebar/SidebarModel.swift:273` | `ProjectProgress(open: p.openCount, done: p.doneCount).fraction` | `p.progress.fraction` |
| `ErrandList/TaskListView.swift:708` | `out[p.id] = ProjectProgress(open: p.openCount, done: p.doneCount)` | `out[p.id] = p.progress` |
| `ErrandList/MoveMenu.swift:128` | `row.progress = ProjectProgress(open: p.openCount, done: p.doneCount).fraction` | `row.progress = p.progress.fraction` |

### 配对核实

三处改前都是 `open: p.openCount, done: p.doneCount`（**没有写反**），计算属性与之逐字相同；
三处的 `p` 都是 `ProjectSummary`（`SidebarModel.project(_:)` 的形参、`store.sidebar().projects` 的元素、
`MoveMenuModel.allProjects` 的元素）。

### 没动的东西（刻意留在范围外）

- `ProjectProgress.fraction` 公式（`Model.swift:213–226`，「不含已取消」）——一个字没改。
- `ProgressPie.fraction(open:done:)` 包装（`ProgressPie.swift:19`）——它收的是两个裸 Int，不是 summary。
- `TaskListView.progress(store:result:)`（699–712）合并 sidebar 项目与页内行的逻辑——列表特有，只把里面
  那一行的构造换成 `p.progress`，合并顺序、覆盖规则、`hasProjectGroups` 判断全不动。
- `TaskListView.swift:695` 的兜底 `ProjectProgress(open: 0, done: 0)`——不是从 summary 构造。
- `CoreTaskStore.swift:666` 的 `ProjectProgress(open: Int(r.projectOpen), done: Int(r.projectCompleted))`——
  数据来自 FFI 行 DTO，不是 `ProjectSummary`。

全树扫过 `ProjectProgress(open:`，除上面这些之外没有别的构造点。**纯重构、零行为变化。**

### 新增测试

`Tests/ErrandStoreTests/ProjectSummaryProgressTests.swift`（3 条，`ErrandStoreTests` 10 → 13）：

1. `testProgressPairsOpenWithOpenCountAndDoneWithDoneCount`：`openCount: 1, doneCount: 2` →
   `ProjectProgress(open: 1, done: 2)`，`fraction == 2/3`。方向写反会红。
2. `testFractionAtTheEdges`：(0,0)→0（不是 NaN）、(3,0)→0、(0,3)→1。
3. `testProgressFollowsMutatedCounts`：改字段后进度跟着变（是计算属性不是快照）。

---

## Task 2 — CommandCatalog 与 FFI `command_catalog()`

### 依赖调查（先查再决定）

事实，逐条核实：

- `ErrandCommands` 在 `Package.swift` 里是**唯一零 target 依赖**的模块（只有 `Catalog/`、`Localization/` 两份资源）。
- `ErrandCore` 只依赖二进制 `errand_ffiFFI`，不反向依赖任何 Errand 模块；`Sources/ErrandCore/` 里只有
  一个指向生成绑定的符号链接。
- 所以 **`ErrandCommands -> ErrandCore` 严格意义上不成环**。「破坏无环」这条否决理由不成立，
  这一点与任务书的预设不同，如实报告。

真正的代价在**分层**，不在环：加了这条边之后，下面这些此前不传递依赖、也不链接 Rust 核心的 target
会第一次链接它。

| target | 现在到 ErrandCore 的路径 | 加边后 |
| --- | --- | --- |
| `ErrandCommands` | 无 | 直接依赖 |
| `ErrandList` | 无（ErrandStore + ErrandCommands） | 传递 |
| `ErrandSidebar` | 无 | 传递 |
| `ErrandPlatform` | 无 | 传递 |
| `ErrandQuickFind` | 无 | 传递 |
| `ListSpike`（可执行） | 无 | 传递 |
| `ErrandCommandsTests` | 无 | 传递 |
| `ErrandQuickFindTests` | 无 | 传递 |
| `ErrandStore` / `ErrandStoreTests` | 无 | **仍然无**（不依赖 ErrandCommands，mock 契约不受影响） |
| `ErrandWidgets` / `ErrandIntents` / `ErrandApp` / 其余测试 | 已经过 ErrandCoreStore | 不变 |

第三条路（注入）也核实过：`ErrandCoreStore -> ErrandCommands` 同样不成环，可以在适配层建 catalog。
但 `CommandCatalog.shared` 还被 `QuickFindModel.init` 的默认参数和大量测试直接引用，JSON 路径删不掉，
结果是运行时**两个来源**，比现状更差。

### 决定：方案 B（coordinator 拍板）

把上述三条路和代价发给 coordinator，回复选 B，理由：A 虽不成环，但会破坏这些 UI 模块
「免 FFI、用 mock 测试、不依赖 dylib」的**有意架构属性**，是架构退化而不是消重复的改进；
B 保留分层、用硬测试保证内容一致，是 proportionate 的做法。注入路两来源，否掉。

所以：**模块图一条边没加，`Catalog/` 符号链接与 JSON 路径保留，`CommandCatalog.shared` 仍从 JSON 构建。**
`CommandCatalog.swift` 一个字没改。

### 改了什么

`Tests/ErrandAppTests/AppCommandTests.swift` 的 `testCatalogFromTheFFIMatchesTheBundledCatalog`：

- 改前只比 3 项：`currentMilestone`、`id` 序列、`enabled` 序列。
- 改后：**条数 ＋ 顺序（id 序列、enabled 序列）＋ currentMilestone ＋ 九个字段逐条全比**。
  九字段 = `id`、`resourceKey`、`group`、`scope`、`batch`、`requiresSelection`、`requirement`、
  `milestone`、`enabled`（`FfiCommandSpec` / `CommandSpec` 的全部字段，核实过没有第十个）。
- 原有 3 条断言**一条没删**，只增不减。
- 失败信息报到具体条目与字段，例如：
  `第 0 条 todo.create 的 group 不一致：FFI=create JSON=createX`。

**取值与比较分开**（coordinator 的前瞻要求）：新增 fileprivate 的 `CatalogParity`，
`entry(fromFFI: FfiCommandSpec)` 与 `entry(fromJSON: CommandSpec)` 各负责一侧取值，
统一落成 `Entry`；比较只认 `Entry.fields` 这个 `(name, value)` 数组。
将来 FFI 类型化把 `group` / `scope` / `milestone` 变成枚举，**只改 `entry(fromFFI:)` 里那几行映射回字符串**，
`fields` 和测试里的比较逻辑一个字不用动。

### 内容一致性核对证据（变异测试）

不只跑绿，还证明它**抓得住漂移**。做法：临时改 JSON 一侧（FFI 侧来自 `commands.rs`，不受影响，
正好制造真实漂移），每次只改一处，跑该用例，再还原。脚本 `/tmp/n55-mutation/check.py`。

| # | 注入的漂移 | 结果 | 首个报错位置 |
| --- | --- | --- | --- |
| 1 | `group`: create → createX | **RED** | 逐字段比较（:152） |
| 2 | `resource_key` 改一个字符 | **RED** | 逐字段比较（:152） |
| 3 | `scope`: window → list | **RED** | 逐字段比较（:152） |
| 4 | `batch`: false → true | **RED** | 逐字段比较（:152） |
| 5 | `requires_selection`: false → true | **RED** | 逐字段比较（:152） |
| 6 | `requirement`: T03 → T99 | **RED** | 逐字段比较（:152） |
| 7 | `milestone`: m1 → m9 | **RED** | 逐字段比较（:152） |
| 8 | `enabled`: true → false | **RED** | enabled 序列（:146） |
| 9 | `id`: todo.create → todo.createX | **RED** | id 序列（:145） |
| 10 | 顺序：对调第 0/1 条 | **RED** | id 序列（:145） |
| 11 | 条数：删掉最后一条 | **RED** | 条数（:144） |
| 12 | `current_milestone`: m2 → m9 | **RED** | currentMilestone（:143） |

**12 处全红，还原后绿（`restored: GREEN`），fixture 与原文逐字节相同（`fixture identical to original: True`）。**
`git status` 确认 `core/fixtures/commands/catalog.json` 未被留下任何改动。

也就是说：绑定产出的 catalog 与打包的 `catalog.json` 在**全部九个字段、顺序、条数、currentMilestone**
上逐条相同，共 133 条命令；任何一处将来漂移都会让这条测试红。

---

## 验证

### Swift（`scripts/swift-test.sh`，N54 默认并行）

醒屏 Retina 全程：每遍开跑前后各采一次，**六次全是 `locked=false asleep=0 scale=2.0`**。
caffeinate 热身配方照办：开跑前 `caffeinate -u -t 12` ＋ 12s 热身，全程每秒 `caffeinate -u -t 3` 脉冲。

| 遍次 | 命令 | 墙钟 | 结果 |
| --- | --- | --- | --- |
| 1 | `scripts/swift-test.sh`（并行 8 worker ＋ 串行补跑） | **187s** | exit 0，1904 并行 ＋ 15 串行 = 1919 用例，**0 failures** |
| 2 | `scripts/swift-test.sh` | **134s** | exit 0，同上，**0 failures** |
| 3 | `SWIFT_TEST_SERIAL=1 scripts/swift-test.sh`（拿逐用例日志） | **251s** | exit 0，1919 用例、68 skipped、**0 failures** |

第 1 遍含 XCFramework 重建与冷启动，第 2 遍 134s 与 N54 的 131s 一致。

逐 target（第 3 遍串行日志）：

| target | 用例 | skipped | failures |
| --- | --- | --- | --- |
| ErrandAppTests | 828 | 68 | 0 |
| ErrandListTests | 496 | 0 | 0 |
| ErrandPlatformTests | 253 | 0 | 0 |
| ErrandCoreStoreTests | 86 | 0 | 0 |
| ErrandSidebarTests | 75 | 0 | 0 |
| ErrandIntentsTests | 58 | 0 | 0 |
| ErrandCommandsTests | 46 | 0 | 0 |
| ErrandWidgetsTests | 38 | 0 | 0 |
| ErrandQuickFindTests | 21 | 0 | 0 |
| ErrandStoreTests | **13**（N54 是 10，+3 新增） | 0 | 0 |
| ErrandCoreTests | 5 | 0 | 0 |
| 合计 | **1919** | **68** | **0** |

### 跳过用例（68 个，与 N54 醒屏基线完全一致）

全部在 `ErrandAppTests`，全是**截图探针**（`*ShotProbe` / `*Screenshot`，67 个）＋
`DisplayGuardTests.testTheSkipCarriesTheReason`（1 个，它本身就是测「跳过要带理由」这条机制）。
截图探针默认跳过，不是本轮引入的。名单见第 3 遍日志 `.build/swift-test.log`。

**没有任何等行高/动画的用例被跳过。** 全树 23 处 `requireAwakeDisplay` 调用分属 **20 个测试方法**，
第 3 遍里 **18 个真跑并 passed**；剩下 2 个是设计上就跳过的
`CardSettleShotProbe.testCaptureCardSettling`（截图探针）和
`DisplayGuardTests.testTheSkipCarriesTheReason`（测跳过机制本身）。

### Rust 核心（没改也照跑）

| 命令 | 结果 |
| --- | --- |
| `cd core && cargo test --no-fail-fast` | **753 passed / 0 failed / 4 ignored**（ignored 是 crash helper 之类，既有） |
| `cargo clippy --all-targets -- -D warnings` | Finished，**零警告** |
| `cargo fmt --check` | 干净 |

### 冒烟

| 脚本 | 结果 |
| --- | --- |
| `scripts/csharp-binding-smoke.sh` | **Total tests: 58, Passed: 58**，Test Run Successful |
| `scripts/app-smoke.sh` | **app smoke: ok**（临时目录 ＋ ERRAND_DATA_DIR，`open -g -n` 不抢前台；重启保留、撤销清空、快照恢复、小组件发布、单实例交接、双库并行、重启恢复窗口全过） |

没碰 `~/Applications/Errand.app`、`~/Applications/Daybook.app`、`~/Library/Application Support/Errand`
及 `app.errand.dev` / `app.daybook.dev` 偏好；没开系统设置、没改系统外观；没建任何提醒（不占 N25 的 100 个待通知槽位）。

---

## 硬约束核对

| 约束 | 核对 |
| --- | --- |
| 纯 Swift | `git diff 39812ed..HEAD -- core/ apps/windows/ scripts/ docs/` 为空 |
| `core/errand-ffi/src/lib.rs` 一个字不改 | 同上，零改动 |
| 产品行为零改动 | Task 1 是等价替换（配对逐字核实）；Task 2 只动测试文件 |
| 不削弱断言 / 不删测试 / 不改跳过 | 原有 3 条断言全保留，只增不删；测试数 1916 → 1919（+3）；跳过名单与 N54 一致 |
| 模块无环 | 一条边都没加，`Package.swift` 零改动 |
| 删掉改动产生的死代码 | 本轮没有产生死代码（`ProjectProgress(open:done:)` 仍被 `ProgressPie`、`CoreTaskStore`、兜底与新计算属性使用；`Catalog/` 与 JSON 解码路径按决定保留） |
| 只有 coordinator 能 merge | 未 push、未 merge |

## 遗留 / 后续

- `CommandCatalog.swift:1–2` 的注释仍写着「核心的 FFI 导出命令目录之后，这里改成调用绑定」。
  按本轮决定这是**有意保留**的分层，不是待办；将来若要动，先解决「UI 模块免 FFI」这条属性怎么保。
  （本轮不改注释，避免把 coordinator 的架构决定写成代码里的一句空话；决定记录在本报告。）
- FFI 类型化把 `FfiCommandSpec` 的 `group` / `scope` / `milestone` 变成枚举时，
  只改 `CatalogParity.entry(fromFFI:)` 的取值映射，比较逻辑不动。
