// N74：长标题只占一行，放不下的截成省略号（照 Things）。以前标题折成两行，行高还是 28 / 38，
// 第二行压到下一条上，下一条的字被遮住。全部量真的布局：表格给的行、标签的 frame。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandList

@MainActor
final class LongTitleTests: XCTestCase {
    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private static let zh = "整理第三季度的客户回访记录并且把其中提到的所有问题分门别类地汇总成一份可以直接发给产品团队的文档然后约时间讨论"
    private static let en = "Prepare the quarterly business review deck with updated revenue numbers, churn analysis, and the three customer stories we discussed"
    private static let url = "https://example.com/a/very/long/path/without/any/spaces/that/goes/on/and/on/and/on/forever/index.html?query=1234567890"
    /// 14pt 一行字的高度（系统字体，中英文一样）。
    private let line: CGFloat = 17

    private func controller(_ store: CoreTaskStore, _ view: ViewID, width: CGFloat = 600) -> TaskListController {
        let c = TaskListController(store: store, view: view)
        resize(c, to: width)
        return c
    }

    private func resize(_ c: TaskListController, to width: CGFloat) {
        c.view.frame = NSRect(x: 0, y: 0, width: width, height: 900)
        c.view.layoutSubtreeIfNeeded()
    }

    private func index(_ c: TaskListController, _ id: TaskID) throws -> Int {
        try XCTUnwrap(c.modelForTesting.rows.firstIndex { $0.id == id }, "row \(id)")
    }

    private func rect(_ c: TaskListController, _ id: TaskID) throws -> NSRect { c.tableForTesting.rect(ofRow: try index(c, id)) }

    private func cell(_ c: TaskListController, _ id: TaskID) throws -> TaskCellView {
        let cell = try XCTUnwrap(c.tableForTesting.view(atColumn: 0, row: try index(c, id), makeIfNecessary: true) as? TaskCellView)
        c.view.layoutSubtreeIfNeeded()
        cell.layoutSubtreeIfNeeded()
        return cell
    }

    /// 视图在表格里的位置（表格是翻转的：y 从上往下）。
    private func frame(_ view: NSView, _ c: TaskListController) -> NSRect { view.convert(view.bounds, to: c.tableForTesting) }

    /// 标题是一行、完整地在自己的行里、没有伸到右边的边距外；行高和短标题一样。
    private func assertOneLine(_ c: TaskListController, _ id: TaskID, _ what: String, file: StaticString = #filePath, line at: UInt = #line) throws {
        let cell = try cell(c, id)
        let row = try rect(c, id)
        let title = frame(cell.titleLabel, c)
        XCTAssertEqual(title.height, line, accuracy: 0.01, "\(what): one line", file: file, line: at)
        XCTAssertGreaterThan(title.width, 40, "\(what): the title is there", file: file, line: at)
        XCTAssertGreaterThanOrEqual(title.minY, row.minY, "\(what): starts inside the row", file: file, line: at)
        XCTAssertLessThanOrEqual(title.maxY, row.maxY, "\(what): ends inside the row", file: file, line: at)
        XCTAssertLessThanOrEqual(title.maxX, row.maxX - ListMetrics.trailing + 2, "\(what): inside the margin", file: file, line: at)
        let below = c.modelForTesting.spaceBelow(rowAt: try index(c, id))
        XCTAssertEqual(row.height, (cell.containerLabel.isHidden ? 28 : 38) + below, "\(what): the height of a short title", file: file, line: at)
        // 截掉了的（标签比它的字窄），字的样式是末尾省略号。
        let style = cell.titleLabel.attributedStringValue.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(style?.lineBreakMode, .byTruncatingTail, "\(what): an ellipsis at the end", file: file, line: at)
    }

    func testALongTitleTakesOneLineAndLeavesTheNextRowAlone() throws {
        for (name, title) in [("zh", Self.zh), ("en", Self.en), ("url", Self.url)] {
            let store = try CoreTaskStore.inMemory(today: d)
            let long = try store.create(title: title, notes: "", in: .inbox, after: nil)
            let next = try store.create(title: "买牛奶", notes: "", in: .inbox, after: long)
            let c = controller(store, .inbox)
            try assertOneLine(c, long, name)
            let a = frame(try cell(c, long).titleLabel, c), b = frame(try cell(c, next).titleLabel, c)
            XCTAssertLessThan(a.width, try cell(c, long).titleLabel.attributedStringValue.size().width, "\(name): it did not fit")
            XCTAssertFalse(a.intersects(b), "\(name): not over the next title")
            XCTAssertLessThanOrEqual(a.maxY, try rect(c, next).minY, name)
            XCTAssertEqual(b.midY - a.midY, 28, accuracy: 0.01, "\(name): the usual distance")
        }
    }

    /// 命令行、快捷指令能存进带换行的标题：列表里换行显示成空格，不多占一行。
    func testALineBreakInTheTitleDoesNotAddALine() throws {
        for (name, separator) in [("lf", "\n"), ("cr", "\r"), ("crlf", "\r\n"), ("vertical tab", "\u{0B}"), ("form feed", "\u{0C}"),
                                  ("next line", "\u{85}"), ("line separator", "\u{2028}"), ("paragraph separator", "\u{2029}")] {
            let store = try CoreTaskStore.inMemory(today: d)
            let a = try store.create(title: "第一行\(separator)第二行", notes: "", in: .inbox, after: nil)
            let c = controller(store, .inbox)
            try assertOneLine(c, a, name)
            let text = try cell(c, a).titleLabel.stringValue
            XCTAssertTrue(text.hasPrefix("第一行 ") && text.hasSuffix("第二行"), "\(name): both parts show: \(text)")
        }
    }

    func testCompletedAndCanceledTitlesStayOnOneLineAndStruck() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let done = try store.create(title: Self.zh, notes: "", in: .inbox, after: nil)
        let canceled = try store.create(title: Self.en, notes: "", in: .inbox, after: done)
        try store.setStatus([done], .completed)
        try store.setStatus([canceled], .canceled)
        let c = controller(store, .inbox)
        for (name, id) in [("completed", done), ("canceled", canceled)] {
            try assertOneLine(c, id, name)
            let struck = try cell(c, id).titleLabel.attributedStringValue.attribute(.strikethroughStyle, at: 0, effectiveRange: nil) as? Int
            XCTAssertEqual(struck, NSUnderlineStyle.single.rawValue, name)
        }
    }

    func testANarrowerListCutsMoreAndKeepsTheHeights() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.create(title: Self.zh, notes: "", in: .inbox, after: nil)
        let b = try store.create(title: "买牛奶", notes: "", in: .inbox, after: a)
        let c = controller(store, .inbox)
        var widths: [CGFloat] = []
        for width in [CGFloat(1000), 700, 560, 380, 600] {
            resize(c, to: width)
            try assertOneLine(c, a, "\(width)")
            XCTAssertEqual(try rect(c, a), NSRect(x: 0, y: 0, width: width, height: 28))
            XCTAssertEqual(try rect(c, b).minY, 28)
            widths.append(frame(try cell(c, a).titleLabel, c).width)
        }
        XCTAssertEqual(widths[..<4].sorted(by: >), Array(widths[..<4]), "less and less room")
        XCTAssertLessThan(widths[3], widths[1])
    }

    /// 带项目名、图标、标签、日期的长标题：每样东西都在短标题时的位置（同一行的高度）。
    func testEverythingElseInTheRowSitsWhereItDoesWithAShortTitle() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let p = try store.createProject("罗马度假")
        let tag = try store.createTag("跑腿")
        let ids = try [Self.en, "买牛奶"].map { title -> TaskID in
            let id = try store.create(title: title, notes: "备注", in: .project(p), after: nil)
            try store.setWhen([id], .on(d, evening: false))
            try store.setDeadline([id], d)
            try store.setReminder([id], time: "19:00")
            try store.addChecklist(to: id, titles: ["一"], after: nil)
            try store.editTags([id], add: [tag], remove: [])
            return id
        }
        let c = controller(store, .today, width: 700)
        try assertOneLine(c, ids[0], "with everything")
        let long = try cell(c, ids[0]), short = try cell(c, ids[1])
        XCTAssertFalse(long.containerLabel.isHidden)
        let parts: [(String, (TaskCellView) -> NSView)] = [
            ("title", { $0.titleLabel }), ("checkbox", { $0.checkbox }), ("project", { $0.containerLabel }), ("notes", { $0.notesIcon }),
            ("checklist", { $0.checklistIcon }), ("tags", { $0.tagPills }), ("flag", { $0.deadlineFlag }), ("deadline", { $0.deadlineLabel }),
        ]
        for (name, part) in parts {
            let y = { (cell: TaskCellView, id: TaskID) in self.frame(part(cell), c).midY - (try self.rect(c, id).minY) }
            XCTAssertEqual(try y(long, ids[0]), try y(short, ids[1]), accuracy: 0.01, name)
        }
        let title = frame(long.titleLabel, c)
        XCTAssertGreaterThanOrEqual(frame(long.notesIcon, c).minX, title.maxX - 2, "icons after the title, not on it")
        XCTAssertLessThanOrEqual(frame(long.tagPills, c).maxX, frame(long.deadlineFlag, c).minX, "and before the date")
    }

    func testEveryListKeepsLongTitlesOnOneLine() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let area = try store.createArea("家庭")
        let project = try store.createProject(Self.en, area: area)
        let sleeping = try store.createProject(Self.en + " later", area: area)
        try store.setWhen([sleeping], .someday)
        let tag = try store.createTag("跑腿")
        let inbox = try store.create(title: Self.zh, notes: "", in: .inbox, after: nil)
        let today = try store.create(title: Self.zh, notes: "", in: .today, after: nil)
        let anytime = try store.create(title: Self.zh, notes: "", in: .anytime, after: nil)
        try store.editTags([anytime], add: [tag], remove: [])
        let someday = try store.create(title: Self.zh, notes: "", in: .someday, after: nil)
        let inProject = try store.create(title: Self.zh, notes: "", in: .project(project), after: nil)
        try store.setDeadline([inProject], d.adding(days: 2))
        let inArea = try store.create(title: Self.zh, notes: "", in: .area(area), after: nil)
        let upcoming = try store.create(title: Self.zh, notes: "", in: .anytime, after: nil)
        try store.setWhen([upcoming], .on(d.adding(days: 1), evening: false))
        let trashed = try store.create(title: Self.zh, notes: "", in: .inbox, after: nil)
        try store.delete([trashed])
        try store.setLogMode(.immediate)
        let done = try store.create(title: Self.zh, notes: "", in: .anytime, after: nil)
        try store.setStatus([done], .completed)
        for (view, id) in [(.inbox, inbox), (.today, today), (.upcoming, upcoming), (.tomorrow, upcoming), (.anytime, anytime), (.someday, someday),
                           (.someday, sleeping), (.project(project), inProject), (.area(area), inArea), (.area(area), project), (.tag(tag), anytime),
                           (.deadlines, inProject), (.allProjects, project), (.logbook, done), (.trash, trashed)] as [(ViewID, TaskID)] {
            try assertOneLine(controller(store, view, width: 560), id, "\(view)")
        }
    }

    /// 「1 项已移出〈项目名〉」那一条：项目名很长时也只有一行，不伸出灰条（同一个原因：带属性的文字没有写换行方式）。
    func testTheMovedOutBarKeepsALongNameOnOneLine() throws {
        let bar = MovedOutView(identifier: .init("bar"))
        bar.frame = NSRect(x: 0, y: 0, width: 500, height: TaskListModel.noticeHeight)
        bar.configure(title: "1 项已移出「\(Self.zh)」")
        bar.layoutSubtreeIfNeeded()
        let label = try XCTUnwrap(bar.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertEqual(label.frame.height, line, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(label.frame.minY, MovedOutView.below)
        XCTAssertLessThanOrEqual(label.frame.maxY, MovedOutView.below + MovedOutView.barHeight)
    }
}
