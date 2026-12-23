# M2：多个窗口——New Window 按钮，列表在自己的窗口里打开

分支 `w-m2`，从 main `2fd5d36` 开出；中途按协调者的消息合进了 main `8ba4b79`（M1，没有冲突）。没有推送，没有合进 main。

## 查证（先看 Things 怎么做）

来源：任务给的图 `project-completed-mac-dark.png`（已在 `docs/things-reference/`），快捷键文章 2785159「Keyboard Shortcuts」的
「Control windows」一节，以及从支持首页「Discover Great Features」里找到的文章 2803580「Using Multiple Things Windows」，
文章 2803573「Things URL Scheme」、3238254「Show and Hide Things’ Sidebar」、2803582「Using Gestures」（都用 curl 取）。

| 问题 | Things 的做法 | 依据 |
|---|---|---|
| 右上角那个图标 | 窗口右上角两个叠着的灰色小方块，就是 New Window 按钮 | project-completed-mac-dark.png 右上角；2785159「New Window button is in the upper-right corner of the window」 |
| 直接点按钮开什么 | **新窗口显示今天**，和 ⌃⌘N 一样 | 2803580「Open Today in a new window — Click the button in the upper right corner. Press ⌃⌘N」 |
| ⌥ 点按钮 | 新窗口显示**当前这个列表** | 2785159、2803580「Open the current list in a new window」 |
| ⌃⌘N | 打开新窗口（今天） | 2785159「Open new window ⌃⌘N」 |
| 快速查找 | 结果上 ⌘Return 或 ⌘ 点：在新窗口打开 | 2785159「Open a list from Quick Find search results in a new window」 |
| 项目、领域 | ⌘ 点：在新窗口打开；列表里选中项目行时 ⌘Return 或 ⌘ 双击；项目、领域标题上 ⌘ 点 | 2785159「Open a project or area in a new window」 |
| 任务所属的项目 | ⌃ 点任务，按住 ⌥ 点「Show in Project」：在新窗口打开它的项目或领域 | 2803580 |
| Things URL | 备注里 ⌘ 点 Things 链接：在新窗口打开 | 2785159「Things URL in a new window ⌘ + click」 |
| 多窗口时 | 建议收起侧边栏，用 Slim Mode 和打字导航 | 2803580「Hide the Sidebar & navigate in Slim Mode」 |
| 窗口之间拖任务 | 只有 iPad 写了「Drag to-dos between windows (iPad only)」 | 2803582 |
| 重启后恢复多开的窗口 | **文章里没有写**。本机没有装 Things，没法实测；Mac 的发布说明页（culturedcode.com/things/mac/releasenotes/）用 curl 取不到正文 | 见「没做的」 |

## 做了什么

### 按钮
- `NewWindowButton`（新文件）：SF Symbol `square.on.square`，12pt，灰色（`Theme.fg2`，深浅外观都跟着变），没有边框，不用 Things 的图。
- 放在标题栏的视图上（和红绿灯、Slim Mode 的列表名同一层），离右边 12pt、和红绿灯同一条中线。侧边栏收起（Slim Mode）时位置不变；
  点击落到按钮上，不会被当成拖窗口。
- 工具提示「新窗口（⌥ 点按：当前列表）」/「New Window (⌥-click: this list)」，辅助功能标签「新窗口」/「New Window」。
- 点：新窗口显示今天；⌥ 点：新窗口显示当前列表。

### 命令
- `window.new`（⌃⌘N）原来登记在 V1.1、没启用：改成 M2，文件菜单里有了、能用了。核心 `commands.rs` 和导出的 `catalog.json` 一起改。
- 新命令 `nav.open_in_new_window`（列表层，⌘↩，「在新窗口中打开」）：选中的是项目行时在新窗口打开这个项目，别的行不做事。
  ⌘↩ 原来是文本编辑层的「保存并关闭」：键位表改成**同一个键位在不同的分派层可以各有一条命令**（`MacKeymap.commandIDs(for:)`），
  `KeyDispatcher` 每一层只认自己那一条。文本框里 ⌘↩ 照旧保存并关闭卡片；「同一层不能绑两次」的测试保留。

### 每个窗口都是完整的主窗口
- 再开的窗口是另一个 `MainWindowController`：自己的侧边栏、列表、选中、导航、Slim Mode、弹窗；共用一个 `CoreTaskStore`，各自订阅变更，
  一个窗口里的改动别的窗口的列表和侧边栏马上跟着变（design.md §4.10 本来就是这么设计的）。
- `DaybookApplication` 持有 `windows`（第一个窗口在最前），`activeWindow` = 最近成为 key 的主窗口；它关了（或隐藏了）就是别的还开着的窗口，
  都没开就是第一个窗口。原来只接一个 `main` 的地方都改成跟着活动窗口：路由器的 context / perform / Type Travel / ⌃ 标签快捷键 /
  第一响应者、`routesWindow`（所有主窗口的按键都归路由器，快速添加、设置、帮助窗口照旧不归）、`daybook://` 链接、CLI socket 的 show、
  提醒点击的定位、提醒状态（每个窗口都显示）、错误提示、首次录制快捷键的提示、每日快照失败的提示、Dock 图标和菜单栏的「打开」。
- 快速添加、设置、帮助窗口仍然只有一个。
- 关掉多开的窗口：真的关、提交卡片和项目备注、退订数据源（列表、侧边栏、项目备注、工具栏、它开的标签窗口），从 `windows` 里拿掉，控制器释放。
  第一个窗口关了照旧只是隐藏（requirements §2.3a），Dock 图标重新打开它；⌘Q 时每个窗口的卡片都先提交。

### 在新窗口打开
| 入口 | 做法 |
|---|---|
| 侧边栏项目、领域 | ⌘ 点：新窗口打开它，这个窗口的选中退回原来那一行 |
| 列表里的项目行（所有项目、某天、随时里休眠的项目） | ⌘ 双击，或选中后 ⌘↩ |
| 分组标题（今天的分组、随时 / 某天的领域和项目标题） | ⌘ 点（随时、某天的标题原来不能点，按着 ⌘ 时也能打开了，Things 一样） |
| 行菜单「在项目中显示」 | 按住 ⌥ 点：新窗口打开它的项目或领域并选中它 |
| 快速查找 | ⌘Return 或 ⌘ 点结果（继续搜索、设置照旧在这个窗口） |
| 窗口右上角的按钮 | ⌥ 点：当前列表 |
| 备注里的 `daybook://` 链接 | 卡片备注、项目备注里点 `daybook://show?…`：在 Daybook 里打开（原来交给系统、会再走一遍 Apple Event），⌘ 点在新窗口打开；网址照旧交给浏览器。Daybook 还没有「拷贝链接」，链接要自己写（`daybook://show?id=…`、`?view=…`） |

### 窗口位置
- 新窗口从活动窗口往右下错开 22pt，大小相同；出了屏幕回到左上角。
- 只有第一个窗口记忆尺寸（`frameAutosaveName = DaybookMain`）；多开的窗口不登记，不会覆盖记下的尺寸。

## 截图
`docs/things-reference/daybook-windows-light.png`、`daybook-windows-dark.png`：两个窗口并排，左边带侧边栏的今天，右边是「周回顾」项目、
收起了侧边栏（标题栏正中「周回顾 ⌃⌄」）。两个窗口右上角都是灰色的 New Window 按钮。探针 `WindowsShotProbe`（`DAYBOOK_WINDOWS_SHOTS=<目录>`），
窗口 `orderBack`、离屏绘制，不抢前台。

## 测试
`MultiWindowTests`（16 个）：⌃⌘N 开第二个控制器显示今天；各窗口自己的选中、⌘← 和 Slim Mode；A 里的改动出现在 B 的列表和侧边栏；
B 是 key 时 ⌘4 和菜单命令到 B，换回 A 到 A；没有 key 窗口时回落、关掉的窗口不当目标；链接、提醒、Dock；按钮点 / ⌥ 点；
按钮在带侧边栏和 Slim 两种布局下都在标题栏右上角、点得到；字符串 zh-Hans / en；⌘ 点侧边栏项目、领域；所有项目里 ⌘↩、随时分组标题 ⌘ 点；
快速查找 ⌘Return；备注里 ⌘ 点 `daybook://`；关掉 B 释放控制器和订阅；关最后一个窗口照旧隐藏；新窗口错开、不自动保存尺寸。
另外改了 `KeyDispatcherTests`（⌃⌘N 分派、⌘↩ 两层、一个键位在执行的那一层只有一条命令）、`CatalogConsistencyTests`
（`window.new` 已启用、同一层不重复绑定）、核心 `tests/commands.rs`（`window.new` 是 M2）。

先写测试、看着它们失败（核心：`window.new: left V1_1 right M2`；Swift：缺接口编译失败），再实现。回滚检查：把实现里的关键一行改掉再跑
`MultiWindowTests`，每次都有对应的测试失败——不看 key 窗口 → `testKeysAndMenuCommandsGoToTheKeyWindow`；关窗口不拿掉 →
两个关闭测试；忽略 ⌥ → 按钮测试；侧边栏忽略 ⌘ → 侧边栏测试；快速查找忽略 ⌘Return → 快速查找测试；侧边栏不退订 → 释放测试。

运行结果：
- `cd core && cargo test --no-fail-fast`：全绿。第一遍有一个失败：`daybook-ffi/tests/ffi_domain.rs` 断言「目录里至少有一条未启用的命令」，
  而 `window.new` 正是最后一条未启用的命令。改成检查当期命令都已启用、`window.new` 是 m2 且已启用。
- `cargo clippy --all-targets -- -D warnings`、`cargo fmt --check`：通过。
- `scripts/swift-test.sh` 跑了三遍，都全绿（合 main 前一遍、合 main 后一遍、最后一遍 292 个 App 测试）。屏幕锁着，跳过的显示类测试有：
  `CardLayoutTests` 5 个、`NewTaskUserPathTests.testNewTasksEndedBySidebarClickOrReturnKeepTheirCellsFullHeight`、
  `PopoverAnchorTests.testOnScreenTheDatePanelTouchesTheSelectedRow`、`ChecklistInteractionTests` 2 个；其余跳过的是截图探针。
- `scripts/csharp-binding-smoke.sh`：39/39 通过。`scripts/app-smoke.sh`：ok（用临时数据目录、`open -g -n`，不碰用户数据）。

## 没做的、留给以后
- **重启后恢复多开的窗口**：Things 的文章里没写，本机没有 Things 没法实测；design.md §4.10 原计划存到核心的 `window_state` 表。
  这要新的核心表和迁移，不算便宜，留作后续。现在重启只恢复第一个窗口的尺寸（和以前一样）。
- **窗口之间拖任务**：Things 只写了 iPad。Daybook 的拖放用的是同一个进程里的 `app.daybook.ids` 拖放类型，侧边栏和列表收任何窗口拖来的任务，
  所以大概已经能用，但这次没写测试，也没在真实窗口里试。
- **「拷贝链接」**：Things 在 ⌃ 点 › Share › Copy Link 里给任务、列表的链接；Daybook 还没有，备注里的 `daybook://` 链接要自己写。
- 「新窗口」只在文件菜单和按钮上，没有「窗口」菜单（Things 的窗口菜单是系统的，Daybook 的主菜单没有 Window 菜单）。
