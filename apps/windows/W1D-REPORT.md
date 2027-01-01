# W1d 报告：C# 列表视图模型

基 `candidate-0102`（7be75e3）。全部在 `Errand.App` / `Errand.App.Tests` 里，没有新项目，没有新 NuGet 依赖。没有改 `apps/macos` 和 `core`。

## 结论

- 范围内的移植全部完成，`Errand.App.Tests` **1075 通过 0 失败**（之前 656，这次加 419）。列表控制器的测试真连 Rust 核心。全程在 Mac 上跑，**没有在 Windows 上跑过**。
- `ErrandListTests` 共 528 条：**309 条有对应，219 条依赖 AppKit 的控件、绘制、焦点或打印**，见[没有译的](#没有译的-219-条)。另从 `ErrandAppTests` 译了属于控制器的规则。
- `scripts/csharp-binding-smoke.sh` 通过，`Errand.Core.Tests` 99 通过 0 失败，未用文案键仍为零。
- 变异 49 处：42 处一次就被杀，7 处存活后补了测试再杀。
- **发现一个核心的问题**：撤销分组标题的改动后，打开着的项目页不更新。没有改，见[下面](#核心的问题撤销分组标题的改动后项目页不更新)，要协调员定。

## 核心的问题：撤销分组标题的改动后，项目页不更新

移动、改名、归档一个分组标题，核心的变更通知里有它所在的项目。撤销或重做同一步时，通知里只有分组标题自己（`heading:<id>`），没有项目。列表只认项目，所以项目页还是撤销前的样子，要切走再回来才对。

- **复现**：项目里有分组「一」「二」，把「一」移到后面，再撤销。库里的顺序已经还原，页面没有。
- **位置**：`core/errand-core/src/store.rs:165`，撤销时只把 `headings` 的行映射成 `ListKey::Heading`，没有带上 `project_id`。
- **影响**：Mac 用同一个核心，列表的判断也一样，撤销命令之后也没有另外重查，照代码看有同样的问题。**没有在 Mac 应用里实际点过**。
- **现在的处理**：只记在这里。C# 没有绕开，测试 `HeadingDragMovesTheWholeGroupAndKeepsItsOrder` 在撤销后手动调了一次 `ReloadPage()`，核心修好后可以删掉那一行。

## 移植对照

简报写的目录是 `Errand.App/List`。W1b 已经把 `L10n`、`RowFormat`、`ListIcon` 放进了 `Errand.App/Lists`，这里接着用那个目录。

| Swift（`apps/macos/Sources/ErrandList/`） | C#（`Errand.App/Lists/`） | 说明 |
|---|---|---|
| `TaskListModel.swift` | `TaskListModel.cs`、`TaskListRow.cs`、`ListToggle.cs` | |
| `TaskListView.swift` 里不画东西的部分 | `TaskListController.cs`、`.Sources.cs`、`.Rows.cs` | 接数据源、草稿、选择、命令、勾选后的离开、拖放判断、外部来源、行菜单 |
| `TaskListOrganize.swift` | `TaskListController.Organize.cs`、`ListHeader.cs` | 标签筛选、以后的项、分组标题、清单 |
| `TaskListHeadingEditing.swift` | `TaskListController.HeadingEditing.cs` | 输入框本身留给 A2w |
| `RowFormat.swift` | `RowFormat.cs` | 接着 W1b 写完 |
| `MoveMenu.swift` | `MoveMenu.cs` | 没有移植 `shareExtras`、`askSiri`，Windows 没有 Siri |
| `RepeatPicker.swift`、`JumpStart.swift`、`DateSuggestionText.swift`、`ListMetrics.swift`、`ReminderBannerText.swift` | 同名 | |
| `JiraRows.swift`、`CalendarRows.swift`、`ExternalEventRows.swift` | 同名 | 只有数据，不含单元格 |
| `MarkdownEditing.swift`、`MarkdownStyler.swift` | 同名，加 `Commands/MarkdownCommands.cs` | 只有范围和改文字的规则，不含字体颜色 |
| `SingleLineText.swift` | `SingleLineText.cs` | 换行字符换成空格 |

`ITaskListView.cs`（接缝）和 `DelayedCall.cs`（能取消的延时）是新写的。

改了两个既有文件：`Commands/CommandMenu.cs` 的 Markdown 分组改从 `MarkdownActions.MenuGroups` 取，只留一份；`Store/Model.cs` 加了 `TextRange.End`。

### 名字不同的地方

| Swift | C# | 原因 |
|---|---|---|
| `TaskListModel`（结构体） | 类，加 `Copy()` | 试移动时先复制一份，和 Swift 赋值时复制一样 |
| `TaskListModel.Row`、`.Row.Kind` | `TaskListRow`、`TaskListRowKind` | 提到外层 |
| `MonthGrid.Cell` | `MonthCell` | 同上 |
| `RowFormat.deadline(_:today:)` | `RowFormat.DeadlineText` | 和 `Deadline` 类型重名 |
| `TeamsPresentation` | `CalendarPresentation` | 两个类型内容一样 |
| `perform(commandID:)` | `Perform(id)` | 按键改成命令 ID，键位由外壳定 |
| `onConfirmRemaining` 返回 `RemainingChoice??` | `RemainingChoice?` | 两层 null 都表示取消 |
| `appleCalendar` | `AppleCalendar` | 保留 Mac 的名字，Windows 上接系统日历那一侧 |

## 留给 A2w 的接缝

**画列表的控件**实现 `ITaskListView`，行、选择、高度都从 `controller.Model` 读，不要自己另存一份。

- `RowCount` 必须始终等于模型的行数。Mac 12-21 的崩溃就是差了一行。测试里的 `ListHarness` 每一步都核对这一点，可以当参考实现。
- `Reload()` 要把正在编辑的卡片和分组标题还回原来的输入框，光标和选区不变。
- `IsComposing` 由输入框的 TextComposition 事件给。组字期间控制器推迟重查，组字结束后要调一次 `CommitDraft()`。
- `NotesHeight`、`TagLines` 是按当前宽度排版后的结果。宽度变了要调 `CardLayoutChanged()`。

**控制器的回调**（`TaskListController`）

- 打开和离开：`OnOpenList`、`OnOpenInNewWindow`、`OnListGone`、`OnDayCame`、`OnOpenTemplate`、`OnRevealCopy`。
- 弹窗：`OnRequestMove`、`OnMoveHeading`、`OnRequestCommand`。Mac 传的弹窗锚点这里没有，外壳按选中的行或分组 ID 自己找位置。
- 询问：`OnConfirmClose`、`OnConfirmRemaining`、`OnRedate`、`OnRedateDropped`。
- `Schedule` 默认用线程的 `SynchronizationContext`，在界面线程上建控制器即可。`ReduceMotion` 接系统的「动画效果」设置。

**拖放**：拖动前后调 `BeginDrag` / `EndDrag`，经过时问 `ValidateDrop(ids, row, on)`，放下调 `AcceptDrop`，分组标题用 `DropHeading`。跨窗口用同一套。

**外壳自己要做的**

- 卡片里标签、日期的编辑状态和下拉面板。模型里只有它们占的行数。
- WinUI 文本框的换行是 `\r`，交给 `EditDraft` 之前先换成 `\n`，写回时反过来。
- 选中的是「显示更多」那一行时，空格和回车先归它（发 `todo.open`）。
- 模板卡片里的清单项不能勾。Mac 也是在视图里拦的（`TaskRowView.swift`），控制器不拦。
- 右键菜单：先 `SelectForMenu(row)`，返回 true 再取 `ContextMenuItems()`；共享的文字取 `ShareText`。
- 链接的打开方式（`onOpenLink`）、在新窗口显示一项（`onRevealInNewWindow`）、命令是否置灰（`isCommandEnabled`）、剪贴板、打印，都没有移植。

## 和 Mac 不同的行为

- **Markdown 的键位**没有搬。命令有 21 个，ID 和 Mac 一致，Windows 的键位由外壳定。
- **搜索折叠**有两个生僻的差别，因为 .NET 和 Foundation 的比较规则不同：「ガス」里找半角「ｶﾞ」，Mac 找不到，这里找得到；泰文「ไม้」里找「ไม」反过来。
- **德语的星期缩写**是「So」，Mac 是「So.」。界面只有中英文，现在碰不到。

和 Mac 一样、但看着不一致的一处：计划页没接日历时，没有任务的日子不显示标题；接上日历后，七天的标题都在，空的日子也有。Mac 就是这样，照搬了，测试是 `UpcomingAsksForTheNextSevenDays`。

## 测试对照

C# 测试名去掉了 `test` 前缀。「有对应」包括同名的，也包括改名或几条合成一条的。

| Swift（`ErrandListTests/`） | 有对应 / 总数 | C# |
|---|---|---|
| `TaskListModelTests`、`TaskListModelSectionTests` | 5 / 5、24 / 24 | 同名 |
| `CalendarEventsTests` | 23 / 23 | 同名 |
| `JumpStartModelTests`、`RepeatPickerModelTests`、`MoveMenuModelTests` | 13 / 13、12 / 12、8 / 8 | 同名 |
| `DateSuggestionTextTests`、`ReminderBannerTextTests` | 4 / 4、1 / 1 | 同名 |
| `MarkdownEditingTests`、`MarkdownStylerTests` | 15 / 15、9 / 13 | 同名 |
| `LongTitleTests` | 1 / 7 | `SingleLineTextTests` |
| `StoreListControllerTests` | 21 / 26 | 同名 |
| `OrganizeListTests`、`ListTogglesTests` | 10 / 10、4 / 5 | 同名 |
| `AllProjectsTests`、`AreaUpcomingTests`、`GroupedListTests` | 10 / 12、10 / 11、12 / 13 | 同名 |
| `DayPageListTests`、`DeadlinesListTests`、`DateChipRowTests` | 7 / 7、8 / 8、2 / 3 | 同名 |
| `LogbookListTests`、`LogbookPagingTests` | 9 / 11、12 / 14 | `LogbookListTests.cs` |
| `CompletionDelayTests`、`LeavingSectionTests` | 8 / 9、10 / 10 | `LeavingRowsTests.cs` |
| `SpecialListTests` | 13 / 13 | 同名 |
| `CalendarListControllerTests`、`JiraListControllerTests` | 9 / 10、12 / 13 | `ExternalListTests.cs` |
| `ExternalPagesListTests`、`ExternalPagesRowsTests` | 4 / 4、17 / 17 | `ExternalListTests.cs` |
| `RepeatRowTests` | 4 / 6 | `RepeatListTests` |
| `NewTaskEditingTests`、`DoubleClickCrashTests`、`EntryCrashReproTests` | 4 / 5、4 / 4、1 / 1 | `NewTaskEditingTests` |
| `ImeTypingTests` | 1 / 16 | `NewTaskEditingTests` |
| `HoverDateIconTests` | 2 / 6 | `ListFilterAndMenuTests` |

`ErrandAppTests` 里属于控制器的规则，译在 `ListMovesTests.cs`：

| Swift（`ErrandAppTests/`） | C# 类 | 译了什么 |
|---|---|---|
| `CrossWindowDragTests` | `CrossWindowDragTests` | 除了拖到侧边栏那条以外的全部 |
| `MoveMenuTests`、`ConvertToProjectTests` | `MovedOutTests` | 「已移出」「已转换」那一行的出现和消失、新建项目 |
| `ListNotesTests` | `MovedOutTests`、`NewTaskEditingTests`、`ListFilterAndMenuTests` | 新建笔记、转换时保留草稿和清单、混选完成、笔记的行菜单 |
| `InPlaceNamingTests` | `HeadingEditingTests` | 分组标题的 4 条 |
| `MultiTagFilterTests`、`MissingListTests`、`CopyAsTests` | `ListFilterAndMenuTests` | 多标签筛选、列表不在了、共享的内容 |

C# 另加的测试在注释里标了「C# 另加」。主要是附带的读取（标签、清单、设置）失败时列表照常工作，以及补变异时加的。

### 没有译的 219 条

| Swift | 条数 | 原因 |
|---|---|---|
| `CardContents`、`CardTags`、`CardTagField`、`ChecklistDesign`、`ChecklistDrag`、`ChecklistInteraction` | 7 + 5 + 16 + 12 + 10 + 8 | 卡片里的控件、焦点、拖动 |
| `ThingsRow`、`RepeatLook`、`JiraLook`、`TeamsLook`、`ExternalPagesLook`、`ThemeBackground` | 18 + 9 + 4 + 3 + 4 + 1 | 颜色、字体、位置 |
| `ListIcons`、`ListIconJira`、`ThingsSymbol`、`ThingsSymbolWiring` | 9 + 4 + 8 + 4 | 图标的绘制 |
| `NotesMarkdownEditor`、`NotesHeight`、`CodeBlock` | 11 + 6 + 7 | 文本控件的样式和量高 |
| `PopupStack`、`AnchoredPanelKey` | 15 + 3 | 弹出面板 |
| `ImeTyping` 其余 | 15 | 字段编辑器里的组字。控制器的那条规则（组字时推迟重查）译了 |
| `TaskListControllerTests`、`RunLoopWaitShared` | 4 + 1 | 表格的虚拟化；测试工具 |
| 上表各行的差额 | 35 | 标题视图和单元格的样式、滚动位置、Tab 顺序、悬停的鼠标部分；`CalendarListController` 和 `JiraListController` 各有一条是打印 |

## 变异

在 `/private/tmp` 的副本里跑，工作区没有残留。

| 部分 | 处数 | 例子 |
|---|---|---|
| `TaskListController.cs` | 23 | 组字期间也重载、丢掉空白新任务不告诉控件、取消询问后行仍在离开 |
| 整理、分组标题 | 9 | 分组拖放位置差一、删掉的标签留在筛选、Esc 也提交 |
| 拖放、菜单、悬停 | 7 | 能拖进领域的计划组、项目能从别的窗口拖来 |
| 外部来源 | 3 | Teams 事件点到合并源、关窗不退订 |
| 模型、移动菜单、月历、单行文字 | 7 | 刚好三项也折、月历错一列 |

**补测试后才杀的 7 处**：推迟的重载不补、今天的一期算提前完成、转换后不选中、分组拖放位置差一、分组下移越界、空分组名也写库、清单不占高度。前面说的核心问题就是补「位置差一」时发现的。

## 复现

```sh
scripts/csharp-binding-smoke.sh            # 先跑：生成绑定和动态库，Errand.Core.Tests 99
cd apps/windows
dotnet test Errand.App.Tests               # 1075
../../scripts/unused-l10n-keys.py --check
```

工作区要用真实路径，不要经过 `/tmp` 这样的符号链接，否则同一个项目会被当成两个。
