# N1 报告：Daybook 全面改名为 Errand

基于 main 6cc91af，分支 w-n1。提交范围 `6cc91af..HEAD`（见文末）。没有 push，没有合并。

## 做了什么

| 方面 | 改动 |
|---|---|
| 用户可见 | 应用名、窗口标题、应用菜单（关于/隐藏/退出 Errand）、菜单栏图标、设置页、提示、本地化 zh-Hans/en 全部写 Errand；中文也叫 Errand，不翻译。应用名集中到 `ErrandApplication.name`，菜单和窗口标题共用。「Another Daybook is already using…」改成「Another copy of Errand is already using…」（中文「另一个 Errand 副本…」），免得读成 “a Errand”。 |
| Bundle | `app.errand.dev`，产物 `Errand.app`；`scripts/build-daybook-app.sh` → `scripts/build-errand-app.sh`；`build-app.sh`、`app-smoke.sh`、`build-xcframework.sh`、`swift-test.sh`、两个绑定冒烟、`unused-l10n-keys.py` 都改了路径和名字。 |
| 数据 | `~/Library/Application Support/Errand/errand.sqlite`，快照 `errand.sqlite.backups/`，锁 `errand.lock`，CLI socket `errand.sock`，环境变量 `ERRAND_DATA_DIR`；通知标识符 `errand.reminder.*`、剪贴板类型 `app.errand.ids` / `app.errand.heading`、侧边栏偏好键 `errand.sidebar.collapsedAreas`、窗口自动保存名 `ErrandMain`。 |
| URL scheme | 生成的只有 `errand://`（DeepLink、提醒 userInfo、CLI、`add_url`）。**输入时仍认 `daybook://`**（不分大小写）：核心 `parse_url`、`DeepLink.taskID`、备注里点链接（`MainWindowController.openLink`）；Info.plist 两个 scheme 都注册，别的应用里打开旧链接也会到 Errand。写在 README 和代码注释里。 |
| 代码 | crate `errand-core` / `errand-ffi` / `errand-cli`，lib `errand_ffi` / `errand_cli`，CLI 二进制 `errand`（应用包里是 `errand-cli`），uniffi 模块 `errand_ffi` / `errand_ffiFFI`，`ErrandFFI.xcframework`；SwiftPM 的 `ErrandApp`、`ErrandList`、`ErrandSidebar`、`ErrandStore`、`ErrandCoreStore`、`ErrandCommands`、`ErrandPlatform`、`ErrandQuickFind`、`ErrandCore`、`ErrandSpike`、可执行 `Errand` 和全部测试目标；类型 `ErrandApplication`、`ErrandWindow`、`ErrandMainMenu`、`ErrandCore`（FFI 对象）等；C# `apps/windows/Errand.Core`、`Errand.Core.Tests`、命名空间 `Errand.Core`、MSBuild 属性 `ErrandNativeDir`。目录全部用 `git mv`（第一个提交只有移动）。 |
| 文档 | README（顶部说明旧名、迁移和 `daybook://` 别名）、design.md、requirements.md、ui-design.md、prototype.html、things-reference/README.md。 |
| 默认标签 | Things 的五个默认标签里的「Errand / 跑腿」原样保留（`tags.default_names`、核心 `store.rs` 注释、相关测试都没动）。 |

## 迁移（`Sources/ErrandApp/LegacyMigration.swift`，在 `Sources/Errand/main.swift` 里打开库之前调用）

- 设了 `ERRAND_DATA_DIR`：什么都不做（资料库和偏好都不迁）。
- 只有 `Application Support/Daybook`、没有 `Errand`：
  1. 先对旧目录里的 `daybook.lock` 加 flock（只加锁，不改写里面的 pid）。Daybook 还开着这个库就**不搬**，记日志，下次启动再试；
  2. `renamex_np(…, RENAME_EXCL)` 把整个目录一次改名成 `Errand/`（同一卷、原子、目标存在就失败，不覆盖）；
  3. 在新目录里把 `daybook.*` 改成 `errand.*`：`-wal`、`-shm`、`.backups/`、`.lock`、`.restore-*` 先改，主库 `daybook.sqlite` 最后改。此时没有任何连接开着库（旧锁保证 Daybook 没开，我们还没打开），WAL 跟主库一起改名，SQLite 打开新库时照常回放 WAL。中途被打断（只改了一部分）的话，下次启动看到 `Errand/` 里还有 `daybook.*` 会接着改完。新名字已经被占用的文件保留旧名，不覆盖。
- 两个目录都在：用 `Errand/`，`Daybook/` 一个字节不动，记一条日志。
- 任何情况都不删除文件。
- 偏好：第一次（没有 `ERRAND_DATA_DIR` 时）把 `app.daybook.dev` 偏好域复制进 `app.errand.dev`，标记键 `migration.daybookPreferencesCopied`，只做一次。带旧名字的键改成新名字：`NSWindow Frame DaybookMain` → `NSWindow Frame ErrandMain`、`NSSplitView Subview Frames DaybookMain.split` → `…ErrandMain.split`、`daybook.sidebar.collapsedAreas` → `errand.sidebar.collapsedAreas`；其他键（`quickAdd.hotKey`、`quickAdd.autofill.hotKey`、`statusItem.visible`、`reminders.*`……）原样。Errand 里已有的键不覆盖。旧偏好域只读。
- **通知**：系统里已经预约的提醒属于旧 bundle ID `app.daybook.dev`，带不过来。新应用启动后 ReminderService 照常从核心对账、重新预约；**系统会为 Errand 重新询问一次通知权限**（试运行日志：`permission=notDetermined`）。旧应用留下的待触发提醒还会按时弹出（标着 Daybook），直到用户删掉旧应用或在系统设置里清掉；点它们走 `daybook://show?id=`，如果 Daybook.app 已删除，系统会交给注册了 `daybook` scheme 的 Errand。
- 登录项（开机启动）属于旧应用，也不会自动带过来：需要在 Errand 的设置里重新打开。

### 测试（`Tests/ErrandAppTests/LegacyMigrationTests.swift`，全部用临时目录和临时偏好域）

| 情形 | 测试 |
|---|---|
| 迁移：目录搬走，每个文件都在、内容不变（按新名字逐字节比） | `testMovesTheOldLibraryAndRenamesItsFilesKeepingEveryByte` |
| WAL：真实的库，数据只在没 checkpoint 的 WAL 里，搬完打开新库数据还在 | `testARealLibraryWithAPendingWALOpensAfterTheMove` |
| 两个目录都在：Daybook 不动 | `testBothDirectoriesLeavesDaybookAlone` |
| 环境变量优先，不迁移 | `testTheEnvironmentOverrideSkipsMigration`、`testLaunchRunsBothStepsUnlessOverridden` |
| Daybook 还开着旧库：不搬，不建新目录 | `testALibraryStillInUseByDaybookIsNotMoved` |
| 搬到一半被打断：下次接着做完 | `testAnInterruptedMigrationFinishesOnTheNextLaunch` |
| 不覆盖已有的新名字 | `testNeverOverwritesAFileThatAlreadyHasTheNewName` |
| 没有旧库 | `testNothingToDoWithoutAnOldLibrary` |
| 偏好只复制一次、键名改名、不覆盖已有键 | `testPreferencesAreCopiedOnceWithTheirNamesRenamed`、`testNoOldPreferencesStillSetsTheMarker` |

`daybook://` 别名：核心 `the_old_daybook_scheme_is_still_accepted_on_input`、`ReminderRequestTests.testShowLinkAcceptsTheOldDaybookScheme`、`MultiWindowTests.testOldDaybookLinksInNotesStillOpen`。菜单：`AppCommandTests.testTheAppMenuAndWindowSayErrand`（en、zh-Hans 的应用菜单是「… Errand」，没有 daybook；窗口标题 Errand）。

先写测试、看它失败（迁移 11 个里 10 个失败、别名 3 个失败），再实现。**反向检查**（临时改坏实现，确认测试会红，再恢复）：

| 改坏 | 变红的测试 |
|---|---|
| 只改主库和 backups 的名字（漏 -wal/-shm） | WAL、逐字节、被打断 三个 |
| 忽略 `ERRAND_DATA_DIR` | 环境变量 两个 |
| 不看标记键 | `testNoOldPreferencesStillSetsTheMarker` |
| 两个都在时仍然搬 | `testBothDirectoriesLeavesDaybookAlone` |
| 锁错文件（不检查 daybook.lock） | 还开着、逐字节（锁文件内容被改） |
| rename 不带 RENAME_EXCL | `testNeverOverwrites…` |
| 核心 / DeepLink 去掉 `daybook` | 三个别名测试 |

### 端到端试运行（不碰真实数据）

用 release 包、`HOME`/`CFFIXED_USER_HOME` 指向临时目录，造了一份只有 `Daybook/daybook.sqlite`（数据主要在 1MB 的 WAL 里）+ backups + lock 的旧库，直接运行二进制：

```
errand: migration: copied preferences from app.daybook.dev
errand: migration: moved …/Application Support/Daybook to …/Application Support/Errand
errand: migration: renamed the library files in …/Errand to errand.*
errand: opened …/Errand/errand.sqlite today=2026-12-23
errand: reminders reconciled (launch): desired=1 covered=0 uncovered=1 capacity=0 permission=notDetermined
```

再对搬好的库跑 `--smoke=verify`：任务还在、快照列得出来。真实 `~/Library/Application Support/Daybook` 前后 `ls -la` 和修改时间完全相同，真实 `Application Support/Errand` 不存在。

**要注意的一点**：UserDefaults 由 cfprefsd 按用户管理，改 `HOME` 不能把它隔离开。这次试运行**读了**真实的 `app.daybook.dev`（只读，没改），并且**写进了**真实的 `app.errand.dev`（复制的键 + 标记）。这个域是本次试运行在 13:39:45 新建的（之前不存在），留着会让协调者真正安装后的第一次启动跳过偏好复制，所以我把它清空了（`defaults delete app.errand.dev`，备份在 `/tmp/n1-tools/app.errand.dev.trial-backup.plist`）。**协调者正式安装前请再 `defaults read app.errand.dev` 确认是空的**（app-smoke 会用这个域，但它带 `ERRAND_DATA_DIR`、不迁移，也不写标记）。`~/Applications/Daybook.app` 没碰。

## 检查结果

| 检查 | 结果 |
|---|---|
| `cd core && cargo test --no-fail-fast` | 454 通过，0 失败，3 忽略（原有的基准/慢测） |
| `cargo clippy --all-targets -- -D warnings` | 通过 |
| `cargo fmt --check` | 通过 |
| `scripts/swift-test.sh`（两次） | 两次都全绿：883 个，848 通过，0 失败，35 跳过 |
| `scripts/csharp-binding-smoke.sh` | BindingSmoke 成功，dotnet test 39/39 |
| `scripts/swift-binding-smoke.sh` | 成功 |
| `scripts/unused-l10n-keys.py --check` | 通过 |
| `scripts/app-smoke.sh` | `app smoke: ok`（release 包、签名、写/验证/恢复、后台启动、第二实例转交、并排两个库） |
| `open -n -g --env ERRAND_DATA_DIR=<tmp>` 试运行 | 进程名 Errand；菜单栏「Errand 文件 编辑 项目 显示 帮助」；应用菜单「关于 Errand / 设置… / 隐藏 Errand / 关闭窗口 / 全部关闭 / 退出 Errand / 退出并保留窗口」；数据目录里是 `errand.sqlite`、`errand.lock`、`errand.sock`、`errand.sqlite.backups`；Info.plist `app.errand.dev`，URL scheme `errand`、`daybook` |

跳过的 35 个：26 个截图探针（要设环境变量才跑）；9 个**需要醒着、没锁屏的显示器**（本机屏幕当时锁着）：`CardLayoutTests` 5 个、`NewTaskUserPathTests.testNewTasksEndedBySidebarClickOrReturnKeepTheirCellsFullHeight`、`PopoverAnchorTests.testOnScreenTheDatePanelTouchesTheSelectedRow`、`ChecklistInteractionTests` 2 个。

## 截图

`docs/things-reference/errand-main-light.png`、`errand-main-dark.png`：改名后的主窗口（今天列表，带默认标签「跑腿」的任务），由新探针 `ErrandShotProbe`（`ERRAND_MAIN_SHOTS=<目录> swift test --filter ErrandShotProbe`）在测试进程里画出，窗口 orderBack，不抢前台。菜单在截图里看不到，菜单栏文字以上面试运行读到的为准。

这次没有收到新的参考图，`docs/things-reference/` 里没有新增 Things 的图片。

## Things 3 怎么做（UI 之前查的）

这次唯一涉及界面的是应用名出现在哪里。Things 的应用菜单就是应用名（快捷键文章 2785159 写「Things → Settings → Quick Entry」），下面是 macOS 标准的关于/隐藏/退出。Errand 一样：应用菜单名 Errand，项目「关于 Errand / 隐藏 Errand / 退出 Errand」，中文界面不翻译名字。Things 的默认标签 Errand 和应用名无关，保留。记在 `docs/things-reference/README.md`「Renamed to Errand (N1)」。

## `git grep -i daybook` 剩下的，按原因（不算本报告：旧报告 528 处 / 42 个文件，其余 95 处 / 15 个文件）

1. **旧报告**（42 个 `*-REPORT.md`，528 处）：历史，没改。脚本和测试都不读报告，里面没有需要修的路径。
2. **旧截图文件名**：`docs/things-reference/daybook-*.png` 172 个文件（文件名，不算 grep 命中）；`docs/things-reference/README.md` 里引用它们的 5 行（14、53、109、116、123）。
3. **迁移代码和测试**：`LegacyMigration.swift`（目录名 `Daybook`、`app.daybook.dev`、`daybook.lock`、`daybook.*` → `errand.*`、`DaybookMain` 键名、标记键名 `migration.daybookPreferencesCopied`）；`Sources/Errand/main.swift` 两行（调用迁移）；`LibraryLock.swift` 一行注释（迁移用的 `recordsHolder`）；`LegacyMigrationTests.swift`；`AppCommandTests` 一行断言菜单里没有 daybook。
4. **`daybook://` 输入别名**：核心 `quick_entry.rs` 的 `SCHEMES` 和注释、核心测试；`ReminderRequest.swift` 的 `DeepLink.schemes`；`ReminderRequestTests`、`MultiWindowTests` 的别名测试；`build-errand-app.sh` 里 Info.plist 注册的 `daybook` scheme 和注释。
5. **README 里的旧名说明**（README 5–14 行）；另外 `docs/design.md:295`、`docs/requirements.md:3` 各一句指向 README 的「原名 Daybook」。

## 留给协调者

- 正式安装、迁移由协调者做：确认 `app.errand.dev` 是空的；退出 Daybook（它开着时 Errand 不会搬库，只记日志）；装 `Errand.app` 后第一次启动就会搬目录、复制偏好；Errand 会请求通知权限；开机启动要在 Errand 设置里重新打开；旧 Daybook.app 删不删由用户决定（删之前它的待触发提醒还会弹）。
- 构建产物和缓存：`apps/macos/Generated/`、`.build/`、`core/target/` 里旧名字的产物是本地缓存（不提交）；其他工作区如果有旧的 `Generated/DaybookFFI.xcframework`，`build-xcframework.sh` 会生成新的 `ErrandFFI.xcframework`，旧的可以手动删。

## 提交

```
6cc91af..HEAD
c6f5ce3 Rename Daybook to Errand: move directories and files (git mv only)
6158274 Rename Daybook to Errand in names, strings, scripts and docs
13d75ec Keep accepting daybook:// links on input; generate only errand://
5aebc2c Migrate the Daybook library and preferences on first launch
9bc6c7d One app name for the menu and window title; test they read Errand
67756be Docs: the name is Errand; note the old name, the migration and the daybook:// alias
176021b Errand main window screenshots, light and dark; Things reference note on the name
+ 一个提交：N1 report（并去掉 ErrandApplication 注释里的旧名）
```
