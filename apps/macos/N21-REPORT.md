# N21 报告：快速添加和深色面板点外面就关，一次只开一个

分支 `w-n21`，从 main `1bbbf13` 开出。提交范围 `1bbbf13..` 本报告的提交，没有推送，也没有合进 main。

| 提交 | 内容 |
|---|---|
| `72a64bd` | 共用的 `PopupStack`；`AnchoredPanel`、卡片的日期 / 标签下拉列表、快速添加都登记进去；`AnchoredPanel` 改成非激活面板；去掉「新建列表」按钮 0.3 秒的防重开 |
| `3dbea3d` | 快速添加真正显示和测试里的不上屏显示走同一个登记函数（revert-check 发现原来测不到真实路径） |
| `f7b98a6`、`9aa8461` | 经 `NSApp.sendEvent` 的真实事件路径测试：点击关掉面板，且到不了下面的控件 |
| `9728cdd` | 截图 `errand-outsideclick-one-picker-{light,dark}.png`；用户截图拷成 `docs/things-reference/n21-user-two-pickers.png` |
| `e4ec300` | `docs/ui-design.md` §5.5、新的 §5.5a、UX04；`docs/things-reference/README.md` 的 Quick Entry「点外面」一条 |
| 本报告 | `apps/macos/N21-REPORT.md` |

## Things 怎么做（2026-12-24 用 curl 取：支持文章 2249437，Mac 发布说明 culturedcode.com/things/releasenotes/）

- 支持文章 2249437 只写了 Esc：「In Quick Entry, it dismisses the pop-over and discards what you've entered」，**没写点外面**。用户这次定了：点外面要关。关的时候照 Esc **丢弃**（任务原话「the way Esc does: it discards」）。
- 发布说明里和点外面有关的几条：
  - 「Fixed a bug that could result in edits being lost when clicking outside of a to-do to close it」
  - 「Previously the mini calendar did not commit changes when the user clicked outside the calendar」
  - 「Improved handling of clicks and taps in inactive windows and popup menus」
  - 「Fixed a bug that could prevent some popover menus from disappearing when switching between lists」

  这几条说明 Things 的弹出菜单点外面会消失。
- 点到别的控件上，那一下传不传过去：发布说明没有原话。Things 的弹出菜单和 macOS 的系统菜单一样，点外面的那一下只用来关菜单，不会点到下面的控件。照这个做。
- 发布说明「if Quick Entry was dismissed via hotkey while a popover menu was open」「the Quick Entry window would be dismissed … if you hit the Esc key while a popover menu was still visible」说明：选择器是 Quick Entry 上面的一层，用它不该关 Quick Entry。

## 做了什么

**一个共用机制**：`Sources/ErrandList/PopupStack.swift`（`PopupStack.shared`）。弹出的东西打开时登记，关掉时撤掉：

- **点到外面**（本应用的别的窗口、同一窗口的别处）：关掉。
  - 面板型（`.popover`）的这一下**被吞掉**，不传给下面的控件。
  - 快速添加是窗口型（`.window`），关掉它的那一下照常传下去（点到主窗口就是点了主窗口）。
- **层级**：在快速添加上打开的选择器、目标菜单是它的上层。
  - 用选择器不关快速添加；选择器拿到 key 也不算离开快速添加。
  - 点快速添加本身，只关掉选择器（这一下被吞掉），写的东西还在。
- **一次只开一个**：打开一个，除了它的下层以外的全关掉。用户截图里移动菜单和 When 同时开着，这个已经修掉。主窗口的面板也会关掉快速添加和它的选择器，反过来也一样。
- **别的应用**：
  - 点到别的应用、桌面：用全局监视器，全部关掉。
  - 别的应用到前台（⌘Tab）：用 `NSWorkspace.didActivateApplicationNotification`，全部关掉。
  - key 去了本应用不归它的窗口：拿 key 的那些关掉。
  - 本应用一个 key 窗口都没有时：只有没开选择器才关（Errand 不在前台时，选择器可能还没拿到 key）。
- **监视器不泄漏**：本地、全局监视器和两个通知只在有东西开着时装着，最后一个关掉就撤掉（有测试）。跑测试时不装全局监视器和应用切换通知，否则用户在别的应用里点一下，正在跑的测试就会被打断。
- **快速添加**：显示时登记，被 PopupStack 关掉时走 `state.cancel()`，和 Esc 同一条路（丢弃，下次是空的）；保存、Esc、取消隐藏时撤掉登记。
- **焦点**：`AnchoredPanel` 加了 `.nonactivatingPanel`。挂在快速添加上的选择器可以拿 key，但不激活 Errand，也不把主窗口带到前面。快速添加本身没改，还是原来的非激活浮动面板。Esc 照 N20：选择器开着时只关选择器（原测试 `testEscapeInAnOpenPickerOnlyClosesThePicker` 照样过）。
- `SidebarViews` 的「+ 新建列表」原来靠「0.3 秒内刚关过就不重开」来防止点按钮又打开一次。现在按钮上的那一下被吞掉了，这个特判删掉。

**所有弹出层**（`grep` 了 `AnchoredPanel`、`NSPanel`、`NSPopover`、`addChildWindow`；`NSPopover` 已经没有了）：

| 弹出层 | 类 | 在哪 |
|---|---|---|
| When / Jump Start、截止日、标签、移动、重复、导航（⇧⌘O）、快速查找 / 继续搜索 | `AnchoredPanel`（`MainWindowController.present`，整个窗口一个） | 主窗口：选中的行、卡片图标、项目头、工具栏都走这里 |
| 「+ 新建列表」菜单 | `AnchoredPanel`（`SidebarController.newListPanel`） | 侧边栏底栏 |
| 快速添加的 When、标签、截止日选择器 | `AnchoredPanel`（`QuickAddCoordinator.pickerPanel`） | 快速添加 |
| 快速添加的目标（移动）菜单 | `AnchoredPanel`（`QuickAddCoordinator.destinationPanel`） | 快速添加 |
| 卡片里的日期下拉列表 | `DateDropdownPanel` | 打开的卡片，⌘S / ⇧⌘D / 日历、旗子图标 |
| 卡片里的标签下拉列表 | `TagSuggestionPanel` | 打开的卡片，⇧⌘T / 标签图标 |
| 快速添加本身 | `QuickAddPanelWindow` | 全局 |

卡片的两个下拉列表不拿 key，焦点在卡片的输入框里。所以把输入框（标签还算上胶囊那一行）也算作「里面」：点到别处结束编辑，卡片不收起，焦点回列表，这一下被吞掉。

重复对话框里的 `NSPopUpButton` 打开的系统菜单在 `.popUpMenu` 层，算在里面，不会把重复对话框关掉。右键菜单（`NSMenu`）是系统的，本来就点外面关。

## 测试

先写 `PopupStackTests`（12 个，栈本身）和 `OutsideClickTests`（14 个，真实的快速添加、主窗口、卡片、侧边栏和共用栈），再实现。

- 快速添加：
  - 点主窗口：关掉、丢弃、不存，点击照常传下去。
  - 点别的应用、别的应用到前台、丢了 key：关掉。
  - 点面板里面：不关。
  - 用选择器、目标菜单，以及选择器拿到 key：都不关。点面板本身只关选择器。
  - 选择器开着时点外面：两个都关。
  - 只有一个选择器开着（截图的 bug）。
  - Esc 只关选择器；保存后栈是空的。
- 主窗口：
  - When、截止日、标签、移动、重复、导航、快速查找七个面板：点里面不关，点外面关、不写，那一下被吞掉。
  - 主窗口的面板和快速添加的选择器互相关掉。
  - 「新建列表」：点按钮关掉，不会又打开。
- 卡片：
  - 日期下拉列表：点输入框不关，点标题关、卡片不收起、不写。
  - 标签下拉列表：同样。
  - 打开别的面板会结束卡片的日期编辑。
- 真实事件路径：`NSApp.sendEvent` 发一个鼠标按下，经过本地监视器，面板关掉、下面的视图没收到；监视器随即撤掉，下一下照常收到。

revert-check（每次改回一处，跑相关的 6 个测试类，再用 `git checkout` 恢复）：

| 改回 | 失败的测试 |
|---|---|
| 点外面不吞掉 | 8 个（主窗口面板、卡片日期 / 标签、新建列表、点快速添加只关选择器，以及栈的 3 个） |
| 点外面什么都不关 | 11 个 |
| 打开一个不关别的 | 4 个（只有一个选择器、主窗口 / 快速添加互关、卡片编辑被结束、栈） |
| 选择器不挂在快速添加上 | 4 个（含 N20 的 Esc 测试） |
| 快速添加不登记 | 5 个（起初是 **0 个**：测试辅助自己登记，测不到真实路径，见 `3dbea3d`） |
| 别的应用里点击不管 | 3 个 |
| 别的应用到前台不管 | 2 个 |
| key 变化不管 | 3 个 |
| 没有 key 窗口时连有选择器的也关 | 1 个 |
| 选择器拿 key 也算离开 | 2 个 |
| 卡片输入框不算里面 | 2 个 |
| 卡片编辑不登记 | 3 个 |
| 监视器关完不撤 | 2 个 |
| 本地监视器不吞事件 | 起初 **0 个**（只看了面板关没关）；加了「下面的视图没收到」以后 1 个 |
| 不装本地监视器 | 1 个 |

## 跑了什么

- `cd core && cargo test --no-fail-fast`：548 个通过，0 失败。`cargo clippy --workspace --all-targets -- -D warnings` 干净，`cargo fmt --check` 干净（核心没改）。
- `scripts/swift-test.sh` 在最后的代码上跑了两次：每次 1093 个测试，通过 1041，跳过 52，0 失败。
  - 跳过的里有 42 个是截图探针（没设环境变量就跳过，比 N20 多了这次的 `OutsideClickShotProbe`）。
  - 另外 10 个是需要亮着、没锁的屏幕的显示测试，和 N20 报告里列的那 10 个相同：`CardLayoutTests` 5 个、`ChecklistInteractionTests` 3 个、`NewTaskUserPathTests.testNewTasksEndedBySidebarClickOrReturnKeepTheirCellsFullHeight`、`PopoverAnchorTests.testOnScreenTheDatePanelTouchesTheSelectedRow`。
- `scripts/csharp-binding-smoke.sh`：47 个通过。
- `scripts/app-smoke.sh`：`app smoke: ok`（只用临时数据目录，后台启动）。

## 截图

`docs/things-reference/errand-outsideclick-one-picker-{light,dark}.png`：先开目标菜单再开 When，图里只剩 When 一个深色面板。对照用户的 `n21-user-two-pickers.png`。

面板不上屏：快速添加和选择器各自画好，再把选择器拼到 When 图标下面，所以图里没有阴影。生成方法：`ERRAND_OUTSIDECLICK_SHOTS=<目录> swift test --filter OutsideClickShotProbe`。

## 没做的、要说明的

- 点外面的效果在单元测试里用的是 PopupStack 的入口：本地监视器、全局监视器、通知调的是同一组函数。本地监视器那条另外经 `NSApp.sendEvent` 真走了一遍。全局监视器（点别的应用）和 `didActivateApplication` 在测试里没装，只测了它们调的函数。我也没有在真的屏幕上点给别的应用看（规则不让把窗口带到前面）。
- 点外面关快速添加是丢弃。写了很多字时点错一下就丢了，这和用户、任务要的一样（同 Esc）。
- 和 N20 一样，快速添加里的重复、单独设提醒还没做。
