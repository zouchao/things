// C3：CoreTaskStore 的组织与搜索入口——清单、标签、分组标题、关闭项目时的剩余子项、清空垃圾箱、
// 列表页的标签筛选与隐藏以后的项、继续搜索。业务规则在核心测试里，这里只验证类型转换和契约。

import XCTest
import DaybookStore
@testable import DaybookCoreStore

@MainActor
final class OrganizeStoreTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    func testChecklistCountsShowOnTheRowAndPasteIsOneUndoStep() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let t = try store.create(title: "打包", notes: "", in: .anytime, after: nil)
        let lines = try XCTUnwrap(CoreTaskStore.checklistLines(fromPaste: "- 衣服\n- 电脑\n- 护照", into: .notes))
        let before = store.revision
        try store.addChecklist(to: t, titles: lines, after: nil)
        XCTAssertEqual(store.revision, before + 1, "one command for the whole paste")
        let items = try store.checklist(of: t)
        XCTAssertEqual(items.map(\.title), ["衣服", "电脑", "护照"])
        try store.toggleChecklist(items[1].id)
        XCTAssertEqual(try store.query(.anytime).rows.first?.checklist, ChecklistProgress(done: 1, total: 3))
        XCTAssertNil(CoreTaskStore.checklistLines(fromPaste: "第一段\n第二段", into: .notes), "plain lines stay notes")
        try store.undo()
        try store.undo()
        XCTAssertTrue(try store.checklist(of: t).isEmpty)
    }

    func testTagsMixedStateAndListFilter() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let work = try store.createTag("工作")
        let mail = try store.createTag("邮件", parent: work)
        let p = try store.createProject("p")
        let a = try store.create(title: "A", notes: "", in: .project(p), after: nil)
        let b = try store.create(title: "B", notes: "", in: .project(p), after: nil)
        try store.editTags([a], add: [mail], remove: [])
        XCTAssertEqual(try store.tagStates([a, b]), [TagState(tagID: mail, isMixed: true)])
        XCTAssertEqual(try store.task(a).tagIDs, [mail])
        XCTAssertEqual(try store.tags().map(\.title), ["工作", "邮件"])
        XCTAssertEqual(try store.tags().last?.parentID, work)

        let page = try store.page(.project(p), filter: ListFilter(tag: work, hideLater: false))
        XCTAssertEqual(page.result.rows.map(\.id), [a], "parent filter includes child tags")
        XCTAssertEqual(page.tags, [mail], "filter bar lists the tags shown on this page")
        let all = try store.page(.tag(work), filter: ListFilter())
        XCTAssertEqual(all.result.rows.map(\.id), [a], "app-wide tag view")
        XCTAssertEqual(all.result.title, "工作")
    }

    func testClosingAProjectWithOpenChildrenNeedsAChoice() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("搬家")
        let a = try store.create(title: "装箱", notes: "", in: .project(p), after: nil)
        XCTAssertEqual(try store.openChildren([p]), 1)
        try store.close([p], .completed, remaining: .cancelAll)
        XCTAssertEqual(try store.task(a).status, .canceled)
        XCTAssertEqual(try store.task(p).status, .completed)
        XCTAssertEqual(store.history.undoCommandID, "todo.complete")
        try store.undo()
        XCTAssertEqual(try store.task(a).status, .open)
    }

    func testHeadingsReorderArchiveRestoreAndConvert() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("p")
        let h1 = try store.createHeading("一", in: p)
        let h2 = try store.createHeading("二", in: p)
        _ = try store.create(title: "t", notes: "", in: .heading(h1), after: nil)
        try store.moveHeading(h1, after: h2, before: nil)
        XCTAssertEqual(try store.headings(in: p).map(\.title), ["二", "一"])
        try store.renameHeading(h2, to: "贰")
        try store.archiveHeading(h1, remaining: .completeAll)
        XCTAssertEqual(try store.headings(in: p).map(\.isArchived), [false, true])
        XCTAssertEqual(try store.headings(in: p).last?.total, 1)
        try store.restoreHeading(h1)
        let converted = try store.convertHeading(h1)
        XCTAssertTrue(try store.task(converted).isProject)
        XCTAssertEqual(try store.headings(in: p).map(\.title), ["贰"])
    }

    func testEmptyTrashReportsCountsThenDeletesForGood() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: "A", notes: "", in: .anytime, after: nil)
        try store.delete([a])
        XCTAssertEqual(try store.emptyTrashPreview().items, 1)
        try store.emptyTrash()
        XCTAssertTrue(try store.query(.trash).rows.isEmpty)
        XCTAssertThrowsError(try store.task(a))
    }

    func testHideLaterIsAGlobalPreferenceAndCountsLaterItems() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("p")
        let now = try store.create(title: "now", notes: "", in: .project(p), after: nil)
        let later = try store.create(title: "later", notes: "", in: .project(p), after: nil)
        try store.setWhen([later], .someday)
        XCTAssertFalse(try store.hideLater())
        try store.setHideLater(true)
        XCTAssertTrue(try store.hideLater())
        let page = try store.page(.project(p), filter: ListFilter(tag: nil, hideLater: true))
        XCTAssertEqual(page.result.rows.map(\.id), [now])
        XCTAssertEqual(page.hiddenLater, 1)
    }

    func testFullSearchCoversTagsAndLogbookWithHighlights() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        try store.setLogMode(.immediate)
        let t = try store.create(title: "Straße fahren", notes: "", in: .anytime, after: nil)
        try store.setStatus([t], .completed)
        let hits = try store.fullSearch("strasse")
        XCTAssertEqual(hits.map(\.id), [t])
        XCTAssertTrue(hits[0].isLogged)
        XCTAssertEqual(hits[0].titleRanges, [NSRange(location: 0, length: 6)])
        let quick = try store.search("next")
        XCTAssertTrue(quick.isEmpty)
        let p = try store.createProject("p")
        _ = try store.createHeading("Next Action", in: p)
        _ = try store.createTag("next")
        XCTAssertEqual(try store.search("next").map(\.kind), ["heading", "tag"])
        XCTAssertEqual(try store.search("next").first?.projectID, p)
    }
}
