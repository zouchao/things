# W1c 报告：C# 集成客户端（HTTP 重试、Jira、Microsoft Graph 登录与 Teams）

基 `main` 93bf986。新增 `Errand.App/Platform` 和 `Errand.App.Tests/Platform`，没有改 `core` 和已有的 C# 文件，没有新增 NuGet 依赖。`apps/macos` 只改了 `JiraRestStore.swift` 和它的测试，见「[两边一起修的 Jira 缺陷](#两边一起修的-jira-缺陷)」。

## 结论

- 范围内的移植全部完成。`Errand.App.Tests` **345 通过 0 失败**，其中新增 267（169 个测试方法）。Swift 的 `JiraRestStoreTests` 31 通过 0 失败。
- `scripts/csharp-binding-smoke.sh` 通过，`Errand.Core.Tests` 99 通过 0 失败。`unused-l10n-keys.py --check` 零未用键。
- 变异 84 处，84 杀。
- 全程在 Mac 上跑，**没有在 Windows 上跑过，也没有连过真的 Jira 和 Microsoft**。
- 有 1 件事要你做，见「[要你做的](#要你做的)」。

## 要你做的

Graph 回调用 loopback，需要在 Entra 应用注册里加重定向 URI `http://localhost`，见「[Windows 上的 Graph 回调](#windows-上的-graph-回调)」。

## 两边一起修的 Jira 缺陷

移植时发现 Mac 的 `JiraRestStore` 有一个缺陷，已在 Swift 和 C# 两边修掉（单独一个提交）。

- **现象**：站点 A 正常，换到凭证无效的 B，再换回 A。A 如果确实是 0 条，会误报 401「凭证失效」。
- **原因**：回到 A 时命中主机缓存，提前返回，没有清掉 B 留下的 `probeAuthError`。
- **修法**：把清空那一行移到缓存判断之前，两边各移一行。
- **用例**：`testProbeAuthErrorIsClearedWhenReturningToACachedSite`（C# 去掉 `test` 前缀）。两边都先确认失败再修；删掉清空那一行，两边的测试也都会失败。

## Windows 上的 Graph 回调

**推荐：系统浏览器＋loopback，回调地址 `http://localhost:<端口>`。**

Entra 里要做的（同一个应用注册，Mac 的 `msauth.app.errand.dev://auth` 留着）：

1. 「身份验证」→ 添加平台 → **移动和桌面应用程序**。
2. 自定义重定向 URI 填 `http://localhost`，不带端口，末尾不带斜杠。Entra 匹配 localhost 时忽略端口，但路径要一致。
3. 不要再登记只有端口不同的 localhost 地址，也不要登记到 Web 或 SPA 平台。

没选别的做法，原因是：

| 做法 | 不选的原因 |
|---|---|
| 协议激活（沿用 `msauth.…://auth`） | 要注册协议；回调会启动第二个进程，得转给已开着的那个；别的应用也能抢注同名协议 |
| `http://127.0.0.1` | 微软更推荐它，但门户的输入框不收，要手改应用清单 |
| Windows App SDK 的 `OAuth2Manager` | 官方文档写明目前只在实验版里 |
| MSAL＋WAM | 要加依赖，也和 Mac 的手动 PKCE 不是同一套 |

代码里回调地址已可配置：`new OAuthConfig(() => clientId, () => redirectUri)`，用的时候才读。A2w 实现时注意：

- **端口要先定下来。** `LoginAsync` 先读回调地址拼授权 URL，再调 `IWebAuthenticating`，换 token 时又读一次。一次登录里三处必须是同一个端口。
- 浏览器可能把 `localhost` 解析成 IPv6，`127.0.0.1` 和 `::1` 都要监听。
- 只在登录期间监听，收到一次回调就关，给浏览器回一页「可以关掉这个页面了」。
- 用户关掉浏览器标签时应用收不到通知。要有「取消」按钮和超时，抛 `GraphAuthError.Cancelled`。

依据：微软文档 [重定向 URI 的限制](https://learn.microsoft.com/en-us/entra/identity-platform/reply-url)、[桌面应用注册](https://learn.microsoft.com/en-us/entra/identity-platform/scenario-desktop-app-registration)、[OAuth2Manager](https://learn.microsoft.com/en-us/windows/apps/develop/security/oauth2)。

## 留给 A2w 的接缝

| 接口 | 要实现什么 |
|---|---|
| `IWebAuthenticating` | 打开浏览器、等回调，见上一节 |
| `ISecretStore` | Windows 凭据管理器，见下 |
| `IPreferenceStore` | 本机偏好（布尔和字符串）。Mac 直接用 UserDefaults，这里抽成接口 |
| `SystemHttpClient` | 已实现，可直接用。整个应用共用一个实例 |

**凭据管理器（CredWrite / CredRead / CredDelete）**

- `CRED_TYPE_GENERIC`，`TargetName` 用 `Errand/<service>/<account>`，`Persist` 用 `CRED_PERSIST_LOCAL_MACHINE`。
- `CredWrite` 本身就是覆盖写。`CredRead` 找不到返回 null，`CredDelete` 找不到算成功（`ERROR_NOT_FOUND`，1168），其余错误码抛 `SecretStoreError`。
- **上限 2560 字节**（[文档](https://learn.microsoft.com/en-us/windows/win32/api/wincred/ns-wincred-credentialw)）。工作账号的 access/refresh token 可能超过，存不进去就登录不了。A2w 按分段存实现：UTF-8 编码，超过 2560 字节就切成几条，读的时候拼回来。覆盖和删除要把旧的分段一起清掉，缺了任何一段就当没存过。
- `SecretStoreTests.Contract` 是任何实现都要过的契约，另加 8 KB 的往返，以及长的换成短的之后不留旧分段。

其他：

- `JiraRestStore`、`GraphAuthenticator`、`TeamsGraphStore` 要在界面线程上用（Mac 是 `@MainActor`）。
- 取消是显式的 `CancellationToken`，抛 `OperationCanceledException`，不会包成「连不上」。移植 `JiraService`、`TeamsService` 时要单独接住它。
- client_id 的读取顺序（偏好 → 环境变量 → 占位）在 Mac 的 `AppServices`，不在本任务范围，没有移植。
- 试用库的偏好前缀按路径原文算。Windows 路径不分大小写，传进来之前要统一写法。

## 与 W1b 合并

**已完成**，见 [W1B-REPORT.md](W1B-REPORT.md#合入-w1c-之后)。下面是当时的做法：`Platform/Models` 是临时的最小一份，两边都进 main 之后：

1. 删掉 `Errand.App/Platform/Models`。
2. 把 `Errand.App.Platform.Models` 全部替换成 `Errand.App.Store`。

我在临时目录里用 W1b 工作区当时（还没提交）的 `Store` 试过，只做这两步就能编过，344 条全过。`GraphEventMappingTests.cs` 里的 `CalendarDayTests` 在 W1b 有自己的测试后可以删。

## 移植对照

| Swift（`apps/macos/Sources/ErrandPlatform/`） | C#（`Errand.App/Platform/`） | 说明 |
|---|---|---|
| `HTTPClient.swift` | `HttpClient.cs` | `URLSessionHTTPClient` → `SystemHttpClient`；`URLRequest` → `HttpRequest` |
| `JiraRestStore.swift` | `JiraRestStore.cs` | |
| `JiraPreferences.swift`、`TeamsPreferences.swift` | 同名 | 库路径前缀的算法在 `PreferenceStore.cs` |
| `GraphAuth.swift` | `GraphAuth.cs` | 回调地址也改成用时才读 |
| `GraphAuthenticator.swift` | `GraphAuthenticator.cs` | 没有移植 `ASWebAuthenticator`（AppKit） |
| `GraphEventMapping.swift`、`TeamsGraphStore.swift`、`QuickAddState.swift` | 同名 | |
| `SecretStore.swift` | `SecretStore.cs` | 没有移植 `KeychainSecretStore` |
| `DiagnosticLog.swift` | `DiagnosticLog.cs` | 整个文件都能移植。「只有本用户能读」在 Windows 上靠数据目录自己的权限 |
| `ErrandStore` 里用到的类型 | `Models/*.cs` | 临时 |

`Whitespace.cs`（Foundation 的空白字符集，含零宽空格）和 `JsonFields.cs`（宽松读 JSON）是 C# 这边多出来的小工具。

## 与 Mac 行为不同的地方

时间、空白、`Retry-After`、状态码这些细节先跑了 Swift 原代码，再按它的输出写期望值。已知的主要不同如下，除了注明的那条，正常的 Jira 和 Graph 响应不会碰到：

| 项 | Mac | Windows |
|---|---|---|
| 服务端没给说明时的错误文字（**会看到**） | `internal server error` | `Internal Server Error` |
| 取消发生在探测规范主机时 | 继续走到搜索，再报「连不上」 | 直接抛取消，不再发搜索 |
| `Retry-After` 是极大的数 | 原样等 | 最多等约 24 天，否则 .NET 的定时器会报错 |
| `Retry-After` 日期写 `UTC`、`+0000`、`PST`（标准只许 `GMT`） | 认得 | 不认，改用指数退避 |
| 会议时区写 `PST`、`GMT+8` | 认得 | 按 UTC |
| 带偏移的不存在日期（2 月 30 日） | 顺延到 3 月 2 日 | 跳过这条 |
| duedate 写成 `2026/12/30` | 认得 | 当没有截止日 |
| JSON 末尾多逗号 | 接受 | 报解析错误 |
| User-Agent | 系统自动带应用名 | 固定 `Errand` |

另外 `GraphToken` 打印时不含 token（C# 的 record 默认会打印每个字段）。

## 测试对照

Swift 11 个文件共 172 条，170 条有对应。没有译的是两条 `testNonMutatingSetWorksThroughALet`，它们测的是 Swift 结构体的写法，C# 没有这个问题。

| Swift | 条数 | C# 用例数 |
|---|---|---|
| `HTTPClientTests` | 14 | 29 |
| `JiraRestStoreTests` | 31 | 61 |
| `JiraPreferencesTests` | 7 | 10 |
| `TeamsPreferencesTests` | 12 | 8 |
| `SecretStoreTests` | 4 | 4 |
| `GraphAuthTests` | 22 | 31 |
| `GraphAuthenticatorTests` | 19 | 24 |
| `TeamsGraphStoreTests` | 24 | 26 |
| `GraphEventMappingTests` | 19 | 44 |
| `QuickAddStateTests` | 17 | 18 |
| `DiagnosticLogTests` | 3 | 3 |
| C# 新增：`LibraryPrefixTests`、`CalendarDayTests` | | 9 |

C# 测试名去掉了 `test` 前缀，`Nil` 改成 `Null`，缩写改成 C# 写法（`URL` → `Url`）。除此之外改名或合并的：

| Swift | C# |
|---|---|
| `testURLSessionClientMapsStatusHeadersAndBody` | `SystemClientMapsStatusHeadersAndBody` |
| Jira 的 `test400ThrowsServerMessage`、`test401ThrowsWithoutRetrying`、`test429BacksOffThenSucceeds` | `BadRequestThrowsServerMessage`、`UnauthorizedThrowsWithoutRetrying`、`TooManyRequestsBacksOffThenSucceeds` |
| Teams 的 `test429BacksOffThenSucceeds` | `TooManyRequestsBacksOffThenSucceeds` |
| `testTokenIsNeverWrittenToDefaults` | `TokenIsNeverWrittenToPreferences` |
| `testKeyIsTeamsEnabled`、`testNoSecretsInDefaults`、`testDoesNotTouchCalendarOrJiraKeys` | `TheSwitchWritesOnlyItsOwnKey` |
| `testClientIDKeyIsTeamsClientID` | `ClientIdDoesNotTouchTheSwitchOrOtherIntegrations` |
| `testSetGetDeleteRoundTrip`、`testProtocolContract` | `SecretStoreTests.Contract` |
| `testChallengeHasNoPadding…`、`testGenerateVerifierLength`、`…UsesUnreservedCharacters`、`testGenerateIsRandom` | `GeneratedPairsAreWellFormedAndRandom` |
| `testNonSuccessWithoutDescriptionFallsBackToErrorCode` | `NonSuccessThrowsWithServerDescription` |
| `testMissingAccessTokenThrowsDecoding`、`testBadJSONThrowsDecoding` | `MissingAccessTokenOrBadJsonThrowsDecoding` |
| `testTokenIsAValueType` | `TokenIsAValueTypeThatDoesNotPrintItsSecrets` |
| `testTheClientIDIsReadWhenItIsUsed` | `TheClientIdAndRedirectUriAreReadWhenTheyAreUsed` |
| `testAccessTokenRefreshesWhenExpiresIsMissing` | `AccessTokenRefreshesWhenExpired` |
| `testLogoutWithoutTokensIsHarmless` | `LogoutClears` |
| `testTokensLiveUnderTeamsServiceAccounts` | `LoginStoresTokens` |
| `testEventsReadsCacheSynchronously` | `FetchPopulatesCacheAndFiresChange` |
| `testMapsPlainDateTime…`、`testMapsIANATimeZoneName`、`testUnknownTimeZoneName…`、`testExplicitOffset…` | `ReadsTimesLikeTheMac` |
| `testOccurrencesKeepTheirOwnIDs` | `EventsParsesValueArrayAndSkipsBadOnes` |
| `testLinkPrefersJoinUrlOverWebLink`、`testLinkFallsBackToWebLink`、`testLinkIsNilForNonHTTPSOrMissing` | `LinkPrefersJoinUrlAndOnlyFollowsHttps` |

HTTP 全部用假的 performer 或假 handler，不出网。测试里的 token 都是 `tok`、`acc` 这样的假值。另外手工用本机的临时服务验证过一次真的 `SystemHttpClient`：请求头、请求体、gzip 解压、429 的头都对。

## 变异

在 `/tmp` 的副本里跑，工作区没有残留。首轮有 3 处没被杀（顶层不是 JSON 对象、取消后仍发搜索、零点出现两次），补强测试后整组重跑，84 处全部被杀。修 Jira 缺陷后，那一行在 Swift 和 C# 两边又各验证了一次：

| 部分 | 处数 | 例子 |
|---|---|---|
| HTTP 与退避 | 11 | 500 也重试、多等一次、等待后不查取消、超时当成取消 |
| 空白、JSON、偏好 | 8 | 不去零宽空格、顶层不是对象也收、符号链接只解一层 |
| Jira | 17 | 重复包退避、token 不前进不停、换站点不失效、0 条不报 401 |
| Graph 登录 | 14 | 不查 state、占位算已配置、清掉旧 refresh token、token 打进日志 |
| 会议映射与 Teams | 20 | 认 Windows 时区名、跟非 https 链接、不合并别的窗口、全天不换时区 |
| 快速添加 | 8 | Opening 时回车无效、没标题也建、保存中能取消 |
| 诊断日志、按天摆放 | 6 | 不轮换、别人可读、零点取第二次 |

## 复现

```sh
cd apps/windows
dotnet test Errand.App.Tests          # 345
../../scripts/csharp-binding-smoke.sh # Errand.Core.Tests 99
../../scripts/unused-l10n-keys.py --check
```
