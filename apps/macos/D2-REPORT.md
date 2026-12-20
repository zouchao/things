# D2：Jump Start（When 日期弹窗）照 Things 3 重做

分支 `d2-jumpstart`，从 main `0ae811a` 拉出。没有推送，也没有合进 main。

## 做了什么

| 提交 | 内容 |
|---|---|
| `ca2113c` | 纯模型 `DaybookList/JumpStart.swift`：`MonthGrid`（星期一开头的月历排法、当月今天以前空着、今天用 ★、`>` / `<` 翻月、月份名只在不是当月时显示）和 `JumpStartModel`（各行的键盘选择、每一行选中后的结果）。先写了 13 个单元测试 |
| `b16b742` | 重写 `DatePickerController`：紧凑的一列，自己画的月历（不再用 NSDatePicker）；`MainWindowController` 新增 `makeWhenPicker` / `makeDeadlinePicker`，弹窗大小按内容来；新文案键；Theme 新增 `picker-selection`、`on-accent` 两个颜色 token。14 个界面测试 |
| `60e15f5` | 截图测试，平时跳过，设了 `DAYBOOK_SCREENSHOT_DIR` 才跑：把真实的弹窗放进真实的 NSPopover，浅色、深色各截一张 |
| `07610a5` | 截图 `docs/things-reference/daybook-when-light.png`、`daybook-when-dark.png` |

### 弹窗（When 模式），从上到下
1. 自然语言输入框，打开时焦点就在这里。有文字时下面显示 C2 原来的预览行（`jump_start.preview*`），回车照旧交给核心的 `JumpStart` 命令（`parse_date` 同一套解析）。
2. ⭐ 今天：当前的键盘选择用实心强调色、白字高亮（打开时默认选中「今天」）。
3. 🌙 今晚。
4. 月历：表头是星期一到星期日（按语言显示短名称：周一…周日 / Mon…Sun）；今天画成 ★；当月今天以前的格子空着、不能选；月末后面一格是 `>`；翻到以后的月份才出现 `<` 和月份名（如「2027年1月」）。点哪天就安排到哪天。
5. 🗄 某天。
6. ＋ 添加提醒（灰字）：走原来的 ReminderPicker。
7. 清除：只在选中项已经有日期时出现（具体日期、今天/今晚，或者某天）。点了以后 When 设成「随时」。

去掉了：明天、开始于随时、选择日期这几个按钮，还有系统的 NSDatePicker。明天就是月历里紧挨着 ★ 的那一格；「随时」由「清除」代替。

### 截止日模式（⇧⌘D）
只有同样的月历（今天也是 ★）；已有截止日期时下面多一行「清除」。没有输入框，按键由弹窗的根视图接收。

### 键盘
- ↓ / ↑：今天 → 今晚 → 月历 → 某天 → 添加提醒 → 清除。从上面进入月历选中第一天，从下面进入选中最后一天；在月历里 ↑↓ 按周走，走出第一行或最后一行就离开月历。
- ← / →：在月历里按天走，能跨月，月历会跟着翻页；不能走到今天以前。输入框里有文字时 ←→ 只移动光标。
- 回车：输入框有文字时确认识别出的文字（没识别出来就响一声、留在弹窗里，跟原来一样）；否则确认当前选中的那一行或那一天。
- Esc：关闭，什么都不写。
- 输入法正在组字时，回车、Esc 和方向键都交给输入法，弹窗不处理。

### 文案
新增的键（zh-Hans / en）：`jump_start.today` 今天 / Today，`jump_start.evening` 今晚 / This Evening，`jump_start.someday` 某天 / Someday，`jump_start.add_reminder` 添加提醒 / Add Reminder，`jump_start.clear` 清除 / Clear，另外还有读屏用的 `jump_start.next_month` / `jump_start.previous_month`。
`command.when.*` 没有改。删掉了已经没有地方用的 `picker.choose`、`picker.tomorrow`、`reminder.jump_start`（用 git grep 确认过只有旧的 DatePicker 在用）。

### 颜色
都用 Theme token，按外观解析：每一行的文字用 `fg` / `fg-2`，图标用 `today` / `evening` / `someday`，选中的底色用新的 `picker-selection`，选中时的文字用 `on-accent`。选中的底色在 `updateLayer` 里按当时的外观重新解析，切换深色/浅色后会跟着变。弹窗背景用系统 NSPopover 的材质：深色模式下是深色（和 Things 一样），浅色模式下是浅色。

## 测试
- `JumpStartModelTests`（13 个）：当月第一行（12-18 是星期五，前四格空着）、下个月是从星期一开始的完整月份、月末是星期日时 `>` 单独占一行、今天是星期一和今天是月末这两种边界、月份名、星期表头从星期一开始、↓↑ 的顺序、「清除」只在有日期时出现、←→ 跨月、以后月份里 ↑↓ 不出月、翻月时选择怎么跟着动、截止日模式、每一行选中后的结果。
- `JumpStartPickerTests`（14 个，都经过真实的 DatePickerController，写库的用例经过 MainWindowController 和内存里的 CoreTaskStore）：版面（没有旧按钮，没有 NSDatePicker，今天是 star.fill，没有昨天）、翻月、英文文案、点今天/今晚/某天/某一天/清除分别经过 `setWhen` 写进库、「清除」什么时候出现、输入文字仍然走核心解析（wed 8pm → 12-23 加 20:00 提醒）、Esc 什么都不写、打开时焦点在输入框、↓ 导航加回车、回车选某天或添加提醒、跨月翻页、有文字时 ← 不动月历、输入法组字、截止日模式（点、键盘、清除、Esc）、两种外观下选中的文字对比度都够。
- 回退检查：把实现故意改坏，看测试能不能抓到。模型改坏了 4 处（星期一那一列的计算、当月今天以前空着、清除改成某天、允许选今天以前），控制器改坏了 5 处（不再把组字时的按键交给输入法、有文字时 ← 照样移动月历、有日期的判断漏了某天、今天不画 ★、截止日模式的焦点），每一处都有测试变红，改完都还原了。第一次改坏「今天不画 ★」时测试没有变红：NSButton 没有图标时也有一张 1×1 的占位图，`image != nil` 这个断言没有用。现在改成断言 SF Symbol 的名字，再改坏一次就能抓到了。
- `scripts/build-xcframework.sh && cd apps/macos && swift test`：8 个测试套件里 7 个全绿；DaybookListTests 里 `StoreListControllerTests.testTypingPauseSavesOnceAndLaterSwitchDoesNotResave` 偶尔会失败（20ms 防抖加 120ms 等待，机器忙的时候赶不上）。**在 main `0ae811a` 上也能复现**（连跑 3 次失败 1 次），跟这次改动没有关系；单独跑这个测试套件是绿的。这个问题我没有修，不在这次任务的范围内，建议另开一个任务把这个测试改成不依赖时间。
- `scripts/app-smoke.sh`：通过（`app smoke: ok`）。脚本只用临时目录，跑的时候没有设 `OUT`，所以没有碰 `~/Applications/Daybook.app`，也没有碰用户数据。

## 截图
`docs/things-reference/daybook-when-light.png`、`daybook-when-dark.png`（「已经有日期」的状态，所以有「清除」行）。重新截图：
`DAYBOOK_SCREENSHOT_DIR=$PWD/../../docs/things-reference swift test --filter JumpStartScreenshot`（在 apps/macos 下执行）。

## 和 Things 还不一样的地方 / 后续
- 在 Things 里，选中某天以后卡片会把日期显示在左下角；那是卡片（TaskRowView）的事，这次没有动 TaskRowView。
- 弹窗的位置仍然沿用 `present` 原来的锚点（列表顶部的中间），没有贴着卡片上的「When」按钮弹出来。要贴着按钮弹出，得让 TaskListView 把按钮的位置传出来，可以另开一个任务。
- 鼠标悬停也会移动选择（和 Things 一样）。
