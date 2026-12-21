# I3：计划 / 截止日期照 Things 3 的 Mac 版（卡片里原地输入，自然语言建议）

分支 `w-i3-dates`，从 main `bcf9306` 开出，中途按协调者的通知并入了 main `e49098b`（I1 图标，快进）和 `1264169`（I2 移动，合并提交 `e0a0b43`，只有两处并列追加的冲突，两边都保留）。
没有推送，也没有合进 main。没有碰移动弹窗（I2）、侧边栏图标（I1）、卡片的标签输入框（H3），只沿用了 H3 下拉列表的样子。

## 对照

参考：articles 2803579、9780167（Mac 部分）；`docs/things-reference/README.md`「When / Deadline / natural language」；
`natural-language-mac-sheet.jpg`、`scheduling-mac-sheet.jpg`、`move-and-dates-mac-detail.jpg`、`when-picker-mac.jpg`。

| 步骤 | Things | Daybook（浅色 / 深色） |
|---|---|---|
| 点日历图标：图标原地变成「计划」输入框，下面深色的 Jump Start | natural-language 第 3 行第 1 帧、scheduling 第 1 行第 4 帧 | `daybook-when-inline-1-field-light.png` / `-dark.png` |
| 输入「1 week after mar 10」：一行建议「周三 3月17日 2027  89 天后」 | move-and-dates 下半张（「er mar 10」→「Tue, Mar 17, 2…  in 127 days」） | `daybook-when-inline-2-typed-*.png` |
| 「wed jul」：七月的每个星期三 | 文章表格 | `daybook-when-inline-3-several-*.png` |
| 旗子变成「截止日期」输入框，「10w」→「10 周后  2027年2月26日 周五」 | move-and-dates 中间（「10w」→「in 10 weeks  Mon, Jan 19, 2026」） | `daybook-when-inline-4-deadline-*.png` |
| 回车：卡片还开着，「截止：2027年2月26日  还剩 70 天」 | natural-language 第 2 行第 1 帧「Deadline: Jan 19, 2026  70 days left」 | `daybook-when-inline-5-done-*.png` |
| 收起的行上 ⌘S：选中的行下面，输入「tom 10」 | scheduling 第 3 行（「to」「tom 10」） | `daybook-when-inline-6-row-*.png` |

截图由 `Tests/DaybookAppTests/CardDateInlineShotProbe.swift` 生成（只有设置了 `DAYBOOK_WHENINLINE_SHOTS=<目录>` 才跑），下拉列表和弹窗是子窗口，探针按位置画进同一张图。
第 6 张弹窗边上的彩色描边是离屏截 NSPopover 材质的毛病（D2、E2 的探针也有），屏幕上没有。

## 做了什么

### 核心（`core/daybook-core/src/nlp_date/`）
1. **候选**：新文件 `candidates.rs`，`nlp_date::candidates(text, today, mode, day_first) -> Vec<DateCandidate>`。整段输入给一组候选，按建议的先后，最多 8 个。
   每个候选有 `when`、`time`（提醒）、`label`（今天 / 明天 / 今晚 / 某天 / 随时 / 日期 / 偏移「N 单位」）、`text`（规范写法）、`time_ignored`。
   - 框架只管切分、语法、换算、去重和模式；写法都在各语言的词典里：`common.rs`（数字、`10-3`、`10/3/2028`、ISO、`20:00`、`+`）、
     `en.rs`、`zh.rs` 各加了一个 `candidate_tokens`，注册在 `Lexicon.tokens` 里。新增语言仍是只加词典。
   - 一个位置可以有几种切法（「t」= today / tomorrow / tonight / tuesday / thursday），框架试遍整段的每种切法。
   - 语法：词；星期（单独一个、只有这一种读法时给接下来的 4 个）；下 + 星期 / 下周 / next week；月日（`jul 9`、`jul9`、`7月9日`、`10-3`）；
     偏移 `[in] N 单位 [后]`（d / w / mo / y，天 / 周 / 个月 / 年）；偏移 from / after 日期；日期 + 偏移；
     某月的星期（`wed jul` → 每一个，`3rd wed jul`、`last fri jul`、`7月第三个周三`、`7月最后一个周五`），可带年份（`… 2028`、`2028年…`）；
     时间在最前或最后（`2p`、`8am`、`下午2点`、`9点`）；日期后面单独的数字是钟点，1–11 点上午、下午都给（文章：10-3 9 → 9AM/PM）。
   - 边输入边给：最后一个词可以只是前缀（「tod…」「明」「in 10 w」）。月份至少两个字母，免得「17d」读成 12 月 17 日。
   - 区域设置的日月顺序：`day_first` 为真时「10-3」是 3 月 10 日。
   - 截止日模式：没有今晚、某天、随时（今晚算今天），丢掉时间并标出 `time_ignored`；两个钟点的候选是同一天时只留一个。
   - 不早于今天；不存在的日期（2 月 30 日、2027 年 2 月的第 5 个星期五）不给。
2. **应用候选仍是一条命令**：`text` 交给原来的 `when.jump_start`（`parse_when`），得到同一个日期和提醒，一次撤销。测试逐个验证了这个往返。
3. **旧接口不变**：`parse`、`parse_ignoring`、`parse_when`、`parse_date` 都没改。
4. **FFI（只追加）**：`DaybookCore.parse_date_candidates(text, mode, day_first) -> [FfiDateCandidate]`，
   字段 `when / day / time / label_kind / offset_count / offset_unit / text / time_ignored`。`mode` 不是 `when` / `deadline` 时报 `invalid_argument`。

### Mac
1. **卡片里原地输入**（`DaybookList/CardDateField.swift`：`DateInputBox`、`DateDropdownPanel`、`InlineDatePicker`）：
   点日历图标、旗子或已有的日期行，那个图标或那一行原地变成「计划」/「截止日期」输入框（灰底圆角、前面图标、后面 ✕，和 H3 的标签输入框一个样子），不弹系统弹窗。
   下面挂一个不抢焦点的深色子窗口，里面是嵌入模式的 Jump Start（`DatePickerController(embedded: true)`，浅色外观下也是深色）。
   打开的卡片上按 ⌘S / ⇧⌘D 也一样（`TaskListController.editDateInOpenCard`，和 H3 的 ⇧⌘T 同一个做法）。
   Esc、✕、点别处结束编辑，卡片不收起，什么都不写；Esc 后焦点回列表。重载期间输入框暂时失去焦点不算点了别处，重载后还原输入框、焦点和下拉列表。
2. **建议行**（`DatePicker.swift`：`SuggestionRowsView`）：一输入，今天、今晚、月历这些行就换成建议行。左边是图标和识别出的结果，右边灰字（`DaybookList/DateSuggestionText.swift`）：
   - 日期：「周二 3月17日 2026」/「Tue, Mar 17, 2026」，右边「127 天后」/「in 127 days」；
   - 偏移、今天、明天：「10 周后」/「in 10 weeks」，右边「2027年2月26日 周五」/「Fri, Feb 26, 2027」；
   - 带时间：「明天 10:00」/「Tomorrow at 10:00」；截止日丢掉的时间：右边「4 天后 · 截止日期不带时间」。
   - ↑↓ 选，到头停住；回车应用：When 交给 Jump Start（带提醒），截止日写日子；鼠标点一行也行。没有识别出时只有一行灰色的「没有识别出日期」，回车不写。
   - 清空输入框后选项回来，有日期时有「清除」。下拉列表缩到只有建议行那么高；最长的一行放不下时变宽；伸出窗口右边时往左挪。
3. **截止日也有输入框**：⇧⌘D 的弹窗以前只有月历，现在和 Things 一样可以输入「10w」。
4. **收起的（选中的）行**：⌘S / ⇧⌘D 仍在选中的行下面弹出（E2 的位置），改成深色，同样的建议行；多选时写到每一行（一次撤销）。
5. **清除**：卡片日期行的 ✕ 把 When 清成随时（E1 已有，测试补了）；下拉列表里有日期时有「清除」行。
6. **截止日那一行**：「截止：2026年1月19日  还剩 70 天」/「Deadline: Jan 19, 2026  70 days left」（以前是「截止：周五 12月25日」，没有年份，和 Things 不一样，改了）。
7. **输入法**：组字期间的拼音不是输入，不出建议；回车、Esc、方向键交给输入法（G1 的规则）。卡片输入框和弹窗输入框各一道检查。
8. 数据源新增 `DateEntering` 协议（`dateCandidates`、`jumpStart`），由 `CoreTaskStore`、`RecordingTaskStore` 实现。
   区域设置的日月顺序由 `DateFormatter.dateFormat(fromTemplate: "dM")` 判断。
9. 文案新增 `date_field.*`、`card.deadline_date`（中英文），只追加，没改已有的键。

## 测试（先写测试，再实现）

- **核心** `core/daybook-core/tests/nlp_candidates.rs`（13 个）：文章表格里的每一条，英文、中文各一张表（tod、tom、10-3、10-3 9、2p、17d、3w、2mo、1y、
  17d from jul9、jul9 + 17d、wed jul、3rd wed jul、3rd wed jul 2028、last fri jul、in 10 weeks、next week、tues 8am，
  今天、明天、下午2点、17天后、3周后、2个月后、1年后、下周、周三、下周三、7月第三个周三、7月最后一个周五、明天 9点、7月9日+17天）；
  几种读法；前缀；区域顺序；截止日丢掉时间；标签；每个候选经 Jump Start 往返；不存在的和过去的日期；拼音字母不当日期；列表长度；旧接口不变。
- **FFI** `ffi_entry.rs` 的 `date_candidates_cross_the_ffi`。
- **契约样例** `core/fixtures/contract/date_candidates.json`：新步骤 `date_candidates`（`text`、`mode`、`day_first`，`expect` 逐个比较、`expect_first` 只比较第一个），
  上面每条输入相对固定的今天 2026-12-18，最后把一个候选的文字交给 `when.jump_start`（一条命令、一次撤销）。在 Rust、Swift、C# 里重放，三边都过。
- **Mac**：`CardDateFieldTests`（11 个，真实的 MainWindowController、AppCommandHandler 和字段编辑器）：图标原地变成输入框、下拉列表在输入框下面；
  打字出建议、回车写进库、输入框消失、卡片还开着、一次撤销、下拉列表缩到一行那么高；时间变成提醒；Esc 和 ✕ 不收卡片、不写；点别处结束；
  旗子 → 截止日、不带时间、截止日那一行的文字；点已有的日期行原地编辑；打开的卡片上 ⌘S / ⇧⌘D；拼音；日期行 ✕ 和下拉列表的「清除」；收起的两行上 ⌘S / ⇧⌘D。
  `DateSuggestionPickerTests`（7 个）：弹窗里的建议行、↑↓、时间、截止日、没识别出、清空后「清除」回来、拼音。`DateSuggestionTextTests`（3 个）：中英文的写法和截止日那一行的日期。
- 因为行为变了而改的旧测试：`PopoverAnchorTests` 里断言卡片图标、日期行、打开卡片上的 ⌘S 弹出弹窗的 4 条，换成了 2 条
  （图标原地变成输入框、下拉列表挂在输入框下面；提醒弹窗仍挂在日期行上）；
  `JumpStartPickerTests`：预览一行换成建议行，截止日弹窗现在有输入框；`ThingsRowTests`：截止日那一行的文字。

**反向验证**：脚本每次改坏一处，跑相关的测试包，再还原，每次 600 秒超时。

| 改坏的地方 | 失败的测试 |
|---|---|
| 核心：单独的「周三」只给一个 | 契约样例（Rust 重放，第 28 步） |
| 打字不出建议 | 11 个 |
| ↑↓ 不在建议行里走 | 2 个 |
| Esc 收起卡片 | Esc 那条 |
| 截止日也带时间 | 截止日那 2 条 |
| 打开的卡片上 ⌘S 仍弹窗 | ⌘S / ⇧⌘D 那条 |
| 拼音也算输入 | 卡片的拼音那条 |
| 下拉列表没有「清除」 | 8 个 |
| 截止日那一行还是旧格式 | 2 个 |
| 建议行只写日子、丢掉提醒 | 3 个 |
| 图标照旧发命令 / 日期行照旧发命令 / 卡片不接原地编辑（各自单独改） | 0 个 |
| 卡片不接原地编辑 + ⌘S 不进卡片（两处都改） | 10 个 |

单独改「图标、日期行发命令」时没有测试失败：命令经 AppCommandHandler 照样走到 `editDateInOpenCard`，卡片里还是原地出输入框，结果一样。
单独让卡片不接原地编辑时也一样（⌘S 那条路还在）。这是两条路殊途同归，所以按「两处都改」来验证，10 个失败。

补截图时还发现了两个真问题，都修了并补了断言：打字后下拉列表还是 Jump Start 那么高（藏起来的选项仍占高度，加了「缩到一行」的断言），
下拉列表伸出窗口右边。

## 运行结果

- `cd core && cargo test --no-fail-fast`：386 个通过，0 失败，3 个忽略（原来就有的）。`cargo clippy --all-targets -- -D warnings`、`cargo fmt --check` 通过。
- `scripts/build-xcframework.sh && cd apps/macos && swift test`：跑了两遍，两遍 8 个测试包全绿
  （Sidebar 26、QuickFind 16、Platform 93、List 215、Core 2、CoreStore 67、Commands 41、App 180）。
  **屏幕亮着、没锁**：需要屏幕的测试都真的跑了（5 个 `CardLayoutTests`、`NewTaskUserPathTests`、`PopoverAnchorTests.testOnScreenThePopoverTouchesTheSelectedRow`）。
  App 里跳过的 12 个全是没设置环境变量的截图探针（新加的 `CardDateInlineShotProbe` 和 I2 的 `MoveMenuShotProbe` 也在里面）。
- `scripts/csharp-binding-smoke.sh`：通过，34 个 C# 测试全过（包括新的 `date_candidates.json`）。
- `scripts/app-smoke.sh`：通过（`app smoke: ok`；临时目录、临时数据，没碰 `~/Applications/Daybook.app` 和用户数据）。

## 没做 / 留意

- **收件箱里的项设截止日**会移到随时：这是核心原来的规则（截止日即排期），不是这次改的。截图的第 4、5 步因此在「计划」里拍。
- **日期写进库以后**，这一项如果不再属于当前列表（例如随时里的项排到了将来），卡片跟着那一行离开列表，和以前的 Jump Start 一样。
- 收起的行上仍是 NSPopover（改成深色），不是 Things 那种没有箭头的小窗；行为（位置、建议行、多选）一致。
- 「10-3」的日月先后按系统区域设置；应用里没有单独的设置项。
- 文章里提到的德、法、意、西、俄、日没有做，只有英文和中文（任务要求）。
- 右键菜单（I2 的菜单构造）没有加「计划」「截止日期」项；任务没有要求。
