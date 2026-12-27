// ui-design.md §7 规则 1：输入法组合 → 文本编辑 → 最上层弹窗 → 列表 → 窗口，一次只消费一次。

import XCTest
@testable import ErrandCommands

final class KeyDispatcherTests: XCTestCase {
    let dispatcher = KeyDispatcher(catalog: .shared, keymap: .standard)

    private func key(_ key: Key, _ modifiers: Modifiers = []) -> KeyPress {
        KeyPress(key: key, modifiers: modifiers)
    }

    private func char(_ c: String, _ modifiers: Modifiers = []) -> KeyPress {
        KeyPress(key: .character(c), modifiers: modifiers)
    }

    private let listWithOne = FocusContext(view: .inbox, selectionCount: 1, listFocused: true)

    // MARK: - 输入法组合

    func testReturnWhileComposingGoesToTheInputMethodNotToCommands() {
        var context = listWithOne
        context.isTextEditing = true
        context.isComposing = true
        XCTAssertEqual(dispatcher.dispatch(key(.return), in: context), .composing)
        XCTAssertEqual(dispatcher.dispatch(key(.return, .command), in: context), .composing,
                       "⌘↩ must not save and close while choosing a candidate")
        XCTAssertEqual(dispatcher.dispatch(char("k", .command), in: context), .composing)
        XCTAssertEqual(dispatcher.dispatch(key(.escape), in: context), .composing)
    }

    func testComposingWinsEvenOverAPopover() {
        var context = listWithOne
        context.popover = .quickFind
        context.isTextEditing = true
        context.isComposing = true
        XCTAssertEqual(dispatcher.dispatch(key(.return), in: context), .composing)
        XCTAssertEqual(dispatcher.dispatch(key(.down), in: context), .composing)
    }

    // MARK: - 文本编辑

    func testTextEditingKeepsItsOwnKeys() {
        var context = listWithOne
        context.isTextEditing = true
        XCTAssertEqual(dispatcher.dispatch(key(.return), in: context), .text, "Return in a title is not todo.open")
        XCTAssertEqual(dispatcher.dispatch(key(.space), in: context), .text)
        XCTAssertEqual(dispatcher.dispatch(key(.delete), in: context), .text, "⌫ deletes a character, not the task")
        XCTAssertEqual(dispatcher.dispatch(char("z", .command), in: context), .text, "UX12: undo inside the editor is text undo")
        XCTAssertEqual(dispatcher.dispatch(key(.up, .command), in: context), .text)
        XCTAssertEqual(dispatcher.dispatch(char("a"), in: context), .text)
    }

    func testTextEditingScopeCommandRunsBeforeListAndWindow() {
        var context = listWithOne
        context.isTextEditing = true
        XCTAssertEqual(dispatcher.dispatch(key(.return, .command), in: context), .perform("todo.save_close", layer: .textEditing))
    }

    func testNonTextChordsFallThroughWhileEditing() {
        var context = listWithOne
        context.isTextEditing = true
        XCTAssertEqual(dispatcher.dispatch(char("k", .command), in: context), .perform("todo.complete", layer: .list))
        XCTAssertEqual(dispatcher.dispatch(char("f", .command), in: context), .perform("nav.quick_find", layer: .window))
    }

    // MARK: - 弹窗

    func testTopPopoverOwnsNavigationKeysAndBlocksTheList() {
        var context = listWithOne
        context.popover = .move
        XCTAssertEqual(dispatcher.dispatch(key(.return), in: context), .popover, "Return confirms the popover, not todo.open")
        XCTAssertEqual(dispatcher.dispatch(key(.escape), in: context), .popover)
        XCTAssertEqual(dispatcher.dispatch(key(.down), in: context), .popover)
        XCTAssertEqual(dispatcher.dispatch(char("a"), in: context), .popover)
        XCTAssertEqual(dispatcher.dispatch(char("k", .command), in: context), .unhandled,
                       "list commands do not reach the list under a popover")
        XCTAssertEqual(dispatcher.dispatch(char("z", .command), in: context), .perform("edit.undo", layer: .window))
    }

    // MARK: - 列表

    func testListCommandsActOnSelection() {
        XCTAssertEqual(dispatcher.dispatch(key(.return), in: listWithOne), .perform("todo.open", layer: .list))
        XCTAssertEqual(dispatcher.dispatch(key(.delete), in: listWithOne), .perform("todo.delete", layer: .list))
        XCTAssertEqual(dispatcher.dispatch(key(.space), in: listWithOne), .perform("todo.create_below", layer: .list))
        XCTAssertEqual(dispatcher.dispatch(char("k", .command), in: listWithOne), .perform("todo.complete", layer: .list))
        XCTAssertEqual(dispatcher.dispatch(char("]", [.control, .shift]), in: listWithOne), .perform("when.next_week", layer: .list))
    }

    func testSelectionRulesDisableWithAReason() {
        var none = listWithOne
        none.selectionCount = 0
        XCTAssertEqual(dispatcher.dispatch(char("k", .command), in: none), .disabled("todo.complete", reason: .noSelection))

        var many = listWithOne
        many.selectionCount = 3
        XCTAssertEqual(dispatcher.dispatch(char("k", .command), in: many), .perform("todo.complete", layer: .list),
                       "complete is a batch command")
        XCTAssertEqual(dispatcher.dispatch(key(.return), in: many), .disabled("todo.open", reason: .notBatch))
    }

    func testTypingInTheListStartsTypeTravel() {
        XCTAssertEqual(dispatcher.dispatch(KeyPress(key: .character("m"), modifiers: [], text: "m"), in: listWithOne),
                       .typeTravel("m"))
        XCTAssertEqual(dispatcher.dispatch(KeyPress(key: .character("m"), modifiers: .shift, text: "M"), in: listWithOne),
                       .typeTravel("M"))
        XCTAssertEqual(dispatcher.dispatch(KeyPress(key: .character("买"), modifiers: [], text: "买"), in: listWithOne),
                       .typeTravel("买"))
        XCTAssertEqual(dispatcher.dispatch(key(.down), in: listWithOne), .list, "plain arrows move the selection")
        XCTAssertEqual(dispatcher.dispatch(char("m", .option), in: listWithOne), .unhandled)
    }

    func testNoTypeTravelWhenTheListIsNotFocused() {
        var sidebar = listWithOne
        sidebar.listFocused = false
        XCTAssertEqual(dispatcher.dispatch(char("m"), in: sidebar), .unhandled)
        XCTAssertEqual(dispatcher.dispatch(char("k", .command), in: sidebar), .unhandled)
    }

    // MARK: - 窗口

    func testWindowCommandsAndViewAvailability() {
        XCTAssertEqual(dispatcher.dispatch(char("n", .command), in: listWithOne), .perform("todo.create", layer: .window))
        var logbook = listWithOne
        logbook.view = .logbook
        XCTAssertEqual(dispatcher.dispatch(char("n", .command), in: logbook), .disabled("todo.create", reason: .notInThisView))
        XCTAssertEqual(dispatcher.dispatch(char("n", [.command, .shift]), in: listWithOne),
                       .disabled("heading.create", reason: .notInThisView), "headings only exist in projects")
        var project = listWithOne
        project.view = .project
        XCTAssertEqual(dispatcher.dispatch(char("n", [.command, .shift]), in: project), .perform("heading.create", layer: .list))
    }

    /// ⌘P（N35）：不管焦点在列表、卡片还是弹窗里，都打印当前列表；没有东西可打印时置灰。
    func testPrintWorksFromAnyFocusAndIsDisabledWhenThereIsNothingToPrint() {
        var editing = listWithOne
        editing.isTextEditing = true
        var searching = editing
        searching.popover = .quickFind
        for context in [listWithOne, editing, searching, FocusContext(view: .logbook), FocusContext(view: .filtered)] {
            XCTAssertEqual(dispatcher.dispatch(char("p", .command), in: context), .perform("window.print", layer: .window), "\(context)")
        }
        var empty = FocusContext(view: .inbox)
        empty.hasNothingToPrint = true
        XCTAssertEqual(dispatcher.dispatch(char("p", .command), in: empty), .disabled("window.print", reason: .nothingToPrint))
        XCTAssertEqual(Localizer(languages: ["zh-Hans"])[DisabledReason.nothingToPrint.resourceKey], "没有可以打印的内容")
        XCTAssertEqual(Localizer(languages: ["en"])[DisabledReason.nothingToPrint.resourceKey], "There is nothing to print")
    }

    func testLaterMilestoneCommandsAreNotDispatched() {
        XCTAssertEqual(dispatcher.dispatch(char("n", [.command, .control]), in: listWithOne), .perform("window.new", layer: .window),
                       "M2: ⌃⌘N opens a new window")
        // ⌘↩：列表里是在新窗口打开选中的项目，文本框里仍是保存并关闭卡片。
        XCTAssertEqual(dispatcher.dispatch(KeyPress(key: .return, modifiers: .command), in: listWithOne),
                       .perform("nav.open_in_new_window", layer: .list))
        var editing = listWithOne
        editing.isTextEditing = true
        XCTAssertEqual(dispatcher.dispatch(KeyPress(key: .return, modifiers: .command), in: editing),
                       .perform("todo.save_close", layer: .textEditing))
        // 提前交付的 M2 命令照常分派（C1：⇧⌘R，C4：⇧⌘A）。
        XCTAssertEqual(dispatcher.dispatch(char("r", [.command, .shift]), in: listWithOne), .perform("repeat.set", layer: .list))
        XCTAssertEqual(dispatcher.dispatch(char("a", [.command, .shift]), in: listWithOne), .perform("reminder.set", layer: .list))
    }

    // MARK: - C5：拷贝（⌘C）与把拷贝的项移到这里（⌥⌘V）

    func testCommandCCopiesTheListSelectionButStaysTextCopyInAField() {
        XCTAssertEqual(dispatcher.dispatch(char("c", .command), in: listWithOne), .perform("edit.copy", layer: .list))
        var none = listWithOne
        none.selectionCount = 0
        XCTAssertEqual(dispatcher.dispatch(char("c", .command), in: none), .disabled("edit.copy", reason: .noSelection))
        var editing = listWithOne
        editing.isTextEditing = true
        XCTAssertEqual(dispatcher.dispatch(char("c", .command), in: editing), .text, "in a text field ⌘C is the normal text copy")
    }

    func testMoveCopiedHereNeedsErrandItemsAndAListThatTakesThem() {
        var context = listWithOne
        context.pasteboardHasItems = true
        XCTAssertEqual(dispatcher.dispatch(char("v", [.command, .option]), in: context), .perform("todo.move_copied_here", layer: .list))
        XCTAssertEqual(dispatcher.disabledReason(for: "todo.move_copied_here", in: context), nil)
        context.selectionCount = 0
        XCTAssertNil(dispatcher.disabledReason(for: "todo.move_copied_here", in: context), "needs no selection: it moves the copied items")

        context.pasteboardHasItems = false
        XCTAssertEqual(dispatcher.disabledReason(for: "todo.move_copied_here", in: context), .nothingCopied)
        XCTAssertEqual(dispatcher.dispatch(char("v", [.command, .option]), in: context),
                       .disabled("todo.move_copied_here", reason: .nothingCopied))

        context.pasteboardHasItems = true
        for view: ListKind in [.logbook, .trash, .upcoming, .filtered] {
            context.view = view
            XCTAssertEqual(dispatcher.disabledReason(for: "todo.move_copied_here", in: context), .cannotTakeItems, "\(view)")
        }
        for view: ListKind in [.inbox, .today, .day, .anytime, .someday, .project, .area] {
            context.view = view
            XCTAssertNil(dispatcher.disabledReason(for: "todo.move_copied_here", in: context), "\(view)")
        }
    }

    // MARK: - 只消费一次

    func testEveryBoundChordResolvesToAtMostOneCommand() {
        let contexts: [FocusContext] = [
            listWithOne,
            { var c = listWithOne; c.isTextEditing = true; return c }(),
            { var c = listWithOne; c.popover = .jumpStart; return c }(),
            { var c = listWithOne; c.listFocused = false; return c }(),
        ]
        for binding in MacKeymap.standard.bindings where !binding.isGlobal {
            for chord in binding.chords {
                for context in contexts {
                    let result = dispatcher.dispatch(KeyPress(key: chord.key, modifiers: chord.modifiers), in: context)
                    // 一个键位在不同层可以各有一条命令（⌘↩，M2）：执行的是这个键位在执行那一层的命令。
                    if case .perform(let id, let layer) = result {
                        let candidates = MacKeymap.standard.commandIDs(for: chord).filter { CommandCatalog.shared[$0]?.scope == layer }
                        XCTAssertEqual([id], candidates, "\(chord.display) in \(context)")
                    }
                }
            }
        }
    }
}
