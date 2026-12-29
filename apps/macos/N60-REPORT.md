# N60 / Stage 4b：FFI 视图键入参类型化（删尽 unknown 兜底）

Base：main `77a2db2`（N59 已落地）。分支 `w-n60`，分步提交，不 push/merge。
硬验收：**产品行为零变化**——合法输入结果相同、非法输入错误码相同；
契约轨迹 2168 行逐字节不变；`unknown` / `view_key` / `list_key` 三个字符串解析 helper 全删。

## 1. 四个边界的改动清单

| 方法/字段 | 类型化前 | 类型化后 | 删掉的兜底 |
|---|---|---|---|
| `ErrandCore::query` | `view: String` → `View::parse` 失败 `invalid_argument` | `view: FfiView`（N59 已有的 7 变体） | `View::parse(&view).ok_or_else(…unknown view…)` 整条 |
| `ErrandCore::view` | `key: String` → `view_key(&key)?` | `key: FfiViewKey`（新，镜像 `ViewKey`） | `view_key` 里的 `unknown("view", s)` |
| `ErrandCore::list_page` | `key: String` → 手写前缀解析＋`view_key` | `key: FfiPageKey`（新，镜像 `PageKey` 八变体） | `Some("") => unknown("view", …)`（空 tag）＋内层 `view_key` |
| `FfiOrderList.AnytimeGroup/SomedayGroup` | `group: Option<String>` → `order_group` | `group: Option<FfiListKey>`（N59 已有） | `order_group` 里的 `unknown("ordered list group", …)` |

转换层（都在 ffi crate，core 一个字没改、仍免 UniFFI）：

- `From<FfiView> for View`（7 变体穷尽）
- `TryFrom<FfiListKey> for ListKey`（3 变体穷尽，空 ID 校验）
- `TryFrom<FfiViewKey> for ViewKey`（2 变体穷尽，容器那条委托上一条）
- `TryFrom<FfiPageKey> for PageKey`（8 变体穷尽，空 tag ID 校验）
- `order_group(Option<FfiListKey>)`：先 `ListKey::try_from`（空 ID），再对**核心** `ListKey` 穷尽 match，
  `Heading` 显式拒（核心也不接受分组标题当分组）。核心加变体这里编译报错。

## 2. 新枚举

| 枚举 | 变体 | 镜像 |
|---|---|---|
| `FfiViewKey` | `System{view: FfiView}` / `List{key: FfiListKey}` | `ViewKey{System(View), List(ListKey)}`（domain.rs:232） |
| `FfiPageKey` | `View{key}` / `Tag{id}` / `Deadlines` / `Tomorrow` / `On{date}` / `Notes` / `LoggedProjects` / `Items{ids}` | `PageKey`（domain.rs:471–487） |

两个都是 payload 枚举、命名字段（沿用 crate 既有约定，C# 生成器据此给 `v.Key` / `v.Ids`）。
`FfiViewKey` **不摊平成 10 个变体**：那样会把「7 系统＋3 容器」的清单抄第三遍，
而 `FfiView`/`FfiListKey` 已经各有一份；嵌套让 `From` 逐层复用，核心加一个系统视图只改一处。

**一处皱褶（生成器）**：payload 字段名和变体名同名时，uniffi-bindgen-cs 会把属性改名避让——
最初写的 `List { list: FfiListKey }` 生成出 `FfiViewKey.List(FfiListKey ListValue)`，
`v.List` 在 C# 里解析成类型而不是属性（CS0572/CS0119，编译直接红）。
改成 `List { key: FfiListKey }` 后属性是 `Key`，与 `FfiPageKey.View{key}` 一致，两端都干净。

## 3. 删掉的兜底（调用点归零证据）

```
$ grep -rn 'fn unknown\|fn view_key\|fn list_key\|unknown(\|view_key(\|list_key(' core/errand-ffi/src/
core/errand-ffi/src/lib.rs:2627:/// 排序列表：穷尽映射，没有「不认识的值」这条路（N60 删掉了最后一个 `unknown()`）。
core/errand-ffi/src/lib.rs:2920:/// 四个筛选都是穷尽映射，没有「不认识的值」这条路（N58 删掉了原来的四个 `unknown()`）。
```

只剩两条**注释**，零函数定义、零调用。删除前的调用点：

| helper | 删除前调用点 | 现在 |
|---|---|---|
| `unknown(what, value)` | `view_key`（1）、`list_page` 空 tag（1）、`order_group`（1） | 三个调用点全部随解析器删除 |
| `view_key(s)` | `view()`（1）、`list_page()` 内层（1） | 两处都改 `key.try_into()?` |
| `list_key(s)` | `view_key`（1）、`order_group`（1） | 两处都不再解析字符串 |

`invalid_argument` 保留（空 ID、分组标题、以及 N57 起就有的其它合法输入校验都在用）。
`list_key_str` N59 已删，本轮无需再收。

## 4. 空 ID / 错误路径前后对照

用一次性探针在**同一套 fixture**上跑四个边界的 101 个输入（含 7 个合法系统视图、
三种容器、空 ID、`project::`、坏日期、空 items、分组标题当组…），
记录错误码与文案；类型化后用等价类型化输入再跑一遍，UUID 归一化后逐条对照：

- **错误码变化：0 条。**
- 仍可表示的 39 条：码逐条相同（其中 15 条文案改写，见下表）。
- 类型里已写不出来的 62 条：原本全是 `invalid_argument`，现在编译期就写不出来。

| 边界 | 输入（旧拼写） | 前码 | 后码 | 前文案 | 后文案 |
|---|---|---|---|---|---|
| `view` | `project:<id>` | ok | ok | （成功） | （成功） |
| `view` | `area:<id>` | ok | ok | （成功） | （成功） |
| `view` | `heading:<id>` | ok | ok | （成功） | （成功） |
| `view` | `project:` | invalid_argument | invalid_argument | `unknown view project:` | `empty project id` |
| `view` | `area:` | invalid_argument | invalid_argument | `unknown view area:` | `empty area id` |
| `view` | `heading:` | invalid_argument | invalid_argument | `unknown view heading:` | `empty heading id` |
| `view` | `project::` | not_found | not_found | `item not found: :` | `item not found: :` |
| `list_page` | `project:<id>` | ok | ok | （成功） | （成功） |
| `list_page` | `area:<id>` | ok | ok | （成功） | （成功） |
| `list_page` | `heading:<id>` | ok | ok | （成功） | （成功） |
| `list_page` | `tag:<id>` | ok | ok | （成功） | （成功） |
| `list_page` | `items:<id>` | ok | ok | （成功） | （成功） |
| `list_page` | `deadlines` | ok | ok | （成功） | （成功） |
| `list_page` | `tomorrow` | ok | ok | （成功） | （成功） |
| `list_page` | `day:2026-12-20` | ok | ok | （成功） | （成功） |
| `list_page` | `notes` | ok | ok | （成功） | （成功） |
| `list_page` | `logged_projects` | ok | ok | （成功） | （成功） |
| `list_page` | `project:` | invalid_argument | invalid_argument | `unknown view project:` | `empty project id` |
| `list_page` | `area:` | invalid_argument | invalid_argument | `unknown view area:` | `empty area id` |
| `list_page` | `heading:` | invalid_argument | invalid_argument | `unknown view heading:` | `empty heading id` |
| `list_page` | `tag:` | invalid_argument | invalid_argument | `unknown view tag:` | `empty tag id` |
| `list_page` | `project::` | not_found | not_found | `item not found: :` | `item not found: :` |
| `list_page` | `day:bad` | invalid_argument | invalid_argument | `invalid argument: bad is not a calendar day (YYYY-MM-DD)` | `invalid argument: bad is not a calendar day (YYYY-MM-DD)` |
| `list_page` | `day:` | invalid_argument | invalid_argument | `invalid argument:  is not a calendar day (YYYY-MM-DD)` | `invalid argument:  is not a calendar day (YYYY-MM-DD)` |
| `list_page` | `day:2026-13-01` | invalid_argument | invalid_argument | `invalid argument: 2026-13-01 is not a calendar day (YYYY-MM-DD)` | `invalid argument: 2026-13-01 is not a calendar day (YYYY-MM-DD)` |
| `list_page` | `day:2026-12-1` | invalid_argument | invalid_argument | `invalid argument: 2026-12-1 is not a calendar day (YYYY-MM-DD)` | `invalid argument: 2026-12-1 is not a calendar day (YYYY-MM-DD)` |
| `list_page` | `items:` | ok | ok | （成功） | （成功） |
| `order_anytime` | `area:<id>` | ok | ok | （成功） | （成功） |
| `order_someday` | `area:<id>` | ok | ok | （成功） | （成功） |
| `order_anytime` | `project:<id>` | ok | ok | （成功） | （成功） |
| `order_someday` | `project:<id>` | ok | ok | （成功） | （成功） |
| `order_anytime` | `heading:<id>` | invalid_argument | invalid_argument | `unknown ordered list group heading:<id>` | `a heading is not an ordered list group` |
| `order_someday` | `heading:<id>` | invalid_argument | invalid_argument | `unknown ordered list group heading:<id>` | `a heading is not an ordered list group` |
| `order_anytime` | `area:` | invalid_argument | invalid_argument | `unknown ordered list group area:` | `empty area id` |
| `order_someday` | `area:` | invalid_argument | invalid_argument | `unknown ordered list group area:` | `empty area id` |
| `order_anytime` | `project:` | invalid_argument | invalid_argument | `unknown ordered list group project:` | `empty project id` |
| `order_someday` | `project:` | invalid_argument | invalid_argument | `unknown ordered list group project:` | `empty project id` |
| `order_anytime` | `heading:` | invalid_argument | invalid_argument | `unknown ordered list group heading:` | `empty heading id` |
| `order_someday` | `heading:` | invalid_argument | invalid_argument | `unknown ordered list group heading:` | `empty heading id` |

文案改写但**码不变**的 15 条：空容器/标签 ID 从 `unknown view \`project:\`` 变成 `empty project id`；
分组标题当组从 `unknown ordered list group \`heading:<id>\`` 变成 `a heading is not an ordered list group`。
`FfiError.code` 是界面选文案的稳定 key，message 只进日志——硬约束保的是码，逐条没动。

类型里写不出来的 62 条（按边界）：

- `query`（27 条）：`project:<id>`、`area:<id>`、`heading:<id>`、`tag:<id>`、`items:<id>`、`deadlines`、`tomorrow`、`day:2026-12-20`、`notes`、`logged_projects`、`repeating`、`all_projects`、`jira`、`project:`、`area:`、`heading:`、`tag:`、`:`、`project::`、`(空串)`、`no-such-view`、`TODAY`、`day:bad`、`day:`、`day:2026-13-01`、`day:2026-12-1`、`items:`
- `view`（20 条）：`tag:<id>`、`items:<id>`、`deadlines`、`tomorrow`、`day:2026-12-20`、`notes`、`logged_projects`、`repeating`、`all_projects`、`jira`、`tag:`、`:`、`(空串)`、`no-such-view`、`TODAY`、`day:bad`、`day:`、`day:2026-13-01`、`day:2026-12-1`、`items:`
- `list_page`（7 条）：`repeating`、`all_projects`、`jira`、`:`、`(空串)`、`no-such-view`、`TODAY`
- `order_anytime`（4 条）：`tag:<id>`、`nonsense`、`(空串)`、`:`
- `order_someday`（4 条）：`tag:<id>`、`nonsense`、`(空串)`、`:`

**只有空 ID 被拒**这条边界专门钉住：`project::` 的 ID 是 `":"`（非空），
旧解析器接受、核心随后报 `not_found`；类型化后 `FfiListKey.Project{id: ":"}` 一样接受、一样 `not_found`。
`ffi_typed_view_keys::a_non_empty_odd_id_is_still_accepted` 用 `":"` / `"a:b"` / `" "` / `"0"` 四个 ID 对照。

**坏日期不在 FFI 校验**：`On{date}` 仍是 String，`"bad"` / `""` / `"2026-13-01"` / `"2026-12-1"`
原样交给核心 `parse_day`，前后都是 `invalid_argument`（`list_page_passes_a_bad_day_through_to_the_core`）。

**`items:` 空段**：旧解析 `a,,b` → `[a,b]`。类型化后直接收数组，空串是个不存在的 ID，
核心 `load_ids` 照样跳过，行完全一样——`an_empty_member_id_changes_nothing` 用
`[inbox, heading]` vs `[inbox, "", heading]` 对照，并钉住 `[]` / `[""]` / `["",""]` 都给一个空分组。
Swift `ViewID.items` 本就不含空段（`init(key:)` 过滤），C# 驱动保留过滤（见 §7）。

## 5. 不可达 case 怎么表达

三个 Swift 适配器都是**对 ViewID 全部 20 个 case 的穷尽 switch**（加 case 就编译报错），
各自的可达集合不同，不可达的 case **显式 throw**，不静默兜底、不假装成功：

| 适配器 | 可达 | 显式拒绝 |
|---|---|---|
| `viewKey(_:)` | inbox/today/upcoming/anytime/someday/logbook/trash/project/area/heading（10） | tag/repeating/deadlines/allProjects/loggedProjects/tomorrow/day/notes/items/jira（10） |
| `pageKey(_:)` | 上面 10 个＋tag/deadlines/tomorrow/day/notes/loggedProjects/items（17） | repeating/allProjects/jira（3） |
| `orderGroup(_:id:)` | `ContainerKind` 只有 area/project，两个都可达 | 无 |

抛的是 `StoreError.invalid(...)`，它的 code 就是 `invalid_argument`——
和类型化前把那个字符串交给核心、核心回 `unknown view` 的码**一样**。
不可达只是「今天的调用图里走不到」：`query()` 里 tag/deadlines/tomorrow/day/notes/loggedProjects/items
在第 68–70 行转 `page()`，repeating/allProjects 在 73–81 行用专用查询，jira 由 `loadPage` 短路；
`page()` 里 repeating/allProjects 在上一行短路。真有人直接调 `query(.jira)`，
前后都拿到 `invalid_argument`（文案不同，同 §4 口径）。
`ViewKeyEncodingTests` 的 `testViewKeyRejectsTheViewsThatNeverReachIt` /
`testPageKeyRejectsRepeatingAllProjectsAndJira` 逐个断言这个码。

**「明天」的映射刻意不按任务书写**：任务书建议 `tomorrow → On(date)`，
但核心 `PageKey::Tomorrow` 是 `day_rows(today.add_days(1))`、`PageKey::On` 是 `day_rows(parse_day(date))`。
映射成 `On` 要在 Swift 侧先读 `today` 再算明天，多一次时钟读取、跨零点时和核心可能不一致。
所以 `.tomorrow → .tomorrow`（原样），`.day(d) → .on(date: d.description)`。
`testTomorrowStaysTheCoresTomorrowRatherThanAFixedDay` 钉住。

## 6. 保留 String 的键（本轮不动，按范围决定）

| 位置 | 为什么保留 |
|---|---|
| `FfiViewCount.view`（侧边栏计数） | 输出 record；Swift 用 `ViewID(key:)` 解，13 个消费点之一 |
| `FfiWindowState.view` / `SavedWindow` | **库里持久化的字符串**，跨版本 |
| `FfiDayPage.view` | `day_page` 输出，Quick Find 的日期页 |
| `FfiUrlOutcome::ShowView.view` | **URL/IPC wire**，N58 已钉字节 |
| intents / widgets 的外部字符串 | 跨进程（AppIntents、WidgetKit URL） |
| `ViewID.description` / `init(key:)` | 上面这些＋l10n key（`view.\(...)`）还在用，共 13 个消费点 |
| `On{date}` / `FfiOrderList.On{date}` | 日期 `YYYY-MM-DD` 刻意 String |
| core `Core::ids_in` 的字符串视图键 | 拷贝为 JSON / URL 的内部路径，不经 FFI 入参 |

核实过没有「顺手类型化明显更干净」的候选：这些都跨进程或落库，收益低风险高。**没有要 coordinator 定的范围问题。**

## 7. 两端同步

**Swift**（`Sources/ErrandCoreStore/`）
- `CoreTaskStore.swift:83` `core.view(key: view.description)` → `core.view(key: Self.viewKey(view))`
- `CoreTaskStore+Organize.swift:155` `core.listPage(key: view.description, …)` → `Self.pageKey(view)`
- `CoreTaskStore.swift:219` `kind == .area ? "area:\(id)" : "project:\(id)"` → `Self.orderGroup(kind, id: id)`
- 三个适配器放在 N57 的「DTO → FFI 枚举」约定块里，ViewID / StoreChange DTO 一个字没改。
- 其余消费点同步：`ContractFixtureTests.swift`（驱动加 `systemView`/`listKey`/`viewKey`/`pageKey` 映射层，
  认不出的写法抛，不兜底）、`ReadOnlyOpenTests`、`QuickAddPanelControllerTests`、
  `BindingSmoke/main.swift`、`ErrandSpike/main.swift`。**fixture JSON 一个字没改。**
- **一个真实踩到的坑（已修，值得记）**：`viewKey` 最初写成
  `if let system = try? systemView(s) { … }`（照搬旧 `View::parse(...).or_else(...)` 的形状）。
  但驱动里的 `unknown()` **会当场 `XCTFail`**，再返回 error——`try?` 吞得掉 error，
  吞不掉已经记下的失败。结果每个容器键都留一条假失败：并行那趟 27 条
  `unknown view \`project:<id>\``。改成先按七个拼写分流、再调对应的映射（和 C# 版同形），
  契约重放恢复绿。这也说明「类型化前后行为一致」不能只看 error 有没有被吞，得看整趟测试。

**C#**（`apps/windows/`）
- `TypedInputs.cs` 加 `View` / `ListKey` / `ViewKey` / `PageKey` 四个映射；`OrderList` 的组改 `FfiListKey?`。
  `ListKey` 复用既有 `Container`（空 ID 照旧拒）；`PageKey` 保留 `items:` 的空段过滤（驱动的等价语义）。
- `ContractFixtureTests.cs`：query/view/list_page 三处走映射层；`list_page` 的 `ids` 直接构
  `FfiPageKey.Items`，不再拼 `"items:" + join`。
- `DomainTests` / `CallbackTests` / `DisposalTests` / `BindingSmoke/Program.cs` 的键改类型化。
- `ErrorTests.UnknownViewIsInvalidArgument` → `AnEmptyContainerIdIsInvalidArgument`（见 §8）。
- 守卫（`TypedInputMappingTests.cs`）：`Spelling(FfiView)` 无 default（CS8509 当错误）；
  三个 payload 枚举的拼写表＋反射覆盖（`Covered(ListKeys/ViewKeys/PageKeys)`）；
  四个 `Every…RoundTrips`；`EmptyIdsThrowInTheMappingLayer`；`UnknownSpellingsThrow` 加四条。
  **一个 C# 皱褶**：记录类的数组字段按引用相等，`FfiPageKey.Items` 的往返改成逐个比 `Ids`
  内容（比内容而非比引用，不是削弱断言）。

**顺手修的一处既有编译断裂（N58 起就红，不是本轮引入）**：
`apps/macos/BindingSmoke/main.swift` 里 `rows[0].status == "completed"`——
`FfiTodoRow.status` 从 N58 起是 `FfiStatus`，这行在 `77a2db2` 上就编译不过。
`swift test` 不编 BindingSmoke（它由 `scripts/swift-binding-smoke.sh` 单独 `swiftc`），
所以 N58/N59 的验证清单没照到它。本轮既然改了这个文件的 `query` 调用，
把这一行同步成 `== .completed`（断言一字不减），并跑了一趟 swift-binding-smoke。

## 8. obsolete 断言逐条清单（N57/N58 原则）

值本身在类型里写不出来的断言，就地注释说明覆盖搬到哪，或换成仍可表示的等价错误路径。
**没有削弱任何保留下来的断言，没有把失败改跳过。**

| 位置 | 旧断言 | 处理 |
|---|---|---|
| `ffi_view_keys::query_rejects_every_key_that_is_not_a_system_view` | 17 个写法 → invalid_argument | 整个用例删除＋就地注释列出 17 个写法；7 个合法变体的对照在 `ffi_typed_view_keys` |
| `ffi_view_keys::view_rejects_page_only_and_unknown_keys` | 12 个写法 → invalid_argument | 同上（10 个合法键的对照在 `ffi_typed_view_keys`） |
| `ffi_view_keys::list_page_rejects_an_unknown_key` | 6 个写法 → invalid_argument | 同上（8 个变体的对照在 `ffi_typed_view_keys`） |
| `ffi_view_keys::view_rejects_an_empty_container_id` 里的裸 `":"` | invalid_argument | 该条删除＋注释（`FfiViewKey` 没有「只有前缀」这种值）；同用例的空 ID 三条与 `project::`→not_found 保留 |
| `ffi_view_keys::order_group_rejects_…` | `"nonsense"` / 空串 / `tag:<id>` 三条 | 三条删除＋注释；用例改名 `order_group_rejects_a_heading_and_an_empty_id`，保留分组标题＋三种空 ID |
| `ffi_domain::…project/heading…` | `view("nope")` → invalid_argument | 换成仍可表示的 `FfiListKey.Project{id:""}` → invalid_argument；`project:nope` → not_found 原样保留（改类型化写法） |
| `ffi_surface::ffi_errors_carry_code_and_retryable` | `query("nope")` → invalid_argument | 换成 `view(List{Project{id:""}})` → invalid_argument |
| `ffi_typed_inputs::order_list_group_key_still_rejects_a_bad_container` | `"nonsense"` 一条 | 删除＋注释；`heading:<h>` / `area:` / `project:` 三条改类型化后保留，另加 `Heading{id:""}` |
| `ffi_organize::…day pages…` | `"day:"` / `"day:2027-02-29"` | 改成 `On{date:""}` / `On{date:"2027-02-29"}`，断言不变（日期仍是 String） |
| `ErrorTests.UnknownViewIsInvalidArgument`（C#） | `Query("no-such-view")` → invalid_argument | 换成 `View(List{Project("")})` → invalid_argument，用例改名 `AnEmptyContainerIdIsInvalidArgument` |

## 9. 语义核对证据

### 轨迹逐字节不变

```
scripts/contract-trace.sh /tmp/n60-trace-before   # 在 77a2db2 上、类型化前抓
scripts/contract-trace.sh /tmp/n60-trace-after    # 类型化后抓
diff -r /tmp/n60-trace-before /tmp/n60-trace-after   # 无输出
```

30 个 fixture / 30 个 `.trace` / **2168 行**，两边一致，`diff -r` 空。
最终提交上又复跑一趟（`/tmp/n60-trace-final`），`diff -r /tmp/n60-trace-before /tmp/n60-trace-final` 仍然空。
轨迹里的 views/lists 投影是 N59 建的，本轮没动；query/view/list_page 步骤写的是行与分组，不写键，
所以不需要新投影。fixture JSON 一个字没改。

### revert-check（旧解析器原样拷进测试对照）

- **Rust `core/errand-ffi/tests/ffi_typed_view_keys.rs`（新，7 个用例）**：
  把类型化前的 `list_key` / `view_key` / `list_page` 的前缀 match **原样**抄成 `legacy_*`
  （只把 `FfiError` 换成 `String`），逐个变体对照
  `ViewKey::try_from(新枚举) == legacy_view_key(旧拼写)`、
  `PageKey::try_from(新枚举) == legacy_page_key(旧拼写)`、`View::from == View::parse`。
  核心一行没改 ⇒ **键相等就是结果相等**；每个键给什么行由 `ffi_view_keys.rs` 钉着。
  空 ID 的拒绝也对照：旧解析器拒的，新 `TryFrom` 一样拒、码一样。
- **Rust `ffi_typed_revert_check.rs`（既有，19 个用例）**：
  `order_list_group_keys_match_the_legacy_string_parse` 两个库跑同一条 Reorder——
  类型化组 vs `legacy_order_list("anytime:area:<id>")`——比执行后各视图的行。
  本轮把组改成 `FfiListKey`，legacy 那一路一个字没改，仍然全绿。
- **Swift `ViewKeyEncodingTests.swift`（新，6 个用例）**：
  拼写在测试里**独立写一遍**（不复用适配器），`spelling(新枚举) == ViewID.description` 逐字节对照，
  覆盖 view 键 10 个、page 键 19 个（含 `.items([])` / `.items(["only"])`）、组 2 个，
  外加不可达 case 的错误码。


## 10. 变异证据（5 个，全部先红后还原绿）

变异运行器 `/tmp/n60-mut/run.sh`：备份 → 打补丁 → 跑（带超时）→ **无论成败都还原** → 复跑确认绿。
日志在 `/tmp/n60-mut/<名字>.{red,green}.log`。

| # | 变异 | 红 | 还原 |
|---|---|---|---|
| 1 | `TryFrom<FfiPageKey>`：`Tag{id}` 映射成 `View(List(Project(id)))` | **3 个用例红 / 3 个 target**：`ffi_view_keys::list_page_accepts_view_keys_and_page_keys`、`ffi_typed_view_keys::every_page_key_variant_maps_to_the_core_key_the_spelling_parsed_to`、`ffi_organize::tags_states_and_list_page_filter` | 73 个 test result ok，0 failed |
| 2 | `TryFrom<FfiListKey>`：`Project{id}` 映射成 `ListKey::Area` | **12 个用例红 / 6 个 target**（含 `order_group_accepts_an_area_or_a_project`、`order_list_group_keys_match_the_legacy_string_parse`、两个 revert-check 表、`ffi_domain` 的容器页） | 73 ok，0 failed |
| 3 | `container_id` 去掉空 ID 校验（直接 `Ok(id)`） | **9 个用例红 / 5 个 target**：view/list_page/order_group 的空 ID 三条、`page_key_keeps_the_empty_id_rejections`、`an_empty_container_id_is_rejected_exactly_where_the_old_parser_rejected_it`、`ffi_surface::ffi_errors_carry_code_and_retryable`、`ffi_domain::view_returns_sections_and_full_rows` | 73 ok，0 failed |
| 4 | Swift `pageKey`：`.notes` 映射成 `.loggedProjects` | `ViewKeyEncodingTests.testPageKeySpellsExactlyWhatTheCoreUsedToParse` 红（过滤跑 14 个用例 1 失败） | 14 个用例 0 失败 |
| 5 | C# `TypedInputs.PageKey`：`"deadlines"` 映射成 `Tomorrow` | `TypedInputMappingTests.EveryPageKeyVariantRoundTrips` 红（99 中 1 失败） | 99 全过 |

变异 3 特别说明：它证明**保留下来的空 ID 校验真的在承重**——不是「类型化顺手删掉的兜底」，
删了它 9 个用例立刻红，其中 4 个是本轮新写的钉子。

## 11. 验证

- `cd core && cargo test --no-fail-fast`：**73 个 test result ok / 866 个用例 / 0 failed**。
  `cargo clippy --all-targets -- -D warnings` 干净；`cargo fmt --check` 干净。
- `scripts/csharp-binding-smoke.sh`：**99 全过**（N59 是 94，本轮 +5：
  `EveryViewVariantRoundTrips`、`EveryListKeyVariantRoundTrips`、`EveryViewKeyVariantRoundTrips`、
  `EveryPageKeyVariantRoundTrips`、`EmptyIdsThrowInTheMappingLayer`；
  `ErrorTests` 那条是改名不是新增）。ContractFixtureTests 30 个 fixture 全过。
- `scripts/swift-binding-smoke.sh`：ok（顺带修了 §7 末尾那处 N58 起的既有编译断裂）。
- `scripts/app-smoke.sh`：ok（临时目录＋`ERRAND_DATA_DIR`，`open -g -n`，没碰真实库/偏好）。
- **Swift 并行**：`scripts/swift-test.sh` 一趟完整跑，**1923 个用例 ＋ SERIAL_ONLY 的 15 个，0 失败**
  （日志里 5 处 "Failed" 全是用例名，不是失败）。并行日志不报跳过，跳过数只按串行那趟算。
- **Swift 串行**：`SWIFT_TEST_SERIAL=1 SWIFT_TEST_TIMEOUT=900 scripts/swift-test.sh` 一趟完整跑，
  **1847 passed / 91 skipped / 0 failed**（1847＋91＝1938＝并行的 1923＋SERIAL_ONLY 15）。
  跳过分布按日志里 `Test Case '…' skipped` 逐条数：**ErrandAppTests 81 ＋ ErrandListTests 9 ＋
  ErrandPlatformTests 1 ＝ 91**，正是**锁屏**预期值（醒屏是 68）。
  跑前跑后各直接执行一次 `/tmp/lockcheck2`，两次都是 `dict_locked=1 asleep=1`——
  整趟屏幕锁着、显示器睡着。行高/动画/Retina look 用例本轮按 `requireAwakeDisplay` 自跳过，
  **不是假红**，留待安装批次醒屏真跑。跳过数只按这趟串行算，没从并行日志推断。

## 12. 分层与范围核对

```
grep -rn 'uniffi' core/errand-core/src/ core/errand-core/Cargo.toml      # 空
grep -rn 'import ErrandCore' apps/macos/Sources/ErrandStore/             # 空
grep -rln 'FfiViewKey\|FfiPageKey' apps/macos/Sources/                   # 只有 ErrandCoreStore/CoreTaskStore.swift
```

core 仍免 UniFFI；ErrandStore（DTO）仍免 FFI、可 mock；映射只在 ffi crate ＋ ErrandCoreStore 适配器；
ViewID / StoreChange / TaskSection DTO 一个字没改，没有塌缩到 UniFFI 类型。
日期 `YYYY-MM-DD`、时间 `HH:MM`、error code、undo/redo label 仍是 String。
`to_command` 派生/codegen 没碰（N61）；`Command::id` 手写保留；N57 已类型化的入参没动。

## 13. 留给 coordinator

- **没有需要新决策的范围问题。** §6 那些保留 String 的键核实过，都是跨进程或落库，
  没有「类型化明显更干净且涟漪可控」的候选。
- 两处与任务书的出入，都不改产品行为，已在正文说明：
  1. `.tomorrow → FfiPageKey.tomorrow`（不是 `On(date)`），见 §5 末尾。
  2. `FfiViewKey.List` 的 payload 字段叫 `key` 不叫 `list`（C# 生成器会同名避让成 `ListValue`），见 §2。
- 一处既有断裂顺手修好：BindingSmoke 的 `status == "completed"`（N58 起就红），见 §7 末尾。
- 下一步 N61（`to_command` 派生/codegen）不受本轮影响：`FfiOrderList` 的组现在是 `Option<FfiListKey>`，
  与核心 `OrderList::AnytimeGroup(Option<ListKey>)` 形状已经对齐。
