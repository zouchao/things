// N41：Create To-Do / Create Project / Create Heading 的 perform()，跑在临时库上。
// 对照 Things 文章 9596775：参数都可以不填；不填 Parent 和 Start 就进收件箱；返回值是新建的那一项。

import ErrandCoreStore
import ErrandIntents
import ErrandStore
import XCTest

@MainActor
final class CreateIntentTests: IntentTestCase {
    func testCreateToDoWithNoParametersLandsInTheInbox() async throws {
        let intent = CreateToDoIntent()
        intent.todoTitle = "买牛奶"
        let item = try value(await intent.perform())
        XCTAssertEqual(item.title, "买牛奶")
        XCTAssertEqual(item.kind, .todo)
        XCTAssertEqual(try rows(.inbox).map(\.title), ["买牛奶"])
        XCTAssertEqual(item.id, try rows(.inbox)[0].id)
    }

    func testCreateToDoCarriesEveryParameterInOneUndoStep() async throws {
        let project = try store.createProject("搬家", area: nil, when: .anytime)
        let intent = CreateToDoIntent()
        intent.todoTitle = "订车"
        intent.notes = "周六上午"
        intent.parent = ErrandList(id: "project:\(project)", title: "搬家")
        intent.start = .onDate
        intent.startDate = date(day)
        intent.deadline = date(day.adding(days: 3))
        intent.tags = ["工作"]
        intent.checklist = "报价\n合同"
        let item = try value(await intent.perform())

        let row = try store.task(item.id)
        XCTAssertEqual(row.title, "订车")
        XCTAssertEqual(row.notes, "周六上午")
        XCTAssertEqual(row.when, .on(day, evening: false))
        XCTAssertEqual(row.deadline, day.adding(days: 3))
        XCTAssertEqual(row.container, .project(project))
        XCTAssertEqual(try store.checklist(of: item.id).map(\.title), ["报价", "合同"])
        let tagIDs = try store.tags().filter { $0.title == "工作" }.map(\.id)
        XCTAssertEqual(row.tagIDs, tagIDs)
        // 界面新建同样是一条命令、一步撤销。
        XCTAssertEqual(store.history.undoCommandID, "todo.create")
        try store.undo()
        XCTAssertThrowsError(try store.task(item.id))
    }

    func testCreateToDoEveningAndReminder() async throws {
        let intent = CreateToDoIntent()
        intent.todoTitle = "看电影"
        intent.start = .onDate
        intent.startDate = date(day)
        intent.evening = true
        intent.reminderTime = "20:15"
        let item = try value(await intent.perform())
        XCTAssertEqual(try store.task(item.id).when, .on(day, evening: true))
        XCTAssertEqual(try store.reminderTime(of: item.id), "20:15")
    }

    func testCreateToDoSomedayAndAnytime() async throws {
        let someday = CreateToDoIntent()
        someday.todoTitle = "学冲浪"
        someday.start = .someday
        let somedayItem = try value(await someday.perform())
        XCTAssertEqual(somedayItem.start, .someday)

        let anytime = CreateToDoIntent()
        anytime.todoTitle = "整理照片"
        anytime.start = .anytime
        let anytimeItem = try value(await anytime.perform())
        XCTAssertEqual(anytimeItem.start, .anytime)
        XCTAssertEqual(try rows(.someday).map(\.title), ["学冲浪"])
    }

    func testCreateToDoWithCompletedStatus() async throws {
        let intent = CreateToDoIntent()
        intent.todoTitle = "已经做完的事"
        intent.status = .completed
        let item = try value(await intent.perform())
        XCTAssertEqual(item.status, .completed)
        XCTAssertEqual(try store.task(item.id).status, .completed)
    }

    /// N43：Things 的文章只说「All parameters are optional」，没写全空时到底建出什么（见报告）。
    /// Errand 不建空白任务：核心的 UX01 是「标题和备注都只有空白时不入库」，界面里空白新任务也丢掉。
    /// 所以全空和只有空白标题一样报 needs_title，而且一点数据都不写。
    func testCreateToDoRejectsAnEmptyTitle() async throws {
        for title in ["   ", nil] {
            let intent = CreateToDoIntent()
            intent.todoTitle = title
            do {
                _ = try value(await intent.perform())
                XCTFail("empty title should fail")
            } catch let error as IntentFailure {
                XCTAssertEqual(error.code, "needs_title")
            }
        }
        XCTAssertTrue(try rows(.inbox).isEmpty)
        XCTAssertTrue(try rows(.anytime).isEmpty)
        XCTAssertNil(store.history.undoCommandID, "报错的命令不进撤销栈")
    }

    func testCreateToDoRejectsAnUnknownList() async throws {
        let intent = CreateToDoIntent()
        intent.todoTitle = "订车"
        intent.parent = ErrandList(id: "project:nope", title: "不存在")
        do {
            _ = try value(await intent.perform())
            XCTFail("unknown list should fail")
        } catch {
            XCTAssertTrue(try rows(.inbox).isEmpty, "失败时不应该建出任务")
        }
    }

    func testCreateProjectWithAreaDeadlineAndTags() async throws {
        let area = try store.createArea("研究")
        let intent = CreateProjectIntent()
        intent.projectTitle = "更新 PWI"
        intent.area = ErrandList(id: "area:\(area)", title: "研究")
        intent.notes = "先看旧版"
        intent.deadline = date(day.adding(days: 10))
        intent.tags = ["工作"]
        let item = try value(await intent.perform())
        XCTAssertEqual(item.kind, .project)
        XCTAssertEqual(item.title, "更新 PWI")
        let row = try store.task(item.id)
        XCTAssertEqual(row.container, .area(area))
        XCTAssertEqual(row.notes, "先看旧版")
        XCTAssertEqual(row.deadline, day.adding(days: 10))
        XCTAssertFalse(row.tagIDs.isEmpty)
    }

    func testCreateHeadingNeedsAProject() async throws {
        let project = try store.createProject("搬家", area: nil, when: .anytime)
        let intent = CreateHeadingIntent()
        intent.headingTitle = "准备"
        intent.project = ErrandList(id: "project:\(project)", title: "搬家")
        let item = try value(await intent.perform())
        XCTAssertEqual(item.kind, .heading)
        XCTAssertEqual(try store.headings(in: project).map(\.title), ["准备"])

        let orphan = CreateHeadingIntent()
        orphan.headingTitle = "无主"
        do {
            _ = try value(await orphan.perform())
            XCTFail("heading without a project should fail")
        } catch let error as IntentFailure {
            XCTAssertEqual(error.code, "needs_project")
        }
    }

    func testQuickEntryIntentFillsThePanelInsteadOfSaving() async throws {
        let intent = CreateToDoWithQuickEntryIntent()
        intent.todoTitle = "订车"
        intent.notes = "周六"
        intent.start = .someday
        let _ = try await intent.perform()
        XCTAssertEqual(presenter.quickEntries.count, 1)
        XCTAssertEqual(presenter.quickEntries[0].title, "订车")
        XCTAssertEqual(presenter.quickEntries[0].notes, "周六")
        XCTAssertEqual(presenter.quickEntries[0].when, .someday)
        XCTAssertTrue(try runtime.library.allItems().isEmpty, "快速添加只是预填，一项都不该入库")
    }
}
