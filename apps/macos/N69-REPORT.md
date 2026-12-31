# N69：右详情配置字段「暂存 ＋ 保存／撤销」（启用开关仍即时）

分支 `w-n69`，基 `main`（已含 N67＋N68）。用户拍板（Bob 参照）：**右配置字段暂存＋保存/撤销；左 switch 即时**。
本轮只做暂存／保存／撤销；使用教程文档与「外部添加 cli 归位」留 N70。

改动范围（`git diff --stat main..HEAD`）：

```
apps/macos/Sources/ErrandApp/SettingsWindow.swift            | 275 ++++++++++--
apps/macos/Sources/ErrandCommands/Localization/en.json       |   4 +-
apps/macos/Sources/ErrandCommands/Localization/zh-Hans.json  |   4 +-
apps/macos/Tests/ErrandAppTests/CalendarSettingsTests.swift  |   8 +
apps/macos/Tests/ErrandAppTests/IntegrationDraftTests.swift  | 415 ++++++++++++++++
apps/macos/Tests/ErrandAppTests/JiraSettingsTests.swift      |  32 +-
apps/macos/Tests/ErrandAppTests/SettingsLookTests.swift      |  60 +++
apps/macos/Tests/ErrandAppTests/TeamsSettingsTests.swift     |  29 +-
```

**核心零改动**（`git status core/` 干净）；`IntegrationPlugin.swift`、`ErrandApplication.swift`、
`IntegrationRegistryTests`／`IntegrationPanelWiringTests`／`SettingsIntegrationsTabTests` 一个字节没动。

## 1. 边界：哪些即时、哪些暂存

| 控件 | 时机 | 落到哪儿 |
| --- | --- | --- |
| 左行的 `NSSwitch`（`integrationRowToggled`） | **即时**（N68 行为零变化） | 服务 `setEnabled` ／ 核心 `setExternalAddAllowed` |
| 右详情里的总启用开关（`calendarEnabled`／`jiraEnabled`／`teamsEnabled`／`externalAddToggle`） | **即时**（N68 行为零变化） | 同上 |
| Jira 站点／邮箱 | 暂存 → 保存 | `JiraPreferences.site`／`.email`（本机偏好） |
| Jira API token | 暂存 → 保存 | **Keychain**（`SecretStore`），清空＋保存＝删除；不进偏好、不进核心表 |
| Jira JQL | 暂存（编辑结束）→ 保存 | `JiraPreferences.jql` |
| Teams `client_id` | 暂存 → 保存 | `TeamsPreferences.clientID`（本机偏好，公开值，不进 Keychain） |
| 日历勾选集合 | 暂存 → 保存 | `CalendarPreferences.selectedIDs`（只动真的变了的那几个 id） |
| 外部添加 | 只有一个即时启用开关，**没有暂存字段** | 核心 `externalAddAllowed` |

「验证／刷新」（Jira）和「刷新」（Teams／日历「重新读取」）**只重取，不提交暂存**——
保存是唯一的显式提交点，不给写盘留隐藏路径（coordinator 批复原话）。
所以 `JiraSettingsTests.testVerifyTriggersReload` 原样绿。

## 2. 暂存／dirty 机制

`SettingsWindowController` 里按插件各一份暂存，`nil`＝没有未保存改动：

```swift
private var jiraDraft: JiraDraft?        // site / email / jql / token(String?：nil＝这栏没动，""＝要清空)
private var teamsClientIDDraft: String?
private var calendarDraft: Set<String>?
```

- **入暂存**：`jiraFieldEdited`／`commitJiraQuery`／`teamsClientIDEdited`／`calendarToggled` 只改暂存
  ＋ `syncIntegrationButtons()`。不写偏好、不写 Keychain、不 `reload()`、不重估状态。
  文本栏入暂存时去掉两边空白；日历的暂存是「当前显示的勾选集合」增删一个 id。
- **基准**：`savedJiraDraft()`／`TeamsPreferences.clientID`／`savedCalendarSelection()`
  （偏好 `selectedIDs` 为 `nil` 时按全选算，和 `CalendarPreferences.isSelected` 的语义一致）。
- **dirty**（`hasDraft(_:)`）：暂存和已保存值逐项比。空白不算改动；
  token 和 Keychain 里存着的那份一样也不算改动（所以「敲回原值」按钮会自己灭掉）。
- **显示**：`refreshJira`／`refreshTeams`／`refreshCalendar` 有暂存就画暂存值。
  这一条是必需的：启用开关、取数回来的 `onStatus`、窗口重新成为 key 都会重画，
  不能拿已保存值把用户没保存的编辑盖掉（`testTheEnableSwitchStillAppliesImmediatelyWhileADraftIsPending` 钉住）。
- **保存**（`saveIntegrationPressed`）：只提交**当前选中**那一个插件 →
  `commitJiraDraft`／`commitTeamsDraft`／`commitCalendarDraft`：写偏好／Keychain／服务 → 清暂存 →
  `reload()`（重估状态、取一次数）→ 重画。Jira 保存后把 token 输入框清空（秘密不留在界面上）。
  日历只 `select` 真的变了的那几个 id（`select` 会作废事件缓存并通知列表，没变的不用再抖一次）。
- **撤销**（`revertIntegrationPressed`）：`discardDraft(for:)` 丢掉暂存＋重画，**一个字节都不写盘**。
- **按钮态**（`syncIntegrationButtons`，挂在 `syncIntegrationRows` 末尾，所有重画路径都会经过）：
  两个按钮的 `isEnabled` 都＝「选中那一个插件有未保存改动」。没选中、没服务、外部添加 ⇒ 恒禁用。

## 3. 切插件的未保存策略：切换即丢弃（不静默写盘、不弹模态）

取任务里倾向的那一种。`selectIntegration(_:)` 在换选中行前 `discardDraft(for: old)`；
`removeIntegrationPressed`（− 移出面板）和 `reloadIntegrationRows`（选中行被移掉、落到第一行）也走同一条。
`select(tab:)` 的旧 key 映射经过 `selectIntegration`，所以旧入口一样。

用例钉住（`testSwitchingPluginsDiscardsTheDraftWithoutWriting`）：切走再切回，字段是**已保存值**，
偏好没被写、Keychain 没被写，两个按钮回到禁用。没有用 `confirm` 闭包（不弹模态，测试替身也不需要）。

## 4. 界面：按钮放哪儿

右半边从「一个滚动视图」变成「滚动视图 ＋ 1pt 分隔线 ＋ 44pt 底栏」的纵向列：
底栏里左边一个撑开的空白，**撤销在左、保存在右**，右边缘留 24pt（和配置控件左边缘的 24pt 对称）。
右详情的**宽度一个点没变**（479pt，N68 的 `≥472pt` 断言原样绿），只是高度让出底栏那 45pt。
左列底部的 ＋/− 一条没动。

四个 pane 构造器**逐字比对确认零改动**（main 与 HEAD 各取函数体比 md5）：

```
calendarPane    a9b5134c6a80aea1b2e60ac7997f221e  一字未改
jiraPane        cf4adb5619a1fe145e0f120be560e5ac  一字未改
teamsPane       f070f7c940649a81dacd1de03a0abbaf  一字未改
externalAddPane 220995e553ac0c656640fee21dc22210  一字未改
pane(_:)        50b5447149530e8fdda1252b0a8274d1  一字未改
```

暂存钩子全长在**事件处理器和重画函数**里，控件本身（target/action、宽度、占位文字）没动，
所以 N67／N68 那些「控件在右详情里、左边缘 24pt、宽 320」的断言不受影响。

## 5. TDD：先红后绿

| 步 | 提交 | 结果 |
| --- | --- | --- |
| 先红 | `71b7f7c` | 新增 `IntegrationDraftTests` 14 个用例：按钮和暂存机制已在，但编辑仍即写、暂存永远为空 ⇒ **14 个用例 43 处断言失败**（12 个用例红，2 个「没服务/没改动时禁用」本来就绿）。不是编译红，是真的断言红。 |
| 转绿 | `4301de4` | 编辑路径改成入暂存、重画显示暂存、验证/刷新不再提交 ⇒ **14 / 14 全绿** |
| 重锚 | `9f0ddfc` | 已批的 8 条按新时机重锚 ⇒ 相关 10 个类 **123 个用例 0 失败**（加上后来新增的 look 用例是 124） |
| look | （见 §8） | 保存/撤销按钮态浅/深各一遍 |

先红那一版跑完相关 10 个类：**109 个用例 17 处失败，恰好落在已批的 8 条上**
（Teams 4、Jira 3、日历 1），其余 N67／N68 用例一条没红——重锚范围没有多改一条。

## 6. 重锚逐条对照（8 条，coordinator 已批）

### 6.1 N67 Teams（4 条，任务里点名的）

| 用例 | 旧断言 | 新断言 | 强度 |
| --- | --- | --- | --- |
| `testEditingTheClientIDWritesThePreference` | `sendAction` 后：`preferences.clientID == "registered-id"`；本机偏好同值；框里显示规范化值；再清空 `sendAction` → `""` | `sendAction` 后：**偏好仍是 `""`**（本机偏好也是）＋保存按钮可用；**点保存**后：`preferences.clientID == "registered-id"`、本机偏好同值、框里显示规范化值；清空 `sendAction` 后偏好仍是旧值，**再点保存** → `""` | 不降：规范化、清空、落本机偏好三条原样，另加「编辑时没写盘」 |
| `testEndingEditingAlsoWritesThePreference` | `controlTextDidEndEditing` 后 `preferences.clientID == "typed-id"` | 结束编辑后**偏好仍 `""`**；点保存 → `"typed-id"` | 不降，另加一条 |
| `testTheClientIDGoesToPreferencesNotTheKeychain` | `sendAction` 后：偏好有值、`secrets.writes.isEmpty`、`teams.*` 键集＝`[clientID, enabled]` | `sendAction` 后偏好仍 `""`；**点保存**后：偏好有值、`secrets.writes.isEmpty`、`teams.*` 键集＝`[clientID, enabled]`（三条**原样保留**） | 不降，另加一条 |
| `testFillingTheClientIDClearsTheConfigurationHint` | `sendAction` → 状态 `needsConfiguration → needsLogin`、`auth.logins == 0` | `sendAction` 后**状态仍 `needsConfiguration`**（没保存不重估）；点保存 → `needsLogin`、`auth.logins == 0`（**保存不登录，F2**） | 不降，另加一条 |

### 6.2 扩批的 4 条（本轮提问后 coordinator 批准，照同一模式）

| 用例 | 旧断言 | 新断言 | 强度 |
| --- | --- | --- | --- |
| `JiraSettingsTests.testFieldsPersistToPreferences` | 编辑站点/邮箱/JQL 后偏好已写（含 `siteHost` 规范化）、重画读回 | 编辑后**三项偏好都还是旧值**＋保存按钮可用；点保存 → 三项写成规范化值、`siteHost == "other.atlassian.net"`、**落本机偏好**（新增 `JiraPreferences(defaults:)` 读回）、保存后按钮禁用、重画读回 | 不降：规范化＋落本机偏好原样，另加三条 |
| `JiraSettingsTests.testTokenGoesToKeychainNotDefaults` | 编辑 token → Keychain 已写；defaults 无 token 键/明文；`NSSecureTextField`；清空 → 删除 | 编辑后 **Keychain 仍是 `saved-token`**；点保存 → `brand-new-token`；defaults 无 token 键/明文（原样）；`NSSecureTextField`（原样）；清空后 Keychain 仍有值，**再点保存** → 删除 | 不降：「只进 Keychain 不进 defaults」原样，另加两条 |
| `JiraSettingsTests.testEditingAFieldRefreshesOnce` | 编辑后 `fetches == before + 1` | 编辑后让出 50 次仍 `fetches == before`（**一次也不取**）；点保存 → `fetches == before + 1`（**恰好一次**） | 不降：「恰好一次」移到保存触发，另加「编辑不取数」 |
| `CalendarSettingsTests.testUncheckingACalendarPersistsAndStopsItsEvents` | 取消勾选 → `isSelected("home") == false`、事件为空；重画后仍是取消的 | 取消勾选 → **`isSelected` 仍 true、事件仍在**＋保存按钮可用；点保存 → `isSelected == false`、**事件真的空了**、按钮禁用；重画后仍是取消的（原样） | 不降：「取消勾选真的停事件」原样，另加两条 |

**没有删任何一条测试，没有放宽任何一条断言。** 除这 8 条外，其它测试文件一个字节没改。

## 7. N68 不回归的证据

- `SettingsIntegrationsTabTests`（21）、`IntegrationRegistryTests`（19）、`IntegrationPanelWiringTests`（3）、
  `SettingsLookTests` 原有 3 条、`NonRoutedTextKeyTests`（14）、`SecretInjectionTests`（2）
  **源码零改动、全绿**（§5 的相关批次 123 个用例 0 失败）。
- 左 switch 即时：`testTheRowSwitchEnablesTheIntegrationImmediately`、
  `testTheRowSwitchAndTheDetailToggleStayInSync` 原样绿；另加
  `testTheEnableSwitchStillAppliesImmediatelyWhileADraftIsPending` 钉住「有暂存时拨开关仍即时落盘、
  且不会顺手把暂存提交」。
- 平台 gating／＋−／单实例／`select(tab:)` 旧 key 兼容：对应用例全在上面的零改动集合里。
- `testTheTeamsClientIDFieldStillWorksInTheDetail`（N68）原样绿：它断言的是「字段值留住 ＋ 状态行不等于
  `needs_configuration`」，暂存下两条都成立（该 fixture 的 Teams 是关着的，状态行是 `disabled`）。
- 四个 pane 构造器 md5 一致（§4）。

## 8. 变异（6 处：5 处杀掉，1 处结构等价）

跑法：`SWIFT_TEST_SERIAL=1 scripts/swift-test.sh --filter 'ErrandAppTests.(IntegrationDraftTests|TeamsSettingsTests|JiraSettingsTests|CalendarSettingsTests|SettingsIntegrationsTabTests|SettingsLookTests)'`
（每批 86 个用例）。每处改完立刻 `cp` 回原文。

| # | 变异 | 失败断言数 | 杀掉它的用例 |
| --- | --- | --- | --- |
| **M1** | 保存不写偏好：`commitJiraDraft` 里三行 `preferences.… = draft.…` 删掉 | 15 | `testSavingCommitsTheJiraDraftAndRefreshesOnce`、`testRevertingRestoresTheSavedJiraValues`、`testSavingOnlyCommitsTheSelectedPlugin`、`JiraSettingsTests.testFieldsPersistToPreferences` |
| **M2** | 撤销不还原：`discardDraft` 的 `jiraDraft = nil` 删掉（残留脏值） | 10 | `testRevertingRestoresTheSavedJiraValues`、`testSwitchingPluginsDiscardsTheDraftWithoutWriting`、`testTheTokenIsStagedUntilSaveAndOnlyGoesToTheKeychain` |
| **M3** | 编辑仍即写：`jiraFieldEdited` 里在暂存之外顺手 `preferences.site = text` | 10 | `testEditingJiraFieldsStagesThemWithoutWritingPreferences`、`testTypingBackTheSavedValueIsNotAChange`、`testSwitchingPluginsDiscardsTheDraftWithoutWriting`、`testRevertingRestoresTheSavedJiraValues`、`JiraSettingsTests.testFieldsPersistToPreferences`、`testEditingAFieldRefreshesOnce` |
| **M4** | 切走时静默写盘：`selectIntegration` 里把 `discardDraft` 换成 `commit…Draft` | 7 | `testSwitchingPluginsDiscardsTheDraftWithoutWriting`、`testSavingOnlyCommitsTheSelectedPlugin` |
| **M5** | 按钮永远可用：`syncIntegrationButtons` 里两个 `isEnabled = true` | 43 | 14 个用例，含 `testBothButtonsAreDisabledUntilSomethingChanges`、`testTheButtonsAreDisabledWithoutAService`、`SettingsLookTests.testTheSaveAndRevertButtonsSitAtTheBottomRightOfTheDetail`、`CalendarSettingsTests.testUncheckingACalendarPersistsAndStopsItsEvents` 等 |
| **M6** | 保存提交所有插件：`saveIntegrationPressed` 里三个 `commit…Draft()` 全调 | **0（存活）** | — |

**M6 是结构等价变异，不是漏网**：暂存只可能长在**当前选中**那一个插件上（切走即丢弃，§3），
所以「提交全部暂存」和「提交选中那一份」在任何可达状态下行为完全相同，写不出能区分二者的用例。
「保存只作用选中插件」这条保证由 `testSavingOnlyCommitsTheSelectedPlugin` 守着，
它针对的是**真会发生**的那种缺陷（切走时顺手写盘＝M4），M4 被杀。

还原后重跑同一批：**86 个用例 0 失败**，`git status` 干净。

## 9. look 与 AppLookHost

`SettingsLookTests.testTheSaveAndRevertButtonsSitAtTheBottomRightOfTheDetail`（新增，浅色 aqua／深色 darkAqua 各一遍，只量点不取像素）：

- 两个按钮的标题＝`settings.integrations.save`／`.revert` 的本地化文案；没被藏、在窗口里、`visibleRect` 非空；
- 都在**右半边**（`minX > 左列 maxX`）、在详情滚动视图**下面的底栏里**、贴着底边（离底 < 44pt）、不越右边界；
- 撤销在左、保存在右且不重叠，两个按钮同一行（`midY` 差 ≤ 1pt），保存右边缘留 24pt；
- **按钮态**：没改动时两个都 `isEnabled == false`；编辑一个配置字段（入暂存）后两个都 `true`，位置不变。

`SettingsLookTests` 本来就在 `AppLookTests.testTheMainWindowAndCards` 的类名单里，所以这条新用例
**自动在 Errand.app 的嵌套宿主里再跑一遍**（登记无需改名单）。

> 嵌套宿主逼出来的一处修正（和记忆里「swift test look ≠ Errand.app look」同一条）：
> 第一版用 **frame** 断言「撤销在左、保存在右不重叠」，`swift test` 宿主绿，**Errand.app 宿主红**
> （`631.0 < 625.0` 不成立）。原因是 rounded 按钮的 frame 比对齐矩形左右各大几 pt（app 的 SDK 里实测 6pt），
> 两个 frame 会叠 6pt，**看得见的按钮并没有叠**。改成量**对齐矩形**（`alignmentRectInsets`，
> 和这一类里量 24pt 左边缘用的是同一套约定），并补一条「间距 ≥ 4pt」。两个宿主都绿。

## 10. L10n

新键两个，zh-Hans ＋ en 同时加：

| 键 | zh-Hans | en |
| --- | --- | --- |
| `settings.integrations.save` | 保存 | Save |
| `settings.integrations.revert` | 撤销 | Revert |

`scripts/unused-l10n-keys.py --check`：exit 0（零未用键，两语言键集合一致）。
## 11. 验证

### 11.1 核心（零改动）

| 检查 | 结果 |
| --- | --- |
| `cargo test --no-fail-fast` | **870 passed，0 failed** |
| `cargo clippy --all-targets -- -D warnings` | 干净（exit 0） |
| `cargo fmt --check` | 干净（exit 0） |
| `git status core/` | 干净（一个文件没动） |

### 11.2 整趟串行

`SWIFT_TEST_SERIAL=1 SWIFT_TEST_TIMEOUT=900 scripts/swift-test.sh`

| | 第一趟 | 第二趟（干净结果） |
| --- | --- | --- |
| 用例总数 | 2099 | 2099 |
| passed | 2016 | **2031** |
| skipped | 83 | **68** |
| failed | **0** | **0** |

**第一趟那 15 个多出来的跳过不是回归，是运行中途屏幕不可用**：多出来的跳过全部带着
`needs an awake, unlocked display` 的理由（`CardLayoutTests` 5、`ChecklistInteractionTests` 8、
`NewTaskUserPathTests` 1、`GetInfoTests` 1、`CardTagFieldTests` 1 ＝ 16 处，其中
`DisplayGuardTests.testTheSkipCarriesTheReason` 反过来在这一趟**跑了**——它只在屏幕不可用时才检查）。
时间戳落在 13:07:14–13:10:02 之间，而整趟前后各跑一次 `/tmp/lockcheck2` 都是 `dict_locked=0 asleep=0`：
机器空载几分钟后显示器自己睡了，跑完前后又醒着。**没有任何用例失败**（`DisplayGuard` 的契约就是跳过而不是假红）。

第二趟用 `caffeinate -d` 按住「显示器不休眠」跑完（只在这一趟进程存活期间有效，不改系统设置、不改外观），
并每 20s 采一次屏幕探针：**17 次采样全是 `dict_locked=0 asleep=0`**。

**68 个跳过的构成**（串行日志里逐个有名字，和 N68 逐项对得上）：
66 个 `probe only: set ERRAND_*_SHOTS=<dir>` ＋ 1 个 `set ERRAND_SCREENSHOT_DIR`（共 67 个截图探针）
＋ 1 个 `DisplayGuardTests.testTheSkipCarriesTheReason`（"only checkable while the display is unavailable"，醒屏必跳）。
**没有任何 look 用例被跳过**：`SettingsLookTests`（4 条，含新增那条）、`SettingsIntegrationsTabTests`（21 条）、
`IntegrationDraftTests`（14 条）在这一趟里都 `passed`。

用例总数 2084（N68）→ 2099：新增 `IntegrationDraftTests` 14 ＋ `SettingsLookTests` 1，**一条没删**。

### 11.3 并行

`scripts/swift-test.sh`（默认 `--parallel --num-workers 8` ＋串行补跑 `MultiTagFilterTests`）：
**2084 ＋ 15，零红**（2084＋15＝2099，和串行那趟的总数对得上）。同样在 `caffeinate -d` 下跑。

### 11.4 三 smoke ／ L10n

| 检查 | 结果 |
| --- | --- |
| `scripts/app-smoke.sh` | 绿（`app smoke: ok`；临时目录＋`ERRAND_DATA_DIR`，不碰用户数据） |
| `scripts/swift-binding-smoke.sh` | 绿（"Swift 调用 Rust 核心成功：买猫粮 -> completed，收到 2 次变更通知"） |
| `scripts/csharp-binding-smoke.sh` | 绿（99 tests，99 passed） |
| `scripts/unused-l10n-keys.py --check` | exit 0：零未用键，两语言键集合一致 |

### 11.5 相关批次（改完注释后再跑一遍）

`--filter 'ErrandAppTests.(IntegrationDraftTests|TeamsSettingsTests|JiraSettingsTests|CalendarSettingsTests|SettingsIntegrationsTabTests|SettingsLookTests|IntegrationRegistryTests|IntegrationPanelWiringTests|SecretInjectionTests|NonRoutedTextKeyTests)'`：
**124 个用例 0 失败**。

### 11.6 没碰的东西

`~/Applications/Errand.app`、`~/Library/Application Support/Errand`、`app.errand.dev` 偏好、用户钥匙串
一个都没动：测试一律注入 `secrets: InMemorySecretStore()`（N66）和内存偏好（`scratchDefaults()`），
冒烟只经临时目录 ＋ `ERRAND_DATA_DIR`。没开系统设置、没改外观（look 用例里的 `NSApp.appearance` 只作用于测试进程，
`tearDown` 复位）。没 push、没 merge。
