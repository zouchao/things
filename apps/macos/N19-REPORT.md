# N19 报告：全局快速添加照 Things 的 Quick Entry，能设计划日期、标签、清单、备注和截止日

分支 `w-n19`，从 main `84108b2` 开出。提交范围是 `84108b2..` 本报告的提交，没有推送，也没有合进 main。

| 提交 | 内容 |
|---|---|
| `6e6739a` | 核心与 FFI：`QuickEntry` 多了 `checklist`（清单项）和 `new_tags`（面板里新建的标签名），和新任务在同一个命令、同一个撤销组里写；C# 契约重放的调用跟着改 |
| `5bd2aac` | 面板照 Things 重排：卡片（复选框、标题、备注、右下角四个图标、设了的值的行）+ 底栏（目标、取消、保存）；图标打开卡片用的选择器；保存时所有字段交给同一个 `QuickEntry` |
| `6a05e4c` | `cargo fmt` |
| `b7a8d4a` | 「取消」「保存」自己画（灰、蓝），面板不是 key 时也是 Things 的颜色；截图探针、浅色/深色截图、README 里的 Things 对照 |
| 本报告 | `apps/macos/N19-REPORT.md` |

## Things 怎么做（用户的截图、`move-mac-quickentry-sheet.jpg`、文章 2249437、2785159、Mac 发布说明；2026-12-24 用 curl 取）

- **样子**（用户截图拷成了 `docs/things-reference/quick-entry-mac-user.png`，只自用）：白色卡片，左上一个空复选框，后面是「New To-Do」占位，下面是「Notes」；卡片右下角四个灰色图标：日历（When）、标签、清单、旗子（截止日）。卡片下面一条浅灰底栏：左边「☐ Inbox」（目标列表的图标 + 名字，点了打开移动菜单），右边灰色「Cancel」、蓝色「Save」两个圆角按钮。**没有提示行。**
- **快捷键**（文章 2249437）：「All the shortcuts you are already familiar with from the main app also work in the Quick Entry window」。所以 ⌘S 是 When，⇧⌘T 是标签，⇧⌘C 是新建清单项，⇧⌘D 是截止日，⇧⌘M 是移动。快捷键文章 2785159 里这几个键和主窗口一样。发布说明里有「Fixed a bug where the cursor wouldn't move to the When field in Quick Entry when pressing Cmd+S」和「Restored support for Cmd+Delete in Quick Entry's checklists」，说明 Quick Entry 里 ⌘S 和清单都用得上。
- **保存和取消**（2249437）：「Use ⌘ Return in Quick Entry to close the pop-over and save your input」（3.22.10「Restored support for Cmd+Return in Quick Entry」）；「In Quick Entry, [Esc] dismisses the pop-over and discards what you've entered」。Tab 要打开 macOS 的「键盘导航」才能走到 Cancel、Save。
- **Quick Entry with Autofill**：⌃⌥Space，要装一个 Helper；在 Safari、Mail、Finder 里把网页、邮件、文件的链接放进备注；也能直接存进列表、分组标题下面。Errand 的 C5 已经有了（⌃⌥Space，读浏览器页、选中的文字），这次没改。
- 发布说明里还有「an expanded to-do in the Inbox or Quick Entry could shrink when adding a start date or deadline」：设了日期后卡片会变高，和展开的待办卡片一样。

## 做了什么

### 核心：一个命令写全部字段

`EntryInput` 原来就有 `when`、`deadline`、`list`、`tags`（已有的标签），这次加了两个字段：

- `checklist: Vec<String>`：清单项，按顺序；空白的丢掉。
- `new_tags: Vec<String>`：面板里「新建标签“…”」的名字。保存时才建，和新任务在同一个撤销组里。已有同名（不分大小写）的标签就用那个，不重复建。

都在 `quick_entry::create` 的同一个 `Sink` 事务里跑，所以是**一个命令、一次撤销**：撤销后任务、清单和新标签一起没了。任何一个字段不合法时（截止日写了「someday」）什么都不写，新标签也不建。外部入口（URL、CLI）不填这两个字段，行为不变。

FFI 的 `FfiCommand::QuickEntry` 加了同名的两个字段，Swift 的 `CoreTaskStore.quickEntry(...)` 多了 `when / reminder / deadline / tags / newTags / checklist` 参数。选好的 When 写成核心 `parse_when` 认的文字（「2026-12-25 20:00」「tonight 21:30」「someday」），提醒跟在后面，由核心解析、写提醒。今晚、带提醒、某天都测了。

### 面板（`QuickAddPanel.swift`、新的 `ErrandList/QuickEntryFields.swift`）

- **卡片**：空复选框 + 标题（「新待办」/ “New To-Do”）+ 备注（「备注」）。备注换成卡片里的同一个 Markdown 编辑器（`MarkdownNotesView`），颜色和卡片一样淡一档。
- **右下角四个图标**：用卡片右下角同一组按钮（抽出 `TaskCellView.styleIconButton`，卡片和面板共用）。设了的那一项不再放图标，这一点和卡片一样。
- **设了的值**：都复用卡片的视图，没有新做。
  - When、截止日用卡片的日期行 `CardDateRow`。卡片里格式化这两行的代码挪进了 `CardDateRow.showWhen / showDeadline`，卡片和面板共用：「周二 12月22日 🔔 19:00」「截止：2026年12月24日 还剩 6 天」，× 去掉。
  - 标签用卡片的绿色胶囊行 `CardTagRow`。
  - 清单用卡片的 `ChecklistRowView`，放在备注下面，可以直接编辑。回车在下面加一项，空的一项回车结束清单回到备注；空的一项按 ⌫ 删掉它回到上一项。
- **选择器**：日历、旗子、标签图标，点日期行、标签行，还有快捷键，都打开卡片用的同一个选择器：Jump Start（`DatePickerController`，有自然语言、月历、今晚、某天、添加提醒）、截止日面板、标签面板（`TagPickerController`）。它们是没有箭头的深色面板，挂在图标或那一行下面，是快速添加面板的子面板。选的值先留在草稿里，不写库。在标签面板里「新建标签“…”」也只记在草稿里，保存时才建；面板里会列出它（打勾），再点一次就去掉。
- **底栏**：左边是目标按钮，前面是那个列表的图标（收件箱托盘、项目饼、领域立方体、无项目用随时的图标），点了照旧打开移动菜单（I2）。右边是灰色「取消」、蓝色「保存」。这两个按钮是自己画的：非激活面板常常不是 key（别的应用在前台），系统默认按钮的蓝色只在 key 窗口里画，`bezelColor` 也一样不生效，截图里试过。草稿不为空时，「取消」左边还有原来的小「丢弃」。
- **提示行去掉了**（Things 没有）。`quick_add.hint` 文案删了，占位也改回「新待办」/ “New To-Do”（Things 的占位）。自动填充读不到内容时的那行说明还在，放在原来预览的位置。
- 面板按内容改高度，上边不动（备注换行、多一项清单、标签换行时都会变）。

### 快捷键

| 键 | 面板里 | 依据 |
|---|---|---|
| ⌘S | 打开 When（Jump Start） | Things：主窗口的快捷键都能用；发布说明的 ⌘S |
| ⇧⌘T | 打开标签面板 | 同上 |
| ⇧⌘C | 在最后加一项清单并聚焦 | 同上 |
| ⇧⌘D | 打开截止日面板 | 同上 |
| 回车 / 「保存」 | 保存并关闭 | ui-design §5.5 |
| ⌘回车 | 保存并继续（面板留着写下一条） | ui-design §5.5、原来的行为；**和 Things 不同**，见下 |
| Esc / 「取消」 | 隐藏，保留草稿 | UX04；**和 Things 不同**，见下 |

键从 `MacKeymap.standard` 里查，和主窗口同一张表。输入法组字时不拦。

**和 Things 不一样、我没改的两处（请协调者决定）**：Things 的 ⌘Return 是「保存并关闭」，Esc 是「关掉并丢弃」。Errand 的 ui-design §5.5 和 UX04 定的是 ⌘回车保存并继续、Esc 保留草稿。任务说「Cancel 和 Esc 沿用现有的丢弃和确认行为」，所以这次照旧没动，只在这里写明。

### 自然语言和明确选的 When：谁赢

**明确选的赢。** 没选 When 时，标题里的日期照常识别：高亮可以点了撤回，下面一行是「→ 2026-12-19 · 提醒 15:00」，保存时核心从标题里解析。用 When 图标（或 ⌘S）选了日期以后：

- 标题里的日期不再高亮，按原文保存（核心收到 `parse_title: false`）；
- 预览行写「已选计划日期，标题里的日期按原文保存」/ “When is set; dates in the title stay as text”；
- 用 × 去掉选的 When，标题又会照常识别。

截止日、标签、清单和标题的识别不冲突：标题只识别 When 和时间。

### 其他细节

- 只设了字段、没写标题就保存：核心要求有标题或备注，所以不建，面板留着，红字说明「写个标题再保存」，焦点回到标题。
- 「随时」在快速添加里就是没有计划日期（Jump Start 的「清除」也给它），不显示成一行。
- 按钮和月历选日期时不带时间，已有的提醒留着（和卡片的 UX05 一样）；清除日期时提醒一起清掉。
- 草稿里的标签保存前被删了：去掉它，不让整条存不进去。选的目标后来删了照旧回到收件箱。
- 焦点：面板还是原来那个非激活浮动面板，选择器是它的子面板，都不激活本应用，也不会把主窗口拉到前台。没有改 `orderFront`、`activate` 之类的地方。
- ErrandPlatform 现在依赖 ErrandList（复用卡片的视图）、ErrandStore 和 ErrandCommands（快捷键表）。

## 测试

先写测试，看着它们失败，再实现，再做撤回检查。

- 核心 `errand-core/tests/quick_entry.rs`：
  - `quick_entry_takes_every_field_in_one_undo_step`：When 带提醒、截止日、已有标签加新标签、清单（含一个空白项）都写进去，明确的 When 让标题按原文保存，一次撤销全部撤掉、新标签也没了；
  - `quick_entry_new_tags_reuse_an_existing_name`：同名不分大小写，不重复建；
  - `quick_entry_with_a_bad_field_writes_nothing`。
  - 撤回检查：把清单和新标签那两段关掉，前两个测试失败；放回来通过。
- FFI `ffi_entry.rs`：`quick_entry_takes_checklist_and_new_tags`（类型转换和一次撤销）。
- `QuickAddStateFieldsTests`（状态机）：字段算草稿，Esc 后还在；保存交出所有字段并清空；只有字段没有标题时返回 `needsTitle`；丢弃清空。
- `QuickEntryLayoutTests`（面板、版式）：
  - 布局照 Things：复选框在标题前，备注在标题下，四个图标在卡片右边，底栏在卡片下，目标在左边，取消、保存在右边，没有提示行；
  - 设了值出现对应的行、图标收起、面板变高，× 去掉；
  - 清单行在备注下面，回车加一项，空的一项结束；
  - 「保存」交出全部字段，「取消」保留草稿和字段；
  - 只有字段没有标题；
  - 图标和 ⌘S、⇧⌘T、⇧⌘C、⇧⌘D 交给调用方，设了以后挂在那一行下面；别的键不拦；
  - 明确的 When 赢（不高亮，预览写明，标题原文）。
- `QuickEntryFieldsTests`（应用层，真实核心）：
  - 设全所有字段保存，存进选的项目，一次撤销全部撤掉；
  - 今晚带提醒、某天；没选 When 时标题里的日期照常识别；
  - 三个选择器把值填进草稿（Jump Start 的文字和建议行、截止日、标签面板里点已有的和新建的）；
  - 选择器是快速添加面板的子面板。
  - 撤回检查：协调器保存时不传 When、截止日、清单、新标签，`testSavingWithEveryFieldIsOneUndoableCommand` 和 `testTonightAndSomedayAndATitleDate` 失败；放回来通过。面板里「明确的 When 赢」关掉，`testAnExplicitWhenWinsOverTheTitle` 失败；放回来通过。
- 原来的快速添加测试（回车、⌘回车、Esc、丢弃、高亮撤回、自动填充、目标菜单、真实字段编辑器的按键路径、主窗口按键路由）都没改断言，全部通过。

## 跑了什么

- `cd core && cargo test --no-fail-fast`：521 个通过，0 失败。`cargo clippy --workspace --all-targets -- -D warnings` 干净，`cargo fmt --check` 干净。
- `scripts/swift-test.sh` 跑了三次（第一次在加截图探针之前，后两次在最后一个提交上）：每次 989 个测试，0 失败，跳过 44 个。其中 34 个是截图探针（没设环境变量就跳过），另外 10 个是**需要亮着、没锁的屏幕的显示测试**，这台机器上跳过了，和本任务无关：
  - `ChecklistInteractionTests`：`testDraggingTheHandleReordersTheChecklistAndNeverStartsARowDrag`、`testEscapeDuringARealDragPutsTheItemBackWithoutACommand`、`testTheTableRefusesARowDragThatStartsInsideTheChecklist`
  - `CardLayoutTests`：`testACardWithTagsIsAsTallAsItsRowAndShowsThePills`、`testAnExpandedCardIsExactlyAsTallAsItsRow`、`testExpandCollapseAndExpandAgainKeepCellsTheSizeOfTheirRows`、`testTheCardsTitleNotesAndChecklistAreInsideTheVisibleRow`、`testWhileEditingTagsInTheCardTheCellStaysAsTallAsItsRow`
  - `NewTaskUserPathTests.testNewTasksEndedBySidebarClickOrReturnKeepTheirCellsFullHeight`
  - `PopoverAnchorTests.testOnScreenTheDatePanelTouchesTheSelectedRow`
  - 卡片的日期行代码挪进了 `CardDateRow`，`CardLayoutTests` 这几个跳过的测试正好覆盖卡片高度。不跳过的卡片测试（`CardContentsTests`、`DateChipRowTests`、`CardTagsTests` 等）都通过了。
- `scripts/csharp-binding-smoke.sh`：44 个通过。
- `scripts/app-smoke.sh`：`app smoke: ok`（写、读、签名、第二个实例、两个库并排、重启后窗口回来；只用临时数据目录，后台启动）。
- `scripts/unused-l10n-keys.py --check`：没有多余的键，两种语言的键一致。

## 截图

`docs/things-reference/errand-quickentry-{empty,filled}-{light,dark}.png`，用 `ERRAND_QUICKENTRY_SHOTS=<目录> swift test --filter QuickEntryShotProbe` 生成（面板不上屏，cacheDisplay 画）。filled 那张是：标题、备注、两项清单、两个标签（一个是新建的）、周二带 19:00 提醒、截止日，目标是项目「准备节日」。

## 没做的、留给以后

- Things 的 ⌘Return（保存并关闭）、Esc（丢弃）和 Errand 现在的规定不同，见上面「快捷键」，要不要改请协调者定。
- Quick Entry 里的重复（⇧⌘R）、提醒单独设（⇧⌘A）没有图标，Things 的截图里也没有，这次没做。⌘S 打开的 Jump Start 里有「添加提醒」，能设提醒。
- 清单项在面板里不能拖动排序（卡片里能）。Things 的 Quick Entry 能不能拖，截图和文章里看不出来。
- 面板的顶边还不能拖动窗口（Things 3.23 加了）。
