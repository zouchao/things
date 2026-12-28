// 截图探针（不是测试）：设置 ERRAND_READPATH_SHOTS=<目录> 才跑。N32，浅色、深色各一张：
// anytime：随时，按领域、项目分组，带筛选条；tagpage：标签页，有自己带标签的、从项目和领域继承的。
// 在和 Errand.app 外观一样的宿主里拍（AppLookHost）。窗口放在最后面（orderBack），用 cacheDisplay 画，锁屏时也画得出来。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class ReadPathShotProbe: XCTestCase {
    func testCaptureAnytimeAndTagPage() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_READPATH_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_READPATH_SHOTS=<dir>")
        guard AppLookHost.isCurrent else {
            let result = try AppLookHost.run("ErrandAppTests.ReadPathShotProbe", in: Bundle(for: Self.self))
            XCTAssertEqual(result.status, 0, result.output)
            return
        }
        L10n.current = Localizer(languages: ["zh-Hans"])
        let store = try CoreTaskStore.inMemory(today: .today())
        let family = try store.createArea("家庭")
        let rome = try store.createProject("罗马度假", area: family)
        let move = try store.createProject("搬家")
        let tags = try ["重要", "跑腿", "电话", "出行"].map { try store.createTag($0) }
        func add(_ title: String, _ list: ViewID, _ own: [Int] = []) throws {
            let id = try store.create(title: title, notes: "", in: list, after: nil)
            if !own.isEmpty { try store.editTags([id], add: own.map { tags[$0] }, remove: []) }
        }
        try add("问 Greg 卡拉 OK 的地方", .anytime, [2])
        try add("取干洗的衣服", .anytime, [1])
        try add("给奶奶打电话", .area(family), [2])
        try add("订机票", .project(rome), [0])
        try add("借 Emma 的旅行指南", .project(rome))
        try add("租车去机场", .project(move), [1, 3])
        try add("打包厨房", .project(move))
        // 项目带「出行」：里面的任务继承，行上不显示，标签页里要有。
        try store.editTags([rome], add: [tags[3]], remove: [])

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.appearance = NSAppearance(named: appearance)
            window.setFrame(NSRect(x: 120, y: 120, width: 820, height: 620), display: true)
            window.orderBack(nil)
            for (shot, list) in [("anytime", ViewID.anytime), ("tagpage", .tag(tags[3]))] {
                main.show(list)
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                let view = try XCTUnwrap(window.contentView?.superview)
                view.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: rep)
                let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: "\(dir)/errand-n32-\(shot)-\(name).png"))
            }
            window.close()
        }
    }
}
