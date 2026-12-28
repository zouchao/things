# N44：Show Items 的多项特殊列表；Open List 的多标签筛选（N41 留下的两条）

分支 `w-n44`，从 `a7dfbe4` 起的九个功能提交（基线 main `7bf0a4e`），之后是 **N44b 收尾**：
把 main `f3b1930`（N43 已合入）合进本分支，合并提交 `f05c5b9`，再一个收尾提交。
和 N43 并行时共享热点（核心 `commands.rs`/`ops.rs`/视图、FFI `lib.rs`、契约样例、Localization、`ErrandIntents`、
`MainWindowController.swift`、筛选条）上的改动都尽量小、就地；没有动 N43 负责的新命令和 Find Items 查询。
合并后两边的东西都在，见下面「N44b：合并 main」。

## 先查 Things 怎么做的

用 curl 取了支持文章 9596775（Shortcuts 动作）、2803581（Using Tags）、2785159（Mac 快捷键）、2803573（URL scheme），
另外把 culturedcode.com 站点地图里的**全部 282 页**和 Mac 发布说明抓下来逐页搜了一遍（2026-12-28）。
搜索引擎在这台机器上不可用（Google / DuckDuckGo 连不上，Bing 返回的是忽略查询词的缓存结果），所以只用了官方站点。

### 多个标签是**交集**，不是并集

文章 2803581「Filter a list by tag」原文：

> Click the tag to filter the list. Click **All** to clear the filter and see the entire list again.
> You can also filter by more than one tag at a time. Simply hold down **⌘ Cmd** as you click more tags –
> you will then see any items in the list that contain **all** the tags you've selected.

iPad / iPhone 那一段同样写「This will show you to-dos that contain **all** of the tags」。
快捷键文章 2785159 的「Tag & Filter」一栏：

| Things 的说法 | 键 |
|---|---|
| Filter by tag | ^⌥ + 标签快捷键 |
| Filter by multiple tags | ⌘ + 点按标签 |
| Escape filtered state | ^⌃Esc |

URL scheme 文章 2803573 的 `show` 命令也有 `filter`：「Comma separated strings corresponding to the titles of
tags that the list should be filtered by」——复数，逗号分隔。

**没有资料的部分**：几个选中胶囊长什么样（所有配图，包括 `list-anytime-tag-filter.jpg`，都只选中一个）、
普通点按已选中的那一项会不会取消、··· 菜单在多标签时怎么办、^⌥+快捷键是加选还是替换。
发布说明里只有修 bug 的句子（「the wrong ••• menu could appear when using the tag filter bar」、
「a tag filter wasn't cleared when switching between lists」、「filtering by a tag's keyboard shortcut if that tag
was visible in the filter bar but not directly applied to any of the to-dos」、3.21.14 的「filtered by 'No Tag'」）。

### Show Items 的「special list」：只有一句话，没有图

文章 9596775：

> Opens Things and shows the items passed into the action. If you pass a single item, it will be shown
> inside its parent list. If you pass multiple items, they will be shown together in a **special list**.

「special list」这个词全站出现 6 次：5 次说的是 Quick Find 的那几个列表（2803579、2803584、2803571、8491676），
第 6 次就是这里。**没有任何页面、图片、视频、博客或发布说明展示过这个列表**——不知道它叫什么、有没有图标、
能不能编辑或排序、成员被删掉以后怎么办、重启后还在不在。Shortcuts 那篇文章一张图都没有；
2023 年的「Shortcuts Reloaded」博客只有一张封面。本机也没装 Things，没法看实物。

所以这一页是**Errand 自己设计的**，照 Things 的风格来，下面把每一处自定的地方都标出来。

## 做了什么

### 1. 核心：成员集合 + 标签交集

- `PageKey::Items(Vec<String>)`（`core/errand-core/src/domain.rs`、`organize.rs`）：成员就是给定的这些 ID，
  **按给定顺序**，重复的只留第一次，不存在的跳过。走已有的 `views::load_ids`，不是成员查询——
  所以进了垃圾箱、入了日志、已完成的项照样列出来（调用方点名要它们）。一个 `Plain` 组，和标签页一样。
- `ListQuery.tag: Option<String>` → **`tags: Vec<String>`**，交集：每个标签展开成「它和它的子标签」一组，
  行要每一组里都命中一个；继承的标签（领域、项目的）照旧算。空数组＝不筛选。
  `search_page` 的 `tag` 参数同样改成 `tags: &[String]`（继续搜索的结果页用的是同一个筛选条）。
- FFI：`list_page(key, tags, hide_later)`、`search_page(query, scope, tags)`；`key` 多认一个 `items:<id>,<id>`。
- `errand://show?ids=a,b,c` → `ShowView { view: "items:a,b,c" }`。每一项都要存在（和单项的 `show?id=` 一样）。
  **单个 `id` 的行为一个字没改**，还是定位到它所在的列表。`id` / `view` / `ids` 三选一。
- `errand copy` 的 `ids_in` 和 `list_link` 认 `items:`：拷贝这一页的项、拷贝链接给 `show?ids=`。

正式版之前不做兼容（用户定的规矩）：`ListQuery.tag` 直接改名换类型，没有留旧字段、旧签名或转接层。
三端契约样例的 `list_page` 步骤仍然认旧的 `tag`（一个），另加 `tags`（几个）和 `ids`（成员集合）。

### 2. 筛选条：几个胶囊

`apps/macos/Sources/ErrandApp/TagFilterBar.swift`、`ErrandList/TaskListOrganize.swift`：

- 选中的每一项都是实心灰胶囊（和原来选中一项时同一个样式），「全部」只在一个都没选时实心。
- **普通点按**＝只按这一个筛（和以前完全一样，重复点同一个是幂等的）；**⌘-点按**＝加选 / 取消这一个；
  「全部」清空；Esc / ⌃Esc 清空；换列表清空。^⌥+标签快捷键还是只按那一个。
- 窄窗口：**选中的那几个都留在条上**（原来只保一个），其余按顺序放，放不下的收进 ···。
- ··· 菜单：每个标签一对菜单项——普通项只按它筛（和以前一样），按住 ⌘ 时换成 `isAlternate` 的那一项，加选 / 取消它。
  选中的项在菜单里打勾。
- `ListFilter.tags`、`ListHeader.selectedTags`、`TaskListController.tagFilters` 都成了数组；
  `setTagFilter(_:)` 保留成「只按这一个」的便捷写法（⌃⌥快捷键、原来的测试都用它）。

### 3. 特殊列表这一页

`ViewID.items([String])`，键 `items:a,b`：

- 标题 **「显示的项」/「Shown Items」**，没有标题图标——照只读的标签页（N32，`errand-n32-tagpage-*.png`）。
- 行的样子、备注预览、所属副标题、日期块、标签胶囊、截止旗全部走别的列表同一套代码
  （`TaskListModel.Row` 的 `default` 分支：显示所属副标题，和标签页一样）。
- **只读**：不能新建（`allowsCreate = false`，`createTarget` 明确报错）、不能手动排序。
  卡片照常能打开、能勾选、能改——和标签页一样。
- 顶部有标签筛选条（交集），标题后面 ··· › 共享 ›（拷贝 / 拷贝为 JSON / 拷贝链接）。
- 入口：Show Items 传多项、`errand://show?ids=`。**不进侧边栏、不进 Quick Find、不进「前往」**。
- **窗口恢复：临时的，不恢复**。`window_state::can_show` 不认识 `items:` 这个种类，
  所以退出时开着这一页的窗口，重启后回到「今天」。这是选定的行为，核心和界面两层都有测试。

### 4. 快捷指令

- `ShowItemsIntent`：0 项仍报 `needs_items`；1 项 `presentItem`（定位到它所在的列表，行为不变）；
  多项 `presentItems`（开特殊列表，按传入顺序）。
- `OpenListIntent`：`Filter by Tags` 的**每一个**名字都解析成 ID 传下去；有一个不认识就整个报 `unknown_tag`，
  什么都不显示（原来是只用第一个）。
- `IntentPresenting` 多一个 `presentItems(_:)`；`presentList(_:tag:)` → `presentList(_:tags:)`。

## 哪些是 Errand 自己定的（Things 没有资料）

| 事情 | Errand 的做法 | 为什么 |
|---|---|---|
| 特殊列表叫什么 | 「显示的项」/「Shown Items」 | Things 只说「a special list」，没给名字 |
| 标题图标 | 没有 | 最接近的标签页也没有图标；Things 那几个 Quick Find 列表才有 |
| 能不能编辑 | 只读（不能新建、不能排序），卡片照常能改 | 文章没说；照只读的标签页 |
| 顺序 | 按调用方给的顺序 | 「exactly the given items」；没有任何资料说它按列表顺序排 |
| 分组标题、领域 | **不显示**（见下） | Errand 里它们不是行 |
| 成员被删 / 已完成 | 照样列出来（垃圾箱、日志里的也在） | 成员是显式给的，不是查询算的 |
| 重启 | 不恢复，回到今天 | 临时集合；文章没说 |
| 几个选中胶囊的样子 | 都是实心胶囊，「全部」只在没选时实心 | 所有配图都只选中一个 |
| 普通点按已选中的那一项 | 不变（幂等） | 保持单标签行为不变 |
| ··· 菜单的多标签 | 每个标签一对：普通项替换，⌘ 项加选 | Things 只说了条上 ⌘-点按 |
| ^⌥+标签快捷键 | 还是只按那一个 | 文章把它和「⌘+点按」分成两条 |
| 筛选里有个标签被删了 | 自动退出那一个，其余留着 | 否则交集永远命中不了，条上也没有它可点 |

**分组标题和领域**：Things 的 Item 类型包含它们，Errand 的 `ErrandItem` 也包含。但 Errand 的列表里
**没有「领域行」「分组标题行」**——领域是侧边栏的列表和分组标题，分组标题是项目里的一节。
把它们做成行要新增行种类，牵动行绘制、选择、命令可用性一大片（`isNote` 一个种类就散在 33 处）。
这次没做：特殊列表只列它能列的（任务、笔记、项目），传进来的分组标题和领域**跳过**，
不静默改数据、也不整个报错。全是分组标题 / 领域时就是一个空页。有测试盯着这个行为。

**一处顺带改掉的旧行为**：以前筛选标签的 ID 不存在时等于「不筛选」（`family` 返回空集）。
交集里那样会让 `[甲, 不存在]` 退化成 `[甲]`，所以改成「这一组谁也命中不了」＝空页。
界面够不到这个分支（筛选条只给真的标签），加上上面那条「删掉就退出筛选」，用户看到的行为不变。

## 测试

先写测试、看它失败，再实现。

- **核心是真红过的**：先加 `PageKey::Items`（返回空页）和 `tags` 字段（只用第一个）这两个壳，
  19 个新测试跑下来 **15 个失败**（提交 `a7dfbe4`），再实现（`517d7d1`）转绿。
- **Swift 侧**：新 API 先让测试编译不过（红），补齐数据源和界面后，
  窄条保留选中项那条**真的失败了**（`[true,false,false]` ≠ 期望），才发现布局算法会把先放进去的选中项挤掉；
  改成「先把『全部』和选中的钉住，再按顺序填」。
- **截图探针又抓到一个真 bug**：··· 菜单根本弹不出来。`NSMenuItem` 的 `keyEquivalentModifierMask`
  默认就是 `.command`，普通项和 ⌘ 的 `isAlternate` 项修饰键一样，`NSMenu.popUp` 直接返回、菜单不出现。
  给普通项设成 `[]` 才正常。现在有测试盯着这一对修饰键。

| 测试文件 | 个数 | 管什么 |
|---|---|---|
| `core/errand-core/tests/special_list.rs` | 11 | 成员就是给的那几项、按给定顺序；混 kinds；空集合；不存在跳过 / 重复折叠；垃圾箱和日志里的照样在；分组标题和领域跳过；筛选条与交集；`hide_later` 不适用；单项仍定位；`show?ids=`；重启回到今天 |
| `core/errand-core/tests/multi_tag_filter.rs` | 8 | 两个标签是交集；一个标签和重复标签行为不变；每个标签仍覆盖子标签；继承的标签每一组都算；筛选条不随筛选变窄；命中不了就空页；标签页和搜索页也支持多个；不存在的标签命中不了 |
| `core/fixtures/contract/multi_tag.json` | 19 步 | 三端重放：`tag` 与 `tags` 等价、交集、顺序无关、重复、子标签、标签页 |
| `core/fixtures/contract/special_list.json` | 16 步 | 三端重放：`ids` 的顺序、混 kinds、空集、跳过与折叠、交集、删掉和完成后仍在 |
| `ErrandListTests/SpecialListTests` | 13 | 视图键往返；顺序；混 kinds 的行外观（饼图、笔记纸、所属副标题、备注）；空页；只读；标题中英文；交集筛选；垃圾箱 / 已完成；标签改名后刷新；不能新建；卡片照常能开能改；`query` 走列表页；链接 |
| `ErrandAppTests/MultiTagFilterTests` | 15 | 几个实心胶囊；普通 / ⌘-点按；窄条保留全部选中项；··· 的 ⌘ 项；接到列表的交集；⌘ 取消到「全部」；普通点按替换；Esc 与 ⌃⌥快捷键；换列表清空；删标签退出筛选；搜索结果页也是交集；特殊列表的共享菜单与链接；只读且不恢复 |
| `ErrandIntentsTests/SpecialListIntentTests` | 8 | 多项开特殊列表；单项仍定位；0 项报错；分组标题 / 领域跳过；N43 的 Find（带排序）接 Show Items 后顺序不变；Open List 带上全部标签；一个 / 零个标签不变；不认识的标签报错且不显示 |

### 回改检验（改坏 → 对应测试失败 → 改回）

| 改坏什么 | 结果 |
|---|---|
| 交集改成并集（`all` → `any`） | `multi_tag_filter` 8 个里 5 个失败，契约重放失败 |
| 特殊列表不按给定顺序（直接用 `load_ids` 的顺序） | `lists_exactly_the_given_items_in_the_given_order` 失败，契约重放失败 |
| 单项也开特殊列表 | `one_item_is_still_revealed_in_its_own_list` 失败 |
| Show Items 多项只定位第一项 | `testShowItemsWithSeveralItemsOpensTheSpecialList` 失败（2 条断言） |
| Open List 只用第一个标签 | `testOpenListPassesEveryTagItWasGiven` 失败 |
| ⌘-点按不加选（当成普通点按） | `MultiTagFilterTests` 2 个用例、6 条断言失败 |
| 窄条不钉住选中的标签 | `testEverySelectedTagStaysOnANarrowBar` 和旧的 `testASelectedTagThatWouldOverflowStaysVisible` 都失败 |
| 特殊列表不按给定顺序（合并后重跑 Find→Show） | `testFindItemsSortedThenShowItemsKeepsThatOrder` 失败（回到库里的顺序） |
| 搜索结果页 ⌘-点按不加选 | `testTheSearchResultsPageFiltersByAllItsTagsToo` 失败（2 条） |
| 删掉的标签不退出筛选 | `testDeletingASelectedTagDropsItFromTheFilter` 失败（2 条） |
| `query(.items)` 不走列表页 | `testTheStoreQueriesTheSpecialListLikeAnyOtherPage` 失败（unknown view） |
| `createTarget` 不挡特殊列表 | `testCreatingInTheSpecialListIsRefused` 失败（错误文案不对） |

有两条**改坏了还是过**，都改强了再跑：
「特殊列表不随提交重查」——成员固定，任何成员的改动都会带上它的 ID，本来就会刷新，那条 `filtered` 分支是多余的，
**删掉了**；「不能新建」原来只断言抛错，核心本来也会拒绝未知目标，改成断言错误文案是 `cannot create in`。

## 跑了什么

| 命令 | 结果 |
|---|---|
合并 main 之后重跑的一轮（数字是合并后的，括号里是合并前 N44 自己那一轮）：

| 命令 | 结果 |
|---|---|
| `cd core && cargo test --no-fail-fast` | 全绿，**735** 个测试 ok（711）——含 `multi_tag.json`、`special_list.json`、N43 的 `shortcuts_gaps.json` |
| `cargo clippy --all-targets -- -D warnings` | 干净 |
| `cargo fmt --all -- --check` | 干净 |
| `scripts/swift-test.sh`（跑了**两遍**） | 两遍都 **1496 通过 / 0 失败 / 63 跳过**（1481 / 0 / 62） |
| `scripts/csharp-binding-smoke.sh` | 全绿，**58** 个测试（57），三个样例都重放通过 |
| `scripts/app-smoke.sh` | ok（写入 / 重开 / 快照恢复 / 后台启动 / 第二个实例交接 / 两个库并行 / 窗口恢复）；打包时 AppIntents 元数据 **13 个动作、2 个实体、6 个快捷指令**，中英文各 128 条 |
| `python3 scripts/unused-l10n-keys.py --check` | 干净 |

跳过的 63 个**全是截图探针**（62 个 `probe only: set ERRAND_*_SHOTS=<dir>`，1 个 `JumpStartScreenshot`
要 `ERRAND_SCREENSHOT_DIR`）。**屏幕是解锁的，显示测试真的跑了**：`AppLookTests` 七个用例两遍都通过，
每个都在 AppLookHost 里真跑（`testTheMainWindow` 23.7 s、`testCardsAndPopovers` 21.8 s…），没有跳过。

### 碰到一次显示测试的偶发失败（不是这次改出来的）

合并后第一次跑完整套件时，`AppLookTests/testCardsAndPopovers` 失败一次：里面的
`CardLayoutTests.testExpandCollapseAndExpandAgainKeepCellsTheSizeOfTheirRows` 报
「after collapsing: row 1」单元格还是 315pt，行已经收回 28pt。

- **不是 N44 / N43 改的**：`CardLayoutTests.swift` 和 `RunLoopWait.swift` 从改名那次提交（`c6f5ce3`）起一个字没动。
- **原因在测试的等待逻辑**：`RunLoopWait.rowsSettled` 只等**行视图**的高度追上 `rect(ofRow:)` 并稳定两轮，
  没有等**单元格**；而且 `until(timeout: 2)` 超时后是直接返回、不报错。整套跑的时候机器忙，
  2 秒里行先稳定、单元格还没改完，断言就看到了旧高度。
- **复现情况**：单独跑 `AppLookTests/testCardsAndPopovers` 四次全过；随后两次完整套件也全过
  （1496 / 0 / 63，`AppLookTests` 七个都真跑）。所以是负载下的偶发。
- **没有改它**：这是别的任务留下的测试基础设施，改它超出 N44b 的范围。要根治的话，
  让 `rowsSettled` 连单元格一起等（或者超时就算失败）就够了。

## 截图

`ERRAND_N44_SHOTS=<目录> scripts/swift-test.sh --filter SpecialListShotProbe`，
在 **AppLookHost**（和 Errand.app 一样的 SDK 标记）里拍，窗口 `orderBack`，不抢前台。浅色深色各 7 张，共 14 张：

| 文件 | 内容 |
|---|---|
| `errand-speciallist-1-mixed-{light,dark}.png` | 特殊列表：项目 + 两个任务 + 一张笔记，按传入顺序；标题「显示的项」+ ···，筛选条，所属副标题 |
| `errand-speciallist-2-filtered-{light,dark}.png` | 同一页按「工作 + 紧急」交集筛选，只剩一项 |
| `errand-speciallist-3-empty-{light,dark}.png` | 成员都不在了：空页，标题和 ··· 还在 |
| `errand-multitag-1-one-{light,dark}.png` | 筛选条选中一个（和以前一样） |
| `errand-multitag-2-two-{light,dark}.png` | ⌘-点按加选第二个：两个实心胶囊，「全部」变普通，列表只剩交集 |
| `errand-multitag-3-overflow-{light,dark}.png` | 窄窗口：选中的两个都留在条上，其余收进 ··· |
| `errand-multitag-4-menu-{light,dark}.png` | ··· 菜单弹开的样子（真的 `NSMenu`，不是画上去的） |

试用没有碰 `~/Applications/Errand.app`、`~/Library/Application Support/Errand` 或 `app.errand.dev` 的偏好；
`app-smoke.sh` 用的是临时目录里的副本和 `ERRAND_DATA_DIR`，没有把窗口拉到前台，没有开系统设置，
试用库里一个提醒都没建（不占那 100 个待通知名额）。

## 还差什么

- **分组标题和领域进不了特殊列表**（上面说了原因）。要做需要给列表加两种新行种类。
- **`errand://show` 没有 `filter=` 参数**。Things 的 URL scheme 有（逗号分隔的标签名），Errand 的 `show` 只认
  `id` / `view` / `ids`。这次没加：任务只要求「动作把标签都带上」，加 `filter` 要改 `UrlOutcome`、FFI、CLI 三处，
  不在这次范围里。多标签筛选目前从筛选条和 Open List 动作进得去。
- **⌘-点按之外没有别的加选方式**：^⌥+标签快捷键仍是单选（照 Things 的写法），
  条上没有「按住 ⌘ 拖一片」之类的操作，Things 也没有。
- 特殊列表**没有侧边栏入口、没有 Quick Find 名字**，所以关掉以后只能再跑一次动作或链接回到同一组。
  Things 是不是也这样，没有资料。

## N44b：合并 main（N43）

main 到了 `f3b1930`（N43：`todo.delete_forever` / `set_completion_date` / `set_creation_date`、
只读 `find_items` 的八种排序和日期区间、`Duplicate` 认分组标题、契约样例 `shortcuts_gaps.json`、
`ErrandIntents` 接线、Localization 新键）。合并提交 `f05c5b9`。

19 个文件两边都改过，**只有一处真冲突**，另有一处自动合并后编译不过：

| 文件 | 怎么处理 |
|---|---|
| `docs/things-reference/README.md` | 唯一的文本冲突：N41 的「Errand's own / different」那一条。取 N43 那一份（它把 Delete Immediately、Duplicate 分组标题、Find 的排序和区间都做了，相应的「做不了」半句已经删掉，还加了「Start Date and Deadline match a single day, not a range」），只把其中 Show Items 那半句换成 N44 的「opens the special list (N44, below)」。N43 新增的 N43 条目和截图说明整段保留。 |
| `core/errand-core/tests/areas_projects.rs` | 自动合并成功但编译不过：N43 新写的分组标题复制测试里用了 `ListQuery { tag: None }`，而 N44 把这个字段改成了 `tags: Vec<String>`。改成 `tags: Vec::new()`，语义完全一样（不筛选）。 |

其余 17 个文件 git 自动合并的结果就是对的，逐处核对过：

- **核心**：`PageKey::Items`（`organize.rs` 的成员集合分支、`lib.rs` 的 `items:` 解析）和 N43 的
  `find_items` / `FindQuery` 各在各的地方，互不调用；`ListQuery.tags` 的交集筛选和 N43 的排序 / 区间筛选是两条独立的路。
- **契约样例**：三个文件都在（`multi_tag.json`、`special_list.json`、`shortcuts_gaps.json`）。
  三端重放里 `list_page` 步骤同时认 `key` / `ids`（N44）和 `tag` / `tags`，N43 的 `find` 步骤原样保留，
  Rust / Swift / C# 三份重放都跑过这三个样例。
- **文案**：`Localization/{en,zh-Hans}.json` 各 **851** 个键（基线 828 + N43 的 22 + N44 的 `view.items`），
  没有重复键，`unused-l10n-keys --check` 干净。
- **`ErrandIntents`**：N43 接的 Delete Immediately（真的 `deleteForever`）、Duplicate 分组标题、
  Find 的排序 / 区间 / All Matching Tags、Edit 的两个日期，和 N44 接的 Show Items 多项 / Open List 多标签**并存**。
  `IntentPresenting` 是 `presentList(_:tags:)` + `presentItem` + `presentItems`；
  `RecordingPresenter` 同时记 `lists`（带标签数组）、`revealed`、`specialLists`。
- **`ErrandStore/Model.swift`、`CoreTaskStore.swift`、`AppCommandHandler.swift`**：N43 的新命令和
  N44 的 `ViewID.items` / `ListFilter.tags` / 只读判断都在，穷尽 switch 都补了 `.items`。

**新增一个交叉测试**（合并才做得了的）：`testFindItemsSortedThenShowItemsKeepsThatOrder` ——
N43 的 Find Items 按标题排序，结果交给 N44 的 Show Items，特殊列表照 Find 给的顺序列，不按库里的顺序重排。
回改检验：把成员页改成用 `load_ids` 的返回顺序，这条测试失败（回到「买牛奶 / 订机票 / 回邮件」）。

**截图**：合并后重拍了一遍 14 张，12 张和合并前**逐字节相同**；只有 ··· 菜单那两张的像素不同
（菜单项的高亮跟着指针位置变），内容一致，用新的那两张替换了。N43 的 `errand-shortcut-help-*` 四张随合并进来，没动。
