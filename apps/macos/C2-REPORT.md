# C2 报告：录入模块（自然语言日期、全局快速添加、URL scheme 与 CLI、多行粘贴）

分支 `w-c2-entry`，基于 main `0471118`，中途两次合入 main（`cd87e5c` 的 DELIVERED_EARLY 规则、`2a7196a` 的界面修复），合并都无冲突。macOS 27.2（arm64），Swift 6.4.4，cargo 1.97.1（rustup），.NET 11。

提交（按功能，均为先写测试、看到失败再实现）：

| 提交 | 内容 |
|---|---|
| `fcd525d` | 核心 `nlp_date`：中英文词典、前缀、相对天数、时间、原文范围、无效日期不进位 |
| `7d0417e` | 核心 `quick_entry`：`QuickEntry` / `JumpStart` / `CreateTodos` 三个命令、`Core::open_url`、「允许外部添加」 |
| `4ae8692` | 新 crate `core/daybook-cli`：`daybook` 命令行 + 应用端 socket 服务；跨入口一致性测试 |
| `dc878ef` | FFI 追加导出 |
| `bb9ee5f` | 契约样例 `quick_entry.json`，Rust / Swift / C# 三个重放器 |
| `44f841d` | Mac 平台层：快速添加草稿（UX04）、⌘回车、高亮与撤回、全局快捷键录制与冲突 |
| `5021f3f` | Mac 接线：Jump Start 输入框、⌘V 粘贴、URLHandler、设置页、DELIVERED_EARLY、Info.plist |
| `5902a81` | 启动时装好 URL 处理者、快速添加、CLI socket；首次录制提示 |
| `bedb505` | ⌘V 经 CommandRouter 到 `edit.paste` 的按键路径测试 |

## 1. 测试汇总

```
$ cd core && cargo test --no-fail-fast          # cargo 1.97.1
合计 passed 214, failed 0, ignored 3（3 个是基准，原本就 ignored）   # 原 159
  新增：nlp_date 22 + 单测 1 · quick_entry 13 + 单测 2 · daybook-cli cli 7 + same_input_every_entry 2
        · ffi_entry 5 · 契约重放（5 份样例，仍是 1 个测试）
  其余 +3 来自合入 main 的 commands.rs 新测试
$ cargo clippy --all-targets -- -D warnings     → Finished，无警告
$ cargo fmt --check                             → 无差异

$ scripts/build-xcframework.sh && cd apps/macos && swift test
DaybookSidebarTests    19 · DaybookQuickFindTests 16 · DaybookPlatformTests 37（原 22，新增 15）
DaybookListTests       63（main 新增的 6 个）· DaybookCoreTests 2 · DaybookCoreStoreTests 54（新增 6）
DaybookCommandsTests   35 · DaybookAppTests 28（新增 EntryWiringTests 8）
TOTAL 254（合并 main 之后跑），failures 0      # 原 212；C2 新增 29，其余来自 main
swift build：我们自己的模块 0 个 warning（生成的绑定模块是 Swift 5 模式，不计）

$ scripts/csharp-binding-smoke.sh
C# 调用 Rust 核心成功：买猫粮 -> completed，收到 2 次变更通知
Total tests: 26, Passed: 26                     # 原 25；契约重放多了 quick_entry.json

$ scripts/app-smoke.sh   → app smoke: ok（输出见 §8）
```

变异检查（故意改坏、看到测试变红后恢复）：
- 粘贴时不把新行依次接在上一行后面：`paste_is_one_command_and_one_undo` 变红。
- `open_url` 不检查「允许外部添加」：`external_add_is_off_until_allowed` 变红。
- URL 入口丢掉解析出的提醒时刻：`the_same_input_gives_the_same_task_from_every_entry_point` 报 `wed 8pm: quick add vs URL scheme`。
- 契约样例里把 20:00 改成 21:00：Swift 重放器报 `quick_entry.json step 1: item reminder_time = "20:00", expected 21:00`。

## 2. 退出条件

### 2.1 同一输入跨入口一致

**四个入口调同一个核心函数**：
- 快速添加：`Command::QuickEntry`，`parse_title = true`。
- Jump Start 输入框：`Command::JumpStart`。
- URL scheme：`Core::open_url` 内部走 `Command::QuickEntry`，`when=` 交给 `nlp_date::parse_when`。
- CLI：把参数拼成同一个 `daybook://add?…`，经 socket 交给应用里的 `open_url`。

日期解析只有 `core/daybook-core/src/nlp_date.rs` 一份。Swift 不解析日期，只显示核心返回的范围。

**测试**：`core/daybook-cli/tests/same_input_every_entry.rs`
- `the_same_input_gives_the_same_task_from_every_entry_point`：28 个中英文输入（today、tom、tonight、someday、mon、sat、next fri、dec 5、aug 1、in 4 days、wed 8pm、tomorrow 8:30am、8pm、今天、明天、后天、今晚、某天、周三、下周三、3号、12月5日、8月1日、4天后、周三 20点、明天 下午3点、2027-01-08 等）。每个输入分别经快速添加、Jump Start、`daybook://add`、CLI（真实的参数解析 + 真实的 socket 往返）各建一次，比较标题、When（含今晚）和提醒时刻，必须完全相同。
- `invalid_dates_are_refused_the_same_way_everywhere`：2月30日、feb 30、25点。快速添加保留原文进收件箱；另外三个入口都返回 `invalid_argument`。

Swift 侧用的是同一条核心路径：
- `QuickAddPanelControllerTests.testReturnCreatesTodoWithTheParsedDateAndHides`：面板 → 核心 `QuickEntry`；
- `EntryWiringTests.testJumpStartTextFieldPreviewsAndApplies`：Jump Start 文本 → 核心 `JumpStart`。

### 2.2 粘贴一次撤销

`Command::CreateTodos`，命令 ID `edit.paste`：一个事务、一个撤销组。
- 核心：`quick_entry.rs::paste_is_one_command_and_one_undo`。粘贴 3 行到项目里选中行下方，顺序正确，撤销标签是 `edit.paste`，一次撤销回到只有原来那一行，重做恢复。
- 核心：`blank_paste_changes_nothing`。全是空行或符号时不进撤销栈。
- Swift 数据源：`CoreTaskStoreEntryTests.testPasteCreatesOneTaskPerLineInTheCurrentListAndUndoesAtOnce`。
- 应用：
  - `EntryWiringTests.testPasteCommandCreatesOneTaskPerLineBelowTheSelection`：⌘V 后选中粘贴出的行，一次 ⌘Z 回到 `[A, Z]`；
  - `testCommandVInTheListRoutesToPaste`：真实 CommandRouter 把列表焦点下的 ⌘V 分派到 `edit.paste`，文本编辑时不分派。
- 契约样例 `quick_entry.json` 第 14–18 步：三个重放器都校验粘贴、撤销标签和一次撤销。

## 3. T19 每种写法 → 测试（`core/daybook-core/tests/nlp_date.rs`，D = 2026-12-18 星期五）

| T19 写法 | 测试 |
|---|---|
| 今天、明天、后天 | `chinese_relative_days` |
| today、tomorrow | `english_relative_days` |
| 周三 / 下周三（含星期、礼拜） | `chinese_weekdays_this_and_next_week`（周一注入：周三 = 本周三，下周三 = 下个自然周） |
| mon、next fri | `english_weekdays_and_next` |
| 3号 | `day_of_month`（已过则下个月，20 日未到则本月） |
| 12月5日、dec 5（及 8月1日、aug 1） | `month_and_day_roll_to_next_year_when_past` |
| 今晚、tonight、某天、someday | `tonight_and_someday` |
| 前缀：tom → 明天、sat → 周六（及 thurs、tod、som） | `prefixes_match_a_single_word`；`some`、两个字母以内的词、Saturn、decide 都不算（另有 `common_words_are_not_dates`） |
| 相对天数：4天后 / in 4 days（及 2周后 / in 2 weeks） | `relative_day_counts` |
| 时间：周三 20点 / wed 8pm / 明天 下午3点（及 9点半、8:30am、12am、19:15、今晚8点） | `times_set_a_reminder` |
| 只有时间时默认今天（ui-design §5.3） | `time_without_a_date_means_today` |
| 带时间即设置提醒 | 核心 `quick_entry_uses_the_parsed_when_and_time`、`jump_start_text_sets_when_and_reminder_on_the_selection` 断言 `reminder_time` |
| 高亮（返回原文范围） | `spans_cover_the_recognized_text_in_order`；FFI 按 UTF-16 `parse_date_reports_utf16_ranges`；面板 `testRecognizedSpansAreHighlightedAndPreviewed` |
| 可撤回为纯文本 | `reverted_spans_stay_plain_text`；面板 `testUX10RevertingAHighlightSavesThePlainText` |
| 按 locale 注册词典 | `lexicons_are_registered_per_locale`。框架在 `nlp_date.rs`，词典是 `nlp_date/zh.rs`、`en.rs`、`common.rs`，新增语言只加一个文件并在 `LEXICONS` 注册 |

另外：
- `iso_dates`：2027-01-08。
- `only_the_first_date_and_time_are_used`：第二个日期留在标题里。
- `someday_does_not_take_a_time`。
- `strict_parse_needs_the_whole_text`：Jump Start 和外部入口按整段解析，"fri lunch" 报错，不猜。

## 4. UX04、UX10

| 场景 | 测试 | 结果 |
|---|---|---|
| UX04：输入后 Esc，再唤起，再明确丢弃 | `QuickAddStateTests.testEscapeHidesAndKeepsTheDraftForTheNextShow`、`testDiscardClearsTheDraftAndHides`；真实面板 + 真实核心：`QuickAddPanelControllerTests.testUX04EscapeKeepsTheDraftAndDiscardClearsIt` | 通过。Esc 后核心里没有任务；再唤起时标题、备注和撤回过的片段都还在；丢弃后再打开为空 |
| UX04「焦点返回原应用」 | 面板是 `.nonactivatingPanel`，从不激活 Daybook（`testPanelIsNonActivatingFloatingAndCanTakeKeyboard`），所以隐藏后键盘自然回到原应用 | 需人工确认，见 §7 |
| UX10：「2月30日交报告」 | 核心 `invalid_dates_are_rejected_and_kept_in_the_title`、`ux10_invalid_date_and_reverted_prefix_are_saved_as_text`；面板 `testRecognizedSpansAreHighlightedAndPreviewed`（不高亮成日期，标为无效） | 通过。标题原样「2月30日交报告」，进收件箱，`rejected` 指出「2月30日」，界面加红色下划线并提示 |
| UX10：`tom` 撤回识别 | 核心 `reverted_spans_stay_plain_text`、`ux10_…`；面板 `testUX10RevertingAHighlightSavesThePlainText`；契约样例第 4、5 步 | 通过。标题 `tom`，不加日期 |

## 5. URL scheme 与 CLI

| 要求 | 证据 |
|---|---|
| `daybook://add?title&when&deadline&list`、`daybook://show?id` / `?view` | 核心 `external_add_is_off_until_allowed`、`show_urls_are_read_only_and_always_allowed`；应用 `EntryWiringTests.testOpeningURLsRevealsTasksAndRespectsTheSetting`（show 定位到项目里的任务，add 后定位到计划里的新任务） |
| **写操作默认关闭** | 核心 `external_add_is_off_until_allowed`：未打开时返回新错误码 `external_add_disabled`，收件箱和计划都为空；FFI `open_url_respects_the_setting_and_notifies`；CLI `the_binary_talks_to_a_running_server_and_reports_errors`；设置开关 `testSettingsToggleExternalAdd`；真实应用见 §8 |
| **参数非法返回明确错误** | `malformed_urls_are_rejected_with_a_reason`：11 种情况都返回 `invalid_argument`，消息里点名出错的部分（scheme、action、缺 title、未知参数 `color`、`when=banana`、2月30日 "not a date"、参数重复、坏的 `%` 转义、`tags`、show 缺 id、未知视图）；`bad_fields_are_clear_errors_and_write_nothing`：未知列表报 `not_found`，同名项目和领域报 `invalid_argument`；CLI 参数错误退出码 2（`bad_arguments_exit_with_usage_errors`），应用拒绝退出码 1，stderr 是 `daybook: <code>: <message>` |
| **应用未运行时不另开写者** | `without_a_running_app_the_cli_fails_and_touches_no_library`：退出码 3，提示"Daybook is not running"，数据目录里**一个文件都没有创建**。CLI crate 不依赖数据库打开（只用 `daybook_core::quick_entry::encode`），设计上就不能自己写 |
| 同一数据目录只有一个 socket 服务者 | `a_second_server_on_the_same_socket_is_refused`（另有崩溃留下的旧 socket 文件不挡下次启动）；FFI `ipc_server_forwards_cli_requests_to_the_open_core`（第二次 `start_ipc` 返回 `already_running`）；真实应用见 §8 |
| CLI 新建会通知界面 | FFI `ipc_server_forwards_…`；Swift `CoreTaskStoreEntryTests.testCLIRequestsThroughTheSocketReachTheMainThreadListeners`：socket 请求在后台线程执行，变更切回主线程投递 |

CLI 用法（打包在 `Daybook.app/Contents/MacOS/daybook-cli`，可以 `ln -s` 成 `daybook`）：

```
daybook add <title> [--when <text>] [--deadline <text>] [--list <name|id>] [--notes <text>] [--json]
daybook show <inbox|today|upcoming|anytime|someday|logbook|trash> | daybook show --id <uuid>
```

协议：数据目录里的 `daybook.sock`（权限 0600），一行请求、一行 JSON 回复。请求就是 URL scheme 的链接，所以 URL 和 CLI 没有两套参数。

## 6. 新增命令与 FFI 导出

**核心命令**（`enum Command` 末尾、`Undo` 之前追加）：

| 变体 | 命令 ID | 说明 |
|---|---|---|
| `QuickEntry(EntryInput)` | `todo.create`（复用，含义相同） | 快速添加 / URL / CLI 的新建。先校验全部字段，任何一项不合法都不写 |
| `JumpStart { ids, text }` | `when.jump_start`（复用，M1 已登记） | 整段文字是日期，批量、一个撤销组 |
| `CreateTodos { text, target, after }` | `edit.paste`（复用，M2 已登记） | 多行粘贴 |

目录：`commands::DELIVERED_EARLY` 末尾追加了 `quick_add.show`、`edit.paste`，`catalog.json` 已重新生成。里程碑字段没改，`CURRENT_MILESTONE` 没动。Swift 的 `testEveryEnabledCatalogCommandIsHandled` 通过：两条命令在 `AppCommandHandler` 里都有处理函数。

新错误码 `external_add_disabled`（`ErrorCode` 末尾追加）：
- FFI `error_codes()` 的穷举 match 补上；
- Swift `Localization/{en,zh-Hans}.json` 和 C# `ErrorText.cs` 补了文案，两端"每个错误码都有文案"的测试通过。

键位：`MacKeymap.swift` **没有改**。`edit.paste` 早已绑定 ⌘V；`quick_add.show` 早已在 `unboundByDesign` 里（首次启用时录制）；`when.jump_start` 是 M1 的 ⌘S。

**FFI 追加导出**（`core/daybook-ffi/src/lib.rs`）：

| 导出 | 说明 |
|---|---|
| `FfiCommand::QuickEntry { title, notes, when, deadline, list, parse_title, ignored }` | |
| `FfiCommand::JumpStart { ids, text }` | |
| `FfiCommand::CreateTodos { text, target, after }` | `target` 同 `Create` |
| `DaybookCore.parse_date(text, ignored) -> FfiDateParse` | `title / when / date / reminder_time / spans / rejected`；范围是 **UTF-16 下标**（Swift NSString、C# string） |
| `DaybookCore.open_url(url) -> FfiUrlOutcome` | `kind`：`created` / `show_item` / `show_view` |
| `DaybookCore.set_external_add_allowed(bool)`、`external_add_allowed()` | 存在现有的 `settings` 表，**没有新迁移** |
| `DaybookCore.start_ipc(socket) -> IpcServer`、`IpcServer.stop()` | 已有服务者时返回 `already_running` |

`csharp-binding-smoke.sh` 照常通过（26/26）。

## 7. 需要人工验证的步骤

我没有亲手按过快捷键、看过面板，也没有用读屏听过。以下步骤需要人来做：

**准备**（不动正式数据）：
```sh
scripts/build-daybook-app.sh
open -n --env DAYBOOK_DATA_DIR=/tmp/daybook-c2 apps/macos/build/Daybook.app
```

1. **首次录制**：切到 Daybook 时，主窗口上应弹出一个表单式提示（启动时不弹，免得抢前台）。
   - 选「录制快捷键」会打开设置 →「快速添加」页；
   - 点「录制快捷键」后按 ⌃⌥Space，标签显示 `⌃⌥Space`；
   - 再录一次 ⌘Space 或 ⌃Space：应提示「已被系统或其他应用占用，保留原来的快捷键」，标签仍是 `⌃⌥Space`；
   - 只按字母不带修饰键：提示需要 ⌘ ⌥ ⌃；
   - 重新打开应用：选「跳过」后不应再提示。
2. **全局快捷键手感**：切到别的应用（比如 Safari）再按快捷键。
   - 面板应在屏幕上 1/3 处居中弹出，可以直接打字，Safari 不失去激活状态（菜单栏仍是 Safari）；
   - Console.app 过滤 `daybook:`，看 `quick add focus …ms` 的数值。
3. **高亮与撤回**：
   - 输入「买牛奶 明天 下午3点」：「明天」「下午3点」应有 accent 底色，下方显示「→ 2026-12-xx · 提醒 15:00 · 点高亮可以改回纯文本」；
   - 点「明天」这段高亮应变回普通文字，预览随之改变；
   - 输入「2月30日交报告」：「2月30日」应是红色下划线，预览说明不是有效日期。
   - 注意：点击撤回依赖字段编辑器对链接属性的点击回调，我只测了 `revertHighlight(at:)` 这条逻辑路径，**没有验证真实鼠标点击能触发**。如果点了没反应，见 §9 第 2 条。
4. **回车 / ⌘回车 / Esc / 丢弃**：
   - 回车：保存并关闭，主窗口的收件箱或计划立即出现新任务；
   - ⌘回车：保存后面板留着、输入框清空；
   - Esc：面板消失、不建任务；再按快捷键，刚才的文字还在；
   - 「丢弃草稿」目前**没有按钮**，只有 `discardDraft()` 接口，见 §9 第 1 条。
   - 面板隐藏后，键盘输入应回到原应用（UX04）。
5. **Jump Start**：
   - 选中任务按 ⌘S，顶上的输入框应有焦点；
   - 输入 `tom` 显示「→ 2026-12-xx 回车确认」，输入 `wed 8pm` 多出「提醒 20:00」，输入 `banana` 显示「没有识别出日期」，回车时提示音、弹窗不关；
   - 输入框为空时回车，仍是选日历里的日期。
6. **⌘V**：在 Safari 复制几行带 `-` / `1.` 的列表，回到 Daybook 的某个项目，选中一行按 ⌘V。
   - 每行一个任务，排在选中行下面并被选中；一次 ⌘Z 全部撤回；
   - 在任务卡片的标题或备注里按 ⌘V，应是普通文本粘贴。
7. **URL scheme**（会交给系统里登记的 Daybook，如果装了正式版要注意是哪一个在响应）：
   - 设置 →「集成」默认关着。`open "daybook://add?title=test"` 应弹出「已关闭从其他应用添加…」；
   - 打开开关后再试，任务出现并被选中；
   - `open "daybook://show?view=upcoming"` 切到计划。
8. **CLI**：
   ```sh
   APP=apps/macos/build/Daybook.app
   DAYBOOK_DATA_DIR=/tmp/daybook-c2 $APP/Contents/MacOS/daybook-cli add "写周报" --when "fri 8pm"
   ```
   打开「允许外部添加」后应打印新任务 ID，主窗口立即刷新。退出应用后再跑一次：退出码 3，提示应用没在运行。
9. **VoiceOver**：面板的标题框、备注、预览行有 accessibility 标签；Jump Start 输入框读作「Jump Start」。高亮是否被读出没有验证。

## 8. 真实应用的试运行（日志证据）

用临时数据目录启动 `apps/macos/build/Daybook.app`（`open -n -g --env DAYBOOK_DATA_DIR=…`），用打包的 `daybook-cli`：

```
--- app not running:
daybook: Daybook is not running (…/data/daybook.sock: No such file or directory (os error 2)). Open Daybook.app and try again.
exit=3          （临时目录里没有任何文件被创建）
--- 启动后，gate off:
daybook: external_add_disabled: external add is turned off; enable it in Settings > Integrations
exit=1
--- 退出应用，在 settings 表写 external_add=on（等同于设置里打开开关），重新启动，gate on:
{"id":"01a28ed4-1dc6-7676-8e81-491b85f5c982","kind":"created","ok":true,"view":null}
exit=0
--- bad when:
daybook: invalid_argument: invalid argument: `2月30日` is not a date
exit=1
--- unknown list:
daybook: not_found: item not found: nope
exit=1
--- 同一数据目录再启动第二个实例（open -n）：
first : daybook: cli socket …/data/daybook.sock
second: daybook: cli socket unavailable: StoreError(code: "already_running", …)
```

Info.plist：`CFBundleURLTypes` → `daybook`（`PlistBuddy` 读出）。试完关掉了我启动的所有进程，删除了临时目录。用户自己的 `~/Applications/Daybook.app` 进程没碰。

## 9. 未解决的问题

1. **「丢弃草稿」没有界面入口**。状态机、控制器（`discardDraft()`）和测试都有，文案 `quick_add.discard` 也有，但面板上没放按钮或菜单项。建议在面板上放一个小按钮，或者 ⌘⌫。
2. **点击高亮撤回只测了逻辑**：高亮片段带 `.link` 属性，由字段编辑器的 `textView(_:clickedOnLink:at:)` 转给 `revertHighlight(at:)`。单行 NSTextField 的字段编辑器点击链接的行为没有在真机上验证过。若不行，备选方案是在预览行上为每个片段放一个"改为文字"按钮。
3. **第二个应用实例**仍会打开同一个库并运行（B5 就是这样，`open -n` 可以强制），只是拿不到 CLI socket。是否让第二个实例激活第一个后退出，属于产品决定。
4. **`applicationShouldTerminateAfterLastWindowClosed` 仍返回 true**：关掉主窗口应用就退出，全局快捷键和 CLI 也随之失效。Things 关窗口后仍在后台，建议改为 false（并提供菜单栏图标，design.md §5 的 NSStatusItem），这次没改。
5. **用 `pkill`（SIGTERM）结束应用时 socket 文件会留下**（`applicationWillTerminate` 不会运行）。下次启动时会检测到连不上并替换，不影响使用。
6. **「允许外部添加」关闭时，所有 add 请求先报 `external_add_disabled`**，不再校验参数。这样不会对未授权的调用方泄露任何信息，代价是用户在打开开关之前看不到参数错误。
7. **`tags=` 参数**：T25 列了 `tags`，但标签命令属于 C3，现在返回 `invalid_argument: tags are not supported yet`。C3 合入后在 `quick_entry::parse_url` 和 `create` 里接上。
8. **Windows 侧**：只更新了 C# 的契约重放器和错误文案，WinUI 的快速添加和 URL 协议注册要等 Windows 工程。命名管道版的 socket 服务（design.md §9.1）没做，`daybook-cli` 目前只支持 Unix socket。
9. **CoreTaskStore 的新方法放在 `CoreTaskStore+Entry.swift`**（同一模块的 extension），没有改 `CoreTaskStore.swift` 本身，以减少和 C1、C3 的合并冲突。`TaskRow` 没有提醒字段，另加了 `reminderTime(of:)`。
10. **歧义先预览再确认**（design.md §4.7）：快速添加和 Jump Start 都先预览，但核心没有"多种解读"的概念，只取第一个日期和第一个时间（`only_the_first_date_and_time_are_used`）。没有见到需要多选的例子，所以没做。

## 10. 对 docs 的修改建议（这次没改 docs）

- design.md §9.1：
  - 写明 CLI 的 socket 是数据目录里的 `daybook.sock`（0600），协议是"一行 URL 请求、一行 JSON 回复"，CLI 把参数原样拼成 URL scheme 的链接；
  - 退出码：0 成功，1 应用拒绝，2 用法错误，3 应用未运行；
  - "未运行时启动同一写入宿主"现在的实现是报错退出，不自动启动应用。建议改成"报错并提示打开 Daybook.app"，或者明确要求 CLI 用 `open -g` 拉起应用再重试。
- design.md §9.1 / requirements T25：写明「允许外部添加」同时管 URL 和 CLI 的写操作，`show` 不受限制。新错误码 `external_add_disabled`。
- design.md §4.5：`NlpDate.parse()` 的实际接口是 `nlp_date::parse(text, today)` 加 `parse_ignoring(…, ignored)`（撤回）。整段解析用 `parse_when`（Jump Start、外部入口）。返回的范围在 FFI 是 UTF-16。
- design.md §7 第 3 条：契约样例的步骤类型新增 `item` / `expect_item`；`expect_change.ids` 可省略；`todo.create` 带 `parse_title` 等字段时是 QuickEntry。
- ui-design.md §5.5：补「Esc 隐藏保留草稿、丢弃草稿的入口」和「点高亮改回文字」。
- ui-design.md §7：首次录制在用户第一次切到 Daybook 时提示，而不是启动时（避免后台启动抢前台）。
- design.md §6：仓库结构里 `daybook-cli/` 已经存在；应用包里的 CLI 位置是 `Contents/MacOS/daybook-cli`。

## 11. 与 C1 合并

`git merge main`（main 在 `79a9638`，含 C1 重复任务），没有 rebase。8 个文件 21 处冲突，全部是两边在同一位置追加。处理原则：两边都保留，C1 的在前，C2 的在后，不改任何一边的行为。

**冲突怎么解的**

| 文件 | 处理 |
| --- | --- |
| `daybook-core/src/commands.rs` | `DELIVERED_EARLY`：先放 C1 的 8 个 `repeat.*`，再放 `quick_add.show`、`edit.paste` |
| `daybook-core/src/lib.rs` | `pub mod quick_entry;` 与 `mod repeat;` 都保留；`Command` 变体先放 8 个重复命令，再放 `QuickEntry`/`JumpStart`/`CreateTodos`；`id()` 同序；`impl Core` 里先放 C1 的 `repeat_*`、`occurrences_between`、`debug_*checklist`，再放 C2 的 `open_url`、外部添加开关、`parse_date`。有两处冲突切在变体或函数中间，补了缺的 `},` 和 `}` |
| `daybook-core/src/ops.rs` | `targets()`：`JumpStart { ids }` 仍跟在 `Restore` 后面，C1 的单 ID 和多 ID 两组分支照原样放后面；`apply()`：先放 C1 的 `repeat::apply` 分支，再放 C2 的三个分支 |
| `daybook-ffi/src/lib.rs` | `FfiCommand` 变体和转换：C1 在前，C2 在后 |
| `tests/commands.rs` | import 合并成 `CreateTarget … RepeatMode, RepeatSpec`；穷举 match、变体样本、批量标志列表都两边保留 |
| `tests/contract_fixtures.rs`、Swift、C# 的 `ContractFixtureTests` | `view` 步骤用 C1 的写法（`expect_rows_where` 或 `expect_sections`），后面接 C2 的 `item`/`expect_item` 分支；命令表先放 C1 的 `when.set`、`repeat.*`，再放 `when.jump_start`、`edit.paste`；C# 的 `CheckDates`（C1）和 `Expected`（C2）两个辅助方法都保留 |

`catalog.json` 自动合并成功。

**冲突以外的交互**

1. **Jump Start 改模板的日期没被拒绝（已修）**。C1 在 `ops::run` 里调 `repeat::check`，拒绝对模板执行 `when.*`、截止日、取消、重开。但 `JumpStart` 不在这份名单里，而它内部的 `SetWhen` 走的是 `Ctx::run → apply`，不再经过 `check`，所以合并后 Jump Start 能改模板的日期和提醒。新测试 `jump_start_on_a_repeating_template_is_rejected_like_when_set` 先失败，在 `repeat::check` 的日期命令分支加上 `Command::JumpStart { .. }` 后通过。测试也覆盖了混选的情况（一个普通任务加一个模板）：整个命令失败，两项都不变，撤销栈也不变。
2. **快速添加、外部入口、粘贴不会产生模板**。模板只能由 `SetRepeat` 产生（`repeat.rs` 里唯一写 `is_template = 1` 的地方），`ops::create` 不设这个字段。新测试 `quick_entry_and_paste_never_create_templates`：解析标题、带备注的快速添加、两行粘贴，结果都是 `repeat == None`，`repeat_templates()` 仍然只有 1 个。按名称找 `list=` 时跳过模板项目（`resolve_list` 原本就带 `is_template = 0`），所以用模板项目的名字会得到 `not_found`。按 ID 往模板项目里添加子任务不拦，和 C1 的 `todo.create` 一致。
3. **命令目录**：用 `DAYBOOK_UPDATE_FIXTURES=1 cargo test --test commands` 重新导出，和自动合并的结果逐字节一致：共 86 条，启用 72 条。Rust 的 `exported_catalog_fixture_matches_the_catalog`、`delivered_early_*`，Swift 的 `testCatalogFromTheFFIMatchesTheBundledCatalog` 都通过。
4. **Swift**：C1 给 `TaskRow`/`DayReport` 加的字段有默认值，给 `AppWindowActions` 加的方法，C2 的代码都不需要改就能编译。`testEveryEnabledCatalogCommandIsHandled` 通过。

**测试（合并后全部重跑）**

- `cd core && cargo test --no-fail-fast`：32 个测试二进制（含 doc-test），通过 268，失败 0，忽略 3
- `cargo clippy --all-targets -- -D warnings`：无警告；`cargo fmt --check`：通过
- `scripts/build-xcframework.sh && cd apps/macos && swift test`：8 个测试包共 274 个，失败 0，跳过 1（`NewTaskUserPathTests`，因为屏幕锁定，属预期）
- `scripts/csharp-binding-smoke.sh`：27/27 通过
- `scripts/app-smoke.sh`：12 项 `smoke ok`，后台启动正常，最后输出 `app smoke: ok`（全程用临时数据目录，没碰 `~/Applications/Daybook.app`）
