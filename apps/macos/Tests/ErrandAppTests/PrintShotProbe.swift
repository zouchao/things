// 截图探针（不是测试）：设置 ERRAND_PRINT_SHOTS=<目录> 才跑。N35：
// print-today、-upcoming、-project-1、-project-2、-search、-logbook：经 NSPrintOperation 存成 PDF，再把那一页画成图（纸上没有深色）；
// print-window-light、-dark：打印窗口，在和 Errand.app 外观一样的宿主里拍（AppLookHost），窗口放在最后面，不抢前台。
// 从不出现系统打印面板，从不送到打印机（savePDF）。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import PDFKit
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class PrintShotProbe: XCTestCase {
    private let zh = Localizer(languages: ["zh-Hans"])
    private let d = LocalDay(year: 2026, month: 12, day: 28)

    func testCapturePrint() throws {
        let dir = ProcessInfo.processInfo.environment["ERRAND_PRINT_SHOTS"] ?? ""
        try XCTSkipIf(dir.isEmpty, "probe only: set ERRAND_PRINT_SHOTS=<dir>")
        guard AppLookHost.isCurrent else {
            let result = try AppLookHost.run("ErrandAppTests.PrintShotProbe", in: Bundle(for: Self.self))
            XCTAssertEqual(result.status, 0, result.output)
            return
        }
        L10n.current = zh
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            NSApplication.shared.appearance = NSAppearance(named: appearance)
            let (store, rome) = try library()
            let main = MainWindowController(store: store, localizer: zh, dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                            defaults: scratchDefaults(), frameAutosaveName: nil)
            main.printRunner = { _, _, _ in XCTFail("the probe never prints") }
            main.window?.setFrame(NSRect(x: 120, y: 160, width: 860, height: 620), display: true)
            main.window?.orderBack(nil)
            func printed() throws -> PrintWindowController {
                main.handler.perform("window.print")
                return try XCTUnwrap(main.printWindow)
            }
            if name == "light" {
                for (view, step, pages) in [(ViewID.today, "today", 1), (.upcoming, "upcoming", 1), (.project(rome), "project", 2)] {
                    main.show(view)
                    try pdf(printed().content, step, pages, dir)
                }
                main.showSearchResults("罗马")
                try pdf(printed().content, "search", 1, dir)
                try logbook(dir)
            }
            main.show(.project(rome))
            let window = try XCTUnwrap(try printed().window)
            window.orderBack(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.6))
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", "\(dir)/errand-print-window-\(name).png"]
            try capture.run()
            capture.waitUntilExit()
            XCTAssertEqual(capture.terminationStatus, 0)
            main.printWindow?.close()
            main.window?.close()
        }
        NSApp.appearance = nil
    }

    /// 日志：今天、昨天、各月；一项取消的，一项有备注和清单，一个项目。
    private func logbook(_ dir: String) throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let home = try store.createArea("家庭")
        func close(_ title: String, _ day: LocalDay, _ status: TaskStatus = .completed, in place: ViewID = .anytime, notes: String = "",
                   list: [String] = []) throws {
            try store.setToday(day)
            let id = try store.create(title: title, notes: notes, in: place, after: nil)
            if !list.isEmpty { try store.addChecklist(to: id, titles: list, after: nil) }
            for item in try store.checklist(of: id) { try store.toggleChecklist(item.id) }
            try store.setStatus([id], status)
        }
        try close("年终总结", LocalDay(year: 2025, month: 12, day: 31))
        try close("交季度税", LocalDay(year: 2026, month: 10, day: 9), in: .area(home), notes: "网上交的，收据在邮箱里。")
        try store.setStatus([try store.createProject("粉刷客厅", area: home)], .completed)
        try close("学织毛衣", d.adding(days: -20), .canceled)
        try close("寄明信片", d.adding(days: -19), list: ["写地址", "贴邮票"])
        try close("修自行车", d.adding(days: -1), in: .area(home))
        try close("买牛奶", d)
        try store.archiveCompleted()
        let main = MainWindowController(store: store, localizer: zh, dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        main.printRunner = { _, _, _ in XCTFail("the probe never prints") }
        main.show(.logbook)
        main.handler.perform("window.print")
        try pdf(XCTUnwrap(main.printWindow).content, "logbook", 1, dir)
        main.printWindow?.close()
        main.window?.close()
    }

    /// 存成 PDF，把前几页画成图（两倍大小）。
    private func pdf(_ document: PrintDocument, _ step: String, _ pages: Int, _ dir: String) throws {
        let info = NSPrintInfo()
        info.paperSize = NSSize(width: 595, height: 842)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("errand-print-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let pdf = try savePDF(PrintPagesView.operation(for: document, options: PrintOptions(), printInfo: info), to: url)
        for n in 0..<pages {
            let page = try XCTUnwrap(pdf.page(at: n), "\(step) has \(pdf.pageCount) pages")
            let size = page.bounds(for: .mediaBox).size
            let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep)).cgContext
            context.scaleBy(x: 2, y: 2)
            context.setFillColor(.white)
            context.fill(CGRect(origin: .zero, size: size))
            page.draw(with: .mediaBox, to: context)
            let name = pages == 1 ? step : "\(step)-\(n + 1)"
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: "\(dir)/errand-print-\(name).png"))
        }
    }

    private func library() throws -> (CoreTaskStore, String) {
        let store = try CoreTaskStore.inMemory(today: d)
        let family = try store.createArea("家庭")
        let rome = try store.createProject("罗马度假", area: family)
        try store.edit(rome, title: nil, notes: "## 行程\n- 3 月 4 日出发，7 日回来\n- 订**靠近火车站**的酒店\n\n护照号码在抽屉里的信封上。")
        try store.setDeadline([rome], LocalDay(year: 2027, month: 3, day: 1))
        _ = try store.createTag("旅行", on: [rome])
        func todo(_ title: String, _ place: ViewID, notes: String = "", list: [String] = [], done: Int = 0, day: Int? = nil,
                  evening: Bool = false, due: Int? = nil, tag: String? = nil) throws -> TaskID {
            let id = try store.create(title: title, notes: notes, in: place, after: nil)
            if !list.isEmpty {
                try store.addChecklist(to: id, titles: list, after: nil)
                for item in try store.checklist(of: id).prefix(done) { try store.toggleChecklist(item.id) }
            }
            if let day { try store.setWhen([id], .on(d.adding(days: day), evening: evening)) }
            if let due { try store.setDeadline([id], d.adding(days: due)) }
            if let tag { _ = try store.createTag(tag, on: [id]) }
            return id
        }
        let plan = try store.createHeading("准备", in: rome)
        _ = try todo("问清楚签证要多久", .project(rome), notes: "打给领事馆，或者看 https://example.com/visa", day: 0)
        let ticket = try todo("订机票", .heading(plan), notes: "直飞，早上出发。\n比较两家的价格，下单之前问一下**行李额**。", day: 0, due: 2, tag: "电脑")
        try store.setReminder([ticket], time: "19:00")
        _ = try todo("收拾行李", .heading(plan), list: ["护照", "充电器和转换插头", "走路穿的鞋", "雨伞"], done: 1, day: 5, tag: "家里")
        _ = try todo("给钥匙找个地方放，请邻居每两天来浇一次花，顺便把信箱里的信拿进来，别让人看出家里没有人", .heading(plan), due: 40)
        let eat = try store.createHeading("想去的地方", in: rome)
        for (i, place) in ["斗兽场", "万神殿", "特雷维喷泉", "西班牙台阶", "梵蒂冈博物馆", "博尔盖塞美术馆", "台伯河西岸", "鲜花广场", "圣天使堡",
                           "真理之口", "阿皮亚古道", "卡拉卡拉浴场", "纳沃纳广场", "人民广场", "戴克里先浴场"].enumerated() {
            _ = try todo(place, .heading(eat), notes: i % 3 == 0 ? "提前在网上买票。\n早上人少。" : "", list: i % 5 == 1 ? ["买票", "拍照"] : [])
        }
        _ = try todo("交水费", .anytime, due: -2, tag: "跑腿")
        let water = try todo("浇花", .area(family))
        try store.setRepeat(water, RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY;BYDAY=MO,TH"))
        _ = try todo("看书", .anytime, day: 0, evening: true)
        _ = try todo("新年早餐", .area(family), day: 4)
        _ = try todo("体检", .anytime, notes: "空腹。", day: 38)
        let done = try todo("买罗马地图", .area(family))
        try store.setStatus([done], .completed)
        try store.archiveCompleted()
        return (store, rome)
    }
}
