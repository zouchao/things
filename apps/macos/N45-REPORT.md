# N45 报告：今天、计划、明天里的日历事件（Things 的 Calendar Events）

分支 `w-n45`，从 main `7bf0a4e` 开出。没有推送，也没有合进 main。
五步提交：`f3dfc37` 模型、`4547818` 事件库与服务、`9f0d2ab` 设置与接线、`950cf57` 计划补天与截图、
`4f88a71` 试用阶段与文档；`1680406` 只改了报告里的字。
**N45b 收尾**：`86840d3` 把 main `f3b1930`（N43）合了进来，之后一条处理明天事件块的位置并补测试、截图和报告。
**N45c 收尾**：`7267950` 把 main `3bf8dec`（N44）合了进来（两份 README 有冲突，两边都保留），
`bc66960` 在多胶囊筛选条下重量了事件块的位置、确认特殊列表不显示事件，并补了两张截图。
完整范围在 worker_done 里。
**N45d 收尾**：`7c0f684` 修了灰底块取色测试在深色外观下的真失败（测试比色的方法不对，应用没画错）。
完整范围在 worker_done 里。

这件事的出处是 N34 报告里的一句「没有日历事件：Errand 没有接日历」。这一版接上了。

## 合并 main（N45b）

main 到了 `f3b1930`（N43：核心新命令 `delete_forever` / `set_completion_date` / `set_creation_date`、`find_items`、
契约 `shortcuts_gaps.json`、ErrandIntents 接线、Localization 新键）。`git merge main` **没有冲突**，
自动合并了 `README.md`、`docs/things-reference/README.md` 和两份 Localization json。逐项核对过：

- **文案键两边都在**：zh-Hans 和 en 各 871 个 = 原来的 826 + 日历 21 + N43 的 24，
  两边的新增键一个不少，也没有多出来的键，两种语言的键集合完全一致。
- README 里「快捷指令与 Siri（N41 / N43）」和「日历事件（N45）」两节都在；参照 README 里 N43 和 N45 两节都在。
- 日历这边多在应用侧，N43 多在核心和快捷指令侧，`Row.Kind` 的新 case 没有碰到 N43 的新代码。
- 合并后重跑了全部检查（见下），核心 716 通过、Swift 1583 个用例全绿。

## 合并 main（N45c）

main 到了 `3bf8dec`（N44：多胶囊标签筛选条——普通点按单选、⌘-点按加选、全部 / Esc 清空、窄条保留选中项；
只读的特殊列表 `PageKey::Items`；`ListQuery.tags` 交集；`errand://show?ids=`）。
`git merge main` **两处冲突，都在 README**，两边都保留：

- `README.md`：N44 的「特殊列表与多标签筛选」和 N45 的「日历事件」两节都要，按任务号排（N42 → N44 → N45）。
- `docs/things-reference/README.md`：同样两节都留，顺序一致。
- 代码**没有冲突**：`TaskListModel` / `TaskListView` / `PrintDocument` / `Localization` 都自动合上了。
  文案键 zh-Hans 和 en 各 **872 个** = N45b 后的 871 + N44 的 1，两边的键一个不少、没有重复、两种语言一致。
- 日历和 N44 真正相遇的两处，都验过（见下）：**多胶囊筛选条下的事件块位置**、**特殊列表不显示事件**。

### 多胶囊筛选条下重量了一遍

`CalendarLookTests.testTheEventBlockStaysBelowTheTagFilterBar`（N45b 写的）在 N44 合入后**照样通过**。
另补一个更强的用例 `testTheEventBlockStaysBelowSeveralSelectedPills`：真的在条上点——
第一下普通点按，第二、第三下 ⌘-点按——选中三个标签，然后量：

- 三个胶囊都是实心，`header.selectedTags` 是 3 个；任务是交集（1 条），**事件仍是 3 条**（事件不跟着标签筛掉）。
- **条不换行**：`TagFilterBar` 的高度还是 24（胶囊自己 20），放不下时选中的留在条上、其余进 ···；
  `ListHeaderBar` 给头部留的高度也不随选中个数变（16 + 43 = 59）。所以「条变高」在这版实现里不会发生，
  能变的只是条上画多少个胶囊——两种情况都量了。
- **逐个胶囊**换算到内容视图坐标：都在表格上面，且**没有一个和表格矩形相交**；第一行事件的上沿也在条的下沿之下。
- 窗口从 900 收窄到 420（条放不下、··· 出现、选中的三个都还在条上）以后，上面每一条再量一遍，结论一样。

撤回检查：把 `ListHeaderBar` 的高度改成永远是「没有筛选条」的 17（等于头部不给筛选条留位置），
新用例**红了 18 处**（宽窗口和窄窗口下每个胶囊都压到表格），而 N45b 那个旧用例照样绿——
旧用例只比「条和表格」，新用例比「每个画出来的胶囊和表格」，确实更严。放回来全绿。

### 特殊列表（N44 的「显示的项」）不显示事件

`PageKey::Items` / `ViewID.items` 是「成员就是这几个 ID」的只读页，不是某一天的页，所以不该有日历事件。
两层都是白名单，`.items` 自然落在外面：`TaskListController.showsEvents` 只认今天 / 计划 / 明天 / 某一天，
`TaskListModel.placeEvents` 也只给这四种摆事件。新测试
`CalendarListControllerTests.testTheShownItemsPageHasNoEventsAndNeverAsksTheCalendar` 确认：
日历里有今天的事件时打开特殊列表，**0 行事件**、成员还是给定的那两项按给定顺序，
而且**没有再问日历要**（`dayListOpened` 的计数不变）——所以打开它也不会带出权限询问。
撤回检查：把 `.items` 加进这两处白名单，这个测试红了 3 处。放回来全绿。

## 明天事件块的位置：查过了，保留在标签筛选条下面

原来这一条列在「和 Things 还不一样的」里：3.11（2019）的配图 `quickfind-lists-311.png` 里，
明天的顺序是**标题 → 事件块 → 标签筛选条 → 待办**，而 Errand 是**标题 → 标签筛选条 → 事件块 → 待办**。
按要求又查了一遍更新的图和发布说明（2026-12-28，curl）：

- **发布说明 3.15.8（2021-11-19）：「Fixed a bug that caused the tag filter bar to appear in the wrong
  location in the Tomorrow list.」** 就在那张 3.11 配图两年之后，专门修了「明天里筛选条位置不对」。
  同一版还有「Improved drag & drop behavior in the Tomorrow list」。
- **3.15.7**：「Fixed a crash that could occur when trying to drag content **above** the tag filter bar」——
  筛选条是内容区的最上面。
- **最新的计划配图和视频里，筛选条就在标题正下面**：`dates-upcoming.jpg`（2026-08）、
  2026-08 的 `macos-usingdates.mp4`（存了一帧 `things-upcoming-tagbar-2026.png`）都是
  标题 → 筛选条 → 日期标题 → 行。明天就是计划里那一天单独成页，没有理由只有它把筛选条往下挪。
- **今天根本没有标签筛选条**：`list-today.jpg`、`dates-today.jpg`（2025-10）、2025-11 的
  `mac-quickfind-navigation.mp4`、2026-08 的两个视频里，今天都是标题直接接行。所以「今天那张图对不上」
  不是布局变过，是今天这一页就没有筛选条。
- **找过更新的明天配图，没有**：2803583、2978194、4001304、2803579（`dates-alllists.jpg` 是 iOS 侧边栏）、
  2803584 的三个 Mac 视频（2025-11 的导航 / 快速查找 / 继续搜索，2026-08 的特殊列表）以及整页 Mac 发布说明都翻了，
  明天那一页仍然只有 2019 年那张图。

**结论：保留现状**（事件块在筛选条下面）。理由是 3.15.8 把「明天里筛选条位置不对」当 bug 修了，
而所有更新的图里筛选条都在标题正下面；照 3.11 那张图把事件块挪到筛选条上面，等于把两年后被修掉的那个样子做回来。
**这是推断，不是原文**：发布说明没说哪个位置才是「wrong」。要是以后拿到 2021 年之后的明天配图，按图改。

新截图 `errand-calendar-tomorrow-tags-{light,dark}.png` 把这个顺序画出来了（标题 → 全部/跑腿/Office → 灰底事件块 → 待办）。

**和 N44 的多胶囊筛选条**：事件是表格里的行，表格整体排在头部（标题、备注、筛选条）下面，
所以筛选条变高、换成多胶囊、换行，都只会把表格往下推，不会压到事件块。
测试 `CalendarLookTests.testTheEventBlockStaysBelowTheTagFilterBar` 在真窗口里量了这件事：
筛选条出现时表格上沿在筛选条下沿之下，选了标签筛选以后事件一条不少（3 条）、位置关系不变。
**N44 已经合进来（N45c），这个测试照样绿**，并且补了选中三个标签、窄到放不下的更强用例，见上面「合并 main（N45c）」。
新截图 `errand-calendar-tomorrow-multitag-{light,dark}.png`：标题 → 全部 / 跑腿 / Office / 本周（后三个都实心）
→ 灰底事件块 → 待办。

## 深色外观下的取色坑（N45d）

协调者合并检查时 `CalendarLookTests.testTheGreyBlockLinesUpWithTheCheckboxColumnAndTheRules` 红了 5 处
（89–92 行四个取色断言 + 97 行的 gap 底色），别的日历测试都过。代码和 w-n45 零差异。

**复现**：本机外观设的是「自动」（`AppleInterfaceStyleSwitchesAutomatically = 1`），傍晚自动切到深色
（`AppleInterfaceStyle = Dark`）。这个测试不设外观、跟着系统走，所以在深色系统上一跑就红，和报告里
白天那几轮全绿并不矛盾——**测试本身把系统外观当成了隐含输入**。

**查根因**（systematic-debugging：先量，不先改）。写了一个临时诊断，把外观分别定成系统 / 浅色 / 深色，
打印窗口和表格的 `effectiveAppearance`、`Theme` token 在绘图外观里解析的值、位图的色彩空间、
以及采样点的**原始分量**和**转成 sRGB 之后**的分量。深色下量到：

| 采样点 | 位图原始分量 | 转成 sRGB 后 | `Theme` token（深色） |
|---|---|---|---|
| 块里（左 / 右） | 0.1490 / 0.1529 / 0.1686 | 0.1979 / 0.2036 / 0.2227 | `eventBlock` 0x26272B = 0.1490 / 0.1529 / 0.1686 |
| 块外、块下面的空 | 0.1176 / 0.1216 / 0.1333 | 0.1568 / 0.1626 / 0.1778 | `bg` 0x1E1F22 = 0.1176 / 0.1216 / 0.1333 |

浅色下同样量了一遍：块里原始 0.9647 / 0.9686 / 0.9725（= 0xF6F7F8），转换后 0.9719 / 0.9751 / 0.9782；
块外原始 1.0，转换后还是 1.0。

**根因：测试跨色彩空间比色，应用两边都画对了。**

- `bitmapImageRepForCachingDisplay(in:)` 给的位图标的是 `NSCalibratedRGBColorSpace`（gamma 1.8），
  但里面写进去的就是 AppKit 画的 **sRGB 数字**——原始分量和 token 一模一样，一位不差。
- 测试原来对采样出来的颜色再做 `usingColorSpace(.sRGB)`，等于把这些数字当成 gamma 1.8 的值又换算一遍：
  深色 0.1176 → 0.1568（**+0.039**，超出 0.02 容差），0.1490 → 0.1979（+0.049）；
  浅色 1.0 → 1.0（0），0.9647 → 0.9719（**+0.007**，藏在容差下面）。
  **同一个坑，浅色看不见、深色才露出来**，所以它不是「深色渲染 bug」，是取色方法的 bug。
- 期望色那一侧 `Theme.bg` / `Theme.eventBlock` 本来就是 sRGB（`NSColor(srgbRed:…)`），
  `usingColorSpace(.sRGB)` 对它是空操作——两边一个转了一个没转，比的就不是同一个空间。

**修法**（只改测试，应用一行没动）：

1. **外观显式定住，浅色深色各跑一遍**：`for name in [.aqua, .darkAqua]`，`NSApp.appearance` 和
   `window.appearance` 都设，并断言 `table.effectiveAppearance.bestMatch(...)` 真的是那一个。
2. **不跨空间比**：直接比位图里的分量（就是画进去的 sRGB 数字），不再对采样色做 `usingColorSpace`。
3. **期望色在窗口的外观里解析**：放进 `table.effectiveAppearance.performAsCurrentDrawingAppearance`。
   直接解析拿到的是「当前绘图外观」——没画过东西时是系统外观，画过之后又可能是上一次绘制留下的那个，
   都不等于这一页窗口的外观。仓库里 `ThingsSymbolTests.srgb(_:_:)` 就是这个写法，照它来。
4. **把量到的颜色本身也钉住**（0xF6F7F8 / 0x26272B、0xFFFFFF / 0x1E1F22）。原来只比「画出来的和 token 一致」，
   改了 token 两边一起变、测试照样绿——这是做撤回检查时发现的（见下），所以补上值本身的断言。

**撤回检查 4 处，都真的红了**：

| 改回旧样子 | 结果 |
|---|---|
| 采样色再 `usingColorSpace(.sRGB)` | 深色那一遍红 5 处（浅色仍然绿——正是原来的假绿） |
| 期望色不放进 `performAsCurrentDrawingAppearance` | 深色那一遍红 7 处（拿到的是上一遍浅色留下的绘图外观） |
| 把 `Theme.eventBlock` 深色值改成 0x36373B | 红 1 处（新加的值断言抓住了） |
| 把块底写死成浅色 `Theme.rgb(0xF6F7F8)` | **深色那一遍红 2 处，浅色绿**——真的深色渲染 bug 现在抓得住 |

一处没做成的撤回：只把 `Theme.eventBlock` 的**浅色**值改掉（0xF6F7F8 → 0xE6E7E8），测试照样绿——
因为画的和期望用的是同一个 token。这就是上面第 4 条要补值断言的原因，补完再改深色值就红了。

**浅色深色都过**：`swift-test.sh --filter CalendarLookTests` 在深色系统上 5 个测试全过；
整套里 `AppLookTests.testTheMainWindow` 把这个类在 Errand.app 的外观里又跑一遍，也过。
另外重拍了 14 张日历截图，**一个字节都没变**（探针本来就显式定外观，应用没改）。

## 哪些是 Things 的，哪些是 Errand 自己的

| | Things | Errand |
|---|---|---|
| 今天最上面显示事件 | 有 | 照着做 |
| 计划里每一天最上面显示事件 | 有 | 照着做 |
| 明天显示事件 | 有（3.11 的配图） | 照着做 |
| 今晚单独显示事件 | 没有（它是今天最下面的一段） | 也没有 |
| 设置 › 日历事件：总开关 + 逐个勾选日历 | 有 | 照着做 |
| 只读、不发给日历、不同步、不进小组件、不算角标 | 是 | 照着做 |
| 已拒绝的事件不显示 | 是（3.0.3） | 照着做 |
| 点事件打开 Apple「日历」 | 是（用 AppleScript，要「自动化」权限） | 也打开，但用 `ical://`，**不要再要一次权限** |
| 某一天的页（`day:`）显示事件 | 没有这种页 | **Errand 自己的**，和明天一样 |
| 跨天事件后面几天画小竖条 | 不知道 | **自己定的** |
| 设置页按账户分组、日历前加颜色点 | 不知道（没有配图） | **自己加的** |
| 第一次打开开关时默认全选日历 | 不知道 | **自己定的** |
| 标签筛选时事件照常显示 | 不知道 | **自己定的** |
| 深色下把日历颜色往白里调三成 | 不知道（Things 也提亮，算法未知） | **自己定的** |
| 计划里「只有事件、没有任务」的那一天也出现 | 文章说计划是按天看一周 | **Errand 补的**（核心只给有任务的那一天） |
| 被拒 / 受限时的文案 | 不知道原文 | **自己写的**，Things 的说法只找到了「点事件」那一条 |

## Things 怎么做（2026-12-28 用 curl 取）

支持文章 **2803583「Connecting Your Calendars」**、**2978194「Troubleshooting Calendar Integration」**、
**4001304「An In-Depth Look at Today, Upcoming, Anytime, and Someday」**、**3340494「Troubleshooting the Badge Count」**，
以及 Mac 发布说明（3.0.0、3.0.3、3.15.8）。原文和细节写进了 `docs/things-reference/README.md` 的 Calendar events 一节。

- **哪些列表有**：4001304 说今天「see today's calendar events **at the top**」；3.0.0 说「at the top of your Today list,
  and **for each day in Upcoming**」，并且「Your to-dos follow, with a discrete section at the bottom called This Evening」——
  所以**今晚不单独有事件**。明天也有：3.11 博客的配图 `quickfind-lists-311.png` 里，灰底事件块就在标题和标签栏之间。
- **怎么打开**：2803583，Mac 是「Things → Settings → **Calendar Events**」，先勾
  「**Show Calendar Events in Today and Upcoming lists**」，再勾要看的日历。站上没有这一页的配图。
- **只读、单向**：「Things never imports data from Apple Calendar」「Things does not send your to-dos to Apple Calendar」；
  只和 Apple「日历」通信，Google / Exchange 要先同步进 Apple 的应用；不经 Things Cloud 同步，每台设备各自打开。
- **点一下**：打开 Apple「日历」（2978194：「macOS will always open Apple Calendar for you」）。Mac 上这件事要
  「自动化」权限，文章让用户去系统设置 › 隐私与安全性里同时看「日历」和「自动化」两栏。
- **不算数**：3340494「**Calendar events do not count towards the badge**」。`list-today.jpg` 也对得上：
  5 条今天的待办 + 3 条今晚，侧边栏「今天」写 7，4 条事件不在里面。小组件里也不显示事件（2803583 说技术上保证不了新鲜度）。
- **不显示的**：3.0.3「We now hide Calendar events that have been declined」。
- **刷新**：本机在「日历」里改了，「very quickly」就反映出来；第三方服务要绕一圈，慢一些。

### 行的样子（量自官方配图）

`quickfind-lists-311.png` 是尺子（1px = 1pt，见 README 的 Sizes 一节），`list-today.jpg`（1.45 px/pt）、
`list-upcoming.jpg`（1.29 px/pt）复核：

| 量到的 | 值 | 从哪儿 |
|---|---|---|
| 事件行距 | 16 | 311 里四行 64；today 图 22px ÷ 1.45 ≈ 15.2 |
| 事件字号 | 13 | 311 里「10:00」数字高 9px，同图待办 14pt 的字高 10px |
| 灰底块上下内边距 | 8 | 311 里块高 80 = 4×16 + 8 + 8 |
| 块左边到内容 | 10 | today 图 15px ÷ 1.45 |
| 全天小竖条 | 3 × 8 | 311 里 3px 宽；today 图 12px 高 ÷ 1.45 |
| 竖条到标题 | 4 | 311 里 117–119 是条，124 起是字 |
| 时间到标题 | 6 | 311 里「10:00 AM」到 172，标题 178 |
| 灰底块的左右 | 和复选框、分组标题的线同一条 | today 图块 456…1196，复选框 456，线右端 1197 |
| 底色 | `#F6F7F8` | 311 里 (246,247,248) |

- 今天、明天：**一整块浅灰圆角底**，在待办上面。计划里**没有灰底**，直接排在每天标题下面。
- 行里先是**日历颜色的开始时间**（系统的短时间格式，24 小时制写「07:00」，12 小时制写「10:00 AM」），
  再是**灰色的标题**。没有复选框、没有结束时间、没有地点。
- **全天**：时间的位置换成日历颜色的小竖条。全天和跨天的排在最前，其余按开始时间。
- 标题**不对齐成一列**：全天的标题紧跟竖条，有时间的紧跟时间。

**查不到的**（文章、发布说明、配图都没有）：跨天事件在后面几天怎么画（3.0.0 只说「improved how multi-day events are displayed」）；
标签筛选时事件在不在；第一次打开开关时是不是全选；被拒 / 受限那一页的原文；3.15.8 修过的
「Calendar Events banner」是什么（大概是劝你打开这个功能的横幅）。这些都按 Things 的画法自己定，见上表。

## Errand 的做法

### 1. 分层：核心不碰系统数据

- `ErrandStore/CalendarEvents.swift`：值类型（`CalendarEvent`、`CalendarInfo`、`CalendarColor`、`CalendarAccess`）和两个契约
  —— `CalendarEventStore`（事件库）和 `CalendarEventsProviding`（列表要的那一点）。还有纯函数 `CalendarDay`：
  按本地日切分、跨天判断、排序、过滤。**Rust 核心、表、FFI 一行没动。**
- `ErrandPlatform/SystemCalendarStore.swift`：真的 `EKEventStore`。macOS 14+ 用 `requestFullAccessToEvents`，
  13 上用 `requestAccess(to:)`；只写入权限（`writeOnly`）读不到事件，按拒绝处理。
  `EKEventStoreChanged` 到达时先 `reset()` 再通知（系统建议变更后清缓存）。
  重复事件的 `calendarItemIdentifier` 是整条规则的，所以 id 里带上开始时刻，才分得清每一次出现。
- `ErrandApp/CalendarService.swift`：权限、按天缓存、订阅、点击。测试注入假的事件库。
- `ErrandList/CalendarRows.swift` + `CalendarEventView.swift`：摆行和画行。
- 列表只多了一个属性：`TaskListController.calendar`。设上就订阅，`detach()` 时退订。

### 2. 权限：只问一次，绝不循环

默认**关着**（和 Things 一样）。只有三种情况会问系统，而且一次运行里只问一次（`asked` 记号）：
用户打开总开关、功能开着时第一次打开按天显示的列表、功能开着时打开日历设置页。

- 已经**拒绝或受限**：不再问。拨开关会**退回关着**，设置页写清楚去哪儿打开，并给一个**用户自己点的**
  「打开系统设置」按钮（`x-apple.systempreferences:…Privacy_Calendars`）。应用从不自己打开系统设置。
- 请求挂起时设置页写「等待授权…」。
- 用户没给：开关自动退回关着。
- 冒烟测试（`--smoke`、`--smoke=write/verify`）**不构造日历服务**，一步系统日历都不碰，和提醒一样。

`Info.plist` 加了 `NSCalendarsFullAccessUsageDescription`（14+）和 `NSCalendarsUsageDescription`（13），中英各一句。
应用不沙盒化，所以**没有动 entitlements**。

### 3. 设置 › 日历事件

「提醒」后面多一页「日历事件」（图标 `calendar`）：总开关、说明、权限状态一行、被拒 / 受限的说明、
按账户分组的日历勾选列表（每行一个颜色点 + 勾选框）、状态提示、「重新读取」。
读不到日历时不列日历，也不说「去添加账户」——上面已经说明了权限。

**偏好存哪儿：本机 `UserDefaults`，不进核心的 settings 表。** 理由：
Things 明说日历数据不同步、每台设备各自打开；日历标识符只在这台 Mac 上有意义，
而核心的 settings 表会随库同步、备份、被 Windows 版读到。这和「提醒」的偏好（`ReminderPreferences`）是同一套做法。

试用库（`ERRAND_DATA_DIR`）的键加上按库路径算的前缀 `lib-<sha256 前 12 字节>/`，和 `ReminderNamespace` 一样：
冒烟测试、并排试用和正式应用共用 bundle ID，不能把试用时打开的日历留给用户。
**不另建 UserDefaults 套件**（N40 的教训：套件由 cfprefsd 管，建多了会拖坏整个账户的偏好）。

勾选的默认值：没勾过 = 全选（刚打开开关就该看到日程）；用户动过任何一个勾选框以后存的就是明确的集合，
之后新加的日历默认不显示。这一条 Things 没写，是 Errand 自己定的。

### 4. 列表

- **今天**（含按项目 / 领域分组的今天）：一整块灰底，在所有分组上面。
- **计划**：每一天标题下面、任务上面，没有灰底。**只有事件、没有任务的那一天也要出现**——
  核心只给有任务的那一天，所以列表模型自己补一个日期标题（`placeUpcomingEvents`），
  日子组仍在月份组前面，顺序不变。这是为了让「明天有个会但没有待办」也能在计划里看到。
- **明天**、**某一天的页**：和今天一样，一整块灰底。
- 别的列表（收件箱、随时、某天、日志、垃圾箱、标签、重复、有截止日期、所有项目、笔记、
  N44 的特殊列表「显示的项」）**不显示事件**，也不去问日历要。
- 行高：一行 16，灰底块两头各加 8，块下面到第一个任务 28；计划里最后一行事件到第一个任务 8。
- 时间用系统的短时间格式（`DateFormatter` `.short` + 当前语言），所以中文写「07:00」、英文美式写「10:00 AM」。
- 跨天事件在覆盖到的每一天各出现一次；**后面几天不写时间，画和全天一样的小竖条**（自己定的）。
  结束正好落在某天零点的事件不算进那一天。
- 已取消、本人已拒绝的不显示。

### 5. 只读

事件是新的行种类 `.event`，不是任务：

- **不能选中**（`shouldSelectRow` 和 `model.select` 都只认任务），**不能展开卡片**，**不能拖**（`move` 只搬任务）。
- **⌘A、⌥↑/⌥↓、⇧↑/⇧↓** 都走 `taskRows`，跳过事件。
- **不算数**：侧边栏计数、图标角标都来自核心，事件根本不进核心。
- **不复制、不打印**：复制走选中项；打印是重新查一遍数据源另建模型，本来就没有事件行。
- 悬停不画底色（灰底块是它自己的）。
- **标签筛选时事件照常显示**：事件不是待办、也没有标签，把一天的日程筛掉会失去上下文。Things 怎么做查不到，这是 Errand 自己定的。
- ⌘N 在什么都没选时仍然落在事件**下面**的第一个分组里。

### 6. 刷新

- `EKEventStoreChanged` → 清缓存 → 通知订阅者 → 列表重查。
- 过了零点 / 唤醒 / 时区变化：`DayClock` 那一步调 `calendar?.dayChanged()`，缓存作废，今天和计划换到新的一天。
- 设置里改开关或勾选：同样清缓存重查。

### 7. 点一下

打开 Apple「日历」里那个事件：`ical://ekevent/<id>?method=show&options=more`（「日历」注册了 `ical` scheme）。
**没有用 AppleScript**：Things 那样做要再要一次「自动化」权限（2978194 的排错步骤里就有这一栏），
Errand 不想为「看一眼」多要一个权限。系统不认这个链接时退回直接打开「日历」应用。
链接的拼法有单测；**试用里没有真的点过**——那会把「日历」带到前台，任务书不许抢前台。

## 测试和检查

先写测试、看着失败，再实现（列表模型那一批是编译失败 → 断言失败 → 通过；服务和设置页是先写实现后补测试，
用下面的撤回检查补上「测试真的会失败」这一环）。

**新增 62 个测试**：

- `ErrandListTests/CalendarEventsTests`（23）：今天摆位与灰底块、全天 / 跨天 / 定时的排序、时间和颜色、读屏文案、
  12 小时制、块高、没有事件时列表不变、跨天覆盖与零点边界、已取消 / 已拒绝、计划里每天摆位、
  只有事件的那一天、月份组仍在后面、明天和某一天、别的列表不显示、分组的今天、
  不能选 / ⌘A / 拖动 / ⌘N 位置 / 重查保留 / 跨日。
- `ErrandListTests/CalendarListControllerTests`（10）：真表格上画得出来、不能选、⌘A 只拿待办、
  计数不变、点击打开日历且不选中、日历变了重查、零点换天、打开列表才通知日历、`detach` 退订、打印和复制不带事件、
  **特殊列表不显示事件也不问日历**（N45c）。
- `ErrandAppTests/CalendarServiceTests`（16）：默认关且不问权限、全选与取消、全不选、偏好持久化与新日历、
  权限只问一次、被拒后再也不问、受限、已拒绝时拨开关退回、缓存、跨日、跨天、点击链接、试用库偏好隔离。
- `ErrandAppTests/CalendarSettingsTests`（8）：开关、日历列表与勾选、取消后持久、全不选的提示、没有日历的提示、
  被拒的说明与按钮、受限的说明、未决定时的「去授权」。
- `ErrandAppTests/CalendarLookTests`（5）：行高 16 / 内边距 8 / 块下 28，灰底块的左右边和复选框、线对齐
  （**取像素比色，浅色深色各一遍、颜色值也钉住**，N45d），计划里没有灰底，
  **标签筛选条出现时事件块仍在它下面、筛选后事件一条不少**（N45b），
  **⌘-点按选中三个标签、窄到放不下时逐个胶囊都不压表格**（N45c）。
  已加进 `AppLookTests`，**在 Errand.app 的外观里也跑一遍**（N24）。

**撤回检查 18 处**，每一处都真的红了，放回来全绿（N45d 那 4 处单列在上面那一节）：

| 改回旧样子 | 红了的测试 |
|---|---|
| 今天不插事件行 | CalendarEventsTests |
| 选中不再只认任务 | CalendarEventsTests |
| 计划不补只有事件的那一天 | CalendarEventsTests |
| 跨天后面几天也写时间 | CalendarEventsTests |
| 不过滤已取消 / 已拒绝 | CalendarEventsTests |
| 去掉块下面到任务的空 | CalendarLookTests |
| 去掉「只问一次」的记号 | CalendarServiceTests |
| 被拒时开关不退回 | CalendarSettingsTests |
| 不按勾选过滤日历 | CalendarServiceTests |
| 不监听日历变更 | CalendarServiceTests |
| 试用库偏好不加前缀 | CalendarServiceTests |
| 接上日历时不算「打开了列表」 | CalendarListControllerTests |
| 头部不给筛选条留高度（N45c） | CalendarLookTests（多胶囊用例，18 处断言） |
| 特殊列表也摆事件、也问日历（N45c） | CalendarListControllerTests（3 处断言） |
| 采样色跨色彩空间比（N45d） | CalendarLookTests（深色那一遍 5 处） |
| 期望色不在绘图外观里解析（N45d） | CalendarLookTests（深色那一遍 7 处） |
| 深色块色值漂移（N45d） | CalendarLookTests（1 处） |
| 块底写死浅色（N45d） | CalendarLookTests（深色那一遍 2 处） |

最后一条是写测试时**真的发现的 bug**：应用启动时列表先开着、日历后接上，原来那一下不会触发权限请求，
要等用户换一次列表才问。现在接上日历时如果开着按天显示的列表，也算一次「打开」。

### 真实 EventKit 的试用

只在这一次试用里碰系统日历，命令是任务书要求的形式：

```sh
open -n -g /tmp/n45-trial5/Errand.app --env ERRAND_DATA_DIR=/tmp/n45-trial5/data \
     --stderr /tmp/n45-trial5/stderr.log --args --smoke=calendar
```

为此给 `SmokeRun` 加了一个**显式**的 `--smoke=calendar` 阶段（默认的 `write` / `verify` 一步系统日历都不碰，
`scripts/app-smoke.sh` 没有改）。它只记数量和形状，**不把用户日历里的标题写进日志或报告**。

- **第一次跑（15:43）**：`access before = notDetermined`，打开开关后系统弹出日历权限框；
  等了 20 秒没人回答，日志记 `still_asking=true`、日历 0 个。第二次（15:44）同样。
- **用户答应以后（15:47 起）**：`access = granted`，**7 个日历、3 个账户**读得到。
- 今天（2026-12-28）和明天用户日历里没有事件；往后扫，**+4 天（2027-01-01）有 2 个全天事件**，
  摆出 2 行、都是小竖条、在待办上面（`above tasks = true`）。
- 往后 90 天没有定时事件（`no timed event in the next 90 days`），所以**定时事件的真实数据没验到**，
  那条路径由假事件的测试覆盖。
- **合并 main 之后又跑了一次**（`--smoke=calendar`，同一个试用库）：`access before = granted`、
  `still_asking=false`——**没有再弹授权框**；仍是 7 个日历 / 3 个账户，+4 天那天 2 个全天事件、2 行、在待办上面。
- **N44 合并之后又跑了一次**（`/tmp/n45c-trial`，同样 `open -n -g … --args --smoke=calendar`）：
  `access before = granted`、`still_asking=false`——**没有再弹授权框**；7 个日历 / 3 个账户，
  今天和明天 0 个事件，+4 天 2 个全天事件、2 行、小竖条、在待办上面，90 天内仍没有定时事件；
  跑完 `enabled = false`，进程自己退出，没有留下试用进程。
- 跑完把试用库的开关关回去（`enabled = false`）。试用只写 `lib-<digest>/calendar.enabled` 这一个带前缀的键，
  **没有读改用户自己的任何偏好键**；`~/Applications/Errand.app`、`~/Library/Application Support/Errand` 全程没碰。
  试用没有新建任何待办，所以没有占用系统的 100 条待触发名额（N25）。
- 试用窗口全程 `orderBack` / 不激活；没有打开过系统设置；没有点过事件行（会把「日历」带到前台）。

**GUI 复核没做成**：试用进程的窗口在另一个 Space 上，辅助功能读不到（`orca computer` 明确说不许自己
`--restore-window`）。所以设置页和列表的真实外观是靠 AppLookHost 的截图和像素测试核对的，不是在试用窗口里点的。

### 各项检查

N45d 修完之后在**深色系统外观**下**全部重跑**（N45c 那几轮是白天浅色下跑的），下面括号里是前几轮的数：

- **核心** `cargo test --no-fail-fast`：**735 通过、0 失败、4 忽略**（N45b 时 716，N45 时 692）。
  `clippy --all-targets -- -D warnings` 干净，`fmt --check` 干净。N45 本身没有改核心，多出来的是 N43 / N44 的。
- **`scripts/swift-test.sh` 两遍**（交付的代码上连跑两遍）：每遍 **1622 个用例，1558 通过、0 失败、64 跳过**
  （N45b 时 1583 / 1520 / 63，N45 时 1567 / 1505 / 62）。64 个**全部是截图探针**
  （没设 `ERRAND_*_SHOTS` / `ERRAND_SCREENSHOT_DIR` 就跳过，其中一个是 `JumpStartScreenshot`），
  **没有一个是因为屏幕锁着而跳过的**——`CardLayoutTests`、`NewTaskUserPathTests` 等显示测试都真的跑到了。
  两遍的数完全一样。
- **碰到一次别人的定时抖动，记在这里**：这两遍之前还跑过两遍，第二遍
  `ThingsLayoutTests.testQuickFind` 红了一次——`RunLoopWait.until`（上限 2 秒）等快速查找的异步搜索没等到，
  整个用例跑了 4.98 秒。单独跑这个用例 3 次全过、每次 0.93 秒，所以是**整套连跑时的负载抖动**，
  不是这次改动引起的（N45d 只改了 `CalendarLookTests`，应用代码一行没动，那个用例也不读外观）。
  之后重跑的两遍都全绿。这个 2 秒的等待属于 N38 的布局测试，本任务没有动它。
- **`scripts/csharp-binding-smoke.sh`**：**58 通过**（N45b 时 56，N45 时 55；N44 加了两个契约回放）。
- **`scripts/app-smoke.sh`**：通过。
- **`scripts/unused-l10n-keys.py --check`**：没有多余的键，两种语言的键一致（合并后 **872** 个键）。

### 截图

浅色、深色各一张，**在 Errand.app 得到的外观里拍**（AppLookHost，假事件）：

```
docs/things-reference/errand-calendar-{today,upcoming,tomorrow,tomorrow-tags,tomorrow-multitag,settings,denied}-{light,dark}.png
ERRAND_CALENDAR_SHOTS=<dir> swift test --filter CalendarShotProbe
```

N44 合并后重拍了一遍：原来那 12 张**一个字节都没变**（N43 / N44 没有动事件行的外观），
新增 `tomorrow-multitag` 两张（三个标签都选中的多胶囊条）。N45b 时新增的是 `tomorrow-tags` 两张。
**N45d 在深色系统上又重拍了一遍：14 张全部字节不变**——探针本来就显式定浅色 / 深色，跟着系统走的只有那个测试。
另存了一张 Things 的证据图 `things-upcoming-tagbar-2026.png`（2026-08 `macos-usingdates.mp4` 的一帧，
计划里筛选条在标题正下面）。

`today` 里 1 个全天 + 4 个定时事件；`upcoming` 里三天，含一个跨天事件在后面几天的小竖条；
`tomorrow` 是明天那一块；`settings` 是勾选好日历的样子；`denied` 是被拒时的说明和「打开系统设置」。

## 合并时要看的地方

- **没有改表，没有改 FFI**，核心一行没动。Windows 版以后要接日历，自己实现 `CalendarEventStore` 就行。
- 共享热点上的改动都很小：
  - `TaskListModel.swift`：`Row.Kind` 多一个 `.event`，`Row` 多 6 个事件字段，`init` 多一个默认参数
    `calendar: CalendarPresentation = .init()`（**现有调用点一个都不用改**），多两个私有方法和 4 个高度常量。
  - `TaskListView.swift`：多一个 `calendar` 属性、`showsEvents` / `calendarPresentation` 两个方法、
    `viewFor` 里多一个分支、`show` 和 `detach` 各一行。
  - `MainWindowController.swift`：**只加了一行** `window.list.calendar = calendar`（在 `ErrandApplication.wire` 里）。
  - `SettingsWindow.swift`：多一页，`init` 多一个默认参数 `calendar: CalendarService? = nil`。
  - `Localization/*.json`：只插了 21 行，没有重排已有的键。
  - `scripts/build-errand-app.sh`：只加了两条 usage description。
  - `Info.plist` 之外**没有动 entitlements**。
- **`Row.Kind` 多了一个 case**：并行分支里如果有对 `Row.Kind` 穷举的 `switch`，要加上 `.event`。
  仓库里原有的四处（`PrintDocument` 和三个测试的 `outline`）已经改好。
- `AppLookTests.testTheMainWindow` 的清单里加了 `CalendarLookTests`。
- 计划里「只有事件的那一天」的日期标题是**界面层补的**，不在核心查询里；N44 如果改了计划的分组，
  注意 `placeUpcomingEvents` 假设日子组在月份组前面、且日子组是连续的一段。
- **N44 的多胶囊筛选条（已合入并验过）**：事件块是表格的第一行，表格整体在头部下面，筛选条变高只会把表格往下推。
  `CalendarLookTests` 的 `testTheEventBlockStaysBelowTheTagFilterBar` 和
  `testTheEventBlockStaysBelowSeveralSelectedPills` 量的就是这件事。
  筛选条本身的高度在 `ListHeaderBar`（`OrganizeWindows.swift`）里算，日历这边没有碰它。
- **特殊列表 `ViewID.items`（N44）不显示事件**：`showsEvents` 和 `placeEvents` 都是白名单，
  以后再加「按天显示」的新页时，这两处要一起改。
- **写取色的布局测试要注意两件事（N45d 踩过的）**：外观要显式定住（本机可能设成「自动」，
  白天浅色傍晚深色，跟着系统走的取色测试会时好时坏）；`bitmapImageRepForCachingDisplay` 的位图标的是
  `NSCalibratedRGBColorSpace` 而里面是 sRGB 数字，对采样色再 `usingColorSpace(.sRGB)` 会平白抬亮深色
  （0.1176 → 0.1568），浅色几乎看不出来。期望色要放进 `performAsCurrentDrawingAppearance` 解析。
  详见上面「深色外观下的取色坑」。
- **main 已合到 `3bf8dec`（N44）**，两份 Localization json 两边的键都在（872 个）。

## 和 Things 还不一样的 / 没做的

- **点事件用的是 `ical://`，不是 AppleScript**。能不能定位到具体那一条，取决于系统对这个链接的支持；
  没有在前台验过（不许抢前台）。Things 用 AppleScript，代价是多一个「自动化」权限。
- **明天的事件块在标签筛选条下面**，3.11 的配图里在上面。查过更新的图和发布说明后**决定保留**，
  证据和推断见上面「明天事件块的位置」一节。
- **Upcoming 的「Calendar Events banner」没做**：3.15.8 提到过，但没有配图，不知道长什么样、写什么。
- **跨天事件的画法是自己定的**（后面几天画小竖条）。Things 只说「改进了跨天事件的显示」，没有图。
- **被拒 / 受限的文案是自己写的**。Things 站上只有「点事件需要权限」那一条原文。
- **标签筛选时事件照常显示**，Things 怎么做查不到。
- 事件**不参与**搜索、快速查找、快捷指令、小组件、打印、复制——和 Things 一致（小组件那条是文章明说的）。
- 深色下日历颜色往白里调三成是拍的，Things 的算法未知。