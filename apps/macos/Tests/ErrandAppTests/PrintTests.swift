// N35：文件 › 打印…（Things 的 File › Print）。看纸上有什么（每种列表）、分页不切断一行、打印窗口的选项，
// 并且真的经 NSPrintOperation 存成 PDF 再读回来。测试里从不出现打印面板，也从不送到打印机：
// 每一次运行都先把去向改成存文件（`savePDF`）。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import PDFKit
import XCTest
@testable import ErrandApp
@testable import ErrandList

/// 把一次打印存成 PDF：不显示面板，去向是文件，不是打印机。
@MainActor
func savePDF(_ operation: NSPrintOperation, to url: URL) throws -> PDFDocument {
    operation.printInfo.jobDisposition = .save
    operation.printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
    operation.showsPrintPanel = false
    operation.showsProgressPanel = false
    XCTAssertEqual(operation.printInfo.jobDisposition, .save)
    XCTAssertTrue(operation.run())
    return try XCTUnwrap(PDFDocument(url: url))
}

@MainActor
final class PrintTests: XCTestCase {
    private var main: MainWindowController!
    private var store: CoreTaskStore!
    private var dir: URL!
    private let d = LocalDay(year: 2026, month: 12, day: 18) // 周五
    private static let a4 = NSSize(width: 595, height: 842)

    override func setUp() async throws {
        L10n.current = Localizer(languages: ["zh-Hans"])
        store = try CoreTaskStore.inMemory(today: d)
        main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                    dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                    defaults: scratchDefaults(), frameAutosaveName: nil)
        main.printRunner = { _, _, _ in XCTFail("a test must say what happens to the print job") }
        main.window?.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("errand-print-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        main.printWindow?.close()
        main.window?.close()
        main = nil
        try? FileManager.default.removeItem(at: dir)
        NSApp?.appearance = nil
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    // MARK: 帮手

    /// 打开打印窗口，返回它要打印的内容。
    private func document(_ view: ViewID, file: StaticString = #filePath, line: UInt = #line) throws -> PrintDocument {
        main.show(view)
        main.handler.perform("window.print")
        return try XCTUnwrap(main.printWindow, "⌘P opens the print window", file: file, line: line).content
    }

    /// 每一块写成一行：「# 标题」「- 任务」。
    private func outline(_ document: PrintDocument) -> [String] {
        document.blocks.map {
            switch $0 {
            case .header(let header):
                switch header.style {
                case .day(let number, let detail): "# \(number) \(detail)"
                case .month(let t), .container(_, let t), .openable(_, let t), .evening(let t), .plain(let t), .paused(let t), .list(_, let t): "# \(t)"
                }
            case .item(let item): "- \(item.title)"
            }
        }
    }

    private func item(_ document: PrintDocument, _ title: String, file: StaticString = #filePath, line: UInt = #line) throws -> PrintDocument.Item {
        try XCTUnwrap(document.items.first { $0.title == title }, "\(title) in \(outline(document))", file: file, line: line)
    }

    private func layout(_ document: PrintDocument, _ options: PrintOptions = PrintOptions(), page: NSSize = a4) -> PrintLayout {
        PrintLayout(document: document, options: options, pageSize: page, scale: 1)
    }

    private func pdf(_ document: PrintDocument, _ options: PrintOptions = PrintOptions(), name: String = "out",
                     change: (NSPrintInfo) -> Void = { _ in }) throws -> PDFDocument {
        let info = NSPrintInfo()
        info.paperSize = Self.a4
        let operation = PrintPagesView.operation(for: document, options: options, printInfo: info)
        change(operation.printInfo)
        return try savePDF(operation, to: dir.appendingPathComponent("\(name).pdf"))
    }

    /// PDF 里的文字。苹方的几个字读回来是同形的部首（⽉、⻢、⾥）：换回平常的字再比。
    private func text(_ pdf: PDFDocument) -> String {
        let radicals: [Character: Character] = ["⻢": "马", "⻛": "风", "⻓": "长", "⻚": "页", "⻋": "车", "⻄": "西", "⻆": "角"]
        return String((pdf.string ?? "").precomposedStringWithCompatibilityMapping.map { radicals[$0] ?? $0 }).replacingOccurrences(of: ",", with: "，")
            .replacingOccurrences(of: "， ", with: "，")
    }

    /// PDF 里有没有这几个字；读回来的空格、换行和原文不一样，去掉再比。
    private func has(_ pdf: PDFDocument, _ word: String) -> Bool {
        let squeeze = { (s: String) in s.filter { !$0.isWhitespace } }
        return squeeze(text(pdf)).contains(squeeze(word))
    }

    private func todo(_ title: String, _ view: ViewID, notes: String = "") throws -> TaskID {
        try store.create(title: title, notes: notes, in: view, after: nil)
    }

    // MARK: 每种列表印什么

    func testTodayHasTheEveningGroupAndEachToDosProject() throws {
        let p = try store.createProject("罗马度假")
        let ticket = try todo("订机票", .project(p))
        let milk = try todo("买牛奶", .anytime)
        let read = try todo("看书", .anytime)
        let late = try todo("交水费", .anytime)
        try store.setWhen([ticket, milk], .on(d, evening: false))
        try store.setWhen([read], .on(d, evening: true))
        try store.setDeadline([late], d.adding(days: -2))
        try store.setReminder([ticket], time: "19:00")

        let doc = try document(.today)
        XCTAssertEqual(doc.title, "今天")
        XCTAssertEqual(doc.icon, .today)
        let lines = outline(doc)
        XCTAssertEqual(lines.suffix(2), ["# 今晚", "- 看书"])
        XCTAssertEqual(Set(lines.dropLast(2)), ["- 订机票", "- 买牛奶", "- 交水费"], "overdue to-dos are in Today")
        XCTAssertEqual(try item(doc, "订机票").row.containerTitle, "罗马度假")
        XCTAssertEqual(try item(doc, "订机票").row.reminderTime, "19:00")
        XCTAssertEqual(try item(doc, "交水费").deadline, .init(text: "周三 12月16日", isDue: true), "the date itself, not 'overdue'")

        let paper = try pdf(doc)
        for word in ["今天", "今晚", "订机票", "罗马度假", "19:00", "周三 12月16日", "2026年12月18日 周五"] {
            XCTAssertTrue(has(paper, word), "\(word) in \(text(paper))")
        }
    }

    /// 3.21.6：「Upcoming's section headers would not appear」。
    func testUpcomingHasItsDayAndMonthHeaders() throws {
        let a = try todo("取票", .anytime), b = try todo("新年早餐", .anytime), c = try todo("开会", .anytime)
        try store.setWhen([c], .on(d.adding(days: 3), evening: false))
        try store.setWhen([a], .on(d.adding(days: 1), evening: false))
        try store.setWhen([b], .on(LocalDay(year: 2027, month: 1, day: 20), evening: false))
        let doc = try document(.upcoming)
        let lines = outline(doc)
        XCTAssertEqual(lines, ["# 19 明天", "- 取票", "# 21 周一", "- 开会", "# 2027年1月", "- 新年早餐"])
        let paper = try pdf(doc)
        for word in ["19", "明天", "取票", "21", "周一", "开会", "2027年1月", "新年早餐"] { XCTAssertTrue(has(paper, word), "\(word) in \(text(paper))") }
    }

    func testAProjectHasItsDatesTagsNotesAndHeadings() throws {
        let p = try store.createProject("罗马度假")
        try store.edit(p, title: nil, notes: "护照在抽屉里\n**早点**订酒店")
        try store.setWhen([p], .on(d, evening: false))
        try store.setDeadline([p], d.adding(days: 6))
        _ = try store.createTag("旅行", on: [p])
        let h = try store.createHeading("准备", in: p)
        _ = try todo("订机票", .heading(h))
        _ = try todo("问签证", .project(p))

        let doc = try document(.project(p))
        XCTAssertEqual(doc.title, "罗马度假")
        XCTAssertEqual(doc.icon, .project)
        XCTAssertEqual(doc.notes, "护照在抽屉里\n**早点**订酒店", "1.1.3: project notes included")
        XCTAssertEqual(doc.details, [.when(.today, "今天", reminder: nil), .deadline(.init(text: "周四 12月24日", isDue: false)), .tags(["旅行"])])
        XCTAssertEqual(outline(doc), ["- 问签证", "# 准备", "- 订机票"])
        guard case .header(let header)? = doc.blocks.dropFirst().first else { return XCTFail() }
        XCTAssertTrue(header.isHeading, "headings are blue, as on screen")
        let paper = try pdf(doc)
        for word in ["罗马度假", "周四 12月24日", "旅行", "护照在抽屉里", "准备", "订机票"] { XCTAssertTrue(has(paper, word), "\(word) in \(text(paper))") }
    }

    /// 3.21.6：「checklist items rendered incorrectly」。
    func testChecklistsArePrintedItemByItem() throws {
        let a = try todo("收拾行李", .anytime, notes: "两个箱子")
        try store.addChecklist(to: a, titles: ["护照", "充电器", "一双鞋"], after: nil)
        try store.toggleChecklist(try store.checklist(of: a)[1].id)
        let doc = try document(.anytime)
        let printed = try item(doc, "收拾行李")
        XCTAssertEqual(printed.checklist.map(\.title), ["护照", "充电器", "一双鞋"])
        XCTAssertEqual(printed.checklist.map(\.isDone), [false, true, false])
        XCTAssertEqual(layout(doc).pages[0].lines.filter { $0.block == doc.blocks.firstIndex(of: .item(printed)) }.map(\.text),
                       ["收拾行李", "两个箱子", "护照", "充电器", "一双鞋"], "notes, then one line for each checklist item")
        let paper = try pdf(doc)
        for word in ["两个箱子", "护照", "充电器", "一双鞋"] { XCTAssertTrue(has(paper, word), "\(word) in \(text(paper))") }
    }

    /// 计划里的每一期印的是模板的清单（那一期还没有自己的）。
    func testAForecastPrintsItsTemplatesChecklist() throws {
        let t = try todo("例会", .anytime)
        try store.addChecklist(to: t, titles: ["读纪要"], after: nil)
        try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY;BYDAY=MO"))
        let doc = try document(.upcoming)
        XCTAssertNotNil(CoreTaskStore.forecastKey(try item(doc, "例会").id))
        XCTAssertEqual(try item(doc, "例会").checklist.map(\.title), ["读纪要"])
    }

    /// 3.21.6：「inherited tags included」。
    func testOnlyAnItemsOwnTagsArePrinted() throws {
        let area = try store.createArea("家庭")
        let p = try store.createProject("罗马度假", area: area)
        let a = try todo("订机票", .project(p))
        _ = try store.createTag("旅行", on: [p])
        _ = try store.createTag("跑腿", on: [a])
        for view in [ViewID.anytime, .project(p)] {
            XCTAssertEqual(try item(try document(view), "订机票").row.tagTitles, ["跑腿"], "\(view)")
        }
        XCTAssertFalse(has(try pdf(try document(.anytime)), "旅行"))
    }

    /// 「Entire List」：随时里「显示另外 N 项」只是屏幕上放不下，纸上全有；用户藏起来的以后的项不印。
    func testFoldedRowsArePrintedAndHiddenOnesAreNot() throws {
        let p = try store.createProject("罗马度假")
        for i in 1...6 { _ = try todo("第\(i)件", .project(p)) }
        XCTAssertEqual(try document(.anytime).items.count, 6)
        XCTAssertEqual(outline(try document(.anytime)).filter { $0.hasPrefix("#") }, ["# 罗马度假"])

        let later = try todo("以后的", .project(p))
        try store.setWhen([later], .on(d.adding(days: 30), evening: false))
        try store.setHideLater(true)
        XCTAssertEqual(try document(.project(p)).items.count, 6)
        try store.setHideLater(false)
        XCTAssertEqual(try document(.project(p)).items.count, 7)
        XCTAssertEqual(try item(try document(.project(p)), "以后的").row.dateChip, "1月17日")
    }

    /// 项目页打开了「显示已归档的项」：屏幕上那一行开关把它们和最后一个分组隔开，纸上是「日志」标题。没打开就不印。
    func testShownLoggedItemsGetTheirOwnHeader() throws {
        let p = try store.createProject("罗马度假")
        let h = try store.createHeading("准备", in: p)
        _ = try todo("订机票", .heading(h))
        let done = try todo("办护照", .project(p))
        try store.setStatus([done], .completed)
        try store.archiveCompleted()
        XCTAssertEqual(outline(try document(.project(p))), ["# 准备", "- 订机票"])
        main.list.toggle(try XCTUnwrap(main.list.modelForApp.rows.first { $0.toggle == .logged }))
        main.list.selectIDs([done])
        main.handler.perform("window.print")
        let window = try XCTUnwrap(main.printWindow)
        XCTAssertEqual(outline(window.content), ["# 准备", "- 订机票", "# 日志", "- 办护照"])
        window.choose(scope: .selected)
        XCTAssertEqual(outline(window.content), ["# 日志", "- 办护照"])
    }

    func testATagFilterPrintsOnlyWhatIsShownAndSaysSo() throws {
        let a = try todo("取包裹", .anytime)
        _ = try todo("写信", .anytime)
        let tag = try store.createTag("跑腿", on: [a])
        main.show(.anytime)
        main.list.setTagFilter(tag)
        main.handler.perform("window.print")
        let doc = try XCTUnwrap(main.printWindow).content
        XCTAssertEqual(outline(doc), ["- 取包裹"])
        XCTAssertEqual(doc.details, [.filter("标签：跑腿")])
    }

    func testWhatStandsInForTheCheckbox() throws {
        _ = try todo("开着", .someday)
        let done = try todo("做完的", .someday)
        _ = try store.createProject("学琴", area: nil, when: .someday)
        _ = try store.createNote(title: "想法", notes: "", in: .someday, after: nil)
        try store.setStatus([done], .completed)
        let doc = try document(.someday)
        XCTAssertEqual(try item(doc, "开着").glyph, .checkbox(.open, dashed: true))
        XCTAssertEqual(try item(doc, "学琴").glyph, .project(0, closed: false, dashed: true))
        XCTAssertEqual(try item(doc, "想法").glyph, .note)
        try store.archiveCompleted()
        XCTAssertEqual(try item(try document(.logbook), "做完的").glyph, .checkbox(.completed, dashed: false))
    }

    // MARK: 日志（N34c 的分组和行）

    /// 在 `day` 那天完成（或取消）一个新任务。
    private func close(_ title: String, _ day: LocalDay, _ status: TaskStatus = .completed, in place: ViewID = .anytime,
                       notes: String = "") throws {
        try store.setToday(day)
        try store.setStatus([try todo(title, place, notes: notes)], status)
        try store.archiveCompleted()
        try store.setToday(d)
    }

    func testTheLogbookIsPrintedByTodayYesterdayAndMonths() throws {
        for (title, day) in [("年终总结", LocalDay(year: 2025, month: 12, day: 31)), ("交季度税", LocalDay(year: 2026, month: 10, day: 9)),
                             ("寄明信片", LocalDay(year: 2026, month: 12, day: 2)), ("修自行车", d.adding(days: -1)), ("买牛奶", d)] {
            try close(title, day)
        }
        let doc = try document(.logbook)
        XCTAssertEqual(outline(doc), ["# 今天", "- 买牛奶", "# 昨天", "- 修自行车", "# 12月", "- 寄明信片", "# 10月", "- 交季度税",
                                      "# 2025年12月", "- 年终总结"])
        XCTAssertEqual(doc.items.map(\.row.closedDate), ["今天", "12月17日", "12月2日", "10月9日", "2025年12月31日"])
        for case .header(let header) in doc.blocks {
            guard case .plain = header.style else { return XCTFail("\(header)") }
        }
        let paper = try pdf(doc)
        for word in ["昨天", "2025年12月31日"] { XCTAssertTrue(has(paper, word), word) }
    }

    /// 已归档项目按月分组，行和日志一样；完成了的项目自己的页上，已归档的项也写完成日。
    func testLoggedProjectsAndAClosedProjectPrintTheirClosingDates() throws {
        try store.setToday(LocalDay(year: 2026, month: 10, day: 9))
        let p = try store.createProject("罗马度假")
        try store.setStatus([try todo("订机票", .project(p))], .completed)
        try store.setStatus([p], .completed)
        try store.archiveCompleted()
        try store.setToday(d)
        let list = try document(.loggedProjects)
        XCTAssertEqual(outline(list), ["# 10月", "- 罗马度假"])
        XCTAssertEqual(list.items.map(\.row.closedDate), ["10月9日"])
        XCTAssertEqual(try item(try document(.project(p)), "订机票").row.closedDate, "10月9日")
    }

    /// 纸上量：标题前是蓝字的日期，没有灰底；标题是正文色，只有取消的划线；领域名、备注和标题对齐，不在日期下面。
    func testLoggedRowsLookOnPaperAsInTheLogbook() throws {
        L10n.current = Localizer(languages: ["en"])
        let day = LocalDay(year: 2026, month: 10, day: 9)
        try close("Quarter      taxes", day, in: .area(try store.createArea("Office")), notes: "Paid online")
        try close("Dropped      sweater", day, .canceled)
        let page = try XCTUnwrap(try pdf(try document(.logbook)).page(at: 0))
        let rep = try bitmap(page)
        let taxes = try words("Quarter", "taxes", page), dropped = try words("Dropped", "sweater", page)

        let date = try bounds("Oct 9", page)
        XCTAssertGreaterThan(ink(rep, date) { $0.blueComponent - $0.redComponent > 0.35 }, 20, "blue date")
        XCTAssertEqual(ink(rep, date.insetBy(dx: -3, dy: 0).divided(atDistance: 2, from: .minXEdge).slice) { $0.brightnessComponent < 0.98 }, 0,
                       "no grey chip behind it")
        XCTAssertGreaterThan(taxes.0.minX, date.maxX)
        XCTAssertGreaterThan(ink(rep, taxes.0) { $0.brightnessComponent < 0.35 }, 20, "the title has the colour of normal text")
        XCTAssertEqual(ink(rep, gap(taxes)) { $0.brightnessComponent < 0.9 }, 0, "completed: not struck through")
        XCTAssertGreaterThan(ink(rep, gap(dropped)) { $0.brightnessComponent < 0.9 }, 5, "canceled: struck through")
        for below in ["Office", "Paid online"] {
            XCTAssertEqual(try bounds(below, page).minX, taxes.0.minX, accuracy: 1.5, below)
        }
    }

    /// 完成了还没归档的照旧灰字、划线；项目页里已归档的是灰字、不划线（N34c）。
    func testOnlyLoggedRowsLoseTheirLine() throws {
        let p = try store.createProject("Trip")
        let logged = try todo("Logged      one", .project(p)), waiting = try todo("Waiting      one", .project(p))
        _ = try todo("Open", .project(p))
        try store.setStatus([logged], .completed)
        try store.archiveCompleted()
        try store.setLogMode(.manual)
        try store.setStatus([waiting], .completed)
        main.show(.project(p))
        main.list.toggle(try XCTUnwrap(main.list.modelForApp.rows.first { $0.toggle == .logged }))
        main.handler.perform("window.print")
        let page = try XCTUnwrap(try pdf(try XCTUnwrap(main.printWindow).content).page(at: 0))
        let rep = try bitmap(page)
        let struck = { (ink: Int) in ink > 5 }
        XCTAssertTrue(struck(ink(rep, gap(try words("Waiting", "one", page))) { $0.brightnessComponent < 0.9 }))
        let title = try words("Logged", "one", page)
        XCTAssertFalse(struck(ink(rep, gap(title)) { $0.brightnessComponent < 0.9 }))
        XCTAssertEqual(ink(rep, title.0) { $0.brightnessComponent < 0.35 }, 0, "grey, as on screen")
    }

    /// PDF 里几个字的位置（纸的坐标，原点在左下角）。
    private func bounds(_ text: String, _ page: PDFPage, file: StaticString = #filePath, line: UInt = #line) throws -> NSRect {
        let range = ((page.string ?? "") as NSString).range(of: text)
        let selection = range.location == NSNotFound ? nil : page.selection(for: range)
        return try XCTUnwrap(selection, "\(text) in \(page.string ?? "")", file: file, line: line).bounds(for: page)
    }

    /// 标题的头一个词，和它后面最近的 `last`。
    private func words(_ first: String, _ last: String, _ page: PDFPage) throws -> (NSRect, NSRect) {
        let all = (page.string ?? "") as NSString
        let a = all.range(of: first)
        let b = all.range(of: last, range: NSRange(location: min(NSMaxRange(a), all.length), length: max(all.length - NSMaxRange(a), 0)))
        XCTAssertNotEqual(b.location, NSNotFound, "\(first) \(last) in \(all)")
        return (try bounds(first, page), try XCTUnwrap(page.selection(for: b)).bounds(for: page))
    }

    /// 两个词之间的空白：有墨就是划了线。
    private func gap(_ words: (NSRect, NSRect)) -> NSRect {
        NSRect(x: words.0.maxX + 2, y: words.0.minY, width: words.1.minX - words.0.maxX - 4, height: words.0.height)
    }

    private func ink(_ rep: NSBitmapImageRep, _ rect: NSRect, where test: (NSColor) -> Bool) -> Int {
        let scale = CGFloat(rep.pixelsHigh) / Self.a4.height
        var count = 0
        for y in Int((Self.a4.height - rect.maxY) * scale)..<Int((Self.a4.height - rect.minY) * scale) {
            for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) { if let c = rep.colorAt(x: x, y: y), test(c) { count += 1 } }
        }
        return count
    }

    // MARK: 搜索结果（3.13.12：「printing from search results」）

    private func search(_ query: String) throws -> SearchResultsController {
        main.showSearchResults(query)
        return try XCTUnwrap(main.popoverControllerForTesting as? SearchResultsController)
    }

    func testSearchResultsPrintWithTheirNotesChecklistsAndPlace() throws {
        let p = try store.createProject("罗马度假")
        let a = try todo("订机票", .project(p), notes: "罗马往返")
        try store.addChecklist(to: a, titles: ["选座"], after: nil)
        let done = try todo("罗马地图", .anytime)
        try store.setStatus([done], .completed)
        try store.archiveCompleted()
        _ = try todo("无关", .anytime)

        main.show(.today)
        _ = try search("罗马")
        main.handler.perform("window.print")
        let doc = try XCTUnwrap(main.printWindow).content
        XCTAssertEqual(doc.title, "搜索：罗马")
        XCTAssertEqual(Set(doc.items.map(\.title)), ["罗马度假", "订机票", "罗马地图"])
        XCTAssertEqual(try item(doc, "订机票").notes, "罗马往返")
        XCTAssertEqual(try item(doc, "订机票").checklist.map(\.title), ["选座"])
        XCTAssertEqual(try item(doc, "订机票").row.containerTitle, "罗马度假")
        XCTAssertEqual(try item(doc, "罗马地图").glyph, .checkbox(.completed, dashed: false))
        XCTAssertEqual(try item(doc, "罗马地图").row.closedDate, "今天", "when it was completed, as in the Logbook")
        XCTAssertNil(try item(doc, "罗马地图").row.dateChip, "one date, not two")
        XCTAssertFalse(try XCTUnwrap(main.printWindow).canPrintSelection)
        XCTAssertTrue(has(try pdf(doc), "选座"))
    }

    /// 结果页是另一个面板，它是 key 时菜单不替它路由按键：⌘P 由结果页交给窗口。
    func testCommandPInTheResultsPagePrintsTheResults() throws {
        _ = try todo("订机票", .anytime)
        let page = try search("机票")
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                                   windowNumber: page.view.window?.windowNumber ?? 0, context: nil, characters: "p",
                                                   charactersIgnoringModifiers: "p", isARepeat: false, keyCode: 35))
        XCTAssertTrue(page.view.performKeyEquivalent(with: event))
        XCTAssertEqual(main.printWindow?.content.title, "搜索：机票")
    }

    // MARK: 什么时候置灰

    func testPrintIsDisabledForAnEmptyList() throws {
        func reason() -> DisabledReason? { main.dispatcher.disabledReason(for: "window.print", in: main.focusContext) }
        for view in [ViewID.inbox, .today, .upcoming, .logbook, .trash] {
            main.show(view)
            XCTAssertEqual(reason(), .nothingToPrint, "\(view)")
        }
        let p = try store.createProject("罗马度假")
        main.show(.project(p))
        XCTAssertEqual(reason(), .nothingToPrint)
        try store.edit(p, title: nil, notes: "只有备注")
        main.show(.inbox)
        main.show(.project(p))
        XCTAssertNil(reason(), "a project's notes are worth a page")
        _ = try todo("a", .inbox)
        main.show(.inbox)
        XCTAssertNil(reason())
        try store.delete([try XCTUnwrap(main.list.modelForApp.taskRows.first?.id)])
        main.handler.perform("todo.create")
        XCTAssertEqual(reason(), .nothingToPrint, "a new to-do without a word in it")
        _ = try todo("b", .inbox)
        main.show(.inbox)
        XCTAssertNil(reason())
        _ = try search("没有这个")
        XCTAssertEqual(reason(), .nothingToPrint, "the results page is empty, whatever the list behind it holds")
    }

    /// 正在卡片里打的字先存下来，再打印。
    func testWhatIsBeingTypedIsPrinted() throws {
        let a = try todo("a", .anytime)
        main.show(.anytime)
        main.list.selectIDs([a])
        main.list.expandCard(a)
        main.list.updateDraftForApp(title: "改过的")
        main.handler.perform("window.print")
        XCTAssertEqual(main.printWindow.map { outline($0.content) }, ["- 改过的"])
    }

    // MARK: 选项

    func testScopeSelectedItemsKeepsOnlyTheirHeaders() throws {
        let p = try store.createProject("罗马度假"), q = try store.createProject("装修")
        try store.edit(p, title: nil, notes: "项目备注")
        let a = try todo("订机票", .project(p))
        _ = try todo("订酒店", .project(p))
        _ = try todo("选地板", .project(q))
        main.show(.anytime)
        main.list.selectIDs([a])
        main.handler.perform("window.print")
        let window = try XCTUnwrap(main.printWindow)
        XCTAssertTrue(window.canPrintSelection)
        XCTAssertEqual(window.content.items.count, 3, "Entire List first, as Things' article sets it")
        window.choose(scope: .selected)
        XCTAssertEqual(outline(window.content), ["# 罗马度假", "- 订机票"])
        window.choose(scope: .entireList)
        XCTAssertEqual(window.content.items.count, 3)
    }

    func testNotesFullEightLinesOrNone() throws {
        let long = (1...12).map { "第\($0)行" }.joined(separator: "\n")
        _ = try todo("写报告", .anytime, notes: long)
        let doc = try document(.anytime)
        func lines(_ notes: PrintOptions.Notes) -> [String] {
            layout(doc, PrintOptions(notes: notes)).pages.flatMap(\.lines).filter { $0.block == 0 }.map(\.text)
        }
        XCTAssertEqual(lines(.full), ["写报告"] + (1...12).map { "第\($0)行" })
        XCTAssertEqual(lines(.lines), ["写报告"] + (1...8).map { "第\($0)行" } + ["…"], "the cut is visible")
        XCTAssertEqual(lines(.none), ["写报告"])
    }

    func testTextSizeChangesHowMuchFitsOnAPage() throws {
        for i in 1...100 { _ = try todo("第\(i)件", .anytime) }
        let doc = try document(.anytime)
        let counts = [PrintOptions.TextSize.small, .medium, .large].map { layout(doc, PrintOptions(textSize: $0)).pages.count }
        XCTAssertLessThan(counts[0], counts[2])
        XCTAssertEqual(counts, counts.sorted())
    }

    // MARK: 分页

    /// 长短不一的一百来项：每项整个在一页上，都在页边距里，不重叠；分组标题不会单独留在页底。
    func testAPageBreakNeverCutsARowNorLeavesAHeaderBehind() throws {
        for g in 1...12 {
            let p = try store.createProject("项目\(g)")
            for i in 1...(g % 5 + 1) {
                let id = try todo("任务 \(g)-\(i) " + String(repeating: "很长的标题", count: (g * i) % 14), .project(p),
                                  notes: (0..<((g + i * 3) % 9)).map { "备注第 \($0) 行" }.joined(separator: "\n"))
                if i % 2 == 0 { try store.addChecklist(to: id, titles: (0..<(g % 6)).map { "清单 \($0)" }, after: nil) }
            }
        }
        let doc = try document(.anytime)
        for size in PrintOptions.TextSize.allCases {
            let layout = layout(doc, PrintOptions(textSize: size))
            XCTAssertGreaterThan(layout.pages.count, 2)
            var pagesOfBlock: [Int: Set<Int>] = [:]
            for (n, page) in layout.pages.enumerated() {
                var bottom = layout.contentRect.minY
                for line in page.lines {
                    XCTAssertGreaterThanOrEqual(line.frame.minY, bottom - 0.01, "lines do not overlap")
                    XCTAssertLessThanOrEqual(line.frame.maxY, layout.contentRect.maxY + 0.01, "inside the margins")
                    bottom = line.frame.maxY
                    if let block = line.block { pagesOfBlock[block, default: []].insert(n) }
                }
                if let last = page.lines.last?.block, case .header = doc.blocks[last] { XCTFail("page \(n + 1) ends with a header") }
            }
            XCTAssertEqual(pagesOfBlock.count, doc.blocks.count, "every block is printed")
            XCTAssertTrue(pagesOfBlock.values.allSatisfy { $0.count == 1 }, "every row is whole on one page")
        }
    }

    /// 一页也放不下的备注只能断开：断在两行之间，一行不少、一行不重。
    func testNotesLongerThanAPageBreakBetweenLines() throws {
        let expected = (1...150).map { "第\($0)行" }
        _ = try todo("开头", .anytime)
        _ = try todo("长备注", .anytime, notes: expected.joined(separator: "\n"))
        let doc = try document(.anytime)
        let layout = layout(doc)
        XCTAssertGreaterThan(layout.pages.count, 2)
        let lines = layout.pages.flatMap(\.lines).map(\.text)
        XCTAssertEqual(lines.filter { $0.hasPrefix("第") }, expected)
        for page in layout.pages { XCTAssertTrue(page.lines.allSatisfy { $0.frame.maxY <= layout.contentRect.maxY + 0.01 }) }
        XCTAssertEqual(try pdf(doc).pageCount, layout.pages.count)
    }

    // MARK: PDF

    func testEachPageHasTheDateTheListAndItsNumber() throws {
        for i in 1...80 { _ = try todo("第\(i)件", .anytime) }
        let doc = try document(.anytime)
        let pdf = try pdf(doc)
        XCTAssertEqual(pdf.pageCount, layout(doc).pages.count)
        XCTAssertGreaterThan(pdf.pageCount, 1)
        for n in 0..<pdf.pageCount {
            let page = try XCTUnwrap(pdf.page(at: n)), single = PDFDocument()
            single.insert(page.copy() as! PDFPage, at: 0)
            XCTAssertEqual(page.bounds(for: .mediaBox).size, Self.a4)
            XCTAssertTrue(has(single, "随时"), "page \(n + 1): \(text(single).prefix(60))")
            XCTAssertTrue(has(single, "2026年12月18日 周五"), "page \(n + 1)")
            XCTAssertTrue(has(single, "第 \(n + 1) 页，共 \(pdf.pageCount) 页"), "page \(n + 1)")
        }
        for i in 1...80 { XCTAssertTrue(has(pdf, "第\(i)件"), "\(i)") }
    }

    /// 系统打印面板里换了纸张、方向、缩放：按新的纸重新分页，不把 A4 的页切开或缩印。
    /// 不管打印机印不到的边有多宽（AppKit 默认从那里开始放），页边距左右一样，页眉、页脚都离纸边 42pt 以上。
    func testAnotherPaperIsLaidOutAgainInTheMiddleOfThePage() throws {
        for i in 1...80 { _ = try todo("第\(i)件", .anytime) }
        let doc = try document(.anytime)
        let a5 = NSSize(width: 420, height: 595), wide = NSSize(width: 842, height: 595)
        for (name, paper, scale, change) in [
            ("a4", Self.a4, 1, { _ in }), ("a5", a5, 1, { $0.paperSize = a5 }), ("wide", wide, 1, { $0.orientation = .landscape }),
            ("half", Self.a4, 0.5, { $0.scalingFactor = 0.5 }), ("double", Self.a4, 2, { $0.scalingFactor = 2 }),
        ] as [(String, NSSize, CGFloat, (NSPrintInfo) -> Void)] {
            let pdf = try pdf(doc, name: name, change: change)
            XCTAssertEqual(pdf.pageCount, PrintLayout(document: doc, options: PrintOptions(), pageSize: paper, scale: scale).pages.count, name)
            for i in 1...80 { XCTAssertTrue(has(pdf, "第\(i)件"), "\(name) \(i)") }
            for n in 0..<pdf.pageCount {
                let page = try XCTUnwrap(pdf.page(at: n))
                XCTAssertEqual(page.bounds(for: .mediaBox).size, paper, name)
                let ink = try XCTUnwrap(ink(page))
                XCTAssertEqual(ink.minX, 48, accuracy: 4, "\(name) page \(n + 1)")
                XCTAssertEqual(ink.maxX, paper.width - 48, accuracy: 4, "\(name) page \(n + 1)")
                XCTAssertGreaterThan(ink.minY, 42, "\(name) page \(n + 1)")
                XCTAssertLessThan(ink.maxY, paper.height - 28, "\(name) page \(n + 1)")
            }
        }
        XCTAssertLessThan(PrintLayout(document: doc, options: PrintOptions(), pageSize: Self.a4, scale: 0.5).pages.count, layout(doc).pages.count)
    }

    /// 一页上有墨的范围（PDF 坐标，y 向上）。
    private func ink(_ page: PDFPage) throws -> NSRect? {
        let rep = try bitmap(page)
        var out = NSRect.null
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide where (rep.colorAt(x: x, y: y)?.brightnessComponent ?? 1) < 0.9 {
                out = out.union(NSRect(x: x, y: rep.pixelsHigh - 1 - y, width: 1, height: 1))
            }
        }
        return out.isNull ? nil : out
    }

    private func bitmap(_ page: PDFPage) throws -> NSBitmapImageRep {
        let size = page.bounds(for: .mediaBox).size
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep)).cgContext
        context.setFillColor(.white)
        context.fill(CGRect(origin: .zero, size: size))
        page.draw(with: .mediaBox, to: context)
        return rep
    }

    /// 深色外观下也是白纸黑字。
    func testPaperIsLightInDarkMode() throws {
        _ = try todo("买牛奶", .anytime)
        let doc = try document(.anytime)
        func image() throws -> Data {
            let rep = try bitmap(try XCTUnwrap(try pdf(doc).page(at: 0)))
            var darkest: CGFloat = 1
            for y in 0..<200 { for x in 0..<400 { darkest = min(darkest, rep.colorAt(x: x, y: y)?.brightnessComponent ?? 1) } }
            XCTAssertLessThan(darkest, 0.35, "dark text on white paper")
            XCTAssertEqual(rep.colorAt(x: 5, y: 5)?.brightnessComponent ?? 0, 1, accuracy: 0.01)
            return try XCTUnwrap(rep.tiffRepresentation)
        }
        NSApplication.shared.appearance = NSAppearance(named: .aqua)
        let light = try image()
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        XCTAssertEqual(try image(), light)
    }

    // MARK: 打印窗口

    func testThePrintButtonRunsTheJobWithTheChosenOptionsAndTheWindowCloses() throws {
        _ = try todo("写报告", .anytime, notes: "带附件")
        main.show(.anytime)
        var jobs: [NSPrintOperation] = []
        var finish: ((Bool) -> Void)?
        main.printRunner = { operation, _, done in jobs.append(operation); finish = done }
        main.handler.perform("window.print")
        let window = try XCTUnwrap(main.printWindow)
        XCTAssertTrue(window.window?.isVisible ?? false)
        XCTAssertTrue(jobs.isEmpty, "nothing is printed before the button")
        window.choose(notes: .none)
        window.printButton.performClick(nil)
        XCTAssertEqual(jobs.count, 1)
        XCTAssertEqual(jobs[0].jobTitle, "随时", "the name of the PDF")
        let paper = try savePDF(jobs[0], to: dir.appendingPathComponent("job.pdf"))
        XCTAssertTrue(has(paper, "写报告"))
        XCTAssertFalse(has(paper, "带附件"))

        finish?(false)
        XCTAssertNotNil(main.printWindow, "cancelling the system panel comes back to the options")
        finish?(true)
        XCTAssertNil(main.printWindow, "0.9.1.1: the window closes by itself afterwards")
        XCTAssertFalse(window.window?.isVisible ?? true)
    }

    /// 真的走 `runModal`，只是不显示面板、存成文件：结束时回调要到，窗口才会自己关。
    func testTheSystemRunReportsBackWhenItIsDone() throws {
        _ = try todo("写报告", .anytime)
        main.show(.anytime)
        let url = dir.appendingPathComponent("modal.pdf")
        main.printRunner = { operation, window, done in
            operation.printInfo.jobDisposition = .save
            operation.printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
            operation.showsPrintPanel = false
            operation.showsProgressPanel = false
            PrintWindowController.runWithPanel(operation, in: window, done: done)
        }
        main.handler.perform("window.print")
        try XCTUnwrap(main.printWindow).printButton.performClick(nil)
        try RunLoopWait.until("the print window closes") { self.main.printWindow == nil }
        XCTAssertTrue(has(try XCTUnwrap(PDFDocument(url: url)), "写报告"))
    }

    /// 备注里的网址在纸上是蓝字，和预览一样（带着 `.link` 的字，AppKit 打印时画成平常的颜色）。
    func testALinkInTheNotesIsBlueOnPaperToo() throws {
        _ = try todo("a", .anytime, notes: "https://example.com/visa")
        let rep = try bitmap(try XCTUnwrap(try pdf(try document(.anytime)).page(at: 0)))
        var blue = 0
        for y in 100..<200 { for x in 60..<300 {
            if let c = rep.colorAt(x: x, y: y), c.blueComponent - c.redComponent > 0.35 { blue += 1 }
        } }
        XCTAssertGreaterThan(blue, 50)
    }

    func testTheWindowShowsThePagesAndEscCloses() throws {
        for i in 1...80 { _ = try todo("第\(i)件", .anytime, notes: "一行\n两行\n三行") }
        main.show(.anytime)
        main.handler.perform("window.print")
        let window = try XCTUnwrap(main.printWindow)
        let full = window.pageCount
        XCTAssertGreaterThan(full, 1)
        XCTAssertEqual(window.preview.accessibilityLabel(), "打印预览，\(full) 页")
        window.choose(notes: .none)
        XCTAssertLessThan(window.pageCount, full)
        XCTAssertEqual(window.window?.title, "打印：随时")
        window.cancelButton.performClick(nil)
        XCTAssertNil(main.printWindow)
        XCTAssertEqual(window.cancelButton.keyEquivalent, "\u{1b}")
        XCTAssertEqual(window.printButton.keyEquivalent, "\r")
    }
}
