# N27 报告：重复任务改日期时问「仅此一次」还是「更新规则」

## 1. 结论

- 固定日程的重复任务挪到日程里没有的日子时，先弹出询问框：**仅此一次**（回车）、**更新规则**、**取消**（Esc）。每个改日期的入口都一样。
- 计划里还没生成的期次现在能直接改日期，悬停的小日历也有了。
- 完成后重复、已生成的副本不问，直接挪。
- 每次操作是一步撤销；撤销、重做后规则和副本与原来一样。
- **没做**：重复项目「提前开始」的提示（第 7 节）。
- **没验证**：正在运行的应用里真实弹出的模态询问框（第 6 节）。
- **已合并 main `9fccc27`**。合并后 `GetInfoTests` 失败是锁屏造成的，不是 N27 的问题（第 10 节）。

## 2. Things 怎么做

### 有出处的

| 出处 | 原文 | 说明 |
|---|---|---|
| 博客「Repeating To-Dos, Refined」，2026-08-19，culturedcode.com/things/blog/2026/08/repeating-to-dos-refined/ | "Simply move one to a new date to reschedule it, just like you would with any other to-do." | 用平常改日期的办法 |
| 同上 | "Make Exception. This moves just this one copy to the new date, leaving the rest of your schedule untouched." | 仅此一次 |
| 同上 | "Update Rule. This changes the repeating rule itself, so that all future copies follow the new date. For example, say a to-do repeats every Monday. If you move it to Tuesday and choose Update Rule, it will repeat every Tuesday from then on." | 更新规则；只举了每周的例子 |
| 同上 | "If the to-do repeats after completion, there's nothing to decide – it simply moves to the new date, no questions asked." | 完成后重复不问 |
| 同上，配图 `docs/things-reference/repeat-reschedule-323.png` | 蓝徽章的行在计划里从明天拖到周二 | 计划里能拖 |
| Mac 发布说明 3.23，2026-08-21，culturedcode.com/things/releasenotes/ | "Added support for rescheduling a repeating to-do – just bump it to a new date" | 同一功能 |
| iPhone 发布说明 3.25.3，2026-11-19（文章 2409121） | "Fixed a bug where rescheduling a repeating to-do to a date already in its schedule would change its repeat rule." | 日程里已有的日子不该改规则 |
| 文章 2803564 | 改副本不影响模板；"You can't, however, change the repeating schedule of a batch-selection."；截止日 "will always fall on the same day the to-do is set to repeat on" | 副本不问、多选不改规则、截止日跟着重复日，都由这几条推出 |
| 文章 3743733 | 完成后重复的副本可以用 ⌘S 或悬停的日历改日子 | 副本直接挪 |
| 文章 2785159 | ⌃] ⌃[ ⌃⇧] ⌃⇧[ 把开始日挪一天 / 一周 | 键盘入口 |

### 没有出处，是 Errand 自己定的

没找到询问框的截图，也没找到对它的描述。下面这些请按产品选择来看：

| 问题 | Errand 的做法 |
|---|---|
| 哪些行会问 | 只有蓝徽章的行（期次和模板）。灰箭头的副本单独挪，不问（协调者已同意） |
| 有没有「取消」 | 有，Esc，什么都不改 |
| 哪些入口会问 | 全部：When / Jump Start、直接输入、卡片里的日期、悬停的日历、⌃] ⌃[、今天、今晚、移到今天、计划里拖动、拖到侧边栏的今天。来源只确定「像普通任务一样挪」，没有逐个列出 |
| 某天、随时 | 不问，只动这一份：没有日子，规则没法跟 |
| 过去的日子 | 不问，只动这一份 |
| 每天重复 | 不问：每天都已经在日程里 |
| 一次选了几个重复任务 | 不问，各自只动这一份。一个重复任务和普通任务一起选时照常问 |
| 提前天数 | 更新规则时不变，截止日跟着新的重复日走；仅此一次时截止日不动 |

## 3. 「更新规则」怎么改

| 规则 | 结果 |
|---|---|
| 每周 | 换成新的周几；一周选了几天时只换被挪的那天 |
| 每 N 周、每 N 天 | 从新日子起算 |
| 每月几号 | 换成新的几号；31 日在短月取月末，之后恢复 |
| 每月第 N 个周几 | 还是第 N 个周几；第 5 个改成「最后一个」 |
| 每月最后一个工作日这类 | 换成固定的几号 |
| 每年 | 换月和日，2 月 29 日也能挪进挪出 |

- **之前的期次**：被挪的这一期之前如果还有没生成的，先生成好，留在原来的日子。
- **挪到今天**：当场生成这一份。
- **次数和结束日**：总次数不变；新日子超过结束日时，结束日延到新日子。
- **已完成或跳过的期次**：不会再出现。
- **输入里带时间**：时间成为规则的提醒。

## 4. 改了哪些

- **核心**：日期命令作用于期次或模板时先生成那一份再改日期。新命令 `repeat.reschedule`，新只读查询 `reschedule_question`，都在 `core/errand-core/src/repeat/reschedule.rs`。契约用例是 `core/fixtures/contract/repeat_reschedule.json`，Rust、Swift、C# 都回放。
- **Mac**：所有入口都经过 `AppCommandHandler.redate`。拖放在放下以后才问，取消时那一行回到原处。改完后选中和打开的卡片跟着走。
- **删掉的死代码**：`CoreTaskStore` 的 `shiftWhen`、`jumpStart` 包装。
- **顺带修的问题**：副本排在今天或某天时，撤销它不会通知「计划」，期次不回来。已修，有测试。
- **文档**：`docs/design.md` §4.3、`docs/ui-design.md` §5.7 和 §5.14、`docs/requirements.md` §2.4、`docs/things-reference/README.md`。

### 改了两个旧测试

它们断言的正是这次要改掉的行为（模板不能改日期）：

| 文件 | 原来 | 现在 |
|---|---|---|
| `tests/repeat.rs` | `templates_reject_date_commands_…` | `templates_reject_deadline_commands_…`，去掉设日期那一条 |
| `tests/quick_entry.rs` | `jump_start_on_a_repeating_template_is_rejected_like_when_set` | `jump_start_on_a_repeating_template_moves_its_next_occurrence` |

## 5. 测试

| 命令 | 结果 |
|---|---|
| `cargo test --no-fail-fast` | 584 通过，0 失败，4 个忽略（2 个崩溃测试的辅助进程、2 个性能基准，都是原有的） |
| clippy `-D warnings`、`fmt --check` | 通过 |
| `scripts/swift-test.sh` 两遍 | 两遍都是 0 失败。`ErrandAppTests` 447 个，其中跳过 46 个 |
| `scripts/csharp-binding-smoke.sh` | 48 / 48 |
| `scripts/app-smoke.sh` | ok |

跳过的 46 个都是要设环境变量才跑的截图探针，这次新增的是 `RepeatExceptionShotProbe`。

新测试：核心 `tests/repeat_reschedule.rs` 35 个，其中一个用随机规则（平时 300 组，另外跑过一次 6000 组）；Mac `RepeatRescheduleTests` 14 个。

**先看测试失败**：
- 核心的主要测试在实现之前写，当时编译不过；最后补的两个（已完成的期次、随机规则）是实现以后写的。
- Mac 的测试第一次运行时实现已经写好，没有经过「先失败」这一步。

所以两边都做了还原检查，逐个改坏实现再跑测试：
- **核心**：19 处改坏，全部被测试抓到。
- **Mac**：12 处改坏，抓到 11 处。没抓到的是去掉「取消」按钮上写明的 Esc：测试环境里 AppKit 认得「取消」，会自动配 Esc，行为没有变，所以测试不红。这行代码保留，因为 AppKit 只在应用语言和按钮文字一致时才这样做。

## 6. 截图

`docs/things-reference/errand-repeatexception-*.png`，浅色、深色各一张：

| 文件 | 内容 |
|---|---|
| `1-upcoming` | 计划里的期次 |
| `2-hover` | 期次上的悬停日历 |
| `3-question` | 询问框 |
| `4-exception` | 选「仅此一次」以后 |
| `5-updaterule` | 选「更新规则」以后 |

重新生成：`ERRAND_REPEATEXCEPTION_SHOTS=<目录> swift test --filter RepeatExceptionShotProbe`。

- **询问框的图不是系统弹出的样子**：它是把询问框的内容画成图，所以默认按钮不是蓝色，图标是测试程序的文件夹图标。
- **没有验证真实弹出**：弹出模态框会到前台，所以没在运行的应用里试。测试覆盖了询问框的文字、按钮、回车和 Esc，以及每种回答之后的结果，但测试里的回答是代答的。合并后请手动拖一次看看。

## 7. 没做：重复项目「提前开始」

来源只有两句：3.23 发布说明的 "as soon as you edit its to-dos, Things offers to create the next copy of the project ahead of time"，和博客的 "Create the next copy early so you can start adding, editing, or completing to-dos inside of it."

没有写提示长什么样、哪些编辑会触发，也没有写触发的那次编辑算在模板上还是新副本上。最后一点会决定用户的改动落在哪里，不适合猜。现在手动「创建下一份」能得到同样的结果。要做的话，先在真实的 Things 3.23 里看一次。

## 8. 合并

试合并 main `9fccc27`（已含 N26、N28、N29）：
- **唯一的冲突**在 `CoreTaskStore.swift`：N26 的 `itemInfo` 和这里的 `row(of:)` 加在了同一处。两个方法都保留，中间补上 `}` 和空行。
- 在临时副本里这样解决后，核心测试 590 个通过，`swift-test.sh` 0 失败。分支本身没有合并 main。

## 9. 提交

`fe9a6fc..w-n27`：

| 提交 | 内容 |
|---|---|
| `064f897` | 核心：改期次的日期、更新规则 |
| `b7c30a0` | FFI 和契约用例 |
| `5bdf01e` | 核心：撤销、重做通知「计划」 |
| `d533ba4` | Mac：询问框和所有入口 |
| `c27da09` | Mac：截图、卡片日期测试、删死代码 |
| `3cbb7a9` | 核心：补两个测试 |
| `7701940` | 文档 |
| 最后一个 | 这份报告 |

## 10. 后续：合并 main 以后 `GetInfoTests.testEscapeAndOKClose` 失败

**结论**：失败的原因是屏幕锁着，不是合并。没有改应用代码，只改了测试。

**证据**：
- 锁屏时，没有改动的 main `9fccc27` 单独跑这个测试，两次都以同样的 4 条断言失败；整轮也只有它失败。合并后的代码结果一样。
- 系统日志里屏幕在 22:43:03 锁上，系统登记的锁屏时间是 22:48:03。main 上通过是锁屏以前的事，合并 N27 的提交是 22:46:21。
- 第 8 节的试合并里也有这个测试，用的是原来的写法，当时没有锁屏标志（没有显示测试被跳过），它是通过的。
- 锁屏时前台是 `loginwindow`，探针里面板和主窗口的 `isKeyWindow` 都是 false，发给面板的 Esc 和回车没有任何反应。
- 让面板谎报自己是 key 以后，回车就能关掉它；Esc 还是不行。所以「不是 key」对回车是直接验证过的，对 Esc 是从锁屏前后的对比推出来的。

**改法**：原来的测试把真实按键发给面板，锁屏时测不了，拆成两个：

| 测试 | 测什么 | 锁屏时 |
|---|---|---|
| `testEscapeAndOKClose` | 面板收到 Esc 的处理、「好」是默认按钮（回车）、点「好」 | 照常跑 |
| `testTheKeysReachTheDialog` | 真的发 Esc 和回车 | 跳过，和其他显示测试同一个条件 |

还原检查：去掉 Esc 的处理、去掉「好」的回车、让「好」不做事，三处都让 `testEscapeAndOKClose` 变红。

**合并后的检查**：

| 命令 | 结果 |
|---|---|
| `cargo test --no-fail-fast` | 590 通过，0 失败，4 个忽略 |
| clippy、`fmt --check` | 通过 |
| `scripts/swift-test.sh` 两遍 | 两遍都是 0 失败 |
| `scripts/csharp-binding-smoke.sh` | 49 / 49 |
| `scripts/app-smoke.sh` | ok |

**因为锁屏跳过的显示测试有 12 个，解锁以后要再跑一遍**：`CardLayoutTests` 5 个、`ChecklistInteractionTests` 3 个，`NewTaskUserPathTests`、`PopoverAnchorTests`、`QuickEntryLayoutTests`、`GetInfoTests.testTheKeysReachTheDialog` 各 1 个。最后这个是新拆出来的，还没有在解锁的屏幕上跑过。其余跳过的都是截图探针。

提交：`1dcb38a` 合并 main，`79c70f3` 改测试，最后一个是这一节。
