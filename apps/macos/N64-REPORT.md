# N64：设置页整合——日历／Jira／Teams 三页收进「集成」tab

用户拍板：日历、Jira、Teams 的配置集中放在「集成」栏下作为可配置项。
基线 main（已含 N66／N63／N62）。core 零改动，窗口／偏好／服务接线零变化。

---

## 1. 布局前后对照

### tab 栏

| | 前（8 个） | 后（5 个） |
|---|---|---|
| 1 | 常规 `settings.tab.general` | 常规 `settings.tab.general` |
| 2 | 快速添加 `settings.tab.quick_add`（有 quickAdd 时才建） | 快速添加 `settings.tab.quick_add`（条件不变） |
| 3 | 提醒 `settings.tab.reminders` | 提醒 `settings.tab.reminders` |
| 4 | 日历事件 `settings.tab.calendar` | **集成** `settings.tab.integrations` |
| 5 | Jira `settings.tab.jira` | 高级 `settings.tab.advanced` |
| 6 | Teams `settings.tab.teams` | — |
| 7 | 集成 `settings.tab.integrations`（只有「允许外部添加」） | — |
| 8 | 高级 `settings.tab.advanced` | — |

三个 `addTabViewItem` 删掉（`SettingsWindow.swift` 旧 148–150 行）。图标 `link`、标签「集成」照旧。

### 「集成」页内部

前：`integrationsPane()` 只有三个控件——`externalAddToggle` ＋ 说明 ＋ 命令行示例。

后：四个分组节，自上而下

| 节 | 分组标题文案键 | 标题（zh-Hans / en） | 内容 |
|---|---|---|---|
| 1 | `settings.tab.calendar` | 日历事件 / Calendar Events | 原 `calendarPane()` |
| 2 | `settings.tab.jira` | Jira / Jira | 原 `jiraPane()` |
| 3 | `settings.tab.teams` | Teams / Teams | 原 `teamsPane()` |
| 4 | `settings.external_add.section`（**新增**） | 外部添加 / External add | 原 `integrationsPane()`，改名 `externalAddPane()` |

- 前三个标题**复用旧 tab 的文案键**，不新造同义词。第四节没有现成的节标题键
  （`settings.external_add` 是开关自己的标题「允许外部添加」），所以新增一个
  `settings.external_add.section`，zh-Hans「外部添加」／en「External add」，两边都加。
- 四个 pane 构造器的**控件、target/action、状态行、刷新钩子一字未改**：
  `calendarPane()` / `jiraPane()` / `teamsPane()` 原样调用，`refreshCalendar()` / `refreshJira()` /
  `refreshTeams()` 原样调用，`didBecomeKey` 观察者和三个 `onStatus` 订阅原样不动。
  唯一的改动是**页级留白**：这四页原来各自是整页，上下各留 20pt；当成一节后收成上 6pt／下 4pt，
  横向 24pt 不动（`integrationSection(_:body:)` 里改 `body.edgeInsets`）。控件本身没动。
- `pane(_:)` 与四个构造器的返回类型从 `NSView` 收成 `NSStackView`（为了改留白），行为不变。

### 内容变高 → 滚动

量到的真实几何（浅色、深色一致；`SettingsLookTests` 钉住）：

```
窗口内容      560 × 440   （没变）
集成页根视图   NSScrollView，纵向滚动条开、横向关
视口           560 × 440
文档           560 × 1142  （比视口高 702pt，所以要滚）
第一节上留白   16pt
节间距         18pt（三处都是 18）
最后一节下留白 20pt
分组标题左边缘 24pt（与节内控件的对齐边同一条线）
标题字体       13pt semibold
```

各节高度：日历 372pt、Jira 370pt、Teams 202pt、外部添加 108pt。
**其余 tab 一个字节没动**，没有被套进滚动视图（`testTheOtherTabsStillHoldTheirOwnControls` 守着）。

---

## 2. `select(tab:)` 兼容映射

```swift
static let integrationKeys = ["settings.tab.calendar", "settings.tab.jira", "settings.tab.teams",
                              "settings.external_add.section"]

func select(tab key: String) {
    guard let tabs else { return }
    let section = Self.integrationKeys.contains(key)
    let target = section ? "settings.tab.integrations" : key
    guard let i = tabs.tabViewItems.firstIndex(where: { $0.identifier as? String == target }) else { return }
    tabs.selectedTabViewItemIndex = i
    if key == "settings.tab.calendar" { calendar?.settingsOpened(); refreshCalendar() }
    if key == "settings.tab.jira" { refreshJira() }
    if key == "settings.tab.teams" { refreshTeams() }
    if section { scrollToIntegration(key) }
}
```

- 旧三个 key → 集成 tab，**并滚到对应节**（节顶边对齐视口顶边，滚过头 AppKit 自己夹住）。
- 三个 `if key == …` 刷新钩子**按原 key 判断，一字未改**：旧 key 带的那次刷新照旧发生。
- 第四个 key `settings.external_add.section` 也进映射表：给「滚到外部添加节」一个稳定入口，
  它没有旧刷新钩子，所以只是选中 ＋ 滚动。
- 滚动前先 `tabs?.view.layoutSubtreeIfNeeded()` ＋ `document.layoutSubtreeIfNeeded()`：
  测试里 `select(tab:)` 常在窗口 order in 之前调，不先排版量到的是假几何。
- 生产调用点 `ErrandApplication.showSettings(tab:)`（`ErrandApplication.swift:756`）**零改动**。

量到的滚动落点（文档高 1142、视口 440，最大滚动 702）：

| select 的 key | 视口顶边距文档顶 | 节顶边在视口内 |
|---|---|---|
| `settings.tab.calendar` | 16pt | 0pt（顶对齐） |
| `settings.tab.jira` | 406pt | 0pt（顶对齐） |
| `settings.tab.teams` | 702pt（夹住） | 92pt |
| `settings.external_add.section` | 702pt（夹住） | 312pt |

### 死代码

`showWindow` 里「当前 tab 是日历就 `calendar?.settingsOpened()`」的分支
（旧 954–955 行）判断的是 `settings.tab.calendar`，删 tab 后永远不成立。
改成判断 `settings.tab.integrations`——日历那一节现在就在这一页上，语义等价。
这是本次唯一一处行为映射：**打开设置窗口停在集成页时会问一次日历权限**，
以前是停在日历页时问。除此之外没有别的旧 tab 死分支（`grep` 剩下的引用全是活的）。

---

## 3. 两条老测试的重锚（revert-check 式对照）

派工 brief 里「删三个 tabViewItem」和「现有测试一条不改」不能同时成立：
`JiraSettingsTests.testJiraTabExists` 和 `TeamsSettingsTests.testTeamsTabExists` 不只调 `select(tab:)`，
它们直接断言那三个 tabViewItem 存在。已就此事问 coordinator，**批准只改这两条、其余一条不动**，
条件是新断言不弱于旧。下面是原文与新断言的逐条对照。

### 3.1 `JiraSettingsTests.testJiraTabExists`

旧（4 条断言）：
```swift
let item = try XCTUnwrap(tabs.tabViewItems.first { $0.identifier as? String == "settings.tab.jira" })
XCTAssertEqual(item.label, "Jira")
XCTAssertNotNil(item.image)
XCTAssertEqual(tabs.selectedTabViewItemIndex, tabs.tabViewItems.firstIndex(of: item))
```

新（9 条断言，旧 4 条逐条有着落）：

| 旧断言 | 新断言 | 强/弱 |
|---|---|---|
| 存在 identifier 为 `settings.tab.jira` 的 item | `tabViewItems.map(identifier)` **精确等于** `[general, reminders, integrations, advanced]`（含「旧三个 key 一个都不在」） | 更强：从「有一个」变成「整个集合精确」 |
| `item.label == "Jira"` | `item.label == "集成"`（集成 item）**＋** 分组标题 `title.stringValue == "Jira"` | 等价：文案「Jira」仍在，只是从 tab 标签变成分组标题 |
| `item.image != nil` | `item.image != nil`（集成 item） | 相同 |
| `selectedTabViewItemIndex == jira item 的下标` | `selectedTabViewItemIndex == 集成 item 的下标` | 等价：旧 key 落到的就是这一页 |
| — | 新增：`jiraSite` 在集成页的视图树里 | 更强 |
| — | 新增：Jira 分组标题在滚动视口内可见 | 更强 |
| — | 新增：`jiraSite` 在滚动视口内可见 | 更强 |

### 3.2 `TeamsSettingsTests.testTeamsTabExists`

旧（6 条断言）：
```swift
let item = try XCTUnwrap(tabs.tabViewItems.first { $0.identifier as? String == "settings.tab.teams" })
XCTAssertEqual(item.label, "Teams")
XCTAssertNotNil(item.image)
XCTAssertEqual(tabs.selectedTabViewItemIndex, tabs.tabViewItems.firstIndex(of: item))
XCTAssertNotNil(tabs.tabViewItems.first { $0.identifier as? String == "settings.tab.jira" })
XCTAssertNotNil(tabs.tabViewItems.first { $0.identifier as? String == "settings.tab.calendar" })
```

新（11 条断言）：

| 旧断言 | 新断言 | 强/弱 |
|---|---|---|
| 存在 `settings.tab.teams` 的 item | tab 集合**精确等于** `[general, reminders, integrations, advanced]` | 更强 |
| `item.label == "Teams"` | 集成 item `label == "集成"` **＋** 分组标题 `== "Teams"` | 等价 |
| `item.image != nil` | 集成 item `image != nil` | 相同 |
| 选中下标 == teams item | 选中下标 == 集成 item | 等价 |
| jira item 还在 | Jira **分组标题还在且文案 == "Jira"**，且 `jiraSite` 还在这一页的视图树里 | 更强 |
| calendar item 还在 | 日历**分组标题还在且文案 == `settings.tab.calendar` 的值**，且 `calendarEnabled` 还在 | 更强 |
| — | 新增：Teams 分组标题、`teamsLogin` 都在滚动视口内可见 | 更强 |

### 3.3 关于「tabView 恰 5 个 item」

这两个 fixture 都**不传 quickAdd**，而「快速添加」那一页本来就只在有 quickAdd 时才建
（生产里 `showSettings` 传了 quickAdd，所以真实是 5 个）。改 fixture 会牵动同文件里另外二十来个用例，
所以这两条改成断言**该 fixture 下的精确集合（4 个）**——一样是精确断言，不是放宽。
「恰 5 个」由新用例 `SettingsIntegrationsTabTests.testThereAreExactlyFiveTabsAndTheOldThreeAreGone`
在给了 quickAdd 的 fixture 上钉住（同时断言 5 个 identifier、5 个中文标签、旧三个 key 一个都不在）。

**其余测试一条没改**：另外 12 处 `select(tab:)` 调用（CalendarSettingsTests／SecretInjectionTests／
NonRoutedTextKeyTests／JiraWiringTests／TeamsWiringTests／两个探针）原样不动，断言原样不动。
没有删任何测试。

---

## 4. 新增用例

### `SettingsIntegrationsTabTests`（8 个）

1. `testThereAreExactlyFiveTabsAndTheOldThreeAreGone`——5 个 identifier ＋ 5 个标签 ＋ 旧三个 key 都不在。
2. `testTheIntegrationsPageHoldsAllFourSectionsInOrder`——四个标志控件都在集成页的视图树里，
   四个分组标题在页坐标里自上而下＝日历→Jira→Teams→外部添加。
3. `testSectionHeadingsReuseTheExistingTabStrings`——zh-Hans 与 en 各一遍，三个标题等于旧 tab 文案键的值。
4. `testSelectingTheOldCalendarKeyLandsOnIntegrationsWithTheCalendarSectionOnScreen`
5. `testSelectingTheOldJiraKeyLandsOnIntegrationsWithTheJiraSectionOnScreen`
6. `testSelectingTheOldTeamsKeyLandsOnIntegrationsWithTheTeamsSectionOnScreen`
   ——4/5/6 都断言选中的是集成 item ＋ 分组标题和标志控件在视口内。
7. `testTheIntegrationsPageScrollsSoNothingIsClipped`——文档比视口高、无横向滚动条、
   内容宽 == 视口宽，四节逐个 select 后标题和控件都在视口内。
8. `testTheOtherTabsStillHoldTheirOwnControls`——提醒页还有 `remindersEnabled` 且没有 `jiraSite`，
   高级页还有备份表。（这一条**先红那轮就是绿的**，它是「别的 tab 不动」的守卫。）

「在屏内」的判据不是只看 `isHidden`：`assertVisibleInScroll` 检查①在窗口里②自己和到 clip 为止的
祖先都没被藏③frame 转到 clip 坐标后与 `clip.bounds` 有交集④`visibleRect` 非空。

### `SettingsLookTests`（2 个，浅色／深色各跑一遍）

- `testTheFourSectionsLineUpOnOneLeftEdgeWithEvenGaps`——窗口内容仍是 560×440；根视图是 NSScrollView；
  纵向滚动条开、横向关；内容宽 == 视口宽；四个标题 13pt semibold；标题与节内控件**同一条 24pt 左边缘线**；
  节间距 18pt；上留白 16pt、下留白 20pt。
- `testNothingIsClippedEverySectionScrollsIntoView`——文档比视口高；四节逐个滚到后标题与标志控件都在视口内，
  且标题**整行**落在 `clip.bounds` 里（不是只露半行）。

**2pt 的坑（写测试时量出来的）**：`NSTextField(labelWithString:)` 自带左右各 2pt 的
`alignmentRectInsets`，开关是 0。所以标题的裸 frame.minX 是 22、控件是 24，
但标题**文字**起点 22+2=24，和控件左边缘就是同一条线。断言比的是**对齐边**（加 `alignmentRectInsets.left`），
不是裸 frame——第一版按裸 frame 比，四条全红，量过 insets 才确认是测试比错了对象，不是布局歪了。

只量点、不取像素，所以不用 Retina 的 sx/sy 换算；不等动画、不要 key 窗口，
所以不加 `requireAwakeDisplay`（同 `CalendarLookTests` 第一个用例、`NonRoutedTextKeyTests`）。

### look 流程

`SettingsLookTests` 已登记进 `AppLookTests.testTheMainWindowAndCards` 的类名单，
经 `AppLookHost` 在 Errand.app 得到的外观里再跑一遍。
`AppLookTests.run` 会断言嵌套宿主输出里出现 `Test Suite 'SettingsLookTests' passed`——
名字写错跑了 0 个也会红。实跑 `AppLookTests/testTheMainWindowAndCards` 通过（54.7s）。

两处探针注释按新位置更新（`CalendarShotProbe` 的 settings 说明、`JiraShotProbe` 的 select 注释），
探针逻辑没改——旧 key 靠兼容映射照样工作。实拍确认：
`ERRAND_CALENDAR_SHOTS` 拍的设置页是「集成」tab、日历节在顶、下面露出 Jira 标题；
`ERRAND_JIRA_SHOTS` 拍的设置页是「集成」tab、**Jira 节滚到视口顶**、站点/邮箱/token/JQL/验证/状态行齐全，
下面露出 Teams 节。

---

## 5. 变异证据（4 处，全部先红后还原绿）

脚本 `/tmp/n64-mutate.sh`：备份 → 打变异 → 跑用例（`SWIFT_TEST_TIMEOUT=600`）→ **trap EXIT/INT/TERM 还原**。
每次跑完都 `git diff --stat` 确认生产文件与 HEAD 一致（4 次都是空 diff）。

| # | 变异 | 红用例数 | 断言失败数 | 代表红用例 |
|---|---|---|---|---|
| **M1** | 漏搬一节：`entries` 里删掉 `("settings.tab.teams", teamsPane())` | 13 | 17 | `TeamsSettingsTests` 7 条（含 `testTeamsTabExists`、`testLoginButtonCallsLogin`、`testTheSwitchIsOffUntilTheUserTurnsItOn`）、`SettingsIntegrationsTabTests` 4 条、`SettingsLookTests` 2 条 |
| **M2** | 映射丢一个 key：`integrationKeys` 去掉 `"settings.tab.jira"` | 11 | 15 | `JiraSettingsTests.testJiraTabExists`、`SettingsIntegrationsTabTests` 2 条、**`NonRoutedTextKeyTests` 8 条（N62 的用例）** |
| **M3** | 只给日历滚：`if section, key == "settings.tab.calendar" { scrollToIntegration(key) }` | 6 | 23 | `testSelectingTheOldJiraKey…`、`testSelectingTheOldTeamsKey…`、`testTheIntegrationsPageScrollsSoNothingIsClipped`、`SettingsLookTests.testNothingIsClipped…`、`testJiraTabExists`、`testTeamsTabExists` |
| **M4** | 拿掉滚动视图：`integrationsPane()` 直接返回 sections stack | 8 | 8 | 三个 `testSelectingTheOld…Key…`、`testTheIntegrationsPageScrollsSoNothingIsClipped`、`SettingsLookTests` 2 条、`testJiraTabExists`、`testTeamsTabExists` |

M2 顺带打红 N62 的 8 个用例，说明兼容映射是**承重**的，不是装饰。
4 次还原后复跑同一批 65 个用例：**0 failures**。

---

## 6. Verification

### core（零改动）

```
cargo test --no-fail-fast   → 870 passed, 0 failed, 4 ignored
cargo clippy --all-targets -- -D warnings → Finished，无警告
cargo fmt --check           → clean
git diff main -- core       → 空
```

### 三个 smoke

| 脚本 | 结果 |
|---|---|
| `scripts/csharp-binding-smoke.sh` | Total tests: 99，Passed: 99 |
| `scripts/swift-binding-smoke.sh` | Swift 调用 Rust 核心成功：买猫粮 -> completed，收到 2 次变更通知 |
| `scripts/app-smoke.sh` | `app smoke: ok`（单实例交接、双库并行、重启恢复窗口都过） |

### 整趟串行

```
SWIFT_TEST_SERIAL=1 SWIFT_TEST_TIMEOUT=900 scripts/swift-test.sh   → exit 0
Test Case 行统计：passed 1913 / failed 0 / skipped 68
All tests：Executed 858 tests, with 68 tests skipped and 0 failures (377.2s)
```
（858 是 ErrandAppTests 这一个 bundle 的汇总行；1981 是全部 target 的 Test Case 行合计。）

**68 个跳过的真实构成**（逐条分类，不是估的）：

| 类别 | 个数 | 说明 |
|---|---|---|
| 截图探针，`probe only: set ERRAND_*_SHOTS=<dir>` | 66 | env 未设，本来就只在拍图时跑 |
| `JumpStartScreenshot.testCaptureLightAndDark` | 1 | `set ERRAND_SCREENSHOT_DIR`，同上 |
| `DisplayGuardTests.testTheSkipCarriesTheReason` | 1 | 这条用例**自己**在验「跳过信息带原因」，只在屏幕不可用时才检得到 |

**因锁屏而跳过的：0 条**（`needs an awake, unlocked display` 在日志里出现 0 次）。

### 屏幕状态探针 `/tmp/lockcheck2`（直接执行）

| 时点 | 输出 |
|---|---|
| 串行跑前 | `dict_locked=0 asleep=0` |
| 串行跑后 | `dict_locked=0 asleep=0` |
| 并行跑前 | `dict_locked=0 asleep=0` |
| 并行跑后 | `dict_locked=0 asleep=0` |

整段验证 **醒屏、未锁屏**。所以这一趟的 68 个跳过全是 opt-in 探针，
和 N66／N62 那几趟锁屏时的 91 个跳过不是同一回事：差的 23 个正是显示守卫用例，这趟真的跑了。

### 并行复跑

```
SWIFT_TEST_TIMEOUT=900 scripts/swift-test.sh   → exit 0
并行那趟 [1966/1966]，✘/error: 计数 0
串行补跑 ErrandAppTests.MultiTagFilterTests：Executed 15 tests, 0 failures
1966 + 15 = 1981，与串行那趟的 Test Case 总数一致
```

### 约束冲突警告：零新增

`swift test` 输出里有 AppKit 的 `Conflicting constraints detected` 运行时提示（F1／I4 报告里记过，是既有的）。
同一批 8 个设置相关测试类，**base 的 SettingsWindow.swift 32 条，本次改动后也是 32 条**——
新加的滚动视图与宽度约束没有引入任何新的约束冲突。
（做法：把生产文件临时换成 `git show main:` 的版本跑同一批，数完再换回来。）

### 其他检查

- `python3 scripts/unused-l10n-keys.py` → 无输出（三个旧 tab 键改当分组标题后仍在用，新键也在用）。
- `grep` 确认 Sources 里没有旧 tab 的死分支残留。
- 新测试全部注入 `secrets: InMemorySecretStore()`（N66 规矩），不碰真钥匙串。
- 没碰 `~/Applications/Errand.app`、`~/Library/Application Support/Errand`、`app.errand.dev` 偏好、钥匙串；
  截图只写 `/tmp/n64-shots`、`/tmp/n64-jira-shots`；没开系统设置、没改外观（探针里的 `NSApp.appearance` 都有 `defer` 复位）。

---

## 7. 改动清单

```
apps/macos/Sources/ErrandApp/SettingsWindow.swift                    +98 −18
apps/macos/Sources/ErrandCommands/Localization/en.json                +1
apps/macos/Sources/ErrandCommands/Localization/zh-Hans.json           +1
apps/macos/Tests/ErrandAppTests/SettingsIntegrationsTabTests.swift   +247（新）
apps/macos/Tests/ErrandAppTests/SettingsLookTests.swift              +153（新）
apps/macos/Tests/ErrandAppTests/JiraSettingsTests.swift               +19 −3（只动 testJiraTabExists）
apps/macos/Tests/ErrandAppTests/TeamsSettingsTests.swift              +25 −6（只动 testTeamsTabExists）
apps/macos/Tests/ErrandAppTests/AppLookTests.swift                     +1 −1（登记 SettingsLookTests）
apps/macos/Tests/ErrandAppTests/CalendarShotProbe.swift                +1 −1（注释）
apps/macos/Tests/ErrandAppTests/JiraShotProbe.swift                    +1（注释）
```

core／绑定／`ErrandApplication`／偏好／服务接线：**零改动**。

## 8. 留给 coordinator 的注意点

1. **唯一的行为映射**：`showWindow` 里问日历权限的触发条件从「停在日历页」变成「停在集成页」（见 §2）。
   语义上等价（日历节就在这一页），但严格说不是零行为变化，合并前值得确认一眼。
2. **页级留白**：四节内容上下留白从整页的 20/20 收成 6/4，横向 24 不动。控件本身零改动。
3. 新增一个文案键 `settings.external_add.section`（外部添加 / External add），
   因为「外部添加」这一节没有现成的节标题键可复用。