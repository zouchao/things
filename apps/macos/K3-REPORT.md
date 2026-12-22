# K3 报告：所有项目、内容区彩色图标、真实进度饼

分支 `k3-all-projects`，从 main 95955b1 起，中途合入了 main cb4d6ef（K1）。没有推送，也没有合并到 main。

## 做了什么

### 1. 所有项目（Quick Find「所有项目」/「已归档项目」）
- **核心** `views::all_projects`（`Core::all_projects`、FFI `all_projects()`、C# `AllProjects()`）：
  - 未关闭的项目按侧边栏顺序排。不在领域里的项目在最前面，是没有标题的 `Plain` 组；然后每个领域一个 `Container` 组。
  - 每组后面跟一个 `Later { area }` 组，放以后的项目，即某天的项目和开始日在以后的项目。
  - 只有以后的项目的领域也会显示标题（和 Things 一样）。没有项目的领域不出现。
  - 最后是 `Logged` 组，放已完成和已取消的项目，按关闭时间倒序。回收的项目和重复模板不出现。
  - FFI 的分组 kind 是 `plain` / `area` / `later` / `logged`。`later` 的 `container_id` 是它所属的领域。
  - 行沿用 `FfiItemRow`：`project_open` / `project_completed` 是进度，`notes` 非空表示有备注。
  - URL 和 CLI：`daybook://show?view=all_projects|logged_projects`、`daybook show all_projects`。
- **Mac**：
  - 新增 `ViewID.allProjects` 和 `.loggedProjects`。两者都是只读列表：不能新建，不能手动排序，`listKind` 为 `.filtered`。
  - 标题是「所有项目」/ All Projects，图标是蓝色叠圈 `ListIcon.allProjects`。Things 没有公开这个符号，我按截图自己画的。
  - 领域标题是绿色立方体、粗体名字，下面一条细线。
  - 项目行是蓝色进度饼、粗体标题、描边小框里的未完成数，有备注时再加一个灰色页面图标。
  - 以后的项目、已归档项目分别折在灰色的「显示另外 N 个以后的项目」和「显示已归档项目」后面。点一下就地展开，本次会话里一直保持展开。
  - 「已归档项目」视图只显示 `logged` 那一组。
  - 选择和键盘操作和其他列表一样。回车或双击会打开项目，不展开卡片。
  - 项目、领域有变更时，这个列表会跟着刷新。
  - 没有做拖拽排序（任务说明里写了不必做）。

### 2. 颜色按位置统一
- 颜色集中在 `ListIcon.color(in: .sidebar | .content)`、`ListIconView(place:)` 和 `Theme.areaContent`、`Theme.projectContent`、`Theme.countBox`。
- 侧边栏仍然是灰色：领域用 `listArea`，项目饼用 `pie`。
- 内容区里领域是绿色、项目是蓝色，颜色是从 all-projects-mac.jpg 取的样，深色模式下调亮了。内容区包括：
  - 列表标题
  - 随时、某天、今天分组里的领域和项目标题（`SectionHeaderView`）
  - 所有项目
  - 移动菜单（move-mac-basics-sheet.jpg 里也是绿色立方体和蓝色饼）
- 某天里休眠的项目行，饼保持灰色（list-someday.jpg 就是这样）。
- 「快速查找」弹窗仍然用侧边栏的颜色，因为它不在任务说明的范围里。

### 3. 饼图都是真实进度
- **口径**：已完成 /（已完成 + 未完成）的任务，不算已取消的和回收的；已完成并归档到日志的照样计入。这和 requirements T07 的「不含已取消」一致。Things 的文档没有说明已取消的算不算，我们按 T07 处理。
- 侧边栏、某天里的项目行、所有项目，原来就接着核心的真实数据，数据不是假的。
- **修了一个占位问题**：项目标题旁的饼以前是从侧边栏快照里找项目。某天的项目和开始日在以后的项目不在侧边栏里，所以标题饼总是空的。现在改成读项目自己那一行。
- 随时分组标题上的项目原来画的是固定的空圈符号，现在换成真实进度饼。数据来自侧边栏快照加上本页的项目行。
- 移动菜单里的项目也改成真实进度饼（`MoveMenuModel.Row.progress`，`ProgressPie.draw(fraction:color:in:)`）。
- 项目行右边原来有一个灰色的未完成数，现在换成标题后面的描边小框（Things 的某天和所有项目都是这个样子）。`remainingLabel` 已删掉。

## 测试（先写测试，看到失败后再实现）
- **核心** `tests/all_projects.rs`，共 5 个：
  - 分组、领域顺序、以后的项目、已归档项目、空领域
  - 进度（已取消、回收的不算；已归档的计入）和备注
  - 回收的项目和空库
  - 和侧边栏同一个口径
  - URL
- **其他层**：FFI `all_projects_through_the_binding`，CLI 的 `show all_projects`，C# `AllProjectsGroupsByAreaWithLaterAndLogged`。
- **Swift**：
  - `AllProjectsTests` 8 个：数据映射、键、折叠和展开、已归档项目、行布局（蓝色饼、粗体、计数框、备注图标的位置）、绿色领域标题、回车打开、随数据刷新。
  - `ContentIconColorTests` 7 个：按位置取色、侧边栏灰色加真实进度、标题饼（包括某天的项目）、随时分组标题、移动菜单、Quick Find 跳转、叠圈图标的像素检查。
  - 更新了 `ThingsRowTests` 和 `ThingsSymbolWiringTests` 里旧的灰色断言。
- **反向检查**：分别把下面这些实现临时改回去，相应的测试都会失败：
  - 跳回随时
  - 分组标题饼固定为 0
  - 不折叠
  - 立方体用灰色
  - 标题饼从侧边栏取
  - 核心或 FFI 没有 `all_projects`

## 运行结果
- `cargo test --no-fail-fast`：402 个通过，0 个失败。`clippy -D warnings` 和 `fmt --check` 都通过。
- `scripts/build-xcframework.sh && swift test` 跑了两遍，都通过。
  - 第二遍共 763 个测试，18 个跳过，0 个失败。
  - 跳过的都是截图探针，只有设置了环境变量才跑，包括新加的 `AllProjectsShotProbe`。没有跳过显示相关的测试。
- `scripts/csharp-binding-smoke.sh`：36 个通过。
- `scripts/app-smoke.sh`：ok。

## 截图
`docs/things-reference/daybook-allprojects-list-{light,dark}.png`、`daybook-allprojects-anytime-{light,dark}.png`。截图窗口用 orderBack 放在最后面，不抢前台。

## 留给以后
- 领域的「显示另外 N 个以后的项目」在只有以后的项目时，标题下面是空的，和 Things 一样。
- 所有项目里第一组和领域标题之间的上边距，比 Things 的截图稍大一点。
