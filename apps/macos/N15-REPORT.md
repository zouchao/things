# N15：项目页顶部照 Things 排

分支 `w-n15`，从 main `84108b2` 开出。没有推送，也没有合并。

用户的话：「项目的详情顶部也按照things的这个布局来」。参考图：`docs/things-reference/project-header-mac-user.png`（用户的截图，
从 `/tmp/mspec/n15-things-project-header.png` 拷过来，只自己用，不随应用发出去）。

## Things 是怎么做的（查证）

参考：用户截图；`docs/things-reference/` 里的 `project-notes-poster-mac.jpg`（Vacation in Rome）、`headings-project-mac.jpg`
（Write User Guide）、`project-completed-mac-dark.png`、`move-and-dates-mac-detail.jpg`；README 的「Project notes」「Tags on Mac」
「Areas」几节；支持文章（curl 取，2026-12-23）：2803579「Scheduling To-Dos in Things」、2785159「Keyboard Shortcuts for Mac」、
2803573「Things URL Scheme」。

1. **布局**（用户截图）：第一行是蓝色进度圆环、大标题、`···`。下面每样东西各占一行，行与行之间一条细线：
   「★ Today」→ 红旗「Deadline: Wed, Apr 21」+ 灰色「today」→ 标签胶囊「Video」→ 灰色占位「Notes」。然后是分组和任务。
2. **没有值的行不出现**：`project-notes-poster-mac.jpg`、`headings-project-mac.jpg` 两个项目都是随时、没有截止日、没有标签，
   标题下面直接是备注，没有空行，也没有线。
3. **备注空的时候显示占位**：用户截图里没写备注的项目照样有灰色「Notes」；`project-completed-mac-dark.png` 有备注时就是那段文字。
   所以备注一直在（Errand 原来就是这样，J2）。
4. **怎么改、怎么去掉**：
   - When：2803579「To add, modify, or remove dates and reminders, go through the When date picker. The Clear button removes any
     existing schedules and assigns the task to Anytime.」点了打开 When 面板，「清除」= 移到随时，那一行就没了。
   - 截止日：2803579「To remove a deadline from a to-do or project, tap the deadline and hit the Clear button inside the date picker.」
     点那一行打开截止日面板，「清除」去掉。项目的截止日在表头的写法：README（I3）「Deadline: Mar 10, 2026  120 days left」
     （别的年份带年份），用户截图「Deadline: Wed, Apr 21  today」（今年写星期 + 月日）。
   - 标签：2785159「Edit tags for selected item ⇧⌘T — If your cursor is in the title of a project/area, it'll jump to the tag field.」
     标签在标题下面有自己的「tag field」。点胶囊编辑标签；去掉标签在标签编辑里做（卡片里是选中胶囊按 ⌫，README「Tags on Mac」）。
   - 备注：点进去原地编辑（README「Project notes」）。
5. **领域**：同一句快捷键说明「title of a project/area … jump to the tag field」，所以领域也有标签那一行。领域没有日期
   （2803579 只讲任务和项目的 When / Deadline；README「Areas」：领域是长期的，不能完成），也没有备注（N9 已查过：「areas and headings have no notes in Things」）。
   所以领域只有标题和标签行。

## 做了什么

### 界面（`ErrandList/ProjectHeaderFields.swift`，新文件）
- `ProjectHeaderFields`：标题下面的 When、截止日、标签三行，每行上面一条 `Theme.line` 细线；有行时备注上面再一条线。
  一行都没有时高度 0，没有线，备注紧跟标题（和原来一样）。
- When 行：今天（或更早）「★ 今天」，今晚「🌙 今晚」，以后的日子「📅 周二 12月22日」（不是今年加年份「周二 1月5日 2027」），某天「某天」；
  图标是 Things 的符号（J1）。随时、收件箱没有这一行。
- 截止日行：旗子 +「截止：周五 12月18日」（今年）/「截止：2027年3月10日」（别的年份），后面灰色的相对日子：
  「今天」「还剩 N 天」「已过 N 天」（en：today / N days left / N days ago，单数 1 day left / 1 day ago）。今天到期或已过期时
  文字是 `Theme.deadlineText`、旗子 `Theme.deadlineIcon`（红），还没到期是普通文字色。
- 标签行：和卡片里同一种实心胶囊（`CardTagRow`），放不下换行，高度跟着行数。
- 每一行是一个按钮，读屏读「更改计划日期 今天」「标签：视频」等。

### 窗口（`MainWindowController.swift`、`OrganizeWindows.swift`）
- 表头在标题和备注之间，左边和饼图、备注对齐，高度按 `fittingHeight` 改约束（和备注一样）。
- 点 When / 截止日 / 标签：用原来的 `pickWhen` / `pickDeadline` / `editTags`（同样的面板、同样的命令、同样的撤销），
  只多一个 `anchor` 参数：面板挂在被点的那一行下面、左边对齐。项目 ··· 菜单、快捷键照旧。
- `refreshHeader()` 每次都重算这几行；它本来就在列表重查（`onHeaderChange`，任何写入都会触发，别的窗口的也一样）时调用，
  所以别的窗口、撤销、命令行改了项目，这几行马上跟着变（测试 `testAnotherWindowsChangeShowsUpAtOnce`）。
- 标签从标题后面的灰色小字（K4 的 `ListTitleView.tagLabel`）挪到自己的那一行，`tagLabel` 删掉了；
  `AreasThingsTests.testTaggingAnAreaShowsTheTagsByTheTitle` 改成看标签行。
- 备注没改：仍是 `ProjectNotesView`，经 `store.edit`（`todo.save_close`）保存、可撤销，空时灰色「备注」（J2 的测试照旧通过）。
- 文案：`project_header.due_today / day_left / days_left / day_ago / days_ago`，zh-Hans + en，追加在两个 json 末尾。
  `scripts/unused-l10n-keys.py --check` 通过。
- **没有改核心**：项目的 when、deadline、tags、notes 原来就在 `TaskRow` 里。

## 截图

`ERRAND_PROJECTHEADER_SHOTS=<目录> swift test --filter ProjectHeaderShotProbe`：

| 内容 | 浅色 / 深色 |
|---|---|
| 全部填满：今天、今天截止、标签「视频」、空备注 | `docs/things-reference/errand-projectheader-filled-light.png` / `-dark.png` |
| 全部为空：随时、没有截止日、没有标签：只有灰色「备注」 | `docs/things-reference/errand-projectheader-empty-light.png` / `-dark.png` |

## 测试

`Tests/ErrandAppTests/ProjectHeaderTests.swift`（10 个，先写，编译失败 → 实现后通过）：顺序和对齐、空项目没有行也没有线、
When 的四种写法、截止日的相对日子和颜色、英文写法、点击打开面板并挂在那一行下面、面板里「清除」去掉那一行（撤销回来）、
别的窗口的修改马上显示、领域只有标签行、别的列表没有这一块。

反向检查（每次只改一处，跑 `ProjectHeaderTests`，然后还原）：
- 去掉 `refreshHeader()` 里的 `refreshHeaderFields()`：37 处失败（内容、实时更新都挂）；
- 随时也显示 When 行：17 处失败；
- 一行都没有时也画备注上面的线：2 处失败；
- 面板不挂在那一行：3 处失败。

验证：
- `cd core && cargo test --no-fail-fast`：517 通过，0 失败（几个本来就 `#[ignore]` 的 bench）；`cargo clippy --all-targets -- -D warnings`、
  `cargo fmt --check` 干净。
- `scripts/swift-test.sh` 跑了两遍：两遍都是 984 个测试、0 失败。跳过的 34 个全是截图探针（`*ShotProbe`、`JumpStartScreenshot`，
  只有设置了环境变量才跑），没有跳过显示相关的测试。
- `scripts/csharp-binding-smoke.sh`：44/44 通过。
- `scripts/app-smoke.sh`：ok（临时数据目录，不碰用户数据）。

## 没做 / 和 Things 不同的地方
- Things 的标签行可能能直接在行里打字加标签（「tag field」）；Errand 点标签行打开的是原来的深色标签面板（M1），一样能加、能去掉，
  只是不在行里打字。截图看不出 Things 在项目表头里的具体交互，没有照猜。
- 截止日行没有卡片里那样的 ×：Things 截图里也没有，去掉截止日走面板里的「清除」（2803579）。
- 提醒时刻（When 带时间）没在 When 行上显示：用户截图里没有，项目上的提醒很少见。
