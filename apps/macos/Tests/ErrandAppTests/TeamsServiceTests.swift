// N53 Task 5：TeamsService——Teams 会议的应用层接线（CalendarEventsProviding）。
// 三条拍板的语义在这里钉住：
//   F1 显示范围与日历完全一致（今天/计划/明天/任意日期页，含过去）：窗口外的那一天按需补抓再刷新；
//      **防重入**（fetchedDays/inFlight）——否则 fetch→onChange→刷新→events(on:) 会无限循环（Review Focus 4）。
//   F2 登录只由设置页按钮显式触发：setEnabled/dayListOpened/events/clock 都不许开浏览器。
//   F3 取数失败保留上次缓存＋status = .error，只有从来没抓成功过才是空态；失败也不自动弹登录。
// 全部用假的数据源和假的登录：不出网、不开浏览器、不碰用户的钥匙串。

import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp

/// 假的 Teams 数据源（照 FakeCalendarStore）：同步读缓存、可控的 fetch（成功／失败／挂起）、记下每次抓的范围。
@MainActor
final class FakeTeamsStore: TeamsEventStoring {
    /// 登录了才有权限（真的 TeamsGraphStore 就是这样算的）。
    var loggedIn = true
    var access: CalendarAccess { loggedIn ? .granted : .notDetermined }
    /// 服务器那边的会议（抓得到的）。读的是缓存，不是它——照真的数据源。
    var stored: [CalendarEvent] = []
    var links: [String: URL] = [:]
    var failure: Error?
    /// 抓回来的（按范围合并，别的天留着）。
    private var cache: [CalendarEvent] = []
    /// 挂起 fetch：测试放行之前不返回（用来钉住「正在抓的时候不再发一遍」）。
    var holds = false
    private var gate: CheckedContinuation<Void, Never>?
    private(set) var ranges: [(from: Date, to: Date)] = []
    /// requestAccess 会开浏览器：服务一次都不该调它（F2）。
    private(set) var accessRequests = 0
    private var handler: (() -> Void)?

    var fetches: Int { ranges.count }
    /// 放行时已经被取消的那几趟（N73）。
    private(set) var cancelled = 0

    func requestAccess() async -> CalendarAccess {
        accessRequests += 1
        return access
    }

    func calendars() -> [CalendarInfo] {
        [CalendarInfo(id: GraphCalendar.id, title: GraphCalendar.title,
                      color: GraphCalendar.color, sourceTitle: "Microsoft Teams")]
    }

    func events(from: Date, to: Date) -> [CalendarEvent] {
        guard access.allowsReading else { return [] }
        return cache.filter { $0.start < to && $0.end > from }
    }

    func onChange(_ handler: @escaping () -> Void) { self.handler = handler }

    func fetch(from: Date, to: Date) async throws {
        ranges.append((from, to))
        if holds { await withCheckedContinuation { gate = $0 } }
        if Task.isCancelled { cancelled += 1 }
        // 失败原样抛，缓存一个字节不动、也不通知（真的数据源就是这样，F3 的上半截）。
        if let failure { throw failure }
        merge(from: from, to: to)
        handler?()
    }

    /// 只替换这次抓的范围（照 TeamsGraphStore）：窗口外补抓不清掉已抓的窗口。
    private func merge(from: Date, to: Date) {
        cache = cache.filter { !($0.start < to && $0.end > from) }
            + stored.filter { $0.start < to && $0.end > from }
    }

    func joinURL(for eventID: String) -> URL? { links[eventID] }

    /// 放行挂起的那次 fetch。
    func release() {
        let waiting = gate
        gate = nil
        waiting?.resume()
    }

    /// 服务器那边改了东西，数据源重新抓过：缓存换成新的，通知一次。
    func changed() {
        cache = stored
        handler?()
    }
}

/// 假的登录：只记次数，不开浏览器。
@MainActor
final class FakeTeamsAuth: TeamsAuthenticating {
    var loggedIn = false
    var failure: Error?
    /// N67：Entra 应用注册过没有（占位/空 client_id 就是 false）。默认 true，老用例照旧。
    var configured = true
    /// 登录成功后数据源就有权限了（真的 GraphAuthenticator 存下 token 后 store.access 变 granted）。
    var store: FakeTeamsStore?
    private(set) var logins = 0
    private(set) var logouts = 0

    var isLoggedIn: Bool { loggedIn }
    var isConfigured: Bool { configured }

    func login() async throws {
        logins += 1
        if let failure { throw failure }
        loggedIn = true
        store?.loggedIn = true
    }

    /// N71：凭证没了，数据源的权限跟着回到 notDetermined（照 login 翻 true 的写法）。
    func logout() {
        logouts += 1
        loggedIn = false
        store?.loggedIn = false
    }
}

@MainActor
final class TeamsServiceTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 29)
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = scratchDefaults()
    }

    private func at(_ day: LocalDay, _ hour: Int) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: hour))!
    }

    private func event(_ id: String, hour: Int = 9, day: LocalDay? = nil,
                       allDay: Bool = false, declined: Bool = false, cancelled: Bool = false) -> CalendarEvent {
        let day = day ?? d
        return CalendarEvent(id: id, title: id, start: at(day, hour), end: at(day, hour + 1), isAllDay: allDay,
                             calendarID: GraphCalendar.id, calendarTitle: GraphCalendar.title,
                             color: GraphCalendar.color, isDeclined: declined, isCancelled: cancelled)
    }

    private struct Fixture {
        let store: FakeTeamsStore
        let auth: FakeTeamsAuth
        let service: TeamsService
        let preferences: TeamsPreferences
        let advance: (TimeInterval) -> Void
    }

    /// loggedIn：上次登录留在钥匙串里的凭证还在。enabled：本机开关。
    private func fixture(loggedIn: Bool = true, enabled: Bool = true,
                         pollInterval: TimeInterval = 300) -> Fixture {
        let store = FakeTeamsStore()
        store.loggedIn = loggedIn
        let auth = FakeTeamsAuth()
        auth.loggedIn = loggedIn
        auth.store = store
        let preferences = TeamsPreferences(defaults: defaults)
        preferences.enabled = enabled
        var current = at(d, 12)
        let service = TeamsService(store: store, auth: auth, preferences: preferences,
                                   now: { current }, pollInterval: pollInterval)
        service.log = { _ in }
        service.openURL = { _ in true }
        return Fixture(store: store, auth: auth, service: service, preferences: preferences,
                       advance: { current = current.addingTimeInterval($0) })
    }

    private func spin() async {
        for _ in 0..<50 { await Task.yield() }
    }

    private func settle(until done: () -> Bool) async {
        for _ in 0..<500 where !done() { await Task.yield() }
    }

    // MARK: 开关与登录（F2）

    func testDisabledReturnsEmpty() async {
        let f = fixture(enabled: false)
        f.store.stored = [event("周会")]
        XCTAssertEqual(f.service.status, .disabled)
        XCTAssertTrue(f.service.events(on: d).isEmpty)
        f.service.dayListOpened()
        f.service.clock(.wake)
        await spin()
        XCTAssertEqual(f.store.fetches, 0, "关着的时候不取数")
        XCTAssertEqual(f.auth.logins, 0)
    }

    /// F2 ＋ Review Focus 1 的服务侧：开着但没登录 → 空态，而且**任何入口都不弹浏览器**。
    func testNotLoggedInReturnsEmptyAndNeverOpensTheBrowser() async {
        let f = fixture(loggedIn: false)
        f.store.stored = [event("周会")]
        XCTAssertEqual(f.service.status, .needsLogin)
        XCTAssertTrue(f.service.events(on: d).isEmpty)
        f.service.dayListOpened()
        f.service.setEnabled(true)
        f.service.clock(.wake)
        f.service.clock(.tick)
        f.service.dayChanged()
        _ = f.service.events(on: d.adding(days: 30))
        await spin()
        XCTAssertEqual(f.auth.logins, 0, "登录只由设置页按钮触发（F2）")
        XCTAssertEqual(f.store.accessRequests, 0, "requestAccess 会开浏览器，服务不许自动调")
        XCTAssertEqual(f.store.fetches, 0)
        XCTAssertEqual(f.service.status, .needsLogin)
    }

    func testTurningItOnWhileLoggedInFetchesWithoutAskingToLogIn() async {
        let f = fixture(enabled: false)
        f.store.stored = [event("周会")]
        f.service.setEnabled(true)
        await settle { f.store.fetches >= 1 }
        XCTAssertEqual(f.store.fetches, 1)
        XCTAssertEqual(f.auth.logins, 0, "打开开关不登录（F2）")
        XCTAssertEqual(f.service.status, .ready)
        XCTAssertEqual(f.service.events(on: d).map(\.title), ["周会"])
        // 关掉：不显示，但缓存留着（重新打开先看到上次的）。
        f.service.setEnabled(false)
        XCTAssertTrue(f.service.events(on: d).isEmpty)
        XCTAssertEqual(f.service.status, .disabled)
        XCTAssertFalse(f.preferences.enabled)
    }

    /// 显式登录（设置页按钮）：成功以后抓一次窗口，状态 ready。
    func testLoginExplicitThenReady() async {
        let f = fixture(loggedIn: false)
        f.store.stored = [event("周会")]
        await f.service.login()
        XCTAssertEqual(f.auth.logins, 1)
        XCTAssertEqual(f.store.fetches, 1)
        XCTAssertEqual(f.service.status, .ready)
        XCTAssertEqual(f.service.events(on: d).map(\.title), ["周会"])
    }

    /// 用户关掉登录窗口（Review Focus 2 的服务侧）：不崩、不报错状态、不再自己重试。
    func testCancellingLoginKeepsTheStateAndDoesNotRetry() async {
        let f = fixture(loggedIn: false)
        f.auth.failure = GraphAuthError.cancelled
        await f.service.login()
        XCTAssertEqual(f.auth.logins, 1)
        XCTAssertEqual(f.service.status, .needsLogin, "取消不是错误，回到「需要登录」")
        XCTAssertNil(f.service.lastError)
        XCTAssertEqual(f.store.fetches, 0)
        await spin()
        XCTAssertEqual(f.auth.logins, 1, "不自己再弹一次")
    }

    func testLoginFailureIsReportedAndKeepsTheCache() async {
        let f = fixture()
        f.store.stored = [event("周会")]
        await f.service.reloadAndWait()
        f.auth.failure = GraphAuthError.callbackError("access_denied 用户拒绝")
        await f.service.login()
        guard case .error = f.service.status else { return XCTFail("状态应该是 error，实际 \(f.service.status)") }
        XCTAssertEqual(f.service.lastError as? GraphAuthError, .callbackError("access_denied 用户拒绝"))
        XCTAssertEqual(f.service.events(on: d).map(\.title), ["周会"], "重新登录失败也保留上次缓存（F3）")
    }

    // MARK: N71 退出登录（换账号用；退出≠关闭）

    /// 清凭证＋作废缓存：回到未登录态，上一个账号的会议不再显示，状态是「需要登录」而不是错误。
    func testLogoutClearsCredentialsAndCache() async {
        let f = fixture(loggedIn: false)
        f.store.stored = [event("周会")]
        await f.service.login()
        XCTAssertEqual(f.service.events(on: d).map(\.title), ["周会"], "先真抓出缓存来")
        f.service.logout()
        XCTAssertEqual(f.auth.logouts, 1)
        XCTAssertFalse(f.auth.isLoggedIn)
        XCTAssertFalse(f.service.isSignedIn)
        XCTAssertTrue(f.service.events(on: d).isEmpty, "退出后不再显示上一个账号的会议")
        XCTAssertEqual(f.service.status, .needsLogin)
        XCTAssertNil(f.service.lastError)
    }

    /// 关着的时候退出：状态还是「已关闭」，开关照旧关着（不被退出顺手打开）。
    func testLogoutWhenDisabledStaysDisabled() async {
        let f = fixture(enabled: false)
        f.store.stored = [event("周会")]
        f.service.logout()
        XCTAssertEqual(f.service.status, .disabled)
        XCTAssertFalse(f.preferences.enabled)
        XCTAssertTrue(f.service.events(on: d).isEmpty)
    }

    /// 退出≠关闭，也**不开浏览器、不自动重登**（F2）：开关留着，登录只由按钮再点一次。
    func testLogoutKeepsEnabledSwitchAndOpensNoBrowser() async {
        let f = fixture()
        f.store.stored = [event("周会")]
        await f.service.reloadAndWait()
        var opened = 0
        f.service.openURL = { _ in opened += 1; return true }
        let loginsBefore = f.auth.logins
        f.service.logout()
        await spin()
        XCTAssertTrue(f.preferences.enabled, "退出不关总开关（退出≠关闭）")
        XCTAssertEqual(opened, 0, "退出不开浏览器")
        XCTAssertEqual(f.auth.logins, loginsBefore, "退出不自动重登（F2）")
        XCTAssertEqual(f.store.accessRequests, 0, "requestAccess 会开浏览器，退出也不调")
        XCTAssertEqual(f.auth.logouts, 1)
    }

    /// 退出要通知订阅者：列表据此重查（这一次查出来是空的）。
    func testLogoutNotifiesSubscribers() async {
        let f = fixture()
        f.store.stored = [event("周会")]
        await f.service.reloadAndWait()
        var notified = 0
        var statusRedraws = 0
        _ = f.service.subscribe { notified += 1 }
        f.service.onStatus = { statusRedraws += 1 }
        f.service.logout()
        XCTAssertGreaterThanOrEqual(notified, 1, "订阅者收到通知")
        XCTAssertGreaterThanOrEqual(statusRedraws, 1, "设置页也重画")
    }

    /// 令牌过期（状态行是红字）时退出换账号：错误也一起清掉，回到「需要登录」。
    func testLogoutClearsTheLastError() async {
        let f = fixture()
        f.store.failure = TeamsGraphError.http(status: 401, message: "Access token has expired")
        await f.service.reloadAndWait()
        guard case .error = f.service.status else { return XCTFail("先要是错误状态，实际 \(f.service.status)") }
        XCTAssertNotNil(f.service.lastError)
        f.service.logout()
        XCTAssertNil(f.service.lastError)
        XCTAssertEqual(f.service.status, .needsLogin)
    }

    /// 换账号：上一个账号在**窗口外**那一天抓过的会，不能留给下一个账号看
    /// （fetchedDays 一起清掉，那一天重新抓；数据源只替换抓过的范围，不清就还是旧账号的会）。
    func testLogoutLetsTheNextAccountRefetchAnOutOfWindowDay() async {
        let f = fixture(loggedIn: false)
        let far = d.adding(days: 30)
        f.store.stored = [event("甲的会"), event("甲远处的会", day: far)]
        await f.service.login()
        _ = f.service.events(on: far)
        await settle { f.service.events(on: far).count == 1 }
        XCTAssertEqual(f.service.events(on: far).map(\.title), ["甲远处的会"])
        f.service.logout()
        // 换乙账号：乙那一天没有会。
        f.store.stored = [event("乙的会")]
        await f.service.login()
        _ = f.service.events(on: far)   // 触发那一天的补抓
        await settle { f.service.events(on: far).isEmpty }
        XCTAssertTrue(f.service.events(on: far).isEmpty, "那一天重新抓过，甲的会不在了")
        XCTAssertEqual(f.service.events(on: d).map(\.title), ["乙的会"])
    }

    /// 换账号：上一个账号在窗口外那一天**抓失败过**，换账号后那一天照样重试、拿得到新账号的会。
    /// 钉的是整条路走得通：failedDays 由 logout 清一次，login 的窗口取数（reloadAndWait）也清一次。
    func testLogoutLetsTheNextAccountRetryAFailedOutOfWindowDay() async {
        let f = fixture(loggedIn: false)
        let far = d.adding(days: 30)
        f.store.stored = [event("甲的会")]
        await f.service.login()
        f.store.failure = TeamsGraphError.http(status: 500, message: "boom")
        _ = f.service.events(on: far)
        await settle { f.store.fetches >= 2 }
        f.store.failure = nil
        f.service.logout()
        // 换乙账号：乙那一天有会。
        f.store.stored = [event("乙的会"), event("乙远处的会", day: far)]
        await f.service.login()
        _ = f.service.events(on: far)
        await settle { f.service.events(on: far).count == 1 }
        XCTAssertEqual(f.service.events(on: far).map(\.title), ["乙远处的会"], "那一天重试了，不是停在失败账上")
    }

    // MARK: 读缓存与排序

    func testEventsReadsCacheForTheDaySortedLikeTheCalendar() async {
        let f = fixture()
        f.store.stored = [event("十点半", hour: 10), event("九点", hour: 9),
                          event("全天", hour: 0, allDay: true),
                          event("已拒绝", hour: 8, declined: true),
                          event("已取消", hour: 7, cancelled: true),
                          event("明天", hour: 9, day: d.adding(days: 1))]
        await f.service.reloadAndWait()
        XCTAssertEqual(f.service.events(on: d).map(\.title), ["全天", "九点", "十点半"],
                       "全天在前，其余按开始时间；已拒绝/已取消不显示")
        XCTAssertEqual(f.service.events(on: d.adding(days: 1)).map(\.title), ["明天"])
    }

    func testRepeatedReadsOfTheSameDayUseTheCache() async {
        let f = fixture()
        f.store.stored = [event("周会")]
        await f.service.reloadAndWait()
        _ = f.service.events(on: d)
        let before = f.store.fetches
        _ = f.service.events(on: d)
        _ = f.service.events(on: d)
        await spin()
        XCTAssertEqual(f.store.fetches, before, "同一天重复读不再取数")
    }

    /// 默认窗口 today-1 … today+8：Today／明天／计划的七天都在里面，不额外补抓。
    func testTheDefaultWindowCoversTodayMinusOneThroughTodayPlusEight() async throws {
        let f = fixture()
        await f.service.reloadAndWait()
        let range = try XCTUnwrap(f.store.ranges.first)
        XCTAssertEqual(range.from, CalendarDay.bounds(d.adding(days: -1)).start)
        XCTAssertEqual(range.to, CalendarDay.bounds(d.adding(days: 9)).start)
        for offset in -1...8 {
            _ = f.service.events(on: d.adding(days: offset))
        }
        await spin()
        XCTAssertEqual(f.store.fetches, 1, "窗口里的天由窗口取数负责，events(on:) 不另发请求")
    }

    func testSubscribeAndUnsubscribe() async {
        let f = fixture()
        var notified = 0
        let token = f.service.subscribe { notified += 1 }
        await f.service.reloadAndWait()
        XCTAssertEqual(notified, 1)
        f.service.unsubscribe(token)
        await f.service.reloadAndWait()
        XCTAssertEqual(notified, 1)
    }

    // MARK: F1 窗口外按需补抓（Review Focus 4）

    /// 跳到 today+30：先给缓存（可能空），同时补抓那一天；抓完通知订阅者，再读就有了。
    func testOutOfWindowDayTriggersOnDemandFetchThenRefreshesSubscribers() async throws {
        let f = fixture()
        let far = d.adding(days: 30)
        f.store.stored = [event("今天的会"), event("远处的会", day: far)]
        await f.service.reloadAndWait()
        let afterWindow = f.store.fetches
        var notified = 0
        _ = f.service.subscribe { notified += 1 }
        XCTAssertTrue(f.service.events(on: far).isEmpty, "还没抓回来，先空着")
        await settle { f.store.fetches > afterWindow }
        XCTAssertEqual(f.store.fetches, afterWindow + 1)
        XCTAssertEqual(notified, 1, "抓完通知订阅者，列表据此重查")
        let range = try XCTUnwrap(f.store.ranges.last)
        XCTAssertLessThanOrEqual(range.from, CalendarDay.bounds(far).start)
        XCTAssertGreaterThanOrEqual(range.to, CalendarDay.bounds(far).end)
        XCTAssertEqual(f.service.events(on: far).map(\.title), ["远处的会"])
        // 已抓的窗口没被补抓清掉（数据源按范围合并，服务这边的按天缓存也重读得到）。
        XCTAssertEqual(f.service.events(on: d).map(\.title), ["今天的会"])
    }

    /// 过去的日期页也要能看（F1：与日历完全一致）。
    func testPastDayOutsideTheWindowIsFetchedToo() async {
        let f = fixture()
        let past = d.adding(days: -40)
        f.store.stored = [event("过去的会", day: past)]
        await f.service.reloadAndWait()
        let before = f.store.fetches
        _ = f.service.events(on: past)
        await settle { f.store.fetches > before }
        XCTAssertEqual(f.store.fetches, before + 1)
        XCTAssertEqual(f.service.events(on: past).map(\.title), ["过去的会"])
    }

    /// **防重入上半截**：那一天正在抓的时候，再读几次都不许再发一遍请求。
    /// 撤掉 inFlight 守卫这一条就红（三次读 → 三次 fetch）。
    func testASecondReadWhileTheFetchIsRunningDoesNotStartAnother() async {
        let f = fixture()
        let far = d.adding(days: 30)
        await f.service.reloadAndWait()
        let before = f.store.fetches
        f.store.holds = true
        _ = f.service.events(on: far)
        await settle { f.store.fetches > before }
        _ = f.service.events(on: far)
        _ = f.service.events(on: far)
        await spin()
        XCTAssertEqual(f.store.fetches, before + 1, "同一天正在抓：不再发第二遍（Review Focus 4）")
        f.store.holds = false
        f.store.release()
        await spin()
    }

    /// **防重入下半截**：抓完 → onChange → 订阅者重查 → events(on:) 不许再抓同一天，否则无限循环。
    /// 订阅者照 TaskListView.refresh 那样重读事件；读的次数设上限，改坏时不会把整套测试挂死。
    func testTheRefreshAfterAFetchDoesNotFetchTheSameDayAgain() async {
        let f = fixture()
        let far = d.adding(days: 30)
        f.store.stored = [event("远处的会", day: far)]
        await f.service.reloadAndWait()
        let before = f.store.fetches
        var reads = 0
        _ = f.service.subscribe {
            guard reads < 50 else { return }
            reads += 1
            _ = f.service.events(on: far)
        }
        _ = f.service.events(on: far)
        await spin()
        XCTAssertEqual(f.store.fetches, before + 1, "抓完刷新一遍就停，不无限循环（Review Focus 4）")
        XCTAssertEqual(reads, 1)
    }

    /// **fetchedDays 那一半**：补抓完成以后，列表因为别的原因重查（任务改动、服务器变更）
    /// 也不该再抓那一天。撤掉 fetchedDays 守卫这一条就红（每次重查都发一遍请求）。
    func testADayFetchedOnDemandIsNotFetchedAgainOnLaterRefreshes() async {
        let f = fixture()
        let far = d.adding(days: 30)
        f.store.stored = [event("远处的会", day: far)]
        await f.service.reloadAndWait()
        let before = f.store.fetches
        _ = f.service.events(on: far)
        await settle { f.store.fetches > before }
        XCTAssertEqual(f.store.fetches, before + 1)
        for _ in 0..<5 { _ = f.service.events(on: far) }
        f.store.changed()
        _ = f.service.events(on: far)
        await spin()
        XCTAssertEqual(f.store.fetches, before + 1, "抓过的天不再重复抓（Review Focus 4）")
        XCTAssertEqual(f.service.events(on: far).map(\.title), ["远处的会"])
    }

    /// 补抓失败：移出 inFlight 以后**不自己狂重试**（等下一次显式刷新／轮询），也不清掉已有缓存。
    func testAFailedOnDemandFetchDoesNotHammerTheServer() async {
        let f = fixture()
        let far = d.adding(days: 30)
        f.store.stored = [event("周会")]
        await f.service.reloadAndWait()
        let before = f.store.fetches
        f.store.failure = TeamsGraphError.http(status: 401, message: "token expired")
        var reads = 0
        _ = f.service.subscribe {
            guard reads < 50 else { return }
            reads += 1
            _ = f.service.events(on: far)
        }
        _ = f.service.events(on: far)
        await spin()
        XCTAssertEqual(f.store.fetches, before + 1, "失败也不循环")
        XCTAssertEqual(f.service.events(on: d).map(\.title), ["周会"], "别的天照旧")
        // 重新打开这一页（显式刷新）会重试那一天。
        f.store.failure = nil
        f.store.stored.append(event("远处的会", day: far))
        f.service.dayListOpened()
        _ = f.service.events(on: far)
        await settle { f.store.fetches > before + 1 }
        XCTAssertEqual(f.service.events(on: far).map(\.title), ["远处的会"])
    }

    // MARK: F3 出错保留缓存

    func testFailureKeepsTheCacheAndReportsError() async {
        let f = fixture()
        f.store.stored = [event("周会")]
        await f.service.reloadAndWait()
        XCTAssertEqual(f.service.status, .ready)
        f.store.failure = TeamsGraphError.http(status: 401, message: "Access token has expired")
        await f.service.reloadAndWait()
        XCTAssertEqual(f.service.events(on: d).map(\.title), ["周会"], "保留上次缓存（F3）")
        guard case let .error(message) = f.service.status else { return XCTFail("状态应该是 error，实际 \(f.service.status)") }
        XCTAssertEqual(f.service.lastError as? TeamsGraphError, .http(status: 401, message: "Access token has expired"))
        XCTAssertEqual(f.auth.logins, 0, "刷新失败不自动弹浏览器（Review Focus 1）")
        XCTAssertEqual(f.store.accessRequests, 0)
        // 401 是「需要重新登录」，不是「加载失败」；服务端的话留在 lastError 里给设置页分支用。
        XCTAssertTrue(message.contains("重新登录"), "实际文案：\(message)")
    }

    func testFailureWithNoCacheIsEmpty() async {
        let f = fixture()
        f.store.stored = [event("周会")]
        f.store.failure = TeamsGraphError.http(status: 500, message: "boom")
        await f.service.reloadAndWait()
        XCTAssertTrue(f.service.events(on: d).isEmpty, "从来没抓成功过才是空态（F3）")
        guard case let .error(message) = f.service.status else { return XCTFail("状态应该是 error") }
        XCTAssertTrue(message.contains("boom"), "别的状态码原样带服务端的话：\(message)")
    }

    /// 没有 refresh_token 也是「需要重新登录」，不是「加载失败」。
    func testNoRefreshTokenIsReportedAsNeedingLoginAgain() async {
        let f = fixture()
        f.store.failure = GraphAuthError.noRefreshToken
        await f.service.reloadAndWait()
        XCTAssertEqual(f.service.lastError as? GraphAuthError, .noRefreshToken)
        guard case .error = f.service.status else { return XCTFail("状态应该是 error") }
        XCTAssertEqual(f.auth.logins, 0)
    }

    // MARK: 点开只读

    func testOpenRoutesToTheStoresJoinURL() {
        let f = fixture()
        var opened: [URL] = []
        f.service.openURL = { opened.append($0); return true }
        let join = URL(string: "https://teams.microsoft.com/l/meetup-join/abc")!
        f.store.links["m1"] = join
        f.service.open(event("m1"))
        XCTAssertEqual(opened, [join])
    }

    func testOpenWithoutALinkDoesNothing() {
        let f = fixture()
        var opened: [URL] = []
        f.service.openURL = { opened.append($0); return true }
        f.service.open(event("m1"))
        XCTAssertTrue(opened.isEmpty)
    }

    func testOpenOnlyFollowsHTTPS() {
        let f = fixture()
        var opened: [URL] = []
        f.service.openURL = { opened.append($0); return true }
        f.store.links["m1"] = URL(string: "msteams://l/meetup-join/abc")!
        f.service.open(event("m1"))
        XCTAssertTrue(opened.isEmpty, "别的 scheme 一律不跟")
    }

    // MARK: DayClock

    func testClockPollInterval() async {
        let f = fixture()
        await f.service.reloadAndWait()
        let before = f.store.fetches
        f.service.clock(.tick)
        await spin()
        XCTAssertEqual(f.store.fetches, before, "间隔没到不取")
        f.advance(301)
        f.service.clock(.tick)
        await settle { f.store.fetches > before }
        XCTAssertEqual(f.store.fetches, before + 1)
        // 唤醒：立刻取，不等间隔。
        let after = f.store.fetches
        f.service.clock(.wake)
        await settle { f.store.fetches > after }
        XCTAssertEqual(f.store.fetches, after + 1)
        // 时区变化也一样。
        let last = f.store.fetches
        f.service.clock(.timeZoneChanged)
        await settle { f.store.fetches > last }
        XCTAssertEqual(f.store.fetches, last + 1)
    }

    /// 同一时刻只跑一次窗口取数：打开列表和 tick 撞一起时不发两遍。
    func testConcurrentReloadsFetchOnce() async {
        let f = fixture()
        f.store.holds = true
        f.service.reload()
        await settle { f.store.fetches >= 1 }
        f.service.reload()
        f.service.dayListOpened()
        f.service.clock(.wake)
        await spin()
        XCTAssertEqual(f.store.fetches, 1)
        f.store.holds = false
        f.store.release()
        await spin()
    }

    /// 打开按天显示的列表：确保窗口抓过；已经抓过就不重复抓（轮询由 DayClock 负责）。
    func testDayListOpenedEnsuresTheWindowIsFetchedOnce() async {
        let f = fixture()
        f.service.dayListOpened()
        await settle { f.store.fetches >= 1 }
        f.service.dayListOpened()
        f.service.dayListOpened()
        await spin()
        XCTAssertEqual(f.store.fetches, 1)
        XCTAssertEqual(f.auth.logins, 0)
    }

    /// 过了零点：窗口滚到新的一天，重新抓（今天+8 那一天原来是窗口外）。
    func testDayChangedRefetchesTheRolledWindow() async {
        let f = fixture()
        await f.service.reloadAndWait()
        let before = f.store.fetches
        f.service.dayChanged()
        await settle { f.store.fetches > before }
        XCTAssertEqual(f.store.fetches, before + 1)
    }

    /// 服务器那边改了东西（数据源 onChange）：缓存作废、订阅者收到通知。
    func testStoreChangeInvalidatesTheDayCache() async {
        let f = fixture()
        f.store.stored = [event("周会")]
        await f.service.reloadAndWait()
        XCTAssertEqual(f.service.events(on: d).map(\.title), ["周会"])
        var notified = 0
        _ = f.service.subscribe { notified += 1 }
        f.store.stored = [event("周会"), event("新会", hour: 11)]
        f.store.changed()
        XCTAssertEqual(notified, 1)
        XCTAssertEqual(f.service.events(on: d).map(\.title), ["周会", "新会"])
    }

    // MARK: N67 防占位：没有真的 client_id 就不开浏览器（AADSTS700038 的代码侧）

    /// 占位/空 client_id：点登录也**不调 auth.login()**、不抓数，状态是 needsConfiguration。
    func testLoginWithoutAConfiguredClientIDNeverOpensTheBrowser() async {
        let f = fixture(loggedIn: false)
        f.auth.configured = false
        f.store.stored = [event("周会")]
        var notified = 0
        f.service.onStatus = { notified += 1 }
        await f.service.login()
        XCTAssertEqual(f.auth.logins, 0, "占位 client_id 不调 auth.login()——浏览器根本不打开")
        XCTAssertEqual(f.store.fetches, 0)
        XCTAssertEqual(f.store.accessRequests, 0)
        XCTAssertEqual(f.service.status, .needsConfiguration)
        XCTAssertNil(f.service.lastError, "没配置不是错误，是一句引导")
        XCTAssertGreaterThan(notified, 0, "设置页要据此重画")
        await spin()
        XCTAssertEqual(f.auth.logins, 0, "也没排一个稍后再弹的任务")
    }

    /// 填好之后同一个服务就能登录（不是永久禁用）。
    func testLoginWorksOnceTheClientIDIsConfigured() async {
        let f = fixture(loggedIn: false)
        f.auth.configured = false
        f.store.stored = [event("周会")]
        await f.service.login()
        XCTAssertEqual(f.service.status, .needsConfiguration)
        XCTAssertEqual(f.auth.logins, 0)
        f.auth.configured = true
        await f.service.login()
        XCTAssertEqual(f.auth.logins, 1)
        XCTAssertEqual(f.service.status, .ready)
        XCTAssertEqual(f.service.events(on: d).map(\.title), ["周会"])
    }

    /// 只挡「登录」这一下：已经有凭证的用户照常取数、照常显示会议。
    func testAnExistingSignInStillFetchesWhileUnconfigured() async {
        let f = fixture()
        f.auth.configured = false
        f.store.stored = [event("周会")]
        await f.service.reloadAndWait()
        XCTAssertEqual(f.service.status, .ready)
        XCTAssertEqual(f.service.events(on: d).map(\.title), ["周会"])
        XCTAssertEqual(f.auth.logins, 0)
    }


    // MARK: N73 取数途中关掉

    /// 取数途中退出登录（N73）：在途那趟作废，不会回来把状态改成「已登录」；下一个账号照常取。
    func testLoggingOutWhileFetchingStaysLoggedOut() async {
        let f = fixture()
        f.store.stored = [event("甲的会")]
        f.store.holds = true
        f.service.reload()
        await settle { f.store.fetches >= 1 }
        f.service.logout()
        f.store.release()
        await spin()
        XCTAssertEqual(f.service.status, .needsLogin)
        XCTAssertEqual(f.store.cancelled, 1)
        f.store.holds = false
        f.store.stored = [event("乙的会")]
        await f.service.login()
        XCTAssertEqual(f.service.status, .ready, "旧的那趟没有挡住新账号取数")
        XCTAssertEqual(f.service.events(on: d).map(\.title), ["乙的会"])
    }

    /// 窗口取数和窗口外补抓都在途时关掉：两趟都取消，回来不把状态翻回来、也不通知列表重查。
    func testTurningOffWhileFetchingStaysOff() async throws {
        let store = FakeTeamsStore()
        let auth = FakeTeamsAuth()
        auth.loggedIn = true
        auth.store = store
        let service = TeamsService(store: store, auth: auth, preferences: TeamsPreferences(defaults: scratchDefaults()))
        service.log = { _ in }
        store.holds = true
        service.setEnabled(true)
        for _ in 0..<200 where store.fetches == 0 { await Task.yield() }
        service.setEnabled(false)
        store.release()
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(service.status, .disabled)
        XCTAssertEqual(store.cancelled, 1)
        // 再打开：真的重新抓（旧的那趟没有把「正在抓」占住）。
        service.setEnabled(true)
        for _ in 0..<200 where store.fetches < 2 { await Task.yield() }
        XCTAssertEqual(store.fetches, 2)
        store.release()
        for _ in 0..<200 where service.status == .loading { await Task.yield() }
        XCTAssertEqual(service.status, .ready)
        // 窗口外那一天的补抓同理；失败也不把状态改成错误。
        let far = LocalDay.today().adding(days: 40)
        _ = service.events(on: far)
        for _ in 0..<200 where store.fetches < 3 { await Task.yield() }
        service.setEnabled(false)
        store.failure = URLError(.notConnectedToInternet)
        store.release()
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(store.cancelled, 2)
        XCTAssertEqual(service.status, .disabled)
        XCTAssertNil(service.lastError)
        // 再打开后那一天能重新补抓。
        store.failure = nil
        store.holds = false
        service.setEnabled(true)
        for _ in 0..<200 where service.status != .ready { await Task.yield() }
        let before = store.fetches
        _ = service.events(on: far)
        for _ in 0..<200 where store.fetches == before { await Task.yield() }
        XCTAssertEqual(store.fetches, before + 1)
    }
}
