# N58 / Stage 3a — FFI 输出 record 字段类型化（C-style 部分）

Base：main `59751d2`（N57 已落地）。本轮落地 **Task 0（轨迹扩展）＋ Task 3a（C-style 输出字段类型化，
含 core `ItemKind` / `SearchHitKind` 新建）**，Swift 解码点与 C# 断言/驱动同一 worker 内同步改、同步验。
**Task 3b（payload record 塌缩）未做**，原因与一个需要 coordinator 定的皱褶见文末。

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

## 10. 范围与待 coordinator 定的事

- `SearchResult.kind` 保持 String（按任务已定的范围），下游零涟漪。
- **Task 3b 未做**，一个需要定的皱褶：`FfiUrlOutcome` 收成 payload 枚举后，`send_ipc()` 这一路
  是从 **另一个进程** 的 JSON 回复（`errand_cli::Reply::Ok { kind: String, id: Option<String>, view: Option<String> }`）
  构造 outcome 的。`kind` 是字符串、`id` 可空：
  - 若只在 FFI 层加一个 `match kind { … _ => unknown("url outcome", …) }`，等于**新增一处运行时兜底**
    （任务要求 N58 后 `unknown()` 只剩 view / ordered list group 两处）；
  - 若用 `id.unwrap_or_default()` 之类填空，`created` 缺 id 时 Swift 从「抛 `StoreError.invalid`」
    变成「返回 `.created("")`」，**行为变了**。
  干净的做法是把 `errand_cli::Reply` 也收成 payload 变体（`Created{id}` / `ShowItem{id}` / `ShowView{view}` /
  `Changed{id}` / `Windows` / `Text` / `Error`），JSON 线上写法不变、解析在 `from_line` 里做，
  FFI 侧就能穷尽映射、零新兜底。涟漪约 15 处（errand-cli 的 lib/main/server ＋ 两个测试文件）。
  **这超出了任务列的文件范围，按「别擅自扩」的约定先报告，请 coordinator 定**：
  (a) 同意连带类型化 `errand_cli::Reply`，(b) 允许 FFI 层保留一处 IPC 边界的运行时兜底，还是
  (c) `FfiUrlOutcome` 留到 Stage 4。
  3b 的另外三个（`FfiSection` / `FfiDateParse` / `FfiDateCandidate`）没有这个问题，可以直接做。

## 11. 验证结果

| 检查 | 结果 |
| --- | --- |
| `cd core && cargo test --no-fail-fast` | **814 通过 / 0 失败 / 4 忽略**（既有 ignore），68 个测试目标全 ok |
| `cargo clippy --all-targets -- -D warnings` | 干净 |
| `cargo fmt --check` | 干净 |
| `scripts/csharp-binding-smoke.sh` | **82 通过**（66 既有 ＋ 15 条输出映射守卫 ＋ 1 条种类/状态行为测试） |
| ContractFixtureTests（C#／Swift） | 都绿，30 份 fixture 全 replay |
| `scripts/swift-test.sh`（默认并行） | 全绿：1909 并行 ＋ 15 串行补跑，0 失败 |
| `SWIFT_TEST_SERIAL=1 SWIFT_TEST_TIMEOUT=900 scripts/swift-test.sh` | 全绿：**2125 通过 / 0 失败 / 91 跳过** |
| `scripts/app-smoke.sh` | ok（临时目录 ＋ `ERRAND_DATA_DIR`，`open -g -n` 不抢前台；没碰真实库和偏好） |
| fixture 轨迹核对 | 30 份 / 2168 行，类型化后与基线 `diff -r` **无输出** |
| revert-check | N58 新增 7 条 ＋ N57 原有 9 条，全绿 |
| 变异验证 | 3 处 Rust 映射 ＋ 1 处 C# 穷尽守卫，都按预期变红、还原变绿 |

### 串行那趟的真实跳过数 ＋ 锁屏探针

- 跑测试时 **屏幕锁着、显示器睡着**：`/tmp/lockcheck2` 输出 `dict_locked=1 asleep=1`（跑前跑后各一次，一样）。
- 串行日志（`apps/macos/.build/swift-test.log`，另存 `/tmp/n58-swift-serial-full.log`）逐用例统计：
  **2125 passed / 91 skipped / 0 failed**。跳过分布：`ErrandAppTests` 81 ＋ `ErrandListTests` 9 ＋
  `ErrandPlatformTests` 1 ＝ **91**，正好是任务里写的锁屏预期（24 个显示自跳过 ＋ 67 个默认探针）。
- 行高/动画/Retina look 用例在锁屏下 `requireAwakeDisplay` 自跳过（不是假红），
  **留待安装批次醒屏真跑**。并行那趟只用来确认无红，跳过数不采信它的日志。

## 12. 提交

Base `59751d2`（main）。三个提交，范围 `59751d2..c9b0bba`，不 push、不 merge：

| 提交 | 内容 |
| --- | --- |
| `bdd87b3` | N58 Task 0: 契约轨迹扩展到输出 record 字段 |
| `af10b3f` | N58 3a-i: core ItemKind/SearchHitKind ＋ 13 个 FFI 输出枚举（Rust 侧全绿） |
| `c9b0bba` | N58 3a-ii: Swift 解码点 ＋ C# 断言/驱动同步（含输出映射守卫） |

3a-i / 3a-ii 拆开是为了审查方便；**两块必须一起进 main**，中间那一版 Swift/C# 还没跟上绑定。
