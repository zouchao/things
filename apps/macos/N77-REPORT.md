# N77 报告：设标签快捷键时提示冲突，§7 补两行

分支 `w-n77`，基 `candidate-0102`（c1876ea）。没有 push、合并或安装。core 代码零改动，只加了一份测试用的期望值。

**结果**：在标签窗口设快捷键，和命令或别的标签冲突时会在窗口上提示。Windows 有同一套检测，界面等 A2w。

**合并前要补：醒屏跑一遍 Swift 全量。** 这次屏幕一直锁着，有 24 条既有用例因此跳过，本任务的用例都跑了。

## 1. 要你知道的三件事

1. **Mac 的冲突在开关键，不在筛选键。** 简报举的例子「⌃⌥N 已是新建项目」在 Mac 上不成立：新建项目是 ⌥⌘N，⌃⌥ 没有被任何命令占用。Mac 上会提示的是 `] [ . ,` 和它们的 ⇧ 形式。
2. **和别的标签重复时没有「仍然使用」，只有「换一个」。** 核心本来就拒绝两个标签用同一个快捷键（`organize.rs:138`），给了这个按钮，点下去也只会报错。
3. **Things 没有「去掉全部标签」的键，§7 那一格写「—」。** 我们的资料把视频里的 ⌃I（「Important」标签自己的快捷键）误读成了 ⌃⌫。快捷键文章 2785159 和标签文章 2803581 都没有 ⌃⌫，原视频逐帧看也是 ⌃I。资料和代码注释已改对；⌃⌫ 这个键没动，它是 Errand 自己的。

## 2. 冲突清单

把可打印 ASCII 逐个跑过，下面就是全部，由测试钉住。

| 平台 | 组合 | 输入 | 已是哪条命令 |
|---|---|---|---|
| Mac | 开关 ⌃ | `]` / `[` | `when.next_day` / `when.prev_day` |
| Mac | 开关 ⌃ | `}` / `{` | `when.next_week` / `when.prev_week` |
| Mac | 开关 ⌃ | `.` / `,` | `deadline.next_day` / `deadline.prev_day` |
| Mac | 开关 ⌃ | `>` / `<` | `deadline.next_week` / `deadline.prev_week` |
| Mac | 筛选 ⌃⌥ | 无 | |
| Windows | 开关 Alt | 无 | |
| Windows | 筛选 Ctrl+Alt | `n` `k` `v` `t` `b`（大小写一样） | `project.create`、`todo.cancel`、`todo.move_copied_here`、`tags.window`、`window.toggle_toolbar` |
| Windows | 筛选 Ctrl+Alt | `.` / `,` | `deadline.next_day` / `deadline.prev_day` |
| Windows | 筛选 Ctrl+Alt | `>` / `<` | `deadline.next_week` / `deadline.prev_week` |

只算应用自己的命令。系统占用的组合（例如 Windows 的 Alt+F4 一类）不在检测范围内。

## 3. 实现

- **检测**：`KeyDispatcher.tagShortcutConflicts`（Swift）和 `TagShortcutConflicts`（C#），都在各自的 `TagShortcutConflicts` 文件里，纯函数。
  有没有被占用直接问分派器，没有另写匹配规则。命令当时不可用也算占用，因为它照样吃掉按键。
- **返回**：冲突列表，先开关、后筛选，最后是别的标签。命令冲突带命令 ID、哪种组合、键位；标签冲突带标签 ID。给标签重设它自己原来的键不算。
- **Mac 提示**：附在标签窗口上的 sheet，每个冲突一行。「换一个」是默认按钮，按下后回到输入框，里面是刚才打的字。没有冲突时直接保存，和以前一样。
- **修掉的一个坑**：「换一个」之后的输入框起初是在主队列的任务里开的，开着时主队列全堵住，核心的回调也进不来。改成排到 run loop，有测试守着。
- **给 A2w**：界面文案用 `tags.conflict.*`，命令名用目录的 `ResourceKey`。列表里有标签冲突时不要给「仍然使用」。
- **文档**：§7 加两行，规则加第 4 条（设标签快捷键时会提示）。§7 的表没有自动校验，靠两端键位测试里的对照表；C# 那边原来单列的两条已并进去。
- **文案**：中英各加 6 键，共 984 键，两边一致，没有未用键。

## 4. 测试

两端共用一份期望值 `core/fixtures/keymap/tag_shortcut_conflicts.json`：真实键位下各写各的结果；另有一张假键位表，两端结果必须逐条相同。没放进 `fixtures/commands`，因为那个目录会打进应用包。

| | 新增 | 全量 |
|---|---|---|
| Swift | 16（检测 5，标签窗口 11） | started 2195，passed 2102，skipped 93，failed 0（串行，锁屏） |
| C# `Errand.App.Tests` | 6 | 1081 passed，0 failed |
| C# 绑定冒烟 | — | 99 passed |

- 先红后绿：检测的用例在空实现上全红（Swift 5、C# 6）。标签窗口首批 10 条里红 7 条，另外 3 条是「不该提示」的情形，一开始就绿，由变异 u02、s07 证明有效。
- 标签窗口的测试走真的右键菜单、真的 sheet、点真的按钮；只有输入框的模态循环换成直接填字。
- 93 个跳过里 24 个写明要醒屏，不是本任务的用例。
- 全量跑完之后只改了一处代码注释和期望值里加的一条大写用例；之后重跑了 `ErrandCommandsTests`、标签窗口测试和 C# 全量，都绿。

## 5. 变异

31 处（Swift 检测 11、Mac 提示 11、C# 检测 9），**31 杀，0 存活**。每轮还原＋超时，收尾 `git status` 没有残留。

第一轮 s01（Mac 键位不折叠大小写）活了下来：Mac 真实键位表里没有带字母的冲突，测不到。给共用期望值加了大写 `X` 一条后被杀。

脚本和日志：`/private/tmp/n77/mut.py`、`/private/tmp/n77/mut*.log`。

## 6. 没碰的东西

- 测试都用内存库和临时偏好，不碰用户的数据、偏好和钥匙串。
- 没有用打包的应用做 trial，也没有在 Windows 上跑过。提示的样子用一次性探针离屏渲染看过（`/private/tmp/n77/shots.png`），探针没有提交。
- core 代码没改，没跑 cargo test。
