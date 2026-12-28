// 用户报告：窗口总是以最小尺寸打开；最大化再还原后侧边栏不见了。
// 根源是四套机制同时决定窗口尺寸、互相打架（窗口自动保存、启动时手动设尺寸、窄于 760 自动收起侧边栏、
// 列表 720 上限抬高分栏首选尺寸）。现在窗口尺寸只交给 AppKit 的自动保存，侧边栏只交给分栏视图。
// 冒烟测试和正式应用共用 bundle ID 与偏好，所以冒烟时不记忆尺寸。
//
// 窗口自动保存写进 NSUserDefaults.standard（AppKit 不用注入的 defaults），所以每个测试用独有的名字，结束时清掉。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class WindowFrameTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private var autosaveName = ""
    private var opened: [MainWindowController] = []

    override func setUp() {
        super.setUp()
        autosaveName = "ErrandTest.\(UUID().uuidString)"
    }

    override func tearDown() {
        for main in opened { main.window?.close() }
        opened.removeAll()
        UserDefaults.standard.removeObject(forKey: "NSWindow Frame \(autosaveName)")
        UserDefaults.standard.removeObject(forKey: "NSSplitView Subview Frames \(autosaveName).split")
        super.tearDown()
    }

    /// 真正显示窗口并走完一次布局：只在内存里建窗口时，分栏视图的首选尺寸会盖过实际尺寸，测不出真实情况。
    private func open(restoresFrame: Bool = true) throws -> MainWindowController {
        let main = MainWindowController(store: try CoreTaskStore.inMemory(today: d),
                                        localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(),
                                        frameAutosaveName: restoresFrame ? autosaveName : nil)
        opened.append(main)
        main.window?.orderFront(nil)
        main.window?.layoutIfNeeded()
        return main
    }

    private func width(_ main: MainWindowController) throws -> CGFloat {
        try XCTUnwrap(main.window?.frame.width)
    }

    func testFirstLaunchOpensAtTheDefaultSizeWithTheSidebarShown() throws {
        let main = try open()
        XCTAssertEqual(try width(main), MainWindowController.defaultContentSize.width, accuracy: 1)
        XCTAssertFalse(main.isSidebarCollapsed)
    }

    func testAResizedWindowReopensAtTheSameSize() throws {
        let first = try open()
        first.window?.setFrame(NSRect(x: 100, y: 100, width: 1100, height: 700), display: true)
        first.window?.close()
        let second = try open()
        XCTAssertEqual(try width(second), 1100, accuracy: 1, "AppKit autosave restores the size the user left")
    }

    /// 用户报告的根源：启动恢复尺寸时，列表的 720 上限经分栏首选尺寸把窗口压到 720。
    /// 这一刻窗口还没显示，所以要在 open() 之前就检查——显示之后用户设的尺寸会盖过首选尺寸，测不出来。
    func testRestoringAWideWindowIsNotNarrowedByTheListCap() throws {
        // 窗口会被系统限制在屏幕内：恢复宽度取当前屏幕放得下的值，但要明显宽于「列表 720 + 侧边栏 320」，
        // 否则测不出被 720 上限压窄。屏幕太小放不下时跳过。
        let screen = try XCTUnwrap(NSScreen.main?.visibleFrame)
        let target = min(1300, screen.width - 20)
        try XCTSkipIf(target < 1100, "screen too narrow (\(screen.width)pt) to tell a restored width from the 1040 cap")
        UserDefaults.standard.set("0 0 \(Int(target)) \(Int(min(700, screen.height - 20))) 0 0 \(Int(screen.width)) \(Int(screen.height)) ",
                                  forKey: "NSWindow Frame \(autosaveName)")
        let main = MainWindowController(store: try CoreTaskStore.inMemory(today: d),
                                        localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(),
                                        frameAutosaveName: autosaveName)
        opened.append(main)
        main.window?.layoutIfNeeded()
        XCTAssertEqual(try width(main), target, accuracy: 1, "restored width survives layout")
    }

    func testTheListStillCapsAndCenters() throws {
        let main = try open()
        main.window?.setFrame(NSRect(x: 0, y: 0, width: 1400, height: 700), display: true)
        main.window?.layoutIfNeeded()
        XCTAssertEqual(main.list.view.frame.width, ListMetrics.maxWidth, accuracy: 1, "720 of content plus the margins")
    }

    /// 用户报告的路径：最大化再还原后侧边栏没了。以前窄于 760 就由我们的代码收起侧边栏，
    /// 而且收起状态被保存；只要窗口一度被压窄（例如上面那个 720），侧边栏就丢了。
    /// 现在不再由宽度自动收起：除非用户自己隐藏，侧边栏一直在。
    func testTheSidebarIsNotHiddenJustBecauseTheWindowGotNarrow() throws {
        let main = try open()
        main.window?.setFrame(NSRect(x: 0, y: 0, width: 700, height: 600), display: true)
        main.window?.layoutIfNeeded()
        XCTAssertFalse(main.isSidebarCollapsed, "a narrow window keeps the sidebar unless the user hides it")
    }

    func testTheSidebarCanAlwaysBeShownAgainFromTheMenu() throws {
        let main = try open()
        main.toggleSidebar(nil)
        XCTAssertTrue(main.isSidebarCollapsed)
        main.toggleSidebar(nil)
        XCTAssertFalse(main.isSidebarCollapsed, "View ▸ Show Sidebar always brings it back")
    }

    func testSmokeRunsDoNotSaveTheWindowFrame() throws {
        let main = try open(restoresFrame: false)
        main.window?.setFrame(NSRect(x: 0, y: 0, width: 560, height: 420), display: true)
        XCTAssertEqual(main.window?.frameAutosaveName, "", "no autosave name, so nothing reaches the user's preferences")
        XCTAssertNil(UserDefaults.standard.string(forKey: "NSWindow Frame \(autosaveName)"))
    }
}
