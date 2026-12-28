# N43 报告：快捷指令四个缺口背后的核心命令与查询（N41 的遗留）

分支 `w-n43`，从 main `7bf0a4e` 开出。提交范围 `7bf0a4e..HEAD`（下面那张表），没有推送，也没有合进 main。
和 N44（Show Items 多项特殊列表 + Open List 多标签筛选）并行，共用的热点只做了小而局部的改动：
核心 `commands.rs` 加三行、`ops.rs` 加三个分支、FFI `lib.rs` 追加导出、契约样例是**新文件**、
本地化表在末尾追加新键（原有的行一行没动）、帮助面板一行没改（新命令自动进目录）。
**列表筛选条和特殊列表页是 N44 的，这里一个字没碰**；界面上的搜索（`search.rs`、快速查找、继续搜索）也一行没改。

N41 报告里那张「做不了的」表**没有改**（那是 N41 当时的记录）。现在哪些补上了，看这份报告和 `docs/things-reference/README.md`。

## Things 怎么做（2026-12-28 用 curl 取）

读的页：支持文章 **9596775「Things Shortcuts Actions」**（动作与参数全表，这次的唯一权威来源）、
**2803573**（URL scheme）、**2785159**（Mac 键盘快捷键）、**3289315**、**4001304**、**2803579**、**2803584**、
**6378414**、**2237050**、支持索引、Mac 发布说明（`culturedcode.com/things/releasenotes/`）、
博客（含新发的「Hi There MCP」和 `/things/help/mcp/`）、features / guide 页。
还下了 `things.mcpb` 放在 `/tmp/n43-mcpb`（只有图标、manifest 和启动器，没有可用的动作定义，**没有执行**）。
搜索引擎在这台机器上取不到（DuckDuckGo / Brave / Startpage / Yahoo / searx 连不上，Mojeek 403，Bing 只回泛化缓存），
所以「别人截图里怎么写的」这条路走不通，只能用官网。

### 四个缺口，文章原文说了什么

| 缺口 | 9596775 的原话 | 有没有更细的说明 |
|---|---|---|
| Delete Items 的 **Delete Immediately** | Items（「Areas are ignored」）、Delete Immediately（关＝进垃圾箱）；整个动作「cannot be undone」，超过 99 项会警告 | **没有**。没说永久删除能不能撤销、删项目要不要连子项、删分组标题要不要连它下面的项 |
| Duplicate Items 传**分组标题** | Items 接「to-dos, headings, projects」，「Duplicating areas is not supported」 | **没有**。没说副本放哪、下面的项跟着复制不复制、已完成的项复制不复制 |
| Find Items 的 **Sort by / 日期区间 / All Matching Tags / Evening / ID** | Sort by 八种（Title、Start、Reminder、Deadline、Completion、Creation、Modification、Random）；筛选里有 Completion Date、Creation Date、Modification Date、Reminder Date、All Matching Tags、Evening、ID；「Results are limited to a maximum of 500 items」 | **没有**。没写升降序、没写空值排哪、没写日期区间怎么给（Shortcuts 的日期筛选控件本身带「在…之后 / 之前 / 之间」）、没写 Random 是否可复现 |
| Edit Items 的 **Completion Date / Creation Date** | Detail 列表里有这两项；Edit 有 Set / Append / Prepend / Add / Remove / Remove All；整个动作「changes… cannot be undone」 | **没有**。没说改完成时间会不会把项挪到另一天的日志分组，也没说未完成的项能不能设完成时间 |

结论：**四件事的「大方向」文章都写了，细节一件都没写**。下面每一条凡是我定的，都标出来。

### Create To-Do 标题全空，Things 到底建出什么：查不到

9596775 对 Create To-Do 只说「All parameters are optional」，没有一句讲空标题的结果；
其余文章、发布说明、博客、URL scheme 页也都没有。这台机器上没装 Things 3（`/Applications`、`~/Applications` 都没有），
所以没法实测。**决定见下面第 ⑤ 条**。

### Deadlines 里过期那一组，Things 叫什么：查不到

Errand 现在叫「已过期」/「Overdue」，是 N17 自己定的。这次把 Mac 发布说明整页、支持索引和相关文章
（含 Deadlines / Quick Find 相关的 3289315、4001304、2803579、2803584）、features / guide、博客都翻了：
**没有任何一页写出这一组的标题**，也没有这一组的官方截图；搜索引擎取不到，用户截图这条路也断了。
N17 当时就记过「截图里没有已过期项，文章也没写」；这次把范围扩大到发布说明整页、博客和支持索引，结论一样。
**结论：没有来源指名，就保持「已过期」/「Overdue」不动**（N17 的选择），这里如实记一笔。

## 做了什么

### ① `DeleteForever { ids }`：永久删除这几项

- 核心 `Command::DeleteForever { ids }`，稳定 ID **`todo.delete_forever`**；目录里在 `todo.delete` 后面一行，
  Edit 组、List 作用域、批量、需要选中、需求 T21、M2。FFI、三端契约样例都补齐。
- 语义：给这些行打墓碑（`deleted_at`），和 `trash.empty` 用的是同一条路（`organize::apply`），只是范围从「整个垃圾箱」缩到「这几项」。
- **范围是我定的**（文章没写）：项目连它的分组标题和所有子项一起删；分组标题连它下面的项一起删；
  **领域直接忽略**（这一条文章写了：「Areas are ignored」）。已经在垃圾箱里的项也能删（这正是「立即删除」的用处）。
  不认识的 ID 报 `not_found`。
- **撤销：一步，和 `trash.empty` 一样**。这是实测的：`trash.empty` 走 `ctx.set` → `group.touch` → `record`，
  撤销栈里就是**一条**（`can_undo()` 为真，`undo_label()` 是清空垃圾箱）。
  `DeleteForever` 完全对齐，测试 `deleting_forever_is_one_undo_step_like_emptying_the_trash` 把两者一起断言。
  **注意 Things 的文案和 Errand 的界面文案都说「不能撤销」**——那是给用户的安全提示（永久删除不进垃圾箱，找不回来），
  但底层的撤销栈确实有一步。这里选择**跟着 `trash.empty` 的既有行为**，不为了新命令另立一套。
- 接线：Delete Items 的 **Delete Immediately** 打开时走它（先把领域滤掉），关着时照旧 `todo.delete`。
  原来的 `intent.error.no_permanent_delete` 文案**删掉了**（没人再读）。

### ② 复制分组标题

- **没有加新命令**：`Command::Duplicate`（`todo.duplicate` / `project.duplicate` 那一条）现在认分组标题的 ID。
  这样一批混合项（任务 + 标题 + 项目）还是**一条命令、一步撤销**，菜单和快捷键也不用多一项。
- 语义（我定的）：副本插在**原标题正下方**（先插到末尾，再用 `ReorderHeading` 挪到原处之后）；
  跟着复制它下面**未关闭、非重复模板、没进垃圾箱**的项；已归档的标题本身可以复制。领域仍然不支持。
- 接线：Duplicate Items 现在一次 `store.duplicate(ids)`，返回值只取**顶层副本**
  （父项或所属标题也在这批新 ID 里的，是跟着复制出来的子项，不算动作的返回值）。
  原来的 `intent.error.cannot_duplicate_heading` 文案**删掉了**。

### ③ Find Items：排序、日期区间、All Matching Tags、Evening、ID

新文件 `core/errand-core/src/find.rs`（只读查询，`Core::find_items(&FindQuery) -> Vec<String>`），
**和界面搜索完全分开**——`search.rs`、快速查找、继续搜索一行没改，规范化仍复用 `normalize_for_search`
（NFKC → 全量 case fold → NFC，大小写 / 全角 / 重音不论）。

- **范围**：库里所有没打墓碑的行——任务、笔记、项目（含垃圾箱里的、已入日志的、重复模板）、分组标题（含已归档）、领域。
  和 N41「各列表取并集」的范围一致。
- **八种排序**都做了，都是**升序**，**没有值的排最后**（文章没写升降序和空值位置，这是我定的）。
  标题按规范化后的字符串比（大小写、全角不论）；提醒按本地墙上时间字符串比；
  Random 用 `now_ms()` 做种子的 xorshift64* + Fisher–Yates，**每次调用都不同**（不可复现，文章没要求可复现）。
- **日期区间**：创建 / 修改 / 完成在库里是绝对毫秒时间戳，区间也按毫秒给，**比较与时区无关**，两端都含。
  **提醒不一样**：库里存的是「开始日 + 本地时刻」，没有绝对时间戳，所以它的区间按**本地墙上时间**
  `YYYY-MM-DDTHH:MM` 给（定长，可直接比字符串），由平台层（`CoreTaskStore+Find.swift` 的 `localStamp`）把用户给的 `Date`
  按**当前时区**换算。回改检验证明这一步真的有用：换成 UTC 就有测试失败。
- **All Matching Tags**＝直接打上的 **+ 从项目 / 领域继承的**；`Tag` 仍然只看直接打上的。
  为此 `TaskRow` 加了 `inheritedTagIDs`（核心本来就算得出，只是没往上传）。
  **分组标题没有标签**（Things 的标签只给任务、项目、领域），所以它不会被标签筛选命中。
- **Evening**＝开始日是**今天**且标了今晚，不是「只要标了今晚就算」（和今天列表的今晚分组一致）。
- **ID**＝精确取一项。**Limit** 上限仍是 **500**（文章原话），给 0 返回空。
- **没有 Sort by 时的顺序是我定的，而且和 N41 不一样**：N41 是「各应用列表取并集」的顺序，
  现在是**库里的手动排序值**（`sort_order`）——分组标题跟在它所属项目的位置后面，领域排在最后，同序按 ID 稳定。
  这样「不排序」就是「和资料库里的顺序一样」，比列表拼接的顺序讲得通。**这是一处行为变化，README 里也写了。**
- 参数形态**我定的**：Shortcuts 的日期筛选控件带「在…之后 / 之前 / 之间」这类算子，Errand 用**成对的「起 / 止」两个日期参数**
  （`创建时间（起）`/`（止）`…），任一端可留空。八种排序做成 `ErrandFindSort` 这个 `AppEnum`。
  `FindItemsIntent` 现在 **24 个参数**。

### ④ Edit Items：Completion Date / Creation Date

两条新命令：

| 命令 ID | 参数 | 写什么 |
|---|---|---|
| `todo.set_completion_date` | `ids`、`at: i64`（毫秒）、`day: String`（本地日） | `closed_at` **和** `closed_day` |
| `todo.set_creation_date` | `ids`、`at: i64` | 只写 `created_at` |

- **为什么 completion 要多带一个 `day`**：日志按 **`closed_day`** 分组（不是 `logged_at`，也不是 `closed_at`），
  而**核心不做时区换算**（`Clock` 只给 `today` / `now`）。把绝对时刻换成「本地哪一天」只有平台层知道，
  所以命令同时收毫秒和本地日，平台层（`localDay(of:)`）负责算。
- **日志分组的决定（题目要求说清楚）**：设完成时间**会把这一项挪到那一天的日志分组**。
  理由是日志分组的唯一依据就是 `closed_day`，只改 `closed_at` 会让卡片上的时间和它所在的分组对不上。
  `logged_at` **不动**（那是「什么时候入的日志」，不是「什么时候做完的」）。
- **只接已关闭的项**：未完成的项报 `invalid_argument`（「先完成它，再设完成时间」），数据一点不动。
  已取消的项可以设（它也是关闭状态）。**只接任务 / 笔记 / 项目，领域和分组标题拒绝**——
  Things 的 Item 类型包含分组标题和领域，但 Errand 的这两样没有 `closed_at` / `created_at` 这套字段，
  这是**一处仍然存在的差距**，如实记下。
- 这两个 Detail 只接 **Set**：日期没有追加 / 前插的说法，其它算子报新的 `intent.error.cannot_append_date`。
- 撤销：两条都是普通命令，各一步。Things 说 Edit Items「不能撤销」，Errand 的其它 Edit 分支本来就能撤销，这里保持一致。

### ⑤ Create To-Do 空标题：**保持报错**

资料查不到 Things 的实际结果（见上），这台机器也没装 Things 3 实测不了。
**决定：Errand 继续报 `needs_title`**，不建空标题的任务。理由：核心的 UX01 就是「不存空白任务」，
界面里空白的新任务草稿也是直接丢掉的；为了一个查不到出处的行为在快捷指令里开一条后门，会让「库里不会有空标题」这条不变式破掉。
测试 `testCreateToDoRejectsAnEmptyTitle` 这次**加强**了：`"   "` 和 `nil` 两种都试，都断言**库里没多出东西、撤销栈也没动**。
**这是 Errand 自己的选择，不是照抄 Things。**

### ⑥ 「已过期」/ Overdue：**不动**

见上面的调研结论：没有来源指名这一组的标题，保持 N17 的「已过期」/「Overdue」。

## 帮助面板与菜单：三个新命令只从快捷指令进

题目要求「它会出现在快捷键帮助面板里——看看在那里读起来怎么样」。做法和实测：

- 三个命令**进了目录**，所以**帮助面板里会自动出现**（面板由目录驱动）。位置：
  「彻底删除 / Delete Immediately」紧跟在「删除 / Delete」后面；
  「设置完成时间 / Set Completion Date」「设置创建时间 / Set Creation Date」在「清空垃圾箱… / Empty Trash…」后面。
  **都没有键位**，读起来就是「有这件事、但没绑键」。
- **菜单里不放、也不绑键**：Things 的 Mac 快捷键全表（2785159）里没有这三件事的菜单项或快捷键
  （永久删除只在垃圾箱的右键菜单里，改两个时间戳根本没有界面入口）。所以：
  - `CommandMenu.notInMenu` 加这三个（附中文注释说明出处）；
  - `MacKeymap.unboundByDesign` 加这三个（附英文理由）；
  - `AppCommandHandler.indirect` 加这三个（既有的「没有键、从别的入口触发」那一类，入口就是快捷指令）。
- 截图见下，中英文浅色深色四张都拍了，**面板里确实读得通**。

## 和 Things 不一样 / Errand 自己的做法（都标出来）

| 事情 | 我的选择 | 为什么 |
|---|---|---|
| 永久删除的**范围** | 项目连标题和子项、标题连它下面的项一起删；领域忽略 | 文章只写了「领域忽略」，其余我定；不连子项会留下孤儿行 |
| 永久删除的**撤销** | 一步，跟 `trash.empty` 一致 | 实测 `trash.empty` 就是一步；文案说「不能撤销」是安全提示，不是栈的实况 |
| 复制标题的**位置和内容** | 正下方；只复制未关闭、非模板、没进垃圾箱的项 | 文章没写 |
| Find 的**排序方向 / 空值位置** | 一律升序，空值最后 | 文章没写 |
| Find **不排序时的顺序** | 库里的手动排序值（**和 N41 的列表并集顺序不同**） | 「和资料库里一样」比列表拼接讲得通 |
| Find 的 **Random** | 每次都不同（时间做种子） | 文章没要求可复现 |
| 日期区间的**参数形态** | 成对的「起 / 止」，不是 Shortcuts 的算子式控件 | AppIntents 里做成两个可选日期最直白，也够用 |
| **Start Date / Deadline** | 仍是「等于某一天」，没做成区间 | 文章的筛选表里这两项是日期，不是区间；这次不扩大 |
| **提醒区间**用本地墙上时间 | 平台层按当前时区换算 | 库里提醒就是「开始日 + 本地时刻」，没有绝对时间戳 |
| 两个时间戳**只接任务 / 笔记 / 项目** | 领域、分组标题拒绝 | Errand 的这两样没有这套字段；**仍是差距** |
| 设完成时间**只接已关闭的项** | 未完成的报 `invalid_argument` | 未完成的项没有完成时间可言；先完成再改，语义干净 |
| 设完成时间**会换日志分组** | 同时写 `closed_day` | 日志分组的唯一依据就是它 |
| **空标题** | 仍报 `needs_title` | 见第 ⑤ 条 |
| **「已过期」** | 不动 | 见第 ⑥ 条 |
| 三个新命令**没有菜单项和键位** | 只从快捷指令进 | Things 的快捷键全表里没有它们 |

## 测试

先写测试、看它失败，再实现。两轮真红过：

- **核心（提交 `c288c46`）**：23 个新测试 + 目录样例，命令全部只有壳。跑下来 **20 个失败** + 目录样例对不上。
  实现后（`caa79ad`）转绿。
- **动作层（提交 `ea528a3`）**：11 个新 / 改强的动作测试，接线全是旧的报错分支。跑下来 **9 个失败**。
  接线后（`17436dc`）转绿。

| 测试文件 | 新增 | 管什么 |
|---|---|---|
| `core/tests/find.rs`（新） | 10 | 类型 / 标题 / 备注 / 所属 / ID；Start、Start Date、Deadline、Status；今晚＝今天晚上；Tag 与 All Matching Tags 在继承上的差别；创建 / 修改 / 完成区间两端都含；提醒区间比本地墙上时间；八种排序各一遍；标题排序不论大小写和全角；上限 500、给 0 返回空；范围覆盖垃圾箱 / 日志 / 重复模板，且跟着移动 |
| `core/tests/timestamps.rs`（新） | 5 | 设完成时间会换到那天的日志分组；不改状态、已取消的也能设；未完成的项和领域被拒；设创建时间只动那一个时间戳；领域和不认识的 ID 被拒 |
| `core/tests/organize.rs` | 5 | 只删指定项和它的子树；删标题带走它下面的项；忽略领域；**一步撤销，和清空垃圾箱一样**；垃圾箱里的也能删、不认识的 ID 报错 |
| `core/tests/areas_projects.rs` | 2 | 复制标题带走未关闭的项、副本在正下方；项目和标题一起复制是一步撤销 |
| `core/tests/commands.rs` | 1（+3 处穷举） | 三个命令登记了、当期启用；穷举匹配 / 列表 / 批量表都补了新分支 |
| `errand-ffi/tests/ffi_organize.rs` | 1 | 三个命令和 `find_items` 过一遍绑定 |
| `Tests/ErrandCoreStoreTests/FindStoreTests`（新） | 4 | 标题排序 + 上限截断；创建 / 完成区间按毫秒过绑定；提醒区间用本地墙上时间；永久删除一步撤销、复制认标题 |
| `Tests/ErrandIntentsTests/ItemIntentTests` | 10 | 八种排序；创建 / 修改 / 完成区间；提醒区间；All Matching Tags 含继承；今晚 + ID；改两个时间；未完成的项改完成时间失败且数据不动；立即删除真删且一步撤销；立即删除忽略领域、带走标题下的项；复制标题和项目一步撤销 |
| `Tests/ErrandIntentsTests/CreateIntentTests` | 改强 1 | 空标题：`"   "` 和 `nil` 都不写库、不留撤销 |
| `Tests/ErrandCommandsTests/CatalogConsistencyTests` | 1 | 三个只从快捷指令进的命令在帮助面板里读得出来、且没有键位 |
| 三端契约 `core/fixtures/contract/shortcuts_gaps.json`（新） | — | 四个缺口 + find 步骤，Rust / Swift / C# 三个重放器都读它 |

### 回改检验（改坏 → 对应测试失败 → 改回）

每一条都真的跑过、真的红了，再用 `git checkout -- <文件>` 改回。

| # | 改坏什么 | 结果 |
|---|---|---|
| 1 | 永久删除不删子树 | `deleting_forever_tombstones_only_the_named_items_and_their_subtrees` 失败 |
| 2 | 永久删除不忽略领域 | `deleting_forever_ignores_areas_and_needs_no_confirmation_of_its_own` 失败 |
| 3 | 设完成时间不写 `closed_day` | `timestamps.rs` 2 个失败 |
| 4 | find 忽略 sort | `find.rs` 2 个失败 |
| 5 | All Matching Tags 只看直接标签 | 继承那条失败 |
| 6 | 今晚只看原始标志位 | `evening_means_this_evening_not_just_the_flag` 失败 |
| 7 | 不截断到上限 | `limit_is_capped_at_five_hundred_and_zero_returns_nothing` 失败 |
| 8 | 复制拒绝分组标题 | `areas_projects.rs` 2 个失败 |
| 9 | 忽略提醒区间 | `reminder_range_compares_local_wall_clock` 失败 |
| 10 | 动作层忽略 Delete Immediately | 2 个立即删除测试失败 |
| 11 | 去掉「只取顶层副本」的过滤 | 复制那条失败（返回 7 个而不是 2 个） |
| 12 | `localStamp` 改用 UTC | `FindStoreTests` + 动作层提醒区间那条失败 |
| 13 | `allMatchingTags` 不含继承 | 动作层继承那条失败 |
| 14 | 从 `notInMenu` 里去掉新命令 | 新加的帮助面板那条失败 |

## 截图

界面只有帮助面板一处变化（多了三行）。`swift test` 的外观和 Errand.app 不一样（SDK tag 不同，N24），
所以探针走 **AppLookHost**（把 `xctest` 重打成和应用一样的 SDK / minos），在和 Errand.app 一样的外观里拍：

```
ERRAND_SHORTCUTHELP_SHOTS=<目录> swift test --filter ShortcutHelpShotProbe
```

- `docs/things-reference/errand-shortcut-help-zh-light.png` / `-zh-dark.png`
- `docs/things-reference/errand-shortcut-help-en-light.png` / `-en-dark.png`

四张都滚到「编辑」组，肉眼核过：「彻底删除」在「删除」下面，「设置完成时间」「设置创建时间」在「清空垃圾箱…」下面，
三行都没有键位。探针 `apps/macos/Tests/ErrandAppTests/ShortcutHelpShotProbe.swift`，不设环境变量就跳过。

## 检查

| 检查 | 结果 |
|---|---|
| `cd core && cargo test --no-fail-fast` | **716 通过，0 失败，4 忽略** |
| `cargo clippy --all-targets -- -D warnings` | 干净 |
| `cargo fmt --check` | 干净 |
| `scripts/swift-test.sh` 第一轮 | **1521 个，1460 通过，61 跳过，0 失败** |
| `scripts/swift-test.sh` 第二轮 | **1522 个，1460 通过，62 跳过，0 失败** |
| `scripts/csharp-binding-smoke.sh` | **56 通过**（含新的 `shortcuts_gaps.json`） |
| `scripts/app-smoke.sh` | **ok**：临时库、`open -n -g`，签名验过，小组件副本照旧发布，重启后 `restored 1 window(s)` |
| `scripts/build-errand-app.sh` 的元数据 | **13 个动作、2 个实体、2 个查询、6 个枚举、6 个快捷指令**；`en.lproj` / `zh-Hans.lproj` 各 **128 个键**；核过 Find Items 24 个参数、`ErrandFindSort` 8 个取值、`ErrandEditDetail` 11 个取值（含两个新的） |
| `scripts/unused-l10n-keys.py --check` | 干净（中英文键一致；删掉了两个没人再读的错误文案） |

各目标（第二轮）：ErrandAppTests 662（62 跳过）、ErrandListTests 425、ErrandPlatformTests 124、
ErrandCoreStoreTests 86、ErrandSidebarTests 65、ErrandIntentsTests 50、ErrandCommandsTests 46、
ErrandQuickFindTests 21、ErrandWidgetsTests 5、ErrandCoreTests 38。
第一轮是 1521 个 / 61 跳过：帮助面板探针是在第一轮跑起来之后才加的，第二轮多了它这一个（跳过态）。

**跳过的 62 个全是截图探针**（要设环境变量才跑，含这次新加的 `ShortcutHelpShotProbe`）。
**这次一个显示相关的测试都没跳过**——屏幕是醒着的，N41 那 12 个要亮屏的测试这次都跑了。

试用全程只用临时库（`ERRAND_DATA_DIR`），`open -n -g` 不抢前台，没碰 `~/Applications` 里的应用、
没碰用户的 `Application Support/Errand` 和 `app.errand.dev` 偏好；临时库里没建提醒，100 个待触发通知槽一个没占（N25）。

## 留给以后

- **分组标题和领域的两个时间戳**：Things 的 Item 类型包含它们，Errand 这两样没有 `closed_at` / `created_at`，
  要补得先决定这两样在库里怎么记时间。
- **Start Date / Deadline 的区间筛选**：现在还是「等于某一天」。文章把它们列成日期而不是区间，先不扩大。
- **Shortcuts 的算子式日期控件**（在…之后 / 之前 / 之间）：现在用成对的起 / 止代替，够用但形态不同。
- **永久删除的确认**：动作层没有自己的确认（和 Things 一样，参数就是决定）；界面上如果以后要加永久删除入口，
  确认对话框要另做。
- **「已过期」的官方叫法**：还是没有来源。以后能查到官方截图或用户截图再对齐。

## 提交

| 提交 | 内容 |
|---|---|
| `c288c46` | N43a：核心 23 个测试，命令只有壳（红：20 个失败 + 目录样例对不上） |
| `caa79ad` | N43b：核心实现四个缺口；新契约样例 `shortcuts_gaps.json` |
| `d5ce746` | N43c：FFI 导出 `DeleteForever`、两个时间戳命令和 `find_items` |
| `d477bda` | N43d：Swift / C# 重放器读新样例；`CoreTaskStore` 的四缺口 API |
| `ea528a3` | N43e：动作层测试，接线还是旧的报错分支（红：9 个失败） |
| `17436dc` | N43f：动作接到新核心；中英文文案、帮助面板；菜单不动 |
| 本报告 | `apps/macos/N43-REPORT.md`、两处 README、四张帮助面板截图和探针 |
