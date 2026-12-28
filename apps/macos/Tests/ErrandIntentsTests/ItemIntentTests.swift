// N41：Find / Get / Get Selected / Edit / Duplicate / Delete / Open List / Show Items / Run URL 的 perform()。

import ErrandCoreStore
import ErrandIntents
import ErrandStore
import XCTest

@MainActor
final class ItemIntentTests: IntentTestCase {
    func testFindItemsByTypeTitleAndTag() async throws {
        let project = try store.createProject("搬家", area: nil, when: .anytime)
        try todo("订车", list: project, newTags: ["工作"])
        try todo("订机票", newTags: ["旅行"])
        try todo("买牛奶")

        let byTitle = FindItemsIntent()
        byTitle.itemTitle = "订"
        let found = try value(await byTitle.perform())
        XCTAssertEqual(Set(found.map(\.title)), ["订车", "订机票"])

        let byTag = FindItemsIntent()
        byTag.tag = "工作"
        let tagged = try value(await byTag.perform())
        XCTAssertEqual(tagged.map(\.title), ["订车"])

        let projects = FindItemsIntent()
        projects.kind = .project
        let onlyProjects = try value(await projects.perform())
        XCTAssertEqual(onlyProjects.map(\.title), ["搬家"])
    }

    func testFindItemsLimitAndStatus() async throws {
        for i in 1...5 { try todo("任务 \(i)") }
        let limited = FindItemsIntent()
        limited.limit = 2
        let two = try value(await limited.perform())
        XCTAssertEqual(two.count, 2)

        let all = try todo("做完的")
        try store.setStatus([all], .completed)
        let open = FindItemsIntent()
        open.status = .open
        let opened = try value(await open.perform())
        XCTAssertFalse(opened.contains { $0.title == "做完的" })
        let done = FindItemsIntent()
        done.status = .completed
        let closed = try value(await done.perform())
        XCTAssertEqual(closed.map(\.title), ["做完的"])
    }

    func testFindItemsByParentAndInbox() async throws {
        let project = try store.createProject("搬家", area: nil, when: .anytime)
        try todo("订车", list: project)
        try todo("买牛奶")
        let inProject = FindItemsIntent()
        inProject.parentID = project
        let children = try value(await inProject.perform())
        XCTAssertEqual(children.map(\.title), ["订车"])

        let inbox = FindItemsIntent()
        inbox.isInbox = true
        let loose = try value(await inbox.perform())
        XCTAssertEqual(loose.map(\.title), ["买牛奶"])
    }

    func testGetSelectedItemsReadsTheActiveWindow() async throws {
        let a = try todo("甲")
        let b = try todo("乙")
        try todo("丙")
        presenter.selection = [a, b]
        let items = try value(await GetSelectedItemsIntent().perform())
        XCTAssertEqual(items.map(\.title), ["甲", "乙"])
    }

    func testGetItemsRefreshesAndFiltersByType() async throws {
        let id = try todo("旧名字")
        try store.edit(id, title: "新名字", notes: nil)
        let intent = GetItemsIntent()
        intent.items = [ErrandItem(id: id, title: "旧名字", kind: .todo)]
        let items = try value(await intent.perform())
        XCTAssertEqual(items.map(\.title), ["新名字"])

        intent.kind = .project
        let none = try value(await intent.perform())
        XCTAssertTrue(none.isEmpty)
    }

    func testEditTitleNotesAndStatus() async throws {
        let id = try todo("订车", notes: "周六")
        let item = ErrandItem(id: id, title: "订车", kind: .todo)

        let setTitle = EditItemsIntent()
        setTitle.items = [item]; setTitle.detail = .title; setTitle.operation = .set; setTitle.value = "订货车"
        let retitled = try value(await setTitle.perform())
        XCTAssertEqual(retitled.map(\.title), ["订货车"])

        let appendNotes = EditItemsIntent()
        appendNotes.items = [item]; appendNotes.detail = .notes; appendNotes.operation = .append; appendNotes.value = "上午"
        let noted = try value(await appendNotes.perform())
        XCTAssertEqual(noted.map(\.notes), ["周六上午"])

        let complete = EditItemsIntent()
        complete.items = [item]; complete.detail = .status; complete.operation = .set; complete.value = "completed"
        let closed = try value(await complete.perform())
        XCTAssertEqual(closed.map(\.status), [.completed])
    }

    func testEditTagsAddRemoveAndRemoveAll() async throws {
        let id = try todo("订车", newTags: ["工作", "旅行"])
        let item = ErrandItem(id: id, title: "订车", kind: .todo)

        let add = EditItemsIntent()
        add.items = [item]; add.detail = .tags; add.operation = .add; add.value = "急"
        let added = try value(await add.perform())
        XCTAssertEqual(Set(added[0].tags), ["工作", "旅行", "急"])

        let remove = EditItemsIntent()
        remove.items = [item]; remove.detail = .tags; remove.operation = .remove; remove.value = "旅行"
        let removed = try value(await remove.perform())
        XCTAssertEqual(Set(removed[0].tags), ["工作", "急"])

        let clear = EditItemsIntent()
        clear.items = [item]; clear.detail = .tags; clear.operation = .removeAll
        let cleared = try value(await clear.perform())
        XCTAssertEqual(cleared[0].tags, [])
    }

    func testEditDatesAcceptsNaturalLanguage() async throws {
        let id = try todo("订车")
        let item = ErrandItem(id: id, title: "订车", kind: .todo)

        let start = EditItemsIntent()
        start.items = [item]; start.detail = .start; start.operation = .set; start.value = "tomorrow"
        let moved = try value(await start.perform())
        XCTAssertEqual(moved[0].start, .onDate)
        XCTAssertEqual(try store.task(id).when, .on(day.adding(days: 1), evening: false))

        let deadline = EditItemsIntent()
        deadline.items = [item]; deadline.detail = .deadline; deadline.operation = .set; deadline.value = "2027-01-05"
        _ = try value(await deadline.perform())
        XCTAssertEqual(try store.task(id).deadline, LocalDay(year: 2027, month: 1, day: 5))

        let clear = EditItemsIntent()
        clear.items = [item]; clear.detail = .deadline; clear.operation = .set; clear.value = ""
        _ = try value(await clear.perform())
        XCTAssertNil(try store.task(id).deadline)
    }

    func testEditParentMovesTheItem() async throws {
        let project = try store.createProject("搬家", area: nil, when: .anytime)
        let id = try todo("订车")
        let intent = EditItemsIntent()
        intent.items = [ErrandItem(id: id, title: "订车", kind: .todo)]
        intent.detail = .parent; intent.operation = .set; intent.value = "project:\(project)"
        _ = try value(await intent.perform())
        XCTAssertEqual(try store.task(id).container, .project(project))
    }

    func testEditChecklistPrependPutsTheNewRowsFirst() async throws {
        let id = try todo("订车")
        try store.addChecklist(to: id, titles: ["报价", "合同"], after: nil)
        let intent = EditItemsIntent()
        intent.items = [ErrandItem(id: id, title: "订车", kind: .todo)]
        intent.detail = .checklist; intent.operation = .prepend; intent.value = "打电话\n问价"
        _ = try value(await intent.perform())
        XCTAssertEqual(try store.checklist(of: id).map(\.title), ["打电话", "问价", "报价", "合同"])
    }

    func testEditChecklistSetReplacesTheRows() async throws {
        let id = try todo("订车")
        try store.addChecklist(to: id, titles: ["报价"], after: nil)
        let intent = EditItemsIntent()
        intent.items = [ErrandItem(id: id, title: "订车", kind: .todo)]
        intent.detail = .checklist; intent.operation = .set; intent.value = "- [x] 已问价\n- [ ] 定下来"
        _ = try value(await intent.perform())
        let rows = try store.checklist(of: id)
        XCTAssertEqual(rows.map(\.title), ["已问价", "定下来"])
        XCTAssertEqual(rows.map(\.isDone), [true, false])
    }

    func testFindSurvivesAProjectInTheTrash() async throws {
        let project = try store.createProject("搬家", area: nil, when: .anytime)
        try todo("订车", list: project)
        try todo("买牛奶")
        try store.delete([project])
        let found = try value(await FindItemsIntent().perform())
        XCTAssertTrue(found.contains { $0.title == "买牛奶" }, "别的项目进了垃圾箱，查找不该整个失败")
    }

    func testDuplicateReturnsTheCopiesAndUndoesInOneStep() async throws {
        let a = try todo("甲")
        let b = try todo("乙")
        let intent = DuplicateItemsIntent()
        intent.items = [ErrandItem(id: a, title: "甲", kind: .todo), ErrandItem(id: b, title: "乙", kind: .todo)]
        let copies = try value(await intent.perform())
        XCTAssertEqual(copies.count, 2)
        XCTAssertEqual(Set(copies.map(\.title)), ["甲", "乙"])
        XCTAssertFalse(copies.contains { $0.id == a || $0.id == b })
        XCTAssertEqual(store.history.undoCommandID, "todo.duplicate")
        try store.undo()
        XCTAssertEqual(try rows(.inbox).count, 2)
    }

    func testDeleteMovesToTheTrash() async throws {
        let id = try todo("订车")
        let intent = DeleteItemsIntent()
        intent.items = [ErrandItem(id: id, title: "订车", kind: .todo)]
        _ = try await intent.perform()
        XCTAssertEqual(try rows(.trash).map(\.title), ["订车"])
        XCTAssertTrue(try rows(.inbox).isEmpty)
    }

    func testDeleteImmediatelyIsNotAvailableYet() async throws {
        let id = try todo("订车")
        let intent = DeleteItemsIntent()
        intent.items = [ErrandItem(id: id, title: "订车", kind: .todo)]
        intent.deleteImmediately = true
        do {
            _ = try await intent.perform()
            XCTFail("permanent delete should report that Errand cannot do it")
        } catch let error as IntentFailure {
            XCTAssertEqual(error.code, "no_permanent_delete")
        }
        XCTAssertEqual(try rows(.inbox).map(\.title), ["订车"], "报错时不应该动数据")
    }

    func testOpenListShowsTheListAndFiltersByTag() async throws {
        let project = try store.createProject("搬家", area: nil, when: .anytime)
        try todo("订车", list: project, newTags: ["工作"])
        let intent = OpenListIntent()
        intent.list = ErrandList(id: "project:\(project)", title: "搬家")
        intent.filterTags = ["工作"]
        _ = try await intent.perform()
        XCTAssertEqual(presenter.lists.count, 1)
        XCTAssertEqual(presenter.lists[0].0, .project(project))
        XCTAssertEqual(presenter.lists[0].1, [try XCTUnwrap(store.tags().first { $0.title == "工作" }?.id)])
    }

    func testOpenListAcceptsABuiltInName() async throws {
        let intent = OpenListIntent()
        intent.list = ErrandList(id: "today", title: "Today")
        _ = try await intent.perform()
        XCTAssertEqual(presenter.lists.map(\.0), [.today])
    }

    func testShowItemsRevealsTheItem() async throws {
        let id = try todo("订车")
        let intent = ShowItemsIntent()
        intent.items = [ErrandItem(id: id, title: "订车", kind: .todo)]
        _ = try await intent.perform()
        XCTAssertEqual(presenter.revealed, [id])
    }

    func testRunURLAddsInTheBackground() async throws {
        try store.setExternalAddAllowed(true)
        let intent = RunErrandURLIntent()
        intent.url = "errand://add?title=%E4%B9%B0%E7%89%9B%E5%A5%B6&when=today"
        _ = try await intent.perform()
        XCTAssertEqual(try rows(.today).map(\.title), ["买牛奶"])
        XCTAssertTrue(presenter.lists.isEmpty, "Run URL 不显示窗口")
        XCTAssertTrue(presenter.revealed.isEmpty)
    }

    func testActionsThatNeedAWindowFailWithoutOne() async throws {
        runtime.presenter = nil
        let intent = OpenListIntent()
        intent.list = ErrandList(id: "today", title: "Today")
        do {
            _ = try await intent.perform()
            XCTFail("no presenter should fail")
        } catch let error as IntentFailure {
            XCTAssertEqual(error.code, "no_window")
        }
    }
}
