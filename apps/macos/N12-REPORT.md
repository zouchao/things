# N12 报告：任务转换为项目，清单变成项目里的任务，照 Things

分支 `w-n12`，从 main `84108b2` 开出。提交范围 `84108b2..` 最后一个提交（本报告的更正），没有推送，也没有合进 main。

| 提交 | 内容 |
|---|---|
| `9b326a8` | 核心命令 `todo.convert`（一个撤销组）、搜索投影跟着换种类、`errand://convert-todo`、CLI `errand todo convert <id>`、FFI、契约样例 `convert_todo.json`、Things 参照图 |
| `0db1215` | Mac：行右键菜单和「项目」菜单里的「转换为项目…」，可用条件，转换后打开项目，VoiceOver 播报；Swift、C# 的契约重放认识新命令；截图探针和截图 |
| `fa636f0` | `docs/things-reference/README.md` 的 Things 对照 |
| `f560337` | 撤销以后离开已经不存在的项目页（见「找到的问题」），`apps/macos/N12-REPORT.md` |

## Things 怎么做（2026-12-23 用 curl 取）

查到的：

- **文章 8491676**「Why Some To-Dos Get Stuck and How to Get Them Moving Again」：「Convert to-dos to projects. If a to-do with a checklist becomes unwieldy, just convert it to a project, instantly turning each checklist item into its own to-do.」Mac：「Control-click on the to-do → Convert to Project…」；手机：「Tap the to-do → ··· → Convert to Project.」配图（拷进了 `docs/things-reference/converttoproject-mac-*.jpg`，只自用）：领域 Family 里打开的任务「Renew passport」，五项清单，前两项勾过；还有一张项目页。
- **文章 2803577**（分组标题）：「In the menu bar at the top of your screen click **Items → Convert to Project**」「Control-click on a heading and select Convert to Project」。所以命令在 Items 菜单和右键菜单里。
- **右键菜单的顺序**（文章 9651894，README 早就记着）：…, Duplicate To-Do, **Convert to Project…**, Convert to Note, Delete To-Do, …
- **发布说明**：3.17「Disabled the “Convert to Project” command in a repeating to-do’s ••• menu」（重复任务不能转）；3.15.8「context menu overlays weren’t removed when converting to-dos into projects」；3.15.9「Removed superfluous animations when converting a to-do or heading into a project」。
- **快捷键**：快捷键文章 2785159 里没有这一项。
- 我在支持页上没找到搜索功能（`/support/search/?q=` 返回 404），就把支持首页列出的 34 篇文章全部下下来，搜 convert，只有上面这几处。

没查到的，Things 都没说（本机也没装 Things，试不了）：勾过的清单项变成什么、任务的日期、标签、领域留不留、项目或分组里的任务、收件箱里的任务、已完成的任务、提醒、多选、转换以后显示什么。下面是我的选择和理由。

## Errand 怎么做

### 核心 `todo.convert`

- **同一个 ID 原地变成项目**。理由：Things 叫「转换」，不是「新建项目再删掉任务」。这样标题、备注、标签、When（今天、今晚、某天、日期）、提醒、截止日都在同一行上，原样留着，不用一项一项搬；外面引用这个任务的链接（`errand://show?id=`、备注里的链接）也还能用，现在指向这个项目。
- **所属**：
  - 领域里的任务 → 这个领域里的项目。
  - 项目（含分组标题）里的任务 → 那个项目所在领域里的项目；项目不属于领域，新项目也不属于。理由：项目不能放在项目里，最近的上级就是领域。这和分组标题转项目（`heading.convert`）一致。
  - 收件箱里的任务 → 随时的项目。理由：项目不能在收件箱里（schema 本来就有这条约束），随时是最接近「还没安排」的地方。
  - 新项目排在侧边栏这个领域的最后。
- **清单项**：按清单的顺序（拖动以后的顺序）变成项目里的任务，任务都是「随时」，标题就是清单项的文字。**勾过的变成已完成的任务**：Things 的配图里前两项是勾过的，转换就是「每项变成一个任务」，勾过的那一步已经做完了，变成未完成的任务等于把完成的事又算一遍。已完成的任务照平常的入日志模式处理（「立即」就直接进日志）。清单行软删除。
- **一个撤销组**。撤销以后：任务回到原来的项目和分组、原来的位置，清单项的 ID、顺序、勾选和以前一模一样（行是从前镜像还原的），子任务消失。重做一次再转回来，子任务的 ID 也和第一次相同。
- **拒绝**（`invalid_argument`，不写入，不进撤销栈）：
  - 本来就是项目；
  - 重复模板、重复副本（Things 3.17）；
  - 重复项目里的任务：转出去的项目会脱离模板，和「重复项目里的任务不能单独重复」同一个道理；
  - 已完成、已取消的任务：Things 没说，我选拒绝，因为一个做完了的项目没有意义，用户要的话先重开；
  - 垃圾箱里的任务；
  - 找不到 ID 是 `not_found`。
- **一次一个**：命令只收一个 ID，Mac 端多选时置灰。Things 没说多选会怎样；多个任务各自变成项目，撤销、显示都不好说清楚，所以不做。
- **搜索投影**：`search_docs` 按 (kind, entity_id) 唯一，任务变成项目以后原来那行 `todo` 还会留着，快速查找会把同一个东西找到两次。`index_item` 现在先删掉另一种的那一行，转换、撤销、重做都对。清单项的文字原来在任务的 body 里（继续搜索能搜到），转换以后它们是独立的任务，按标题就能找到；撤销以后又回到 body 里。
- **通知**：离开的列表（原来的项目、分组标题、收件箱）和进入的（领域、新项目、随时）都在 ChangeSet 里。

### 外部入口

- `errand://convert-todo?id=…`，和别的写入口一样要先打开「允许外部添加」。只认 ID：任务的名字不唯一。
- CLI：`errand todo convert <id>`，打印这个 ID。

### Mac

- **右键菜单**：「复制任务」和「删除任务」之间，Things 的位置（中间 Things 还有 Convert to Note，Errand 没有这个命令）。中文「转换为项目…」，英文「Convert to Project…」。
- **菜单栏**：「项目」菜单（Things 的 Items）。命令在目录里属于编辑组，所以用 `extra` 放进「项目」菜单，不会在「编辑」菜单里重复出现。
- **没有快捷键**（Things 没有）；`MacKeymap.unboundByDesign` 写了理由。
- **可用条件**：只选中一个、未完成、不重复、不在重复项目里的任务，而且不在垃圾箱里；否则菜单项置灰，原因「只能把一个未完成、不重复的任务转换为项目」（多选、没选中用原来的 `not_batch` / `no_selection`）。右键菜单和菜单栏用同一套条件。
- **转换以后**：打开这个项目，侧边栏选中它。Things 没说转换以后显示什么，3.15.9 只提到动画。我选打开项目，因为用户转换就是要在项目里继续拆任务，留在原地的话这一行就从列表里消失了，很难找。
- **VoiceOver**：菜单项本身有文字；转换以后播报「已转换为项目「换护照」」/「Converted “换护照” to a project」。
- **撤销**：⌘Z 一步回到任务，窗口回到任务所在的列表（领域、项目或收件箱等），选中这个任务。⇧⌘Z 再转回项目，窗口留在那个列表，项目行出现在里面。

### Windows（C#）

UniFFI 生成的绑定里自动有 `FfiCommand.ConvertTodo`。C# 的契约重放认识 `todo.convert`，`convert_todo.json` 在 C# 上也通过了。没有做界面。

## 找到的问题

### 撤销以后弹出「找不到」，项目页还留着已经删掉的任务

- 第一版写报告时我想写清楚「撤销以后显示什么」，就在测试里打印了一下，发现：⌘Z 以后窗口还停在项目页，列表里还是三个子任务，核心里那个项目已经没了（重查项目页返回 `not_found`），用户会看到一个错误提示框。
- **原因**：撤销的变更通知是在 `store.undo()` 里同步发出的，列表收到通知就重查当前页；这一页是项目「换护照」，而它已经变回任务了，重查失败，`onError` 弹错误，旧的行留着。
- **修复**：`TaskListController.onProjectGone`：项目页重查之前问一下窗口；窗口看到这个 ID 已经不是项目，就回到它所在的列表并选中它（这个 ID 已经不存在时去随时），列表不再重查那一页。
- **测试**：`testConvertingOpensTheNewProjectWithTheChecklistAsToDosAndUndoGoesBack` 断言撤销后回到领域、选中这个任务、没有报错，重做后留在领域、项目行在里面。拿掉这个钩子，这个测试有 4 处失败；放回来通过。
- 为了能测「有没有弹错误」，`MainWindowController.report` 记下最近一次的错误码（`lastReportedErrorForTesting`，只给测试读）。

## 测试

先写测试、看着它失败，再实现。

- **核心** `core/errand-core/tests/convert_todo.rs`（10 个）：保留的字段（同一 ID、标题、备注、标签、领域、日期、提醒、截止日、清单清空、侧边栏在领域下）；清单顺序（拖动后的顺序）和勾选（勾过的是已完成，进度 3/2）；项目和分组里的任务的领域规则、不在领域里的项目；收件箱 → 随时，今晚、某天留着；没有清单的任务；拒绝的情况（项目、模板、副本、重复项目里的、已完成、已取消、垃圾箱、找不到），都不写入、不发通知、不进撤销栈；撤销还原清单的 ID、顺序、勾选和原来的位置，重做是同样的子任务；入日志模式；搜索投影；通知。
- 外部入口：`quick_entry.rs` 一个测试；CLI：`cli.rs` 一个测试（参数 → URL，真的经 socket 转换）。FFI：`ffi_organize.rs` 加了一段。
- **契约样例** `core/fixtures/contract/convert_todo.json`：Rust、Swift、C# 三边都重放通过。
- **Mac** `ConvertToProjectTests`（5 个）：右键菜单的顺序和中英文文案；「项目」菜单里有、没有快捷键；可用条件（一个任务、多选、没选中、项目行、模板、副本、重复项目里的、已完成，右键菜单也置灰）；从右键菜单转换：打开项目、侧边栏选中、子任务和状态、VoiceOver、⌘Z / ⇧⌘Z；从菜单栏转换：收件箱任务变成随时的项目。`MoveMenuTests` 里右键菜单的期望加上了新的一项。
- **撤回检查**：
  - 核心：去掉搜索投影的修复、去掉「勾过的变已完成」、去掉领域规则，`convert_todo.rs` 有 5 个失败；放回来全部通过。
  - Mac：可用条件改成只看选中数量、去掉「打开项目」，`ConvertToProjectTests` 有 3 个失败；放回来全部通过。
  - Mac：去掉撤销后离开项目页的钩子，见上面「找到的问题」。

## 跑过的检查

- `cd core && cargo test --no-fail-fast`：全部通过（529 个）。`cargo clippy --all-targets -- -D warnings`、`cargo fmt --check`：干净。
- `scripts/swift-test.sh` 在最后的代码上跑了两遍：两遍都是 362 个测试、0 失败。跳过 34 个，全部是截图探针（`*ShotProbe`、`JumpStartScreenshot`，含这次新加的 `ConvertToProjectShotProbe`，没设对应的环境变量就跳过），没有跳过别的需要屏幕的测试。
- `scripts/csharp-binding-smoke.sh`：45 个通过，含 `convert_todo.json`。
- `scripts/app-smoke.sh`：通过（临时数据目录，`open -g -n`）。
- `scripts/unused-l10n-keys.py`：没有多余的键。

## 截图

`docs/things-reference/`：

- `errand-converttoproject-1-menu-{light,dark}.png`：领域「家」里打开的「换护照」，五项清单，前两项勾过（照 Things 的配图），旁边是这一行的右键菜单，「转换为项目…」高亮。菜单是探针画上去的：NSMenu 弹出时不进窗口截图。
- `errand-converttoproject-2-project-{light,dark}.png`：转换以后，项目「换护照」打开，侧边栏「家」下面选中它（进度饼 2/5），五个任务，前两个已完成。
- 重新生成：`ERRAND_CONVERTTOPROJECT_SHOTS=<目录> swift test --filter ConvertToProjectShotProbe`。

## 没做的、留下的

- Things 的「Convert to Note」：Errand 没有这个功能，不在这次范围里。
- 多选一次转换多个：没做（见上面的理由）。
- 转换时的动画：没做（Things 3.15.9 还去掉了多余的动画）。
- 撤销后离开项目页的钩子只管「项目页上的那个 ID 已经不是项目了」这一种情况；别的列表没了的情况（比如撤销新建领域时正开着这个领域）没有改，不在这次范围里。
