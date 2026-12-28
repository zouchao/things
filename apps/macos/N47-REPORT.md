# N47：RunLoopWait 去重 —— 收进一个共享的测试支持目标

分支 `w-n47`，基线 main `86defef`，提交 `162d9f9..a0bffda`（本轮两个后续是 `15ade54` 和 `a0bffda`）。
只动测试基础设施（`Package.swift` + 共享辅助 + 它的调用方），产品代码零改动。
本文分三段：N47 本体（RunLoopWait 去重）、后续一（屏幕守卫）、后续二（ScratchDefaults 去重）。N46 为了不和 N45 的 `Package.swift` 改动撞车把去重留到了现在，N45 已合并，这次做掉。

## 先查 Things 怎么做的

N47 不改任何界面，所以没有新的 UI 设计要对照，也没有新截图。被搬动的那个等待，等的正是 Things 的
一条不变量：**卡片就是那一行**。`docs/things-reference/README.md` 的「Open card」表
（取自 `list-inbox.jpg`、`checklist-done-mac.png`）：

| 项 | Things | 出处 |
|---|---|---|
| 两个日期的卡片 | 高 167：顶 → 29 → 标题 → 28 → 备注 → 57 → When → 27 → Deadline → 26 → 底 | `list-inbox.jpg` |
| 清单 | 每项 27；五项时卡片 275 | `checklist-done-mac.png` |
| 卡片周围留白 | 上一行 → 卡片 44，卡片 → 下一行 59 | `list-inbox.jpg`、`checklist-done-mac.png` |

行高和卡片高在 Things 里是同一个数，`rowsSettled` 就是按这条不变量等（行视图**和单元格**都等于行高）。
这条不变量的亮/暗证据仍是 N46 留下的 `docs/things-reference/errand-cardsettle-*-light.png` / `-dark.png`；
本次一个像素都没动，所以不重复出图。另外按 N24：`swift test` 的宿主和构建出来的 `Errand.app` 外观不同，
仓库里 `AppLookTests` 会把布局用例在 Errand.app 的外观里再跑一遍，这两轮全量都包含它。

## 搬了什么

**之前**：两份字节相同的副本，88 行，md5 都是 `c42f8dd0295e408a58124625926c6d05`。

```
apps/macos/Tests/ErrandAppTests/RunLoopWait.swift
apps/macos/Tests/ErrandListTests/RunLoopWait.swift
```

**之后**：只剩一份，90 行（多的两行是 N47 的来历注释）。

```
apps/macos/Tests/Support/RunLoopWait.swift      ← 从 ErrandAppTests git mv 过来
```

`Package.swift` 里新增：

```swift
.target(name: "ErrandTestSupport", path: "Tests/Support"),
```

普通 `.target`（不是 `testTarget`），只 `import AppKit`，不依赖任何 Errand 模块。
放在 `Tests/Support` 而不是 `Sources/`，一眼看得出是测试用的；**没有任何 product 引用它**，
`scripts/build-errand-app.sh` / `build-app.sh` 都是 `swift build --product Errand`（或 `ErrandWidgetExtension`），
所以它不进 `Errand.app`。`ErrandAppTests` 和 `ErrandListTests` 的 `dependencies` 各加 `"ErrandTestSupport"`。

## 可见性：选 `public`，不用 `-enable-testing`

普通 target 要被 `@testable import`，得单独给它加 `-enable-testing`——为一个只有三个入口的辅助改编译开关，
不如直接把 API 开成 `public`，调用方一行 `import ErrandTestSupport` 就够。开成 public 的清单：

| 成员 | 为什么 |
|---|---|
| `enum RunLoopWait` | 跨模块要看得见类型本身 |
| `struct TimedOut` | 抛出去的错误类型，调用方要能 `catch as TimedOut` |
| `TimedOut.what / timeout / file / line` | 错误的内容，一并提供 |
| `TimedOut.description` | public 类型满足 public 的 `CustomStringConvertible` 要求，必须 public |
| `until` / `spin` / `rowsSettled` | 测试实际用的三个入口 |

`TimedOut` 的成员初始化器仍是 internal：仓库里没有外部构造点，不额外开 `public init`。

## 语义一字未动（逐行证明）

把新文件行首的 `public ` 去掉，再和基线 `86defef` 的旧文件比：

```
4a5,6   > // N47：以前 ErrandAppTests 和 ErrandListTests 各留一份字节相同的副本……（两行注释）
31,32c33,34   续行缩进（public 让签名长了 7 个字符，续行跟着对齐）
56c58         同上
```

除此之外零差异。N46 的三条语义原样保留：**等单元格**（行视图和每一列的单元格都要等于行高，
连着两轮不变才算稳定）、**超时抛 `RunLoopWait.TimedOut`**（不再默默返回）、**10 秒天花板**。

## 每个调用方都接上了

`grep -rl RunLoopWait Tests/` 命中的全部 26 个原调用方，按字母序插入 `import ErrandTestSupport`：

**ErrandAppTests（17 个）**：`AppCommandTests`、`BackgroundLaunchTests`、`CardLayoutTests`、
`CardSettleShotProbe`、`ContinueSearchShotProbe`、`ContinueSearchTests`、`LifecycleTests`、
`MoveMenuTests`、`NewTaskUserPathTests`、`PopoverAnchorTests`、`PrintTests`、`ProjectHeaderEditingTests`、
`ProjectHeaderTests`、`ProjectNotesTests`、`RunLoopWaitTests`、`TagEditorTests`、`ThingsLayoutTests`

**ErrandListTests（9 个）**：`AreaUpcomingTests`、`CardTagFieldTests`、`ChecklistDragTests`、
`ChecklistInteractionTests`、`CompletionDelayTests`、`ImeTypingTests`、`LeavingSectionTests`、
`NotesMarkdownEditorTests`、`PopupStackTests`

其它测试目标（Commands / CoreStore / Core / Intents / Platform / QuickFind / Sidebar / Widgets）
都不用 `RunLoopWait`，整个 `Tests/` 树 grep 过；也没有改名换姓的私有副本
（`grep 'func rowsSettled' / 'func spin(for' / 'enum RunLoopWait'` 只命中原来那两份）。
新增一个文件 `Tests/ErrandListTests/RunLoopWaitSharedTests.swift`（见下面的护栏），所以带 import 的一共 27 个。

## 前后文件清单

| | 之前 | 之后 |
|---|---|---|
| 辅助本体 | `Tests/ErrandAppTests/RunLoopWait.swift`（88 行）<br>`Tests/ErrandListTests/RunLoopWait.swift`（88 行，字节相同） | `Tests/Support/RunLoopWait.swift`（90 行，唯一一份） |
| 目标声明 | 无 | `Package.swift`：`.target(name: "ErrandTestSupport", path: "Tests/Support")` |
| 依赖 | App / List 两个测试目标各自编译自己那份 | 两个测试目标 `dependencies` 各加 `ErrandTestSupport` |
| 调用方 | 26 个文件，靠同模块直接看见 | 同样 26 个文件，各加一行 `import ErrandTestSupport` |
| 护栏 | 无 | `Tests/ErrandAppTests/RunLoopWaitTests.swift` 加一条断言；新增 `Tests/ErrandListTests/RunLoopWaitSharedTests.swift` |

合计 30 个文件，+70 / −105（净少 35 行：删掉的副本 88 行，换来的注释、import 与护栏更少）。

## 怎么证明两个目标真的用同一份

**① 先红后绿的护栏（留在仓库里）。** 两个目标各加一条断言：

```swift
XCTAssertEqual(String(reflecting: RunLoopWait.self), "ErrandTestSupport.RunLoopWait")
```

移动之前两条都红，红的信息正好指出各自在用本模块的副本：

```
ErrandAppTests.RunLoopWaitTests  … ("ErrandAppTests.RunLoopWait")  is not equal to ("ErrandTestSupport.RunLoopWait")
ErrandListTests.RunLoopWaitSharedTests … ("ErrandListTests.RunLoopWait") is not equal to ("ErrandTestSupport.RunLoopWait")
```

移动之后两条都绿。以后谁把副本放回自己的模块，同模块的同名类型会盖住导入的那个，这条断言就地失败。

**② 故意改一行，两边都看得见。** 在唯一那份 `until` 的开头插一行

```swift
throw TimedOut(what: "N47-SHARED-COPY-PROBE", timeout: timeout, file: file, line: line)
```

两个目标各挑一个用例跑，都带着这个**只存在于共享文件里**的字符串失败：

| 目标 | 用例 | 结果 |
|---|---|---|
| ErrandAppTests | `RunLoopWaitTests.testUntilReturnsAsSoonAsTheConditionHolds` | 红：`… waiting for N47-SHARED-COPY-PROBE (…/RunLoopWaitTests.swift:168)` |
| ErrandListTests | `CompletionDelayTests.testATickedRowStaysTickedForAMomentThenLeaves` | 红：`… waiting for N47-SHARED-COPY-PROBE (…/CompletionDelayTests.swift:51)` |

`git checkout -- Tests/Support/RunLoopWait.swift` 还原后，同样两个用例都绿（revert-check）。
两条报错的行号都指向 `Tests/Support/RunLoopWait.swift:35`，也就是同一份文件。

## 验证

| 项 | 结果 |
|---|---|
| `scripts/swift-test.sh` 第一轮 | 717 个用例，**0 失败**，73 跳过，178.5 秒 |
| `scripts/swift-test.sh` 第二轮 | 717 个用例，**0 失败**，73 跳过，179.0 秒 |
| `cd core && cargo test --no-fail-fast` | 63 个测试二进制，735 通过 / 0 失败 / 4 忽略 |
| `cargo clippy --all-targets -- -D warnings` | 通过，无警告 |
| `cargo fmt --check` | 通过，无输出 |
| `scripts/csharp-binding-smoke.sh` | 58 个测试全通过 |
| `scripts/app-smoke.sh` | `app smoke: ok`（临时数据目录，签名校验、写入/复开、后台启动、双库并行、窗口布局恢复都过） |

**跳过的 73 个**：12 个要求「亮屏且未锁屏」，其余是截图探针（要设各自的环境变量才跑）和
`JumpStartScreenshot`（要 `ERRAND_SCREENSHOT_DIR`）。12 个显示相关的明细：

- `ErrandAppTests.CardLayoutTests`：5 个（卡片高度与单元格同高那组）
- `ErrandListTests.ChecklistInteractionTests`：3 个（真鼠标拖拽那组）
- `ErrandAppTests.GetInfoTests.testTheKeysReachTheDialog`
- `ErrandAppTests.NewTaskUserPathTests.testNewTasksEndedBySidebarClickOrReturnKeepTheirCellsFullHeight`
- `ErrandAppTests.PopoverAnchorTests.testOnScreenTheDatePanelTouchesTheSelectedRow`
- `ErrandPlatformTests.QuickEntryLayoutTests.testPressingTheStripTracksUntilTheMouseIsReleased`

这台机器整轮都是**锁屏**状态（`CGSSessionScreenIsLocked = true`），我没有解锁，也没开系统设置、
没把任何窗口拉到前台，所以这 12 个按仓库既有的守卫正确跳过。

## 环境坑：熄屏会让 12 个用例红（既有缺口，不在本次范围）

第一次跑全量时机器是锁屏 + 熄屏（探针 `locked: true, asleep: true`），结果 12 个用例红，
全是 `rowsSettled` 超时，形状一模一样：**行视图停在 28pt，而表格给它的行已经是 215 / 242 / 296 / 350pt**。

- ErrandListTests 6 个：`CardTagFieldTests` 1 + `ChecklistInteractionTests` 5
- ErrandAppTests 3 个：`ThingsLayoutTests` 2 + `PopoverAnchorTests` 1
- 外加 `AppLookTests` 3 条连带（它把上面这些用例在 Errand.app 的外观里再跑一遍，子进程红了它就红）

**不是这次移动造成的**，两条独立证据：① 上面逐行比对说明辅助本体只差注释和缩进，这些用例所在的文件
本次也只多了一行 `import`；② 同一份代码，只把屏幕唤醒，那 4 个类 27 个用例立刻全绿，随后两轮全量 0 失败。

`caffeinate -d` 拦不住这件事：锁屏后 macOS 照样熄屏，`pmset -g assertions` 里
`PreventUserIdleDisplaySleep` 拦不住锁屏的熄屏计时（第二次全量跑到中途屏幕又睡了，红的是同一组）。
可行的办法是每 10 秒 `caffeinate -u -t 1` 声明一次用户活动把屏幕唤醒（不解锁、不动前台窗口）：
两轮全量各 21 次采样，全程 `asleep: false`，两轮都 0 失败。

顺带发现的缺口：有守卫的用例（`CardLayoutTests`、鼠标跟踪那组、`GetInfoTests` 等 12 个）熄屏时**正确跳过**，
但上面红的这几个等行高的用例没有 `requireAwakeDisplay` 守卫（`ThingsLayoutTests` 只设了 `reduceMotion`，
在熄屏下仍等不到行视图）。建议后续给它们补同样的守卫，本次按范围只记录不改。

## 顺带发现的另一处重复 → 见下面的「后续二」

`ScratchDefaults.swift` 在三个测试目标里各有一个路径（md5 都是 `4943b2ddc0666bcf774eed947752124c`）。
第一轮只记录没动；协调者随后要求做掉，见「后续二」。**更正**：那三个路径其实是一份实体加两个符号链接，
不是三份会各自漂移的副本，第一轮报告里「三份副本」的说法不准确。

---

# 后续一：屏幕不可用时**跳过**，而不是失败（提交 `15ade54`）

## 复用的守卫

原来这段检查在六个测试文件里各抄了一份（`CardLayoutTests`、`ChecklistInteractionTests` 各一个私有
`requireAwakeDisplay()`，`NewTaskUserPathTests`、`GetInfoTests`、`PopoverAnchorTests`、
`QuickEntryLayoutTests` 各一段内联）。判据一直是同两个标记，现在收进 `ErrandTestSupport`
（`Tests/Support/DisplayGuard.swift`）：

```swift
public enum DisplayGuard {
    public static var isAvailable: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        let locked = (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
        return !locked && CGDisplayIsAsleep(CGMainDisplayID()) == 0
    }
}

public func requireAwakeDisplay(_ reason: String = "window animations do not run otherwise",
                                file: StaticString = #filePath, line: UInt = #line) throws {
    try XCTSkipIf(!DisplayGuard.isAvailable, "needs an awake, unlocked display: \(reason)",
                  file: file, line: line)
}
```

两个标记都要看：锁屏时屏幕可能还亮着，熄屏时也可能没锁屏。契约和原来的鼠标用例完全一样——
`XCTSkipIf` 抛出 `XCTSkip`，用例报告成 **skipped**，不是失败，也没有放宽任何断言。
做成自由函数是为了让原来的调用点 `try requireAwakeDisplay()` 一字不动地继续用。
普通 target 能 `import XCTest`（先试构建验证过），所以守卫和 `ScratchDefaults` 都放得进来。

## 加守卫的判据

**加**：等展开/收起动画到位之后再量（`RunLoopWait.rowsSettled`，且没有 `try?` 退路）、
需要窗口成为 key、真鼠标跟踪。这三件事在锁屏/熄屏时 AppKit 根本不做。

**不加**：纯几何换算（`convertToScreen`、`rect(ofRow:)` 这类不依赖动画的量）以及已经带
`try?` + `reloadData()` 退路的路径（例如 `CardTagFieldTests.click()`，注释里写明锁屏时重载一次按模型取行高）。
它们在熄屏下照样成立——熄屏全量 0 失败就是证据，没有必要把它们也跳掉。
扫过的范围：整个 `Tests/` 树里的 `rowsSettled` / `expandCard` / `collapseCard` / `convertToScreen` /
`isKeyWindow` / `NSEvent.mouseEvent` 调用点。

## 覆盖到的每一个用例

| 文件 | 守卫放在哪 | 覆盖用例 | 改动前熄屏时 |
|---|---|---|---|
| `ErrandListTests/ChecklistInteractionTests` | 夹具 `openCard()` | 8（全部，含原来就有守卫的 3 个鼠标用例） | 5 红 + 3 跳过 |
| `ErrandAppTests/ThingsLayoutTests` | `testTheOpenCard`、`testTheOpenCardMakesRoomAroundIt`、`testTheChecklistInTheCard` | 3 | 2 红 + 1 侥幸通过 |
| `ErrandAppTests/PopoverAnchorTests` | 夹具 `settleExpansion()` + 原来的屏幕上那条 | 3 | 1 红 + 1 侥幸通过 + 1 跳过 |
| `ErrandListTests/CardTagFieldTests` | `testTheTagIconTurnsIntoAnInlineFieldWithADropdownInsteadOfAPopover` | 1 | 红 |
| `ErrandAppTests/TagEditorTests` | `testApplyingATagInTheEditorShowsItInTheOpenCardRightAway` | 1 | 侥幸通过 |
| `ErrandAppTests/CardSettleShotProbe` | 探针入口（环境变量门控之后） | 1 | 开了环境变量才跑，会红 |
| `ErrandAppTests/CardLayoutTests` | 原有 5 个调用点不动，删掉私有副本 | 5 | 已跳过 |
| `ErrandAppTests/NewTaskUserPathTests` | 内联换成共享调用 | 1 | 已跳过 |
| `ErrandAppTests/GetInfoTests` | 内联换成共享调用（`no window becomes key otherwise`） | 1 | 已跳过 |
| `ErrandPlatformTests/QuickEntryLayoutTests` | 内联换成共享调用（`mouse tracking…`） | 1 | 已跳过 |

新加守卫的一共 12 个用例：其中 9 个原来熄屏必红，3 个是同一依赖下侥幸通过的（`ThingsLayoutTests`
的 `MakesRoomAroundIt`、`PopoverAnchorTests` 的 `testReminderOnTheOpenCard…`、`TagEditorTests` 那条），
一并钉住，免得换台机器或负载一变又变成偶发。`AppLookTests` 那 3 条连带失败也随之消失：
子套件里的用例跳过时 XCTest 仍报 `Test Suite 'X' passed`，`AppLookTests` 的「每一类都真的跑了」照样成立。

## 证据

| 条件 | 结果 |
|---|---|
| 熄屏，改动前 | 12 个用例红（9 个直接 + `AppLookTests` 3 条连带），全是 `rowsSettled` 超时：行视图 28pt、行 215/242/296/350pt |
| 熄屏，改动后 | **717 用例 0 失败，79 跳过**，164.5 秒；显示相关跳过从 12 条增到 24 条 |
| revert-check（熄屏） | 去掉 `CardTagFieldTests` 与 `ThingsLayoutTests` 的守卫 → 两个用例立刻红（同样的 28pt vs 215/242pt）；`git checkout` 还原 → 两个都 skipped |
| 亮屏 + 守卫临时短路（不提交） | 那 12 个用例**全部照跑**：12 executed / 0 failures / 0 skipped |
| 亮屏 + 守卫还原（同样屏幕状态） | 同样 12 个用例**全部 skipped**：12 executed / 12 skipped / 0 failures |

这台机器整轮都是锁屏状态，我没有解锁，所以谓词（未锁屏 **且** 未熄屏）在亮屏时仍然为假——
和原来的鼠标用例一样。要证明「屏幕可用时它们照跑、断言没被放宽」，用的是上面那对实验：
把 `DisplayGuard.isAvailable` 临时改成 `return true`（一次性本地改动，`git checkout` 还原，没有提交），
同样 12 个用例在亮屏下全部执行并通过；还原后同样的屏幕状态下全部跳过。
守卫只决定「跳过还是跑」，一个断言都没动。

守卫本身也有测试（`Tests/ErrandAppTests/DisplayGuardTests.swift`，三条，两种屏幕状态下都跑）：

- `testIsAvailableIsExactlyAwakeAndUnlocked`：独立算一遍两个系统标记，和 `DisplayGuard.isAvailable` 比对；
- `testRequireAwakeDisplaySkipsExactlyWhenTheDisplayIsUnavailable`：不可用时抛的必须是 `XCTSkip`（不是别的错），可用时正常返回；
- `testTheSkipCarriesTheReason`：跳过信息里带着 `needs an awake, unlocked display` 和调用方给的原因。

---

# 后续二：ScratchDefaults 收进 ErrandTestSupport（提交 `a0bffda`）

## 先确认是不是真的三份

```
Tests/ErrandAppTests/ScratchDefaults.swift     -> ../ErrandSidebarTests/ScratchDefaults.swift  (符号链接)
Tests/ErrandPlatformTests/ScratchDefaults.swift -> ../ErrandSidebarTests/ScratchDefaults.swift  (符号链接)
Tests/ErrandSidebarTests/ScratchDefaults.swift  (实体，47 行)
```

md5 都是 `4943b2ddc0666bcf774eed947752124c`，**没有漂移**：一份实体加两个符号链接，
所以不需要「reconcile 出一个正确版本」。问题在于同一份源码被编进三个测试目标，
而且靠符号链接维持，跨平台的 checkout 或打包容易踩空。

## 做了什么

- `git mv Tests/ErrandSidebarTests/ScratchDefaults.swift Tests/Support/ScratchDefaults.swift`，
  两个符号链接 `git rm`。三个旧路径都没了。
- 可见性同 `RunLoopWait` 的做法：`extension XCTestCase` → `public extension XCTestCase`
  （public extension 里的成员默认 public），`MemoryDefaults` 仍是文件内 `private`。
- `Package.swift`：`ErrandPlatformTests`、`ErrandSidebarTests` 的 `dependencies` 各加 `ErrandTestSupport`
  （`ErrandAppTests` 在 N47 已经加过）。
- 调用方：`grep -rl scratchDefaults Tests/` 共 131 个文件，其中 **113 个补上 `import ErrandTestSupport`**，
  17 个在 N47 已经有了，剩下 1 个是搬进 Support 的它自己。按字母序插进各自的 import 块。
  分布：`ErrandAppTests` 124、`ErrandSidebarTests` 6（含 `ScratchDefaultsTests`）、`ErrandPlatformTests` 1。
- 行为零改动：去掉 `public`、去掉新注释后与旧文件逐行相同，`MemoryDefaults` 的每个 override 一字未动。

---

# 两个后续做完后的整体验证

| 项 | 结果 |
|---|---|
| `scripts/swift-test.sh`（亮屏，`caffeinate -u` 每 10 秒唤醒） | **720 用例，0 失败，79 跳过**，178.6 秒；21 次采样全程 `asleep: false` |
| `scripts/swift-test.sh`（熄屏，锁屏自然熄屏后跑） | **720 用例，0 失败，79 跳过**，156.5 秒；跑前跑后都是 `locked: true, asleep: true` |
| `cd core && cargo test --no-fail-fast` | 63 个测试二进制，735 通过 / 0 失败 / 4 忽略 |
| `cargo clippy --all-targets -- -D warnings` | 通过，无警告 |
| `cargo fmt --check` | 通过，无输出 |
| `scripts/csharp-binding-smoke.sh` | 58 个测试全通过 |
| `scripts/app-smoke.sh` | `app smoke: ok`（临时数据目录，不碰用户库） |

用例数从 717 变成 720：新增 `DisplayGuardTests` 三条。跳过 79 个，两种屏幕状态下都是同一批：
**24 个显示相关**（守卫覆盖的用例，机器整轮锁屏，所以亮屏时也跳过——和原来的鼠标用例同一契约）、
64 个截图探针（要设各自的环境变量）、1 个 `JumpStartScreenshot`（要 `ERRAND_SCREENSHOT_DIR`）。
本轮之前同样条件是 73 跳过 + 12 红；现在是 79 跳过 + 0 红。

三轮更早的全量（`ScratchDefaults` 搬完、`DisplayGuardTests` 还没加时）也都是 717 / 0 失败 / 79 跳过：
亮屏 177.0 秒、亮屏 168.0 秒、熄屏 160.8 秒。

## 本轮改动清单（两个后续）

| | 之前 | 之后 |
|---|---|---|
| 屏幕守卫 | 6 个测试文件各一份（2 个私有方法 + 4 段内联） | `Tests/Support/DisplayGuard.swift` 一份，10 个文件共用 |
| 守卫覆盖 | 12 个用例（都是鼠标 / key window / 卡片动画那几类） | 24 个用例（新加 12 个，见后续一的表） |
| 守卫自身的测试 | 无 | `Tests/ErrandAppTests/DisplayGuardTests.swift`（3 条） |
| `ScratchDefaults` | `ErrandSidebarTests` 一份实体 + 2 个符号链接，编进 3 个测试目标 | `Tests/Support/ScratchDefaults.swift` 一份，3 个目标依赖同一模块 |
| 依赖 `ErrandTestSupport` 的测试目标 | 2（App、List） | 4（App、List、Platform、Sidebar） |
| `import ErrandTestSupport` 的文件 | 27 | 143（本轮 +116：守卫接线 2 + `scratchDefaults` 调用方 113 + `DisplayGuardTests` 1；分布 App 126 / List 10 / Platform 2 / Sidebar 5） |

整个 N47（含本体与两个后续）：`86defef..a0bffda`，151 个文件，+472 / −142。
