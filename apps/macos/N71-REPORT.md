# N71：Teams 设置页「退出登录」（换账号用）

分支 `w-n71`，基 `main`（`98efbfd`，已含 N67＋N68＋N69＋N70）。三次提交：

```
e3d5424 N71: Teams 设置页「退出登录」——清凭证＋作废缓存换账号，不关总开关、不开浏览器
53dc94d N71: 补两条把 logout 自己的责任钉住的测试＋注释归位
ea6db66 N71: 注释写准确——failedDays 那一路钉的是整条换账号重试的路，不是单独那一行
```

改动范围（`git diff --stat main..HEAD`）：

```
 apps/macos/Sources/ErrandApp/SettingsWindow.swift  |  24 ++++-
 apps/macos/Sources/ErrandApp/TeamsService.swift    |  19 ++++
 .../Sources/ErrandCommands/Localization/en.json    |   1 +
 .../ErrandCommands/Localization/zh-Hans.json       |   1 +
 .../Tests/ErrandAppTests/TeamsServiceTests.swift   | 118 +++++++++++++++++++++
 .../Tests/ErrandAppTests/TeamsSettingsTests.swift  |  87 +++++++++++++++
 .../Tests/ErrandListTests/ExternalPagesLookTests.swift |   1 +
 .../Tests/ErrandListTests/TeamsLookTests.swift     |   1 +
 8 files changed, 249 insertions(+), 3 deletions(-)
```

**core 零改动**（`git diff main..HEAD -- core/` 空）；**会话层零改动**
（`GraphAuthenticator.swift` 一个字节没动，`logout()` 与它的两条测试 `testLogoutClears` /
`testLogoutWithoutTokensIsHarmless` 原样绿）；`TeamsGraphStore` 也没动。
N67／N68／N69／N70 的测试一条没改、一条没删、一处断言没放松。

## 1. 形状

| 位置 | 内容 |
| --- | --- |
| 集成 › Teams › 按钮一排 | 登录 Microsoft ／ **退出登录** ／ 刷新（`NSStackView`，spacing 8，照旧） |
| 退出按钮何时出现 | `refreshTeams()` 里 `teamsLogout.isHidden = !signedIn`——已登录才摆出来，未登录/没接 Teams 都藏着 |
| 点它 | `teamsLogoutPressed()` → `teams?.logout()` ＋ `refreshTeams()`，**没有模态确认框** |
| 无障碍标识 | `settings.teams.logout`（照集成页其它按钮的写法，用键本身） |
| 服务 | `TeamsService.logout()`：清凭证＋作废缓存＋清补抓的账＋清错误，按总开关落状态，`notify()` |
| 协议 | `TeamsAuthenticating` 加 `func logout()`；`extension GraphAuthenticator: TeamsAuthenticating {}` 自动满足 |

不弹确认框的理由照任务拍板：重新登录只是一次点击、低风险，按钮又只在已登录时出现；
模态会抢前台，也不好测。

## 2. 语义（四条硬约束逐条落在哪）

| 约束 | 实现 | 钉它的测试 |
| --- | --- | --- |
| **退出≠关闭** | `logout()` 不写 `preferences.enabled`；`status = preferences.enabled ? .needsLogin : .disabled` | `testLogoutKeepsEnabledSwitchAndOpensNoBrowser`、`testLogoutWhenDisabledStaysDisabled`、`testLogoutButtonPressSignsOut`（开关仍 `.on`） |
| **F2 不开浏览器** | `logout()` 里没有 `auth.login()`、没有 `store.requestAccess()`、没有 `openURL` | `testLogoutKeepsEnabledSwitchAndOpensNoBrowser`（openURL 计数 0、`auth.logins` 不变、`accessRequests` 0） |
| **令牌不进日志** | 只 `log("teams: signed out")`，不带任何 token 值 | 实现里就这一句；`testThePaneKeepsSecretsOutOfPreferences` 原样绿 |
| **N66 不读真钥匙串** | `TeamsSettingsTests` 里 5 处 `SettingsWindowController` 构造全部注入内存秘密存储（第 478 行那处是包着 `InMemorySecretStore` 的 `RecordingSecretStore`） | 两个测试文件里没有任何 `KeychainSecretStore` / `SecItemCopy` 引用 |

**缓存为什么不去 store 里删**：`TeamsGraphStore.access = auth.isLoggedIn ? .granted : .notDetermined`
（`TeamsGraphStore.swift:61`），logout 后 `events(on:)` 的 guard（`TeamsService.swift:114`）自然返回 `[]`。
服务自己那一份按天缓存也清（双保险），**窗口外补抓的账必须清**——`fetchedDays` 不清的话，
换账号后那一天不会重抓，上一个账号的会就留给下一个账号看了（变异 m10 实证）。

**N69 暂存不受影响**：logout 不碰 `teamsClientIDDraft`、不提交 client_id、不改保存按钮态
（`testLogoutLeavesTheClientIDDraftAlone`）。

## 3. 测试：12 条新用例（先红后绿）

**红**（实现之前跑 `scripts/swift-test.sh --filter TeamsServiceTests --filter TeamsSettingsTests`）：
编译就失败，错误正是「缺 logout」——

```
TeamsServiceTests.swift:258: value of type 'TeamsService' has no member 'logout'
TeamsServiceTests.swift:259: value of type 'FakeTeamsAuth' has no member 'logouts'
TeamsSettingsTests.swift:313: value of type 'SettingsWindowController' has no member 'teamsLogout'
```

完整红日志留在 `/tmp/n71/red.log`。实现后同一条命令绿（67 条，0 失败）。

### 服务层 `TeamsServiceTests`（7 条，文件 30→37）

| 用例 | 钉什么 |
| --- | --- |
| `testLogoutClearsCredentialsAndCache` | 先 login＋抓出缓存，logout 后 `isLoggedIn`/`isSignedIn` false、`events(on:)` 空、`.needsLogin`、`lastError` nil |
| `testLogoutWhenDisabledStaysDisabled` | 关着时 logout → `.disabled`，`preferences.enabled` 仍 false |
| `testLogoutKeepsEnabledSwitchAndOpensNoBrowser` | 开关仍 true、openURL 0 次、`auth.logins` 不变、`accessRequests` 0、`logouts` 1 |
| `testLogoutNotifiesSubscribers` | 订阅者 handler 与 `onStatus` 都被 fire |
| `testLogoutClearsTheLastError` | 401 红字状态下 logout → `lastError` nil、`.needsLogin` |
| `testLogoutLetsTheNextAccountRefetchAnOutOfWindowDay` | 甲账号窗口外那一天抓过，换乙账号后那一天重抓，甲的会不再显示 |
| `testLogoutLetsTheNextAccountRetryAFailedOutOfWindowDay` | 甲账号那一天**抓失败过**，换乙账号后照样重试并拿到乙的会 |

### 设置页 `TeamsSettingsTests`（5 条，文件 25→30）

| 用例 | 钉什么 |
| --- | --- |
| `testLogoutButtonHiddenWhenSignedOut` | 未登录 `isHidden`；没接 Teams 的构建里也藏着 |
| `testLogoutButtonShownWhenSignedIn` | 已登录显示、`isEnabled`、标题＝`settings.teams.logout`、无障碍标识；`assertVisibleInDetail` 真画在右详情里；**英文标题下三个按钮也不横向溢出**（最右那个按钮的 maxX ≤ 可视区 maxX） |
| `testLogoutButtonPressSignsOut` | 点退出 → `logouts` 1、未登录、按钮重新藏起来、账号行 signed_out、登录标题回「登录 Microsoft」、状态行 needs_login、**开关仍 on**、logins 0；随后用另一个账号重登成功、退出按钮回来 |
| `testLogoutButtonRedrawsEvenWithoutTheStatusCallback` | 把 `onStatus` 摘掉再点，按钮仍自己重画（重画是 handler 自己的责任，照 `teamsReloadPressed`） |
| `testLogoutLeavesTheClientIDDraftAlone` | 暂存的 client_id 不被盖掉、保存仍可点、退出也不顺手提交 |

### 假实现补齐（协议加方法后必须补，全量 grep 过）

`grep -rn "TeamsAuthenticating" apps/macos --include='*.swift'` 只有三处假实现：

- `TeamsServiceTests.FakeTeamsAuth`：`private(set) var logouts`，`logout()` 记次数＋`loggedIn = false`＋`store?.loggedIn = false`（照 `login()` 翻 true 的写法，让 `FakeTeamsStore.access` 跟着回 `.notDetermined`）。
- `ErrandListTests/TeamsLookTests.LookTeamsAuth`、`ErrandListTests/ExternalPagesLookTests.LookPagesTeamsAuth`：`func logout() {}`（恒 `isLoggedIn=true` 的布局假实现，no-op）。

两个 look 类走 AppLookHost 量点、不取像素也不等动画，本来就没有 `requireAwakeDisplay` 守卫，
锁屏也照跑；这次没给它们加守卫，也没让它们抢前台。

## 4. l10n

| | en | zh-Hans |
| --- | --- | --- |
| 键数 | 962 → **963** | 962 → **963** |
| 新键 | `settings.teams.logout` = "Sign out" | `settings.teams.logout` = "退出登录" |

位置在 `settings.teams.relogin` 与 `settings.teams.reload` 之间（登录/重新登录/退出/刷新挨着）。
`python3 -I scripts/unused-l10n-keys.py --check` 退出码 0：两语言键集合一致、零未用键。

## 5. 变异（15 处：10 杀、5 存活且给出代码级理由）

纪律：每处改一下实现 → 跑 `--filter TeamsServiceTests --filter TeamsSettingsTests`（串行、`SWIFT_TEST_TIMEOUT=300`）
→ **无论红绿立刻 `git checkout --` 还原**（脚本带 `trap ... EXIT` 兜底）。
第二批每处先打印 `git diff --numstat` 证明变异确实落地（都是 `0+/1-`），避免「没改成功却当成等价」。
两批跑完 `git status --short` 都是空的，**没有残留变异文件**。
（第一批第一次尝试时实现尚未提交，`git checkout` 把实现擦回了 HEAD——发现后停掉那轮、
重新落实现并先提交，再在 committed 基线上重跑，下表是重跑的结果。）

| # | 变异 | 结果 | 红在哪 |
| --- | --- | --- | --- |
| m1 | `status` 恒 `.needsLogin` | **杀** | `testLogoutWhenDisabledStaysDisabled` |
| m2 | `status` 恒 `.disabled` | **杀** | `testLogoutClearsCredentialsAndCache`、`testLogoutClearsTheLastError`、`testLogoutButtonPressSignsOut` |
| m3 | 删 `cache.removeAll()` | 存活（等价，见 5.1） | — |
| m4 | 删 `auth.logout()` | **杀** | `testLogoutClearsCredentialsAndCache`、`testLogoutKeepsEnabledSwitchAndOpensNoBrowser`、`testLogoutButtonPressSignsOut`（11 处断言红） |
| m5 | `isHidden = signedIn`（反了） | **杀** | `testLogoutButtonHiddenWhenSignedOut`、`testLogoutButtonShownWhenSignedIn`、`testLogoutButtonPressSignsOut` |
| m6 | `isHidden = false`（恒显示） | **杀** | `testLogoutButtonHiddenWhenSignedOut`、`testLogoutButtonPressSignsOut` |
| m7 | logout 里加 `preferences.enabled = false` | **杀** | `testLogoutKeepsEnabledSwitchAndOpensNoBrowser` 等 5 条（8 处断言红） |
| m8 | 删 `notify()` | **杀** | `testLogoutNotifiesSubscribers`（订阅者＋onStatus 两处） |
| m9 | 删 `lastError = nil` | **杀** | `testLogoutClearsTheLastError` |
| m10 | 删 `fetchedDays.removeAll()` | **杀** | `testLogoutLetsTheNextAccountRefetchAnOutOfWindowDay` |
| m11 | handler 不调 `refreshTeams()` | 首轮存活 → 补结构断言后**杀** | `testLogoutButtonRedrawsEvenWithoutTheStatusCallback`（3 处断言红） |
| m12 | 删 `failedDays.removeAll()` | 存活（等价，见 5.2） | — |
| m13 | 删 `inFlight.removeAll()` | 存活（见 5.3） | — |
| m14 | 删 `windowFetched = false` | 存活（等价，见 5.2） | — |
| m15 | 删 `lastFetch = nil` | 存活（等价，见 5.2） | — |

### 5.1 m3：`cache.removeAll()` 被前后两道不变量遮住

不是「测试没写够」，是这一行在当前语义下**观察不到**：

1. 退出后 `store.access` 随 `auth.isLoggedIn` 落到 `.notDetermined`，`events(on:)` 第一行 guard 就返回 `[]`——读不到缓存。
2. 回到 `.granted` 的唯一生产路径是重新登录，而 `login()` 必走 `reloadAndWait()`：成功那次 `store.fetch` 会 fire `onChange` → `invalidate()` → `cache.removeAll()`；失败那次 catch 里也显式 `invalidate()`（`TeamsService.swift:266`）。两条路都先把服务这份缓存清了。

所以它是双保险里被第一条带遮住的那条，留着是廉价保险（也是任务指定的实现），但**不能声称被某条测试杀掉**。
真正会漏旧账号数据的是 `fetchedDays`（m10 已实证被杀），因为数据源只替换抓过的范围、不清窗口外那一天。

### 5.2 m12／m14／m15：`reloadAndWait()` 自己也做同样的重置

`reloadAndWait()` 里本来就有 `failedDays.removeAll()`（`TeamsService.swift:247`，注释「显式刷新是重试的机会」）、
`lastFetch = now()`（243）、成功后 `windowFetched = true`。而退出后能再读数据必先经过 `login()` → `reloadAndWait()`，
所以这三行在 logout 里少写一次也观察不到差别。`testLogoutLetsTheNextAccountRetryAFailedOutOfWindowDay`
钉的是**整条换账号重试的路**走得通，不是单独那一行（这一点已写进该用例的注释，避免误导后来人）。

### 5.3 m13：要跨 logout 挂起一次 fetch 才看得见，且那是既有的竞态

`inFlight` 只有靠 `FakeTeamsStore.holds` 把一次窗口外补抓挂起、在挂起期间 logout 才可能观察到差别；
而那次 fetch 落地时仍会 `fetchedDays.formUnion(days)`（任务闭包捕获了 days），
所以「挂起期间换账号」的旧数据问题不是 logout 清一次 `inFlight` 能根治的——属于既有竞态，不在 N71 范围内。
没有为它编一个脆弱的竞态用例，如实记为未被杀。

**这四行重置照的是同文件 `dayChanged()` 的既有写法**（`fetchedDays`/`inFlight`/`failedDays` 三清＋`windowFetched = false`），
保持一致比抠掉「当前观察不到」的那几行更稳妥。

## 6. 验证

### 6.1 串行醒屏双跑（`SWIFT_TEST_SERIAL=1 SWIFT_TEST_TIMEOUT=900 scripts/swift-test.sh`）

| 趟 | started | passed | skipped | failed | 用时 |
| --- | --- | --- | --- | --- | --- |
| 第一趟 | 2128 | **2060** | 68 | **0** | 260.6s |
| 第二趟 | 2128 | **2060** | 68 | **0** | 262.5s |

对得上账：N70 的醒屏基线是 2116（2048 passed ＋ 68 skipped），这次 2128 ＝ 2116 ＋ **12 条新用例**，
12 条全部 passed，别的用例一条没多、一条没少。

**68 个跳过就是醒屏基线本身**，不是回归：67 个截图探针（66 个 `*ShotProbe` ＋ `JumpStartScreenshot.testCaptureLightAndDark`）
＋ `DisplayGuardTests.testTheSkipCarriesTheReason`。**零个 awake-display 跳过**。

屏幕状态（探针 `/tmp/lockcheck2`，读 `CGSessionCopyCurrentDictionary` ＋ `CGDisplayIsAsleep`）：
两趟都是跑前 `dict_locked=0 asleep=0`、跑后 `dict_locked=0 asleep=0`，中途每 20s 采一次各 17 次，
**全部 `dict_locked=0 asleep=0`**（醒着且没锁）。日志：`/tmp/n71/serial-run{1,2}.log`、
`/tmp/n71/display-probe-run{1,2}.log`。整趟外面套 `caffeinate -d`。

### 6.2 并行趟（`SWIFT_TEST_TIMEOUT=900 scripts/swift-test.sh`，默认 8 worker）

并行那趟 `[2113/2113]` 跑完，随后串行补跑 `SERIAL_ONLY`（`MultiTagFilterTests`）15 条：
`Executed 15 tests, with 0 failures`，整脚本退出码 0，**零红**。
2113 ＋ 15 ＝ 2128，与串行整趟同一批用例。日志 `/tmp/n71/parallel.log`。
（并行趟只印失败详情、不按名字印跳过，这是 N54 起的既有取舍。）

### 6.3 core / 钥匙串 / 前台

- **core 零改动**：`git diff main..HEAD -- core/` 空，本次纯 macOS 侧，没碰 Rust，
  所以 clippy／fmt／cargo test 未跑（无改动可验）。
- **没碰真钥匙串**：新用例全走假 auth 或 `InMemorySecretStore`；`GraphAuthenticator` 的两条 logout 测试原样绿。
- **没碰用户偏好**：服务/设置页夹具都用 `scratchDefaults()`，`AppPaths` 指 `/tmp/none`。
- **没抢前台**：设置页用例照既有写法只 `orderBack(nil)` ＋ `layoutSubtreeIfNeeded()`，不 `makeKey`、不 `activate`。

## 7. 没做的事

不安装、不碰用户数据/偏好/真钥匙串、不把窗口拉前台、不 push；装与合并由协调员醒屏核验后统一做。
