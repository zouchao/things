// N51 Task 8（Review Focus 5）：Jira 侧边栏入口**启用后才显示**（用户拍板）。
// 开关是本地偏好（JiraPreferences.enabled），不经过核心：拨动它 → 服务通知 → 侧边栏重建。
// 这一组用假的 Jira 输入（ErrandSidebar 不依赖 ErrandApp，真的 JiraService 在应用层接进来）。

import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandSidebar

/// 侧边栏要的两件事：开关状态、状态变更通知。真的 JiraService 已经有这两个成员。
@MainActor
private final class FakeJiraSource: JiraSidebarSource {
    var isEnabled = false
    var onStatus: (() -> Void)?

    func setEnabled(_ on: Bool) {
        isEnabled = on
        onStatus?()
    }
}

@MainActor
final class SidebarJiraTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 29)

    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private func snapshot() throws -> (SidebarSnapshot, CoreTaskStore, String) {
        let store = try CoreTaskStore.inMemory(today: d)
        let area = try store.createArea("工作")
        _ = try store.createProject("发布 1.0", area: area)
        _ = try store.create(title: "买牛奶", notes: "", in: .inbox, after: nil)
        return (try store.sidebar(), store, area)
    }

    private func model(enabled: Bool) throws -> SidebarModel {
        let (snap, _, _) = try snapshot()
        return SidebarModel(snapshot: snap, collapse: SidebarCollapseState(defaults: scratchDefaults()),
                            today: d, jiraEnabled: enabled)
    }

    func testJiraHiddenWhenDisabled() throws {
        let m = try model(enabled: false)
        XCTAssertFalse(m.items.contains { $0.view == .jira })
        XCTAssertFalse(m.rows.contains { $0.shape == .item(.jira) })
    }

    /// Review Focus 5：启用 → 侧边栏出现「Jira」。
    func testJiraShownWhenEnabled() throws {
        let m = try model(enabled: true)
        XCTAssertTrue(m.items.contains { $0.view == .jira })
        let item = try XCTUnwrap(m.items.first { $0.view == .jira })
        XCTAssertEqual(item.title, "Jira")
        XCTAssertEqual(item.icon, .jira)
        XCTAssertNil(item.count, "外部工单不算进侧边栏的数字")
        XCTAssertNil(item.dueCount)
        XCTAssertEqual(item.depth, 0)
        XCTAssertTrue(m.rows.contains { $0.shape == .item(.jira) })
    }

    /// 默认不显示：不传 jiraEnabled 的调用方（演示 App、旧的测试）照旧没有这一项。
    func testJiraIsOffByDefault() throws {
        let (snap, _, _) = try snapshot()
        let m = SidebarModel(snapshot: snap, collapse: SidebarCollapseState(defaults: scratchDefaults()), today: d)
        XCTAssertFalse(m.items.contains { $0.view == .jira })
    }

    /// Jira 排在固定的几组后面、自己的项目／领域前面，和它们之间是那条横线（N22）。
    func testJiraSitsAfterTheFixedListsAndBeforeOwnLists() throws {
        let (snap, _, area) = try snapshot()
        let m = SidebarModel(snapshot: snap, collapse: SidebarCollapseState(defaults: scratchDefaults()),
                             today: d, jiraEnabled: true)
        let views = m.items.map(\.view)
        let jira = try XCTUnwrap(views.firstIndex(of: .jira))
        XCTAssertGreaterThan(jira, try XCTUnwrap(views.firstIndex(of: .logbook)))
        XCTAssertLessThan(jira, try XCTUnwrap(views.firstIndex(of: .area(area))))
        // 横线还在 Jira 后面：Jira 属于固定那一部分。
        let separator = try XCTUnwrap(m.rows.firstIndex { $0.shape == .separator })
        let jiraRow = try XCTUnwrap(m.rows.firstIndex { $0.shape == .item(.jira) })
        XCTAssertLessThan(jiraRow, separator)
    }

    /// 拨动开关 → 服务通知 → 侧边栏重建。**不经核心变更**：核心的快照一个字节都没动。
    func testToggleRebuildsSidebar() throws {
        let (_, store, _) = try snapshot()
        let before = try store.sidebar()
        let jira = FakeJiraSource()
        let sidebar = SidebarController(store: store, defaults: scratchDefaults(), jira: jira)
        XCTAssertFalse(sidebar.items.contains { $0.view == .jira })
        jira.setEnabled(true)
        XCTAssertTrue(sidebar.items.contains { $0.view == .jira }, "打开就出现")
        jira.setEnabled(false)
        XCTAssertFalse(sidebar.items.contains { $0.view == .jira }, "关掉就消失")
        jira.setEnabled(true)
        XCTAssertTrue(sidebar.items.contains { $0.view == .jira })
        XCTAssertEqual(try store.sidebar(), before, "全程没有核心变更")
    }

    /// 表格也跟着重载：行数、选中都按新的行来。
    func testTheTableReloadsWhenTheSwitchFlips() throws {
        let (_, store, _) = try snapshot()
        let jira = FakeJiraSource()
        let sidebar = SidebarController(store: store, defaults: scratchDefaults(), jira: jira)
        _ = sidebar.view
        let table = sidebar.tableForTesting
        let before = table.numberOfRows
        jira.setEnabled(true)
        XCTAssertEqual(table.numberOfRows, before + 2, "多一个空行和一行 Jira")
        sidebar.select(.jira)
        XCTAssertEqual(sidebar.selectedView, .jira)
        XCTAssertEqual(table.selectedRow, sidebar.rowsForTesting.firstIndex { $0.shape == .item(.jira) })
        jira.setEnabled(false)
        XCTAssertEqual(table.numberOfRows, before)
        XCTAssertEqual(table.selectedRow, -1, "入口没了就不选中任何一行")
    }

    /// 后来才接上 Jira（应用启动时就是这样）也能用；接上时立刻按当前开关显示。
    func testAttachingJiraLaterWorksAndDetachingStopsTheSubscription() throws {
        let (_, store, _) = try snapshot()
        let sidebar = SidebarController(store: store, defaults: scratchDefaults())
        let jira = FakeJiraSource()
        jira.isEnabled = true
        sidebar.jira = jira
        XCTAssertNotNil(jira.onStatus)
        XCTAssertTrue(sidebar.items.contains { $0.view == .jira })
        sidebar.detach()
        jira.setEnabled(false)
        XCTAssertTrue(sidebar.items.contains { $0.view == .jira }, "退订以后不再跟着变")
    }

    /// 状态回调是**追加**的：设置页也挂 onStatus，两边都要收到（不能互相覆盖）。
    func testTheStatusCallbackIsAppendedNotReplaced() throws {
        let (_, store, _) = try snapshot()
        let jira = FakeJiraSource()
        var settingsSaw = 0
        jira.onStatus = { settingsSaw += 1 }
        let sidebar = SidebarController(store: store, defaults: scratchDefaults(), jira: jira)
        jira.setEnabled(true)
        XCTAssertEqual(settingsSaw, 1, "原来挂着的回调照样收到")
        XCTAssertTrue(sidebar.items.contains { $0.view == .jira })
        sidebar.detach()
        jira.setEnabled(false)
        XCTAssertEqual(settingsSaw, 2, "退订以后只剩原来那个")
    }

    /// Jira 不是拖放目标：任务拖不到它上面（只读）。
    func testJiraIsNotADropTarget() throws {
        let m = try model(enabled: true)
        XCTAssertNil(m.destination(for: .jira))
        let row = try XCTUnwrap(m.rows.firstIndex { $0.shape == .item(.jira) })
        XCTAssertNil(m.insertion(of: .project("p"), above: row))
    }
}