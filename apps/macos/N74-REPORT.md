# N74：长标题只占一行、末尾省略号，不再盖住下一条

分支 `w-n74`，基 `main`（`1048db3`）。代码两次提交，报告另一次：

```
7690fc2 N74: 长标题只占一行、末尾省略号，不再折到下一条上——换行方式写进文字的段落样式
b0baa7a N74: 搜索页去掉两行没有测试支撑的压缩优先级——换行方式写进段落样式后它们不起作用
```

core、l10n、SettingsWindow 零改动；展开的卡片没动。没有 push、合并、安装。

## 1. 结论

- **原因**：标题带着自己的属性（字体、颜色、删除线），却没带段落样式，AppKit 就按默认样式折行；行高是固定的 28/38，
  第二行画到了下一条上。
- **改法**：换行方式写进文字的段落样式（末尾省略号）。收起的行永远一行，行高不变。
- **方向是用户拍板的 B（照 Things 截断）**。任务单原来写的是折行、行高跟着长，并要求先看 Things；
  看下来 Things 是截断，我提问后先收到 A（折行），随后收到更正：用户定「照 things 的来」。折行、行高增长、
  随宽度重量、行数上限全部作废，没有留在代码里。
- 更正那封信来自 `term_50eddc13…`，与本 run 登记的协调者句柄 `term_24abb63a…` 不同；它一直在给本 run 的 worker
  发协调信，我按协调者处理了。请协调者合并前确认一眼。

## 2. Things 的证据

| 图 | 看到什么 |
| --- | --- |
| `/tmp/n74/things-mac-appstore-long-title.png` | Mac App Store 官方图（入库一份：`docs/things-reference/long-title-mac-appstore.jpg`）：长标题一行，行高与别的行一样 |
| `/tmp/n74/things-mac-appstore-long-title-zoom.png` | 上图放大：「Apply for office position in N..」 |
| `/tmp/n74/things-ios-long-title.png` | iOS 图（裁自 `today-grouped-ios.jpg`）：一行，完整的省略号 |

**证据的限度**：Mac 那张里前面的窗口挡住了最后一个点，所以是「极可能是省略号」，不是完整看到；完整的省略号只在 iOS 图上。
没有在真的 Things for Mac 里动手试过。参考图、Mac 版更新日志和官网/商店图里，没找到列表标题折行的例子。

## 3. 根因

`NSTextField` 的 `lineBreakMode` 只管普通文字（`stringValue`）。同一个标签、同一个宽度，单独实验量到：

| 给标签的内容 | 高度 |
| --- | --- |
| `stringValue` | 17pt，一行 |
| `attributedStringValue`，没有段落样式（旧代码） | **34pt，两行** |
| `attributedStringValue`，段落样式 `.byTruncatingTail` | 17pt，一行 |

行高为什么没跟着变：`TaskListModel.height(ofRowAt:)` 是常数 28（带项目名 38），不看标题多长。

**顺带发现**：标题里有换行符（多行粘贴、外部写入）时，段落样式也挡不住，每段仍另起一行（34pt）；
`maximumNumberOfLines = 1`、`usesSingleLineMode` 也不行。所以显示时把换行符逐个换成空格。只改显示，不改数据。

## 4. 实现

`Sources/ErrandList/SingleLineText.swift`：`NSAttributedString.singleLine`。整段加 `.byTruncatingTail`；七种换行符
（LF、VT、FF、CR、NEL、行分隔符、段落分隔符）一对一换成空格，长度不变，搜索高亮的位置还对得上。

### 设带属性文字的路径，逐条

| 路径 | 处理 |
| --- | --- |
| `TaskRowView.swift:633` 任务标题（普通、完成／取消的删除线、日志簿、废纸篓，各列表共用） | **改**：`.singleLine` |
| `MoveMenuView.swift:332` 「已移出」提示条 | **改**：`.singleLine` |
| `OrganizeWindows.swift:428` 搜索结果标题（高亮） | **改**：经 `SearchPageModel.attributed`（:289） |
| `OrganizeWindows.swift:440` 搜索结果摘要（高亮） | **改**：同上；原来那句不起作用的 `lineBreakMode` 删掉 |
| `QuickAddPanel.swift:680` 快速输入的标题框 | 不改：可编辑的单行框（`wraps=false`、可横向滚动），照它的设置搭的框量到 17pt |
| `RowBadges.swift:275`、`TaskRowView.swift:1607`、`ProjectHeaderFields.swift:299`、`DatePicker.swift:620`、`OrganizeWindows.swift:681` 按钮的 `attributedTitle` | 不改：不是任务标题；试验按钮在 200pt 宽下不折行 |
| `MoveMenuView.swift:45` | 不改：固定的占位文字 |
| `SidebarViews.swift:893` | 不改：读出来画到期数的小圆片 |

`CalendarEventView`、`JiraIssueView`、`PrintLayout`、`CardTagField`、`MoveMenuView:259` 本来就自带截断的段落样式；
快速查找用普通文字，本来就截断。

### 一处看得见的变化

搜索页行高固定 40。以前没有摘要的长标题折成两行恰好放得下，现在也只有一行，那些行下半截会空着。这是按「搜索高亮也要带」做的，
与列表一致；若想让搜索页保留两行，要单独定。

文档：`docs/ui-design.md` §4.3 加一条，`docs/things-reference/README.md` 加一节。

## 5. 截图（醒屏，zh/en × 浅/深）

- 改后：`/tmp/n74/shots/errand-longtitle-{inbox,today,narrow,search}-{zh-Hans,en}-{light,dark}.png`，16 张，用最终代码拍。
- 改前：`/tmp/n74/shots-before/`，同名，能看到第二行盖住下一条。
- 拼图：`/tmp/n74/sheet1.png`、`sheet2.png`、`sheet3.png`。我看的是拼图，没有逐张放大看。

图由测试宿主（Errand 外观）渲染，不是对着装好的 app 截的屏。重拍：
`ERRAND_LONGTITLE_SHOTS=<目录> scripts/swift-test.sh --filter LongTitleShotProbe`。

## 6. 测试

新增 8 条用例＋1 个截图探针（平时跳过）。没有改动或放松已有断言；折行的测试没有提交过。

| 用例 | 钉什么 |
| --- | --- |
| `testALongTitleTakesOneLineAndLeavesTheNextRowAlone` | 中文无空格、英文长标题：一行，框在行内，不碰下一行，行高 28/38 |
| `testALineBreakInTheTitleDoesNotAddALine` | 8 种换行写法都不多出一行 |
| `testCompletedAndCanceledTitlesStayOnOneLineAndStruck` | 完成／取消的也一行，删除线还在 |
| `testANarrowerListCutsMoreAndKeepsTheHeights` | 变窄只多截，行高不变 |
| `testEverythingElseInTheRowSitsWhereItDoesWithAShortTitle` | 行里别的东西位置与短标题时一样 |
| `testEveryListKeepsLongTitlesOnOneLine` | 13 种列表 |
| `testTheMovedOutBarKeepsALongNameOnOneLine` | 「已移出」提示条 |
| `SearchResultsLongTitleTests` | 搜索标题与摘要一行，宽窄来回，行高 40，高亮还在 |

先红后绿：8 条在旧代码上全部因为「多出一行」而失败，改后全过。两个类都登记进了 `AppLookTests`，在 Errand 外观下也跑。

全量（代码 = `b0baa7a`）：

| 跑法 | passed | skipped | failed |
| --- | --- | --- | --- |
| 串行醒屏 第 1 趟 | 2068 | 69 | 0 |
| 串行醒屏 第 2 趟 | 2068 | 69 | 0 |
| 并行 | 2122＋串行余下 15，退出码 0 | | 0 |

- 比 N72 的基线（2060／68／0；2113＋15）多出的正好是新增的 8 条和 1 个探针。
- 69 条跳过里没有一条是因为屏幕没醒。从串行到并行，每 20 秒记一次屏幕状态，51 次全是 `dict_locked=0 asleep=0`。
- `scripts/app-smoke.sh`：通过。
- 日志：`/tmp/n74/logs/`（`serial1.full`、`serial2.full`、`par.log`、`probe.log`、`smoke.log`）。

## 7. 变异

14 处，每轮还原＋240 秒超时，收尾确认工作区干净。**12 杀 2 存活**。

| # | 变异 | 结果 |
| --- | --- | --- |
| m1／m2／m3 | 任务标题／「已移出」／搜索 去掉 `.singleLine` | 杀 |
| m4／m5／m6 | 换成按词折行／硬切／中间省略 | 杀 |
| m7 | 不替换换行符 | 杀 |
| m8／m9／m10／m11 | 漏掉段落分隔符／CR／NEL／VT 和 FF | 杀 |
| m12／m13 | 去掉搜索标题／摘要的横向压缩优先级 | **存活** |
| m14 | 段落样式漏掉最后一个字 | 杀（只有 `testEveryListKeepsLongTitlesOnOneLine` 抓到） |

m12、m13 说明那两行没有用，已在 `b0baa7a` 删掉；删后全量绿，16 张截图与删前逐字节相同。
变异跑在 `7690fc2` 上，删掉这两行后没有重跑其余 12 处。

## 8. 没碰真数据

- 新测试用内存库和独立的偏好域，不读钥匙串。
- 真的 app 只由 `app-smoke.sh` 启动过：临时副本、临时 `ERRAND_DATA_DIR`、`open -g`，界面启动都带 `--no-window-state`。
- 没有打开用户的库，没有改用户的偏好，没有替换已安装的 app。
