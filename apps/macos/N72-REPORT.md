# N72：启动时 AppKit 布局递归警告 —— 排查结论

分支 `w-n72`，基 `main`（`6d9d0b1`，已含 N71）。对应 open 待办
`01a2c5d2-e37c-76bb-be47-befbf2c6ebc5`。

## 0. 结论（先说结果）

**警告不是我们那 7 处 `layoutSubtreeIfNeeded()` 调用点造成的。重入的两侧都是 AppKit 自己。**
生产代码**零改动**（`git diff main..HEAD` 只有一份报告）。

- 启动时确实有重入，而且能稳定复现：满库一次启动 **58 次**，**空库也有 16／8 次**
  「在布局 pass 中又调 `layoutSubtreeIfNeeded`」。
- 这 58 次的**直接调用方全部是 AppKit**（`-[NSTableRowData _updateKeyViewLoopForRowView:]`
  那一路）。我们的代码只是调了两个再普通不过的 AppKit API：
  `NSWindow.setContentSize(_:)`（42 次）和 `NSSplitView.setPosition(_:ofDividerAt:)`（16 次）。
- **把 `MainWindowController.swift:368` 那一行整行删掉，重入次数还是 58 —— 一次都不少。**
  这是「改我们这 7 处没用」的直接反证（§5 实验 1）。
- 另外两个能想到的抑制手段也都无效：等价换成 `setFrame(display: false)`（实验 2）、
  关掉 `autorecalculatesKeyViewLoop`（实验 3），都还是 58。
- 本机 macOS 27.2.1 上，AppKit 对这条路径**根本不打印那句软警告**：所有 trial、所有测试跑、
  以及全系统 4 天统一日志检索，`not legal to call` 命中 **0**。

按任务书「若调查结论是『警告来自系统组件／benign、无法在不改行为下消除』，如实给出证据与结论，
不要硬改」——这里就是那种情况，所以没有硬改。

**因此没有「修复前／修复后」的警告对比可给**：一来生产代码零改动，二来这句警告在本机
macOS 27.2.1 上本来就不出现（上面那条 0 命中）。能给的是「重入本身」的前后对比，
即 §5 三个实验：动我们的代码、换等价 API、关自动 key view loop，重入次数都纹丝不动。

## 1. 警告原文（从 AppKit 二进制取到，不是猜的）

AppKit 在 dyld 共享缓存里，磁盘上没有独立可执行文件。先从缓存里定位到含该选择器的分片，
再 `strings` 取出原文：

```sh
cd /System/Volumes/Preboot/Cryptexes/OS/System/Library/dyld
grep -a -l 'layoutSubtreeIfNeeded' dyld_shared_cache_arm64e*
#  → dyld_shared_cache_arm64e.03 / .26.dyldreadonly / .65 / .81.dyldlinkedit
strings -a dyld_shared_cache_arm64e.03 | grep 'layoutSubtreeIfNeeded'
```

取出两条，第一条就是待办说的那句：

```
It's not legal to call -layoutSubtreeIfNeeded on a view which is already being laid out.
If you are implementing the view's -layout method, you can call -[super layout] instead.
```

```
Warning: -layoutSubtreeIfNeeded for %{public}@ has continued for %ld iterations because
-updateConstraints and/or -layout has kept the layout or constraints dirty.
This problem should be fixed.  Future iterations will be artificially limited.
```

第二条是「布局一直脏」的另一回事，本任务不涉及（我们的 `layout()` 覆写里改约束常数那几处
属于它，见 §7）。

## 2. 怎么复现的（以及早期那批 0 读数为什么不算数）

trial 一律隔离库、`open -n -g`，不抢前台：

```sh
open -n -g <copy>/Errand.app --env ERRAND_DATA_DIR=<tmp>/data \
     --env ERRAND_WIDGET_DIR=<tmp>/widgets --stderr <tmp>/p1.log
```

用**拷贝**而不是直接跑 `~/Applications/Errand.app`：收尾要 `pkill -f <binary>`，
路径不唯一就会连用户自己正在跑的那个 Errand 一起杀掉。

行数决定重入的**次数**，但不决定有没有：

| 库 | 首趟启动 | 恢复趟 |
| --- | --- | --- |
| 空库（0 条） | 16 | 8 |
| 63 条任务／9 个项目／4 个领域（项目带多行备注） | 58 | 58 |

空库那 16／8 次：恢复趟 8 次全是链 A（根在 `MainWindowController.init`）；首趟 16 次里
8 次是链 A，另外 8 次栈上**连一个 Errand 帧都没有**——第一个非 AppKit 帧是 `QuartzCore`，
即 CoreAnimation 提交时驱动的那趟布局。满库的 58 次＝链 A 42 ＋ 链 B 16。
行数多则 `NSTableView` 在布局中要现建的行视图多，重入次数就多。

> **一处要更正的中间读数**：排查早期我用过一版只 hook `-[NSView layout]` 的探针，
> 在小库 trial 上读到 0 次，当时以为「小库不复现」。那是**探针的盲区**——
> `NSTableView` 覆写 `layout` 且不调 `super`，只数 `NSView.layout` 会整趟漏掉。
> 补上私有布局驱动 hook（§3）之后重测，空库也有 16/8 次。
> 报告里采用的是补全后的读数；早期那批 0 不作为「没有重入」的证据。

AppKit 的软警告走 os_log，不进 `errand.log`，也不进 `--stderr`；所以取证分两路：
`--stderr` 收我们自己的标记，`/usr/bin/log show --predicate 'processID == <pid>' --debug --info`
收系统日志。

## 3. 定位手段：布局深度探针（不是靠猜，也不是靠警告本身）

因为本机 AppKit 压根不打印那句警告，光等警告等不到。所以在**临时**探针里 swizzle 三个入口，
自己数布局深度，凡是在布局 pass 中调 `layoutSubtreeIfNeeded` 就记一次并打全栈：

| hook | 作用 |
| --- | --- |
| `-[NSView layout]` | 常规布局回调 |
| `-[NSView _layoutSubtreeWithOldSize:]` | AppKit 的递归布局驱动。**必须有这个**：`NSTableView` 覆写 `layout` 且不一定调 `super`，只数 `NSView.layout` 会漏掉整趟 pass |
| `-[NSView layoutSubtreeIfNeeded]` | 深度 > 0 时判定重入，打栈 |

探针自证有效（两条临时用例，跑完已删）：

- `layout()` 里调 `layoutSubtreeIfNeeded()` → 命中；
- `layout()` **不调 `super`** 的同样写法 → 也命中（证明私有驱动那个 hook 真的补上了盲区）。

两条都 `passed`，栈里能看见 `ReentrantView.layout` / `NoSuperView.layout`。

> 探针、7 个候选点的临时标记、`init` 各步的临时标记、三个实验开关、两条自证用例
> **全部已删干净**：`git status` 空，全仓 `grep N72Probe\|N72PROBE\|N72INIT\|N72SIZE\|N72AFTER\|N72HIT\|ERRAND_N72\|ErrandMainN72Probe` 零命中。

## 4. 两条完整调用链（证据）

### 链 A —— 42 次，根在 `MainWindowController.init` 的 `setContentSize`

`MainWindowController.swift:202` `window.setContentSize(Self.defaultContentSize)`：

```
ErrandApplication.applicationDidFinishLaunching
  → ErrandApplication.launch()
    → MainWindowController.init(store:localizer:dispatcher:defaults:frameAutosaveName:releasesOnClose:)
      → -[NSWindow _setFrameCommon:display:fromServer:]
        → -[NSWindow _oldPlaceWindow:fromServer:]
          → -[NSWindow(NSConstraintBasedLayoutInternal) _layoutViewTree]
            → -[NSView layoutSubtreeIfNeeded]            ← 外层，AppKit 自己调的
              → -[NSView _layoutSubtreeIfNeededAndAllowTemporaryEngine:]
                → -[NSView _layoutSubtreeWithOldSize:] …（递归若干层）
                  → -[NSTableView layout]
                    → -[NSTableRowData updateVisibleRowViews]
                      → _updateVisibleRowEntries → _addRowViewForVisibleRow:
                        → _preparedRowViewForRow:storageHandler:
                          → -[NSTableRowData _initializeRowView:atRow:]
                            → -[NSTableRowData _updateKeyViewLoopForRowView:]
                              → -[NSView layoutSubtreeIfNeeded]   ← 重入，也是 AppKit 自己调的
```

重入视图：`TaskTableRowView`（列表的行视图）。

### 链 B —— 16 次，根在 `setSidebarWidth` 里的 `setPosition`，**不是**我们那行布局

`MainWindowController.swift:367` `split.splitView.setPosition(clamped, ofDividerAt: 0)`：

```
ErrandApplication.restoreWindows(store:)
  → MainWindowController.setSidebarWidth(_:)
    → -[NSSplitView setPosition:ofDividerAtIndex:]        ← 第 367 行
      → -[NSSplitView _doConstraintBasedPresentDividerDragResult:withParams:]
        → -[NSView layoutSubtreeIfNeeded]                 ← 外层，AppKit 在 setPosition 内部调的
          → …（同上递归）
            → -[NSTableView layout] → … → _updateKeyViewLoopForRowView:
              → -[NSView layoutSubtreeIfNeeded]           ← 重入
```

**注意顺序**：这 16 次全部发生在第 367 行 `setPosition` **内部**，也就是在第 368 行
我们自己的 `layoutSubtreeIfNeeded()` **之前**。等走到 368 行时布局已经干净，那一行是空转。

### 逐步计数（同一次启动，标记与命中交错的实际输出）

```
N72PROBE installed
N72INIT contentViewController before hits=0
N72INIT setContentSize        before hits=0
   (42 hits)                                  ← 全在 setContentSize 里面
N72SIZE after={{0, 0}, {960, 640}} hits=42
N72INIT setFrameUsingName     before hits=42
N72INIT center                before hits=42
N72INIT setFrameAutosaveName  before hits=42
N72INIT sidebarSelect         before hits=42
N72INIT refreshToolbarEnd     before hits=42
N72PROBE QAP388-resize                        ← QuickAddPanel.swift:388
N72PROBE QAP388-resize
   (16 hits)                                  ← 全在 setPosition 里面
N72AFTER setPosition hits=58
N72PROBE MWC368-setSidebarWidth               ← MainWindowController.swift:368，此后 0 次
```

## 5. 七个候选点逐一排除

| 候选点 | 启动时会不会跑 | 是不是重入的调用方 |
| --- | --- | --- |
| `ErrandList/TaskListView.swift:1113`（`visible(_:)`） | 不跑（命令弹窗才走） | 否 |
| `ErrandList/TaskListView.swift:1155`（`focusTagField`） | 不跑（卡片里编辑标签才走） | 否 |
| `ErrandList/TaskListView.swift:1244`（`focusDateField`） | 不跑（卡片里编辑日期才走） | 否 |
| `ErrandPlatform/QuickAddPanel.swift:388`（`resize`） | **跑 2 次**（面板构造时） | 否，两次都在任何命中之后/之外，自身不产生重入 |
| `ErrandApp/MainWindowController.swift:368`（`setSidebarWidth`） | **跑 1 次** | 否，16 次命中在它**之前**就发生完了；删掉它仍 58（实验 1） |
| `ErrandApp/DatePicker.swift:302`（`resize`） | 不跑（日期选择器才走） | 否 |
| `ErrandApp/RepeatPickerController.swift:191`（`preferredSize`） | 不跑（重复弹窗才走） | 否 |

三个反证实验（都在临时探针包上跑，同一个隔离库、同一条恢复路径，各两趟启动）：

| # | 改动 | 窗口几何 | 重入次数 |
| --- | --- | --- | --- |
| 1 | **删掉** `MainWindowController.swift:368` 整行 | 不变 | **58**（与基线一模一样） |
| 2 | `setContentSize` 换成等价的 `setFrame(frameRect(forContentRect:), display: false)` | `{{0,0},{960,640}}`，与基线逐字相同 | **58** |
| 3 | `window.autorecalculatesKeyViewLoop = false` | 不变 | **58** |

实验 1 直接说明：动我们那 7 处消不掉它。
实验 2 说明：不是 `display: true` 惹的，`NSWindow` 改 frame 本身就会同步铺布局。
实验 3 说明：连关掉自动 key view loop 都拦不住 `_updateKeyViewLoopForRowView:`，
应用侧没有开关能压住它。

## 6. 为什么不改代码

能想到的「修法」都要动可见行为，任务书明令禁止：

- **把 `setContentSize` 挪到装 `contentViewController` 之前**：`MainWindowController.swift:200`
  的注释写明了为什么要放在后面——装内容视图时窗口会按内容调整尺寸，所以先定回默认尺寸。
  挪前面就改了这个顺序，最终窗口尺寸会变。`WindowFrameTests` 正是为这类事故立的。
- **关 `autorecalculatesKeyViewLoop`**：改 Tab 顺序（可见行为），而且实验 3 证明根本无效。
- **延迟 `setSidebarWidth` 的定宽**：改侧边栏恢复宽度（Review Focus 2），而且实验 1 证明无效。
- **吞日志**：任务书 Review Focus 3 明确禁止，也不是真修。

所以按任务书的出口条款：如实给证据与结论，不硬改。

## 7. 顺带查清、但**没有**动的东西

我们的 `layout()` 覆写里有几处在布局中改约束常数：
`ProjectHeaderFields.layout()` / `ProjectNotesView.layout()` → `onHeightChange` → 改 `constant`；
`RowBadges.layout()`（卡片标签行）改 `height.constant`。
这属于 §1 第二条警告（「布局一直脏」）那一类，**不是**本待办说的那条，而且本次所有跑里
那条警告也一次没出现。不在本任务范围，一处没动。

## 8. 回归测试：诚实说明

**没有修复点，所以没有「钉住修复」的测试可加。** 不编假测试。

考虑过、但判定不该加的两种：

- **钉「AppKit 会内部重入 58 次」**：那是钉系统行为，跨 OS 版本就碎，属于任务书说的脆弱测试。
- **把布局深度探针（swizzle `NSView.layout` / 私有 `_layoutSubtreeWithOldSize:`）长期留在测试里**：
  依赖私有 API 与其 ABI，正是任务书要避免的脆弱做法。它作为**一次性排查工具**很合适，
  作为常驻断言不合适。所以用完删掉，只在报告里留下方法与结论。

实际做的验证是「行为没变」这一侧：生产代码零改动，既有行高、侧边栏宽度、面板/选择器布局的
断言**一条没改、一条没删、一处没放松**，全量测试照跑（§9）。

## 9. 测试

清干净插桩之后，在**干净树**上跑的合并门（`/tmp/n72/gate.sh`，每趟前后都记屏幕状态）：

| 跑批 | 结果 | 屏幕（前/后） |
| --- | --- | --- |
| 串行醒屏第 1 趟 | **2060 passed / 0 failed / 68 skipped**，exit 0 | `dict_locked=false asleep=0` / 同 |
| 串行醒屏第 2 趟 | **2060 passed / 0 failed / 68 skipped**，exit 0 | `dict_locked=false asleep=0` / 同 |
| 并行 | **2113 ＋ 15 串行补跑，零红**，exit 0 | `dict_locked=false asleep=0` / 同 |

- 68 skipped 的构成：**67 个截图探针 ＋ 1 个 `DisplayGuardTests.testTheSkipCarriesTheReason`**。
- **`needs an awake, unlocked display` 跳过 0 次**（两趟都是），即没有用例因为锁屏/熄屏被跳掉。
- 与 N71 的醒屏基线逐项相同（2060／68／0，并行 2113＋15）。
- 两趟串行里 `not legal to call` 命中 **0**。

排查过程中还跑过两趟带插桩的全量串行（2057/0/72 那趟屏幕中途锁了，多跳的 4 个正是
`ThingsLayoutTests` 三个 ＋ `TagEditorTests` 一个醒屏用例——**那趟不作为合并门**，
上面的干净树双跑才是）。

`scripts/swift-test.sh` 用法照旧：`SWIFT_TEST_SERIAL=1 SWIFT_TEST_TIMEOUT=900`。

## 10. 副作用与清理（如实记录，含一处失误）

- **core 零改动**：`git diff main..HEAD -- core/` 空。没碰 Rust，clippy/fmt/cargo 未跑。
- **l10n 零改动**：本任务不碰文案。
- **真钥匙串零触碰**：trial 库没有配任何集成，启动路径不读钥匙串（`SettingsWindowController`
  只在打开设置时才建）。
- **没抢前台**：所有 trial 都 `open -n -g`；不 `makeKey`/`activate` 用户窗口。
- **变异测试**：生产代码零改动，没有可变异的目标，未跑。
- **失误：短暂覆盖了用户两个窗口自动保存偏好键，已按原值逐字恢复。**
  早期给 trial 库灌数据的三个脚本（`probe.sh` / `seed2.sh` / `seed3.sh`）用的是**未插桩**的
  应用拷贝，且 `open` 时漏了 `--args --no-window-state`，于是那几趟按正式启动写了
  `NSWindow Frame ErrandMain` 与 `NSSplitView Subview Frames ErrandMain.split`。
  跑 trial 前我读过这两个键并留了快照，发现后按快照恢复：

  ```
  NSWindow Frame ErrandMain = "75 89 951 591 0 0 1512 949 "
  NSSplitView Subview Frames ErrandMain.split = (
      "0.000000, 0.000000, 200.000000, 591.000000, NO, NO",
      "201.000000, 0.000000, 750.000000, 591.000000, NO, NO")
  ```

  现已逐字恢复并核对。插桩包用的是独立自动保存名 `ErrandMainN72Probe`，它留下的两个键
  （`NSWindow Frame ErrandMainN72Probe`、`NSSplitView Subview Frames ErrandMainN72Probe.split`）
  已删除，域里 `N72Probe` 零命中。
  其余键核对过没被动：`lib-*/calendar.enabled` 那 5 个按库路径 SHA256 前缀命名的键，
  逐个和本轮所有 trial 库路径算出的摘要比对，**无一匹配**（是早先任务留下的）；
  `quickAdd.hotKey.skipped` 只由 `skipFirstRecording()` 写，产品代码里没有调用方，
  trial 没有交互，不会写它。
  用户自己那个 Errand 进程（pid 30919）全程没动过，窗口也没被挪。

## 11. 没做的事

不安装、不 push、不合并、不抢前台。装与合并由协调员醒屏核验后统一做。