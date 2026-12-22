// I2：移动菜单的模型（Things 文章 9651894，move-mac-basics-sheet.jpg / move-mac-advanced-sheet.jpg）。
// 行的顺序和打勾、长领域折起来、搜索（不分大小写、分组标题、跨项目和分组的多个词）、没有匹配时新建项目。

import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookList

final class MoveMenuModelTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    /// 侧边栏：一个不属于领域的项目；家庭（3 个项目，另有 2 个以后的）；工作（1 个项目）。
    private let snapshot = SidebarSnapshot(
        counts: [:],
        projects: [
            ProjectSummary(id: "faroe", title: "Travel to Faroe Islands", areaID: nil, openCount: 0, doneCount: 0),
            ProjectSummary(id: "rome", title: "Vacation in Rome", areaID: "fam", openCount: 0, doneCount: 0),
            ProjectSummary(id: "bike", title: "Buy a New Bike", areaID: "fam", openCount: 0, doneCount: 0),
            ProjectSummary(id: "eve", title: "Throw Party for Eve", areaID: "fam", openCount: 0, doneCount: 0),
            ProjectSummary(id: "talk", title: "Prepare Presentation", areaID: "work", openCount: 0, doneCount: 0),
        ],
        areas: [AreaSummary(id: "fam", title: "Family"), AreaSummary(id: "work", title: "Work")],
        // L3：以后的项目（某天、开始日在以后）折在「显示另外 N 个以后的项目」后面，不是按个数折。
        laterProjects: [
            ProjectSummary(id: "roof", title: "Fix the roof", areaID: "fam", openCount: 0, doneCount: 0),
            ProjectSummary(id: "dog", title: "Adopt a dog", areaID: "fam", openCount: 0, doneCount: 0, isSomeday: true),
        ])

    private let headings = [
        MoveMenuModel.Heading(id: "prep", projectID: "faroe", title: "Preparation"),
        MoveMenuModel.Heading(id: "buy", projectID: "rome", title: "Things to buy"),
    ]

    func testRowsComeInThingsOrderWithTheCurrentDestinationTicked() {
        let m = MoveMenuModel(snapshot: snapshot, headings: headings, current: .project("rome"))
        XCTAssertEqual(m.titles, ["收件箱", "无项目", "", "Travel to Faroe Islands", "",
                                  "Family", "Vacation in Rome", "Buy a New Bike", "Throw Party for Eve", "显示另外 2 个以后的项目",
                                  "", "Work", "Prepare Presentation"])
        XCTAssertEqual(m.rows.filter(\.isCurrent).map(\.target), [.project("rome")])
        XCTAssertEqual(m.highlighted?.target, .project("rome"), "the highlight starts on the current destination")
        XCTAssertEqual(m.rows[6].depth, 1, "projects are indented under their area")
        XCTAssertFalse(m.titles.contains("Preparation"), "headings stay hidden until you type")
    }

    func testArrowsSkipSeparatorsAndShowMoreExpandsInPlace() {
        var m = MoveMenuModel(snapshot: snapshot, current: .inbox)
        XCTAssertEqual(m.highlighted?.target, .inbox)
        m.moveHighlight(by: 1)
        m.moveHighlight(by: 1)
        XCTAssertEqual(m.highlighted?.target, .project("faroe"), "the separator is skipped")
        for _ in 0..<m.rows.count where m.highlighted?.title != "显示另外 2 个以后的项目" { m.moveHighlight(by: 1) }
        XCTAssertEqual(m.highlighted?.title, "显示另外 2 个以后的项目", "a long area ends with Show N later projects")
        XCTAssertNil(m.confirm(composing: false), "Show more expands, it does not move")
        XCTAssertTrue(m.titles.contains("Fix the roof"))
        XCTAssertTrue(m.titles.contains("Adopt a dog"))
        XCTAssertFalse(m.titles.contains { $0.hasPrefix("显示另外") })
        XCTAssertEqual(m.highlighted?.title, "Fix the roof", "the highlight lands on the first project that was hidden")
        XCTAssertEqual(m.confirm(composing: false), .project("roof"))
    }

    func testSearchIsCaseInsensitiveAndShowsHeadingsAsProjectThenHeading() {
        var m = MoveMenuModel(snapshot: snapshot, headings: headings)
        m.setQuery("ROME", composing: false)
        XCTAssertEqual(m.rows.map(\.target), [.project("rome"), .newProject("ROME")])
        XCTAssertEqual(m.highlighted?.target, .project("rome"))
        m.setQuery("prep", composing: false)
        XCTAssertEqual(m.rows.map(\.target), [.project("talk"), .heading(id: "prep", project: "faroe"), .newProject("prep")])
        let heading = m.rows[1]
        XCTAssertEqual(heading.title, "Preparation")
        XCTAssertEqual(heading.context, "Travel to Faroe Islands", "shown as Travel to Faroe Islands › Preparation")
    }

    func testWordsMayMatchAcrossTheProjectAndTheHeading() {
        var m = MoveMenuModel(snapshot: snapshot, headings: headings)
        m.setQuery("far prep", composing: false)
        XCTAssertEqual(m.rows.map(\.target), [.heading(id: "prep", project: "faroe"), .newProject("far prep")])
        XCTAssertEqual(m.confirm(composing: false), .heading(id: "prep", project: "faroe"))
        m.setQuery("faroe", composing: false)
        XCTAssertEqual(m.rows.map(\.target), [.project("faroe"), .newProject("faroe")],
                       "a project match alone does not list every heading under it")
    }

    func testNoMatchOffersNewProjectAndAnExactNameDoesNot() {
        var m = MoveMenuModel(snapshot: snapshot)
        m.setQuery("Build a tre", composing: false)
        XCTAssertEqual(m.titles, ["新建项目“Build a tre”"])
        XCTAssertEqual(m.confirm(composing: false), .newProject("Build a tre"))
        m.setQuery("vacation in rome", composing: false)
        XCTAssertEqual(m.rows.map(\.target), [.project("rome")], "an exact name needs no New Project row")
    }

    func testCompositionNeitherFiltersNorConfirms() {
        var m = MoveMenuModel(snapshot: snapshot)
        m.setQuery("luoma", composing: true)
        XCTAssertEqual(m.query, "", "marked pinyin is not input")
        XCTAssertNil(m.confirm(composing: true))
    }

    func testProjectsMoveToNoAreaOrAnAreaAndHeadingsOnlyToProjects() {
        let project = MoveMenuModel(snapshot: snapshot, subject: .project, current: .area("fam"))
        XCTAssertEqual(project.titles, ["无领域", "", "Family", "", "Work"])
        XCTAssertEqual(project.highlighted?.target, .area("fam"))
        var heading = MoveMenuModel(snapshot: snapshot, subject: .heading, current: .project("faroe"))
        XCTAssertEqual(heading.rows.compactMap(\.target).first, .project("faroe"))
        XCTAssertFalse(heading.rows.contains { $0.target == .inbox || $0.target == .noProject || $0.target == .area("fam") })
        heading.setQuery("zzz", composing: false)
        XCTAssertTrue(heading.rows.isEmpty, "only to-dos can make a new project from here")
    }

    @MainActor
    func testCurrentDestinationOfARow() throws {
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 18))
        let p = try store.createProject("搬家")
        let h = try store.createHeading("打包", in: p)
        let a = try store.create(title: "a", notes: "", in: .inbox, after: nil)
        let b = try store.create(title: "b", notes: "", in: .anytime, after: nil)
        let c = try store.create(title: "c", notes: "", in: .project(p), after: nil)
        try store.move([c], toHeading: h)
        XCTAssertEqual(MoveTarget.current(of: try store.task(a)), .inbox)
        XCTAssertEqual(MoveTarget.current(of: try store.task(b)), .noProject)
        XCTAssertEqual(MoveTarget.current(of: try store.task(c)), .heading(id: h, project: p))
    }
}
