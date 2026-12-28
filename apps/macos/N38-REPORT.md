# N38：在 Errand.app 的真实外观里重新量界面

分支 `w-n38`，从 main `bb0041a` 开始，已把 main 合到 `25215aa`。

## 结论

- **N24 担心的事没有大面积发生。** 四个界面测试包（App、List、Sidebar、Platform）整包放进 Errand.app 的外观里跑，全部通过。因外观不同而量错的，除了 N24 修好的侧边栏，没有再发现。
- **真正偏的是和 Things 的差距。** 逐张量 Things 的图，发现行高、边距、标题、卡片、三个弹窗大多不一样。这次都改了，**主窗口看起来会有明显变化**：行更密，左右留白更宽，标题小一号，打开的卡片更松。
- 布局测试现在固定跑两遍：平常一遍，Errand.app 的外观里一遍。
- 中途屏幕锁过、机器睡过，也赶上 cfprefsd 写不进偏好。**这些结果都不算数**：偏好恢复、屏幕解锁后重跑了全套，两遍全绿，12 个显示测试也都跑了。真实 app 的窗口也截到并量过。只有「在真的屏幕上点别的应用、真的拖动、真的进全屏」没做，因为那要占用你的鼠标键盘或屏幕。

## 怎么量的

- Errand：用 `AppLookHost`（和打包的 Errand.app 同样的 SDK 标记）量，2x。
- Things：参考图比例各不相同，按字的大小换算，列表正文算 14pt，侧边栏和弹窗算 13pt。`quickfind-lists-311.png` 正好 1 像素 = 1pt、正文 14pt，用它当尺子；别的图比例一致。
- 误差约 ±1pt；快速添加那张用户截图较糊，±1.5pt。
- 每张图的比例和每个数的出处写在 `docs/things-reference/README.md`「Sizes (N38)」。
- 距离都是中线到中线，除非另外说明。

## 改动表

单位 pt。来源是 `docs/things-reference/` 里的图。

### 列表

| 项 | 改前 | 改后 | Things | 来源 |
|---|---|---|---|---|
| 单行任务 | 32 | 28 | 28 | quickfind-lists-311 |
| 带项目名的行 | 44 | 38 | 38 | 同上，list-today |
| 带项目名时复选框的位置 | 和标题平 | 两行字正中 | 两行字正中 | 同上 |
| 列表标题 | 26 粗体 | 23 半粗 | 23 半粗 | quickfind-lists-311 |
| 红绿灯 → 标题 | 42–44 | 59 | 59 | list-anytime、list-today |
| 标题 → 筛选条 → 第一行 | 39.5 → 44 | 39 → 57 | 39 → 57 | list-anytime |
| 没有筛选条：标题 → 第一天的线 | 76.5（到第一行） | 41 | 41 | list-upcoming |
| 分组标题：上一行 / 线 / 下一行 | 49.5 / 10 / 28.5 | 57 / 15.5 / 38 | 57 / 15.5 / 38 | quickfind-lists-311、list-anytime、headings-project-mac |
| 分组标题字体 | 14 半粗 | 14 粗体 | 14 粗体 | 同上 |
| 今晚：上一行 / 下一行（量复选框） | 和别的标题一样 | 73 / 43 | 73 / 43 | list-today、slim-mode-mac |
| 今天按项目分组：字体、标题到标题 | 15 粗体，90 | 14 粗体，95 | 14 粗体，95 | today-grouped-mac |
| 计划的日期标题：线 | 在星期右边 | 在数字顶上，从星期左边开始 | 同改后 | list-upcoming、repeat-upcoming-since-323 |
| 计划的日期标题：上一行 / 下一行（到线） | 52.5 / 41（到字） | 60 / 57 | 60 / 57 | 同上 |
| 「显示另外 N 项」 | 14 常规 | 13 中等，离上一行 31 | 同改后 | list-anytime |
| 左 / 右边距 | 约 26 / 12 | 56 / 45 | 56 / 45 | list-today、headings-project-mac |
| 项目备注：标题 / 筛选条 | 28.5 / 28.5 | 35 / 45 | 35 / 45 | headings-project-mac、when-picker-mac |

### 打开的卡片

| 项 | 改前 | 改后 | Things | 来源 |
|---|---|---|---|---|
| 顶 → 标题 → 备注 → When → 截止日 → 底 | 15.5 / 21 / 25.5 / 24 / 17 | 29 / 28 / 57 / 27 / 26 | 同改后 | list-inbox |
| 整张高（有两个日期） | 103 | 167 | 167 | list-inbox |
| 备注 / 日期字号 | 12 / 13 | 14 / 14 | 和正文一样 | list-inbox、checklist-done-mac |
| 展开时标题左右跳 | 2 | 0 | 0 | list-inbox |
| 复选框左边 / 离内容区右边 | 10.5 / 2 | 16 / 29 | 16 / 29 | list-inbox |
| 卡片上 / 下让开 | 16 / 22 | 30 / 45 | 30 / 45 | list-inbox、checklist-done-mac |
| 清单一项 / 圆 | 24 / 14 | 27 / 12 | 27 / 12 | checklist-done-mac |
| 清单第一项上面的线 | 没有 | 有 | 有 | checklist-done-mac |
| 五项清单的卡片高 | 199 | 275 | 275 | checklist-done-mac |
| 右下角图标间距 | 26 | 32 | 32 | checklist-done-mac、quick-entry-mac-user |

### 侧边栏和底栏

| 项 | 改前 | 改后 | Things | 来源 |
|---|---|---|---|---|
| 一行 | 22 | 23 | 23 | list-inbox、list-today |
| 组间距 | 12 | 15 | 15 | 同上 |
| 红绿灯 → 收件箱 | 47 | 47（没动） | 47 | list-inbox（N22） |
| 侧边栏底栏 / 列表底栏 | 36 / 40，列表那边没有线 | 都是 40，线连成一条 | 同改后 | list-today |
| 底栏按钮间距 | 约 40 | 内容区宽的 13.7% | 13.7% | list-today |

### 弹窗

| 项 | 改前 | 改后 | Things | 来源 |
|---|---|---|---|---|
| When：宽 × 高 | 236 × 272 | 218 × 约 245 | 宽 218 | when-picker-mac |
| When：选项行 / 高亮 / 月历一格 | 28 / 26 / 31 × 25 | 24 / 24 / 29 × 21.5 | 同改后 | when-picker-mac |
| When：空着的输入框 | 带框，长提示 | 居中的「When」，没有框 | 同改后 | natural-language-mac-sheet |
| When：打字时 | 系统输入框 | 圆角框，放大镜和 ✕ | 同改后 | natural-language-mac-sheet |
| 快速查找：大小 | 420 × 360 固定 | 278 宽，和内容一样高 | 同改后 | quickfind-mac-poster |
| 快速查找：位置 | 列表正中 | 窗口上沿往下约 38 | 同改后 | quickfind-mac-poster |
| 快速查找：行 | 有组名，部分行没图标，任务不写项目 | 组间一条线，每行有图标，任务下面写项目 | 同改后 | quickfind-mac-poster、mac-quickfind-continuesearch-poster |
| 快速添加：大小 | 560 × 约 145 | 587 × 170 | 587 × 170 | quick-entry-mac-user |
| 快速添加：顶 → 标题 → 备注 → 图标 → 底栏 | 22.5 / 23 / 36.5 / 23 | 32 / 27 / 52 / 25 | 同改后 | quick-entry-mac-user |
| 快速添加：底栏 / 按钮 / 间距 | 40 / 96 × 26 / 8 | 35 / 78 × 24 / 5 | 同改后 | quick-entry-mac-user |
| 快速添加：备注字号 | 12，比标题偏右 2 | 14，和标题对齐 | 同改后 | quick-entry-mac-user |

### 没有照 Things 改的

- 侧边栏的横线和 47pt：用户定的（N22）。
- 复选框 28 × 28、清单圆 24 × 24 的点击范围：比画出来的大，方便点。
- 卡片里的移动箭头、日期上一直显示的 ×、When 里的「清除」、项目头的「+ 添加」行：Errand 自己的（N15、N29）。
- 悬停日历图标离复选框约 6pt、标题图标 24pt、标签胶囊的大小：没有动。
- 深色下打开的卡片和背景很接近，改之前也是这样，没有动。

## 布局测试搬到 AppLookHost

- 新的 `ThingsLayoutTests`（18 个）检查上面表里的主要数字。
- 新的 `AppLookTests` 列出 57 个测试类，分属四个测试包，在 Errand.app 的外观里再跑一遍。名字写错会报错，不会悄悄跑 0 个。
- 平常那一遍也保留。两边结果不同时能看出是哪一边。
- `scripts/swift-test.sh` 因此多花一分多钟。

## 补做 N21、N22、N24 没试的

| 项 | 这次做了什么 | 还差什么 |
|---|---|---|
| 点别的应用关弹窗（N21） | 真的发「别的应用到前台」的系统通知，弹窗全关；说的是 Errand 自己时不关。这次之前只直接调函数 | 在真的屏幕上点一下别的应用（全局鼠标监视器）。锁屏时事件送不到窗口，我用两个小程序试过 |
| 拖到横线下第一个位置（N22） | 指针坐标交给表格自己的拖放入口，从下往上一路拖。落在横线上半、下半、第一行上半截，都到第一个 | 眼睛看插入线画在横线下面 |
| 全屏（N24） | 去掉标题栏，窗口开到 1512 × 982：收件箱离上沿 10pt，侧边栏一整块底色，没有白边 | 真的进全屏。这一项会占用户的屏幕，本来就不该在后台做 |
| 2x 屏（N24） | 内建屏 2x 时，所有测量和探针截图都是 2x | 后来机器接了 1x 外接屏，真实窗口是在 1x 上截的（上一节）；两种缩放下数值一致 |

解锁后截到了真实 app 的窗口并量过（上一节）。**在真的屏幕上点别的应用、真的拖动，我没有做**：那需要把窗口带到前台或占用你的鼠标键盘，规则不允许。这三项靠上面的测试覆盖。

## 路上发现并修掉的

- 卡片的日期下拉列表打字后缩不回去：先设了视图的 frame，它变成约束，窗口就缩不小。去掉那一句就好了。
- 备注打到第二行时，卡片会多长一点：最后一行的行距没算进去。

## revert-check

每次改回一处旧值，跑相关测试，再恢复。

| 改坏 | 失败的测试数 |
|---|---|
| 行高 32 / 带项目名 44 / 分组标题高 34 | 6 / 3 / 3 |
| 今晚上面 29 / 日期标题上面 30 / 显示更多 28 | 1 / 1 / 1 |
| 左边距 26 / 右边距 12 | 1 / 2 |
| 卡片高 103 / 上方 16 / 清单行 24 / 备注行 17 | 2 / 1 / 1 / 2 |
| 侧边栏行 22 | 起初 **0**（容差 1pt 太松），收紧到 0.5 后 1 |
| 侧边栏组间距 12 / 底栏 36 | 1 / 1 |
| When 宽 236 / 选项 28 / 日历格 31 × 25 / 空着也画框 | 1 / 1 / 1 / 2 |
| 快速查找宽 420 / 最长 60 / 圆角 10 | 1 / 1 / 1 |
| 快速添加宽 560 / 文字 40 / 底栏 40 | 1 / 1 / 1 |
| 下拉列表先设视图的 frame | 1 |
| 别的应用到前台不管 | 1 |
| 全屏时上边距不是 10 | 1 |
| 拖到横线上不改到下面 | 起初 **0**（视图和模型各有一层保护，指针也没落在横线上半截）；补了位置、两层一起改坏后 1 |

When 和快速添加的测试是先写、看着失败（39 处）再实现的。快速查找的没有单独看过失败，靠上面三条确认。

## 跑了什么

偏好写入 08:19 由协调者重启 cfprefsd 后恢复（我自己也验证过）。下面的结果都是恢复之后、屏幕解锁时跑的，之前那些不确定的结果作废。

合并 main（到 `25215aa`：N35 打印、N36 角标、N37 拷贝、N39 日志、N40 测试偏好内存化）之后：

- `cargo test --no-fail-fast`：通过 684，失败 0，忽略 4。clippy `-D warnings`、`fmt --check` 干净。
- `scripts/csharp-binding-smoke.sh`：55 个通过。`scripts/app-smoke.sh`：`app smoke: ok`。
- `scripts/swift-test.sh` 两遍，结果相同：**通过 1350，跳过 59，失败 0**。跳过的 59 个全是截图探针，**需要亮屏的显示测试一个都没跳过**。
- 之前列的 12 个显示测试，解锁后正式跑过：合并前两轮全绿（各 1262 通过），合并后两轮也全绿。

中途遇到过的两件事，都查清了：

- 解锁后 `testTheOpenCard`、`testTheChecklistInTheCard` 失败：屏幕亮着时打开的卡片要大约 0.2 秒长到位，测试没等就量了。界面最后的尺寸是对的。改成等行高停稳再量（`b41bc7e`）。
- 有一轮 `SidebarControllerTests.testModifierClicksOnTheDisclosureReachTheModel` 偶发失败：main 的 N40 已经修掉（测试偏好改成内存），合并后不再出现。

### 真实 app 里量了一遍

打包好的 app 用临时库在后台开（`open -n -g`，没有抢前台），`screencapture -l` 截它的窗口。这时机器接的是 1x 外接屏，所以 1 像素 = 1pt，直接量：

| 项 | 真实 app | 期望 |
|---|---|---|
| 收件箱 → 今天 | 37.5 | 38 |
| 今天 → 计划 → 随时 → 某天 | 23.5 / 22.5 / 23.5 | 23 |
| 某天 → 日志（组间距） | 38 | 38 |
| 日志 → 第一个项目（横线那一行） | 53.5 | 54 |
| 两个任务行 | 28 | 28 |
| 复选框离内容区左边 | 56 | 56 |
| 底栏 | 40 | 40 |

图：`docs/things-reference/errand-remeasure-realapp-light.png`。用完的试用进程按自己的路径结束、从 LaunchServices 注销、临时目录删掉，没有建提醒。

## 截图

`docs/things-reference/errand-remeasure-{today,anytime,upcoming,card,checklist,when,quickfind,quickentry}-{before,after}-{light,dark}.png`，共 32 张；另有真实 app 的 `errand-remeasure-realapp-light.png` 和重拍的 `errand-logbook-{lognow,moreitems}-{light,dark}.png`。

在 Errand.app 的外观里画成图，不是截屏，所以弹窗没有阴影和毛玻璃。生成方法：`ERRAND_REMEASURE_SHOTS=<目录> swift test --filter RemeasureShotProbe`。

## 合并 main 之后

main 到 `25215aa`。冲突在 `ChecklistViews`、`TaskListModel`、`TaskRowView`、`QuickAddPanel` 和参照 README，都按「main 的行为 + 我的度量」合：

- 清单的 ✓ 保留 main 按直径缩放的写法（打印用），坐标用我量的小圆。
- 日志的关闭日期、按天分组（`.closedOn`）、`Log Now`、打印、角标都保留 main 的。
- 「取消」「保存」改用 main 的 `FilledButton`，尺寸用我量的 78 × 24；`FooterButton` 删掉。
- 分组标题的空隙用我的一套常量，`.closedOn` 按日期标题算，`.eveningGroup` 和普通分组一样。

N39 报告要的两处，按真实值改了：

| 项 | N39 的值 | 现在 | 依据 |
|---|---|---|---|
| `TaskListModel.logNowHeight` | 66（N39 估计合并后约 47） | **35** | 按钮离行顶 8、高 24；日志第一组是日期标题（39 + 40）。要让按钮下沿到那条线 82pt（Things），行高就是 35 |
| `LogNowView` 按钮左边距 | `12 + ListMetrics.leadingInset` | `ListMetrics.leading`（56） | 和分组标题的字左边对齐 |

`LogbookPagingTests.testLogNowLooksLikeThings` 通过。四张截图重拍了：`errand-logbook-{lognow,moreitems}-{light,dark}.png`。

## 给后面的人

- 和 N34b、N35、N37 可能碰到同一处的：`MainWindowController.swift`、两份 Localization json（删了 `jump_start.placeholder` 和 `quickfind.section.*`）。
- 别的分支如果有写死行高 32 / 44、侧边栏 22 的测试，合并后会失败，改用 `TaskListModel`、`SidebarController` 里的常量。
- 日志的 `Log Now` 那一行现在 35pt（见上）。
