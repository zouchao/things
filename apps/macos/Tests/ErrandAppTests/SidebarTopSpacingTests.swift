// N22：收件箱太靠上。Things 3（list-inbox.jpg，新系统；sidebar-project-mac.png，旧系统）红绿灯中心到收件箱行中心
// 是 47–48pt，Errand 原来是 37pt。在真实主窗口上量，底部工具栏显示、隐藏各一次，浅色、深色各一次。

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
final class SidebarTopSpacingTests: XCTestCase {
    func testInboxSitsAsFarBelowTheTrafficLightsAsInThings() throws {
        _ = NSApplication.shared
        let main = MainWindowController(store: try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 18)),
                                        localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        let window = try XCTUnwrap(main.window)
        defer { window.close() }
        window.orderBack(nil)
        let table = main.sidebar.tableForTesting
        let light = try XCTUnwrap(window.standardWindowButton(.closeButton))
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            for toolbar in ["shown", "hidden"] {
                window.layoutIfNeeded()
                let inbox = table.convert(table.rect(ofRow: 0), to: nil)
                let lights = light.convert(light.bounds, to: nil)
                XCTAssertEqual(lights.midY - inbox.midY, 47, accuracy: 1, "\(appearance.rawValue), toolbar \(toolbar)")
                main.toggleToolbar()
            }
        }
    }
}
