# N62：设置面板（及非路由窗口）的复制粘贴——标准文本键归响应链

Base：main `c4e9a0f`。本分支 `w-n62`。用户报告：配置面板里不能复制粘贴。

生产代码只改一处，14 行（`apps/macos/Sources/ErrandCommands/CommandMenu.swift`）；
新增测试 364 行（`apps/macos/Tests/ErrandAppTests/NonRoutedTextKeyTests.swift`，14 个用例）。
core 零改动。

## 1. 根因复核：与 brief 的推测有一处不同

**brief 说对的部分**（动手前逐条核过）：

- `ErrandApplication.swift:317–320`：`router.routesWindow` 只认 `windows`（主窗口，多窗口时每一个），
  注释明说「快速添加面板、设置、帮助窗口各自处理」。context／perform／responder 全取 `activeWindow`（303–322）。
- `CommandMenu.swift:157–160`：菜单项照样装着键位等价（`edit.copy` = ⌘C、`edit.paste` = ⌘V…，来自 keymap）。
- 主窗口内正常：`CommandRouter.route` 对文本编辑上下文返回 `.text`，再按 `CommandRouter.textAction`
  （`CommandMenu.swift:312–319`）发标准 selector；`KeyDispatcher.textEditingChords`（247–262）是另一张更大的表。

**不一样的部分**：brief 说「`performKeyEquivalent` 返回 false → NSMenu 标准键位匹配仍然命中 edit.copy／edit.paste
→ 对主窗口执行列表命令」。**实测不是这样**：`ErrandMainMenu.performKeyEquivalent` 一旦接管就不再调 `super`，
NSMenu 自己的键位匹配根本不会发生。临时探针（在 `f75bfbb` 里，用完已删）在设置窗口按 ⌘C：

```
PROBE owns=false keyWindow=nil
PROBE menu.performKeyEquivalent=false
PROBE text=nil list=nil            ← 文本板子和列表板子都空
PROBE announcement=nil rows=1      ← 没有「已拷贝」，库里的任务数没变
PROBE edit.copy key=c mask=1048576 enabled=true   ← 菜单项确实带着 ⌘C，而且可点
PROBE plain x -> x.atlassian.net   ← 不带修饰键的打字能进字段编辑器，事件到得了这个窗口
```

所以真实症状是**这些键谁都不处理**：菜单匹配被接管后直接返回 false，字段编辑器自己又不认 ⌘C／⌘V
（AppKit 里这几个键本来就靠 Edit 菜单项），于是按下去什么都不发生——而不是拷贝了错的东西。

**但 brief 担心的失败模式确实近在咫尺**：变异 M1 把非路由窗口的文本键交回 NSMenu 匹配之后，
设置里按 ⌘Z 真的把**库的撤销栈**弹了（`store.history.undoCommandID` 从 `todo.create` 变成 `nil`，见 §5）。
所以修复必须把这些键**消费掉**，不能只是返回 false 让它们往下漏。

## 2. 修复点

`ErrandMainMenu.performKeyEquivalent`（`CommandMenu.swift:178–190`）：

```swift
let window = NSApp.window(withWindowNumber: number)
if router.owns(window) {
    if router.route(press) { return true }          // 主窗口：原样，一个字没动
} else if let action = CommandRouter.textAction[chord] {
    return window?.firstResponder?.tryToPerform(action, with: nil) ?? false
}
// 其余键照旧：standardActions（⌘Q ⌘H ⌘W）之外返回 false
```

- **表用现成的**：`CommandRouter.textAction` 的六个组合（⌘Z、⇧⌘Z、⌘X、⌘C、⌘V、⌘A），
  和主窗口文本编辑走的是同一张表。不新增表、不改 keymap 显示、不给 Edit 菜单加标准 copy:／paste: 菜单项。
- **`textEditingChords` 里其余的组合不拦**（⌘⌫、⌥⌫、⌃⌫、⌘／⌥／⌃＋方向键）：它们不是菜单键位，
  字段编辑器的标准键绑定本来就认，按键照常落到 keyDown。测试钉住了其中最容易误伤的 ⌫（列表的 `todo.delete`）。
- **为什么是 `tryToPerform` 而不是 brief 建议的 `NSApp.sendAction(action, to: nil, from: self)`**：
  1. 只发给**按键所在的窗口**，不依赖 `NSApp.keyWindow`——和这段代码里 ⌘W 已有的理由一样
     （「关闭窗口发给按键所在的窗口（不依赖 key 窗口）」）。多窗口时按键事件落在哪个窗口就发给哪个。
  2. 测试进程是非激活应用（`activationPolicy = .prohibited`，`NSApp.keyWindow` 恒为 nil），
     `sendAction(to: nil)` 在进程里找不到任何响应者，修复根本没法验证；`tryToPerform` 从事件窗口的
     第一响应者往上走，是真的响应链，测得到。
- **为什么不是 `sendAction(action, to: window?.firstResponder)`**（把目标写死成第一响应者）：
  `undo:`／`redo:` **不在 NSTextView 上**，直接发过去是 `unrecognized selector` 崩溃（变异 M2 实测，见 §5）。
  必须沿响应链往上找。
- 顺带删掉 ⌘W 那行重复的 `NSApp.window(withWindowNumber:)`，用上面取好的 `window`。

## 3. 非路由窗口清单与前后对照

`router.routesWindow` 只认 `ErrandApplication.windows` 里的主窗口；下面这些都不在集合里。
「自己的按键处理」都在 **NSWindow／NSView 的 `performKeyEquivalent`** 阶段，AppKit 先问窗口、再问主菜单，
所以修复**抢不到**它们已经认领的键（面板的 ⌘Return、Esc、⇧⌘M 等用例整趟全绿）。

| 窗口 | 自己的按键处理 | 修复前 ⌘C/⌘V/⌘X/⌘A/⌘Z | 修复后 |
| --- | --- | --- | --- |
| 主窗口 `MainWindowController`（含多开，M2） | 路由器全套 | 列表命令／文本编辑，正常 | **一字未变**（对照用例 3 条） |
| 设置 `SettingsWindowController` | 无 | **全部无效**（用户报告） | 归文本：拷贝／粘贴／剪切／全选／文本内撤销 |
| 快速添加 `QuickAddPanelWindow` | ⌘Return、When／提醒／标签／清单／截止／移动（`QuickAddPanel.swift:52–59, 485–500`） | ⌘C／⌘V 无效 | 归文本；自己的键仍归面板 |
| 快速查找 `AnchoredPanel`＋`QuickFindField` | ⌘Return（`QuickFindPanel.swift:312–318`） | ⌘C 无效 | 拷贝查找框文字 |
| 移动／整理等 `AnchoredPanel`＋`ShortcutStackView` | `onShortcut`（`OrganizeWindows.swift:466–471`） | 文本键无效 | 归文本；自己的键仍归面板 |
| 标签窗口 `TagsWindowController`、打印 `PrintWindowController` | 无 | 文本键无效 | 归文本（表内重命名等） |
| 帮助 `ShortcutHelpWindowController` | 无 | 什么都不发生 | **不变**：只有只读标签，响应链没人认领 → 返回 false（用例钉住） |
| 项目标题 `ProjectHeader…`（`OrganizeWindows.swift:602–605`） | 编辑时 `onShortcut` | 文本键无效 | 归文本；自己的键仍归它 |
| 日期／标签下拉 `DateDropdownPanel`、`TagSuggestionPanel` | `canBecomeKey = false` | 不收键 | 不变 |

主窗口行内的字段编辑器（`TaskRowView.performKeyEquivalent`，1385–1392：多行 ⌘V 转清单）在**路由窗口**里，
不受这次改动影响。

## 4. 测试覆盖：怎么模拟聚焦与按键

`Tests/ErrandAppTests/NonRoutedTextKeyTests.swift`，14 个用例，套路照 `AppKeyRoutingTests`：

- **装真实按键架构**：`TestApp(installsMenu: true)` → 真的 `ErrandMainMenu` ＋ `router.installKeyMonitor()`。
  按键经 `NSApp.sendEvent` 走完整 AppKit 路径：本地监视器 → 窗口／主菜单的键位等价 → 第一响应者 keyDown。
- **模拟聚焦**：`window.makeKeyAndOrderFront(nil)` → `window.makeFirstResponder(field)` →
  取 `field.currentEditor() as? NSTextView`，并断言 `window.firstResponder === editor`（字段编辑器真的是第一响应者）。
  选区用 `editor.setSelectedRange(...)`，打字用 `editor.insertText(_:replacementRange:)`（和输入法上屏同一个方法）。
- **模拟按键**：`NSEvent.keyEvent(..., windowNumber: 目标窗口.windowNumber, characters:…)`，再 `NSApp.sendEvent`。
- **剪贴板不碰用户的**：文本框的标准动作只认 `NSPasteboard.general`，测试期间把 `+[NSPasteboard generalPasteboard]`
  换成私有板子（`ScratchPasteboard`，手法同 `AppKeyRoutingTests` 的 `ErrandTestTerminateHook`），用完还原；
  列表命令的板子是**另一个**私有板子（`handler.pasteboard`）。两条路分得开：文本拷贝进前者、列表拷贝进后者。
- **设置窗口注入 `secrets: InMemorySecretStore()`**（coordinator 补充约束）：默认参 `KeychainSecretStore()`
  会读用户真钥匙串，ad-hoc 重签的嵌套宿主里还会弹授权框。窗口是同一个 `SettingsWindowController`、同一组页。
- **不用 `requireAwakeDisplay`**：这一组不量行高／像素、不等动画，按键按 `windowNumber` 找窗口。
  醒屏（`dict_locked=0 asleep=0`）12/12 绿、锁屏（`dict_locked=1`，caffeinate 热身）14/14 绿，断言一个字没改。

| 用例 | 钉住什么 | 修复前 |
| --- | --- | --- |
| `testCommandCInSettingsCopiesTheSelectedTextNotTheSelectedToDo` | 设置 ⌘C 拷贝选中文字，列表板子空、无「已拷贝」 | 红 |
| `testCommandVInSettingsPastesIntoTheFieldNotTheList` | 设置 ⌘V 粘进文本框，主列表不新建任务 | 红 |
| `testCommandXInSettingsCutsTheSelectedText` | 设置 ⌘X 剪掉选区，不删任务 | 红 |
| `testCommandAInSettingsSelectsTheWholeField` | 设置 ⌘A 全选文本，列表选中项不变 | 红 |
| `testCommandZInSettingsUndoesTypingInTheField` | 设置 ⌘Z 文本内撤销，库的撤销历史不动 | 红 |
| `testTextKeysInTheQuickAddPanelStayInThePanel` | 快速添加 ⌘C／⌘V 归面板，不建任务、面板不关 | 红 |
| `testCommandCInTheQuickFindPanelCopiesTheQuery` | 快速查找 ⌘C 拷贝查询文字 | 红 |
| `testCommandCInTheListStillCopiesTheSelectedToDos` | **主窗口**列表 ⌘C 仍拷贝选中任务 | 绿 |
| `testCommandVInTheListStillPastesToDos` | **主窗口**列表 ⌘V 仍粘出任务 | 绿 |
| `testCommandZInTheNotesEditorIsStillTextUndoNotALibraryUndo` | **主窗口**备注 ⌘Z 仍是文本内撤销（UX12） | 绿 |
| `testPlainDeleteInSettingsDeletesACharacterNotTheSelectedToDo` | 设置里 ⌫ 只删字，不触发 `todo.delete` | 绿 |
| `testCommandKeysOfErrandStillDoNothingInSettings` | 设置里 ⇧⌘R 不落主窗口选中项 | 绿 |
| `testCommandWStillClosesTheSettingsWindowItself` | ⌘W 仍关按键所在的窗口 | 绿 |
| `testCommandCInTheHelpWindowStillDoesNothing` | 帮助窗口 ⌘C 前后都不做事 | 绿 |

**备注 ⌘Z 那条的观测限度（说明，不是放宽断言）**：测试进程是非激活应用，`NSApp.keyWindow` 恒为 nil，
主窗口那条 `sendAction(to: nil)` 在进程里找不到响应者——**这是宿主的限制，不是产品行为**。
所以这条钉的是能钉的三件事：焦点上下文 `isTextEditing == true`、`dispatch(⌘Z, context) == .text`（UX12）、
按下之后 `store.revision` 与撤销历史一个都没变、备注文字没被任何列表命令碰过。
它在变异 M3 下会红（见 §5），说明这条守卫是活的。

## 5. 变异证据（3 处，每处红 → 还原绿）

都在最终 HEAD 上重跑过一遍；每次改完跑 `--filter ErrandAppTests.NonRoutedTextKeyTests`，随后原样还原。

| 变异 | 改法 | 结果 |
| --- | --- | --- |
| **M1 交回菜单匹配** | 非路由窗口的文本键 `return super.performKeyEquivalent(with: event)` | **7 红**／7 绿。设置 ⌘C/⌘V/⌘X/⌘A/⌘Z、快速添加、快速查找全红；⌘Z 那条还抓到 `store.history.undoCommandID` 从 `todo.create` 变成 `nil`——**库的撤销真的被弹了**，正是 brief 担心的误触发 |
| **M2 目标写死第一响应者** | `NSApp.sendAction(action, to: window?.firstResponder, from: nil)` | **2 红**／12 绿。`-[NSTextView undo:] unrecognized selector`、`-[NSPanel copy:] unrecognized selector`——证明必须沿响应链走 |
| **M3 文本键抢在路由器前面** | 把文本分支挪到 `router.owns` 之前，主窗口也走它 | **1 红**／13 绿。备注 ⌘Z 那条：文字真的被撤销了（`""` ≠ `"带水壶"`），证明主窗口路径被守住 |

还原后 14/14 绿（`git status` 干净）。

## 6. 验证

屏幕状态探针 `/tmp/lockcheck2`（直接执行）：整段验证期间 **`dict_locked=1 asleep=0`**（锁屏、屏幕亮着，
`caffeinate -d -i -m -s` 顶着）。第一轮串行开始时屏幕还醒着，中途熄过一次（`asleep=1`），之后一直用
`caffeinate -d` 顶住；最终两趟都是 `dict_locked=1 asleep=0`。

Core（**零改动**，`git diff c4e9a0f HEAD -- core` 为空）：

- `cargo test --no-fail-fast`：退出码 0，**870 passed / 0 failed / 4 ignored**。
- `cargo clippy --all-targets -- -D warnings`：退出码 0。
- `cargo fmt --check`：退出码 0，无输出。

绑定与冒烟：

- `scripts/csharp-binding-smoke.sh`：**99 passed**。
- `scripts/swift-binding-smoke.sh`：绿（「Swift 调用 Rust 核心成功」）。
- `scripts/app-smoke.sh`：**ok**（临时目录＋`ERRAND_DATA_DIR`／`ERRAND_WIDGET_DIR`，`open -g -n` 不抢前台；
  写入／复核、后台启动、第二实例交接、两库并存、重启恢复窗口全过）。没碰 `~/Applications/Errand.app`
  与用户的 `~/Library/Application Support/Errand`。

Swift（`apps/macos`，最终 HEAD）：

- **串行整趟** `SWIFT_TEST_SERIAL=1 SWIFT_TEST_TIMEOUT=900 scripts/swift-test.sh`：
  **1866 passed / 91 skipped / 1 failed**。91 是锁屏预期值（`requireAwakeDisplay` 自跳过），取自逐用例日志。
  唯一的红是 `AppLookTests/testTheMainWindowAndCards`，**不是这次改动引起的**，见下。
- **并行整趟** `scripts/swift-test.sh --parallel --num-workers 8 --skip ErrandAppTests.MultiTagFilterTests
  --skip ErrandAppTests.AppLookTests/testTheMainWindowAndCards`：退出码 0，**1936 个用例跑完无红**；
  补跑串行专用的 `ErrandAppTests.MultiTagFilterTests` **15/15 绿**。
  （不跳过那条挂住的用例时，并行整趟 1937 个用例只有它一条红，其余全绿。）
- 新增用例单独跑：**14/14 绿**。

### 6.1 那条红：`AppLookTests/testTheMainWindowAndCards`（环境问题，base 上一样红）

- 现象：`XCTAssertEqual failed: ("15") is not equal to ("0")` ＋ 一堆「X did not run」。
  15 是嵌套宿主被 `AppLookHost` 自己的 **120s 看门狗 SIGTERM**（不是断言失败）。
- **base 复现**：把 `CommandMenu.swift` 换回 `c4e9a0f` 的版本后单跑这条，同样 128s 超时，
  卡在同一个用例 `AreasThingsTests/testTheSettingIsInGeneral`。与 N62 无关。
- **采样定位**（`sample <嵌套 xctest pid> 5`，进程命令里含 `errand-xctest-`）：

  ```
  SettingsWindowController.init(...)            SettingsWindow.swift:149
  SettingsWindowController.jiraPane()           SettingsWindow.swift:673
  SettingsWindowController.refreshJira()        SettingsWindow.swift:686
  KeychainSecretStore.get(service:account:)     SecretStore.swift:79
  SecItemCopyMatching → … → CSSM_DecryptDataFinal → mach_msg   ← 等 securityd
  ```

  `SecurityAgent` 进程在跑：授权弹窗弹出来了，**锁屏下没人能点**。
  `AppLookHost` 把 xctest 拷一份 ad-hoc 重签（新 cdhash），而这条用例构造 `SettingsWindowController`
  用的是默认 `KeychainSecretStore()`，于是去读用户真钥匙串里的 Jira token → 授权框 → 挂住。
  同一个用例在普通宿主里 0.2s 通过。
- **要清掉它**：需要用户醒屏解锁后在授权框点「始终允许」（Jira 之后可能还有 Teams）。
  我不代点安全弹窗。coordinator 已另开 N66 修既有 15 处测试读真钥匙串的问题；
  N62 的新测试按补充约束一律注入 `InMemorySecretStore()`，不添新的坑。

## 7. 提交

Base `c4e9a0f`（不含）→ `HEAD`：

| commit | 内容 |
| --- | --- |
| `f75bfbb` | Task 1：14 个用例钉住现状（红 6／绿 6，含临时探针；探针随后删） |
| `1a42c0e` | Task 2：非路由窗口的标准文本键沿按键窗口的响应链发标准动作（红转绿 12/12） |
| `1d84d02` | 补快速查找／帮助窗口对照；去掉不必要的醒屏跳过（两种屏幕状态实测） |
| `67f97e0` | 新测试的设置窗口注入 `InMemorySecretStore`（coordinator 补充约束） |
| （本报告） | `apps/macos/N62-REPORT.md` |

未 push、未 merge。

## 8. 留给 coordinator

1. **合并检查要醒屏跑**：那条 `AppLookTests` 的红是钥匙串授权框，锁屏下必然复现（base 也一样）。
   要么请用户点「始终允许」，要么等 N66 把既有测试的 secrets 注入补上。
2. N62 只碰 `ErrandMainMenu.performKeyEquivalent` 一处；主窗口按键、keymap 显示、Edit 菜单结构都没动。