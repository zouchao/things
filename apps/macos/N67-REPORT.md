# N67：Teams client_id 存偏好＋防占位登录＋设置输入项（消 AADSTS700038 的代码侧）

Base：main `7205420`（已含 N62／N63／N64／N65／N66）。分支 `w-n67`。
核心（Rust `core/`）与绑定**零改动**。用户拍板：Teams 先做代码侧，Entra 注册用户自己来。

提交（分步，未 push／未 merge）：

| 提交 | 内容 |
| --- | --- |
| `7839057` | 先红：10 个用例（偏好 client_id／读序／活的 config，新 API 未实现，编译失败） |
| `c5862a9` | 转绿：`TeamsPreferences.clientID` ＋读序（偏好→环境→占位）＋ `OAuthConfig` 占位判据与活的 client_id |
| `713f133` | 先红：6 个用例（防占位／状态文案，新 case 未实现，编译失败） |
| `008e35f` | 转绿：`login()` 防占位 ＋ `TeamsStatus.needsConfiguration` ＋两语言引导文案 |
| `2673553` | 先红：6 个用例（设置输入项＋look，新控件未实现，编译失败） |
| `cb26325` | 转绿：设置 › Teams 的 client_id 输入项 ＋浅/深 look 一条 |
| `dad4acd` | 先红：1 个用例（填完 client_id 状态行仍说「还没填」，**真的断言失败**） |
| `de4c5c7` | 转绿：填完 client_id 重估状态（照 Jira 那几栏的 reload） |

---

## 1. 结论先说

- 三件事都落地：**client_id 进本机偏好**（读序 偏好→环境变量→占位）、**login 防占位**
  （新状态 `needsConfiguration`，不调 `auth.login()`、不开浏览器）、**设置 › 集成 › Teams 多一栏 client_id**。
- **一处对任务描述的更正**：任务说「GUI 从 Finder/open 启动不继承 shell 环境」。
  实测 **`open` 从终端启动是会继承的**（§2.2 有对照证据）；不继承的是 **Finder／Dock／Spotlight** 那条路。
  根因结论不变——普通用户双击图标拿不到 env 注入——但证据按实际说，不照抄。
- 比任务多做了一件事，理由在 §3.3：client_id 是**用的时候**才读的，用户在设置里填完**不用重启**就能登录；
  填完还会重估状态行（§6.3）。不做的话，「填进去 → 点登录」这条正常路径仍然会被占位挡住，等于没修好。
- 老 Teams 测试**一个没删、断言一条没松**；新增 case 没有破坏任何 switch 穷尽（§5.1）。
- client_id **不进 Keychain、不进核心 settings 表**；token 照旧只在 Keychain（有用例钉住，§6.4）。

## 2. 现状复核与根因证据

### 2.1 锚点逐条核对（行号为**修前**）

| 任务给的锚点 | 实际 | 结论 |
| --- | --- | --- |
| `ErrandApplication.swift:74` 占位串 | 一致 | ✔ |
| `:77–79` `teamsClientID(environment:)` 只读 env，空则占位 | 一致 | ✔ |
| `:61` `OAuthConfig(clientID: AppServices.teamsClientID())` | 一致 | ✔ |
| `TeamsService.swift:169 login()` 直接 `auth.login()`，不防占位 | 一致（`public func login() async`，第一句就是 `let previous = status`） | ✔ |
| `TeamsStatus`（`:46`）五个 case | 一致 | ✔ |
| `TeamsPreferences`（`:11`）只有 `enabled` | 一致 | ✔ |
| `teamsPane()`（`SettingsWindow.swift:801`）无 client_id 输入项 | 一致 | ✔ |
| `refreshTeams()`／`teamsStatusText()`（`:827`／`:847`） | 一致 | ✔ |

另外核到两件任务没提、但影响做法的事：

1. **`OAuthConfig` 是值类型，`GraphAuthenticator` 和 `GraphTokenClient` 各存一份拷贝**
   （修前 `GraphAuth.swift:122` 与 `GraphAuthenticator.swift:100` 各一个 `private let config`）。所以「改 client_id」不能只改会话层那一半，
   否则授权 URL 用新值、token 请求用旧值。见 §3.3 的做法。
2. **占位串原本定义在 `ErrandApp`**（`AppServices.teamsClientIDPlaceholder`），而判据要落在
   `ErrandPlatform`（`OAuthConfig`）——依赖方向是 ErrandApp → ErrandPlatform，反过来不行。
   所以把真身挪到 `OAuthConfig.placeholderClientID`，`AppServices` 那个留成别名（§4.1）。

### 2.2 根因实测：env 注入到底哪条路有效

自建一个临时探针 bundle（**不是 Errand**）：`/tmp/n67/envprobe/EnvProbe.app`，
可执行文件只有一句 `/usr/bin/env > "$1"`，`LSBackgroundOnly`，不起窗口。跑完 `lsregister -u` 注销并删掉 bundle。

| 启动方式 | 命令 | 结果 |
| --- | --- | --- |
| 直接跑（shell 子进程） | `ERRAND_TEAMS_CLIENT_ID=shell-injected-value ./EnvProbe.app/Contents/MacOS/EnvProbe …` | env 里**有**这一项 |
| `open -g -n`（终端发起） | 同一个 shell 里 `open -g -n … --args …` | env 里**也有**这一项 |
| launchd 用户域（Finder／Dock 的父环境） | `launchctl getenv ERRAND_TEAMS_CLIENT_ID` | **空** |

两份 env dump 都是 144 行；**排序后逐行比，只差两项**：`__CFBundleIdentifier`（谁是主 bundle）
和 `PWD`（`/tmp/n67/envprobe` vs `/`）。其余一模一样——`open` 把调用者的环境整份带过去了，
连 `CLAUDE_CODE_ENTRYPOINT` 这种只在终端里有的变量都在
（`/tmp/n67/envprobe/shell-env.txt`、`gui-env.txt`）。

**所以准确的说法是**：`ERRAND_TEAMS_CLIENT_ID` 只对「从终端 `open`／直接跑二进制」有效；
Finder／Dock／Spotlight 启动的应用拿的是 launchd 会话那份环境，里面没有它。
普通用户双击图标 → `teamsClientID()` 返回全零占位 → `login()` 拿占位开浏览器 → 微软 AADSTS700038。
**偏好是唯一对普通用法有效的入口**，这正是要修的那一条。

## 3. 持久化与读序

### 3.1 偏好（`TeamsPreferences.swift:37`）

```swift
public var clientID: String {
    get { defaults.string(forKey: prefix + "teams.clientID") ?? "" }
    nonmutating set { defaults.set(newValue, forKey: prefix + "teams.clientID") }
}
```

逐字照 `enabled` / `JiraPreferences.site`：`UserDefaults.standard` ＋ 试用库按库路径 SHA256 前缀，
不另建套件（N40）。默认 `""`。`nonmutating set`，`let` 也能写。

### 3.2 读序（`ErrandApplication.swift:88`）

**本机偏好非空 → 环境变量 `ERRAND_TEAMS_CLIENT_ID` → 占位**，两处都先 trim，空白当作没填。

| 偏好 | 环境变量 | 结果 |
| --- | --- | --- |
| `"pref-id"` | `"env-id"` | `pref-id` |
| `"pref-id"` | 无 | `pref-id`（Finder 启动就是这一格） |
| `""` / `"   "` | `"env-id"` | `env-id`（dev／测试照旧） |
| `""` | 无 / `"   "` | 占位 |

签名从 `teamsClientID(environment:)` 扩成 `teamsClientID(library:defaults:environment:)`，
三个参数都有默认值，**老调用 `teamsClientID(environment:)` 一个字不用改**（老用例原样通过）。
标 `nonisolated`：工厂的闭包要跨隔离域读它。

### 3.3 client_id 是「用的时候」才读的（比任务多做的一件事）

`OAuthConfig` 多一个闭包 init（`GraphAuth.swift:54–73`）：

```swift
private let clientIDProvider: @Sendable () -> String
public var clientID: String { clientIDProvider() }
public init(clientID: String, …) { self.init(clientID: { clientID }, …) }   // 老写法照旧
public init(clientID: @escaping @Sendable () -> String, …) { … }
```

工厂改成 `AppServices.teamsOAuthConfig(library:)`（`ErrandApplication.swift:68/99`），
闭包里读偏好。**config 是值类型，两份拷贝共享同一个闭包**，所以授权 URL 和 token 表单永远同一个来源，
不会一半新一半旧（§2.1 第 1 条）。

不这么做的后果：用户填完 client_id，`GraphAuthenticator` 里那份 config 还是启动时的占位，
点登录仍然被 §4 的防线挡住，得重启应用才行——正常路径等于没修好。
`GraphAuthTests.testTheClientIDIsReadWhenItIsUsed` 与 `TeamsWiringTests.testTheFactorysOAuthConfigFollowsThePreference`
两条钉住它（变异 M3 就是把它冻回去）。

`DefaultsBox`（`ErrandApplication.swift:36`）：`UserDefaults` 线程安全但 SDK **没标 Sendable**，
直接捕获会编译失败（实测原文）：

```
error: capture of 'defaults' with non-Sendable type 'UserDefaults' in a '@Sendable' closure
note: class 'UserDefaults' does not conform to the 'Sendable' protocol
```

所以包一层 `private struct DefaultsBox: @unchecked Sendable`，只给这一处用。

## 4. 防占位：一处真相

### 4.1 占位串与判据各只有一处

- 占位串真身：`OAuthConfig.placeholderClientID`（`GraphAuth.swift:44`）。
  `AppServices.teamsClientIDPlaceholder` 改成它的别名；`testThereIsOnlyOnePlaceholderDefinition` 钉住两者相等。
- 判据：`OAuthConfig.isConfigured`（`GraphAuth.swift:76`）＝ trim 后非空 **且** 不等于占位。
- `GraphAuthenticator.isConfigured`（`GraphAuthenticator.swift:114`）只是把 `config.isConfigured` 转出去。
- `TeamsAuthenticating` 加 `var isConfigured: Bool { get }`（`TeamsService.swift:43`），
  **服务只问结果，不自己再存一份 client_id**（任务要求「选一处真相，别两份」）。

### 4.2 挡在 `login()` 的第一句（`TeamsService.swift:176`）

```swift
public func login() async {
    guard auth.isConfigured else {
        lastError = nil
        status = .needsConfiguration
        log("teams: sign-in needs a client_id first")
        notify()
        return
    }
    let previous = status
    …
```

占位时：**不调 `auth.login()`**（真实现里那就是 `ASWebAuthenticationSession.start()`）、不抓数、
`lastError` 保持 nil（不是错误），`notify()` 让设置页重画。

只挡「登录」这一下：`reloadAndWait`／`dayListOpened`／`clock` 一个字没动——
已经有凭证的用户照常取数、照常显示会议（`testAnExistingSignInStillFetchesWhileUnconfigured`）。

### 4.3 三个假登录各自声明

`FakeTeamsAuth`（`TeamsServiceTests.swift:87`）加 `var configured = true` ＋ `var isConfigured: Bool { configured }`；
`LookTeamsAuth`、`LookPagesTeamsAuth` 各加 `var isConfigured: Bool { true }`。
**默认都是 true，所以老用例的行为一个字节没变**；没有给协议加「默认实现」——那样漏写的替身会静默通过。

## 5. 状态与文案

### 5.1 新增 case 不破坏穷尽

`TeamsStatus` 变成 `case disabled, needsConfiguration, needsLogin, loading, ready, error(String)`。
全仓对它做 switch 的只有一处：

```
$ grep -rn "switch teams.status\|switch teams?.status" Sources Tests
Sources/ErrandApp/SettingsWindow.swift:867:        switch teams.status {
$ grep -rn "TeamsStatus" Sources Tests | grep -v Localization/
Sources/ErrandApp/SettingsWindow.swift:862:    /// 状态行：按 TeamsStatus / lastError 分支取本地化文案。
Sources/ErrandApp/TeamsService.swift:51:public enum TeamsStatus: Equatable {
Sources/ErrandApp/TeamsService.swift:82:    public private(set) var status: TeamsStatus
Tests/ErrandAppTests/TeamsSettingsTests.swift:3:// 状态行按 TeamsStatus / lastError…
```

补上这一处分支即可，没有别处需要改。

### 5.2 三个新键（两语言，`unused-l10n-keys.py --check` 零未用键、键集一致）

| 键 | zh-Hans | en |
| --- | --- | --- |
| `settings.teams.client_id` | 客户端 ID： | Client ID: |
| `settings.teams.client_id.placeholder` | Entra 应用注册里的「应用程序(客户端) ID」 | Application (client) ID from your Entra app registration |
| `settings.teams.status.needs_configuration` | 还没填客户端 ID。先在 Entra 门户注册一个应用（公共客户端，重定向 URI 用 msauth.app.errand.dev://auth），把「应用程序(客户端) ID」填进上面那一栏，再点登录。没填之前 Errand 不会打开浏览器。 | No client ID yet. Register an app in the Entra portal (public client, redirect URI msauth.app.errand.dev://auth), paste its Application (client) ID into the field above, then sign in. Errand will not open a browser until it is filled in. |

状态行颜色仍是 `.secondaryLabelColor`：没配置是**引导**，不是错误（`.error` 才标红）。
英文那一遍单独有用例，确认不是中文兜底。

## 6. 设置 › 集成 › Teams 的输入项

### 6.1 前后对照

| | 修前 | 修后 |
| --- | --- | --- |
| `teamsPane()` 的 arranged views | 5：开关／说明／账号行／按钮行／状态行 | 6：开关／说明／**client_id 行**／账号行／按钮行／状态行 |
| 可编辑控件 | 0 | 1（`NSTextField`，宽 320，标签宽 96，间距 8——与 Jira 那几栏同规格） |
| accessibility identifier | — | `settings.teams.client_id` |

位置在说明和账号行之间：先配置，再登录。

### 6.2 显示与写入

- `refreshTeams()`（`SettingsWindow.swift:842`）：`currentEditor() == nil` 时才写 `stringValue`
  （取数回来时 onStatus 会调到这里，正在编辑不覆盖，照 `refreshJira`）；`isEnabled = teams != nil`。
- 显示的是**当前值**（公开值，登录时它就明摆在浏览器地址栏里），不是密码框、不打码。
- 回车（action）与编辑结束通知（Tab／点到别处）都写：`teamsClientIDEdited(_:)`（`:911`）＋
  `controlTextDidEndEditing`（`:1117`）路由。写之前 trim 两端空白。

### 6.3 写完重估状态（第四步）

`teamsClientIDEdited` 里 `teams.preferences.clientID = …` 之后 `teams.reload()` ＋ `refreshTeams()`，
照 `jiraFieldEdited` 的写法。不这么做的话，用户按引导填完，状态行还在说「还没填客户端 ID」——
一句已经过时的话。填本身**不登录**（F2）：`testFillingTheClientIDClearsTheConfigurationHint`
同时钉住「状态从 needsConfiguration 变成 needsLogin」和「`auth.logins == 0`」。

### 6.4 不进钥匙串

`testTheClientIDGoesToPreferencesNotTheKeychain` 用一个记录每次写入的假秘密存储
（`RecordingSecretStore`，包着 `InMemorySecretStore`）造设置窗口：填完 client_id 后
`secrets.writes.isEmpty`，而偏好里正好多出 `teams.clientID` 这一个键。

## 7. 测试（先红后绿）

新增 **23 个用例**，四批，每批都先跑一次红：

| 批 | 用例数 | 红的样子 | 绿的证据 |
| --- | --- | --- | --- |
| 1 偏好／读序／活 config | 10 | 编译失败：`value of type 'TeamsPreferences' has no member 'clientID'`（11 条，SwiftPM 停在第一个失败目标） | `/tmp/n67/green1e.log`：49 passed / 0 failed |
| 2 防占位／状态文案 | 6 | 编译失败：`type 'TeamsStatus' has no member 'needsConfiguration'` | `/tmp/n67/green2.log`：68 passed / 0 failed |
| 3 输入项／look | 6 | 编译失败：`SettingsWindowController has no member 'teamsClientID'` | `/tmp/n67/green3.log`：57 passed / 0 failed（含 Jira／日历／集成 tab 三个邻居类） |
| 4 填完重估状态 | 1 | **真的断言失败**：`("needsConfiguration") is not equal to ("needsLogin")`，以及状态行两串文案不等 | `/tmp/n67/green4.log`：81 passed / 0 failed |

新增用例分布：`TeamsPreferencesTests` 5、`GraphAuthTests` 2、`TeamsWiringTests` 3、
`TeamsServiceTests` 3、`GraphAuthenticatorTests` 1、`TeamsSettingsTests` 8、`SettingsLookTests` 1。

老用例改动只有两类，都不削弱：三个假登录加 `isConfigured`（默认 true）；
一条断言的**说明文字**按 §2.2 的实测改准确（「Finder／open」→「从 Finder／Dock」），断言本身没动。

## 8. look

`SettingsLookTests.testTheTeamsClientIDFieldIsVisibleInBothAppearances`：浅色（aqua）与深色（darkAqua）各跑一遍，
钉住 client_id 输入框和它的标签**真的画在窗口里**（`assertVisibleInScroll`：在窗口里、自己和祖先没被藏、
落在滚动视口内、`visibleRect` 非空），标签与 Teams 分组标题**同一条 24pt 左边缘线**（算 `alignmentRectInsets`，
NSTextField 自带 2pt inset 的坑照 N64 的处理），框在标签右边、宽 320、与标签同一行（midY ±2pt）、
可编辑、不是 `NSSecureTextField`。只量点不取像素，所以不用 Retina 换算、不用 `requireAwakeDisplay`。

**AppLookHost 登记**：这一条加在**已登记**的 `SettingsLookTests` 里
（`AppLookTests.swift:16` 的 `testTheMainWindowAndCards` 类名单），没有新建类，所以名单不用改；
它会跟着在 Errand.app 得到的系统外观里再跑一遍。

## 9. 变异（4 处，全部先红后还原绿）

| # | 改哪儿 | 跑什么 | 结果 |
| --- | --- | --- | --- |
| M1 | 删掉 `login()` 里的防占位 guard | `TeamsServiceTests`＋`TeamsSettingsTests` | 退出码 1，**4 条红** |
| M2 | 读序忽略偏好（只用 env／占位，回到 N53） | `TeamsWiringTests` | 退出码 1，**2 条红** |
| M3 | config 构造时把 client_id 定死 | `GraphAuthTests`＋`TeamsWiringTests` | 退出码 1，**2 条红** |
| M4 | 输入项不写偏好 | `TeamsSettingsTests` | 退出码 1，**3 条红** |

每处跑完立刻 `git checkout -- <file>` 还原，并核对 `git status` 干净。
四处都用假 auth／假 http，**变异期间也不会开真浏览器、不出网**。

**M1**（`/tmp/n67/m1.clean.log`）：

```
TeamsServiceTests.swift:577: XCTAssertEqual failed: ("1") is not equal to ("0") - 占位 client_id 不调 auth.login()——浏览器根本不打开
TeamsServiceTests.swift:580: XCTAssertEqual failed: ("ready") is not equal to ("needsConfiguration")
TeamsSettingsTests.swift:318: XCTAssertEqual failed: ("Signed in. Your meetings show beside your to-dos.") is not equal to ("No client ID yet. …")
```

**M2**（`/tmp/n67/m2.clean.log`）：

```
TeamsWiringTests.swift:308: ("env-id") is not equal to ("pref-id") - 偏好优先于环境变量
TeamsWiringTests.swift:310: ("00000000-…") is not equal to ("pref-id") - 没有环境变量也拿得到
TeamsWiringTests.swift:333: ("00000000-…") is not equal to ("registered-id") - 同一个 config 就看到新值，不是构造时定死的
```

**M3**（`/tmp/n67/m3.clean.log`）：

```
GraphAuthTests.swift:284: ("first-id") is not equal to ("second-id")
GraphAuthTests.swift:287: ("first-id") is not equal to ("second-id") - token 请求和授权 URL 读的是同一个来源
GraphAuthTests.swift:291: XCTAssertFalse failed        ← isConfigured 也跟着冻住了
```

**M4**（`/tmp/n67/m4.clean.log`）：

```
TeamsSettingsTests.swift:346: ("") is not equal to ("registered-id")
TeamsSettingsTests.swift:347: ("") is not equal to ("registered-id") - 落在本机偏好里
TeamsSettingsTests.swift:360: ("") is not equal to ("typed-id")     ← 编辑结束通知那条路也红
```

## 10. Verification

### 10.1 整趟串行（醒屏）

`SWIFT_TEST_SERIAL=1 SWIFT_TEST_TIMEOUT=900 scripts/swift-test.sh` → **退出码 0**。
日志 `/tmp/n67/serial-full.log`（16:08:27 → 16:13:24，约 297s）。

- **2049 用例：1981 passed / 68 skipped / 0 failed**。
- **真实跳过数 68**，从串行日志逐条数出来（`/tmp/n67/skipped.txt`）：
  **67 个截图探针**（66 个 `*ShotProbe` ＋ `JumpStartScreenshot.testCaptureLightAndDark`，
  都要 `ERRAND_*_SHOTS` 环境变量才跑）＋ 1 个 `DisplayGuardTests.testTheSkipCarriesTheReason`
  （它本身就在验证「跳过带原因」）。**没有一条是屏幕不可用造成的跳过**。
- 屏幕状态探针 `/tmp/lockcheck2`（**直接执行**）：跑前 `dict_locked=0 asleep=0`，跑后 `dict_locked=0 asleep=0`；
  期间每约 12s 采一次，**25 个采样点全部 `dict_locked=0 asleep=0`**（`/tmp/n67/probe-serial.log`）
  ——全程醒屏未锁，look 用例量到的是真界面。采样脚本同时 `caffeinate -u -t 2`，防屏幕 idle 睡过去。
- `did not run` **0 条**，`XCTAssert … failed` **0 条**。
- 四条聚合守卫全绿：`testTheMainWindowAndCards` 54.011s、`testTheListAndTheOpenCard` 16.242s、
  `testTheSidebar` 1.893s、`testQuickEntry` 3.324s。**新加的 look 用例就在第一条里**
  （`SettingsLookTests` 已登记），所以它在 Errand.app 得到的系统外观的嵌套宿主里也真的跑过。
- 日志里 213 行 `error:` **全部**是 CoreData／AddressBook 的 XPC 噪声（`com.apple.contactsd.persistence`
  连不上），非噪声 `error:` 0 行；base 上也有，与本轮无关。

**用例总数与 N65 那趟（2016）对得上**：2016 ＋ 10 ＋ 23 = 2049。
＋23 是本轮新增；＋10 是 N64 的 `bfd87c9`（8 个）与 `b5c282e`（2 个 look）——
它们在 N65 量完数之后才并进 main，N65 的 base `59b8b2f` 不含这 10 个。

### 10.2 另跑并行整趟确认无红

`scripts/swift-test.sh`（默认 8 worker ＋ 串行补跑 `MultiTagFilterTests`）→ **退出码 0**，
**2034 ＋ 15 = 2049，0 失败**（16:14:17 → 16:17:06，约 169s；日志 `/tmp/n67/parallel-full.log`）。
这一趟**一次抖动都没有**：`XCTAssert` 失败 0 条、`error:` 0 行。
屏幕探针 14 个采样点全部 `dict_locked=0 asleep=0`。

### 10.3 core（零改动，仍按 Verification 跑一遍）

`git diff main..HEAD -- core` **空**。

| 命令 | 结果 |
| --- | --- |
| `cargo test --no-fail-fast` | 退出码 0，**870 passed / 0 failed**（75 个测试二进制，逐个 `test result: ok`） |
| `cargo clippy --all-targets -- -D warnings` | 退出码 0，干净 |
| `cargo fmt --all -- --check` | 退出码 0，干净 |

日志 `/tmp/n67/core.log`。

### 10.4 三个冒烟 ＋ 文案键

| 命令 | 结果 |
| --- | --- |
| `scripts/csharp-binding-smoke.sh` | 退出码 0，**99 passed / 99** |
| `scripts/swift-binding-smoke.sh` | 退出码 0，「买猫粮 -> completed，收到 2 次变更通知」 |
| `scripts/app-smoke.sh` | 退出码 0，`app smoke: ok`（含 msauth 回调 scheme 检查、两库并行、重启恢复窗口） |
| `scripts/unused-l10n-keys.py --check` | 退出码 0，**零未用键、两语言键集一致** |

日志 `/tmp/n67/csharp-binding-smoke.log`、`swift-binding-smoke.log`、`app-smoke.log`。
app-smoke 全程在 `mktemp -d` 的临时副本上跑（`ERRAND_DATA_DIR`／`ERRAND_WIDGET_DIR` 指临时目录，
`open -g -n` 不抢前台），跑完注销 LaunchServices 并删掉副本。
用户自己那个 `~/Applications/Errand.app` 实例（15:16:46 起就在跑）**没被碰过**，跑完仍在。

## 11. 硬约束核对

| 约束 | 证据 |
| --- | --- |
| 不削弱断言、不删测试 | 老用例零删除；改动只有三个假登录加 `isConfigured`（默认 true）＋一条说明文字改准确 |
| 新增 case 不破坏 switch 穷尽 | 全仓只有 `teamsStatusText()` 一处 switch，已补分支；整趟编译通过 |
| client_id 不进 Keychain | `RecordingSecretStore.writes.isEmpty`（§6.4） |
| client_id 不进核心 settings 表 | `git diff main..HEAD -- core` 空；本轮只新增 `teams.clientID` 一个偏好键（用例核对 `teams.*` 键集正好是 `clientID`＋`enabled`） |
| token 照旧 Keychain | `GraphAuthenticator` 的存取一个字节没动 |
| 测试构造 SettingsWindowController 注入 secrets | 新增的两处构造分别注入 `RecordingSecretStore`（内存）与 `InMemorySecretStore()` |
| 假 auth／假 openURL，不出网、不开真浏览器、不读真钥匙串 | 新增用例全部用 `FakeTeamsAuth`／`FakeTeamsStore`／`FakeHTTP`／`InMemorySecretStore`；变异期间同样 |
| 不碰 ~/Applications/Errand.app、用户数据目录、app.errand.dev 偏好、钥匙串 | 只跑 `scripts/swift-test.sh` 与临时目录里的探针；app-smoke 走临时目录＋`ERRAND_DATA_DIR`＋`open -g -n` |
| 只有 coordinator 能 merge | 未 push、未 merge，全部提交留在 `w-n67` |

## 12. 明确没做的

- **Entra 应用注册**：用户自己来（拍板）。没有真实 client_id 的端到端登录没跑——那要出网、开真浏览器。
  注册时除了重定向 URI，还要把「支持的帐户类型」选成含个人 Microsoft 账号那档（authority 是 `common`）。
- **client_id 格式校验**：只挡空／空白／占位。填了别的不合法值仍会开浏览器，由 Entra 原样报错
  （服务端的话本来就透传到状态行，排错要看它说了什么）。
- 没动 `settings.teams.note`、没动 token 存储、没动核心与绑定。