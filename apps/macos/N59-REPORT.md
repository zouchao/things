# N59 / Stage 4a：view-refresh 扇出移进 core ＋ FfiChange 类型化

Base：main `1c4c5ab`（N58 已落地）。分支 `w-n59`，两步提交，不 push/merge。
硬验收：**产品行为零变化**——deliver 产出的 ViewID 集合、通知的 views/lists 字符串投影、
契约轨迹全部与类型化前逐元素/逐字节相同；`derived` 只是新增的信息通道。

## 1. 改了什么

### Task 1（commit `2f6eba2`）：核心拥有扇出规则
- `core/errand-core/src/lib.rs`：新增纯 Rust 枚举 `DerivedView{Repeating,Tomorrow,AllProjects}`
  （放在 `View` 后面，**不带 uniffi derive**，核心保持免 UniFFI），`as_str()` 分别是
  `"repeating"`/`"tomorrow"`/`"all_projects"`，与 `views::is_special_list` 认的特殊列表键一致。
- `core/errand-core/src/views.rs`：`pub(crate) fn derived(views: &[View], lists: &[ListKey]) -> Vec<DerivedView>`
  纯函数，放在 `affected` 旁边。
- `ChangeSet::derived()` 访问器调它。**ChangeSet 字段一个没加没改**：5 个构造点
  （lib.rs 的 unchanged/execute/restore/import、day_clock.rs 跨日）与 `Default`、既有测试零涟漪，
  普通命令（ops.rs）、撤销/重做（store.rs）、恢复、导入、跨日五条通知路径自动全覆盖。
- **View 枚举没有扩**：`View::ALL`、`view_rank`、侧边栏、契约样例都没动。

### Task 2（本次提交）：FfiChange 类型化，Swift＋C# 同一提交块同步
- `core/errand-ffi/src/lib.rs`：三个镜像枚举 `FfiView`（7）、`FfiListKey`（payload）、`FfiDerivedView`（3），
  三个穷尽 `From`，`FfiChange.views: Vec<FfiView>`、`lists: Vec<FfiListKey>`、**新增 `derived: Vec<FfiDerivedView>`**。
- `apps/macos/Sources/ErrandCoreStore/CoreTaskStore.swift`：`deliver()` 里
  `compactMap(ViewID.init(key:))` 与两条扇出 `if` **删掉**，改成三个穷尽 switch 适配器
  （`systemView`/`listView`/`derivedView`，放在 N58 的「FFI 枚举 → DTO」约定块里）＋
  `views.formUnion(change.derived.map(Self.derivedView))`。StoreChange/ViewID DTO 一个字没改。
- C# 测试层：`TypedOutputs` 加 `Spelling(FfiView)`、`Key(FfiListKey)`、`Spelling(FfiDerivedView)`；
  断言改类型化枚举；轨迹与 fixture 比对处加「枚举 → 原字符串」投影。
- Rust FFI 测试：`ffi_domain.rs`/`ffi_surface.rs` 的字符串断言改枚举（顺手把 restore 的
  `views.len() == 7` 加强成逐个变体按序相等）。

## 2. 新枚举清单

| 层 | 枚举 | 变体 | 备注 |
|---|---|---|---|
| core | `DerivedView` | Repeating / Tomorrow / AllProjects | 纯 Rust，无 uniffi derive；固定顺序 |
| ffi | `FfiView` | Inbox / Today / Upcoming / Anytime / Someday / Logbook / Trash | 镜像 `View`，C-style |
| ffi | `FfiListKey` | Area{id} / Project{id} / Heading{id} | payload；**用命名字段**，见 §7 |
| ffi | `FfiDerivedView` | Repeating / Tomorrow / AllProjects | 镜像 `DerivedView`，C-style |

## 3. 扇出规则怎么逐字搬的

旧 Swift（CoreTaskStore.swift:601–613）：

```swift
var views = Set(change.views.compactMap(ViewID.init(key:)))
views.formUnion(change.lists.compactMap(ViewID.init(key:)))
if views.contains(.upcoming) { views.formUnion([.repeating, .tomorrow]) }
if views.contains(where: { .project / .area }) { views.insert(.allProjects) }
```

新 core（views.rs `derived`）：

```rust
if views.contains(&View::Upcoming) { out.push(Repeating); out.push(Tomorrow); }
if lists.iter().any(|l| matches!(l, ListKey::Project(_) | ListKey::Area(_))) { out.push(AllProjects); }
```

- 规则 1 的输入是**系统视图**里的 upcoming，规则 2 的输入是**容器列表**里的 project/area，
  与旧算法「views 集合并了 lists 之后再判断」等价：旧算法里 `.project`/`.area` 只可能来自 lists，
  `.upcoming` 只可能来自 views（`ViewID.init(key:)` 对 `"upcoming"` 给系统视图，容器键一律带前缀）。
- **heading 负例**：`ListKey::Heading` 不触发 AllProjects。core 纯规则测试
  `heading_lists_derive_nothing`（含「只有 heading」和「anytime＋heading」两例）钉住。
- 顺序固定 Repeating→Tomorrow→AllProjects；重复容器只加一次（`both_rules_fire_in_a_fixed_order`）。
- 空 change、其余六个系统视图 ⇒ `[]`。

**一个真实路径上的发现**：不存在「只通知分组标题」的提交。分组标题长在项目页里，
改名/拖动都会连它所在的项目一起通知（`change.lists == [Project(p), Heading(h)]`），
所以真实路径上 AllProjects 总是项目带出来的，不是标题。原来想写的「heading-only 真实负例」
不成立，改成 `heading_changes_ride_with_their_project` 记录这个事实，纯规则负例留在 core。

## 4. deliver 前后 ViewID 集合一致性证据（revert-check）

`apps/macos/Tests/ErrandCoreStoreTests/ChangeFanoutTests.swift`（新，8 个用例）：
把**类型化前的 deliver 算法原样拷进测试**（`legacyViews`：字符串键 → `ViewID.init(key:)` ＋两个 if），
把新绑定的 `FfiView`/`FfiListKey`/`FfiDerivedView` 用测试里**独立写一遍**的拼写投影回字符串，
再逐元素对照 `StoreChange.views`；同时核对 `derived` 恰好等于「旧算法比 views∪lists 多出来的那几个」。

覆盖：收件箱内关闭、upcoming（setWhen 到未来某天）、project（建项目＋移任务进项目）、
area（建领域＋领域下建项目＋领域改名）、heading（改名，连项目）、restore（磁盘库快照恢复）、
跨日（advance）、undo＋redo。8 个用例全绿。

core 侧另有 revert-check：`derived_views.rs` 里 `legacy_swift(&ChangeSet)` 是旧规则的原样搬运，
restore/import±项目/undo/redo/跨日/8 个普通命令的通知都逐条对照（14 个用例）。
ffi 侧 `ffi_typed_change.rs` 的 `the_typed_change_projects_back_to_the_core_change`：
同一串命令在 `errand_ffi::ErrandCore` 与 `errand_core::Core` 上各跑一遍，
views/lists/derived 的字符串投影逐条相同（项目 ID 两边不同名，换成同一占位符后逐字节比）。

## 5. 轨迹逐字节不变

```
scripts/contract-trace.sh /tmp/n59-trace-before   # 在 1c4c5ab 上、类型化前抓
scripts/contract-trace.sh /tmp/n59-trace-after    # 类型化后抓
diff -r /tmp/n59-trace-before /tmp/n59-trace-after   # 无输出
```

- 30 个 fixture / 30 个 `.trace` 文件 / **2168 行**，两边一致，`diff -r` 空。
- Note()（cs 317/393）把 `FfiView`/`FfiListKey` 投影回 `"inbox"`、`"project:<id>"`…；
  **derived 不写进轨迹**（before 轨迹没有它）。
- fixture 期望比对（cs 406/408）同样先投影再比；fixture JSON 一个字没改。
- Swift fixture 孪生 `ContractFixtureTests.checkChanges` 263–264 也加了同样的投影。

## 6. 变异证据（5 个，全部先红后还原绿）

| # | 变异 | 结果 |
|---|---|---|
| 1 | core `derived` 漏掉 `Tomorrow` | derived_views 6 红（upcoming/顺序/undo+redo/跨日/restore/普通命令） |
| 2 | core `derived` 让 `Heading` 也触发 AllProjects | `heading_lists_derive_nothing`＋`ordinary_commands_match_the_old_rule` 2 红 |
| 3 | ffi `From<&ListKey>` 把 Project 映射成 Area | Rust 4 红（ffi_domain 1＋ffi_typed_change 3）；C# 13 红 / 94（ChangeCarriesLists、新 derived 用例、11 个 fixture 重放） |
| 4 | Swift deliver 删掉 `formUnion(change.derived…)` | ChangeFanoutTests 8 个用例 30 处断言红，**既有** CoreTaskStoreTests:102（restore 全视图）也红 |
| 5 | Swift `systemView` 把 `.upcoming` 映射成 `.today` | ChangeFanoutTests 7 红 |

每个变异跑完立刻还原文件并复跑：core `cargo test --no-fail-fast` 全绿（71 个 test result ok，0 failed），
Swift 过滤跑 8＋16 用例 0 失败，C# 94 全过。cargo 一律带 `--no-fail-fast`。

## 7. 与任务书的两处出入（都不改产品行为）

1. **`list_key_str` 删了**。任务书说它「list_page/order_group 还在用，N60 才收」，
   实际核实：在 errand-ffi 里它**只有 `FfiChange::from` 一个调用者**（list_page/order_group 用的是
   反方向的解析器 `list_key`，那个留着）。类型化后它成了死代码，clippy `-D warnings` 直接报
   `function is never used`，按硬约束「删改动产生的死代码」删除。`list_key`、`unknown` helper 都留着。
2. **`FfiListKey` 用命名 payload 字段** `Area{id: String}` 而不是元组 `Area(String)`：
   crate 里既有的 payload 枚举（FfiSectionKind/FfiUrlOutcome/FfiParsedWhen…）全是命名字段，
   C# 生成器据此给出 `v.Id`。元组变体也能过 Swift bindgen，但 C# 属性名不好控。
   代价：Swift 构造要写 `.project(id: p)`（模式匹配 `case .project(let id)` 不变）。

另外两处是我最初写测试时的预期写错、按真实行为改正（不是产品变化）：
收件箱内 complete 只通知 `[inbox]`（不含 logbook）；移进分组标题只通知 `[project, heading]`（不含 area）。

## 8. C#/Swift 断言改动清单

**Swift**
- `Sources/ErrandCoreStore/CoreTaskStore.swift`：deliver 改穷尽映射（删两条 if ＋ compactMap）；
  新增 `systemView`/`listView`/`derivedView` 三个适配器。
- `Tests/ErrandCoreTests/ContractFixtureTests.swift`：checkChanges 的 views/lists 比对加投影；
  新增 `spelling(FfiView)`/`spelling(FfiListKey)`；371 手工构造补 `derived: []`。
- `Tests/ErrandCoreStoreTests/ChangeFanoutTests.swift`：新增 8 个 revert-check 用例。
- StoreChange DTO、ViewID、`ViewID.init(key:)` 的其他 13 个消费点（counts/SavedWindow/dayPage/showView/intents）没动。

**C#**（断言强度只增不减）
- `CallbackTests.cs:23`：`Assert.Equal(["inbox"], c.Views)` → `Assert.Equal([FfiView.Inbox], c.Views)`，
  并加 `Assert.Empty(c.Derived)`。
- `DomainTests.cs:181/182`：`[$"project:{p}"]` → `[new FfiListKey.Project(p)]`；
  `Contains("inbox")` → `Contains(FfiView.Inbox)`；加 `Derived == [AllProjects]`。
- `DomainTests.cs:240`：`Contains("logbook")` → `Contains(FfiView.Logbook)`。
- `DomainTests.cs` 新增 `ChangeCarriesTheDerivedViewsTheCoreFannedOut`：C# 现在也拿得到扇出结果。
- `ContractFixtureTests.cs:317/393`（轨迹）、`406/408`（期望比对）加投影；`447` 手工构造补第五个参数。
- `TypedOutputs.cs`：三个新投影（payload 的 `Key` 兜底报变体名，由反射表守卫）。
- `TypedOutputMappingTests.cs`：`EveryViewVariantIsInTheSpellingTable`（7）、
  `EveryDerivedViewVariantIsInTheSpellingTable`（3）——C-style CS8509 WarningsAsErrors ＋ 表覆盖守卫。
- `TypedOutputPayloadTests.cs`：`EveryListKeyVariantIsInTheKeyTable`——反射核对三个 payload 变体都在表里。

**Rust**
- `ffi_domain.rs`/`ffi_surface.rs` 字符串断言改枚举；restore 的视图断言从「7 个」加强成逐个按序相等＋derived。
- 新增 `core/errand-core/tests/derived_views.rs`（14）、`core/errand-ffi/tests/ffi_typed_change.rs`（5）、
  views.rs 内 `derived_keys_are_special_list_keys`（1，钉住 as_str 与 `is_special_list` 一致）。

## 9. 验证

- `cd core && cargo test --no-fail-fast`：全绿（71 个 test result ok，0 failed）；
  `cargo clippy --all-targets -- -D warnings` 干净；`cargo fmt --check` 干净。
- `scripts/csharp-binding-smoke.sh`：**94 全过**（N58 是 90，本轮 +4：两个 C-style 表守卫、
  一个 payload 表守卫、一个 derived 扇出用例）。ContractFixtureTests 30 个 fixture 全过。
- `scripts/app-smoke.sh`：ok（临时目录＋ERRAND_DATA_DIR，`open -g -n`，没碰真实库/偏好）。
- **Swift 串行**：`SWIFT_TEST_SERIAL=1 SWIFT_TEST_TIMEOUT=900 scripts/swift-test.sh` 一趟完整跑，
  **1841 passed / 91 skipped / 0 failed**。跳过分布：ErrandAppTests 81＋ErrandListTests 9＋ErrandPlatformTests 1
  ＝91，正是**锁屏**预期值。跑时探针 `/tmp/lockcheck2` 输出 `dict_locked=1 asleep=1`（跑前跑后各一次，都是锁屏）。
  行高/动画/Retina look 用例本轮锁屏自跳过，**留待安装批次醒屏真跑**。
- **Swift 并行**：默认 `scripts/swift-test.sh` 再跑一遍，1917 个用例 ＋ SERIAL_ONLY 的 15 个，
  0 失败（日志里 7 处 "Failed" 全是用例名，不是失败）。并行日志不报跳过，跳过数只按串行那趟算。

## 10. 留给 coordinator 的范围问题

- 没有需要新决策的范围问题。N60（Stage 4b）该收的本轮一律没碰：
  `to_command` 派生/codegen、`view()`/`list_page()`/`order_group` 的键参数类型化
  （ffi/lib.rs 里 `unknown("view", …)` 两处仍在）、`ViewID.description/init(key:)` 收敛、
  `FfiDayPage.view`、SavedWindow/counts/showView 的 String 视图键、`unknown` helper。
- 唯一需要知会的是 §7.1：`list_key_str` 已按死代码删除，N60 不用再收它。
