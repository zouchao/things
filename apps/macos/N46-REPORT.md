# N46：根治卡片测试的负载偶发 —— RunLoopWait.rowsSettled

分支 `w-n46`，基线 main `3bf8dec`，三个提交 `0326adf..f9a2112`（34 个文件，+542 / −203）。
只动测试基础设施（`RunLoopWait` 及其调用方、同病的私有副本、一个截图探针），没有动产品代码。
和 N45（日历事件，`w-n45`）没有共享热点。

## 先查 Things 怎么做的

N46 不改任何界面，所以没有新的 UI 设计要对照。但被修的那个等待，等的正是 Things 的一条不变量：
**卡片就是那一行**，卡片的内容全在行内，不存在「单元格比行高」或「行比单元格高」的中间态。
`docs/things-reference/README.md` 的「Open card」表（取自 `list-inbox.jpg`、`checklist-done-mac.png`）：

| 项 | Things | 出处 |
|---|---|---|
| 两个日期的卡片 | 高 167：顶 → 29 → 标题 → 28 → 备注 → 57 → When → 27 → Deadline → 26 → 底 | `list-inbox.jpg` |
| 文字 | 标题、备注、清单、日期都是正文字号；**卡片打开时标题不移动** | `list-inbox.jpg`、`checklist-done-mac.png` |
| 清单 | 每项 27；五项时卡片 275 | `checklist-done-mac.png` |
| 卡片周围留白 | 上一行 → 卡片 44，卡片 → 下一行 59 | `list-inbox.jpg`、`checklist-done-mac.png` |

也就是说，行高和卡片高在 Things 里是同一个数。Errand 的 `CardLayoutTests` 断言的就是这条
（`cell.frame.height == table.rect(ofRow:).height`）。N46 让**等待**也按这条不变量来等，
而不是只等行视图——见下面。截图 `errand-cardsettle-{1-expanded,2-collapsed,3-reopened}-{light,dark}.png`。

## 根因：两层，都在测试的等待里

`apps/macos/Tests/{ErrandAppTests,ErrandListTests}/RunLoopWait.swift`（两份字节相同的副本）。

**第一层：只等行视图，不等单元格。** 旧的 `rowsSettled` 每轮做的是

```swift
let heights = ... table.rowView(atRow: $0, makeIfNecessary: false)?.frame.height ?? -1
let matches = ... h < 0 || abs(h - table.rect(ofRow: row).height) < 0.5
stable = matches && heights == last ? stable + 1 : 0
```

单元格的高度是 AppKit 装单元格时给的自动缩放（`.width | .height`）跟着行视图走的：
`noteExpansionChanged` 先 `reloadData(forRowIndexes:)` 再在动画组里 `noteHeightOfRows`，
行视图从 315 缩到 28，单元格按同一个增量跟着缩。**这两件事不是同一帧完成的**——
机器忙的时候，行视图已经到位、单元格的布局还没被服务到。旧等待看不见这一段，
`h < 0`（行视图还没建出来）更是直接算「稳定」。

**第二层（更深）：超时不报错。** `until` 到点后是

```swift
return try done()   // false 就这么返回了
```

而 `rowsSettled` 是 `@discardableResult` 的 void 调用，把这个 false 丢掉。
于是「等到了」和「放弃了」在调用方**完全一样**，断言照常在没到位的界面上跑。
N44 报告里那次 `after collapsing: row 1` 单元格 315pt、行 28pt，就是这两层叠在一起。

## 复现

不靠碰运气：先量出根因发生的频率，再确定性地把它钉在测试里。

负载用 `N` 个 Python 忙循环进程（`/tmp/n46-work/cpu-load.sh`），
循环跑测试用 `/tmp/n46-work/applook-loop.sh`——它照 `AppLookHost` 的做法把 `xctest` 用
`vtool -set-build-version macos <minos> <sdk>` 标成和刚构建的 `Errand` 一样，再 `codesign -f -s -`，
所以跑的是 **Errand.app 的外观**，不是 `swift test` 的宿主（N24）。

| 尝试 | 负载 | 结果 |
|---|---|---|
| 单独跑 `CardLayoutTests` | 空闲 | 5/5 通过 |
| app-look 宿主循环 25 轮 | 8 忙循环 | 0 失败 |
| app-look 宿主循环 60 轮 | 8 忙循环 + **完整套件并发** | 0 失败 |
| 完整套件 1 遍（基线代码） | 8 忙循环 + 上面的循环 | 1559 执行 / 63 跳过 / **1 失败**：`BackgroundLaunchTests`（见下） |
| 诊断版 `CardLayoutTests` | 编译占满 + 6 忙循环 | **`rowsSettled` 超时 2.732 秒后默默返回**（`ok=false`），测试照样通过 |
| 诊断版循环 30 轮 | 6 忙循环 | 390 次等待、0 超时，但**最慢一次 1.411 秒**（2 秒预算用掉七成） |
| 诊断版循环 20 轮 | **12 忙循环** | **2 轮失败**，5 次静默超时，2 次「返回时单元格还是旧高度」 |

「诊断版」是给**旧的** `rowsSettled` 加一句打印（不提交）：在它返回的那一刻，
报告 `until` 的返回值、耗时、以及有没有单元格没到位。命中的原文：

```
N46-DIAG rowsSettled returned ok=false after 2.682s: staleCells=[row 1 cell 315.0 vs row 28.0] missingRowViews=0
N46-DIAG rowsSettled returned ok=false after 2.397s: staleCells=[row 1 cell 315.0 vs row 28.0] missingRowViews=0
```

对应的断言失败，和 N44 报告里那条**一字不差**：

```
CardLayoutTests.swift:91: error: -[ErrandAppTests.CardLayoutTests
  testExpandCollapseAndExpandAgainKeepCellsTheSizeOfTheirRows] :
  XCTAssertEqualWithAccuracy failed: ("315.0") is not equal to ("28.0") +/- ("0.5") - after collapsing: row 1
```

**单元格是「慢」不是「卡住」。** 第二版诊断在超时后依次试探「再转 1 秒 run loop」
「`rowView.layoutSubtreeIfNeeded()`」「`table.tile()`」「`noteHeightOfRows`」「`reloadData`」，
命中的那次第一步就够了：

```
N46-DIAG returned ok=false after 8.779s: []
N46-PROBE after +1.0s spin: CAUGHT UP
```

加上失败轮里「下一步展开后断言又通过」，判定是 run loop 被饿着、单元格的布局还没被服务到，
不是永久卡死。所以**按条件等单元格**就能救回来，不需要在等待里强制重载（那会掩盖真 bug）。

**顺带撞到的另一个偶发**：基线完整套件那一次失败是
`BackgroundLaunchTests.testAnIntentThatStartsDuringTheGraceKeepsWindowsHidden`（`:105 XCTAssertTrue failed`）。
它用 `spin(0.6)` 等 0.3 秒的启动宽限期——等的是**时间**不是**事情**：满载时
`DispatchQueue.main.asyncAfter` 的活儿还没跑，`launchPresentationWasSkipped` 还是 false。
同一类病，一并修了。

**还发现**：`until` 的 deadline 只在两次 run loop 之间检查，所以机器被占满时单次
`RunLoop.main.run(until:)` 能冲过很久——实测有 8.779 秒、17.673 秒、124.917 秒、195.265 秒才返回的。
超时是**下界**不是硬上限；整轮的硬上限是 `swift-test.sh` 的 `SWIFT_TEST_TIMEOUT`。

## 改了什么

### 1. `rowsSettled` 连单元格一起等（两份副本同步改）

每个看得见的行，**行视图和每一列的单元格**都必须存在、且和 `rect(ofRow:)` 一样高（±0.5），
并且连着两轮没再变。缺视图不再算「稳定」。行视图和单元格的高度都进稳定性快照。

### 2. 超时大声失败

`until` 改成 `throws`，到点还不成立就抛 `RunLoopWait.TimedOut`，消息带着**在等什么**和**调用位置**：

```
RunLoopWait: timed out after 3.0s waiting for the committed text reaches the title
  (.../ImeTypingTests.swift:190)
```

`rowsSettled` 接住后再抛一次，把**具体哪一行、是行视图还是单元格**说清楚：

```
RunLoopWait: timed out after 10.0s waiting for the table to settle
  (row 1 cell is 315.0pt, its row is 28.0pt) (.../CardLayoutTests.swift:50)
```

抛错而不是 `XCTFail`：测试就地停住，不会拿着没到位的界面继续往下断言、再堆一串误导的失败。

### 3. `spin(for:)`：把「故意等满」和「等条件」分开

原来有三处 `RunLoopWait.until(timeout: 0.3) { false }`——那是**故意转满这段时间**
（证明「这段时间里什么都不该发生」），却穿着等待的签名。现在叫 `RunLoopWait.spin(for:)`，
没有超时失败这回事。`ThingsLayoutTests.settle()` 里的固定 0.05 秒也换成它。

### 4. 全部调用方（40 处）

`XCTAssertTrue(RunLoopWait.until { ... })` 变成 `try RunLoopWait.until("...") { ... }`——
抛错本身就是失败，自定义消息挪进 `what`。裸调用补 `try`，`settle` / `show` / `settleExpansion` /
`assertLeavesWithHeaders` 等私有夹具跟着变 `throws`，`PopupStackTests` 那个用例加 `throws`。

**一处故意容忍等不到**：`CardTagFieldTests.click(_:in:)` 的
`try? RunLoopWait.rowsSettled(f.table, timeout: 0.4)`。锁屏时动画不跑，它下面自己重载表格走退路。
这份容忍现在写成显式 `try?`，而不是隐式的静默——这正是要区别的东西。

### 5. 六个同病的私有副本

`ProjectNotesTests`、`ProjectHeaderTests`、`ProjectHeaderEditingTests`、`ImeTypingTests`、
`NotesMarkdownEditorTests`、`LifecycleTests` 各有一个自己的 `spin(until:)`，都是
「到点就退出、什么都不报」。27 处调用改成 `RunLoopWait.until`，六个副本删掉。
`ImeTypingTests` 的固定 `spin()`（9 处）改成 `RunLoopWait.spin(for: 0.25)`，两个本地 helper 都删。

### 6. 超时上限：2 秒 → 10 秒

`until` 和 `rowsSettled` 的默认上限都提到 10 秒，清扫过来的站点去掉继承来的 3 / 5 秒用默认值。

理由：**上限是防挂死的天花板，不是性能指标**。以前超时不报错，所以上限短也无所谓；
现在超时就失败，上限必须留足机器忙时的余量，否则这个改动只是把「静默通过」换成「大声偶发」。
实测：中等负载最慢 1.411 秒；重负载下 2 秒不够（2.4 / 2.7 秒时单元格还是旧的）；
`ImeTypingTests` 的存盘等待在满载时 3 秒超时、单独重跑 16/16 通过。
整轮另有 `SWIFT_TEST_TIMEOUT`（默认 600 秒）兜底，所以放宽不会让套件挂死。

**真的要断言「必须很快」的地方保留显式短上限**：`CardTagFieldTests` 0.4 秒（退路）、
`ChecklistDragTests` 2 秒（0.2 秒落地动画）、`ChecklistInteractionTests` 1 秒（取消拖动）。

### 7. `BackgroundLaunchTests`：等事情，不等时钟

两处固定睡改成等它们各自断言的那件事：

```swift
try RunLoopWait.until("the grace ends and the background launch is recognised") {
    t.app.launchPresentationWasSkipped
}
```

本地的 `spin(_:)` 随之删掉。

## 测试：先红后绿，再回退验证

新增 `apps/macos/Tests/ErrandAppTests/RunLoopWaitTests.swift`（7 个用例）。
夹具是一张**真表格**（`NSTableView` 放在 `NSScrollView` 里、真窗口、`orderBack` 不抢前台），
单元格的 `setFrameSize` 被钉在旧高度上，所以「单元格比行晚到位」是**确定性**的，不靠机器忙不忙。

| 用例 | 旧等待 | 新等待 |
|---|---|---|
| `testRowsSettledWaitsForACellThatSettlesLaterThanItsRow` | **失败**：`("315.0") is not equal to ("28.0") +/- ("0.5")` | 通过 |
| `testRowsSettledFailsLoudlyWhenACellNeverCatchesUp` | **失败**：`did not throw an error` | 通过 |
| `testRowsSettledFailsLoudlyWhenARowViewNeverReachesItsHeight` | **失败**：`did not throw an error` | 通过 |
| `testRowsSettledReturnsPromptlyWhenEverythingAlreadyMatches` | 通过（对照） | 通过 |
| `testUntilThrowsWhenTheConditionNeverHolds` | 新 API | 通过 |
| `testUntilReturnsAsSoonAsTheConditionHolds` | 新 API | 通过 |
| `testSpinRunsTheLoopForTheWholeDurationWithoutFailing` | 新 API | 通过 |

第一条就是 N46 要的回归：**在旧等待上失败、在新等待上通过**，而且 0.038 秒就复现，
不用等负载。红那轮的原文：

```
RunLoopWaitTests.swift:116: error: testRowsSettledWaitsForACellThatSettlesLaterThanItsRow :
  XCTAssertEqualWithAccuracy failed: ("315.0") is not equal to ("28.0") +/- ("0.5")
  - after rowsSettled the cell fills its row
Executed 4 tests, with 3 failures (0 unexpected) in 5.048 seconds
```

绿那轮：`Executed 7 tests, with 0 failures (0 unexpected) in 1.615 seconds`。

**回退验证**：只把「等单元格」那半退回去（签名和抛错都不动），关键用例立刻红两条：

```
RunLoopWaitTests.swift:118: testRowsSettledWaitsForACellThatSettlesLaterThanItsRow :
  ("315.0") is not equal to ("28.0") +/- ("0.5") - after rowsSettled the cell fills its row
RunLoopWaitTests.swift:128: testRowsSettledFailsLoudlyWhenACellNeverCatchesUp : did not throw an error
Executed 12 tests, with 2 failures (0 unexpected) in 9.862 seconds
```

（写夹具时踩到两个坑，都修了：表格裸放在窗口里会段错误，必须放进 `NSScrollView`；
`NSWindow.close()` 默认 `isReleasedWhenClosed = true`，和 ARC 的强引用撞成过度释放，
崩溃报告里是 autorelease pool 弹出时的 `objc_release`——照仓库夹具改成 `orderOut` 并关掉该标志。）

## 各项检查

在 12 个 CPU 忙循环的负载下跑的（和复现那次同样的负载）：

| 命令 | 结果 |
|---|---|
| `cd core && cargo test --no-fail-fast` | 全绿，**735** 个测试 ok / 0 失败（和 N44 一致） |
| `cargo clippy --all-targets -- -D warnings` | 干净 |
| `cargo fmt --all -- --check` | 干净 |
| `scripts/swift-test.sh`（跑了**两遍**） | 两遍都 **1567 执行 / 64 跳过 / 0 失败**（1503 通过）；基线是 1559 / 63 / **1 失败** |
| `scripts/csharp-binding-smoke.sh` | 全绿，**58** 个测试通过（和 N44 一致），契约样例都重放通过 |
| `scripts/app-smoke.sh` | ok（写入 / 重开 / 快照恢复 / 后台启动 / 第二个实例交接 / 两个库并行 / 窗口恢复）；打包时 AppIntents 元数据 **13 个动作、2 个实体、6 个快捷指令**，中英文各 **128** 条 |
| `python3 scripts/unused-l10n-keys.py --check` | 干净 |

新增的 8 个执行 = 7 个 `RunLoopWaitTests` + 1 个 `CardSettleShotProbe`（探针，跳过）。
跳过的 64 个**全是截图探针**（63 个 `probe only: set ERRAND_*_SHOTS=<dir>`，1 个 `JumpStartScreenshot`
要 `ERRAND_SCREENSHOT_DIR`）。**屏幕是解锁的，显示测试真的跑了**：两遍 `AppLookTests` 七个用例都通过，
没有跳过。

### 修好了没有：同样负载下的直接对照

同一个 `applook-loop.sh`、同样 **12 个忙循环**、同样 **20 轮** `CardLayoutTests`：

| | 失败轮数 | 静默超时 | 返回时单元格还是旧高度 |
|---|---|---|---|
| **修之前**（旧等待 + 诊断打印） | **2 / 20** | 5 | 2（都是 `row 1 cell 315.0 vs row 28.0`） |
| **修之后** | **0 / 20** | — | 0 |

修之后那 20 轮里，日志中再没出现过 `315`。


## 截图

`ERRAND_CARDSETTLE_SHOTS=<目录>` + `CardSettleShotProbe`，在 **AppLookHost** 里拍
（`minos=13.0 sdk=13.0`，和刚构建的 `Errand` 一致），窗口 `orderBack`，不抢前台。浅色深色各 3 张，共 6 张：

| 文件 | 内容 |
|---|---|
| `errand-cardsettle-1-expanded-{light,dark}.png` | 展开：标题、两行备注、清单两项、日期行与截止行、右下角图标，全在行内 |
| `errand-cardsettle-2-collapsed-{light,dark}.png` | 收起：正常行高的一行，标题 + 备注/清单小图标 + 右侧「⚑ 周四」；没有空白行，没裁字 |
| `errand-cardsettle-3-reopened-{light,dark}.png` | 再展开：和第一次一样 |

每一步都先 `try RunLoopWait.rowsSettled(table)` 才拍——拍的正是 N46 保证的那个状态。

试用没有碰 `~/Applications/Errand.app`、`~/Applications/Daybook.app`、
`~/Library/Application Support/Errand` 或 `app.errand.dev` / `app.daybook.dev` 的偏好；
没有把窗口拉到前台，没有开系统设置，没有在试用库里留提醒。

## 边界与遗留

- **两份 `RunLoopWait.swift` 仍是副本**（`ErrandAppTests` / `ErrandListTests`），本次保持字节相同。
  SwiftPM 的 target 不能共享 target 路径外的源文件，要去重得加一个测试支持 target（动 `Package.swift`）。
  本次没做：和 N45 并行时少动共享文件。回归测试放在 `ErrandAppTests`（偶发发生的那一侧）。
- **超时是下界不是硬上限**：`RunLoop.main.run(until:)` 单次可能冲过很久（实测到 195 秒）。
  这是 AppKit 的 run loop 在满载时的行为，helper 改不了；整轮由 `SWIFT_TEST_TIMEOUT` 兜底。
- **`CardTagFieldTests` 的 `try?`** 是唯一故意容忍超时的地方（锁屏退路），已在代码里注明。
- 没有新增界面文案，所以 zh-Hans / en 两边都没有要加的字符串。