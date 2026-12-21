# H1：打开的卡片里显示已打的标签（像 Things 3）

分支 `w-h1-cardtags`，从 main `025478c` 开出。没有推送，也没有合进 main。没有碰侧边栏（`DaybookSidebar`）和列表里的项目行（H2 负责）。

## 用户报告

「编辑状态下看不到选了哪些标签」：列表行上有标签胶囊（E1），双击展开的卡片里没有，只有右下角的 🏷 图标。

## 做了什么

对照 `docs/things-reference/README.md`（when-picker-flow.jpg 第 6 帧「Errand」）：

1. **卡片里的标签行**（`RowBadges.swift` 新增 `CardTagRow`）：已打的标签排成一行，和列表行同样的灰色描边胶囊（`TagPillView`），
   位置在备注、清单下面，日期行上面，左边和日期行、备注文字对齐。没有标签时不显示。
   - 卡片布局（`TaskRowView.swift`）：标签行和原来的日期栈一起放进一个竖排的栈（`lowerStack`），栈底和右下角的图标在同一行上，
     所以没有日期时标签行在底部那一行（只有图标）的上面，有日期时在日期行上面。
2. **高度**：`TaskListModel.tagRowHeight = 18`、`expandedTagRow`；有标签时卡片高 `18 + dateRowSpacing(6)`。
   `setChecklistRows`（每次重查、展开、收起都会走）按展开那一行的 `tagTitles` 更新 `expandedTagRow`，高度变了就 `noteHeightOfRows`。
   「单元格高度 == 行高」的不变式不受影响（新增 `CardLayoutTests.testACardWithTagsIsAsTallAsItsRowAndShowsThePills`）。
3. **点胶囊打开标签编辑**：整行是一个按钮（点哪个胶囊都一样，`hitTest` 返回整行），发 `tags.edit`，来源记成这一行
   （E2 的 `lastCommandSource`），弹窗挂在标签行下面。从键盘 ⇧⌘T 对打开的卡片发命令时，`anchorView(for: "tags.edit")`
   在有标签时也返回标签行（没有标签时仍是图标）。
4. **右下角的标签图标**：有标签时藏起来（和日期、截止日一样，设置了就不放图标），没有标签时出现。原来是一直显示。
5. **键盘和读屏**：Tab 顺序是 标题 → 备注 → 清单各项 → **标签行** → 日期行 → 图标 → 按钮（`cardTabOrder` 和 key view 链都改了）；
   读屏读「标签：家、跑腿」（新本地化键 `card.tags_spoken`：「标签：%@」/「Tags: %@」，分隔用 `repeat.list_separator`「、」）。
6. **实时更新**：标签编辑里应用改动后，数据源通知 → `refresh` → 卡片不收起，胶囊、图标、高度立刻跟着变，不用关掉再打开。
   这条路径原来就会重新配置卡片，缺的是卡片里有地方显示、高度跟着变。

## 测试（先写测试，再实现）

新增 `Tests/DaybookListTests/CardTagsTests.swift`（5 个）和两条应用层测试：

- `testTheCardShowsItsTagsAsPillsAndNoTagIcon`：有标签 → 标签行可见、两个胶囊「家」「跑腿」、图标隐藏、读屏「标签：家、跑腿」；没有标签 → 没有标签行、有图标。
- `testTheTagRowSitsBetweenTheNotesAndTheDatesInsideTheCard`：在卡片里、清单下面、截止日上面、和日期行左对齐。
- `testTheCardGrowsByOneTagRowAndFollowsTagChangesWithoutClosing`：高一行（18 + 6）；去掉全部标签后卡片仍展开、标签行消失、图标回来、高度复原；再加一个马上出现。
- `testClickingThePillsOpensTheTagEditorAnchoredToThem`：点击发 `tags.edit`、来源是标签行、锚点矩形是标签行；⇧⌘T 也挂在标签行上。
- `testTabGoesThroughThePillRowInsteadOfTheTagIcon`：标签行在 Tab 顺序里（备注之后、日期行之前），隐藏的图标不在。
- `TagEditorTests.testApplyingATagInTheEditorShowsItInTheOpenCardRightAway`（真实窗口 + 真实编辑器）：点标签行 → 弹窗是标签编辑、挂在标签行下面 → 输入「跑腿」回车勾上、再回车应用 → 卡片仍展开，胶囊变成「家」「跑腿」。
- `CardLayoutTests.testACardWithTagsIsAsTallAsItsRowAndShowsThePills`：需要亮着、没锁的屏幕。

**反向验证**（每次改坏一处、确认对应测试失败、再还原，脚本跑 `CardTagsTests|TagEditorTests`）：

| 改坏的地方 | 失败的测试 |
|---|---|
| 不显示标签行、图标总显示 | 6 个（5 个 CardTags + 编辑器实时更新） |
| 高度不加标签行 | 高度那条 |
| 标签变了不更新 `expandedTagRow` | 高度那条（去掉标签后高度不复原） |
| ⇧⌘T 的锚点仍用图标 | 锚点那条 |
| 点击的来源记成图标 | 锚点那条（第一次没抓到：来源隐藏时会回落到同一个锚点；补了「来源是标签行」的断言，第二个提交） |
| Tab 顺序不含标签行 | Tab 那条 |
| 读屏用「标签」而不是「标签：%@」 | 第一条 |

## 运行结果

- `scripts/build-xcframework.sh && cd apps/macos && swift test`：跑了两遍，两遍 8 个测试包全绿
  （Sidebar 19、QuickFind 16、Platform 93、List 181、Core 2、CoreStore 67、Commands 41、App 141）。
  **屏幕是锁着的**：App 里跳过 12 个 —— 4 个 `CardLayoutTests`（含新加的这条）、`NewTaskUserPathTests` 和
  `PopoverAnchorTests.testOnScreenThePopoverTouchesTheSelectedRow` 因为需要亮着、没锁的屏幕跳过；其余 6 个是没设置环境变量的截图探针。
  所以新的「有标签的卡片单元格 == 行高」这条这次没有真正跑到，需要在亮屏时再跑一次。
- `scripts/app-smoke.sh`：通过（`app smoke: ok`；临时目录、临时数据，没碰 `~/Applications/Daybook.app` 和用户数据）。
- 截图：`docs/things-reference/daybook-card-tags-light.png`、`-dark.png`，由新的截图探针
  `CardTagsShotProbe`（`DAYBOOK_CARDTAGS_SHOTS=<目录>` 才跑）生成。锁屏时 `screencapture` 截不到，所以这个探针用 `cacheDisplay`
  画窗口内容；锁屏时展开动画也不跑，探针在展开后重载一次表格让行高直接取模型的值。截图里：卡片「买菜」，备注下面一行「家」「跑腿」胶囊，
  再下面「★ 今天」「⚑ 截止：周四 12月24日 还剩 6 天」，右下角只有清单图标和移动箭头，没有标签图标。

## 没做 / 留意

- Things 里卡片的标签胶囊是彩色的；这里照任务说明用和列表行一样的灰色描边胶囊。
- 标签很多、一行放不下时胶囊会被压窄（没有换行）；Things 的行为没有核对，先不做换行。
- 编辑器打开期间（还没应用）勾选还没写库，卡片不变；应用（框是空的时回车）写库后才变，和列表行一样。
