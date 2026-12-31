// 截图探针（不是测试）：设置 ERRAND_LONGTITLE_SHOTS=<目录> 才跑。在和 Errand.app 外观一样的宿主里拍
// （AppLookHost，N24）；窗口放在最后面（orderBack），不抢前台。N74，中文、英文，浅色、深色各一张：
// inbox（长标题一行加省略号，下一条完整）、today（带项目名、标签、截止日）、narrow（窗口最窄时）、search（搜索结果页）。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class LongTitleShotProbe: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 29)

    private struct Texts {
        let titles: [String]
        let project: String
        let tag: String
        let query: String
    }

    private let texts: [String: Texts] = [
        "zh-Hans": Texts(titles: ["整理第三季度的客户回访记录并且把其中提到的所有问题分门别类地汇总成一份可以直接发给产品团队的文档然后约时间讨论", "买牛奶",
                                  "整理一下年终总结里关于团队协作、跨部门沟通以及明年预算的那几页，发给大家之前先请财务的同事核对一遍数字", "给妈妈打电话"],
                         project: "年终总结", tag: "办公室", query: "整理"),
        "en": Texts(titles: ["Prepare the quarterly business review deck with updated revenue numbers, churn analysis, and the three customer stories", "Buy milk",
                             "Prepare the agenda for the offsite and ask everyone to add their topics before the end of the week, including the new hires", "Call mom"],
                    project: "Quarterly Review", tag: "Office", query: "Prepare"),
    ]

    private func capture(_ window: NSWindow, to path: String) throws {
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let view = try XCTUnwrap(window.contentView?.superview ?? window.contentView)
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }

    func testCaptureLightAndDark() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_LONGTITLE_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_LONGTITLE_SHOTS=<dir>")
        guard AppLookHost.isCurrent else {
            let result = try AppLookHost.run("ErrandAppTests.LongTitleShotProbe", in: Bundle(for: Self.self))
            XCTAssertEqual(result.status, 0, result.output)
            return
        }
        try FileManager.default.createDirectory(at: URL(fileURLWithPath: dir), withIntermediateDirectories: true)
        _ = NSApplication.shared
        let language = L10n.current
        defer {
            NSApp.appearance = nil
            L10n.current = language
        }
        for (code, text) in texts {
            let localizer = Localizer(languages: [code])
            L10n.current = localizer
            let store = try CoreTaskStore.inMemory(today: d)
            let project = try store.createProject(text.project)
            let tag = try store.createTag(text.tag)
            var last: TaskID?
            for (i, title) in text.titles.enumerated() {
                last = try store.create(title: title, notes: "", in: .inbox, after: last)
                let id = try store.create(title: title, notes: i == 0 ? "n" : "", in: .project(project), after: nil)
                try store.setWhen([id], .on(d, evening: false))
                if i % 2 == 0 {
                    try store.setDeadline([id], d.adding(days: 2))
                    try store.editTags([id], add: [tag], remove: [])
                }
                if i == 2 { try store.setStatus([id], .completed) }
            }
            for (label, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let appearance = try XCTUnwrap(NSAppearance(named: name))
                NSApp.appearance = appearance
                let main = MainWindowController(store: store, localizer: localizer,
                                                dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                                defaults: scratchDefaults(), frameAutosaveName: nil)
                let window = try XCTUnwrap(main.window)
                window.appearance = appearance
                for (shot, view, width) in [("inbox", ViewID.inbox, CGFloat(820)), ("today", .today, 820), ("narrow", .today, 560)] {
                    window.setFrame(NSRect(x: 100, y: 100, width: width, height: 440), display: true)
                    window.orderBack(nil)
                    main.show(view)
                    try capture(window, to: "\(dir)/errand-longtitle-\(shot)-\(code)-\(label).png")
                }
                window.close()
                let model = SearchPageModel(query: text.query, results: try store.fullSearch(text.query), localizer: localizer,
                                            today: d, task: { try? store.task($0) })
                let page = SearchResultsController(model: model, localizer: localizer, onOpen: { _ in })
                let panel = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 520, height: 320), styleMask: [.titled], backing: .buffered, defer: false)
                panel.isReleasedWhenClosed = false
                panel.appearance = appearance
                panel.contentView = page.view
                panel.setContentSize(NSSize(width: 520, height: 320))
                panel.orderBack(nil)
                try capture(panel, to: "\(dir)/errand-longtitle-search-\(code)-\(label).png")
                panel.close()
            }
        }
    }
}
