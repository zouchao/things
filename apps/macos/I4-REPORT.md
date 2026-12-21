# I4 报告：重复任务，照 Things 3 的 Mac 版

分支 `w-i4-repeat`，从 main `756baa0` 开出。中途 I1 合进了 main（`e49098b`），我把 main 合进来了，没有冲突。
提交范围是 `e49098b..` 本报告的提交，一共 6 个提交（5 个代码提交加这份报告），没有推送，也没有合进 main。
我没有碰 I2 的移动弹窗和行菜单，也没有碰 I3 的日期输入框。

参考资料：
- Things 支持文章 2803564「Using Repeating To-Dos」和 3743733「Choosing a Repeat Pattern」，都用 curl 读的全文；
- `docs/things-reference/README.md` 的「Repeating」一节；
- 截图 `repeating-list-mac.jpg`。

| 提交 | 内容 |
|---|---|
| `f053840` | 核心：一条规则可以带多条日期规则（每行一条 RRULE，日期取并集）；每年规则支持 BYMONTH；工作日、周末日支持 BYSETPOS；新增「重复」列表的查询；FFI 只追加；契约样例加了几步 |
| `fa4dcdf` | Mac 数据层：`ViewID.repeating`、`TaskSection.Kind.paused`、`TaskRow.nextAppear`；计划视图变了时，「重复」列表跟着刷新 |
| `43cf92b` | 重复对话框（模型和控制器）；新命令 `repeat.new_todo`；每年规则可以在一个月里用 BYSETPOS |
| `9098d6c` | 入口、可用和置灰的条件、模板卡片的规则菜单、副本那一行字、蓝色循环箭头、「重复」列表的样子、模板里的清单不能勾 |
| `43e6c72` | 「重复」列表的行去掉领域名；截图探针和 6 张截图 |

## 1. 逐条对照

| 任务单 | Things 的做法 | Daybook 现在怎样 | 原来（C1） |
|---|---|---|---|
| 1 对话框：第一个选项 | 先选「完成后」，或者每天、每周、每月、每年 | 一个弹出菜单：「完成后 / — / 每天 / 每周 / 每月 / 每年」；下面是「每 [N] 天/周/个月/年」；选「完成后」时变成「每 [N] [周 ▾]」 | 一个「按日程 / 完成后」的分段控件，加一个单位菜单 |
| 1 日期规则列表 | 每周、每月、每年用 ＋ 加日子（比如周一到周五、每月第三个周二） | 每条规则一行，行尾有 – 和 ＋。每周：[周一 ▾]。每月：[第三个 ▾][周二 ▾]，或者 [15 日 ▾]。每年：[3月 ▾] 加上和每月一样的选项。「第 N 个」后面可以选天、工作日、周末日或周一到周日。＋ 在下面加一条「下一个」；只剩一条时 – 不能点 | 每周是 7 个勾选块；每月只能选一天 |
| 1 结束 | Things 只有结束日 | 「永不 / 于某天 / 重复 N 次后」，结束日放在次数前面。次数是 C1 已有的，保留了。「完成后」模式下不显示结束（Things 也不显示） | 有，顺序是永不、某天、次数 |
| 1 截止日期 | 勾「Add deadlines」，填「N days earlier」，下面有一行说明 | 「[✓] 添加截止日期 [5] 天前出现」，下面一行灰字说明：「每月 15 日截止，10 日出现」；如果是第 N 个星期几，就写「在重复日截止，提前 2 天出现」；N 填 0 时写「截止日就是出现的那天」 | 有截止日期，没有说明行 |
| 1 提醒 | 模板上设提醒 | 「[✓] 提醒 [09:00]」，写进规则的提醒时刻 | 对话框里没有 |
| 1 好 / 取消 | OK | 「取消」（Esc）、「好」（Return）；规则不合法时「好」不能点。已经重复的项还有「移除重复」 | 只有「完成」 |
| 1 顶部描述 | — | 实时更新：「每月第三个周二」「每个工作日」「每 2 周的周一」「每年 3月15日」「完成后 1 周」「每天，到 2027年1月31日为止」；英文写成「Every month on the third Tuesday」 | 写成「每月：第 2 个周二」 |
| 1 核心规则 | 每月第三个周二、最后一个工作日 | 原来已经支持 `BYDAY=3TU`、`-1FR`。这次新加：BYSETPOS（`BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1`）；每年的 BYMONTH（`BYMONTH=3;BYMONTHDAY=15`、`BYMONTH=11;BYDAY=4TH`）；一条规则写多行（`\n` 分开），日期取并集 | 只支持单行，不支持 BYSETPOS 和 BYMONTH |
| 2 文件 › 新建重复任务 | File › New Repeating To-Do | 新命令 `repeat.new_todo`，放在「新建」分组里，没有快捷键（Things 也没有）。它先在当前列表新建一项「新建重复任务」（当前列表不能新建时，放到随时），然后打开对话框。点「取消」会撤掉这一项，什么都不留下。点「好」以后跳到「重复」列表，打开卡片，并选中标题，方便直接改名 | 没有 |
| 2 事项 › 重复… | Items › Repeat，⇧⌘R | 原来的 `repeat.set` 就是 ⇧⌘R，保留了，菜单文字改成「重复…」。`repeat.edit`（修改重复规则）不再单独占一个菜单项，因为 ⇧⌘R 在模板上打开的是同一个对话框，Things 也只有一项 | 菜单里有「添加重复…」和「修改重复规则…」两项 |
| 2 行菜单 | — | I2 在做行菜单，这里只保证命令都在、可用条件对。`repeat.set`、`repeat.edit`、`repeat.pause`、`repeat.resume`、`repeat.stop`、`repeat.create_next` 都经过 `KeyDispatcher.disabledReason`，I2 可以直接用 | — |
| 2 项目 ··· › 重复 | Project › More › Repeat | 项目标题右边加了一个 ···，菜单里有「重复…」 | 没有 |
| 3 模板图标 | 标题前面一个蓝色的圆形循环箭头 | 列表行和标题栏都用 `arrow.clockwise.circle.fill`，颜色是新加的 Theme token `repeat-arrow`（浅色 / 深色各一个值），放在标题前面。副本行上不再显示图标（Things 的截图里副本没有图标） | 灰色的 `arrow.triangle.2.circlepath`，模板和副本都显示 |
| 3 副本卡片 | 「This is a copy of a repeating to-do」，点了跳到模板 | 卡片右下角显示「这是重复任务的一份副本」，点了跳到「重复」列表并选中模板。原来的芯片换成了这一行字 | 「仅此副本 · 打开模板」，点了跳到模板所在的列表；没有容器的模板会落到随时，但随时里找不到它 |
| 4 规则菜单 | 点规则：Edit Rule…、Create Next Copy、Show Previous Copy、Pause / Resume、Stop | 模板卡片右下角显示「⟳ 每月第三个周二」，暂停时末尾加「（已暂停）」。点了弹出菜单：修改规则…、创建下一份、显示上一份、—、暂停 或 恢复、停止。还没有副本时「显示上一份」不能点。停止前先确认，之后模板变成普通任务。每一项发的命令和菜单栏一样 | 创建下一份、暂停、恢复在对话框底部 |
| 4 批量 | 多选模板时可以暂停、恢复、停止，不能改规则 | 多选时暂停、恢复、停止可用，一次撤销；「修改规则」显示为不可用，原因是「一次只能对一项操作」或「先选中一个重复模板」 | 批量命令原来就有 |
| 5 「重复」列表 | 先列不属于任何领域和项目的，再按领域、项目分组；按下一次出现的日期排；暂停的、等待中的放在最后 | 快速查找的「重复任务」打开 `ViewID.repeating`。核心的 `repeating_list()`：<br>• 先是普通组，再按侧边栏顺序列领域和项目；<br>• 组内按下一次出现日排，没有下一次的排在组尾；<br>• 暂停的、等待中的（「完成后」模式）放在最后的灰色「已暂停」组。<br>每行依次是：灰色日期块（一周内写「周四」，其余写「9月2日」）、蓝色箭头、标题。标题栏是蓝色箭头加「重复任务」。这个列表不能新建任务 | 没有这个列表，快速查找跳到计划 |
| 6 清单 | 模板里的清单不能勾 | 模板卡片里，清单的复选框显示为不可用，鼠标停在上面会提示「模板里的清单不能勾选，请在副本里勾选」，清单的标题照样能改。核心本来就拒绝勾选（C3） | 点了以后弹出核心的报错 |
| 6 副本、重复项目里的任务 | 副本不能再设重复；重复项目里的任务不能单独重复，菜单项不出现 | 「重复…」显示为不可用，并说明原因：「这是重复任务的一份副本，请修改它的模板」，或「重复项目里的任务不能单独重复」。计划视图里的预测行也算副本 | 点了才报错 |
| 6 提前完成 | 勾选模板，或者勾选计划视图里排好的那一份 | 已经有了，核实过：`CoreTaskStoreRepeatTests.testCheckingTheTemplateCompletesTheNearestOccurrence`、`testCheckingAForecastRowCompletesThatOccurrenceEarlyAsOneUndoStep`、`RepeatCommandTests.testCheckingAForecastRowWithCommandKCompletesItEarly` 都通过 | 有 |

## 2. 截图（`docs/things-reference/`）

| 内容 | 浅色 / 深色 |
|---|---|
| 对话框：每月第三个周二，加每月最后一个工作日；勾了添加截止日期，提前 5 天，下面有说明行；设了提醒 | `daybook-repeat-dialog-light.png` / `-dark.png` |
| 「重复」列表：倒垃圾（周四）在最前面；然后是家庭、工作、爱好三组；最后是灰色的「已暂停」 | `daybook-repeat-list-*.png`，对照 `repeating-list-mac.jpg` |
| 模板卡片：规则行「每月第三个周二」，下面是弹出的规则菜单，「显示上一份」显示为不可用 | `daybook-repeat-template-card-*.png` |

截图由 `Tests/DaybookAppTests/RepeatShotProbe.swift` 生成。只有设置了 `DAYBOOK_REPEAT_SHOTS=<目录>` 才会跑。它用 cacheDisplay 绘制，所以锁屏时也能出图。
对话框本来在弹窗里，探针把它单独画了一次。弹出的菜单是一个系统窗口，画不进窗口内容，所以探针按菜单项自己画了一份放在规则行下面，样子是近似的。

## 3. 测试

```
$ cd core && cargo test --no-fail-fast
passed 378 failed 0 ignored 3        # 原来 370；新增 repeat_rules 5 个、repeat 2 个、commands 1 个；contract_fixtures 的 repeat.json 多了 5 步
$ cargo clippy --all-targets -- -D warnings   → 0 条
$ cargo fmt --check                            → 无差异

$ scripts/build-xcframework.sh && cd apps/macos && swift test     # 跑了两次
8 个测试包全部通过，两次都是：
  DaybookAppTests、DaybookCommandsTests、DaybookCoreStoreTests、DaybookCoreTests、
  DaybookListTests、DaybookPlatformTests、DaybookQuickFindTests、DaybookSidebarTests
通过 607，跳过 17，失败 0

$ scripts/csharp-binding-smoke.sh   → Total tests: 33, Passed: 33（契约重放包括新的 repeat.json）
$ scripts/app-smoke.sh              → 见第 7 节
```

**跳过的 17 个**（都是原来就有的，这次没有新增跳过）：
- 7 个需要亮着、没有锁的屏幕：
  - `CardLayoutTests` 的 5 个；
  - `NewTaskUserPathTests.testNewTasksEndedBySidebarClickOrReturnKeepTheirCellsFullHeight`；
  - `PopoverAnchorTests.testOnScreenThePopoverTouchesTheSelectedRow`。
- 10 个是截图探针，需要设置环境变量才跑：
  - `AnchoredPopover`、`CardTags`、`CardTagsInline`、`Checklist`、`Group`、`JumpStart`、`ListIcons`、`Sidebar`、`TagBar`、`ThingsRow`；
  - 加上这次的 `RepeatShotProbe`。它也是不设变量就跳过，生成截图时另外单独跑过。

**测试先写**：每一步都先写测试，确认它失败（编译不过，或者断言失败），再写实现。

| 测试 | 内容 |
|---|---|
| `core/.../tests/repeat_rules.rs`（新增 5 个） | 第三个周二；最后一个工作日和第一个周末日（BYSETPOS）；每年的某月某日和某月第 N 个星期几（BYMONTH），包括每年 3 月最后一个工作日；多条日期规则取并集（两条落在同一天只算一次，UNTIL 和 COUNT 对并集生效）；不合法的规则（几行的频率、间隔或 UNTIL 不一致，BYSETPOS 用错地方，BYMONTH 用在非每年规则上，每年规则缺 BYMONTH） |
| `tests/repeat.rs`（新增 2 个） | 「重复」列表的分组、排序、已暂停组和下一次出现日；提前完成以后，「下一次」跳过那一期；回收或停止的模板不再出现在列表里 |
| `tests/commands.rs` | `repeat.new_todo` 在「新建」分组，作用域是窗口，不需要选中项 |
| 契约样例 `repeat.json`（新增 5 步） | 每月第三个周二加每月最后一个工作日：计划视图预测出 1/19、1/29、2/16、2/26、3/16、3/31；改成每年 3 月 15 日加每年 2 月最后一个周五：预测出 2/26、3/15。Rust、Swift、C# 三个重放器都通过 |
| `RepeatPickerModelTests`（重写，共 12 个） | 第一个选项；每周的 ＋ 和 –；每月的各种规则（几号、第 N 个、最后一个工作日、几条合起来）；每年的规则；换种类时日期规则回到默认值；结束和截止日期；说明行；已有规则能还原；中英文描述；预览；每行控件的选项 |
| `CoreTaskStoreRepeatTests`（新增 1 个） | 「重复」列表经过 FFI 以后的分组、下一次出现日；重复命令会通知 `.repeating` 刷新 |
| `RepeatRowTests`（新增，4 个） | 模板标题前的蓝色箭头，副本没有；「重复」列表的分组、灰色的已暂停组、日期块（周四 / 9月2日）的位置、不显示领域名；模板卡片的规则行和副本那一行字；模板里的清单不能勾 |
| `RepeatThingsTests`（新增，11 个，用真实窗口和真实命令） | ⇧⌘R 打开对话框，＋ 加到周一到周五，– 去掉一条，点「好」写入；每月第三个周二加截止日期，说明行和预览；「完成后」模式隐藏日期规则、结束和截止日期；Esc 不写入；文件 › 新建重复任务（菜单结构，取消就撤掉，点「好」后打开卡片）；项目 ··· › 重复；副本、预测行、重复项目里的任务不能设重复，「修改规则」必须选中一个模板；规则菜单的每一项；批量暂停和恢复，一次撤销；副本那一行字跳到模板；快速查找的「重复任务」打开列表 |

**改了别人的 4 条测试**（行为变了）：

| 测试 | 原来测什么 | 为什么改 | 现在测什么 |
|---|---|---|---|
| `ChecklistDesignTests.testTickingATemplatesChecklistShowsTheCoresError`，改名为 `testATemplatesChecklistCannotBeTicked` | 点模板里的清单复选框，界面显示核心的报错 | 复选框现在是不可用的 | 复选框不可用，点了不发命令；核心照样拒绝勾选 |
| `CatalogConsistencyTests.testEveryEnabledCommandIsInTheMenuOnceWithItsKey` | 每条已启用的命令都在菜单里出现一次 | `repeat.edit` 不再单独占菜单项 | `CommandMenuBuilder.notInMenu` 里的命令（目前只有 `repeat.edit`）不在菜单里 |
| `CoreTaskStoreTests.testDiskLibrarySnapshotsRestoresAndSurvivesReopening` | 从快照恢复后，要刷新的视图正好是 7 个系统视图 | 恢复以后「重复」列表也要刷新 | 期望的集合里加上了 `.repeating` |
| `RepeatPickerModelTests` | C1 的模型接口 | 模型整个重写了 | 按新的模型接口重写 |

**变异检查**（故意改坏代码，确认测试变红，之后已经改回）：
- 核心规则 3 处：BYSETPOS 取负数位置时差一、只认第一条日期规则、忽略 BYMONTH。全部变红。
- 「重复」列表 4 处：暂停的混进普通组、按标题排而不是按日期排、「下一次」不跳过已经消费的期次、出现日不减提前天数。全部变红。
- Mac 数据层 2 处：不通知 `.repeating` 刷新、不读 `nextAppear`。全部变红。
- 对话框模型 5 处：只剩一条时也能去掉、BYSETPOS 漏写、换种类时不重置日期规则、「完成后」模式也带截止日期、「完成后」模式也带结束条件。全部变红。
- 界面 6 处：
  - 副本也显示箭头：变红；
  - 模板的清单能勾：变红；
  - 不检查副本：变红；
  - 「修改规则」不检查是不是模板：一开始我以为测试变红了，其实是改坏后编译不过，被我当成了「测试通过」。加了断言、修好检查脚本以后，确认它会变红；
  - 新建重复任务取消后不撤掉：变红；
  - 日期块不只在「重复」列表显示：**没有变红**。原因是核心只在「重复」列表里填下一次出现日，Swift 这边的判断是多余的保险，从 Swift 测不到；核心那边已经有测试。
- 「重复」列表显示领域名：变红。

## 4. 对共享位置的改动（请合并时看一下）

| 文件 | 改了什么 | 原因 |
|---|---|---|
| `core/daybook-core/src/commands.rs` 和导出的 `catalog.json` | 在 `project.create` 前面加了一行 `repeat.new_todo` | I2、I3 可能也在这个文件里加命令，合并时如果冲突，只是行的位置不同 |
| `domain.rs` | `SectionKind` 末尾加了 `Paused` | — |
| `repeat.rs` | `RepeatInfo` 加了 `next_appear` 字段（只在 `repeating_list` 里填） | — |
| `views.rs` | 新增 `group_by_container`：按组分，但保持传进来的顺序 | 原来的 `grouped` 按 sort_order 排，不能直接用 |
| `daybook-ffi` | 只追加：`FfiItemRow.next_appear`、section kind `paused`、`repeating_list()` | — |
| `DaybookStore/Model.swift` | `ViewID.repeating`、`TaskSection.Kind.paused`、`TaskRow.nextAppear` | — |
| 所有对 `ViewID` 做穷尽 switch 的地方 | 各加一个分支 | 编译器要求。其中 I1 的 `ListIcons.swift` 只改了一行：`.heading, .tag, .repeating: return nil` |
| `OrganizeWindows.swift` 的 `ListTitleView` | 加了「重复」列表的蓝色箭头和项目的 ··· 按钮；标题右边多留了 28pt，给 ··· 用 | 这是 I1 改过的视图，我只做了追加，没有改 I1 的图标逻辑 |
| `Theme.swift` | 末尾加了 3 个 token：`repeat-arrow`、`date-chip`、`on-date-chip` | — |
| `KeyDispatcher.swift` | `FocusContext` 加了 3 个带默认值的字段；`DisabledReason` 加了 3 个原因；`repeat.set` 和 `repeat.edit` 有了自己的检查；「重复」列表里不能新建 | — |
| `CommandMenu.swift` | 新增 `notInMenu` | — |
| `AppWindowActions` | 加了 `newRepeatingToDo()`，有默认实现 | — |
| `TaskStore.swift` | 新协议 `RepeatReading`，`CoreTaskStore` 实现了它 | — |
| 中英文文案 | 各加了约 80 条；改了 `command.repeat.set` 的文字（「添加重复…」改成「重复…」）和 `repeat.deadline` 的文字 | — |

## 5. 和 Things 不一样、或者还没做的

1. **规则菜单的「显示上一份」**：跳到最近生成的那一份副本（可能已经完成，在日志里）。Things 没有说清楚「上一份」指哪一份，我按「最近一份」做了。
2. **项目的 ··· 菜单只有「重复…」一项**。Things 的 More 菜单里还有完成、删除等，不在这次的范围里。
3. **对话框的预览行**：日期多的时候会换行，比如「1月14日（1月19日截止）」中间会断开。Things 没有预览行，这是 C1 留下的；要不要保留、怎么排版，请协调者决定。
4. **说明行**：只有「每月某一天」能写成「每月 15 日截止，10 日出现」。其他规则（第 N 个星期几、每周、几条规则）写的是通用句：「在重复日截止，提前 N 天出现」。
5. **英文的 `repeat.year_day`** 写的是「March 15」；每年的第 N 个星期几写的是「November, the fourth Thursday」，读起来不太自然，需要请会英文的人看一下。
6. **新建重复任务**：核心不存空白任务，所以先用「新建重复任务」作为标题，点「好」以后选中标题等用户改名。如果用户点了「取消」，靠撤销把这一项撤掉（只在撤销栈顶正好是这次新建时才撤）。
7. **行菜单**：I2 在做。这里只保证命令和可用条件对，没有往行菜单里放任何东西。
8. **运行时的约束冲突提示**：`swift test` 的输出里有 90 条「Conflicting constraints detected」。不是编译警告，`Sources` 里没有编译警告。其中 77 条来自原有的测试，13 条来自这次新加的卡片测试，原因和原有的卡片测试一样：小窗口里展开卡片。

## 6. 需要人工验证的步骤（没有做过）

用临时数据目录打开：`T=$(mktemp -d); open -n -g --env DAYBOOK_DATA_DIR="$T" apps/macos/build/Daybook.app`。
不要碰 `~/Applications` 里的正式应用。

1. **文件 › 新建重复任务**：
   - 对话框弹出时，挂在新建的那一行下面；
   - 点「取消」后，这一行消失；
   - 点「好」后，跳到「重复」列表，卡片打开，标题被选中。
2. **对话框**：
   - Tab 的顺序对不对；
   - 加几条规则后，弹窗会变高，看看会不会超出屏幕；
   - VoiceOver 能不能读出顶部的描述和预览。
3. **规则菜单**：弹出的位置在规则行下面；深色模式下好不好看。
4. **项目的 ···**：位置在标题后面；标题很长时会不会被挤掉。

## 7. 冒烟

`scripts/app-smoke.sh` 在最后一个提交上跑过：`app smoke: ok`。
- 签名验证通过；
- 写入，然后重启验证；
- 在后台启动；
- 同一个库开第二个实例时，它把显示交给第一个后退出；
- 换一个库可以和第一个同时运行。

用的是临时目录和临时数据，没有碰 `~/Applications/Daybook.app`，也没有碰用户数据；跑完后没有残留的进程。

## 8. 合入 I2（main `1264169`）

I2 合进 main 以后，我把 main 合到了本分支。冲突有三处：
- 中英文文案各一处：两边新加的键都保留了；
- `OrganizeWindows.swift` 的 `ListTitleView`：两边都给项目标题加了 ···。

处理方法：

| 地方 | 现在用的 | 去掉了 / 改了什么 |
|---|---|---|
| 项目标题的 ··· 和菜单 | I2 的 ··· 按钮和 `projectMenu(from:)`。它的菜单里已经有「重复…」，调用的就是 `pickRepeat` | 去掉了我自己加的 ··· 按钮、`projectMenu()` 和 `performProjectMenuItem`；文案 `project.more` 已经没有地方用了 |
| 「重复」列表的蓝色箭头 | 加在 I2 的标题视图上 | — |
| 行菜单（I2 的 `RowContextMenu`） | 原来就有「重复…」（`repeat.set`），我没有加新的项。新加了一个钩子 `TaskListController.isCommandEnabled`：窗口拿命令目录和当前焦点算出能不能用，和菜单栏是同一套条件。行菜单的每一项都按它决定能不能点，所以副本、重复项目里的任务的「重复…」会置灰 | 这样一来，别的项在菜单栏里不能用时，在行菜单里也会置灰（以前一律能点） |
| 带闭包的菜单项 | I2 的 `ClosureMenuItem`（DaybookApp 模块） | 我在 DaybookList 里也有一个同名的类，改名为 `RuleMenuItem`，避免重名 |

测试：
- `RepeatThingsTests` 改成用 I2 的项目菜单；
- 新增断言：副本行的右键菜单里「重复…」不能点，普通行的能点；
- 变异检查：去掉 `isCommandEnabled` 后，这条测试变红。

合并后重新跑了一遍：

| 检查 | 结果 |
|---|---|
| `cargo test --no-fail-fast` | 通过 380，失败 0（加上了 I2 的测试） |
| clippy、fmt | 无问题 |
| `swift test`（跑了两次） | 8 个测试包都通过：通过 632，跳过 12。跳过的都是截图探针，其中包括 I2 的 `MoveMenuShotProbe` 和我的 `RepeatShotProbe`。这次屏幕亮着，所以原来那 7 个需要屏幕的测试也真的跑了，都通过 |
| C# 冒烟 | 33/33 通过 |
| `app-smoke.sh` | 通过 |
