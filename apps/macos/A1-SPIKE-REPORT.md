# A1 ③④ 验证报告：.app、NSPanel 快速添加、系统预约通知

分支 `w-a1-app`（从 `a1-macos-spike` 分出）。测试环境：macOS 27.2（Darwin 27.2.0），arm64，Swift 6.4.4。

## 1. 产物与入口

| 内容 | 位置 |
|---|---|
| 组装 .app | `scripts/build-app.sh` → `apps/macos/build/DaybookSpike.app`（已加进 `apps/macos/.gitignore`） |
| 面板状态机（纯 Swift） | `Sources/DaybookPlatform/QuickAddState.swift` |
| 通知请求构建、`daybook://` 链接、权限映射（纯 Swift） | `Sources/DaybookPlatform/ReminderRequest.swift` |
| NSPanel 控制器 | `Sources/DaybookPlatform/QuickAddPanel.swift` |
| Carbon 全局快捷键 ⌃⌥Space | `Sources/DaybookPlatform/GlobalHotKey.swift` |
| 系统预约 + 通知代理 | `Sources/DaybookPlatform/ReminderScheduler.swift` |
| 验证 App | `Sources/DaybookSpike/main.swift`，结果写进 `~/Library/Logs/DaybookSpike.log` |

验证 App 的几种模式（都用 `open -g` 在后台启动，不抢前台）：

```sh
open -g apps/macos/build/DaybookSpike.app                                  # 主窗口，⌃⌥Space 唤起快速添加
open -g -W apps/macos/build/DaybookSpike.app --args --measure-quickadd 21  # 测面板显示耗时后退出
open -g apps/macos/build/DaybookSpike.app --args --schedule-reminder 60    # 建任务、预约 60 秒后的通知后立即退出
open -n -g -W apps/macos/build/DaybookSpike.app --args --status            # 打印权限和待触发预约后退出
```

## 2. 完成标准与证据

### 2.1 `swift test` 全过

`swift test` 每个测试 bundle 单独执行，三个 bundle 分别是：

```
DaybookPlatformTests.xctest  Executed 22 tests, with 0 failures (0 unexpected)
DaybookListTests.xctest      Executed 9 tests, with 0 failures (0 unexpected)
DaybookCoreTests.xctest      Executed 1 test, with 0 failures (0 unexpected)
```

一共 32 个：原有 10 个，新增 22 个。新增的测试先写，当时因为找不到 `QuickAddState` 编译失败，实现之后变绿：
- `QuickAddStateTests`（8 个）：显示请求 → 聚焦计时，编辑中再次请求显示只重新聚焦、不计时，回车去掉首尾空白后创建，空标题直接隐藏，创建失败保留输入，Esc，创建中重复回车不重复创建，隐藏状态下的事件被忽略。
- `ReminderRequestTests`（9 个）：触发分量是本地墙钟、不带时区，标识符每个任务固定，userInfo 里有 `taskID` 和 `url`，`UNCalendarNotificationTrigger` 不重复，从 userInfo 取 ID 的容错，`daybook://show` 往返与拒绝非法链接，权限映射，被拒时有给用户看的说明。
- `QuickAddPanelControllerTests`（5 个）：在真实的控制器上，经 `control(_:textView:doCommandBy:)` 发送回车 / Esc，创建走真实的 Rust 核心（`openInMemory`）。**回车之后 `core.query("inbox")` 返回 `["买猫粮"]`**，Esc 后收件箱为空，面板是 `.nonactivatingPanel` 浮动面板且能成为 key。

### 2.2 `./scripts/build-app.sh` 产出可启动的 .app

```
$ codesign -dv apps/macos/build/DaybookSpike.app
Executable=.../apps/macos/build/DaybookSpike.app/Contents/MacOS/DaybookSpike
Identifier=app.daybook.spike
Format=app bundle with Mach-O thin (arm64)
CodeDirectory v=20400 size=86314 flags=0x2(adhoc) hashes=2691+3 location=embedded
Signature=adhoc
Info.plist entries=12
TeamIdentifier=not set

$ open -g apps/macos/build/DaybookSpike.app; pgrep -lf DaybookSpike.app
89642 .../apps/macos/build/DaybookSpike.app/Contents/MacOS/DaybookSpike
日志：launched mode=interactive bundle=app.daybook.spike
      hotkey ⌃⌥Space registered
```

Info.plist 是手写的，`CFBundleIdentifier=app.daybook.spike`、`LSMinimumSystemVersion=13.0`、`NSPrincipalClass=NSApplication`，另外注册了 `daybook` URL scheme。脚本用 `plutil -lint` 和 `codesign --verify --strict` 自检。没有安装任何工具。

### 2.3 快速添加：显示耗时

面板在启动时创建一次，之后只做 `orderFrontRegardless` / `makeKey` / `orderOut`。计时从调用 `requestShow` 开始，测两个值：
- **focus**：到面板成为 key、输入框持有字段编辑器为止，此时按键已经会进到输入框。这就是"成为第一响应者"。
- **painted**：到下一轮主线程循环为止，AppKit 在这之前提交这一帧的绘制，是"看到面板"的上限估计。

`--measure-quickadd 21`：连续显示 / 隐藏 21 次，第一次单列：

| | focus | painted |
|---|---|---|
| 第 1 次（首次上屏） | 27.53ms | 48.05ms |
| 其余 20 次中位数 | **4.15ms** | 20.99ms |
| 其余 20 次最大值 | 7.45ms | 27.95ms |

结论：目标 < 100ms 达成，最坏的首次显示也只用了 48ms。

注意：这里测的是从 `requestShow` 起算，不包括"按键 → Carbon 回调"这一段。交互模式下，快捷键回调把 Carbon 事件时间戳（`GetEventTime`，与 `systemUptime` 同一时基）当作起点，所以真实按 ⌃⌥Space 时，日志里的数字包括了事件投递的时间。这个数字**需要用户手动按快捷键**才能得到（见 §3）。

回车创建确实写进了核心：见 §2.1 的 `testReturnCreatesTodoInCoreAndHides`。交互模式下日志还会记一行 `quickadd created id=… title=… inbox=[…]`。

### 2.4 通知

| 项 | 状态 | 证据 |
|---|---|---|
| 请求的构建（触发时间、标识符、userInfo） | **已验证** | `ReminderRequestTests` |
| 权限被拒时给出明确状态 | **已验证** | 见下方日志 |
| `daybook://show?id=` 回跳到运行中的应用 | **已验证** | `open -g 'daybook://show?id=0193f1a2-…'` → 日志 `opened from url taskID=0193f1a2-7b3c-7def-8123-456789abcdef` |
| 预约成功（`getPendingNotificationRequests`） | **未验证：被权限挡住** | 本机对 `app.daybook.spike` 的通知权限是 denied |
| 退出后到点弹出 | **需要用户手动验证** | — |
| 点击通知冷启动应用并读到任务 ID | **需要用户手动验证** | — |

权限被拒时的实际输出：

```
launched mode=scheduleReminder(seconds: 60) bundle=app.daybook.spike
reminder NOT scheduled: 通知权限被拒绝，提醒不会弹出。请在 系统设置 › 通知 › DaybookSpike 中允许通知。
pending (0): []

launched mode=status bundle=app.daybook.spike
authorization=denied raw=1
pending (0): []
```

为什么是 denied：第一次运行时系统弹出了权限请求，`requestAuthorization` 一直挂着等用户回答。我测试时停掉了那个进程，之后系统就把这个 bundle 记成了 denied（`raw=1` 就是 `UNAuthorizationStatus.denied`，不是未知状态的兜底）。这也说明：**权限请求可能无限期挂起**。现在等待授权时会写日志并在界面上显示"等待通知授权"，不会静默卡住。

点击回跳用的是**通知代理的 `didReceive`**。`ReminderScheduler` 在构造时就成为 `UNUserNotificationCenter` 的代理，而构造发生在 `app.run()` 之前，所以点击通知冷启动应用时，系统在启动过程中投递的这次回调不会丢。userInfo 里同时带了 `url: daybook://show?id=…`，正式版可以把两条入口汇到同一个处理函数（`DeepLink.taskID(from:)`）。

## 3. 需要用户手动执行的步骤

1. 系统设置 › 通知 › DaybookSpike → 打开"允许通知"，样式选"横幅"或"提醒"。这个 App 已经请求过一次权限，所以应该在列表里；系统不会再弹出请求，只能在这里打开。
2. 预约并退出：
   ```sh
   : > ~/Library/Logs/DaybookSpike.log
   open -g apps/macos/build/DaybookSpike.app --args --schedule-reminder 60
   sleep 5; cat ~/Library/Logs/DaybookSpike.log
   pgrep -lf DaybookSpike.app || echo "已退出"
   ```
   预期日志：`reminder scheduled id=daybook.reminder.<uuid> taskID=<uuid> …`，以及 `pending (1): ["daybook.reminder.<uuid> taskID=<uuid> nextFire=…"]`（这一行就是 `getPendingNotificationRequests` 的输出），然后是 `quitting after schedule`，`pgrep` 显示已退出。
3. 等待约 60 秒，确认应用没在运行时通知照样弹出。
4. 点击通知：应用应该被启动，日志里出现 `opened from notification taskID=<uuid>`，并且与第 2 步的 taskID 相同。主窗口会显示"从通知打开：<uuid>"。
5. 快捷键延迟：`open -g apps/macos/build/DaybookSpike.app`，在别的应用里按几次 ⌃⌥Space，输入文字按回车或 Esc。日志里的 `quickadd shown: request→focus …` 从按键时刻算起；同时确认按快捷键时当前应用没有被切走（菜单栏仍是原来的应用）。

## 4. 未解决的问题

1. **预约成功和退出后弹出都还没在本机验证过**，被通知权限挡住了，要等用户按 §3 操作。
2. **核心只有内存库**（`openInMemory`）。冷启动后读到的只是通知里的任务 ID，任务本身已经不在了。"点击回跳到任务"的后半段（按 ID 定位并展开）要等核心提供持久化的 `open(path:)` 才能验证。
3. 标识符目前是 `daybook.reminder.<taskID>`，一个任务只有一个预约。重复任务的期次键（design.md §4.6"稳定实体/期次键"）要等 ReminderPlanner 的接口定下来再加。
4. 平台的预约容量（design.md §4.6"按最近时间填充平台实测容量"）没有测。macOS 每个应用待触发预约的上限一般认为是 64 条，需要在 M0 的预约容量测试里实测。
5. 没有测"按键 → Carbon 回调"这一段，以及有其他全屏应用 / 多个显示器时的表现。
6. Ad-hoc 签名的 .app 每次重新构建，cdhash 都会变。系统的通知权限是按 bundle ID 记的，不受影响；但如果以后要用辅助功能这类按代码签名记的权限，开发版就得用稳定的签名身份。
7. 测量时面板会拿走键盘焦点约 5 秒（21 次 × 250ms）。它是非激活面板，前台应用不会变，但这段时间里的按键会进到面板。

## 5. 对 docs 的修改建议（未改动 docs/）

- **design.md §4.5**：把"100ms 内可输入"写成可测的定义，例如"从快捷键事件时间戳到面板为 key 且输入框持有字段编辑器"。本次实测中位数 4ms、首次 28ms。另外补一句：面板必须是 `.nonactivatingPanel`，并重写 `canBecomeKey`（无边框面板默认不能成为 key），`hidesOnDeactivate = false`。
- **design.md §4.6**：
  - 写明点击通知的入口：用 `UNUserNotificationCenterDelegate.didReceive`，代理必须在 `applicationWillFinishLaunching` 之前设置，否则冷启动时这次点击会丢；userInfo 同时带 `daybook://show?id=`，与 §9.1 的外部入口共用解析。
  - 补充权限状态：`notDetermined` 时的请求可能无限期挂起，界面要显示"等待授权"；`denied` 时显示未覆盖并引导去系统设置（和现有的"显示未覆盖数量"合并）。
  - 触发分量用不带时区的本地墙钟 `DateComponents`，与"按本地墙钟时间重算"一致，时区变化时由对账重算。
- **design.md §6**：仓库结构写的是"`apps/macos/` Xcode 工程"，实际是 SwiftPM 包加 `scripts/build-app.sh`，建议更新，或者注明"正式发布时再生成 Xcode 工程"。`Platform/` 现在叫 `Sources/DaybookPlatform`。
- **design.md §10**："系统预约通知"一行的验证方式可以写明"需要人工授权和点击，不能进 CI；CI 只跑请求构建与权限映射的单测"。
- **requirements.md §7 A1**：完成标准里可以注明"通知退出后弹出 / 点击回跳需要人工验证"。
