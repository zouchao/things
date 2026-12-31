// N68：设置 › 集成改成 master-detail。左列表（240pt，N73）每行 图标＋名字＋徽章＋启用 switch，
// 底部 ＋/−；选中一行，右边详情就是那个集成的配置 pane（复用现有四个构造器）。
// 这里钉住形状与行为：左行的四件套、switch 即时生效、选中换右详情、＋ 的候选＝目录减已加、
// − 移除选中、每种最多一个、旧 select(tab:) key 落到对应行、windows 没有 Apple 日历。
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
    private var core: CoreTaskStore?

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        localizer = Localizer(languages: ["zh-Hans"])
        L10n.current = localizer
    }

    override func tearDown() {
        settings?.window?.close()
        settings = nil
        core = nil
        super.tearDown()
    }

    /// 四个服务全给齐（缺一个那一页就只剩说明文字），quickAdd 也给上：
    /// 「快速添加」那一页只在有 quickAdd 时才建，5 个 tab 要它。
    @discardableResult
    private func fixture(languages: [String] = ["zh-Hans"], defaults: UserDefaults? = nil,
                         platform: IntegrationPlatform = .macOS) throws -> SettingsWindowController {
        let defaults = defaults ?? scratchDefaults()
        let localizer = Localizer(languages: languages)
        L10n.current = localizer
        self.localizer = localizer
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 30))
        core = store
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
                                                  secrets: InMemorySecretStore(),
                                                  integrationDefaults: defaults, integrationPlatform: platform)
        settings = controller
        return controller
    }

    /// 切到集成页、把窗口摆到后面（不抢前台）并排一遍版：量位置之前界面得是真的排过的。
    /// ＋ 的菜单换成不弹的替身：NSMenu.popUp 是模态循环，会把整趟测试挂住。
    private func layout(_ settings: SettingsWindowController) throws {
        settings.presentIntegrationAddMenu = { _, _ in }
        settings.select(tab: "settings.tab.integrations")
        let window = try XCTUnwrap(settings.window)
        window.orderBack(nil)
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func press(_ button: NSButton) { button.sendAction(button.action, to: button.target) }
    private func flip(_ control: NSControl) { control.sendAction(control.action, to: control.target) }

    // MARK: 形状：5 个 tab 不变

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

    /// 别的 tab 一个字节不动：提醒页还是它自己那些控件，没有被套进集成页。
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

    // MARK: 左列表：一行一个集成，图标＋名字＋徽章＋启用 switch

    func testTheLeftListHasOneRowPerPanelMemberInCatalogOrder() throws {
        let settings = try fixture()
        try layout(settings)
        XCTAssertNil(settings.selectedIntegrationID, "刚打开还没选中任何一行")
        let rows = settings.integrationRows
        XCTAssertEqual(rows.map(\.pluginID), ["calendar", "jira", "teams", "external_add"])
        for row in rows {
            XCTAssertEqual(row.name.stringValue, localizer[try XCTUnwrap(settings.integrationRegistry.plugin(id: row.pluginID)).nameKey],
                           "\(row.pluginID) 的名字复用旧文案键")
            XCTAssertFalse(row.name.isHidden)
            XCTAssertNotNil(row.icon.image, "\(row.pluginID) 有图标")
            XCTAssertFalse(row.icon.isHidden)
            XCTAssertEqual(row.badge.stringValue, localizer[IntegrationBadge.builtIn.nameKey], "\(row.pluginID) 的徽章")
            XCTAssertFalse(row.badge.isHidden)
            XCTAssertTrue(row.toggle is NSSwitch, "\(row.pluginID) 是滑动 switch 不是勾选框")
            XCTAssertFalse(row.toggle.isHidden)
            XCTAssertNotNil(row.view.window, "\(row.pluginID) 那一行真的在窗口里")
        }
    }

    func testTheRowNamesAndBadgesAreLocalizedInEnglishToo() throws {
        let settings = try fixture(languages: ["en"])
        try layout(settings)
        XCTAssertEqual(settings.integrationRows.map(\.name.stringValue),
                       ["Calendar Events", "Jira", "Teams", "External add"])
        for row in settings.integrationRows {
            XCTAssertEqual(row.badge.stringValue, "Built-in")
        }
    }

    /// 左列表 240pt（N73：英文最长的名字也不截），右详情占剩下的；整页不横向溢出。
    func testTheMasterColumnIs240PointsAndTheDetailTakesTheRest() throws {
        let settings = try fixture()
        try layout(settings)
        settings.select(tab: "settings.tab.integrations")
        let page = try integrationPage(of: settings)
        let master = try XCTUnwrap(settings.integrationMasterForTesting)
        let detail = try XCTUnwrap(settings.integrationDetailForTesting)
        let masterFrame = master.convert(master.bounds, to: page)
        let detailFrame = detail.convert(detail.bounds, to: page)
        XCTAssertEqual(masterFrame.width, 240, accuracy: 0.5, "左列表 240pt")
        XCTAssertEqual(masterFrame.minX, 0, accuracy: 0.5, "左列表贴左边")
        XCTAssertGreaterThan(detailFrame.minX, masterFrame.maxX - 1, "右详情在左列表右边")
        XCTAssertEqual(detailFrame.maxX, page.bounds.width, accuracy: 0.5, "右详情到右边缘")
        XCTAssertGreaterThanOrEqual(detailFrame.width, 472, "右详情装得下现有 pane（标签 96＋8＋框 320＋左右 24）")
        XCTAssertEqual(masterFrame.height, page.bounds.height, accuracy: 0.5, "左列表整列到底")
    }

    // MARK: switch 即时启用

    func testTheRowSwitchEnablesTheIntegrationImmediately() throws {
        let settings = try fixture()
        try layout(settings)
        let registry = settings.integrationRegistry
        for id in ["calendar", "jira", "teams"] {
            let row = try XCTUnwrap(settings.integrationRows.first { $0.pluginID == id })
            XCTAssertEqual(row.toggle.state, .off, "\(id) 默认关")
            row.toggle.state = .on
            flip(row.toggle)
            XCTAssertTrue(try XCTUnwrap(registry.plugin(id: id)).isEnabled, "\(id) 拨一下就开")
            row.toggle.state = .off
            flip(row.toggle)
            XCTAssertFalse(try XCTUnwrap(registry.plugin(id: id)).isEnabled, "\(id) 拨回去就关")
        }
        let external = try XCTUnwrap(settings.integrationRows.first { $0.pluginID == "external_add" })
        external.toggle.state = .on
        flip(external.toggle)
        XCTAssertTrue(try XCTUnwrap(core).externalAddAllowed(), "外部添加落在核心里")
    }

    /// N73：启用态只剩左栏一处。拨左行，服务变、右边那一页的状态行跟着变（副作用没丢）。
    func testTheRowSwitchRedrawsTheDetailStatusLine() throws {
        let settings = try fixture()
        try layout(settings)
        settings.select(tab: "settings.tab.jira")
        let off = localizer["settings.jira.status.disabled"]
        XCTAssertEqual(settings.jiraStatus.stringValue, off)
        try setIntegration("jira", true, in: settings)
        XCTAssertNotEqual(settings.jiraStatus.stringValue, off, "打开后状态行不再说关着")
        try setIntegration("jira", false, in: settings)
        XCTAssertEqual(settings.jiraStatus.stringValue, off, "关掉后状态行跟着回去")
        settings.select(tab: "settings.tab.teams")
        let teamsOff = localizer["settings.teams.status.disabled"]
        XCTAssertEqual(settings.teamsStatus.stringValue, teamsOff)
        try setIntegration("teams", true, in: settings)
        XCTAssertNotEqual(settings.teamsStatus.stringValue, teamsOff)
        try setIntegration("teams", false, in: settings)
        XCTAssertEqual(settings.teamsStatus.stringValue, teamsOff)
        settings.select(tab: "settings.tab.calendar")
        let calendarOff = localizer["settings.calendar.disabled"]
        XCTAssertEqual(settings.calendarEmpty.stringValue, calendarOff)
        try setIntegration("calendar", true, in: settings)
        XCTAssertNotEqual(settings.calendarEmpty.stringValue, calendarOff)
        XCTAssertEqual(settings.calendarList.arrangedSubviews.count, 3, "打开后日历列表出来：一个账户标题＋两个日历")
        try setIntegration("calendar", false, in: settings)
        XCTAssertEqual(settings.calendarEmpty.stringValue, calendarOff)
    }

    // MARK: 选中 → 右详情

    func testSelectingARowShowsThatIntegrationsConfigurationOnTheRight() throws {
        let settings = try fixture()
        try layout(settings)
        let marks: [(String, NSView)] = [("calendar", settings.calendarPermission), ("jira", settings.jiraSite),
                                         ("teams", settings.teamsClientID),
                                         ("external_add", try XCTUnwrap(settings.integrationPaneTitles["external_add"]))]
        for (id, control) in marks {
            settings.selectIntegration(id)
            try layout(settings)
            let detail = try XCTUnwrap(settings.integrationDetailForTesting)
            XCTAssertTrue(viewDescendants(detail).contains(control), "\(id) 的配置控件在右详情里")
            XCTAssertFalse(control.isHidden, "\(id) 的配置控件没被藏")
            XCTAssertNotNil(control.window, "\(id) 的配置控件在窗口里")
            XCTAssertEqual(settings.selectedIntegrationID, id)
            // 别的集成的控件这时不在右详情里（一次只显示一个）。
            for (other, otherControl) in marks where other != id {
                XCTAssertFalse(viewDescendants(detail).contains(otherControl), "\(other) 的配置这时不显示")
            }
        }
    }

    /// N67 的 client_id 输入项在右详情里照旧能用：写偏好、状态行重估。
    func testTheTeamsClientIDFieldStillWorksInTheDetail() throws {
        let settings = try fixture()
        try layout(settings)
        settings.select(tab: "settings.tab.teams")
        let detail = try XCTUnwrap(settings.integrationDetailForTesting)
        XCTAssertTrue(viewDescendants(detail).contains(settings.teamsClientID))
        settings.teamsClientID.stringValue = "11111111-2222-3333-4444-555555555555"
        settings.teamsClientID.sendAction(settings.teamsClientID.action, to: settings.teamsClientID.target)
        XCTAssertEqual(settings.teamsClientID.stringValue, "11111111-2222-3333-4444-555555555555")
        XCTAssertNotEqual(settings.teamsStatus.stringValue, localizer["settings.teams.status.needs_configuration"],
                          "填完就不再说「还没填」")
    }

    // MARK: ＋ / −

    func testThePlusAndMinusButtonsSitAtTheBottomOfTheLeftColumn() throws {
        let settings = try fixture()
        try layout(settings)
        let master = try XCTUnwrap(settings.integrationMasterForTesting)
        let plus = settings.integrationAddButton
        let minus = settings.integrationRemoveButton
        for (button, what) in [(plus, "＋"), (minus, "−")] {
            XCTAssertTrue(viewDescendants(master).contains(button), "\(what) 在左列表底部那一条里")
            XCTAssertFalse(button.isHidden)
            XCTAssertNotNil(button.image, "\(what) 有图标")
            XCTAssertFalse(button.toolTip?.isEmpty ?? true, "\(what) 有提示")
        }
        let plusFrame = plus.convert(plus.bounds, to: master)
        let minusFrame = minus.convert(minus.bounds, to: master)
        XCTAssertLessThan(distanceFromBottom(plusFrame, in: master), 44, "＋ 贴着底边")
        XCTAssertLessThan(distanceFromBottom(minusFrame, in: master), 44, "− 贴着底边")
        XCTAssertLessThan(plusFrame.minX, minusFrame.minX, "＋ 在左，− 在右")
        XCTAssertFalse(minus.isEnabled, "还没选中任何一行时 − 不可用")
    }

    /// 坐标系翻转与否都能比：控件底边离容器底边多远。
    private func distanceFromBottom(_ frame: NSRect, in view: NSView) -> CGFloat {
        view.isFlipped ? view.bounds.height - frame.maxY : frame.minY
    }

    func testPlusOffersTheCatalogMinusWhatIsAlreadyAdded() throws {
        let settings = try fixture()
        try layout(settings)
        XCTAssertTrue(settings.integrationAddButton.isEnabled)
        press(settings.integrationAddButton)
        // N73：内置候选下面多一条分隔线＋「外部集成…」。
        let external = localizer["settings.integrations.add.external"]
        XCTAssertEqual(settings.integrationAddMenu.items.map(\.title),
                       [localizer["settings.integrations.add.none"], "", external], "四个都在面板里时只剩一个「没有可加的」占位项")
        XCTAssertFalse(try XCTUnwrap(settings.integrationAddMenu.items.first).isEnabled)
        // 移掉两个，＋ 的候选就是这两个，按目录顺序。
        XCTAssertTrue(settings.integrationRegistry.remove(id: "jira"))
        XCTAssertTrue(settings.integrationRegistry.remove(id: "calendar"))
        settings.reloadIntegrationRows()
        press(settings.integrationAddButton)
        XCTAssertEqual(settings.integrationAddMenu.items.map(\.title), ["日历事件", "Jira", "", external])
        XCTAssertTrue(settings.integrationAddMenu.items.filter { !$0.isSeparatorItem }.allSatisfy(\.isEnabled))
    }

    func testChoosingFromThePlusMenuAddsOneAndSelectsIt() throws {
        let settings = try fixture()
        try layout(settings)
        XCTAssertTrue(settings.integrationRegistry.remove(id: "teams"))
        settings.reloadIntegrationRows()
        XCTAssertEqual(settings.integrationRows.map(\.pluginID), ["calendar", "jira", "external_add"])
        press(settings.integrationAddButton)
        let item = try XCTUnwrap(settings.integrationAddMenu.items.first { $0.title == "Teams" })
        settings.addIntegrationFromMenu(item)
        XCTAssertEqual(settings.integrationRows.map(\.pluginID), ["calendar", "jira", "teams", "external_add"],
                       "加回来按目录顺序插")
        XCTAssertEqual(settings.selectedIntegrationID, "teams", "加完就选中它")
        let detail = try XCTUnwrap(settings.integrationDetailForTesting)
        XCTAssertTrue(viewDescendants(detail).contains(settings.teamsClientID), "右详情跟着换成 Teams")
        XCTAssertEqual(settings.integrationRows.filter { $0.pluginID == "teams" }.count, 1, "每种最多一个实例")
    }

    func testMinusRemovesTheSelectedRowAndTheDetailFollows() throws {
        let settings = try fixture()
        try layout(settings)
        settings.selectIntegration("teams")
        XCTAssertTrue(settings.integrationRemoveButton.isEnabled)
        press(settings.integrationRemoveButton)
        XCTAssertEqual(settings.integrationRows.map(\.pluginID), ["calendar", "jira", "external_add"])
        XCTAssertFalse(settings.integrationRegistry.members.contains { $0.id == "teams" })
        XCTAssertNotEqual(settings.selectedIntegrationID, "teams", "被移除的那一行不再选中")
        let detail = try XCTUnwrap(settings.integrationDetailForTesting)
        XCTAssertFalse(viewDescendants(detail).contains(settings.teamsClientID), "右详情换成别的了")
        XCTAssertEqual(settings.selectedIntegrationID, "calendar", "落到剩下的第一行")
        XCTAssertTrue(viewDescendants(detail).contains(settings.calendarPermission))
    }

    func testMinusIsDisabledWhenNothingIsSelectedOrThePanelIsEmpty() throws {
        let settings = try fixture()
        try layout(settings)
        settings.selectIntegration(nil)
        XCTAssertFalse(settings.integrationRemoveButton.isEnabled, "没选中就不能移除")
        for id in ["calendar", "jira", "teams", "external_add"] {
            XCTAssertTrue(settings.integrationRegistry.remove(id: id))
        }
        settings.reloadIntegrationRows()
        XCTAssertTrue(settings.integrationRows.isEmpty)
        XCTAssertFalse(settings.integrationRemoveButton.isEnabled, "面板空了也不能移除")
        XCTAssertTrue(settings.integrationAddButton.isEnabled, "＋ 还能加回来")
        press(settings.integrationAddButton)
        XCTAssertEqual(settings.integrationAddMenu.items.map(\.title), ["日历事件", "Jira", "Teams", "外部添加", "", localizer["settings.integrations.add.external"]])
    }

    // MARK: 旧 key 的兼容映射

    func testSelectingTheOldCalendarKeyLandsOnIntegrationsWithTheCalendarRowSelected() throws {
        let settings = try fixture()
        try layout(settings)
        settings.select(tab: "settings.tab.calendar")
        try assertLandsOn("calendar", settings.calendarPermission, settings)
    }

    func testSelectingTheOldJiraKeyLandsOnIntegrationsWithTheJiraRowSelected() throws {
        let settings = try fixture()
        try layout(settings)
        settings.select(tab: "settings.tab.jira")
        try assertLandsOn("jira", settings.jiraSite, settings)
    }

    func testSelectingTheOldTeamsKeyLandsOnIntegrationsWithTheTeamsRowSelected() throws {
        let settings = try fixture()
        try layout(settings)
        settings.select(tab: "settings.tab.teams")
        try assertLandsOn("teams", settings.teamsLogin, settings)
    }

    func testSelectingTheExternalAddKeyLandsOnItsRow() throws {
        let settings = try fixture()
        try layout(settings)
        settings.select(tab: "settings.external_add.section")
        try assertLandsOn("external_add", try XCTUnwrap(settings.integrationPaneTitles["external_add"]), settings)
    }

    private func assertLandsOn(_ id: String, _ control: NSView, _ settings: SettingsWindowController,
                               file: StaticString = #filePath, line: UInt = #line) throws {
        // 换了 pane 要再排一遍版：不排的话在 Errand.app 的 SDK 下量到的是没到位的几何（AppLookHost）。
        try layout(settings)
        let tabs = try XCTUnwrap(settings.tabsForTesting)
        let item = try XCTUnwrap(tabs.tabViewItems.first { $0.identifier as? String == "settings.tab.integrations" })
        XCTAssertEqual(tabs.selectedTabViewItemIndex, tabs.tabViewItems.firstIndex(of: item), file: file, line: line)
        XCTAssertEqual(settings.selectedIntegrationID, id, file: file, line: line)
        let row = try XCTUnwrap(settings.integrationRows.first { $0.pluginID == id })
        XCTAssertEqual(row.name.stringValue, localizer[try XCTUnwrap(settings.integrationRegistry.plugin(id: id)).nameKey],
                       file: file, line: line)
        try assertVisibleInDetail(control, "\(id) 的配置控件", file: file, line: line)
    }

    /// 旧 key 指向的集成被移出面板时：加回来再选中（旧入口不能变成死路）。
    func testSelectingAnOldKeyWhosePluginWasRemovedAddsItBack() throws {
        let defaults = scratchDefaults()
        let settings = try fixture(defaults: defaults)
        try layout(settings)
        XCTAssertTrue(settings.integrationRegistry.remove(id: "teams"))
        settings.reloadIntegrationRows()
        settings.select(tab: "settings.tab.teams")
        XCTAssertEqual(settings.integrationRows.map(\.pluginID), ["calendar", "jira", "teams", "external_add"])
        XCTAssertEqual(settings.selectedIntegrationID, "teams")
        try layout(settings)
        try assertVisibleInDetail(settings.teamsLogin, "Teams 登录按钮")
    }

    // MARK: 平台 gating

    func testWindowsListsNoAppleCalendarRow() throws {
        let settings = try fixture(platform: .windows)
        try layout(settings)
        XCTAssertEqual(settings.integrationRows.map(\.pluginID), ["jira", "teams", "external_add"])
        XCTAssertEqual(settings.integrationRows.map(\.name.stringValue), ["Jira", "Teams", "外部添加"])
        settings.select(tab: "settings.tab.calendar")
        XCTAssertNotEqual(settings.selectedIntegrationID, "calendar", "windows 上旧日历 key 选不出日历行")
        press(settings.integrationAddButton)
        XCTAssertFalse(settings.integrationAddMenu.items.contains { $0.title == localizer["settings.tab.calendar"] },
                       "＋ 里也没有 Apple 日历")
    }

    // MARK: 右详情：内容高了靠滚，不横向溢出

    func testTheDetailScrollsVerticallyAndNeverSideways() throws {
        let settings = try fixture()
        try layout(settings)
        let keys = ["settings.tab.calendar", "settings.tab.jira", "settings.tab.teams", "settings.external_add.section"]
        for (key, control) in zip(keys, [settings.calendarPermission, settings.jiraSite, settings.teamsLogin,
                                         try XCTUnwrap(settings.integrationPaneTitles["external_add"])]) {
            settings.select(tab: key)
            try layout(settings)
            let id = try XCTUnwrap(settings.selectedIntegrationID)
            let scroll = try XCTUnwrap(settings.integrationDetailForTesting as? NSScrollView, "\(id) 的右详情套滚动视图")
            let document = try XCTUnwrap(scroll.documentView)
            document.layoutSubtreeIfNeeded()
            XCTAssertFalse(scroll.hasHorizontalScroller, "\(id) 不左右滚")
            XCTAssertEqual(document.frame.width, scroll.contentView.bounds.width, accuracy: 0.5, "\(id) 内容不横向溢出")
            XCTAssertTrue(scroll.hasVerticalScroller, "\(id) 上下滚")
            try assertVisibleInDetail(control, "\(id) 的配置控件")
        }
    }
}

// MARK: - 共用辅助（JiraSettingsTests / TeamsSettingsTests / SettingsLookTests 重锚后的断言也用这一份）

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

/// 右详情的滚动视图（N68：master-detail 的 detail 那一半）。
@MainActor
func integrationDetail(of settings: SettingsWindowController) throws -> NSScrollView {
    try XCTUnwrap(settings.integrationDetailForTesting as? NSScrollView, "右详情套着滚动视图")
}

/// 左列表里某一行的名字标签（名字复用旧 tab 的文案键，不新造同义词）。
@MainActor
func integrationRowName(_ key: String, in settings: SettingsWindowController, localizer: Localizer) -> NSTextField? {
    guard let id = settings.integrationRegistry.catalog().first(where: { $0.nameKey == key })?.id,
          let row = settings.integrationRows.first(where: { $0.pluginID == id }) else { return nil }
    return row.name
}

/// 控件真的画在右详情里：在窗口里、自己和祖先都没被藏、并且落在滚动视图的可视区内。
@MainActor
func assertVisibleInDetail(_ view: NSView, _ what: String,
                           file: StaticString = #filePath, line: UInt = #line) throws {
    XCTAssertNotNil(view.window, "\(what) 在窗口里", file: file, line: line)
    let clip = try XCTUnwrap(view.enclosingScrollView?.contentView, "\(what) 在右详情的滚动视图里", file: file, line: line)
    var walk: NSView? = view
    while let v = walk, v !== clip {
        XCTAssertFalse(v.isHidden, "\(what) 及其祖先没被藏", file: file, line: line)
        walk = v.superview
    }
    let rect = view.convert(view.bounds, to: clip)
    XCTAssertTrue(rect.intersects(clip.bounds), "\(what) 在可视区内：\(rect) vs \(clip.bounds)", file: file, line: line)
    XCTAssertFalse(view.visibleRect.isEmpty, "\(what) 真的看得见", file: file, line: line)
}

// MARK: - N73：启用态只在左栏的 switch 上（右边的配置页没有重复的勾选框了）

/// 左栏某一行的启用 switch。
@MainActor
func integrationSwitch(_ id: String, in settings: SettingsWindowController) throws -> NSSwitch {
    try XCTUnwrap(settings.integrationRows.first { $0.pluginID == id }, "左栏有 \(id) 那一行").toggle
}

/// 像用户那样拨左栏的 switch（状态变了再发 action）。
@MainActor
func setIntegration(_ id: String, _ on: Bool, in settings: SettingsWindowController) throws {
    let toggle = try integrationSwitch(id, in: settings)
    toggle.state = on ? .on : .off
    toggle.sendAction(toggle.action, to: toggle.target)
}

/// 某个集成标题区里的「使用教程」：先选中它（按钮长在它自己的配置页上）。
@MainActor
func guideButton(_ id: String = "external_add", in settings: SettingsWindowController) throws -> NSButton {
    settings.selectIntegration(id)
    settings.window?.contentView?.layoutSubtreeIfNeeded()
    return try XCTUnwrap(settings.integrationGuideButtons[id], "\(id) 有使用教程按钮")
}
