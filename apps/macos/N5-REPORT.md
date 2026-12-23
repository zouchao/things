# N5 报告：拖动清单项和拖动任务一样

用户反馈：「关于 checklist 我发现拖动的时候没有动画呢？应该和任务一样，并且现在被拖动的那一项会变成灰色，这个是不对的」。

## Things 怎么做（先查再设计）

- 官方支持页 [Using Gestures](https://culturedcode.com/things/support/articles/2803582/) 的「Edit a checklist」：
  "Tap and hold on the grip (three horizontal lines) on the far right of a checklist item to drag it up or down."
- 配的视频 `gestures-editchecklist.mp4`（iPhone，curl 取，逐帧看过）：被拖的项**在卡片里原位**上下移动，别的项滑开让位，
  松手落下；没有变灰，也没有离开卡片的拖动图像。Mac 的文章没有更多说明。
- 截图放在 `docs/things-reference/checklist-drag-ios-poster.jpg`、`checklist-drag-ios-frames.jpg`（只供对照，不打包）。
  README 新增一节「Dragging checklist items (N5)」。

**选择：原位抬起，不用跟着指针的拖动图像。** 理由：Things 就是原位移动；清单只能在本卡片里排序，图像离开卡片没有意义；
原位移动时文字框、焦点都不动，编辑不受影响。

## 现在的行为

- 只能从 ☰ 把手开始（光标张开的手 → 按下是握住的手，和以前一样）。
- 按下：这一行「抬起」—— 不透明的卡片底色、很淡的描边和阴影，浮在别的行上面；**不改 alpha**（不再变灰）。
- 拖动：这一行跟着指针上下走（限制在清单的第一格和最后一格之间，不出卡片）；过了半格就换落点，
  出发格和落点之间的行各让开一格（0.2 秒，缓入缓出），空出落点。
- 松手（在卡片里）：被拖的行滑进空位（0.2 秒），动画结束后发**一次** `onChecklistMove` → 核心 `checklist.reorder`，一次撤销。
  拖回原位不发命令。
- Esc，或在卡片外面松手：所有行滑回原位，不发命令；Esc 之后到松开为止的拖动都不再理会。
- 只动图层的位移（`layer.transform`），清单栈的排版、卡片高度、表格行高都不变，拖动中卡片不会跳。
- 「减少动态效果」（`NSWorkspace.shared.accessibilityDisplayShouldReduceMotion`）打开时：同样的移动，没有动画，松手立刻发命令。
- L1 的保护不变：拖清单项不会拖动整行任务（`canDragRows`、`validateProposedFirstResponder` 都没改，原测试照常通过）。

## 代码（只在清单相关的三个文件里）

- `ChecklistViews.swift`：
  - `ChecklistDragLayout`：纯计算的状态机（出发格、位移、落点、每格的偏移、落下的位置），测试直接驱动。
  - `ChecklistRowView`：`dragOffset` / `setDragOffset(_:animated:)`（CABasicAnimation 0.2 秒 easeInEaseOut），`isLifted`（底色、描边、阴影、zPosition）。
- `RowBadges.swift`：`ChecklistDragHandle` 增加 `onBegin` / `onCancel`，跟踪循环也接 `keyDown`（Esc = keyCode 53）；
  事件处理拆成 `beginTracking` / `track(_:)`，没有醒着的显示器时测试也能喂事件。
- `TaskRowView.swift`：`beginChecklistDrag` / `moveChecklistDrag` / `endChecklistDrag` / `cancelChecklistDrag`，去掉了 `alphaValue = 0.6` 和旧的 `dropChecklist(_:at:)`；
  `TaskCellView.checklistReducesMotion` 可在测试里替换。
- 没有碰 TaskListView、TaskListOrganize、MainWindowController、侧边栏和本地化文件（没有新字符串）。

## 测试

先写测试、确认编译失败（API 不存在）再实现。新的 `Tests/ErrandListTests/ChecklistDragTests.swift`（9 个）：

- 状态机：出发格和落点之间的行偏移一行高，过半格才换落点，不出两头。
- 拖动中：被拖的行 `alphaValue == 1`、`isLifted`、跟着指针；中间的行 `-24`，落点以下的行 0；清单栈 frame 和表格行高不变。
- 松手：恰好一次 `onChecklistMove`，after / before 正确（往下、往上各一个）；一次撤销；偏移全部回 0。
- 有动画时：先落进空位，动画后才发命令，只发一次。
- Esc、在卡片外面松手（有 / 没有动画）：不发命令，偏移回 0。
- 拖回自己的位置：不发命令。
- 拖动中和拖动后编辑：同一个文字框一直在编辑，拖完改名照常写库。
- 把手：Esc 变成取消，之后的拖动和松开都不算；下一次拖动照常。

`ChecklistInteractionTests`（真实窗口、真实鼠标事件，`requireAwakeDisplay`）：
原有的拖动测试加上「拖动中途看一眼」：alpha 1、已抬起、最后一项上移一格；新增真实事件的 Esc 取消测试。
`ThingsRowTests.testDraggingAnItemReordersItInOneUndoStep` 改用新的 begin / end 接口。

**反向检查（改坏实现，看测试是否变红，之后还原）：**

| 改坏 | 结果 |
|---|---|
| 抬起时把 alpha 设回 0.6 | 1 个失败（「nothing turns grey」） |
| 状态机不让开中间的行 | 6 个失败 |
| 在卡片外松手也照常落下 | 4 个失败（发了命令、顺序变了） |
| 拖回原位也发命令 | 1 个失败 |
| 把手不认 Esc | 4 个失败（把手测试） |

## 运行结果

- `cd core && cargo test --no-fail-fast`：43 组全部通过（454 个），`cargo clippy --all-targets -- -D warnings` 无警告，`cargo fmt --check` 通过。
- `scripts/swift-test.sh` 连跑两次：都是 307 个测试，0 失败，27 个跳过。跳过的 26 个是截图探针（要环境变量），
  另 1 个是 `JumpStartScreenshot.testCaptureLightAndDark`（同样是截图）。这两次显示器醒着，
  **`requireAwakeDisplay` 的真实鼠标测试（ChecklistInteractionTests 3 个、CardLayoutTests）都实际跑了并通过**，没有跳过。
  （开发中间有一段时间锁屏，那时它们会跳过，所以另做了不依赖显示器的把手测试。）
- `scripts/csharp-binding-smoke.sh`：39/39 通过。
- `scripts/app-smoke.sh`：ok（临时目录、临时数据目录，没有碰 `~/Applications` 和用户数据）。

## 截图

`docs/things-reference/errand-checklistdrag-light.png`、`errand-checklistdrag-dark.png`：拖动到一半，「衣服」抬起往下走了两格多，
「充电器」「雨伞」上移让位，「护照」上面空着落点。离屏渲染：窗口用 `cacheDisplay`，清单栈用图层的 `render(in:)` 叠上去
（`cacheDisplay` 不画图层位移）。重新生成：`ERRAND_CHECKLISTDRAG_SHOTS=<dir> swift test --filter ChecklistDragShotProbe`。

## 没做 / 注意

- 拖动中指针靠近卡片上下边时不会自动滚动表格（清单项被限制在卡片里，原来也没有）。
- 没有在真实 App 里手动拖过（按要求不把窗口拉到前台）；动画的观感只靠测试和截图确认。
