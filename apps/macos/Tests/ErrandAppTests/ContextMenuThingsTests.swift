// N18：行的右键菜单补齐成 Things 的样子（用户截图 context-menu-mac-user.png，README「Move」一节）：
// 计划… ⌘S · 移动… ⇧⌘M · 标签… ⇧⌘T · 截止日期… ⇧⌘D · 完成 › · 快捷操作 › · — · 重复… ⇧⌘R · 显示简介… ·
// 复制任务 ⌘D · 转换为项目 · 转换为笔记（N31）· 删除任务 ⌫ · — · 从项目中移除 ·（在项目中显示）· — · 共享 ›
// - 右边的快捷键和菜单栏同一张键位表，不会对不上；
// - 标题跟着选中项：任务 / 项目 / N 个任务；
// - 项目行没有「转换为项目」「转换为笔记」「从项目中移除」；分组标题行是它 ··· 菜单里的那些；垃圾箱里是「放回原处」。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class ContextMenuThingsTests: XCTestCase {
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

    private func row(_ id: String, _ main: MainWindowController) throws -> Int {
        try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == id }, "\(id) is not a row")
    }

    private func titles(_ menu: NSMenu?) -> [String] {
        (menu?.items ?? []).map { $0.isSeparatorItem ? "-" : $0.title }
    }

    private func item(_ menu: NSMenu?, _ title: String) throws -> NSMenuItem {
        try XCTUnwrap(menu?.items.first { $0.title == title }, "no \(title) in \(titles(menu))")
    }

    // MARK: 顺序与快捷键

    func testToDoMenuHasThingsItemsInThingsOrderWithTheirShortcuts() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("罗马度假")
        let a = try store.create(title: "键盘快捷键", notes: "", in: .project(p), after: nil)
        let main = open(store, .project(p))
        let menu = try XCTUnwrap(main.list.contextMenuForTesting(row: try row(a, main)))
        // 截图里是在项目自己里面：没有「在项目中显示」。
        XCTAssertEqual(titles(menu), ["计划…", "移动…", "标签…", "截止日期…", "完成", "快捷操作", "-",
                                      "重复…", "显示简介…", "复制任务", "转换为项目", "转换为笔记", "删除任务", "-",
                                      "从项目中移除", "-", "共享"])
        let keys = menu.items.filter { !$0.isSeparatorItem }.map { item -> String in
            guard !item.keyEquivalent.isEmpty else { return "" }
            return KeyChordDisplay.string(item.keyEquivalent, item.keyEquivalentModifierMask)
        }
        XCTAssertEqual(keys, ["⌘S", "⇧⌘M", "⇧⌘T", "⇧⌘D", "", "", "⇧⌘R", "", "⌘D", "", "", "⌫", "", ""])
        XCTAssertNotNil(try item(menu, "完成").submenu)
        XCTAssertNotNil(try item(menu, "快捷操作").submenu)
        XCTAssertNotNil(try item(menu, "共享").submenu)
    }

    func testEveryShortcutInTheRowMenuIsTheMainMenusShortcut() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("罗马度假")
        let a = try store.create(title: "a", notes: "", in: .project(p), after: nil)
        let main = open(store, .today)
        try store.setWhen([a], .on(d, evening: false))
        main.show(.today)
        let menu = try XCTUnwrap(main.list.contextMenuForTesting(row: try row(a, main)))
        let bar = CommandMenuBuilder(catalog: .shared, keymap: .standard, localizer: Localizer(languages: ["zh-Hans"]))
            .buildMainMenu(appName: "Errand")
        var barItems: [String: NSMenuItem] = [:]
        func walk(_ m: NSMenu) {
            for i in m.items {
                if let id = i.identifier?.rawValue { barItems[id] = i }
                if let sub = i.submenu { walk(sub) }
            }
        }
        walk(bar)
        var checked = 0
        func compare(_ m: NSMenu) {
            for i in m.items {
                if let sub = i.submenu { compare(sub) }
                guard let id = i.representedObject as? String, let other = barItems[id] else { continue }
                XCTAssertEqual(i.keyEquivalent, other.keyEquivalent, id)
                XCTAssertEqual(i.keyEquivalentModifierMask, other.keyEquivalentModifierMask, id)
                if !i.keyEquivalent.isEmpty { checked += 1 }
            }
        }
        compare(menu)
        XCTAssertGreaterThanOrEqual(checked, 10, "When, Move, Tags, Deadline, Repeat, Duplicate, Delete, Complete, Today, …")
    }

    func testShortcutsSubmenuHoldsTheDateCommandsAndEachRuns() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .anytime, after: nil)
        try store.setDeadline([a], d.adding(days: 3))
        let main = open(store, .anytime)
        let menu = try XCTUnwrap(main.list.contextMenuForTesting(row: try row(a, main)))
        let sub = try XCTUnwrap(try item(menu, "快捷操作").submenu)
        XCTAssertEqual(titles(sub), ["开始于今天", "开始于今晚", "开始于随时", "开始于某天", "-",
                                     "开始日期 +1 天", "开始日期 −1 天", "开始日期 +1 周", "开始日期 −1 周", "-",
                                     "截止日期 +1 天", "截止日期 −1 天", "截止日期 +1 周", "截止日期 −1 周", "清除截止日期"])
        XCTAssertEqual(sub.items.first?.keyEquivalent, "t")
        for i in sub.items where !i.isSeparatorItem {
            let id = try XCTUnwrap(i.representedObject as? String)
            XCTAssertTrue(main.handler.handles(id), id)
        }
        let today = try item(sub, "开始于今天")
        _ = today.target?.perform(today.action, with: today)
        XCTAssertEqual(try store.task(a).when, .on(d, evening: false))
        let clear = try item(sub, "清除截止日期")
        _ = clear.target?.perform(clear.action, with: clear)
        XCTAssertNil(try store.task(a).deadline)
    }

    // MARK: 转换为项目、共享（显示简介见 GetInfoTests，拷贝链接见 ItemLinkTests，拷贝为见 CopyAsTests）

    func testConvertRunsN12sCommand() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .anytime, after: nil)
        let main = open(store, .anytime)
        let menu = try XCTUnwrap(main.list.contextMenuForTesting(row: try row(a, main)))
        XCTAssertEqual(menu.items.filter { $0.representedObject as? String == "todo.convert" }.count, 1, "one Convert item")
        let convert = try item(menu, "转换为项目")
        XCTAssertTrue(convert.isEnabled)
        _ = convert.target?.perform(convert.action, with: convert)
        XCTAssertTrue(try store.task(a).isProject)
    }

    func testRepeatSubmenuOnATemplateShowsCommandShiftROnEditRule() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let t = try store.create(title: "例会", notes: "", in: .anytime, after: nil)
        try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY;BYDAY=MO"))
        let main = open(store, .repeating)
        let menu = try XCTUnwrap(main.list.contextMenuForTesting(row: try row(t, main)))
        XCTAssertTrue(titles(menu).contains("重复"), "\(titles(menu))")
        XCTAssertFalse(titles(menu).contains("重复…"))
        let edit = try XCTUnwrap(try item(menu, "重复").submenu?.items.first)
        XCTAssertEqual(KeyChordDisplay.string(edit.keyEquivalent, edit.keyEquivalentModifierMask), "⇧⌘R")
    }

    func testShareSubmenuSharesTitleAndNotesAsPlainText() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "买面包", notes: "全麦", in: .anytime, after: nil)
        let main = open(store, .anytime)
        let menu = try XCTUnwrap(main.list.contextMenuForTesting(row: try row(a, main)))
        let sub = try XCTUnwrap(try item(menu, "共享").submenu)
        // N41：共享 › 的第一项是「问问 Siri」，一条分隔线，再是拷贝。
        XCTAssertEqual(sub.items.prefix(3).map(\.title), ["问问 Siri", "", "拷贝"])
        XCTAssertTrue(sub.items[1].isSeparatorItem)
        XCTAssertTrue(sub.items.contains { $0.title == "更多…" }, "the system share picker for everything else")
        let board = NSPasteboard(name: NSPasteboard.Name("errand.test.\(UUID())"))
        defer { board.releaseGlobally() }
        main.handler.pasteboard = board
        let copy = try XCTUnwrap(sub.items.first { $0.title == "拷贝" })
        _ = copy.target?.perform(copy.action, with: copy)
        XCTAssertEqual(board.string(forType: .string), "买面包\n全麦")
    }

    // MARK: 跟着选中项变

    func testTitlesFollowTheSelection() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .anytime, after: nil)
        let b = try store.create(title: "b", notes: "", in: .anytime, after: a)
        let main = open(store, .anytime)
        main.list.selectIDs([a, b])
        let menu = try XCTUnwrap(main.list.contextMenuForTesting(row: try row(b, main)))
        XCTAssertTrue(titles(menu).contains("复制 2 个任务"))
        XCTAssertTrue(titles(menu).contains("删除 2 个任务"))
        XCTAssertTrue(titles(menu).contains("将 2 个任务转换为项目"))

        L10n.current = Localizer(languages: ["en"])
        let en = try XCTUnwrap(main.list.contextMenuForTesting(row: try row(b, main)))
        XCTAssertTrue(titles(en).contains("Duplicate 2 To-Dos"))
        XCTAssertTrue(titles(en).contains("Convert 2 To-Dos to Projects"))
        XCTAssertTrue(titles(en).contains("Delete 2 To-Dos"))
        main.list.selectIDs([a])
        let one = try XCTUnwrap(main.list.contextMenuForTesting(row: try row(a, main)))
        XCTAssertEqual(Array(titles(one).prefix(6)), ["When…", "Move…", "Tags…", "Deadline…", "Complete", "Shortcuts"])
        XCTAssertTrue(titles(one).contains("Get Info…"))
        XCTAssertTrue(titles(one).contains("Convert to Project"))
        XCTAssertEqual(titles(one).last, "Share")
    }

    func testProjectRowSaysProjectAndCannotBeConvertedOrRemoved() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let fam = try store.createArea("家庭")
        let p = try store.createProject("装修", area: fam, when: .someday)
        let t = try store.create(title: "量尺寸", notes: "", in: .someday, after: nil)
        let main = open(store, .someday)
        let menu = try XCTUnwrap(main.list.contextMenuForTesting(row: try row(p, main)))
        XCTAssertTrue(titles(menu).contains("复制项目"))
        XCTAssertTrue(titles(menu).contains("删除项目"))
        XCTAssertFalse(titles(menu).contains("转换为项目"))
        XCTAssertFalse(titles(menu).contains("从项目中移除"))
        XCTAssertFalse(titles(menu).contains("从领域中移除"))
        main.list.selectIDs([p, t])
        let mixed = try XCTUnwrap(main.list.contextMenuForTesting(row: try row(t, main)))
        XCTAssertTrue(titles(mixed).contains("删除 2 项"), "\(titles(mixed))")
    }

    func testShowInProjectOnlyOutsideItsProjectAndAreaWording() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let fam = try store.createArea("家庭")
        let p = try store.createProject("罗马度假")
        let a = try store.create(title: "订机票", notes: "", in: .project(p), after: nil)
        let b = try store.create(title: "浇花", notes: "", in: .area(fam), after: nil)
        try store.setWhen([a, b], .on(d, evening: false))
        let main = open(store, .today)
        let menuA = try XCTUnwrap(main.list.contextMenuForTesting(row: try row(a, main)))
        XCTAssertEqual(Array(titles(menuA).suffix(5)), ["-", "从项目中移除", "在项目中显示", "-", "共享"])
        XCTAssertEqual(try item(menuA, "在项目中显示").keyEquivalent, "l")
        let menuB = try XCTUnwrap(main.list.contextMenuForTesting(row: try row(b, main)))
        XCTAssertEqual(Array(titles(menuB).suffix(5)), ["-", "从领域中移除", "在领域中显示", "-", "共享"])
        main.show(.area(fam))
        let inArea = try XCTUnwrap(main.list.contextMenuForTesting(row: try row(b, main)))
        XCTAssertFalse(titles(inArea).contains("在领域中显示"), "already there")
        let remove = try item(inArea, "从领域中移除")
        _ = remove.target?.perform(remove.action, with: remove)
        XCTAssertEqual(try store.task(b).container, .none)
    }

    // MARK: 日志、垃圾箱、分组标题

    func testLogbookRowOffersMarkAsOpen() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .anytime, after: nil)
        try store.setStatus([a], .completed)
        try store.archiveCompleted()
        let main = open(store, .logbook)
        let menu = try XCTUnwrap(main.list.contextMenuForTesting(row: try row(a, main)))
        XCTAssertEqual(try item(menu, "完成").submenu.map(titles), ["标为未完成", "标为取消"])
        XCTAssertTrue(titles(menu).contains("删除任务"))
        let reopen = try XCTUnwrap(try item(menu, "完成").submenu?.items.first)
        _ = reopen.target?.perform(reopen.action, with: reopen)
        XCTAssertEqual(try store.task(a).status, .open)
    }

    func testTrashRowOffersPutBackAndNoEditing() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "a", notes: "", in: .anytime, after: nil)
        try store.delete([a])
        let main = open(store, .trash)
        let menu = try XCTUnwrap(main.list.contextMenuForTesting(row: try row(a, main)))
        XCTAssertEqual(titles(menu), ["放回原处", "-", "显示简介…", "-", "共享"])
        let back = try item(menu, "放回原处")
        XCTAssertTrue(back.isEnabled)
        _ = back.target?.perform(back.action, with: back)
        XCTAssertTrue(try store.query(.anytime).rows.contains { $0.id == a }, "put back where it was")
    }

    func testHeadingRowShowsItsMoreMenu() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("罗马度假")
        let h = try store.createHeading("准备", in: p)
        let main = open(store, .project(p))
        let r = try XCTUnwrap(main.list.modelForApp.rows.firstIndex {
            if $0.kind == .header, case .heading(let id, _) = $0.section { id == h } else { false }
        })
        let menu = try XCTUnwrap(main.list.contextMenuForTesting(row: r))
        XCTAssertEqual(titles(menu), main.list.headingActions(h).map(\.title))
        let convert = try item(menu, "转换为项目")
        _ = convert.target?.perform(convert.action, with: convert)
        XCTAssertTrue(try store.headings(in: p).isEmpty, "the heading became a project")
    }
}

/// 菜单项的 keyEquivalent + 修饰键，按 Apple 的写法拼出来（只用于断言）。
enum KeyChordDisplay {
    static func string(_ key: String, _ mask: NSEvent.ModifierFlags) -> String {
        var s = ""
        if mask.contains(.control) { s += "⌃" }
        if mask.contains(.option) { s += "⌥" }
        if mask.contains(.shift) { s += "⇧" }
        if mask.contains(.command) { s += "⌘" }
        switch key {
        case "\u{8}": s += "⌫"
        case "\r": s += "↩"
        default: s += key.uppercased()
        }
        return s
    }
}
