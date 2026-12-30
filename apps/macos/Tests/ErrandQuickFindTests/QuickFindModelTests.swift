// 快速查找与 Type Travel（T20b、UI17、ui-design.md §5.13）。

import XCTest
import ErrandCommands
@testable import ErrandQuickFind

final class QuickFindModelTests: XCTestCase {
    private let en = Localizer(languages: ["en"])
    private let zh = Localizer(languages: ["zh-CN"])

    private func todo(_ id: String, _ title: String) -> TaskHit {
        TaskHit(id: id, kind: .todo, title: title, isOpen: true, inTitle: true)
    }

    // MARK: - 空查询

    func testEmptyQueryShowsListsWithShortcutsAndQuickJumps() {
        let model = QuickFindModel(localizer: zh)
        XCTAssertEqual(model.sections.map(\.kind), [.lists, .quickJump])
        let lists = model.sections[0].items
        XCTAssertEqual(lists.map(\.destination), [
            .list(.inbox), .list(.today), .list(.upcoming), .list(.anytime),
            .list(.someday), .list(.logbook), .list(.trash),
        ])
        XCTAssertEqual(lists.map(\.shortcut), ["⌘1", "⌘2", "⌘3", "⌘4", "⌘5", "⌘6", "⌘7"],
                       "hints come from the same keymap as the menu")
        XCTAssertEqual(lists.first?.title, "收件箱")
        XCTAssertEqual(model.sections[1].items.map(\.destination), [
            .quickJump(.tomorrow), .quickJump(.deadlines), .quickJump(.repeating),
            .quickJump(.allProjects), .quickJump(.loggedProjects), .quickJump(.notes),
            // N65：外部源的三页接在笔记后面，设置仍是最后一项。
            .quickJump(.jira), .quickJump(.teams), .quickJump(.calendar), .quickJump(.settings),
        ])
        XCTAssertEqual(model.selected?.destination, .list(.inbox))
        XCTAssertNil(model.pendingSearch, "empty query never asks the core")
    }

    // MARK: - 中英文都能匹配快速跳转（§5.13）

    func testQuickJumpsMatchEnglishAndChineseNamesInEitherUILanguage() {
        let cases: [(String, QuickFindDestination)] = [
            ("Tomo", .quickJump(.tomorrow)), ("Dead", .quickJump(.deadlines)), ("Repe", .quickJump(.repeating)),
            ("Proj", .quickJump(.allProjects)), ("notes", .quickJump(.notes)), ("笔记", .quickJump(.notes)), ("明天", .quickJump(.tomorrow)), ("截止", .quickJump(.deadlines)),
        ]
        for (query, expected) in cases {
            var model = QuickFindModel(localizer: zh)
            _ = model.setQuery(query, composing: false)
            let lists = model.sections.first { $0.kind == .lists }?.items.map(\.destination) ?? []
            XCTAssertTrue(lists.contains(expected), "\(query) → \(expected), got \(lists)")
        }
        var model = QuickFindModel(localizer: en)
        _ = model.setQuery("Logg", composing: false)
        let logg = model.sections.first { $0.kind == .lists }?.items.map(\.destination) ?? []
        XCTAssertEqual(logg, [.quickJump(.loggedProjects)], "Logg → Logged Projects (Logbook is Logb…)")
    }

    /// N17：用户说「搜索的时候 ddl 也能搜出来」。别名和名字走同一套匹配（大小写、全角不论），两种界面语言都行。
    func testDeadlinesJumpAnswersItsNamesAndTheDdlAlias() {
        for localizer in [zh, en] {
            for query in ["deadline", "deadlines", "Deadlines", "ddl", "DDL", "ｄｄｌ", "截止", "截止日期", "有截止日期"] {
                var model = QuickFindModel(localizer: localizer)
                _ = model.setQuery(query, composing: false)
                let lists = model.sections.first { $0.kind == .lists }?.items.map(\.destination) ?? []
                XCTAssertTrue(lists.contains(.quickJump(.deadlines)), "\(query) → Deadlines, got \(lists)")
            }
        }
        var model = QuickFindModel(localizer: zh)
        _ = model.setQuery("ddl", composing: false)
        let jump = model.items.first { $0.destination == .quickJump(.deadlines) }
        XCTAssertEqual(jump?.title, "有截止日期", "the row keeps its own name; the alias only finds it")
        XCTAssertEqual(model.selected?.destination, .quickJump(.deadlines), "Return opens it straight away")
        XCTAssertEqual(model.items.last?.destination, .continueSearch("ddl"), "Continue Search still comes last")
    }

    // MARK: - 日期（N34，Errand 自己的）

    private func lists(_ model: QuickFindModel) -> [QuickFindModel.Item] {
        model.sections.first { $0.kind == .lists }?.items ?? []
    }

    func testATypedDateComesFirstAndReturnGoesThere() {
        var model = QuickFindModel(localizer: zh)
        let request = model.setQuery("1/1", composing: false, day: .page("2027-01-01", title: "1月1日 周五"))
        XCTAssertEqual(lists(model).map(\.destination), [.day("2027-01-01")])
        XCTAssertEqual(lists(model).first?.title, "前往 1月1日 周五")
        XCTAssertEqual(model.confirm(), .day("2027-01-01"))
        model.receive([TaskHit(id: "p", kind: .project, title: "1/1 发布", isOpen: true, inTitle: true)], for: request!)
        XCTAssertEqual(lists(model).map(\.destination), [.day("2027-01-01"), .project("p")], "it stays when results arrive")
        _ = model.setQuery("1/1 x", composing: false, day: nil)
        XCTAssertFalse(model.items.contains { $0.destination == .day("2027-01-01") })

        var english = QuickFindModel(localizer: en)
        _ = english.setQuery("1/1", composing: false, day: .page("2027-01-01", title: "Friday, Jan 1"))
        XCTAssertEqual(lists(english).first?.title, "Go to Friday, Jan 1")
    }

    /// 今天、明天的日期就是那两个列表的行，名字也匹配时只有一行。
    func testTheDatesOfTodayAndTomorrowAreThoseLists() {
        for (text, day, destination) in [("12/30", TypedDay.today, QuickFindDestination.list(.today)), ("today", .today, .list(.today)),
                                         ("12/31", .tomorrow, .quickJump(.tomorrow)), ("tomorrow", .tomorrow, .quickJump(.tomorrow))] {
            var model = QuickFindModel(localizer: en)
            _ = model.setQuery(text, composing: false, day: day)
            XCTAssertEqual(lists(model).map(\.destination), [destination], text)
        }
    }

    func testAliasesDoNotLeakIntoOtherJumps() {
        var model = QuickFindModel(localizer: en)
        _ = model.setQuery("ddl", composing: false)
        let jumps = model.items.compactMap { item -> QuickJump? in
            if case .quickJump(let j) = item.destination { j } else { nil }
        }
        XCTAssertEqual(jumps, [.deadlines])
    }

    func testListMatchingIgnoresCaseWidthAndAccents() {
        var model = QuickFindModel(localizer: en)
        _ = model.setQuery("ＩＮＢ", composing: false)
        XCTAssertEqual(model.sections.first?.items.first?.destination, .list(.inbox))
    }

    // MARK: - 分组顺序

    func testQueryGroupsListsHeadingsTagsTodosThenContinueSearch() {
        // 领域、分组标题、标签都来自核心的搜索（C3 换掉了 B4 的 StaticQuickFindSources 占位）。
        var model = QuickFindModel(localizer: en)
        let request = try! XCTUnwrap(model.setQuery("next", composing: false))
        XCTAssertEqual(request.query, "next")
        model.receive([TaskHit(id: "a1", kind: .area, title: "Next Area", isOpen: true, inTitle: true),
                       TaskHit(id: "p9", kind: .project, title: "Next Year", isOpen: true, inTitle: true),
                       TaskHit(id: "h1", kind: .heading, title: "Next Action Steps", isOpen: true, inTitle: true,
                               projectID: "p1"),
                       TaskHit(id: "t1", kind: .tag, title: "Next", isOpen: true, inTitle: true),
                       todo("a", "Next step")], for: request)

        XCTAssertEqual(model.sections.map(\.kind), [.lists, .headings, .tags, .todos, .continueSearch])
        XCTAssertEqual(model.sections[0].items.map(\.destination), [.area("a1"), .project("p9")],
                       "areas and projects belong to Lists")
        XCTAssertEqual(model.sections[1].items.map(\.destination), [.heading("h1", project: "p1")])
        XCTAssertEqual(model.sections[2].items.map(\.destination), [.tag("t1")])
        XCTAssertEqual(model.sections[3].items.map(\.destination), [.todo("a")])
        XCTAssertEqual(model.sections[4].items.map(\.destination), [.continueSearch("next")])
        XCTAssertEqual(model.sections[4].items.first?.title, "Continue Search")
    }

    func testAtMostEightTodosAndContinueSearchIsAlwaysLast() {
        var model = QuickFindModel(localizer: en)
        let request = try! XCTUnwrap(model.setQuery("zz", composing: false))
        model.receive((0..<12).map { todo("t\($0)", "zz \($0)") }, for: request)
        XCTAssertEqual(model.sections.first { $0.kind == .todos }?.items.count, 8)
        XCTAssertEqual(model.items.last?.destination, .continueSearch("zz"))
    }

    func testNoMatchStillOffersContinueSearch() {
        var model = QuickFindModel(localizer: en)
        let request = try! XCTUnwrap(model.setQuery("qqqq", composing: false))
        model.receive([], for: request)
        XCTAssertEqual(model.items.map(\.destination), [.continueSearch("qqqq")])
        XCTAssertEqual(model.selected?.destination, .continueSearch("qqqq"))
    }

    // MARK: - 键盘

    func testArrowsMoveSelectionAndReturnJumps() {
        var model = QuickFindModel(localizer: en)
        let request = try! XCTUnwrap(model.setQuery("milk", composing: false))
        model.receive([todo("a", "milk"), todo("b", "milk tea")], for: request)
        XCTAssertEqual(model.selected?.destination, .todo("a"))
        model.moveSelection(by: 1)
        XCTAssertEqual(model.selected?.destination, .todo("b"))
        model.moveSelection(by: 1)
        XCTAssertEqual(model.selected?.destination, .continueSearch("milk"))
        model.moveSelection(by: 1)
        XCTAssertEqual(model.selected?.destination, .continueSearch("milk"), "stops at the end")
        model.moveSelection(by: -5)
        XCTAssertEqual(model.selected?.destination, .todo("a"))
        XCTAssertEqual(model.confirm(), .todo("a"))
    }

    func testSelectionFollowsTheSameItemWhenResultsGrow() {
        var model = QuickFindModel(localizer: en)
        let first = try! XCTUnwrap(model.setQuery("to", composing: false))
        model.receive([todo("a", "to a"), todo("b", "to b")], for: first)
        model.moveSelection(by: 2)
        let picked = model.selected?.destination
        let again = try! XCTUnwrap(model.setQuery("to", composing: false))
        model.receive([todo("x", "to x"), todo("a", "to a"), todo("b", "to b")], for: again)
        XCTAssertEqual(model.selected?.destination, picked)
    }

    // MARK: - 输入法（UX21、§5.11）

    func testCompositionDoesNotRefreshResultsUntilItEnds() {
        var model = QuickFindModel(localizer: zh)
        let request = try! XCTUnwrap(model.setQuery("买", composing: false))
        model.receive([todo("a", "买猫粮")], for: request)
        let before = model.sections

        XCTAssertNil(model.setQuery("买mao", composing: true), "no search while choosing a candidate")
        XCTAssertEqual(model.sections, before, "results stay as they were")
        XCTAssertNil(model.confirmIfNotComposing(composing: true), "Return picks a candidate, does not jump")

        let after = try! XCTUnwrap(model.setQuery("买猫", composing: false))
        XCTAssertEqual(after.query, "买猫")
    }

    // MARK: - 迟到结果（UX21 后半句）

    func testLateResultForAnOldQueryIsDropped() {
        var model = QuickFindModel(localizer: en)
        let old = try! XCTUnwrap(model.setQuery("mi", composing: false))
        let new = try! XCTUnwrap(model.setQuery("milk", composing: false))
        XCTAssertGreaterThan(new.sequence, old.sequence)

        model.receive([todo("n", "milk")], for: new)
        model.receive([todo("o", "mint"), todo("n", "milk")], for: old)

        XCTAssertEqual(model.query, "milk")
        XCTAssertEqual(model.sections.first { $0.kind == .todos }?.items.map(\.destination), [.todo("n")])
    }

    func testResultArrivingAfterQueryWasClearedIsDropped() {
        var model = QuickFindModel(localizer: en)
        let old = try! XCTUnwrap(model.setQuery("milk", composing: false))
        XCTAssertNil(model.setQuery("", composing: false))
        model.receive([todo("n", "milk")], for: old)
        XCTAssertEqual(model.sections.map(\.kind), [.lists, .quickJump])
    }
}
