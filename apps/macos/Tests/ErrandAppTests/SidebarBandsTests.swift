// N24：侧边栏上下各有一条白边。侧边栏从上到下是同一个底色，列表的上下边距里也是。
// 白边只有 Errand.app 里有，`swift test` 里没有（原因见 AppLookHost），所以检查跑两遍：平常的宿主一遍，
// 和 Errand.app 外观一样的宿主一遍（AppLookTests）。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandSidebar

@MainActor
final class SidebarBandsTests: XCTestCase {
    private func open(projects: Int, height: CGFloat = 480) throws -> (main: MainWindowController, window: NSWindow) {
        _ = NSApplication.shared
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 24))
        for i in 0..<projects { _ = try store.createProject("项目 \(i)") }
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        let window = try XCTUnwrap(main.window)
        window.setContentSize(NSSize(width: 820, height: height))
        window.orderBack(nil)
        window.layoutIfNeeded()
        return (main, window)
    }

    /// 侧边栏最左边一列像素（选中行的灰底、文字、红绿灯都够不着）里，从上往下每一段和底栏颜色不同的 y（点）。
    /// 底栏自己不画，透出的是根视图的 `Theme.sidebar`；和同一张图里的像素比，不用管位图的色彩空间。
    private func strayColors(in main: MainWindowController) throws -> [String] {
        let view = main.sidebar.view
        let content = try XCTUnwrap(view.window?.contentView?.superview)
        content.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: rep)
        let scale = CGFloat(rep.pixelsHigh) / content.bounds.height
        let x = Int(4 * scale)
        let expected = try XCTUnwrap(rep.colorAt(x: x, y: rep.pixelsHigh - Int(SidebarController.barHeight / 2 * scale)))
        let footer = view.convert(NSPoint(x: 0, y: SidebarController.barHeight), to: nil).y
        var runs: [(from: Int, to: Int, color: String)] = []
        for y in 0..<rep.pixelsHigh {
            // 底栏上沿是一条分隔线。
            if abs(content.bounds.height - CGFloat(y) / scale - footer) <= 2 { continue }
            let c = try XCTUnwrap(rep.colorAt(x: x, y: y))
            let off = max(abs(c.redComponent - expected.redComponent), abs(c.greenComponent - expected.greenComponent),
                          abs(c.blueComponent - expected.blueComponent))
            guard off > 0.02 else { continue }
            let color = String(format: "%.2f %.2f %.2f", c.redComponent, c.greenComponent, c.blueComponent)
            if let last = runs.last, last.to == y - 1, last.color == color { runs[runs.count - 1].to = y } else { runs.append((y, y, color)) }
        }
        return runs.map { "y \(CGFloat($0.from) / scale)–\(CGFloat($0.to + 1) / scale): \($0.color)" }
    }

    func testTheSidebarIsOneBackgroundFromTopToBottom() throws {
        for projects in [0, 60] {
            let (main, window) = try open(projects: projects)
            defer { window.close() }
            let table = main.sidebar.tableForTesting
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                window.appearance = NSAppearance(named: appearance)
                main.sidebar.view.displayIfNeeded()
                var sidebar = Theme.sidebar.cgColor
                NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance { sidebar = Theme.sidebar.cgColor }
                XCTAssertEqual(main.sidebar.view.layer?.backgroundColor, sidebar, appearance.rawValue)
                XCTAssertEqual(table.enclosingScrollView?.drawsBackground, false, "only the root view paints")
                for row in [0, table.numberOfRows / 2, table.numberOfRows - 1] {
                    table.scrollRowToVisible(row)
                    XCTAssertEqual(try strayColors(in: main), [], "\(projects) projects, \(appearance.rawValue), at row \(row)")
                }
            }
        }
    }

    /// 滚动时，行一直滑到标题栏下沿和底栏上沿才被切掉，边距里不留空带；滚到底时最后一行离底栏 8pt。
    func testRowsScrollThroughTheInsets() throws {
        let (main, window) = try open(projects: 60)
        defer { window.close() }
        let table = main.sidebar.tableForTesting
        let scroll = try XCTUnwrap(table.enclosingScrollView)
        XCTAssertEqual(scroll.contentView.frame, scroll.bounds)
        table.scrollRowToVisible(table.numberOfRows - 1)
        let last = scroll.convert(table.rect(ofRow: table.numberOfRows - 1), from: table)
        XCTAssertEqual(scroll.isFlipped ? scroll.bounds.maxY - last.maxY : last.minY, 8, accuracy: 0.5)
        XCTAssertEqual(scroll.convert(scroll.bounds, to: main.sidebar.view).minY, SidebarController.barHeight, accuracy: 0.5)
    }

    /// 放得下时不能滚：边距不能让短列表多出一截滚动范围。改窗口大小、重载以后第一行还在原位。
    func testAShortListStaysPut() throws {
        let (main, window) = try open(projects: 0)
        defer { window.close() }
        let table = main.sidebar.tableForTesting
        let clip = try XCTUnwrap(table.enclosingScrollView?.contentView)
        func top() -> CGFloat { window.contentLayoutRect.maxY - table.convert(table.rect(ofRow: 0), to: nil).maxY }
        let before = top()
        clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: 500)).origin)
        XCTAssertEqual(top(), before, accuracy: 0.5, "nothing to scroll")
        window.setContentSize(NSSize(width: 820, height: 700))
        window.layoutIfNeeded()
        XCTAssertEqual(top(), before, accuracy: 0.5, "taller window")
        table.reloadData()
        window.layoutIfNeeded()
        XCTAssertEqual(top(), before, accuracy: 0.5, "reload")
    }

    /// 滚下去再回到第一行：上边距也回来，收件箱在原位。
    func testGoingBackToTheFirstRowRestoresTheTopInset() throws {
        let (main, window) = try open(projects: 60)
        defer { window.close() }
        let table = main.sidebar.tableForTesting
        func top() -> CGFloat { table.convert(table.rect(ofRow: 0), to: nil).maxY }
        let before = top()
        table.scrollRowToVisible(table.numberOfRows - 1)
        XCTAssertGreaterThan(top(), before + 100)
        table.scrollRowToVisible(0)
        XCTAssertEqual(top(), before, accuracy: 0.5)
    }

    /// 出全屏以后上边距重新算（不真的进全屏，那会占用户的屏幕）。
    func testLeavingFullScreenRestoresTheTopInset() throws {
        let (main, window) = try open(projects: 0)
        defer { window.close() }
        let clip = try XCTUnwrap(main.sidebar.tableForTesting.enclosingScrollView?.contentView)
        let before = clip.contentInsets.top
        clip.contentInsets.top = before + 30
        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window)
        XCTAssertEqual(clip.contentInsets.top, before)
        XCTAssertEqual(clip.bounds.minY, -before)
    }

    /// 全屏里没有标题栏、没有红绿灯：收件箱离窗口上沿 10pt，侧边栏还是一整块底色。真的进全屏会占用户的屏幕，
    /// 这里去掉标题栏，安全区和红绿灯跟全屏时一样没有了。
    func testWithoutATitleBarAsInFullScreenTheInboxIsNearTheTop() throws {
        let (main, window) = try open(projects: 60)
        defer { window.close() }
        window.styleMask.remove(.titled)
        window.setContentSize(NSSize(width: 1512, height: 982))
        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: window)
        window.layoutIfNeeded()
        let table = main.sidebar.tableForTesting
        XCTAssertNil(window.standardWindowButton(.closeButton))
        let inbox = table.convert(table.rect(ofRow: 0), to: nil)
        // 平常的宿主里侧边栏是浮着的一块，四周自带 10pt；Errand.app 里没有这一圈。
        let margin = main.sidebar.view.safeAreaInsets.top
        if AppLookHost.isCurrent { XCTAssertEqual(margin, 0) }
        XCTAssertEqual(window.frame.height - inbox.maxY, 10 + margin, accuracy: 0.5)
        for row in [0, table.numberOfRows - 1] {
            table.scrollRowToVisible(row)
            XCTAssertEqual(try strayColors(in: main), [], "at row \(row)")
        }
    }
}
