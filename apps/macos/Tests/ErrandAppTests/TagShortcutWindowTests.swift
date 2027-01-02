// N77：标签窗口里设快捷键，和命令或别的标签冲突时在标签窗口上提示（真的 sheet，点真的按钮）；没有冲突直接保存。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class TagShortcutWindowTests: XCTestCase {
    private var main: MainWindowController!
    private var store: CoreTaskStore!
    private var tags: TagsWindowController!
    private var home = ""
    private var errand = ""
    /// 依次输入的快捷键；用完了就是点「取消」。
    private var typed: [String] = []
    /// 每次打开输入框时里面已有的字。
    private var prefilled: [String] = []

    private func open(_ language: String = "zh-Hans", keymap: MacKeymap = .standard) throws {
        store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 18))
        home = try store.createTag("家")
        errand = try store.createTag("跑腿")
        try store.setTagShortcut(errand, "e")
        main = MainWindowController(store: store, localizer: Localizer(languages: [language]),
                                    dispatcher: KeyDispatcher(catalog: .shared, keymap: keymap),
                                    defaults: scratchDefaults(), frameAutosaveName: nil)
        tags = main.makeTagsWindow()
        tags.runPrompt = { [unowned self] alert in
            let field = alert.accessoryView as! NSTextField
            prefilled.append(field.stringValue)
            guard !typed.isEmpty else { return .alertSecondButtonReturn }
            field.stringValue = typed.removeFirst()
            return .alertFirstButtonReturn
        }
        tags.window?.orderBack(nil)
        tags.window?.contentView?.layoutSubtreeIfNeeded()
    }

    override func tearDown() async throws {
        if let sheet { tags.window?.endSheet(sheet) }
        tags?.detach()
        tags?.window?.close()
        main?.window?.close()
        main = nil
        tags = nil
    }

    private var sheet: NSWindow? { tags?.window?.attachedSheet }

    private func shortcut(_ tag: String) throws -> String? { try store.tags().first { $0.id == tag }?.shortcut }

    /// 右键那一行 ›「设置标签快捷键…」，在输入框里依次打 `keys`。
    private func setShortcut(_ tag: String, _ keys: String...) throws {
        typed = keys
        let scroll = try XCTUnwrap(tags.window?.contentView?.subviews.compactMap { $0 as? NSScrollView }.first)
        let table = try XCTUnwrap(scroll.documentView as? NSTableView)
        let rect = table.rect(ofRow: try XCTUnwrap(store.tags().firstIndex { $0.id == tag }))
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: table.convert(NSPoint(x: 20, y: rect.midY), to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: table.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let item = try XCTUnwrap(table.menu(for: event)?.items.first { $0.title == main.localizer["command.tag.set_shortcut"] })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
    }

    private func views<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
        guard let view else { return [] }
        return (view as? T).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
    }

    private var texts: [String] { views(NSTextField.self, in: sheet?.contentView).map(\.stringValue).filter { !$0.isEmpty } }
    private var buttons: [NSButton] { views(NSButton.self, in: sheet?.contentView).filter { !$0.title.isEmpty && !$0.isHidden && $0.bezelStyle != .helpButton } }

    private func click(_ title: String, line: UInt = #line) throws {
        let button = try XCTUnwrap(buttons.first { $0.title == title }, "有「\(title)」", line: line)
        button.performClick(nil)
        try RunLoopWait.until("the sheet to close") { sheet == nil }
    }

    func testNoConflictSavesAtOnceWithoutAsking() throws {
        try open()
        try setShortcut(home, "q")
        XCTAssertNil(sheet)
        XCTAssertEqual(try shortcut(home), "q")
        XCTAssertEqual(prefilled, [""])
    }

    func testEmptyRemovesTheShortcutWithoutAsking() throws {
        try open()
        try setShortcut(errand, "")
        XCTAssertNil(sheet)
        XCTAssertNil(try shortcut(errand))
    }

    func testTheTagsOwnShortcutIsNotAConflict() throws {
        try open()
        try setShortcut(errand, "E")
        XCTAssertNil(sheet)
        XCTAssertEqual(try shortcut(errand), "e")
    }

    func testACommandConflictAsksOnTheTagsWindowAndSavesNothingYet() throws {
        try open()
        try setShortcut(home, "]")
        XCTAssertNotNil(sheet, "附在标签窗口上")
        XCTAssertEqual(texts, ["这个快捷键有冲突", "⌃] 已是「开始日期 +1 天」，这个标签的开关键不会生效。"])
        XCTAssertEqual(Set(buttons.map(\.title)), ["仍然使用", "换一个"])
        XCTAssertNil(try shortcut(home), "还没保存")
    }

    func testUseAnywaySaves() throws {
        try open()
        try setShortcut(home, "]")
        try click("仍然使用")
        XCTAssertEqual(try shortcut(home), "]")
        XCTAssertEqual(prefilled.count, 1, "不再问")
    }

    /// 「换一个」不保存，回到输入框，里面是刚才打的字；再取消，什么都没变。
    func testChooseAnotherDoesNotSaveAndAsksAgain() throws {
        try open()
        try setShortcut(home, "]")
        try click("换一个")
        try RunLoopWait.until("the prompt to come back") { prefilled.count == 2 }
        XCTAssertEqual(prefilled, ["", "]"])
        XCTAssertNil(try shortcut(home))
        XCTAssertNil(sheet)
    }

    /// 再问的时候提示已经收起来，而且主队列照常走：输入框是模态的，不能在主队列的任务里开它（开着时别的任务全堵住）。
    func testTheSecondPromptOpensWithTheNoticeGoneAndTheMainQueueRunning() throws {
        try open()
        let answer = tags.runPrompt
        var state: [String] = []
        tags.runPrompt = { [unowned self] alert in
            if !prefilled.isEmpty {
                state.append(sheet?.isVisible == true ? "notice on screen" : "notice gone")
                nonisolated(unsafe) var drained = false
                DispatchQueue.main.async { drained = true }
                RunLoopWait.spin(for: 0.3)
                state.append(drained ? "queue running" : "queue blocked")
            }
            return answer(alert)
        }
        try setShortcut(home, "]")
        try click("换一个")
        try RunLoopWait.until("the prompt to come back") { prefilled.count == 2 }
        XCTAssertEqual(state, ["notice gone", "queue running"])
    }

    func testChoosingAFreeKeyTheSecondTimeSavesIt() throws {
        try open()
        try setShortcut(home, "]", "q")
        try click("换一个")
        try RunLoopWait.until("the second key to be saved") { try shortcut(home) == "q" }
        XCTAssertNil(sheet)
    }

    /// 核心不许两个标签用同一个快捷键，所以这里没有「仍然使用」。
    func testADuplicateNamesTheOtherTagAndCannotBeUsed() throws {
        try open()
        try setShortcut(home, "e")
        XCTAssertEqual(texts, ["这个快捷键有冲突", "标签「跑腿」已在用「E」。"])
        XCTAssertEqual(buttons.map(\.title), ["换一个"])
        try click("换一个")
        XCTAssertNil(try shortcut(home))
        XCTAssertEqual(try shortcut(errand), "e")
    }

    /// 提示不是用按钮收掉的（窗口关了）：不保存，也不再问。
    func testClosingTheSheetAnyOtherWayDoesNothing() throws {
        try open()
        try setShortcut(home, "]")
        tags.window?.endSheet(try XCTUnwrap(sheet), returnCode: .abort)
        RunLoopWait.spin(for: 0.3)
        XCTAssertNil(try shortcut(home))
        XCTAssertEqual(prefilled.count, 1)
    }

    /// 两种组合都被占用时各写一行（默认键位没有这种情况，用假键位表）；英文。
    func testEveryConflictGetsALineInTheUILanguage() throws {
        try open("en", keymap: MacKeymap(bindings: [
            KeyBinding("project.create", KeyChord(.character("x"), [.control, .option])),
            KeyBinding("when.today", KeyChord(.character("x"), .control)),
        ]))
        try setShortcut(home, "x")
        XCTAssertEqual(texts, ["This Shortcut Has a Conflict",
                               "⌃X is already “\(Localizer(languages: ["en"])["command.when.today"])”, so it won’t toggle this tag.\n"
                                   + "⌃⌥X is already “New Project”, so it won’t filter by this tag."])
        XCTAssertEqual(Set(buttons.map(\.title)), ["Use Anyway", "Choose Another"])
    }
}
