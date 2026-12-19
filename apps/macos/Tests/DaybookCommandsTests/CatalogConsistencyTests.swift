// 退出条件"菜单、帮助与命令一致"：键位表、菜单栏、帮助面板、工具提示都从核心导出的
// 命令目录（core/fixtures/commands/catalog.json）和同一张 Mac 键位表生成。

import AppKit
import XCTest
@testable import DaybookCommands

final class CatalogConsistencyTests: XCTestCase {
    let catalog = CommandCatalog.shared
    let keymap = MacKeymap.standard

    func testCatalogLoadsFromCoreExportIncludingCoreCommandIDs() {
        XCTAssertEqual(catalog.currentMilestone, "m1")
        for id in ["todo.create", "todo.complete", "edit.undo", "nav.quick_find"] {
            XCTAssertEqual(catalog[id]?.isEnabled, true, id)
        }
        XCTAssertEqual(catalog["repeat.set"]?.isEnabled, false)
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

    func testNoChordIsBoundTwice() {
        var seen: [KeyChord: String] = [:]
        for binding in keymap.bindings {
            for chord in binding.chords {
                if let other = seen[chord] {
                    XCTFail("\(chord.display) bound to both \(other) and \(binding.commandID)")
                }
                seen[chord] = binding.commandID
            }
        }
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
            "nav.reveal": "⌘L", "nav.sidebar_next": "⌃⌥⌘↓", "window.new": "⌃⌘N",
            "window.toggle_sidebar": "⌘/", "window.toggle_toolbar": "⌥⌘T",
            "view.toggle_later": "⇧⌘E", "app.settings": "⌘,", "help.shortcuts": "⌘?",
        ]
        for (id, display) in expected {
            XCTAssertEqual(keymap.binding(for: id)?.chords.first?.display, display, id)
        }
    }

    // MARK: - 菜单

    @MainActor
    func testEveryEnabledCommandIsInTheMenuOnceWithItsKey() throws {
        let menu = CommandMenuBuilder(catalog: catalog, keymap: keymap, localizer: .init(languages: ["en"]))
            .buildMainMenu(appName: "Daybook")
        let items = menuItems(menu)
        let byID = Dictionary(grouping: items, by: { $0.identifier?.rawValue ?? "" })

        for spec in catalog.commands {
            let found = byID[spec.id] ?? []
            guard spec.isEnabled else {
                XCTAssertTrue(found.isEmpty, "\(spec.id) is not enabled yet but is in the menu")
                continue
            }
            XCTAssertEqual(found.count, 1, "\(spec.id) should appear exactly once")
            guard let item = found.first else { continue }
            XCTAssertEqual(item.title, Localizer(languages: ["en"])[spec.resourceKey])
            if let binding = keymap.binding(for: spec.id), !binding.isGlobal, let chord = binding.chords.first {
                XCTAssertEqual(item.keyEquivalent, chord.menuKeyEquivalent, spec.id)
                XCTAssertEqual(item.keyEquivalentModifierMask, chord.menuModifierMask, spec.id)
            } else {
                XCTAssertEqual(item.keyEquivalent, "", spec.id)
            }
        }
    }

    @MainActor
    func testMenuTitlesFollowUILanguage() throws {
        let menu = CommandMenuBuilder(catalog: catalog, keymap: keymap, localizer: .init(languages: ["zh-Hans-CN"]))
            .buildMainMenu(appName: "Daybook")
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
