// 截图探针（不是测试）：设置 ERRAND_N44_SHOTS=<目录> 才跑。N44 的两件事，浅色、深色各一套：
// speciallist-1-mixed：Show Items 传多项开的特殊列表（任务 + 项目 + 笔记，按给定顺序）；
// speciallist-2-filtered：同一页按两个标签筛选；speciallist-3-empty：成员都不在了的空页；
// multitag-1-one：筛选条上选中一个（和以前一样）；multitag-2-two：⌘-点按加选第二个（交集）；
// multitag-3-overflow：窄窗口，选中的两个都留在条上，其余收进 ···；
// multitag-4-menu：··· 菜单（普通项 + 按住 ⌘ 的加选项）。
// 在和 Errand.app 外观一样的宿主里拍（AppLookHost）；窗口 orderBack，不抢前台。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class SpecialListShotProbe: XCTestCase {
    private let zh = Localizer(languages: ["zh-Hans"])
    private let d = LocalDay(year: 2026, month: 12, day: 28)

    func testCaptureSpecialListAndMultiTag() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_N44_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_N44_SHOTS=<dir>")
        guard AppLookHost.isCurrent else {
            let result = try AppLookHost.run("ErrandAppTests.SpecialListShotProbe", in: Bundle(for: Self.self))
            XCTAssertEqual(result.status, 0, result.output)
            return
        }
        L10n.current = zh
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApplication.shared.appearance = NSAppearance(named: appearance)
            func out(_ step: String) -> String { "\(dir)/errand-\(step)-\(name).png" }
            let lib = try library()
            let main = MainWindowController(store: lib.store, localizer: zh,
                                            dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            let window = try XCTUnwrap(main.window)
            window.setFrame(NSRect(x: 120, y: 160, width: 860, height: 620), display: true)
            window.orderBack(nil)

            // 特殊列表：Show Items 传进来的顺序（项目、任务、笔记混在一起）。
            main.showItems(lib.mixed)
            pause(0.6)
            try shoot(window.windowNumber, to: out("speciallist-1-mixed"))

            main.list.setTagFilters([lib.work, lib.urgent])
            pause(0.5)
            try shoot(window.windowNumber, to: out("speciallist-2-filtered"))

            main.showItems(["no-such-id"])
            pause(0.5)
            try shoot(window.windowNumber, to: out("speciallist-3-empty"))

            // 筛选条：一个 → ⌘-点按加第二个。
            main.show(.anytime)
            pause(0.4)
            let bar = main.headerBar.tagBar
            let workPill = try XCTUnwrap(bar.pills.first { $0.title == "工作" })
            let urgentPill = try XCTUnwrap(bar.pills.first { $0.title == "紧急" })
            workPill.click(additive: false)
            pause(0.5)
            try shoot(window.windowNumber, to: out("multitag-1-one"))
            urgentPill.click(additive: true)
            pause(0.5)
            try shoot(window.windowNumber, to: out("multitag-2-two"))

            window.setFrame(NSRect(x: 120, y: 160, width: 560, height: 620), display: true)
            window.layoutIfNeeded()
            pause(0.5)
            try shoot(window.windowNumber, to: out("multitag-3-overflow"))
            try captureOverflowMenu(of: main, in: window, to: out("multitag-4-menu"))
            window.close()
            pause(0.3)
        }
        NSApp.appearance = nil
    }

    /// ··· 菜单直接弹出来拍（菜单跟踪是模态的，用定时器在弹开后截图再关掉）。
    private func captureOverflowMenu(of main: MainWindowController, in window: NSWindow, to path: String) throws {
        let bar = main.headerBar.tagBar
        let menu = bar.overflowMenu()
        XCTAssertFalse(menu.items.isEmpty, "the window is narrow enough that some tags overflow")
        menu.autoenablesItems = false
        let number = window.windowNumber
        nonisolated(unsafe) let box = Box(menu)
        let shot = Timer(timeInterval: 0.6, repeats: false) { _ in
            box.shot = Result { try Self.capture(number, to: path) }
            MainActor.assumeIsolated { box.menu.cancelTracking() }
        }
        RunLoop.main.add(shot, forMode: .common)
        // 挂在 ··· 按钮下面（内容视图不翻转，bar 翻转：换到它的坐标）。
        let at = bar.convert(NSPoint(x: bar.moreButton.frame.minX, y: bar.moreButton.frame.maxY + 2),
                             to: window.contentView!)
        menu.popUp(positioning: nil, at: at, in: window.contentView!)
        try XCTUnwrap(box.shot, "the menu closed too early").get()
    }

    private final class Box: @unchecked Sendable {
        let menu: NSMenu
        var shot: Result<Void, any Error>?
        init(_ menu: NSMenu) { self.menu = menu }
    }

    private struct Library {
        let store: CoreTaskStore
        let mixed: [TaskID]
        let work: String
        let urgent: String
    }

    private func library() throws -> Library {
        let store = try CoreTaskStore.inMemory(today: d)
        let family = try store.createArea("家庭")
        let rome = try store.createProject("罗马度假", area: family)
        let work = try store.createTag("工作")
        let urgent = try store.createTag("紧急")
        let phone = try store.createTag("电话")
        let travel = try store.createTag("出行")
        let tickets = try store.create(title: "订机票", notes: "靠窗，两个人的", in: .project(rome), after: nil)
        try store.editTags([tickets], add: [travel], remove: [])
        let guide = try store.create(title: "借 Emma 的旅行指南", notes: "", in: .project(rome), after: tickets)
        let packing = try store.createNote(title: "护照号码和订单号", notes: "", in: .project(rome), after: guide)
        let report = try store.create(title: "写周报", notes: "把这一周的进展写清楚", in: .anytime, after: nil)
        try store.editTags([report], add: [work], remove: [])
        let mail = try store.create(title: "回采购的邮件", notes: "", in: .anytime, after: report)
        try store.editTags([mail], add: [work, urgent], remove: [])
        let call = try store.create(title: "给爸妈打电话", notes: "", in: .anytime, after: mail)
        try store.editTags([call], add: [phone], remove: [])
        let haircut = try store.create(title: "理发", notes: "", in: .anytime, after: call)
        try store.editTags([haircut], add: [urgent], remove: [])
        let paper = try store.create(title: "买打印纸", notes: "", in: .anytime, after: haircut)
        let long = try store.createTag("团队周会纪要与行动项")
        try store.editTags([paper], add: [long], remove: [])
        let reading = try store.create(title: "读完季度报告", notes: "", in: .anytime, after: paper)
        try store.editTags([reading], add: [try store.createTag("阅读")], remove: [])
        try store.setDeadline([mail], d.adding(days: 2))
        try store.addChecklist(to: tickets, titles: ["比价", "选座位", "付款"], after: nil)
        // 特殊列表的成员：项目、两个任务、一张笔记，按这个顺序。
        return Library(store: store, mixed: [rome, mail, tickets, packing], work: work, urgent: urgent)
    }

    private func pause(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private func shoot(_ number: Int, to path: String) throws { try Self.capture(number, to: path) }

    private nonisolated static func capture(_ number: Int, to path: String) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-o", "-l", "\(number)", path]
        try task.run()
        task.waitUntilExit()
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), path)
    }
}