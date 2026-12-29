# FFI 契约彻底类型化重构 — 主计划

**Goal:** 把 FFI 契约里所有封闭集合的字符串字段类型化为 UniFFI 枚举，消 Swift 重复业务数学，派生 to_command，
最终让 Swift 与 C#（及后续 WinUI）消费干净、穷尽、无静默兜底的类型化契约。

**Architecture:** 分阶段、小步快跑。每阶段一个 worker、从当时 main 起步、TDD、coordinator 合并前过检查。
增量阶段先行（forecast），破坏性阶段 Swift+C# 同步改＋fixture 映射层＋语义一致性核对。errand-core 保持免 UniFFI，
转换层留在 ffi crate；ErrandStore/ErrandCommands/UI 模块保持免 FFI 分层。

**Spec:** /tmp/mspec/ffi-typed-design.md（最终状态、边界、风险、fixture 策略）。

**Tech Stack:** Rust（errand-core / errand-ffi UniFFI）、Swift（ErrandCoreStore 适配器 / ErrandStore 契约）、
C#（uniffi-bindgen-cs 生成绑定 + 测试）。

## Global Constraints
- 不削弱断言、不删测试、不把失败改跳过；产品行为零变化（语义一致）。
- 模块无环＋免 FFI 分层：ErrandStore/ErrandCommands/ErrandList/ErrandSidebar/ErrandPlatform/ErrandQuickFind 不依赖 FFI 模块。
- error code / 日期 / 时间 / undo-redo label 保留 String（刻意，见设计边界）。
- 每阶段：cargo test --no-fail-fast + clippy -D warnings + fmt；swift-test 两遍绿；csharp-binding-smoke + ContractFixtureTests + app-smoke。
- 破坏性阶段附 fixture 语义一致性核对＋revert-check。提交前缀按阶段，不 push/merge，coordinator 合并。

## Review Focus（最可能咬人的五类）
1. 类型化后某 fixture 命令/查询语义漂移（映射漏值或枚举顺序错）→ 每破坏性阶段 fixture 逐条语义核对。
2. Swift 输出解码删 switch 后，某 record 字段映射错（kind/status/bucket）→ Swift 测试逐字段对 core。
3. forecast 数学移进 core 后 lead-day/deadline 与旧 Swift 结果不一致 → revert-check 对照。
4. FfiChange.views 类型化后 C# CallbackTests 精确 view 集断言失配 → 同步更新＋核对扇出规则。
5. 派生 to_command 后漏一个命令变体或 Command::id 多对一映射错 → 穷尽 match＋命令 ID 全集核对。

## 阶段任务

### Stage 0 — N55（在跑）
Swift-only：ProjectSummary.progress（已提交 1ccb39d）；CommandCatalog 一致性测试扩九字段（B 方案，保留 JSON＋零依赖分层）。
spec: /tmp/mspec/n55.md。落地后大重构从其后 main 起步。

### Stage 1 — N56：forecast 行合成移进 core（增量、独立）
spec: /tmp/mspec/n56-stage1.md。
Interfaces produced: `Core::item_or_forecast(id) -> Option<ItemRow>`；FFI `ErrandCore.item_or_forecast(id)`（增量）；
core `forecast_row(template_id, key)` helper（forecast_rows 共用）。
Files: core repeat.rs/lib.rs、ffi/lib.rs（增量）、CoreTaskStore.swift row(of:)。
依赖：无（独立增量）。先于破坏性阶段，降风险。

### Stage 2 — N57：命令入参＋方法参数类型化（破坏性，可拆 2a/2b）
Interfaces: FfiCommand payload 参数→枚举（CreateTarget/WhenInput/DayStep/ListTarget/OrderList/Nudge/Remaining/ItemStatus）；
方法参数→枚举（SearchScope/LogMode/SystemEvent/CandidateMode/PasteTarget）；to_command 字符串解析→枚举映射。
Files: ffi/lib.rs（大）、core（暴露枚举）、Swift CoreTaskStore+Entry/Organize/Find/Reminders、C# ContractFixtureTests 驱动＋DomainTests＋BindingSmoke。
fixture：JSON 不动，C# 驱动加字符串→枚举映射层；语义逐条核对。
依赖：Stage 1 落地后从 main 起步。使 Stage 4 的 to_command 派生可行。
细化：前序落地后写 n57 spec（2a FfiCommand 参数 / 2b 方法参数）。

### Stage 3 — N58：输出 record 字段类型化（破坏性）
Interfaces: FfiItemRow/FfiItemInfo/FfiTodoRow/FfiSearchHit kind/status/bucket/repeat→枚举；FfiSection→SectionKind payload 枚举；
RepeatMode/RepeatState；SnapshotKind；ParsedWhen/CandidateLabel/OffsetUnit；UrlOutcome；Group/Scope/Milestone；FindKind/FindStart/FindSort。
core 侧 String（ItemRow.kind 等）一并类型化。
Files: ffi/lib.rs、core domain.rs/lib.rs、Swift CoreTaskStore.swift 解码＋Model.swift DTO、C# DomainTests。
依赖：Stage 2 落地。细化：前序落地后写 n58 spec。

### Stage 4 — N59：view-refresh 移进 core + FfiChange 类型化 + 派生 to_command + view-key 收敛
Interfaces: core views::affected 纳入扇出规则；FfiChange.views/lists→ViewKey/ListKey payload 枚举；
to_command 派生/codegen（FfiCommand≈Command）；ViewID 语法收敛。
Files: core views.rs/lib.rs、ffi/lib.rs、Swift CoreTaskStore.swift deliver()＋Model.swift ViewID、C# CallbackTests。
依赖：Stage 2（派生）＋Stage 3。view-key 收敛确认干净才做，否则保留 String 并报告。
细化：前序落地后写 n59 spec。

## 执行节奏
N55 落地 → N56（Stage 1）→ N57（Stage 2，可拆）→ N58（Stage 3）→ N59（Stage 4）。
每阶段合并前过检查（串行 swift-test 基准）。WinUI 重建排 Stage 4 后，消费类型化契约。
后续阶段 spec 在前序落地后细化（小步快跑，避免过早写死接口）。