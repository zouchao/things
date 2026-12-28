// N44：筛选条上的多个标签（Things 文章 2803581：「hold down ⌘ Cmd as you click more tags – you will then
// see any items in the list that contain all the tags you've selected」；快捷键文章 2785159：
// 「Filter by multiple tags ⌘ Cmd + click tags」「Escape filtered state ^ Ctrl Esc」）。
// - 普通点按＝只按这一个筛（和以前一样）；⌘-点按＝加选 / 取消这一个；「全部」清空。
// - 选中的都是实心胶囊，「全部」只在一个都没选时实心。
// - 放不下时选中的那几个都留在条上；··· 菜单里按住 ⌘ 的那一项是加选。
// - Esc / ⌃Esc 清空；⌃⌥ + 标签快捷键还是只按那一个。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class MultiTagFilterTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 28)

    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private func tags(_ names: [String]) -> [TagInfo] {
        names.enumerated().map { TagInfo(id: "t\($0.offset)", title: $0.element) }
    }

    private func bar(_ names: [String], selected: [String] = [], width: CGFloat = 600) -> TagFilterBar {
        let bar = TagFilterBar(allTitle: "全部", moreTitle: "更多标签")
        bar.update(tags: tags(names), selected: selected)
        bar.frame = NSRect(x: 0, y: 0, width: width, height: TagFilterBar.height)
        bar.layoutSubtreeIfNeeded()
        return bar
    }

    /// 一个库：三个标签，四个任务（都有甲乙、只有甲、只有乙、都没有）。
    private func library() throws -> (CoreTaskStore, [String], [String]) {
        let store = try CoreTaskStore.inMemory(today: d)
        let a = try store.createTag("甲")
        let b = try store.createTag("乙")
        let c = try store.createTag("丙")
        var made: [String] = []
        for title in ["都有", "只有甲", "只有乙", "都没有"] {
            made.append(try store.create(title: title, notes: "", in: .anytime, after: made.last))
        }
        try store.editTags([made[0]], add: [a, b], remove: [])
        try store.editTags([made[1]], add: [a], remove: [])
        try store.editTags([made[2]], add: [b], remove: [])
        try store.setTagShortcut(c, "c")
        return (store, [a, b, c], made)
    }

    private func window(_ store: CoreTaskStore) -> MainWindowController {
        MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                             dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                             defaults: scratchDefaults(), frameAutosaveName: nil)
    }

    // MARK: 胶囊

    func testEverySelectedTagIsASolidPillAndAllOnlyWhenNoneIs() {
        let none = bar(["甲", "乙"])
        XCTAssertEqual(none.pills.map(\.isSelectedPill), [true, false, false])
        let one = bar(["甲", "乙"], selected: ["t0"])
        XCTAssertEqual(one.pills.map(\.isSelectedPill), [false, true, false])
        let two = bar(["甲", "乙"], selected: ["t0", "t1"])
        XCTAssertEqual(two.pills.map(\.isSelectedPill), [false, true, true], "both filled")
        XCTAssertEqual(two.pills.map { $0.isAccessibilitySelected() }, [false, true, true])
        XCTAssertEqual(two.pills.map(\.chrome), [.none, .filled, .filled])
    }

    func testPlainClickPicksOneAndCommandClickAddsAndRemoves() {
        let b = bar(["甲", "乙", "丙"])
        var picks: [TagFilterPick] = []
        b.onPick = { picks.append($0) }
        b.pills[1].click(additive: false)
        b.pills[2].click(additive: true)
        b.pills[0].click(additive: false)
        XCTAssertEqual(picks, [.tag("t0", additive: false), .tag("t1", additive: true), .all])
    }

    func testEverySelectedTagStaysOnANarrowBar() {
        let names = ["重要", "跑腿", "电话", "团队", "出行", "家里", "阅读", "健身"]
        let b = bar(names, selected: ["t6", "t7"], width: 230)
        let shown = b.pills.filter { !$0.isHidden }.map(\.title)
        XCTAssertTrue(shown.contains("阅读"), "the bar always shows what is selected")
        XCTAssertTrue(shown.contains("健身"))
        XCTAssertFalse(b.hiddenTags.contains { $0.id == "t6" || $0.id == "t7" }, "neither selected tag is in ···")
        XCTAssertLessThanOrEqual(b.moreButton.frame.maxX, 230 + 0.5)
    }

    func testTheMoreMenuOffersACommandItemThatAddsToTheFilter() {
        let b = bar(["重要", "跑腿", "电话", "团队", "出行", "家里", "阅读", "健身"], width: 230)
        var picks: [TagFilterPick] = []
        b.onPick = { picks.append($0) }
        let menu = b.overflowMenu()
        let plain = menu.items.filter { !$0.isAlternate }
        XCTAssertEqual(plain.map(\.title), b.hiddenTags.map(\.title))
        // 普通项不带修饰键，⌘ 的那一项才带：两边一样时 NSMenu 根本弹不出来（截图探针发现过）。
        XCTAssertTrue(plain.allSatisfy { $0.keyEquivalentModifierMask == [] })
        let alternate = menu.items.filter(\.isAlternate)
        XCTAssertEqual(alternate.count, plain.count)
        XCTAssertTrue(alternate.allSatisfy { $0.keyEquivalentModifierMask == .command })
        XCTAssertTrue(zip(plain, alternate).allSatisfy { $0.title == $1.title }, "each pair is one tag")
        menu.performActionForItem(at: menu.items.count - 1)
        XCTAssertEqual(picks, [.tag(try! XCTUnwrap(b.hiddenTags.last).id, additive: true)])
    }

    // MARK: 接到列表

    func testCommandClickingTwoTagsShowsOnlyRowsThatHaveBoth() throws {
        let (store, tagIDs, _) = try library()
        let main = window(store)
        main.show(.anytime)
        let bar = main.headerBar.tagBar
        bar.pills[1].click(additive: false)
        XCTAssertEqual(main.list.modelForTesting.taskRows.map(\.title), ["都有", "只有甲"])
        bar.pills[2].click(additive: true)
        XCTAssertEqual(main.list.modelForTesting.taskRows.map(\.title), ["都有"], "AND")
        XCTAssertEqual(main.list.header.selectedTags, [tagIDs[0], tagIDs[1]])
        XCTAssertEqual(bar.pills.map(\.isSelectedPill), [false, true, true], "丙 has no rows here, so it is not on the bar")
    }

    func testCommandClickingASelectedTagRemovesItAndTheLastOneGoesBackToAll() throws {
        let (store, tagIDs, _) = try library()
        let main = window(store)
        main.show(.anytime)
        let bar = main.headerBar.tagBar
        bar.pills[1].click(additive: false)
        bar.pills[2].click(additive: true)
        bar.pills[2].click(additive: true)
        XCTAssertEqual(main.list.header.selectedTags, [tagIDs[0]])
        XCTAssertEqual(main.list.modelForTesting.taskRows.map(\.title), ["都有", "只有甲"])
        bar.pills[1].click(additive: true)
        XCTAssertTrue(main.list.header.selectedTags.isEmpty)
        XCTAssertEqual(bar.pills.map(\.isSelectedPill), [true, false, false], "All is selected again")
        XCTAssertEqual(main.list.modelForTesting.taskRows.count, 4)
    }

    func testAPlainClickStillReplacesTheWholeFilter() throws {
        let (store, tagIDs, _) = try library()
        let main = window(store)
        main.show(.anytime)
        let bar = main.headerBar.tagBar
        bar.pills[1].click(additive: false)
        bar.pills[2].click(additive: true)
        bar.pills[2].click(additive: false)
        XCTAssertEqual(main.list.header.selectedTags, [tagIDs[1]], "one tag, exactly as before")
        XCTAssertEqual(main.list.modelForTesting.taskRows.map(\.title), ["都有", "只有乙"])
    }

    func testEscClearsEverySelectedTagAndTheTagShortcutStillPicksOne() throws {
        let (store, tagIDs, _) = try library()
        let main = window(store)
        main.show(.anytime)
        let bar = main.headerBar.tagBar
        bar.pills[1].click(additive: false)
        bar.pills[2].click(additive: true)
        main.handler.perform("tags.clear_filter")
        XCTAssertTrue(main.list.header.selectedTags.isEmpty)
        XCTAssertEqual(main.list.modelForTesting.taskRows.count, 4)

        XCTAssertTrue(main.handler.filterTag(shortcut: "c"))
        XCTAssertEqual(main.list.header.selectedTags, [tagIDs[2]], "⌃⌥C picks that one tag")
        XCTAssertTrue(main.list.modelForTesting.taskRows.isEmpty)
    }

    func testSwitchingListsClearsTheFilter() throws {
        let (store, _, _) = try library()
        let main = window(store)
        main.show(.anytime)
        main.headerBar.tagBar.pills[1].click(additive: false)
        main.headerBar.tagBar.pills[2].click(additive: true)
        main.show(.inbox)
        XCTAssertTrue(main.list.header.selectedTags.isEmpty)
    }

    func testDeletingASelectedTagDropsItFromTheFilter() throws {
        let (store, tagIDs, _) = try library()
        let main = window(store)
        main.show(.anytime)
        main.headerBar.tagBar.pills[1].click(additive: false)
        main.headerBar.tagBar.pills[2].click(additive: true)
        try store.deleteTag(tagIDs[0])
        main.list.reloadPage()
        XCTAssertEqual(main.list.header.selectedTags, [tagIDs[1]], "the gone tag is dropped, the rest stays")
        XCTAssertEqual(main.list.modelForTesting.taskRows.map(\.title), ["都有", "只有乙"])
    }

    /// 继续搜索的结果页用的是同一个筛选条（K4、N9）：⌘-点按在那里也是加选、也是交集。
    func testTheSearchResultsPageFiltersByAllItsTagsToo() throws {
        let (store, _, _) = try library()
        let main = window(store)
        main.showSearchResults("有")
        let page = try XCTUnwrap(main.popoverControllerForTesting as? SearchResultsController)
        XCTAssertEqual(page.model.rows.count, 4, "四个标题里都有「有」")
        let bar = page.tagBar
        try XCTUnwrap(bar.pills.first { $0.title == "甲" }).click(additive: false)
        try XCTUnwrap(bar.pills.first { $0.title == "乙" }).click(additive: true)
        XCTAssertEqual(page.model.rows.map(\.result.title), ["都有"])
        XCTAssertEqual(page.model.selectedTags.count, 2)
    }

    // MARK: 特殊列表

    func testShowItemsWithSeveralItemsOpensTheSpecialListAndOneStillReveals() throws {
        let (store, _, made) = try library()
        let main = window(store)
        main.show(.today)
        main.showItems([made[3], made[0]])
        XCTAssertEqual(main.currentView, .items([made[3], made[0]]))
        XCTAssertEqual(main.list.modelForTesting.taskRows.map(\.title), ["都没有", "都有"])
        XCTAssertEqual(main.titleView.label.stringValue, "显示的项")

        main.reveal(made[1])
        XCTAssertEqual(main.currentView, .anytime, "one item is revealed in its own list")
        XCTAssertEqual(main.list.selection, [made[1]])
    }

    func testTheSpecialListSharesItsItemsAndItsLink() throws {
        let (store, _, made) = try library()
        let main = window(store)
        main.showItems([made[3], made[0]])
        let menu = try XCTUnwrap(main.moreMenu(from: main.titleView.more))
        XCTAssertEqual(menu.items.map(\.title), ["共享"])
        let share = try XCTUnwrap(menu.items.first?.submenu)
        XCTAssertEqual(share.items.map(\.title), ["拷贝", "拷贝为 JSON", "拷贝链接"])
        XCTAssertTrue(share.items.allSatisfy(\.isEnabled))
        XCTAssertEqual(try main.list.items(in: main.currentView), [made[3], made[0]])
    }

    func testAnErrandLinkWithSeveralIdsOpensTheSpecialList() throws {
        let (store, _, made) = try library()
        let main = window(store)
        main.show(.today)
        let url = URL(string: "errand://show?ids=\(made[3]),\(made[0])")!
        XCTAssertTrue(main.openLink(url, modifiers: []))
        XCTAssertEqual(main.currentView, .items([made[3], made[0]]))
    }

    func testTheSpecialListIsReadOnlyAndDoesNotSurviveARelaunch() throws {
        let (store, _, made) = try library()
        let main = window(store)
        main.showItems([made[0], made[1]])
        XCTAssertFalse(main.currentView.allowsCreate)
        main.list.createTask()
        XCTAssertEqual(main.list.modelForTesting.taskRows.count, 2, "⌘N does nothing in a set someone else picked")
        let saved = SavedWindow(view: .items([made[0], made[1]]),
                                frame: NSRect(x: 0, y: 0, width: 800, height: 600),
                                screen: nil, sidebarHidden: false, sidebarWidth: 220)
        try store.saveWindowLayout([saved])
        XCTAssertEqual(try store.windowLayout().first?.view, .today, "a transient set is not restored")
    }
}