// N51 Task 7：列表接上 Jira 以后。工单只读——不能选、不能拖、不进 ⌘A、不算进计数；
// 核心不服务 .jira（loadPage 短路），标题走 RowFormat 的回退；工单变了会重查；打印和复制不带工单。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandList

@MainActor
private final class FakeJira: JiraIssuesProviding {
    var stored: [JiraIssue] = []
    var opened: [JiraIssue] = []
    var listOpens = 0
    private var handlers: [UInt64: () -> Void] = [:]
    private var next: UInt64 = 1

    func issues() -> [JiraIssue] { stored }
    func subscribe(_ handler: @escaping () -> Void) -> UInt64 {
        let token = next; next += 1; handlers[token] = handler; return token
    }
    func unsubscribe(_ token: UInt64) { handlers[token] = nil }
    func open(_ issue: JiraIssue) { opened.append(issue) }
    func listOpened() { listOpens += 1 }
    func changed() { for h in handlers.values { h() } }
    var subscriberCount: Int { handlers.count }
}

@MainActor
final class JiraListControllerTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 29)

    override func setUp() {
        super.setUp()
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private func issue(_ key: String, _ summary: String, category: String = "indeterminate",
                       due: LocalDay? = nil) -> JiraIssue {
        JiraIssue(id: key, key: key, summary: summary, statusName: category == "done" ? "已完成" : "进行中",
                  statusCategory: category, assignee: "邹超", dueDate: due, priority: "Medium",
                  issueType: "Task", projectKey: "PROJ")
    }

    private struct Fixture {
        let store: CoreTaskStore
        let controller: TaskListController
        let jira: FakeJira
        let ids: [TaskID]
    }

    private func fixture(_ view: ViewID = .jira, issues: [JiraIssue] = []) throws -> Fixture {
        let store = try CoreTaskStore.inMemory(today: d)
        var ids: [TaskID] = []
        for title in ["买牛奶", "写周报"] {
            ids.append(try store.create(title: title, notes: "", in: .inbox, after: ids.last))
        }
        let jira = FakeJira()
        jira.stored = issues
        let controller = TaskListController(store: store, view: view)
        controller.jira = jira
        controller.view.frame = NSRect(x: 0, y: 0, width: 480, height: 600)
        controller.tableForTesting.layoutSubtreeIfNeeded()
        return Fixture(store: store, controller: controller, jira: jira, ids: ids)
    }

    /// 核心不服务 .jira：loadPage 在查核心之前短路，返回空的 ViewResult。
    /// 库里那两条收件箱任务一条都不出现在这一页上。
    func testJiraViewShortCircuitsCore() throws {
        let f = try fixture(issues: [issue("PROJ-1", "修登录超时")])
        let (result, tags) = try f.controller.loadPage(.jira, store: f.store)
        XCTAssertEqual(result.view, .jira)
        XCTAssertTrue(result.sections.isEmpty)
        XCTAssertTrue(result.rows.isEmpty)
        XCTAssertTrue(tags.isEmpty)
        XCTAssertEqual(f.controller.modelForTesting.taskRows.count, 0, "核心里的任务不进这一页")
        XCTAssertEqual(f.controller.modelForTesting.rows.map(\.kind), [.jira])
        XCTAssertEqual(f.controller.header, ListHeader())
    }

    /// 核心不认识 "jira" 这个视图键：FFI 优雅报错，标题回退到本地化的「Jira」（不改 CoreTaskStore）。
    func testTheTitleFallsBackToTheLocalizedListName() throws {
        let f = try fixture()
        XCTAssertThrowsError(try f.store.query(.jira))
        XCTAssertEqual(f.controller.tableForTesting.accessibilityLabel(), "Jira")
    }

    func testJiraRowsRenderReadOnly() throws {
        let f = try fixture(issues: [issue("PROJ-1", "修登录超时"), issue("PROJ-2", "补文档", category: "done")])
        let table = f.controller.tableForTesting
        XCTAssertEqual(f.controller.modelForTesting.rows.map(\.kind), [.jira, .jira])
        XCTAssertEqual(table.numberOfRows, 2)
        for row in 0..<2 {
            XCTAssertFalse(f.controller.tableView(table, shouldSelectRow: row))
            XCTAssertNil(f.controller.tableView(table, pasteboardWriterForRow: row))
            XCTAssertTrue(table.view(atColumn: 0, row: row, makeIfNecessary: true) is JiraIssueView)
        }
    }

    func testJiraRowShowsKeySummaryStatusDue() throws {
        let due = d.adding(days: 2)
        let f = try fixture(issues: [issue("PROJ-1", "修登录超时", due: due)])
        let row = try XCTUnwrap(f.controller.modelForTesting.rows.first)
        XCTAssertEqual(row.id, "jira:PROJ-1")
        XCTAssertEqual(row.title, "修登录超时")
        XCTAssertEqual(row.jira?.key, "PROJ-1")
        XCTAssertEqual(row.jira?.statusCategory, "indeterminate")
        XCTAssertEqual(row.deadline?.text, RowFormat.deadline(due, today: d).text)
        let cell = try XCTUnwrap(f.controller.tableView(f.controller.tableForTesting, viewFor: nil, row: 0) as? JiraIssueView)
        let spoken = try XCTUnwrap(cell.accessibilityLabel())
        XCTAssertTrue(spoken.contains("PROJ-1"), spoken)
        XCTAssertTrue(spoken.contains("修登录超时"), spoken)
        XCTAssertTrue(spoken.contains("进行中"), spoken)
        XCTAssertTrue(spoken.contains(row.deadline!.text), spoken)
    }

    /// 今天到期、已过期：和任务行一样是红的（RowFormat.deadline 的 isDue）。
    func testAnOverdueIssueIsMarkedDue() throws {
        let f = try fixture(issues: [issue("PROJ-1", "过期的", due: d.adding(days: -1)),
                                     issue("PROJ-2", "今天的", due: d),
                                     issue("PROJ-3", "以后的", due: d.adding(days: 9))])
        XCTAssertEqual(f.controller.modelForTesting.rows.map { $0.deadline?.isDue }, [true, true, false])
    }

    func testClickOpensIssue() throws {
        let f = try fixture(issues: [issue("PROJ-1", "修登录超时")])
        let cell = try XCTUnwrap(f.controller.tableView(f.controller.tableForTesting, viewFor: nil, row: 0) as? JiraIssueView)
        XCTAssertTrue(cell.accessibilityPerformPress())
        XCTAssertEqual(f.jira.opened.map(\.key), ["PROJ-1"])
        XCTAssertTrue(f.controller.selection.isEmpty, "只读：点了也不选中")
    }

    func testEmptyJiraShowsNotice() throws {
        let f = try fixture()
        XCTAssertEqual(f.controller.modelForTesting.rows.map(\.kind), [.notice])
        XCTAssertEqual(f.controller.modelForTesting.rows.first?.title, L10n["jira.empty"])
        XCTAssertFalse(f.controller.modelForTesting.rows.first!.title.isEmpty)
        let table = f.controller.tableForTesting
        XCTAssertFalse(f.controller.tableView(table, shouldSelectRow: 0))
        XCTAssertTrue(table.view(atColumn: 0, row: 0, makeIfNecessary: true) is JiraEmptyView)
    }

    func testSelectAllTakesNothingAndTheSidebarCountsIgnoreIssues() throws {
        let plain = try fixture(.inbox)
        let before = try plain.store.sidebar().counts[.inbox]
        let f = try fixture(issues: [issue("PROJ-1", "修登录超时"), issue("PROJ-2", "补文档")])
        _ = f.controller.perform(commandID: "select.all")
        XCTAssertTrue(f.controller.selection.isEmpty)
        XCTAssertEqual(try f.store.sidebar().counts[.inbox], before)
        XCTAssertEqual(try f.store.sidebar().counts[.jira], nil, "Jira 不算进侧边栏的数字")
    }

    func testAChangeInJiraReloadsTheList() throws {
        let f = try fixture(issues: [issue("PROJ-1", "修登录超时")])
        XCTAssertEqual(f.controller.modelForTesting.rows.count, 1)
        f.jira.stored = [issue("PROJ-1", "修登录超时"), issue("PROJ-2", "补文档")]
        f.jira.changed()
        XCTAssertEqual(f.controller.modelForTesting.rows.count, 2)
        // 取数失败时服务保留上次缓存（F3）：这里等价于 issues() 不变，行也不变。
        f.jira.changed()
        XCTAssertEqual(f.controller.modelForTesting.rows.count, 2)
    }

    func testOpeningTheJiraListTellsTheServiceButOtherListsDoNot() throws {
        let f = try fixture()
        XCTAssertEqual(f.jira.listOpens, 1)
        f.controller.show(.inbox)
        XCTAssertEqual(f.jira.listOpens, 1)
        f.controller.show(.jira)
        XCTAssertEqual(f.jira.listOpens, 2)
    }

    /// 别的列表一条工单也不显示（和日历只在按天的列表里显示同理）。
    func testOtherListsShowNoIssues() throws {
        let f = try fixture(.inbox, issues: [issue("PROJ-1", "修登录超时")])
        XCTAssertEqual(f.controller.modelForTesting.rows.filter { $0.kind == .jira }.count, 0)
        XCTAssertEqual(f.controller.modelForTesting.taskRows.map(\.title), ["买牛奶", "写周报"])
    }

    func testDetachingUnsubscribesFromJira() throws {
        let f = try fixture()
        XCTAssertEqual(f.jira.subscriberCount, 1)
        f.controller.detach()
        XCTAssertEqual(f.jira.subscriberCount, 0)
    }

    func testPrintingAndCopyingLeaveTheIssuesOut() throws {
        let f = try fixture(issues: [issue("PROJ-1", "修登录超时")])
        let document = try XCTUnwrap(f.controller.printDocument(title: "Jira", listTags: []))
        XCTAssertEqual(document.blocks.count, 0)
        _ = f.controller.perform(commandID: "select.all")
        XCTAssertTrue(f.controller.selection.isEmpty)
    }
}