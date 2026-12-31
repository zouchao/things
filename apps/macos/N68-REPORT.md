# N68：集成插件注册表＋平台 gating＋master-detail 集成页（取代 N64 滚动页）

Base：main `672ce22`（已含 N67）。分支 `w-n68`。**核心（Rust `core/`）与绑定零改动**。
用户拍板：内部注册表＋规范（第三方动态加载留以后）、每种集成单实例、＋/− 控制加进/移出面板、
switch 即时启用。右详情的暂存保存/撤销留 N69，本轮右详情仍即时生效。

提交（分步，未 push／未 merge）：

| 提交 | 内容 |
| --- | --- |
| `d76c516` | 先红：注册表／规范／平台 gating／面板成员 19 个用例（新 API 未实现，编译失败） |
| `35bbf2f` | 转绿：`IntegrationPlugin` 协议＋`IntegrationDescriptor`＋`IntegrationRegistry`＋`IntegrationPanelPreferences` |
| `946a7af` | 先红：master-detail 21 个用例的新测试类＋4 处已批重锚（新 UI API 未实现，编译失败） |
| `ccfa766` | 转绿：左 220pt 列表＋右详情、＋/−、旧 key 落到对应行；窗口 560→700 |
| `961bc8d` | look：浅/深两遍＋把 `SettingsIntegrationsTabTests` 也登记进 AppLookHost |
| `2f30341` | 先红：应用没把注入的偏好／试用库前缀交给面板（3 个用例，**真的断言失败**） |
| `5a48ea6` | 转绿：`showSettings` 接线（`services.defaults` ＋非默认库前缀） |
| `56df9da` | 重锚断言不吃宿主偏好（Teams 行「三个都在」而不是整张名单）＋清掉先红时留下的宿主残值 |

---

## 1. 结论先说

- 三件事都落地：**内部注册表＋描述符规范**、**平台 gating**（windows 无 Apple 日历）、
  **master-detail 集成页**（左列表 图标＋名字＋徽章＋启用 switch，底部 ＋/−，右详情＝该集成的配置 pane）。
- **服务接线零变化**：描述符只是把现有的 `CalendarService` / `JiraService` / `TeamsService` /
  核心的「允许外部添加」和现有四个 pane 构造器包一层，`ErrandApplication` 那几个工厂一个字节没动。
- **四个 pane 构造器一个字节没改**（`calendarPane` / `jiraPane` / `teamsPane` / `externalAddPane`），
  N67 的 client_id 输入项、写偏好两路、填完重估状态、不进 Keychain 全部原样通过（§7）。
- **一处必须说清的取舍**：窗口从 560×440 加宽到 **700×440**。原因在 §3.3——右详情要装得下现有
  pane 的 472pt，560 的窗口减去 220pt 左列只剩 339pt。用户拍板走加宽这条路，
  pane 构造器与 N67 的「框宽 320」断言因此一个字不用改。
- 老设置测试**除已批的 4 处重锚外一条没改**；5-tab 结构不变。

## 2. 规范与注册表的形状

新文件 `apps/macos/Sources/ErrandApp/IntegrationPlugin.swift`（185 行）。

### 2.1 描述符协议（`:43`）

```swift
@MainActor
public protocol IntegrationPlugin: AnyObject {
    var id: String { get }                 // 稳定 id：面板名单、select(tab:) 映射都按它
    var nameKey: String { get }            // 显示名文案键（复用旧 tab 的键，不新造同义词）
    var symbolName: String { get }         // SF Symbol
    var badge: IntegrationBadge { get }    // 内置 / 插件
    var platforms: Set<IntegrationPlatform> { get }
    var isEnabled: Bool { get }
    func setEnabled(_ on: Bool)
    func makePane() -> NSView              // 右详情放的配置 pane
}
```

协议扩展给 `name`（查 `L10n[nameKey]`）、`icon`（`NSImage(systemSymbolName:)`）、
`supports(_ platform:)`。**服务接线不在描述符里重造**：`IntegrationDescriptor`（`:70`）把
启用态 get/set 和 pane 构造收成三个闭包，闭包包住的就是现有那几份。

### 2.2 四条描述符（`SettingsWindow.swift:1005`）

| id | 文案键（复用） | 图标 | 徽章 | 平台 | 启用态接到 | 配置 pane |
| --- | --- | --- | --- | --- | --- | --- |
| `calendar` | `settings.tab.calendar` | `calendar` | 内置 | **仅 macOS** | `CalendarService.isEnabled` / `setEnabled` | `calendarPane()` |
| `jira` | `settings.tab.jira` | `checklist` | 内置 | macOS＋windows | `JiraService` | `jiraPane()` |
| `teams` | `settings.tab.teams` | `person.2` | 内置 | macOS＋windows | `TeamsService` | `teamsPane()` |
| `external_add` | `settings.external_add.section` | `link` | 内置 | macOS＋windows | 核心 `externalAddAllowed` / `setExternalAddAllowed` | `externalAddPane()` |

`setEnabled` 的闭包在写完服务后调对应的 `refreshCalendar/Jira/Teams()`——和原来 pane 里那个总开关
的 action 做的事一样，所以左行 switch 与右详情总开关**双向同步**（有用例钉住，§5.2）。

### 2.3 注册表（`IntegrationPlugin.swift:129`）

```swift
public func catalog() -> [IntegrationDescriptor]      // 有序，按当前平台过滤
public func plugin(id: String) -> IntegrationDescriptor?
public var members: [IntegrationDescriptor]           // 已加进面板的，按目录顺序
public var addable: [IntegrationDescriptor]           // 目录 − 已加（＋ 的候选）
@discardableResult public func add(id: String) -> Bool
@discardableResult public func remove(id: String) -> Bool
```

- **每种最多一个实例**：`members` 是「目录按名单过滤」的结果，名单是 id 的集合，
  结构上就产生不出第二行；`add` 另外挡一层（已在面板里返回 `false`，不写盘）。
- 加回来**按目录顺序插**，不是堆在末尾（`members` 永远跟目录走）。
- 未知 id、这个平台没有的 id：`add` 返回 `false`，`plugin(id:)` 返回 `nil`，不崩不造假。

### 2.4 平台 gating

`IntegrationPlatform`（`:22`）现在是 `.macOS` / `.windows` 两格，**可注入**
（`SettingsWindowController(..., integrationPlatform:)`）。gating 落在描述符自己的
`platforms` 上，目录只是按它过滤一次——谁问都得到同一个答案。

| 平台 | 目录 | 默认面板 | ＋ 的候选（默认面板时） |
| --- | --- | --- | --- |
| macOS | 日历 → Jira → Teams → 外部添加 | 同左四个 | 空 |
| windows | Jira → Teams → 外部添加 | 同左三个 | 空 |

windows 上旧的 `settings.tab.calendar` key 选不出日历行（落到剩下的第一行），
＋ 的菜单里也没有它。三处各有用例（§6）。

### 2.5 面板成员偏好（`IntegrationPlugin.swift:101`）

逐字照 `TeamsPreferences` / `JiraPreferences`：`UserDefaults.standard` ＋试用库按库路径 SHA256 前缀，
不另建套件（N40）。键 `integrations.panel`（试用库 `lib-<12位摘要>/integrations.panel`）。

- `nil`＝没存过 → 用默认四个（**老用户看到的还是同一组**）；`[]`＝用户清空了面板，两者分得开。
- 生产接线在 `ErrandApplication.showSettings`（`:771`／`:778`）：`integrationDefaults: services.defaults`、
  `integrationLibrary:` 只有非默认库才带前缀（照日历/Jira/Teams 那几行）。

## 3. master-detail：前后对照

### 3.1 tab 栏（不变）

5 个：常规 / 快速添加（有 quickAdd 时才建）/ 提醒 / **集成** / 高级。图标、标签、顺序都没动。

### 3.2 「集成」页内部

| | 前（N64） | 后（N68） |
| --- | --- | --- |
| 根视图 | `NSScrollView`，整页纵向滚 | 横向 `NSStackView`：左列 ＋ 1pt 分隔线 ＋ 右详情 |
| 内容 | 四个分组节自上而下堆叠（日历 372 / Jira 370 / Teams 202 / 外部添加 108） | 左列表一行一个**已加进面板**的集成；右详情只显示选中那一个的配置 pane |
| 节标题 | 13pt semibold 的分组标题，左边缘 24pt | 左行的名字标签（13pt），文案键照旧 |
| 启用 | 每节里各自的总开关 | **左行多一个 NSSwitch**（即时生效），右详情里那个总开关照旧还在，两边同步 |
| 加/减 | 没有 | 左列底部 **＋ / −** |
| 滚动 | 整页一个纵向滚动条（文档高 1142） | 左列表一个纵向滚动条；右详情一个纵向滚动条（内容高了才滚） |
| 旧 key | 落到集成页并**滚到对应节** | 落到集成页并**选中对应行**（右详情换成它） |

左行四件套（`SettingsWindow.swift:1180`）：图标 16×16 → 名字（可截断，占剩余宽）→ 徽章（10pt 次要色）
→ NSSwitch 38×22。行内边距 上下 4 / 左 10 / 右 8，间距 6。选中行画 `Theme.sidebarSelection` 圆角底。
点行（名字/图标/徽章那一块）就选中；switch 自己吃掉点击。

底部那一条（`:1102`）：分隔线 ＋ ＋/− 两个无边框图标按钮（`plus` / `minus`），各带 toolTip 与无障碍标签，
＋ 在左、− 在右，整条 28pt 高。

### 3.3 为什么窗口从 560 加宽到 700（唯一的尺寸改动）

现有 pane 里 Jira/Teams 那几栏是**硬编码宽度**：标签 96 ＋ 间距 8 ＋ 输入框 320 ＋ 左右各 24 留白
＝ **472pt**。而 N67 的 look 用例钉死了「输入框宽 320」。

| 方案 | 结果 |
| --- | --- |
| 窗口保持 560 | 右详情只有 560−220−1＝339pt，装不下 472pt：实测 clip 被内容撑到 424pt、控件左边缘变成 0，look 用例真的红 |
| 压缩字段宽度 | 要改 `jiraPane`/`teamsPane` 的硬编码宽度，还要把 N67 的「框宽 320」断言改掉——碰了不该碰的两处 |
| 左列缩到 90pt | 远低于 brief 的「约 220pt」，名字和徽章会被截断 |
| **窗口加宽到 700×440**（用户拍板） | 右详情 700−220−1＝**479pt ≥ 472pt**，pane 构造器与 N67 断言**一个字不改** |

其余 tab 只是更宽敞（控件都是左对齐的），行为零变化。全仓只有 `SettingsLookTests` 一处断言过
设置窗口的尺寸，它本来就在已批的重锚名单里（§6.3）。

### 3.4 量到的真实几何（浅色、深色一致）

```
窗口内容        700 × 440
左列（master）   220pt，贴左边，整列到底
分隔线            1pt
右详情（detail） 479pt，到右边缘；NSScrollView，纵向滚动条开、横向关
配置 pane 左边缘 24pt（四个 pane 都是，和 N64 一样）
底部按钮条        28pt 高，＋/− 离底边 < 44pt
```

### 3.5 pane 的生命周期

四个 pane 在**建窗口时就全部造好**（`integrationsPane()` 里对目录逐个 `integrationPane(for:)`），
和 N64 一样——控件的 target/action、状态行、刷新钩子从那一刻就接上，不等用户第一次选中。
右详情只是把其中一个放进滚动视图（`showDetail(for:)`，`:183`），换 pane 时把上一个从父视图摘掉、
回到顶上。**控件是同一批**，不是每次选中都新造一套（`testTheConfigurationPaneWrapsTheExistingControls` 钉住）。

> 这一条是实测逼出来的：最初做成懒造，`EntryWiringTests.testSettingsToggleExternalAdd` 真的红了——
> 它不选任何 tab 就拨外部添加开关，而那时开关的 target/action 还没接上。

## 4. `select(tab:)` 兼容

```swift
static let integrationPluginIDs = ["settings.tab.calendar": "calendar", "settings.tab.jira": "jira",
                                   "settings.tab.teams": "teams", "settings.external_add.section": "external_add"]
```

- 四个旧 key → 集成 tab ＋ **选中对应行**；三个 `if key == …` 刷新钩子**按原 key 判断，一字未改**。
- 旧 key 指向的集成**已被移出面板**时先加回来再选中——快速查找、菜单栏、`showSettings(tab:)`
  这些旧入口不能因为用户减过面板就变成死路（`testSelectingAnOldKeyWhosePluginWasRemovedAddsItBack`）。
- 这个平台没有它（windows 的日历）：不选它，落到剩下的第一行。
- 生产调用点 `ErrandApplication.showSettings(tab:)` 的**调用写法零改动**。
- `showWindow` 里「停在集成页就问一次日历权限」收成「**选中的是日历那一行**才问」——
  N64 时这一页只有日历会问权限，现在这一页有四个集成，语义按行收才等价。

## 5. 面板成员与 ＋/−

### 5.1 ＋

弹「目录减去已加」的菜单（`NSMenu`，每项带图标）。一个都不剩时给**一条不可点的说明**
（`settings.integrations.add.none`），不是空菜单。选中一项 → 加进面板（按目录顺序插）→ **选中它**，
右详情跟着换。

> `NSMenu.popUp` 是模态事件循环，会把整趟测试挂住。所以弹菜单这一步走一个可替换的闭包
> `presentIntegrationAddMenu`（照这个类里 `confirm` 的做法），测试换成不弹的替身：
> **菜单内容照样建、照样断言**，只是不进循环。

### 5.2 −

移除**选中**那一个；右详情落到剩下的第一行，面板空了就空着。没选中、或面板已空时 − 不可用。
左行 switch 与右详情总开关双向同步：拨任一边，另一边跟着变（`syncIntegrationRows()` 挂在
三个 `refresh…()` 和 `externalAddChanged()` 后面）。

### 5.3 存盘

`add`/`remove` 立刻写偏好；重新建一个窗口（相当于重启）读回来还是改过的那一组。
两个库各存各的（同一份 defaults、不同库路径前缀）。

## 6. 重锚：旧/新断言逐条对照（coordinator 已批的 4 处）

### 6.1 `JiraSettingsTests.testJiraTabExists`

| 旧断言（N64 版） | 新断言（N68 版） | 强/弱 |
| --- | --- | --- |
| tab 集合精确 `[general, reminders, integrations, advanced]` | 原样 | 相同 |
| 集成 item `label == "集成"`、`image != nil` | 原样 | 相同 |
| `selectedTabViewItemIndex == 集成 item 下标` | 原样 | 相同 |
| 分组标题 `stringValue == "Jira"` | **左行**名字 `row.name.stringValue == "Jira"` | 等价（文案从节标题变成行名） |
| 分组标题在滚动页可视区内 | `assertVisibleInDetail(row.name)` | 等价 |
| `jiraSite` 在集成页视图树里 | `jiraSite` 在**右详情**视图树里 | 等价（容器换了） |
| `jiraSite` 在滚动页可视区内 | `assertVisibleInDetail(jiraSite)` | 等价 |
| — | 新增：`selectedIntegrationID == "jira"`（旧 key 选中对应行） | 更强 |
| — | 新增：行上有徽章（文案＝内置）、有图标、启用控件是 `NSSwitch` | 更强 |

### 6.2 `TeamsSettingsTests.testTeamsTabExists`

| 旧断言（N64 版） | 新断言（N68 版） | 强/弱 |
| --- | --- | --- |
| tab 集合精确、集成 item label/image、选中下标 | 原样 | 相同 |
| 分组标题 `stringValue == "Teams"` | 左行 `row.name.stringValue == "Teams"` | 等价 |
| 分组标题、`teamsLogin` 在滚动页可视区内 | 两者都 `assertVisibleInDetail` | 等价 |
| Jira 分组标题仍是 `"Jira"` | Jira **行名**仍是 `"Jira"` | 等价 |
| 日历分组标题仍是旧文案 | 日历**行名**仍是旧文案 | 等价 |
| `jiraSite` / `calendarEnabled` 还在这一页里 | 选中它们时各自在**右详情**里（逐个 select 后断言） | 等价：master-detail 一次只显示一个，「还在」按「选得到且配置在」验 |
| — | 新增：`selectedIntegrationID == "teams"`、徽章、图标、`NSSwitch` | 更强 |
| — | 新增：日历/Jira/Teams 三行都在且按目录顺序 | 更强 |

> **一处如实说明**：这条里「三行都在」写成「过滤出这三个后精确等于 `[calendar, jira, teams]`」，
> 不是「整张名单精确等于四个」。原因是这个**老 fixture 不注入面板偏好**（老 fixture 一个字没改），
> 整张名单会随宿主进程的 `integrations.panel` 变——第一趟整轮串行就是这么红了一次（§9.2）。
> 旧断言本来也只说「Jira 和日历两节还在」，没说「恰好四个」。
> 「默认恰四个」由 `SettingsIntegrationsTabTests.testTheLeftListHasOneRowPerPanelMemberInCatalogOrder`
> 在**注入的偏好**里精确钉住，没有丢。

### 6.3 `SettingsLookTests`（两条布局用例）

| 旧用例 / 旧断言 | 新用例 / 新断言 | 说明 |
| --- | --- | --- |
| `testTheFourSectionsLineUpOnOneLeftEdgeWithEvenGaps`：窗口 **560×440** | `testTheMasterDetailLayoutHoldsInBothAppearances`：窗口 **700×440** | §3.3 的加宽，唯一的尺寸重锚 |
| 集成页根视图是 `NSScrollView`、纵向滚开横向滚关 | 右详情是 `NSScrollView`、横向滚关；左列 220pt、右详情 479pt、中间 1pt、右详情到右边缘 | 容器换了，「不横向溢出」保留 |
| 文档宽 == 视口宽 | 每个集成选中后文档宽 == 视口宽（新用例 `testEveryDetailFitsTheColumnAndKeepsTheLeftEdge`） | 等价，逐个集成验 |
| 四个分组标题字体 13pt semibold | 左行名字 13pt；四件套从左到右、互不重叠、不越左右边界；行与行不叠 | 更强（多了行内布局） |
| 标题左边缘 24pt、标题与节内控件同一条线 | 配置控件左边缘 **24pt**（四个 pane 逐个验）、不越右边界 | 等价：24pt 那条线还在，只是不再有「节标题」这个对照物 |
| 节间距 18pt、上留 16pt、下留 20pt | ＋/− 离底边 < 44pt、＋ 在左 − 在右、两个都露着 | 容器语义变了：节间距不存在了，换成底部按钮条的位置 |
| `testNothingIsClippedEverySectionScrollsIntoView`：文档比视口高、每节都滚得到、标题整行在视口里 | 每个集成都选得到、标志控件在右详情可视区内、行名真的看得见（`visibleRect` 非空） | 等价：「不裁切」保留，「滚得到」变成「选得到」 |

### 6.4 `SettingsIntegrationsTabTests`（整类按新形状重写，8 → 21 个用例）

| 旧用例 | 去处 |
| --- | --- |
| `testThereAreExactlyFiveTabsAndTheOldThreeAreGone` | **原样保留** |
| `testTheOtherTabsStillHoldTheirOwnControls` | **原样保留** |
| `testTheIntegrationsPageHoldsAllFourSectionsInOrder` | → `testTheLeftListHasOneRowPerPanelMemberInCatalogOrder`（四行、按目录顺序、每行四件套都在窗口里）＋ `testSelectingARowShowsThatIntegrationsConfigurationOnTheRight`（四个标志控件逐个在右详情里，且别的这时不显示） |
| `testSectionHeadingsReuseTheExistingTabStrings`（zh/en 两遍） | → `testTheRowNamesAndBadgesAreLocalizedInEnglishToo` ＋ 上一条里的 `name.stringValue == localizer[nameKey]`（zh） |
| 三个 `testSelectingTheOld…KeyLandsOnIntegrationsWithThe…SectionOnScreen` | → 三个 `…WithThe…RowSelected`：仍断言落到集成 item，另加 `selectedIntegrationID`、行名文案、配置控件在右详情可视区内 |
| `testTheIntegrationsPageScrollsSoNothingIsClipped` | → `testTheDetailScrollsVerticallyAndNeverSideways`（四个集成逐个：横向滚关、文档宽==视口宽、纵向滚开、标志控件可视） |
| — | 新增 13 条：左列 220pt/右详情占剩下、switch 即时启用、switch 与右详情双向同步、client_id 在右详情仍能用、＋/− 位置与可用性、＋ 候选＝目录减已加、菜单选一项加一个并选中、− 移除选中且详情跟着换、空面板/未选中时 − 不可用、外部添加 key 落到它的行、旧 key 指向已移除的集成时加回来、windows 无日历行 |

## 7. N67 的 client_id 断言：原样保留的证据

| N67 断言所在 | 是否改动 | 现在在哪验 |
| --- | --- | --- |
| `TeamsSettingsTests.testTheClientIDFieldShowsTheStoredValue` | **未改** | 右详情（fixture 里 `select(tab: teams)` 落到 Teams 行） |
| `…testEditingTheClientIDWritesThePreference`（回车一路） | **未改** | 同上 |
| `…testEndingEditingAlsoWritesThePreference`（结束编辑一路） | **未改** | 同上 |
| `…testTheClientIDGoesToPreferencesNotTheKeychain` | **未改** | 同上 |
| `…testFillingTheClientIDClearsTheConfigurationHint`（填完重估状态） | **未改** | 同上 |
| `…testWithoutAServiceTheClientIDFieldIsDisabled` | **未改** | 同上 |
| `SettingsLookTests.testTheTeamsClientIDFieldIsVisibleInBothAppearances`：浅/深可见、框宽 **320**、框在标签右边、标签与框同一行、可编辑、不打码 | **全部原样** | 右详情（`assertVisibleInScroll` → `assertVisibleInDetail`，只是滚动视图换了一个） |
| 同上：「标签和**分组标题**同一条左边缘线」 | 重锚为「标签在配置 pane 的 **24pt** 左边缘线上」 | master-detail 没有分组标题了；24pt 就是原来那条线（N64 的标题左边缘也是 24pt），**没有放宽** |

另新增一条 `SettingsIntegrationsTabTests.testTheTeamsClientIDFieldStillWorksInTheDetail`：
在右详情里写 client_id → 值留住、状态行不再说「还没填」。

四个 pane 构造器**逐字比对确认零改动**（把 main 与 HEAD 里各自的函数体取出来比 md5）：

```
calendarPane: 一字未改    jiraPane: 一字未改    teamsPane: 一字未改    externalAddPane: 一字未改
```

## 8. 变异（5 处，每处先红后还原绿）

跑法：`SWIFT_TEST_SERIAL=1 scripts/swift-test.sh --filter <相关类>`（串行，失败逐个印名字）。

| # | 变异 | 跑的用例数 | 失败用例数 | 杀掉它的用例 |
| --- | --- | --- | --- | --- |
| **M1** | 平台 gating 失效：日历的 `platforms: [.macOS]` 改成 `all` | 43 | 9（4 个用例） | `IntegrationRegistryTests` 的 `testWindowsHasNoAppleCalendar` / `testTheCalendarPluginDeclaresMacOSOnly` / `testWindowsPanelHasNoCalendarAndCannotAddOne`、`SettingsIntegrationsTabTests.testWindowsListsNoAppleCalendarRow` |
| **M2** | ＋ 不去重：`add` 里删掉 `guard !ids.contains(id)` | 43 | 1 | `testAddingTheSameKindTwiceDoesNotMakeASecondInstance` |
| **M3** | 左行 switch 不写：`integrationRowToggled` 里删掉 `plugin.setEnabled(…)` | 82 | 6（2 个用例） | `testTheRowSwitchEnablesTheIntegrationImmediately`、`testTheRowSwitchAndTheDetailToggleStayInSync` |
| **M4** | 旧 key 不选行：`select(tab:)` 里 `if let plugin { selectIntegration(plugin) }` 改成 `_ = plugin` | 87 | 35（19 个用例） | 四个 `…RowSelected`、`testSelectingAnOldKeyWhosePluginWasRemovedAddsItBack`、`testTheDetailScrolls…`、`testTheTeamsClientIDFieldStillWorksInTheDetail`、`SettingsLookTests` 2 条、`testJiraTabExists`、`testTeamsTabExists`、**`NonRoutedTextKeyTests` 8 条（N62）** |
| **M5** | 面板成员偏好不生效：`members` 直接返回 `catalog()` | 40 | 22（8 个用例） | `testRemovingAPluginPersistsAcrossARebuild`、`testTheAddableListIsTheCatalogMinusTheMembers`、`testAddingPutsItBackInCatalogOrder`、`testRemovingSomethingThatIsNotThereIsANoOp`、`testPlusOffers…`、`testChoosingFromThePlusMenu…`、`testMinusRemoves…`、`testMinusIsDisabled…` |

每处改完立刻 `cp` 回原文，还原后重跑同一批：82 个用例 **0 失败**，`git status` 干净。

> M2 只杀 1 条是**结构决定的**：`members` 是「目录按 id 集合过滤」，名单里就算混进重复 id 也产生不出
> 第二行。那道 `guard` 守的是「返回值正确 ＋ 不往偏好里写脏名单」，正是那 1 条用例断言的东西。

## 9. 验证

### 9.1 核心（零改动）

| 检查 | 结果 |
| --- | --- |
| `cargo test --no-fail-fast` | **870 passed，0 failed** |
| `cargo clippy --all-targets -- -D warnings` | 干净（exit 0） |
| `cargo fmt --check` | 干净（exit 0） |
| `git status core/` | 干净（一个文件没动） |

### 9.2 整趟串行（醒屏）

`SWIFT_TEST_SERIAL=1 SWIFT_TEST_TIMEOUT=900 scripts/swift-test.sh`

**第一趟**：2084 个用例 → 2015 passed / 68 skipped / **1 failed**。
唯一那条红是 `TeamsSettingsTests.testTeamsTabExists`：整张面板名单读到 `[calendar, jira, teams]`。
**根因查清了，不是回归**：本轮**先红那一版**（`showSettings` 还没接线、走 `.standard`）在
xctest 宿主的偏好域 `com.apple.dt.xctest.tool` 里留下了 `integrations.panel` 残值，
后面某次 `select(tab: teams)` 又往里加了一个。用一个临时探针用例打印宿主的
`UserDefaults.standard` 坐实了这一点（探针跑完即删）。处理两件事：

1. 删掉那个残值（**只动 xctest 宿主域，不碰用户的 `app.errand.dev`**）；
2. 把这条重锚断言改成不吃宿主偏好（§6.2 的说明），「默认恰四个」仍由注入偏好的用例精确钉住。

**第二趟（干净结果）**：见下表。

| | 第一趟 | 第二趟 |
| --- | --- | --- |
| 用例总数 | 2084 | 2084 |
| passed | 2015 | 2016 |
| skipped | 68 | 68 |
| failed | 1 | **0** |

**68 个跳过的构成**（串行日志里逐个有名字）：67 个 `*ShotProbe` / `JumpStartScreenshot`
（截图探针，本来就是按环境变量选择性开启的）＋ 1 个 `DisplayGuardTests.testTheSkipCarriesTheReason`
（"only checkable while the display is unavailable"，醒屏时必跳）。
**没有任何 look 用例因为锁屏被跳过**。

**屏幕探针**（`/tmp/lockcheck2`，直接执行）：两趟前后都是 `dict_locked=0 asleep=0`（醒屏、未锁）。

### 9.3 并行

`scripts/swift-test.sh`（默认 `--parallel --num-workers 8` ＋串行补跑 `MultiTagFilterTests`）：
**2069 ＋ 15，零红**（2069＋15＝2084，和串行那趟的总数对得上）。

### 9.4 三 smoke ／ L10n

| 检查 | 结果 |
| --- | --- |
| `scripts/app-smoke.sh` | 绿 |
| `scripts/swift-binding-smoke.sh` | 绿（"Swift 调用 Rust 核心成功：买猫粮 -> completed，收到 2 次变更通知"） |
| `scripts/csharp-binding-smoke.sh` | 绿（99 tests，99 passed） |
| `scripts/unused-l10n-keys.py --check` | exit 0：**零未用键，两语言键集合一致** |

### 9.5 look 与 AppLookHost

`SettingsLookTests` 两条新布局用例浅色（aqua）／深色（darkAqua）各跑一遍，只量点不取像素。
`AppLookTests.testTheMainWindowAndCards` 的类名单里**新增 `SettingsIntegrationsTabTests`**
（它现在也量几何），`SettingsLookTests` 本来就在名单里。嵌套宿主（Errand.app 的 SDK）实测：
两个类都 `Test Suite '…' passed`，整条 `AppLookTests` 用例 0 失败。

> 嵌套宿主逼出来的一处修正：换 pane 后**要再排一遍版**再量。`swift test` 的宿主碰巧量得到，
> Errand.app 的 SDK 下不排就量到没到位的几何（`visibleRect` 为空）。已在断言辅助里补上排版。

## 10. 新增文案（zh-Hans ＋ en）

| 键 | zh-Hans | en |
| --- | --- | --- |
| `settings.integrations.badge.builtin` | 内置 | Built-in |
| `settings.integrations.badge.plugin` | 插件 | Plug-in |
| `settings.integrations.add` | 加一个集成 | Add an integration |
| `settings.integrations.remove` | 把选中的集成移出面板 | Remove the selected integration from the panel |
| `settings.integrations.add.none` | 没有可加的集成了 | Nothing left to add |

显示名、开关标题、状态行**全部复用旧键**，没有新造同义词。

## 11. 改动清单

```
apps/macos/Sources/ErrandApp/IntegrationPlugin.swift                +185（新）
apps/macos/Sources/ErrandApp/SettingsWindow.swift                   +470 −…（master-detail）
apps/macos/Sources/ErrandApp/ErrandApplication.swift                +8 −…（showSettings 接线）
apps/macos/Sources/ErrandCommands/Localization/zh-Hans.json         +5 键
apps/macos/Sources/ErrandCommands/Localization/en.json              +5 键
apps/macos/Tests/ErrandAppTests/IntegrationRegistryTests.swift      +308（新，19 个用例）
apps/macos/Tests/ErrandAppTests/IntegrationPanelWiringTests.swift   +98（新，3 个用例）
apps/macos/Tests/ErrandAppTests/SettingsIntegrationsTabTests.swift  重写（8 → 21 个用例）
apps/macos/Tests/ErrandAppTests/SettingsLookTests.swift             重锚 2 条＋保留 N67 那条（3 个用例）
apps/macos/Tests/ErrandAppTests/JiraSettingsTests.swift             只改 testJiraTabExists
apps/macos/Tests/ErrandAppTests/TeamsSettingsTests.swift            只改 testTeamsTabExists
apps/macos/Tests/ErrandAppTests/AppLookTests.swift                  +1 类名（登记）
```

**核心零改动**；服务工厂、四个 pane 构造器、控件 target/action、状态行文案分支、刷新钩子零改动。

## 12. 留给后面的

- **N69**：右详情的暂存保存/撤销（本轮右详情仍即时生效，和 N64 一样）。
- 第三方插件的**动态加载**：规范里 `badge == .plugin` 那一格已经留着，目录现在只装内置四条。
- windows 端真正跑起来时，`integrationPlatform` 由平台层给真值（现在生产恒为 `.macOS`，
  windows 那一格是可注入的测试值）。