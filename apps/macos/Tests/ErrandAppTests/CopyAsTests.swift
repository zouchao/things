// N30：编辑 › 拷贝为 › 纯文本、JSON、链接（Things 3.26 的 Edit › Copy As），共享 › 拷贝、拷贝为 JSON。
// 格式的细节在核心的 copy_as.rs 里测；这里看命令、菜单和剪贴板。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList
@testable import ErrandSidebar

@MainActor
final class CopyAsTests: XCTestCase {
    private var main: MainWindowController!
    private var store: CoreTaskStore!
    private var board: NSPasteboard!
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    override func setUp() async throws {
        L10n.current = Localizer(languages: ["zh-Hans"])
        store = try CoreTaskStore.inMemory(today: d)
        main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                    dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                    defaults: scratchDefaults(), frameAutosaveName: nil)
        main.window?.setFrame(NSRect(x: 120, y: 120, width: 900, height: 560), display: true)
        board = NSPasteboard(name: .init("errand.test.\(UUID())"))
        main.handler.pasteboard = board
    }

    override func tearDown() async throws {
        main.window?.close()
        main = nil
        board.releaseGlobally()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private var pasted: String? { board.string(forType: .string) }

    private func pastedObjects() throws -> [[String: Any]] {
        let data = try XCTUnwrap(pasted?.data(using: .utf8))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    private func attributes(_ object: [String: Any]?) -> [String: Any] { object?["attributes"] as? [String: Any] ?? [:] }

    private func item(_ menu: NSMenu?, _ title: String) throws -> NSMenuItem {
        try XCTUnwrap(menu?.items.first { $0.title == title }, "no \(title) in \((menu?.items ?? []).map(\.title))")
    }

    private func share(_ id: TaskID) throws -> NSMenu {
        let row = try XCTUnwrap(main.list.modelForApp.rows.firstIndex { $0.id == id })
        return try XCTUnwrap(try item(main.list.contextMenuForTesting(row: row), "共享").submenu)
    }

    private func click(_ item: NSMenuItem) { _ = item.target?.perform(item.action, with: item) }

    func testPlainTextHasTheNotesTheChecklistAndTheDeadline() throws {
        let a = try store.create(title: "交报告", notes: "带附件", in: .anytime, after: nil)
        try store.addChecklist(to: a, titles: ["草稿"], after: nil)
        try store.setDeadline([a], LocalDay(year: 2026, month: 12, day: 25))
        main.show(.anytime)
        main.list.selectIDs([a])
        let before = store.revision
        main.handler.perform("edit.copy_text")
        XCTAssertEqual(pasted, "交报告\n带附件\n- [ ] 草稿\n截止日期：2026-12-25")
        XCTAssertEqual(store.revision, before, "copying writes nothing to the library")
        XCTAssertEqual(main.list.lastAnnouncement, "已拷贝")
        L10n.current = Localizer(languages: ["en"])
        main.handler.perform("edit.copy_text")
        XCTAssertEqual(pasted, "交报告\n带附件\n- [ ] 草稿\nDeadline: 2026-12-25")
    }

    func testJSONIsOneArrayInListOrder() throws {
        let a = try store.create(title: "a", notes: "", in: .someday, after: nil)
        let b = try store.create(title: "b", notes: "", in: .someday, after: a)
        let p = try store.createProject("装修", area: nil, when: .someday)
        main.show(.someday)
        main.list.selectIDs([p, b, a])
        let order = try main.list.selection.map { try store.task($0).title }
        XCTAssertEqual(Set(order), ["a", "b", "装修"])
        main.handler.perform("edit.copy_json")
        let objects = try pastedObjects()
        XCTAssertEqual(objects.map { attributes($0)["title"] as? String }, order)
        XCTAssertEqual(objects.map { $0["type"] as? String }, order.map { $0 == "装修" ? "project" : "to-do" })
        main.handler.perform("edit.copy_text")
        XCTAssertEqual(pasted, order.joined(separator: "\n\n"))
    }

    /// 正在卡片里打的字还没存：先存再拷贝。
    func testWhatIsBeingTypedInTheCardIsCopied() throws {
        let a = try store.create(title: "a", notes: "", in: .anytime, after: nil)
        main.show(.anytime)
        main.list.selectIDs([a])
        main.list.expandCard(a)
        main.list.updateDraftForApp(title: "改过的")
        main.handler.perform("edit.copy_text")
        XCTAssertEqual(pasted, "改过的")
    }

    /// 计划里的每一期各是一段，带它那一期的日子；链接仍然只有模板的一个。
    func testForecastRowsCopyTheirOwnDates() throws {
        let t = try store.create(title: "例会", notes: "", in: .anytime, after: nil)
        try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY;BYDAY=MO"))
        main.show(.upcoming)
        let rows = main.list.modelForApp.taskRows.map(\.id).filter { CoreTaskStore.forecastKey($0)?.0 == t }.prefix(2)
        XCTAssertEqual(rows.count, 2)
        main.list.selectIDs(Set(rows))
        main.handler.perform("edit.copy_json")
        XCTAssertEqual(try pastedObjects().map { attributes($0)["when"] as? String }, ["2026-12-21", "2026-12-28"])
    }

    func testTheEditMenuHasPlainTextJSONAndLinkForTheSelectionOrTheOpenProject() throws {
        let router = CommandRouter(dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                   context: { [main] in main!.focusContext },
                                   perform: { [main] in main!.handler.perform($0) }, typeTravel: { _ in })
        for (language, edit, copyAs, titles) in [("zh-Hans", "编辑", "拷贝为", ["纯文本", "JSON", "链接"]),
                                                 ("en", "Edit", "Copy As", ["Plain Text", "JSON", "Link"])] {
            let bar = CommandMenuBuilder(catalog: .shared, keymap: .standard, localizer: Localizer(languages: [language]))
                .buildMainMenu(appName: "Errand", router: router)
            XCTAssertEqual(try item(item(bar, edit).submenu, copyAs).submenu?.items.map(\.title), titles)
        }
        let bar = CommandMenuBuilder(catalog: .shared, keymap: .standard, localizer: Localizer(languages: ["zh-Hans"]))
            .buildMainMenu(appName: "Errand", router: router)
        let menu = try XCTUnwrap(item(item(bar, "编辑").submenu, "拷贝为").submenu)
        main.show(.inbox)
        XCTAssertEqual(menu.items.map(router.validateMenuItem), [false, false, false], "nothing selected")

        let p = try store.createProject("罗马度假")
        let h = try store.createHeading("准备", in: p)
        _ = try store.create(title: "订机票", notes: "", in: .heading(h), after: nil)
        main.show(.project(p))
        XCTAssertEqual(menu.items.map(router.validateMenuItem), [true, true, true], "the open project")
        router.performMenuCommand(try item(menu, "纯文本"))
        XCTAssertEqual(pasted, "罗马度假\n\n准备\n- [ ] 订机票")
        router.performMenuCommand(try item(menu, "JSON"))
        let project = try XCTUnwrap(pastedObjects().first)
        XCTAssertEqual(project["type"] as? String, "project")
        let items = try XCTUnwrap(attributes(project)["items"] as? [[String: Any]])
        XCTAssertEqual(items.map { $0["type"] as? String }, ["heading", "to-do"])
    }

    /// Things 3.26：「new icons for Copy commands in Share menus, plus a new Copy as JSON command」。
    /// 共享 › 拷贝和拷贝为纯文本是同一段文字，发给邮件、信息的也是。
    func testShareCopiesTheSameText() throws {
        let a = try store.create(title: "买面包", notes: "全麦", in: .anytime, after: nil)
        try store.setDeadline([a], LocalDay(year: 2026, month: 12, day: 25))
        main.show(.anytime)
        main.list.selectIDs([a])
        let menu = try share(a)
        // N41：共享 › 前面多了「问问 Siri」和一条分隔线，拷贝三项往后挪两格。
        XCTAssertEqual(menu.items.prefix(5).map(\.title), ["问问 Siri", "", "拷贝", "拷贝为 JSON", "拷贝链接"])
        XCTAssertTrue(menu.items[1].isSeparatorItem)
        XCTAssertTrue(menu.items.dropFirst(2).prefix(3).allSatisfy(\.isEnabled))
        click(menu.items[2])
        XCTAssertEqual(pasted, "买面包\n全麦\n截止日期：2026-12-25")
        XCTAssertEqual(main.list.shareText, pasted)
        click(menu.items[3])
        XCTAssertEqual(try pastedObjects().map { attributes($0)["title"] as? String }, ["买面包"])
    }

    // MARK: 整个列表（N37，Things：「sharing a list as plain text」）

    /// 侧边栏每一行的共享 › 拷贝、拷贝为 JSON：那个列表里的每一项，按显示的顺序；不打开它。项目是它自己。
    func testSharingAListInTheSidebarCopiesEverythingInIt() throws {
        let family = try store.createArea("家庭")
        let a = try store.create(title: "买面包", notes: "", in: .today, after: nil)
        let b = try store.create(title: "倒垃圾", notes: "", in: .today, after: a)
        try store.setWhen([b], .on(d, evening: true))
        let c = try store.create(title: "修水龙头", notes: "", in: .area(family), after: nil)
        let p = try store.createProject("罗马度假", area: family, when: .anytime)
        _ = try store.create(title: "订机票", notes: "", in: .project(p), after: nil)
        main.show(.inbox)
        // 顺序就是打开它时看到的顺序。
        func shown(_ view: ViewID) -> [TaskID] {
            main.show(view)
            defer { main.show(.inbox) }
            return main.list.modelForApp.taskRows.map(\.id)
        }
        XCTAssertEqual(shown(.today), [a, b])
        XCTAssertEqual(Set(shown(.area(family))), [c, p])
        for (view, ids) in [(ViewID.today, shown(.today)), (.area(family), shown(.area(family))), (.project(p), [p])] {
            let menu = try sidebarShare(view)
            XCTAssertEqual(menu.items.map(\.title), ["拷贝", "拷贝为 JSON", "拷贝链接"], "\(view)")
            XCTAssertTrue(menu.items.allSatisfy(\.isEnabled))
            click(menu.items[0])
            XCTAssertEqual(pasted, try store.copyAsText(ids, deadlineLabel: "截止日期："), "\(view)")
            click(menu.items[1])
            XCTAssertEqual(pasted, try store.copyAsJSON(ids), "\(view)")
        }
        XCTAssertEqual(main.currentView, .inbox)
        main.show(.today)
        click(try sidebarShare(.today).items[0])
        XCTAssertEqual(pasted, "买面包\n\n倒垃圾")
        XCTAssertEqual(main.list.lastAnnouncement, "已拷贝 2 项")

        // 空列表没有可拷贝的，链接照样有。
        XCTAssertEqual(try sidebarShare(.someday).items.map(\.isEnabled), [false, false, true])
    }

    /// 打开着的列表拷贝看得到的：按标签筛选时只有筛出来的（Things：「share a list while it was filtered」），
    /// 藏起来的以后的项不在里面，展开后在。
    func testSharingTheOpenListCopiesWhatItShows() throws {
        let family = try store.createArea("家庭")
        let tag = try store.createTag("急")
        let a = try store.create(title: "修水龙头", notes: "", in: .area(family), after: nil)
        let b = try store.create(title: "交水费", notes: "", in: .area(family), after: a)
        let later = try store.create(title: "换窗帘", notes: "", in: .area(family), after: b)
        try store.setWhen([later], .someday)
        try store.editTags([b, later], add: [tag], remove: [])
        try store.setHideLater(true)
        main.show(.area(family))
        func copied() throws -> String? {
            click(try item(moreShare(), "拷贝"))
            return pasted
        }
        XCTAssertEqual(try copied(), "修水龙头\n\n交水费")
        main.list.setTagFilter(tag)
        XCTAssertEqual(try copied(), "交水费")
        XCTAssertEqual(main.list.modelForApp.taskRows.map(\.title), ["交水费"])
        try store.setHideLater(false)
        main.list.setTagFilter(tag)
        XCTAssertEqual(try copied(), "交水费\n\n换窗帘")
        main.list.setTagFilter(nil)
        try store.setHideLater(true)
        main.show(.inbox)
        main.reveal(later)
        XCTAssertEqual(try copied(), "修水龙头\n\n交水费\n\n换窗帘", "expanded here only (N30)")

        main.show(.tag(tag))
        XCTAssertEqual(try moreShare().items.map(\.title), ["拷贝", "拷贝为 JSON", "拷贝链接"])
        XCTAssertEqual(try copied(), "交水费\n\n换窗帘")
    }

    /// 项目页的 ··· 里也有：和没有选中项时的「拷贝为」是同一段。筛选不影响它，拷贝的是整个项目。
    func testAProjectsMoreMenuSharesTheWholeProject() throws {
        let tag = try store.createTag("急")
        let p = try store.createProject("罗马度假")
        let a = try store.create(title: "订机票", notes: "", in: .project(p), after: nil)
        _ = try store.create(title: "换欧元", notes: "", in: .project(p), after: a)
        try store.editTags([a], add: [tag], remove: [])
        main.show(.project(p))
        main.handler.perform("edit.copy_text")
        let whole = pasted
        XCTAssertEqual(whole, "罗马度假\n\n- [ ] 订机票\n- [ ] 换欧元")
        main.list.setTagFilter(tag)
        board.clearContents()
        let share = try moreShare()
        XCTAssertEqual(share.items.map(\.title), ["拷贝", "拷贝为 JSON", "拷贝链接"])
        click(share.items[0])
        XCTAssertEqual(pasted, whole)
    }

    /// 卡片里正在打的字还没存：先存再拷贝，和拷贝选中项一样。
    func testSharingTheOpenListIncludesWhatIsBeingTyped() throws {
        let a = try store.create(title: "a", notes: "", in: .anytime, after: nil)
        main.show(.anytime)
        main.list.selectIDs([a])
        main.list.expandCard(a)
        main.list.updateDraftForApp(title: "改过的")
        click(try item(sidebarShare(.anytime), "拷贝"))
        XCTAssertEqual(pasted, "改过的")
    }

    private func sidebarShare(_ view: ViewID) throws -> NSMenu {
        let row = try XCTUnwrap(main.sidebar.rowsForTesting.firstIndex { $0.shape == .item(view) }, "\(view)")
        return try XCTUnwrap(item(main.sidebar.contextMenu(forRow: row), "共享").submenu)
    }

    private func moreShare() throws -> NSMenu {
        try XCTUnwrap(item(main.moreMenu(from: main.titleView.more), "共享").submenu)
    }

    // MARK: errand copy（N37）

    /// `errand copy` 经 socket 拿到的文字，和界面放进剪贴板的一个字节不差：一项、一个项目、一个列表，三种格式。
    func testTheCommandLineGetsTheSameBytesAsTheClipboard() throws {
        let p = try store.createProject("罗马度假")
        let h = try store.createHeading("准备", in: p)
        let a = try store.create(title: "交报告 \"终稿\"", notes: "第一行\n\n第三行 🎒", in: .today, after: nil)
        _ = try store.addChecklist(to: a, titles: ["草稿"], after: nil)
        try store.setDeadline([a], LocalDay(year: 2026, month: 12, day: 25))
        let b = try store.create(title: "订机票", notes: "", in: .heading(h), after: nil)
        try store.setWhen([b], .on(d, evening: false))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("db-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let socket = dir.appendingPathComponent("errand.sock")
        var shown = 0
        let server = try store.startIPC(socket: socket, deadlineLabel: L10n["copy_as.deadline"]) { _ in shown += 1 }
        defer { server.stop() }

        let commands = [("text", "edit.copy_text", 0), ("json", "edit.copy_json", 1), ("link", "edit.copy_link", 2)]
        for (format, command, entry) in commands {
            main.show(.today)
            main.list.selectIDs([a])
            main.handler.perform(command)
            XCTAssertEqual(try ask(socket, "errand://copy?as=\(format)&id=\(a)"), pasted, "\(format) of a to-do")
            main.show(.project(p))
            main.handler.perform(command)
            XCTAssertEqual(try ask(socket, "errand://copy?as=\(format)&id=\(p)"), pasted, "\(format) of a project")
            click(try sidebarShare(.today).items[entry])
            XCTAssertEqual(try ask(socket, "errand://copy?as=\(format)&id=today"), pasted, "\(format) of a list")
            XCTAssertFalse(pasted?.isEmpty ?? true)
        }
        XCTAssertTrue(try ask(socket, "errand://copy?as=text&id=\(a)").contains("截止日期：2026-12-25"))
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(shown, 0, "copying does not bring the app forward")
    }

    /// 列表里有哪些项，命令行问核心，界面问列表：每一个列表两边都一样，隐藏以后的项时也是。
    func testTheCommandLineAndTheMenusAgreeOnEveryList() throws {
        try store.setLogMode(.immediate)
        let family = try store.createArea("家庭")
        let tag = try store.createTag("急")
        let p = try store.createProject("搬家", area: family, when: .anytime)
        let later = try store.createProject("旅行", area: family, when: .someday)
        let finished = try store.createProject("修好的")
        try store.close([finished], .completed, remaining: nil)
        let a = try store.create(title: "打包", notes: "", in: .project(p), after: nil)
        let b = try store.create(title: "写周报", notes: "", in: .area(family), after: nil)
        let c = try store.create(title: "买面包", notes: "", in: .today, after: nil)
        let e = try store.create(title: "交水费", notes: "", in: .inbox, after: nil)
        let far = try store.create(title: "体检", notes: "", in: .area(family), after: b)
        _ = try store.createNote(title: "门禁密码", notes: "", in: .anytime, after: nil)
        try store.setWhen([e], .on(d.adding(days: 1), evening: false))
        try store.setWhen([far], .on(d.adding(days: 6), evening: false))
        try store.setDeadline([a], d.adding(days: 3))
        try store.editTags([a, c, later], add: [tag], remove: [])
        let done = try store.create(title: "做完的", notes: "", in: .today, after: c)
        try store.close([done], .completed, remaining: nil)
        let gone = try store.create(title: "不要的", notes: "", in: .inbox, after: nil)
        try store.delete([gone])
        let loop = try store.create(title: "例会", notes: "", in: .anytime, after: nil)
        try store.setRepeat(loop, RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY;BYDAY=MO"))
        _ = try store.create(title: "收件", notes: "", in: .inbox, after: nil)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("db-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let socket = dir.appendingPathComponent("errand.sock")
        let server = try store.startIPC(socket: socket, deadlineLabel: L10n["copy_as.deadline"])
        defer { server.stop() }

        let views: [ViewID] = ViewID.system + [.tomorrow, .deadlines, .repeating, .allProjects, .loggedProjects, .notes,
                                               .day(d.adding(days: 6)), .area(family), .tag(tag), .project(p)]
        for hide in [false, true] {
            try store.setHideLater(hide)
            for view in views {
                let id = try XCTUnwrap(DeepLink.taskID(from: DeepLink.show(view)))
                let ids = try main.list.items(in: view)
                XCTAssertFalse(ids.isEmpty, "\(view) has something to compare")
                XCTAssertEqual(try ask(socket, "errand://copy?as=json&id=\(id)"), try store.copyAsJSON(ids), "\(view), hide \(hide)")
                XCTAssertEqual(try ask(socket, "errand://copy?as=link&id=\(id)"), DeepLink.show(view).absoluteString, "\(view)")
            }
            XCTAssertEqual(try main.list.items(in: .area(family)).contains(far), !hide)
        }
    }

    /// 发一行，读一行（和 `errand` 命令行一样），取出回复里的文字。
    private func ask(_ socket: URL, _ url: String) throws -> String {
        let nc = Process()
        nc.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        nc.arguments = ["-w", "5", "-U", socket.path]
        let (input, output) = (Pipe(), Pipe())
        nc.standardInput = input
        nc.standardOutput = output
        try nc.run()
        input.fileHandleForWriting.write(Data((url + "\n").utf8))
        let data = output.fileHandleForReading.readDataToEndOfFile()
        try input.fileHandleForWriting.close()
        nc.waitUntilExit()
        let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(reply["kind"] as? String, "text", "\(reply)")
        return try XCTUnwrap(reply["text"] as? String)
    }
}
