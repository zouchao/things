# J1 报告：所有地方都换成 Things 的官方符号

分支 `j1-things-symbols`，从 main `af43234` 开出。提交范围是 `af43234..` 本报告的提交，没有推送，也没有合进 main。
符号来自 `docs/things-reference/symbols/*.svg`（用户下载的 12 个 32×32 单路径 SVG），颜色按 README 的「Official Things symbols」一节。
DatePicker.swift 归 J3 管，我问过协调者：J1 只改里面的图标那几行（PickerButton 的图片来源、建议行的图标），版面、面板和按键都没动。

## 1. 怎么加载

- SVG 作为 DaybookList 的资源打包：`Sources/DaybookList/Symbols` 是指向 `docs/things-reference/symbols` 的符号链接（和 DaybookCommands 的 `Catalog` 一样），Package.swift 里 `resources: [.copy("Symbols")]`。SVG 仍是唯一的来源，没有拷第二份。
- **没有用 NSImage 读 SVG**：在最低支持的 macOS 13 上，NSImage 读不读得了 SVG 没法保证（我手上只有 macOS 27，验证不了 13），这些符号都是一条（When 是两条）path，只用到 M L H V C S Z，所以新的 `ThingsSymbol.swift` 自己把 `d` 解析成 CGPath（`SVGPath.parse`，还支持 Q / T；遇到弧线 A 就返回 nil，不乱猜），第一次用时读全部 12 个，读出来就不再变。有 `fill-rule="evenodd"` 的按 evenodd 填。
- 打包好的 `Daybook.app` 里有 `Contents/Resources/Daybook_DaybookList.bundle/Contents/Resources/Symbols/*.svg`（我看过 app-smoke 组装出来的包）。
- 彩色的符号（收件箱、今天、计划、随时、某天、日志、今晚）用 Theme 里的颜色 token，画的时候按当时的外观取色，图片不缓存（`cacheMode = .never`），切换深色、浅色后会重新画。
- 单色的符号（原文件是 #414750，包括领域、项目、截止日、重复、When）用模板图，由用的地方的 `contentTintColor` 按 Theme token 着色；也可以 `image(size:tint:)` 直接给一个 token。深色下用的是提亮过的 token（见截图）。
- 每张图的 `accessibilityDescription` 记着是哪个符号（`ThingsSymbol.symbol(of:)`），测试靠它认图。

## 2. 颜色 token

浅色用的就是官方颜色，深色略提亮：

| token | 浅色（官方） | 深色 | 原来浅色 |
|---|---|---|---|
| list-inbox | #1BADF8 | #3DB8F9 | #1C8CF2 |
| list-today | #FFD400 | #FFD91F | #F8C81E |
| list-upcoming | #FF3370 | #FF5687 | #EA3E64 |
| list-anytime | #39A89D | #4DBCB0 | #38A08F |
| list-someday | #CCBF7E | #D6CA8E | #CDB679 |
| list-logbook | #4CBF60 | #5FCA72 | #45B654 |
| evening | #80A4D6 | #92B2E0 | #5E7BC4 |
| list-area | #868B94（灰） | #A7ACB5 | #46AE8A（绿） |

领域在 Things 里是灰色的立方体（list-today.jpg 的侧边栏），所以 `list-area` 从绿色改成了灰色。原来 `list-glyph`（手画图标里的白色部分）已经用不到，删掉了。

## 3. 逐条对照

| 任务单 | 现在 |
|---|---|
| 1 打包 SVG，彩色的保留颜色，单色的按 token 着色 | 见第 1 节 |
| 2 ListIcons：收件箱、今天、计划、随时、某天、日志、领域换成符号 | `ListIcon.symbol` 对应 7 个符号，`draw(in:)` 直接画符号。手画的星、日历、三层、档案盒、书、立方体都删了 |
| 2 项目保留实时的进度饼 | 侧边栏、列表标题、移动弹窗、列表里项目行的进度饼（ProgressPie）没动。`ListIcon.project` 没有进度时还是自己画的灰色细圆圈（移动弹窗用它），因为 Things 的 project.svg 本身带着一块饼（见截图），不适合当“空”的状态 |
| 2 垃圾箱 | Things 没有这个符号，还是原来的描边垃圾桶 |
| 3 今天列表的「今晚」标题前面放月亮 | 新增 `SectionHeaderView.Style.evening`：16pt 的月亮，后面是 14pt 粗体「今晚」，下面一条细线，和 list-today.jpg 的「🌙 This Evening」一样 |
| 4 行：今天的星、今晚的月亮、截止日的旗子、重复箭头 | 都换成符号。旗子用 `deadlineIcon` 着色，箭头用 `repeatArrow` 着色 |
| 4 卡片：When 的日历按钮、截止日 | 右下角的 When 按钮是 Things 的日历，截止日按钮是 Things 的旗子（灰色 fg2）；When 那一行用星 / 月亮 / 计划的日历 / 某天的盒子；截止日那一行用旗子；规则行用重复箭头；日期输入框（I3）前面的图标是日历或旗子。标签、清单 Things 没给符号，还是 SF Symbols |
| 4 分组标题（随时、某天、重复列表里的领域和项目） | 领域是立方体（`list-area` 灰色），项目是 Things 的项目饼（`pie` 灰色）；原来是绿色的 shippingbox 和蓝色的半圆 |
| 5 用 ListIcons 的地方 | 侧边栏、列表标题、移动弹窗、快速查找、菜单栏菜单、Jump Start：ListIconWiringTests 都还是绿的，截图里也看过了 |
| 其他 | 「重复」列表的标题图标、底部工具栏的 When 按钮（模板图，和其他按钮一样是灰色）、Jump Start 里今天 / 今晚 / 某天这几行和月历上今天那格的 ★（模板图，选中时变白）、日期建议行的图标（计划是日历，截止日是旗子，随时是三层），都换成了符号 |

## 4. 测试

先写测试，确认失败（`ThingsSymbol` 不存在，编译不过；接线断言也失败），然后再实现。

- 新增 `DaybookListTests/ThingsSymbolTests.swift`（8 条）：12 个符号都能从包里读出来，边界在 32×32 以内；路径解析能处理相对坐标、省略的命令、紧挨着的负号和小数点、H / V / S，遇到弧线返回 nil；彩色和单色的分法；浅色值等于官方颜色；把图画进位图，取路径里实心的一个点，浅色、深色下都是对应 token 的颜色；着色图跟着外观变，背景是透明的；图片记着自己是哪个符号；SF Symbol 名能对应到符号。
- 新增 `DaybookListTests/ThingsSymbolWiringTests.swift`（4 条）：行上的星、月亮、旗子、箭头；卡片的 When / 截止日按钮和日期行（今天、今晚、计划、某天、截止日）；今天列表的「今晚」标题有月亮，而且在文字前面；领域、项目分组标题用立方体和项目饼，颜色是 `listArea` 和 `pie`。
- 改了 `ListIconsTests`：像素采样点原来是照手画的形状定的，现在改成在符号路径里自己找一块实心的地方，7 个有符号的图标都查一遍；新增一条「哪些图标由符号画」。
- 回退检查：把今晚标题的 `.evening` 去掉，测试变红；把领域的符号去掉，变红；把路径解析里 H 的相对坐标改坏，解析和读包的测试变红；把行上的星、分组标题的图标、When 按钮改回 SF Symbols，对应的 3 条接线测试变红。每次检查完都恢复了。

## 5. 检查结果

- `cd core && cargo test --no-fail-fast`：全部通过；`cargo clippy --all-targets -- -D warnings` 通过；`cargo fmt --check` 通过。
- `scripts/build-xcframework.sh && cd apps/macos && swift test`：跑了两次，都是全绿（DaybookAppTests 192 条里跳过 20 条，其他测试包没有跳过）。
  - 跳过的 20 条：13 个截图探针（没设环境变量）；7 条要求屏幕亮着、没锁的显示测试：CardLayoutTests 的 5 条、`NewTaskUserPathTests.testNewTasksEndedBySidebarClickOrReturnKeepTheirCellsFullHeight`、`PopoverAnchorTests.testOnScreenThePopoverTouchesTheSelectedRow`。跑的时候屏幕是锁着的。
- `scripts/csharp-binding-smoke.sh`：34/34 通过。
- `scripts/app-smoke.sh`：ok（用的是临时副本和临时数据目录，`open -g -n`，没有碰 `~/Applications/Daybook.app`，也没有碰用户数据）。

## 6. 截图

`docs/things-reference/daybook-symbols-{today,anytime,card,card-empty,repeating}-{light,dark}.png`，由新的 `ThingsSymbolShotProbe` 生成（设置 `DAYBOOK_SYMBOL_SHOTS=<目录>` 才会跑）。
屏幕锁着时 `screencapture -l` 只能截到黑图，所以这个探针改成离屏画：用 `cacheDisplay` 把窗口的视图层级画进位图，所以图上没有系统标题栏的红黄绿按钮。另外，锁屏时表格的行高动画不会走完，所以两张卡片图是把展开的那一格按模型的高度单独画出来的。
旧的 `ListIconsShotProbe` 还是用 screencapture，锁屏时截不了；`daybook-icons-*.png` 这次没有更新，以新的 `daybook-symbols-*` 为准。

## 7. 没做的、要注意的

- 标签、清单、提醒铃铛、移动箭头、＋、搜索：Things 没有提供这些符号，还是 SF Symbols。
- Things 的 project.svg 是一个固定份额的饼；进度要跟着变，所以所有项目的位置都还是 ProgressPie，只有分组标题用了这个符号（Things 的分组标题也是固定的饼）。
- 这些 SVG 只能在这个自用的克隆里用（README 里写了），不能拿去公开发布。
