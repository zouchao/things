# H3：卡片里打标签，照 Things 3 的 Mac 版

分支 `w-h3-tags`，从 main `f18c564` 开出，中途合入了 main `bca9219`（H2 侧边栏，没有冲突，两边都保留）。没有推送，也没有合进 main。
没有碰侧边栏（`DaybookSidebar`）和某天的项目行代码（H2 的 `projectPie` / `remainingLabel`）。

## 对照

参考：`docs/things-reference/README.md`「Tags on Mac」、`tags-create-mac-sheet.jpg`、`tags-create-mac-frames.jpg`、`tags-remove-mac-frames.jpg`。

| 步骤 | Things | Daybook（浅色 / 深色） |
|---|---|---|
| 点标签图标：图标原地变成「Tags」输入框，下面深色下拉列表 | `tags-create-mac-frames.jpg` 第 1 帧 | `daybook-tags-inline-1-field-light.png` / `-dark.png` |
| 输入新名字：只有一行蓝色的「New Tag “Phone”」 | 第 2 帧 | `daybook-tags-inline-2-newtag-*.png` |
| 回车：标签行里的实心绿色胶囊，光标停在胶囊后面 | 最后一帧 | `daybook-tags-inline-3-pill-*.png` |
| 接着输入：同一个下拉列表按输入过滤 | `tags-create-mac-sheet.jpg` 第 5 行 | `daybook-tags-inline-4-filter-*.png` |
| 点胶囊：变蓝，按 Delete 去掉 | `tags-remove-mac-frames.jpg` 下面两行 | `daybook-tags-inline-5-selected-*.png` |
| 结束编辑：卡片还开着，列表行是灰色描边的胶囊 | 同上 | `daybook-tags-inline-6-done-*.png` |

截图都在 `docs/things-reference/`，由 `Tests/DaybookAppTests/CardTagsInlineShotProbe.swift` 生成（只有设置了 `DAYBOOK_TAGSINLINE_SHOTS=<目录>` 才会跑）。
下拉列表是一个子窗口，探针把它按屏幕上的位置画进同一张图。

## 做了什么

1. **图标变成输入框**（`CardTagField.swift`：`TagInputBox`、`TagTokenField`）：点右下角的标签图标，或者按 ⇧⌘T（选中的正是打开的那张卡片时），
   图标原地变成灰底输入框，前面有标签图标，占位文字「标签」/「Tags」。不再弹出带勾选框的窗口。
2. **下拉列表**（`TagSuggestionPanel`、`TagSuggestions`）：输入框下面一个深色的、菜单样式的小窗。和 Things 一样，浅色外观下也是深色。
   它不抢焦点，键盘一直留在输入框里。
   - 列出还没打上的标签，按标签窗口的顺序；按输入过滤，不分大小写，前缀匹配的排在前面，只是包含输入的排在后面。不做拼音匹配。
   - 刚打开时没有高亮的一行；一输入就高亮第一行。↑/↓ 移动，到头停住。回车加上高亮的那个；鼠标点一行也行。
   - 输入的名字和库里的标签都不一样时，只有一行「新建标签“电话”」/「New Tag “Phone”」，并且是高亮的。回车就新建并加上，
     用的是核心带 ids 的 `tag.create`（G2），一个撤销步骤。名字和已有标签只是大小写不同时，不提供新建。
   - 空框里按回车，和 Esc 一样结束编辑。
3. **胶囊**（`CardTagPill`，新增 Theme token `card-tag-pill`、`on-card-tag-pill`）：卡片里是实心浅绿底、深绿字（Things），
   列表行仍是 E1 的灰色描边胶囊。标签行还在 H1 的位置：日期行上面。编辑时输入框跟在最后一个胶囊后面，只有光标，没有占位文字；
   一行放不下就换到下一行（`CardTagRow.arrange`）。
4. **去掉标签**：点胶囊进入编辑并选中它（蓝底白字），⌫/⌦ 去掉那一个。空框里第一次按 ⌫ 选中最后一个胶囊，第二次才去掉。
   选中后接着打字会取消选中。框里有文字时 ⌫ 只删字。Esc、或者点到别处（标题、备注、列表）结束编辑，卡片不收起。
   Esc 之后焦点回到列表，再按一次 Esc 才收起卡片。
5. **⌃⌫**：新命令 `tags.clear`。核心命令目录（`core/daybook-core/src/commands.rs`）里加了一条，导出文件重新生成了；
   字符串是「移除全部标签」/「Remove All Tags」，键位 ⌃⌫。它去掉选中行的全部标签，一个撤销步骤（`tags.edit` 加 remove）。
   ⌃⌫ 同时加进了文本编辑的组合键，在标题、备注里仍是删字，不会误删标签。
6. **有没有标签**：没有标签、也没在编辑时，标签行藏起来，显示图标；有标签时显示标签行，图标藏起来（H1 的规则）。
   点标签行的空白处（或 Tab 到这一行按空格）进入编辑，光标在最后一个胶囊后面。
7. **批量编辑仍在**：选中几行时，或者没有打开的卡片时，⇧⌘T 照旧打开原来的标签编辑器（`TagEditorController`）。⌃⌘T 标签窗口不变。
8. **高度**：`TaskListModel.expandedTagRow`（布尔）换成了 `expandedTagLines`（标签行有几行）。高度 = 行数 × 18 + (行数 − 1) × 4 + 6。
   编辑时（已有标签）输入框也算在行数里；光标那一格放不下、单独占一行时，卡片也高一行。还没有标签时输入框在图标栏里，不加高度。
   `setChecklistRows` 用 `TaskCellView.tagLines(cellWidth:)` 计算，它和布局用的是同一个排版函数。卡片高度的变化不做动画，和备注一样。
   原来用 0.18 秒的隐式动画，测试发现结束编辑后行高要晚一拍才跟上，所以单元格高度 == 行高的不变式短暂不成立。
9. **输入法**：组字期间的文字不过滤、不新建；回车、Esc、方向键交给输入法（G1 标题的规则）。有两道检查：输入框的变化回调一道，挑下拉行时一道。
10. **重载**：加上或去掉一个标签都会写库，写库会同步重查、重建单元格。控制器记着 `tagEditingID`，重载后把输入框、焦点、下拉列表还原；
    重载期间输入框暂时失去焦点，这不算「点了别处」。收起卡片、换一张卡片时，标签编辑跟着结束，下拉列表也关掉。
11. 数据源协议新增 `TagEditing`（`editTags`、`createTag(_:on:)`），由 `CoreTaskStore`、`RecordingTaskStore` 实现。
    不支持它的数据源（旧替身）点图标仍发 `tags.edit`。

## 测试（先写测试，再实现）

新增 `Tests/DaybookListTests/CardTagFieldTests.swift`（16 个）。测试在真实窗口里跑，经过字段编辑器的 `insertText`、`doCommand(by:)`、`setMarkedText`；
点胶囊用的是真实的 `mouseDown`，经窗口的 hitTest 找到目标：

- 图标变成输入框，不弹窗，输入框在图标栏里；占位「标签」；焦点在输入框里；下拉列表在输入框下面，列出全部标签，没有高亮；卡片还开着
- ⇧⌘T：打开的卡片用输入框；选中两行用批量编辑器
- 过滤：不分大小写，前缀优先，已打的标签不出现，↑↓ 高亮，到头停住，方向键不动文字
- 回车加上高亮的已有标签：不新建，输入框清空，光标移进标签行、紧跟在胶囊后面、和胶囊在同一行，下拉列表里不再有它
- 新名字只有一行「新建标签“电话”」，并且高亮；回车新建并加上；撤销记录是 `tag.create`；一次撤销把标签和它的使用都去掉
- 同名（大小写不同）不提供新建
- 点胶囊选中（蓝色）、⌫ 去掉；空框 ⌫ 先选中、再按一次去掉；有字时 ⌫ 只删字；选中后打字取消选中
- Esc 结束编辑：卡片不收起，输入框消失，图标回来，下拉列表关掉，什么都没加上
- 点别处结束编辑；收起卡片结束编辑，再打开不会自动进入编辑
- 编辑中别处的修改（写库、撤销）让列表重查：输入框还开着、有焦点，下拉列表跟着变
- 输入法：拼音不过滤；组字期间回车不新建；上屏后才过滤
- ⌃⌫ 经真实的 CommandRouter：两行的标签都去掉，一次撤销全部回来；命令在目录里，字符串对
- 高度：打开输入框不加高；加上第一个胶囊高一行；很多长名字换行后每多一行高一行；光标单独占一行也算；单元格高度 == 行高，胶囊和光标都在标签行里；结束编辑后高度按剩下的行数

应用层：`TagEditorTests.testCommandShiftTEditsInTheOpenCardAndTheEditorStaysForSeveralRows`（真实的 MainWindowController 和 handler）；
`CardLayoutTests.testWhileEditingTagsInTheCardTheCellStaysAsTallAsItsRow`（需要亮着、没锁的屏幕：这次屏幕亮着，真的跑了，通过）。

改了 H1 的几条测试，因为行为变了：标签图标、标签行不再发 `tags.edit`、不再弹窗。
`CardContentsTests`、`CardTagsTests.testClickingThePillsEditsTheTagsInTheCardAndPopoversStillAnchorToThem`、
`PopoverAnchorTests.testTheCardDeadlineAndMoveIconsHangBelowThemselves`、`TagEditorTests.testApplyingATagInTheEditorShowsItInTheOpenCardRightAway`
（现在通过 `editTags(for:)` 走批量编辑器）。

**反向验证**：脚本每次改坏一处，跑 `CardTagFieldTests|CardTagsTests|TagEditorTests|CardContentsTests`，再用 `git checkout` 还原，每次有 600 秒超时：

| 改坏的地方 | 失败的测试 |
|---|---|
| 图标仍发 `tags.edit`（弹窗） | 8 个（图标、新建、回车、Esc、输入法、高度、同名、CardContents） |
| 不过滤 | 7 个 |
| 包含优先于前缀 | 过滤那条 |
| 没有「新建标签」行 | 4 个 |
| 新建但不加到这一项上 | 新建那条、高度那条 |
| 已打的标签也出现在列表里 | 过滤、回车 |
| 点胶囊不选中 | 点胶囊那条 |
| ⌫ 不管选中的胶囊 | 点胶囊、双 ⌫ |
| 空框第一次 ⌫ 就去掉 | 双 ⌫、打字取消选中 |
| Esc 收起卡片 | Esc、高度 |
| 去掉 ⌃⌫ 键位 | ⌃⌫ 那条 |
| 两道输入法检查都去掉 | 输入法那条 |
| 高度不算换行 | 高度那条 |
| 高度不算光标那一格 | 高度那条（第一轮没抓到，补了「光标单独占一行」的断言，见提交 `437ccba`） |
| 重载后不还原输入框 | 重载那条（第一轮没抓到，补了 `testAReloadWhileEditingKeepsTheFieldFocused`） |
| ⇧⌘T 总是弹批量编辑器 | 两条 ⇧⌘T |

只去掉其中一道输入法检查时没有测试失败，因为另一道还在。这是故意留的双保险，所以按「两道都去掉」来验证。

补测试时还发现了一个真问题：结束编辑后行高要等动画走完才跟上，单元格高度 == 行高的不变式短暂不成立。已修（提交 `f9771ce`）。

## 运行结果

- `cd core && cargo test`：全绿（命令目录的导出测试 `exported_catalog_fixture_matches_the_catalog` 通过，`tags.clear` 已在导出文件里）。
- `scripts/build-xcframework.sh && cd apps/macos && swift test`：跑了两遍，两遍 8 个测试包全绿
  （Sidebar 26、QuickFind 16、Platform 93、List 198、Core 2、CoreStore 67、Commands 41、App 147）。
  **屏幕亮着、没锁**：需要屏幕的测试都真的跑了（4+1 个 `CardLayoutTests`，包括新加的这条，还有 `NewTaskUserPathTests`、
  `PopoverAnchorTests` 的屏幕那条）。App 里跳过的 9 个全是没设置环境变量的截图探针。
- `scripts/app-smoke.sh`：通过（`app smoke: ok`；临时目录、临时数据，没碰 `~/Applications/Daybook.app` 和用户数据）。

## 没做 / 留意

- 胶囊的顺序跟库里一致（核心按标签窗口的顺序给 `tagIDs`），不是按加上的先后。Things 视频里看起来是按加上的先后，要改得动核心的查询，这次没改。
- Things 视频里只有一个列表行打标签的例子，看不出 ⌃⌫ 之外列表里还有没有别的标签手势，所以没做别的。
- 下拉列表是子窗口。截图探针用 `cacheDisplay` 画，所以锁屏时也能出图；真实应用里它跟着窗口走，窗口失去焦点时不收起，和输入框的焦点一起结束。
- 拼音首字母过滤没做（任务说明不要求）。
