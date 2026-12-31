// N73：设置 › 集成页重做。用户的六条原话逐条钉住（行高那条归 N74）：
// ① 左栏已有 switch，右边不再有重复的启用勾选框；② ＋ 里有「外部集成…」，指向接入文档；
// ③ 左列表顶对齐、switch 同一竖线、右边不超出就不能滚、超出只纵向滚、文字不溢出右缘；
// ④ 教程只放到相关集成，没有教程的不显示按钮。（⑤ 关闭即隐藏在 ExternalPagesWiringTests。）
// 只量点、不取像素、不要 key 窗口：窗口 orderBack，不抢前台。中英文、浅深色各跑；AppLookTests 再跑一遍。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
final class IntegrationsPageTests: XCTestCase {
    private var settings: SettingsWindowController?
    private var localizer: Localizer!
    private let savedL10n = L10n.current
    private let ids = ["calendar", "jira", "teams", "external_add"]

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
    }

    override func tearDown() {
        settings?.usageGuideForTesting?.window?.close()
        settings?.window?.close()
        settings = nil
        NSApp.appearance = nil
        L10n.current = savedL10n   // 中英文都跑过，别把英文留给下一个测试类
        super.tearDown()
    }

    private func close() {
        settings?.usageGuideForTesting?.window?.close()
        settings?.window?.close()
        settings = nil
    }

    @discardableResult
    private func fixture(languages: [String] = ["zh-Hans"], appearance: NSAppearance.Name = .aqua,
                         access: CalendarAccess = .granted) throws -> SettingsWindowController {
        close()
        NSApp.appearance = try XCTUnwrap(NSAppearance(named: appearance))
        let defaults = scratchDefaults()
        let localizer = Localizer(languages: languages)
        L10n.current = localizer
        self.localizer = localizer
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 30))
        let events = FakeCalendarStore()
        events.access = access
        events.items = [CalendarInfo(id: "work", title: "工作", color: .fallback, sourceTitle: "iCloud")]
        let calendar = CalendarService(events: events, preferences: CalendarPreferences(defaults: defaults))
        calendar.log = { _ in }
        let jira = JiraService(store: FakeJiraStore(), preferences: JiraPreferences(defaults: defaults))
        jira.log = { _ in }
        let teamsStore = FakeTeamsStore()
        let auth = FakeTeamsAuth()
        auth.loggedIn = true
        auth.store = teamsStore
        let teams = TeamsService(store: teamsStore, auth: auth, preferences: TeamsPreferences(defaults: defaults))
        teams.log = { _ in }
        let controller = SettingsWindowController(store: store, paths: AppPaths(directory: URL(fileURLWithPath: "/tmp/none")),
                                                  localizer: localizer, calendar: calendar, jira: jira, teams: teams,
                                                  secrets: InMemorySecretStore(), integrationDefaults: defaults)
        settings = controller
        controller.presentIntegrationAddMenu = { _, _ in }
        controller.openDocument = { _ in XCTFail("没点文档按钮就打开了浏览器") }
        controller.select(tab: "settings.tab.integrations")
        let window = try XCTUnwrap(controller.window)
        window.appearance = NSApp.appearance
        window.orderBack(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return controller
    }

    private func layout() { settings?.window?.contentView?.layoutSubtreeIfNeeded() }
    private func press(_ button: NSButton) { button.sendAction(button.action, to: button.target) }

    private func forEveryLook(_ body: (SettingsWindowController, String) throws -> Void) throws {
        for languages in [["zh-Hans"], ["en"]] {
            for name in [NSAppearance.Name.aqua, .darkAqua] {
                try body(fixture(languages: languages, appearance: name), "\(languages[0]) \(name.rawValue)")
            }
        }
    }

    // MARK: ① 右边不再有启用勾选框

    /// 日历那一页的「勾选哪些日历」是配置，不是启用开关：它们在 calendarList 里，排除掉；其余一个都不许有。
    /// AppKit 读不回按钮是不是勾选框，所以按标题查：右边剩下的按钮只有这几个动作。
    func testNoPaneHasAnEnableCheckbox() throws {
        let settings = try fixture()
        let actions = Set(["settings.calendar.authorize", "settings.calendar.open_system", "settings.calendar.reload",
                           "settings.jira.verify", "settings.teams.login", "settings.teams.relogin",
                           "settings.teams.logout", "settings.teams.reload", "settings.integrations.guide"].map { localizer[$0] })
        for id in ids {
            settings.selectIntegration(id)
            layout()
            let document = try XCTUnwrap(integrationDetail(of: settings).documentView)
            let inList = Set(viewDescendants(settings.calendarList).map(ObjectIdentifier.init))
            for view in viewDescendants(document) where !inList.contains(ObjectIdentifier(view)) {
                XCTAssertFalse(view is NSSwitch, "\(id) 右边没有第二个 switch")
                if let button = view as? NSButton {
                    XCTAssertTrue(actions.contains(button.title), "\(id) 右边多了一个「\(button.title)」")
                }
            }
        }
    }

    /// 顶上是标题区：集成名（semibold 15）＋说明在它下面。
    func testEveryPaneStartsWithItsNameAndNote() throws {
        try forEveryLook { settings, look in
            let notes = ["calendar": "settings.calendar.note", "jira": "settings.jira.note",
                         "teams": "settings.teams.note", "external_add": "settings.external_add.note"]
            for id in ids {
                settings.selectIntegration(id)
                layout()
                let document = try XCTUnwrap(integrationDetail(of: settings).documentView)
                let title = try XCTUnwrap(settings.integrationPaneTitles[id], "\(id) \(look)")
                let plugin = try XCTUnwrap(settings.integrationRegistry.plugin(id: id))
                XCTAssertEqual(title.stringValue, localizer[plugin.nameKey])
                XCTAssertEqual(title.font, .systemFont(ofSize: 15, weight: .semibold))
                try assertVisibleInDetail(title, "\(id) 标题（\(look)）")
                let note = try XCTUnwrap(viewDescendants(document).compactMap { $0 as? NSTextField }
                    .first { $0.stringValue == localizer[notes[id]!] }, "\(id) 的说明（\(look)）")
                let clip = try integrationDetail(of: settings).contentView
                XCTAssertGreaterThanOrEqual(note.convert(note.bounds, to: clip).minY,
                                            title.convert(title.bounds, to: clip).maxY - 1, "说明在标题下面（\(look)）")
            }
        }
    }

    // MARK: ③ 左列表：顶对齐、switch 同一竖线

    func testTheRowsStartAtTheTopAndTheSwitchesShareOneColumn() throws {
        try forEveryLook { settings, look in
            settings.selectIntegration("jira")
            layout()
            let rows = settings.integrationRows
            let clip = try XCTUnwrap(rows.first?.view.enclosingScrollView?.contentView)
            XCTAssertTrue(clip.isFlipped, "从上往下排（\(look)）")
            let first = try XCTUnwrap(rows.first).view
            XCTAssertLessThanOrEqual(first.convert(first.bounds, to: clip).minY, 9, "第一行贴顶（\(look)）")
            let right = rows.map { $0.toggle.convert($0.toggle.bounds, to: clip).maxX }
            for x in right { XCTAssertEqual(x, right[0], accuracy: 0.5, "switch 同一竖线（\(look)）：\(right)") }
            for row in rows {
                let frame = row.view.convert(row.view.bounds, to: clip)
                XCTAssertEqual(frame.height, 32, accuracy: 0.5, "行等高（\(look)）")
                XCTAssertEqual(frame.width, clip.bounds.width, accuracy: 0.5)
                XCTAssertLessThanOrEqual(row.toggle.convert(row.toggle.bounds, to: clip).maxX, clip.bounds.width, look)
                XCTAssertEqual(row.toggle.frame.size.width, row.toggle.fittingSize.width, accuracy: 4.5, "switch 没被压窄（\(look)）")
                let selection = row.view.selection
                let box = selection.convert(selection.bounds, to: row.view)
                XCTAssertEqual(box.minX, 6, accuracy: 0.5, "选中底左右各缩 6（\(look)）")
                XCTAssertEqual(row.view.bounds.width - box.maxX, 6, accuracy: 0.5, look)
                XCTAssertEqual(selection.color, row.pluginID == "jira" ? Theme.sidebarSelection : .clear, look)
            }
            if AppLookHost.isCurrent {
                // Errand.app 的外观里（switch 38pt）最长的英文名字也放得下，不截断。
                for row in rows {
                    XCTAssertGreaterThanOrEqual(row.name.frame.width + 0.5, row.name.intrinsicContentSize.width,
                                                "「\(row.name.stringValue)」没截断（\(look)）")
                }
            }
        }
    }

    /// 名字长得离谱时截断的是名字，switch 和徽章留在原位。
    func testALongNameTruncatesInsteadOfPushingTheSwitchOut() throws {
        let settings = try fixture()
        let rows = settings.integrationRows
        let row = rows[1]
        let before = row.toggle.convert(row.toggle.bounds, to: row.view)
        row.name.stringValue = String(repeating: "一个非常长的集成名字", count: 6)
        layout()
        XCTAssertEqual(row.toggle.convert(row.toggle.bounds, to: row.view), before)
        XCTAssertLessThanOrEqual(row.name.frame.maxX, row.badge.frame.minX)
        XCTAssertLessThanOrEqual(row.badge.frame.maxX, row.toggle.frame.minX)
        XCTAssertGreaterThan(row.name.frame.width, 20)
    }

    // MARK: ③ 右详情：滚动与文字

    /// 真的滚轮事件（只交给这个滚动视图，不发到系统里）。
    /// AppKit 异步处理滚轮：给了 `until` 就等到它成立（最多 3 秒），没给就等固定一小会儿（断言「没动」用）。
    private func wheel(_ scroll: NSScrollView, dx: Int32 = 0, dy: Int32 = 0, until done: (() -> Bool)? = nil) throws {
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                          wheel1: dy, wheel2: dx, wheel3: 0))
        scroll.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
        guard let done else { return RunLoop.main.run(until: Date().addingTimeInterval(0.15)) }
        let deadline = Date().addingTimeInterval(3)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    func testShortContentSitsAtTheTopAndCannotScroll() throws {
        try forEveryLook { settings, look in
            settings.selectIntegration("external_add")
            layout()
            let scroll = try integrationDetail(of: settings)
            let clip = scroll.contentView, document = try XCTUnwrap(scroll.documentView)
            XCTAssertTrue(clip.isFlipped, look)
            XCTAssertLessThan(document.frame.height, clip.bounds.height, "短内容是自然高度（\(look)）")
            XCTAssertEqual(document.frame.minY, 0, accuracy: 0.5, "顶对齐（\(look)）")
            let title = try XCTUnwrap(settings.integrationPaneTitles["external_add"])
            XCTAssertLessThan(title.convert(title.bounds, to: clip).minY, 32, "标题在最上面（\(look)）")
            for (dx, dy) in [(0, -300), (0, 300), (-300, 0), (300, 0)] as [(Int32, Int32)] {
                try wheel(scroll, dx: dx, dy: dy)
                XCTAssertEqual(clip.bounds.origin, .zero, "滚不动（\(look)，\(dx),\(dy)）")
            }
            for y in [-200, 50, 500] as [CGFloat] {
                let to = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 80, y: y), size: clip.bounds.size))
                XCTAssertEqual(to.origin, .zero, "哪里都去不了（\(look)）")
            }
            XCTAssertEqual(scroll.verticalScrollElasticity, .none, "不能空滑（\(look)）")
            XCTAssertEqual(scroll.horizontalScrollElasticity, .none, look)
        }
    }

    func testLongContentScrollsVerticallyOnly() throws {
        let settings = try fixture()
        settings.selectIntegration("jira")
        settings.window?.setContentSize(NSSize(width: 720, height: 260))
        layout()
        let scroll = try integrationDetail(of: settings)
        let clip = scroll.contentView, document = try XCTUnwrap(scroll.documentView)
        XCTAssertGreaterThan(document.frame.height, clip.bounds.height, "窗口矮了，内容超出")
        XCTAssertEqual(clip.bounds.origin, .zero)
        try wheel(scroll, dx: -200)
        XCTAssertEqual(clip.bounds.origin.x, 0, "永不横向滚")
        try wheel(scroll, dy: -60) { clip.bounds.origin.y > 0 }
        XCTAssertGreaterThan(clip.bounds.origin.y, 0, "真的能往下滚")
        try wheel(scroll, dy: -5000) { clip.bounds.maxY >= document.frame.height - 1 }
        XCTAssertEqual(clip.bounds.origin.x, 0, "纵向滚的时候也不横移")
        XCTAssertEqual(clip.bounds.maxY, document.frame.height, accuracy: 1, "滚到底为止，不多滑")
        let status = settings.jiraStatus
        XCTAssertLessThanOrEqual(status.convert(status.bounds, to: clip).maxY, clip.bounds.maxY + 0.5, "最后一行滚得出来")
        settings.selectIntegration("teams")
        XCTAssertEqual(clip.bounds.origin, .zero, "换一个集成从头看")
    }

    /// 每个控件都在栏里：右边缘不越 24pt 边距；会换行的文字高度够、宽度不是一折一字。
    func testNothingOverflowsTheRightEdgeAndTextWrapsFully() throws {
        try forEveryLook { settings, look in
            for access in [true, false] {
                for id in ids {
                    try setIntegration(id, access, in: settings)
                    settings.selectIntegration(id)
                    layout()
                    let scroll = try integrationDetail(of: settings)
                    let clip = scroll.contentView, document = try XCTUnwrap(scroll.documentView)
                    XCTAssertEqual(document.frame.width, clip.bounds.width, accuracy: 0.5, "\(id)（\(look)）")
                    let nested = Set((viewDescendants(settings.calendarList) + viewDescendants(settings.jiraQuery)).map(ObjectIdentifier.init))
                    for view in viewDescendants(document) where view is NSControl && !nested.contains(ObjectIdentifier(view)) {
                        if view.isHiddenOrHasHiddenAncestor || view.superview is NSButton || view is NSScroller { continue }
                        let rect = view.convert(view.alignmentRect(forFrame: view.bounds), to: clip)
                        XCTAssertLessThanOrEqual(rect.maxX, clip.bounds.maxX - 24 + 2.5, "\(id) 溢出右缘（\(look)）：\(view)")
                        guard let label = view as? NSTextField, label.cell?.wraps == true, !label.stringValue.isEmpty else { continue }
                        XCTAssertGreaterThan(rect.width, 380, "\(id) 说明占满栏宽（\(look)）")
                        let needed = try XCTUnwrap(label.cell).cellSize(forBounds:
                            NSRect(x: 0, y: 0, width: label.bounds.width, height: .greatestFiniteMagnitude)).height
                        XCTAssertGreaterThanOrEqual(label.bounds.height + 0.5, needed, "\(id) 说明没被截（\(look)）：\(label.stringValue)")
                    }
                }
            }
        }
    }

    /// 表单：标签列同宽，字段左右边缘各自同一条线。
    func testTheFormFieldsShareTheirEdges() throws {
        try forEveryLook { settings, look in
            settings.selectIntegration("jira")
            layout()
            let document = try XCTUnwrap(integrationDetail(of: settings).documentView)
            let query = try XCTUnwrap(settings.jiraQuery.enclosingScrollView)
            let boxes = ([settings.jiraSite, settings.jiraEmail, settings.jiraToken, query] as [NSView])
                .map { $0.convert($0.alignmentRect(forFrame: $0.bounds), to: document) }
            for box in boxes {
                XCTAssertEqual(box.minX, boxes[0].minX, accuracy: 0.5, look)
                XCTAssertEqual(box.maxX, boxes[0].maxX, accuracy: 0.5, look)
                XCTAssertGreaterThan(box.width, 280, look)
            }
        }
    }

    // MARK: ④ 教程按集成放

    /// 截图里看出来的几处（N73）：默认窗口里四页都整页看得见（日历页没话说时不留空行）；
    /// 左右两条底栏的分隔线在同一高度；占位文字不截断；表单标签的写法一致（都不带冒号）。
    func testTheDefaultWindowShowsEveryPaneWholeAndTidy() throws {
        try forEveryLook { settings, look in
            try setIntegration("calendar", true, in: settings)
            settings.refreshCalendar()
            XCTAssertEqual(settings.calendarEmpty.stringValue, "", look)
            XCTAssertTrue(settings.calendarEmpty.isHidden, "没话说就不占一行（\(look)）")
            for id in ids {
                settings.selectIntegration(id)
                layout()
                let detail = try integrationDetail(of: settings)
                let height = try XCTUnwrap(detail.documentView).frame.height
                XCTAssertLessThanOrEqual(height, detail.contentView.bounds.height,
                                         "\(id) 不用滚就看得全（\(look)）")
            }
            let root = try XCTUnwrap(settings.window?.contentView)
            let lines = viewDescendants(root).compactMap { $0 as? NSBox }
                .map { $0.convert($0.bounds, to: root) }.filter { $0.width > 200 && $0.height < 10 }
            XCTAssertEqual(lines.count, 2, look)
            XCTAssertEqual(try XCTUnwrap(lines.first).midY, try XCTUnwrap(lines.last).midY, accuracy: 0.6, "两条底栏线对齐（\(look)）")
            for field in [settings.jiraToken, settings.jiraSite, settings.jiraEmail, settings.teamsClientID] as [NSTextField] {
                let text = (field.placeholderString ?? "") as NSString
                let width = text.size(withAttributes: [.font: try XCTUnwrap(field.font)]).width
                XCTAssertLessThanOrEqual(width + 8, field.frame.width, "\(text) 放得下（\(look)）")
            }
            for key in ["settings.jira.site", "settings.jira.email", "settings.jira.token", "settings.jira.jql",
                        "settings.teams.client_id", "settings.teams.account"] {
                XCTAssertFalse(localizer[key].hasSuffix(":") || localizer[key].hasSuffix("："), "\(key)（\(look)）")
            }
        }
    }

    func testOnlyIntegrationsWithAGuideShowTheButton() throws {
        try forEveryLook { settings, look in
            for (id, sections) in [("calendar", []), ("jira", ["jira"]), ("teams", ["teams"]),
                                   ("external_add", ["cli", "url", "external"])] as [(String, [String])] {
                XCTAssertEqual(settings.integrationRegistry.plugin(id: id)?.guideSections, sections, id)
                settings.selectIntegration(id)
                layout()
                let document = try XCTUnwrap(integrationDetail(of: settings).documentView)
                let shown = viewDescendants(document).compactMap { $0 as? NSButton }
                    .filter { $0.title == localizer["settings.integrations.guide"] && !$0.isHiddenOrHasHiddenAncestor }
                XCTAssertEqual(shown.count, sections.isEmpty ? 0 : 1, "\(id)（\(look)）")
            }
            // 页级那一条没了：详情顶到页面最上面。
            let page = try integrationPage(of: settings), scroll = try integrationDetail(of: settings)
            let frame = scroll.convert(scroll.bounds, to: page)
            XCTAssertEqual(page.isFlipped ? frame.minY : page.bounds.height - frame.maxY, 0, accuracy: 0.5, look)
        }
    }

    /// 同一个窗口换内容：先开 Jira，再开外部添加、Teams，看到的只是自己那几节（Review Focus 4）。
    func testTheGuideWindowShowsOnlyTheChosenIntegration() throws {
        let settings = try fixture()
        let key = NSApp.keyWindow
        var windows: [NSWindow] = []
        for (id, sections) in [("jira", ["jira"]), ("external_add", ["cli", "url", "external"]), ("teams", ["teams"])] {
            press(try guideButton(id, in: settings))
            let guide = try XCTUnwrap(settings.usageGuideForTesting)
            let window = try XCTUnwrap(guide.window)
            windows.append(window)
            XCTAssertEqual(guide.sections.map(\.id), sections)
            let name = localizer[try XCTUnwrap(settings.integrationRegistry.plugin(id: id)).nameKey]
            XCTAssertTrue(window.title.contains(name), window.title)
            window.contentView?.layoutSubtreeIfNeeded()
            let texts = viewDescendants(try XCTUnwrap(window.contentView)).compactMap { ($0 as? NSTextField)?.stringValue }
            let all = UsageGuide().sections(localizer: localizer)
            for section in all {
                XCTAssertEqual(texts.contains(section.title), sections.contains(section.id), "\(id) 里的 \(section.id)")
            }
            let scroll = try XCTUnwrap(window.contentView as? NSScrollView)
            XCTAssertEqual(scroll.contentView.bounds.origin, .zero, "从头看")
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 40))
            XCTAssertTrue(window.isVisible)
            XCTAssertFalse(window.isKeyWindow)
            XCTAssertIdentical(NSApp.keyWindow, key, "不抢前台")
        }
        XCTAssertTrue(windows.allSatisfy { $0 === windows[0] }, "复用一个窗口")
    }

    /// 教程里写的值对着实现核对：写错一个字符用户就登不上。
    func testTheGuidesMatchTheImplementation() throws {
        for languages in [["zh-Hans"], ["en"]] {
            let l = Localizer(languages: languages)
            let sections = UsageGuide().sections(["jira", "teams"], localizer: l)
            XCTAssertEqual(sections.map(\.id), ["jira", "teams"])
            for section in sections {
                XCTAssertFalse(section.rows.isEmpty)
                for text in [section.title, section.note] + section.rows.map(\.detail) {
                    XCTAssertFalse(text.hasPrefix("guide."), "\(languages) 漏翻：\(text)")
                }
            }
            let jira = sections[0].rows.map(\.syntax), teams = sections[1].rows.map(\.syntax)
            XCTAssertTrue(jira.contains("https://id.atlassian.com/manage-profile/security/api-tokens"))
            XCTAssertTrue(jira.contains { $0.contains("currentUser()") }, "JQL 示例")
            XCTAssertTrue(teams.contains(OAuthConfig.defaultRedirectURI))
            XCTAssertTrue(teams.contains(OAuthConfig(clientID: "x").scopeValue))
        }
    }

    // MARK: ② 外部集成入口

    func testThePlusMenuOffersExternalIntegrations() throws {
        let settings = try fixture()
        press(settings.integrationAddButton)
        let items = settings.integrationAddMenu.items
        let item = try XCTUnwrap(items.last)
        XCTAssertEqual(item.title, localizer["settings.integrations.add.external"])
        XCTAssertTrue(item.isEnabled)
        XCTAssertTrue(items[items.count - 2].isSeparatorItem)
        let members = settings.integrationRegistry.members.map(\.id)
        var opened: [URL] = []
        settings.openDocument = { opened.append($0) }
        for (response, count) in [(NSApplication.ModalResponse.alertSecondButtonReturn, 0), (.alertFirstButtonReturn, 1)] {
            var shown = 0
            settings.presentExternalIntegrationNotice = { [localizer] alert, window, done in
                shown += 1
                XCTAssertIdentical(window, settings.window, "附在设置窗口上")
                XCTAssertEqual(alert.informativeText, localizer!["settings.integrations.external.note"])
                XCTAssertEqual(alert.buttons.map(\.title),
                               [localizer!["settings.integrations.external.docs"], localizer!["settings.cancel"]])
                XCTAssertTrue(opened.isEmpty, "说明出来时还没开浏览器")
                done(response)
            }
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            XCTAssertEqual(shown, 1)
            XCTAssertEqual(opened.count, count)
        }
        XCTAssertEqual(opened, [IntegrationDocs.url])
        XCTAssertEqual(settings.integrationRegistry.members.map(\.id), members, "面板成员没变")
        XCTAssertEqual(settings.integrationRows.map(\.pluginID), members)
    }

    func testTheDocumentationExistsWhereTheLinkPoints() throws {
        XCTAssertEqual(IntegrationDocs.path, "docs/integrations.md")
        XCTAssertEqual(IntegrationDocs.url.absoluteString,
                       "https://github.com/zouchao/things/blob/main/" + IntegrationDocs.path)
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let doc = try String(contentsOf: root.appendingPathComponent(IntegrationDocs.path), encoding: .utf8)
        for field in ["nameKey", "symbolName", "badge", "platforms", "isEnabled", "setEnabled", "makePane",
                      "guideSections", "errand://", "规划中"] {
            XCTAssertTrue(doc.contains(field), "文档写了 \(field)")
        }
        let readme = try String(contentsOf: root.appendingPathComponent("README.md"), encoding: .utf8)
        XCTAssertTrue(readme.contains("](\(IntegrationDocs.path))"), "README 链接它")
    }
}
