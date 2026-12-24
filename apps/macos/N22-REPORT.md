# N22 报告：收件箱往下移，自己的列表上面加一条横线

分支 `w-n22`，从 main `a812a99` 开出。提交范围 `a812a99..` 本报告的提交，没有推送，也没有合进 main。

**`scripts/swift-test.sh` 没有全绿**：两次都是同样的 10 个测试失败，都是弹出面板的测试。在没改过的 `a812a99` 上跑，失败的也是这 10 个。详见「跑了什么」。

| 提交 | 内容 |
|---|---|
| `887e312` | 收件箱的位置、横线，以及测试 |
| `72a15c6` | 截图探针和 `errand-sidebar-separator-*.png` 六张 |
| `b23b8e9` | `docs/ui-design.md` §2、§3，`docs/things-reference/README.md` |
| 本报告 | `apps/macos/N22-REPORT.md` |

## Things 怎么做

量的是 `docs/things-reference/` 里的图。比例按红绿灯的间距算（旧系统 20pt，新系统 23pt），再用行高核对。

| 图 | 红绿灯中心 → 收件箱行中心 |
|---|---|
| `list-inbox.jpg`（浅色，新系统） | 47pt |
| `sidebar-project-mac.png`（浅色，旧系统） | 48pt |
| `someday-dashed-mac-dark.png`（深色，旧系统，字号小一档） | 42pt |
| Errand 改之前 | 37pt |
| Errand 改之后 | 47pt |

- **横线**：Things 的侧边栏没有横线，旧系统的图里只是日志和第一个领域之间的空隙大一些（48pt，别的组之间 37pt）。这条线是用户要的。
- 发布说明（2026-12-24 用 curl 取）有一条「Added a missing separator between the Logbook and orphaned projects when Quick Find is invoked via ⇧⌘O」：Things 在导航弹窗的同一个位置有分隔线。

## 做了什么

**收件箱**：往下移 10pt。原来代码里写了 8pt 的上边距，但滚动视图默认会自动调整边距，把它盖成了 0，所以一直没有生效。现在关掉自动调整，上边距设为 10pt。同一行里写的 8pt 下边距也因此开始生效，列表滚到底时底栏上面多 8pt。

**横线**：
- 在最后一个固定的列表（日志，或有东西时的垃圾箱）和第一个项目或领域之间，代替原来的空行。
- 1pt，`NSColor.separatorColor`，左右缩进 10pt（和选中行的灰底对齐），上下各 12pt（一个组间距）。
- 一个项目、领域都没有时没有线，也不留空。已删除、已入日志的不算。
- 新建、删除、撤销、重做时跟着变。正在给第一个项目或领域起名时，线已经出现；放弃起名就收起。
- 不能选中，方向键跳过它，任务放不上去，没有右键菜单。
- 把领域或项目拖到线上，等于放在线下面第一个位置。

**一处行为变化**：已经有不属于领域的项目时，把别的项目拖到日志（垃圾箱）正下方，以前不接受，现在放到那一组的第一个。线下面第一个位置要能放，所以这样改。

## 测试

先写测试，看着它们失败，再实现。
- 模型：有没有自己的列表决定有没有线（项目、领域、删除、入日志、折叠、撤销重做、起名中）。
- 视图：横线那一行的高度、缩进、浅色和深色下真的画出来；不能选、不能放；↑↓ 跳过。
- 拖动：在横线上的三种落点，领域和项目都放到线下面第一个。
- 主窗口：红绿灯到收件箱的距离，浅色、深色，底部工具栏显示和隐藏，四种组合。

revert-check：每次改坏一处，跑侧边栏相关的测试，再恢复。12 处全部有测试失败。

| 改坏 | 失败的测试数 |
|---|---|
| 不关自动调整边距 | 1 |
| 上边距改成 0 | 1 |
| 总有横线 | 3 |
| 横线换回空行 | 10 |
| 横线旁边多一个空行 | 7 |
| 横线行高和空行一样 | 1 |
| 横线不缩进 | 1 |
| 横线不画 | 1 |
| 横线行能选 | 1 |
| 模型里横线不算第一个位置 | 2 |
| 拖到横线上不改到下面 | 1 |
| 横线下没有散项目时不接项目 | 3 |

## 跑了什么

- `cd core && cargo test --no-fail-fast`：548 个通过，0 失败，4 个忽略。clippy `-D warnings` 和 `fmt --check` 干净（核心没改）。
- `scripts/csharp-binding-smoke.sh`：47 个通过。`scripts/app-smoke.sh`：`app smoke: ok`。
- `scripts/swift-test.sh` 在最后的代码上跑了两次，结果相同：1100 个测试，1047 个通过，43 个跳过，10 个失败。
  - 跳过的里 42 个是截图探针，另一个是 `JumpStartScreenshot`，也是截图用的。需要亮屏的显示测试这次都跑了，没有跳过。
  - 失败的 10 个：
    - `AreasProjectsThingsTests.testTheProjectAndAreaMenusOpenTheirPopoversInTheAnchoredPanel`
    - `OutsideClickTests` 5 个：`testAClickOutsideWithAPickerOpenClosesBoth`、`testAMainWindowPanelClosesQuickEntryAndAQuickEntryPickerClosesTheMainWindowPanel`、`testEscStillClosesOnlyThePickerAndSavingUnregisters`、`testOnlyOnePickerIsOpenOnQuickEntry`、`testUsingAPickerOrTheDestinationMenuKeepsQuickEntry`
    - `ProjectHeaderTests.testClearingInThePickersRemovesTheRows`
    - `QuickEntryFieldsTests` 2 个：`testEscapeInAnOpenPickerOnlyClosesThePicker`、`testIconOpensThePickerOverThePanel`
    - `ReminderWiringTests.testShiftCommandAInTheWindowSetsDateAndReminderThroughJumpStart`

**这 10 个失败的原因**：查了 `testIconOpensThePickerOverThePanel` 这一个。面板显示的同时，系统把键盘焦点交给了另一个窗口，`AnchoredPanel` 失去焦点就把自己关了，所以测试看不到面板。当时 Errand 不在前台，屏幕亮着。N21 跑测试时需要亮屏的测试都跳过了，那时屏幕多半是关着或锁着的，这可能是 N21 没碰到的原因；我没有在锁屏下验证，另外 9 个也没有逐个查。这和侧边栏无关，我没有改。

## 截图

`docs/things-reference/errand-sidebar-separator-{1-none,2-lists,3-trash}-{light,dark}.png`：没有自己的列表、有项目和领域、有垃圾箱那一行。生成方法：`ERRAND_SIDEBARSEPARATOR_SHOTS=<目录> swift test --filter SidebarSeparatorShotProbe`。

## 没做的、要说明的

- 上面 10 个失败的测试要另开一项处理。还要确认真实使用时会不会也这样：Errand 不在前台，从快速添加打开选择器，看它会不会一闪就关。
- 拖动是经表格的回调测的，没有在屏幕上真的拖过，所以插入线画在横线下面这一点没有亲眼看到。
- 任务没有附带用户的参考图，所以没有新的用户图片放进 `docs/things-reference/`。
