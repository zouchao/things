# E1：列表行和卡片按 Things 3 重做

分支 `w-e1-rows`，从 main `7a28409` 开出。中途按协调者的通知并入了 main `47edcd3`（E2 弹窗定位），是快进，没有合并提交。
提交范围：`47edcd3..HEAD`（没有推送，也没有合进 main）。

参照：`docs/things-reference/README.md` 的「列表行」「展开的卡片里的日期」两节，以及 `list-today / list-anytime / list-inbox / list-upcoming / list-someday / when-picker-mac.jpg`。

## 改了什么

### 1. 标题紧挨复选框（`TaskRowView.swift`）
- 去掉了给星标固定留的 12pt 一格。标题前面现在是一个 `leadingIcons` 栈，没有图标时整个栈隐藏，标题直接接在复选框后面。
- 间距：方框图形右边到标题文字约 8pt。热区右边加 2pt，再加上输入框文字的内边距（测试允许 ±2.5pt）。

### 2. 每个列表的图标规则
- **标题前**（只在适用时出现，插在复选框和标题之间）：
  - ⭐：任务在今天，但当前列表不是「今天」。
  - 🌙：任务属于今晚，当前列表不是「今天」。🌙 替代 ⭐，不会两个都出现。
  - 🔄：重复的模板和副本。
  - 「今天」列表里两种都不显示（规则在原来的 `Row.showsTodayStar` / `isEvening`，这里只是不再给它们留位置）。
- **标题后**：📄 备注、☰ 清单（11pt，`Theme.fg2`），再后面是标签胶囊（`TagPillView`：圆角描边、10.5pt 灰字）。
  - 行上不再显示「0/1」，清单进度只给读屏读。
- **项目 / 领域名**：标题下面一行灰字（`Theme.fg2`，12pt），有这一行时行高 44pt（`TaskListModel.subtitledRowHeight`），没有时还是 32pt。
  - 哪里显示：沿用 `containerTitle` 原来的规则，即项目和领域以外的列表都显示（今天、收件箱、计划、日志、随时、某天）。
  - **随时、某天里也显示**：我查了核心的 `views.rs`，这两个列表现在是一个 `plain` 分组，没有按项目分组。等以后有了按项目分组，再在这两个列表里去掉。
  - 第二行从复选框后面开始。标题前有图标时，标题更靠右，第二行不跟着挪，和 list-upcoming.jpg 里「Practice Italian」那一行一样。
- **截止日**：最右边红旗 + 相对日期（沿用 `RowFormat.deadline`：今天到期 / 周几 / 几月几日 / 已过期）。今天到期和已过期时文字也是红色。
- **某天**：未完成项的复选框是虚线方框（`CheckboxImage.dashed`，模板图，颜色仍是 `controlBorder`）。
- **读屏**：行的 accessibilityLabel 照旧包括状态、今天、今晚、截止、项目名、清单进度、标签。

### 3. 卡片里清单的位置
- 圆形复选框的**左边**对齐备注文字（以前是文字对齐备注文字），在卡片里缩进，不在任务复选框那一栏。清单文字跟在圆后面，比备注文字靠右约 19pt。
- 分隔线从清单文字的起点画起。

### 4. 去掉常驻的「清单项」空行
- 有清单之后，最后不再有一行空的新建格。
- 新建的项在输入之前只在界面上，由控制器的 `checklistPending` 记着它插在哪一项后面，表格重载后照样还原。有了文字才入库。
- 在一项里按**回车**：先保存这一项，再在它后面开一个新项并聚焦（Things 一样）。在新项里打字后回车：入库在这个位置，接着再开一项。
- **空的项按回车**：
  - 新项：收起，不写库，焦点回到备注。
  - 已有的项被清空后回车：删掉这一项，焦点回到备注。
- **空的项按 ⌫**：删掉它（新项则是收起），焦点到上一项的末尾；没有上一项时回到备注。有字的项里 ⌫ 照常删字。
- 离开一个空的新项（Tab、点别处）：收起，不留行，不写库。离开时有文字就入库。
- 没有清单时，右下角的清单图标和 ⇧⌘C 会新建第一项并聚焦（原来的入口不变）。
- Tab 顺序：标题 → 备注 → 清单各项（包括正在新建的那一项）→ 日期行 → 右下角图标 → 移动。
- 卡片高度：每项一行，正在新建的那一项也算一行，不再多加一行。

### 5. 拖动把手
- 鼠标悬停在一项上时，右端出现 ☰（`ChecklistDragHandle`，光标是张开的手）。按住上下拖，松手时按松手的位置算出 after / before，调核心的 `checklist.reorder`。一次拖动是一个撤销步骤。拖动过程中这一行会变淡。
- 放回原位不发命令。
- 测试覆盖移到最后、移到中间、撤销后恢复原顺序、卡片按新顺序显示，以及原位放下不进撤销栈。真实的鼠标拖动没有自动化测试，只测了松手位置换算和命令。

### 6. 卡片里的日期（`RowBadges.swift` 的 `CardDateRow`）
- 设置了 When 时单独一行。图标随日期：今天 ⭐、今晚 🌙、某天 🗄，其他日期 📅「周二 12月22日」。有提醒时后面跟一个单色小铃铛和「19:00」。
- 有截止日时再一行：「⚑ 截止：周五 12月25日　还剩 7 天」（`RowFormat.daysLeft`：还剩 N 天 / 还剩 1 天 / 今天到期 / 已过期 N 天）。今天到期或已过期时旗和文字是红色。
- 点 When 那一行：发 `when.jump_start`。点截止日那一行：发 `deadline.set`。两行都和右下角图标走同一条命令。
- 每行后面有一个小 ×：移除日期（回到随时）或移除截止日。移除日期时提醒跟着日期一起清掉，这是核心的规则。
- 没设置的日期还是右下角的图标，和以前一样。两行都有时，截止日那一行和右下角图标在同一行上，卡片高一行（`TaskListModel.expandedDateRows`）。
- 原来的 whenChip、deadlineChip、reminderChip 三个芯片都删了。

### 7. 和 E2 的弹窗定位
- E2 合入后，`anchorView(for:)` 原来读 whenChip / deadlineChip，现在改成读 whenRow / deadlineRow。
- 点日期行时，记下的来源（`lastCommandSource`）就是那一行，所以 Jump Start 挂在 When 行下面，截止日选择挂在截止日行下面。
- 卡片代理方法改成 `card(_:didRequestCommand:from:)`，图标和日期行都把自己传进来。
- `PopoverAnchorTests`：原来断言日期芯片的那条改成断言日期行；新增 `testClickingTheCardsDateRowsHangsTheirPickersBelowThoseRows`。这条在展开动画走完（settleExpansion）后，再点 When 行、点截止日行、按 ⇧⌘D，检查锚点。
- `DatePicker.swift` 和 `MainWindowController.present` 没有动。

### 8. 备注的颜色和链接
- 备注文字用 `Theme.fg`，和正文一样。
- 网址和邮箱用 `NSDataDetector` 标成 `.link`，链接颜色是 `Theme.accent`，鼠标是手形。点击用默认程序打开（`textView(_:clickedOnLink:at:)`）。
- 打字时靠 `isAutomaticLinkDetectionEnabled` 识别；展开卡片和离开备注时整段重新识别一次。
- 链接只是显示属性，存进库的仍是纯文本。完整的 Markdown 留到 V1.1。

## 测试

新增 `Tests/DaybookListTests/ThingsRowTests.swift`，17 条：
- 标题 x、⭐ 插在复选框和标题之间、今天列表里没有 ⭐、🌙、🔄
- 📄 ☰ 和标签胶囊的位置，没有「0/1」文字
- 第二行项目名和 44pt 行高（今天、随时），项目里没有第二行
- 截止日红旗在最右，某天的虚线框
- 回车新建在当前项后面并聚焦，空项回车，清空的已有项回车，⌫ 删项并聚焦上一项，清单图标建第一项、离开空项不写库
- 拖动排序和一次撤销
- 日期行的文字、位置、点击、× 和卡片高度，「还剩 N 天」的中英文
- 备注里网址和邮箱的 `.link` 属性和颜色

改动的旧测试（它们写的是 D1 和以前的布局，这次的需求改了这些行为）：
- `ChecklistDesignTests`：
  - 「清单文字对齐备注文字」改成「圆对齐备注文字、文字跟在圆后面」，另加一条「没有常驻空行」。
  - Tab 顺序去掉新建格。
  - 分隔线从清单文字画起，栈高是 3 行。
- `CardContentsTests`、`StoreListControllerTests`：芯片改成日期行。
- `NotesHeightTests`：清单栈高度去掉新建格那一行；底部一行改用标签图标量。
- `CardLayoutTests`：可见区域检查从 deadlineChip 改成 deadlineRow。

先写的测试在实现前跑过是红的（编译不过或断言失败），实现后转绿。

**反向检查**：把关键改动逐个退回去，每次跑测试后还原文件，脚本见 `/tmp/e1-revert*.sh`。每一项都有测试变红：

| 退回去的改动 | 变红的测试 |
| --- | --- |
| 标题前留 14pt 空位 | 标题 x、星标插入 |
| 今天里也显示 ⭐ | 今天里没有 ⭐ |
| 不画标签胶囊 | 标签胶囊（崩溃在下标越界上，也算红） |
| 隐藏第二行 | 第二行项目名 |
| 不画虚线框 | 某天虚线框 |
| 回车不新建 | 回车新建、空项回车、⌫ |
| ⌫ 不处理 | ⌫ 删项 |
| 拖动不发命令 | 拖动排序 |
| 把手常显 | 拖动排序 |
| 不标链接 | 备注链接 |
| 圆放回复选框那一栏 | ChecklistDesignTests 的圆位置 |
| 日期行隐藏 | 日期行 |

**全量**：`scripts/build-xcframework.sh && cd apps/macos && swift test` 跑了三次，8 个测试包全绿，0 失败。`scripts/app-smoke.sh` 通过（app smoke: ok）。

- 第一次全量（14:50）：屏幕亮着，只跳过了 3 个截图探针。需要屏幕的 CardLayoutTests、NewTaskUserPathTests、PopoverAnchorTests 里的屏幕测试都真跑了，并且通过。
- 后两次：跑的时候屏幕已经锁了，这 5 条需要屏幕的测试被跳过（每次跳过 9 条：5 条需要屏幕的测试加 4 个截图探针）。
- 第一次之后代码只改过一处：日期行里的铃铛从 emoji 换成 SF Symbol。

## 截图（`docs/things-reference/`）

`daybook-list-today-{light,dark}.png`、`daybook-list-anytime-{light,dark}.png`、`daybook-card-{light,dark}.png`。

- 数据和 Things 截图差不多：领域「家庭」「工作」，项目「罗马度假」「带新同事 Julia」，标签「跑腿」「电话」，一项今天到期，一项今晚带清单。
- 卡片那张是计划列表里的「通知幼儿园假期日期」：备注里有邮箱和网址，清单三项、一项已勾，有 When、提醒和截止日。
- 重拍：`DAYBOOK_ROW_SHOTS=<目录> swift test --filter ThingsRowShotProbe`（`Tests/DaybookAppTests/ThingsRowShotProbe.swift`，平时跳过）。

## 还没做 / 和 Things 的差别

- 随时、某天没有按项目分组，所以项目名仍在第二行。分组是核心的事，不在这次范围里。
- 某天列表里项目行的饼图进度圈和剩余数量框没有做（README 里提到了，任务里没要求）。
- 拖动只有松手时的结果，拖动中没有实时让位的动画。清单项改顺序目前只能拖：没有键盘的上移下移，也没有读屏的自定义动作（`MacKeymap` 里 `checklist.reorder` 本来就只有拖动，§7 没有给键）。这是无障碍上的缺口，建议下一步补。
- 卡片标题被选中时是系统的选中底色（截图里的灰底），这是原来的行为，没有改。
- 链接是点击就打开，不需要按 ⌘。在备注里点链接时光标不会落到那个位置，Things 也一样。
