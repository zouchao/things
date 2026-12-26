# N29：显示 › 前往，和项目页顶部剩下的几件事

分支 `w-n29`，从 main `fe9a6fc` 开出。没有推送，也没有合并。没有改数据库；核心只在命令目录里加了四条。

## Things 是怎么做的（2026-12-26 用 curl 查）

摘录和出处在 `docs/things-reference/README.md` 的「View → Go To, and editing in a project's header (N29…)」一节。

| 问题 | Things | 出处 |
|---|---|---|
| Go To 里有什么 | 默认列表 ⌘1…⌘6（收件箱…日志）；五个平时不在侧边栏里的列表：Tomorrow、Deadlines、Repeating、All Projects、Logged Projects，没有快捷键 | 文章 2803584、2785159 |
| ⇧⌘O | 单独的命令「Show navigation popover」 | 2785159 |
| 标签 | ··· → Add Tags，标题下面出现一行，直接打字；下拉列表是匹配的标签、分隔线、New Tag “Tra”；选了变成胶囊，光标停在后面 | 视频 `tags-tagginglists-mac.mp4`（`tags-tagginglists-mac.jpg`） |
| 去掉标签 | 点胶囊，按 ⌫，任务和列表都一样 | 2803581 |
| 光标在标题里按 ⇧⌘T | 跳到标签行 | 2785159 |
| 日期的 × | 鼠标在日期上才出现（视频里是任务卡片） | 视频 `macos-usingdates.mp4`（`date-hover-clear-mac.jpg`） |
| 提醒 | 卡片上是「日期 🔔 19:00」；项目也能有提醒 | `list-inbox.jpg`；2803579、2803573 |
| 颜色 | 表头细线约 `#E7E8EA`；分组标题下的线是灰的（约 `#E4E3E9`）；分组标题的字约 `#0054B8`，和项目饼图同色；它的 ··· 也是蓝的 | 标签视频 4K 封面取色 |

**没有查到、靠推断的：**
- 没有一页展示 Go To 子菜单打开的样子。顺序按快捷键和文章里的列举顺序排，分隔线是我加的；Things 的这个菜单里有没有垃圾箱也没写。
- 没有资料展示项目表头的截止日有 ×，或表头带提醒时怎么写。这两处照卡片的做法。

## 做了什么

### 1. 显示 › 前往
- 收件箱、今天、计划、随时、某天、日志、垃圾箱（⌘1…⌘7），分隔线，有截止日期、重复任务、所有项目、已归档项目（没有快捷键）。
- 垃圾箱即使在侧边栏里藏起来，也能从这里打开。
- 菜单项和键位来自命令目录和 `MacKeymap`，和别的菜单同一套，所以不会不一致。新命令：`nav.deadlines`、`nav.repeating`、`nav.all_projects`、`nav.logged_projects`。
- 导航弹窗（⇧⌘O）还在「显示」里。英文名从「Go To…」改成「Show Navigation Popover」，否则和「Go To ›」分不清。

### 2. 标签行里直接打字
- 点标签行、··· 菜单的「标签…」、改标题时按 ⇧⌘T，都在这一行里打字。领域也一样。还没有标签时，这一行只在编辑时出现。
- 用的是卡片的输入框、下拉列表和规则，抽成一个共用的 `TagFieldEditor`，没有写第二份。
- Esc、点别处、换列表都会结束编辑；没确认的字丢掉。
- **卡片和标签面板也跟着变了一点**：有匹配的标签时，最后多一行「新建标签“…”」（以前只在一个都不匹配时才有）。Things 的下拉列表是这样，三处用的是同一条规则。
- 列表里选中任务按 ⇧⌘T、侧边栏领域的右键「标签…」，仍是原来的标签面板。

### 3. 截止日的 ×
鼠标移到截止日那一行才出现，点了直接去掉，一次撤销。文字不会因为它出现而移动。读屏可以用这一行的「移除截止日期」动作。

### 4. When 行的提醒
有提醒时显示「★ 今天 🔔 09:00」，和卡片一样。已完成的项目不显示。

### 5. 颜色
- 表头细线原来就和 Things 一致，没改。
- 分组标题改成蓝字（和项目饼图同一个颜色），下面的线从强调色改成灰线，··· 也是蓝的。
- 拖任务到一个分组上时，那条线变成强调色（以前是字变色，现在字本来就是蓝的）。

## 截图

在 AppLookHost（和 Errand.app 外观一样）里拍，浅色、深色各一张。`ERRAND_N29_SHOTS=<目录> swift test --filter ProjectHeaderEditingShotProbe`

| 内容 | 文件（`docs/things-reference/`） |
|---|---|
| 显示 › 前往 | `errand-goto-{light,dark}.png` |
| 提醒、截止日的 ×、标签、蓝色分组标题 | `errand-projectheader2-1-reminder-{light,dark}.png` |
| 输入「旅」和下拉列表 | `errand-projectheader2-2-typing-{light,dark}.png` |
| 没有标签的项目点「标签…」 | `errand-projectheader2-3-added-{light,dark}.png` |

N15 的 `errand-projectheader-*` 没有重拍，里面的分组标题还是旧颜色。

## 测试

- `GoToMenuTests`（5 个）：内容、顺序、键位、中文名；每一项都打开对应的列表，包括侧边栏里藏着的。
- `ProjectHeaderEditingTests`（18 个）：标签的输入、新建、去掉、结束；领域；⇧⌘T；×；提醒；颜色；另一个窗口的修改马上显示；每种修改都能一次撤销。
- 前 5 个和 `ProjectHeaderEditingTests` 的 16 个是先写的，实现之前编译不过。另外两个（侧边栏自己换列表时结束编辑、已完成的项目不显示提醒）是后补的，用下面的反向检查确认过会失败。
- 跟着新行为改了旧断言：`ProjectHeaderTests`、`TagPanelTests`、`AreasProjectsThingsTests`、`TagEditorTests`、`CardTagFieldTests`。

**反向检查**：每次改坏一处，跑相关测试，再还原。17 处都有测试失败：

- 前往：少一项；一项打开了错的列表。
- 标签：点了没反应；点别处不结束；换列表不结束；下拉列表不跟着别的窗口变；没有「新建标签」行；标题里 ⇧⌘T 没反应；不在标题里也抢 ⇧⌘T；Esc 后焦点不回列表。
- ×：离开后还在；撤销回来还在；点了不去掉。
- 其他：不显示提醒；已完成的项目也显示；分组标题不是蓝字；线不是灰的。

「换列表不结束」第一次没被抓住：`show(_:)` 会移走焦点，编辑本来就会结束。但侧边栏自己换列表时不移焦点，那里确实需要这一行，所以补了测试。

## 验证

| 检查 | 结果 |
|---|---|
| `cargo test --no-fail-fast` | 548 通过，0 失败，4 个 `#[ignore]` |
| `cargo clippy --all-targets -- -D warnings`、`cargo fmt --check` | 通过 |
| `scripts/swift-test.sh` 两遍 | 两遍都是 1154 个测试、0 失败；跳过 47 个，全是要设环境变量才跑的截图探针（`*ShotProbe`、`JumpStartScreenshot`），没有跳过别的显示测试 |
| `scripts/csharp-binding-smoke.sh` | 47/47 |
| `scripts/app-smoke.sh` | ok |
| `scripts/unused-l10n-keys.py --check` | 通过 |

没有碰已安装的应用和用户的数据；试运行只用临时数据目录，测试库都在内存里。拍菜单截图时，菜单在屏幕上真的弹出过几次，每次一秒多。

## 没做，和 Things 不同的地方

- 没有「明天」：Errand 没有这个列表（快速查找里的「明天」去的是计划）。
- × 没有 Things 那样的描边和灰底，和卡片现有的 × 一样；When 行没有 ×，任务只要求截止日，清除仍在面板里。
- 蓝色用的是 Errand 自己的项目蓝 `#2457A6`，比 Things 的约 `#0054B8` 稍灰，这样和饼图一致。
