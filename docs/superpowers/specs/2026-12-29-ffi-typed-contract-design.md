# FFI 契约彻底类型化重构 — 设计文档

日期 2026-12-29。基线 main `39812ed`（N54 已合并）。用户已批准「彻底重构、可拆分、小步快跑」。
本文档钉死最终状态、范围边界、阶段划分与接口、fixture 映射、风险。配套计划见 ffi-typed-plan.md。
勘察依据：本轮 Explore 审计（全部行号对当前代码核实）。

## 意图与为什么

FFI（core/errand-ffi/src/lib.rs，2792 行）大量字段用 String 装封闭集合。每个消费平台各自写 string switch
且带静默 default 兜底（Swift `section()`→`.plain`、`row()`→`.inbox`），未识别值悄悄错渲染。改成 UniFFI 枚举后
Swift 与 C# 都得到穷尽 switch（漏分支编译报错），删掉大片运行时 `unknown(...)` 路径（ffi/lib.rs:1839–1963）。
**现在是成本最低时机**：C# 只有绑定＋测试、无 UI，破坏生成绑定只影响测试；WinUI 建起来后再改要连 UI 一起动。
WinUI 若不先类型化会把每个 switch 重写一遍。故「先理清契约，再建 WinUI」。

## 目标 / 非目标 / 反目标

目标：
- 所有封闭集合的 FFI 字段（命令入参、方法参数、输出 record 的 kind/status/bucket/repeat/section 等）→ UniFFI 枚举。
- 消掉 Swift 侧重复业务数学：forecast 行合成移进 core（候选 1 forecast 半）。
- view-refresh 扇出规则移进 core，FfiChange 自足（候选 1 view-refresh 半）。
- FfiCommand≈Command 后派生/codegen to_command（候选 3）。
- view-key 语法重复经类型化 ViewKey 收敛（候选 4 中值得动的部分）。
- Swift 与 C# 同步更新，契约 fixture 经映射层保持绿。

非目标：
- 不建 WinUI UI（排在契约理清之后，单独阶段）。
- 不改产品行为；这是契约表示重构，语义不变。
- 不动 Expected version 的「启用」（候选 5a 是延期功能，保留现有 plumbing，不在本轮）。
- 不合并 ErrandStore 的 capability 微协议、不把 DTO 塌缩到 UniFFI 类型（候选 4 的 (i)/(ii) 是有意架构：
  ErrandStore 免 FFI 以便 mock 测试、列表用 `as?` 能力探测；破坏它得不偿失）。
- 不给 ErrandCommands 加 →ErrandCore 边。CommandCatalog 保留 JSON 路径＋零依赖分层（N55 决定）：
  加边会让 ErrandList/ErrandSidebar/ErrandPlatform/ErrandQuickFind 等免 FFI 的 UI 模块第一次传递链接 Rust 核心，
  破坏其 mock 可测性。catalog 内容一致性靠硬测试（testCatalogFromTheFFIMatchesTheBundledCatalog 九字段全比＋顺序＋条数）
  保证不漂移，而非靠耦合到 dylib。类型化后该测试在测试内把 FfiCommandSpec 枚举映射回字符串再比 JSON。

反目标（做成即失败）：
- 削弱任何断言、删测试、把失败改跳过。
- 破坏模块无环或免 FFI 分层：ErrandStore 不得依赖 FFI 模块；ErrandCommands 与 UI 模块
  （ErrandList/ErrandSidebar/ErrandPlatform/ErrandQuickFind）保持免 FFI 以便 mock 测试，不为消重复加边耦合 dylib。
- 语义漂移：类型化前后同一命令/查询的行为必须逐条一致（fixture 核对）。
- 为了类型化把 error code / 日期 / 时间也改了（见边界）。

## 范围边界（保留为字符串，刻意）

- `FfiError.code`：稳定本地化 key，有 `error_codes()`（ffi/lib.rs:1157–1185）穷尽守卫——保留 String。
- 日期 `YYYY-MM-DD` / 时间 `HH:MM`：改 `LocalDay` 记录是另一场更大迁移——本轮保留 String。
- view-key 语法 `project:<id>` / `anytime:area:<id>`：跨 3 个解析器承重。**本轮类型化 ViewKey/ListKey 为 payload 枚举**
  以收敛重复（候选 4），但放在最后阶段、确认干净才做；若发现语法承重过深、风险高于收益，保留 String 并如实报告。
- `FfiHistory` 的 undo/redo label＝稳定命令 ID：保留 String（与 error code 同理）。

## 最终状态契约（类型化后）

核心枚举多数已存在于 core（domain.rs / repeat.rs / commands.rs / find.rs / search.rs / day_clock.rs / nlp_date）。
FFI 以 UniFFI 枚举暴露它们（新建 Ffi 枚举镜像 core，或在 FFI 层 derive；errand-core 保持免 UniFFI，
转换层留在 ffi crate——不反转分层）。类型化后：
- 命令入参：CreateTarget / WhenInput（payload 枚举，消掉「on 无 date」非法态）/ DayStep / ListTarget /
  OrderList / Nudge / Remaining / ItemStatus（Close.status）/ RepeatSpec 字段。
- 方法参数：SearchScope / LogMode / SystemEvent / CandidateMode / PasteTarget。
- 输出 record：ItemKind / ItemStatus / StartBucket / RepeatKind（FfiItemRow、FfiItemInfo、FfiTodoRow、FfiSearchHit）；
  SectionKind 作 payload 枚举（FfiSection 7 字段收成 1，对齐 Swift TaskSection.Kind）；RepeatMode / RepeatState；
  SnapshotKind；ParsedWhen / CandidateLabel / OffsetUnit；UrlOutcome；Group / Scope / Milestone（FfiCommandSpec）；
  FindKind / FindStart / FindSort（FfiFindQuery）。
- FfiChange.views / lists：类型化 ViewKey / ListKey（最后阶段）。
- core 侧本身是 String 的（如 ItemRow.kind）一并类型化。

## 阶段划分（每阶段独立可测、可审、可合并；破坏性阶段 Swift+C# 同步）

### Stage 0 — N55（已在跑）
Swift-only 快速清理：ProjectSummary.progress 计算属性（候选 5b）；CommandCatalog 改读 command_catalog() 绑定
（候选 3 独立小赢，条件性，不破坏无环才动）。先落地，大重构从其后 main 起步。

### Stage 1 — forecast 行合成移进 core（候选 1 forecast 半，**增量、独立、低风险**）
- core：加一个把 forecast ID `template@date` 解析成 ItemRow 的读法。复用既有 `forecast_rows`
  （core/errand-core/src/repeat.rs:1681–1724，`row.appear(key)`/`row.deadline(key)`）与 `forecast_key` 解析
  （repeat/reschedule.rs:97–100）。做法：新增 `Core::item_or_forecast(id)`（或让 `item()` 接受 forecast ID），
  对 forecast ID 用 forecast_rows 的单 key 逻辑合成行；非 forecast ID 走原 item()。
- FFI：增量暴露（新方法或放宽 item 语义），不破坏既有。
- Swift：`CoreTaskStore.row(of:)`（CoreTaskStore.swift:288–304）forecast 分支塌缩成「调新读法＋转换」；
  删 `forecastKey`(682–685)/`neighbour`(124–126)/`setStatus` forecast 特例(143–148) 的字符串解析，
  改靠返回行的 `repeat_kind == forecast` 判定。消掉 292 行「为读一个 nextAppear 重查整张 repeating 表」的性能 smell。
- C#：增量，无破坏；绑定再生。
- 测试：core 加 forecast 解析测试（lead-day/deadline 与 RuleRow::appear/deadline 一致）；Swift 测 row(of:) forecast
  与 core 逐字段一致；revert-check（还原 Swift 数学→对照 core 结果相同，证明单一来源）。
- 文件：core repeat.rs/lib.rs、ffi/lib.rs（增量）、CoreTaskStore.swift。与 N55 几乎不重叠。

### Stage 2 — 命令入参＋方法参数类型化（候选 2 入参，**破坏性，使候选 3 可派生**）
- FFI：FfiCommand 各 payload 参数（ffi/lib.rs:355–686）→ 枚举；to_command(1974–2194) 的字符串解析
  （create_target/when_input/day_step/list_target/order_list/nudge/remaining/repeat_spec/reschedule_to/Close.status）
  → 枚举映射，删运行时 unknown 路径。方法参数 search/search_page scope、set_log_mode/log_mode、
  notify_system_event、parse_date_candidates mode、checklist_lines_from_paste target → 枚举。
- 可拆 2a（FfiCommand 参数）/2b（方法参数）以便审查。
- Swift：命令构造点（CoreTaskStore+Entry/Organize/Find/Reminders）用枚举替字符串。
- C#：fixture 驱动（ContractFixtureTests.cs:357–392）把 JSON 字符串 payload 映射成类型化 FfiCommand；
  DomainTests.cs 更新。BindingSmoke/Program.cs 更新。
- fixture：JSON 保持字符串基（catalog/command fixtures 不动），驱动加映射层。语义逐条核对（类型化前后同一 fixture 行为一致）。
- 文件：ffi/lib.rs（大）、core（暴露枚举）、Swift CoreTaskStore+*.swift、C# 测试＋驱动。

### Stage 3 — 输出 record 字段类型化（候选 2 输出，**破坏性**）
- FFI：FfiItemRow.kind/status/start_bucket/repeat_kind、FfiSection→payload 枚举、FfiRepeatSpec/Rule state/mode、
  FfiItemInfo、FfiSearchHit、FfiSnapshot.kind、FfiDateParse/Candidate、FfiUrlOutcome.kind、FfiCommandSpec group/scope/milestone、
  FfiFindQuery、FfiTodoRow.status → 枚举。core 侧 String（ItemRow.kind 等）一并类型化。
- Swift：解码 switch（CoreTaskStore.swift:618–688、310–313、522–524、688；+Entry/+Organize/+Find）删掉，用枚举；
  Model.swift DTO（TaskSection.Kind 等）对齐。
- C#：DomainTests.cs 更新。
- 文件：ffi/lib.rs、core domain.rs/lib.rs、Swift CoreTaskStore.swift+Model.swift、C# 测试。N55 已落地故无 ProjectSummary 冲突。

### Stage 4 — view-refresh 移进 core + FfiChange 类型化 + 派生 to_command + view-key 收敛（候选 1 view-refresh + 候选 3 + 候选 4）
- core：两条扇出规则（`.upcoming`⇒`.repeating`+`.tomorrow`；`.project`/`.area`⇒`.allProjects`，
  现在 CoreTaskStore.swift:571–583 deliver()）移进 `views::affected`（core/errand-core/src/views.rs:830–852）/notify 路径。
  扩展 change 词汇（View enum 或 extended-views 字段）。
- FFI：FfiChange.views/lists 类型化 ViewKey/ListKey（payload 枚举）。
- 候选 3：Stage 2 后 FfiCommand≈Command，派生/codegen to_command（macro 或 codegen，保持生成形状一致）；
  Command::id（core/lib.rs:429–527，多对一稳定 ID）是独立关注点，保留手写。
- view-key：类型化 ViewKey/ListKey 收敛 Swift ViewID.description/init(key:)（Model.swift:126–177）、
  core View::parse/list_key、FFI 字符串解析三处重复；确认干净才做，否则保留 String 并报告。
- Swift：deliver() 扇出删除；ViewID/StoreChange 简化。
- C#：CallbackTests.cs:23 断言精确 view 集（["inbox"]）→ 更新。
- 文件：core views.rs/lib.rs、ffi/lib.rs、Swift CoreTaskStore.swift+Model.swift、C# 测试。

## fixture 映射策略（横切）

契约 fixture（core/fixtures/commands/catalog.json 等）是字符串基 JSON，**保持不动**。
破坏性阶段在 C# fixture 驱动（ContractFixtureTests）与任何 Swift fixture 测试里加「字符串→类型化枚举」映射层。
每个破坏性阶段附「语义一致性核对」：同一组 fixture，类型化前后执行结果逐条相同（命令 ID、outcome、change、错误码）。
csharp-binding-smoke.sh（58）与 ContractFixtureTests 必须保持绿。

## 风险与缓解

- 破坏性绑定双端同步：每阶段 Swift+C# 同一 worker 内一起改、一起验，避免半破坏态进 main。
- fixture 映射漏值：映射层用穷尽 switch（C# 用枚举 switch，漏 case 编译/测试报错）；语义核对兜底。
- 模块无环：ErrandStore 不依赖 FFI；类型化在 FFI 层与 ErrandCoreStore 适配器，DTO 对齐但不塌缩。
- core 免 UniFFI 分层不反转：枚举镜像/derive 留在 ffi crate。
- 大 diff 难审：分阶段（2 可再拆 2a/2b），每阶段独立 revert-check＋合并门。
- 显示器/Retina：look 测试已修（N54），醒屏/锁屏都绿；caffeinate 配方照旧。
- 负载偶发：合并检查走串行（SWIFT_TEST_SERIAL=1）拿稳定基准；并行默认已由 N54 坐实。

## 验证（每阶段）

- `scripts/swift-test.sh` 连跑两遍绿（报告跳过；行高/动画至少一遍真跑）；必要时 SWIFT_TEST_SERIAL=1 逐用例。
- `cd core && cargo test --no-fail-fast`、clippy -D warnings、fmt --check。
- `scripts/csharp-binding-smoke.sh`、ContractFixtureTests、`scripts/app-smoke.sh` 绿。
- 破坏性阶段：fixture 语义一致性核对证据＋revert-check。
- 每阶段中文 REPORT（apps/macos/ 或 docs/），提交前缀按阶段（N56/N57/…），分步提交，不 push/merge，coordinator 合并。

## 执行节奏

N55 落地 → Stage 1（增量）→ Stage 2（入参，可拆 2a/2b）→ Stage 3（输出）→ Stage 4（view-refresh+派生+view-key）。
每阶段一个 worker、从当时 main 起步、TDD、合并前过检查。后续阶段计划在前序落地后细化（小步快跑）。
WinUI 重建排在 Stage 4 之后，消费干净类型化契约。