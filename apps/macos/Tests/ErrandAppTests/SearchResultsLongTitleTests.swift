// N74：搜索结果页的长标题、长摘要也只占一行，末尾省略号（和列表一样）；命中的字照旧高亮。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class SearchResultsLongTitleTests: XCTestCase {
    private var window: NSWindow?

    override func tearDown() {
        window?.close()
        window = nil
        super.tearDown()
    }

    private func labels(_ view: NSView) -> [NSTextField] {
        ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(labels)
    }

    private func table(_ page: SearchResultsController) throws -> NSTableView {
        func find(_ view: NSView) -> NSTableView? { view as? NSTableView ?? view.subviews.lazy.compactMap(find).first }
        return try XCTUnwrap(find(page.view))
    }

    func testLongTitlesAndSnippetsStayOnOneLine() throws {
        let d = LocalDay(year: 2026, month: 12, day: 21)
        let localizer = Localizer(languages: ["zh-Hans"])
        L10n.current = localizer
        let store = try CoreTaskStore.inMemory(today: d)
        let zh = "打印第三季度的客户回访记录并且把其中提到的所有问题分门别类地汇总成一份可以直接发给产品团队的文档然后约时间讨论"
        let long = try store.create(title: zh, notes: "", in: .anytime, after: nil)
        let noted = try store.create(title: "开会", notes: "打印店在二楼，" + zh, in: .anytime, after: nil)
        let dated = try store.create(title: zh + "，第三份", notes: "", in: .anytime, after: nil)
        try store.setWhen([dated], .on(LocalDay(year: 2027, month: 1, day: 13), evening: false))
        let short = try store.create(title: "打印照片", notes: "", in: .anytime, after: nil)
        let model = SearchPageModel(query: "打印", results: try store.fullSearch("打印"), localizer: localizer,
                                    today: d, task: { try? store.task($0) })
        let page = SearchResultsController(model: model, localizer: localizer, onOpen: { _ in })
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 520, height: 620), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        self.window = window
        window.contentView = page.view
        window.layoutIfNeeded()
        let table = try table(page)

        for width in [CGFloat(520), 340, 520] {
            window.setContentSize(NSSize(width: width, height: 620))
            window.layoutIfNeeded()
            for (i, row) in model.rows.enumerated() {
                let cell = try XCTUnwrap(table.view(atColumn: 0, row: i, makeIfNecessary: true))
                window.layoutIfNeeded()
                let rect = table.rect(ofRow: i)
                XCTAssertEqual(rect.height, 40, "\(width) row \(i): the height does not change")
                for label in labels(cell) {
                    let what = "\(width) row \(i) \(label.stringValue.prefix(8))"
                    let f = label.convert(label.bounds, to: table)
                    XCTAssertLessThanOrEqual(f.height, 17.01, "\(what): one line")
                    XCTAssertGreaterThanOrEqual(f.minY, rect.minY, "\(what): starts inside its row")
                    XCTAssertLessThanOrEqual(f.maxY, rect.maxY, "\(what): ends inside its row")
                    XCTAssertLessThanOrEqual(f.maxX, table.visibleRect.maxX, "\(what): the ellipsis is in sight")
                }
                let title = try XCTUnwrap(labels(cell).first { $0.stringValue == row.title.text })
                XCTAssertGreaterThan(title.frame.width, 20, "\(width) row \(i)")
                XCTAssertFalse(row.title.ranges.isEmpty && row.detail == nil, "something matched")
                for range in row.title.ranges {
                    XCTAssertNotNil(title.attributedStringValue.attribute(.backgroundColor, at: range.location, effectiveRange: nil), "the match is still highlighted")
                }
            }
        }
        XCTAssertEqual(Set(model.rows.map(\.result.id)), [long, noted, dated, short])
        XCTAssertNotNil(model.rows.first { $0.result.id == noted }?.detail, "the snippet row is covered")
    }
}
