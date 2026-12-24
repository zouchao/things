# N23 报告：弹出面板打开时把自己关掉

分支 `w-n23`，从 main `6e0264c` 开出。提交范围 `6e0264c..` 本报告的提交，没有推送，也没有合进 main。

**结果**
- 亮屏下 `scripts/swift-test.sh` 连跑两次全绿：每次通过 1062，跳过 43（都是截图用的），失败 0。
- **真实使用里没有复现出「一闪就关」**。用没改过的 main 试，Errand 在后台，快速添加的 When、移动、标签、截止日都能正常打开，也不会自己关。原因见「真实使用」。

| 提交 | 内容 |
|---|---|
| `8f0face` | 修复和测试 |
| `27d73bf` | `docs/ui-design.md` §5.5a、`docs/things-reference/README.md`、两张截图 |
| 本报告 | `apps/macos/N23-REPORT.md` |

## 原因

**1. 面板先拿 key、后排窗口（10 个测试）。**
- `AnchoredPanel.show` 用的是 `makeKeyAndOrderFront`，它先给面板 key，再排窗口。
- 发起面板的窗口还没上屏时，AppKit 会把它一起排出来，并把 key 交给它。面板收到「丢了 key」，就把自己关了。
- 每个测试单独跑了三次并抓了调用栈，10 个都是同一条路径：`makeKeyAndOrderFront` → `_synchronizeOrderingGroupVisibility` → 父窗口 `makeKeyWindow` → 面板 `resignKeyWindow` → 关闭。
- 屏幕锁着时谁也拿不到 key，也就不会丢。没改过的代码在锁屏下跑其中三个测试类，全过。这就是 N21 没碰到的原因。

**2. 跑测试时，用户切换应用会关掉测试开着的面板（第 11 个，时有时无）。**
- N21 本来不想在测试里监视别的应用，判断条件是 `XCTestConfigurationFilePath`。`swift test` 不设这个变量，所以监视一直开着。
- `testClickingARowOpensItsPickerUnderThatRow` 在我这里**一次都没有自己失败过**。我在点击过程中发一个「别的应用到前台」的通知，面板就关了。所以这一条是推断，不是抓到的现场。

| 测试 | 原因 |
|---|---|
| `AreasProjectsThingsTests.testTheProjectAndAreaMenusOpenTheirPopoversInTheAnchoredPanel` | 1，父窗口是主窗口 |
| `ProjectHeaderTests.testClearingInThePickersRemovesTheRows` | 1，主窗口 |
| `ReminderWiringTests.testShiftCommandAInTheWindowSetsDateAndReminderThroughJumpStart` | 1，主窗口 |
| `OutsideClickTests` 5 个：`testAClickOutsideWithAPickerOpenClosesBoth`、`testAMainWindowPanelClosesQuickEntryAndAQuickEntryPickerClosesTheMainWindowPanel`、`testEscStillClosesOnlyThePickerAndSavingUnregisters`、`testOnlyOnePickerIsOpenOnQuickEntry`、`testUsingAPickerOrTheDestinationMenuKeepsQuickEntry` | 1，父窗口是快速添加 |
| `QuickEntryFieldsTests` 2 个：`testEscapeInAnOpenPickerOnlyClosesThePicker`、`testIconOpensThePickerOverThePanel` | 1，快速添加 |
| `ProjectHeaderTests.testClickingARowOpensItsPickerUnderThatRow` | 2（推断） |

## 改了什么

- `AnchoredPanel.show`：先 `orderFront`，再 `makeKey`。打开的过程里一次都不丢 key，所以不需要「正在打开」的例外，N21 的关闭规则一条没动。
- `PopupStack.shared`：改成看 XCTest 有没有载入，决定要不要监视别的应用。正式应用照旧监视。
- `PopupStack.keyDidChange`：先看弹出层自己的窗口是不是 key。日志里见过面板和主窗口同时说自己是 key，原来的写法可能取到主窗口，把正在用的面板关掉。这是顺着查到的隐患，没有看到它造成过失败。

任务里建议的「打开过程中忽略丢 key」我试过，不够：面板最后没有 key，下一轮检查还是会关掉它，`testAnAreaGetsOnlyTheTagsRow` 变成每次都失败。

## 真实使用

用 `open -n -g --env ERRAND_DATA_DIR=<临时目录>` 启动，发真的全局快捷键打开快速添加，再把按键发给试用的进程。前台一直是别的应用，主窗口没有被带到前面。快捷键用启动参数临时给，偏好前后对比没有变化。

改之前和改之后各跑同样四组，两边结果一样，全部正常：
- 快速添加里依次开 When、移动、标签、截止日，每个按 Esc 只关选择器，写的字还在。
- 在 When 里打字，字进了选择器的输入框。
- 先在主窗口开导航面板，再开快速添加和 When。
- 开快速查找，再开快速添加和 When。

没有复现是因为真实使用时快速添加已经在屏幕上，AppKit 不会再把 key 交给它。测试里的快速添加是「不上屏」的，才会触发。另外试过主窗口关掉以后按 ⌘F，改之前也没有关掉面板。

## Things 怎么做

2026-12-24 用 curl 取的发布说明（culturedcode.com/things/releasenotes/）：「Fixed a bug in Quick Entry where keyboard focus could break after interacting with the When popover while Things was inactive」。也就是说 Things 不在前台时，快速添加的 When 可以正常用，用完焦点回到快速添加。Errand 现在也是这样。

## 测试

先写测试，看着失败，再实现。新增 5 个：`AnchoredPanelKeyTests` 3 个，`PopupStackTests` 2 个。

revert-check（亮屏，每次改坏一处，跑 `ErrandAppTests`、`ErrandListTests`、`ErrandSidebarTests`，再恢复）：

| 改坏 | 失败的测试数 |
|---|---|
| 换回 `makeKeyAndOrderFront` | 12（原来那 10 个，加新的 2 个） |
| 面板不拿 key | 1 |
| 丢了 key 不关面板 | 4 |
| `keyDidChange` 只看 `NSApp.windows` | 1 |
| 测试里又监视别的应用 | 1 |

## 跑了什么

- `scripts/swift-test.sh`：见开头。需要亮屏的显示测试都跑了，没有跳过。
- 熄屏：**修好以后没有在熄屏下跑过**。用户一直在用电脑，屏幕没有自己熄灭，我没有强行关屏。熄屏下只有改之前的一次局部结果：`QuickEntryFieldsTests`、`OutsideClickTests`、`ProjectHeaderTests` 共 29 个，全过。
- `cargo test --no-fail-fast`：548 个通过，0 失败，4 个忽略。clippy `-D warnings`、`fmt --check` 干净（核心没改）。
- `scripts/csharp-binding-smoke.sh`：47 个通过。`scripts/app-smoke.sh`：`app smoke: ok`。

## 截图

`docs/things-reference/errand-popupkey-when-{light,dark}.png`：真实窗口，Errand 在后台，快速添加上开着 When。深色那张用的是临时改成深色外观的构建，改动没有提交。这次任务没有给参考图。

## 要说明的

- **用户正在用的 `~/Applications/Errand.app` 在我工作期间退出了**，大约在 14:54 到 15:08 之间。它的 socket 文件已经删掉，说明是正常退出，不是崩溃。我的脚本只结束自己启动的试用进程，路径不同，所以多半是用户自己退出的，但我没有查到确切记录。我没有重新打开它。
- 试用时快速添加会在用户屏幕上出现几秒，每次都等键盘鼠标空闲 4 秒以上才开始。
- 没有用真的鼠标点别的应用来试「点外面就关」，这条仍只有测试覆盖。
- `AnchoredPanelKeyTests` 在锁屏下也会通过，但那时测不出这个问题。
