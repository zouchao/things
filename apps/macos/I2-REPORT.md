# I2：移动，照 Things 3 的 Mac 版

分支 `w-i2-move`，从 main `bcf9306` 开出，先 rebase 到 `756baa0`，中途合入 main `e49098b`（I1 图标，没有冲突）。没有推送，也没有合进 main。
没有碰日期选择、自然语言（I3）和侧边栏图标（I1）。移动菜单里的收件箱、领域、项目图标用的是 I1 的 `ListIcon` 工厂。

## 对照

参考：Things 文章 9651894 的 Mac 部分；`docs/things-reference/README.md`「Move」；
`move-mac-basics-sheet.jpg`、`move-mac-advanced-sheet.jpg`、`move-mac-removing-sheet.jpg`、`move-mac-quickentry-sheet.jpg`。

| 步骤 | Things | Daybook（浅色 / 深色） |
|---|---|---|
| 选中一行按 ⇧⌘M：深色菜单挂在行下面，收件箱打勾，长领域只显示 3 个项目 | basics 第 2 行，quickentry 第 2 行 | `daybook-move-1-menu-light.png` / `-dark.png` |
| 输入「far prep」：分组标题，项目名在下面 | advanced 第 1 行 | `daybook-move-2-search-*.png` |
| 输入没有匹配的名字：只有「新建项目“…”」 | advanced 第 3 行 | `daybook-move-3-newproject-*.png` |
| 移走以后，原位置「1 项已移出收件箱 [好]」 | advanced 第 2、3 行 | `daybook-move-4-movedout-*.png` |

截图在 `docs/things-reference/`，由 `Tests/DaybookAppTests/MoveMenuShotProbe.swift` 生成（只有设置了 `DAYBOOK_MOVE_SHOTS=<目录>` 才跑）。
探针只画菜单自己的视图，不画系统的弹窗外框：外框用 cacheDisplay 画出来是一圈彩色的边，屏幕上并没有。
右键菜单是系统的 NSMenu，探针画不到，所以没有截图。它的各项由 `MoveMenuTests` 逐项检查。

## 做了什么

1. **核心：新建项目并移入**（`CreateProjectWith`，命令 ID `project.create` 带 `ids`）。新建一个不属于任何领域的项目，把选中项移进去，
   一个命令、一个撤销组。任一 ID 不存在时整组不写，空标题报错。只追加：FFI 新增 `FfiCommand::CreateProjectWith`。
   `organize.json` 契约样例覆盖了它，三个重放器（Rust、Swift、C#）都把带 `ids` 的 `project.create` 映射到它。
2. **核心：移动分组标题**（`MoveHeading`，新命令 ID `heading.move`）。分组连同它的任务移到另一个项目的末尾，一个撤销组。
   分组和任务之间是复合外键，所以分组在新项目里换成新行（新 ID），任务跟过去，旧分组删掉。这和 `convert_heading` 的做法一样。
   移回自己的项目什么都不改。`headings.json` 契约样例覆盖了它。
3. **命令目录**新增 `heading.move`（分组 ··· 菜单）和 `todo.remove_from_project`（右键菜单的「从项目中移除」，等于「无项目」）。
   目录导出文件已重新生成；`MacKeymap.unboundByDesign` 写明它们为什么没有键位。
4. **移动菜单模型**（`DaybookList/MoveMenu.swift`：`MoveMenuModel`）。`MoveTarget`、`TargetMoving` 放在 `DaybookStore`。
   - 没有输入时的顺序：收件箱、✕ 无项目、分隔线、不属于领域的项目、分隔线、每个领域（立方体图标）和它缩进的项目（饼图图标）。
   - 一个领域先显示 3 个项目，其余折成「显示另外 N 个项目」。点它（或回车）就地展开，高亮停在第一个原来折起来的项目上。
   - 当前所在的地方打勾，高亮也从它开始。多选的项不在同一个地方时不打勾。
   - 搜索：不分大小写的包含匹配，每个词都要出现。分组标题只在输入后出现。词可以一部分落在项目名、一部分落在分组名
     （「far prep」→ Travel to Faroe Islands 的 Preparation）。至少要有一个词落在分组名上，否则只输入项目名时会把它的每个分组都列出来。
   - 有输入、又没有同名的目标时，最后一行是「新建项目“…”」。只有移动任务时才有这一行。
   - 输入法组字期间的拼音不算输入，不过滤，回车也不确认。
   - 移动项目时只有「无领域」和各个领域；移动分组时只有项目；快速添加没有「无项目」和「新建项目」。
5. **移动菜单视图**（`MoveMenuView.swift`：`MoveMenuController`）。深色圆角底，浅色外观下也是深色，颜色和 H3 标签下拉列表一样。
   顶上是放大镜加「移动」/「Move」占位的搜索框，焦点一直在搜索框里，↑↓ 回车 Esc 照常工作。当前行右边打勾，高亮行蓝底。
   搜索出来的分组两行显示：分组名，下面是灰色的项目名。弹窗用 E2 的定位，挂在选中的行、卡片的 → 按钮或 ··· 按钮下面。
6. **入口**
   - ⇧⌘M（选中的行，以及打开的卡片里）、底部工具栏的 →、卡片右下角的 →、右键菜单的「移动…」：都是 `todo.move` → `showMove`，多选可以。
     原来的 `QuickMoveController` 只留给 ⇧⌘O 导航弹窗用。
   - 分组标题的 ···：新加一项「移动…」，菜单里只有项目，选了就调 `heading.move`。
   - 项目标题后面新加一个 ···（只有项目有）：完成项目、计划…、标签…、截止日期…、移动…、重复…、删除项目，都作用于项目本身，
     走和任务相同的弹窗和命令。其中「移动…」只列无领域和领域，当前领域打勾。
   - 快速添加：左下角新加目标按钮，默认显示「收件箱」。点了打开同一个菜单（只有收件箱、领域、项目和搜索出来的分组），
     选好以后按钮显示列表名，存的时候交给核心 QuickEntry 的 `list`。选中的目标会留到下次；它被删掉后就回到收件箱。
7. **已移出提示条**。移进去以后，如果有项离开了当前列表，原来的位置上出现一条灰底「1 项已移出收件箱」/「1 to-do moved out of the Inbox」，
   右边一个「好」/「OK」按钮。多项时是「2 项已移出…」，项目和领域里用列表名，也会读给读屏。
   点「好」、执行下一条命令、换列表，或者 4 秒以后，提示条就消失；重载时它会留在原位。还在当前列表里的移动（比如移到本项目的分组）不出这一条。
   提示条是模型里一种新的行（`TaskListModel.Row.Kind.notice`），不能选中。
8. **右键菜单**（右键或 ⌃-点按一行）。点在已选中的多行里会保留多选，否则先选中这一行。各项都是已有的命令：
   计划…（`when.jump_start`）、移动…（`todo.move`）、标签…（`tags.edit`）、截止日期…（`deadline.set`）、
   完成 ›（标为完成 `todo.complete` / 标为取消 `todo.cancel`，全部已关闭时是标为未完成 `todo.reopen`）、
   重复…（`repeat.set`）、复制任务（`todo.duplicate`）、删除任务（`todo.delete`），
   属于项目或领域时还有从项目中移除（`todo.remove_from_project`）和在项目中显示（`nav.reveal`）。
   - **没做的 Things 项**：快捷指令 ›、显示简介…、转换为项目…、转换为笔记（我们没有这些功能）；项目菜单里的「复制项目」「共享…」。
9. **字符串**：zh-Hans 和 en 都加了。插在原有顺序里，没有重排文件，免得和别的分支冲突。

## 测试（先写测试，再实现）

- 核心：`organize.rs` 新增两个测试（新建项目并移入、一次撤销、缺 ID 整组不写；移动分组、撤销、目标不是项目、移回原项目不改）。
  `commands.rs` 覆盖了新变体和目录；契约样例 `organize.json`、`headings.json` 各加了一段。
- `MoveMenuModelTests`（8 个）：行的顺序和打勾；↑↓ 跳过分隔线，「显示更多」就地展开；搜索不分大小写，分组写成「项目 › 分组」；
  跨词匹配；新建项目这一行（名字完全相同时没有）；组字不过滤；项目和分组各自的目标；一行任务当前在哪里。
- `MoveMenuTests`（10 个，真实窗口加核心）：⇧⌘M 经分派器在列表层执行，菜单里收件箱打勾、占位「移动」，多选一起移、一次撤销；
  提示条的位置、重载后还在、点「好」、下一个操作、过一会儿都会消失；新建项目一次撤销，而且留在收件箱；
  无项目和从项目中移除都保留计划日期；卡片里按 ⇧⌘M，菜单挂在卡片的 → 按钮上；工具栏 →；
  右键菜单的各项和顺序，每条命令都有处理、都是已启用的目录命令，右键点在多选里保留多选，移动和移除可以执行；
  分组 ··· 移动只列项目；项目 ··· 的各项，移到另一个领域、再移到无领域；快速添加的目标按钮和存进项目。
- 已有测试 `OrganizeListTests` 的分组菜单清单加了「heading.move」，`GroupedListTests` 的行简写补了 `.notice`。
- **改坏检查**：把下面 8 处逐一改坏再跑测试，每次都有测试失败：去掉打勾、不折叠长领域、分组不跨词匹配、不出新建项目、不出提示条、
  无项目改成收件箱、右键菜单少了从项目中移除、新建项目拆成两个撤销步骤；
  核心的新命令由契约样例和核心测试覆盖。其中「不折叠长领域」第一次让测试卡死（循环找不到那一行），已经改成有上限的循环，现在会直接失败。

## 验证

- `cd core && cargo test --no-fail-fast`：372 个通过，0 个失败。`cargo clippy --all-targets -- -D warnings` 没有警告，`cargo fmt --all --check` 通过。
- `scripts/build-xcframework.sh && cd apps/macos && swift test`：跑了两次，8 个测试包两次都全部通过。
  跳过了 11 个截图探针（要设置环境变量才跑）：AnchoredPopover、CardTagsInline、CardTags、Checklist、Group、JumpStart、ListIcons、
  MoveMenu、Sidebar、TagBar、ThingsRow。
- `scripts/csharp-binding-smoke.sh`：33 个通过。
- `scripts/app-smoke.sh`：ok。
- 没有动 `~/Applications/Daybook.app` 和用户数据。

## 遗留

- 快速添加的菜单里没有「无项目」：核心 QuickEntry 新建时，没有日期、没有列表的任务就进收件箱，没有办法表示「不在收件箱但也不属于任何列表」。
  Things 的快速添加菜单里有这一行。
- 项目 ··· 菜单里没有 Things 的「复制项目」和「共享…」（没有这两样功能）。
- 右键菜单的「完成 ›」只有完成、取消（或标为未完成）。
