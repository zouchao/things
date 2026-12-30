// N51：Jira 工单行在 Errand.app 得到的外观里量一遍（N24、N38；AppLookHost）。
// 只读行的字号 13、行距 16 照日历事件行；状态色点和工单号从复选框那条线（ListMetrics.leading）开始，
// 到期靠右边距（ListMetrics.trailing），摘要先截断让位给它。工单全是假的，不出网。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandPlatform
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
private final class LookJiraStore: JiraIssueStore {
    var stored: [JiraIssue] = []
    var isConfigured: Bool { true }
    func fetchIssues() async throws -> [JiraIssue] { stored }
}

@MainActor
final class JiraLookTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 29)

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    private func issues(longSummary: Bool = false) -> [JiraIssue] {
        let summary = longSummary
            ? String(repeating: "很长的摘要要截断不能压到右边的到期", count: 6)
            : "修登录超时"
        return [
            JiraIssue(id: "1", key: "PROJ-1", summary: summary, statusName: "进行中", statusCategory: "indeterminate",
                      dueDate: d.adding(days: 2), projectKey: "PROJ"),
            JiraIssue(id: "2", key: "PROJ-2", summary: "补文档", statusName: "待办", statusCategory: "new",
                      dueDate: d, projectKey: "PROJ"),
            JiraIssue(id: "3", key: "PROJ-3", summary: "发版", statusName: "已完成", statusCategory: "done",
                      projectKey: "PROJ"),
        ]
    }

    private func main(longSummary: Bool = false) async throws -> MainWindowController {
        let store = try CoreTaskStore.inMemory(today: d)
        _ = try store.create(title: "买牛奶", notes: "", in: .inbox, after: nil)
        let fake = LookJiraStore()
        fake.stored = issues(longSummary: longSummary)
        let preferences = JiraPreferences(defaults: scratchDefaults())
        preferences.site = "example.atlassian.net"
        preferences.email = "me@example.com"
        preferences.jql = "assignee = currentUser()"
        let service = JiraService(store: fake, preferences: preferences)
        service.log = { _ in }
        service.openURL = { _ in true }
        service.setEnabled(true)
        await service.reloadAndWait()
        let controller = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                              dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                              defaults: scratchDefaults(), frameAutosaveName: nil)
        controller.list.jira = service
        let window = try XCTUnwrap(controller.window)
        window.setFrame(NSRect(x: 100, y: 100, width: 900, height: 600), display: true)
        window.orderBack(nil)
        controller.show(.jira)
        controller.list.tableForTesting.layoutSubtreeIfNeeded()
        return controller
    }

    func testIssueRowsAreSixteenPointsLikeTheReadOnlyEventRows() async throws {
        let controller = try await main()
        defer { controller.window?.close() }
        let table = controller.list.tableForTesting
        XCTAssertEqual(TaskListModel.jiraRowHeight, 16)
        XCTAssertEqual(TaskListModel.jiraRowHeight, TaskListModel.eventRowHeight, "照只读的日历事件行")
        XCTAssertEqual(table.numberOfRows, 3)
        for row in 0..<3 {
            XCTAssertEqual(table.rect(ofRow: row).height, 16)
            XCTAssertTrue(table.view(atColumn: 0, row: row, makeIfNecessary: true) is JiraIssueView)
        }
        XCTAssertEqual(table.rect(ofRow: 0).minY, 0)
        XCTAssertEqual(JiraIssueView.font.pointSize, 13)
        // 标题是本地化的「Jira」，不是核心给的（核心不服务这个视图）。
        XCTAssertEqual(table.accessibilityLabel(), "Jira")
    }

    /// 状态色点从复选框那条线开始，颜色是量到的那一档；线左边什么都不画。**浅色、深色各一遍。**
    ///
    /// 取色的坑（比 CalendarLookTests 记的那两条再进一步）：`bitmapImageRepForCachingDisplay`
    /// 给的位图带的是**这台显示器**的 ICC（`rep.colorSpace`，实测是 "DELL U2724DE"），
    /// 饱和色画进去会换算一次：纯蓝 0x0052CC 的红分量从 0 变成 0.18，中性色几乎不变。
    /// 所以那边比 bg／灰底块（近中性）能直接对上，这里比状态色对不上，
    /// `usingColorSpace(.sRGB)` 也换不回来。**期望色要换算到 `rep.colorSpace` 再比**
    /// （实测差 ≤0.002）；色标本身另外和 Theme.rgb 的十六进制钉一遍，改了 token 不会两边一起变还照样绿。
    func testTheStatusDotLinesUpWithTheCheckboxColumn() async throws {
        defer { NSApp.appearance = nil }
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            NSApp.appearance = appearance
            let controller = try await main()
            defer { controller.window?.close() }
            let window = try XCTUnwrap(controller.window)
            window.appearance = appearance
            let table = controller.list.tableForTesting
            table.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(table.bitmapImageRepForCachingDisplay(in: table.bounds))
            table.cacheDisplay(in: table.bounds, to: rep)
            let space = try XCTUnwrap(rep.colorSpace)
            var bg = NSColor.black
            var want: [NSColor] = []
            var srgb: [NSColor] = []
            table.effectiveAppearance.performAsCurrentDrawingAppearance {
                let tokens = [Theme.jiraStatusDoing, Theme.jiraStatusNew, Theme.jiraStatusDone]
                bg = Theme.bg.usingColorSpace(space)!
                want = tokens.map { $0.usingColorSpace(space)! }
                srgb = tokens.map { $0.usingColorSpace(.sRGB)! }
            }
            // 量到的值本身也钉住（在 sRGB 里比，和显示器的 ICC 无关）。
            let measured: [NSAppearance.Name: [UInt32]] = [
                .aqua: [0x0052CC, 0x6B778C, 0x00875A],
                .darkAqua: [0x579DFF, 0x8C9BAB, 0x4BCE97],
            ]
            for (i, hex) in try XCTUnwrap(measured[name]).enumerated() {
                XCTAssertEqual(srgb[i], Theme.rgb(hex), "状态色是量到的那个（\(name.rawValue) 第 \(i) 行）")
            }
            // 位图是按窗口 backingScaleFactor 放大的（Retina 上 2×），下面这些坐标都是**点**，
            // 取像素前要换算到像素，否则读的是左上角四分之一那块（N54；写法照 ChecklistDesignTests）。
            // 1× 时 sx=sy=1，换算就是恒等，锁屏/非 Retina 下行为不变。
            let sx = CGFloat(rep.pixelsWide) / table.bounds.width
            let sy = CGFloat(rep.pixelsHigh) / table.bounds.height
            func same(_ x: Int, _ y: Int, _ color: NSColor) -> Bool {
                guard let got = rep.colorAt(x: Int(CGFloat(x) * sx), y: Int(CGFloat(y) * sy)) else { return false }
                return abs(got.redComponent - color.redComponent) < 0.02
                    && abs(got.greenComponent - color.greenComponent) < 0.02
                    && abs(got.blueComponent - color.blueComponent) < 0.02
            }
            let left = Int(ListMetrics.leading)
            for row in 0..<3 {
                let middle = Int(table.rect(ofRow: row).midY)
                XCTAssertTrue(same(left + 3, middle, want[row]), "色点是这一档状态色（\(name.rawValue) 第 \(row) 行）")
                XCTAssertTrue(same(left - 4, middle, bg), "线左边什么都不画（\(name.rawValue) 第 \(row) 行）")
                XCTAssertTrue(same(left - 20, middle, bg), "没有复选框（\(name.rawValue) 第 \(row) 行）")
            }
        }
    }

    /// 到期靠右边距，摘要先截断：两者之间留出空，不重叠。窄窗口里也一样。
    func testTheDueDateSitsAtTheRightMarginAndTheSummaryGivesWay() async throws {
        let controller = try await main(longSummary: true)
        defer { controller.window?.close() }
        let window = try XCTUnwrap(controller.window)
        let table = controller.list.tableForTesting
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        func width(_ text: String, _ color: NSColor) -> CGFloat {
            NSAttributedString(string: text, attributes: [.font: JiraIssueView.font, .foregroundColor: color,
                                                          .paragraphStyle: paragraph]).size().width
        }
        for windowWidth in [CGFloat(900), 420] {
            window.setFrame(NSRect(x: 100, y: 100, width: windowWidth, height: 600), display: true)
            window.contentView?.layoutSubtreeIfNeeded()
            table.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(table.bitmapImageRepForCachingDisplay(in: table.bounds))
            table.cacheDisplay(in: table.bounds, to: rep)
            let space = try XCTUnwrap(rep.colorSpace)
            var bg = NSColor.black
            table.effectiveAppearance.performAsCurrentDrawingAppearance { bg = Theme.bg.usingColorSpace(space)! }
            // 位图是按窗口 backingScaleFactor 放大的（Retina 上 2×），下面这些坐标都是**点**，
            // 取像素前要换算到像素，否则读的是左上角四分之一那块（N54；写法照 ChecklistDesignTests）。
            // 1× 时 sx=sy=1，换算就是恒等，锁屏/非 Retina 下行为不变。
            let sx = CGFloat(rep.pixelsWide) / table.bounds.width
            let sy = CGFloat(rep.pixelsHigh) / table.bounds.height
            func painted(_ x: Int, _ y: Int) -> Bool {
                guard let got = rep.colorAt(x: Int(CGFloat(x) * sx), y: Int(CGFloat(y) * sy)) else { return false }
                return abs(got.redComponent - bg.redComponent) > 0.02
                    || abs(got.greenComponent - bg.greenComponent) > 0.02
                    || abs(got.blueComponent - bg.blueComponent) > 0.02
            }
            let right = table.bounds.width - ListMetrics.trailing
            let row = table.rect(ofRow: 0)
            // 第一行有到期（后天）：最右边画到的像素就在右边距上（±2 容差，抗锯齿）。
            var lastPainted: CGFloat = 0
            for x in stride(from: Int(table.bounds.width) - 1, through: 0, by: -1) {
                if (Int(row.minY)...Int(row.maxY) - 1).contains(where: { painted(x, $0) }) {
                    lastPainted = CGFloat(x)
                    break
                }
            }
            XCTAssertEqual(lastPainted, right - 1, accuracy: 2, "到期靠右边距（窗口 \(windowWidth)）")
            // 摘要和到期之间那一段是空的：摘要截断了，没有压过去。
            let dueWidth = width(RowFormat.deadline(d.adding(days: 2), today: d).text, Theme.fg2)
            let gapX = Int(right - dueWidth - JiraIssueView.dueGap / 2)
            for y in Int(row.minY)...Int(row.maxY) - 1 {
                XCTAssertFalse(painted(gapX, y), "摘要和到期之间留出空（窗口 \(windowWidth)，y=\(y)）")
            }
            // 第三行没有到期：摘要可以用到右边距。
            let plain = table.rect(ofRow: 2)
            var lastPlain: CGFloat = 0
            for x in stride(from: Int(table.bounds.width) - 1, through: 0, by: -1) {
                if (Int(plain.minY)...Int(plain.maxY) - 1).contains(where: { painted(x, $0) }) {
                    lastPlain = CGFloat(x)
                    break
                }
            }
            XCTAssertLessThanOrEqual(lastPlain, right + 1, "没有到期时也不越过右边距（窗口 \(windowWidth)）")
        }
    }

    /// N65（取代 N51 的侧边栏入口）：侧边栏**没有** Jira 那一行，节奏照旧——
    /// 16pt 的图标、23pt 的行、组之间 15pt 的空行；固定的三组后面没有第四组（这个库里没有自己的列表，
    /// 所以连横线也没有）。只用公开 API（ErrandListTests 不依赖 ErrandSidebar）。
    func testTheSidebarHasNoJiraEntryAndKeepsItsRhythm() async throws {
        let controller = try await main()
        defer { controller.window?.close() }
        let window = try XCTUnwrap(controller.window)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.sidebar.items.map(\.view),
                       [.inbox, .today, .upcoming, .anytime, .someday, .logbook])
        func findTable(_ view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            for sub in view.subviews { if let found = findTable(sub) { return found } }
            return nil
        }
        let table = try XCTUnwrap(findTable(controller.sidebar.view))
        table.layoutSubtreeIfNeeded()
        // 三组固定列表 ＋ 两个组间空行，没有 Jira 那一组（它以前是「空行 ＋ 一行」两行）。
        XCTAssertEqual(table.numberOfRows, 8)
        XCTAssertEqual(table.rect(ofRow: 1).height, 15, "组之间是 15pt 的空行")
        XCTAssertEqual(table.rect(ofRow: 6).height, 15)
        var titles: [String] = []
        for row in [0, 2, 3, 4, 5, 7] {
            XCTAssertEqual(table.rect(ofRow: row).height, 23, "第 \(row) 行是 23pt")
            let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView)
            titles.append(cell.textField?.stringValue ?? "")
            let icon = try XCTUnwrap(cell.subviews.compactMap { $0 as? NSImageView }.first { $0.image != nil })
            XCTAssertEqual(icon.image?.size, NSSize(width: 16, height: 16))
            XCTAssertEqual(cell.textField?.font?.pointSize, 13)
        }
        XCTAssertEqual(titles, ["收件箱", "今天", "计划", "随时", "某天", "日志"])
        XCTAssertFalse(titles.contains("Jira"))
        // 开关拨到关：侧边栏照旧一行不变（入口彻底去掉了，不是「关着才没有」）。
        let service = try XCTUnwrap(controller.list.jira as? JiraService)
        service.setEnabled(false)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(table.numberOfRows, 8)
        XCTAssertFalse(controller.sidebar.items.contains { $0.view == .jira })
    }
}
