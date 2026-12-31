// N68 设置 › 集成的外观：master-detail。左列表 240pt（N73），每行 图标＋名字＋徽章＋启用 switch，底部 ＋/−；
// 选中一行，右详情就是那个集成的配置 pane（复用现有四个构造器），高了纵向滚、不横向溢出。
// 钉住的是「不裁切」和「一条线」：左列宽 240、行内四件套从左到右且不挤、右详情内容宽等于视口宽、
// 配置控件的左边缘是同一条 24pt 线。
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
        let localizer = Localizer(languages: ["zh-Hans"])
        L10n.current = localizer
        self.localizer = localizer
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
                                                  secrets: InMemorySecretStore(), integrationDefaults: defaults)
        settings = controller
        controller.presentIntegrationAddMenu = { _, _ in }
        let window = try XCTUnwrap(controller.window)
        window.orderBack(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return controller
    }

    /// 四个集成：文案键 ＋ 那一个的标志控件（右详情里左边缘要在 24pt 那条线上）。
    private var integrations: [(key: String, control: (SettingsWindowController) -> NSView?)] {
        [("settings.tab.calendar", { $0.integrationPaneTitles["calendar"] }),
         ("settings.tab.jira", { $0.integrationPaneTitles["jira"] }),
         ("settings.tab.teams", { $0.integrationPaneTitles["teams"] }),
         ("settings.external_add.section", { $0.integrationPaneTitles["external_add"] })]
    }

    /// 左列表 240pt、每行 图标→名字→徽章→switch 从左到右排得开、＋/− 贴着底边且 ＋ 在左；
    /// 右详情占剩下的宽度，内容不横向溢出。浅色、深色各一遍。
    func testTheMasterDetailLayoutHoldsInBothAppearances() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = try XCTUnwrap(NSAppearance(named: name))
            let settings = try fixture()
            let window = try XCTUnwrap(settings.window)
            window.appearance = NSApp.appearance
            // N73 重锚：左栏加宽到 240（英文 "Calendar Events"＋徽章＋switch 在 220 里会截断），
            // 窗口跟着加宽 20，右详情的 479pt 不变。
            XCTAssertEqual(window.contentView?.bounds.size, NSSize(width: 720, height: 440), "窗口 720×440")
            settings.select(tab: "settings.tab.integrations")
            let page = try integrationPage(of: settings)
            let master = try XCTUnwrap(settings.integrationMasterForTesting)
            let detail = try XCTUnwrap(settings.integrationDetailForTesting as? NSScrollView)
            let masterFrame = master.convert(master.bounds, to: page)
            let detailFrame = detail.convert(detail.bounds, to: page)
            XCTAssertEqual(masterFrame.width, 240, accuracy: 0.5, "左列表 240pt（\(name.rawValue)）")
            XCTAssertEqual(detailFrame.width, 479, accuracy: 0.5, "右详情占剩下的 479pt（\(name.rawValue)）")
            XCTAssertEqual(detailFrame.minX - masterFrame.maxX, 1, accuracy: 0.5, "两半之间只有 1pt 分隔线（\(name.rawValue)）")
            XCTAssertEqual(detailFrame.maxX, page.bounds.width, accuracy: 0.5, "右详情到右边缘（\(name.rawValue)）")

            let rows = settings.integrationRows
            XCTAssertEqual(rows.count, 4)
            var previousBottom: CGFloat?
            for row in rows {
                let boxes = [row.icon, row.name, row.badge, row.toggle].map { $0.convert($0.bounds, to: master) }
                for (view, box) in zip([row.icon, row.name, row.badge, row.toggle], boxes) {
                    XCTAssertFalse(view.isHidden, "\(row.pluginID) 的四件套都露着（\(name.rawValue)）")
                    XCTAssertGreaterThan(box.width, 0, "\(row.pluginID) 的控件量得出宽度（\(name.rawValue)）")
                    XCTAssertGreaterThanOrEqual(box.minX, 0, "\(row.pluginID) 不越左边界（\(name.rawValue)）")
                    XCTAssertLessThanOrEqual(box.maxX, master.bounds.width, "\(row.pluginID) 不越右边界（\(name.rawValue)）")
                }
                XCTAssertEqual(boxes, boxes.sorted { $0.minX < $1.minX }, "图标→名字→徽章→switch（\(name.rawValue)）")
                for (left, right) in zip(boxes, boxes.dropFirst()) {
                    XCTAssertGreaterThanOrEqual(right.minX, left.maxX, "行内不重叠（\(name.rawValue)）")
                }
                // 行与行自上而下，不重叠。
                let top = master.isFlipped ? boxes[0].minY : master.bounds.height - boxes[0].maxY
                if let previousBottom { XCTAssertGreaterThanOrEqual(top, previousBottom, "行不叠在一起（\(name.rawValue)）") }
                previousBottom = master.isFlipped ? boxes[0].maxY : master.bounds.height - boxes[0].minY
            }

            let plus = settings.integrationAddButton.convert(settings.integrationAddButton.bounds, to: master)
            let minus = settings.integrationRemoveButton.convert(settings.integrationRemoveButton.bounds, to: master)
            let plusGap = master.isFlipped ? master.bounds.height - plus.maxY : plus.minY
            let minusGap = master.isFlipped ? master.bounds.height - minus.maxY : minus.minY
            XCTAssertLessThan(plusGap, 44, "＋ 贴着底边（\(name.rawValue)）")
            XCTAssertLessThan(minusGap, 44, "− 贴着底边（\(name.rawValue)）")
            XCTAssertLessThan(plus.maxX, minus.minX, "＋ 在左，− 在右（\(name.rawValue)）")
            XCTAssertFalse(settings.integrationAddButton.isHidden)
            XCTAssertFalse(settings.integrationRemoveButton.isHidden)
            XCTAssertFalse(detail.hasHorizontalScroller, "右详情不左右滚（\(name.rawValue)）")
            window.close()
            self.settings = nil
        }
    }

    /// 每个集成都选得到，右详情就是它的配置 pane：内容宽等于视口宽（不横向溢出），
    /// 标志控件在屏内、左边缘在 24pt 那条线上；内容比视口高时靠滚，不裁。
    func testEveryDetailFitsTheColumnAndKeepsTheLeftEdge() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = try XCTUnwrap(NSAppearance(named: name))
            let settings = try fixture()
            let window = try XCTUnwrap(settings.window)
            window.appearance = NSApp.appearance
            let detail = try XCTUnwrap(settings.integrationDetailForTesting as? NSScrollView)
            for entry in integrations {
                settings.select(tab: entry.key)
                window.contentView?.layoutSubtreeIfNeeded()
                let document = try XCTUnwrap(detail.documentView)
                document.layoutSubtreeIfNeeded()
                XCTAssertEqual(document.frame.width, detail.contentView.bounds.width, accuracy: 0.5,
                               "\(entry.key) 内容不横向溢出（\(name.rawValue)）")
                XCTAssertTrue(detail.hasVerticalScroller, "\(entry.key) 上下滚（\(name.rawValue)）")
                let control = try XCTUnwrap(entry.control(settings), "\(entry.key) 的标题")
                try assertVisibleInDetail(control, "\(entry.key) 的标志控件（\(name.rawValue)）")
                let frame = control.convert(control.bounds, to: document)
                XCTAssertEqual(frame.minX + control.alignmentRectInsets.left, 24, accuracy: 0.5,
                               "\(entry.key) 的配置控件左边缘 24pt（\(name.rawValue)）")
                XCTAssertLessThanOrEqual(frame.maxX, document.frame.width,
                                         "\(entry.key) 的配置控件不越右边界（\(name.rawValue)）")
                let row = try XCTUnwrap(settings.integrationRows.first { $0.name.stringValue == localizer[entry.key] })
                XCTAssertNotNil(row.view.window, "\(entry.key) 的行在窗口里（\(name.rawValue)）")
                XCTAssertFalse(row.name.isHidden, "\(entry.key) 的行名露着（\(name.rawValue)）")
                XCTAssertFalse(row.name.visibleRect.isEmpty, "\(entry.key) 的行名真的看得见（\(name.rawValue)）")
            }
            window.close()
            self.settings = nil
        }
    }

    /// N69：右详情底部右侧的「撤销／保存」。浅色／深色各一遍：两个按钮真的看得见、在右半边、
    /// 贴着底边、撤销在左保存在右且不重叠、右边缘留 24pt；没改动时都禁用，编辑一个配置字段后都可用。
    /// 只量点、不取像素（同这一类里另外几条）。
    func testTheSaveAndRevertButtonsSitAtTheBottomRightOfTheDetail() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = try XCTUnwrap(NSAppearance(named: name))
            let settings = try fixture()
            let window = try XCTUnwrap(settings.window)
            window.appearance = NSApp.appearance
            settings.select(tab: "settings.tab.teams")
            window.contentView?.layoutSubtreeIfNeeded()
            let page = try integrationPage(of: settings)
            let master = try XCTUnwrap(settings.integrationMasterForTesting)
            let detail = try XCTUnwrap(settings.integrationDetailForTesting as? NSScrollView)
            let save = settings.integrationSaveButton
            let revert = settings.integrationRevertButton
            XCTAssertEqual(save.title, localizer["settings.integrations.save"], "保存（\(name.rawValue)）")
            XCTAssertEqual(revert.title, localizer["settings.integrations.revert"], "撤销（\(name.rawValue)）")
            let masterFrame = master.convert(master.bounds, to: page)
            let detailFrame = detail.convert(detail.bounds, to: page)
            let saveFrame = save.convert(save.bounds, to: page)
            let revertFrame = revert.convert(revert.bounds, to: page)
            // 上下方向按视图是不是 flipped 换算（同这一类里量行的那一条）。
            func top(_ r: NSRect) -> CGFloat { page.isFlipped ? r.minY : page.bounds.height - r.maxY }
            func bottom(_ r: NSRect) -> CGFloat { page.isFlipped ? r.maxY : page.bounds.height - r.minY }
            for (button, frame, what) in [(save, saveFrame, "保存"), (revert, revertFrame, "撤销")] {
                XCTAssertFalse(button.isHidden, "\(what) 露着（\(name.rawValue)）")
                XCTAssertNotNil(button.window, "\(what) 在窗口里（\(name.rawValue)）")
                XCTAssertFalse(button.visibleRect.isEmpty, "\(what) 真的看得见（\(name.rawValue)）")
                XCTAssertGreaterThan(frame.width, 0, "\(what) 量得出宽度（\(name.rawValue)）")
                XCTAssertGreaterThan(frame.minX, masterFrame.maxX, "\(what) 在右半边（\(name.rawValue)）")
                XCTAssertGreaterThanOrEqual(top(frame), bottom(detailFrame) - 0.5,
                                            "\(what) 在详情下面的底栏里（\(name.rawValue)）")
                XCTAssertLessThan(page.bounds.height - bottom(frame), 44, "\(what) 贴着底边（\(name.rawValue)）")
                XCTAssertLessThanOrEqual(frame.maxX, page.bounds.width, "\(what) 不越右边界（\(name.rawValue)）")
            }
            // 量**对齐矩形**不是 frame：rounded 按钮的 frame 比对齐矩形左右各大几 pt
            // （Errand.app 的 SDK 里实测大 6pt，两个 frame 会叠 6pt，看得见的按钮并没有叠）。
            let revertRight = revertFrame.maxX - revert.alignmentRectInsets.right
            let saveLeft = saveFrame.minX + save.alignmentRectInsets.left
            XCTAssertLessThan(revertRight, saveLeft, "撤销在左、保存在右且不重叠（\(name.rawValue)）")
            XCTAssertGreaterThanOrEqual(saveLeft - revertRight, 4, "两个按钮之间有间距（\(name.rawValue)）")
            XCTAssertEqual(saveFrame.midY, revertFrame.midY, accuracy: 1, "两个按钮同一行（\(name.rawValue)）")
            XCTAssertEqual(page.bounds.width - (saveFrame.maxX - save.alignmentRectInsets.right), 24, accuracy: 1,
                           "保存右边缘留 24pt，和配置控件的左边缘对称（\(name.rawValue)）")
            // 按钮态：没改动禁用；编辑一个配置字段（暂存）后两个都可用。
            XCTAssertFalse(save.isEnabled, "没改动：保存禁用（\(name.rawValue)）")
            XCTAssertFalse(revert.isEnabled, "没改动：撤销禁用（\(name.rawValue)）")
            settings.teamsClientID.stringValue = "typed-id"
            settings.teamsClientID.sendAction(settings.teamsClientID.action, to: settings.teamsClientID.target)
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertTrue(save.isEnabled, "有暂存：保存可用（\(name.rawValue)）")
            XCTAssertTrue(revert.isEnabled, "有暂存：撤销可用（\(name.rawValue)）")
            XCTAssertTrue(save.convert(save.bounds, to: page).minX > masterFrame.maxX,
                          "可用以后位置没变（\(name.rawValue)）")
            window.close()
            self.settings = nil
        }
    }

    /// N67：Teams 的 client_id 输入项浅色／深色都真的看得见，标签在 24pt 那条左边缘线上，
    /// 框在标签右边、和 Jira 那几栏一样宽。只量点、不取像素（同这一类里另外两条）。
    /// N68 重锚：这一栏现在在 master-detail 的**右详情**里（原来是四节滚动页里的 Teams 一节），
    /// 「和分组标题同一条左边缘线」换成「和同一 pane 里 Jira 那几栏一样的 24pt 线」，其余断言原样。
    func testTheTeamsClientIDFieldIsVisibleInBothAppearances() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = try XCTUnwrap(NSAppearance(named: name))
            let settings = try fixture()
            let window = try XCTUnwrap(settings.window)
            window.appearance = NSApp.appearance
            settings.select(tab: "settings.tab.teams")
            window.contentView?.layoutSubtreeIfNeeded()
            let detail = try integrationDetail(of: settings)
            let document = try XCTUnwrap(detail.documentView)
            document.layoutSubtreeIfNeeded()
            let field = settings.teamsClientID
            try assertVisibleInDetail(field, "Teams client_id 输入框（\(name.rawValue)）")
            let label = try XCTUnwrap(viewDescendants(detail).compactMap { $0 as? NSTextField }
                .first { $0.stringValue == localizer["settings.teams.client_id"] }, "client_id 的标签")
            try assertVisibleInDetail(label, "client_id 标签（\(name.rawValue)）")
            let labelFrame = label.convert(label.bounds, to: document)
            let fieldFrame = field.convert(field.bounds, to: document)
            XCTAssertEqual(labelFrame.minX + label.alignmentRectInsets.left, 24, accuracy: 0.5,
                           "标签在配置 pane 的 24pt 左边缘线上（\(name.rawValue)）")
            XCTAssertGreaterThan(fieldFrame.minX, labelFrame.maxX, "输入框在标签右边（\(name.rawValue)）")
            // N73 重锚：字段不再写死 320，右边缘到 24pt 边距为止（栏变窄也不溢出）。
            XCTAssertEqual(fieldFrame.maxX - field.alignmentRectInsets.right, document.frame.width - 24, accuracy: 1,
                           "字段右边缘在 24pt 边距线上（\(name.rawValue)）")
            XCTAssertEqual(labelFrame.midY, fieldFrame.midY, accuracy: 2, "标签和输入框同一行（\(name.rawValue)）")
            XCTAssertTrue(field.isEditable)
            XCTAssertFalse(field is NSSecureTextField, "公开值不打码")
            window.close()
            self.settings = nil
        }
    }

}