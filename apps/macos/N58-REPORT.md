# N58 / Stage 3 — FFI 输出 record 字段类型化（3a C-style ＋ 3b payload 塌缩）

Base：main `59751d2`（N57 已落地）。本轮落地 **Task 0（轨迹扩展）＋ Task 3a（C-style 输出字段类型化，
含 core `ItemKind` / `SearchHitKind` 新建）＋ Task 3b（四个 payload record 塌缩，含 coordinator 批准的
`errand_cli::Reply` 连带类型化）**，Swift 解码点与 C# 断言/驱动同一 worker 内同步改、同步验。

§1–§12 是 3a 的记录（§10 那个皱褶后来 coordinator 定了 (a)，见 §13）；**§13 起是 3b**。

## 1. 改了什么

### core（免 UniFFI，纯 Rust 枚举）
- 新建 `ItemKind{Todo,Project,Note}`（domain.rs）：`ItemRow.kind`、`ItemInfo.kind` 由 `String` 改用它。
- 新建 `SearchHitKind{Todo,Project,Note,Area,Heading,Tag}`（search.rs）：`SearchHit.kind` 改用它，
  另加 `is_item()`（任务配额和正文片段只看 items 的三种）。
- DB 读边界解析：`views::load`（views.rs）、`views::item_info`、`views::legacy::load`、`store::search`
  四处 `String → 枚举`，写法同既有的 `ItemStatus::parse` / `status_of`。
- 所有 Rust 侧 `kind == "project"/"note"` 比较改枚举 match：views.rs（project/note 旗标、随时/某天的
  项目过滤）、views/legacy.rs（同两处 ＋ `put_away`）、find.rs、copy_as.rs、ops.rs、queries.rs、store.rs。
- **库里存的字符串一个字没改**：写入边界（organize.rs 的 project/note/todo、ops.rs 的 create、
  store.rs 的 import、containers/ops/repeat 的复制）仍旧写原来的字符串字面量。

### ffi crate（镜像枚举 ＋ 转换，core 不反向依赖 UniFFI）
13 个新建 C-style 枚举、3 个复用，见下表。record 字段 `String → 枚举`，`From` impl 改穷尽映射；
`start_bucket` 从核心 `When` 派生（core `When` 不动）。`find_query()` 改穷尽映射，
`log_mode()` 返回 `FfiLogMode`，`status_str()` helper 删掉（没人用了）。

### Swift（ErrandCoreStore 适配器；DTO 保持免 FFI）
`CoreTaskStore.swift` 新增「FFI 枚举 → DTO」映射块（镜像 N57 的「DTO → FFI」块）：
`taskStatus(from:)`、`itemFlags(from:)`、`repeatState(from:)`、`repeatMode(from:)`、`logMode(from:)`、
`snapshotKind(from:)`、`searchKind(from:)`，全是穷尽 switch。
解码点 row / itemInfo / repeatRule / snapshot / logMode / repeatBadge / +Organize.result 改用它，
删掉 `TaskStatus(rawValue:) ?? .open`、`RepeatState(rawValue:) ?? .active`、`RepeatMode(rawValue:) ?? .schedule`、
`SnapshotRecord.Kind(rawValue:) ?? .daily`、`LogMode(rawValue:) ?? .nextDay` 和 `kind == "project"/"note"`、
`status != "open"` 这些字符串解码。`+Find.ffiFind` 的四个筛选入参改 DTO → Ffi 枚举
（新增 `findKind/findStart/findSort`，status 复用 N57 的 `itemStatus`）。
**DTO 一个字没改**：`TaskRow.isProject/isNote` 仍是 Bool、`SearchResult.kind` 仍是 String
（适配器 `searchKind(from:)` 是唯一映射点），ErrandApp / ErrandList / ErrandIntents 下游零改动。

### C#
`DomainTests` / `ErrorTests` / `ContractFixtureTests`（CheckRows / Field / FindQuery 驱动）/ `BindingSmoke`
断言改类型化枚举；新增 `TypedOutputs.cs`（输出枚举 → 契约字符串，每个 switch 无 default）
和 `TypedOutputMappingTests.cs`（15 条守卫）；`TypedInputs.cs` 加 Find 三个筛选的字符串 → 枚举解析。
Swift fixture 孪生 `ContractFixtureTests.swift` 同步（json(row)、query status、findQuery 驱动 ＋ 拼写表）。

## 2. Ffi 枚举清单

| 枚举 | 形 | 新建/复用 | 镜像的核心类型 | 用在哪 |
| --- | --- | --- | --- | --- |
| `FfiItemKind` | C-style | 新建 | `ItemKind`（**本轮 core 新建**） | `FfiItemRow.kind`、`FfiItemInfo.kind` |
| `FfiSearchHitKind` | C-style | 新建 | `SearchHitKind`（**本轮 core 新建**） | `FfiSearchHit.kind` |
| `FfiStatus`（两值） | C-style | 新建 | `Status` | `FfiSearchHit.status`、`FfiTodoRow.status` |
| `FfiStartBucket` | C-style | 新建 | 无（`When` 的拍平投影，FFI 层派生） | `FfiItemRow.start_bucket` |
| `FfiRepeatKind` | C-style | 新建 | `RepeatKind` | `FfiItemRow.repeat_kind` |
| `FfiRepeatState` | C-style | 新建 | `RepeatState` | `FfiRepeatRule.state` |
| `FfiSnapshotKind` | C-style | 新建 | `SnapshotKind` | `FfiSnapshot.kind` |
| `FfiGroup` | C-style | 新建 | `commands::Group` | `FfiCommandSpec.group` |
| `FfiScope` | C-style | 新建 | `commands::Scope` | `FfiCommandSpec.scope` |
| `FfiMilestone` | C-style | 新建 | `commands::Milestone` | `FfiCommandSpec.milestone`、`FfiCommandCatalog.current_milestone` |
| `FfiFindKind` | C-style | 新建 | `FindKind` | `FfiFindQuery.kind` |
| `FfiFindStart` | C-style | 新建 | `FindStart` | `FfiFindQuery.start` |
| `FfiFindSort` | C-style | 新建 | `FindSort` | `FfiFindQuery.sort` |
| `FfiItemStatus`（三值） | C-style | **复用 N57** | `ItemStatus` | `FfiItemRow.status`、`FfiItemInfo.status`、`FfiFindQuery.status` |
| `FfiRepeatMode` | C-style | **复用 N57** | `RepeatMode` | `FfiRepeatRule.mode` |
| `FfiLogMode` | C-style | **复用 N57** | `LogMode` | `log_mode()` 返回 |

复用三个都补了反方向 `From<核心> for Ffi…`（N57 只有入参方向）。

## 3. 封闭集怎么核实的

**不靠注释，靠 schema 的 CHECK 约束 ＋ 穷举写入点。**

- `items.kind`：`migrations.rs:89` `kind TEXT NOT NULL CHECK (kind IN ('todo','project','note'))`。
  写入点穷举：`organize.rs:1016`（project）、`1098`（note）、`1128`（todo）、`ops.rs:308/309`
  （create 传 `"todo"` / `"note"`）、`store.rs:339` 的 import（project / todo）、
  `containers.rs:252`、`ops.rs:317/840`、`repeat.rs:1486/1596`（复制，沿用原 kind）。
  没有第四种值 ⇒ `ItemKind` 三值。
- `search_docs.kind`：`migrations.rs:219` `CHECK (kind IN ('todo','project','note','area','heading','tag'))`。
  写入点只有两条路：`index_item`（store.rs:584，取 `items.kind`）和 `index_named`
  （store.rs:206/207 的 area / heading、`index_tag` 的 tag、`rebuild_search` 重建时同样这三张表），
  外加 `store.rs:349` 的 import 直接写 project / todo。没有第七种值 ⇒ `SearchHitKind` 六值。

## 4. 三个皱褶（＋ 第四个）怎么处理

1. **`ItemKind` 是三值不是两值**：Rust 注释（ffi/lib.rs、domain.rs）只写「todo 或 project」，
   但 `todo.convert_to_note` 真的写 `kind="note"`。按三值实现，注释一并改对；
   `core/errand-core/tests/typed_output_kinds.rs` 和 C# `TypedKindsCoverNotesSearchAndTheTwoValuedStatus`
   都专门钉住 note。
2. **`SearchHitKind` 六值 ≠ `ItemKind`**：独立枚举，不复用。`store.rs` 里两处
   `matches!(h.kind.as_str(), "todo"|"note")` / `"todo"|"project"|"note"` 改成枚举 match 与 `is_item()`。
3. **`Status` 两值 ≠ `ItemStatus` 三值**：新建独立 `FfiStatus`，`FfiSearchHit.status` 用它。
4. **（本轮新发现，与任务表格不同）`FfiTodoRow.status` 也是两值**：任务表格写「复用 `FfiItemStatus`」，
   但 `core.query()` 返回的 `TodoRow.status` 是 `Status`（lib.rs:1441 把取消折叠成完成），
   旧 FFI 走的是 `status_str(r.status)`。**照表格复用三值会改语义**（取消的行会从 `completed` 变成 `canceled`），
   所以这里用两值的 `FfiStatus`。测试 `legacy_query_rows_use_the_two_valued_status` 钉住。

## 5. 删掉的运行时兜底

`find_query()` 里四个 `unknown()`：find kind、find start、find sort、status。改成
`q.kind.map(Into::into)` 等穷尽映射，「不认识的值」这条路在类型里就没有了。
`status_str()` helper 随之删除（两个调用点都改成枚举）。
**保留**（Stage 4）：`unknown("view")`（view_key ＋ 空键检查）、`unknown("ordered list group")`、
`unknown` helper 本身、`list_key` / `list_key_str`。

 obsolete 的断言：`ffi_organize.rs` 里 `sort: "nope"` → `invalid_argument` 那一条删掉
（`FfiFindSort` 写不出 "nope"），正向覆盖移到 `ffi_typed_outputs::find_query_filters_are_typed_enums`
（八种排序逐个跑）＋ C# `EveryFindSortVariantRoundTripsThroughTheFixtureSpelling`。
**这是编译期穷尽替代运行时兜底，不是削弱**：其余断言一条没删、没改跳过。

## 6. Task 0：轨迹扩展到输出 record

原来的轨迹只有命令 ID / outcome / notify / 错误码，**证明不了输出语义不变**。先在 `59751d2` 上
（字段还是 String）给 C# 重放器加 `Note()`：

- `NoteRow`：一行的 **27 个字段全写**（不只被类型化的四个），`NoteSection`：kind / date / heading_id /
  heading_title / container_id / container_title / container_evening ＋ 组里每一行；
- `CheckRows`（A0 扁平查询）、`CheckSections`、`CheckDates`、`item` 步骤、`CheckCandidates`
  （when / day / time / label / offset_count / offset_unit / text / time_ignored）、
  `find` 结果 ID、`list_page` 的分组＋标题＋标签、`reschedule_question` 的五个字段。
- ID 经既有 `IdPattern` 归一成 id1、id2…。

fixture 里没有 search / url / date_parse / snapshot 步骤（30 份 fixture 的步骤类型穷举过），
这几样的输出语义靠 Rust 的 revert-check 和 C#／Swift 的单元断言覆盖。

基线：`scripts/contract-trace.sh /tmp/n58-trace-before` → **30 份 / 2168 行**
（其中 section/row 583 行、item 49、candidate 85、find 37、query row 6、dates 18、question 3）。

## 7. 语义一致性核对（轨迹 diff）

```
scripts/contract-trace.sh /tmp/n58-trace-after-3a
diff -r /tmp/n58-trace-before /tmp/n58-trace-after-3a   # 无输出
```

**30 份 fixture / 2168 行逐字节相同**。投影代码前后完全不同（String 直读 → 枚举经 `TypedOutputs.Spelling`），
写出的字符串一模一样。

## 8. revert-check

`core/errand-ffi/tests/ffi_typed_revert_check.rs` 追加 N58 段：把**类型化之前**的字符串写法
（`legacy_item_kind` / `legacy_item_status` / `legacy_start_bucket` / `legacy_status_of` /
`legacy_search_hit_kind` / `legacy_repeat_kind` / `legacy_repeat_state` / `legacy_snapshot_kind` /
`legacy_group` / `legacy_scope` / `legacy_milestone` / `legacy_find_status`）原样抄进测试，
**不调用生产映射**，再和另一个只跑核心的库逐字段对照：

| 测试 | 覆盖 |
| --- | --- |
| `output_search_hits_match_the_legacy_strings` | 六种搜索种类（含 note）＋两值状态；取消折叠成完成；A0 扁平查询 |
| `output_item_kind_and_info_match_the_legacy_strings` | 三种项（含 note）的行与显示简介 |
| `output_start_bucket_matches_the_legacy_when_projection` | 四个桶 ＋ 今晚，日子/今晚旗标仍在原处 |
| `output_repeat_fields_match_the_legacy_strings` | 模板/副本/预测三种身份、规则状态与模式 |
| `output_snapshot_kind_matches_the_legacy_string` | 磁盘库的每日快照与恢复前快照 |
| `output_command_catalog_matches_the_legacy_strings` | 目录逐条的 group/scope/milestone ＋ 当前阶段 |
| `output_find_filters_match_the_legacy_string_parse` | 四个筛选逐变体，和 `parse(字符串)` 选出一样的行 |

N57 原有的 9 条 revert-check 也全部跟着改到枚举投影，仍然绿。

## 9. 变异验证（改坏映射 → 特定测试变红 → 还原变绿）

`cargo test --no-fail-fast -p errand-ffi -p errand-core`，每次只改一处生产映射：

| 变异 | 变红的测试（节选） |
| --- | --- |
| `From<ItemKind> for FfiItemKind`：`Note => FfiItemKind::Todo` | `ffi_organize::notes_through_the_binding`、`ffi_typed_outputs::item_rows_carry_typed_kind_status_bucket_and_repeat_kind`、`ffi_typed_outputs::item_info_carries_typed_kind_and_status`、`ffi_typed_revert_check::output_item_kind_and_info_match_the_legacy_strings`（4 个用例红） |
| `From<Status> for FfiStatus`：`Completed => FfiStatus::Open` | `ffi_surface::ffi_runs_create_complete_and_calls_back`、`ffi_typed_outputs::legacy_query_rows_use_the_two_valued_status`、`ffi_typed_outputs::search_hits_carry_six_kinds_and_the_two_valued_status`、`ffi_typed_revert_check::output_search_hits_match_the_legacy_strings`（4 个用例红） |
| `From<ItemRow>`：`When::On => FfiStartBucket::Anytime` | `ffi_domain::view_returns_sections_and_full_rows`、`ffi_entry::quick_entry_creates_with_the_parsed_date`、`ffi_repeat::item_or_forecast_and_next_appear_read_one_row`、`ffi_typed_inputs::typed_when_input_carries_its_date_and_bucket` / `typed_create_target_puts_the_row_in_every_list`、`ffi_typed_outputs::item_rows_…`、`ffi_typed_revert_check::output_start_bucket_matches_the_legacy_when_projection`（7 个用例红） |

三次都还原后 `cargo test --no-fail-fast` 全绿（68 个测试目标 ok）。

另外验了一次 **C# 的编译期穷尽守卫**：删掉 `TypedOutputs.Spelling(FfiItemKind)` 的 `Note` 分支，
`scripts/csharp-binding-smoke.sh` 直接编译失败：
`error CS8509: … the pattern 'Errand.Core.FfiItemKind.Note' is not covered`。补回去后恢复全绿。

## 10. 范围与当时请 coordinator 定的事（已定 (a)，见 §13）

- `SearchResult.kind` 保持 String（按任务已定的范围），下游零涟漪。
- 3a 收尾时报告的皱褶（**coordinator 后来选了 (a)，3b 已全部做完，见 §13**）：`FfiUrlOutcome` 收成 payload 枚举后，`send_ipc()` 这一路
  是从 **另一个进程** 的 JSON 回复（`errand_cli::Reply::Ok { kind: String, id: Option<String>, view: Option<String> }`）
  构造 outcome 的。`kind` 是字符串、`id` 可空：
  - 若只在 FFI 层加一个 `match kind { … _ => unknown("url outcome", …) }`，等于**新增一处运行时兜底**
    （任务要求 N58 后 `unknown()` 只剩 view / ordered list group 两处）；
  - 若用 `id.unwrap_or_default()` 之类填空，`created` 缺 id 时 Swift 从「抛 `StoreError.invalid`」
    变成「返回 `.created("")`」，**行为变了**。
  干净的做法是把 `errand_cli::Reply` 也收成 payload 变体（`Created{id}` / `ShowItem{id}` / `ShowView{view}` /
  `Changed{id}` / `Windows` / `Text` / `Error`），JSON 线上写法不变、解析在 `from_line` 里做，
  FFI 侧就能穷尽映射、零新兜底。涟漪约 15 处（errand-cli 的 lib/main/server ＋ 两个测试文件）。
  当时按「别擅自扩」的约定先报告，请 coordinator 在三者里定：
  (a) 同意连带类型化 `errand_cli::Reply`，(b) 允许 FFI 层保留一处 IPC 边界的运行时兜底，
  (c) `FfiUrlOutcome` 留到 Stage 4。
  **coordinator 定 (a)**：「这是彻底重构该走的路，且核实下来干净，批准做。」执行情况见 §13。
  3b 的另外三个（`FfiSection` / `FfiDateParse` / `FfiDateCandidate`）没有这个问题。

## 11. 验证结果

| 检查 | 结果 |
| --- | --- |
| `cd core && cargo test --no-fail-fast` | **814 通过 / 0 失败 / 4 忽略**（既有 ignore），68 个测试目标全 ok |
| `cargo clippy --all-targets -- -D warnings` | 干净 |
| `cargo fmt --check` | 干净 |
| `scripts/csharp-binding-smoke.sh` | **82 通过**（66 既有 ＋ 15 条输出映射守卫 ＋ 1 条种类/状态行为测试） |
| ContractFixtureTests（C#／Swift） | 都绿，30 份 fixture 全 replay |
| `scripts/swift-test.sh`（默认并行） | 全绿：1909 并行 ＋ 15 串行补跑，0 失败 |
| `SWIFT_TEST_SERIAL=1 SWIFT_TEST_TIMEOUT=900 scripts/swift-test.sh` | 全绿：**1833 通过 / 0 失败 / 91 跳过**（合计 1924 个用例） |
| `scripts/app-smoke.sh` | ok（临时目录 ＋ `ERRAND_DATA_DIR`，`open -g -n` 不抢前台；没碰真实库和偏好） |
| fixture 轨迹核对 | 30 份 / 2168 行，类型化后与基线 `diff -r` **无输出** |
| revert-check | N58 新增 7 条 ＋ N57 原有 9 条，全绿 |
| 变异验证 | 3 处 Rust 映射 ＋ 1 处 C# 穷尽守卫，都按预期变红、还原变绿 |

### 串行那趟的真实跳过数 ＋ 锁屏探针

- 跑测试时 **屏幕锁着、显示器睡着**：`/tmp/lockcheck2` 输出 `dict_locked=1 asleep=1`（跑前跑后各一次，一样）。
- 串行日志（`apps/macos/.build/swift-test.log`，另存 `/tmp/n58-swift-serial-full.log`）逐用例统计：
  **1833 passed / 91 skipped / 0 failed**（合计 1924）。跳过分布：`ErrandAppTests` 81 ＋
  `ErrandListTests` 9 ＋ `ErrandPlatformTests` 1 ＝ **91**，正好是任务里写的锁屏预期
  （24 个显示自跳过 ＋ 67 个默认探针）。
- **一处数字更正**：本节初稿写的「2125 通过」是误计——把嵌套 test suite 的 `Executed N tests` 行
  重复累加了。真实数字按两种口径互相核对：逐用例 `Test Case … passed/skipped` 计数，
  以及各 `*.xctest` 顶层 suite 的 `Executed` 求和（13+21+253+38+46+496+5+58+75+828+91 ＝ 1924，
  其中 91 跳过）。3b 那趟用同样口径复核，见 §13.10。
- 行高/动画/Retina look 用例在锁屏下 `requireAwakeDisplay` 自跳过（不是假红），
  **留待安装批次醒屏真跑**。并行那趟只用来确认无红，跳过数不采信它的日志。

## 12. 提交

3a 部分：Base `59751d2`（main），三个提交（3b 的提交见 §13.11）：

| 提交 | 内容 |
| --- | --- |
| `bdd87b3` | N58 Task 0: 契约轨迹扩展到输出 record 字段 |
| `af10b3f` | N58 3a-i: core ItemKind/SearchHitKind ＋ 13 个 FFI 输出枚举（Rust 侧全绿） |
| `c9b0bba` | N58 3a-ii: Swift 解码点 ＋ C# 断言/驱动同步（含输出映射守卫） |

3a-i / 3a-ii 拆开是为了审查方便；**两块必须一起进 main**，中间那一版 Swift/C# 还没跟上绑定。
## 13. Stage 3b — payload record 塌缩（四个全做完）

coordinator 对 §10 那个皱褶定了 **(a)**：连带把 `errand_cli::Reply` 收成 payload 变体。
理由成立且核实下来干净——**把字符串 ↔ 变体的解析关进 wire 反序列化边界（`from_line`）这一处**，
FFI 侧就能穷尽映射、零新兜底；否则要么新增一处运行时 `unknown()`，要么用 `unwrap_or_default()`
把「created 缺 id 时抛 `StoreError.invalid`」偷偷变成「返回 `.created("")`」，那是行为变化。

### 13.1 四个塌缩

| 之前（扁平 record ＋ String） | 之后（payload 枚举） |
| --- | --- |
| `FfiUrlOutcome{kind:String, id:String?, view:String?}` | `FfiUrlOutcome::Created{id}` / `ShowItem{id}` / `ShowView{view}` / `Changed{id}` / `Windows` / `Text`（6 变体） |
| `errand_cli::Reply::Ok{kind:String, id:String?, view:String?}` | `Reply::Created{id}` / `ShowItem{id}` / `ShowView{view}` / `Changed{id}`；`Windows` / `Text` / `Error` 原样（7 变体） |
| `FfiSection{kind:String, date:String?, heading_id:String?, heading_title:String?, container_id:String?, container_title:String?, container_evening:bool, rows}` | `FfiSection{kind: FfiSectionKind, rows}`，`FfiSectionKind` **15 变体**，各自只带自己那几个字段；容器种类从 `kind` 的 `"area"`/`"project"` 两个字符串分支收进 `FfiContainerKind{Area,Project}`，`Later{area}` 直接带领域 ID（原来借 `container_id`） |
| `FfiDateParse{when:String?, date:String?, …}` / `FfiDateCandidate{when:String, day:String?, label_kind:String, offset_count:i64?, offset_unit:String?, …}` | `FfiParsedWhen{On{date},Evening,Someday,Anytime}`、`FfiCandidateLabel{Today,Tomorrow,Evening,Someday,Anytime,Date,Offset{count,unit}}`、`FfiOffsetUnit{Day,Week,Month,Year}`；`FfiDateParse.when: FfiParsedWhen?`（`date` 字段删掉），`FfiDateCandidate{when,time,label,text,time_ignored}`（`day`/`offset_count`/`offset_unit` 收进 payload） |

`FfiUrlOutcome::Windows` / `Text` 是**空变体**：塌缩前的 FFI record 本来就只过 kind/id/view，
窗口布局和文字不经这条 FFI 边界（Swift 对它们 `break` / 返回 nil），**没有顺手扩大接口**。
`Reply::Windows{windows}` / `Text{text}` 照旧带 payload（CLI 要用）。

`FfiSectionKind` 的 15 变体（与 core `SectionKind` 一一对应）：`Plain`、`Evening`、`Day{date}`、
`Month{date}`、`ClosedOn{date}`、`Heading{id,title}`、`Container{kind,id,title,is_evening}`、
`Paused`、`Later{area}`、`Logged`、`ActiveProjects`、`Upcoming`、`Someday`、`Overdue`、`Year{date}`。

### 13.2 一个 C# 命名碰撞（第五个皱褶，已解）

`FfiSectionKind.Container` 的 bool 字段原名 `evening`，uniffi-bindgen-cs 生成
`record Container(… bool Evening)`，**位置属性 `Evening` 和同一个外层类里的嵌套 record `Evening` 撞名**：
编译报 **CS8866**（成员名与同层类型撞名）。
把 FFI 字段改名 **`is_evening`**（Swift `isEvening`、C# `IsEvening`），并在枚举的文档注释里写明原因。
core 侧 `SectionKind::Container{evening}` 不动，DTO 不动，**只是绑定层的字段名**。

### 13.3 `errand_cli::Reply` 的涟漪（(a) 批准的连带改动）

| 文件 | 改了什么 |
| --- | --- |
| `core/errand-cli/src/lib.rs` | `Reply` 变体化；`from_result` 穷尽 typed 映射；`to_json` 逐变体发**原来那些字节**；`from_line` 做 kind→变体解析 |
| `core/errand-cli/src/main.rs` | 打印分支改 typed：`Created/ShowItem/Changed` 打 id，`ShowView` 打 view —— **打印行为一字不变** |
| `core/errand-cli/tests/cli.rs`、`tests/same_input_every_entry.rs` | 断言改 typed 变体 |
| `core/errand-ffi/src/lib.rs` | `send_ipc` 改**穷尽 typed match，零 `unknown()`／零兜底**；`From<UrlOutcome> for FfiUrlOutcome` 穷尽 |
| `core/errand-ffi/tests/ffi_entry.rs`、`ffi_domain.rs`、`ffi_organize.rs`、`ffi_typed_inputs.rs`、`ffi_typed_params.rs` | 断言改 typed 变体 |
| Swift `CoreTaskStore+Entry.swift` | `openURL` / `OutcomeBridge` 两处**穷尽 switch**；`.changed` / `.windows` / `.text` 行为原样（openURL 抛 `StoreError.invalid`，OutcomeBridge 返回 nil） |
| Swift `CoreTaskStore.swift` | `section()` 穷尽 `FfiSectionKind` |
| Swift `ContractFixtureTests.swift` | 轨迹投影加 `flat(FfiSectionKind)` / `flat(FfiParsedWhen)` / `flat(FfiCandidateLabel)` / `spelling(FfiContainerKind)` / `spelling(FfiOffsetUnit)` |
| Swift `QuickAddFieldEditorTests.swift`、`QuickAddPanelControllerTests.swift` | `p.date ?? p.when ?? "inbox"` 换成私有 `quickAddSummary(_:)`，拼出同样的摘要 |
| C# `TypedOutputs.cs`、`TypedOutputPayloadTests.cs`（新）、`DomainTests.cs`、`ContractFixtureTests.cs` | payload 扁平化表 ＋ 反射穷尽守卫 ＋ 断言/投影同步 |

`unknown()` 现在只剩 **view 两处 ＋ ordered list group 一处**（`lib.rs:2185` / `2520` / `2547`），
和 3a 收尾时一样，**3b 没有新增任何运行时兜底**。

顺带**删掉的旧兜底**（不是削弱，是非法态写不出来了）：
- Swift `section()` 的 `default: .plain`（认不出的 kind 静默当普通组）→ 穷尽 switch，加变体就编译红；
- `s.headingId ?? ""` / `s.containerId ?? ""` / `s.containerTitle ?? ""` 三处空串填空 → 变体自带非空字段；
- C#／Swift 侧 `label_kind == "offset"` 再去读两个可空 offset 字段的写法 → `Offset{count,unit}` 一起带。

**保留**的字符串边界：`Day/Month/Year/ClosedOn` 的 `YYYY-MM-DD`、`time` 的 `HH:MM`、
`ShowView.view` 的视图键、error code —— 按任务已定的范围，日子解析不出来时照旧退回 `.plain`。

### 13.4 `from_line` 的拒绝契约（不是新的静默兜底）

`from_line` 返回 `Option<Reply>`，`None` 由 client 报 `InvalidData` —— 这是它**原有**的契约。
类型化后这个边界上：

- 认不出的 `kind` → `None`（`_ => return None`，**不是** fallback 到某个变体）；
- 该带的 payload 字段没带（如 `created` 缺 `id`、`show_view` 缺 `view`）→ `None`；
- 旧版扁平回复（`kind` ＋ `id`/`view` 可空）照旧解析成对应变体。

对应测试：`an_unknown_kind_is_refused`、`a_payload_reply_missing_its_field_is_refused`、
`the_old_flat_reply_still_parses`、`malformed_lines_are_refused`。

### 13.5 wire JSON 不变性（单独证明）

新增 `core/errand-cli/tests/wire_protocol.rs`（6 个测试）。样本是**在 `60e33a7`（塌缩之前）
真实跑 `to_line()` 抓下来的字节**，原样钉进测试：

```
{"id":"i1","kind":"created","ok":true,"view":null}
{"id":"i2","kind":"show_item","ok":true,"view":null}
{"id":null,"kind":"show_view","ok":true,"view":"today"}
{"id":"i3","kind":"changed","ok":true,"view":null}
{"kind":"windows","ok":true,"windows":[]}
{"kind":"text","ok":true,"text":"hello"}
{"code":"not_found","message":"nope","ok":false}
```

`every_reply_writes_the_same_bytes_as_before` 逐条比对**整行字符串**（serde_json 的 BTreeMap 排序键序也钉住了），
`every_reply_round_trips_through_the_wire` 验往返。所以 CLI 仍能与**正在运行的应用 build 746** 互通。
另有 `cli.rs::the_binary_talks_to_a_running_server_and_reports_errors` 跑真 socket 端到端。

### 13.6 3b 的 revert-check（＋3 条，共 19 条）

| 测试 | 覆盖 |
| --- | --- |
| `output_url_outcomes_match_the_legacy_flat_record` | 六种 outcome 与塌缩前扁平 record 的 kind/id/view/windows/text 逐字段对照 |
| `output_sections_match_the_legacy_flat_record` | 15 种 section 的 kind/date/heading/container 七个字段（两个库的 ID 不同，做了 area1/project1/heading1 别名替换） |
| `output_dates_match_the_legacy_flat_fields` | `date_parse` 的 date/when ＋ candidate 的 when/day/label/offset_count/offset_unit |

塌缩前的字符串写法原样抄进测试（含测试本地的 legacy 拼写表），**不调用生产映射**。

### 13.7 C# 反射穷尽守卫

payload 枚举在 C# 里是嵌套 `record` 继承树，`switch` 表达式没有 CS8509 保护，
所以用**反射表**：`typeof(T).GetNestedTypes()` 取出全部变体，逐个要求在扁平化表里有一行。
`TypedOutputPayloadTests.cs`：`EveryUrlOutcomeVariantIsInTheFlatTable`（6）、
`EverySectionKindVariantIsInTheFlatTable`（15）、`EveryContainerKindVariantIsInTheSpellingTable`（2）、
`EveryParsedWhenVariantIsInTheFlatTable`（4）、`EveryCandidateLabelVariantIsInTheFlatTable`（7）、
`EveryOffsetUnitVariantIsInTheSpellingTable`（4），另加两条 payload 携带断言。
**以后加变体不补表就红**。

### 13.8 3b 变异验证（4 处，含 FfiUrlOutcome）

每次只改一处生产映射，`cargo test --no-fail-fast`（全 workspace）：

| 变异 | 变红的测试 | 红用例数 |
| --- | --- | --- |
| `From<UrlOutcome>`：`Created{id} => FfiUrlOutcome::ShowItem{id}` | `ffi_entry::open_url_respects_the_setting_and_notifies`、`ffi_typed_outputs::url_outcomes_carry_their_payload`、`ffi_typed_revert_check::output_url_outcomes_match_the_legacy_flat_record` | 6 |
| `From<SectionKind>`：`Day(date) => FfiSectionKind::Month{date}` | `ffi_domain::view_returns_sections_and_full_rows`、`ffi_domain::deadlines_through_the_binding`、`ffi_typed_outputs::section_kinds_carry_their_payload` / `view_sections_carry_kind_and_rows` | 7 |
| `From<ParsedWhen>`：`On(date) => FfiParsedWhen::Evening` | `ffi_entry::date_candidates_cross_the_ffi` / `parse_date_reports_utf16_ranges`、`ffi_typed_outputs::parsed_when_and_candidate_label_carry_their_payload` / `date_parse_carries_the_when_payload` / `date_candidates_carry_when_and_label_payload`、`ffi_typed_revert_check::output_dates_match_the_legacy_flat_fields` | 9 |
| `Reply::to_json`：`Created` 的 `"kind":"created"` → `"changed"` | `wire_protocol::every_reply_writes_the_same_bytes_as_before` / `every_reply_round_trips_through_the_wire`、`cli::replies_round_trip_through_json` / `the_binary_talks_to_a_running_server_and_reports_errors`、`same_input_every_entry::*`、`ffi_entry::ipc_server_forwards_cli_requests_to_the_open_core` | 11 |

四处全部还原后 `git diff` 空、`cargo test --no-fail-fast` 全绿（**69 个目标 / 829 通过 / 0 失败 / 4 忽略**）。
最后一处特别说明问题：**wire 字节一改就红**，线上兼容性有守卫钉着，不是靠人眼。

### 13.9 3b 语义一致性（轨迹 diff）

```
scripts/contract-trace.sh /tmp/n58-trace-after-3b
diff -r /tmp/n58-trace-before /tmp/n58-trace-after-3b   # 无输出
```

**30 份 fixture / 2168 行逐字节相同**。投影侧现在读的是 payload 枚举
（C# `TypedOutputs.Flat`、Swift `flat(_:)`），写出的字符串与 String 时代的基线一模一样。
3b-2（section 塌缩）后也单独跑过一次，同样空 diff。

### 13.10 3b 验证结果（全套重跑）

| 检查 | 结果 |
| --- | --- |
| `cargo test --no-fail-fast`（core workspace） | **829 通过 / 0 失败 / 4 忽略**，69 个测试目标全 ok（3a 时 814/68，新增 15 条） |
| `cargo clippy --all-targets -- -D warnings` | 干净 |
| `cargo fmt --check` | 干净 |
| `scripts/csharp-binding-smoke.sh` | **90 通过 / 0 失败**（3a 时 82，新增 8 条 payload 守卫） |
| ContractFixtureTests（C#／Swift）、DomainTests | 都绿，30 份 fixture 全 replay |
| `scripts/swift-test.sh`（默认并行） | 全绿：**1909 并行 ＋ 15 串行补跑（MultiTagFilterTests）＝ 1924**，0 失败 |
| `SWIFT_TEST_SERIAL=1 SWIFT_TEST_TIMEOUT=900 scripts/swift-test.sh` | 全绿：**1833 通过 / 0 失败 / 91 跳过**（合计 1924，与并行那趟总数一致） |
| `scripts/app-smoke.sh` | ok（临时目录 ＋ `ERRAND_DATA_DIR`，`open -g -n` 不抢前台；双库并存、重启恢复窗口都过；没碰真实库和偏好） |
| fixture 轨迹核对 | 30 份 / 2168 行，`diff -r /tmp/n58-trace-before /tmp/n58-trace-after-3b` **无输出** |
| wire JSON 不变性 | `wire_protocol.rs` 6 条，钉住塌缩前真实抓的 7 行字节 |
| revert-check | 19 条（N57 的 9 ＋ 3a 的 7 ＋ 3b 的 3），全绿 |
| 变异验证 | 3b 四处（含 FfiUrlOutcome ＋ wire 字节），都按预期变红、还原变绿 |

**串行那趟的真实跳过数 ＋ 锁屏探针**：跑前跑后各跑一次 `/tmp/lockcheck2`，两次都是
`dict_locked=1 asleep=1`（存 `/tmp/n58-3b-lock-before.txt` / `-after.txt`）。
逐用例统计跳过分布：`ErrandAppTests` 81 ＋ `ErrandListTests` 9 ＋ `ErrandPlatformTests` 1 ＝ **91**，
与 3a 那趟完全一致（锁屏预期：24 个显示自跳过 ＋ 67 个默认探针）。
跳过数只采信串行日志（`/tmp/n58-3b-swift-serial.log`），并行那趟只用来确认无红。
行高/动画/Retina look 用例在锁屏下 `requireAwakeDisplay` 自跳过，**留待安装批次醒屏真跑**。

### 13.11 3b 提交

| 提交 | 内容 |
| --- | --- |
| `d187c74` | N58 3b-1: `errand_cli::Reply` ＋ `FfiUrlOutcome` 收成 payload 变体（wire JSON 逐字节不变，Swift/C# 同步） |
| `42a539f` | N58 3b-2: `FfiSection` 收成 `FfiSectionKind` payload（15 变体 ＋ `FfiContainerKind`，轨迹逐字节相同） |
| `6dbaa6d` | N58 3b-3: `FfiDateParse`/`FfiDateCandidate` 收成 `FfiParsedWhen` ＋ `FfiCandidateLabel` payload |

拆三个是为了审查方便；**三块必须一起进 main**，中间那两版 Swift/C# 还没跟上绑定。
加上 3a 的三个提交与报告提交，本轮完整范围 **`59751d2..HEAD`**（不 push、不 merge，等 coordinator）。

### 13.12 仍然没碰的（Stage 4）

`view_key` / `order_group` 的 `unknown()`（两处 view ＋ 一处 ordered list group）、
`ListKey`/`ViewKey` 类型化、`FfiChange.views/lists`、`deliver()` 扇出、`to_command` 派生、
`ViewID.description`/`init(key:)`、`FfiDayPage.view` —— 一律照任务约定留在 Stage 4。
`SearchResult.kind`、error code、`YYYY-MM-DD`、`HH:MM`、undo/redo label、视图键仍是 String。
