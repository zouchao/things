// N41：Shortcuts 的参数选择器。Item 和 List 两种自定义类型（Things 文章 9596775），
// 按 ID 取、按输入的字找、给候选；清单名中英文都认。

import ErrandCommands
import ErrandCoreStore
import ErrandIntents
import ErrandList
import ErrandStore
import XCTest

@MainActor
final class EntityQueryTests: IntentTestCase {
    func testItemQueryReadsByIDAndSearchesByTitle() async throws {
        let id = try todo("订车")
        try todo("买牛奶")
        let byID = try await ErrandItemQuery().entities(for: [id])
        XCTAssertEqual(byID.map(\.title), ["订车"])
        XCTAssertEqual(byID[0].kind, .todo)

        let found = try await ErrandItemQuery().entities(matching: "牛奶")
        XCTAssertEqual(found.map(\.title), ["买牛奶"])
        let missing = try await ErrandItemQuery().entities(for: ["nope"])
        XCTAssertTrue(missing.isEmpty)
    }

    func testItemQuerySuggestsTodayAndListsEverything() async throws {
        let project = try store.createProject("搬家", area: nil, when: .anytime)
        let area = try store.createArea("研究")
        try todo("今天的", when: .on(day, evening: false))
        try todo("收件箱的")
        try todo("项目里的", list: project)
        try todo("领域里的", list: area)
        try todo("某天的", when: .someday)
        let heading = try store.createHeading("准备", in: project)
        let done = try todo("做完的")
        try store.setStatus([done], .completed)
        try store.archiveCompleted()

        let suggested = try await ErrandItemQuery().suggestedEntities()
        XCTAssertEqual(suggested.map(\.title), ["今天的"])

        let all = try await ErrandItemQuery().allEntities()
        let titles = Set(all.map(\.title))
        for wanted in ["今天的", "收件箱的", "项目里的", "领域里的", "某天的", "做完的", "搬家", "研究", "准备"] {
            XCTAssertTrue(titles.contains(wanted), "全部项里没有「\(wanted)」：\(titles)")
        }
        XCTAssertEqual(all.filter { $0.id == heading }.map(\.kind), [.heading])
        XCTAssertEqual(all.filter { $0.id == area }.map(\.kind), [.area])
        XCTAssertEqual(all.filter { $0.id == project }.map(\.kind), [.project])
        XCTAssertEqual(all.count, Set(all.map(\.id)).count, "按 ID 去重")
    }

    func testItemPropertiesMatchTheCore() async throws {
        let project = try store.createProject("搬家", area: nil, when: .anytime)
        let id = try todo("订车", notes: "周六", list: project, when: .on(day, evening: false),
                          deadline: day.adding(days: 2), newTags: ["工作"])
        try store.addChecklist(to: id, titles: ["报价", "合同"], after: nil)
        try store.setReminder([id], time: "09:30")
        let read = try await ErrandItemQuery().entities(for: [id])
        let item = try XCTUnwrap(read.first)
        XCTAssertEqual(item.notes, "周六")
        XCTAssertEqual(item.checklist, "报价\n合同")
        XCTAssertEqual(item.tags, ["工作"])
        XCTAssertEqual(item.start, .onDate)
        XCTAssertEqual(item.parentID, project)
        XCTAssertEqual(item.homeView, .project(project))
        XCTAssertNotNil(item.creationDate)
        XCTAssertEqual(item.deadline.map { Calendar.current.component(.day, from: $0) }, 30)
        XCTAssertEqual(item.reminderDate.map { Calendar.current.component(.hour, from: $0) }, 9)
        XCTAssertEqual(String(localized: item.displayRepresentation.title), "订车")
        XCTAssertEqual(String(localized: item.displayRepresentation.subtitle!), "任务")
    }

    func testListQueryHasBuiltInsAreasProjectsAndTags() async throws {
        let area = try store.createArea("研究")
        let project = try store.createProject("更新 PWI", area: area, when: .anytime)
        try todo("贴标签的", newTags: ["工作"])
        let lists = try await ErrandListQuery().suggestedEntities()
        let ids = Set(lists.map(\.id))
        for key in ["inbox", "today", "upcoming", "anytime", "someday", "logbook", "tomorrow",
                    "deadlines", "repeating", "all_projects", "logged_projects", "area:\(area)", "project:\(project)"] {
            XCTAssertTrue(ids.contains(key), "清单里没有 \(key)")
        }
        XCTAssertTrue(ids.contains { $0.hasPrefix("tag:") })
        XCTAssertEqual(lists.first { $0.id == "today" }?.title, "今天")
        XCTAssertEqual(lists.first { $0.id == "all_projects" }?.title, "所有项目")
    }

    func testListQueryMatchesChineseAndEnglishNames() async throws {
        let project = try store.createProject("罗马度假", area: nil, when: .anytime)
        let byChinese = try await ErrandListQuery().entities(matching: "罗马")
        XCTAssertEqual(byChinese.map(\.id), ["project:\(project)"])
        let byEnglish = try await ErrandListQuery().entities(matching: "today")
        XCTAssertTrue(byEnglish.contains { $0.id == "today" })
        L10n.current = Localizer(languages: ["en"])
        let englishToday = try await ErrandListQuery().entities(matching: "Today")
        XCTAssertTrue(englishToday.contains { $0.id == "today" })
    }

    func testListQueryResolvesIDsAndNames() async throws {
        let byID = try await ErrandListQuery().entities(for: ["today"])
        XCTAssertEqual(byID.map(\.id), ["today"])
        let byName = try await ErrandListQuery().entities(for: ["今天"])
        XCTAssertEqual(byName.map(\.id), ["today"])
    }

    func testResolvingAListAcceptsItsTitle() async throws {
        let project = try store.createProject("罗马度假", area: nil, when: .anytime)
        XCTAssertEqual(try runtime.library.resolveList("罗马度假"), .project(project))
        XCTAssertEqual(try runtime.library.resolveList("deadlines"), .deadlines)
        XCTAssertThrowsError(try runtime.library.resolveList("没有这个"))
    }
}
