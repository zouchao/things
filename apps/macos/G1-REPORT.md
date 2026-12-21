# G1：像 Things 3 一样在新建条目里打字（输入法组字、回车、Esc、空白新建）

分支 `w-g1-input`，从 main `121c3e3` 开出。提交范围：`121c3e3..HEAD`（没有推送，也没有合进 main）。

## 用户报告
用系统拼音输入法新建条目时：
1. 拼音打到一半，框里变成了英文字母；
2. 回车有时不提交，Esc 不取消；
3. 什么都没输入时，按 ⌫ 或回车不会取消这条空白新建。

## 根因（已核实）
- 真实的拼音输入法每敲一个字母，文本视图都会发出文字变化通知。`TaskCellView.controlTextDidChange` / `textDidChange` 把带着未上屏拼音的 `stringValue`（"mai"）交给控制器：写进草稿，并安排 300ms 后保存。
  - 核实过：测试里直接调 `setMarkedText` 不会发这个通知，只有补上 `didChangeText()`（真实按键会走这一步）才能复现。所以测试里的 `compose` 照真实输入法补发了一次。
- 300ms 到了，`commitDraft` 把 "mai" 当成标题入库。变更通知随后触发 `refresh()` → `reloadPreservingScroll()`，正在组字的单元格被重建、草稿写回输入框。组字被打断，字母原样上屏。
- 回车 / Esc「不生效」：组字被打断以后，"mai" 已经是正式文字、而且已经入库，这条新建已经不是空白的了。回车只会收起卡片，留下一条 "mai"；空白新建「取消不掉」也是这个原因。没有组字时，回车 / Esc 本来就能丢掉空白新建（新加的测试在修改前也通过）。
- ⌫：空标题里的 ⌫ 原来什么也不做。

## 改了什么
### 1. 组字不算输入（`TaskRowView.swift`、`TaskListView.swift`）
- `controlTextDidChange`：标题的字段编辑器 `hasMarkedText()` 时直接返回，不进草稿、不安排保存。选字上屏后（`insertText`）还会来一次变化通知，那时才交给控制器。
- `textDidChange`：备注同样处理。
- `storeDidChange`：卡片里正在组字（`isComposingInCard`）时不重载，只记下 `reloadDeferred`。`commitDraft()` 结束时补上这次重载。上屏后的停输保存、回车收起、切列表都会走 `commitDraft`。`refresh()` 自己会清掉这个标记。
- 新任务第一次入库时，如果单元格没有被重建（重载推迟了，或者通知晚到），它还带着占位 ID `new:N`，下一个上屏的字会被 `guard model.draft?.id == id` 当成别的行丢掉。现在 `submit` 入库后把正在编辑的单元格的 `rowID` 换成真实 ID（`rowID` 从 `private(set)` 改成可写）。这个问题是写「上屏后马上接着拼下一个词」的测试时发现的。

### 2. 回车 / Esc / ⌫
- 回车、Esc：原有逻辑不变（`cardDidRequestClose` → `collapseCard`，空白新建由 `model.collapse()` 丢掉，`droppedRow` 同步删掉表格行）。组字期间的回车 / Esc 仍然交给输入法（`doCommandBy` 里原有的 `hasMarkedText` 判断）。
- ⌫：还没入库的新建（`new:` 占位 ID）在标题、备注都为空时按 ⌫，收起卡片，这一条消失。已有条目的空标题里按 ⌫ 什么都不做。删掉最后一个字的那次 ⌫ 照常删字，不关卡片。

### 保持不变
字段编辑器的代理仍然是输入框（测试里每次都断言）；保存后光标还原（`2a7196a`）；`droppedRow` 表格同步（`002f27d`）；卡片高度等于行高。没有动标签编辑器、分组标题、核心视图的代码（G2 负责）。

## 测试（先写测试，修改前会失败）
`Tests/DaybookListTests/ImeTypingTests.swift`（16 个，真实窗口，经字段编辑器 `setMarkedText` / `insertText` / `doCommand(by:)`）：
- (a) 组 "mai"，等过自动保存的时间：没有入库，还是同一个字段编辑器，"mai" 仍是组合文字；上屏「买」后入库「买」。
- (a′) 先上屏「买」并保存，再组 "niu"：数据源里没有拼音，仍在组字。
- 上屏「买」后马上组 "niu"，停输保存在组字期间到时：存的是「买」，组字不被打断；上屏「牛」后存「买牛」（这条测出了占位 ID 的问题）。
- (b) 组字期间别处新建了一条（变更通知同步到达）：字段编辑器没换，文字和组合范围不变，没有入库。上屏后补上重载，别处新建的那条出现，表格行数等于模型行数。
- 完整路径：组字 → 停顿 → 上屏 → 回车：存「买」并收起，没有 "mai"。
- 组字期间的回车、Esc 不收起卡片。
- (c) 空白新建按回车：这一行消失，没有入库，表格行数等于模型行数。组字后撤掉组合文字再按回车 / Esc：同样消失。
- 有内容的新建按回车：保存并收起。
- (d) 空白新建按 Esc：消失；有内容的按 Esc：收起，打过的字保留。
- (e) 空白新建按 ⌫：消失；删最后一个字的 ⌫ 不关卡片；已有条目的空标题按 ⌫ 不删、不关。
- 备注里组字同样不保存，上屏后才保存。

`Tests/DaybookAppTests/EmptyNewTaskKeyTests.swift`（3 个）：在整个主窗口里发真实按键事件（`window.sendEvent`，回车 36 / Esc 53 / ⌫ 51），确认空白新建消失、没有入库、表格行数等于模型行数。

### 撤回检查（逐项撤掉修改，再跑测试）
| 撤掉 | 失败的测试 |
|---|---|
| 标题的 `hasMarkedText` 判断 | 11 个，包括 (a)、(a′)、(b)、上屏后接着组字、组字后回车 / Esc |
| 备注的 `hasMarkedText` 判断 | 备注组字 |
| 组字期间推迟重载 | 9 个，包括 (b)、上屏后接着组字 |
| ⌫ 丢掉空白新建 | (e) 和 App 层的 ⌫ |
| 入库后更新单元格 ID | 上屏后接着组字 |

App 层的回车 / Esc 测试和「空白新建直接按回车 / Esc」在修改前就通过：这两条本来就能用，用户遇到的情况是组字被打断以后的连锁结果，由「组字后撤掉再回车 / Esc」覆盖。

## 验证
- `scripts/build-xcframework.sh && cd apps/macos && swift test`：连跑两次，8 个测试包都通过（Sidebar 19、QuickFind 16、Platform 93、List 172、Core 2、CoreStore 67、Commands 41、App 134）。跳过的 6 个都是要设环境变量才跑的截图探针。屏幕没锁，依赖显示器的测试（新建用户路径、卡片布局、弹窗锚点）都实际跑了。
- `scripts/app-smoke.sh`：`app smoke: ok`。
- 没有碰 `~/Applications/Daybook.app`，也没有碰用户数据。

## 还没做 / 说明
- 测试里的输入法是用 `setMarkedText` + `didChangeText()` 模拟的，没有在真实系统拼音输入法下手动试过（需要人在屏幕前打字）。建议合并前用户亲自打一遍「maini → 买你 → 回车」。
