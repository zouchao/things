# N11 报告：视图只读自己的行（改写 `views::load_all` 的用法）

分支 `w-n11`，基于 main `84108b2`（N10 合并）。macOS 27.2（arm64），rustup cargo。只改核心；Swift、C# 没有改代码。

| 提交 | 内容 |
|---|---|
| `79b4c26` | 先写测试：旧路径原样搬进 `views/legacy.rs`（`#[cfg(test)]`）；等价属性测试、手写库、「小视图只读自己的行」计数测试（红）；`views_bench` 加到 14 项 |
| `b441d14` | 实现：按视图的候选 SQL、批量补标签和计数、侧边栏和 DayClock 的瘦行 |
| `e6612ff` | 大批量整表 GROUP BY、侧边栏在瘦行上数进度、标签页筛选条直接读标签关系；等价测试补删清单项、整表分支、「入了日志的项目里重开的任务」 |
| （本报告） | `core/N11-REPORT.md`、`apps/macos/N11-REPORT.md`、截图 |

## 1. 结果（1 万条，Release，`views_bench`）

同一台机器，前后紧挨着跑（旧的在 `79b4c26` 的临时 worktree 里，同一个 bench）。冷 = 新开连接后第一次，5 次的 p50；热 = 同一连接 30 次。
机器上同时有别的 worker 在编译，绝对值比 N10 报告里的 25 ms 高一些，前后是同一时段测的。

| 视图 | 行数 | 旧 冷 p50 | 旧 热 p50 | 新 冷 p50 | 新 热 p50 | 新 热 p95 |
|---|---|---|---|---|---|---|
| 今天 | 361 | 30.7 ms | 30.9 ms | 2.4 ms | 2.0 ms | 2.4 ms |
| 计划 | 379 | 31.0 ms | 30.4 ms | 2.3 ms | 2.0 ms | 2.1 ms |
| 随时 | 6893 | 34.1 ms | 33.4 ms | 17.1 ms | 16.6 ms | 18.2 ms |
| 某天 | 235 | 31.4 ms | 31.2 ms | 2.6 ms | 2.1 ms | 2.4 ms |
| 收件箱 | 333 | 31.3 ms | 30.9 ms | 1.6 ms | 1.4 ms | 1.6 ms |
| 日志 | 1960 | 31.4 ms | 31.2 ms | 4.3 ms | 4.1 ms | 4.2 ms |
| 垃圾箱 | 200 | 31.1 ms | 30.5 ms | 1.5 ms | 1.2 ms | 1.4 ms |
| 一个项目 | 135 | 30.6 ms | 30.6 ms | 0.6 ms | 0.3 ms | 0.4 ms |
| 一个领域 | 156 | 31.3 ms | 30.2 ms | 0.9 ms | 0.3 ms | 0.4 ms |
| 一个分组 | 24 | 30.2 ms | 30.2 ms | 0.2 ms | 0.06 ms | 0.07 ms |
| 标签页（`list_page` tag:） | 630 | 32.3 ms | 32.4 ms | 16.7 ms | 16.2 ms | 16.6 ms |
| 所有项目 | 50 | 32.0 ms | 30.5 ms | 4.3 ms | 4.0 ms | 4.2 ms |
| 侧边栏 | 50 项目 | 31.9 ms | 31.7 ms | 9.2 ms | 8.9 ms | 9.1 ms |
| DayClock 启动（两次全部成员快照） | — | 63.7 ms | 62.9 ms | 23.5 ms | 22.1 ms | 24.1 ms |

- 小视图（今天、计划、某天、收件箱、垃圾箱、项目、领域、分组）都在 0.1–2.5 ms，目标「几 ms」达到。
- 侧边栏 31.7 → 8.9 ms，明显低于原来的 25 ms。
- 随时 6893 行、标签页还在 16–17 ms：随时本身就有七千行，时间花在把七千行解码成 `ItemRow`（Rust 的 String）上（SQL 本身约 4 ms，解码约 4 ms，补数据约 6 ms，分组排序约 3 ms）；标签页的筛选条按原来的口径要看全部活动的项（见 §3.4），也是全表。都比原来快一半，后续可以再做，见 §6。
- bench 新加的数据：300 个某天、一个标签打在一个领域和 300 个任务上、第一个项目的 30 个任务放进分组、200 个任务进垃圾箱。新加的项：某天、收件箱、日志、垃圾箱、分组、标签页、所有项目、DayClock。

## 2. 测试汇总

```
$ cd core && cargo test --no-fail-fast
passed 521 failed 0 ignored 4        # main 84108b2：517 / 0 / 4
  新增 4 个（都在 errand-core 的单元测试 views::equivalence）：
    every_view_reads_the_same_as_the_load_all_path          属性测试，96 例
    a_hand_built_library_reads_the_same_on_both_paths
    a_reopened_task_in_a_logged_area_project_keeps_the_area_tag_in_the_tag_bar
    small_views_read_only_their_own_rows
$ cargo clippy --all-targets -- -D warnings   → 0 条
$ cargo fmt --check                           → 无差异
$ scripts/swift-test.sh   第 1 次：356 tests, 40 skipped, 0 failures
$ scripts/swift-test.sh   第 2 次：356 tests, 40 skipped, 0 failures
$ scripts/csharp-binding-smoke.sh   Total tests: 44, Passed: 44
$ scripts/app-smoke.sh              app smoke: ok
```

契约样例（`core/fixtures`）**没有改**，`contract_fixtures` 全过：行为没变。FFI 和 Swift、C# 的接口一个字都没动。

### 等价测试（关键测试）

`src/views/equivalence.rs`。旧路径（N10 的 `SELECT` + 每行 4 个相关子查询、`load_all`、`load_ids`、`members`、
`sidebar`、`all_projects`、`all_memberships`、标签页）原样搬进 `src/views/legacy.rs`，只在测试里编译；一个线程局部开关
`legacy::set(true)` 打开后，`views.rs` 的这些入口第一行就交给旧实现（`legacy!` 宏，正式构建里是空的）。
同一个库先开着开关读一遍、再关着读一遍，逐条比较 Debug 文本——ID、顺序、分组、每一行的每个字段（含 version、
标签顺序、继承标签、清单计数、项目进度、in_today、overdue、repeat）。

随机库：20–120 步随机命令，24 种操作——收件箱 / 今天 / 今晚 / 计划 / 随时 / 某天 / 领域 / 项目 / 分组里新建、项目（有的在领域里）、
领域、分组、各种 When（含过去、今天、明天、一周内外、两个月后）、开始日 ±1、截止日（过去、今天、以后、清除）、完成、取消、重开、
⇧⌘Y 入日志、移动（收件箱、无项目、领域、项目、分组）、回收、恢复、打标签（含子标签）、给领域打标签、加 / 勾 / 删清单项、
设重复（固定日程、完成后，模板和副本）、提醒、归档分组、挪到顶、永久删除墓碑、三种「移入日志」模式、跨日 DayClock。
不合法的随机组合被核心拒绝就跳过。

每个库比较的东西：7 个系统视图、每个领域、项目、分组的 `view`；这些视图的 `list_page`（按第一个标签筛、隐藏以后的项开和关）；
每个标签的标签页；`ordered`（今天、今晚、收件箱、随时、某天、随时 / 某天的分组、每个领域、项目、分组）；侧边栏；所有项目；
重复列表；重复模板；三个词的继续搜索（带和不带标签筛选）；每个项的 `item`；`tag_states`；DayClock 成员快照（前一天、今天、
后一天、八天后）。然后把时钟往后拨 1、6、40 天，各比一次，再跑 DayClock 启动（归档、补生成重复）各比一次。

整表分支（§3.3 的 `BIG`）在测试里取 8，小库也走到它。

### 反向检查（把实现故意改坏，看测试红不红）

`/tmp` 里的脚本一次改一处 `views.rs`，跑 `views::equivalence`，最后还原（核对过还原后和原文件一样）：

| 改坏的 | 结果 |
|---|---|
| 今天的候选去掉「截止日已到」 | 红 |
| 计划的候选去掉「收件箱、随时的项带截止日」 | 红 |
| 随时的候选去掉「开始日已到的有日期项」 | 红 |
| 推导日不看关闭日（`COALESCE(i.closed_day, ?1)` → `?1`） | 红 |
| 继承标签不含所在项目的标签 | 红 |
| 自己的标签不按标签窗口排序 | 红 |
| 项目进度算上模板 | 红 |
| 侧边栏进度算上回收的子项 | 红 |
| 清单计数算上已删除的清单项 | 红（第一次没红：随机操作里没有删清单项，补了 `DeleteChecklist`） |
| 标签页候选只看任务自己的领域，不看项目的领域 | 红 |
| 标签页筛选条漏掉所在项目的标签 | 红 |
| 垃圾箱的候选去掉「已入日志又回收的」 | 红 |
| 瘦行不带父项目的领域 | 红（第一次没红：只有「入了日志的项目里重开的任务」才看得出来，随机关闭有未完成子项的项目时子项跟着关，碰不到；补了手写用例） |
| 整表分支从不使用 / 整表时不按键过滤 | 不红：两条路结果一样，只差速度（后者删掉了，见 §3.3） |
| 实现前的 `79b4c26`（全部走旧路径） | `small_views_read_only_their_own_rows` 红：项目视图读了 1000+ 行完整行 |

## 3. 做法

### 3.1 一个规则，SQL 只缩小候选
`Loaded::membership` 仍是唯一的成员规则。`members(key)` 改成：`candidates(key)` 给一句 WHERE，读出候选行，
`finish` 之后照旧用 `membership(today).contains(key)` 筛，再补数据。每条 WHERE 都是成员规则的**必要条件**
（不会排除规则会收进来的行），多读的由规则筛掉：

| 视图 | 候选 |
|---|---|
| 今天 | 活动的（未删、非模板、未回收、未入日志），且（开始日 ≤ 推导日，或截止日 ≤ 推导日） |
| 计划 | 活动的，且（开始日 > 推导日，或收件箱 / 随时带截止日） |
| 随时 | 活动的，且（随时，或开始日 ≤ 推导日） |
| 某天 / 收件箱 | 活动的，且 `start_bucket` 是某天 / 收件箱 |
| 日志 | 未删、非模板、已入日志、未回收 |
| 垃圾箱 | 未删、非模板、已回收 |
| 领域 / 项目 / 分组 | `area_id` / `project_id` / `heading_id = ?`，未删、未回收、未入日志（模板留在容器里） |
| 标签页 | 活动的，自己或所在项目带这个标签（含子标签），或所在领域（直接的，或项目的）带 |

推导日 = `COALESCE(closed_day, today)`：已关闭的项冻结在关闭日（`Loaded::day`），SQL 里一样。
父项目的条件（父项目休眠、关闭、回收、是模板）不放进 SQL，全留给规则。
`load_ids`（按 ID 读，`item`、搜索、重复列表、`tag_states` 都用）也走新的读取 + 补数据。

### 3.2 去掉每行的相关子查询
`SELECT` 里去掉了自己的标签、清单两次计数、项目两次子项计数、继承的标签（共 6 个相关子查询），只多取一列父项目的 `area_id`。
筛完成员之后 `enrich` 一次补全：
- 标签：一次读这些行和它们的项目的 `item_tags`，一次读涉及的领域的 `area_tags`；标签窗口的顺序一次读出来，在 Rust 里排；
  继承 = 领域的 + 项目的，去掉自己有的，去重，按同一个顺序。
- 清单：`GROUP BY item_id` 一次（总数、`SUM(done)`）。
- 项目进度：`GROUP BY project_id` 一次（`SUM(status='open')`、`SUM(status='completed')`，不含回收的、模板）。
口径和原来的子查询逐条对过：已删除的标签、关系、清单项不算。

### 3.3 大批量整表扫
几千个 ID 的 `IN (SELECT value FROM json_each(?))` 很慢：1 万条的库上清单 GROUP BY 带 7 千个 ID 要 6.8 ms，整表 GROUP BY 只要 0.7 ms。
所以一批超过 500 个键时（`BIG`）整表查、在 Rust 里按键取；多出来的键没人取，不碍事。

### 3.4 侧边栏、DayClock：瘦行
`SLIM` 只取推导成员和侧边栏需要的列（备注、提醒、所属名字、重复都换成 NULL，不连领域表），不补数据。
侧边栏的项目进度就在这些行上数（和原来一样的口径），不再另查。`all_memberships`（DayClock 前后两次快照）和
`membership_map`（每个命令前后算受影响的视图）也用瘦行。

标签页顶上的筛选条：原来是「全部活动的项出现过的标签」（含继承的；不是只看带这个标签的行）。这个口径没改（等价测试第一次就抓到了
这里的差别），只是换成瘦行 + 一次读标签关系，不再给每行排标签。

### 3.5 不做的
- 没有视图缓存（N10 说明过：失效规则和撤销、跨窗口通知纠缠）。
- 没加索引，没改 schema：现有的 `items_by_project`、`items_by_area`、`items_by_heading`、`items_by_log` 已经够用
  （`EXPLAIN QUERY PLAN`：项目、领域、分组走各自的索引，今天、随时等走 `items_by_log`）。
- `load_all` 从正式代码里删掉了，只在 `legacy.rs` 里。

## 4. Things 3 的对照

这次不改界面，查的是行为口径。`culturedcode.com/things/support/articles/2803581/`（Using Tags，curl 取）：
「When you tag a list, all of the items inside the list inherit that tag … the tag won't be visible on the to-do itself …
when you filter a list by that tag or search for it, those items will be included」。标签页的候选 SQL 因此要包括
「所在项目带这个标签」和「所在领域（直接的，或项目所在的）带这个标签」，和 K4 定下的口径一致，等价测试也验证了。

## 5. 截图

`docs/things-reference/errand-n11-*-light.png` / `-dark.png`：见 `apps/macos/N11-REPORT.md`。

## 6. 还能做的（这次没做）
- 随时（7 千行）、标签页的筛选条：瓶颈是把几千行解码成带 String 的 `ItemRow`。可以先只读成员需要的列筛完、再只为留下的行读完整列
  （两次查询），或让筛选条用一句 SQL 直接出标签集合。估计各能再省一半。
- DayClock 启动 22 ms：两次全部瘦行快照。可以在同一个事务里只对「日期跨过的、归档的、新生成的」行算差异。

## 7. 和现在的 main 合并（协调者看）

本分支从 `84108b2` 开出，没有合进 main。main 之后（N12、N16、N17、N18，现在 `8869e54`）多了两处和这次相关：
- N17 的 `views::deadlines` 调用 `load_all`，本分支把它从正式代码里删了：**直接合并能合上、但编译不过**；
- N16 给侧边栏加了 `trash_items`：文本上合进新的 `sidebar` 没问题，但 `legacy.rs` 里的旧侧边栏要跟着加，等价测试才编得过。

`core/N11-merge-with-main.patch`（在合并后的树上 `git apply`）：`deadlines` 改成候选 SQL（带截止日的活动行）+ 成员规则，
`legacy.rs` 加上 N17 的旧 `deadlines` 和 N16 的 `trash_items`，等价测试的快照加上「有截止日期」。
在临时 worktree 里试过：`git merge main`（`8869e54`）无冲突 → `git apply` → `cargo test --no-fail-fast` 544 过 / 0 失败 / 4 忽略，
clippy、fmt 干净；把 `deadlines` 的候选改成只要任务，等价测试红。我没有把 main 合进本分支。
