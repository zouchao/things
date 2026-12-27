// N30：编辑 › 拷贝为 › 纯文本、JSON、链接（Things 3.26 的 Edit › Copy As），共享 › 拷贝、拷贝为 JSON。
// 格式的细节在核心的 copy_as.rs 里测；这里看命令、菜单和剪贴板。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class CopyAsTests: XCTestCase {
    private var main: MainWindowController!
    private var store: CoreTaskStore!
    private var board: NSPasteboard!
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    override func setUp() async throws {
        L10n.current = Localizer(languages: ["zh-Hans"])
        store = try CoreTaskStore.inMemory(today: d)
        main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                    dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                    defaults: scratchDefaults(), frameAutosaveName: nil)
        main.window?.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
        board = NSPasteboard(name: .init("errand.test.\(UUID())"))
        main.handler.pasteboard = board
    }

    override func tearDown() async throws {
        main.window?.close()
        main = nil
        board.releaseGlobally()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private var pasted: String? { board.string(forType: .string) }

    private func pastedObjects() throws -> [[String: Any]] {
        let data = try XCTUnwrap(pasted?.data(using: .utf8))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    private func attributes(_ object: [String: Any]?) -> [String: Any] { object?["attributes"] as? [String: Any] ?? [:] }

    private func item(_ menu: NSMenu?, _ title: String) throws -> NSMenuItem {
        try XCTUnwrap(menu?.items.first { $0.title == title }, "no \(title) in \((menu?.items ?? []).map(\.title))")
    }

    private func share(_ id: TaskID) throws -> NSMenu {
        let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == id })
        return try XCTUnwrap(try item(main.list.contextMenuForTesting(row: row), "共享").submenu)
    }

    private func click(_ item: NSMenuItem) { _ = item.target?.perform(item.action, with: item) }

    func testPlainTextHasTheNotesTheChecklistAndTheDeadline() throws {
        let a = try store.create(title: "交报告", notes: "带附件", in: .anytime, after: nil)
        try store.addChecklist(to: a, titles: ["草稿"], after: nil)
        try store.setDeadline([a], LocalDay(year: 2026, month: 12, day: 25))
        main.show(.anytime)
        main.list.selectIDs([a])
        let before = store.revision
        main.handler.perform("edit.copy_text")
        XCTAssertEqual(pasted, "交报告\n带附件\n- [ ] 草稿\n截止日期：2026-12-25")
        XCTAssertEqual(store.revision, before, "copying writes nothing to the library")
        XCTAssertEqual(main.list.lastAnnouncement, "已拷贝")
        L10n.current = Localizer(languages: ["en"])
        main.handler.perform("edit.copy_text")
        XCTAssertEqual(pasted, "交报告\n带附件\n- [ ] 草稿\nDeadline: 2026-12-25")
    }

    func testJSONIsOneArrayInListOrder() throws {
        let a = try store.create(title: "a", notes: "", in: .someday, after: nil)
        let b = try store.create(title: "b", notes: "", in: .someday, after: a)
        let p = try store.createProject("装修", area: nil, when: .someday)
        main.show(.someday)
        main.list.selectIDs([p, b, a])
        let order = try main.list.selection.map { try store.task($0).title }
        XCTAssertEqual(Set(order), ["a", "b", "装修"])
        main.handler.perform("edit.copy_json")
        let objects = try pastedObjects()
        XCTAssertEqual(objects.map { attributes($0)["title"] as? String }, order)
        XCTAssertEqual(objects.map { $0["type"] as? String }, order.map { $0 == "装修" ? "project" : "to-do" })
        main.handler.perform("edit.copy_text")
        XCTAssertEqual(pasted, order.joined(separator: "\n\n"))
    }

    /// 正在卡片里打的字还没存：先存再拷贝。
    func testWhatIsBeingTypedInTheCardIsCopied() throws {
        let a = try store.create(title: "a", notes: "", in: .anytime, after: nil)
        main.show(.anytime)
        main.list.selectIDs([a])
        main.list.expandCard(a)
        main.list.updateDraftForApp(title: "改过的")
        main.handler.perform("edit.copy_text")
        XCTAssertEqual(pasted, "改过的")
    }

    /// 计划里的每一期各是一段，带它那一期的日子；链接仍然只有模板的一个。
    func testForecastRowsCopyTheirOwnDates() throws {
        let t = try store.create(title: "例会", notes: "", in: .anytime, after: nil)
        try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY;BYDAY=MO"))
        main.show(.upcoming)
        let rows = main.list.modelForApp.taskRows.map(\.id).filter { CoreTaskStore.forecastKey($0)?.0 == t }.prefix(2)
        XCTAssertEqual(rows.count, 2)
        main.list.selectIDs(Set(rows))
        main.handler.perform("edit.copy_json")
        XCTAssertEqual(try pastedObjects().map { attributes($0)["when"] as? String }, ["2026-12-21", "2026-12-28"])
    }

    func testTheEditMenuHasPlainTextJSONAndLinkForTheSelectionOrTheOpenProject() throws {
        let router = CommandRouter(dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                   context: { [main] in main!.focusContext },
                                   perform: { [main] in main!.handler.perform($0) }, typeTravel: { _ in })
        for (language, edit, copyAs, titles) in [("zh-Hans", "编辑", "拷贝为", ["纯文本", "JSON", "链接"]),
                                                 ("en", "Edit", "Copy As", ["Plain Text", "JSON", "Link"])] {
            let bar = CommandMenuBuilder(catalog: .shared, keymap: .standard, localizer: Localizer(languages: [language]))
                .buildMainMenu(appName: "Errand", router: router)
            XCTAssertEqual(try item(item(bar, edit).submenu, copyAs).submenu?.items.map(\.title), titles)
        }
        let bar = CommandMenuBuilder(catalog: .shared, keymap: .standard, localizer: Localizer(languages: ["zh-Hans"]))
            .buildMainMenu(appName: "Errand", router: router)
        let menu = try XCTUnwrap(item(item(bar, "编辑").submenu, "拷贝为").submenu)
        main.show(.inbox)
        XCTAssertEqual(menu.items.map(router.validateMenuItem), [false, false, false], "nothing selected")

        let p = try store.createProject("罗马度假")
        let h = try store.createHeading("准备", in: p)
        _ = try store.create(title: "订机票", notes: "", in: .heading(h), after: nil)
        main.show(.project(p))
        XCTAssertEqual(menu.items.map(router.validateMenuItem), [true, true, true], "the open project")
        router.performMenuCommand(try item(menu, "纯文本"))
        XCTAssertEqual(pasted, "罗马度假\n\n准备\n- [ ] 订机票")
        router.performMenuCommand(try item(menu, "JSON"))
        let project = try XCTUnwrap(pastedObjects().first)
        XCTAssertEqual(project["type"] as? String, "project")
        let items = try XCTUnwrap(attributes(project)["items"] as? [[String: Any]])
        XCTAssertEqual(items.map { $0["type"] as? String }, ["heading", "to-do"])
    }

    /// Things 3.26：「new icons for Copy commands in Share menus, plus a new Copy as JSON command」。
    /// 共享 › 拷贝和拷贝为纯文本是同一段文字，发给邮件、信息的也是。
    func testShareCopiesTheSameText() throws {
        let a = try store.create(title: "买面包", notes: "全麦", in: .anytime, after: nil)
        try store.setDeadline([a], LocalDay(year: 2026, month: 12, day: 25))
        main.show(.anytime)
        main.list.selectIDs([a])
        let menu = try share(a)
        XCTAssertEqual(menu.items.prefix(3).map(\.title), ["拷贝", "拷贝为 JSON", "拷贝链接"])
        XCTAssertTrue(menu.items.prefix(3).allSatisfy(\.isEnabled))
        click(menu.items[0])
        XCTAssertEqual(pasted, "买面包\n全麦\n截止日期：2026-12-25")
        XCTAssertEqual(main.list.shareText, pasted)
        click(menu.items[1])
        XCTAssertEqual(try pastedObjects().map { attributes($0)["title"] as? String }, ["买面包"])
    }
}
