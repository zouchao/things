# K5：清理无用代码，测试更快、不卡住

分支 `w-k5`，从 main（K1–K4 已合并，`b6dde91`）开出。只改测试、脚本和没人用的代码，应用行为不变。

## 1. 先量：之前花在哪里

本机（M 系列，屏幕亮着、没锁）。`swift test` 各跑 5 次，每次都用外层 `timeout 900` 兜底。

| 阶段 | 之前 | 说明 |
|---|---|---|
| `cargo test --no-fail-fast`（冷 / 热） | 55 s / 7 s | 425 条通过，3 条 ignored；热跑时最慢的测试文件 1.7 s，没有问题 |
| `scripts/build-xcframework.sh`（冷 / 热） | 55 s / 4 s | 热跑时核心没变，但脚本每次都先删掉再重写 `Generated/` |
| `swift build --build-tests`，紧接着热跑的 build-xcframework 之后 | **14 s** | 头文件和 modulemap 的修改时间变了，SwiftPM 把所有模块重编一遍。不跑脚本时只要 1.2 s |
| `swift test` 全部（5 次） | 58 / 49 / 49 / 50 / 49 s | 第 1 次含构建。787 条，767 通过，20 跳过（全是截图探针），0 失败 |
| 其中 XCTest 自己报的时间（8 个测试包合计） | 48.5 / 46.4 / 46.6 / 48.0 / 46.5 s | DaybookAppTests 约 32.5 s，DaybookListTests 约 13 s，其余 6 个包合计不到 2 s |
| `scripts/csharp-binding-smoke.sh`（冷 / 热） | 1 分 56 s / 12 s | 38/38 通过；冷跑时间都花在 dotnet 和 cdylib 的首次构建上 |
| `scripts/app-smoke.sh`，跑在 debug 的 swift test 之后 | **3 分 12 s** | 见下面第 2 条 |

5 次里**没有一次卡住**，每个测试的用时在 5 次之间几乎一样（波动不到 0.2 s）。所以「有时候卡顿」不是某个测试随机挂住，是下面这几件事叠在一起：

1. **每跑一次 build-xcframework，Swift 就全部重编一遍（约 14 s）**。脚本无论核心有没有变，都 `rm -rf` 掉 `Generated/` 再重写。
2. **debug 和 release 来回切换**。`app-smoke.sh` → `build-daybook-app.sh` 用 release 的核心覆盖同一个 `Generated/`，下一次 `swift test` 又用 debug 的覆盖回来。每切一次，两边的构建记录都失效：release 那边重编一次要 3 分钟，debug 那边要 8–15 s。按「cargo test → swift test → app-smoke → 再 swift test」的顺序跑一遍，大半时间花在这种重复编译上，看起来就像卡住了。
3. **固定时长的等待**。很多界面测试在每一步后面都固定睡 0.3–0.6 s，等 0.18 s 的展开动画走完。CardLayoutTests 一共 9.2 s，最慢的那条 4.8 s。
4. **有可能真的永远卡住的地方**（这 5 次没撞上，但没有上限）：
   - `CLIClientForTesting.send` 用阻塞的 `read` 读 socket，服务端不回话就一直等下去。我写了一个只监听、不回话的服务端来验证：旧代码一直等，直到外层 20 秒的 `timeout` 把它杀掉。
   - `swift test` 本身没有单个测试的超时，SwiftPM 也没有对应的选项。
5. **`swift test --parallel` 下有 4 条测试崩溃**：`TagShortcutRoutingTests` 的 4 条单独跑时 `NSApp` 是 nil（前面没有别的测试创建过 NSApplication），`CommandRouter.responder` 的默认实现 `NSApp.keyWindow` 隐式解包崩溃。串行跑时之前的测试已经建好了 `NSApp`，所以一直没被发现。

我还排查过这些，都不是问题：所有的 `expectation` 都有超时（2–5 s）；`RunLoop.run(until:)` 的循环都有截止时间；通知权限、`SMAppService` 都用替身；测试库都在内存里；`LibraryLock` 的测试用的是 SIGKILL，子进程最多等 60 s 也会被杀；`NSAlert.runModal()` 在测试进程里约 4 s 后自己返回，不会一直等。

### 最慢的 15 条（之前，5 次平均）

| 用时 | 测试 |
|---|---|
| 4.82 s | CardLayoutTests.testWhileEditingTagsInTheCardTheCellStaysAsTallAsItsRow |
| 3.24 s | NewTaskUserPathTests.testNewTasksEndedBySidebarClickOrReturnKeepTheirCellsFullHeight |
| 2.00 s | CardLayoutTests.testExpandCollapseAndExpandAgainKeepCellsTheSizeOfTheirRows |
| 0.82 s | CardLayoutTests.testACardWithTagsIsAsTallAsItsRowAndShowsThePills |
| 0.81 s | PopoverAnchorTests.testTheSelectedRowIsScrolledIntoViewFirst |
| 0.78 s | CardLayoutTests.testTheCardsTitleNotesAndChecklistAreInsideTheVisibleRow |
| 0.78 s | CardLayoutTests.testAnExpandedCardIsExactlyAsTallAsItsRow |
| 0.77 s | ReminderWiringTests.testStopDuringAnInFlightReconcileEndsIt |
| 0.66 s | PopoverAnchorTests.testOnScreenTheDatePanelTouchesTheSelectedRow |
| 0.62 s | TagEditorTests.testApplyingATagInTheEditorShowsItInTheOpenCardRightAway |
| 0.62 s | PopoverAnchorTests.testReminderOnTheOpenCardEditsTheCardsDateField |
| 0.61 s | MoveMenuTests.testTheMovedOutBarGoesAwayOnOKOnTheNextActionAndByItself |
| 0.59 s | PopoverAnchorTests.testTheCardDateIconsTurnIntoFieldsAndTheDropdownHangsBelowThem |
| 0.58 s | ImeTypingTests.testEscapeAfterCancellingACompositionDropsTheEmptyNewTask |
| 0.57 s | ImeTypingTests.testReturnAfterCancellingACompositionDropsTheEmptyNewTask |

## 2. 修了什么

| 提交 | 改动 |
|---|---|
| `777a150` | `CommandRouter.responder` 的默认实现改成 `NSApp?.keyWindow?.firstResponder`：还没有 NSApplication 时当作没有响应者。应用里 `NSApp` 总是有的，行为不变。**先红**：在 `--parallel` 下、或者用 `xctest -XCTest DaybookCommandsTests.TagShortcutRoutingTests/<名字>` 单独跑，4 条都崩溃（signal 5）；**后绿**：4 条单独跑都通过 |
| `d633719` | `build-xcframework.sh`：先在临时目录里生成，debug 和 release 各在 `Generated/.cache/<profile>-<mode>/` 里留一份。和缓存一样就不动缓存；和 `Generated/` 一样就什么都不换，打印 `up to date`。不一样时用 `cp -p` 从缓存恢复，带着原来的修改时间，SwiftPM 各个配置自己的构建记录能认出来。核心改了照样重新生成（我在生成的 Swift 文件末尾加了一行来验证，脚本会换回正确的内容） |
| `354bd18` | 测试里的固定等待改成按条件等，都带截止时间。新文件 `Tests/DaybookAppTests/RunLoopWait.swift` 和 `Tests/DaybookListTests/RunLoopWait.swift`（两个测试包各一份，内容一样）：`until(timeout:)` 和 `rowsSettled(table)`。后者等每个看得见的行视图都和表格给它的行一样高，并且连着两轮不再变化；上限 2 s。改到的地方：CardLayoutTests（0.6 s × 9 处）、NewTaskUserPathTests（等自动保存入库、等收起动画走完）、PopoverAnchorTests、TagEditorTests、MoveMenuTests（等提示条消失、等光标进入卡片）、CardTagFieldTests、AppCommandTests（等到 DayClock 的第一次 tick）、ProjectNotesTests（等外部的修改显示出来、等备注变高）。**有意没改的**：ImeTypingTests 和 NotesMarkdownEditorTests 里「等过自动保存的时间，确认什么都没存」的 0.15–0.25 s。这种是反向检查，按条件等测不出来 |
| `fd4a1b1` | 测试用的 CLI 客户端给 socket 设 `SO_RCVTIMEO` / `SO_SNDTIMEO` 5 s。**先红**：用不回话的服务端验证，旧代码一直等，被外层 20 s 的 `timeout` 杀掉；**后绿**：5.0 s 后返回 |
| `4613fc6` | 新增 `scripts/swift-test.sh`：先跑 build-xcframework（核心没变时什么都不换），再跑 `swift test "$@"`，整轮最多 600 s（可以用 `SWIFT_TEST_TIMEOUT` 改）。超时后停掉 swift test 和它启动的 xctest，并从还在跑的 xctest 的参数里取出卡住的是哪一条测试（swift test 的输出有缓冲，日志里不一定有最后一个 started）。只用系统自带的工具，没有用 `timeout(1)`，它不是 macOS 自带的。**先红**：临时加一条死循环的测试，`SWIFT_TEST_TIMEOUT=30`，脚本 39 s 后退出，退出码 124，打印 `Running: -XCTest DaybookSidebarTests.ZZHang/testHangsForever`，之后 `pgrep` 查不到残留的 xctest。那条测试已删掉 |

**还原检查**（等待方式改了以后，测试还能不能抓住原来的问题）：把 `TaskTableRowView.fitCells()` 改成直接 return，也就是撤掉「单元格始终和行一样高」的修复：

- 新的 `rowsSettled`：CardLayoutTests 5 条里有 4 条变红；
- 原来固定睡 0.6 s 的版本：同样是这 4 条红，`testACardWithTags…` 和 `NewTaskUserPathTests` 原来就不红。

可见灵敏度没有降低。还原后又全部变绿。另外试过撤掉 `noteExpansionChanged` 里「先重载再动画」的顺序：新旧两种等待方式下都不红，因为现在真正兜底的是 `fitCells()`。这是原来就有的情况，不是这次改出来的。

## 3. 之后

| 阶段 | 之前 | 之后 |
|---|---|---|
| `scripts/build-xcframework.sh` 热跑，接着 `swift build --build-tests` | 4 s + **14 s** | 4 s（`up to date`）+ **1.0 s** |
| release ↔ debug 来回切换后的 `swift build --build-tests` | 8–15 s，重编所有模块 | 约 3 s，只重新链接 |
| `swift test`，5 次墙钟时间 | 58 / 49 / 49 / 50 / 49 s | 70¹ / 47 / 45 / 44 / 45 s |
| 其中 XCTest 自己报的时间 | 48.5 / 46.4 / 46.6 / 48.0 / 46.5 s | 36.6 / 36.4 / 36.2 / 36.4 / 36.5 s |
| DaybookAppTests | 约 32.5 s | 约 22.3 s |
| CardLayoutTests | 9.2 s | 2.7 s（3.7 s 里含窗口第一次绘制的约 0.9 s） |
| `scripts/app-smoke.sh`，跑在 debug 测试之后 | 3 分 12 s | 32 s（再跑一次 8.7 s） |
| `swift test --parallel`（可选） | 4 条崩溃 | 3 次：19–31 s，其中 1 次 `CardTagFieldTests` 的下拉位置差 9 pt（并行跑时 7 个进程抢同一块屏幕）。**并行不作为门槛**，平时用串行 |

¹ 「之后」的 5 次都是用 `scripts/swift-test.sh` 跑的，每次都包括 build-xcframework 的检查（约 4 s），比「之前」直接跑 `swift test` 多一步。第 1 次的 70 s 是因为前一步改了 Rust 源码，核心和 Swift 都要重新构建。debug 的 `.a` 重编后不是逐字节相同，所以只要碰过 Rust 源码，就会真的重编一次，这是对的。

每次都是 787 条：767 通过、20 跳过、0 失败。跳过的都是截图探针，要设对应的 `DAYBOOK_*_SHOTS` 环境变量才跑：AllProjects、AnchoredPopover、Areas、CardDateInline、CardTagsInline、CardTags、Checklist、Dates、Group、JumpStartScreenshot、ListIcons、MoveMenu、NotesMarkdown、Reminder、Repeat、Sidebar、SlimMode、TagBar、ThingsRow、ThingsSymbol。这几次屏幕都亮着，CardLayout、NewTaskUserPath、PopoverAnchor 的屏幕测试都真跑了，没有跳过。锁屏时它们仍会按设计跳过，跳过前只做一次 `CGSessionCopyCurrentDictionary` 检查，不等待。

## 4. 删掉的无用代码

工具：`cargo clippy --all-targets -- -D warnings`（核心没有 dead_code 警告，也没有 `allow(dead_code)`）；Swift 编译警告；一个按名字统计引用次数的脚本（只在定义处出现过一次的符号，再逐个人工确认）；新增的 `scripts/unused-l10n-keys.py`。本机没有 periphery，按要求没装。

**文案（`e87669f`）**，zh-Hans 和 en 各删 27 个，两边的键仍然一致（`scripts/unused-l10n-keys.py --check` 退出码 0）：

- `project.more`：I4 去掉的项目 ··· 按钮；
- `quick_add.preview.list`、`quickfind.filtered_title`、`restore.choose_project`、`row.deadline`；
- 旧重复编辑器留下的：`repeat.done`、`repeat.every_month` / `every_n_month` / `every_n_week` / `every_n_year` / `every_week` / `every_year`（现在用的是 `repeat.summary.*`，只剩 `every_day`、`every_n_day` 还在用）、`repeat.last_weekday`、`repeat.lead_days`（现在用的是 `repeat.lead_days_label`）、`repeat.mode.after_completion` / `schedule`、`repeat.nth_option`、`repeat.nth_weekday`、`repeat.on`、`repeat.on_month_day`、`repeat.on_weekdays`、`repeat.ordinal.-1…5`（现在用的是 `repeat.ordinal_word.*`）。

脚本能识别拼出来的键：`"前缀.\(x)"`、`"前缀." + x`、`"\(base)_后缀"`。比如 `date_field.date_title_this_year` 是拼出来的，脚本不会误报。

**Swift（`8ce5df4`）**：

- `StoreTaskListView`：B3 的 SwiftUI 包装，应用和演示都不用；
- `TaskCellView.iconButton(_:)`：被 `anchorView(for:)` 取代了；
- `CardTagField` 下拉框的 `highlightedItem`；
- `RepeatWeekday.weekdayKey`；
- 「所有项目」列表的 `openSelected()`；
- `QuickAddCoordinator.offerFirstRecording(record:)`：`DaybookApplication.applicationDidBecomeActive` 用自己的表单流程做这件事。

**测试（`e4cf6c2`）**：`QuickAddFieldEditorTests` 里一行调试用的 `print`（每次都往日志里打一大段 NSTextView 描述）；`ListIconsShotProbe` 里没用到的 `talk`（唯一一条编译警告）。

**看过但保留的**：

- NSPopover 路径：快速查找、移动、重复、标签编辑和快速添加的目标菜单还在用它。日期类已经走 DatePanel，`present(…)` 里对应的分支早就分开了，没有死分支。K2 已经删掉了 ReminderPicker。
- FFI 的 `highlight_ranges` 和 `DaybookCore.snapshot_if_due`：Swift 和 C# 都没调用，但 `daybook-ffi/tests` 在测它们，算是绑定层对外的接口。按「没人调用才删」的要求保留了。我试过删掉，`ffi_organize` 和 `ffi_domain` 编译失败。
- C# 的 `ErrorText`：测试在用。
- `tableViewColumnDidResize`、`windowShouldClose`、`popoverDidClose` 等：都是代理方法或 override，由 AppKit 调用。
- 旧报告文件：按要求保留。

## 5. 验证

- `cd core && cargo test --no-fail-fast`：425 通过，0 失败，3 ignored；`cargo clippy --all-targets -- -D warnings` 通过；`cargo fmt --check` 通过。
- `scripts/build-xcframework.sh && cd apps/macos && swift test`：「之后」跑了 5 次（用 `scripts/swift-test.sh`），还有删代码之后单独跑的一次和中途跑的一次，全部是 787 条、0 失败、20 个截图探针跳过。
- `scripts/csharp-binding-smoke.sh`：38/38 通过（两次）。
- `scripts/app-smoke.sh`：两次都是 `app smoke: ok`。全程用临时数据目录、`open -g -n`，没有碰 `~/Applications/Daybook.app`，也没有碰用户数据。
- 截图：`docs/things-reference/daybook-cleanup-card-light.png` 和 `daybook-cleanup-card-dark.png`，用 `DAYBOOK_ROW_SHOTS` 探针截的，展开的卡片和改动之前一样。这次没有改界面。

## 6. 以后怎么跑

- 平时：`scripts/swift-test.sh`，或 `scripts/swift-test.sh --filter X`。核心没变时不会重编 Swift，某个测试卡住时最多等 10 分钟，并说出是哪一条。
- 想更快可以试 `swift test --parallel`（约 20–30 s），但界面测试在并行下偶尔会因为抢屏幕而失败，所以不作为合并门槛。
- 加新的界面测试时，用 `RunLoopWait.until { 条件 }` 或 `RunLoopWait.rowsSettled(table)`，不要固定睡。只有「等一段时间、确认什么都没发生」这种反向检查才需要固定等待。
