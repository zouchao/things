// I4：重复任务的入口和规则，照 Things 3（support 文章 2803564、3743733）。真实核心（内存库）+ 真实窗口：
// - 对话框：⇧⌘R 打开；每周 ＋ 加到周一…周五；每月第三个周二；添加截止日期 + 提前天数的说明行；好 写入。
// - 入口：文件 › 新建重复任务（建一项并打开对话框，取消就撤掉）；事项 › 重复…（⇧⌘R）；项目标题 ··· › 重复。
// - 什么时候不能重复：副本、预测行、重复项目里的任务（菜单置灰）。
// - 模板卡片：点规则行弹出菜单——修改规则…、创建下一份、显示上一份、暂停 / 恢复、停止（确认后转普通任务）；
//   批量选中模板时暂停、恢复、停止可用，修改规则不可用。
// - 副本卡片：「这是重复任务的一份副本」，点它跳到模板（在「重复」列表里选中）。
// - 「重复」列表：快速查找的「重复任务」打开它。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandStore
import ErrandTestSupport
import XCTest
@testable import ErrandApp

@MainActor
final class RepeatThingsTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18) // 周五

    private var mains: [MainWindowController] = []

    override func tearDown() async throws {
        for main in mains { main.window?.close() }
        mains = []
    }

    private func window(_ store: CoreTaskStore, stopAnswer: Bool = true) -> MainWindowController {
        let defaults = scratchDefaults()
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard), defaults: defaults,
                                        frameAutosaveName: nil)
        main.confirmStopOverride = { stopAnswer }
        mains.append(main)
        return main
    }

    private func template(_ store: CoreTaskStore, _ title: String, _ rule: String = "FREQ=WEEKLY;BYDAY=MO",
                          in view: ViewID = .anytime) throws -> TaskID {
        let t = try store.create(title: title, notes: "", in: view, after: nil)
        try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: rule))
        return t
    }

    private func enabled(_ main: MainWindowController, _ id: String) -> Bool {
        main.dispatcher.disabledReason(for: id, in: main.focusContext) == nil
    }

    // MARK: 对话框

    func testCommandShiftROpensTheThingsDialogAndOKWritesTheRule() throws {
        let saved = L10n.current
        L10n.current = Localizer(languages: ["zh-Hans"])
        defer { L10n.current = saved }
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        main.show(.anytime)
        let a = try store.create(title: "站会", notes: "", in: .anytime, after: nil)
        main.list.selectIDs([a])
        main.handler.perform("repeat.set")
        XCTAssertEqual(main.isPopoverOpenForTesting, .repeatPicker)
        let picker = try XCTUnwrap(main.lastRepeatPicker)
        XCTAssertEqual(picker.kindPopup.titleOfSelectedItem, "每周")
        XCTAssertEqual(picker.kindPopup.itemTitles.filter { !$0.isEmpty }, ["完成后", "每天", "每周", "每月", "每年"])
        XCTAssertEqual(picker.summary.stringValue, "每周五")
        XCTAssertEqual(picker.ruleRows.count, 1)
        XCTAssertFalse(picker.ruleRows[0].minus.isEnabled, "the only day rule cannot be removed")

        // 周五的 ＋ 加周六；把第一行改成周一，再 ＋ 到周一…周五。
        picker.setRule(.weekday(.monday), at: 0)
        for i in 0..<4 { picker.ruleRows[i].plus.performClick(nil) }
        XCTAssertEqual(picker.ruleRows.count, 5)
        XCTAssertTrue(picker.ruleRows[0].minus.isEnabled)
        XCTAssertEqual(picker.summary.stringValue, "每个工作日")
        XCTAssertTrue(picker.previewForTesting.hasPrefix("接下来：12月18日、12月21日"), picker.previewForTesting)
        // – 去掉周三。
        picker.ruleRows[2].minus.performClick(nil)
        XCTAssertEqual(picker.summary.stringValue, "每周一、周二、周四、周五")
        // 结束：永不 / 于某天 / 重复 N 次后，结束日在次数前面。
        XCTAssertEqual(picker.endPopup.itemTitles, ["永不", "于某天", "重复 N 次后"])
        picker.okButton.performClick(nil)
        XCTAssertNil(main.isPopoverOpenForTesting)
        XCTAssertEqual(try store.repeatRule(a).setting.rule, "FREQ=WEEKLY;BYDAY=MO,TU,TH,FR")
    }

    func testMonthlyThirdTuesdayWithDeadlinesAndTheExplanationLine() throws {
        let saved = L10n.current
        L10n.current = Localizer(languages: ["zh-Hans"])
        defer { L10n.current = saved }
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        main.show(.anytime)
        let a = try store.create(title: "交房租", notes: "", in: .anytime, after: nil)
        main.list.selectIDs([a])
        main.handler.perform("repeat.set")
        let picker = try XCTUnwrap(main.lastRepeatPicker)
        picker.kindPopup.selectItem(withTitle: "每月")
        picker.kindPopup.sendAction(picker.kindPopup.action, to: picker.kindPopup.target)
        XCTAssertEqual(picker.summary.stringValue, "每月 18 日")
        XCTAssertFalse(picker.ruleRows[0].day.isHidden == false, "a day number has no weekday popup")
        picker.ruleRows[0].choose(ordinal: 3, day: .weekday(.tuesday))
        XCTAssertEqual(picker.summary.stringValue, "每月第三个周二")
        XCTAssertFalse(picker.ruleRows[0].day.isHidden)
        picker.ruleRows[0].plus.performClick(nil)
        picker.ruleRows[1].choose(monthDay: 15)
        XCTAssertEqual(picker.summary.stringValue, "每月第三个周二、15 日")
        picker.ruleRows[1].choose(ordinal: -1, day: .workday)
        XCTAssertEqual(picker.summary.stringValue, "每月第三个周二、最后一个工作日")
        picker.ruleRows[1].minus.performClick(nil)

        // 添加截止日期 + 提前 5 天（15 日 → 10 日出现）。
        picker.ruleRows[0].choose(monthDay: 15)
        XCTAssertTrue(picker.explanation.isHidden)
        XCTAssertFalse(picker.lead.isEnabled)
        picker.deadline.performClick(nil)
        XCTAssertTrue(picker.lead.isEnabled)
        picker.lead.integerValue = 5
        picker.lead.sendAction(picker.lead.action, to: picker.lead.target)
        XCTAssertFalse(picker.explanation.isHidden)
        XCTAssertEqual(picker.explanation.stringValue, "每月 15 日截止，10 日出现")
        XCTAssertTrue(picker.previewForTesting.contains("1月10日（1月15日截止）"), picker.previewForTesting)
        // 提醒时刻。
        picker.reminder.performClick(nil)
        picker.okButton.performClick(nil)
        let rule = try store.repeatRule(a)
        XCTAssertEqual(rule.setting.rule, "FREQ=MONTHLY;BYMONTHDAY=15")
        XCTAssertEqual(rule.setting.leadDays, 5)
        XCTAssertEqual(rule.setting.reminderTime, "09:00")
    }

    func testAfterCompletionHidesDayRulesEndAndDeadlines() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        main.show(.anytime)
        let a = try store.create(title: "浇花", notes: "", in: .anytime, after: nil)
        main.list.selectIDs([a])
        main.handler.perform("repeat.set")
        let picker = try XCTUnwrap(main.lastRepeatPicker)
        picker.kindPopup.selectItem(at: 0)
        picker.kindPopup.sendAction(picker.kindPopup.action, to: picker.kindPopup.target)
        XCTAssertTrue(picker.ruleRows.allSatisfy { $0.superview?.isHidden ?? true })
        XCTAssertFalse(picker.afterUnit.isHidden)
        XCTAssertTrue(picker.deadline.superview?.isHidden ?? false)
        XCTAssertTrue(picker.endPopup.superview?.isHidden ?? false)
        picker.okButton.performClick(nil)
        XCTAssertEqual(try store.repeatRule(a).setting.mode, .afterCompletion)
    }

    func testEscapeCancelsWithoutWriting() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        main.show(.anytime)
        let a = try store.create(title: "A", notes: "", in: .anytime, after: nil)
        main.list.selectIDs([a])
        main.handler.perform("repeat.set")
        let picker = try XCTUnwrap(main.lastRepeatPicker)
        picker.cancelButton.performClick(nil)
        XCTAssertNil(main.isPopoverOpenForTesting)
        XCTAssertNil(try store.task(a).repeatBadge)
    }

    // MARK: 入口

    func testFileNewRepeatingToDoCreatesAToDoAndOpensTheDialogAndCancelRemovesIt() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        main.show(.anytime)
        XCTAssertTrue(enabled(main, "repeat.new_todo"), "needs no selection")
        let menu = CommandMenuBuilder(catalog: .shared, keymap: .standard, localizer: Localizer(languages: ["zh-Hans"]))
            .buildMainMenu(appName: "Errand")
        let file = try XCTUnwrap(menu.items.first { $0.title == "文件" }?.submenu)
        XCTAssertTrue(file.items.contains { $0.identifier?.rawValue == "repeat.new_todo" && $0.title == "新建重复任务" })
        let items = try XCTUnwrap(menu.items.first { $0.title == "项目" }?.submenu)
        let repeatItem = try XCTUnwrap(items.items.first { $0.identifier?.rawValue == "repeat.set" })
        XCTAssertEqual(repeatItem.title, "重复…")
        XCTAssertEqual(repeatItem.keyEquivalent, "r")
        XCTAssertEqual(repeatItem.keyEquivalentModifierMask, [.command, .shift])
        XCTAssertFalse(items.items.contains { $0.identifier?.rawValue == "repeat.edit" }, "one Repeat… item, like Things")

        main.handler.perform("repeat.new_todo")
        XCTAssertEqual(main.isPopoverOpenForTesting, .repeatPicker)
        let created = try XCTUnwrap(main.list.selection.first)
        XCTAssertEqual(try store.task(created).title, "新建重复任务")
        // 取消：刚建的任务撤掉，什么都不留下。
        try XCTUnwrap(main.lastRepeatPicker).cancelButton.performClick(nil)
        XCTAssertThrowsError(try store.task(created)) { _ in }
        XCTAssertFalse(try store.query(.anytime).rows.contains { $0.id == created })

        // 好：成为模板，卡片打开、标题选中好改名。
        main.handler.perform("repeat.new_todo")
        let second = try XCTUnwrap(main.list.selection.first)
        try XCTUnwrap(main.lastRepeatPicker).okButton.performClick(nil)
        XCTAssertEqual(try store.task(second).repeatBadge?.isTemplate, true)
        XCTAssertEqual(main.list.expandedIDForTesting, second)
    }

    func testTheProjectMoreMenuHasRepeat() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let p = try store.createProject("月度复盘")
        main.show(.project(p))
        // I2 的项目菜单（标题后面的 ···）里有「重复…」。
        let more = main.titleView.more
        XCTAssertFalse(more.isHidden, "projects have a ··· next to the title")
        let menu = try XCTUnwrap(main.projectMenu(from: more))
        let item = try XCTUnwrap(menu.items.first { $0.title == "重复…" })
        XCTAssertTrue(item.isEnabled)
        menu.performActionForItem(at: menu.index(of: item))
        XCTAssertEqual(main.isPopoverOpenForTesting, .repeatPicker)
        try XCTUnwrap(main.lastRepeatPicker).okButton.performClick(nil)
        XCTAssertEqual(try store.task(p).repeatBadge?.isTemplate, true)

        main.show(.anytime)
        XCTAssertTrue(main.titleView.more.isHidden, "no ··· on system lists")
    }

    /// Things：副本不能再设重复（已经有模板了）；重复项目里的任务不能单独重复。菜单项置灰。
    func testRepeatIsDisabledForCopiesForecastsAndToDosInARepeatingProject() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let t = try template(store, "例会")
        let copy = try store.createNextOccurrence(t)
        main.show(.upcoming)
        main.list.selectIDs([copy])
        XCTAssertFalse(enabled(main, "repeat.set"), "a copy cannot repeat")
        // I2 的行菜单：「重复…」同样置灰。
        let row = try XCTUnwrap(main.list.rowIDsForTesting.firstIndex(of: copy))
        let rowMenu = try XCTUnwrap(main.list.contextMenuForTesting(row: row))
        let repeatItem = try XCTUnwrap(rowMenu.items.first { $0.representedObject as? String == "repeat.set" })
        XCTAssertFalse(repeatItem.isEnabled, "the row menu follows the same rule")
        let forecast = try XCTUnwrap(try store.query(.upcoming).rows.first { $0.repeatBadge?.isForecast == true })
        main.list.selectIDs([forecast.id])
        XCTAssertFalse(enabled(main, "repeat.set"))

        let p = try store.createProject("搬家")
        let child = try store.create(title: "打包", notes: "", in: .project(p), after: nil)
        try store.setRepeat(p, RepeatSetting(mode: .schedule, rule: "FREQ=MONTHLY;BYMONTHDAY=1"))
        main.show(.project(p))
        main.list.selectIDs([child])
        XCTAssertFalse(enabled(main, "repeat.set"), "a to-do inside a repeating project cannot repeat on its own")

        main.show(.anytime)
        let plain = try store.create(title: "普通", notes: "", in: .anytime, after: nil)
        main.list.selectIDs([plain])
        XCTAssertTrue(enabled(main, "repeat.set"))
        let plainRow = try XCTUnwrap(main.list.rowIDsForTesting.firstIndex(of: plain))
        XCTAssertEqual(try XCTUnwrap(main.list.contextMenuForTesting(row: plainRow)).items
            .first { $0.representedObject as? String == "repeat.set" }?.isEnabled, true)
        XCTAssertEqual(main.list.selection, [plain])
        XCTAssertEqual(main.dispatcher.disabledReason(for: "repeat.edit", in: main.focusContext), .notATemplate,
                       "Edit Rule… needs a repeating template")
        main.show(.repeating)
        main.list.selectIDs([t])
        XCTAssertTrue(enabled(main, "repeat.edit"))
        // 菜单的 validateMenuItem 走同一条规则。
        XCTAssertEqual(main.repeatUnavailable(for: [copy]), .repeatCopy)
        XCTAssertEqual(main.repeatUnavailable(for: [child]), .insideRepeatingProject)
        XCTAssertNil(main.repeatUnavailable(for: [plain]))
    }

    // MARK: 模板卡片的规则菜单

    func testTheTemplateRuleMenuHasEditCreateNextShowPreviousPauseResumeAndStop() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let t = try template(store, "例会")
        main.show(.repeating)
        main.list.selectIDs([t])
        main.list.expandCard(t)
        let cell = try XCTUnwrap(main.list.cellForTesting(t))
        XCTAssertFalse(cell.ruleButton.isHidden, "the template card shows its rule")
        XCTAssertEqual(cell.ruleButton.title, "每周一")
        let titles = { cell.ruleMenu().items.filter { !$0.isSeparatorItem }.map(\.title) }
        XCTAssertEqual(titles(), ["修改规则…", "创建下一份", "显示上一份", "暂停", "停止"])

        func pick(_ title: String) throws {
            let menu = cell.ruleMenu()
            let item = try XCTUnwrap(menu.items.first { $0.title == title }, title)
            XCTAssertTrue(item.isEnabled, title)
            menu.performActionForItem(at: menu.index(of: item))
        }
        XCTAssertFalse(cell.ruleMenu().items.first { $0.title == "显示上一份" }!.isEnabled, "no copy yet")
        try pick("创建下一份")
        XCTAssertEqual(try store.repeatCopies(of: t).count, 1)
        try pick("暂停")
        XCTAssertEqual(try store.repeatRule(t).state, .paused)
        XCTAssertEqual(titles(), ["修改规则…", "创建下一份", "显示上一份", "恢复", "停止"])
        try pick("恢复")
        XCTAssertEqual(try store.repeatRule(t).state, .active)
        try pick("修改规则…")
        XCTAssertEqual(main.isPopoverOpenForTesting, .repeatPicker)
        try XCTUnwrap(main.lastRepeatPicker).cancelButton.performClick(nil)

        // 显示上一份：跳到最近的副本。
        let copy = try XCTUnwrap(try store.repeatCopies(of: t).last)
        try pick("显示上一份")
        XCTAssertEqual(main.list.selection, [copy.id])

        // 停止：先确认，转成普通任务。
        main.show(.repeating)
        main.list.selectIDs([t])
        main.list.expandCard(t)
        let again = try XCTUnwrap(main.list.cellForTesting(t))
        let menu = again.ruleMenu()
        let stop = try XCTUnwrap(menu.items.first { $0.title == "停止" })
        menu.performActionForItem(at: menu.index(of: stop))
        XCTAssertNil(try store.task(t).repeatBadge, "stopped template is a normal to-do")
    }

    func testBatchPauseResumeStopForSeveralTemplatesButNoRuleEditing() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let a = try template(store, "A")
        let b = try template(store, "B", "FREQ=DAILY")
        main.show(.repeating)
        main.list.selectIDs([a, b])
        XCTAssertTrue(enabled(main, "repeat.pause"))
        XCTAssertTrue(enabled(main, "repeat.resume"))
        XCTAssertTrue(enabled(main, "repeat.stop"))
        XCTAssertFalse(enabled(main, "repeat.edit"), "no rule editing for a batch")
        XCTAssertFalse(enabled(main, "repeat.set"))
        let before = store.revision
        main.handler.perform("repeat.pause")
        XCTAssertEqual(store.revision, before + 1, "one undo step")
        XCTAssertEqual(try [a, b].map { try store.repeatRule($0).state }, [.paused, .paused])
        main.handler.perform("repeat.resume")
        XCTAssertEqual(try [a, b].map { try store.repeatRule($0).state }, [.active, .active])
    }

    // MARK: 副本卡片、模板图标

    func testACopyCardSaysItIsACopyAndJumpsToTheTemplate() throws {
        let saved = L10n.current
        L10n.current = Localizer(languages: ["zh-Hans"])
        defer { L10n.current = saved }
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let t = try template(store, "例会")
        let copy = try store.createNextOccurrence(t)
        main.show(.upcoming)
        main.list.selectIDs([copy])
        main.list.expandCard(copy)
        let cell = try XCTUnwrap(main.list.cellForTesting(copy))
        XCTAssertFalse(cell.repeatChip.isHidden)
        XCTAssertEqual(cell.repeatChip.title, "这是重复任务的一份副本")
        XCTAssertTrue(cell.ruleButton.isHidden)
        cell.repeatChip.performClick(nil)
        XCTAssertEqual(main.currentView, .repeating, "the template lives in the Repeating list")
        XCTAssertEqual(main.list.selection, [t])
    }

    func testQuickFindRepeatingOpensTheRepeatingList() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let t = try template(store, "例会")
        main.jumpForTesting(.quickJump(.repeating))
        XCTAssertEqual(main.currentView, .repeating)
        XCTAssertEqual(main.list.currentView, .repeating)
        XCTAssertTrue(main.list.rowIDsForTesting.contains { $0 == t })
        XCTAssertFalse(main.titleView.label.stringValue.isEmpty)
        XCTAssertFalse(enabled(main, "todo.create"), "the Repeating list only lists templates")
    }

    // MARK: 重复项目的图标（L4）

    /// 重复项目自己的标题：蓝色循环箭头代替进度饼（用户定的）；停止重复后回到饼图。
    func testARepeatingProjectsHeaderShowsTheRepeatArrowInsteadOfThePie() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let p = try store.createProject("月度复盘")
        try store.setRepeat(p, RepeatSetting(mode: .schedule, rule: "FREQ=MONTHLY;BYMONTHDAY=1"))
        main.show(.project(p))
        let title = main.titleView
        XCTAssertTrue(title.pie.isHidden, "no pie for a repeating project")
        XCTAssertFalse(title.repeatIcon.isHidden, "the blue circle arrow instead")
        XCTAssertEqual(title.repeatIcon.contentTintColor, Theme.repeatArrow)
        try store.stopRepeat([p])
        main.refreshHeader()
        XCTAssertFalse(title.pie.isHidden, "a plain project again: back to the pie")
        XCTAssertTrue(title.repeatIcon.isHidden)
    }
}

/// N13：行的右键菜单里的「重复」（Things 3.23 发布说明：「Control-click the to-do and choose Repeat → Create Next Copy」）。
/// 模板和计划里的期次：「重复」是子菜单，和卡片的规则菜单一样（修改规则…、创建下一份、显示上一份、暂停 / 恢复、停止）；
/// 普通任务：「重复…」打开对话框；副本：「重复…」置灰（文章：副本不能再设重复）。
@MainActor
final class RepeatRowMenuTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18) // 周五
    private var mains: [MainWindowController] = []

    override func tearDown() async throws {
        for main in mains { main.window?.close() }
        mains = []
    }

    private func window(_ store: CoreTaskStore) -> MainWindowController {
        let main = MainWindowController(store: store, localizer: Localizer(languages: ["zh-Hans"]),
                                        dispatcher: KeyDispatcher(catalog: .shared, keymap: .standard),
                                        defaults: scratchDefaults(), frameAutosaveName: nil)
        main.confirmStopOverride = { true }
        mains.append(main)
        return main
    }

    private func rowMenu(_ main: MainWindowController, _ id: TaskID) throws -> NSMenu {
        let row = try XCTUnwrap(main.list.rowIDsForTesting.firstIndex(of: id), "row \(id)")
        return try XCTUnwrap(main.list.contextMenuForTesting(row: row))
    }

    private func repeatSubmenu(_ menu: NSMenu) -> NSMenu? { menu.items.first { $0.title == "重复" }?.submenu }

    func testATemplateRowMenuHasARepeatSubmenuWithTheRuleCommands() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let t = try store.create(title: "例会", notes: "", in: .anytime, after: nil)
        try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY;BYDAY=MO"))
        main.show(.repeating)
        let menu = try rowMenu(main, t)
        XCTAssertFalse(menu.items.contains { $0.title == "重复…" }, "no plain Repeat… on a template")
        let sub = try XCTUnwrap(repeatSubmenu(menu), "Repeat ›")
        XCTAssertEqual(sub.items.filter { !$0.isSeparatorItem }.map(\.title), ["修改规则…", "创建下一份", "显示上一份", "暂停", "停止"])
        let create = try XCTUnwrap(sub.items.first { $0.title == "创建下一份" })
        sub.performActionForItem(at: sub.index(of: create))
        XCTAssertEqual(try store.repeatCopies(of: t).count, 1, "Repeat › Create Next Copy")

        let pause = try XCTUnwrap(try repeatSubmenu(rowMenu(main, t))?.items.first { $0.title == "暂停" })
        pause.menu?.performActionForItem(at: pause.menu!.index(of: pause))
        XCTAssertEqual(try store.repeatRule(t).state, .paused)
        XCTAssertTrue(try XCTUnwrap(repeatSubmenu(try rowMenu(main, t))).items.contains { $0.title == "恢复" })
    }

    func testAnUpcomingOccurrenceRowMenuActsOnItsTemplate() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let t = try store.create(title: "例会", notes: "", in: .anytime, after: nil)
        try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY;BYDAY=MO"))
        main.show(.upcoming)
        let forecast = try XCTUnwrap(try store.query(.upcoming).rows.first { $0.repeatBadge?.isForecast == true })
        let sub = try XCTUnwrap(repeatSubmenu(try rowMenu(main, forecast.id)))
        let stop = try XCTUnwrap(sub.items.first { $0.title == "停止" })
        sub.performActionForItem(at: sub.index(of: stop))
        XCTAssertNil(try store.task(t).repeatBadge, "Stop on the occurrence stops its template")
    }

    func testCopiesAndPlainToDosKeepRepeatEllipsis() throws {
        let store = try CoreTaskStore.inMemory(today: d)
        let main = window(store)
        let t = try store.create(title: "例会", notes: "", in: .anytime, after: nil)
        try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY;BYDAY=MO"))
        let copy = try store.createNextOccurrence(t)
        main.show(.upcoming)
        let copyMenu = try rowMenu(main, copy)
        XCTAssertNil(repeatSubmenu(copyMenu))
        XCTAssertEqual(copyMenu.items.first { $0.title == "重复…" }?.isEnabled, false, "a copy can't repeat")

        let plain = try store.create(title: "普通", notes: "", in: .anytime, after: nil)
        main.show(.anytime)
        let plainMenu = try rowMenu(main, plain)
        XCTAssertEqual(plainMenu.items.first { $0.title == "重复…" }?.isEnabled, true)
        XCTAssertNil(repeatSubmenu(plainMenu))
    }
}
