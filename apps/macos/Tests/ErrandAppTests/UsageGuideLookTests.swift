// N70 的外观：①外部添加标题区右侧的「使用教程」入口（N73）；②使用教程文档窗口（三节、每行用法＋说明）；
// ③外部添加那一页归位后（只剩标题＋说明（N73：开关只在左栏），没有 monospace 的 cli 行）。
// 只量点、不取像素，所以不用 Retina 换算；不等动画、不要 key 窗口，所以不用 requireAwakeDisplay
// （同 SettingsLookTests）。浅色、深色各跑一遍；由 AppLookTests 在 Errand.app 得到的外观里再跑一遍。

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
final class UsageGuideLookTests: XCTestCase {
    private var settings: SettingsWindowController?
    private var localizer: Localizer!

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        localizer = Localizer(languages: ["zh-Hans"])
        L10n.current = localizer
    }

    override func tearDown() {
        settings?.usageGuideForTesting?.window?.close()
        settings?.window?.close()
        settings = nil
        NSApp.appearance = nil
        super.tearDown()
    }

    private func fixture(appearance: NSAppearance.Name) throws -> SettingsWindowController {
        NSApp.appearance = try XCTUnwrap(NSAppearance(named: appearance))
        let defaults = scratchDefaults()
        let localizer = Localizer(languages: ["zh-Hans"])
        L10n.current = localizer
        self.localizer = localizer
        let store = try CoreTaskStore.inMemory(today: LocalDay(year: 2026, month: 12, day: 30))
        let events = FakeCalendarStore()
        events.access = .granted
        let calendar = CalendarService(events: events, preferences: CalendarPreferences(defaults: defaults))
        calendar.log = { _ in }
        let jira = JiraService(store: FakeJiraStore(), preferences: JiraPreferences(defaults: defaults))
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
                                                  secrets: InMemorySecretStore(), integrationDefaults: defaults)
        settings = controller
        controller.presentIntegrationAddMenu = { _, _ in }
        let window = try XCTUnwrap(controller.window)
        window.appearance = NSApp.appearance
        window.orderBack(nil)
        controller.select(tab: "settings.tab.integrations")
        window.contentView?.layoutSubtreeIfNeeded()
        return controller
    }

    /// 入口在外部添加标题那一行的右端：右半边、贴着顶边、右边缘留 24pt（和底部「保存」对称）。
    func testTheGuideButtonSitsAtTheTopRightOfTheIntegrationsPage() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let settings = try fixture(appearance: name)
            let page = try integrationPage(of: settings)
            let master = try XCTUnwrap(settings.integrationMasterForTesting)
            let detail = try integrationDetail(of: settings)
            let button = try guideButton(in: settings)
            try assertVisible(button, "使用教程入口（\(name.rawValue)）")
            XCTAssertEqual(button.title, localizer["settings.integrations.guide"], "按钮有字（\(name.rawValue)）")
            let masterFrame = master.convert(master.bounds, to: page)
            let detailFrame = detail.convert(detail.bounds, to: page)
            let frame = button.convert(button.bounds, to: page)
            func top(_ r: NSRect) -> CGFloat { page.isFlipped ? r.minY : page.bounds.height - r.maxY }
            XCTAssertGreaterThan(frame.minX, masterFrame.maxX, "在右半边（\(name.rawValue)）")
            XCTAssertLessThan(top(frame), 44, "贴着顶边（\(name.rawValue)）")
            // N73 重锚：页级窄条拿掉了，按钮长在右详情里、那个集成的标题那一行。
            XCTAssertTrue(detailFrame.insetBy(dx: -0.5, dy: -0.5).contains(button.convert(button.alignmentRect(forFrame: button.bounds), to: page)), "在右详情里（\(name.rawValue)）")
            let title = try XCTUnwrap(settings.integrationPaneTitles["external_add"])
            XCTAssertEqual(title.convert(title.bounds, to: page).midY, frame.midY, accuracy: 3, "和标题同一行（\(name.rawValue)）")
            XCTAssertLessThanOrEqual(frame.maxX, page.bounds.width, "不越右边界（\(name.rawValue)）")
            // 量对齐矩形：rounded 按钮的 frame 比对齐矩形左右各大几 pt（同 N69 那条）。
            XCTAssertEqual(page.bounds.width - (frame.maxX - button.alignmentRectInsets.right), 24, accuracy: 1,
                           "右边缘留 24pt（\(name.rawValue)）")
            XCTAssertGreaterThan(frame.width, 0, "量得出宽度（\(name.rawValue)）")
            settings.window?.close()
            self.settings = nil
        }
    }

    /// 外部添加那一页归位后：只剩标题＋说明（N73：开关只在左栏），两者都在 24pt 那条左边缘线上、说明在标题下面，
    /// 没有 monospace 的代码行，内容不横向溢出。浅色／深色各一遍。
    func testTheExternalAddPaneAfterTheMoveInBothAppearances() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let settings = try fixture(appearance: name)
            settings.select(tab: "settings.external_add.section")
            settings.window?.contentView?.layoutSubtreeIfNeeded()
            let detail = try integrationDetail(of: settings)
            let document = try XCTUnwrap(detail.documentView)
            document.layoutSubtreeIfNeeded()
            XCTAssertEqual(document.frame.width, detail.contentView.bounds.width, accuracy: 0.5,
                           "内容不横向溢出（\(name.rawValue)）")
            let toggle = try XCTUnwrap(settings.integrationPaneTitles["external_add"])
            try assertVisibleInDetail(toggle, "外部添加标题（\(name.rawValue)）")
            let note = try XCTUnwrap(viewDescendants(document).compactMap { $0 as? NSTextField }
                .first { $0.stringValue == localizer["settings.external_add.note"] }, "安全说明（\(name.rawValue)）")
            try assertVisibleInDetail(note, "安全说明（\(name.rawValue)）")
            let toggleFrame = toggle.convert(toggle.bounds, to: document)
            let noteFrame = note.convert(note.bounds, to: document)
            XCTAssertEqual(toggleFrame.minX + toggle.alignmentRectInsets.left, 24, accuracy: 0.5,
                           "标题在 24pt 左边缘线上（\(name.rawValue)）")
            XCTAssertEqual(noteFrame.minX + note.alignmentRectInsets.left, 24, accuracy: 0.5,
                           "说明在同一条线上（\(name.rawValue)）")
            func top(_ r: NSRect) -> CGFloat { document.isFlipped ? r.minY : document.bounds.height - r.maxY }
            XCTAssertGreaterThan(top(noteFrame), top(toggleFrame), "说明在标题下面（\(name.rawValue)）")
            // 量对齐矩形： wrapping 标签的 frame 左右各比可见文字多 2pt（同 N69 量按钮那一条）。
            XCTAssertLessThanOrEqual(noteFrame.maxX - note.alignmentRectInsets.right, document.frame.width,
                                     "说明不越右边界（\(name.rawValue)）")
            // 按钮自己的标题在 Errand.app 的 SDK 下也是一个 NSTextField 子视图：数文本框时把它排除。
            let guide = try XCTUnwrap(settings.integrationGuideButtons["external_add"])
            let inButton = viewDescendants(guide)
            let fields = viewDescendants(document).compactMap { $0 as? NSTextField }.filter { !inButton.contains($0) }
            XCTAssertEqual(Set(fields.map(\.stringValue)), [localizer["settings.external_add.section"], localizer["settings.external_add.note"]],
                           "这一页只有标题和说明（\(name.rawValue)）")
            XCTAssertFalse(fields.contains { $0.font?.fontName.lowercased().contains("mono") == true },
                           "没有 monospace 的代码行（\(name.rawValue)）")
            settings.window?.close()
            self.settings = nil
        }
    }

    /// 文档窗口：三节自上而下，每行的用法原文（等宽）和说明都真的画出来、不横向溢出、不互相叠。
    /// 浅色／深色各一遍。
    func testTheGuideWindowShowsEveryRowInBothAppearances() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let settings = try fixture(appearance: name)
            let button = try guideButton(in: settings)
            button.sendAction(button.action, to: button.target)
            let guide = try XCTUnwrap(settings.usageGuideForTesting)
            let window = try XCTUnwrap(guide.window)
            window.appearance = NSApp.appearance
            window.orderBack(nil)
            window.contentView?.layoutSubtreeIfNeeded()
            let scroll = try XCTUnwrap(window.contentView as? NSScrollView, "文档套滚动视图（\(name.rawValue)）")
            XCTAssertTrue(scroll.hasVerticalScroller, "长了上下滚（\(name.rawValue)）")
            XCTAssertFalse(scroll.hasHorizontalScroller, "不左右滚（\(name.rawValue)）")
            let document = try XCTUnwrap(scroll.documentView)
            document.layoutSubtreeIfNeeded()
            XCTAssertEqual(document.frame.width, scroll.contentView.bounds.width, accuracy: 0.5,
                           "文档不横向溢出（\(name.rawValue)）")
            let fields = viewDescendants(document).compactMap { $0 as? NSTextField }
            func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: document) }
            func top(_ r: NSRect) -> CGFloat { document.isFlipped ? r.minY : document.bounds.height - r.maxY }
            var previous: CGFloat = -1
            for section in guide.sections {
                let title = try XCTUnwrap(fields.first { $0.stringValue == section.title },
                                          "\(section.id) 的标题（\(name.rawValue)）")
                XCTAssertGreaterThan(frame(title).width, 0, "\(section.id) 标题量得出宽度（\(name.rawValue)）")
                XCTAssertGreaterThanOrEqual(top(frame(title)), previous, "节自上而下（\(name.rawValue)）")
                previous = top(frame(title))
                for row in section.rows {
                    let syntax = try XCTUnwrap(fields.first { $0.stringValue == row.syntax },
                                               "用法行（\(name.rawValue)）：\(row.syntax)")
                    let detail = try XCTUnwrap(fields.first { $0.stringValue == row.detail },
                                               "说明（\(name.rawValue)）：\(row.detail)")
                    for view in [syntax, detail] {
                        XCTAssertFalse(view.isHidden, "露着（\(name.rawValue)）")
                        XCTAssertGreaterThan(frame(view).width, 0, "量得出宽度（\(name.rawValue)）")
                        XCTAssertLessThanOrEqual(frame(view).maxX, document.frame.width + 0.5,
                                                 "不越右边界（\(name.rawValue)）：\(view.stringValue)")
                        XCTAssertGreaterThanOrEqual(frame(view).minX, 0, "不越左边界（\(name.rawValue)）")
                    }
                    XCTAssertTrue(syntax.isSelectable, "用法原文选得中、拷得走（\(name.rawValue)）")
                    XCTAssertTrue(syntax.font?.fontName.lowercased().contains("mono") == true,
                                  "用法原文等宽（\(name.rawValue)）：\(row.syntax)")
                    XCTAssertGreaterThan(top(frame(detail)), top(frame(syntax)), "说明在用法下面（\(name.rawValue)）")
                    XCTAssertGreaterThanOrEqual(top(frame(syntax)), previous, "行自上而下不叠（\(name.rawValue)）")
                    previous = top(frame(detail))
                }
            }
            window.close()
            settings.window?.close()
            self.settings = nil
        }
    }

    private func assertVisible(_ view: NSView, _ what: String,
                               file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertFalse(view.isHidden, "\(what) 露着", file: file, line: line)
        XCTAssertNotNil(view.window, "\(what) 在窗口里", file: file, line: line)
        XCTAssertFalse(view.visibleRect.isEmpty, "\(what) 真的看得见", file: file, line: line)
    }
}