# N57 / Stage 2 — 命令入参＋方法参数类型化

破坏性阶段：FfiCommand 的字符串入参、方法的字符串参数 → UniFFI 枚举；to_command 的字符串解析
→ 穷尽枚举映射，删对应运行时 unknown() 兜底。Swift 命令构造点与 C# fixture 驱动同一轮改、同一轮验。
JSON fixture 一个字没动，驱动加「字符串→枚举」映射层。产品行为零变化（逐条轨迹核对 ＋ revert-check）。

Base: main `de05158`（N56 已落地）。

---

## 改了什么

### Task 2a — FfiCommand 入参类型化（`core/errand-ffi/src/lib.rs`）

新建 9 个 Ffi 枚举镜像核心枚举，转换（`From` / 一个 `TryFrom` 风格的函数）全部留在 ffi crate，
`errand-core` 一行没动、保持免 UniFFI：

| Ffi 枚举 | 形状 | 核心枚举 | 用在 |
| --- | --- | --- | --- |
| `FfiItemStatus` | C-style（Open/Completed/Canceled） | `ItemStatus` | `Close.status` |
| `FfiDayStep` | C-style（NextDay/PrevDay/NextWeek/PrevWeek） | `DayStep` | `ShiftWhen.step`、`ShiftDeadline.step`、`RescheduleTo::Step` |
| `FfiNudge` | C-style（Up/Down/Top/Bottom） | `Nudge` | `Nudge.direction` |
| `FfiRemaining` | C-style（CompleteAll/CancelAll） | `Remaining` | `ArchiveHeading.remaining`、`Close.remaining` |
| `FfiRepeatMode` | C-style（Schedule/AfterCompletion） | `RepeatMode` | `FfiRepeatSpec.mode`（入参侧） |
| `FfiWhenInput` | payload（Today/Evening/Anytime/Someday + `On { date }`） | `WhenInput` | `SetWhen.when`、`RescheduleTo::When` |
| `FfiListTarget` | payload（Inbox/NoList + `Area/Project/Heading { id }`） | `ListTarget` | `Move.to`、`Restore.to` |
| `FfiCreateTarget` | payload（Inbox/Today/Evening/Upcoming/Anytime/Someday + `On { date }` + `Area/Project/Heading { id }`） | `CreateTarget` | `Create.target`、`CreateNote.target`、`CreateTodos.target` |
| `FfiOrderList` | payload（Today/Evening/Inbox/Anytime/Someday + `Area/Project/Heading { id }` + `On { date }` + `AnytimeGroup/SomedayGroup { group: Option<String> }`） | `OrderList` | `Reorder.list`、`Nudge.list` |

**非法态消掉**：`SetWhen` 的 `when: String` ＋ `date: Option<String>` 两个字段合成一个
`when: FfiWhenInput`——`On` 必带日期，旧写法 `when: "on", date: nil` 在类型里不存在了。
`FfiRescheduleTo::When` 同样从 `{ when, date }` 收成 `{ when: FfiWhenInput }`。

`FfiRepeatSpec` 只作入参（`SetRepeat` / `EditRepeat` / `repeat_preview`），所以它的 `mode` 属于本轮；
输出侧 `FfiRepeatRule.state/mode` 留给 Stage 3，没碰。

### Task 2b — 方法参数类型化

| Ffi 枚举 | 核心枚举 | 方法 |
| --- | --- | --- |
| `FfiSearchScope`（QuickFind/Full） | `SearchScope` | `search`、`search_page` |
| `FfiLogMode`（Immediate/NextDay/Manual） | `LogMode` | `set_log_mode` |
| `FfiSystemEvent`（Launch/Tick/Wake/TimeZoneChanged） | `SystemEvent` | `notify_system_event` |
| `FfiCandidateMode`（When/Deadline） | `CandidateMode` | `parse_date_candidates` |
| `FfiPasteTarget`（Checklist/Notes） | `PasteTarget` | `checklist_lines_from_paste` |

`log_mode()` 的**返回** String 属输出侧，本轮没动（Stage 3）。

### Swift（`apps/macos/Sources/ErrandCoreStore/`）

- `createTarget(_ view:) throws -> String` → `-> FfiCreateTarget`，穷尽 switch 覆盖 `ViewID` 全部 case。
- 新增 `orderList(_ view:) throws -> FfiOrderList`：排序列表和新建目标是两套封闭集合
  （计划、日志、标签结果等不能排序），以前共用一个字符串函数，现在各自穷尽。
- `move(in:to:)` 的 `"evening"` / `"today"` / `"\(view):none"` / `"\(view):\(group)"` /
  `"heading:\(id)"` 全部换成枚举 case；`restore`、`move(to:)`、`move(toTarget:)`、`move(toHeading:)` 同理。
- `Self.step(_ days:) -> String` → `-> FfiDayStep`；`setWhen`、`rescheduleTo` 用枚举。
- 新增 DTO → FFI 映射（都在这一个适配器里，穷尽 switch）：`repeatMode` / `itemStatus` / `remaining` /
  `logMode` / `systemEvent` / `pasteTarget`。**ErrandStore 的 DTO 一个字段没改**，
  ErrandStore/ErrandCommands/ErrandList/ErrandSidebar/ErrandPlatform/ErrandQuickFind 仍然免 FFI，
  Package.swift 没加任何边。
- 搜索 `scope: "quick_find"/"full"` → `.quickFind/.full`；`setLogMode`/`notify` 走映射；
  `parseDateCandidates` 的 `deadline ? "deadline" : "when"` → `deadline ? .deadline : .when`；
  `checklistLinesFromPaste` 的 `target.rawValue` → `Self.pasteTarget(target)`。

### C#（`apps/windows/`）

- 新增 `Errand.Core.Tests/TypedInputs.cs`：字符串 → 类型化入参的映射层，认不出的值直接抛（测试红），
  没有静默兜底。契约重放和 DomainTests 都走它。
- 新增 `Errand.Core.Tests/TypedInputMappingTests.cs`：映射层的完整性守卫（下面「漏值怎么堵」）。
- `ContractFixtureTests.cs` / `DomainTests.cs` 的构造点全部换成类型化入参。
- `BindingSmoke/Program.cs` 不用改：它只用 `CreateTodo` / `Complete` / `Query`，没有本轮类型化的入参。

## ListKey 的 wrinkle 怎么处理的

`OrderList::AnytimeGroup/SomedayGroup` 携 `Option<ListKey>`，而 `ListKey` 按计划 Stage 4 才类型化。
本轮 `FfiOrderList` 的组变体携 `Option<String>`（容器键 `area:<id>` / `project:<id>`，`None`＝最前面
没有容器的那一组），`to_command` 里用既有的 `list_key()` 解析。

**这是本轮唯一保留的入参解析**：`order_group()` 只接受领域和项目，分组标题或解析不出的键照旧
`invalid_argument`（`order_list_group_key_still_rejects_a_bad_container` 钉住）。
其余变体都是穷尽映射，没有「不认识的值」这条路。判断：干净，不用提前把 Stage 4 拉进来——
承重只有这一个函数、一个 `Option<String>`，语义与之前逐条相同（revert-check 的
`order_list_group_keys_match_the_legacy_string_parse` 覆盖 anytime/someday × area/project 四种）。

## 删了哪些 unknown() 兜底

2a（9 条）：create target、move target、ordered list（末尾的 list_key 兜底）、when（含「`on` 需要日期」）、
day step、nudge direction、remaining choice、close status、repeat mode。
解析器函数 `create_target` / `list_target` / `when_input` / `day_step` / `nudge` / `remaining` 整体删除，
`order_list` 改成枚举 → 核心的穷尽 match，`reschedule_to` / `repeat_spec` 不再返回 `Result`。

2b（6 条）：paste target、search scope ×2、log mode、system event、candidate mode。

**留着没动**（属后续阶段）：view（`view_key` / `list_page` 的空键）、`FfiFindQuery` 的
find kind / find start / find sort / status、`log_mode()` 的返回字符串。
外加 2a 新增的一条窄兜底 `unknown("ordered list group", …)`（上面 ListKey wrinkle）。

## 漏值怎么堵（映射层的穷尽性）

- **Rust**：`to_command` 是穷尽 match，核心/Ffi 加一个变体就编译报错。这是编译期的硬保证。
- **Swift**：DTO → FFI 的六个映射函数都是穷尽 switch（没有 `default`），DTO 加一个 case 就编译报错；
  `createTarget` / `orderList` 对 `ViewID` 也是穷尽 switch。fixture 驱动的字符串→枚举映射认不出的值
  `XCTFail` ＋ 抛错，那条 fixture 立刻红。
- **C#**：
  - C-style 枚举（DayStep / ItemStatus / Remaining / RepeatMode / SearchScope / LogMode /
    SystemEvent / CandidateMode / PasteTarget）：`TypedInputMappingTests.Spelling` 的 switch
    **没有 default 分支**，csproj 里 `<WarningsAsErrors>CS8509</WarningsAsErrors>`——
    核心加一个变体，编译直接过不去。
  - payload 枚举（记录类层次，C# 编译器判不了穷尽）：`EveryPayloadVariantIsInTheRoundTripTable`
    用反射核对往返表覆盖了每一个嵌套变体，漏一个就红；`Spelling` 的兜底分支报出变体名。
  - 往返测试（`Every…RoundTrips`）证明 `TypedInputs` 认得每一个变体的契约写法；
    `UnknownSpellingsThrowInsteadOfFallingBack` 证明认不出的写法一律抛。

## 测试

TDD：先写失败测试看着失败再实现。

- 2a：新增 `core/errand-ffi/tests/ffi_typed_inputs.rs`（18 个用例）。实现前 `cargo test --test ffi_typed_inputs`
  报 `unresolved imports errand_ffi::FfiCreateTarget, FfiDayStep, FfiItemStatus, FfiListTarget,
  FfiNudge, FfiOrderList, FfiRemaining, FfiRepeatMode, FfiWhenInput` ＋
  `variant FfiCommand::SetWhen has no field named date`（红）。
- 2b：新增 `core/errand-ffi/tests/ffi_typed_params.rs`（5 个用例）。实现前报
  `unresolved imports errand_ffi::FfiCandidateMode, FfiLogMode, FfiPasteTarget, FfiSearchScope, FfiSystemEvent`（红）。

每个类型化入参都逐个变体核对：命令 ID 能区分的（WhenInput / DayStep / Nudge / Close.status）比 ID，
其余比执行后的行（落在哪个视图、哪个桶、哪一天、哪个容器、组内顺序、剩余子项的状态、规则的 mode）。

### 换成类型后写不出来的旧断言（逐条列出）

这些断言测的正是本轮按设计删掉的运行时兜底，值本身已经不可表示。每一条都就地留了注释说明，
并在 `ffi_typed_params` / `ffi_typed_inputs` 里有对应的「每个合法变体都到正确的核心枚举」正向断言：

| 位置 | 旧断言 | 处理 |
| --- | --- | --- |
| `ffi_domain::reorder_nudge_and_move_targets_parse` | `Move to: "mars"` → invalid_argument | 换成仍可表示的错误：目标项目不存在 → `not_found` |
| `ffi_organize`（归档分组） | `remaining: Some("maybe")` → invalid_argument | 换成仍可表示的错误：还有未关闭子项却没给 remaining → invalid_argument |
| `ffi_repeat::command_ids…` | `spec("hourly", …)` → invalid_argument | 删除＋注释（规则本身写错仍是 invalid_argument，同文件 `FREQ=NOPE` 那条还在） |
| `ffi_repeat::rescheduling…` | `Step { step: "x" }` → invalid_argument | 换成仍可表示的错误：这一项没有规则可更新 → invalid_argument |
| `ffi_domain::log_mode_and_day_clock_tick_notify` | `set_log_mode("never")` → invalid_argument | 删除＋注释（三个合法模式在 `ffi_typed_params` 逐个核对） |
| 同上 | `notify_system_event("reboot")` → invalid_argument | 删除＋注释（四个合法事件同上） |
| `ffi_domain::search…` | `search("x", "web")` → invalid_argument | 删除＋注释（两个范围的区别同上） |
| `ffi_organize::checklist_through_the_binding` | `checklist_lines_from_paste("x", "elsewhere")` → err | 删除＋注释（两个目标的区别同上） |
| `ffi_entry::date_candidates_cross_the_ffi` | `parse_date_candidates("tod", "later")` → invalid_argument | 删除＋注释（两个模式的区别同上） |

没有削弱任何保留下来的断言，没有删测试，没有把失败改跳过。
C# 侧「认不出的写法」由 `UnknownSpellingsThrowInsteadOfFallingBack` 在映射层继续钉住。

## fixture 语义一致性核对（证据）

JSON fixture（`core/fixtures/contract/*.json`，30 份）**一个字没动**。

新增 `scripts/contract-trace.sh <目录>`：跑 C# 契约重放，把每一步的
**命令 ID、outcome（created_id / unchanged / change 的 revision、ids、views、lists）、
每一条变更通知、错误码＋retryable** 写成一行。ID 是随机 UUID，按首次出现顺序换成 `id1`、`id2`…
两次运行才可比。不设 `ERRAND_CONTRACT_TRACE` 时什么都不写，正常测试不受影响。

```
scripts/contract-trace.sh /tmp/n57-trace/before     # 类型化前（main de05158 ＋ 轨迹设施）
scripts/contract-trace.sh /tmp/n57-trace/after-2a   # 2a 落地后
diff -r /tmp/n57-trace/before /tmp/n57-trace/after-2a   # 无输出
```

```
scripts/contract-trace.sh /tmp/n57-trace/after-2b   # 2b 也落地后
diff -r /tmp/n57-trace/before /tmp/n57-trace/after-2b   # 无输出
```

- 30 份 fixture、1366 行轨迹、其中 **342 条命令步骤**，2a 后与 2b 后都与基线逐字节相同。
- 三趟 `csharp-binding-smoke` 都绿：before 59 个测试全过，after-2a / after-2b 各 66 个全过
  （＋7 个新的映射守卫用例）。

## revert-check（还原字符串解析，对照类型化结果）

新增 `core/errand-ffi/tests/ffi_typed_revert_check.rs`（9 个用例：2a 六条 ＋ 2b 三条）：把**类型化之前** ffi/lib.rs 里的
字符串解析器原样抄进测试（`legacy_create_target` / `legacy_list_target` / `legacy_order_list` /
`legacy_when_input` / `legacy_day_step` / `legacy_nudge` / `legacy_remaining` /
`legacy_close_status` / `legacy_repeat_mode`，只把 `FfiError` 换成 `String`），用它们直接拼核心
`Command`，在**第二个内存库**上跑同一条命令，和类型化入参经 FFI 跑出来的结果对照：

- 命令 ID 能区分的入参：`command_id(typed)` 与 `legacy_command.id()` 逐个相等
  （WhenInput ×5、DayStep ×4 ×2 个命令、Nudge ×4、Close.status ×2）。
- 其余入参：两个库建同样的领域/项目/分组标题/任务，跑同一条命令，然后把 7 个系统视图的每一行
  投影成 (title, kind, status, bucket, date, evening, deadline, container_title, in_today, logged, trashed)
  逐字段比（ID 是随机的，用标题认行）：
  - `create_target_rows_match_the_legacy_string_parse`：10 个 CreateTarget 变体
  - `list_target_rows_match_the_legacy_string_parse`：5 个 ListTarget 变体
  - `order_list_rows_match_the_legacy_string_parse`：8 个聚合/日期列表 ＋ area/project/heading 三个容器
  - `order_list_group_keys_match_the_legacy_string_parse`：anytime/someday × area/project 四种组键
  - `remaining_and_repeat_mode_match_the_legacy_string_parse`：Remaining ×2、RepeatMode ×2

2b 另加 3 条（同样把类型化前的字符串 match 原样抄下来，在第二个库上跑核心方法对照）：

- `search_scope_matches_the_legacy_string_parse`：3 个查询 × 2 个范围，比命中行的
  (title, in_title, logged) 序列，以及 `search_page` 的 tags 与命中数。
- `log_mode_and_system_event_match_the_legacy_string_parse`：3 个 LogMode 写进去读出来一致；
  4 个 SystemEvent 的 DayReport (today, day_changed, previous_day, reconcile_reminders) 逐个相等，
  再跨一次日比 Tick。
- `candidate_mode_and_paste_target_match_the_legacy_string_parse`：4 段输入 × day_first 两种 ×
  2 个模式，比候选的规范写法 `text`（日子和时刻都在里面）、`time`、`time_ignored`；
  3 段粘贴文本 × 2 个目标比解析结果。

为此给 `errand-ffi` 加了一条 **dev-dependency** `errand-core`（它本来就是正常依赖，只是让集成测试
能叫到核心类型拼 `Command`）。不改分层，产品代码没有新边。

**这个核对不是空跑**（变异验证，两次都改回来后再跑最终验证）：

- 把 `FfiCreateTarget::Evening` 的映射故意改成 `CreateTarget::Today`（一行）：
  `ffi_typed_revert_check` 两条红（`create_target_rows…`、`order_list_rows…`），
  `ffi_typed_inputs` 三条红。
- 把 `FfiSearchScope::Full` 的映射故意改成 `SearchScope::QuickFind`（一行）：
  `search_scope_matches_the_legacy_string_parse` 红，`typed_search_scope_picks_titles_or_everything` 红。

两次都改回原样后全绿。证明这些核对真的能抓到语义漂移，不是恒真断言。
（变异那两趟用了 `--no-fail-fast`，否则第一个失败的测试文件会让后面的列表不出现在日志里。）

## 刻意没碰（留后续阶段）

- 输出 record 字段：`FfiItemRow` / `FfiItemInfo` / `FfiTodoRow` / `FfiSearchHit` 的 kind/status/bucket/repeat、
  `FfiSection`、`FfiSnapshot.kind`、`FfiDateParse` / `FfiDateCandidate`、`FfiUrlOutcome`、
  `FfiCommandSpec` 的 group/scope/milestone、`FfiFindQuery`、`FfiRepeatRule.state/mode`、
  `log_mode()` 的返回 → Stage 3。
- `ListKey` / `ViewKey` 的类型化、`FfiChange.views/lists`、`deliver()` 扇出、`to_command` 派生 → Stage 4。
- error code、日期 `YYYY-MM-DD`、时间 `HH:MM`、undo/redo label 保留 String（设计边界）。
- `ErrandStore` 的 DTO 不塌缩到 UniFFI 类型；Package.swift 没加边，模块无环＋免 FFI 分层不变。

## 验证结果（2a＋2b 全部落地后）

| 检查 | 结果 |
| --- | --- |
| `cd core && cargo test --no-fail-fast` | 792 通过 / 0 失败 / 4 忽略（既有 ignore） |
| `cargo clippy --all-targets -- -D warnings` | 干净 |
| `cargo fmt --check` | 干净 |
| `scripts/swift-test.sh` ×2 | 两遍全绿：1909 个并行 ＋ 15 个串行补跑，**0 跳过**（醒屏，行高/动画用例真跑） |
| `scripts/csharp-binding-smoke.sh` | 66 通过（59 既有 ＋ 7 个新映射守卫） |
| ContractFixtureTests（C#／Swift） | 都绿，30 份 fixture 全replay |
| `scripts/app-smoke.sh` | ok（临时目录＋ERRAND_DATA_DIR，`open -g -n` 不抢前台） |
| fixture 轨迹核对 | 30 份 / 1366 行 / 342 条命令步骤，2a 后与 2b 后都与基线**逐字节相同** |
| revert-check | 9 条绿（2a 六条 ＋ 2b 三条），并做过两次变异验证 |

新增测试：`ffi_typed_inputs.rs` 18 个、`ffi_typed_params.rs` 5 个、`ffi_typed_revert_check.rs` 9 个、
C# `TypedInputMappingTests` 7 个。

Swift 那两遍是 2b 落地后连着跑的（`swift-2b-run1` / `swift-2b-run2`），2a 落地后也单独连跑过两遍，
四趟都是 1909 并行 ＋ 15 串行、0 失败、0 跳过。显示器醒着，`requireAwakeDisplay` 没有触发自跳过，
行高/动画用例真跑。

---

## 提交

Base `de05158`（main）。三个提交，不 push、不 merge：

| 提交 | 内容 |
| --- | --- |
| `90491b0` | N57: 契约 fixture 执行轨迹（语义核对设施，先落地才能取基线） |
| `c79c528` | N57 2a: FfiCommand 入参类型化（破坏性，Swift＋C# 同步） |
| `49780f7` | N57 2b: 方法参数类型化（破坏性，Swift＋C# 同步） |

范围 `de05158..49780f7`。2a / 2b 各自是一个原子提交：破坏性绑定必须 Swift＋C# 一起进，
拆开会出现半破坏态的中间提交。

## 交给 coordinator 的判断点

- **ListKey wrinkle 处理干净**，不需要提前把 Stage 4 拉进来：只剩 `order_group()` 一个函数解析
  `Option<String>` 容器键，拒绝分组标题与畸形键，语义与之前逐条相同（revert-check 覆盖四种组键）。
  如果 Stage 4 想彻底消掉它，把组变体改成携类型化的容器枚举即可，那时 `list_key()` 的这处调用也一起走。
- **9 条旧断言换成类型层保证**（上表逐条列出）：它们测的正是本轮按设计删掉的运行时兜底，
  值本身已不可表示。其中 4 条换成了仍然可表示的等价错误路径，5 条删除并就地注释，
  对应的正向覆盖在 `ffi_typed_inputs` / `ffi_typed_params` 里。请确认这个处理符合预期。
- **`errand-ffi` 多了一条 dev-dependency `errand-core`**（仅测试用，本来就是正常依赖），
  为的是 revert-check 能直接拼核心 `Command` 做两路对照。产品代码没有新边。
- **`Errand.Core.Tests.csproj` 加了 `<WarningsAsErrors>CS8509</WarningsAsErrors>`**：
  让 C# 侧 C-style 枚举的映射 switch 漏变体时编译报错。payload 枚举（记录类层次）编译器判不了穷尽，
  用反射覆盖测试兜住。
