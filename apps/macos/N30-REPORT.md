# N30 报告：拷贝为纯文本和 JSON、列表的链接、隐藏以后的项

分支 `w-n30`，从 main `9eff3d9` 开出，没有推送，也没有合进 main。

**结论**
- 三项都做完了：拷贝为纯文本和 JSON；领域、标签、内置列表的链接；链接不再关掉「隐藏以后的项」。
- 全部测试通过。最后两轮 Swift 全量测试时屏幕锁着，12 个要亮屏的测试被跳过；它们在同一份 Mac 源码上、屏幕没锁时跑过一轮，都通过。
- 纯文本的样子是我定的：Things 没有公布样本，这台 Mac 上也没有装 Things。

| 提交 | 内容 |
|---|---|
| `a0f1cdc` | 核心：`copy_as_json`、`copy_as_text`、`show?id=` 认列表；FFI、C# 测试 |
| `aeec5af` | Mac：菜单、剪贴板、列表链接、以后的项只在一个列表里展开 |
| `9014f6f` | 截图和截图探针 |
| `56c2c48` | 核心小清理：去掉一处多余的判断，ID 数组改用 serde_json |
| `52f1b69` | 文档 |
| 之后一个提交 | 本报告 |

## Things 怎么做

2026-12-27 用 curl 取的 Cultured Code 官方页面。

| 发现 | 来源 |
|---|---|
| Edit › Copy As：纯文本、JSON、Things 链接 | 3.26 更新说明（2026-12-22） |
| 共享菜单里新加了 Copy as JSON | 同上 |
| 按文字拷贝重复任务时会带截止日期 | 更新说明里的一条修复 |
| 粘贴时认 `•`、`*`、`-`、`- [ ]` | 更新说明 |
| 描述任务、项目的 JSON 只公布过一种，就是 URL scheme 的 `json` 命令，每个字段都可以不写 | 支持文章 2803573 |
| `show?id=` 接受领域、项目、标签、任务的 ID，或 11 个内置列表的名字 | 同上 |
| 拷贝列表链接：侧边栏里右键 → Share → Copy Link | 同上 |
| 标签列表和领域的 ••• 菜单里也有 Share | 更新说明里的两条修复 |
| 定位到被折叠的 Later Items 里的任务时，那一段会自动展开 | 更新说明里的两条修复 |

**官方没有写的**
- 纯文本具体长什么样。
- Copy As › JSON 是不是就是 URL scheme 那一种。
- 自动展开以后的项时，设置本身变不变。

## 做了什么

### 1. 拷贝为纯文本、JSON

- 入口：编辑 › 拷贝为 › 纯文本、JSON、链接；右键 › 共享 › 拷贝、拷贝为 JSON、拷贝链接。
- 有选中项时按列表顺序拷贝；没有选中项但开着项目时，拷贝这个项目；两样都没有时置灰。
- 格式在核心的 `copy_as.rs` 里，CLI 和 Windows 可以直接用。

纯文本的例子：

```
罗马度假
八月的某个时候。
截止日期：2027-08-01

- [x] 借 Sarah 的旅行指南

景点
- [ ] 查资料
  - [x] 酒店
  - [ ] 机场交通
```

JSON 是一个数组，对象是 `type` + `attributes`，没有值的字段不写。项目的 `items` 里是任务和分组标题，含已归档的，不含垃圾箱里的。

**行为变化**：共享 › 拷贝，以及发给邮件、信息的文字，以前只有标题和备注，现在和「拷贝为纯文本」是同一段，多了清单、截止日期和项目里的任务。⌘C 没有变，仍是一行一个标题。

### 2. 领域、标签、内置列表的链接

- 侧边栏每一行都有共享 › 拷贝链接。领域页标题后面的 ··· 里也有。
- Errand 的侧边栏不列标签，所以标签的入口在标签页标题后面的 ···。这个 ··· 是新加的，里面只有共享。
- 列表名字用 Things 的写法，例如 `errand://show?id=all-projects`。
- 已删除或不存在的 ID，提示「找不到」，和 N26 一样。

### 3. 隐藏以后的项

- 链接指向被藏起来的任务时，只在打开的这个列表里展开，设置不动。别的列表照旧藏着，离开再回来也藏起来。
- 展开时按 ⇧⌘E 或点「隐藏以后的项」那一行，就收起，设置仍是隐藏。
- 「在项目中显示」等走同一条定位的地方也是这样。

截图：`docs/things-reference/errand-copyas-*.png`，共 5 组，浅色和深色各一张。

## 我定的，官方没写

- 纯文本的排版（上面的例子）。取消的任务也写成 `- [x]`。
- JSON 里不写 Errand 的 ID：`list-id` 会盖过 `list`，而 Things 不认识这个 ID。
- 今天的任务写成具体日期，隔天再用也还是那一天。今晚写 `evening`。
- 重复任务的模板用下一次的日期；「计划」里的每一期用它自己的日期。重复规则本身不写，那套 JSON 没有这个字段。
- `tomorrow` 打开「计划」，因为 Errand 没有「明天」列表。`trash` 是 Errand 多认的名字。

## 没有做

- CLI 的拷贝命令：要给 CLI 和应用之间的通信加一种新回复，不算便宜。`errand show --id today` 这类现在就能用。
- 把整个领域或内置列表拷贝成文字、JSON。Things 能共享整个列表，任务里没有要求。
- 标签窗口里没有加拷贝链接。

## 合并时注意

- 和 main `fc22ecb`（已合入 N33）试合并，没有冲突。
- `MoveMenu.swift` 里只删了 `RowContextMenu.shareText`，已经没有人用。
- 其他共用文件都有小改动：`AppCommandHandler.swift`、`CommandMenu.swift`、`MainWindowController.swift`、本地化 json、`commands.rs`、`views.rs`、FFI `lib.rs`、命令清单 fixture。没有改表。
- 命令清单冲突时不要手工合并，合完 `commands.rs` 后重新生成：`ERRAND_UPDATE_FIXTURES=1 cargo test --test commands`。
- N31 加了「笔记」这种列表项后，`copy_as.rs` 要决定笔记怎么写，现在会当成普通任务。

## 验证

| 检查 | 结果 |
|---|---|
| `cargo test --no-fail-fast` | 605 通过，0 失败，4 个 ignored |
| clippy `-D warnings`、`fmt --check` | 通过 |
| `scripts/swift-test.sh` 全量，最终代码，两轮 | 每轮 1157 通过，0 失败，63 跳过 |
| 同上，屏幕没锁时的一轮（`aeec5af`） | 1169 通过，0 失败，50 跳过 |
| `scripts/csharp-binding-smoke.sh` | 50/50 通过 |
| `scripts/app-smoke.sh` | 通过 |
| 没用到的本地化文字 | 0 |
| 逐个改坏（核心 10 处、Mac 7 处） | 16 处有测试失败；剩下 1 处是多余的判断，已删；源码都已还原 |
| 构建出来的应用启动时打开链接 | 领域、标签、`all-projects`、`tomorrow`、`inbox` 都到了对的列表；不存在的 ID 报 `not_found`，应用没退出 |

- 最后两轮跳过的 63 个：51 个是截图用的（50 个探针和 `JumpStartScreenshot`），12 个要亮屏，分别在 `CardLayoutTests`（5）、`ChecklistInteractionTests`（3）、`GetInfoTests`、`NewTaskUserPathTests`、`PopoverAnchorTests`、`QuickEntryLayoutTests`（各 1）。
- 没锁屏的那一轮之后，应用源码没有再改，只改了核心的那处小清理、截图探针和文档。
- 试运行用临时库，在后台启动，没有建提醒，用完已删。临时库里没有领域，是在应用关着时直接写进去一个来试的。

**没有验证的**
- 拷贝出来的 JSON 没有真的导入过 Things。
- 菜单没有在真实应用里用鼠标点过，只有测试和截图。
