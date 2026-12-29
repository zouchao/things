// N51 Task 6：Jira 列表的图标和标题。Things 没有「外部工单」列表，图标是 Errand 自己画的
// （一张标签/票据，和别的列表两两分得开，见 ListIconsTests）；标题两种语言都有。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class ListIconJiraTests: XCTestCase {
    func testJiraIcon() {
        XCTAssertEqual(ListIcon(.jira), .jira)
        XCTAssertEqual(ListIcon.jira.rawValue, "jira")
        XCTAssertNotNil(ListIcon.jira.image(size: 16))
        XCTAssertEqual(ListIcon.icon(of: ListIcon.jira.image(size: 16)), .jira)
        XCTAssertEqual(ListIcon.jira.color, Theme.listJira)
        XCTAssertNil(ListIcon.jira.symbol, "Things 没有这个符号，自己画")
    }

    /// 图标真的画出了东西（不是空白），浅色、深色下都画。
    func testTheJiraGlyphIsPaintedInBothAppearances() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8,
                                       samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
                ListIcon.jira.image(size: 32).draw(in: NSRect(x: 0, y: 0, width: 32, height: 32))
            }
            NSGraphicsContext.restoreGraphicsState()
            var painted = 0
            for y in 0..<32 where rep.colorAt(x: 20, y: y)!.alphaComponent > 0.9 { painted += 1 }
            XCTAssertGreaterThan(painted, 8, "\(name) 下标签是实心的")
        }
    }

    func testJiraTitleLocalized() {
        let today = LocalDay(year: 2026, month: 12, day: 29)
        L10n.current = Localizer(languages: ["zh-Hans"])
        XCTAssertEqual(RowFormat.listTitle(.jira, today: today), "Jira")
        L10n.current = Localizer(languages: ["en"])
        XCTAssertEqual(RowFormat.listTitle(.jira, today: today), "Jira")
    }

    /// Jira 页归「只读过滤视图」那一类：不能新建、不能粘贴、不能往里拖（KeyDispatcher 的 notIn/cannotTakeItems）。
    func testJiraListKindIsFiltered() throws {
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 29))
        let window = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                          dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                          frameAutosaveName: nil)
        defer { window.window?.close() }
        window.show(.jira)
        XCTAssertEqual(window.listKind, .filtered)
        let dispatcher = KeyDispatcher(catalog: .shared, keymap: .standard)
        let context = FocusContext(view: window.listKind, pasteboardHasItems: true)
        XCTAssertEqual(dispatcher.disabledReason(for: "todo.create", in: context), .notInThisView)
        XCTAssertEqual(dispatcher.disabledReason(for: "edit.paste", in: context), .notInThisView)
        XCTAssertEqual(dispatcher.disabledReason(for: "todo.move_copied_here", in: context), .cannotTakeItems)
    }
}
