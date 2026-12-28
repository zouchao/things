// N44：Show Items 传多项时的特殊列表（Things 文章 9596775：「If you pass multiple items, they will be
// shown together in a special list.」）。站点 282 页和发布说明只有这一句，没有图、没有名字、没说能不能
// 编辑，所以页面是 Errand 自己的：照只读的标签页（N32）——大标题 + ···、标签筛选条、平铺的行。
// 这里测数据源和列表控制器：成员就是给的那几项、按给定顺序、混 kinds、空集合、只读、标签交集筛选。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandPlatform
import ErrandStore
import XCTest
@testable import ErrandList

@MainActor
final class SpecialListTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 28)

    private func controller(_ store: CoreTaskStore, _ view: ViewID) -> TaskListController {
        let c = TaskListController(store: store, view: view)
        c.view.frame = NSRect(x: 0, y: 0, width: 480, height: 600)
        c.tableForTesting.layoutSubtreeIfNeeded()
        return c
    }

    private func titles(_ c: TaskListController) -> [String] {
        c.modelForTesting.taskRows.map(\.title)
    }

    func testTheViewKeyRoundTrips() {
        let view = ViewID.items(["a", "b", "c"])
        XCTAssertEqual(view.description, "items:a,b,c")
        XCTAssertEqual(ViewID(key: "items:a,b,c"), view)
        XCTAssertNil(ViewID(key: "items:"), "an empty set is not a list")
        XCTAssertEqual(ViewID.items(["a"]).description, "items:a")
    }

    func testThePageListsExactlyTheGivenItemsInTheGivenOrder() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "甲", notes: "", in: .inbox, after: nil)
        let b = try store.create(title: "乙", notes: "", in: .anytime, after: nil)
        let c = try store.create(title: "丙", notes: "", in: .someday, after: nil)
        let list = controller(store, .items([c, a, b]))
        XCTAssertEqual(titles(list), ["丙", "甲", "乙"], "the caller's order, not list order")
        XCTAssertEqual(list.modelForTesting.rows.filter { $0.kind == .header }.count, 0, "one flat group")
    }

    func testMixedKindsShareThePageAndKeepTheirRowLook() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let project = try store.createProject("罗马度假")
        let todo = try store.create(title: "订机票", notes: "靠窗", in: .project(project), after: nil)
        let note = try store.create(title: "打包清单", notes: "", in: .anytime, after: nil)
        try store.convertToNote([note])
        let list = controller(store, .items([project, todo, note]))
        XCTAssertEqual(titles(list), ["罗马度假", "订机票", "打包清单"])
        let rows = list.modelForTesting.taskRows
        XCTAssertNotNil(rows[0].projectProgress, "the project keeps its pie")
        XCTAssertFalse(rows[1].isNote)
        XCTAssertTrue(rows[2].isNote, "the note keeps its page glyph, no checkbox")
        XCTAssertEqual(rows[1].containerTitle, "罗马度假", "the owner shows under the row, like the tag page")
        XCTAssertEqual(rows[1].notes, "靠窗", "notes preview follows the same rules as every list")
    }

    func testAnEmptySetIsAnEmptyReadOnlyPage() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        _ = try store.create(title: "甲", notes: "", in: .inbox, after: nil)
        let list = controller(store, .items([]))
        XCTAssertTrue(titles(list).isEmpty)
        XCTAssertTrue(list.header.tags.isEmpty)
    }

    func testTheSpecialListIsReadOnlyLikeTheTagPage() {
        let view = ViewID.items(["a"])
        XCTAssertFalse(view.allowsCreate, "no new to-do in a set someone else picked")
        XCTAssertFalse(view.allowsManualOrder, "the order is the caller's")
        XCTAssertFalse(view.hasLaterItems)
        XCTAssertEqual(view.allowsCreate, ViewID.tag("t").allowsCreate)
        XCTAssertEqual(view.allowsManualOrder, ViewID.tag("t").allowsManualOrder)
    }

    /// 只读说的是「不能新建、不能排序」，卡片照常能开、能改——和标签页一样。
    func testTheCardStillOpensAndEditsLikeOnTheTagPage() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let tag = try store.createTag("甲标签")
        let a = try store.create(title: "甲", notes: "原来的备注", in: .inbox, after: nil)
        try store.editTags([a], add: [tag], remove: [])
        for view in [ViewID.items([a]), .tag(tag)] {
            let list = controller(store, view)
            list.expandCard(a)
            XCTAssertEqual(list.modelForTesting.expandedID, a, "\(view)")
        }
        let list = controller(store, .items([a]))
        try store.edit(a, title: "改过的", notes: nil)
        XCTAssertEqual(list.modelForTesting.taskRows.map(\.title), ["改过的"])
        try store.setStatus([a], .completed)
        XCTAssertEqual(list.modelForTesting.taskRows.first?.status, .completed)
    }

    func testTheTitleIsErrandsOwnName() {
        let zh = RowFormat.listTitle(.items(["a"]), today: d, in: Localizer(languages: ["zh-Hans"]))
        let en = RowFormat.listTitle(.items(["a"]), today: d, in: Localizer(languages: ["en"]))
        XCTAssertEqual(zh, "显示的项")
        XCTAssertEqual(en, "Shown Items")
    }

    func testTheTagBarFiltersTheSetByAllTheTags() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.createTag("甲")
        let b = try store.createTag("乙")
        let both = try store.create(title: "都有", notes: "", in: .inbox, after: nil)
        let one = try store.create(title: "只有甲", notes: "", in: .inbox, after: nil)
        try store.editTags([both, one], add: [a], remove: [])
        try store.editTags([both], add: [b], remove: [])
        let list = controller(store, .items([both, one]))
        XCTAssertEqual(list.header.tags.map(\.title), ["甲", "乙"])
        list.setTagFilters([a, b])
        XCTAssertEqual(titles(list), ["都有"])
        XCTAssertEqual(list.header.selectedTags, [a, b])
        list.setTagFilters([])
        XCTAssertEqual(titles(list), ["都有", "只有甲"])
    }

    func testTrashedAndCompletedMembersStillShow() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "甲", notes: "", in: .inbox, after: nil)
        let b = try store.create(title: "乙", notes: "", in: .inbox, after: nil)
        try store.setStatus([b], .completed)
        try store.delete([a])
        let list = controller(store, .items([a, b]))
        XCTAssertEqual(titles(list), ["甲", "乙"], "an explicit set is not a membership query")
    }

    func testRenamingATagRefreshesTheBarWithoutAnExplicitReload() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let tag = try store.createTag("甲")
        let a = try store.create(title: "甲项", notes: "", in: .inbox, after: nil)
        try store.editTags([a], add: [tag], remove: [])
        let list = controller(store, .items([a]))
        XCTAssertEqual(list.header.tags.map(\.title), ["甲"])
        try store.renameTag(tag, to: "乙")
        XCTAssertEqual(list.header.tags.map(\.title), ["乙"], "renaming a tag bumps its items, so the page reloads")
    }

    func testCreatingInTheSpecialListIsRefused() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        for make in [{ try store.create(title: "新的", notes: "", in: .items(["a"]), after: nil) },
                     { try store.createNote(title: "新的", notes: "", in: .items(["a"]), after: nil) }] {
            XCTAssertThrowsError(try make()) { error in
                XCTAssertTrue("\(error)".contains("cannot create in"), "\(error)")
            }
        }
    }

    func testTheStoreQueriesTheSpecialListLikeAnyOtherPage() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "甲", notes: "", in: .inbox, after: nil)
        let b = try store.create(title: "乙", notes: "", in: .anytime, after: nil)
        XCTAssertEqual(try store.query(.items([b, a])).rows.map(\.title), ["乙", "甲"])
    }

    func testALinkWithSeveralIdsOpensTheSpecialListAndOneIdStillReveals() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "甲", notes: "", in: .inbox, after: nil)
        let b = try store.create(title: "乙", notes: "", in: .anytime, after: nil)
        let outcome = try store.openURL("errand://show?ids=\(a),\(b)")
        XCTAssertEqual(outcome, .showView(.items([a, b])))
        XCTAssertEqual(try store.openURL("errand://show?id=\(a)"), .showItem(a))
        XCTAssertEqual(DeepLink.show(.items([a, b])).absoluteString, "errand://show?ids=\(a),\(b)")
    }
}