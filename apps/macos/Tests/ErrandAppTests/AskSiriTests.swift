// N41：「问问 Siri」。Things 3.24.1 的发布说明只说右键菜单里加了 Ask Siri，没写在哪一格、点了做什么。
// Errand 放在「共享 ›」的第一项，点了把选中项的「显示」动作捐给 Siri（公开 API 只有捐赠）。
// 顶层菜单的顺序不变（N18 照用户截图排的那一份）。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandIntents
import ErrandStore
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class AskSiriTests: XCTestCase {
    private var main: MainWindowController?
    private var store: CoreTaskStore?
    private var donated: [[ErrandItem]] = []
    private var originalDonation: (([ErrandItem]) -> Void)?
    private let d = LocalDay(year: 2026, month: 12, day: 28)

    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
        IntentActivity.reset()
        originalDonation = SiriDonation.donate
        SiriDonation.donate = { [unowned self] items in donated.append(items) }
    }

    override func tearDown() {
        if let originalDonation { SiriDonation.donate = originalDonation }
        ErrandIntentRuntime.shared = nil
        IntentActivity.reset()
        main?.window?.close()
        main = nil
        store?.close()
        store = nil
        super.tearDown()
    }

    private func open() throws -> (MainWindowController, TaskID) {
        let store = try CoreTaskStore.inMemory(today: d)
        self.store = store
        let id = try store.create(title: "订车", notes: "", in: .inbox, after: nil)
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        self.main = main
        main.window?.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
        main.show(.inbox)
        ErrandIntentRuntime.shared = ErrandIntentRuntime(store: store)
        return (main, id)
    }

    func testTheShareMenuStartsWithAskSiri() throws {
        let (main, id) = try open()
        let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == id })
        let menu = try XCTUnwrap(main.list.contextMenuForTesting(row: row))
        let share = try XCTUnwrap(menu.items.last)
        XCTAssertEqual(share.title, "共享")
        let submenu = try XCTUnwrap(share.submenu)
        XCTAssertEqual(submenu.items.first?.title, "问问 Siri")
        XCTAssertEqual(submenu.items[1].isSeparatorItem, true)
        XCTAssertEqual(submenu.items[2].title, L10n["command.edit.copy"])
        // 顶层最后一项还是「共享 ›」，前面一条分隔线（N18 的顺序没动）。
        XCTAssertTrue(menu.items[menu.items.count - 2].isSeparatorItem)
    }

    func testAskSiriDonatesTheSelectedItems() throws {
        let (main, id) = try open()
        let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == id })
        let menu = try XCTUnwrap(main.list.contextMenuForTesting(row: row))
        let ask = try XCTUnwrap(menu.items.last?.submenu?.items.first)
        XCTAssertTrue(ask.isEnabled)
        _ = ask.target?.perform(ask.action, with: ask)
        XCTAssertEqual(donated.count, 1)
        XCTAssertEqual(donated[0].map(\.id), [id])
        XCTAssertEqual(donated[0].map(\.title), ["订车"])
        XCTAssertEqual(SiriDonation.lastDonation, [id])
    }

    func testAskSiriIsDisabledWithoutAWiredAction() throws {
        let (main, id) = try open()
        main.list.onAskSiri = nil
        let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == id })
        let menu = try XCTUnwrap(main.list.contextMenuForTesting(row: row))
        let ask = try XCTUnwrap(menu.items.last?.submenu?.items.first)
        XCTAssertFalse(ask.isEnabled)
    }

    func testTheTitleIsLocalizedInBothLanguages() {
        XCTAssertEqual(Localizer(languages: ["zh-Hans"])["menu.row.ask_siri"], "问问 Siri")
        XCTAssertEqual(Localizer(languages: ["en"])["menu.row.ask_siri"], "Ask Siri")
    }

    func testAskSiriDoesNothingWithoutARuntime() {
        ErrandIntentRuntime.shared = nil
        SiriDonation.askSiri(about: ["whatever"])
        XCTAssertTrue(donated.isEmpty)
    }
}
