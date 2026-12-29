# Teams 只读集成 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. 本仓库的实际执行方式是 Orca 协调者派 worker（用户既定方法）。**依赖计划一**（`2026-12-29-jira-integration.md`）的 `SecretStore`/`HTTPPerforming`/`RetryingHTTPClient`/`URLSessionHTTPClient`，须先合并计划一。

**Goal:** 把 Teams 会议（Microsoft Graph `/me/calendarView`）映射成 `CalendarEvent`，与 Apple 日历在同一个事件块里合并显示（今天/upcoming/明天/任意日期页），只读、点开跳 Teams。

**Architecture:** 照搬 N45 日历模式，全在应用层。Teams 会议复用现有 `CalendarEvent`/`CalendarEventStore`/`CalendarEventsProviding`/事件行；新增一个 `CombinedEventsProvider` 把 Apple CalendarService 与 TeamsService 合并，`TaskListView.calendar` 接 composite（仍只接一个 provider）。OAuth2 auth code＋PKCE(S256)，authority＝common，token 存 Keychain。核心/FFI 不改。

**Tech Stack:** Swift / AppKit；URLSession（计划一）；Security/SecItem（计划一）；AuthenticationServices（`ASWebAuthenticationSession`）；CryptoKit（PKCE SHA256）；XCTest＋AppLookHost。

**Spec:** `docs/superpowers/specs/2026-12-29-jira-teams-integration-design.md`

## Global Constraints

- 核心 schema、FFI 契约、CoreTaskStore 不改；外部数据只在应用层；不入库/不同步/不算角标/不进小组件。
- Graph API：`GET /me/calendarView?startDateTime&endDateTime`（展开实例，**不**用 `/me/events`）；ISO8601，`Prefer: outlook.timezone` 指定返回时区；分页 `@odata.nextLink`；`$top`≤1000；delegated scope **`Calendars.Read`**（**不**需要 OnlineMeetings.Read）；过滤 `responseStatus/response ne 'declined'`＋`isCancelled eq false`；event 字段 `subject/start{dateTime,timeZone}/end/isAllDay/isCancelled/responseStatus.response/onlineMeeting.joinUrl/webLink`。限流 429 退避（计划一 RetryingHTTPClient）。
- OAuth：auth code＋PKCE(S256)，public client 无 secret；**authority＝`common`**（用户选定：组织＋个人账号都能登）；token 端点 `login.microsoftonline.com/common/oauth2/v2.0/token`；scope `openid profile offline_access Calendars.Read`（`offline_access` 才发 refresh_token）；redirect 自定义 scheme `msauth.<bundle-id>://auth` 或 `http://localhost`；手动 PKCE＋`ASWebAuthenticationSession`（比 MSAL 轻）。
- 秘密（access/refresh token）存 Keychain（计划一 SecretStore），非秘密偏好（enabled）照 CalendarPreferences。
- 协调者拍板：**F1** 显示范围＝与日历完全一致（今天/upcoming/明天/任意 `.day` 页含过去）；默认抓 today-1…today+8 滚动窗口，窗口外按需补抓再刷新。**F2** 登录**只**由设置页按钮显式触发，`setEnabled`/`dayListOpened` **不**自动弹 OAuth（对 CalendarService 自动 requestIfNeeded 的有意偏离）；未登录/过期→列表空态＋设置页报错给「重新登录」。**F3** 出错保留上次缓存＋设置页报错，仅无缓存才空态。
- 已取消/已拒绝会议隐藏（照日历 `CalendarDay.events` 过滤）。
- 刷新：复用 DayClock，默认 **5 分钟**轮询，`.wake`/`.timeZoneChanged` 强制；手动＋设置改动＋打开列表刷新。
- Strings zh-Hans＋en；UI 走 AppLookHost；先看 Things。测试先行＋revert-check；cargo --no-fail-fast/clippy/fmt；swift-test 两次（熄屏每 10s `caffeinate -u`）；csharp-smoke；app-smoke。不 push/不 merge；不碰用户数据；trial 仅 ERRAND_DATA_DIR；curl；删死代码；中文报告。

## Review Focus

1. **access token 过期**：用 refresh_token 静默刷新；刷新也失败→保留缓存＋设置页报错＋显式「重新登录」，**不**自动弹浏览器（F2/F3）。→ Task 2/5 测试。
2. **OAuth 用户取消 / 回调带 error**：优雅返回，status＝needsLogin，不崩溃、不死循环。→ Task 2 测试。
3. **declined/cancelled 隐藏＋时区/全天映射**：Graph `start.timeZone` 正确解析；已拒绝/已取消不显示；全天/跨天排序照日历。→ Task 3 测试。
4. **窗口外日期页**：Jump Start 跳到 today+8 之外或过去→按需 fetch 该范围→订阅刷新（F1），不是一直空。→ Task 5 测试。
5. **composite 点击路由＋合并排序**：点 Teams 会议跳 joinUrl、点 Apple 事件跳日历；合并后排序照 `CalendarDay.events`。→ Task 6 测试。

---

### Task 1: PKCE＋OAuth URL＋GraphTokenClient（纯逻辑/HTTP）

**Files:**
- Create: `apps/macos/Sources/ErrandPlatform/GraphAuth.swift`
- Test: `apps/macos/Tests/ErrandPlatformTests/GraphAuthTests.swift`

**Interfaces:**
- Consumes: `HTTPPerforming`（计划一 Task 2）
- Produces:
  - `public enum PKCE { public static func generate() -> (verifier: String, challenge: String); public static func challenge(for verifier: String) -> String }`（verifier 43-128 随机字符；challenge＝BASE64URL(SHA256(verifier))，无 padding）
  - `public struct OAuthConfig: Sendable { public let clientID: String; public let authority: String; public let redirectURI: String; public let scopes: [String] }`（默认 authority "common"，scopes `["openid","profile","offline_access","Calendars.Read"]`）
  - `public enum GraphAuthURL { public static func authorize(config: OAuthConfig, challenge: String, state: String) -> URL }`
  - `public struct GraphToken: Sendable, Equatable { public let accessToken: String; public let refreshToken: String?; public let expiresAt: Date }`
  - `public final class GraphTokenClient { public init(http: HTTPPerforming, config: OAuthConfig, now: @escaping () -> Date = Date.init); public func exchange(code: String, verifier: String) async throws -> GraphToken; public func refresh(_ refreshToken: String) async throws -> GraphToken }`

- [ ] **Step 1: 写失败测试**

```swift
func testChallengeIsBase64URLSHA256() {
    // 已知 verifier → 已知 SHA256 base64url（无 '=' padding，'+'→'-'，'/'→'_'）
    XCTAssertEqual(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
                   "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")   // RFC7636 附录 B 向量
}
func testGenerateVerifierLength() { let p = PKCE.generate(); XCTAssertTrue((43...128).contains(p.verifier.count)); XCTAssertEqual(p.challenge, PKCE.challenge(for: p.verifier)) }
func testAuthorizeURLHasPKCEAndScope() {
    let u = GraphAuthURL.authorize(config: cfg, challenge: "chal", state: "st")
    // host login.microsoftonline.com, path /common/oauth2/v2.0/authorize, query 含 code_challenge=chal&code_challenge_method=S256&state=st&scope=…Calendars.Read…&response_type=code
}
func testExchangeParsesToken() async throws { /* fake http 回 access_token/refresh_token/expires_in → GraphToken.expiresAt ≈ now+expires_in */ }
func testRefreshSendsRefreshGrant() async throws { /* 断言请求体 grant_type=refresh_token&refresh_token=… */ }
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cd apps/macos && swift test --filter GraphAuthTests`
Expected: FAIL

- [ ] **Step 3: 实现**

PKCE 用 `SecRandomCopyBytes` 或 `SystemRandomNumberGenerator` 生成 verifier；`CryptoKit.SHA256`＋base64url。authorize URL 用 `URLComponents`＋queryItems。token client POST form-encoded（`application/x-www-form-urlencoded`）到 token 端点；解码 `access_token/refresh_token/expires_in`；`expiresAt = now() + expires_in`。非 2xx throw（含 server error description）。

- [ ] **Step 4: 跑测试确认通过**

Run: `cd apps/macos && swift test --filter GraphAuthTests`
Expected: PASS

- [ ] **Step 5: 提交**

```bash
git add apps/macos/Sources/ErrandPlatform/GraphAuth.swift apps/macos/Tests/ErrandPlatformTests/GraphAuthTests.swift
git commit -m "N51: PKCE + OAuth authorize URL + Graph token exchange/refresh client"
```

---

### Task 2: GraphAuthenticator（会话/持久化/刷新）

**Files:**
- Create: `apps/macos/Sources/ErrandPlatform/GraphAuthenticator.swift`
- Test: `apps/macos/Tests/ErrandPlatformTests/GraphAuthenticatorTests.swift`

**Interfaces:**
- Consumes: `PKCE`/`OAuthConfig`/`GraphAuthURL`/`GraphToken`/`GraphTokenClient`（Task 1）、`SecretStore`（计划一 Task 1）
- Produces:
  - `public protocol WebAuthenticating: AnyObject { func authenticate(url: URL, callbackScheme: String) async throws -> URL }`
  - `public final class ASWebAuthenticator: WebAuthenticating`（`ASWebAuthenticationSession`，`prefersEphemeralWebBrowserSession = false` 以允许 SSO）
  - `public enum GraphAuthError: Error, Equatable { case cancelled; case callbackError(String); case tokenExchange(String); case noRefreshToken }`
  - `@MainActor public final class GraphAuthenticator { public init(tokenClient: GraphTokenClient, web: WebAuthenticating, secrets: SecretStore, config: OAuthConfig, now: @escaping () -> Date = Date.init); public func login() async throws; public func accessToken() async throws -> String; public func logout(); public var isLoggedIn: Bool { get } }`
  - token 存 Keychain：service "teams"，account "access"/"refresh"/"expires"。

- [ ] **Step 1: 写失败测试**（fake `WebAuthenticating`＋fake http＋InMemorySecretStore）

```swift
func testLoginStoresTokens() async throws {
    // fake web 回 callback URL ?code=c&state=st；fake http exchange 回 token；login 后 secrets 有 access/refresh；isLoggedIn==true
}
func testLoginStateMismatchThrows() async throws { /* callback state ≠ 发起 state → throw，不存 token */ }
func testUserCancelThrowsCancelled() async throws { /* fake web throw cancelled → GraphAuthError.cancelled，isLoggedIn==false（Review Focus 2） */ }
func testCallbackErrorThrows() async throws { /* callback ?error=access_denied → callbackError */ }
func testAccessTokenRefreshesWhenExpired() async throws {
    // 存一个 expiresAt 已过期的 access＋refresh；accessToken() → 调 refresh → 返回新 access（Review Focus 1）
}
func testAccessTokenReturnsCachedWhenValid() async throws { /* 未过期 → 直接返回，不 refresh */ }
func testRefreshFailureThrows() async throws { /* refresh 失败 → throw，不清空已有缓存 token（让上层决定） */ }
func testLogoutClears() { /* logout 后 secrets 无 token，isLoggedIn==false */ }
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cd apps/macos && swift test --filter GraphAuthenticatorTests`
Expected: FAIL

- [ ] **Step 3: 实现**

`login()`：生成 PKCE＋随机 state→authorize URL→`web.authenticate`→解析 callback code/state（校验 state）→`tokenClient.exchange`→存 Keychain。`accessToken()`：读 access＋expires；未过期返回；过期且有 refresh→`tokenClient.refresh`→存新 token→返回；无 refresh→throw noRefreshToken。`ASWebAuthenticator` 用 `ASWebAuthenticationSession` 包成 async（withCheckedThrowingContinuation；cancel→cancelled；error→callbackError）。真实浏览器会话不在单测跑（fake web）；由 trial 验证。

- [ ] **Step 4: 跑测试确认通过**

Run: `cd apps/macos && swift test --filter GraphAuthenticatorTests`
Expected: PASS

- [ ] **Step 5: 提交**

```bash
git add apps/macos/Sources/ErrandPlatform/GraphAuthenticator.swift apps/macos/Tests/ErrandPlatformTests/GraphAuthenticatorTests.swift
git commit -m "N51: GraphAuthenticator — web session, Keychain persistence, silent refresh"
```

---

### Task 3: TeamsPreferences＋Graph 事件映射

**Files:**
- Create: `apps/macos/Sources/ErrandPlatform/TeamsPreferences.swift`
- Create: `apps/macos/Sources/ErrandPlatform/GraphEventMapping.swift`
- Test: `apps/macos/Tests/ErrandPlatformTests/GraphEventMappingTests.swift`
- Test: `apps/macos/Tests/ErrandPlatformTests/TeamsPreferencesTests.swift`

**Interfaces:**
- Consumes: `CalendarEvent`/`CalendarColor`（ErrandStore/CalendarEvents.swift:44-73）、`CalendarPreferences` 模式
- Produces:
  - `public struct TeamsPreferences`（`init(defaults:library:)`；`nonmutating set` `enabled: Bool`(默认 false)；SHA256 前缀；键 `teams.enabled`）
  - `public enum GraphEventMapping { public static func event(from json: [String: Any]) -> CalendarEvent?; public static func events(from json: [String: Any]) -> [CalendarEvent] }`（解析 `value[]`；id/subject/start{dateTime,timeZone}/end/isAllDay/isCancelled/responseStatus.response/onlineMeeting.joinUrl/webLink；calendarID="teams"、calendarTitle="Teams"、color Teams 紫；isDeclined←response=="declined"）
  - `public enum GraphCalendar { public static let id = "teams"; public static let title = "Teams"; public static let color = CalendarColor(red: 0.38, green: 0.40, blue: 0.78) }`

- [ ] **Step 1: 写失败测试**

```swift
func testMapsTimedEventWithTimeZone() {
    // json start.dateTime="2026-12-29T10:00:00", timeZone="China Standard Time"（或 UTC）→ CalendarEvent.start 正确绝对时刻
    // calendarID=="teams", title==subject, isAllDay==false
}
func testMapsAllDay() { /* isAllDay=true → event.isAllDay */ }
func testDeclinedFlag() { /* responseStatus.response=="declined" → isDeclined==true */ }
func testCancelledFlag() { /* isCancelled==true → isCancelled==true */ }
func testSkipsMalformed() { /* 缺 subject/start 的条目 → nil/跳过，不崩溃 */ }
func testTeamsEnabledDefaultsFalse() { XCTAssertFalse(TeamsPreferences(defaults: d).enabled) }
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cd apps/macos && swift test --filter GraphEventMappingTests && swift test --filter TeamsPreferencesTests`
Expected: FAIL

- [ ] **Step 3: 实现**

dateTime 解析：Graph 返回**无偏移**的 ISO8601＋独立 `timeZone` 字段。用 `DateFormatter`（"yyyy-MM-dd'T'HH:mm:ss"，locale en_US_POSIX）并把 `timeZone` 设成 `TimeZone(identifier:)`（Windows 时区名需映射——Graph 默认返回 Windows 时区名如 "China Standard Time"；用 `Prefer: outlook.timezone="UTC"` 让 Graph 回 UTC 简化，或维护 Windows→IANA 映射。**建造者决定**：优先请求 UTC（`Prefer: outlook.timezone="UTC"`）使 timeZone=="UTC"，解析简单；保留对 IANA 名的兼容）。`CalendarDay.events` 已过滤 declined/cancelled，映射只需打标。

- [ ] **Step 4: 跑测试确认通过**

Run: 同 Step 2
Expected: PASS

- [ ] **Step 5: 提交**

```bash
git add apps/macos/Sources/ErrandPlatform/TeamsPreferences.swift apps/macos/Sources/ErrandPlatform/GraphEventMapping.swift apps/macos/Tests/ErrandPlatformTests/GraphEventMappingTests.swift apps/macos/Tests/ErrandPlatformTests/TeamsPreferencesTests.swift
git commit -m "N51: Teams preferences + Graph calendarView event → CalendarEvent mapping"
```

---

### Task 4: TeamsGraphStore（CalendarEventStore 数据源）

**Files:**
- Create: `apps/macos/Sources/ErrandPlatform/TeamsGraphStore.swift`
- Test: `apps/macos/Tests/ErrandPlatformTests/TeamsGraphStoreTests.swift`

**Interfaces:**
- Consumes: `CalendarEventStore`/`CalendarAccess`/`CalendarInfo`/`CalendarEvent`（CalendarEvents.swift:76-94）、`GraphAuthenticator`（Task 2）、`GraphEventMapping`/`GraphCalendar`（Task 3）、`HTTPPerforming`/`RetryingHTTPClient`（计划一）
- Produces: `@MainActor public final class TeamsGraphStore: CalendarEventStore`
  - `init(http: HTTPPerforming, auth: GraphAuthenticator, zone: TimeZone = .current)`
  - `var access: CalendarAccess`（isLoggedIn→.granted 否则 .notDetermined）
  - `func requestAccess() async -> CalendarAccess`（调 auth.login()；**注意 F2：TeamsService 不自动调它**）
  - `func calendars() -> [CalendarInfo]`（`[CalendarInfo(id: GraphCalendar.id, title: GraphCalendar.title, color: GraphCalendar.color, sourceTitle: "Microsoft Teams")]`）
  - `func events(from: Date, to: Date) -> [CalendarEvent]`（**读缓存**）
  - `func onChange(_ handler: @escaping () -> Void)`
  - `func fetch(from: Date, to: Date) async throws`（GET calendarView，`Prefer: outlook.timezone="UTC"`，`@odata.nextLink` 翻页到上限，映射进缓存，完成后 fire onChange）

- [ ] **Step 1: 写失败测试**（fake http＋fake auth/InMemorySecretStore）

```swift
func testFetchPopulatesCacheAndFiresChange() async throws {
    // fake http 回 value:[event]；fetch 后 events(from:to:) 含该事件；onChange handler 被调
}
func testEventsReadsCacheSynchronously() async throws { /* fetch 前 events()==[]；fetch 后有值 */ }
func testPaginatesNextLink() async throws { /* @odata.nextLink 两页合并 */ }
func testAccessReflectsLogin() { /* 未登录 .notDetermined；登录后 .granted */ }
func testCalendarsIsTeams() { XCTAssertEqual(store.calendars().first?.id, "teams") }
func testFetchUnauthorizedThrows() async throws { /* 401 → throw（上层保留缓存） */ }
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cd apps/macos && swift test --filter TeamsGraphStoreTests`
Expected: FAIL

- [ ] **Step 3: 实现**

`fetch`：`accessToken()`→GET `https://graph.microsoft.com/v1.0/me/calendarView?startDateTime=…&endDateTime=…&$top=1000`，头 `Authorization: Bearer`、`Prefer: outlook.timezone="UTC"`；ISO8601 start/end（UTC）；跟 `@odata.nextLink` 到上限（如 1000 条）；`GraphEventMapping.events` 映射；按 range 存缓存；fire onChange。`events(from:to:)` 从缓存过滤 `start < to && end > from`。用 RetryingHTTPClient 包 http（429 退避）。

- [ ] **Step 4: 跑测试确认通过**

Run: `cd apps/macos && swift test --filter TeamsGraphStoreTests`
Expected: PASS

- [ ] **Step 5: 提交**

```bash
git add apps/macos/Sources/ErrandPlatform/TeamsGraphStore.swift apps/macos/Tests/ErrandPlatformTests/TeamsGraphStoreTests.swift
git commit -m "N51: TeamsGraphStore — calendarView fetch into cache, CalendarEventStore conformance"
```

---

### Task 5: TeamsService（CalendarEventsProviding，F1/F2/F3）

**Files:**
- Create: `apps/macos/Sources/ErrandApp/TeamsService.swift`
- Test: `apps/macos/Tests/ErrandAppTests/TeamsServiceTests.swift`

**Interfaces:**
- Consumes: `CalendarEventsProviding`/`CalendarEvent`/`CalendarDay`/`LocalDay`（CalendarEvents.swift）、`TeamsGraphStore`（Task 4）、`GraphAuthenticator`（Task 2）、`TeamsPreferences`（Task 3）、`SystemEvent`
- Produces: `@MainActor public final class TeamsService: CalendarEventsProviding`
  - `init(store: TeamsGraphStore, auth: GraphAuthenticator, preferences: TeamsPreferences, now: @escaping () -> Date = Date.init, pollInterval: TimeInterval = 300, window: (before: Int, after: Int) = (1, 8))`
  - `func events(on day: LocalDay) -> [CalendarEvent]`（guard enabled＋granted；读缓存；**窗口外→触发按需 fetch 该 day±，完成后订阅刷新**，F1）
  - `subscribe/unsubscribe`；`func open(_ event: CalendarEvent)`（joinUrl https 经 openURL，回退 webLink）；`func dayListOpened()`（enabled 则确保窗口已抓，**不**自动登录，F2）
  - `public var isEnabled: Bool`；`func setEnabled(_ on: Bool)`（**不**自动登录，F2；invalidate＋通知）；`func login() async`（显式，设置页按钮调；成功 reload）；`func reload()`（async fetch 窗口→缓存；失败保留缓存＋status error，F3）；`func clock(_ event: SystemEvent)`（.tick 间隔轮询；.wake/.timeZoneChanged 强制）；`func dayChanged()`
  - `public private(set) var status: TeamsStatus`；`public var onStatus: (() -> Void)?`；`public var openURL: (URL) -> Bool`；`public var log: (String) -> Void`
  - `public enum TeamsStatus: Equatable { case disabled, needsLogin, loading, ready, error(String) }`

- [ ] **Step 1: 写失败测试**（`FakeTeamsStore` 照 FakeCalendarStore＋fake auth；scratchDefaults）

```swift
func testDisabledReturnsEmpty() { /* enabled=false → events(on:)==[] */ }
func testNotLoggedInReturnsEmptyNoPopup() { /* enabled=true 未登录 → events==[]，dayListOpened/setEnabled 不调 auth.login（F2，Review Focus 1） */ }
func testEventsReadsCacheForDay() async { /* fetch 窗口后 events(on:today) 含当天事件，排序照 CalendarDay */ }
func testOutOfWindowTriggersOnDemandFetch() async {
    // 跳到 today+30：events(on:) 先返回缓存（可能空）并触发 fetch 该 range；fetch 完成→subscriber 被调（F1，Review Focus 4）
}
func testFailureKeepsCache() async { /* 先填充，再 401 → events 仍旧缓存，status .error（F3） */ }
func testOpenRoutesToJoinUrl() { /* openURL 记录 joinUrl */ }
func testClockPollInterval() { /* .tick 间隔内不 fetch；.wake 强制 */ }
func testLoginExplicitThenReady() async { /* login() 成功 → status .ready，reload */ }
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cd apps/macos && swift test --filter TeamsServiceTests`
Expected: FAIL

- [ ] **Step 3: 实现**

照 CalendarService 但**去掉自动 requestIfNeeded**（F2）：`setEnabled`/`dayListOpened` 只 invalidate/确保抓取，不调 login。`events(on:)`：算 day bounds，若该 day 不在已抓窗口→fire-and-forget `Task { try? await store.fetch(from:to:) }`（完成后 store.onChange→invalidate→订阅刷新）；返回当前缓存经 `CalendarDay.events`。**防重入**：维护 `fetchedDays: Set<LocalDay>`＋`inFlight: Set<LocalDay>`，触发 fetch **之前**先把该 day 标记 inFlight（fetch 成功移入 fetchedDays、失败移出 inFlight 以便重试），`events(on:)` 只对既不在 fetchedDays 也不在 inFlight 的 day 触发——否则 fetch→onChange→refresh→events(on:) 会无限循环（Review Focus 4）。`reload()`：fetch 默认窗口 today-1…today+8；失败保留缓存＋status error。`login()`：`auth.login()`→reload。`clock`：lastFetch＋pollInterval。

- [ ] **Step 4: 跑测试确认通过**

Run: `cd apps/macos && swift test --filter TeamsServiceTests`
Expected: PASS

- [ ] **Step 5: 提交**

```bash
git add apps/macos/Sources/ErrandApp/TeamsService.swift apps/macos/Tests/ErrandAppTests/TeamsServiceTests.swift
git commit -m "N51: TeamsService — explicit login (F2), on-demand window fetch (F1), keep-cache (F3)"
```

---

### Task 6: CombinedEventsProvider（Apple＋Teams 合并）

**Files:**
- Create: `apps/macos/Sources/ErrandApp/CombinedEventsProvider.swift`
- Test: `apps/macos/Tests/ErrandAppTests/CombinedEventsProviderTests.swift`

**Interfaces:**
- Consumes: `CalendarEventsProviding`/`CalendarEvent`/`CalendarDay`/`GraphCalendar`（Task 3）
- Produces: `@MainActor public final class CombinedEventsProvider: CalendarEventsProviding`
  - `init(apple: CalendarEventsProviding, teams: CalendarEventsProviding?)`
  - `func events(on day: LocalDay) -> [CalendarEvent]`（合并 apple＋teams（若启用）的 events，经 `CalendarDay.events` 排序/过滤）
  - `func subscribe(_ handler:) -> UInt64`（向每个 provider 订阅，fan-in 成一个 token）；`func unsubscribe(_ token:)`（取消所有子订阅）
  - `func open(_ event: CalendarEvent)`（`event.calendarID == GraphCalendar.id` → teams?.open 否则 apple.open，Review Focus 5）
  - `func dayListOpened()`（调每个）

- [ ] **Step 1: 写失败测试**（两个 FakeCalendar: CalendarEventsProviding）

```swift
func testMergesAndSorts() {
    // apple 一个 10:00 事件、teams 一个 09:00 事件 → events(on:) 按时间排序（09:00 在前），过滤 declined/cancelled
}
func testTeamsNilBehavesLikeApple() { /* teams=nil → 只 apple */ }
func testOpenRoutesByCalendarID() {
    // calendarID=="teams" 的 event → teams.opened 记录；普通 event → apple.opened 记录（Review Focus 5）
}
func testSubscribeFanIn() { /* 任一 provider changed → handler 被调；unsubscribe 后两者都不再触发 */ }
func testDayListOpenedPropagates() { /* 两个 provider 的 dayListOpened 都被调 */ }
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cd apps/macos && swift test --filter CombinedEventsProviderTests`
Expected: FAIL

- [ ] **Step 3: 实现**

subscribe：对 apple/teams 各 subscribe，存子 token 字典 keyed by 父 token；任一子 handler→父 handler。unsubscribe：取消该父 token 的所有子 token。events：`CalendarDay.events(apple.events(on:day) + (teams?.events(on:day) ?? []), on: day)`。open：按 calendarID 路由。

- [ ] **Step 4: 跑测试确认通过**

Run: `cd apps/macos && swift test --filter CombinedEventsProviderTests`
Expected: PASS

- [ ] **Step 5: 提交**

```bash
git add apps/macos/Sources/ErrandApp/CombinedEventsProvider.swift apps/macos/Tests/ErrandAppTests/CombinedEventsProviderTests.swift
git commit -m "N51: CombinedEventsProvider — merge Apple + Teams events, route open by source"
```

---

### Task 7: 设置页 Teams tab＋应用接线＋Look

**Files:**
- Modify: `apps/macos/Sources/ErrandApp/SettingsWindow.swift`（init 加 `teams: TeamsService? = nil`；tab 加 Teams；teamsPane()；refreshTeams()；登录按钮）
- Modify: `apps/macos/Sources/ErrandApp/ErrandApplication.swift`（AppServices 加 `teams` 工厂＋`combinedCalendars`；属性；构造；wire 用 composite 注入 `window.list.calendar`；dayClockEvent 加 `teams?.clock(event)`；settings 传 teams；shutdown）
- Modify: `apps/macos/Sources/ErrandCommands/Localization/{en,zh-Hans}.json`
- Test: `apps/macos/Tests/ErrandAppTests/TeamsSettingsTests.swift`
- Test: `apps/macos/Tests/ErrandAppTests/TeamsWiringTests.swift`
- Test: `apps/macos/Tests/ErrandListTests/TeamsLookTests.swift`（AppLookHost：Teams 事件并入日历块）

**Interfaces:**
- Consumes: `TeamsService`/`TeamsStatus`（Task 5）、`CombinedEventsProvider`（Task 6）、`GraphAuthenticator`/`GraphTokenClient`/`OAuthConfig`（Task 1/2）、`TeamsGraphStore`（Task 4）、`SecretStore`/`HTTPPerforming`（计划一）、`AppServices.calendars` 模式 :43、calendarPane 模式
- Produces: `AppServices.teams: (URL?) -> TeamsService`；`ErrandApplication.teams: TeamsService?`；wire 把 `window.list.calendar = CombinedEventsProvider(apple: calendar, teams: teams)`（**替换**原来直接注入 calendar）；Teams 设置 tab（identifier `settings.tab.teams`，symbol "video"）＝enabled 开关＋「登录 Microsoft」按钮＋账号/状态行＋刷新；dayClockEvent 加 `teams?.clock(event)`。

- [ ] **Step 1: 写失败测试**

```swift
// TeamsSettingsTests（照 CalendarSettingsTests）：
func testTeamsTabExists() { /* tabs 含 settings.tab.teams */ }
func testLoginButtonCallsLogin() { /* 点登录 → teams.login 被调（fake） */ }
func testStatusRowReflectsStatus() { /* .needsLogin → 文案；.error(msg) → 含 msg */ }
func testEnabledDoesNotAutoLogin() { /* 开 enabled → 不调 login（F2） */ }
// TeamsWiringTests：
func testWireInjectsComposite() { /* wire 后 window.list.calendar 是 CombinedEventsProvider */ }
func testDayClockDrivesTeams() { /* dayClockEvent(.tick) → teams.clock 被调 */ }
// TeamsLookTests（AppLookHost）：
func testTeamsEventMergesIntoCalendarBlock() { /* 今天页 Apple＋Teams 事件同块、行高/对齐照日历 */ }
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cd apps/macos && swift test --filter TeamsSettingsTests && swift test --filter TeamsWiringTests && swift test --filter TeamsLookTests`
Expected: FAIL

- [ ] **Step 3: 实现**

AppServices.teams 工厂组装 GraphAuthenticator（GraphTokenClient＋ASWebAuthenticator＋KeychainSecretStore＋OAuthConfig(clientID: 从配置/常量，authority common)）＋TeamsGraphStore＋TeamsService。**client_id 来源**：建造期用一个占位常量＋可注入；真实值由用户提供（Entra 注册），经配置注入（不硬编码进会同步的表）。wire 用 composite 替换 calendar 注入（apple＝现有 CalendarService，teams＝TeamsService）。Teams 设置 tab 照 calendarPane；登录按钮→`teams?.login()`（显式，F2）；状态行随 onStatus。dayClockEvent 加 teams.clock。Look 测试经 AppLookHost 量 Teams 事件块并入日历。

- [ ] **Step 4: 跑测试确认通过＋全套**

Run: 三个 filter，然后 `scripts/swift-test.sh`（两次）、`scripts/csharp-binding-smoke.sh`、`scripts/app-smoke.sh`、`cd core && cargo test --no-fail-fast`＋clippy＋fmt。
Expected: 全绿（核心/契约不变；报告跳过显示用例）

- [ ] **Step 5: 提交**

```bash
git add apps/macos/Sources/ErrandApp/SettingsWindow.swift apps/macos/Sources/ErrandApp/ErrandApplication.swift apps/macos/Sources/ErrandCommands/Localization/en.json apps/macos/Sources/ErrandCommands/Localization/zh-Hans.json apps/macos/Tests/ErrandAppTests/TeamsSettingsTests.swift apps/macos/Tests/ErrandAppTests/TeamsWiringTests.swift apps/macos/Tests/ErrandListTests/TeamsLookTests.swift
git commit -m "N51: Teams settings tab + composite calendar wiring + DayClock + look tests"
```

---

## 留给建造者

- Windows→IANA 时区名映射（或优先请求 UTC 简化）；Graph 分页上限常量。
- ASWebAuthenticationSession 的 presentationAnchor（macOS 需 window）；redirect scheme 与 Info.plist CFBundleURLTypes 注册。
- OAuthConfig.clientID 的注入点（用户 Entra 注册提供；建造期占位＋可注入）。
- Teams 事件行视觉复用 CalendarEventView（calendarTitle "Teams"、紫色点）；先量 AppLookHost。
- 本地化文案 zh-Hans＋en。
- 真实 Teams 端到端依赖用户 Entra client_id＋登录；建造期 fake web/http，不真连。

## 发布前待办（非本计划范围）

- Teams Entra 应用正式注册与签名；Jira 改 OAuth 3LO（见 spec）。