// N44：N41 留下的两条 —— Show Items 传多项开特殊列表，Open List 的 Filter by Tags 传几个标签都带上。
// Things 文章 9596775：Show Items「If you pass multiple items, they will be shown together in a special
// list.」；Open List 的 Filter by Tags「The tags the list should be filtered by.」（复数）。

import ErrandCoreStore
import ErrandIntents
import ErrandStore
import XCTest

@MainActor
final class SpecialListIntentTests: IntentTestCase {
    private func item(_ id: String) throws -> ErrandItem { try library.item(id) }
    private var library: IntentLibrary { runtime.library }

    func testShowItemsWithSeveralItemsOpensTheSpecialList() async throws {
        let a = try todo("买牛奶")
        let project = try store.createProject("搬家", area: nil, when: .anytime)
        let b = try todo("订车", list: project)
        let intent = ShowItemsIntent()
        intent.items = [try item(b), try item(a)]
        _ = try await intent.perform()
        XCTAssertEqual(presenter.specialLists, [[b, a]], "the given order, mixed kinds")
        XCTAssertTrue(presenter.revealed.isEmpty, "not just the first one")
    }

    func testShowItemsWithOneItemStillRevealsItInItsList() async throws {
        let a = try todo("买牛奶")
        let intent = ShowItemsIntent()
        intent.items = [try item(a)]
        _ = try await intent.perform()
        XCTAssertEqual(presenter.revealed, [a])
        XCTAssertTrue(presenter.specialLists.isEmpty)
    }

    func testShowItemsWithNoItemsStillFails() async throws {
        let intent = ShowItemsIntent()
        intent.items = []
        do {
            _ = try await intent.perform()
            XCTFail("expected needs_items")
        } catch let failure as IntentFailure {
            XCTAssertEqual(failure.code, "needs_items")
        }
        XCTAssertTrue(presenter.specialLists.isEmpty)
        XCTAssertTrue(presenter.revealed.isEmpty)
    }

    /// 分组标题、领域在 Errand 里不是行（它们是分组标题和侧边栏的列表）：特殊列表只列它能列的那几项。
    /// 这是 Errand 自己的取舍，Things 没说（见报告）。
    func testHeadingsAndAreasAreLeftOutOfTheSpecialList() async throws {
        let project = try store.createProject("搬家", area: nil, when: .anytime)
        let area = try store.createArea("家庭")
        let heading = try store.createHeading("出发前", in: project)
        let a = try todo("订车", list: project)
        let intent = ShowItemsIntent()
        intent.items = [try item(area), try item(heading), try item(a)]
        _ = try await intent.perform()
        let ids = try XCTUnwrap(presenter.specialLists.first)
        XCTAssertEqual(try rows(.items(ids)).map(\.title), ["订车"])
    }

    /// N43 的 Find Items（带排序）接 N44 的 Show Items：特殊列表照 Find 给的顺序列，不按库里的顺序重排。
    /// 两件事在核心里互不影响：find_items 只算 ID 列表，PageKey::Items 只按给定顺序取行。
    func testFindItemsSortedThenShowItemsKeepsThatOrder() async throws {
        try todo("买牛奶")
        try todo("订机票")
        try todo("回邮件")
        let find = FindItemsIntent()
        find.sortBy = .title
        let found = try value(await find.perform())
        XCTAssertEqual(found.map(\.title), ["买牛奶", "回邮件", "订机票"], "N43 的按标题排序")

        let show = ShowItemsIntent()
        show.items = found
        _ = try await show.perform()
        let ids = try XCTUnwrap(presenter.specialLists.first)
        XCTAssertEqual(ids, found.map(\.id))
        XCTAssertEqual(try rows(.items(ids)).map(\.title), ["买牛奶", "回邮件", "订机票"])
    }

    func testOpenListPassesEveryTagItWasGiven() async throws {
        let work = try store.createTag("工作")
        let urgent = try store.createTag("紧急")
        let intent = OpenListIntent()
        intent.list = ErrandList(id: "today", title: "今天")
        intent.filterTags = ["工作", "紧急"]
        _ = try await intent.perform()
        XCTAssertEqual(presenter.lists.count, 1)
        XCTAssertEqual(presenter.lists[0].0, .today)
        XCTAssertEqual(presenter.lists[0].1, [work, urgent], "both tags, in the order given")
    }

    func testOpenListWithOneTagAndWithNoneIsUnchanged() async throws {
        let work = try store.createTag("工作")
        let one = OpenListIntent()
        one.list = ErrandList(id: "today", title: "今天")
        one.filterTags = ["工作"]
        _ = try await one.perform()
        XCTAssertEqual(presenter.lists[0].1, [work])

        let none = OpenListIntent()
        none.list = ErrandList(id: "today", title: "今天")
        _ = try await none.perform()
        XCTAssertEqual(presenter.lists[1].1, [])
    }

    func testOpenListWithAnUnknownTagStillFailsAndShowsNothing() async throws {
        let intent = OpenListIntent()
        intent.list = ErrandList(id: "today", title: "今天")
        intent.filterTags = ["工作", "不存在的标签"]
        do {
            _ = try await intent.perform()
            XCTFail("expected an unknown-tag error")
        } catch let failure as IntentFailure {
            XCTAssertEqual(failure.code, "unknown_tag")
            XCTAssertTrue(presenter.lists.isEmpty, "nothing is shown when a tag cannot be resolved")
        }
    }
}