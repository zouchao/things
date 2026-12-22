# K4：领域照 Things 3（长期、标签继承、今天分组、新建领域、移动项目）

分支 `k4-areas`，从 main `95955b1` 开出，写 Mac 端之前变基到 main `cb4d6ef`（K1 已合并，没有冲突）。
没有推送，也没有合进 main。第一轮：main `cb4d6ef` 之后的 5 个提交（`cb4d6ef..22c5501`）。
第二轮（协调者：K3 合进 main `9c6f4d8` 后合并冲突）：把 main 合进来，再加 ⌘ / ⌥⌘ + 点击折叠领域，见末尾「第二轮」。

## 对照

参考：article 6037627「Split Up Areas to Sharpen Your Focus」、2803581「Using Tags」（任务给的 2803578 是 404，
从 6037627 的「Related Articles」找到 2803581）、2785159「Keyboard Shortcuts」（都用 curl 取）；
`docs/things-reference/README.md`「Areas」、`today-grouped-ios.jpg`、`areas-sidebar-ios.jpg`、`list-anytime.jpg`。

| Things | Daybook（浅色 / 深色） |
|---|---|
| 设置 → 常规「Group to-dos in the Today list」：今天按领域、项目分组，立方体 / 饼 + 粗体名字 + ›、下面一条线，行下的灰字没了 | `daybook-areas-1-today-grouped-light.png` / `-dark.png` |
| 领域标题旁 More → Add Tags；标签跟在标题后面 | `daybook-areas-2-area-tags-light.png` / `-dark.png` |
| 领域打了标签，今天按这个标签筛选只剩这个领域（含它的项目）的任务；继承的标签不画在行上 | `daybook-areas-3-today-filtered-light.png` / `-dark.png` |

截图由 `Tests/DaybookAppTests/AreasShotProbe.swift` 生成（只有设置了 `DAYBOOK_AREAS_SHOTS=<目录>` 才跑）。
第二轮合进 K3 以后重新截了图：分组的今天里领域是绿色立方体、项目是蓝色的真实进度饼（今晚的组也一样），领域标题也是绿色立方体。

## 查证的结论

1. **领域不能完成**（Things：「areas are ongoing and can't be completed」）。原来的界面里本来就没有领域的完成入口
   （菜单、行菜单都只对任务和项目）；但核心的 `Complete` / `Cancel` / `Close` 收到领域 ID 时会报 `not_found`，
   没有说清楚原因。现在核心明确拒绝：`invalid_argument`「… is an area; areas are ongoing and cannot be completed or canceled」，
   和任务一起选中时整组不写（测试 `areas_cannot_be_completed_or_canceled`，契约样例 `areas.json`）。
   领域的 ··· 菜单里只有「标签…」，没有完成 / 取消（`testTheAreaTitleHasAMoreMenuWithTagsButNoComplete`）。
2. **新建领域的快捷键**：Things 的快捷键表里「New project ⌥⌘N」，**没有** New Area 的快捷键；文章说的是菜单 File → New Area。
   Daybook 已经是这样：`area.create` 在「文件」菜单（create 组）和侧边栏底部「+ 新建列表」里，没有默认键（`MacKeymap` 里写着
   「no key in §7」）。补了测试 `testNewAreaIsInTheFileMenuWithoutAShortcut`。⌥⌘N 仍是新建项目，没改。
3. **Mac 上的领域能不能折叠**：能。快捷键表「Other」一节有「Expand/Collapse all areas：⌘ + click」「Expand single area and collapse
   all others：⌥⌘ + click」。Daybook 早就有领域折叠（悬停出现 ⌄ / ›，← / → 折叠展开，状态存在本机偏好），这次没改；
   第二轮补上了 ⌘ + 点击、⌥⌘ + 点击。
4. **项目的标签也继承**：2803581：「When you tag a list, all of the items inside the list inherit that tag」，「list」指项目或领域；
   「when a to-do inherits a tag from the list it's in, the tag won't be visible on the to-do itself (only directly-applied tags are shown).
   However, when you filter a list by that tag or search for it, those items will be included.」所以继承的标签不画胶囊，但筛选、搜索都算。

## 做了什么

### 1. 核心：领域标签（`migrations.rs` 第 6 版 `area_tags`、`organize.rs`）
- `item_tags.item_id` 外键指向 items，放不下领域 ID，所以新建 `area_tags`（结构同 item_tags：`id` 给撤销栈记行镜像，去掉的关系软删除，
  再加回复用同一行）。迁移只建表，不需要回填。**迁移编号 6**：如果别的分支也加了迁移，合并时请协调者排序。
- `SetTags` / `ToggleTag` / `CreateTagOn`（命令 ID 不变：`tags.edit`、`tags.toggle`、`tag.create`）的 `ids` 里可以放领域 ID；
  `tag_states` 也认领域。`DeleteTag` 一并去掉领域上的这个标签。全部在同一个撤销组里，撤销 / 重做都能还原（测试里逐步核对）。
- 侧边栏的 `AreaRow` 带 `tag_ids`（FFI `FfiArea.tag_ids`，只追加）。
- 改领域的标签时，通知里带上领域里所有项（直接的、领域的项目和项目里的）所在的视图和列表：它们的筛选结果变了，自己的成员没变。
  撤销时同样（`store.rs` 的 `undo_step`，在还原之前取 `area_tags` 行所属的领域，撤销「新加」会把这一行删掉）。

### 2. 核心：继承的标签（`views.rs` 的 SELECT、`organize.rs` 的 `list_page` / `search_page`）
- 每行多一个 `inherited_tag_ids`：所在领域（任务直接所在的，或它的项目所在的）的标签 + 所在项目的标签，去掉自己已经有的，按标签窗口的顺序。
  分组标题下的任务也一样（它们的 `project_id` 就是那个项目）。FFI `FfiItemRow.inherited_tag_ids`，只追加。
- `tag_ids` 不变（只有自己的）：行上的胶囊、卡片里的标签都只看它，所以界面不用改就是「继承的不显示」。
- 列表页的筛选条、标签筛选（今天、计划、随时、某天、项目、领域……全部列表页）、全应用标签视图（快速查找的标签结果 `View::Tag`）
  都看「自己的 + 继承的」。按父标签筛选照旧包括子标签。
- 继续搜索：新接口 `Core::search_page(query, scope, tag)` → `SearchPage { tags, hits }`（FFI `search_page`）：结果里任务、项目的
  标签（含继承的）组成筛选条，带 `tag` 时只留有这个标签的任务和项目（Things 的流程：快速查找输入「work」→ 继续搜索 → 按 Work 筛选）。
- 原来的 `projects_take_tags_and_list_filter_by_tag_includes_child_tags` 断言「项目打了『工作』，筛『工作』只有 a、b」；按 Things 的规则，
  项目里的 c 继承「工作」，也应该在，改了这一条断言（注释写明原因）。

### 3. 核心：今天分组（`views.rs` 的 `today_grouped`）
- 偏好 `group_today`（settings 表，和 `hide_later` 一样：不进撤销栈、不发变更通知），`Core::set_group_today` / `group_today`，FFI 同名。
- 打开时今天的普通组用 `group_by_container`（和「重复」列表同一套：不属于领域、项目的在最前面，再按侧边栏顺序每个领域、紧跟它的项目），
  组内保持今天的顺序（`today_order`）；今晚照旧一组 `Evening`（标题行），后面跟着今晚的领域、项目组，
  `SectionKind::Container` 多一个字段 `evening: bool`（FFI `FfiSection.container_evening`，只追加）。
- 分组的今天里行的 `container_title` 为空：分组标题就是所属（Things 的灰字没了）。
- 标签筛选以后没有行的领域、项目组不出现。
- 组内拖动：组内的两个邻居在今天的整体顺序里不一定相邻，Mac 端只给一个邻居（放在它前面；在组末尾时放在上一行后面），
  核心照旧用 `today` / `evening` 列表排序。不分组时这样传结果也一样，所以没加新的排序列表（测试 `grouped_today_keeps_the_today_order_inside_each_group`、
  `testDraggingInsideATodayGroupReordersToday`）。拖到别的领域组只改今天的顺序，不改归属（Things 的今天里也不会这样改归属）。

### 4. Mac 端
- 设置 → 常规：「在今天列表中分组待办事项」/「Group to-dos in the Today list」开关（`SettingsWindow.groupToday`），存在核心里；
  改了马上通知列表重查今天。
- 分组的今天：领域、项目标题（`SectionHeaderView` 新样式 `.openable`：图标 + 粗体名字 + 灰色 ›、下面一条线），点标题打开那个列表
  （`TaskListController.onOpenList`）。今晚的组是新的分组类型 `TaskSection.Kind.eveningGroup`（ID `evening:area:<id>`），和白天的同名组分开，
  拖进来 = 设为今晚。随时、某天的分组标题照旧不能点、没有 ›（Things 的 list-anytime.jpg 也没有）。
- 领域标题后面的 ···（和项目一样的按钮）：「标签…」，打开同一个标签编辑器；侧边栏领域行的右键菜单也有「标签…」。
  领域和项目标题后面用灰色小字显示自己的标签（`ListTitleView.tagLabel`）。
- 侧边栏里的项目行可以拖；拖到领域上 = 移到那个领域（`store.move(_:to: .area)`，核心的 `Move`，一次撤销）。
  项目拖到项目、收件箱、今天这些上不接受。移动菜单里移动项目（I2）原来就有，没改。
- 继续搜索的结果页顶上有标签筛选条（和列表同一个 `TagFilterBar`），点标签按 `search_page` 重查。
- 文案：`settings.group_today`、`area.menu`，zh-Hans + en，只在两个 json 末尾追加。

### 5. 契约样例（C# 共用）
- `core/fixtures/contract/areas.json`：领域不能完成 / 取消；领域打标签、侧边栏带标签、行的 `tag_ids` / `inherited_tag_ids`、
  列表页筛选与筛选条、全应用标签视图、项目标签的继承、撤销；分组的今天（含今晚之后的组）和关掉以后。
- 三个重放器（Rust、Swift、C#）都加了新步骤：`set_group_today`、`sidebar_area`、`list_page`（`expect_titles` / `expect_tags`），
  分组的 `container_evening`、行的 `inherited_tag_ids`，以及 `when.today` / `when.evening`。

## 测试

先写测试、看它失败（核心测试先因为接口不存在编不过；Mac 测试同样），再实现。
回退检查：去掉筛选里的继承标签、去掉领域拒绝关闭、关掉今天分组，`tests/areas.rs` 13 个里 7 个失败；
去掉 Mac 端今天的单邻居排序、去掉今天标题的 ›，`AreasThingsTests` 对应的 2 个失败；恢复后全过。

- `cd core && cargo test --no-fail-fast`：全部通过（新增 `tests/areas.rs` 13 个，契约样例 `areas.json`）。
- `cargo clippy --all-targets -- -D warnings`、`cargo fmt --check`：干净。
- `scripts/build-xcframework.sh && cd apps/macos && swift test`：跑了两次，都是全部通过，0 失败；
  跳过 18 个截图探针（`*ShotProbe`、`JumpStartScreenshot`，只有设置对应的 `DAYBOOK_*_SHOTS` 环境变量才跑，含新加的 `AreasShotProbe`）。
  新增 `AreasThingsTests`（7 个）、`SidebarControllerTests` 两个（拖项目到领域、领域右键菜单）。
- `scripts/csharp-binding-smoke.sh`：36 个全部通过（含 `areas.json`）。
- `scripts/app-smoke.sh`：`app smoke: ok`（临时数据目录，后台启动，没碰 ~/Applications/Daybook.app 和用户数据）。

## 没做的 / 留给以后

- 领域的重命名、删除：核心还没有领域的 rename / delete 命令（原来也没有），领域 ··· 菜单里只有「标签…」。
- 侧边栏里拖动项目改变顺序、拖到「无领域」：没做，只做了拖到领域上（Things 里移出领域可以用移动菜单的「无领域」，Daybook 也有）。
- 今天分组后在某个领域组的末尾新建任务，仍然建在今天、不属于这个领域（和原来一样，界面在普通组末尾新建）。

## 第二轮：合并 main（K3）和领域折叠的修饰键

- `git merge main`（`9c6f4d8`，K3：所有项目、内容区彩色图标、真实进度饼）。冲突在 `views.rs`（K3 的 `all_projects` 和 K4 的 `sidebar_areas` 都留下，
  K3 新建的 `SectionKind::Container` 补上 `evening: false`）、`daybook-ffi/src/lib.rs`（K3 的 `later` / `logged` 分组和 K4 的 `container_evening` 都留下）、
  `MainWindowController.swift`、`OrganizeWindows.swift`（标题的蓝饼颜色 + 标签灰字）、`TaskListView.swift`（K3 的分组标题进度 + K4 的点标题打开；
  两边都加了 `onOpenList`，合成一个：所有项目里打开项目、分组的今天里点标题，窗口都 `show`）、`TaskRowView.swift`（标题里 K3 的饼 + K4 的 ›）。
- 迁移编号：K3 没有加迁移（main 上仍是 5 个），`area_tags` 仍是第 6 版。
- K3 的颜色用到分组的今天：K3 的 `.container` 分支（绿色立方体 / 蓝色真实进度饼）也给 `.openable` 用；今晚之后的项目组（`.eveningGroup`）的进度也从
  `projectProgress(of:)` 取（原来只认 `.container`）。测试 `testGroupedTodayHeadersUseTheContentColoursAndRealPies`：领域图标是 `ListIcon.area.color(in: .content)`，
  白天和今晚两个项目组都画蓝饼、份额 1/3、带 ›；去掉今晚组的进度时这条失败（回退检查）。
- ⌘ + 点击领域的折叠箭头：所有领域跟着被点的那个一起折叠或展开；⌥⌘ + 点击：只展开这一个，其余折叠（`SidebarModel.toggle(area:modifiers:)`，
  `.one` / `.all` / `.only`，照旧存在本机偏好里）。普通点击、← / → 不变。测试 `testCommandClickTogglesAllAreasAndOptionCommandClickExpandsOnlyOne`、
  `testModifierClicksOnTheDisclosureReachTheModel`（先写，编不过 = 失败，再实现）。
- 领域的重命名、删除仍不在范围内（核心没有命令），见上面「没做的」。
- 重新截了 `daybook-areas-*`（探针里给项目完成一项，饼有份额）。
- 检查（合并后）：`cargo test --no-fail-fast` 全部通过，clippy `-D warnings`、`fmt --check` 干净；`swift test` 两次都是 0 失败，
  跳过 19 个截图探针（K3 多了 `AllProjectsShotProbe`，都要设环境变量才跑）；`csharp-binding-smoke.sh` 37 个全部通过；`app-smoke.sh`：`app smoke: ok`。

