// N64 设置 › 集成的外观：四个分组节（日历 → Jira → Teams → 外部添加）收在一页里，整页纵向滚动。
// 钉住的是「不裁切」和「一条线」：内容宽等于视口宽（不横向溢出）、每一节都滚得到且标题和标志控件都在屏内、
// 分组标题和节内控件的左边缘是同一条 24pt 线、节间距 18pt、上下留白 16/20pt。
// 只量点、不取像素，所以不用 Retina 换算；不等动画、不要 key 窗口，所以不用 requireAwakeDisplay
// （同 CalendarLookTests 的第一个用例、NonRoutedTextKeyTests）。浅色、深色各跑一遍。
// 由 AppLookTests 在 Errand.app 得到的外观里再跑一遍（AppLookHost，N24/N38）。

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
final class SettingsLookTests: XCTestCase {
    private var settings: SettingsWindowController?
    private var localizer: Localizer!

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        localizer = Localizer(languages: ["zh-Hans"])
        L10n.current = localizer
    }

    override func tearDown() {
        settings?.window?.close()
        settings = nil
        NSApp.appearance = nil
        super.tearDown()
    }

    private func fixture() throws -> SettingsWindowController {
        let defaults = scratchDefaults()
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 30))
        let events = FakeCalendarStore()
        events.access = .granted
        events.items = [CalendarInfo(id: "work", title: "工作", color: .fallback, sourceTitle: "iCloud"),
                        CalendarInfo(id: "home", title: "个人", color: .fallback, sourceTitle: "iCloud")]
        let calendar = CalendarService(events: events, preferences: CalendarPreferences(defaults: defaults))
        calendar.log = { _ in }
        let preferences = JiraPreferences(defaults: defaults)
        preferences.site = "errand.atlassian.net"
        preferences.email = "me@example.com"
        preferences.jql = "assignee = currentUser()"
        let jira = JiraService(store: FakeJiraStore(), preferences: preferences)
        jira.log = { _ in }
        jira.openURL = { _ in true }
        let teamsStore = FakeTeamsStore()
        let auth = FakeTeamsAuth()
        auth.store = teamsStore
        let teams = TeamsService(store: teamsStore, auth: auth, preferences: TeamsPreferences(defaults: defaults))
        teams.log = { _ in }
        teams.openURL = { _ in true }
        let controller = SettingsWindowController(store: store, paths: AppPaths(directory: URL(fileURLWithPath: "/tmp/none")),
                                                  localizer: localizer,
                                                  quickAdd: QuickAddCoordinator(store: store, localizer: localizer, defaults: defaults),
                                                  calendar: calendar, jira: jira, teams: teams,
                                                  secrets: InMemorySecretStore())
        settings = controller
        let window = try XCTUnwrap(controller.window)
        window.orderBack(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return controller
    }

    /// 四节：分组标题的文案键 ＋ 那一节的标志控件（左边缘要和标题同一条线）。
    private var sections: [(key: String, control: (SettingsWindowController) -> NSView)] {
        [("settings.tab.calendar", { $0.calendarEnabled }),
         ("settings.tab.jira", { $0.jiraEnabled }),
         ("settings.tab.teams", { $0.teamsEnabled }),
         ("settings.external_add.section", { $0.externalAddToggle })]
    }

    /// 分组标题和节内控件的左边缘是同一条 24pt 线；标题是 13pt semibold；节间距 18；上下留白 16/20。
    func testTheFourSectionsLineUpOnOneLeftEdgeWithEvenGaps() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = try XCTUnwrap(NSAppearance(named: name))
            let settings = try fixture()
            let window = try XCTUnwrap(settings.window)
            window.appearance = NSApp.appearance
            XCTAssertEqual(window.contentView?.bounds.size, NSSize(width: 560, height: 440), "窗口尺寸没变")
            settings.select(tab: "settings.tab.integrations")
            let page = try integrationPage(of: settings)
            let scroll = try XCTUnwrap(page as? NSScrollView, "集成页整页套滚动视图")
            let document = try XCTUnwrap(scroll.documentView)
            document.layoutSubtreeIfNeeded()
            XCTAssertTrue(scroll.hasVerticalScroller, "上下滚")
            XCTAssertFalse(scroll.hasHorizontalScroller, "不左右滚")
            XCTAssertEqual(document.frame.width, scroll.contentView.bounds.width, "内容不横向溢出（\(name.rawValue)）")

            var boxes: [NSRect] = []
            for section in sections {
                let title = try XCTUnwrap(integrationHeading(section.key, in: page, localizer: localizer))
                XCTAssertEqual(title.font, .systemFont(ofSize: 13, weight: .semibold), "\(section.key) 的标题字体")
                let control = section.control(settings)
                let titleFrame = title.convert(title.bounds, to: document)
                let controlFrame = control.convert(control.bounds, to: document)
                // NSTextField 标签自带 2pt 横向 alignment inset（开关是 0）：比的是对齐边，不是裸 frame。
                let titleLeft = titleFrame.minX + title.alignmentRectInsets.left
                let controlLeft = controlFrame.minX + control.alignmentRectInsets.left
                XCTAssertEqual(titleLeft, 24, "\(section.key) 标题左边缘 24pt（\(name.rawValue)）")
                XCTAssertEqual(controlLeft, titleLeft, "\(section.key) 标题和控件同一条左边缘线")
                let box = try XCTUnwrap(integrationSectionView(section.key, in: page), "\(section.key) 的节容器")
                boxes.append(box.convert(box.bounds, to: document))
            }
            // 文档不翻转坐标系：上面那一节 y 更大。自上而下相邻两节的间距是 18pt。
            let topDown = boxes.sorted { $0.maxY > $1.maxY }
            for (upper, lower) in zip(topDown, topDown.dropFirst()) {
                XCTAssertEqual(upper.minY - lower.maxY, 18, "节间距 18pt（\(name.rawValue)）")
            }
            XCTAssertEqual(document.frame.height - topDown[0].maxY, 16, "第一节上面留 16pt")
            XCTAssertEqual(topDown[topDown.count - 1].minY, 20, "最后一节下面留 20pt")
            window.close()
            self.settings = nil
        }
    }

    /// 内容比窗口高，所以靠滚；但每一节都滚得到——没有哪一节被裁在窗口外面永远看不见。
    func testNothingIsClippedEverySectionScrollsIntoView() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = try XCTUnwrap(NSAppearance(named: name))
            let settings = try fixture()
            let window = try XCTUnwrap(settings.window)
            window.appearance = NSApp.appearance
            settings.select(tab: "settings.tab.integrations")
            let page = try integrationPage(of: settings)
            let scroll = try XCTUnwrap(page as? NSScrollView)
            let document = try XCTUnwrap(scroll.documentView)
            document.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(document.frame.height, scroll.contentView.bounds.height,
                                 "四节比窗口高，这一页要滚（\(name.rawValue)）")
            for section in sections {
                settings.select(tab: section.key)
                document.layoutSubtreeIfNeeded()
                let title = try XCTUnwrap(integrationHeading(section.key, in: page, localizer: localizer))
                try assertVisibleInScroll(title, "\(section.key) 的分组标题（\(name.rawValue)）")
                try assertVisibleInScroll(section.control(settings), "\(section.key) 的标志控件（\(name.rawValue)）")
                // 标题整个在视口里，不是只露出半行。
                let clip = scroll.contentView
                let frame = title.convert(title.bounds, to: clip)
                XCTAssertTrue(clip.bounds.contains(frame), "\(section.key) 的标题整行都在视口里：\(frame)")
            }
            window.close()
            self.settings = nil
        }
    }

    /// N67：Teams 那一节的 client_id 输入项浅色／深色都真的看得见，标签和分组标题同一条左边缘线，
    /// 框在标签右边、和 Jira 那几栏一样宽。只量点、不取像素（同这一类里另外两条）。
    func testTheTeamsClientIDFieldIsVisibleInBothAppearances() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = try XCTUnwrap(NSAppearance(named: name))
            let settings = try fixture()
            let window = try XCTUnwrap(settings.window)
            window.appearance = NSApp.appearance
            settings.select(tab: "settings.tab.teams")
            let page = try integrationPage(of: settings)
            let document = try XCTUnwrap((page as? NSScrollView)?.documentView)
            document.layoutSubtreeIfNeeded()
            let field = settings.teamsClientID
            try assertVisibleInScroll(field, "Teams client_id 输入框（\(name.rawValue)）")
            let label = try XCTUnwrap(viewDescendants(page).compactMap { $0 as? NSTextField }
                .first { $0.stringValue == localizer["settings.teams.client_id"] }, "client_id 的标签")
            try assertVisibleInScroll(label, "client_id 标签（\(name.rawValue)）")
            let heading = try XCTUnwrap(integrationHeading("settings.tab.teams", in: page, localizer: localizer))
            let headingFrame = heading.convert(heading.bounds, to: document)
            let labelFrame = label.convert(label.bounds, to: document)
            let fieldFrame = field.convert(field.bounds, to: document)
            XCTAssertEqual(labelFrame.minX + label.alignmentRectInsets.left,
                           headingFrame.minX + heading.alignmentRectInsets.left,
                           "标签和分组标题同一条左边缘线（\(name.rawValue)）")
            XCTAssertGreaterThan(fieldFrame.minX, labelFrame.maxX, "输入框在标签右边（\(name.rawValue)）")
            XCTAssertEqual(fieldFrame.width, 320, "和 Jira 那几栏一样宽（\(name.rawValue)）")
            XCTAssertEqual(labelFrame.midY, fieldFrame.midY, accuracy: 2, "标签和输入框同一行（\(name.rawValue)）")
            XCTAssertTrue(field.isEditable)
            XCTAssertFalse(field is NSSecureTextField, "公开值不打码")
            window.close()
            self.settings = nil
        }
    }

}