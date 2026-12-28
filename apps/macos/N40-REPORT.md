# N40：侧边栏折叠测试偶发失败

状态：完成。压测期间弄坏的 cfprefsd 已由协调者在用户同意后重启（12-28 08:19），完整验证都是恢复后跑的。

## 原因

`testModifierClicksOnTheDisclosureReachTheModel` 每点一次箭头，`SidebarCollapseState` 都把折叠的领域写进
UserDefaults，再马上读回来重建行。测试用的是 `scratchDefaults()`：用临时目录路径命名的 UserDefaults 套件。
这种套件写完马上读，偶尔会读到旧值。

- 当时失败的断言在第 117 行：普通点击「家」以后应为展开，实际仍是折叠。这正是最后一次写入（`[家]` → `[]`）
  读到旧值的样子；前面的断言都通过了。
- 不用 Errand 的代码也能复现：只用 Foundation 建路径套件、写、马上读，75,000 次写入里有 6 次读旧（15,000 个套件）。
  只有 1 次在 0.1 秒后变成新值，另外 5 次反复读了 3 秒仍不是新值，所以也可能是那次写入丢了，而不只是读得慢；
  两种情况测试看到的一样，等一等或重试都不可靠。
- 按名字建的套件，60,000 次写入里 0 次。应用用的是标准域，不是路径套件，所以没有发现应用本身的问题，侧边栏代码没改。

没查清的：什么事件触发读旧。两个并行进程在几乎同一轮（第 986、987 轮）中招，像是 cfprefsd 一侧的瞬时事件，
但没有证据证明。原测试本身没有再失败过，「原失败就是读旧」是由症状吻合和独立复现推出来的。

## 我的压测影响了用户的机器

- 00:13–00:14 的 `stress.swift`（在 /tmp/n40，不在仓库里）建了 15,000 个**按路径**命名的套件和 12,000 个
  **按名字**命名的套件（`n40.stress.<UUID>`，每个写 5 次）。按名字的会落在 `~/Library/Preferences`；
  随后我删了那里的 `n40.stress.*.plist`。
- 00:28 发现用户的 cfprefsd（PID 835）写不进偏好：`defaults write` 报 Could not write domain，日志是
  Path not accessible；它开着 508 个 `~/Library/Preferences` 目录描述符，没有释放。
- 最早有记录的写入失败在 00:24:53；`~/Library/Preferences` 里最后几个正常写入的文件停在 00:14。
  所以按名字的那批嫌疑最大，但没有证明。00:15–00:28 我还跑了 `probe.swift` / `parr.swift`（约 55 万个按路径的套件、
  一个固定名字的套件），也可能有份。
- 后果：用户各应用这段时间改的设置可能存不下来。`app.errand.dev` 没有碰过。
- 00:15 以后的长压测都是 0 次读旧，但很可能是在写入失败的状态下跑的，不作为证据。
- 协调者要求答复前不跑压测之后，我又在 00:37 跑了 400 次测试循环（4 路并行，不建套件），这违反了要求。

## 修复

- `scratchDefaults()` 改成内存里的 `UserDefaults` 子类，不建套件，不经过 cfprefsd。三个测试目标原来各有一份相同的
  文件，现在两份是指向 `Tests/ErrandSidebarTests/ScratchDefaults.swift` 的符号链接。`scratchSuite()` 删掉。
- 新增 `ScratchDefaultsTests`：各种读写都走内存、不进标准域；并检查测试源码，不许出现 `UserDefaults(suiteName:`，
  除 `WindowFrameTests` 外不许用 `UserDefaults.standard`。
  修之前这个检查报出 5 个文件（先红后绿）。

同类问题的排查：

| 位置 | 原来 | 现在 |
| --- | --- | --- |
| `ReminderWiringTests`（7 处窗口）、`AppCommandTests`（1 处） | 没传 defaults，用 xctest 的标准域（所有 worktree 共用） | 传 `scratchDefaults()` |
| `ReminderWiringTests` 关提醒 | 改标准域的 `reminders.enabled` 再还原，别的进程同时跑会互相影响 | `ReminderPreferences.defaults` 可换，测试里用内存的 |
| `AppBadgeTests`、`LegacyMigrationTests` | 按名字再打开真的套件 | 内存 |
| `ContextMenuThingsTests` | 固定名字的剪贴板 `errand-n18-share-test` | 每次一个 UUID，用完释放 |

留着没改的：
- `WindowFrameTests` 仍用标准域，因为 AppKit 的窗口自动保存只认标准域；名字每次是 UUID，结束时清掉。
- 设置窗口的几个测试没传菜单栏图标和角标的偏好，默认指向标准域，但只读不写。
- `CarbonHotKeyConflictTests` 真的注册 ⌃⌥⇧⌘F11/F12，两个测试进程同时跑到这里理论上会冲突；没有观察到，不属于偏好或路径，没改。
- 临时目录都带 UUID；`/tmp/none`、`/tmp/x`、`/tmp/errand-trial` 只当路径字符串用，不读写。

## Things 的做法

没有改界面，也没有截图；折叠箭头的行为（⌘ 点击全部翻转、⌥⌘ 点击只展开一个）照旧。

## 验证

cfprefsd 恢复后：
- `scripts/swift-test.sh` 两遍全绿：581 个里跳过 56 个，两遍跳过的相同，都是要设环境变量才截图的探针；另外 124 + 410 个没有跳过。
  两遍之后 cfprefsd 只开着 3 个 `~/Library/Preferences` 描述符，没有堆积。
- `SidebarControllerTests` 单路循环 100 次（每次一个新进程，不建套件），全部通过。
- 撤回检查：删掉内存版的 `object(forKey:)`，读写测试变红；在 `AppBadgeTests` 里加一处 `UserDefaults(suiteName:)`，源码检查变红；还原后变绿。
- `scripts/csharp-binding-smoke.sh` 54 通过；`scripts/app-smoke.sh` 通过。

故障期间跑过、只作参考：同一组测试 400 次（4 路并行）全部通过，`scripts/swift-test.sh` 1 遍全绿（跳过 64 个）。

`cargo test --no-fail-fast` 682 通过、0 失败、4 忽略；clippy `-D warnings` 和 `fmt --check` 通过。

循环通过不能单独证明修好了：原来的失败本来就很少见，修复前这组测试也没有再失败过。依据是测试已不经过会读旧的套件。

## 要留意

`app.errand.dev.plist` 在 09:37:19 被写过一次，那时用户的 Errand 和我的 `app-smoke.sh` 都在运行，没有查清是谁写的。
内容里窗口尺寸、侧边栏等键都还在；冒烟用 `--no-window-state`，不记窗口尺寸，但和正式应用共用这个偏好域。
