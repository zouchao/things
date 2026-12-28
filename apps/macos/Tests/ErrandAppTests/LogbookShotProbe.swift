// 截图探针（不是测试）：设置 ERRAND_LOGBOOK_SHOTS=<目录> 才跑。N39，浅色、深色各一张：
// logbook-lognow：还有关闭的项没入日志，第一组上面的按钮；logbook-moreitems：日志一页的末尾。
// 在和 Errand.app 外观一样的宿主里拍（AppLookHost）；窗口放在最后面（orderBack），不抢前台。
// 让窗口自己画进图里，不用 screencapture：锁屏时也能拍。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class LogbookShotProbe: XCTestCase {
    private let zh = Localizer(languages: ["zh-Hans"])
    private let d = LocalDay(year: 2026, month: 12, day: 28)

    func testCaptureTheLogbook() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_LOGBOOK_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_LOGBOOK_SHOTS=<dir>")
        guard AppLookHost.isCurrent else {
            let result = try AppLookHost.run("ErrandAppTests.LogbookShotProbe", in: Bundle(for: Self.self))
            XCTAssertEqual(result.status, 0, result.output)
            return
        }
        L10n.current = zh
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApplication.shared.appearance = NSAppearance(named: appearance)
            let main = MainWindowController(store: try library(), localizer: zh,
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.setFrame(NSRect(x: 120, y: 160, width: 860, height: 620), display: true)
            window.orderBack(nil)
            main.show(.logbook)
            pause(0.6)
            try shoot(window, to: "\(dir)/errand-logbook-lognow-\(name).png")
            let table = try XCTUnwrap(main.list.tableForFocus as? NSTableView)
            table.scrollRowToVisible(table.numberOfRows - 1)
            pause(0.6)
            try shoot(window, to: "\(dir)/errand-logbook-moreitems-\(name).png")
            window.close()
            pause(0.3)
        }
        NSApp.appearance = nil
    }

    private func library() throws -> CoreTaskStore {
        let store = try CoreTaskStore.inMemory(today: d)
        try store.setLogMode(.immediate)
        let family = try store.createArea("家庭"), work = try store.createArea("工作")
        let rome = try store.createProject("罗马度假", area: family), launch = try store.createProject("发布 2.0", area: work)
        let places: [ViewID] = [.project(rome), .anytime, .project(launch), .area(family)]
        let titles = ["回复房东邮件", "给阳台的花浇水", "整理发票", "预约牙医", "核对测试清单", "取干洗的衣服", "订火车票", "备份照片", "写周报", "买打印纸"]
        for i in (0..<140).reversed() {
            let day = d.adding(days: -(i < 2 ? 0 : i < 5 ? 1 : i / 2))
            try store.setToday(day)
            let id = try store.create(title: titles[i % titles.count], notes: "", in: places[i % places.count], after: nil)
            if i == 1 || i == 7 { _ = try store.createTag(i == 1 ? "家里" : "跑腿", on: [id]) }
            try store.setStatus([id], i % 9 == 4 ? .canceled : .completed)
        }
        try store.setToday(d)
        try store.setLogMode(.manual)
        let waiting = try store.create(title: "交电费", notes: "", in: .today, after: nil)
        try store.setStatus([waiting], .completed)
        return store
    }

    private func pause(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private func shoot(_ window: NSWindow, to path: String) throws {
        let view = try XCTUnwrap(window.contentView?.superview)
        let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }
}
