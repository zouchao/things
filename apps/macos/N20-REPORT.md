# N20 报告：Quick Entry 的按键和 Things 一样

分支 `w-n20`，从 main `b62ffc9` 开出。提交范围 `b62ffc9..` 本报告的提交，没有推送，也没有合进 main。

| 提交 | 内容 |
|---|---|
| `aa3424b` | ⌘回车保存并关闭；Esc、「取消」关掉并丢弃；开着时再按快捷键保存并关闭；⇧⌘M 打开移动菜单；去掉草稿保留和「丢弃」按钮、它们的文案和测试 |
| `577e2a8` | 选择器开着时 Esc 只关选择器（测试）；截图固定 2x 重拍（底栏没有「丢弃」了）；README、ui-design 写明 Things 的按键 |
| 本报告 | `apps/macos/N20-REPORT.md` |

## Things 怎么做（2026-12-24 用 curl 取：支持文章 2249437、2785159，Mac 发布说明 culturedcode.com/things/releasenotes/）

| 按键 | Things 的原文 | 结论 |
|---|---|---|
| ⌘Return | 2249437：「Use ⌘ Cmd Return in Quick Entry to close the pop-over and save your input」；2785159：「Save and close item ⌘Return」；发布说明「Restored support for Cmd+Return in Quick Entry」「Fixed a small issue where Cmd+Return would not always close an expanded to-do (or Quick Entry)」 | 保存并**关闭** |
| Esc | 2249437：「In the main app, the Esc key collapses open to-dos and saves changes. In Quick Entry, it dismisses the pop-over and discards what you've entered.」 | 关掉并**丢弃**；文章没写要先问，所以不问 |
| Esc（选择器开着） | 发布说明「Fixed an issue where the Quick Entry window would be dismissed … if you hit the Esc key while a popover menu was still visible」 | 只关选择器 |
| 回车（标题里） | 文章里没有「回车进备注」这种键。发布说明「Fixed a bug where pressing Return in the tags and notes field was saving the to-do instead of creating a new line」（所以备注里回车是换行，标题里回车是保存）；「When using the Japanese Kotoeri input method, pressing return in the Quick Entry dialog no longer dismisses the dialog」（所以回车本来就会存好并关掉，组字时除外） | 标题里回车保存并关闭（不变） |
| ⌘S、⇧⌘T、⇧⌘C、⇧⌘D、⇧⌘M | 2249437：「All the shortcuts you are already familiar with from the main app also work in the Quick Entry window」；老发布说明「Keyboard shortcuts from the "Move To" menu can also be used in the Quick Entry dialog」；2785159 里 ⇧⌘M 是「Move item to another list」 | 和主窗口同一组键 |
| 开着时再按快捷键 | 发布说明「Bug fix: Quick Entry dialog was not saving an entered to-do when invoking the Quick Entry dialog again」「if Quick Entry was dismissed via hotkey while a popover menu was open …」 | 再按一次会关掉面板，并且**保存** |
| 点外面 | 文章和发布说明都没写点外面会关掉 | 不改：浮动面板留着 |

## 做了什么

现在的规则（`QuickAddState`、`QuickAddPanel`）：

- **回车**（标题里）、**⌘回车**（标题、备注、清单项里都行）、**「保存」**：保存并关闭，走同一条路。⌘回车不再是「保存并继续」，`keepOpen`、`clearForNext` 一起删掉了。
- **Esc**（标题、备注、清单项、日期行按钮上都行）和 **「取消」**：关掉并丢弃标题、备注、撤回的识别、When、提醒、截止日、标签、清单，不问。面板里的字和设的值行跟着清空，下次打开是空的。保存失败以后按 Esc 也是丢弃。
- **开着时再按全局快捷键**（⌃Space 或自动填充的 ⌃⌥Space）：和回车一样保存并关闭。空的就直接关掉；只设了字段、没写标题时留着，提示「写个标题再保存」。原来这时只是重新聚焦（`.refocus`），已删掉。
- **⇧⌘M**：打开目标按钮的移动菜单，和点「收件箱」按钮一样（键从 `MacKeymap` 里的 `todo.move` 查）。⌘S、⇧⌘T、⇧⌘C、⇧⌘D 不变。
- **选择器开着时按 Esc**：选择器是自己的 key 面板（`AnchoredPanel`），Esc 只关它，Quick Entry 和写的东西都还在。这本来就是这样，这次补了测试。
- **自动填充**：每次都用读到的内容。原来「已有草稿就不覆盖」的规则已经没有对象了，所以去掉。
- **去掉的东西**：草稿保留（「草稿已保留」/ “Draft kept”）、底栏的小「丢弃」按钮、`discard()`、`discardDraft()`、`canDiscard`、`refreshDiscard`；文案 `quick_add.discard`、`quick_add.discard_button`、`quick_add.draft_kept`（中英文都删了，`unused-l10n-keys.py --check` 干净）。底栏只剩目标、取消、保存，和 Things 一样。
- `docs/ui-design.md` §5.5 和 UX04 改成新规则（原来写的是「Esc 保留草稿」「⌘回车保存并继续」）。
- 焦点：没碰 `orderFront`、`activate`、`makeKey` 这些地方。面板还是原来那个非激活浮动面板，关掉时照旧 `orderOut`，主窗口不会被拉到前台。

## 测试

先改测试、看着失败，再实现；最后在提交好的代码上一处一处改回旧行为（revert-check），每次都用 `git checkout` 恢复。

- 状态机 `QuickAddStateTests`：Esc 丢弃（含撤回的识别）；保存失败后 Esc 也丢弃；开着时再按快捷键：有标题就保存并关闭、空的关掉、只有字段时要标题，opening 阶段也算；自动填充每次都用读到的内容；字段也被 Esc 丢掉。
- 面板 `QuickAddPanelControllerTests`：⌘回车保存并关闭，下次是空的；UX04 Esc 关掉、不建、下次是空的，截止日那一行也没了；再按快捷键保存并关闭；底栏只有「取消」「保存」。
- 真实字段编辑器 `QuickAddFieldEditorTests`：Esc 经字段编辑器丢弃；⌘回车经面板 `performKeyEquivalent` 保存并关闭；备注里、清单项里 ⌘回车保存并关闭；清单项上 Esc（落到窗口的 `cancelOperation`）丢弃；备注里 Esc 丢弃；⇧⌘M 打开目标菜单并挂在目标按钮上；⌘回车之后再打开、Esc 照样关掉。
- 版式 `QuickEntryLayoutTests`：「取消」丢弃标题和字段、「保存」交出全部字段；快捷键测试里加了 ⇧⌘M。
- 应用层：`AppKeyRoutingTests`（主窗口开着、焦点在列表上，按 Esc 关掉 Quick Entry 并丢弃）；`QuickEntryFieldsTests.testEscapeInAnOpenPickerOnlyClosesThePicker`。

revert-check 的结果：

| 改回 | 失败的测试 |
|---|---|
| Esc 不清草稿 | Esc 的 5 个测试（状态机、字段编辑器、备注、清单项、应用层按键路由） |
| ⌘回车什么都不做 | ⌘回车的 4 个测试 |
| 再按快捷键只重新聚焦 | 状态机 2 个、面板 1 个 |
| 去掉 ⇧⌘M | 字段编辑器、版式各 1 个 |
| 隐藏时不清面板上的字 | 3 个（Esc 后标题、备注还显示着） |
| 「取消」只隐藏不丢弃 | 版式、清单项 Esc 各 1 个 |
| 去掉 ⌘S | 版式 1 个 |
| Esc 在选择器里也传给 Quick Entry | `testEscapeInAnOpenPickerOnlyClosesThePicker` |
| 自动填充「有草稿就不覆盖」 | **没有测试失败**：面板一关草稿就清空，这一行改不改效果一样，是等价变更，不用测 |

## 跑了什么

- `cd core && cargo test --no-fail-fast`：548 个通过，0 失败。`cargo clippy --workspace --all-targets -- -D warnings` 干净，`cargo fmt --check` 干净（核心这次没改）。
- `scripts/swift-test.sh` 跑了两次，都在最后一个代码提交上：每次 1066 个测试，0 失败，跳过 51 个。其中 41 个是截图探针（没设环境变量就跳过）。另外 10 个是**需要亮着、没锁的屏幕的显示测试**，这台机器上跳过了，和 N19 报告里那 10 个相同，和本任务无关：
  - `CardLayoutTests`：`testACardWithTagsIsAsTallAsItsRowAndShowsThePills`、`testAnExpandedCardIsExactlyAsTallAsItsRow`、`testExpandCollapseAndExpandAgainKeepCellsTheSizeOfTheirRows`、`testTheCardsTitleNotesAndChecklistAreInsideTheVisibleRow`、`testWhileEditingTagsInTheCardTheCellStaysAsTallAsItsRow`
  - `ChecklistInteractionTests`：`testDraggingTheHandleReordersTheChecklistAndNeverStartsARowDrag`、`testEscapeDuringARealDragPutsTheItemBackWithoutACommand`、`testTheTableRefusesARowDragThatStartsInsideTheChecklist`
  - `NewTaskUserPathTests.testNewTasksEndedBySidebarClickOrReturnKeepTheirCellsFullHeight`
  - `PopoverAnchorTests.testOnScreenTheDatePanelTouchesTheSelectedRow`
- `scripts/csharp-binding-smoke.sh`：47 个通过。
- `scripts/app-smoke.sh`：`app smoke: ok`（只用临时数据目录，后台启动）。
- `scripts/unused-l10n-keys.py --check`：干净。

## 截图

`docs/things-reference/errand-quickentry-{empty,filled}-{light,dark}.png` 重拍了，因为 filled 那张底栏原来有「丢弃」，现在只有目标、取消、保存。探针原来跟着当时屏幕的像素密度走，这台机器这次拍出来是 1x，所以改成固定 2x，和 N19 的图一样大（1120 宽）。用 `ERRAND_QUICKENTRY_SHOTS=<目录> swift test --filter QuickEntryShotProbe` 生成。这次没有新的 Things 参考图要拷，用的是已有的 `quick-entry-mac-user.png`。

## 没做的、要说明的

- **点外面**：Things 的文章和发布说明里查不到点外面会关掉，所以没改，面板留着。用户要是在真的 Things 里看到点外面就关（以及关的时候存还是丢），告诉我就照着改。
- **Esc 前要不要问**：Things 原文是直接丢，没提确认框，所以不问。写了很多内容时按错 Esc 会丢掉，这和 Things 一样。
- **回车**：Things 的文章没写标题里回车会怎样。发布说明（备注里回车保存是 bug、Kotoeri 组字时回车不该关掉面板）说明标题里回车是保存并关闭，所以保持不变。
- Quick Entry 里的重复（⇧⌘R）、单独设提醒（⇧⌘A）还是没做，和 N19 一样。
