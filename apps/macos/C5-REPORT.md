# C5 报告：应用常驻、菜单栏图标、单实例、快速添加丢弃，以及三条 M2 命令

分支 `w-c5-lifecycle`，从 main `677e676`（C1–C4 已合并）分出，途中两次合并 main（`4e258ca`、`7499509`，以及 `0ae0f19`、`74e01e6`），未变基，未推送，未合并进 main。
Apple M5 Pro，macOS 27.2.1（arm64），Swift 6.4.4，cargo 1.95.0。

| 提交 | 内容 |
|---|---|
| `8dabb86` | FFI：`start_ipc_observed`（socket 处理完请求后回调界面层）与 `send_ipc`（第二个实例用的客户端，连不上返回 `not_running`） |
| `e3bcb11` | 合并 main（协调者通知的 `0ae0f19` 快速添加字段编辑器修复、`74e01e6` 构建目录不进 Spotlight；此前已快进到 `7499509`） |
| `4292a0e` | 快速添加面板右下角的「丢弃」按钮 |
| `5964c0f` | 平台层：`LibraryLock`（flock）、`StatusItemHosting` / `LoginItemControlling` 协议与系统实现、`HotKeyBinding` 按绑定分开存并支持默认键、每个全局热键自己的 ID |
| `979e227` | 应用：关窗口不退出、重新打开同一窗口、⌘Q 关闭顺序、单实例交接、菜单栏图标与菜单、设置里的菜单栏开关与开机时启动；自动填充的解析器与第二个热键 |
| `e6ec716` | `edit.copy`、`todo.move_copied_here`、`quick_add.autofill` 三条命令接上，加进 `DELIVERED_EARLY`，`catalog.json` 重新生成；Info.plist 加 `NSAppleEventsUsageDescription` |
| `1c01a6a` | 冒烟脚本：同库第二个实例退出、另一个库并排运行 |
| （本提交） | 本报告 |

测试先行：每一项先写测试、跑一次看它失败（编译失败或断言失败），再实现。有一处例外：`Autofill.swift` 是在它的测试之前写的。我补救的办法是写好 `AutofillTests` 后把源文件临时移走跑一次（编译失败、找不到类型），再放回来；另外对自动填充的接线做了变异检查（§5）。

## 1. 测试汇总

```
$ cd core && cargo test --no-fail-fast
37 个测试二进制，通过 345，失败 0，忽略 3（原有的基准与崩溃注入测试）
  C5 新增：ffi_entry.rs::observed_ipc_server_reports_outcomes_and_send_ipc_talks_to_it
$ cargo clippy --all-targets -- -D warnings     → 无警告
$ cargo fmt --all --check                       → 无差异

$ scripts/build-xcframework.sh && cd apps/macos && swift test
DaybookSidebarTests 19 · DaybookQuickFindTests 16 · DaybookPlatformTests 85 · DaybookListTests 84
DaybookCoreTests 2 · DaybookCoreStoreTests 67 · DaybookCommandsTests 41 · DaybookAppTests 83
合计 397，失败 0，跳过 0（这次屏幕没锁，NewTaskUserPathTests 正常运行；锁屏时它会按设计跳过）
  C5 新增：LibraryLockTests 4 · AutofillTests 6 · HotKeyBindingTests +4 · QuickAddPanelControllerTests +5
          QuickAddFieldEditorTests +2 · KeyDispatcherTests +2 · LifecycleTests 8 · StatusMenuTests 8
          CopyMoveAutofillTests 11

$ scripts/csharp-binding-smoke.sh
Total tests: 29, Passed: 29

$ scripts/app-smoke.sh
23 个 smoke ok；第二个实例（同一数据目录）交接后退出，第一个仍在运行；另一个数据目录的实例并排运行；app smoke: ok
全程用 mktemp 的临时目录和 open -g -n --env DAYBOOK_DATA_DIR=…，不碰 ~/Applications/Daybook.app 和正式数据；
没有发 Apple Event、没有请求通知权限、没有注册登录项。跑完没有残留进程。
```

C4 报告里提到的 `WindowFrameTests.testRestoringAWideWindowIsNotNarrowedByTheListCap` 已在 main 的 `b2c061c` 修好，这次通过。

## 2. 按 requirements §2.3a 每一条的证据

| §2.3a 条目 | 怎么做的 | 证据 |
|---|---|---|
| **关闭窗口不退出**：关掉最后一个主窗口时应用留在后台 | `applicationShouldTerminateAfterLastWindowClosed` 返回 false；`windowShouldClose` 先提交卡片草稿，再 `orderOut` 并返回 false。窗口只是隐藏，控制器、列表和侧边栏的订阅都保留（原来的 `windowWillClose` 会断开订阅，重新打开时内容就过期了） | `LifecycleTests.testClosingTheLastWindowKeepsTheAppAndItsServicesRunning`：关窗后窗口不可见、`app.main` 还是同一个控制器、`terminate` 没被调用、隐藏的列表照样跟着数据源 |
| ……全局快速添加、CLI、DayClock 跨日和提醒对账照常工作 | 关窗不碰这些服务，只有 ⌘Q 才停 | 同一个测试：DayClock 在运行、CLI socket 在、全局热键仍注册着，按一下就打开面板；关窗后新设的提醒照样交给（假的）通知中心。这正是协调者转来的用户报告：「关了窗口应用就退出，热键和提醒对账都停了」 |
| 点 Dock 图标或菜单栏图标重新打开主窗口 | `applicationShouldHandleReopen` → `showMainWindow()`（`makeKeyAndOrderFront` + 激活）；菜单栏「打开 Daybook」走同一个函数 | `testReopenShowsTheSameWindowAndActivates`（同一个控制器、可见、激活一次）；`testStatusMenuOpensTheWindowAndQuickAddThroughTheSamePaths`；窗口尺寸隐藏前后不变：`testTheWindowFrameSurvivesHideAndShow`。**真实 Dock 点击要人工验证（§6）** |
| ⌘Q 才退出 | `applicationWillTerminate` → `shutdown()`，顺序：提交草稿 → 停 DayClock → 停提醒 → 注销两个全局热键 → 拿掉菜单栏图标 → 移除按键监视器 → 停 CLI socket（删文件）→ 关库 → 放开锁。只执行一次 | `testQuitStopsRemindersBeforeClosingTheStoreAndRemovesTheSocket`：提醒和 socket 都在关库之前停；协调器已释放，之后不会再对账；socket 文件已删；锁能被重新拿到；第二次调用什么都不做 |
| **菜单栏图标**：常驻 `NSStatusItem`，菜单含快速添加、打开 Daybook、今天的未完成数、提醒覆盖状态、偏好设置、退出 | `SystemStatusItem`：模板 SF Symbol `checkmark.circle`，读屏标签和工具提示是「Daybook」。`StatusMenuController`：快速添加（和热键同一个 `QuickAddCoordinator.show()`）、打开 Daybook、一行置灰的「今天 N 项未完成」（订阅数据源的变更通知，不轮询；数字和侧边栏「今天」一样来自核心的 sidebar 计数）、只在 `uncovered > 0` 时出现的「N 个提醒未能交给系统」（点了打开设置 › 提醒）、偏好设置…、退出 Daybook | `StatusMenuTests` 8 个：菜单项与顺序、中英文、今天的数随新建 / 完成 / 撤销变化（收件箱里的不算）、停止后不再跟随、提醒行的显隐和点击、每项的动作；`LifecycleTests.testStatusMenuOpensTheWindowAndQuickAddThroughTheSamePaths`。**浅色 / 深色菜单栏下的样子要人工看（§6）** |
| 设置里可关闭图标；关闭图标后关窗口仍不退出 | 设置 › 常规「在菜单栏显示图标」（默认开，存在偏好 `statusItem.visible`），附一行说明 | `testMenuBarIconToggleIsOnByDefaultAndRemembered`；`LifecycleTests.testTheStatusItemIsInstalledAndTracksTheSetting`：关掉图标后关窗口，`terminate` 仍没被调用 |
| 开机自启放在设置 › 提醒，默认关 | 设置 › 提醒「开机时启动」+ 状态行，`SMAppService.mainApp` 放在 `LoginItemControlling` 后面。只有用户拨动开关时才 `register` / `unregister`；状态行区分已开启 / 未开启 / 需要在 系统设置 › 通用 › 登录项 中允许（同时出现「打开登录项设置」按钮）/ 此版本不能设为开机启动；注册失败时开关弹回并显示原因 | `testLoginToggleRegistersAndReportsApproval`（打开设置不注册；等待批准算开着；关掉后注销；失败时开关回到关）、`testLoginItemStatusLines`。测试只用替身，从未调用 SMAppService。**系统的批准提示要人工验证（§6）** |
| **同一数据库只运行一个实例**：第二次打开同一数据目录时激活已运行的实例并退出 | 在 `applicationWillFinishLaunching` 里、打开库之前，对数据目录的 `daybook.lock` 加 `flock(LOCK_EX \| LOCK_NB)`。锁跟着文件描述符走，进程退出、崩溃、被杀时由系统释放，不靠 pid 判断；锁文件里写 pid 只是备用的激活线索。拿不到锁就是第二个实例：不创建 ReminderService（不碰通知中心），不打开库；经现有的 CLI socket 发 `daybook://show?view=today`（冷启动带链接时转发那条链接）。第一个实例的 socket 回调在主线程显示主窗口并激活。socket 一时连不上就每 100 ms 重试，最多 2 秒；仍连不上就按锁文件里的 pid 激活那个进程。然后退出 | `LibraryLockTests`：同目录第二把锁被拒，释放后可再拿；不同目录互不影响；**子进程（perl flock）持有时被拒，`kill -9` 之后系统释放，不需要清理文件**。`LifecycleTests.testASecondInstanceOnTheSameLibraryShowsTheFirstAndExits`：第二个实例 `store == nil`、`reminders == nil`、调用了退出，第一个显示了窗口并激活。冒烟：真 bundle 第二次 `open -n` 同一目录，进程自己退出，第一个仍在。**真实的激活到前台要人工验证（§6）** |
| `DAYBOOK_DATA_DIR` 指向别的目录时是另一个库，可以同时运行 | 不同目录是不同的锁文件、不同的 socket | `testADifferentDirectoryIsAnotherLibrary`、`LifecycleTests.testAnotherLibraryRunsSideBySide`；冒烟里两个库同时运行 |
| Windows：托盘、关窗 = 最小化到托盘 | 不在 C5 范围 | — |

**ui-design §5.5 快速添加的「丢弃」按钮**

| 要求 | 证据 |
|---|---|
| 草稿不为空时在右下角显示，空草稿不显示 | `testDiscardButtonShowsOnlyForANonEmptyDraft`（只有空白的标题不算；只有备注也算）、`testDiscardButtonComesBackWithAKeptDraft`（Esc 保留草稿，再唤起时按钮也在）；**经真实面板和字段编辑器打字**：`QuickAddFieldEditorTests.testTypingShowsDiscardAndClickingItClearsAndHides`、`testDeletingEverythingHidesDiscard`（按协调者要求，照 `0ae0f19` 的 QuickAddFieldEditorTests 写法） |
| 点击用已有的 `discardDraft()` 清空并收起 | `testClickingDiscardClearsTheDraftAndHides`（下次唤起为空、什么都没建）；真实面板的测试里丢弃后回车照常生效，**并断言字段编辑器的代理仍是输入框**（`0ae0f19` 修的那个问题，我的改动没有碰） |
| 没有快捷键 | 按钮只有 target/action，没有 keyEquivalent；读屏标签和工具提示是「丢弃草稿」，按钮上的字是「丢弃」 |
| 「撤回过的识别片段」也算不为空 | 见 §7 第 3 条：这个条件永远被「标题不为空」覆盖，所以没有单独实现 |

## 3. 三条 M2 命令

目录里的三条都登记在 M2，有键位和文案，但 C2、C3 都没有做处理函数。这次全部做了，加进了 `DELIVERED_EARLY`（没有推迟任何一条）。

| 命令 | 行为 | 证据 |
|---|---|---|
| `edit.copy`（⌘C） | 列表有焦点且有选中项时：选中项**按列表顺序**写成纯文本（一行一个标题，项目写它的标题，备注不写），同一个剪贴板项里另加私有类型 `app.daybook.ids`（和拖拽用的是同一个类型），内容是换行分隔的 ID。预测行不拷贝。读屏播报「已拷贝 / 已拷贝 N 项」。在文本框里分派器照旧交给文本框（普通的文字拷贝）。不写库，不进撤销栈 | `KeyDispatcherTests.testCommandCCopiesTheListSelectionButStaysTextCopyInAField`；`CopyMoveAutofillTests.testCopyWritesTitlesInListOrderAndTheIDs`（先选 C 后选 A，剪贴板仍是 "A\nC"；项目写标题）、`testCopyWithNoSelectionLeavesThePasteboardAlone`、`testPastingCopiedTextCreatesNewTasks`（⌘V 走 C2 的多行粘贴：新建任务，原任务不动 —— 这是拷贝，不是移动） |
| `todo.move_copied_here`（⌥⌘V） | 剪贴板里有 `app.daybook.ids` 时，把这些任务移到当前列表：走「移动…」的同一条路径（`TaskListController.move(_:to:)` → 核心的 move / setWhen），一次撤销，选中跟着移过来的项；已经不存在的 ID（永久删除的、乱写的）忽略。剪贴板里没有 Daybook 任务时置灰，原因「先在列表里拷贝几项（⌘C）」；日志、垃圾箱、计划（没有日期可给）、标签过滤视图置灰，原因「这个列表不能放入任务」。处理函数和分派器用同一条规则 | `testMoveCopiedHereNeedsDaybookItemsAndAListThatTakesThem`（分派器）；`testMoveCopiedHereMovesInOneUndoStepAndSelectsThem`（revision +1、选中、一次撤销全部回到收件箱）、`testMoveCopiedHereIntoSystemListsAndAreas`、`testIDsThatNoLongerExistAreIgnored`、`testNothingHappensWithoutCopiedItemsOrInAListThatCannotTakeThem`、`testDisabledReasonsHaveTextInBothLanguages` |
| `quick_add.autofill`（⌃⌥Space，全局） | 第二个全局热键，用 `MacKeymap` 已有的默认键 ⌃⌥Space（从键位表读，不另写一份）；设置 › 快速添加里可以录制或清除，清除后下次启动也不会恢复默认。按下时读最前面的应用：Safari / Chrome / Edge 用 `NSAppleScript` 取当前标签页的标题作标题、网址放备注（2 秒超时，没有标题时用网址作标题）；其他应用在辅助功能已授权时取选中文字（第一行作标题，其余和「来自 X」放备注）；都读不到时备注写「来自 X」。权限被拒（-1743 / -1744）或读不到时：面板照常打开、为空，底部一行说明，从不阻塞。已有草稿时不覆盖。在 Daybook 自己里按下时不填任何东西。读系统的部分放在 `AutofillReading` 后面，测试只用替身，**从未发过 Apple Event**。Info.plist 加了 `NSAppleEventsUsageDescription`（中英文） | `AutofillTests` 6 个（三种浏览器、无标题页、拒绝 / 读不到的提示、选中文字单行和多行、读不到时退回应用名、自己和没有前台应用）；`QuickAddPanelControllerTests.testShowingWithAPrefilledDraftAndHint`；`CopyMoveAutofillTests.testAutofillHotKeyAndMenuOpenThePanelWithTheFrontmostContent`（默认键已注册、热键和菜单走同一条路、拒绝时的提示、退出时两个热键都注销）、`testTheAutofillHotKeyCanBeRecordedInSettings`；`HotKeyBindingTests` 新增 4 个 |

**热键 ID 的修复**：A1 的 `GlobalHotKey` 所有热键都用同一个 ID（1），回调也不看是哪个热键。Carbon 会把热键事件交给分派目标上的每个处理者，所以有了第二个热键以后，按 ⌃⌥Space 会同时触发快速添加。现在每个热键分配自己的 ID，回调读事件里的 `EventHotKeyID` 只处理自己的。测试 `testEachGlobalHotKeyGetsItsOwnID` 只能检查 ID 不同；两个真实热键互不干扰需要人工验证（§6 第 6 条）。

## 4. 新接口（都是追加）

- FFI：`DaybookCore.start_ipc_observed(socket, observer)`；`IpcObserver` 回调接口（`on_outcome`，在 socket 线程上调用）；顶层函数 `send_ipc(socket, url) -> FfiUrlOutcome`，连不上时返回 `not_running`，应用拒绝时返回应用给的错误码。`start_ipc` 不变。`not_running` 只在 `send_ipc` 里出现，不是核心的错误码，没有加进 `error_codes()`。
- `CoreTaskStore.startIPC(socket:onOutcome:)`：回调切回主线程。
- 平台层：`LibraryLock`、`StatusItemHosting` / `SystemStatusItem`、`LoginItemStatus` / `LoginItemControlling` / `SystemLoginItem`、`AutofillReading` / `AutofillResolver` / `SystemAutofillReader`、`QuickAddPanelController.requestShow(prefill:hint:at:)`、`HotKeyBinding(…, key:, defaultCombo:)` 和 `deactivate()`。
- 应用层：`AppServices`（会碰系统的部分：偏好、热键注册器、菜单栏图标、登录项、通知中心、是否装主菜单、激活、退出 —— 测试全部换成替身）、`DaybookApplication.showMainWindow()` / `setStatusItemVisible(_:)` / `shutdown()`、`StatusMenuController`、`StatusItemPreference`、`LoginItemText`。
- `FocusContext.pasteboardHasItems`、`DisabledReason.nothingCopied` / `.cannotTakeItems`。

## 5. 变异检查（每个都在 300 秒超时下跑，脚本先备份、无论结果都恢复）

被杀的（按功能）：

- 常驻：`applicationShouldTerminateAfterLastWindowClosed` 改回 true；`windowShouldClose` 真关窗口；reopen 什么都不做；
- 退出：提醒挪到关库之后才停；不停 socket；
- 单实例：去掉锁检查；去掉交接；锁改成共享锁；
- 菜单栏：去掉今天计数的订阅；提醒行一直显示；等待批准时开关显示为关（第一次跑时存活，补了断言后被杀）；
- 丢弃：按钮一直显示；按钮没接 action；
- 热键：清除默认键后下次启动又恢复默认；
- 拷贝 / 移动：倒序拷贝；不写私有类型；不过滤失效 ID；选中不跟随；处理函数不检查视图；分派器不检查剪贴板；
- 自动填充：热键不注册；退出时不注销。

一共 22 个，全部被杀。另外，**冒烟脚本的单实例步骤也做了变异**：去掉锁检查后冒烟失败（`expected only the first instance, got: 1684 1715`），恢复源码后重新构建。

被删掉的（不是存活，是等价）：丢弃按钮的条件原来是「标题或备注不为空，**或者有撤回过的识别片段**」。去掉后一半测试照样通过 —— 因为撤回的片段总在标题里，`QuickAddState.edit` 在标题里删掉它时就一并忘掉，所以有撤回片段时标题必然不为空。这是永远走不到的代码，我删掉了，测试改成说明这件事（`testARevertedSpanKeepsTheButtonUntilItsTextIsGone`）。

跑变异检查时还发现一个**测试本身的问题**（已修）：`StatusMenuTests` 单独跑时 `testEachItemRunsItsAction` 失败。`NSMenu.performActionForItem` 经 `NSApp` 分派，这个类先跑时进程里还没有 `NSApplication`；全套一起跑能通过，只是因为 LifecycleTests 先创建了它。现在 `setUp` 里先建 `NSApplication.shared`。

## 6. 需要人工验证（没有做过，不要当成已验证）

都用临时数据目录：`scripts/build-daybook-app.sh`，然后 `open -n apps/macos/build/Daybook.app --env DAYBOOK_DATA_DIR=/tmp/db-c5`。不碰 `~/Applications/Daybook.app`。

1. **菜单栏图标的样子**：浅色和深色菜单栏下各看一次，图标应随菜单栏着色（模板图像）；点开菜单，各项文字和「今天 N 项未完成」的数字正确；在今天里新建或完成一项，再点开，数字变了。旁白读图标为「Daybook」。
2. **Dock 重新打开**：⌘W 关窗口后应用仍在 Dock 里（有小圆点）；点 Dock 图标，同一个窗口回来，位置和尺寸不变；关窗时卡片里没保存的修改已提交。
3. **关窗后仍工作**：关窗口后按录制的快速添加热键能新建；`daybook-cli add …`（需要先开「允许外部添加」）能新建；设一个两分钟后的提醒再关窗，到点照常弹出。
4. **开机时启动**：设置 › 提醒打开「开机时启动」，系统可能要求在 系统设置 › 通用 › 登录项 里允许，状态行应显示「需要在…允许 Daybook」并出现按钮；允许后回到设置显示「已开启」；关掉后系统里那一项消失。用完记得关掉。（ad-hoc 签名、不在 /Applications 的开发包，系统可能直接返回 notFound，状态行会显示「此版本的 Daybook 不能设为开机启动」。）
5. **第二个实例激活**：第一个运行着、窗口关着时，再 `open -n …` 同一个目录：第一个的窗口出现并到前台，第二个进程在 2 秒内退出（`pgrep -fl Daybook.app`）；换一个目录 `--env DAYBOOK_DATA_DIR=/tmp/db-c5b` 则两个并排运行，各有自己的菜单栏图标。
6. **自动填充**：在 Safari 打开一个网页，按 ⌃⌥Space：第一次系统询问是否允许 Daybook 控制 Safari；允许后面板的标题是网页标题、备注是网址；在系统设置 › 隐私与安全性 › 自动化里关掉后再按：面板为空，底部一行提示。Chrome、Edge 同样。在文本编辑里选中一段文字按 ⌃⌥Space：如果 Daybook 有辅助功能权限，标题是选中文字，否则备注是「来自 文本编辑」。**同时确认 ⌃⌥Space 只打开自动填充，录制的快速添加热键只打开普通快速添加**（§3 热键 ID 的修复）。
7. **⌘C / ⌥⌘V**：在随时里选两项按 ⌘C，在别的应用里粘贴，得到两行标题；回到 Daybook，切到某个项目按 ⌥⌘V，两项移过去并被选中，⌘Z 一次全部回去。在日志里按 ⌥⌘V 是置灰的，菜单项的工具提示说明原因。

## 7. 未解决的问题

1. **第二个实例要等 socket**：第一个实例刚启动、socket 还没起来时，第二个最多重试 2 秒。还连不上就按锁文件里的 pid 用 `NSRunningApplication.activate()` 激活，此时窗口可能是关着的（只激活不显示）。这种情况只在两个几乎同时启动时出现。
2. **第一个实例的 CLI socket 起不来时**（例如 socket 路径超过 104 字节），第二个实例只能走 pid 激活。DAYBOOK_DATA_DIR 很深的目录才会这样，C2 起就有这个限制。
3. **「撤回过的识别片段」不单独算草稿不为空**（§5）：撤回的片段总在标题里，所以和「标题不为空」等价。ui-design §5.5 的原文没有提撤回片段，是任务说明里提到的，这里说明一下。
4. **`edit.copy` 只拷贝任务**：分组标题行、预测行不拷贝；项目只写标题，不带它的子任务。⌥⌘V 把项目移进领域可以，移进另一个项目由核心拒绝（项目不能嵌套），会弹出核心的错误提示。
5. **⌥⌘V 不支持计划视图**：计划需要一个具体日期，移进来时没有可给的。如果想支持，可以在计划里按选中行所在的那一天来放，需要产品决定。
6. **`quick_add.autofill` 的选中文字**要辅助功能权限，Daybook 从不主动请求（不弹授权框），用户需要自己在系统设置里给。这符合「权限失败退回空面板加提示」，但没有提示用户怎么开辅助功能 —— 读不到选中文字时直接退回「来自 X」，不显示提示行。
7. **单实例只看数据目录，不看 bundle**：正式版和开发包用同一个数据目录时也互斥（同一个库，本来就应该这样）。
8. **pkill（SIGTERM）结束时**：锁由系统释放，没问题；socket 文件仍会留下（C2 §9 第 5 条），下次启动会替换。
9. **NSStatusItem 和 Windows 托盘**：Windows 端不在 C5 范围。

## 8. 共享文件的改动（供合并审查）

- `core/daybook-ffi/src/lib.rs`：只追加（`IpcObserver`、`send_ipc`、`start_ipc_observed`；`start_ipc` 改成调用新的私有 `serve_ipc`，行为不变）。`core/daybook-ffi/tests/ffi_entry.rs` 追加一个测试。
- `core/daybook-core/src/commands.rs`：`DELIVERED_EARLY` 末尾追加 `edit.copy`、`todo.move_copied_here`、`quick_add.autofill`；里程碑字段和 `CURRENT_MILESTONE` 都没动。`core/fixtures/commands/catalog.json` 随之重新生成（只有这三条的 `enabled` 变成 true）。协调者把 `CURRENT_MILESTONE` 改成 M2 时，按注释清空 `DELIVERED_EARLY` 即可，这三条本来就是 M2。
- `scripts/build-daybook-app.sh`：Info.plist 加 `NSAppleEventsUsageDescription`。main 的 LaunchServices 注销和 `.metadata_never_index` 都保留。
- `scripts/app-smoke.sh`：追加单实例和并排两步；main 的 LaunchServices 注销 trap 保留。
- `DaybookPlatform`：`QuickAddPanel.swift`（丢弃按钮、带预填的唤起；**没有碰字段编辑器的代理**，`0ae0f19` 的修复原样保留）、`QuickAddState.swift`（`canDiscard`、`requestShow(prefill:)`）、`HotKeyBinding.swift`（存储键可配置，原来的偏好键 `quickAdd.hotKey` / `quickAdd.hotKey.skipped` 不变，已有用户的设置照常有效）、`GlobalHotKey.swift`（每个热键一个 ID）。新文件：`LibraryLock.swift`、`StatusItem.swift`、`Autofill.swift`。
- `DaybookCommands`：`KeyDispatcher.swift`（`FocusContext.pasteboardHasItems`、两个禁用原因、⌥⌘V 的可用条件）；中英文文案（`status_item.*`、`settings.status_item*`、`settings.login*`、`settings.hotkey.autofill*`、`quick_add.discard_button`、`quick_add.autofill.*`、`disabled.nothing_copied`、`disabled.cannot_take_items`、`announce.copied*`）。菜单栏的键用 `status_item.*`，因为 `status.open` 已经是任务状态「未完成」。
- `DaybookList/TaskListView.swift`：只把 `announce(_:)` 从 private 改成 public（⌘C 的读屏播报）。`noteExpansionChanged` 的先重载再动画顺序、清单的 owner 同步都没有动。
- `DaybookApp`：`DaybookApplication.swift`（基本重写：`AppServices`、锁、交接、常驻、菜单栏、关闭顺序）、`MainWindowController.swift`（`windowShouldClose` 隐藏；FocusContext 填剪贴板状态）、`AppCommandHandler.swift`（三条命令）、`QuickAddCoordinator.swift`（自动填充热键与解析、presenter 注入、`stop()`）、`SettingsWindow.swift`（菜单栏开关、开机时启动、自动填充热键录制）。新文件：`StatusMenu.swift`。
- `DaybookCoreStore/CoreTaskStore+Entry.swift`：追加 `startIPC(socket:onOutcome:)`。

## 9. 对 docs 的修改建议（这次没改 docs）

- requirements §2.3a：写明单实例的判定是数据目录里 `daybook.lock` 的 flock（进程死掉由系统释放），交接走 CLI socket 的 `daybook://show?view=today`，连不上时按 pid 激活。
- design.md §5 平台表：「菜单栏 / 托盘」一行的「（可选）」改成「默认显示，可在设置 › 常规关闭」；补一行「单实例：flock + 本地 socket 交接」。
- design.md §9.1：补 `send_ipc` / `not_running`，以及「socket 上的 `show` 请求会让应用显示主窗口并到前台，`add` 不抢前台」。
- ui-design §5.10 设置表：「常规」加「在菜单栏显示图标（默认开）」；「提醒」的「开机自启」补上四种状态行；「快速添加」加「快速添加并自动填充」的录制。
- ui-design §5.5：可以写明丢弃按钮上的字是「丢弃」，读屏和工具提示是「丢弃草稿」。
- ui-design §7：`todo.move_copied_here` 的说明补「日志、垃圾箱、计划中置灰」；`edit.copy` 补「纯文本是标题、一行一个；用 ⌘V 粘贴是新建」。
