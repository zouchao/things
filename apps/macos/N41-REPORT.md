# N41 报告：快捷指令动作与 Siri（AppIntents）

分支 `w-n41`，从 main `47ffbe8` 开出。提交范围 `47ffbe8..HEAD`（下面这张表），没有推送，也没有合进 main。和 N42（小组件）并行，
共用的热点只动了很小的地方：`Package.swift` 加两个目标、`build-errand-app.sh` 加一行调用、
本地化表在末尾追加新键（原有的行一行没动）。`Info.plist`、entitlements 没改（主程序里的 AppIntents 不需要）。

## Things 怎么做（2026-12-28 用 curl 取）

读了这些页：支持文章 **9596775「Things Shortcuts Actions」**（技术文档，动作全表）、
**2955145「Using Apple Shortcuts」**、**2877019「Speaking to Siri」**、**1384628「Troubleshooting Siri」**、
2803573（URL scheme）、博客「Things for OS 27 and Siri AI」、Mac 发布说明（`culturedcode.com/things/releasenotes/`）。
搜索引擎（DuckDuckGo 的两个入口）在这台机器上取不到，只用官网。

### 动作全表（9596775：「Below are all the actions that Things provides」）

最低要求：**Things 3.17 + macOS 14 / iPadOS 17 / iOS 17 / visionOS 26**。四组加一个 Advanced，共 **13 个**：

| 组 | 动作 | 参数 | 返回 |
|---|---|---|---|
| Create | Create To-Do | Title、Parent、Heading、Start（On Date / Anytime / Someday，选 On Date 再多出 Start Date、Evening、Reminder Time）、Deadline、Tags、Status、Notes、Checklist、Show When Run | 新建的 Item |
| Create | Create To-Do with Quick Entry | 同上，少 Heading（「not supported… FB11859240」） | 没有返回：「does not exist as an Item… until you manually save it」 |
| Create | Create Heading | Title、Project、Show When Run | 新建的 Item |
| Create | Create Project | Title、Area、Start（+3）、Deadline、Tags、Status、Notes、Show When Run | 新建的 Item |
| Find | Find Items | Filters（Type、Title、Parent、Parent ID、Is Inbox、Start、Start Date、Evening、Reminder Date、Deadline、Tags、All Matching Tags、Status、Completion Date、Is Logged、Notes、Creation Date、Modification Date、ID、Parent ID）、Sort by（Title / Start / Reminder / Deadline / Completion / Creation / Modification / Random）、Limit | 命中的 Items，「limited to a maximum of 500」 |
| Find | Get Items | Type、Items | 这些 Items |
| Find | Get Selected Items | 无（「If multiple Things windows are open, the last active window is used」；Mac 侧边栏的选中读不到） | 选中的 Items |
| Edit | Edit Items | Edit（Set / Append / Prepend / Add / Remove / Remove All）、Detail（Title、Parent、Start、Reminder Time、Deadline、Tags、Status、Completion Date、Notes、Checklist、Creation Date）、Items | 改过的 Items；「changes… cannot be undone」，超过 99 项先警告 |
| Edit | Duplicate Items | Items（任务、分组标题、项目；「Duplicating areas is not supported」） | 副本 |
| Edit | Delete Items | Items（「Areas are ignored」）、Delete Immediately（关＝进垃圾箱） | 无；同样不可撤销、超过 99 项警告 |
| Show | Open List | List、Filter by Tags | 无；「Opens Things and shows the specified list」 |
| Show | Show Items | Items | 无；单项「shown inside its parent list」，多项「together in a special list」 |
| Advanced | Run Things URL | Things URL | 无；「can run the URL in the background without forcing Things to open」，需要前台的链接不行（FB11520039） |

两种自定义类型：

- **Item**：任务、分组标题、项目、领域。22 个属性（Type、Title、Parent、Heading、Is Inbox、Start、Start Date、
  Evening、Reminder Date、Deadline、Tags、All Matching Tags、Status、Completion Date、Is Logged、Notes、
  Checklist、Creation Date、Modification Date、ID、Parent ID）。「Not all properties are available for each type」。
- **List**：「Currently, this List type can only be used in the Open List action. It has no properties that you can access.」
  成员是侧边栏六个（Inbox、Today、Upcoming、Anytime、Someday、Logbook）、快速查找能去的五个
  （Tomorrow、Deadlines、Repeating、All Projects、Logged Projects），加上每个领域、每个项目、每个标签。

发布说明：3.15「Apple Shortcuts integration」；3.17「Rebuilt existing actions with the new App Intents framework」
（Create To-Do、Open List、Show Items、Run Things URL）＋「Added nine new actions」（另外九个）；
3.24「Full integration with Siri AI」「Full integration with Spotlight」；
**3.24.1「Added "Ask Siri" to the context menu when Control-clicking a to-do or project in a list」**。

### 「Ask Siri」到底做什么：资料里没有

只有上面那一句发布说明。9596775、2877019、1384628、OS 27 的博客都没提它，也没有带它的菜单截图，
没写它在菜单的哪一格、点了以后发生什么。也没有公开 API 能「带着这一项去问 Siri」：
本机 SDK（macOS 27.3）的 AppIntents 接口里没有任何 Siri 入口，AppKit 头文件里也没有；
公开的 `AssistantSchemas` 域只有 books / browser / camera / files / journal / mail / photos / presentation /
reader / spreadsheet / system / visualIntelligence / whiteboard / wordProcessor，**没有 reminders 或 tasks 域**，
所以也接不上系统「提醒我…」那一套。

### Siri（2877019、1384628）

- 普通 Siri 的说法：「In Things, remind me to buy milk」「…tomorrow at 10 AM」「add buy milk to my Shopping list」
  「Show my Today list in Things」。技巧：说 task 不说 to-do，说 list 不说 project/area/tag，
  一定要带应用名，否则 Siri 交给「提醒事项」。
- Siri AI（OS 27，Beta）能听自然句子。
- 限制：不能设截止日期、不能加清单、不能建重复任务；一个任务只认一个日期（开始日）；
  不认「今天」「计划」这种按日期分的列表（要说「安排到某天」）；一次只能一个任务。

## 做了什么

### 新模块 `ErrandIntents`（`apps/macos/Sources/ErrandIntents`）

AppIntents 放在主程序里，不用扩展。模块不依赖 `ErrandApp`（窗口经 `IntentPresenting` 注入），
所以动作的逻辑可以脱离界面测。

| 文件 | 内容 |
|---|---|
| `IntentRuntime.swift` | 运行时入口、`IntentActivity`（本进程的动作活动）、`IntentFailure`、`IntentPresenting`、`IntentQuickEntry`、`SiriDonation` |
| `IntentEntities.swift` | `ErrandItem`、`ErrandList` 两种 AppEntity，`ErrandItemKind` / `ErrandStart` / `ErrandStatus` 三个 AppEnum |
| `IntentQueries.swift` | 两个查询：`EntityQuery` + `EntityStringQuery` + `EnumerableEntityQuery`（按 ID 取、按字找、给候选、列全部） |
| `IntentLibrary.swift` | 真正干活的一层，主线程，直接用界面的 `CoreTaskStore` |
| `CreateIntents.swift` | Create To-Do / with Quick Entry / Create Heading / Create Project |
| `ItemIntents.swift` | Find / Get / Get Selected / Edit / Duplicate / Delete / Open List / Show Items / Run Errand URL |
| `AppShortcuts.swift` | `ErrandAppShortcuts`：六个动作的中英文 Siri 短语 |

13 个动作和 Things 一一对应（名字照译，参数照文章）。`Edit Items` 的 Edit / Detail 做成两个 AppEnum。

### 一步撤销

Create To-Do 走的是**快速添加用的同一条核心命令** `quick_entry`：标题、备注、清单、计划、提醒、截止日、
标签（含新建标签）、清单项一起提交，`todo.create` 一步撤销（有测试：撤销后任务不存在）。
Create Project / Create Heading / Edit / Duplicate / Delete 也走界面用的那批命令。

### 应用没开着的时候

系统为了跑动作把应用拉起来。原来的启动会 `orderFront` 并按库里的布局恢复窗口——那就是「把窗口摆到用户脸上」。
现在：**窗口照旧建好、照旧按布局还原（连日志 `restored N window(s)` 都不变），但「放到前面」延后 0.4 秒**；
这段时间里有动作开始跑，就认定是后台启动，窗口不摆、应用不激活（`services.activate` 一次都不调）。
用户自己的动作（Dock 图标、`errand://` 链接、通知点击、CLI `errand show`、第二个实例转交）立刻摆出来，不等。
活动记在 `IntentActivity`（进程级）而不是某一个运行时实例上：应用装运行时之前动作可能已经在等它了。

### 「问问 Siri」

Things 把它加在右键菜单里，位置和行为都没资料。Errand 放在**「共享 ›」的第一项**（往外送的那一组），
下面一条分隔线，再是拷贝 / 拷贝为 JSON / 拷贝链接 / 邮件·信息·隔空投送 / 更多…；
**顶层菜单的顺序一格没动**（N18 照用户截图排的那一份）。点了把选中项的 `Show Items` 动作**捐给 Siri**
（`AppIntent.donate()`）——这是公开 API 能做到的那一半，Siri 建议和 Spotlight 里会出现这些项。
捐赠的闭包可以换掉，测试不碰系统。**这一条是 Errand 自己的解读，不是照抄。**

### 元数据：SwiftPM 不做这一步

这是这次最容易漏掉的地方：**SwiftPM 已经替每个源文件生成 `*.swiftconstvalues`（编译期常量），
但不跑 Xcode 的 `appintentsmetadataprocessor`**。没有它产出的 `Contents/Resources/Metadata.appintents`，
快捷指令里一个动作都不会出现——代码写得再对也白搭。

新脚本 `scripts/build-appintents-metadata.sh` 补上这一步（`build-errand-app.sh` 只加一行调用）：

- 找到 `ErrandIntents` 的 const values，跑处理器，输出到 `Contents/Resources`；
- 短语两种语言都写在 `phrases` 里，所以传 `--no-app-shortcuts-localization`（没有 `AppShortcuts.strings` 短语表）；
- 动作标题、参数名、枚举值走 `LocalizedStringResource`，文案在 `Localization/*.json` 的 `intent.*` 键里，
  脚本把它们写成 `en.lproj/Localizable.strings` 和 `zh-Hans.lproj/Localizable.strings`（各 109 条）；
- 处理器不在（只装了 Command Line Tools）时报错退出，并说明可以用 `ERRAND_SKIP_APPINTENTS=1` 跳过。

构建出来的包实测：**13 个动作、2 个实体、2 个查询、5 个枚举、6 个快捷指令**，短语中英文都在。

### 字符串

`Localization/{en,zh-Hans}.json` 各追加 110 个键（91 个动作/参数/属性/枚举/短语标题 + 18 条错误文案 + `menu.row.ask_siri`）。
原有的行一行没改，只在末尾加了一块，方便和 N42 合并。`scripts/unused-l10n-keys.py --check` 干净。

## 和 Things 不一样的地方（都标出来）

### 做不了的，动作会明确报错

| 事情 | Things | Errand | 为什么 |
|---|---|---|---|
| Delete Items 的 **Delete Immediately** | 开＝立刻永久删除 | 报 `no_permanent_delete`：「Errand 只能把项移入垃圾箱。要彻底删除，请清空垃圾箱。」数据一点不动 | 核心只有「移入垃圾箱」（`todo.delete`）和「清空整个垃圾箱」（`trash.empty`），没有「永久删除这几项」的命令。要补得改核心：`Command::DeleteForever { ids }` + 命令目录 + FFI + 三端契约，还会出现在快捷键帮助面板里。这次没动核心 |
| Duplicate Items 传**分组标题** | 支持 | 报 `cannot_duplicate_heading` | 核心没有复制分组标题的命令（`todo.duplicate` 只认任务和笔记，项目走 `project.duplicate`） |
| Find Items 的 **Sort by** | 八种排序 | 没有这个参数 | 结果的顺序就是应用列表里的顺序；核心的 search 不接受排序参数 |
| Find Items 的**日期区间**筛选（Creation / Modification / Completion / Reminder Date）、**All Matching Tags**、**Evening**、**ID** | 有 | 没有 | 核心没有对应的查询；这次只做能直接落到现有查询上的那些（见下） |
| Edit Items 的 **Completion Date / Creation Date** | 能改 | 没有这两个 Detail | 核心没有改这两个时间的命令 |
| Show Items 传**多项** | 「together in a special list」 | 定位到第一项 | Errand 没有「混在一起的临时列表」这种页 |
| Open List 的 **Filter by Tags** 传多个 | 多个标签 | 只用第一个 | 界面的筛选条一次只有一个标签（`ListFilter.tag`） |
| Create To-Do **标题为空** | 「All parameters are optional」 | 报 `needs_title` | 核心不存空白任务（界面里空白新任务也是丢掉） |

Find Items 实际支持的筛选：Type、Title、Notes、Parent ID、Is Inbox、Start、Start Date（等于某一天）、
Deadline（等于某一天）、Tag、Status、Is Logged、Limit（上限 500，和 Things 一样）。
有 Title 或 Notes 时走核心的全文搜索（和「继续搜索」同一套规范化），否则遍历应用的列表取并集。

### Errand 自己加的 / 自己的做法

- **List 里多了 `notes` 和 `trash`**：Errand 有这两页（N31、N16），Things 的 List 类型里没有。
- **Create To-Do 的 Parent 可以是内置列表**：收件箱 / 今天 / 明天 / 随时 / 某天 / 某一天 → 换成对应的排期；
  显式给了 Start 时以 Start 为准。Things 的 Parent 只接项目或领域。
- **不存在的标签名会新建**（和快速添加面板一样）。Things 的 URL scheme 要求标签已存在；
  快捷指令里到底建不建，文章没写，这是我定的。
- **Status 不是 Open、清单里有 `- [x]`** 时多走一两条命令，撤销栈里就是两三步。
  核心没有「一次建出已完成任务」的命令。普通情况（默认 Open、纯文本清单）是一步。
- **清单的 `- [~]`（取消）按已完成存**：Errand 的清单项只有完成 / 未完成两种状态。
- **笔记（N31）在 Item 里算 To-Do**：Things 没有笔记这种类型，Errand 的笔记没有勾选框，
  但 Shortcuts 里和任务同类型。
- **「问问 Siri」的位置和行为**是我定的（见上）。
- **Edit Items 的 Tags「设为」**＝先清空再加，两条命令两步撤销。
- **Edit Items 的 Checklist「插到开头」**：核心的加清单只能加在末尾，所以加完再把新行挪到原来的第一行前面。

## 测试

先写测试、看它失败，再实现。

- **Create 那一组是真红过的**：先只写动作的壳（`perform()` 里抛 `not_implemented`）和 10 个测试，
  跑下来 9 个失败（提交 `af5f2f0`），再实现 `IntentLibrary`（提交 `2b1afa0`）转绿。
- 后面几组（Find / Edit / Duplicate / Delete / Open / Show / URL、实体与查询、短语、后台启动、问问 Siri）
  是实现和测试一起写的，用**回改检验**证明测试真的在管这件事（见下表）。

| 测试文件 | 个数 | 管什么 |
|---|---|---|
| `ErrandIntentsTests/CreateIntentTests` | 10 | 不填参数进收件箱；七个参数一条命令一步撤销；今晚 + 提醒；某天 / 随时；已完成；空标题报错；不存在的清单报错且不留数据；建项目带领域 / 截止日 / 标签；分组标题要有项目；快速添加只预填不入库 |
| `ErrandIntentsTests/ItemIntentTests` | 20 | 按类型 / 标题 / 标签 / 所属 / 收件箱 / 状态找；上限；读选中项；Get Items 重读并按类型过滤；改标题 / 备注 / 状态；标签加减清空；日期认自然语言；改所属；清单插到开头 / 替换（含 `- [x]`）；项目进垃圾箱后查找不整个失败；复制两份一步撤销；删除进垃圾箱；立即删除报错且不动数据；打开清单 + 标签筛选；内置名；定位到项；后台跑 URL 不显示窗口；没有窗口时报错 |
| `ErrandIntentsTests/EntityQueryTests` | 7 | 按 ID 取、按字找、候选是今天、全部项（含项目里的、领域里的、某天的、日志里的、分组标题、领域，按 ID 去重）；属性和核心一致；清单表有内置 + 领域 + 项目 + 标签；中英文名都能找；按标题解析清单 |
| `ErrandIntentsTests/AppShortcutTests` | 4 | 每个快捷指令都有中文和英文短语；每句都带应用名；「显示某个清单」把清单参数插进短语；每个不超过 10 句 |
| `ErrandAppTests/BackgroundLaunchTests` | 8 | 正常启动照旧显示窗口；启动时有动作在跑 → 不摆窗口、不激活；宽限期内动作开始 → 不摆；没有动作 → 到点摆出来；Dock / 链接立刻摆；宽限期内退出仍存布局；**后台跑一次动作不把用户布局清空** |
| `ErrandAppTests/AskSiriTests` | 5 | 共享 › 第一项是「问问 Siri」，下面分隔线，顶层顺序没动；点了捐赠选中项；没接线时置灰；中英文标题；没有运行时时什么都不做 |

### 回改检验（改坏 → 对应测试失败 → 改回）

| 改坏什么 | 结果 |
|---|---|
| 新建时不把清单交给同一条命令 | `testCreateToDoCarriesEveryParameterInOneUndoStep` 失败 |
| 启动摆窗口不看动作活动 | `BackgroundLaunchTests` 8 个里 4 个失败 |
| 共享 › 里不放「问问 Siri」 | `AskSiriTests` 失败（捐赠次数 0） |
| 「打开清单」的两条中文短语都去掉 | `testEveryShortcutHasChineseAndEnglishPhrases` 失败 |
| 查找不截断到 Limit | `testFindItemsLimitAndStatus` 失败（5 ≠ 2） |
| 清单不按标题解析 | `testResolvingAListAcceptsItsTitle` 失败 |
| 快速添加顺手把任务存了 | `testQuickEntryIntentFillsThePanelInsteadOfSaving` 失败 |

第一轮有两条「改坏了还是过」：只去掉一条中文短语（那个动作还有两条中文的），
和快速添加那条测试只查了收件箱（测试数据是「某天」，存到别的列表去了）。
两条都改强了再跑，才真的失败——测试弱，不是代码对。

## 截图：这次拍不了

界面只有一处改动：任务行 ⌃-点按 › 共享 › 的第一项。探针写好了：
`apps/macos/Tests/ErrandAppTests/AppIntentsShotProbe.swift`，在和 Errand.app 一样的外观里拍
（`AppLookHost`，N24/N38），菜单真弹出来、窗口 `orderBack` 不抢前台。

**这台机器现在屏幕是锁着而且睡着的**（`CGDisplayIsAsleep(main) == 1`、
`CGSessionCopyCurrentDictionary()` 里 `CGSSessionScreenIsLocked == 1`），`screencapture -l` 一张也写不出来。
不是探针的问题：仓库里原有的 `ContextMenuShotProbe` 同样跑、同样一张也没有。
macOS 27 上 `CGWindowListCreateImage` 已经不可用（要用 ScreenCaptureKit，同样要亮屏和录屏权限）。

屏幕亮了以后重拍：

```sh
cd apps/macos
ERRAND_APPINTENTS_SHOTS=../../docs/things-reference swift test --filter AppIntentsShotProbe
```

出 `errand-appintents-light.png`、`errand-appintents-dark.png`。
另外仓库里已有的 `errand-copyas-2-share-{light,dark}.png`（N30 拍的共享子菜单）现在少了这一项，
屏幕亮了以后用 `ERRAND_COPYAS_SHOTS=… swift test --filter CopyAsShotProbe` 一起重拍。

## 要上手试的（这台机器上做不了）

1. **Shortcuts.app 里真的看见这些动作**：元数据已经进包（13 个动作、2 个实体、6 个快捷指令，实测），
   但要 LaunchServices 登记、Shortcuts 重新读一遍才看得到。开发包是 ad-hoc 签名，
   正式要 Developer ID + 公证（D1）。试法：把 `Errand.app` 放到 `/Applications` 以外的地方启动一次，
   打开 Shortcuts.app 搜「Errand」，看 13 个动作和参数名（中英文各切一次系统语言）。
2. **Siri 短语真的能触发**：要系统里开着 Siri，说「在 Errand 里新建任务」「Show Today in Errand」。
   短语的匹配完全由系统决定，代码这边只能保证短语在元数据里。
3. **应用没开着时跑动作**：退出 Errand，在 Shortcuts 里跑「新建任务」，确认任务建出来了、
   **窗口没有弹到脸上、应用没有抢前台**。逻辑有 8 个单元测试，但「系统怎么把应用拉起来」这一段
   只有真跑一次才算数。
4. **「问问 Siri」的捐赠效果**：点一下，看 Siri 建议 / Spotlight 里有没有出现这一项。
   捐赠走 `AppIntent.donate()`，系统收不收、多久生效不由我们决定。
5. **`open -n -g` 的后台启动**：`scripts/app-smoke.sh` 已经在临时库上跑过（见下表），
   但那是普通后台启动，不是「为跑动作而启动」。

## 留给以后

- **永久删除这几项**（Delete Immediately）：核心加 `Command::DeleteForever { ids }`，
  照 `EmptyTrash` 那段写（`deleted_at`），加命令目录项、FFI、三端契约。会出现在快捷键帮助面板里，要一起看。
- **复制分组标题**：核心加一条命令。
- **Find Items 的 Sort by 和日期区间筛选**：要么核心给一个带排序和范围的查询，要么在 Swift 侧排（现在没有）。
- **Show Items 多项的「临时列表」**：Errand 没有这种页，要先设计。
- **Open List 多个标签筛选**：界面的筛选条现在只支持一个标签。
- Things 的 **Siri AI / Spotlight 深度集成**（3.24）：公开的 `AssistantSchemas` 没有 reminders 域，接不上；
  CoreSpotlight 索引是另一件事，没做。
- **「问问 Siri」到底该做什么**：Things 的资料里查不到。用户如果有 3.24.1 的截图或者愿意点一下看看，
  可以照着改。

## 检查

| 检查 | 结果 |
|---|---|
| `cd core && cargo test --no-fail-fast` | **684 通过，0 失败，4 忽略**（核心一行没改） |
| `cargo clippy --all-targets -- -D warnings` | 干净 |
| `cargo fmt --check` | 干净 |
| `scripts/swift-test.sh` 第一轮 | 1464 个，72 跳过，**8 失败** —— 见下 |
| `scripts/swift-test.sh` 第二轮 | **1465 个，72 跳过，0 失败** |
| `scripts/csharp-binding-smoke.sh` | **55 通过**（C# 端一行没改） |
| `scripts/app-smoke.sh` | **ok**：临时库、`open -n -g`，签名验过，包里 13 个动作 / 2 个实体 / 6 个快捷指令；重启后 `restored 1 window(s)`（启动改动没有破坏窗口恢复） |
| `scripts/unused-l10n-keys.py --check` | 干净（中英文键一致，没有没用到的键） |

第一轮的 8 个失败都在两个老测试和一个新测试上，都是真问题，已修（提交 `c1260e1`）：

- `ContextMenuThingsTests.testShareSubmenuSharesTitleAndNotesAsPlainText`、
  `CopyAsTests.testShareCopiesTheSameText`：它们假设共享 › 的第一项就是「拷贝」。
  现在前面多了「问问 Siri」和一条分隔线，两个测试跟着往后挪两格（断言没放松，还多查了分隔线）。
- `BackgroundLaunchTests.testTheAppKeepsAPresenterForTheActions`（新加的）：
  **运行时原来弱引用界面接线，启动后立刻就被释放了**——真应用里凡是要窗口的动作都会报 `no_window`。
  改成强引用（接线自己弱引用应用，不成环）。这个 bug 单元测试原来抓不到，因为测试自己留着替身。
  顺带：退出时清掉运行时，动作不会再用到已经关掉的库。

各目标（第二轮）：ErrandAppTests 660、ErrandListTests 425、ErrandPlatformTests 124、
ErrandCoreStoreTests 82、ErrandSidebarTests 65、ErrandCommandsTests 45、
**ErrandIntentsTests 41（新增）**、ErrandQuickFindTests 21、ErrandCoreTests 2。

**跳过的 72 个**：60 个是截图探针（要设环境变量才跑，含新加的 `AppIntentsShotProbe`）；
另外 12 个要亮屏，这台机器屏幕锁着而且睡着，全部跳过：
`CardLayoutTests` 5 个、`ChecklistInteractionTests` 3 个、
`QuickEntryLayoutTests.testPressingTheStripTracksUntilTheMouseIsReleased`、
`GetInfoTests.testTheKeysReachTheDialog`、
`NewTaskUserPathTests.testNewTasksEndedBySidebarClickOrReturnKeepTheirCellsFullHeight`、
`PopoverAnchorTests.testOnScreenTheDatePanelTouchesTheSelectedRow`。

## 提交

| 提交 | 内容 |
|---|---|
| `af5f2f0` | `ErrandIntents` 的动作外壳、两种实体、查询、`IntentLibrary` 的接口；Create 那一组 10 个测试（红：9 个失败） |
| `2b1afa0` | `IntentLibrary` 实现：新建走 `quick_entry` 一条命令，读项、读清单、查找 |
| `84374a1` | 另外 17 个动作测试；`ErrandAppShortcuts` 的中英文短语和 4 个短语测试 |
| `88a6e53` | 启动摆窗口延后 + 后台启动不摆窗口（8 个测试）；共享 › 的「问问 Siri」和捐赠（5 个测试）；中英文文案 |
| `ec30000` | `scripts/build-appintents-metadata.sh`（元数据 + `.lproj` 文案），`build-errand-app.sh` 加一行；实体与查询 7 个测试；`docs/things-reference/README.md` 的 N41 一节和 N18 那一行 |
| `808768e` | 清单「插到开头」；后台跑动作不清空窗口布局；复制不再吞掉快照失败；删掉没人读的代码；`AppIntentsShotProbe` |
| `c1260e1` | 界面接线改强引用（真应用里会全部 `no_window` 的 bug）；退出清运行时；两个老的共享测试跟着菜单挪位 |
| 本报告 | `apps/macos/N41-REPORT.md`（含检查表），两处偏差在代码里也注了一句 |
