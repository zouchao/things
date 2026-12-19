# C3 报告：组织与搜索（清单、标签、继续搜索、垃圾箱、分组标题、关闭项目询问、Slim Mode、隐藏以后的项）

分支 `w-c3-organize`，**已变基到 main `74cf3b3`**（含 C1 重复任务、C2 录入）。Apple M5 Pro，macOS 27.2.1（arm64），
Swift 6.4.4，cargo 1.97.1（rustup），.NET 11。

提交（每个功能一个，按顺序）：

| 提交 | 内容 |
|---|---|
| `b433654` | 核心：`organize.rs`（清单、标签、分组标题、关闭项目带剩余子项、清空垃圾箱、列表页筛选、隐藏以后的项）、搜索范围与高亮、迁移 `heading_versions` |
| `1753166` | 搜索基准加入领域、分组标题、标签和日志 |
| `cf94b37` | FFI 追加导出；契约样例 `organize.json`；三个重放器；Mac 键位与中英文文案 |
| `84237d0` | Mac 数据源的组织接口；快速查找改由核心提供领域、分组标题、标签（去掉 `StaticQuickFindSources` 占位） |
| `a7628e5` | `DELIVERED_EARLY` 追加 C3 命令；按标签快捷键的路由钩子 |
| `c8e69c1` | Mac 界面：关闭询问框、垃圾箱、列表头部、清单、分组标题操作、标签编辑与标签窗口、Slim Mode、导航弹窗、继续搜索结果页 |
| `4f05065` | 冒烟脚本加入 C3 场景；本报告 |
| `02678c2` | 变基后的修正：Swift 重放器行字典的重复键、冒烟文案 |
| `968522a` | 接上 C1、C2 留的接缝：副本复制标签、模板清单不可勾选、`daybook://add?tags=` 与 CLI `--tags`，删掉测试钩子 |

测试先行：每一步先写测试、跑一次确认失败（编译失败或断言失败），再实现。核心的 `organize.rs`、`search_organize.rs`、
`ffi_organize.rs`、Swift 的 `OrganizeStoreTests`、`OrganizeCommandTests`、`OrganizeListTests`、`TagShortcutRoutingTests`
都是这样写的；实现后暴露的真实问题（已归档分组下的任务漏进项目普通组、撤销通知的 ID 顺序、新建清单项那一格没加进栈）
都在测试失败后修的，修法见各提交。

## 1. 测试汇总

变基到 main `74cf3b3`（C1 + C2）之后重跑：

```
$ cd core && cargo test --no-fail-fast          # cargo 1.97.1
合计 passed 308, failed 0
  C3 新增：organize.rs 28 · search_organize.rs 6 · migrations.rs +1 · ffi_organize.rs 4 · same_input_every_entry +1
  contract_fixtures 1（全部样例，含 organize.json 和追加了标签步骤的 quick_entry.json）
$ cargo clippy --all-targets -- -D warnings     → 无警告
$ cargo fmt --all --check                       → 无差异

$ scripts/build-xcframework.sh && cd apps/macos && swift test
DaybookSidebarTests 19 · DaybookQuickFindTests 16 · DaybookPlatformTests 37 · DaybookListTests 78
DaybookCoreTests 2 · DaybookCoreStoreTests 67 · DaybookCommandsTests 39 · DaybookAppTests 44（1 个跳过，见下）
TOTAL 302, failures 0（跳过的是 C2 的空白新行动画测试：屏幕锁定或休眠时按设计跳过）
swift build --build-tests：我们自己的模块 0 个 error；Swift 6 严格并发（生成的绑定模块除外）

$ scripts/csharp-binding-smoke.sh
Total tests: 28, Passed: 28

$ scripts/app-smoke.sh
19 个 smoke ok（含 C3 的 7 个：清单 0/2、标签视图、关闭项目剩余 1 项、全部标为取消、一次撤销、按标签继续搜索、分组版本号），app smoke: ok
```

## 2. 退出条件「标签、清单、恢复、两种搜索性能达标」

| 条件 | 测试 |
|---|---|
| **清单**（T15） | `organize.rs`：`checklist_add_toggle_edit_delete_and_row_shows_done_of_total`（「2/5」在行上）、`checklist_insert_after_and_reorder_with_neighbours`、`completing_the_task_does_not_force_its_checklist`、`pasting_several_lines_is_one_undo_step_and_one_notification`、`paste_parser_follows_ui_design_5_19`、`checklist_is_searchable_and_follows_edits`；Swift `OrganizeListTests.testRowShowsChecklistProgressAndTagNames`、`testPastingAListIntoTheNotesMakesChecklistItemsAsOneUndoStep` |
| **标签**（T16） | `tags_nest_one_level_and_names_are_unique`、`tag_shortcuts_are_single_characters_and_unique`、`ux09_batch_add_tag_mixed_state_untouched_fields_and_rollback`、`toggle_tag_adds_to_all_unless_all_have_it`、`projects_take_tags_and_list_filter_by_tag_includes_child_tags`、`deleting_a_tag_removes_it_from_items_and_search`；Swift `OrganizeListTests.testTagFilterBarFiltersTheListAndClearsWithEsc`、`OrganizeCommandTests.testTagCommandsOpenTheEditorAndToggleByShortcut`、`TagShortcutRoutingTests`（4 个） |
| **恢复**（T21） | `emptying_the_trash_tombstones_everything_in_it_and_spares_the_rest`；B2 的 `ux07_*`、`ux08_*` 继续通过；Swift `OrganizeCommandTests.testUX07…`、`testUX08…`、`testEmptyTrashNeedsConfirmation` |
| **两种搜索性能** | 见下 |

**性能**（Release，`cargo test --release -p daybook-core --test search_bench -- --ignored --nocapture`，种子 20261218，
Apple M5 Pro / macOS 27.2.1）。种子：1 万任务、50 项目，C3 另加 10 个领域、100 个分组标题、20 个标签（4000 条打标签关系）、
2000 条已入日志的完成项：

| 场景 | p50 | p95 | 目标 |
|---|---|---|---|
| Quick Find 短词（instr） | 1.78 ms | 2.49 ms | < 50 ms ✅ |
| Quick Find 长词（FTS） | 0.42 ms | 1.73 ms | < 50 ms ✅ |
| 继续搜索 短词 | 3.53 ms | 5.03 ms | < 150 ms ✅ |
| 继续搜索 长词 | 1.50 ms | 5.14 ms | < 150 ms ✅ |
| 冷：继续搜索 短 / 长 | 3.69 / 1.75 ms | 5.46 / 5.70 ms | — |

数字只含核心查询（含高亮与摘要），不含 FFI 与绘制；design.md §7 第 5 条的「输入到结果绘制」需要在应用里用 Instruments 量，
见 §7 人工验证。

## 3. UX07、UX08、UX09、UX20 与关闭项目询问

| 场景 | 测试与结果 |
|---|---|
| UX07 删除含两个任务和一个分组的项目 | Rust `ux07_delete_project_subtree_preview_trash_and_undo`（B2）通过；Swift `OrganizeCommandTests.testUX07DeletingAProjectShowsCountsAndCancelWritesNothing`：确认框收到 (3, 1)，取消后 revision 不变，确认后进垃圾箱，撤销后分组与子树原样回来 ✅ |
| UX08 原归属不存在 | Rust `ux08_restore_when_the_original_home_is_gone` 通过；Swift `testUX08RestoreWithAMissingHomeAsksAndCancelKeepsItInTheTrash`：询问一次，取消仍在垃圾箱；选「无项目」后清除失效引用、保留截止日 ✅。界面可选无项目、收件箱或任一现有项目 / 领域（`OrganizeAlerts.chooseRestoreTarget`） |
| UX09 多选加标签 | Rust `ux09_batch_add_tag_mixed_state_untouched_fields_and_rollback`：甲为混合态；两项都得乙、甲保留、日期不变；第二个 ID 不存在或标签不存在时整组回滚；一次撤销 ✅。Mac 的 `TagEditorModel` 只提交改过的标签，混合态没动就不出现在改动里 |
| UX20 搜索 | 原有 `search.rs` 7 条继续通过；新增 `highlight_maps_normalized_matches_back_to_grapheme_boundaries`（分解音符、全角、ß、ﬁ、ZWJ 表情、`%`）、`full_search_hit_says_where_it_matched_with_a_snippet`、`continue_search_covers_projects_tags_notes_checklist_and_logbook` ✅ |
| 关闭项目：三个选项 | Rust `closing_a_project_reports_open_children_and_the_three_choices`（取消操作无写入、完成全部、全部标为取消、取消项目时同样可用，各一个撤销组）；Swift `OrganizeCommandTests.testClosingAProjectWithOpenChildrenAsksAndCancelAbortsWithoutWriting` ✅ |
| 关闭项目：没有剩余子项不问 | `closing_without_open_children_needs_no_choice`、Swift `testClosingWithoutOpenChildrenDoesNotAsk` ✅ |
| 关闭项目：批量只问一次、按合计 | `batch_close_asks_once_with_the_total`（选中的子项按用户操作关闭、不计入剩余）、Swift `testBatchCloseAsksOnceWithTheTotal`（询问 1 次，数量 3）✅ |
| 契约 | `core/fixtures/contract/organize.json`：Rust、Swift、C# 三个重放器都通过 |

## 4. 迁移 `heading_versions`（最终是 schema 第 5 版）

协调者分给 C3 的是 4 号，C1 的 `skipped_occurrence_ids` 先合并进 main，所以变基后它排在 C1 之后，**实际为第 5 版**
（版本号就是 `MIGRATIONS` 里的位置）。

- `headings.version INTEGER NOT NULL DEFAULT 1`：分组标题的期望版本校验（`execute_expecting` 先查 items，再查 headings）。
- `item_tags.id TEXT` + 唯一索引 `item_tags_id`，旧行用随机值回填；外加 `item_tags_by_tag(tag_id)` 索引。
  **C1 请注意**：`item_tags` 已经有 `id` 列，撤销栈能记录打标签、去标签；去掉标签是软删除（`deleted_at`），再加回复用同一行。
- 旧库升级：`migrations.rs::version_3_library_upgrades_to_heading_versions_and_item_tag_ids`（版本 3 的库写入分组标题和两条打标签关系 →
  打开后跑完 C1 的第 4 版和这个第 5 版、分组版本为 1、`id` 已回填且唯一、新命令与撤销可用）✅；`app-smoke` 在磁盘库上也跑过。为了造出版本 3 的库，加了测试钩子
  `create_library_at_version`（`#[doc(hidden)]`）。

## 5. 新增命令与 FFI 导出

**核心命令**（`Command` 末尾追加，`ops::targets` / `apply` 只加分支，逻辑在 `organize.rs`）：

| 命令 | 稳定 ID | 批量 | 说明 |
|---|---|---|---|
| `AddChecklist` | `checklist.add` | — | 多项即粘贴，一个撤销组 |
| `EditChecklist` / `ToggleChecklist` / `DeleteChecklist` / `ReorderChecklist` | `checklist.edit` / `.toggle` / `.delete` / `.reorder` | — | 改动同时给所属任务版本 +1 |
| `CreateTag` / `RenameTag` / `SetTagParent` / `SetTagShortcut` / `DeleteTag` | `tag.create` / `.rename` / `.set_parent` / `.set_shortcut` / `.delete` | — | 一层嵌套、名唯一、快捷键单字符唯一；删父连子 |
| `SetTags` | `tags.edit`（已登记） | ✅ | UX09 |
| `ToggleTag` | `tags.toggle`（已登记） | ✅ | 全有则去，否则全加 |
| `ReorderHeading` / `RenameHeading` / `ArchiveHeading` / `RestoreHeading` / `ConvertHeading` | `heading.reorder` / `.rename` / `.archive` / `.restore` / `.convert` | — | 归档有未关闭任务时须带剩余处理 |
| `Close { ids, status, remaining }` | 同 `todo.complete` / `todo.cancel` | ✅ | requirements §2.3 末尾；撤销标签与普通完成一致 |
| `EmptyTrash` | `trash.empty` | — | 墓碑，不进撤销 |

另登记了界面命令 `search.continue`（快速查找最后一行）。全部登记为 M2；做完的 25 个 ID 追加到 `DELIVERED_EARLY`。

**只读查询**：`checklist`、`tags`、`tag_states`、`headings`、`open_children`、`empty_trash_preview`、`list_page`、`hide_later` /
`set_hide_later`（偏好，不进撤销、不发通知）。**自由函数**：`checklist_lines_from_paste`、`highlight_ranges`。

**FFI 追加**：`FfiCommand` 的 19 个变体（剩余处理用 `complete_all` / `cancel_all` 字符串）、`FfiChecklistItem`、`FfiTag`、
`FfiTagState`、`FfiHeading`、`FfiListPage`、`FfiTextRange`；`FfiItemRow` 加 `tag_ids`、`checklist_done`、`checklist_total`；
`FfiSearchHit` 加 `project_id`、`logged`、`title_ranges`、`snippet`、`snippet_ranges`；`DaybookCore` 加上面 9 个查询；
`list_page` 的键可以是视图键或 `tag:<id>`。C# 只改了契约重放器。

**搜索范围**：Quick Find 返回 `area` / `project` / `heading` / `tag` / `todo`（任务最多 8 条，只查活动的，不含日志）；
继续搜索的 body = 备注 + 清单 + 标签名，含日志，不含垃圾箱、已归档的分组和回收项目下的分组标题。高亮按字素规范化后记
偏移映射，结果是 UTF-16 偏移（A3 §6 未解决项）。

## 6. Mac 界面

- **关闭询问框**（`OrganizeAlerts.confirmClose`）：「同时完成剩余 N 项？」三个按钮：完成全部 / 全部标为取消 / 取消操作（Esc）。
  ⌘K、⌥⌘K、复选框都经 `TaskListController.onConfirmClose` → `AppCommandHandler.confirmClose`；取消操作不写入、不播报。
- **垃圾箱**：头部「清空垃圾箱」按钮与菜单命令，确认框带数量；UX07 的删除确认、UX08 的新归属弹出菜单。
- **列表头部**（`ListHeaderBar`）：Slim Mode 时标题 ▾（打开导航弹窗）、标签筛选条、「隐藏以后的 N 项」、已归档的分组（点击恢复）。
- **清单**：卡片里每项一个复选框和输入框，最后一格新建；回车提交、清空即删除；⇧⌘C 聚焦新建格；备注里粘贴带符号的多行、
  清单格里粘贴多行都转成清单项（一次撤销）。行尾显示「2/5」和标签名，读屏也会读出。
- **分组标题**：拖动整组（`app.daybook.heading` 剪贴板类型）、··· 菜单（重命名、归档分组及其任务、转换为项目、上移、下移）、
  全部关闭时常驻「归档」按钮；读屏的自定义动作同菜单。
- **标签**：⇧⌘T 标签编辑（三态，`TagEditorModel` 只提交改过的）、⌃⌘T 标签窗口（右键菜单：重命名、放到标签下、快捷键、删除）、
  ⌃ + 标签快捷键开关、⌃⌥ + 快捷键筛选（`CommandRouter.unclaimed`）、Esc 有筛选时退出筛选，否则照旧收起卡片。
- **快速查找**：领域、分组标题、标签来自核心；标签结果打开只读的全应用标签视图（`ViewID.tag`）；「继续搜索」打开结果页，标题与正文高亮来自核心，
  日志中的项标「日志」。
- **Slim Mode**：⌘/ 收起侧边栏（`isSlimMode`，窄窗口自动收起不改它）；⇧⌘O 导航弹窗复用移动弹窗组件。
- **隐藏以后的项**：⇧⌘E 切换全局偏好（存在 `settings.hide_later`），只在项目和领域里生效，头部显示数量。

## 6b. 与 C1、C2 的接缝（变基后完成）

| 接缝 | 做法 | 测试 |
|---|---|---|
| C1 `repeat.rs::copy_tags` | 调 `organize::copy_tags`：模板的标签关系复制到副本和项目副本的子任务，新行先进撤销组 | `organize.rs::repeat_copies_carry_the_templates_tags_and_undo_removes_them` |
| C1 模板清单不可勾选 | `checklist.toggle` 在模板及模板项目子树上返回 `invalid_argument`，不写入；改名、增删仍可（决定未来副本） | `checklist_ticks_are_refused_on_templates_and_template_subtrees` |
| C1 测试钩子 | 删掉 `debug_add_checklist` / `debug_checklist`，C1 的 `copies_carry_notes_checklist_and_container_but_not_ticks` 改用清单命令 | `repeat.rs` 33 个全过 |
| C2 `daybook://add?tags=` | `EntryInput.tags`（`Default` 为空）：逗号分隔的名称或 ID，按 `list` 同一规则先解析再写；未知 `not_found`、同名多个 `invalid_argument`，**不新建标签**；建任务和打标签同一个 `QuickEntry` 命令、一个撤销组 | `url_add_with_tags_is_one_command_and_bad_tags_write_nothing`；`same_input_every_entry::tags_are_the_same_from_the_url_and_the_cli`；`quick_entry.json` 新步骤（三个重放器） |
| C2 CLI | `daybook add … --tags a,b`，生成的链接与 `add_url` 完全相同 | 同上 |

快速添加面板的标题里还不识别 `#标签` 语法（协调者说这次不需要），列为未解决。

**改到的 C2 文件**（协调者批准）：`core/daybook-core/src/quick_entry.rs`（`EntryInput.tags`、`create` 里解析并打标签、`parse_url` 去掉「不支持」、`add_url` 输出 `tags=`、单测）、
`core/daybook-cli/src/args.rs`（`--tags`）、`core/daybook-cli/tests/same_input_every_entry.rs`（追加 1 个用例）、`core/daybook-core/tests/quick_entry.rs`（删掉「tags 不支持」那一条断言）、
`core/fixtures/contract/quick_entry.json`（追加 5 步）、`core/daybook-ffi/src/lib.rs` 与 `tests/ffi_entry.rs`（`FfiCommand::QuickEntry` 末尾加 `tags`）、
`apps/macos/Sources/DaybookCoreStore/CoreTaskStore+Entry.swift` 与 `Tests/DaybookPlatformTests/QuickAddPanelControllerTests.swift`（传 `tags: []`）。
**改到的 C1 文件**：`core/daybook-core/src/repeat.rs`（`copy_tags` 填上实现）、`core/daybook-core/tests/repeat.rs`（改用清单命令）、`core/daybook-core/src/lib.rs`（删测试钩子）。

## 7. 需要人工验证（没有做过，不要当成已验证）

试用：`scripts/build-daybook-app.sh`，然后 `open -n -g --env DAYBOOK_DATA_DIR=$(mktemp -d) apps/macos/build/Daybook.app`，用完退出。

1. **分组标题拖动手感**：在项目里建三个分组各两项，拖动第一个分组标题到最后；看拖动反馈（目前用表格的 gap 反馈，没有整组的拖动图像）、
   放下后组内顺序不变、⌘Z 一步撤回。另用 ··· → 上移 / 下移和 VoiceOver 的「操作」菜单各试一次。
2. **关闭询问框**：项目里留两项未完成，选中项目按 ⌘K：确认文案、三个按钮、Esc = 取消操作；多选两个项目只弹一次且数量是合计。
3. **Slim Mode**：⌘/ 收起侧边栏后标题旁出现 ▾，点击和 ⇧⌘O 都打开导航弹窗，输入过滤、↑↓、Return 跳转（UI21「2 步内」）；把窗口拉窄到 760 以下再拉宽，看侧边栏是否按 Slim Mode 状态恢复。
4. **清单与粘贴**：在卡片备注里粘贴「- a\n- b」变成两项清单，粘贴两段普通文字保持原样；清单格里粘贴三行变三项；⌘Z 一次撤回。中文输入法组字时回车只选字。
5. **标签**：⌃⌘T 建标签并设快捷键 j；选中两项（一项已有）⇧⌘T 看到混合态；⌃J 开关；⌃⌥J 筛选、Esc 退出。
6. **继续搜索**：⌘F 输入词 → 最后一行「继续搜索」→ 结果页高亮位置；双击跳转（日志里的项跳到日志）。用 Instruments 量从输入到结果绘制的时间（design §7 第 5 条）。
7. **读屏**：任务行朗读「清单 2/5」「标签 …」；分组标题的自定义动作。

## 8. 未解决的问题

1. **列表头部是一排按钮**，没有按 ui-design 做成标题下方的细标签条和标题右侧的 ▾，视觉需要设计复核；归档分组也显示在头部，没有放到项目底部的单独一栏。
2. **分组标题拖动**没有自定义拖动图像，放下位置按「放置点之前最近的分组」计算；拖到分组内部任务之间会放到该分组之后。
3. **清单拖动排序**：核心有 `checklist.reorder`，卡片里还没有拖动（只能删了重建）；Tab 只经过新建格，没有逐项。
4. **继续搜索结果页**用弹窗显示，不是 ui-design 里在主列表区的结果页；多窗口（V1.1）时要改成列表页。
5. **标签筛选**只在项目、领域、系统视图的当前页生效；ui-design §7 的「按标签过滤」（⌃⌥ + 快捷键）走 `CommandRouter.unclaimed`，没进菜单。
6. **`Close` 与 `Complete`**：普通 `todo.complete` 仍然只关闭项目本身（子项留在 open，B2 行为），带剩余处理的是 `Close`；
   界面已全部改走询问。导入、URL scheme（C2）若直接发 `todo.complete`，项目子项不会被一起关闭。
7. **清空垃圾箱不可撤销**（墓碑），清空后 `undo` 栈里引用这些行的旧组撤销时会冲突（返回 `conflict`，不会复活）。
8. **`tags.filter` 与 `tags.toggle` 没有菜单入口**（它们按每个标签的快捷键触发）；帮助面板列出但没有键位显示。
9. **快速添加不识别 `#标签`**：外部入口（URL、CLI）已支持标签，快速添加面板的标题还没有标签语法。
10. **FFI 变动不是纯追加**：`FfiCommand::QuickEntry` 末尾加了 `tags` 字段（UniFFI 枚举字段没有默认值），Swift / C# 调用方要传 `tags`；已改完仓库里全部调用点。
11. **Slim Mode 跟随 main 的分栏视图规则**：main 的 `ed194d1` 去掉了「窗口 < 760 收起侧边栏」的自定义规则（用户报的窗口尺寸问题），所以 Slim Mode 就是分栏视图的收起状态，⌘/ 与 显示 ▸ 显示边栏 同一个动作。
12. **快速查找的领域**来自核心搜索，侧边栏里领域改名后靠 `index_list` 重算投影；领域改名命令属于后续包，届时要接 `ListKey::Area`。

## 9. 对 docs 的修改建议（未改 docs）

- design.md §3：迁移顺序写明 C1 的 `skipped_occurrence_ids` 是第 4 版、C3 的 `heading_versions` 是第 5 版；`headings` 加 `version`；`item_tags` 加 `id`（唯一）与 `(tag_id)` 索引；`settings` 新键 `hide_later`。
- design.md §4.7：写明 Quick Find 只查活动项（不含日志）；继续搜索的 body = 备注 + 清单 + **标签名**；高亮返回 UTF-16 偏移、字素边界；
  已归档分组和回收项目下的分组标题不进结果。
- design.md §4.9：转换为项目时任务保留原 `sort_order`（顺序不变）；归档仍有未关闭任务的分组与关闭项目同一套「剩余子项」询问。
- requirements.md §2.3 末尾：写明「选中的子项按用户的操作关闭，不计入剩余数量」；归档分组复用同一询问。
- requirements.md T21：清空垃圾箱不可撤销（墓碑），确认框说明这一点。
- ui-design.md §7：C3 新增命令都没有默认键位，见 `MacKeymap.unboundByDesign` 的说明；`tags.clear_filter`（Esc）在没有筛选时退回收起卡片。
- ui-design.md §5.13：标签结果打开的只读视图键为 `tag:<id>`。
- 契约步骤类型（design.md §7 第 3 条）：新增 `open_children` 步骤、`todo.complete` / `todo.cancel` 的 `remaining` 键、`todo.create` 的 `tags` 键。
- design.md §9.1：`tags=` 为逗号分隔的标签名或 ID，不存在即报错，外部入口不新建标签；CLI `--tags`。
