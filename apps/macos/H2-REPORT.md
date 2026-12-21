# H2：侧边栏照 Things 3 改（分组间距、领域、项目饼图、今天到期红点、底栏）

分支 `w-h2-sidebar`，从 main `025478c` 开出，中途合并了 main 的 H1（`e668154`）。没有推送，也没有合进 main。
对照图：`docs/things-reference/sidebar-project-mac.png`、`list-someday.jpg`；新截图 `daybook-sidebar-{project,someday}-{light,dark}.png`。

## 改了什么

1. **分组和间距**（`SidebarModel.rows`）：[收件箱] · [今天、计划、随时、某天] · [日志、垃圾箱] · 不属于领域的项目 · 每个领域一组，组之间一个 12pt 的空行；组里一行 22pt、13pt 字。空行不能选、不能放（拖放、↑↓ 选择都跳过）。`items` 仍然是能选的项（⌘↑/⌘↓ 换列表照旧），`rows` 是带空行的显示行。没有项目或领域时不会多出空行。
2. **领域**：粗体名字 + 立方体（`cube`）线框图标；项目和领域名对齐在同一个图标列，不再缩进。去掉了常驻的折叠箭头：只在悬停时出现在右边（已折叠的领域一直显示箭头，免得找不回来）；←/→ 折叠照旧。
3. **项目**：灰色饼图（新组件 `DaybookList/ProgressPie.swift`，已完成 / (已完成+未完成)，不含已取消），代替蓝色空心圆。选中行是圆角灰底（`Theme.sidebarSelection`），不是系统蓝。
4. **今天红点**：核心侧边栏快照追加 `today_due`（今天里截止日期是今天或已过期的未完成任务数），FFI `FfiSidebar.today_due` 只追加；契约样例 `sidebar_today_due.json`（新步骤 `sidebar`，Rust / Swift / C# 三个回放器都认）。Mac 只在 > 0 时在灰色总数前显示红色小块（`Theme.duePill`），读屏加「，N 项今天到期」。收件箱只有灰数字。
5. **底栏**：分隔线 + 左下「+ 新建列表」（菜单：新建项目 ⌥⌘N、新建领域，键位从 `MacKeymap` 取）+ 右下设置图标，固定在底部。设置里还没有「侧边栏」页，所以设置图标就是 `app.settings`（打开设置窗口）。都走 `AppCommandHandler.perform`，和菜单、快捷键同一条命令。
6. **某天里的项目行**：核心 `ItemRow` 追加 `project_open` / `project_completed`（FFI 同样只追加；口径和侧边栏一样，不含已取消、回收、模板），`TaskRow.projectProgress`。`TaskRowView` 只在折叠行上加了：项目行用饼图代替复选框，最右边灰色的未完成数，读屏加「N 项未完成」。没碰 H1 的卡片部分。

## 测试（先写测试，每处都做了反向验证）

- 核心：`sidebar_counts_today_items_due_today_or_overdue`（把 `<=` 改成 `<` → 失败）、`project_rows_carry_their_progress`（去掉「不含回收」→ 失败）、契约 `sidebar_today_due.json`；FFI `sidebar_reports_todays_due_count`。
- Mac：分组和空行顺序、没有多余空行、今天到期数（模型 + 红块 + 读屏）、饼图比例、空行不可选 / 行高、底栏菜单项和键位、设置按钮经 `MainWindowController` 打开设置、某天项目行的饼图和剩余数。反向：去掉空行、去掉 dueCount、红块常藏、设置按钮不发命令、空行可选、项目行不带进度、Store 不传 todayDue —— 每次对应的测试失败，还原后通过。

全量：
- `cd core && cargo test --workspace --no-fail-fast`：全绿；`cargo clippy --workspace --all-targets -- -D warnings`、`cargo fmt --check` 通过。
- `scripts/build-xcframework.sh && cd apps/macos && swift test` 连跑两次，8 个测试包都通过（144 个测试）。**跳过 8 个**，都是截图探针（要设环境变量）；这次屏幕亮着，要屏幕的 5 个显示测试都跑了、通过。
- `scripts/csharp-binding-smoke.sh`：33 个全过。
- `scripts/app-smoke.sh`：`app smoke: ok`（临时副本和临时数据目录，没碰 `~/Applications/Daybook.app` 和用户数据）。
- 截图：`DAYBOOK_SIDEBAR_SHOTS=<目录> swift test --filter SidebarShotProbe`，数据和 Things 那张一样（家庭、工作、爱好三个领域及项目，收件箱 2、今天 8 项其中 1 项今天到期）。

## 没做 / 要人工看的

- 悬停才出现的折叠箭头、底栏菜单的弹出位置需要人工点一下看看；测试直接调菜单项。
- 设置里的「侧边栏」页（隐藏日志 / 垃圾箱等）不在范围内，设置图标只是打开设置窗口。
- 系统列表的图标仍然是 SF Symbols（颜色改得接近 Things：收件箱蓝、计划红、随时绿），不是 Things 的彩色方块图标。
- 移动弹窗（⇧⌘M）的顺序和缩进没改。
