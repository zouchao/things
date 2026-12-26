// N27 · 把重复任务挪到别的日子（Things 3.23：Make Exception / Update Rule）。真实核心（内存库）+ 真实窗口，
// 询问框由 `rescheduleOverride` 代答。
// - 固定日程的预测行、模板，挪到日程里没有的日子：每个入口都问（When 弹窗、卡片里的日期、悬停的日历、⌃] ⌃[、
//   今天 / 今晚、计划里拖动、拖到侧边栏的今天）。
// - 不问：已生成的副本、完成后模式、普通任务、日程里已有的日子、某天、随时、一次几个重复任务。
// - 「仅此一次」落实那一份再改期，规则不变；「更新规则」以后的都跟着走；取消（Esc）什么都不写。都是一步撤销。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandApp
@testable import ErrandList
@testable import ErrandSidebar

@MainActor
final class RepeatRescheduleTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18) // 周五
    private let mon = LocalDay(year: 2026, month: 12, day: 21)
    private let tue = LocalDay(year: 2026, month: 12, day: 22)

    private var mains: [MainWindowController] = []
    private var asked: [RescheduleQuestion] = []
    private var answer: RescheduleAnswer? = .exception
    private var store: CoreTaskStore!
    private var main: MainWindowController!
    private var t: TaskID = ""

    override func setUp() async throws {
        _ = NSApplication.shared
        L10n.current = Localizer(languages: ["zh-Hans"])
        asked = []
        answer = .exception
        store = try CoreTaskStore.inMemory(today: d)
        t = try template("周会")
        // 计划里 22 日、23 日各有一项：有那一天的标题可以拖到下面。
        for day in [tue, LocalDay(year: 2026, month: 12, day: 23)] {
            let id = try store.create(title: "占位", notes: "", in: .anytime, after: nil)
            try store.setWhen([id], .on(day, evening: false))
        }
        main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                    dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                    defaults: scratchDefaults(), frameAutosaveName: nil)
        main.rescheduleOverride = { [unowned self] in asked.append($0); return answer }
        mains.append(main)
        main.show(.upcoming)
    }

    override func tearDown() async throws {
        for main in mains { main.window?.close() }
        mains = []
        main = nil
        store = nil
    }

    // MARK: 工具

    private func template(_ title: String, _ rule: String = "FREQ=WEEKLY;BYDAY=MO", mode: RepeatMode = .schedule,
                          lead: Int? = nil) throws -> TaskID {
        let t = try store.create(title: title, notes: "", in: .anytime, after: nil)
        try store.setRepeat(t, RepeatSetting(mode: mode, rule: rule, leadDays: lead))
        return t
    }

    private func key(_ day: LocalDay, _ template: TaskID? = nil) -> TaskID { "\(template ?? t)@\(day)" }

    private func rule(_ id: TaskID? = nil) throws -> String { try store.repeatRule(id ?? t).setting.rule }

    private func copies() throws -> [LocalDay] {
        try store.repeatCopies(of: t).compactMap { if case .on(let d, _) = $0.when { d } else { nil } }
    }

    private func next() throws -> LocalDay? {
        try store.query(.upcoming).rows.first { $0.repeatBadge?.isForecast == true }.flatMap {
            if case .on(let d, _) = $0.when { d } else { nil }
        }
    }

    private func select(_ ids: TaskID...) {
        main.list.selectIDs(Set(ids))
        XCTAssertEqual(Set(main.list.selection), Set(ids))
    }

    private func drag(_ id: TaskID) throws -> WindowDrag {
        let row = try XCTUnwrap(main.list.modelForTesting.rows.firstIndex { $0.id == id })
        let pasteboard = NSPasteboard(name: .init("errand.test.\(UUID())"))
        pasteboard.clearContents()
        let writer = try XCTUnwrap(main.list.tableView(main.list.tableForTesting, pasteboardWriterForRow: row))
        pasteboard.writeObjects([writer])
        return WindowDrag(pasteboard)
    }

    /// 在计划里把一行拖到 `day` 那一组的标题下面。
    @discardableResult
    private func dropInUpcoming(_ id: TaskID, on day: LocalDay) throws -> Bool {
        let header = try XCTUnwrap(main.list.modelForTesting.rows.firstIndex { $0.kind == .header && $0.section == .day(day) })
        let info = try drag(id)
        let table = main.list.tableForTesting
        XCTAssertEqual(main.list.tableView(table, validateDrop: info, proposedRow: header + 1, proposedDropOperation: .above), .move)
        let ok = main.list.tableView(table, acceptDrop: info, row: header + 1, dropOperation: .above)
        settle()
        return ok
    }

    private func dropOnSidebar(_ id: TaskID, _ view: ViewID) throws {
        let table = main.sidebar.tableForTesting
        let row = try XCTUnwrap(main.sidebar.rowsForTesting.firstIndex { $0.shape == .item(view) })
        XCTAssertTrue(main.sidebar.tableView(table, acceptDrop: try drag(id), row: row, dropOperation: .on))
        settle()
    }

    /// 拖放的询问在放下之后的下一轮才出现。
    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }

    private func assertAsked(_ to: LocalDay, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(asked.map(\.to), [to], message, file: file, line: line)
        XCTAssertEqual(asked.first?.from, mon, message, file: file, line: line)
        XCTAssertEqual(asked.first?.title, "周会", message, file: file, line: line)
    }

    // MARK: 每个入口

    /// 每个能改日期的入口：都问；取消什么都不写；仅此一次只动这一份；更新规则改规则；各一步撤销，撤销后和原来一样。
    func testEveryWayToRedateAsksAndObeysTheAnswer() throws {
        let fri = d
        let ways: [(String, LocalDay, () throws -> Void)] = [
            ("⌃]", tue, { self.main.handler.perform("when.next_day") }),
            ("⌃[", LocalDay(year: 2026, month: 12, day: 20), { self.main.handler.perform("when.prev_day") }),
            ("today", fri, { self.main.handler.perform("when.today") }),
            ("evening", fri, { self.main.handler.perform("when.evening") }),
            ("When picker", tue, { self.main.apply(.when(.on(self.tue, evening: false)), toWhenOf: self.main.list.selection) }),
            ("typed", tue, { self.main.apply(.text("2026-12-22"), toWhenOf: self.main.list.selection) }),
            ("drag in Upcoming", tue, { try self.dropInUpcoming(self.key(self.mon), on: self.tue) }),
            ("drag onto Today", fri, { try self.dropOnSidebar(self.key(self.mon), .today) }),
        ]
        for (name, to, act) in ways {
            // 取消
            asked = []
            answer = nil
            select(key(mon))
            let (revision, rows) = (store.revision, main.list.rowIDsForTesting)
            try act()
            assertAsked(to, name)
            XCTAssertEqual(store.revision, revision, "\(name): cancel writes nothing")
            XCTAssertEqual(main.list.rowIDsForTesting, rows, "\(name): the row is back where it was")

            // 仅此一次
            asked = []
            answer = .exception
            select(key(mon))
            try act()
            assertAsked(to, name)
            XCTAssertEqual(store.revision, revision + 1, "\(name): one command")
            XCTAssertEqual(try copies(), [to], name)
            XCTAssertEqual(try rule(), "FREQ=WEEKLY;BYDAY=MO", name)
            XCTAssertEqual(try next(), LocalDay(year: 2026, month: 12, day: 28), name)
            try store.undo()
            XCTAssertEqual(try copies(), [], "\(name): undo removes the copy")
            XCTAssertEqual(main.list.rowIDsForTesting, rows, name)

            // 更新规则
            asked = []
            answer = .updateRule
            select(key(mon))
            try act()
            assertAsked(to, name)
            let weekday = to == tue ? "TU" : to == fri ? "FR" : "SU"
            XCTAssertEqual(try rule(), "FREQ=WEEKLY;BYDAY=\(weekday)", name)
            XCTAssertEqual(store.history.undoCommandID, "repeat.reschedule", name)
            let after = main.list.rowIDsForTesting
            try store.undo()
            XCTAssertEqual(try rule(), "FREQ=WEEKLY;BYDAY=MO", "\(name): undo restores the rule")
            XCTAssertEqual(main.list.rowIDsForTesting, rows, name)
            try store.redo()
            XCTAssertEqual(main.list.rowIDsForTesting, after, "\(name): redo")
            try store.undo()
        }
        XCTAssertNil(main.lastReportedErrorForTesting)
    }

    /// 悬停的日历、⌘S：预测行打开 Jump Start；选好的日子走同一个询问。
    func testTheHoverCalendarOpensJumpStartForAForecast() throws {
        let id = key(mon)
        let row = try XCTUnwrap(main.list.modelForTesting.rows.firstIndex { $0.id == id })
        let cell = try XCTUnwrap(main.list.tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        cell.setHovered(true)
        XCTAssertFalse(cell.hoverDateButton.isHidden)
        cell.hoverDateButton.performClick(nil)
        XCTAssertEqual(main.isPopoverOpenForTesting, .jumpStart)
        XCTAssertEqual(main.list.selection, [id])
        XCTAssertEqual(asked, [], "opening the picker asks nothing")

        // 弹窗知道这一期现在的日子：有「清除」；只打时间时落在那一天，不问。
        let picker = main.makeWhenPicker(for: [id], reminder: true)
        _ = picker.view
        picker.typeForTesting("15:00")
        picker.pickHighlightedForTesting()
        XCTAssertEqual(try copies(), [mon])
        XCTAssertEqual(try store.repeatCopies(of: t).first?.reminderTime, "15:00")
        XCTAssertEqual(asked, [])
        try store.undo()
        let plain = main.makeWhenPicker(for: [id])
        _ = plain.view
        XCTAssertTrue(plain.hasClearRow)
    }

    /// 选中跟着走：再按一次 ⌃] 挪的是刚落实的那一份，不再问。
    func testTheSelectionFollowsTheMovedOccurrence() throws {
        select(key(mon))
        main.handler.perform("when.next_day")
        let copy = try XCTUnwrap(try store.repeatCopies(of: t).first)
        XCTAssertEqual(main.list.selection, [copy.id])
        main.handler.perform("when.next_day")
        XCTAssertEqual(asked.count, 1, "the copy moves on its own")
        XCTAssertEqual(try copies(), [LocalDay(year: 2026, month: 12, day: 23)])
        try store.undo()
        try store.undo()

        answer = .updateRule
        select(key(mon))
        main.handler.perform("when.next_day")
        XCTAssertEqual(main.list.selection, [key(tue)], "the same occurrence under its new date")
    }

    /// 卡片开着时改日期（Things 3.25.3 修过这里的显示）：卡片跟到新的那一行，写着新日期；取消时卡片不动。
    func testAnOpenCardFollowsTheMovedOccurrence() throws {
        for (reply, command) in [(RescheduleAnswer.exception, "when.next_day"), (.updateRule, "repeat.reschedule")] {
            select(key(mon))
            main.list.expandCard(key(mon))
            answer = nil
            main.handler.perform("when.next_day")
            XCTAssertEqual(main.list.modelForTesting.expandedID, key(mon))
            answer = reply
            main.handler.perform("when.next_day")
            XCTAssertEqual(store.history.undoCommandID, command)
            let open = try XCTUnwrap(main.list.modelForTesting.expandedID, command)
            XCTAssertEqual(try store.row(of: open).when, .on(tue, evening: false), command)
            XCTAssertEqual(main.list.selection, [open], command)
            try store.undo()
        }
        XCTAssertNil(main.lastReportedErrorForTesting)
    }

    /// 卡片里的日期：原地的输入框走同一个询问；点掉计划日期是「随时」，不问，也落实成副本。
    func testTheDateFieldsInTheCard() throws {
        select(key(mon))
        main.list.expandCard(key(mon))
        XCTAssertTrue(main.list.editDateInOpenCard(.when))
        let picker = try XCTUnwrap(main.list.makeInlineDatePicker?([key(mon)], .when) {} as? DatePickerController)
        picker.typeForTesting("2026-12-22")
        picker.pickHighlightedForTesting()
        assertAsked(tue, "card field")
        XCTAssertEqual(try copies(), [tue])
        try store.undo()

        asked = []
        select(key(mon))
        main.list.expandCard(key(mon))
        main.list.card(key(mon), didRemoveChip: .when)
        XCTAssertEqual(asked, [])
        XCTAssertEqual(try store.repeatCopies(of: t).map(\.when), [.anytime])
        XCTAssertNil(main.lastReportedErrorForTesting)
    }

    /// 移到今天（⌥⌘V 走的同一条路）：取消了就不播报「已移动」。
    func testCancelIsNotAnnouncedAsAMove() throws {
        answer = nil
        select(key(mon))
        let before = main.list.lastAnnouncement
        main.list.move([key(mon)], to: .today)
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(main.list.lastAnnouncement, before)
        answer = .exception
        main.list.move([key(mon)], to: .today)
        XCTAssertEqual(main.list.lastAnnouncement, L10n["announce.moved"])
        XCTAssertEqual(try copies(), [d])
    }

    /// 重复项目在列表里也是一行：整份挪，规则一样问。
    func testARepeatingProjectAsksFromItsHeaderToo() throws {
        let p = try store.createProject("月度复盘")
        _ = try store.create(title: "整理数据", notes: "", in: .project(p), after: nil)
        try store.setRepeat(p, RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY;BYDAY=MO"))
        main.show(.project(p))
        main.apply(.when(.on(tue, evening: false)), toWhenOf: [p])
        XCTAssertEqual(asked.map(\.title), ["月度复盘"])
        let copy = try XCTUnwrap(try store.repeatCopies(of: p).first)
        XCTAssertEqual(copy.when, .on(tue, evening: false))
        XCTAssertEqual(try store.query(.project(copy.id)).rows.map(\.title), ["整理数据"])
        XCTAssertNil(main.lastReportedErrorForTesting)
    }

    // MARK: 模板

    func testATemplateAsksAboutItsNextOccurrence() throws {
        main.show(.repeating)
        select(t)
        answer = .updateRule
        main.handler.perform("when.next_day")
        assertAsked(tue, "template")
        XCTAssertEqual(try rule(), "FREQ=WEEKLY;BYDAY=TU")
        XCTAssertEqual(main.list.selection, [t])
        try store.undo()
        answer = .exception
        main.handler.perform("when.next_day")
        XCTAssertEqual(try copies(), [tue])
        XCTAssertEqual(try rule(), "FREQ=WEEKLY;BYDAY=MO")
        XCTAssertNil(main.lastReportedErrorForTesting)
    }

    // MARK: 不问

    /// UX17：已生成的副本（灰色图标）单独挪，任何入口都不问（文章 2803564：改副本不影响模板）。
    func testAGeneratedCopyNeverAsks() throws {
        let copy = try store.createNextOccurrence(t)
        select(copy)
        main.handler.perform("when.next_day")
        XCTAssertEqual(try copies(), [tue])
        try dropInUpcoming(copy, on: LocalDay(year: 2026, month: 12, day: 23))
        XCTAssertEqual(try copies(), [LocalDay(year: 2026, month: 12, day: 23)])
        main.apply(.when(.on(tue, evening: false)), toWhenOf: [copy])
        XCTAssertEqual(try copies(), [tue])
        try dropOnSidebar(copy, .today)
        XCTAssertEqual(try copies(), [d])
        XCTAssertEqual(asked, [])
        XCTAssertEqual(try rule(), "FREQ=WEEKLY;BYDAY=MO")
    }

    func testAfterCompletionMovesWithoutAsking() throws {
        let w = try template("浇花", "FREQ=DAILY;INTERVAL=7", mode: .afterCompletion)
        main.show(.repeating)
        select(w)
        main.handler.perform("when.next_day")
        XCTAssertEqual(asked, [])
        XCTAssertEqual(try store.repeatCopies(of: w).map(\.when), [.on(d.adding(days: 1), evening: false)])
        XCTAssertNil(main.lastReportedErrorForTesting)
    }

    func testSomedayAnytimeAndADayAlreadyInTheScheduleDoNotAsk() throws {
        for (command, when) in [("when.someday", When.someday), ("when.anytime", .anytime),
                                ("when.next_week", .on(LocalDay(year: 2026, month: 12, day: 28), evening: false))] {
            select(key(mon))
            main.handler.perform(command)
            XCTAssertEqual(try store.repeatCopies(of: t).map(\.when), [when], command)
            try store.undo()
        }
        try dropOnSidebar(key(mon), .someday)
        XCTAssertEqual(try store.repeatCopies(of: t).map(\.when), [.someday])
        XCTAssertEqual(asked, [])
        XCTAssertEqual(try rule(), "FREQ=WEEKLY;BYDAY=MO")
    }

    /// 文章 2803564：重复日程不能批量改。几个重复任务一起挪，各自是例外；和普通任务一起选时照常问那一个。
    func testSeveralSelected() throws {
        let other = try template("周报")
        select(key(mon), key(mon, other))
        main.handler.perform("when.next_day")
        XCTAssertEqual(asked, [])
        XCTAssertEqual(try copies(), [tue])
        XCTAssertEqual(Set(main.list.selection.compactMap { try? store.task($0).title }), ["周会", "周报"], "both copies stay selected")
        try store.undo()

        let plain = try store.create(title: "买票", notes: "", in: .inbox, after: nil)
        try store.setWhen([plain], .on(mon, evening: false))
        select(key(mon), plain)
        answer = .updateRule
        let before = store.revision
        main.handler.perform("when.next_day")
        assertAsked(tue, "mixed")
        XCTAssertEqual(store.revision, before + 1, "one command, one undo step")
        XCTAssertEqual(try rule(), "FREQ=WEEKLY;BYDAY=TU")
        XCTAssertEqual(try store.task(plain).when, .on(tue, evening: false))
    }

    // MARK: 询问框

    func testTheQuestionNamesTheToDoAndBothDays() throws {
        let q = RescheduleQuestion(templateID: t, title: "周会", from: mon, to: tue, occurrenceAfter: tue)
        for (lang, title, buttons) in [
            ("zh-Hans", "把“周会”从周一 12月21日移到周二 12月22日？", ["仅此一次", "更新规则", "取消"]),
            ("en", "Move “周会” from Mon, 12/21 to Tue, 12/22?", ["Make Exception", "Update Rule", "Cancel"]),
        ] {
            L10n.current = Localizer(languages: [lang])
            let alert = OrganizeAlerts.reschedule(q, localizer: L10n.current)
            XCTAssertEqual(alert.messageText, title)
            XCTAssertFalse(alert.informativeText.isEmpty)
            XCTAssertEqual(alert.buttons.map(\.title), buttons)
            XCTAssertEqual(alert.buttons[0].keyEquivalent, "\r", "Return: only this one")
            XCTAssertEqual(alert.buttons[2].keyEquivalent, "\u{1b}", "Escape cancels in every language")
        }
        XCTAssertEqual(OrganizeAlerts.rescheduleAnswer(.alertFirstButtonReturn), .exception)
        XCTAssertEqual(OrganizeAlerts.rescheduleAnswer(.alertSecondButtonReturn), .updateRule)
        XCTAssertNil(OrganizeAlerts.rescheduleAnswer(.alertThirdButtonReturn))
        XCTAssertNil(OrganizeAlerts.rescheduleAnswer(.cancel))
    }

    /// 真的把键送进询问框：回车是「仅此一次」，Esc 是「取消」（中文标题的取消按钮 AppKit 不会自动配 Esc）。不显示窗口。
    func testReturnAndEscapeReachTheirButtons() throws {
        final class Recorder: NSObject {
            var pressed: [String] = []
            @objc func press(_ sender: NSButton) { pressed.append(sender.title) }
        }
        let q = RescheduleQuestion(templateID: t, title: "周会", from: mon, to: tue, occurrenceAfter: tue)
        let alert = OrganizeAlerts.reschedule(q, localizer: L10n.current)
        alert.layout()
        let recorder = Recorder()
        for button in alert.buttons {
            button.target = recorder
            button.action = #selector(Recorder.press(_:))
        }
        for (characters, code) in [("\r", UInt16(36)), ("\u{1b}", 53)] {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                       windowNumber: alert.window.windowNumber, context: nil, characters: characters,
                                                       charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            XCTAssertTrue(alert.window.performKeyEquivalent(with: event))
        }
        XCTAssertEqual(recorder.pressed, ["仅此一次", "取消"])
    }
}
