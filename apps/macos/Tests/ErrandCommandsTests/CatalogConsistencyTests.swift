// 退出条件"菜单、帮助与命令一致"：键位表、菜单栏、帮助面板、工具提示都从核心导出的
// 命令目录（core/fixtures/commands/catalog.json）和同一张 Mac 键位表生成。

import AppKit
import XCTest
@testable import ErrandCommands

final class CatalogConsistencyTests: XCTestCase {
    let catalog = CommandCatalog.shared
    let keymap = MacKeymap.standard

    func testCatalogLoadsFromCoreExportIncludingCoreCommandIDs() {
        XCTAssertEqual(catalog.currentMilestone, "m2")
        for id in ["todo.create", "todo.complete", "edit.undo", "nav.quick_find"] {
            XCTAssertEqual(catalog[id]?.isEnabled, true, id)
        }
        // repeat.set、reminder.set、多窗口（M2，⌃⌘N）都是当前阶段的命令，已启用。
        XCTAssertEqual(catalog["repeat.set"]?.isEnabled, true)
        XCTAssertEqual(catalog["reminder.set"]?.isEnabled, true)
        XCTAssertEqual(catalog["window.new"]?.isEnabled, true)
        XCTAssertEqual(catalog["todo.complete"]?.scope, .list)
        XCTAssertEqual(catalog["todo.complete"]?.batch, true)
    }

    func testKeymapReferencesOnlyCatalogCommands() {
        for binding in keymap.bindings {
            XCTAssertNotNil(catalog[binding.commandID], "keymap binds unknown command \(binding.commandID)")
        }
    }

    func testEveryCatalogCommandIsBoundOrExplicitlyUnbound() {
        for spec in catalog.commands {
            let bound = keymap.binding(for: spec.id) != nil
            let exempt = MacKeymap.unboundByDesign.keys.contains(spec.id)
            XCTAssertTrue(bound != exempt, "\(spec.id): bound=\(bound) exempt=\(exempt)")
        }
    }

    /// 一个键位在同一个分派层只能有一条命令；不同层可以共用（⌘↩：文本框里保存并关闭，列表里在新窗口打开，M2）。
    func testNoChordIsBoundTwiceInTheSameLayer() {
        var seen: [KeyChord: [String]] = [:]
        for binding in keymap.bindings where !binding.isGlobal {
            for chord in binding.chords {
                for other in seen[chord] ?? [] where catalog[other]?.scope == catalog[binding.commandID]?.scope {
                    XCTFail("\(chord.display) bound to both \(other) and \(binding.commandID)")
                }
                seen[chord, default: []].append(binding.commandID)
            }
        }
        XCTAssertEqual(keymap.commandIDs(for: KeyChord(.return, .command)), ["todo.save_close", "nav.open_in_new_window"])
    }

    func testMacDefaultsMatchUIDesignTable() {
        let expected: [String: String] = [
            "todo.create": "⌘N", "todo.create_below": "Space", "project.create": "⌥⌘N",
            "heading.create": "⇧⌘N", "heading.create_from_selection": "⌥⇧⌘N",
            "todo.open": "↩", "todo.save_close": "⌘↩", "todo.duplicate": "⌘D",
            "todo.complete": "⌘K", "todo.cancel": "⌥⌘K", "todo.log_completed": "⇧⌘Y",
            "todo.delete": "⌫", "edit.undo": "⌘Z", "edit.redo": "⇧⌘Z",
            "select.first": "⌥↑", "select.extend_bottom": "⌥⇧↓", "select.all": "⌘A",
            "todo.move": "⇧⌘M", "todo.move_up": "⌘↑", "todo.move_top": "⌥⌘↑",
            "when.jump_start": "⌘S", "when.today": "⌘T", "when.evening": "⌘E",
            "when.anytime": "⌘R", "when.someday": "⌘O", "when.next_day": "⌃]",
            "when.next_week": "⌃⇧]", "deadline.set": "⇧⌘D", "deadline.next_day": "⌃.",
            "deadline.prev_week": "⌃⇧,", "repeat.set": "⇧⌘R", "reminder.set": "⇧⌘A",
            "nav.quick_find": "⌘F", "nav.popover": "⇧⌘O", "nav.inbox": "⌘1", "nav.trash": "⌘7",
            "nav.reveal": "⌘L", "nav.sidebar_next": "⌃⌥⌘↓", "window.new": "⌃⌘N", "window.print": "⌘P", "nav.open_in_new_window": "⌘↩",
            "window.toggle_sidebar": "⌘/", "window.toggle_toolbar": "⌥⌘T",
            "view.toggle_later": "⇧⌘E", "app.settings": "⌘,", "help.shortcuts": "⌘?",
            "tags.clear": "⌃⌫",
        ]
        for (id, display) in expected {
            XCTAssertEqual(keymap.binding(for: id)?.chords.first?.display, display, id)
        }
    }

    // MARK: - 菜单

    @MainActor
    func testEveryEnabledCommandIsInTheMenuOnceWithItsKey() throws {
        let menu = CommandMenuBuilder(catalog: catalog, keymap: keymap, localizer: .init(languages: ["en"]))
            .buildMainMenu(appName: "Errand")
        let items = menuItems(menu)
        let byID = Dictionary(grouping: items, by: { $0.identifier?.rawValue ?? "" })

        for spec in catalog.commands {
            let found = byID[spec.id] ?? []
            guard spec.isEnabled else {
                XCTAssertTrue(found.isEmpty, "\(spec.id) is not enabled yet but is in the menu")
                continue
            }
            // 「修改重复规则」就是「重复…」（Things 只有一项），不单独放进菜单。
            if CommandMenuBuilder.notInMenu.contains(spec.id) {
                XCTAssertTrue(found.isEmpty, "\(spec.id) is folded into another menu item")
                continue
            }
            XCTAssertEqual(found.count, 1, "\(spec.id) should appear exactly once")
            guard let item = found.first else { continue }
            XCTAssertEqual(item.title, Localizer(languages: ["en"])[CommandMenuBuilder.copyAs[spec.id] ?? spec.resourceKey])
            if let binding = keymap.binding(for: spec.id), !binding.isGlobal, let chord = binding.chords.first {
                XCTAssertEqual(item.keyEquivalent, chord.menuKeyEquivalent, spec.id)
                XCTAssertEqual(item.keyEquivalentModifierMask, chord.menuModifierMask, spec.id)
            } else {
                XCTAssertEqual(item.keyEquivalent, "", spec.id)
            }
        }
    }

    /// N35（Things 的 File › Print）：文件菜单的最后一项，和新窗口隔一条线。
    @MainActor
    func testPrintIsTheLastItemOfTheFileMenu() throws {
        for (language, file, title) in [("zh-Hans", "文件", "打印…"), ("en", "File", "Print…")] {
            let bar = CommandMenuBuilder(catalog: catalog, keymap: keymap, localizer: .init(languages: [language])).buildMainMenu(appName: "Errand")
            let menu = try XCTUnwrap(bar.items.first { $0.title == file }?.submenu)
            XCTAssertEqual(menu.items.last?.title, title)
            XCTAssertEqual(menu.items.last?.keyEquivalent, "p")
            XCTAssertEqual(menu.items.last?.keyEquivalentModifierMask, .command)
            XCTAssertTrue(try XCTUnwrap(menu.items.dropLast().last).isSeparatorItem)
        }
    }

    @MainActor
    func testMenuTitlesFollowUILanguage() throws {
        let menu = CommandMenuBuilder(catalog: catalog, keymap: keymap, localizer: .init(languages: ["zh-Hans-CN"]))
            .buildMainMenu(appName: "Errand")
        let complete = try XCTUnwrap(menuItems(menu).first { $0.identifier?.rawValue == "todo.complete" })
        XCTAssertEqual(complete.title, "完成")
    }

    // MARK: - 帮助面板与工具提示

    func testHelpPanelListsExactlyTheEnabledCommandsWithMenuKeys() {
        let localizer = Localizer(languages: ["en"])
        let sections = ShortcutHelp(catalog: catalog, keymap: keymap).sections(localizer: localizer)
        let rows = sections.flatMap(\.rows)
        XCTAssertEqual(rows.map(\.commandID), catalog.commands.filter(\.isEnabled).map(\.id),
                       "help lists enabled commands in catalog order")
        for row in rows {
            XCTAssertEqual(row.title, localizer["command.\(row.commandID)"])
            XCTAssertEqual(row.keys, keymap.binding(for: row.commandID)?.chords.map(\.display) ?? [])
        }
        XCTAssertEqual(sections.first?.title, localizer["group.create"])
    }

    /// N43：三条只从快捷指令进来的命令在帮助面板里怎么读——编辑组里有名字、没有键位，
    /// 菜单栏里不出现（Things 的菜单和键位表都没有它们）。
    @MainActor
    func testTheShortcutsOnlyCommandsReadInTheHelpPanelWithoutAKey() throws {
        let ids = ["todo.delete_forever", "todo.set_completion_date", "todo.set_creation_date"]
        for (language, titles) in [
            ("zh-Hans", ["彻底删除", "设置完成时间", "设置创建时间"]),
            ("en", ["Delete Immediately", "Set Completion Date", "Set Creation Date"]),
        ] {
            let localizer = Localizer(languages: [language])
            let sections = ShortcutHelp(catalog: catalog, keymap: keymap).sections(localizer: localizer)
            let edit = try XCTUnwrap(sections.first { $0.group == "edit" })
            for (id, title) in zip(ids, titles) {
                let row = try XCTUnwrap(edit.rows.first { $0.commandID == id }, id)
                XCTAssertEqual(row.title, title, id)
                XCTAssertEqual(row.keys, [], "\(id) 没有默认键位")
            }
        }
        let menu = CommandMenuBuilder(catalog: catalog, keymap: keymap, localizer: .init(languages: ["en"]))
            .buildMainMenu(appName: "Errand")
        let inMenu = Set(menuItems(menu).compactMap { $0.identifier?.rawValue })
        for id in ids {
            XCTAssertFalse(inMenu.contains(id), "\(id) 不该进菜单")
        }
    }

    func testTooltipShowsTitleAndSameKey() {
        let zh = Localizer(languages: ["zh-CN"])
        let help = ShortcutHelp(catalog: catalog, keymap: keymap)
        XCTAssertEqual(help.tooltip(for: "nav.quick_find", localizer: zh), "快速查找 (⌘F)")
        XCTAssertEqual(help.tooltip(for: "todo.create", localizer: Localizer(languages: ["en"])), "New To-Do (⌘N)")
    }

    // MARK: -

    private func menuItems(_ menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { item -> [NSMenuItem] in
            [item] + (item.submenu.map(menuItems) ?? [])
        }
    }
}

/// UI16：底部工具栏的按钮、提示和置灰都由同一套命令与可用条件生成（ui-design.md §5.12）。
final class BottomToolbarTests: XCTestCase {
    private let toolbar = BottomToolbar(dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard))
    private let zh = Localizer(languages: ["zh-CN"])

    func testHeadingButtonOnlyInProjectsAndDisabledButtonsKeepTheirSlot() {
        let inbox = toolbar.buttons(in: FocusContext(view: .inbox, selectionCount: 0), localizer: zh)
        XCTAssertEqual(inbox.map(\.commandID), ["todo.create", "when.jump_start", "todo.move", "nav.quick_find"])
        XCTAssertEqual(inbox.map(\.isEnabled), [true, false, false, true], "no selection greys When and Move")
        XCTAssertEqual(inbox[1].disabledReason, "先选中一项")
        XCTAssertEqual(inbox[3].tooltip, "快速查找 (⌘F)")

        let project = toolbar.buttons(in: FocusContext(view: .project, selectionCount: 2), localizer: zh)
        XCTAssertEqual(project.map(\.commandID), BottomToolbar.commandIDs)
        XCTAssertTrue(project.allSatisfy(\.isEnabled))
    }

    func testNewToDoIsGreyInLogbookAndTrash() {
        for view in [ListKind.logbook, .trash] {
            let buttons = toolbar.buttons(in: FocusContext(view: view, selectionCount: 1), localizer: zh)
            XCTAssertEqual(buttons.first { $0.commandID == "todo.create" }?.isEnabled, false, "\(view)")
        }
    }
}
