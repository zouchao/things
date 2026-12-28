// J3：日期相关的收尾，照 Things 3。
// - 继续搜索的结果页：任务行和列表一样，以后某天开始的写开始日、日志里的写完成日（灰色日期块）；
// - 行的右键菜单「计划…」「截止日期…」打开收起的行下面那个日期面板；
// - 收起的行上的日期面板（⌘S / ⇧⌘D / 右键菜单）：没有箭头的深色小面板，挂在行的正下方（不是 NSPopover）；
//   Esc 关闭、回车选、打字进自然语言输入框；
// - 快速添加的目标菜单有「无项目」：存成随时、不属于任何项目（Things：Move → No Project 把收件箱的项放进随时）。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class DatesThingsTests: XCTestCase {
    /// 2026-12-21 周一。
    private let d = LocalDay(year: 2026, month: 12, day: 21)
    private var main: MainWindowController?

    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    override func tearDown() {
        main?.window?.close()
        main = nil
        super.tearDown()
    }

    private func open(_ store: CoreTaskStore, _ view: ViewID) -> MainWindowController {
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        self.main = main
        main.window?.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
        main.window?.orderFront(nil)
        main.show(view)
        main.window?.layoutIfNeeded()
        return main
    }

    private func table(_ main: MainWindowController) throws -> NSTableView { try XCTUnwrap(main.list.tableForFocus as? NSTableView) }

    private func rowIndex(_ id: TaskID, _ main: MainWindowController) throws -> Int {
        try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == id })
    }

    // MARK: 搜索结果页

    func testSearchResultsShowTheStartDateChipOrTheBlueCompletionDate() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        try store.setLogMode(.immediate)
        let later = try store.create(title: "打印讲义", notes: "", in: .anytime, after: nil)
        try store.setWhen([later], .on(LocalDay(year: 2027, month: 1, day: 13), evening: false))
        let done = try store.create(title: "打印机墨盒", notes: "", in: .anytime, after: nil)
        try store.setStatus([done], .completed)
        let plain = try store.create(title: "打印照片", notes: "", in: .anytime, after: nil)
        let model = SearchPageModel(query: "打印", results: try store.fullSearch("打印"), localizer: Localizer(languages: ["zh-Hans"]),
                                    today: d, task: { try? store.task($0) })
        let chips = Dictionary(uniqueKeysWithValues: model.rows.map { ($0.result.id, $0.dateChip ?? "") })
        XCTAssertEqual(chips[later], "1月13日")
        XCTAssertEqual(chips[done], "", "logged: no chip but the completion day")
        XCTAssertEqual(model.rows.compactMap(\.closedDate), ["今天"])
        XCTAssertEqual(model.rows.first { $0.closedDate != nil }?.result.id, done)
        XCTAssertEqual(chips[plain], "")
    }

    // MARK: 右键菜单 → 日期面板

    func testContextMenuWhenAndDeadlineOpenTheDatePanelForTheSelection() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .anytime, after: nil)
        let b = try store.create(title: "b", notes: "", in: .anytime, after: a)
        let main = open(store, .anytime)
        main.list.selectIDs([a, b])
        let menu = try XCTUnwrap(main.list.contextMenuForTesting(row: try rowIndex(b, main)))
        let when = try XCTUnwrap(menu.items.first { $0.title == "计划…" })
        _ = when.target?.perform(when.action, with: when)
        XCTAssertEqual(main.isPopoverOpenForTesting, .jumpStart)
        let picker = try XCTUnwrap(main.popoverControllerForTesting as? DatePickerController)
        picker.typeForTesting("tom")
        _ = picker.perform(#selector(NSResponder.insertNewline(_:)))
        XCTAssertNil(main.isPopoverOpenForTesting, "Return picks and closes")
        XCTAssertEqual(try store.task(a).when, .on(d.adding(days: 1), evening: false))
        XCTAssertEqual(try store.task(b).when, .on(d.adding(days: 1), evening: false), "the whole selection")

        main.show(.upcoming)
        main.list.selectIDs([b])
        let menu2 = try XCTUnwrap(main.list.contextMenuForTesting(row: try rowIndex(b, main)))
        let deadline = try XCTUnwrap(menu2.items.first { $0.title == "截止日期…" })
        _ = deadline.target?.perform(deadline.action, with: deadline)
        XCTAssertEqual(main.isPopoverOpenForTesting, .deadline)
        let picker2 = try XCTUnwrap(main.popoverControllerForTesting as? DatePickerController)
        picker2.typeForTesting("17d")
        _ = picker2.perform(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(try store.task(b).deadline, d.adding(days: 17))
    }

    // MARK: 没有箭头的面板

    func testTheClosedRowDatePanelIsAnArrowlessDarkChildPanelRightUnderTheRow() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let ids = try (0..<3).map { try store.create(title: "任务 \($0)", notes: "", in: .anytime, after: nil) }
        let main = open(store, .anytime)
        main.list.selectIDs([ids[1]])
        main.handler.perform("when.jump_start")
        XCTAssertEqual(main.isPopoverOpenForTesting, .jumpStart)
        let panel = try XCTUnwrap(main.datePanelForTesting, "a panel, not an NSPopover")
        XCTAssertFalse(NSApp.windows.contains { $0.className.contains("Popover") && $0.isVisible }, "no popover with an arrow")
        XCTAssertTrue(panel.styleMask.contains(.borderless))
        XCTAssertTrue(panel.parent === main.window, "a child of the main window: moves with it")
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.contentView?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]), .darkAqua, "dark like Things")
        // 正下方：面板上边贴着行的下边，左边和标题对齐附近（在行里面）。
        let t = try table(main)
        let rowRect = t.rect(ofRow: try rowIndex(ids[1], main))
        let rowOnScreen = try XCTUnwrap(main.window).convertToScreen(t.convert(rowRect, to: nil))
        XCTAssertEqual(panel.frame.maxY, rowOnScreen.minY, accuracy: 6, "hangs right under the row (\(panel.frame) vs \(rowOnScreen))")
        XCTAssertGreaterThanOrEqual(panel.frame.minX, rowOnScreen.minX)
        XCTAssertLessThan(panel.frame.minX, rowOnScreen.maxX)

        // 键盘：打字进输入框、Esc 关闭不写。
        let picker = try XCTUnwrap(main.popoverControllerForTesting as? DatePickerController)
        XCTAssertTrue(panel.isKeyWindow || panel.canBecomeKey, "typing goes to the natural-language field")
        picker.typeForTesting("tom")
        XCTAssertEqual(picker.suggestionTexts.first?.title, "明天")
        _ = picker.perform(#selector(NSResponder.cancelOperation(_:)))
        XCTAssertNil(main.isPopoverOpenForTesting)
        XCTAssertNil(main.datePanelForTesting)
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(try store.task(ids[1]).when, .anytime, "Esc writes nothing")
    }

    func testClickingElsewhereClosesThePanel() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .anytime, after: nil)
        let main = open(store, .anytime)
        main.list.selectIDs([a])
        main.handler.perform("deadline.set")
        XCTAssertNotNil(main.datePanelForTesting)
        main.show(.today)
        XCTAssertNil(main.datePanelForTesting, "switching lists closes it")
        XCTAssertNil(main.isPopoverOpenForTesting)
        // 点到别处：面板不再是 key 窗口就关，不写。
        main.show(.anytime)
        main.list.selectIDs([a])
        main.handler.perform("when.jump_start")
        let panel = try XCTUnwrap(main.datePanelForTesting)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
        XCTAssertNil(main.datePanelForTesting)
        XCTAssertNil(main.isPopoverOpenForTesting)
        XCTAssertEqual(try store.task(a).when, .anytime)
    }

    // MARK: 快速添加的「无项目」

    func testQuickEntryDestinationOffersNoProjectAndSavesIntoAnytime() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        _ = try store.createProject("Build a treehouse")
        let defaults = scratchDefaults()
        let quick = QuickAddCoordinator(store: store, localizer: Localizer(languages: ["zh-Hans"]), defaults: defaults)
        let button = quick.panel.destinationButton
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(button)
        window.orderFront(nil)
        defer { window.close() }
        quick.chooseDestination(from: button)
        let menu = try XCTUnwrap(quick.destinationMenu?.controller as? MoveMenuController)
        XCTAssertEqual(Array(menu.titles.prefix(2)), ["收件箱", "无项目"], "No Project under the Inbox, like the Move menu")
        menu.clickRow(titled: "无项目")
        XCTAssertEqual(button.title, "无项目")
        try quick.create(QuickAddDraft(title: "Check out trees"))
        let row = try XCTUnwrap(try store.query(.anytime).rows.first { $0.title == "Check out trees" })
        XCTAssertEqual(row.when, .anytime)
        XCTAssertEqual(row.container, .none)
        XCTAssertEqual(try store.query(.inbox).rows.count, 0)
        // 标题里的日期照样识别：无项目 + 明天 → 计划。
        try quick.create(QuickAddDraft(title: "Buy wood tomorrow"))
        let wood = try XCTUnwrap(try store.query(.upcoming).rows.first { $0.title == "Buy wood" })
        XCTAssertEqual(wood.when, .on(d.adding(days: 1), evening: false))
        XCTAssertEqual(wood.container, .none)
    }
}
