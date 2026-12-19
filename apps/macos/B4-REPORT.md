# B4 报告：命令注册表、Mac 快捷键分派、菜单与快速查找

分支 `w-b4-commands`（从 main `c5840a6` 分出）。环境：macOS 27.2，arm64，Swift 6.4.4，cargo 1.97.1（rustup）。

提交：
- `4e9cbee` 核心命令目录 `commands.rs`，以及导出的 `core/fixtures/commands/catalog.json`
- `cd383d5` `DaybookCommands`：焦点分层分派，菜单、帮助面板、工具提示、工具栏同源生成，本地化回退
- `0599597` `DaybookQuickFind`：分组、Type Travel、请求序号；底部工具栏测试

## 1. 构建与测试

```
$ cd core && cargo fmt --check                      # 无输出
$ cargo clippy --all-targets -- -D warnings         # Finished，无警告
$ cargo test                                         # 各 test result 合计：40 passed, 0 failed, 2 ignored
```
Rust 原有 32 个，新增 `tests/commands.rs` 8 个。2 个 ignored 是原来就有的：`search_bench` 的基准测试，和 `file_store` 里由崩溃测试调用的辅助测试，这次没碰。

```
$ scripts/build-xcframework.sh && cd apps/macos && swift test
Test Suite 'DaybookQuickFindTests.xctest' passed   Executed 16 tests, with 0 failures
Test Suite 'DaybookPlatformTests.xctest' passed    Executed 22 tests, with 0 failures
Test Suite 'DaybookListTests.xctest' passed        Executed 9 tests, with 0 failures
Test Suite 'DaybookCoreTests.xctest' passed        Executed 2 tests, with 0 failures
Test Suite 'DaybookCommandsTests.xctest' passed    Executed 35 tests, with 0 failures
```
Swift 原有 33 个，新增 51 个，合计 84 个。构建日志里没有 `warning:`，新模块都用 Swift 6 语言模式（严格并发）。

先写测试：Rust 侧先因为 `unresolved import daybook_core::commands` 编译失败，导出测试先因为 JSON 过期而失败；Swift 侧的测试和实现在同一步写成（新模块不存在时测试编译不过）。为了确认关键测试真能抓到问题，做了两次变异检查：
- 把 `KeyDispatcher` 第 1 层（`isComposing → .composing`）删掉后，`InputMethodTests` 6 个全红，`KeyDispatcherTests` 也挂了 6 个断言。
- 把 `QuickFindModel.receive` 的序号判断换成恒真后，`testLateResultForAnOldQueryIsDropped` 和 `testOldQueryReturningLastDoesNotOverwriteTheNewOne` 变红。

两处改动都已恢复。

## 2. 退出条件与对应测试

### 2.1 输入法不误触（UX21、ui-design §5.11）
在真实的 `NSTextView` 上调用 `setMarkedText`（输入法用的就是这个 `NSTextInputClient` 方法）制造拼音组字状态，再经 `CommandRouter` 按键：

- `InputMethodTests.testMarkedTextIsDetectedThroughNSTextInputClient`：`hasMarkedText()` 能读到组字状态；选字上屏后组字结束。
- `InputMethodTests.testReturnWhileComposingPinyinDoesNotSaveOrOpenAnything`：组字时按 ↩、⌘↩、⌘K、⌫，一条命令都不执行。
- `InputMethodTests.testAfterCompositionEndsTheSameKeysRunCommandsAgain`：组字结束后 ⌘↩ 执行 `todo.save_close`，普通 ↩ 仍归文本框。
- `InputMethodTests.testReturnWhileComposingInQuickFindDoesNotJump`：快速查找里组字时，↩ 和 ↓ 不跳转、不选中。
- `InputMethodTests.testMainMenuRoutesKeyEquivalentsThroughTheDispatcher`：组字时 `NSMenu.performKeyEquivalent(⌘K)` 不触发菜单项；组字结束后触发一次，而且只有一次。
- `KeyDispatcherTests.testReturnWhileComposingGoesToTheInputMethodNotToCommands`、`testComposingWinsEvenOverAPopover`
- 快速查找侧：`QuickFindModelTests.testCompositionDoesNotRefreshResultsUntilItEnds`、`QuickFindControllerTests.testCompositionDoesNotSearchAndReturnDoesNotJump`（组字期间不发搜索，结果不变，↩ 不跳转；组字结束才搜索）。

### 2.2 菜单、帮助与命令一致（UI07、UI14、UI16）
- `CatalogConsistencyTests.testEveryEnabledCommandIsInTheMenuOnceWithItsKey`：目录里每条已启用的命令在菜单里恰好出现一次，标题等于资源键查到的文案，`keyEquivalent` 和修饰键与键位表相同；未启用的命令不在菜单里。
- `testHelpPanelListsExactlyTheEnabledCommandsWithMenuKeys`：帮助面板的行和已启用命令一一对应，顺序与目录相同，键位来自同一张表。
- `testTooltipShowsTitleAndSameKey`：工具提示是"名称 (键位)"，键位与菜单相同。
- `testKeymapReferencesOnlyCatalogCommands`、`testEveryCatalogCommandIsBoundOrExplicitlyUnbound`、`testNoChordIsBoundTwice`、`testMacDefaultsMatchUIDesignTable`：键位表只引用目录里的 ID，没有漏绑，也没有一键绑两个命令；默认键与 §7 的 macOS 列逐条一致。
- `testCatalogLoadsFromCoreExportIncludingCoreCommandIDs`：Swift 读的是核心导出的目录。
- `BottomToolbarTests`（2 个）：工具栏按钮只在项目里显示分组标题按钮；置灰的按钮保留位置，并给出原因；日志和垃圾箱里"新建"置灰。
- Rust 侧 `tests/commands.rs`：
  - `every_core_command_id_is_in_the_catalog_and_enabled`：`Command::id()` 都在目录里。`Command` 新增变体时，那里的无通配 `match` 会编译失败。
  - `exported_catalog_fixture_matches_the_catalog`：导出的 JSON 过期时失败，用 `DAYBOOK_UPDATE_FIXTURES=1 cargo test --test commands` 重新生成。

规则 1 的"一次只消费一次"：`KeyDispatcherTests` 有 13 个，其中 `testEveryBoundChordResolvesToAtMostOneCommand` 遍历键位表里的每个组合和 4 种焦点上下文，确认分派结果只会是绑定它的那条命令。

## 3. 命令目录

`core/daybook-core/src/commands.rs` 是唯一来源。每条命令包含：`id`、`resource_key`（固定为 `command.<id>`）、`group`、`scope`（text_editing / popover / list / window）、`batch`、`requires_selection`、`requirement`、`milestone`。`CURRENT_MILESTONE = M1`，阶段不晚于它的命令就是已启用。目录里没有文案，也没有键位。

共 73 条：已启用 56 条，登记为后续阶段 17 条。

**已启用（M1）**
- 新建：`todo.create`、`todo.create_below`、`project.create`、`heading.create`、`heading.create_from_selection`
- 编辑：`todo.open`、`todo.save_close`、`todo.duplicate`、`todo.complete`、`todo.cancel`、`todo.log_completed`、`todo.delete`、`edit.undo`、`edit.redo`
- 选择：`select.first`、`select.last`、`select.extend_up`、`select.extend_down`、`select.extend_top`、`select.extend_bottom`、`select.all`
- 移动：`todo.move`、`todo.move_up`、`todo.move_down`、`todo.move_top`、`todo.move_bottom`
- 日期：`when.jump_start`、`when.today`、`when.evening`、`when.anytime`、`when.someday`、`when.next_day`、`when.prev_day`、`when.next_week`、`when.prev_week`、`deadline.set`、`deadline.next_day`、`deadline.prev_day`、`deadline.next_week`、`deadline.prev_week`
- 导航：`nav.quick_find`、`nav.inbox` … `nav.trash`（7 个）、`nav.reveal`、`nav.enter`、`nav.back`、`nav.sidebar_prev`、`nav.sidebar_next`
- 窗口：`window.toggle_toolbar`、`app.settings`、`help.shortcuts`

**登记但未启用**

| 命令 | 阶段 | 需求 |
|---|---|---|
| `checklist.add` | M2 | T15 |
| `quick_add.show`、`quick_add.autofill` | M2 | T18 |
| `edit.copy`、`edit.paste`、`todo.move_copied_here` | M2 | T26 / T08 |
| `repeat.set` | M2 | T14 |
| `reminder.set` | M2 | T17 |
| `tags.edit`、`tags.window`、`tags.toggle`、`tags.filter`、`tags.clear_filter` | M2 | T16 |
| `nav.popover`、`window.toggle_sidebar` | M2 | T26c |
| `view.toggle_later` | M2 | T26d |
| `window.new` | V1.1 | T29 |

**和 ui-design §7 的差异与取舍**
1. §7 的"撤销 / 重做""上移 / 下移""开始日期 +1 / -1 天"这类合并行，在目录里各拆成两条命令，因为每条命令只能有一个 ID 和一个键位。"去收件箱…日志"拆成 `nav.inbox` … `nav.logbook` 6 条，再加上 `nav.trash`。
2. "进入选中项目 / 返回"写的是"Return 或 ⌘→"。Return 已经绑给了 `todo.open`，所以 `nav.enter` 只绑 ⌘→；选中行是项目时，"打开"就等于进入项目，由处理器判断。建议 §7 写明这一点。
3. "快速添加（全局）"在 §7 里是"首次启用时录制"，所以没有默认键（`MacKeymap.unboundByDesign`）。`tags.toggle`、`tags.filter` 是按标签自定义的快捷键，也没有默认键。`quick_add.autofill`（⌃⌥Space）标成 `isGlobal`，由 DaybookPlatform 的 `GlobalHotKey` 注册，不放进菜单的键位。
4. ⌘? 在键位表里存成 ⇧⌘/，显示成 ⌘?。⌃⇧] 这类组合显示成 `⌃⇧]`，菜单的 `keyEquivalent` 用 `}`（AppKit 据此隐含 ⇧）。
5. 弹窗层（popover scope）目前没有登记命令：弹窗里的 ↩、Esc、↑↓、过滤输入都由弹窗自己处理，分派结果是 `.popover`。Jump Start 里的快捷键随 T19 加入。
6. `window.toggle_sidebar`（⌘/）定为 M2，因为它随 Slim Mode（T26c，P1）交付。如果 M1 就需要手动收起侧边栏，把它的阶段改成 M1 即可。
7. `tags.clear_filter` 绑了 Esc。M2 启用时要给它加一个可用条件（只在有标签过滤时可用），否则列表里的 Esc 都会被它消费。目前它没启用，所以不受影响。

## 4. Mac 侧模块

**`Sources/DaybookCommands/`**
- `CommandCatalog.swift`：读资源 `Catalog/catalog.json`。`Catalog` 是指向 `core/fixtures/commands` 的符号链接，和 `DaybookCoreTests/Fixtures` 的做法一样。
- `MacKeymap.swift`：Mac 默认键位表、`KeyChord` 的显示格式、菜单键值。
- `KeyDispatcher.swift`：按 输入法组合 → 文本编辑 → 最上层弹窗 → 列表 → 窗口 的顺序分派，第一层认领后就停。可用条件包括：需要选中、不支持批量、视图限制（日志和垃圾箱里不能新建，分组标题只能在项目里建）。禁用时返回原因（资源键 `disabled.*`）。在列表里不带 ⌘ 或 ⌃ 打字，返回 `.typeTravel(字符)`。
- `CommandMenu.swift`：
  - `CommandMenuBuilder` 从目录生成主菜单。
  - `DaybookMainMenu` 接管 `performKeyEquivalent`，把按键交给分派器。否则 NSMenu 会在输入法和文本框之前直接匹配菜单键位。
  - `CommandRouter` 把 NSEvent 和菜单点击接到分派器，菜单项可用状态也用同一套条件（`validateMenuItem`）。`installKeyMonitor()` 会在 AppKit 分发按键之前拦截不带修饰键的键。
  - 文本框里的 ⌘Z、⌘C 等交给第一响应者的标准动作，所以编辑器里撤销的是文本（UX12）。
  - `InputMethodState` 负责读取 `hasMarkedText()`。
- `ShortcutHelp.swift`：帮助面板的分组数据、工具提示、底部工具栏。
- `Localizer.swift` 和 `Localization/{en,zh-Hans}.json`：按资源键查文案，回退顺序是 BCP 47 的"具体区域 → 去掉最右边的子标签 → 语言 → 英文"，每个键单独回退。中文区域没写书写系统时会补上（zh-CN → zh-Hans，zh-TW 和 zh-HK → zh-Hant），否则 zh-CN 会跳过 zh-Hans 表。最后一级英文也没有时显示资源键本身，漏翻一眼就能看出来。对应的测试是 `LocalizerTests` 5 个，其中 `testBundledTablesCoverEveryCatalogKeyInChineseAndEnglish` 检查中英文表覆盖了目录里的全部键。

**`Sources/DaybookQuickFind/`**
- `QuickFindModel.swift`：纯 Swift 状态机，管查询、分组、选择和请求序号。
- `QuickFindController.swift`：`@MainActor` 控制器。`open(typing:)` 处理 ⌘F 和 Type Travel；它异步调用注入的 `TaskSearching`，再把结果交回模型。

这次没有写 AppKit 视图（快速查找面板、帮助面板窗口），也没有接进 `DaybookSpike`（那需要改它的 `main.swift`，不在任务范围内）。视图和接线留给 B5 集成：把 `CommandRouter` 装成主菜单的 router，调 `installKeyMonitor()`，把 `perform` 接到命令处理器，把 `typeTravel` 接到 `QuickFindController.open(typing:)`。

## 5. 快速查找：数据来源

| 分组 | 来源 | 状态 |
|---|---|---|
| 列表：7 个系统视图（带 ⌘1…⌘7 提示） | 平台层静态表，名称来自资源键，提示来自键位表 | 真实可用 |
| 列表：快速跳转（明天、有截止日期、重复任务、所有项目、已归档项目、设置） | 平台层静态表（`QuickJump`），中英文名都参与匹配，大小写、全角、重音都折叠 | 真实可用；跳转后的过滤视图由 B2/B5 实现 |
| 列表：项目 | 核心 `Core::search(query, QuickFind)` 返回的 `kind == project` | 接口已对齐，但 FFI 还没导出，测试里用注入的闭包 |
| 列表：领域 | `QuickFindSources.areas`，默认 `StaticQuickFindSources()` 为空 | 占位：核心还没建模 |
| 分组标题 | `QuickFindSources.headings` | 占位：核心还没建模（B1/B2） |
| 标签 | `QuickFindSources.tags` | 占位：核心还没建模（B1/B2） |
| 任务（最多 8 条） | 核心 `Core::search(query, QuickFind)` 返回的 `kind == todo` | 同"项目" |
| 继续搜索 | 固定最后一项，目标是 `.continueSearch(query)`，对应 `SearchScope::Full` | 只给出跳转目标，结果页由 B5 实现 |

`TaskHit` 和核心的 `SearchHit { id, kind, title, status, in_title }` 字段一一对应。

**迟到结果不覆盖新查询**：每次 `setQuery` 时序号加一，`receive` 只接受等于 `pendingSearch` 的请求。
- `QuickFindModelTests.testLateResultForAnOldQueryIsDropped`：同步顺序下，旧请求的结果后到。
- `QuickFindModelTests.testResultArrivingAfterQueryWasClearedIsDropped`：查询清空后，旧结果才到。
- `QuickFindControllerTests.testOldQueryReturningLastDoesNotOverwriteTheNewOne`：真异步。用可控的 actor 先放行新查询 "milk"，再放行旧查询 "mi"，最后显示的仍是 "milk" 的结果。

其他测试：
- `testEmptyQueryShowsListsWithShortcutsAndQuickJumps`
- `testQuickJumpsMatchEnglishAndChineseNamesInEitherUILanguage`（"Tomo"、"Dead"、"Repe"、"Proj"、"Logg"、"明天"、"截止"）
- `testQueryGroupsListsHeadingsTagsTodosThenContinueSearch`
- `testAtMostEightTodosAndContinueSearchIsAlwaysLast`
- `testArrowsMoveSelectionAndReturnJumps`
- `testSelectionFollowsTheSameItemWhenResultsGrow`
- `testTypeTravelOpensWithTheFirstCharacter`
- `testCommandFOpensEmpty`
- `testSearchErrorKeepsLocalSectionsAndContinueSearch`

## 6. 需要协调者跟进

1. **FFI 导出**（`core/daybook-ffi/`，这次没动）：
   - `command_catalog() -> Vec<FfiCommandSpec>`，字段与 `catalog.json` 相同，外加 `current_milestone`。导出后，Swift 的 `CommandCatalog.shared` 改成调用绑定，`catalog.json` 留作 C# 和契约用，或者删掉。
   - `open(path)` 和 `search(query, scope) -> Vec<FfiSearchHit>`：A3 报告 §5 也提到还没导出。导出后，集成层用 `{ q in try core.search(query: q, scope: "quick_find").map(TaskHit.init) }` 实现 `TaskSearching`，并在后台队列调用。`DaybookCore` 句柄内部有锁，但调用方要确保不在主线程上等。
2. **核心数据（B1/B2）**：领域、分组标题（带所属项目 ID）、标签的标题查询，最好并进 `Core::search(.., QuickFind)`，用 `kind` 区分。或者分别给出查询，平台层的 `QuickFindSources` 换成核心实现即可，模型和测试不用改。另外还需要导航别名：快速跳转目前在平台层按中英文名匹配；如果以后要支持更多语言的别名（例如日文），建议核心或资源层提供"别名资源键"列表。
3. **集成（B5）**：在 App 启动时用 `CommandMenuBuilder.buildMainMenu(router:)` 设 `NSApp.mainMenu`，再调 `router.installKeyMonitor()`。`FocusContext` 由窗口控制器根据第一响应者、列表选中数和最上层弹窗填写。快速查找面板和帮助面板窗口的视图也在这一步写。
4. **Windows（W1）**：可以直接复用 `catalog.json`、资源键和回退规则。Windows 键位表照 §7 的 Windows 列另写一份，同样要求每条已启用命令要么有绑定、要么列入 unbound 清单。

## 7. 未解决的问题

- 1 万任务下每次按键到结果刷新 < 50ms（UI17）没有在 Swift 端测：核心搜索 p95 < 3ms（A3），模型重建是 O(结果数)。端到端要等 FFI 导出 search 并有面板视图之后才能测。
- 继续搜索只给出跳转目标，结果列表视图和"不含垃圾箱"的过滤都依赖 B1 的 `trashed_at`（A3 §6）。
- `CommandRouter` 遇到禁用的命令时直接 `NSSound.beep()`。原因文案已经有了（`disabled.*`），提示气泡还没做。
- 键位重绑定（§7 规则 3）没做：`MacKeymap` 是值类型，以后在用户自定义绑定上叠加一层，重新生成菜单和帮助即可。
- `KeyPress(NSEvent)` 的 ⇧ 标点还原用的是 US 布局的表。非 US 布局下 `charactersIgnoringModifiers` 返回的字符可能不同，比如德语布局的 ] 要按 ⌥。要等真机上用其他布局验证。

## 8. 对 docs 的修改建议（这次没改 docs）

- ui-design §7 规则 1 后面加一句："Return 在项目行上等同进入项目（nav.enter），⌘→ 是它的显式键位。"
- ui-design §7 表格前加注："合并行在命令目录中拆成独立命令（如 edit.undo / edit.redo）；命令 ID 清单见 `core/daybook-core/src/commands.rs`。"
- ui-design §5.13：Things 官方的 Logbook 和 Logged Projects 都能用 "Logg" 匹配到吗？这次按英文名前缀，"Logg" 只命中「已归档项目」（Logged Projects），"Logb" 才命中日志（Logbook）。建议写明匹配规则是"名称包含查询（大小写、全角、重音不敏感），中英文名都参与"。
- design.md §2 第 5 点可以补一句："命令目录由核心导出（ID、资源键、作用域、批量、阶段），默认键位属于平台层。"
- requirements §7 的 B4 一行：退出条件可以引用本报告 §2 的测试名。
