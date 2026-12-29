# N52：Teams 只读集成的数据层（计划 2 的 Task 1–4）

分支 `w-n52`，基线 main `c3a184b`（N50 已合并，共享的 Keychain/HTTP 基础设施就位）。
**只做数据层**：五个新文件全在 `ErrandPlatform`，五个新测试文件全在 `ErrandPlatformTests`。
**Task 5–7 留给 N53**（TeamsService、CombinedEventsProvider、设置页 tab＋应用接线），
所以这一轮结束时 Teams 还没有接进应用：没有新界面、没有新字符串、没有新图标、没有 L10n 键。

核心一行没改：Rust schema、FFI 契约、`CoreTaskStore`、契约样例零改动。
**既有文件一个字节都没动**：N51 正在改的 UI 模块（`Model.swift`/`ListIcons.swift`/`RowFormat.swift`/
`KeyDispatcher.swift`/`TaskListModel·View·Organize.swift`/`SidebarModel·Views.swift`/`SettingsWindow.swift`/
`ErrandApplication.swift`）、两份 `Localization/*.json`、N50 的 `SecretStore.swift`/`HTTPClient.swift`、
`Package.swift`、core/FFI 全部原样。新测试文件由 SwiftPM 自动收进既有的 `ErrandPlatformTests` 目标。

提交（4 个，一个任务一个）：

| 提交 | 任务 |
|---|---|
| `4adfa57` | Task 1 PKCE＋OAuth authorize URL＋GraphTokenClient |
| `1a0f7a4` | Task 2 GraphAuthenticator（会话／Keychain／静默刷新） |
| `0655322` | Task 3 TeamsPreferences＋Graph 事件映射 |
| `4604229` | Task 4 TeamsGraphStore（calendarView 抓进缓存） |

范围：`4adfa57..4604229`（基线 `c3a184b`）。

## 先查 Things 怎么做的

N52 没有任何 UI：不新建视图、不改行高、不加字符串、不画图标，所以没有要对照 Things 的新界面，
也不需要 AppLookHost 截图（「`swift test` 外观 ≠ Errand.app」这一条对这一轮不适用，因为没有外观）。
`docs/things-reference/README.md` 的判据都是「界面长什么样、手势怎么响应」，这一轮交付的是它下面的数据。
唯一照 Things 的语义决定：功能默认关（`TeamsPreferences.enabled` 默认 false），和日历一样要先在设置里打开。
**N53 画任何 Teams 界面之前必须先看 Things 参照并用 AppLookHost 量**（计划 Task 7 已写明）。

## 各任务交付了什么

### Task 1 — `ErrandPlatform/GraphAuth.swift`

```swift
public enum PKCE {
    public static func generate() -> (verifier: String, challenge: String)   // verifier 64 字符（规范 43…128）
    public static func challenge(for verifier: String) -> String             // BASE64URL(SHA256(verifier))，无 padding
}
public struct OAuthConfig: Sendable {
    public static let defaultScopes = ["openid", "profile", "offline_access", "Calendars.Read"]
    public static let defaultRedirectURI = "msauth.app.errand.dev://auth"
    public let clientID: String, authority: String, redirectURI: String, scopes: [String]
    public init(clientID: String, authority: String = "common",
                redirectURI: String = OAuthConfig.defaultRedirectURI,
                scopes: [String] = OAuthConfig.defaultScopes)
    public var callbackScheme: String        // redirectURI 的 scheme，ASWebAuthenticationSession 要它
    public var scopeValue: String            // 空格分隔
    public var authorizeEndpoint: URL        // https://login.microsoftonline.com/<authority>/oauth2/v2.0/authorize
    public var tokenEndpoint: URL            // …/token
}
public enum GraphAuthURL {
    public static func authorize(config: OAuthConfig, challenge: String, state: String) -> URL
    public static func randomState() -> String                              // 计划外新增：一次性 state
}
public struct GraphToken: Sendable, Equatable {
    public let accessToken: String; public let refreshToken: String?; public let expiresAt: Date
    public init(accessToken: String, refreshToken: String? = nil, expiresAt: Date)
}
public enum GraphTokenError: Error, Equatable { case http(status: Int, message: String); case decoding(String) }
public final class GraphTokenClient: Sendable {
    public init(http: HTTPPerforming, config: OAuthConfig, now: @escaping @Sendable () -> Date = Date.init)
    public func exchange(code: String, verifier: String) async throws -> GraphToken
    public func refresh(_ refreshToken: String) async throws -> GraphToken
}
```

- authorize URL 带 `client_id/response_type=code/redirect_uri/response_mode=query/scope/state/code_challenge/code_challenge_method=S256`。
- token 端点是 **form-encoded POST**（不是 JSON），只留 unreserved 字符做百分号转义——code 里的 `&`/`=` 不转义会把表单截断。
  public client **不带 client_secret**。
- `expiresAt = now() + expires_in`；没给 `expires_in` 按 3600 算（宁可早刷新，也不要拿过期 token 去请求）。
- 非 2xx → `GraphTokenError.http(status, error_description ?? error ?? 状态码标准说明)`；
  JSON 解不动或没有 `access_token` → `.decoding`。**400 不重试**（token 端点没有退避包装）。
- 与计划的签名差别：`GraphTokenClient` 标了 `Sendable`、`now` 标了 `@Sendable`（Swift 6 严格并发：
  它要跨隔离域传给 `@MainActor` 的 `GraphAuthenticator`，和 N50 给 `RetryingHTTPClient.wait` 标 `@Sendable` 同一个理由）。
  计划里的调用写法原样可用。`GraphTokenError` 是计划没命名的错误类型（计划只说「非 2xx throw」）。

### Task 2 — `ErrandPlatform/GraphAuthenticator.swift`

```swift
@MainActor public protocol WebAuthenticating: AnyObject {
    func authenticate(url: URL, callbackScheme: String) async throws -> URL
}
public enum GraphAuthError: Error, Equatable {
    case cancelled; case callbackError(String); case tokenExchange(String); case noRefreshToken
}
@MainActor public final class ASWebAuthenticator: NSObject, WebAuthenticating, ASWebAuthenticationPresentationContextProviding {
    public init(anchor: @escaping () -> ASPresentationAnchor = { NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor() })
    public func authenticate(url: URL, callbackScheme: String) async throws -> URL
}
@MainActor public final class GraphAuthenticator {
    public static let secretService = "teams"
    public static let accessAccount = "access"
    public static let refreshAccount = "refresh"
    public static let expiresAccount = "expires"
    public init(tokenClient: GraphTokenClient, web: WebAuthenticating, secrets: SecretStore,
                config: OAuthConfig, now: @escaping () -> Date = Date.init)
    public func login() async throws
    public func accessToken() async throws -> String
    public func logout()
    public var isLoggedIn: Bool { get }
}
```

- `login()`：PKCE＋随机 state → authorize URL → `web.authenticate` → 校验回调（先看 `error`，再校验 `state`，再取 `code`）
  → `tokenClient.exchange` → 存 Keychain。**state 不匹配就不拿 code 去换 token**。
- `accessToken()`：未过期直接返回缓存；过期且有 refresh_token → 静默 `refresh` → 存新 token → 返回；
  没有 refresh_token → `.noRefreshToken`。**刷新失败原样抛错，不清掉已有 token、不开浏览器**（F3 的下半截）。
- 刷新响应没带新的 `refresh_token` 时**留着旧的**（清掉会让下一次过期只能重新弹浏览器）。
- `isLoggedIn`＝有 access token 且（未过期 或 有 refresh_token）。**刷新失败后仍是 true**：凭证还在，
  设置页据此给「重新登录」，列表继续显示上次缓存。N53 判断「要不要显示数据」用 `access`/`status`，不要用它当「token 一定有效」。
- token 只进 Keychain：service `"teams"`，account `"access"`/`"refresh"`/`"expires"`（expires 存 `timeIntervalSince1970` 的字符串）。
  **没有 UserDefaults、没有核心 settings 表**。
- `ASWebAuthenticator`：`prefersEphemeralWebBrowserSession = false`（私密会话读不到浏览器里已有的 Microsoft 登录状态，
  公司账号每次都要重输密码）；`presentationContextProvider` 用自己，anchor 由调用方注入（N53 传设置窗口）；
  用户关窗 → `ASWebAuthenticationSessionError.canceledLogin` → `.cancelled`；其他错误 → `.callbackError`。
  续体用一次性闸门保护（`start()` 失败和 completion 理论上都可能发生，不能 resume 两次）。
- 与计划的签名差别：`WebAuthenticating` 标了 `@MainActor`（计划没标）——`ASWebAuthenticationSession` 必须在主线程
  创建/启动，还要一个窗口做 anchor；不标的话真实实现只能靠 `MainActor.assumeIsolated` 硬闯。
  假的 web 实现照样简单（测试类本身是 `@MainActor`）。
- **真实浏览器会话与真 Keychain 不在单测里跑**（没签名的测试进程会弹授权框或直接失败）：单测用假 web＋`InMemorySecretStore`。

### Task 3 — `ErrandPlatform/TeamsPreferences.swift` ＋ `ErrandPlatform/GraphEventMapping.swift`

```swift
public struct TeamsPreferences {
    public init(defaults: UserDefaults = .standard, library: URL? = nil)
    public var enabled: Bool { get nonmutating set }      // 默认 false，键 teams.enabled，试用库 SHA256 前缀
}
public enum GraphCalendar {
    public static let id = "teams"
    public static let title = "Teams"
    public static let color = CalendarColor(red: 0.38, green: 0.40, blue: 0.78)
}
public enum GraphEventMapping {
    public static func event(from json: [String: Any]) -> CalendarEvent?
    public static func events(from json: [String: Any]) -> [CalendarEvent]     // 解析 value[]
    public static func link(from json: [String: Any]) -> URL?                  // 计划外新增，见下
    public static func links(from json: [String: Any]) -> [String: URL]        // event id → 链接
}
```

- `TeamsPreferences` 逐字照 `CalendarPreferences`/`JiraPreferences`：`UserDefaults.standard` ＋ 试用库
  （`ERRAND_DATA_DIR`）按库路径算的 SHA256 前缀（12 字节 → 24 hex，`lib-<digest>/`），`nonmutating set`，
  不另建 UserDefaults 套件（N40）。**这里没有 token**。
- 映射：`id` 用 Graph 的 event id（重复会议每次出现各不相同，不按 seriesMaster 合并）、`title`←`subject`、
  `calendarID="teams"`、`calendarTitle="Teams"`、color Teams 紫、`isAllDay`←`isAllDay`、
  `isDeclined`←`responseStatus.response == "declined"`、`isCancelled`←`isCancelled`。
  **已拒绝/已取消只打标**，隐藏是 `CalendarDay.events` 的事（和 Apple 日历同一条规则）。
- 时间：Graph 的 `start/end` 是**无偏移**的 `dateTime` ＋独立 `timeZone`。数据源总带
  `Prefer: outlook.timezone="UTC"`，所以正常是 `"UTC"`；这里仍兼容 IANA 名（`Asia/Shanghai`）和
  `dateTime` 自带偏移（`Z`/`±HH:mm`，此时以偏移为准）。**认不出的名字（Windows 名如 "China Standard Time"）按 UTC 算**
  ——建造者决定：优先请求 UTC，不维护 Windows→IANA 表；宁可这样也不要整条会议丢掉。
  秒的小数部分直接去掉（Graph 常回 `.0000000`，`DateFormatter` 对 7 位小数不可靠）。
- 缺 `id`/`subject`/`start`、`start` 不是字典、时间解析不出来 → `nil`（跳过，不崩）；缺 `end` 用 `start` 兜底。
- **计划外新增 `link`/`links`**：`CalendarEvent` 没有 URL 字段，而这一轮不许改 `ErrandStore` 的既有契约，
  所以「点开跳 Teams」的链接单独给出，由 `TeamsGraphStore` 按 event id 存（`joinURL(for:)`）。
  没有它 N53 的 `TeamsService.open` 无从路由。优先 `onlineMeeting.joinUrl`，退回 `webLink`；
  **只跟 https**，别的 scheme 一律不跟（免得点了行去启动别的东西）。

### Task 4 — `ErrandPlatform/TeamsGraphStore.swift`

```swift
public enum TeamsGraphError: Error, Equatable {
    case http(status: Int, message: String); case decoding(String)
    public var userMessage: String        // 401/403→重新登录；429→限流；其余带状态码＋服务端消息
}
@MainActor public final class TeamsGraphStore: CalendarEventStore {
    public init(http: HTTPPerforming, auth: GraphAuthenticator, zone: TimeZone = .current, eventLimit: Int = 1000)
    public var access: CalendarAccess                  // isLoggedIn → .granted，否则 .notDetermined
    public func requestAccess() async -> CalendarAccess // 调 auth.login()；取消不抛错。**N53 不自动调它（F2）**
    public func calendars() -> [CalendarInfo]           // [teams / Teams / 紫 / "Microsoft Teams"]
    public func events(from: Date, to: Date) -> [CalendarEvent]   // 同步读缓存，start < to && end > from
    public func onChange(_ handler: @escaping () -> Void)
    public func fetch(from: Date, to: Date) async throws
    public func joinURL(for eventID: String) -> URL?    // 计划外新增：N53 的 open 路由用
}
```

- `fetch`：`auth.accessToken()` → `GET https://graph.microsoft.com/v1.0/me/calendarView?startDateTime=…&endDateTime=…&$top=…`，
  头 `Authorization: Bearer <token>`、`Prefer: outlook.timezone="UTC"`、`Accept: application/json`。
  时间戳是 UTC 的 ISO8601（`2026-12-29T00:00:00Z`）。**用 calendarView（展开实例），不用 `/me/events`**。
- `$top = min(1000, eventLimit)`（Graph 单页上限 1000）；`@odata.nextLink` 翻页，四种情况停：
  累计 ≥ `eventLimit`、没有 nextLink、这一页是空的、服务器把同一个链接又给回来。**全部翻完才 fire 一次 `onChange`**。
- **失败原样抛，缓存一个字节不动、也不 fire onChange**（F3 的上半截由这里保证，状态文案由 N53 的服务给）。
  401 → `TeamsGraphError.http(401, Graph 的 error.message)`；400/401/500 不重试，429 走 N50 的 `RetryingHTTPClient`。
- **调用方已经包过退避就不再包**（`http is RetryingHTTPClient` 判断），否则两层会把尝试次数乘起来。
  N53 按计划传 `RetryingHTTPClient(inner: URLSessionHTTPClient())` 是安全的。
- **缓存按范围合并**（计划只说「映射进缓存」）：只替换这次抓的 `[from, to)`，别的天留着，同一个 id 以新数据为准。
  这样 N53 的 F1（跳到窗口外的日期→按需补抓）不会把已抓的窗口清掉；重抓同一窗口时消失的会议会真的消失。
- **全天会议按用户时区重新锚定**（建造者决定，`zone` 参数的用处）：Graph 按我们请求的 UTC 回午夜，
  那是「日历上的那一天」；换算成用户时区那一天的午夜，否则在 +08 这样的时区里一条全天会议会跨进两天。
  有时刻的会议不动（绝对时刻本来就对）。
- `access` 没登录是 `.notDetermined`（不是 `.denied`：用户还没决定过）。`calendars()` 恒给一个虚拟日历（照计划）。
- 与计划的签名差别：多一个带默认值的 `eventLimit`（计划只说「翻页到上限（如 1000 条）」，
  写成常量就没法用少量数据钉住上限行为）；多 `joinURL(for:)` 与 `TeamsGraphError`（计划没命名错误类型）。

## Review Focus：每条钉在哪、revert-check 看到了什么

计划要求 1–3 每条都要有测试钉住（4/5 是 N53 的）。做法都是：改坏一处 → 跑 → 看红 → 原样恢复 → 再看绿。

| # | 风险 | 测试 | 改坏什么 → 看到什么红 |
|---|---|---|---|
| 1 | access token 过期 | `GraphAuthenticatorTests.testAccessTokenRefreshesWhenExpired`、`testAccessTokenReturnsCachedWhenValid`、`testAccessTokenRefreshesWhenExpiresIsMissing`、`testRefreshFailureThrowsAndKeepsTokens`、`testRefreshKeepsOldRefreshTokenWhenResponseOmitsIt`、`testExpiredWithoutRefreshTokenThrowsNoRefreshToken` | ① 刷新失败的 catch 里加 `logout()` → `testRefreshFailureThrowsAndKeepsTokens` 三条断言红（access/refresh 被清、isLoggedIn 变 false）；② 去掉过期判断（有 access 就返回）→ 11 条断言红，`testAccessTokenRefreshesWhenExpired` 拿到的是 "old" 而不是 "fresh"，`grant_type` 也不是 refresh_token |
| 2 | OAuth 取消／回调带 error | `GraphAuthenticatorTests.testUserCancelThrowsCancelled`、`testCallbackErrorThrows`、`testLoginStateMismatchThrows`、`testCallbackWithoutCodeThrows`、`testLoginExchangeFailureStoresNothing` | ① 把 `GraphAuthError.cancelled` 吞掉（catch 后 return）→ `testUserCancelThrowsCancelled` 红「用户取消应该抛 cancelled」；② 删掉回调 `error` 分支 → `testCallbackErrorThrows` 红（文案里没有 `access_denied`）；③ state 校验改成恒真 → `testLoginStateMismatchThrows` 四条红，其中包括「state 不对不该拿 code 去换 token」（`callCount 1 ≠ 0`） |
| 3 | declined/cancelled＋时区/全天 | `GraphEventMappingTests.testDeclinedFlag`、`testCancelledFlag`、`testDeclinedAndCancelledAreHiddenByCalendarDay`、`testMapsTimedEventWithTimeZone`、`testMapsIANATimeZoneName`、`testMapsAllDay`、`testExplicitOffsetInDateTimeWins`、`testUnknownTimeZoneNameFallsBackToUTC`；`TeamsGraphStoreTests.testAllDayEventIsAnchoredToTheUserZone`、`testTimedEventIsNotReAnchored`、`testDeclinedAndCancelledAreOnlyFlaggedNotDropped` | ① `isDeclined` 写死 false → `testDeclinedFlag` ＋ 隐藏那条红；② `isCancelled` 写死 false → `testCancelledFlag` ＋ 隐藏那条红；③ 忽略 `timeZone` 字段（一律 UTC）→ `testMapsIANATimeZoneName` 红（10:00 而不是 02:00Z）；④ `isAllDay` 写死 false → `testMapsAllDay` 红；⑤ 数据源不做全天锚定 → `testAllDayEventIsAnchoredToTheUserZone` 三条红（会议跨进了 12-30） |

另外几个 revert-check（不是 Review Focus，但同样钉住了硬约束）：

- `PKCE.base64url` 保留 `=` padding → `testChallengeIsBase64URLSHA256`（RFC7636 附录 B 向量）＋
  `testChallengeHasNoPaddingOrURLUnsafeCharacters` 共 129 条断言红。
- 表单转义换成 `.urlQueryAllowed`（放过 `&`/`=`）→ `testFormEncodingEscapesSpecialCharacters` 红：
  code 从 `"a&b=c+d e"` 被截成 `"a"`。
- `TeamsPreferences.enabled` 默认改 true → 默认关＋库隔离三条红；库前缀改成空 → 试用库隔离两条红。
- `fetch` 出错时清缓存 → `testFetchUnauthorizedThrows` 红（`[] ≠ ["a"]`，「抛错不清缓存」）。
- 去掉翻页上限判断 → `testStopsAtEventLimit` 红（3 次请求而不是 2 次）；去掉「同一个 nextLink 不重复」→
  `testStopsWhenNextLinkRepeats` 红（4 次而不是 2 次）。
- 无条件再包一层 `RetryingHTTPClient` → `testDoesNotDoubleWrapRetryingClient` 红（3 次而不是 2 次，且没抛错）。
- 缓存整块替换而不是按范围合并 → `testRefetchKeepsOtherWindowsAndReplacesItsOwn` 红（补抓别的窗口把这天清了）。
- `Prefer` 头名写错 → `testFetchSendsCalendarViewWithBearerAndUTCPrefer` 红。

每次 revert-check 之后都原样恢复并重新跑绿，恢复后的绿在下面「验证」里。工作区干净，没留下被改坏的源码。

## 测试清单（新增 88 个用例）

| 文件 | 用例数 | 覆盖 |
|---|---|---|
| `Tests/ErrandPlatformTests/GraphAuthTests.swift` | 20 | RFC7636 S256 向量、base64url 无 padding/URL 安全字符、verifier 长度与字符集、随机性、默认 authority/scope、callbackScheme、authorize URL 全参数、authority 可变、exchange/refresh 解析与表单形状（无 client_secret）、特殊字符转义、expires_in 缺省、400/500 服务端消息、坏 JSON、缺 access_token、值语义 |
| `Tests/ErrandPlatformTests/GraphAuthenticatorTests.swift` | 18 | 登录存 token、challenge 与换取时的 verifier 对得上、state 每次不同、state 不匹配、用户取消、回调 error、回调无 code、换取失败不存、有效期内不刷新、过期静默刷新、缺 expires 也刷新、刷新失败保留 token 不开浏览器、旧 refresh_token 保留、无 refresh → noRefreshToken、无 token、logout、logout 幂等、Keychain 位置（teams/access·refresh·expires，不写 jira） |
| `Tests/ErrandPlatformTests/GraphEventMappingTests.swift` | 19 | UTC/IANA/自带偏移/未知时区名、无小数秒、全天、缺 end、declined/cancelled 打标、CalendarDay 隐藏、坏数据五种跳过、value[] 解析、空/非法 value、occurrence id 不合并、joinUrl 优先/webLink 回退/非 https 不跟、links 表、GraphCalendar 常量 |
| `Tests/ErrandPlatformTests/TeamsPreferencesTests.swift` | 7 | 默认关、往返、nonmutating set、试用库前缀隔离、键名 teams.enabled、偏好里没有秘密、不碰 calendar/jira 的键 |
| `Tests/ErrandPlatformTests/TeamsGraphStoreTests.swift` | 24 | 抓进缓存＋fire onChange、同步读缓存不发请求、按范围过滤、请求形状（calendarView/Bearer/Prefer UTC/UTC 时间戳/$top）、$top ≤ 1000、nextLink 翻页（带 token、只通知一次）、上限即停、重复链接即停、空页即停、access 随登录、requestAccess 调 login 且取消不崩、calendars 是 Teams、未登录不发请求不弹浏览器、401 抛错保留缓存不通知、坏 JSON、429 退避后成功、不重复包退避、userMessage 文案、按范围合并缓存、同 id 就地更新、全天锚定到用户时区、有时刻的不动、joinURL、declined/cancelled 只打标 |

## 给 N53 的接口约定（照抄即可）

构造链（计划 Task 7 的工厂，`clientID` 由用户的 Entra 注册提供，建造期占位＋可注入）：

```swift
let config = OAuthConfig(clientID: injectedClientID)          // authority 默认 common，scopes 默认含 offline_access/Calendars.Read
let http = RetryingHTTPClient(inner: URLSessionHTTPClient())
let auth = GraphAuthenticator(
    tokenClient: GraphTokenClient(http: http, config: config),
    web: ASWebAuthenticator(anchor: { settingsWindow }),       // anchor 传设置窗口
    secrets: KeychainSecretStore(), config: config)
let store = TeamsGraphStore(http: http, auth: auth, zone: .current)   // 不会重复包退避
let service = TeamsService(store: store, auth: auth, preferences: TeamsPreferences(library: lib))
```

- **F2**：`store.requestAccess()` 存在，但 `TeamsService` **不要自动调它**（`setEnabled`/`dayListOpened` 都不许）。
  登录只走设置页按钮 → `auth.login()`（或 `store.requestAccess()`）。取消是 `GraphAuthError.cancelled`，不是崩溃。
- **F3**：`store.fetch` 失败**抛错且不清缓存**；服务负责「保留上次缓存＋`status = .error(...)`」。
  `TeamsGraphError.userMessage` / `GraphAuthError` 分支给可显示文案；`.http(401/403)` 那一支是「重新登录」。
  `GraphAuthError.noRefreshToken` 也是「需要重新登录」，不是「加载失败」。
- **F1**：`store.fetch(from:to:)` 按范围合并缓存，所以按需补抓窗口外的日期不会清掉已抓的窗口；
  抓完 store 会 fire `onChange`，服务据此 invalidate＋通知订阅者。防重入（`fetchedDays`/`inFlight`）仍是服务的事。
- **点开路由**：`store.joinURL(for: event.id)`（Teams joinUrl，没有就 Outlook webLink，只 https）。
  `CalendarEvent` 没有 URL 字段，别去改 `ErrandStore`。
- **状态**：`store.access`（登录→`.granted`，否则 `.notDetermined`）；`auth.isLoggedIn` 只表示「有凭证可试」，
  刷新失败后仍是 true（这是有意的：让设置页给「重新登录」而不是从零开始）。
- **日历身份**：`GraphCalendar.id/title/color`；`store.calendars()` 给 `sourceTitle = "Microsoft Teams"`。
  合并排序/过滤仍走 `CalendarDay.events`（declined/cancelled 已在映射里打标）。
- **本地化留给 N53**：这一轮没有加任何 L10n 键（没有界面用它们，加了会被 `scripts/unused-l10n-keys.py` 判成死键）。
  `TeamsGraphError.userMessage` 目前是中文兜底文案（`ErrandPlatform` 够不到 `ErrandCommands` 的 L10n），
  N53 的设置页应当按分支接 `en`/`zh-Hans` 两份字符串，服务端消息仍原样透传。
- **redirect scheme 注册**：`msauth.app.errand.dev://auth` 要进 app 的 `Info.plist` `CFBundleURLTypes`
  （`scripts/build-errand-app.sh`），否则 `ASWebAuthenticationSession` 收不到回调。这一轮没改脚本（既有文件不动）。

## 验证

全部命令都实际跑过，结果如下（两次全套 Swift 测试都绿）。

| 命令 | 结果 |
|---|---|
| `cd core && cargo test --no-fail-fast` | **753 passed / 0 failed**（63 个测试二进制），核心零改动 |
| `cargo clippy --all-targets -- -D warnings` | 干净，无警告 |
| `cargo fmt --check` | 干净，无输出 |
| `scripts/swift-test.sh`（第 1 次） | **1790 tests, 0 failures, 82 skipped**（最长的那个目标 202.7s） |
| `scripts/swift-test.sh`（第 2 次） | **1790 tests, 0 failures, 67 skipped**（最长的那个目标 236.5s） |
| `scripts/csharp-binding-smoke.sh` | **58 passed / 58**，契约样例零改动 |
| `scripts/app-smoke.sh` | `app smoke: ok`（签名校验、写入/复跑、后台启动、第二实例交接、并排两个库、重启恢复窗口） |

新增的 88 个用例在两次全套里都跑到了：`GraphAuthTests` 20、`GraphAuthenticatorTests` 18、
`GraphEventMappingTests` 19、`TeamsPreferencesTests` 7、`TeamsGraphStoreTests` 24。
（1790 = N50 的 1702 ＋ 这一轮的 88。）

### 跳过的用例（按名字）

**第 2 次（干净的一轮）跳过 67 个**：65 个是 `*ShotProbe` 截图探针，只有设了对应环境变量才跑
（`ERRAND_ALLPROJECTS_SHOTS`、`ERRAND_ANCHOR_SHOTS`、`ERRAND_BADGE_SHOTS`、`ERRAND_APPINTENTS_SHOTS` 等），
本来就不在常规轮次里；另外两个是 `ErrandAppTests.DisplayGuardTests.testTheSkipCarriesTheReason`
（**反过来**的守卫：只有显示器不可用时才检查，这次显示器一直醒着所以跳过）和
`ErrandAppTests.JumpStartScreenshot.testCaptureLightAndDark`（要 `ERRAND_SCREENSHOT_DIR`）。
**没有任何等行高/动画的用例被跳过。**

**第 1 次跳过 82 个**：同样的 65 个截图探针 ＋ `JumpStartScreenshot`，另外 **16 个量显示器的用例被
DisplayGuard 跳过**——跑到它们的时候屏幕不可用（锁屏或熄屏）。按名字：

- `ErrandAppTests.CardLayoutTests.testACardWithTagsIsAsTallAsItsRowAndShowsThePills`
- `ErrandAppTests.CardLayoutTests.testAnExpandedCardIsExactlyAsTallAsItsRow`
- `ErrandAppTests.CardLayoutTests.testExpandCollapseAndExpandAgainKeepCellsTheSizeOfTheirRows`
- `ErrandAppTests.CardLayoutTests.testTheCardsTitleNotesAndChecklistAreInsideTheVisibleRow`
- `ErrandAppTests.CardLayoutTests.testWhileEditingTagsInTheCardTheCellStaysAsTallAsItsRow`
- `ErrandAppTests.GetInfoTests.testTheKeysReachTheDialog`
- `ErrandListTests.CardTagFieldTests.testTheTagIconTurnsIntoAnInlineFieldWithADropdownInsteadOfAPopover`
- `ErrandListTests.ChecklistInteractionTests.testADoneItemIsGreyWithoutStrikethroughAndAnOpenItemUsesTheTextColour`
- `ErrandListTests.ChecklistInteractionTests.testAMouseDownAnywhereInTheChecklistGoesToTheChecklistNotTheTable`
- `ErrandListTests.ChecklistInteractionTests.testDraggingOverAnItemsTextDoesNotStartARowDrag`
- `ErrandListTests.ChecklistInteractionTests.testDraggingTheHandleReordersTheChecklistAndNeverStartsARowDrag`
- `ErrandListTests.ChecklistInteractionTests.testEditingADoneItemKeepsItGreyWhileEditingAfterLeavingAfterUndoAndAfterReopening`
- `ErrandListTests.ChecklistInteractionTests.testEscapeDuringARealDragPutsTheItemBackWithoutACommand`
- `ErrandListTests.ChecklistInteractionTests.testTheTableRefusesARowDragThatStartsInsideTheChecklist`
- `ErrandListTests.ChecklistInteractionTests.testTickingAnItemWhileEditingItTurnsTheEditorGreyAndUntickingTurnsItBack`
- `ErrandPlatformTests.QuickEntryLayoutTests.testPressingTheStripTracksUntilTheMouseIsReleased`

原因与对策：`caffeinate -u -t 1` 每 10 秒一次不够密（`-u` 的断言只维持 1 秒，中间有 9 秒空档，
屏幕仍可能睡过去）。第 2 次把循环收紧成**每 5 秒 `caffeinate -u -t 2`**（断言互相重叠，不留空档），
上面 16 个用例全部真跑并通过（`CardLayoutTests`/`ChecklistInteractionTests`/`CardTagFieldTests`/
`QuickEntryLayoutTests`/`GetInfoTests` 在第 2 次里共 60 条 passed，0 skipped）。
`caffeinate -d` 无效这条照办，没有用它。

### 真实 Keychain / 浏览器路径

这一轮没接线，`app-smoke.sh` 跑的构建里根本不会碰 Teams，所以「真实路径由冒烟验证」这一轮实际上验不到。
照 N50 的做法另跑了一个**临时探针**（`N52ProbeTests`，跑完即删，**没有提交**）：

- 用独立 service 名 `errand-n52-probe` 走 `KeychainSecretStore`：add → get → 再 set
  （`errSecDuplicateItem` → `SecItemUpdate`）→ get → 三个 account（access/refresh/expires）→ delete →
  get 为 nil → 再 delete（`errSecItemNotFound` 当成功）。
- 构造 `ASWebAuthenticator`（注入 anchor）＋`GraphAuthenticator`（内存秘密）＋ authorize URL，
  **不 `start()`**：不弹浏览器、不抢前台。

结果 **2 tests, 0 failures, 0.122s**，没有弹任何钥匙串授权框；`defer` 里的 delete 把探针项删干净了
（跑完 `security find-generic-password -s errand-n52-probe` 回「item could not be found」），
用户钥匙串里不留东西，也没碰任何真实项（连 service `"teams"` 都没读）。

**真实的 Microsoft 登录端到端**（系统浏览器 → 授权 → 回调 → 真 token）依赖用户的 Entra `client_id`
和一次真人登录，这一轮没有接线也没有 client_id，做不到；留给 N53 接线后的 trial。

## 没做的（明确留给 N53）

Task 5 `TeamsService`（F1 窗口外按需抓、F2 不自动登录、F3 状态文案、DayClock 轮询）、
Task 6 `CombinedEventsProvider`（Apple＋Teams 合并排序、点击路由、订阅 fan-in）、
Task 7 设置页 Teams tab＋应用接线＋Look 测试。**因此 Teams 现在还进不了应用**：
`ErrandApplication` 里没有 teams 属性，设置页没有 tab，列表的事件块只有 Apple 日历。
Review Focus 4（窗口外日期页）和 5（composite 路由/排序）是 N53 的，不在这一轮。

真实端到端（`ASWebAuthenticationSession` 弹系统浏览器 → Microsoft 登录 → 真 Keychain）依赖用户的 Entra
`client_id` 与一次真人登录；这一轮没有接线，试用运行也碰不到 Teams，所以那条路径**留给 N53 接线后的 trial**。
