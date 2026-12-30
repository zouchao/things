// N36 · 应用图标（Dock）上的数字，和 Things 一样：设置 › 通用的「角标数量」有四项（None、Deadlines Only、Today、
// Today + Inbox），跟着每次变更、撤销和跨日走，退出后没有。测试用替身代替 Dock，偏好只在内存里。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp

@MainActor
final class AppBadgeTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private var apps: [TestApp] = []
    private var dirs: [URL] = []

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
    }

    override func tearDown() {
        for t in apps { t.app.shutdown() }
        apps.removeAll()
        for dir in dirs { try? FileManager.default.removeItem(at: dir) }
        super.tearDown()
    }

    private final class Dock {
        var label: String?
        var writes = 0
        func set(_ text: String?) { label = text; writes += 1 }
    }

    private func badge(_ store: CoreTaskStore, _ mode: AppBadgeMode) -> (AppBadgeController, Dock) {
        let dock = Dock()
        let preference = AppBadgePreference(defaults: scratchDefaults())
        preference.mode = mode
        return (AppBadgeController(store: store, preference: preference) { dock.set($0) }, dock)
    }

    private func launched() throws -> TestApp {
        let dir = URL(fileURLWithPath: "/tmp/dbk-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dirs.append(dir)
        let t = TestApp(directory: dir, defaults: scratchDefaults())
        apps.append(t)
        t.launch()
        return t
    }

    // MARK: 每一项数什么

    /// 今天 5 项（白天、今晚、今天到期、收件箱里已过期、今天的项目），收件箱 2 项，其中 1 项也在今天。
    private func library() throws -> CoreTaskStore {
        let store = try CoreTaskStore.inMemory(today: d)
        _ = try store.create(title: "白天", notes: "", in: .today, after: nil)
        let evening = try store.create(title: "今晚", notes: "", in: .today, after: nil)
        try store.setWhen([evening], .on(d, evening: true))
        let due = try store.create(title: "今天到期", notes: "", in: .anytime, after: nil)
        try store.setDeadline([due], d)
        let overdue = try store.create(title: "收件箱里已过期", notes: "", in: .inbox, after: nil)
        try store.setDeadline([overdue], d.adding(days: -2))
        _ = try store.create(title: "收件箱", notes: "", in: .inbox, after: nil)
        let project = try store.createProject("今天的项目")
        try store.setWhen([project], .on(d, evening: false))
        _ = try store.create(title: "项目里没有日期的", notes: "", in: .project(project), after: nil)
        let done = try store.create(title: "做完的", notes: "", in: .today, after: nil)
        try store.setStatus([done], .completed)
        _ = try store.createNote(title: "笔记", notes: "", in: .today, after: nil)
        return store
    }

    func testEachOptionCountsWhatThingsCounts() throws {
        let store = try library()
        XCTAssertEqual(badge(store, .off).1.label, nil)
        XCTAssertEqual(badge(store, .deadlines).1.label, "2", "due today and overdue")
        XCTAssertEqual(badge(store, .today).1.label, "5", "This Evening and the project count, done items and notes don't")
        XCTAssertEqual(badge(store, .todayAndInbox).1.label, "6", "an overdue Inbox to-do is in both lists but counts once")
    }

    func testZeroShowsNoBadge() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        for mode in AppBadgeMode.allCases { XCTAssertNil(badge(store, mode).1.label, "\(mode)") }
    }

    // MARK: 跟着变更走

    func testTheBadgeFollowsChangesUndoAndRedo() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let (controller, dock) = badge(store, .today)
        let a = try store.create(title: "a", notes: "", in: .today, after: nil)
        XCTAssertEqual(dock.label, "1")
        try store.setStatus([a], .completed)
        XCTAssertNil(dock.label, "the last one done clears the badge")
        try store.undo()
        XCTAssertEqual(dock.label, "1")
        try store.redo()
        XCTAssertNil(dock.label)
        try store.undo()
        let writes = dock.writes
        _ = try store.create(title: "别处", notes: "", in: .someday, after: nil)
        XCTAssertEqual(dock.writes, writes, "the Dock is only touched when the number changes")
        controller.stop()
        XCTAssertNil(dock.label, "gone after quitting, like Things")
        _ = try store.create(title: "b", notes: "", in: .today, after: nil)
        XCTAssertNil(dock.label)
    }

    /// 跨日：明天的任务到了零点进今天，截止日到了就算到期。
    func testMidnightMovesTheCount() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let tomorrow = try store.create(title: "明天", notes: "", in: .anytime, after: nil)
        try store.setWhen([tomorrow], .on(d.adding(days: 1), evening: false))
        let due = try store.create(title: "明天到期", notes: "", in: .anytime, after: nil)
        try store.setDeadline([due], d.adding(days: 1))
        let today = badge(store, .today), deadlines = badge(store, .deadlines)
        XCTAssertNil(today.1.label)
        XCTAssertNil(deadlines.1.label)
        try store.advance(to: d.adding(days: 1))
        XCTAssertEqual(today.1.label, "2")
        XCTAssertEqual(deadlines.1.label, "1")
    }

    // MARK: 设置

    func testThePreferenceDefaultsToNoneAndPersists() throws {
        let defaults = scratchDefaults()
        XCTAssertEqual(AppBadgePreference(defaults: defaults).mode, .off)
        AppBadgePreference(defaults: defaults).mode = .todayAndInbox
        XCTAssertEqual(AppBadgePreference(defaults: defaults).mode, .todayAndInbox)
        defaults.set("something else", forKey: AppBadgePreference.key)
        XCTAssertEqual(AppBadgePreference(defaults: defaults).mode, .off, "an unknown value means no badge")
    }

    func testTheSettingsPopUpHasThingsFourOptions() throws {
        for (language, label, options) in [
            ("en", "Badge Count:", ["None", "Deadlines Only", "Today", "Today + Inbox"]),
            ("zh-Hans", "角标数量：", ["无", "仅截止日期", "今天", "今天 + 收件箱"]),
        ] {
            let preference = AppBadgePreference(defaults: scratchDefaults())
            preference.mode = .today
            let settings = SettingsWindowController(store: try CoreTaskStore.inMemory(today: d),
                                                    paths: AppPaths(directory: FileManager.default.temporaryDirectory),
                                                    localizer: Localizer(languages: [language]), badgePreference: preference,
                                                    secrets: InMemorySecretStore())
            XCTAssertEqual(settings.badgeCount.itemTitles, options)
            XCTAssertEqual(settings.badgeCount.indexOfSelectedItem, 2, "shows the stored choice")
            XCTAssertEqual(settings.badgeCount.accessibilityLabel(), label)
            var changes = 0
            settings.onBadgeMode = { changes += 1 }
            settings.badgeCount.selectItem(at: 1)
            settings.badgeCount.sendAction(settings.badgeCount.action, to: settings.badgeCount.target)
            XCTAssertEqual(preference.mode, .deadlines)
            XCTAssertEqual(changes, 1)
        }
    }

    // MARK: 系统的通知权限（Things 的文章：「Toggle on Badge application icon」）

    private func settings(_ t: TestApp) throws -> SettingsWindowController {
        t.app.main?.onSettings?()
        return try XCTUnwrap(t.app.settings)
    }

    private func choose(_ i: Int, _ s: SettingsWindowController) {
        s.badgeCount.selectItem(at: i)
        s.badgeCount.sendAction(s.badgeCount.action, to: s.badgeCount.target)
    }

    private func settle(_ done: () -> Bool) async {
        for _ in 0..<500 where !done() { try? await Task.sleep(nanoseconds: 2_000_000) }
    }

    /// 早先授权时没有要角标：系统有通知权限却不显示图标上的数字。选了角标就补上，再写一次图标。
    func testChoosingABadgeAsksForTheMissingBadgePermission() async throws {
        let t = try launched()
        t.center.badge = false
        _ = try XCTUnwrap(t.app.store).create(title: "a", notes: "", in: .today, after: nil)
        let s = try settings(t)
        defer { s.close() }
        await settle { t.center.requested > 0 }
        XCTAssertEqual(t.center.requested, 0, "opening settings with None asks for nothing")
        let before = t.badgeWrites
        choose(2, s)
        await settle { t.badgeWrites > before + 1 }
        XCTAssertEqual(t.center.requested, 1)
        XCTAssertEqual(t.badge, "1")
        XCTAssertGreaterThan(t.badgeWrites, before + 1, "written again once the system allows it")
        XCTAssertTrue(s.badgeBlocked.isHidden)
    }

    /// 没决定过通知权限时系统照样显示数字：不为它弹权限请求。
    func testNoPromptWhileNotificationsAreUndecided() async throws {
        let t = try launched()
        t.center.status = .notDetermined
        t.center.badge = false
        let s = try settings(t)
        defer { s.close() }
        choose(2, s)
        await settle { t.center.requested > 0 }
        XCTAssertEqual(t.center.requested, 0)
        XCTAssertTrue(s.badgeBlocked.isHidden)
    }

    /// 系统设置里关掉了：说明原因，给「打开系统设置」；选「无」就不用说。
    func testSettingsExplainWhenTheSystemHidesTheBadge() async throws {
        let t = try launched()
        t.center.badge = false
        t.center.grantsBadge = false
        let s = try settings(t)
        defer { s.close() }
        XCTAssertTrue(s.badgeBlocked.isHidden, "nothing to explain while the badge is off")
        choose(2, s)
        await settle { !s.badgeBlocked.isHidden }
        XCTAssertFalse(s.badgeBlocked.isHidden)
        s.window?.contentView?.superview?.layoutSubtreeIfNeeded()
        XCTAssertLessThan(s.badgeBlocked.frame.height, 90, "only as tall as its text and button")
        t.center.badge = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: s.window)
        await settle { s.badgeBlocked.isHidden }
        XCTAssertTrue(s.badgeBlocked.isHidden, "read again when the user comes back from System Settings")
        t.center.badge = false
        t.center.status = .denied
        choose(1, s)
        await settle { !s.badgeBlocked.isHidden }
        XCTAssertFalse(s.badgeBlocked.isHidden)
        XCTAssertEqual(t.center.requested, 1, "a denied permission is not asked for again")
        choose(0, s)
        await settle { s.badgeBlocked.isHidden }
        XCTAssertTrue(s.badgeBlocked.isHidden)
    }

    /// 真实应用的接线：设置改了马上变，第二个窗口里的改动、撤销也算，选「无」清掉，退出清掉。
    func testTheAppWiresTheSettingEveryWindowAndQuitting() throws {
        let t = try launched()
        let store = try XCTUnwrap(t.app.store)
        let a = try store.create(title: "a", notes: "", in: .today, after: nil)
        XCTAssertNil(t.badge, "off by default")

        let s = try settings(t)
        defer { s.close() }
        choose(2, s)
        XCTAssertEqual(t.badge, "1", "at once, no restart")

        let second = try XCTUnwrap(t.app.newWindow(showing: .inbox))
        let b = try store.create(title: "b", notes: "", in: .inbox, after: nil)
        second.reveal(b)
        second.handler.perform("when.today")
        XCTAssertEqual(t.badge, "2", "a command in another window")
        second.handler.perform("edit.undo")
        XCTAssertEqual(t.badge, "1")
        t.app.main?.window?.performClose(nil)
        second.window?.performClose(nil)
        try store.setStatus([a], .completed)
        XCTAssertNil(t.badge, "still followed with every window closed")
        try store.undo()

        choose(0, s)
        XCTAssertNil(t.badge, "None clears it")
        choose(3, s)
        XCTAssertEqual(t.badge, "2")
        t.app.shutdown()
        XCTAssertNil(t.badge)
    }
}
