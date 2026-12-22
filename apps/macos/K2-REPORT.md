# K2：提醒走 Jump Start、只有时间的候选、行上悬停的日历

分支 `k2-reminders-jumpstart`，从 main `95955b1` 开出，中途合入了 main `cb4d6ef`（K1）。没有推送，也没有合并进 main。

## Things 怎么做（查证）

| 问题 | Things | 依据 |
|---|---|---|
| 怎么设提醒 | 「A reminder is set via When」：在任务里点日期 → **+ Add Reminder** → 输入时间 → Done；或者直接用自然语言（tomorrow at 2pm、tonight 8pm）；选中的任务按 ⌘S 也行 | 文章 2803585「Using Reminders」（curl 取，2026-12-22），2803579 |
| 单独的提醒对话框 | 没有 | 同上 |
| 截止日的提醒 | 没有 | 2803585 Q&A |
| Jump Start 的最后一行 | 灰色「＋ Add Reminder」 | `when-picker-mac.jpg`、`scheduling-mac-sheet.jpg` |
| 只有时间（「15pm」） | 「15pm」不是合法的 12 小时制写法。Things 的自然语言输入比较宽松，所以决定和它一样按 15:00 理解；「15am」仍然不算时间 | 决定写进了 `docs/things-reference/README.md` |
| 行上悬停的日历 | 鼠标停在一行上时，复选框左边出现灰色小日历，点了打开这一行的 When | 用户的「今天」截图 |

## 做了什么

### 1. 去掉 ReminderPicker，提醒走 Jump Start
- 删掉了 `DaybookList/ReminderPicker.swift`、`DaybookApp/ReminderPickerController.swift`、`ReminderPickerModelTests`，还有 `PopoverKind.reminder`、`pickReminder(for:)`、`JumpStartModel.Outcome.reminder`、`DatePickerController.Choice.reminder`，以及 `reminder.picker.*`、`reminder.chip`、`card.remove_reminder` 这些文案。
  还在用的提示条拆成了单独的文件：`ReminderBanner.swift`、`ReminderBannerText.swift`，测试是 `ReminderBannerTextTests`。
- `reminder.set`（⇧⌘A、菜单「添加提醒…」）现在打开 Jump Start，并直接停在「添加提醒」那一步：
  - 收起的行：行下面弹出 DatePanel；
  - 打开的卡片：用卡片自己的日期输入框。
- Jump Start 里点「＋ 添加提醒」不会关掉面板，而是在原面板里换成输入时间：选项收起，输入框提示「输入时间：3pm、20:00、下午3点」，只列带时间的建议。
  - 回车把候选的规范文字交给核心的 `when.jump_start`：日期和提醒是一条命令，一次撤销。
  - 从那一行进来的，按 Esc 回到选项；⇧⌘A 打开的，按 Esc 关掉面板。
- 项的日期在以后时，提醒落在那一天：界面把日期写在时间前面，比如「2027-01-05 9」→ 那天 09:00 / 21:00，日期不变。项的日期是今天时照常给三天。
- 已经有提醒时，那一行显示「🔔 提醒 15:00」。「清除」去掉日期，核心同时清掉提醒（UX06，原有行为）。
- 第一次设提醒时请求通知权限（用户操作之后，不在启动时）。权限请求原来在 ReminderPicker 里，现在挪到 `apply(_:toWhenOf:)`。
- 核心的提醒 API（`reminder.set` / `reminder.clear` 命令、`ReminderEditing`）和 ReminderService 都没有改，`reminder.clear` 照旧。

### 2. 只有时间的候选（核心 `nlp_date::candidates_at`）
- `Clock` 新增可选的 `now()`（本地 `HH:MM`），系统时钟、`FixedClock`、`ManualClock::at` 都实现了。FFI 的 `open_in_memory(day, time)` 原来不用 `time` 参数，现在接上了，不是 `HH:MM` 时返回 invalid_argument。`Core::parse_date_candidates` 有时刻时走 `candidates_at`。
- 只有时间（3pm、15:00、15pm、下午3点、15点、at 3pm）时给三条：今天（那个时刻还没过）、明天、后天，标签分别是 today / tomorrow / date。
  右边一列和其他建议一样：「2026年12月18日 周五」「2 天后」。
- 单独的数字「9」：先是日子（这个月的 9 号、9 天后），后面再给三天的 9 点。没说上下午的 1–11 点，如果今天上午已经过了，今天这一条给晚上那个点（21:00）。「上午9点」明确说了上午，今天过了就不给今天。截止日模式丢掉时间，并标明 `time_ignored`。
- 「13pm」到「23pm」按 24 小时制理解；快速添加里的解析也一样（「开会 15pm」→ 提醒 15:00）。
- 共享样例：新增 `core/fixtures/contract/time_candidates.json`（时钟 16:00），Rust、Swift、C# 三边都回放。
  `date_candidates.json` 里「2p」「下午2点」两步改成三条候选。Rust 的回放器现在读样例的 `clock.time`。

### 3. 行上悬停的日历（`TaskCellView.hoverDateButton`）
- 收起的任务行在鼠标进入时，复选框左边的空白里出现 12pt 的官方 `when` 符号，颜色是 `Theme.fg2`（灰）。
  点了就选中这一行，发 `when.jump_start`，和 ⌘S 是同一条命令，DatePanel 挂在这一行下面。
- 拖动时（draggingSession 开始到结束）、分组标题、预测期次、打开的卡片、日志和垃圾箱里都不显示。
- 读屏：这一行多一个自定义操作「计划…」（英文是「When…」），条件和上面一样。悬停按钮本身不进读屏。
- TaskRowView 里的改动只限于 TaskCellView，SectionHeaderView 没有动。

## 测试（先写测试，看着它失败，再实现；关键的几处做了回退检查）
- 核心 `tests/nlp_candidates.rs` 新增 8 条：三天、已过不给今天、15pm、单独数字、截止日、没有时刻、往返 Jump Start、日期在前。
  回退检查：把「已过」的判断去掉，样例和单元测试变红；把 15pm 的分支去掉，也变红。
- Swift：
  - `HoverDateIconTests`（6 条）：鼠标进出、位置在复选框左边、官方符号和灰色、点了选中这一行并按这一行的矩形挂面板、标题 / 日志 / 垃圾箱 / 拖动 / 打开的卡片里都没有、读屏操作。
  - `ReminderWiringTests`：⇧⌘A → Jump Start 的提醒步骤；主窗口里打「3pm」→ 三条 → 回车写进日期和提醒、一次撤销、请求权限；已有日期的项落在那一天；今天的项照常三天；已有提醒的那一行写「提醒 09:00」，清除；Jump Start 里打「15pm」；没有 ReminderPicker 这个类型，也没有 `.reminder` 这种弹窗。
  - 其余改动的测试：PopoverAnchor、JumpStartPicker、JumpStartModel。
  - 回退检查：mouseEntered 不显示、⇧⌘A 不进提醒步骤、日期前缀关掉、今天的项锁在今天，这几处改坏后都变红。

## 检查结果（合入 main cb4d6ef 之后）
- `cd core && cargo test --no-fail-fast`：406 通过，0 失败，3 忽略（原来就有）。`cargo clippy --all-targets -- -D warnings`、`cargo fmt --check` 都干净。
- `scripts/build-xcframework.sh && cd apps/macos && swift test`：连跑两次，都是 289 个测试全部通过。
  跳过的都是截图探针（设了环境变量才跑）。这两次屏幕没有锁，CardLayout、NewTaskUserPath、PopoverAnchor 的屏幕测试都真跑了。
  合并之前的一次完整运行里，有一个 `MoveMenuTests.testTheMovedOutBarGoesAwayOnOKOnTheNextActionAndByItself` 失败：它等 50ms 的计时器，0.3 秒后检查，机器负载高时会超时。这个文件我没有动，之后连续 4 次完整运行都通过。
  另一个失败是 RepeatThingsTests：我的测试把界面语言改成英文后没有还原，影响了后面的测试，已在 tearDown 里还原，修好了。
- `scripts/csharp-binding-smoke.sh`：36 个测试通过（含新的样例）。
- `scripts/app-smoke.sh`：ok。

## 截图
`docs/things-reference/daybook-reminder-{1-hover,2-time,3-footer}-{light,dark}.png`（`ReminderShotProbe`，`DAYBOOK_REMINDER_SHOTS=<目录>`）：
1. 悬停的灰色日历；
2. ⇧⌘A 打「3pm」：今天、明天、后天；
3. 已有提醒的项，Jump Start 最下面是「提醒 15:00」和「清除」。

## 留给以后
- 一次选了多项、日期各不相同时，「添加提醒」按打的时间给统一的日期，不会逐项保留原来的日子。
- 在卡片的嵌入输入框里，提醒步骤不换输入框的占位文字（下拉列表里有一行灰字提示）。

## 复查（协调者看了截图之后）
1. **年份只在不是今年时写**：建议行左边和右边一列都一样。今年的写「周日 12月20日 15:00」「12月25日 周五」，明年的写「周二 1月5日 2027」，英文同理（`date_field.*_this_year` 键）。
   测试是 `DateSuggestionTextTests.testTheYearOnlyWhenItIsNotThisYear`，几个写死了旧格式的断言也一起改了。
2. **悬停的日历有空间了**：
   - 原来图标离内容区左边约 1pt，看着像被裁掉。新增了一个共用常量 `ListMetrics.leadingInset = 14`（DaybookList），没有另加别的机制。
   - 用到它的地方：行、卡片、分组标题（`TaskRowView.swift` 里只改了左边距常量）、项目分组标题（`TaskListOrganize.swift`）、列表标题、项目备注和标签栏（`OrganizeWindows.swift`）。这些一起右移，彼此仍然对齐。
   - All Projects 的行用的是同一个 TaskCellView，跟着右移。
   - 图标放在单元格里面（中途试过伸到单元格外面，会被滚动区域裁掉）。现在离内容区左边 7pt，离方框 6pt。
   - 新测试：
     - `HoverDateMarginTests`：检查今天、项目列表、收起侧边栏三种情况：离边 ≥ 6pt，离方框约 6pt，图标在单元格内。
     - `ListLeadingAlignmentTests`：检查列表标题图标、标签栏、备注、复选框一起移动并保持对齐。
     - 两个测试都做了回退检查：改坏后变红。
   - 原来列表标题图标和备注在 +18，复选框的方框和标签栏在 +12，这 6pt 的差是原有的，这次没有改。
   - 截图新增 `daybook-reminder-1-hover-project-*`（项目列表）和 `daybook-reminder-1-hover-slim-*`（收起侧边栏），其余几张也重拍了。
3. 合入了 main `9c6f4d8`（K3）。之后的检查：
   - cargo test 412 个通过；clippy、fmt 干净；
   - `swift test` 连跑两次，都是 298 个全部通过，跳过的只有截图探针；
   - C# 37 个通过；app-smoke ok。
