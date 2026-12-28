// N21：点外面就关（用户：「点外面要关闭，且这些深色的面板，当我点到他们外面的时候也该关闭」，截图里快速添加上
// 同时开着移动菜单和 When 两个深色面板）。真实的快速添加、主窗口、卡片和面板，共用的 PopupStack.shared；
// 鼠标按下经它的 mouseDown(in:at:)（本地监视器调的同一个入口），别的应用经 mouseDownInAnotherApp / anotherAppDidActivate。
// - 快速添加：点到主窗口、别的应用、桌面，或别的应用拿走了键盘，就和 Esc 一样关掉并丢弃；
//   它的选择器、目标菜单开着、正在用时不关；
// - 每个深色面板（When、截止日、标签、移动、重复、导航、查找、新建列表、快速添加的选择器和目标菜单）、卡片里的日期、
//   标签下拉列表：点外面关掉，不写；这一下不传给下面的控件（Things）；
// - 打开一个就关掉别的：只有一个开着。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList
@testable import ErrandPlatform
@testable import ErrandSidebar

@MainActor
final class OutsideClickTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private var main: MainWindowController?
    private var quick: QuickAddCoordinator?
    private let stack = PopupStack.shared

    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
        stack.closeAll()
    }

    override func tearDown() {
        stack.closeAll()
        quick?.panel.windowForTesting.childWindows?.forEach { $0.orderOut(nil) }
        quick = nil
        main?.window?.close()
        main = nil
        super.tearDown()
    }

    private func open(_ store: CoreTaskStore, _ view: ViewID = .anytime) -> MainWindowController {
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        self.main = main
        main.window?.setFrame(NSRect(x: 120, y: 120, width: 900, height: 600), display: true)
        main.window?.orderFront(nil)
        main.show(view)
        main.window?.layoutIfNeeded()
        return main
    }

    /// 快速添加开着、在编辑（不上屏），标题里写了字。
    private func editing(_ store: CoreTaskStore, title: String = "买礼物") -> QuickAddCoordinator {
        let quick = QuickAddCoordinator(store: store, localizer: Localizer(languages: ["zh-Hans"]), defaults: scratchDefaults())
        self.quick = quick
        let panel = quick.panel
        panel.beginEditingOffscreenForTesting()
        panel.titleFieldForTesting.stringValue = title
        panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: panel.titleFieldForTesting))
        return quick
    }

    private func center(of view: NSView) -> NSPoint {
        view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    // MARK: 快速添加

    func testAClickInTheMainWindowClosesQuickEntryAndDiscardsLikeEsc() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = open(store)
        let quick = editing(store)
        quick.panel.setDeadline(d.adding(days: 3))
        let swallowed = stack.mouseDown(in: main.window, at: NSPoint(x: 300, y: 300))
        XCTAssertFalse(swallowed, "Quick Entry is a window, not a menu: the click still reaches the main window")
        XCTAssertEqual(quick.panel.phaseForTesting, .hidden)
        XCTAssertEqual(quick.panel.draft, QuickAddDraft(), "discarded like Esc (Things: Esc discards)")
        XCTAssertEqual(try store.query(.inbox).rows, [], "nothing saved")
        XCTAssertTrue(stack.isEmpty)
    }

    func testAClickInAnotherAppOrAnotherAppTakingTheKeyClosesQuickEntry() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let quick = editing(store)
        stack.mouseDownInAnotherApp()
        XCTAssertEqual(quick.panel.phaseForTesting, .hidden)
        XCTAssertEqual(try store.query(.inbox).rows, [])

        quick.panel.beginEditingOffscreenForTesting()
        stack.anotherAppDidActivate()
        XCTAssertEqual(quick.panel.phaseForTesting, .hidden, "⌘Tab to another app")

        quick.panel.beginEditingOffscreenForTesting()
        let saved = stack.keyWindow
        defer { stack.keyWindow = saved }
        stack.keyWindow = { nil }
        stack.keyDidChange()
        XCTAssertEqual(quick.panel.phaseForTesting, .hidden, "the panel lost key status to another app")
    }

    func testAClickInsideQuickEntryKeepsIt() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let quick = editing(store)
        let window = quick.panel.windowForTesting
        XCTAssertFalse(stack.mouseDown(in: window, at: center(of: quick.panel.titleFieldForTesting)))
        XCTAssertEqual(quick.panel.phaseForTesting, .editing)
        XCTAssertEqual(quick.panel.draft.title, "买礼物")
    }

    func testUsingAPickerOrTheDestinationMenuKeepsQuickEntry() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let quick = editing(store)
        let window = quick.panel.windowForTesting
        quick.pick(.when, from: quick.panel.fields.whenButton)
        let picker = try XCTUnwrap(window.childWindows?.first as? AnchoredPanel)
        XCTAssertFalse(stack.mouseDown(in: picker, at: NSPoint(x: 10, y: 10)), "clicks in the picker are the picker's")
        XCTAssertNotNil(quick.picker)
        XCTAssertEqual(quick.panel.phaseForTesting, .editing)

        // 选择器拿了 key：不算离开快速添加。
        let saved = stack.keyWindow
        defer { stack.keyWindow = saved }
        stack.keyWindow = { picker }
        stack.keyDidChange()
        XCTAssertEqual(quick.panel.phaseForTesting, .editing)
        XCTAssertNotNil(quick.picker)

        // 点快速添加本身：只关选择器，这一下不传下去（Things 的弹出菜单），快速添加和写的字都还在。
        stack.keyWindow = { window }
        XCTAssertTrue(stack.mouseDown(in: window, at: center(of: quick.panel.titleFieldForTesting)))
        XCTAssertNil(quick.picker)
        XCTAssertEqual(quick.panel.phaseForTesting, .editing)
        XCTAssertEqual(quick.panel.draft.title, "买礼物")

        quick.chooseDestination(from: quick.panel.destinationButton)
        let menu = try XCTUnwrap(quick.destinationMenu)
        XCTAssertFalse(stack.mouseDown(in: menu, at: NSPoint(x: 10, y: 10)))
        XCTAssertNotNil(quick.destinationMenu)
        XCTAssertEqual(quick.panel.phaseForTesting, .editing)
    }

    func testAClickOutsideWithAPickerOpenClosesBoth() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = open(store)
        let quick = editing(store)
        quick.pick(.tags, from: quick.panel.fields.tagsButton)
        XCTAssertNotNil(quick.picker)
        _ = stack.mouseDown(in: main.window, at: NSPoint(x: 300, y: 300))
        XCTAssertNil(quick.picker)
        XCTAssertEqual(quick.panel.phaseForTesting, .hidden)
        XCTAssertEqual(try store.query(.inbox).rows, [])
        XCTAssertTrue(stack.isEmpty)
    }

    /// 用户的截图：移动菜单和 When 同时开着。打开一个就关掉另一个。
    func testOnlyOnePickerIsOpenOnQuickEntry() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let quick = editing(store)
        quick.chooseDestination(from: quick.panel.destinationButton)
        XCTAssertNotNil(quick.destinationMenu)
        quick.pick(.when, from: quick.panel.fields.whenButton)
        XCTAssertNil(quick.destinationMenu, "opening When closes the Move menu")
        XCTAssertTrue(quick.picker is DatePickerController)
        quick.chooseDestination(from: quick.panel.destinationButton)
        XCTAssertNil(quick.picker, "and the other way round")
        XCTAssertNotNil(quick.destinationMenu)
        XCTAssertEqual(quick.panel.phaseForTesting, .editing, "Quick Entry itself stays")
        XCTAssertEqual(quick.panel.windowForTesting.childWindows?.filter(\.isVisible).count, 1)
    }

    func testEscStillClosesOnlyThePickerAndSavingUnregisters() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let quick = editing(store)
        quick.pick(.when, from: quick.panel.fields.whenButton)
        try XCTUnwrap(quick.panel.windowForTesting.childWindows?.first as? AnchoredPanel).cancelOperation(nil)
        XCTAssertNil(quick.picker)
        XCTAssertEqual(quick.panel.phaseForTesting, .editing, "N20: Esc in a picker only closes the picker")
        XCTAssertEqual(stack.count, 1)
        XCTAssertTrue(quick.panel.saveAndClose())
        XCTAssertTrue(stack.isEmpty, "saved and hidden: nothing is left watching clicks")
        XCTAssertEqual(try store.query(.inbox).rows.map(\.title), ["买礼物"])
    }

    // MARK: 主窗口的面板

    func testEveryMainWindowPanelClosesOnAClickOutsideWithoutWritingAndSwallowsIt() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .anytime, after: nil)
        let main = open(store)
        let window = try XCTUnwrap(main.window)
        for command in ["when.jump_start", "deadline.set", "tags.edit", "todo.move", "repeat.set", "nav.popover", "nav.quick_find"] {
            main.list.selectIDs([a])
            main.handler.perform(command)
            let panel = try XCTUnwrap(main.panelForTesting, command)
            XCTAssertFalse(stack.mouseDown(in: panel, at: NSPoint(x: 5, y: 5)), "inside: \(command)")
            XCTAssertNotNil(main.panelForTesting, command)
            XCTAssertTrue(stack.mouseDown(in: window, at: NSPoint(x: 600, y: 20)), "the click does not reach the control: \(command)")
            XCTAssertNil(main.panelForTesting, command)
            XCTAssertNil(main.isPopoverOpenForTesting, command)
            XCTAssertTrue(stack.isEmpty, command)
        }
        let row = try store.task(a)
        XCTAssertEqual(row.when, .anytime)
        XCTAssertNil(row.deadline)
        XCTAssertEqual(row.tagIDs, [])
        XCTAssertNil(row.repeatBadge)
    }

    /// 真实的事件路径：NSApp.sendEvent 先过 PopupStack 的本地监视器，点击关掉面板、到不了窗口。
    func testARealMouseDownThroughAppKitClosesThePanelAndIsSwallowed() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .anytime, after: nil)
        let main = open(store)
        let window = try XCTUnwrap(main.window)
        let target = ClickCounter(frame: NSRect(x: 590, y: 10, width: 20, height: 20))
        try XCTUnwrap(window.contentView).addSubview(target)
        main.list.selectIDs([a])
        main.handler.perform("tags.edit")
        XCTAssertNotNil(main.panelForTesting)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 600, y: 20), modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                     clickCount: 1, pressure: 1))
        NSApp.sendEvent(event)
        XCTAssertNil(main.panelForTesting, "the monitor saw the click")
        XCTAssertEqual(target.clicks, 0, "the click that closed the panel does not reach the control under it (Things)")
        XCTAssertTrue(stack.isEmpty)
        XCTAssertFalse(stack.isMonitoring, "and was removed with the last panel")
        NSApp.sendEvent(event)
        XCTAssertEqual(target.clicks, 1, "with nothing open the next click goes through")
    }

    func testAMainWindowPanelClosesQuickEntryAndAQuickEntryPickerClosesTheMainWindowPanel() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .anytime, after: nil)
        let main = open(store)
        main.list.selectIDs([a])
        main.handler.perform("tags.edit")
        XCTAssertNotNil(main.panelForTesting)
        let quick = editing(store)
        XCTAssertNil(main.panelForTesting, "showing Quick Entry closes the main window's panel")
        quick.pick(.when, from: quick.panel.fields.whenButton)
        XCTAssertNotNil(quick.picker)
        main.handler.perform("todo.move")
        XCTAssertNotNil(main.panelForTesting)
        XCTAssertNil(quick.picker, "only one picker in the whole app")
        XCTAssertEqual(quick.panel.phaseForTesting, .hidden, "a panel in the main window is outside Quick Entry")
    }

    func testTheNewListMenuClosesOnAClickOutsideAndTheButtonDoesNotReopenIt() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = open(store)
        let sidebar = main.sidebar
        sidebar.newListButton.performClick(nil)
        XCTAssertNotNil(sidebar.newListPanel.controller)
        let button = sidebar.newListButton
        XCTAssertTrue(stack.mouseDown(in: button.window, at: center(of: button)), "the click that closes it is swallowed")
        XCTAssertNil(sidebar.newListPanel.controller, "and it stays closed")
    }

    // MARK: 卡片里的日期、标签下拉列表

    private func card(_ id: TaskID, _ main: MainWindowController) throws -> TaskCellView {
        let table = try XCTUnwrap(main.list.tableForFocus as? NSTableView)
        let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == id })
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        main.window?.layoutIfNeeded()
        cell.layoutSubtreeIfNeeded()
        return cell
    }

    func testTheCardsDateDropdownClosesOnAClickOutsideButNotInItsField() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .anytime, after: nil)
        let main = open(store)
        main.list.expandCard(a)
        try card(a, main).addWhenButton.performClick(nil)
        let live = try card(a, main)
        XCTAssertNotNil(main.list.datePanelForTesting)
        XCTAssertFalse(stack.mouseDown(in: main.window, at: center(of: live.dateInput.field)), "typing in its own field")
        XCTAssertNotNil(main.list.datePanelForTesting)
        XCTAssertTrue(stack.mouseDown(in: main.window, at: center(of: live.titleField)), "swallowed, like Things")
        XCTAssertNil(main.list.datePanelForTesting)
        XCTAssertTrue(try card(a, main).dateInput.isHidden)
        XCTAssertEqual(main.list.modelForApp.expandedID, a, "the card stays open")
        XCTAssertEqual(try store.task(a).when, .anytime)
        XCTAssertTrue(stack.isEmpty)
    }

    func testTheCardsTagDropdownClosesOnAClickOutside() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        _ = try store.createTag("家")
        let a = try store.create(title: "a", notes: "", in: .anytime, after: nil)
        let main = open(store)
        main.list.expandCard(a)
        main.list.selectIDs([a])
        XCTAssertTrue(main.list.editTagsInOpenCard())
        let live = try card(a, main)
        XCTAssertNotNil(main.list.cardPopupForTesting)
        XCTAssertFalse(stack.mouseDown(in: main.window, at: center(of: live.tagInput)))
        XCTAssertNotNil(main.list.cardPopupForTesting)
        XCTAssertTrue(stack.mouseDown(in: main.window, at: center(of: live.titleField)))
        XCTAssertNil(main.list.cardPopupForTesting)
        XCTAssertFalse(main.list.tagPanelForTesting.isVisible)
        XCTAssertEqual(try store.task(a).tagIDs, [])
    }

    func testOpeningAPanelEndsTheCardsDateEditing() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .anytime, after: nil)
        let main = open(store)
        main.list.expandCard(a)
        try card(a, main).addWhenButton.performClick(nil)
        XCTAssertNotNil(main.list.datePanelForTesting)
        main.handler.perform("nav.popover")
        XCTAssertNotNil(main.panelForTesting)
        XCTAssertNil(main.list.datePanelForTesting, "only one dark panel at a time")
        XCTAssertEqual(stack.count, 1)
    }
}

/// 数自己收到几次按下（不像按钮那样等松开，测试里不会卡住）。
private final class ClickCounter: NSView {
    var clicks = 0
    override func mouseDown(with event: NSEvent) { clicks += 1 }
    // 测试里窗口不是 key：第一下也要收到。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
