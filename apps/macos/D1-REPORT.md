# D1：卡片清单按 Things 3 重做

分支 `w-d1-checklist`，从 main `0ae811a` 开出，中途合并了 main `c526dfc`（NotesScrollView，已保留）。
提交范围：`0ae811a..e016623`（没有推送，也没有合进 main）。

## 改了什么

### 1. 圆形清单复选框（`Sources/DaybookList/ChecklistViews.swift`，新文件）
- `ChecklistCheckbox`：自己画的 NSButton 子类。没勾时是 14pt 的圆，1.5pt 强调色描边；勾上时是实心强调色圆，里面一个白色的勾。
- 热区是整个 24×24 按钮（WCAG 2.5.8）。点击只发 action，状态由数据决定，不会自己翻转。
- 无障碍：角色是 checkbox，值为 0 或 1，标签是清单项标题。值变化时发 valueChanged 通知。
- 颜色在 `draw` 里取 `Theme.accent`，每次按当时的外观解析，不存 cgColor。外观变化时会重画。
- 勾掉的项：文字用 `Theme.textCompleted` 并加删除线。

### 2. 对齐
- `ChecklistRowView` 是一行清单：左边 24pt 一栏放复选框，右边是输入框，输入框按自己的 `alignmentRectInsets` 修正位置。
- 清单栈的左边按备注框左边 + 备注文字的内边距（textContainerInset + lineFragmentPadding）再减去复选框那一栏来定。所以清单文字、新建那一格的「清单项」和备注文字的 x 完全相同。
- 新建那一格左边画一个空心圆（controlBorder 45%），和上面各项的圆在一条竖线上。
- 备注的 `lineFragmentPadding` 改成 0，备注文字和标题文字也左对齐了，和 Things 一样。

### 3. 分隔线
每项下面一条 1 像素的线，颜色是 `Theme.line` 的 70% 透明度。线从文字起点画到右边缘，复选框那一栏下面不画，新建那一格下面也不画。

### 4. 行高
- `TaskListModel.checklistRowHeight` 从 22 改成 24（放得下 24×24 的热区）。
- **协调者追加的要求（备注随内容变高）**：备注框不再占满标题和清单之间的空间。
  - 空备注是一行（灰色的「备注」）。N 行字就是 N 行高，最多 8 行，超过就在框里滚动。
  - `TaskCellView.notesHeight(for:cellWidth:)` 按卡片里实际的文字宽度排版测量。结果存在 `TaskListModel.expandedNotesHeight`。
  - 重新测量的时机：展开的行变了（就在 `reloadCardChecklist` 里，所有改动展开行的地方都会走到）、备注里每次输入、表格列宽变化。每次只改展开那一行的高度，不重建单元格，光标不会跳。
  - `expandedHeight` 从 140 改成 85，即标题 + 一行备注 + 底部一行（没有清单时）。底部一行的芯片固定 18pt 高。清单不显示时各行都藏起来，不占高度。
- **合并 main 的 NotesScrollView**：保留了它，每次布局时文本视图和滚动框一样宽。

### 5. 顺带修的问题（截图时发现）
卡片背景以前是在配置时设一次 `layer.backgroundColor = Theme.bg.cgColor`，按当时的外观固定下来。系统是深色、窗口是浅色时，卡片是黑的。现在卡片改用 `ThemedBackgroundView`。

### 6. 保持的行为
- 点圆形复选框会勾选，模板的勾选由核心拒绝，界面通过 `onError` 显示错误（有测试）。
- 回车改名；失焦时提交，但标题没变就不写库（以前 Tab 经过每一项都会写一次库、进一次撤销栈）；标题为空就删除。
- 粘贴列表变成多项、一个撤销步骤：沿用原来的逻辑，原有测试通过。
- Tab 顺序：标题 → 备注 → 清单各项 → 新建那一格 → 芯片 → 图标 → 移动。现在清单输入框里按 Tab / ⇧Tab 也按 `cardTabOrder` 走（有测试）。

## 测试
- 新增 `Tests/DaybookListTests/ChecklistDesignTests.swift`（13 个）：
  - 备注、各项、新建那一格的文字 x 相等，误差 0.5pt 以内，用渲染出的第一列墨迹来量。
  - 复选框在文字左边，热区至少 24×24，和文字垂直居中对齐；新建那一格的圆和各项的圆对齐。
  - 无障碍的角色、值、标签。
  - 删除线和完成色。
  - 浅色和深色下都检查像素：没勾时是强调色圆环、中间空心；勾上时是实心圆加白勾；切换外观后颜色跟着变。
  - 卡片背景跟着外观变。
  - 分隔线的位置、1 像素、颜色，并且真的画出来了。
  - 行高等于 `checklistRowHeight`。
  - Tab 顺序；回车改名 / 失焦没改不写库 / 清空删除；点击勾选；模板拒绝勾选并显示错误。
- 新增 `Tests/DaybookListTests/NotesHeightTests.swift`（6 个）：
  - 一行备注时备注框约一行高，清单紧跟在下面。
  - 空备注是一行占位。
  - 再输入 3 行，行高正好增加 3 行。
  - 超过 8 行就不再变高，改为滚动。
  - 窄窗口折成更多行；改变列宽后卡片重新排版。
  - 卡片正好装下内容。
- 回退检查（把改动临时撤回或做小破坏，看测试会不会失败）：对齐偏移、输入框修正、填充圆、白勾、删除线、分隔线（不画 / 从 0 开始画）、失焦不写库、固定备注高度、输入不重算、列宽不重算，每一处都有测试失败。还原后全绿。
- `scripts/build-xcframework.sh && cd apps/macos && swift test`：8 个套件中 7 个通过，CardLayoutTests 在亮屏下真的跑了，没有跳过。
  - **DaybookListTests 里有 1 个已有的失败**：`StoreListControllerTests.testTypingPauseSavesOnceAndLaterSwitchDoesNotResave`（20ms 去抖后等 120ms）。
  - 我在 main `0ae811a` 的干净工作树上跑整个 DaybookListTests，同样失败。单独跑它、或和任何一个别的测试文件一起跑，都通过。
  - 所以这不是这个分支引入的，是已有的计时 / 测试顺序问题，我没有改它，见“未完成”。
- `scripts/app-smoke.sh`：通过（app smoke: ok）。

## 截图
`docs/things-reference/daybook-checklist-light.png`、`daybook-checklist-dark.png`：真实窗口，展开的卡片有 3 项清单，其中一项已勾，用 `screencapture -l <windowNumber>` 截取。
探针在 `Tests/DaybookAppTests/ChecklistShotProbe.swift`，只在设置了 `DAYBOOK_CHECKLIST_SHOTS=<目录>` 时运行，平时跳过。

## 未完成
1. 悬停时右端的拖动把手 ☰（任务里是可选项），没有做。核心已经有 `checklist.reorder`（`moveChecklist`），接上去就可以。
2. `testTypingPauseSavesOnceAndLaterSwitchDoesNotResave` 在整组运行时偶发失败，main 上也一样，需要单独排查（看起来是 `Task.sleep` 的计时被前面的测试拖慢了）。
3. 备注超过 8 行后在框里滚动，但还没有测“光标移到第 9 行以后时自动滚到可见”，这是 NSTextView 的默认行为，没有专门测试。
4. 我没有改 `DatePicker.swift`，没有碰 `~/Applications/Daybook.app`，也没有碰用户的数据。
