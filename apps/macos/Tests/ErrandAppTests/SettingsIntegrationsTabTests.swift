// N64：设置页整合。日历／Jira／Teams 三个 tab 收进「集成」，和「允许外部添加」一起成为四个分组节。
// 这里钉住形状：tab 恰 5 个、四节都在集成页里且顺序不变、分组标题复用旧 tab 的文案键、
// 旧三个 select(tab:) key 仍然落到集成页并把对应节滚进屏内、内容变高靠滚动而不是裁掉。
// 控件本身的行为由 CalendarSettingsTests / JiraSettingsTests / TeamsSettingsTests 原样守着。
// 全部用假的数据源＋内存秘密存储：不出网、不碰系统日历、不碰用户的钥匙串（N66）。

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
final class SettingsIntegrationsTabTests: XCTestCase {
    private var localizer: Localizer!
    private var settings: SettingsWindowController?

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        localizer = Localizer(languages: ["zh-Hans"])
        L10n.current = localizer
    }

    override func tearDown() {
        settings?.window?.close()
        settings = nil
        super.tearDown()
    }

    /// 四个服务全给齐（缺一个那一节就只剩说明文字，量不出真实高度），quickAdd 也给上：
    /// 「快速添加」那一页只在有 quickAdd 时才建，5 个 tab 要它。
    private func fixture(languages: [String] = ["zh-Hans"]) throws -> SettingsWindowController {
        let localizer = Localizer(languages: languages)
        L10n.current = localizer
        self.localizer = localizer
        let defaults = scratchDefaults()
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 30))
        let events = FakeCalendarStore()
        events.access = .granted
        events.items = [CalendarInfo(id: "work", title: "工作", color: .fallback, sourceTitle: "iCloud"),
                        CalendarInfo(id: "home", title: "个人", color: .fallback, sourceTitle: "iCloud")]
        let calendar = CalendarService(events: events, preferences: CalendarPreferences(defaults: defaults))
        calendar.log = { _ in }
        let jiraPreferences = JiraPreferences(defaults: defaults)
        jiraPreferences.site = "errand.atlassian.net"
        jiraPreferences.email = "me@example.com"
        jiraPreferences.jql = "assignee = currentUser()"
        let jira = JiraService(store: FakeJiraStore(), preferences: jiraPreferences)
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
        return controller
    }

    /// 把窗口摆到后面（不抢前台）并排一遍版：量位置之前界面得是真的排过的。
    private func layout(_ settings: SettingsWindowController) throws {
        let window = try XCTUnwrap(settings.window)
        window.orderBack(nil)
        window.contentView?.layoutSubtreeIfNeeded()
    }

    // MARK: 形状

    func testThereAreExactlyFiveTabsAndTheOldThreeAreGone() throws {
        let settings = try fixture()
        let tabs = try XCTUnwrap(settings.tabsForTesting)
        XCTAssertEqual(tabs.tabViewItems.count, 5, "通用／快速添加／提醒／集成／高级")
        XCTAssertEqual(tabs.tabViewItems.map { $0.identifier as? String },
                       ["settings.tab.general", "settings.tab.quick_add", "settings.tab.reminders",
                        "settings.tab.integrations", "settings.tab.advanced"])
        XCTAssertEqual(tabs.tabViewItems.map(\.label), ["常规", "快速添加", "提醒", "集成", "高级"])
        for key in ["settings.tab.calendar", "settings.tab.jira", "settings.tab.teams"] {
            XCTAssertNil(tabs.tabViewItems.first { $0.identifier as? String == key }, "\(key) 不再是 tab")
        }
    }

    func testTheIntegrationsPageHoldsAllFourSectionsInOrder() throws {
        let settings = try fixture()
        try layout(settings)
        let page = try integrationPage(of: settings)
        let all = viewDescendants(page)
        // 四个节的标志控件都搬进了这一页（不是新建的同名控件）。
        for (view, what) in [(settings.calendarEnabled, "日历总开关"), (settings.jiraSite, "Jira 站点输入框"),
                             (settings.teamsLogin, "Teams 登录按钮"), (settings.externalAddToggle, "外部添加开关")] {
            XCTAssertTrue(all.contains(view), "\(what) 在集成页里")
        }
        // 顺序：日历 → Jira → Teams → 外部添加。标题在页坐标里的上下位置就是节序。
        let keys = ["settings.tab.calendar", "settings.tab.jira", "settings.tab.teams", "settings.external_add.section"]
        let tops = try keys.map { key -> CGFloat in
            let title = try XCTUnwrap(integrationHeading(key, in: page, localizer: localizer), "\(key) 的分组标题")
            let frame = title.convert(title.bounds, to: page)
            return page.isFlipped ? frame.minY : -frame.maxY
        }
        XCTAssertEqual(tops, tops.sorted(), "四节自上而下：日历 → Jira → Teams → 外部添加")
        XCTAssertEqual(try XCTUnwrap(integrationHeading("settings.external_add.section", in: page, localizer: localizer)).stringValue, localizer["settings.external_add.section"])
    }

    func testSectionHeadingsReuseTheExistingTabStrings() throws {
        for languages in [["zh-Hans"], ["en"]] {
            let settings = try fixture(languages: languages)
            try layout(settings)
            let page = try integrationPage(of: settings)
            for key in ["settings.tab.calendar", "settings.tab.jira", "settings.tab.teams"] {
                let title = try XCTUnwrap(integrationHeading(key, in: page, localizer: localizer), "\(languages) 的 \(key) 分组标题")
                XCTAssertEqual(title.stringValue, localizer[key])
                XCTAssertFalse(title.isHidden)
            }
            settings.window?.close()
            self.settings = nil
        }
    }

    // MARK: 旧 key 的兼容映射

    func testSelectingTheOldCalendarKeyLandsOnIntegrationsWithTheCalendarSectionOnScreen() throws {
        let settings = try fixture()
        try layout(settings)
        settings.select(tab: "settings.tab.calendar")
        let tabs = try XCTUnwrap(settings.tabsForTesting)
        let item = try XCTUnwrap(tabs.tabViewItems.first { $0.identifier as? String == "settings.tab.integrations" })
        XCTAssertEqual(tabs.selectedTabViewItemIndex, tabs.tabViewItems.firstIndex(of: item))
        try assertVisibleInScroll(try XCTUnwrap(integrationHeading("settings.tab.calendar", in: try integrationPage(of: settings), localizer: localizer)), "日历分组标题")
        try assertVisibleInScroll(settings.calendarEnabled, "日历总开关")
    }

    func testSelectingTheOldJiraKeyLandsOnIntegrationsWithTheJiraSectionOnScreen() throws {
        let settings = try fixture()
        try layout(settings)
        settings.select(tab: "settings.tab.jira")
        let tabs = try XCTUnwrap(settings.tabsForTesting)
        let item = try XCTUnwrap(tabs.tabViewItems.first { $0.identifier as? String == "settings.tab.integrations" })
        XCTAssertEqual(tabs.selectedTabViewItemIndex, tabs.tabViewItems.firstIndex(of: item))
        try assertVisibleInScroll(try XCTUnwrap(integrationHeading("settings.tab.jira", in: try integrationPage(of: settings), localizer: localizer)), "Jira 分组标题")
        try assertVisibleInScroll(settings.jiraSite, "Jira 站点输入框")
    }

    func testSelectingTheOldTeamsKeyLandsOnIntegrationsWithTheTeamsSectionOnScreen() throws {
        let settings = try fixture()
        try layout(settings)
        settings.select(tab: "settings.tab.teams")
        let tabs = try XCTUnwrap(settings.tabsForTesting)
        let item = try XCTUnwrap(tabs.tabViewItems.first { $0.identifier as? String == "settings.tab.integrations" })
        XCTAssertEqual(tabs.selectedTabViewItemIndex, tabs.tabViewItems.firstIndex(of: item))
        try assertVisibleInScroll(try XCTUnwrap(integrationHeading("settings.tab.teams", in: try integrationPage(of: settings), localizer: localizer)), "Teams 分组标题")
        try assertVisibleInScroll(settings.teamsLogin, "Teams 登录按钮")
    }

    // MARK: 内容变高：滚动，不裁

    func testTheIntegrationsPageScrollsSoNothingIsClipped() throws {
        let settings = try fixture()
        try layout(settings)
        settings.select(tab: "settings.tab.integrations")
        let page = try integrationPage(of: settings)
        let scroll = try XCTUnwrap(settings.externalAddToggle.enclosingScrollView)
        let document = try XCTUnwrap(scroll.documentView)
        document.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(document.frame.height, scroll.contentView.bounds.height,
                             "四节比窗口高，所以这一页要滚")
        XCTAssertFalse(scroll.hasHorizontalScroller, "只上下滚，不左右滚")
        XCTAssertEqual(document.frame.width, scroll.contentView.bounds.width, "内容不横向溢出")
        // 每一节都滚得到：没有哪一节被裁在窗口外面永远看不见。
        for (key, view, what) in [("settings.tab.calendar", settings.calendarEnabled, "日历总开关"),
                                  ("settings.tab.jira", settings.jiraSite, "Jira 站点输入框"),
                                  ("settings.tab.teams", settings.teamsLogin, "Teams 登录按钮"),
                                  ("settings.external_add.section", settings.externalAddToggle, "外部添加开关")] {
            settings.select(tab: key)
            document.layoutSubtreeIfNeeded()
            try assertVisibleInScroll(try XCTUnwrap(integrationHeading(key, in: page, localizer: localizer)), "\(what) 的分组标题")
            try assertVisibleInScroll(view, what)
        }
    }

    /// 别的 tab 一个字节不动：提醒页还是它自己那些控件，没有被套进集成页的滚动视图。
    func testTheOtherTabsStillHoldTheirOwnControls() throws {
        let settings = try fixture()
        try layout(settings)
        let tabs = try XCTUnwrap(settings.tabsForTesting)
        let reminders = try XCTUnwrap(tabs.tabViewItems.first { $0.identifier as? String == "settings.tab.reminders" })
        let view = try XCTUnwrap(reminders.viewController?.view)
        XCTAssertTrue(viewDescendants(view).contains(settings.remindersEnabled), "提醒开关还在提醒页")
        XCTAssertFalse(viewDescendants(view).contains(settings.jiraSite), "Jira 不在提醒页")
        let advanced = try XCTUnwrap(tabs.tabViewItems.first { $0.identifier as? String == "settings.tab.advanced" })
        XCTAssertTrue(viewDescendants(try XCTUnwrap(advanced.viewController?.view)).contains { $0 is NSTableView },
                      "备份表还在高级页")
    }
}

// MARK: - N64 共用辅助（JiraSettingsTests / TeamsSettingsTests 重锚后的断言也用这一份）

/// 「集成」那一页的根视图。
@MainActor
func integrationPage(of settings: SettingsWindowController) throws -> NSView {
    let tabs = try XCTUnwrap(settings.tabsForTesting)
    let item = try XCTUnwrap(tabs.tabViewItems.first { $0.identifier as? String == "settings.tab.integrations" })
    return try XCTUnwrap(item.viewController?.view)
}

@MainActor
func viewDescendants(_ view: NSView) -> [NSView] {
    view.subviews + view.subviews.flatMap(viewDescendants)
}

/// 分组标题复用旧 tab 的文案键（不新造同义词），所以按文案就找得到那一节。
@MainActor
func integrationHeading(_ key: String, in page: NSView, localizer: Localizer) -> NSTextField? {
    viewDescendants(page).compactMap { $0 as? NSTextField }.first { $0.stringValue == localizer[key] }
}

/// 节容器：生产给它标了旧 tab key 作 identifier（滚动和量间距都按它）。
@MainActor
func integrationSectionView(_ key: String, in page: NSView) -> NSView? {
    viewDescendants(page).first { $0.identifier?.rawValue == key }
}

/// 控件真的画在窗口里：在窗口里、自己和祖先都没被藏、并且落在滚动视图的可视区内。
@MainActor
func assertVisibleInScroll(_ view: NSView, _ what: String,
                           file: StaticString = #filePath, line: UInt = #line) throws {
    XCTAssertNotNil(view.window, "\(what) 在窗口里", file: file, line: line)
    let clip = try XCTUnwrap(view.enclosingScrollView?.contentView, "\(what) 在滚动视图里", file: file, line: line)
    var walk: NSView? = view
    while let v = walk, v !== clip {
        XCTAssertFalse(v.isHidden, "\(what) 及其祖先没被藏", file: file, line: line)
        walk = v.superview
    }
    let rect = view.convert(view.bounds, to: clip)
    XCTAssertTrue(rect.intersects(clip.bounds), "\(what) 在可视区内：\(rect) vs \(clip.bounds)", file: file, line: line)
    XCTAssertFalse(view.visibleRect.isEmpty, "\(what) 真的看得见", file: file, line: line)
}
