// requirements.md §6 第 6 条：命令名、菜单项按资源键查文案，BCP 47「具体区域 → 语言 → 英文」回退。

import XCTest
@testable import DaybookCommands

final class LocalizerTests: XCTestCase {
    private let tables: [String: [String: String]] = [
        "en": ["command.todo.create": "New To-Do", "command.app.settings": "Settings…", "only.en": "English"],
        "en-GB": ["command.todo.create": "New To-Do (GB)"],
        "zh-Hans": ["command.todo.create": "新建任务"],
        "zh-Hant-TW": ["command.todo.create": "新增待辦"],
    ]

    func testChainDropsSubtagsFromRightThenEnglish() {
        XCTAssertEqual(Localizer.fallbackChain(for: ["zh-Hant-TW"]), ["zh-Hant-TW", "zh-Hant", "zh", "en"])
        XCTAssertEqual(Localizer.fallbackChain(for: ["en-GB"]), ["en-GB", "en"])
        XCTAssertEqual(Localizer.fallbackChain(for: ["fr-CA", "zh-CN"]), ["fr-CA", "fr", "zh-CN", "zh-Hans", "zh", "en"])
    }

    func testChineseRegionsWithoutScriptInferTheScript() {
        XCTAssertEqual(Localizer.fallbackChain(for: ["zh-CN"]), ["zh-CN", "zh-Hans", "zh", "en"])
        XCTAssertEqual(Localizer.fallbackChain(for: ["zh-SG"]), ["zh-SG", "zh-Hans", "zh", "en"])
        XCTAssertEqual(Localizer.fallbackChain(for: ["zh-TW"]), ["zh-TW", "zh-Hant", "zh", "en"])
        XCTAssertEqual(Localizer.fallbackChain(for: ["zh_HK"]), ["zh-HK", "zh-Hant", "zh", "en"], "accepts POSIX underscores")
    }

    func testRegionTableWinsThenLanguageThenEnglish() {
        XCTAssertEqual(Localizer(tables: tables, languages: ["en-GB"])["command.todo.create"], "New To-Do (GB)")
        XCTAssertEqual(Localizer(tables: tables, languages: ["en-AU"])["command.todo.create"], "New To-Do")
        XCTAssertEqual(Localizer(tables: tables, languages: ["zh-Hant-TW"])["command.todo.create"], "新增待辦")
        XCTAssertEqual(Localizer(tables: tables, languages: ["zh-CN"])["command.todo.create"], "新建任务")
        XCTAssertEqual(Localizer(tables: tables, languages: ["fr-FR"])["command.todo.create"], "New To-Do")
    }

    func testMissingKeyFallsBackPerKeyAndFinallyShowsTheKey() {
        let zh = Localizer(tables: tables, languages: ["zh-Hans"])
        XCTAssertEqual(zh["only.en"], "English", "a key missing in zh falls back to en, not the whole table")
        XCTAssertEqual(zh["no.such.key"], "no.such.key", "visible key makes a missing translation obvious")
    }

    func testBundledTablesCoverEveryCatalogKeyInChineseAndEnglish() {
        let catalog = CommandCatalog.shared
        var keys = catalog.commands.map(\.resourceKey)
        keys += Set(catalog.commands.map(\.group)).map { "group.\($0)" }
        keys += CommandMenuBuilder.menuTitleKeys
        keys += QuickJumpKeys.all
        for language in ["en", "zh-Hans"] {
            let table = Localizer.bundledTables[language] ?? [:]
            for key in keys {
                XCTAssertNotNil(table[key], "\(language) is missing \(key)")
            }
        }
        XCTAssertEqual(Localizer(languages: ["zh-CN"])["command.todo.complete"], "完成")
        XCTAssertEqual(Localizer(languages: ["en-US"])["command.todo.complete"], "Complete")
    }
}
