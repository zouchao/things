# W1b 报告：C# 数据层、侧边栏、快速查找

基 `main` 93bf986，已合入协调员的候选 14c3b52（N75、W0、W1c）。在 W1a 的 `Errand.App` / `Errand.App.Tests` 里加了 5 个目录，没有新项目，没有新 NuGet 依赖。

## 结论

- 范围内的移植全部完成，`Errand.App.Tests` **656 通过 0 失败**（合并前 W1a 78、本任务 297；其余来自 W1c 和下面补的日期用例）。CoreTaskStore 的测试真连 Rust 核心。全程在 Mac 上跑，**没有在 Windows 上跑过**。
- Swift 四组测试共 227 条：**191 条有对应，36 条依赖 AppKit 控件或 UserDefaults**，逐条列在[下面](#没有译的-36-条)。另加 54 条 C# 测试。
- `scripts/csharp-binding-smoke.sh` 通过，`Errand.Core.Tests` 99 通过 0 失败。未用文案键仍为零。
- 变异 56 处：49 处一次就被杀，6 处存活后补了测试再杀，1 处是等价变异。
- 上一版要定的 2 件事都定了，见「[合入 W1c 之后](#合入-w1c-之后)」。

## 移植对照

| Swift（`apps/macos/Sources/`） | C#（`Errand.App/`） | 说明 |
|---|---|---|
| `ErrandStore/Model.swift` | `Store/Model.cs`、`LocalDay.cs`、`ViewID.cs` | |
| `ErrandStore/Repeat.swift` | `Store/Repeat.cs` | |
| `ErrandStore/TaskStore.swift` | `Store/TaskStore.cs` | 协议 → 同名接口，前面加 `I` |
| `ErrandStore/CalendarEvents.swift`、`JiraIssues.swift` | `Store/` 同名 | |
| `ErrandCoreStore/CoreTaskStore.swift` | `CoreStore/CoreTaskStore.cs`、`.Mapping.cs` | 枚举映射单独一个文件 |
| `ErrandCoreStore/CoreTaskStore+Entry / Find / Organize / Reminders / Windows` | `CoreStore/CoreTaskStore.*.cs` | 同名的 partial 文件 |
| `ErrandCoreStore/RecordingTaskStore.swift` | `CoreStore/RecordingTaskStore.cs` | |
| `ErrandSidebar/SidebarModel.swift` | `Sidebar/SidebarModel.cs`、`SidebarCollapseState.cs`、`QuickMoveModel.cs` | |
| `ErrandSidebar/NewListMenu.swift` 的两行内容 | `Sidebar/NewListMenuRow.cs` | 弹窗本身留给 A2w |
| `ErrandQuickFind/QuickFindModel.swift`、`QuickFindController.swift` | `QuickFind/` 同名 | |
| `ErrandList/L10n.swift`、`RowFormat.swift`（只有侧边栏截止日）、`ListIcons.swift`（只有对应关系） | `Lists/` | 侧边栏用到的最小部分，**W1d 在这上面接着写** |

`CoreStore/MainThread.cs` 和 `Store/ValueList.cs` 是新写的：前者对应 `@MainActor`，后者是按内容比较的列表（C# 的数组按引用比较，行和结果的相等判断会失效）。

### 名字不同的地方

| Swift | C# | 原因 |
|---|---|---|
| `TaskStatus` | `ItemStatus` | 和 .NET 的 `System.Threading.Tasks.TaskStatus` 冲突 |
| `TaskID`、领域和项目 ID | `string` | |
| 带参数的枚举 | `closed record`，如 `new ViewID.Project(id)` | C# 预览版的封闭类型；漏写一种情况在 `Errand.App` 里是编译错误，和 Swift 一样 |
| `TaskSection.Kind`、`DateCandidate.Label`、`SidebarModel.Item/Row/Draft/Insertion`、`QuickFindModel.Item/Section/Request` | `TaskSectionKind`、`CandidateLabel`、`SidebarItem/SidebarRow/…`、`QuickFindItem/…` | 提到外层 |
| `row(of:)` | `TaskOrForecast` | 和 `Task` 区分 |
| `move(_:toHeading:)`、`moveHeading(_:toProject:)` | `MoveToHeading`、`MoveHeadingToProject` | C# 没有参数标签 |
| `close()` | `Dispose()` | |
| `URLOutcome`、`IPCServerHandle.stop()` | `UrlOutcome`、`IpcServerHandle.Dispose()` | |
| `JiraError`（枚举）、`StoreError`（结构体） | 异常类 | C# 只能抛异常 |
| `confirmIfNotComposing` | `Confirm(composing)` | |

`reminderTime(of:)` 没有移植，`TaskRow.ReminderTime` 已经有这个值。

## 留给 A2w 的接缝

**数据源**

- **主线程**：在界面线程上调用 `CoreTaskStore.Open(...)` 即可，它记下当前的 `SynchronizationContext`（WinUI 自带）。不在界面线程上打开会当场抛错。要自己接线就实现 `IMainThread`。
- **CLI 服务**：`StartIpc(socket, deadlineLabel, onOutcome)`，结果在主线程回调。`socket` 在 Windows 上照传数据目录里的路径，W0 的核心代码用它派生管道名。
- **DayClock**：启动、每分钟、唤醒、时区变化时调用 `Notify(SystemEvent)`。
- **窗口布局**：`SaveWindowLayout` / `WindowLayout` 原样存取数字，用像素还是 DIP 由外壳定。

**侧边栏**

- `IStringListPreferences`：存折叠的领域，要一个落盘的实现。W1c 另有一个 `IPreferenceStore`（bool / string），两个接口还是分开的，外壳可以用同一个类实现。
- `SidebarController`（Mac 在 `SidebarViews.swift`）没有移植：表格、选中、右键菜单、← 折叠、底栏、拖放板，以及「订阅数据源 → `SidebarModel.Update`」这一步。拖动落点直接用 `SidebarModel.Insertion(dragged, row)`，横线和空行上的情况它都处理了。
- `ListIcon` 只有种类，图形、颜色和进度饼要外壳画。
- 「+ 新建列表」弹窗：内容取 `NewListMenuRow.Standard`。

**快速查找**

- 面板：文字变化、↑↓、Enter、Esc 转给 `QuickFindController`，组字状态由输入框的 TextComposition 事件给。收到 `ResultsChanged` 就刷新（Mac 是 0.05 秒轮询，这里改成事件）。
- 接线照 `MainWindowController.swift` 第 99–135 行：`search` 调 `store.Search` 再补每条的所在列表，`typedDay` 调 `store.DayPage`，`isJumpAvailable` 问各集成的启用态。日期页的标题要用 `RowFormat.listTitle`，那个随 W1d 移植。

**只有接口、没有实现**：`ICalendarEventStore`、`ICalendarEventsProviding`、`IJiraIssueStore`、`IJiraIssuesProviding`。

## 给 W1d

- **W1d**：`ITaskStore` 和 13 个小接口与 Swift 的协议逐个对应，列表用到的 `Page`、`Move`、`MoveTarget`、`RescheduleQuestion` 等都在，且都有真核心测试。`L10n.Current` 是全局的，依赖它的测试要放进 `[Collection(InterfaceLanguage.Name)]`，否则并行时会互相影响。

## 和 Mac 不同的行为

- **日月先后**（「10-3」是 10 月 3 日还是 3 月 10 日）：Mac 看系统的「月日」模板，这里跟随 Windows 用户的短日期格式，见[下一节](#日月先后跟随-windows-的短日期格式)。1072 个区域里有 145 个和 Mac 判断不同，比如瑞典（短日期是 `yyyy-MM-dd`）和新加坡中文。中国大陆、美国、英国、德国一致。
- **快速查找的键位提示**是 Ctrl+1…Ctrl+7。

## 合入 W1c 之后

- 删掉 `Errand.App/Platform/Models`，`Platform` 改用 `Errand.App.Store` 的同名类型，只改了 `using`。W1c 自带的临时 `CalendarDayTests` 并进了 `StoreModelTests.cs`，它的时区日期留了 5 个。
- `bootstrap.ps1` 现在跑两个 C# 测试项目，摘要里各占一行：`dotnet Errand.Core.Tests`、`dotnet Errand.App.Tests`，各有通过、失败、总数，日志也分开。**脚本没有运行过，语法也没有用 PowerShell 检查过**（这台 Mac 上没有 PowerShell），只逐行读过；它用的 `dotnet test` 参数在 Mac 上跑过，trx 里的计数读得到。
- CLI socket 那条测试在 Windows 上标成跳过（以前直接返回，会算成通过）。摘要里总数因此比通过数多 1。管道本身由 `core/errand-cli` 的测试覆盖。
- W1c 的 `OtherSpellingsOfTheSamePathShareTheirPreferences` 要建符号链接，Windows 上没开「开发者模式」时会失败，README 的常见问题里写了。

### 日月先后：跟随 Windows 的短日期格式

| | |
|---|---|
| 从哪读 | `CultureInfo.CurrentCulture.DateTimeFormat.ShortDatePattern`，也就是「设置 › 时间和语言 › 语言和区域 › 区域格式」里的短日期。用户自定义过的以自定义的为准，和界面语言无关。每次解析都现读 |
| 怎么判断 | 格式里日（`d`、`dd`）在月前就是日在前。星期（`ddd`、`dddd`）、引号里的字和转义字符不算。代码是 `CoreTaskStore.IsDayFirst` |
| 怎么注入 | 给 `CultureInfo.CurrentCulture` 赋值，没有别的开关 |
| 测试里怎么固定 | `using var _ = new CultureScope("en-GB");`，第二个参数可以给自定义的短日期。它取区域的出厂格式，不受跑测试那台电脑的设置影响；只改当前线程，并行的测试互不干扰 |

给 A2w 两点：

- 不要把 `CurrentCulture` 设成界面语言，界面语言走 `L10n.Current`。
- .NET 会缓存区域设置。用户开着应用改了格式，要在收到 `WM_SETTINGCHANGE` 时调 `CultureInfo.CurrentCulture.ClearCachedData()`，否则重启才生效。

测试在 `DayPageStoreTests`：en-US、zh-CN 读成 10 月 3 日，en-GB、de-DE 读成 3 月 10 日；另有自定义格式覆盖区域、界面语言不影响、中途改了立即生效。这部分另做了 6 处变异，全部被杀。自定义格式是用 `ShortDatePattern` 赋值模拟的，**真的从 Windows 设置里读到这一步没有跑过**。

## 测试对照

C# 测试名去掉了 `test` 前缀。下表「同名」指测试名逐条相同。

| Swift | 条数 | C# | 出入 |
|---|---|---|---|
| `JiraIssuesTests`、`ProjectSummaryProgressTests` | 6 + 3 | `StoreModelTests.cs` 同名 | |
| `ViewIDExternalPagesTests`、`ViewIDJiraTests` | 4 + 4 | `ViewIDExternalPagesTests`（5 条） | 两组内容重复，合成一组；两条只读合成 `AllAreReadOnly` |
| `AreasProjectsStoreTests`、`OrganizeStoreTests` | 3 + 7 | `OrganizeStoreTests.cs` 同名 | |
| `ChangeFanoutTests` | 8 | 同名 | 旧算法的对照也照搬 |
| `CoreTaskStoreAcceptanceTests` | 27 | 同名 | |
| `CoreTaskStoreEntryTests` | 6 | 同名 | |
| `CoreTaskStoreRepeatTests` | 12 | 同名 | |
| `CoreTaskStoreTests` | 8 | 同名 | |
| `DayPageStoreTests` | 10 | 同名 | |
| `FindStoreTests` | 4 | 同名 | |
| `ViewKeyEncodingTests` | 6 | 同名 | |
| `ViewRulesTests` | 14 | 同名 | |
| `SidebarModelTests`、`QuickMoveModelTests` | 15 + 6 | `SidebarModelTests.cs` 同名 | 进度饼的算式改查 `ProjectProgress` |
| `SidebarReorderTests` | 9 / 10 | 同名 | Mac 经表格的拖放回调；这里直接问 `Insertion`，再交给真核心 |
| `SidebarJiraTests` | 6 / 10 | 同名 | |
| `SidebarDeadlineTests`、`NewListMenuTests` | 1 / 2、2 / 11 | `SidebarTextTests` 同名 | 只查文字和图标种类，不查字体 |
| `QuickFindModelTests`、`QuickFindExternalPagesTests`、`QuickFindControllerTests` | 15 + 9 + 6 | `QuickFindTests.cs` 同名 | 键位提示换成 Ctrl |

### 没有译的 36 条

| Swift | 条数 | 原因 |
|---|---|---|
| `SidebarControllerTests` | 16 | 表格、选中、拖放板、右键菜单、单元格外观。其中计数、折叠、拖放目标、横线、垃圾箱的规则由 `SidebarModelTests` 覆盖 |
| `NewListMenuTests` 其余 | 9 | 弹窗的绘制、键盘、鼠标、位置、读屏 |
| `SidebarJiraTests`：`testTheTableMatchesTheModel…`、`testTwoSidebars…`、`testDetaching…`、`testCoreChangesStillRebuild…` | 4 | `SidebarController` 的选中和订阅 |
| `QuickMoveControllerTests` | 3 | 弹窗控件。过滤、选择、组字由 `QuickMoveModelTests` 覆盖 |
| `SidebarDeadlineTests.testAProjectRowShowsItsDeadlineAtTheRight` | 1 | 单元格文字颜色 |
| `SidebarReorderTests.testTheValidLineUsesTheGapStyle` | 1 | NSTableView 的插入线样式 |
| `ScratchDefaultsTests` | 2 | 测试用的 UserDefaults 替身，这里用内存偏好 |

### C# 另加的 54 条

大多是 Mac 上由界面测试覆盖、这里还没有界面的部分：移动菜单的每种目标、标签窗口的操作、清单、转换、快速添加面板、候选日期、提醒对账、重复改期。其余针对 C# 自己的风险：

- 绑定的每一种值都映射得出来（反射列全，核心以后加一种会变红）。
- `FindItemsQuery` 的每个字段都传到了对的位置。
- 通知途中订阅和退订、释放后才轮到的通知、忘了释放的数据源能被回收。
- 占位符 `%@ %d %02d %1$@` 的填法，并核对两种语言的全部文案。
- `CalendarDay` 在零点拨快、拨慢的时区里的起止（Mac 在别的测试里）。

## 变异

合并前在 `/tmp` 的副本里跑，工作区没有残留。

| 部分 | 处数 | 例子 |
|---|---|---|
| 日期、日历、Jira 错误 | 9 | 重复的零点取晚的那次、不跳过不存在的时刻、403 不算凭证失效 |
| `CoreTaskStore` 主文件 | 13 | 别的线程的变更不切回主线程、去掉扇出的视图、今天的排序给两个邻居、预测行当邻居 |
| 映射、录入、查找、记录用包装 | 13 | 今晚当成今天、片段长度当终点、日月先后反过来、标题和备注传反 |
| 文案、侧边栏、移动弹窗 | 13 | 占位符不往后数、还剩 7 天的边界、红色数字重复计入灰色、拖动时多减一行 |
| 快速查找 | 8 | 接受迟到的结果、换字后不回第一项、关掉后仍刷新、搜索占主线程 |

- **补测试后才杀的 6 处**：跨零点拨快的一天、分组今晚的排序、简介的归档时间、快照的先后、记录用包装的清单移动、换字后回到第一项。
- **等价的 1 处**：`ProjectInsertion` 最后一个分支里的 `Projects(null).Count == 0`。有不属于领域的项目时，横线下面必定是其中一个，前一个分支已经接住。条件照 Swift 原样保留。

## 复现

```sh
scripts/csharp-binding-smoke.sh            # 先跑：生成绑定和动态库，Errand.Core.Tests 99
cd apps/windows
dotnet test Errand.App.Tests               # 656
../../scripts/unused-l10n-keys.py --check
```

**新工作区里 `Errand.App.Tests` 现在要先跑一次第一行**：`Errand.App` 从这次起引用 `Errand.Core`，绑定是生成的、不提交。
