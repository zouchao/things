# G2：在卡片里新建标签、在分组标题下新建任务、计划视图不显示空的日子

分支 `w-g2-tags`，从 main `121c3e3` 开出，中途合并了 main 的 G1（`4923e6e`）。没有推送，也没有合进 main。

## 1. 标签（用户：「标签有什么用？点标签永远是空的」）

原因：库里一个标签都没有，卡片的 🏷 打开的编辑器只列已有标签，没有新建入口（只能在 ⌃⌘T 的标签窗口里建）。

- **编辑器顶部加了搜索 / 新建框**（`OrganizeWindows.swift` 的 `TagEditorModel`、`TagEditorController`），打开时焦点就在框里：
  - 输入即筛选（不分大小写，包含即可）；
  - 回车：框是空的就「应用」勾选；名字和已有标签相同（或筛选后只剩一个）就勾上 / 去掉它并清空框；名字不存在就**新建这个标签并加到选中项上**，然后关闭编辑器；
  - 没有标签（或筛选后一个不剩）时显示「输入名字回车即可新建标签」，框里的提示是「搜索或新建标签」。英文同样有。
- **一次撤销**：核心新增命令 `CreateTagOn { title, ids }`（命令 ID 仍是 `tag.create`，只追加，FFI 追加 `FfiCommand::CreateTagOn`）：建标签和打标签在同一个撤销组；任一 ID 不存在整组不写。
  - 如果用户先勾了几个已有标签、再输入新名字回车，已勾的改动先交（一个撤销组），新建是第二个撤销组。
- **默认标签**：核心 `Core::seed_default_tags(titles)`（FFI `seed_default_tags`）。名字由平台层按界面语言给：家、办公室、跑腿、重要、待定 / Home、Office、Errand、Important、Pending（本地化键 `tags.default_names`）。应用启动打开库后调用一次。
  - 用设置 `default_tags_seeded` 记住「已经给过」：每个库只有一次机会，用户删掉的默认标签**不会再出现**（重开库也不会）；
  - 库里已经有标签（包括已删除的）时不建，只记下；
  - 没有用迁移：迁移不知道界面语言，而且现有用户的库也是零标签，同样应该拿到默认标签。不进撤销栈、不发通知。

## 2. 分组标题（用户：「怎么拖进项目里的分组、怎么在分组下新建任务」）

- **拖进分组原来其实不行**：协调者以为 `(.project, .heading)` 已经可用，实测核心对「项目里不带分组的任务」重排到 `heading:<id>` 返回 `invalid_argument: … is not in this list`。修了：`todo.reorder` 到 `heading:<id>` 时，同一项目里的任务先移进这个分组再排序；到 `project:<id>` 时离开分组。一个命令、一个撤销组；别的项目的任务仍然拒绝（走移动）。拖到还没有任务的分组标题上也可以。
- **在分组下新建**（Things：选中分组标题按 ⌘N）：
  - 项目里的分组标题行可以选中了；选中时 ⌘N / 工具栏 + 把新任务放在这个分组的第一行，第一次保存时就建在这个分组里；
  - 分组标题的 ··· 菜单第一项是「新建任务」；
  - 原来项目视图里显示的一直是通用标题（F1 报告第 3 条提过：`HeadingHeaderView` 的判断排在后面，走不到），现在先判断分组标题，··· 菜单和归档按钮才真正出现。
- 核心：`todo.create` 的 `target` 是 `heading:<id>`、`after` 是分组 ID → 放在分组最前面；项目视图传 `target: project:<p>`、`after: <p 的分组 ID>` 效果相同（Mac 用这个，所以不用改 G1 负责的新建 / 自动保存路径）。没有新的 `CreateTarget`：`CreateTarget::Heading` 原来就有，FFI 也认 `heading:<id>`。
- 新契约样例 `core/fixtures/contract/headings.json`；三个回放器（Rust、Swift、C#）学会了 `heading.create`，Rust 回放器的 `todo.reorder` 认 `area:` / `project:` / `heading:`。

## 3. 计划视图不显示空的日子（用户决定）

- 核心 `views.rs::upcoming()` 不再预先放 7 个空的日子和 2 个空的月份，只有有任务的日子和月份才有分组（7 天内逐日，之后按月，和以前一样）。重复的预测期次窗口不变（常量改名为 `FORECAST_MONTHS_AHEAD`）。
- 新契约样例 `upcoming_days.json`（一项都没有时没有分组；日子、月份只在有任务时出现）。
- 改了依赖空分组的测试：FFI `ffi_domain.rs`、C# `DomainTests.cs`、Mac `CoreTaskStoreAcceptanceTests`、`GroupedListTests`（「拖到空的日子」改成「拖到另一个已有的日子」）、`StoreListControllerTests`。
- `docs/ui-design.md` §5.14 改成「只显示有任务的日子和月份…要排到没有任务的日子，用 Jump Start / When 选日期」，删掉了「2 个空的月份分组作为拖放目标」那条。

## 测试

先写测试再实现，每一处都做了反向验证（故意改坏、确认测试失败、再还原）：
- 计划视图：还原「预建空分组」→ 核心 2 个、契约、FFI 各失败。
- 拖进分组：去掉 `place()` 里的移入 → 核心测试和契约失败；去掉「分组最前面」→ 同样失败；去掉 `project + 分组 ID` 的换算 → 契约失败。
- 默认标签：去掉 `default_tags_seeded` 检查 → `…offered_once…` 失败；去掉「已有标签不建」→ `…already_has_tags` 失败。
- `CreateTagOn` 不打标签 → 核心测试和契约失败。
- Mac：模型不把新行放进分组 / 分组标题不可选 → `OrganizeListTests` 的两条新测试失败；编辑器回车不新建 / 不筛选 → `TagEditorTests` 对应的失败。

全量结果：
- `cd core && cargo test --workspace --no-fail-fast`：全绿；`cargo clippy --workspace --all-targets -- -D warnings`、`cargo fmt --check` 通过。
- `scripts/build-xcframework.sh && cd apps/macos && swift test` 连跑两次，8 个测试包都通过（139 个测试）。**跳过 11 个**：6 个截图探针（要设环境变量才跑）、5 个要亮着且解锁的屏幕（`CardLayoutTests` 3 个、`NewTaskUserPathTests` 1 个、`PopoverAnchorTests` 1 个）。
- `scripts/csharp-binding-smoke.sh`：32 个全过。
- `scripts/app-smoke.sh`：`app smoke: ok`（临时副本、临时数据目录，没碰 `~/Applications/Daybook.app` 和用户数据）。

## 没做 / 要人工看的
- 编辑器里输入框的焦点、回车、真实键盘下的 ↑↓ 需要人工点一下看看；测试直接调 `commitField()` 和 `controlTextDidChange`。
- 选中的分组标题行用的是表格默认的选中底色，没有专门设计样式。
- 分组标题选中后只有 ⌘N 生效；⌘K、⌫ 等批量命令对分组标题不做事（和以前一样只作用于任务）。
- 截图（`GroupShotProbe`）没有重新生成；计划视图的样子变了（没有空的日子），需要时设 `DAYBOOK_GROUP_SHOTS` 重拍。
