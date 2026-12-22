# L1：打开的卡片里的清单，照 Things 做

分支 `w-l1`，从 main `57cde53` 开出。提交 `6ef4797`、`1cee2e9`、`ef12fa9`，加上这份报告。

## 0. Things 是怎么做的（先查，再动手）

- **参考图** `docs/things-reference/checklist-done-mac.png`（Things Mac 卡片「Renew passport」，从 `/tmp/lspec` 拷进来，只给自己对照用，不随应用发布）：
  勾掉的项只有一个灰色的 ✓，**没有圆**，文字是灰色，**没有删除线**；没勾的是蓝色圆环；每项之间一条很淡的线。
- **支持文章**：任务里给的 id `2803581` 其实是「Using Tags」。我把支持首页列出的文章，以及 2803553–2803600 这一段 id 都用 curl 查了一遍，
  没有叫「Using Checklists」的文章。讲到清单操作的是「Using Gestures」（`2803582`）：
  “Edit a checklist: Tap and hold on the grip (three horizontal lines) on the far right of a checklist item to drag it up or down.
  Tap the circle in front to complete it.”
  也就是说，要按住**最右边的把手（三条横线）**才能拖。文字是用来编辑的，按在文字上不会拖动。
  这篇写的是触屏手势，Mac 版用的也是同一个把手（参考图里没有悬停状态）。
  快捷键文章（`2785159`）里 ⇧⌘C 是在打开的任务里新建清单，这个我们已经有了。
- 结论：只用把手拖动排序（Daybook 本来就这样设计）；按在文字上是编辑，按在空隙上什么也不做。不管按在哪里，都不能把整个任务拖走。

## 1. 拖清单项会把整个任务拖走

**原因**（先写探针在真实窗口里量出来）：`NSTableView` 的 `hitTest` 在单元格里总是返回表格自己，
按下时再问 `validateProposedFirstResponder` 要不要把这一下交给点到的子视图。把手是 `NSImageView`，文字框不是第一响应者，
表格就自己处理了这次按下，开始拖动整行（`draggingSession willBeginAt` 被调用，把手的 `onDrop` 从来没触发）。按在清单文字上也一样。

**修复**（`TaskListView.swift` 里的 `TaskTableView`，改动很小，只在这个文件里）：
- `validateProposedFirstResponder`：点到的视图在清单行（`ChecklistRowView`）里，就把按下交给它。
- `canDragRows(with:at:)`：从清单行里开始的拖动，不拖整行（双保险）。别的行、卡片的标题照常能拖。
- `ChecklistRowView.mouseDown` 留空：复选框、文字、把手之间的空隙也算这一行，按下不做什么。
- `ChecklistDragHandle.acceptsFirstMouse = true`：窗口不在前台时，按住把手也能直接拖。

**测试**（`ChecklistInteractionTests`，真实窗口 + 真实鼠标事件，不把窗口带到前台）：
- 把手、复选框、文字、空隙上的按下都交给清单行，不留给表格；
- 拖第一项的把手到最后一项的下半部分：顺序变成 鞋 / 充电器 / 衣服，只有一个撤销步骤 `checklist.reorder`，
  任务在列表里的位置不变，表格没有开始拖动；
- 在清单文字上按下再拖：不开始拖动整行；
- `canDragRows`：清单行的左、中、右都拒绝，别的行照常允许。

**撤改检查**：撤掉上面四处修复，这 4 条都红，红的原因和用户报告的一样（`draggingForTesting == true`，清单顺序没变）；恢复后都绿。
注意：只撤掉表格那两个覆盖、留着 `acceptsFirstMouse` 时，「拖把手」这条在测试窗口里也能过（测试窗口不是 key 窗口，
`acceptsFirstMouse` 让把手先拿到这一下）。表格修复本身由 validate 和 canDragRows 这两条守着。

**测试里踩到的坑**：拖动的事件是先 `postEvent` 排进队列，再由把手的跟踪循环取走。前一条测试在文字框上的拖动没被取完，
剩下的松开事件会被下一条测试的把手取到，在错误的位置放下（单独跑能过，整组跑就挂）。现在每次拖动前后都清空队列里的鼠标事件，连跑 3 次都稳定。

## 2. 勾掉的项照参考图

- `ChecklistCheckbox`：没勾的照旧是 1.5pt 强调色圆环；勾上只画一个 ✓，颜色是 `Theme.textCompleted`，**不画圆、不填充**。
  原来的 `drawCircle(in:on:color:)` 只剩画圆环这一种用法，改名成 `drawRing(in:color:)`，删掉了实心圆的分支。
- 文字：完成色、**没有删除线**（Things 的图上没有）。原来的 `checklistText(_:)` 带删除线，已经删掉。
- 浅色和深色都看过，截图在 `docs/things-reference/daybook-checklist-done-light.png` / `-dark.png`（五项，前两项勾掉，和参考图一样）。
- 测试：`ChecklistDesignTests.testOpenIsAnAccentRingAndDoneIsAGreyCheckWithoutACircleInLightAndDark`，按像素检查：
  勾上时圆环的上下沿和圆内都是透明的，勾的颜色是浅色 / 深色下的完成色。`testTheCheckboxFollowsAnAppearanceChange` 改成看圆环。
  原来的「勾掉的项有删除线」那条测试已经删掉，由 `testADoneItemIsGreyWithoutStrikethroughAndAnOpenItemUsesTheTextColour` 替代。

## 3. 编辑勾掉的项之后文字变黑

**原因**：完成色只放在 `attributedStringValue` 里，输入框的 `textColor` 一直是 `Theme.fg`。点进去编辑时，字段编辑器按 `textColor` 显示；
离开时 AppKit 把编辑结果写回成普通字符串，也按 `textColor` 画，于是就变成黑色。如果标题没改，配置时又因为
「正在编辑就不覆盖」而跳过，所以离开后会一直是黑的（删除线也一起没了）。

**修复**（`TaskRowView.swift` 里的 `styleChecklistItem`）：颜色放在输入框的 `textColor` 上；正在编辑时同时设置字段编辑器的
`textColor` 和 `typingAttributes`（编辑中勾选或取消勾选，颜色马上跟着变），不在编辑时写回标题。

**测试**：`testEditingADoneItemKeepsItGreyWhileEditingAfterLeavingAfterUndoAndAfterReopening`：编辑中是灰的，新输入的字也是灰的；
离开后（改了名、入了库）还是灰的，也没有删除线；没改直接离开也是灰的；撤销以后、收起再打开卡片以后都是灰的；没勾的项不是灰的。
`testTickingAnItemWhileEditingItTurnsTheEditorGreyAndUntickingTurnsItBack` 测编辑中勾选和取消勾选。
撤掉修复后这 3 条（再加上第 2 节那条像素测试）都红，恢复后都绿。

## 4. 验证

| 检查 | 结果 |
|---|---|
| `cd core && cargo test --no-fail-fast` | 全部通过（0 失败） |
| `cargo clippy --all-targets -- -D warnings` | 通过 |
| `cargo fmt --check` | 通过 |
| `scripts/swift-test.sh`，连跑两次 | 两次都是 793 条：773 通过、0 失败（XCTest 计时最长的包 22.7 s / 22.5 s）。跳过 20 条，全是要设环境变量才跑的截图探针；**没有跳过任何需要屏幕的测试** |
| `scripts/csharp-binding-smoke.sh` | 38/38 通过 |
| `scripts/app-smoke.sh` | ok |

截图用的是 `ChecklistShotProbe`（`DAYBOOK_CHECKLIST_SHOTS=<目录>`），窗口用 `orderFront` 打开，不激活应用。
我没有动 `~/Applications/Daybook.app` 和用户数据目录。

## 5. 改了哪些共享文件

- `TaskListView.swift`：只在 `TaskTableView` 里加了两个覆盖和一个私有的辅助方法（19 行）。
- `TaskRowView.swift`：只改了清单的样式函数。
- 没有改 MainWindowController、ListIcons、SidebarViews、核心和本地化 json（这次没有新增文案）。

## 6. 没做的 / 留意

- 按在清单文字上不会拖动，照 Things 只用把手拖。
- 拖动时只有被拖的那一行变淡，没有插入位置的指示线（和之前一样，这次没要求）。
- 任务行本身（不是清单项）完成后照旧有删除线，§5.1 是这样规定的，不在这次的范围里。
