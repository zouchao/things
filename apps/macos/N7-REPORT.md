# N7 报告：「今晚」分隔栏不再比最后一个任务先消失

分支 `w-n7`，从 main `1d50ff4` 开出。提交范围 `1d50ff4..` 本报告的提交，没有推送，也没有合进 main。

| 提交 | 内容 |
|---|---|
| `4398024` | 测试先行：`LeavingSectionTests`（10 个），外加测试钩子 `onLeaveRemovalForTesting`（表格一次删了哪几行、有没有动画） |
| `0808222` | 修复：`TaskListModel.restoreLeaving` / `finishLeaving` 把空了的分组标题留在离开的行上面，再一起走 |
| `723c980` | `EveningLeaveShotProbe` 和 `docs/things-reference/errand-eveningleave-{light,dark}.png` |
| 本报告 | `apps/macos/N7-REPORT.md` |

## 原因（核实了协调者的判断）

- L4 把勾上的行在原位留 `logDelay`（1 秒），然后淡出、收起。
- 勾上后核心马上写入，重查的结果里已经没有这一行。如果它是分组里最后一项，这个分组就空了，核心也不再给这个分组的标题：
  - 今天：没有今晚的行，就没有 `Evening` 分组（`views.rs` 的 `if !evening.is_empty()`）；
  - 分组的今天：同样没有空的领域、项目组；
  - 计划：没有空的日子；
  - 随时、某天：`groups.retain(|_, rows| !rows.is_empty())`。
- 原来的 `restoreLeaving` 只把任务行放回去，放在「上一行还在的那一行」后面。结果这一秒里，它排在今天普通组的末尾，上面没有标题，标题当场就没了。这正是用户看到的情况。
- 项目里的分组标题（heading）不受影响：`headings_of` 每个未归档的标题都给，空的也给，所以标题一直在重查结果里。
- 日志也不受影响：日志里点复选框是重开，不走离开的等待；只有关闭一行时才 `beginLeaving`。

## Things 的做法

- 支持文章 4001304「Today, Upcoming, Anytime, Someday」，2026-12-23 用 curl 读了全文。README 里的参考图和已有截图（`list-today.jpg`、`today-grouped-mac.png`）也看了。
- 文章里没有写勾上最后一项时分组怎么走。图片都是静止的，也看不出来。
- 任务单描述了 Things 的表现：空出来的分组和它的最后一项一起走。我照这个做：标题一直留在行上面，到时间和行在同一个淡出、收起里一起走。

## 改动（只在列表层，核心的查询不动）

- `restoreLeaving`：
  - 对每个核心不再给的离开行，在它勾上前的位置往上找。先跳过同组的行，找到这一组的标题。
  - 这个标题核心不给了，就留着；它再上面紧挨着的、核心也不给的标题也留着。分组的今天里，就是「今晚」加上今晚的项目组标题。
  - 然后按勾上前的顺序把标题和行放回去：标题在前，行接在后面。
- `finishLeaving`：留着的标题和离开的行一起删，返回的是同一组下标。所以表格是一次 `removeRows(.effectFade + .slideUp)`，不重载。
- 原有规则照旧：
  - 再勾一行：重新计时，几行一起走；
  - 重开的行留下：核心又给了这一组的标题，标题就不再算留着的，以后一直在；
  - 等的时候别的修改引起重查：标题和行照旧留在原处；
  - 切换列表：立刻结束；
  - 「减弱动态效果」：到时间一次全部拿掉，不做动画。
- 分组里还有别的行时，核心照常给标题，什么都不用留。
- 没有改 Localization、README、侧边栏和核心，和 N6 / N8 不冲突。N8 要改的 `placeLaterToggle` 和分组标题样式，这次都没动。

## 测试（`apps/macos/Tests/ErrandListTests/LeavingSectionTests.swift`）

| 测试 | 内容 |
|---|---|
| `testTheLastEveningToDoTakesTheEveningHeaderWithIt` | 今天，今晚只有一项：等的时候「今晚」标题紧挨在它上面；之后两行都没了；一次动画删除，下标是 [标题, 行]，不是重载 |
| `testTheLastToDoOfAGroupedTodayProjectTakesItsHeader` | 分组的今天，项目组的最后一项 |
| `testTheLastGroupedEveningToDoTakesBothEveningHeaders` | 分组的今天，今晚只有一个项目组：「今晚」和项目组的标题都留着，三行一起走 |
| `testTheLastToDoOfAnUpcomingDayTakesTheDayHeader` | 计划里某一天的最后一项 |
| `testTheLastToDoOfAnAnytimeGroupTakesTheGroupHeader` | 随时里项目组的最后一项 |
| `testTwoOfThreeEveningToDosKeepTheHeaderThroughout` | 今晚三项勾掉两项，标题一直在 |
| `testTickingAllEveningToDosOneAfterAnotherLeavesTogether` | 先后勾掉今晚的两项：从最后一项起计时，标题和两行在同一次删除里走 |
| `testReopeningDuringTheWaitKeepsTheRowAndTheHeader` | 等的时候重开：行和标题都留下，过了时间也不走 |
| `testOtherChangesDuringTheWaitKeepTheHeader` | 等的时候别的行改名引起重查，标题照旧在 |
| `testReduceMotionRemovesHeaderAndRowAtOnce` | 减弱动态效果：两行一起拿掉，没有动画 |

**反向验证**：把 `TaskListModel.swift` 换回 main 的版本再跑。上表中 8 个失败，其中最直接的就是「标题留在上面」和「同一次删除」这两项。剩下 2 个（三项勾掉两项、重开）是守住原有规则的，修复前后都通过，本来就该这样。之后把修复换回来。

## 检查

- `cd core && cargo test --no-fail-fast`：全部通过；`cargo clippy --all-targets -- -D warnings` 没有警告；`cargo fmt --check` 通过。
- `scripts/swift-test.sh` 跑了两次，两次都是 345 个测试、0 失败。跳过的 30 个都是截图探针（没有设环境变量就不跑，含这次新加的 `EveningLeaveShotProbe`），没有跳过的显示测试。
- `scripts/csharp-binding-smoke.sh`：41/41 通过。
- `scripts/app-smoke.sh`：ok（临时副本、临时数据目录，`open -n -g`）。

## 截图

`docs/things-reference/errand-eveningleave-light.png`、`errand-eveningleave-dark.png`：今天，「今晚」下唯一的一项「给妈妈打电话」刚勾上、正在等，「今晚」标题还在它上面。截图用 `cacheDisplay` 画，窗口没有放到前面。
这次没有拿到新的 Things 参考图，所以没有往 `docs/things-reference/` 拷参考图。
