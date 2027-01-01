// N68：集成插件的注册表与规范。内部注册表（第三方动态加载留以后），每种集成**单实例**。
// 这里钉住的是规范本身，不是界面：稳定 id、显示名文案键（复用旧 tab 的键，不新造同义词）、
// 图标、徽章（内置／插件）、支持平台、启用态 get/set、配置 pane 构造。
// 平台 gating：Apple 日历只有 macOS 有；平台值可注入，所以 windows 那一格是真的测出来的，不是假设。
// 面板成员：哪些插件已经加进面板，存本机偏好（UserDefaults ＋ 试用库前缀，照 TeamsPreferences）。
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

@MainActor
final class IntegrationRegistryTests: XCTestCase {
    private var settings: SettingsWindowController?
    private var core: CoreTaskStore?

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    override func tearDown() {
        settings?.window?.close()
        settings = nil
        core = nil
        super.tearDown()
    }

    /// 四个服务全给齐：启用态 get/set 要真的落到服务上，缺服务时那一格只能是 false。
    private func fixture(defaults: UserDefaults? = nil, languages: [String] = ["zh-Hans"],
                         platform: IntegrationPlatform = .macOS) throws -> SettingsWindowController {
        let defaults = defaults ?? scratchDefaults()
        let localizer = Localizer(languages: languages)
        L10n.current = localizer
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 30))
        core = store
        let events = FakeCalendarStore()
        events.access = .granted
        events.items = [CalendarInfo(id: "work", title: "工作", color: .fallback, sourceTitle: "iCloud")]
        let calendar = CalendarService(events: events, preferences: CalendarPreferences(defaults: defaults))
        calendar.log = { _ in }
        let jiraPreferences = JiraPreferences(defaults: defaults)
        jiraPreferences.site = "errand.atlassian.net"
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

    // MARK: 注册表：有序、按平台过滤

    func testTheCatalogListsTheFourBuiltinsInOrder() throws {
        let settings = try fixture()
        XCTAssertEqual(settings.integrationRegistry.catalog().map(\.id), ["calendar", "jira", "teams", "external_add"])
    }

    /// Apple 日历只有 macOS 有：windows 的目录里没有它，其余三个照旧、顺序不变。
    func testWindowsHasNoAppleCalendar() throws {
        let settings = try fixture(platform: .windows)
        XCTAssertEqual(settings.integrationRegistry.catalog().map(\.id), ["jira", "teams", "external_add"])
        XCTAssertNil(settings.integrationRegistry.plugin(id: "calendar"), "windows 上取不到日历插件")
    }

    /// 平台 gating 落在描述符自己身上，不只是目录里过滤一次：谁问都得到同一个答案。
    func testTheCalendarPluginDeclaresMacOSOnly() throws {
        let mac = try fixture()
        let calendar = try XCTUnwrap(mac.integrationRegistry.plugin(id: "calendar"))
        XCTAssertEqual(calendar.platforms, [.macOS])
        XCTAssertTrue(calendar.supports(.macOS))
        XCTAssertFalse(calendar.supports(.windows))
        settings?.window?.close()
        settings = nil
        let windows = try fixture(platform: .windows)
        for plugin in windows.integrationRegistry.catalog() {
            XCTAssertTrue(plugin.supports(.windows), "\(plugin.id) 出现在 windows 目录里就得支持 windows")
        }
    }

    // MARK: 描述符：id／文案键／图标／徽章

    func testEveryDescriptorCarriesAStableIDNameKeyIconAndBadge() throws {
        let settings = try fixture()
        let expected: [(id: String, key: String, symbol: String)] = [
            ("calendar", "settings.tab.calendar", "calendar"),
            ("jira", "settings.tab.jira", "checklist"),
            ("teams", "settings.tab.teams", "person.2"),
            ("external_add", "settings.external_add.section", "link"),
        ]
        let plugins = settings.integrationRegistry.catalog()
        XCTAssertEqual(plugins.count, expected.count)
        for (plugin, want) in zip(plugins, expected) {
            XCTAssertEqual(plugin.id, want.id)
            XCTAssertEqual(plugin.nameKey, want.key, "显示名复用旧 tab 的文案键，不新造同义词")
            XCTAssertEqual(plugin.symbolName, want.symbol)
            XCTAssertNotNil(plugin.icon, "\(plugin.id) 有图标")
            XCTAssertEqual(plugin.badge, .builtIn, "现在四个都是内置的")
            XCTAssertFalse(plugin.name.isEmpty)
        }
    }

    /// 徽章两种都有文案（内置／插件），两种语言都不是空串、也不是键本身。
    func testBothBadgesHaveTextInBothLanguages() throws {
        for languages in [["zh-Hans"], ["en"]] {
            let settings = try fixture(languages: languages)
            let localizer = Localizer(languages: languages)
            for badge in [IntegrationBadge.builtIn, .plugin] {
                let text = localizer[badge.nameKey]
                XCTAssertFalse(text.isEmpty)
                XCTAssertNotEqual(text, badge.nameKey, "\(languages) 的 \(badge.nameKey) 有翻译")
            }
            settings.window?.close()
            self.settings = nil
        }
        XCTAssertEqual(Localizer(languages: ["zh-Hans"])[IntegrationBadge.builtIn.nameKey], "内置")
        XCTAssertEqual(Localizer(languages: ["en"])[IntegrationBadge.builtIn.nameKey], "Built-in")
        XCTAssertEqual(Localizer(languages: ["zh-Hans"])[IntegrationBadge.plugin.nameKey], "插件")
        XCTAssertEqual(Localizer(languages: ["en"])[IntegrationBadge.plugin.nameKey], "Plug-in")
    }

    /// id 是稳定的：注册表按 id 取得到同一个描述符，取不到的返回 nil（不崩、不造假的）。
    func testLookupByIDReturnsTheSameDescriptorAndUnknownIDsAreNil() throws {
        let settings = try fixture()
        let registry = settings.integrationRegistry
        for plugin in registry.catalog() {
            XCTAssertEqual(registry.plugin(id: plugin.id)?.id, plugin.id)
        }
        XCTAssertNil(registry.plugin(id: "nope"))
        XCTAssertNil(registry.plugin(id: ""))
    }

    // MARK: 启用态 get/set：描述符包装现有的服务，不另造一份开关

    func testTheEnabledStateReadsAndWritesTheExistingService() throws {
        let settings = try fixture()
        let registry = settings.integrationRegistry
        for id in ["calendar", "jira", "teams"] {
            let plugin = try XCTUnwrap(registry.plugin(id: id))
            XCTAssertFalse(plugin.isEnabled, "\(id) 默认关")
            plugin.setEnabled(true)
            XCTAssertTrue(plugin.isEnabled, "\(id) 打开后读回来是开")
        }
        let external = try XCTUnwrap(registry.plugin(id: "external_add"))
        XCTAssertFalse(external.isEnabled)
        external.setEnabled(true)
        XCTAssertTrue(external.isEnabled)
        XCTAssertTrue(try XCTUnwrap(core).externalAddAllowed(), "外部添加落在核心里（照旧）")
        external.setEnabled(false)
        XCTAssertFalse(try XCTUnwrap(core).externalAddAllowed())
    }

    /// 没注入服务时（列表演示、没有 Jira 的测试）：读是关，写不崩。
    func testWithoutServicesTheEnabledStateIsOffAndSettingItDoesNotCrash() throws {
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 30))
        let settings = SettingsWindowController(store: store, paths: AppPaths(directory: URL(fileURLWithPath: "/tmp/none")),
                                                localizer: Localizer(languages: ["zh-Hans"]),
                                                secrets: InMemorySecretStore(),
                                                integrationDefaults: scratchDefaults())
        self.settings = settings
        for id in ["calendar", "jira", "teams"] {
            let plugin = try XCTUnwrap(settings.integrationRegistry.plugin(id: id))
            XCTAssertFalse(plugin.isEnabled)
            plugin.setEnabled(true)
            XCTAssertFalse(plugin.isEnabled, "没有服务就还是关着")
        }
    }

    /// 配置 pane 构造：描述符给的就是现有那四个构造器的产物（控件是同一批，不是新造的同名控件）。
    func testTheConfigurationPaneWrapsTheExistingControls() throws {
        let settings = try fixture()
        let registry = settings.integrationRegistry
        let marks: [(String, NSView)] = [("calendar", settings.calendarPermission), ("jira", settings.jiraSite),
                                         ("teams", settings.teamsClientID),
                                         ("external_add", try XCTUnwrap(settings.integrationPaneTitles["external_add"]))]
        for (id, control) in marks {
            let plugin = try XCTUnwrap(registry.plugin(id: id))
            let pane = plugin.makePane()
            XCTAssertTrue(viewDescendants(pane).contains(control), "\(id) 的配置 pane 里是原来那个控件")
        }
    }

    // MARK: 面板成员：默认四个、存偏好、＋ 加／− 移除、每种最多一个

    func testThePanelStartsWithTheSameFourPlugins() throws {
        let settings = try fixture()
        XCTAssertEqual(settings.integrationRegistry.members.map(\.id), ["calendar", "jira", "teams", "external_add"])
    }

    /// 存本机偏好：移除以后重新建一个窗口（相当于重启）读回来还是少了那一个。
    func testRemovingAPluginPersistsAcrossARebuild() throws {
        let defaults = scratchDefaults()
        let settings = try fixture(defaults: defaults)
        XCTAssertTrue(settings.integrationRegistry.remove(id: "teams"))
        XCTAssertEqual(settings.integrationRegistry.members.map(\.id), ["calendar", "jira", "external_add"])
        settings.window?.close()
        self.settings = nil
        let again = try fixture(defaults: defaults)
        XCTAssertEqual(again.integrationRegistry.members.map(\.id), ["calendar", "jira", "external_add"],
                       "重启后还是这三个")
    }

    /// ＋ 的候选＝目录减去已加：四个都在面板里时没有可加的。
    func testTheAddableListIsTheCatalogMinusTheMembers() throws {
        let settings = try fixture()
        XCTAssertTrue(settings.integrationRegistry.addable.isEmpty)
        XCTAssertTrue(settings.integrationRegistry.remove(id: "jira"))
        XCTAssertEqual(settings.integrationRegistry.addable.map(\.id), ["jira"])
        XCTAssertTrue(settings.integrationRegistry.remove(id: "calendar"))
        XCTAssertEqual(settings.integrationRegistry.addable.map(\.id), ["calendar", "jira"], "候选按目录顺序")
    }

    func testAddingPutsItBackInCatalogOrder() throws {
        let settings = try fixture()
        let registry = settings.integrationRegistry
        XCTAssertTrue(registry.remove(id: "calendar"))
        XCTAssertTrue(registry.remove(id: "jira"))
        XCTAssertEqual(registry.members.map(\.id), ["teams", "external_add"])
        XCTAssertTrue(registry.add(id: "jira"))
        XCTAssertEqual(registry.members.map(\.id), ["jira", "teams", "external_add"])
        XCTAssertTrue(registry.add(id: "calendar"))
        XCTAssertEqual(registry.members.map(\.id), ["calendar", "jira", "teams", "external_add"],
                       "加回来按目录顺序插，不是堆在末尾")
    }

    /// 每种最多一个实例：重复加是 no-op（返回 false，面板不变）。
    func testAddingTheSameKindTwiceDoesNotMakeASecondInstance() throws {
        let settings = try fixture()
        let registry = settings.integrationRegistry
        XCTAssertFalse(registry.add(id: "teams"), "已经在面板里了")
        XCTAssertEqual(registry.members.map(\.id), ["calendar", "jira", "teams", "external_add"])
        XCTAssertEqual(registry.members.filter { $0.id == "teams" }.count, 1)
    }

    func testRemovingSomethingThatIsNotThereIsANoOp() throws {
        let settings = try fixture()
        let registry = settings.integrationRegistry
        XCTAssertTrue(registry.remove(id: "teams"))
        XCTAssertFalse(registry.remove(id: "teams"))
        XCTAssertFalse(registry.remove(id: "nope"))
        XCTAssertEqual(registry.members.map(\.id), ["calendar", "jira", "external_add"])
    }

    // MARK: N75 移出面板＝先关再移

    /// 只记调用的假集成：看得见 setEnabled 被调了几次、给的什么值、调的时候它还在不在面板里。
    @MainActor
    private final class Probe {
        var on: Bool
        /// 关不掉的集成（外部添加写核心设置失败就是这样：报错，状态不变）。
        var stuck = false
        private(set) var calls: [Bool] = []
        private(set) var inPanelWhenCalled: [Bool] = []
        weak var registry: IntegrationRegistry?

        init(on: Bool) { self.on = on }

        func descriptor(_ id: String) -> IntegrationDescriptor {
            IntegrationDescriptor(id: id, nameKey: "settings.tab.jira", symbolName: "link", platforms: [.macOS],
                                  enabled: { self.on },
                                  setEnabled: { on in
                                      self.calls.append(on)
                                      self.inPanelWhenCalled.append(self.registry?.members.contains { $0.id == id } ?? false)
                                      if !self.stuck { self.on = on }
                                  },
                                  pane: { NSView() })
        }
    }

    private func registry(_ probes: [String: Probe]) -> IntegrationRegistry {
        let registry = IntegrationRegistry(plugins: probes.sorted { $0.key < $1.key }.map { $1.descriptor($0) },
                                           preferences: IntegrationPanelPreferences(defaults: scratchDefaults()))
        for probe in probes.values { probe.registry = registry }
        return registry
    }

    /// 开着的：关一次，再从面板里拿掉；别的集成一下都不碰。
    func testRemovingAnEnabledPluginTurnsItOffOnce() {
        let jira = Probe(on: true), teams = Probe(on: true)
        let registry = registry(["jira": jira, "teams": teams])
        XCTAssertTrue(registry.remove(id: "jira"))
        XCTAssertEqual(jira.calls, [false], "只关一次")
        XCTAssertEqual(jira.inPanelWhenCalled, [true], "先关再移")
        XCTAssertFalse(jira.on)
        XCTAssertEqual(registry.members.map(\.id), ["teams"])
        XCTAssertEqual(teams.calls, [], "别的集成不动")
        XCTAssertTrue(teams.on)
    }

    /// 本来就关着：只移除，不再调一次（关一次就会作废缓存、通知所有窗口）。
    func testRemovingADisabledPluginDoesNotTurnItOffAgain() {
        let jira = Probe(on: false)
        let registry = registry(["jira": jira])
        XCTAssertTrue(registry.remove(id: "jira"))
        XCTAssertEqual(jira.calls, [])
        XCTAssertTrue(registry.members.isEmpty)
    }

    /// 不在面板里：no-op，连开关也不碰。
    func testRemovingAPluginOutsideThePanelLeavesItsSwitchAlone() {
        let jira = Probe(on: false)
        let registry = registry(["jira": jira])
        XCTAssertTrue(registry.remove(id: "jira"))
        jira.on = true
        XCTAssertFalse(registry.remove(id: "jira"))
        XCTAssertFalse(registry.remove(id: "nope"))
        XCTAssertEqual(jira.calls, [])
        XCTAssertTrue(jira.on)
    }

    /// 关不掉就不移：不能让一个还开着的集成从面板里消失。
    func testAPluginThatCannotBeTurnedOffStaysInThePanel() {
        let jira = Probe(on: true)
        jira.stuck = true
        let registry = registry(["jira": jira])
        XCTAssertFalse(registry.remove(id: "jira"))
        XCTAssertEqual(jira.calls, [false])
        XCTAssertEqual(registry.members.map(\.id), ["jira"])
    }

    /// 加回来不自动打开。
    func testAddingAPluginBackLeavesItOff() {
        let jira = Probe(on: true)
        let registry = registry(["jira": jira])
        XCTAssertTrue(registry.remove(id: "jira"))
        XCTAssertTrue(registry.add(id: "jira"))
        XCTAssertEqual(registry.members.map(\.id), ["jira"])
        XCTAssertFalse(jira.on)
        XCTAssertEqual(jira.calls, [false], "加回来不碰开关")
    }

    /// 四个内置集成都一样：移除之后各自的服务／核心设置真的关了。
    func testRemovingEachBuiltinTurnsItOff() throws {
        let registry = try fixture().integrationRegistry
        for plugin in registry.catalog() {
            plugin.setEnabled(true)
            XCTAssertTrue(plugin.isEnabled, plugin.id)
            XCTAssertTrue(registry.remove(id: plugin.id))
            XCTAssertFalse(plugin.isEnabled, plugin.id)
        }
        XCTAssertFalse(try XCTUnwrap(core).externalAddAllowed(), "外部添加移除后，命令行和链接的写操作被拒绝")
        XCTAssertTrue(registry.members.isEmpty)
    }

    func testAddingAnUnknownIDIsANoOp() throws {
        let settings = try fixture()
        XCTAssertFalse(settings.integrationRegistry.add(id: "nope"))
        XCTAssertEqual(settings.integrationRegistry.members.map(\.id), ["calendar", "jira", "teams", "external_add"])
    }

    /// windows：日历既不在目录里，也进不了面板（存着的成员名单里有它也不列）。
    func testWindowsPanelHasNoCalendarAndCannotAddOne() throws {
        let defaults = scratchDefaults()
        let mac = try fixture(defaults: defaults)
        XCTAssertEqual(mac.integrationRegistry.members.map(\.id), ["calendar", "jira", "teams", "external_add"])
        mac.window?.close()
        settings = nil
        let windows = try fixture(defaults: defaults, platform: .windows)
        XCTAssertEqual(windows.integrationRegistry.members.map(\.id), ["jira", "teams", "external_add"])
        XCTAssertTrue(windows.integrationRegistry.addable.isEmpty)
        XCTAssertFalse(windows.integrationRegistry.add(id: "calendar"), "windows 加不进 Apple 日历")
        XCTAssertEqual(windows.integrationRegistry.members.map(\.id), ["jira", "teams", "external_add"])
    }

    /// 试用库前缀：两个库各存各的面板成员（照 TeamsPreferences 的按库 SHA256 前缀）。
    func testPanelMembershipIsIsolatedPerLibrary() {
        let defaults = scratchDefaults()
        let standard = IntegrationPanelPreferences(defaults: defaults)
        let trial = IntegrationPanelPreferences(defaults: defaults, library: URL(fileURLWithPath: "/tmp/errand-trial"))
        standard.members = ["jira", "teams"]
        XCTAssertEqual(standard.members, ["jira", "teams"])
        XCTAssertNil(trial.members, "试用库没存过就是没存过（用默认四个）")
        XCTAssertEqual(defaults.stringArray(forKey: "integrations.panel"), ["jira", "teams"], "正式库不带前缀")
        trial.members = ["teams"]
        XCTAssertEqual(trial.members, ["teams"])
        XCTAssertEqual(standard.members, ["jira", "teams"], "试用库改不动正式库")
        XCTAssertNil(defaults.stringArray(forKey: "integrations.panel")?.first { $0.hasPrefix("lib-") },
                     "键上不带别库的前缀")
    }

    func testPanelMembershipRoundTripsAndClears() {
        let defaults = scratchDefaults()
        let p = IntegrationPanelPreferences(defaults: defaults)
        XCTAssertNil(p.members)
        p.members = ["teams"]
        XCTAssertEqual(IntegrationPanelPreferences(defaults: defaults).members, ["teams"], "重新建一个读回来")
        p.members = []
        XCTAssertEqual(p.members, [], "空面板和「没存过」分得开")
        p.members = nil
        XCTAssertNil(p.members, "清掉就回到默认")
    }
}