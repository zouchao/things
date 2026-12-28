// F2：列表标题下的标签筛选条（Things 3 的「All  Important  Errand  Team…  ···」）。
// - 选中的一项是实心灰胶囊，其余是普通灰字，悬停才出描边胶囊；
// - 放不下的标签收进末尾的 ···，菜单里选一个就筛选；
// - 长标签名截成「…」；
// - ⌃⌥ + 标签快捷键筛选、Esc 退出筛选，筛选条跟着变。
// 在真实视图上测，不需要屏幕。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class TagFilterBarTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func tags(_ names: [String]) -> [TagInfo] {
        names.enumerated().map { TagInfo(id: "t\($0.offset)", title: $0.element) }
    }

    private func bar(_ names: [String], selected: String? = nil, width: CGFloat = 600) -> TagFilterBar {
        let bar = TagFilterBar(allTitle: "全部", moreTitle: "更多标签")
        bar.update(tags: tags(names), selected: selected.map { [$0] } ?? [])
        bar.frame = NSRect(x: 0, y: 0, width: width, height: TagFilterBar.height)
        bar.layoutSubtreeIfNeeded()
        return bar
    }

    private func visibleTitles(_ bar: TagFilterBar) -> [String] {
        bar.pills.filter { !$0.isHidden }.map(\.title)
    }

    func testAllComesFirstThenThePageTagsInOrder() {
        let b = bar(["重要", "跑腿", "电话"])
        XCTAssertEqual(visibleTitles(b), ["全部", "重要", "跑腿", "电话"])
        XCTAssertTrue(b.moreButton.isHidden, "everything fits: no ···")
    }

    func testOnlyTheSelectedItemIsASolidPill() {
        let none = bar(["重要", "跑腿"])
        XCTAssertEqual(none.pills.map(\.isSelectedPill), [true, false, false], "no filter: All is selected")
        let errand = bar(["重要", "跑腿"], selected: "t1")
        XCTAssertEqual(errand.pills.map(\.isSelectedPill), [false, false, true])
        XCTAssertEqual(errand.pills.map { $0.isAccessibilitySelected() }, [false, false, true], "VoiceOver hears the selection")
        XCTAssertEqual(errand.pills.map { $0.accessibilityRole() }, Array(repeating: .button, count: 3))
        XCTAssertEqual(errand.pills.map { $0.state }, [.off, .off, .on])
    }

    func testPlainItemsShowAnOutlineOnlyWhileHovered() {
        let b = bar(["重要"])
        let plain = b.pills[1]
        XCTAssertEqual(plain.chrome, .none, "plain grey text, no border")
        plain.mouseEntered(with: NSEvent())
        XCTAssertEqual(plain.chrome, .outline)
        plain.mouseExited(with: NSEvent())
        XCTAssertEqual(plain.chrome, .none)
        XCTAssertEqual(b.pills[0].chrome, .filled, "the selected one stays filled")
        XCTAssertEqual(plain.frame.height, 24, accuracy: 0.5)
    }

    func testLongTagNamesAreTruncated() {
        let b = bar(["Team Meeting Notes Archive"])
        let pill = b.pills[1]
        XCTAssertTrue(pill.displayTitle.hasSuffix("…"), pill.displayTitle)
        XCTAssertLessThanOrEqual(pill.displayTitle.count, TagPillButton.maxCharacters + 1)
        XCTAssertLessThanOrEqual(pill.frame.width, TagPillButton.maxTextWidth + 2 * TagPillButton.padding + 0.5)
        XCTAssertEqual(pill.title, "Team Meeting Notes Archive", "VoiceOver and tooltip keep the full name")
        XCTAssertEqual(pill.toolTip, "Team Meeting Notes Archive")
        XCTAssertEqual(bar(["跑腿"]).pills[1].displayTitle, "跑腿", "short names are left alone")
    }

    func testTagsThatDoNotFitGoIntoTheMoreMenu() throws {
        let names = ["重要", "跑腿", "电话", "团队", "出行", "家里", "阅读", "健身"]
        let b = bar(names, width: 230)
        XCTAssertFalse(b.moreButton.isHidden, "narrow: ··· appears")
        let shown = visibleTitles(b)
        XCTAssertEqual(shown.first, "全部")
        XCTAssertLessThan(shown.count, names.count + 1)
        XCTAssertEqual(b.hiddenTags.map(\.title), Array(names.dropFirst(shown.count - 1)), "the rest, in order")
        XCTAssertLessThanOrEqual(b.moreButton.frame.maxX, 230 + 0.5, "··· stays inside the bar")
        let menu = b.overflowMenu()
        XCTAssertEqual(menu.items.filter { !$0.isAlternate }.map(\.title), b.hiddenTags.map(\.title))
        XCTAssertEqual(b.moreButton.accessibilityRole(), .button)
        XCTAssertEqual(b.moreButton.title, "更多标签")

        b.frame.size.width = 900
        b.layoutSubtreeIfNeeded()
        XCTAssertTrue(b.moreButton.isHidden, "wide again: everything shows")
        XCTAssertEqual(b.hiddenTags, [])
    }

    func testChoosingFromTheMoreMenuFilters() throws {
        let b = bar(["重要", "跑腿", "电话", "团队", "出行", "家里", "阅读", "健身"], width: 230)
        // 按钮和菜单项要在窗口里才会发动作。
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 40), styleMask: [], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(b)
        defer { window.close() }
        var chosen: [TagFilterPick] = []
        b.onPick = { chosen.append($0) }
        let last = try XCTUnwrap(b.hiddenTags.last)
        let menu = b.overflowMenu()
        // 每个标签一对（普通 + 按住 ⌘ 的加选），普通的那一项在前。
        menu.performActionForItem(at: menu.items.count - 2)
        XCTAssertEqual(chosen, [.tag(last.id, additive: false)])
        b.pills[0].performClick(nil)
        XCTAssertEqual(chosen, [.tag(last.id, additive: false), .all], "All clears the filter")
    }

    func testASelectedTagThatWouldOverflowStaysVisible() throws {
        let names = ["重要", "跑腿", "电话", "团队", "出行", "家里", "阅读", "健身"]
        let b = bar(names, selected: "t7", width: 230)
        XCTAssertTrue(visibleTitles(b).contains("健身"), "the bar always shows what is selected")
        XCTAssertFalse(b.hiddenTags.contains { $0.id == "t7" })
        XCTAssertFalse(b.overflowMenu().items.map(\.title).contains("健身"))
    }

    // MARK: 接到主窗口

    private func window(_ store: CoreTaskStore) -> MainWindowController {
        MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                             dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                             defaults: scratchDefaults(), frameAutosaveName: nil)
    }

    func testClickingAPillFiltersAndEscClearsAndTheBarFollows() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let errand = try store.createTag("跑腿")
        let phone = try store.createTag("电话")
        try store.setTagShortcut(phone, "p")
        let a = try store.create(title: "理发", notes: "", in: .anytime, after: nil)
        let b = try store.create(title: "打电话", notes: "", in: .anytime, after: a)
        _ = try store.create(title: "读书", notes: "", in: .anytime, after: b)
        try store.editTags([a], add: [errand], remove: [])
        try store.editTags([b], add: [phone], remove: [])
        let main = window(store)
        main.show(.anytime)
        let tagBar = main.headerBar.tagBar
        XCTAssertFalse(main.headerBar.isHidden)
        XCTAssertNotNil(tagBar.superview, "the page has tags: the bar shows")
        XCTAssertEqual(tagBar.pills.map(\.title), ["全部", "跑腿", "电话"])

        tagBar.pills[1].performClick(nil)
        XCTAssertEqual(main.list.modelForTesting.taskRows.map(\.title), ["理发"])
        XCTAssertEqual(main.headerBar.tagBar.pills.map(\.isSelectedPill), [false, true, false])

        main.handler.perform("tags.clear_filter")  // Esc
        XCTAssertTrue(main.list.header.selectedTags.isEmpty)
        XCTAssertEqual(main.headerBar.tagBar.pills.map(\.isSelectedPill), [true, false, false])
        XCTAssertEqual(main.list.modelForTesting.taskRows.count, 3)

        XCTAssertTrue(main.handler.filterTag(shortcut: "p"))  // ⌃⌥P
        XCTAssertEqual(main.headerBar.tagBar.pills.map(\.isSelectedPill), [false, false, true])
        XCTAssertEqual(main.list.modelForTesting.taskRows.map(\.title), ["打电话"])
    }

    func testInANarrowWindowTheBarShrinksToTheListAndOverflows() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        var after: TaskID?
        for name in ["重要", "跑腿", "电话", "团队", "出行", "家里", "阅读", "健身", "采购", "学习"] {
            let t = try store.create(title: name, notes: "", in: .anytime, after: after)
            try store.editTags([t], add: [try store.createTag(name)], remove: [])
            after = t
        }
        let main = window(store)
        let window = try XCTUnwrap(main.window)
        window.setFrame(NSRect(x: 0, y: 0, width: 560, height: 500), display: true)
        main.show(.anytime)
        window.layoutIfNeeded()
        let tagBar = main.headerBar.tagBar
        XCTAssertFalse(tagBar.moreButton.isHidden, "not all ten fit: ···")
        XCTAssertFalse(tagBar.hiddenTags.isEmpty)
        let maxX = tagBar.convert(tagBar.moreButton.frame, to: main.headerBar).maxX
        XCTAssertLessThanOrEqual(maxX, main.headerBar.bounds.width, "··· stays inside the list width")
    }

    func testNoTagsNoBar() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        _ = try store.create(title: "A", notes: "", in: .anytime, after: nil)
        let main = window(store)
        main.show(.anytime)
        XCTAssertNil(main.headerBar.tagBar.superview)
    }
}
