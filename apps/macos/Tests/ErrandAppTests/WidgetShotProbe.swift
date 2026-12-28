// 截图探针（不是测试）：设置 ERRAND_WIDGET_SHOTS=<目录> 才跑。N42：桌面小组件的三种尺寸，
// 照 Things 的 Mac 桌面截图（things-widgets-mac-desktop.jpg）摆同样的数据：大＝今天（8 行、所属、
// 右上角 1/8、右下角蓝色 ＋），中＝领域 Family（项目行是进度饼），小＝标签 Errands（4 行、无所属），
// 另有计划的小尺寸（行首星期）、空列表、读不到库，以及中文的大尺寸。
//
// 小组件是 SwiftUI，离屏用 NSHostingView 画；圆角白底是系统给的，探针自己补上。
// 和 Errand.app 一样的外观宿主（AppLookHost）里跑，字体和颜色才和真应用一致（N24）。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandStore
import SwiftUI
import XCTest
@testable import ErrandWidgets

@MainActor
final class WidgetShotProbe: XCTestCase {
    private let today = LocalDay(year: 2026, month: 9, day: 26)

    func testCaptureWidgets() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_WIDGET_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_WIDGET_SHOTS=<dir>")
        guard AppLookHost.isCurrent else {
            let result = try AppLookHost.run("ErrandAppTests.WidgetShotProbe", in: Bundle(for: Self.self))
            XCTAssertEqual(result.status, 0, result.output)
            return
        }
        _ = NSApplication.shared
        let saved = L10n.current
        defer { L10n.current = saved }

        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            L10n.current = Localizer(languages: ["en"])
            let sample = try Sample(today: today)
            try shoot(sample.content(.today, .large), size: .large, appearance: appearance,
                      to: "\(dir)/errand-widget-large-\(name).png")
            try shoot(sample.content(.area(sample.family), .medium), size: .medium, appearance: appearance,
                      to: "\(dir)/errand-widget-medium-\(name).png")
            try shoot(sample.content(.tag(sample.errands), .small), size: .small, appearance: appearance,
                      to: "\(dir)/errand-widget-small-\(name).png")
            try shoot(sample.content(.upcoming, .small), size: .small, appearance: appearance,
                      to: "\(dir)/errand-widget-upcoming-small-\(name).png")
            let empty = try CoreTaskStore.inMemory(today: today)
            try shoot(try WidgetContentBuilder.build(WidgetSelection(view: .today), size: .large, store: empty),
                      size: .large, appearance: appearance, to: "\(dir)/errand-widget-empty-\(name).png")
            try shoot(WidgetContent.unavailable(WidgetSelection(view: .today), size: .large),
                      size: .large, appearance: appearance, to: "\(dir)/errand-widget-unavailable-\(name).png")

            L10n.current = Localizer(languages: ["zh-Hans"])
            let zh = try Sample(today: today, chinese: true)
            try shoot(zh.content(.today, .large), size: .large, appearance: appearance,
                      to: "\(dir)/errand-widget-large-zh-\(name).png")
        }
    }

    private func shoot(_ content: WidgetContent, size: WidgetSize, appearance: NSAppearance.Name,
                       to path: String) throws {
        let side = Self.points(size)
        let card = NSView(frame: NSRect(origin: .zero, size: side))
        card.wantsLayer = true
        card.layer?.cornerRadius = 22
        let look = try XCTUnwrap(NSAppearance(named: appearance))
        card.appearance = look
        look.performAsCurrentDrawingAppearance { card.layer?.backgroundColor = Theme.bg.cgColor }
        let host = NSHostingView(rootView: ErrandWidgetView(content: content, plus: .inbox))
        host.frame = card.bounds
        host.appearance = look
        card.addSubview(host)
        card.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))

        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(side.width * 2),
                                                 pixelsHigh: Int(side.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = side
        look.performAsCurrentDrawingAppearance { card.cacheDisplay(in: card.bounds, to: rep) }
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }

    /// macOS 桌面小组件的三种尺寸（点）。
    private static func points(_ size: WidgetSize) -> NSSize {
        switch size {
        case .small: NSSize(width: 155, height: 155)
        case .medium: NSSize(width: 329, height: 155)
        case .large: NSSize(width: 329, height: 329)
        }
    }

    /// 和 Things 那张桌面截图同样的数据（中文那版换成中文名字）。
    @MainActor
    private final class Sample {
        let store: CoreTaskStore
        let family: String
        let errands: String

        init(today: LocalDay, chinese: Bool = false) throws {
            store = try CoreTaskStore.inMemory(today: today)
            let work = try store.createArea(chinese ? "工作" : "Work")
            family = try store.createArea(chinese ? "家里" : "Family")
            let presentation = try store.createProject(chinese ? "准备演示" : "Prepare Presentation", area: work)
            let trip = try store.createProject(chinese ? "索布尔海滩的暑假" : "Plan Summer Trip to Sauble Beach", area: family)
            let party = try store.createProject(chinese ? "给 Eve 办生日会" : "Throw Birthday Party for Eve", area: family)
            let marathon = try store.createProject(chinese ? "跑马拉松" : "Run a Marathon", area: nil)
            _ = presentation
            // 进度饼要看得出份额（Things 的中尺寸截图里两个项目都填了大半）。
            var done: [String] = []
            for n in 1...3 { done.append(try store.create(title: "Trip step \(n)", notes: "", in: .project(trip), after: nil)) }
            _ = try store.create(title: "Trip step 4", notes: "", in: .project(trip), after: nil)
            for n in 1...2 { done.append(try store.create(title: "Party step \(n)", notes: "", in: .project(party), after: nil)) }
            for n in 1...2 { _ = try store.create(title: "Party todo \(n)", notes: "", in: .project(party), after: nil) }
            try store.setStatus(done, .completed)
            try store.setDeadline([party], today.adding(days: 4))

            let rows: [(String, String, Bool)] = chinese
                ? [("确认周三的电话会", "工作", false), ("安排公司活动的餐饮", "工作", false),
                   ("写完月度报销", "工作", false), ("和 John 过季度数据", "准备演示", false),
                   ("订两间酒店", "索布尔海滩的暑假", false), ("买客房的油漆", "家里", false),
                   ("借 Maria 的旅行指南", "索布尔海滩的暑假", true), ("读一篇营养的文章", "跑马拉松", true)]
                : [("Confirm conference call for Wednesday", "Work", false),
                   ("Organize catering for company event", "Work", false),
                   ("Finish monthly expense report", "Work", false),
                   ("Review quarterly data with John", "Prepare Presentation", false),
                   ("Book two hotel rooms", "Plan Summer Trip to Sauble Beach", false),
                   ("Buy paint for guest room", "Family", false),
                   ("Borrow Maria's travel guide", "Plan Summer Trip to Sauble Beach", true),
                   ("Read article about nutrition", "Run a Marathon", true)]
            var lastInContainer: [String: String] = [:]
            var ids: [String] = []
            var eveningIDs: [String] = []
            for (title, container, evening) in rows {
                let target: ViewID
                switch container {
                case chinese ? "工作" : "Work": target = .area(work)
                case chinese ? "准备演示" : "Prepare Presentation": target = .project(presentation)
                case chinese ? "索布尔海滩的暑假" : "Plan Summer Trip to Sauble Beach": target = .project(trip)
                case chinese ? "家里" : "Family": target = .area(family)
                default: target = .project(marathon)
                }
                let id = try store.create(title: title, notes: "", in: target, after: lastInContainer[target.description])
                lastInContainer[target.description] = id
                ids.append(id)
                if evening { eveningIDs.append(id) }
            }
            try store.setWhen(ids.filter { !eveningIDs.contains($0) }, .on(today, evening: false))
            try store.setWhen(eveningIDs, .on(today, evening: true))
            try store.setDeadline([ids[2]], today)
            try store.setDeadline([ids[5]], today.adding(days: 1))

            // 标签小组件：Things 的 Errands。
            let shopping = [(chinese ? "理发" : "Get a haircut"), (chinese ? "取干洗" : "Pick up dry cleaning"),
                            (chinese ? "相机备用电池" : "Extra camera battery"), (chinese ? "电源适配器" : "Power adapter")]
            var tagged: [String] = []
            var last: String?
            for title in shopping {
                let id = try store.create(title: title, notes: "", in: .anytime, after: last)
                last = id
                tagged.append(id)
            }
            errands = try store.createTag(chinese ? "跑腿" : "Errands", on: tagged)

            // 计划的小组件：行首是星期。
            let plan = [(1, chinese ? "准备面试问题" : "Prepare interview questions"),
                        (1, chinese ? "订晚餐的位子" : "Make reservation for dinner"),
                        (2, chinese ? "买周五的电影票" : "Buy movie tickets for Friday")]
            var previousPlan: String?
            var planIDs: [(String, Int)] = []
            for (offset, title) in plan {
                let id = try store.create(title: title, notes: "", in: .anytime, after: previousPlan)
                previousPlan = id
                planIDs.append((id, offset))
            }
            for offset in Set(planIDs.map(\.1)) {
                try store.setWhen(planIDs.filter { $0.1 == offset }.map(\.0),
                                  .on(today.adding(days: offset), evening: false))
            }
            // 领域里的两条散任务（Things 的 Family 中尺寸下面两行）。
            let tutor = try store.create(title: chinese ? "给 Sally 找数学家教" : "Find a new math tutor for Sally",
                                         notes: "", in: .area(family), after: nil)
            _ = try store.create(title: chinese ? "打电话问后院灯的事" : "Call warehouse about back yard lighting",
                                 notes: "", in: .area(family), after: tutor)
        }

        func content(_ view: ViewID, _ size: WidgetSize) -> WidgetContent {
            (try? WidgetContentBuilder.build(WidgetSelection(view: view), size: size, store: store))
                ?? WidgetContent.unavailable(WidgetSelection(view: view), size: size)
        }
    }
}