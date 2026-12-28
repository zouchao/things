# N41 报告：快捷指令动作与 Siri（AppIntents）

分支 `w-n41`，从 main `47ffbe8` 开出。提交范围见文末，没有推送，也没有合进 main。和 N42（小组件）并行，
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
