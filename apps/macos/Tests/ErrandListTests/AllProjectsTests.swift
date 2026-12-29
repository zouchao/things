// K3：「所有项目」（docs/things-reference/all-projects-mac.jpg）。行是项目，不是任务：蓝色进度饼、粗体标题、
// 描边的未完成数小框、有备注时的灰色页面图标；领域标题是绿色立方体 + 粗体名字 + 细线；每个领域末尾灰色的
// 「显示另外 N 个以后的项目」，列表最后「显示已归档项目」。真实核心 + 真实 NSTableView，不需要屏幕。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandList

@MainActor
final class AllProjectsTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private struct World {
        let store: CoreTaskStore
        let family: String
        let rome: String
        let bike: String
        let photo: String
        let loose: String
        let old: String
    }

    /// 散项目「副业」| 家庭：罗马度假（2/3 完成、有备注）、买自行车 | 家庭以后的：相册（某天）| 已归档：旧发布。
    private func world() throws -> World {
        let store = try CoreTaskStore.inMemory(today: d)
        let family = try store.createArea("家庭")
        let rome = try store.createProject("罗马度假", area: family)
        let bike = try store.createProject("买自行车", area: family)
        let photo = try store.createProject("相册", area: family)
        let loose = try store.createProject("副业")
        let old = try store.createProject("旧发布")
        var last: TaskID?
        var tasks: [TaskID] = []
        for title in ["订机票", "订酒店", "借指南"] {
            last = try store.create(title: title, notes: "", in: .project(rome), after: last)
            tasks.append(last!)
        }
        try store.setStatus(Array(tasks.prefix(2)), .completed)
        try store.edit(rome, title: nil, notes: "Antonia 和 Paolo")
        try store.setWhen([photo], .someday)
        try store.setStatus([old], .completed)
        return World(store: store, family: family, rome: rome, bike: bike, photo: photo, loose: loose, old: old)
    }

    private func controller(_ store: TaskStore, _ view: ViewID = .allProjects) -> TaskListController {
        let c = TaskListController(store: store, view: view)
        c.view.frame = NSRect(x: 0, y: 0, width: 600, height: 800)
        c.tableForTesting.layoutSubtreeIfNeeded()
        return c
    }

    /// #标题 是分组标题，… 是「显示…」，其余是项目行。
    private func outline(_ c: TaskListController) -> [String] {
        c.modelForTesting.rows.map {
            switch $0.kind {
            case .header: "#\($0.title)"
            case .more: "…\($0.title)"
            case .notice: "!\($0.title)"
            case .toggle: "~\($0.title)"
            case .logNow: "[\($0.title)]"
            case .event: "@\($0.title)"
            case .jira: "J\($0.title)"
            case .task: $0.title
            }
        }
    }

    private func cell(_ c: TaskListController, _ id: String) throws -> TaskCellView {
        let row = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == id }, "row \(id)")
        let cell = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskCellView)
        cell.frame.size = NSSize(width: 600, height: c.tableForTesting.rect(ofRow: row).height)
        cell.layoutSubtreeIfNeeded()
        return cell
    }

    private func visible(_ view: NSView) -> Bool { !view.isHiddenOrHasHiddenAncestor && view.alphaValue > 0 }

    // MARK: 数据

    func testTheStoreMapsLaterAndLoggedSections() throws {
        let w = try world()
        let result = try w.store.query(.allProjects)
        XCTAssertEqual(result.sections.map(\.kind), [
            .plain,
            .container(.area, id: w.family, title: "家庭"),
            .later(area: w.family),
            .logged,
        ])
        XCTAssertEqual(result.sections.map { $0.rows.map(\.id) }, [[w.loose], [w.rome, w.bike], [w.photo], [w.old]])
        let rome = try XCTUnwrap(result.rows.first { $0.id == w.rome })
        XCTAssertEqual(rome.projectProgress, ProjectProgress(open: 1, done: 2))
    }

    func testKeysRoundTripAndTheListIsReadOnly() {
        for view in [ViewID.allProjects, .loggedProjects] {
            XCTAssertEqual(ViewID(key: view.description), view)
            XCTAssertFalse(view.allowsCreate, "\(view)")
            XCTAssertFalse(view.allowsManualOrder, "\(view)")
        }
        XCTAssertEqual(ViewID.allProjects.description, "all_projects")
        XCTAssertEqual(ViewID.loggedProjects.description, "logged_projects")
    }

    // MARK: 行

    func testLaterAndLoggedProjectsHideBehindShowRows() throws {
        let w = try world()
        let c = controller(w.store)
        XCTAssertEqual(outline(c), ["副业", "#家庭", "罗马度假", "买自行车", "…显示另外 1 个以后的项目", "…显示已归档项目"])
        // 点「显示另外 1 个以后的项目」：这个领域以后的项目接在后面，本次会话一直展开。
        let later = try XCTUnwrap(c.modelForTesting.rows.first { $0.kind == .more && $0.section == .later(area: w.family) })
        c.showMore(later.section)
        XCTAssertEqual(outline(c), ["副业", "#家庭", "罗马度假", "买自行车", "相册", "…显示已归档项目"])
        c.showMore(.logged)
        XCTAssertEqual(outline(c), ["副业", "#家庭", "罗马度假", "买自行车", "相册", "旧发布"])
    }

    func testLoggedProjectsOpensWithTheClosedOnesOnly() throws {
        let w = try world()
        let c = controller(w.store, .loggedProjects)
        XCTAssertEqual(outline(c), ["#12月", "旧发布"])
    }

    // MARK: 已归档项目按月分组（N34，Things 的 Logged Projects）

    /// 每个项目在自己的那一天完成。
    private func logged(_ projects: [(String, LocalDay)], area: String? = nil, in store: CoreTaskStore) throws -> [String] {
        try projects.map { title, day in
            try store.setToday(day)
            let id = try store.createProject(title, area: area)
            try store.setStatus([id], .completed)
            return id
        }
    }

    func testLoggedProjectsAreGroupedUnderPlainMonthTitles() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let work = try store.createArea("工作")
        let ids = try logged([("年终总结", LocalDay(year: 2025, month: 12, day: 31)), ("教程视频", LocalDay(year: 2026, month: 8, day: 13)),
                              ("挪威之旅", LocalDay(year: 2026, month: 8, day: 20))], area: work, in: store)
        try store.setToday(d)
        let c = controller(store, .loggedProjects)
        XCTAssertEqual(outline(c), ["#8月", "挪威之旅", "教程视频", "#2025年12月", "年终总结"])
        for (n, row) in c.modelForTesting.rows.enumerated() where row.kind == .header {
            let header = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: n, makeIfNecessary: true) as? SectionHeaderView)
            guard case .plain = header.style else { return XCTFail("\(row.title) is \(header.style)") }
        }
        // 行：完成的那一天，和标题下灰色的领域名。
        let row = try XCTUnwrap(c.modelForTesting.rows.first { $0.id == ids[1] })
        XCTAssertEqual(row.closedDate, "8月13日")
        XCTAssertEqual(row.containerTitle, "工作")

        L10n.current = Localizer(languages: ["en"])
        XCTAssertEqual(controller(store, .loggedProjects).modelForTesting.rows.filter { $0.kind == .header }.map(\.title), ["August", "December 2025"])
    }

    func testReopeningAProjectTakesItOutOfItsMonthAndUndoPutsItBack() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let ids = try logged([("教程视频", LocalDay(year: 2026, month: 8, day: 13)), ("挪威之旅", LocalDay(year: 2026, month: 10, day: 3))], in: store)
        try store.setToday(d)
        let c = controller(store, .loggedProjects)
        try store.setStatus([ids[0]], .open)
        XCTAssertEqual(outline(c), ["#10月", "挪威之旅"])
        _ = try store.undo()
        XCTAssertEqual(outline(c), ["#10月", "挪威之旅", "#8月", "教程视频"])
    }

    /// 开着这一页跨年：「12月」要写上年份。项目早就归档了，跨年的通知里没有它。
    func testTheTitlesFollowTheNewYearWhileThePageIsOpen() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        try store.notify(.launch)
        let ids = try logged([("年终总结", LocalDay(year: 2026, month: 12, day: 30))], in: store)
        let c = controller(store, .loggedProjects)
        XCTAssertEqual(outline(c), ["#12月", "年终总结"])
        XCTAssertEqual(c.modelForTesting.rows.first { $0.id == ids[0] }?.closedDate, "今天")
        try store.setToday(LocalDay(year: 2026, month: 12, day: 31))
        XCTAssertEqual(try store.notify(.tick).archived, ids)
        try store.setToday(LocalDay(year: 2027, month: 1, day: 1))
        try store.notify(.tick)
        XCTAssertEqual(outline(c), ["#2026年12月", "年终总结"])
        XCTAssertEqual(c.modelForTesting.rows.first { $0.id == ids[0] }?.closedDate, "2026年12月30日")
    }

    func testLoggedProjectsHaveATagFilter() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let ids = try logged([("教程视频", LocalDay(year: 2026, month: 8, day: 13)), ("辅导代数", LocalDay(year: 2026, month: 4, day: 1))], in: store)
        let sam = try store.createTag("Sam", on: [ids[1]])
        XCTAssertEqual(try store.page(.loggedProjects, filter: ListFilter()).tags, [sam])
        let page = try store.page(.loggedProjects, filter: ListFilter(tags: [sam]))
        XCTAssertEqual(page.result.sections.map(\.kind), [.month(LocalDay(year: 2026, month: 4, day: 1))])
        XCTAssertEqual(page.result.rows.map(\.id), [ids[1]])
    }

    func testAProjectRowIsABluePieBoldTitleOutlinedCountAndNotesIcon() throws {
        let w = try world()
        let c = controller(w.store)
        let rome = try cell(c, w.rome)
        XCTAssertTrue(visible(rome.projectPie))
        XCTAssertNil(rome.checkbox.image, "no checkbox is drawn; the pie takes clicks through it (L2)")
        XCTAssertEqual(rome.projectPie.fraction, 2.0 / 3, accuracy: 0.001)
        XCTAssertEqual(rome.projectPie.color, Theme.projectContent, "content area pies are blue")
        let font = try XCTUnwrap(rome.titleLabel.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.bold), "project titles are bold")
        XCTAssertTrue(visible(rome.countBox), "the open count sits in an outlined box after the title")
        XCTAssertEqual(rome.countBox.stringValue, "1")
        XCTAssertTrue(visible(rome.notesIcon))
        let bike = try cell(c, w.bike)
        XCTAssertFalse(visible(bike.countBox), "no box when nothing is open")
        XCTAssertFalse(visible(bike.notesIcon))
        // 框紧跟在标题后面，页面图标在框后面。
        let title = rome.titleLabel.convert(rome.titleLabel.bounds, to: rome)
        let box = rome.countBox.convert(rome.countBox.bounds, to: rome)
        let notes = rome.notesIcon.convert(rome.notesIcon.bounds, to: rome)
        XCTAssertGreaterThan(box.minX, title.maxX)
        XCTAssertLessThan(box.minX - title.maxX, 12)
        XCTAssertGreaterThan(notes.minX, box.maxX)
    }

    func testTheAreaHeaderIsAGreenCube() throws {
        let w = try world()
        let c = controller(w.store)
        let row = try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.kind == .header })
        let header = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: row, makeIfNecessary: true) as? SectionHeaderView)
        XCTAssertEqual(header.style, .container(.area, "家庭"))
        XCTAssertEqual(header.icon.contentTintColor, Theme.areaContent)
    }

    func testOpeningARowAsksToShowTheProject() throws {
        let w = try world()
        let c = controller(w.store)
        var opened: [ViewID] = []
        c.onOpenList = { opened.append($0) }
        c.selectIDs([w.rome])
        XCTAssertTrue(c.perform(commandID: "todo.open"), "Return opens the project, not a card")
        XCTAssertNil(c.expandedIDForTesting)
        XCTAssertEqual(opened, [.project(w.rome)])
    }

    func testTheListFollowsStoreChanges() throws {
        let w = try world()
        let c = controller(w.store)
        let t = try w.store.create(title: "新任务", notes: "", in: .project(w.bike), after: nil)
        XCTAssertEqual(c.modelForTesting.rows.first { $0.id == w.bike }?.projectProgress, ProjectProgress(open: 1, done: 0))
        try w.store.setStatus([t], .completed)
        XCTAssertEqual(c.modelForTesting.rows.first { $0.id == w.bike }?.projectProgress, ProjectProgress(open: 0, done: 1))
        _ = try w.store.createProject("新项目")
        XCTAssertTrue(outline(c).contains("新项目"), "a new project shows up")
    }
}
