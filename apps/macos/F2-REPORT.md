# F2：标签筛选条按 Things 3 重做

分支 `w-f2-tagbar`，从 main `0adf7c5` 开出。提交范围：`0adf7c5..HEAD`（没有推送，也没有合进 main）。

参照：`docs/things-reference/list-anytime-tag-filter.jpg`、`list-anytime.jpg`、`list-inbox.jpg`、`list-upcoming.jpg`，即列表标题下的「All  Important  Errand  Phone  Team…  ···」。

## 改了什么

### 1. 新的筛选条视图（`Sources/DaybookApp/TagFilterBar.swift`）
- `TagFilterBar`：最前面是「全部」，后面是这一页用到的标签，按标签窗口的顺序（顺序来自原来的 `header.tags`，没有改）。
- `TagPillButton`：每一项都是一个按钮，胶囊和文字都自己画。
  - **选中**：实心灰胶囊（`Theme.filterPill`）、白字（`Theme.onFilterPill`）、13pt 半粗。高 24pt，左右内边距 10pt，圆角是高度的一半。
  - **其余**：灰字（`Theme.fg2`，13pt medium），没有边框。悬停时出现 1px 描边胶囊（`Theme.filterPillOutline`）。指针是手形。
  - **长名字**：超过 10 个字或 90pt 就截断，末尾加「…」。`title` 保留完整名字，读屏读得到，悬停提示也显示完整名字。
- **放不下时**：「全部」一定在，后面的标签按顺序放到放不下为止，剩下的收进末尾的 `···`。点 `···` 弹出菜单，列出被收起的标签，选一个就按它筛选。
  - 选中的标签如果排在后面放不下，会挤掉前面最后几个，自己留在条上（条上总能看到当前筛选的是什么），也不会出现在 `···` 菜单里。
  - 布局在 `layout()` 里按实际宽度算。窗口变宽变窄都会重排，`···` 只在需要时出现。
- **读屏**：每一项的角色是按钮，`isAccessibilitySelected` 反映是否选中，`state` 也是 on/off。`···` 是按钮，名字是「更多标签 / More Tags」（新增本地化键 `tags.filter_more`）。
- **深色 / 浅色**：颜色都是 `Theme` 的动态颜色，在 `draw` 里按当前外观解析，没有用固定的 cgColor。外观一变就重绘。

### 2. 接到列表头部（`OrganizeWindows.swift` 的 `ListHeaderBar`、`MainWindowController.swift`）
- 原来的 `.inline` 按钮换成 `TagFilterBar`。Slim Mode ▾、隐藏以后的项、已归档的分组、清空垃圾箱这几个按钮照旧。
- 这一页没有标签时不放筛选条（和原来一样）。
- 间距：头部高度从 28 改成 38（`ListHeaderBar.height`），内容贴着上边，筛选条下面留出约 12pt 再到第一行，和 Things 的截图接近。
- 键盘不变：⌃⌥ + 标签快捷键筛选，Esc 退出筛选。两者都走 `setTagFilter` → `onHeaderChange` → `refreshHeader`，筛选条跟着更新。

### 3. Theme
新增三个 token：`filter-pill`（浅 `#A3A8B1` / 深 `#5C6069`）、`on-filter-pill`（`#FFFFFF` / `#F2F3F5`）、`filter-pill-outline`（`#C9CDD3` / `#4C4F56`）。

## 测试

`Tests/DaybookAppTests/TagFilterBarTests.swift`（10 个）：
- 「全部」在最前，然后是这一页的标签；都放得下时没有 `···`。
- 只有选中的一项是实心胶囊；读屏的 selected 和角色；`state`。
- 其余项平时没有边框，悬停才有描边，移开就消失；高 24pt。
- 长名字截断成「…」，宽度不超过 90 + 2×10；完整名字留在 `title` 和提示里；短名字不动。
- 窄时出现 `···`，被收起的标签按顺序列出，`···` 不超出条的宽度；变宽后 `···` 消失。
- 从 `···` 菜单选一项就按它筛选；点「全部」清除筛选。
- 选中的标签排在后面也留在条上，不进菜单。
- 主窗口：点胶囊筛选列表，Esc（`tags.clear_filter`）清除，⌃⌥P（`filterTag(shortcut:)`）筛选，筛选条每次都跟着变。
- 主窗口 560pt 宽、10 个标签：出现 `···`，`···` 不超出列表宽度。
- 没有标签的页不显示筛选条。

原有的 `OrganizeListTests.testTagFilterBarFiltersTheListAndClearsWithEsc` 等照旧通过。

**反向验证**：在 `TagFilterBar.swift` 里一次故意改坏一处、跑测试、再还原，共 6 处：不溢出、不标选中、不截断、不响应悬停、菜单选了不筛选、不保留选中项。每一处都有对应的测试失败，还原后全绿。

**全量**：`scripts/build-xcframework.sh && cd apps/macos && swift test` 连跑两次，8 个测试包都通过。`scripts/app-smoke.sh` 输出 `app smoke: ok`（用临时副本和临时数据目录，不碰 `~/Applications/Daybook.app` 和用户数据）。

## 截图

`Tests/DaybookAppTests/TagBarShotProbe.swift` 是截图探针，设置 `DAYBOOK_TAGBAR_SHOTS=<目录>` 才跑。截图放在 `docs/things-reference/`：
- `daybook-tagbar-light.png` / `-dark.png`：「全部」选中，「跑腿」悬停（描边），长名字「团队周会纪要…」截断。
- `daybook-tagbar-filtered-light.png` / `-dark.png`：按「跑腿」筛选。
- `daybook-tagbar-overflow-light.png` / `-dark.png`：窗口 560pt 宽，剩下的标签收进 `···`。

## 没做 / 要人工看的
- `···` 菜单的弹出位置、手形指针、真实鼠标悬停需要人工看一眼。测试直接调用 `mouseEntered`，菜单用 `performActionForItem` 测。
- 胶囊的灰色是按截图估的，和 Things 不完全一样。
- 没有改 `views.rs`、`TaskRowView.swift` 和分组标题（这些归 F1）。
