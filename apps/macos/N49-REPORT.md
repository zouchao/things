# N49：只读查询从写命令模块里分出来

分支 `w-n49`，基线 main `e822c34`。**产品代码只动 Rust 核心**：FFI 契约、Swift / C# 产品代码、
契约样例（`core/fixtures/`）零改动，命令行为一个字节都没变。这是一次纯搬迁：14 个函数整体挪进新模块
`core/errand-core/src/queries.rs`，函数体逐字节不变，`Core` 的门面方法签名不变、只做转发。

行数：`organize.rs` 1606 → 1237（+18/−387），`ops.rs` 1445 → 1398（+3/−50，其中 2 行是模块文档指路），
`lib.rs` +9/−8（八处转发 + 一行 `mod queries;`），`copy_as.rs` +5/−5（三处调用换模块），
`views/legacy.rs` +1/−1（一句注释里的模块名）；新增 `queries.rs` 458 行、`queries/tests.rs` 367 行。

## 先查 Things 怎么做的

N49 不改任何界面、不改任何字符串，所以没有新的 UI 设计要对照，也没有新的亮/暗截图要拍：
`docs/things-reference/README.md` 里的判据都是「界面长什么样、手势怎么响应」，而这次动的是
同一段 Rust 代码放在哪个文件里。搬完之后 `views::equivalence` 的差分等价测试、`tests/list_looks.rs`
等外观相关用例、C# 契约重放全部原样通过（下面「验证」），这才是这次该给的证据；
再拍一对和 N48 一模一样的截图并不能多证明什么。仓库里既有的亮/暗对照图不动。

## 搬了什么（from → to）

行号是基线 `e822c34` 上的实际位置（评审给的数字普遍比实际大约 35 行，按名字定位后重新数过）。

| # | 函数 | 从 | 到 | 是不是纯读 |
|---|---|---|---|---|
| 1 | `checklist` | `organize.rs:439–463` | `queries.rs:28` | 是（`SELECT EXISTS` + `SELECT`） |
| 2 | `tags` | `organize.rs:857–876` | `queries.rs:57` | 是（一条 `SELECT`） |
| 3 | `tag_states` | `organize.rs:878–907` | `queries.rs:78` | 是（`views::load_ids` + `views::sidebar_areas` + `tags`） |
| 4 | `headings` | `organize.rs:978–1003` | `queries.rs:140` | 是（`views::ensure_list_exists` + 一条 `SELECT`） |
| 5 | `trash_contents` | `organize.rs:1271–1280` | `queries.rs:169` | 是（一条 `SELECT`） |
| 6 | `empty_trash_preview` | `organize.rs:1377–1391` | `queries.rs:195` | 是（`trash_contents` + `children_of` + `COUNT(*)`） |
| 7 | `list_page` | `organize.rs:1405–1543` | `queries.rs:271` | 是（全部走 `views::*` 查询） |
| 8 | `search_page` | `organize.rs:1553–1598` | `queries.rs:415` | 是（`tags` + `views::load_ids`） |
| 9 | `delete_preview` | `ops.rs:1400–1445` | `queries.rs:213` | 是（`views::ensure_list_exists`、`containers::area_members`、`views::load_one`、`COUNT(*)`） |

九个都逐个读过确认没有写入、没有 `version` 加一、没有进撤销组，然后才搬。
`views::ensure_list_exists` 名字里有 ensure，实际只是 `SELECT EXISTS` 后返回 `not_found`，不建任何东西；
`containers::area_members` 也只有一条 `SELECT`。这两个都单独看过源码，不是靠名字猜的。

## 共用的读助手怎么放（规则 3）

有两个私有助手是**读命令和写命令都要用**的。没有复制第二份，而是跟着读一起搬进 `queries`，
可见度从 `fn` 提到 `pub(crate)`，写命令改成调 `queries::`：

| 助手 | 读这边谁用 | 写这边谁用 | 处理 |
|---|---|---|---|
| `live_tag` | `list_page`（标签页校验标签）、`search_page`（校验筛选标签） | `organize.rs` 的 `RenameTag`(:104)、`SetTagParent`(:114)、`SetTagShortcut`(:130)、`DeleteTag`(:156)、`ToggleTag`(:225)，以及 `check_parent`(:660)、`set_tags`(:753) —— 共 7 处 | 搬到 `queries.rs:111`，`pub(crate)`，补了文档注释说明它返回父标签 ID 且两边共用 |
| `children_of` | `empty_trash_preview`（确认框数量） | `Command::EmptyTrash` 的处理（`organize.rs:332`，算随之删除的子项） | 搬到 `queries.rs:181`，`pub(crate)`，文档注释里写明两边共用 |

这样依赖是**单向**的：`organize` → `queries` → `views`。反过来把助手留在 `organize` 让 `queries` 去调，
读模块就要反过来依赖写模块，成了环；搬到读这边、写命令来调，既只有一份，也不留环。

只被读用到的三个私有助手跟着搬，可见度不变（仍是模块私有）：

| 助手 | 原位置 | 新位置 | 谁用 |
|---|---|---|---|
| `is_later` | `organize.rs:1395–1403` | `queries.rs:262` | 只有 `list_page`（隐藏以后的项、`hidden_later` 计数） |
| `all_tags_of` | `organize.rs:1545–1551` | `queries.rs:130` | 只有 `list_page`、`search_page`（自己的 + 继承的标签） |
| `family` | `organize.rs:1600–1606` | `queries.rs:122` | 只有 `list_page`、`search_page`（标签展开成它和子标签） |

## 留在原处的，为什么

**写命令全部不动**：`organize::apply` 及其全部处理函数、`ops::run` / `ops::apply` / `ops::place` 等。

**只有写命令用得到的读助手留在 `organize` / `ops`**（它们不是读表面，是写事务内部的一步）：
`checklist_owner`、`checklist_order`、`in_template`、`tag_title`、`check_parent`、`taggable`、`has_tag`、
`tagged_items`、`live_heading`、`heading_order`、`open_in_heading`、`is_area`、`project_kind`、
`project_headings`、`heading_of_project`、`home_exists`、`order_column`、`without_notes`。

**读写共用的助手留在原处**（规则 3 的「留下并说明」）。和上面 `live_tag` / `children_of` 的区别在于：
那两个是**清单上要搬的读**自己要用的助手，不跟着搬就得复制一份或让读模块反向依赖写模块；
下面这些是**写命令**自己要用的助手，只是顺便也被某个门面方法读到，不在评审给的搬迁清单里：

| 函数 | 读这边 | 写这边 | 为什么留 |
|---|---|---|---|
| `organize::remaining_children` | `Core::open_children` | `Command::Close` 用它算要一起关闭的子项（`organize.rs:317`） | 不在评审给的清单里；它是关闭命令自己的一步，搬走要连带改 `Close` 的路径 |
| `organize::heading_notes` | 无门面方法 | `bump_heading_notes`、`ops.rs:227` 算受影响视图 | 同上 |
| `organize::heading_version` | 无门面方法 | `delete_forever_items`、`ops.rs:204` | 同上 |
| `organize::delete_forever_items` | 无门面方法 | `Command::DeleteForever`、`ops.rs:224` | 同上 |
| `organize::resolve_tags` | 无门面方法 | `quick_entry`（外部入口解析标签名） | 同上 |
| `ops::archivable` | 无门面方法 | `ops::archive_due`（真的写 `logged_at`）、`views.rs:1976` | 同上 |
| `ops::pending_log` | `ops::has_unlogged` | `Command::LogCompleted`（`ops.rs:222`、`ops.rs:494`） | 同上 |

**另外两个纯读没搬，因为不在清单里**（这里点出来，协调者可以决定是否另开一轮）：

- `Core::has_unlogged` → `ops::has_unlogged`（`ops.rs:120`）。它本身是纯读，但只是 `ops::pending_log`
  的一层包装，而 `pending_log` 是 `LogCompleted` 写命令要用的。单独搬 `has_unlogged` 会让 `queries`
  反过来依赖 `ops`；要搬得连 `pending_log` 一起搬，那就超出「只搬清单上的读」的范围了。
- `Core::open_children` → `organize::remaining_children`（见上表，读写共用）。

## 新的读表面（Windows 契约文档引用这一份）

`queries.rs` 里对外的读函数，以及 `Core` / FFI 上对应的方法。八个有门面方法，签名与基线完全一致；
`trash_contents` 没有门面方法，是命令内部算受影响视图用的。

| `queries` 函数 | `Core` 方法（`lib.rs`） | FFI（`errand-ffi/src/lib.rs`） | 返回 |
|---|---|---|---|
| `checklist(conn, item)` | `checklist(&self, item: &str)` :1334 | `checklist` :1431 | `Vec<ChecklistRow>` |
| `tags(conn)` | `tags(&self)` :1339 | `tags` :1437 | `Vec<TagRow>` |
| `tag_states(conn, ids, today)` | `tag_states(&self, ids: &[String])` :1344 | `tag_states` :1443 | `Vec<TagState>` |
| `headings(conn, project)` | `headings(&self, project: &str)` :1349 | `headings` :1455 | `Vec<HeadingRow>` |
| `empty_trash_preview(conn)` | `empty_trash_preview(&self)` :1360 | `empty_trash_preview` :1476 | `DeletePreview` |
| `delete_preview(conn, ids, today)` | `delete_preview(&self, ids: &[String])` :1152 | `delete_preview` :1387 | `DeletePreview` |
| `list_page(conn, query, today)` | `list_page(&self, query: &ListQuery)` :1371 | `list_page` :1489 | `ListPage` |
| `search_page(conn, hits, filter, today)` | `search_page(&self, query: &str, scope: SearchScope, tags: &[String])` :1398 | `search_page` :1408 | `SearchPage` |
| `trash_contents(conn)` | 无（`Command::EmptyTrash` 内部用：`ops.rs:223`、`organize.rs:330`） | 无 | `Vec<String>` |

`today` 由门面从时钟取（`self.today()?`），界面不传；`search_page` 的 `hits` 由门面先调
`store.search` 得到。两个共用助手 `live_tag`、`children_of` 是 `pub(crate)`，不属于对外契约。

**门面上其余的读方法仍在各自的模块**（这次没动，契约文档要一起列才完整）：
`view` / `item` / `item_info` / `sidebar` / `deadlines` / `all_projects` → `views`（`query` 是 `view` 的扁平包装）；
`find_items` → `find`；`search` → `store`；`log_mode` / `hide_later` / `group_today` /
`external_add_allowed` → `store`；`repeat_rule` / `repeat_copies` / `repeat_templates` /
`repeating_list` / `repeat_preview` / `occurrences_between` → `repeat`；
`reschedule_question` → `repeat::question`（借 `ops::Ctx` 只读）；`plan_reminders` → `reminder`；
`parse_date` / `parse_date_candidates` / `day_page` → `nlp_date`；`copy_as_json` / `copy_as_text` → `copy_as`；
`window_layout` → `window_state`；`history` / `snapshots` → `undo` / `backup`；
`has_unlogged` → `ops`、`open_children` → `organize`（上一节说明了原因）。

## 验证

| 检查 | 结果 |
|---|---|
| `cd core && cargo test --no-fail-fast` | **exit 0**，63 个测试目标，**753 passed / 0 failed / 4 ignored**。基线（改动前，同一台机）751 passed / 0 failed / 4 ignored，净 +2 就是新加的两条守护测试 |
| `cargo clippy --all-targets -- -D warnings` | 干净（workspace 全体：errand-core / errand-ffi / errand-cli） |
| `cargo fmt --check` | 干净 |
| `scripts/swift-test.sh` 第一遍 | **exit 0**，`Executed 721 tests, with 73 tests skipped and 0 failures (0 unexpected) in 243.449s` |
| `scripts/swift-test.sh` 第二遍 | **exit 0**，`Executed 721 tests, with 67 tests skipped and 0 failures (0 unexpected) in 213.012s` |
| `scripts/csharp-binding-smoke.sh` | **exit 0**，BindingSmoke 通过，`dotnet test` **58/58 passed**，其中 30 个契约样例重放（`ContractFixtureReplays`）全绿 |
| `scripts/app-smoke.sh` | **exit 0**，`app smoke: ok`：签名校验通过，23 条冒烟断言全过，两次启动 + 单实例交接 + 双库并行 + 重启后窗口按库里的布局回来 |

4 个 ignored 是既有的：两个 crash helper（由 `crash_mid_restore_returns_to_the_original_on_next_open`、
`crash_mid_transaction_keeps_committed_data` 驱动）和两个 `--release` 才跑的基准
（`baseline_10k_search`、`baseline_10k_views`），改动前后一样。

**契约样例一个字节都没改**：`git status` 里 `core/fixtures/` 无改动，30 个样例原样重放通过。
`views::equivalence` 的 11 条差分等价测试（含 `every_view_reads_the_same_as_the_load_all_path`
这条 proptest、`a_tag_page_reads_only_the_tagged_rows`、`the_tag_bar_lists_exactly_the_tags_of_active_items`、
`notes_everywhere_read_the_same_and_are_never_counted`）全部绿——`list_page` / `search_page` /
侧边栏 / 标签页换了模块之后，新旧两条读路径的结果仍然逐字段相同。

app 冒烟里直接压到这次搬走的读表面：`checklist shows 0/2`（`checklist`）、
`tag view lists the tagged to-do`（`list_page` 的标签页）、
`continue search finds the to-do by its tag`（`search_page`）、
`closing the project would leave 1 open to-do`（`open_children`，仍在 `organize`）。
真应用里这几条读路径的输出和改动前一致。

**没碰用户数据**：冒烟全程 `ERRAND_DATA_DIR` / `ERRAND_WIDGET_DIR` 指向 `mktemp -d` 的临时目录，
脚本退出时清掉；`~/Applications/Errand.app` 和 `~/Library/Application Support/Errand` 的 mtime
仍是本次开工前的 12:45，跑着的那个 Errand 进程（PID 90091）也是 12:45:14 起的用户自己的实例，
不是这次起的。没有遗留的试用副本，没有把窗口拉到前台，没有开系统设置。
提醒方面：冒烟只在临时库里设了一条 23:59 的提醒，而且 `SmokeRun.swift` 只调
`store.planReminders`（纯查询，算排期计划），全文没有 `UNUserNotificationCenter`，
不向系统注册任何通知；GUI 那次启动用的是另一个空的临时库。所以这次没有占用用户那
100 个待发通知槽（N25），临时库也随脚本一起删掉了。

### Swift 跳过的用例：两遍互补，显示相关的一个没漏

两遍都是 721 例 0 失败，但跳过的不是同一批——第一遍屏幕锁着，第二遍显示器唤醒且未锁屏：

| 类别 | 第一遍 | 第二遍 | 原因 |
|---|---|---|---|
| 截图探针 | 65 跳过 | 65 跳过 | `probe only: set ERRAND_*_SHOTS=<dir>`，要显式给环境变量才跑，平时不进 `Errand.app` |
| 亮/暗截图探针 | 1 跳过 | 1 跳过 | `JumpStartScreenshot.testCaptureLightAndDark`：`set ERRAND_SCREENSHOT_DIR` |
| 需要唤醒且未锁屏的显示器 | **7 跳过** | **0 跳过（7 个全跑并通过）** | `needs an awake, unlocked display: window animations do not run otherwise` |
| 反过来只在显示器不可用时才能查的 | 0 跳过（3 个全跑） | 1 跳过 | `DisplayGuardTests.testTheSkipCarriesTheReason`：`only checkable while the display is unavailable` |
| 合计 | **73** | **67** | |

第一遍跳过、第二遍实测通过的 7 个显示相关用例：

```
PopoverAnchorTests.testOnScreenTheDatePanelTouchesTheSelectedRow                   passed (0.777s)
PopoverAnchorTests.testReminderOnTheOpenCardEditsTheCardsDateField                 passed (0.287s)
PopoverAnchorTests.testTheCardDateIconsTurnIntoFieldsAndTheDropdownHangsBelowThem  passed (0.775s)
TagEditorTests.testApplyingATagInTheEditorShowsItInTheOpenCardRightAway            passed (0.349s)
ThingsLayoutTests.testTheOpenCard                                                  passed (0.884s)
ThingsLayoutTests.testTheOpenCardMakesRoomAroundIt                                 passed (0.682s)
ThingsLayoutTests.testTheChecklistInTheCard                                        passed (0.893s)
```

第二遍唯一多跳过的 `DisplayGuardTests.testTheSkipCarriesTheReason` 在第一遍跑过并通过
（`DisplayGuardTests` 三个用例第一遍全绿）。所以**两遍合起来，显示相关的用例一个都没漏**，
剩下没跑的只有要环境变量才开的截图探针。

跑测试期间每 10 秒 `caffeinate -u -t 1` 保持显示器唤醒（`caffeinate -d` 不管用）；第一遍起跑时
屏幕还锁着，那 7 个用例自己判定后跳过——是优雅跳过，不是假红。这次不改任何界面代码。

## revert-check：新测试有没有牙

新加的两条测试在 `core/errand-core/src/queries/tests.rs`（`#[cfg(test)]`，只在测试里编译）：

1. `every_query_leaves_the_library_untouched`：一个够杂的库（领域、项目、分组标题、清单、父子标签、
   继承标签、以后的项、已归档任务、注、垃圾箱里的项目和它随项目一起不可见的子项），把读表面每个函数
   都调一遍（`list_page` 跑 18 种 `PageKey` × `hide_later` 两态 × 三种标签筛选 = 108 次），
   前后对比**整库快照**：main 和 temp 里每张表的每一行逐列比对，含 FTS 影子表
   （`items_fts_data` 等，比读虚拟表更严）和 TEMP 里的 `undo_groups` / `undo_rows`，
   再单独比 `revision` 和 `Core::history()`。
2. `core_methods_are_thin_delegators`：每个门面方法和直接调本模块函数的结果逐字段相等
   （`ListPage` / `SearchPage` 等都实现了 `PartialEq`），`list_page` 同样 108 种组合。

**先写测试看它红**：先只建 `queries.rs`（空模块 + `mod tests;`）和测试文件，`cargo test` 报
`unresolved imports super::checklist, super::children_of, super::delete_preview, …` —— 读表面还不在
新模块里，11 个 import 全红。然后才搬函数，转绿。

三次 revert-check（每次都改一处、跑测试、`git checkout --` 还原）：

| # | 故意改坏什么 | 结果 |
|---|---|---|
| A | `queries::trash_contents` 开头插一句 `UPDATE items SET version = version + 1` | `every_query_leaves_the_library_untouched` **FAILED**：`a query wrote to main.items: row 0`，那一行的 `version` 从 `Integer(1)` 变成 `Integer(3)` |
| B | `Core::list_page` 不再忠实转发（克隆 query 后强制 `hide_later = false`） | `core_methods_are_thin_delegators` **FAILED**，指名 `ListQuery { key: View(List(Project(…))), tags: [], hide_later: true }` |
| C | `queries::is_later` 的 `date.as_str() > today` 改成 `>=`（一个字符） | lib 37 例**全绿**——差分等价 harness 没红；整套 `cargo test --no-fail-fast` 红了 2 例（704 passed / 2 failed）：`tests/organize.rs:1207 hide_later_items_in_projects_and_areas_with_a_count`、`tests/area_upcoming.rs:141 hiding_later_items_drops_the_upcoming_and_someday_groups` |

C 这一条是这次最值得记下的发现，和 N48f 同一个道理：**差分等价测试比的是「新读路径 vs 旧读路径」，
而 `is_later`、标签交集筛选这些是 `list_page` 在两条路径之外自己做的**，两条路径共用同一段代码，
等价比较看不见它变了。所以「等价 harness 绿」不等于 `list_page` 的行为被守住了：守它的是
`tests/organize.rs`、`tests/area_upcoming.rs` 这些集成用例。这次新加的两条测试补的是另外两件事
——读不许写库、门面必须等于实现——它们和等价 harness 不重叠。

A 第一次跑时失败信息把整库 80 KB 全打了出来（`assert_eq!` 贴两份完整 dump），没人看得完。
第二个提交把快照改成按表存，只报**哪张表、第一处不同的那行**，前后各一行。

这两条测试的边界要说清楚：它们**按名字逐个列出**读表面的函数，不是自动扫模块。以后往
`queries.rs` 加新查询，要同时在 `queries/tests.rs` 里加一行调用，否则新函数不在守护范围内。
`trash_contents` 没有门面方法，所以只被第 1 条（只读）覆盖，第 2 条（转发）覆盖不到它。

## 逐字节证明

搬迁用脚本按行整块切出来，不是手抄：从基线 `git show e822c34:core/errand-core/src/organize.rs`
（和 `ops.rs`）取出每个函数从文档注释首行到收尾 `}` 的整块，拼进 `queries.rs`，再反过来在
`queries.rs` 里做**子串查找**核对：

- 12 个整块（`checklist`、`tags`、`tag_states`、`headings`、`trash_contents`、`empty_trash_preview`、
  `list_page`、`search_page`、`delete_preview`、`is_later`、`all_tags_of`、`family`）在新文件里
  **逐字节命中**，连注释和空行都没动。
- `live_tag`、`children_of` 只允许两处不同：签名前加 `pub(crate) `、上面加文档注释。
  按「签名 + 函数体」比对，`live_tag` 完全一致；`children_of` 加了 `pub(crate) ` 之后签名超过
  100 列，`cargo fmt` 把它折成四行——**签名之后**的函数体逐字节一致。

调用点只换模块名，不动实参：`lib.rs` 八处 `organize::` / `ops::` → `queries::`，
`copy_as.rs` 三处，`organize.rs` 十处（7 处 `live_tag` + `checklist` + `trash_contents` + `children_of`），
`ops.rs` 一处。`git diff e822c34..HEAD` 里 `organize.rs` / `ops.rs` 除了删掉的整块和这些前缀，
剩下的改动只有 import 收窄（`organize.rs` 少了 13 个 domain 类型和 `Day`、`View`；`ops.rs` 少了
`HashMap`）和模块文档。

## 提交

分支 `w-n49`，基线 main `e822c34`，实现三步 `4b7069a..994b28f`（本文另有提交）：

| 提交 | 内容 |
|---|---|
| `4b7069a` | 读函数搬进 `queries.rs`：9 个读 + 2 个共用助手 + 3 个私有助手，调用点接线，模块文档写准，两条守护测试 |
| `4af357b` | 只读守护的失败信息改成「哪张表、第一处不同的那行」，不再贴整库 |
| `994b28f` | `ops.rs` 模块文档指路：`delete_preview` 现在在 `queries` |

没有 push，没有 merge（只有协调者合并 main）。
