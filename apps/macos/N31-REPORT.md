# N31 报告：列表里的笔记，转换为笔记

分支 `w-n31`，从 main `9eff3d9` 开出，已合入 main `00426d2`（含 N30、N33）。没有推送，也没有合进 main。

> **数据库结构变了，安装前先备份用户的库。**
> 初始迁移（baseline）加了 `note`，名字从 `baseline` 改成 `baseline_notes`。新版第一次打开旧库时，会把旧库当作不兼容的移到旁边，从空库开始。

**结论**
- 能新建、编辑、移动、排序、删除笔记，任务和笔记能互相转换。每次操作都是一步撤销。
- **任务书的前提没有查实**：3.22 的更新说明和博客都没有提到列表里的笔记。官方材料里只在一段视频的菜单里见到「Convert to Note」。所以笔记的样子和规则大多是我定的，理由见下面的表。
- 全部检查通过。最后两轮 Swift 测试时屏幕锁着，12 个要亮屏的测试被跳过，本分支上没有跑过它们，**合并后请在亮屏时补跑一次**。

## Things 怎么做

2026-12-27 用 curl 取。

| 查了什么 | 结果 |
|---|---|
| Mac 更新说明 3.22 到 3.26（`culturedcode.com/things/releasenotes/`） | 没有提到列表里的笔记或转换为笔记 |
| 博客「Things for OS 26」（`/things/blog/2025/09/things-for-os-26/`） | 同上，只说外观、图标、小组件、控制中心、聚焦 |
| iPad、iPhone、Watch、Vision 的更新说明（2409117、2409121、2409123、2094967） | 没有 |
| 约 87 篇支持文章，以及功能、指南、MCP 页面 | 文字里没有出现「Convert to Note」 |
| **支持文章 9651894 的视频** `moving-mac-removing.mp4` | **唯一的出处**。项目里一个未完成任务的右键菜单：Duplicate To-Do、Convert to Project…、**Convert to Note**（带横线的纸的图标，没有省略号，可用）、Delete To-Do。视频里没有点它，看不到笔记行。截图是 `converttonote-mac-menu.png` |
| 用户的截图 `context-menu-mac-user.png` | 没有这一项 |
| 快捷键 2785159 | 没有笔记的键 |
| URL scheme 2803573、快捷指令 9596775 | 只有任务、项目、分组标题、清单项、领域 |
| ThingsJSONCoder（Cultured Code 的 GitHub） | 没有笔记类型。遇到不认识的 `type` 整个数组解码失败，不认识的字段略过 |

Reddit、MacStories 等第三方页面没有取到能用的内容。这台 Mac 上没有找到 Things，没法对照实物。

## 我定的规则

除菜单的位置和名字外，下面都没有 Things 的依据。

| 问题 | 选择 | 理由 |
|---|---|---|
| 样子 | 复选框的位置换成灰色的纸，点它没有反应；其余和任务行一样 | 图标和 Things 菜单里的一致；文字对齐，一眼看出不用完成 |
| 放在哪里 | 任务能在的列表都能放，包括收件箱、分组和「某天」 | 转换以后要能留在原位 |
| 有什么 | 标题、正文、时间（When）、标签 | 这些和「完成」无关 |
| 没有什么 | 完成状态、截止日期、提醒、重复、清单 | 这些是要做的事才有的；数据库里也有约束（清单除外，由命令拒绝） |
| 怎么新建 | 文件 › 新建笔记，没有快捷键；快速添加里没有 | Things 的快捷键表里没有 |
| 哪些任务能转 | 未完成、不重复、不在垃圾箱里的，可以几个一起；混进不能转的就整条置灰 | 和 N33「转换为项目」一致。重复项目里的任务不能变项目，但能变笔记 |
| 转换时留下什么 | 位置、标题、备注、标签、时间都留着；截止日期和提醒去掉；清单以 `- [ ]`、`- [x]` 接在正文后面 | 文字一个不丢；撤销后全部恢复 |
| 转回任务 | 笔记的菜单里有「转换为任务」；正文不拆回清单，去掉的截止日期和提醒不会回来 | 正文可能已经改过，拆错比不拆更糟 |
| 计数 | 侧边栏、今天角标、项目进度、「还剩几个任务」都不数 | 笔记做不完 |
| 日志 | 自己不进日志；项目进日志、分组归档时跟着收起来 | 没有完成时间 |
| 只剩笔记的项目 | 直接完成，不询问 | 没有剩下的任务 |
| 搜索 | 标题和正文都能搜到，快速查找里和任务排在一起 | 笔记就是为了以后找到 |
| 垃圾箱 | 和任务一样能放回；在垃圾箱里不能转换 | 和任务一致 |
| 几项一起完成 | 只完成任务，跳过笔记 | 选一片再完成时不必先挑出笔记 |

### 拷贝为（N30）

- **纯文本**：没有勾选框。单独拷贝时是标题和正文，在项目里是 `- 标题`。
- **JSON**：写成 `to-do`，另加 Errand 自己的字段 `note: true`。按 ThingsJSONCoder 的规则，新的 `type` 会让整批都导不进去，多一个字段则会被略过，笔记在那边成为普通任务。

## 改动

- **核心**：命令 `note.create`、`todo.convert_to_note`、`note.convert_to_todo`，后两个收一组 ID；有一个不能转就都不转。契约样例 `notes.json`，Rust、Swift、C# 三边重放。
- **Mac**：笔记行和卡片、右键菜单、「项目」菜单、「文件 › 新建笔记」、简介里的「笔记」、旁白「标题，笔记」；中英文字都有。
- **文档**：`docs/design.md`、`docs/ui-design.md`、`docs/things-reference/README.md`。
- **截图**：`docs/things-reference/errand-notes-{1-list,2-menu,3-card,4-notemenu}-{light,dark}.png`，经 AppLookHost 拍，和装好的 Errand.app 一样的外观；菜单是探针画出来的。

## 测试

先写测试、看着失败，再实现。

| 检查 | 结果 |
|---|---|
| `cargo test --no-fail-fast` | 638 通过，0 失败，4 个标了 ignored |
| clippy `-D warnings`、`fmt --check` | 干净 |
| `scripts/swift-test.sh` 两轮 | 每轮 1254 个，0 失败，65 个跳过 |
| `scripts/csharp-binding-smoke.sh` | 51 通过 |
| `scripts/app-smoke.sh` | 通过 |
| `unused-l10n-keys.py --check` | 通过 |

**跳过的 65 个**：53 个是截图探针，平时不跑。另外 12 个要亮着、没锁的屏幕：
- `CardLayoutTests` 5 个
- `ChecklistInteractionTests` 3 个
- `GetInfoTests.testTheKeysReachTheDialog`
- `NewTaskUserPathTests.testNewTasksEndedBySidebarClickOrReturnKeepTheirCellsFullHeight`
- `PopoverAnchorTests.testOnScreenTheDatePanelTouchesTheSelectedRow`
- `QuickEntryLayoutTests.testPressingTheStripTracksUntilTheMouseIsReleased`

**撤回检查**：核心 24 处、Mac 17 处，逐处改坏再跑测试。第一次有两处没被抓住，补了测试以后都能抓住：
- 归档分组时，没有通知笔记所在的列表；
- 同一个单元格先显示笔记、再显示任务时，纸的图标留着。

## 合并时要看的地方

- 和 main 只有一处文字冲突，在 `MoveMenu.swift`：`shareText` 照 N30 删掉，保留 `convertTitle`。
- `FocusContext.selectionIsConvertible`（N33）拆成了 `canConvertToProject` 和 `canConvertToNote`。
- 库是否兼容只看迁移的名字。以后再改 baseline 的结构，名字也要换。

## 留给用户决定的

- 用户的 Things 里如果有「Convert to Note」，请截一张笔记行和它的右键菜单，可以照着改样子和规则。
