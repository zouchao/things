// 截图探针（不是测试）：设置 ERRAND_GETINFO_SHOTS=<目录> 才跑。N26，浅色、深色各一张：
// 1-todo：日志里一个完成的任务，对话框挂在它下面；2-project：打开的项目，挂在大标题下面。
// 在和 Errand.app 外观一样的宿主里拍（AppLookHost）。窗口放在最后面（orderBack），不抢前台。
// 用 cacheDisplay 画窗口内容（锁屏时也画得出来），面板是另一个窗口，按它在屏幕上的位置画上去。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class GetInfoShotProbe: XCTestCase {
    func testCaptureGetInfo() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_GETINFO_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_GETINFO_SHOTS=<dir>")
        guard AppLookHost.isCurrent else {
            let result = try AppLookHost.run("ErrandAppTests.GetInfoShotProbe", in: Bundle(for: Self.self))
            XCTAssertEqual(result.status, 0, result.output)
            return
        }
        L10n.current = Localizer(languages: ["zh-Hans"])
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let store = try CoreTaskStore.inMemory(today: .today())
            let project = try store.createProject("罗马度假")
            var ids: [TaskID] = []
            for title in ["借 Emma 的旅行指南", "订机票", "换欧元", "打包行李"] {
                ids.append(try store.create(title: title, notes: "", in: .project(project), after: ids.last))
            }
            try store.setStatus([ids[1]], .completed)
            try store.archiveCompleted()
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 820, height: 480), display: true)
            window.orderBack(nil)

            func shot(_ step: String) throws {
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                func picture(_ view: NSView) throws -> NSImage {
                    view.layoutSubtreeIfNeeded()
                    let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                    view.cacheDisplay(in: view.bounds, to: rep)
                    let image = NSImage(size: view.bounds.size)
                    image.addRepresentation(rep)
                    return image
                }
                let content = try XCTUnwrap(window.contentView?.superview)
                let base = try picture(content)
                let panel = try XCTUnwrap(main.panelForTesting)
                let dialog = try picture(try XCTUnwrap(panel.contentView))
                let at = panel.frame.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY)
                let out = NSImage(size: content.bounds.size, flipped: false) { rect in
                    base.draw(in: rect)
                    dialog.draw(in: at)
                    return true
                }
                let png = NSBitmapImageRep(data: try XCTUnwrap(out.tiffRepresentation))?.representation(using: .png, properties: [:])
                try XCTUnwrap(png).write(to: URL(fileURLWithPath: "\(dir)/errand-getinfo-\(step)-\(name).png"))
            }

            main.show(.logbook)
            main.list.selectIDs([ids[1]])
            main.handler.perform("todo.get_info")
            try shot("1-todo")
            main.show(.project(project))
            main.handler.perform("todo.get_info")
            try shot("2-project")
            window.close()
        }
    }
}
