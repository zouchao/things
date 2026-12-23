# N18 报告：任务的右键菜单补齐成 Things 的样子

基于 main 84108b2。提交范围 `84108b2..8e43ddb`（报告这次修订之后是下一个提交）。没有推送，没有合并。

## Things 怎么做（先查的）

- **用户截图** `docs/things-reference/context-menu-mac-user.png`（从 `/tmp/mspec/n18-things-context-menu.png` 拷来）：
  When… ⌘S · Move… ⇧⌘M · Tags… ⇧⌘T · Deadline… ⇧⌘D · Complete › · Shortcuts › · — · Repeat… ⇧⌘R · Get Info… ·
  Duplicate To-Do ⌘D · Convert to Project · Delete To-Do ⌫ · — · Remove From Project · — · Share ›。
  截图里的任务就在它的项目里，所以没有 Show in Project；Convert to Project 没有省略号。
- **README 第 59 行**（文章 9651894）还列了 Convert to Note、Show in Project。
- **快捷键文章 2785159**（curl 取的）：「Edit dates」一节是 Start Today ⌘T、This Evening ⌘E、Anytime ⌘R、Someday ⌘O、
  开始日 ±1 天 / ±1 周（⌃] ⌃[ ⌃⇧] ⌃⇧[）、Clear、Deadline ±1 天 / ±1 周（⌃. ⌃, ⌃⇧. ⌃⇧,）。
  文章和发布说明都没写 Shortcuts › 里具体是哪些；按这一节填（全是已有命令）。
- **发布说明** `culturedcode.com/things/releasenotes/`（curl 取的）：
  - 3.11：「See the exact date and time when a to-do or project was created or completed. Go to Items > Get Info.」
    3.22 以后修过「Fixed date formatting in the Get Info dialog」：Get Info 是个对话框，显示创建、完成的时间。
  - 1.4.3：「Tasks now show their creation date and last modified date in the action menu」。
  - 3.24.1：右键菜单新增「Ask Siri」（我们没有，不做）。3.21.13：右键菜单里恢复了「Log Completed」。
  - 3.26：新增 Edit › Copy As（纯文本、JSON、Things 链接），Share 菜单里的 Copy 命令换了图标。
- **URL scheme 文章 2803573**：「control-click on the to-do and choose Share → Copy Link」：Things 的 Share › 有拷贝链接。
- 多选、项目行、日志、垃圾箱里 Things 的右键菜单具体长什么样，文章和发布说明里都没有图或文字；下面按 Things 的命令规则推，并写明。

## 做了什么

`RowContextMenu.items(for: Selection)`（`Sources/ErrandList/MoveMenu.swift`）按 Things 的顺序列项，
`TaskListController.contextMenu(forRow:)`（`TaskListView.swift`）把它建成 NSMenu：

| 项 | 命令 | 说明 |
|---|---|---|
| 计划… ⌘S / 移动… ⇧⌘M / 标签… ⇧⌘T / 截止日期… ⇧⌘D | 原有 | 右边显示快捷键 |
| 完成 › | todo.complete / cancel / reopen | 原有 |
| **快捷操作 ›** | when.today、evening、anytime、someday — 开始日 ±1 天 ±1 周 — 截止日 ±1 天 ±1 周、清除截止日期 | 新增；全是已有命令，各带自己的快捷键 |
| 重复… ⇧⌘R | repeat.set | 原有 |
| **显示简介…** | — | 新增，**置灰**（原因见下） |
| 复制任务 ⌘D | todo.duplicate | 标题跟着选中项 |
| **转换为项目** | `todo.convert`（N12） | 新增；命令目录里有了才亮 |
| 删除任务 ⌫ | todo.delete | 标题跟着选中项 |
| 从项目中移除 / 在项目中显示 ⌘L | 原有 | 「在项目中显示」只在不在这个项目里看着时才有（截图）；领域里的任务是「从领域中移除」「在领域中显示」 |
| **共享 ›** | — | 新增，系统共享 |

- **快捷键只显示、来源唯一**：菜单项的 keyEquivalent 由 `MacKeymap`（窗口把 `dispatcher.keymap` 交给列表）
  按菜单栏同样的规则填，不会对不上（测试逐项和 `CommandMenuBuilder` 生成的菜单栏比）。
  真正的按键仍然只经 KeyDispatcher：右键菜单只有弹出时才在跟踪按键，不会绕开分派器。
- **标题跟着选中项**（Things 的「Duplicate To-Do」）：一个任务「复制任务 / 删除任务」，一个项目「复制项目 / 删除项目」，
  多个任务「复制 2 个任务」，多个项目「删除 2 个项目」，混在一起「删除 3 项」。中英文都有。
- **项目行**：没有「转换为项目」（已经是项目），没有「从项目中移除」。
- **日志里的项**：完成 › 里是「标为未完成 / 标为取消」（原来就是），其余照常。
- **垃圾箱里的项**：只有「放回原处」（`todo.restore`，原有命令）— 显示简介… — 共享 ›。别的命令在垃圾箱里都没有意义
  （⌫ 在垃圾箱里本来就不动）。Things 没有单项「立即删除」（只有清空垃圾箱），我们也没有这个核心命令，不加。
- **分组标题行**：右键出来的是它 ··· 菜单里的那些（新建任务、重命名、移动…、归档、转换为项目），走同一个 `performHeadingAction`。
  原来分组标题行右键什么都没有。
- **共享 ›**：先是「拷贝」，然后是能接纯文本的邮件、信息、隔空投送（`NSSharingService`，能用的才列），最后
  「更多…」是系统的 `NSSharingServicePicker.standardShareMenuItem`。内容是纯文本：每项的标题，下面一行起是备注，
  项与项之间空一行。**没有 Things 的「拷贝链接」**：我们没有 URL scheme 可以链回某个任务。

## 没做的、置灰的

- **显示简介…置灰**：核心的 `items` 表有 `created_at`、`updated_at`、`closed_at`，但 `ItemRow`（核心）和 FFI 的行都不带这几个时间，
  Swift 这边拿不到。要做得加 FFI 字段或一个新的查询，不是「现成的便宜路子」，所以按任务书保留这一项、置灰。
  以后做：核心加 `item_info(id) -> { created_at, updated_at, closed_at, list }`，界面一个只读小面板。
- **转换为笔记**：Things 3.22+ 的列表里能有笔记，我们没有笔记这种项，不列。
- **Ask Siri**（Things 3.24.1）、**Log Completed**（3.21.13 恢复到右键菜单）：不在用户截图里，不加。
- **拷贝链接**：见上，没有 URL scheme。

## 和 N12 的关系

- 协调者来信：N12 的命令 ID 是 `todo.convert`，N12 自己也在 `RowContextMenu.items` 里加了一项。本分支用同一个 ID，
  放在 Things 的位置（复制之后、删除之前）；在本分支上（还没有 N12）这一项在、但置灰（命令目录里没有）。
- 在临时工作树里试合并了 `w-n12`（d39dfe6）：`MoveMenu.swift`、`MoveMenuTests.swift` 有冲突，取本分支的一边即可；
  合并后「转换为项目」亮起、能用，`ContextMenuThingsTests` 全过。**会挂的是 N12 自己的
  `ConvertToProjectTests.testTheRowMenuHasConvertToProjectBetweenDuplicateAndDelete`**：它断言旧的整张菜单，
  标题是「转换为项目…」/「Convert to Project…」。本分支的标题用自己的键 `menu.row.convert_to_project`
  =「转换为项目」/「Convert to Project」，照用户截图（没有省略号；Things 菜单栏里有省略号，右键菜单里没有）。
  合并时把那条断言改成本分支的菜单（或者删掉整表断言，只留位置和可用），这是协调者的事，我没动 N12 的文件。

## 测试

先写测试（`Tests/ErrandAppTests/ContextMenuThingsTests.swift`，11 个，用 `contextMenuForTesting`），
在 84108b2 的 Sources 上跑：10 个失败（快捷键全空、没有新项、分组标题行没有菜单……），
只有「日志里标为未完成」原来就对。实现后全过。`MoveMenuTests` 里原来那条整表断言改成新顺序。

- 顺序与快捷键（照截图）；每个快捷键与菜单栏一致（逐项比 keyEquivalent 和修饰键，至少 10 个）；
- 快捷操作 › 的内容，点「开始于今天」「清除截止日期」真改了库；
- 显示简介置灰；转换为项目指向 `todo.convert`，目录里有了才亮；
- 共享 › 拷贝写出「标题\n备注」，有「更多…」；纯文本拼法；
- 多选「复制 2 个任务」、英文「Duplicate 2 To-Dos」等；项目行、项目和任务混选「删除 2 项」；
- 在项目 / 领域里显示只在不在那里时出现，领域的措辞，「从领域中移除」真移除；
- 日志：标为未完成；垃圾箱：放回原处真放回；分组标题行：··· 的那些，「转换为项目」真转换。

截图探针 `ContextMenuShotProbe`（`ERRAND_CONTEXTMENU_SHOTS=<目录> swift test --filter ContextMenuShotProbe`）真弹出菜单，
在跟踪期间 `screencapture -l` 截窗口：`docs/things-reference/errand-contextmenu-light.png`、`errand-contextmenu-dark.png`。

## 验证

- `cd core && cargo test --no-fail-fast`：517 过，0 失败，4 忽略（原有的 ignored bench）。
- `cargo clippy --all-targets -- -D warnings`、`cargo fmt --check`：干净（这次没改 Rust）。
- `scripts/swift-test.sh`：连跑两次全绿，改命令 ID 之后又跑了一次，都是 368 个、0 失败、34 跳过。
  跳过的 34 个全是截图探针（要设环境变量才跑），没有显示相关的测试被跳过。
- `scripts/csharp-binding-smoke.sh`：44/44 过。
- `scripts/app-smoke.sh`：ok（临时目录、临时数据目录）。
- 没碰 `~/Applications`、用户数据目录和 app.errand.dev / app.daybook.dev 偏好。

## 合并 main（4035f64：N12、N13、N14、N15、N16）之后

协调者让我自己 `git merge main`（不变基）。冲突在 `MoveMenu.swift`、`MoveMenuTests.swift`、`docs/things-reference/README.md`：

- **转换为项目只有一项**：用本分支 Things 位置上的那一项（复制之后、删除之前），命令是 N12 的 `todo.convert`，
  N12 加的那一项去掉了。现在命令目录里有它，这一项亮起、能用（测试点它，任务真变成项目）。
  标题照用户截图是「转换为项目」/「Convert to Project」，没有省略号；菜单栏「项目」菜单里仍是 N12 的「转换为项目…」。
  N12 的 `testTheRowMenuHasConvertToProjectBetweenDuplicateAndDelete` 改成新菜单和这个标题。
- **重复 ›**：保留 N13 的行为。选中的都是模板或计划里的期次时，「重复」是子菜单（修改规则…、创建下一份、显示上一份、
  暂停/恢复、停止；多选时只有暂停、恢复、停止）；其余情况仍是「重复… ⇧⌘R」。
  有子菜单的菜单项在 AppKit 里画不出快捷键，所以模板的子菜单把 ⇧⌘R 显示在「修改规则…」上：模板上 ⇧⌘R 打开的就是它，
  Things 3.22.4 也写「Restored the Shift+Cmd+R shortcut for Repeat > Reschedule」。键位同样来自 `MacKeymap`。
  新测试 `testRepeatSubmenuOnATemplateShowsCommandShiftROnEditRule`（去掉这一行赋值后它失败，已恢复）。
  N13 的 `RepeatThingsTests` 不用改，全过。
- README：两边的小节都留下，main 的（N14、N16、N12）在前，N18 的在后。
- 截图重拍：「转换为项目」现在是亮的；侧边栏没有垃圾箱一行是 N16（垃圾箱空时隐藏）。

合并后重跑的结果写在下面「合并后验证」。

### 合并后验证

- `cargo test --no-fail-fast`：531 过，0 失败，4 忽略；clippy `-D warnings`、`fmt --check` 干净。
- `scripts/swift-test.sh` 连跑两次：395 个，0 失败，39 跳过（全是要设环境变量的截图探针，没有显示测试被跳过）。
- `scripts/csharp-binding-smoke.sh`：45/45；`scripts/app-smoke.sh`：ok。
