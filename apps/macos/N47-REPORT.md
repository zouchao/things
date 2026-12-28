# N47：RunLoopWait 去重 —— 收进一个共享的测试支持目标

分支 `w-n47`，基线 main `86defef`。只动测试基础设施（`Package.swift` + 共享辅助 + 它的调用方），
产品代码零改动。N46 为了不和 N45 的 `Package.swift` 改动撞车把去重留到了现在，N45 已合并，这次做掉。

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

## 顺带发现的另一处重复（按要求只记录，不扩范围）

`ScratchDefaults.swift` 有**三份字节相同**的副本（47 行，md5 `4943b2ddc0666bcf774eed947752124c`）：

```
apps/macos/Tests/ErrandAppTests/ScratchDefaults.swift
apps/macos/Tests/ErrandPlatformTests/ScratchDefaults.swift
apps/macos/Tests/ErrandSidebarTests/ScratchDefaults.swift
```

它同样只依赖 Foundation/AppKit，适合照本次的做法收进 `ErrandTestSupport`（三个测试目标各加一条依赖）。
本次没动：它不在 N47 的范围里，而且会再牵动三个测试目标。
