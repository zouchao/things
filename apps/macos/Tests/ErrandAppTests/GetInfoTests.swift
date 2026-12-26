// N26：显示简介…（Things 的 Get Info，文章 8453951：右键菜单，或选中后 Items → Get Info）。
// 任务和项目，一次一项；对话框写创建、修改、完成或取消、移入日志、移入垃圾箱的时间，按本机的地区和时区；
// Esc、「好」关掉；什么都不写进库。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandApp
@testable import ErrandList
@testable import ErrandSidebar

@MainActor
final class GetInfoTests: XCTestCase {
    private var main: MainWindowController!
    private var store: CoreTaskStore!
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private let zh = Localizer(languages: ["zh-Hans"])

    override func setUp() async throws {
        L10n.current = zh
        store = try CoreTaskStore.inMemory(today: d)
        main = MainWindowController(store: store, localizer: zh, dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                    defaults: scratchDefaults(), frameAutosaveName: nil)
        main.window?.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
        main.window?.orderFront(nil)
    }

    override func tearDown() async throws {
        main.window?.close()
        main = nil
    }

    private func todo(_ title: String, _ view: ViewID = .anytime) throws -> TaskID {
        try store.create(title: title, notes: "", in: view, after: nil)
    }

    private func infoItem(_ id: TaskID) throws -> NSMenuItem {
        let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == id })
        return try XCTUnwrap(main.list.contextMenuForTesting(row: row)?.items.first { $0.title == "显示简介…" })
    }

    private func click(_ item: NSMenuItem) { _ = item.target?.perform(item.action, with: item) }

    private var dialog: ItemInfoController? { main.popoverControllerForTesting as? ItemInfoController }

    // MARK: 可用条件

    func testEnabledForOneToDoOrProjectOnly() throws {
        let p = try store.createProject("装修", area: nil, when: .someday)
        let a = try todo("a", .someday), b = try todo("b", .someday)
        main.show(.someday)
        for id in [a, p] {
            main.list.selectIDs([id])
            XCTAssertTrue(try infoItem(id).isEnabled)
        }
        main.list.selectIDs([a, b])
        XCTAssertFalse(try infoItem(a).isEnabled, "one at a time")
        XCTAssertEqual(main.dispatcher.disabledReason(for: "todo.get_info", in: main.focusContext), .notBatch)
        main.handler.perform("todo.get_info")
        XCTAssertNil(dialog)
    }

    func testLoggedAndTrashedItemsHaveItToo() throws {
        let a = try todo("a"), b = try todo("b")
        try store.setStatus([a], .completed)
        try store.archiveCompleted()
        try store.delete([b])
        for (id, view) in [(a, ViewID.logbook), (b, .trash)] {
            main.show(view)
            let item = try infoItem(id)
            XCTAssertTrue(item.isEnabled)
            click(item)
            XCTAssertEqual(dialog?.info.id, id)
        }
    }

    /// Items 菜单里有；没有选中任务、开着项目时是这个项目（文章：点侧边栏的项目，再 Items → Get Info）。
    func testItemsMenuHasItForTheSelectionOrTheOpenProject() throws {
        let router = CommandRouter(dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                   context: { [main] in main!.focusContext },
                                   perform: { [main] in main!.handler.perform($0) }, typeTravel: { _ in })
        let bar = CommandMenuBuilder(catalog: .shared, keymap: .standard, localizer: zh)
            .buildMainMenu(appName: "Errand", router: router)
        let items = try XCTUnwrap(bar.items.first { $0.title == zh["menu.items"] }?.submenu)
        let item = try XCTUnwrap(items.items.first { $0.title == "显示简介…" })
        XCTAssertEqual(item.keyEquivalent, "", "Things has no key for it")
        main.show(.anytime)
        XCTAssertFalse(router.validateMenuItem(item), "nothing selected")

        let p = try store.createProject("罗马度假")
        let a = try todo("订机票", .project(p))
        main.show(.project(p))
        XCTAssertTrue(router.validateMenuItem(item))
        router.performMenuCommand(item)
        XCTAssertEqual(dialog?.info.id, p)
        main.list.selectIDs([a])
        router.performMenuCommand(item)
        XCTAssertEqual(dialog?.info.id, a)
    }

    func testTheSidebarsProjectRowShowsThatProject() throws {
        let p = try store.createProject("罗马度假")
        let a = try todo("a")
        main.show(.anytime)
        main.list.selectIDs([a])
        let row = try XCTUnwrap(main.sidebar.rowsForTesting.firstIndex { $0.shape == .item(.project(p)) })
        click(try XCTUnwrap(main.sidebar.contextMenu(forRow: row)?.items.first))
        XCTAssertEqual(dialog?.info.id, p, "the row that was clicked, not the selection")
    }

    func testAForecastShowsItsTemplate() throws {
        let t = try todo("例会")
        try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: "FREQ=DAILY"))
        main.show(.upcoming)
        let forecast = try XCTUnwrap(main.list.modelForApp.taskRows.map(\.id).first { CoreTaskStore.forecastKey($0) != nil })
        main.list.selectIDs([forecast])
        main.handler.perform("todo.get_info")
        XCTAssertEqual(dialog?.info.id, t)
    }

    // MARK: 内容

    private func info(_ status: TaskStatus, closed: Double? = nil, logged: Double? = nil, trashed: Double? = nil,
                      project: Bool = false) -> ItemInfo {
        func at(_ s: Double) -> Date { Date(timeIntervalSince1970: s) }
        return ItemInfo(id: "x", isProject: project, title: "交报告", status: status, createdAt: at(1_797_501_780),
                        updatedAt: at(1_797_505_440), closedAt: closed.map(at), loggedAt: logged.map(at), trashedAt: trashed.map(at))
    }

    /// 时间按地区和时区写：同一刻，上海是 24 小时制的 18:23，纽约的英文是前一个时区的 5:23 AM。
    func testDatesFollowTheLocaleAndTimeZone() throws {
        let i = info(.open)
        let shanghai = ItemInfoController.rows(i, localizer: zh, locale: Locale(identifier: "zh_CN"),
                                               timeZone: try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai")))
        XCTAssertEqual(shanghai.map(\.label), ["创建", "修改"])
        XCTAssertEqual(shanghai.map(\.value), ["2026年12月17日 18:03", "2026年12月17日 19:04"])
        let ny = ItemInfoController.rows(i, localizer: Localizer(languages: ["en"]), locale: Locale(identifier: "en_US"),
                                         timeZone: try XCTUnwrap(TimeZone(identifier: "America/New_York")))
        XCTAssertEqual(ny.map(\.label), ["Created", "Modified"])
        XCTAssertEqual(ny.map { $0.value.replacingOccurrences(of: "\u{202f}", with: " ") },
                       ["December 17, 2026 at 5:03 AM", "December 17, 2026 at 6:04 AM"])
    }

    func testOnlyTheTimesThatHappenedAreListed() {
        func labels(_ i: ItemInfo) -> [String] { ItemInfoController.rows(i, localizer: zh).map(\.label) }
        XCTAssertEqual(labels(info(.completed, closed: 3)), ["创建", "修改", "完成"])
        XCTAssertEqual(labels(info(.canceled, closed: 3, logged: 4)), ["创建", "修改", "取消", "移入日志"])
        XCTAssertEqual(labels(info(.open, trashed: 5)), ["创建", "修改", "移入垃圾箱"])
    }

    func testTheDialogShowsTheItemsTimesAndChangesNothing() throws {
        let a = try todo("交报告")
        try store.setStatus([a], .completed)
        let info = try store.itemInfo(a)
        XCTAssertEqual(try XCTUnwrap(info.closedAt).timeIntervalSinceNow, 0, accuracy: 60)
        let before = (store.history, try store.task(a).version)
        main.show(.anytime)
        main.list.selectIDs([a])
        main.handler.perform("todo.get_info")
        let shown = try XCTUnwrap(dialog)
        let texts = labels(in: shown.view)
        XCTAssertTrue(texts.contains("交报告"), "\(texts)")
        XCTAssertTrue(texts.contains("任务"), "\(texts)")
        for row in ItemInfoController.rows(info, localizer: zh) {
            XCTAssertTrue(texts.contains(row.label) && texts.contains(row.value), "\(row) in \(texts)")
        }
        XCTAssertEqual(store.history, before.0)
        XCTAssertEqual(try store.task(a).version, before.1)
    }

    func testAProjectSaysProjectAndAnUntitledToDoHasAPlaceholder() throws {
        let project = ItemInfoController(info: info(.open, project: true), localizer: zh) {}
        XCTAssertTrue(labels(in: project.view).contains("项目"))
        let blank = ItemInfo(id: "x", isProject: false, title: "", status: .open, createdAt: Date(), updatedAt: Date())
        XCTAssertTrue(labels(in: ItemInfoController(info: blank, localizer: zh) {}.view).contains("新任务"))
    }

    /// 卡片里刚打、还没自动保存的标题先存进去，对话框才不会写旧的。
    func testAnOpenCardIsSavedFirst() throws {
        let a = try todo("旧标题")
        main.show(.anytime)
        main.list.draftSaveDelay = .seconds(10)
        main.list.expandCard(a)
        main.list.updateDraftForApp(title: "新标题")
        main.handler.perform("todo.get_info")
        XCTAssertEqual(dialog?.info.title, "新标题")
    }

    // MARK: 关掉

    /// 「好」、它的回车键，和面板收到的 Esc（cancelOperation）。不发按键事件，锁屏时也测得到。
    func testEscapeAndOKClose() throws {
        let a = try todo("a")
        main.show(.anytime)
        main.list.selectIDs([a])
        main.handler.perform("todo.get_info")
        let panel = try XCTUnwrap(main.panelForTesting)
        panel.cancelOperation(nil)
        XCTAssertNil(main.panelForTesting, "Esc")
        XCTAssertNil(main.isPopoverOpenForTesting)
        main.handler.perform("todo.get_info")
        let ok = try XCTUnwrap(dialog?.okButton)
        // 不看 keyEquivalent：面板不是 key 时 AppKit 把默认按钮的它报成空的。
        XCTAssertTrue(panel.defaultButtonCell === ok.cell, "Return")
        ok.performClick(nil)
        XCTAssertNil(main.panelForTesting, "OK")
        XCTAssertNil(main.isPopoverOpenForTesting)
        XCTAssertEqual(main.list.selection, [a])
    }

    /// 真的按键。锁屏或显示器睡眠时没有窗口能成为 key，AppKit 把发给面板的按键丢掉，测不了（也会误报）。
    func testTheKeysReachTheDialog() throws {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        try XCTSkipIf((session["CGSSessionScreenIsLocked"] as? Bool) ?? false || CGDisplayIsAsleep(CGMainDisplayID()) != 0,
                      "needs an awake, unlocked display: no window becomes key otherwise")
        let a = try todo("a")
        main.show(.anytime)
        main.list.selectIDs([a])
        for key in ["\u{1b}", "\r"] {
            main.handler.perform("todo.get_info")
            let panel = try XCTUnwrap(main.panelForTesting)
            XCTAssertEqual(main.isPopoverOpenForTesting, .info)
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: key == "\r" ? 36 : 53))
            panel.sendEvent(event)
            XCTAssertNil(main.panelForTesting, key == "\r" ? "Return" : "Esc")
            XCTAssertNil(main.isPopoverOpenForTesting)
        }
    }

    func testShowingAnotherListClosesIt() throws {
        let a = try todo("a")
        main.show(.anytime)
        main.list.selectIDs([a])
        main.handler.perform("todo.get_info")
        XCTAssertNotNil(dialog)
        main.show(.inbox)
        XCTAssertNil(main.panelForTesting, "the row it hangs from is gone")
    }

    private func labels(in view: NSView) -> [String] {
        ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(labels)
    }
}
