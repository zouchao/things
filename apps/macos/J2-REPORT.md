# J2：备注照 Things 3（Markdown、列表、项目备注）

分支 `j2-notes-markdown`，从 main `af43234` 开出；协调者通知 J1、J3 已合并后，在写实现之前变基到 main `cba5e2d`（只有测试提交，无冲突）。
没有推送，也没有合进 main。没碰 J1 的图标、J3 的日期块和日期面板；`ListTitleView` 本身没改，项目备注是标题下面单独的一块视图。
提交：`4c1b895..1dfa38b`（基于 `cba5e2d`，共 5 个）。

## 对照

参考：articles 4438545「Writing Notes in Things」、4651820「Markdown Guide」、2785159「Keyboard Shortcuts」（用 curl 取的）；
`docs/things-reference/README.md`「Notes」「Project notes」；`project-notes-poster-mac.jpg`。

| Things | Daybook（浅色 / 深色） |
|---|---|
| 项目标题下面是备注：正文字号、偏灰，在标签筛选条和第一个分组之上，文字从标题图标的左边开始 | `daybook-notes-markdown-light.png` / `-dark.png` 上半部分 |
| 卡片备注边写边渲染，语法字符留着：`##` 标题、`- [x]`/`- [~]` 划掉、引用、`code`、`[链接](网址)`、`---`、代码块 | 同一张图里展开的「收拾行李」卡片 |

截图由 `Tests/DaybookAppTests/NotesMarkdownShotProbe.swift` 生成（只有设置了 `DAYBOOK_NOTES_SHOTS=<目录>` 才跑）。
卡片里的备注框照旧最多 8 行，再多就在框里滚动：截图里代码块的内容在第 9 行以后，要往下滚才看得到。

## 做了什么

### 1. 边写边渲染（`DaybookList/MarkdownStyler.swift`、`MarkdownNotesView.swift`）
- 支持：`#`–`######` 标题（要有空格；`#` +6pt、`##` +3pt、`###` +1pt，都加粗）、`*斜*`/`_斜_`、`**粗**`/`__粗__`、`***粗斜***`、
  `::高亮::`（淡黄底）、`~~删除~~`、`> 引用`、`-`/`*`/`+`/`•`/`1.`/`1)` 列表（折行和符号后面的文字对齐）、`- [ ]`/`- [x]`（划掉、变淡）/`- [~]`（划掉、变淡）、
  `` `代码` ``、``` 代码块（未闭合时到末尾为止，里面不认别的语法）、`[文字](网址)`（链接）、裸网址和邮箱（NSDataDetector，和以前一样）、`---`/`***` 分隔线。
- 语法字符（`#`、`**`、`::`、列表符号、链接的括号）用 `markdown-syntax` 颜色变淡，不隐藏（Things 的 FAQ：不能隐藏语法）。
  新增四个颜色 token（`markdown-syntax/-highlight/-code/-quote`），浅色、深色各一套。
- 只设属性，不改字：`string` 就是存进去的纯文本（测试逐字比较）。搜索、行上的备注图标、导出都还是看纯文本。
- 组字（拼音）时不渲染、不交给控制器（`hasMarkedText()` 时 `restyle()` 直接返回），上屏后再渲染、再保存。原有的 IME 测试全部通过，另加了带 `**` 的组字测试。
- **卡片高度 == 行高**：`TaskCellView.notesHeight` 改用 `MarkdownNotesView.height(of:width:style:)`，按渲染后的属性文字排版（标题更大、代码等宽），
  和编辑器里排出来的一样高；测试 `testAHeadingMakesTheCardTallerAndTheCellMatchesTheRow` 断言带标题的备注更高、框高 == 排版高度。
- 代码块、行内代码里关掉智能引号和破折号（Things：smart punctuation off inside）；光标出来后还原成用户在「替换」菜单里自己的选择。

**解析放在哪里**：design.md §4.11 写的是核心里用 pulldown-cmark。这次在 Swift 里写了一个按行扫描的小渲染器，理由：
1. Things 的规则是按行、宽松的（没有空行也能开列表、`::高亮::`、`- [~]`、未闭合的代码块到末尾），和 CommonMark 的块结构不一致，用 pulldown-cmark 还得再做一层修正；
2. 每敲一个字都要跨 FFI 解析整条备注，再把 UTF-8 字节偏移换回 UTF-16，没必要；
3. 渲染器直接给出 NSString 的 UTF-16 范围（和 NSTextStorage 一致，测试里有 emoji 的用例），是纯函数，好测。
以后 Windows 端（RichEditBox）要同样的规则时，把这张规则表（`MarkdownStyler` 的行规则和行内规则）移进核心、两端共用即可；存储格式不变，不需要迁移。

### 2. 列表（`MarkdownEditing.swift`，纯函数）
- 输入 `- `（以及 `* `、`+ `、`• `、`1. `）就是列表；Return 续下一项（同样的符号和缩进，编号 +1，任务框变回 `[ ]`，引用续 `> `）；
  空的一项按 Return 结束列表（有缩进时先退一档）；在中间按 Return 把这一项拆成两项；代码块里不续。
- 光标在列表符号前面按 Space 缩进两格；⌘] 缩进、⌘[ 退回（两格，Things 的「Increase indent (2 spaces)」），对选中的每一行都生效。
- 每次编辑都经 `shouldChangeText` / `replaceCharacters`，撤销是一步，拼写检查、输入法照常。

### 3. 快捷键和菜单（`DaybookCommands/MarkdownCommands.swift`）
- 键位照 Things 的快捷键表：⌃⌘1–6、⌘B、⌘I、⇧⌘U、⌥⌘U、⌘'、⇧⌘L、⌥⌘L、⌃⌘L、⌘K、⌥⌘K、⇧⌘J、⌥⇧⌘J、⇧⌘K、⌘]、⌘[。
  行内样式包住选区、再按一次拿掉，不选字时插入一对标记、光标在中间；行级样式（标题、引用、列表、任务）对每一行切换；
  ⇧⌘K 选的是网址时变成 `[|](网址)`，选的是文字时变成 `[文字](|)`。
- **和命令目录的冲突**：⌘K（完成）、⌥⌘K（取消）、⌘[/⌘]（没有绑定）、⇧⌘L/⌥⌘L/⌃⌘L（没有）、⌘I/⌘B/⌘'（没有）……
  其中 ⌘K、⌥⌘K 在列表里是完成 / 取消待办。做法：Markdown 格式不进命令目录（它们只改正在编辑的文字，没有核心命令，也不进核心的撤销栈），
  `CommandRouter.route` 先问第一响应者（新协议 `TextShortcutHandling`），只有焦点在备注编辑器（`MarkdownNotesView`）里时才归备注；
  标题输入框、列表、侧边栏里这些键还是原来的意思（测试：备注里 ⌘K 勾掉 `- [ ]`，待办本身仍未完成；标题里 ⌘K 照旧完成待办）。组字时一律归输入法。
- 编辑菜单：「在文本中查找…」⇧⌘F（按住 ⌥ 换成「在文本中查找并替换…」⌥⇧⌘F，备用菜单项）、「查找下一个」⌘G、「查找上一个」⇧⌘G、
  「Markdown」子菜单（全部 21 项、带键位）。这些项发给第一响应者，焦点不在备注时置灰。
  查找用 NSTextView 自己的查找栏（`usesFindBar`，NSTextFinder），只查这一条备注；⌘F 仍是快速查找。
- 备注的右键菜单：系统菜单（拼写和语法、替换……）前面加同一个 Markdown 子菜单。
- 文案（zh-Hans + en）：`menu.markdown`、`menu.find_*`、`markdown.*`、`project.notes`，只在两个 json 末尾追加，没有重排。

### 4. 项目备注（`DaybookApp/OrganizeWindows.swift` 的 `ProjectNotesView`、`MainWindowController.swift`）
- 核心本来就存项目的备注（`items.notes`，`todo.save_close` / `Command::Edit` 对项目同样生效，继续搜索也已经按项目备注找）；
  加了一个核心测试确认：Markdown 原样保存、标题不变、一步撤销、全文搜索按纯文本找到项目。
- 项目页面：标题下面一块备注（14pt 次要文字色，文字从标题图标的左边开始，Things 的海报也是这样），在标签筛选条之上；
  空的时候是灰色的「备注」/「Notes」。点进去原地编辑，和卡片同一个 `MarkdownNotesView`（渲染、列表、快捷键、查找都一样）。
- 保存：停输 400ms 后、离开备注（失焦、换列表、关窗口）时立刻经 `store.edit(id, title: nil, notes:)` 保存，内容没变就不存（不多一步撤销）；
  组字时不保存。不在编辑时跟着数据源（撤销、命令行改了也会显示出来），编辑时不被覆盖。Esc 结束编辑。
- 高度跟着行数长（一行起），别的列表藏起来、高度为 0，不影响原来的布局。
- 新建项目（「新建列表」/ ⌥⌘N，`project.create` 之后 `show(.project)`）：马上显示空的备注区。

### 5. 行上的备注图标、快速查找
- 行上的备注图标照旧按 `row.notes.isEmpty`；搜索在核心里按纯文本，没改。测试：`- [ ] **护照**` 用「护照」能找到项目。

## 测试（先写测试、看它失败，再实现）
- 新增 `MarkdownStylerTests`（13）、`MarkdownEditingTests`（15）、`NotesMarkdownEditorTests`（11）、`MarkdownMenuTests`（2）、`ProjectNotesTests`（8），
  核心 `project_notes_store_markdown_verbatim_and_undo_in_one_step`（这个一写就通过：核心本来就支持，正好确认了这一点）。
  `ThingsRowTests` 里原来断言 `isAutomaticLinkDetectionEnabled` 的一句，改成真的输入一个网址、断言它被标成链接（识别现在由渲染统一做）。
- 回退检查：临时去掉「渲染」「Return 续列表」「路由器先问备注」三处实现，`NotesMarkdownEditorTests` 7 个、`MarkdownMenuTests` 1 个、`ProjectNotesTests` 2 个失败；还原后全部通过。
- 实现中测试抓到的问题：`\w` 当边界时把汉字也算成单词字符，`出发，**别忘了**护照` 认不出粗体；改成 `*` 可以夹在字中间、`_` 只看 ASCII 词边界，另加了中文的用例。

## 验证
- `cd core && cargo test --no-fail-fast`：396 通过，0 失败；`cargo clippy --all-targets -- -D warnings` 无警告；`cargo fmt --check` 通过。
- `scripts/build-xcframework.sh && cd apps/macos && swift test`：跑了两次，都是 736 个测试 0 失败，跳过 16 个，全是截图探针
  （AnchoredPopover、CardDateInline、CardTagsInline、CardTags、Checklist、Dates、Group、JumpStart、ListIcons、MoveMenu、Repeat、Sidebar、TagBar、ThingsRow、ThingsSymbol，以及本次新加的 NotesMarkdown；只在设置对应的环境变量时才跑）。
- `scripts/csharp-binding-smoke.sh`：35/35 通过。`scripts/app-smoke.sh`：`app smoke: ok`（临时数据目录、`open -g -n`，没碰 `~/Applications/Daybook.app` 和用户数据，没把窗口拉到前台）。

## 没做 / 注意
- 卡片备注框还是最多 8 行、再多滚动（原来的规则）；项目备注不限行数，跟着长。
- 粘贴进代码块的智能标点没有单独处理，也没有测试（Things 说粘贴也保持原样）。
- 「替换」菜单里的「智能引号」开关在代码里会暂时显示为关，出了代码恢复成用户自己的设置。
- Windows 端没做（这次只做 Mac）；以后要两端共用规则时再把渲染规则移进核心（见上面「解析放在哪里」）。
