# N50：Jira 只读集成的数据层＋共享基础设施（计划 1 的 Task 1–5）

分支 `w-n50`，基线 main `9285f96`。**只做数据层**：契约（ErrandStore）、数据源与共享基础设施（ErrandPlatform）、
服务（ErrandApp）。**Task 6–10 留给 N51**（ViewID/ListIcon、列表渲染、侧边栏、设置页、应用接线），
所以这一轮结束时 Jira 还没有接进应用：没有新的界面、没有新的字符串、没有新的图标。

核心一行没改：Rust schema、FFI 契约、`CoreTaskStore`、契约样例（`core/fixtures/`）零改动；
`TaskListView`/`TaskListModel`/`SidebarModel`/`SettingsWindow`/`ErrandApplication`/`Model.swift`/`ListIcons.swift`
一个字节都没动。外部工单不入库、不同步、不参与计数/角标/小组件——它们连核心查询都进不去，因为这一层根本不碰核心。

提交（5 个，一个任务一个）：

| 提交 | 任务 |
|---|---|
| `e5db3a6` | Task 1 Keychain 秘密存储 |
| `8234fd5` | Task 2 HTTP 客户端＋退避 |
| `bd2945e` | Task 3 Jira 契约＋偏好 |
| `07b61b8` | Task 4 JiraRestStore |
| `d025802` | Task 5 JiraService |

## 先查 Things 怎么做的

N50 没有任何 UI：不新建视图、不改行高、不加字符串、不画图标，所以没有要对照 Things 的新界面，
也不需要 AppLookHost 截图（`swift test` 外观 ≠ Errand.app 这条对这一轮不适用，因为没有外观）。
`docs/things-reference/README.md` 里的判据都是「界面长什么样、手势怎么响应」；这一轮交付的是它下面的数据。
**N51 画 `JiraIssueView` 之前必须先看 Things 参照并用 AppLookHost 量**（计划里 Task 7 已写明）。
唯一照 Things 的语义决定：功能默认关（`enabled` 默认 false），和日历一样要先在设置里打开。

## 各任务交付了什么

### Task 1 — `ErrandPlatform/SecretStore.swift`

API token 这类秘密存 Keychain。这是对日历偏好 UserDefaults 模式的**有意偏离**：日历没有秘密，
token 不能明文进 UserDefaults，更不能进会随库同步/备份的核心 settings 表。

```swift
public protocol SecretStore: AnyObject {
    func set(_ secret: String, service: String, account: String) throws   // upsert
    func get(service: String, account: String) -> String?
    func delete(service: String, account: String) throws                  // 删不存在的算成功
}
public final class InMemorySecretStore: SecretStore      // 测试/预览用
public final class KeychainSecretStore: SecretStore      // SecItem，kSecClassGenericPassword
public enum SecretStoreError: Error, Equatable { case unexpectedStatus(OSStatus) }
```

`KeychainSecretStore`：`SecItemAdd` 遇 `errSecDuplicateItem` 改 `SecItemUpdate`；读取 `SecItemCopyMatching`
＋`kSecReturnData`＋`kSecMatchLimitOne`；删除 `SecItemDelete`，`errSecItemNotFound` 视为成功；
可访问性 `kSecAttrAccessibleAfterFirstUnlock`（锁屏后后台轮询也要能拿到 token）。
query 字典只含 `kSecClass/kSecAttrService/kSecAttrAccount`。

### Task 2 — `ErrandPlatform/HTTPClient.swift`

本应用的**第一个** HTTP 客户端（此前仓库里没有任何 URLSession 代码）。Jira 和将来的 Teams 共用。

```swift
public struct HTTPResponse: Sendable {
    public let status: Int; public let headers: [String: String]; public let body: Data
    public func value(forHeader name: String) -> String?   // 大小写无关
    public var isSuccess: Bool
}
public protocol HTTPPerforming: Sendable { func send(_ request: URLRequest) async throws -> HTTPResponse }
public final class URLSessionHTTPClient: HTTPPerforming    // init(session: URLSession = .shared)
public enum HTTPError: Error, Equatable { case invalidResponse }
public enum RetryPolicy {
    public static let maxBackoff: TimeInterval = 30
    public static func delay(for response: HTTPResponse, attempt: Int, maxAttempts: Int = 4) -> TimeInterval?
}
public final class RetryingHTTPClient: HTTPPerforming      // init(inner:maxAttempts:wait:)
```

- `URLSessionHTTPClient` 把头名规范化成小写；网络错误原样抛（`URLError`），由上层映射。
- `RetryPolicy.delay` 是纯函数：**只有 429** 才回等待秒数；`Retry-After` 支持秒数和 RFC1123 HTTP-date
  （`en_US_POSIX`/GMT），过去的时刻和负数都夹到 0；没有这个头就指数退避 `min(2^attempt, 30)`；
  `attempt >= maxAttempts` 回 nil。
- `RetryingHTTPClient`：`maxAttempts` 是**总共发几次**（默认 4），最后一次失败后不再等；
  放弃时把最后一次响应原样交回上层。400/401/500 一次都不重试。`wait` 可注入（测试记录等了多久，不真睡）。
- 与计划的签名差别：`delay` 多一个带默认值的 `maxAttempts` 参数（计划里 maxAttempts 只在客户端上，
  纯函数无从知道上限）；`wait` 标了 `@Sendable`（Swift 6 严格并发要求，类是 Sendable）。
  计划里的调用写法 `RetryPolicy.delay(for: r, attempt: 0)` 原样可用。

### Task 3 — `ErrandStore/JiraIssues.swift` ＋ `ErrandPlatform/JiraPreferences.swift`

```swift
public struct JiraIssue: Hashable, Sendable, Identifiable {
    public let id, key, summary, statusName, statusCategory: String
    public let assignee: String?; public let dueDate: LocalDay?
    public let priority, issueType, projectKey: String?      // memberwise init，可选参数默认 nil
}
@MainActor public protocol JiraIssueStore: AnyObject { var isConfigured: Bool { get }; func fetchIssues() async throws -> [JiraIssue] }
@MainActor public protocol JiraIssuesProviding: AnyObject {
    func issues() -> [JiraIssue]
    func subscribe(_ handler: @escaping () -> Void) -> UInt64
    func unsubscribe(_ token: UInt64)
    func open(_ issue: JiraIssue)
    func listOpened()
}
public enum JiraStatus: Equatable, Sendable { case disabled, needsConfiguration, loading, ready(count: Int), error(String) }
public enum JiraError: Error, Equatable { case notConfigured, http(status: Int, message: String), decoding(String), network(String)
    public var userMessage: String }
```

`JiraError.userMessage`：401/403 → 凭证失效/重新登录提示；**400 → 原样透传 Jira 的 `errorMessages`**；
429 → 限流说明；其余 → 带状态码/细节的通用提示。

`JiraPreferences` 逐字照 `CalendarPreferences`：`UserDefaults` ＋ 试用库 SHA256 前缀（12 字节 → 24 hex，`lib-<digest>/`），
`nonmutating set`，键 `jira.enabled/jira.site/jira.email/jira.jql`，`enabled` 默认 false，字符串默认空。
**这里没有 token**。额外加了一个计算属性 `siteHost`：去空白、去 `https://`/`http://`、去末尾斜杠——
REST 数据源和 browse 链接共用同一份规范化，避免两处各写一遍。

### Task 4 — `ErrandPlatform/JiraRestStore.swift`

```swift
@MainActor public final class JiraRestStore: JiraIssueStore {
    public static let secretService = "jira"      // 设置页写 token 时用同一对常量
    public static let secretAccount = "token"
    public init(http: HTTPPerforming, secrets: SecretStore, preferences: JiraPreferences, pageLimit: Int = 200)
    public var isConfigured: Bool
    public func fetchIssues() async throws -> [JiraIssue]
}
```

- `POST https://<siteHost>/rest/api/3/search/jql`（旧 `/search` 已废弃）；请求体
  `{jql, maxResults: min(100, pageLimit), fields: [summary,status,assignee,duedate,priority,issuetype,project], nextPageToken?}`。
  **fields 显式列全**，否则 Jira 只回 id。
- 认证 preemptive Basic：`"Basic " + base64(email:token)`，没有挑战握手。
- 翻页：`isLast == true` 停；累计 ≥ `pageLimit` 停并截断；另外三种情况也停——没有 `nextPageToken`、
  token 和上一页相同（服务器卡住）、这一页是空的。**没有 total，所以上限是唯一的兜底**。
- `isConfigured` = siteHost/email/jql 都非空（去空白后）且 Keychain 里的 token 非空；不满足时
  `fetchIssues()` 抛 `JiraError.notConfigured`，**一个请求都不发**。
- 错误映射：非 2xx → `JiraError.http(status, errorMessages joined ?? errors 字典 ?? HTTPURLResponse.localizedString)`；
  JSON 解不动 → `.decoding`；网络错误 → `.network`。400/401 不重试（连续失败会触发 Jira 的 CAPTCHA），429 走退避。
- 退避包一层 `RetryingHTTPClient`；**调用方已经包过就不再包**（`http is RetryingHTTPClient` 判断），
  否则两层会把尝试次数乘起来。N51 按计划传 `RetryingHTTPClient(inner: URLSessionHTTPClient())` 是安全的。
- `duedate` 用 `DateFormatter`（`yyyy-MM-dd`，UTC，`en_US_POSIX`，非宽松）解析成 `LocalDay?`：纯日期，不带时刻。

### Task 5 — `ErrandApp/JiraService.swift`

```swift
@MainActor public final class JiraService: JiraIssuesProviding {
    public init(store: JiraIssueStore, preferences: JiraPreferences,
                now: @escaping () -> Date = Date.init, pollInterval: TimeInterval = 300)
    public let preferences: JiraPreferences
    public private(set) var status: JiraStatus
    public var onStatus: (() -> Void)?
    public var openURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    public var log: (String) -> Void = { ErrandApplication.log($0) }
    public func issues() -> [JiraIssue]
    public func subscribe(_:) -> UInt64 ; public func unsubscribe(_:)
    public func open(_ issue: JiraIssue) ; public func browseURL(_ issue: JiraIssue) -> URL?
    public func listOpened() ; public func dayChanged() ; public func clock(_ event: SystemEvent)
    public var isEnabled: Bool ; public func setEnabled(_ on: Bool)
    public func reload()                  // 排一次取数就返回（界面/按钮用）
    public func reloadAndWait() async     // 取数本身，要等它取完就 await 这个
}
```

- **F3（Review Focus 1）**：取数失败**保留上次缓存**，只把 `status` 设成 `.error(userMessage)`；
  `cache` 是 `[JiraIssue]?`，nil 才代表「从来没成功过」，那时才是空态。失败不弹登录、不跳浏览器、不狂重试。
- `issues()`：`enabled` 关着回空；否则回缓存（同步读，网络绝不阻塞主线程）。
- `open`：`https://<siteHost>/browse/<KEY>` 经注入的 `openURL`；key 做百分号转义；站点没填就什么都不做
  （**不做任何兜底跳转**，不启动别的应用）。
- `clock`：`.tick` 距上次取数 ≥ `pollInterval`（默认 300 秒）才取；`.launch`/`.wake`/`.timeZoneChanged` 立刻取；
  关着的时候什么都不做。**失败也记 `lastFetch`**，所以下一次 tick 仍要等满间隔。
- `setEnabled`：写偏好 → 更新 status → 通知；打开时排一次取数，关闭时 status `.disabled` 但**留着缓存**
  （重新打开先看到上次的，再刷新）。
- 同一时刻只跑一次取数（`fetching` 标志）：打开列表和 tick 撞一起时不发两遍请求。
- 与计划的签名差别：计划只写了 `func reload()`。这里拆成 `reload()`（同步排队，照 CalendarService 的用法）
  ＋ `reloadAndWait() async`（真正的取数）。测试和「验证按钮要等结果」的地方 await 后者，界面用前者。

## Review Focus：每条钉在哪、revert-check 看到了什么

计划要求 1–4 每条都要有测试钉住。做法都是：改坏一处 → 跑 → 看红 → 原样恢复 → 再看绿。

| # | 风险 | 测试 | 改坏什么 → 看到什么红 |
|---|---|---|---|
| 1 | 401 凭证失效 | `JiraServiceTests.testFailureKeepsCacheAndSetsError`、`testFailureWithNoCacheIsEmpty`、`testFailureNeverOpensABrowserOrLogin`、`testFailureNotifiesSubscribers` | ① catch 里加 `cache = nil` → `[] ≠ ["PROJ-1"]`（「凭证过期也照常显示上次的数据」）；② catch 里改成 `.ready(count:)` → 「状态应该是 .error，实际 ready(count: 1)」，无缓存那条也红 |
| 2 | JQL 400 | `JiraRestStoreTests.test400ThrowsServerMessage`（＋`JiraIssuesTests.testBadRequestPassesServerMessageThrough`） | ① 400 改成 `continue`（重试）→「400 应该抛错」＋`callCount 2 ≠ 1`；② `serverMessage` 改成固定「请求有误」→ 透传断言红；③ `JiraError.userMessage` 去掉 400 分支 → 契约测试红 |
| 3 | 429 限流 | `HTTPClientTests.testRetryPolicyParsesRetryAfterSeconds`/`ParsesHTTPDate`/`GivesUpAtMax`/`FallsBackToExponentialWithoutHeader`/`RetryingClientGivesUpAfterMaxAttempts`/`DoesNotRetry400`/`DoesNotRetry401`，`JiraRestStoreTests.test429BacksOffThenSucceeds` | ① 把「只有 429」放宽成「非 200」→ 400/401 的重试测试全红（`callCount 2 ≠ 1`）；② 忽略 `Retry-After` 头 → 等待序列变成 `[1,2,4]` 而不是 `[1,1,1]`，HTTP-date 那条也红 |
| 4 | 翻页死循环 | `JiraRestStoreTests.testPaginatesUntilIsLast`、`testIsLastStopsEvenWhenATokenComesBack`、`testStopsAtPageLimit`、`testStopsWhenServerRepeatsTheSameToken`、`testStopsWhenPageIsEmpty` | ① 去掉 `while collected.count < pageLimit` → 21 次请求（脚本耗尽才停）而不是 3 次；② 去掉 `isLast` 分支 → 带着 token 的最后一页仍被翻页，`callCount 2 ≠ 1` |

另外几个 revert-check（不是 Review Focus，但同样钉住了硬约束）：

- `fields` 只留 `["summary"]` → `testSendsExplicitFieldsAndBasicAuth` 红（Jira 会只回 id）。
- `InMemorySecretStore.set` 改成「已存在就不覆盖」→ 三条 upsert 断言红。
- `JiraPreferences.enabled` 默认改成 true、库前缀改成空 → 默认关与试用库隔离两组断言红。
- `browseURL` 写成 `/issues/<KEY>` → `testOpenRoutesToBrowser` 红。
- `clock(.tick)` 不看间隔 → `testTickRespectsPollInterval` 红（`2 ≠ 1`）。

每次 revert-check 之后都原样恢复并重新跑绿，恢复后的绿在下面「验证」里。

## 测试清单（新增 66 个用例）

| 文件 | 用例数 | 覆盖 |
|---|---|---|
| `Tests/ErrandPlatformTests/SecretStoreTests.swift` | 4 | 存取删往返、upsert、service/account 隔离、协议契约、空串与 Unicode |
| `Tests/ErrandPlatformTests/HTTPClientTests.swift` | 13 | Retry-After 秒数/HTTP-date/垃圾值、指数退避与 30 秒上限、上限放弃、400/401 不重试、网络错误不重试、头大小写无关、URLSession 转换（本地 URLProtocol 桩，不出网） |
| `Tests/ErrandStoreTests/JiraIssuesTests.swift` | 6 | 值语义/Identifiable/Hashable、可选字段、错误文案（401 凭证、400 透传）、JiraStatus 相等 |
| `Tests/ErrandPlatformTests/JiraPreferencesTests.swift` | 7 | 默认关、字符串默认空、往返、nonmutating set、库前缀隔离、defaults 里没有 token、siteHost 规范化 |
| `Tests/ErrandPlatformTests/JiraRestStoreTests.swift` | 17 | 字段映射与 duedate、缺失字段、空结果、请求形状（URL/POST/Basic/显式 fields/maxResults）、站点带 scheme、翻页四种终止、400/401/500/429/坏 JSON、未配置不发请求 |
| `Tests/ErrandAppTests/JiraServiceTests.swift` | 19 | 关着回空、成功填缓存、失败保留缓存＋报错、无缓存才空、失败不弹浏览器、失败通知订阅者、未配置态、恢复后替换缓存、open 路由、订阅/退订、tick 间隔、wake/时区/launch 强制、自定义间隔、dayChanged/listOpened、reload 排队、setEnabled 通知与落盘 |

计划把契约测试放在 `Tests/ErrandStoreTests/`，但仓库里**原本没有这个测试目标**（ErrandStore 的值类型测试
一直散在 ErrandListTests 里）。这次照计划新建了 `ErrandStoreTests` 目标（`Package.swift` +2 行，只依赖 ErrandStore），
N51 的 `ViewIDJiraTests` 可以直接放进去。这是这一轮唯一一处 Package.swift 改动。

## 给 N51 的接口约定（照抄即可）

- 构造链（计划 Task 10 的工厂）：
  `JiraService(store: JiraRestStore(http: RetryingHTTPClient(inner: URLSessionHTTPClient()), secrets: KeychainSecretStore(), preferences: JiraPreferences(library: lib)), preferences: JiraPreferences(library: lib))`。
  `JiraRestStore` 不会重复包退避。
- 设置页写 token：`secrets.set(token, service: JiraRestStore.secretService, account: JiraRestStore.secretAccount)`
  （就是 `"jira"` / `"token"`）。**不要**写进 `JiraPreferences` 或核心 settings。
- 设置页状态行读 `service.status`（`JiraStatus`），并挂 `service.onStatus`；`.error(msg)` 里的 msg 已经是可显示的文案。
- 「验证/刷新」按钮：`service.reload()`；要等结果就 `await service.reloadAndWait()`。
- 列表：`TaskListController.jira` 接 `JiraIssuesProviding`（`issues()/subscribe/unsubscribe/open/listOpened`）。
- 侧边栏显隐：`service.isEnabled`（就是 `preferences.enabled`），开关走 `service.setEnabled(_:)`，
  它已经会 `onStatus?()`，Task 8 的「本地偏好 → 侧边栏」接线挂这里。
- DayClock：`dayClockEvent` 里加 `jira?.clock(event)`；跨日另有 `jira?.dayChanged()`。
- **本地化留给 N51**：这一轮没有加任何 L10n 键（没有界面用它们，加了会被 `scripts/unused-l10n-keys.py` 判成死键）。
  `JiraError.userMessage` 目前是中文兜底文案（ErrandStore 不依赖 ErrandCommands，够不到 L10n）；
  N51 的设置页应当按 `JiraStatus`/`JiraError` 分支接 `en`/`zh-Hans` 两份字符串，`.http(400, msg)` 那一支仍要原样透传 Jira 的消息。

## 验证

全部命令都实际跑过，结果如下（两次全套 Swift 测试都绿）。

| 命令 | 结果 |
|---|---|
| `cd core && cargo test --no-fail-fast` | **753 passed / 0 failed**（63 个测试二进制），核心零改动 |
| `cargo clippy --all-targets -- -D warnings` | 干净，无警告 |
| `cargo fmt --check` | 干净，无输出 |
| `scripts/swift-test.sh`（第 1 次） | **1702 tests, 0 failures, 67 skipped**（218.8s 最长的那个目标） |
| `scripts/swift-test.sh`（第 2 次） | **1702 tests, 0 failures, 67 skipped**，跳过名单与第一次逐条相同 |
| `scripts/csharp-binding-smoke.sh` | **58 passed / 58**，契约样例零改动 |
| `scripts/app-smoke.sh` | `app smoke: ok`（签名校验、写入/复跑、后台启动、第二实例交接、并排两个库、重启恢复窗口） |

新增的 66 个用例在两次全套里都跑到了：`SecretStoreTests` 4、`HTTPClientTests` 13、`JiraIssuesTests` 6、
`JiraPreferencesTests` 7、`JiraRestStoreTests` 17、`JiraServiceTests` 19。

**跳过的 67 个（按名字）**：65 个是 `*ShotProbe` 截图探针，只有设了对应环境变量才跑
（`ERRAND_ALLPROJECTS_SHOTS`、`ERRAND_ANCHOR_SHOTS`、`ERRAND_BADGE_SHOTS`、`ERRAND_APPINTENTS_SHOTS` 等），
本来就不在常规轮次里；另外两个是
`ErrandAppTests.DisplayGuardTests.testTheSkipCarriesTheReason`（**反过来**的守卫：只有显示器不可用时才检查，
这次显示器一直醒着所以跳过）和 `ErrandAppTests.JumpStartScreenshot.testCaptureLightAndDark`（要 `ERRAND_SCREENSHOT_DIR`）。
**没有任何等行高/动画的用例被跳过**：两次跑都按要求每 10 秒 `caffeinate -u -t 1` 保持显示器唤醒
（`caffeinate -d` 无效这条照办）。

### Keychain 真实路径（计划说交给 app-smoke／trial，这里补了一次一次性探针）

N50 还没接线，`app-smoke.sh` 跑的构建里根本不会碰 Keychain，所以「真实路径由冒烟验证」这一轮实际上验不到。
为了不交一份没验过的 SecItem 实现，另跑了一个**临时探针**（`KeychainProbeTests`，跑完即删，**没有提交**）：
用独立的 service 名 `errand-n50-probe` 做 add → get → 再 set（走 `errSecDuplicateItem` → `SecItemUpdate`）→ get →
delete → get 为 nil → 再 delete（`errSecItemNotFound` 当成功）。结果 **1 test, 0 failures, 0.051s**，
没有弹任何钥匙串授权框；`defer` 里的 delete 把探针项删干净了，用户钥匙串里不留东西，也没碰任何真实项。
这条证据说明 `KeychainSecretStore` 的三个 SecItem 分支都通；单测里仍然只测假实现（探针不进仓库）。

### revert-check 之后的恢复

上面每一处改坏都当场原样恢复，并重新跑绿（`SecretStoreTests` 4、`HTTPClientTests` 13、`JiraIssuesTests` 6、
`JiraPreferencesTests` 7、`JiraRestStoreTests` 17、`JiraServiceTests` 19 全绿），随后的两次全套也全绿。
工作区干净，没有留下任何被改坏的源码。

## 没做的（明确留给 N51）

Task 6 `ViewID.jira`/`ListIcon.jira`/标题与只读 plumbing、Task 7 列表渲染与 `JiraIssueView`、
Task 8 侧边栏条件入口、Task 9 设置页 Jira tab、Task 10 应用接线。**因此 Jira 现在还进不了应用**：
`ErrandApplication` 里没有 jira 属性，侧边栏没有入口，设置页没有 tab。这一轮交付的是可以单独测的数据层。
