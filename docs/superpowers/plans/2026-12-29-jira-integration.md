# Jira 只读集成（含共享基础设施）Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. 本仓库的实际执行方式是 Orca 协调者派 worker（用户既定方法）：每个 worker 在 worktree 里按本计划的一组任务建造、报告、由协调者合并 main。

**Goal:** 把 Jira 工单以只读智能列表聚合进 Errand（侧边栏「Jira」，启用后才显示），并落地 Jira/Teams 共用的 Keychain 秘密存储与 HTTP 客户端。

**Architecture:** 照搬 N45 日历模式，全在应用层：契约在 ErrandStore、数据源在 ErrandPlatform、服务在 ErrandApp、渲染在 ErrandList、侧边栏在 ErrandSidebar。核心库与 FFI 契约一行不改；外部项不入库/不同步/不算角标/不进小组件。秘密存 Keychain，非秘密偏好照 CalendarPreferences 的 UserDefaults＋SHA256 前缀模式。

**Tech Stack:** Swift / AppKit；URLSession（首个 HTTP 客户端）；Security/SecItem（首个 Keychain 使用）；CryptoKit（偏好前缀，已有）；XCTest＋AppLookHost。

**Spec:** `docs/superpowers/specs/2026-12-29-jira-teams-integration-design.md`

## Global Constraints

- 核心 schema、FFI 契约、Swift 核心桥接（CoreTaskStore）不改；外部数据只在应用层。外部项不入库、不同步、不参与计数/角标/小组件、不进核心查询/搜索/撤销。
- 秘密（API token / OAuth token）存 Keychain，**不**进 UserDefaults 明文、**不**进会同步的核心设置表。非秘密偏好（enabled/site/email/jql）照 `CalendarPreferences`（`ErrandPlatform/SystemCalendarStore.swift:117-153`，struct＋`nonmutating set`＋SHA256 前缀，`enabled` 默认 false）。
- Jira API：`POST /rest/api/3/search/jql`（旧 `/search` 已废弃）；请求体 `{jql, maxResults, fields, nextPageToken}`；**`fields` 必须显式列** `[summary,status,assignee,duedate,priority,issuetype,project]`；翻页靠 `nextPageToken`＋`isLast`，**没有 total**，设上限（最多 200 条）；认证 API token Basic（`base64(email:token)`，preemptive）；429 按 `Retry-After` 退避；连续失败触发 CAPTCHA，**不狂重试**。
- 只读：点开跳浏览器 `https://<site>/browse/<KEY>`；不在 Errand 里编辑/完成外部项。
- 协调者拍板：F3 出错保留上次缓存＋设置页报错，仅无缓存才空态。用户拍板：Jira 侧边栏**启用后才显示**。
- 刷新：复用 DayClock（`SystemEvent` launch/tick/wake/timeZoneChanged），默认 **5 分钟**轮询，`.wake`/`.timeZoneChanged` 强制刷新；手动刷新＋设置改动＋打开列表时刷新。
- Strings：zh-Hans＋en，flat JSON 表 `ErrandCommands/Localization/{en,zh-Hans}.json`，经 `L10n`/`Localizer`。
- UI 测量/截图走 AppLookHost 或 built app trial（`swift test` 外观 ≠ Errand.app，N24）。设计 UI 前先看 Things 3（`docs/things-reference/`）。
- 测试先行＋revert-check；`cd core && cargo test --no-fail-fast`、clippy -D warnings、fmt --check；`scripts/swift-test.sh` 全绿两次（报告跳过的显示用例）；`scripts/csharp-binding-smoke.sh`；`scripts/app-smoke.sh`。熄屏会让等行高的用例假红：跑 swift 测试时每 10s `caffeinate -u`（`caffeinate -d` 无效）。
- 不 push、不 merge（只协调者合并）；不碰用户数据（`~/Applications/Errand.app`、`~/Library/Application Support/Errand`、app.errand.dev defaults）；trial 仅 `open -n -g --env ERRAND_DATA_DIR=<tmp>`；不前置窗口、不开系统设置。字符串 zh-Hans＋en；网页用 curl；删除改动产生的死代码。报告中文 `apps/macos/<ID>-REPORT.md`。

## Review Focus

按最可能咬到用户的顺序，每条都要在 owning task 里有测试钉住：

1. **凭证失效/过期（401）**：最常见失败。必须保留上次缓存＋设置页报错，**不**自动弹任何登录/浏览器，不崩溃（F3）。→ Task 5 测试。
2. **JQL 语法错 / Jira 400**：设置页显示 Jira 返回的 `errorMessages`，**不**重试风暴（CAPTCHA 风险）。→ Task 4 测试。
3. **429 限流**：按 `Retry-After`（秒数或 HTTP-date）退避，到上限放弃，不 hammer。→ Task 2 测试。
4. **翻页**：`nextPageToken` 多页聚合到上限即停，`isLast` 终止，不死循环。→ Task 4 测试。
5. **侧边栏随开关显隐**：启用 Jira→侧边栏出现「Jira」；关闭→消失；**不经过核心变更**（本地偏好→侧边栏的新接线）。→ Task 8 测试。

---

### Task 1: Keychain 秘密存储（共享基础设施）

**Files:**
- Create: `apps/macos/Sources/ErrandPlatform/SecretStore.swift`
- Test: `apps/macos/Tests/ErrandPlatformTests/SecretStoreTests.swift`

**Interfaces:**
- Produces:
  - `public protocol SecretStore: AnyObject { func set(_ secret: String, service: String, account: String) throws; func get(service: String, account: String) -> String?; func delete(service: String, account: String) throws }`
  - `public final class InMemorySecretStore: SecretStore`（测试用，字典存储）
  - `public final class KeychainSecretStore: SecretStore`（SecItem 实现，`kSecClassGenericPassword`，`kSecAttrAccessibleAfterFirstUnlock`）

- [ ] **Step 1: 写失败测试**（用 `InMemorySecretStore`）

```swift
func testSetGetDeleteRoundTrip() throws {
    let s = InMemorySecretStore()
    XCTAssertNil(s.get(service: "jira", account: "token"))
    try s.set("secret-token", service: "jira", account: "token")
    XCTAssertEqual(s.get(service: "jira", account: "token"), "secret-token")
    try s.set("new", service: "jira", account: "token")   // upsert
    XCTAssertEqual(s.get(service: "jira", account: "token"), "new")
    try s.delete(service: "jira", account: "token")
    XCTAssertNil(s.get(service: "jira", account: "token"))
}
func testServiceAccountIsolation() throws { /* 不同 service/account 互不覆盖 */ }
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cd apps/macos && swift test --filter SecretStoreTests`
Expected: FAIL（`InMemorySecretStore` 未定义）

- [ ] **Step 3: 实现协议＋InMemorySecretStore＋KeychainSecretStore**

`KeychainSecretStore`：set 用 `SecItemAdd`，遇 `errSecDuplicateItem` 改 `SecItemUpdate`；get 用 `SecItemCopyMatching`（`kSecReturnData`）；delete 用 `SecItemDelete`（`errSecItemNotFound` 视为成功）。query 字典含 `kSecClass/kSecAttrService/kSecAttrAccount`。Keychain 真实路径不在单测里跑（无签名测试进程会弹窗/失败）——由 app-smoke／trial 验证；单测只测 `InMemorySecretStore` 与协议契约。

- [ ] **Step 4: 跑测试确认通过**

Run: `cd apps/macos && swift test --filter SecretStoreTests`
Expected: PASS

- [ ] **Step 5: 提交**

```bash
git add apps/macos/Sources/ErrandPlatform/SecretStore.swift apps/macos/Tests/ErrandPlatformTests/SecretStoreTests.swift
git commit -m "N50: Keychain secret store (protocol + in-memory fake + SecItem impl)"
```

---

### Task 2: HTTP 客户端＋退避（共享基础设施）

**Files:**
- Create: `apps/macos/Sources/ErrandPlatform/HTTPClient.swift`
- Test: `apps/macos/Tests/ErrandPlatformTests/HTTPClientTests.swift`

**Interfaces:**
- Consumes: 无
- Produces:
  - `public struct HTTPResponse: Sendable { public let status: Int; public let headers: [String: String]; public let body: Data }`
  - `public protocol HTTPPerforming: Sendable { func send(_ request: URLRequest) async throws -> HTTPResponse }`
  - `public final class URLSessionHTTPClient: HTTPPerforming`（`init(session: URLSession = .shared)`）
  - `public enum RetryPolicy { public static func delay(for response: HTTPResponse, attempt: Int) -> TimeInterval? }`（纯函数：仅 429 回退避；解析 `Retry-After` 秒数或 HTTP-date；无头则指数 `min(2^attempt, 30)`；attempt≥max 返回 nil）
  - `public final class RetryingHTTPClient: HTTPPerforming`（`init(inner: HTTPPerforming, maxAttempts: Int = 4, wait: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1e9)) })`）

- [ ] **Step 1: 写失败测试**（fake performer＋纯函数）

```swift
func testRetryPolicyParsesRetryAfterSeconds() {
    let r = HTTPResponse(status: 429, headers: ["Retry-After": "7"], body: Data())
    XCTAssertEqual(RetryPolicy.delay(for: r, attempt: 0), 7)
}
func testRetryPolicyNon429IsNil() {
    XCTAssertNil(RetryPolicy.delay(for: HTTPResponse(status: 401, headers: [:], body: Data()), attempt: 0))
    XCTAssertNil(RetryPolicy.delay(for: HTTPResponse(status: 200, headers: [:], body: Data()), attempt: 0))
}
func testRetryPolicyGivesUpAtMax() {
    let r = HTTPResponse(status: 429, headers: ["Retry-After": "1"], body: Data())
    XCTAssertNil(RetryPolicy.delay(for: r, attempt: 4))   // maxAttempts=4
}
func testRetryingClientRetries429ThenSucceeds() async throws {
    // fake：第一次 429(Retry-After:0)，第二次 200；wait 记录调用
    // 断言 send 两次、wait 被调一次、最终 status 200
}
func testRetryingClientDoesNotRetry400() async throws { /* 400 只 send 一次，原样返回 */ }
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cd apps/macos && swift test --filter HTTPClientTests`
Expected: FAIL（类型未定义）

- [ ] **Step 3: 实现**

`URLSessionHTTPClient.send`：`session.data(for:)`，把 `HTTPURLResponse` 转 `HTTPResponse`（headers 规范化为小写键）。`RetryingHTTPClient.send`：循环 `inner.send`，对 429 用 `RetryPolicy.delay` 求等待，`await wait(delay)` 后重试，nil 则返回最后一次响应。`RetryPolicy.delay` 解析 HTTP-date 用 `DateFormatter`（RFC1123，en_US_POSIX，GMT）。

- [ ] **Step 4: 跑测试确认通过**

Run: `cd apps/macos && swift test --filter HTTPClientTests`
Expected: PASS

- [ ] **Step 5: 提交**

```bash
git add apps/macos/Sources/ErrandPlatform/HTTPClient.swift apps/macos/Tests/ErrandPlatformTests/HTTPClientTests.swift
git commit -m "N50: HTTP client + Retry-After backoff policy (injectable performer)"
```

---

### Task 3: Jira 契约＋偏好

**Files:**
- Create: `apps/macos/Sources/ErrandStore/JiraIssues.swift`
- Create: `apps/macos/Sources/ErrandPlatform/JiraPreferences.swift`
- Test: `apps/macos/Tests/ErrandStoreTests/JiraIssuesTests.swift`
- Test: `apps/macos/Tests/ErrandPlatformTests/JiraPreferencesTests.swift`

**Interfaces:**
- Consumes: `SecretStore`（Task 1）；`CalendarPreferences` 模式（`SystemCalendarStore.swift:117-153`）
- Produces:
  - `public struct JiraIssue: Hashable, Sendable, Identifiable { public let id: String; public let key: String; public let summary: String; public let statusName: String; public let statusCategory: String; public let assignee: String?; public let dueDate: LocalDay?; public let priority: String?; public let issueType: String?; public let projectKey: String? }`（memberwise init）
  - `@MainActor public protocol JiraIssueStore: AnyObject { var isConfigured: Bool { get }; func fetchIssues() async throws -> [JiraIssue] }`
  - `public enum JiraError: Error, Equatable { case notConfigured; case http(status: Int, message: String); case decoding(String); case network(String) }`（`var userMessage: String`）
  - `@MainActor public protocol JiraIssuesProviding: AnyObject { func issues() -> [JiraIssue]; func subscribe(_ handler: @escaping () -> Void) -> UInt64; func unsubscribe(_ token: UInt64); func open(_ issue: JiraIssue); func listOpened() }`
  - `public enum JiraStatus: Equatable, Sendable { case disabled, needsConfiguration, loading, ready(count: Int), error(String) }`
  - `public struct JiraPreferences`（`init(defaults: UserDefaults = .standard, library: URL? = nil)`；`nonmutating set` 属性 `enabled: Bool`(默认 false)、`site: String`、`email: String`、`jql: String`；SHA256 前缀照 CalendarPreferences；键 `jira.enabled/jira.site/jira.email/jira.jql`）

- [ ] **Step 1: 写失败测试**

```swift
// JiraIssuesTests：JiraIssue 值语义/Identifiable；JiraError.userMessage 对 .http(401,…) 含「登录/凭证」字样、对 .http(400,msg) 透传 msg
// JiraPreferencesTests（用 scratchDefaults()）：
func testEnabledDefaultsFalse() { XCTAssertFalse(JiraPreferences(defaults: d).enabled) }
func testRoundTrip() { var p = JiraPreferences(defaults: d); p.site = "x.atlassian.net"; p.jql = "assignee = currentUser()"; XCTAssertEqual(JiraPreferences(defaults: d).site, "x.atlassian.net") }
func testLibraryPrefixIsolation() { /* 两个不同 library URL 的偏好互不串 */ }
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cd apps/macos && swift test --filter JiraIssuesTests && swift test --filter JiraPreferencesTests`
Expected: FAIL

- [ ] **Step 3: 实现**

`JiraPreferences` 逐字照 `CalendarPreferences` 的 SHA256 前缀（`import CryptoKit`，12 字节→24 hex，`lib-<digest>/`）。`JiraError.userMessage`：401/403→凭证失效提示；400→透传 server message；其余→通用网络/解码提示。`dueDate` 由数据源把 `yyyy-MM-dd` 解析成 `LocalDay?`（Task 4）。

- [ ] **Step 4: 跑测试确认通过**

Run: 同 Step 2
Expected: PASS

- [ ] **Step 5: 提交**

```bash
git add apps/macos/Sources/ErrandStore/JiraIssues.swift apps/macos/Sources/ErrandPlatform/JiraPreferences.swift apps/macos/Tests/ErrandStoreTests/JiraIssuesTests.swift apps/macos/Tests/ErrandPlatformTests/JiraPreferencesTests.swift
git commit -m "N50: Jira contract (JiraIssue/store/providing/status/error) + preferences"
```

---

### Task 4: JiraRestStore 数据源（fetch/映射/翻页）

**Files:**
- Create: `apps/macos/Sources/ErrandPlatform/JiraRestStore.swift`
- Test: `apps/macos/Tests/ErrandPlatformTests/JiraRestStoreTests.swift`

**Interfaces:**
- Consumes: `HTTPPerforming`/`RetryingHTTPClient`（Task 2）、`SecretStore`（Task 1）、`JiraPreferences`/`JiraIssue`/`JiraIssueStore`/`JiraError`（Task 3）
- Produces: `@MainActor public final class JiraRestStore: JiraIssueStore`，`init(http: HTTPPerforming, secrets: SecretStore, preferences: JiraPreferences, pageLimit: Int = 200)`；`isConfigured`＝site/email/jql 非空且 token 存在；`fetchIssues()` POST search/jql、显式 fields、`nextPageToken` 翻页到 `isLast` 或 pageLimit、映射成 `[JiraIssue]`。

- [ ] **Step 1: 写失败测试**（fake `HTTPPerforming` 回 canned JSON）

```swift
func testMapsFieldsAndDueDate() async throws {
    // canned：issues[0].key="PROJ-1", fields.summary/status.name/statusCategory.key/assignee.displayName/duedate="2026-12-30"/priority.name/issuetype.name/project.key
    // 断言映射后 JiraIssue 各字段；dueDate == LocalDay(2026-12-30)
}
func testPaginatesUntilIsLast() async throws {
    // fake：第一页 isLast=false+nextPageToken="t2"，第二页 isLast=true；断言两页合并、第二次请求体带 nextPageToken="t2"
}
func testStopsAtPageLimit() async throws { /* 永远 isLast=false 时到 pageLimit 条即停，不死循环 */ }
func test400ThrowsServerMessage() async throws {
    // fake 回 400 body {"errorMessages":["JQL syntax error"]}；断言 throw JiraError.http(400, msg 含 "JQL syntax error")，且只请求一次（不重试）
}
func testNotConfiguredThrows() async throws { /* 缺 token → JiraError.notConfigured，不发请求 */ }
func testSendsExplicitFieldsAndBasicAuth() async throws {
    // 断言请求体 fields 含 summary/status/…；Authorization 头 == "Basic " + base64(email:token)
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cd apps/macos && swift test --filter JiraRestStoreTests`
Expected: FAIL

- [ ] **Step 3: 实现**

URL `https://<site>/rest/api/3/search/jql`；POST JSON `{jql, maxResults: min(100, pageLimit), fields: [...], nextPageToken?}`；`Authorization: Basic base64(email:token)`（preemptive）。用 `RetryingHTTPClient` 包 http（429 退避，400/401 不重试）。解码 `issues[].key/fields{…}`；`duedate` 用 `DateFormatter`（yyyy-MM-dd，UTC）→`LocalDay?`。非 2xx → `JiraError.http(status, message: errorMessages.joined ?? HTTPURLResponse.localizedString)`。翻页累加到 `isLast` 或累计≥pageLimit。

- [ ] **Step 4: 跑测试确认通过**

Run: `cd apps/macos && swift test --filter JiraRestStoreTests`
Expected: PASS

- [ ] **Step 5: 提交**

```bash
git add apps/macos/Sources/ErrandPlatform/JiraRestStore.swift apps/macos/Tests/ErrandPlatformTests/JiraRestStoreTests.swift
git commit -m "N50: JiraRestStore — search/jql fetch, explicit fields, pagination, error mapping"
```

---

### Task 5: JiraService（缓存/订阅/打开/轮询/错误态）

**Files:**
- Create: `apps/macos/Sources/ErrandApp/JiraService.swift`
- Test: `apps/macos/Tests/ErrandAppTests/JiraServiceTests.swift`

**Interfaces:**
- Consumes: `JiraIssueStore`/`JiraIssuesProviding`/`JiraStatus`/`JiraError`/`JiraPreferences`（Task 3）、`SystemEvent`（ErrandStore/Model.swift:612）
- Produces: `@MainActor public final class JiraService: JiraIssuesProviding`
  - `init(store: JiraIssueStore, preferences: JiraPreferences, now: @escaping () -> Date = Date.init, pollInterval: TimeInterval = 300)`
  - `public let preferences: JiraPreferences`；`public private(set) var status: JiraStatus`；`public var onStatus: (() -> Void)?`；`public var openURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }`；`public var log: (String) -> Void = { ErrandApplication.log($0) }`
  - `func issues() -> [JiraIssue]`（guard enabled；读缓存）；`subscribe/unsubscribe`（照 CalendarService token）；`open(_ issue:)`（`https://<site>/browse/<key>` 经 openURL）；`listOpened()`（enabled 则 reload）
  - `public var isEnabled: Bool`；`func setEnabled(_ on: Bool)`（invalidate＋通知）；`func reload()`（async fetch→缓存→status；失败保留缓存＋status=.error）；`func clock(_ event: SystemEvent)`（.tick 距上次≥pollInterval 才 reload；.wake/.timeZoneChanged 强制）；`func dayChanged()`（reload）

- [ ] **Step 1: 写失败测试**（`FakeJiraStore: JiraIssueStore`，照 FakeCalendarStore；scratchDefaults）

```swift
func testDisabledReturnsEmpty() { /* enabled=false → issues()==[] */ }
func testReloadPopulatesCacheAndReadyStatus() async { /* fetch 成功 → issues()==fake.issues, status==.ready(count) */ }
func testFailureKeepsCacheAndSetsError() async {
    // 先成功填充缓存，再让 fake throw JiraError.http(401,…)；reload 后 issues() 仍是旧缓存，status==.error(…)（Review Focus 1，F3）
}
func testFailureWithNoCacheIsEmpty() async { /* 从未成功 → status .error，issues()==[] */ }
func testOpenRoutesToBrowser() { /* openURL 记录 URL == https://site/browse/KEY；不启动别的应用 */ }
func testTickRespectsPollInterval() { /* now 控制：间隔内 .tick 不 fetch；超过则 fetch；.wake 立即 fetch */ }
func testSubscribeUnsubscribe() { /* reload 触发 subscriber；unsubscribe 后不再触发 */ }
func testSetEnabledNotifies() { /* onStatus 被调；isEnabled 跟随 */ }
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cd apps/macos && swift test --filter JiraServiceTests`
Expected: FAIL

- [ ] **Step 3: 实现**

逐段照 `CalendarService`（`CalendarService.swift`）：subscribers/nextToken/cache/invalidate（`cache 清空？`——Jira 失败时**保留**缓存，仅成功时替换；invalidate 用于订阅通知而非清缓存）。`reload()`：`status=.loading`→`await store.fetchIssues()`→成功替换缓存＋`.ready`；catch→**保留缓存**＋`.error(userMessage)`＋`onStatus?()`＋通知订阅者。`clock`：记录 `lastFetch: Date?`，用注入 `now()`。`open`：构造 browse URL 经 `openURL`。

- [ ] **Step 4: 跑测试确认通过**

Run: `cd apps/macos && swift test --filter JiraServiceTests`
Expected: PASS

- [ ] **Step 5: 提交**

```bash
git add apps/macos/Sources/ErrandApp/JiraService.swift apps/macos/Tests/ErrandAppTests/JiraServiceTests.swift
git commit -m "N50: JiraService — cache, subscribe, browser open, poll, keep-cache-on-error"
```

---

### Task 6: ViewID.jira＋ListIcon.jira＋标题/只读 plumbing

**Files:**
- Modify: `apps/macos/Sources/ErrandStore/Model.swift`（ViewID :96-118、description :123-145、init?(key:) :148-173、allowsManualOrder :176、allowsCreate :183）
- Modify: `apps/macos/Sources/ErrandList/ListIcons.swift`（ListIcon enum :16-32、init?(_ view:) :37-57、symbol/draw）
- Modify: `apps/macos/Sources/ErrandList/RowFormat.swift`（listTitle :72-82）
- Modify: `apps/macos/Sources/ErrandCommands/KeyDispatcher.swift`（ListKind 映射，`.jira`→`.filtered`）
- Modify: `apps/macos/Sources/ErrandCommands/Localization/{en,zh-Hans}.json`（`view.jira`、`jump.jira` 等）
- Test: `apps/macos/Tests/ErrandStoreTests/ViewIDJiraTests.swift`
- Test: `apps/macos/Tests/ErrandListTests/ListIconJiraTests.swift`

**Interfaces:**
- Consumes: 现有 ViewID/ListIcon/RowFormat/ListKind
- Produces: `ViewID.jira`（无参 case）；`description == "jira"`；`init?(key: "jira") == .jira`；`allowsManualOrder == false`、`allowsCreate == false`；`ListIcon.jira`（rawValue "jira"，`init?(.jira) == .jira`）；`RowFormat.listTitle(.jira, …)` 回本地化标题；`.jira` 的 ListKind == `.filtered`。

- [ ] **Step 1: 写失败测试**

```swift
func testJiraViewIDRoundTrip() { XCTAssertEqual(ViewID(key: "jira"), .jira); XCTAssertEqual(ViewID.jira.description, "jira") }
func testJiraIsReadOnly() { XCTAssertFalse(ViewID.jira.allowsCreate); XCTAssertFalse(ViewID.jira.allowsManualOrder) }
func testJiraIcon() { XCTAssertEqual(ListIcon(.jira), .jira); XCTAssertNotNil(ListIcon.jira.image(size: 16)) }
func testJiraTitleLocalized() { L10n.current = Localizer(languages: ["zh-Hans"]); XCTAssertFalse(RowFormat.listTitle(.jira, today: .today()).isEmpty) }
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cd apps/macos && swift test --filter ViewIDJiraTests && swift test --filter ListIconJiraTests`
Expected: FAIL（compile error：.jira 未定义）

- [ ] **Step 3: 实现**

ViewID 加 `case jira`＋description 分支＋init?(key:) 分支＋两个 allows 的 false 分支。ListIcon 加 `case jira`＋init?(_ view:) 分支＋一个 glyph（先看 Things 有没有类似「外部工单」图标；无则照 ListIcons 手绘 CG 路径风格画一个简洁的工单/标签字形，`symbol` 可 nil 走手绘）。RowFormat.listTitle 加 `.jira` 分支回 `localizer["view.jira"]`。KeyDispatcher 的 ListKind 映射把 `.jira` 归 `.filtered`。en/zh-Hans 加 `view.jira`（"Jira"/"Jira"）等键。**注意**：`SidebarModel.rebuild` 的 `ListIcon(view)!` 只对七个系统视图调用，`.jira` 不走那条强制解包（Task 8 单独构造 Item）。

- [ ] **Step 4: 跑测试确认通过**

Run: 同 Step 2
Expected: PASS

- [ ] **Step 5: 提交**

```bash
git add apps/macos/Sources/ErrandStore/Model.swift apps/macos/Sources/ErrandList/ListIcons.swift apps/macos/Sources/ErrandList/RowFormat.swift apps/macos/Sources/ErrandCommands/KeyDispatcher.swift apps/macos/Sources/ErrandCommands/Localization/en.json apps/macos/Sources/ErrandCommands/Localization/zh-Hans.json apps/macos/Tests/ErrandStoreTests/ViewIDJiraTests.swift apps/macos/Tests/ErrandListTests/ListIconJiraTests.swift
git commit -m "N50: ViewID.jira + ListIcon.jira + read-only/title plumbing"
```

---

### Task 7: Jira 列表渲染（JiraPresentation/.jira 行/JiraIssueView/loadPage 短路）

**Files:**
- Create: `apps/macos/Sources/ErrandList/JiraRows.swift`（`JiraPresentation`＋`JiraRows.rows`）
- Create: `apps/macos/Sources/ErrandList/JiraIssueView.swift`
- Modify: `apps/macos/Sources/ErrandList/TaskListModel.swift`（Row.Kind :52 加 `.jira`；Row 加 jira 字段；init :315-317 加 `jira: JiraPresentation = JiraPresentation()`；placeJira）
- Modify: `apps/macos/Sources/ErrandList/TaskListOrganize.swift`（loadPage :44 对 `.jira` 短路）
- Modify: `apps/macos/Sources/ErrandList/TaskListView.swift`（`jira` 属性＋订阅；cell factory :553 旁加 `.jira`；calendarPresentation 旁加 jiraPresentation；shouldSelectRow/pasteboard 已排除非 task）
- Modify: `apps/macos/Sources/ErrandCommands/Localization/{en,zh-Hans}.json`
- Test: `apps/macos/Tests/ErrandListTests/JiraListControllerTests.swift`
- Test: `apps/macos/Tests/ErrandListTests/JiraLookTests.swift`（AppLookHost）

**Interfaces:**
- Consumes: `JiraIssue`/`JiraIssuesProviding`（Task 3）、`ViewID.jira`（Task 6）、`CalendarPresentation`/`CalendarRows` 模式（CalendarRows.swift:12-57）、`TaskListModel.Row`
- Produces:
  - `public struct JiraPresentation: Sendable { public var issues: [JiraIssue]; public init(issues: [JiraIssue] = []) }`
  - `TaskListModel.Row.Kind.jira`；`Row.jira: JiraIssue?`、`jiraStatusColor: NSColor?`（或 Sendable 色值）
  - `TaskListController.jira: JiraIssuesProviding?`（didSet 订阅→refresh，照 calendar :164-173）
  - `JiraIssueView: NSView`（`configure(_ row: TaskListModel.Row)`、`onOpen: (() -> Void)?`；只读、无复选框、无选中；显示 key＋摘要＋状态色点＋到期）

- [ ] **Step 1: 写失败测试**（`FakeJira: JiraIssuesProviding`，照 FakeCalendar；`CoreTaskStore.inMemory`）

```swift
func testJiraViewShortCircuitsCore() throws {
    // loadPage(.jira, store) 返回空 ViewResult（不查核心）；model 经 jiraPresentation 注入行
}
func testJiraRowsRenderReadOnly() {
    // controller.jira = fake(issues:[…])；show(.jira)；model.rows 全是 .jira kind；shouldSelectRow==false；pasteboardWriterForRow==nil
}
func testJiraRowShowsKeySummaryStatusDue() { /* row.jira 字段正确；JiraIssueView.configure 后含 key/summary 文本 */ }
func testClickOpensIssue() { /* cell.onOpen → fake.opened 记录该 issue */ }
func testEmptyJiraShowsNotice() { /* issues==[] → 一个 notice 行（空态文案） */ }
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cd apps/macos && swift test --filter JiraListControllerTests`
Expected: FAIL

- [ ] **Step 3: 实现**

`loadPage`：`if view == .jira { return (ViewResult(view: .jira, title: "", sections: []), [:]) }`（核心不服务）。**已验证**：`title(of:)`（TaskListView.swift:1890，唯一对当前视图调 `store.query` 的地方）对 `.jira` 会落到 `core.view(key:"jira")`，FFI `view_key` 对未知键回 `unknown("view",s)` 优雅报错（`errand-ffi/src/lib.rs:1843-1848`，不 panic）→`try?`→nil→回退 `RowFormat.listTitle(.jira)`（Task 6）。**不要改 CoreTaskStore**；`.jira` 的行数据由 loadPage 短路、标题由现有回退兜住。`TaskListModel.init` 加 `jira` 参数，末尾 `placeJira(jira)`：`if view == .jira { rows = JiraRows.rows(jira.issues, section: .plain) }`（空则一个 notice 行）。`JiraRows.rows` 照 `CalendarRows.rows`：`Row(id: "jira:\(issue.key)", title: issue.summary)`，`kind = .jira`，`row.jira = issue`，状态色点按 statusCategory（new/indeterminate/done）。`TaskListView` 加 `jira` 属性（didSet 订阅照 calendar）＋`jiraPresentation`（`currentView == .jira` 时取 `jira.issues()`）传入 model；cell factory 加 `.jira` 分支造 `JiraIssueView`，`onOpen → jira?.open(issue)`。`JiraIssueView` 视觉先量 AppLookHost、照 Things 风格与 CalendarEventView（行高/对齐/状态点）。

- [ ] **Step 4: 跑测试确认通过＋Look 测试**

Run: `cd apps/macos && swift test --filter JiraListControllerTests && swift test --filter JiraLookTests`
Expected: PASS（Look 测试经 AppLookHost；报告跳过项）

- [ ] **Step 5: 提交**

```bash
git add apps/macos/Sources/ErrandList/JiraRows.swift apps/macos/Sources/ErrandList/JiraIssueView.swift apps/macos/Sources/ErrandList/TaskListModel.swift apps/macos/Sources/ErrandList/TaskListOrganize.swift apps/macos/Sources/ErrandList/TaskListView.swift apps/macos/Sources/ErrandCommands/Localization/en.json apps/macos/Sources/ErrandCommands/Localization/zh-Hans.json apps/macos/Tests/ErrandListTests/JiraListControllerTests.swift apps/macos/Tests/ErrandListTests/JiraLookTests.swift
git commit -m "N50: Jira read-only list — presentation, row kind, JiraIssueView, loadPage short-circuit"
```

---

### Task 8: 侧边栏条件入口＋本地偏好→侧边栏接线

**Files:**
- Modify: `apps/macos/Sources/ErrandSidebar/SidebarModel.swift`（init :87 加 `jiraEnabled: Bool = false`；rebuild :251-302 条件插入 Jira Item）
- Modify: `apps/macos/Sources/ErrandSidebar/SidebarViews.swift`（SidebarController：持有 jiraEnabled 来源＋订阅 JiraService.onStatus→reload；reload :235-246 传入 jiraEnabled）
- Modify: `apps/macos/Sources/ErrandCommands/Localization/{en,zh-Hans}.json`（侧边栏标题键）
- Test: `apps/macos/Tests/ErrandSidebarTests/SidebarJiraTests.swift`

**Interfaces:**
- Consumes: `ViewID.jira`/`ListIcon.jira`（Task 6）、`JiraService`（Task 5）、`SidebarSnapshot`/`SidebarModel.Item`
- Produces: `SidebarModel.init(snapshot:collapse:today:jiraEnabled:)`；rebuild 在 `jiraEnabled` 时追加一个固定组 `[Item(view: .jira, title: …, count: nil, depth: 0, progress: nil, isCollapsed: false, icon: .jira)]`（**不**走 `system(_:)` 的 `ListIcon(view)!`/`systemTitles[view]!` 强制解包——单独构造）；`SidebarController` 订阅 JiraService 状态变更→reload。

- [ ] **Step 1: 写失败测试**

```swift
func testJiraHiddenWhenDisabled() {
    let m = SidebarModel(snapshot: snap, collapse: c, jiraEnabled: false)
    XCTAssertFalse(m.items.contains { $0.view == .jira })
}
func testJiraShownWhenEnabled() {
    let m = SidebarModel(snapshot: snap, collapse: c, jiraEnabled: true)
    XCTAssertTrue(m.items.contains { $0.view == .jira })   // Review Focus 5
}
func testToggleRebuildsSidebar() {
    // SidebarController 接 fake JiraService；setEnabled(true)→onStatus→reload→items 出现 .jira；false→消失（不经核心变更）
}
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cd apps/macos && swift test --filter SidebarJiraTests`
Expected: FAIL

- [ ] **Step 3: 实现**

`SidebarModel` 存 `jiraEnabled`，rebuild 末尾按条件把 Jira 组拼进 `fixed`/`rows`（照 trash 的条件插入 :278，但 trash 看 snapshot.trashCount，Jira 看 jiraEnabled）。Jira Item 单独构造（title 用本地化键，icon `.jira`，count nil）。`SidebarController.init` 加 `jira: JiraService?` 参数，`jira?.onStatus` 追加一个回调→`reload()`（与现有 store.subscribe 并存）；`reload()` 读 `jira?.isEnabled ?? false` 传给 `model.update`/init。**这是本地偏好→侧边栏的新接线**（现有只有 store-driven 与 calendar→list 两条，无 prefs→sidebar）。

- [ ] **Step 4: 跑测试确认通过**

Run: `cd apps/macos && swift test --filter SidebarJiraTests`
Expected: PASS

- [ ] **Step 5: 提交**

```bash
git add apps/macos/Sources/ErrandSidebar/SidebarModel.swift apps/macos/Sources/ErrandSidebar/SidebarViews.swift apps/macos/Sources/ErrandCommands/Localization/en.json apps/macos/Sources/ErrandCommands/Localization/zh-Hans.json apps/macos/Tests/ErrandSidebarTests/SidebarJiraTests.swift
git commit -m "N50: conditional Jira sidebar entry + local-prefs→sidebar wiring"
```

---

### Task 9: 设置页 Jira tab

**Files:**
- Modify: `apps/macos/Sources/ErrandApp/SettingsWindow.swift`（init :93-97 加 `jira: JiraService? = nil`；tab :120 后加 Jira tab；jiraPane()；refreshJira()；字段 actions）
- Modify: `apps/macos/Sources/ErrandCommands/Localization/{en,zh-Hans}.json`（settings.tab.jira 等）
- Test: `apps/macos/Tests/ErrandAppTests/JiraSettingsTests.swift`

**Interfaces:**
- Consumes: `JiraService`/`JiraPreferences`/`JiraStatus`（Task 3/5）、`SecretStore`（Task 1）、`pane(_:)` :601-612、`item(_:_:_:)` :142-150、calendarPane 模式 :445-487
- Produces: SettingsWindowController 加 `jira` 参数；Jira tab（identifier `settings.tab.jira`，symbol "ticket"）；jiraPane＝enabled 开关＋site/email NSTextField＋token NSSecureTextField＋jql 多行 NSTextView＋「验证/刷新」按钮＋状态行；token 写 Keychain（`secrets.set(token, service:"jira", account:"token")`），非秘密写 JiraPreferences。

- [ ] **Step 1: 写失败测试**（照 CalendarSettingsTests，fake JiraService）

```swift
func testJiraTabExists() { /* tabs 含 identifier settings.tab.jira */ }
func testFieldsPersistToPreferences() { /* 填 site/email/jql → JiraPreferences 读到 */ }
func testTokenGoesToKeychainNotDefaults() { /* 填 token → secrets.get 有值；UserDefaults 无 token 明文 */ }
func testStatusRowReflectsServiceStatus() { /* service.status=.error(msg) → 状态行含 msg；.ready → 含计数 */ }
func testVerifyTriggersReload() { /* 点验证 → service.reload 被调 */ }
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cd apps/macos && swift test --filter JiraSettingsTests`
Expected: FAIL

- [ ] **Step 3: 实现**

照 calendarPane 的 stack-view 模式（`pane(views)`）。enabled 开关→`jira?.setEnabled`＋写偏好＋触发侧边栏（Task 8 接线）。site/email/jql 编辑→写 JiraPreferences。token 编辑→写 SecretStore（**不**写 defaults）。验证按钮→`jira?.reload()`。状态行随 `jira?.onStatus` 刷新（照 refreshCalendar）。select(tab:) 对 jira tab 调 refreshJira。

- [ ] **Step 4: 跑测试确认通过**

Run: `cd apps/macos && swift test --filter JiraSettingsTests`
Expected: PASS

- [ ] **Step 5: 提交**

```bash
git add apps/macos/Sources/ErrandApp/SettingsWindow.swift apps/macos/Sources/ErrandCommands/Localization/en.json apps/macos/Sources/ErrandCommands/Localization/zh-Hans.json apps/macos/Tests/ErrandAppTests/JiraSettingsTests.swift
git commit -m "N50: Jira settings tab — site/email/token(Keychain)/JQL + status"
```

---

### Task 10: 应用接线（工厂/构造/注入/DayClock/关闭）

**Files:**
- Modify: `apps/macos/Sources/ErrandApp/ErrandApplication.swift`（AppServices :32-50 加 `jira` 工厂；属性 :76 旁加 `jira`；构造 :177-182 旁；wire :496 旁注入 list.jira＋sidebar.jira；dayClockEvent :652 旁加 `jira?.clock(event)`；settings :669-672 传 jira；shutdown :709 旁）
- Test: `apps/macos/Tests/ErrandAppTests/JiraWiringTests.swift`

**Interfaces:**
- Consumes: `JiraService`/`JiraRestStore`/`JiraPreferences`（Task 3/4/5）、`KeychainSecretStore`/`RetryingHTTPClient`/`URLSessionHTTPClient`（Task 1/2）、`AppServices.calendars` 模式 :43、DayClock `SystemEvent`
- Produces: `AppServices.jira: (URL?) -> JiraService`（默认 `{ JiraService(store: JiraRestStore(http: RetryingHTTPClient(inner: URLSessionHTTPClient()), secrets: KeychainSecretStore(), preferences: JiraPreferences(library: $0)), preferences: JiraPreferences(library: $0)) }`）；`ErrandApplication.jira: JiraService?`；wire 注入 `window.list.jira = jira`＋sidebar controller jira；dayClockEvent 加 `jira?.clock(event)`。

- [ ] **Step 1: 写失败测试**

```swift
func testServicesFactoryBuildsJira() { /* AppServices().jira(nil) 非 nil，isEnabled 默认 false */ }
func testDayClockTickDrivesJira() { /* 注入 fake jira；dayClockEvent(.tick) → jira.clock 被调（.wake 强制） */ }
func testWireInjectsListAndSidebar() { /* wire(window) 后 window.list.jira === app.jira */ }
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cd apps/macos && swift test --filter JiraWiringTests`
Expected: FAIL

- [ ] **Step 3: 实现**

照 calendar 的接线逐处加 jira：AppServices 工厂、属性、构造（`library == standard ? nil : library`）、wire 注入 list＋sidebar、dayClockEvent `.tick/.wake/.timeZoneChanged` 调 `jira?.clock(event)`、settings 传 `jira: jira`、shutdown 无需特别停（JiraService 无定时器，靠 DayClock 驱动）。`--smoke` 跳过真实构造（照 calendar）。

- [ ] **Step 4: 跑测试确认通过＋全套**

Run: `cd apps/macos && swift test --filter JiraWiringTests`，然后全套 `scripts/swift-test.sh`（两次）、`scripts/csharp-binding-smoke.sh`、`scripts/app-smoke.sh`、`cd core && cargo test --no-fail-fast`＋clippy＋fmt。
Expected: 全绿（核心/契约不变；报告跳过的显示用例）

- [ ] **Step 5: 提交**

```bash
git add apps/macos/Sources/ErrandApp/ErrandApplication.swift apps/macos/Tests/ErrandAppTests/JiraWiringTests.swift
git commit -m "N50: wire Jira into AppServices, windows, sidebar, DayClock"
```

---

## 留给建造者

- JiraIssueView 精确视觉（行高、状态色点、到期排版）——先量 AppLookHost、照 Things 与 CalendarEventView。
- ListIcon.jira 的具体字形（Things 无直接对应时手绘 CG 路径）。
- Keychain accessibility 常量、SecItem query 细节。
- 轮询间隔/翻页上限常量（默认 300s / 200 条）。
- 本地化文案 zh-Hans＋en。
- 真实 Jira 端到端验证依赖用户提供 site/email/API token/JQL；建造期用 fake HTTPPerforming，不真连。