# L2：领域和项目（领域改名、删除，完成项目，复制项目与模板）

工作区分支 `w-l2`，从 main `57cde53` 开出；写 Mac 端前合进了 main `78b891f`（L1，没有冲突）。没有推送，也没有合进 main。

## 先查 Things 怎么做

我用 curl 取了支持文章。本机没装 Things，所以下面没有一条是在 Things 里亲手试过的。

- **领域**：article 6037627「Split Up Areas」：「Unlike projects, areas are ongoing and can't be completed」。领域只能新建、改名、删除。
  支持站点上找不到「删除领域」那个对话框的原文，所以 Daybook 的确认框是自己写的：
  「删除领域“X”？里面的 N 项会移到垃圾箱，可以撤销。」行为和 Things 一样：领域连同它的项目和任务一起进垃圾箱。
- **项目**：任务给的 2803580 不是项目的文章，是「Using Multiple Things Windows」。支持站点上也没有单独讲项目的文章。
  完成项目的规则取自 URL scheme 文档 2803573（`update-project` 的 `completed`）：项目里还有未完成的任务时不能直接完成。
  界面上的样子取自参考图 `project-completed-mac-dark.png`：标题前是蓝色实心勾，任务都打了勾，侧边栏那一行是灰色的勾。
  Things 询问框的原文也查不到，沿用 Daybook 已有的那个询问框：「完成全部 / 全部标为取消 / 取消」。
- **模板**：article 2693493「How to Work With Templates」：
  - Things **没有模板功能**。做法是建一个普通项目，放好分组和任务，**不要设日期**，打上 `Template` 标签，再丢进**某天**。
    这样它就不出现在侧边栏和主列表里。
  - 需要时，进项目，点标题后面的 More → **Duplicate Project**。然后在 Mac 上悬停日期点 ×，把副本移出某天，它就回到侧边栏。
  - 日期不会自动调整，要在复制后自己设。
  - 单个任务（带清单、备注）也可以当模板：选中它按 **⌘D**。
  - 模板和重复项目的区别：模板是你需要时自己复制一份；重复项目会按日程一直生成新的副本。
  - URL scheme 文档：「Repeating projects cannot be duplicated」「Repeating to-dos cannot be duplicated」。

## Daybook 里模板怎么用（可以直接转告用户）

和 Things 完全一样，没有单独的「模板」功能：

1. 建一个项目，比如「新同事入职」，放进要用的分组、任务、清单和备注。不要设日期。
2. 给它打 `Template` 标签（项目 ··· → 标签…），再把它放进某天（项目 ··· → 计划… → 某天）。
3. 需要时，在「某天」或「所有项目」里找到它（也可以用快速查找搜标签）。进去点 ··· → **复制项目**，Daybook 会直接打开副本。
4. 副本也在某天：点 ··· → 计划…，选「随时」或某个日期，它就出现在侧边栏里，可以按这一次的情况去改。
5. 单个任务当模板：选中它按 ⌘D。副本放在原任务正下方，清单（勾选清空）、备注、标签、日期都带上。

副本是全新的：分组、任务、清单项都是新 ID，改副本不影响模板。不复制的内容：已完成的任务、已归档的分组（它们是上一次用过的痕迹），
以及清单的勾选状态。日期照旧复制，和 Things 一样。重复模板不能复制，会报 `invalid_argument`。

## 做了什么

| 提交 | 内容 |
|---|---|
| `59bfd2c` | 核心：`area.rename`、`area.delete`、`project.duplicate`，完整的 `todo.duplicate`；FFI、CLI、C# 和 Swift 的契约重放、契约样例 |
| `4a25d8e` | 合并 main（L1） |
| `75418a7` | Mac：领域改名、删除，点圆环完成项目，复制项目，⌘D |
| 本报告所在提交 | 截图探针、截图、参考图、报告 |

### 核心（新模块 `containers.rs`，在 ops / views 里只挂了几行）

- `RenameArea { id, title }`，命令 ID `area.rename`：去掉首尾空白，空名返回 `invalid_argument`；名字没变不进撤销栈。
  领域里的行会显示领域名，所以它们所在的视图也一起通知。
- `DeleteArea { id }`，命令 ID `area.delete`：领域里直接的项目（项目的子项随项目）和任务进垃圾箱，领域本身标记删除。
  一个撤销组，撤销后全部回来。`delete_preview(&[领域 ID])` 返回会进垃圾箱的数量。
  从垃圾箱恢复时原归属不在了，返回 `restore_target_missing`，由界面让用户另选（UX08 原有的流程）。
- `DuplicateProject { id }`，命令 ID `project.duplicate`：复制项目，返回副本 ID。对重复项目、回收的项目、不是项目的 ID 报 `invalid_argument`。
- `Duplicate { ids }`，命令 ID `todo.duplicate`（批量）：每项复制一份，放在原项下面（所在项目、分组、领域、随时、某天的组里，今天里另按今天的顺序）。
  对项目行等于复制项目，对重复模板报错；复制已完成的任务或重复副本，得到的是打开的普通任务。
  原来的 ⌘D 是界面拼的「新建同名任务」，只带标题和备注，这次删掉了那段代码。
- 侧边栏 `ProjectRow.closed`：已完成、还没入日志的项目留在侧边栏（原来一关闭就消失）。入日志（立即模式马上，次日模式第二天）后才不显示。
- 已关闭项目的页面仍然列出它入了日志的任务（打勾显示）。协调者确认过：只在核心做，「显示 / 隐藏已记录的项」的开关归 L3。
  打开的项目不列这些任务。
- 目录多了 `area.rename`、`area.delete`、`project.duplicate`，`catalog.json` 已重新导出。
- CLI / URL：`daybook area rename <名称或 ID> <新名字>`、`daybook area delete <名称或 ID>`，
  对应 `daybook://rename-area?area=…&title=…`、`daybook://delete-area?area=…`。和 `add` 一样要先打开「允许外部添加」。
  结果类型是新的 `changed`，带领域 ID。
- 契约样例 `core/fixtures/contract/areas_projects.json`：Rust、Swift、C# 三个重放器都认新命令。

### Mac

- 领域、项目的标题都能原地改名：点标题直接改，回车或点开别处提交，Esc 放弃；清空了就恢复原名。
- 领域标题的 ··· 和侧边栏领域的右键菜单都是：「标签…」「重命名」「删除领域…」。
  「重命名」会打开这个领域，并把光标放进标题。删除前先确认；删除后回到「随时」。
- 完成项目：点项目标题前的圆环，或者列表里项目行的圆环（所有项目、某天等处），就会完成项目。
  还有未完成的任务时先问；选「取消」什么都不写。完成以后标题前是蓝色实心勾，任务显示打勾，侧边栏那一行是灰色的勾，直到入日志。
  再点一次圆环就重开。⌘K、项目 ··· 里的「完成项目」走的还是原来那条路（这个菜单项原来就有）。
  列表行的做法：复选框留在饼下面接点击，只是不画；饼本身不接点击。
- 项目 ··· 菜单多了「复制项目」，放在「删除项目」前面、同一组里。复制后直接打开副本。
- ⌘D 改用核心的 `todo.duplicate`：清单、备注、标签、日期都带上，一次撤销；只复制一项时选中副本。
- 新增的中英文字符串：重命名、删除领域…、复制项目、删除领域的确认、圆环的读屏标签。

## 截图（`docs/things-reference/`，浅色 / 深色）

| Things | Daybook |
|---|---|
| `project-completed-mac-dark.png`（参考图，只供个人对照，不随应用发布） | `daybook-l2-1-project-completed-light.png` / `-dark.png`：蓝色实心勾、任务全打勾、侧边栏灰勾 |
| — | `daybook-l2-2-area-light.png` / `-dark.png`：领域页 |
| — | `daybook-l2-3-duplicated-template-light.png` / `-dark.png`：复制出来的模板项目，带 Template 标签和分组 |

截图由 `Tests/DaybookAppTests/AreasProjectsShotProbe.swift` 生成，只有设置了 `DAYBOOK_L2_SHOTS=<目录>` 才跑。
和参考图比，还有两点不同：Daybook 的已完成任务有删除线（原有样式），Things 没有；Things 行上的「today」日期块是 L3 的范围，这次没动。

## 测试

先写测试、确认失败，再实现。

- 核心：新增 `tests/areas_projects.rs`（19 个），`quick_entry.rs`、`ffi_organize.rs`、`cli.rs` 各加一个，再加契约样例。
- Swift：新增 `AreasProjectsThingsTests`（10 个）、`AreasProjectsStoreTests`（3 个）。改了 4 个旧测试的期望：
  菜单项多了；项目行的复选框原来是隐藏的，现在不隐藏、只是不画。

回退检查（临时改坏实现，确认测试会失败，再改回来）：

- 去掉已关闭项目页面里的已记录任务：失败 1 个，契约重放也失败。
- 复制时不带清单和标签：失败 2 个。
- 侧边栏改回「一关闭就不显示」：失败 1 个。
- Mac 端：去掉标题的实心勾、把项目行的复选框改回隐藏、⌘D 改回原来的做法：失败 5 个测试，8 处断言。

最后一次运行的结果：

- `cd core && cargo test --workspace --no-fail-fast`：447 个通过，0 个失败。
- `cargo clippy --workspace --all-targets -- -D warnings`：通过。
- `cargo fmt --all --check`：通过。
- `scripts/swift-test.sh`：连跑两次都全部通过。每次跳过 21 个，都是截图探针（20 个原有的，加上这次的 AreasProjectsShotProbe），没设环境变量就跳过，不是测试；没有被跳过的显示测试。
- `scripts/csharp-binding-smoke.sh`：39 个通过。
- `scripts/app-smoke.sh`：通过。

## 没做的 / 需要确认的

- Things 删除领域、完成项目时询问框的原文查不到（支持文章里没有，本机也没装 Things）。如果用户手边有 Things，可以截个图，再对一下措辞。
- 「显示 / 隐藏已记录的项」的开关和它在项目里的位置归 L3。这里只保证核心在已关闭的项目里列出已记录的任务。
- 项目改名用的是原有的 `todo.save_close`（改标题），没有新加命令。

## 第二轮：合进 L4（`w-l4` 的 `cd32dec`）

协调者要求在 L4 合入前把 `w-l4` 合进来。三个文件有冲突，两边的行为都保留了：

- `MainWindowController.swift`：标题同时收到 L2 的 `closed` 和 L4 的 `repeating`。
- `OrganizeWindows.swift`（`ListTitleView.update`）：既能原地改名（L2），也显示重复项目的循环箭头（L4）。
  重复项目的模板不显示可点的圆环：模板本身不会关闭，提前完成仍然用 ⌘K 或菜单。
- `TaskRowView.swift`：普通项目行仍然由饼下面不画出来的复选框接点击，完成后显示实心勾（L2）。
  重复项目的行显示 L4 的循环箭头，没有圆环可点。

弹窗：项目和领域的 ··· 本身仍是原生菜单，L4 也是这样。从菜单打开的移动、标签、计划、重复，在合并后都经过 `present()`，
用的是 L4 的 AnchoredPanel，代码里已经没有 NSPopover。删除领域的确认是 NSAlert，和 L4 的约定一致（确认框用 NSAlert）。
新加两个测试：`testARepeatingProjectShowsTheArrowAndNoClickableRing`、`testTheProjectAndAreaMenusOpenTheirPopoversInTheAnchoredPanel`。

L4 的 `testProjectAndHeadingMovesHangLeftAlignedUnderTheirButton` 查出了 L2 自己的一个排版问题：标题改成可编辑以后，
NSTextField 没有固有宽度，标题框撑满整行，··· 被挤到了最右边（第一轮的截图里也是这样）。
现在用 `TitleField` 按文字计算宽度，输入时跟着变，··· 一直紧跟在标题后面。截图已经重新生成。

合并后重新跑了全部检查：cargo test 449 个通过、0 个失败；clippy `-D warnings` 和 `fmt --check` 都通过；
`swift-test.sh` 连跑两次全部通过，跳过的 22 个都是截图探针（L4 也加了一个）；C# 冒烟 39 个通过；app-smoke 通过。
