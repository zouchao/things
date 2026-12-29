# N54：给 macOS Swift 测试套件提速（不削弱正确性）

基线 main `971d2bd`。这一轮只动测试的执行方式与两处**测试自身的环境依赖 bug**：
产品代码、Rust 核心、FFI 契约、`CoreTaskStore` 零改动，断言的阈值/期望值/条数一个没动，
用例一个没删，N24/N38 的双跑完好。

## 结论

**醒屏实测：整轮 263s → 164s / 131s（1.6–2.0×），连跑两遍 0 failures。**

提速几乎全部来自 Task 3（`swift test --parallel`）；Task 2（合并嵌套宿主批次）只值约 3s。
另外顺手修掉两个**既有**的测试环境依赖 bug（深色系统取色上下文、Retina 位图坐标），
它们在修之前让套件在真实开发机上必红——和并行无关，纯串行也红。

---

## Task 1 — 基线（未改任何代码）

### 锁屏基线（第一轮，机器当时锁屏）

`scripts/swift-test.sh`，caffeinate 热身配方照办。整轮墙钟 **301s**，1918 用例、91 skipped、2 failures
（既有取色 bug，见下）。

| 测试目标 | 用例 | 墙钟 |
|---|---:|---:|
| ErrandAppTests | 830 | **222.536s** |
| ErrandListTests | 496 | **38.900s** |
| ErrandSidebarTests | 75 | 4.899s |
| ErrandPlatformTests | 253 | 2.184s |
| ErrandWidgetsTests | 38 | 0.869s |
| ErrandIntentsTests | 58 | 0.489s |
| ErrandCoreStoreTests | 86 | 0.422s |
| ErrandCommandsTests | 46 | 0.286s |
| ErrandCoreTests | 5 | 0.284s |
| ErrandQuickFindTests | 21 | 0.023s |
| ErrandStoreTests | 10 | 0.004s |
| 合计（用例时间） | 1918 | 270.8s |

七个纯逻辑目标合计只有 **2.377s**——这个数字决定了 Task 3 的退路值不值得。

`AppLookTests` 六个嵌套宿主（外层用例墙钟，含 spawn）：

| 方法 | bundle | 类数 | 墙钟 |
|---|---|---:|---:|
| testTheMainWindow | ErrandAppTests | 16 | 35.651s |
| testCardsAndPopovers | ErrandAppTests | 15 | 15.968s |
| testTheOpenCard | ErrandListTests | 9 | 6.406s |
| testTheList | ErrandListTests | 15 | 5.706s |
| testQuickEntry | ErrandPlatformTests | 3 | 2.482s |
| testTheSidebar | ErrandSidebarTests | 2 | 2.067s |
| 合计 | | 60 | **68.28s** |

**没有热点**：扣掉 AppLook 的 68.3s，剩下 1850 多个用例平均只有 0.11s，最慢的普通用例 7.3s
（`AppBadgeTests.testChoosingABadgeAsksForTheMissingBadgePermission`）。时间摊在每个用例各自的
窗口/runloop 开销上——所以提速只能靠「同时跑」，不能靠「挑几个优化」。

**嵌套宿主的固定开销**（照 `AppLookHost.run` 的步骤在 shell 里单独量，`-XCTest` 指一个不存在的类）：

| 步骤 | 耗时 |
|---|---:|
| `vtool -set-build-version` 重标 ＋ `codesign -f -s -` 重签 | 0.303s |
| 起进程 ＋ 加载 bundle ＋ XCTest 建套件（跑 0 个用例） | 0.790s |
| **每次 spawn 固定合计** | **1.093s** |

### 醒屏基线（最终对照，两个既有 bug 都修完之后）

`SWIFT_TEST_SERIAL=1 scripts/swift-test.sh`，全程 `locked=false / asleep=0`：
**263s，1916 用例，68 skipped，0 failures**。24 个显示器用例**全部真跑**。

| 测试目标 | 用例 | 墙钟 |
|---|---:|---:|
| ErrandAppTests | 828 | **203.010s** |
| ErrandListTests | 496 | 37.529s |
| ErrandPlatformTests | 253 | 1.942s |
| ErrandSidebarTests | 75 | 1.448s |
| ErrandWidgetsTests | 38 | 0.808s |
| ErrandIntentsTests | 58 | 0.369s |
| ErrandCoreStoreTests | 86 | 0.366s |
| ErrandCoreTests | 5 | 0.239s |
| ErrandCommandsTests | 46 | 0.146s |
| ErrandQuickFindTests | 21 | 0.016s |
| ErrandStoreTests | 10 | 0.001s |

合并后的 `AppLookTests` 四个嵌套宿主：50.071 ＋ 14.222 ＋ 2.270 ＋ 1.417 = **67.98s**。

---

## Task 2 — 合并同 bundle 的嵌套宿主批次（`38e2ff1`）

6 次 spawn → 4 次：

- `testTheMainWindow` ＋ `testCardsAndPopovers` → **`testTheMainWindowAndCards`**（31 个 ErrandAppTests 类）
- `testTheList` ＋ `testTheOpenCard` → **`testTheListAndTheOpenCard`**（24 个 ErrandListTests 类）
- `testTheSidebar`（2 类）、`testQuickEntry`（3 类）各自一次，没动。

**每类的 `Test Suite '<name>' passed` 断言一个没少**：`run` 里那个逐类循环原样保留。脚本核对过：
31 / 24 / 2 / 3，两边集合相同、无重复、无遗漏（共 60 类）。

### 量到的提速与 revert-check

同条件（`--filter ErrandAppTests.AppLookTests`）各跑三遍，合并版与拆开版交替：

| | 第 1 遍 | 第 2 遍 | 第 3 遍 |
|---|---:|---:|---:|
| 合并（4 次 spawn） | 75.563s | 64.926s | 66.409s |
| 拆开（6 次 spawn，revert-check） | 69.094s | 69.639s | 67.983s |

第 1 遍合并是**整机器慢的那一阵**：那一遍里两个**根本没改过**的方法也各慢约 2s
（`testQuickEntry` 4.481s、`testTheSidebar` 4.297s，其余五遍稳定在 2.65–2.77s / 2.01–2.26s）。
按可比的两遍算：**合并 65.67s vs 拆开 68.90s，省 3.2s**，与「两次 spawn × 1.09s ≈ 2.2s」同量级。

**如实说**：这一项只值约 3s（整轮的 1%），落在 ±5s 的跑间噪声里。留着是因为零风险、断言一条没少；
**它不是这一轮提速的来源**。

---

## Task 3 — `--parallel`（`d9d2ae0`）

### 最终形态

```
swift test --parallel --num-workers 8 --skip ErrandAppTests.MultiTagFilterTests
swift test --filter ErrandAppTests.MultiTagFilterTests        # 前一趟绿了才跑
```

### 为什么排除 MultiTagFilterTests（唯一排除项）

`testTheMoreMenuOffersACommandItemThatAddsToTheFilter` 在并行下红，但**单独串行跑也红**：

| 跑法 | 结果 |
|---|---|
| 并行（每遍） | 1 failure |
| **单独串行** `--filter …/testTheMoreMenuOffersACommandItemThatAddsToTheFilter` | **1 test, 1 failure** |
| 串行，只配兄弟 `testCommandClickingTwoTagsShowsOnlyRowsThatHaveBoth` | 2 tests, 0 failures |
| 串行跑整类 | 15 tests, 0 failures |

单独串行也红 ⇒ 不是并行引入的，是**既有顺序依赖**：`menu.performActionForItem` 要 ⌘ 那一项真的发出
action，而这需要同类 `testCommandClickingTwoTags…` 先把窗口立起来（XCTest 按字母序，它排在前面）。
按 brief「本质上不能并行就排除，而不是改它」：整类串行补跑（15 例、0.9s）。
测试本身、`scratchDefaults`、隔离方式一个字没改。

### 为什么 8 个 worker

默认 15（= 逻辑核数）把机器占满：三遍里有一遍 `CardDateFieldTests` 在嵌套宿主里量到 32.0 而期望 24.0
——行高动画没到位就被断言看到。降并行度实测（锁屏态，排除 MultiTagFilter 后）：

| worker | 墙钟 | 失败 |
|---|---|---|
| 8 | 164s / 151s | 0 / 0 |
| 10 | 138s / 155s | 0 / 0 |
| 15（默认） | 121s / 128s / 124s | 顺序依赖那条 ×2，负载偶发 ×1 |

取更保守的 **8**（`SWIFT_TEST_WORKERS` 可调）。

### 为什么不退回「只并行纯逻辑目标」

七个纯逻辑目标合计 **2.377s**，压到 0 也省不到 2.4s，而多起一次 `swift test` 的固定开销实测约 13s
——**退路是净亏**。所以走「全局并行 ＋ 一小撮必须串行的用例补跑」，UI/外观/双跑仍在并行里真跑。

### 兼容性与「卡住说出是哪个测试」

- 带任何参数（`--filter` 等）仍是**一次原样的 `swift test "$@"`**。实测 `--filter ErrandStoreTests` → 10 tests, 0 failures。
- `SWIFT_TEST_TIMEOUT` 仍是**整轮**上限，两趟共用一个截止时刻。
- 卡住仍 `exit 124` 并说出正在跑的测试：`SWIFT_TEST_TIMEOUT=25` 实测，并行那趟报出
  `Running: -XCTest ErrandAppTests.ThingsLayoutTests,…`（嵌套宿主）＋ 最后一条 `[N/M] Testing …`；
  串行那趟报出最后一条 `Test Case '…' started`。并行输出不印 `started`，所以补了进度行做兜底。
- `SWIFT_TEST_SERIAL=1` 回到 N54 之前的一趟串行。

### 已知代价（明确披露）

SwiftPM 的并行输出**只印失败用例的详情**，所以**跳过的用例不再按名字出现在日志里**；
`--xunit-output` 也不记 skipped。用例的跑/跳行为本身没变（名单逐条核对过），变的是日志 detail。
要逐个用例的 `started/passed/skipped` 日志，用 `SWIFT_TEST_SERIAL=1 scripts/swift-test.sh`。

---

## 醒屏安全门（最终代码，全部通过）

全程 `locked=false / asleep=0`（每遍开跑前后各采一次），caffeinate 热身 12s ＋ 长断言 ＋ 每秒 `-u -t 3` 脉冲。

| 轮次 | 墙钟 | 结果 |
|---|---:|---|
| 醒屏串行基线 `SWIFT_TEST_SERIAL=1` | **263s** | 1916 用例，68 skipped，**0 failures** |
| 最终代码 第 1 遍 | **164s** | **0 failures**（并行 1901 ＋ 串行补跑 15） |
| 最终代码 第 2 遍 | **131s** | **0 failures** |
| 并行趟 ＋ `--xunit-output`（逐条核对用） | 136s | **0 failures** |

**提速：263s → 164s / 131s，1.60× / 2.01×**（两遍平均 147.5s，1.78×）。
锁屏态的对照：基线 301s → 161 / 171 / 171 / 186s 四遍全绿（1.8×）。

**安全门逐条**：

1. **连跑两遍 0 failures** ✓；两遍结果一致，无偶发。
2. **无新增失败**：两遍都是 0，串行基线也是 0。
3. **无新增跳过**：串行 68 skipped（66 探针 ＋ `JumpStartScreenshot` ＋ `DisplayGuardTests` 反向守卫）；
   并行趟用例名集合与串行完全对得上（1901 ＋ 15 = 1916，parallel-only 0、serial-only 15 就是补跑那类）。
4. **24 个显示器用例在并行下真跑：24/24** ✓。判据：SwiftPM 并行日志与 xunit 都不记 skipped，
   所以用**每用例耗时**判——已知跳过的 68 个用例耗时中位数只有 **0.110s**，而这 24 个在并行下
   最低 **0.322s**，且每一个都达到它在串行里耗时的 **≥56%**（跳过的话只会剩约 0.1s 的启动开销）。
   逐条（并行 / 串行，秒）：

   | 用例 | 并行 | 串行 |
   |---|---:|---:|
   | CardLayoutTests.testACardWithTagsIsAsTallAsItsRowAndShowsThePills | 4.039 | 0.361 |
   | CardLayoutTests.testAnExpandedCardIsExactlyAsTallAsItsRow | 3.176 | 0.462 |
   | CardLayoutTests.testExpandCollapseAndExpandAgainKeepCellsTheSizeOfTheirRows | 2.351 | 0.901 |
   | CardLayoutTests.testTheCardsTitleNotesAndChecklistAreInsideTheVisibleRow | 2.496 | 0.408 |
   | CardLayoutTests.testWhileEditingTagsInTheCardTheCellStaysAsTallAsItsRow | 2.496 | 0.833 |
   | GetInfoTests.testTheKeysReachTheDialog | 0.706 | 0.168 |
   | NewTaskUserPathTests.testNewTasksEndedBySidebarClickOrReturnKeepTheirCellsFullHeight | 3.278 | 5.817 |
   | PopoverAnchorTests.testOnScreenTheDatePanelTouchesTheSelectedRow | 1.360 | 0.716 |
   | PopoverAnchorTests.testReminderOnTheOpenCardEditsTheCardsDateField | 1.078 | 0.258 |
   | PopoverAnchorTests.testTheCardDateIconsTurnIntoFieldsAndTheDropdownHangsBelowThem | 1.162 | 0.469 |
   | TagEditorTests.testApplyingATagInTheEditorShowsItInTheOpenCardRightAway | 1.056 | 0.400 |
   | ThingsLayoutTests.testTheChecklistInTheCard | 1.660 | 2.634 |
   | ThingsLayoutTests.testTheOpenCard | 1.506 | 0.863 |
   | ThingsLayoutTests.testTheOpenCardMakesRoomAroundIt | 1.286 | 0.674 |
   | CardTagFieldTests.testTheTagIconTurnsIntoAnInlineFieldWithADropdownInsteadOfAPopover | 0.909 | 0.272 |
   | ChecklistInteractionTests.testADoneItemIsGreyWithoutStrikethrough… | 0.560 | 0.381 |
   | ChecklistInteractionTests.testAMouseDownAnywhereInTheChecklist… | 0.586 | 0.351 |
   | ChecklistInteractionTests.testDraggingOverAnItemsText… | 1.180 | 0.880 |
   | ChecklistInteractionTests.testDraggingTheHandleReorders… | 1.180 | 0.863 |
   | ChecklistInteractionTests.testEditingADoneItemKeepsItGrey… | 1.180 | 0.440 |
   | ChecklistInteractionTests.testEscapeDuringARealDrag… | 1.179 | 0.835 |
   | ChecklistInteractionTests.testTheTableRefusesARowDrag… | 0.609 | 0.360 |
   | ChecklistInteractionTests.testTickingAnItemWhileEditing… | 0.737 | 0.444 |
   | QuickEntryLayoutTests.testPressingTheStripTracksUntilTheMouseIsReleased | 0.322 | 0.051 |

   （注：xunit 的耗时含每个用例的进程启动，所以少数探针会显示 0.5–2.4s；判据因此不是单纯比大小，
   而是「相对该用例已知的串行耗时仍占大头」。）
5. **双跑完好** ✓：`AppLookTests` 四个方法在并行下真起嵌套宿主并通过，60 个类逐类
   `Test Suite '<name>' passed` 断言全在；四个嵌套宿主各自 UUID 目录，同时 spawn 不冲突。
6. **行高/动画用例至少一遍真跑并通过** ✓：上表 24 条在串行基线与两遍并行里都真跑且 0 failures。

---

## 顺手修的两个既有测试 bug（coordinator 逐条批准）

两个都是**测试自身的环境依赖**，不是产品问题；修完断言强度不变，产品代码零改动。

### 1. 深色系统下取色上下文（`d09e3b0`）

`TeamsLookTests.testTheTeamsAllDayBarIsTheTeamsCalendarColour` 在**深色系统**下红
（这台机器 `AppleInterfaceStyle = Dark`）。`Theme.calendarInk` 是动态色，那次 sRGB 取色在
`performAsCurrentDrawingAppearance` **之外**，解析用的是系统外观，于是拿到深色变体
（0.586 / 0.596 / 0.848）却和浅色 hex `0x6166C7`（0.380 / 0.400 / 0.780）比，三条断言红，
连带 `AppLookTests.testTheList` 红。

改法：把那次取色放进 `table.effectiveAppearance.performAsCurrentDrawingAppearance { … }`，
和上面取 `teams/apple/block` 同一写法。**三条断言一字未动**（仍钉浅色 hex、accuracy 0.005）。

**revert-check**：还原后 `--filter ErrandListTests.TeamsLookTests` 仍红同样三条；改回来 3 tests, 0 failures。
**同类坑扫描**：`JiraLookTests`(114)、`CalendarLookTests`(105) 已是正确写法，没有第二处。

### 2. Retina 位图坐标（`1d623ab`）

`JiraLookTests` / `TeamsLookTests` / `CalendarLookTests` 用 `bitmapImageRepForCachingDisplay`
拿窗口位图，位图按 `backingScaleFactor` 放大，但它们用**点坐标**直接 `colorAt`。
实测证据（在 JiraLookTests 里临时加一行 `NSLog` 量完即还原）：
**`rep=1400x888` 而 `table.bounds=700x444`，window / screen `backingScaleFactor=2.0`**。
于是只读到左上四分之一那块：TeamsLook 取到纯白 `1.0`、JiraLook 量到 `699` 而期望 `654`。

**锁屏/熄屏时窗口 scale 退到 1 才碰巧过**——所以 N50–N53 的绿有一部分是锁屏/非 Retina 给的假象。
醒屏后**纯串行也必红**（隔离跑三遍，每次同样 47 条，load 12 时照红），与并行无关。

改法照同仓库 `ChecklistDesignTests` 已有的写法，在取像素的 helper 里换算：

```swift
let sx = CGFloat(rep.pixelsWide) / table.bounds.width
let sy = CGFloat(rep.pixelsHigh) / table.bounds.height
// colorAt(x: x, y: y)  →
rep.colorAt(x: Int(CGFloat(x) * sx), y: Int(CGFloat(y) * sy))
```

**只改坐标换算**：断言阈值、期望值、条数、`stride` 循环边界一个没动。
1× 时 `sx=sy=1`，换算是恒等（−64…4096 全范围核过 `Int(CGFloat(v)*1.0)==v`），锁屏/非 Retina 行为不变。

**revert-check**：还原换算 → 醒屏 Retina 下同样 **47 条**红回来；改回 → **5 tests, 0 failures**。

**全 `Tests/` 树扫描（护栏 4）**：所有 `colorAt(` 调用点都看过，只有这三个类有问题。其余两类都安全：

| 类别 | 类 | 为什么安全 |
|---|---|---|
| 测试自己指定像素尺寸的离屏位图 | ContentIconColorTests、ListIconJiraTests、ThingsSymbolTests、ListIconsTests、RepeatLookTests 的 32pt 图标、PrintTests 的显式 rep | `NSBitmapImageRep(pixelsWide: N…)`，点=像素，天然恒等 |
| 已经算了 scale | PrintTests:382、SidebarBandsTests:39、RepeatLookTests:61、SidebarControllerTests:247、ChecklistDesignTests:122 | 本来就有 `scale = pixelsWide/bounds.width` |

截图探针（`*ShotProbe`）没有一个用 `colorAt` 读像素，不受影响。**没有第四处。**

---

## 走过但放弃的一条路：构造上安全（显示器用例全串行）

中途机器长时间锁屏、醒屏验证做不了，coordinator 让我改走「构造上安全」：把显示器敏感类 ＋
`AppLookTests` ＋ `MultiTagFilterTests` 整类串行，其余并行。我实现并量了：

- **252s，1.19×**，低于 1.4× 门槛。机制：并行给每个用例起一次 xctest 进程（固定开销约 0.5s），
  并行趟墙钟主要由**用例个数**决定而不是时长——把最慢的 AppLook（68s）挪出去，并行趟几乎没变短
  （1803 个用例仍约 140s），却凭空多了 93s 串行。
- 又试过把七个纯逻辑目标 ＋ Sidebar/Platform 也改串行（它们串行只要 9.5s），以及把 10 个取像素的类
  也改串行。当时 10 / 8 worker 都出现 JiraLook/TeamsLook 假红，我一度归因为「并行池里只剩 AppKit
  重用例、并发密度升高」——**这个归因是错的**：后来查明那批红就是上面的 Retina 坐标 bug，
  醒屏下无论几个 worker、连纯串行都必红。真正由负载引起的偶发只观察到一例（15 worker 时的
  `CardDateFieldTests` 32.0 vs 24.0）。

屏幕解锁后按 coordinator 决定回到简单版，安全门用实测做实（见上），构造上安全那版没有保留。

---

## 核心与冒烟（核心零改动，照跑）

| 检查 | 结果 |
|---|---|
| `cd core && cargo test --no-fail-fast` | **753 passed, 0 failed, 4 ignored** |
| `cargo clippy --all-targets -- -D warnings` | 干净 |
| `cargo fmt --check` | 干净 |
| `scripts/csharp-binding-smoke.sh` | **58 / 58 passed**，契约样例零改动 |
| `scripts/app-smoke.sh` | `app smoke: ok` |

---

## 跳过的用例（按名字）

**醒屏三轮（串行基线 ＋ 最终两遍）都只跳过 68 个，完全一致**：

- **66 个 `*ShotProbe` 截图探针**（只有设了对应环境变量才跑，本来就不在常规轮次里）
- `ErrandAppTests.JumpStartScreenshot.testCaptureLightAndDark`（要 `ERRAND_SCREENSHOT_DIR`）
- `ErrandAppTests.DisplayGuardTests.testTheSkipCarriesTheReason`（**反过来**的守卫：只在显示器不可用时才检查，
  醒屏这几轮显示器一直可用所以跳过）

**没有任何等行高/动画的用例被跳过**——24 个 `requireAwakeDisplay` 用例全部真跑（见安全门第 4 条）。

锁屏那几轮额外自跳过 24 个（91 = 66 ＋ 1 ＋ 24），按名字：

- ErrandAppTests.CardLayoutTests：`testACardWithTagsIsAsTallAsItsRowAndShowsThePills`、
  `testAnExpandedCardIsExactlyAsTallAsItsRow`、`testExpandCollapseAndExpandAgainKeepCellsTheSizeOfTheirRows`、
  `testTheCardsTitleNotesAndChecklistAreInsideTheVisibleRow`、`testWhileEditingTagsInTheCardTheCellStaysAsTallAsItsRow`
- ErrandAppTests.GetInfoTests：`testTheKeysReachTheDialog`
- ErrandAppTests.NewTaskUserPathTests：`testNewTasksEndedBySidebarClickOrReturnKeepTheirCellsFullHeight`
- ErrandAppTests.PopoverAnchorTests：`testOnScreenTheDatePanelTouchesTheSelectedRow`、
  `testReminderOnTheOpenCardEditsTheCardsDateField`、`testTheCardDateIconsTurnIntoFieldsAndTheDropdownHangsBelowThem`
- ErrandAppTests.TagEditorTests：`testApplyingATagInTheEditorShowsItInTheOpenCardRightAway`
- ErrandAppTests.ThingsLayoutTests：`testTheChecklistInTheCard`、`testTheOpenCard`、`testTheOpenCardMakesRoomAroundIt`
- ErrandListTests.CardTagFieldTests：`testTheTagIconTurnsIntoAnInlineFieldWithADropdownInsteadOfAPopover`
- ErrandListTests.ChecklistInteractionTests：`testADoneItemIsGreyWithoutStrikethroughAndAnOpenItemUsesTheTextColour`、
  `testAMouseDownAnywhereInTheChecklistGoesToTheChecklistNotTheTable`、`testDraggingOverAnItemsTextDoesNotStartARowDrag`、
  `testDraggingTheHandleReordersTheChecklistAndNeverStartsARowDrag`、
  `testEditingADoneItemKeepsItGreyWhileEditingAfterLeavingAfterUndoAndAfterReopening`、
  `testEscapeDuringARealDragPutsTheItemBackWithoutACommand`、`testTheTableRefusesARowDragThatStartsInsideTheChecklist`、
  `testTickingAnItemWhileEditingItTurnsTheEditorGreyAndUntickingTurnsItBack`
- ErrandPlatformTests.QuickEntryLayoutTests：`testPressingTheStripTracksUntilTheMouseIsReleased`

---

## 没碰的东西

- 产品代码、Rust 核心、FFI 契约、`CoreTaskStore`：零改动。改的五个文件全在测试与测试脚本里：
  `scripts/swift-test.sh`、`Tests/ErrandAppTests/AppLookTests.swift`、
  `Tests/ErrandListTests/TeamsLookTests.swift`、`Tests/ErrandListTests/JiraLookTests.swift`、
  `Tests/ErrandAppTests/CalendarLookTests.swift`。
- 双跑（N24/N38）：布局测试仍在两个宿主各跑一遍，60 个类逐类 `passed` 断言全在。
- `~/Applications/Errand.app`、`~/Applications/Daybook.app`、`~/Library/Application Support/Errand`、
  `app.errand.dev` / `app.daybook.dev` 偏好：没碰。测试全用 `scratchDefaults()` 的内存偏好；
  试用只经 `scripts/app-smoke.sh`（临时目录 ＋ `ERRAND_DATA_DIR`，`open -g -n` 不抢前台）。
- 没开系统设置，没改系统外观（深色系统下修完就该绿，实测就是绿）。
- 没新建提醒，N25 的 100 个待通知槽位一个没占。
