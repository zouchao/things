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

    // MARK: N43：Sort by、日期区间、All Matching Tags、Evening、ID

    func testFindItemsSortsByEachOfTheEightMethods() async throws {
        let c = try todo("丙")
        let a = try todo("甲")
        let b = try todo("乙")
        try store.setCreationDate([c], to: date(day, hour: 3))
        try store.setCreationDate([a], to: date(day, hour: 1))
        try store.setCreationDate([b], to: date(day, hour: 2))
        try store.setWhen([c], .on(day.adding(days: 7), evening: false))
        try store.setWhen([a], .on(day.adding(days: 2), evening: false))
        try store.setReminder([c], time: "08:00")
        try store.setReminder([a], time: "22:00")
        try store.setDeadline([c], day.adding(days: 13))
        try store.setDeadline([b], day.adding(days: 6))
        try store.setStatus([b], .completed)
        try store.setCompletionDate([b], to: date(day, hour: 2))

        func titles(_ sort: ErrandFindSort) async throws -> [String] {
            let intent = FindItemsIntent()
            intent.sortBy = sort
            return try value(await intent.perform()).map(\.title)
        }
        // 中文按码位：丙 U+4E19 < 乙 U+4E59 < 甲 U+7532。
        let byTitle = try await titles(.title)
        XCTAssertEqual(byTitle, ["丙", "乙", "甲"])
        let byStart = try await titles(.start)
        XCTAssertEqual(byStart, ["甲", "丙", "乙"], "没有开始日的在最后")
        let byReminder = try await titles(.reminder)
        XCTAssertEqual(byReminder, ["甲", "丙", "乙"])
        let byDeadline = try await titles(.deadline)
        XCTAssertEqual(byDeadline, ["乙", "丙", "甲"])
        let byCompletion = try await titles(.completion)
        XCTAssertEqual(byCompletion, ["乙", "丙", "甲"])
        let byCreation = try await titles(.creation)
        XCTAssertEqual(byCreation, ["甲", "乙", "丙"])
        let lastModified = try await titles(.modification).last
        XCTAssertEqual(lastModified, "乙")
        let randomOrder = try await titles(.random).sorted()
        XCTAssertEqual(randomOrder, ["丙", "乙", "甲"])
        // 不指定排序：库里的手动顺序（新建顺序）。
        let unsorted = try value(await FindItemsIntent().perform()).map(\.title)
        XCTAssertEqual(unsorted, ["丙", "甲", "乙"])
    }

    func testFindItemsFiltersByCreationModificationAndCompletionRanges() async throws {
        let a = try todo("甲")
        let b = try todo("乙")
        try store.setCreationDate([a], to: date(day, hour: 1))
        try store.setCreationDate([b], to: date(day, hour: 3))
        try store.setStatus([a], .completed)
        try store.setCompletionDate([a], to: date(day, hour: 5))

        let created = FindItemsIntent()
        created.creationFrom = date(day, hour: 2)
        let createdAfter = try value(await created.perform()).map(\.title)
        XCTAssertEqual(createdAfter, ["乙"])
        let beforeIntent = FindItemsIntent()
        beforeIntent.creationTo = date(day, hour: 2)
        let createdBefore = try value(await beforeIntent.perform()).map(\.title)
        XCTAssertEqual(createdBefore, ["甲"])
        let window = FindItemsIntent()
        window.creationFrom = date(day, hour: 1)
        window.creationTo = date(day, hour: 1)
        let createdAt = try value(await window.perform()).map(\.title)
        XCTAssertEqual(createdAt, ["甲"], "两端相同就是等于这一刻")

        let modified = FindItemsIntent()
        modified.modificationFrom = Date().addingTimeInterval(3600)
        let modifiedLater = try value(await modified.perform()).isEmpty
        XCTAssertTrue(modifiedLater)

        let done = FindItemsIntent()
        done.completionFrom = date(day, hour: 4)
        done.completionTo = date(day, hour: 6)
        let completedIn = try value(await done.perform()).map(\.title)
        XCTAssertEqual(completedIn, ["甲"])
        let notDone = FindItemsIntent()
        notDone.completionTo = date(day, hour: 4)
        let completedBefore = try value(await notDone.perform()).isEmpty
        XCTAssertTrue(completedBefore, "未关闭的项没有完成时间")
    }

    func testFindItemsFiltersByReminderRange() async throws {
        let early = try todo("早上")
        let late = try todo("晚上")
        try todo("没有提醒")
        try store.setWhen([early, late], .on(day, evening: false))
        try store.setReminder([early], time: "09:00")
        try store.setReminder([late], time: "20:30")
        let after = FindItemsIntent()
        after.reminderFrom = date(day, hour: 12)
        let remindedAfter = try value(await after.perform()).map(\.title)
        XCTAssertEqual(remindedAfter, ["晚上"])
        let before = FindItemsIntent()
        before.reminderTo = date(day, hour: 12)
        let remindedBefore = try value(await before.perform()).map(\.title)
        XCTAssertEqual(remindedBefore, ["早上"])
    }

    func testFindItemsAllMatchingTagsIncludesInheritedOnes() async throws {
        let area = try store.createArea("公司")
        let work = try store.createTag("工作")
        try store.editTags([area], add: [work], remove: [])
        let project = try store.createProject("项目", area: area, when: .anytime)
        let child = try todo("子任务", list: project)
        let direct = try todo("直接打的", newTags: ["工作"])

        let plain = FindItemsIntent()
        plain.tag = "工作"
        let directTagged = Set(try value(await plain.perform()).map(\.id))
        XCTAssertEqual(directTagged, [direct, area])
        let all = FindItemsIntent()
        all.allMatchingTags = "工作"
        let allTagged = Set(try value(await all.perform()).map(\.id))
        XCTAssertEqual(allTagged, [direct, area, project, child])
        // Item 上也读得到含继承的那一份。
        let found = try value(await all.perform())
        let item = try XCTUnwrap(found.first { $0.id == child })
        XCTAssertEqual(item.tags, [])
        XCTAssertEqual(item.allMatchingTags, ["工作"])
    }

    func testFindItemsEveningMeansThisEveningAndIDPicksOne() async throws {
        let tonight = try todo("今晚")
        let tomorrow = try todo("明晚")
        try todo("平常")
        try store.setWhen([tonight, tomorrow], .on(day, evening: true))
        _ = try store.redate([tomorrow], .step(days: 1))
        let evening = FindItemsIntent()
        evening.evening = true
        let tonightOnly = try value(await evening.perform()).map(\.title)
        XCTAssertEqual(tonightOnly, ["今晚"])
        let notEvening = FindItemsIntent()
        notEvening.evening = false
        let notTonight = try value(await notEvening.perform()).map(\.title)
        XCTAssertEqual(notTonight, ["明晚", "平常"])

        let byID = FindItemsIntent()
        byID.id = tonight
        let byIDOnly = try value(await byID.perform()).map(\.id)
        XCTAssertEqual(byIDOnly, [tonight])
    }

    func testEditCompletionAndCreationDate() async throws {
        let id = try todo("报告")
        try store.setStatus([id], .completed)
        let completion = EditItemsIntent()
        completion.items = [ErrandItem(id: id, title: "报告", kind: .todo)]
        completion.detail = .completionDate
        completion.operation = .set
        completion.value = "2026-12-01 15:30"
        let edited = try value(await completion.perform())
        XCTAssertEqual(edited.first?.completionDate, date(LocalDay(year: 2026, month: 12, day: 1), hour: 15, minute: 30))
        XCTAssertEqual(try store.task(id).closedDay, LocalDay(year: 2026, month: 12, day: 1))
        XCTAssertEqual(store.history.undoCommandID, "todo.set_completion_date")

        let creation = EditItemsIntent()
        creation.items = [ErrandItem(id: id, title: "报告", kind: .todo)]
        creation.detail = .creationDate
        creation.operation = .set
        creation.value = "2026-11-20 08:00"
        let made = try value(await creation.perform())
        XCTAssertEqual(made.first?.creationDate, date(LocalDay(year: 2026, month: 11, day: 20), hour: 8))
        XCTAssertEqual(store.history.undoCommandID, "todo.set_creation_date")
    }

    func testEditCompletionDateOnAnOpenItemFailsWithoutChangingAnything() async throws {
        let id = try todo("还没做")
        let intent = EditItemsIntent()
        intent.items = [ErrandItem(id: id, title: "还没做", kind: .todo)]
        intent.detail = .completionDate
        intent.operation = .set
        intent.value = "2026-12-01"
        do {
            _ = try await intent.perform()
            XCTFail("未关闭的项不能改完成时间")
        } catch {
            XCTAssertEqual(try store.task(id).status, .open)
        }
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

    func testDeleteImmediatelyRemovesTheItemsForGoodInOneUndoStep() async throws {
        let project = try store.createProject("搬家", area: nil, when: .anytime)
        let heading = try store.createHeading("打包", in: project)
        let box = try todo("订纸箱", list: heading)
        let car = try todo("订车")
        let intent = DeleteItemsIntent()
        intent.items = [ErrandItem(id: project, title: "搬家", kind: .project),
                        ErrandItem(id: car, title: "订车", kind: .todo)]
        intent.deleteImmediately = true
        _ = try await intent.perform()
        XCTAssertThrowsError(try store.task(car))
        XCTAssertThrowsError(try store.task(box), "项目里的项跟着一起彻底删除")
        XCTAssertThrowsError(try store.renameHeading(heading, to: "新名字"), "项目里的分组标题也一起没了")
        XCTAssertTrue(try rows(.trash).isEmpty, "不进垃圾箱")
        // 和清空垃圾箱一样：核心留一步撤销。
        XCTAssertEqual(store.history.undoCommandID, "todo.delete_forever")
        try store.undo()
        XCTAssertEqual(try store.task(box).title, "订纸箱")
        XCTAssertEqual(try rows(.inbox).map(\.title), ["订车"])
    }

    func testDeleteImmediatelyIgnoresAreasAndTakesAHeadingsItems() async throws {
        let area = try store.createArea("家务")
        let project = try store.createProject("搬家", area: area, when: .anytime)
        let heading = try store.createHeading("打包", in: project)
        let box = try todo("订纸箱", list: heading)
        let intent = DeleteItemsIntent()
        intent.items = [ErrandItem(id: area, title: "家务", kind: .area)]
        intent.deleteImmediately = true
        _ = try await intent.perform()
        XCTAssertEqual(try store.sidebar().areas.map(\.id), [area], "领域忽略（Things 一样）")

        let onlyHeading = DeleteItemsIntent()
        onlyHeading.items = [ErrandItem(id: heading, title: "打包", kind: .heading)]
        onlyHeading.deleteImmediately = true
        _ = try await onlyHeading.perform()
        XCTAssertThrowsError(try store.task(box))
        XCTAssertTrue(try store.headings(in: project).isEmpty)
        XCTAssertEqual(try store.task(project).title, "搬家")
    }

    func testDuplicateTakesHeadingsAndProjectsInOneUndoStep() async throws {
        let project = try store.createProject("搬家", area: nil, when: .anytime)
        let heading = try store.createHeading("打包", in: project)
        let box = try todo("订纸箱", list: heading)
        let intent = DuplicateItemsIntent()
        intent.items = [ErrandItem(id: heading, title: "打包", kind: .heading),
                        ErrandItem(id: project, title: "搬家", kind: .project)]
        let copies = try value(await intent.perform())
        XCTAssertEqual(copies.count, 2)
        XCTAssertEqual(Set(copies.map(\.kind)), [.heading, .project])
        XCTAssertEqual(store.history.undoCommandID, "todo.duplicate", "一次动作一步撤销")
        // 分组副本里有原来那一项的副本。
        let copyHeading = try XCTUnwrap(copies.first { $0.kind == .heading })
        let inside = try rows(.heading(copyHeading.id))
        XCTAssertEqual(inside.map(\.title), ["订纸箱"])
        XCTAssertNotEqual(inside.first?.id, box)
        try store.undo()
        XCTAssertEqual(try store.headings(in: project).count, 1)
        XCTAssertEqual(try store.sidebar().projects.map(\.title), ["搬家"])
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
