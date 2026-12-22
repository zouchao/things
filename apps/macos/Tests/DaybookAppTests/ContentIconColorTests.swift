// K3：领域、项目图标的颜色看位置——侧边栏里灰色；内容区（列表标题、分组标题、所有项目、移动菜单）领域是绿色立方体、
// 项目是蓝色进度饼（README §「All Projects」，all-projects-mac.jpg、list-anytime.jpg、move-mac-basics-sheet.jpg）。
// 饼图到处都是真实进度：已完成 / (已完成 + 未完成)，不含已取消（T07）。真实核心 + 真实视图，不需要屏幕。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookQuickFind
import DaybookStore
import XCTest
@testable import DaybookApp
@testable import DaybookList
@testable import DaybookSidebar

@MainActor
final class ContentIconColorTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private var mains: [MainWindowController] = []

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    override func tearDown() {
        mains.forEach { $0.window?.orderOut(nil) }
        mains = []
        super.tearDown()
    }

    private func window(_ store: CoreTaskStore) -> MainWindowController {
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: UserDefaults(suiteName: "daybook.test.\(UUID())")!, frameAutosaveName: nil)
        mains.append(main)
        _ = main.window
        return main
    }

    /// 家庭：罗马度假（3 项完成 1 项、取消 1 项）| 相册（某天，2 项完成 1 项，不在侧边栏）。
    private func world() throws -> (CoreTaskStore, area: String, rome: String, photo: String) {
        let store = try CoreTaskStore.inMemory(today: d)
        let area = try store.createArea("家庭")
        let rome = try store.createProject("罗马度假", area: area)
        var last: TaskID?
        var tasks: [TaskID] = []
        for title in ["订机票", "订酒店", "借指南", "学意大利语"] {
            last = try store.create(title: title, notes: "", in: .project(rome), after: last)
            tasks.append(last!)
        }
        try store.setStatus([tasks[0]], .completed)
        try store.setStatus([tasks[3]], .canceled)
        let photo = try store.createProject("相册", area: area)
        let p1 = try store.create(title: "挑照片", notes: "", in: .project(photo), after: nil)
        _ = try store.create(title: "排版", notes: "", in: .project(photo), after: p1)
        try store.setStatus([p1], .completed)
        try store.setWhen([photo], .someday)
        return (store, area, rome, photo)
    }

    private func srgb(_ color: NSColor?, _ appearance: NSAppearance.Name = .aqua) -> NSColor? {
        guard let color else { return nil }
        var out = color
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance { out = color.usingColorSpace(.sRGB)! }
        return out
    }

    // MARK: 颜色 token

    func testAreaAndProjectColoursDependOnWhereTheyAre() {
        XCTAssertEqual(ListIcon.area.color(in: .sidebar), Theme.listArea)
        XCTAssertEqual(ListIcon.project.color(in: .sidebar), Theme.pie)
        XCTAssertEqual(ListIcon.area.color(in: .content), Theme.areaContent)
        XCTAssertEqual(ListIcon.project.color(in: .content), Theme.projectContent)
        XCTAssertEqual(ListIcon.allProjects.color(in: .content), Theme.projectContent)
        // 别的列表在哪里都是自己的颜色。
        for icon in [ListIcon.inbox, .today, .upcoming, .anytime, .someday, .logbook, .trash] {
            XCTAssertEqual(icon.color(in: .content), icon.color(in: .sidebar), "\(icon)")
        }
        // 内容区：项目蓝、领域绿（Things 截图上取的颜色），侧边栏的灰色是另一个值。
        let blue = srgb(Theme.projectContent)!, green = srgb(Theme.areaContent)!
        XCTAssertGreaterThan(blue.blueComponent, blue.redComponent + 0.3, "projects are blue")
        XCTAssertGreaterThan(green.greenComponent, green.redComponent + 0.1, "areas are green")
        XCTAssertGreaterThan(green.greenComponent, green.blueComponent, "areas are green")
        XCTAssertNotEqual(srgb(Theme.projectContent, .aqua), srgb(Theme.projectContent, .darkAqua))
        XCTAssertNotEqual(srgb(Theme.areaContent, .aqua), srgb(Theme.areaContent, .darkAqua))
    }

    // MARK: 侧边栏：灰色、真实进度

    func testSidebarIconsStayGreyAndPiesShowRealProgress() throws {
        let (store, area, rome, _) = try world()
        let main = window(store)
        let sidebar = main.sidebar
        _ = sidebar.view
        let table = sidebar.tableForTesting
        for (row, r) in sidebar.rowsForTesting.enumerated() {
            guard let item = r.item, let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCellView
            else { continue }
            if item.view == .area(area) {
                XCTAssertEqual(cell.icon.place, .sidebar)
            }
            if item.view == .project(rome) {
                XCTAssertEqual(cell.pie.color, Theme.pie, "sidebar pies are grey")
                XCTAssertEqual(cell.pie.fraction, 1.0 / 3, accuracy: 0.001, "canceled to-dos do not count")
            }
        }
    }

    // MARK: 内容区

    func testListTitlesAreColouredAndTheProjectPieIsRealEvenForSomedayProjects() throws {
        let (store, area, rome, photo) = try world()
        let main = window(store)
        main.show(.area(area))
        XCTAssertEqual(main.titleView.icon.icon, .area)
        XCTAssertEqual(main.titleView.icon.place, .content, "the area title cube is green")
        main.show(.project(rome))
        XCTAssertEqual(main.titleView.pie.color, Theme.projectContent)
        XCTAssertEqual(main.titleView.pie.fraction, 1.0 / 3, accuracy: 0.001)
        // 某天的项目不在侧边栏里，标题的饼照样是真实进度。
        main.show(.project(photo))
        XCTAssertEqual(main.titleView.pie.fraction, 0.5, accuracy: 0.001)
    }

    func testAnytimeGroupHeadersAreAGreenCubeAndABlueRealPie() throws {
        let (store, area, rome, _) = try world()
        _ = try store.create(title: "叫水管工", notes: "", in: .area(area), after: nil)
        let main = window(store)
        main.show(.anytime)
        let list = main.list
        let table = list.tableForTesting
        var seen: [TaskSection.Kind] = []
        for (i, r) in list.modelForTesting.rows.enumerated() where r.kind == .header {
            let header = try XCTUnwrap(table.view(atColumn: 0, row: i, makeIfNecessary: true) as? SectionHeaderView)
            seen.append(r.section)
            switch r.section {
            case .container(.area, _, _):
                XCTAssertFalse(header.icon.isHidden)
                XCTAssertEqual(header.icon.contentTintColor, Theme.areaContent)
                XCTAssertTrue(header.pie.isHidden)
            case .container(.project, let id, _):
                XCTAssertEqual(id, rome)
                XCTAssertTrue(header.icon.isHidden, "the project header draws a pie, not a fixed symbol")
                XCTAssertFalse(header.pie.isHidden)
                XCTAssertEqual(header.pie.color, Theme.projectContent)
                XCTAssertEqual(header.pie.fraction, 1.0 / 3, accuracy: 0.001)
            default: break
            }
        }
        XCTAssertEqual(seen.count, 2, "\(seen)")
    }

    func testMoveMenuShowsBluePiesWithProgressAndGreenCubes() throws {
        let (store, _, rome, _) = try world()
        let model = MoveMenuModel(snapshot: try store.sidebar())
        let row = try XCTUnwrap(model.rows.first { $0.target == .project(rome) })
        XCTAssertEqual(row.progress ?? -1, 1.0 / 3, accuracy: 0.001)
        XCTAssertEqual(MoveMenuListView.iconPlace, .content)
    }

    // MARK: 所有项目

    func testQuickFindAllProjectsOpensTheListWithItsTitleAndIcon() throws {
        let (store, _, rome, _) = try world()
        let main = window(store)
        main.jumpForTesting(.quickJump(.allProjects))
        XCTAssertEqual(main.currentView, .allProjects)
        XCTAssertEqual(main.titleView.label.stringValue, "所有项目")
        XCTAssertEqual(main.titleView.icon.icon, .allProjects)
        XCTAssertFalse(main.titleView.icon.isHidden)
        XCTAssertTrue(main.titleView.pie.isHidden)
        XCTAssertTrue(main.list.rowIDsForTesting.contains(rome))
        XCTAssertEqual(main.listKind, .filtered, "read-only: no new to-dos here")
        // 回车打开项目。
        main.list.selectIDs([rome])
        XCTAssertTrue(main.list.perform(commandID: "todo.open"))
        XCTAssertEqual(main.currentView, .project(rome))
        main.jumpForTesting(.quickJump(.loggedProjects))
        XCTAssertEqual(main.currentView, .loggedProjects)
        XCTAssertEqual(main.titleView.label.stringValue, "已归档项目")
    }

    func testTheAllProjectsIconIsBlueOverlappingCircles() {
        let side = 32
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
            ListIcon.allProjects.image(size: CGFloat(side), place: .content).draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        }
        NSGraphicsContext.restoreGraphicsState()
        var painted = 0, blue = 0
        for x in 0..<side {
            for y in 0..<side {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.5 else { continue }
                painted += 1
                if c.blueComponent > c.redComponent + 0.2 { blue += 1 }
            }
        }
        XCTAssertGreaterThan(painted, 60, "rings are drawn")
        XCTAssertEqual(blue, painted, "all of it is blue")
        // 前面的圆是空心的：中心没有颜色。
        XCTAssertLessThan(rep.colorAt(x: 11, y: side - 1 - 11)?.alphaComponent ?? 1, 0.2)
    }
}
