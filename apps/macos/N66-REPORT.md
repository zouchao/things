# N66：单元测试不读用户真钥匙串——SettingsWindowController 构造处全部注入假 secrets

Base：main `c4e9a0f`。分支 `w-n66`。core 与绑定**零改动**。

## 1. 结论先说

- 根因复核成立：`SettingsWindow.swift:122` 的默认参 `secrets: SecretStore = KeychainSecretStore()`，
  加上 `refreshJira()`（`SettingsWindow.swift:686`）**无条件**读一次秘密，
  于是每一处没注入 secrets 的 `SettingsWindowController` 构造都会去读用户真的登录钥匙串。
- **实际是 14 处没注入，不是 15 处**。N63 §9.1 的建议漏数了 `JiraShotProbe.swift:118`——
  它本来就写着 `secrets: InMemorySecretStore()`。16 处构造里原本有 2 处注入
  （`JiraSettingsTests.swift:71` 的主 fixture ＋ `JiraShotProbe.swift:118`），剩 14 处没注入。
- 审计还查出**第二条路**：`ErrandApplication.showSettings()`（`ErrandApplication.swift:740`）
  构造设置窗口时也没传 `secrets:`，落回同一个默认参。**7 个用例**经这条路读真钥匙串（§4.2）。
- 断言一条没改、测试一个没删；生产行为零变化（默认参仍是 `KeychainSecretStore()`）。

## 2. 红基线（修前，锁屏，嵌套宿主）

一趟 `SWIFT_TEST_TIMEOUT=300 scripts/swift-test.sh --filter 'ErrandAppTests.AppLookTests/testTheMainWindowAndCards'`：

```
AppLookTests.swift:12: error: -[ErrandAppTests.AppLookTests testTheMainWindowAndCards] :
  XCTAssertEqual failed: ("15") is not equal to ("0")
AppLookTests.swift:12: error: … XCTAssertTrue failed - ThingsLayoutTests did not run
  …（31 个 look 类逐个 did not run）
Test Case '-[ErrandAppTests.AppLookTests testTheMainWindowAndCards]' failed (128.086 seconds).
	 Executed 1 test, with 32 failures (0 unexpected) in 128.086 (128.087) seconds
```

`status 15` = 嵌套宿主被自己的 120s 看门狗 `SIGTERM`（`AppLookHost.swift:55–56`）。
32 = 1 条退出码断言 ＋ 31 条「did not run」。

`/usr/bin/sample` 抓的嵌套进程主线程（完整栈 `/tmp/n66/nested-sample.txt`，摘录 `/tmp/n66/sample-excerpt.txt`），
与 N63 §9.1 逐帧一致：

```
AreasThingsTests.testTheSettingIsInGeneral()      AreasThingsTests.swift:165   ← 修前的行号
SettingsWindowController.init(…)                  SettingsWindow.swift:149
SettingsWindowController.jiraPane()               SettingsWindow.swift:673
SettingsWindowController.refreshJira()            SettingsWindow.swift:686
KeychainSecretStore.get(service:account:)         SecretStore.swift:79
SecItemCopyMatching → SecKeychainItemCopyContent → ItemImpl::getContent
CSSM_DecryptDataFinal → SecurityServer::ClientSession::decrypt → mach_msg2_trap   ← 阻塞在这里
```

`SecurityAgent` 进程的启动时刻是 `11:35:02`（N63 那一轮留下的授权框还挂着），
本轮屏幕全程锁着，没人能点「允许」。**没有替用户点任何授权框**，也没动钥匙串、ACL 或 token。

## 3. 修 14 处（file:line，修前 → 修后）

全部只加一个实参 `secrets: InMemorySecretStore()`（用法照 `JiraSettingsTests.swift:56/71`），
断言、fixture 结构、用例名一条没动。行号是构造语句的起始行。

| # | 文件（`apps/macos/Tests/ErrandAppTests/`） | 修前 | 修后 |
| --- | --- | --- | --- |
| 1 | `AreasThingsTests.swift` | 165（无 secrets） | 166–167 |
| 2 | `CalendarSettingsTests.swift` | 36–37 | 36–37 |
| 3 | `ReminderWiringTests.swift` | 346 | 346–347 |
| 4 | `EntryWiringTests.swift` | 143–144 | 143–145 |
| 5 | `AppBadgeShotProbe.swift` | 47–50 | 48–51 |
| 6 | `ReminderGapShotProbe.swift` | 40–41 | 40–41 |
| 7 | `TeamsSettingsTests.swift`（主 fixture） | 66–67 | 66–67 |
| 8 | `TeamsSettingsTests.swift`（无 service） | 267–268 | 267–268 |
| 9 | `StatusMenuTests.swift`（登录项） | 119–121 | 119–122 |
| 10 | `StatusMenuTests.swift`（菜单栏开关） | 152–154 | 153–155 |
| 11 | `CopyMoveAutofillTests.swift` | 233–234 | 233–235 |
| 12 | `CalendarShotProbe.swift` | 161–163 | 161–164 |
| 13 | `AppBadgeTests.swift` | 145–147 | 145–148 |
| 14 | `JiraSettingsTests.swift`（无 service） | 231–232 | 231–232 |

`AreasThingsTests.swift` 与 `AppBadgeShotProbe.swift` 各加一行 `import ErrandPlatform`
（`InMemorySecretStore` 在那个 target 里），这也是它们行号 +1 的原因。

原本就注入、本轮没动的 2 处：`JiraSettingsTests.swift:70–71`（`secrets: secrets`）、
`JiraShotProbe.swift:114–118`（`secrets: InMemorySecretStore()`）。

修完 16 处构造**全部**带 secrets 实参。

## 4. 审计：Tests 里还有别的路能到 KeychainSecretStore 吗

### 4.1 直接构造：零

```
$ grep -rn "KeychainSecretStore(" apps/macos/Tests
（无输出）
```

其余读秘密的类型（`JiraRestStore`、`GraphAuthenticator`）的 `secrets:` 是**必填参**，
Tests 里 4 处构造全部传的是 `InMemorySecretStore`：
`JiraRestStoreTests.swift:65`、`GraphAuthenticatorTests.swift:81`、`TeamsGraphStoreTests.swift:88`，
以及 `SecretStoreTests` 只测假实现与协议契约。

### 4.2 默认参陷阱：`ErrandApplication.showSettings`（本轮一并堵上）

`ErrandApplication.swift:740`（修前；修后 743）造设置窗口时没传 `secrets:`，落回 `KeychainSecretStore()`。
经这条路读真钥匙串的用例（行号为修后）：

| 用例 | 触发点 |
| --- | --- |
| `JiraWiringTests.testSettingsGetsTheSameService` | `JiraWiringTests.swift:202` `window.onSettings?()` |
| `TeamsWiringTests.testSettingsGetsTheSameService` | `TeamsWiringTests.swift:239` |
| `TeamsWiringTests.testTheSettingsWindowAnchorsTheMicrosoftSignIn` | `TeamsWiringTests.swift:259` |
| `AppBadgeTests` 里 4 个用 `settings(_:)` helper 的用例（`AppBadgeTests.swift:182/200/213/243`） | `AppBadgeTests.swift:164` `t.app.main?.onSettings?()` |

堵法照 `AppServices` 本来的设计（「会碰到系统的部分：测试换成替身」）加一个注入点：

```swift
// ErrandApplication.swift，AppServices
public var secrets: SecretStore = KeychainSecretStore()
// showSettings()
… jira: jira, teams: teams, secrets: services.secrets)
```

**默认值仍是 `KeychainSecretStore()`，生产照旧走钥匙串**；`SettingsWindowController` 的默认参一个字没动。
测试侧 3 个 fixture 各加一行 `services.secrets = InMemorySecretStore()`：
`LifecycleTests.swift:83`（`TestApp`，覆盖 `AppBadgeTests` 那 4 个用例）、
`JiraWiringTests.swift:82`、`TeamsWiringTests.swift:94`。

### 4.3 剩下的两条**潜在**路（当前环境不触发，没动，说明理由）

`AppServices.jira` / `AppServices.teams` 的默认工厂内部各自 `KeychainSecretStore()`
（`ErrandApplication.swift:53`、`:68`）。它们只在**偏好已配置**时才读到秘密：

- `JiraRestStore.isConfigured`（`JiraRestStore.swift:36`）先看 `siteHost`/`email`/`jql`，
  任一为空就 `return false`，**在读 token 之前短路**。
- `TeamsService.init`（`TeamsService.swift:95`）先看 `preferences.enabled`，关着就不问 `auth.isLoggedIn`。

两处会用到默认工厂的测试：

1. `JiraWiringTests.testServicesFactoryBuildsJira` / `TeamsWiringTests.testServicesFactoryBuildsTeams`
   刻意跑真工厂（`services.jira(nil)` / `services.teams(nil, { nil })`）。`library: nil` → 偏好无前缀 →
   读 `UserDefaults.standard`；测试进程的 standard 域是 `com.apple.dt.xctest.tool`，
   实测**没有任何 `jira.*` / `teams.*` 键**（用户真的配置在 `app.errand.dev` 域里，读不到）。
   所以 `isConfigured` 短路，不读钥匙串。
2. `TestApp`（`LifecycleTests`）走真启动路径，`ErrandApplication.swift:225` 传的是
   `library == standard ? nil : library`；临时库 → 偏好带库前缀 → 同样空 → 同样短路。

这两条要彻底断掉得把工厂闭包改成能拿到 `services.secrets` 的方法（闭包是存储属性，捕不到 `self`），
是比本轮大得多的生产改动，且当前不产生授权框。**留给 coordinator 决定要不要单开一轮**。

## 5. 新增接线守卫：`SecretInjectionTests`

新文件 `apps/macos/Tests/ErrandAppTests/SecretInjectionTests.swift`（2 个用例），照现有测试风格
（`scratchDefaults()`、`Localizer(languages: ["zh-Hans"])`、`@testable import ErrandApp`）。

注入的秘密存储**真的被用上**，两态都断言，所以「静默忽略注入」不可能同时满足两边：

1. `testTheSettingsWindowReadsTheInjectedSecretStore`
   用**真的 `JiraRestStore`**（假 http `NoNetworkHTTP`，一次请求都不发）＋注入的 `InMemorySecretStore`，
   让「有没有 token」一路走到状态行，而不是只停在占位文字上：
   - 预置 token → `jiraToken.placeholderString == settings.jira.token.saved`（「已保存」语义）
     ＋ `jiraStatus.stringValue == settings.jira.status.loading`（Jira 认作**已配置**）
     ＋ `jiraToken.stringValue == ""`（秘密不回显）。
   - 空 store → `settings.jira.token.placeholder`（「粘进来」）＋ `settings.jira.status.not_configured`（**未配置**）。
   - 另断言两个文案本来就不相等，守卫不会平凡通过。
2. `testTheApplicationHandsItsSecretStoreToTheSettingsWindow`
   `TestApp` 真启动 → `app.services.secrets = <注入的那份>` → `main.onSettings?()` →
   `app.settings` 的占位文字跟着这份 store 变（预置 / 空各一个 app）。
   这一条钉住 §4.2 的注入点：`showSettings` 落回默认参就红。

## 6. 绿：聚合守卫 ＋ 守卫测试

修后同一趟 `scripts/swift-test.sh --filter 'ErrandAppTests.AppLookTests/testTheMainWindowAndCards|ErrandAppTests.SecretInjectionTests'`
（锁屏，嵌套宿主路径），退出码 0：

```
Test Case '-[ErrandAppTests.AppLookTests testTheMainWindowAndCards]' passed (56.204 seconds).
Test Case '-[ErrandAppTests.SecretInjectionTests testTheApplicationHandsItsSecretStoreToTheSettingsWindow]' passed (0.942 seconds).
Test Case '-[ErrandAppTests.SecretInjectionTests testTheSettingsWindowReadsTheInjectedSecretStore]' passed (0.127 seconds).
	 Executed 3 tests, with 0 failures (0 unexpected) in 57.273 (57.274) seconds
```

对照红基线：128.086s / 32 failures / status 15 → 56.204s / 0 failures。
守卫内部那 31 条「这一类真的跑了」断言（`AppLookTests.swift:51`）全部通过，不再有 `did not run`。
（嵌套宿主的输出只在失败时被打印出来，所以外层日志里看不到逐类的 passed 行——绿是这 31 条断言给的。）

## 7. 变异（2 处，先红后还原绿）

### M1：把其中一处还原成默认参 → 嵌套宿主聚合守卫红

`AreasThingsTests.swift` 那处去掉 `secrets: InMemorySecretStore()`（回到 base 的写法）。
`scripts/swift-test.sh --filter 'ErrandAppTests.AppLookTests/testTheMainWindowAndCards'`，退出码 1：

```
AppLookTests.swift:12: error: … XCTAssertEqual failed: ("15") is not equal to ("0")
  …（31 条 did not run）
Test Case '-[ErrandAppTests.AppLookTests testTheMainWindowAndCards]' failed (128.050 seconds).
	 Executed 1 test, with 32 failures (0 unexpected) in 128.050 (128.051) seconds
```

与红基线同一个退出码、同一批 did-not-run 类、同一个时长量级（128.050s vs 128.086s）。
**只还原一处就足以让整条聚合守卫红**——这条守卫对钥匙串阻塞是零容忍的。
`git checkout -- AreasThingsTests.swift` 还原。

### M2：让 SettingsWindowController 无视注入的 secrets → 守卫测试红

`SettingsWindow.swift:127` 的 `self.secrets = secrets` 改成 `self.secrets = KeychainSecretStore()`。
`scripts/swift-test.sh --filter 'ErrandAppTests.SecretInjectionTests'`，退出码 1，**两条都红**：

```
SecretInjectionTests.swift:84: error: … testTheSettingsWindowReadsTheInjectedSecretStore :
  XCTAssertEqual failed: ("Optional("已存在钥匙串里，输入即替换")") is not equal to
  ("Optional("在 id.atlassian.com/manage-profile/security/api-tokens 生成")") - 空存储：让用户粘
SecretInjectionTests.swift:107: error: … testTheApplicationHandsItsSecretStoreToTheSettingsWindow :
  XCTAssertEqual failed: （同上两串）
	 Executed 2 tests, with 2 failures (0 unexpected) in 3.510 (3.511) seconds
```

红在**空 store 那一路**：注入被忽略后它去读了用户真的钥匙串，那里确实有 token，
于是占位文字变成「已存在钥匙串里」。这正是「注入被静默忽略」的样子。
两态都断言，所以不管用户钥匙串里有没有 token，M2 都必红（有 token 红空态，没 token 红预置态）。
`git checkout -- SettingsWindow.swift` 还原。

这一趟 3.510s 跑完，**没有授权框阻塞**——普通宿主不重签，与 N63 §9.1「同一用例普通宿主 0.248s」一致。

## 8. 验证

### core（零改动）

`git diff c4e9a0f..HEAD -- core` 空。

- `cargo test --no-fail-fast`：退出码 0，**870 passed / 0 failed**（75 个测试二进制）。
- `cargo clippy --all-targets -- -D warnings`：退出码 0，干净。
- `cargo fmt --all -- --check`：干净。

### Swift 串行整趟（锁屏）

`SWIFT_TEST_SERIAL=1 SWIFT_TEST_TIMEOUT=900 scripts/swift-test.sh`：退出码 0。
逐用例日志（`/tmp/n66/serial-full.log`）：

- **1849 passed / 91 skipped / 0 failed**。
  91 是锁屏预期值（`requireAwakeDisplay` 自跳过），从串行日志逐条数出来的，不是从并行日志推断的。
  1849 = N61 那轮的 1847 ＋ 本轮新增的 2 个守卫用例。
- `did not run` **0 条**，`XCTAssert` 失败 **0 条**。
- 4 条聚合守卫全绿：`testTheMainWindowAndCards` 45.419s、`testTheListAndTheOpenCard` 16.210s、
  `testTheSidebar` 1.914s、`testQuickEntry` 3.100s。
- 日志里 213 行 `error:` **全部**是 CoreData／AddressBook 的 XPC 噪声
  （`com.apple.contactsd.persistence` 连不上，锁屏下读通讯录失败），与本轮无关，base 上也有。

**零授权框的证据**：整趟跑完 `SecurityAgent` 仍是 `11:35:02` 启动的那个旧进程（N63 那轮留下的），
没有新进程被拉起来——说明整趟没有任何 `SecItemCopyMatching` 走到需要授权的路上。

屏幕状态探针 `/tmp/lockcheck2`（直接执行）：跑前 `dict_locked=1 asleep=0`，跑后 `dict_locked=1 asleep=1`，
即**全程锁屏**；跑测试期间每 10s 一次 `caffeinate -u -t 2` 热身。

### Swift 并行整趟

第一趟（`scripts/swift-test.sh`，8 worker）红了一条，**不是本轮引入的**：

```
AppLookTests.swift:12: error: … XCTAssertEqual failed: ("1") is not equal to ("0") -
  CardDateFieldTests.swift:86: error: … testTheCalendarIconTurnsIntoAWhenFieldWithTheJumpStartBelow :
  XCTAssertEqualWithAccuracy failed: ("31.0") is not equal to ("24.0") +/- ("2.0") - on the icon bar, where the icon was
AppLookTests.swift:12: error: … CardDateFieldTests did not run
Test Case '-[ErrandAppTests.AppLookTests testTheMainWindowAndCards]' failed (69.786 seconds).
```

判定为**既有的负载型偶发**，证据三条：

1. `scripts/swift-test.sh` 的注释里就记着这一条：
   「15 个 worker 三遍里有一遍 `CardDateFieldTests` 在嵌套宿主里 32.0 vs 24.0 偶发红」——
   同一个用例、同一个量法、同一个数量级（这次 31.0 vs 24.0）。
2. 跑那一趟时**另一个 worker（w-n62）也在跑它自己的整趟并行**，
   `uptime` 的 load average 是 **26.82 / 33.65 / 37.79**（15 逻辑核），机器被占满。
3. 同一个用例在**本轮串行整趟里 passed (0.241s)**；
   `CardDateFieldTests.swift` 与 `MainWindowController.swift` 本轮**零改动**
   （`git diff c4e9a0f..HEAD -- …` 空）。这条红与钥匙串、与 secrets 注入没有任何关系。

机器空下来后**重跑一趟并行整趟**（同样 8 worker）：退出码 0，**零红**。
并行那趟 `[1925/1925]` 全部跑完，补跑的 `ErrandAppTests.MultiTagFilterTests` 15 个用例全绿
（`Executed 15 tests, with 0 failures`）。`XCTAssert` 失败 0 条、`did not run` 0 条。
跑后探针 `dict_locked=1 asleep=1`，`SecurityAgent` 仍是 `11:35:02` 那个旧进程——**两趟都零授权框**。

### 绑定与 app smoke

- `scripts/csharp-binding-smoke.sh`：退出码 0，**99 passed / 99 total**（含 ContractFixtureTests）。
- `scripts/swift-binding-smoke.sh`：退出码 0，「Swift 调用 Rust 核心成功：买猫粮 -> completed，收到 2 次变更通知」。
- `scripts/app-smoke.sh`：退出码 0，`app smoke: ok`（临时目录＋`ERRAND_DATA_DIR`；写入/复核、
  后台启动、第二个实例交接、两库并存、重启恢复窗口全部通过）。

用户的东西没被碰：`~/Applications/Errand.app`（12-30 06:20）、
`~/Library/Application Support/Errand`（12-30 10:42）、
`~/Library/Preferences/app.errand.dev.plist`（12-30 11:33）——三个时间戳都早于本轮开工（12:05）。

## 9. 硬约束自查

- 断言**一条没改**、测试**一个没删**（新增 2 个守卫用例）。
- 生产行为零变化：`SettingsWindowController` 的默认参 `secrets: SecretStore = KeychainSecretStore()`
  一个字没动；新增的 `AppServices.secrets` 默认值也是 `KeychainSecretStore()`。
  生产唯一的行为差异是 `showSettings` 现在显式把 `services.secrets` 传下去——传的就是原来那个默认值。
- `~/Applications/Errand.app`、`~/Library/Application Support/Errand`、`app.errand.dev` 偏好、
  钥匙串／ACL：**都没碰**。只读过 `defaults read` 看某个域里有没有 `jira.*` 键（§4.3），没写。
- **没有替用户点任何授权框**。`SecurityAgent`（11:35:02 起）全程挂着没人动。
- 没开系统设置、没改外观。试用只经临时目录＋`ERRAND_DATA_DIR`、`open -g -n`（app-smoke 脚本内）。
- core／绑定零改动。没 push、没 merge。


## 10. 提交

Base `c4e9a0f`（不含）→ `HEAD`：

| commit | 内容 |
| --- | --- |
| `c6fc7b6` | 14 处构造注入 `InMemorySecretStore()`＋2 行 `import ErrandPlatform`（断言一条不改） |
| `939f82e` | `AppServices.secrets` 注入点（默认仍是 `KeychainSecretStore()`）＋`showSettings` 传下去＋3 个 fixture 注入 |
| `dc5ca66` | 接线守卫 `SecretInjectionTests`（2 个用例） |
| （本报告） | `apps/macos/N66-REPORT.md` |

未 push、未 merge。变异 M1／M2 都是临时改动，已 `git checkout --` 还原，不在提交里。

## 11. 要 coordinator 定的

1. §4.3 那两条**潜在**路（`AppServices.jira` / `AppServices.teams` 默认工厂内部的
   `KeychainSecretStore()`）当前环境不触发，本轮没动。要彻底断掉得把工厂闭包改成能拿到
   `services.secrets` 的方法，是比本轮大得多的生产改动。要不要单开一轮？
2. N63 §9.1 建议里的「15 处」应更正为 **14 处**（`JiraShotProbe.swift:118` 本来就注入了）。
3. 并行整趟第一趟那条 `CardDateFieldTests` 偶发红（§8）是既有问题，
   `scripts/swift-test.sh` 注释里已记着；本轮重跑绿。要不要单开一轮把它做成对负载不敏感？
