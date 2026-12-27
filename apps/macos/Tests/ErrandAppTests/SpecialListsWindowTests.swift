// N34 · 明天、任意一天的页、「笔记」在窗口里：Quick Find、链接、显示 › 前往打开它们，标题和图标，⌘N 带上那一天，
// 从别的窗口拖进来就改到那一天，重启后窗口还是这一页；零点以后明天换成新的一天，等到了的那一天的页变成今天。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandQuickFind
import ErrandStore
import XCTest
@testable import ErrandApp
@testable import ErrandList
@testable import ErrandSidebar

@MainActor
final class SpecialListsWindowTests: XCTestCase {
    /// 2026-12-30，周三。
    private let d = LocalDay(year: 2026, month: 12, day: 30)
    private var newYear: LocalDay { d.adding(days: 2) }
    private var store: CoreTaskStore!
    private var mains: [MainWindowController] = []
    private var apps: [TestApp] = []
    private var dir: URL?
    private var saved: Localizer?

    override func setUp() async throws {
        saved = L10n.current
        L10n.current = Localizer(languages: ["zh-Hans"])
        store = try CoreTaskStore.inMemory(today: d)
    }

    override func tearDown() async throws {
        if let saved { L10n.current = saved }
        for main in mains { main.window?.close() }
        mains = []
        for t in apps {
            t.app.windows.forEach { $0.window?.orderOut(nil) }
            t.app.shutdown()
        }
        apps = []
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func window(_ view: ViewID = .inbox) -> MainWindowController {
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        mains.append(main)
        main.show(view)
        return main
    }

    private func titles(_ main: MainWindowController) -> [String] { main.list.modelForApp.taskRows.map(\.title) }

    /// 在 Quick Find 里打字再回车。
    private func find(_ text: String, in main: MainWindowController) {
        main.quickFind.open(typing: text)
        XCTAssertTrue(main.quickFind.returnPressed(composing: false), text)
    }

    // MARK: Quick Find

    func testQuickFindOpensTomorrowNotesAndTheDayThatWasTyped() throws {
        let main = window()
        let cases: [(String, ViewID, String)] = [
            ("明天", .tomorrow, "明天"), ("tomorrow", .tomorrow, "明天"), ("12/31", .tomorrow, "明天"), ("12/30", .today, "今天"),
            ("周五", .day(newYear), "1月1日 周五"), ("in 3 days", .day(d.adding(days: 3)), "1月2日 周六"),
            ("notes", .notes, "笔记"), ("笔记", .notes, "笔记"),
        ]
        for (text, view, title) in cases {
            main.show(.inbox)
            find(text, in: main)
            XCTAssertEqual(main.currentView, view, text)
            XCTAssertEqual(main.titleView.label.stringValue, title, text)
        }
    }

    func testTheGoToRowHasTheCalendarIconAndSettingsTheGear() throws {
        let main = window()
        func rows(_ text: String?) -> [NSStackView] {
            main.quickFind.open(typing: text)
            let panel = QuickFindPanelController(controller: main.quickFind, localizer: main.localizer)
            _ = panel.view
            panel.viewDidAppear()
            defer { panel.viewWillDisappear() }
            let table = panel.tableForTesting
            return (0..<table.numberOfRows).compactMap { table.view(atColumn: 0, row: $0, makeIfNecessary: true) as? NSStackView }
        }
        func label(_ row: NSStackView?) -> String? { (row?.arrangedSubviews.last as? NSTextField)?.stringValue }
        let day = rows("周五").first
        XCTAssertEqual((day?.arrangedSubviews.first as? ListIconView)?.icon, .day)
        XCTAssertEqual(label(day), "前往 1月1日 周五")
        let settings = rows(nil).last
        XCTAssertEqual(label(settings), "设置")
        XCTAssertNotNil((settings?.arrangedSubviews.first as? NSImageView)?.image, "a grey gear, so the names line up")
    }

    /// 在列表里直接打字（Type Travel）：打的字也在查找框里，接着打「1」「/1」就是 1/1。
    func testTheTypedTextIsInTheField() throws {
        let main = window()
        main.window?.orderBack(nil)
        main.openQuickFind(typing: "周五")
        let panel = try XCTUnwrap(main.panelForTesting?.controller as? QuickFindPanelController)
        XCTAssertEqual(panel.fieldForTesting.stringValue, "周五")
        XCTAssertEqual(panel.fieldForTesting.currentEditor()?.selectedRange, NSRange(location: 2, length: 0), "keep typing")
        main.window?.orderOut(nil)
    }

    /// Errand.app 里面板一成为 key，系统就先把焦点给了输入框：打的字照样要在，光标在末尾（不是全选，不然接着打就盖掉了）。
    func testTheTypedTextSurvivesTheSystemFocusingTheFieldFirst() throws {
        let main = window()
        main.quickFind.open(typing: "周五")
        let panel = QuickFindPanelController(controller: main.quickFind, localizer: main.localizer)
        let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 360), styleMask: .titled, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        host.contentView = panel.view
        host.makeFirstResponder(panel.fieldForTesting)
        panel.focusInitialResponder()
        XCTAssertEqual(panel.fieldForTesting.stringValue, "周五")
        XCTAssertEqual(panel.fieldForTesting.currentEditor()?.selectedRange, NSRange(location: 2, length: 0))
        panel.viewWillDisappear()
        host.close()
    }

    /// 侧边栏里没有的列表打开时哪一行都不选中，点「今天」才回得去。
    func testTheSidebarSelectsNothingForAListItDoesNotHave() {
        let main = window(.today)
        let table = main.sidebar.tableForTesting
        let today = table.selectedRow
        XCTAssertGreaterThanOrEqual(today, 0)
        for view in [ViewID.tomorrow, .day(newYear), .notes, .deadlines] {
            main.show(view)
            XCTAssertEqual(table.selectedRow, -1, "\(view)")
            table.selectRowIndexes([today], byExtendingSelection: false)
            XCTAssertEqual(main.currentView, .today, "a click on Today leaves \(view)")
        }
    }

    // MARK: 编辑

    func testCommandNOnADayPageGivesTheNewToDoThatDate() throws {
        for (view, day) in [(ViewID.tomorrow, d.adding(days: 1)), (.day(newYear), newYear)] {
            let main = window(view)
            XCTAssertNil(main.dispatcher.disabledReason(for: "todo.create", in: main.focusContext))
            main.list.createTask()
            main.list.updateDraftForApp(title: "新的")
            main.list.commitDraft()
            let id = try XCTUnwrap(store.query(view).rows.first?.id, "\(view)")
            XCTAssertEqual(try store.task(id).when, .on(day, evening: false))
        }
    }

    func testAToDoDraggedFromAnotherWindowIsMovedToThatDay() throws {
        let a = try store.create(title: "a", notes: "", in: .day(newYear), after: nil)
        let b = try store.create(title: "b", notes: "", in: .inbox, after: nil)
        let from = window(.inbox), to = window(.day(newYear))
        let table = from.list.tableForTesting
        let pasteboard = NSPasteboard(name: .init("errand.test.\(UUID())"))
        pasteboard.clearContents()
        pasteboard.writeObjects([try XCTUnwrap(from.list.tableView(table, pasteboardWriterForRow: 0))])
        let info = WindowDrag(pasteboard)
        let target = to.list.tableForTesting
        XCTAssertEqual(to.list.tableView(target, validateDrop: info, proposedRow: 0, proposedDropOperation: .above), .move)
        XCTAssertTrue(to.list.tableView(target, acceptDrop: info, row: 0, dropOperation: .above))
        XCTAssertEqual(to.list.rowIDsForTesting, [b, a])
        XCTAssertEqual(titles(from), [])
        XCTAssertEqual(try store.task(b).when, .on(newYear, evening: false))
    }

    /// ⌥⌘V：计划没有可给的日子，某一天的页有。
    func testCopiedToDosCanBeMovedToADayPage() throws {
        let a = try store.create(title: "a", notes: "", in: .inbox, after: nil)
        let main = window(.inbox)
        let board = NSPasteboard(name: .init("errand.test.\(UUID())"))
        defer { board.releaseGlobally() }
        main.handler.pasteboard = board
        AppCommandHandler.writeCopied([(a, "a")], to: board)
        main.show(.tomorrow)
        XCTAssertNil(main.dispatcher.disabledReason(for: "todo.move_copied_here", in: main.focusContext))
        main.handler.perform("todo.move_copied_here")
        XCTAssertEqual(try store.task(a).when, .on(d.adding(days: 1), evening: false))
        XCTAssertEqual(main.list.selection, [a])
        main.show(.notes)
        main.handler.perform("todo.move_copied_here")
        XCTAssertEqual(try store.task(a).when, .on(d.adding(days: 1), evening: false), "not into Notes")
    }

    func testNotesIsReadOnlyLikeTheOtherHiddenLists() {
        let main = window(.notes)
        XCTAssertEqual(main.listKind, .filtered)
        for id in ["todo.create", "todo.create_below", "note.create", "edit.paste", "todo.move_copied_here"] {
            XCTAssertNotNil(main.dispatcher.disabledReason(for: id, in: main.focusContext), "\(id) would do nothing here")
        }
    }

    // MARK: 零点

    func testAtMidnightTomorrowRollsOverAndADayThatHasComeBecomesToday() throws {
        try store.notify(.launch)
        _ = try store.create(title: "年底", notes: "", in: .tomorrow, after: nil)
        _ = try store.create(title: "元旦", notes: "", in: .day(newYear), after: nil)
        let tomorrow = window(.tomorrow), day = window(.day(newYear))
        XCTAssertEqual(titles(tomorrow), ["年底"])
        try store.setToday(d.adding(days: 1))
        try store.notify(.tick)
        XCTAssertEqual(titles(tomorrow), ["元旦"])
        XCTAssertEqual(day.currentView, .day(newYear), "the window keeps its date")
        try store.setToday(newYear)
        try store.notify(.tick)
        XCTAssertEqual(titles(tomorrow), [])
        XCTAssertEqual(day.currentView, .today)
        XCTAssertEqual(day.titleView.label.stringValue, "今天")
        XCTAssertTrue(titles(day).contains("元旦"))
    }

    // MARK: 重启

    func testWindowsOnThesePagesComeBackAfterARelaunch() throws {
        let dir = URL(fileURLWithPath: "/tmp/dbk-\(UUID().uuidString.prefix(8))", isDirectory: true)
        self.dir = dir
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func launch() -> TestApp {
            let t = TestApp(directory: dir, defaults: scratchDefaults(), restoresWindows: true)
            t.app.windowLayoutSaveDelay = 0
            t.launch()
            apps.append(t)
            return t
        }
        let first = launch()
        let day = try XCTUnwrap(first.app.store).today.adding(days: 40)
        try XCTUnwrap(first.app.main).show(.tomorrow)
        _ = first.app.newWindow(showing: .day(day))
        _ = first.app.newWindow(showing: .notes)
        first.app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        first.app.windows.forEach { $0.window?.orderOut(nil) }

        let second = launch()
        XCTAssertEqual(Set(second.app.windows.map(\.currentView)), [.tomorrow, .day(day), .notes])
    }
}
