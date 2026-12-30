# N63：Jira 自定义域名修复——REST 请求走 serverInfo 的规范 baseUrl

Base：main `c4e9a0f`。本分支 `w-n63`。改动只有一个文件：`apps/macos/Sources/ErrandPlatform/JiraRestStore.swift`（+45/−3）。

## 1. 根因复核

**代码这边复核过，coordinator 的实测结论成立**：应用只认用户填的域名，从来不问 Jira 真正的主机。

| 位置（base `c4e9a0f`） | 事实 |
| --- | --- |
| `JiraRestStore.swift:49` | `URL(string: "https://\(preferences.siteHost)/rest/api/3/search/jql")`——直接拿配置拼 REST URL |
| `JiraPreferences.swift:49` `siteHost` | 只做去空白、去 scheme、去末尾斜杠，**没有任何主机解析** |
| `JiraService.swift:77–78` `browseURL` | 也用 `siteHost` 拼浏览链接 |

全仓只有这两处消费 `siteHost`（`grep -rn siteHost apps/macos/Sources`）；应用只调 `search/jql` 一个 Jira 端点，
coordinator 用来定位的 `myself` **不在代码路径里**，是诊断手段。

实测形状（引用 coordinator 的结论，不复述凭据）：两个域名的 `GET /rest/api/2/serverInfo` 都 200，
`baseUrl` 指规范域名、`displayUrl` 指用户填的自定义域名、`deploymentType=Cloud`；同凭据同 JQL 下
自定义域名的 `POST /rest/api/3/search/jql` 回 **200 但 `{"issues":[],"isLast":true}`**，规范域名有工单。
即转发层对部分 api3 端点不转发凭据/上下文——**静默空，不是错误**，所以旧代码连状态行都报不出东西来。

另做了一次**不含任何凭据**的公开核对（`curl`）：

```
GET https://jira.atlassian.com/rest/api/2/serverInfo   → 200
baseUrl=https://jira.atlassian.com  deploymentType=Server  version=10.3.29  displayUrl=(没有)
```

两点用处：字段名确认；**`displayUrl` 不是到处都有**（Server 就没有），所以它不能当 REST 主机的来源——变异 M2 钉的正是这个。

## 2. 修复形状

`fetchIssues` 在发搜索前解析一次规范主机（`restHost(authorization:)`）：

| 关注点 | 做法 |
| --- | --- |
| 探测请求 | `GET https://<siteHost>/rest/api/2/serverInfo`，`Accept: application/json` ＋ 与搜索**同一个** `Authorization: Basic base64(email:token)` |
| 走哪条客户端 | 同一个 `http`（已包 `RetryingHTTPClient`）：429 按 `Retry-After` 退避、最多 4 次；401 不重试 |
| 取值 | `baseUrl` → `URL(string:)?.host`；空串/没有主机一律当失败。**只取 host**：Cloud 的 `baseUrl` 没有路径 |
| 缓存键 | 规范化后的 `siteHost`——用户补上或去掉 `https://`、末尾斜杠不算换站点（`testCacheKeyIsTheNormalizedSite`） |
| 缓存位置 | `private var canonical: (site: String, host: String)?`，**每个数据源实例一份、只在内存**：不落盘、不进 UserDefaults、不进核心 settings 表 |
| 失效 | 规范化后的 site 变了就重新探；**探测失败不写缓存**，下一次取数再探（不粘住） |
| 退回 | 连不上 / 非 2xx / JSON 读不懂 / 没有 `baseUrl` / `baseUrl` 没有主机 → 用 `siteHost`，搜索请求与旧实现逐字相同（§6） |
| 翻页 | 一次取数只探一次，后续页都用同一主机、不再探（`testPaginationStaysOnCanonicalHost`） |
| 没配置 | `isConfigured` 守卫在探测之前：没 token/站点/邮箱/JQL 时**连 serverInfo 都不发** |

「进程内缓存」在本应用里成立的范围：`AppServices.jira` 工厂每次启动建一个 `JiraRestStore`，
与 `JiraService` 同生命周期；换库/重启即新实例，缓存自然重来。

## 3. browseURL 的选择：保持用户配置的域名（零改动）

`JiraService.browseURL` **一个字没动**，仍用 `preferences.siteHost`——即 brief 里「否则保持 siteHost」那一支。三条理由：

1. 实测 `displayUrl` 就等于用户填的自定义域名，浏览器里它是好的；换成 `baseUrl` 反而把用户送去他不用的域名。
2. `displayUrl` 不是到处都有（§1 的公开 Server 实例就没有），把它当唯一来源会退化。
3. `browseURL` 是同步的（点一行就要用）。让它依赖异步探测结果，得把解析结果从平台层经 `JiraIssueStore` 契约漏到应用层，
   多一条跨层管道而收益为零。

「REST 换了主机、浏览链接不变」写成了用例：`testBrowseURLKeepsConfiguredDomainAfterCanonicalFetch`
（真实 `JiraRestStore` ＋ 假 HTTP，取数走 `acme.atlassian.net`，`open()` 仍开 `https://cloud.jira.example.com/browse/PROJ-1`）。

## 4. 一处显式决定：401/403 ＋「静默空」→ 报错，不显示「0 条」

brief 的两条要求在一种情形下会打架：「探测失败退回现行为」与「serverInfo 的 401 等错误要能体现在状态行（别静默吞）」。
情形是：**探测 401，退回后搜索却「200 但空」**——照字面纯退回就会显示「0 条」，正是这次 bug 的样子。

取的做法（`probeAuthError`，共 3 行 ＋ 收尾 1 行）：探测拿到 401/403 时把 `JiraError.http(status:message:)` 记下来
（message 走 Jira 自己的 `errorMessages`，与搜索同一个 `serverMessage`），然后照旧退回 `siteHost` 搜一次：

| 退回后搜索的结果 | 交出去的东西 | 用例 |
| --- | --- | --- |
| 抛错 | **搜索自己的错**（文案语义完全不变） | `testServerInfo401ThenSearch401ReportsSearchError` |
| 成功且有工单 | 照常给工单，不把成功变成错误 | `testServerInfo401WithWorkingSearchStillReturnsIssues` |
| 成功但 0 条 | 抛探测那个 401/403 → 状态行走**既有**的「凭证失效」文案 | `testServerInfo401WithSilentlyEmptySearchThrowsCredentials` |

只对 **401/403** 生效：404/500/连不上时「空」可能真的是空，不改。每次真探测前清零，
免得上一轮的 401 漏到下一轮（`testProbeAuthErrorDoesNotLeakIntoLaterFetches`，变异 M4）。
状态行文案与分支一个字没改（`SettingsWindow.jiraStatusText` 未动），走的是既有的 `.http(401)` → `settings.jira.status.credentials`。

这是本轮唯一超出 brief 字面的地方，也是 §11 唯一请 coordinator 过目的决定。

## 5. 测试（先红后绿）

17 个新用例：数据源 13（`ErrandPlatformTests.JiraRestStoreTests`）＋ 服务 2（`JiraServiceTests`）＋ 设置页 2（`JiraSettingsTests`）。

- **红**（提交 `e4de37a`，实现前）：`16 failed / 49 passed`（三个 Jira 测试类；49 绿＝48 个老用例 ＋ 下面那 1 个先绿的新用例）。
  唯一先绿的是 `testServerInfo401WithWorkingSearchStillReturnsIssues`——它钉的就是「退回后行为不变」。
- **绿**（提交 `5fc0088`，实现后）：`65 passed / 0 failed`。

| 用例 | 钉住的东西 |
| --- | --- |
| `testSearchUsesServerInfoBaseURLHost` | 自定义域名搜索静默空、规范域名有工单 → 拿到工单；请求序列＝[探测, 规范主机搜索]；探测是 GET ＋ 同样的 Basic；JQL 不变 |
| `testServerInfoFailureFallsBackToSiteHostVerbatim` | 7 种失败形状 ＋ 连不上 ＋ 翻页：退回 siteHost，请求与旧实现逐字相同（§6） |
| `testServerInfoSameHostLeavesSearchURLAlone` | `baseUrl` 就是配置主机时，请求与旧行为逐字相同 |
| `testCanonicalHostIsCachedAcrossFetches` | 同一 site 两次取数只探一次，两次搜索都在规范主机 |
| `testCacheIsInvalidatedWhenSiteChanges` | 换 site → 重新探新 site → 搜索去新的规范主机（四条请求的完整序列） |
| `testCacheKeyIsTheNormalizedSite` | scheme/末尾斜杠变化不算换站点，仍只探一次 |
| `testProbeFailureIsNotCached` | 先 404 退回、后探通 → 第二次就走规范主机 |
| `testServerInfo401WithSilentlyEmptySearchThrowsCredentials` | 401 ＋ 静默空 → 抛 401，message 是 Jira 自己的话 |
| `testProbeAuthErrorDoesNotLeakIntoLaterFetches` | 上一轮的 401 不许漏到下一轮真的空结果 |
| `testServerInfo401ThenSearch401ReportsSearchError` | 搜索自己的 401 优先；搜索不重试 |
| `testServerInfo401WithWorkingSearchStillReturnsIssues` | 探测失败不把成功的取数变成错误 |
| `testPaginationStaysOnCanonicalHost` | 翻页不再探、不换主机，`nextPageToken` 照旧 |
| `testProbeBacksOffOn429ThenFallsBack` | 探测走同一个退避客户端（4 次），试完仍失败就退回 |
| `testBrowseURLKeepsConfiguredDomainAfterCanonicalFetch` | REST 走规范主机，浏览链接仍是用户配置的自定义域名 |
| `testServerInfoCredentialsErrorReachesStatus` | `JiraService.lastError` / `status` 是 401，列表空态而不是「0 条」的假成功 |
| `testServerInfoCredentialsErrorShowsInStatusLine` | 设置页状态行＝「凭证失效」＋红字，**不是**「0 条」 |
| `testCustomDomainConfigFetchesThroughCanonicalHost` | 用户那份自定义域名配置直接可用：状态行「1 条」，站点输入框不被改写 |

**老用例一条没删、断言一条没削弱。** 共享假 performer 只是把 serverInfo 单独路由
（照 `TeamsGraphStoreTests` 里 token 端点的既有写法）：不占搜索脚本、不进 `requests`/`bodies`/`callCount`，
默认回 404，于是老用例全部走「探测失败 → 退回 siteHost」那条路。`git show e4de37a` 里被删的行只有
`init` 签名一行、一个空行、以及类尾花括号的位置——没有任何断言。另给「没配置就别发请求」补了一条
`serverInfoRequests.count == 0`（加断言，不是改断言）。

新增的 `RoutingHTTP` 按 URL 绝对串路由，**没登记的 URL 一律 404**：请求发错主机不会被宽容的替身掩盖。

## 6. revert-check：退回时与旧行为逐字相同

测试里 `legacySearchRequest(pageToken:)` 照抄 N63 之前的造请求代码（URL、POST、三个头、`JSONSerialization` 请求体），
`assertVerbatim` 逐项对照：

- `url.absoluteString`、`httpMethod`、`allHTTPHeaderFields` **整个字典**；
- `httpBody` 解析成 `NSDictionary` 后逐字段相等，**并按 `sortedKeys` 规范化后逐字节相等**。

请求体为什么不直接比原始字节：JSON 对象的键序由 Foundation 枚举字典的顺序决定，**跨进程不稳定**。
第一趟整趟里 `testServerInfoSameHostLeavesSearchURLAlone` 就这么偶红过一次——两边都是 147 字节、
逐字段对照通过，只有键的排列不同。规范化之后比字节，对照的东西一样多（每个键、每个值、数组顺序），
但不再受进程序列影响（提交 `7079e1f`）。断言没有放宽。

覆盖：404 / 500 / 坏 JSON / 没有 baseUrl / baseUrl 空 / baseUrl 不是 URL / baseUrl 没有主机 / 传输层连不上，
以及翻页第二页（带 `nextPageToken`）、`baseUrl` 与配置同主机的情形。全部逐字相同。

## 7. 变异（5 处，全部先红后还原绿）

| 变异 | 改法 | 红的用例 | 红/绿 |
| --- | --- | --- | --- |
| M1 缓存不随 site 失效 | `if let canonical, canonical.site == site` → `if let canonical` | `testCacheIsInvalidatedWhenSiteChanges` | 1 红 / 64 绿 |
| M2 取错字段 | `ServerInfo.baseUrl` → `displayUrl` | 8 个：`testSearchUsesServerInfoBaseURLHost`、`testCanonicalHostIsCachedAcrossFetches`、`testCacheIsInvalidatedWhenSiteChanges`、`testCacheKeyIsTheNormalizedSite`、`testPaginationStaysOnCanonicalHost`、`testProbeFailureIsNotCached`、`testBrowseURLKeepsConfiguredDomainAfterCanonicalFetch`、`testCustomDomainConfigFetchesThroughCanonicalHost` | 8 红 / 57 绿 |
| M3 静默吞探测的凭证错误 | 删掉记 `probeAuthError` 的 3 行 | 4 个：数据源 401 用例、漏错用例、服务状态用例、设置页状态行用例 | 4 红 / 61 绿 |
| M4 探测错误不清零 | 删掉 `probeAuthError = nil` | `testProbeAuthErrorDoesNotLeakIntoLaterFetches` | 1 红 / 64 绿 |
| M5 探测失败也缓存 | 失败分支写 `canonical = (site, site)` | `testProbeFailureIsNotCached`、`testProbeAuthErrorDoesNotLeakIntoLaterFetches` | 2 红 / 63 绿 |

M2 红得最广，正说明「取哪个字段」是这次修复的要害：`displayUrl` 是用户填的那个域名，
拿它当 REST 主机等于什么都没修（而且 Server 根本没有这个字段）。
五次还原后都回到 `65 passed / 0 failed`，`git status` 干净。

## 8. 分层与零影响

- **只改 1 个文件**：`JiraRestStore.swift` +45/−3，全在 `ErrandPlatform`，只多用 Foundation 的 `URL`/`JSONDecoder`；
  不新增依赖、不依赖 FFI 映射层，分层约束没动。
- **core / fixture / 轨迹零影响**：`git diff main -- core` 空——核心一个字节没动，契约 fixture 与执行轨迹因此不可能变
  （`cargo test` 870 passed，与 N61 同数）。
- **C#/Swift 绑定零改动**：生成物不入提交，两个 smoke 都绿（§9）。
- **没碰用户的东西**：`~/Applications/Errand.app`、`~/Library/Application Support/Errand`、`app.errand.dev` 偏好都没动；
  **`jira.site` 没改**——测试全用 `scratchDefaults()`（纯内存的 `UserDefaults` 子类），app-smoke 只经临时目录＋`ERRAND_DATA_DIR`。
  修复后用户那份自定义域名配置直接可用，不需要他改任何设置。
- **token 不进报告/日志/固件**：固件用假 token `tok` 与假域名 `cloud.jira.example.com` / `acme.atlassian.net`；
  探测请求的 `Authorization` 头不落日志（`JiraService` 只记条数或错误文案）。
- 死代码：没留下未用的辅助（`legacySearchRequest` 的 `pageToken` 参数被翻页 revert-check 用着；
  应用层那份假 performer 里一度多余的 `route` 已删）。

## 9. 验证

Rust（`cd core`，核心零改动，仍按要求跑全）：

- `cargo test --no-fail-fast`：**870 passed / 0 failed**（75 个测试二进制），退出码 0。
- `cargo clippy --all-targets -- -D warnings`：干净，退出码 0。
- `cargo fmt --all -- --check`：干净，退出码 0。

绑定与契约：

- `scripts/csharp-binding-smoke.sh`：**99 passed / 99 total**（Test Run Successful），退出码 0。
- `scripts/swift-binding-smoke.sh`：绿（「Swift 调用 Rust 核心成功：买猫粮 -> completed，收到 2 次变更通知」），退出码 0。

Swift（`apps/macos`）：

- **串行整趟** `SWIFT_TEST_SERIAL=1 SWIFT_TEST_TIMEOUT=900 scripts/swift-test.sh`：退出码 1。
  按各 bundle 的 `Executed …` 汇总（不是 grep 行数——失败消息里嵌着嵌套宿主的输出，会多算）：
  **1955 executed / 91 skipped / 1863 passed / 1 个用例红**（那一个用例里 32 条断言）。
  91 是**锁屏**预期值（`requireAwakeDisplay` 自跳过），从串行日志逐条数出来的，不是从并行日志推断的。
  与 N61 的 1847 passed 对得上：1847 ＋ 本轮 17 个新用例 − 1（下面那条既有红）＝ 1863。
- **并行整趟** `scripts/swift-test.sh`：`[1940/1940]`（＝1955 − 15 个 `SERIAL_ONLY`），
  **只有同一条红**，Jira 与其余用例无红。并行那趟红了，所以脚本按设计没有补跑 `MultiTagFilterTests`。
- 屏幕状态探针 `/tmp/lockcheck2`（直接执行）：串行跑前 `dict_locked=1 asleep=1`、跑后 `dict_locked=1 asleep=0`，
  并行跑后同样 `dict_locked=1 asleep=0`——**全程锁屏**。
  （更早还跑过一趟：醒屏开始 `0/0`、中途锁屏 `1/0`，红的是同一条、同一个原因，见 §9.1。）
- `scripts/app-smoke.sh`：**ok**（临时目录＋`ERRAND_DATA_DIR`；写入/复核、后台启动、第二个实例交接、
  两库并存、重启恢复窗口全部通过）。`~/Applications/Errand.app`（06:20）与
  `~/Library/Application Support/Errand`（10:42）的时间戳都早于本轮工作，没被碰过。

### 9.1 唯一那条红：既有隐患，不是 N63 引入的

红的是 `ErrandAppTests.AppLookTests/testTheMainWindowAndCards`——**聚合守卫**，它要求嵌套宿主里
31 个 look 类逐个报 passed。实际发生的是嵌套宿主被自己的 **120s 看门狗** `SIGTERM` 掉（`status 15`），
于是 31 个类都「did not run」。

卡住的位置（`/usr/bin/sample` 抓的嵌套进程主线程，完整栈在 `/tmp/n63-nested-sample.txt`）：

```
AreasThingsTests.testTheSettingIsInGeneral()            AreasThingsTests.swift:165
SettingsWindowController.init(…)                        SettingsWindow.swift:149
SettingsWindowController.jiraPane()                     SettingsWindow.swift:673
SettingsWindowController.refreshJira()                  SettingsWindow.swift:686
KeychainSecretStore.get(service:account:)               SecretStore.swift:79
SecItemCopyMatching → SecKeychainItemCopyContent → ItemImpl::getContent
CSSM_DecryptDataFinal → SecurityServer::ClientSession::decrypt → mach_msg2_trap   ← 阻塞在这里
```

链条：

1. `AreasThingsTests.testTheSettingIsInGeneral` 造 `SettingsWindowController` 时**没有注入 secrets**，
   默认值是 `KeychainSecretStore()`——一个单元测试去读**用户真的登录钥匙串**。
2. 用户为了用 Jira 已经存了 token（`jira`/`token` 这条 generic password 确实在），读它要过 ACL 授权。
3. `AppLookHost` 把 `xctest` 拷一份、`vtool` 重标 SDK、再 `codesign -f -s -` **ad-hoc 重签**
   （`AppLookHost.swift:31`），每次都是新的代码身份，ACL 认不出 → 弹 SecurityAgent 授权框。
   实测：`SecurityAgent` 进程的启动时刻是 `11:35:02`，正好在嵌套宿主启动（`11:35:01.221`）后 1 秒。
4. 屏幕锁着，没人能点「允许」→ `SecItemCopyMatching` 一直阻塞 → 120s 看门狗杀进程 → 聚合守卫红。

**与 N63 无关的证据**：

- 这条路径上的文件与 base **逐字节相同**：`git diff c4e9a0f..HEAD -- AreasThingsTests.swift SettingsWindow.swift SecretStore.swift` 空。
  本轮只改了 `JiraRestStore.swift` ＋ 3 个 Jira 测试文件。
- 同一个用例在**普通宿主**里单跑 **0.248s 通过**（`swift test --filter AreasThingsTests/testTheSettingIsInGeneral`）——
  只有 ad-hoc 重签的嵌套宿主会触发授权框。
- 两趟（醒屏→锁屏、全程锁屏）红的是同一条、同一个栈；Jira 的 65 个用例在整趟串行日志里逐条 passed
  （`JiraRestStoreTests` 30 ＋ `JiraServiceTests` 21 ＋ `JiraSettingsTests` 14）。
- 这是**用户配好 Jira token 之后才暴露**的：钥匙串里没有那条 item 时不会弹框，所以 N61 那几轮全绿。

**给 coordinator 的建议（本轮没做，超出 N63 范围）**：测试里 16 处构造 `SettingsWindowController`，
**15 处没注入 secrets**（只有 `JiraSettingsTests` 的主 fixture 注入了），也就是 15 处会读用户真钥匙串。
建议单开一轮把这些改成注入 `InMemorySecretStore()`——不削弱任何断言，只是让单元测试不再碰用户的秘密。
在那之前，整趟测试要全绿需要用户在醒屏时点一次授权框（ad-hoc 重签每次换身份，点「始终允许」也未必一劳永逸）。
我没有替用户点任何授权框，也没动钥匙串、ACL 或他的 token。

## 10. 提交

Base `c4e9a0f`（不含）→ `HEAD`：

| commit | 内容 |
| --- | --- |
| `e4de37a` | Task 1：17 个新用例（16 红 / 49 绿：48 个老用例全绿 ＋ 1 个新用例先绿），共享假 performer 把 serverInfo 单独路由 |
| `5fc0088` | Task 2：serverInfo 探测 ＋ 按 site 的进程内缓存 ＋ 失败退回 ＋ 401/403 静默空兜底（65 绿） |
| `7079e1f` | revert-check 的请求体对照改成规范化后比字节（键序跨进程不稳定，见 §6） |
| （本报告） | `apps/macos/N63-REPORT.md` |

未 push、未 merge。

## 11. 要 coordinator 定的

1. §4 那一处：探测 401/403 且退回后搜索「成功但 0 条」时抛错，而不是显示「0 条」。
   这是为了满足「别静默吞」，也只对 401/403 生效。若不认同，删掉 `probeAuthError` 相关 4 行即回到纯退回，
   届时 3 个用例会红（数据源、服务状态、设置页状态行各一），按你的裁决处置。
2. §9.1 那条既有红要不要单开一轮修（15 处测试注入假 secrets）。本轮按「只做本任务」没有动它，
   所以整趟串行/并行都带着这一条红——**不是 N63 引入的，证据在 §9.1**。