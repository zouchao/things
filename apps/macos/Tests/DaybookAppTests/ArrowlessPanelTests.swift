// L4：所有弹窗都没有箭头，和 Jump Start 一样是一个圆角小面板（用户：「所有的弹窗都不需要箭头，和之前 jump start
// 一样就一个方块就好，包括 repeat、move 的弹窗」）。Things 3 的移动菜单、日期面板都是这样（move-mac-basics-sheet.jpg、
// move-and-dates-mac-detail.jpg）。
// - 移动、分组的移动、项目的移动、重复对话框、标签、快速查找、继续搜索、导航、快速添加的目标菜单：都是 AnchoredPanel；
// - 挂在锚点下面（行里左边和标题对齐，按钮左边对齐，没有选中项时居中）；下面放不下时贴在锚点上面；
// - 面板是发起它的窗口的子窗口，能成为 key（打字进输入框）；Esc、点到别处关掉，不写；
// - 不再有 NSPopover。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookPlatform
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList
import DaybookSidebar

@MainActor
final class ArrowlessPanelTests: XCTestCase {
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
                                        defaults: UserDefaults(suiteName: "arrowless.\(UUID())")!, frameAutosaveName: nil)
        self.main = main
        main.window?.setFrame(NSRect(x: 120, y: 120, width: 900, height: 600), display: true)
        main.window?.orderFront(nil)
        main.show(view)
        main.window?.layoutIfNeeded()
        return main
    }

    private func noPopover(_ note: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(NSApp.windows.contains { $0.className.contains("Popover") && $0.isVisible }, "no arrow: \(note)",
                       file: file, line: line)
    }

    /// 打开的弹窗是挂在主窗口上的无边框子面板，内容是给定的控制器类型。
    @discardableResult
    private func assertPanel<T: NSViewController>(_ main: MainWindowController, _ type: T.Type, _ note: String,
                                                  file: StaticString = #filePath, line: UInt = #line) throws -> (AnchoredPanel, T) {
        noPopover(note, file: file, line: line)
        let panel = try XCTUnwrap(main.panelForTesting, "a panel: \(note)", file: file, line: line)
        XCTAssertTrue(panel.styleMask.contains(.borderless), note, file: file, line: line)
        XCTAssertTrue(panel.parent === main.window, "a child of the main window: \(note)", file: file, line: line)
        XCTAssertTrue(panel.isVisible, note, file: file, line: line)
        XCTAssertTrue(panel.canBecomeKey, note, file: file, line: line)
        let content = try XCTUnwrap(panel.controller as? T, note, file: file, line: line)
        XCTAssertEqual(panel.frame.size, content.preferredContentSize, "sized by its content: \(note)", file: file, line: line)
        return (panel, content)
    }

    private func table(_ main: MainWindowController) throws -> NSTableView { try XCTUnwrap(main.list.tableForFocus as? NSTableView) }

    private func rowOnScreen(_ id: TaskID, _ main: MainWindowController) throws -> NSRect {
        let t = try table(main)
        let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == id })
        return try XCTUnwrap(main.window).convertToScreen(t.convert(t.rect(ofRow: row), to: nil))
    }

    // MARK: 每一种弹窗

    func testMoveTagsAndRepeatHangUnderTheSelectedRowAsArrowlessPanels() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let ids = try (0..<3).map { try store.create(title: "任务 \($0)", notes: "", in: .anytime, after: nil) }
        let main = open(store, .anytime)
        main.list.selectIDs([ids[1]])
        let row = try rowOnScreen(ids[1], main)
        for (command, kind) in [("todo.move", PopoverKind.move), ("tags.edit", .tags), ("repeat.set", .repeatPicker)] {
            main.handler.perform(command)
            XCTAssertEqual(main.isPopoverOpenForTesting, kind, command)
            let panel = try XCTUnwrap(main.panelForTesting, command)
            noPopover(command)
            XCTAssertTrue(panel.parent === main.window, command)
            XCTAssertEqual(panel.frame.maxY, row.minY, accuracy: 1, "\(command) hangs right under the row (\(panel.frame) vs \(row))")
            XCTAssertEqual(panel.frame.minX, row.minX + AnchoredPanel.titleInset, accuracy: 1, "\(command) lines up with the title")
        }
    }

    func testTheMoveMenuIsDarkAndPicksWithReturnClosesWithEsc() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("Build a treehouse")
        let a = try store.create(title: "a", notes: "", in: .anytime, after: nil)
        let main = open(store, .anytime)
        main.list.selectIDs([a])
        main.handler.perform("todo.move")
        let (panel, menu) = try assertPanel(main, MoveMenuController.self, "move")
        XCTAssertEqual(panel.contentView?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]), .darkAqua, "dark like Things")
        XCTAssertTrue(main.moveMenuForTesting === menu)
        _ = menu.control(menu.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertNil(main.isPopoverOpenForTesting)
        XCTAssertNil(main.panelForTesting)
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(try store.task(a).container, .none, "Esc writes nothing")

        main.list.selectIDs([a])
        main.handler.perform("todo.move")
        let again = try XCTUnwrap(main.moveMenuForTesting)
        again.field.stringValue = "build"
        again.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: again.field))
        _ = again.control(again.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        XCTAssertNil(main.panelForTesting)
        XCTAssertEqual(try store.task(a).container, .project(p))
    }

    /// M1：重复对话框和 Jump Start、移动菜单一样是深色面板（用户：「用深色」）；浅色、深色外观下都是深色，
    /// 里面每个控件（弹出菜单、步进器、日期、文字、预览行）按深色外观画，没有浅色底。
    func testTheRepeatDialogIsADarkPanelInBothAppearancesAndGrowsWithItsRules() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "站会", notes: "", in: .anytime, after: nil)
        let main = open(store, .anytime)
        main.list.selectIDs([a])
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            main.window?.appearance = NSAppearance(named: name)
            main.handler.perform("repeat.set")
            let (shown, picker) = try assertPanel(main, RepeatPickerController.self, "repeat")
            XCTAssertEqual(shown.style, .dark, "dark like Jump Start and Move (\(name.rawValue))")
            XCTAssertEqual(shown.contentView?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), .darkAqua,
                           "dark in the \(name.rawValue) appearance too")
            picker.apply { m in
                m.kind = .monthly
                m.end = .until(LocalDay(year: 2027, month: 6, day: 1))
                m.addsDeadline = true
                m.reminderTime = "09:00"
            }
            RepeatDarkCheck.assertReadsOnDark(picker.view, note: name.rawValue)
        }
        main.window?.appearance = nil
        main.handler.perform("repeat.set")
        let picker = try XCTUnwrap(main.panelForTesting?.controller as? RepeatPickerController)
        let panel = try XCTUnwrap(main.panelForTesting)
        let before = panel.frame
        picker.ruleRows[0].plus.performClick(nil)
        XCTAssertGreaterThan(panel.frame.height, before.height, "one more rule row: the panel grows")
        XCTAssertEqual(panel.frame.maxY, before.maxY, accuracy: 1, "still hangs from the row")
        picker.cancelButton.performClick(nil)
        XCTAssertNil(main.panelForTesting)
        XCTAssertNil(try store.task(a).repeatBadge)
    }

    func testTagsQuickFindSearchAndNavigationArePanels() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "打印讲义", notes: "", in: .anytime, after: nil)
        let main = open(store, .anytime)
        main.list.selectIDs([a])
        main.handler.perform("tags.edit")
        let (tags, _) = try assertPanel(main, TagPickerController.self, "tags")
        XCTAssertEqual(tags.style, .dark, "the tag panel is dark like the card's dropdown")

        main.openQuickFind(typing: "打")
        let (find, _) = try assertPanel(main, QuickFindPanelController.self, "quick find")
        let list = try XCTUnwrap(main.window).convertToScreen(main.list.view.convert(main.list.view.bounds, to: nil))
        XCTAssertEqual(find.frame.midX, list.midX, accuracy: 2, "quick find is centred on the list")

        main.showSearchResults("打印")
        try assertPanel(main, SearchResultsController.self, "search results")

        main.openNavigation()
        let (nav, _) = try assertPanel(main, QuickMoveController.self, "navigation")
        let title = try XCTUnwrap(main.window).convertToScreen(main.titleView.label.convert(main.titleView.label.bounds, to: nil))
        XCTAssertEqual(nav.frame.minX, title.minX, accuracy: 1, "left-aligned with the list name")
        XCTAssertEqual(nav.frame.maxY, title.minY, accuracy: 1, "right under it")
    }

    func testProjectAndHeadingMovesHangLeftAlignedUnderTheirButton() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let area = try store.createArea("家庭")
        let p = try store.createProject("Build a treehouse")
        let main = open(store, .project(p))
        let button = main.titleView.more
        main.showMoveProject(p, from: button)
        let (panel, menu) = try assertPanel(main, MoveMenuController.self, "project move")
        let rect = try XCTUnwrap(main.window).convertToScreen(button.convert(button.bounds, to: nil))
        XCTAssertEqual(panel.frame.minX, rect.minX, accuracy: 1, "left-aligned with the ··· button")
        XCTAssertEqual(panel.frame.maxY, rect.minY, accuracy: 1, "right under it")
        XCTAssertTrue(menu.titles.contains("家庭"))
        _ = area
    }

    func testClickingElsewhereClosesAnyPanelWithoutWriting() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .anytime, after: nil)
        let main = open(store, .anytime)
        main.list.selectIDs([a])
        for command in ["todo.move", "tags.edit", "repeat.set"] {
            main.handler.perform(command)
            let panel = try XCTUnwrap(main.panelForTesting, command)
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
            XCTAssertNil(main.panelForTesting, command)
            XCTAssertNil(main.isPopoverOpenForTesting, command)
        }
        XCTAssertNil(try store.task(a).repeatBadge)
        XCTAssertEqual(try store.task(a).tagIDs, [])
    }

    func testEscOnThePanelItselfClosesIt() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .anytime, after: nil)
        let main = open(store, .anytime)
        main.list.selectIDs([a])
        main.handler.perform("tags.edit")
        let panel = try XCTUnwrap(main.panelForTesting)
        panel.cancelOperation(nil)
        XCTAssertNil(main.panelForTesting)
        XCTAssertNil(main.isPopoverOpenForTesting)
    }

    // MARK: 快速添加的目标菜单

    func testQuickEntryDestinationMenuIsAnArrowlessPanelUnderTheButton() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let name = "daybook.test.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let quick = QuickAddCoordinator(store: store, localizer: Localizer(languages: ["zh-Hans"]), defaults: defaults)
        let button = quick.panel.destinationButton
        let window = NSWindow(contentRect: NSRect(x: 200, y: 400, width: 300, height: 100), styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(button)
        button.frame = NSRect(x: 20, y: 20, width: 80, height: 22)
        window.orderFront(nil)
        defer { window.close() }
        quick.chooseDestination(from: button)
        noPopover("quick entry")
        let panel = try XCTUnwrap(quick.destinationMenu)
        XCTAssertTrue(panel.parent === window)
        XCTAssertTrue(panel.controller is MoveMenuController)
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        XCTAssertEqual(panel.frame.minX, rect.minX, accuracy: 1, "left-aligned with the button")
        XCTAssertTrue(abs(panel.frame.maxY - rect.minY) < 1 || abs(panel.frame.minY - rect.maxY) < 1,
                      "below the button, or above it when there is no room (\(panel.frame) vs \(rect))")
        let menu = try XCTUnwrap(panel.controller as? MoveMenuController)
        _ = menu.control(menu.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertNil(quick.destinationMenu)
        XCTAssertFalse(panel.isVisible)
    }

    // MARK: 放不下时翻到上面

    func testThePanelFlipsAboveTheAnchorWhenThereIsNoRoomBelow() {
        let window = NSRect(x: 0, y: 0, width: 800, height: 600)
        let size = NSSize(width: 270, height: 300)
        let high = AnchoredPanel.frame(size: size, anchor: NSRect(x: 100, y: 500, width: 400, height: 30), in: window, placement: .underRow)
        XCTAssertEqual(high.maxY, 500, "room below: hangs from the bottom edge")
        XCTAssertEqual(high.minX, 100 + AnchoredPanel.titleInset)
        let low = AnchoredPanel.frame(size: size, anchor: NSRect(x: 100, y: 60, width: 400, height: 30), in: window, placement: .underRow)
        XCTAssertEqual(low.minY, 90, "no room below: sits on top of the anchor")
        let right = AnchoredPanel.frame(size: size, anchor: NSRect(x: 700, y: 500, width: 60, height: 20), in: window, placement: .leftAligned)
        XCTAssertEqual(right.maxX, 800 - AnchoredPanel.margin, "kept inside the window")
        let centred = AnchoredPanel.frame(size: size, anchor: NSRect(x: 399, y: 500, width: 2, height: 2), in: window, placement: .centered)
        XCTAssertEqual(centred.midX, 400)
    }
}

/// 深色面板上的控件看得清（M1）：每个控件按深色外观画；画底色的输入框、日期是深色底、浅色字；文字是浅色。
@MainActor
enum RepeatDarkCheck {
    private static func brightness(_ color: NSColor, in appearance: NSAppearance) -> CGFloat {
        var out: CGFloat = 0
        appearance.performAsCurrentDrawingAppearance {
            out = color.usingColorSpace(.sRGB)?.brightnessComponent ?? 0
        }
        return out
    }

    static func assertReadsOnDark(_ root: NSView, note: String, file: StaticString = #filePath, line: UInt = #line) {
        var controls: [NSView] = []
        func walk(_ v: NSView) {
            if v is NSControl, !v.isHiddenOrHasHiddenAncestor { controls.append(v) }
            v.subviews.forEach(walk)
        }
        walk(root)
        XCTAssertTrue(controls.contains { $0 is NSPopUpButton }, note, file: file, line: line)
        XCTAssertTrue(controls.contains { $0 is NSDatePicker }, note, file: file, line: line)
        for control in controls {
            let appearance = control.effectiveAppearance
            XCTAssertEqual(appearance.bestMatch(from: [.aqua, .darkAqua]), .darkAqua,
                           "\(type(of: control)) draws dark (\(note))", file: file, line: line)
            if let field = control as? NSTextField {
                if field.drawsBackground, let bg = field.backgroundColor {
                    XCTAssertLessThan(brightness(bg, in: appearance), 0.5, "\(field.stringValue): no light field background (\(note))",
                                      file: file, line: line)
                }
                if let fg = field.textColor {
                    XCTAssertGreaterThan(brightness(fg, in: appearance), 0.5, "\(field.stringValue): light text (\(note))",
                                         file: file, line: line)
                }
            }
            if let picker = control as? NSDatePicker {
                if picker.drawsBackground {
                    XCTAssertLessThan(brightness(picker.backgroundColor, in: appearance), 0.5, "date field background (\(note))",
                                      file: file, line: line)
                }
                XCTAssertGreaterThan(brightness(picker.textColor, in: appearance), 0.5, "date text (\(note))", file: file, line: line)
            }
        }
    }
}
