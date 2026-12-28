// N31：列表里的笔记（Things 右键菜单的 Convert to Note，moving-mac-removing.mp4；笔记本身的样子 Things 没有公开资料，
// 理由见 N31-REPORT）。
// - 笔记行没有复选框，原来的位置画一张带横线的纸；读屏念「笔记」，不念「未完成」；
// - 文件 › 新建笔记：和新建任务一样原地打开卡片，有内容才入库；卡片里没有清单和截止日期的图标；
// - 右键菜单「转换为项目」下面是「转换为笔记」；笔记的菜单里没有截止日期、完成、重复，有「转换为任务」；
// - 两个方向都是一次撤销；笔记不能完成，⌘K 跳过它。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandQuickFind
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class ListNotesTests: XCTestCase {
    private var main: MainWindowController?
    private let d = LocalDay(year: 2026, month: 12, day: 18)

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
        return main
    }

    private func menu(_ main: MainWindowController, _ id: TaskID) throws -> NSMenu {
        let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == id })
        return try XCTUnwrap(main.list.contextMenu(forRow: row))
    }

    private func titles(_ menu: NSMenu) -> [String] { menu.items.map { $0.isSeparatorItem ? "-" : $0.title } }

    private func reason(_ command: String, _ main: MainWindowController) -> DisabledReason? {
        main.dispatcher.disabledReason(for: command, in: main.focusContext)
    }

    private func press(_ command: String, _ menu: NSMenu) throws {
        let item = try XCTUnwrap(menu.items.first { $0.representedObject as? String == command }, titles(menu).joined(separator: " "))
        XCTAssertTrue(item.isEnabled, command)
        _ = item.target?.perform(item.action, with: item)
    }

    // MARK: 行

    func testANoteRowHasAPageInsteadOfACheckboxAndVoiceOverSaysNote() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("搬家")
        let todo = try store.create(title: "打包", notes: "", in: .project(p), after: nil)
        let note = try store.createNote(title: "门禁密码", notes: "1234#", in: .project(p), after: todo)
        try store.setWhen([note], .on(d.adding(days: 3), evening: false))
        let main = open(store, .project(p))

        let plain = try XCTUnwrap(main.list.cellView(todo))
        XCTAssertFalse(plain.checkbox.isHidden)
        XCTAssertTrue(plain.noteIcon.isHidden)
        let cell = try XCTUnwrap(main.list.cellView(note))
        XCTAssertTrue(cell.checkbox.isHidden, "nothing to tick")
        XCTAssertFalse(cell.noteIcon.isHidden)
        XCTAssertNotNil(cell.noteIcon.image)
        cell.layoutSubtreeIfNeeded()
        plain.layoutSubtreeIfNeeded()
        XCTAssertEqual(cell.noteIcon.frame.midX, plain.checkbox.frame.midX, accuracy: 0.5, "in the checkbox's place")
        XCTAssertFalse(cell.dateChip.isHidden, "a planned note shows its day like a to-do")
        let spoken = try XCTUnwrap(cell.accessibilityLabel())
        XCTAssertTrue(spoken.contains("门禁密码") && spoken.contains("笔记"), spoken)
        XCTAssertFalse(spoken.contains("未完成"), spoken)
        XCTAssertFalse(try XCTUnwrap(plain.accessibilityLabel()).contains("笔记"))

        // 单元格会复用：转回任务以后，同一行又有复选框。
        try store.convertToTodo([note])
        let back = try XCTUnwrap(main.list.cellView(note))
        XCTAssertFalse(back.checkbox.isHidden)
        XCTAssertTrue(back.noteIcon.isHidden)
    }

    // MARK: 新建

    func testNewNoteOpensACardInPlaceAndIsStoredOnceItHasText() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("搬家")
        let a = try store.create(title: "a", notes: "", in: .project(p), after: nil)
        let b = try store.create(title: "b", notes: "", in: .project(p), after: a)
        let main = open(store, .project(p))
        main.list.selectIDs([a])
        XCTAssertNil(reason("note.create", main))
        main.handler.perform("note.create")

        let pending = try XCTUnwrap(main.list.modelForApp.expandedID)
        let cell = try XCTUnwrap(main.list.cellView(pending))
        XCTAssertFalse(cell.noteIcon.isHidden)
        XCTAssertTrue(cell.checkbox.isHidden)
        XCTAssertEqual(cell.titleField.placeholderString, "新笔记")
        XCTAssertTrue(cell.addChecklistButton.isHidden, "a note has no checklist")
        XCTAssertTrue(cell.addDeadlineButton.isHidden, "a note has no deadline")
        XCTAssertFalse(cell.addWhenButton.isHidden)
        XCTAssertFalse(cell.addTagsButton.isHidden)
        XCTAssertFalse(cell.cardTabOrder.contains { $0 === cell.addChecklistButton || $0 === cell.addDeadlineButton })
        XCTAssertEqual(try store.query(.project(p)).rows.map(\.id), [a, b], "blank: not stored")

        main.list.card(pending, didChangeTitle: "注意事项")
        main.list.collapseCard()
        let rows = try store.query(.project(p)).rows
        XCTAssertEqual(rows.map(\.title), ["a", "注意事项", "b"], "under the selected row")
        XCTAssertEqual(rows.map(\.isNote), [false, true, false])
        XCTAssertEqual(main.list.modelForApp.rows.filter { $0.kind == .task }.map(\.isNote), [false, true, false])

        // 空着收起：丢掉，不占撤销。
        main.handler.perform("note.create")
        main.list.collapseCard()
        XCTAssertEqual(try store.query(.project(p)).rows.count, 3)
        main.handler.perform("edit.undo")
        XCTAssertEqual(try store.query(.project(p)).rows.map(\.id), [a, b], "one undo removes the note")
    }

    /// 新任务的卡片紧跟在新笔记后面用同一个单元格：占位文字、图标都要换回来。
    func testANewToDoAfterANewNoteIsAPlainToDoCard() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = open(store, .inbox)
        main.handler.perform("note.create")
        main.list.collapseCard()
        main.handler.perform("todo.create")
        let id = try XCTUnwrap(main.list.modelForApp.expandedID)
        let cell = try XCTUnwrap(main.list.cellView(id))
        XCTAssertFalse(cell.checkbox.isHidden)
        XCTAssertTrue(cell.noteIcon.isHidden)
        XCTAssertEqual(cell.titleField.placeholderString, "新任务")
        XCTAssertFalse(cell.addChecklistButton.isHidden)
        XCTAssertFalse(cell.addDeadlineButton.isHidden)
        main.list.card(id, didChangeTitle: "买菜")
        main.list.collapseCard()
        XCTAssertEqual(try store.query(.inbox).rows.map(\.isNote), [false])
    }

    func testNewNoteIsInTheFileMenuWithoutAKeyAndGreyWhereNothingCanBeCreated() throws {
        for (language, file, title) in [("en", "File", "New Note"), ("zh-Hans", "文件", "新建笔记")] {
            let menu = CommandMenuBuilder(catalog: .shared, keymap: .standard, localizer: Localizer(languages: [language]))
                .buildMainMenu(appName: "Errand")
            let items = try XCTUnwrap(menu.items.first { $0.title == file }?.submenu, language).items
            let ids = items.compactMap { $0.identifier?.rawValue }
            let i = try XCTUnwrap(ids.firstIndex(of: "note.create"), language)
            XCTAssertEqual(ids[..<i].last, "todo.create_below", "right after the new to-do commands")
            let item = try XCTUnwrap(items.first { $0.identifier?.rawValue == "note.create" })
            XCTAssertEqual(item.title, title)
            XCTAssertEqual(item.keyEquivalent, "", "Things' shortcut list (2785159) has none")
        }
        let store = try CoreTaskStore.inMemory(today: d)
        let main = open(store, .logbook)
        XCTAssertEqual(reason("note.create", main), .notInThisView)
        main.show(.trash)
        XCTAssertEqual(reason("note.create", main), .notInThisView)
        main.show(.repeating)
        XCTAssertEqual(reason("note.create", main), .notInThisView)
        main.show(.today)
        XCTAssertNil(reason("note.create", main))
    }

    // MARK: 编辑

    func testANotesTextIsEditedInPlace() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let n = try store.createNote(title: "门禁", notes: "旧", in: .anytime, after: nil)
        let main = open(store, .anytime)
        main.list.expandCard(n)
        let cell = try XCTUnwrap(main.list.cellView(n))
        XCTAssertTrue(cell.addChecklistButton.isHidden)
        XCTAssertTrue(cell.addDeadlineButton.isHidden)
        main.list.card(n, didChangeTitle: "门禁密码")
        main.list.card(n, didChangeNotes: "1234#")
        main.list.collapseCard()
        XCTAssertEqual(try store.task(n).title, "门禁密码")
        XCTAssertEqual(try store.task(n).notes, "1234#")
        XCTAssertTrue(try store.task(n).isNote)

        // 带列表符号的几行粘贴进来还是文字，不变成清单（笔记没有清单）；⇧⌘C 也不会新建清单项。
        main.list.expandCard(n)
        XCTAssertFalse(main.list.paste("- 一\n- 二", into: .notes))
        main.list.addChecklistToOpenCard()
        XCTAssertTrue(try XCTUnwrap(main.list.cellView(n)).checklistFields.isEmpty)
        XCTAssertTrue(try store.checklist(of: n).isEmpty)
    }

    func testNotesAreReorderedLikeToDos() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("搬家")
        let a = try store.create(title: "a", notes: "", in: .project(p), after: nil)
        let b = try store.create(title: "b", notes: "", in: .project(p), after: a)
        let n = try store.createNote(title: "n", notes: "", in: .project(p), after: b)
        let main = open(store, .project(p))
        let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == n })
        let table = try XCTUnwrap(main.list.tableForFocus as? NSTableView)
        let dragged = try XCTUnwrap(main.list.tableView(table, pasteboardWriterForRow: row) as? NSPasteboardItem)
        XCTAssertEqual(dragged.string(forType: .errandIDs), n, "a note row can be dragged")
        XCTAssertTrue(main.list.acceptsReorder([n], toIndex: 0))
        main.list.selectIDs([n])
        main.handler.perform("todo.move_up")
        XCTAssertEqual(try store.query(.project(p)).rows.map(\.title), ["a", "n", "b"])
    }

    // MARK: 菜单

    func testTheMenuOfANoteHasOnlyWhatANoteHas() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("搬家")
        let t = try store.create(title: "t", notes: "", in: .project(p), after: nil)
        let n = try store.createNote(title: "n", notes: "", in: .project(p), after: t)
        let m = try store.createNote(title: "m", notes: "", in: .project(p), after: n)
        let main = open(store, .project(p))
        let note = try menu(main, n)
        XCTAssertEqual(titles(note), ["计划…", "移动…", "标签…", "快捷操作", "-", "显示简介…", "复制笔记", "转换为任务", "删除笔记", "-",
                                      "从项目中移除", "-", "共享"])
        let shortcuts = try XCTUnwrap(note.items.first { $0.title == "快捷操作" }?.submenu)
        XCTAssertFalse(titles(shortcuts).contains { $0.contains("截止") }, "no deadline commands: \(titles(shortcuts))")
        XCTAssertNotEqual(titles(shortcuts).last, "-")

        main.list.selectIDs([n, m])
        XCTAssertEqual(main.list.contextMenuItems().map(\.title).filter { $0.contains("笔记") || $0.contains("转换") },
                       ["复制 2 条笔记", "将 2 条笔记转换为任务", "删除 2 条笔记"])
        main.list.selectIDs([t, n])
        XCTAssertEqual(main.list.contextMenuItems().map(\.title).filter { $0.contains("2 ") || $0.contains("转换") },
                       ["复制 2 项", "删除 2 项"], "a mixed selection is neither")
    }

    func testCommandsANoteCannotHaveAreGrey() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let t = try store.create(title: "t", notes: "", in: .anytime, after: nil)
        let n = try store.createNote(title: "n", notes: "", in: .anytime, after: t)
        let main = open(store, .anytime)
        let toDoOnly = ["todo.complete", "todo.cancel", "todo.reopen", "deadline.set", "deadline.next_day", "deadline.clear",
                        "reminder.set", "reminder.clear", "repeat.set"]
        main.list.selectIDs([n])
        for command in toDoOnly { XCTAssertEqual(reason(command, main), .isNote, command) }
        XCTAssertEqual(reason("todo.convert", main), .cannotConvert, "a note is not turned into a project directly")
        for command in ["when.jump_start", "when.today", "tags.edit", "todo.move", "todo.duplicate", "todo.delete", "todo.get_info"] {
            XCTAssertNil(reason(command, main), command)
        }
        main.list.selectIDs([t, n])
        for command in ["todo.complete", "deadline.set", "reminder.set"] {
            XCTAssertNil(reason(command, main), "\(command) applies to the to-dos of a mixed selection")
        }
        XCTAssertEqual(L10n["disabled.is_note"], "笔记没有这一项")
    }

    func testConvertToNoteTakesOpenNonRepeatingToDosOnly() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .anytime, after: nil)
        let b = try store.create(title: "b", notes: "", in: .anytime, after: a)
        let n = try store.createNote(title: "n", notes: "", in: .anytime, after: b)
        let done = try store.create(title: "done", notes: "", in: .anytime, after: b)
        try store.setStatus([done], .completed)
        let work = try store.createArea("工作")
        let p = try store.createProject("项目", area: work)
        let daily = try store.create(title: "每天", notes: "", in: .anytime, after: b)
        try store.setRepeat(daily, RepeatSetting(mode: .schedule, rule: "FREQ=DAILY", anchor: d))
        let main = open(store, .anytime)
        XCTAssertEqual(reason("todo.convert_to_note", main), .noSelection)
        main.list.selectIDs([a])
        XCTAssertNil(reason("todo.convert_to_note", main))
        XCTAssertEqual(reason("note.convert_to_todo", main), .notANote)
        main.list.selectIDs([a, b])
        XCTAssertNil(reason("todo.convert_to_note", main), "several at once")
        for ids: Set<TaskID> in [[n], [a, n], [done]] {
            main.list.selectIDs(ids)
            XCTAssertEqual(reason("todo.convert_to_note", main), .cannotConvertToNote, "\(ids)")
        }
        main.list.selectIDs([n])
        XCTAssertNil(reason("note.convert_to_todo", main))
        main.list.selectIDs([a, n])
        XCTAssertEqual(reason("note.convert_to_todo", main), .notANote)
        main.show(.area(work))
        main.list.selectIDs([p])
        XCTAssertEqual(reason("todo.convert_to_note", main), .cannotConvertToNote, "a project")
        main.show(.repeating)
        main.list.selectIDs([daily])
        XCTAssertEqual(reason("todo.convert_to_note", main), .cannotConvertToNote, "a repeating template")
        try store.delete([n, a])
        main.show(.trash)
        main.list.selectIDs([n])
        XCTAssertEqual(reason("note.convert_to_todo", main), .notANote, "in the Trash")
        main.list.selectIDs([a])
        XCTAssertEqual(reason("todo.convert_to_note", main), .cannotConvertToNote, "in the Trash")
    }

    /// 重复项目里的任务不能变成项目（项目不能套在里面），变成笔记没有妨碍，核心也收。
    func testAToDoInsideARepeatingProjectBecomesANoteButNotAProject() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("周会", area: nil)
        let t = try store.create(title: "会议号", notes: "", in: .project(p), after: nil)
        try store.setRepeat(p, RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY", anchor: d))
        let main = open(store, .project(p))
        main.list.selectIDs([t])
        XCTAssertEqual(reason("todo.convert", main), .cannotConvert)
        XCTAssertNil(reason("todo.convert_to_note", main))
    }

    // MARK: 转换

    func testConvertingBothWaysFromTheMenuStaysInPlaceAndUndoes() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("搬家")
        let a = try store.create(title: "a", notes: "", in: .project(p), after: nil)
        let t = try store.create(title: "合同", notes: "原件", in: .project(p), after: a)
        let z = try store.create(title: "z", notes: "", in: .project(p), after: t)
        _ = try store.addChecklist(to: t, titles: ["甲方", "乙方"], after: nil)
        try store.setDeadline([t], d.adding(days: 2))
        let main = open(store, .project(p))
        XCTAssertEqual(store.taskCount(p), 3)

        try press("todo.convert_to_note", try menu(main, t))
        XCTAssertEqual(try store.query(.project(p)).rows.map(\.id), [a, t, z], "same place")
        XCTAssertTrue(try store.task(t).isNote)
        XCTAssertNil(try store.task(t).deadline)
        XCTAssertEqual(try store.task(t).notes, "原件\n- [ ] 甲方\n- [ ] 乙方")
        XCTAssertEqual(main.list.selection, [t], "still selected")
        XCTAssertEqual(main.list.lastAnnouncement, "已转换为笔记「合同」")
        XCTAssertEqual(store.taskCount(p), 2, "not counted in the sidebar")
        main.handler.perform("edit.undo")
        XCTAssertFalse(try store.task(t).isNote)
        XCTAssertEqual(try store.task(t).deadline, d.adding(days: 2))
        XCTAssertEqual(try store.checklist(of: t).map(\.title), ["甲方", "乙方"])
        main.handler.perform("edit.redo")

        try press("note.convert_to_todo", try menu(main, t))
        XCTAssertFalse(try store.task(t).isNote)
        XCTAssertEqual(try store.task(t).status, .open)
        XCTAssertEqual(main.list.lastAnnouncement, "已转换为任务「合同」")
        main.handler.perform("edit.undo")
        XCTAssertTrue(try store.task(t).isNote, "one undo")
    }

    func testConvertingSeveralIsOneUndoStepAndAnnouncesTheCount() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let ids = try ["a", "b"].map { try store.create(title: $0, notes: "", in: .anytime, after: nil) }
        let main = open(store, .anytime)
        main.list.selectIDs(Set(ids))
        main.handler.perform("todo.convert_to_note")
        XCTAssertEqual(try ids.map { try store.task($0).isNote }, [true, true])
        XCTAssertEqual(main.list.lastAnnouncement, "已将 2 个任务转换为笔记")
        main.handler.perform("note.convert_to_todo")
        XCTAssertEqual(main.list.lastAnnouncement, "已将 2 条笔记转换为任务")
        main.handler.perform("edit.undo")
        XCTAssertEqual(try ids.map { try store.task($0).isNote }, [true, true])
        main.handler.perform("edit.undo")
        XCTAssertEqual(try ids.map { try store.task($0).isNote }, [false, false])
    }

    /// 卡片开着时转换：清单写进了备注，开着的草稿还是旧备注，接着打字会把清单盖掉。所以先存好、收起卡片。
    func testConvertingAnOpenCardKeepsWhatWasTypedAndTheChecklist() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let t = try store.create(title: "合同", notes: "", in: .anytime, after: nil)
        _ = try store.addChecklist(to: t, titles: ["甲方"], after: nil)
        let main = open(store, .anytime)
        main.list.expandCard(t)
        main.list.card(t, didChangeNotes: "刚打的字")
        main.handler.perform("todo.convert_to_note")
        XCTAssertEqual(try store.task(t).notes, "刚打的字\n- [ ] 甲方")
        XCTAssertNil(main.list.modelForApp.expandedID)
        XCTAssertEqual(main.list.selection, [t])
        XCTAssertEqual(main.list.modelForApp.rows.first { $0.id == t }?.notes, "刚打的字\n- [ ] 甲方")
    }

    func testCompletingAMixedSelectionLeavesTheNotes() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        try store.setLogMode(.immediate)
        let t = try store.create(title: "t", notes: "", in: .anytime, after: nil)
        let n = try store.createNote(title: "n", notes: "", in: .anytime, after: t)
        let main = open(store, .anytime)
        main.list.selectIDs([t, n])
        main.handler.perform("todo.complete")
        XCTAssertEqual(try store.task(t).status, .completed)
        XCTAssertEqual(try store.task(n).status, .open)
        XCTAssertFalse(main.list.isLeavingForTesting(n), "the note stays")
        XCTAssertEqual(main.list.lastAnnouncement, "已完成 t")
        main.list.toggleStatus([n], cancel: false)
        XCTAssertEqual(try store.task(n).status, .open)
        XCTAssertNil(main.lastReportedErrorForTesting)
    }

    // MARK: 计划、简介、搜索

    func testJumpStartOffersNoReminderForNotes() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let t = try store.create(title: "t", notes: "", in: .anytime, after: nil)
        let n = try store.createNote(title: "n", notes: "", in: .anytime, after: t)
        let main = open(store, .anytime)
        func reminderRow(_ ids: [TaskID]) -> String? {
            let picker = main.makeWhenPicker(for: ids)
            _ = picker.view
            return picker.reminderRowTitle
        }
        XCTAssertNil(reminderRow([n]))
        XCTAssertEqual(reminderRow([t]), "添加提醒")
        XCTAssertEqual(reminderRow([t, n]), "添加提醒", "for the to-dos of a mixed selection")
    }

    func testGetInfoSaysNote() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let n = try store.createNote(title: "n", notes: "", in: .anytime, after: nil)
        let info = ItemInfoController(info: try store.itemInfo(n), localizer: Localizer(languages: ["zh-Hans"])) {}
        func labels(_ v: NSView) -> [String] {
            ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(labels)
        }
        XCTAssertTrue(labels(info.view).contains("笔记"), "\(labels(info.view))")
    }

    func testANoteIsFoundAndOpened() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("搬家")
        let n = try store.createNote(title: "门禁密码", notes: "1234#", in: .project(p), after: nil)
        let main = open(store, .today)
        let hit = try XCTUnwrap(try store.search("门禁").first { $0.id == n })
        XCTAssertEqual(hit.kind, "note")
        XCTAssertEqual(TaskHit.Kind(rawValue: hit.kind), .note)
        var model = QuickFindModel(localizer: Localizer(languages: ["zh-Hans"]))
        let request = try XCTUnwrap(model.setQuery("门禁", composing: false))
        model.receive([TaskHit(id: n, kind: .note, title: "门禁密码", isOpen: true, inTitle: true)], for: request)
        XCTAssertTrue(model.sections.flatMap(\.items).contains { $0.destination == .todo(n) }, "Quick Find lists it with the to-dos")
        main.openForTesting(hit)
        XCTAssertEqual(main.currentView, .project(p))
        XCTAssertEqual(main.list.selection, [n])
        XCTAssertEqual(main.list.modelForApp.expandedID, n)

        // 已完成的项目里的笔记不进日志：打开它的项目，不去日志。
        try store.setStatus([p], .completed)
        try store.archiveCompleted()
        let logged = try XCTUnwrap(try store.searchPage("门禁", tags: []).results.first { $0.id == n })
        XCTAssertTrue(logged.isLogged)
        main.show(.today)
        main.openForTesting(logged)
        XCTAssertEqual(main.currentView, .project(p))
    }

    /// 笔记的链接和拷贝的文字（N26、N30）：链接在它的项目里选中它，项目进了日志也一样；拷贝的文字没有勾选框。
    func testALinkToANoteSelectsItAndItsTextIsCopied() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("搬家")
        let n = try store.createNote(title: "门禁密码", notes: "1234#", in: .project(p), after: nil)
        let main = open(store, .today)
        main.reveal(n)
        XCTAssertEqual(main.currentView, .project(p))
        XCTAssertEqual(main.list.selection, [n])
        XCTAssertEqual(main.list.shareText, "门禁密码\n1234#")
        try store.setStatus([p], .completed)
        try store.archiveCompleted()
        main.show(.today)
        main.reveal(n)
        XCTAssertEqual(main.currentView, .project(p), "a note never has a row in the Logbook")
        XCTAssertEqual(main.list.selection, [n])
    }
}

private extension CoreTaskStore {
    func taskCount(_ project: String) -> Int? { try? sidebar().projects.first { $0.id == project }?.openCount }
}
