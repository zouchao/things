// C4：提醒的应用层接线（design.md §4.6）。真实核心（内存库）+ 假的通知中心：
// K2：⇧⌘A（添加提醒）打开 Jump Start，焦点在输入框，打时间设日期 + 提醒（Things 没有单独的提醒对话框）；
// 设置后行上显示铃铛、撤销后对账回到原预约、关闭停止预约、
// 点击通知（普通项与预测期次）定位、启动对账不弹权限请求、权限被拒时提示未覆盖。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandPlatform
import ErrandStore
import XCTest
@testable import ErrandApp
@testable import ErrandList

/// 假的通知中心：权限、待触发的预约和上限都可控。
@MainActor
final class FakeCenter: NotificationCenterClient {
    var status: NotificationPermission = .authorized
    var pending: [ScheduledNotification] = []
    var limit = 64
    var requested = 0
    /// 系统让不让显示图标上的数字（N36）；授权请求里要了才给。
    var badge = true
    var grantsBadge = true

    func badgeAllowed() async -> Bool { status == .notDetermined || badge }
    func permission() async -> NotificationPermission { status }
    func requestPermission() async -> Bool {
        requested += 1
        status = .authorized
        badge = grantsBadge
        return true
    }
    func pendingNotifications() async -> [ScheduledNotification] { pending }
    /// 写系统时停住，测试退出时机。
    var pauseAdd = false
    private var paused: [CheckedContinuation<Void, Never>] = []
    func resumeAdd() {
        pauseAdd = false
        for c in paused { c.resume() }
        paused.removeAll()
    }
    func add(_ n: ScheduledNotification) async throws {
        if pauseAdd { await withCheckedContinuation { paused.append($0) } }
        guard status.allowsBooking else { throw StoreError.invalid("not allowed") }
        pending.removeAll { $0.identifier == n.identifier }
        guard pending.count < limit else { throw StoreError.invalid("full") }
        pending.append(n)
    }
    func remove(_ identifiers: [String]) { pending.removeAll { identifiers.contains($0.identifier) } }
}

@MainActor
private final class PickerWindow: AppWindowActions {
    var currentView: ViewID = .today
    var whenPicks: [(ids: [TaskID], reminder: Bool)] = []
    func show(_ view: ViewID) {}
    func moveSidebarSelection(by delta: Int) {}
    func openQuickFind(typing: String?) {}
    func showShortcutHelp() {}
    func showSettings() {}
    func toggleToolbar() {}
    func showMove(_ ids: [TaskID]) {}
    func pickWhen(for ids: [TaskID]) { whenPicks.append((ids, false)) }
    func pickWhen(for ids: [TaskID], reminder: Bool) { whenPicks.append((ids, reminder)) }
    func pickDeadline(for ids: [TaskID]) {}
    func confirmDelete(items: Int, headings: Int) -> Bool { true }
    func chooseRestoreTarget(for ids: [TaskID]) -> RestoreTarget? { nil }
    func warnDateConflict(_ conflict: DateConflict, title: String) {}
    func report(_ error: Error) {}
}

@MainActor
final class ReminderWiringTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private var savedL10n = L10n.current

    override func setUp() {
        super.setUp()
        savedL10n = L10n.current
        ReminderPreferences.defaults = scratchDefaults()
    }

    /// 有的测试换了界面语言：还原，后面的测试不受影响。
    override func tearDown() {
        L10n.current = savedL10n
        ReminderPreferences.defaults = .standard
        super.tearDown()
    }

    /// 等对账跑完：对账在 Task 里异步执行。
    private func settle(_ service: ReminderService, _ center: FakeCenter, until done: () -> Bool = { false }) async {
        for _ in 0..<200 {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 1_000_000)
            if done() { return }
        }
    }

    /// 本地 2026-12-18 08:00，和内存库的今天一致。
    private var morning: Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 8))!
    }

    private func service(_ store: CoreTaskStore, _ center: FakeCenter) -> ReminderService {
        let morning = self.morning
        let s = ReminderService(center: center, clock: { morning })
        s.start(store: store)
        return s
    }

    func testReminderCommandsAreHandledEnabledAndBound() {
        let handler = AppCommandHandler(store: try! CoreTaskStore.inMemory(today: d), window: nil, list: { nil })
        for id in ["reminder.set", "reminder.clear", "repeat.materialise"] {
            XCTAssertTrue(handler.handles(id), id)
            XCTAssertEqual(CommandCatalog.shared[id]?.isEnabled, true, "\(id) is delivered early")
        }
        XCTAssertEqual(MacKeymap.standard.binding(for: "reminder.set")?.chords.first?.display, "⇧⌘A")
    }

    func testShiftCommandAOpensJumpStartForRealRowsOnly() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let list = TaskListController(store: store, view: .today)
        _ = list.view
        let window = PickerWindow()
        let handler = AppCommandHandler(store: store, window: window, list: { list })
        let a = try store.create(title: "A", notes: "", in: .today, after: nil)
        list.selectIDs([a])
        handler.perform("reminder.set")
        XCTAssertEqual(window.whenPicks.map(\.ids), [[a]])
        XCTAssertEqual(window.whenPicks.map(\.reminder), [true], "Jump Start in its reminder step")
        try store.setReminder([a], time: "18:00")
        handler.perform("reminder.clear")
        XCTAssertNil(try store.task(a).reminderTime)
    }

    /// 没有单独的提醒对话框了（K2）。
    func testThereIsNoReminderPickerLeft() {
        XCTAssertNil(NSClassFromString("ErrandApp.ReminderPickerController"))
        XCTAssertNil(PopoverKind(rawValue: "reminder"), "no reminder popover kind")
    }

    /// ⇧⌘A 在主窗口里：Jump Start 挂在选中的行下面，焦点在输入框，打「3pm」只列带时间的三天，回车设日期 + 提醒、一次撤销；
    /// 第一次设提醒时请求通知权限（用户操作之后）。
    func testShiftCommandAInTheWindowSetsDateAndReminderThroughJumpStart() async throws {
        L10n.current = Localizer(languages: ["zh-Hans"])
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "A", notes: "", in: .anytime, after: nil)
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        let center = FakeCenter()
        center.status = .notDetermined
        let s = service(store, center)
        main.reminders = s
        main.show(.anytime)
        main.list.selectIDs([a])
        main.handler.perform("reminder.set")
        XCTAssertEqual(main.isPopoverOpenForTesting, .jumpStart)
        let picker = try XCTUnwrap(main.popoverControllerForTesting as? DatePickerController)
        XCTAssertTrue(picker.isAddingReminder, "opens on the reminder step")
        XCTAssertEqual(picker.input.placeholderString, "输入时间：3pm、20:00、下午3点")
        picker.typeForTesting("3pm")
        XCTAssertEqual(picker.suggestionTexts.map(\.title), ["今天 15:00", "明天 15:00", "周日 12月20日 15:00"])
        picker.pickHighlightedForTesting()
        let row = try store.task(a)
        XCTAssertEqual(row.when, .on(d, evening: false))
        XCTAssertEqual(row.reminderTime, "15:00")
        await settle(s, center) { center.requested > 0 }
        XCTAssertEqual(center.requested, 1, "first reminder asks for permission")
        try store.undo()
        XCTAssertNil(try store.task(a).reminderTime, "one undo")
        XCTAssertEqual(try store.task(a).when, .anytime)
        s.stop()
        main.window?.close()
    }

    /// 已有日期的项：提醒落在那一天（打「9」是那天的 9 点和 21 点），不改日期。Clear 清掉日期，提醒一起没了。
    func testAReminderOnADatedItemKeepsItsDay() throws {
        L10n.current = Localizer(languages: ["zh-Hans"])
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "A", notes: "", in: .anytime, after: nil)
        let later = LocalDay(year: 2027, month: 1, day: 5)
        try store.setWhen([a], .on(later, evening: false))
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        let picker = main.makeWhenPicker(for: [a], reminder: true)
        _ = picker.view
        picker.typeForTesting("9")
        XCTAssertEqual(picker.suggestionTexts.map(\.title), ["周二 1月5日 2027 09:00", "周二 1月5日 2027 21:00"])
        picker.pickHighlightedForTesting()
        XCTAssertEqual(try store.task(a).when, .on(later, evening: false))
        XCTAssertEqual(try store.task(a).reminderTime, "09:00")

        // 再打开：这一行显示提醒的时刻，清除只去掉日期和提醒。
        let again = main.makeWhenPicker(for: [a])
        _ = again.view
        XCTAssertEqual(again.reminderRowTitle, "提醒 09:00")
        again.pickClearForTesting()
        XCTAssertEqual(try store.task(a).when, .anytime)
        XCTAssertNil(try store.task(a).reminderTime)
        main.window?.close()
    }

    /// 今天的项：时间照常给今天、明天、后天（不锁在今天）。
    func testAReminderOnATodayItemStillOffersThreeDays() throws {
        L10n.current = Localizer(languages: ["zh-Hans"])
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "A", notes: "", in: .today, after: nil)
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        let picker = main.makeWhenPicker(for: [a], reminder: true)
        _ = picker.view
        picker.typeForTesting("3pm")
        XCTAssertEqual(picker.suggestionTexts.count, 3)
        main.window?.close()
    }

    /// 只打时间（不经过「添加提醒」）也一样：Jump Start 的输入框里「15pm」→ 今天还来得及就是今天 15:00（K2）。
    func testTypingATimeInJumpStartSetsTheReminderToo() throws {
        L10n.current = Localizer(languages: ["en"])
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "A", notes: "", in: .anytime, after: nil)
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["en"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        let picker = main.makeWhenPicker(for: [a])
        _ = picker.view
        XCTAssertFalse(picker.isAddingReminder)
        picker.typeForTesting("15pm")
        XCTAssertEqual(picker.suggestionTexts.first?.title, "Today at 15:00")
        picker.pickHighlightedForTesting()
        XCTAssertEqual(try store.task(a).reminderTime, "15:00")
        XCTAssertEqual(try store.task(a).when, .on(d, evening: false))
        main.window?.close()
    }

    func testAnUndatedReminderSchedulesForTodayAndShowsTheBell() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "A", notes: "", in: .anytime, after: nil)
        try store.setReminder([a], time: "09:30")
        let row = try store.task(a)
        XCTAssertEqual(row.reminderTime, "09:30")
        XCTAssertEqual(row.when, .on(d, evening: false), "no date → scheduled for today (§5.8)")
        // 行上显示铃铛 + HH:MM。
        XCTAssertEqual(TaskListModel.Row(row, view: .today, today: d).reminderTime, "09:30")
        try store.setStatus([a], .completed)
        XCTAssertNil(TaskListModel.Row(try store.task(a), view: .today, today: d).reminderTime, "closed rows show no bell")
    }

    /// Jump Start 的「＋ 添加提醒」不关弹窗：留在原地，换成输入时间（Things：→ + Add Reminder → Type a time）。
    func testJumpStartsAddReminderRowSwitchesToTheTimeStep() {
        var choice: DatePickerController.Choice?
        let picker = DatePickerController(localizer: Localizer(languages: ["zh-Hans"]), mode: .when, today: d) { choice = $0 }
        _ = picker.view
        picker.pickReminder()
        XCTAssertNil(choice, "the panel stays open")
        XCTAssertTrue(picker.isAddingReminder)
    }

    func testStoreChangesAndUndoAreReconciledWithoutAskingForPermission() async throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let center = FakeCenter()
        center.status = .authorized
        let a = try store.create(title: "牙医", notes: "", in: .today, after: nil)
        let s = service(store, center)
        try store.setReminder([a], time: "23:30")
        await settle(s, center) { center.pending.count == 1 }
        XCTAssertEqual(center.pending.map(\.identifier), ["item:\(a)"])
        XCTAssertEqual(center.pending.first?.userInfo["url"], "errand://show?id=\(a)")

        try store.setStatus([a], .completed)
        await settle(s, center) { center.pending.isEmpty }
        XCTAssertTrue(center.pending.isEmpty, "closing stops the reminder")
        try store.undo()
        await settle(s, center) { center.pending.count == 1 }
        XCTAssertEqual(center.pending.map(\.identifier), ["item:\(a)"], "undo brings it back")
        XCTAssertEqual(center.requested, 0)
    }

    func testLaunchNeverRequestsPermissionAndDeniedShowsUncovered() async throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "A", notes: "", in: .today, after: nil)
        try store.setReminder([a], time: "23:30")
        for status in [NotificationPermission.notDetermined, .denied] {
            let center = FakeCenter()
            center.status = status
            let s = service(store, center)
            await settle(s, center) { s.status.uncovered == 1 }
            XCTAssertEqual(center.requested, 0, "\(status): no prompt on launch")
            XCTAssertTrue(center.pending.isEmpty)
            XCTAssertEqual(s.status.permission, status)
            XCTAssertEqual(s.status.uncovered, 1)
            s.stop()
        }
    }

    func testBannerShowsUncoveredCountAndEarliest() throws {
        L10n.current = Localizer(languages: ["zh-Hans"])
        let store = try CoreTaskStore.inMemory(today: d)
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        var status = ReminderStatus()
        status.permission = .denied
        status.desired = 2
        status.uncovered = 2
        status.earliestUncovered = "2026-12-18T20:00"
        status.gap = .permissionOff
        main.showReminderStatus(status)
        XCTAssertEqual(main.reminderBanner.text, "系统里关掉了 Errand 的通知，2 个提醒不会弹出，最早 今天 20:00")
        status.permission = .authorized
        status.gap = .rejected
        main.showReminderStatus(status)
        XCTAssertEqual(main.reminderBanner.text, "系统没有收下 2 个提醒，最早 今天 20:00")
        // 还在自动重试、超出数量轮候、用户自己关掉的：不提示，也收起已经显示的。
        status.willRetry = true
        main.showReminderStatus(status)
        XCTAssertNil(main.reminderBanner.text)
        status.willRetry = false
        for gap in [ReminderGap.overLimit, .turnedOff] {
            status.gap = gap
            main.showReminderStatus(status)
            XCTAssertNil(main.reminderBanner.text, gap.rawValue)
        }
        status.uncovered = 0
        main.showReminderStatus(status)
        XCTAssertNil(main.reminderBanner.text)
        status.missed = 1
        status.earliestMissed = "2026-12-18T09:00"
        main.showReminderStatus(status)
        XCTAssertEqual(main.reminderBanner.text, "错过了 1 个提醒，最早 今天 09:00")
        main.window?.close()
    }

    /// 「提醒设置…」打开的分页说清楚原因和怎么办，对应的按钮在。
    func testReminderSettingsExplainEveryGap() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        for language in ["zh-Hans", "en"] {
            let l = Localizer(languages: [language])
            L10n.current = l
            let settings = SettingsWindowController(store: store, paths: AppPaths(directory: URL(fileURLWithPath: "/tmp/none")), localizer: l)
            var status = ReminderStatus()
            status.uncovered = 2
            status.earliestUncovered = "2026-12-18T20:00"
            for (gap, permission) in [(ReminderGap.permissionOff, NotificationPermission.denied), (.notAsked, .notDetermined),
                                      (.turnedOff, .authorized), (.overLimit, .authorized), (.rejected, .authorized)] {
                status.gap = gap
                status.permission = permission
                settings.showReminderStatus(status)
                let key = "settings.reminders.gap.\(gap.rawValue)"
                XCTAssertNotEqual(l[key], key)
                XCTAssertTrue(settings.coverageLabel.stringValue.contains(l[key]), key)
                XCTAssertEqual(settings.openSystemButton.isHidden, gap != .permissionOff)
                XCTAssertEqual(settings.authorizeButton.isHidden, gap != .notAsked)
            }
            status.willRetry = true
            settings.showReminderStatus(status)
            XCTAssertTrue(settings.coverageLabel.stringValue.contains(l["settings.reminders.gap.retrying"]))
            status.uncovered = 0
            status.gap = nil
            settings.showReminderStatus(status)
            XCTAssertFalse(settings.coverageLabel.stringValue.contains("\n"))
        }
    }

    /// 设置里关掉通知：状态说明是自己关的，不当成系统没收下。
    func testTurningRemindersOffIsNotReportedAsAProblem() async throws {
        ReminderPreferences.enabled = false
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "A", notes: "", in: .today, after: nil)
        try store.setReminder([a], time: "23:30")
        let center = FakeCenter()
        let s = service(store, center)
        await settle(s, center) { s.status.uncovered == 1 }
        XCTAssertEqual(s.status.gap, .turnedOff)
        XCTAssertFalse(s.status.needsAttention)
        s.stop()
    }

    func testClickingAnItemOrAnOccurrenceReveals() async throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let center = FakeCenter()
        let s = service(store, center)
        var revealed: [TaskID] = []
        s.reveal = { revealed.append($0) }
        let a = try store.create(title: "A", notes: "", in: .today, after: nil)
        s.clicked(["key": "item:\(a)", "url": "errand://show?id=\(a)"])
        XCTAssertEqual(revealed, [a])

        let t = try store.create(title: "例会", notes: "", in: .anytime, after: nil)
        try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY;BYDAY=MO", reminderTime: "09:30"))
        let rule = try store.repeatRule(t).id
        s.clicked(["key": "occurrence:\(rule):2026-12-28"])
        XCTAssertEqual(revealed.count, 2)
        let copy = try store.task(revealed[1])
        XCTAssertEqual(copy.repeatBadge?.occurrence, LocalDay(year: 2026, month: 12, day: 28))
        XCTAssertEqual(copy.status, .open, "materialised, not completed")
        // 再点一次同一期：不再生成第二份。
        s.clicked(["key": "occurrence:\(rule):2026-12-28"])
        XCTAssertEqual(revealed[2], revealed[1])
        XCTAssertEqual(try store.repeatCopies(of: t).filter { $0.repeatBadge?.occurrence?.description == "2026-12-28" }.count, 1)
    }

    func testClicksBeforeTheLibraryOpensAreKept() throws {
        let center = FakeCenter()
        let morning = self.morning
        let s = ReminderService(center: center, clock: { morning })
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "A", notes: "", in: .today, after: nil)
        var revealed: [TaskID] = []
        s.reveal = { revealed.append($0) }
        s.clicked(["key": "item:\(a)"])
        XCTAssertTrue(revealed.isEmpty)
        s.start(store: store)
        XCTAssertEqual(revealed, [a], "a cold-start click is delivered once the library is open")
    }

    /// 退出：先停对账再关库。stop 之后的触发（DayClock、回到前台、排队的重试）什么都不做、不报错。
    func testStopBeforeClosingTheStoreEndsReconciliation() async throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let center = FakeCenter()
        let a = try store.create(title: "A", notes: "", in: .today, after: nil)
        let s = service(store, center)
        var errors: [Error] = []
        s.report = { errors.append($0) }
        try store.setReminder([a], time: "23:30")
        s.trigger(.wake)
        s.stop()
        store.close()
        s.trigger(.dayChanged)
        s.requestPermission()
        let before = center.pending.count
        await settle(s, center)
        XCTAssertNil(s.coordinator)
        XCTAssertNil(s.status.lastError)
        XCTAssertTrue(errors.isEmpty)
        XCTAssertEqual(center.requested, 0)
        XCTAssertEqual(center.pending.count, before, "nothing booked or removed after stop")
    }

    /// 试用库（ERRAND_DATA_DIR）不取消正式库已交给系统的预约。
    func testATrialLibraryLeavesTheDefaultLibrarysBookingsAlone() async throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let center = FakeCenter()
        let real = ScheduledNotification(identifier: "item:users-real-task", title: "真实",
                                         fire: DateComponents(year: 2026, month: 12, day: 19, hour: 9, minute: 0),
                                         userInfo: ["key": "item:users-real-task"])
        center.pending = [real]
        let morning = self.morning
        let s = ReminderService(center: center, library: URL(fileURLWithPath: "/tmp/errand-trial/errand.sqlite"),
                                clock: { morning })
        let a = try store.create(title: "A", notes: "", in: .today, after: nil)
        try store.setReminder([a], time: "23:30")
        s.start(store: store)
        await settle(s, center) { center.pending.count == 2 }
        XCTAssertTrue(center.pending.contains(real), "the user's real booking survives a trial run")
        XCTAssertEqual(center.pending.count, 2)
        XCTAssertEqual(s.status.covered, 1)
        s.stop()
    }

    /// 对账正写到一半时退出：stop 之后这一轮不再读回、不再规划，库关了也不会被访问。
    func testStopDuringAnInFlightReconcileEndsIt() async throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let center = FakeCenter()
        let a = try store.create(title: "A", notes: "", in: .today, after: nil)
        try store.setReminder([a], time: "23:30")
        center.pauseAdd = true
        let s = service(store, center)
        await settle(s, center)
        let coordinator = try XCTUnwrap(s.coordinator)
        s.stop()
        store.close()
        center.resumeAdd()
        await settle(s, center)
        XCTAssertNil(coordinator.status.lastError, "no planner call on the closed library")
        XCTAssertEqual(coordinator.status.covered, 0, "the read-back plan never ran")
    }
}

/// K2 复查：悬停的日历不贴着内容区的左边（Things 留了空），离复选框约 6pt；今天、项目列表、收起侧边栏都一样。
@MainActor
final class HoverDateMarginTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    func testTheHoverIconHasRoomInsideTheContentPane() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("罗马度假")
        let a = try store.create(title: "A", notes: "", in: .today, after: nil)
        let b = try store.create(title: "B", notes: "", in: .project(p), after: nil)
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        let window = try XCTUnwrap(main.window)
        window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
        defer { window.close() }
        func check(_ view: ViewID, _ id: TaskID, _ note: String) throws {
            main.show(view)
            window.layoutIfNeeded()
            let cell = try XCTUnwrap(main.list.cellView(id), note)
            cell.setHovered(true)
            cell.layoutSubtreeIfNeeded()
            let pane = try XCTUnwrap(main.list.view.superview, note)
            let icon = cell.hoverDateButton.convert(cell.hoverDateButton.bounds, to: pane)
            let box = cell.checkbox.convert(cell.checkbox.bounds, to: pane)
            XCTAssertGreaterThanOrEqual(icon.minX - pane.bounds.minX, 6, "\(note): not touching the pane edge")
            // 画得出来：整个图标在单元格里（行在滚动区域里，伸到外面会被裁掉）。
            XCTAssertGreaterThanOrEqual(cell.hoverDateButton.frame.minX, 0, "\(note): inside the cell")
            XCTAssertEqual((box.minX + 6) - icon.maxX, 6, accuracy: 1.5, "\(note): ~6pt to the checkbox's box")
            cell.setHovered(false)
        }
        try check(.today, a, "Today")
        try check(.project(p), b, "project")
        main.toggleSidebar()
        window.layoutIfNeeded()
        try check(.today, a, "collapsed sidebar")
    }
}

/// K2 复查：行、卡片、分组标题和列表上方的标题、项目备注、标签栏共用 ListMetrics.leadingInset，一起往右挪，彼此仍然对齐。
@MainActor
final class ListLeadingAlignmentTests: XCTestCase {
    func testTitleTagBarNotesAndCheckboxesMoveTogether() throws {
        let d = LocalDay(year: 2026, month: 12, day: 18)
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("罗马度假")
        let a = try store.create(title: "A", notes: "", in: .project(p), after: nil)
        _ = try store.createTag("跑腿", on: [a])
        try store.edit(p, title: nil, notes: "去看 Antonia")
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        let window = try XCTUnwrap(main.window)
        window.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
        defer { window.close() }
        main.show(.project(p))
        window.layoutIfNeeded()
        let list = main.list.view
        func x(_ v: NSView) -> CGFloat { v.convert(v.bounds, to: list).minX }
        let cell = try XCTUnwrap(main.list.cellView(a))
        cell.layoutSubtreeIfNeeded()
        let inset = ListMetrics.leadingInset
        // 方框在 28pt 热区里左边还有 6pt 空白。
        XCTAssertEqual(x(cell.checkbox) + 6, 12 + inset, accuracy: 0.5, "checkbox box")
        XCTAssertEqual(x(main.titleView.icon), 18 + inset, accuracy: 0.5, "list title icon")
        XCTAssertEqual(x(main.headerBar.tagBar), 12 + inset, accuracy: 0.5, "tag bar")
        XCTAssertEqual(x(main.projectNotes.editor), 18 + inset, accuracy: 0.5, "project notes")
        XCTAssertEqual(x(main.titleView.icon), x(main.projectNotes.editor), accuracy: 0.5, "title and notes line up")
        XCTAssertEqual(x(main.headerBar.tagBar), x(cell.checkbox) + 6, accuracy: 0.5, "tag bar and checkbox box line up")
    }
}
