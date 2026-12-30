// I1：Things 的彩色列表图标（sidebar-icons-colored.jpg）。每个视图对应一个图标和一个颜色 token；
// 颜色是动态的，浅色 / 深色各解析一次；图标是矢量，画的时候才按当时的外观取色（不是固定 CGColor）。
// 不需要屏幕：画进位图里取像素。

import AppKit
import ErrandCommands
import ErrandStore
import XCTest
@testable import ErrandList

@MainActor
final class ListIconsTests: XCTestCase {
    private func srgb(_ color: NSColor, _ appearance: NSAppearance.Name) -> NSColor {
        var out = color
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance { out = color.usingColorSpace(.sRGB)! }
        return out
    }

    func testEachViewMapsToItsIconAndColorToken() {
        let expected: [(ViewID, ListIcon, NSColor)] = [
            (.inbox, .inbox, Theme.listInbox),
            (.today, .today, Theme.listToday),
            (.upcoming, .upcoming, Theme.listUpcoming),
            (.anytime, .anytime, Theme.listAnytime),
            (.someday, .someday, Theme.listSomeday),
            (.logbook, .logbook, Theme.listLogbook),
            (.trash, .trash, Theme.listTrash),
            (.area("a"), .area, Theme.listArea),
            (.project("p"), .project, Theme.pie),
            (.deadlines, .deadlines, Theme.deadlineIcon),
            (.allProjects, .allProjects, Theme.projectContent),
            // N34：平时不在侧边栏里的列表也都有图标。明天在 Things 里就是计划的粉色日历。
            (.tomorrow, .tomorrow, Theme.listUpcoming),
            (.day(LocalDay(year: 2027, month: 1, day: 1)), .day, Theme.listUpcoming),
            (.repeating, .repeating, Theme.onRepeatBadge),
            (.loggedProjects, .loggedProjects, Theme.projectContent),
            (.notes, .notes, Theme.listNotes),
            // N51：Jira 是 Errand 自己的列表，Things 没有对应的图标和颜色。
            (.jira, .jira, Theme.listJira),
            // N65：Teams／日历也是 Errand 自己的列表，图标和设置页那两栏同族（video / calendar）。
            (.teams, .teams, Theme.listTeams),
            (.calendar, .calendar, Theme.listCalendar),
        ]
        for (view, icon, color) in expected {
            XCTAssertEqual(ListIcon(view), icon, "\(view)")
            XCTAssertEqual(icon.color, color, "\(icon) uses its own token")
        }
        XCTAssertEqual(Set(expected.map(\.1)), Set(ListIcon.allCases), "a new list needs a row here")
        XCTAssertNil(ListIcon(.tag("t")), "tag lists have no list icon")
        // 计划、明天、某一天是同一族的日历，所有项目和已归档项目是同一叠圆圈；别的各有各的颜色。
        XCTAssertEqual(Set(ListIcon.allCases.map { ObjectIdentifier($0.color) }).count, ListIcon.allCases.count - 3)
    }

    /// 每个图标都画出了东西，浅色、深色下不一样；除了明天用的就是计划的日历，两两都分得开。
    func testEveryIconIsDrawnAndLooksDifferentFromTheOthers() throws {
        var seen: [Data: ListIcon] = [:]
        for icon in ListIcon.allCases {
            let light = try png(icon, .aqua), dark = try png(icon, .darkAqua)
            XCTAssertNotEqual(light, dark, "\(icon) follows the appearance")
            XCTAssertNotEqual(light, try blank(), "\(icon) is empty")
            if icon == .tomorrow { XCTAssertEqual(light, try png(.upcoming, .aqua)); continue }
            XCTAssertNil(seen[light], "\(icon) looks like \(String(describing: seen[light]))")
            seen[light] = icon
        }
    }

    /// 自己画的图标不出框：最外面一圈没有被裁掉的实心像素。
    func testDrawnIconsStayInsideTheirBox() throws {
        for icon in ListIcon.allCases where icon.symbol == nil {
            let rep = try XCTUnwrap(NSBitmapImageRep(data: try png(icon, .aqua)))
            for i in 0..<32 {
                for (x, y) in [(i, 0), (i, 31), (0, i), (31, i)] {
                    XCTAssertLessThan(rep.colorAt(x: x, y: y)?.alphaComponent ?? 0, 0.6, "\(icon) is cut at \(x),\(y)")
                }
            }
        }
    }

    private func png(_ icon: ListIcon, _ appearance: NSAppearance.Name) throws -> Data {
        try render { NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
            icon.image(size: 32, place: .content).draw(in: NSRect(x: 0, y: 0, width: 32, height: 32))
        } }
    }

    private func blank() throws -> Data { try render {} }

    private func render(_ draw: () -> Void) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    func testMoveDestinationsAndQuickFindListsMapToTheSameIcons() {
        XCTAssertEqual(ListIcon(MoveDestination.inbox), .inbox)
        XCTAssertEqual(ListIcon(MoveDestination.today), .today)
        XCTAssertEqual(ListIcon(MoveDestination.someday), .someday)
        XCTAssertEqual(ListIcon(MoveDestination.trash), .trash)
        XCTAssertEqual(ListIcon(MoveDestination.project("p")), .project)
        XCTAssertEqual(ListIcon(MoveDestination.area("a")), .area)
        for kind in ListKind.allCases where kind != .filtered {
            XCTAssertEqual(ListIcon(kind)?.rawValue, kind.rawValue, "\(kind)")
        }
        XCTAssertNil(ListIcon(ListKind.filtered))
    }

    func testTokensResolveDifferentlyInLightAndDark() {
        for icon in ListIcon.allCases {
            XCTAssertNotEqual(srgb(icon.color, .aqua), srgb(icon.color, .darkAqua), "\(icon) has a dark value")
        }
    }

    /// 画进位图，取图标中心附近一个必然着色的点。
    private func pixel(_ icon: ListIcon, _ appearance: NSAppearance.Name, at point: NSPoint) -> NSColor {
        let side = 32
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
            icon.image(size: CGFloat(side)).draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        }
        NSGraphicsContext.restoreGraphicsState()
        // 位图的行从上往下数
        return rep.colorAt(x: Int(point.x), y: side - 1 - Int(point.y))!.usingColorSpace(.sRGB)!
    }

    func testTheSameImageDrawsInTheColorOfTheCurrentAppearance() throws {
        // J1：取 Things 符号路径里一块实心的地方（四周都在路径内），那里是主色。
        for icon in ListIcon.allCases {
            guard let symbol = icon.symbol else { continue }
            let point = try XCTUnwrap(solidPoint(symbol), "\(icon)")
            let light = pixel(icon, .aqua, at: point)
            let dark = pixel(icon, .darkAqua, at: point)
            XCTAssertGreaterThan(light.alphaComponent, 0.9, "\(icon) is painted at \(point)")
            XCTAssertNotEqual(light, dark, "\(icon) follows the appearance")
            let want = srgb(icon.color, .aqua)
            XCTAssertEqual(light.redComponent, want.redComponent, accuracy: 0.03, "\(icon) red")
            XCTAssertEqual(light.greenComponent, want.greenComponent, accuracy: 0.03, "\(icon) green")
            XCTAssertEqual(light.blueComponent, want.blueComponent, accuracy: 0.03, "\(icon) blue")
        }
    }

    /// 符号路径里一个四周都被填上的点，换算成 32pt 位图的坐标（y 向上）。
    private func solidPoint(_ symbol: ThingsSymbol) -> NSPoint? {
        for y in 3...28 {
            for x in 3...28 {
                let c = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                let ring = [(-0.7, -0.7), (0.7, -0.7), (-0.7, 0.7), (0.7, 0.7), (0, 0)]
                if ring.allSatisfy({ symbol.path.contains(CGPoint(x: c.x + $0.0, y: c.y + $0.1), using: symbol.fillRule) }) {
                    return NSPoint(x: x, y: 31 - y)
                }
            }
        }
        return nil
    }

    func testListIconsAreDrawnFromTheThingsSymbols() {
        // J1：官方符号；项目在侧边栏和标题上是实时进度饼（ProgressPie），垃圾箱 Things 没有符号，都还是自己画的。
        let expected: [ListIcon: ThingsSymbol] = [.inbox: .inbox, .today: .today, .upcoming: .upcoming, .anytime: .anytime,
                                                  .someday: .someday, .logbook: .logbook, .area: .area,
                                                  .deadlines: .deadline, .tomorrow: .upcoming]
        for icon in ListIcon.allCases {
            XCTAssertEqual(icon.symbol, expected[icon], "\(icon)")
        }
        XCTAssertNil(ListIcon.trash.symbol)
        XCTAssertNil(ListIcon.project.symbol)
    }

    func testImagesCarryTheirIconAndAreNotTemplates() {
        let image = ListIcon.upcoming.image(size: 24)
        XCTAssertEqual(ListIcon.icon(of: image), .upcoming)
        XCTAssertEqual(image.size, NSSize(width: 24, height: 24))
        XCTAssertFalse(image.isTemplate, "colored, not tinted")
        XCTAssertNil(ListIcon.icon(of: NSImage(size: NSSize(width: 4, height: 4))))
    }

    func testIconViewShowsTheIconAtItsSize() {
        let view = ListIconView(size: 16)
        view.icon = .anytime
        XCTAssertEqual(view.intrinsicContentSize, NSSize(width: 16, height: 16))
        XCTAssertEqual(ListIcon.icon(of: view.image), .anytime)
        view.icon = nil
        XCTAssertNil(view.image)
    }
}
